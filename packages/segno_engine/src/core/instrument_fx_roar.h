/*
 * instrument_fx_roar.h — what Roar (instrument_fx_roar.c, SEG-109) is made of:
 * a filter, and the twelve curves that bend a stage's sound
 * (instrument_fx_roar_shapers.c).
 */
#ifndef SEGNO_INSTRUMENT_FX_ROAR_H
#define SEGNO_INSTRUMENT_FX_ROAR_H

#include "instrument_fx_dsp.h"

#define ROAR_ROOT2 1.4142135f

/* ---- a second-order filter ---- */

typedef struct roar_svf {
  float k, r, d;
} roar_svf;

typedef struct roar_pass {
  float low, band, high;
} roar_pass;

/* At `hz`; `r` is how damped it is. */
static inline roar_svf roar_svf_at(float hz, float r, float rate) {
  const float k = fx_tan_half(6.2831855f * hz / rate);
  return (roar_svf){k, r, k / (1.0f + k * (k + r))};
}

static inline roar_pass roar_svf_run(const roar_svf* f, float* s, float x) {
  const float e = x - s[1];
  const float a = f->d * (e - (f->k + f->r) * s[0]), b = f->d * (s[0] + f->k * e);
  roar_pass p = {.low = s[1] + b, .band = s[0] + a};
  p.high = x - f->r * p.band - p.low;
  s[0] += 2.0f * a;
  s[1] += 2.0f * b;
  return p;
}

/* How far a one-pole goes in a frame, that takes `frames` to arrive. */
static inline float roar_ease(float frames) { return -le_expm1f(-1.0f / fmaxf(frames, 1.0e-6f)); }

/* ---- the curves ---- */

enum {
  ROAR_SINE,
  ROAR_CLIP,
  ROAR_BITS,
  ROAR_DIODE,
  ROAR_TUBE,
  ROAR_HALF_WAVE,
  ROAR_FULL_WAVE,
  ROAR_POLYNOMIAL,
  ROAR_FRACTAL,
  ROAR_FOLD,
  ROAR_NOISE,
  ROAR_SHARDS,
  ROAR_SHAPERS
};

#define ROAR_SHARD_COUNT 256

/* What a tube stage is at a rate, and where it rests. */
typedef struct roar_tube {
  float a, b, c, d; /* its capacitors against a frame */
  float k11, k12, k22;
  float rest[4];
} roar_tube;

/* Filters that split a frame in two and join them again. */
typedef struct roar_halves {
  float up[7], down[7], last;
} roar_halves;

typedef struct roar_shaper {
  /* as it is set */
  int32_t kind;
  int32_t times; /* the curve runs this often a frame: 1, 2 or 4 */
  float rate;
  float amount, drive, gain, bias;
  float curve[4];
  roar_tube tube;
  roar_svf hiss_pass;
  float hiss_ease, hiss_low, dc, bias_up, bias_down;
  int32_t still_max, shard_frames;
  /* where it is */
  int32_t still; /* frames without sound; many, until the first */
  int32_t fresh;
  float lean; /* how much of the bias there is */
  float dc_in[2], dc_out[2];
  float circuit[2][4]; /* a diode's or a tube's */
  float hiss[2][4];
  roar_halves halves[2][2];
  uint32_t seed;
  int32_t shard_at, shard_next;
  float shards[ROAR_SHARD_COUNT][2];
} roar_shaper;

/* Off the audio thread. `seed` is not 0. */
void roar_shaper_init(roar_shaper* s, float rate, uint32_t seed);
void roar_shaper_set_kind(roar_shaper* s, int32_t kind, int32_t times);
/* `amount` 0..1, `bias` -1..1, `trim` a gain. */
void roar_shaper_set(roar_shaper* s, float amount, float bias, float trim);
void roar_shaper_reset(roar_shaper* s);
/* A frame, in place. */
void roar_shaper_run(roar_shaper* s, float x[2]);

/* The frames it is late by. */
static inline int32_t roar_shaper_latency(int32_t times) {
  return times == 4 ? 7 : times == 2 ? 5 : 0;
}

/* From -1 up to 1. */
static inline float roar_random(uint32_t* seed) {
  *seed ^= *seed << 13;
  *seed ^= *seed >> 17;
  *seed ^= *seed << 5;
  return (float)(*seed >> 9) * 0x1p-22f - 1.0f;
}

static inline float roar_tanh(float x) {
  const float e = fx_exp2(-2.88539f * fabsf(x));
  return copysignf((1.0f - e) / (1.0f + e), x);
}

#endif /* SEGNO_INSTRUMENT_FX_ROAR_H */
