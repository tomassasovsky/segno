/*
 * instrument_fx_channel_eq.c — Channel EQ after an instrument (SEG-109,
 * LE_INST_FX_CHANNEL_EQ in instrument_fx.h): a gentle low cut, a low shelf
 * whose corner falls as it is turned up, a bell that narrows as it is turned
 * up, and a high shelf with a low-pass that closes as it is turned down.
 */
#include "instrument_fx_dsp.h"

/* The shelves' damping. */
#define CEQ_SHELF_K 1.6492962f

/* A trapezoidal state-variable filter and what it mixes of its outputs. */
typedef struct ceq_filter {
  float g, h, gk, k;
  float low, band, high;
} ceq_filter;

typedef struct ceq_state {
  float s1, s2;
} ceq_state;

enum { CEQ_LOW_SHELF = 0, CEQ_MID, CEQ_HIGH_SHELF, CEQ_LOW_PASS, CEQ_FILTERS };

typedef struct channel_eq {
  fx_glide v;
  float fs;
  int cut;             /* the low cut is on */
  float cut_b, cut_a;  /* its two coefficients */
  float gain;
  ceq_filter filter[CEQ_FILTERS];
  float cut_z[2];
  ceq_state state[2][CEQ_FILTERS];
} channel_eq;

static size_t ceq_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(channel_eq);
}

static float ceq_default(int32_t p) {
  switch (p) {
    case LE_IFX_CEQ_LOW_CUT:
      return 0.0f;
    case LE_IFX_CEQ_MID_FREQ:
      return 1500.0f;
    default:
      return 1.0f;
  }
}

static float ceq_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_CEQ_LOW:
    case LE_IFX_CEQ_HIGH:
      return fx_clamp(v, 0.18f, 5.6f);
    case LE_IFX_CEQ_MID:
    case LE_IFX_CEQ_GAIN:
      return fx_clamp(v, 0.25f, 4.0f);
    case LE_IFX_CEQ_MID_FREQ:
      return fx_clamp(v, 120.0f, 7500.0f);
    default:
      return fx_switch(v);
  }
}

static int ceq_jumps(int32_t p) { return p == LE_IFX_CEQ_ON || p == LE_IFX_CEQ_LOW_CUT; }

static float ceq_g(const channel_eq* q, float hz) { return fx_tan_half(6.2831855f * hz / q->fs); }

static ceq_filter ceq_section(float g, float k, float low, float band, float high) {
  return (ceq_filter){g, g / (1.0f + g * (g + k)), g + k, k, low, band, high};
}

static void ceq_coefficients(channel_eq* q) {
  const float* v = q->v.now;
  q->cut = v[LE_IFX_CEQ_LOW_CUT] >= 0.5f;
  const float cut = ceq_g(q, 80.0f);
  q->cut_b = 1.0f / (1.0f + cut);
  q->cut_a = (cut - 1.0f) / (cut + 1.0f);
  q->gain = fx_log_param(v[LE_IFX_CEQ_GAIN], 0.25f, 4.0f);

  const float low = fx_log_param(v[LE_IFX_CEQ_LOW], 0.18f, 5.6f);
  const float low_root = sqrtf(low);
  const float up = low < 0.18f ? 0.0f : (low - 0.18f) / 5.42f;
  q->filter[CEQ_LOW_SHELF] =
      ceq_section(ceq_g(q, 201.0f * (1.0f - up) + 101.0f * up) / sqrtf(low_root), CEQ_SHELF_K, low,
                  CEQ_SHELF_K * low_root, 1.0f);

  const float mid = fx_log_param(v[LE_IFX_CEQ_MID], 0.25f, 4.0f);
  const float mid_k = 2.0f / sqrtf(mid);
  q->filter[CEQ_MID] = ceq_section(ceq_g(q, fx_log_param(v[LE_IFX_CEQ_MID_FREQ], 120.0f, 7500.0f)),
                                   mid_k, 1.0f, mid_k * mid, 1.0f);

  const float high = fx_log_param(v[LE_IFX_CEQ_HIGH], 0.18f, 5.6f);
  const float high_root = sqrtf(high);
  q->filter[CEQ_HIGH_SHELF] = ceq_section(ceq_g(q, 2900.0f) * sqrtf(high_root), CEQ_SHELF_K, 1.0f,
                                          CEQ_SHELF_K * high_root, high);
  const float open = high < 0.18f ? 0.0f : ((high < 1.0f ? high : 1.0f) - 0.18f) / 0.82f;
  q->filter[CEQ_LOW_PASS] =
      ceq_section(ceq_g(q, 8730.0f * (1.0f - open) + 22000.0f * open), 1.4925373f, 1.0f, 0.0f, 0.0f);
}

static void ceq_init(void* d, int32_t sample_rate, const float* v) {
  channel_eq* q = (channel_eq*)d;
  q->fs = (float)sample_rate;
  fx_glide_init(&q->v, sample_rate, v, LE_IFX_CEQ_PARAMS);
  ceq_coefficients(q);
}

static void ceq_set_values(void* d, const float* v) {
  channel_eq* q = (channel_eq*)d;
  fx_glide_to(&q->v, v, ceq_jumps);
  ceq_coefficients(q);
}

static int ceq_reset(void* d) {
  channel_eq* q = (channel_eq*)d;
  memset(q->cut_z, 0, sizeof(q->cut_z));
  memset(q->state, 0, sizeof(q->state));
  return 1;
}

static void ceq_filter_run(const ceq_filter* f, ceq_state* z, float* x, int32_t n) {
  float s1 = z->s1, s2 = z->s2;
  for (int32_t i = 0; i < n; ++i) {
    const float e = x[i] - s2;
    const float i1 = f->h * (e - f->gk * s1);
    const float i2 = f->h * (s1 + f->g * e);
    const float band = s1 + i1;
    const float low = s2 + i2;
    s1 += 2.0f * i1;
    s2 += 2.0f * i2;
    x[i] = f->low * low + f->band * band + f->high * (x[i] - f->k * band - low);
  }
  z->s1 = s1;
  z->s2 = s2;
}

static void ceq_channel(channel_eq* q, int c, float* x, int32_t n) {
  if (q->cut) {
    float z = q->cut_z[c];
    for (int32_t i = 0; i < n; ++i) {
      const float in = q->cut_b * x[i];
      const float y = z + in;
      z = -in - q->cut_a * y;
      x[i] = y;
    }
    q->cut_z[c] = z;
  }
  for (int f = 0; f < CEQ_FILTERS; ++f) ceq_filter_run(&q->filter[f], &q->state[c][f], x, n);
  for (int32_t i = 0; i < n; ++i) x[i] *= q->gain;
}

static void ceq_process(void* d, float* left, float* right, int32_t frames) {
  channel_eq* q = (channel_eq*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    int32_t n = fx_glide_run(&q->v, frames - at, &moved);
    if (moved) ceq_coefficients(q);
    ceq_channel(q, 0, left + at, n);
    ceq_channel(q, 1, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_channel_eq = {
    .id = LE_INST_FX_CHANNEL_EQ,
    .params = LE_IFX_CEQ_PARAMS,
    .size = ceq_size,
    .def = ceq_default,
    .clamp = ceq_clamp,
    .init = ceq_init,
    .set_values = ceq_set_values,
    .reset = ceq_reset,
    .rests = fx_rests_at_once,
    .process = ceq_process,
};
