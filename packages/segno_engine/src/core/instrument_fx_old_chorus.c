/*
 * instrument_fx_old_chorus.c — the older Chorus after an instrument
 * (SEG-109, LE_INST_FX_OLD_CHORUS in instrument_fx.h): two short delays a
 * side, swept by a sine at a different place in each of the four, the first
 * behind a high-pass, both fed back.
 */
#include "instrument_fx_dsp.h"

enum { OCH_WAVE = 512, OCH_EVERY = 3 }; /* the delays move every third frame */

/* 30 ms, and at the lowest rate room for the shortest delay. */
#define OCH_SECONDS 0.03f

typedef struct och_line {
  float phase; /* of the sweep, in steps of the wave */
  float delay, step;
  float out;
  float low_in, low_out; /* the loop's low-pass */
  float* mem;
} och_line;

typedef struct old_chorus {
  fx_glide v;
  float rate;
  float wave[OCH_WAVE + 1];
  float sweep; /* wave steps a tick */
  float b0, b1, a1, a2;   /* the high-pass */
  float loop_b, loop_a;
  float dry, wet, feedback;
  int32_t frames, at, count;
  float high[2][4];
  och_line line[2][2];
  float mem[];
} old_chorus;

static int32_t och_frames(int32_t sample_rate) {
  return (int32_t)((float)sample_rate * OCH_SECONDS) + 4;
}

static size_t och_size(int32_t sample_rate) {
  return sizeof(old_chorus) + 4 * (size_t)och_frames(sample_rate) * sizeof(float);
}

static float och_default(int32_t p) {
  switch (p) {
    case LE_IFX_OCH_DELAY_1:
      return 3.0f;
    case LE_IFX_OCH_HIGH_PASS:
      return 1000.0f;
    case LE_IFX_OCH_DELAY_2:
      return 7.0f;
    case LE_IFX_OCH_MODE_2:
      return 2.0f;
    case LE_IFX_OCH_AMOUNT:
      return 1.9f;
    case LE_IFX_OCH_RATE:
      return 1.01f;
    case LE_IFX_OCH_DRY_WET:
      return 0.5f;
    case LE_IFX_OCH_ON:
    case LE_IFX_OCH_POSITIVE:
    case LE_IFX_OCH_HIGH_QUALITY:
      return 1.0f;
    default:
      return 0.0f;
  }
}

static float och_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_OCH_DELAY_1:
    case LE_IFX_OCH_DELAY_2:
      return fx_clamp(v, 0.01f, 20.0f);
    case LE_IFX_OCH_HIGH_PASS:
      return fx_clamp(v, 20.0f, 15000.0f);
    case LE_IFX_OCH_MODE_2:
      return fx_choice(v, 2.0f);
    case LE_IFX_OCH_AMOUNT:
      return fx_clamp(v, 0.0f, 6.5f);
    case LE_IFX_OCH_RATE:
      return fx_clamp(v, 0.03f, 10.0f);
    case LE_IFX_OCH_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.95f);
    case LE_IFX_OCH_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static int och_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_OCH_DELAY_1:
    case LE_IFX_OCH_DELAY_2:
    case LE_IFX_OCH_HIGH_PASS:
    case LE_IFX_OCH_AMOUNT:
    case LE_IFX_OCH_RATE:
    case LE_IFX_OCH_FEEDBACK:
    case LE_IFX_OCH_DRY_WET:
      return 0;
    default:
      return 1;
  }
}

static int och_is(const old_chorus* d, int32_t p) { return d->v.now[p] >= 0.5f; }

static void och_coefficients(old_chorus* d) {
  const float* v = d->v.now;
  float w = 6.2831855f * v[LE_IFX_OCH_HIGH_PASS] / d->rate;
  if (w > 3.1101768f) w = 3.1101768f;
  const float c = le_cosf(w), s = le_sinf(w) / 1.414f;
  const float k = 1.0f / (1.0f + s);
  d->b0 = (1.0f + c) * 0.5f * k;
  d->b1 = -(1.0f + c) * k;
  d->a1 = -2.0f * c * k;
  d->a2 = (1.0f - s) * k;
  d->sweep = (float)OCH_WAVE / (float)((int32_t)d->rate / OCH_EVERY) * v[LE_IFX_OCH_RATE] *
             (och_is(d, LE_IFX_OCH_TIMES_20) ? 20.0f : 1.0f);
  const float mix = v[LE_IFX_OCH_DRY_WET];
  d->dry = (le_cosf(3.1415927f * mix) + 1.0f) * 0.5f;
  d->wet = (le_cosf(3.1415927f * (mix + 1.0f)) + 1.0f) * 0.5f;
  if (v[LE_IFX_OCH_MODE_2] > 0.0f) d->wet *= 0.8f;
  d->feedback = och_is(d, LE_IFX_OCH_POSITIVE) ? v[LE_IFX_OCH_FEEDBACK] : -v[LE_IFX_OCH_FEEDBACK];
}

/* Where delay `k`'s sweep has it now, in frames. */
static float och_target(const old_chorus* d, const och_line* l, int k) {
  const float* v = d->v.now;
  const float ms = d->rate * 0.001f;
  const int linked = k == 0 || och_is(d, LE_IFX_OCH_LINK);
  const float at = v[linked ? LE_IFX_OCH_DELAY_1 : LE_IFX_OCH_DELAY_2];
  if (k == 1 && v[LE_IFX_OCH_MODE_2] == 1.0f) return at * ms;
  const int32_t i = (int32_t)l->phase;
  const float s = d->wave[i] + (l->phase - (float)i) * (d->wave[i + 1] - d->wave[i]);
  return fmaxf(2.0f, (at + v[LE_IFX_OCH_AMOUNT] * s) * ms);
}

static void och_advance(och_line* l, float by) {
  l->phase += by;
  while (l->phase >= (float)OCH_WAVE) l->phase -= (float)OCH_WAVE;
}

static int och_reset(void* p) {
  old_chorus* d = (old_chorus*)p;
  memset(d->mem, 0, 4 * (size_t)d->frames * sizeof(float));
  memset(d->high, 0, sizeof(d->high));
  d->at = d->count = 0;
  for (int side = 0; side < 2; ++side) {
    for (int k = 0; k < 2; ++k) {
      och_line* l = &d->line[side][k];
      l->out = l->low_in = l->low_out = l->step = 0.0f;
      l->delay = och_target(d, l, k);
    }
  }
  return 1;
}

static void och_init(void* p, int32_t sample_rate, const float* v) {
  static const float degrees[2][2] = {{170.0f, 0.0f}, {288.0f, 75.0f}};
  old_chorus* d = (old_chorus*)p;
  d->rate = (float)sample_rate;
  d->frames = och_frames(sample_rate);
  for (int i = 0; i <= OCH_WAVE; ++i) {
    d->wave[i] = (float)le_sin(6.283185307179586 * (double)i / OCH_WAVE);
  }
  const float t = 1.0f / le_tanf(3.1415927f * fminf(18500.0f / d->rate, 0.49f));
  d->loop_b = 1.0f / (1.0f + t);
  d->loop_a = (1.0f - t) / (1.0f + t);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_OCH_PARAMS);
  och_coefficients(d);
  const float start = (float)OCH_WAVE / 14700.0f *
                      (10.0f + v[LE_IFX_OCH_RATE] * (och_is(d, LE_IFX_OCH_TIMES_20) ? 20.0f : 1.0f));
  for (int side = 0; side < 2; ++side) {
    for (int k = 0; k < 2; ++k) {
      och_line* l = &d->line[side][k];
      l->mem = d->mem + (side * 2 + k) * d->frames;
      l->phase = degrees[side][k] * 1.4222223f;
      och_advance(l, start);
    }
  }
  (void)och_reset(d);
}

static void och_set_values(void* p, const float* v) {
  old_chorus* d = (old_chorus*)p;
  fx_glide_to(&d->v, v, och_jumps);
  och_coefficients(d);
}

/* What the loop makes of the delay's last output. */
static float och_loop(const old_chorus* d, och_line* l) {
  if (!och_is(d, LE_IFX_OCH_HIGH_QUALITY)) return l->out;
  l->low_out = (l->out + l->low_in) * d->loop_b - l->low_out * d->loop_a;
  l->low_in = l->out;
  return 2.0f * fx_soft_clip(l->low_out * 0.5f);
}

static float och_line_run(const old_chorus* d, och_line* l, float x) {
  l->mem[d->at] = x + d->feedback * och_loop(d, l);
  const int32_t whole = (int32_t)l->delay;
  const float f = l->delay - (float)whole;
  int32_t i = d->at - whole;
  if (i < 0) i += d->frames;
  const float a = l->mem[i], b = l->mem[i > 0 ? i - 1 : d->frames - 1];
  if (och_is(d, LE_IFX_OCH_HIGH_QUALITY)) {
    const float g = (1.0f - f) / (1.0f + f);
    l->out = b + g * a - g * l->out;
  } else {
    l->out = a + f * (b - a);
  }
  l->delay += l->step;
  return l->out;
}

static void och_tick(old_chorus* d) {
  for (int side = 0; side < 2; ++side) {
    for (int k = 0; k < 2; ++k) {
      och_line* l = &d->line[side][k];
      och_advance(l, d->sweep);
      l->step = (och_target(d, l, k) - l->delay) / (float)OCH_EVERY;
    }
  }
}

static float och_side_run(old_chorus* d, int side, float x) {
  float* z = d->high[side];
  const float high = d->b0 * x + d->b1 * z[0] + d->b0 * z[1] - d->a1 * z[2] - d->a2 * z[3];
  z[1] = z[0];
  z[0] = x;
  z[3] = z[2];
  z[2] = high;
  float y = och_line_run(d, &d->line[side][0], high);
  if (d->v.now[LE_IFX_OCH_MODE_2] > 0.0f) y += och_line_run(d, &d->line[side][1], x);
  return d->dry * x + d->wet * y;
}

static void och_process(void* p, float* left, float* right, int32_t frames) {
  old_chorus* d = (old_chorus*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) och_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      if (d->count == 0) och_tick(d);
      d->count = d->count + 1 < OCH_EVERY ? d->count + 1 : 0;
      left[i] = och_side_run(d, 0, left[i]);
      right[i] = och_side_run(d, 1, right[i]);
      d->at = d->at + 1 < d->frames ? d->at + 1 : 0;
    }
    at += n;
  }
}

const le_inst_fx le_ifx_old_chorus = {
    .id = LE_INST_FX_OLD_CHORUS,
    .params = LE_IFX_OCH_PARAMS,
    .size = och_size,
    .def = och_default,
    .clamp = och_clamp,
    .init = och_init,
    .set_values = och_set_values,
    .reset = och_reset,
    .process = och_process,
};
