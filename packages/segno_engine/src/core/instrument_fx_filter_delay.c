/*
 * instrument_fx_filter_delay.c — Filter Delay after an instrument (SEG-109,
 * LE_INST_FX_FILTER_DELAY in instrument_fx.h): three delays, one of the left,
 * one of both sides and one of the right, each through a band of its own,
 * going round and placed between the sides.
 *
 * A new time is taken up as the mode says: a tape changes speed, two read
 * points fade into each other, or the one jumps.
 */
#include "instrument_fx_dsp.h"

enum { FDL_TAPS = 3, FDL_POINTS = 16, FDL_ROWS = 256, FDL_EVERY = 128 };
enum { FDL_TAPE, FDL_FADE, FDL_JUMP };

/* A tap's settings, from its first. */
enum {
  FDL_IN = 0,
  FDL_FILTER,
  FDL_FREQUENCY,
  FDL_WIDTH,
  FDL_SYNC,
  FDL_BEATS,
  FDL_SWING,
  FDL_TIME,
  FDL_FEEDBACK,
  FDL_PAN,
  FDL_VOLUME,
  FDL_TAP_PARAMS
};

#define FDL_LONGEST_MS 4600.0f

typedef struct fdl_tap {
  fx_biquad high, low;
  float high_z[4], low_z[4];
  float y;          /* what it played last */
  float left, right; /* its gains */
  float target;     /* frames */
  float s1, s2;     /* the tape's, smoothed twice */
  int64_t late[2], step; /* frames, of 2^32 parts: a tape has only the first */
  float* line;
} fdl_tap;

typedef struct filter_delay {
  fx_glide v;
  float per_ms, tempo;
  int32_t mode;
  int32_t tick;    /* frames to the next look at the times */
  int32_t fresh;   /* nothing has played since the start */
  float keeps;     /* the tape's smoothing */
  double gain[2], gain_step[2];
  int32_t point;   /* the one that fades in */
  int32_t mask, at, count; /* the lines' length less 1, where they are written, and since when */
  float dry;
  fdl_tap tap[FDL_TAPS];
  float sinc[FDL_ROWS + 1][FDL_POINTS];
} filter_delay;

static int32_t fdl_frames(int32_t rate) {
  int32_t n = 1024;
  while (n < (int32_t)(FDL_LONGEST_MS * (float)rate * 0.001f)) n *= 2;
  return n;
}

static size_t fdl_size(int32_t rate) {
  return sizeof(filter_delay) + FDL_TAPS * (size_t)fdl_frames(rate) * sizeof(float);
}

/* Which setting of a tap `p` is, or -1. */
static int32_t fdl_setting(int32_t p) {
  if (p < LE_IFX_FDL_IN_1 || p >= LE_IFX_FDL_IN_1 + FDL_TAPS * FDL_TAP_PARAMS) return -1;
  return (p - LE_IFX_FDL_IN_1) % FDL_TAP_PARAMS;
}

static float fdl_default(int32_t p) {
  static const float hz[FDL_TAPS] = {704.0f, 449.0f, 918.0f};
  static const float beats[FDL_TAPS] = {2.0f, 0.0f, 4.0f};
  static const float feedback[FDL_TAPS] = {0.21f, 0.46f, 0.24f};
  const int32_t s = fdl_setting(p);
  if (s < 0) return p == LE_IFX_FDL_DRY ? 1.5848932f : 1.0f;
  const int32_t n = (p - LE_IFX_FDL_IN_1) / FDL_TAP_PARAMS;
  switch (s) {
    case FDL_FREQUENCY:
      return hz[n];
    case FDL_WIDTH:
      return 4.0f;
    case FDL_BEATS:
      return beats[n];
    case FDL_SWING:
      return 0.0f;
    case FDL_TIME:
      return 10.0f;
    case FDL_FEEDBACK:
      return feedback[n];
    case FDL_PAN:
      return (float)(n - 1);
    case FDL_VOLUME:
      return 1.5848932f;
    default:
      return 1.0f;
  }
}

static float fdl_clamp(int32_t p, float v) {
  if (p == LE_IFX_FDL_MODE) return fx_choice(v, 2.0f);
  if (p == LE_IFX_FDL_DRY) return fx_clamp(v, 0.0f, 1.9952623f);
  switch (fdl_setting(p)) {
    case FDL_FREQUENCY:
      return fx_clamp(v, 50.0f, 18000.0f);
    case FDL_WIDTH:
      return fx_clamp(v, 0.5f, 9.0f);
    case FDL_BEATS:
      return fx_choice(v, 7.0f);
    case FDL_SWING:
      return fx_clamp(v, -0.333f, 0.333f);
    case FDL_TIME:
      return fx_clamp(v, 1.0f, 999.0f);
    case FDL_FEEDBACK:
      return fx_clamp(v, 0.0f, 1.0f);
    case FDL_PAN:
      return fx_clamp(v, -1.0f, 1.0f);
    case FDL_VOLUME:
      return fx_clamp(v, 0.0f, 1.9952623f);
    default:
      return fx_switch(v);
  }
}

/* A time has the mode's own way. */
static int fdl_jumps(int32_t p) {
  if (p == LE_IFX_FDL_DRY) return 0;
  switch (fdl_setting(p)) {
    case FDL_FREQUENCY:
    case FDL_WIDTH:
    case FDL_FEEDBACK:
    case FDL_PAN:
    case FDL_VOLUME:
      return 0;
    default:
      return 1;
  }
}

/* ---- the settings ---- */

static const float* fdl_values(const filter_delay* d, int n) {
  return &d->v.now[LE_IFX_FDL_IN_1 + n * FDL_TAP_PARAMS];
}

/* An amplitude, which at the end of its range is none. */
static float fdl_volume(float v) { return v <= 0.00031623f ? 0.0f : v; }

static float fdl_target(const filter_delay* d, const float* v) {
  static const float beats[8] = {0.25f, 0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f, 4.0f};
  float ms = v[FDL_TIME];
  if (v[FDL_SYNC] >= 0.5f) {
    const float b = beats[(int)v[FDL_BEATS]];
    ms = (b + b * v[FDL_SWING]) * 60000.0f / d->tempo;
  }
  const float frames = d->per_ms * fminf(ms, FDL_LONGEST_MS - 1.0f);
  return fx_clamp(frames, 9.0f, (float)(d->mask + 1 - FDL_POINTS));
}

static void fdl_coefficients(filter_delay* d) {
  d->dry = fdl_volume(d->v.now[LE_IFX_FDL_DRY]);
  for (int n = 0; n < FDL_TAPS; ++n) {
    fdl_tap* t = &d->tap[n];
    const float* v = fdl_values(d, n);
    const float half = fx_exp2_line(v[FDL_WIDTH] * 0.5f), rate = d->per_ms * 1000.0f;
    t->low = fx_biquad_design(fminf(half * v[FDL_FREQUENCY], 18000.0f), rate, 0);
    t->high = fx_biquad_design(fmaxf(1.0f / half * v[FDL_FREQUENCY], 50.0f), rate, 1);
    const float turn = fmaf(v[FDL_PAN], 0.7853982f, 0.7853982f), volume = fdl_volume(v[FDL_VOLUME]);
    t->left = volume * le_cosf(turn);
    t->right = volume * le_cosf(1.5707964f - turn);
    t->target = fdl_target(d, v);
  }
}

/* ---- starting over ---- */

static int64_t fdl_parts(float frames) { return (int64_t)((double)frames * 4294967296.0); }

/* Every delay where it is to be. */
static void fdl_settle(filter_delay* d) {
  for (int n = 0; n < FDL_TAPS; ++n) {
    fdl_tap* t = &d->tap[n];
    t->s1 = t->s2 = t->target;
    t->late[0] = t->late[1] = fdl_parts(t->target);
    t->step = 0;
  }
  d->tick = 0;
}

/* A line reads as silence before the frames it `count`s, but for the few a
 * sinc reaches, so the older ones can stay where they are. */
static int fdl_reset(void* p) {
  filter_delay* d = (filter_delay*)p;
  d->count = 0;
  d->fresh = 1;
  for (int n = 0; n < FDL_TAPS; ++n) {
    fdl_tap* t = &d->tap[n];
    memset(t->high_z, 0, sizeof(t->high_z));
    memset(t->low_z, 0, sizeof(t->low_z));
    t->y = 0.0f;
    for (int32_t i = 1; i <= FDL_POINTS; ++i) t->line[(d->at - i) & d->mask] = 0.0f;
  }
  return 1;
}

/* A low-pass at 0.95 of half the rate, at 256 places between two frames. */
static void fdl_table(filter_delay* d) {
  const double beta = 15.707963267948966, top = fx_bessel(beta);
  for (int32_t r = 0; r <= FDL_ROWS; ++r) {
    for (int32_t k = 0; k < FDL_POINTS; ++k) {
      const double t = (double)r / FDL_ROWS + (double)(FDL_POINTS / 2 - 1 - k);
      const double u = t / (FDL_POINTS / 2), x = 0.95 * 3.141592653589793 * t;
      const double window = fx_bessel(beta * sqrt(fmax(1.0 - u * u, 0.0))) / top;
      d->sinc[r][k] = (float)(window * 0.95 * (t == 0.0 ? 1.0 : le_sin(x) / x));
    }
  }
}

static void fdl_init(void* p, int32_t sample_rate, const float* v) {
  filter_delay* d = (filter_delay*)p;
  const int32_t frames = fdl_frames(sample_rate);
  d->per_ms = (float)sample_rate * 0.001f;
  d->tempo = 120.0f;
  d->mask = frames - 1;
  for (int n = 0; n < FDL_TAPS; ++n) d->tap[n].line = (float*)(d + 1) + n * frames;
  /* 2 % is left after 0.4 s */
  d->keeps = le_expf(-3.9120231f / (0.4f * (float)sample_rate / (float)FDL_EVERY));
  d->mode = (int32_t)v[LE_IFX_FDL_MODE];
  fdl_table(d);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_FDL_PARAMS);
  fdl_coefficients(d);
  (void)fdl_reset(d);
}

static void fdl_set_values(void* p, const float* v) {
  filter_delay* d = (filter_delay*)p;
  for (int n = 0; n < FDL_TAPS; ++n) {
    const int32_t at = LE_IFX_FDL_IN_1 + n * FDL_TAP_PARAMS + FDL_FILTER;
    if (d->v.now[at] == v[at]) continue;
    memset(d->tap[n].high_z, 0, sizeof(d->tap[n].high_z));
    memset(d->tap[n].low_z, 0, sizeof(d->tap[n].low_z));
  }
  fx_glide_to(&d->v, v, fdl_jumps);
  fdl_coefficients(d);
  if ((int32_t)v[LE_IFX_FDL_MODE] == d->mode) return;
  d->mode = (int32_t)v[LE_IFX_FDL_MODE];
  fdl_settle(d);
  /* no fade is under way, and one point is heard */
  for (int g = 0; g < 2; ++g) {
    d->gain[g] = g == d->point ? 1.0 : 0.0;
    d->gain_step[g] = 0.0;
  }
}

static void fdl_set_tempo(void* p, float bpm) {
  filter_delay* d = (filter_delay*)p;
  if (bpm <= 0.0f || bpm == d->tempo) return;
  d->tempo = bpm;
  fdl_coefficients(d);
}

/* ---- the times ---- */

/* A new time is looked at now and then: every fade, or 128 frames. */
static void fdl_look(filter_delay* d) {
  if (d->fresh) fdl_settle(d);
  d->fresh = 0;
  d->tick = d->mode == FDL_FADE ? (int32_t)(25.0f * d->per_ms) : FDL_EVERY;
  if (d->mode == FDL_FADE) {
    d->point = 1 - d->point;
    for (int g = 0; g < 2; ++g) {
      d->gain_step[g] = ((g == d->point ? 1.0 : 0.0) - d->gain[g]) / (double)d->tick;
    }
  }
  for (int n = 0; n < FDL_TAPS; ++n) {
    fdl_tap* t = &d->tap[n];
    if (d->mode == FDL_FADE) {
      t->late[d->point] = fdl_parts(t->target);
      continue;
    }
    if (d->mode == FDL_JUMP) {
      t->late[0] = fdl_parts(t->target);
      t->step = 0;
      continue;
    }
    t->s1 = t->target * (1.0f - d->keeps) + t->s1 * d->keeps;
    t->s2 = (1.0f - d->keeps) * t->s1 + t->s2 * d->keeps;
    t->step = (fdl_parts(t->s2) - t->late[0]) / FDL_EVERY;
  }
}

static float fdl_read(const filter_delay* d, const float* line, int64_t late) {
  if (d->count < (int32_t)(late >> 32)) return 0.0f;
  const int64_t from = ((int64_t)(d->at + d->mask + 1) << 32) - late;
  const uint32_t part = (uint32_t)from;
  const int32_t i = (int32_t)(from >> 32);
  if (d->mode == FDL_JUMP) return line[i & d->mask];
  const float* h = d->sinc[part >> 24];
  const float f = d->mode == FDL_TAPE ? (float)((part >> 9) & 0x7FFF) / 32768.0f : 0.0f;
  float sum[4] = {0};
  for (int32_t k = 0; k < FDL_POINTS; ++k) {
    const float g = h[k] + (h[k + FDL_POINTS] - h[k]) * f;
    sum[k & 3] += g * line[(i - (FDL_POINTS / 2 - 1) + k) & d->mask];
  }
  return (sum[0] + sum[1]) + (sum[2] + sum[3]);
}

static float fdl_delayed(filter_delay* d, fdl_tap* t) {
  if (d->mode == FDL_FADE) {
    if (t->late[0] == t->late[1]) {
      return (float)(d->gain[0] + d->gain[1]) * fdl_read(d, t->line, t->late[0]);
    }
    return fmaf((float)d->gain[0], fdl_read(d, t->line, t->late[0]),
                (float)d->gain[1] * fdl_read(d, t->line, t->late[1]));
  }
  const float y = fdl_read(d, t->line, t->late[0]);
  t->late[0] += t->step;
  return y;
}

/* ---- the effect ---- */

static void fdl_tap_run(filter_delay* d, int n, float left, float right, float* out) {
  static const float hears[FDL_TAPS][2] = {{1.0f, 0.0f}, {0.707f, 0.707f}, {0.0f, 1.0f}};
  fdl_tap* t = &d->tap[n];
  const float* v = fdl_values(d, n);
  float x = 0.0f;
  if (v[FDL_IN] >= 0.5f) x = fmaf(hears[n][0], left, hears[n][1] * right);
  x = fmaf(-t->y, v[FDL_FEEDBACK], x);
  if (v[FDL_FILTER] >= 0.5f) {
    x = fx_biquad_fused(&t->low, t->low_z, fx_biquad_fused(&t->high, t->high_z, x));
  }
  t->y = fdl_delayed(d, t);
  t->line[d->at] = x;
  out[0] += t->left * t->y;
  out[1] += t->right * t->y;
}

static void fdl_process(void* p, float* left, float* right, int32_t frames) {
  filter_delay* d = (filter_delay*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) fdl_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      float out[2] = {0.0f, 0.0f};
      if (d->tick == 0) fdl_look(d);
      --d->tick;
      for (int t = 0; t < FDL_TAPS; ++t) fdl_tap_run(d, t, left[i], right[i], out);
      for (int g = 0; g < 2; ++g) d->gain[g] += d->gain_step[g];
      d->at = (d->at + 1) & d->mask;
      if (d->count <= d->mask) ++d->count;
      left[i] = fmaf(left[i], d->dry, out[0]);
      right[i] = fmaf(right[i], d->dry, out[1]);
    }
    at += n;
  }
}

const le_inst_fx le_ifx_filter_delay = {
    .id = LE_INST_FX_FILTER_DELAY,
    .params = LE_IFX_FDL_PARAMS,
    .size = fdl_size,
    .def = fdl_default,
    .clamp = fdl_clamp,
    .init = fdl_init,
    .set_values = fdl_set_values,
    .set_tempo = fdl_set_tempo,
    .reset = fdl_reset,
    .process = fdl_process,
};
