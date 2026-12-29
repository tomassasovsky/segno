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
/* Two hits closer than this are one, unless the second is this many times the
 * first: a flam's strokes, or a pick before its string. */
#define HIT_GAP_S 0.05
#define HIT_FLAM 1.5
#define HIT_FLAM_GAP_S 0.02
/* A hit rises above this many times the mean around it, over this long to each
 * side. An input with nothing played on it reaches twice its own mean. */
#define HIT_OVER_MEAN 2.5
#define HIT_MEAN_S 0.5
/* and reaches this share of the loop's strongest: the detector reads the hiss
 * under a quiet passage as rises too. */
#define HIT_FLOOR 0.03
/* and this much of what sounds: a held low note beats with the hops, which
 * reads as small steady rises (at most 0.16; played notes give 0.45 on). */
#define HIT_OF_SOUND 0.3
/* From this much of what sounds on, what is stronger than the hit counts as its
 * equal in the mean, so fast loud notes do not hide the soft ones between them.
 * The small sounds inside a guitar note give at most 2.2, soft struck notes 3.7
 * on. */
#define HIT_SHARP 3.5

static int32_t hop_frames(int32_t sample_rate) {
  const int32_t bins = (int32_t)lround(HOP_S * sample_rate / ENV_BIN);
  /* aubio's FFT takes a power of two. */
  int32_t hop = ENV_BIN;
  while (hop * 2 <= bins * ENV_BIN) hop *= 2;
  return hop;
}

int32_t le_quantize_max_hits(int32_t frames, int32_t sample_rate) {
  if (frames <= 0 || sample_rate <= 0) return 0;
  return (int32_t)(frames / (HIT_FLAM_GAP_S * sample_rate)) + 2;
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
  const int32_t flam = (int32_t)(HIT_FLAM_GAP_S * sample_rate);
  int64_t last = INT64_MIN / 2;
  for (int32_t h = 1; h + 1 < hops; ++h) {
    if (!(odf[h] > odf[h - 1] && odf[h] >= odf[h + 1])) continue;
    const int32_t lo = h - half < 0 ? 0 : h - half;
    const int32_t hi = h + half + 1 > hops ? hops : h + half + 1;
    if (odf[h] < HIT_FLOOR * top || odf[h] < 1e-6f) continue;
    double heard = 0.0;
    for (int32_t b = (h - 1) * bph; b < (h + 1) * bph; ++b) heard += env[b];
    const double sound = sqrt(heard * 2.0 * hop);
    if (odf[h] < HIT_OF_SOUND * sound) continue;
    double around = sum[hi] - sum[lo];
    if (odf[h] >= HIT_SHARP * sound) {
      around = 0.0;
      for (int32_t i = lo; i < hi; ++i) {
        around += odf[i] < odf[h] ? odf[i] : odf[h];
      }
    }
    if (odf[h] <= HIT_OVER_MEAN * around / (hi - lo)) continue;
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
    if (at < 0 || at >= frames) continue;
    if (at - last <
        (n > 0 && odf[h] >= HIT_FLAM * out[n - 1].level ? flam : gap)) {
      continue;
    }
    if (cyclic && n > 0 &&
        out[0].at + (int64_t)frames - at <
            (out[0].level >= HIT_FLAM * odf[h] ? flam : gap)) {
      continue;
    }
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

/* A hit less than this share of a line's spacing after the first one of a group
 * is part of the same note: the "t" inside a sung word, the strings of a
 * strum. It moves with them. So does one this close to the hit before it, as
 * long as the group stays under one spacing. */
#define SAME_NOTE 0.6
#define SAME_NOTE_NEXT 0.3
/* Strokes this close together are heard as one, that starts at the first of them
 * with this share of the strongest one's level: a strum, or a chord rolled
 * slowly. A softer one before it is only a run-up, and one further off than this
 * share of a line's spacing a note of its own. */
#define STROKE_S 0.09
#define STROKE_SPACE 0.3
#define STROKE_STRONG 0.75
/* A sound under this share of the strongest in its note, and after it, counts
 * half as much in deciding the note's line: the end of a word. */
#define SOUND_WEAK 0.5
/* A note further than this share of the spacing from its line was not meant for
 * it: a swung pickup, a note between two lines, the end of a word. It keeps its
 * place among the notes around it. Where the whole loop is early or late, that
 * much is allowed for. */
#define CATCH 0.25

/* A loop is early or late as a whole when at least this many notes agree on it
 * this well: 1 is all by the same amount, 0 is no more one way than another. */
#define DRIFT_NOTES 4
#define DRIFT_AGREE 0.6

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

/* How much a hit counts in deciding its group's line: less the farther it is
 * from its own. That goes to `line`, in beats. */
static double counts(const le_quantize_grid* g, const le_quantize_hit* hit,
                     double bar, double step, double* line) {
  const double at = hit->at * g->beats / g->frames;
  double space;
  *line = nearest_line(at, g->beats, bar, step, &space);
  const double near = 1.0 - 2.0 * fabs(*line - at) / space;
  return hit->level * (near > 0.0 ? near : 0.0);
}

/* How far a group heard at `at` is from the line nearest its hit `best` (an
 * index past n wraps) with `drift` allowed for, and whether that line catches
 * it. In a loop played once, one nearest the end stays. */
static double to_line(const le_quantize_grid* g, const le_quantize_hit* hits,
                      int32_t n, int32_t best, double at, double drift,
                      double bar, double step, int* caught) {
  const double per_beat = g->frames / g->beats;
  const double hit = hits[best % n].at + (best >= n ? (double)g->frames : 0.0);
  const double lap = floor((hit + drift) / g->frames);
  const double x = (hit + drift - lap * g->frames) / per_beat;
  double space;
  const double line = nearest_line(x, g->beats, bar, step, &space);
  *caught = 1;
  if (!g->cyclic && line >= g->beats - 1e-6) return 0.0;
  *caught = fabs(line - x) <= CATCH * space;
  return line * per_beat + lap * g->frames - at;
}

/* Whether a hit belongs to the note that `first` began, with `before` the hit
 * just before it. All in beats, lines too. Where the two hits' lines are closer
 * than a step, as the last ones of a 7/8 bar in quarters, that is the measure. */
static int same_note(double first, double first_line, double before, double at,
                     double line, double step) {
  const double lines = line - first_line;
  const double space = lines > 1e-9 && lines < step ? lines : step;
  return at - first < SAME_NOTE * space ||
         (at - before < SAME_NOTE_NEXT * space && at - first < space);
}

/* The frame where hits first..last (indexes past n wrap) are heard to start:
 * the first strong stroke of those around the one that counts most. */
static double heard_at(const le_quantize_hit* hits, int32_t n, int32_t frames,
                       int32_t first, int32_t last, int32_t best,
                       int32_t reach) {
  const int64_t mid = hits[best % n].at + (best >= n ? (int64_t)frames : 0);
  float top = 0.0f;
  for (int pass = 0; pass < 2; ++pass) {
    for (int32_t i = first; i <= last; ++i) {
      const int64_t at = hits[i % n].at + (i >= n ? (int64_t)frames : 0);
      if (at < mid - reach || at > mid + reach) continue;
      const float level = hits[i % n].level;
      if (pass == 0 && level > top) top = level;
      if (pass == 1 && level >= STROKE_STRONG * top) return (double)at;
    }
  }
  return (double)mid;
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

  /* One group per note or line. Its hits are first..last, indexes past n being
   * the next lap's. */
  typedef struct group {
    int32_t first, last;
    int32_t best;      /* the hit that counts most */
    double weight;     /* how much it does */
    double line;       /* the line nearest it, in beats */
    double first_line; /* the line nearest the first hit */
    double at;         /* where it is heard, in frames */
    double shift;      /* how far it moves */
    int caught;        /* by a line; else it moves as those around it do */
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
    double line;
    const double weight = counts(g, &hits[i], bar, step, &line);
    const double at = hits[i].at / per_beat;
    if (count > 0 &&
        (fabs(gr[count - 1].line - line) < 1e-6 ||
         same_note(hits[gr[count - 1].first].at / per_beat,
                   gr[count - 1].first_line, hits[i - 1].at / per_beat, at,
                   line, step))) {
      group* last = &gr[count - 1];
      last->last = i;
      if (weight > last->weight) {
        last->line = line;
        last->weight = weight;
      }
      continue;
    }
    gr[count].first = gr[count].last = i;
    gr[count].first_line = gr[count].line = line;
    gr[count].weight = weight;
    ++count;
  }
  /* The hits just before the loop's end and those at its start can be one
   * note, or share a line. */
  if (g->cyclic && count > 1 &&
      ((gr[0].line < 1e-6 && gr[count - 1].line >= g->beats - 1e-6) ||
       same_note(hits[gr[count - 1].first].at / per_beat,
                 gr[count - 1].first_line, hits[n - 1].at / per_beat,
                 hits[0].at / per_beat + g->beats, gr[0].first_line + g->beats,
                 step))) {
    group* end = &gr[count - 1];
    end->last = n + gr[0].last;
    memmove(gr, gr + 1, (size_t)(count - 1) * sizeof(group));
    --count;
  }

  /* Where each group is heard, and whether a line catches it as it was played. */
  int32_t caught = 0;
  double side = 0.0, front = 0.0;
  const double strum = STROKE_S * g->sample_rate;
  const double share = STROKE_SPACE * step * per_beat;
  const int32_t reach = (int32_t)(strum < share ? strum : share);
  for (int32_t i = 0; i < count; ++i) {
    int32_t top = gr[i].first;
    for (int32_t k = top; k <= gr[i].last; ++k) {
      if (hits[k % n].level > hits[top % n].level) top = k;
    }
    gr[i].weight = -1.0;
    for (int32_t k = gr[i].first; k <= gr[i].last; ++k) {
      double line;
      double weight = counts(g, &hits[k % n], bar, step, &line);
      if (k > top && hits[k % n].level < SOUND_WEAK * hits[top % n].level) {
        weight *= 0.5;
      }
      if (weight <= gr[i].weight) continue;
      gr[i].weight = weight;
      gr[i].best = k;
      gr[i].line = line;
    }
    gr[i].at = heard_at(hits, n, g->frames, gr[i].first, gr[i].last,
                        gr[i].best, reach);
    gr[i].shift = to_line(g, hits, n, gr[i].best, gr[i].at, 0.0, bar, step,
                          &gr[i].caught);
    caught += gr[i].caught;
    /* Its place between two lines, as an angle: a little early and a little
     * late are neighbours, whichever line is the nearer. */
    const double off = gr[i].line - hits[gr[i].best % n].at / per_beat;
    side += sin(2.0 * M_PI * off / step);
    front += cos(2.0 * M_PI * off / step);
  }
  /* How early the loop is as a whole, or late when below 0. */
  double drift = 0.0;
  const double agree = hypot(side, front) / count;
  if (count >= DRIFT_NOTES && agree >= DRIFT_AGREE) {
    const double turn = atan2(side, front);
    /* Only when that is more than the notes differ among themselves: the
     * standard deviation of the angles. */
    const double spread = agree < 1.0 ? sqrt(-2.0 * log(agree)) : 0.0;
    if (fabs(turn) > spread) drift = turn / (2.0 * M_PI) * step * per_beat;
  }
  /* With that allowed for, a line may catch more of them, if no other is on
   * it. */
  for (int32_t i = 0; i < count && drift != 0.0; ++i) {
    if (gr[i].caught) continue;
    int near_line;
    const double by = to_line(g, hits, n, gr[i].best, gr[i].at, drift, bar,
                              step, &near_line);
    if (!near_line) continue;
    int taken = 0;
    for (int32_t dir = -1; dir <= 1; dir += 2) {
      const int32_t j = i + dir;
      if (count < 2 || (!g->cyclic && (j < 0 || j >= count))) continue;
      const group* near = &gr[(j + count) % count];
      if (!near->caught) continue;
      const double lap = j < 0 ? -1.0 : j >= count ? 1.0 : 0.0;
      const double apart =
          (near->at + near->shift + lap * g->frames - gr[i].at - by) * dir;
      if (apart < step * per_beat / 2.0) taken = 1;
    }
    if (taken) continue;
    gr[i].shift = by;
    gr[i].caught = 1;
    ++caught;
  }
  if (caught == 0) {
    m = 0;
    goto done;
  }
  /* The others move by what those around them do, in proportion to where they
   * are between them. */
  for (int32_t i = 0; i < count; ++i) {
    if (gr[i].caught) continue;
    /* The caught group on each side, or the end of a loop played once. */
    double at[2] = {-1.0, g->frames}, by[2] = {0.0, 0.0};
    for (int32_t dir = 0; dir < 2; ++dir) {
      for (int32_t k = 1; k <= count; ++k) {
        const int32_t j = dir ? i + k : i - k;
        if (!g->cyclic && (j < 0 || j >= count)) break;
        const group* near = &gr[(j + count) % count];
        if (!near->caught) continue;
        at[dir] = near->at +
                  (j < 0 ? -1.0 : j >= count ? 1.0 : 0.0) * g->frames;
        by[dir] = near->shift;
        break;
      }
    }
    gr[i].shift =
        by[0] + (by[1] - by[0]) * (gr[i].at - at[0]) / (at[1] - at[0]);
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
    shift[m] = gr[i].shift * amount;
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

static int64_t wrap(int64_t k, int32_t frames) {
  k %= frames;
  return k < 0 ? k + frames : k;
}

int32_t le_quantize_heard(const le_quantize_move* moves, int32_t n,
                          int32_t frames, int32_t at) {
  for (int32_t i = 0; i < n; ++i) {
    /* A move that crosses the loop point also holds the next lap's start. */
    const int32_t in = (int32_t)wrap((int64_t)at - moves[i].src, frames);
    if (in >= moves[i].len) continue;
    return (int32_t)wrap((int64_t)at + moves[i].shift, frames);
  }
  return at;
}

/* ---- making the moves ---- */

/* A cut crosses over this long, and drops or repeats at most this much at
 * once. Many small cuts at an even spacing sound like a buzz. */
#define FADE_S 0.015
#define CUT_MAX_S 0.050
/* A cut is hidden when the step across it is this far under the sound around,
 * in power: 20 dB. */
#define CUT_HIDDEN 0.01
/* How much less than asked may be left before the next move: a cycle of a
 * bass's low E, so a matching place is always in reach. */
#define SLACK_S 0.025
/* Between two places tried for a cut. */
#define CUT_STEP_S 0.005
/* The level at a frame is that of this long before it, a cycle of a bass's low
 * E, taken every LEVEL_STEP_S. Where it rises, something starts to sound. */
#define LEVEL_S 0.024
#define LEVEL_STEP_S 0.002
/* The crossover into the next move, inside its PRE_S. */
#define CROSS_S 0.004
/* The search runs on every k-th frame at about this rate, then on each. */
#define SEARCH_RATE 12000

typedef struct loop_view {
  const float* const* in;
  const float* sum; /* every plane added: what the search compares */
  const double* rise; /* how much the level rose up to each step */
  int32_t rise_step;
  int32_t channels;
  int32_t frames;
  int32_t cyclic;
} loop_view;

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

/* How far apart the `len` frames from `a` and from `b` are: small where they
 * match, and where both are quiet. */
static double unlikeness(const loop_view* v, int64_t a, int64_t b, int32_t len,
                         int32_t by) {
  double e = 0.0;
  for (int32_t i = 0; i < len; i += by) {
    const double d = view_sum(v, a + i) - view_sum(v, b + i);
    e += d * d;
  }
  return e;
}

static int32_t clamp_i32(int64_t x, int64_t lo, int64_t hi) {
  if (hi < lo) hi = lo;
  return (int32_t)(x < lo ? lo : x > hi ? hi : x);
}

/* How much the level, in power, rises between two frames less than a loop
 * apart. A cut there would drop the start of a sound or play it twice. */
static double rises(const loop_view* v, int64_t a, int64_t b) {
  if (!v->cyclic) {
    a = a < 0 ? 0 : a;
    b = b >= v->frames ? v->frames - 1 : b;
    if (b <= a) return 0.0;
  }
  const int64_t wa = wrap(a, v->frames), wb = wrap(b, v->frames);
  const double d = v->rise[wb / v->rise_step] - v->rise[wa / v->rise_step];
  return wb >= wa ? d : d + v->rise[(v->frames - 1) / v->rise_step + 1];
}

/* Fills rise[0..steps] with the running sum of the level's rises. */
static void find_rises(const loop_view* v, int32_t sample_rate, double* rise) {
  const int32_t len = (int32_t)(LEVEL_S * sample_rate);
  const int32_t steps = (v->frames - 1) / v->rise_step + 1;
  double e = 0.0, before;
  for (int32_t k = 1; k <= len; ++k) {
    const double x = view_sum(v, -k);
    e += x * x;
  }
  before = e;
  rise[0] = 0.0;
  for (int32_t i = 0; i < steps; ++i) {
    const int64_t at = (int64_t)i * v->rise_step;
    for (int32_t k = 0; k < v->rise_step; ++k) {
      const double in = view_sum(v, at + k);
      const double out = view_sum(v, at + k - len);
      e += in * in - out * out;
    }
    rise[i + 1] = rise[i] + (e > before ? (e - before) / len : 0.0);
    before = e;
  }
}

/* A cut: output goes on from frame `t` + jump instead of frame t. */
typedef struct cut {
  int32_t t;
  int32_t jump;
  double shows; /* how much, per frame of the fade; < 0 when there is no room */
} cut;

typedef struct cut_search {
  const loop_view* v;
  int64_t src;
  int32_t limit, fade, step, by;
} cut_search;

/* How much a jump of j from frame a shows, summed over the fade. */
static double shows(const cut_search* s, int64_t a, int32_t j, int32_t by) {
  return unlikeness(s->v, a, a + j, s->fade, by) +
         rises(s->v, j < 0 ? a + j : a, (j < 0 ? a : a + j) + s->fade) *
             s->fade / by;
}

/* The cut that shows least, with frame t0 read at src + at: in the output from
 * t0 to t1, or later up to t2 when there is no room before that. */
static cut find_cut(const cut_search* s, int32_t at, int32_t t0, int32_t t1,
                    int32_t t2, int32_t j0, int32_t j1) {
  cut best = {t2, j0, -1.0};
  for (int32_t t = t0; t <= t2; t += s->step) {
    if (t > t1 && best.shows >= 0.0) break;
    const int32_t from = at + (t - t0);
    for (int32_t j = j0; j <= j1; j += s->by) {
      if (from + j < 0 || from + j + s->fade > s->limit) continue;
      const double e = shows(s, s->src + from, j, s->by);
      if (best.shows < 0.0 || e < best.shows) best = (cut){t, j, e};
    }
  }
  const int32_t from = at + (best.t - t0);
  if (best.shows < 0.0) { /* no room for all of it: as much as there is */
    best.jump = clamp_i32(j0, -from, s->limit - s->fade - from);
    return best;
  }
  const int32_t mid = best.jump;
  best.shows = -1.0;
  for (int32_t j = mid - s->by; j <= mid + s->by; ++j) {
    if (j < j0 || j > j1 || from + j < 0 || from + j + s->fade > s->limit) {
      continue;
    }
    const double e = shows(s, s->src + from, j, 1);
    if (best.shows < 0.0 || e < best.shows) {
      best.jump = j;
      best.shows = e;
    }
  }
  best.shows /= s->fade;
  return best;
}

/* Fills out[c][0, want) from the sound that starts at `src`, whose first `len`
 * frames take up `span`. It is read as recorded but for a few cuts, each a
 * jump forward (shorter) or back (longer) made where it shows least: one where
 * the sound is quiet enough to hide it, else several small ones. It never
 * reads past src + limit, where the next attack is, and ends at most SLACK_S
 * short of it. */
static void splice_gap(const loop_view* v, int64_t src, int32_t len,
                       int32_t span, int32_t want, int32_t limit,
                       int32_t sample_rate, float* const* out) {
  const int32_t by =
      sample_rate > SEARCH_RATE ? sample_rate / SEARCH_RATE : 1;
  const int32_t fade = clamp_i32((int64_t)(FADE_S * sample_rate), 1, limit / 3);
  const int32_t slack =
      clamp_i32((int64_t)(SLACK_S * sample_rate), 0, limit / 4);
  const int32_t most =
      clamp_i32((int64_t)(CUT_MAX_S * sample_rate), 1, (limit - fade) / 2);
  const cut_search s = {
      v, src, limit, fade,
      clamp_i32((int64_t)(CUT_STEP_S * sample_rate), 1, fade), by};
  /* The jumps add up to between total - slack and total. */
  const int32_t total = len - span;
  int32_t cuts = 0;
  if (total > slack) cuts = (total - slack + most - 1) / most;
  if (total < 0) cuts = (-total + most - 1) / most;

  int32_t t = 0;  /* output frames made */
  int32_t at = 0; /* read position of frame t, from src */
  while (cuts > 0 && t < want) {
    const int32_t left = total - (at - t);
    /* A jump back needs that much behind it. */
    int32_t t2 = want - fade;
    if (t2 > t + limit - at - fade) t2 = t + limit - at - fade;
    if (t2 < t) t2 = t;
    cut c = {0, 0, -1.0};
    if (cuts > 1 && t == 0) {
      double level = 0.0;
      for (int32_t i = 0; i < limit; i += by) {
        const double x = view_sum(v, src + i);
        level += x * x;
      }
      c = find_cut(&s, at, t, t2, t2, left - slack, left);
      if (c.shows > CUT_HIDDEN * level * by / limit) c.shows = -1.0;
      if (c.shows >= 0.0) cuts = 1;
    }
    if (c.shows < 0.0) {
      /* The cuts share what is left of the gap. */
      const int32_t even = (left - slack / 2) / cuts;
      c = cuts == 1 ? find_cut(&s, at, t, t2, t2, left - slack, left)
                    : find_cut(&s, at, t, t + (t2 - t) / cuts, t2,
                               even - slack / 2, even + slack / 2);
    }
    const int64_t from = src + at + (c.t - t);
    for (int32_t ch = 0; ch < v->channels; ++ch) {
      for (int32_t i = t; i < c.t; ++i) {
        out[ch][i] = view_at(v, ch, src + at + (i - t));
      }
    }
    const double likely = likeness(v, from, from + c.jump, fade, by);
    const int32_t n = want - c.t < fade ? want - c.t : fade;
    for (int32_t i = 0; i < n; ++i) {
      const double b = 0.5 - 0.5 * cos(M_PI * (i + 0.5) / fade);
      const double a = 1.0 - b;
      /* Holds the level whether the two agree or not. */
      const double p = a * a + b * b + 2.0 * a * b * likely;
      const double k = p > 0.0625 ? 1.0 / sqrt(p) : 4.0;
      for (int32_t ch = 0; ch < v->channels; ++ch) {
        out[ch][c.t + i] = (float)(k * (a * view_at(v, ch, from + i) +
                                        b * view_at(v, ch, from + c.jump + i)));
      }
    }
    at = (int32_t)(from - src) + c.jump + n;
    t = c.t + n;
    /* The last one repeats until the sound is long enough. */
    if (cuts > 1 || at - t <= total) --cuts;
  }
  for (int32_t c = 0; c < v->channels; ++c) {
    for (int32_t i = t; i < want; ++i) {
      out[c][i] = view_at(v, c, src + at + (i - t));
    }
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
                           float* const* out) {
  if (in == NULL || out == NULL || channels < 1 ||
      channels > LE_QUANTIZE_MAX_CHANNELS || frames < 1 || sample_rate < 1 ||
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
  const int32_t rise_step =
      clamp_i32((int64_t)(LEVEL_STEP_S * sample_rate), 1, frames);
  float* sum = (float*)malloc((size_t)frames * sizeof(float));
  double* rise =
      (double*)malloc(((size_t)(frames - 1) / rise_step + 2) * sizeof(double));
  const size_t room = (size_t)longest + (size_t)cross + 1;
  float* gap = (float*)malloc(room * (size_t)channels * sizeof(float));
  float* side =
      (float*)malloc((size_t)(cross + 1) * (size_t)channels * sizeof(float));
  float* sides[LE_QUANTIZE_MAX_CHANNELS];
  float* gaps[LE_QUANTIZE_MAX_CHANNELS];
  if (sum == NULL || rise == NULL || gap == NULL || side == NULL) goto done;
  for (int32_t c = 0; c < channels; ++c) {
    gaps[c] = gap + room * (size_t)c;
    sides[c] = side + (size_t)(cross + 1) * (size_t)c;
  }
  for (int32_t k = 0; k < frames; ++k) {
    float s = 0.0f;
    for (int32_t c = 0; c < channels; ++c) s += in[c][k];
    sum[k] = s;
  }
  const loop_view v = {in, sum, rise, rise_step, channels, frames, cyclic};
  find_rises(&v, sample_rate, rise);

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
    splice_gap(&v, from, len, span, want, len + over, sample_rate, gaps);
    if (over > 0) {
      float* tail[LE_QUANTIZE_MAX_CHANNELS];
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
  free(side);
  free(gap);
  free(rise);
  free(sum);
  return rc;
}
