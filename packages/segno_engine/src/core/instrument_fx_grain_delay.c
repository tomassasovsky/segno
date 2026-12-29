/*
 * instrument_fx_grain_delay.c — Grain Delay after an instrument (SEG-109,
 * LE_INST_FX_GRAIN_DELAY in instrument_fx.h): a delay on each side read in
 * short overlapping grains, each at a pitch, a delay and a random change of
 * both that it keeps while it lasts. The feedback crosses the sides.
 *
 * Two grains play on each side at a time, half a grain apart; the right's
 * are a quarter behind the left's. So one of the four starts every quarter of
 * a grain: left, right, left, right.
 */
#include "instrument_fx_dsp.h"

/* 4.6 s, the spray, and what the lowest pitch adds over the longest grain. */
#define GDL_SECONDS 6.1f

enum { GDL_STEPS = 512 }; /* of the clock, a quarter of a grain */

typedef struct gdl_grain {
  float delay; /* ms, at its middle */
  float drift; /* ms more of it over its whole length */
} gdl_grain;

typedef struct grain_delay {
  fx_glide v;
  float rate, tempo;
  float by;         /* clock steps a frame */
  float phase;      /* in steps */
  int32_t quarter;  /* which of the four started last */
  gdl_grain grain[4]; /* the left's two, then the right's */
  float speed;      /* a grain's, for the pitch */
  float length;     /* a grain's, s */
  float base;       /* the delay time, ms */
  float spray, scatter;
  float feedback, dry, wet;
  float back;       /* the right's last output */
  int32_t random;
  int32_t fresh;    /* nothing has played since the start */
  int32_t size, at, count; /* of each line, the newest, those since a reset */
  float* line[2];
} grain_delay;

static int32_t gdl_frames(int32_t rate) { return (int32_t)((float)rate * GDL_SECONDS) + 2; }

static size_t gdl_size(int32_t rate) {
  return sizeof(grain_delay) + 2 * (size_t)gdl_frames(rate) * sizeof(float);
}

static float gdl_default(int32_t p) {
  switch (p) {
    case LE_IFX_GDL_FREQUENCY:
      return 60.0f;
    case LE_IFX_GDL_TIME:
      return 40.0f;
    case LE_IFX_GDL_ON:
    case LE_IFX_GDL_DRY_WET:
    case LE_IFX_GDL_SYNC:
    case LE_IFX_GDL_BEATS:
      return 1.0f;
    default:
      return 0.0f;
  }
}

static float gdl_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_GDL_FREQUENCY:
      return fx_clamp(v, 1.0f, 150.0f);
    case LE_IFX_GDL_SPRAY:
      return fx_clamp(v, 0.0f, 500.0f);
    case LE_IFX_GDL_PITCH:
      return fx_clamp(v, -36.0f, 12.0f);
    case LE_IFX_GDL_RANDOM_PITCH:
      return fx_clamp(v, 0.0f, 161.2f);
    case LE_IFX_GDL_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.95f);
    case LE_IFX_GDL_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_GDL_TIME:
      return fx_clamp(v, 1.0f, 128.0f);
    case LE_IFX_GDL_BEATS:
      return fx_choice(v, 7.0f);
    case LE_IFX_GDL_SWING:
      return fx_clamp(v, -0.333f, 0.333f);
    default:
      return fx_switch(v);
  }
}

/* What a grain takes as it starts needs no glide. */
static int gdl_jumps(int32_t p) {
  return p != LE_IFX_GDL_FREQUENCY && p != LE_IFX_GDL_FEEDBACK && p != LE_IFX_GDL_DRY_WET;
}

/* ---- the settings ---- */

/* `v` as presets keep it, by the root of its place in 0..top. */
static float gdl_squared(float v, float top) {
  const float x = (float)(sqrt((double)v) / sqrt((double)top)) * sqrtf(top);
  return x * x;
}

/* The speed `pitch` semitones give, on a line between 512ths of an octave. */
static float gdl_speed(float pitch) {
  const float x = (pitch / 12.0f + 32.0f) * 512.0f;
  const int32_t i = (int32_t)x;
  const float a = le_exp2f((float)i / 512.0f - 32.0f);
  return a + (x - (float)i) * (le_exp2f((float)(i + 1) / 512.0f - 32.0f) - a);
}

static void gdl_coefficients(grain_delay* d) {
  static const float beats[8] = {0.25f, 0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f, 4.0f};
  const float* v = d->v.now;
  const double range = le_log10(150.0);
  const float hz =
      (float)le_exp10((double)(float)(le_log10((double)v[LE_IFX_GDL_FREQUENCY]) / range) * range);
  d->by = hz * 4.0f * ((float)GDL_STEPS / d->rate);
  d->length = 1.0f / hz;
  d->speed = gdl_speed(v[LE_IFX_GDL_PITCH]);
  d->spray = gdl_squared(v[LE_IFX_GDL_SPRAY], 500.0f);
  d->scatter = gdl_squared(v[LE_IFX_GDL_RANDOM_PITCH], 161.2f);
  d->base = v[LE_IFX_GDL_TIME];
  if (v[LE_IFX_GDL_SYNC] >= 0.5f) {
    const float b = beats[(int32_t)v[LE_IFX_GDL_BEATS]];
    d->base = (b * v[LE_IFX_GDL_SWING] + b) * (60000.0f / d->tempo);
    if (d->base >= 4600.0f) d->base = 4599.0f;
  }
  d->feedback = v[LE_IFX_GDL_FEEDBACK];
  const float mix = v[LE_IFX_GDL_DRY_WET];
  d->dry = 0.5f * (le_cosf(mix * 3.1415927f) + 1.0f);
  d->wet = 0.5f * (le_cosf((mix + 1.0f) * 3.1415927f) + 1.0f);
}

/* ---- the grains ---- */

/* From 0 to 1. */
static float gdl_random(grain_delay* d) {
  d->random = (int32_t)((int64_t)d->random * 48271 % 2147483647);
  return (float)d->random / 2147483648.0f;
}

/* A grain faster than the sound gets closer to it as it plays. */
static float gdl_drift(grain_delay* d) {
  const float by = 2.0f * (gdl_random(d) - 0.5f);
  return ((1.0f - d->speed) * 1000.0f + d->scatter * by) * d->length;
}

static float gdl_delay(grain_delay* d) { return gdl_random(d) * d->spray + d->base; }

/* In the order they start. */
static const int32_t kGdlNext[4] = {0, 2, 1, 3};

/* It starts in the middle of four grains that drift alike. */
static void gdl_start(grain_delay* d) {
  const float drift = gdl_drift(d);
  d->phase = 0.0f;
  d->quarter = 0;
  for (int k = 0; k < 4; ++k) {
    d->grain[kGdlNext[k]] = (gdl_grain){.delay = gdl_delay(d), .drift = drift};
  }
}

/* The lines read as silence past the frames `count` names. */
static int gdl_reset(void* p) {
  grain_delay* d = (grain_delay*)p;
  d->back = 0.0f;
  d->count = 0;
  d->fresh = 1;
  gdl_start(d);
  return 1;
}

static void gdl_init(void* p, int32_t sample_rate, const float* v) {
  grain_delay* d = (grain_delay*)p;
  d->rate = (float)sample_rate;
  d->tempo = 120.0f;
  d->random = 12345;
  d->size = gdl_frames(sample_rate);
  d->line[0] = (float*)(d + 1);
  d->line[1] = d->line[0] + d->size;
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_GDL_PARAMS);
  gdl_coefficients(d);
  (void)gdl_reset(d);
}

static void gdl_set_values(void* p, const float* v) {
  grain_delay* d = (grain_delay*)p;
  fx_glide_to(&d->v, v, gdl_jumps);
  gdl_coefficients(d);
  if (d->fresh) gdl_start(d);
}

static void gdl_set_tempo(void* p, float bpm) {
  grain_delay* d = (grain_delay*)p;
  if (bpm == d->tempo) return;
  d->tempo = bpm;
  gdl_coefficients(d);
  if (d->fresh) gdl_start(d);
}

/* ---- audio ---- */

/* The line `ms` ago, between two frames. */
static float gdl_read(const grain_delay* d, const float* line, float ms) {
  const float back = fx_clamp(ms * (d->rate * 0.001f), 0.0f, (float)(d->size - 2));
  const int32_t i = (int32_t)back;
  if (i >= d->count) return 0.0f;
  const int32_t at = d->at >= i ? d->at - i : d->at - i + d->size;
  const float now = line[at];
  const float then = i + 1 >= d->count ? 0.0f : line[at > 0 ? at - 1 : d->size - 1];
  return (then - now) * (back - (float)i) + now;
}

/* What side `k` plays, `along` its first grain, from -1/2 to 1/2. */
static float gdl_side(const grain_delay* d, int k, float along) {
  const gdl_grain* g = &d->grain[2 * k];
  const float other = along < 0.0f ? along + 0.5f : along - 0.5f;
  const float share = 0.5f - 0.5f * le_cosf((along + 0.5f) * 6.2831855f);
  return gdl_read(d, d->line[k], along * g[0].drift + g[0].delay) * share +
         gdl_read(d, d->line[k], other * g[1].drift + g[1].delay) * (1.0f - share);
}

static void gdl_frame(grain_delay* d, float* left, float* right) {
  d->phase += d->by;
  if (d->phase >= (float)GDL_STEPS) {
    d->phase -= (float)GDL_STEPS;
    d->quarter = (d->quarter + 1) & 3;
    gdl_grain* g = &d->grain[kGdlNext[d->quarter]];
    g->drift = gdl_drift(d);
    g->delay = gdl_delay(d);
  }
  const float along = d->phase / (4.0f * (float)GDL_STEPS) - 0.5f;
  d->at = d->at + 1 < d->size ? d->at + 1 : 0;
  if (d->count < d->size) ++d->count;
  d->line[0][d->at] = d->back * d->feedback + *left;
  const float l = gdl_side(d, 0, along + 0.25f * (float)d->quarter);
  d->line[1][d->at] = l * d->feedback + *right;
  const float r = gdl_side(d, 1, along + 0.25f * (float)((d->quarter + 3) & 3));
  d->back = r;
  *left = l * d->wet + *left * d->dry;
  *right = r * d->wet + *right * d->dry;
}

static void gdl_process(void* p, float* left, float* right, int32_t frames) {
  grain_delay* d = (grain_delay*)p;
  d->fresh = 0;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) gdl_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) gdl_frame(d, &left[i], &right[i]);
    at += n;
  }
}

const le_inst_fx le_ifx_grain_delay = {
    .id = LE_INST_FX_GRAIN_DELAY,
    .params = LE_IFX_GDL_PARAMS,
    .size = gdl_size,
    .def = gdl_default,
    .clamp = gdl_clamp,
    .init = gdl_init,
    .set_values = gdl_set_values,
    .set_tempo = gdl_set_tempo,
    .reset = gdl_reset,
    .process = gdl_process,
};
