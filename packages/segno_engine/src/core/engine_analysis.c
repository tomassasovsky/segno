/* engine_analysis.c — beat analysis of a free first take (#1936); see
 * engine_analysis.h. The audio thread only writes the ring and a few
 * atomics; everything that allocates or takes time runs on the worker. */
#include "engine_analysis.h"

#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "audio_ring.h"
#include "le_aubio.h"
#include "tempo_grid.h"
#include "rt_alloc.h"

/* The ring holds about 2.7 s at 48 kHz: the worker drains it every
 * LE_ANALYSIS_PERIOD_NS, so it only fills when the worker is starved. */
#define LE_ANALYSIS_RING (1u << 17)
#define LE_ANALYSIS_PERIOD_NS 5000000L
/* The samples the worker takes from the ring at a time. */
#define LE_ANALYSIS_CHUNK 4096

/* The tempo window the bar choice considers (the plan's D6), and the bar
 * counts. */
#define LE_ANALYSIS_BPM_MIN LE_GRID_LIKELY_TEMPO_MIN
#define LE_ANALYSIS_BPM_MAX LE_GRID_LIKELY_TEMPO_MAX
static const int32_t kBarCandidates[] = {1, 2, 4, 8, 16, 32, 64};
#define LE_ANALYSIS_CANDIDATES \
  ((int)(sizeof(kBarCandidates) / sizeof(kBarCandidates[0])))
/* A winner must score at least this, and beat the runner-up by this much;
 * otherwise the take has no clear beat and the answer is 0. */
#define LE_ANALYSIS_MIN_SCORE 0.05f
#define LE_ANALYSIS_MIN_MARGIN 0.02f
/* The live estimate shows only once aubio's confidence reaches this and its
 * tempo has held within LE_ANALYSIS_EST_DRIFT for LE_ANALYSIS_EST_HOLD_S:
 * its tempo alone means nothing (it reads ~122 BPM on silence, a held tone
 * and noise alike), and a take with a clear beat reaches it within ~10 s. */
#define LE_ANALYSIS_EST_CONF 0.2f
#define LE_ANALYSIS_EST_DRIFT 0.03f
#define LE_ANALYSIS_EST_HOLD_S 2

/* The take's beat grid (SEG-226). The worker times each onset to a bin of
 * LE_ANALYSIS_ENV_BIN samples of the take's energy, keeps the last
 * LE_ANALYSIS_ENV_HOPS hops of those bins, and fits the grid again every
 * LE_ANALYSIS_GRID_EVERY hops once the take holds LE_ANALYSIS_GRID_MIN_S. The
 * coarse beat looks at no more than the last LE_ANALYSIS_GRID_SPAN hops and
 * LE_ANALYSIS_GRID_K multiples of it. Two onsets closer than
 * LE_ANALYSIS_ONSET_GAP_S are one. */
#define LE_ANALYSIS_ENV_BIN 32
#define LE_ANALYSIS_ENV_HOPS 4
#define LE_ANALYSIS_GRID_EVERY 16
#define LE_ANALYSIS_GRID_MIN_S 1
#define LE_ANALYSIS_GRID_SPAN 1024
#define LE_ANALYSIS_GRID_K 8
#define LE_ANALYSIS_GRID_STEP 0.25
#define LE_ANALYSIS_GRID_LAGS 512
#define LE_ANALYSIS_GRID_NEAR 0.8
#define LE_ANALYSIS_ONSET_GAP_S 0.05

/* The take's repeating pattern (SEG-226). A syncopated part has no even beat
 * to fit, or a wrong one (a dotted note's), yet it repeats: its loop is the
 * length whose half and quarters bring the same attacks back. The worker
 * keeps the energy of the take's differences in LE_ANALYSIS_PAT_BINS bins a
 * hop (1.3 ms each at 48 kHz) for the first LE_ANALYSIS_PAT_MAX_S, and every
 * LE_ANALYSIS_GRID_EVERY hops scores the lengths a press could mean now. The
 * score is a correlation: 1 for an exact repeat, near 0 for none. */
#define LE_ANALYSIS_PAT_BINS 8
#define LE_ANALYSIS_PAT_MAX_S 60
#define LE_ANALYSIS_PAT_MIN_S 1.2
#define LE_ANALYSIS_PAT_REACH_S 0.3
#define LE_ANALYSIS_PAT_MIN_SCORE 0.4
/* With no pattern ending within LE_ANALYSIS_PAT_REACH_S of the head, the
 * player is far from the loop's end: every LE_ANALYSIS_PAT_FAR_EVERY looks,
 * the nearest length anywhere from two thirds of the take to a fifth more than
 * it that scores LE_ANALYSIS_PAT_FAR_SCORE is the line. A shorter one is
 * scored without what comes after it, which may be silence or a slip. It
 * compares one bin in LE_ANALYSIS_PAT_FAR_STEP. The score is a higher one,
 * for this drops notes that were played. */
#define LE_ANALYSIS_PAT_FAR_EVERY 2
#define LE_ANALYSIS_PAT_FAR_SCORE 0.75
#define LE_ANALYSIS_PAT_FAR_STEP 8
/* A player who has not played for LE_ANALYSIS_PAT_REST_S has finished, and
 * the loop ends somewhere after the last note, however long ago that was. A
 * rise that stays LE_ANALYSIS_PAT_REST_PEAK of the take's loudest bin or less
 * is not a note. */
#define LE_ANALYSIS_PAT_REST_S 0.15
#define LE_ANALYSIS_PAT_REST_PEAK 1e-3
/* An attack is a rise over LE_ANALYSIS_PAT_RISE bins of at least a factor
 * e^LE_ANALYSIS_PAT_STEP, spread over LE_ANALYSIS_PAT_SPREAD bins either way
 * so a player's timing still lines up. */
#define LE_ANALYSIS_PAT_RISE 6
#define LE_ANALYSIS_PAT_STEP 0.7
#define LE_ANALYSIS_PAT_SPREAD 12
/* The beat agrees with the pattern when a whole number of beats ends this
 * near its line: then the beat, which is finer, decides. */
#define LE_ANALYSIS_PAT_AGREE_S 0.04

struct le_analysis {
  int32_t sample_rate;
  int32_t hop;
  int32_t win;
  le_audio_ring ring;

  /* Audio thread -> worker. A take is numbered by its begin; an end names
   * the take and the loop it closed as, with a sequence the answer echoes. */
  _Atomic uint32_t a_take;     /* takes begun */
  _Atomic uint32_t a_end_seq;  /* ends requested */
  _Atomic uint32_t a_end_take; /* the take the latest end closed */
  _Atomic int32_t a_end_len;
  _Atomic int32_t a_end_num;
  _Atomic int32_t a_end_dropped; /* the take lost samples to a full ring */
  int32_t dropped;               /* audio thread: this take lost samples */
  uint32_t end_seq;              /* audio thread: the last end posted */

  /* Worker -> audio thread. */
  _Atomic uint32_t a_result_seq; /* the end the answer is for */
  _Atomic int32_t a_result_bars;
  _Atomic uint32_t a_est_bpm_bits;
  _Atomic uint32_t a_est_conf_bits;
  /* The take's grid: its beat in frames, for the take numbered a_grid_take
   * (0: no grid). The period is stored first, the take released after. */
  _Atomic uint32_t a_grid_period_bits;
  _Atomic uint32_t a_grid_take;
  /* Where the take's repeating pattern ends nearest its head, in frames, for
   * the take numbered a_line_take (0: no pattern, or one the beat agrees
   * with). Stored as the grid is. */
  _Atomic int32_t a_line;
  _Atomic uint32_t a_line_take;

  /* Worker state. */
  pthread_t thread;
  int running;
  _Atomic int a_stop;
  uint32_t take_seen; /* takes whose begin marker the worker passed */
  uint32_t handled_end;
  le_onset_odf* odf_maker;
  le_beat_tracker* tracker;
  float* hop_buf;
  int32_t hop_fill;
  float* odf;
  int32_t odf_len;
  int32_t odf_cap;
  float* chunk;
  /* The estimate's run: the tempo it holds near, and for how many hops. */
  float est_ref;
  int32_t est_run;
  /* The grid (SEG-226): the energy bins of the last hops, the take's onset
   * times in frames, the hops seen, and the sum of the onset strengths. */
  float* env;
  int32_t env_per_hop;
  /* The pattern (SEG-226): the difference energy of the take's bins, the
   * last sample seen, and the work buffers its curve is made in. */
  float* pat;
  int32_t far_line; /* the latest sure line (frames, 0: none) */
  int32_t pat_len;
  int32_t pat_cap;
  float pat_last;
  float* pat_rise;
  float* pat_curve;
  double* pat_sum;
  double* onsets;
  int32_t onset_len;
  int32_t onset_cap;
  int64_t hops;
  double odf_sum;
};

static uint32_t le_bits(float v) {
  uint32_t u;
  memcpy(&u, &v, sizeof u);
  return u;
}

static float le_float(uint32_t u) {
  float v;
  memcpy(&v, &u, sizeof v);
  return v;
}

/* ---- the bar choice ---- */

/* Circular autocorrelation of [x] (n values, mean removed, energy [e0]) at
 * a fractional [lag], linearly interpolated: 1 at lag 0. */
static float le_acf(const float* x, int32_t n, double e0, double lag) {
  if (n <= 0 || !(e0 > 0.0)) return 0.0f;
  double l = fmod(lag, (double)n);
  if (l < 0.0) l += n;
  const int32_t l0 = (int32_t)l;
  const double frac = l - l0;
  double a = 0.0, b = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    a += (double)x[i] * x[(i + l0) % n];
    b += (double)x[i] * x[(i + l0 + 1) % n];
  }
  return (float)(((1.0 - frac) * a + frac * b) / e0);
}

int32_t le_analysis_choose_bars(const float* odf, int32_t n, int32_t hop,
                                int32_t len, int32_t ts_num,
                                int32_t sample_rate) {
  if (odf == NULL || n < 16 || hop <= 0 || len <= 0 || ts_num <= 0 ||
      sample_rate <= 0) {
    return 0;
  }
  float* x = (float*)malloc((size_t)n * sizeof(float));
  if (x == NULL) return 0;
  double mean = 0.0;
  for (int32_t i = 0; i < n; ++i) mean += odf[i];
  mean /= n;
  double e0 = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    x[i] = (float)(odf[i] - mean);
    e0 += (double)x[i] * x[i];
  }
  float best = -1e9f, second = -1e9f;
  int32_t best_bars = 0;
  for (int c = 0; c < LE_ANALYSIS_CANDIDATES; ++c) {
    const int32_t bars = kBarCandidates[c];
    const double bpm =
        60.0 * sample_rate * (double)bars * ts_num / (double)len;
    if (bpm < LE_ANALYSIS_BPM_MIN || bpm > LE_ANALYSIS_BPM_MAX) continue;
    /* The beat in hops. A take whose beats repeat at this period scores
     * high on its multiples and low half-way between them: that is what
     * tells a beat from its half (whose midpoints are beats too) and its
     * double (whose multiples are half off-beats). */
    const double beat = (double)len / ((double)bars * ts_num) / hop;
    if (beat < 1.0) continue;
    int32_t k_max = (int32_t)((double)n / beat) - 1;
    if (k_max > 16) k_max = 16;
    if (k_max < 1) k_max = 1;
    double on = 0.0, off = 0.0;
    for (int32_t k = 1; k <= k_max; ++k) {
      on += le_acf(x, n, e0, k * beat);
      off += le_acf(x, n, e0, (k - 0.5) * beat);
    }
    const float score = (float)((on - off) / k_max);
    if (score > best) {
      second = best;
      best = score;
      best_bars = bars;
    } else if (score > second) {
      second = score;
    }
  }
  free(x);
  if (best_bars == 0 || best < LE_ANALYSIS_MIN_SCORE) return 0;
  if (second > -1e8f && best - second < LE_ANALYSIS_MIN_MARGIN) return 0;
  return best_bars;
}

/* ---- the beat grid (SEG-226) ---- */

/* Linear autocorrelation of [x] (n values, mean removed, energy [e0]) at a
 * fractional [lag], linearly interpolated and scaled for the pairs a take
 * still being recorded has: unlike le_acf, the take does not wrap. */
static double le_acf_lin(const float* x, int32_t n, double e0, double lag) {
  const int32_t l0 = (int32_t)lag;
  const double frac = lag - l0;
  const int32_t m = n - l0 - 1;
  if (m <= 0 || !(e0 > 0.0)) return 0.0;
  double a = 0.0, b = 0.0;
  for (int32_t i = 0; i < m; ++i) {
    a += (double)x[i] * x[i + l0];
    b += (double)x[i] * x[i + l0 + 1];
  }
  return ((1.0 - frac) * a + frac * b) / e0 * ((double)n / m);
}

double le_analysis_coarse_beat(const float* odf, int32_t n, int32_t hop,
                               int32_t sample_rate) {
  if (odf == NULL || n < 16 || hop <= 0 || sample_rate <= 0) return 0.0;
  if (n > LE_ANALYSIS_GRID_SPAN) {
    odf += n - LE_ANALYSIS_GRID_SPAN;
    n = LE_ANALYSIS_GRID_SPAN;
  }
  float* x = (float*)malloc((size_t)n * sizeof(float));
  if (x == NULL) return 0.0;
  double mean = 0.0;
  for (int32_t i = 0; i < n; ++i) mean += odf[i];
  mean /= n;
  /* Smoothed over three hops: an onset's strength falls in one hop or the
   * next, so a beat that is not a whole number of hops still lines up. */
  double e0 = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    const float l = odf[i > 0 ? i - 1 : 0], r = odf[i + 1 < n ? i + 1 : i];
    x[i] = (float)(0.25 * l + 0.5 * odf[i] + 0.25 * r - mean);
    e0 += (double)x[i] * x[i];
  }
  /* The beat over the tempo window in steps of LE_ANALYSIS_GRID_STEP hops,
   * scored as the bar choice scores a beat: high on its multiples, low
   * half-way between them. */
  const double per_min = 60.0 * sample_rate / hop;
  const double lo = per_min / LE_ANALYSIS_BPM_MAX;
  const double hi = per_min / LE_ANALYSIS_BPM_MIN;
  double scores[LE_ANALYSIS_GRID_LAGS];
  int32_t count = 0;
  double best = -1e9;
  for (; count < LE_ANALYSIS_GRID_LAGS; ++count) {
    const double lag = lo + count * LE_ANALYSIS_GRID_STEP;
    if (lag > hi) break;
    int32_t k_max = (int32_t)((n - 1) / lag) - 1;
    if (k_max > LE_ANALYSIS_GRID_K) k_max = LE_ANALYSIS_GRID_K;
    double score = -1e9;
    if (k_max >= 2) {
      double on = 0.0, off = 0.0;
      for (int32_t k = 1; k <= k_max; ++k) {
        on += le_acf_lin(x, n, e0, k * lag);
        off += le_acf_lin(x, n, e0, (k - 0.5) * lag);
      }
      score = (on - off) / k_max;
    }
    scores[count] = score;
    if (score > best) best = score;
  }
  free(x);
  if (best < LE_ANALYSIS_MIN_SCORE) return 0.0;
  /* A beat's odd multiples score as well as the beat itself (their
   * half-way points are beats' half-way points too): the beat is the
   * shortest peak that scores nearly as well as the best. */
  for (int32_t i = 0; i < count; ++i) {
    const double l = i > 0 ? scores[i - 1] : -1e9;
    const double r = i + 1 < count ? scores[i + 1] : -1e9;
    if (scores[i] >= LE_ANALYSIS_GRID_NEAR * best && scores[i] >= l &&
        scores[i] >= r) {
      return (lo + i * LE_ANALYSIS_GRID_STEP) * hop;
    }
  }
  return 0.0;
}

/* One least-squares pass: the onsets within a sixth of a beat of the line
 * [phase] + n [period] up to beat [horizon], one per beat, refit. Returns
 * the beats used. */
static int32_t le_grid_pass(const double* onsets, int32_t n, int64_t horizon,
                            double* period, double* phase, double* rms) {
  const double t = *period, p = *phase;
  double sn = 0.0, st = 0.0, snn = 0.0, snt = 0.0;
  int32_t used = 0;
  int64_t last_beat = INT64_MIN, n_lo = INT64_MAX, n_hi = INT64_MIN;
  double last_err = 0.0;
  double xs[2] = {0.0, 0.0}; /* the last beat taken: its n and time */
  for (int32_t i = 0; i < n; ++i) {
    const int64_t beat = llround((onsets[i] - p) / t);
    const double err = onsets[i] - p - (double)beat * t;
    if (fabs(err) >= t / 6.0 || beat > horizon) continue;
    if (beat == last_beat) {
      /* Two onsets on one beat: keep the nearer. */
      if (fabs(err) >= fabs(last_err)) continue;
      sn -= xs[0];
      st -= xs[1];
      snn -= xs[0] * xs[0];
      snt -= xs[0] * xs[1];
      --used;
    }
    const double bn = (double)beat;
    sn += bn;
    st += onsets[i];
    snn += bn * bn;
    snt += bn * onsets[i];
    xs[0] = bn;
    xs[1] = onsets[i];
    ++used;
    last_beat = beat;
    last_err = err;
    if (beat < n_lo) n_lo = beat;
    if (beat > n_hi) n_hi = beat;
  }
  if (used < 4 || n_hi - n_lo < 3) return 0;
  const double d = used * snn - sn * sn;
  if (!(d > 0.0)) return 0;
  const double slope = (used * snt - sn * st) / d;
  const double icpt = (st - slope * sn) / used;
  if (!(slope > 0.0)) return 0;
  /* The residual of the onsets used, against the new line. */
  double ss = 0.0;
  int32_t m = 0;
  last_beat = INT64_MIN;
  for (int32_t i = 0; i < n; ++i) {
    const int64_t beat = llround((onsets[i] - p) / t);
    const double err = onsets[i] - p - (double)beat * t;
    if (fabs(err) >= t / 6.0 || beat > horizon || beat == last_beat) {
      continue;
    }
    last_beat = beat;
    const double r = onsets[i] - icpt - (double)beat * slope;
    ss += r * r;
    ++m;
  }
  *period = slope;
  *phase = icpt;
  *rms = m > 0 ? sqrt(ss / m) : 0.0;
  return used;
}

int le_analysis_fit_grid(const double* onsets, int32_t n, double coarse,
                         double* period) {
  *period = 0.0;
  if (onsets == NULL || n < 4 || !(coarse > 0.0)) return 0;
  /* The line is fitted to the first beats, then carried further each pass,
   * so a coarse beat a few percent off cannot claim an off-beat far out. */
  double t = coarse, p = 0.0, rms = 0.0;
  static const int64_t horizons[] = {4, 8, 16, 32, INT64_MAX};
  for (int pass = 0; pass < 5; ++pass) {
    if (le_grid_pass(onsets, n, horizons[pass], &t, &p, &rms) == 0) return 0;
  }
  /* A clear grid: close to the coarse beat, tight, and starting with the
   * take (its first beat is the take's first frame, give or take). */
  if (fabs(t - coarse) > 0.1 * coarse) return 0;
  if (rms >= t / 10.0) return 0;
  if (fabs(p) >= t / 4.0) return 0;
  *period = t;
  return 1;
}

/* The curve of the attacks in [energy] (n bins): each bin's log rise, spread
 * over its neighbours, mean removed. A take starts out of silence, so its
 * first sound is an attack. */
static void le_pattern_curve(const float* energy, int32_t n, float* rise,
                             float* curve) {
  const int32_t w = LE_ANALYSIS_PAT_RISE, sp = LE_ANALYSIS_PAT_SPREAD;
  float peak = 0.0f;
  for (int32_t i = 0; i < n; ++i) {
    if (energy[i] > peak) peak = energy[i];
  }
  /* Nothing 40 dB under the take's loudest attack counts. */
  const double floor_e = peak * 1e-4 + 1e-10;
  for (int32_t i = 0; i < n; ++i) {
    double after = 0.0, before = 0.0;
    for (int32_t k = 0; k < w; ++k) {
      if (i + k < n) after += energy[i + k];
      if (i - 2 * w + k >= 0) before += energy[i - 2 * w + k];
    }
    const double r = log((after / w + floor_e) / (before / w + floor_e));
    rise[i] = r > LE_ANALYSIS_PAT_STEP ? (float)r : 0.0f;
  }
  double mean = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    float sum = 0.0f;
    for (int32_t k = -sp; k <= sp; ++k) {
      if (i + k >= 0 && i + k < n) sum += rise[i + k] * (sp + 1 - abs(k));
    }
    curve[i] = sum;
    mean += sum;
  }
  mean /= n > 0 ? n : 1;
  for (int32_t i = 0; i < n; ++i) curve[i] -= (float)mean;
}

/* How well [x] (n bins, [sum] the running sum of its squares) repeats after
 * [lag], comparing one bin in [step]: 1 exactly, 0 with less than a tenth of
 * the take to compare. */
static double le_pattern_acf(const float* x, const double* sum, int32_t n,
                             int32_t lag, int32_t step) {
  const int32_t m = n - lag;
  if (lag <= 0 || m < n / 10) return 0.0;
  const double e = sum[m] * (sum[n] - sum[lag]);
  if (!(e > 0.0)) return 0.0;
  double a = 0.0;
  for (int32_t i = 0; i < m; i += step) a += (double)x[i] * x[i + lag];
  return a * step / sqrt(e);
}

/* A loop of [len] bins is one the pattern repeats in when its half and its
 * quarters both bring the attacks back. */
static double le_pattern_score(const float* x, const double* sum, int32_t n,
                               int32_t len, int32_t step) {
  const double q1 = le_pattern_acf(x, sum, n, (len + 2) / 4, step);
  const double q2 = le_pattern_acf(x, sum, n, (len + 1) / 2, step);
  const double q3 = le_pattern_acf(x, sum, n, (3 * len + 2) / 4, step);
  return 0.5 * q2 + 0.5 * (q1 + q2 + q3) / 3.0;
}

/* The length from [lo] to [hi] bins that scores best near [mid], looking at
 * every one within [w] of it; its score in [*score]. With [own], a length
 * under n is scored on its own bins alone. */
static int32_t le_pattern_place(const float* x, const double* sum, int32_t n,
                                int32_t mid, int32_t w, int own,
                                double* score) {
  int32_t at = mid;
  *score = -1.0;
  for (int32_t len = mid - w; len <= mid + w; ++len) {
    const double s =
        le_pattern_score(x, sum, own && len < n ? len : n, len, 1);
    if (s > *score) {
      *score = s;
      at = len;
    }
  }
  return at;
}

/* The bin of the last note in [energy]; -1 with none. */
static int32_t le_pattern_last_note(const float* energy, const float* rise,
                                    int32_t n) {
  const int32_t w = LE_ANALYSIS_PAT_RISE;
  float peak = 0.0f;
  for (int32_t i = 0; i < n; ++i) {
    if (energy[i] > peak) peak = energy[i];
  }
  for (int32_t i = n - w; i >= 0; --i) {
    if (!(rise[i] > 0.0f)) continue;
    double after = 0.0;
    for (int32_t k = 0; k < w; ++k) after += energy[i + k];
    if (after / w > peak * LE_ANALYSIS_PAT_REST_PEAK) return i;
  }
  return -1;
}

/* The curve of [energy] and the running sum of its squares. */
static void le_pattern_load(const float* energy, int32_t n, float* rise,
                            float* curve, double* sum) {
  le_pattern_curve(energy, n, rise, curve);
  sum[0] = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    sum[i + 1] = sum[i] + (double)curve[i] * curve[i];
  }
}

/* Where the pattern of a take whose player has finished ends: the length from
 * its last note (which may be the next round's first) to [hi] that scores
 * best without what comes after it; 0 when none does clearly. */
static int32_t le_pattern_rest_line(const float* x, const double* sum,
                                    int32_t n, int32_t note, int32_t hi) {
  int32_t lo = note - 3 * LE_ANALYSIS_PAT_SPREAD;
  if (lo < 8) lo = 8;
  int32_t at = 0;
  double best = -1.0;
  for (int32_t len = lo; len <= hi; len += 4) {
    const double s = le_pattern_score(x, sum, len < n ? len : n, len, 4);
    if (s > best) {
      best = s;
      at = len;
    }
  }
  at = le_pattern_place(x, sum, n, at, 3, 1, &best);
  if (at <= lo || at >= hi) return 0;
  return best >= LE_ANALYSIS_PAT_MIN_SCORE ? at : 0;
}

int32_t le_analysis_pattern_line(const float* energy, int32_t n, int32_t lo,
                                 int32_t hi, int32_t rest, int far,
                                 float* rise, float* curve, double* sum,
                                 int* sure) {
  *sure = 0;
  if (energy == NULL || n < 16 || lo < 8 || hi < lo) return 0;
  le_pattern_load(energy, n, rise, curve, sum);
  const int32_t note = le_pattern_last_note(energy, rise, n);
  if (note >= 0 && n - note >= rest) {
    /* A loop does not end in a rest of more than a third of it. What is
     * silent after that must not count, or a long wait would repeat itself
     * better than the part does; and one held note has no pattern. */
    const int32_t most = note + note / 2;
    const int32_t m = n < most ? n : most;
    int32_t line = 0;
    if (m >= 16) {
      if (m < n) le_pattern_load(energy, m, rise, curve, sum);
      line = le_pattern_rest_line(curve, sum, m, note, hi < most ? hi : most);
    }
    if (line > 0) {
      *sure = 1;
      return line;
    }
    if (m >= 16 && m < n) le_pattern_load(energy, n, rise, curve, sum);
  }
  /* The curve is smooth over LE_ANALYSIS_PAT_SPREAD bins: every fourth
   * length and bin finds the peak, and all of them place it. */
  int32_t at = 0;
  double best = -1.0;
  for (int32_t len = lo; len <= hi; len += 4) {
    const double s = le_pattern_score(curve, sum, n, len, 4);
    if (s > best) {
      best = s;
      at = len;
    }
  }
  at = le_pattern_place(curve, sum, n, at, 3, 0, &best);
  /* A best at an end of the range is the side of a peak outside it. */
  if (at > lo && at < hi && best >= LE_ANALYSIS_PAT_MIN_SCORE) return at;
  if (!far) return 0;
  /* Outward from the head, both ways at once: the first peak clear enough is
   * the nearest. */
  const int32_t st = LE_ANALYSIS_PAT_FAR_STEP;
  double down[2] = {0.0, 0.0}, up[2] = {0.0, 0.0}; /* the last two scores */
  for (int32_t d = 0; d <= n / 3; d += st) {
    for (int way = 0; way < 2; ++way) {
      double* const last = way == 0 ? down : up;
      const int32_t len = way == 0 ? n - d : n + d;
      if (way == 1 && d > n / 5) continue;
      const double s =
          le_pattern_score(curve, sum, len < n ? len : n, len, st);
      if (d >= 2 * st && last[1] >= LE_ANALYSIS_PAT_FAR_SCORE &&
          last[1] > last[0] && last[1] >= s) {
        double score = 0.0;
        const int32_t line = le_pattern_place(
            curve, sum, n, way == 0 ? len + st : len - st, st, 1, &score);
        if (score >= LE_ANALYSIS_PAT_FAR_SCORE) {
          *sure = 1;
          return line;
        }
      }
      last[0] = last[1];
      last[1] = s;
    }
  }
  return 0;
}

/* ---- the worker ---- */

static void le_analysis_clear_estimate(le_analysis* a) {
  a->est_run = 0;
  a->est_ref = 0.0f;
  atomic_store_explicit(&a->a_est_bpm_bits, le_bits(0.0f),
                        memory_order_relaxed);
  atomic_store_explicit(&a->a_est_conf_bits, le_bits(0.0f),
                        memory_order_relaxed);
}

/* Publishes the tracker's estimate once it is confident and steady (see
 * LE_ANALYSIS_EST_CONF), else 0; the confidence as it is. */
static void le_analysis_estimate_hop(le_analysis* a) {
  const float bpm = le_beat_tracker_bpm(a->tracker);
  const float conf = le_beat_tracker_confidence(a->tracker);
  const int32_t hold = LE_ANALYSIS_EST_HOLD_S * a->sample_rate / a->hop;
  float shown = 0.0f;
  if (!(conf >= LE_ANALYSIS_EST_CONF) || !(bpm > 0.0f)) {
    a->est_run = 0;
  } else if (a->est_run == 0 ||
             fabsf(bpm - a->est_ref) > LE_ANALYSIS_EST_DRIFT * a->est_ref) {
    a->est_ref = bpm;
    a->est_run = 1;
  } else {
    a->est_run++;
    if (a->est_run >= hold) shown = bpm;
  }
  atomic_store_explicit(&a->a_est_bpm_bits, le_bits(shown),
                        memory_order_relaxed);
  atomic_store_explicit(&a->a_est_conf_bits, le_bits(conf),
                        memory_order_relaxed);
}

static void le_analysis_clear_grid(le_analysis* a) {
  atomic_store_explicit(&a->a_grid_take, 0u, memory_order_relaxed);
}

static void le_analysis_clear_line(le_analysis* a) {
  atomic_store_explicit(&a->a_line_take, 0u, memory_order_relaxed);
}

/* Finds where the take's pattern ends nearest its head, or 0. [*sure] is
 * 1 when it, not the beat nearest the press, says how long the take is. */
static int32_t le_analysis_find_line(le_analysis* a, int* sure) {
  *sure = 0;
  const int64_t head = a->hops * a->hop;
  const int32_t bin = a->hop / LE_ANALYSIS_PAT_BINS;
  if (head < (int64_t)(LE_ANALYSIS_PAT_MIN_S * a->sample_rate) ||
      a->pat_len < a->hops * LE_ANALYSIS_PAT_BINS) {
    a->far_line = 0;
    return 0;
  }
  /* What a press from now until the next look can mean. */
  const int32_t reach =
      (int32_t)(LE_ANALYSIS_PAT_REACH_S * a->sample_rate) / bin;
  const int32_t lo = a->pat_len - reach;
  const int32_t hi =
      a->pat_len + reach + LE_ANALYSIS_GRID_EVERY * LE_ANALYSIS_PAT_BINS;
  const int look = a->hops / LE_ANALYSIS_GRID_EVERY %
                       LE_ANALYSIS_PAT_FAR_EVERY == 0;
  const int32_t rest = (int32_t)(LE_ANALYSIS_PAT_REST_S * a->sample_rate) / bin;
  const int32_t line = le_analysis_pattern_line(
      a->pat, a->pat_len, lo, hi, rest, look, a->pat_rise, a->pat_curve,
      a->pat_sum, sure);
  /* Between far looks the last one's answer stands. */
  if (line > 0 || look) a->far_line = *sure ? line * bin : 0;
  if (line > 0) return line * bin;
  *sure = a->far_line > 0;
  return a->far_line;
}

/* Fits the take's grid again and publishes it, or withdraws it. A pattern
 * the beat does not agree with replaces it: the beat found is then not the
 * take's (a dotted note's, or an average of uneven strums). */
static void le_analysis_grid_update(le_analysis* a) {
  const double coarse = le_analysis_coarse_beat(a->odf, a->odf_len, a->hop,
                                                a->sample_rate);
  double period = 0.0;
  if (!(coarse > 0.0) ||
      !le_analysis_fit_grid(a->onsets, a->onset_len, coarse, &period)) {
    period = 0.0;
  }
  int sure = 0;
  int32_t line = le_analysis_find_line(a, &sure);
  int agrees = 0;
  if (line > 0 && period > 0.0) {
    const double beat = (double)llround(line / period) * period;
    agrees = fabs(line - beat) <= LE_ANALYSIS_PAT_AGREE_S * a->sample_rate;
    /* Far from the loop's end the nearest beat is not the end: the pattern
     * says which beat is, and the beat places it. */
    if (agrees && sure) line = (int32_t)llround(beat);
  }
  const int use_line = line > 0 && (!agrees || sure);
  if (use_line) {
    atomic_store_explicit(&a->a_line, line, memory_order_relaxed);
    atomic_store_explicit(&a->a_line_take, a->take_seen,
                          memory_order_release);
  } else {
    le_analysis_clear_line(a);
  }
  if (period > 0.0 && (!use_line || agrees)) {
    atomic_store_explicit(&a->a_grid_period_bits, le_bits((float)period),
                          memory_order_relaxed);
    atomic_store_explicit(&a->a_grid_take, a->take_seen,
                          memory_order_release);
  } else {
    le_analysis_clear_grid(a);
  }
}

/* The hop just stepped: its energy bins, and an onset at the hop before it
 * when that hop's strength peaks, timed to the bin where the energy rises
 * most in the hops around it. */
static void le_analysis_grid_hop(le_analysis* a, float strength) {
  const int32_t bph = a->env_per_hop;
  const int32_t ring = bph * LE_ANALYSIS_ENV_HOPS;
  const int64_t c = a->hops; /* this hop */
  for (int32_t b = 0; b < bph; ++b) {
    double e = 0.0;
    const float* s = a->hop_buf + b * LE_ANALYSIS_ENV_BIN;
    for (int32_t i = 0; i < LE_ANALYSIS_ENV_BIN; ++i) e += (double)s[i] * s[i];
    a->env[(c * bph + b) % ring] = (float)e;
  }
  const int32_t pb = a->hop / LE_ANALYSIS_PAT_BINS;
  if (a->pat_len + LE_ANALYSIS_PAT_BINS <= a->pat_cap) {
    float last = a->pat_last;
    for (int32_t b = 0; b < LE_ANALYSIS_PAT_BINS; ++b) {
      float e = 0.0f;
      for (int32_t i = 0; i < pb; ++i) {
        const float s = a->hop_buf[b * pb + i];
        e += (s - last) * (s - last);
        last = s;
      }
      a->pat[a->pat_len++] = e / (float)pb;
    }
    a->pat_last = last;
  }
  a->hops++;
  a->odf_sum += strength;
  const int32_t n = a->odf_len;
  if (n >= 3 && a->onset_len < a->onset_cap) {
    const float prev = a->odf[n - 3], mid = a->odf[n - 2], now = a->odf[n - 1];
    const double thr = 1.5 * a->odf_sum / (double)a->hops;
    if (mid > prev && mid >= now && mid > thr && mid > 1e-6f) {
      /* The bins of the hop before the peak, the peak's and this one. */
      const int64_t first = (c - 2) * bph, last = (c + 1) * bph;
      int64_t at = -1;
      float rise = 0.0f;
      for (int64_t b = first < 0 ? 0 : first; b < last; ++b) {
        const float before = b == 0 ? 0.0f : a->env[(b - 1) % ring];
        const float r = a->env[b % ring] - before;
        if (r > rise) {
          rise = r;
          at = b;
        }
      }
      if (at >= 0) {
        const double t = (double)at * LE_ANALYSIS_ENV_BIN;
        const double gap = LE_ANALYSIS_ONSET_GAP_S * a->sample_rate;
        if (a->onset_len == 0 || t - a->onsets[a->onset_len - 1] >= gap) {
          a->onsets[a->onset_len++] = t;
        }
      }
    }
  }
  if (a->hops % LE_ANALYSIS_GRID_EVERY == 0 &&
      a->hops * a->hop >= (int64_t)LE_ANALYSIS_GRID_MIN_S * a->sample_rate) {
    le_analysis_grid_update(a);
  }
}

static void le_analysis_new_take(le_analysis* a) {
  a->take_seen++;
  a->hop_fill = 0;
  a->odf_len = 0;
  a->onset_len = 0;
  a->hops = 0;
  a->odf_sum = 0.0;
  memset(a->env, 0,
         (size_t)a->env_per_hop * LE_ANALYSIS_ENV_HOPS * sizeof(float));
  a->pat_len = 0;
  a->far_line = 0;
  a->pat_last = 0.0f;
  le_analysis_clear_grid(a);
  le_analysis_clear_line(a);
  le_onset_odf_free(a->odf_maker);
  a->odf_maker = le_onset_odf_new(a->win, a->hop);
  le_beat_tracker_free(a->tracker);
  a->tracker = le_beat_tracker_new(a->win, a->hop, a->sample_rate);
  le_analysis_clear_estimate(a);
}

static void le_analysis_hop(le_analysis* a) {
  if (a->odf_maker != NULL && a->odf_len < a->odf_cap) {
    const float strength = le_onset_odf_step(a->odf_maker, a->hop_buf);
    a->odf[a->odf_len++] = strength;
    le_analysis_grid_hop(a, strength);
  }
  if (a->tracker != NULL) {
    le_beat_tracker_step(a->tracker, a->hop_buf);
    le_analysis_estimate_hop(a);
  }
}

/* Drains the ring; returns whether it popped anything. */
static int le_analysis_drain(le_analysis* a) {
  int any = 0;
  for (;;) {
    const size_t got =
        le_audio_ring_pop(&a->ring, a->chunk, LE_ANALYSIS_CHUNK);
    if (got == 0) break;
    any = 1;
    for (size_t i = 0; i < got; ++i) {
      const float s = a->chunk[i];
      if (isnan(s)) { /* a take's begin marker */
        le_analysis_new_take(a);
        continue;
      }
      if (a->take_seen == 0) continue;
      a->hop_buf[a->hop_fill++] = s;
      if (a->hop_fill == a->hop) {
        le_analysis_hop(a);
        a->hop_fill = 0;
      }
    }
  }
  return any;
}

static void le_analysis_answer(le_analysis* a) {
  const uint32_t seq =
      atomic_load_explicit(&a->a_end_seq, memory_order_acquire);
  if (seq == a->handled_end) return;
  const uint32_t take =
      atomic_load_explicit(&a->a_end_take, memory_order_relaxed);
  /* Everything the take pushed came before its end: drained by now. */
  (void)le_analysis_drain(a);
  if (take != a->take_seen) return; /* its marker is not through yet */
  int32_t bars = 0;
  if (!atomic_load_explicit(&a->a_end_dropped, memory_order_relaxed)) {
    bars = le_analysis_choose_bars(
        a->odf, a->odf_len, a->hop,
        atomic_load_explicit(&a->a_end_len, memory_order_relaxed),
        atomic_load_explicit(&a->a_end_num, memory_order_relaxed),
        a->sample_rate);
  }
  a->handled_end = seq;
  le_analysis_clear_estimate(a); /* the take is over: no estimate is live */
  le_analysis_clear_grid(a);
  le_analysis_clear_line(a);
  atomic_store_explicit(&a->a_result_bars, bars, memory_order_relaxed);
  atomic_store_explicit(&a->a_result_seq, seq, memory_order_release);
}

static void* le_analysis_main(void* arg) {
  le_analysis* a = (le_analysis*)arg;
  while (!atomic_load_explicit(&a->a_stop, memory_order_acquire)) {
    (void)le_analysis_drain(a);
    le_analysis_answer(a);
    const struct timespec ts = {0, LE_ANALYSIS_PERIOD_NS};
    nanosleep(&ts, NULL);
  }
  return NULL;
}

/* ---- lifecycle ---- */

/* The hop nearest 10.7 ms (512 at 48 kHz), a power of two. */
static int32_t le_analysis_hop_for(int32_t sample_rate) {
  int32_t hop = 64;
  while (hop * 2 <= sample_rate / 70) hop *= 2;
  return hop;
}

le_analysis* le_analysis_create(int32_t sample_rate, int32_t max_loop_frames) {
  if (sample_rate <= 0 || max_loop_frames <= 0) return NULL;
  /* The audio thread writes this struct (the take counter, the end, the
   * drop flag): from the fork-shielded, prefaulted allocator, so a fork in
   * the app never leaves a copy-on-write page for the callback to fault on
   * (rt_alloc.h). The worker's own buffers below are never touched by it. */
  le_analysis* a = (le_analysis*)le_rt_alloc_prefaulted(sizeof(le_analysis));
  if (a == NULL) return NULL;
  memset(a, 0, sizeof(le_analysis));
  a->sample_rate = sample_rate;
  a->hop = le_analysis_hop_for(sample_rate);
  a->win = a->hop * 2;
  a->odf_cap = max_loop_frames / a->hop + 2;
  a->odf = (float*)calloc((size_t)a->odf_cap, sizeof(float));
  a->hop_buf = (float*)calloc((size_t)a->hop, sizeof(float));
  a->chunk = (float*)calloc(LE_ANALYSIS_CHUNK, sizeof(float));
  a->env_per_hop = a->hop / LE_ANALYSIS_ENV_BIN;
  a->env = (float*)calloc((size_t)a->env_per_hop * LE_ANALYSIS_ENV_HOPS,
                          sizeof(float));
  /* At most one onset per LE_ANALYSIS_ONSET_GAP_S, so per hop. */
  a->onset_cap = a->odf_cap;
  a->onsets = (double*)calloc((size_t)a->onset_cap, sizeof(double));
  const int32_t longest = LE_ANALYSIS_PAT_MAX_S * sample_rate;
  a->pat_cap = (max_loop_frames < longest ? max_loop_frames : longest) /
                   a->hop * LE_ANALYSIS_PAT_BINS +
               LE_ANALYSIS_PAT_BINS;
  a->pat = (float*)calloc((size_t)a->pat_cap, sizeof(float));
  a->pat_rise = (float*)calloc((size_t)a->pat_cap, sizeof(float));
  a->pat_curve = (float*)calloc((size_t)a->pat_cap, sizeof(float));
  a->pat_sum = (double*)calloc((size_t)a->pat_cap + 1, sizeof(double));
  if (a->odf == NULL || a->hop_buf == NULL || a->chunk == NULL ||
      a->env == NULL || a->onsets == NULL || a->pat == NULL ||
      a->pat_rise == NULL || a->pat_curve == NULL || a->pat_sum == NULL ||
      !le_audio_ring_alloc(&a->ring, LE_ANALYSIS_RING)) {
    le_analysis_destroy(a);
    return NULL;
  }
  a->running = pthread_create(&a->thread, NULL, le_analysis_main, a) == 0;
  if (!a->running) {
    le_analysis_destroy(a);
    return NULL;
  }
  return a;
}

void le_analysis_destroy(le_analysis* a) {
  if (a == NULL) return;
  if (a->running) {
    atomic_store_explicit(&a->a_stop, 1, memory_order_release);
    pthread_join(a->thread, NULL);
  }
  le_onset_odf_free(a->odf_maker);
  le_beat_tracker_free(a->tracker);
  le_audio_ring_release(&a->ring);
  free(a->odf);
  free(a->hop_buf);
  free(a->chunk);
  free(a->env);
  free(a->onsets);
  free(a->pat);
  free(a->pat_rise);
  free(a->pat_curve);
  free(a->pat_sum);
  le_rt_free(a);
}

/* ---- the audio thread ---- */

void le_analysis_begin(le_analysis* a) {
  if (a == NULL) return;
  const float marker = NAN;
  a->dropped = !le_audio_ring_push_frame(&a->ring, &marker, 1);
  atomic_fetch_add_explicit(&a->a_take, 1u, memory_order_relaxed);
}

void le_analysis_push(le_analysis* a, const float* mono, int32_t n) {
  if (a == NULL || n <= 0) return;
  if (!le_audio_ring_push_frame(&a->ring, mono, (size_t)n)) a->dropped = 1;
}

void le_analysis_end(le_analysis* a, int32_t len, int32_t ts_num) {
  if (a == NULL) return;
  atomic_store_explicit(&a->a_end_len, len, memory_order_relaxed);
  atomic_store_explicit(&a->a_end_num, ts_num, memory_order_relaxed);
  atomic_store_explicit(&a->a_end_dropped, a->dropped, memory_order_relaxed);
  atomic_store_explicit(
      &a->a_end_take,
      atomic_load_explicit(&a->a_take, memory_order_relaxed),
      memory_order_relaxed);
  a->end_seq++;
  atomic_store_explicit(&a->a_end_seq, a->end_seq, memory_order_release);
}

void le_analysis_abort(le_analysis* a) {
  if (a == NULL) return;
  /* A begin with nothing after it: the worker restarts and answers none. */
  const float marker = NAN;
  (void)le_audio_ring_push_frame(&a->ring, &marker, 1);
  atomic_fetch_add_explicit(&a->a_take, 1u, memory_order_relaxed);
}

int le_analysis_result(le_analysis* a, int32_t* bars) {
  if (a == NULL) return 1; /* no analysis: nothing to wait for */
  if (atomic_load_explicit(&a->a_result_seq, memory_order_acquire) !=
      a->end_seq) {
    return 0;
  }
  *bars = atomic_load_explicit(&a->a_result_bars, memory_order_relaxed);
  return 1;
}

int le_analysis_grid(le_analysis* a, float* period) {
  *period = 0.0f;
  if (a == NULL || a->dropped) return 0; /* gaps in the take shift its beat */
  const uint32_t take = atomic_load_explicit(&a->a_take, memory_order_relaxed);
  if (take == 0 ||
      atomic_load_explicit(&a->a_grid_take, memory_order_acquire) != take) {
    return 0;
  }
  *period = le_float(atomic_load_explicit(&a->a_grid_period_bits,
                                          memory_order_relaxed));
  return *period > 0.0f;
}

int le_analysis_line(le_analysis* a, int32_t* line) {
  *line = 0;
  if (a == NULL || a->dropped) return 0;
  const uint32_t take = atomic_load_explicit(&a->a_take, memory_order_relaxed);
  if (take == 0 ||
      atomic_load_explicit(&a->a_line_take, memory_order_acquire) != take) {
    return 0;
  }
  *line = atomic_load_explicit(&a->a_line, memory_order_relaxed);
  return *line > 0;
}

void le_analysis_estimate(le_analysis* a, float* bpm, float* confidence) {
  *bpm = 0.0f;
  *confidence = 0.0f;
  if (a == NULL) return;
  *bpm = le_float(atomic_load_explicit(&a->a_est_bpm_bits,
                                       memory_order_relaxed));
  *confidence = le_float(atomic_load_explicit(&a->a_est_conf_bits,
                                              memory_order_relaxed));
}
