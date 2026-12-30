/* loudness.c — see loudness.h. */
#include "loudness.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* The limiter the owner chose by ear (SEG-350): full reduction is reached in
 * a straight line over the 3 ms before a peak, and given back in a straight
 * line over the 80 ms after it. */
#define LE_LOUD_ATTACK_MS 3
#define LE_LOUD_RELEASE_MS 80

enum {
  /* Frames worked on at once. */
  LE_LOUD_BLOCK = 1024,
  /* The interpolator that reads the peaks between two samples: 3 points of
   * LE_LOUD_TAPS taps each. */
  LE_LOUD_TAPS = 32,
  LE_LOUD_CENTRE = LE_LOUD_TAPS / 2 - 1,
  LE_LOUD_POINTS = 3,
  /* The meter's gain curves move once a step, 100 steps to the 100 ms that a
   * block moves by. */
  LE_LOUD_STEPS = 100,
  LE_LOUD_HOPS = 4, /* 100 ms hops in a 400 ms block */
  LE_LOUD_AHEAD = LE_LOUD_ATTACK_MS, /* the lookahead, in steps */
  /* Block loudness is counted in bins of 0.1 LU from the absolute gate up.
   * The top one is over anything the ceiling lets through. */
  LE_LOUD_BINS = 800,
};
#define LE_LOUD_GATE_LUFS (-70.0)
#define LE_LOUD_BIN_LU 0.1

/* ---- peaks ---- */

/* The recording as it is read: the last frames of each channel, and how high
 * the wave goes between each frame and the next. */
typedef struct le_loud_peaks {
  int32_t channels;
  float taps[LE_LOUD_POINTS][LE_LOUD_TAPS];
  float wave[2][LE_LOUD_TAPS - 1 + LE_LOUD_BLOCK];
  float peak[LE_LOUD_BLOCK];
} le_loud_peaks;

static double loud_bessel_i0(double x) {
  double sum = 1.0, term = 1.0;
  for (int k = 1; k < 32; ++k) {
    term *= (x / (2.0 * k)) * (x / (2.0 * k));
    sum += term;
  }
  return sum;
}

static void loud_peaks_init(le_loud_peaks* p, int32_t channels) {
  p->channels = channels;
  const double beta = 6.0;
  for (int point = 0; point < LE_LOUD_POINTS; ++point) {
    const double at = LE_LOUD_CENTRE + (point + 1) / 4.0;
    double h[LE_LOUD_TAPS], sum = 0.0;
    for (int k = 0; k < LE_LOUD_TAPS; ++k) {
      const double t = k - at;
      const double u = t / (LE_LOUD_TAPS / 2.0);
      h[k] = sin(M_PI * t) / (M_PI * t) *
             loud_bessel_i0(beta * sqrt(fmax(0.0, 1.0 - u * u)));
      sum += h[k];
    }
    for (int k = 0; k < LE_LOUD_TAPS; ++k) {
      p->taps[point][k] = (float)(h[k] / sum);
    }
  }
}

/* Reads `frames` (at most a block) more; NULL is silence. Frame i of the
 * block is then wave[c][LE_LOUD_CENTRE + i], and peak[i] the highest the wave
 * goes on any channel from that frame up to the next. */
static void loud_peaks_push(le_loud_peaks* p, const float* in,
                            int32_t frames) {
  memset(p->peak, 0, sizeof(p->peak));
  for (int32_t c = 0; c < p->channels; ++c) {
    float* wave = p->wave[c];
    float* fresh = wave + LE_LOUD_TAPS - 1;
    if (in == NULL) {
      memset(fresh, 0, (size_t)frames * sizeof(float));
    } else {
      for (int32_t i = 0; i < frames; ++i) {
        const float x = in[i * p->channels + c];
        /* A comparison with NaN is false. */
        fresh[i] = fabsf(x) <= LE_LOUD_MAX_SAMPLE ? x : 0.0f;
      }
    }
    for (int32_t i = 0; i < frames; ++i) {
      const float a = fabsf(wave[LE_LOUD_CENTRE + i]);
      p->peak[i] = a > p->peak[i] ? a : p->peak[i];
    }
    for (int point = 0; point < LE_LOUD_POINTS; ++point) {
      float between[LE_LOUD_BLOCK] = {0};
      for (int k = 0; k < LE_LOUD_TAPS; ++k) {
        const float h = p->taps[point][k];
        const float* w = wave + k;
        for (int32_t i = 0; i < frames; ++i) between[i] += h * w[i];
      }
      for (int32_t i = 0; i < frames; ++i) {
        const float a = fabsf(between[i]);
        p->peak[i] = a > p->peak[i] ? a : p->peak[i];
      }
    }
  }
}

/* Makes room for the next block. */
static void loud_peaks_shift(le_loud_peaks* p, int32_t frames) {
  for (int32_t c = 0; c < p->channels; ++c) {
    memmove(p->wave[c], p->wave[c] + frames,
            (LE_LOUD_TAPS - 1) * sizeof(float));
  }
}

static int loud_format_ok(int32_t sample_rate, int32_t channels) {
  return sample_rate >= 8000 && sample_rate <= 192000 &&
         (channels == 1 || channels == 2);
}

/* ---- the meter ---- */

typedef struct le_loud_biquad {
  double b0, b1, b2, a1, a2;
  double z1[2], z2[2];
} le_loud_biquad;

struct le_loud_meter {
  le_loud_peaks peaks;
  le_loud_biquad shelf, highpass; /* the K weighting */
  double weight;                  /* of a channel's power */

  int32_t hop;      /* frames in 100 ms */
  int32_t hop_at;   /* frames of the hop heard */
  int32_t step;     /* the step of the hop it is in */
  int32_t step_end; /* where that ends */
  double step_energy;
  float step_peak;

  /* The last steps: a gain curve sees the peaks of the steps ahead. */
  double energies[LE_LOUD_AHEAD + 1];
  float highs[LE_LOUD_AHEAD + 1];
  int64_t steps;

  /* One of each for every candidate gain. */
  float limit[LE_LOUD_CANDIDATES]; /* the peak it can take unlimited */
  float curve[LE_LOUD_CANDIDATES];
  float rise[LE_LOUD_CANDIDATES];
  float past[LE_LOUD_AHEAD][LE_LOUD_CANDIDATES];
  double hops[LE_LOUD_HOPS][LE_LOUD_CANDIDATES];
  uint32_t count[LE_LOUD_CANDIDATES][LE_LOUD_BINS];
  double power[LE_LOUD_CANDIDATES][LE_LOUD_BINS];
};

/* The two filters of BS.1770's K weighting, whose tables are for 48 kHz only,
 * from the analogue filters behind them. */
static void loud_k_weighting(le_loud_meter* m, double rate) {
  {
    const double k = tan(M_PI * 1681.974450955533 / rate);
    const double q = 0.7071752369554196;
    const double vh = pow(10.0, 3.999843853973347 / 20.0);
    const double vb = pow(vh, 0.4996667741545416);
    const double a0 = 1.0 + k / q + k * k;
    m->shelf.b0 = (vh + vb * k / q + k * k) / a0;
    m->shelf.b1 = 2.0 * (k * k - vh) / a0;
    m->shelf.b2 = (vh - vb * k / q + k * k) / a0;
    m->shelf.a1 = 2.0 * (k * k - 1.0) / a0;
    m->shelf.a2 = (1.0 - k / q + k * k) / a0;
  }
  {
    const double k = tan(M_PI * 38.13547087602444 / rate);
    const double q = 0.5003270373238773;
    const double a0 = 1.0 + k / q + k * k;
    m->highpass.b0 = 1.0;
    m->highpass.b1 = -2.0;
    m->highpass.b2 = 1.0;
    m->highpass.a1 = 2.0 * (k * k - 1.0) / a0;
    m->highpass.a2 = (1.0 - k / q + k * k) / a0;
  }
}

static inline double loud_biquad(le_loud_biquad* f, int32_t c, double x) {
  const double y = f->b0 * x + f->z1[c];
  f->z1[c] = f->b1 * x - f->a1 * y + f->z2[c];
  f->z2[c] = f->b2 * x - f->a2 * y;
  return y;
}

static int32_t loud_step_end(const le_loud_meter* m) {
  return (int32_t)((int64_t)(m->step + 1) * m->hop / LE_LOUD_STEPS);
}

le_loud_meter* le_loud_meter_new(int32_t sample_rate, int32_t channels) {
  if (!loud_format_ok(sample_rate, channels)) return NULL;
  le_loud_meter* m = (le_loud_meter*)calloc(1, sizeof(*m));
  if (m == NULL) return NULL;
  loud_peaks_init(&m->peaks, channels);
  loud_k_weighting(m, sample_rate);
  m->weight = channels == 1 ? 2.0 : 1.0;
  m->hop = sample_rate / 10;
  m->step_end = loud_step_end(m);
  for (int g = 0; g < LE_LOUD_CANDIDATES; ++g) {
    m->limit[g] = (float)pow(
        10.0, (LE_LOUD_CEILING_DB - LE_LOUD_MIN_GAIN_DB - g) / 20.0);
    m->curve[g] = 1.0f;
    for (int s = 0; s < LE_LOUD_AHEAD; ++s) m->past[s][g] = 1.0f;
  }
  return m;
}

void le_loud_meter_free(le_loud_meter* m) { free(m); }

static double loud_db_gain(double db) { return pow(10.0, db / 20.0); }
static double loud_lufs(double power) {
  return power > 0.0 ? -0.691 + 10.0 * log10(power) : -INFINITY;
}

/* A 100 ms hop is over: the block of the last four counts, for each gain. */
static void loud_meter_hop(le_loud_meter* m, int64_t hops) {
  if (hops >= LE_LOUD_HOPS) {
    for (int g = 0; g < LE_LOUD_CANDIDATES; ++g) {
      double power = 0.0;
      for (int h = 0; h < LE_LOUD_HOPS; ++h) power += m->hops[h][g];
      const double gain = loud_db_gain(LE_LOUD_MIN_GAIN_DB + g);
      power *= m->weight * gain * gain / ((double)LE_LOUD_HOPS * m->hop);
      const double lufs = loud_lufs(power);
      if (!(lufs > LE_LOUD_GATE_LUFS)) continue;
      int bin = (int)((lufs - LE_LOUD_GATE_LUFS) / LE_LOUD_BIN_LU);
      if (bin >= LE_LOUD_BINS) bin = LE_LOUD_BINS - 1;
      m->count[g][bin]++;
      m->power[g][bin] += power;
    }
  }
  memset(m->hops[hops % LE_LOUD_HOPS], 0, sizeof(m->hops[0]));
}

/* A step is over. The one LE_LOUD_AHEAD before it can be judged now: the
 * limiter below, with a step for a frame, for every gain. */
static void loud_meter_step(le_loud_meter* m) {
  const int64_t now = m->steps++;
  m->energies[now % (LE_LOUD_AHEAD + 1)] = m->step_energy;
  m->highs[now % (LE_LOUD_AHEAD + 1)] = m->step_peak;
  m->step_energy = 0.0;
  m->step_peak = 0.0f;
  const int64_t at = now - LE_LOUD_AHEAD;
  if (at < 0) return;

  float high = 0.0f;
  for (int s = 0; s <= LE_LOUD_AHEAD; ++s) {
    high = m->highs[s] > high ? m->highs[s] : high;
  }
  const double energy = m->energies[at % (LE_LOUD_AHEAD + 1)];
  const float rise_by = 1.0f / LE_LOUD_RELEASE_MS;
  float* past = m->past[at % LE_LOUD_AHEAD];
  double* sum = m->hops[(at / LE_LOUD_STEPS) % LE_LOUD_HOPS];
  float smooth[LE_LOUD_CANDIDATES] = {0};
  for (int g = 0; g < LE_LOUD_CANDIDATES; ++g) {
    const float need = m->limit[g] < high ? m->limit[g] / high : 1.0f;
    const float risen = m->curve[g] + m->rise[g];
    m->rise[g] = need < risen ? (1.0f - need) * rise_by : m->rise[g];
    m->curve[g] = need < risen ? need : risen;
    past[g] = m->curve[g];
  }
  for (int s = 0; s < LE_LOUD_AHEAD; ++s) {
    for (int g = 0; g < LE_LOUD_CANDIDATES; ++g) smooth[g] += m->past[s][g];
  }
  for (int g = 0; g < LE_LOUD_CANDIDATES; ++g) {
    const double by = smooth[g] / LE_LOUD_AHEAD;
    sum[g] += energy * by * by;
  }
  if ((at + 1) % LE_LOUD_STEPS == 0) loud_meter_hop(m, (at + 1) / LE_LOUD_STEPS);
}

void le_loud_meter_push(le_loud_meter* m, const float* in, int32_t frames) {
  const int32_t channels = m->peaks.channels;
  while (frames > 0) {
    const int32_t n = frames < LE_LOUD_BLOCK ? frames : LE_LOUD_BLOCK;
    loud_peaks_push(&m->peaks, in, n);
    for (int32_t i = 0; i < n; ++i) {
      for (int32_t c = 0; c < channels; ++c) {
        const double x = m->peaks.wave[c][LE_LOUD_CENTRE + i];
        const double y =
            loud_biquad(&m->highpass, c, loud_biquad(&m->shelf, c, x));
        m->step_energy += y * y;
      }
      const float peak = m->peaks.peak[i];
      m->step_peak = peak > m->step_peak ? peak : m->step_peak;
      if (++m->hop_at < m->step_end) continue;
      loud_meter_step(m);
      if (++m->step == LE_LOUD_STEPS) m->step = m->hop_at = 0;
      m->step_end = loud_step_end(m);
    }
    loud_peaks_shift(&m->peaks, n);
    if (in != NULL) in += (size_t)n * (size_t)channels;
    frames -= n;
  }
}

/* The gated loudness of one candidate's blocks. */
static double loud_gated(const le_loud_meter* m, int g) {
  uint64_t count = 0;
  double power = 0.0;
  for (int b = 0; b < LE_LOUD_BINS; ++b) {
    count += m->count[g][b];
    power += m->power[g][b];
  }
  if (count == 0) return -INFINITY;
  const double gate = loud_lufs(power / (double)count) - 10.0;
  const double from = (gate - LE_LOUD_GATE_LUFS) / LE_LOUD_BIN_LU;
  count = 0;
  power = 0.0;
  for (int b = from > 0.0 ? (int)from : 0; b < LE_LOUD_BINS; ++b) {
    count += m->count[g][b];
    power += m->power[g][b];
  }
  return count == 0 ? -INFINITY : loud_lufs(power / (double)count);
}

double le_loud_meter_result(const le_loud_meter* m, int32_t gain_db) {
  if (gain_db < LE_LOUD_MIN_GAIN_DB || gain_db > LE_LOUD_MAX_GAIN_DB) {
    return -INFINITY;
  }
  return loud_gated(m, gain_db - LE_LOUD_MIN_GAIN_DB);
}

double le_loud_meter_gain(le_loud_meter* m) {
  /* The frames still in the interpolator, and the steps the curves have
   * ahead of them. */
  le_loud_meter_push(m, NULL, LE_LOUD_TAPS - 1 - LE_LOUD_CENTRE +
                                  LE_LOUD_AHEAD * (m->hop / LE_LOUD_STEPS + 1));
  if (!isfinite(le_loud_meter_result(m, 0))) return 1.0;
  double below = -INFINITY;
  for (int32_t db = LE_LOUD_MIN_GAIN_DB; db <= LE_LOUD_MAX_GAIN_DB; ++db) {
    const double lufs = le_loud_meter_result(m, db);
    if (lufs >= LE_LOUD_TARGET_LUFS) {
      const double back = isfinite(below) && lufs > below
                              ? (lufs - LE_LOUD_TARGET_LUFS) / (lufs - below)
                              : 0.0;
      return loud_db_gain(db - back);
    }
    below = lufs;
  }
  return loud_db_gain(LE_LOUD_MAX_GAIN_DB);
}

/* ---- the limiter ---- */

struct le_loud_limiter {
  le_loud_peaks peaks;
  float gain;
  double limit; /* the peak of the recording that needs no limiting */
  int32_t ahead;
  int64_t frame; /* the frame read last; the one written is `ahead` before */
  int64_t wait;  /* frames until the first one is written */

  /* The peaks that are the highest from there on, in the window: the first
   * is the highest of all. */
  int32_t window;
  int64_t* high_at;
  float* high;
  int32_t first, held;

  double curve, rise, rise_by;
  double* past; /* the last ahead + 1 of the curve, whose mean is applied */
  double sum;
  float* wave; /* the last ahead + 1 frames */
};

le_loud_limiter* le_loud_limiter_new(int32_t sample_rate, int32_t channels,
                                     double gain) {
  if (!loud_format_ok(sample_rate, channels)) return NULL;
  le_loud_limiter* l = (le_loud_limiter*)calloc(1, sizeof(*l));
  if (l == NULL) return NULL;
  loud_peaks_init(&l->peaks, channels);
  l->gain = (float)gain;
  l->limit = loud_db_gain(LE_LOUD_CEILING_DB) / gain;
  l->ahead = sample_rate * LE_LOUD_ATTACK_MS / 1000;
  l->window = l->ahead + 2;
  l->curve = 1.0;
  l->rise_by = 1000.0 / ((double)LE_LOUD_RELEASE_MS * sample_rate);
  l->wait = LE_LOUD_TAPS - 1 - LE_LOUD_CENTRE + l->ahead;
  const size_t kept = (size_t)l->ahead + 1;
  l->high_at = (int64_t*)calloc((size_t)l->window, sizeof(int64_t));
  l->high = (float*)calloc((size_t)l->window, sizeof(float));
  l->past = (double*)calloc(kept, sizeof(double));
  l->wave = (float*)calloc(kept * (size_t)channels, sizeof(float));
  if (l->high_at == NULL || l->high == NULL || l->past == NULL ||
      l->wave == NULL) {
    le_loud_limiter_free(l);
    return NULL;
  }
  for (size_t i = 0; i < kept; ++i) l->past[i] = 1.0;
  l->sum = (double)kept;
  return l;
}

void le_loud_limiter_free(le_loud_limiter* l) {
  if (l == NULL) return;
  free(l->high_at);
  free(l->high);
  free(l->past);
  free(l->wave);
  free(l);
}

/* The highest peak from the frame before the one that is written to the one
 * read last, `peak`. */
static float loud_limiter_high(le_loud_limiter* l, float peak) {
  while (l->held > 0 &&
         l->high[(l->first + l->held - 1) % l->window] <= peak) {
    l->held--;
  }
  if (l->held > 0 && l->high_at[l->first] <= l->frame - l->window) {
    l->first = (l->first + 1) % l->window;
    l->held--;
  }
  const int32_t last = (l->first + l->held) % l->window;
  l->high_at[last] = l->frame;
  l->high[last] = peak;
  l->held++;
  return l->high[l->first];
}

int32_t le_loud_limiter_push(le_loud_limiter* l, const float* in,
                             int32_t frames, float* out) {
  const int32_t channels = l->peaks.channels;
  const int32_t kept = l->ahead + 1;
  int32_t written = 0;
  while (frames > 0) {
    const int32_t n = frames < LE_LOUD_BLOCK ? frames : LE_LOUD_BLOCK;
    loud_peaks_push(&l->peaks, in, n);
    for (int32_t i = 0; i < n; ++i) {
      const double high = loud_limiter_high(l, l->peaks.peak[i]);
      /* Every value of the curve in the `ahead` frames before a peak is as
       * low as that peak needs, so their mean is too. */
      const double need = high > l->limit ? l->limit / high : 1.0;
      const double risen = l->curve + l->rise;
      if (need < risen) {
        l->curve = need;
        l->rise = (1.0 - need) * l->rise_by;
      } else {
        l->curve = risen;
      }
      const int32_t at = (int32_t)(l->frame % kept);
      l->sum += l->curve - l->past[at];
      l->past[at] = l->curve;
      /* The oldest frame kept is the one that is written. */
      const int32_t from = (int32_t)((l->frame + 1) % kept);
      const float by = l->gain * (float)(l->sum / kept);
      for (int32_t c = 0; c < channels; ++c) {
        l->wave[at * channels + c] = l->peaks.wave[c][LE_LOUD_CENTRE + i];
        out[written * channels + c] = l->wave[from * channels + c] * by;
      }
      l->frame++;
      if (l->wait > 0) {
        l->wait--;
      } else {
        written++;
      }
    }
    loud_peaks_shift(&l->peaks, n);
    if (in != NULL) in += (size_t)n * (size_t)channels;
    frames -= n;
  }
  return written;
}
