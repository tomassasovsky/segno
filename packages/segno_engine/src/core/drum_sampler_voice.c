/*
 * drum_sampler_voice.c — Live's Drum Sampler (drum_sampler_voice.h,
 * SEG-109), in a fixed arithmetic, precision and operation order.
 *
 * Each sample: the effect reads the sample part (play), the filter, the
 * envelope, the sub oscillator added after it, then the velocity, volume
 * and pan gains. What a note keeps from its start is set in start(); what
 * follows the settings while it plays, in follow().
 */
/* Multiply-adds are fused only where this file says fmaf: no other may be
 * fused. GCC ignores this pragma, so CMakeLists.txt and test/engine_build.sh
 * also pass -ffp-contract=off. */
#pragma STDC FP_CONTRACT OFF
#include "drum_sampler_voice.h"

#include <math.h>
#include <stddef.h>
#include <string.h>

#include "le_math.h"
#include "synth_voice.h" /* LE_SYNTH_SLIDE */

enum { FX_STRETCH = 0, FX_LOOP, FX_PITCH, FX_PUNCH, FX_8BIT, FX_FM, FX_RING, FX_SUB, FX_NOISE };
enum { ENV_ATTACK = 0, ENV_HOLD, ENV_DECAY, ENV_SUSTAIN, ENV_CUT };

#define LN_1000 -6.907759f  /* ln 0.001 */
#define LN_10000 -9.210345f /* ln 0.0001 */
#define SAMPLES_MAX 2147483520.0f

/* ---- parameters ---- */

/* How a setting's 0..1 position maps to its value. */
enum { MAP_WHOLE = 0, MAP_LINEAR, MAP_POWER, MAP_LOG10, MAP_LOG2, MAP_AS_IS };

typedef struct drs_def {
  float def, lo, hi;
  int32_t map;
  float power;
} drs_def;

static drs_def param_def(int32_t p) {
  switch (p) {
    case LE_DRS_GAIN: return (drs_def){1.0f, 0.0f, 16.0f, MAP_AS_IS, 0};
    case LE_DRS_TRANSPOSE: return (drs_def){0.0f, -48.0f, 48.0f, MAP_WHOLE, 0};
    case LE_DRS_DETUNE: return (drs_def){0.0f, -0.5f, 0.5f, MAP_LINEAR, 0};
    case LE_DRS_VOLUME_VEL: return (drs_def){0.35f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_MOD_SOURCE: return (drs_def){0.0f, 0.0f, 1.0f, MAP_WHOLE, 0};
    case LE_DRS_MOD_TARGET: return (drs_def){0.0f, 0.0f, 5.0f, MAP_WHOLE, 0};
    case LE_DRS_MOD_AMOUNT: return (drs_def){0.0f, -1.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_FILTER_ON: return (drs_def){1.0f, 0.0f, 1.0f, MAP_WHOLE, 0};
    case LE_DRS_FILTER_FREQ: return (drs_def){22000.0f, 30.0f, 22000.0f, MAP_LOG10, 0};
    case LE_DRS_FILTER_RES: return (drs_def){0.0f, 0.0f, 0.9f, MAP_LINEAR, 0};
    case LE_DRS_FILTER_TYPE: return (drs_def){1.0f, 0.0f, 3.0f, MAP_WHOLE, 0};
    case LE_DRS_FILTER_PEAK: return (drs_def){1.0f, 0.25118864f, 3.9810717f, MAP_LOG2, 0};
    case LE_DRS_ATTACK: return (drs_def){0.0001f, 0.0001f, 20.0f, MAP_LOG10, 0};
    case LE_DRS_HOLD: return (drs_def){0.3f, 0.001f, 60.0f, MAP_LOG10, 0};
    case LE_DRS_DECAY: return (drs_def){1.0f, 0.001f, 60.0f, MAP_LOG10, 0};
    case LE_DRS_ENV_MODE: return (drs_def){0.0f, 0.0f, 1.0f, MAP_WHOLE, 0};
    case LE_DRS_START: return (drs_def){0.0f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_LENGTH: return (drs_def){1.0f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_VOLUME: return (drs_def){-12.0f, -36.0f, 36.0f, MAP_LINEAR, 0};
    case LE_DRS_PAN: return (drs_def){0.0f, -1.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_FX_ON: return (drs_def){1.0f, 0.0f, 1.0f, MAP_WHOLE, 0};
    case LE_DRS_FX_TYPE: return (drs_def){0.0f, 0.0f, 8.0f, MAP_WHOLE, 0};
    case LE_DRS_STRETCH_FACTOR: return (drs_def){1.0f, 1.0f, 20.0f, MAP_POWER, 2};
    case LE_DRS_STRETCH_GRAIN: return (drs_def){0.1f, 0.005f, 0.3f, MAP_POWER, 2};
    case LE_DRS_LOOP_OFFSET: return (drs_def){0.02f, 0.0f, 1.0f, MAP_POWER, 2};
    case LE_DRS_LOOP_LENGTH: return (drs_def){0.3f, 0.01f, 0.5f, MAP_POWER, 2};
    case LE_DRS_PITCH_AMOUNT: return (drs_def){0.0f, -1.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_PITCH_DECAY: return (drs_def){0.3f, 0.005f, 2.0f, MAP_POWER, 3};
    case LE_DRS_PUNCH_AMOUNT: return (drs_def){0.0f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_PUNCH_TIME: return (drs_def){0.4f, 0.06f, 1.0f, MAP_POWER, 3};
    case LE_DRS_8BIT_RATE: return (drs_def){14080.0f, 1000.0f, 30000.0f, MAP_LOG2, 0};
    case LE_DRS_8BIT_DECAY: return (drs_def){5.0f, 0.01f, 5.0f, MAP_LOG10, 0};
    case LE_DRS_FM_AMOUNT: return (drs_def){0.0f, 0.0f, 1.0f, MAP_POWER, 3};
    case LE_DRS_FM_FREQ: return (drs_def){1000.0f, 10.0f, 4500.0f, MAP_LOG2, 0};
    case LE_DRS_RING_AMOUNT: return (drs_def){0.0f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_RING_FREQ: return (drs_def){1000.0f, 1.0f, 5000.0f, MAP_POWER, 5};
    case LE_DRS_SUB_AMOUNT: return (drs_def){0.0f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_SUB_FREQ: return (drs_def){60.0f, 30.0f, 120.0f, MAP_LOG2, 0};
    case LE_DRS_NOISE_AMOUNT: return (drs_def){0.0f, 0.0f, 1.0f, MAP_LINEAR, 0};
    case LE_DRS_NOISE_FREQ: return (drs_def){10000.0f, 180.0f, 15000.0f, MAP_POWER, 2};
    default: return (drs_def){0.0f, 0.0f, 0.0f, MAP_WHOLE, 0};
  }
}

float le_drum_sampler_default(int32_t param) { return param_def(param).def; }

float le_drum_sampler_clamp(int32_t param, float value) {
  const drs_def p = param_def(param);
  if (value != value) return p.def;
  const float v = value < p.lo ? p.lo : value > p.hi ? p.hi : value;
  return p.map == MAP_WHOLE ? floorf(v + 0.5f) : v;
}

/* ---- the device's own approximations ---- */

/* 2^x */
static float exp2_at(float x) {
  const float a = fmaxf(0.0f, x + 127.0f);
  const int32_t k = (int32_t)a;
  const float f = a - (float)k;
  return ldexpf(1.0f + f * (0.6930501f + f * (0.24128748f + f * (0.0521745f + 0.013487903f * f))),
                k - 127);
}

/* 2^x where a setting is read, whose steps are fused */
static float exp2_fused(float x) {
  const float a = fmaxf(0.0f, x + 127.0f);
  const int32_t k = (int32_t)a;
  const float f = a - (float)k;
  float y = fmaf(0.013487903f, f, 0.0521745f);
  y = fmaf(y, f, 0.24128748f);
  y = fmaf(y, f, 0.6930501f);
  return ldexpf(fmaf(y, f, 1.0f), k - 127);
}

static double exp2_at_d(double x) {
  const double a = fmax(0.0, x + 1023.0);
  const int32_t k = (int32_t)a;
  const double f = a - (double)k;
  return ldexp(1.0 + f * (0.6930501027777074 +
                          f * (0.24128749194409327 +
                               f * (0.05217450222326308 + 0.013487903054899966 * f))),
               k - 1023);
}

static float gain_of_db(float db) { return exp2_at(db * 0.05f * 3.321928f); }

/* log2 x, x > 0 */
static float log2_at(float x) {
  int e;
  const float m = frexpf(x, &e) * 2.0f - 1.0f;
  return m * ((m * -0.038423624f + 0.3883265f) * m + 2.1196218f) / (m + 1.4695246f) +
         (float)(e - 1);
}

/* 1 - e^x, x <= 0: the coefficient of a one-pole that falls by e^x */
static float fall_of(float x) {
  const float y = fmaxf(-127.0f, x * 1.442695f);
  const int32_t k = (int32_t)(y + (y < 0.0f ? -0.5f : 0.5f));
  const float f = y - (float)k;
  const float s = ldexpf(1.0f, k);
  return -(f * (((f * 0.009600587f + 0.055952948f) * f + 0.24024054f) * f + 0.6931186f) * s) -
         (s - 1.0f);
}

/* 2 tan(pi f / rate), held just below Nyquist */
static float warp(float f, float rate) {
  const float x = fminf(3.1337388f, 6.2831855f * f / rate) * 0.5f;
  const float q = x * x;
  const float t = x * (q * -0.09652461f + 0.99999946f) /
                  ((q * 0.009981878f - 0.42986727f) * q + 1.0f);
  return t + t;
}

/* a sine made of two parabolas, for a phase of 0..1 */
static float round_sine(float phase) {
  const float x = 0.5f - phase;
  const float a = fabsf(x);
  return copysignf(a * (0.5f - a) * 16.0f, x);
}

/* sin(x) for x in 0..pi/2 */
static float pan_sine(float x) {
  const float q = x * x;
  return x * (((q * -0.00018284568f + 0.008304825f) * q - 0.1666495f) * q + 0.9999983f);
}

/* 8-bit A-law and back */
static float a_law(float x) {
  const float inv = 0.0114154695f, k = 5.47278881f;
  float m = fabsf(x);
  m = m < inv ? m * 87.6004257f : log2_at(87.6004257f * m) * 0.6931472f + 1.0f;
  m = fminf(1.0f, m / k);
  const float q = (float)(int32_t)(m * 128.0f) * 0.0078125f;
  m = q < 1.0f / k ? k * q : exp2_at((k * q - 1.0f) * 1.442695f);
  return copysignf(fminf(1.0f, m * inv), x);
}

/* `value` as the device holds it: through its 0..1 position, where it
 * keeps a setting as a float, and back. One at the default's position is
 * the default. */
static float as_played(int32_t param, float value) {
  const drs_def p = param_def(param);
  if (p.map == MAP_WHOLE || p.map == MAP_AS_IS) return value;
  float n[2]; /* of the value and the default */
  float v = value;
  for (int32_t i = 0; i < 2; ++i, v = p.def) {
    const float u = (v - p.lo) / (p.hi - p.lo);
    switch (p.map) {
      case MAP_POWER: n[i] = le_powf(u, 1.0f / p.power); break;
      case MAP_LOG10: {
        const float l = le_log10f(p.lo);
        n[i] = (le_log10f(v) - l) / (le_log10f(p.hi) - l);
        break;
      }
      case MAP_LOG2: {
        const float l = le_log2f(p.lo);
        n[i] = (le_log2f(v) - l) / (le_log2f(p.hi) - l);
        break;
      }
      default: n[i] = u; break;
    }
  }
  if (n[0] == n[1]) return p.def;
  switch (p.map) {
    case MAP_POWER: return fmaf(p.hi - p.lo, le_powf(n[0], p.power), p.lo);
    case MAP_LOG10: {
      const float l = le_log10f(p.lo);
      return exp2_fused(fmaf(le_log10f(p.hi) - l, n[0], l) * 3.321928f);
    }
    case MAP_LOG2: {
      const float l = le_log2f(p.lo);
      return exp2_fused(fmaf(le_log2f(p.hi) - l, n[0], l));
    }
    default: return fmaf(p.hi - p.lo, n[0], p.lo);
  }
}

/* ---- the filter ---- */

typedef struct drs_bands {
  float low, band;
} drs_bands;

static drs_bands svf(le_drs_svf* s, float x, float w, float r) {
  const float g = w * 0.5f;
  const float k = g + r;
  const float h = g / (k * g + 1.0f);
  const float u = x - s->s2;
  const float b = (u - s->s1 * k) * h;
  const float l = (s->s1 + u * g) * h;
  const drs_bands out = {s->s2 + l, s->s1 + b};
  s->s1 += 2.0f * b;
  s->s2 += 2.0f * l;
  return out;
}

static float high_pass(le_drs_svf* s, float x, float w, float r) {
  const drs_bands y = svf(s, x, w, r);
  return (x - y.band * r) - y.low;
}

#define PEAK_WIDTH 1.6666666f

static float filter(const le_drs_voice* v, le_drs_svf* s, float x) {
  switch (v->filter_type) {
    case 0: return svf(&s[0], x, v->w, v->r1).low;
    case 1: return svf(&s[1], svf(&s[0], x, v->w, v->r1).low, v->w, v->r2).low;
    case 2: return high_pass(&s[1], high_pass(&s[0], x, v->w, v->r1), v->w, v->r2);
    default: {
      const float band = svf(&s[0], x, v->w, PEAK_WIDTH).band;
      return x - band * PEAK_WIDTH + band * v->peak;
    }
  }
}

/* ---- the envelope ---- */

/* Aims the envelope at `target`, `n` samples away: along a line, or falling
 * to -84 dB of the distance. */
static void env_aim(le_drs_envelope* e, int32_t stage, float target, float n, int falling) {
  e->stage = stage;
  e->target = target;
  e->left = (int32_t)fminf(n, SAMPLES_MAX);
  if (e->left == 0) {
    e->value = target;
  } else if (!falling) {
    e->a = 1.0f;
    e->b = fminf(0.95f, (target - e->value) / fmaxf(1.0f, n));
  } else {
    const float t = gain_of_db(-84.0f);
    const float c = -0.6931472f * log2_at(t / fmaxf(2.0f * t, fabsf(target - e->value))) /
                    fmaxf(10.0f, n);
    e->a = 1.0f - c;
    e->b = target * c;
  }
}

/* Moves past every segment that has run out. Returns 0 once the last has. */
static int env_next(le_drs_voice* v) {
  le_drs_envelope* e = &v->env;
  while (e->left == 0) {
    switch (e->stage) {
      case ENV_ATTACK:
        if (v->gate) {
          e->value = 1.0f;
          e->stage = ENV_SUSTAIN;
          /* a key let go before the note started */
          if (!v->note.held) env_aim(e, ENV_DECAY, 0.0f, v->decay, 1);
        } else {
          env_aim(e, ENV_HOLD, 1.0f, v->hold, 0);
        }
        break;
      case ENV_HOLD: env_aim(e, ENV_DECAY, 0.0f, v->decay, 1); break;
      case ENV_SUSTAIN: return 1;
      default: return 0;
    }
  }
  return 1;
}

static float env_tick(le_drs_envelope* e) {
  const float y = e->value;
  if (e->left == 0) {
    e->value = e->target; /* the sub oscillator still rings, or a held key */
    return y;
  }
  e->value = e->a * e->value + e->b;
  if (e->left < (int32_t)SAMPLES_MAX) --e->left; /* else a hold without an end */
  return y;
}

/* ---- the sample ---- */

/* Frame `i` of the part a note plays; 0 outside it. */
static float frame_at(const le_drs_voice* v, int32_t c, int32_t i) {
  if (i < 0 || i >= v->frames) return 0.0f;
  const le_pad_sample* z = v->sample;
  return z->is16 ? (float)z->i16[c][v->first + i] * 3.0517578125e-05f : z->f32[c][v->first + i];
}

static float read_at(const le_drs_voice* v, int32_t c, double at) {
  const int32_t i = (int32_t)at;
  const float f = (float)(at - (double)i);
  return frame_at(v, c, i) * (1.0f - f) + frame_at(v, c, i + 1) * f;
}

/* Sets the 10 ms fade at the part's end for a step of `inc` frames, until
 * it has begun. */
static void fade_aim(le_drs_voice* v, double inc) {
  if (v->fading) return;
  const double n = inc * (double)v->sample->rate * 0.01;
  v->fade_from = n >= (double)v->frames ? (double)v->frames + 2.0 : (double)v->frames - n;
  v->fade_step = 1.0f / (float)n;
}

static float fade_at(le_drs_voice* v, double at) {
  if (at > v->fade_from) v->fading = 1;
  if (!v->fading) return 1.0f;
  v->fade = fminf(1.0f, v->fade + v->fade_step);
  const float u = v->fade * 0.5f + 0.25f;
  const float a = fabsf(0.5f - u);
  return copysignf(a * (0.5f - a) * 8.0f, 0.5f - u) + 0.5f;
}

/* ---- what follows the settings ---- */

static float at_least(float x, float lo) { return x < lo ? lo : x; }

/* The effect's two settings as the modulation moves them: `a` its amount,
 * `u` the source over 0..1 and `b` over -1..1. */
static void modulate_effect(le_drs_voice* v, int32_t target, float a, float u, float b) {
  static const float kOctaves[9][2] = {
      {4.0f, 8.0f}, {0.0f, 4.0f}, {0.0f, 4.0f},  {0.0f, 4.0f}, {2.0f, 4.0f},
      {0.0f, 14.0f}, {0.0f, 6.0f * 2.321928f}, {0.0f, 2.0f}, {0.0f, 10.0f}};
  static const float kLeast[9][2] = {{1.0f, 0.005f},   {0.0f, 0.01f}, {-1.0f, 0.005f},
                                     {0.0f, 0.06f},    {1000.0f, 0.01f}, {0.0f, 10.0f},
                                     {0.0f, 1.0f},     {0.0f, 30.0f}, {0.0f, 180.0f}};
  const int32_t fx = v->effect;
  if (target == LE_DRS_TARGET_FX2) {
    v->p2 = at_least(v->p2 * exp2_at(kOctaves[fx][1] * a * b), kLeast[fx][1]);
    return;
  }
  float x = v->p1;
  if (fx == FX_STRETCH || fx == FX_8BIT) {
    x = x * exp2_at(kOctaves[fx][0] * a * b);
  } else if (fx == FX_LOOP || fx == FX_PITCH) {
    x = x + a * u;
  } else {
    x = x * ((1.0f - fabsf(a)) + fabsf(a) * (a > 0.0f ? u : 1.0f - u));
  }
  v->p1 = at_least(x, kLeast[fx][0]);
}

/* The per-sample decay of an effect that fades with the voice, to `ln`
 * (which the device takes two ways): `exact` while a gate note is held. */
static void effect_decay(le_drs_voice* v, float decay, float rate, float threshold, float exact) {
  const float z = decay / 60.0f;
  const float n = (z * 240.0f + (1.0f - z) * 0.2f) * rate;
  v->fall = fall_of(log2_at(threshold) * 0.6931472f / n);
  v->held_fall = fminf(v->fall, fall_of(exact / (rate * 16.0f)));
}

static float phase_step(float hz, float most, float rate) { return fminf(most, hz) / rate; }

/* The sub oscillator: a resonator struck by a short step. */
static void follow_sub(le_drs_voice* v, float decay, float rate) {
  const float f = v->p2 * (float)v->ratio;
  const float w = warp(f, rate);
  const float damp = w * (1.0f / (decay / (2.0f / f)));
  const float w2 = w * w;
  const float a0 = w2 + (damp + damp) + 4.0f;
  v->sub[0] = (w + w) / a0;
  v->sub[1] = (2.0f * w2 - 8.0f) / a0;
  v->sub[2] = (w2 - (damp + damp) + 4.0f) / a0;
  v->shape = gain_of_db((1.0f - v->p1) * -71.0f - v->p1);
  v->sub_quiet = (int32_t)(rate / f);
  v->fall = fall_of(LN_1000 / (rate * 0.1f));
  v->held_fall = fminf(v->fall, fall_of(LN_1000 / (rate * 16.0f)));
}

static void take_loop(le_drs_voice* v) {
  v->loop_at = v->loop_at_set;
  v->loop_end = v->loop_end_set;
}

/* Everything the voice takes from the settings, at its start and whenever
 * they change. */
static void follow(const le_drum_sampler* d, le_drs_voice* v) {
  const float* p = d->used;
  const float rate = (float)d->sample_rate;
  v->ratio = exp2_at_d(((double)p[LE_DRS_TRANSPOSE] + (double)p[LE_DRS_DETUNE] +
                        (double)(v->note.key - 60)) /
                       12.0);
  v->inc = (double)v->sample->rate / (double)d->sample_rate * v->ratio;
  float freq = p[LE_DRS_FILTER_FREQ];
  float attack = p[LE_DRS_ATTACK], hold = p[LE_DRS_HOLD], decay = p[LE_DRS_DECAY];
  if (v->effect >= 0) {
    v->p1 = p[LE_DRS_STRETCH_FACTOR + 2 * v->effect];
    v->p2 = p[LE_DRS_STRETCH_FACTOR + 2 * v->effect + 1];
  }
  /* the modulation */
  const int32_t target = (int32_t)p[LE_DRS_MOD_TARGET];
  const float a = p[LE_DRS_MOD_AMOUNT];
  const float m = p[LE_DRS_MOD_SOURCE] == 0.0f ? v->note.velocity : d->slide;
  const float u = (m - 0.007874016f) / 0.992126f;
  const float b = m <= 0.503937f ? (m - 0.007874016f) / 0.496063f - 1.0f
                                 : (m - 0.503937f) / 0.496063f;
  switch (target) {
    case LE_DRS_TARGET_FILTER: freq = at_least(freq * exp2_at(5.0f * a * b), 30.0f); break;
    case LE_DRS_TARGET_ATTACK: attack = at_least(attack + 0.5f * a * u, 0.0001f); break;
    case LE_DRS_TARGET_HOLD: hold = at_least(hold * exp2_at(8.0f * a * b), 0.001f); break;
    case LE_DRS_TARGET_DECAY: decay = at_least(decay * exp2_at(8.0f * a * b), 0.001f); break;
    default:
      if (v->effect >= 0) modulate_effect(v, target, a, u, b);
      break;
  }
  v->attack = rate * attack;
  v->hold = fabsf(hold - 60.0f) < 0.001f ? SAMPLES_MAX : rate * hold;
  v->decay = rate * decay;
  /* the filter: one that would change nothing is left out, unless it is
   * itself modulated */
  const float res = p[LE_DRS_FILTER_RES];
  const float q = 4.0f * res / (3.0f * res + 1.0f);
  v->filter_type = (int32_t)p[LE_DRS_FILTER_TYPE];
  v->filter_on = p[LE_DRS_FILTER_ON] != 0.0f;
  if (v->filter_on && !v->filtered && target != LE_DRS_TARGET_FILTER && res == 0.0f &&
      v->filter_type < 2 && freq >= 21999.0f) {
    v->filter_on = 0;
  }
  v->w = warp(freq, rate);
  v->r1 = 2.0f * (1.0f - q);
  v->r2 = 2.0f * (1.0f - q * 0.5f);
  v->peak = p[LE_DRS_FILTER_PEAK] * PEAK_WIDTH;
  /* the effect */
  const float ratio = (float)v->ratio;
  double pace = v->inc; /* what the end's fade is timed by */
  switch (v->effect) {
    case FX_STRETCH:
      v->grain = v->inc * (double)d->sample_rate * (double)v->p2;
      break;
    case FX_LOOP:
      v->loop_at_set = (double)v->p1 * (double)v->frames;
      v->loop_end_set = v->loop_at_set + (double)v->sample->rate * (double)v->p2;
      if (!v->crossing) take_loop(v);
      break;
    case FX_PITCH:
      v->fall = fall_of(LN_1000 / (rate * v->p2));
      pace = v->inc * (double)exp2_at(v->e * v->p1 * 4.0f);
      break;
    case FX_PUNCH: {
      const float x = v->p1;
      const float k = le_powf((v->p2 - 0.06f) / 0.94f, 1.0f / 3.0f);
      v->punch_dip = (int32_t)((x * 0.005f + (1.0f - x) * 0.015f) * rate);
      v->punch_rise = (int32_t)(rate * v->p2);
      v->punch_power = k * 4.0f + (1.0f - k) * 2.0f;
      v->punch_depth = x * x * x + 1.0f;
      break;
    }
    case FX_8BIT:
      v->step = (float)fmin((double)d->sample_rate - 1.0, v->ratio * (double)v->p1) / rate;
      v->fall = fall_of(log2_at(0.001f) * 0.6931472f / (rate * v->p2));
      break;
    case FX_FM:
      v->step = phase_step(v->p2 * ratio, rate * 0.99f, rate);
      effect_decay(v, p[LE_DRS_DECAY], rate, 1e-4f, LN_10000);
      break;
    case FX_RING:
      v->step = phase_step(v->p2 * ratio, rate - 1.0f, rate);
      v->shape = v->p1 * 0.5f * v->p1 * 0.5f + 1.0f;
      effect_decay(v, p[LE_DRS_DECAY], rate, 0.001f, LN_1000);
      break;
    case FX_SUB: follow_sub(v, p[LE_DRS_DECAY], rate); break;
    case FX_NOISE: {
      const float x = v->p1 / 0.3f;
      const float db = v->p1 <= 0.3f ? x * -30.0f + (1.0f - x) * -70.0f
                                     : (1.0f - (v->p1 - 0.3f) / 0.7f) * -30.0f;
      v->shape = gain_of_db(db) * 4.0f;
      v->step = warp(fminf(20000.0f, v->p2 * ratio), rate);
      effect_decay(v, p[LE_DRS_DECAY], rate, 1e-4f, LN_10000);
      break;
    }
    default: break;
  }
  fade_aim(v, pace);
}

/* ---- the playback effects ---- */

static float decay_tick(le_drs_voice* v) {
  const float e = v->e;
  v->e = (1.0f - (v->gate && v->note.held ? v->held_fall : v->fall)) * e;
  return e;
}

static float phase_tick(le_drs_voice* v) {
  const float o = v->phase;
  v->phase = o + v->step;
  if (v->phase >= 1.0f) v->phase -= 1.0f;
  return o;
}

static void read_both(const le_drs_voice* v, double at, float gain, float* x) {
  x[0] = read_at(v, 0, at) * gain;
  x[1] = v->sample->channels > 1 ? read_at(v, 1, at) * gain : x[0];
}

static void play_stretch(le_drs_voice* v, float rate, float* x) {
  if (v->g_at >= v->g_len) {
    v->g_from = v->pos;
    v->g_size = v->grain;
    v->g_len = floor(v->grain);
    v->g_at = 0.0;
  }
  const double at = fmin(v->g_at + v->g_from, (double)(v->frames - 2));
  const double half = (v->g_size - 1.0) * 0.5;
  double win = (half - fabs(v->g_at - half)) / ((double)rate * 0.001);
  if (win > 1.0 || (v->g_at < half && v->g_from == 0.0)) win = 1.0;
  read_both(v, at, fade_at(v, at), x);
  x[0] *= (float)win;
  x[1] *= (float)win;
  v->g_at += v->inc;
  v->pos += v->inc * (double)(1.0f / v->p1);
}

static void play_loop(le_drs_voice* v, float rate, float* x) {
  const double last = (double)(v->frames - 2);
  const double length = (double)rate * 0.009;
  const double at = v->pos;
  if (at <= last) read_both(v, at, 1.0f, x);
  v->pos += v->inc;
  if (!v->crossing && at > v->loop_end) {
    v->crossing = 1;
    v->cross_from = at;
  }
  if (!v->crossing) return;
  const double gone = at - v->cross_from;
  const float w = (float)(gone / length);
  float y[2] = {0.0f, 0.0f};
  if (v->loop_at + gone <= last) read_both(v, v->loop_at + gone, 1.0f, y);
  for (int32_t c = 0; c < 2; ++c) x[c] = (1.0f - w) * x[c] + y[c] * w;
  if (v->pos - v->cross_from > length) {
    v->pos = v->loop_at + (v->pos - v->cross_from);
    v->crossing = 0;
    take_loop(v);
  }
}

static float punch_tick(le_drs_voice* v, float rate) {
  float y = 1.0f;
  if (v->count < v->punch_dip) {
    y = sqrtf(1.0f - (float)v->count / (float)v->punch_dip);
  } else if (v->count - v->punch_dip < v->punch_rise) {
    y = le_powf((float)(v->count - v->punch_dip) / (float)v->punch_rise, v->punch_power);
  }
  if (v->count < INT32_MAX) ++v->count;
  const float g = fmaxf(0.15f, fminf(1.0f, (1.0f - y) * (1.0f - v->p1) + y)) * v->punch_depth;
  const float level = v->level;
  const float s = 1.0f / (rate * 0.011337869f);
  v->level = (1.0f - s) * level + s * g;
  return level;
}

static void play_8bit(le_drs_voice* v, float rate, float* x) {
  const int32_t i = (int32_t)(v->pos + 0.5);
  const float fade = fade_at(v, v->pos);
  v->pos += v->inc;
  const float e = v->e;
  v->e = e * (1.0f - v->fall);
  const float w = warp(e * 20000.0f + (1.0f - e) * 300.0f, rate);
  const float o = phase_tick(v);
  const float before = v->last_phase;
  v->last_phase = o;
  const int stereo = v->sample->channels > 1;
  for (int32_t c = 0; c <= stereo; ++c) {
    const float in = frame_at(v, c, i) * fade;
    if (o <= before) {
      const float z = o / (o - (before - 1.0f));
      v->held_in[c] = a_law(fmaf(1.0f - z, in, z * v->in[c]));
    }
    v->in[c] = in;
    x[c] = svf(&v->fx[c][0], v->held_in[c], w, 2.173913f).low;
  }
  if (!stereo) x[1] = x[0];
}

static void play_fm(le_drs_voice* v, float* x) {
  const float e = decay_tick(v);
  const double inc = v->inc + (double)(e * e * v->p1 * 10.0f * round_sine(phase_tick(v)));
  fade_aim(v, inc);
  const double at = fmax(0.0, fmin(v->pos, (double)(v->frames - 2)));
  read_both(v, at, fade_at(v, at), x);
  v->pos += inc;
}

/* -1..1 */
static float noise_tick(uint32_t* s) {
  const uint32_t t = s[0] ^ (s[0] << 10);
  const uint32_t n = (s[1] >> 10) ^ (t >> 13) ^ s[1] ^ t;
  s[0] = s[1];
  s[1] = n;
  return (float)(n >> 9) * 2.3841858e-07f - 1.0f;
}

/* One sample of a level on its way to where the settings put it. */
static float level_tick(le_drs_voice* v, float rate) {
  const float y = v->level;
  if (y != v->shape) {
    const float c = fall_of(LN_1000 / (rate * 0.44f));
    v->level = (1.0f - c) * y + c * v->shape;
  }
  return y;
}

static void add_noise(le_drum_sampler* d, le_drs_voice* v, float rate, float* x) {
  const float e = decay_tick(v);
  const float level = level_tick(v, rate);
  const float n = noise_tick(d->noise);
  const float w = warp(62454.863f / 6.2831855f, rate);
  const int stereo = v->sample->channels > 1;
  for (int32_t c = 0; c <= stereo; ++c) {
    const float band =
        svf(&v->fx[c][1], svf(&v->fx[c][0], n, w, 1.7857143f).low, v->step, 0.7692308f).band;
    const float m = fabsf(x[c]);
    const float k = 1.0f / (rate * (m > v->follow[c] ? 0.0022675737f : 0.022675738f));
    v->follow[c] = (1.0f - k) * v->follow[c] + k * m;
    x[c] = x[c] + band * v->follow[c] * e * level;
  }
  if (!stereo) x[1] = x[0];
}

static float sub_tick(le_drs_voice* v, float rate) {
  const float e = decay_tick(v);
  const float y = fmaf(v->sub[0], e, v->z1);
  v->z1 = fmaf(-v->sub[1], y, v->z2);
  v->z2 = fmaf(-v->sub[0], e, y * -v->sub[2]);
  if (fabsf(y) > 1e-6f) v->quiet = 0;
  else if (v->quiet <= v->sub_quiet) ++v->quiet;
  return y * level_tick(v, rate);
}

/* The sample as the effect plays it. */
static void play(le_drum_sampler* d, le_drs_voice* v, float rate, float* x) {
  switch (v->effect) {
    case FX_STRETCH:
      if (v->p1 != 1.0f) {
        play_stretch(v, rate, x);
        return;
      }
      break;
    case FX_LOOP: play_loop(v, rate, x); return;
    case FX_8BIT: play_8bit(v, rate, x); return;
    case FX_FM: play_fm(v, x); return;
    default: break;
  }
  double inc = v->inc;
  if (v->effect == FX_PITCH) {
    v->e -= v->fall * v->e;
    inc = v->inc * (double)exp2_at(v->e * v->p1 * 4.0f);
    fade_aim(v, inc);
  }
  float gain = 1.0f;
  if (v->effect == FX_PUNCH) gain = punch_tick(v, rate);
  if (v->effect == FX_RING) {
    const float e = decay_tick(v);
    gain = (1.0f - e * e * (v->p1 * v->p1) * fabsf(round_sine(phase_tick(v)))) * v->shape;
  }
  read_both(v, v->pos, fade_at(v, v->pos) * gain, x);
  v->pos += inc;
  if (v->effect == FX_NOISE) add_noise(d, v, rate, x);
}

/* ---- notes ---- */

static void start(le_drum_sampler* d, const le_pad_sample* z) {
  le_drs_voice* v = &d->v;
  const float* p = d->used;
  memset(v, 0, sizeof(*v));
  v->note = d->next;
  d->next.on = 0;
  v->sample = z;
  const double last = (double)(z->frames - 1);
  const double from = fmax(0.0, fmin((double)p[LE_DRS_START] * last, last - 1.0));
  const double length = fmin((double)p[LE_DRS_LENGTH] * last, last - from);
  v->first = (int32_t)from;
  v->frames = length < 1.0 ? 2 : (int32_t)(length + 1.0);
  v->effect = p[LE_DRS_FX_ON] != 0.0f ? (int32_t)p[LE_DRS_FX_TYPE] : -1;
  v->gate = p[LE_DRS_ENV_MODE] != 0.0f;
  v->gain = p[LE_DRS_GAIN];
  v->velocity_gain =
      p[LE_DRS_VOLUME_VEL] <= 0.0f
          ? 1.0f
          : gain_of_db((v->note.velocity * 127.0f - 70.0f) * p[LE_DRS_VOLUME_VEL] * 0.4f);
  v->e = 1.0f;
  follow(d, v);
  v->level = v->effect == FX_PUNCH ? v->punch_depth : v->shape;
  v->quiet = v->sub_quiet + 1; /* silent until it has sounded */
  env_aim(&v->env, ENV_ATTACK, 1.0f, v->attack, 0);
}

/* Fades the voice out in 1 ms. */
static void cut(le_drum_sampler* d) {
  if (!d->v.note.on || d->v.env.stage == ENV_CUT) return;
  env_aim(&d->v.env, ENV_CUT, 0.0f, (float)d->sample_rate * 0.001f, 0);
}

void le_drum_sampler_take_samples(le_drum_sampler* d) {
  const int old_used = d->v.note.on && le_pad_samples_in_old(&d->samples, d->v.sample);
  if (le_pad_samples_take(&d->samples, old_used)) cut(d);
}

/* Without a sample a hit starts nothing. */
static int has_sample(const le_drum_sampler* d) { return le_pad_samples_of(&d->samples, 0) != NULL; }

int32_t le_drum_sampler_note_on(le_drum_sampler* d, uint32_t origin, int32_t note,
                                float velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  le_drum_sampler_take_samples(d);
  if (!chord) le_drum_sampler_note_off(d, origin);
  if (!has_sample(d)) return 0;
  d->next = (le_drs_note){.origin = origin,
                          .serial = d->start_clock != NULL ? ++*d->start_clock : ++d->serial,
                          .key = note,
                          .velocity = velocity / 127.0f,
                          .on = 1,
                          .held = 1};
  cut(d);
  return 0;
}

static void let_go(le_drum_sampler* d, uint32_t mask, uint32_t value) {
  if (d->next.on && (d->next.origin & mask) == value) d->next.held = 0;
  le_drs_voice* v = &d->v;
  if (!v->note.on || !v->note.held || (v->note.origin & mask) != value) return;
  v->note.held = 0;
  if (v->gate && (v->env.stage == ENV_ATTACK || v->env.stage == ENV_SUSTAIN)) {
    env_aim(&v->env, ENV_DECAY, 0.0f, v->decay, 1);
  }
}

void le_drum_sampler_note_off(le_drum_sampler* d, uint32_t origin) {
  if (d != NULL) let_go(d, UINT32_MAX, origin);
}

/* The pedal holds nothing: a gate note ends with its key. */
int32_t le_drum_sampler_sustain(le_drum_sampler* d, uint32_t origin, int on) {
  (void)origin;
  (void)on;
  return d == NULL ? -1 : 0;
}

/* Of the expression it takes the slide. */
void le_drum_sampler_expression(le_drum_sampler* d, int32_t kind, float value) {
  if (d == NULL || kind != LE_SYNTH_SLIDE || value != value) return;
  d->slide = value < 0.0f ? 0.0f : value > 1.0f ? 1.0f : value;
}

void le_drum_sampler_release_matching(le_drum_sampler* d, uint32_t mask, uint32_t value) {
  if (d != NULL) let_go(d, mask, value);
}

int32_t le_drum_sampler_held(const le_drum_sampler* d, uint32_t origin) {
  if (d == NULL) return 0;
  return (d->v.note.on && d->v.note.held && d->v.note.origin == origin) ||
         (d->next.on && d->next.held && d->next.origin == origin);
}

void le_drum_sampler_cut(le_drum_sampler* d) {
  if (d == NULL) return;
  d->next.on = 0;
  d->slide = 0.0f;
  cut(d);
}

void le_drum_sampler_share_clock(le_drum_sampler* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

static int sounds_on(const le_drum_sampler* d) {
  return d->v.note.on && d->v.env.stage != ENV_CUT;
}

uint64_t le_drum_sampler_oldest(const le_drum_sampler* d, int released) {
  if (d == NULL) return UINT64_MAX;
  const le_drs_note* n = sounds_on(d) ? &d->v.note : d->next.on ? &d->next : NULL;
  return n == NULL || (released && n->held) ? UINT64_MAX : n->serial;
}

int32_t le_drum_sampler_active(const le_drum_sampler* d) {
  return d != NULL && (sounds_on(d) || d->next.on);
}

int32_t le_drum_sampler_fading(const le_drum_sampler* d) {
  return d != NULL && d->v.note.on && d->v.env.stage == ENV_CUT;
}

int32_t le_drum_sampler_voices_added(const le_drum_sampler* d, int32_t more, int32_t note, float velocity) {
  (void)note;
  (void)velocity;
  return has_sample(d) ? le_voices_added(le_drum_sampler_active(d) + more, 1, 1) : 0;
}

int32_t le_drum_sampler_voices_kept(const le_drum_sampler* d) {
  return le_drum_sampler_active(d);
}

int32_t le_drum_sampler_fade_oldest(le_drum_sampler* d, int released) {
  if (le_drum_sampler_oldest(d, released) == UINT64_MAX) return 0;
  le_drum_sampler_cut(d);
  d->stolen++;
  return 1;
}

/* One voice is within any limit. */
void le_drum_sampler_set_voice_limit(le_drum_sampler* d, int32_t limit) {
  (void)d;
  (void)limit;
}

void le_drum_sampler_set_tempo(le_drum_sampler* d, float bpm) {
  (void)d;
  (void)bpm;
}

int32_t le_drum_sampler_init(le_drum_sampler* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  memset(d, 0, offsetof(le_drum_sampler, samples));
  d->sample_rate = sample_rate;
  d->noise[0] = 0x2545f491u;
  d->noise[1] = 0x9e3779b9u;
  float values[LE_DRUM_SAMPLER_PARAMS];
  for (int32_t p = 0; p < LE_DRUM_SAMPLER_PARAMS; ++p) values[p] = param_def(p).def;
  le_drum_sampler_set_values(d, values);
  return 0;
}

void le_drum_sampler_set_values(le_drum_sampler* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t p = 0; p < LE_DRUM_SAMPLER_PARAMS; ++p) {
    const float v = le_drum_sampler_clamp(p, values[p]);
    if (v == d->values[p]) continue;
    d->values[p] = v;
    d->used[p] = as_played(p, v);
  }
  d->volume = gain_of_db(d->used[LE_DRS_VOLUME]);
  const float middle = pan_sine(0.7853982f);
  d->pan[0] = pan_sine((1.0f - d->used[LE_DRS_PAN]) * 0.7853982f) / middle;
  d->pan[1] = pan_sine((1.0f + d->used[LE_DRS_PAN]) * 0.7853982f) / middle;
  if (d->v.note.on) follow(d, &d->v);
}

/* ---- rendering ---- */

/* Whether the voice is over: its envelope or its part of the sample, and
 * the sub oscillator, which a cut voice does not wait for. */
static int voice_over(le_drs_voice* v) {
  const int faded = !env_next(v);
  v->ended = v->effect != FX_LOOP && v->pos >= (double)(v->frames - 1);
  if (!faded && !v->ended) return 0;
  return v->effect != FX_SUB || v->env.stage == ENV_CUT || v->quiet > v->sub_quiet;
}

void le_drum_sampler_render(le_drum_sampler* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  le_drum_sampler_take_samples(d);
  const float rate = (float)d->sample_rate;
  le_drs_voice* v = &d->v;
  for (int32_t i = 0; i < frames; ++i) {
    left[i] = right[i] = 0.0f;
    if (v->note.on && voice_over(v)) v->note.on = 0;
    if (!v->note.on) {
      if (!d->next.on) continue;
      const le_pad_sample* z = le_pad_samples_of(&d->samples, 0);
      if (z == NULL) {
        d->next.on = 0;
        continue;
      }
      start(d, z);
      (void)voice_over(v);
    }
    const float level = env_tick(&v->env);
    float x[2] = {0.0f, 0.0f};
    if (!v->ended) play(d, v, rate, x);
    const float sub = v->effect == FX_SUB ? sub_tick(v, rate) : 0.0f;
    const int stereo = v->sample->channels > 1;
    for (int32_t c = 0; c <= stereo; ++c) {
      x[c] = x[c] * v->gain;
      if (v->filter_on) x[c] = filter(v, v->flt[c], x[c]);
      x[c] = (level * x[c] + sub) * v->velocity_gain * d->volume;
    }
    v->filtered |= v->filter_on;
    left[i] = x[0] * d->pan[0];
    right[i] = x[stereo] * d->pan[1];
  }
}
