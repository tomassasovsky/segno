/*
 * drift_voice.c — the Drift device (SEG-109). See drift_voice.h, and the
 * behavior it implements in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Drift: behavior"). The sections below follow that
 * description in signal order. Every float operation is written in the
 * order and precision the description gives (fmaf where a step is one
 * fused multiply-add, separate operations otherwise), so contraction is
 * switched off for this file. A block's four lanes run together, one per
 * vector lane.
 */
#include "drift_voice.h"

#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <string.h>

#include "engine_fx_simd.h"
#include "le_math.h"
#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

enum { MODE_POLY = 0, MODE_MONO = 1, MODE_STEREO = 2, MODE_UNISON = 3 };

/* The DSP's waveform kinds (the stored type order is the UI's). */
enum {
  WAVE_SAW = 0,
  WAVE_SHARK = 1,
  WAVE_TRIANGLE = 2,
  WAVE_RECTANGLE = 3,
  WAVE_PULSE = 4,
  WAVE_SINE = 5,
  WAVE_SATURATED = 6,
};

/* The LFO's and the cycling envelope's rate modes, in the stored order. */
enum { RATE_FREQ = 0, RATE_TIME = 1, RATE_RATIO = 2, RATE_SYNC = 3 };

/* ---- numbers ---- */

static inline float f32(uint32_t b) {
  float f;
  memcpy(&f, &b, sizeof f);
  return f;
}

static inline uint32_t bits(float f) {
  uint32_t b;
  memcpy(&b, &f, sizeof b);
  return b;
}

static inline float clampf(float x, float lo, float hi) {
  return fminf(fmaxf(x, lo), hi);
}

static inline float copysign_f(float m, float s) {
  return f32((bits(m) & 0x7fffffffu) | (bits(s) & 0x80000000u));
}

static inline le_f4 clamp4(le_f4 x, float lo, float hi) {
  return le_f4_min(le_f4_max(x, le_f4_set1(lo)), le_f4_set1(hi));
}

/* a b + c at a constant b and c, rounded once. */
static inline le_f4 fma4(le_f4 a, float b, float c) {
  return le_f4_fma(a, le_f4_set1(b), le_f4_set1(c));
}

/* a b + c at a constant c. */
static inline le_f4 horner4(le_f4 a, le_f4 b, float c) { return le_f4_fma(a, b, le_f4_set1(c)); }

/* 2^s: the bias 127 added, clamped to 0..255, split into an integer and a
 * fraction, a fourth-order polynomial for the fraction. 2^0 is exactly 1. */
static inline le_f4 exp2_biased4(le_f4 x) {
  x = clamp4(x, 0.0f, 255.0f);
  const le_s4 i = le_s4_of(x);
  const le_f4 f = x - le_f4_from(i);
  le_f4 p = fma4(f, f32(0x3c5cfc5e), f32(0x3d55b4ee));
  p = horner4(f, p, f32(0x3e771411));
  p = horner4(f, p, f32(0x3f316bbb));
  p = horner4(f, p, 1.0f);
  return p * (le_f4)((le_u4)i << 23);
}

static inline le_f4 exp2a4(le_f4 s) { return exp2_biased4(s + le_f4_set1(127.0f)); }

static float exp2a(float s) { return exp2a4(le_f4_set1(s))[0]; }

/* log2 x for x > 0: the exponent plus a rational form of the mantissa. */
static inline le_f4 log2a4(le_f4 x) {
  const le_u4 b = (le_u4)x;
  const le_f4 m = (le_f4)((b & 0x007fffffu) | 0x3f800000u) + -1.0f;
  const le_f4 e = le_f4_from(((le_s4)b >> 23) - 127);
  le_f4 n = fma4(m, f32(0xbd1d6217), f32(0x3ec6d2bb));
  n = horner4(m, n, f32(0x4007a7e2));
  n = m * n;
  return n / (m + f32(0x3fbc1962)) + e;
}

static float log2a(float x) { return log2a4(le_f4_set1(x))[0]; }

/* 1 - 2^x: a one-pole coefficient. The power rounds to the nearest
 * integer, a cubic covers the rest. */
static inline float one_minus_exp2(float x) {
  x = x < -127.0f ? -127.0f : fminf(x, 128.0f);
  const float r = x + copysign_f(0.5f, x);
  const int32_t i = (int32_t)r;
  const float f = x - (float)(int32_t)r;
  const float p = f32(0x3f800000u + ((uint32_t)i << 23));
  float q = fmaf(f, f32(0x3c1d4bc8), f32(0x3d652eeb));
  q = fmaf(f, q, f32(0x3e76019e));
  q = fmaf(f, q, f32(0x3f317038));
  const float t = f * q;
  return fmaf(-t, p, -(p + -1.0f));
}

/* The coefficient of a one-pole that falls to -60 dB of its distance in
 * `seconds` at `rate`. */
static inline float time_coefficient(float rate, float seconds) {
  const float x = (f32(0xc0dd0c5d) / (rate * seconds)) * f32(0x3fb8aa3b);
  return one_minus_exp2(x);
}

/* An odd seventh-order sine of x in [-pi/2, pi/2]. */
static inline le_f4 sin7x4(le_f4 x) {
  const le_f4 x2 = x * x;
  le_f4 p = fma4(x2, f32(0xb93fba43), f32(0x3c0810f6));
  p = horner4(p, x2, f32(0xbe2aa62a));
  p = horner4(p, x2, f32(0x3f7fffe4));
  return x * p;
}

static float sin7(float x) { return sin7x4(le_f4_set1(x))[0]; }

/* floor(x) through a truncation. */
static inline le_f4 floor_tr(le_f4 x) {
  const le_f4 t = le_f4_pick((le_u4)(le_f4_abs(x) < 8388608.0f), le_f4_from(le_s4_of(x)), x);
  return le_f4_pick((le_u4)(t > x), t - 1.0f, t);
}

/* x - floor(x). */
static inline le_f4 frac_tr(le_f4 x) { return x - floor_tr(x); }

static inline le_f4 wrap01(le_f4 t) { return le_f4_pick((le_u4)(t < 0.0f), t + 1.0f, t); }

/* The two-word xorshift every random source in Drift steps: shifts 10,
 * 13 and 10; the step's output is the new second word. */
static inline le_u4 xorshift2(le_u4* x, le_u4* y) {
  const le_u4 t = *x ^ (*x << 10);
  *x = *y;
  *y = *y ^ (*y >> 10) ^ t ^ (t >> 13);
  return *y;
}

/* Uniform in [-1, 1): the top 23 bits as the mantissa of a float in
 * [2, 4), minus 3. */
static inline le_f4 uniform(le_u4 r) { return (le_f4)((r >> 9) | 0x40000000u) + -3.0f; }

/* A Gaussian from two uniform draws (radius first, then angle). */
static inline le_f4 gaussian(le_f4 u_radius, le_f4 u_angle) {
  const le_f4 w = 1.0f - u_radius;
  const le_f4 rad = le_f4_sqrt((1.0f - log2a4(w)) * f32(0x3fb17218));
  return clamp4(sin7x4(u_angle * f32(0x3fc90fdb)) * rad, -10.0f, 10.0f);
}

/* Seeds a generator pair (Live seeds them from the system's entropy, so
 * their values differ in every instance; Segno seeds from a fixed seed of
 * its own, the same in every block). */
static void seed_pair(uint32_t* x, uint32_t* y, uint32_t salt, int32_t lane) {
  uint32_t h = 0x9e3779b9u ^ (salt * 0x85ebca6bu) ^ ((uint32_t)lane * 0xc2b2ae35u);
  h ^= h >> 16;
  h *= 0x7feb352du;
  h ^= h >> 15;
  *x = h;
  h *= 0x846ca68bu;
  h ^= h >> 16;
  *y = h;
  if (*x == 0u && *y == 0u) *x = 0xffffffffu;
}

/* ---- a block's lanes together ---- */

/* le_drift_ramp, le_drift_ms2_state and le_drift_lane, field for field, one
 * vector lane per lane of a block: what the samples run on. */
typedef struct ramp4 {
  le_f4 value, target, step, count;
} ramp4;

typedef struct ms2_state4 {
  le_f4 c_in, c1, c2, c_out;
  le_f4 vin, b1, w;
} ms2_state4;

typedef struct lanes4 {
  le_f4 env[2], env_gate[2], env_stage[2], env_count[2], env_step[2];
  le_f4 cyc_ph, cyc_inc;
  le_f4 lfo_ph, lfo_inc;
  le_u4 lfo_x, lfo_y;
  le_f4 lfo_prev, lfo_b, lfo_d;
  le_f4 ph[2], inc[2], off[2];
  le_f4 f1[2];
  le_u4 f1_x, f1_y;
  ms2_state4 ms2[2];
  le_f4 lp_fc, lp_res;
  le_f4 hp[2];
  le_u4 nz_x, nz_y;
  le_f4 note_target, note_glide, hz_target, hz_glide, note_inc;
  le_f4 drift1, drift2, drift_cut, detune, note_bend, tracking;
  le_f4 ratio1, ratio2, bend, cut;
  le_f4 note_gain;
  le_f4 key;
  le_f4 gate;
  ramp4 vel, pressure, slide;
  le_u4 pending, pending_note;
  le_f4 pending_vel;
  le_f4 lfo_rate_mod, cyc_rate_mod;
} lanes4;

#define LANE_WORDS ((int32_t)(sizeof(le_drift_lane) / sizeof(uint32_t)))

_Static_assert(LE_DRIFT_LANES == 4 && sizeof(lanes4) == sizeof(le_drift_block),
               "lanes4 mirrors le_drift_lane");
_Static_assert(offsetof(lanes4, pending) == 4 * offsetof(le_drift_lane, pending),
               "lanes4 mirrors le_drift_lane");

static void lanes_load(lanes4* q, const le_drift_block* blk) {
  uint32_t in[4][sizeof(le_drift_lane) / 4], out[sizeof(le_drift_lane) / 4][4];
  memcpy(in, blk, sizeof in);
  for (int32_t w = 0; w < LANE_WORDS; ++w) {
    for (int32_t k = 0; k < 4; ++k) out[w][k] = in[k][w];
  }
  memcpy(q, out, sizeof out);
}

static void lanes_store(le_drift_block* blk, const lanes4* q) {
  uint32_t in[sizeof(le_drift_lane) / 4][4], out[4][sizeof(le_drift_lane) / 4];
  memcpy(in, q, sizeof in);
  for (int32_t w = 0; w < LANE_WORDS; ++w) {
    for (int32_t k = 0; k < 4; ++k) out[k][w] = in[w][k];
  }
  memcpy(blk, out, sizeof out);
}

/* ---- parameters ---- */

typedef struct drift_param_def {
  float def, lo, hi;
  int32_t step; /* 1: integer (enum, count, switch) */
} drift_param_def;

static const drift_param_def kParams[LE_DRIFT_PARAMS] = {
    [LE_DRIFT_OSC1_TYPE] = {4.0f, 0.0f, 6.0f, 1},
    [LE_DRIFT_OSC1_SHAPE] = {0.0f, 0.0f, 1.0f, 0},
    [LE_DRIFT_OSC1_SHAPE_MOD] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_OSC1_SHAPE_MOD_SOURCE] = {0.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_OSC1_TRANSPOSE] = {0.0f, -2.0f, 3.0f, 1},
    [LE_DRIFT_OSC2_TYPE] = {3.0f, 0.0f, 4.0f, 1},
    [LE_DRIFT_OSC2_DETUNE] = {0.0f, -7.0f, 7.0f, 0},
    [LE_DRIFT_OSC2_TRANSPOSE] = {0.0f, -3.0f, 2.0f, 1},
    [LE_DRIFT_OSC1_GAIN] = {0.5f, 0.0f, 1.995268f, 0},
    [LE_DRIFT_OSC1_ON] = {1.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_OSC2_GAIN] = {0.5f, 0.0f, 1.995268f, 0},
    [LE_DRIFT_OSC2_ON] = {1.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_NOISE_GAIN] = {0.0f, 0.0f, 1.995268f, 0},
    [LE_DRIFT_NOISE_ON] = {0.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_FILTER_TYPE] = {0.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_FILTER_FREQ] = {20000.0f, 20.0f, 20000.0f, 0},
    [LE_DRIFT_FILTER_RES] = {0.0f, 0.0f, 1.01f, 0},
    [LE_DRIFT_FILTER_TRACKING] = {0.0f, 0.0f, 1.0f, 0},
    [LE_DRIFT_FILTER_HP_FREQ] = {10.0f, 10.0f, 20480.0f, 0},
    [LE_DRIFT_FILTER_MOD_SOURCE1] = {0.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_FILTER_MOD_AMOUNT1] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_FILTER_MOD_SOURCE2] = {2.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_FILTER_MOD_AMOUNT2] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_FILTER_OSC1_THROUGH] = {1.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_FILTER_OSC2_THROUGH] = {1.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_FILTER_NOISE_THROUGH] = {1.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_ENV1_ATTACK] = {0.001f, 0.0f, 60.0f, 0},
    [LE_DRIFT_ENV1_DECAY] = {0.6f, 0.005f, 60.0f, 0},
    [LE_DRIFT_ENV1_SUSTAIN] = {0.7f, 0.0f, 1.0f, 0},
    [LE_DRIFT_ENV1_RELEASE] = {0.6f, 0.01f, 60.0f, 0},
    [LE_DRIFT_ENV2_ATTACK] = {0.001f, 0.0f, 60.0f, 0},
    [LE_DRIFT_ENV2_DECAY] = {0.6f, 0.005f, 60.0f, 0},
    [LE_DRIFT_ENV2_SUSTAIN] = {0.7f, 0.0f, 1.0f, 0},
    [LE_DRIFT_ENV2_RELEASE] = {0.6f, 0.01f, 60.0f, 0},
    [LE_DRIFT_ENV2_CYCLING] = {0.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_CYC_MODE] = {0.0f, 0.0f, 3.0f, 1},
    [LE_DRIFT_CYC_RATE] = {5.0f, 0.17f, 1700.0f, 0},
    [LE_DRIFT_CYC_RATIO] = {1.0f, 0.25f, 16.0f, 0},
    [LE_DRIFT_CYC_TIME] = {1.0f, 0.1f, 60.0f, 0},
    [LE_DRIFT_CYC_SYNCED_RATE] = {15.0f, 0.0f, 21.0f, 1},
    [LE_DRIFT_CYC_MIDPOINT] = {0.5f, 0.0f, 1.0f, 0},
    [LE_DRIFT_CYC_HOLD] = {0.0f, 0.0f, 1.0f, 0},
    [LE_DRIFT_LFO_MODE] = {0.0f, 0.0f, 3.0f, 1},
    [LE_DRIFT_LFO_SHAPE] = {0.0f, 0.0f, 8.0f, 1},
    [LE_DRIFT_LFO_RATE] = {0.2f, 0.17f, 1700.0f, 0},
    [LE_DRIFT_LFO_RATIO] = {1.0f, 0.25f, 16.0f, 0},
    [LE_DRIFT_LFO_TIME] = {1.0f, 0.1f, 60.0f, 0},
    [LE_DRIFT_LFO_SYNCED_RATE] = {15.0f, 0.0f, 21.0f, 1},
    [LE_DRIFT_LFO_AMOUNT] = {1.0f, 0.0f, 1.0f, 0},
    [LE_DRIFT_LFO_MOD_SOURCE] = {0.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_LFO_MOD_AMOUNT] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_LFO_RETRIGGER] = {0.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_PITCH_MOD_SOURCE1] = {1.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_PITCH_MOD_AMOUNT1] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_PITCH_MOD_SOURCE2] = {2.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_PITCH_MOD_AMOUNT2] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_MATRIX_SOURCE1] = {0.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_MATRIX_TARGET1] = {0.0f, 0.0f, 11.0f, 1},
    [LE_DRIFT_MATRIX_AMOUNT1] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_MATRIX_SOURCE2] = {0.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_MATRIX_TARGET2] = {0.0f, 0.0f, 11.0f, 1},
    [LE_DRIFT_MATRIX_AMOUNT2] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_MATRIX_SOURCE3] = {0.0f, 0.0f, 7.0f, 1},
    [LE_DRIFT_MATRIX_TARGET3] = {0.0f, 0.0f, 11.0f, 1},
    [LE_DRIFT_MATRIX_AMOUNT3] = {0.0f, -1.0f, 1.0f, 0},
    [LE_DRIFT_VOICE_MODE] = {0.0f, 0.0f, 3.0f, 1},
    [LE_DRIFT_VOICE_COUNT] = {4.0f, 0.0f, 4.0f, 1},
    [LE_DRIFT_MONO_DEPTH] = {0.3f, 0.0f, 1.0f, 0},
    [LE_DRIFT_STEREO_DEPTH] = {0.7f, 0.0f, 1.0f, 0},
    [LE_DRIFT_UNISON_DEPTH] = {0.5f, 0.0f, 1.0f, 0},
    [LE_DRIFT_DRIFT_DEPTH] = {0.0725f, 0.0f, 1.0f, 0},
    [LE_DRIFT_GLIDE] = {0.0f, 0.0f, 2.0f, 0},
    [LE_DRIFT_LEGATO] = {0.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_PITCH_BEND_RANGE] = {2.0f, 0.0f, 12.0f, 1},
    [LE_DRIFT_VOL_VEL] = {0.1f, 0.0f, 1.0f, 0},
    [LE_DRIFT_VOLUME] = {0.5f, 0.0f, 1.0f, 0},
    [LE_DRIFT_TRANSPOSE] = {0.0f, -48.0f, 48.0f, 1},
    [LE_DRIFT_RESET_OSC_PHASE] = {0.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_HIQUALITY] = {1.0f, 0.0f, 1.0f, 1},
    [LE_DRIFT_SERIAL_NUMBER] = {0.0f, 0.0f, 8388607.0f, 1},
};

float le_drift_default(int32_t param) {
  if (param < 0 || param >= LE_DRIFT_PARAMS) return 0.0f;
  return kParams[param].def;
}

float le_drift_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_DRIFT_PARAMS) return 0.0f;
  const drift_param_def* p = &kParams[param];
  if (value != value) return p->def;
  if (value < p->lo) value = p->lo;
  if (value > p->hi) value = p->hi;
  return p->step ? floorf(value + 0.5f) : value;
}

static int32_t vi(const le_drift* d, int32_t p) { return (int32_t)d->values[p]; }
static float vf(const le_drift* d, int32_t p) { return d->values[p]; }

/* Parameter maps. A preset stores a parameter in its display unit. Live
 * turns that into a position 0..1 on the parameter's curve, in float,
 * through the parameter's converter (linear, power, bipolar, two-segment or
 * exponential; the device receives that position as is), and the device
 * maps the position back, in float. Both halves run here in that order.
 * The math calls (le_log2f, le_powf, le_math.h) return what macOS's libm
 * returns, as in Live. */

/* A position clamped to 0..1, as the converters clamp it (a NaN cannot
 * arrive: le_drift_clamp keeps every value in range). */
static inline float position(float t) {
  return t < 0.0f ? 0.0f : fminf(t, 1.0f);
}

/* A linear range lo..hi. */
static float map_linear(float x, float lo, float hi) {
  const float b = hi - lo;
  const float v = position((x - lo) / b);
  return fmaf(v, b, lo);
}

/* lo + b v^k. */
static float map_power(float x, float lo, float b, float k) {
  const float v = position(le_powf((x - lo) / b, 1.0f / k));
  return fmaf(le_powf(v, k), b, lo);
}

/* A range lo..lo+range with a power curve on each side of its center. */
static float map_bipolar(float x, float lo, float range, float k) {
  const float h = range * 0.5f;
  const float c = lo + h;
  const float s = 2.0f / range;
  const float ik = 1.0f / k;
  float v = c > x ? fmaf(le_powf((c - x) * s, ik), -0.5f, 0.5f) : le_powf((x - c) * s, ik) * 0.5f + 0.5f;
  v = position(v);
  if (v >= 0.5f) {
    float y = v + -0.5f;
    y = y + y;
    return fmaf(le_powf(y, k), h, c);
  }
  const float y = fmaf(v, -2.0f, 1.0f);
  return c - le_powf(y, k) * h;
}

/* Two power segments lo..mid and mid..hi, joined at position vk (the
 * mixer gains and the rates). */
static float map_knee(float x, float lo, float mid, float hi, float vk, float kl, float kh) {
  float v;
  if (mid > x) {
    const float t = le_powf((x - lo) / (mid - lo), 1.0f / kl);
    v = fmaf(1.0f - t, 0.0f, vk * t);
  } else {
    const float t = le_powf((x - mid) / (hi - mid), 1.0f / kh);
    v = fmaf(1.0f - t, vk, t);
  }
  v = position(v);
  if (vk > v) {
    float t = v / vk;
    t = fmaf(1.0f - t, 0.0f, t);
    return fmaf(le_powf(t, kl), mid - lo, lo);
  }
  float t = (v - vk) / (1.0f - vk);
  t = fmaf(1.0f - t, 0.0f, t);
  return fmaf(le_powf(t, kh), hi - mid, mid);
}

/* An exponential range (the filter frequencies). */
static float map_exp(float x, float lo, float hi) {
  const float a = le_log2f(lo);
  const float b = le_log2f(hi) - a;
  const float v = position((le_log2f(x) - a) / b);
  return exp2a(fmaf(v, b, a));
}

/* The mixer gains: 0 to +6 dB, -42 dB at a tenth of the travel: map_knee
 * with a linear lower segment and a square-law upper one (kl 1, kh 2), its
 * powers written as a compiler reduces powf with those constant exponents
 * (t^1 = t, t^(1/2) = sqrt t, t^2 = t t), the values the gains were matched
 * with. */
static float map_gain(float x) {
  const float lo = 0.0f, mid = f32(0x3c02246e), hi = f32(0x3fff64f1), vk = f32(0x3dcccccd);
  float v;
  if (mid > x) {
    const float t = (x - lo) / (mid - lo);
    v = fmaf(1.0f - t, 0.0f, vk * t);
  } else {
    const float t = sqrtf((x - mid) / (hi - mid));
    v = fmaf(1.0f - t, vk, t);
  }
  v = position(v);
  if (vk > v) {
    float t = v / vk;
    t = fmaf(1.0f - t, 0.0f, t);
    return fmaf(t, mid - lo, lo);
  }
  float t = (v - vk) / (1.0f - vk);
  t = fmaf(1.0f - t, 0.0f, t);
  return fmaf(t * t, hi - mid, mid);
}

/* The LFO's and the cycling envelope's rates: 0.17 to 1700 Hz, 20 Hz at
 * the middle. */
static float map_rate(float x) {
  return map_knee(x, f32(0x3e2e147b), 20.0f, 1700.0f, 0.5f, 3.0f, 3.5f);
}

/* ---- tables Segno builds from their rules ---- */

/* Drift Depth's per-key tuning targets, C1..B5, in hertz, applied at the
 * note start: data with no rule behind it, kept as data, which reproduces
 * Live's per-key tuning. */
static const uint32_t kKeyHz[60] = {
    0x4202cccd, 0x420a6666, 0x42126666, 0x421b3333, 0x42246666, 0x422ecccd,
    0x4239999a, 0x4245999a, 0x4250cccd, 0x425ccccd, 0x42693333, 0x4276cccd,
    0x4282999a, 0x428a6666, 0x4292999a, 0x429b999a, 0x42a4cccd, 0x42af3333,
    0x42b9cccd, 0x42c4999a, 0x42cfcccd, 0x42dbcccd, 0x42e8cccd, 0x42f6cccd,
    0x4302b333, 0x430a999a, 0x4312cccd, 0x431b999a, 0x43250000, 0x432f199a,
    0x4339b333, 0x43443333, 0x434fb333, 0x435bcccd, 0x4369199a, 0x4378cccd,
    0x4382d99a, 0x438a999a, 0x4392c000, 0x439ba666, 0x43a4e666, 0x43aee666,
    0x43b9599a, 0x43c3f333, 0x43cf8000, 0x43dc0000, 0x43e9199a, 0x43f70000,
    0x4402d333, 0x440ab333, 0x4412eccd, 0x441b9333, 0x4424d99a, 0x442e999a,
    0x4439199a, 0x44441333, 0x444fc000, 0x445c2666, 0x4468c666, 0x44770000,
};

/* The ISO 226:2003 40-phon equal-loudness contour at the standard's 29
 * frequencies (20 Hz .. 12.5 kHz), rounded to hundredths. */
static float g_loudness[29];

static float equal_tempered(int32_t note) {
  return exp2a(((float)note + -69.0f) / 12.0f) * 440.0f;
}

static void build_loudness(void) {
  static const double af[29] = {0.532, 0.506, 0.480, 0.455, 0.432, 0.409,
                                0.387, 0.367, 0.349, 0.330, 0.315, 0.301,
                                0.288, 0.276, 0.267, 0.259, 0.253, 0.250,
                                0.246, 0.244, 0.243, 0.243, 0.243, 0.242,
                                0.242, 0.245, 0.254, 0.271, 0.301};
  static const double lu[29] = {-31.6, -27.2, -23.0, -19.1, -15.9, -13.0,
                                -10.3, -8.1,  -6.2,  -4.5,  -3.1,  -2.0,
                                -1.1,  -0.4,  0.0,   0.3,   0.5,   0.0,
                                -2.7,  -4.1,  -1.0,  1.7,   2.5,   1.2,
                                -2.1,  -7.1,  -11.2, -10.7, -3.1};
  static const double tf[29] = {78.5, 68.7, 59.5, 51.1, 44.0, 37.5,
                                31.5, 26.5, 22.1, 17.9, 14.4, 11.4,
                                8.6,  6.2,  4.4,  3.0,  2.2,  2.4,
                                3.5,  1.7,  -1.3, -4.2, -6.0, -5.4,
                                -1.5, 6.0,  12.6, 13.9, 12.3};
  const double ln = 40.0;
  for (int i = 0; i < 29; ++i) {
    const double a = 4.47e-3 * (le_exp10(0.025 * ln) - 1.15) +
                     le_pow(0.4 * le_exp10((tf[i] + lu[i]) / 10.0 - 9.0), af[i]);
    const double lp = 10.0 / af[i] * le_log10(a) - lu[i] + 94.0;
    g_loudness[i] = (float)(round(lp * 100.0) / 100.0);
  }
}

/* Built once per process: engines initialize their devices on any thread,
 * and pthread_once orders the table's stores before every reader. */
static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

static void build_tables(void) { (void)pthread_once(&g_tables_once, build_loudness); }

/* ---- the mt19937 Drift Depth's per-voice offsets come from ---- */

typedef struct mt19937 {
  uint32_t x[624];
  int32_t i;
} mt19937;

static void mt_seed(mt19937* m, uint32_t seed) {
  m->x[0] = seed;
  for (int32_t i = 1; i < 624; ++i) {
    m->x[i] = 1812433253u * (m->x[i - 1] ^ (m->x[i - 1] >> 30)) + (uint32_t)i;
  }
  m->i = 624;
}

static uint32_t mt_next(mt19937* m) {
  if (m->i >= 624) {
    for (int32_t k = 0; k < 624; ++k) {
      const uint32_t y = (m->x[k] & 0x80000000u) | (m->x[(k + 1) % 624] & 0x7fffffffu);
      m->x[k] = m->x[(k + 397) % 624] ^ (y >> 1) ^ ((y & 1u) ? 0x9908b0dfu : 0u);
    }
    m->i = 0;
  }
  uint32_t y = m->x[m->i++];
  y ^= y >> 11;
  y ^= (y << 7) & 0x9d2c5680u;
  y ^= (y << 15) & 0xefc60000u;
  y ^= y >> 18;
  return y;
}

/* A draw in [-1, 1): two outputs make a double in [0, 1) (low word
 * first), rounded to float. */
static float mt_bipolar(mt19937* m) {
  const double lo = (double)mt_next(m);
  const double hi = (double)mt_next(m);
  const double u = fma(4294967296.0, hi, lo) * 0x1p-64;
  const float x = (float)u;
  return (x + -0.5f) + (x + -0.5f);
}

/* ---- per-voice products ---- */

static void lane_products(le_drift* d, le_drift_lane* l) {
  l->ratio1 = l->detune * l->drift1;
  l->ratio2 = l->detune * l->drift2;
  l->bend = d->global_bend * l->note_bend;
  l->cut = l->drift_cut * l->tracking;
}

static void all_products(le_drift* d) {
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) lane_products(d, &d->blocks[b].lane[k]);
  }
}

/* Drift Depth's offsets per voice, from the preset's SerialNumber: three
 * draws per lane, block by block (osc 1 up to +-0.0192 octave, osc 2 a
 * further +-0.0012, the cutoff +-0.0192), scaled by the depth. The
 * generator restarts from the serial each time, so the offsets depend on
 * the serial and the depth alone. */
static void regenerate_drift(le_drift* d) {
  mt19937 m;
  mt_seed(&m, (uint32_t)vi(d, LE_DRIFT_SERIAL_NUMBER));
  const float depth = d->c.drift_depth;
  const float k1 = depth * f32(0x3c9d4952);
  const float k2 = depth * f32(0x3a9d4952);
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    float r1[4], r2[4], r3[4];
    for (int32_t k = 0; k < 4; ++k) r1[k] = mt_bipolar(&m);
    for (int32_t k = 0; k < 4; ++k) r2[k] = mt_bipolar(&m);
    for (int32_t k = 0; k < 4; ++k) r3[k] = mt_bipolar(&m);
    for (int32_t k = 0; k < 4; ++k) {
      le_drift_lane* l = &d->blocks[b].lane[k];
      const float a = exp2a(r1[k] * k1);
      l->drift1 = a;
      l->drift2 = a * exp2a(r2[k] * k2);
      l->drift_cut = exp2a(r3[k] * k1);
    }
  }
  all_products(d);
}

/* ---- rates ---- */

/* The Sync divisions 0..21, slowest first, as fractions of a whole note
 * (the division names: 8 bars .. 1/64). */
static const int32_t kSyncDivision[22][2] = {
    {8, 1}, {6, 1}, {4, 1},  {3, 1},  {2, 1},  {3, 2},  {1, 1},  {3, 4},
    {1, 2}, {3, 8}, {1, 3},  {5, 16}, {1, 4},  {3, 16}, {1, 6},  {1, 8},
    {1, 12}, {1, 16}, {1, 24}, {1, 32}, {1, 48}, {1, 64}};

static float sync_hz(float bpm, int32_t index) {
  index = index < 0 ? 0 : index > 21 ? 21 : index;
  const float len = (float)kSyncDivision[index][0] / (float)kSyncDivision[index][1];
  return bpm / (len * 240.0f);
}

/* A rate object's per-sample step in modes Freq, Time and Sync; in Ratio
 * mode it keeps the step it had. */
static float rate_step(int32_t mode, float hz, float time, float sync,
                       float rate, float last) {
  switch (mode) {
    case RATE_FREQ: return hz / rate;
    case RATE_TIME: return (1.0f / time) / rate;
    case RATE_SYNC: return sync / rate;
    default: return last;
  }
}

/* ---- envelope coefficients ---- */

/* A decay or release coefficient: the one-pole falls to -60 dB in
 * `seconds`, in double. */
static float stage_coefficient(float seconds, float rate) {
  double x = (-6.907758919497675 / ((double)seconds * (double)rate)) * 1.4426950408889634;
  x = x < 1024.0 ? x : 1024.0;
  if (x < -1023.0) x = -1023.0;
  const double r = x + copysign(0.5, x);
  const int64_t i = (int64_t)r;
  const double f = x - (double)i;
  uint64_t eb = 0x3ff0000000000000ull + ((uint64_t)i << 52);
  double e;
  memcpy(&e, &eb, sizeof e);
  double p = fma(f, 0.009600587420051543, 0.05595294678159268);
  p = fma(f, p, 0.2402405402642726);
  p = fma(f, p, 0.6931185444911494);
  const double q = f * p;
  const double res = fma(q, e, e + -1.0);
  return -(float)res;
}

static void set_envelope(le_drift* d, int32_t e) {
  le_drift_config* c = &d->c;
  const float n = fmaxf(d->rate * c->att_s[e], 1.0f);
  c->att_n[e] = n;
  c->att_f[e] = 1.0f / n;
  c->dec_k[e] = stage_coefficient(c->dec_s[e], d->rate);
  c->rel_k[e] = stage_coefficient(c->rel_s[e], d->rate);
}

/* ---- the voice modes' gains ---- */

static float db_gain(float db) { return exp2a((db * f32(0x3d4ccccd)) * f32(0x40549a78)); }

static void set_mono_depth(le_drift* d, float t) {
  const float g = db_gain(-1.0f);
  d->mono_gain[0] = g;
  d->mono_gain[1] = clampf(t * 3.0f, 0.0f, 1.0f) * g;
  d->mono_gain[2] = clampf((t + f32(0xbeaaaaab)) * 3.0f, 0.0f, 1.0f) * g;
  d->mono_gain[3] = g * clampf((t + f32(0xbf2aaaab)) * 3.0f, 0.0f, 1.0f);
}

static void set_unison_depth(le_drift* d, float s) {
  static const float kPan[4] = {-1.0f, -0.5f, 0.5f, 1.0f};
  /* the lanes' full detune, about +42, +21, -21 and -42 cents */
  static const uint32_t kDetune[4] = {0x3f83249b, 0x3f818fda, 0x3f7ce9f0, 0x3f79dd5b};
  const float g = db_gain(-6.5f);
  for (int32_t k = 0; k < 4; ++k) {
    const float p = kPan[k];
    const float pl = sin7((1.0f - p) * f32(0x3f490fdb)) * g;
    const float pr = sin7((p + 1.0f) * f32(0x3f490fdb)) * g;
    d->unison_gain[k][0] = fmaf(g, 1.0f - s, pl * s);
    d->unison_gain[k][1] = fmaf(g, 1.0f - s, pr * s);
    d->unison_detune[k] = (1.0f - s) + f32(kDetune[k]) * s;
  }
}

static void apply_detune(le_drift* d) {
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
      le_drift_lane* l = &d->blocks[b].lane[k];
      l->detune = d->mode == MODE_UNISON ? d->unison_detune[k] : 1.0f;
      lane_products(d, l);
    }
  }
}

/* ---- filters: shared ---- */

/* tan(w / 2) for the filter I prewarp and the high-pass. */
static inline le_f4 tan_half(le_f4 w) {
  const le_f4 x = w * 0.5f;
  const le_f4 x2 = x * x;
  const le_f4 num = x * fma4(x2, f32(0xbdc5aeb2), f32(0x3f7ffff7));
  const le_f4 den = horner4(fma4(x2, f32(0x3c238b08), f32(0xbedc1790)), x2, 1.0f);
  return num / den;
}

/* tan(a) for filter II, a clamped to +-1.54. */
static inline le_f4 tan_ms2(le_f4 a) {
  const le_f4 a2 = a * a;
  const le_f4 num = a * (f32(0x3f80245f) - a2 * f32(0x3d99a49c));
  const le_f4 den = 1.0f - a2 * f32(0x3ecf68e0);
  return num / den;
}

/* ---- filter I: a two-capacitor zero-delay low-pass ---- */

#define F1_RATIO 3.3f
#define F1_N f32(0x3f0ce1da) /* the cubic's scale: kN^3 = 1/6 */
#define F1_POST 1.5f

typedef struct f1_coef {
  float tap, noise;
  le_f4 g1, g2, k, b, c, rumble1, rumble2;
} f1_coef;

static inline void f1_coefficients(f1_coef* o, float drive, le_f4 cutoff, le_f4 res,
                                   float noise_scale, float rate) {
  const le_f4 f = cutoff / rate;
  const le_f4 w = le_f4_min(f * f32(0x40c90fdb), le_f4_set1(f32(0x4048a8e9)));
  const le_f4 g = tan_half(w);
  const float sq = sqrtf(F1_RATIO);
  const le_f4 g1 = (1.0f / sq) * g;
  const le_f4 g2 = sq * g;
  o->g1 = clamp4(g1 / (g1 + 1.0f), f32(0x3727c5ac), f32(0x3f7f7cee));
  o->g2 = clamp4(g2 / (g2 + 1.0f), f32(0x3727c5ac), f32(0x3f7f7cee));
  /* above resonance 1 and 0.075 of the rate the resonance is held back */
  const le_f4 ff = 1.5f * le_f4_max(f - f32(0x3d99999a), le_f4_set1(0.0f));
  const le_f4 rr = le_f4_max(res - 1.0f, le_f4_set1(0.0f)) * 2.0f;
  const le_f4 r = res * (1.0f / ((ff * rr) + 1.0f));
  o->k = le_f4_max(r, le_f4_set1(f32(0x3a83126f))) * ((1.0f / F1_RATIO) + 1.0f);
  o->b = 1.0f - o->k * (o->g2 * (1.0f - o->g1));
  const float n3 = F1_N * (F1_N * F1_N);
  o->c = 1.0f / (n3 * ((1.0f - o->b) + (1.0f - o->b)));
  o->tap = drive * (1.0f / F1_POST);
  o->noise = fmaxf(noise_scale * f32(0x3951b717), f32(0x3727c5ac));
  const le_f4 cr = cutoff + 10.0f;
  o->rumble1 = ((o->noise * 30000.0f) * cutoff) / (cr * cr);
  o->rumble2 = o->rumble1 * f32(0x3dcccccd);
}

/* v - 2 (kN v)^3: about v - v^3 / 3. */
static inline le_f4 f1_shape(le_f4 v) {
  const le_f4 t = F1_N * v;
  const le_f4 c = t * (t * t);
  return v - (c + c);
}

static inline le_f4 f1_process(lanes4* l, const f1_coef* o, le_f4 x) {
  le_f4 u[6];
  for (int32_t i = 0; i < 6; ++i) u[i] = uniform(xorshift2(&l->f1_x, &l->f1_y));
  const le_f4 n0 = gaussian(u[0], u[1]);
  const le_f4 n1 = gaussian(u[2], u[3]);
  const le_f4 n2 = gaussian(u[4], u[5]);
  const le_f4 x0 = (x * o->tap) + n0 * o->rumble1;
  const le_f4 x1 = (x * 0.0f) + n1 * o->rumble2;
  const le_f4 x2 = (x * 0.0f) + n2 * o->noise;
  const le_f4 s1 = l->f1[0], s2 = l->f1[1];
  /* the zero-delay loop: a depressed cubic y^3 + Q y + P = 0, solved in
   * closed form with an approximate cube root and one Newton step */
  const le_f4 q = o->b * o->c;
  const le_f4 p = o->c * -((s2 + x2) + o->g2 * ((x1 + (s1 - s2)) + o->g1 * (x0 - s1)));
  const le_f4 h = p * 0.5f;
  const le_f4 q3 = q * f32(0x3eaaaaab);
  const le_f4 disc = (h * h) + q3 * (q3 * q3);
  const le_f4 sd = le_f4_sqrt(disc);
  const le_f4 a = ((sd + sd) - p) * 4.0f;
  const le_f4 v = clamp4(log2a4(a) * f32(0x3eaaaaab) + 127.0f, 0.0f, 255.0f);
  const le_f4 c0 = exp2_biased4(v);
  const le_f4 c1 = ((c0 + c0) + a / (c0 * c0)) * f32(0x3eaaaaab);
  const le_f4 y = clamp4((c1 + (q * 4.0f) / (c1 * -3.0f)) * 0.5f, -1.0f, 1.0f);
  const le_f4 fb = o->k * f1_shape(y);
  const le_f4 m1 = s1 + o->g1 * ((x0 - fb) - s1);
  l->f1[0] = s1 + ((m1 - s1) + (m1 - s1));
  const le_f4 m2 = s2 + o->g2 * ((fb + (x1 + m1)) - s2);
  l->f1[1] = s2 + ((m2 - s2) + (m2 - s2));
  return F1_POST * f1_shape(clamp4(x2 + m2, -1.0f, 1.0f));
}

/* ---- filter II: two sections of an MS-20 style Sallen-Key low-pass ---- */

/* The circuit, per section: 2.2 nF integrators, 10 uF / 10 kOhm couplings
 * at both ends, a 300 K thermal voltage for the first integrator's
 * transconductance, a 5.1 V supply. */
#define MS2_GI f32(0x402c4231)   /* into a section, in circuit volts */
#define MS2_FEEDBACK f32(0x3f69dbcb)
#define MS2_VS f32(0x40a33333)

/* The circuit's two curves, each a cubic spline: data with no rule behind
 * it, kept as data, which reproduces Live's filter. A curve is
 * offset + x p(x) on its domain, p one cubic per segment
 * (c0 + f c1 + f^2 (c2 + f c3) at the fraction f into it), and continues
 * past either end as a straight line from the end value. */
typedef struct ms2_curve {
  const uint32_t* rows; /* four coefficients per segment */
  /* the domain, the end slopes, the offset, the last segment, segments
   * per volt (float bits) */
  uint32_t lo, hi, slope_lo, slope_hi, offset, last, scale;
} ms2_curve;

/* The diode in the feedback: 32 segments on -3..3. */
static const uint32_t kDiodeRows[128] = {
    0x3f8c3008, 0x3cf40af7, 0x3adb208a, 0x38ddbadd,
    0x3f903a73, 0x3d09041c, 0x3b0259ca, 0x390bef14,
    0x3f94c820, 0x3d1af323, 0x3b1c969e, 0x39332697,
    0x3f99f39e, 0x3d309f6a, 0x3b3e2dda, 0x3967feec,
    0x3f9fdef0, 0x3d4b1d22, 0x3b69ada6, 0x39981ebf,
    0x3fa6b632, 0x3d6be390, 0x3b915c97, 0x39c86aaa,
    0x3faeb332, 0x3d8a769b, 0x3bb6f097, 0x3a051094,
    0x3fb8222e, 0x3da47311, 0x3be8d6ce, 0x3a271d44,
    0x3fc36719, 0x3dc5789a, 0x3c13c0e4, 0x3a4a650b,
    0x3fd0ff72, 0x3def2732, 0x3c39b3d6, 0x39940d9f,
    0x3fe16e8d, 0x3e0fa828, 0x3c47951d, 0xbaae6c04,
    0x3ff4c721, 0x3e248444, 0x3c062c9c, 0xbc4e51dc,
    0x400463b0, 0x3e0e9a7e, 0xbcf2647d, 0xbba20564,
    0x400b178c, 0x3d85a1ba, 0xbd35f444, 0x3c4517b5,
    0x400d31e0, 0x3c4cb2cf, 0xbc0889f1, 0x3b0e450a,
    0x400d999a, 0x3b194ad0, 0xbaeeb150, 0x39ea8694,
    0x400da96b, 0x3822fde4, 0xb9fb3185, 0xb9d55f49,
    0x400d9b8a, 0xbb0c4425, 0xbaded3d8, 0xbad608df,
    0x400d41dd, 0xbc2b0953, 0xbbd83b9d, 0xbc2bd7b7,
    0x400b7ede, 0xbd61b306, 0xbd1be93d, 0x3ab9f0e0,
    0x40059fab, 0xbe0205bb, 0xbd0a7aa8, 0x3c517de5,
    0x3ff84dc6, 0xbe1ffb74, 0x3b951e1e, 0x3b12ab5a,
    0x3fe52ccb, 0xbe0fc98a, 0x3c388f92, 0xb8aeb651,
    0x3fd4a1fe, 0xbdf1f237, 0x3c34774d, 0xba30bd83,
    0x3fc6d5b2, 0xbdc8f8d5, 0x3c1353c4, 0xba20c734,
    0x3fbb58b3, 0xbda7e890, 0x3bea5cd4, 0xba02b56b,
    0x3fb1b430, 0xbd8dad36, 0x3bb958cc, 0xb9c8255d,
    0x3fa98633, 0xbd71b518, 0x3b93d1cb, 0xb999014e,
    0x3fa282cc, 0xbd5056ad, 0x3b6e4319, 0xb96aa317,
    0x3f9c6fe3, 0xbd354e33, 0x3b424484, 0xb935d073,
    0x3f9720e5, 0xbd1f2714, 0x3b202d6f, 0xb90e62a4,
    0x3f927350, 0xbd0ccc8e, 0x3b057af0, 0xb8e20a68,
};
/* The unity buffers: 24 segments on -6.8..9; the section uses only its
 * value at 0 (the buffers'
 * offset) and at +-20.4 V (their clip). */
static const uint32_t kBufferRows[96] = {
    0x3f1a0eb9, 0x3d6ea35c, 0x3bb00a27, 0x3a64cc42,
    0x3f2a9236, 0x3d92afbc, 0x3c02eb60, 0x39c7a457,
    0x3f3f0cd0, 0x3db5c181, 0x3c15a2c8, 0x3b813ee6,
    0x3f591e09, 0x3df365ff, 0x3cabc091, 0xbd03917f,
    0x3f74afb5, 0x3d83ec08, 0xbd9a6a1b, 0x3cebcb44,
    0x3f793e4d, 0xb7fb9f16, 0x3c3372c5, 0xbbabc755,
    0x3f7ab292, 0x3bc97974, 0xbb9c7076, 0x3ae7f47f,
    0x3f7b809f, 0x3afa3fa0, 0x3a0c374c, 0xb9bae76d,
    0x3f7c096f, 0x3afa495a, 0xba0c23d7, 0x391a5345,
    0x3f7c6d30, 0x3aa804be, 0xb8c32b17, 0xb75df9e2,
    0x3f7cba3b, 0x3a8a6b7f, 0xb90b3466, 0x37afe97f,
    0x3f7cf81e, 0x3a5fbab0, 0xb89279ac, 0xb6556fc2,
    0x3f7d2b43, 0x3a389bf6, 0xb8a67c26, 0x381017ae,
    0x3f7d5677, 0x3a2a015d, 0x37c69d7a, 0xb8ddd5d8,
    0x3f7d7b96, 0x39c67606, 0xb999f68b, 0x39d63c15,
    0x3f7d9bed, 0x3a854f4c, 0x3a745eda, 0xbac67d42,
    0x3f7db86e, 0xbad9c99f, 0xbb6ca42c, 0x3bb97300,
    0x3f7dd1cb, 0x3c04a136, 0x3c5b0375, 0xbcacfa63,
    0x3f7de88a, 0xbce99b19, 0xbd4cb6b7, 0x3c477f6d,
    0x3f6cee44, 0xbdbc4db4, 0xbc5c5c95, 0x3c1edb47,
    0x3f546e88, 0xbdb7d29f, 0x3c801aa0, 0xbb6ec0b6,
    0x3f408648, 0xbd8e2760, 0x3b9a496e, 0x398b69b8,
    0x3f30075d, 0xbd7277ea, 0x3bb46d40, 0xba16e6c6,
    0x3f2222ff, 0xbd4c6f6c, 0x3b77ad6c, 0xb94cc05d,
};

static const ms2_curve kDiode = {kDiodeRows, 0xc0400000, 0x40400000, 0x3f1e5a96, 0x3f1f2802,
                                 0x00000000, 0x41f80000, 0x40aaaaab};
static const ms2_curve kBuffer = {kBufferRows, 0xc0d9999a, 0x41100000, 0xb22f1bbe, 0x3785323f,
                                  0xbf64f67b, 0x41b80000, 0x3fc26e2d};

/* The curve's value at x, and p(x) (the secant of a curve through 0). */
static inline le_f4 ms2_curve_at(const ms2_curve* c, le_f4 x, le_f4* secant) {
  const float lo = f32(c->lo), hi = f32(c->hi);
  const le_f4 zero = le_f4_set1(0.0f);
  const le_f4 xc = clamp4(x, lo, hi);
  const le_f4 t = (xc - lo) * f32(c->scale);
  const le_s4 i = le_s4_of(le_f4_min(t, le_f4_set1(f32(c->last))));
  const le_f4 f = t - le_f4_from(i);
  le_f4 r[4];
  for (int32_t k = 0; k < 4; ++k) r[k] = (le_f4)le_u4_load(c->rows + 4 * i[k]);
  le_f4_transpose(r);
  const le_f4 p = (r[0] + f * r[1]) + (f * f) * (r[2] + f * r[3]);
  const le_f4 ext =
      le_f4_min(x - lo, zero) * f32(c->slope_lo) + le_f4_max(x - hi, zero) * f32(c->slope_hi);
  if (secant != NULL) *secant = p;
  return (f32(c->offset) + ext) + xc * p;
}

static inline void ms2_diode(le_f4 a, le_f4* value, le_f4* secant) {
  *value = ms2_curve_at(&kDiode, a, secant);
}

typedef le_drift_ms2_setup ms2_setup;

static void ms2_prepare(ms2_setup* s, float fs) {
  const le_f4 at = ms2_curve_at(&kBuffer, (le_f4){0.0f, MS2_VS * 4.0f, -MS2_VS * 4.0f, 0.0f}, NULL);
  s->vb = at[0];
  s->buf_hi = at[1];
  s->buf_lo = at[2];
  s->inv_fs = 1.0f / fs;
  const float two = 1.0f / 0.5f;
  s->top = fs * f32(0x3ef5c28f);
  s->gc_in = (two * fmaxf(f32(0x3727c5ac), f32(0x26901d7d))) * fs;
  s->gc1 = (two * fmaxf(f32(0x31172ecf), f32(0x26901d7d))) * fs;
  s->gc2 = s->gc1;
  s->gc_out = s->gc_in;
  const float g_r = 1.0f / fmaxf(10000.0f, f32(0x38d1b717));
  s->kappa = (f32(0x203d26eb) * f32(0x3c305822)) /
             (((f32(0x41d6cccd) + f32(0x43889333)) * f32(0x19857725)) * 1.0f);
  s->g_scale = f32(0x3f829bd0) / s->kappa;
  s->b_out = 1.0f / (s->gc_out + g_r);
  s->a_out = s->gc_out * -s->b_out;
  s->b_in = 1.0f / (s->gc_in + g_r);
  s->a_in = s->gc_in * -s->b_in;
}

/* A section's per-sample coefficients. */
typedef struct ms2_coef {
  le_f4 g, kfb, kg, p460, p410, p400, p450, p3f0;
} ms2_coef;

static inline void ms2_section_coef(ms2_coef* o, const ms2_setup* s, le_f4 fc, le_f4 q) {
  const le_f4 fcs = clamp4(fc, 1.0f, s->top);
  const le_f4 arg = clamp4((f32(0x40490fd0) * s->inv_fs) * fcs, f32(0xbfc51eb8), f32(0x3fc51eb8));
  o->g = (s->gc1 * s->g_scale) * tan_ms2(arg);
  o->kfb = q * MS2_FEEDBACK;
  o->kg = s->kappa * o->g;
  o->p460 = s->vb * -o->kg;
  o->p410 = 1.0f / (o->kg + s->gc2);
  o->p400 = o->p410 * -o->kg;
  const le_f4 p420 = 1.0f / o->kg;
  o->p450 = p420 * o->p460;
  o->p3f0 = p420 * -o->kg;
}

/* Both sections' coefficients from the cutoff and resonance: the
 * resonance curve, its limit near the top of the range, and the second
 * section's smaller share. */
static inline void ms2_coefficients(ms2_coef* o, const ms2_setup* s, le_f4 fc, le_f4 r) {
  const float a = s->inv_fs;
  const float b = fminf(s->inv_fs * 10000.0f + 0.25f, 0.5f);
  const float c = 1.0f / (b * (b * b));
  const le_f4 one = le_f4_set1(1.0f);
  const le_f4 rr = le_f4_min(r, le_f4_set1(2.0f));
  const le_f4 e = le_f4_max(rr + -1.0f, le_f4_set1(0.0f));
  const le_f4 q = (rr * 4.0f) / ((rr * 3.0f) + 1.0f) + e * (e * 4.0f);
  const le_f4 dd = le_f4_min(le_f4_set1(b), fc * a) - b;
  const le_f4 qmax = (dd * dd) * (dd * (c * (1.0f - le_f4_max(q, one)))) + 1.0f;
  const le_f4 ql = le_f4_min(q, qmax);
  const le_f4 q2 = ((r * f32(0x3f333333)) + ((1.0f - r) * 0.5f)) * ql;
  ms2_section_coef(&o[0], s, fc, ql);
  ms2_section_coef(&o[1], s, fc, q2);
}

static inline le_f4 ms2_ota(le_f4 z) {
  return ((z * z) * -0.25f + 1.0f) + z * ((z * le_f4_abs(z)) * 0.0625f);
}

static inline le_f4 ms2_section(ms2_state4* st, const ms2_coef* o, const ms2_setup* s, le_f4 x) {
  const le_f4 u = MS2_GI * x;
  const le_f4 cout = st->c_out * -s->b_out;
  const le_f4 c2 = o->p410 * (o->p460 + st->c2);
  const le_f4 vin = st->c_in * -s->b_in - u * s->a_in;
  const le_f4 mb = -s->vb - c2;
  le_f4 e_in = st->vin, e_b1 = st->b1, e_w = st->w;
  le_f4 x_node = le_f4_set1(0.0f), v1 = le_f4_set1(0.0f), v2 = le_f4_set1(0.0f), b1 = le_f4_set1(0.0f), b2 = le_f4_set1(0.0f), w = le_f4_set1(0.0f);
  for (int32_t pass = 0; pass < 2; ++pass) {
    const le_f4 ad = o->kfb * e_w + f32(0x3c1374bc);
    le_f4 dv, dt;
    ms2_diode(ad, &dv, &dt);
    const le_f4 dd = e_in - e_b1;
    const le_f4 z = clamp4(dd * s->kappa + f32(0x3c75c28f), -2.0f, 2.0f);
    const le_f4 lz = ms2_ota(z);
    const le_f4 h = z * lz;
    const le_f4 gh = h * o->g;
    const le_f4 kl = lz * o->kg;
    le_f4 alpha = gh - dd * kl;
    const le_f4 kt = o->kfb * dt;
    const le_f4 delta = dv - e_w * kt;
    const le_f4 beta = s->a_out * kt;
    const le_f4 gamma = o->p400 * -beta;
    const le_f4 inv1 = 1.0f / (kl + s->gc1);
    alpha = ((alpha + st->c1) - kl * s->vb) * inv1;
    const le_f4 rho = inv1 * -kl;
    const le_f4 mu = s->gc1 * -inv1;
    const le_f4 den = 1.0f / (1.0f - gamma * mu);
    const le_f4 rv = rho * vin;
    const le_f4 num = cout * kt + (delta + (beta * mb + gamma * ((rv - s->vb) - alpha)));
    x_node = clamp4(den * num, -MS2_VS, MS2_VS);
    v1 = clamp4((alpha - rv) - mu * x_node, -MS2_VS * 4.0f, MS2_VS * 4.0f);
    b1 = clamp4(s->vb + v1, s->buf_lo, s->buf_hi);
    v2 = clamp4(c2 - o->p400 * b1, -MS2_VS * 4.0f, MS2_VS * 4.0f);
    b2 = clamp4(s->vb + v2, s->buf_lo, s->buf_hi);
    w = cout - s->a_out * b2;
    e_in = vin;
    e_b1 = b1;
    e_w = w;
  }
  st->vin = vin;
  st->b1 = b1;
  st->w = w;
  st->c_in = le_f4_fma(((u - vin) * s->gc_in) - st->c_in, le_f4_set1(2.0f), st->c_in);
  st->c1 = le_f4_fma(((v1 - x_node) * s->gc1) - st->c1, le_f4_set1(2.0f), st->c1);
  st->c2 = le_f4_fma((s->gc2 * v2) - st->c2, le_f4_set1(2.0f), st->c2);
  st->c_out = le_f4_fma(((b2 - w) * s->gc_out) - st->c_out, le_f4_set1(2.0f), st->c_out);
  return w * (1.0f / MS2_GI);
}

/* A section at its operating point with no input: eight passes at a fixed
 * diode argument. */
static void ms2_rest(ms2_state4* st, const ms2_coef* o, const ms2_setup* s) {
  le_f4 d0, dt;
  ms2_diode(le_f4_set1(f32(0x3c1374bc)), &d0, &dt);
  le_f4 e = le_f4_set1(0.0f), x_node = le_f4_set1(0.0f), v1 = le_f4_set1(0.0f), v2 = le_f4_set1(0.0f), b1 = le_f4_set1(0.0f), b2 = le_f4_set1(0.0f);
  for (int32_t i = 0; i < 8; ++i) {
    const le_f4 z = clamp4(f32(0x3c75c28f) - s->kappa * e, -2.0f, 2.0f);
    const le_f4 lz = ms2_ota(z);
    const le_f4 h = z * lz;
    const le_f4 gh = o->g * h;
    const le_f4 kl = o->kg * lz;
    x_node = clamp4(d0, -MS2_VS, MS2_VS);
    v1 = clamp4(((gh + e * kl) / kl) - s->vb, -MS2_VS * 4.0f, MS2_VS * 4.0f);
    b1 = clamp4(s->vb + v1, s->buf_lo, s->buf_hi);
    v2 = clamp4(o->p450 - o->p3f0 * b1, -MS2_VS * 4.0f, MS2_VS * 4.0f);
    b2 = clamp4(s->vb + v2, s->buf_lo, s->buf_hi);
    e = b1;
  }
  st->c_in = le_f4_set1(s->gc_in * 0.0f);
  st->c1 = s->gc1 * (v1 - x_node);
  st->c2 = s->gc2 * v2;
  st->c_out = b2 * s->gc_out;
  st->vin = le_f4_set1(0.0f);
  st->b1 = b1;
  st->w = le_f4_set1(0.0f);
}

/* ---- per-block filter state ---- */

/* Resets one lane's low-pass (filter I to 1e-4 in both integrators, filter
 * II to its operating point at the lane's last cutoff and resonance). */
static void lowpass_rest(le_drift* d, le_drift_lane* l, int32_t type) {
  if (type == 0) {
    l->f1[0] = l->f1[1] = f32(0x38d1b717);
    return;
  }
  const ms2_setup* s = &d->c.ms2;
  ms2_coef o[2];
  ms2_coefficients(o, s, le_f4_set1(l->lp_fc), le_f4_set1(l->lp_res));
  for (int32_t i = 0; i < 2; ++i) {
    ms2_state4 st;
    ms2_rest(&st, &o[i], s);
    l->ms2[i] = (le_drift_ms2_state){st.c_in[0], st.c1[0], st.c2[0], st.c_out[0],
                                     st.vin[0],  st.b1[0], st.w[0]};
  }
}

/* A note starting on an idle block: its low-passes start from rest, and a
 * stored resonance above 0.99 kicks them with an impulse so a filter that
 * self-oscillates starts on its own. The high-pass keeps its state. */
static void block_wake(le_drift* d, le_drift_block* blk) {
  const int32_t type = d->c.filter_type;
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) lowpass_rest(d, &blk->lane[k], type);
  if (!(d->c.res > f32(0x3f7d70a4))) return;
  lanes4 l;
  lanes_load(&l, blk);
  const le_f4 fc = le_f4_set1(0.5f * d->rate);
  for (int32_t pass = 0; pass < 2; ++pass) {
    const le_f4 x = le_f4_set1((pass == 0 ? 1.0f : 0.0f) * 0.25f);
    if (type == 0) {
      f1_coef o;
      f1_coefficients(&o, 1.0f, fc, l.lp_res, 0.0f, d->rate);
      (void)f1_process(&l, &o, x);
    } else {
      const ms2_setup* s = &d->c.ms2;
      ms2_coef o[2];
      ms2_coefficients(o, s, fc, l.lp_res);
      const le_f4 y1 = ms2_section(&l.ms2[0], &o[0], s, x);
      (void)ms2_section(&l.ms2[1], &o[1], s, y1);
    }
  }
  lanes_store(blk, &l);
}

/* ---- the LFO ---- */

static float lfo_start_phase(int32_t shape) {
  return shape <= 1 ? 0.25f : shape <= 3 ? 0.5f : 0.0f;
}

/* The LFO shape at its phase; Sample & Hold and Wander step their generator
 * every call and take a new value where the half-cycle phase wraps. */
static inline le_f4 lfo_shape(lanes4* l, int32_t shape) {
  const le_f4 p = l->lfo_ph;
  switch (shape) {
    case 0: {
      const le_f4 tri = 1.0f - le_f4_abs(2.0f - le_f4_abs((p * 4.0f) + -3.0f));
      return sin7x4(tri * f32(0x3fc90fdb));
    }
    case 1: return 1.0f - le_f4_abs(2.0f - le_f4_abs((p * 4.0f) + -3.0f));
    case 2: {
      const le_f4 w = le_f4_pick((le_u4)(0.5f > p), p, p + -1.0f);
      return w + w;
    }
    case 3: {
      const le_f4 w = le_f4_pick((le_u4)(0.5f > p), p, p + -1.0f);
      return w * -2.0f;
    }
    case 4: return le_f4_pick((le_u4)(0.5f > p), le_f4_set1(1.0f), le_f4_set1(-1.0f));
    case 5:
    case 6: {
      const le_f4 q = frac_tr(p + p);
      const le_f4 u = uniform(xorshift2(&l->lfo_x, &l->lfo_y));
      const le_u4 cross = (le_u4)(l->lfo_prev > q);
      l->lfo_prev = q;
      if (shape == 5) return l->lfo_b = le_f4_pick(cross, u, l->lfo_b);
      const le_f4 base = l->lfo_b + l->lfo_d;
      l->lfo_d = le_f4_pick(cross, u - base, l->lfo_d);
      l->lfo_b = le_f4_pick(cross, base, l->lfo_b);
      /* an S-curve over the half cycle: 2q^2, then 1 - 2(1 - q)^2 */
      const le_f4 w = 0.75f - (q * 0.5f);
      const le_f4 a = 0.5f - w;
      const le_f4 m = le_f4_abs(0.5f - w);
      le_f4 k = (m * (0.5f - m)) * 16.0f;
      k = le_f4_copysign(k, a);
      le_f4 s = (k + 1.0f) * 0.5f;
      s = s + ((1.0f - s) * 0.0f);
      return l->lfo_b + (l->lfo_d * s);
    }
    case 7:
    case 8: {
      const le_u4 ended = (le_u4)(l->lfo_prev > p);
      l->lfo_prev = le_f4_pick(ended, le_f4_set1(2.0f), p);
      const le_f4 e = le_f4_pick(ended, le_f4_set1(0.0f), 1.0f - p);
      if (shape == 7) return e;
      const le_f4 e2 = e * e;
      return e2 * e2;
    }
    default: return le_f4_set1(0.0f);
  }
}

/* A step of the random shapes' generators, all four lanes'. */
static le_f4 lfo_draw(le_drift_block* blk) {
  le_drift_lane* l = blk->lane;
  le_u4 x = {l[0].lfo_x, l[1].lfo_x, l[2].lfo_x, l[3].lfo_x};
  le_u4 y = {l[0].lfo_y, l[1].lfo_y, l[2].lfo_y, l[3].lfo_y};
  const le_f4 u = uniform(xorshift2(&x, &y));
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
    l[k].lfo_x = x[k];
    l[k].lfo_y = y[k];
  }
  return u;
}

/* A retriggered note: the lane restarts at its shape's start phase, and
 * the block's generators step twice, the lane taking lane 0's values. */
static void lfo_retrigger(le_drift_block* blk, int32_t lane, int32_t shape) {
  le_drift_lane* l = &blk->lane[lane];
  l->lfo_ph = lfo_start_phase(shape);
  l->lfo_prev = -1.0f;
  const le_f4 u1 = lfo_draw(blk);
  const le_f4 u2 = lfo_draw(blk);
  l->lfo_b = u1[0];
  l->lfo_d = u2[0] - u1[0];
}

static inline le_f4 lfo_advance(le_f4 ph, le_f4 inc, le_f4* inc_out) {
  inc = clamp4(inc, f32(0xbefffffc), f32(0x3efffffc));
  *inc_out = inc;
  ph = inc + ph;
  return le_f4_pick((le_u4)(ph >= 1.0f), ph + -1.0f, ph);
}

/* ---- the blocks ---- */

static int lane_busy(const le_drift_lane* l) {
  return l->env[0] > f32(0x3a83126f) || l->env_stage[0] != 0.0f || l->gate != 0.0f;
}

static int block_active(const le_drift_block* blk) {
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
    if (lane_busy(&blk->lane[k])) return 1;
  }
  return 0;
}

/* The block reset (device start, a voice mode change). */
static void block_reset(le_drift* d, le_drift_block* blk) {
  const int32_t shape = d->c.lfo_shape;
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
    le_drift_lane* l = &blk->lane[k];
    for (int32_t e = 0; e < 2; ++e) l->env[e] = l->env_gate[e] = l->env_stage[e] = 0.0f;
    l->cyc_ph = 0.0f;
    l->lfo_ph = lfo_start_phase(shape);
  }
  const le_f4 u1 = lfo_draw(blk);
  const le_f4 u2 = lfo_draw(blk);
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
    le_drift_lane* l = &blk->lane[k];
    l->lfo_b = u1[k];
    l->lfo_d = u2[k] - u1[k];
    l->ph[0] = l->ph[1] = l->off[0] = l->off[1] = 0.0f;
    lowpass_rest(d, l, d->c.filter_type);
    l->hp[0] = l->hp[1] = 0.0f;
    l->gate = 0.0f;
    l->note_bend = 1.0f;
    l->pending = 0;
    lane_products(d, l);
  }
}

static void ramp_set(le_drift_ramp* r, float t) {
  r->value = r->target = t;
  r->count = 0.0f;
}

static void ramp_to(le_drift_ramp* r, int32_t n, float t) {
  r->target = t;
  if (n == 0 || t == r->value) {
    r->value = t;
    r->count = 0.0f;
    return;
  }
  r->count = (float)(n - 1);
  r->step = (t - r->value) / (float)(n - 1);
}

static inline le_f4 ramp_tick(ramp4* r) {
  const le_f4 before = r->value;
  const le_u4 on = ~(le_u4)(r->count == 0.0f);
  const le_f4 c = le_f4_keep(r->count + -1.0f, on);
  r->count = c;
  r->value = r->target - le_f4_keep(r->step * c, on);
  return before;
}

static int32_t ramp_length(const le_drift* d) {
  return (int32_t)(uint32_t)(d->rate * f32(0x3ca3d70a));
}

/* A note starts on a lane: its pitch and the per-key tuning, the filter's
 * key tracking, the note gain, the Key source, and what Reset Oscillator
 * Phase, Retrigger and Legato restart. */
static void note_start(le_drift* d, le_drift_block* blk, int32_t k, int32_t note,
                       float vel) {
  le_drift_lane* l = &blk->lane[k];
  const le_drift_config* c = &d->c;
  l->gate = 1.0f;
  const int sounding = l->env_stage[0] != 0.0f || l->env[0] > f32(0x3a83126f);
  const float f = equal_tempered(note);
  float r = 1.0f;
  if ((uint32_t)(note - 24) < 60u) {
    const float w = c->drift_depth * f32(0x3fdcb08e);
    r = fmaf(1.0f - w, f, w * f32(kKeyHz[note - 24])) / f;
  }
  l->note_target = fmaf(log2a(r), 12.0f, (float)note);
  l->hz_target = f * r;
  l->tracking = fmaf((l->hz_target / 440.0f) + -1.0f, c->tracking, 1.0f);
  if (sounding) {
    ramp_to(&l->vel, ramp_length(d), vel);
  } else {
    ramp_set(&l->vel, vel);
  }
  /* the note gain: 1 % of the 40-phon contour, from 20 Hz */
  {
    const float x = ((log2a(f) * f32(0x3e9a209b)) + f32(0xbfa68839)) * 10.0f;
    float lv;
    if (x <= 0.0f) {
      lv = f32(0x42c7b333);
    } else if (x >= 28.0f) {
      lv = f32(0x424df5c3);
    } else {
      const uint32_t i = (uint32_t)x;
      const float fr = x - (float)i;
      lv = fmaf(1.0f - fr, g_loudness[i], fr * g_loudness[i + 1]);
    }
    l->note_gain = exp2a(((lv - f32(0x42c7b333)) * f32(0x3c23d70a)) * f32(0x3d4ccccd) * f32(0x40549a78));
  }
  l->key = log2a(f / 440.0f) / 10.0f;
  if (c->reset_phase && !sounding) {
    l->ph[0] = l->ph[1] = l->off[0] = l->off[1] = 0.0f;
    lowpass_rest(d, l, c->filter_type);
    l->hp[0] = l->hp[1] = 0.0f;
  }
  if (c->lfo_shape == 7 || c->lfo_shape == 8 || c->lfo_retrigger) {
    lfo_retrigger(blk, k, c->lfo_shape);
  }
  if (!c->legato) {
    for (int32_t e = 0; e < 2; ++e) l->env_gate[e] = l->env_stage[e] = 0.0f;
  }
  l->cyc_ph = 0.0f;
  ramp_set(&l->pressure, d->pressure);
  ramp_set(&l->slide, d->slide);
  l->note_bend = 1.0f;
  lane_products(d, l);
}

/* A note on a lane: with Reset Oscillator Phase, a lane still sounding
 * first falls silent in 1 ms, the note waiting; otherwise it starts now. */
static void lane_start(le_drift* d, le_drift_block* blk, int32_t k, int32_t note,
                       float vel) {
  le_drift_lane* l = &blk->lane[k];
  if (lane_busy(l) && d->c.reset_phase) {
    l->pending = 1;
    l->pending_note = note;
    l->pending_vel = vel;
    l->env_stage[0] = (float)LE_DRIFT_STAGE_FADE;
    return;
  }
  l->pending = 0;
  note_start(d, blk, k, note, vel);
}

/* A release drops a note still waiting for the lane's fade: a note-off
 * within that 1 ms leaves the lane silent, as in Live. */
static void lane_release(le_drift_lane* l) {
  l->gate = 0.0f;
  l->pending = 0;
}

/* ---- one sample of a block ---- */

static const float kPitchRange[LE_DRIFT_SOURCES] = {4.0f, 4.0f, 2.0f, 10.0f,
                                                    4.0f, 2.0f, 2.0f, 2.0f};

/* The gain a gain-type target or the LFO's own source takes: amount a,
 * unipolar source u. */
static inline le_f4 gain_mod(float a, le_f4 u) {
  const le_f4 s = a > 0.0f ? u : 1.0f - u;
  return (1.0f - fabsf(a)) + (fabsf(a) * s);
}

static inline void envelope_tick(lanes4* l, const le_drift_config* c, int32_t e) {
  const le_f4 zero = le_f4_set1(0.0f), one = le_f4_set1(1.0f);
  const le_f4 g = 1.0f * l->gate;
  l->env_gate[e] = g;
  le_f4 s = l->env_stage[e];
  le_f4 n = l->env_count[e];
  const le_f4 y = l->env[e];
  const le_u4 start = (le_u4)(s == 0.0f) & (le_u4)(g == 1.0f);
  s = le_f4_pick(start, one, s);
  n = le_f4_pick(start, le_f4_set1(c->att_n[e]), n);
  l->env_step[e] = le_f4_pick(start, c->att_f[e] * (1.0f - y), l->env_step[e]);
  s = le_f4_pick((le_u4)(s == 1.0f) & (le_u4)(n == 0.0f), le_f4_set1(2.0f), s);
  const le_u4 fades = (le_u4)(s == -1.0f);
  const le_u4 keep = (~(le_u4)(g == 0.0f) & ~fades) | (fades & ~(le_u4)(y < f32(0x3a83126f)));
  s = le_f4_keep(s, keep);
  n = le_f4_keep(n + -1.0f, (le_u4)(n > 0.0f));
  /* attack: a straight line; the others: a one-pole to their target */
  const le_u4 attack = (le_u4)(s == 1.0f), decay = (le_u4)(s == 2.0f);
  le_f4 k = le_f4_pick((le_u4)(s == 0.0f), le_f4_set1(c->rel_k[e]), le_f4_set1(c->fade_k));
  k = le_f4_pick(decay, le_f4_set1(c->dec_k[e]), le_f4_pick(attack, zero, k));
  const le_f4 target = le_f4_pick(decay, le_f4_set1(c->sustain[e]), le_f4_keep(one, attack));
  const le_f4 inc = le_f4_keep(l->env_step[e], attack);
  l->env[e] = clamp4(y + (((target - y) * k) + inc), 0.0f, 1.0f);
  l->env_stage[e] = s;
  l->env_count[e] = n;
}

/* The cycling envelope at phase p: a triangle peaking at the MidPoint over
 * the middle of the knob, crossfading into a quartic spike at either end,
 * Hold lifting and flattening its top. */
static inline le_f4 cycling_shape(le_f4 p, float m, float hold) {
  const int lo = 0.5f > m;
  const le_f4 pp = lo ? 1.0f - p : p;
  float mp = (m + f32(0xbe4ccccd)) / f32(0x3f19999a);
  mp = mp + ((1.0f - mp) * 0.0f);
  mp = clampf(mp, 0.0f, 1.0f);
  const le_f4 up = mp == 0.0f ? le_f4_set1(0.0f) : p / mp;
  const le_f4 dn = mp == 1.0f ? le_f4_set1(1.0f) : (1.0f - p) / (1.0f - mp);
  const le_f4 tri = le_f4_pick((le_u4)(mp > p), up, dn);
  const float z = f32(0x3e4ccccd);
  const float kz = 1.0f / (1.0f - z);
  le_f4 qa = (pp - z) * kz;
  qa = qa * qa;
  qa = qa * qa;
  const le_f4 quart = le_f4_keep(qa, ~(le_u4)(z > pp));
  const float mm = lo ? m : 1.0f - m;
  const float b = clampf(mm * 5.0f, 0.0f, 1.0f);
  const le_f4 shape = ((1.0f - b) * quart) + (b * tri);
  const float den = (hold * f32(0x3d4ccccd)) + (1.0f - hold);
  return clamp4((1.0f / den) * shape, 0.0f, 1.0f);
}

/* The oscillators' 2-sample band-limiting residuals. */
static inline le_f4 blep(le_f4 t, le_f4 dt) {
  const le_f4 e = 1.0f - dt;
  const le_f4 q = (t - e) / dt;
  const le_f4 bpart = le_f4_keep(q * q, (le_u4)(t > e));
  const le_f4 r = (t / dt) + -1.0f;
  const le_f4 apart = le_f4_keep(0.0f - r * r, (le_u4)(dt > t));
  return bpart + apart;
}

static inline le_f4 blamp(le_f4 t, le_f4 dt) {
  const le_f4 e = 1.0f - dt;
  const le_f4 c = (t / dt) + -1.0f;
  const le_f4 apart = le_f4_keep(0.0f - c * (c * c), (le_u4)(dt > t));
  const le_f4 dd = ((t + -1.0f) / dt) + 1.0f;
  const le_f4 bpart = le_f4_keep(dd * (dd * dd), (le_u4)(t > e));
  return (bpart + apart) / 6.0f;
}

static inline le_f4 triangle(le_f4 th) {
  return 1.0f - le_f4_abs(2.0f - le_f4_abs((th * 4.0f) + -3.0f));
}

/* One oscillator sample. th: the phase read this sample; s: the shape
 * (0 for osc 2); inc: the unclamped increment; dt: |the effective
 * increment|. */
static inline le_f4 oscillator(int32_t wave, le_f4 th, le_f4 s, le_f4 inc_eff) {
  const le_f4 dt = le_f4_abs(inc_eff);
  const le_f4 one = le_f4_set1(1.0f);
  switch (wave) {
    case WAVE_SAW: {
      const le_f4 k = (clamp4(s, 0.0f, 1.0f) * 10.0f) + 1.0f;
      const le_f4 f = frac_tr(th * k);
      const le_f4 n = le_f4_pick((le_u4)(0.5f > f), f, f + -1.0f);
      const le_f4 t = wrap01(f + -0.5f);
      const le_f4 h = blep(t, le_f4_abs(inc_eff * k)) * 0.5f;
      return (n + n) - (h + h);
    }
    case WAVE_SHARK: {
      const le_f4 sc = clamp4(s, 0.0f, 1.0f);
      const le_f4 w = sc + ((1.0f - sc) * f32(0x3dcccccd));
      const le_f4 u = frac_tr((th + 0.25f) - (w * 0.5f));
      const le_f4 ramp = (u + -0.5f) * -2.0f;
      const le_f4 tri = triangle(th);
      const le_u4 win = (le_u4)(w >= 1.0f - u);
      const le_f4 base = le_f4_pick(win, ramp, tri);
      const le_f4 e8 = dt * 8.0f;
      const le_f4 p1 = blamp(wrap01(th + -0.25f), dt);
      const le_f4 p2 = blamp(wrap01(th + -0.75f), dt);
      const le_f4 ct = le_f4_keep((e8 * p2) - (e8 * p1), ~win);
      const le_f4 jump = (w + w) * (blep(u, dt) * 0.5f);
      const le_f4 q1 = blamp(u, dt);
      const le_f4 q2 = blamp(wrap01(u - (1.0f - w)), dt);
      const le_f4 cw = le_f4_keep(((dt + dt) * q2) - ((dt * 6.0f) * q1),
                                  ~((le_u4)(w == 1.0f) | (le_u4)(w == 0.0f)));
      return ((base + ct) + jump) + cw;
    }
    case WAVE_TRIANGLE: {
      const le_f4 g = (clamp4(s, 0.0f, 1.0f) * 7.0f) + 1.0f;
      const le_f4 e8 = dt * 8.0f;
      const le_f4 tri = triangle(th);
      const le_f4 p1 = blamp(wrap01(th + -0.25f), dt);
      const le_f4 p2 = blamp(wrap01(th + -0.75f), dt);
      le_f4 x = ((e8 * p2) + (tri - (e8 * p1))) * g;
      /* folds with different thresholds above and below zero */
      x = le_f4_pick((le_u4)(x > f32(0x40870a3d)), f32(0x41070a3d) - x, x);
      x = le_f4_pick((le_u4)(-5.75f > x), -11.5f - x, x);
      x = le_f4_pick((le_u4)(x > f32(0x4013d70a)), f32(0x4093d70a) - x, x);
      x = le_f4_pick((le_u4)(f32(0xc02eb852) > x), f32(0xc0aeb852) - x, x);
      x = le_f4_pick((le_u4)(x > 1.0f), 2.0f - x, x);
      return le_f4_pick((le_u4)(-1.0f > x), -2.0f - x, x);
    }
    case WAVE_RECTANGLE: {
      const le_f4 pw = clamp4((s * f32(0x3efae148)) + 0.5f, 0.0f, f32(0x3f7ffffe));
      const le_f4 naive = le_f4_pick((le_u4)(pw > th), one, -one);
      const le_f4 h1 = blep(th, dt) * 0.5f;
      const le_f4 y = (h1 + h1) + naive;
      const le_f4 h2 = blep(wrap01(th - pw), dt) * 0.5f;
      return y - (h2 + h2);
    }
    case WAVE_PULSE: {
      const le_f4 sc = clamp4(s, 0.0f, 1.0f);
      const le_f4 k = (sc * 10.0f) + 1.0f;
      const le_f4 x = th * k;
      const le_f4 away = 1.0f - ((x + -1.0f) / (k + -1.0f));
      const le_f4 win = le_f4_pick((le_u4)(x > 1.0f), away * away, one);
      const le_f4 f = frac_tr(x);
      const le_f4 w = (sc * f32(0x3f4a3d71)) + f32(0x3e4ccccd);
      const le_u4 high = (le_u4)(w > f);
      const le_f4 naive = le_f4_pick(high, one, -one);
      const le_f4 ra = blep(f, dt);
      const le_f4 y = naive + ((ra * 0.5f) + (ra * 0.5f));
      const le_f4 rb = blep(wrap01(f - w), dt);
      const le_f4 pulse = y - ((rb * 0.5f) + (rb * 0.5f));
      const le_f4 a = (1.0f - sc) * ((pulse + 1.0f) * 0.5f);
      const le_f4 qv =
          le_f4_pick(high, (((f / w) * 0.5f) * 4.0f) + -3.0f, le_f4_set1(-3.0f));
      const le_f4 z = 1.0f - le_f4_abs(2.0f - le_f4_abs(qv));
      const le_f4 bump = sin7x4(z * f32(0x3fc90fdb));
      le_f4 m = a + (sc * bump);
      m = win * m;
      return (m + m) + -1.0f;
    }
    case WAVE_SINE: {
      const le_f4 g = (clamp4(s, 0.0f, 1.0f) * 4.0f) + 1.0f;
      const le_f4 x = 0.5f - th;
      const le_f4 a = le_f4_abs(x);
      const le_f4 s0 = le_f4_copysign((a * (0.5f - a)) * 16.0f, x);
      const le_f4 m = le_f4_abs(s0) * g;
      const le_f4 fl = floor_tr(m * 0.5f);
      le_f4 m2 = m - (fl + fl);
      m2 = le_f4_pick((le_u4)(m2 >= 1.0f), 2.0f - m2, m2);
      return le_f4_copysign(m2, x);
    }
    case WAVE_SATURATED: {
      const le_f4 sp = s + 0.25f;
      const le_f4 tri = triangle(th);
      const le_f4 y = clamp4(sp * tri, -0.25f, 0.25f);
      const le_f4 x = 0.5f - y;
      const le_f4 a = le_f4_abs(0.5f - y);
      const le_f4 v = le_f4_copysign((a * (0.5f - a)) * 16.0f, x);
      return (v + -1.5f) * f32(0x3f266666);
    }
    default: return le_f4_set1(0.0f);
  }
}

/* Advances an oscillator's phase and returns the phase to read this
 * sample (the one before the step, the last offset added). */
static inline le_f4 osc_phase(lanes4* l, int32_t i, le_f4 inc, le_f4 off, le_f4* inc_eff) {
  const le_f4 ph_old = l->ph[i], off_old = l->off[i];
  const le_f4 ic = clamp4(inc, f32(0xbefffffc), f32(0x3efffffc));
  const le_f4 p = ic + ph_old;
  l->ph[i] = le_f4_pick((le_u4)(p >= 1.0f), p + -1.0f, p);
  l->inc[i] = ic;
  *inc_eff = i == 0 ? (inc + off) - off_old : (off + inc) - off_old;
  l->off[i] = off;
  le_f4 t = ph_old + off_old;
  t = le_f4_pick((le_u4)(t >= 1.0f), t + -1.0f, t);
  t = le_f4_pick((le_u4)(t < 0.0f), t + 1.0f, t);
  return le_f4_pick((le_u4)(t == 1.0f), le_f4_set1(f32(0x3f7ffffe)), t);
}

/* The high-pass's coefficients at a cutoff. */
typedef struct hp_coef {
  le_f4 g, gk, a1;
} hp_coef;

#define HP_KD f32(0x3f2e2650)

static inline hp_coef hp_coefficients(le_f4 hz, float rate) {
  const le_f4 fh = clamp4(hz, 20.0f, 20000.0f);
  const le_f4 w = le_f4_min((fh * f32(0x40c90fdb)) / rate, le_f4_set1(f32(0x40488f2d)));
  const le_f4 t = tan_half(w);
  hp_coef o;
  o.g = (t + t) * 0.5f;
  o.gk = o.g + HP_KD;
  o.a1 = o.g / ((o.g * o.gk) + 1.0f);
  return o;
}

/* What a block's samples share: the settings a render holds still. */
typedef struct tick_set {
  float glide;
  int lfo_ratio, cyc_ratio;
  int hp_moves; /* the matrix reaches the high-pass */
  float range[LE_DRIFT_SOURCES];
  hp_coef hp; /* where nothing moves it */
} tick_set;

static tick_set tick_settings(const le_drift* d) {
  const le_drift_config* c = &d->c;
  tick_set t;
  t.glide = d->glide_on ? c->glide_k : 1.0f;
  t.lfo_ratio = c->lfo_mode == RATE_RATIO;
  t.cyc_ratio = c->cycling && c->cyc_mode == RATE_RATIO;
  memcpy(t.range, kPitchRange, sizeof t.range);
  if (t.lfo_ratio) t.range[LE_DRIFT_SRC_LFO] = 0.0f;
  if (t.cyc_ratio) t.range[LE_DRIFT_SRC_ENV2] = 0.0f;
  t.hp_moves = 0;
  for (int32_t j = 0; j < 3; ++j) t.hp_moves |= c->mtx_tgt[j] == LE_DRIFT_TGT_HP_FREQ;
  t.hp = hp_coefficients(le_f4_set1(c->hp_hz), d->rate);
  return t;
}

/* One sample of a block's four lanes. */
static inline le_f4 block_tick(const le_drift* d, const tick_set* set, lanes4* l) {
  const le_drift_config* c = &d->c;
  const float glide = set->glide;
  const le_f4 zero = le_f4_set1(0.0f), one = le_f4_set1(1.0f);

  /* pitch: the glide in hertz and in semitones, then the phase step */
  l->hz_glide = ((1.0f - glide) * l->hz_glide) + (glide * l->hz_target);
  l->note_glide = ((1.0f - glide) * l->note_glide) + (glide * l->note_target);
  l->note_inc = c->transpose_ratio * (l->bend * (l->hz_glide / d->rate));

  /* envelopes, or the cycling envelope as Env 2 */
  envelope_tick(l, c, 0);
  le_f4 env2;
  if (c->cycling) {
    l->env_gate[1] = 1.0f * l->gate;
    env2 = cycling_shape(l->cyc_ph, c->cyc_mid, c->cyc_hold);
  } else {
    envelope_tick(l, c, 1);
    env2 = l->env[1];
  }
  const le_f4 vel = ramp_tick(&l->vel);
  const le_f4 pres = ramp_tick(&l->pressure);
  const le_f4 slide = ramp_tick(&l->slide);

  /* the sources, the LFO first (its own gain reads them with the LFO at
   * 0) */
  le_f4 raw[LE_DRIFT_SOURCES] = {l->env[0], env2, zero, l->key, vel, le_f4_set1(d->mod), pres,
                                 slide};
  const le_f4 shape_v = lfo_shape(l, c->lfo_shape);
  const le_f4 lfo = shape_v * (c->lfo_amount *
                               gain_mod(c->lfo_mod_amount, le_f4_max(raw[c->lfo_mod_src], zero)));
  raw[LE_DRIFT_SRC_LFO] = lfo;
  le_f4 bi[LE_DRIFT_SOURCES], uni[LE_DRIFT_SOURCES];
  memcpy(bi, raw, sizeof bi);
  memcpy(uni, raw, sizeof uni);
  bi[LE_DRIFT_SRC_VELOCITY] = vel + f32(0xbf010204);
  if (c->lfo_shape != 7 && c->lfo_shape != 8) {
    uni[LE_DRIFT_SRC_LFO] = le_f4_max((lfo + 1.0f) * 0.5f, zero);
  }
  uni[LE_DRIFT_SRC_KEY] = le_f4_max(l->key, zero);

  /* the modulation */
  const le_f4 pm = ((bi[c->pm_src[0]] * c->pm_amt[0]) * set->range[c->pm_src[0]]) +
                   ((bi[c->pm_src[1]] * c->pm_amt[1]) * set->range[c->pm_src[1]]);
  const le_f4 m_pitch = exp2a4(pm);
  le_f4 phase;
  {
    le_f4 lf[2] = {zero, zero}, en[2] = {zero, zero};
    for (int32_t j = 0; j < 2; ++j) {
      if (set->lfo_ratio && c->pm_src[j] == LE_DRIFT_SRC_LFO) {
        lf[j] = bi[LE_DRIFT_SRC_LFO] * c->pm_amt[j];
      }
      if (set->cyc_ratio && c->pm_src[j] == LE_DRIFT_SRC_ENV2) {
        const le_f4 e = bi[LE_DRIFT_SRC_ENV2] + -0.5f;
        en[j] = c->pm_amt[j] * (e + e);
      }
    }
    phase = ((lf[0] + lf[1]) + en[0]) + en[1];
  }
  le_f4 g1 = one, g2 = one, gn = one, gv = one;
  le_f4 sh = raw[c->shape_src] * c->shape_mod;
  le_f4 lp = (bi[c->fm_src[0]] * c->fm_amt[0]) + (bi[c->fm_src[1]] * c->fm_amt[1]);
  le_f4 res = zero, hp = zero, det = zero, lr = zero, cr = zero;
  for (int32_t j = 0; j < 3; ++j) {
    const int32_t src = c->mtx_src[j];
    const float a = c->mtx_amt[j];
    switch (c->mtx_tgt[j]) {
      case LE_DRIFT_TGT_OSC1_GAIN: g1 = g1 * gain_mod(a, uni[src]); break;
      case LE_DRIFT_TGT_OSC2_GAIN: g2 = g2 * gain_mod(a, uni[src]); break;
      case LE_DRIFT_TGT_NOISE_GAIN: gn = gn * gain_mod(a, uni[src]); break;
      case LE_DRIFT_TGT_MAIN_VOLUME: gv = gv * gain_mod(a, uni[src]); break;
      case LE_DRIFT_TGT_OSC1_SHAPE: sh = sh + bi[src] * a; break;
      case LE_DRIFT_TGT_LP_FREQ: lp = lp + bi[src] * a; break;
      case LE_DRIFT_TGT_LP_RES: res = res + bi[src] * a; break;
      case LE_DRIFT_TGT_HP_FREQ: hp = hp + bi[src] * a; break;
      case LE_DRIFT_TGT_OSC2_DETUNE: det = det + raw[src] * a; break;
      case LE_DRIFT_TGT_LFO_RATE: lr = lr + raw[src] * a; break;
      case LE_DRIFT_TGT_CYC_RATE: cr = cr + raw[src] * a; break;
      default: break;
    }
  }
  const le_f4 m_lp = exp2a4(lp * 10.0f);
  const le_f4 m_det = exp2a4(det);
  const le_f4 m_amp = (raw[LE_DRIFT_SRC_ENV1] *
                       ((1.0f - c->vol_vel) + (raw[LE_DRIFT_SRC_VELOCITY] * c->vol_vel))) * gv;
  l->lfo_rate_mod = exp2a4(lr * 4.0f);
  l->cyc_rate_mod = exp2a4(cr * 4.0f);

  /* the LFO and the cycling envelope advance */
  l->lfo_ph = lfo_advance(l->lfo_ph,
                          set->lfo_ratio ? (c->lfo_ratio * l->note_inc) * l->lfo_rate_mod
                                         : c->lfo_step * l->lfo_rate_mod,
                          &l->lfo_inc);
  if (c->cycling) {
    l->cyc_ph = lfo_advance(l->cyc_ph,
                            set->cyc_ratio ? (c->cyc_ratio * l->note_inc) * l->cyc_rate_mod
                                           : c->cyc_step * l->cyc_rate_mod,
                            &l->cyc_inc);
  }

  /* oscillators */
  const le_f4 base = m_pitch * l->note_inc;
  const le_f4 shape1 = c->shape + sh;
  const le_f4 off = clamp4(phase, f32(0xbf7ffffe), f32(0x3f7ffffe));
  const le_f4 inc1 = (base * c->osc1_ratio) * l->ratio1;
  const le_f4 inc2 = base * ((c->osc2_ratio * l->ratio2) * m_det);
  le_f4 eff1, eff2;
  const le_f4 th1 = osc_phase(l, 0, inc1, off, &eff1);
  const le_f4 th2 = osc_phase(l, 1, inc2, off, &eff2);

  /* noise: two steps, a Gaussian */
  const le_u4 r1 = xorshift2(&l->nz_x, &l->nz_y);
  const le_u4 r2 = xorshift2(&l->nz_x, &l->nz_y);
  const le_f4 noise = gaussian(uniform(r1), uniform(r2));

  /* the mixer; an oscillator switched off is not worked out */
  const le_f4 ga = g1 * c->gain1;
  const le_f4 gb = g2 * c->gain2;
  /* with the noise switched off its modulation is skipped, not its
   * signal: the floor in gain_noise keeps it audible */
  const le_f4 gc = (c->on_noise ? gn : one) * c->gain_noise;
  const le_f4 o2 = c->on2 ? gb * oscillator(c->osc2, th2, zero, eff2) : zero;
  const le_f4 o1 = c->on1 ? ga * oscillator(c->osc1, th1, shape1, eff1) : zero;
  const le_f4 nz = noise * gc;
  const le_f4 sum_f =
      ((c->thru1 ? o1 : zero) + (c->thru2 ? o2 : zero)) + (c->thru_noise ? nz : zero);
  const le_f4 sum = (o1 + o2) + nz;
  const le_f4 bypass = (sum - sum_f) * f32(0x3e034ae2);
  const le_f4 x = clamp4(sum_f, f32(0xbfcccccd), f32(0x3f4ccccd)) * 0.25f;

  /* the low-pass */
  const le_f4 fc = clamp4((c->lp_hz * l->cut) * m_lp, 10.0f, 20000.0f);
  const le_f4 rs = clamp4(c->res + res, 0.0f, f32(0x3fa66666));
  l->lp_fc = fc;
  l->lp_res = rs;
  le_f4 y;
  if (c->filter_type == 0) {
    f1_coef o;
    f1_coefficients(&o, 2.5f, fc, rs, f32(0x3dcccccd), d->rate);
    y = f1_process(l, &o, x) * f32(0x3ea1e89b);
  } else {
    const ms2_setup* s = &c->ms2;
    ms2_coef o[2];
    ms2_coefficients(o, s, fc, rs);
    const le_f4 y1 = ms2_section(&l->ms2[0], &o[0], s, x * 3.0f);
    y = ms2_section(&l->ms2[1], &o[1], s, y1) * f32(0x3e638e39);
  }

  /* the high-pass */
  {
    const hp_coef o =
        set->hp_moves ? hp_coefficients(c->hp_hz * exp2a4(hp * 10.0f), d->rate) : set->hp;
    const le_f4 s1 = l->hp[0], s2 = l->hp[1];
    const le_f4 dlt = y - s2;
    const le_f4 bp = (dlt - s1 * o.gk) * o.a1;
    const le_f4 lo = (s1 + dlt * o.g) * o.a1;
    const le_f4 band = s1 + bp;
    const le_f4 low = s2 + lo;
    l->hp[0] = s1 + (bp + bp);
    l->hp[1] = s2 + (lo + lo);
    y = (y - band * HP_KD) - low;
  }

  /* the voice's output */
  le_f4 v = clamp4(bypass + y, -c->limit, c->limit);
  v = v * m_amp;
  v = v * l->note_gain;
  return v * f32(0x404a629c);
}

/* An idle block: only the LFO phases run. */
static void block_idle(const le_drift* d, le_drift_block* blk, int32_t frames) {
  const le_drift_config* c = &d->c;
  le_drift_lane* l = blk->lane;
  le_f4 ph = {l[0].lfo_ph, l[1].lfo_ph, l[2].lfo_ph, l[3].lfo_ph};
  const le_f4 rate = {l[0].lfo_rate_mod, l[1].lfo_rate_mod, l[2].lfo_rate_mod, l[3].lfo_rate_mod};
  const le_f4 note = {l[0].note_inc, l[1].note_inc, l[2].note_inc, l[3].note_inc};
  const le_f4 step =
      (c->lfo_mode == RATE_RATIO ? c->lfo_ratio * note : le_f4_set1(c->lfo_step)) * rate;
  le_f4 inc = step;
  for (int32_t i = 0; i < frames; ++i) ph = lfo_advance(ph, step, &inc);
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
    l[k].lfo_ph = ph[k];
    l[k].lfo_inc = inc[k];
  }
}

/* `frames` samples of a block, and the notes waiting on its lanes. Returns
 * how many it sounded for: past them it is idle, and `out` is not set. */
static int32_t block_run(le_drift* d, const tick_set* set, le_drift_block* blk, le_f4* out,
                         int32_t frames) {
  int32_t i = 0;
  if (block_active(blk)) {
    lanes4 l;
    lanes_load(&l, blk);
    for (; i < frames; ++i) {
      const le_u4 quiet = (le_u4)(l.env[0] <= f32(0x3a83126f)) & (le_u4)(l.env_stage[0] == 0.0f);
      if (!le_u4_any(~(quiet & (le_u4)(l.gate == 0.0f)))) break;
      out[i] = block_tick(d, set, &l);
      const le_u4 due = ~(le_u4)(l.pending == 0u) & (le_u4)(l.env[0] <= f32(0x3a83126f)) &
                        (le_u4)(l.env_stage[0] == 0.0f);
      if (!le_u4_any(due)) continue;
      lanes_store(blk, &l);
      for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
        if (!due[k]) continue;
        blk->lane[k].pending = 0;
        note_start(d, blk, k, blk->lane[k].pending_note, blk->lane[k].pending_vel);
      }
      lanes_load(&l, blk);
    }
    lanes_store(blk, &l);
  }
  if (i < frames) block_idle(d, blk, frames - i);
  return i;
}

/* ---- applying the parameters ---- */

static const int32_t kOsc1Wave[7] = {WAVE_SINE, WAVE_TRIANGLE, WAVE_SHARK, WAVE_SATURATED,
                                     WAVE_SAW, WAVE_PULSE, WAVE_RECTANGLE};
static const int32_t kOsc2Wave[5] = {WAVE_SINE, WAVE_TRIANGLE, WAVE_SATURATED, WAVE_SAW,
                                     WAVE_RECTANGLE};
static const int32_t kVoiceLanes[5] = {4, 8, 16, 24, 32};

#define AMOUNT_CURVE f32(0x40551eb8) /* the bipolar amounts' exponent */

static void set_global_bend(le_drift* d) {
  const float e = ((d->bend * 8192.0f) * f32(0x39000000)) * d->c.bend_range;
  d->global_bend = exp2a(e);
  all_products(d);
}

static void set_rates(le_drift* d) {
  le_drift_config* c = &d->c;
  for (int32_t e = 0; e < 2; ++e) set_envelope(d, e);
  c->fade_k = time_coefficient(d->rate, f32(0x3a83126f));
  c->lfo_sync = sync_hz(d->bpm, c->lfo_sync_index);
  c->cyc_sync = sync_hz(d->bpm, c->cyc_sync_index);
  c->lfo_step = rate_step(c->lfo_mode, c->lfo_rate, c->lfo_time, c->lfo_sync, d->rate, c->lfo_step);
  c->cyc_step = rate_step(c->cyc_mode, c->cyc_rate, c->cyc_time, c->cyc_sync, d->rate, c->cyc_step);
  c->glide_k = time_coefficient(d->rate, c->glide_s);
  ms2_prepare(&c->ms2, d->rate);
}

/* The slots a mode allocates, and how many lanes each takes. */
static int32_t slot_lanes(int32_t mode) {
  return mode == MODE_STEREO ? 2 : mode == MODE_UNISON ? 4 : 1;
}

static int32_t slot_count(const le_drift* d) {
  const int32_t per = slot_lanes(d->mode);
  int32_t lanes = d->lanes < d->voice_limit ? d->lanes : d->voice_limit;
  int32_t n = lanes / per;
  return n < 1 ? 1 : n;
}

static void reset_voices(le_drift* d) {
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) block_reset(d, &d->blocks[b]);
  for (int32_t s = 0; s < LE_DRIFT_VOICES; ++s) {
    d->slots[s].note = -1;
    d->slots[s].stamp = d->slots[s].struck = 0;
    d->slots[s].held = d->slots[s].sustained = d->slots[s].fading = 0;
  }
  d->last_slot = 0;
  d->counter = 0;
  d->mono_n = 0;
  d->mono_current = -1;
  d->mono_held = 0;
  d->mono_fading = 0;
  d->glide_on = 0;
  apply_detune(d);
}

/* Whether any lane is in a 1 ms fade (Cut, a steal, the voice limit, or a
 * restart waiting with Reset Oscillator Phase). */
static int any_lane_fading(const le_drift* d) {
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
      if (d->blocks[b].lane[k].env_stage[0] == (float)LE_DRIFT_STAGE_FADE) return 1;
    }
  }
  return 0;
}

/* A Voice Mode change resets the voices (as Live's does) and a Filter Type
 * change rests the low-passes, which would cut a lane in its fade off in
 * one sample: a preset load fades the voices (le_drift_cut) and then sets
 * its values. Both wait until no lane fades, the old mode and filter
 * running the fade out, or for the next note, which starts in the new
 * ones. */
static void apply_held(le_drift* d, int note) {
  const int32_t mode = vi(d, LE_DRIFT_VOICE_MODE);
  const int32_t type = vi(d, LE_DRIFT_FILTER_TYPE);
  if (mode == d->mode && type == d->c.filter_type) return;
  if (!note && any_lane_fading(d)) return;
  d->c.filter_type = type;
  if (mode != d->mode) {
    d->mode = mode;
    reset_voices(d);
    return;
  }
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) lowpass_rest(d, &d->blocks[b].lane[k], type);
  }
}

/* Applies what changed in the stored values, as Live's parameter setters
 * do at a chunk start. */
static void apply_values(le_drift* d) {
  int changed[LE_DRIFT_PARAMS];
  int any = 0;
  for (int32_t p = 0; p < LE_DRIFT_PARAMS; ++p) {
    changed[p] = !d->applied_any || d->values[p] != d->applied[p];
    any |= changed[p];
  }
  if (!any) {
    apply_held(d, 0);
    return;
  }
  const int first = !d->applied_any;
  le_drift_config* c = &d->c;
  c->osc1 = kOsc1Wave[vi(d, LE_DRIFT_OSC1_TYPE)];
  c->shape = map_linear(vf(d, LE_DRIFT_OSC1_SHAPE), 0.0f, 1.0f);
  c->shape_mod = map_linear(vf(d, LE_DRIFT_OSC1_SHAPE_MOD), -1.0f, 1.0f);
  c->shape_src = vi(d, LE_DRIFT_OSC1_SHAPE_MOD_SOURCE);
  c->osc1_ratio = exp2a((float)vi(d, LE_DRIFT_OSC1_TRANSPOSE));
  c->osc2 = kOsc2Wave[vi(d, LE_DRIFT_OSC2_TYPE)];
  c->osc2_transpose = exp2a((float)vi(d, LE_DRIFT_OSC2_TRANSPOSE));
  c->osc2_detune = exp2a(map_bipolar(vf(d, LE_DRIFT_OSC2_DETUNE), -7.0f, 14.0f, 3.0f) / 12.0f);
  c->osc2_ratio = c->osc2_transpose * c->osc2_detune;
  c->on1 = vi(d, LE_DRIFT_OSC1_ON);
  c->on2 = vi(d, LE_DRIFT_OSC2_ON);
  c->on_noise = vi(d, LE_DRIFT_NOISE_ON);
  c->gain1 = map_gain(vf(d, LE_DRIFT_OSC1_GAIN));
  c->gain2 = map_gain(vf(d, LE_DRIFT_OSC2_GAIN));
  /* the noise's gain: its level (0 when switched off) floored at 1e-4,
   * times sqrt(rate / 48000) * 0.25667, as Live's mixer sets it. The
   * floor leaves the noise,
   * which Live seeds from the system, at -92 dB in every patch. */
  {
    const float level = c->on_noise ? map_gain(vf(d, LE_DRIFT_NOISE_GAIN)) : 0.0f;
    const float scale = sqrtf(d->rate / 48000.0f) * f32(0x3e836a84);
    c->gain_noise = scale * fmaxf(level, f32(0x38d1b717));
  }
  /* the voice's output limit falls from 0.34 to 0.27 as the louder
   * oscillator's gain rises from -1.5 to 3 */
  {
    const float m = fmaxf(c->on1 ? c->gain1 : 0.0f, c->on2 ? c->gain2 : 0.0f);
    const float t = (m + 1.5f) / 4.5f;
    c->limit = clampf(t * f32(0x3e8a3d71) + (1.0f - t) * f32(0x3eae147b), f32(0x3e8a3d71), f32(0x3eae147b));
  }
  c->thru1 = vi(d, LE_DRIFT_FILTER_OSC1_THROUGH);
  c->thru2 = vi(d, LE_DRIFT_FILTER_OSC2_THROUGH);
  c->thru_noise = vi(d, LE_DRIFT_FILTER_NOISE_THROUGH);
  if (first) c->filter_type = vi(d, LE_DRIFT_FILTER_TYPE);
  c->lp_hz = map_exp(vf(d, LE_DRIFT_FILTER_FREQ), 20.0f, 20000.0f);
  c->res = map_linear(vf(d, LE_DRIFT_FILTER_RES), 0.0f, 1.01f);
  c->hp_hz = map_exp(vf(d, LE_DRIFT_FILTER_HP_FREQ), 10.0f, 20480.0f);
  c->tracking = map_linear(vf(d, LE_DRIFT_FILTER_TRACKING), 0.0f, 1.0f);
  c->fm_src[0] = vi(d, LE_DRIFT_FILTER_MOD_SOURCE1);
  c->fm_src[1] = vi(d, LE_DRIFT_FILTER_MOD_SOURCE2);
  c->fm_amt[0] = map_bipolar(vf(d, LE_DRIFT_FILTER_MOD_AMOUNT1), -1.0f, 2.0f, AMOUNT_CURVE);
  c->fm_amt[1] = map_bipolar(vf(d, LE_DRIFT_FILTER_MOD_AMOUNT2), -1.0f, 2.0f, AMOUNT_CURVE);
  for (int32_t e = 0; e < 2; ++e) {
    const int32_t base = e == 0 ? LE_DRIFT_ENV1_ATTACK : LE_DRIFT_ENV2_ATTACK;
    c->att_s[e] = map_power(vf(d, base), 0.0f, 60.0f, 5.0f);
    c->dec_s[e] = map_power(vf(d, base + 1), f32(0x3ba3d70a), f32(0x426ffae1), 5.0f);
    c->sustain[e] = map_linear(vf(d, base + 2), 0.0f, 1.0f);
    c->rel_s[e] = map_power(vf(d, base + 3), f32(0x3c23d70a), f32(0x426ff5c3), 5.0f);
  }
  c->cycling = vi(d, LE_DRIFT_ENV2_CYCLING);
  c->cyc_mode = vi(d, LE_DRIFT_CYC_MODE);
  c->cyc_rate = map_rate(vf(d, LE_DRIFT_CYC_RATE));
  c->cyc_ratio = map_linear(vf(d, LE_DRIFT_CYC_RATIO), 0.25f, 16.0f);
  c->cyc_time = map_power(vf(d, LE_DRIFT_CYC_TIME), f32(0x3dcccccd), f32(0x426f999a), f32(0x405ccccd));
  c->cyc_sync_index = vi(d, LE_DRIFT_CYC_SYNCED_RATE);
  c->cyc_mid = map_linear(vf(d, LE_DRIFT_CYC_MIDPOINT), 0.0f, 1.0f);
  c->cyc_hold = map_linear(vf(d, LE_DRIFT_CYC_HOLD), 0.0f, 1.0f);
  c->lfo_mode = vi(d, LE_DRIFT_LFO_MODE);
  c->lfo_shape = vi(d, LE_DRIFT_LFO_SHAPE);
  c->lfo_rate = map_rate(vf(d, LE_DRIFT_LFO_RATE));
  c->lfo_ratio = map_linear(vf(d, LE_DRIFT_LFO_RATIO), 0.25f, 16.0f);
  c->lfo_time = map_power(vf(d, LE_DRIFT_LFO_TIME), f32(0x3dcccccd), f32(0x426f999a), f32(0x405ccccd));
  c->lfo_sync_index = vi(d, LE_DRIFT_LFO_SYNCED_RATE);
  c->lfo_amount = map_linear(vf(d, LE_DRIFT_LFO_AMOUNT), 0.0f, 1.0f);
  c->lfo_mod_src = vi(d, LE_DRIFT_LFO_MOD_SOURCE);
  c->lfo_mod_amount = map_bipolar(vf(d, LE_DRIFT_LFO_MOD_AMOUNT), -1.0f, 2.0f, AMOUNT_CURVE);
  c->lfo_retrigger = vi(d, LE_DRIFT_LFO_RETRIGGER);
  for (int32_t j = 0; j < 2; ++j) {
    c->pm_src[j] = vi(d, LE_DRIFT_PITCH_MOD_SOURCE1 + 2 * j);
    c->pm_amt[j] = map_bipolar(vf(d, LE_DRIFT_PITCH_MOD_AMOUNT1 + 2 * j), -1.0f, 2.0f, AMOUNT_CURVE);
  }
  for (int32_t j = 0; j < 3; ++j) {
    c->mtx_src[j] = vi(d, LE_DRIFT_MATRIX_SOURCE1 + 3 * j);
    c->mtx_tgt[j] = vi(d, LE_DRIFT_MATRIX_TARGET1 + 3 * j);
    c->mtx_amt[j] = map_bipolar(vf(d, LE_DRIFT_MATRIX_AMOUNT1 + 3 * j), -1.0f, 2.0f, AMOUNT_CURVE);
  }
  c->vol_vel = map_linear(vf(d, LE_DRIFT_VOL_VEL), 0.0f, 1.0f);
  c->volume = map_linear(vf(d, LE_DRIFT_VOLUME), 0.0f, 1.0f); /* map_power with k 1 */
  c->transpose_ratio = exp2a((float)vi(d, LE_DRIFT_TRANSPOSE) / 12.0f);
  c->bend_range = (float)vi(d, LE_DRIFT_PITCH_BEND_RANGE) / 12.0f;
  c->reset_phase = vi(d, LE_DRIFT_RESET_OSC_PHASE);
  c->legato = vi(d, LE_DRIFT_LEGATO);
  c->glide_s = map_power(vf(d, LE_DRIFT_GLIDE), 0.0f, 2.0f, 4.0f);
  c->drift_depth = map_linear(vf(d, LE_DRIFT_DRIFT_DEPTH), 0.0f, 1.0f);

  /* HiQuality: Live's device would tick its voices twice per sample below
   * 50 kHz, but the flag that turns the decimator on is set only when the
   * new rate exceeds the rate in force, and Live's renders run at the host
   * rate with it on (no halfband delay, and they null at the host rate).
   * The value is stored without effect. */
  set_rates(d);
  set_mono_depth(d, map_linear(vf(d, LE_DRIFT_MONO_DEPTH), 0.0f, 1.0f));
  d->spread = map_linear(vf(d, LE_DRIFT_STEREO_DEPTH), 0.0f, 1.0f);
  set_unison_depth(d, map_linear(vf(d, LE_DRIFT_UNISON_DEPTH), 0.0f, 1.0f));
  d->lanes = kVoiceLanes[vi(d, LE_DRIFT_VOICE_COUNT)];
  if (first || changed[LE_DRIFT_SERIAL_NUMBER] || changed[LE_DRIFT_DRIFT_DEPTH]) regenerate_drift(d);
  if (first || changed[LE_DRIFT_TRANSPOSE] || changed[LE_DRIFT_PITCH_BEND_RANGE]) set_global_bend(d);
  if (first) {
    d->mode = vi(d, LE_DRIFT_VOICE_MODE);
    reset_voices(d);
  } else if (changed[LE_DRIFT_UNISON_DEPTH]) {
    apply_detune(d);
  }
  memcpy(d->applied, d->values, sizeof d->applied);
  d->applied_any = 1;
  apply_held(d, 0);
}

/* ---- the device ---- */

int32_t le_drift_init(le_drift* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  build_tables();
  memset(d, 0, sizeof(*d));
  d->sample_rate = sample_rate;
  d->rate = (float)sample_rate;
  d->bpm = 120.0f;
  d->voice_limit = LE_DRIFT_VOICES;
  d->lanes = LE_DRIFT_VOICES;
  d->global_bend = 1.0f;
  d->mono_current = -1;
  for (int32_t p = 0; p < LE_DRIFT_PARAMS; ++p) d->values[p] = kParams[p].def;
  d->c.lfo_step = 1.0f / d->rate;
  d->c.cyc_step = 1.0f / d->rate;
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
      le_drift_lane* l = &d->blocks[b].lane[k];
      /* every block starts from the same generator words */
      seed_pair(&l->lfo_x, &l->lfo_y, 1u, k);
      seed_pair(&l->nz_x, &l->nz_y, 2u, k);
      seed_pair(&l->f1_x, &l->f1_y, 3u, k);
      l->lfo_prev = -1.0f;
      l->note_target = l->note_glide = 69.0f;
      l->hz_target = l->hz_glide = 440.0f;
      l->note_inc = f32(0x3c23d70a);
      l->drift1 = l->drift2 = l->drift_cut = l->detune = 1.0f;
      l->note_bend = l->tracking = l->note_gain = 1.0f;
      l->lfo_rate_mod = l->cyc_rate_mod = 1.0f;
      lane_products(d, l);
    }
  }
  return 0;
}

void le_drift_set_values(le_drift* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t p = 0; p < LE_DRIFT_PARAMS; ++p) d->values[p] = le_drift_clamp(p, values[p]);
}

void le_drift_set_tempo(le_drift* d, float bpm) {
  if (d == NULL || !(bpm > 0.0f) || bpm == d->bpm) return;
  d->bpm = bpm;
  if (d->applied_any) set_rates(d);
}

/* ---- slots and notes ---- */

static le_drift_lane* slot_lane(le_drift* d, int32_t slot, int32_t i, le_drift_block** blk) {
  const int32_t lane = slot * slot_lanes(d->mode) + i;
  *blk = &d->blocks[lane / LE_DRIFT_LANES];
  return &(*blk)->lane[lane % LE_DRIFT_LANES];
}

static int slot_busy(le_drift* d, int32_t slot) {
  le_drift_block* blk;
  return lane_busy(slot_lane(d, slot, 0, &blk));
}

static void start_on_lane(le_drift* d, le_drift_block* blk, int32_t k, int32_t note, float vel) {
  if (!block_active(blk)) block_wake(d, blk);
  lane_start(d, blk, k, note, vel);
}

static void slot_release(le_drift* d, int32_t slot) {
  for (int32_t i = 0; i < slot_lanes(d->mode); ++i) {
    le_drift_block* blk;
    lane_release(slot_lane(d, slot, i, &blk));
  }
}

/* Poly, Stereo and Unison: a repeated note reuses its busy slot; else the
 * first free slot from the one allocated last, round robin over the first
 * n; else the oldest allocation. A reuse keeps the slot's place in the
 * steal order (Live stamps a slot only when it allocates one) but counts
 * as the newest strike for le_drift_fade_oldest. Live reuses by note
 * number; here the note must also come from the slot's origin, so another
 * source striking a note already sounding takes a slot of its own, and its
 * release leaves the first source's note held. One source gives a note the
 * same origin at every strike, so it plays as in Live. */
static void slots_note_on(le_drift* d, uint32_t origin, int32_t note, float vel) {
  const int32_t max = LE_DRIFT_VOICES / slot_lanes(d->mode);
  const int32_t n = slot_count(d);
  const uint64_t now = d->start_clock != NULL ? ++*d->start_clock : d->counter++;
  int32_t s = -1;
  for (int32_t i = 0; i < max && s < 0; ++i) {
    if (slot_busy(d, i) && d->slots[i].note == note && d->slots[i].origin == origin) s = i;
  }
  if (s < 0) {
    for (int32_t i = 0; i < n && s < 0; ++i) {
      const int32_t t = (d->last_slot + i) % n;
      if (!slot_busy(d, t)) s = t;
    }
    if (s < 0) {
      s = 0;
      for (int32_t i = 1; i < n; ++i) {
        if (d->slots[i].stamp < d->slots[s].stamp) s = i;
      }
      d->stolen++;
    }
    d->last_slot = s;
    d->slots[s].note = note;
    d->slots[s].stamp = now;
  }
  le_drift_slot* sl = &d->slots[s];
  sl->struck = now;
  sl->sustained = 0;
  sl->held = 1;
  sl->fading = 0;
  sl->origin = origin;
  /* under an engine voice limit below the slot's lanes, only that many
   * of its lanes play */
  const int32_t lanes = slot_lanes(d->mode) < d->voice_limit ? slot_lanes(d->mode) : d->voice_limit;
  for (int32_t i = 0; i < lanes; ++i) {
    le_drift_block* blk;
    le_drift_lane* l = slot_lane(d, s, i, &blk);
    start_on_lane(d, blk, (int32_t)(l - blk->lane), note, vel);
  }
}

static void slots_let_go(le_drift* d, int32_t s) {
  d->slots[s].held = 0;
  if (d->sustain_n > 0) {
    d->slots[s].sustained = 1;
  } else {
    slot_release(d, s);
  }
}

/* Mono: four lanes of block 0 on one note at 0, -12, -12 and -24
 * semitones; the newest held note sounds. */
static const int32_t kMonoTranspose[4] = {0, -12, -12, -24};

static void mono_start(le_drift* d, int32_t note, float vel) {
  le_drift_block* blk = &d->blocks[0];
  /* under an engine voice limit below four, only that many lanes play, as
   * in a slot */
  const int32_t lanes = LE_DRIFT_LANES < d->voice_limit ? LE_DRIFT_LANES : d->voice_limit;
  for (int32_t k = 0; k < lanes; ++k) {
    start_on_lane(d, blk, k, note + kMonoTranspose[k], vel);
  }
  d->mono_current = note;
  d->mono_fading &= ~((1 << lanes) - 1);
  d->mono_struck = d->start_clock != NULL ? ++*d->start_clock : d->counter++;
}

static void mono_release_all(le_drift* d) {
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) lane_release(&d->blocks[0].lane[k]);
}

/* The newest note goes on the stack. A full stack lets go of its oldest
 * entry, so the note sounding is always the newest entry and its release
 * finds it. */
static void mono_note_on(le_drift* d, uint32_t origin, int32_t note, float vel) {
  if (d->mono_n == LE_DRIFT_MONO_STACK) {
    const int32_t n = LE_DRIFT_MONO_STACK - 1;
    memmove(d->mono_note, d->mono_note + 1, sizeof(d->mono_note[0]) * n);
    memmove(d->mono_origin, d->mono_origin + 1, sizeof(d->mono_origin[0]) * n);
    memmove(d->mono_vel, d->mono_vel + 1, sizeof(d->mono_vel[0]) * n);
    d->mono_n = n;
  }
  d->mono_note[d->mono_n] = note;
  d->mono_origin[d->mono_n] = origin;
  d->mono_vel[d->mono_n] = vel;
  d->mono_n++;
  d->glide_on = d->mono_n > 1;
  d->mono_origin_current = origin;
  d->mono_held = 1;
  mono_start(d, note, vel);
}

/* Drops every held note whose origin, masked, equals `value`: all of them
 * first, then one restart or release. The sounding note is the newest
 * entry; when it goes, the newest left starts (last-note priority, as
 * Live's note-off starts the top of its stack), or with none left the
 * lanes release unless sustain holds them. Live drops entries by note
 * number; an origin here is the key that played them, so one source's
 * release leaves another's same note held. */
static void mono_drop(le_drift* d, uint32_t mask, uint32_t value) {
  const int32_t n = d->mono_n;
  if (n == 0) return;
  const int top_dropped = (d->mono_origin[n - 1] & mask) == value;
  int32_t keep = 0;
  for (int32_t i = 0; i < n; ++i) {
    if ((d->mono_origin[i] & mask) == value) continue;
    d->mono_note[keep] = d->mono_note[i];
    d->mono_origin[keep] = d->mono_origin[i];
    d->mono_vel[keep] = d->mono_vel[i];
    keep++;
  }
  d->mono_n = keep;
  if (!top_dropped) return;
  if (keep == 0) {
    d->mono_held = 0;
    if (d->sustain_n == 0) mono_release_all(d);
  } else {
    d->mono_origin_current = d->mono_origin[keep - 1];
    /* another source still holds the sounding note: it plays on */
    if (d->mono_note[keep - 1] != d->mono_current) {
      mono_release_all(d);
      mono_start(d, d->mono_note[keep - 1], d->mono_vel[keep - 1]);
    }
  }
  d->glide_on = keep != 0;
}

static int32_t origin_held(const le_drift* d, uint32_t origin) {
  if (d->mode == MODE_MONO) {
    for (int32_t i = 0; i < d->mono_n; ++i) {
      if (d->mono_origin[i] == origin) return 1;
    }
    return 0;
  }
  for (int32_t s = 0; s < LE_DRIFT_VOICES; ++s) {
    if (d->slots[s].held && d->slots[s].origin == origin) return 1;
  }
  return 0;
}

/* Values set before a note apply before it (as Live applies a buffer's
 * parameters before its MIDI). */
static void apply_pending_values(le_drift* d) { apply_values(d); }

static void note_off_now(le_drift* d, uint32_t origin);

static void note_on_now(le_drift* d, uint32_t origin, int32_t note, float velocity,
                        int chord) {
  apply_pending_values(d);
  apply_held(d, 1);
  if (!chord && origin_held(d, origin)) note_off_now(d, origin);
  const float vel = velocity / 127.0f;
  if (d->mode == MODE_MONO) {
    mono_note_on(d, origin, note, vel);
  } else {
    slots_note_on(d, origin, note, vel);
  }
}

int32_t le_drift_note_on(le_drift* d, uint32_t origin, int32_t note,
                         float velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  note_on_now(d, origin, note, velocity, chord);
  return 0;
}

void le_drift_note_off(le_drift* d, uint32_t origin) {
  if (d == NULL) return;
  note_off_now(d, origin);
}

static void note_off_now(le_drift* d, uint32_t origin) {
  apply_pending_values(d);
  if (d->mode == MODE_MONO) {
    mono_drop(d, 0xffffffffu, origin);
    return;
  }
  for (int32_t s = 0; s < LE_DRIFT_VOICES; ++s) {
    if (d->slots[s].held && d->slots[s].origin == origin) slots_let_go(d, s);
  }
}

static void release_sustained(le_drift* d) {
  if (d->sustain_n > 0) return;
  if (d->mode == MODE_MONO) {
    if (!d->mono_held && d->mono_n == 0) {
      mono_release_all(d);
      d->glide_on = 0;
    }
    return;
  }
  for (int32_t s = 0; s < LE_DRIFT_VOICES; ++s) {
    if (d->slots[s].sustained) {
      d->slots[s].sustained = 0;
      slot_release(d, s);
    }
  }
}

int32_t le_drift_sustain(le_drift* d, uint32_t origin, int on) {
  if (d == NULL) return -1;
  int32_t at = -1;
  for (int32_t i = 0; i < d->sustain_n; ++i) {
    if (d->sustain[i] == origin) at = i;
  }
  if (!on) {
    if (at >= 0) {
      d->sustain[at] = d->sustain[--d->sustain_n];
      release_sustained(d);
    }
    return 0;
  }
  if (at >= 0) return 0;
  if (d->sustain_n >= LE_DRIFT_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  return 0;
}

void le_drift_expression(le_drift* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  const float lo = kind == LE_SYNTH_BEND ? -1.0f : 0.0f;
  value = clampf(value, lo, 1.0f);
  if (kind == LE_SYNTH_BEND) {
    d->bend = value;
    set_global_bend(d);
  } else if (kind == LE_SYNTH_MOD) {
    d->mod = value;
  } else if (kind == LE_SYNTH_SLIDE) {
    d->slide = value; /* from the next note */
  } else if (kind == LE_SYNTH_PRESSURE) {
    d->pressure = value;
    const int32_t n = ramp_length(d);
    for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
      for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) ramp_to(&d->blocks[b].lane[k].pressure, n, value);
    }
  }
}

void le_drift_release_matching(le_drift* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) d->sustain[i] = d->sustain[--d->sustain_n];
  }
  if (d->mode == MODE_MONO) {
    mono_drop(d, mask, value);
  } else {
    for (int32_t s = 0; s < LE_DRIFT_VOICES; ++s) {
      if (d->slots[s].held && (d->slots[s].origin & mask) == value) slots_let_go(d, s);
    }
  }
  release_sustained(d);
}

int32_t le_drift_held(const le_drift* d, uint32_t origin) {
  if (d == NULL) return 0;
  return origin_held(d, origin);
}

/* A voice ends in Live's 1 ms fade. */
static void lane_fade(le_drift_lane* l) {
  if (!lane_busy(l)) return;
  l->gate = 0.0f;
  l->pending = 0;
  l->env_stage[0] = (float)LE_DRIFT_STAGE_FADE;
}

static void slot_fade(le_drift* d, int32_t s) {
  d->slots[s].fading = 1;
  d->slots[s].held = d->slots[s].sustained = 0;
  for (int32_t i = 0; i < slot_lanes(d->mode); ++i) {
    le_drift_block* blk;
    lane_fade(slot_lane(d, s, i, &blk));
  }
}

void le_drift_cut(le_drift* d) {
  if (d == NULL) return;
  if (d->mode == MODE_MONO) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) lane_fade(&d->blocks[0].lane[k]);
    d->mono_fading = (1 << LE_DRIFT_LANES) - 1;
    d->mono_held = 0;
  } else {
    for (int32_t s = 0; s < LE_DRIFT_VOICES / slot_lanes(d->mode); ++s) {
      if (slot_busy(d, s)) slot_fade(d, s);
    }
  }
  d->sustain_n = 0;
  d->mono_n = 0;
  d->glide_on = 0;
  d->bend = d->mod = d->slide = 0.0f;
  set_global_bend(d);
  le_drift_expression(d, LE_SYNTH_PRESSURE, 0.0f);
}

static int32_t slot_sounding_lanes(le_drift* d, int32_t s) {
  int32_t n = 0;
  for (int32_t i = 0; i < slot_lanes(d->mode); ++i) {
    le_drift_block* blk;
    n += lane_busy(slot_lane(d, s, i, &blk));
  }
  return n;
}

static int32_t count_lanes(const le_drift* d, int fading) {
  le_drift* m = (le_drift*)d;
  int32_t n = 0;
  if (d->mode == MODE_MONO) {
    for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) {
      if (((d->mono_fading >> k) & 1) == fading) n += lane_busy(&d->blocks[0].lane[k]);
    }
    return n;
  }
  for (int32_t s = 0; s < LE_DRIFT_VOICES / slot_lanes(d->mode); ++s) {
    if (d->slots[s].fading == fading) n += slot_sounding_lanes(m, s);
  }
  return n;
}

int32_t le_drift_active(const le_drift* d) {
  return d == NULL ? 0 : count_lanes(d, 0);
}

int32_t le_drift_fading(const le_drift* d) {
  return d == NULL ? 0 : count_lanes(d, 1);
}

int32_t le_drift_voices_added(const le_drift* d, int32_t more, int32_t note, float velocity) {
  (void)note;
  (void)velocity;
  if (d->mode == MODE_MONO) {
    return le_voices_added(count_lanes(d, 0) + more, LE_DRIFT_LANES,
                           LE_DRIFT_LANES < d->voice_limit ? LE_DRIFT_LANES : d->voice_limit);
  }
  const int32_t lanes = slot_lanes(d->mode) < d->voice_limit ? slot_lanes(d->mode) : d->voice_limit;
  return le_voices_added(count_lanes(d, 0) + more, lanes, slot_count(d) * lanes);
}

int32_t le_drift_voices_kept(const le_drift* d) {
  return le_drift_active(d);
}

void le_drift_share_clock(le_drift* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

/* Poly, Stereo and Unison: the slot sounding, not fading, struck longest
 * ago (only one let go when `released`), or -1. */
static int32_t oldest_slot(const le_drift* d, int released) {
  le_drift* m = (le_drift*)d;
  int32_t old = -1;
  for (int32_t s = 0; s < LE_DRIFT_VOICES / slot_lanes(d->mode); ++s) {
    if (d->slots[s].fading || !slot_busy(m, s)) continue;
    if (released && d->slots[s].held) continue;
    if (old < 0 || d->slots[s].struck < d->slots[old].struck) old = s;
  }
  return old;
}

uint64_t le_drift_oldest(const le_drift* d, int released) {
  if (d == NULL) return UINT64_MAX;
  if (d->mode == MODE_MONO) {
    if (count_lanes(d, 0) == 0 || (released && d->mono_held)) return UINT64_MAX;
    return d->mono_struck;
  }
  const int32_t s = oldest_slot(d, released);
  return s < 0 ? UINT64_MAX : d->slots[s].struck;
}

int32_t le_drift_fade_oldest(le_drift* d, int released) {
  if (d == NULL) return 0;
  if (d->mode == MODE_MONO) {
    if (released && d->mono_held) return 0;
    /* the highest sounding lane, as a lower limit starts fewer: the note
     * stays held on the lanes left, and ends with lane 0 */
    for (int32_t k = LE_DRIFT_LANES - 1; k >= 0; --k) {
      le_drift_lane* l = &d->blocks[0].lane[k];
      if (((d->mono_fading >> k) & 1) || !lane_busy(l)) continue;
      lane_fade(l);
      d->mono_fading |= 1 << k;
      if (k == 0) {
        d->mono_n = 0;
        d->mono_held = 0;
      }
      d->stolen++;
      return 1;
    }
    return 0;
  }
  const int32_t old = oldest_slot(d, released);
  if (old < 0) return 0;
  const int32_t lanes = slot_sounding_lanes(d, old);
  slot_fade(d, old);
  d->stolen++;
  return lanes;
}

void le_drift_set_voice_limit(le_drift* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_DRIFT_VOICES ? LE_DRIFT_VOICES : limit;
  while (le_drift_active(d) > d->voice_limit) {
    if (!le_drift_fade_oldest(d, 0)) break;
  }
}

/* ---- rendering ---- */

/* Up to a chunk of every voice, summed by the voice mode. */
static void chunk_render(le_drift* d, float* left, float* right, int32_t frames) {
  const tick_set set = tick_settings(d);
  const float g = d->c.volume;
  const le_f4 zero = le_f4_set1(0.0f);
  le_f4 out[LE_DRIFT_CHUNK];
  if (d->mode == MODE_MONO) {
    const le_f4 gain = le_f4_load(d->mono_gain);
    const int32_t n = block_run(d, &set, &d->blocks[0], out, frames);
    for (int32_t i = 0; i < frames; ++i) {
      const le_f4 s = gain * (i < n ? out[i] : zero);
      left[i] = right[i] = ((s[0] + s[1]) + (s[2] + s[3])) * g;
    }
    return;
  }
  le_f4 acc[LE_DRIFT_CHUNK];
  for (int32_t i = 0; i < frames; ++i) acc[i] = zero;
  for (int32_t b = 0; b < LE_DRIFT_BLOCKS; ++b) {
    const int32_t n = block_run(d, &set, &d->blocks[b], out, frames);
    for (int32_t i = 0; i < n; ++i) acc[i] = acc[i] + out[i];
  }
  for (int32_t i = 0; i < frames; ++i) {
    const le_f4 a = acc[i];
    float l = 0.0f, r = 0.0f;
    if (d->mode == MODE_STEREO) {
      const float even = a[0] + a[2];
      const float odd = a[1] + a[3];
      const float mid = (even + odd) * 0.5f;
      const float side = ((even - odd) * 0.5f) * d->spread;
      l = mid + side;
      r = mid - side;
    } else if (d->mode == MODE_UNISON) {
      for (int32_t k = 0; k < 4; ++k) {
        l = l + d->unison_gain[k][0] * a[k];
        r = r + d->unison_gain[k][1] * a[k];
      }
    } else {
      l = r = (a[0] + a[1]) + (a[2] + a[3]);
    }
    left[i] = l * g;
    right[i] = r * g;
  }
}

void le_drift_render(le_drift* d, float* left, float* right, int32_t frames) {
  if (d == NULL) return;
  for (int32_t i = 0; i < frames;) {
    if (d->chunk_left <= 0) {
      apply_values(d);
      d->chunk_left = LE_DRIFT_CHUNK;
    }
    const int32_t n = frames - i < d->chunk_left ? frames - i : d->chunk_left;
    chunk_render(d, &left[i], &right[i], n);
    d->chunk_left -= n;
    i += n;
  }
}
