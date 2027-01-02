/*
 * instrument_fx_eq_three.c — EQ Three after an instrument (SEG-109,
 * LE_INST_FX_EQ_THREE in instrument_fx.h): the sound split in three by two
 * crossovers in a row, a gain and a switch for each band, and the bands
 * added up again.
 */
#include "instrument_fx_dsp.h"

enum { EQ3_SECTIONS = 4, EQ3_CHAINS = 4 };
/* the least a band's gain goes to, -70 dB */
#define EQ3_SILENT 0.000316228f

enum { EQ3_LOW = 0, EQ3_REST, EQ3_MID, EQ3_HIGH };

typedef struct eq3_section {
  float b0, b1, b2, a1, a2;
} eq3_section;

typedef struct eq3_state {
  float x1, x2, y1, y2;
} eq3_state;

typedef struct eq_three {
  fx_glide v;
  float rate;
  int32_t sections; /* of each chain, that run */
  float gain[3];
  eq3_section c[EQ3_CHAINS][EQ3_SECTIONS];
  eq3_state z[2][EQ3_CHAINS][EQ3_SECTIONS];
} eq_three;

static size_t eq3_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(eq_three);
}

static float eq3_default(int32_t p) {
  switch (p) {
    case LE_IFX_EQ3_FREQ_LOW:
      return 250.0f;
    case LE_IFX_EQ3_FREQ_HIGH:
      return 2500.0f;
    default:
      return 1.0f;
  }
}

static float eq3_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_EQ3_LOW:
    case LE_IFX_EQ3_MID:
    case LE_IFX_EQ3_HIGH:
      return fx_clamp(v, 0.0f, 1.9952623f);
    case LE_IFX_EQ3_FREQ_LOW:
      return fx_clamp(v, 50.0f, 5000.0f);
    case LE_IFX_EQ3_FREQ_HIGH:
      return fx_clamp(v, 200.0f, 18000.0f);
    default:
      return fx_switch(v);
  }
}

static int eq3_jumps(int32_t p) { return p == LE_IFX_EQ3_SLOPE; }

/* One order-2 piece of a low-pass or a high-pass. */
static eq3_section eq3_cut(double g, double damping, int high) {
  const double d = 1.0 / (1.0 + g * damping + g * g);
  const double b = high ? d : g * g * d;
  return (eq3_section){
      .b0 = (float)b,
      .b1 = (float)(high ? -2.0 * b : 2.0 * b),
      .b2 = (float)b,
      .a1 = (float)(2.0 * (g * g - 1.0) * d),
      .a2 = (float)((1.0 - g * damping + g * g) * d),
  };
}

/* Each chain is one filter of half its order, twice, so that the two sides
 * of a crossover add up to the whole. */
static void eq3_coefficients(eq_three* e) {
  const float* v = e->v.now;
  e->sections = v[LE_IFX_EQ3_SLOPE] >= 0.5f ? 4 : 2;
  const int kinds = e->sections / 2;
  for (int side = 0; side < 2; ++side) {
    const float hz = v[side ? LE_IFX_EQ3_FREQ_HIGH : LE_IFX_EQ3_FREQ_LOW];
    /* in float: how this rounds moves a low crossover */
    const double g = (double)le_tanf(fminf(hz / e->rate, 0.499f) * 3.1415927f);
    for (int k = 0; k < e->sections; ++k) {
      const double damping =
          2.0 * le_sin((2 * (k % kinds) + 1) * 3.141592653589793 / (4 * kinds));
      e->c[side ? EQ3_MID : EQ3_LOW][k] = eq3_cut(g, damping, 0);
      e->c[side ? EQ3_HIGH : EQ3_REST][k] = eq3_cut(g, damping, 1);
    }
  }
  for (int b = 0; b < 3; ++b) {
    const float gain = v[LE_IFX_EQ3_LOW + b];
    /* all the way down is silence */
    e->gain[b] = gain <= EQ3_SILENT ? 0.0f : gain * v[LE_IFX_EQ3_LOW_ON + b];
  }
}

static void eq3_init(void* d, int32_t sample_rate, const float* v) {
  eq_three* e = (eq_three*)d;
  e->rate = (float)sample_rate;
  fx_glide_init(&e->v, sample_rate, v, LE_IFX_EQ3_PARAMS);
  eq3_coefficients(e);
}

static void eq3_set_values(void* d, const float* v) {
  eq_three* e = (eq_three*)d;
  fx_glide_to(&e->v, v, eq3_jumps);
  eq3_coefficients(e);
}

static int eq3_reset(void* d) {
  eq_three* e = (eq_three*)d;
  memset(e->z, 0, sizeof(e->z));
  return 1;
}

static float eq3_chain(const eq_three* e, int chain, eq3_state* z, float x) {
  for (int k = 0; k < e->sections; ++k) {
    const eq3_section* c = &e->c[chain][k];
    eq3_state* s = &z[k];
    const float in = c->b1 * s->x1 + c->b0 * x + c->b2 * s->x2;
    const float y = in - c->a1 * s->y1 - c->a2 * s->y2;
    s->x2 = s->x1;
    s->x1 = x;
    s->y2 = s->y1;
    s->y1 = y;
    x = y;
  }
  return x;
}

static void eq3_process(void* d, float* left, float* right, int32_t frames) {
  eq_three* e = (eq_three*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&e->v, frames - at, &moved);
    if (moved) eq3_coefficients(e);
    for (int ch = 0; ch < 2; ++ch) {
      float* x = (ch ? right : left) + at;
      eq3_state(*z)[EQ3_SECTIONS] = e->z[ch];
      for (int32_t i = 0; i < n; ++i) {
        const float low = eq3_chain(e, EQ3_LOW, z[EQ3_LOW], x[i]);
        const float rest = eq3_chain(e, EQ3_REST, z[EQ3_REST], x[i]);
        const float mid = eq3_chain(e, EQ3_MID, z[EQ3_MID], rest);
        const float high = eq3_chain(e, EQ3_HIGH, z[EQ3_HIGH], rest);
        x[i] = low * e->gain[0] + mid * e->gain[1] + high * e->gain[2];
      }
    }
    at += n;
  }
}

const le_inst_fx le_ifx_eq_three = {
    .id = LE_INST_FX_EQ_THREE,
    .params = LE_IFX_EQ3_PARAMS,
    .size = eq3_size,
    .def = eq3_default,
    .clamp = eq3_clamp,
    .init = eq3_init,
    .set_values = eq3_set_values,
    .reset = eq3_reset,
    .rests = fx_rests_at_once,
    .process = eq3_process,
};
