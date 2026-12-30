/*
 * collision_math.h — the arithmetic the Collision device (collision_voice.c)
 * shares with Corpus, its resonator after an instrument
 * (instrument_fx_corpus.c): the knobs' curves, the LFOs' waves and the
 * filters (SEG-109). Whoever includes it compiles with -ffp-contract=off.
 */
#ifndef SEGNO_COLLISION_MATH_H
#define SEGNO_COLLISION_MATH_H

#include <math.h>
#include <stdint.h>

#include "le_math.h"

#define CL_K127 0x1.020408p-7f /* 1/127 rounded to float */
#define CL_LN2 0.6931471805599453
#define CL_INV_LN2 1.4426950408889634
#define CL_PI_D 3.141592653589793
#define CL_TINY 0x1.e39202p-74f /* 1e-22, an offset against denormals */
/* The resonators' output scale, step 64 of 0.25..4, rounded to six figures as
 * Live plays it. */
#define CL_AMP 0x1.02cf96p+0f /* 1.01098 */

/* 2^x: the fraction's e^(f ln 2) by a cubic, scaled by the integer
 * part. */
static inline float cl_exp2(float x) {
  float ip;
  float f = modff(x, &ip);
  if (f < 0.0f) {
    ip += -1.0f;
    f += 1.0f;
  }
  const float y = (float)((double)f * CL_LN2);
  const float e = fmaf(y * y, fmaf(y, 0x1.99bb28p-3f, 0.5f), y + 1.0f);
  return ldexpf(e, (int)ip);
}

/* The knob curves on a 0..127 step m: whole steps (the mallet's and the
 * resonators' parameters) or fractional ones (the others). */
static inline float cl_lin_i(float lo, float hi, int32_t m) {
  const float u = m == 64 ? 0.5f : (float)m * CL_K127;
  return fmaf(hi - lo, u, lo);
}
static inline float cl_lin_f(float lo, float hi, float m) {
  const float u = m >= 0x1.ffffccp+5f && m < 0x1.00001ap+6f ? 0.5f : m * CL_K127;
  return fmaf(hi - lo, u, lo);
}
static inline float cl_exp_i(float lo, float hi, int32_t m) {
  const float r = hi / lo, l = le_logf(r);
  const float u = (le_expf((float)m * (CL_K127 * l)) - 1.0f) / (r - 1.0f);
  return fmaf(hi - lo, u, lo);
}
static inline float cl_exp_f(float lo, float hi, float m) {
  const float r = hi / lo, l = le_logf(r);
  const float u = (le_expf((m * CL_K127) * l) - 1.0f) / (r - 1.0f);
  return fmaf(hi - lo, u, lo);
}
static inline float cl_sq_f(float lo, float hi, float m) {
  const float a = m * CL_K127;
  const float u = (int32_t)m == 64 ? 0.25f : a * a;
  return fmaf(hi - lo, u, lo);
}
static inline float cl_cube_i(float lo, float hi, int32_t m) {
  const float a = (float)m * CL_K127;
  const float u = m == 64 ? 0.125f : (a * a) * a;
  return fmaf(hi - lo, u, lo);
}
static inline float cl_int_i(float lo, float hi, int32_t m) {
  const int32_t span = (int32_t)(hi - lo);
  if (m > span) m = span;
  const float u = m == 64 ? 0.5f : (float)m * CL_K127;
  return lo + (float)(int32_t)((double)(u * 127.0f) + 0.4);
}

/* A 0..1 knob's step; a bipolar knob's (0 at 64); a position's. */
static inline float cl_m01(float v) {
  v = v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v;
  return v <= 0.5f ? v * 128.0f : fmaf(v, 126.0f, 1.0f);
}
static inline float cl_mbi(float v) {
  v = v < -1.0f ? -1.0f : v > 1.0f ? 1.0f : v;
  return v < 0.0f ? fmaf(v, 63.5f, 63.5f) : fmaf(v, 63.0f, 64.0f);
}
static inline float cl_mpos(float v) { return fmaf(v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v, 31.5f, 64.0f); }

/* A 1-D type's shape k at point j of n + 2: sin(j (k + 1) pi / (n | 1)). */
static inline float cl_shape_1d(int32_t n, int32_t k, int32_t j) {
  return le_sinf((float)((double)(j * (k + 1)) * CL_PI_D * (1.0 / (double)(n | 1))));
}

/* The synced lengths in whole notes, in the order of Live's menu: its note
 * values from the longest down. */
static inline float cl_lfo_length(int32_t s) {
  static const float kLen[22] = {8.0f,         6.0f,         4.0f,        3.0f,         2.0f,          1.5f,
                                 1.0f,         0.75f,        0.5f,        0.375f,       1.0f / 3.0f,   0.3125f,
                                 0.25f,        0.1875f,      1.0f / 6.0f, 0.125f,       1.0f / 12.0f,  0.0625f,
                                 1.0f / 24.0f, 0.03125f,     1.0f / 48.0f, 0.015625f};
  return kLen[s < 0 ? 0 : s > 21 ? 21 : s];
}

/* The waveforms at phase x: a quintic sine, then square, triangle, ramps,
 * sample and hold and random ramp. */
static inline float cl_lfo_shape(int32_t wave, float x, float rnd, float prev) {
  switch (wave) {
    case 0: {
      const float a = x * 0x1.860868p+2f, f = x * x;
      const float b = f * 0x1.e78a82p+6f;
      const float c = fmaf(f, -0x1.860868p+5f, -0x1.55475cp+6f);
      return fmaf(fmaf(c, x, b), f, fmaf(a, x, a));
    }
    case 1: return 0.5f > x ? -1.0f : 1.0f;
    case 2: return 0.5f > x ? (x + x) / 0.5f + -1.0f : ((0.5f - x) + (0.5f - x)) / 0.5f + 1.0f;
    case 3: return (x + x) + -1.0f;
    case 4: return 1.0f - (x + x);
    case 5: return rnd;
    default: return fmaf(rnd - prev, x, prev);
  }
}

/* One biquad's coefficients b0 b1 b2 a0 a1 a2 at w radians a sample. */
static inline void cl_biquad(float* q, int32_t type, float w, float qq) {
  double wd = (double)w;
  if (wd > 2.8274333133294083) wd = 2.8274333477020264;
  w = (float)fmax(wd, 0.0018849556816844624);
  float q2 = qq * (1.0f + 1.0f);
  if (qq > 100.0f) q2 = 200.0f;
  float s, c;
  le_sincosf(w, &s, &c);
  const float alpha = s / q2;
  if (type == 0) {
    q[0] = q[2] = (1.0f - c) * 0.5f;
    q[1] = 1.0f - c;
  } else if (type == 1) {
    q[0] = q[2] = fmaf(c, 0.5f, 0.5f);
    q[1] = -1.0f - c;
  } else {
    q[0] = s * 0.5f;
    q[1] = 0.0f;
    q[2] = s * -0.5f;
  }
  q[3] = alpha + 1.0f;
  q[4] = c * -2.0f;
  q[5] = 1.0f - alpha;
}

/* `st`: the last two in, then the last two out; `in` is `x` with its offset. */
static inline float cl_biquad_tick(const float* q, float* st, float x, float in) {
  float t = q[0] * in;
  float s = q[4] * st[2];
  s = fmaf(q[5], st[3], s);
  t = fmaf(q[1], st[0], t);
  t = fmaf(q[2], st[1], t);
  const float y = (t - s) / q[3];
  st[1] = st[0];
  st[0] = x;
  st[3] = st[2];
  st[2] = y;
  return y;
}

#endif /* SEGNO_COLLISION_MATH_H */
