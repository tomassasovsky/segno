/*
 * operator_voice.c — the Operator device (operator_voice.h).
 *
 * Written from the behavior description in docs/brainstorm/2026-11-24-
 * ableton-devices-brainstorm-doc.md ("Operator: behavior"): a fixed
 * arithmetic, precision and operation order, at fixed rates, checked by
 * nulling renders against Live 12.2.7's renders of the same presets.
 */
/* Multiply-adds are fused only where this file says fmaf: no other may be
 * fused. GCC ignores this pragma, so CMakeLists.txt and test/engine_build.sh
 * also pass -ffp-contract=off. */
#pragma STDC FP_CONTRACT OFF
#define _GNU_SOURCE /* exp10f */
#include "operator_voice.h"

#include <math.h>
#include <pthread.h>
#include <string.h>

#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

/* 10^x, the platform's single-precision exp10 where it has one */
#if defined(__APPLE__)
#define op_exp10f __exp10f
#define op_exp10 __exp10
#else
#define op_exp10f exp10f
#define op_exp10 exp10
#endif

#define N_TABLE LE_OPERATOR_TABLE
#define OP_PI 3.14159265358979323846

enum {
  LE_OPERATOR_VOICE_FREE = 0,
  LE_OPERATOR_VOICE_HELD,
  LE_OPERATOR_VOICE_RELEASED,
  LE_OPERATOR_VOICE_SUSTAINED,
  LE_OPERATOR_VOICE_FADING
};

enum { ENV_ATTACK = 0, ENV_DECAY, ENV_LOOP, ENV_SUSTAIN, ENV_RELEASE, ENV_FADE, ENV_OFF };
enum { LOOP_NONE = 0, LOOP_LOOP, LOOP_BEAT, LOOP_SYNC, LOOP_TRIGGER };
enum { SIDE_BOTH = 0, SIDE_LEFT, SIDE_RIGHT };
enum {
  DST_OFF = 0, DST_VOL_A, DST_VOL_B, DST_VOL_C, DST_VOL_D, DST_XFADE_AC,
  DST_XFADE_BD, DST_FEEDBACK, DST_FIXED, DST_FM_DRIVE, DST_FILTER_FREQ,
  DST_FILTER_Q, DST_FILTER_RES, DST_FILTER_MORPH, DST_FILTER_DRIVE,
  DST_FILTER_ENV, DST_SHAPER_DRIVE, DST_LFO_RATE, DST_LFO_AMOUNT,
  DST_PITCH_ENV, DST_VOLUME, DST_PAN, DST_TONE, DST_TIME
};
enum { SRC_VELOCITY = 0, SRC_KEY, SRC_PRESSURE, SRC_BEND, SRC_MOD };

/* ---- parameters ---- */

typedef struct op_param_def {
  float def, lo, hi;
  int step;
} op_param_def;

/* An envelope's field `f`; `levels` gives the level range and defaults. */
static op_param_def env_field(int32_t f, int levels) {
  /* levels: 0 an operator or LFO envelope, 1 the filter's, 2 the pitch's */
  const float lo = levels == 2 ? -48.0f : 0.0f;
  const float hi = levels == 2 ? 48.0f : 1.0f;
  const float floor_level = levels == 0 ? 0.00031622799f : 0.0f;
  switch (f) {
    case LE_OPERATOR_ENV_ATTACK_TIME: return (op_param_def){0.1f, 0.1f, 20000.0f, 0};
    case LE_OPERATOR_ENV_ATTACK_LEVEL: return (op_param_def){levels == 0 ? floor_level : 0.0f, lo, hi, 0};
    case LE_OPERATOR_ENV_ATTACK_SLOPE: return (op_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_OPERATOR_ENV_DECAY_TIME: return (op_param_def){600.0f, 1.0f, 60000.0f, 0};
    case LE_OPERATOR_ENV_DECAY_LEVEL: return (op_param_def){levels == 2 ? 0.0f : 1.0f, lo, hi, 0};
    case LE_OPERATOR_ENV_DECAY_SLOPE: return (op_param_def){1.0f, -1.0f, 1.0f, 0};
    case LE_OPERATOR_ENV_SUSTAIN: return (op_param_def){levels == 2 ? 0.0f : 1.0f, lo, hi, 0};
    case LE_OPERATOR_ENV_RELEASE_TIME: return (op_param_def){50.0f, 1.0f, 60000.0f, 0};
    case LE_OPERATOR_ENV_RELEASE_LEVEL: return (op_param_def){floor_level, lo, hi, 0};
    case LE_OPERATOR_ENV_RELEASE_SLOPE: return (op_param_def){1.0f, -1.0f, 1.0f, 0};
    case LE_OPERATOR_ENV_LOOP_MODE: return (op_param_def){0.0f, 0.0f, 4.0f, 1};
    case LE_OPERATOR_ENV_LOOP_TIME: return (op_param_def){100.0f, 0.2f, 20000.0f, 0};
    case LE_OPERATOR_ENV_REPEAT: return (op_param_def){3.0f, 0.0f, 14.0f, 1};
    default: return (op_param_def){0.0f, -100.0f, 100.0f, 0}; /* time vel */
  }
}

static op_param_def op_field(int32_t op, int32_t f) {
  if (f >= LE_OPERATOR_OP_ENV && f < LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_FIELDS) {
    return env_field(f - LE_OPERATOR_OP_ENV, 0);
  }
  if (f >= LE_OPERATOR_OP_USER_HARMONIC) {
    return (op_param_def){f == LE_OPERATOR_OP_USER_HARMONIC ? 1.0f : 0.0f, 0.0f, 1.0f, 0};
  }
  switch (f) {
    case LE_OPERATOR_OP_ON: return (op_param_def){op == 0 ? 1.0f : 0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_OP_WAVE: return (op_param_def){0.0f, 0.0f, 22.0f, 1};
    case LE_OPERATOR_OP_VOLUME: return (op_param_def){1.0f, 0.0f, 1.0f, 0};
    case LE_OPERATOR_OP_COARSE: return (op_param_def){1.0f, 0.0f, 48.0f, 1};
    case LE_OPERATOR_OP_FINE: return (op_param_def){0.0f, 0.0f, 1000.0f, 0};
    case LE_OPERATOR_OP_FIXED_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_OP_FIXED_FREQ: return (op_param_def){100.0f, 1.0f, 1000.0f, 0};
    case LE_OPERATOR_OP_FIXED_MULTI: return (op_param_def){4.0f, 0.0f, 5.0f, 1};
    case LE_OPERATOR_OP_VEL_COARSE: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_OP_VEL_COARSE_QUANTIZED: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_OP_PHASE: return (op_param_def){0.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_OP_RETRIGGER: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_OP_LFO_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_OP_PITCH_ENV_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_OP_VEL_SCALE: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_OP_KEY_SCALE: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_OP_FEEDBACK: return (op_param_def){0.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_OP_USER_COUNT: return (op_param_def){0.0f, 0.0f, 2.0f, 1};
    case LE_OPERATOR_OP_USER_EXPANSION: return (op_param_def){0.0f, 0.0f, 5.0f, 1};
    default: return (op_param_def){1.0f, 0.0f, 1.0f, 1}; /* normalize */
  }
}

static op_param_def param_def(int32_t p) {
  if (p < LE_OPERATOR_ALGORITHM) {
    return op_field(p / LE_OPERATOR_OP_FIELDS, p % LE_OPERATOR_OP_FIELDS);
  }
  if (p >= LE_OPERATOR_LFO_ENV && p < LE_OPERATOR_LFO_ENV + LE_OPERATOR_ENV_FIELDS) {
    return env_field(p - LE_OPERATOR_LFO_ENV, 0);
  }
  if (p >= LE_OPERATOR_PITCH_ENV && p < LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_FIELDS) {
    return env_field(p - LE_OPERATOR_PITCH_ENV, 2);
  }
  if (p >= LE_OPERATOR_FILTER_ENV && p < LE_OPERATOR_FILTER_ENV + LE_OPERATOR_ENV_FIELDS) {
    return env_field(p - LE_OPERATOR_FILTER_ENV, 1);
  }
  if (p >= LE_OPERATOR_ROUTE) {
    return ((p - LE_OPERATOR_ROUTE) & 1) == 0 ? (op_param_def){0.0f, 0.0f, 23.0f, 1}
                                              : (op_param_def){0.0f, -100.0f, 100.0f, 0};
  }
  switch (p) {
    case LE_OPERATOR_ALGORITHM: return (op_param_def){0.0f, 0.0f, 10.0f, 1};
    case LE_OPERATOR_VOICES: return (op_param_def){5.0f, 0.0f, 15.0f, 1};
    case LE_OPERATOR_RETRIGGER_MODE: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_INTERPOLATION: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_ANTIALIAS: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_TRANSPOSE: return (op_param_def){0.0f, -48.0f, 48.0f, 1};
    case LE_OPERATOR_PITCH_BEND_RANGE: return (op_param_def){5.0f, 0.0f, 24.0f, 1};
    case LE_OPERATOR_VOLUME: return (op_param_def){1.0f, 0.0f, 1.995f, 0};
    case LE_OPERATOR_PAN: return (op_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_OPERATOR_PAN_KEY: return (op_param_def){0.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_PAN_RANDOM: return (op_param_def){0.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_TONE: return (op_param_def){0.7f, 0.0f, 1.0f, 0};
    case LE_OPERATOR_SPREAD: return (op_param_def){0.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_GLIDE_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_GLIDE_TIME: return (op_param_def){50.0f, 0.1f, 10000.0f, 0};
    case LE_OPERATOR_LFO_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_LFO_TYPE: return (op_param_def){0.0f, 0.0f, 6.0f, 1};
    case LE_OPERATOR_LFO_RANGE: return (op_param_def){0.0f, 0.0f, 2.0f, 1};
    case LE_OPERATOR_LFO_RATE: return (op_param_def){100.0f, 0.0f, 127.0f, 0};
    case LE_OPERATOR_LFO_SYNCED_RATE: return (op_param_def){3.0f, 0.0f, 14.0f, 1};
    case LE_OPERATOR_LFO_RATE_KEY: return (op_param_def){0.0f, 0.0f, 1.0f, 0};
    case LE_OPERATOR_LFO_RETRIGGER: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_LFO_AMOUNT: return (op_param_def){1.0f, 0.0f, 1.0f, 0};
    case LE_OPERATOR_LFO_AMOUNT_A: return (op_param_def){100.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_LFO_AMOUNT_VEL: return (op_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_OPERATOR_LFO_PITCH_ENV_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_LFO_DEST: return (op_param_def){0.0f, 0.0f, 23.0f, 1};
    case LE_OPERATOR_LFO_DEST_AMOUNT: return (op_param_def){100.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_PITCH_ENV_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_PITCH_ENV_AMOUNT: return (op_param_def){1.0f, -1.0f, 1.0f, 0};
    case LE_OPERATOR_PITCH_ENV_AMOUNT_A: return (op_param_def){100.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_PITCH_ENV_DEST: return (op_param_def){0.0f, 0.0f, 23.0f, 1};
    case LE_OPERATOR_PITCH_ENV_DEST_AMOUNT: return (op_param_def){100.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_ENV_TIME: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_ENV_TIME_KEY: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_ENV_TIME_ATTACK: return (op_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_FILTER_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_FILTER_TYPE: return (op_param_def){0.0f, 0.0f, 4.0f, 1};
    case LE_OPERATOR_FILTER_CIRCUIT_LPHP: return (op_param_def){0.0f, 0.0f, 4.0f, 1};
    case LE_OPERATOR_FILTER_CIRCUIT_BPNOMO: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_FILTER_SLOPE: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_FILTER_FREQ: return (op_param_def){18500.0f, 30.0f, 18500.0f, 0};
    case LE_OPERATOR_FILTER_RES: return (op_param_def){0.0f, 0.0f, 1.25f, 0};
    case LE_OPERATOR_FILTER_MORPH: return (op_param_def){0.0f, 0.0f, 1.0f, 0};
    case LE_OPERATOR_FILTER_DRIVE: return (op_param_def){0.0f, 0.0f, 24.0f, 0};
    case LE_OPERATOR_FILTER_VEL: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_FILTER_KEY: return (op_param_def){0.0f, -200.0f, 100.0f, 0};
    case LE_OPERATOR_FILTER_ENV_AMOUNT: return (op_param_def){0.0f, -100.0f, 100.0f, 0};
    case LE_OPERATOR_FILTER_LFO_ON: return (op_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_OPERATOR_SHAPER_TYPE: return (op_param_def){0.0f, 0.0f, 4.0f, 1};
    case LE_OPERATOR_SHAPER_DRY_WET: return (op_param_def){100.0f, 0.0f, 100.0f, 0};
    case LE_OPERATOR_SHAPER_DRIVE: return (op_param_def){0.0f, -12.0f, 12.0f, 0};
    case LE_OPERATOR_ROUTE_NEUTRAL_KEY: return (op_param_def){60.0f, 0.0f, 127.0f, 1};
    default: return (op_param_def){0.0f, 0.0f, 1.0f, 0};
  }
}

float le_operator_default(int32_t param) {
  if (param < 0 || param >= LE_OPERATOR_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_operator_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_OPERATOR_PARAMS) return 0.0f;
  const op_param_def p = param_def(param);
  if (value != value) return p.def;
  if (value < p.lo) value = p.lo;
  if (value > p.hi) value = p.hi;
  return p.step ? floorf(value + 0.5f) : value;
}

static float vf(const le_operator* d, int32_t p) { return d->values[p]; }
static int32_t vi(const le_operator* d, int32_t p) { return (int32_t)d->values[p]; }
static float opf(const le_operator* d, int32_t op, int32_t f) {
  return d->values[LE_OPERATOR_OP(op, f)];
}
static int32_t opi(const le_operator* d, int32_t op, int32_t f) {
  return (int32_t)d->values[LE_OPERATOR_OP(op, f)];
}

static float clampf(float x, float lo, float hi) {
  return x < lo ? lo : x > hi ? hi : x;
}

/* A 32-bit linear congruential generator (1664525, 1013904223), its
 * low 23 bits filled into a float's mantissa for [1, 2) and mapped to
 * [-1, 1) by x 2 - 3. */
static uint32_t lcg(uint32_t* s) {
  *s = *s * 1664525u + 1013904223u;
  return *s;
}
static float lcg_bipolar(uint32_t* s) {
  union { uint32_t u; float f; } m;
  m.u = (lcg(s) & 0x7fffffu) | 0x3f800000u;
  return m.f * 2.0f + -3.0f;
}
/* the same draw mapped to [0, 1) */
static float lcg_unit(uint32_t* s) { return (lcg_bipolar(s) + 1.0f) * 0.5f; }

/* ---- shared tables ---- */

/* 2^x for x in -32..32, 512 points a unit, with guard points. */
#define EXP2_N 0x8003
static float g_exp2[EXP2_N];
/* note numbers of 1..22050 Hz (5512 points) and 0.001..10 Hz (2048 points):
 * the Sync LFO's Hz back to a note */
static float g_note_hi[5512 + 3], g_note_lo[2048 + 3];
/* the LFO's shapes, 512 points and a guard */
static float g_lfo_tables[5][513];
/* the curved envelope's two shapes, 4096 points in 2^-30 units, and their
 * slopes over 256 sub-steps */
static int32_t g_curve_t0[2][4096], g_curve_t1[2][4096];
static float g_env_eps;        /* 10^-4.2: the one-pole's reach */
static float g_env_eps_log;    /* -ln of it */
static float g_curve_k;        /* -ln 10^-3.95: the curve's span */

/* The cubic between table points a, b, c, e at fraction f, with its
 * fused multiply-adds. */
static float cubic4(float a, float b, float c, float e, float f) {
  const float q3 = (e + fmaf(b - c, 3.0f, -a)) * 0.5f;
  const float q2 = fmaf(-fmaf(b, 5.0f, e), 0.5f, fmaf(c, 2.0f, a));
  const float q1 = (c - a) * 0.5f;
  return fmaf(fmaf(fmaf(q3, f, q2), f, q1), f, b);
}

/* Segno: x held to the table's span, so no read leaves it. Only the LFO's
 * rate gets past it, with several routes on it at once, and there its Hz
 * is clamped (lfo_set_hz) to what the whole 2^x would give anyway. */
static float exp2_span(float x) { return fmaxf(fminf(x, 32.0f), -32.0f + 1.0f / 512.0f); }

/* 2^x through the table, cubic between points */
static float exp2_cubic(float x) {
  x = exp2_span(x);
  const float u = (x - -32.0f) * 512.0f;
  const int32_t i = (int32_t)u;
  const float f = u - (float)i;
  const float* t = g_exp2 + i;
  return cubic4(t[-1], t[0], t[1], t[2], f);
}
/* the same table read linearly */
static float exp2_linear(float x) {
  x = exp2_span(x);
  const float u = 512.0f * (x - -32.0f);
  const int32_t i = (int32_t)u;
  const float* t = g_exp2 + i;
  return fmaf(u - (float)i, t[1] - t[0], t[0]);
}
static float note_hz(float note) { return exp2_cubic((note + -69.0f) / 12.0f) * 440.0f; }

/* a note number for `hz`, cubic between points */
static float hz_note(float hz) {
  const float* tab;
  float u;
  if (hz >= 10.0f) {
    tab = g_note_hi;
    u = (hz - 1.0f) * ((float)5512 / 22049.0f);
  } else {
    tab = g_note_lo;
    u = (hz - 0.001f) * 204.82049560546875f;
  }
  const int32_t i = (int32_t)u;
  const float f = u - (float)i;
  const float* t = tab + i;
  return cubic4(t[-1], t[0], t[1], t[2], f);
}

static void shared_tables_build(void) {
  for (int32_t i = 0; i < EXP2_N; ++i) {
    g_exp2[i] = exp2f((float)i * 3.0517578e-05f * 64.0f + -32.0f);
  }
  for (int32_t i = 0; i < 5512 + 3; ++i) {
    g_note_hi[i] = log2f((((float)i / 5512.0f) * 22049.0f + 1.0f) / 440.0f) * 12.0f + 69.0f;
  }
  for (int32_t i = 0; i < 2048 + 3; ++i) {
    g_note_lo[i] = log2f(((float)i * 0.00048828125f * 9.999f + 0.001f) / 440.0f) * 12.0f + 69.0f;
  }
  /* the LFO: Sine, Square, Triangle, Saw Up, Saw Down */
  for (int32_t i = 0; i < 512; ++i) {
    g_lfo_tables[0][i] = sinf((float)i * 0.012271847f);
    g_lfo_tables[1][i] = i < 256 ? 1.0f : -1.0f;
    g_lfo_tables[2][i] = i < 256 ? -1.0f + (float)i * 0.0078125f
                                 : 1.0f + (float)(i - 256) * -0.0078125f;
    g_lfo_tables[3][i] = i < 511 ? -1.0f + (float)i * 0.0039138943f : -1.0f;
    g_lfo_tables[4][i] = i < 511 ? 1.0f + (float)i * -0.0039138943f : 1.0f;
  }
  g_lfo_tables[0][512] = sinf(512.0f * 0.012271847f);
  g_lfo_tables[1][512] = 1.0f;
  g_lfo_tables[2][512] = -1.0f;
  g_lfo_tables[3][512] = -1.0f;
  g_lfo_tables[4][512] = 1.0f;
  /* the envelopes' constants and curve shapes: e^-x and 1 - e^(x - k'),
   * each over 0..k, moved to end at 0 and scaled to start at 1 */
  g_env_eps = op_exp10f(-4.2f);
  g_env_eps_log = -logf(g_env_eps);
  g_curve_k = -logf(op_exp10f(-3.95f));
  static float v[4096 + 3];
  for (int32_t s = 0; s < 2; ++s) {
    for (int32_t i = 0; i < 4096 + 3; ++i) {
      const float x = g_curve_k * ((float)i * 0.000244140625f) + 0.0f;
      v[i] = s == 0 ? expf(-x) : 1.0f - expf(x - g_env_eps_log);
    }
    float lo = 3.4028233e+38f;
    for (int32_t i = 0; i < 4096; ++i) lo = v[i] <= lo ? v[i] : lo;
    for (int32_t i = 0; i < 4096 + 3; ++i) v[i] = v[i] - lo;
    float hi = 0.0f;
    for (int32_t i = 0; i < 4096; ++i) hi = hi <= fabsf(v[i]) ? fabsf(v[i]) : hi;
    if (hi != 0.0f) {
      const float r = 1.0f / hi;
      for (int32_t i = 0; i < 4096 + 3; ++i) v[i] = r * v[i];
    }
    for (int32_t i = 0; i < 4096; ++i) g_curve_t0[s][i] = (int32_t)(v[i] * 1073741824.0f);
    for (int32_t i = 0; i < 4095; ++i) {
      g_curve_t1[s][i] = (g_curve_t0[s][i + 1] - g_curve_t0[s][i]) / 256;
    }
    g_curve_t1[s][4095] = 0;
  }
}

/* ---- the wave tables' transform ----
 *
 * A 4096-point real FFT, rounded step by step as Live's renders require.
 * The real signal is a 2048-point complex one, its even samples the real
 * parts and its odd samples the imaginary ones (re[n] = x[2n], im[n] =
 * x[2n + 1]); the forward transform unfolds the complex result into the
 * half spectrum, and the inverse folds the half spectrum back first. Both
 * take bin 0's real part in re[0] and the Nyquist bin's in im[0]. The
 * forward gives twice the DFT; the inverse gives the plain sum of the
 * spectrum's bins, the conjugate half included (bin k with re[k] = 1
 * gives 2 cos, with im[k] = -1/2 a sine of peak 1).
 *
 * The complex transform is forward (e^-i), with 2048 = 16 x 8 x 16: for
 * j = j0 + 128p and j0 = b + 16a, 128 16-point transforms over p, a
 * twiddle W2048^(j0 q), 16 8-point transforms over a with the twiddle
 * W128^(b k) folded into their coefficients, and 128 16-point transforms
 * over b. A 16-point transform is two 4-point passes: the first over the
 * samples 4 apart, with W16^(p' q) folded into the coefficients of every
 * group but the first, which adds and subtracts; the second over the four
 * groups, adding and subtracting. A folded-in coefficient is a fused
 * multiply-add, each output a chain over the inputs in order, real part
 * then imaginary, starting from +0. The coefficients are cos and sin in
 * double precision, rounded to float. The inverse transforms the spectrum
 * with its real and imaginary parts swapped and swaps the result back. */
#define FT_HALF (N_TABLE / 2)
static float g_ft_c16[16], g_ft_s16[16];       /* cos, sin 2 pi k / 16 */
static float g_ft_c128[128], g_ft_s128[128];   /* cos, sin 2 pi m / 128 */
static float g_ft_wr[128][16], g_ft_wi[128][16]; /* W2048^(j0 q) */
static float g_ft_fc[FT_HALF / 2 + 1], g_ft_fs[FT_HALF / 2 + 1]; /* the fold's */
/* The 8-point transforms add their inputs a pair at a time, (2p, 2p + 1),
 * starting at pair kFtPair[b] and going round. */
static const uint8_t kFtPair[16] = {0, 2, 0, 2, 1, 0, 2, 0, 3, 3, 1, 2, 3, 3, 1, 1};

/* sine and cosine taken together, as the platform's sincos gives them */
static void op_sincosf(float x, float* s, float* c) {
#if defined(__APPLE__)
  const struct __float2 r = __sincosf_stret(x);
  *s = r.__sinval;
  *c = r.__cosval;
#else
  sincosf(x, s, c);
#endif
}

static void ft_tables_build(void) {
  for (int32_t k = 0; k < 16; ++k) {
    g_ft_c16[k] = (float)cos(2.0 * OP_PI * k / 16.0);
    g_ft_s16[k] = (float)sin(2.0 * OP_PI * k / 16.0);
  }
  for (int32_t m = 0; m < 128; ++m) {
    g_ft_c128[m] = (float)cos(2.0 * OP_PI * m / 128.0);
    g_ft_s128[m] = (float)sin(2.0 * OP_PI * m / 128.0);
  }
  for (int32_t j0 = 0; j0 < 128; ++j0) {
    for (int32_t q = 0; q < 16; ++q) {
      const double th = 2.0 * OP_PI * j0 * q / 2048.0;
      g_ft_wr[j0][q] = (float)cos(th);
      g_ft_wi[j0][q] = (float)-sin(th);
    }
  }
  /* the fold's: cos of k pi / 2048 alone, its sine with the cosine */
  for (int32_t k = 1; k <= FT_HALF / 2; ++k) {
    const float x = (float)k * (float)(OP_PI / 2048.0);
    float s, unused;
    op_sincosf(x, &s, &unused);
    g_ft_fc[k] = cosf(x);
    g_ft_fs[k] = s;
  }
}

/* A 4-point forward DFT, adding left to right. */
static void ft_dft4(const float* xr, const float* xi, float* yr, float* yi) {
  yr[0] = ((xr[0] + xr[1]) + xr[2]) + xr[3];
  yi[0] = ((xi[0] + xi[1]) + xi[2]) + xi[3];
  yr[1] = ((xr[0] + xi[1]) - xr[2]) - xi[3];
  yi[1] = ((xi[0] - xr[1]) - xi[2]) + xr[3];
  yr[2] = ((xr[0] - xr[1]) + xr[2]) - xr[3];
  yi[2] = ((xi[0] - xi[1]) + xi[2]) - xi[3];
  yr[3] = ((xr[0] - xi[1]) - xr[2]) + xi[3];
  yi[3] = ((xi[0] + xr[1]) - xi[2]) - xr[3];
}

/* A 16-point forward DFT of x[0], x[s], .. x[15 s] into X[0..15]. */
static void ft_dft16(const float* xr, const float* xi, int32_t s, float* yr, float* yi) {
  float gr[4][4], gi[4][4];
  for (int32_t g = 0; g < 4; ++g) {
    float ur[4], ui[4];
    for (int32_t p = 0; p < 4; ++p) {
      ur[p] = xr[(g + 4 * p) * s];
      ui[p] = xi[(g + 4 * p) * s];
    }
    if (g == 0) {
      ft_dft4(ur, ui, gr[0], gi[0]);
      continue;
    }
    for (int32_t q = 0; q < 4; ++q) {
      float ar = 0.0f, ai = 0.0f;
      for (int32_t p = 0; p < 4; ++p) {
        const int32_t k = (g * q + 4 * p * q) & 15;
        const float c = g_ft_c16[k], sn = g_ft_s16[k];
        ar = fmaf(c, ur[p], ar);
        ar = fmaf(sn, ui[p], ar);
        ai = fmaf(-sn, ur[p], ai);
        ai = fmaf(c, ui[p], ai);
      }
      gr[g][q] = ar;
      gi[g][q] = ai;
    }
  }
  for (int32_t q1 = 0; q1 < 4; ++q1) {
    float ur[4], ui[4], vr[4], vi[4];
    for (int32_t g = 0; g < 4; ++g) {
      ur[g] = gr[g][q1];
      ui[g] = gi[g][q1];
    }
    ft_dft4(ur, ui, vr, vi);
    for (int32_t q2 = 0; q2 < 4; ++q2) {
      yr[q1 + 4 * q2] = vr[q2];
      yi[q1 + 4 * q2] = vi[q2];
    }
  }
}

/* The 2048-point forward complex DFT of (re, im), in place. */
static void ft_complex(float* re, float* im) {
  float ar[FT_HALF], ai[FT_HALF]; /* [j0 * 16 + q], then [(b * 16 + q) * 8 + k] */
  for (int32_t j0 = 0; j0 < 128; ++j0) {
    float yr[16], yi[16];
    ft_dft16(re + j0, im + j0, 128, yr, yi);
    for (int32_t q = 0; q < 16; ++q) {
      const float wr = g_ft_wr[j0][q], wi = g_ft_wi[j0][q];
      ar[j0 * 16 + q] = fmaf(-yi[q], wi, fmaf(yr[q], wr, 0.0f));
      ai[j0 * 16 + q] = fmaf(yr[q], wi, fmaf(yi[q], wr, 0.0f));
    }
  }
  for (int32_t b = 0; b < 16; ++b) {
    for (int32_t q = 0; q < 16; ++q) {
      for (int32_t k = 0; k < 8; ++k) {
        float sr = 0.0f, si = 0.0f;
        for (int32_t m = 0; m < 4; ++m) {
          const int32_t pair = (kFtPair[b] + m) & 3;
          for (int32_t part = 0; part < 2; ++part) {
            for (int32_t a = 2 * pair; a < 2 * pair + 2; ++a) {
              const int32_t w = (16 * a * k + b * k) & 127;
              const float c = g_ft_c128[w], sn = g_ft_s128[w];
              const int32_t at = (b + 16 * a) * 16 + q;
              if (part == 0) {
                sr = fmaf(c, ar[at], sr);
                si = fmaf(-sn, ar[at], si);
              } else {
                sr = fmaf(sn, ai[at], sr);
                si = fmaf(c, ai[at], si);
              }
            }
          }
        }
        re[(b * 16 + q) * 8 + k] = sr;
        im[(b * 16 + q) * 8 + k] = si;
      }
    }
  }
  for (int32_t q = 0; q < 16; ++q) {
    for (int32_t k = 0; k < 8; ++k) {
      float yr[16], yi[16];
      ft_dft16(re + q * 8 + k, im + q * 8 + k, 16 * 8, yr, yi);
      for (int32_t k2 = 0; k2 < 16; ++k2) {
        ar[q + 16 * k + 128 * k2] = yr[k2];
        ai[q + 16 * k + 128 * k2] = yi[k2];
      }
    }
  }
  memcpy(re, ar, sizeof(ar));
  memcpy(im, ai, sizeof(ai));
}

/* The inverse of the half spectrum (re, im) into the table t[0..4095]. */
static void ft_inverse(const float* re, const float* im, float* t) {
  float zr[FT_HALF], zi[FT_HALF];
  zi[0] = re[0] + im[0];
  zr[0] = re[0] - im[0];
  for (int32_t k = 1; k <= FT_HALF / 2; ++k) {
    const float c = g_ft_fc[k], s = g_ft_fs[k];
    const float a = re[k], b = im[k], ar = re[FT_HALF - k], br = im[FT_HALF - k];
    float p = a + ar, q = a + ar, r = b - br, u = br - b;
    p = fmaf(-c, b, p);
    q = fmaf(c, b, q);
    r = fmaf(c, a, r);
    u = fmaf(c, a, u);
    p = fmaf(-c, br, p);
    q = fmaf(c, br, q);
    r = fmaf(-c, ar, r);
    u = fmaf(-c, ar, u);
    p = fmaf(-s, a, p);
    q = fmaf(s, a, q);
    r = fmaf(-s, b, r);
    u = fmaf(-s, b, u);
    p = fmaf(s, ar, p);
    q = fmaf(-s, ar, q);
    r = fmaf(-s, br, r);
    u = fmaf(-s, br, u);
    /* the middle bin keeps its upper pair's value */
    if (k < FT_HALF / 2) {
      zi[k] = p;
      zr[k] = r;
    }
    zi[FT_HALF - k] = q;
    zr[FT_HALF - k] = u;
  }
  ft_complex(zr, zi);
  for (int32_t n = 0; n < FT_HALF; ++n) {
    t[2 * n] = zi[n];
    t[2 * n + 1] = zr[n];
  }
}

/* The forward of the table t[0..4095] into the half spectrum (re, im). */
static void ft_forward(const float* t, float* re, float* im) {
  float zr[FT_HALF], zi[FT_HALF];
  for (int32_t n = 0; n < FT_HALF; ++n) {
    zr[n] = t[2 * n];
    zi[n] = t[2 * n + 1];
  }
  ft_complex(zr, zi);
  const float a0 = zr[0] + zr[0], b0 = zi[0] + zi[0];
  re[0] = a0 + b0;
  im[0] = a0 - b0;
  for (int32_t k = 1; k <= FT_HALF / 2; ++k) {
    const float c = g_ft_fc[k], s = g_ft_fs[k];
    const float a = zr[k], b = zi[k], ar = zr[FT_HALF - k], br = zi[FT_HALF - k];
    float p = a + ar, q = b - br, r = a + ar, u = br - b;
    p = fmaf(c, b, p);
    q = fmaf(c, ar, q);
    r = fmaf(-c, b, r);
    u = fmaf(c, ar, u);
    p = fmaf(c, br, p);
    q = fmaf(-c, a, q);
    r = fmaf(-c, br, r);
    u = fmaf(-c, a, u);
    p = fmaf(s, ar, p);
    q = fmaf(-s, b, q);
    r = fmaf(-s, ar, r);
    u = fmaf(-s, b, u);
    p = fmaf(-s, a, p);
    q = fmaf(-s, br, q);
    r = fmaf(s, a, r);
    u = fmaf(-s, br, u);
    /* the middle bin keeps its upper pair's value */
    if (k < FT_HALF / 2) {
      re[k] = p;
      im[k] = q;
    }
    re[FT_HALF - k] = r;
    im[FT_HALF - k] = u;
  }
}

/* ---- wave tables ---- */

/* Each wave is a 4096-sample table with a guard sample; its band-limited
 * copies (for Antialias) are full-size tables too, keeping P, P/2.. 1
 * harmonics for P the power of two at or above the wave's top harmonic.
 */
static float g_wave_store[22][LE_OPERATOR_WAVE_FLOATS];
static le_operator_wave g_waves[22];
static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

static int32_t pow2_ceil(int32_t h) {
  int32_t p = 1;
  while (p < h) p <<= 1;
  return p;
}

/* Fills `w`'s copies (after the full table in `store`) from the full
 * table's spectrum, for a wave whose highest harmonic is `h`. */
static void build_copies(le_operator_wave* w, float* store, int32_t h) {
  /* the full table's spectrum: the forward halved, then over 4096 */
  float re[FT_HALF], im[FT_HALF], bre[FT_HALF], bim[FT_HALF];
  ft_forward(store, re, im);
  for (int32_t k = 0; k < FT_HALF; ++k) {
    re[k] = (re[k] * 0.5f) * (1.0f / (float)N_TABLE);
    im[k] = (im[k] * 0.5f) * (1.0f / (float)N_TABLE);
  }
  w->levels = 1;
  for (int32_t lim = pow2_ceil(h); lim >= 1 && w->levels < LE_OPERATOR_LEVELS; lim >>= 1) {
    if (lim >= h) continue;
    /* the bins above the limit, and the Nyquist bin, cleared */
    for (int32_t k = 0; k < FT_HALF; ++k) {
      bre[k] = k <= lim ? re[k] : 0.0f;
      bim[k] = k <= lim ? im[k] : 0.0f;
    }
    bim[0] = 0.0f;
    float* t = store + w->levels * (N_TABLE + 1);
    ft_inverse(bre, bim, t);
    t[N_TABLE] = t[0];
    w->level[w->levels] = t;
    w->limit[w->levels] = lim;
    w->levels++;
  }
}

/* The peak is kept as the wave's gain and the table is multiplied by its
 * reciprocal. */
static float normalise(float* t) {
  float peak = 0.0f;
  for (int32_t i = 0; i <= N_TABLE; ++i) peak = fmaxf(peak, fabsf(t[i]));
  if (peak != 0.0f) {
    const float r = 1.0f / peak;
    for (int32_t i = 0; i < N_TABLE; ++i) t[i] *= r;
    t[N_TABLE] = t[0];
  }
  return peak;
}

/* Builds `w` from sine amplitudes amp[1..h] by inverse transform; `bits`
 * quantizes the samples to 2^(bits-1) steps a unit (Sine 4 and 8 Bit);
 * peak-normalised when `normalise_it`, the peak kept as the gain when
 * `keep_gain`. */
static void build_additive(le_operator_wave* w, float* store, const float* amp, int32_t h,
                           int32_t bits, int normalise_it, int keep_gain) {
  float re[FT_HALF], im[FT_HALF];
  for (int32_t k = 0; k < FT_HALF; ++k) {
    re[k] = 0.0f;
    im[k] = k >= 1 && k <= h ? amp[k] * -0.5f : 0.0f;
  }
  ft_inverse(re, im, store);
  if (bits > 0) {
    const float q = ldexpf(1.0f, bits) * 0.5f;
    for (int32_t i = 0; i < N_TABLE; ++i) store[i] = (float)(int32_t)(q * store[i]) / q;
  }
  store[N_TABLE] = store[0];
  w->level[0] = store;
  w->limit[0] = h;
  w->freq_mult = 1.0f;
  w->white = 0;
  w->gain = 1.0f;
  if (normalise_it) {
    const float peak = normalise(store);
    if (keep_gain && peak != 0.0f) w->gain = peak;
  }
  build_copies(w, store, h);
}

/* Saw D and Square D, drawn: the saw falls from 1 in 4095 steps of 2/4095,
 * each sample one fused multiply-add, and its last sample is 1 again. */
static void build_drawn(le_operator_wave* w, float* store, int square) {
  const int32_t q = N_TABLE - 1;
  const float c = -2.0f / (float)q;
  for (int32_t i = 0; i < N_TABLE; ++i) {
    store[i] = square ? (i < N_TABLE / 2 ? 1.0f : -1.0f) : i >= q ? 1.0f : fmaf((float)i, c, 1.0f);
  }
  store[N_TABLE] = store[0];
  w->level[0] = store;
  w->limit[0] = N_TABLE / 2;
  w->freq_mult = 1.0f;
  w->white = 0;
  w->gain = normalise(store);
  build_copies(w, store, N_TABLE / 2);
}

/* The noises: the generator stepped before each sample, its low 23 bits as
 * (s mod 2^23) / 2^22 - 1, from a fixed seed, once per process; no copies;
 * peak-normalised with the peak kept as the gain. */
static float lcg_low23(uint32_t* s) {
  return (float)(lcg(s) & 0x7fffffu) / 4194304.0f - 1.0f;
}
static void build_noise(le_operator_wave* w, float* store, uint32_t seed, int white) {
  uint32_t s = seed;
  for (int32_t i = 0; i < N_TABLE; ++i) store[i] = lcg_low23(&s);
  store[N_TABLE] = store[0];
  w->level[0] = store;
  w->limit[0] = N_TABLE / 2;
  w->levels = 1;
  w->gain = normalise(store);
  w->freq_mult = 1.0f / 64.0f;
  w->white = white;
}

/* A user wave from an operator's fields `f` (its drawn harmonics, count,
 * expansion and normalize), into `w` and `store`. */
static void build_user_wave(const float* f, le_operator_wave* w, float* store) {
  static const float rolloff[6] = {0.0f, 0.25f, 0.5f, 1.0f, 3.0f, 4.0f};
  float amp[N_TABLE / 2];
  float drawn[64];
  const int32_t m = 16 << (int32_t)f[LE_OPERATOR_OP_USER_COUNT];
  for (int32_t k = 0; k < 64; ++k) {
    const float v = f[LE_OPERATOR_OP_USER_HARMONIC + k];
    drawn[k] = v > 0.0f ? powf(10.0f, (48.0f * v - 48.0f) / 20.0f) : 0.0f;
  }
  const int32_t mode = (int32_t)f[LE_OPERATOR_OP_USER_EXPANSION];
  memset(amp, 0, sizeof(amp));
  for (int32_t k = 1; k < N_TABLE / 2; ++k) {
    if (mode == 0) {
      if (k <= m) amp[k] = drawn[k - 1];
    } else {
      amp[k] = drawn[(k - 1) % m] / (1.0f + rolloff[mode] * (float)(k - 1));
    }
  }
  build_additive(w, store, amp, N_TABLE / 2, 0, (int32_t)f[LE_OPERATOR_OP_USER_NORMALIZE], 0);
}

/* The user wave every operator starts with, built once from the defaults
 * (the same for each operator) and copied into each device's tables at
 * init. A new wave is built into the operator's other set of tables and
 * replaces it there, and a note already sounding takes it at once, as Live's
 * does. */
static float g_user_default_store[LE_OPERATOR_WAVE_FLOATS];
static le_operator_wave g_user_default;

static void shaper_tables_build(void);
static void circ_tables(void);

static void tables_build(void) {
  shaper_tables_build();
  shared_tables_build();
  ft_tables_build();
  static float amp[N_TABLE / 2];
  /* 0..2: Sine, and Sine 4 and 8 Bit */
  for (int32_t w = 0; w < 3; ++w) {
    memset(amp, 0, sizeof(amp));
    amp[1] = 1.0f;
    build_additive(&g_waves[w], g_wave_store[w], amp, 1, w == 0 ? 0 : w == 1 ? 4 : 8, 1, 1);
  }
  static const int32_t counts[7] = {3, 4, 6, 8, 16, 32, 64};
  for (int32_t c = 0; c < 7; ++c) {
    /* 3..9: Saw N, the first N harmonics at 2/(pi k) */
    memset(amp, 0, sizeof(amp));
    for (int32_t k = 1; k <= counts[c]; ++k) amp[k] = 0.63661975f / (float)k;
    build_additive(&g_waves[3 + c], g_wave_store[3 + c], amp, counts[c], 0, 1, 1);
    /* 11..17: Square N, the first N odd harmonics at 4/(pi k) */
    memset(amp, 0, sizeof(amp));
    for (int32_t j = 0; j < counts[c]; ++j) amp[2 * j + 1] = 1.2732395f / (float)(2 * j + 1);
    build_additive(&g_waves[11 + c], g_wave_store[11 + c], amp, 2 * counts[c] - 1, 0, 1, 1);
  }
  build_drawn(&g_waves[10], g_wave_store[10], 0);
  build_drawn(&g_waves[18], g_wave_store[18], 1);
  /* 19: Triangle, the first 8 odd harmonics, alternating */
  memset(amp, 0, sizeof(amp));
  for (int32_t j = 0; j < 8; ++j) {
    const int32_t k = 2 * j + 1;
    const float pi = (float)OP_PI;
    amp[k] = (j % 2 ? -1.0f : 1.0f) * (8.0f / (pi * pi)) / (float)(k * k);
  }
  build_additive(&g_waves[19], g_wave_store[19], amp, 15, 0, 1, 1);
  build_noise(&g_waves[20], g_wave_store[20], 0x275B6ACFu, 0);
  build_noise(&g_waves[21], g_wave_store[21], 0x1D3EC3F7u, 1);
  float f[LE_OPERATOR_OP_FIELDS];
  for (int32_t i = 0; i < LE_OPERATOR_OP_FIELDS; ++i) f[i] = param_def(LE_OPERATOR_OP(0, i)).def;
  build_user_wave(f, &g_user_default, g_user_default_store);
  circ_tables();
}

static void tables_ensure(void) { (void)pthread_once(&g_tables_once, tables_build); }

static const le_operator_wave* op_wave(const le_operator* d, int32_t op) {
  const int32_t w = opi(d, op, LE_OPERATOR_OP_WAVE);
  return w == 22 ? &d->user[op][d->user_live[op]] : &g_waves[w];
}

/* Antialias's table for increment `inc`: the richest whose limit times the
 * whole increment stays below half the table. The whole increment is
 * floored to an int32, saturating (NaN: 0), and the product is 32 bits
 * that wrap: past a million indices a step it can wrap below the half and
 * pick a richer table. Both are computed so that neither overflows. */
static const float* pick_table(const le_operator_wave* w, float inc, int aa) {
  if (!aa) return w->level[0];
  int32_t step = 0;
  if (inc >= 2147483648.0f) step = INT32_MAX;
  else if (inc >= -2147483648.0f) step = (int32_t)floorf(inc);
  else if (inc == inc) step = INT32_MIN;
  for (int32_t l = 0; l < w->levels; ++l) {
    if ((int32_t)((uint32_t)w->limit[l] * (uint32_t)step) < N_TABLE / 2) return w->level[l];
  }
  return w->level[w->levels - 1];
}

/* ---- envelopes ---- */

/* One envelope's stored fields, starting at parameter `base`. The pitch
 * envelope's levels arrive as frequency ratios (env_par_pitch). */
typedef struct env_par {
  float at, al, as, dt, dl, ds, sl, rt, rl, rs, lt, tvel;
  int32_t loop, repeat;
} env_par;

static env_par env_par_at(const le_operator* d, int32_t base) {
  const float* v = d->values + base;
  env_par e;
  e.at = v[LE_OPERATOR_ENV_ATTACK_TIME];
  e.al = v[LE_OPERATOR_ENV_ATTACK_LEVEL];
  e.as = v[LE_OPERATOR_ENV_ATTACK_SLOPE];
  e.dt = v[LE_OPERATOR_ENV_DECAY_TIME];
  e.dl = v[LE_OPERATOR_ENV_DECAY_LEVEL];
  e.ds = v[LE_OPERATOR_ENV_DECAY_SLOPE];
  e.sl = v[LE_OPERATOR_ENV_SUSTAIN];
  e.rt = v[LE_OPERATOR_ENV_RELEASE_TIME];
  e.rl = v[LE_OPERATOR_ENV_RELEASE_LEVEL];
  e.rs = v[LE_OPERATOR_ENV_RELEASE_SLOPE];
  e.loop = (int32_t)v[LE_OPERATOR_ENV_LOOP_MODE];
  e.lt = v[LE_OPERATOR_ENV_LOOP_TIME];
  e.repeat = (int32_t)v[LE_OPERATOR_ENV_REPEAT];
  e.tvel = v[LE_OPERATOR_ENV_TIME_VEL];
  /* an operator's or the LFO's level at its -70 dB floor is the
   * parameter's -inf: the envelope receives 0 */
  if (base < LE_OPERATOR_ALGORITHM || base == LE_OPERATOR_LFO_ENV) {
    float* lv[4] = {&e.al, &e.dl, &e.sl, &e.rl};
    for (int32_t i = 0; i < 4; ++i) {
      if (*lv[i] <= 0.00031622799f) *lv[i] = 0.0f;
    }
  }
  return e;
}

/* RepeatTime's note values, in beats. */
static const double kRepeatBeats[15] = {1.0 / 12, 0.125, 1.0 / 6, 0.25, 1.0 / 3,
                                        0.5, 2.0 / 3, 1.0, 4.0 / 3, 2.0,
                                        4.0, 6.0, 8.0, 12.0, 16.0};

/* A step count as an int32, truncated toward zero; past int32 it holds at
 * INT32_MAX or INT32_MIN, and NaN gives 0. The longest segments, with every
 * time factor at its top, run past 2^31 steps (over six hours). */
static int32_t env_steps(float n) {
  if (n >= 2147483648.0f) return INT32_MAX;
  if (n >= -2147483648.0f) return (int32_t)n;
  return n == n ? INT32_MIN : 0;
}

/* A state's length in steps (samples, or ticks for an event envelope):
 * its time x the rate / the step x the three time factors, rounded, at
 * least the step's size in samples; sustain's and the fast fade's glide 1
 * ms, at least 32. */
static float env_length(const le_operator_env* e, const env_par* p, int32_t state, float rate_ms) {
  const float r = e->res < 1.0f ? 1.0f : e->res;
  const float lo = 1.0f / (e->res < 1.0f ? e->res : 1.0f);
  float n;
  if (state == ENV_SUSTAIN || state == ENV_FADE) {
    n = (float)env_steps(roundf(rate_ms / r));
    if (r > n) n = r;
    if (n < lo) n = lo;
    const float m = r < 32.0f ? 32.0f : r;
    return n < m ? m : n;
  }
  const float t = state == ENV_ATTACK ? p->at : state == ENV_DECAY ? p->dt
                : state == ENV_LOOP ? p->lt : state == ENV_RELEASE ? p->rt : 1.0f;
  n = (t * rate_ms) / r * (e->fvel * e->fglob * e->fmod);
  n = (float)env_steps(roundf(n));
  if (r > n) n = r;
  return n < lo ? lo : n;
}

/* A state's target (before the scale), its slope, and the level it jumps
 * to when it starts afresh (< 0: it starts from the current value). */
static float env_target(const env_par* p, int32_t state) {
  switch (state) {
    case ENV_ATTACK: return p->dl;
    case ENV_DECAY:
    case ENV_SUSTAIN: return p->sl;
    case ENV_LOOP: return p->al;
    default: return p->rl;
  }
}
static float env_slope(const env_par* p, int32_t state) {
  switch (state) {
    case ENV_ATTACK: return p->as;
    case ENV_DECAY: return p->ds;
    case ENV_LOOP:
    case ENV_FADE: return 0.0f;
    case ENV_RELEASE: return p->rs;
    default: return 1.0f;
  }
}

/* The one-pole's coefficient: within 10^-4.2 of the target as its time
 * runs out, for a span of at least twice that. */
static float env_onepole(float span, float n) {
  const float eps = fmaf(g_env_eps, 1.0f, 1e-12f);
  const float two = eps + eps;
  const float s = two <= fabsf(span) ? fabsf(span) : two;
  if (n <= 10.0f) n = 10.0f;
  return 1e-12f - logf(eps / s) / n;
}

/* The linear and one-pole generator aimed from the current value at
 * `target` over `n` samples: slope 0 steps linearly, slope 1 runs the
 * one-pole; any other slope keeps the coefficients it had. */
static void env_aim(le_operator_env* e, float slope, float target, float n) {
  if (slope == 1.0f) {
    const float c = env_onepole(-(target - e->y), n);
    e->b = 1.0f - c;
    e->a = c * target;
  } else if (slope == 0.0f) {
    e->a = (target - e->y) / n;
    e->b = 1.0f;
  }
}

/* The curved generator from the current value to `target` over `n`
 * samples: a straight line weighted 1 - |s| and the shape weighted |s|,
 * the shape's position a 30-bit phase. */
static void env_curve_aim(le_operator_env* e, float slope, float target, float n) {
  const float span = e->y - target;
  e->cscale = (double)(fabsf(slope) * span) * 9.313225746154785e-10;
  e->cshape = slope <= 0.0f;
  const float lin = 1.0f - fabsf(slope);
  const int32_t steps = env_steps(n);
  int32_t inc = steps != 0 ? 0x40000000 / steps : 0;
  if (inc < 2) inc = 1;
  e->cphase = 0;
  e->cinc = inc;
  e->cbase = (double)(lin * span + target);
  e->cslope = (double)(-(lin * span) / n);
}

static void env_hold(le_operator_env* e) {
  if (e->curved) {
    e->cshape = 0;
    e->cscale = 0.0;
    e->cphase = 0;
    e->cinc = 0;
    e->cbase = (double)e->y;
    e->cslope = 0.0;
  } else {
    e->b = 1.0f;
    e->a = 0.0f;
  }
}

/* One sample of the curved generator. */
static float env_curve_tick(le_operator_env* e) {
  const uint32_t i = e->cphase >> 18;
  const int32_t f = (int32_t)((e->cphase >> 10) & 0xffu);
  e->y = (float)(e->cbase + (double)(int32_t)(g_curve_t0[e->cshape][i] +
                                              g_curve_t1[e->cshape][i] * f) * e->cscale);
  e->cphase += (uint32_t)e->cinc;
  e->cbase += e->cslope;
  return e->y;
}

/* Starts `state`, from the level it starts at or (`from_current`) from the
 * current value. */
static void env_set(le_operator_env* e, const env_par* p, int32_t state, int from_current,
                    float rate_ms) {
  e->state = state;
  float start = e->y;
  if (!from_current) {
    if (state == ENV_ATTACK) start = p->al * e->scale;
    else if (state == ENV_DECAY) start = p->dl * e->scale;
    else if (state == ENV_SUSTAIN) start = p->sl * e->scale;
  }
  const float target = env_target(p, state) * e->scale;
  const float n = env_length(e, p, state, rate_ms);
  const float slope = env_slope(p, state);
  e->y = start;
  if (e->curved) env_curve_aim(e, slope, target, n);
  else env_aim(e, slope, target, n);
  e->timer = env_steps(n);
  e->since = 0;
}

/* What follows a state that has run its time. Returns
 * 1 when the envelope has just ended. */
static int env_end(le_operator_env* e, const env_par* p, float rate_ms) {
  switch (e->state) {
    case ENV_ATTACK: env_set(e, p, ENV_DECAY, 0, rate_ms); break;
    case ENV_DECAY:
      env_set(e, p, p->loop == LOOP_TRIGGER ? ENV_RELEASE : p->loop == LOOP_LOOP ? ENV_LOOP : ENV_SUSTAIN,
              0, rate_ms);
      break;
    case ENV_LOOP: env_set(e, p, ENV_ATTACK, 0, rate_ms); break;
    case ENV_SUSTAIN:
      env_hold(e);
      e->timer = -1;
      break;
    case ENV_RELEASE:
      if (e->early) {
        env_set(e, p, ENV_FADE, 0, rate_ms);
        e->repeat = -1.0;
        break;
      }
      /* fall through */
    case ENV_FADE:
      e->state = ENV_OFF;
      env_hold(e);
      e->timer = -1;
      e->since = 0;
      return 1;
    default: break;
  }
  e->since = 0;
  return 0;
}

/* A running segment aimed afresh at its scaled target over the steps it has
 * left: its length less `gone` steps, or its end when no more than one step
 * of `res` samples is left. The loop return and the fades run on. Returns 1
 * when the envelope has just ended. */
static int env_reaim(le_operator_env* e, const env_par* p, float res, float gone, float rate_ms) {
  if (e->state > ENV_RELEASE || e->state == ENV_LOOP) return 0;
  const float n = env_length(e, p, e->state, rate_ms);
  float left;
  if (e->state == ENV_SUSTAIN) {
    if (n <= 1.0f) return env_end(e, p, rate_ms);
    left = n;
  } else {
    const float rest = n - gone;
    left = rest <= n ? rest : n;
    if (rest < 0.0f) left = 0.0f;
    if (res * left <= (res < 1.0f ? 1.0f : res)) return env_end(e, p, rate_ms);
  }
  const float target = env_target(p, e->state) * e->scale;
  if (e->curved) env_curve_aim(e, env_slope(p, e->state), target, left);
  else env_aim(e, env_slope(p, e->state), target, left);
  e->timer = env_steps(left);
  return 0;
}

/* A new scale: the running segment aimed afresh over the time it has left.
 * Returns 1 when the envelope has just ended. */
static int env_rescale(le_operator_env* e, const env_par* p, float scale, float rate_ms) {
  if (e->scale == scale) return 0;
  e->scale = scale;
  return env_reaim(e, p, e->res, (float)e->since, rate_ms);
}

/* Beat's and Sync's repeat, in samples from now: Beat counts its period
 * from the note, Sync moves it on to the song's sixteenth grid. */
static double env_repeat_start(const env_par* p, double clock, float bpm, int32_t rate) {
  const double spb = 60.0 / (double)bpm * (double)rate;
  const double period = kRepeatBeats[p->repeat] * spb;
  if (p->loop != LOOP_SYNC) return period;
  const double grid = 0.25 * spb;
  const double at = clock + period;
  return ceil(at / grid - 1e-6) * grid - clock;
}

/* The note's start: the attack from its initial level, or the decay from
 * its peak when the attack is the minimal 0.1 ms. */
static void env_note_on(le_operator_env* e, const env_par* p, float rate_ms, double clock,
                        float bpm, int32_t rate) {
  const int attack = fabsf(p->at + -0.1f) > 0.01f;
  env_set(e, p, attack ? ENV_ATTACK : ENV_DECAY, 0, rate_ms);
  e->repeat = (p->loop == LOOP_BEAT || p->loop == LOOP_SYNC)
                  ? env_repeat_start(p, clock, bpm, rate) : -1.0;
}

/* The note's end: the release from the current value; Trigger ignores it.
 * A carrier's envelope already below -60 dB of its scale fades at once,
 * and its exponential release ends where it crosses that level. */
static void env_note_off(le_operator_env* e, const env_par* p, float rate_ms) {
  if (p->loop == LOOP_TRIGGER) return;
  float db = e->scale <= 0.0f ? -200.0f : log10f(e->scale) * 20.0f + -60.0f;
  if (db < -84.0f) db = -84.0f;
  const float floor_level = op_exp10f(db * 0.05f);
  e->repeat = -1.0;
  if (e->early && e->y < floor_level) {
    env_set(e, p, ENV_FADE, 1, rate_ms);
    return;
  }
  env_set(e, p, ENV_RELEASE, 1, rate_ms);
  if (e->early && p->rs == 1.0f && !e->curved) {
    const float t = (logf(floor_level) - logf(e->y)) / (e->b + -1.0f);
    const float n = 1.0f <= t * 1.0f ? t * 1.0f : 1.0f;
    const int32_t at = env_steps(n);
    if (at <= e->timer) e->timer = at;
  }
}

/* Steal: every state fades to the end level over 1 ms. */
static void env_steal(le_operator_env* e, const env_par* p, float rate_ms) {
  env_set(e, p, ENV_FADE, 1, rate_ms);
  e->repeat = -1.0;
}

/* Before a sample: a state whose time has run out moves on, and Beat and
 * Sync retrigger the attack from the current value when their period
 * comes round, unless the envelope is releasing or off.
 * Returns 1 when the envelope has just ended. */
static int env_due(le_operator_env* e, const env_par* p, float rate_ms, float bpm, int32_t rate) {
  int ended = 0;
  if (e->repeat >= 0.0) {
    e->repeat -= (double)e->res;
    if (e->repeat < 0.0) {
      e->repeat += kRepeatBeats[p->repeat] * 60.0 / (double)bpm * (double)rate;
      if (e->state != ENV_RELEASE && e->state != ENV_OFF) env_set(e, p, ENV_ATTACK, 1, rate_ms);
    }
  }
  if (e->timer == 0) ended = env_end(e, p, rate_ms);
  return ended;
}

/* After a sample. */
static void env_step(le_operator_env* e) {
  if (e->timer > 0) e->timer--;
  e->since = (int32_t)((uint32_t)e->since + 1u); /* wraps after 2^31 steps */
}

/* An event envelope's tick: a state that
 * has run its time moves on, then it passes on the value it computed the
 * tick before and computes the next. */
static float env_event(le_operator_env* e, const env_par* p, float rate_ms, float bpm,
                       int32_t rate) {
  if (e->fresh) e->fresh = 0;
  else env_step(e);
  env_due(e, p, rate_ms, bpm, rate);
  const float out = e->y;
  if (e->state != ENV_OFF) env_curve_tick(e);
  return out;
}

/* ---- algorithms ---- */

/* Per algorithm and operator (A..D): the bus each operator reads (0..2, or
 * 5: its own output, through the feedback filter) and the bus it adds to
 * (0..2, or 3: the output). */
static const uint8_t kIn[11][4] = {
    {2, 1, 0, 5}, {0, 1, 5, 5}, {1, 0, 5, 5}, {1, 0, 0, 5}, {1, 1, 0, 5}, {5, 1, 0, 5},
    {0, 5, 5, 5}, {0, 5, 1, 5}, {0, 0, 0, 5}, {5, 5, 0, 5}, {5, 5, 5, 5}};
static const uint8_t kOut[11][4] = {
    {3, 2, 1, 0}, {3, 0, 1, 1}, {3, 1, 0, 1}, {3, 1, 1, 0}, {3, 3, 1, 0}, {3, 3, 1, 0},
    {3, 0, 0, 0}, {3, 0, 3, 1}, {3, 3, 3, 0}, {3, 3, 3, 0}, {3, 3, 3, 3}};
#define FB_IN 5
#define OUT_BUS 3

static int is_carrier(int32_t alg, int32_t op) { return kOut[alg][op] == OUT_BUS; }

/* ---- the operators: one engine sample ---- */

/* What the kernel needs that holds for a whole sample. */
typedef struct kernel_ctx {
  int32_t alg, interp, lfo_kind, penv_on;
  int32_t lfo_op[LE_OPERATOR_OPS], penv_op[LE_OPERATOR_OPS];
  int32_t aa;
} kernel_ctx;

/* The four operators of one engine sample, side by side: each reads the buses of the previous sample (or its
 * own last output, through the feedback filter), so every modulation path
 * is a sample late, and the outputs add to the buses A first. `mul` is the LFO's
 * and pitch envelope's factor on each increment (1 for none); a negative
 * factor runs the phase backwards. Returns the output bus. */
static float osc_tick(le_operator_voice* v, int32_t alg, int interp, const float* mul) {
  float prev[4];
  memcpy(prev, v->bus, sizeof(prev));
  v->bus[0] = v->bus[1] = v->bus[2] = v->bus[3] = 0.0f;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    const int32_t in = kIn[alg][op];
    const float x = in == FB_IN ? o->out : prev[in];
    o->x2 = o->x1;
    o->x1 = o->x0;
    o->x0 = x;
    o->y = (o->x0 * o->b0 + o->b1 * o->x1 + o->b2 * o->x2) - o->a1 * o->y;
  }
  float s[LE_OPERATOR_OPS];
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    const float inc = o->inc * mul[op];
    float p = o->phase + (inc + o->y);
    /* Segno: a step of 2^31 table indices or more (a modulator far past
     * its level) wraps to the table first, so the index cast stays defined
     * and the fraction below 1; any smaller step is untouched. */
    if (!(fabsf(p) < 2147483648.0f)) p = isfinite(p) ? fmodf(p, (float)N_TABLE) : 0.0f;
    const int32_t ip = (int32_t)p;
    const int32_t idx = (N_TABLE - 1) & ip;
    const float frac = p - (float)ip;
    o->phase = frac + (float)idx;
    s[op] = o->table[idx];
    if (interp) s[op] = s[op] + (o->table[idx + 1] - s[op]) * frac;
  }
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    le_operator_env* e = &v->env[op];
    e->y = e->a + e->y * e->b;
    o->out = o->amp * (s[op] * e->y);
    o->amp = o->amp + o->amp_step;
  }
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    v->bus[kOut[alg][op]] = v->osc[op].out + v->bus[kOut[alg][op]];
  }
  return v->bus[OUT_BUS];
}

/* The LFO's sample: its shape, smoothed, times its envelope's value before
 * this sample's step. */
static void lfo_tick(le_operator_voice* v, int interp) {
  float s;
  if (v->lfo_kind == 1) {
    const float p = v->lfo_phase + v->lfo_inc;
    const int32_t ip = (int32_t)p;
    const int32_t idx = 511 & ip;
    const float frac = p - (float)ip;
    float t = v->lfo_table[idx];
    if (interp) t = fmaf(frac, v->lfo_table[idx + 1] - t, t);
    v->lfo_phase = frac + (float)idx;
    const float x1 = v->lfo_x0;
    v->lfo_x1 = x1;
    v->lfo_x0 = t * v->lfo_pb;
    v->lfo_y = fmaf(-v->lfo_pa, v->lfo_y, x1 + v->lfo_x0);
    s = v->lfo_y;
  } else if (v->lfo_kind == 2) {
    float ph = v->sh_phase;
    if (0.5f <= ph) {
      ph = fmodf(ph, 0.5f);
      v->sh_val = lcg_bipolar(&v->rng);
    }
    v->sh_phase = v->sh_inc + ph;
    s = v->sh_val;
  } else {
    float* z = v->nz;
    const float x = lcg_bipolar(&v->rng) * 4.0f;
    const float y = fmaf(-z[4], z[8], fmaf(-z[3], z[7], fmaf(z[2], z[6], fmaf(z[0], x, z[1] * z[5]))));
    z[6] = z[5];
    z[5] = x;
    z[8] = z[7];
    z[7] = y;
    s = y;
  }
  v->lfo = s * v->lenv.y;
  v->lenv.y = fmaf(v->lenv.y, v->lenv.b, v->lenv.a);
  v->lfo_a = v->lfo * v->lfo_amount_a;
}

/* The operators' factor on the increment: the pitch envelope's last ratio
 * (or 1) plus the LFO (or 0), 1 when neither runs. The LFO at full amount
 * takes it below 0. */
static float osc_mul(const le_operator_voice* v, const kernel_ctx* k, int32_t op) {
  if (!k->penv_on && k->lfo_kind == 0) return 1.0f;
  const float p = k->penv_on && k->penv_op[op] ? v->pmul_prev : 1.0f;
  const float l = k->lfo_kind != 0 && k->lfo_op[op] ? v->lfo_a : 0.0f;
  return k->penv_on ? p + l : (k->lfo_kind != 0 ? l + 1.0f : p);
}

/* The two-path half-band the 2x operators decimate through: two
 * first-order allpasses a path, the second path a sample late, each
 * allpass one fused multiply-add. */
static const float kDecA[2] = {0.079866424f, 0.54535365f};
static const float kDecB[2] = {0.28382933f, 0.8344119f};
static float decimate(float* z, float s0, float s1) {
  /* z: A's x, y1, y2 and B's x, y1, y2, then B's delayed input */
  const float xa = z[0];
  z[0] = s0;
  const float ya1 = z[1];
  const float a1 = fmaf(kDecA[0], s0 - ya1, xa);
  z[1] = a1;
  const float a2 = fmaf(kDecA[1], a1 - z[2], ya1);
  z[2] = a2;
  const float xb = z[3];
  const float in_b = z[6];
  const float yb1 = z[4];
  const float b1 = fmaf(kDecB[0], in_b - yb1, xb);
  z[3] = in_b;
  z[4] = b1;
  const float b2 = fmaf(kDecB[1], b1 - z[5], yb1);
  z[5] = b2;
  z[6] = s1;
  return (a2 + b2) * 0.5f;
}
/* ---- modulation routes ---- */

/* The modulation routes. A destination starts from its base (its parameter, or its reset value) and
 * combines its connected sources one after another. A sum adds mul x
 * (value x amount + add) per source; a product multiplies by (1 - |a|) +
 * |a| x value (1 - value for a negative amount), then takes (add + it) x
 * mul. The result is clamped to lo..hi where both are given. A source is
 * bipolar (-1..1) or unipolar (0..1); a destination that wants the other
 * kind maps it first: (v + 1) / 2 into a unipolar one, (v - 0.5) x 2 into
 * a bipolar one. An amount is its percentage / 100. */
#define MOD_NONE 3.4028235e38f
typedef struct mod_dst_def {
  float reset, add, mul, lo, hi;
  int8_t product;  /* the sources multiply */
  int8_t norm;     /* 0 as they come, 1 unipolar, 2 bipolar */
  int8_t smoothed; /* a change after the note's start glides over 4 ticks */
} mod_dst_def;

/* */
static const mod_dst_def kModDst[LE_OPERATOR_DESTS] = {
  [DST_OFF] = {0.0f, 0.0f, 1.0f, MOD_NONE, MOD_NONE, 0, 0, 0},
  [DST_VOL_A] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 1},
  [DST_VOL_B] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 1},
  [DST_VOL_C] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 1},
  [DST_VOL_D] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 1},
  [DST_XFADE_AC] = {0.0f, 0.0f, 1.0f, -1.0f, 1.0f, 0, 2, 1},
  [DST_XFADE_BD] = {0.0f, 0.0f, 1.0f, -1.0f, 1.0f, 0, 2, 1},
  [DST_FEEDBACK] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 0},
  [DST_FIXED] = {0.0f, 0.0f, 1.0f, -1.0f, 1.0f, 0, 2, 1},
  [DST_FM_DRIVE] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 1},
  [DST_FILTER_FREQ] = {0.0f, 0.0f, 48.0f, MOD_NONE, MOD_NONE, 0, 0, 0},
  [DST_FILTER_Q] = {1.0f, 0.0f, 1.0f, 0.3f, 10.0f, 1, 1, 1},
  [DST_FILTER_RES] = {1.0f, 0.0f, 1.0f, 0.0f, 1.25f, 1, 1, 1},
  [DST_FILTER_MORPH] = {0.0f, 0.0f, 1.0f, MOD_NONE, MOD_NONE, 0, 0, 1},
  [DST_FILTER_DRIVE] = {0.0f, 0.0f, 1.0f, 0.0f, 24.0f, 1, 1, 1},
  [DST_FILTER_ENV] = {1.0f, 0.0f, 1.0f, -100.0f, 100.0f, 1, 1, 0},
  [DST_SHAPER_DRIVE] = {0.0f, 0.0f, 12.0f, -12.0f, 12.0f, 0, 0, 0},
  [DST_LFO_RATE] = {0.0f, 0.0f, 1.0f, MOD_NONE, MOD_NONE, 0, 2, 0},
  [DST_LFO_AMOUNT] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 0},
  [DST_PITCH_ENV] = {1.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1, 1, 0},
  [DST_VOLUME] = {1.0f, 0.0f, 1.0f, MOD_NONE, MOD_NONE, 1, 1, 1},
  [DST_PAN] = {0.0f, 0.0f, 1.0f, -1.0f, 1.0f, 0, 2, 1},
  [DST_TONE] = {1.0f, 0.0f, 1.0f, MOD_NONE, MOD_NONE, 1, 1, 0},
  [DST_TIME] = {0.0f, 0.0f, 100.0f, -100.0f, 100.0f, 0, 0, 0},
};

/* The sources, in the order a destination combines them: the MIDI ones,
 * then the LFO and the pitch envelope (their destination B). Velocity, the
 * key, pitch bend, the LFO and the envelope are bipolar; aftertouch and the
 * mod wheel unipolar. */
enum { MSRC_LFO = LE_OPERATOR_ROUTE_SOURCES, MSRC_ENV, MSRC_N };
static const int8_t kSrcBipolar[MSRC_N] = {1, 1, 0, 1, 0, 1, 1};

/* A parameter that is a destination's base (its Value input), or -1: the
 * destination starts from its reset value. */
static int32_t mod_base_param(int32_t dst) {
  switch (dst) {
    case DST_FILTER_RES: return LE_OPERATOR_FILTER_RES;
    case DST_FILTER_MORPH: return LE_OPERATOR_FILTER_MORPH;
    case DST_FILTER_DRIVE: return LE_OPERATOR_FILTER_DRIVE;
    case DST_FILTER_ENV: return LE_OPERATOR_FILTER_ENV_AMOUNT;
    case DST_SHAPER_DRIVE: return LE_OPERATOR_SHAPER_DRIVE;
    case DST_TONE: return LE_OPERATOR_TONE;
    case DST_TIME: return LE_OPERATOR_ENV_TIME;
    default: return -1;
  }
}

/* One source's value as a destination of kind `norm` takes it. */
static float mod_norm(float v, int bipolar, int norm) {
  if (bipolar && norm == 1) return (v + 1.0f) * 0.5f;
  if (!bipolar && norm == 2) return (v + -0.5f) * 2.0f;
  return v;
}

/* The connections to `dst`: each source's value and amount. Returns how
 * many. */
static int32_t mod_inputs(const le_operator* d, const le_operator_voice* v, int32_t dst,
                          float* val, float* amt, int8_t* bip) {
  int32_t n = 0;
  if (dst == DST_OFF) return 0;
  for (int32_t k = 0; k < LE_OPERATOR_ROUTE_SOURCES; ++k) {
    for (int32_t j = 0; j < 2; ++j) {
      const int32_t p = LE_OPERATOR_ROUTE + k * 4 + j * 2;
      if (vi(d, p) != dst) continue;
      /* a source drives a destination once: its second connection to a
       * destination its first already drives does nothing */
      if (j == 1 && vi(d, LE_OPERATOR_ROUTE + k * 4) == dst) continue;
      val[n] = v->src[k];
      amt[n] = vf(d, p + 1) / 100.0f;
      bip[n++] = kSrcBipolar[k];
    }
  }
  /* the LFO's and the envelope's amounts are their destination amount x
   * their own amount */
  if (v->lfo_kind != 0 && vi(d, LE_OPERATOR_LFO_DEST) == dst) {
    val[n] = v->src[MSRC_LFO];
    amt[n] = (vf(d, LE_OPERATOR_LFO_DEST_AMOUNT) * vf(d, LE_OPERATOR_LFO_AMOUNT)) / 100.0f;
    bip[n++] = 1;
  }
  if (vi(d, LE_OPERATOR_PITCH_ENV_ON) && vi(d, LE_OPERATOR_PITCH_ENV_DEST) == dst) {
    const float g = vf(d, LE_OPERATOR_PITCH_ENV_AMOUNT) * v->mod[DST_PITCH_ENV];
    val[n] = v->src[MSRC_ENV];
    amt[n] = (vf(d, LE_OPERATOR_PITCH_ENV_DEST_AMOUNT) * g) / 100.0f;
    bip[n++] = 1;
  }
  return n;
}

/* The destination's value from its base and connections. */
static float mod_eval(const le_operator* d, const le_operator_voice* v, int32_t dst) {
  const mod_dst_def* m = &kModDst[dst];
  const int32_t bp = mod_base_param(dst);
  float acc = bp >= 0 ? vf(d, bp) : m->reset;
  float val[MSRC_N + LE_OPERATOR_ROUTE_SOURCES], amt[MSRC_N + LE_OPERATOR_ROUTE_SOURCES];
  int8_t bip[MSRC_N + LE_OPERATOR_ROUTE_SOURCES];
  const int32_t n = mod_inputs(d, v, dst, val, amt, bip);
  if (m->product) {
    for (int32_t i = 0; i < n; ++i) {
      const float x = mod_norm(val[i], bip[i], m->norm);
      const float w = fabsf(amt[i]);
      const float g = fmaf(amt[i] < 0.0f ? 1.0f - x : x, w, 1.0f - w);
      acc = g * acc;
    }
    acc = (m->add + acc) * m->mul;
  } else {
    for (int32_t i = 0; i < n; ++i) {
      const float x = mod_norm(val[i], bip[i], m->norm);
      float t = x * amt[i];
      if (m->norm == 1 && 0.0f <= m->lo && amt[i] < 0.0f) t = fmaf(-(m->hi - m->lo), amt[i], t);
      acc = fmaf(m->mul, t + m->add, acc);
    }
  }
  if (m->lo != MOD_NONE && m->hi != MOD_NONE) {
    acc = acc > m->hi ? m->hi : acc;
    acc = m->lo > acc ? m->lo : acc;
  }
  return acc;
}

/* Whether a destination follows a source that moves every tick: the LFO,
 * or the pitch envelope's event copy while it runs. */
static int mod_moving(const le_operator* d, const le_operator_voice* v, int32_t dst) {
  if (v->lfo_kind != 0 && vi(d, LE_OPERATOR_LFO_DEST) == dst) return 1;
  return v->aenv_on && vi(d, LE_OPERATOR_PITCH_ENV_DEST) == dst;
}

/* A destination's new value. At the note's start (`now`), or for one that
 * is not smoothed, it applies at once; later a smoothed one glides there in four
 * steps, one a tick, each tick passing on the value before its step.
 */
static void mod_set(le_operator_voice* v, int32_t dst, float x, int first) {
  if (first || !kModDst[dst].smoothed) {
    v->mod[dst] = v->mod_cur[dst] = x;
    v->mod_n[dst] = -1;
    return;
  }
  v->mod_step[dst] = (x - v->mod_cur[dst]) / 4.0f;
  v->mod_n[dst] = 0;
}

/* A smoothed destination's tick. */
static void mod_glide(le_operator_voice* v, int32_t dst) {
  const int8_t n = v->mod_n[dst];
  if (n < 0) return;
  if (n > 4) {
    v->mod_n[dst] = -1;
    return;
  }
  const float out = v->mod_cur[dst];
  if (n < 4) v->mod_cur[dst] = v->mod_cur[dst] + v->mod_step[dst];
  v->mod[dst] = out;
  v->mod_n[dst] = (int8_t)(n + 1);
}


/* ---- a voice's controls ---- */

static int32_t aa_on(const le_operator* d) { return vi(d, LE_OPERATOR_ANTIALIAS) != 0; }
static float engine_rate(const le_operator* d) {
  return (float)d->sample_rate * (aa_on(d) ? 2.0f : 1.0f);
}
static float env_rate_ms(const le_operator* d, int op_env) {
  const int32_t r = op_env ? (int32_t)engine_rate(d) : d->sample_rate;
  return (float)r / 1000.0f;
}

/* The voice's pitch in semitones: the note (or the glide), Spread's
 * detune, Transpose and the bend. */
static float voice_pitch(const le_operator* d, const le_operator_voice* v) {
  float p = v->pitch + v->detune + vf(d, LE_OPERATOR_TRANSPOSE);
  p = fmaf(d->bend, vf(d, LE_OPERATOR_PITCH_BEND_RANGE), p) + 0.0f;
  return p < -127.0f ? -127.0f : fminf(p, 256.0f);
}

static const float kFixedMulti[6] = {0.0f, 0.001f, 0.01f, 0.1f, 1.0f, 10.0f};

/* An operator's frequency ratio, or in fixed mode its frequency in Hz.
 */
static float op_ratio(const le_operator* d, const le_operator_voice* v, int32_t op) {
  const float vc = opf(d, op, LE_OPERATOR_OP_VEL_COARSE) * 0.01f;
  const float vel = v->velocity * 0.007874016f;
  const int quant = opi(d, op, LE_OPERATOR_OP_VEL_COARSE_QUANTIZED);
  if (!opi(d, op, LE_OPERATOR_OP_FIXED_ON)) {
    const int32_t coarse = opi(d, op, LE_OPERATOR_OP_COARSE);
    float r = coarse == 0 ? 0.5f : (float)coarse;
    if (vc != 0.0f) {
      float add = vc * (vel * 16.0f);
      if (quant) add = (float)(int32_t)roundf(add);
      add = r + add;
      r = add < 0.5f ? 0.5f : fminf(add, 48.0f);
    }
    return fmaf(opf(d, op, LE_OPERATOR_OP_FINE) * 0.001f, r, r);
  }
  const float f0 = opf(d, op, LE_OPERATOR_OP_FIXED_FREQ) *
                   kFixedMulti[opi(d, op, LE_OPERATOR_OP_FIXED_MULTI)];
  float f = f0;
  if (vc != 0.0f) {
    const float w = vc > 0.0f ? vel : 1.0f - vel;
    f = f0 * exp2_linear(fabsf(vc) * w * 4.0f);
    if (quant && f0 != 0.0f) f = (float)(round((double)f / (double)f0) * (double)f0);
  }
  /* the Fixed route: 63.5 semitones a unit */
  const float fm = v->mod[DST_FIXED];
  if (fm != 0.0f) f = f * exp2f(fm / 0.18897638f);
  if (v->detune != 0.0f && f != 0.0f) {
    f = f * ((exp2_cubic((v->detune + 69.0f + -69.0f) / 12.0f) * 440.0f) / 440.0f);
  }
  return f;
}

/* An operator's level: Volume x the velocity and key scalings. */
static float op_level(const le_operator* d, const le_operator_voice* v, int32_t op) {
  const float vs = opf(d, op, LE_OPERATOR_OP_VEL_SCALE) * 0.01f;
  const float ks = opf(d, op, LE_OPERATOR_OP_KEY_SCALE) * 0.01f;
  float gv = 1.0f, gk = 1.0f;
  if (vs != 0.0f) {
    gv = fmaf(vs, v->velocity * 0.007874016f + -0.5f, 0.5f);
    gv = gv * (gv * 4.0f);
  }
  if (ks != 0.0f) gk = exp2_linear(ks * ((float)v->key + -60.0f) * 0.083333336f);
  return gv * (gk * opf(d, op, LE_OPERATOR_OP_VOLUME));
}

/* Tone's cutoff in Hz: 30 Hz to 22 kHz on a log scale. */
static float tone_hz(float tone) {
  const double lo = log10(30.0);
  const double span = 1.0 / log10(22000.0 / 30.0);
  const double hz = op_exp10(lo + (double)tone / ((1.0 - 0.0) * span));
  const double c = hz <= 22000.0 ? hz : 22000.0;
  return (float)(30.0 <= hz ? c : 30.0);
}

/* An operator's input filter: Tone's low-pass folded with the phase's
 * difference, or for a feedback operator the FIR on its own last outputs.
 */
static void osc_filter(le_operator_osc* o, int fb, float fb_amount, float tone, float rate) {
  if (fb) {
    const float k = fb_amount * (float)N_TABLE * -2.0f;
    o->b0 = k * 0.75f;
    o->b1 = k * -0.5f;
    o->b2 = k * -0.25f;
    o->a1 = 0.0f;
    return;
  }
  const float k = (float)N_TABLE * -2.0f;
  const float t = tanf((tone * 3.1415927f) / rate);
  const float den = 1.0f / t + 1.0f;
  o->b0 = k / den;
  o->b1 = 0.0f;
  o->b2 = -o->b0;
  o->a1 = (1.0f - 1.0f / t) / den;
}

/* Every operator's increment, table, filter and level for the voice's
 * current pitch. */
static void voice_oscs(le_operator* d, le_operator_voice* v) {
  const int32_t aa = aa_on(d);
  const float rate = engine_rate(d);
  const int32_t alg = vi(d, LE_OPERATOR_ALGORITHM);
  float tone = tone_hz(v->mod[DST_TONE]);
  tone = tone <= rate * 0.5f ? tone : rate * 0.5f;
  v->hz = note_hz(voice_pitch(d, v));
  v->aa = aa;
  v->alg = alg;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    const le_operator_wave* w = op_wave(d, op);
    o->wave = d->wave_serial[op];
    o->base = (w->freq_mult * (float)N_TABLE) / ((float)d->sample_rate * (aa ? 2.0f : 1.0f));
    o->ratio = op_ratio(d, v, op);
    const float f = opi(d, op, LE_OPERATOR_OP_FIXED_ON) ? o->ratio : v->hz * o->ratio;
    o->inc = w->white ? 1.0f : f * o->base;
    o->table = pick_table(w, o->inc, aa);
    o->gain = aa && w->white ? 1.4142135f : w->gain;
    o->fixed = opi(d, op, LE_OPERATOR_OP_FIXED_ON);
    o->on = opi(d, op, LE_OPERATOR_OP_ON);
    o->level = op_level(d, v, op);
    const float fb = (v->mod[DST_FEEDBACK] * opf(d, op, LE_OPERATOR_OP_FEEDBACK)) * 0.01f * 0.3333f;
    osc_filter(o, kIn[alg][op] == FB_IN, fb, tone, rate);
    v->env[op].early = is_carrier(alg, op);
  }
  v->tone_in = v->mod[DST_TONE];
  v->fb_in = v->mod[DST_FEEDBACK];
  v->fixed_in = v->mod[DST_FIXED];
}

/* ---- the LFO ---- */

/* The LFO's rate in Hz, and the free-running rate (no key scaling, no
 * modulation). */
static float lfo_rate(const le_operator* d, int32_t key, float mod, float* free_hz) {
  const int32_t range = vi(d, LE_OPERATOR_LFO_RANGE);
  float n, n_free;
  if (range < 2) {
    n_free = (range == 0 ? -104.0f : 0.0f) + vf(d, LE_OPERATOR_LFO_RATE);
    n = n_free + vf(d, LE_OPERATOR_LFO_RATE_KEY) * ((float)key + -60.0f);
  } else {
    static const double kBeats[15] = {1.0 / 12, 0.125, 1.0 / 6, 0.25, 1.0 / 3, 0.5, 2.0 / 3, 1.0,
                                      4.0 / 3, 2.0, 4.0, 6.0, 8.0, 12.0, 16.0};
    const float hz = (float)((double)(d->bpm / 60.0f) / kBeats[vi(d, LE_OPERATOR_LFO_SYNCED_RATE)]);
    n = n_free = hz_note(hz);
  }
  *free_hz = note_hz(n_free);
  return note_hz(n) * exp2_linear(mod * 8.0f);
}

/* The LFO's coefficients for `hz` (0.001.. 18500): the table step, the
 * shape's one-pole (cutoff 16 x the rate, at least 200 Hz), the S&H step and
 * the noise band-pass around the rate (at least 5 Hz), an octave wide.
 */
static void lfo_set_hz(le_operator_voice* v, float hz, float rate) {
  hz = hz < 0.001f ? 0.001f : fminf(hz, 18500.0f);
  v->lfo_hz = hz;
  v->lfo_inc = (hz * 512.0f) / rate;
  /* the one-pole is designed for 44.1 kHz whatever the rate */
  const float design = 44100.0f;
  float fc = fmaxf(hz * 16.0f, 200.0f);
  if (design * 0.5f < fc) fc = design * 0.5f;
  const float t = tanf((fc * 3.1415927f) / design);
  const float inv = 1.0f / t;
  const float den = inv + 1.0f;
  v->lfo_pb = 1.0f / den;
  v->lfo_pa = (1.0f - inv) / den;
  v->sh_inc = hz / rate;
  float w = fmaxf(hz, 5.0f) * 6.2831855f * (1.0f / rate);
  w = fminf(w, 2.984513f);
  const float sn = sinf(w), cs = cosf(w);
  const float alpha = sn * sinhf((w * 0.3465736f) / sn);
  const float norm = 1.0f / (alpha + 1.0f);
  v->nz[0] = alpha * norm;
  v->nz[1] = 0.0f;
  v->nz[2] = -(alpha * norm);
  v->nz[3] = cs * -2.0f * norm;
  v->nz[4] = (1.0f - alpha) * norm;
}

static void lfo_setup(le_operator* d, le_operator_voice* v) {
  const int32_t type = vi(d, LE_OPERATOR_LFO_TYPE);
  v->lfo_kind = vi(d, LE_OPERATOR_LFO_ON) ? (type == 6 ? 3 : type == 5 ? 2 : 1) : 0;
  v->lfo_table = g_lfo_tables[type <= 4 ? type : 0];
  float free_hz;
  lfo_set_hz(v, lfo_rate(d, v->key, v->mod[DST_LFO_RATE], &free_hz), (float)d->sample_rate);
  v->lfo_free_hz = free_hz;
  const float amount = vf(d, LE_OPERATOR_LFO_AMOUNT);
  const float a = amount * amount * vf(d, LE_OPERATOR_LFO_AMOUNT_A) * 0.01f;
  v->lfo_amount_a = a + a;
  const float g = (v->velocity * 0.007874016f + -0.5f) * vf(d, LE_OPERATOR_LFO_AMOUNT_VEL) + 0.5f;
  v->lenv.scale = v->mod[DST_LFO_AMOUNT] * g * g * 4.0f;
}

/* The LFO's start: its phase (0, or the free-running phase), a fresh S&H
 * value, its envelope, and one step of its shape. */
static void lfo_start(le_operator* d, le_operator_voice* v) {
  memset(v->nz + 5, 0, sizeof(float) * 4);
  v->lfo_x0 = v->lfo_x1 = v->lfo_y = 0.0f;
  float u = 0.0f;
  int draw = 1;
  if (!vi(d, LE_OPERATOR_LFO_RETRIGGER)) {
    u = (float)fmod(d->lfo_free, 1.0);
    if (v->sh_phase < 0.5f) draw = 0;
  }
  v->lfo_phase = 512.0f * u;
  if (draw) v->sh_val = lcg_bipolar(&v->rng);
  v->sh_phase = fmodf(u, 0.5f);
  const env_par p = env_par_at(d, LE_OPERATOR_LFO_ENV);
  env_note_on(&v->lenv, &p, env_rate_ms(d, 0), d->clock, d->bpm, d->sample_rate);
  float s = 0.0f;
  if (v->lfo_kind == 3) {
    float* z = v->nz;
    const float x = lcg_bipolar(&v->rng) * 4.0f;
    const float y = fmaf(-z[4], z[8], fmaf(-z[3], z[7], fmaf(z[2], z[6], fmaf(z[0], x, z[1] * z[5]))));
    z[5] = x;
    z[6] = 0.0f;
    z[7] = y;
    z[8] = 0.0f;
    s = y;
  } else if (v->lfo_kind == 2) {
    float ph = v->sh_phase;
    if (0.5f <= ph) {
      ph = fmodf(ph, 0.5f);
      v->sh_val = lcg_bipolar(&v->rng);
    }
    v->sh_phase = v->sh_inc + ph;
    s = v->sh_val;
  } else {
    const float p = v->lfo_phase + v->lfo_inc;
    const int32_t idx = 511 & (int32_t)p;
    s = v->lfo_table[idx];
    v->lfo_phase = (p - (float)(int32_t)p) + (float)idx;
    const float x = s * v->lfo_pb;
    v->lfo_x0 = v->lfo_x1 = x;
    v->lfo_y = s;
  }
  v->lfo = s * v->lenv.y;
  v->lfo_a = v->lfo * v->lfo_amount_a;
}

/* ---- the pitch envelope ---- */

/* Its levels as frequency ratios: 2^(level x amount x amount A / 12).
 */
static env_par penv_par(const le_operator* d, const le_operator_voice* v) {
  env_par p = env_par_at(d, LE_OPERATOR_PITCH_ENV);
  const float a = vf(d, LE_OPERATOR_PITCH_ENV_AMOUNT);
  const float b = vf(d, LE_OPERATOR_PITCH_ENV_AMOUNT_A) * 0.01f;
  const float m = v->mod[DST_PITCH_ENV];
  float* lv[4] = {&p.al, &p.dl, &p.sl, &p.rl};
  for (int32_t i = 0; i < 4; ++i) *lv[i] = exp2_linear(a * *lv[i] * b * m * 0.083333336f);
  return p;
}
/* The event copy's levels: the pitch envelope's / 48. */
static env_par aenv_par(const le_operator* d) {
  env_par p = env_par_at(d, LE_OPERATOR_PITCH_ENV);
  float* lv[4] = {&p.al, &p.dl, &p.sl, &p.rl};
  for (int32_t i = 0; i < 4; ++i) *lv[i] = *lv[i] * 0.020833334f;
  return p;
}

/* ---- the filter ---- */

/* The circuits. */
enum { CIRC_CLEAN = 0, CIRC_OSR, CIRC_MS2, CIRC_SMP, CIRC_PRD };

static void morph_weights(float m, float* w) {
  m = m - floorf(m);
  const float u = 4.0f * m;
  const float cl = clampf(fabsf(u - 1.5f) - 0.5f, 0.0f, 1.0f);
  const float ch = clampf(1.5f - fabsf(u - 2.5f), 0.0f, 1.0f);
  const float s = cl + ch;
  w[0] = cl;
  w[1] = sqrtf(fmaxf(0.0f, 1.0f - s * s));
  w[2] = ch;
}

static float clean_pick(int32_t type, const float* w, float l, float b, float h) {
  switch (type) {
    case 0: return l;
    case 1: return h;
    case 2: return b;
    case 3: return l + h;
    default: return fmaf(w[2], h, fmaf(w[0], l, w[1] * b));
  }
}

/* ---- the filter's circuits ----
 *
 * OSR, MS2, SMP and PRD are circuit models solved per sample in double
 * precision: op-amp, OTA and buffer stages around trapezoidal capacitor
 * companions, each nonlinear part linearised about the last estimate and
 * the network solved twice a sample (the ladders' rest point eight times).
 * The op-amp, diode and buffer curves are cubic segments of the ratio
 * y/x over a range, straight lines beyond it; the OTAs' curve is
 * h(z) = z (1 - z^2/4 + z|z|/16), its ratio in single precision. Each
 * circuit keeps a fixed operation order and precision; its renders null
 * against Live's (see the behavior doc's "Filter and shaper"). */

/* 24 cubic segments: c0, c1, c2, c3 */
static const float kOpampRows[24][4] = {
    {0x1p+0f, 0x0p+0f, 0x1.2d0d02p-26f, -0x1.2d0d02p-26f},
    {0x1p+0f, -0x1.2d0d02p-26f, -0x1.2d0d04p-25f, 0x1.c39384p-25f},
    {0x1p+0f, 0x1.2d0d04p-24f, 0x1.076b62p-23f, -0x1.9df1e4p-23f},
    {0x1p+0f, -0x1.1a3c32p-22f, -0x1.e93524p-22f, 0x1.81b8acp-21f},
    {0x1p+0f, 0x1.076b62p-20f, 0x1.c847b8p-20f, -0x1.67d98ep-19f},
    {0x1p+0f, -0x1.eb8f3ep-19f, -0x1.a9b466p-18f, 0x1.4fbe02p-17f},
    {0x1p+0f, 0x1.caa1d2p-17f, 0x1.8d2feap-16f, -0x1.39406ap-15f},
    {0x1p+0f, -0x1.abe8dep-15f, -0x1.7294a4p-14f, 0x1.24448ap-13f},
    {0x1p+0f, 0x1.8f3ec2p-13f, 0x1.59c1a6p-12f, -0x1.10b084p-11f},
    {0x1p+0f, -0x1.748034p-11f, -0x1.42985cp-10f, 0x1.fcd63cp-10f},
    {0x1.fffffep-1f, 0x1.5b88f2p-9f, 0x1.2cfa96p-8f, -0x1.e3f20ep-8f},
    {0x1.ffed98p-1f, -0x1.520e42p-7f, -0x1.1fb6e4p-6f, -0x1.d9312cp-10f},
    {0x1.f0bb1p-1f, -0x1.a09712p-5f, -0x1.78701ep-6f, 0x1.519cb6p-7f},
    {0x1.d0349p-1f, -0x1.0de8d2p-4f, 0x1.03f5eap-7f, -0x1.04222ep-9f},
    {0x1.b1832cp-1f, -0x1.ca9d18p-5f, 0x1.03712p-9f, 0x1.e37ffep-12f},
    {0x1.96193cp-1f, -0x1.9ed9f4p-5f, 0x1.b8c11ep-9f, -0x1.2e4abp-12f},
    {0x1.7dbe94p-1f, -0x1.6ed792p-5f, 0x1.47651cp-9f, -0x1.5d52bap-14f},
    {0x1.680d94p-1f, -0x1.47f6eap-5f, 0x1.26a55cp-9f, -0x1.ea134ep-14f},
    {0x1.54a57cp-1f, -0x1.26015cp-5f, 0x1.f16718p-10f, -0x1.672a5cp-14f},
    {0x1.4332ep-1f, -0x1.0905aap-5f, 0x1.ae0f26p-10f, -0x1.38b4d4p-14f},
    {0x1.336fc8p-1f, -0x1.dff38cp-6f, 0x1.736d4p-10f, -0x1.014f76p-14f},
    {0x1.2521d6p-1f, -0x1.b489d2p-6f, 0x1.432e5ap-10f, -0x1.b1463p-15f},
    {0x1.18185ap-1f, -0x1.8eadfp-6f, 0x1.1a8fc4p-10f, -0x1.6c73b4p-15f},
    {0x1.0c2a8p-1f, -0x1.6d7ea6p-6f, 0x1.f0c9d8p-11f, -0x1.353da6p-15f},
};
/* 32 cubic segments: c0, c1, c2, c3 */
static const float kMs2DiodeRows[32][4] = {
    {0x1.18601p+0f, 0x1.e815eep-6f, 0x1.b64114p-10f, 0x1.bb75bap-14f},
    {0x1.2074e6p+0f, 0x1.120838p-5f, 0x1.04b394p-9f, 0x1.17de28p-13f},
    {0x1.29904p+0f, 0x1.35e646p-5f, 0x1.392d3cp-9f, 0x1.664d2ep-13f},
    {0x1.33e73cp+0f, 0x1.613ed4p-5f, 0x1.7c5bb4p-9f, 0x1.cffdd8p-13f},
    {0x1.3fbdep+0f, 0x1.963a44p-5f, 0x1.d35b4cp-9f, 0x1.303d7ep-12f},
    {0x1.4d6c64p+0f, 0x1.d7c72p-5f, 0x1.22b92ep-8f, 0x1.90d554p-12f},
    {0x1.5d6664p+0f, 0x1.14ed36p-4f, 0x1.6de12ep-8f, 0x1.0a2128p-11f},
    {0x1.70445cp+0f, 0x1.48e622p-4f, 0x1.d1ad9cp-8f, 0x1.4e3a88p-11f},
    {0x1.86ce32p+0f, 0x1.8af134p-4f, 0x1.2781c8p-7f, 0x1.94ca16p-11f},
    {0x1.a1fee4p+0f, 0x1.de4e64p-4f, 0x1.7367acp-7f, 0x1.281b3ep-12f},
    {0x1.c2dd1ap+0f, 0x1.1f505p-3f, 0x1.8f2a3ap-7f, -0x1.5cd808p-10f},
    {0x1.e98e42p+0f, 0x1.490888p-3f, 0x1.0c5938p-7f, -0x1.9ca3b8p-7f},
    {0x1.08c76p+1f, 0x1.1d34fcp-3f, -0x1.e4c8fap-6f, -0x1.440ac8p-8f},
    {0x1.162f18p+1f, 0x1.0b4374p-4f, -0x1.6be888p-5f, 0x1.8a2f6ap-7f},
    {0x1.1a63cp+1f, 0x1.99659ep-7f, -0x1.1113e2p-7f, 0x1.1c8a14p-9f},
    {0x1.1b3334p+1f, 0x1.3295ap-9f, -0x1.dd62ap-10f, 0x1.d50d28p-12f},
    {0x1.1b52d6p+1f, 0x1.45fbc8p-15f, -0x1.f6630ap-12f, -0x1.aabe92p-12f},
    {0x1.1b3714p+1f, -0x1.18884ap-9f, -0x1.bda7bp-10f, -0x1.ac11bep-10f},
    {0x1.1a83bap+1f, -0x1.5612a6p-7f, -0x1.b0773ap-8f, -0x1.57af6ep-7f},
    {0x1.16fdbcp+1f, -0x1.c3660cp-5f, -0x1.37d27ap-5f, 0x1.73e1cp-10f},
    {0x1.0b3f56p+1f, -0x1.040b76p-3f, -0x1.14f55p-5f, 0x1.a2fbcap-7f},
    {0x1.f09b8cp+0f, -0x1.3ff6e8p-3f, 0x1.2a3c3cp-8f, 0x1.2556b4p-9f},
    {0x1.ca5996p+0f, -0x1.1f9314p-3f, 0x1.711f24p-7f, -0x1.5d6ca2p-14f},
    {0x1.a943fcp+0f, -0x1.e3e46ep-4f, 0x1.68ee9ap-7f, -0x1.617b06p-11f},
    {0x1.8dab64p+0f, -0x1.91f1aap-4f, 0x1.26a788p-7f, -0x1.418e68p-11f},
    {0x1.76b166p+0f, -0x1.4fd12p-4f, 0x1.d4b9a8p-8f, -0x1.056ad6p-11f},
    {0x1.63686p+0f, -0x1.1b5a6cp-4f, 0x1.72b198p-8f, -0x1.904abap-12f},
    {0x1.530c66p+0f, -0x1.e36a3p-5f, 0x1.27a396p-8f, -0x1.32029cp-12f},
    {0x1.450598p+0f, -0x1.a0ad5ap-5f, 0x1.dc8632p-9f, -0x1.d5462ep-13f},
    {0x1.38dfc6p+0f, -0x1.6a9c66p-5f, 0x1.848908p-9f, -0x1.6ba0e6p-13f},
    {0x1.2e41cap+0f, -0x1.3e4e28p-5f, 0x1.405adep-9f, -0x1.1cc548p-13f},
    {0x1.24e6ap+0f, -0x1.19991cp-5f, 0x1.0af5ep-9f, -0x1.c414dp-14f},
};
/* 24 cubic segments: c0, c1, c2, c3 */
static const float kMs2BufferRows[24][4] = {
    {0x1.341d72p-1f, 0x1.dd46b8p-5f, 0x1.60144ep-8f, 0x1.c99884p-11f},
    {0x1.55246cp-1f, 0x1.255f78p-4f, 0x1.05d6cp-7f, 0x1.8f48aep-12f},
    {0x1.7e19ap-1f, 0x1.6b8302p-4f, 0x1.2b459p-7f, 0x1.027dccp-8f},
    {0x1.b23c12p-1f, 0x1.e6cbfep-4f, 0x1.578122p-6f, -0x1.0722fep-5f},
    {0x1.e95f6ap-1f, 0x1.07d81p-4f, -0x1.34d436p-4f, 0x1.d79688p-6f},
    {0x1.f27c9ap-1f, -0x1.f73e2cp-16f, 0x1.66e58ap-7f, -0x1.578eaap-8f},
    {0x1.f56524p-1f, 0x1.92f2e8p-8f, -0x1.38e0ecp-8f, 0x1.cfe8fep-10f},
    {0x1.f7013ep-1f, 0x1.f47f4p-10f, 0x1.186e98p-11f, -0x1.75cedap-12f},
    {0x1.f812dep-1f, 0x1.f492b4p-10f, -0x1.1847aep-11f, 0x1.34a68ap-13f},
    {0x1.f8da6p-1f, 0x1.50097cp-10f, -0x1.86562ep-14f, -0x1.bbf3c4p-17f},
    {0x1.f97476p-1f, 0x1.14d6fep-10f, -0x1.1668ccp-13f, 0x1.5fd2fep-16f},
    {0x1.f9f03cp-1f, 0x1.bf756p-11f, -0x1.24f358p-14f, -0x1.aadf84p-19f},
    {0x1.fa5686p-1f, 0x1.7137ecp-11f, -0x1.4cf84cp-14f, 0x1.202f5cp-15f},
    {0x1.faaceep-1f, 0x1.5402bap-11f, 0x1.8d3af4p-16f, -0x1.bbabbp-14f},
    {0x1.faf72cp-1f, 0x1.8cec0cp-12f, -0x1.33ed16p-12f, 0x1.ac782ap-12f},
    {0x1.fb37dap-1f, 0x1.0a9e98p-10f, 0x1.e8bdb4p-11f, -0x1.8cfa84p-10f},
    {0x1.fb70dcp-1f, -0x1.b3933ep-10f, -0x1.d94858p-9f, 0x1.72e6p-8f},
    {0x1.fba396p-1f, 0x1.09426cp-7f, 0x1.b606eap-7f, -0x1.59f4c6p-6f},
    {0x1.fbd114p-1f, -0x1.d33632p-6f, -0x1.996d6ep-5f, 0x1.8efedap-7f},
    {0x1.d9dc88p-1f, -0x1.789b68p-4f, -0x1.b8b92ap-7f, 0x1.3db68ep-7f},
    {0x1.a8dd1p-1f, -0x1.6fa53ep-4f, 0x1.00354p-6f, -0x1.dd816cp-9f},
    {0x1.810c9p-1f, -0x1.1c4ecp-4f, 0x1.3492dcp-8f, 0x1.16d37p-12f},
    {0x1.600ebap-1f, -0x1.e4efd4p-5f, 0x1.68da8p-8f, -0x1.2dcd8cp-11f},
    {0x1.4445fep-1f, -0x1.98ded8p-5f, 0x1.ef5ad8p-9f, -0x1.9980bap-13f},
};
/* 32 cubic segments: c0, c1, c2, c3 */
static const float kOsrDiodeRows[32][4] = {
    {0x1.981c8ep-1f, -0x1.68f16cp-7f, -0x1.47538ep-11f, -0x1.547894p-15f},
    {0x1.9221a2p-1f, -0x1.95d948p-7f, -0x1.872a2ap-11f, -0x1.b272d2p-15f},
    {0x1.8b61a8p-1f, -0x1.cbd5e6p-7f, -0x1.d89fb2p-11f, -0x1.1a8eb4p-14f},
    {0x1.83b354p-1f, -0x1.06c49ap-6f, -0x1.214a9ap-10f, -0x1.74e386p-14f},
    {0x1.7ae0e2p-1f, -0x1.2f4c98p-6f, -0x1.673544p-10f, -0x1.fae754p-14f},
    {0x1.70a30cp-1f, -0x1.6223f6p-6f, -0x1.c640a4p-10f, -0x1.5833aap-13f},
    {0x1.649948p-1f, -0x1.a2fd42p-6f, -0x1.23aa02p-9f, -0x1.f3ce3ap-13f},
    {0x1.563e78p-1f, -0x1.f79e96p-6f, -0x1.8160acp-9f, -0x1.652364p-12f},
    {0x1.44d37ep-1f, -0x1.345a36p-5f, -0x1.03a6f8p-8f, -0x1.14c544p-11f},
    {0x1.2f415cp-1f, -0x1.823d32p-5f, -0x1.6b70f2p-8f, -0x1.94cf26p-11f},
    {0x1.13e172p-1f, -0x1.f01326p-5f, -0x1.019f5p-7f, -0x1.6a4d94p-10f},
    {0x1.e04938p-2f, -0x1.496d0ap-4f, -0x1.897c68p-7f, -0x1.5e528ep-10f},
    {0x1.8043cp-2f, -0x1.bc3802p-4f, -0x1.066daep-6f, -0x1.2ad962p-9f},
    {0x1.fcf264p-3f, -0x1.2db99ep-3f, -0x1.767f32p-6f, 0x1.72b0bap-6f},
    {0x1.9d7deep-4f, -0x1.005724p-3f, 0x1.70c97ep-5f, -0x1.74f2d8p-10f},
    {0x1.3d8264p-6f, -0x1.42c05cp-5f, 0x1.4dd2b8p-5f, -0x1.cc3654p-7f},
    {0x1.b62fd4p-8f, -0x1.0ea246p-15f, -0x1.6ac0bep-10f, 0x1.d3e6acp-7f},
    {0x1.404beep-6f, 0x1.47fd4cp-5f, 0x1.5396fap-5f, 0x1.1cd8d2p-10f},
    {0x1.a25082p-4f, 0x1.0277e6p-3f, 0x1.6e4b4ep-5f, -0x1.7371c6p-6f},
    {0x1.00626p-2f, 0x1.2e52e2p-3f, -0x1.7dbeb6p-6f, 0x1.3e16dcp-9f},
    {0x1.822c14p-2f, 0x1.bb988cp-4f, -0x1.067624p-6f, 0x1.5dadf4p-10f},
    {0x1.e20882p-2f, 0x1.48c1a2p-4f, -0x1.89cb0cp-7f, 0x1.6c5cbcp-10f},
    {0x1.14ab78p-1f, 0x1.eec67p-5f, -0x1.012846p-7f, 0x1.942286p-11f},
    {0x1.2ff846p-1f, 0x1.8123ecp-5f, -0x1.6ac398p-8f, 0x1.14aa34p-11f},
    {0x1.457a28p-1f, 0x1.336bp-5f, -0x1.0303c6p-8f, 0x1.64719cp-12f},
    {0x1.56d75ep-1f, 0x1.f6097p-6f, -0x1.805cfp-9f, 0x1.f2c442p-13f},
    {0x1.65267ap-1f, 0x1.a1a2cep-6f, -0x1.22d824p-9f, 0x1.576878p-13f},
    {0x1.71262ep-1f, 0x1.60f938p-6f, -0x1.c4e91cp-10f, 0x1.f9949ep-14f},
    {0x1.7b5b5p-1f, 0x1.2e48d2p-6f, -0x1.661d3ep-10f, 0x1.73dfecp-14f},
    {0x1.842628p-1f, 0x1.05e0cap-6f, -0x1.206342p-10f, 0x1.19c0bcp-14f},
    {0x1.8bcdcap-1f, 0x1.ca4348p-7f, -0x1.d71e3ep-11f, 0x1.b12aecp-15f},
    {0x1.9287d4p-1f, 0x1.9473p-7f, -0x1.85e632p-11f, 0x1.5375bap-15f},
};
/* 24 cubic segments: c0, c1, c2, c3 */
static const float kOsrBufferRows[24][4] = {
    {0x1.30880ep-1f, 0x1.d7b9a8p-5f, 0x1.4b5a2p-8f, 0x1.24aab4p-10f},
    {0x1.512cb2p-1f, 0x1.230018p-4f, 0x1.136d14p-7f, -0x1.93b928p-12f},
    {0x1.79a7f2p-1f, 0x1.632032p-4f, 0x1.db277p-8f, 0x1.b6717ep-8f},
    {0x1.ad2f2ap-1f, 0x1.f0ba68p-4f, 0x1.bf9efap-6f, -0x1.20ada6p-5f},
    {0x1.e73894p-1f, 0x1.1f856cp-4f, -0x1.411cbap-4f, 0x1.e00532p-6f},
    {0x1.f205d4p-1f, 0x1.53f6cep-10f, 0x1.373956p-7f, -0x1.3397c6p-8f},
    {0x1.f52586p-1f, 0x1.971bbcp-8f, -0x1.2c54a6p-8f, 0x1.b5edf8p-10f},
    {0x1.f6d60ap-1f, 0x1.0dc9d6p-9f, 0x1.c1dd5p-12f, -0x1.4eaf56p-12f},
    {0x1.f7f23ap-1f, 0x1.00bf6ap-9f, -0x1.151858p-11f, 0x1.276778p-13f},
    {0x1.f8c02ap-1f, 0x1.5b2d46p-10f, -0x1.bc55f6p-14f, -0x1.4b7ccp-17f},
    {0x1.f95e92p-1f, 0x1.1bdd9cp-10f, -0x1.1c525ep-13f, 0x1.5a9498p-16f},
    {0x1.f9dd72p-1f, 0x1.ca0ff6p-11f, -0x1.34b54cp-14f, -0x1.ed962cp-20f},
    {0x1.fa4612p-1f, 0x1.79fe42p-11f, -0x1.4bd856p-14f, 0x1.05ffe4p-15f},
    {0x1.fa9e4ap-1f, 0x1.582828p-11f, 0x1.e93bf6p-17f, -0x1.880762p-14f},
    {0x1.fae9fep-1f, 0x1.a8de86p-12f, -0x1.16bbaap-12f, 0x1.7ce25p-12f},
    {0x1.fb2bdep-1f, 0x1.f90712p-11f, 0x1.aff5a4p-11f, -0x1.607d62p-10f},
    {0x1.fb65ep-1f, -0x1.74fefap-10f, -0x1.a4beaap-9f, 0x1.49680ep-8f},
    {0x1.fb9972p-1f, 0x1.da39c4p-8f, 0x1.84ec6cp-7f, -0x1.333d46p-6f},
    {0x1.fbc7acp-1f, -0x1.9e3cf2p-6f, -0x1.6ba0ccp-5f, 0x1.11293cp-7f},
    {0x1.dc605cp-1f, -0x1.6cc092p-4f, -0x1.3d83bep-6f, 0x1.9088f8p-7f},
    {0x1.ab1e5p-1f, -0x1.754f14p-4f, 0x1.1b49b6p-6f, -0x1.1b816cp-8f},
    {0x1.8317b8p-1f, -0x1.1cd27ep-4f, 0x1.1aa29ap-8f, 0x1.d2f9cap-12f},
    {0x1.61ed0ep-1f, -0x1.e80a7ap-5f, 0x1.72317p-8f, -0x1.48dc1ep-11f},
    {0x1.45fe92p-1f, -0x1.9ae87p-5f, 0x1.edbdc8p-9f, -0x1.79bcp-13f},
};

typedef struct {
  double lo, hi, slope_lo, slope_hi, offset, last, scale;
  const float (*rows)[4];
} op_curve;

static op_curve curve_make(const float (*rows)[4], int n, float lo, float hi, float slo, float shi, float off) {
  op_curve s;
  s.lo = lo; s.hi = hi; s.slope_lo = slo; s.slope_hi = shi; s.offset = off;
  s.last = (double)(n - 1);
  s.scale = (double)n / ((double)hi - (double)lo);
  s.rows = rows;
  return s;
}

/* the segment cubic at t = (x - lo) * scale, x within [lo, hi] */
static double curve_cubic(const op_curve* s, double t) {
  const int32_t i = (int32_t)(float)fmin(t, s->last);
  const float f = (float)(t - (double)(float)i);
  const float* c = s->rows[i];
  return (double)((c[0] + f * c[1]) + (f * f) * (c[2] + f * c[3]));
}

/* the curve's ratio p at x and the line's offset there, so that
 * shape(x) = offset_term + x_clamped * p */
static double curve_at(const op_curve* s, double x, double* p) {
  const double xc = fmin(fmax(x, s->lo), s->hi);
  *p = curve_cubic(s, (xc - s->lo) * s->scale);
  return ((s->offset + fmin(x - s->lo, 0.0) * s->slope_lo) + fmax(x - s->hi, 0.0) * s->slope_hi) + xc * *p;
}

/* the odd shaper on |x| (the input op-amp) */
static double curve_odd(const op_curve* s, double x) {
  const double a = fabs(x);
  const double sg = copysign(1.0, x);
  const double ac = fmin(a, s->hi);
  const double t = ac * s->scale;
  const int32_t i = (int32_t)(float)fmin(fmax(t, 0.0), s->last);
  const float f = (float)(t - (double)(float)i);
  const float* c = s->rows[i];
  const float p = (c[0] + f * c[1]) + (f * f) * (c[2] + f * c[3]);
  return (fmax(a - s->hi, 0.0) * sg * s->slope_hi + s->offset) + (ac * sg) * (double)p;
}

static op_curve g_opamp, g_ms2_diode, g_ms2_buffer, g_osr_diode, g_osr_buffer;
static void circ_tables(void) {
  g_opamp = curve_make(kOpampRows, 24, 0.0f, 10.0f, 0.00979988649f, 0.00979988649f, 0.0f);
  g_ms2_diode = curve_make(kMs2DiodeRows, 32, -3.0f, 3.0f, 0.618569732f, 0.621704221f, 0.0f);
  g_ms2_buffer = curve_make(kMs2BufferRows, 24, -6.8f, 9.0f, -1.01926485e-08f, 1.58782332e-05f, -0.894385993f);
  g_osr_diode = curve_make(kOsrDiodeRows, 32, -2.0f, 2.0f, 0.992188334f, 0.992221415f, 0.0f);
  g_osr_buffer = curve_make(kOsrBufferRows, 24, -6.8f, 9.0f, 0.0f, 1.58945913e-05f, -0.950995088f);
}

/* the OTA's linearised transconductance at z: h(z) = z L(z) */
static float ota_secant(float z) {
  return ((z * z) * -0.25f + 1.0f) + z * ((z * fabsf(z)) * 0.0625f);
}

/* ---- MS2: Sallen-Key, two OTAs, buffers, diode feedback ---- */

static void ms2_setup(le_op_ms2* s, double fs, double inject_c, double inject_1, double inject_2) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 2.2e-9, c2 = 2.2e-9, c_out = 1e-5, c_min = 1e-15;
  const double r_in = 10000.0, r_out = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.69154; s->fb_scale = 0.91351; s->pi = 3.14159; s->vs = 5.1;
  s->inject_c = inject_c; s->inject_1 = inject_1; s->inject_2 = inject_2;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  s->g_cout = two * fmax(c_out, c_min) * fs;
  const double g_rin = 1.0 / fmax(r_in, r_min), g_rout = 1.0 / fmax(r_out, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.02038 / s->kappa;
  s->b_out = 1.0 / (s->g_cout + g_rout);
  s->a_out = s->g_cout * -s->b_out;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
}

static double tan_b(double a) {
  return (a * (a * a * -0.075021 + 1.00111)) / (a * a * -0.405097 + 1.0);
}

static void ms2_coefs(le_op_ms2* s, double fc, double q) {
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->g_c1 * tan_b(arg));
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double clampd(double x, double lo, double hi) { return fmin(fmax(x, lo), hi); }
static float clampf2(float x) { return fminf(fmaxf(x, -2.0f), 2.0f); }

static double ms2_tick(le_op_ms2* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double uc = s->inject_c * w, u1 = s->inject_1 * w, u2 = s->inject_2 * w;
  const double vin = s->s_in * -s->b_in - uc * s->a_in;
  const double cout = s->s_out * -s->b_out;
  const double v4 = s->vs * 4.0;
  double ve = s->vin, b1 = s->b1, nb1 = s->nb1, b2 = s->b2, nb2 = s->nb2, wo = s->wo, x_d = 0, v1 = 0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const double d1 = ve - nb1, d2 = nb1 - nb2;
    const double ad = s->kfb * wo + 0.009;
    const float z1 = clampf2((float)(d1 * s->kappa + 0.015));
    const float z2 = clampf2((float)(s->kappa * d2 + 0.01));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2, pd;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    const double kt = s->kfb * pd;
    const double beta = s->a_out * kt;
    const double bp2 = beta * p2;
    const double inv2 = 1.0 / (kl2 * p2 + s->g_c2);
    const double mu2 = s->g_c2 * -inv2;
    const double rho2 = kl2 * -p1 * inv2;
    const double t2 = bp2 * -rho2;
    const double inv1 = 1.0 / (kl1 * p1 + s->g_c1);
    const double a1 = inv1 * (((s->g * (double)(z1 * l1) - d1 * kl1) + s->s_1) - c1 * kl1);
    const double nr1 = inv1 * -kl1;
    const double mu1 = s->g_c1 * -inv1;
    const double a2 = inv2 * (s->s_2 + ((c1 - c2) * kl2 + (s->g * (double)(z2 * l2) - d2 * kl2)));
    const double t1 = t2 * -mu1;
    const double num = ((((((cout * kt + (vd - wo * kt)) - c2 * beta) + vin * (nr1 * t2)) -
                          u2 * (-t1 - bp2 * mu2)) - u1 * t1) - a1 * t2) - a2 * bp2;
    x_d = clampd(1.0 / (t1 + 1.0) * num, -s->vs, s->vs);
    v1 = (u1 - u2) + x_d;
    b1 = clampd((a1 - nr1 * vin) - mu1 * v1, -v4, v4);
    b2 = clampd((a2 - u2 * mu2) - rho2 * b1, -v4, v4);
    nb1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    wo = cout - s->a_out * nb2;
    ve = vin;
  }
  s->vin = vin; s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2; s->wo = wo; s->xd = x_d; s->v1 = v1;
  s->s_in = s->s_in + ((uc - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + ((b1 - v1) * s->g_c1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + ((b2 - u2) * s->g_c2 - s->s_2) * 2.0;
  s->s_out = s->s_out + ((nb2 - wo) * s->g_cout - s->s_out) * 2.0;
  return wo * s->inv_gi;
}

/* the circuit at rest for input x: eight passes from zero */
static void ms2_rest(le_op_ms2* s, double x) {
  s->s_in = s->s_1 = s->s_2 = s->s_out = 0.0;
  s->vin = s->b1 = s->nb1 = s->b2 = s->nb2 = s->wo = 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double uc = s->inject_c * w, u1 = s->inject_1 * w, u2 = s->inject_2 * w;
  const double v4 = s->vs * 4.0;
  double pd;
  const double xc = fmin(fmax(0.009, g_ms2_diode.lo), g_ms2_diode.hi);
  pd = curve_cubic(&g_ms2_diode, (xc - g_ms2_diode.lo) * g_ms2_diode.scale);
  const double vd = ((g_ms2_diode.offset + fmin(0.009 - g_ms2_diode.lo, 0.0) * g_ms2_diode.slope_lo) +
                     fmax(0.009 - g_ms2_diode.hi, 0.0) * g_ms2_diode.slope_hi) + xc * pd;
  double b1 = 0, nb1 = 0, b2 = 0, nb2 = 0, v1 = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const double d2 = nb1 - nb2;
    const float z1 = clampf2((float)(0.015 - s->kappa * nb1));
    const float z2 = clampf2((float)(s->kappa * d2 + 0.01));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    b1 = clampd((((s->g * (double)(z1 * l1) + nb1 * kl1) / kl1) - c1) / p1, -v4, v4);
    const double nb1n = c1 + b1 * p1;
    const double xd = clampd(vd, -s->vs, s->vs);
    b2 = clampd(((((s->g * (double)(z2 * l2) - d2 * kl2) / kl2) + nb1n) - c2) / p2, -v4, v4);
    const double nb2n = c2 + b2 * p2;
    v1 = (u1 - u2) + xd;
    nb1 = clampd(nb1n, s->buf_lo, s->buf_hi);
    nb2 = clampd(nb2n, s->buf_lo, s->buf_hi);
  }
  s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2;
  s->s_in = uc * s->g_cin;
  s->s_1 = (b1 - v1) * s->g_c1;
  s->s_2 = (b2 - u2) * s->g_c2;
  s->s_out = s->g_cout * nb2;
}


/* ---- MS2's high-pass: the same parts in the high-pass arrangement ---- */

static void ms2hp_setup(le_op_ms2hp* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c1 = 2.2e-9, c2 = 2.2e-9, c_out = 1e-5, c_min = 1e-15, r_out = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.37138; s->fb_scale = 0.91351; s->pi = 3.14159; s->vs = 5.1;
  const double two = 1.0 / half;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  s->g_cout = two * fmax(c_out, c_min) * fs;
  const double g_rout = 1.0 / fmax(r_out, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.00923 / s->kappa;
  s->b_out = 1.0 / (s->g_cout + g_rout);
  s->a_out = s->g_cout * -s->b_out;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
}

static void ms2hp_coefs(le_op_ms2hp* s, double fc, double q) {
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->g_c1 * tan_b(arg));
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double ms2hp_tick(le_op_ms2hp* s, double x) {
  const double u = curve_odd(&g_opamp, s->gi * x);
  const double cout = s->s_out * -s->b_out;
  const double v4 = s->vs * 4.0;
  double b1 = s->b1, nb1 = s->nb1, b2 = s->b2, nb2 = s->nb2, wo = s->wo, xd = s->xd;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const double d1 = xd - nb1;
    const double ad = s->kfb * wo + 0.009;
    const float z1 = clampf2((float)(d1 * s->kappa + 0.015));
    const float z2 = clampf2((float)(0.01 - s->kappa * nb2));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2, pd;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    const double kt = s->kfb * pd;
    const double beta = s->a_out * kt;
    const double bp2 = beta * p2;
    const double inv2 = 1.0 / (kl2 * p2 + s->g_c2);
    const double rho = s->g_c2 * (inv2 * -p1);
    const double t = bp2 * -rho;
    const double inv1 = 1.0 / (kl1 * p1 + s->g_c1);
    const double a2 = inv2 * ((s->s_2 + (c1 * s->g_c2 + (s->g * (double)(z2 * l2) + nb2 * kl2))) - c2 * kl2);
    const double a1 = inv1 * (((s->g * (double)(z1 * l1) - d1 * kl1) + s->s_1) - c1 * kl1);
    const double nr1 = inv1 * -kl1;
    const double q1 = u * (s->g_c1 * -inv1);
    const double num = (((cout * kt + (vd - wo * kt)) + t * (q1 - a1)) - c2 * beta) - bp2 * a2;
    xd = clampd(num / (1.0 - nr1 * t), -s->vs, s->vs);
    b1 = clampd((a1 - q1) - nr1 * xd, -v4, v4);
    b2 = clampd(a2 - rho * b1, -v4, v4);
    nb1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    wo = cout - s->a_out * nb2;
  }
  s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2; s->wo = wo; s->xd = xd;
  s->s_1 = s->s_1 + ((b1 - u) * s->g_c1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + ((b2 - nb1) * s->g_c2 - s->s_2) * 2.0;
  s->s_out = s->s_out + ((nb2 - wo) * s->g_cout - s->s_out) * 2.0;
  return wo * s->inv_gi;
}

static void ms2hp_rest(le_op_ms2hp* s, double x) {
  s->s_1 = s->s_2 = s->s_out = 0.0;
  s->b1 = s->nb1 = s->b2 = s->nb2 = s->wo = s->xd = 0.0;
  const double u = curve_odd(&g_opamp, s->gi * x);
  const double v4 = s->vs * 4.0;
  const double xc = fmin(fmax(0.009, g_ms2_diode.lo), g_ms2_diode.hi);
  const double pd = curve_cubic(&g_ms2_diode, (xc - g_ms2_diode.lo) * g_ms2_diode.scale);
  const double vd = ((g_ms2_diode.offset + fmin(0.009 - g_ms2_diode.lo, 0.0) * g_ms2_diode.slope_lo) +
                     fmax(0.009 - g_ms2_diode.hi, 0.0) * g_ms2_diode.slope_hi) + xc * pd;
  double xd = 0, b1 = 0, nb1 = 0, b2 = 0, nb2 = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const double d1 = xd - nb1;
    const float z1 = clampf2((float)(d1 * s->kappa + 0.015));
    const float z2 = clampf2((float)(0.01 - s->kappa * nb2));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    xd = clampd(vd, -s->vs, s->vs);
    b1 = clampd(((((s->g * (double)(z1 * l1) - d1 * kl1) / kl1) + xd) - c1) / p1, -v4, v4);
    const double nb1n = c1 + b1 * p1;
    b2 = clampd((((s->g * (double)(z2 * l2) + nb2 * kl2) / kl2) - c2) / p2, -v4, v4);
    const double nb2n = c2 + b2 * p2;
    nb1 = clampd(nb1n, s->buf_lo, s->buf_hi);
    nb2 = clampd(nb2n, s->buf_lo, s->buf_hi);
  }
  s->xd = xd; s->b1 = b1; s->nb1 = nb1; s->b2 = b2; s->nb2 = nb2;
  s->s_1 = (b1 - u) * s->g_c1;
  s->s_2 = (b2 - nb1) * s->g_c2;
  s->s_out = s->g_cout * nb2;
}


/* ---- OSR: a state-variable pair of OTAs with buffers and a diode damping
 * loop, the input and output AC-coupled ---- */

static void osr_setup(le_op_osr* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 1e-9, c2 = 1e-9, c_min = 1e-15, r_in = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.59076; s->damp = 0.01; s->peak_scale = 1.5; s->pi = 3.14159; s->vs = 5.2;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  const double g_rin = 1.0 / fmax(r_in, r_min);
  s->kappa = (q_e * 0.0049505) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.00934 / s->kappa;
  s->ig_c1 = 1.0 / s->g_c1;
  s->ig_c2 = 1.0 / s->g_c2;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_osr_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_osr_buffer, s->vs * 4.0, &p);
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w_lp = 1.0;
}

static void osr_coefs(le_op_osr* s, double fc, double fac, int second) {
  const double gf = s->g_ota * s->g_c1;
  (void)second;
  const double arg = fmin(fmax(s->pi * s->inv_fs * fmax(fc, 1.0), -1.54), 1.54);
  s->g = gf * tan_b(arg);
  s->k = (fac + fac) - s->damp;
  s->kg = s->kappa * s->g;
}

static double osr_tick(le_op_osr* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double vin = w * -s->a_in - s->b_in * s->s_in;
  double v = s->v, b1 = s->b1, nb1 = s->nb1, b2 = s->b2, nb2 = 0.0;
  double p2 = 0, c2 = 0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    double p1, pd;
    const double c1 = curve_at(&g_osr_buffer, b1, &p1) - b1 * p1;
    const float z1 = clampf2((float)(s->kappa * v));
    const float l1 = ota_secant(z1);
    const double kl1 = s->kg * (double)l1;
    const double a1 = ((s->g * (double)(z1 * l1) - v * kl1) + s->s_1) * s->ig_c1;
    const double m1 = s->ig_c1 * -kl1;
    const double cd = curve_at(&g_osr_diode, nb1, &pd) - nb1 * pd;
    const double kd = s->k + pd;
    const double n1 = vin - c1 * kd;
    const double n2 = kd * p1;
    const float z2 = clampf2((float)(s->kappa * nb1));
    const float l2 = ota_secant(z2);
    const double kl2 = s->kg * (double)l2;
    const double m2 = kl2 * -p1 * s->ig_c2;
    c2 = curve_at(&g_osr_buffer, b2, &p2) - b2 * p2;
    const double n3 = n2 - m2 * p2;
    const double a2 = s->ig_c2 * (s->s_2 + (c1 * kl2 + (s->g * (double)(z2 * l2) - nb1 * kl2)));
    const double num = (((n1 - a1 * n3) - c2) - a2 * p2) - cd;
    v = clampd(num / (1.0 - m1 * n3), -s->vs, s->vs);
    b1 = clampd(a1 - m1 * v, -s->vs, s->vs);
    nb1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    b2 = clampd(a2 - m2 * b1, -s->vs, s->vs);
  }
  nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
  s->v = v; s->b1 = b1; s->nb1 = nb1; s->b2 = b2;
  s->s_in = s->s_in + ((w - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + (s->g_c1 * b1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + (s->g_c2 * b2 - s->s_2) * 2.0;
  const double y = s->inv_gi * ((s->w_bp * nb1 + v * s->w_hp) + nb2 * s->w_lp);
  const double out = y * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (y - out) - s->s_dc;
  return out;
}

static void osr_rest(le_op_osr* s, double x) {
  s->s_in = s->s_1 = s->s_2 = 0.0;
  s->v = s->b1 = s->nb1 = s->b2 = 0.0;
  s->s_dc = s->dc_g * 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  double v = 0, b1 = 0, nb1 = 0, b2 = 0, nb2 = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const float z1 = clampf2((float)(s->kappa * v));
    const float z2 = clampf2((float)(s->kappa * nb1));
    const float l1 = ota_secant(z1), l2 = ota_secant(z2);
    double p1, p2, pd;
    const double c1 = curve_at(&g_osr_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_osr_buffer, b2, &p2) - b2 * p2;
    const double cd = curve_at(&g_osr_diode, nb1, &pd) - nb1 * pd;
    const double kl1 = s->kg * (double)l1, kl2 = s->kg * (double)l2;
    const double vn = clampd(-(s->g * (double)(z1 * l1) - v * kl1) / kl1, -s->vs, s->vs);
    b1 = clampd((-c1 - (s->g * (double)(z2 * l2) - nb1 * kl2) / kl2) / p1, -s->vs, s->vs);
    const double nb1n = c1 + b1 * p1;
    v = vn;
    b2 = clampd(((((s->k + pd) * (-c1 - b1 * p1) - c2) - cd) - v) / p2, -s->vs, s->vs);
    nb1 = clampd(nb1n, s->buf_lo, s->buf_hi);
    nb2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
  }
  s->v = v; s->b1 = b1; s->nb1 = nb1; s->b2 = b2;
  s->s_in = w * s->g_cin;
  s->s_1 = s->g_c1 * b1;
  s->s_2 = s->g_c2 * b2;
  s->s_dc = s->dc_g * s->inv_gi * ((s->w_bp * nb1 + v * s->w_hp) + nb2 * s->w_lp);
}


/* ---- SMP: a Sallen-Key low-pass with two OTAs, buffers, diode feedback,
 * the input and output AC-coupled ---- */

static void smp_setup(le_op_smp* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 1e-9, c2 = 1e-9, c_min = 1e-15, r_in = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.47474; s->fb_scale = 0.904249; s->pi = 3.14159; s->vs = 5.1; s->peak_scale = 0.333333;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  const double g_rin = 1.0 / fmax(r_in, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.01126 / s->kappa;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w_lp = 1.0;
}

static void smp_coefs(le_op_smp* s, double fc, double q) {
  const double gf = s->g_ota * s->g_c1;
  const double arg = fmin(fmax(s->pi * s->inv_fs * fmax(fc, 1.0), -1.54), 1.54);
  s->g = gf * tan_b(arg);
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double smp_tick(le_op_smp* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double vin = w * -s->a_in - s->b_in * s->s_in;
  const double v4 = s->vs * 4.0;
  double n0 = s->n0, b1 = s->b1, n1 = s->n1, b2 = s->b2, n2 = s->n2, xd = 0.0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const double d2 = n1 - n2;
    const float za = clampf2((float)(s->kappa * d2));
    const float la = ota_secant(za);
    const double kla = s->kg * (double)la;
    double p1, p2, pd;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double inv2 = 1.0 / (s->g_c2 + kla * p2);
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double a2 = inv2 * (s->s_2 + ((c1 - c2) * kla + (s->g * (double)(za * la) - d2 * kla)));
    const double m2 = kla * -p1 * inv2;
    const double d1 = n0 - n1;
    const float zb = clampf2((float)(d1 * s->kappa));
    const float lb = ota_secant(zb);
    const double klb = s->kg * (double)lb;
    const double inv1 = 1.0 / (klb * p1 + s->g_c1);
    const double a1 = inv1 * (((s->g * (double)(zb * lb) - d1 * klb) + s->s_1) - c1 * klb);
    const double m1 = inv1 * -klb;
    const double ad = d2 * s->kfb;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kt = s->kfb * pd;
    const double kp = kt * -p2;
    const double num0 = kp * a2 + ((c1 - c2) * kt + (vd - d2 * kt));
    const double t = m2 * kp - kt * p1;
    const double tm = t * -m1;
    xd = clampd(((num0 - vin * tm) - a1 * t) / (tm + 1.0), -s->vs, s->vs);
    n0 = clampd(vin + xd, -s->vs, s->vs);
    b1 = clampd(a1 - m1 * n0, -v4, v4);
    b2 = clampd(a2 - m2 * b1, -v4, v4);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    n2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = s->s_in + ((w - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + (s->g_c1 * b1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + (s->g_c2 * b2 - s->s_2) * 2.0;
  const double y = s->inv_gi * ((((n2 + (n0 - (n1 + n1))) * s->w_hp) + (n1 - n2) * s->w_bp) + n2 * s->w_lp);
  const double out = y * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (y - out) - s->s_dc;
  return out;
}

static void smp_rest(le_op_smp* s, double x) {
  s->s_in = s->s_1 = s->s_2 = 0.0;
  s->n0 = s->b1 = s->n1 = s->b2 = s->n2 = s->xd = 0.0;
  s->s_dc = s->dc_g * 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double v4 = s->vs * 4.0;
  double n0 = 0, b1 = 0, n1 = 0, b2 = 0, n2 = 0, xd = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const double d1 = 0.0 - n1, d2 = n1 - n2;
    const double ad = d2 * s->kfb;
    const float za = clampf2((float)(s->kappa * d1));
    const float zb = clampf2((float)(s->kappa * d2));
    const float la = ota_secant(za), lb = ota_secant(zb);
    double p1, p2, pd;
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kla = s->kg * (double)la, klb = s->kg * (double)lb;
    const double kt = s->kfb * pd;
    const double inv2 = 1.0 / (klb * p2);
    const double rho = klb * -p1 * inv2;
    const double t = rho * kt * -p2 - kt * p1;
    const double dc = c1 - c2;
    const double inv1 = 1.0 / (kla * p1);
    const double al = inv1 * ((s->g * (double)(za * la) - d1 * kla) - c1 * kla);
    const double mu = inv1 * -kla;
    const double be = inv2 * (dc * klb + (s->g * (double)(zb * lb) - d2 * klb));
    const double xn = (((be * kt * -p2 + dc * kt) + (vd - d2 * kt)) - al * t) / (1.0 - mu * t);
    n0 = clampd(0.0, -s->vs, s->vs);
    b1 = clampd(al - mu * n0, -v4, v4);
    b2 = clampd(be - rho * b1, -v4, v4);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    n2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    xd = clampd(xn, -s->vs, s->vs);
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = w * s->g_cin;
  s->s_1 = s->g_c1 * b1;
  s->s_2 = s->g_c2 * b2;
  s->s_dc = s->dc_g * s->inv_gi * ((((n2 - (n1 + n1)) + xd) * s->w_hp + (n1 - n2) * s->w_bp) + n2 * s->w_lp);
}


/* ---- SMP's high-pass: the same parts in the high-pass arrangement ---- */

static void smphp_setup(le_op_smphp* s, double fs) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c1 = 1e-9, c2 = 1e-9, c_min = 1e-15, r_in = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5;
  s->gi = 2.41841; s->fb_scale = 0.914414; s->pi = 3.14159; s->vs = 5.1;
  const double two = 1.0 / half;
  s->g_cin = two * fmax(c_in, c_min) * fs;
  s->g_c1 = two * fmax(c1, c_min) * fs;
  s->g_c2 = two * fmax(c2, c_min) * fs;
  s->ig_c1 = 1.0 / s->g_c1;
  const double g_rin = 1.0 / fmax(r_in, r_min);
  s->kappa = (q_e * 0.0107632) / ((temp + 273.15) * k_b * 1.0);
  s->g_ota = 1.01292 / s->kappa;
  s->b_in = 1.0 / (s->g_cin + g_rin);
  s->a_in = s->g_cin * -s->b_in;
  s->inv_gi = 1.0 / s->gi;
  s->inv_fs = 1.0 / fs;
  double p;
  s->buf_lo = curve_at(&g_ms2_buffer, -s->vs * 4.0, &p);
  s->buf_hi = curve_at(&g_ms2_buffer, s->vs * 4.0, &p);
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
}

static void smphp_coefs(le_op_smphp* s, double fc, double q) {
  const double gf = s->g_ota * s->g_c1;
  const double arg = fmin(fmax(s->pi * s->inv_fs * fmax(fc, 1.0), -1.54), 1.54);
  s->g = gf * tan_b(arg);
  s->kfb = q * s->fb_scale;
  s->kg = s->kappa * s->g;
}

static double smphp_tick(le_op_smphp* s, double x) {
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double vin = w * -s->a_in - s->b_in * s->s_in;
  const double v4 = s->vs * 4.0;
  double n0 = s->n0, b1 = s->b1, n1 = s->n1, b2 = s->b2, n2 = s->n2, xd = 0.0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    const float za = clampf2((float)(n2 * -s->kappa));
    const float la = ota_secant(za);
    const double kla = s->kg * (double)la;
    double p1, p2, pd;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const double inv2 = 1.0 / (s->g_c2 + kla * p2);
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    const double a2 = inv2 * ((s->s_2 + (c1 * s->g_c2 + (s->g * (double)(za * la) + n2 * kla))) - c2 * kla);
    const double m2 = s->g_c2 * (inv2 * -p1);
    const float zb = clampf2((float)(s->kappa * n0));
    const float lb = ota_secant(zb);
    const double klb = s->kg * (double)lb;
    const double a1 = ((s->g * (double)(zb * lb) - n0 * klb) + s->s_1) * s->ig_c1;
    const double m1 = s->ig_c1 * -klb;
    const double r = 1.0 / (1.0 - m1 * p1);
    const double e = (-c1 - a1 * p1) * r;
    const double ad = n2 * s->kfb;
    const double vd = curve_at(&g_ms2_diode, ad, &pd);
    const double kt = s->kfb * pd;
    const double num0 = c2 * kt + (vd - n2 * kt);
    const double kp = kt * -p2;
    const double t1 = kp * -m2;
    const double t2 = t1 * -m1;
    const double t3 = r * t2;
    xd = clampd(((((num0 - vin * t3) - e * t2) - a1 * t1) - kp * a2) / (t3 + 1.0), -s->vs, s->vs);
    n0 = clampd(e + r * (vin + xd), -s->vs, s->vs);
    b1 = clampd(a1 - m1 * n0, -v4, v4);
    b2 = clampd(a2 - m2 * b1, -v4, v4);
    n2 = clampd(c2 + b2 * p2, s->buf_lo, s->buf_hi);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = s->s_in + ((w - vin) * s->g_cin - s->s_in) * 2.0;
  s->s_1 = s->s_1 + (s->g_c1 * b1 - s->s_1) * 2.0;
  s->s_2 = s->s_2 + ((b2 - n1) * s->g_c2 - s->s_2) * 2.0;
  const double y = (n0 - n2) * s->inv_gi;
  const double out = y * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (y - out) - s->s_dc;
  return out;
}

static void smphp_rest(le_op_smphp* s, double x) {
  s->s_in = s->s_1 = s->s_2 = 0.0;
  const double w = curve_odd(&g_opamp, s->gi * x);
  const double v4 = s->vs * 4.0;
  double n0 = 0, b1 = 0, n1 = 0, b2 = 0, n2 = 0, xd = 0;
  for (int32_t i = 0; i < 8; ++i) {
    const float za = clampf2((float)(s->kappa * n0));
    const float la = ota_secant(za);
    const double kla = s->kg * (double)la;
    const double n0n = clampd(-(s->g * (double)(za * la) - n0 * kla) / kla, -s->vs, s->vs);
    double p1, p2, pd;
    const double c2 = curve_at(&g_ms2_buffer, b2, &p2) - b2 * p2;
    const float zb = clampf2((float)(n2 * -s->kappa));
    const float lb = ota_secant(zb);
    const double klb = s->kg * (double)lb;
    const double b2r = (((s->g * (double)(zb * lb) + n2 * klb) / klb) - c2) / p2;
    const double b2n = clampd(b2r, -v4, v4);
    const double n2n = clampd(c2 + b2n * p2, s->buf_lo, s->buf_hi);
    const double vd = curve_at(&g_ms2_diode, n2 * s->kfb, &pd);
    const double kt = s->kfb * pd;
    xd = clampd((vd - n2 * kt) + kt * (c2 + b2r * p2), -s->vs, s->vs);
    const double c1 = curve_at(&g_ms2_buffer, b1, &p1) - b1 * p1;
    b1 = clampd(((xd - c1) - n0n) / p1, -v4, v4);
    n1 = clampd(c1 + b1 * p1, s->buf_lo, s->buf_hi);
    n0 = n0n; b2 = b2n; n2 = n2n;
  }
  s->n0 = n0; s->b1 = b1; s->n1 = n1; s->b2 = b2; s->n2 = n2; s->xd = xd;
  s->s_in = w * s->g_cin;
  s->s_1 = s->g_c1 * b1;
  s->s_2 = (b2 - n1) * s->g_c2;
  s->s_dc = s->dc_g * ((n0 - n2) * s->inv_gi);
}


/* ---- PRD: a four-stage transistor ladder (differential pair, four OTA
 * stages, an output buffer), AC-coupled, the input biased at 2.5 V ---- */

static void prd_setup(le_op_prd* s, double fs, int slope) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c_fb = 1e-5, c[4] = {2.7e-8, 2.6e-8, 2.8e-8, 2.7e-8}, c_min = 1e-15;
  const double r_in = 10000.0, r_b = 10000.0, r_c = 10000.0, r_d = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, i_s = 1e-14, half = 0.5;
  const double ota_ratio = 1.0005, sat_n = 1.0, vt_n = 1.0;
  s->in_scale = 0.16129; s->out_scale = 0.407463; s->vbias = 2.5; s->pi = 3.14159; s->fb_scale = 1.0;
  s->inv_fs = 1.0 / fs;
  const double two = 1.0 / half;
  s->g_cin = fs * (two * fmax(c_in, c_min));
  s->g_cfb = fs * (two * fmax(c_fb, c_min));
  for (int32_t i = 0; i < 4; ++i) s->g_c[i] = fs * (two * fmax(c[i], c_min));
  const double vt = (temp + 273.15) * k_b / q_e;
  const double ivt = 1.0 / (vt * vt_n);
  const double g_ra = 1.0 / fmax(r_in, r_min), g_rb = 1.0 / fmax(r_b, r_min);
  const double g_rc = 1.0 / fmax(r_c, r_min), g_rd = 1.0 / fmax(r_d, r_min);
  s->sat_hi = vt * (sat_n * (log(0.1 / i_s + 1.0) * 0.225));
  s->sat_lo = -s->sat_hi;
  s->kappa = ivt * 0.5;
  s->kappa_o = ivt * 0.25;
  s->g_ota = ota_ratio / s->kappa;
  s->gm_o = 2.0 / s->kappa_o;
  s->out_k = 1.0 / s->out_scale;
  s->out_gain = s->out_scale / s->in_scale;
  /* the feedback network */
  s->fb_c = 1.0 / (s->g_cfb + g_rd);
  s->fb_a = g_rd * -s->fb_c;
  s->fb_b = s->g_cfb * -s->fb_c;
  s->fb_d = 1.0 / (g_rc + s->g_cfb * (s->fb_b + 1.0));
  s->fb_e = s->g_cfb * (s->fb_a * s->fb_d);
  s->fb_f = g_rc * -s->fb_d;
  s->fb_bias = s->vbias * -s->fb_e;
  /* the input network */
  s->in_d = g_rb * s->vbias;
  s->in_c = 1.0 / (s->g_cin + g_rb);
  s->in_b = s->g_cin * -s->in_c;
  s->in_a = 1.0 / (g_ra + s->g_cin * (s->in_b + 1.0));
  s->in_e = g_ra * -s->in_a;
  s->dc_g = (fs + fs) * 1e-05;
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w[0] = 0.0; s->w[1] = -0.0; s->w[2] = slope ? 0.0 : 1.0; s->w[3] = -0.0; s->w[4] = slope ? 1.0 : 0.0;
}


static void prd_coefs(le_op_prd* s, double fc, double q) {
  s->k4 = q * 4.04;
  s->kk = s->k4 * s->fb_scale;
  s->den = s->kk * 0.309 + 1.0;
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->g_c[0] * tan_b(arg));
  s->gnorm = ((s->kk + 1.0) * s->out_gain) / s->den;
  s->kg = s->kappa * s->g;
}

/* the soft limit every OTA here has, in double: h(u) = u L(u), u within +-2 */
static double ota_curve_d(double u) {
  u = fmin(fmax(u, -2.0), 2.0);
  return u * (((u * u) * -0.25 + 1.0) + u * ((u * fabs(u)) * 0.0625));
}

static const double kPrdOffset[5] = {-0.00312967, 0.0299215, 0.0217053, -0.0135, 0.0210892};

static double prd_tick(le_op_prd* s, double x) {
  const double cur = s->gnorm * ota_curve_d(s->in_scale * x);
  const double t14 = (s->in_d - s->s_in) * s->in_c;
  const double t19 = s->in_a * (s->s_in + t14 * s->g_cin) - cur * s->in_e;
  const double ain = t14 - t19 * s->in_b;
  const double t23 = s->s_fb * -s->fb_c;
  const double t25 = t23 - s->vbias * s->fb_a;
  const double t28 = s->fb_d * (s->s_fb + s->g_cfb * t23);
  const double t29 = t28 + s->fb_bias;
  double e[4] = {s->n[0], s->n[1], s->n[2], s->n[3]};
  double ein = s->ein, efb = s->efb;
  double y = 0.0, vfb = 0.0;
  for (int32_t pass = 0; pass < 2; ++pass) {
    float z[5], l[5];
    for (int32_t i = 0; i < 4; ++i) {
      z[i] = clampf2((float)(s->kappa * e[i] + kPrdOffset[i]));
      l[i] = ota_secant(z[i]);
    }
    const double d = ein - efb;
    z[4] = clampf2((float)(s->kappa * d + kPrdOffset[4]));
    l[4] = ota_secant(z[4]);
    double kl[4], gh[4], v[4], m[4];
    for (int32_t i = 0; i < 4; ++i) kl[i] = s->kg * (double)l[i];
    const double i4 = 1.0 / (s->g_c[3] + kl[3]);
    for (int32_t i = 0; i < 4; ++i) gh[i] = s->g * (double)(z[i] * l[i]) - e[i] * kl[i];
    v[3] = i4 * ((s->s[3] + gh[2]) - gh[3]);
    m[3] = kl[2] * -i4;
    const double i3 = 1.0 / (s->g_c[2] + kl[2]);
    v[2] = i3 * ((s->s[2] + gh[1]) - gh[2]);
    m[2] = kl[1] * -i3;
    const double i2 = 1.0 / (kl[1] + s->g_c[1]);
    v[1] = i2 * ((gh[0] + s->s[1]) - gh[1]);
    m[1] = kl[0] * -i2;
    const double i1 = 1.0 / (kl[0] + s->g_c[0]);
    const double kld = s->kg * (double)l[4];
    const double fbk = s->fb_b * kld;
    const double t158 = (s->s[0] + (t23 * kld + s->vbias * (fbk * s->fb_e - kld * s->fb_a))) - t28 * fbk;
    v[0] = i1 * ((t158 - (s->g * (double)(z[4] * l[4]) - d * kld)) - gh[0]);
    const double t168 = kld * i1 * ain;
    const double t169 = v[0] - t168;
    const double t173 = s->k4 * (s->fb_f * (fbk * -i1));
    const float zo = clampf2((float)(0.0145125 - e[3] * s->kappa_o));
    const float lo = ota_secant(zo);
    const double go = s->gm_o * (s->kappa_o * (double)lo);
    const double a = m[3] * -go;
    const double b = a * -m[2];
    const double c = b * -m[1];
    const double num = (((((s->gm_o * (double)(zo * lo) + e[3] * go) - go * v[3]) + c * (t168 - v[0])) - v[1] * b) - v[2] * a);
    y = fmin(fmax(num / (1.0 - t173 * c), -s->gm_o), s->gm_o);
    e[0] = clampd(t169 - t173 * y, s->sat_lo, s->sat_hi);
    e[1] = clampd(v[1] - m[1] * e[0], s->sat_lo, s->sat_hi);
    e[2] = clampd(v[2] - m[2] * e[1], s->sat_lo, s->sat_hi);
    e[3] = clampd(v[3] - m[3] * e[2], s->sat_lo, s->sat_hi);
    vfb = t29 - s->fb_f * (s->k4 * y);
    ein = ain;
    efb = t25 - s->fb_b * vfb;
  }
  for (int32_t i = 0; i < 4; ++i) s->n[i] = e[i];
  s->ein = ein; s->efb = efb;
  s->s_in = s->s_in + (s->g_cin * (t19 - ain) - s->s_in) * 2.0;
  s->s_fb = s->s_fb + (s->g_cfb * (vfb - efb) - s->s_fb) * 2.0;
  s->s[0] = s->s[0] + (e[0] * s->g_c[0] - s->s[0]) * 2.0;
  s->s[1] = s->s[1] + (s->g_c[1] * e[1] - s->s[1]) * 2.0;
  s->s[2] = s->s[2] + (s->g_c[2] * e[2] - s->s[2]) * 2.0;
  s->s[3] = s->s[3] + (e[3] * s->g_c[3] - s->s[3]) * 2.0;
  const double mix = (((((efb - ain) * s->w[0] + e[0] * s->w[1]) + e[1] * s->w[2]) + e[2] * s->w[3]) + e[3] * s->w[4]);
  const double yo = s->den * (s->gm_o * (s->out_k * ota_curve_d(0.0145125 - s->kappa_o * mix)));
  const double out = yo * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (yo - out) - s->s_dc;
  return out;
}

static void prd_rest(le_op_prd* s, double x) {
  const double cur = s->gnorm * ota_curve_d(s->in_scale * x);
  const double ein = s->vbias;
  double e[4] = {0, 0, 0, 0}, efb = 0.0;
  double v[4] = {0}, m[4] = {0}, t162 = 0.0, e4in = 0.0;
  for (int32_t it = 0; it < 8; ++it) {
    float z[5], l[5];
    for (int32_t i = 0; i < 4; ++i) {
      z[i] = clampf2((float)(s->kappa * e[i] + kPrdOffset[i]));
      l[i] = ota_secant(z[i]);
    }
    const double d = ein - efb;
    z[4] = clampf2((float)(s->kappa * d + kPrdOffset[4]));
    l[4] = ota_secant(z[4]);
    double kl[4], gh[4];
    for (int32_t i = 0; i < 4; ++i) kl[i] = s->kg * (double)l[i];
    for (int32_t i = 0; i < 4; ++i) gh[i] = s->g * (double)(z[i] * l[i]) - e[i] * kl[i];
    const double i4 = 1.0 / kl[3], i3 = 1.0 / kl[2], i2 = 1.0 / kl[1], i1 = 1.0 / kl[0];
    v[3] = i4 * (gh[2] - gh[3]);
    v[2] = i3 * (gh[1] - gh[2]);
    m[3] = kl[2] * -i4;
    m[2] = kl[1] * -i3;
    v[1] = i2 * (gh[0] - gh[1]);
    const double kld = s->kg * (double)l[4];
    v[0] = i1 * ((ein * kld - (s->g * (double)(z[4] * l[4]) - d * kld)) - gh[0]);
    t162 = ein * (kld * i1);
    m[1] = kl[0] * -i2;
    e4in = e[3];
    e[0] = clampd(v[0] - t162, s->sat_lo, s->sat_hi);
    e[1] = clampd(v[1] - e[0] * m[1], s->sat_lo, s->sat_hi);
    e[2] = clampd(v[2] - m[2] * e[1], s->sat_lo, s->sat_hi);
    e[3] = clampd(v[3] - m[3] * e[2], s->sat_lo, s->sat_hi);
    efb = ein;
  }
  const float zo = clampf2((float)(0.0145125 - e4in * s->kappa_o));
  const float lo = ota_secant(zo);
  const double go = s->gm_o * (s->kappa_o * (double)lo);
  const double a = m[3] * -go;
  const double num = (((s->gm_o * (double)(zo * lo) + e4in * go) + (m[2] * (v[1] + (t162 - v[0]) * m[1])) * a) - go * v[3]) - v[2] * a;
  const double y = fmin(fmax(num, -s->gm_o), s->gm_o);
  const double k4y = y * s->k4;
  for (int32_t i = 0; i < 4; ++i) s->n[i] = e[i];
  s->ein = ein; s->efb = ein;
  s->s_in = (cur - s->vbias) * s->g_cin;
  s->s_fb = (k4y - s->vbias) * s->g_cfb;
  s->s[0] = e[0] * s->g_c[0];
  s->s[1] = s->g_c[1] * e[1];
  s->s[2] = s->g_c[2] * e[2];
  s->s[3] = e[3] * s->g_c[3];
  const double mix = ((e[0] * s->w[1] + e[1] * s->w[2]) + e[2] * s->w[3]) + e[3] * s->w[4];
  s->s_dc = s->dc_g * (s->den * (s->gm_o * (s->out_k * ota_curve_d(0.0145125 - s->kappa_o * mix))));
}


/* ---- PRD's high-pass: a four-stage ladder of high-pass cells with
 * diode-pair buffers, the feedback around the input pair ---- */

/* PRD's high-pass buffer: a quadratic and its tangent */
static const double kPrdHpBuf[5] = {-1.0150551795959473, 0.99624073505401611, 0.00013347165076993406,
                                    0.99624073505401611, 0.00026694330153986812};

static double prdhp_buf(double x, double* p) {
  const double f = (kPrdHpBuf[0] + x * kPrdHpBuf[1]) + x * (x * kPrdHpBuf[2]);
  *p = kPrdHpBuf[3] + x * kPrdHpBuf[4];
  return f - x * *p;
}

static float prdhp_secant(float z) {
  return ((z * z) * 0.10447673499584198f + 1.0f) + (z * 0.0494404099881649f) * (z * fabsf(z));
}

/* the input's limiter: a Pade tanh within +-6 */
static double prdhp_tanh(double u) {
  u = fmin(fmax(u, -6.0), 6.0);
  const double u2 = u * u, u4 = u2 * u2;
  return u * (((u2 * 0.09713866643739003 + 1.0) + u4 * 0.0005187561102793681) *
              (1.0 / ((u2 * 0.4298347838464428 + 1.0) + u4 * 0.0112204839857536)));
}

static void prdhp_setup(le_op_prdhp* s, double fs, int slope) {
  memset(s, 0, sizeof *s);
  const double c_in = 1e-5, c[4] = {2.7e-8, 2.6e-8, 2.8e-8, 2.7e-8}, c_out = 1e-5, c_min = 1e-15;
  const double r_a = 10000.0, r_b = 10000.0, r_min = 0.0001;
  const double temp = 26.85, k_b = 1.38e-23, q_e = 1.60218e-19, half = 0.5, one = 1.0;
  s->kk_scale = 1.03; s->pre = 0.0900785; s->in_bias = 0.001; s->pi = 3.14159;
  s->inv_fs = 1.0 / fs;
  const double two = 1.0 / half;
  const double ivt = q_e / ((temp + 273.15) * k_b * one);
  s->g_cin = two * fmax(c_in, c_min) * fs;
  for (int32_t i = 0; i < 4; ++i) s->g_c[i] = two * fmax(c[i], c_min) * fs;
  const double g_ra = 1.0 / fmax(r_a, r_min);
  s->g_cout = two * fmax(c_out, c_min) * fs;
  const double g_rb = 1.0 / fmax(r_b, r_min);
  s->gd_k = ivt * 0.25;
  s->kappa = ivt * 0.5;
  s->g_ota = 0.99098 / s->kappa;
  s->out_k = 1.0 / s->pre;
  const double t40 = s->g_ota * 10.0;
  s->b_hi = t40 + t40;
  s->b_lo = t40 * -2.0;
  s->in_k = 1.0 / t40;
  s->cur_k = s->pre * t40;
  s->gd_k2 = 1.0 / s->gd_k;
  s->g_lim = t40;
  s->b_out = 1.0 / (s->g_cout + g_rb);
  s->a_out = s->g_cout * -s->b_out;
  s->b_in = 1.0 / (s->g_cin + g_ra);
  s->a_in = s->g_cin * -s->b_in;
  s->dc_g = 1e-05 * (fs + fs);
  s->dc_b = 1.0 / (s->dc_g + 0.0001);
  s->dc_a = s->dc_g * s->dc_b;
  s->dc_g2 = s->dc_g + s->dc_g;
  s->w[0] = slope ? 0.0 : 1.0;
  s->w[1] = slope ? 1.0 : 0.0;
}

static void prdhp_coefs(le_op_prdhp* s, double fc, double q) {
  s->k4 = q * 4.0;
  s->kk = s->k4 * s->kk_scale;
  s->cur_g = (s->k4 + 1.0) * s->cur_k;
  const double arg = fmin(fmax(fmax(fc, 1.0) * s->pi * s->inv_fs, -1.54), 1.54);
  s->g = s->g_ota * (s->kappa * (s->g_c[0] * tan_b(arg)));
}


static const double kPrdHpOffset[4] = {0.003, 0.001, -0.004, 0.002};

static double prdhp_tick(le_op_prdhp* s, double x) {
  const double cur = s->cur_g * prdhp_tanh(s->in_k * x);
  const double vin = s->s_in * -s->b_in - cur * s->a_in;
  const double cout = s->s_out * -s->b_out;
  double b[4] = {s->b[0], s->b[1], s->b[2], s->b[3]};
  double nb[4] = {0}, y = 0.0, vout = 0.0, d = s->vd;
  for (int32_t pass = 0; pass < 2; ++pass) {
    double p[4], c[4], a[4], m[4], in[4];
    for (int32_t i = 3; i >= 0; --i) {
      c[i] = prdhp_buf(b[i], &p[i]);
      const float z = (float)(kPrdHpOffset[i] - s->kappa * b[i]);
      const double kl = s->g * (double)prdhp_secant(z);
      in[i] = i == 3 ? 1.0 / (s->g_c[3] + kl) : 1.0 / (kl + s->g_c[i]);
      a[i] = s->s[i] * in[i];
      m[i] = s->g_c[i] * -in[i];
    }
    const double w = fmin(fmax(d * s->gd_k + s->in_bias, -2.0), 2.0);
    const double lw = ((w * w) * -0.25 + 1.0) + w * ((w * fabs(w)) * 0.0625);
    const double gd = s->gd_k2 * (s->gd_k * lw);
    const double t150 = s->kk * gd;
    const double t152 = s->a_out * -t150;
    const double t155 = t152 * (m[3] * -p[3]);
    const double t156 = (m[2] * -p[2]) * t155;
    const double t159 = t156 * (m[1] * -p[1]);
    const double t161 = gd * vin + ((-c[0] - p[0] * a[0]) * t159);
    const double t167 = (s->gd_k2 * (w * lw) - d * gd) - cout * t150;
    const double t181 = t152 * (-c[3] - p[3] * a[3]) + ((-c[2] - p[2] * a[2]) * t155 + (-c[1] - p[1] * a[1]) * t156);
    const double m0 = s->g_c[0] * -in[0];
    y = fmin(fmax((t161 + (t167 + t181)) / (1.0 - t159 * (p[0] * m0)), -s->gd_k2), s->gd_k2);
    double up = y;
    for (int32_t i = 0; i < 4; ++i) {
      b[i] = clampd(i == 0 ? a[0] - up * m0 : a[i] - m[i] * up, s->b_lo, s->b_hi);
      nb[i] = c[i] + p[i] * b[i];
      up = nb[i];
    }
    vout = cout - s->a_out * nb[3];
    d = vin - s->kk * vout;
  }
  for (int32_t i = 0; i < 4; ++i) s->b[i] = b[i];
  s->vd = d;
  s->s_in = s->s_in + ((cur - vin) * s->g_cin - s->s_in) * 2.0;
  s->s[0] = s->s[0] + ((b[0] - y) * s->g_c[0] - s->s[0]) * 2.0;
  for (int32_t i = 1; i < 4; ++i) s->s[i] = s->s[i] + ((b[i] - nb[i - 1]) * s->g_c[i] - s->s[i]) * 2.0;
  s->s_out = s->s_out + ((nb[3] - vout) * s->g_cout - s->s_out) * 2.0;
  const double yo = s->out_k * (nb[1] * s->w[0] + nb[3] * s->w[1]);
  const double out = yo * s->dc_a - s->s_dc * s->dc_b;
  s->s_dc = s->dc_g2 * (yo - out) - s->s_dc;
  return out;
}

static void prdhp_rest(le_op_prdhp* s, double x) {
  const double b0 = fmin(fmax(s->b_lo, 0.0), s->b_hi);
  const double p = kPrdHpBuf[3] + b0 * kPrdHpBuf[4];
  const double nb0 = b0 * p + (((kPrdHpBuf[0] + b0 * kPrdHpBuf[1]) + b0 * (b0 * kPrdHpBuf[2])) - b0 * p);
  const double w = fmin(fmax(s->in_bias, -2.0), 2.0);
  const double lw = ((w * w) * -0.25 + 1.0) + w * ((w * fabs(w)) * 0.0625);
  const double y = fmin(fmax(s->gd_k2 * (w * lw), -s->gd_k2), s->gd_k2);
  const double cur = s->cur_g * prdhp_tanh(s->in_k * x);
  for (int32_t i = 0; i < 4; ++i) s->b[i] = b0;
  s->vd = 0.0;
  s->s_out = nb0 * s->g_cout;
  for (int32_t i = 1; i < 4; ++i) s->s[i] = (b0 - nb0) * s->g_c[i];
  s->s[0] = s->g_c[0] * (b0 - y);
  s->s_in = cur * s->g_cin;
  s->s_dc = s->dc_g * (s->out_k * (nb0 * s->w[0] + nb0 * s->w[1]));
}

/* ---- the filter: ramps, the cutoff-dependent q, circuits ---- */

static void circ_init(le_op_circuit* f, double fs, int32_t type, int32_t circuit, int32_t slope) {
  memset(f, 0, sizeof *f);
  f->type = type; f->circuit = circuit; f->slope = slope;
  f->inv_fs = 1.0 / fs;
  f->qa = f->inv_fs;
  f->qb = fmin(f->inv_fs * 10000.0 + 0.25, 0.5);
  f->qc = 1.0 / (f->qb * f->qb * f->qb);
  f->rmax = 2.0;
  f->gout = circuit == CIRC_PRD ? (double)(1.0f / 0.5f) / 0.275 : (double)(1.0f / 0.5f);
  for (int32_t i = 0; i < 2; ++i) {
    switch (circuit) {
      case CIRC_OSR: {
        le_op_osr* o = &f->u.osr[i];
        osr_setup(o, fs);
        o->w_bp = type == 2 ? 1.0 : 0.0;
        o->w_hp = (type == 1 || type == 3) ? 1.0 : 0.0;
        o->w_lp = (type == 0 || type == 3) ? 1.0 : 0.0;
      } break;
      case CIRC_MS2:
        if (type == 0) ms2_setup(&f->u.ms2[i], fs, 1.0, 0.0, 0.0); else ms2hp_setup(&f->u.ms2hp[i], fs);
        break;
      case CIRC_SMP:
        if (type == 0) smp_setup(&f->u.smp[i], fs); else smphp_setup(&f->u.smphp[i], fs);
        break;
      default:
        if (i == 0) { if (type == 0) prd_setup(&f->u.prd, fs, slope); else prdhp_setup(&f->u.prdhp, fs, slope); }
        break;
    }
  }
}

static void osr_morph_weights(float m, double* w) {
  const float m4 = m * 4.0f;
  const float hp = 1.5f - fabsf(m4 + -2.5f);
  const float whp = hp < 0.0f ? 0.0f : fminf(hp, 1.0f);
  const float lp = fabsf(m4 + -1.5f) + -0.5f;
  const float wlp = lp < 0.0f ? 0.0f : fminf(lp, 1.0f);
  const float s = wlp + whp;
  w[0] = wlp; w[1] = sqrtf(fmaxf(1.0f - s * s, 0.0f)); w[2] = whp;
}

static void circ_set_morph(le_op_circuit* f, float morph, float ramp) {
  double w[3];
  osr_morph_weights((float)fmod((double)morph, 1.0), w);
  for (int32_t j = 0; j < 3; ++j) {
    if (ramp > 0.0f) f->dwm[j] = (w[j] - f->wm[j]) * (double)ramp;
    else { f->wm[j] = w[j]; f->dwm[j] = 0.0; }
  }
}

static void circ_set(le_op_circuit* f, float fc, float r, float drive, float ramp) {
  const double gin = f->circuit == CIRC_PRD ? (double)(0.5f * drive) * 0.275 : (f->circuit == CIRC_OSR && f->type == 4) ? 0.5 : (double)(0.5f * drive);
  if (ramp > 0.0f) {
    f->dfc = ((double)fc - f->fc) * (double)ramp;
    f->dr = ((double)r - f->r) * (double)ramp;
    f->dgin = (gin - f->gin) * (double)ramp;
  } else {
    f->fc = fc; f->r = r; f->gin = gin;
    f->dfc = f->dr = f->dgin = 0.0;
  }
}

static void circ_reset(le_op_circuit* f) { f->rest = 1; }

static double circ_q(const le_op_circuit* f, double fc, double r) {
  const double rr = fmin(r, f->rmax);
  const double e = fmax(rr + -1.0, 0.0);
  const double q = (rr * 4.0) / (rr * 3.0 + 1.0) + e * e * 4.0;
  const double d = fmin(f->qb, fc * f->qa) - f->qb;
  const double qmax = (d * d) * (d * (f->qc * (1.0 - fmax(q, 1.0)))) + 1.0;
  return fmin(q, qmax);
}

static double circ_q_prd(const le_op_circuit* f, double fc, double r) {
  const double rr = fmin(r, 1.25);
  const double e = fmax(rr + -1.0, 0.0);
  const double qa = rr + e * e * 4.0;
  const double q0 = f->slope ? qa : fmin(qa, (rr * 4.0) / (rr * -3.0 + 7.0));
  const double d = fmin(f->qb, fc * f->qa) - f->qb;
  const double qmax = d * (d * (d * (f->qc * (1.0 - fmax(q0, 1.0))))) + 1.0;
  return fmin(q0, qmax);
}

static double circ_q_prdhp(const le_op_circuit* f, double fc, double r) {
  const double rr = fmin(r, 1.25);
  const double e = fmax(rr + -1.0, 0.0);
  const double qa = rr + e * (e * 4.0);
  const double q0 = f->slope ? qa : fmin(qa, (rr * 4.0) / (rr * -3.0 + 7.0));
  const double d = fmin(f->qb, fc * f->qa) - f->qb;
  const double qmax = d * (d * (d * (f->qc * (1.0 - fmax(q0, 1.0))))) + 1.0;
  return fmin(q0, qmax);
}

static void circ_coefs(le_op_circuit* f, double q) {
  const int32_t n = f->slope ? 2 : 1;
  if (f->circuit == CIRC_PRD && f->type == 0) { prd_coefs(&f->u.prd, f->fc, circ_q_prd(f, f->fc, f->r)); return; }
  if (f->circuit == CIRC_PRD) { prdhp_coefs(&f->u.prdhp, f->fc, circ_q_prdhp(f, f->fc, f->r)); return; }
  if (f->circuit == CIRC_OSR) {
    osr_coefs(&f->u.osr[0], f->fc, 1.0 - q, 0);
    if (n == 2) osr_coefs(&f->u.osr[1], f->fc, q * -0.5 + 1.0, 1);
    return;
  }
  for (int32_t i = 0; i < n; ++i) {
    const double qi = i ? q * 0.5 : q;
    if (f->circuit == CIRC_SMP) { if (f->type == 0) smp_coefs(&f->u.smp[i], f->fc, qi); else smphp_coefs(&f->u.smphp[i], f->fc, qi); }
    else if (f->type == 0) ms2_coefs(&f->u.ms2[i], f->fc, qi); else ms2hp_coefs(&f->u.ms2hp[i], f->fc, qi);
  }
}

static float circ_tick(le_op_circuit* f, float x) {
  const int32_t n = f->slope ? 2 : 1;
  if (f->rest) {
    circ_coefs(f, circ_q(f, f->fc, f->r));
    for (int32_t i = 0; i < n; ++i) {
      if (f->circuit == CIRC_PRD) { if (i == 0) { if (f->type == 0) prd_rest(&f->u.prd, 0.0); else prdhp_rest(&f->u.prdhp, 0.0); } }
      else if (f->circuit == CIRC_OSR) osr_rest(&f->u.osr[i], 0.0);
      else if (f->circuit == CIRC_SMP) { if (f->type == 0) smp_rest(&f->u.smp[i], 0.0); else smphp_rest(&f->u.smphp[i], 0.0); }
      else if (f->type == 0) ms2_rest(&f->u.ms2[i], 0.0); else ms2hp_rest(&f->u.ms2hp[i], 0.0);
    }
    f->rest = 0;
  }
  f->fc = f->fc + f->dfc;
  f->r = f->r + f->dr;
  f->gin = f->gin + f->dgin;
  double y = f->gin * (double)x;
  circ_coefs(f, circ_q(f, f->fc, f->r));
  if (f->circuit == CIRC_OSR) {
    if (f->type == 4) for (int32_t j = 0; j < 3; ++j) f->wm[j] = f->wm[j] + f->dwm[j];
    for (int32_t i = 0; i < n; ++i) {
      le_op_osr* o = &f->u.osr[i];
      if (f->type == 4) { o->w_lp = f->wm[0]; o->w_bp = f->wm[1]; o->w_hp = f->wm[2]; }
      y = osr_tick(o, y);
    }
  } else
  if (f->circuit == CIRC_PRD) y = f->type == 0 ? prd_tick(&f->u.prd, y) : prdhp_tick(&f->u.prdhp, y); else
  if (f->circuit == CIRC_SMP) { for (int32_t i = 0; i < n; ++i) y = f->type == 0 ? smp_tick(&f->u.smp[i], y) : smphp_tick(&f->u.smphp[i], y); } else
  for (int32_t i = 0; i < n; ++i) y = f->type == 0 ? ms2_tick(&f->u.ms2[i], y) : ms2hp_tick(&f->u.ms2hp[i], y);
  return (float)(y * f->gout);
}

/* ---- the shaper ---- */

/* The curves. */
static float shaper_sign(float x) { return x == 0.0f ? 0.0f : (x > 0.0f ? 1.0f : -1.0f); }
static float shaper_curve(int32_t type, float x) {
  switch (type) {
    case 1: {
      const float a = fabsf(x);
      const float s = shaper_sign(x);
      if (a < 0.7079f) return x;
      const float b = fminf(a, 2.0f);
      const float b2 = b * b, b3 = b * b2, b4 = b * b3;
      float t = b3 * 1.5589f;
      t = fmaf(b4, -0.2274f, t);
      t = fmaf(b2, -4.0289f, t);
      t = fmaf(b, 4.6832f, t);
      return s * (t + -1.0843f);
    }
    case 2: return atanf(x * 10.0f) * 0.6797507f;
    case 3:
      if (x < -9.0f) return -1.0f;
      if (x > 9.0f) return 1.0f;
      return sinf((x * 3.1415927f) * 0.5f);
    default: {
      /* a triangle of period 4, quantized to eighths */
      static const float kBase[4] = {0.0f, 1.0f, 0.0f, -1.0f};
      static const float kSlope[4] = {1.0f, -1.0f, -1.0f, 1.0f};
      const float a = fabsf(x);
      const int32_t k = (int32_t)a & 3;
      const float f = a - (float)(int32_t)a;
      const float v = shaper_sign(x) * fmaf(f, kSlope[k], kBase[k]);
      return (float)(int32_t)roundf(v * 8.0f) * 0.125f;
    }
  }
}

/* Each curve sampled at 4096 + 3 points over -21.849..21.849 (4-Bit:
 * -21..21), read linearly. */
#define SH_POINTS 4096
static float g_shaper[4][SH_POINTS + 3];
static const float kShaperHi[4] = {21.849f, 21.849f, 21.849f, 21.0f};
static void shaper_tables_build(void) {
  for (int32_t t = 0; t < 4; ++t) {
    const float hi = kShaperHi[t], lo = -kShaperHi[t];
    for (int32_t i = 0; i < SH_POINTS + 3; ++i) {
      g_shaper[t][i] = shaper_curve(t + 1, lo + ((float)i / (float)SH_POINTS) * (hi - lo));
    }
  }
}
static float shaper_read(int32_t type, float x) {
  const float hi = kShaperHi[type - 1], lo = -hi;
  const float scale = (float)SH_POINTS / (hi - lo);
  float i = (x - lo) * scale;
  const float j = i > (float)SH_POINTS ? (float)SH_POINTS : i;
  i = i < 0.0f ? 0.0f : j;
  const int32_t k = (int32_t)i;
  const float* v = g_shaper[type - 1];
  return fmaf(i - (float)k, v[k + 1] - v[k], v[k]);
}

/* One first-order allpass section: state s = (x, y) before. */
static float allpass(float a, float* s, float x) {
  const float y = fmaf(x - s[1], a, s[0]);
  s[0] = x;
  s[1] = y;
  return y;
}

/* The shaper's half-band pair: an order-4 coefficient set, as data. */
static const float kShA[2] = {0.12073212f, 0.66320205f};
static const float kShB[2] = {0.39036217f, 0.8907868f};

/* The shaper on one sample: two paths of two allpasses make the 2x pair
 * from the input, each is shaped and mixed with its dry part, and two
 * more paths decimate, the second taking the last sample's second half.
 */
static float shaper_tick(le_operator_voice* v, int32_t type, float drive, float drywet, float y) {
  const float pre = op_exp10f(drive * 0.05f);
  const float mix = drywet * 0.01f;
  const float wet = mix * op_exp10f((6.0f - ((drive + 12.0f) * 12.0f) / 24.0f) * 0.05f);
  const float dry = 1.0f - mix;
  const float u0 = allpass(kShA[1], v->sh_up[1], allpass(kShA[0], v->sh_up[0], y));
  const float u1 = allpass(kShB[1], v->sh_up[3], allpass(kShB[0], v->sh_up[2], y));
  const float s0 = fmaf(dry, u0, wet * shaper_read(type, pre * u0));
  const float s1 = fmaf(dry, u1, wet * shaper_read(type, pre * u1));
  const float a = allpass(kShA[1], v->sh_dn[1], allpass(kShA[0], v->sh_dn[0], s0));
  const float b = allpass(kShB[1], v->sh_dn[3], allpass(kShB[0], v->sh_dn[2], v->sh_last));
  v->sh_last = s1;
  return (a + b) * 0.5f;
}

/* ---- the filter's controls ---- */

/* The cutoff from the key, velocity, envelope and LFO, in semitones
 *; resonance, drive
 * and morph. */
typedef struct filter_target {
  float g, k, k2, w[3];
  float fc, r, drive;
} filter_target;

/* The cutoff: Frequency x 2^(S/12) for S = the key and velocity terms (70
 * the reference for both), the LFO and the envelope's amount x its value,
 * S/12 within +-31 octaves; then the filter's own limits, 30 Hz to 18.5 kHz. The
 * Clean sections' g = tan(pi min(fc, 0.48 fs) / fs) and damping k = 2 (1 -
 * q), q = 4r / (3r + 1) for r the resonance within 0..0.9, the second 24 dB
 * section at half q. */
static void filter_targets(const le_operator* d, const le_operator_voice* v, filter_target* ft) {
  const float rate = (float)d->sample_rate;
  const float kt = ((float)v->key + -70.0f) * (vf(d, LE_OPERATOR_FILTER_KEY) * 0.01f);
  const float vt = (v->velocity + -70.0f) * (vf(d, LE_OPERATOR_FILTER_VEL) * 0.01f);
  const float e = (v->mod[DST_FILTER_ENV] * 0.01f) * 108.0f;
  const float m = fmaf(v->fenv_out, e, v->fl_y) + v->fm_y;
  float x = (vt + (kt + m)) * 0.083333336f;
  x = x < -31.0f ? -31.0f : fminf(x, 31.0f);
  float fc = vf(d, LE_OPERATOR_FILTER_FREQ) * exp2_linear(x);
  const float fmax_hz = rate * 0.48f;
  fc = clampf(fc, 30.0f, 18500.0f < fmax_hz ? 18500.0f : fmax_hz);
  const float res = v->mod[DST_FILTER_RES];
  const float r = clampf(res, 0.0f, 0.9f);
  const float q = (r * 4.0f) / fmaf(r, 3.0f, 1.0f);
  const float gq = tanf((fminf(fc, rate * 0.48f) * 3.1415927f) / rate);
  ft->g = gq;
  ft->k = (1.0f - q) + (1.0f - q);
  ft->k2 = (1.0f - q * 0.5f) + (1.0f - q * 0.5f);
  ft->fc = fc;
  ft->r = clampf(res, 0.0f, 2.0f);
  ft->drive = op_exp10f(v->mod[DST_FILTER_DRIVE] * 0.05f);
  morph_weights(v->mod[DST_FILTER_MORPH], ft->w);
}

/* One Clean section: s = band, low,
 * previous input. */
static void clean_tick(float* st, float x, float g, float k, float* lo, float* bp, float* hp) {
  const float sum = g + k;
  const float h = g / fmaf(g, sum, 1.0f);
  const float h2 = h + h;
  const float gh = g * h;
  const float b = st[0], l = st[1];
  const float e = fmaf(l, -2.0f, x + st[2]);
  const float bn = fmaf(sum * -h2, b, fmaf(h, e, b));
  const float ln = fmaf(h2, b, fmaf(gh, e, l));
  st[0] = bn;
  st[1] = ln;
  st[2] = x;
  *lo = ln;
  *bp = bn;
  *hp = fmaf(-k, bn, x) - ln;
}

/* The filter modulation's one-poles at the tick rate, on the LFO's input
 * and the Filter Freq route's: bilinear, at the LFO's smoothing frequency
 * (200 Hz, falling for audio-rate LFOs to 15 Hz) within half the tick rate.
 */
static void filter_mod_coefs(const le_operator* d, le_operator_voice* v) {
  float free_hz;
  const float f = lfo_rate(d, v->key, v->mod[DST_LFO_RATE], &free_hz);
  float lp = 200.0f;
  if (25.0f <= f) {
    lp = ((f + -25.0f) / -35.0f) * 185.0f + 200.0f;
    if (lp <= 15.0f) lp = 15.0f;
  }
  const float rate = (float)d->sample_rate / (float)LE_OPERATOR_TICK;
  const float fc = lp <= rate * 0.5f ? lp : rate * 0.5f;
  const float t = tanf((fc * 3.1415927f) / rate);
  const float den = 1.0f / t + 1.0f;
  v->fm_b0 = 1.0f / den;
  v->fm_a1 = (1.0f - 1.0f / t) / den;
}

static float filter_lfo_in(const le_operator* d, const le_operator_voice* v) {
  if (v->lfo_kind == 0 || !vi(d, LE_OPERATOR_FILTER_LFO_ON)) return 0.0f;
  return (v->lfo_a * 0.5f) * 48.0f;
}

/* The route's one-pole settled on `in`. */
static void filter_route_snap(le_operator_voice* v, float in) {
  v->fm_y = in;
  v->fm_x = in * v->fm_b0;
}

/* At the note's start both settle on their input. */
static void filter_mod_start(const le_operator* d, le_operator_voice* v) {
  filter_mod_coefs(d, v);
  const float l = filter_lfo_in(d, v);
  v->fl_y = l;
  v->fl_x = l * v->fm_b0;
  v->fm_in = v->mod[DST_FILTER_FREQ];
  v->fm_moving = mod_moving(d, v, DST_FILTER_FREQ);
  v->fm_settle = 0;
  filter_route_snap(v, v->fm_in);
}

/* The route's one-pole, one step towards `in`. */
static void filter_route_step(le_operator_voice* v, float in) {
  const float x = in * v->fm_b0;
  v->fm_y = fmaf(-v->fm_y, v->fm_a1, v->fm_x + x);
  v->fm_x = x;
}

/* A tick: the LFO's step, and the route's. A moving source steps the
 * route each tick with its value. Otherwise, as in Live, a route that has
 * not reached its value (a controller moved, or its moving source stopped
 * more than 0.01 away) steps each tick until it is within 0.01, then
 * settles on it. */
static void filter_mod_tick(const le_operator* d, le_operator_voice* v, int moving) {
  filter_mod_coefs(d, v);
  if (v->lfo_kind != 0 && vi(d, LE_OPERATOR_FILTER_LFO_ON)) {
    const float x = filter_lfo_in(d, v) * v->fm_b0;
    v->fl_y = fmaf(-v->fl_y, v->fm_a1, v->fl_x + x);
    v->fl_x = x;
  }
  if (moving) {
    v->fm_in = v->mod[DST_FILTER_FREQ];
    v->fm_settle = 0;
    filter_route_step(v, v->fm_in);
  } else if (v->fm_settle) {
    filter_route_step(v, v->fm_in);
    if (!(0.01f < fabsf(v->fm_y - v->fm_in))) {
      filter_route_snap(v, v->fm_in);
      v->fm_settle = 0;
    }
  } else if (v->fm_moving) {
    if (0.01f < fabsf(v->fm_y - v->fm_in)) v->fm_settle = 1;
    else filter_route_snap(v, v->fm_in);
  }
  v->fm_moving = moving;
}

/* The route's value changed with no moving source driving it: it steps
 * once now, then settles at the ticks. */
static void filter_route_moved(const le_operator* d, le_operator_voice* v) {
  const float in = v->mod[DST_FILTER_FREQ];
  if (in == v->fm_in || mod_moving(d, v, DST_FILTER_FREQ)) return;
  v->fm_in = in;
  filter_route_step(v, in);
  v->fm_settle = 1;
}

/* ---- voices ---- */

/* Spread in whole percent: Live plays 0.5 % as off and 1 % as Spread */
static float spread_pct(const le_operator* d) { return floorf(vf(d, LE_OPERATOR_SPREAD)); }

static const int32_t kVoiceCounts[16] = {1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 32, 48};

static int sounding(const le_operator_voice* v) {
  return v->state == LE_OPERATOR_VOICE_HELD || v->state == LE_OPERATOR_VOICE_RELEASED ||
         v->state == LE_OPERATOR_VOICE_SUSTAINED;
}

/* The fast fade every operator envelope takes when its voice is stolen
 * (1 ms, at least 32 samples), plus the sample it takes to end. */
static int32_t fade_samples(const le_operator* d) {
  const float n = (float)(int32_t)roundf(env_rate_ms(d, 0));
  return (int32_t)(n < 32.0f ? 32.0f : n);
}

static void steal_voice(le_operator* d, le_operator_voice* v) {
  if (v->state == LE_OPERATOR_VOICE_FREE || v->state == LE_OPERATOR_VOICE_FADING) return;
  if (v->wait > 0) {
    v->state = LE_OPERATOR_VOICE_FREE;
    return;
  }
  v->state = LE_OPERATOR_VOICE_FADING;
  const float ms = env_rate_ms(d, 1);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
    env_steal(&v->env[op], &p, ms);
  }
}

static int32_t fade_note(le_operator* d, uint64_t serial) {
  int32_t left = 0;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    le_operator_voice* v = &d->voices[i];
    if (v->state == LE_OPERATOR_VOICE_FREE || v->serial != serial) continue;
    const int32_t n = v->wait > 0 ? v->wait : fade_samples(d);
    if (n > left) left = n;
    steal_voice(d, v);
  }
  return left;
}

static int32_t note_count(const le_operator* d) {
  int32_t n = 0;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    n += sounding(&d->voices[i]) && d->voices[i].side != SIDE_RIGHT;
  }
  return n;
}

static int32_t voice_count(const le_operator* d) {
  int32_t n = kVoiceCounts[vi(d, LE_OPERATOR_VOICES)];
  const int32_t lim = spread_pct(d) > 0.0f ? d->voice_limit / 2 : d->voice_limit;
  if (n > lim) n = lim;
  return n < 1 ? 1 : n;
}

static le_operator_voice* oldest(le_operator* d, int32_t state) {
  le_operator_voice* old = NULL;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    le_operator_voice* v = &d->voices[i];
    if (v->state == state && (old == NULL || v->serial < old->serial)) old = v;
  }
  return old;
}

static le_operator_voice* free_slot(le_operator* d) {
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    if (d->voices[i].state == LE_OPERATOR_VOICE_FREE) return &d->voices[i];
  }
  le_operator_voice* v = oldest(d, LE_OPERATOR_VOICE_FADING);
  if (v != NULL) return v;
  return oldest(d, LE_OPERATOR_VOICE_RELEASED);
}

/* The envelopes' EnvTime and key factor, and an envelope's velocity factor. */
static float env_fglob(const le_operator* d, const le_operator_voice* v, int32_t key) {
  const float e = v->mod[DST_TIME] * 0.01f;
  const float k = vf(d, LE_OPERATOR_ENV_TIME_KEY) * 0.01f;
  const float t = ((float)key + -70.0f) * k;
  return exp2_linear(fmaf(t + t, -0.007874016f, e) * 3.0f);
}
static float env_fvel(float tvel_pct, float vel127) {
  const float s = tvel_pct * 0.01f;
  if (s == 0.0f) return 1.0f;
  return exp2_linear((vel127 + -70.0f) * s * 8.0f * -0.007874016f);
}

static void env_init_factors(le_operator_env* e, const env_par* p, float fglob, float vel127) {
  e->fvel = env_fvel(p->tvel, vel127);
  e->fglob = fglob;
  e->fmod = 1.0f;
}

/* Clears a voice's sound state (the voice's end, and the per-note reset). */
static void voice_clear(le_operator_voice* v) {
  const uint32_t rng = v->rng;
  const float sh_val = v->sh_val, sh_phase = v->sh_phase;
  memset(v, 0, sizeof(*v));
  v->rng = rng;
  v->sh_val = sh_val;
  v->sh_phase = sh_phase;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    v->env[op].state = ENV_OFF;
    v->env[op].timer = -1;
    v->env[op].repeat = -1.0;
    v->env[op].b = 1.0f;
    v->env[op].scale = 1.0f;
    v->env[op].res = 1.0f;
  }
  le_operator_env* others[4] = {&v->lenv, &v->penv, &v->fenv, &v->aenv};
  for (int32_t i = 0; i < 4; ++i) {
    others[i]->state = ENV_OFF;
    others[i]->timer = -1;
    others[i]->repeat = -1.0;
    others[i]->b = 1.0f;
    others[i]->scale = 1.0f;
    others[i]->res = 1.0f;
  }
  v->penv.curved = 1;
  v->fenv.curved = 1;
  v->aenv.curved = 1;
  v->fenv.res = v->aenv.res = (float)LE_OPERATOR_TICK;
  v->pmul = v->pmul_prev = 1.0f;
}

/* The output gains: Volume and an equal-power pan with unity at the
 * centre, in double precision. */
static void voice_gains(const le_operator* d, le_operator_voice* v, float* gl, float* gr) {
  float q = v->mod[DST_PAN] + v->pan;
  q = q < -1.0f ? -1.0f : fminf(q, 1.0f);
  const double th = fma((double)q, 0.7853981633974483, 0.7853981633974483);
  double l = cos(th) * 1.4142135623730951;
  double r = cos(1.5707963267948966 - th) * 1.4142135623730951;
  l = fmax(l, 1e-05);
  r = fmax(r, 1e-05);
  const float vol = vf(d, LE_OPERATOR_VOLUME);
  *gl = (v->mod[DST_VOLUME] * vol) * (float)l;
  *gr = (v->mod[DST_VOLUME] * vol) * (float)r;
  if (v->side == SIDE_LEFT) *gr = 0.0f;
  if (v->side == SIDE_RIGHT) *gl = 0.0f;
}

/* The MIDI sources' values for the voice. */
static void voice_sources(const le_operator* d, le_operator_voice* v) {
  const float vel = ((v->velocity + -64.0f) / 127.0f);
  float key = ((float)v->key - vf(d, LE_OPERATOR_ROUTE_NEUTRAL_KEY)) / 127.0f;
  key = key + key;
  v->src[SRC_VELOCITY] = vel + vel;
  v->src[SRC_KEY] = key < -1.0f ? -1.0f : fminf(key, 1.0f);
  v->src[SRC_PRESSURE] = d->pressure;
  v->src[SRC_BEND] = d->bend;
  v->src[SRC_MOD] = d->mod;
}

/* Every destination's value: at the note's start (`first`), and each tick
 * for those a moving source drives or when a controller moved; then the
 * smoothed ones' glides. */
static void voice_mod_values(le_operator* d, le_operator_voice* v, int first) {
  float old[LE_OPERATOR_ROUTE_SOURCES];
  memcpy(old, v->src, sizeof(old));
  voice_sources(d, v);
  const int moved = memcmp(old, v->src, sizeof(old)) != 0 || v->remod;
  v->remod = 0;
  for (int32_t dst = 1; dst < LE_OPERATOR_DESTS; ++dst) {
    /* the pitch envelope's amount comes first: its source amount needs it */
    const int32_t t = dst == 1 ? DST_PITCH_ENV : dst <= DST_PITCH_ENV ? dst - 1 : dst;
    /* a destination a moving source drives takes each value at once: its
     * smoothing is off while such a source is connected */
    const int moving = mod_moving(d, v, t);
    if (first || moved || moving) mod_set(v, t, mod_eval(d, v, t), first || moving);
  }
  if (!first) {
    for (int32_t dst = 1; dst < LE_OPERATOR_DESTS; ++dst) mod_glide(v, dst);
  }
}

/* An operator's modulation level: its volume route, FM Drive for a
 * modulator, the crossfade. */
static float osc_mod_level(const le_operator_voice* v, int32_t alg, int32_t op) {
  float lvl = v->mod[DST_VOL_A + op];
  if (!is_carrier(alg, op)) lvl = lvl * v->mod[DST_FM_DRIVE];
  const float x = op == 0 || op == 2 ? v->mod[DST_XFADE_AC] : v->mod[DST_XFADE_BD];
  return op < 2 ? lvl * (1.0f - x) : lvl * (x + 1.0f);
}

/* What follows from the destinations: the operators' modulation levels
 * (ramped over the tick, or set at the start), Tone and feedback, a fixed
 * operator's frequency, the LFO's rate and envelope scale. */
static void voice_mod_apply(le_operator* d, le_operator_voice* v, int first) {
  const int32_t alg = vi(d, LE_OPERATOR_ALGORITHM);
  const float n = (float)(LE_OPERATOR_TICK * (aa_on(d) ? 2 : 1));
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    const float lvl = osc_mod_level(v, alg, op);
    if (first) {
      o->amp = lvl;
      o->amp_step = 0.0f;
    } else {
      o->amp_step = lvl == o->amp ? 0.0f : (lvl - o->amp) / n;
    }
  }
  const float rate = engine_rate(d);
  const float tone = v->mod[DST_TONE];
  const float fb = v->mod[DST_FEEDBACK];
  if (tone != v->tone_in || fb != v->fb_in) {
    v->tone_in = tone;
    v->fb_in = fb;
    float hz = tone_hz(tone);
    hz = hz <= rate * 0.5f ? hz : rate * 0.5f;
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
      const int f = kIn[alg][op] == FB_IN;
      const float amount = (fb * opf(d, op, LE_OPERATOR_OP_FEEDBACK)) * 0.01f * 0.3333f;
      osc_filter(&v->osc[op], f, amount, hz, rate);
    }
  }
  if (v->mod[DST_FIXED] != v->fixed_in) {
    v->fixed_in = v->mod[DST_FIXED];
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
      le_operator_osc* o = &v->osc[op];
      const le_operator_wave* w = op_wave(d, op);
      if (w->white || !o->fixed) continue;
      o->ratio = op_ratio(d, v, op);
      o->inc = o->ratio * o->base;
      o->table = pick_table(w, o->inc, v->aa);
    }
  }
  if (v->lfo_kind != 0) {
    float free_hz;
    const float hz = lfo_rate(d, v->key, v->mod[DST_LFO_RATE], &free_hz);
    if (hz != v->lfo_hz) lfo_set_hz(v, hz, (float)d->sample_rate);
    const float g = (v->velocity * 0.007874016f + -0.5f) * vf(d, LE_OPERATOR_LFO_AMOUNT_VEL) + 0.5f;
    const env_par p = env_par_at(d, LE_OPERATOR_LFO_ENV);
    env_rescale(&v->lenv, &p, v->mod[DST_LFO_AMOUNT] * g * g * 4.0f, env_rate_ms(d, 0));
  }
}

/* A glide from `from` to `to`: a step every 32 samples, time x rate / 1000
 * / 32 of them (at least 1), then the target. */
static void glide_start(const le_operator* d, le_operator_voice* v, float from, float to) {
  float n = ((vf(d, LE_OPERATOR_GLIDE_TIME) * (float)d->sample_rate) * 0.001f) / 32.0f;
  n = n < 1.0f ? 1.0f : n;
  v->glide_ticks = (int32_t)n;
  v->glide_count = 0;
  v->glide_wait = 33; /* counted down from this sample: the first step comes 32 later */
  v->glide_from = from;
  v->pitch_step = (to - from) / n;
}

/* The operators' increments and tables at the voice's pitch now, when its
 * frequency moved: the glide, Spread, Transpose and the bend (with its
 * range) reach a sounding note at once, as in Live. A fixed operator and
 * Noise White keep theirs. */
static void voice_retune_pitch(le_operator* d, le_operator_voice* v) {
  const float hz = note_hz(voice_pitch(d, v));
  if (hz == v->hz) return;
  v->hz = hz;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    const le_operator_wave* w = op_wave(d, op);
    if (w->white || o->fixed) continue;
    o->inc = v->hz * o->ratio * o->base;
    o->table = pick_table(w, o->inc, v->aa);
  }
}

/* A glide's step, and the operators' increments at the new pitch. */
static void glide_step(le_operator* d, le_operator_voice* v) {
  v->pitch = (v->glide_count == 0 ? v->glide_from : v->pitch) + v->pitch_step;
  if (v->glide_count < v->glide_ticks) {
    v->glide_wait = 32;
  } else {
    v->pitch = (float)v->note;
    v->glide_ticks = 0;
  }
  v->glide_count++;
  voice_retune_pitch(d, v);
}

static void start_voice(le_operator* d, le_operator_voice* v, uint32_t origin, int32_t note,
                        float vel127, uint64_t serial, int32_t side, float pan_rnd, int glide) {
  const int32_t wait = v->wait;
  voice_clear(v);
  v->wait = wait;
  v->pan_rnd = pan_rnd;
  v->glide = glide;
  v->state = LE_OPERATOR_VOICE_HELD;
  v->note = note;
  v->key = note;
  v->origin = origin;
  v->serial = serial;
  v->side = side;
  v->velocity = vel127;
  const float spread = spread_pct(d) / 100.0f;
  v->detune = side == SIDE_LEFT ? -0.1f * spread : side == SIDE_RIGHT ? 0.1f * spread : 0.0f;
  /* the latched pan: key, the panorama and the random draw */
  v->pan = ((vf(d, LE_OPERATOR_PAN_KEY) * 0.01f) * (((float)note + -60.0f) * 0.015625f) +
            vf(d, LE_OPERATOR_PAN)) +
           (vf(d, LE_OPERATOR_PAN_RANDOM) * 0.01f) * (pan_rnd + pan_rnd);
  /* a new voice that glides sounds at pitch 0 until the glide's first step,
   * which starts from the last note */
  v->pitch = glide ? 0.0f : (float)note;
  if (glide) glide_start(d, v, d->last_pitch, (float)note);
  v->tick = LE_OPERATOR_TICK;
  if (v->wait > 0) return;
  /* the routes' destinations from the MIDI sources, then the pitch, the
   * operators' tuning and levels, the envelopes' scales */
  voice_mod_values(d, v, 1);
  voice_oscs(d, v);
  voice_mod_apply(d, v, 1);
  const float fglob = env_fglob(d, v, v->key);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
    env_init_factors(&v->env[op], &p, fglob, vel127);
    v->env[op].scale = v->osc[op].on ? v->osc[op].gain * v->osc[op].level : 0.0f;
  }
  /* the note's start: the LFO, the pitch
   * envelope, then each operator's phase and envelope */
  if (vi(d, LE_OPERATOR_LFO_ON)) {
    lfo_setup(d, v);
    const env_par p = env_par_at(d, LE_OPERATOR_LFO_ENV);
    env_init_factors(&v->lenv, &p, fglob, vel127);
    lfo_start(d, v);
    v->src[MSRC_LFO] = clampf(v->lfo, -1.0f, 1.0f);
  }
  /* the pitch envelope's time factors are the note's whether it runs or
   * not: it can be switched on later */
  const env_par pp = penv_par(d, v);
  env_init_factors(&v->penv, &pp, fglob, vel127);
  v->penv_on = vi(d, LE_OPERATOR_PITCH_ENV_ON);
  if (v->penv_on) {
    env_note_on(&v->penv, &pp, env_rate_ms(d, 0), d->clock, d->bpm, d->sample_rate);
    v->pmul_prev = v->penv.y;
    /* its event copy: the same envelope on the levels / 48, a tick a step
     * */
    const env_par q = aenv_par(d);
    env_init_factors(&v->aenv, &q, fglob, vel127);
    env_note_on(&v->aenv, &q, env_rate_ms(d, 0), d->clock, d->bpm, d->sample_rate);
    v->src[MSRC_ENV] = v->aenv.y;
    env_curve_tick(&v->aenv);
    v->aenv_on = 1;
  }
  /* the sources that move: their first values reach their destinations
   * at the note's start */
  for (int32_t dst = 1; dst < LE_OPERATOR_DESTS; ++dst) {
    if (mod_moving(d, v, dst)) mod_set(v, dst, mod_eval(d, v, dst), 1);
  }
  voice_mod_apply(d, v, 1);
  const float ms = env_rate_ms(d, 1);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const float u = opi(d, op, LE_OPERATOR_OP_RETRIGGER) ? opf(d, op, LE_OPERATOR_OP_PHASE) * 0.01f
                                                         : lcg_unit(&v->rng);
    v->osc[op].phase = (float)(int32_t)(u * (float)N_TABLE);
    const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
    env_note_on(&v->env[op], &p, ms, d->clock, d->bpm, d->sample_rate);
  }
  {
    const env_par p = env_par_at(d, LE_OPERATOR_FILTER_ENV);
    env_init_factors(&v->fenv, &p, fglob, vel127);
    if (vi(d, LE_OPERATOR_FILTER_ON)) {
      /* an event envelope: it passes on its start now and computes its
       * next value */
      env_note_on(&v->fenv, &p, env_rate_ms(d, 0), d->clock, d->bpm, d->sample_rate);
      v->fenv_out = v->fenv.y;
      env_curve_tick(&v->fenv);
    }
  }
  filter_mod_start(d, v);
  voice_gains(d, v, &v->gl, &v->gr);
  v->gl_to = v->gl;
  v->gr_to = v->gr;
}

static void held_push(le_operator* d, uint32_t origin, int32_t note) {
  if (d->held_n == LE_OPERATOR_HELD_MAX) {
    memmove(d->held_note, d->held_note + 1, sizeof(int32_t) * (LE_OPERATOR_HELD_MAX - 1));
    memmove(d->held_origin, d->held_origin + 1, sizeof(uint32_t) * (LE_OPERATOR_HELD_MAX - 1));
    d->held_n--;
  }
  d->held_note[d->held_n] = note;
  d->held_origin[d->held_n] = origin;
  d->held_n++;
}

static void held_drop(le_operator* d, uint32_t origin) {
  int32_t keep = 0;
  for (int32_t i = 0; i < d->held_n; ++i) {
    if (d->held_origin[i] == origin) continue;
    d->held_note[keep] = d->held_note[i];
    d->held_origin[keep] = d->held_origin[i];
    keep++;
  }
  d->held_n = keep;
}

/* The note's end: every operator envelope,
 * then the LFO's and the pitch envelope's when they run. */
static void release_voice(le_operator* d, le_operator_voice* v) {
  v->state = LE_OPERATOR_VOICE_RELEASED;
  if (v->wait > 0) return;
  const float ms = env_rate_ms(d, 1);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
    env_note_off(&v->env[op], &p, ms);
  }
  if (v->lfo_kind != 0) {
    const env_par p = env_par_at(d, LE_OPERATOR_LFO_ENV);
    env_note_off(&v->lenv, &p, env_rate_ms(d, 0));
  }
  if (v->penv_on) {
    const env_par p = penv_par(d, v);
    env_note_off(&v->penv, &p, env_rate_ms(d, 0));
  }
  if (v->aenv_on) {
    const env_par p = aenv_par(d);
    env_note_off(&v->aenv, &p, env_rate_ms(d, 0));
    v->aenv.fresh = v->tick == 1;
  }
  if (vi(d, LE_OPERATOR_FILTER_ON)) {
    const env_par p = env_par_at(d, LE_OPERATOR_FILTER_ENV);
    env_note_off(&v->fenv, &p, env_rate_ms(d, 0));
    v->fenv.fresh = v->tick == 1;
  }
}

static void let_go(le_operator* d, le_operator_voice* v) {
  if (d->sustain_n > 0) {
    v->state = LE_OPERATOR_VOICE_SUSTAINED;
  } else {
    release_voice(d, v);
  }
}

int32_t le_operator_note_on(le_operator* d, uint32_t origin, int32_t note, int32_t velocity,
                            int chord) {
  if (d == NULL || note < 0 || note > 127 || velocity < 1 || velocity > 127) return -1;
  const float vel = (float)velocity;
  if (!chord) {
    for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
      le_operator_voice* v = &d->voices[i];
      if (v->state == LE_OPERATOR_VOICE_HELD && v->origin == origin) let_go(d, v);
    }
    held_drop(d, origin);
  }
  const int32_t count = voice_count(d);
  /* mono legato: with portamento on, a held voice glides to the new note */
  if (count == 1 && vi(d, LE_OPERATOR_GLIDE_ON) && d->held_n > 0) {
    int retuned = 0;
    for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
      le_operator_voice* v = &d->voices[i];
      if (v->state != LE_OPERATOR_VOICE_HELD) continue;
      glide_start(d, v, v->pitch, (float)note);
      v->note = note;
      v->origin = origin;
      retuned = 1;
    }
    if (retuned) {
      held_push(d, origin, note);
      d->last_pitch = (float)note;
      return 0;
    }
  }
  held_push(d, origin, note);
  int glide = vi(d, LE_OPERATOR_GLIDE_ON) && d->played && le_operator_active(d) > 0;
  int took = 0;
  int32_t wait = 0;
  if (vi(d, LE_OPERATOR_RETRIGGER_MODE)) {
    for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
      le_operator_voice* v = &d->voices[i];
      if (sounding(v) && v->note == note) {
        const int32_t n = fade_note(d, v->serial);
        if (n > wait) wait = n;
        took = 1;
      }
    }
  }
  while (note_count(d) >= count) {
    le_operator_voice* v = oldest(d, LE_OPERATOR_VOICE_RELEASED);
    if (v == NULL) v = oldest(d, LE_OPERATOR_VOICE_SUSTAINED);
    if (v == NULL) v = oldest(d, LE_OPERATOR_VOICE_HELD);
    if (v == NULL) break;
    const int32_t n = fade_note(d, v->serial);
    if (n > wait) wait = n;
    d->stolen++;
    took = 1;
  }
  if (took) glide = 0;
  const uint64_t serial = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  const float pan_rnd = lcg_bipolar(&d->rng);
  const int32_t sides = spread_pct(d) > 0.0f ? 2 : 1;
  for (int32_t s = 0; s < sides; ++s) {
    le_operator_voice* a = free_slot(d);
    if (a == NULL) break;
    a->wait = took ? wait : 0;
    const float rnd = s == 0 ? pan_rnd : lcg_bipolar(&d->rng);
    start_voice(d, a, origin, note, vel, serial, sides == 1 ? SIDE_BOTH : s == 0 ? SIDE_LEFT : SIDE_RIGHT,
                rnd, glide);
  }
  d->last_pitch = (float)note;
  d->played = 1;
  return 0;
}

void le_operator_note_off(le_operator* d, uint32_t origin) {
  if (d == NULL) return;
  held_drop(d, origin);
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    le_operator_voice* v = &d->voices[i];
    if (v->state == LE_OPERATOR_VOICE_HELD && v->origin == origin) let_go(d, v);
  }
}
static void release_sustained(le_operator* d) {
  if (d->sustain_n > 0) return;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    if (d->voices[i].state == LE_OPERATOR_VOICE_SUSTAINED) release_voice(d, &d->voices[i]);
  }
}

int32_t le_operator_sustain(le_operator* d, uint32_t origin, int on) {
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
  if (d->sustain_n >= LE_OPERATOR_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  return 0;
}

void le_operator_expression(le_operator* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  const float lo = kind == LE_SYNTH_BEND ? -1.0f : 0.0f;
  value = clampf(value, lo, 1.0f);
  if (kind == LE_SYNTH_BEND) d->bend = value;
  else if (kind == LE_SYNTH_MOD) d->mod = value;
  else if (kind == LE_SYNTH_PRESSURE) d->pressure = value;
}

void le_operator_release_matching(le_operator* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) d->sustain[i] = d->sustain[--d->sustain_n];
  }
  for (int32_t i = d->held_n - 1; i >= 0; --i) {
    if (i < d->held_n && (d->held_origin[i] & mask) == value) held_drop(d, d->held_origin[i]);
  }
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    le_operator_voice* v = &d->voices[i];
    if (v->state == LE_OPERATOR_VOICE_HELD && (v->origin & mask) == value) {
      let_go(d, v);
    } else if (v->state == LE_OPERATOR_VOICE_SUSTAINED && d->sustain_n == 0) {
      release_voice(d, v);
    }
  }
}

int32_t le_operator_held(const le_operator* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    const le_operator_voice* v = &d->voices[i];
    if (v->state == LE_OPERATOR_VOICE_HELD && v->origin == origin) return 1;
  }
  return 0;
}

void le_operator_cut(le_operator* d) {
  if (d == NULL) return;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) steal_voice(d, &d->voices[i]);
  d->sustain_n = 0;
  d->held_n = 0;
  d->bend = d->mod = d->pressure = 0.0f;
}

void le_operator_share_clock(le_operator* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

uint64_t le_operator_oldest(const le_operator* d, int released) {
  uint64_t old = UINT64_MAX;
  if (d == NULL) return old;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    const le_operator_voice* v = &d->voices[i];
    if (!sounding(v) || (released && v->state == LE_OPERATOR_VOICE_HELD)) continue;
    if (v->serial < old) old = v->serial;
  }
  return old;
}

int32_t le_operator_fade_oldest(le_operator* d, int released) {
  const uint64_t old = le_operator_oldest(d, released);
  if (old == UINT64_MAX) return 0;
  const int32_t before = le_operator_active(d);
  fade_note(d, old);
  d->stolen++;
  return before - le_operator_active(d);
}

int32_t le_operator_active(const le_operator* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) n += sounding(&d->voices[i]);
  return n;
}

int32_t le_operator_fading(const le_operator* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    n += d->voices[i].state == LE_OPERATOR_VOICE_FADING;
  }
  return n;
}

void le_operator_set_voice_limit(le_operator* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_OPERATOR_VOICE_SLOTS ? LE_OPERATOR_VOICE_SLOTS : limit;
  while (le_operator_active(d) > d->voice_limit) {
    if (!le_operator_fade_oldest(d, 0)) break;
  }
}

/* ---- rendering ---- */

/* The pitch envelope switched while the note sounds: on, it starts as at
 * the note's start (attack or decay, its Beat or Sync repeat counted from
 * now); either way the operators' last pitch factor is 1. Its event copy,
 * destination B's source, starts only with a note, as Live's does: switched
 * off it stops at 0 and no longer moves, and switched on again it stays
 * stopped until the next note. Destination B takes the change at the next
 * tick. */
static void voice_follow_pitch_env(le_operator* d, le_operator_voice* v) {
  const int32_t on = vi(d, LE_OPERATOR_PITCH_ENV_ON);
  if (on == v->penv_on) return;
  v->penv_on = on;
  v->pmul_prev = 1.0f;
  v->remod = 1;
  if (!on) {
    if (v->aenv_on) {
      v->aenv_on = 0;
      v->aenv.state = ENV_OFF;
      v->aenv.timer = -1;
      v->src[MSRC_ENV] = 0.0f;
    }
    return;
  }
  const env_par p = penv_par(d, v);
  env_note_on(&v->penv, &p, env_rate_ms(d, 0), d->clock, d->bpm, d->sample_rate);
}

/* Operator op's increment, table and gain for its tuning now (Fixed, the
 * ratio or Hz, Antialias's rate), from the voice's current pitch; a new
 * gain rescales its envelope, at `ms` an envelope step. */
static void osc_retune(le_operator* d, le_operator_voice* v, int32_t op, float ms) {
  le_operator_osc* o = &v->osc[op];
  const le_operator_wave* w = op_wave(d, op);
  o->wave = d->wave_serial[op];
  o->base = (w->freq_mult * (float)N_TABLE) / ((float)d->sample_rate * (v->aa ? 2.0f : 1.0f));
  o->fixed = opi(d, op, LE_OPERATOR_OP_FIXED_ON);
  o->ratio = op_ratio(d, v, op);
  o->inc = w->white ? 1.0f : (o->fixed ? o->ratio : v->hz * o->ratio) * o->base;
  o->table = pick_table(w, o->inc, v->aa);
  const float gain = v->aa && w->white ? 1.4142135f : w->gain;
  if (gain == o->gain) return;
  o->gain = gain;
  if (o->on) {
    const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
    env_rescale(&v->env[op], &p, gain * o->level, ms);
  }
}

/* Antialias, an operator's Fixed switch or its ratio changed while the note
 * sounds: the operators follow. Antialias first aims each operator
 * envelope's running segment afresh: its length at the old step rate, less
 * the time gone counted in steps of the new size; then every operator's
 * increment, gain and input filter move to the new rate. */
static void voice_follow_tuning(le_operator* d, le_operator_voice* v) {
  const int32_t aa = aa_on(d);
  if (aa != v->aa) {
    const float ms_old = (float)(d->sample_rate * (v->aa ? 2 : 1)) / 1000.0f;
    const float res = aa ? 0.5f : 1.0f;
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
      le_operator_env* e = &v->env[op];
      const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
      const float gone = aa ? (float)e->since * 2.0f : (float)e->since * 0.5f;
      e->since = env_steps(gone);
      env_reaim(e, &p, res, gone, ms_old);
    }
    v->aa = aa;
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) osc_retune(d, v, op, ms_old);
    const int32_t alg = vi(d, LE_OPERATOR_ALGORITHM);
    const float rate = engine_rate(d);
    float hz = tone_hz(v->tone_in);
    hz = hz <= rate * 0.5f ? hz : rate * 0.5f;
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
      const float amount = (v->fb_in * opf(d, op, LE_OPERATOR_OP_FEEDBACK)) * 0.01f * 0.3333f;
      osc_filter(&v->osc[op], kIn[alg][op] == FB_IN, amount, hz, rate);
    }
    return;
  }
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const le_operator_osc* o = &v->osc[op];
    if (o->fixed != opi(d, op, LE_OPERATOR_OP_FIXED_ON) || o->ratio != op_ratio(d, v, op)) {
      osc_retune(d, v, op, env_rate_ms(d, 1));
    }
  }
}

/* An operator's Wave (or its user wave replaced), its On switch or the
 * algorithm changed while the note sounds: the note follows at once, as
 * Live's does. A new wave sets the operator's increment, table and gain
 * afresh; On scales its envelope to its level or to 0; a new algorithm
 * sets every operator's input filter (Tone, or the feedback FIR), which
 * envelopes end at -60 dB as a carrier's, and the levels, which ramp over
 * the tick when a moving source drives them and are set at once otherwise.
 */
static void voice_follow_ops(le_operator* d, le_operator_voice* v) {
  const float ms = env_rate_ms(d, 1);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    if (v->osc[op].wave != d->wave_serial[op]) osc_retune(d, v, op, ms);
    le_operator_osc* o = &v->osc[op];
    const int32_t on = opi(d, op, LE_OPERATOR_OP_ON);
    if (on != o->on) {
      o->on = on;
      const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
      env_rescale(&v->env[op], &p, on ? o->gain * o->level : 0.0f, ms);
    }
  }
  const int32_t alg = vi(d, LE_OPERATOR_ALGORITHM);
  if (alg == v->alg) return;
  v->alg = alg;
  const float rate = engine_rate(d);
  float hz = tone_hz(v->tone_in);
  hz = hz <= rate * 0.5f ? hz : rate * 0.5f;
  const float n = (float)(LE_OPERATOR_TICK * (v->aa ? 2 : 1));
  const int xf_ac = mod_moving(d, v, DST_XFADE_AC), xf_bd = mod_moving(d, v, DST_XFADE_BD);
  const int drive = mod_moving(d, v, DST_FM_DRIVE);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    le_operator_osc* o = &v->osc[op];
    const float amount = (v->fb_in * opf(d, op, LE_OPERATOR_OP_FEEDBACK)) * 0.01f * 0.3333f;
    osc_filter(o, kIn[alg][op] == FB_IN, amount, hz, rate);
    v->env[op].early = is_carrier(alg, op);
    const float lvl = osc_mod_level(v, alg, op);
    const int moving = mod_moving(d, v, DST_VOL_A + op) || (op == 0 || op == 2 ? xf_ac : xf_bd) ||
                       (!is_carrier(alg, op) && drive);
    if (moving) {
      o->amp_step = lvl == o->amp ? 0.0f : (lvl - o->amp) / n;
    } else {
      o->amp = lvl;
      o->amp_step = 0.0f;
    }
  }
}

/* The kernel's switches for this voice. */
static void kernel_setup(const le_operator* d, const le_operator_voice* v, kernel_ctx* k) {
  k->alg = vi(d, LE_OPERATOR_ALGORITHM);
  k->interp = vi(d, LE_OPERATOR_INTERPOLATION);
  k->aa = aa_on(d);
  k->lfo_kind = v->lfo_kind;
  k->penv_on = v->penv_on;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    k->lfo_op[op] = opi(d, op, LE_OPERATOR_OP_LFO_ON);
    k->penv_op[op] = opi(d, op, LE_OPERATOR_OP_PITCH_ENV_ON);
  }
}

/* Whether every carrier's envelope has ended: the voice is over. */
/* Whether every carrier has begun its last fade (or ended), and one has not
 * ended yet. */
static int carriers_fading(const le_operator_voice* v, int32_t alg) {
  int fading = 0;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    if (!is_carrier(alg, op)) continue;
    const int32_t s = v->env[op].state;
    if (s != ENV_FADE && s != ENV_OFF) return 0;
    fading |= s == ENV_FADE;
  }
  return fading;
}

static int carriers_off(const le_operator_voice* v, int32_t alg) {
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    if (is_carrier(alg, op) && v->env[op].state != ENV_OFF) return 0;
  }
  return 1;
}

/* A modulation tick: Noise White's operators jump to a random place in
 * their table. */
static void voice_tick(le_operator* d, le_operator_voice* v) {
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    if (op_wave(d, op)->white) {
      v->osc[op].phase = (float)(int32_t)(lcg_unit(&v->rng) * (float)N_TABLE);
    }
  }
}

/* One output sample of the operators: the envelopes' due states, the LFO
 * and pitch envelope, then D, C, B, A, once or (Antialias) twice and
 * decimated. Returns the voice's mono sample; sets v->done when its
 * carriers have ended. */
static float voice_operators(le_operator* d, le_operator_voice* v, const kernel_ctx* k) {
  const float ms_op = env_rate_ms(d, 1), ms = env_rate_ms(d, 0);
  if (v->lfo_kind != 0) {
    const env_par p = env_par_at(d, LE_OPERATOR_LFO_ENV);
    env_due(&v->lenv, &p, ms, d->bpm, d->sample_rate);
  }
  if (k->penv_on) {
    const env_par p = penv_par(d, v);
    env_due(&v->penv, &p, ms, d->bpm, d->sample_rate);
  }
  if (k->penv_on) {
    v->pmul_prev = v->penv.y;
    env_curve_tick(&v->penv);
  }
  if (k->lfo_kind != 0) lfo_tick(v, k->interp);
  float mul[LE_OPERATOR_OPS];
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) mul[op] = osc_mul(v, k, op);
  float s[2] = {0.0f, 0.0f};
  const int32_t steps = k->aa ? 2 : 1;
  for (int32_t n = 0; n < steps; ++n) {
    int ended = 0;
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
      const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
      ended |= env_due(&v->env[op], &p, ms_op, d->bpm, d->sample_rate);
    }
    if (ended && carriers_off(v, k->alg)) {
      v->done = 1;
      return n == 0 ? 0.0f : s[0];
    }
    /* once every carrier has begun its last fade, the modulators fade
     * out with them over the same 1 ms */
    if (!v->mods_fade && carriers_fading(v, k->alg)) {
      v->mods_fade = 1;
      for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
        if (is_carrier(k->alg, op) || v->env[op].state == ENV_OFF) continue;
        const env_par p = env_par_at(d, LE_OPERATOR_OP(op, LE_OPERATOR_OP_ENV));
        env_set(&v->env[op], &p, ENV_FADE, 1, ms_op);
      }
    }
    s[n] = osc_tick(v, k->alg, k->interp, mul);
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) env_step(&v->env[op]);
  }
  env_step(&v->lenv);
  env_step(&v->penv);
  return k->aa ? decimate(v->dec, s[0], s[1]) : s[0];
}

/* The filter and shaper on one sample. */
static float voice_filter(le_operator* d, le_operator_voice* v, float x) {
  const int32_t type = vi(d, LE_OPERATOR_FILTER_TYPE);
  const int32_t slope = vi(d, LE_OPERATOR_FILTER_SLOPE);
  const int32_t circuit = type <= 1 ? vi(d, LE_OPERATOR_FILTER_CIRCUIT_LPHP)
                                    : vi(d, LE_OPERATOR_FILTER_CIRCUIT_BPNOMO);
  float y;
  if (circuit == CIRC_CLEAN) {
    float l, b, h;
    v->f_g = v->f_g + v->f_g_step;
    v->f_k = v->f_k + v->f_k_step;
    for (int32_t j = 0; j < 3; ++j) v->f_w[j] = v->f_w[j] + v->f_w_step[j];
    clean_tick(v->f_s[0], x, v->f_g, v->f_k, &l, &b, &h);
    y = clean_pick(type, v->f_w, l, b, h);
    if (slope) {
      v->f_g2 = v->f_g2 + v->f_g2_step;
      v->f_k2 = v->f_k2 + v->f_k2_step;
      clean_tick(v->f_s[1], y, v->f_g2, v->f_k2, &l, &b, &h);
      y = clean_pick(type, v->f_w, l, b, h);
    }
  } else {
    y = circ_tick(&v->f_circ, x);
  }
  const int32_t shaper = vi(d, LE_OPERATOR_SHAPER_TYPE);
  if (shaper) y = shaper_tick(v, shaper, v->mod[DST_SHAPER_DRIVE], vf(d, LE_OPERATOR_SHAPER_DRY_WET), y);
  return y;
}

/* The Clean filter's coefficients for this tick, ramped linearly over it. */
static void voice_filter_tick(le_operator* d, le_operator_voice* v) {
  filter_target ft;
  filter_targets(d, v, &ft);
  const int32_t type = vi(d, LE_OPERATOR_FILTER_TYPE);
  const int32_t circuit = type <= 1 ? vi(d, LE_OPERATOR_FILTER_CIRCUIT_LPHP)
                                    : vi(d, LE_OPERATOR_FILTER_CIRCUIT_BPNOMO);
  if (circuit != CIRC_CLEAN) {
    /* the circuit's cutoff, resonance and drive gain move over the tick in
     * double precision; at the note, or when the circuit changes, they are
     * set at once and the circuit starts from its rest point */
    const int32_t slope = vi(d, LE_OPERATOR_FILTER_SLOPE);
    const int32_t key = (circuit * 8 + type) * 2 + slope + 1;
    const float morph = v->mod[DST_FILTER_MORPH];
    if (!v->f_started || v->f_key != key) {
      v->f_started = 1;
      v->f_key = key;
      circ_init(&v->f_circ, (double)d->sample_rate, type, circuit, slope);
      circ_set(&v->f_circ, ft.fc, ft.r, ft.drive, 0.0f);
      if (type == 4) circ_set_morph(&v->f_circ, morph, 0.0f);
      circ_reset(&v->f_circ);
      return;
    }
    const float n = 1.0f / (float)LE_OPERATOR_TICK;
    circ_set(&v->f_circ, ft.fc, ft.r, ft.drive, n);
    if (type == 4) circ_set_morph(&v->f_circ, morph, n);
    return;
  }
  if (!v->f_started) {
    v->f_started = 1;
    v->f_g = v->f_g2 = ft.g;
    v->f_k = ft.k;
    v->f_k2 = ft.k2;
    memcpy(v->f_w, ft.w, sizeof(ft.w));
    v->f_g_step = v->f_k_step = v->f_g2_step = v->f_k2_step = 0.0f;
    v->f_w_step[0] = v->f_w_step[1] = v->f_w_step[2] = 0.0f;
    return;
  }
  const float n = 1.0f / (float)LE_OPERATOR_TICK;
  v->f_g_step = (ft.g - v->f_g) * n;
  v->f_k_step = (ft.k - v->f_k) * n;
  v->f_g2_step = (ft.g - v->f_g2) * n;
  v->f_k2_step = (ft.k2 - v->f_k2) * n;
  for (int32_t i = 0; i < 3; ++i) v->f_w_step[i] = (ft.w[i] - v->f_w[i]) * n;
}

static void render_voice(le_operator* d, le_operator_voice* v, double* left, double* right,
                         int32_t frames) {
  int32_t i = 0;
  if (v->wait > 0) {
    const int32_t n = v->wait < frames ? v->wait : frames;
    v->wait -= n;
    if (v->wait > 0) return;
    i = n;
    /* the voice it took has ended: the note starts now, released or
     * sustained if its key let go while it waited */
    const int32_t state = v->state;
    start_voice(d, v, v->origin, v->note, v->velocity, v->serial, v->side, v->pan_rnd, v->glide);
    if (state == LE_OPERATOR_VOICE_RELEASED) release_voice(d, v);
    else if (state == LE_OPERATOR_VOICE_SUSTAINED) v->state = state;
  }
  voice_follow_pitch_env(d, v);
  voice_follow_tuning(d, v);
  voice_follow_ops(d, v);
  voice_retune_pitch(d, v);
  kernel_ctx k;
  kernel_setup(d, v, &k);
  const int32_t filter_on = vi(d, LE_OPERATOR_FILTER_ON);
  for (; i < frames; ++i) {
    if (v->glide_ticks > 0 && --v->glide_wait == 0) glide_step(d, v);
    int mod_due = 0;
    if (--v->tick <= 0) {
      v->tick = LE_OPERATOR_TICK;
      voice_tick(d, v);
      /* the tick's events: the event envelopes, then the filter's
       * modulation, its frequency from the LFO's output so far */
      if (v->aenv_on) {
        const env_par q = aenv_par(d);
        v->src[MSRC_ENV] = env_event(&v->aenv, &q, env_rate_ms(d, 0), d->bpm, d->sample_rate);
      }
      if (filter_on) {
        const env_par p = env_par_at(d, LE_OPERATOR_FILTER_ENV);
        v->fenv_out = env_event(&v->fenv, &p, env_rate_ms(d, 0), d->bpm, d->sample_rate);
        const int moving = mod_moving(d, v, DST_FILTER_FREQ);
        if (moving) {
          if (v->lfo_kind != 0) v->src[MSRC_LFO] = clampf(v->lfo, -1.0f, 1.0f);
          mod_set(v, DST_FILTER_FREQ, mod_eval(d, v, DST_FILTER_FREQ), 1);
        }
        filter_mod_tick(d, v, moving);
      }
      mod_due = 1;
    }
    if (filter_on && !v->f_started) voice_filter_tick(d, v);
    float x = voice_operators(d, v, &k);
    if (v->done) {
      v->state = LE_OPERATOR_VOICE_FREE;
      return;
    }
    if (filter_on) {
      /* with the filter on, the voice's output fades to silence over 1 ms
       * (at least 32 samples) once its carriers have all begun their last
       * fade, the gains first taking their tick's targets */
      if (!v->out_fade && carriers_fading(v, k.alg)) {
        v->out_fade = 1;
        const float rate_ms = (float)d->sample_rate / 1000.0f;
        const float n = rate_ms < 32.0f ? 32.0f : (float)(int32_t)rate_ms;
        v->gl = v->gl_to;
        v->gr = v->gr_to;
        v->gl_step = (0.0f - v->gl) / n;
        v->gr_step = (0.0f - v->gr) / n;
      }
      x = voice_filter(d, v, x);
      /* the tick's cutoff reaches the filter from the next sample, its
       * coefficients stepped before each sample's use */
      if (v->tick == LE_OPERATOR_TICK) voice_filter_tick(d, v);
    }
    const float gl = v->gl, gr = v->gr;
    v->gl = gl + v->gl_step;
    v->gr = gr + v->gr_step;
    left[i] = left[i] + (double)(x * gl);
    right[i] = right[i] + (double)(x * gr);
    if (mod_due) {
      /* after the tick's sample: the LFO's output from it, the
       * destinations, the levels ramped from the next sample, and the
       * output gains' targets */
      if (v->lfo_kind != 0) v->src[MSRC_LFO] = clampf(v->lfo, -1.0f, 1.0f);
      voice_mod_values(d, v, 0);
      voice_mod_apply(d, v, 0);
      if (filter_on) filter_route_moved(d, v);
      if (!v->out_fade) {
        voice_gains(d, v, &v->gl_to, &v->gr_to);
        v->gl_step = (v->gl_to - v->gl) / (float)LE_OPERATOR_TICK;
        v->gr_step = (v->gr_to - v->gr) / (float)LE_OPERATOR_TICK;
      }
    }
  }
}

/* ---- init and parameters ---- */

/* A user wave's handover. The setting thread builds a wave into the set the
 * audio thread does not play and marks it built; the audio thread, taking
 * the values, swaps it for the set it played, which becomes the next
 * handover. Each side changes `user_slot` with a compare-and-swap, so a set
 * is never written while the audio thread plays it: the setting thread first
 * takes back a built set the audio thread has not taken yet, and the audio
 * thread does not take a set the setting thread has taken back. */
#define USER_BUILT 2u

int32_t le_operator_init(le_operator* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  tables_ensure();
  memset(d, 0, sizeof(*d));
  d->sample_rate = sample_rate;
  d->bpm = 120.0f;
  d->voice_limit = LE_OPERATOR_VOICE_SLOTS;
  d->rng = 0x2545f491u;
  for (int32_t p = 0; p < LE_OPERATOR_PARAMS; ++p) d->values[p] = param_def(p).def;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    float* store = d->user_tables[op][0];
    memcpy(store, g_user_default_store, sizeof(g_user_default_store));
    d->user[op][0] = g_user_default;
    for (int32_t l = 0; l < g_user_default.levels; ++l) {
      d->user[op][0].level[l] = store + (g_user_default.level[l] - g_user_default_store);
    }
    d->user_live[op] = 0;
    atomic_init(&d->user_slot[op], 1u);
    for (int32_t f = 0; f < LE_OPERATOR_USER_FIELDS; ++f) {
      d->user_built[op][f] = d->values[LE_OPERATOR_OP(op, LE_OPERATOR_OP_USER_COUNT + f)];
    }
  }
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    d->voices[i].rng = 0x9e3779b9u ^ (uint32_t)(i * 2654435761u);
  }
  return 0;
}

void le_operator_prepare_values(le_operator* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    float f[LE_OPERATOR_OP_FIELDS];
    float* u = f + LE_OPERATOR_OP_USER_COUNT;
    for (int32_t k = 0; k < LE_OPERATOR_USER_FIELDS; ++k) {
      const int32_t p = LE_OPERATOR_OP(op, LE_OPERATOR_OP_USER_COUNT + k);
      u[k] = le_operator_clamp(p, values[p]);
    }
    if (memcmp(u, d->user_built[op], sizeof(d->user_built[op])) == 0) continue;
    /* the handover set, taken back if it holds a wave not taken yet */
    uint32_t slot = atomic_load_explicit(&d->user_slot[op], memory_order_acquire);
    while ((slot & USER_BUILT) != 0u &&
           !atomic_compare_exchange_weak_explicit(&d->user_slot[op], &slot, slot & 1u,
                                                  memory_order_acq_rel,
                                                  memory_order_acquire)) {
    }
    const uint32_t set = slot & 1u;
    build_user_wave(f, &d->user[op][set], d->user_tables[op][set]);
    memcpy(d->user_built[op], u, sizeof(d->user_built[op]));
    atomic_store_explicit(&d->user_slot[op], set | USER_BUILT, memory_order_release);
  }
}

void le_operator_apply_values(le_operator* d, const float* values) {
  if (d == NULL || values == NULL) return;
  int32_t wave[LE_OPERATOR_OPS];
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) wave[op] = opi(d, op, LE_OPERATOR_OP_WAVE);
  for (int32_t p = 0; p < LE_OPERATOR_PARAMS; ++p) {
    d->values[p] = le_operator_clamp(p, values[p]);
  }
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const int32_t w = opi(d, op, LE_OPERATOR_OP_WAVE);
    int changed = w != wave[op];
    uint32_t slot = atomic_load_explicit(&d->user_slot[op], memory_order_acquire);
    if ((slot & USER_BUILT) != 0u &&
        atomic_compare_exchange_strong_explicit(&d->user_slot[op], &slot,
                                                (uint32_t)d->user_live[op],
                                                memory_order_acq_rel, memory_order_acquire)) {
      d->user_live[op] = (int32_t)(slot & 1u);
      changed |= w == 22;
    }
    if (changed) d->wave_serial[op]++;
  }
}

void le_operator_set_values(le_operator* d, const float* values) {
  le_operator_prepare_values(d, values);
  le_operator_apply_values(d, values);
}

void le_operator_set_tempo(le_operator* d, float bpm) {
  if (d != NULL && bpm > 0.0f && bpm == bpm) d->bpm = bpm;
}

void le_operator_render(le_operator* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  double accl[256], accr[256];
  int32_t done = 0;
  while (done < frames) {
    int32_t n = frames - done;
    if (n > 256) n = 256;
    memset(accl, 0, sizeof(double) * (size_t)n);
    memset(accr, 0, sizeof(double) * (size_t)n);
    for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
      le_operator_voice* v = &d->voices[i];
      if (v->state == LE_OPERATOR_VOICE_FREE) continue;
      render_voice(d, v, accl, accr, n);
    }
    for (int32_t i = 0; i < n; ++i) {
      left[done + i] = (float)accl[i];
      right[done + i] = (float)accr[i];
    }
    float free_hz;
    (void)lfo_rate(d, 60, 0.0f, &free_hz);
    d->lfo_free += (double)free_hz * (double)n / (double)d->sample_rate;
    if (d->lfo_free >= 1.0) d->lfo_free -= floor(d->lfo_free);
    d->clock += (double)n;
    done += n;
  }
}
