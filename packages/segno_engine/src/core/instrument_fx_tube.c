/*
 * instrument_fx_tube.c — Dynamic Tube after an instrument (SEG-109,
 * LE_INST_FX_TUBE in instrument_fx.h): a shaper that passes one half of the
 * wave, round where it starts, and whose bias the level of the sound moves.
 * The tone tilts what goes into it one way and what comes out the other. At
 * four times the rate it plays 4 frames late, the dry sound with it.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_over4.h"

enum { TUB_LATE = 4 };

typedef struct tube_channel {
  float pre[2][4], post[2][4]; /* the shelves', low then high */
  double envelope;
  float dc_in[2], dc_out[2];
  float dry[TUB_LATE];
} tube_channel;

typedef struct tube {
  fx_glide v;
  float rate;
  fx_biquad pre[2], post[2];
  float drive, wet, dry;
  double attack, release; /* what a frame keeps of an envelope */
  float bias, bias_goal, bias_step;
  float dc, dc4; /* the blockers', at the rate and at four times it */
  int32_t at;
  fx_over4 over;
  tube_channel ch[2];
} tube;

static size_t tub_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(tube);
}

static float tub_default(int32_t p) {
  switch (p) {
    case LE_IFX_TUB_ON:
    case LE_IFX_TUB_DRY_WET:
      return 1.0f;
    case LE_IFX_TUB_ATTACK:
      return 5.0f;
    case LE_IFX_TUB_RELEASE:
      return 35.0f;
    default:
      return 0.0f;
  }
}

static float tub_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_TUB_DRY_WET:
    case LE_IFX_TUB_BIAS:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_TUB_DRIVE:
    case LE_IFX_TUB_OUTPUT:
      return fx_clamp(v, -15.0f, 15.0f);
    case LE_IFX_TUB_ENVELOPE:
      return fx_clamp(v, -3.0f, 3.0f);
    case LE_IFX_TUB_ATTACK:
      return fx_clamp(v, 1.0f, 400.0f);
    case LE_IFX_TUB_RELEASE:
      return fx_clamp(v, 1.0f, 1500.0f);
    case LE_IFX_TUB_TONE:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_TUB_TYPE:
      return fx_choice(v, 2.0f);
    default:
      return fx_switch(v);
  }
}

static int tub_jumps(int32_t p) {
  return p == LE_IFX_TUB_ON || p == LE_IFX_TUB_TYPE || p == LE_IFX_TUB_OVERSAMPLE;
}

/* ---- the settings ---- */

/* A gentle shelf of `db` below `hz`, or above it. */
static fx_biquad tub_shelf(float hz, float db, float rate, int high) {
  const float a = le_exp10f(db * 0.025f);
  const float w = fminf(hz * 6.2831855f * (1.0f / rate), 3.1101768f);
  const float c = high ? -le_cosf(w) : le_cosf(w);
  const float bend = fmaf(a, a, 1.0f) / 0.1f - (a - 1.0f) * (a - 1.0f);
  const float s = (bend > 0.0f ? sqrtf(bend) : 0.0f) * le_sinf(w);
  /* a high shelf is a low one seen from the other end */
  const float p = a + 1.0f, n = a - 1.0f, turn = high ? -2.0f : 2.0f;
  const float low = fmaf(n, c, p), top = fmaf(-n, c, p);
  const float g = 1.0f / (low + s);
  return (fx_biquad){.b0 = a * (top + s) * g,
                     .b1 = turn * a * fmaf(-p, c, n) * g,
                     .b2 = a * (top - s) * g,
                     .a1 = -turn * fmaf(p, c, n) * g,
                     .a2 = (low - s) * g};
}

/* What a frame keeps of an envelope that takes `ms`: at every rate as at
 * 44.1 kHz. */
static double tub_keep(float ms) { return le_exp(-1.0 / ((double)ms * 44.1)); }

static void tub_coefficients(tube* d) {
  const float* v = d->v.now;
  const float tilt = 15.0f * v[LE_IFX_TUB_TONE];
  d->pre[0] = tub_shelf(40.0f, tilt, d->rate, 0);
  d->pre[1] = tub_shelf(18500.0f, -tilt, d->rate, 1);
  d->post[0] = tub_shelf(40.0f, -tilt, d->rate, 0);
  d->post[1] = tub_shelf(18500.0f, tilt, d->rate, 1);
  d->drive = le_exp10f(v[LE_IFX_TUB_DRIVE] * 0.05f);
  d->wet = v[LE_IFX_TUB_DRY_WET] * le_exp10f(v[LE_IFX_TUB_OUTPUT] * 0.05f) / d->drive;
  d->dry = 1.0f - v[LE_IFX_TUB_DRY_WET];
  d->attack = tub_keep(v[LE_IFX_TUB_ATTACK]);
  d->release = tub_keep(v[LE_IFX_TUB_RELEASE]);
  d->bias_goal = (1.0f - 2.0f * v[LE_IFX_TUB_BIAS]) * 0.65f;
}

/* ---- the shaper ---- */

/* Each kind: where it leaves silence, where it is straight, and between them
 * a polynomial. */
static const struct {
  float from, to, c[5];
} kTub[3] = {
    {-0.2f, 0.2f, {0.025f, 0.5f, 2.5f, 0.0f, -15.625f}},
    {-1.0f, 0.2f, {0.050925926f, 0.5185185f, 1.0f, 0.6481481f, 0.11574074f}},
    {-1.0f, 1.0f, {0.125f, 0.5f, 0.5f, 0.0f, -0.125f}},
};

static float tub_curve(int type, float x) {
  if (x < kTub[type].from) return 0.0f;
  if (x <= kTub[type].to) {
    const float* c = kTub[type].c;
    return (((c[4] * x + c[3]) * x + c[2]) * x + c[1]) * x + c[0];
  }
  if (x <= 9.0f) return x;
  const float d = x - 9.0f;
  return (((4.0f * d - 9.0f) * d + 5.0f) * d + 1.0f) * d + 9.0f;
}

/* On a line between points a 4096th of -10..10 apart. */
static float tub_shape(int type, float v) {
  const float p = fx_clamp((v + 10.0f) * 204.8f, 0.0f, 4096.0f);
  const float i = (float)(int32_t)p;
  const float a = tub_curve(type, i * 0.0048828125f - 10.0f);
  const float b = tub_curve(type, fminf(i + 1.0f, 4096.0f) * 0.0048828125f - 10.0f);
  return fmaf(p - i, b - a, a);
}

/* ---- the effect ---- */

static int tub_type(const tube* d) { return (int)d->v.now[LE_IFX_TUB_TYPE]; }

/* At rest the blockers hold what the shaper makes of silence, so nothing is
 * heard until something is played. */
static int tub_reset(void* p) {
  tube* d = (tube*)p;
  memset(d->ch, 0, sizeof(d->ch));
  memset(&d->over, 0, sizeof(d->over));
  d->at = 0;
  d->bias = d->bias_goal;
  const float shaped = tub_shape(tub_type(d), d->bias);
  for (int k = 0; k < 2; ++k) d->ch[k].dc_in[0] = shaped;
  return 1;
}

static void tub_init(void* p, int32_t sample_rate, const float* v) {
  tube* d = (tube*)p;
  d->rate = (float)sample_rate;
  d->bias_step = 9.6708568f / d->rate; /* 4.2 decades a second */
  d->dc = le_powf(0.999f, 44100.0f / d->rate);
  d->dc4 = le_powf(0.999f, 44100.0f / (4.0f * d->rate));
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_TUB_PARAMS);
  tub_coefficients(d);
  (void)tub_reset(d);
}

static void tub_set_values(void* p, const float* v) {
  tube* d = (tube*)p;
  if (d->v.now[LE_IFX_TUB_OVERSAMPLE] != v[LE_IFX_TUB_OVERSAMPLE]) {
    memset(&d->over, 0, sizeof(d->over));
  }
  fx_glide_to(&d->v, v, tub_jumps);
  tub_coefficients(d);
}

static float tub_block_dc(tube_channel* c, float keep, float x) {
  for (int k = 0; k < 2; ++k) {
    const float y = fmaf(keep, c->dc_out[k], x - c->dc_in[k]);
    c->dc_in[k] = x;
    c->dc_out[k] = y;
    x = y;
  }
  return x;
}

/* Up to the shaper: what goes in, and what the envelope adds to it. */
static float tub_in(const tube* d, tube_channel* c, float x, float* at) {
  const float y = fx_biquad_fused(&d->pre[1], c->pre[1], fx_biquad_fused(&d->pre[0], c->pre[0], x));
  const double level = fabsf(y);
  c->envelope =
      fma(c->envelope - level, c->envelope <= level ? d->attack : d->release, level);
  *at = fmaf((float)c->envelope, -d->v.now[LE_IFX_TUB_ENVELOPE], d->bias);
  return y * d->drive;
}

static float tub_out(const tube* d, tube_channel* c, float dry, float y) {
  y = fx_biquad_fused(&d->post[1], c->post[1], fx_biquad_fused(&d->post[0], c->post[0], y));
  return d->dry * dry + d->wet * y;
}

static void tub_frame(tube* d, int type, int over, float* left, float* right) {
  static const fx_over4_design kOver =
      FX_OVER4_DESIGN(0.12073212f, 0.66320205f, 0.39036217f, 0.8907868f);
  float* x[2] = {left, right};
  float y[2], at[2], dry[2] = {*left, *right};
  for (int k = 0; k < 2; ++k) y[k] = tub_in(d, &d->ch[k], *x[k], &at[k]);
  if (over) {
    le_f4 four[2];
    fx_over4_up(&d->over, &kOver, (le_f4){y[0], y[0], y[1], y[1]}, four);
    for (int s = 0; s < 2; ++s) {
      for (int b = 0; b < 4; ++b) {
        const int k = b >> 1;
        four[s][b] = tub_block_dc(&d->ch[k], d->dc4, tub_shape(type, four[s][b] + at[k]));
      }
    }
    const le_f4 down = fx_over4_down(&d->over, &kOver, four);
    y[0] = down[0];
    y[1] = down[2];
  } else {
    for (int k = 0; k < 2; ++k) {
      y[k] = tub_block_dc(&d->ch[k], d->dc, tub_shape(type, y[k] + at[k]));
    }
  }
  for (int k = 0; k < 2; ++k) {
    tube_channel* c = &d->ch[k];
    if (over) dry[k] = c->dry[d->at];
    c->dry[d->at] = *x[k];
    *x[k] = tub_out(d, c, dry[k], y[k]);
  }
}

static void tub_process(void* p, float* left, float* right, int32_t frames) {
  tube* d = (tube*)p;
  const int type = tub_type(d), over = d->v.now[LE_IFX_TUB_OVERSAMPLE] >= 0.5f;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) tub_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      d->bias = fmaf(d->bias_goal - d->bias, d->bias_step, d->bias);
      tub_frame(d, type, over, &left[i], &right[i]);
      d->at = (d->at + 1) % TUB_LATE;
    }
    at += n;
  }
}

static int32_t tub_latency(int32_t sample_rate, const float* v) {
  (void)sample_rate;
  return v[LE_IFX_TUB_OVERSAMPLE] >= 0.5f ? TUB_LATE : 0;
}

const le_inst_fx le_ifx_tube = {
    .id = LE_INST_FX_TUBE,
    .params = LE_IFX_TUB_PARAMS,
    .size = tub_size,
    .def = tub_default,
    .clamp = tub_clamp,
    .init = tub_init,
    .set_values = tub_set_values,
    .reset = tub_reset,
    .process = tub_process,
    .latency = tub_latency,
};
