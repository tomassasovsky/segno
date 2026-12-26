/* engine_quantize.c — see engine_quantize.h (SEG-306). */
#include "engine_quantize.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "../stretch/le_stretch.h"
#include "le_aubio.h"

/* ---- finding the hits ---- */

/* The detector's hop, and the bins a hit is timed to inside it: as the first
 * take's beat analysis has them (engine_analysis.c). */
#define HOP_S (512.0 / 48000.0)
#define ENV_BIN 32
/* Two hits closer than this are one. */
#define HIT_GAP_S 0.05
/* A hit rises above this many times the mean around it, over this long. An
 * input with nothing played on it reaches twice its own mean. */
#define HIT_OVER_MEAN 2.5
#define HIT_MEAN_S 0.5
/* and reaches this share of the loop's strongest: the detector reads the hiss
 * under a quiet passage as rises too. */
#define HIT_FLOOR 0.03
/* and this much of what sounds: a held low note beats with the hops, which
 * reads as small steady rises (at most 0.16; played notes give 0.45 on). */
#define HIT_OF_SOUND 0.3

static int32_t hop_frames(int32_t sample_rate) {
  const int32_t bins = (int32_t)lround(HOP_S * sample_rate / ENV_BIN);
  /* aubio's FFT takes a power of two. */
  int32_t hop = ENV_BIN;
  while (hop * 2 <= bins * ENV_BIN) hop *= 2;
  return hop;
}

int32_t le_quantize_max_hits(int32_t frames, int32_t sample_rate) {
  if (frames <= 0 || sample_rate <= 0) return 0;
  return (int32_t)(frames / (HIT_GAP_S * sample_rate)) + 2;
}

/* Frame `k` of the loop's planes summed: wrapped when cyclic, else silence
 * past either end. */
static float sum_at(const float* const* in, int32_t channels, int32_t frames,
                    int32_t cyclic, int64_t k) {
  if (k < 0 || k >= frames) {
    if (!cyclic) return 0.0f;
    k %= frames;
    if (k < 0) k += frames;
  }
  float s = 0.0f;
  for (int32_t c = 0; c < channels; ++c) s += in[c][k];
  return s;
}

int32_t le_quantize_find_hits(const float* const* in, int32_t channels,
                              int32_t frames, int32_t sample_rate,
                              int32_t cyclic, le_quantize_hit* out,
                              int32_t cap) {
  if (in == NULL || out == NULL || channels < 1 || frames < 1 ||
      sample_rate < 8000 || cap < 0) {
    return LE_QUANTIZE_ERR_INVALID;
  }
  const int32_t hop = hop_frames(sample_rate);
  const int32_t bph = hop / ENV_BIN;
  /* Hops of lead-in and run-out, so a hit on the loop's first frame is judged
   * against what plays before it. */
  const int32_t lead = 4;
  const int32_t hops = frames / hop + 2 * lead + 1;
  float* buf = (float*)malloc((size_t)hop * sizeof(float));
  float* odf = (float*)malloc((size_t)hops * sizeof(float));
  double* sum = (double*)malloc((size_t)(hops + 1) * sizeof(double));
  float* env = (float*)malloc((size_t)hops * (size_t)bph * sizeof(float));
  le_onset_odf* odf_maker = le_onset_odf_new(hop * 2, hop);
  int32_t n = LE_QUANTIZE_ERR_ALLOC;
  if (buf == NULL || odf == NULL || sum == NULL || env == NULL ||
      odf_maker == NULL) {
    goto done;
  }
  n = 0;
  float top = 0.0f;
  sum[0] = 0.0;
  for (int32_t h = 0; h < hops; ++h) {
    const int64_t at = (int64_t)(h - lead) * hop;
    for (int32_t i = 0; i < hop; ++i) {
      buf[i] = sum_at(in, channels, frames, cyclic, at + i);
    }
    for (int32_t b = 0; b < bph; ++b) {
      double e = 0.0;
      const float* s = buf + b * ENV_BIN;
      for (int32_t i = 0; i < ENV_BIN; ++i) e += (double)s[i] * s[i];
      env[h * bph + b] = (float)e;
    }
    /* The first hop rises from the detector's own silence. */
    const float v = le_onset_odf_step(odf_maker, buf);
    odf[h] = h == 0 ? 0.0f : v;
    sum[h + 1] = sum[h] + odf[h];
    if (odf[h] > top) top = odf[h];
  }
  const int32_t half = (int32_t)(HIT_MEAN_S * sample_rate / hop);
  const int32_t gap = (int32_t)(HIT_GAP_S * sample_rate);
  int64_t last = INT64_MIN / 2;
  for (int32_t h = 1; h + 1 < hops; ++h) {
    if (!(odf[h] > odf[h - 1] && odf[h] >= odf[h + 1])) continue;
    const int32_t lo = h - half < 0 ? 0 : h - half;
    const int32_t hi = h + half + 1 > hops ? hops : h + half + 1;
    const double mean = (sum[hi] - sum[lo]) / (hi - lo);
    if (odf[h] <= HIT_OVER_MEAN * mean || odf[h] < HIT_FLOOR * top ||
        odf[h] < 1e-6f) {
      continue;
    }
    double heard = 0.0;
    for (int32_t b = (h - 1) * bph; b < (h + 1) * bph; ++b) heard += env[b];
    if (odf[h] < HIT_OF_SOUND * sqrt(heard * 2.0 * hop)) continue;
    /* The bin where the energy rises most, in the hops the window saw. */
    const int32_t b1 = (h + 1) * bph;
    int32_t b0 = (h - 1) * bph;
    if (b0 < 1) b0 = 1;
    int32_t best = b0;
    float rise = 0.0f;
    for (int32_t b = b0; b < b1; ++b) {
      const float r = env[b] - env[b - 1];
      if (r > rise) {
        rise = r;
        best = b;
      }
    }
    if (!(rise > 0.0f)) continue;
    const int64_t at = (int64_t)best * ENV_BIN - (int64_t)lead * hop;
    /* The run-out's hits are the loop's first ones again. */
    if (at < 0 || at >= frames || at - last < gap) continue;
    if (cyclic && n > 0 && out[0].at + (int64_t)frames - at < gap) continue;
    if (n >= cap) break;
    out[n].at = (int32_t)at;
    out[n].level = odf[h];
    ++n;
    last = at;
  }
done:
  if (odf_maker != NULL) le_onset_odf_free(odf_maker);
  free(env);
  free(sum);
  free(odf);
  free(buf);
  return n;
}

/* ---- deciding the moves ---- */

/* What is kept as recorded around a hit: the frames before it, in which the
 * render also crosses over from the sound before, and the attack. */
#define PRE_S 0.006
#define POST_S 0.040
/* The sound between two moves keeps at least half its length and at most
 * twice it. */
#define GAP_MIN 0.5
#define GAP_MAX 2.0

/* Lines to a quarter note. */
static int32_t lines_per_quarter(int32_t note) {
  switch (note) {
    case LE_QUANTIZE_QUARTER: return 1;
    case LE_QUANTIZE_EIGHTH: return 2;
    case LE_QUANTIZE_EIGHTH_TRIPLET: return 3;
    case LE_QUANTIZE_SIXTEENTH: return 4;
    case LE_QUANTIZE_SIXTEENTH_TRIPLET: return 6;
    default: return 0;
  }
}

/* The line nearest a position, both in beats, and the distance to the next
 * line on the side the position is on. The loop's end counts as a line. */
static double nearest_line(double at, double beats, double bar, double step,
                           double* space) {
  const double start = floor(at / bar) * bar;
  const double end = start + bar < beats ? start + bar : beats;
  double lo = start + floor((at - start) / step) * step;
  double hi = lo + step;
  if (hi > end - 1e-9) hi = end;
  *space = hi - lo;
  return at - lo < hi - at ? lo : hi;
}

/* Cuts the shifts until every gap between two moves keeps an allowed length.
 * No shift ever grows or changes sign, so each pass only gets closer. */
static void fit_shifts(double* shift, const int32_t* gap, int32_t n,
                       int32_t pairs) {
  for (int pass = 0; pass < 32; ++pass) {
    int cut = 0;
    for (int32_t i = 0; i < pairs; ++i) {
      const int32_t j = (i + 1) % n;
      const double d = shift[j] - shift[i];
      const double most = gap[i] * (GAP_MAX - 1.0);
      const double least = -gap[i] * (1.0 - GAP_MIN);
      if (d > most + 0.25) {
        const double a = shift[j] > 0 ? shift[j] : 0.0;
        const double b = shift[i] < 0 ? -shift[i] : 0.0;
        shift[j] -= (d - most) * a / (a + b);
        shift[i] += (d - most) * b / (a + b);
        cut = 1;
      } else if (d < least - 0.25) {
        const double a = shift[j] < 0 ? -shift[j] : 0.0;
        const double b = shift[i] > 0 ? shift[i] : 0.0;
        shift[j] += (least - d) * a / (a + b);
        shift[i] -= (least - d) * b / (a + b);
        cut = 1;
      }
    }
    if (!cut) return;
  }
  /* Not settled: one factor for all that satisfies the worst gap. */
  double k = 1.0;
  for (int32_t i = 0; i < pairs; ++i) {
    const double d = shift[(i + 1) % n] - shift[i];
    const double most = gap[i] * (GAP_MAX - 1.0);
    const double least = -gap[i] * (1.0 - GAP_MIN);
    if (d > most && most / d < k) k = most / d;
    if (d < least && least / d < k) k = least / d;
  }
  for (int32_t i = 0; i < n; ++i) shift[i] *= k;
}

int32_t le_quantize_plan_moves(const le_quantize_grid* g,
                               const le_quantize_hit* hits, int32_t n,
                               le_quantize_move* out, int32_t cap) {
  if (g == NULL || (n > 0 && hits == NULL) || out == NULL || n < 0 ||
      g->frames < 1 || g->sample_rate < 1 || g->ts_num < 1 || g->ts_den < 1 ||
      !(g->beats > 0.0) || !isfinite(g->beats) || !isfinite(g->amount)) {
    return LE_QUANTIZE_ERR_INVALID;
  }
  const int32_t per_quarter = lines_per_quarter(g->note);
  const double amount = g->amount < 0 ? 0.0 : g->amount > 1 ? 1.0 : g->amount;
  if (per_quarter == 0 || amount <= 0.0 || n == 0) return 0;
  if (cap < n + 2) return LE_QUANTIZE_ERR_INVALID;

  const double per_beat = g->frames / g->beats;
  const double step = g->ts_den / (4.0 * per_quarter);
  const double bars = g->beats / g->ts_num;
  const double bar =
      fabs(bars - round(bars)) < 1e-6 ? (double)g->ts_num : g->beats;

  /* One group per line: its first and last hit (indexes past n wrap), and how
   * far it moves. */
  typedef struct group {
    int32_t first, last;
    double line; /* frames; the loop's start and end are the same line */
    double shift;
    double weight;
    int stay;
  } group;
  group* gr = (group*)malloc((size_t)n * sizeof(group));
  double* shift = (double*)malloc((size_t)(n + 2) * sizeof(double));
  int32_t* gap = (int32_t*)malloc((size_t)(n + 2) * sizeof(int32_t));
  int32_t m = LE_QUANTIZE_ERR_ALLOC;
  if (gr == NULL || shift == NULL || gap == NULL) goto done;

  int32_t count = 0;
  for (int32_t i = 0; i < n; ++i) {
    if (hits[i].at < 0 || hits[i].at >= g->frames ||
        (i > 0 && hits[i].at <= hits[i - 1].at)) {
      m = LE_QUANTIZE_ERR_INVALID;
      goto done;
    }
    double space;
    const double at = hits[i].at / per_beat;
    const double line = nearest_line(at, g->beats, bar, step, &space);
    const double near = 1.0 - 2.0 * fabs(line - at) / space;
    const double weight = hits[i].level * (near > 0.0 ? near : 0.0);
    const double by = line * per_beat - hits[i].at;
    if (count > 0 && fabs(gr[count - 1].line - line) < 1e-6) {
      group* last = &gr[count - 1];
      last->last = i;
      if (weight > last->weight) {
        last->weight = weight;
        last->shift = by;
      }
      continue;
    }
    gr[count].first = gr[count].last = i;
    gr[count].line = line;
    gr[count].shift = by;
    gr[count].weight = weight;
    gr[count].stay = !g->cyclic && line >= g->beats - 1e-6;
    ++count;
  }
  /* The hits just before the loop's end and those at its start share a line. */
  if (g->cyclic && count > 1 && gr[0].line < 1e-6 &&
      gr[count - 1].line >= g->beats - 1e-6) {
    group* end = &gr[count - 1];
    end->last = n + gr[0].last;
    if (gr[0].weight > end->weight) end->shift = gr[0].shift;
    memmove(gr, gr + 1, (size_t)(count - 1) * sizeof(group));
    --count;
  }

  /* The stretch each group keeps. A loop played once also keeps its two ends
   * in place. */
  const int32_t pre = (int32_t)(PRE_S * g->sample_rate);
  const int32_t post = (int32_t)(POST_S * g->sample_rate);
  m = 0;
  if (!g->cyclic) {
    out[0].src = out[0].len = 0;
    shift[0] = 0.0;
    m = 1;
  }
  for (int32_t i = 0; i < count; ++i) {
    const int64_t first = hits[gr[i].first].at;
    const int32_t li = gr[i].last;
    const int64_t last =
        li < n ? hits[li].at : (int64_t)hits[li - n].at + g->frames;
    /* The next group's first hit, or the end. */
    int64_t next;
    if (i + 1 < count) {
      next = hits[gr[i + 1].first].at;
    } else {
      next = g->cyclic ? (int64_t)hits[gr[0].first].at + g->frames : g->frames;
    }
    int64_t start = first - pre;
    if (!g->cyclic && start < 0) start = 0;
    /* A close neighbour gets the larger share of what lies between. */
    int64_t keep = (next - last) / 3;
    if (keep > post) keep = post;
    out[m].src = (int32_t)start;
    out[m].len = (int32_t)(last + keep - start);
    shift[m] = gr[i].stay ? 0.0 : gr[i].shift * amount;
    ++m;
  }
  if (!g->cyclic) {
    out[m].src = g->frames;
    out[m].len = 0;
    shift[m] = 0.0;
    ++m;
  }
  const int32_t pairs = g->cyclic ? m : m - 1;
  for (int32_t i = 0; i < pairs; ++i) {
    const int64_t next =
        i + 1 < m ? out[i + 1].src : (int64_t)out[0].src + g->frames;
    const int64_t left = next - out[i].src - out[i].len;
    gap[i] = left > 0 ? (int32_t)left : 0;
  }
  if (m > 1) fit_shifts(shift, gap, m, pairs);
  int moved = 0;
  for (int32_t i = 0; i < m; ++i) {
    out[i].shift = (int32_t)lround(shift[i]);
    if (out[i].shift != 0) moved = 1;
  }
  if (!moved) m = 0;
done:
  free(gap);
  free(shift);
  free(gr);
  return m;
}

/* ---- making the moves ---- */

/* The splice's grain step and how far a grain may sit from where the stretch
 * asks: half a cycle of a bass's low E, so a matching place is in reach. */
#define GRAIN_S 0.020
#define REACH_S 0.0125
/* The crossover into the next move, inside its PRE_S. */
#define CROSS_S 0.004
/* The search runs on every k-th frame at about this rate, then on each. */
#define SEARCH_RATE 12000

typedef struct loop_view {
  const float* const* in;
  const float* sum; /* every plane added: what the search compares */
  int32_t channels;
  int32_t frames;
  int32_t cyclic;
} loop_view;

static int64_t wrap(int64_t k, int32_t frames) {
  k %= frames;
  return k < 0 ? k + frames : k;
}

static float view_sum(const loop_view* v, int64_t k) {
  if (k < 0 || k >= v->frames) {
    if (!v->cyclic) return 0.0f;
    k = wrap(k, v->frames);
  }
  return v->sum[k];
}

static float view_at(const loop_view* v, int32_t c, int64_t k) {
  if (k < 0 || k >= v->frames) {
    if (!v->cyclic) return 0.0f;
    k = wrap(k, v->frames);
  }
  return v->in[c][k];
}

/* How alike the `len` frames from `a` and from `b` are, -1 to 1, on every
 * `by`-th frame. */
static double likeness(const loop_view* v, int64_t a, int64_t b, int32_t len,
                       int32_t by) {
  double ab = 0.0, aa = 0.0, bb = 0.0;
  for (int32_t i = 0; i < len; i += by) {
    const double x = view_sum(v, a + i), y = view_sum(v, b + i);
    ab += x * y;
    aa += x * x;
    bb += y * y;
  }
  const double p = aa * bb;
  return p > 1e-20 ? ab / sqrt(p) : 0.0;
}

/* The place in [lo, hi] to cross to: the one whose `len` frames before it are
 * most like the `len` from `from`, which are the frames mixed on the way. */
static int64_t best_place(const loop_view* v, int64_t from, int64_t lo,
                          int64_t hi, int32_t len, int32_t by) {
  int64_t best = lo;
  double top = -2.0;
  for (int64_t p = lo; p <= hi; p += by) {
    const double s = likeness(v, from, p - len, len, by);
    if (s > top) {
      top = s;
      best = p;
    }
  }
  if (by > 1) {
    const int64_t a = best - by < lo ? lo : best - by;
    const int64_t b = best + by > hi ? hi : best + by;
    top = -2.0;
    for (int64_t p = a; p <= b; ++p) {
      const double s = likeness(v, from, p - len, len, 1);
      if (s > top) {
        top = s;
        best = p;
      }
    }
  }
  return best;
}

/* Fills out[c][0, want) from the sound that starts at `src`: its first `len`
 * frames take up `span` frames, and the rest runs on. It goes on reading
 * where it is while that stays within reach, so it cuts as seldom as it can,
 * and never reads past src + limit, where the next attack is. */
static void splice_gap(const loop_view* v, int64_t src, int32_t len,
                       int32_t span, int32_t want, int32_t limit,
                       int32_t sample_rate, float* const* out) {
  int32_t grain = (int32_t)(GRAIN_S * sample_rate);
  if (grain > limit / 2) grain = limit / 2;
  if (grain < 1) grain = 1;
  int32_t reach = (int32_t)(REACH_S * sample_rate);
  const int32_t by =
      sample_rate > SEARCH_RATE ? sample_rate / SEARCH_RATE : 1;
  int64_t cur = src;
  for (int32_t t = 0; t < want;) {
    /* Frames [t, t + grain) go on from `cur`, crossing to the next place. */
    const int64_t end = src + limit;
    const double ask = span > 0 ? (double)(t + grain) * len / span : 0.0;
    const int64_t aim = src + (int64_t)llround(ask);
    int64_t next = cur + grain;
    int32_t jump = 0;
    /* A grain reads one step from its start. */
    const int64_t last = end - grain;
    if (next < aim - reach || next > aim + reach || next > last) {
      int64_t lo = aim - reach, hi = aim + reach;
      if (hi > last) hi = last;
      if (lo < src) lo = src;
      if (hi < lo) lo = hi = last > src ? last : src;
      next = best_place(v, cur, lo, hi, grain, by);
      jump = next != cur + grain;
    }
    const int32_t n = want - t < grain ? want - t : grain;
    if (jump) {
      /* `cur` fades out over the grain while the new place, read from one
       * grain before it, fades in. */
      const double likely =
          likeness(v, cur, next - grain, grain, by);
      for (int32_t i = 0; i < n; ++i) {
        const double b = 0.5 - 0.5 * cos(M_PI * (i + 0.5) / grain);
        const double a = 1.0 - b;
        /* Holds the level whether the two agree or not. */
        const double p = a * a + b * b + 2.0 * a * b * likely;
        const double k = p > 0.0625 ? 1.0 / sqrt(p) : 4.0;
        for (int32_t c = 0; c < v->channels; ++c) {
          out[c][t + i] = (float)(k * (a * view_at(v, c, cur + i) +
                                       b * view_at(v, c, next - grain + i)));
        }
      }
    } else {
      for (int32_t c = 0; c < v->channels; ++c) {
        for (int32_t i = 0; i < n; ++i) {
          out[c][t + i] = view_at(v, c, cur + i);
        }
      }
    }
    cur = next;
    t += grain;
  }
}

/* Whether [k] of a loop played once is inside it. */
static int inside(const loop_view* v, int64_t k) {
  return v->cyclic || (k >= 0 && k < v->frames);
}

static void put(const loop_view* v, float* const* out, int32_t c, int64_t k,
                float x) {
  if (inside(v, k)) out[c][wrap(k, v->frames)] = x;
}

/* Copies n frames from `at` of every plane. */
static void load(const loop_view* v, int64_t at, int32_t n,
                 float* const* to) {
  for (int32_t c = 0; c < v->channels; ++c) {
    for (int32_t i = 0; i < n; ++i) to[c][i] = view_at(v, c, at + i);
  }
}

int32_t le_quantize_render(const float* const* in, int32_t channels,
                           int32_t frames, int32_t sample_rate, int32_t cyclic,
                           const le_quantize_move* mv, int32_t n,
                           int32_t method, float* const* out) {
  if (in == NULL || out == NULL || channels < 1 ||
      channels > LE_STRETCH_MAX_CHANNELS || frames < 1 || sample_rate < 1 ||
      n < 0 || (n > 0 && mv == NULL)) {
    return LE_QUANTIZE_ERR_INVALID;
  }
  if (n == 0) {
    for (int32_t c = 0; c < channels; ++c) {
      memcpy(out[c], in[c], (size_t)frames * sizeof(float));
    }
    return LE_QUANTIZE_OK;
  }
  const int32_t pairs = cyclic ? n : n - 1;
  const int32_t cross = (int32_t)(CROSS_S * sample_rate);
  int32_t longest = 0;
  for (int32_t i = 0; i < pairs; ++i) {
    const int64_t next = i + 1 < n ? mv[i + 1].src : (int64_t)mv[0].src + frames;
    const int32_t to = mv[(i + 1) % n].shift;
    const int64_t len = next - mv[i].src - mv[i].len;
    const int64_t span = len + to - mv[i].shift;
    if (len < 0 || span < 0 || span > frames) return LE_QUANTIZE_ERR_INVALID;
    if (span > longest) longest = (int32_t)span;
  }

  int32_t rc = LE_QUANTIZE_ERR_ALLOC;
  float* sum = (float*)malloc((size_t)frames * sizeof(float));
  const size_t room = (size_t)longest + (size_t)cross + 1;
  float* gap = (float*)malloc(room * (size_t)channels * sizeof(float));
  float* side =
      (float*)malloc((size_t)(cross + 1) * (size_t)channels * sizeof(float));
  float* warp = NULL;
  float* sides[LE_STRETCH_MAX_CHANNELS];
  float* gaps[LE_STRETCH_MAX_CHANNELS];
  float* warps[LE_STRETCH_MAX_CHANNELS];
  if (sum == NULL || gap == NULL || side == NULL) goto done;
  for (int32_t c = 0; c < channels; ++c) {
    gaps[c] = gap + room * (size_t)c;
    sides[c] = side + (size_t)(cross + 1) * (size_t)c;
  }
  for (int32_t k = 0; k < frames; ++k) {
    float s = 0.0f;
    for (int32_t c = 0; c < channels; ++c) s += in[c][k];
    sum[k] = s;
  }
  const loop_view v = {in, sum, channels, frames, cyclic};

  if (method == LE_QUANTIZE_SPECTRAL) {
    /* The whole loop through the stretcher, following the moves; the gaps are
     * taken from it below. */
    warp = (float*)malloc((size_t)frames * (size_t)channels * sizeof(float));
    double* pts = (double*)malloc((size_t)(4 * n + 4) * sizeof(double));
    if (warp == NULL || pts == NULL) {
      free(pts);
      goto done;
    }
    for (int32_t c = 0; c < channels; ++c) {
      warps[c] = warp + (size_t)frames * (size_t)c;
    }
    double* at = pts;
    double* heard = pts + 2 * n + 2;
    for (int32_t i = 0; i < n; ++i) {
      at[2 * i] = mv[i].src;
      at[2 * i + 1] = (double)mv[i].src + mv[i].len;
      heard[2 * i] = at[2 * i] + mv[i].shift;
      heard[2 * i + 1] = at[2 * i + 1] + mv[i].shift;
    }
    const int32_t err = le_stretch_render_map(
        in, channels, frames, sample_rate, cyclic, at, heard, 2 * n, 1, 1,
        sample_rate / 50, warps);
    free(pts);
    if (err != LE_STRETCH_OK) {
      rc = err == LE_STRETCH_ERR_ALLOC ? LE_QUANTIZE_ERR_ALLOC
                                       : LE_QUANTIZE_ERR_INVALID;
      goto done;
    }
  }

  /* The moves as recorded, then each gap up to and across the next one's
   * start. */
  for (int32_t i = 0; i < n; ++i) {
    for (int32_t c = 0; c < channels; ++c) {
      for (int32_t k = 0; k < mv[i].len; ++k) {
        put(&v, out, c, (int64_t)mv[i].src + mv[i].shift + k,
            view_at(&v, c, (int64_t)mv[i].src + k));
      }
    }
  }
  for (int32_t i = 0; i < pairs; ++i) {
    const int32_t j = (i + 1) % n;
    const int64_t from = (int64_t)mv[i].src + mv[i].len;
    const int64_t next = i + 1 < n ? mv[j].src : (int64_t)mv[0].src + frames;
    const int32_t len = (int32_t)(next - from);
    const int32_t span = len + mv[j].shift - mv[i].shift;
    const int64_t to = from + mv[i].shift;
    if (span == len) { /* nothing to make up: as recorded */
      for (int32_t c = 0; c < channels; ++c) {
        for (int32_t k = 0; k < span; ++k) {
          put(&v, out, c, to + k, view_at(&v, c, from + k));
        }
      }
      continue;
    }
    /* A move of no length is an end of a loop played once. */
    const int32_t over = mv[j].len < cross ? mv[j].len : cross;
    const int32_t want = span + over;
    if (method == LE_QUANTIZE_SPECTRAL) {
      for (int32_t c = 0; c < channels; ++c) {
        for (int32_t k = 0; k < want; ++k) {
          const int64_t p = to + k;
          gaps[c][k] = inside(&v, p) ? warps[c][wrap(p, frames)] : 0.0f;
        }
      }
      /* From the move before, which runs on a little, into the stretched
       * sound. */
      const int32_t in_over = span < cross ? span : cross;
      load(&v, from, in_over, sides);
      if (le_stretch_crossfade((const float* const*)sides,
                               (const float* const*)gaps, channels, in_over,
                               sample_rate, gaps) != LE_STRETCH_OK) {
        goto done;
      }
    } else {
      splice_gap(&v, from, len, span, want, len + over, sample_rate, gaps);
    }
    if (over > 0) {
      float* tail[LE_STRETCH_MAX_CHANNELS];
      for (int32_t c = 0; c < channels; ++c) tail[c] = gaps[c] + span;
      load(&v, next, over, sides);
      if (le_stretch_crossfade((const float* const*)tail,
                               (const float* const*)sides, channels, over,
                               sample_rate, tail) != LE_STRETCH_OK) {
        goto done;
      }
    }
    for (int32_t c = 0; c < channels; ++c) {
      for (int32_t k = 0; k < want; ++k) put(&v, out, c, to + k, gaps[c][k]);
    }
  }
  rc = LE_QUANTIZE_OK;
done:
  free(warp);
  free(side);
  free(gap);
  free(sum);
  return rc;
}
