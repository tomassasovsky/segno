/*
 * collision_voice.c — the Collision device (collision_voice.h).
 *
 * The arithmetic is set operation by operation so that a render nulls
 * against Live's: float throughout, fused multiply-adds written out as fmaf
 * where Live's results need them and nowhere else (the file turns the
 * compiler's contraction off), and a cubic exp2 approximation instead of
 * exp2f.
 */
#include "collision_voice.h"

#include <math.h>
#include <string.h>

#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif
#pragma STDC FP_CONTRACT OFF

#define CL_K127 0x1.020408p-7f /* 1/127 rounded to float */
#define CL_LN2 0.6931471805599453
#define CL_INV_LN2 1.4426950408889634
#define CL_PI_D 3.141592653589793
#define CL_TINY 0x1.e39202p-74f /* 1e-22, an offset against denormals */
/* Fixed settings, rounded to six figures as Live plays them: the
 * resonators' output scale (step 64 of 0.25..4: 1.0109756) and the mallet's
 * volume and noise route factors (step 84 of -3..3: 0.9685038). */
#define CL_AMP 0x1.02cf96p+0f        /* 1.01098 */
#define CL_MALLET_MOD 0x1.efdfc2p-1f /* 0.968504 */

enum { CL_VOICE_FREE = 0 };

/* ---- parameters ---- */

typedef struct cv_param_def {
  float def, lo, hi;
  int integer;
  int raw; /* 1: a matrix amount sent as is, 0: a knob over [lo, hi] */
} cv_param_def;

static cv_param_def res_field(int32_t r, int32_t f) {
  switch (f) {
    case LE_COLLISION_R_ON: return (cv_param_def){r == 0 ? 1.0f : 0.0f, 0.0f, 1.0f, 1, 0};
    case LE_COLLISION_R_TYPE: return (cv_param_def){0.0f, 0.0f, 6.0f, 1, 0};
    case LE_COLLISION_R_QUALITY: return (cv_param_def){2.0f, 0.0f, 3.0f, 1, 0};
    case LE_COLLISION_R_TUNE: return (cv_param_def){0.0f, -48.0f, 48.0f, 1, 0};
    case LE_COLLISION_R_FINE: return (cv_param_def){0.0f, -50.0f, 50.0f, 0, 0};
    case LE_COLLISION_R_TUNE_KEY: return (cv_param_def){1.0f, -2.0f, 2.0f, 0, 1};
    case LE_COLLISION_R_PITCH_ENV:
    case LE_COLLISION_R_MATERIAL:
    case LE_COLLISION_R_BRIGHTNESS:
    case LE_COLLISION_R_INHARMONICS:
    case LE_COLLISION_R_PAN:
    case LE_COLLISION_R_PAN_KEY:
      return (cv_param_def){0.0f, -1.0f, 1.0f, 0, 0};
    case LE_COLLISION_R_PITCH_ENV_VEL:
    case LE_COLLISION_R_DECAY_VEL:
    case LE_COLLISION_R_MATERIAL_VEL:
    case LE_COLLISION_R_RADIUS_VEL:
    case LE_COLLISION_R_INHARMONICS_VEL:
    case LE_COLLISION_R_OPENING_VEL:
      return (cv_param_def){0.0f, -5.0f, 5.0f, 0, 1};
    case LE_COLLISION_R_DECAY_KEY:
    case LE_COLLISION_R_MATERIAL_KEY:
    case LE_COLLISION_R_RADIUS_KEY:
      return (cv_param_def){0.0f, -2.0f, 2.0f, 0, 1};
    case LE_COLLISION_R_PITCH_ENV_TIME:
    case LE_COLLISION_R_RATIO:
    case LE_COLLISION_R_HIT_RANDOM:
      return (cv_param_def){0.0f, 0.0f, 1.0f, 0, 0};
    case LE_COLLISION_R_OFF_DECAY: return (cv_param_def){1.0f, 0.0f, 1.0f, 0, 0};
    case LE_COLLISION_R_VOLUME: return (cv_param_def){0.7071f, 0.0f, 1.0f, 0, 0};
    default: return (cv_param_def){0.5f, 0.0f, 1.0f, 0, 0};
  }
}

static cv_param_def lfo_field(int32_t f) {
  switch (f) {
    case LE_COLLISION_L_ON:
    case LE_COLLISION_L_SYNC:
      return (cv_param_def){0.0f, 0.0f, 1.0f, 1, 0};
    case LE_COLLISION_L_RETRIGGER: return (cv_param_def){1.0f, 0.0f, 1.0f, 1, 0};
    case LE_COLLISION_L_SHAPE: return (cv_param_def){0.0f, 0.0f, 6.0f, 1, 0};
    case LE_COLLISION_L_SYNC_RATE: return (cv_param_def){4.0f, 0.0f, 21.0f, 1, 0};
    case LE_COLLISION_L_RATE_KEY: return (cv_param_def){0.0f, -2.0f, 2.0f, 0, 1};
    case LE_COLLISION_L_PHASE: return (cv_param_def){0.0f, 0.0f, 360.0f, 0, 0};
    case LE_COLLISION_L_DEPTH_VEL:
    case LE_COLLISION_L_AMOUNT1:
    case LE_COLLISION_L_AMOUNT2:
      return (cv_param_def){0.0f, -5.0f, 5.0f, 0, 1};
    case LE_COLLISION_L_TARGET1:
    case LE_COLLISION_L_TARGET2:
      return (cv_param_def){0.0f, 0.0f, 16.0f, 1, 0};
    default: return (cv_param_def){0.5f, 0.0f, 1.0f, 0, 0};
  }
}

static cv_param_def param_def(int32_t p) {
  if (p >= LE_COLLISION_RES1 && p < LE_COLLISION_STRUCTURE) {
    const int32_t i = p - LE_COLLISION_RES1;
    return res_field(i / LE_COLLISION_R_FIELDS, i % LE_COLLISION_R_FIELDS);
  }
  if (p >= LE_COLLISION_LFO1 && p < LE_COLLISION_BEND_RANGE) {
    return lfo_field((p - LE_COLLISION_LFO1) % LE_COLLISION_L_FIELDS);
  }
  switch (p) {
    case LE_COLLISION_MALLET_ON:
    case LE_COLLISION_RETRIGGER:
      return (cv_param_def){1.0f, 0.0f, 1.0f, 1, 0};
    case LE_COLLISION_NOISE_ON:
    case LE_COLLISION_STRUCTURE:
      return (cv_param_def){0.0f, 0.0f, 1.0f, 1, 0};
    case LE_COLLISION_NOISE_FILTER: return (cv_param_def){0.0f, 0.0f, 3.0f, 1, 0};
    case LE_COLLISION_MALLET_VOLUME_VEL:
    case LE_COLLISION_MALLET_STIFFNESS_VEL:
    case LE_COLLISION_MALLET_NOISE_VEL:
    case LE_COLLISION_NOISE_VOLUME_VEL:
    case LE_COLLISION_NOISE_FREQ_ENV:
    case LE_COLLISION_BEND_AMOUNT:
    case LE_COLLISION_WHEEL_AMOUNT1:
    case LE_COLLISION_WHEEL_AMOUNT2:
    case LE_COLLISION_PRESSURE_AMOUNT1:
    case LE_COLLISION_PRESSURE_AMOUNT2:
    case LE_COLLISION_SLIDE_AMOUNT1:
    case LE_COLLISION_SLIDE_AMOUNT2:
      return (cv_param_def){0.0f, -5.0f, 5.0f, 0, 1};
    case LE_COLLISION_NOISE_FREQ_VEL: return (cv_param_def){0.0f, -8.0f, 8.0f, 0, 1};
    case LE_COLLISION_MALLET_VOLUME_KEY:
    case LE_COLLISION_MALLET_STIFFNESS_KEY:
    case LE_COLLISION_MALLET_NOISE_KEY:
    case LE_COLLISION_NOISE_VOLUME_KEY:
    case LE_COLLISION_NOISE_FREQ_KEY:
      return (cv_param_def){0.0f, -2.0f, 2.0f, 0, 1};
    case LE_COLLISION_BEND_RANGE: return (cv_param_def){2.0f, 0.0f, 24.0f, 1, 0};
    case LE_COLLISION_NOTE_BEND_RANGE: return (cv_param_def){48.0f, 0.0f, 48.0f, 1, 0};
    case LE_COLLISION_BEND_TARGET:
    case LE_COLLISION_WHEEL_TARGET1:
    case LE_COLLISION_WHEEL_TARGET2:
    case LE_COLLISION_PRESSURE_TARGET1:
    case LE_COLLISION_PRESSURE_TARGET2:
    case LE_COLLISION_SLIDE_TARGET1:
    case LE_COLLISION_SLIDE_TARGET2:
      return (cv_param_def){0.0f, 0.0f, 17.0f, 1, 0};
    case LE_COLLISION_POLYPHONY: return (cv_param_def){4.0f, 0.0f, 8.0f, 1, 0};
    case LE_COLLISION_VOLUME: return (cv_param_def){0.7071f, 0.0f, 1.0f, 0, 0};
    case LE_COLLISION_NOISE_SUSTAIN: return (cv_param_def){0.0f, 0.0f, 1.0f, 0, 0};
    case LE_COLLISION_NOISE_ATTACK: return (cv_param_def){0.0f, 0.0f, 1.0f, 0, 0};
    default: return (cv_param_def){0.5f, 0.0f, 1.0f, 0, 0};
  }
}

float le_collision_default(int32_t param) {
  if (param < 0 || param >= LE_COLLISION_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_collision_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_COLLISION_PARAMS) return 0.0f;
  const cv_param_def p = param_def(param);
  if (value != value) return p.def;
  if (p.integer) value = roundf(value);
  return value < p.lo ? p.lo : value > p.hi ? p.hi : value;
}


/* ---- arithmetic ---- */

/* 2^x: the fraction's e^(f ln 2) by a cubic, scaled by the integer
 * part. */
static float cl_exp2(float x) {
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

/* Sine and cosine come from one sincos at some sites and from separate
 * sinf and cosf at others; the two can differ in the last bit, so each site
 * keeps its own (and the compiler may not merge them). */
static void cl_sincos(float x, float* s, float* c) {
#if defined(__APPLE__)
  const struct __float2 r = __sincosf_stret(x);
  *s = r.__sinval;
  *c = r.__cosval;
#else
  *s = sinf(x);
  *c = cosf(x);
#endif
}
__attribute__((noinline)) static float cl_sin(float x) { return sinf(x); }
__attribute__((noinline)) static float cl_cos(float x) { return cosf(x); }

/* The random stream: the minimal standard generator (16807 a step,
 * modulo 2^31 - 1), the sequence of the C library's rand() on macOS. */
static int32_t cl_rand(le_collision* d) {
  const int32_t x = (int32_t)d->rng;
  const int32_t hi = x / 127773, lo = x % 127773;
  int32_t y = 16807 * lo - 2836 * hi;
  if (y < 0) y += 0x7fffffff;
  d->rng = (uint32_t)y;
  return y;
}

static void construct_draws(le_collision* d);

/* The stream is seeded as the device is built, then drawn from. */
void le_collision_seed(le_collision* d, uint32_t seed) {
  if (d == NULL) return;
  d->rng = seed == 0 ? 123459876u : seed % 0x7fffffffu;
  construct_draws(d);
}

/* The knob curves on a 0..127 step m: whole steps (the mallet's and the
 * resonators' parameters) or fractional ones (the others). */
static float cl_lin_i(float lo, float hi, int32_t m) {
  const float u = m == 64 ? 0.5f : (float)m * CL_K127;
  return fmaf(hi - lo, u, lo);
}
static float cl_lin_f(float lo, float hi, float m) {
  const float u = m >= 0x1.ffffccp+5f && m < 0x1.00001ap+6f ? 0.5f : m * CL_K127;
  return fmaf(hi - lo, u, lo);
}
static float cl_exp_i(float lo, float hi, int32_t m) {
  const float r = hi / lo, l = logf(r);
  const float u = (expf((float)m * (CL_K127 * l)) - 1.0f) / (r - 1.0f);
  return fmaf(hi - lo, u, lo);
}
static float cl_exp_f(float lo, float hi, float m) {
  const float r = hi / lo, l = logf(r);
  const float u = (expf((m * CL_K127) * l) - 1.0f) / (r - 1.0f);
  return fmaf(hi - lo, u, lo);
}
static float cl_sq_f(float lo, float hi, float m) {
  const float a = m * CL_K127;
  const float u = (int32_t)m == 64 ? 0.25f : a * a;
  return fmaf(hi - lo, u, lo);
}
static float cl_cube_i(float lo, float hi, int32_t m) {
  const float a = (float)m * CL_K127;
  const float u = m == 64 ? 0.125f : (a * a) * a;
  return fmaf(hi - lo, u, lo);
}
static float cl_int_i(float lo, float hi, int32_t m) {
  const int32_t span = (int32_t)(hi - lo);
  if (m > span) m = span;
  const float u = m == 64 ? 0.5f : (float)m * CL_K127;
  return lo + (float)(int32_t)((double)(u * 127.0f) + 0.4);
}

/* A 0..1 knob's step; a bipolar knob's (0 at 64); a position's. */
static float cl_m01(float v) {
  v = v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v;
  return v <= 0.5f ? v * 128.0f : fmaf(v, 126.0f, 1.0f);
}
static float cl_mbi(float v) {
  v = v < -1.0f ? -1.0f : v > 1.0f ? 1.0f : v;
  return v < 0.0f ? fmaf(v, 63.5f, 63.5f) : fmaf(v, 63.0f, 64.0f);
}
static float cl_mpos(float v) { return fmaf(v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v, 31.5f, 64.0f); }

static void cl_ramp_to(le_collision_ramp* r, float target) {
  if (r->cur == target) {
    r->left = 0;
    r->target = target;
    return;
  }
  r->target = target;
  r->step = (target - r->cur) / (float)r->len;
  r->left = r->len;
  if (r->left == 0) r->cur = target;
}
static void cl_ramp_tick(le_collision_ramp* r) {
  if (r->left == 0) return;
  if (--r->left == 0) r->cur = r->target;
  else r->cur = r->cur + r->step;
}

/* ---- the module parameters ---- */

/* The module parameters, from the preset's stored values: first the two
 * values that reach the device converted (a chooser's amount times 1/8 when
 * it targets Res 1 or Res 2 Pitch, Off Decay as 1 - the knob), then the
 * device's links and each module parameter's curve. */
enum {
  P_M_ON = 0, P_M_STRENGTH, P_M_STIFF, P_M_NAMT, P_M_NCOLOR,
  P_N_ON, P_N_VOL, P_N_TYPE, P_N_FREQ, P_N_ENV, P_N_Q, P_N_WIDTH, P_N_ATT, P_N_DEC, P_N_SUS, P_N_REL,
  P_STRUCTURE, P_PB, P_VOICES, P_SMART, P_VOLUME,
  P_RES, /* two blocks of R_* */
  R_ON = 0, R_TYPE, R_QUALITY, R_TUNE, R_FINE, R_PENV, R_PENV_VEL, R_PENV_TIME, R_DECAY, R_OFF, R_TONE, R_RADIUS,
  R_RATIO, R_BRIGHT, R_BLEED, R_INHARM, R_OPENING, R_HIT, R_HIT_ERR, R_LIST_L, R_LIST_R, R_PAN, R_GAIN, R_N,
  P_LFO = P_RES + 2 * R_N, /* two blocks of L_* */
  L_ON = 0, L_WAVE, L_RETRIG, L_SYNC, L_RATE, L_SYNC_RATE, L_PHASE, L_AMOUNT, L_N,
  P_COUNT = P_LFO + 2 * L_N
};

#define PR(r, f) (P_RES + (r) * R_N + (f))
#define PL(l, f) (P_LFO + (l) * L_N + (f))

/* The matrix's columns (destination c is output c + 1). */
enum {
  C_STIFF = 0, C_NOISE_FREQ, C_NOISE_VOL, C_R1_PITCH, C_R1_HIT, C_R1_PAN, C_R1_OPENING, C_R2_INPUT, C_R2_PITCH,
  C_R2_HIT, C_R2_PAN, C_R2_OPENING, C_VOLUME, C_LFO1_RATE, C_LFO1_DEPTH, C_LFO2_RATE, C_LFO2_DEPTH,
  C_M_STRENGTH, C_M_NOISE, C_R1_INHARM = 20, C_R1_DECAY, C_R1_MAT, C_R1_RADIUS, C_R2_INHARM = 25, C_R2_DECAY,
  C_R2_MAT, C_R2_RADIUS
};
/* Its rows (sources). */
enum { S_KEY = 0, S_VEL, S_BEND, S_WHEEL, S_PRESSURE, S_SLIDE, S_LFO1, S_LFO2 };

_Static_assert(P_COUNT <= 96, "le_collision.p holds the module parameters");

/* A chooser's amount is scaled by 1/8 when it targets Res 1 or Res 2
 * Pitch. */
static float host_amount(float target, float amount) {
  const int32_t t = (int32_t)target;
  return t == LE_COLLISION_D_R1_PITCH || t == LE_COLLISION_D_R2_PITCH ? amount * 0.125f : amount;
}

static float clampv(float x, float lo, float hi) { return x < lo ? lo : x > hi ? hi : x; }

/* One chooser row: targets t1, t2 (1..17, 0 none) with amounts a1, a2. */
static void chooser(le_collision* d, int32_t row, float t1, float a1, float t2, float a2) {
  const int32_t i1 = (int32_t)t1, i2 = (int32_t)t2;
  a1 = host_amount(t1, a1);
  a2 = host_amount(t2, a2);
  for (int32_t i = 1; i <= 17; ++i) {
    float c = 0.0f;
    if (i == i1 && i == i2) c = a2 + a1;
    else if (i == i1) c = a1;
    else if (i == i2) c = a2;
    d->cell[row][i - 1] = clampv(c, -10.0f, 10.0f);
  }
}

static void stage(le_collision* d) {
  const float* v = d->values;
  float* p = d->p;
  memset(d->cell, 0, sizeof(d->cell));
  /* the mallet (whole steps) */
  p[P_M_ON] = v[LE_COLLISION_MALLET_ON];
  p[P_M_STRENGTH] = cl_exp_i(0.001f, 1.0f, (int32_t)cl_m01(v[LE_COLLISION_MALLET_VOLUME]));
  p[P_M_STIFF] = cl_exp_i(2.0f, 5000.0f, (int32_t)cl_m01(v[LE_COLLISION_MALLET_STIFFNESS]));
  p[P_M_NAMT] = cl_lin_i(-4.0f, 4.0f, (int32_t)cl_m01(v[LE_COLLISION_MALLET_NOISE]));
  p[P_M_NCOLOR] = cl_exp_i(250.0f, 25000.0f, (int32_t)cl_m01(v[LE_COLLISION_MALLET_NOISE_COLOR]));
  d->cell[S_VEL][C_M_STRENGTH] = v[LE_COLLISION_MALLET_VOLUME_VEL];
  d->cell[S_KEY][C_M_STRENGTH] = v[LE_COLLISION_MALLET_VOLUME_KEY];
  d->cell[S_VEL][C_STIFF] = v[LE_COLLISION_MALLET_STIFFNESS_VEL];
  d->cell[S_KEY][C_STIFF] = v[LE_COLLISION_MALLET_STIFFNESS_KEY];
  d->cell[S_VEL][C_M_NOISE] = v[LE_COLLISION_MALLET_NOISE_VEL];
  d->cell[S_KEY][C_M_NOISE] = v[LE_COLLISION_MALLET_NOISE_KEY];
  /* the noise source (fractional steps) */
  p[P_N_ON] = v[LE_COLLISION_NOISE_ON];
  p[P_N_VOL] = cl_exp_f(0.001f, 1.0f, cl_m01(v[LE_COLLISION_NOISE_VOLUME]));
  p[P_N_TYPE] = v[LE_COLLISION_NOISE_FILTER];
  p[P_N_FREQ] = cl_exp_f(50.0f, 18000.0f, cl_m01(v[LE_COLLISION_NOISE_FREQ]));
  {
    /* Freq < Env: a -10..10 link onto the module's 0..127 scale and back */
    const float m = clampv(((clampv(v[LE_COLLISION_NOISE_FREQ_ENV], -10.0f, 10.0f) + 10.0f) * 127.0f) / 20.0f,
                           0.0f, 127.0f);
    p[P_N_ENV] = fmaf(m, 0x1.42850ap-3f, -10.0f);
  }
  {
    const float q = clampv(v[LE_COLLISION_NOISE_Q], 0.0f, 1.0f);
    const float m = q > 0.5f ? fmaf(q, 126.0f, 1.0f) : q * 127.0f;
    p[P_N_Q] = cl_exp_f(0.2f, 3.0f, m);
    p[P_N_WIDTH] = cl_lin_f(0.5f, 9.0f, m);
  }
  p[P_N_ATT] = cl_exp_f(0.0005f, 20.0f, cl_m01(v[LE_COLLISION_NOISE_ATTACK]));
  p[P_N_DEC] = cl_exp_f(0.002f, 60.0f, cl_m01(v[LE_COLLISION_NOISE_DECAY]));
  p[P_N_SUS] = cl_sq_f(0.0f, 1.0f, cl_m01(v[LE_COLLISION_NOISE_SUSTAIN]));
  p[P_N_REL] = cl_exp_f(0.002f, 60.0f, cl_m01(v[LE_COLLISION_NOISE_RELEASE]));
  d->cell[S_VEL][C_NOISE_VOL] = v[LE_COLLISION_NOISE_VOLUME_VEL];
  d->cell[S_KEY][C_NOISE_VOL] = v[LE_COLLISION_NOISE_VOLUME_KEY];
  d->cell[S_VEL][C_NOISE_FREQ] = v[LE_COLLISION_NOISE_FREQ_VEL];
  d->cell[S_KEY][C_NOISE_FREQ] = v[LE_COLLISION_NOISE_FREQ_KEY];
  /* the resonators */
  static const int32_t kType[7] = {1, 2, 3, 4, 5, 7, 6};
  for (int32_t r = 0; r < 2; ++r) {
    const float* rv = v + LE_COLLISION_RES(r, 0);
    int32_t t = (int32_t)rv[LE_COLLISION_R_TYPE];
    if (r == 1 && t > 5) t = 5; /* resonator 2's link stops at Pipe */
    p[PR(r, R_ON)] = rv[LE_COLLISION_R_ON];
    p[PR(r, R_TYPE)] = (float)kType[t < 0 ? 0 : t > 6 ? 6 : t];
    p[PR(r, R_QUALITY)] = rv[LE_COLLISION_R_QUALITY];
    p[PR(r, R_TUNE)] = cl_int_i(-48.0f, 48.0f, (int32_t)rv[LE_COLLISION_R_TUNE] + 48);
    {
      const float f = clampv(rv[LE_COLLISION_R_FINE], -50.0f, 50.0f);
      p[PR(r, R_FINE)] = cl_lin_f(-0.5f, 0.5f, f == 0.0f ? 64.0f : fmaf(f, 0x1.451eb8p+0f, 63.5f));
    }
    p[PR(r, R_PENV)] = cl_lin_f(-1.0f, 1.0f, cl_mbi(rv[LE_COLLISION_R_PITCH_ENV]));
    p[PR(r, R_PENV_VEL)] = cl_lin_f(-1.0f, 1.0f, cl_mbi(rv[LE_COLLISION_R_PITCH_ENV_VEL]));
    p[PR(r, R_PENV_TIME)] = cl_exp_f(0.001f, 10.0f, cl_m01(rv[LE_COLLISION_R_PITCH_ENV_TIME]));
    p[PR(r, R_DECAY)] = cl_exp_i(0.05f, 35.0f, (int32_t)cl_m01(rv[LE_COLLISION_R_DECAY]));
    /* Live sends Off Decay inverted: 0 keeps the decay [measured] */
    p[PR(r, R_OFF)] = cl_cube_i(0.0f, 1.0f, (int32_t)cl_m01(1.0f - rv[LE_COLLISION_R_OFF_DECAY]));
    p[PR(r, R_TONE)] = cl_lin_i(-1.0f, 1.0f, (int32_t)cl_mbi(rv[LE_COLLISION_R_MATERIAL]));
    {
      const float x = clampv(rv[LE_COLLISION_R_RADIUS], 0.0f, 1.0f), w = 1.0f - x;
      p[PR(r, R_RADIUS)] = cl_exp_i(0.005f, 0.4f, (int32_t)(w <= 0.5f ? w * 127.0f : fmaf(x, -126.0f, 127.0f)));
    }
    p[PR(r, R_RATIO)] = cl_exp_i(1.0f, 20.0f, (int32_t)cl_m01(rv[LE_COLLISION_R_RATIO]));
    p[PR(r, R_BRIGHT)] = cl_lin_i(-1.0f, 1.0f, (int32_t)cl_mbi(rv[LE_COLLISION_R_BRIGHTNESS]));
    p[PR(r, R_BLEED)] = cl_exp_i(0.01f, 1.0f, (int32_t)cl_m01(rv[LE_COLLISION_R_BLEED]));
    p[PR(r, R_INHARM)] = cl_lin_i(-1.0f, 1.0f, (int32_t)cl_mbi(rv[LE_COLLISION_R_INHARMONICS]));
    p[PR(r, R_OPENING)] = cl_lin_i(0.005f, 1.0f, (int32_t)cl_m01(rv[LE_COLLISION_R_OPENING]));
    p[PR(r, R_HIT)] = cl_lin_i(0.05f, 0.95f, (int32_t)cl_mpos(rv[LE_COLLISION_R_HIT]));
    p[PR(r, R_HIT_ERR)] = cl_lin_i(0.0f, 1.0f, (int32_t)cl_m01(rv[LE_COLLISION_R_HIT_RANDOM]));
    p[PR(r, R_LIST_L)] = cl_lin_i(0.01f, 0.99f, (int32_t)cl_mpos(rv[LE_COLLISION_R_LISTEN_L]));
    p[PR(r, R_LIST_R)] = cl_lin_i(0.01f, 0.99f, (int32_t)cl_mpos(rv[LE_COLLISION_R_LISTEN_R]));
    p[PR(r, R_PAN)] = cl_lin_f(-1.0f, 1.0f, cl_mbi(rv[LE_COLLISION_R_PAN]));
    p[PR(r, R_GAIN)] = cl_sq_f(0.0f, 2.0f, cl_m01(rv[LE_COLLISION_R_VOLUME]));
    const int32_t c_pitch = r ? C_R2_PITCH : C_R1_PITCH, c_pan = r ? C_R2_PAN : C_R1_PAN;
    const int32_t c_open = r ? C_R2_OPENING : C_R1_OPENING, c_inh = r ? C_R2_INHARM : C_R1_INHARM;
    const int32_t c_dec = r ? C_R2_DECAY : C_R1_DECAY, c_mat = r ? C_R2_MAT : C_R1_MAT;
    const int32_t c_rad = r ? C_R2_RADIUS : C_R1_RADIUS;
    d->cell[S_KEY][c_pitch] = rv[LE_COLLISION_R_TUNE_KEY];
    d->cell[S_VEL][c_dec] = rv[LE_COLLISION_R_DECAY_VEL];
    d->cell[S_KEY][c_dec] = rv[LE_COLLISION_R_DECAY_KEY];
    d->cell[S_VEL][c_mat] = rv[LE_COLLISION_R_MATERIAL_VEL];
    d->cell[S_KEY][c_mat] = rv[LE_COLLISION_R_MATERIAL_KEY];
    d->cell[S_VEL][c_rad] = rv[LE_COLLISION_R_RADIUS_VEL];
    d->cell[S_KEY][c_rad] = rv[LE_COLLISION_R_RADIUS_KEY];
    d->cell[S_VEL][c_inh] = rv[LE_COLLISION_R_INHARMONICS_VEL];
    d->cell[S_VEL][c_open] = rv[LE_COLLISION_R_OPENING_VEL];
    d->cell[S_KEY][c_pan] = rv[LE_COLLISION_R_PAN_KEY];
  }
  p[P_STRUCTURE] = v[LE_COLLISION_STRUCTURE];
  /* the LFOs (fractional steps) */
  for (int32_t l = 0; l < 2; ++l) {
    const float* lv = v + LE_COLLISION_LFO(l, 0);
    p[PL(l, L_ON)] = lv[LE_COLLISION_L_ON];
    p[PL(l, L_WAVE)] = lv[LE_COLLISION_L_SHAPE];
    p[PL(l, L_RETRIG)] = lv[LE_COLLISION_L_RETRIGGER];
    p[PL(l, L_SYNC)] = lv[LE_COLLISION_L_SYNC];
    p[PL(l, L_RATE)] = cl_exp_f(0.01f, 10.0f, cl_m01(lv[LE_COLLISION_L_RATE]));
    p[PL(l, L_SYNC_RATE)] = lv[LE_COLLISION_L_SYNC_RATE];
    {
      const float ph = clampv(lv[LE_COLLISION_L_PHASE], 0.0f, 360.0f);
      p[PL(l, L_PHASE)] = cl_lin_f(0.0f, 1.0f, ph * 0x1.6c16c2p-9f <= 0.5f ? ph * 0x1.693e94p-2f
                                                                          : fmaf(ph, 0x1.666666p-2f, 1.0f));
    }
    p[PL(l, L_AMOUNT)] = cl_lin_f(0.0f, 1.0f, cl_m01(lv[LE_COLLISION_L_DEPTH]));
    d->cell[S_KEY][l ? C_LFO2_RATE : C_LFO1_RATE] = lv[LE_COLLISION_L_RATE_KEY];
    d->cell[S_VEL][l ? C_LFO2_DEPTH : C_LFO1_DEPTH] = lv[LE_COLLISION_L_DEPTH_VEL];
    chooser(d, l ? S_LFO2 : S_LFO1, lv[LE_COLLISION_L_TARGET1], lv[LE_COLLISION_L_AMOUNT1],
            lv[LE_COLLISION_L_TARGET2], lv[LE_COLLISION_L_AMOUNT2]);
  }
  chooser(d, S_BEND, v[LE_COLLISION_BEND_TARGET], v[LE_COLLISION_BEND_AMOUNT], 0.0f, 0.0f);
  chooser(d, S_WHEEL, v[LE_COLLISION_WHEEL_TARGET1], v[LE_COLLISION_WHEEL_AMOUNT1], v[LE_COLLISION_WHEEL_TARGET2],
          v[LE_COLLISION_WHEEL_AMOUNT2]);
  chooser(d, S_PRESSURE, v[LE_COLLISION_PRESSURE_TARGET1], v[LE_COLLISION_PRESSURE_AMOUNT1],
          v[LE_COLLISION_PRESSURE_TARGET2], v[LE_COLLISION_PRESSURE_AMOUNT2]);
  chooser(d, S_SLIDE, v[LE_COLLISION_SLIDE_TARGET1], v[LE_COLLISION_SLIDE_AMOUNT1], v[LE_COLLISION_SLIDE_TARGET2],
          v[LE_COLLISION_SLIDE_AMOUNT2]);
  p[P_PB] = v[LE_COLLISION_BEND_RANGE] * 0x1.555556p-4f;
  {
    const float n = v[LE_COLLISION_POLYPHONY] > 0.0f ? v[LE_COLLISION_POLYPHONY] + v[LE_COLLISION_POLYPHONY] : 1.0f;
    int32_t c = (int32_t)(n + 0.499f);
    p[P_VOICES] = (float)(c < 1 ? 1 : c > LE_COLLISION_VOICE_SLOTS ? LE_COLLISION_VOICE_SLOTS : c);
  }
  p[P_SMART] = v[LE_COLLISION_RETRIGGER];
  p[P_VOLUME] = cl_sq_f(0.0f, 2.0f, cl_m01(v[LE_COLLISION_VOLUME]));
}

/* ---- the mode tables ---- */

/* The free-free beam's roots of cos b cosh b = 1, the first three to
 * three decimals as Live tunes them. */
static float beam_root(int32_t k) {
  if (k >= 3) return (float)((double)((float)k + 1.5f) * CL_PI_D);
  double b = ((double)k + 1.5) * CL_PI_D;
  for (int32_t it = 0; it < 40; ++it) b -= (cos(b) * cosh(b) - 1.0) / (cos(b) * sinh(b) - sin(b) * cosh(b));
  return (float)(round(b * 1000.0) / 1000.0);
}

/* The marimba's tuned bar: its first five wavenumbers put the partials at
 * 1 : 3.96 : 10.67 : 19.17 : 27.0 of the beam's first root, to four
 * figures [measured]; past them sqrt 2 (k + 3/2) pi. */
static float marimba_root(int32_t k) {
  static const float ratio[5] = {1.0f, 3.96f, 10.67f, 19.17f, 27.0f};
  if (k >= 5) return (float)((double)fmaf((float)k, 0x1.6a0902p+0f, 0x1.0f86c2p+1f) * CL_PI_D);
  const double b = 4.73 * sqrt((double)ratio[k]);
  const double scale = pow(10.0, 3.0 - floor(log10(b)));
  return (float)(round(b * scale) / scale);
}

/* A 1-D type's shapes: sin(j (k + 1) pi / (N | 1)) on N + 2 points. */
static void grid_1d(le_collision_table* t, int32_t n) {
  const int32_t g = n + 2;
  for (int32_t k = 0; k < n; ++k) {
    for (int32_t j = 0; j < g; ++j) {
      t->grid[k * g + j] = sinf((float)((double)(j * (k + 1)) * CL_PI_D * (1.0 / (double)(n | 1))));
    }
  }
  t->n = n;
  t->g = g;
  t->two_d = 0;
}

/* A membrane's or plate's modes: of the grid of m and n, the n lowest, by
 * a stable exchange sort; their shapes sin(m pi i / (G - 1)) sin(n pi j /
 * (G - 1)) on G x G points. */
static void grid_2d(le_collision_table* t, int32_t count, float a, int plate) {
  float ratio[200];
  int32_t mi[200], ni[200];
  int32_t s = (int32_t)sqrt((double)count);
  if ((double)((s + 1) * (s + 1)) == (double)count) s++;
  float x = a * (float)count;
  uint32_t mmax = (uint32_t)sqrtf(x);
  if ((float)((mmax + 1) * (mmax + 1)) == x) mmax++;
  x = (float)count / a;
  uint32_t nmax = (uint32_t)sqrtf(x);
  if ((float)((nmax + 1) * (nmax + 1)) == x) nmax++;
  const int32_t cols = (int32_t)nmax + 1, rows = (int32_t)mmax + 1;
  int32_t total = cols * rows;
  if (total > 200) total = 200;
  const float base = plate ? fmaf(a, a, 1.0f) : sqrtf(fmaf(a, a, 1.0f));
  const float inv = 1.0f / base;
  for (int32_t m = 1; m <= rows; ++m) {
    const float m2 = (float)(m * m);
    for (int32_t q = 1; q <= cols; ++q) {
      const int32_t i = (m - 1) * cols + (q - 1);
      if (i >= total) continue;
      const float y = a * (float)q;
      const float e = fmaf(y, y, m2);
      ratio[i] = (plate ? e : sqrtf(e)) * inv;
      mi[i] = m;
      ni[i] = q;
    }
  }
  for (int32_t len = total; len > 1; --len) {
    float hi = ratio[0];
    for (int32_t i = 0; i + 1 < len; ++i) {
      const float nx = ratio[i + 1];
      if (nx < hi) {
        ratio[i] = nx;
        ratio[i + 1] = hi;
        const int32_t tm = mi[i], tn = ni[i];
        mi[i] = mi[i + 1], ni[i] = ni[i + 1];
        mi[i + 1] = tm, ni[i + 1] = tn;
      } else {
        hi = nx;
      }
    }
  }
  const int32_t g = s + 3;
  const double span = (double)(s + 2);
  for (int32_t k = 0; k < count; ++k) {
    t->ratio[k] = ratio[k];
    for (int32_t i = 0; i < g; ++i) {
      const double sx = sin((double)i * CL_PI_D * (double)mi[k] * (1.0 / span));
      for (int32_t j = 0; j < g; ++j) {
        const double sy = sin((double)j * CL_PI_D * (double)ni[k] * (1.0 / span));
        t->grid[k * g * g + i * g + j] = (float)(sy * sx);
      }
    }
  }
  t->n = count;
  t->g = g;
  t->two_d = 1;
}

static void build_table(le_collision_table* t, int32_t type, int32_t quality, float aspect) {
  static const int32_t kModes[4] = {4, 16, 30, 70};
  const int32_t n = quality >= 0 && quality < 4 ? kModes[quality] : 30;
  t->type = type;
  switch (type) {
    case 1: { /* beam */
      const float b0 = beam_root(0);
      for (int32_t k = 0; k < n; ++k) {
        const float b = beam_root(k);
        t->ratio[k] = (b * b) / (b0 * b0);
      }
      grid_1d(t, n);
      break;
    }
    case 2: { /* marimba */
      const float b0 = marimba_root(0);
      for (int32_t k = 0; k < n; ++k) {
        const float b = marimba_root(k);
        t->ratio[k] = (b * b) / (b0 * b0);
      }
      grid_1d(t, n);
      break;
    }
    case 4: grid_2d(t, n, aspect, 0); break;
    case 5: grid_2d(t, n, aspect, 1); break;
    case 6:
    case 7: t->n = 0; break; /* the waveguides */
    default: /* the string */
      for (int32_t k = 0; k < n; ++k) t->ratio[k] = (float)(k + 1);
      grid_1d(t, n);
      break;
  }
}

/* ---- the segment envelope ---- */

/* Segment i starts from the current level: its level scaled by 2^(its
 * velocity amount x vel), over its time in whole samples; an exponential
 * segment heads for a point 3.14 % past its level so it lands there. */
static void env_start(le_collision_env* e, int32_t i, float vel, float sr) {
  const le_collision_seg* s = &e->seg[i];
  const float level = cl_exp2(s->level_vel * vel) * s->level;
  const float time = cl_exp2(-0.0f) * s->time;
  const int32_t n = (int32_t)(sr * time);
  e->target = level;
  e->linear = !s->exp_;
  if (n < 1) {
    e->left = 0;
    e->y = level;
    return;
  }
  e->left = n;
  if (s->exp_) {
    e->c = 3.490659f / (sr * time);
    e->over = fmaf(level - e->y, 0x1.080968p+0f, e->y);
    e->c1 = e->c + -1.0f;
  } else {
    e->step = (level - e->y) / (float)n;
  }
}

static void env_reset(le_collision_env* e) {
  e->y = e->target = e->step = 0.0f;
  e->left = 0;
  e->linear = 1;
  e->cur = -1;
  e->trig = e->gate = e->gated = 0;
}

/* After a segment ends: the next with any length, or idle past the last. */
static void env_advance(le_collision_env* e, float vel, float sr) {
  int32_t i = e->cur + 1;
  while (i < e->nseg && sr * e->seg[i].time < 1.0f) {
    e->y = e->seg[i].level;
    i++;
  }
  if (i < e->nseg) {
    e->cur = i;
    env_start(e, i, vel, sr);
  } else {
    e->cur = -1;
    e->linear = 1;
    e->y = e->target;
    e->left = 0;
  }
}

/* One sample at gate `gate`: the level before this sample's step. A strike
 * (the trigger, or the gate rising) starts the first segment with any
 * length from the current level (from 0 when idle); the gate falling starts
 * the segment after the sustain one (the last one without a sustain). */
static float env_run(le_collision_env* e, int gate, float vel, float sr) {
  if (e->trig || (gate && !e->gate)) {
    e->trig = 0;
    if (e->cur == -1) {
      e->linear = 1;
      e->y = e->target = 0.0f;
      e->left = 0;
    }
    int32_t i = 0;
    while (i < e->nseg && sr * e->seg[i].time < 1.0f) {
      e->y = e->seg[i].level;
      i++;
    }
    if (i >= e->nseg) i = 0;
    e->cur = i;
    env_start(e, i, vel, sr);
  } else if (!gate && e->gated) {
    const int32_t i = e->sustain >= 0 ? e->sustain + 1 : e->nseg - 1;
    if (i < e->nseg && i != e->cur) {
      e->cur = i;
      env_start(e, i, vel, sr);
    }
  }
  const float y0 = e->y;
  if (e->left < 1) {
    e->y = e->target;
    if (e->cur >= 0 && (!gate || e->sustain != e->cur)) env_advance(e, vel, sr);
  } else {
    e->y = e->linear ? e->y + e->step : fmaf(e->over, e->c, -(e->y * e->c1));
    e->left--;
  }
  e->gate = e->gated = gate;
  return y0;
}

/* ---- the LFOs ---- */

/* A random value in [-1, 1], as the LFO scales rand(). */
static float lfo_random(le_collision* d) {
  const float x = (float)((double)cl_rand(d) * 0x1p-31);
  return (x + x) + -1.0f;
}

/* The synced lengths in whole notes, in the order of Live's menu: its note
 * values from the longest down. */
static float lfo_length(int32_t s) {
  static const float kLen[22] = {8.0f,         6.0f,         4.0f,        3.0f,         2.0f,          1.5f,
                                 1.0f,         0.75f,        0.5f,        0.375f,       1.0f / 3.0f,   0.3125f,
                                 0.25f,        0.1875f,      1.0f / 6.0f, 0.125f,       1.0f / 12.0f,  0.0625f,
                                 1.0f / 24.0f, 0.03125f,     1.0f / 48.0f, 0.015625f};
  return kLen[s < 0 ? 0 : s > 21 ? 21 : s];
}

/* The waveforms at phase x: a quintic sine, then square, triangle, ramps,
 * sample and hold and random ramp. */
static float lfo_shape(int32_t wave, float x, float rnd, float prev) {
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

static void lfo_run(le_collision* d, le_collision_voice* v, int32_t l, int32_t n) {
  le_collision_lfo* o = &v->lfo[l];
  const float* p = d->p;
  if (p[PL(l, L_ON)] < 1.0f) {
    memset(o->out, 0, sizeof(float) * (size_t)n);
    return;
  }
  const float rate_cell = v->dest[l ? C_LFO2_RATE : C_LFO1_RATE];
  const float depth_cell = v->dest[l ? C_LFO2_DEPTH : C_LFO1_DEPTH];
  const float e_depth = cl_exp2(depth_cell), e_rate = cl_exp2(rate_cell);
  const float sr = (float)d->sample_rate;
  const float limit = 10.0f / sr;
  if (p[PL(l, L_SYNC)] >= 1.0f) {
    o->inc = d->bpm / (lfo_length((int32_t)p[PL(l, L_SYNC_RATE)]) * (240.0f * sr));
  }
  const int32_t wave = (int32_t)p[PL(l, L_WAVE)];
  const float factor = wave == 5 ? 2.0f : 1.0f;
  const int retrig = p[PL(l, L_RETRIG)] != 0.0f;
  const int gate = v->gate_cv > 0.5f;
  for (int32_t i = 0; i < n; ++i) {
    if (gate && !o->gate_high && retrig) {
      o->ph = p[PL(l, L_PHASE)];
      o->rnd_prev = o->rnd;
      o->rnd = lfo_random(d);
    }
    o->gate_high = gate;
    float y = (lfo_shape(wave, o->ph, o->rnd, o->rnd_prev) * e_depth) * o->depth.cur;
    if (!(y >= -1.0f)) y = -1.0f;
    else if (y > 1.0f) y = 1.0f;
    o->out[i] = y;
    float inc = fminf(o->inc * e_rate, limit);
    inc = fminf(inc * factor, 0.5f);
    o->ph = inc + o->ph;
    if (o->ph >= 1.0f) {
      o->rnd_prev = o->rnd;
      o->rnd = lfo_random(d);
      while (o->ph >= 1.0f) o->ph -= 1.0f;
    }
    cl_ramp_tick(&o->depth);
  }
}

/* ---- the matrix ---- */

static void matrix_run(const le_collision* d, le_collision_voice* v, const float* src) {
  for (int32_t c = 0; c < LE_COLLISION_MATRIX_OUT; ++c) {
    float out = 0.0f;
    for (int32_t s = 0; s < 8; ++s) {
      const float k = d->cell[s][c];
      if (k != 0.0f) out = fmaf(src[s], k, out);
    }
    v->dest[c] = out;
  }
}

/* ---- the mallet ---- */

static void mallet_colour(le_collision* d, le_collision_voice* v) {
  const float sr = (float)d->sample_rate;
  const float th = fminf((d->p[P_M_NCOLOR] * 0x1.921fb6p+2f) / sr, 0x1.7ef9a2p+1f);
  float s, c;
  cl_sincos(th, &s, &c);
  const float a0 = fmaf(s, 0x1.6db6dcp-1f, 1.0f);
  const float cp = c + 1.0f;
  const float inv = 1.0f / a0;
  v->n_b0 = cp / (a0 + a0);
  v->n_b1 = -cp * inv;
  v->n_b2 = v->n_b0;
  v->n_a1 = (c * -2.0f) * inv;
  v->n_a2 = fmaf(s * -0x1.6db6dcp-1f, inv, inv);
}

/* The mallet's reset as a voice wakes: its noise high-pass at Q 1/2 (the
 * trigger's own Q 0.7 version runs only after the colour moves while the
 * voice sounds), its filters cleared and unlatched. */
static void mallet_reset(le_collision* d, le_collision_voice* v) {
  const float sr = (float)d->sample_rate;
  const float th = fminf((d->p[P_M_NCOLOR] * 0x1.921fb6p+2f) / sr, 0x1.7ef9a2p+1f);
  float s, c;
  cl_sincos(th, &s, &c);
  const float a0 = s + 1.0f, cp = c + 1.0f;
  v->n_b0 = cp / (a0 + a0);
  const float inv = 1.0f / a0;
  v->n_b1 = -cp * inv;
  v->n_b2 = v->n_b0;
  v->n_a1 = (c * -2.0f) * inv;
  v->n_a2 = fmaf(-s, inv, inv);
  v->n_v1 = v->n_v2 = 0.0f;
  v->m_v1 = v->m_v2 = 0.0f;
  v->m_latched = 0;
  v->m_colour = d->p[P_M_NCOLOR];
}

/* The mallet: on the trigger one impulse of the strike's height into a
 * critically damped low-pass at the stiffness, which keeps the pulse's
 * peak whatever the stiffness; the pulse is multiplied by (1 - w) + w x
 * high-passed noise. */
static void mallet_run(le_collision* d, le_collision_voice* v, float* out, int32_t n) {
  const float* p = d->p;
  if (p[P_M_ON] == 0.0f) {
    memset(out, 0, sizeof(float) * (size_t)n);
    return;
  }
  const float sr = (float)d->sample_rate;
  const float trig = v->trig_cv;
  for (int32_t i = 0; i < n; ++i) {
    float x;
    if (v->m_latched || trig <= 0.1f) {
      if (trig < 0.1f) v->m_latched = 0;
      x = CL_TINY;
    } else {
      float f = cl_exp2(0x1.f5ebdap-1f * v->dest[C_STIFF]) * p[P_M_STIFF];
      f = f < 10.0f ? 10.0f : f > 20000.0f ? 20000.0f : f;
      const float th = fminf((f * 0x1.921fb6p+2f) / sr, 0x1.7ef9a2p+1f);
      float s, c;
  cl_sincos(th, &s, &c);
      const float k = sr * 0x1.47ae14p-9f;
      const float num = fmaf(-c, k, k);
      const float s1 = s + 1.0f;
      const float den = (th * 10.0f) * s1;
      v->m_b0 = num / (den + den);
      v->m_b1 = num / den;
      v->m_b2 = v->m_b0;
      v->m_a1 = (c * -2.0f) / s1;
      v->m_a2 = (1.0f - s) / s1;
      if (v->m_colour != p[P_M_NCOLOR]) {
        v->m_colour = p[P_M_NCOLOR];
        mallet_colour(d, v);
      }
      const float w = fmaf(atanf(fmaf(CL_MALLET_MOD, v->dest[C_M_NOISE], p[P_M_NAMT])), 0x1.45f318p-2f, 0.5f);
      v->m_w = (w * w) * w;
      x = cl_exp2(CL_MALLET_MOD * v->dest[C_M_STRENGTH]) * p[P_M_STRENGTH];
      v->m_latched = 1;
    }
    const float t = fmaf(-v->m_a1, v->m_v1, x);
    const float vn = fmaf(-v->m_a2, v->m_v2, t);
    const float pulse = fmaf(v->m_b2, v->m_v2, fmaf(v->m_b1, v->m_v1, v->m_b0 * vn));
    v->m_v2 = v->m_v1;
    v->m_v1 = vn;
    const float r = (float)cl_rand(d);
    const float nt = fmaf(v->n_a2, v->n_v2, v->n_a1 * v->n_v1);
    const float nv = fmaf(r, 0x1p-30f, -1.0f) - nt;
    const float hp = fmaf(v->n_b2, v->n_v2, fmaf(v->n_b1, v->n_v1, v->n_b0 * nv));
    v->n_v2 = v->n_v1;
    v->n_v1 = nv;
    out[i] = fmaf(hp, v->m_w, 1.0f - v->m_w) * pulse;
  }
}

/* ---- the noise source ---- */

/* One biquad's coefficients b0 b1 b2 a0 a1 a2 at w radians a sample. */
static void biquad(float* q, int32_t type, float w, float qq) {
  double wd = (double)w;
  if (wd > 2.8274333133294083) wd = 2.8274333477020264;
  w = (float)fmax(wd, 0.0018849556816844624);
  float q2 = qq * (1.0f + 1.0f);
  if (qq > 100.0f) q2 = 200.0f;
  float s, c;
  cl_sincos(w, &s, &c);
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

/* The filters' coefficients at the cutoff times g, their states cleared. */
static void noise_coeffs(const le_collision* d, le_collision_voice* v) {
  const float* p = d->p;
  const float sr = (float)d->sample_rate;
  const float fc = v->n_g * p[P_N_FREQ];
  const int32_t type = (int32_t)p[P_N_TYPE];
  if (type == 3) {
    const float k = cl_exp2(p[P_N_WIDTH] * 0.5f);
    const float lo = fmaxf(fminf(fc / k, 18000.0f), 50.0f), hi = fmaxf(fminf(k * fc, 18000.0f), 50.0f);
    biquad(v->nfa[0], 0, (hi * 0x1.921fb6p+2f) / sr, 0x1.69fbe8p-1f);
    biquad(v->nfa[1], 1, (lo * 0x1.921fb6p+2f) / sr, 0x1.69fbe8p-1f);
  } else {
    biquad(v->nfa[0], type, (fc * 0x1.921fb6p+2f) / sr, p[P_N_Q]);
  }
  memset(v->nx, 0, sizeof(v->nx));
}

static float biquad_tick(const float* q, float* st, float x, float in) {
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

static void noise_reset(le_collision* d, le_collision_voice* v) {
  env_reset(&v->nenv);
  memset(v->nx, 0, sizeof(v->nx));
  (void)d;
}

/* White noise through the filter, under the ADSR, added to the mallet. */
static void noise_run(le_collision* d, le_collision_voice* v, const float* mallet, float* out, int32_t n) {
  const float* p = d->p;
  if (p[P_N_ON] == 0.0f) {
    memcpy(out, mallet, sizeof(float) * (size_t)n);
    return;
  }
  const float sr = (float)d->sample_rate;
  const int32_t type = (int32_t)p[P_N_TYPE];
  const float env_amt = p[P_N_ENV];
  const float in3 = v->dest[C_NOISE_FREQ], in4 = v->dest[C_NOISE_VOL];
  if (v->trig_cv > 0.5f) v->nenv.trig = 1;
  const int gate = v->gate_cv > 0.5f;
  for (int32_t i = 0; i < n; ++i) {
    const float env = env_run(&v->nenv, gate, 0.0f, sr);
    const float x = fmaf((float)cl_rand(d), 0x1p-30f, -1.0f);
    const int32_t was = v->n_left--;
    if (was <= 0) {
      v->n_left = d->sample_rate / 100;
      /* the update's condition (a route factor or Freq < Env not 0, or the
       * last factor not 1) always holds: the route factor is 1 */
      v->n_g = cl_exp2(in3 * 1.0f);
      v->n_g = v->n_g * cl_exp2(env_amt * env);
      noise_coeffs(d, v);
    }
    float y = biquad_tick(v->nfa[0], v->nx[0], x, x);
    if (type == 3) y = biquad_tick(v->nfa[1], v->nx[1], y, y + CL_TINY);
    float o = y * env;
    if (in4 != 0.0f) o = cl_exp2(in4 * 1.0f) * o;
    out[i] = fmaf(v->n_vol.cur, o, mallet[i]);
    cl_ramp_tick(&v->n_vol);
  }
}

/* ---- the pitch modules ---- */

static void pitch_run(le_collision* d, le_collision_voice* v, int32_t r, float* out, int32_t n) {
  const float* p = d->p;
  const float tune = (p[PR(r, R_FINE)] + p[PR(r, R_TUNE)]) * 0x1.555556p-4f;
  const float in3 = v->dest[r ? C_R2_PITCH : C_R1_PITCH];
  const float amount = p[PR(r, R_PENV)];
  le_collision_env* e = &v->penv[r];
  e->seg[0].level = fabsf(amount);
  e->seg[0].level_vel = p[PR(r, R_PENV_VEL)];
  e->seg[1].time = p[PR(r, R_PENV_TIME)];
  const float sr = (float)d->sample_rate;
  const int gate = v->gate_cv > 0.5f;
  for (int32_t i = 0; i < n; ++i) {
    const float base = (0.0f + tune) + in3;
    if (amount == 0.0f) {
      out[i] = base;
    } else {
      const float y = env_run(e, gate, v->vel, sr);
      out[i] = amount < 0.0f ? base - y : base + y;
    }
  }
}

/* ---- the modal resonators ---- */

static float lerp_shape(const float* g, int32_t i, float f) { return fmaf(g[i + 1] - g[i], f, g[i]); }

/* A 2-D shape at (fx, ix), (fy, iy), bilinearly, halved. */
static float shape_2d(const float* g, int32_t gn, int32_t ix, float fx, int32_t iy, float fy) {
  const int32_t i0 = iy + ix * gn, i1 = iy + gn * (ix + 1);
  const float a = fmaf(g[i1], fx, g[i0] * (1.0f - fx));
  const float b = fmaf(g[i1 + 1], fx, g[i0 + 1] * (1.0f - fx));
  return fmaf(fmaf(b, 0.5f, -(a * 0.5f)), fy, a * 0.5f);
}

/* The listening weights at the ramps' positions. */
static void res_pickups(const le_collision_table* t, le_collision_res* rs) {
  const int32_t n = t->n, gn = t->g;
  const float span = (float)gn + -1.0f;
  float il, ir;
  const float fl = modff(rs->listen[0].cur * span, &il), fr = modff(rs->listen[1].cur * span, &ir);
  if (!t->two_d) {
    for (int32_t k = 0; k < n; ++k) {
      rs->pl[k] = lerp_shape(t->grid + k * gn, (int32_t)il, fl) * 0.5f;
      rs->pr[k] = lerp_shape(t->grid + k * gn, (int32_t)ir, fr) * 0.5f;
    }
    return;
  }
  float iy;
  const float fy = modff(0.44375f * span, &iy);
  for (int32_t k = 0; k < n; ++k) {
    const float* g = t->grid + k * gn * gn;
    rs->pl[k] = shape_2d(g, gn, (int32_t)il, fl, (int32_t)iy, fy);
    rs->pr[k] = shape_2d(g, gn, (int32_t)ir, fr, (int32_t)iy, fy);
  }
}

/* A voice's resonator takes the device's table: its listening positions
 * jump to the knobs and everything is recomputed at the next chance. */
static void res_setup(const le_collision* d, le_collision_res* rs, int32_t r) {
  const le_collision_table* t = &d->table[r];
  rs->dirty = rs->exc_dirty = 1;
  if (t->type >= 6) {
    rs->retune = 1;
    return;
  }
  rs->listen[0].cur = rs->listen[0].target = d->p[PR(r, R_LIST_L)];
  rs->listen[1].cur = rs->listen[1].target = d->p[PR(r, R_LIST_R)];
  rs->listen[0].left = rs->listen[1].left = 0;
  res_pickups(t, rs);
}

/* The strike's hit point: the knob plus the route, held to 0.5..0.72323,
 * then a normal draw (two rand() calls, whatever the error) times 0.2 e^2
 * (that 0.2 is one step above the float nearest 0.2),
 * cut to the distance to the edge it heads for, reflected back off it, and
 * held within 0.02 of the ends. */
static float res_hit(le_collision* d, const le_collision_voice* v, int32_t r) {
  const float* p = d->p;
  const float h0 = fmaf(v->dest[r ? C_R2_HIT : C_R1_HIT], 1.0f, p[PR(r, R_HIT)]);
  float h = h0 > 0x1.724b34p-1f ? 0x1.724b34p-1f : h0;
  if (!(h0 >= 0.5f)) h = 0.5f;
  const float err = p[PR(r, R_HIT_ERR)];
  const float u1 = fmaf(-(float)cl_rand(d), 0x1p-31f, 1.0f);
  const float u2 = fmaf(-(float)cl_rand(d), 0x1p-31f, 1.0f);
  const float lg = logf(u1);
  const float z = cl_cos((float)((double)u2 * 6.283185307179586)) * sqrtf(lg * -2.0f);
  const float s = (err * err) * 0x1.99999cp-3f;
  float x;
  if (z >= 0.0f) {
    x = fmaf(z, s + h <= 1.0f ? s : 1.0f - h, h);
    if (x > 1.0f) x = 2.0f - x;
  } else {
    x = fmaf(z, h - s >= 0.0f ? s : h, h);
    if (x < 0.0f) x = -x;
  }
  return x < 0.02f ? 0.02f : x > 0.98f ? 0.98f : x;
}

static void res_excite(le_collision* d, le_collision_voice* v, int32_t r) {
  const le_collision_table* t = &d->table[r];
  le_collision_res* rs = &v->r[r];
  const int32_t n = t->n, gn = t->g;
  const float x = res_hit(d, v, r);
  if (!t->two_d) {
    float ip;
    const float f = modff(fmaf((float)gn, x, -x), &ip);
    for (int32_t k = 0; k < n; ++k) rs->exc[k] = lerp_shape(t->grid + k * gn, (int32_t)ip, f) * 0.5f;
    return;
  }
  float yv = fmaf(v->dest[r ? C_R2_INHARM : C_R1_INHARM], 0.0f, 0.44375f);
  yv = yv < 0.05f ? 0.05f : yv > 0.95f ? 0.95f : yv;
  float ix, iy;
  const float fx = modff(x * ((float)gn + -1.0f), &ix), fy = modff(yv * ((float)gn + -1.0f), &iy);
  for (int32_t k = 0; k < n; ++k) {
    rs->exc[k] = shape_2d(t->grid + k * gn * gn, gn, (int32_t)ix, fx, (int32_t)iy, fy);
  }
}

/* The modes' and the bleed's coefficients at pitch p (octaves). */
static void res_tune(le_collision* d, le_collision_voice* v, int32_t r, float p, float gate, float in3, int fresh) {
  const float* pp = d->p;
  const le_collision_table* t = &d->table[r];
  le_collision_res* rs = &v->r[r];
  const float sr = (float)d->sample_rate;
  const float amp = CL_AMP, amp_mod = 1.0f, decay_mod = 1.0f;
  const float bright = pp[PR(r, R_BRIGHT)];
  const float T = pp[PR(r, R_DECAY)], off = pp[PR(r, R_OFF)];
  const float dd = v->dest[r ? C_R2_DECAY : C_R1_DECAY];
  if (fresh) {
    const float x = fmaf(v->dest[r ? C_R2_INHARM : C_R1_INHARM], 0.2f, pp[PR(r, R_INHARM)]);
    const float c = (x * x) * x;
    rs->chi = c < -1.0f ? -1.0f : c > 1.0f ? 1.0f : c;
    rs->mat = pp[PR(r, R_TONE)] + v->dest[r ? C_R2_MAT : C_R1_MAT];
  }
  float mat = rs->mat;
  const float inv_sr = 1.0f / sr;
  const float limit = sr * 0x1.4f1a6cp+1f;
  const int32_t prev = rs->used;
  int32_t k = 0;
  int bleed = rs->bleed;
  if (t->n >= 1) {
    const float t_off = fmaf(off, T + -0.05f, 0.05f);
    const float inv_t = 1.0f / T, inv_off = 1.0f / t_off;
    for (; k < t->n; ++k) {
      const float e1 = cl_exp2(p);
      const float rk = t->ratio[k];
      const float lk = (float)((double)logf(rk) * CL_INV_LN2);
      const float base = e1 * (0x1.9af3a6p+10f * rk);
      const float om = base * cl_exp2(rs->chi * lk);
      if (om >= limit) {
        bleed = 0;
        break;
      }
      if (k < prev) {
        const float rho = rs->om[k] / om;
        rs->ratio_last = rho;
        const float s1 = rs->s1[k] * rho;
        rs->s2[k] = (rs->s2[k] - rs->s1[k]) + s1;
        rs->s1[k] = s1;
      } else {
        rs->s1[k] = rs->s2[k] = 0.0f;
      }
      rs->om[k] = om;
      float e;
      if (mat >= 0.0f) {
        mat = fminf(mat, 1.0f);
        e = fmaf(5.0f - lk, mat, -(dd * decay_mod));
      } else {
        mat = fmaxf(mat, -1.0f);
        e = fmaf(-mat, lk, -(dd * decay_mod));
      }
      const float a_on = (cl_exp2(e) * 8.0f) * inv_t;
      const float alpha = gate > 0.1f ? a_on : (a_on * T) * inv_off;
      const float th = om * inv_sr;
      const float kpi = (float)(CL_PI_D / (CL_PI_D - (double)th));
      const float g = (kpi * (cl_sin(th) * alpha)) / om;
      const float den = g + 1.0f;
      const float b = cl_exp2(fmaf(in3, amp_mod, (lk + -2.0f) * bright));
      rs->gain[k] = ((g * amp) * b) / ((alpha + alpha) * den);
      rs->a1[k] = (cl_cos(th) * -2.0f) / den;
      rs->a2[k] = (1.0f - g) / den;
    }
  }
  rs->used = k;
  if (k >= t->n && t->n >= 1) {
    /* the bleed: a heavily damped high-pass resonance at the top mode */
    const float b1 = rs->ratio_last * rs->b1;
    const float b2 = (rs->b2 - rs->b1) + b1;
    rs->b2 = bleed ? b2 : 0.0f;
    rs->b1 = bleed ? b1 : 0.0f;
    const float om = rs->om[k - 1];
    const float lk = (float)((double)logf(t->ratio[k - 1]) * CL_INV_LN2);
    const float th = om * inv_sr;
    const float kpi = (float)(CL_PI_D / (CL_PI_D - (double)th));
    float e;
    if (mat >= 0.0f) e = fmaf(5.0f - lk, fminf(mat, 1.0f), -(dd * decay_mod));
    else e = fmaf(-fmaxf(mat, -1.0f), lk, -(dd * decay_mod));
    float alpha = (cl_exp2(e) * 8.0f) / T;
    if (!(gate > 0.1f)) alpha = (alpha * T) / fmaf(off, T + -0.05f, 0.05f);
    float s, c;
  cl_sincos(th, &s, &c);
    const float g = (((s * 32.0f) * kpi) * alpha) / om;
    const float den = g + 1.0f;
    const float b0 = fmaf(c, 0.5f, 0.5f);
    const float b = cl_exp2(fmaf(in3, amp_mod, (lk + -2.0f) * bright));
    rs->bgain = ((b0 * amp) * b) / (den * om);
    rs->ba1 = (c * -2.0f) / den;
    rs->ba2 = (1.0f - g) / den;
    rs->bleed = 1;
  } else {
    rs->bleed = 0;
  }
  rs->mat = rs->mat; /* the cached material stays unclamped */
}

#define CL_PITCH_HI 0x1.655554p+2f /* MIDI note 127 */
#define CL_MOVED 0x1.b328b6p-11f   /* 0.00083 octave */

static void res_modal_run(le_collision* d, le_collision_voice* v, int32_t r, const float* x, const float* pitch,
                          int32_t n) {
  const le_collision_table* t = &d->table[r];
  le_collision_res* rs = &v->r[r];
  const float gate = v->gate_cv, trig = v->trig_cv;
  int trig_rise = !rs->trig_high && trig > 0.1f;
  const float bleed_amt = d->p[PR(r, R_BLEED)];
  for (int32_t i = 0; i < n; ++i) {
    float p = pitch[i];
    p = p < -5.0f ? -5.0f : p > CL_PITCH_HI ? CL_PITCH_HI : p;
    const int gate_low = gate <= 0.1f;
    const int strike = trig_rise || (rs->in6_low && gate > 0.1f);
    trig_rise = 0;
    const int moved = fabsf(p - rs->tuned) > CL_MOVED;
    if (moved && strike) {
      memset(rs->s1, 0, sizeof(float) * (size_t)t->n);
      memset(rs->s2, 0, sizeof(float) * (size_t)t->n);
    }
    const int tick = rs->grid_left < 1 || strike;
    if (tick) {
      if (rs->pend_grid) {
        res_setup(d, rs, r);
        rs->pend_grid = rs->pend_strike = 0;
      }
    }
    if (strike) {
      if (rs->pend_strike) {
        res_setup(d, rs, r);
        rs->pend_grid = rs->pend_strike = 0;
      }
    }
    if ((rs->gate_low ^ gate_low) || (tick && (moved || rs->dirty))) {
      res_tune(d, v, r, p, gate, pitch[i], strike || rs->dirty);
      rs->dirty = 0;
      rs->tuned = p;
    }
    if (strike || (rs->grid_left < 1 && rs->exc_dirty)) {
      res_excite(d, v, r);
      rs->exc_dirty = 0;
    }
    rs->grid_left = rs->grid_left > 0 ? rs->grid_left - 1 : 199;
    if (rs->pick_left < 1) {
      int moved_l = 0, moved_r = 0;
      if (rs->listen_dirty) {
        cl_ramp_to(&rs->listen[0], d->p[PR(r, R_LIST_L)]);
        cl_ramp_to(&rs->listen[1], d->p[PR(r, R_LIST_R)]);
        rs->listen_dirty = 0;
      }
      if (rs->listen[0].left != 0) {
        cl_ramp_tick(&rs->listen[0]);
        moved_l = 1;
      }
      if (rs->listen[1].left != 0) {
        cl_ramp_tick(&rs->listen[1]);
        moved_r = 1;
      }
      if (moved_l || moved_r) res_pickups(t, rs);
      rs->pick_left = 20;
    }
    /* the modes, two at a time, summed in the order that nulls against
     * Live: the even modes' sums and the odd ones', added, then an odd
     * last mode */
    const int32_t used = rs->used;
    float l0 = 0.0f, l1 = 0.0f, r0 = 0.0f, r1 = 0.0f, sl = 0.0f, sr = 0.0f;
    const float xi = x[i];
    int32_t k = 0;
    if (used > 1) {
      for (; k + 1 < used; k += 2) {
        for (int32_t j = 0; j < 2; ++j) {
          const int32_t q = k + j;
          const float tq = fmaf(rs->s2[q], rs->a2[q], rs->s1[q] * rs->a1[q]);
          const float vq = fmaf(xi, rs->exc[q], CL_TINY) - tq;
          const float yq = (vq - rs->s2[q]) * rs->gain[q];
          if (j == 0) {
            l0 = fmaf(yq, rs->pl[q], l0);
            r0 = fmaf(yq, rs->pr[q], r0);
          } else {
            l1 = fmaf(yq, rs->pl[q], l1);
            r1 = fmaf(yq, rs->pr[q], r1);
          }
          rs->s2[q] = rs->s1[q];
          rs->s1[q] = vq;
        }
      }
      sl = l0 + l1;
      sr = r0 + r1;
    }
    for (; k < used; ++k) {
      const float tq = fmaf(rs->s2[k], rs->a2[k], rs->s1[k] * rs->a1[k]);
      const float vq = fmaf(xi, rs->exc[k], CL_TINY) - tq;
      const float yq = (vq - rs->s2[k]) * rs->gain[k];
      sl = fmaf(yq, rs->pl[k], sl);
      sr = fmaf(yq, rs->pr[k], sr);
      rs->s2[k] = rs->s1[k];
      rs->s1[k] = vq;
    }
    rs->pick_left--;
    if (rs->bleed) {
      const float tb = fmaf(rs->b1, rs->ba1, rs->b2 * rs->ba2);
      const float b1 = rs->b1;
      const float nb = (xi + CL_TINY) - tb;
      const float y = (rs->bgain * bleed_amt) * ((rs->b2 - (b1 + b1)) + nb);
      sl = y + sl;
      sr = y + sr;
      rs->b2 = b1;
      rs->b1 = nb;
    }
    rs->out_l[i] = sl * 3000.0f;
    rs->out_r[i] = sr * 3000.0f;
    rs->gate_low = gate_low;
    rs->in6_low = gate <= 0.1f;
  }
  rs->trig_high = trig > 0.1f;
}

/* ---- the waveguides ---- */

/* The pipe (its far end open: every harmonic) and the tube (the far end's
 * reflection negated: odd harmonics only): two 2048-sample lines read
 * through 5-tap Lagrange windows, the far end a first-order reflection set
 * by the radius and the opening, a loss of e^-4 a round trip per decay
 * time, the input through a 30 Hz high-pass. */
static void res_wave_run(le_collision* d, le_collision_voice* v, int32_t r, const float* x, const float* pitch,
                         int32_t n) {
  const float* pp = d->p;
  le_collision_res* rs = &v->r[r];
  const int pipe = d->table[r].type == 7;
  /* the open end's flag as the block found it: the reflection takes the
   * opening from it, the output its sign from the flag a retune sets now */
  const int open_end = rs->open_end;
  int sign = rs->open_end;
  /* the coefficients' flag stays set for the waveguide once raised: each
   * block's first sample recomputes the far end */
  int dirty = rs->dirty;
  const float sr = (float)d->sample_rate;
  const float gate = v->gate_cv, trig = v->trig_cv;
  const float T = pp[PR(r, R_DECAY)], off = pp[PR(r, R_OFF)];
  const float in7 = v->dest[r ? C_R2_RADIUS : C_R1_RADIUS], in8 = v->dest[r ? C_R2_OPENING : C_R1_OPENING];
  const float in9 = v->dest[r ? C_R2_DECAY : C_R1_DECAY];
  const float hp_b = rs->hp_b, hp_a = rs->hp_a;
  int trig_rise = !rs->trig_high && trig > 0.1f;
  for (int32_t i = 0; i < n; ++i) {
    float p = pitch[i];
    p = p < -5.0f ? -5.0f : p > CL_PITCH_HI ? CL_PITCH_HI : p;
    const int gate_low = gate <= 0.1f;
    const int strike = trig_rise || (rs->in6_low && gate > 0.1f);
    trig_rise = 0;
    if (rs->wg_left < 1 || dirty || strike) {
      /* the far end's reflection */
      if (dirty || strike) rs->radius = pp[PR(r, R_RADIUS)] / cl_exp2(in7);
      float o = 1.0f;
      if (open_end) {
        const float e = cl_exp2(in8) * pp[PR(r, R_OPENING)];
        o = e <= 1.0f ? (e < 0.1f ? 0.1f : e) : 1.0f;
      }
      float k = 344.0f / (sr * rs->radius);
      if ((double)k > 2.8274333133294083) k = 0x1.69e956p+1f;
      const float P = (k + o) * o, M = (k - o) * o;
      const float c = 1.0f / (P + 1.0f);
      rs->ra1 = fmaf(M, c, -c);
      rs->rb0 = fmaf(-P, c, c);
      rs->rb1 = -fmaf(M, c, c);
    }
    if ((fabsf(p - rs->tuned) <= CL_MOVED && !rs->retune) || !(rs->wg_left < 1 || strike)) {
      if (rs->gate_low ^ gate_low) {
        const float e_d = cl_exp2(in9 * 1.0f), e_p = cl_exp2(rs->tuned);
        const float len = gate <= 0.1f ? fmaf(off * (T + -0.05f), 0x1.059eb8p+8f, 0x1.a2978ep+3f) : T * 0x1.059eb8p+8f;
        rs->loss = expf(-4.0f / ((len * e_d) * e_p));
      }
    } else {
      /* a new pitch: the loss, the gain and the delay */
      float len;
      if (gate <= 0.1f) len = fmaf(off * (T + -0.05f), 0x1.059eb8p+8f, 0x1.a2978ep+3f) * cl_exp2(in9 * 1.0f);
      else len = (T * 0x1.059eb8p+8f) * cl_exp2(in9 * 1.0f);
      rs->loss = expf(-4.0f / (len * cl_exp2(p)));
      rs->gain_wg = cl_exp2(fmaf(1.0f, pitch[i], -pitch[i])) * CL_AMP;
      const float dl = sr / (cl_exp2(p) * (pipe ? 523.24f : 1046.48f)) + -0.75f;
      int32_t di = (int32_t)floorf(dl);
      float f = 0.0f;
      if (di < 2) {
        di = 2;
      } else {
        if (di < 2047) f = dl - (float)di;
        if (di > 2046) di = 2046;
      }
      rs->retune = 0;
      sign = pipe;
      const float p15 = f + 1.5f, a = f + 0.5f, h = f + -0.5f, b = f + -1.5f, e = f + -2.5f;
      const float cc = h * e;
      rs->lc[0] = (cc * (0x1.555556p-5f * b)) * a;
      const float m = -p15, c6 = cc * 0x1.555556p-3f;
      rs->lc[1] = c6 * (b * m);
      const float q = p15 * a;
      rs->lc[2] = ((e * b) * 0.25f) * q;
      rs->lc[3] = c6 * (m * a);
      rs->lc[4] = ((b * h) * 0x1.555556p-5f) * q;
      const uint32_t fr = (rs->fw_w - (uint32_t)di) & (LE_COLLISION_LINE - 1);
      const uint32_t br = (rs->bw_w - (uint32_t)di) & (LE_COLLISION_LINE - 1);
      rs->fw_r = fr;
      rs->bw_r = br;
      for (uint32_t j = 0; j < 4; ++j) {
        rs->ft[j] = rs->fw[(fr - j) & (LE_COLLISION_LINE - 1)];
        rs->bt[j] = rs->bw[(br - j) & (LE_COLLISION_LINE - 1)];
      }
      rs->tuned = p;
    }
    dirty = 0;
    rs->fw_w = (rs->fw_w + 1) & (LE_COLLISION_LINE - 1);
    rs->bw_r = (rs->bw_r + 1) & (LE_COLLISION_LINE - 1);
    rs->fw_r = (rs->fw_r + 1) & (LE_COLLISION_LINE - 1);
    /* the backward wave reaching the excitation end */
    rs->bt[4] = rs->bt[3];
    rs->bt[3] = rs->bt[2];
    rs->bt[2] = rs->bt[1];
    rs->bt[1] = rs->bt[0];
    rs->bt[0] = rs->bw[rs->bw_r];
    float back = fmaf(rs->lc[1], rs->bt[1], rs->lc[0] * rs->bt[0]);
    back = fmaf(rs->lc[2], rs->bt[2], back);
    back = fmaf(rs->lc[3], rs->bt[3], back);
    back = fmaf(rs->lc[4], rs->bt[4], back);
    const float h = fmaf(-rs->hp1, hp_a, x[i]);
    rs->fw[rs->fw_w] = fmaf(h - rs->hp1, hp_b, back * -0x1.ff7ceep-1f);
    rs->hp1 = h;
    /* the forward wave reaching the far end */
    rs->ft[4] = rs->ft[3];
    rs->ft[3] = rs->ft[2];
    rs->ft[2] = rs->ft[1];
    rs->ft[1] = rs->ft[0];
    rs->ft[0] = rs->fw[rs->fw_r];
    float fwd = fmaf(rs->lc[1], rs->ft[1], rs->lc[0] * rs->ft[0]);
    rs->wg_left = rs->wg_left > 0 ? rs->wg_left - 1 : 9;
    rs->bw_w = (rs->bw_w + 1) & (LE_COLLISION_LINE - 1);
    fwd = fmaf(rs->lc[2], rs->ft[2], fwd);
    fwd = fmaf(rs->lc[3], rs->ft[3], fwd);
    fwd = fmaf(rs->lc[4], rs->ft[4], fwd);
    const float t0 = fmaf(rs->rb1, rs->rx1, -(rs->ra1 * rs->ry1));
    const float y = fmaf(fwd, rs->rb0, t0);
    rs->rx1 = fwd;
    rs->ry1 = y;
    const float out = sign ? y : -y;
    rs->bw[rs->bw_w] = out * rs->loss;
    rs->out_l[i] = out * rs->gain_wg;
    rs->out_r[i] = out * rs->gain_wg;
    rs->gate_low = gate_low;
    rs->in6_low = gate <= 0.1f;
  }
  rs->trig_high = trig > 0.1f;
  rs->open_end = sign;
}

/* ---- the rest of a voice: the amps, the mixer, resonator 2's input ---- */

/* An amp: its gains ramp over 2 ms to the volume and the balance-law pan,
 * a new target taken only once both ramps have arrived. */
static void amp_run(const le_collision* d, le_collision_voice* v, int32_t r, const float* l, const float* rr,
                    float* ol, float* orr, int32_t n) {
  const float gain = d->p[PR(r, R_GAIN)], pan = d->p[PR(r, R_PAN)];
  const float in3 = v->dest[r ? C_R2_PAN : C_R1_PAN];
  le_collision_ramp* a = v->amp[r];
  v->amp_in3[r] = in3;
  for (int32_t i = 0; i < n; ++i) {
    if (a[0].cur == a[0].target && a[1].cur == a[1].target) {
      float q = pan + in3;
      q = fminf(fmaxf(q, -1.0f), 1.0f);
      if (q == 0.0f) {
        cl_ramp_to(&a[0], gain);
        cl_ramp_to(&a[1], gain);
      } else if (q < 0.0f) {
        cl_ramp_to(&a[0], gain);
        cl_ramp_to(&a[1], fmaf(q, gain, gain));
      } else {
        cl_ramp_to(&a[0], fmaf(-q, gain, gain));
        cl_ramp_to(&a[1], gain);
      }
    }
    ol[i] = a[0].cur * l[i];
    orr[i] = a[1].cur * rr[i];
    cl_ramp_tick(&a[0]);
    cl_ramp_tick(&a[1]);
  }
}

/* Resonator 2's input gain 2^(route), ramped across the block from the
 * last block's (eight samples at a time, the steps summed in that order to
 * null against Live). */
static void in2_run(le_collision_voice* v, const float* x, float* out, int32_t n) {
  const float g = cl_exp2(v->dest[C_R2_INPUT]);
  const float prev = v->in2_g;
  const float step = v->in2_first ? 0.0f : (g - prev) / (float)(uint32_t)n;
  int32_t i = 0;
  if (n >= 8) {
    const int32_t m = n & ~7;
    float acc[4];
    for (int32_t k = 0; k < 4; ++k) acc[k] = fmaf((float)k, step, prev);
    const float s4 = step * 4.0f;
    for (; i < m; i += 8) {
      for (int32_t k = 0; k < 4; ++k) {
        const float v6 = acc[k] + s4;
        out[i + k] = x[i + k] * (acc[k] + step);
        out[i + 4 + k] = x[i + 4 + k] * (v6 + step);
        acc[k] = v6 + s4;
      }
    }
    float s = fmaf(step, (float)m, prev);
    for (; i < n; ++i) {
      s = s + step;
      out[i] = x[i] * s;
    }
  } else {
    float s = prev;
    for (; i < n; ++i) {
      s = s + step;
      out[i] = x[i] * s;
    }
  }
  v->in2_g = g;
}

/* The mixer: both amps' outputs times 2^(Volume route), ramped across the
 * block from the last block's. */
static void mixer_run(le_collision_voice* v, const float* al, const float* ar, const float* bl, const float* br,
                      int32_t n) {
  const float g = cl_exp2(v->dest[C_VOLUME]);
  float step, s;
  if (v->mix_first) {
    v->mix_first = 0;
    step = 0.0f;
    s = g;
  } else {
    step = (g - v->mix_g) / (float)(uint32_t)n;
    s = step + v->mix_g;
  }
  for (int32_t i = 0; i < n; ++i) {
    v->out_l[i] = (bl[i] + al[i]) * s;
    v->out_r[i] = (br[i] + ar[i]) * s;
    s = s + step;
  }
  v->mix_g = g;
}

/* ---- voices ---- */

static int32_t voice_count(const le_collision* d) {
  int32_t n = (int32_t)d->p[P_VOICES];
  if (n > d->voice_limit) n = d->voice_limit;
  return n < 1 ? 1 : n;
}

/* An event from the allocator, taken in order as MidiToCv takes its block's
 * list: a note on sets the note, the velocity and the gate, a note off of
 * the voice's current note lowers the gate. However many events a block
 * brings, none is lost. */
static void voice_event(le_collision_voice* v, int on, int32_t note, int32_t vel) {
  if (on) {
    /* Segno: a note given a voice the engine is fading out takes the
     * voice as a stolen voice is taken; the fade stops */
    v->fade_left = 0;
    v->note = note;
    v->vel = fmaf((float)vel, 0x1.041042p-6f, -0x1.041042p+0f);
    v->held = 1;
    v->has_note = 1;
    v->ev_on = 1;
  } else if (note == v->note) {
    v->held = 0;
  }
}

/* The activity record's countdown: 0.4 s of scanned samples. */
static int32_t quiet_samples(const le_collision* d) { return d->sample_rate * 4 / 10; }

/* The activity record: a note restarts its countdown and wakes it. */
static void voice_wake(le_collision* d, le_collision_voice* v) {
  v->countdown = quiet_samples(d);
  v->active = 1;
}

static void slot_release(le_collision* d, int32_t i) {
  le_collision_slot* s = &d->slot[i];
  voice_event(&d->voices[i], 0, s->note, 0);
  s->held = s->sustained = 0;
  s->stamp = d->stamp++;
  if (d->busy > 0) d->busy--;
}

/* Segno: whether the engine is fading out slot i's voice. */
static int fading(const le_collision* d, int32_t i) { return d->voices[i].fade_left > 0; }

/* A note on through the allocator: Smart (Retrigger on) returns a key to
 * the voice that last played it, else takes the voice released longest,
 * else the oldest note; Round Robin takes the next free voice in turn.
 * Segno: a voice the engine is fading out is not free; a note takes one
 * only when no free voice is left, before it steals a sounding one. */
static void alloc_on(le_collision* d, uint32_t origin, int32_t note, int32_t vel, uint64_t start) {
  const int32_t n = voice_count(d);
  if (n == 1) {
    if (d->mono_active[d->mono_cur]) voice_event(&d->voices[0], 0, d->mono_note[d->mono_cur], 64);
    d->mono_cur = (d->mono_cur + 1) & 15;
    d->mono_active[d->mono_cur] = 1;
    d->mono_note[d->mono_cur] = note;
    voice_event(&d->voices[0], 1, note, vel);
    d->mono_vel = vel;
    voice_wake(d, &d->voices[0]);
    d->slot[0].origin = origin;
    d->slot[0].start = start;
    return;
  }
  int32_t pick = -1;
  if (d->p[P_SMART] >= 1.0f) {
    for (int32_t i = 0; i < n && pick < 0; ++i) {
      if (d->slot[i].note == note && !fading(d, i)) pick = i;
    }
    if (pick < 0 && d->busy < n) {
      for (int32_t i = 0; i < n; ++i) {
        const le_collision_slot* s = &d->slot[i];
        if (!s->held && !s->sustained && !fading(d, i) && (pick < 0 || s->stamp < d->slot[pick].stamp)) pick = i;
      }
    }
    for (int32_t i = 0; i < n && pick < 0; ++i) {
      if (fading(d, i)) pick = i;
    }
    if (pick < 0) {
      for (int32_t i = 0; i < n; ++i) {
        if (pick < 0 || d->slot[i].stamp < d->slot[pick].stamp) pick = i;
      }
    }
  } else {
    for (int32_t k = 0; k < n && pick < 0; ++k) {
      const int32_t i = (d->rr + k) % n;
      if (!d->slot[i].held && !d->slot[i].sustained && !fading(d, i)) pick = i;
    }
    for (int32_t k = 0; k < n && pick < 0; ++k) {
      const int32_t i = (d->rr + k) % n;
      if (fading(d, i)) pick = i;
    }
    for (int32_t k = 0; k < n && pick < 0; ++k) {
      const int32_t i = (d->rr + k) % n;
      if (!d->slot[i].held) pick = i;
    }
    if (pick < 0) pick = d->rr % n;
    d->rr = (pick + 1) % n;
  }
  le_collision_slot* s = &d->slot[pick];
  if (s->held || s->sustained) {
    slot_release(d, pick);
    d->stolen++;
  }
  voice_event(&d->voices[pick], 1, note, vel);
  s->held = 1;
  s->sustained = 0;
  s->stamp = d->stamp++;
  s->start = start;
  s->note = note;
  s->origin = origin;
  d->busy++;
  if (pick < LE_COLLISION_VOICE_SLOTS) voice_wake(d, &d->voices[pick]);
}

/* The keys mono has heard are forgotten (the first slot of its history
 * comes next). */
static void mono_forget(le_collision* d) {
  memset(d->mono_active, 0, sizeof(d->mono_active));
  d->mono_cur = 0;
}

/* A change in the number of voices lets go of every note before the
 * block's events: each held or sustained slot gets its note off, the mono
 * voice its current key's, mono's keys are forgotten and Round Robin starts
 * again from the first voice. */
static void release_all(le_collision* d) {
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    if (d->slot[i].held || d->slot[i].sustained) slot_release(d, i);
  }
  if (d->mono_active[d->mono_cur]) voice_event(&d->voices[0], 0, d->mono_note[d->mono_cur], 64);
  mono_forget(d);
  d->rr = 0;
  d->release_all = 0;
}

/* A note off: `retrig` keeps the voice sounding (the cleaner's off before a
 * repeated key), else the voice is released. */
static void alloc_off(le_collision* d, int32_t note, int retrig) {
  const int32_t n = voice_count(d);
  if (n == 1) {
    if (d->mono_active[d->mono_cur] && d->mono_note[d->mono_cur] == note) {
      voice_event(&d->voices[0], 0, note, 0);
      d->mono_active[d->mono_cur] = 0;
      for (int32_t k = 1; k < 16; ++k) {
        const int32_t j = (d->mono_cur - k) & 15;
        if (d->mono_active[j]) {
          d->mono_cur = j;
          voice_event(&d->voices[0], 1, d->mono_note[j], d->mono_vel);
          voice_wake(d, &d->voices[0]);
          break;
        }
      }
    } else {
      for (int32_t j = 0; j < 16; ++j) {
        if (d->mono_note[j] == note) d->mono_active[j] = 0;
      }
    }
    return;
  }
  for (int32_t i = 0; i < n; ++i) {
    le_collision_slot* s = &d->slot[i];
    if (s->note != note || !(s->held || s->sustained)) continue;
    if (!retrig) {
      slot_release(d, i);
    } else if (s->held) {
      s->held = 0;
      s->sustained = 1;
    }
  }
}

/* The block's note events through the MIDI cleaner (a repeated key is
 * let go first; the pedal holds note offs) into the allocator. Segno: a
 * key belongs to the origin that pressed it last, and another origin's
 * note off leaves it down. */
static void run_events(le_collision* d) {
  if (d->release_all) release_all(d);
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const le_collision_event* e = &d->queue[q];
    const int32_t k = e->note;
    if (e->kind == 1) {
      if (d->down[k] || d->sounding[k]) alloc_off(d, k, 1);
      alloc_on(d, e->origin, k, e->vel, e->start);
      d->down[k] = d->sounding[k] = 1;
      d->down_origin[k] = e->origin;
    } else if (e->kind == 0) {
      if (d->down[k] && d->down_origin[k] == e->origin) {
        d->down[k] = 0;
        if (!d->pedal) {
          d->sounding[k] = 0;
          alloc_off(d, k, 0);
        }
      }
    } else {
      if (!e->vel && d->pedal) {
        for (int32_t j = 0; j < 128; ++j) {
          if (!d->down[j] && d->sounding[j]) {
            d->sounding[j] = 0;
            alloc_off(d, j, 0);
          }
        }
      }
      d->pedal = e->vel != 0;
    }
  }
  d->queue_n = 0;
}

/* MidiToCv: the voice's events once a block (voice_event took them); the
 * trigger fires on a note on unless it fired the block before. */
static void midi_to_cv(le_collision_voice* v) {
  const int on = v->ev_on;
  v->ev_on = 0;
  const int trig = on && !v->last_trig;
  v->trig_cv = (float)trig;
  v->gate_cv = (float)(trig || v->held);
  v->last_trig = trig;
}

/* The voice's sources for the matrix this block. */
static void voice_sources(const le_collision* d, const le_collision_voice* v, float* src) {
  int32_t b = (int32_t)lroundf(d->bend * 8192.0f);
  b = b < -8192 ? -8192 : b > 8191 ? 8191 : b;
  const float bend = (b < 0 ? 0x1p-13f : 0x1.0008p-13f) * (float)b;
  src[S_KEY] = fmaf(d->p[P_PB], bend, (float)(v->note - 60) * 0x1.555556p-4f);
  src[S_VEL] = v->vel;
  src[S_BEND] = bend;
  src[S_WHEEL] = (float)(int32_t)lroundf(d->mod * 127.0f) * CL_K127;
  src[S_PRESSURE] = (float)(int32_t)lroundf(d->pressure * 127.0f) * CL_K127;
  src[S_SLIDE] = 0.0f;
  src[S_LFO1] = v->lfo[0].out[0];
  src[S_LFO2] = v->lfo[1].out[0];
}

/* The decay detector: a leaky average of the resonators' outputs; 0.4 s
 * of quiet samples (four outputs a sample) end the voice. */
static void voice_detect(const le_collision* d, le_collision_voice* v, const float* const* bufs, int32_t n) {
  float s = v->level;
  for (int32_t b = 0; b < 4; ++b) {
    const float* x = bufs[b];
    for (int32_t i = 0; i < n; ++i) {
      s = fmaf(x[i], 0.05f, s * 0.95f);
      if (fabsf(s) >= 0x1.4f8b58p-17f) {
        v->active = 1;
        v->countdown = quiet_samples(d);
        break;
      }
      if (v->countdown >= 1) v->countdown--;
      else v->active = 0;
    }
  }
  v->level = s;
}

static void voice_block(le_collision* d, le_collision_voice* v, int was_active, int32_t n) {
  float mallet[LE_COLLISION_BLOCK_MAX], exc[LE_COLLISION_BLOCK_MAX], pitch[2][LE_COLLISION_BLOCK_MAX];
  float mono[LE_COLLISION_BLOCK_MAX], x2[LE_COLLISION_BLOCK_MAX];
  float al[LE_COLLISION_BLOCK_MAX], ar[LE_COLLISION_BLOCK_MAX], bl[LE_COLLISION_BLOCK_MAX], br[LE_COLLISION_BLOCK_MAX];
  if (!was_active) {
    mallet_reset(d, v);
    noise_reset(d, v);
    v->n_vol.cur = v->n_vol.target;
    v->n_vol.left = 0;
    env_reset(&v->penv[0]);
    env_reset(&v->penv[1]);
    for (int32_t r = 0; r < 2; ++r) {
      for (int32_t c = 0; c < 2; ++c) {
        v->amp[r][c].cur = v->amp[r][c].target;
        v->amp[r][c].left = 0;
      }
    }
  }
  float src[8];
  voice_sources(d, v, src);
  matrix_run(d, v, src);
  mallet_run(d, v, mallet, n);
  noise_run(d, v, mallet, exc, n);
  pitch_run(d, v, 0, pitch[0], n);
  pitch_run(d, v, 1, pitch[1], n);
  for (int32_t r = 0; r < 2; ++r) {
    if (r == 1) {
      /* 1 > 2: resonator 1's outputs summed; 1 + 2: the exciter */
      if (d->p[P_STRUCTURE] == 0.0f) {
        for (int32_t i = 0; i < n; ++i) mono[i] = (v->r[0].out_l[i] + CL_TINY) + v->r[0].out_r[i];
        in2_run(v, mono, x2, n);
      } else {
        in2_run(v, exc, x2, n);
      }
    }
    le_collision_res* rs = &v->r[r];
    if (d->p[PR(r, R_ON)] == 0.0f) {
      memset(rs->out_l, 0, sizeof(float) * (size_t)n);
      memset(rs->out_r, 0, sizeof(float) * (size_t)n);
      continue;
    }
    if (d->table[r].type >= 6) res_wave_run(d, v, r, r ? x2 : exc, pitch[r], n);
    else res_modal_run(d, v, r, r ? x2 : exc, pitch[r], n);
  }
  amp_run(d, v, 0, v->r[0].out_l, v->r[0].out_r, al, ar, n);
  amp_run(d, v, 1, v->r[1].out_l, v->r[1].out_r, bl, br, n);
  mixer_run(v, al, ar, bl, br, n);
  const float* bufs[4] = {v->r[0].out_l, v->r[0].out_r, v->r[1].out_l, v->r[1].out_r};
  voice_detect(d, v, bufs, n);
}

/* A voice that does not run keeps its last block, and the sum adds it
 * every block (a voice that has gone quiet repeats its final block, far
 * below its level). Segno: unless that block holds a value that is not
 * finite, which would hold the whole output at silence until the voice
 * ran again; then the block is cleared. */
static void voice_idle_block(le_collision_voice* v, int32_t n) {
  for (int32_t s = 0; s < n; ++s) {
    if (!isfinite(v->out_l[s]) || !isfinite(v->out_r[s])) {
      memset(v->out_l, 0, sizeof(float) * (size_t)n);
      memset(v->out_r, 0, sizeof(float) * (size_t)n);
      return;
    }
  }
}

static void apply_fades(le_collision* d);
static void end_fades(le_collision* d);

/* One block: the notes, every voice, the voices' sum through the master
 * volume, times 4. */
static void run_block(le_collision* d) {
  const int32_t n = d->block;
  int snap[LE_COLLISION_VOICE_SLOTS];
  int32_t before = 0;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    snap[i] = d->voices[i].active && !(d->woke >> i & 1u);
    before += snap[i];
  }
  d->woke = 0;
  const float ph0[2] = {d->voices[0].lfo[0].ph, d->voices[0].lfo[1].ph};
  d->fifo_faded = 0;
  run_events(d);
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    le_collision_voice* v = &d->voices[i];
    midi_to_cv(v);
    if (i == 0) {
      lfo_run(d, v, 0, n);
      lfo_run(d, v, 1, n);
    }
    if (!v->active) {
      voice_idle_block(v, n);
      continue;
    }
    if (i != 0) {
      if (!snap[i]) {
        for (int32_t l = 0; l < 2; ++l) {
          if (d->p[PL(l, L_RETRIG)] < 1.0f) v->lfo[l].ph = ph0[l];
        }
      }
      lfo_run(d, v, 0, n);
      lfo_run(d, v, 1, n);
    }
    voice_block(d, v, snap[i], n);
  }
  int32_t after = 0;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) after += d->voices[i].active;
  d->can_stop = before == 0 && after == 0;
  apply_fades(d);
  /* the master volume holds the block's starting value; its ramp moves a
   * sample at a time behind it */
  const float g = d->volume.cur;
  for (int32_t s = 0; s < n; ++s) {
    float l = d->voices[0].out_l[s] + CL_TINY, r = d->voices[0].out_r[s] + CL_TINY;
    for (int32_t i = 1; i < LE_COLLISION_VOICE_SLOTS; ++i) {
      l = d->voices[i].out_l[s] + l;
      r = d->voices[i].out_r[s] + r;
    }
    d->fifo_l[s] = (l * g) * 4.0f;
    d->fifo_r[s] = (r * g) * 4.0f;
    cl_ramp_tick(&d->volume);
  }
  d->fifo_left = n;
  end_fades(d);
}

/* ---- the output limiter ---- */

/* The output passes through a peak limiter, as in Live: the voices' sum,
 * with denormals, infinities and NaNs zeroed, is delayed by the look-ahead
 * n (64 samples up to 80 kHz, twice that up to 160 kHz, four times above);
 * the gain falls at once to 1 over the loudest sample of the last n and
 * otherwise recovers as g = r g + (1 - r), r the 5 ms coefficient below a
 * gain of 0.85, the 250 ms one above 0.92 and a blend between; two moving
 * averages of n/2 + 1 samples (summed in double) smooth it; the delayed
 * output times the smoothed gain is held to +-1. */
static void limiter_reset(le_collision_limiter* m, int32_t sample_rate) {
  memset(m, 0, sizeof(*m));
  const float sr = (float)sample_rate;
  const int32_t times = sr > 160000.0f ? 4 : sr > 80000.0f ? 2 : 1;
  m->n = 64 * times < LE_COLLISION_LIMIT_MAX ? 64 * times : LE_COLLISION_LIMIT_MAX;
  const float ms = sr * 0.001f;
  m->fast = expf(-1.0f / (ms * 5.0f));
  m->slow = expf(-1.0f / (ms * 250.0f));
  m->g = 1.0f;
  m->avg_len = m->n / 2 + 1;
  m->avg_scale = 1.0f / (float)m->avg_len;
  for (int32_t a = 0; a < 2; ++a) {
    m->avg_sum[a] = 1.0;
    for (int32_t k = 0; k < m->avg_len; ++k) m->avg[a][k] = m->avg_scale;
  }
  m->idle = 512; /* resting */
}

/* One moving average's step: the new value in, the oldest out. */
static float limiter_average(le_collision_limiter* m, int32_t a, float x) {
  const float v = m->avg_scale * x;
  const int32_t at = m->avg_at[a];
  m->avg_sum[a] = (m->avg_sum[a] + (double)v) - (double)m->avg[a][at];
  m->avg[a][at] = v;
  m->avg_at[a] = at + 1 < m->avg_len ? at + 1 : 0;
  return (float)m->avg_sum[a];
}

static float limiter_clean(float x) { return isfinite(x) && fabsf(x) >= 0x1p-126f ? x : 0.0f; }

static void limiter_tick(le_collision_limiter* m, float* l, float* r) {
  const float x[2] = {limiter_clean(*l), limiter_clean(*r)};
  const float al = fabsf(x[0]), ar = fabsf(x[1]);
  const float p = al < ar ? ar : al;
  /* the loudest of the last n samples */
  const uint32_t t = m->clock++;
  if (m->peak_n > 0 && t - m->peak_t[m->peak_head] >= (uint32_t)m->n) {
    m->peak_head = (m->peak_head + 1) % LE_COLLISION_LIMIT_MAX;
    m->peak_n--;
  }
  while (m->peak_n > 0) {
    const int32_t last = (m->peak_head + m->peak_n - 1) % LE_COLLISION_LIMIT_MAX;
    if (m->peak[last] > p) break;
    m->peak_n--;
  }
  const int32_t at = (m->peak_head + m->peak_n) % LE_COLLISION_LIMIT_MAX;
  m->peak[at] = p;
  m->peak_t[at] = t;
  m->peak_n++;
  const float top = m->peak[m->peak_head];
  const float hold = top > 1.0f ? 1.0f / top : 1.0f;
  float w = (m->g + -0.85f) * 14.285716f;
  w = w < 0.0f ? 0.0f : fminf(w, 1.0f);
  const float rel = fmaf(w, m->slow, m->fast * (1.0f - w));
  const float back = fmaf(m->g, rel, 1.0f - rel);
  m->g = hold < back ? hold : back;
  const float gain = limiter_average(m, 1, limiter_average(m, 0, m->g));
  float* out[2] = {l, r};
  const int32_t len = m->n + 1;
  const int32_t from = m->line_at >= m->n ? m->line_at - m->n : m->line_at - m->n + len;
  for (int32_t c = 0; c < 2; ++c) {
    m->line[c][m->line_at] = x[c];
    const float y = m->line[c][from] * gain;
    *out[c] = y > 1.0f ? 1.0f : y < -1.0f ? -1.0f : y;
  }
  m->line_at = m->line_at + 1 < len ? m->line_at + 1 : 0;
}

/* ---- the device ---- */

/* The draws made as the device is built: 128, then two for each LFO,
 * voice by voice. */
static void construct_draws(le_collision* d) {
  for (int32_t i = 0; i < 128; ++i) (void)cl_rand(d);
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    for (int32_t l = 0; l < 2; ++l) {
      le_collision_lfo* o = &d->voices[i].lfo[l];
      o->rnd_prev = o->rnd = lfo_random(d);
      o->rnd = lfo_random(d);
    }
  }
}

static void voice_init(le_collision* d, le_collision_voice* v) {
  const int32_t sr = d->sample_rate;
  memset(v, 0, sizeof(*v));
  v->note = 0;
  /* the depth's smoother starts a step above 0 before it first runs,
   * whatever the knob */
  for (int32_t l = 0; l < 2; ++l) {
    v->lfo[l].depth.cur = CL_K127;
    v->lfo[l].depth.target = 1.0f;
    v->lfo[l].depth.len = sr / 1000;
  }
  v->n_vol.cur = v->n_vol.target = 0.1f;
  v->n_vol.len = sr / 100;
  v->n_left = sr / 100;
  v->n_g = 1.0f;
  v->m_colour = -1.0f;
  for (int32_t r = 0; r < 2; ++r) {
    le_collision_res* rs = &v->r[r];
    for (int32_t k = 0; k < LE_COLLISION_MODES; ++k) rs->om[k] = 0x1.9af3a4p+10f;
    rs->listen[0].len = rs->listen[1].len = 10;
    rs->listen[0].cur = rs->listen[1].cur = 0.5f;
    rs->in6_low = rs->gate_low = 1;
    rs->retune = 1;
    rs->radius = 0.02f;
    rs->gain_wg = CL_AMP;
    const float t = tanf(0x1.78fdf2p+6f / (float)sr);
    rs->hp_b = 1.0f / (t + 1.0f);
    rs->hp_a = (t + -1.0f) / (t + 1.0f);
    env_reset(&v->penv[r]);
    v->penv[r].nseg = 2;
    v->penv[r].sustain = -1;
    v->penv[r].seg[0] = (le_collision_seg){0, 1.0f, 0.0f, 0.0f};
    v->penv[r].seg[1] = (le_collision_seg){1, 0.0f, 0.5f, 0.0f};
    for (int32_t c = 0; c < 2; ++c) {
      v->amp[r][c].cur = v->amp[r][c].target = 1.0f;
      v->amp[r][c].len = (int32_t)((uint32_t)sr / 500u);
    }
  }
  env_reset(&v->nenv);
  v->nenv.nseg = 3;
  v->nenv.sustain = 1;
  v->mix_g = v->in2_g = 1.0f;
  v->mix_first = v->in2_first = 1;
}

int32_t le_collision_init(le_collision* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0 || sample_rate > 192000) return -1;
  memset(d, 0, sizeof(*d));
  d->sample_rate = sample_rate;
  d->block = (int32_t)(0.001f * (float)sample_rate + 0.5f);
  if (d->block < 1) d->block = 1;
  d->bpm = 120.0f;
  d->voice_limit = LE_COLLISION_VOICE_SLOTS;
  d->stamp = 1;
  d->can_stop = 1;
  d->volume.cur = d->volume.target = 1.0f;
  d->volume.len = sample_rate / 1000;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) voice_init(d, &d->voices[i]);
  le_collision_seed(d, 1);
  for (int32_t p = 0; p < LE_COLLISION_PARAMS; ++p) d->values[p] = le_collision_default(p);
  for (int32_t r = 0; r < 2; ++r) d->table_key[r][0] = -1.0f;
  le_collision_set_values(d, d->values);
  limiter_reset(&d->limiter, sample_rate);
  return 0;
}

int32_t le_collision_buffered(const le_collision* d) { return d == NULL ? 0 : d->fifo_left; }

void le_collision_set_values(le_collision* d, const float* values) {
  if (d == NULL || values == NULL) return;
  float in[LE_COLLISION_PARAMS];
  for (int32_t p = 0; p < LE_COLLISION_PARAMS; ++p) in[p] = le_collision_clamp(p, values[p]);
  memcpy(d->values, in, sizeof(in));
  const float voices_was = d->p[P_VOICES];
  stage(d);
  const float* p = d->p;
  if (p[P_VOICES] != voices_was) {
    d->release_all = 1;
    d->rr = 0;
  }
  const int32_t sr = d->sample_rate;
  for (int32_t r = 0; r < 2; ++r) {
    const float key[3] = {p[PR(r, R_TYPE)], p[PR(r, R_QUALITY)], p[PR(r, R_RATIO)]};
    if (memcmp(key, d->table_key[r], sizeof(key)) != 0) {
      const int type_changed = key[0] != d->table_key[r][0];
      build_table(&d->table[r], (int32_t)key[0], (int32_t)key[1], key[2]);
      memcpy(d->table_key[r], key, sizeof(key));
      for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
        le_collision_res* rs = &d->voices[i].r[r];
        if (type_changed) {
          memset(rs->s1, 0, sizeof(rs->s1));
          memset(rs->s2, 0, sizeof(rs->s2));
          for (int32_t k = 0; k < LE_COLLISION_MODES; ++k) rs->om[k] = 0x1.9af3a4p+10f;
          res_setup(d, rs, r);
        }
        rs->pend_grid = 1;
      }
    }
  }
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    le_collision_voice* v = &d->voices[i];
    for (int32_t r = 0; r < 2; ++r) {
      v->r[r].dirty = v->r[r].exc_dirty = v->r[r].listen_dirty = 1;
    }
    noise_coeffs(d, v);
    cl_ramp_to(&v->n_vol, p[P_N_VOL]);
    /* the amps take the new volume and pan at once, with the pan route
     * they last saw */
    for (int32_t r = 0; r < 2; ++r) {
      const float g = p[PR(r, R_GAIN)];
      const float q = fminf(fmaxf(v->amp_in3[r] + p[PR(r, R_PAN)], -1.0f), 1.0f);
      const float gl = q >= 0.0f ? fmaf(-q, g, g) : g, gr = q >= 0.0f ? g : fmaf(q, g, g);
      v->amp[r][0].cur = v->amp[r][0].target = gl;
      v->amp[r][1].cur = v->amp[r][1].target = gr;
      v->amp[r][0].left = v->amp[r][1].left = 0;
    }
    v->nenv.seg[0] = (le_collision_seg){0, 1.0f, p[P_N_ATT], 0.0f};
    v->nenv.seg[1] = (le_collision_seg){0, p[P_N_SUS], p[P_N_DEC], 0.0f};
    v->nenv.seg[2] = (le_collision_seg){0, 0.0f, p[P_N_REL], 0.0f};
    for (int32_t l = 0; l < 2; ++l) {
      le_collision_lfo* o = &v->lfo[l];
      cl_ramp_to(&o->depth, p[PL(l, L_AMOUNT)]);
      if (p[PL(l, L_SYNC)] < 1.0f) o->inc = p[PL(l, L_RATE)] / (float)sr;
      float ph = (p[PL(l, L_PHASE)] - d->lfo_offset[l]) + o->ph;
      while (ph >= 1.0f) ph -= 1.0f;
      while (ph < 0.0f) ph += 1.0f;
      o->ph = ph;
    }
  }
  for (int32_t l = 0; l < 2; ++l) d->lfo_offset[l] = p[PL(l, L_PHASE)];
  cl_ramp_to(&d->volume, p[P_VOLUME]);
}

void le_collision_set_tempo(le_collision* d, float bpm) {
  if (d != NULL && bpm > 0.0f && bpm == bpm) d->bpm = bpm;
}

/* Segno: a full queue hands its events to the allocator and the voices at
 * once rather than drop one. They still sound from the next block, which
 * starts the voices they woke as voices a note wakes at the block. */
static void queue(le_collision* d, int32_t kind, uint32_t origin, int32_t note, int32_t vel) {
  if (d->queue_n >= LE_COLLISION_QUEUE) {
    uint32_t asleep = 0;
    for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) asleep |= (uint32_t)!d->voices[i].active << i;
    run_events(d);
    for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) d->woke |= asleep & (uint32_t)d->voices[i].active << i;
  }
  d->queue[d->queue_n++] = (le_collision_event){kind, origin, note, vel};
}

/* Which keys are down, and whose, once the waiting events have run (as
 * run_events takes them). */
static void key_holders(const le_collision* d, uint8_t* down, uint32_t* holder) {
  memcpy(down, d->down, 128);
  memcpy(holder, d->down_origin, sizeof(uint32_t) * 128);
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const le_collision_event* e = &d->queue[q];
    if (e->kind == 1) {
      down[e->note] = 1;
      holder[e->note] = e->origin;
    } else if (e->kind == 0 && down[e->note] && holder[e->note] == e->origin) {
      down[e->note] = 0;
    }
  }
}

/* Whether `origin` holds a key once the waiting events have run. */
static int origin_held(const le_collision* d, uint32_t origin) {
  /* the keys of `origin` still down that hold a voice (a stolen voice's
   * key no longer does; a fading one's still does), then the notes
   * waiting for the next block */
  uint8_t down[128];
  memset(down, 0, sizeof(down));
  if (voice_count(d) == 1 && d->mono_active[d->mono_cur]) down[d->mono_note[d->mono_cur]] = 1;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    if (d->slot[i].held) down[d->slot[i].note] = 1;
  }
  for (int32_t k = 0; k < 128; ++k) down[k] = down[k] && d->down[k] && d->down_origin[k] == origin;
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const le_collision_event* e = &d->queue[q];
    if (e->kind == 1) down[e->note] = e->origin == origin;
    else if (e->kind == 0 && e->origin == origin) down[e->note] = 0;
  }
  for (int32_t k = 0; k < 128; ++k) {
    if (down[k]) return 1;
  }
  return 0;
}

int32_t le_collision_note_on(le_collision* d, uint32_t origin, int32_t note, int32_t velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || velocity < 1 || velocity > 127) return -1;
  if (!chord) le_collision_note_off(d, origin);
  queue(d, 1, origin, note, velocity);
  /* queue() always appends, after it hands a full queue on */
  d->queue[d->queue_n - 1].start = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  return 0;
}

/* One note off for each key `origin` still holds once the waiting events
 * have run: the keys down now first, then those its waiting note ons press,
 * in their order. */
void le_collision_note_off(le_collision* d, uint32_t origin) {
  if (d == NULL) return;
  uint8_t down[128];
  uint32_t holder[128];
  int32_t keys[128], n = 0;
  key_holders(d, down, holder);
  for (int32_t k = 0; k < 128; ++k) {
    if (d->down[k] && d->down_origin[k] == origin && down[k] && holder[k] == origin) {
      keys[n++] = k;
      down[k] = 0;
    }
  }
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const int32_t k = d->queue[q].note;
    if (d->queue[q].kind == 1 && d->queue[q].origin == origin && down[k] && holder[k] == origin) {
      keys[n++] = k;
      down[k] = 0;
    }
  }
  for (int32_t i = 0; i < n; ++i) queue(d, 0, origin, keys[i], 0);
}

static void pedal(le_collision* d) {
  const int down = d->sustain_n > 0;
  queue(d, 2, 0, 0, down);
}

int32_t le_collision_sustain(le_collision* d, uint32_t origin, int on) {
  if (d == NULL) return -1;
  int32_t at = -1;
  for (int32_t i = 0; i < d->sustain_n; ++i) {
    if (d->sustain[i] == origin) at = i;
  }
  if (!on) {
    if (at >= 0) {
      d->sustain[at] = d->sustain[--d->sustain_n];
      if (d->sustain_n == 0) pedal(d);
    }
    return 0;
  }
  if (at >= 0) return 0;
  if (d->sustain_n >= LE_COLLISION_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  if (d->sustain_n == 1) pedal(d);
  return 0;
}

void le_collision_expression(le_collision* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  const float lo = kind == LE_SYNTH_BEND ? -1.0f : 0.0f;
  value = clampv(value, lo, 1.0f);
  if (kind == LE_SYNTH_BEND) d->bend = value;
  else if (kind == LE_SYNTH_MOD) d->mod = value;
  else if (kind == LE_SYNTH_PRESSURE) d->pressure = value;
}

void le_collision_release_matching(le_collision* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) {
      d->sustain[i] = d->sustain[--d->sustain_n];
      if (d->sustain_n == 0) pedal(d);
    }
  }
  /* a note off for each key a matching origin holds once the waiting
   * events have run, note ons still waiting included */
  uint8_t down[128];
  uint32_t holder[128];
  key_holders(d, down, holder);
  for (int32_t k = 0; k < 128; ++k) {
    if (down[k] && (holder[k] & mask) == value) queue(d, 0, holder[k], k, 0);
  }
}

int32_t le_collision_held(const le_collision* d, uint32_t origin) {
  return d != NULL && origin_held(d, origin);
}

/* Segno: a voice the engine ends fades over 1 ms, then is silenced. In
 * mono, its keys go with it (without a note off: letting go of the current
 * key must not bring back an earlier one). */
static void voice_fade(le_collision* d, int32_t i) {
  le_collision_voice* v = &d->voices[i];
  if (v->active && v->fade_left == 0) v->fade_left = d->block;
  if (i == 0 && voice_count(d) == 1) mono_forget(d);
}

void le_collision_cut(le_collision* d) {
  if (d == NULL) return;
  d->queue_n = 0;
  d->sustain_n = 0;
  d->pedal = 0;
  memset(d->down, 0, sizeof(d->down));
  memset(d->sounding, 0, sizeof(d->sounding));
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    d->slot[i].held = d->slot[i].sustained = 0;
    d->voices[i].held = 0;
    voice_fade(d, i);
  }
  d->busy = 0;
  mono_forget(d);
  d->bend = d->mod = d->pressure = 0.0f;
}

void le_collision_share_clock(le_collision* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

/* The oldest voice playing and not already fading, by start (only one whose
 * key was let go when `released`), or -1. A key let go while the pedal is
 * down leaves its voice to sustain alone, which counts as let go: a voice
 * is held while its slot holds a note whose key is still down once the
 * waiting events have run. In mono the voice is held while any key is
 * down (its slot keeps only the note's origin and start). */
static int32_t oldest_playing(const le_collision* d, int released) {
  const int mono = voice_count(d) == 1;
  uint8_t down[128];
  uint32_t holder[128];
  int any = 0;
  if (released) {
    key_holders(d, down, holder);
    for (int32_t k = 0; k < 128; ++k) any |= down[k];
  }
  int32_t old = -1;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    if (!d->voices[i].active || d->voices[i].fade_left != 0) continue;
    if (released && (mono && i == 0 ? any : d->slot[i].held && down[d->slot[i].note])) continue;
    if (old < 0 || d->slot[i].start < d->slot[old].start) old = i;
  }
  return old;
}

uint64_t le_collision_oldest(const le_collision* d, int released) {
  if (d == NULL) return UINT64_MAX;
  const int32_t i = oldest_playing(d, released);
  return i < 0 ? UINT64_MAX : d->slot[i].start;
}

int32_t le_collision_fade_oldest(le_collision* d, int released) {
  if (d == NULL) return 0;
  const int32_t old = oldest_playing(d, released);
  if (old < 0) return 0;
  if (d->slot[old].held || d->slot[old].sustained) {
    d->slot[old].held = d->slot[old].sustained = 0;
    if (d->busy > 0) d->busy--;
  }
  voice_fade(d, old);
  d->stolen++;
  return 1;
}

/* Segno: a limit that changes the number of voices lets go of every note,
 * as a Polyphony change does. */
void le_collision_set_voice_limit(le_collision* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  const int32_t count_was = voice_count(d);
  d->voice_limit = limit > LE_COLLISION_VOICE_SLOTS ? LE_COLLISION_VOICE_SLOTS : limit;
  if (voice_count(d) != count_was) {
    d->release_all = 1;
    d->rr = 0;
  }
  int32_t n = 0;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) n += d->voices[i].active && d->voices[i].fade_left == 0;
  while (n-- > d->voice_limit) {
    if (!le_collision_fade_oldest(d, 0)) break;
  }
}

/* Segno: a voice whose fade has run out goes quiet as a voice that has
 * decayed does. What it sounds is cleared (the exciters', resonators' and
 * envelopes' states, its gate and its output, and the gate its LFOs last
 * saw, so the next note retriggers them) and what the parameters set is
 * kept, so the next note wakes it as any quiet voice. */
static void voice_silence(le_collision_voice* v) {
  v->active = 0;
  v->countdown = 0;
  v->level = 0.0f;
  v->held = v->last_trig = 0;
  v->trig_cv = v->gate_cv = 0.0f;
  v->lfo[0].gate_high = v->lfo[1].gate_high = 0;
  v->m_v1 = v->m_v2 = v->n_v1 = v->n_v2 = 0.0f;
  v->m_latched = 0;
  memset(v->nx, 0, sizeof(v->nx));
  env_reset(&v->nenv);
  for (int32_t r = 0; r < 2; ++r) {
    le_collision_res* rs = &v->r[r];
    env_reset(&v->penv[r]);
    memset(rs->s1, 0, sizeof(rs->s1));
    memset(rs->s2, 0, sizeof(rs->s2));
    rs->b1 = rs->b2 = 0.0f;
    memset(rs->fw, 0, sizeof(rs->fw));
    memset(rs->bw, 0, sizeof(rs->bw));
    memset(rs->ft, 0, sizeof(rs->ft));
    memset(rs->bt, 0, sizeof(rs->bt));
    rs->rx1 = rs->ry1 = rs->hp1 = 0.0f;
    rs->gate_low = rs->in6_low = 1;
    rs->trig_high = 0;
    memset(rs->out_l, 0, sizeof(rs->out_l));
    memset(rs->out_r, 0, sizeof(rs->out_r));
  }
  memset(v->out_l, 0, sizeof(v->out_l));
  memset(v->out_r, 0, sizeof(v->out_r));
  v->fade_left = 0;
}

/* The fades the engine asked for: each fading voice's block scaled down
 * toward 0 before the voices are summed (whether or not the voice stopped
 * in it). */
static void apply_fades(le_collision* d) {
  const float step = 1.0f / (float)d->block;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    le_collision_voice* v = &d->voices[i];
    if (v->fade_left <= 0) continue;
    for (int32_t s = 0; s < d->block; ++s) {
      const float g = (float)(v->fade_left - s > 0 ? v->fade_left - s : 0) * step;
      v->out_l[s] *= g;
      v->out_r[s] *= g;
    }
  }
}

/* Once the faded block is summed, a voice whose fade has run its course
 * is reset. */
static void end_fades(le_collision* d) {
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    le_collision_voice* v = &d->voices[i];
    if (v->fade_left <= 0) continue;
    v->fade_left -= d->block;
    if (v->fade_left <= 0) {
      d->fifo_faded = 1;
      voice_silence(v);
    }
  }
}

/* The voices run while one sounds, notes wait or the last block still
 * sounded. */
static int voices_awake(const le_collision* d) {
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    if (d->voices[i].active) return 1;
  }
  return d->queue_n > 0 || !d->can_stop;
}

/* A call that ends with the voices stopped hands out silence, as Live's
 * renders are silent from the block in which its voices stop. From then
 * the limiter runs on silence until a call starts with 512 samples of it
 * behind, and the device rests (silent, its state held) until a note wakes
 * the voices. */
static void limiter_silence(le_collision_limiter* m, float* left, float* right, int32_t frames) {
  const int run = m->idle < 512;
  if (run) m->idle += frames;
  for (int32_t s = 0; s < frames; ++s) {
    left[s] = right[s] = 0.0f;
    if (run) limiter_tick(m, left + s, right + s);
  }
}

void le_collision_render(le_collision* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  le_collision_limiter* m = &d->limiter;
  if (!voices_awake(d)) {
    limiter_silence(m, left, right, frames);
    return;
  }
  int faded = 0;
  int32_t i = 0;
  while (i < frames) {
    if (d->fifo_left == 0) run_block(d);
    const int32_t at = d->block - d->fifo_left;
    int32_t n = frames - i < d->fifo_left ? frames - i : d->fifo_left;
    memcpy(left + i, d->fifo_l + at, sizeof(float) * (size_t)n);
    memcpy(right + i, d->fifo_r + at, sizeof(float) * (size_t)n);
    d->fifo_left -= n;
    i += n;
    faded |= d->fifo_faded;
  }
  /* Segno: a call that hands out any of a block in which the engine's fade
   * ended a voice is heard, fade and all, though that block was handed out
   * over two calls and the voices stopped in the second */
  if (!voices_awake(d) && !faded) {
    m->idle = 0;
    limiter_silence(m, left, right, frames);
    return;
  }
  m->idle = 0;
  for (int32_t s = 0; s < frames; ++s) limiter_tick(m, left + s, right + s);
}

int32_t le_collision_active(const le_collision* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) n += d->voices[i].active;
  if (n == 0 && (d->queue_n > 0 || !d->can_stop || d->limiter.idle < 512)) n = 1;
  return n;
}

int32_t le_collision_fading(const le_collision* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) n += d->voices[i].active && d->voices[i].fade_left > 0;
  return n;
}
