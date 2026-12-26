/*
 * instrument_fx_erosion.c — Erosion after an instrument (SEG-109,
 * LE_INST_FX_EROSION in instrument_fx.h): a delay of 5 ms whose length a sine
 * moves, or a band of noise, one for both sides or one for each. The sound
 * plays 5 ms late.
 */
#include "instrument_fx_dsp.h"

enum { ERO_NOISE = 0, ERO_WIDE, ERO_SINE };

#define ERO_BASE_MS 5.0f
#define ERO_LINE_MS 20.0f /* the widest move is 2 ms of a full-scale noise */

typedef struct erosion {
  fx_glide v;
  float rate;
  float base, depth; /* frames */
  float step, phase; /* the sine's, in 512ths of a turn */
  fx_biquad band;
  float state[2][4];
  uint32_t seed;
  int32_t size, at; /* of each line, and the newest frame */
  float* line[2];
} erosion;

static int32_t ero_frames(int32_t rate) { return (int32_t)((float)rate * 0.001f * ERO_LINE_MS) + 2; }

static size_t ero_size(int32_t rate) {
  return sizeof(erosion) + 2 * (size_t)ero_frames(rate) * sizeof(float);
}

static float ero_default(int32_t p) {
  switch (p) {
    case LE_IFX_ERO_FREQUENCY:
      return 5450.0f;
    case LE_IFX_ERO_AMOUNT:
      return 0.0f;
    case LE_IFX_ERO_WIDTH:
      return 0.3f;
    default:
      return 1.0f;
  }
}

static float ero_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_ERO_MODE:
      return fx_choice(v, 2.0f);
    case LE_IFX_ERO_FREQUENCY:
      return fx_clamp(v, 300.0f, 18000.0f);
    case LE_IFX_ERO_AMOUNT:
      return fx_clamp(v, 0.0f, 200.0f);
    case LE_IFX_ERO_WIDTH:
      return fx_clamp(v, 0.1f, 2.5f);
    default:
      return fx_switch(v);
  }
}

static int ero_jumps(int32_t p) { return p == LE_IFX_ERO_ON || p == LE_IFX_ERO_MODE; }

static void ero_coefficients(erosion* d) {
  const float* v = d->v.now;
  const float hz = v[LE_IFX_ERO_FREQUENCY], ms = d->rate * 0.001f;
  d->base = ms * ERO_BASE_MS;
  d->depth = ms * v[LE_IFX_ERO_AMOUNT] * 0.0008f;
  /* the lower the noise, the further it moves */
  if (v[LE_IFX_ERO_MODE] != ERO_SINE) {
    d->depth = ms * (200.0f / sqrtf(hz)) * v[LE_IFX_ERO_AMOUNT] * 0.0008f;
  }
  d->step = hz * (512.0f / d->rate);
  d->band = fx_band_design(hz, v[LE_IFX_ERO_WIDTH], d->rate);
}

static int ero_reset(void* p) {
  erosion* d = (erosion*)p;
  memset(d->state, 0, sizeof(d->state));
  memset(d->line[0], 0, 2 * (size_t)d->size * sizeof(float));
  return 1;
}

static void ero_init(void* p, int32_t sample_rate, const float* v) {
  erosion* d = (erosion*)p;
  d->rate = (float)sample_rate;
  d->seed = 12345u;
  d->size = ero_frames(sample_rate);
  d->line[0] = (float*)(d + 1);
  d->line[1] = d->line[0] + d->size;
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_ERO_PARAMS);
  ero_coefficients(d);
}

static void ero_set_values(void* p, const float* v) {
  erosion* d = (erosion*)p;
  fx_glide_to(&d->v, v, ero_jumps);
  ero_coefficients(d);
}

static float ero_sine(erosion* d) {
  const float p = d->phase + d->step;
  const int32_t i = (int32_t)p;
  d->phase = p - (float)i + (float)(i & 511);
  return fx_sine(d->phase);
}

/* The band of noise that moves side `k`, from white between -1 and 1. */
static float ero_noise(erosion* d, int k) {
  d->seed = d->seed * 0x19660du + 0x3c6ef35fu;
  const float white = (float)(d->seed & 0x7FFFFFu) * 2.3841858e-7f - 1.0f;
  return fx_biquad_fused(&d->band, d->state[k], white);
}

static float ero_read(const erosion* d, const float* line, float back) {
  back = fx_clamp(back, 0.0f, (float)(d->size - 2));
  const int32_t i = (int32_t)back;
  const int32_t at = d->at >= i ? d->at - i : d->at - i + d->size;
  const float now = line[at];
  return now + (line[at > 0 ? at - 1 : d->size - 1] - now) * (back - (float)i);
}

static void ero_run(erosion* d, float* left, float* right, int32_t n) {
  const int mode = (int)d->v.now[LE_IFX_ERO_MODE];
  for (int32_t i = 0; i < n; ++i) {
    float l, r;
    if (mode == ERO_SINE) {
      l = r = d->base + d->depth * ero_sine(d);
    } else {
      l = r = fmaxf(d->base + d->depth * ero_noise(d, 0), 1.0f);
      if (mode == ERO_WIDE) r = fmaxf(d->base + d->depth * ero_noise(d, 1), 1.0f);
    }
    d->at = d->at + 1 < d->size ? d->at + 1 : 0;
    d->line[0][d->at] = left[i];
    d->line[1][d->at] = right[i];
    left[i] = ero_read(d, d->line[0], l);
    right[i] = ero_read(d, d->line[1], r);
  }
}

static void ero_process(void* p, float* left, float* right, int32_t frames) {
  erosion* d = (erosion*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) ero_coefficients(d);
    ero_run(d, left + at, right + at, n);
    at += n;
  }
}

static int32_t ero_latency(int32_t sample_rate, const float* v) {
  (void)v;
  return (int32_t)((float)sample_rate * 0.001f * ERO_BASE_MS);
}

const le_inst_fx le_ifx_erosion = {
    .id = LE_INST_FX_EROSION,
    .params = LE_IFX_ERO_PARAMS,
    .size = ero_size,
    .def = ero_default,
    .clamp = ero_clamp,
    .init = ero_init,
    .set_values = ero_set_values,
    .reset = ero_reset,
    .process = ero_process,
    .latency = ero_latency,
};
