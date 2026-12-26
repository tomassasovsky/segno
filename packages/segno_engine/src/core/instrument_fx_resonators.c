/*
 * instrument_fx_resonators.c — Resonators after an instrument (SEG-109,
 * LE_INST_FX_RESONATORS in instrument_fx.h): five tuned echoes, each through a
 * low-pass of its own. The first hears both sides and plays on both; the
 * second and fourth are the left's, the third and fifth the right's.
 */
#include "instrument_fx_dsp.h"

enum { RSN_COUNT = 5, RSN_EACH = 4 };
enum { RSN_LOW = 0, RSN_HIGH, RSN_BAND, RSN_NOTCH };

#define RSN_LINE_S 0.3f
#define RSN_RAMP 100 /* frames a new length takes */

typedef struct rsn_echo {
  fx_biquad damp;
  float z[4];
  float back, gain; /* what it feeds back, and its level */
  float length, step, goal;
  int32_t ramp; /* frames to go to `goal` */
  float last;
  float* line;
  int32_t at;
} rsn_echo;

typedef struct resonators {
  fx_glide v;
  float rate;
  fx_biquad rumble, filter;
  float rumble_z[2][4], filter_z[2][4];
  float dry, same, cross; /* a side's own echoes, and the other's */
  rsn_echo echo[RSN_COUNT];
  int32_t size;
  int started;
} resonators;

static int32_t rsn_frames(int32_t rate) { return (int32_t)((float)rate * RSN_LINE_S); }

static size_t rsn_size(int32_t rate) {
  return sizeof(resonators) + RSN_COUNT * (size_t)rsn_frames(rate) * sizeof(float);
}

static float rsn_default(int32_t p) {
  switch (p) {
    case LE_IFX_RSN_FILTER_FREQUENCY:
      return 500.0f;
    case LE_IFX_RSN_FILTER_MODE:
      return (float)RSN_BAND;
    case LE_IFX_RSN_DECAY:
      return 50.0f;
    case LE_IFX_RSN_COLOR:
      return 90.0f;
    case LE_IFX_RSN_DRY_WET:
      return 0.5f;
    case LE_IFX_RSN_GAIN:
      return 0.0f;
    case LE_IFX_RSN_NOTE:
      return 48.0f;
    default:
      break;
  }
  if (p < LE_IFX_RSN_ON_1) return 1.0f;
  const int32_t of = (p - LE_IFX_RSN_ON_1) % RSN_EACH;
  return p == LE_IFX_RSN_ON_1 || of == 3 ? 1.0f : 0.0f;
}

static float rsn_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_RSN_ON:
    case LE_IFX_RSN_FILTER_ON:
    case LE_IFX_RSN_POSITIVE:
    case LE_IFX_RSN_EVEN:
      return fx_switch(v);
    case LE_IFX_RSN_FILTER_FREQUENCY:
      return fx_clamp(v, 50.0f, 8000.0f);
    case LE_IFX_RSN_FILTER_MODE:
      return fx_choice(v, 3.0f);
    case LE_IFX_RSN_DECAY:
    case LE_IFX_RSN_COLOR:
      return fx_clamp(v, 0.0f, 100.0f);
    case LE_IFX_RSN_WIDTH:
    case LE_IFX_RSN_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_RSN_GAIN:
      return fx_clamp(v, -15.0f, 15.0f);
    case LE_IFX_RSN_NOTE:
      return fx_clamp(v, 12.0f, 84.0f);
    default:
      break;
  }
  switch ((p - LE_IFX_RSN_ON_1) % RSN_EACH) {
    case 0:
      return fx_switch(v);
    case 1:
      return fx_clamp(v, -24.0f, 24.0f);
    case 2:
      return fx_clamp(v, -50.0f, 50.0f);
    default:
      return fx_clamp(v, 0.0003162f, 1.9953f);
  }
}

static int rsn_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_RSN_ON:
    case LE_IFX_RSN_FILTER_ON:
    case LE_IFX_RSN_FILTER_MODE:
    case LE_IFX_RSN_POSITIVE:
    case LE_IFX_RSN_EVEN:
      return 1;
    default:
      return p >= LE_IFX_RSN_ON_1 && (p - LE_IFX_RSN_ON_1) % RSN_EACH == 0;
  }
}

/* A MIDI note's frequency, on a line between points a fifth of one apart. */
static float rsn_hz(float note) {
  const float u = fx_clamp(fmaf(note, 5.0f, 1381.8816f), 0.0f, 2400.0f);
  const int32_t i = (int32_t)u;
  const float a = le_exp2f((float)((i - 1200) / 60.0));
  const float b = le_exp2f((float)((i - 1199) / 60.0));
  return i >= 2400 ? a : fmaf(b - a, u - (float)i, a);
}

/* A low-pass at `w` radians a frame. */
static fx_biquad rsn_low_pass(float w, float q) {
  const float s = le_sinf(w) / q, c = le_cosf(w), n = 1.0f / (s + 1.0f);
  fx_biquad f = {.b1 = (1.0f - c) * n, .a1 = c * -2.0f * n, .a2 = (1.0f - s) * n};
  f.b0 = f.b2 = f.b1 * 0.5f;
  return f;
}

static fx_biquad rsn_high_pass(float w, float q) {
  const float s = le_sinf(w) / q, c = le_cosf(w), n = 1.0f / (s + 1.0f);
  fx_biquad f = {.b1 = -(c + 1.0f) * n, .a1 = c * -2.0f * n, .a2 = (1.0f - s) * n};
  f.b0 = f.b2 = (c + 1.0f) * 0.5f * n;
  return f;
}

static fx_biquad rsn_filter(int mode, float hz, float rate) {
  const float w = hz * 6.2831855f / rate;
  if (mode == RSN_LOW) return rsn_low_pass(fminf(w, 3.1101768f), 1.414f);
  if (mode == RSN_HIGH) return rsn_high_pass(fminf(w, 3.1101768f), 1.414f);
  /* two octaves wide */
  const float x = fminf(w, mode == RSN_BAND ? 2.984513f : 3.1101768f);
  const float s = le_sinf(x), a = le_sinhf(x * 0.6931472f / s) * s, n = 1.0f / (a + 1.0f);
  fx_biquad f = {.a1 = -2.0f * le_cosf(x) * n, .a2 = (1.0f - a) * n};
  if (mode == RSN_BAND) {
    f.b0 = a * n;
    f.b2 = -a * n;
  } else {
    f.b0 = f.b2 = n;
    f.b1 = f.a1;
  }
  return f;
}

/* How far, in radians, `f` turns a sine at `hz`: behind is below 0. */
static float rsn_phase(const fx_biquad* f, float hz, float rate) {
  float w = hz * 3.1415927f;
  w = (w + w) / rate;
  const float s = le_sinf(w), c = le_cosf(w);
  const float s2 = c * (s * -2.0f), c2 = fmaf(c, c, s * -s);
  const float up_re = fmaf(f->b0, c2, fmaf(f->b1, c, f->b0));
  const float up_im = fmaf(-f->b1, s, f->b0 * s2);
  const float down_re = fmaf(f->a2, c2, fmaf(f->a1, c, 1.0f));
  const float down_im = fmaf(-f->a1, s, f->a2 * s2);
  const float size = fmaf(down_re, down_re, down_im * down_im);
  const float im = fmaf(-up_re, down_im, down_re * up_im);
  const float re = fmaf(up_re, down_re, up_im * down_im);
  return le_atan2f(im / size, re / size);
}

static void rsn_tune(resonators* d, int k) {
  const float* v = d->v.now;
  const float* of = v + LE_IFX_RSN_ON_1 + k * RSN_EACH;
  rsn_echo* e = &d->echo[k];
  float note = v[LE_IFX_RSN_NOTE], cents = v[LE_IFX_RSN_TUNE_1];
  if (k > 0) {
    note += of[1];
    cents += of[2];
  }
  note = fx_clamp(note + cents * 0.01f, -13.0f, 109.0f);
  const float bright = fmaf(v[LE_IFX_RSN_COLOR], 0.75f, 24.0f) * 0.01f;
  const float top = rsn_hz(fmaf(bright, 111.0f - note, note + 24.0f));
  e->damp = rsn_low_pass(fminf(top * 6.2831855f * (1.0f / d->rate), 3.1101768f), 0.6f);
  const float hz = rsn_hz(note);
  const float phase = rsn_phase(&e->damp, hz, d->rate);
  const float length = (d->rate / 1000.0f) * (1000.0f / (hz + hz * phase / -6.2831855f));
  if (!d->started) {
    e->length = e->goal = length;
  } else if (length != e->goal) {
    e->goal = length;
    e->step = (length - e->length) / (float)RSN_RAMP;
    e->ramp = RSN_RAMP;
  }
  const float decay = v[LE_IFX_RSN_DECAY];
  const float rings = v[LE_IFX_RSN_EVEN] != 0.0f ? hz : sqrtf(hz) * 12.0f;
  const float back = -1.0f / fmaf(rings, decay * decay * 5e-5f, 1.0f) + 1.0f;
  e->back = v[LE_IFX_RSN_POSITIVE] != 0.0f ? back : -back;
  e->gain = of[3] * (k == 0 ? 0.5f : 1.0f);
}

static void rsn_coefficients(resonators* d) {
  const float* v = d->v.now;
  d->filter = rsn_filter((int)v[LE_IFX_RSN_FILTER_MODE], v[LE_IFX_RSN_FILTER_FREQUENCY], d->rate);
  for (int k = 0; k < RSN_COUNT; ++k) rsn_tune(d, k);
  const float mix = v[LE_IFX_RSN_DRY_WET];
  float dry = 0.5f * (le_cosf(mix * 3.1415927f) + 1.0f);
  float wet = 0.5f * (le_cosf((mix + 1.0f) * 3.1415927f) + 1.0f) *
              le_powf(10.0f, v[LE_IFX_RSN_GAIN] * 0.05f) * 0.25f;
  if (fabsf(dry) < 1e-12f) dry = 0.0f;
  if (fabsf(wet) < 1e-12f) wet = 0.0f;
  const float narrow = 0.5f - v[LE_IFX_RSN_WIDTH] * 0.5f;
  d->dry = dry;
  d->cross = wet * narrow;
  d->same = wet * (1.0f - narrow);
}

static int rsn_reset(void* p) {
  resonators* d = (resonators*)p;
  memset(d->rumble_z, 0, sizeof(d->rumble_z));
  memset(d->filter_z, 0, sizeof(d->filter_z));
  for (int k = 0; k < RSN_COUNT; ++k) {
    rsn_echo* e = &d->echo[k];
    memset(e->z, 0, sizeof(e->z));
    memset(e->line, 0, (size_t)d->size * sizeof(float));
    e->last = 0.0f;
    e->length = e->goal;
    e->ramp = 0;
  }
  return 1;
}

static void rsn_init(void* p, int32_t sample_rate, const float* v) {
  resonators* d = (resonators*)p;
  d->rate = (float)sample_rate;
  d->size = rsn_frames(sample_rate);
  float* line = (float*)(d + 1);
  for (int k = 0; k < RSN_COUNT; ++k) d->echo[k].line = line + (size_t)k * (size_t)d->size;
  d->rumble = rsn_high_pass(fminf(188.49556f * (1.0f / d->rate), 3.1101768f), 0.2f);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_RSN_PARAMS);
  rsn_coefficients(d);
  d->started = 1;
}

static void rsn_set_values(void* p, const float* v) {
  resonators* d = (resonators*)p;
  fx_glide_to(&d->v, v, rsn_jumps);
  rsn_coefficients(d);
}

static float rsn_echo_run(rsn_echo* e, int32_t size, float x) {
  if (e->ramp > 0) e->length = --e->ramp == 0 ? e->goal : e->length + e->step;
  e->line[e->at] = fx_biquad_fused(&e->damp, e->z, fmaf(e->last, e->back, x));
  const int32_t whole = (int32_t)e->length;
  const int32_t i = e->at >= whole ? e->at - whole : e->at - whole + size;
  const float now = e->line[i], before = e->line[i > 0 ? i - 1 : size - 1];
  e->last = fmaf(before - now, e->length - (float)whole, now);
  e->at = e->at + 1 < size ? e->at + 1 : 0;
  return e->last * e->gain;
}

static void rsn_run(resonators* d, float* left, float* right, int32_t frames) {
  const float* v = d->v.now;
  const int filtered = v[LE_IFX_RSN_FILTER_ON] != 0.0f;
  int on[RSN_COUNT];
  for (int k = 0; k < RSN_COUNT; ++k) on[k] = v[LE_IFX_RSN_ON_1 + k * RSN_EACH] != 0.0f;
  for (int32_t i = 0; i < frames; ++i) {
    float x[2] = {left[i], right[i]}, y[2] = {0.0f, 0.0f};
    for (int c = 0; c < 2; ++c) {
      x[c] = fx_biquad_fused(&d->rumble, d->rumble_z[c], x[c]);
      if (filtered) x[c] = fx_biquad_fused(&d->filter, d->filter_z[c], x[c]);
    }
    if (on[0]) y[0] = y[1] = rsn_echo_run(&d->echo[0], d->size, x[0] + x[1]);
    for (int k = 1; k < RSN_COUNT; ++k) {
      const int c = (k - 1) % 2;
      if (on[k]) y[c] += rsn_echo_run(&d->echo[k], d->size, x[c]);
    }
    left[i] = fmaf(left[i], d->dry, fmaf(y[0], d->same, y[1] * d->cross));
    right[i] = fmaf(right[i], d->dry, fmaf(y[1], d->same, y[0] * d->cross));
  }
}

static void rsn_process(void* p, float* left, float* right, int32_t frames) {
  resonators* d = (resonators*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) rsn_coefficients(d);
    rsn_run(d, left + at, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_resonators = {
    .id = LE_INST_FX_RESONATORS,
    .params = LE_IFX_RSN_PARAMS,
    .size = rsn_size,
    .def = rsn_default,
    .clamp = rsn_clamp,
    .init = rsn_init,
    .set_values = rsn_set_values,
    .reset = rsn_reset,
    .process = rsn_process,
};
