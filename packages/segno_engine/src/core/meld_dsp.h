/*
 * meld_dsp.h — the arithmetic Meld's parts share (SEG-109): Live's
 * polynomial sine and power of two, and the linear ramp every smoothed
 * value follows. Each is written to round exactly as Live 12.2.7 does, so
 * the order of the operations and the fused multiply-adds (fmaf) are part
 * of the definition; the files that include this one are compiled without
 * floating-point contraction.
 */
#ifndef SEGNO_MELD_DSP_H
#define SEGNO_MELD_DSP_H

#include <math.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

/* sin(2 pi p) for p in [0, 1): the phase folded to a triangle in [-1, 1]
 * and an odd polynomial of degree 7 in it, the sine Basic Shapes and
 * LFO 2 use */
static inline float mm_sin(float p) {
  const float t = (1.0f - fabsf(2.0f - fabsf(fmaf(p, 4.0f, -3.0f)))) * 1.57079637f;
  const float t2 = t * t;
  float c = fmaf(t2, -0.000182845673f, 0.00830482505f);
  c = fmaf(t2, c, -0.166649491f);
  c = fmaf(t2, c, 0.999998331f);
  return t * c;
}

/* The fraction 2^f for f in [0, 1) as Live's quartic gives it. */
static inline float mm_exp2_poly(float f) {
  float c = fmaf(f, 0.0134879034f, 0.0521745011f);
  c = fmaf(f, c, 0.241287485f);
  c = fmaf(f, c, 0.693050086f);
  return fmaf(f, c, 1.0f);
}

/* 2^(e - 127) for a whole e in [0, 255], built in the exponent bits. */
static inline float mm_pow2_bits(int32_t e) {
  const uint32_t u = (uint32_t)e << 23;
  float f;
  memcpy(&f, &u, sizeof(f));
  return f;
}

/* 2^x with x + 127 clamped to [0, 255]: the quartic of its fraction times
 * the power of two of its whole part, as the note frequency and the
 * envelope curves use it */
static inline float mm_exp2(float x) {
  float z = x + 127.0f;
  z = z < 0.0f ? 0.0f : fminf(z, 255.0f);
  const int32_t e = (int32_t)z;
  const float f = z - (float)(int32_t)z;
  return mm_exp2_poly(f) * mm_pow2_bits(e);
}

/* log2(x) for x > 0: the exponent plus a rational function of the
 * mantissa less one, for the Meld filters' powers and curves (the comb's
 * feedback, the vowel's frequency scale) */
static inline float mm_log2(float x) {
  uint32_t u;
  memcpy(&u, &x, sizeof(u));
  const int32_t e = ((int32_t)u >> 23) - 127;
  const uint32_t mu = (u & 0x7fffffu) | 0x3f800000u;
  float m;
  memcpy(&m, &mu, sizeof(m));
  m = m - 1.0f;
  const float num = m * fmaf(m, fmaf(m, -0.0384236239f, 0.388326496f), 2.11962175f);
  return num / (m + 1.46952462f) + (float)e;
}

/* x^p as 2^(p log2 x), 0 at x = 0. */
static inline float mm_pow(float x, float p) {
  return x == 0.0f ? 0.0f : mm_exp2(p * mm_log2(x));
}

/* A gain of `db` decibels, 2^(db / 20 * log2 10), for the EQ trims and
 * the vowel's band gains */
static inline float mm_db_gain(float db) { return mm_exp2((db * 0.0500000007f) * 3.32192802f); }

/* 2^x - 1 for x in [-127, 128], the whole part rounded to nearest (half
 * away from zero) and a cubic in the remaining fraction in [-0.5, 0.5],
 * for the 5 ms glide coefficient and the comb's feedback */
static inline float mm_exp2m1_near(float x) {
  x = x < -127.0f ? -127.0f : fminf(x, 128.0f);
  const int32_t i = (int32_t)(x + copysignf(0.5f, x));
  const float f = x - (float)i;
  const float b = mm_pow2_bits(127 + i);
  float c = fmaf(f, 0.00960058719f, 0.0559529476f);
  c = fmaf(f, c, 0.240240544f);
  c = fmaf(f, c, 0.693118572f);
  return fmaf(f * c, b, b - 1.0f);
}

/* 2 tan(w / 2) for w = 2 pi f / rate, w clamped at 3.13373876, by a
 * rational approximation of the tangent, for every Meld filter's
 * cutoff */
static inline float mm_tan_warp(float w) {
  const float x = fminf(w, 3.13373876f) * 0.5f;
  const float x2 = x * x;
  const float t = x * fmaf(x2, -0.0965246111f, 0.999999464f) /
                  fmaf(x2, fmaf(x2, 0.0099818781f, -0.429867268f), 1.0f);
  return t + t;
}

/* A value that moves linearly to its target over a fixed number of
 * samples: setting a new target takes len - 1 steps, each sample sets the
 * value to target - steps_left * step. Every smoothed parameter of Meld's
 * oscillators, envelopes and mixer moves this way. */
typedef struct mm_ramp {
  float cur, target, step;
  int32_t left;
} mm_ramp;

static inline void mm_ramp_to(mm_ramp* r, float target, int32_t len) {
  /* a setter called again with the target it is ramping to leaves the
   * ramp alone: Live's Meld runs a setter only when its value changes */
  if (target == r->target && r->left != 0) return;
  r->target = target;
  if (len < 2 || target == r->cur) {
    r->cur = target;
    r->left = 0;
  } else {
    r->left = len - 1;
    r->step = (target - r->cur) / (float)(len - 1);
  }
}

/* The setter itself: a new target always restarts the ramp from where
 * it is, toward the same target too. */
static inline void mm_ramp_set(mm_ramp* r, float target, int32_t len) {
  r->target = target;
  if (len < 2 || target == r->cur) {
    r->cur = target;
    r->left = 0;
  } else {
    r->left = len - 1;
    r->step = (target - r->cur) / (float)(len - 1);
  }
}

static inline void mm_ramp_snap(mm_ramp* r) {
  r->cur = r->target;
  r->left = 0;
}

static inline void mm_ramp_jump(mm_ramp* r, float v) {
  r->cur = r->target = v;
  r->left = 0;
}

static inline void mm_ramp_tick(mm_ramp* r) {
  if (r->left != 0) {
    r->left--;
    r->cur = fmaf(-(float)r->left, r->step, r->target);
  }
}

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_MELD_DSP_H */
