/* The Looper X Smart Tune: see engine_fx_lx_tune.h. Every multiply and add
 * rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_tune.h"

#include <math.h>
#include <string.h>

#include "engine_fx_lx_math.h"

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* The Audio Type's pitch range, Hz: {lowest, highest}. */
static const float k_range_hz[5][2] = {
    {55.0f, 300.0f},  {72.0f, 400.0f},   {108.0f, 600.0f},
    {144.0f, 800.0f}, {205.0f, 1100.0f},
};

/* The Tracking's voicing scores: {to count as voiced, to count at once}. */
static const float k_tracking[5][2] = {
    {0.4f, 0.6f}, {0.7f, 1.1f}, {0.85f, 1.3f}, {1.0f, 1.5f}, {1.1f, 1.6f},
};

/* Per Scale Type, the semitones each pitch class (from the Scale Root)
 * moves to reach the scale; a note between two scale notes goes up. */
static const signed char k_scales[14][12] = {
    {0, 1, 0, 1, 0, 0, 1, 0, 1, 0, 1, 0},         /* Major */
    {0, 1, 0, 0, -1, 0, 1, 0, 0, -1, 0, -1},      /* Minor */
    {0, 1, 0, 0, -1, 0, 1, 0, 0, -1, 1, 0},       /* Harmonic Minor */
    {0, 1, 0, 0, -1, 0, 1, 0, 1, 0, 1, 0},        /* Melodic Minor */
    {0, 1, 0, 0, -1, 0, 1, 0, 1, 0, 0, -1},       /* Dorian */
    {0, 0, -1, 0, -1, 0, 1, 0, 0, -1, 0, -1},     /* Phrygian */
    {0, 1, 0, 1, 0, 1, 0, 0, 1, 0, 1, 0},         /* Lydian */
    {0, 1, 0, 1, 0, 0, 1, 0, 1, 0, 0, -1},        /* Mixolydian */
    {0, 0, -1, 0, -1, 0, 0, -1, 0, -1, 0, -1},    /* Locrian */
    {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},         /* Chromatic */
    {0, -1, 1, 0, -1, 0, 1, 0, -1, -2, 0, -1},    /* Pentatonic */
    {0, -1, -2, 1, 0, -1, 1, 0, -1, -2, 2, 1},    /* Major Triad */
    {0, -1, 1, 0, -1, 2, 1, 0, -1, -2, 2, 1},     /* Minor Triad */
    {0, -1, -2, -3, -4, -5, -6, 5, 4, 3, 2, 1},   /* Root */
};

/* The correction's largest step per grain, semitones. */
#define TUNE_MAX_STEP 2.0f

/* Part of the work runs on the vector unit, whose lanes flush subnormal
 * inputs and results to zero. */
static float lane(float x) {
  uint32_t u;
  memcpy(&u, &x, sizeof u);
  if ((u & 0x7f800000u) == 0) {
    u &= 0x80000000u;
    memcpy(&x, &u, sizeof x);
  }
  return x;
}

static float lane_add(float a, float b) { return lane(lane(a) + lane(b)); }

static float lane_mul(float a, float b) { return lane(lane(a) * lane(b)); }

/* The vector unit's 8-bit reciprocal estimate of a finite, normal x. */
static float recip_estimate(float x) {
  uint32_t u;
  memcpy(&u, &x, sizeof u);
  const uint32_t sign = u & 0x80000000u;
  const int e = (int)((u >> 23) & 0xff);
  if (e == 0 || e >= 253) { /* 0 gives infinity, a tiny result flushes */
    u = e == 0 ? sign | 0x7f800000u : sign;
  } else {
    const int q = 256 + (int)((u & 0x7fffffu) >> 15); /* x = q/512 * 2^k */
    const double r = 1.0 / (((double)q + 0.5) / 512.0);
    const int s = (int)(256.0 * r + 0.5); /* s/256 in [1, 2] */
    u = sign | ((uint32_t)(253 - e) << 23) | ((uint32_t)(s - 256) << 15);
  }
  float r;
  memcpy(&r, &u, sizeof r);
  return r;
}

/* 1/x: the estimate and two Newton steps (2 - a*b), as the vector unit
 * computes it. */
static float recip(float x) {
  float r = recip_estimate(x);
  for (int k = 0; k < 2; k++) r = lane_mul(r, lane(2.0f - lane_mul(r, x)));
  return r;
}

/* A list control's item: the Looper X rounds index/(n-1) in double. */
static int list_item(float v, int last) {
  int i = (int)((double)((float)last * v) + 0.5);
  if (i < 0) i = 0;
  if (i > last) i = last;
  return i;
}

void le_lx_tune_set(le_lx_tune* t, int param, float v) {
  t->p[param] = v;
  switch (param) {
    case LE_LX_TUNE_SPEED: {
      const float ms = le_lx_expf(v * 6.9077554f) * 1.0f; /* 1000^v */
      t->retune_ms = ms;
      if (ms < 5.0f) {
        t->retune_ms_start = ms;
      } else if (ms < 20.0f) {
        t->retune_ms_start = (ms - 4.0f) * 5.0f;
      } else {
        t->retune_ms_start = ms < 80.0f ? 80.0f : ms;
      }
      break;
    }
    case LE_LX_TUNE_TRACKING: {
      const int i = list_item(v, 4);
      t->voiced_on = k_tracking[i][0];
      t->voiced_hold = k_tracking[i][1];
      t->voiced_need = 10;
      break;
    }
    case LE_LX_TUNE_RANGE:
      t->range = list_item(v, 4);
      t->range_changed = 1;
      break;
    case LE_LX_TUNE_KEY:
      t->key = (list_item(v, 11) + 3) % 12;
      break;
    case LE_LX_TUNE_SCALE:
      t->scale = list_item(v, 13);
      break;
    case LE_LX_TUNE_REFERENCE:
      t->ref_hz = 420.0f + 40.0f * v;
      break;
    default:
      break;
  }
}

void le_lx_tune_prepare(le_lx_tune* t, float fs, const float* p) {
  memset(t, 0, sizeof *t);
  t->fs = fs;
  const float inv_fs = 1.0f / fs;
  const int fade = (int)(fs * 0.001f);
  for (int g = 0; g < 2; g++) t->grain[g].fade = fade;
  t->line_len = (int)(fs * 0.1f);
  t->dec_len = t->line_len / 4;
  t->margin = (int)(fs * 0.001f);
  /* One-pole coefficients from a polynomial in fc/fs: 25 Hz for the DC
   * blocks, 4.8 kHz for the decimator's low-passes. */
  const float hp = inv_fs * 25.0f;
  t->hp_coef = (6.28318548f + (hp * 17.7f) * (hp - 1.0f)) * hp;
  const float lp = 4800.0f / fs;
  t->lp_coef = (6.28318548f + (lp - 1.0f) * (lp * 17.7f)) * lp;
  /* The decimated lag widths above which the search strides 12, 9, 6, 3
   * and 2 samples: 1 / (480, 640, 960, 1920, 3200) s. */
  static const float k_stride_s[5] = {0x1.11111p-9f, 0x1.99999ap-10f,
                                      0x1.11111p-10f, 0x1.11111p-11f,
                                      0x1.47ae14p-12f};
  for (int k = 0; k < 4; k++) t->stride_lag[k] = (int)lane_mul(fs, k_stride_s[k]);
  t->stride_lag[4] = (int)(fs * k_stride_s[4]);
  for (int k = 0; k < LE_LX_TUNE_PARAMS; k++) le_lx_tune_set(t, k, p[k]);
  le_lx_tune_reset(t);
}

int le_lx_tune_latency(float fs, float audio_type) {
  const float lo = k_range_hz[list_item(audio_type, 4)][0];
  return (int)((fs + fs) / lo + 10.0f);
}

void le_lx_tune_reset(le_lx_tune* t) {
  memset(t->line, 0, sizeof t->line);
  memset(t->dec, 0, sizeof t->dec);
  for (int g = 0; g < 2; g++) {
    le_lx_tune_grain* gr = &t->grain[g];
    memset(gr->buf, 0, sizeof gr->buf);
    gr->len = 0;
    gr->pos = 0.0f;
    gr->step = 1.0f;
  }
  /* The output low-pass: a second-order section at 8 kHz, its
   * coefficients from the bilinear transform of a prototype with
   * sqrt(6)/2 and sqrt(5) terms. */
  float s, c;
  le_lx_sincosf(50265.484375f / t->fs, &s, &c);
  const float sv = s * 1.58097422f;
  const float cm = c * -0.224744916f;
  const float cp = c * 2.2247448f;
  float n0 = sv + 2.2247448f;
  float d = sv + cm;
  float n1 = cp + 0.224744916f;
  float a1 = 0.224744916f - cp;
  const float a2s = cm + 2.2247448f;
  n0 = n0 - cm;
  const float a0 = d + 2.2247448f;
  float n2 = 2.2247448f - d;
  n1 = n1 * -2.44948983f;
  const float a2 = a2s - sv;
  a1 = a1 + a1;
  const float inv = 1.0f / a0;
  n2 = n2 * 1.22474492f;
  t->b0 = (n0 * inv) * 1.22474492f;
  t->b1 = n1 * inv;
  t->b2 = n2 * inv;
  t->a1 = a1 * inv;
  t->a2 = a2 * inv;
  t->w1 = t->w2 = 0.0f;
  memset(t->quad, 0, sizeof t->quad);
  t->nquad = 0;
  t->cur = 0;
  t->prev = 1;
  t->fade_pos = 1.0f;
  t->fade_step = 0.0f;
  t->hop_left = t->hop = 0;
  t->line_pos = 0;
  t->dec_pos = 0;
  t->voiced_count = 0;
  t->hop_scale = 1.0f;
  t->mark = t->mark_max;
  t->lp[0] = t->lp[1] = 0.0f;
  t->hp[0] = t->hp[1] = 0.0f;
  t->per_max = t->per_max_tgt;
  t->per_min = t->per_min_tgt;
  t->shift = 0.0f;
  t->held_ms = 0.0f;
  t->last_aim = -100.0f; /* none yet */
}

/* The next sample of a grain, and a step on. */
static float grain_read(le_lx_tune_grain* g) {
  if (g->len == 0) return 0.0f;
  const float fade = (float)g->fade;
  const float pos = g->pos;
  const int i = (int)pos;
  const float fi = (float)i;
  const float frac = pos - fi;
  const float rest = (1.0f - pos) + fi; /* 1 - frac */
  float y = frac * g->buf[i + 1] + rest * g->buf[i];
  if (pos < fade && g->looped) {
    /* Fade in against what followed the loop's end. */
    const float gain = (pos - fade) / fade;
    const float tail = rest * g->buf[g->len + i] + frac * g->buf[g->len + i + 1];
    y = y + gain * y;
    y = y - tail * gain;
  }
  float next = pos + g->step;
  const float len = (float)g->len;
  if (next >= len) {
    next = next - len;
    g->looped = 1;
  }
  g->pos = next;
  return y;
}

/* One decimated sample from the last four. */
static void decimate(le_lx_tune* t) {
  float x = lane_add(lane_add(t->quad[0], t->quad[2]),
                     lane_add(t->quad[1], t->quad[3]));
  x = fabsf(x) < 1e-8f ? 0.0f : x * 0.25f;
  const float c = t->lp_coef;
  float lp1 = t->lp[0], lp2 = t->lp[1];
  lp1 = lp1 + (x - lp1) * c;
  const float d = lp1 - lp2;
  if (fabsf(lp1) < 1e-8f) lp1 = 0.0f;
  lp2 = lp2 + d * c;
  if (fabsf(lp2) < 1e-8f) lp2 = 0.0f;
  t->lp[0] = lp1;
  t->lp[1] = lp2;
  if (--t->dec_pos < 0) t->dec_pos = t->dec_len - 1;
  t->dec[t->dec_pos] = lp2;
  t->nquad = 0;
}

/* The coarse search's score for a decimated lag: 1 for a perfect repeat,
 * 0 for none, divided by a penalty for straying from the last period
 * [prev] (-1: none). It compares the stretch starting a quarter of
 * [mark] back with the one a lag further. */
static float lag_score(const le_lx_tune* t, int lag, int prev, float mark) {
  const int start = (int)(0.5f + mark * 0.25f);
  int lo = (int)t->per_min;
  if (lo < 0) lo = 0;
  const int hi = (int)t->per_max;
  float penalty = 1.0f;
  if (lo < prev && prev < hi) {
    const float a = (float)lag, b = (float)prev;
    const float ratio = prev < lag ? a / b : b / a;
    penalty = ratio <= 2.25f ? sqrtf(ratio) : 1.5f;
  }
  static const int k_strides[5] = {12, 9, 6, 3, 2};
  int stride = 1;
  for (int k = 0; k < 5; k++) {
    if (lag > t->stride_lag[k]) {
      stride = k_strides[k];
      break;
    }
  }
  const int count = lag / stride;
  float diff = 0.0f, sum = 0.0f;
  for (int k = start; k < start + lag; k += stride) {
    const float a = t->dec[(t->dec_pos + k) % t->dec_len];
    const float b = t->dec[(t->dec_pos + k + lag) % t->dec_len];
    diff = diff + fabsf(a - b);
    sum = sum + (fabsf(a) + fabsf(b));
  }
  const float n = (float)count;
  const float level = (sum * 0.5f) / n;
  if (level <= 5e-5f) return 0.0f;
  float r = diff / (n * level);
  if (r > 2.0f) r = 2.0f;
  return ((2.0f - r) * 0.5f) / penalty;
}

/* The mean absolute difference between the full-rate history from
 * [start] back and the same a [lag] further back. */
static float amdf(const le_lx_tune* t, int start, int lag) {
  float sum = 0.0f;
  for (int k = start; k < start + lag; k++) {
    const float a = t->line[(k + t->line_pos) % t->line_len];
    const float b = t->line[(k + lag + t->line_pos) % t->line_len];
    sum = sum + fabsf(a - b);
  }
  return sum / (float)lag;
}

/* A third of the search: the period at [best_lag] / [div] scored against
 * the best, taking the best of its neighbours. 0 below the range. */
static float sub_period(const le_lx_tune* t, int best_lag, int div,
                        float best, int* at) {
  const int c = best_lag / div;
  if (!(t->per_min < (float)c)) {
    *at = 0;
    return 0.0f;
  }
  float v = t->lags[c - 1].score;
  int a = c - 1;
  if (v <= 0.0f) {
    v = 0.0f;
    a = -1;
  }
  if (v < t->lags[c].score) {
    v = t->lags[c].score;
    a = c;
  }
  if (v < t->lags[c + 1].score) {
    v = t->lags[c + 1].score;
    a = c + 1;
  }
  *at = a;
  return v / best;
}

/* The note offset to aim for: [corr] (to the scale note the pitch rounds
 * to) or [alt] (to the next scale note the other way), whichever is
 * nearer, with 0.2 semitones of hysteresis toward the side last aimed
 * for. */
static float pick_aim(float last, float corr, float alt) {
  float a, b;
  if (last == -100.0f || last == 0.0f) {
    a = fabsf(corr);
    b = fabsf(alt);
  } else if (last > 0.0f) {
    if (corr > 0.0f && corr < 0.2f) return corr;
    a = corr <= 0.0f ? fabsf(corr) : fabsf(corr - 0.2f);
    b = alt <= 0.0f ? fabsf(alt) : alt < 0.2f ? 0.0f : fabsf(alt - 0.2f);
  } else {
    if (corr < 0.0f && corr > -0.2f) return corr;
    a = corr >= 0.0f ? fabsf(corr) : fabsf(corr + 0.2f);
    b = alt >= 0.0f ? fabsf(alt) : alt > -0.2f ? 0.0f : fabsf(alt + 0.2f);
  }
  return a <= b ? corr : alt;
}

/* Cuts [period] samples (plus the loop's crossfade) from [mark] back in
 * the history into [g]. */
static void cut_grain(const le_lx_tune* t, le_lx_tune_grain* g, float mark,
                      int period) {
  const float head = 1.0f - mark;
  for (int k = 0; k <= period + g->fade; k++) {
    const float kf = (float)k;
    const float at = mark - kf;
    const int i = (int)at;
    const float fi = (float)i;
    int a = i + t->line_pos;
    if (a >= t->line_len) a -= t->line_len;
    int b = a - 1;
    if (b < 0) b += t->line_len;
    const float frac = at - fi;
    const float rest = (head + kf) + fi; /* 1 - frac */
    g->buf[k] = frac * t->line[a] + rest * t->line[b];
  }
}

/* 1 / samples for a crossfade of [n] samples, never under 1 ms. */
static float fade_over(float fs, int n) {
  const float ms = (float)(int)fs * 0.001f;
  if ((float)n < ms) return 1.0f / (float)(int)(fs * 0.001f);
  return 1.0f / (float)n;
}

/* Finds the period, updates the correction, and starts the next grain.
 * Returns the crossfade's step. */
static float next_grain(le_lx_tune* t) {
  const float fs = t->fs;
  const le_lx_tune_grain* g = &t->grain[t->cur];
  const int need = t->voiced_need;
  const int was_voiced = t->voiced_count == need;
  const float len = (float)g->len;

  /* Move the cut point by what the grain consumed, keeping it within a
   * period of its usual place. */
  int moved = 0;
  float mark = t->mark - (g->step - 1.0f) * (float)t->hop;
  t->mark = mark;
  const float far = len + t->mark_max;
  if (mark > far) {
    mark = mark - len / t->hop_scale;
    if (far < mark) mark = t->mark_max;
    t->mark = mark;
    moved = 1;
  }
  const float near = t->mark_max - len;
  if (near > mark) {
    mark = mark + len / t->hop_scale;
    if (near > mark) mark = t->mark_max;
    t->mark = mark;
    moved = 1;
  }
  const int prev = was_voiced ? (int)len / 4 : -1;

  /* Coarse search over the decimated lags; a peak needs both neighbours
   * a stride away to be lower. */
  const int min_p = (int)t->per_min, max_p = (int)t->per_max;
  const int width = max_p - min_p;
  int span, step;
  if (width > t->stride_lag[0]) {
    span = 16;
    step = 8;
  } else if (width > t->stride_lag[1]) {
    span = 12;
    step = 6;
  } else if (width > t->stride_lag[2]) {
    span = 8;
    step = 4;
  } else {
    span = 4;
    step = 2;
  }
  le_lx_tune_lag* lags = t->lags;
  const int first = min_p - step;
  memset(&lags[first], 0, (size_t)(width + span) * sizeof *lags);
  if (first < max_p + step) {
    for (int lag = first;; lag += step) {
      const float v = lag_score(t, lag, prev, mark);
      lags[lag].score = v;
      if (lag > min_p) {
        const float mid = lags[lag - step].score;
        if (lags[lag - span].score < mid && v < mid &&
            mid > t->voiced_on * 0.3f) {
          lags[lag - step].peak = 1;
        }
      }
      if (lag >= max_p) break;
    }
  }

  /* Fine search around each peak. */
  float best = 0.0f;
  int best_lag = -1;
  for (int j = min_p; j < max_p; j += step) {
    if (!lags[j].peak) continue;
    for (int k = j - step + 1; k < j + step; k++) {
      const float v = lag_score(t, k, prev, mark);
      lags[k].score = v;
      if (v > best) {
        best = v;
        best_lag = k;
      }
    }
  }

  /* Prefer a quarter, a third or a half of the period when it scores
   * nearly as well: the search tends to land on a multiple. */
  int at4, at3, at2;
  const float r4 = sub_period(t, best_lag, 4, best, &at4);
  const float r3 = sub_period(t, best_lag, 3, best, &at3);
  const float r2 = sub_period(t, best_lag, 2, best, &at2);
  float conf;
  int cand;
  if (r4 > 0.8f) {
    conf = r4;
    cand = at4;
  } else if (r3 > 0.8f) {
    conf = r3;
    cand = at3;
  } else if (r2 > 0.8f) {
    conf = r2;
    cand = at2;
  } else {
    conf = best;
    cand = best_lag;
  }

  /* At full rate: the AMDF over the four lags either side, and a
   * parabola through the best and its neighbours. */
  int period = -1;
  int count = 0;
  float per_f = 0.0f;
  float frac_ratio = 1.0f; /* period / (period + parabola offset) */
  int voiced = 0;
  int direct = 0; /* voiced at once, past the Tracking's second score */
  const int lag4 = cand * 4;
  const int refine = lag4 > 0 && (float)lag4 < t->per_max_tgt * 3.6f;
  if (refine) {
    const int start = (int)(mark + 0.5f);
    float best_d = 1000.0f, before = 10.0f, after = 10.0f, best_v = 10.0f;
    float last = 10.0f;
    int found = -1, want_after = 0;
    for (int lag = lag4 - 4; lag <= lag4 + 3; lag++) {
      const float v = amdf(t, start, lag);
      if (want_after) after = v;
      want_after = 0;
      if (v < best_d) {
        after = 0.0f;
        best_v = v;
        best_d = v;
        before = last;
        found = lag;
        want_after = 1;
      }
      last = v;
    }
    if (want_after) after = amdf(t, start, lag4 + 4);
    const float sa = 10.0f - after, sb = 10.0f - before, sm = 10.0f - best_v;
    float off = 0.0f;
    if (sa < sb && sa < sm) {
      off = ((after - before) * -0.5f) / (after - best_v);
    } else if (sa > sb && sb < sm) {
      off = ((before - after) * 0.5f) / (before - best_v);
    }
    if (off < -1.0f) off = -1.0f;
    if (off > 1.0f) off = 1.0f;
    per_f = (float)found;
    const float lead = mark - (float)(found + t->margin);
    frac_ratio = per_f / (per_f + off);
    if (lead < 0.0f) {
      moved = 1;
      mark = mark + per_f / t->hop_scale;
      t->mark = mark;
    }
    if ((float)t->line_len < mark) {
      moved = 1;
      mark = mark - per_f / t->hop_scale;
      t->mark = mark;
    }
    period = found;
    if (found >= 0) {
      /* Lower pitches in the range need less to count as voiced. */
      conf = conf + (((float)cand - t->per_min_tgt) /
                     (t->per_max_tgt - t->per_min_tgt)) * conf;
      if (t->voiced_on >= conf) {
        t->voiced_count = 0;
      } else {
        count = t->voiced_count + 1 < need ? t->voiced_count + 1 : need;
        t->voiced_count = count;
        if (!(t->voiced_hold >= conf)) {
          count = need;
          t->voiced_count = need;
          direct = 1;
        }
      }
    }
  }
  if (period < 0) {
    count = 0;
    t->voiced_count = 0;
    period = (int)(fs * 0.0033333334f);
    per_f = (float)period;
  }
  const float f0 = fs / per_f;
  float f = f0;
  if (direct || count == need) {
    /* Voiced: glide the search's bounds in around the pitch, then the
     * correction toward the scale. */
    voiced = 1;
    const float f_in = f0 * frac_ratio;
    const float quarter = fs * 0.25f;
    const float per_ms = (per_f * 1000.0f) / fs;
    const float x = f_in / t->ref_hz;
    float pmin = t->per_min + ((quarter * 0.67f) / f0 - t->per_min) * 0.02f;
    if (pmin < t->per_min_tgt) pmin = t->per_min_tgt;
    t->per_min = pmin;
    float pmax = t->per_max + ((quarter * 1.5f) / f0 - t->per_max) * 0.02f;
    if (pmax > t->per_max_tgt) pmax = t->per_max_tgt;
    t->per_max = pmax;
    const float note = 120.0f + le_lx_logf(x) * 17.3123264f;
    int ni = (int)note;
    float frac = note - (float)ni;
    if (frac > 0.5f) {
      ni += 1;
      frac = frac - 1.0f;
    }
    const int pc = ((ni % 12) + 12 - t->key) % 12;
    const signed char* row = k_scales[t->scale];
    const float corr = (float)row[pc] - frac;
    const float alt = frac < 0.0f ? ((float)row[(pc + 11) % 12] - 1.0f) - frac
                                  : ((float)row[(pc + 1) % 12] + 1.0f) - frac;
    const float aim = pick_aim(t->last_aim, corr, alt);
    t->last_aim = aim;
    /* The first 200 ms of a note move at the Speed's start value. */
    float w, wo;
    if (t->held_ms > 200.0f) {
      w = 1.0f;
      wo = 0.0f;
    } else {
      w = t->held_ms * 0.005f;
      wo = 1.0f - w;
    }
    const float d = aim - t->shift;
    float rate = ((d + d) / (w * t->retune_ms_start + wo * t->retune_ms)) *
                 per_ms;
    if (d > 0.0f && rate > d) rate = d;
    if (d < 0.0f && rate < d) rate = d;
    if (fabsf(rate) > TUNE_MAX_STEP) {
      rate = rate < 0.0f ? -TUNE_MAX_STEP : TUNE_MAX_STEP;
    }
    const float shift = t->shift + rate;
    t->shift = shift;
    t->held_ms = per_ms + t->held_ms;
    f = f_in * le_lx_expf(shift * 0.0577623099f);
  } else {
    /* Unvoiced: the bounds glide back out, the correction halves. */
    float pmin = t->per_min + (t->per_min_tgt - t->per_min) * 0.02f;
    float pmax = t->per_max + (t->per_max_tgt - t->per_max) * 0.02f;
    t->held_ms = 0.0f;
    t->last_aim = -100.0f;
    t->shift = t->shift * 0.5f;
    if (pmin < t->per_min_tgt) pmin = t->per_min_tgt;
    t->per_min = pmin;
    if (pmax > t->per_max_tgt) pmax = t->per_max_tgt;
    t->per_max = pmax;
  }

  /* Cut the new grain into the free slot. */
  le_lx_tune_grain* fresh = &t->grain[t->prev];
  cut_grain(t, fresh, t->mark, period);
  fresh->len = period;
  fresh->freq = f0;
  fresh->pos = 0.0f;
  fresh->step = 1.0f;
  fresh->voiced = voiced;
  fresh->looped = 0;
  le_lx_tune_grain* old = &t->grain[t->cur];
  if (voiced) {
    fresh->step = f / f0;
    if (old->voiced) {
      /* The old grain follows the new pitch unless it is far off. */
      const float s = f / old->freq;
      if (fabsf(s / old->step - 1.0f) < 1.2f) old->step = s;
    }
  }
  t->prev = t->cur;
  t->cur = t->cur ^ 1;
  const int hop = voiced ? (int)(per_f / fresh->step + 0.5f)
                         : (int)(per_f * 0.9f);
  t->hop_left = t->hop = hop;
  t->fade_pos = 0.0f;
  t->hop_scale = frac_ratio;

  /* The crossfade into it. */
  float fade;
  const int same = was_voiced == voiced;
  if (!moved && !voiced && !(count == need || was_voiced)) {
    fade = 1.0f; /* unvoiced after unvoiced: a cut */
  } else if (same && !moved) {
    if (old->step == 1.0f && fresh->step == 1.0f) {
      fade = 1.0f / (float)(int)(fs * 0.0005f);
    } else {
      fade = fade_over(fs, hop / 4);
    }
  } else if (same || count == 0) {
    fade = fade_over(fs, hop / 2);
  } else {
    fade = 1.0f / (float)(int)(fs * 0.000166666679f);
  }
  t->fade_step = fade;
  return fade;
}

void le_lx_tune_process(le_lx_tune* t, float* l, float* r, int n) {
  if (t->range_changed) {
    const float lo = k_range_hz[t->range][0], hi = k_range_hz[t->range][1];
    t->mark_max = (t->fs + t->fs) / lo + 10.0f;
    t->per_max_tgt = t->per_max = lane_mul(lane_mul(t->fs, recip(lo)), 0.25f);
    t->per_min_tgt = t->per_min = lane_mul(lane_mul(t->fs, recip(hi)), 0.25f);
    t->range_changed = 0;
  }
  const float c = t->hp_coef;
  for (int i = 0; i < n; i++) {
    float x = (l[i] + r[i]) * 0.5f;
    t->hp[0] = t->hp[0] + (x - t->hp[0]) * c;
    x = x - t->hp[0];
    t->hp[1] = t->hp[1] + (x - t->hp[1]) * c;
    x = x - t->hp[1];
    if (--t->line_pos < 0) t->line_pos = t->line_len - 1;
    t->line[t->line_pos] = x;
    t->quad[t->nquad++] = x;
    if (t->nquad == 4) decimate(t);

    float xf;
    if (--t->hop_left < 0) {
      xf = next_grain(t);
    } else {
      xf = t->fade_pos + t->fade_step;
    }
    t->fade_pos = xf;
    float y;
    if (xf >= 1.0f) {
      t->fade_pos = 1.0f;
      t->fade_step = 0.0f;
      y = grain_read(&t->grain[t->cur]);
    } else {
      const float in = grain_read(&t->grain[t->cur]) * xf;
      const float out = 1.0f - xf;
      y = in + out * grain_read(&t->grain[t->prev]);
    }

    const float fb = t->w2 * t->a2 + t->w1 * t->a1;
    const float ff = t->w2 * t->b2 + t->w1 * t->b1;
    t->w2 = t->w1;
    const float w = y - fb;
    t->w1 = w;
    l[i] = r[i] = ff + w * t->b0;
  }
}
