/*
 * sampler_voice.c — the sample player (sampler_voice.h, SEG-109).
 *
 * Simpler's Classic mode, unwarped, in a fixed arithmetic, precision and
 * operation order; One-Shot's fades; Sampler's zones each played the same
 * way. Slicing and warped samples play as Classic. Where Simpler's
 * behavior is not settled yet the choice made is marked TODO.
 */
/* Multiply-adds are fused only where this file says fmaf: no other may be
 * fused. GCC ignores this pragma, so CMakeLists.txt and test/engine_build.sh
 * also pass -ffp-contract=off. */
#pragma STDC FP_CONTRACT OFF
#include "sampler_voice.h"

#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include "le_math.h"
#include "operator_voice.h" /* the oscillator's waves and the shaper's curves */
#include "rt_alloc.h"
#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

_Static_assert(LE_SMP_PITCH_ENV == 13 && LE_SMP_FILTER_ON == 28 && LE_SMP_FILTER_ENV == 38 &&
                   LE_SMP_VOLUME == 57 && LE_SMP_AMP_ENV == 65 && LE_SMP_LFO_ON == 82 &&
                   LE_SMP_VOICES == 168 && LE_SMP_OSC_ON == 180 && LE_SAMPLER_PARAMS == 230 &&
                   LE_SAMPLER_ZONE_SETTINGS == 30,
               "the sample player's parameters keep the presets' order");

enum { VOICE_FREE = 0, VOICE_HELD, VOICE_RELEASED, VOICE_SUSTAINED, VOICE_FADING };
enum { SIDE_BOTH = 0, SIDE_LEFT, SIDE_RIGHT };
enum { ONE_SILENT = 0, ONE_FADE_IN, ONE_HOLD, ONE_FADE_OUT, ONE_STEAL };

#define FRAC_ONE 4294967296.0

/* ---- parameters ---- */

typedef struct smp_def {
  float def, lo, hi;
  int whole;
} smp_def;

/* An envelope's field: `kind` 0 the pitch envelope, 1 the filter's, 2 the
 * amp's. */
static smp_def env_def(int32_t f, int kind) {
  const float lo = kind == 0 ? -1.0f : kind == 1 ? 0.0f : 0.0003162277571f;
  const float floor_level = kind == 0 ? 0.0f : lo;
  switch (f) {
    case LE_SMP_ENV_ATTACK_TIME: return (smp_def){0.1f, 0.1000000015f, 20000.0f, 0};
    case LE_SMP_ENV_ATTACK_LEVEL: return (smp_def){floor_level, lo, 1.0f, 0};
    case LE_SMP_ENV_ATTACK_SLOPE: return (smp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_SMP_ENV_DECAY_TIME: return (smp_def){600.0f, 1.0f, 60000.0f, 0};
    case LE_SMP_ENV_DECAY_LEVEL: return (smp_def){kind == 0 ? 0.0f : 1.0f, lo, 1.0f, 0};
    case LE_SMP_ENV_DECAY_SLOPE: return (smp_def){1.0f, -1.0f, 1.0f, 0};
    case LE_SMP_ENV_SUSTAIN_LEVEL: return (smp_def){kind == 2 ? 1.0f : 0.0f, lo, 1.0f, 0};
    case LE_SMP_ENV_RELEASE_TIME: return (smp_def){50.0f, 1.0f, 60000.0f, 0};
    case LE_SMP_ENV_RELEASE_LEVEL: return (smp_def){floor_level, lo, 1.0f, 0};
    case LE_SMP_ENV_RELEASE_SLOPE: return (smp_def){1.0f, -1.0f, 1.0f, 0};
    case LE_SMP_ENV_LOOP_MODE: return (smp_def){0.0f, 0.0f, 4.0f, 1};
    case LE_SMP_ENV_LOOP_TIME: return (smp_def){100.0f, 0.200000003f, 20000.0f, 0};
    case LE_SMP_ENV_REPEAT_TIME: return (smp_def){3.0f, 0.0f, 14.0f, 1};
    default: return (smp_def){0.0f, -100.0f, 100.0f, 0}; /* time vel */
  }
}

/* A connection's amount and target. */
static smp_def mod_def(int32_t f) {
  return f == LE_SMP_MOD_AMOUNT_A || f == LE_SMP_MOD_AMOUNT_B
             ? (smp_def){0.0f, -100.0f, 100.0f, 0}
             : (smp_def){0.0f, 0.0f, (float)(LE_SMP_MOD_TARGETS - 1), 1};
}

static smp_def param_def(int32_t p) {
  if (p >= LE_SMP_OSC_ENV && p < LE_SMP_SHAPER_ON) return env_def(p - LE_SMP_OSC_ENV, 2);
  if (p >= LE_SMP_AUX_ENV && p < LE_SMP_MOD_AUX_ENV) return env_def(p - LE_SMP_AUX_ENV, 1);
  if (p >= LE_SMP_MOD_AUX_ENV && p < LE_SMP_LOOP_MODULATED) return mod_def(p - LE_SMP_MOD_AUX_ENV);
  if (p >= LE_SMP_AUX_LFO && p < LE_SMP_MOD_KEY) {
    const int32_t f = (p - LE_SMP_AUX_LFO) % LE_SMP_AUX_LFO_FIELDS;
    if (f == LE_SMP_AUX_LFO_ON) return (smp_def){0.0f, 0.0f, 1.0f, 1};
    if (f < LE_SMP_AUX_LFO_MOD) return param_def(LE_SMP_LFO_TYPE + (f - LE_SMP_AUX_LFO_TYPE));
    return mod_def(f - LE_SMP_AUX_LFO_MOD);
  }
  if (p >= LE_SMP_MOD_KEY && p < LE_SMP_VOICES) return mod_def((p - LE_SMP_MOD_KEY) % LE_SMP_MOD_FIELDS);
  if (p >= LE_SMP_PITCH_ENV && p < LE_SMP_PITCH_ENV_AMOUNT) return env_def(p - LE_SMP_PITCH_ENV, 0);
  if (p >= LE_SMP_FILTER_ENV && p < LE_SMP_FILTER_ENV_AMOUNT) return env_def(p - LE_SMP_FILTER_ENV, 1);
  if (p >= LE_SMP_AMP_ENV && p < LE_SMP_ONE_SHOT_FADE_IN) return env_def(p - LE_SMP_AMP_ENV, 2);
  switch (p) {
    case LE_SMP_START: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_LENGTH: return (smp_def){1.0f, 0.0f, 1.0f, 0};
    case LE_SMP_LOOP_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_LOOP_LENGTH: return (smp_def){1.0f, 0.0f, 1.0f, 0};
    case LE_SMP_LOOP_FADE: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_LOOP_MODULATED: return (smp_def){1.0f, 0.0f, 1.0f, 1};
    case LE_SMP_SAMPLE_SELECTOR: return (smp_def){0.0f, 0.0f, 127.0f, 0};
    case LE_SMP_LAYER_CROSSFADE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_REVERSE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_SNAP: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_INTERPOLATION: return (smp_def){1.0f, 0.0f, 3.0f, 1};
    case LE_SMP_CONST_POWER_FADE: return (smp_def){1.0f, 0.0f, 1.0f, 1};
    case LE_SMP_TRANSPOSE: return (smp_def){0.0f, -48.0f, 48.0f, 0};
    case LE_SMP_FINE: return (smp_def){0.0f, -50.0f, 50.0f, 0};
    case LE_SMP_PITCH_LFO: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_PITCH_ENV_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_PITCH_ENV_AMOUNT: return (smp_def){0.0f, -48.0f, 48.0f, 0};
    case LE_SMP_FILTER_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_FILTER_TYPE: return (smp_def){0.0f, 0.0f, 4.0f, 1};
    case LE_SMP_FILTER_CIRCUIT_LPHP: return (smp_def){0.0f, 0.0f, 4.0f, 1};
    case LE_SMP_FILTER_CIRCUIT_BPNOMO: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_FILTER_SLOPE: return (smp_def){1.0f, 0.0f, 1.0f, 1};
    case LE_SMP_FILTER_FREQ: return (smp_def){22000.0f, 30.0f, 22000.0f, 0};
    case LE_SMP_FILTER_RES: return (smp_def){0.0f, 0.0f, 1.25f, 0};
    case LE_SMP_FILTER_MORPH: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_FILTER_DRIVE: return (smp_def){0.0f, 0.0f, 24.0f, 0};
    case LE_SMP_FILTER_ENV_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_FILTER_ENV_AMOUNT: return (smp_def){0.0f, -72.0f, 72.0f, 0};
    case LE_SMP_FILTER_KEY: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_FILTER_VEL: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_FILTER_LFO: return (smp_def){0.0f, 0.0f, 24.0f, 0};
    case LE_SMP_FILTER_LEGACY_TYPE: return (smp_def){0.0f, 0.0f, 6.0f, 1};
    case LE_SMP_VOLUME: return (smp_def){0.0f, -36.0f, 36.0f, 0};
    case LE_SMP_VOLUME_VEL: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_VOLUME_KEY: return (smp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_SMP_VOLUME_LFO: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_PAN: return (smp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_SMP_PAN_KEY: return (smp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_SMP_PAN_RANDOM: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_PAN_LFO: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_ONE_SHOT_FADE_IN: return (smp_def){0.0f, 0.0f, 2000.0f, 0};
    case LE_SMP_ONE_SHOT_SUSTAIN_MODE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_ONE_SHOT_FADE_OUT: return (smp_def){0.1f, 0.0f, 2000.0f, 0};
    case LE_SMP_LFO_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_LFO_TYPE: return (smp_def){0.0f, 0.0f, 5.0f, 1};
    case LE_SMP_LFO_RATE: return (smp_def){1.0f, 0.009999999776f, 30.0f, 0};
    case LE_SMP_LFO_RATE_TYPE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_LFO_BEAT_RATE: return (smp_def){4.0f, 0.0f, 21.0f, 1};
    case LE_SMP_LFO_STEREO_MODE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_LFO_SPIN: return (smp_def){0.0f, 0.0f, 0.5f, 0};
    case LE_SMP_LFO_PHASE: return (smp_def){0.0f, 0.0f, 360.0f, 0};
    case LE_SMP_LFO_OFFSET: return (smp_def){0.0f, 0.0f, 360.0f, 0};
    case LE_SMP_LFO_RATE_KEY: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_LFO_SMOOTH: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_LFO_ATTACK: return (smp_def){0.1f, 0.1000000015f, 20000.0f, 0};
    case LE_SMP_LFO_RETRIGGER: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_LFO_WIDTH: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_VOICES: return (smp_def){5.0f, 0.0f, 13.0f, 1};
    case LE_SMP_RETRIGGER: return (smp_def){1.0f, 0.0f, 1.0f, 1};
    case LE_SMP_RESOLUTION: return (smp_def){2.0f, 0.0f, 7.0f, 1};
    case LE_SMP_SPREAD: return (smp_def){0.0f, 0.0f, 100.0f, 0};
    case LE_SMP_ZONE_SHIFT: return (smp_def){0.0f, -48.0f, 48.0f, 0};
    case LE_SMP_GLIDE_MODE: return (smp_def){0.0f, 0.0f, 2.0f, 1};
    case LE_SMP_GLIDE_TIME: return (smp_def){50.0f, 0.1000000015f, 10000.0f, 0};
    case LE_SMP_BEND_RANGE: return (smp_def){5.0f, 0.0f, 48.0f, 1};
    case LE_SMP_ENV_TIME: return (smp_def){0.0f, -100.0f, 100.0f, 0};
    case LE_SMP_ENV_TIME_KEY: return (smp_def){0.0f, -100.0f, 100.0f, 0};
    case LE_SMP_ENV_TIME_ATTACK: return (smp_def){1.0f, 0.0f, 1.0f, 1};
    case LE_SMP_PLAYBACK_MODE: return (smp_def){0.0f, 0.0f, 2.0f, 1};
    case LE_SMP_OSC_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_OSC_MODE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_OSC_TYPE: return (smp_def){0.0f, 0.0f, 20.0f, 1};
    case LE_SMP_OSC_VOLUME: return (smp_def){1.0f, 0.0003162277571f, 1.0f, 0};
    case LE_SMP_OSC_VOLUME_VEL: return (smp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_SMP_OSC_FIXED: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_OSC_COARSE: return (smp_def){1.0f, -2.0f, 48.0f, 1};
    case LE_SMP_OSC_FINE: return (smp_def){0.0f, 0.0f, 1000.0f, 0};
    case LE_SMP_OSC_FREQ: return (smp_def){100.0f, 10.0f, 1000.0f, 0};
    case LE_SMP_OSC_FREQ_MUL: return (smp_def){3.0f, 0.0f, 4.0f, 1};
    case LE_SMP_SHAPER_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_SHAPER_TYPE: return (smp_def){0.0f, 0.0f, 3.0f, 1};
    case LE_SMP_SHAPER_AMOUNT: return (smp_def){0.0f, 0.0f, 100.0f, 0};
    case LE_SMP_SHAPER_STRUCTURE: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_SMP_AUX_ENV_ON: return (smp_def){0.0f, 0.0f, 1.0f, 1};
    default: return (smp_def){0.0f, 0.0f, 0.0f, 0};
  }
}

float le_sampler_default(int32_t param) {
  return param >= 0 && param < LE_SAMPLER_PARAMS ? param_def(param).def : 0.0f;
}

float le_sampler_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_SAMPLER_PARAMS) return 0.0f;
  const smp_def p = param_def(param);
  if (value != value) return p.def;
  float v = value < p.lo ? p.lo : value > p.hi ? p.hi : value;
  if (p.whole) v = floorf(v + 0.5f);
  return v;
}

static float vf(const le_sampler* d, int32_t p) { return d->values[p]; }
static int32_t vi(const le_sampler* d, int32_t p) { return (int32_t)d->values[p]; }

static float clampf(float x, float lo, float hi) { return x < lo ? lo : x > hi ? hi : x; }

/* The LCG Simpler's random pan draws from, mapped to [-1, 1). */
static float lcg_bipolar(uint32_t* s) {
  *s = *s * 1664525u + 1013904223u;
  union { uint32_t u; float f; } m;
  m.u = (*s & 0x7fffffu) | 0x3f800000u;
  return m.f * 2.0f + -3.0f;
}

/* ---- tables ---- */

/* 10^x for x in -7..3.5, 32768 points over the span and guard points. */
#define EXP10_N (32768 + 3)
static float g_exp10[EXP10_N];

/* The best interpolation's kernel, for x in -4..4, 512 points to the unit
 * and guard points: a sinc that passes 0.9 of the band, and the Blackman
 * window over -3..3. */
#define SINC_UNIT 512
#define SINC_N (8 * SINC_UNIT + 3)
#define SINC_REACH 3
#define SINC_TAPS_MAX 33
static float g_sinc[SINC_N], g_sinc_window[SINC_N];

static void sinc_build(void) {
  for (int32_t i = 0; i < SINC_N; ++i) {
    const double x = (double)(i - 4 * SINC_UNIT) / SINC_UNIT;
    const double a = M_PI * x;
    g_sinc[i] = x == 0.0 ? 0.9f : (float)(sin(0.9 * a) / a);
    const double u = (x + SINC_REACH) / (2.0 * SINC_REACH);
    g_sinc_window[i] = u < 0.0 || u > 1.0 ? 0.0f
        : (float)(0.42 - 0.5 * cos(2.0 * M_PI * u) + 0.08 * cos(4.0 * M_PI * u));
  }
}
static pthread_once_t g_once = PTHREAD_ONCE_INIT;

static void tables_build(void) {
  /* the Osc's waves and the Shaper's curves are Operator's */
  le_operator_tables_ensure();
  le_env_tables();
  le_circuit_tables();
  sinc_build();
  for (int32_t i = 0; i < EXP10_N; ++i) {
    g_exp10[i] = le_exp10f(fmaf((float)i * 3.0517578125e-05f, 10.5f, -7.0f));
  }
}
static void tables_ensure(void) { (void)pthread_once(&g_once, tables_build); }

/* 10^x through the table, read linearly. */
static float exp10_linear(float x) {
  x = clampf(x, -7.0f, 3.5f);
  const float u = (x - -7.0f) * (32768.0f / 10.5f);
  int32_t i = (int32_t)u;
  if (i > 32767) i = 32767;
  const float* t = g_exp10 + i;
  return fmaf(u - (float)i, t[1] - t[0], t[0]);
}

/* The modulation step in samples (ModulationResolution's choices). */
static int32_t mod_step(const le_sampler* d) {
  static const int32_t kSteps[8] = {4, 8, 16, 32, 64, 128, 1, 16};
  return kSteps[vi(d, LE_SMP_RESOLUTION) & 7];
}

/* The voice counts NumVoices chooses: the first 14 of Operator's list. */
static const int32_t kVoiceCounts[14] = {1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24};

static float rate_ms(const le_sampler* d) { return (float)d->sample_rate / 1000.0f; }

/* ---- the samples' handover ---- */

static void free_set(le_smp_set* s) {
  if (s == NULL) return;
  for (int32_t i = 0; i < s->count; ++i) {
    le_rt_free(s->zones[i].samples);
    free(s->zones[i].mem);
  }
  free(s);
}

void le_sampler_collect(le_sampler* d) {
  free_set(atomic_exchange_explicit(&d->retired, NULL, memory_order_acq_rel));
}

int32_t le_sampler_begin_samples(le_sampler* d) {
  if (d == NULL) return -1;
  tables_ensure();
  le_sampler_collect(d);
  free_set(d->building);
  d->building = (le_smp_set*)calloc(1, sizeof(le_smp_set));
  return d->building != NULL ? 0 : -2;
}

/* Whether a sample of `frames` frames can be warped by `w`. */
static int warp_valid(const le_sampler_warp* w, int32_t frames) {
  if (w->mode < 0 || w->mode >= LE_SAMPLER_WARP_MODES || w->repeat < 0 ||
      w->repeat >= LE_SAMPLER_WARP_REPEATS || !(w->grid >= 0.0 && w->grid <= 64.0) ||
      !(w->envelope >= 0.0f && w->envelope <= 1.0f) || w->point_count < 2 ||
      w->point_count > LE_SAMPLER_WARP_POINTS_MAX || w->frames == NULL || w->beats == NULL ||
      w->onset_count < 0 || w->onset_count > LE_SAMPLER_MARKERS_MAX ||
      (w->onset_count > 0 && w->onsets == NULL)) {
    return 0;
  }
  for (int32_t i = 0; i < w->point_count; ++i) {
    if (!isfinite(w->frames[i]) || !isfinite(w->beats[i])) return 0;
    if (i > 0 && !(w->frames[i] > w->frames[i - 1] && w->beats[i] > w->beats[i - 1])) return 0;
  }
  for (int32_t i = 0; i < w->onset_count; ++i) {
    if (w->onsets[i] < 0 || w->onsets[i] > frames) return 0;
    if (i > 0 && w->onsets[i] <= w->onsets[i - 1]) return 0;
  }
  return 1;
}

/* The zone's warp, its arrays copied to `at`. */
static void warp_take(le_smp_zone* z, const le_sampler_warp* w, double* at) {
  le_smp_warp* t = &z->warp;
  t->mode = w == NULL ? -1 : w->mode;
  if (w == NULL) return;
  const size_t points = (size_t)w->point_count;
  memcpy(at, w->frames, points * sizeof(double));
  memcpy(at + points, w->beats, points * sizeof(double));
  int32_t* onsets = (int32_t*)(at + 2 * points);
  if (w->onset_count > 0) memcpy(onsets, w->onsets, (size_t)w->onset_count * sizeof(int32_t));
  t->repeat = w->repeat;
  t->grid = w->grid;
  t->envelope = w->envelope;
  t->frame = at;
  t->beat = at + points;
  t->n = w->point_count;
  t->onsets = onsets;
  t->onset_n = w->onset_count;
  t->marks = z->marks;
  t->mark_n = z->mark_n;
  t->frames = z->frames;
  t->rate = z->rate;
}

/* Whether the set being built takes a zone with this sample. */
static int zone_valid(const le_sampler* d, const float* zone, int32_t frames,
                      const int32_t* markers, int32_t marker_count, const le_sampler_warp* warp) {
  if (d->building->count >= LE_SAMPLER_ZONES_MAX || marker_count < 0 ||
      marker_count > LE_SAMPLER_MARKERS_MAX || (marker_count > 0 && markers == NULL)) {
    return 0;
  }
  for (int32_t i = 0; i < LE_SAMPLER_ZONE_SETTINGS; ++i) {
    if (!isfinite(zone[i])) return 0;
  }
  for (int32_t i = 0; i < marker_count; ++i) {
    if (markers[i] < 0 || markers[i] > frames || (i > 0 && markers[i] < markers[i - 1])) return 0;
  }
  return warp == NULL || warp_valid(warp, frames);
}

/* Adds `sample`, a zone that has its sample but no more, with its settings,
 * markers and warp. 0, or -2 out of memory: it is not added. */
static int32_t zone_add(le_sampler* d, le_smp_zone sample, const float* zone,
                        const int32_t* markers, int32_t marker_count,
                        const le_sampler_warp* warp) {
  /* the markers, then the warp's arrays at an 8-byte boundary */
  const size_t warp_at = ((size_t)marker_count * sizeof(int32_t) + 7) & ~(size_t)7;
  const size_t warp_size = warp == NULL ? 0
      : (size_t)warp->point_count * 2 * sizeof(double) + (size_t)warp->onset_count * sizeof(int32_t);
  void* mem = calloc(warp_at + warp_size + 1, 1);
  if (mem == NULL) return -2;
  le_smp_zone* z = &d->building->zones[d->building->count++];
  *z = sample;
  memcpy(z->z, zone, sizeof(z->z));
  z->mem = mem;
  if (marker_count > 0) memcpy(mem, markers, (size_t)marker_count * sizeof(int32_t));
  z->marks = (const int32_t*)mem;
  z->mark_n = marker_count;
  warp_take(z, warp, (double*)((char*)mem + warp_at));
  return 0;
}

int32_t le_sampler_add_sample(le_sampler* d, const float* zone, const int16_t* int16,
                              const float* float32, int32_t frames, int32_t channels,
                              double sample_rate, const int32_t* markers, int32_t marker_count,
                              const le_sampler_warp* warp) {
  if (d == NULL || d->building == NULL || zone == NULL || (int16 == NULL) == (float32 == NULL) ||
      frames < 1 || frames > LE_SAMPLER_FRAMES_MAX || channels < 1 || channels > 2 ||
      !(sample_rate > 0.0 && sample_rate < 1e7) ||
      !zone_valid(d, zone, frames, markers, marker_count, warp)) {
    return -1;
  }
  const size_t span = (size_t)frames + 2 * LE_SMP_PAD;
  const size_t elem = int16 != NULL ? sizeof(int16_t) : sizeof(float);
  /* A mapping of its own goes back to the system at once. The heap can keep a
   * freed block, and a session's loops count on that memory (SEG-300). */
  void* samples = le_rt_alloc(span * (size_t)channels * elem);
  if (samples == NULL) return -2;
  le_smp_zone z = {.frames = frames, .channels = channels, .rate = sample_rate,
                   .is16 = int16 != NULL, .samples = samples};
  for (int32_t c = 0; c < 2; ++c) {
    const int32_t from = c < channels ? c : 0;
    if (z.is16) {
      int16_t* ch = (int16_t*)samples + span * (size_t)from + LE_SMP_PAD;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = int16[(size_t)f * (size_t)channels + (size_t)c];
      }
      z.i16[c] = ch;
    } else {
      float* ch = (float*)samples + span * (size_t)from + LE_SMP_PAD;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = float32[(size_t)f * (size_t)channels + (size_t)c];
      }
      z.f32[c] = ch;
    }
  }
  const int32_t result = zone_add(d, z, zone, markers, marker_count, warp);
  if (result != 0) le_rt_free(samples);
  return result;
}

int32_t le_sampler_share_sample(le_sampler* d, const float* zone, int32_t of,
                                const int32_t* markers, int32_t marker_count,
                                const le_sampler_warp* warp) {
  if (d == NULL || d->building == NULL || zone == NULL || of < 0 || of >= d->building->count ||
      !zone_valid(d, zone, d->building->zones[of].frames, markers, marker_count, warp)) {
    return -1;
  }
  le_smp_zone z = d->building->zones[of];
  z.samples = NULL; /* the zone it was copied for frees it, with the set */
  return zone_add(d, z, zone, markers, marker_count, warp);
}

int32_t le_sampler_commit_samples(le_sampler* d) {
  if (d == NULL || d->building == NULL) return -1;
  le_sampler_collect(d);
  le_smp_set* s = d->building;
  d->building = NULL;
  /* a set committed before and not taken was never read: freed here */
  free_set(atomic_exchange_explicit(&d->pending, s, memory_order_acq_rel));
  return 0;
}

void le_sampler_free_samples(le_sampler* d) {
  if (d == NULL) return;
  le_sampler_collect(d);
  free_set(atomic_exchange_explicit(&d->pending, NULL, memory_order_acq_rel));
  free_set(d->building);
  free_set(d->live);
  free_set(d->old);
  d->building = d->live = d->old = NULL;
}

static int uses_set(const le_sampler* d, const le_smp_set* s) {
  if (s == NULL) return 0;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    const le_smp_voice* v = &d->voices[i];
    if (v->state != VOICE_FREE && v->zone >= s->zones && v->zone < s->zones + LE_SAMPLER_ZONES_MAX) {
      return 1;
    }
  }
  return 0;
}

static void steal_voice(le_sampler* d, le_smp_voice* v);
static void osc_aim(const le_sampler* d, le_smp_voice* v, int now);
static void voice_tick(le_sampler* d, le_smp_voice* v);
static void shaper_aim(const le_sampler* d, le_smp_voice* v, int now);

/* The audio thread's half: a set no voice reads any more goes back to the
 * setter; a committed set is taken once the one before it has gone, and
 * the voices of the set it replaces fade. */
void le_sampler_take_samples(le_sampler* d) {
  if (d->old != NULL && !uses_set(d, d->old) &&
      atomic_load_explicit(&d->retired, memory_order_acquire) == NULL) {
    atomic_store_explicit(&d->retired, d->old, memory_order_release);
    d->old = NULL;
  }
  if (d->old != NULL) return;
  le_smp_set* p = atomic_exchange_explicit(&d->pending, NULL, memory_order_acq_rel);
  if (p == NULL) return;
  d->old = d->live;
  d->live = p;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) steal_voice(d, &d->voices[i]);
}

/* ---- envelopes ---- */

static le_env_par env_par_at(const le_sampler* d, int32_t base) {
  const float* v = d->values + base;
  le_env_par e;
  e.at = v[LE_SMP_ENV_ATTACK_TIME];
  e.al = v[LE_SMP_ENV_ATTACK_LEVEL];
  e.as = v[LE_SMP_ENV_ATTACK_SLOPE];
  e.dt = v[LE_SMP_ENV_DECAY_TIME];
  e.dl = v[LE_SMP_ENV_DECAY_LEVEL];
  e.ds = v[LE_SMP_ENV_DECAY_SLOPE];
  e.sl = v[LE_SMP_ENV_SUSTAIN_LEVEL];
  e.rt = v[LE_SMP_ENV_RELEASE_TIME];
  e.rl = v[LE_SMP_ENV_RELEASE_LEVEL];
  e.rs = v[LE_SMP_ENV_RELEASE_SLOPE];
  e.loop = (int32_t)v[LE_SMP_ENV_LOOP_MODE];
  e.lt = v[LE_SMP_ENV_LOOP_TIME];
  e.repeat = (int32_t)v[LE_SMP_ENV_REPEAT_TIME];
  e.tvel = v[LE_SMP_ENV_TIME_VEL];
  return e;
}

static float mod_mono(const le_sampler* d, const le_smp_voice* v, int32_t target, float value);

/* EnvTime, moved by the connections to Time as the note starts, and its
 * key scaling: 2^((EnvTime% + 2 (key - 70) KeyScale% / -127) 3).
 * TODO: EnvTimeIncludeAttack off should leave the attack unscaled. */
static float env_fglob(const le_sampler* d, const le_smp_voice* v, int32_t key) {
  const float e = mod_mono(d, v, LE_SMP_TARGET_TIME, vf(d, LE_SMP_ENV_TIME)) * 0.01f;
  const float k = vf(d, LE_SMP_ENV_TIME_KEY) * 0.01f;
  const float t = ((float)key + -70.0f) * k;
  return le_exp2_linear(fmaf(t + t, -0.007874016f, e) * 3.0f);
}

static void env_prepare(le_env* e, const le_env_par* p, float fglob, float vel, float res) {
  memset(e, 0, sizeof(*e));
  e->state = LE_ENV_OFF;
  e->timer = -1;
  e->repeat = -1.0;
  e->b = 1.0f;
  e->scale = 1.0f;
  e->res = res;
  e->fvel = le_env_fvel(p->tvel, vel);
  e->fglob = fglob;
  e->fmod = 1.0f;
}

/* The amp envelope's generator, one sample on. */
static void amp_next(le_env* e) {
  if (e->curved) le_env_curve_tick(e);
  else e->y = e->a + e->y * e->b;
}

/* ---- One-Shot's fades ---- */

static void one_fade(le_smp_oneshot* o, int32_t state, int32_t n) {
  o->state = state;
  if (n < 1) n = 1;
  const float vf0 = (float)o->v;
  if (state == ONE_FADE_IN) {
    o->v = (double)(vf0 + (1.0f - vf0) / (float)(n + 1));
    o->inc = (1.0 - o->v) / (double)n;
  } else {
    o->v = (double)(vf0 - vf0 / (float)(n + 1));
    o->inc = -o->v / (double)n;
  }
  if (fabs(o->inc) < 1e-12) {
    o->v = state == ONE_FADE_IN ? 1.0 : 0.0;
    o->inc = 0.0;
  }
  o->left = n;
}

/* One-Shot's fades for a note: the fade-in, and the fade-out timed to end
 * with the sample, from the region's length at the note's rate. */
static void one_start(const le_sampler* d, le_smp_oneshot* o, double frames, double ratio) {
  const double dur = ((frames / ratio) / (double)d->sample_rate) * 1000.0;
  const double fi = fmin((double)vf(d, LE_SMP_ONE_SHOT_FADE_IN), dur);
  const double fo = fmax(fmax(dur - (double)vf(d, LE_SMP_ONE_SHOT_FADE_OUT), 0.0), fi);
  const double k = (double)((float)d->sample_rate / 1000.0f);
  const int32_t in = (int32_t)(fi * k);
  const int32_t out = (int32_t)((dur - fo) * k);
  memset(o, 0, sizeof(*o));
  o->fade_out = out > 1 ? out : 1;
  o->timer = (int32_t)(fo * k);
  one_fade(o, ONE_FADE_IN, in > 1 ? in : 1);
  /* a fade-out due at once leaves from the fade-in's first value */
  if (o->timer < 1) {
    o->timer = -1;
    one_fade(o, ONE_FADE_OUT, o->fade_out);
  }
}

/* ---- the LFO ---- */

/* BeatRate's choices in beats, 1/64 to 8 bars. TODO: a synced period is
 * assumed to be its beats at the tempo. */
static float synced_hz(int32_t idx, float bpm) {
  static const double kBeats[22] = {0.0625, 1.0 / 12, 0.125, 1.0 / 6, 0.25, 1.0 / 3, 0.5, 2.0 / 3,
                                    0.75,   1.0,      1.25,  4.0 / 3, 1.5,  2.0,      3.0, 4.0,
                                    6.0,    8.0,      12.0,  16.0,    24.0, 32.0};
  idx = idx < 0 ? 0 : idx > 21 ? 21 : idx;
  /* beats per second, in float, over the beats a cycle lasts; the phase
   * stays the voice's own and does not follow the song's position */
  return (float)((double)(bpm / 60.0f) / kBeats[idx]);
}

/* ---- the LFOs and the modulation connections ----
 * LFO 1's settings start at LE_SMP_LFO_TYPE; LFO 2's and LFO 3's (Sampler)
 * hold the same settings in the same order. `base` is where an LFO's Type
 * sits, and each setting is found from it. */
enum {
  LFO_TYPE = 0,
  LFO_RATE,
  LFO_RATE_TYPE,
  LFO_BEAT_RATE,
  LFO_STEREO_MODE,
  LFO_SPIN,
  LFO_PHASE,
  LFO_OFFSET,
  LFO_RATE_KEY,
  LFO_SMOOTH,
  LFO_ATTACK,
  LFO_RETRIGGER,
  LFO_WIDTH
};

static int32_t aux_base(int32_t i) { return LE_SMP_AUX_LFO + i * LE_SMP_AUX_LFO_FIELDS; }

static float lfo_base_hz(const le_sampler* d, int32_t base) {
  return vi(d, base + LFO_RATE_TYPE) ? synced_hz(vi(d, base + LFO_BEAT_RATE), d->bpm)
                                     : vf(d, base + LFO_RATE);
}

/* The two channels' rates for a voice on `key`, times the rate the
 * connections give each channel. */
static void lfo_hz(const le_sampler* d, int32_t base, int32_t key, const float* mod, float* hz) {
  float f = lfo_base_hz(d, base);
  const float ks = vf(d, base + LFO_RATE_KEY);
  if (ks > 0.0f) {
    const float k = ((float)key + d->bend * vf(d, LE_SMP_BEND_RANGE)) + -60.0f;
    f = f + (ks * le_exp2_linear(k / 12.0f)) * f;
    if (f < 1e-4f) f = 1e-4f;
  }
  const int sh = vi(d, base + LFO_TYPE) == 5;
  hz[0] = f;
  hz[1] = vi(d, base + LFO_STEREO_MODE) == 1 && !sh ? f + vf(d, base + LFO_SPIN) * f : f;
  for (int c = 0; c < 2; ++c) hz[c] = clampf(hz[c] * mod[c], 1e-4f, 35.0f);
}

/* The output smoother, a one-pole at Smooth's frequency (400 Hz down to
 * 10 Hz) at the event rate. */
static void lfo_smoother(const le_sampler* d, int32_t base, le_smp_lfo* l) {
  const float fs_ev = (float)d->sample_rate / (float)mod_step(d);
  const float s = vf(d, base + LFO_SMOOTH);
  const float fc = s * 10.0f + (1.0f - s) * 400.0f;
  const float arg = fc < 1.0f ? 3.1415927f : fminf(fc, 0.499f * fs_ev) * 3.1415927f;
  const float t = le_tanf(arg / fs_ev);
  const float it = 1.0f / t;
  l->b0 = 1.0f / (it + 1.0f);
  l->a1 = (1.0f - it) / (it + 1.0f);
}

/* One event: each channel's phase steps and its shape is read. The
 * smoother follows, except on the note's first event, which passes the
 * shape as read and sets the smoother as if it had held that value. */
static void lfo_step(le_sampler* d, int32_t base, le_smp_lfo* l, int32_t key, const float* mod,
                     int smooth) {
  const int32_t type = vi(d, base + LFO_TYPE);
  float hz[2];
  lfo_hz(d, base, key, mod, hz);
  const double fs_ev = (double)d->sample_rate / (double)mod_step(d);
  float raw[2];
  for (int c = 0; c < 2; ++c) {
    l->inc[c] = (double)hz[c] * 512.0 / fs_ev;
    l->phase[c] += l->inc[c];
    if (type == 5) {
      if (l->phase[c] >= 256.0) {
        l->phase[c] -= 256.0 * floor(l->phase[c] / 256.0);
        l->held[c] = lcg_bipolar(&d->rng);
      }
      raw[c] = l->held[c];
    } else {
      if (l->phase[c] >= 512.0) l->phase[c] -= 512.0 * floor(l->phase[c] / 512.0);
      const int32_t ip = (int32_t)l->phase[c];
      const int32_t i = ip & 511;
      const float fr = (float)(l->phase[c] - (double)ip);
      /* the sample player numbers its saws the other way round from the
       * shapes: its 3 falls (Saw Down) and its 4 rises (Saw Up) */
      const float* t = le_lfo_shape(type == 3 ? 4 : type == 4 ? 3 : type);
      raw[c] = t[i] + (t[i + 1] - t[i]) * fr;
    }
  }
  if (type == 5) {
    /* TODO: S&H's stereo Width as read; each channel draws its own value */
    const float w = vf(d, base + LFO_WIDTH);
    const float a = raw[0], b = raw[1];
    raw[0] = w * b + (1.0f - w) * a;
    raw[1] = w * -b + (1.0f - w) * a;
  }
  for (int c = 0; c < 2; ++c) {
    if (!smooth) {
      l->x[c] = raw[c] * l->b0;
      l->y[c] = raw[c];
      l->out[c] = raw[c] * l->att;
      continue;
    }
    const float x = raw[c] * l->b0;
    const float y = (l->x[c] + x) - l->y[c] * l->a1;
    l->x[c] = x;
    l->y[c] = y;
    l->out[c] = clampf(y, -1.0f, 1.0f) * l->att;
  }
  if (l->att_left > 0) {
    l->att = l->att + l->att_step;
    if (--l->att_left == 0) l->att = 1.0f;
  }
}

static void lfo_start(le_sampler* d, int32_t base, le_smp_lfo* l, int32_t key, double free_phase,
                      const float* mod) {
  memset(l, 0, sizeof(*l));
  lfo_smoother(d, base, l);
  const double offset = (double)vf(d, base + LFO_OFFSET) / 360.0;
  /* a free-running LFO keeps the phase it would have reached had it run
   * since the device started, at its unscaled rate, the same on both
   * channels: only a retrigger sets the right channel's stereo phase */
  const int retrigger = vi(d, base + LFO_RETRIGGER);
  const double phase = retrigger && vi(d, base + LFO_STEREO_MODE) == 0
                           ? (double)vf(d, base + LFO_PHASE) / 360.0
                           : 0.0;
  const double origin = retrigger ? 0.0 : free_phase;
  l->phase[0] = fmod(origin + offset, 1.0) * 512.0;
  l->phase[1] = fmod(origin + offset + phase, 1.0) * 512.0;
  l->held[0] = lcg_bipolar(&d->rng);
  l->held[1] = lcg_bipolar(&d->rng);
  const float ams = vf(d, base + LFO_ATTACK);
  if (fabsf(ams - 0.1f) > 0.001f) {
    int32_t n = (int32_t)((ams * 0.001f * (float)d->sample_rate) / (float)mod_step(d));
    if (n < 1) n = 1;
    l->att = 0.0f;
    l->att_step = 1.0f / (float)n;
    l->att_left = n;
  } else {
    l->att = 1.0f;
  }
  /* the phase is the first event's: step back one so it reads it */
  float hz[2];
  lfo_hz(d, base, key, mod, hz);
  const double fs_ev = (double)d->sample_rate / (double)mod_step(d);
  for (int c = 0; c < 2; ++c) {
    l->phase[c] -= (double)hz[c] * 512.0 / fs_ev;
    if (l->phase[c] < 0.0) l->phase[c] += 512.0;
  }
  lfo_step(d, base, l, key, mod, 0);
}

/* The modulation sources: LFO 2 and LFO 3, the key, the velocity, the
 * release velocity and six controllers, each with two connections. */
enum {
  SRC_LFO2 = 0,
  SRC_LFO3,
  SRC_KEY,
  SRC_VEL,
  SRC_REL_VEL,
  SRC_CTRL, /* pressure, pitch bend, mod wheel, CC 4, CC 74, the note's bend */
  SRC_AUX_ENV = SRC_CTRL + 6,
  SOURCES
};

/* Where a source's connections sit. */
static int32_t src_mod(int32_t s) {
  if (s == SRC_AUX_ENV) return LE_SMP_MOD_AUX_ENV;
  return s <= SRC_LFO3 ? aux_base(s) + LE_SMP_AUX_LFO_MOD
                       : LE_SMP_MOD_KEY + (s - SRC_KEY) * LE_SMP_MOD_FIELDS;
}

/* A source whose values run -1..1 (the LFOs, the key, the velocities, the
 * pitch bends); the others (the auxiliary envelope, the pressure, the mod
 * wheel, CC 4 and CC 74) run 0..1. */
static int src_bipolar(int32_t s) {
  return s != SRC_AUX_ENV && s != SRC_CTRL + 0 && s != SRC_CTRL + 2 && s != SRC_CTRL + 3 && s != SRC_CTRL + 4;
}

/* A source's value now, per channel; 0 when it has none (an LFO that is
 * off, the release velocity, which this build does not take). */
static int src_value(const le_sampler* d, const le_smp_voice* v, int32_t s, float* x) {
  float k = 0.0f;
  switch (s) {
    case SRC_LFO2:
    case SRC_LFO3:
      if (!vi(d, aux_base(s) + LE_SMP_AUX_LFO_ON)) return 0;
      x[0] = v->aux[s].out[0];
      x[1] = v->aux[s].out[1];
      return 1;
    case SRC_KEY:
      k = ((float)v->note + -64.0f) / 127.0f;
      k = fmaxf(k + k, -1.0f);
      break;
    case SRC_VEL:
      k = (v->velocity + -64.0f) / 127.0f;
      k = k + k;
      break;
    case SRC_REL_VEL: return 0;
    case SRC_AUX_ENV:
      if (!vi(d, LE_SMP_AUX_ENV_ON)) return 0;
      k = v->aux_env_out;
      break;
    case SRC_CTRL + 0: k = d->pressure; break;
    case SRC_CTRL + 1: k = d->bend; break;
    case SRC_CTRL + 2: k = d->mod_wheel; break;
    case SRC_CTRL + 4: k = d->slide; break;
    default: k = 0.0f; break;
  }
  x[0] = x[1] = k;
  return 1;
}

/* How each target takes its connections: added to its value (each times
 * `scale`) or multiplied in, the range the result keeps (none when
 * lo > hi), whether it reads its sources as 0..1 (1) or -1..1 (2) or as
 * they come (0), and whether a 0..1 source with a positive amount pulls
 * it down from its top (inv). */
typedef struct mod_rule {
  int32_t mul;
  float scale, lo, hi;
  int32_t polar, inv;
} mod_rule;

#define NO_RANGE 1.0f, -1.0f
static const mod_rule kModRules[LE_SMP_MOD_TARGETS] = {
    [LE_SMP_TARGET_SAMPLE_SELECTOR] = {0, 127.0f, 0.0f, 127.0f, 1, 0},
    [LE_SMP_TARGET_SAMPLE_OFFSET] = {0, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LOOP_START] = {0, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LOOP_LENGTH] = {0, 1.0f, -1.0f, 1.0f, 0, 1},
    [LE_SMP_TARGET_RELEASE_LOOP] = {0, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_PITCH] = {0, 24.0f, NO_RANGE, 0, 0},
    [LE_SMP_TARGET_PITCH_SAMPLE] = {0, 24.0f, NO_RANGE, 0, 0},
    [LE_SMP_TARGET_PITCH_OSC] = {0, 24.0f, NO_RANGE, 0, 0},
    [LE_SMP_TARGET_PITCH_ENV_AMOUNT] = {1, 1.0f, -48.0f, 48.0f, 1, 0},
    [LE_SMP_TARGET_OSC_VOLUME] = {1, 1.0f, NO_RANGE, 1, 0},
    [LE_SMP_TARGET_SHAPER_AMOUNT] = {1, 1.0f, 0.0f, 100.0f, 1, 0},
    [LE_SMP_TARGET_FILTER_FREQ] = {0, 72.0f, NO_RANGE, 0, 0},
    [LE_SMP_TARGET_FILTER_Q] = {0, 4.85f, 0.3f, 10.0f, 0, 0},
    [LE_SMP_TARGET_FILTER_RES] = {0, 0.625f, 0.0f, 1.25f, 0, 0},
    [LE_SMP_TARGET_FILTER_MORPH] = {0, 1.0f, NO_RANGE, 0, 0},
    [LE_SMP_TARGET_FILTER_DRIVE] = {1, 1.0f, 0.0f, 24.0f, 1, 0},
    [LE_SMP_TARGET_FILTER_ENV_AMOUNT] = {1, 1.0f, -72.0f, 72.0f, 1, 0},
    [LE_SMP_TARGET_VOLUME] = {1, 1.0f, NO_RANGE, 1, 0},
    [LE_SMP_TARGET_PAN] = {0, 1.0f, -1.0f, 1.0f, 2, 0},
    [LE_SMP_TARGET_TIME] = {0, 100.0f, -100.0f, 100.0f, 0, 0},
    [LE_SMP_TARGET_LFO1_RATE] = {1, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LFO1_VOLUME] = {1, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LFO1_PAN] = {1, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LFO1_FILTER] = {1, 1.0f, 0.0f, 24.0f, 1, 0},
    [LE_SMP_TARGET_LFO1_PITCH] = {1, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LFO2_RATE] = {1, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LFO2_AMOUNT_A] = {1, 1.0f, NO_RANGE, 1, 0},
    [LE_SMP_TARGET_LFO2_AMOUNT_B] = {1, 1.0f, NO_RANGE, 1, 0},
    [LE_SMP_TARGET_LFO3_RATE] = {1, 1.0f, 0.0f, 1.0f, 1, 0},
    [LE_SMP_TARGET_LFO3_AMOUNT_A] = {1, 1.0f, NO_RANGE, 1, 0},
    [LE_SMP_TARGET_LFO3_AMOUNT_B] = {1, 1.0f, NO_RANGE, 1, 0},
};
#undef NO_RANGE

/* `value` with every connection to `target` applied, per channel. A
 * source drives a target once: its connection B is dropped when A already
 * drives the same target. An LFO's connection passes the LFO's value
 * times that connection's amount (aux_amount). */
static void mod_target(const le_sampler* d, const le_smp_voice* v, int32_t target, float value,
                       float* out) {
  const mod_rule* r = &kModRules[target];
  float acc[2] = {value, value};
  for (int32_t s = 0; s < SOURCES; ++s) {
    const int32_t m = src_mod(s);
    for (int32_t k = 0; k < 2; ++k) {
      const int32_t t = vi(d, m + (k ? LE_SMP_MOD_TARGET_B : LE_SMP_MOD_TARGET_A));
      if (t != target || (k && vi(d, m + LE_SMP_MOD_TARGET_A) == target)) continue;
      const float a = vf(d, m + (k ? LE_SMP_MOD_AMOUNT_B : LE_SMP_MOD_AMOUNT_A)) / 100.0f;
      float x[2];
      if (!src_value(d, v, s, x)) continue;
      const int bi = src_bipolar(s);
      for (int c = 0; c < 2; ++c) {
        float u = s <= SRC_LFO3 ? x[c] * v->aux_amount[s][k][c] : x[c];
        if (bi && r->polar == 1) u = (u + 1.0f) * 0.5f;
        if (!bi && r->polar == 2) u = (u + -0.5f) * 2.0f;
        if (r->mul) {
          const float g = fabsf(a);
          acc[c] = acc[c] * ((1.0f - g) + (a < 0.0f ? 1.0f - u : u) * g);
          continue;
        }
        float b = a;
        if (r->inv && b > 0.0f && !bi) {
          u = 1.0f - u;
          b = -b;
        }
        float y = u * b;
        if (r->polar == 1 && r->lo >= 0.0f && b < 0.0f) y = u * b - (r->hi - r->lo) * b;
        acc[c] = acc[c] + r->scale * y;
      }
    }
  }
  for (int c = 0; c < 2; ++c) {
    float y = r->mul ? acc[c] * r->scale : acc[c];
    if (r->lo <= r->hi) y = clampf(y, r->lo, r->hi);
    out[c] = y;
  }
}

/* A target's value from its setting, for the channel that drives a mono
 * use of it (channel 0). */
static float mod_mono(const le_sampler* d, const le_smp_voice* v, int32_t target, float value) {
  float out[2];
  mod_target(d, v, target, value, out);
  return out[0];
}

/* The LFOs step, in order, each at the rate its connections give it now;
 * then LFO 2's and LFO 3's connections take the amounts theirs give them. */
static void lfos_step(le_sampler* d, le_smp_voice* v, int first) {
  float mod[2];
  if (vi(d, LE_SMP_LFO_ON)) {
    mod_target(d, v, LE_SMP_TARGET_LFO1_RATE, 1.0f, mod);
    if (first) lfo_start(d, LE_SMP_LFO_TYPE, &v->lfo, v->note, d->lfo_free, mod);
    else lfo_step(d, LE_SMP_LFO_TYPE, &v->lfo, v->note, mod, 1);
  }
  for (int32_t i = 0; i < 2; ++i) {
    const int32_t base = aux_base(i);
    if (first) {
      for (int32_t k = 0; k < 2; ++k) v->aux_amount[i][k][0] = v->aux_amount[i][k][1] = 1.0f;
    }
    if (!vi(d, base + LE_SMP_AUX_LFO_ON)) continue;
    mod_target(d, v, i ? LE_SMP_TARGET_LFO3_RATE : LE_SMP_TARGET_LFO2_RATE, 1.0f, mod);
    if (first) lfo_start(d, base + LE_SMP_AUX_LFO_TYPE, &v->aux[i], v->note, d->aux_free[i], mod);
    else lfo_step(d, base + LE_SMP_AUX_LFO_TYPE, &v->aux[i], v->note, mod, 1);
  }
  float amount[2][2][2];
  for (int32_t i = 0; i < 2; ++i) {
    for (int32_t k = 0; k < 2; ++k) {
      const int32_t t = i ? (k ? LE_SMP_TARGET_LFO3_AMOUNT_B : LE_SMP_TARGET_LFO3_AMOUNT_A)
                          : (k ? LE_SMP_TARGET_LFO2_AMOUNT_B : LE_SMP_TARGET_LFO2_AMOUNT_A);
      mod_target(d, v, t, 1.0f, amount[i][k]);
    }
  }
  memcpy(v->aux_amount, amount, sizeof(amount));
}

/* ---- pitch ---- */

/* The rate a voice's reader steps at: the key less the root, the zone's
 * detune and tune scale, the transpose, and the modulation (Spread, the
 * LFO, the pitch envelope, the bend), as 2^(s / 12) from the table, x the
 * sample's rate over the engine's, at most 1024, as a 32.32 step. */
/* A rate change during a loop's crossfade: the steps are worked out again
 * from the whole fade at the new rate, the gains going on from where they
 * are, and the fade ends when the reader fading in reaches the fade's last
 * frame at that rate. */
static void xfade_rate(const le_sampler* d, le_smp_voice* v) {
  const double r = v->ratio * v->loop_detune;
  const double pos = (double)v->rd.pos / FRAC_ONE;
  const double endx = (double)v->wrap_at / FRAC_ONE;
  if (v->reverse ? pos <= endx : pos >= endx) return;
  double target = (double)v->xfade_end / FRAC_ONE;
  if (v->reverse ? target - r <= endx : target + r >= endx) target += v->reverse ? r : -r;
  double left = fabs(target - pos) / r;
  if (left <= 1.0) left = 1.0;
  v->xfade_left = (int32_t)left;
  int32_t n = (int32_t)(v->loop_fade / r);
  if (vi(d, LE_SMP_CONST_POWER_FADE)) {
    const float w = 1.5707964f / (float)(n + 2);
    v->xfade_ka = w;
    v->xfade_kb = -w;
  } else {
    n = n - (int32_t)((double)n - left);
    if (n < 2) n = 1;
    v->xfade_ka = (1.0f - v->xfade_ga) / (float)n;
    v->xfade_kb = -v->xfade_gb / (float)n;
  }
}

/* The oscillator's steps through its table (LE_OPERATOR_TABLE samples a
 * cycle), per channel. Its pitch follows the key, the transpose and the
 * modulation the sample's pitch takes, all but the connections to the
 * sample's pitch alone (`m`): `coarse` times the key's frequency, 0, -1
 * and -2 being 1/2, 1/4 and 1/8, raised by `fine` thousandths of that;
 * or a fixed frequency, which the modulation moves. The connections to the
 * oscillator's pitch (`fm`) multiply the step by 2^(v / 24). */
static void osc_rate(const le_sampler* d, le_smp_voice* v, float tr, float m) {
  float fm[2];
  mod_target(d, v, LE_SMP_TARGET_PITCH_OSC, 0.0f, fm);
  for (int c = 0; c < 2; ++c) fm[c] = le_exp2_linear(fm[c] / 24.0f);
  const float k = (float)LE_OPERATOR_TABLE / (float)d->sample_rate;
  if (vi(d, LE_SMP_OSC_FIXED)) {
    static const float kMul[5] = {0.001f, 0.01f, 0.1f, 1.0f, 10.0f};
    const float hz = (k * vf(d, LE_SMP_OSC_FREQ)) * kMul[vi(d, LE_SMP_OSC_FREQ_MUL)];
    const float e = le_exp2_linear(m / 12.0f);
    for (int c = 0; c < 2; ++c) v->osc_inc[c] = (hz * fm[c]) * e;
    return;
  }
  const float p = (v->glide.key + tr) + m;
  const float r = le_exp2_cubic((p + -69.0f) / 12.0f);
  const int32_t coarse = vi(d, LE_SMP_OSC_COARSE);
  const float c0 = coarse == 0 ? 0.5f : coarse == -1 ? 0.25f : coarse == -2 ? 0.125f : (float)coarse;
  const float ratio = fmaf(c0, vf(d, LE_SMP_OSC_FINE) * 0.001f, c0);
  for (int c = 0; c < 2; ++c) v->osc_inc[c] = fm[c] * (ratio * (k * (r * 440.0f)));
}

static void voice_rate(const le_sampler* d, le_smp_voice* v) {
  const le_smp_zone* z = v->zone;
  const float k = v->glide.key - (float)(int32_t)z->z[LE_SMP_ZONE_ROOT_KEY];
  const float a = fmaf(z->z[LE_SMP_ZONE_DETUNE], 0.01f, k);
  const float tr = vf(d, LE_SMP_TRANSPOSE) + vf(d, LE_SMP_FINE) * 0.01f;
  float lfo = 0.0f;
  if (vi(d, LE_SMP_LFO_ON)) {
    const float amt = mod_mono(d, v, LE_SMP_TARGET_LFO1_PITCH, vf(d, LE_SMP_PITCH_LFO)) * 0.5f + 1.0f;
    lfo = le_log2f(le_powf(amt, v->lfo.out[0])) * 12.0f;
  }
  const float env = vi(d, LE_SMP_PITCH_ENV_ON) ? v->penv_out : 0.0f;
  const float env_amount = mod_mono(d, v, LE_SMP_TARGET_PITCH_ENV_AMOUNT, vf(d, LE_SMP_PITCH_ENV_AMOUNT));
  float m = fmaf(env, env_amount, v->spread + lfo);
  /* the connections' pitch: the sample's and the oscillator's, and the
   * sample's alone */
  m = m + mod_mono(d, v, LE_SMP_TARGET_PITCH, 0.0f);
  if (vi(d, LE_SMP_OSC_ON)) osc_rate(d, v, tr, fmaf(d->bend, vf(d, LE_SMP_BEND_RANGE), m));
  m = m + mod_mono(d, v, LE_SMP_TARGET_PITCH_SAMPLE, 0.0f);
  m = fmaf(d->bend, vf(d, LE_SMP_BEND_RANGE), m);
  const float s = fmaf(z->z[LE_SMP_ZONE_TUNE_SCALE] * 0.01f, a, tr + m);
  const float r = le_exp2_linear(s / 12.0f);
  double ratio = ((double)r * z->rate) / (double)d->sample_rate;
  if (ratio > 1024.0) ratio = 1024.0;
  const int changed = ratio != v->ratio;
  v->ratio = ratio;
  if (z->warp.mode >= 0) {
    v->warp_ratio = le_pow(2.0, (double)s / 12.0) * z->rate / (double)d->sample_rate;
  }
  const double rate = ratio * v->loop_detune;
  v->inc = (int64_t)((v->reverse ? -rate : rate) * FRAC_ONE);
  if (changed && v->xfade_left > 0) xfade_rate(d, v);
}

/* A glide from g's key to `to` in steps of 32 samples: the first comes
 * 32 samples on, the last lands on `to`. The steps are counted from the
 * Glide time at 44.1 kHz whatever the engine's rate, so at 48 kHz a glide
 * takes 44.1/48 of its time. */
static void glide_begin(const le_sampler* d, le_smp_glide* g, float to) {
  float n = ((vf(d, LE_SMP_GLIDE_TIME) * 44100.0f) * 0.001f) / 32.0f;
  n = n < 1.0f ? 1.0f : n;
  g->ticks = (int32_t)n;
  g->count = 0;
  g->wait = 33; /* counted down before each sample */
  g->target = to;
  g->step = (to - g->key) / n;
}

static void glide_set(le_smp_glide* g, float key) {
  g->key = g->target = key;
  g->wait = 0;
}

/* Before a sample. Returns 1 when the key has moved. */
static int glide_tick(le_smp_glide* g) {
  if (g->wait == 0 || --g->wait > 0) return 0;
  g->key = g->key + g->step;
  if (g->count < g->ticks) g->wait = 32;
  else g->key = g->target;
  g->count++;
  return 1;
}

/* ---- the region: start, end and the sustain loop ---- */

static int64_t fixed(double frames) { return (int64_t)(frames * FRAC_ONE); }

/* Snap's markers: the index of the marker at or before frame x (the
 * position truncated, within the sample; 0 before the first), among all but
 * the last marker, which closes the sample. */
static int32_t mark_index(const le_smp_zone* z, double x) {
  int64_t f = (int64_t)(int32_t)x;
  f = f < 0 ? 0 : f > z->frames ? z->frames : f;
  int32_t lo = 0, hi = z->mark_n - 2;
  while (lo <= hi) {
    const int32_t mid = (lo + hi) >> 1;
    if ((int64_t)z->marks[mid] > f) {
      hi = mid - 1;
    } else if (mid >= z->mark_n - 2 || f < (int64_t)z->marks[mid + 1]) {
      return mid;
    } else {
      lo = mid + 1;
    }
  }
  return 0;
}

/* The marker at index i, held within the markers mark_index returns. */
static double mark_at(const le_smp_zone* z, int32_t i) {
  const int32_t last = z->mark_n - 2;
  i = i > last ? last : i;
  return (double)z->marks[i < 0 ? 0 : i];
}

/* Snap on an end-side position x: the marker at or before it, at least two
 * past the start's (is) and not past the last; then within [lo, E]. */
static double snap_end(const le_smp_zone* z, double x, int32_t is, double lo, double E) {
  const int32_t i = mark_index(z, x);
  const int32_t last = z->mark_n - 2;
  const double t = mark_at(z, i >= is + 2 ? (i < last ? i : last) : is + 2);
  return lo <= t ? fmin(t, E) : lo;
}

/* A voice's region: its first and last frame, and its sustain and release
 * loops, each from its first to its last frame; the release loop ends
 * with the region. */
typedef struct smp_region {
  double start, end;
  double sl_start, sl_end, sl_fade;
  int32_t sl_mode;
  double rl_start, rl_fade;
  int32_t rl_mode;
} smp_region;

/* Simpler's Start, Length and Loop (its LoopModulators) over the zone. With
 * Snap, the start, the end and the loop's start move to the sample's
 * markers at or before them (the end at least two markers past the start,
 * the loop's start at least two before the end). The release keeps the
 * sustain loop. */
static void simpler_region(const le_sampler* d, const le_smp_voice* v, smp_region* r) {
  const le_smp_zone* z = v->zone;
  const double last = (double)(z->frames - 1);
  int32_t pm = vi(d, LE_SMP_PLAYBACK_MODE);
  /* M markers bound the sample's segments: Snap needs more than two */
  const int snap = vi(d, LE_SMP_SNAP) && pm != 2 && z->mark_n - 1 > 2;
  if (pm == 2) pm = 0; /* Slicing plays as Classic */
  double S = (double)z->z[LE_SMP_ZONE_START];
  S = S < 0.0 ? 0.0 : S > last ? last : S;
  double send = (double)z->z[LE_SMP_ZONE_END];
  send = send < S ? S : send > last ? last : send;
  const double E = send + 1.0;
  double s = pm ? 0.0 : (double)vf(d, LE_SMP_START);
  double l = pm ? 1.0 : (double)vf(d, LE_SMP_LENGTH);
  double ll = pm ? 1.0 : (double)vf(d, LE_SMP_LOOP_LENGTH);
  const double lf = pm ? 0.0 : (double)vf(d, LE_SMP_LOOP_FADE);
  s = s < 0.0 ? 0.0 : s > 1.0 ? 1.0 : s;
  l = l < 0.0 ? 0.0 : l > 1.0 ? 1.0 : l;
  ll = ll < 0.0 ? 0.0 : ll;
  const int loop_on = vi(d, LE_SMP_LOOP_ON) && pm == 0;
  const int rev = vi(d, LE_SMP_REVERSE);
  double a = fmin(S + (E - S) * s, fmax(E - 50.0, 0.0));
  int32_t is = 0;
  if (snap) {
    is = mark_index(z, a);
    const int32_t most = z->mark_n - 1 - 3;
    is = is < 0 ? 0 : is > most ? most : is;
    const double t = mark_at(z, is);
    a = S <= t ? fmin(t, E - 1.0) : S;
  }
  double c = fmax(a + 50.0, fmin(a + (E - S) * l, E));
  int32_t ie = -2;
  double end_keep;
  if (snap) {
    const int32_t i = mark_index(z, c);
    const int32_t most = z->mark_n - 2;
    ie = i >= is + 2 ? (i < most ? i : most) : is + 2;
    /* a sample within fewer than two markers keeps its whole end */
    const double t = snap_end(z, c, is, a, E);
    c = mark_index(z, E) - mark_index(z, S) > 1 ? t : E;
    end_keep = snap_end(z, rev && loop_on ? E : c, is, c, E);
  } else {
    end_keep = rev && loop_on ? E : c;
  }
  double ls = fmax(a, fmin(c - ll * (c - a), c - 50.0));
  if (snap) {
    const int32_t i = mark_index(z, ls);
    const double t = mark_at(z, i >= is ? (i < ie - 2 ? i : ie - 2) : is);
    ls = a <= t ? fmin(t, c - 1.0) : a;
  }
  r->start = a;
  r->end = end_keep - 1.0;
  r->sl_start = ls;
  r->sl_end = c - 1.0;
  r->sl_fade = fmin(lf * ((c - 1.0) - ls), ls - S);
  r->sl_mode = loop_on;
  r->rl_start = S;
  r->rl_fade = 0.0;
  r->rl_mode = 3;
}

/* Sampler's region: the zone's own, its loops moved by the sample offset,
 * loop start, loop length and release loop targets. The sustain loop keeps
 * at least 50 frames inside the zone, its crossfade within the loop and
 * the frames before it; Link starts the zone at the loop's start. With
 * Snap, the loop's start moves to the marker at or before it (at least two
 * before the last), the loop's end to just past the marker at or before it
 * (past the loop's start), the release loop's start and the zone's start
 * to the marker at or before them, and its end to just past the marker at
 * or before it, at least the loop's end and two markers past the loop's
 * start. */
static void zone_region(const le_sampler* d, const le_smp_voice* v, smp_region* r) {
  const le_smp_zone* z = v->zone;
  const float* q = z->z;
  const double last = (double)(z->frames - 1);
  const int32_t m = z->mark_n - 1;
  const int snap = vi(d, LE_SMP_SNAP) && m > 2;
  const int rev = vi(d, LE_SMP_REVERSE);
  const double off = (double)mod_mono(d, v, LE_SMP_TARGET_SAMPLE_OFFSET, 0.0f);
  const double lsm = (double)mod_mono(d, v, LE_SMP_TARGET_LOOP_START, 0.0f);
  const double llm = (double)mod_mono(d, v, LE_SMP_TARGET_LOOP_LENGTH, 0.0f);
  const double rlm = (double)mod_mono(d, v, LE_SMP_TARGET_RELEASE_LOOP, 0.0f);
  double S = (double)q[LE_SMP_ZONE_START];
  S = S < 0.0 ? 0.0 : S > last ? last : S;
  double E = (double)q[LE_SMP_ZONE_END];
  E = E < S ? S : E > last ? last : E;
  const int sl_on = (int32_t)q[LE_SMP_ZONE_SUSTAIN_MODE] != 0;
  const int link = q[LE_SMP_ZONE_LINK] != 0.0f && sl_on;
  const double base = link ? (double)q[LE_SMP_ZONE_SUSTAIN_START] : S;
  const double span = E - base;
  double ls = (double)q[LE_SMP_ZONE_SUSTAIN_START];
  double le = (double)q[LE_SMP_ZONE_SUSTAIN_END];
  double xf = (double)q[LE_SMP_ZONE_SUSTAIN_FADE];
  double rs = (double)q[LE_SMP_ZONE_RELEASE_START];
  double rxf = (double)q[LE_SMP_ZONE_RELEASE_FADE];
  int32_t is = 0, ie = 0;
  if (sl_on) {
    const double want = (llm + 1.0) * ((le - ls) + 1.0);
    const double len = (want >= 50.0 ? fmin(want, (E - ls) + 1.0) : 50.0) - 1.0;
    ls = fmin(ls + lsm * span, E - len);
    xf = fmin(fmin(xf, ls), len);
    le = len + ls;
    if (snap) {
      is = mark_index(z, ls);
      is = is < m - 2 ? is : m - 2;
      ls = mark_at(z, is);
      const int32_t j = mark_index(z, le);
      ie = j <= is ? is + 1 : j < m - 1 ? j : m - 1;
      le = mark_at(z, ie) + 1.0;
      xf = fmin(fmin(ls, xf), (le - ls) - 1.0);
    }
    const double rl = fmax((1.0 - rlm) * ((E - rs) + 1.0), 50.0) - 1.0;
    rs = E - rl;
    rxf = fmin(fmin(rxf, rl), rs);
    if (snap) {
      const int32_t i = mark_index(z, rs);
      rs = mark_at(z, i < m - 3 ? i : m - 3);
    }
  }
  double lo = ls;
  if (!link) {
    lo = rev ? base : fmin(base + off * span, sl_on ? le : E);
    if (snap) {
      const int32_t i = mark_index(z, lo);
      const int32_t most = sl_on ? ie : m - 3;
      lo = mark_at(z, i < most ? i : most);
    }
  }
  double hi = E;
  if (rev) hi = fmax(sl_on ? ls : lo, E - off * span);
  if (snap) {
    int32_t k = sl_on ? (ie > is + 2 ? ie : is + 2) : 2;
    const int32_t j = mark_index(z, hi);
    if (k <= j) k = j < m - 1 ? j : m - 1;
    hi = mark_at(z, k) + 1.0;
  }
  r->start = lo;
  r->end = hi;
  r->sl_start = ls;
  r->sl_end = le;
  r->sl_fade = xf;
  r->sl_mode = (int32_t)q[LE_SMP_ZONE_SUSTAIN_MODE];
  r->rl_start = rs;
  r->rl_fade = rxf;
  r->rl_mode = (int32_t)q[LE_SMP_ZONE_RELEASE_MODE];
}

/* The loop from frame `ls` to frame `le` (its last) with crossfade `xf`,
 * forward (mode 1) or back and forth (2). A forward pass runs to le - xf
 * and goes on at ls - xf, the frames before the loop fading in as those
 * after it fade out; a reverse pass runs from le to ls. Back and forth,
 * the forward leg turns at le - xf and goes back from le, the backward leg
 * turns before ls and goes forward from ls - xf, each turn crossfading
 * over the fade (loop_enter). The pass in the reader's direction ends at
 * wrap_at. */
static void loop_set(le_smp_voice* v, double ls, double le, double xf, int32_t mode) {
  const double period = le - ls + 1.0;
  xf = fmin(xf, period);
  v->loop = 1;
  v->loop_fade = xf;
  v->wrap_at = fixed(v->reverse ? ls - 1.0 : le - xf + 1.0);
  v->wrap_by = fixed(period);
  v->bounce = mode == 2;
}

static void set_detune(le_smp_voice* v, double m);
static double detune_ratio(float cents);

/* The song's tempo and the note's pitch, at most 48 semitones from the
 * sample's own, for a warped zone's player. */
static le_smp_warp_clock warp_clock(const le_sampler* d, const le_smp_voice* v) {
  const double out = (double)d->sample_rate, unit = v->zone->rate / out;
  const le_smp_warp_clock c = {
      .beats = (double)d->bpm / 60.0 / out,
      .ratio = fmin(fmax(v->warp_ratio, unit * 0.0625), unit * 16.0),
      .output = out,
  };
  return c;
}

/* A warped note starts at `from`, up to its loop's end or its own. */
static void warp_start(const le_sampler* d, le_smp_voice* v, double from) {
  const le_smp_warp* w = &v->zone->warp;
  const le_smp_warp_clock c = warp_clock(d, v);
  const double stop = v->loop ? v->sl_end + 1.0 - v->warp_fade : (double)v->stop_at / FRAC_ONE;
  le_smp_stretch_start(&v->stretch, w, &c, from, le_smp_warp_beat(w, stop));
}

/* The note's start, its end (1 ms early with no loop, so its last ms fades
 * out) and its sustain and release loops, from Simpler's region or the
 * zone's own. A zone that starts inside its sustain loop plays at the
 * loop's detune from the start. */
static void voice_region(const le_sampler* d, le_smp_voice* v) {
  const le_smp_zone* z = v->zone;
  const double last = (double)(z->frames - 1);
  smp_region g;
  if (vi(d, LE_SMP_LOOP_MODULATED)) simpler_region(d, v, &g);
  else zone_region(d, v, &g);
  const int rev = vi(d, LE_SMP_REVERSE);
  /* the release leaves the loop (mode 0), keeps it (3), or hands over to
   * the release loop (1 and 2), which a sample played backward never
   * takes */
  v->release_leaves = g.rl_mode == 0;
  v->rl_mode = rev || g.rl_mode == 3 ? 0 : g.rl_mode;
  v->rl_start = g.rl_start;
  v->rl_end = g.end;
  v->rl_fade = g.rl_fade;
  v->release_next = 0;
  double start = g.start, end = g.end;
  if (rev) {
    const double t = start;
    start = end;
    end = t;
  }
  start = start < 0.0 ? 0.0 : start > last ? last : start;
  end = end < 0.0 ? 0.0 : end > last ? last : end;
  v->reverse = rev;
  v->backward = rev;
  v->tail_reverse = rev;
  v->bounce = 0;
  v->leave_turning = 0;
  v->rd.pos = fixed(start);
  v->rd.gain = 1.0f;
  v->stop_fade = 0;
  v->loop = 0;
  v->in_release = 0;
  v->sl_start = g.sl_start;
  v->sl_end = g.sl_end;
  v->sl_fade = g.sl_fade;
  v->sl_mode = g.sl_mode;
  if (g.sl_mode && g.sl_end - g.sl_start >= 1.0 && g.sl_fade >= 0.0) {
    loop_set(v, g.sl_start, g.sl_end, g.sl_fade, g.sl_mode);
    if (start >= g.sl_start - 1.0 && start <= g.sl_end + 1.0) {
      set_detune(v, detune_ratio(z->z[LE_SMP_ZONE_SUSTAIN_DETUNE]));
    }
  }
  /* where the sample stops: past its end, the envelope's steal fade
   * starting 1 ms (at the note's rate) before it with no loop */
  double stop = end + (rev ? -1.0 : 1.0);
  v->end_at = fixed(stop);
  if (!v->loop) {
    const double ms = (double)d->sample_rate * 0.001 * v->ratio;
    if (fabs(start - end) > ms + 50.0) {
      stop = rev ? fmin(end + ms, start - 50.0) : fmax(end - ms, start + 50.0);
      v->stop_fade = 1;
    }
  }
  v->stop_at = fixed(stop);
  /* a sample played backward is not warped */
  v->warped = z->warp.mode >= 0 && !rev;
  if (v->warped) warp_start(d, v, start);
}

/* ---- the readers ---- */

static float sample_at(const le_smp_zone* z, int32_t c, int64_t i) {
  if (i < -LE_SMP_PAD) i = -LE_SMP_PAD;
  if (i > (int64_t)z->frames + LE_SMP_PAD - 1) i = (int64_t)z->frames + LE_SMP_PAD - 1;
  return z->is16 ? (float)z->i16[c][i] : z->f32[c][i];
}

/* The best interpolation's frames and their weights at one position. */
typedef struct sinc_kernel {
  int64_t first;
  int32_t n;
  float w[SINC_TAPS_MAX];
} sinc_kernel;

/* The kernel the voice's rate asks for: past the sample's own rate its
 * band narrows and its taps grow with the rate, from 7 to 33. */
static void sinc_rate(le_smp_voice* v) {
  const double rate = fabs((double)v->inc / FRAC_ONE);
  const double cut = rate > 1.0 ? 1.0 / rate : 1.0;
  const int32_t base = 2 * SINC_REACH + 1;
  int32_t n = (((int32_t)(base / cut) + 1) & ~1) - 1;
  if (n > SINC_TAPS_MAX) n = SINC_TAPS_MAX;
  v->sinc_inc = v->inc;
  v->sinc_half = n / 2;
  v->sinc_gain = cut * 0.99;
  v->sinc_step = cut * SINC_UNIT;
  v->sinc_window_step = (double)(base * SINC_UNIT) / n;
}

static float sinc_at(const float* t, double x) {
  const double u = x + 4 * SINC_UNIT;
  const int32_t i = (int32_t)u;
  const float f = (float)(u - i);
  return t[i] + (t[i + 1] - t[i]) * f;
}

static void sinc_kernel_at(const le_smp_voice* v, int64_t pos, float fm, sinc_kernel* k) {
  int64_t i = pos >> 32;
  double f = (double)(uint32_t)pos / FRAC_ONE;
  if (fm != 0.0f) {
    const double x = f + (double)fm, w = floor(x);
    f = x - w;
    i += (int64_t)w;
  }
  const int32_t half = v->sinc_half;
  k->first = i - half;
  k->n = 2 * half + 1;
  for (int32_t t = 0; t < k->n; ++t) {
    const double at = (double)(half - t) + f;
    k->w[t] = (float)(sinc_at(g_sinc, at * v->sinc_step) *
                      sinc_at(g_sinc_window, at * v->sinc_window_step) * v->sinc_gain);
  }
}

static float read_sinc(const le_smp_zone* z, int32_t c, const sinc_kernel* k) {
  float y = 0.0f;
  const int64_t i = k->first;
  if (i < -LE_SMP_PAD || i + k->n > (int64_t)z->frames + LE_SMP_PAD) {
    for (int32_t t = 0; t < k->n; ++t) y += sample_at(z, c, i + t) * k->w[t];
  } else if (z->is16) {
    const int16_t* x = z->i16[c] + i;
    for (int32_t t = 0; t < k->n; ++t) y += (float)x[t] * k->w[t];
  } else {
    const float* x = z->f32[c] + i;
    for (int32_t t = 0; t < k->n; ++t) y += x[t] * k->w[t];
  }
  return y;
}

/* One channel at the reader's position: the nearest sample, the linear or
 * the 4-point cubic. 16-bit samples are read as integers: the zone's gain
 * carries their scale. The oscillator's frequency modulation moves the
 * position by `fm` frames, the whole frames and the fraction apart. */
static float read_channel(const le_smp_zone* z, int32_t c, int64_t pos, int32_t mode, float fm) {
  int64_t i = pos >> 32;
  const uint32_t frac = (uint32_t)pos;
  float y;
  float f = (float)((double)frac * 2.3283063671497593e-10);
  if (fm != 0.0f) {
    const float x = fm + f;
    const float w = floorf(x);
    f = x - w;
    i += (int64_t)w;
  }
  if (mode == 0) {
    y = sample_at(z, c, i);
  } else {
    if (mode == 1) {
      const float s0 = sample_at(z, c, i), s1 = sample_at(z, c, i + 1);
      y = fmaf(s0, 1.0f - f, s1 * f);
    } else {
      /* the cubic reads i .. i + 3 and plays between i + 1 and i + 2: a
       * frame ahead of the linear */
      const float s0 = sample_at(z, c, i), s1 = sample_at(z, c, i + 1);
      const float s2 = sample_at(z, c, i + 2), s3 = sample_at(z, c, i + 3);
      const float m = fmaf(s1 - s2, 3.0f, s3 - s0) * 0.5f;
      const float n = (s2 - s0) * 0.5f;
      const float p = (s0 - s1) + (n - m);
      y = fmaf(fmaf(fmaf(m, f, p), f, n), f, s1);
    }
  }
  return y;
}

/* Both channels at a reader's position. The best interpolation (mode 3)
 * reads a whole-number rate frame by frame, as the first mode does. */
static void read_frame(le_smp_voice* v, int64_t pos, int32_t mode, int stereo, float fm,
                       float* l, float* r) {
  const le_smp_zone* z = v->zone;
  if (mode == 3 && fm == 0.0f && (uint32_t)v->inc == 0 && (uint32_t)pos == 0) mode = 0;
  if (mode == 3) {
    sinc_kernel k;
    if (v->sinc_inc != v->inc || v->sinc_half == 0) sinc_rate(v);
    sinc_kernel_at(v, pos, fm, &k);
    *l = read_sinc(z, 0, &k);
    *r = stereo ? read_sinc(z, 1, &k) : *l;
    return;
  }
  *l = read_channel(z, 0, pos, mode, fm);
  *r = stereo ? read_channel(z, 1, pos, mode, fm) : *l;
}

/* ---- the filter ---- */

typedef struct filter_target {
  float g[2], k[2], k2[2], w[3];
  float fc[2], r, drive, morph;
} filter_target;

static int32_t filter_circuit(const le_sampler* d) {
  const int32_t type = vi(d, LE_SMP_FILTER_TYPE);
  return type <= 1 ? vi(d, LE_SMP_FILTER_CIRCUIT_LPHP) : vi(d, LE_SMP_FILTER_CIRCUIT_BPNOMO);
}

/* The cutoff on each channel: Frequency x 2^(S / 12), S the key and
 * velocity terms (60 and 70 their references), the LFO and the envelope
 * in semitones; within 30 Hz .. min(0.48 fs, 22 kHz). Clean's sections as
 * Operator's. */
static void filter_targets(const le_sampler* d, const le_smp_voice* v, filter_target* ft) {
  const float rate = (float)d->sample_rate;
  const float key = ((float)v->note + d->bend * vf(d, LE_SMP_BEND_RANGE)) + -60.0f;
  const float sk = key * vf(d, LE_SMP_FILTER_KEY) + (v->velocity + -70.0f) * vf(d, LE_SMP_FILTER_VEL);
  float env_amount[2], lfo_amount[2], freq[2];
  mod_target(d, v, LE_SMP_TARGET_FILTER_ENV_AMOUNT, vf(d, LE_SMP_FILTER_ENV_AMOUNT), env_amount);
  mod_target(d, v, LE_SMP_TARGET_LFO1_FILTER, vf(d, LE_SMP_FILTER_LFO), lfo_amount);
  mod_target(d, v, LE_SMP_TARGET_FILTER_FREQ, 0.0f, freq);
  const int env_on = vi(d, LE_SMP_FILTER_ENV_ON);
  const int lfo_on = vi(d, LE_SMP_LFO_ON);
  const float fmax_hz = fminf(rate * 0.48f, 22000.0f);
  const float res = mod_mono(d, v, LE_SMP_TARGET_FILTER_RES, vf(d, LE_SMP_FILTER_RES));
  const float r = clampf(res, 0.0f, 0.9f);
  const float q = (r * 4.0f) / fmaf(r, 3.0f, 1.0f);
  for (int c = 0; c < 2; ++c) {
    const float lfo = lfo_on ? v->lfo.out[c] * lfo_amount[c] : 0.0f;
    const float env = env_on ? v->fenv_out * env_amount[c] : 0.0f;
    const float sum = ((sk + lfo) + env) + freq[c];
    const float x = clampf(sum / 12.0f, -31.999998f, 31.999998f);
    const float fc = clampf(vf(d, LE_SMP_FILTER_FREQ) * le_exp2_linear(x), 30.0f, fmax_hz);
    ft->fc[c] = fc;
    ft->g[c] = le_tanf((fminf(fc, rate * 0.48f) * 3.1415927f) / rate);
    ft->k[c] = (1.0f - q) + (1.0f - q);
    ft->k2[c] = (1.0f - q * 0.5f) + (1.0f - q * 0.5f);
  }
  ft->r = clampf(res, 0.0f, 2.0f);
  ft->drive = le_exp10f(mod_mono(d, v, LE_SMP_TARGET_FILTER_DRIVE, vf(d, LE_SMP_FILTER_DRIVE)) * 0.05f);
  ft->morph = mod_mono(d, v, LE_SMP_TARGET_FILTER_MORPH, vf(d, LE_SMP_FILTER_MORPH));
  le_morph_weights(ft->morph, ft->w);
}

/* The coefficients for the next N samples: set at once at the note (and a
 * circuit started from its rest point), else ramped over the step. */
static void voice_filter_tick(const le_sampler* d, le_smp_voice* v) {
  filter_target ft;
  filter_targets(d, v, &ft);
  const int32_t type = vi(d, LE_SMP_FILTER_TYPE);
  const int32_t circuit = filter_circuit(d);
  const int32_t slope = vi(d, LE_SMP_FILTER_SLOPE);
  const float n = 1.0f / (float)mod_step(d);
  if (circuit != LE_CIRC_CLEAN) {
    const int32_t key = (circuit * 8 + type) * 2 + slope + 1;
    const float morph = ft.morph;
    const int fresh = !v->f_started || v->f_key != key;
    v->f_started = 1;
    v->f_key = key;
    for (int c = 0; c < 2; ++c) {
      le_circuit* f = &v->flt[c].circ;
      if (fresh) {
        le_circuit_init(f, (double)d->sample_rate, type, circuit, slope, 1.0f);
        le_circuit_set(f, ft.fc[c], ft.r, ft.drive, 0.0f);
        if (type == 4) le_circuit_set_morph(f, morph, 0.0f);
        le_circuit_reset(f);
      } else {
        le_circuit_set(f, ft.fc[c], ft.r, ft.drive, n);
        if (type == 4) le_circuit_set_morph(f, morph, n);
      }
    }
    return;
  }
  const int fresh = !v->f_started || v->f_key != 0;
  v->f_started = 1;
  v->f_key = 0;
  for (int c = 0; c < 2; ++c) {
    if (fresh) {
      memset(v->flt[c].s, 0, sizeof(v->flt[c].s));
      v->f_g[c] = ft.g[c];
      v->f_k[c] = ft.k[c];
      v->f_k2[c] = ft.k2[c];
      memcpy(v->f_w[c], ft.w, sizeof(ft.w));
      v->f_dg[c] = v->f_dk[c] = v->f_dk2[c] = 0.0f;
      v->f_dw[c][0] = v->f_dw[c][1] = v->f_dw[c][2] = 0.0f;
      continue;
    }
    v->f_dg[c] = (ft.g[c] - v->f_g[c]) * n;
    v->f_dk[c] = (ft.k[c] - v->f_k[c]) * n;
    v->f_dk2[c] = (ft.k2[c] - v->f_k2[c]) * n;
    for (int i = 0; i < 3; ++i) v->f_dw[c][i] = (ft.w[i] - v->f_w[c][i]) * n;
  }
}

static float voice_filter(const le_sampler* d, le_smp_voice* v, int c, float x) {
  if (v->f_key != 0) return le_circuit_tick(&v->flt[c].circ, x);
  const int32_t type = vi(d, LE_SMP_FILTER_TYPE);
  float l, b, h;
  v->f_g[c] = v->f_g[c] + v->f_dg[c];
  v->f_k[c] = v->f_k[c] + v->f_dk[c];
  v->f_k2[c] = v->f_k2[c] + v->f_dk2[c];
  for (int i = 0; i < 3; ++i) v->f_w[c][i] = v->f_w[c][i] + v->f_dw[c][i];
  le_clean_tick(v->flt[c].s[0], x, v->f_g[c], v->f_k[c], &l, &b, &h);
  float y = le_clean_pick(type, v->f_w[c], l, b, h);
  if (vi(d, LE_SMP_FILTER_SLOPE)) {
    le_clean_tick(v->flt[c].s[1], y, v->f_g[c], v->f_k2[c], &l, &b, &h);
    y = le_clean_pick(type, v->f_w[c], l, b, h);
  }
  return y;
}

/* ---- volume and pan ---- */

/* The equal-power pan law, unity at the centre, in double precision. */
static void pan_law(float p, float* l, float* r) {
  p = clampf(p, -1.0f, 1.0f);
  const double th = fma((double)p, 0.7853981633974483, 0.7853981633974483);
  *l = (float)fmax(le_cos(th) * 1.4142135623730951, 1e-05);
  *r = (float)fmax(le_cos(1.5707963267948966 - th) * 1.4142135623730951, 1e-05);
}

/* The voice's output gains: Volume with its velocity and key scaling and
 * the zone's crossfade, the pan with its key scaling and random draw, then
 * the LFO's tremolo and auto-pan. */
static void voice_gains(const le_sampler* d, const le_smp_voice* v, float* gl, float* gr) {
  const float key = (float)v->note + -70.0f;
  const float vol = exp10_linear(vf(d, LE_SMP_VOLUME) * 0.05f);
  const float vs = vf(d, LE_SMP_VOLUME_VEL);
  const float vel_gain = vs > 0.0f ? exp10_linear((((v->velocity + -70.0f) * 0.4f) * vs) * 0.05f) : 1.0f;
  const float ks = vf(d, LE_SMP_VOLUME_KEY);
  const float key_gain = ks > 0.0f ? le_exp2_linear((ks * key) * 0.083333336f) : 1.0f;
  const float g = vel_gain * (key_gain * (vol * v->zone_xf));
  const float p = (v->pan_rnd + v->pan_rnd) * vf(d, LE_SMP_PAN_RANDOM) +
                  (vf(d, LE_SMP_PAN_KEY) * (key * 0.015625f) +
                   mod_mono(d, v, LE_SMP_TARGET_PAN, vf(d, LE_SMP_PAN)));
  float l, r;
  pan_law(p, &l, &r);
  *gl = g * l;
  *gr = g * r;
  /* the filter's older types 1, 3 and 5 play 6 dB quieter, filtered */
  const int32_t legacy = vi(d, LE_SMP_FILTER_LEGACY_TYPE);
  if (vi(d, LE_SMP_FILTER_ON) && (legacy == 1 || legacy == 3 || legacy == 5)) {
    *gl = *gl * 0.5011872f;
    *gr = *gr * 0.5011872f;
  }
  if (vi(d, LE_SMP_LFO_ON)) {
    float a[2];
    mod_target(d, v, LE_SMP_TARGET_LFO1_VOLUME, vf(d, LE_SMP_VOLUME_LFO), a);
    const float pa = mod_mono(d, v, LE_SMP_TARGET_LFO1_PAN, vf(d, LE_SMP_PAN_LFO));
    float pl, pr;
    pan_law(clampf(v->lfo.out[0] * pa, -1.0f, 1.0f), &pl, &pr);
    *gl = *gl * ((1.0f + (1.0f - v->lfo.out[0]) * -a[0] * 0.5f) * pl);
    *gr = *gr * ((1.0f + (1.0f - v->lfo.out[1]) * -a[1] * 0.5f) * pr);
  }
  float vm[2];
  mod_target(d, v, LE_SMP_TARGET_VOLUME, 1.0f, vm);
  *gl = *gl * vm[0];
  *gr = *gr * vm[1];
  if (v->side == SIDE_LEFT) *gr = 0.0f;
  if (v->side == SIDE_RIGHT) *gl = 0.0f;
}

/* The zone's own gains: its volume and pan (the same law as the device's
 * pan) and, for 16-bit samples, their scale. */
static void zone_gains(const le_smp_zone* z, float* l, float* r) {
  const float scale = z->is16 ? 3.0517578125e-05f : 1.0f;
  float pl, pr;
  pan_law(z->z[LE_SMP_ZONE_PAN], &pl, &pr);
  *l = (scale * z->z[LE_SMP_ZONE_VOLUME]) * pl;
  *r = (scale * z->z[LE_SMP_ZONE_VOLUME]) * pr;
}

/* One range's crossfade: rising across lo .. fade_lo, falling across
 * fade_hi .. hi, on a straight line or (sine) a quarter sine of it, and 1
 * outside the range (Zone Shift can choose a zone for a key outside its own
 * range). */
static float range_fade(float x, float lo, float hi, float fade_lo, float fade_hi, int sine) {
  float f;
  if (x >= lo && x <= fade_lo && fade_lo - lo > 0.0f) {
    f = ((x - lo) + 1.0f) / ((fade_lo - lo) + 1.0f);
  } else if (x >= fade_hi && x <= hi && hi - fade_hi > 0.0f) {
    f = ((hi - x) + 1.0f) / ((hi - fade_hi) + 1.0f);
  } else {
    return 1.0f;
  }
  return sine ? (float)sin((double)f * 1.5707963267948966) : f;
}

/* The zone's key, velocity and selector crossfade for a note. */
static float zone_fade(const le_sampler* d, const le_smp_zone* z, int32_t key, float vel,
                       int32_t sel) {
  const float* s = z->z;
  const int sine = vi(d, LE_SMP_LAYER_CROSSFADE) == 1;
  return range_fade((float)key, s[LE_SMP_ZONE_KEY_MIN], s[LE_SMP_ZONE_KEY_MAX],
                    s[LE_SMP_ZONE_KEY_FADE_MIN], s[LE_SMP_ZONE_KEY_FADE_MAX], sine) *
         range_fade(floorf(vel), s[LE_SMP_ZONE_VEL_MIN], s[LE_SMP_ZONE_VEL_MAX],
                    s[LE_SMP_ZONE_VEL_FADE_MIN], s[LE_SMP_ZONE_VEL_FADE_MAX], sine) *
         range_fade((float)sel, s[LE_SMP_ZONE_SEL_MIN], s[LE_SMP_ZONE_SEL_MAX],
                    s[LE_SMP_ZONE_SEL_FADE_MIN], s[LE_SMP_ZONE_SEL_FADE_MAX], sine);
}

/* ---- voices ---- */

static int sounding(const le_smp_voice* v) {
  return v->state == VOICE_HELD || v->state == VOICE_RELEASED || v->state == VOICE_SUSTAINED;
}

static int one_shot(const le_sampler* d) { return vi(d, LE_SMP_PLAYBACK_MODE) == 1; }

/* The envelope's steal fade, about 1 ms. */
static void steal_envelope(le_sampler* d, le_smp_voice* v) {
  if (one_shot(d)) {
    one_fade(&v->one, ONE_STEAL, (int32_t)((float)d->sample_rate / 1000.0f));
  } else {
    const le_env_par p = env_par_at(d, LE_SMP_AMP_ENV);
    le_env_steal(&v->amp, &p, rate_ms(d));
  }
}

static void steal_voice(le_sampler* d, le_smp_voice* v) {
  if (v->state == VOICE_FREE || v->state == VOICE_FADING) return;
  v->state = VOICE_FADING;
  steal_envelope(d, v);
}

static void fade_note(le_sampler* d, uint64_t serial) {
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    le_smp_voice* v = &d->voices[i];
    if (v->state != VOICE_FREE && v->serial == serial) steal_voice(d, v);
  }
}

/* The voices in use, one for each zone a note plays (Spread's two sides
 * count once): all of them, or (fading) only those fading out. */
static int32_t voices_in(const le_sampler* d, int fading) {
  int32_t n = 0;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    const le_smp_voice* v = &d->voices[i];
    if (v->state == VOICE_FREE || v->side == SIDE_RIGHT) continue;
    n += !fading || v->state == VOICE_FADING;
  }
  return n;
}

static int32_t voice_count(const le_sampler* d) {
  if (one_shot(d)) return 1;
  int32_t n = kVoiceCounts[vi(d, LE_SMP_VOICES)];
  const int32_t lim = vf(d, LE_SMP_SPREAD) > 0.0f ? d->voice_limit / 2 : d->voice_limit;
  if (n > lim) n = lim;
  return n < 1 ? 1 : n;
}

static le_smp_voice* oldest(le_sampler* d, int32_t state) {
  le_smp_voice* old = NULL;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    le_smp_voice* v = &d->voices[i];
    if (v->state == state && (old == NULL || v->serial < old->serial)) old = v;
  }
  return old;
}

static le_smp_voice* free_slot(le_sampler* d) {
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (d->voices[i].state == VOICE_FREE) return &d->voices[i];
  }
  le_smp_voice* v = oldest(d, VOICE_FADING);
  if (v != NULL) return v;
  return oldest(d, VOICE_RELEASED);
}

/* A voice's auxiliary envelope and LFOs pass on their first values. */
static void sources_start(le_sampler* d, le_smp_voice* v) {
  const int32_t step = mod_step(d);
  const le_env_par p = env_par_at(d, LE_SMP_AUX_ENV);
  env_prepare(&v->aux_env, &p, env_fglob(d, v, v->note), v->velocity, (float)step);
  v->aux_env.curved = 1;
  if (vi(d, LE_SMP_AUX_ENV_ON)) {
    le_env_note_on(&v->aux_env, &p, rate_ms(d), d->clock, d->bpm, d->sample_rate);
    v->aux_env_out = v->aux_env.y;
    le_env_curve_tick(&v->aux_env);
  }
  lfos_step(d, v, 1);
}

static void start_voice(le_sampler* d, le_smp_voice* v, const le_smp_zone* z, uint32_t origin,
                        int32_t note, float vel, uint64_t serial, int32_t side, float pan_rnd,
                        int glide, float glide_from, float zone_xf, int32_t at, int join) {
  memset(v, 0, sizeof(*v));
  v->loop_detune = 1.0;
  zone_gains(z, &v->zl, &v->zr);
  v->zone_xf = zone_xf;
  v->state = VOICE_HELD;
  v->zone = z;
  v->note = note;
  v->key = note;
  v->from = at;
  v->origin = origin;
  v->serial = serial;
  v->side = side;
  v->velocity = vel;
  v->pan_rnd = pan_rnd;
  const float spread = vf(d, LE_SMP_SPREAD) * 0.01f;
  v->spread = side == SIDE_LEFT ? (spread * 0.1f) * -1.0f : side == SIDE_RIGHT ? (spread * 0.1f) : 0.0f;
  if (glide) {
    v->glide.key = glide_from;
    glide_begin(d, &v->glide, (float)note);
  } else {
    glide_set(&v->glide, (float)note);
  }
  /* the modulation ticks fall on the device's grid of steps: the first
   * at the next point of it */
  const int32_t step = mod_step(d);
  v->tick = step - (int32_t)(((int64_t)d->clock + at) % step);
  const float ms = rate_ms(d);
  const float fglob = env_fglob(d, v, note);
  /* the auxiliary envelope, the LFOs and the event envelopes pass on their
   * first values now */
  sources_start(d, v);
  {
    const le_env_par p = env_par_at(d, LE_SMP_PITCH_ENV);
    env_prepare(&v->penv, &p, fglob, vel, (float)step);
    v->penv.curved = 1;
    if (vi(d, LE_SMP_PITCH_ENV_ON)) {
      le_env_note_on(&v->penv, &p, ms, d->clock, d->bpm, d->sample_rate);
      v->penv_out = v->penv.y;
      le_env_curve_tick(&v->penv);
    }
  }
  {
    const le_env_par p = env_par_at(d, LE_SMP_FILTER_ENV);
    env_prepare(&v->fenv, &p, fglob, vel, (float)step);
    v->fenv.curved = 1;
    if (vi(d, LE_SMP_FILTER_ON) && vi(d, LE_SMP_FILTER_ENV_ON)) {
      le_env_note_on(&v->fenv, &p, ms, d->clock, d->bpm, d->sample_rate);
      v->fenv_out = v->fenv.y;
      le_env_curve_tick(&v->fenv);
    }
  }
  {
    const le_env_par p = env_par_at(d, LE_SMP_AMP_ENV);
    env_prepare(&v->amp, &p, fglob, vel, 1.0f);
    v->amp.auto_curve = 1;
    v->amp.early = 1;
    if (!one_shot(d)) le_env_note_on(&v->amp, &p, ms, d->clock, d->bpm, d->sample_rate);
  }
  if (vi(d, LE_SMP_OSC_ON)) {
    const le_env_par p = env_par_at(d, LE_SMP_OSC_ENV);
    env_prepare(&v->osc_env, &p, fglob, vel, 1.0f);
    v->osc_env.curved = 1;
    le_env_note_on(&v->osc_env, &p, ms, d->clock, d->bpm, d->sample_rate);
    /* the velocity's gain: (1 - (1 - vel / 127) scale)^2 */
    const float g = 1.0f - (1.0f - vel / 127.0f) * vf(d, LE_SMP_OSC_VOLUME_VEL);
    v->osc_vel = vf(d, LE_SMP_OSC_VOLUME_VEL) == 0.0f ? 1.0f : g * g;
    /* one unit of frequency modulation: ten cycles of middle C, in the
     * sample's frames, at most 1024 frames */
    const float c4 = 1.0f / (le_exp2_cubic((0.0f + 60.0f + -69.0f) / 12.0f) * 440.0f);
    v->fm_k = fminf(fmaxf(0.0f, (c4 * (float)z->rate) * 10.0f), 1024.0f);
    osc_aim(d, v, 1);
  }
  if (vi(d, LE_SMP_SHAPER_ON)) shaper_aim(d, v, 1);
  voice_rate(d, v);
  voice_region(d, v);
  if (one_shot(d)) {
    const double last = (double)(z->frames - 1);
    const double s0 = fmin(fmax((double)z->z[LE_SMP_ZONE_START], 0.0), last);
    const double s1 = fmin(fmax((double)z->z[LE_SMP_ZONE_END], s0), last);
    if (v->warped) {
      /* a warped note's fade ends where it does, not where its zone does */
      const double end = le_smp_warp_beat(&z->warp, (double)v->end_at / FRAC_ONE);
      const double beats = end - v->stretch.now;
      one_start(d, &v->one, beats / warp_clock(d, v).beats, 1.0);
    } else {
      one_start(d, &v->one, s1 - s0, v->ratio);
    }
  }
  if (vi(d, LE_SMP_FILTER_ON)) voice_filter_tick(d, v);
  voice_gains(d, v, &v->gl, &v->gr);
  if (join) {
    /* it joins the running ticks on the tick's own sample, before that
     * tick: it takes it now */
    voice_tick(d, v);
    voice_rate(d, v);
    if (vi(d, LE_SMP_FILTER_ON)) voice_filter_tick(d, v);
  }
}

/* The notes held, in order: the last pressed is the top. The key a Glide
 * starts from follows the top, gliding when it changes. */
static void held_push(le_sampler* d, uint32_t origin, int32_t note) {
  if (d->held_n == LE_SMP_HELD_MAX) {
    memmove(d->held_origin, d->held_origin + 1, sizeof(uint32_t) * (LE_SMP_HELD_MAX - 1));
    memmove(d->held_note, d->held_note + 1, sizeof(int32_t) * (LE_SMP_HELD_MAX - 1));
    d->held_n--;
  }
  if (d->held_n == 0 || vi(d, LE_SMP_GLIDE_MODE) == 0) glide_set(&d->gkey, (float)note);
  else glide_begin(d, &d->gkey, (float)note);
  d->held_origin[d->held_n] = origin;
  d->held_note[d->held_n++] = note;
}

static void held_drop(le_sampler* d, uint32_t origin) {
  int32_t keep = 0;
  int top = 0;
  for (int32_t i = 0; i < d->held_n; ++i) {
    if (d->held_origin[i] != origin) {
      d->held_origin[keep] = d->held_origin[i];
      d->held_note[keep++] = d->held_note[i];
    } else {
      top = i == d->held_n - 1;
    }
  }
  d->held_n = keep;
  if (top && keep > 0 && vi(d, LE_SMP_GLIDE_MODE) != 0) {
    glide_begin(d, &d->gkey, (float)d->held_note[keep - 1]);
  }
}

static void release_voice(le_sampler* d, le_smp_voice* v) {
  v->state = VOICE_RELEASED;
  const float ms = rate_ms(d);
  v->release_next = v->loop && v->rl_mode != 0;
  if (v->loop && v->release_leaves) {
    if (v->bounce && v->reverse != v->backward) {
      /* a back-and-forth loop going against the sample finishes its leg,
       * turns once more and then plays on to the end */
      v->leave_turning = 1;
    } else {
      /* the loop is left: the sample plays on to its end, at the loop's
       * detune until the reader passes where the loop would have wrapped */
      v->loop = 0;
      v->detune_end = v->wrap_at;
      v->detune_held = v->loop_detune != 1.0;
      v->stop_at = v->end_at;
      v->stop_fade = 0;
    }
  }
  if (one_shot(d)) {
    /* Gate fades out on the release; Trigger plays on */
    if (vi(d, LE_SMP_ONE_SHOT_SUSTAIN_MODE) == 1 &&
        (v->one.state == ONE_FADE_IN || v->one.state == ONE_HOLD)) {
      v->one.timer = -1;
      one_fade(&v->one, ONE_FADE_OUT, v->one.fade_out);
    }
  } else {
    const le_env_par p = env_par_at(d, LE_SMP_AMP_ENV);
    le_env_note_off(&v->amp, &p, ms);
  }
  if (vi(d, LE_SMP_PITCH_ENV_ON) && v->penv.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_PITCH_ENV);
    le_env_note_off(&v->penv, &p, ms);
    v->penv.fresh = v->tick == 1;
  }
  if (vi(d, LE_SMP_AUX_ENV_ON) && v->aux_env.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_AUX_ENV);
    le_env_note_off(&v->aux_env, &p, ms);
    v->aux_env.fresh = v->tick == 1;
  }
  if (vi(d, LE_SMP_OSC_ON) && v->osc_env.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_OSC_ENV);
    le_env_note_off(&v->osc_env, &p, ms);
  }
  if (vi(d, LE_SMP_FILTER_ON) && vi(d, LE_SMP_FILTER_ENV_ON) && v->fenv.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_FILTER_ENV);
    le_env_note_off(&v->fenv, &p, ms);
    v->fenv.fresh = v->tick == 1;
  }
}

static void let_go(le_sampler* d, le_smp_voice* v) {
  if (d->sustain_n > 0) v->state = VOICE_SUSTAINED;
  else release_voice(d, v);
}

/* Whether zone z plays `key` at `velocity` with the selector at `sel`. A
 * velocity between two whole numbers counts as the lower one, here and in the
 * zones' crossfades. */
static int zone_plays(const le_smp_zone* z, int32_t key, float velocity, int32_t sel) {
  const float vel = floorf(velocity);
  return (float)key >= z->z[LE_SMP_ZONE_KEY_MIN] && (float)key <= z->z[LE_SMP_ZONE_KEY_MAX] &&
         vel >= z->z[LE_SMP_ZONE_VEL_MIN] && vel <= z->z[LE_SMP_ZONE_VEL_MAX] &&
         (float)sel >= z->z[LE_SMP_ZONE_SEL_MIN] && (float)sel <= z->z[LE_SMP_ZONE_SEL_MAX];
}

/* Whether LFO 2, LFO 3 or the auxiliary envelope drives the sample
 * selector. */
static int selector_follows_voice(const le_sampler* d) {
  static const int32_t kVoiceSources[3] = {SRC_LFO2, SRC_LFO3, SRC_AUX_ENV};
  for (int32_t i = 0; i < 3; ++i) {
    const int32_t m = src_mod(kVoiceSources[i]);
    for (int32_t k = 0; k < 2; ++k) {
      if (vi(d, m + (k ? LE_SMP_MOD_TARGET_B : LE_SMP_MOD_TARGET_A)) == LE_SMP_TARGET_SAMPLE_SELECTOR &&
          vf(d, m + (k ? LE_SMP_MOD_AMOUNT_B : LE_SMP_MOD_AMOUNT_A)) != 0.0f)
        return 1;
    }
  }
  return 0;
}

/* The selector a note's zones are chosen by: the device's, moved by the
 * sample selector target as the note arrives, held in 0..127 and rounded
 * to the nearest step, halves away from zero. The key, the velocities and
 * the controllers move it; so do LFO 2, LFO 3 and the auxiliary envelope,
 * by the first values a voice of the note would start them at. */
static int32_t note_selector(le_sampler* d, int32_t note, float velocity) {
  le_smp_voice v;
  memset(&v, 0, sizeof(v));
  v.note = note;
  v.velocity = velocity;
  if (selector_follows_voice(d)) sources_start(d, &v);
  const float s = mod_mono(d, &v, LE_SMP_TARGET_SAMPLE_SELECTOR, vf(d, LE_SMP_SAMPLE_SELECTOR));
  return (int32_t)roundf(s);
}

/* The key zones are chosen by: Zone Shift moves it. The pitch and the
 * zones' key crossfades keep the note's own key. */
static int32_t zone_key(const le_sampler* d, int32_t note) {
  const int32_t sel = note + (int32_t)vf(d, LE_SMP_ZONE_SHIFT);
  return sel < 0 ? 0 : sel > 127 ? 127 : sel;
}

/* Starts a note's voices, one per zone it plays (two with Spread), at
 * sample `at` of the block being rendered. */
static void start_note(le_sampler* d, uint32_t origin, int32_t note, float velocity, int glide,
                       float from, int32_t at, int join) {
  const le_smp_set* set = d->live;
  if (set == NULL) return;
  const int32_t sel = zone_key(d, note);
  const int32_t chooser = note_selector(d, note, velocity);
  const uint64_t serial = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  const float pan_rnd = lcg_bipolar(&d->rng);
  const int32_t sides = vf(d, LE_SMP_SPREAD) > 0.0f ? 2 : 1;
  int32_t left = voice_count(d);
  for (int32_t i = 0; i < set->count && left > 0; ++i) {
    const le_smp_zone* z = &set->zones[i];
    if (!zone_plays(z, sel, velocity, chooser)) continue;
    left--;
    for (int32_t s = 0; s < sides; ++s) {
      le_smp_voice* v = free_slot(d);
      if (v == NULL) break;
      start_voice(d, v, z, origin, note, velocity, serial,
                  sides == 1 ? SIDE_BOTH : s == 0 ? SIDE_LEFT : SIDE_RIGHT, pan_rnd, glide, from,
                  zone_fade(d, z, note, velocity, chooser), at, join);
    }
  }
}

/* The voices a note takes: one for each zone it plays, the first ones that
 * fit when the sampler has fewer. */
static int32_t zones_of(le_sampler* d, int32_t note, float velocity) {
  const le_smp_set* set = d->live;
  if (set == NULL) return 0;
  const int32_t sel = zone_key(d, note), chooser = note_selector(d, note, velocity);
  const int32_t most = voice_count(d);
  int32_t n = 0;
  for (int32_t i = 0; i < set->count && n < most; ++i) {
    n += zone_plays(&set->zones[i], sel, velocity, chooser);
  }
  return n;
}

/* The voices the waiting notes need. */
static int32_t voices_queued(const le_sampler* d) {
  int32_t n = 0;
  for (int32_t i = 0; i < d->queue_n; ++i) n += d->queue[i].zones;
  return n;
}

static void dequeue_oldest(le_sampler* d) {
  memmove(d->queue, d->queue + 1, sizeof(le_smp_queued) * (size_t)(d->queue_n - 1));
  d->queue_n--;
}

/* A note that has to wait for its voices. */
static void enqueue(le_sampler* d, uint32_t origin, int32_t note, float velocity, int32_t zones,
                    int glide, float from) {
  if (d->queue_n == LE_SMP_QUEUE_MAX) dequeue_oldest(d);
  d->queue[d->queue_n++] =
      (le_smp_queued){.origin = origin, .note = note, .velocity = velocity, .zones = zones,
                      .glide = glide, .from = from, .released = 0};
}

/* The waiting notes start, in order, while there are voices for them, at
 * sample `at` of the block. One let go while it waited is let go at once. */
/* Whether a voice that is not being stolen plays: the modulation ticks
 * run. */
static int ticking(const le_sampler* d) {
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    const int32_t st = d->voices[i].state;
    if (st != VOICE_FREE && st != VOICE_FADING) return 1;
  }
  return 0;
}

static void dequeue(le_sampler* d, int32_t at) {
  while (d->queue_n > 0) {
    const int32_t count = voice_count(d);
    const int32_t zones = d->queue[0].zones < count ? d->queue[0].zones : count;
    if (count - voices_in(d, 0) < zones) return;
    const le_smp_queued q = d->queue[0];
    dequeue_oldest(d);
    /* a note that waited starts as its voice's last fade ends. On a tick's
     * sample, with other notes playing, that tick is still to come */
    const int join = ((int64_t)d->clock + at) % mod_step(d) == 0 && ticking(d);
    start_note(d, q.origin, q.note, q.velocity, q.glide, q.from, at, join);
    if (!q.released) continue;
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      le_smp_voice* v = &d->voices[i];
      if (v->state == VOICE_HELD && v->origin == q.origin) let_go(d, v);
    }
  }
}

/* A held note's voices take a new key and note, gliding to it from where
 * they are. */
static void repitch(le_sampler* d, uint64_t serial, uint32_t origin, int32_t note) {
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    le_smp_voice* v = &d->voices[i];
    if (!sounding(v) || v->serial != serial) continue;
    v->origin = origin;
    v->key = note;
    glide_begin(d, &v->glide, (float)note);
  }
}

/* Portamento's voice: a held or sustained one, the top note's if it has
 * one. */
static le_smp_voice* legato_voice(le_sampler* d) {
  if (vi(d, LE_SMP_GLIDE_MODE) != 2 || d->held_n == 0) return NULL;
  le_smp_voice* found = NULL;
  const int32_t top = d->held_note[d->held_n - 1];
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    le_smp_voice* v = &d->voices[i];
    if (v->state != VOICE_HELD && v->state != VOICE_SUSTAINED) continue;
    if (v->key == top) return v;
    if (found == NULL) found = v;
  }
  return found;
}

/* A note-on. Portamento (Glide mode 2) moves a held voice to the new key
 * while other notes are held. Otherwise a new voice starts: at once if
 * one is free, else once the voices it steals have faded out (released
 * notes go first, then sustained, then held, oldest first). Retrigger
 * fades the key's own voices and waits for them. Glide (mode 1) slides a
 * new voice from the key of the note before while that is still held. */
int32_t le_sampler_note_on(le_sampler* d, uint32_t origin, int32_t note, float velocity,
                           int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  le_sampler_take_samples(d);
  if (!chord) {
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      le_smp_voice* v = &d->voices[i];
      if (v->state == VOICE_HELD && v->origin == origin) let_go(d, v);
    }
    held_drop(d, origin);
  }
  const int32_t gmode = vi(d, LE_SMP_GLIDE_MODE);
  le_smp_voice* legato = legato_voice(d);
  if (legato != NULL) {
    repitch(d, legato->serial, origin, note);
    held_push(d, origin, note);
    return 0;
  }
  const int32_t zones = zones_of(d, note, velocity);
  const int glide = gmode == 1 && d->held_n > 0;
  const float from = d->gkey.key;
  if (zones > 0) {
    int wait = 0;
    if (vi(d, LE_SMP_RETRIGGER)) {
      for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
        le_smp_voice* v = &d->voices[i];
        if (v->state == VOICE_FREE || v->key != note) continue;
        wait = 1;
        if (sounding(v)) fade_note(d, v->serial);
      }
    }
    /* the oldest that wait give way when there are not voices for all */
    const int32_t count = voice_count(d);
    while (d->queue_n > 0 && voices_queued(d) + zones > count) dequeue_oldest(d);
    const int32_t need = voices_queued(d) + zones;
    if (count - voices_in(d, 0) < need) {
      wait = 1;
      while (count - voices_in(d, 0) + voices_in(d, 1) < need) {
        le_smp_voice* v = oldest(d, VOICE_RELEASED);
        if (v == NULL) v = oldest(d, VOICE_SUSTAINED);
        if (v == NULL) v = oldest(d, VOICE_HELD);
        if (v == NULL) break;
        fade_note(d, v->serial);
        d->stolen++;
      }
    }
    if (wait) enqueue(d, origin, note, velocity, zones, glide, from);
    else start_note(d, origin, note, velocity, glide, from, 0, 0);
  }
  held_push(d, origin, note);
  return 0;
}

/* A note-off. Under the sustain pedal the note's voices sustain. With
 * Portamento and other notes still held the voice moves back to the top
 * one's key and the other voices fade. */
void le_sampler_note_off(le_sampler* d, uint32_t origin) {
  if (d == NULL) return;
  held_drop(d, origin);
  le_smp_voice* held = NULL;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS && held == NULL; ++i) {
    if (d->voices[i].state == VOICE_HELD && d->voices[i].origin == origin) held = &d->voices[i];
  }
  if (held == NULL) {
    for (int32_t i = 0; i < d->queue_n; ++i) {
      if (d->queue[i].origin == origin) d->queue[i].released = 1;
    }
    return;
  }
  if (d->sustain_n == 0 && vi(d, LE_SMP_GLIDE_MODE) == 2 && d->held_n > 0) {
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      le_smp_voice* v = &d->voices[i];
      if (sounding(v) && v->serial != held->serial) steal_voice(d, v);
    }
    repitch(d, held->serial, d->held_origin[d->held_n - 1], d->held_note[d->held_n - 1]);
    return;
  }
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    le_smp_voice* v = &d->voices[i];
    if (v->state == VOICE_HELD && v->origin == origin) let_go(d, v);
  }
}

static void release_sustained(le_sampler* d) {
  if (d->sustain_n > 0) return;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (d->voices[i].state == VOICE_SUSTAINED) release_voice(d, &d->voices[i]);
  }
}

int32_t le_sampler_sustain(le_sampler* d, uint32_t origin, int on) {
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
  if (d->sustain_n >= LE_SMP_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  return 0;
}

void le_sampler_expression(le_sampler* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  value = clampf(value, kind == LE_SYNTH_BEND ? -1.0f : 0.0f, 1.0f);
  if (kind == LE_SYNTH_BEND) d->bend = value;
  else if (kind == LE_SYNTH_MOD) d->mod_wheel = value;
  else if (kind == LE_SYNTH_PRESSURE) d->pressure = value;
  else if (kind == LE_SYNTH_SLIDE) d->slide = value;
}

void le_sampler_release_matching(le_sampler* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) d->sustain[i] = d->sustain[--d->sustain_n];
  }
  for (int32_t i = d->held_n - 1; i >= 0; --i) {
    if (i < d->held_n && (d->held_origin[i] & mask) == value) held_drop(d, d->held_origin[i]);
  }
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    le_smp_voice* v = &d->voices[i];
    if (v->state == VOICE_HELD && (v->origin & mask) == value) let_go(d, v);
    else if (v->state == VOICE_SUSTAINED && d->sustain_n == 0) release_voice(d, v);
  }
}

int32_t le_sampler_held(const le_sampler* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (d->voices[i].state == VOICE_HELD && d->voices[i].origin == origin) return 1;
  }
  for (int32_t i = 0; i < d->queue_n; ++i) {
    if (d->queue[i].origin == origin && !d->queue[i].released) return 1;
  }
  return 0;
}

void le_sampler_cut(le_sampler* d) {
  if (d == NULL) return;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) steal_voice(d, &d->voices[i]);
  d->sustain_n = 0;
  d->held_n = 0;
  d->queue_n = 0;
  d->gkey.wait = 0;
  d->bend = d->mod_wheel = d->pressure = d->slide = 0.0f;
}

void le_sampler_share_clock(le_sampler* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

uint64_t le_sampler_oldest(const le_sampler* d, int released) {
  uint64_t old = UINT64_MAX;
  if (d == NULL) return old;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    const le_smp_voice* v = &d->voices[i];
    if (!sounding(v) || (released && v->state == VOICE_HELD)) continue;
    if (v->serial < old) old = v->serial;
  }
  return old;
}

int32_t le_sampler_active(const le_sampler* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) n += sounding(&d->voices[i]);
  return n;
}

int32_t le_sampler_fading(const le_sampler* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) n += d->voices[i].state == VOICE_FADING;
  return n;
}

int32_t le_sampler_voices_added(const le_sampler* d, int32_t more, int32_t note, float velocity) {
  le_sampler* m = (le_sampler*)d;
  /* Portamento: it takes the voice that is held, or that of a note before it */
  if (vi(d, LE_SMP_GLIDE_MODE) == 2 && (more > 0 || legato_voice(m) != NULL)) return 0;
  const uint32_t rng = d->rng; /* choosing the zones may draw from it */
  const int32_t sides = vf(d, LE_SMP_SPREAD) > 0.0f ? 2 : 1;
  const int32_t each = zones_of(m, note, velocity) * sides;
  m->rng = rng;
  return le_voices_added(le_sampler_active(d) + more, each, voice_count(d) * sides);
}

int32_t le_sampler_voices_kept(const le_sampler* d) {
  return le_sampler_active(d);
}

int32_t le_sampler_fade_oldest(le_sampler* d, int released) {
  const uint64_t old = le_sampler_oldest(d, released);
  if (old == UINT64_MAX) return 0;
  const int32_t before = le_sampler_active(d);
  fade_note(d, old);
  d->stolen++;
  return before - le_sampler_active(d);
}

void le_sampler_set_voice_limit(le_sampler* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_SMP_VOICE_SLOTS ? LE_SMP_VOICE_SLOTS : limit;
  while (le_sampler_active(d) > d->voice_limit) {
    if (!le_sampler_fade_oldest(d, 0)) break;
  }
}

void le_sampler_set_tempo(le_sampler* d, float bpm) {
  if (d != NULL && bpm > 0.0f && bpm == bpm) d->bpm = bpm;
}

/* ---- the oscillator and the shaper ---- */

/* The oscillator's volume per channel: its setting, the velocity's gain and
 * the connections to it (`vm`). The connections move it in a ramp over each
 * modulation step; `now` sets it at once. */
static void osc_aim(const le_sampler* d, le_smp_voice* v, int now) {
  float t[2];
  mod_target(d, v, LE_SMP_TARGET_OSC_VOLUME, 1.0f, t);
  const float n = (float)mod_step(d);
  for (int c = 0; c < 2; ++c) {
    if (now) {
      v->osc_vm[c] = t[c];
      v->osc_dvm[c] = 0.0f;
    } else {
      v->osc_dvm[c] = (t[c] - v->osc_vm[c]) / n;
    }
  }
}

/* One sample of the oscillator's wave on channel c's phase. */
static float osc_read(const float* t, le_smp_voice* v, int c) {
  const float p = v->osc_ph[c] + v->osc_inc[c];
  const int32_t i = (LE_OPERATOR_TABLE - 1) & (int32_t)p;
  const float f = p - truncf(p);
  v->osc_ph[c] = f + (float)i;
  return fmaf(f, t[i + 1] - t[i], t[i]);
}

/* The shaper's dry, wet and drive levels from its amount A (%), with the
 * connections to it: 1 - A/100, A/100 and 1 + 4 A/100. They move in a ramp
 * over each modulation step; `now` sets them at once. */
static void shaper_aim(const le_sampler* d, le_smp_voice* v, int now) {
  float a[2];
  mod_target(d, v, LE_SMP_TARGET_SHAPER_AMOUNT, vf(d, LE_SMP_SHAPER_AMOUNT), a);
  const float n = (float)mod_step(d);
  for (int c = 0; c < 2; ++c) {
    const float u = a[c] * 0.01f;
    const float t[3] = {1.0f - u, u, u * 4.0f + 1.0f};
    for (int k = 0; k < 3; ++k) {
      if (now) {
        v->sh[k][c] = t[k];
        v->sh_d[k][c] = 0.0f;
      } else {
        v->sh_d[k][c] = (t[k] - v->sh[k][c]) / n;
      }
    }
  }
}

/* The shaper on channel c's sample: its levels step first, then the dry
 * signal plus the wet curve read at the driven signal. */
static float shaper(int32_t type, le_smp_voice* v, int c, float x) {
  for (int k = 0; k < 3; ++k) v->sh[k][c] = v->sh[k][c] + v->sh_d[k][c];
  const float y = le_operator_shaper_curve(type + 1, x * v->sh[2][c]);
  return fmaf(x, v->sh[0][c], y * v->sh[1][c]);
}

/* ---- rendering ---- */

/* A new Time factor for a running envelope: its segment aimed afresh over
 * the steps it has left at the new length. */
static void env_retime(const le_sampler* d, le_env* e, int32_t at, float f, float ms) {
  if (e->fglob == f) return;
  e->fglob = f;
  if (e->state == LE_ENV_OFF) return;
  const le_env_par p = env_par_at(d, at);
  le_env_reaim(e, &p, e->res, (float)e->since, ms);
}

/* A modulation step: the LFO and the event envelopes move, then the rate,
 * the filter's coefficients and the gains, ramped over the step. */
/* A modulation tick: the sources step and the gains take their targets.
 * The reader's rate and the filter's cutoff follow the tick from the next
 * sample (render_voice). */
static void voice_tick(le_sampler* d, le_smp_voice* v) {
  const float ms = rate_ms(d);
  if (vi(d, LE_SMP_AUX_ENV_ON) && v->aux_env.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_AUX_ENV);
    v->aux_env_out = le_env_event(&v->aux_env, &p, ms, d->bpm, d->sample_rate);
  }
  lfos_step(d, v, 0);
  /* Time as its connections set it now */
  const float fglob = env_fglob(d, v, v->note);
  if (fglob != v->amp.fglob) {
    env_retime(d, &v->aux_env, LE_SMP_AUX_ENV, fglob, ms);
    env_retime(d, &v->penv, LE_SMP_PITCH_ENV, fglob, ms);
    env_retime(d, &v->fenv, LE_SMP_FILTER_ENV, fglob, ms);
    env_retime(d, &v->amp, LE_SMP_AMP_ENV, fglob, ms);
    if (vi(d, LE_SMP_OSC_ON)) env_retime(d, &v->osc_env, LE_SMP_OSC_ENV, fglob, ms);
  }
  if (vi(d, LE_SMP_PITCH_ENV_ON) && v->penv.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_PITCH_ENV);
    v->penv_out = le_env_event(&v->penv, &p, ms, d->bpm, d->sample_rate);
  }
  const int filter_on = vi(d, LE_SMP_FILTER_ON);
  if (filter_on && vi(d, LE_SMP_FILTER_ENV_ON) && v->fenv.state != LE_ENV_OFF) {
    const le_env_par p = env_par_at(d, LE_SMP_FILTER_ENV);
    v->fenv_out = le_env_event(&v->fenv, &p, ms, d->bpm, d->sample_rate);
  }
  float gl, gr;
  voice_gains(d, v, &gl, &gr);
  const float n = (float)mod_step(d);
  v->dgl = (gl - v->gl) / n;
  v->dgr = (gr - v->gr) / n;
  if (vi(d, LE_SMP_OSC_ON)) osc_aim(d, v, 0);
  if (vi(d, LE_SMP_SHAPER_ON)) shaper_aim(d, v, 0);
}

/* A loop's wrap starts the crossfade over `fade` source frames: the reader
 * going on from the loop's start fades in as the one past its end fades
 * out, linearly or along a quarter sine and cosine stepped by rotation. */
static void xfade_start(const le_sampler* d, le_smp_voice* v, double fade) {
  int32_t n = (int32_t)(fade / (v->ratio * v->loop_detune));
  if (n < 1) return;
  v->xfade_left = n;
  v->xfade_end = v->rd.pos + (int64_t)((v->reverse ? -fade : fade) * FRAC_ONE);
  v->xfade_ga = 0.0f;
  v->xfade_gb = 1.0f;
  if (vi(d, LE_SMP_CONST_POWER_FADE)) {
    const float w = 1.5707964f / (float)(n + 2);
    v->xfade_ka = w;
    v->xfade_kb = -w;
  } else {
    v->xfade_ka = 1.0f / (float)n;
    v->xfade_kb = -1.0f / (float)n;
  }
}

static void xfade_step(const le_sampler* d, le_smp_voice* v) {
  if (vi(d, LE_SMP_CONST_POWER_FADE)) {
    v->xfade_ga = fmaf(v->xfade_gb, v->xfade_ka, v->xfade_ga);
    v->xfade_gb = fmaf(v->xfade_ga, v->xfade_kb, v->xfade_gb);
  } else {
    v->xfade_ga = v->xfade_ga + v->xfade_ka;
    v->xfade_gb = v->xfade_gb + v->xfade_kb;
  }
  if (--v->xfade_left == 0) v->xfade_ga = 1.0f;
}

/* The pass through loop [ls, le] (crossfade xf, mode 1 forward or 2 back
 * and forth) that follows the one just ended, the reader having run
 * `over` past that pass's end. Inside the loop (`in`, or within a frame of
 * it) the reader goes on in the sample's direction, or turns when the loop
 * goes back and forth: forward at ls less the ended pass's fade, backward
 * from le, the overshoot carried, crossfading over that fade. Outside, it
 * plays on toward le - xf when that lies ahead (or either way, back and
 * forth) with no crossfade, or else goes on at ls less the fade. */
/* The rate's loop detune becomes m: 1 outside a loop, the loop's own in
 * it. */
static void set_detune(le_smp_voice* v, double m) {
  v->loop_detune = m;
  const double rate = v->ratio * m;
  v->inc = (int64_t)((v->reverse ? -rate : rate) * FRAC_ONE);
}

/* A loop's detune, its cents as a rate. */
static double detune_ratio(float cents) {
  return (double)exp2f((cents * 0.01f) / 12.0f);
}

static void loop_enter(const le_sampler* d, le_smp_voice* v, double ls, double le, double xf,
                       int32_t mode, int in, double detune) {
  const double prev = v->loop_fade;
  xf = fmin(xf, le - ls + 1.0);
  int64_t over = v->reverse ? v->wrap_at - v->rd.pos : v->rd.pos - v->wrap_at;
  const double pos = (double)v->rd.pos / FRAC_ONE;
  const int was = v->reverse;
  int64_t at;
  if (in || (pos >= ls - 1.0 && pos <= le + 1.0)) {
    const int back = mode == 2 ? !was : v->backward;
    const double from = back ? le : ls - prev;
    const int64_t len = fixed(fabs((back ? ls : le - xf) - from));
    over = len > 0 ? over % len : 0;
    at = back ? fixed(from) - over : fixed(from) + over;
    v->reverse = back;
  } else {
    const double target = le - xf;
    const int back = pos > target;
    if (!back || mode == 2) {
      v->reverse = back;
      set_detune(v, 1.0);
      loop_set(v, ls, le, xf, mode);
      v->wrap_at = fixed(back ? target - 1.0 : target + 1.0);
      return;
    }
    v->reverse = 0;
    at = fixed(ls - prev);
  }
  set_detune(v, detune);
  v->tail.pos = v->rd.pos;
  v->tail_reverse = was;
  loop_set(v, ls, le, xf, mode);
  v->rd.pos = at;
  xfade_start(d, v, prev);
}

/* The reader has reached the end of a pass through the loop. Sampler's
 * zone takes its loops as its connections set them now. Released, a
 * release loop of its own (modes 1 and 2) takes over from the sustain
 * loop; a back-and-forth sustain loop that the release leaves is left at
 * its turn toward the sample's direction. */
static void loop_wrap(const le_sampler* d, le_smp_voice* v) {
  if (!vi(d, LE_SMP_LOOP_MODULATED)) {
    smp_region g;
    zone_region(d, v, &g);
    v->sl_start = g.sl_start;
    v->sl_end = g.sl_end;
    v->sl_fade = g.sl_fade;
    v->rl_start = g.rl_start;
    v->rl_end = g.end;
    v->rl_fade = g.rl_fade;
  }
  if (v->release_next || v->in_release) {
    loop_enter(d, v, v->rl_start, v->rl_end, v->rl_fade, v->rl_mode, v->in_release,
               detune_ratio(v->zone->z[LE_SMP_ZONE_RELEASE_DETUNE]));
    v->release_next = 0;
    v->in_release = 1;
    return;
  }
  loop_enter(d, v, v->sl_start, v->sl_end, v->sl_fade, v->sl_mode, 1,
             detune_ratio(v->zone->z[LE_SMP_ZONE_SUSTAIN_DETUNE]));
  if (v->leave_turning && v->reverse == v->backward) {
    set_detune(v, 1.0);
    v->loop = 0;
    v->stop_at = v->end_at;
    v->stop_fade = 0;
  }
}

/* A warped note one sample on. Its loop starts over at its end, as a new
 * note would (from the second time, the loop's crossfade earlier). Returns 1
 * when it has ended. */
static int warp_advance(le_sampler* d, le_smp_voice* v) {
  le_smp_stretch* s = &v->stretch;
  const le_smp_warp_clock c = warp_clock(d, v);
  const double over = s->now + c.beats - s->stop;
  if (over >= 0.0) {
    if (v->loop) {
      const double from = v->sl_start - v->warp_fade;
      v->warp_fade = v->loop_fade;
      warp_start(d, v, from);
      s->now += over;
      return 0;
    }
    if (v->stop_fade) steal_envelope(d, v);
    v->stop_fade = 0;
    const double end = le_smp_warp_beat(&v->zone->warp, (double)v->end_at / FRAC_ONE);
    if (end <= s->now + c.beats) return 1;
    s->stop = end;
    s->ended = 0;
  }
  le_smp_stretch_step(s, &v->zone->warp, &c);
  return 0;
}

/* One of a warped note's readers: between two frames, whatever the
 * Interpolation, but frame by frame when that is linear or none and the
 * rate a whole number: a hair short of a frame is on it. In Re-Pitch the
 * reader has no rate of its own. */
static void read_warp_reader(le_smp_voice* v, const le_smp_warp_reader* k, int32_t interpolation,
                             int stereo, float fm, float* l, float* r) {
  const int stepped = interpolation < 2 && k->inc != 0 && (uint32_t)k->inc == 0;
  read_frame(v, stepped ? k->pos + (1 << 16) : k->pos, stepped ? 0 : 1, stereo, fm, l, r);
}

/* A warped note's frame: its two readers, crossfading, at its segment's
 * level. */
static void read_warped(le_smp_voice* v, int32_t mode, int stereo, float fm, float* l, float* r) {
  const le_smp_stretch* s = &v->stretch;
  const float in = s->rd.gain * s->fade * s->env;
  read_warp_reader(v, &s->rd, mode, stereo, fm, l, r);
  *l = *l * in;
  *r = *r * in;
  if (s->fade_left > 0) {
    const float out = s->tail.gain * (1.0f - s->fade) * s->env;
    float tl, tr;
    read_warp_reader(v, &s->tail, mode, stereo, fm, &tl, &tr);
    *l = *l + tl * out;
    *r = *r + tr * out;
  }
}

/* The readers one sample on: the loop wraps (and starts its crossfade),
 * the overshoot carried; 1 ms before the sample's end the envelope's
 * steal fade starts, and at the end the voice ends. Returns 1 when it has
 * ended. */
static int voice_advance(le_sampler* d, le_smp_voice* v) {
  if (v->warped) return warp_advance(d, v);
  v->rd.pos += v->inc;
  if (v->detune_held && (v->reverse ? v->rd.pos <= v->detune_end : v->rd.pos >= v->detune_end)) {
    v->detune_held = 0;
    set_detune(v, 1.0);
  }
  if (v->xfade_left > 0) {
    v->tail.pos += v->tail_reverse == v->reverse ? v->inc : -v->inc;
    xfade_step(d, v);
  }
  if (v->loop && (v->reverse ? v->rd.pos <= v->wrap_at : v->rd.pos >= v->wrap_at)) {
    loop_wrap(d, v);
  }
  const int past = v->backward ? v->rd.pos <= v->stop_at : v->rd.pos >= v->stop_at;
  if (past) {
    if (!v->stop_fade) return 1;
    v->stop_fade = 0;
    v->stop_at = v->end_at;
    steal_envelope(d, v);
  }
  return 0;
}

/* Returns the sample its slot is free from (`frames` when that is the
 * next block's first), or -1 while it plays on. */
static int32_t render_voice(le_sampler* d, le_smp_voice* v, double* left, double* right,
                            int32_t frames) {
  const le_smp_zone* z = v->zone;
  const int32_t mode = vi(d, LE_SMP_INTERPOLATION);
  const int stereo = z->channels == 2;
  const int filter_on = vi(d, LE_SMP_FILTER_ON);
  const int oneshot = one_shot(d);
  const float ms = rate_ms(d);
  const le_env_par ap = env_par_at(d, LE_SMP_AMP_ENV);
  const int osc_on = vi(d, LE_SMP_OSC_ON);
  const int am = vi(d, LE_SMP_OSC_MODE) == 1;
  const le_env_par op = env_par_at(d, LE_SMP_OSC_ENV);
  const float* wave = osc_on ? le_operator_wave_table(vi(d, LE_SMP_OSC_TYPE)) : NULL;
  const float osc_vol = vf(d, LE_SMP_OSC_VOLUME);
  const int shaper_on = vi(d, LE_SMP_SHAPER_ON);
  const int32_t shaper_type = vi(d, LE_SMP_SHAPER_TYPE);
  const int shaper_after = shaper_on && filter_on && vi(d, LE_SMP_SHAPER_STRUCTURE) == 1;
  for (int32_t i = 0; i < frames; ++i) {
    int mod_due = 0;
    if (--v->tick <= 0) {
      v->tick = mod_step(d);
      voice_tick(d, v);
      mod_due = 1;
    }
    if (glide_tick(&v->glide)) voice_rate(d, v);
    /* the envelope's state for this sample */
    float env;
    if (oneshot) {
      env = (float)v->one.v;
    } else {
      if (le_env_due(&v->amp, &ap, ms, d->bpm, d->sample_rate)) {
        v->state = VOICE_FREE;
        return i;
      }
      env = v->amp.y;
    }
    /* the oscillator: the frames its frequency modulation moves the
     * readers by, or the gains its amplitude modulation sets */
    float fmk = 0.0f, gzl = v->zl, gzr = v->zr;
    if (osc_on) {
      le_env* oe = &v->osc_env;
      le_env_due(oe, &op, ms, d->bpm, d->sample_rate);
      const float e = oe->y;
      if (!am) {
        const float w = osc_read(wave, v, 0);
        fmk = ((w * e) * ((osc_vol * v->osc_vel) * v->osc_vm[0])) * v->fm_k;
      } else {
        const float wl = osc_read(wave, v, 0), wr = osc_read(wave, v, 1);
        const float vl = (v->osc_vm[0] * osc_vol) * v->osc_vel;
        const float vr = (v->osc_vm[1] * osc_vol) * v->osc_vel;
        gzl = fmaf(vl * -(wl + 1.0f), e, 1.0f) * v->zl;
        gzr = fmaf(vr * -(wr + 1.0f), e, 1.0f) * v->zr;
      }
      v->osc_vm[0] = v->osc_vm[0] + v->osc_dvm[0];
      v->osc_vm[1] = v->osc_vm[1] + v->osc_dvm[1];
      if (oe->state != LE_ENV_OFF) le_env_curve_tick(oe);
      le_env_step(oe);
    }
    /* the sample */
    float xl, xr;
    if (v->warped) read_warped(v, mode, stereo, fmk, &xl, &xr);
    else read_frame(v, v->rd.pos, mode, stereo, fmk, &xl, &xr);
    if (v->xfade_left > 0) {
      float tl, tr;
      read_frame(v, v->tail.pos, mode, stereo, fmk, &tl, &tr);
      xl = xl * v->xfade_ga + tl * v->xfade_gb;
      xr = xr * v->xfade_ga + tr * v->xfade_gb;
    }
    xl = xl * gzl;
    xr = xr * gzr;
    if (shaper_on && !shaper_after) {
      xl = shaper(shaper_type, v, 0, xl);
      xr = shaper(shaper_type, v, 1, xr);
    }
    if (filter_on) {
      /* a mono sample both channels hear alike is filtered once */
      const int same = !stereo && v->zl == v->zr && !osc_on && !shaper_on;
      xl = voice_filter(d, v, 0, xl);
      xr = same ? xl : voice_filter(d, v, 1, xr);
    }
    if (shaper_after) {
      /* the shaper takes the filter's output a sample late */
      const float fl = xl, fr = xr;
      xl = shaper(shaper_type, v, 0, v->sh_z[0]);
      xr = shaper(shaper_type, v, 1, v->sh_z[1]);
      v->sh_z[0] = fl;
      v->sh_z[1] = fr;
    }
    xl = xl * env;
    xr = xr * env;
    const float gl = v->gl, gr = v->gr;
    v->gl = gl + v->dgl;
    v->gr = gr + v->dgr;
    left[i] = left[i] + (double)(xl * gl);
    right[i] = right[i] + (double)(xr * gr);
    /* the envelope and the readers one sample on */
    if (oneshot) {
      le_smp_oneshot* o = &v->one;
      o->v = o->v + o->inc;
      if (o->timer > 0 && --o->timer == 0 && (o->state == ONE_FADE_IN || o->state == ONE_HOLD)) {
        one_fade(o, ONE_FADE_OUT, o->fade_out);
      }
      if (o->left > 0 && --o->left == 0) {
        if (o->state == ONE_FADE_IN) {
          o->state = ONE_HOLD;
          o->v = 1.0;
          o->inc = 0.0;
        } else {
          /* the fade's last sample: the slot is free from the next */
          v->state = VOICE_FREE;
          return i + 1;
        }
      }
    } else {
      amp_next(&v->amp);
      le_env_step(&v->amp);
    }
    if (voice_advance(d, v)) {
      v->state = VOICE_FREE;
      return i + 1;
    }
    /* after the tick's sample: the rate and the cutoff it set, from the
     * next sample */
    if (mod_due) {
      voice_rate(d, v);
      if (filter_on) voice_filter_tick(d, v);
    }
  }
  return -1;
}

int32_t le_sampler_init(le_sampler* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  tables_ensure();
  memset(d, 0, offsetof(le_sampler, live));
  d->sample_rate = sample_rate;
  d->bpm = 120.0f;
  d->voice_limit = LE_SMP_VOICE_SLOTS;
  /* TODO: the random pan's first seed */
  d->rng = 0x2545f491u;
  for (int32_t p = 0; p < LE_SAMPLER_PARAMS; ++p) d->values[p] = param_def(p).def;
  return 0;
}

void le_sampler_set_values(le_sampler* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t p = 0; p < LE_SAMPLER_PARAMS; ++p) d->values[p] = le_sampler_clamp(p, values[p]);
}

void le_sampler_render(le_sampler* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  le_sampler_take_samples(d);
  double accl[256], accr[256];
  int32_t done = 0;
  while (done < frames) {
    int32_t n = frames - done;
    if (n > 256) n = 256;
    memset(accl, 0, sizeof(double) * (size_t)n);
    memset(accr, 0, sizeof(double) * (size_t)n);
    for (int32_t i = 0; i < n; ++i) glide_tick(&d->gkey);
    /* a slot freed after the last block's last sample takes a waiting
     * note at this block's first */
    if (d->freed_at_end && d->queue_n > 0) dequeue(d, 0);
    d->freed_at_end = 0;
    /* a voice that ends frees its slot for a waiting note, which starts
     * at that sample */
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) d->voices[i].drawn = 0;
    for (int again = 1; again;) {
      again = 0;
      for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
        le_smp_voice* v = &d->voices[i];
        if (v->state == VOICE_FREE || v->drawn) continue;
        v->drawn = 1;
        const int32_t from = v->from;
        v->from = 0;
        const int32_t e = render_voice(d, v, accl + from, accr + from, n - from);
        if (e == n - from) d->freed_at_end = 1;
        if (e >= 0 && from + e < n && d->queue_n > 0) {
          dequeue(d, from + e);
          again = 1;
        }
      }
    }
    for (int32_t i = 0; i < n; ++i) {
      left[done + i] = (float)accl[i];
      right[done + i] = (float)accr[i];
    }
    d->lfo_free += (double)lfo_base_hz(d, LE_SMP_LFO_TYPE) * (double)n / (double)d->sample_rate;
    if (d->lfo_free >= 1.0) d->lfo_free -= floor(d->lfo_free);
    for (int32_t i = 0; i < 2; ++i) {
      const int32_t base = aux_base(i) + LE_SMP_AUX_LFO_TYPE;
      d->aux_free[i] += (double)lfo_base_hz(d, base) * (double)n / (double)d->sample_rate;
      if (d->aux_free[i] >= 1.0) d->aux_free[i] -= floor(d->aux_free[i]);
    }
    d->clock += (double)n;
    done += n;
  }
}
