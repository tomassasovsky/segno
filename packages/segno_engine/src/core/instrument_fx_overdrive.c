/*
 * instrument_fx_overdrive.c — Overdrive after an instrument (SEG-109,
 * LE_INST_FX_OVERDRIVE in instrument_fx.h): a band of the sound, levelled by
 * a fast compressor, shaped at four times the rate, tilted by the tone and
 * clipped softly. What the compressor turned down comes back after, so quiet
 * notes stay quiet. 5 frames late, the dry sound with it.
 */
#include "instrument_fx_dsp.h"

#define OVD_PI 3.14159265358979323846

enum { OVD_LATE = 5 };

/* Two all-pass sections in series. */
typedef struct ovd_branch {
  float in[2], out[2];
} ovd_branch;

typedef struct ovd_filter {
  float b0, b1, b2, a1, a2;
} ovd_filter;

typedef struct ovd_channel {
  float low[4], high[4]; /* the band's two filters: in, in, out, out */
  float low_out;         /* the low-pass's, a frame ago */
  ovd_branch up[2], up4[2], down4[2], down[2];
  float late4, late2; /* odd samples waiting for the next pair */
  float dc_in[2], dc_out[2];
  float tone_in, tone_out;
  float dry[OVD_LATE];
} ovd_channel;

typedef struct overdrive {
  fx_glide v;
  float rate;
  ovd_filter low, high;
  float drive, wet, dry;
  float tone_b, tone_a, bright, dark;
  float makeup, threshold; /* the threshold in octaves */
  float limit;             /* and as a level */
  double attack, release, envelope;
  float dc;
  int32_t at;
  ovd_channel ch[2];
} overdrive;

static size_t ovd_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(overdrive);
}

static float ovd_default(int32_t p) {
  switch (p) {
    case LE_IFX_OVD_ON:
      return 1.0f;
    case LE_IFX_OVD_FREQUENCY:
      return 1250.0f;
    case LE_IFX_OVD_WIDTH:
      return 6.5f;
    case LE_IFX_OVD_DYNAMICS:
      return 0.5f;
    default:
      return 50.0f;
  }
}

static float ovd_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_OVD_ON:
      return fx_switch(v);
    case LE_IFX_OVD_FREQUENCY:
      return fx_clamp(v, 50.0f, 20000.0f);
    case LE_IFX_OVD_WIDTH:
      return fx_clamp(v, 0.5f, 9.0f);
    case LE_IFX_OVD_DYNAMICS:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_clamp(v, 0.0f, 100.0f);
  }
}

static int ovd_jumps(int32_t p) { return p == LE_IFX_OVD_ON; }

/* A second-order low or high-pass at `hz`. */
static ovd_filter ovd_design(float hz, float rate, int high) {
  float w = (1.0f / rate) * (hz * 6.2831855f);
  if (w > 3.1101768f) w = 3.1101768f;
  const float c = le_cosf(w), a = le_sinf(w) / 1.414f;
  const float n = 1.0f / (a + 1.0f);
  ovd_filter f = {.a1 = c * -2.0f * n, .a2 = (1.0f - a) * n};
  if (high) {
    f.b0 = f.b2 = (c + 1.0f) * 0.5f * n;
    f.b1 = n * -(c + 1.0f);
  } else {
    f.b1 = (1.0f - c) * n;
    f.b0 = f.b2 = f.b1 * 0.5f;
  }
  return f;
}

static float ovd_filter_run(const ovd_filter* f, float* z, float x) {
  const float y = f->b0 * x + f->b1 * z[0] + f->b2 * z[1] - f->a1 * z[2] - f->a2 * z[3];
  z[1] = z[0];
  z[0] = x;
  z[3] = z[2];
  z[2] = y;
  return y;
}

static void ovd_coefficients(overdrive* d) {
  const float* v = d->v.now;
  /* through its place in the range and back, as presets keep it */
  const double range = le_log10(400.0);
  const float place = (float)(le_log10((double)v[LE_IFX_OVD_FREQUENCY] / 50.0) / range);
  const float hz = (float)(50.0 * le_exp10(range * (double)place));
  const float half = le_exp2f(v[LE_IFX_OVD_WIDTH] * 0.5f);
  d->low = ovd_design(fminf(half * hz, 20000.0f), d->rate, 0);
  d->high = ovd_design(fmaxf(hz * (1.0f / half), 50.0f), d->rate, 1);
  d->makeup = le_exp10f(v[LE_IFX_OVD_DYNAMICS] * 18.0f * 0.05f);
  d->limit = le_exp10f(v[LE_IFX_OVD_DYNAMICS] * -32.0f * 0.05f);
  d->threshold = le_log2f(d->limit);
  d->drive = le_exp10f(v[LE_IFX_OVD_DRIVE] * 0.01f * 36.0f * 0.05f);
  d->wet = (float)le_sin((double)(v[LE_IFX_OVD_DRY_WET] * 0.01f) * (OVD_PI * 0.5));
  d->dry = sqrtf(fmaxf(1.0f - d->wet * d->wet, 0.0f));
  d->bright = (float)le_sin((double)(v[LE_IFX_OVD_TONE] * 0.01f) * (OVD_PI * 0.5));
  d->dark = sqrtf(fmaxf(1.0f - d->bright * d->bright, 0.0f));
}

/* At rest the shaper holds its offset, so a sound starts without a click. */
static int ovd_reset(void* p) {
  overdrive* d = (overdrive*)p;
  const float offset = 0.25f, shaped = 0.24768518f;
  d->envelope = 0.0;
  d->at = 0;
  for (int k = 0; k < 2; ++k) {
    ovd_channel* c = &d->ch[k];
    memset(c, 0, sizeof(*c));
    for (int b = 0; b < 2; ++b) {
      for (int s = 0; s < 2; ++s) {
        c->up[b].in[s] = c->up[b].out[s] = c->up4[b].in[s] = c->up4[b].out[s] = offset;
        c->down4[b].in[s] = c->down4[b].out[s] = shaped;
        c->down[b].in[s] = c->down[b].out[s] = shaped;
      }
    }
    c->late4 = c->late2 = c->dc_in[0] = shaped;
  }
  return 1;
}

static void ovd_init(void* p, int32_t sample_rate, const float* v) {
  overdrive* d = (overdrive*)p;
  d->rate = (float)sample_rate;
  d->attack = le_exp(-1.0 / ((double)sample_rate * 0.000005000000353902578));
  d->release = le_exp(-1.0 / ((double)sample_rate * 0.00005000000074505806));
  d->dc = le_powf(0.999f, 44100.0f / d->rate);
  /* the tone turns at the same place for every rate, 320 of 44100 */
  const float t = le_tanf((1.0f / 44100.0f) * 320.0f * 3.1415927f);
  d->tone_b = 1.0f / (1.0f / t + 1.0f);
  d->tone_a = (1.0f - 1.0f / t) / (1.0f / t + 1.0f);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_OVD_PARAMS);
  ovd_coefficients(d);
  (void)ovd_reset(d);
}

static void ovd_set_values(void* p, const float* v) {
  overdrive* d = (overdrive*)p;
  fx_glide_to(&d->v, v, ovd_jumps);
}

/* ---- the shaper, at four times the rate ---- */

static const float kOvdA[2] = {0.07986642f, 0.54535365f};
static const float kOvdB[2] = {0.28382933f, 0.8344119f};

static inline float ovd_pass(ovd_branch* s, const float* c, float x) {
  for (int k = 0; k < 2; ++k) {
    const float y = s->in[k] + (x - s->out[k]) * c[k];
    s->in[k] = x;
    s->out[k] = y;
    x = y;
  }
  return x;
}

static inline float ovd_shape(float v) {
  v = fx_clamp(v, -1.5f, 1.5f);
  return v - v * v * v * 0.14814815f;
}

static float ovd_shaped(ovd_channel* c, float x) {
  const float half[2] = {ovd_pass(&c->up[0], kOvdA, x), ovd_pass(&c->up[1], kOvdB, x)};
  float down[2];
  for (int k = 0; k < 2; ++k) {
    const float even = ovd_shape(ovd_pass(&c->up4[0], kOvdA, half[k]));
    const float odd = ovd_shape(ovd_pass(&c->up4[1], kOvdB, half[k]));
    down[k] = 0.5f * (ovd_pass(&c->down4[0], kOvdA, even) + ovd_pass(&c->down4[1], kOvdB, c->late4));
    c->late4 = odd;
  }
  const float y = 0.5f * (ovd_pass(&c->down[0], kOvdA, down[0]) + ovd_pass(&c->down[1], kOvdB, c->late2));
  c->late2 = down[1];
  return y;
}

/* ---- the effect ---- */

static float ovd_band(overdrive* d, ovd_channel* c, float x) {
  const float y = ovd_filter_run(&d->high, c->high, c->low_out);
  c->low_out = ovd_filter_run(&d->low, c->low, x);
  return y;
}

/* The compressor's gain: 8 to 1 over the threshold, following the wave. */
static float ovd_gain(overdrive* d, float left, float right) {
  const double a = fabsf(fmaxf(left, right));
  d->envelope = a + (d->envelope > a ? d->release : d->attack) * (d->envelope - a);
  const float e = (float)d->envelope;
  if (e <= d->limit) return d->makeup;
  const float by = (d->threshold - le_log2f(e + 1e-16f)) * 0.875f;
  return d->makeup * le_exp2f(fx_clamp(by, -31.0f, 31.0f));
}

static float ovd_channel_run(overdrive* d, ovd_channel* c, float x, float band, float gain) {
  float y = ovd_shaped(c, band * gain * d->drive + 0.25f);
  for (int k = 0; k < 2; ++k) {
    const float out = c->dc_out[k] * d->dc + (y - c->dc_in[k]);
    c->dc_in[k] = y;
    c->dc_out[k] = out;
    y = out;
  }
  const float low = d->tone_b * y + d->tone_b * c->tone_in - d->tone_a * c->tone_out;
  c->tone_in = y;
  c->tone_out = low;
  y = fx_soft_clip(low * d->dark + (y - low) * d->bright);
  const float dry = c->dry[d->at];
  c->dry[d->at] = x;
  return d->dry * dry + (1.0f / gain) * (y * d->wet);
}

static void ovd_process(void* p, float* left, float* right, int32_t frames) {
  overdrive* d = (overdrive*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) ovd_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      const float l = ovd_band(d, &d->ch[0], left[i]);
      const float r = ovd_band(d, &d->ch[1], right[i]);
      const float gain = ovd_gain(d, l, r);
      left[i] = ovd_channel_run(d, &d->ch[0], left[i], l, gain);
      right[i] = ovd_channel_run(d, &d->ch[1], right[i], r, gain);
      d->at = d->at + 1 < OVD_LATE ? d->at + 1 : 0;
    }
    at += n;
  }
}

const le_inst_fx le_ifx_overdrive = {
    .id = LE_INST_FX_OVERDRIVE,
    .params = LE_IFX_OVD_PARAMS,
    .size = ovd_size,
    .def = ovd_default,
    .clamp = ovd_clamp,
    .init = ovd_init,
    .set_values = ovd_set_values,
    .reset = ovd_reset,
    .process = ovd_process,
};
