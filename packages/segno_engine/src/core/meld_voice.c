/*
 * meld_voice.c — the Meld device (meld_voice.h).
 *
 * Matches Live 12.2.7's Meld, checked by nulling against Live's renders;
 * values marked "fit" were set against Live renders, [measured] ones were
 * measured from renders.
 */
#include "meld_voice.h"

#include <math.h>
#include <stddef.h>
#include <string.h>

#include "le_math.h"
#include "meld_dsp.h"
#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

#define MV_PI 3.14159265358979323846f

/* The device Volume: a linear gain 0..10^0.3 (+6 dB) read through a knob
 * position at a power of 2.5; a new device holds 10^-0.3 (-6 dB). */
#define MV_VOLUME_MAX 1.99526238f
#define MV_VOLUME_DEFAULT 0.501187205f
#define MV_VOLUME_POWER 2.5f

/* Filter Freq: 20 to 20480 Hz on a log2 knob; a new device holds 20480 */
#define MV_FILTER_MIN 20.0f
#define MV_FILTER_MAX 20480.0f


enum { LOOP_NONE = 0, LOOP_TRIGGER, LOOP_LOOP, LOOP_AD };

/* The matrix targets and sources, in the stored order. */
enum {
  T_DETUNE = 0, T_PITCH, T_PITCH_QUANT, T_OSC_M1, T_OSC_M2, T_FILTER_FREQ, T_FILTER_M1,
  T_FILTER_M2, T_LFO1_RATE, T_LFO1_M1, T_LFO1_M2, T_LFO1_FX1, T_LFO1_FX2, T_LFO2_RATE,
  T_AMP_ATTACK, T_AMP_DECAY, T_AMP_RELEASE, T_AMP_SUSTAIN, T_MOD_ATTACK, T_MOD_DECAY,
  T_MOD_RELEASE, T_MOD_SUSTAIN, T_TONE, T_PAN, T_VOLUME
};
enum {
  S_AMP_A = 0, S_MOD_A, S_LFO1_A, S_LFO1FX_A, S_LFO2_A, S_AMP_B, S_MOD_B, S_LFO1_B, S_LFO1FX_B,
  S_LFO2_B, S_VELOCITY, S_NOTE, S_BEND, S_NOTE_BEND, S_PRESSURE, S_SLIDE, S_MOD_WHEEL, S_RANDOM,
  S_SPREAD
};

/* ---- parameters ---- */

typedef struct mv_param_def {
  float def, lo, hi;
  int step;
} mv_param_def;

static mv_param_def engine_field(int32_t e, int32_t f) {
  switch (f) {
    case LE_MELD_E_ON: return (mv_param_def){e == 0 ? 1.0f : 0.0f, 0.0f, 1.0f, 1};
    case LE_MELD_E_OSC_TYPE: return (mv_param_def){0.0f, 0.0f, 24.0f, 1};
    case LE_MELD_E_KEYTRACK: return (mv_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_MELD_E_TRANSPOSE: return (mv_param_def){0.0f, -12.0f, 12.0f, 1};
    case LE_MELD_E_SCALE_DEGREES: return (mv_param_def){0.0f, -48.0f, 48.0f, 1};
    case LE_MELD_E_OCTAVES: return (mv_param_def){0.0f, -3.0f, 3.0f, 1};
    case LE_MELD_E_DETUNE: return (mv_param_def){0.0f, -0.5f, 0.5f, 0};
    case LE_MELD_E_OSC_USE_SCALE:
    case LE_MELD_E_RESET_OFFSET:
    case LE_MELD_E_FILTER_ON:
    case LE_MELD_E_FILTER_USE_SCALE:
    case LE_MELD_E_LFO1_SYNC:
    case LE_MELD_E_LFO2_SYNC:
    case LE_MELD_E_LFO2_RETRIGGER:
      return (mv_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_MELD_E_RESET:
    case LE_MELD_E_LFO1_RETRIGGER:
      return (mv_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_MELD_E_FILTER_TYPE: return (mv_param_def){0.0f, 0.0f, 16.0f, 1};
    case LE_MELD_E_FILTER_FREQ: return (mv_param_def){20480.0f, 20.0f, 20480.0f, 0};
    case LE_MELD_E_LFO1_TYPE: return (mv_param_def){0.0f, 0.0f, 5.0f, 1};
    /* [Live] Core Library/Defaults/Instruments/Meld.adv: LFO 1 at 1 Hz,
     * LFO 2 at 6 Hz */
    case LE_MELD_E_LFO1_RATE: return (mv_param_def){1.0f, 0.01f, 200.0f, 0};
    case LE_MELD_E_LFO2_RATE: return (mv_param_def){6.0f, 0.01f, 200.0f, 0};
    case LE_MELD_E_LFO1_SYNCED_RATE: return (mv_param_def){15.0f, 0.0f, 21.0f, 1};
    case LE_MELD_E_LFO2_SYNCED_RATE: return (mv_param_def){12.0f, 0.0f, 21.0f, 1};
    case LE_MELD_E_LFO1_PHASE:
    case LE_MELD_E_LFO2_PHASE:
      return (mv_param_def){0.0f, 0.0f, 360.0f, 0};
    case LE_MELD_E_LFO1_FX1_TYPE: return (mv_param_def){2.0f, 0.0f, 18.0f, 1};
    case LE_MELD_E_LFO1_FX2_TYPE: return (mv_param_def){11.0f, 0.0f, 18.0f, 1};
    case LE_MELD_E_LFO2_WAVE: return (mv_param_def){0.0f, 0.0f, 5.0f, 1};
    case LE_MELD_E_AMP_ATTACK:
    case LE_MELD_E_MOD_ATTACK:
      return (mv_param_def){0.001f, 0.0f, 40.0f, 0};
    case LE_MELD_E_AMP_DECAY:
    case LE_MELD_E_MOD_DECAY:
      return (mv_param_def){0.6f, 0.0015f, 40.0f, 0};
    case LE_MELD_E_AMP_RELEASE: return (mv_param_def){0.6f, 0.0015f, 40.0f, 0};
    case LE_MELD_E_MOD_RELEASE: return (mv_param_def){0.05f, 0.0015f, 40.0f, 0};
    case LE_MELD_E_AMP_ATTACK_SLOPE:
    case LE_MELD_E_MOD_ATTACK_SLOPE:
      return (mv_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_MELD_E_AMP_DECAY_SLOPE:
    case LE_MELD_E_AMP_RELEASE_SLOPE:
    case LE_MELD_E_MOD_DECAY_SLOPE:
    case LE_MELD_E_MOD_RELEASE_SLOPE:
      return (mv_param_def){0.5f, -1.0f, 1.0f, 0};
    case LE_MELD_E_AMP_SUSTAIN:
    case LE_MELD_E_MOD_PEAK:
      return (mv_param_def){1.0f, 0.0f, 1.0f, 0};
    case LE_MELD_E_AMP_LOOP:
    case LE_MELD_E_MOD_LOOP:
      return (mv_param_def){0.0f, 0.0f, 3.0f, 1};
    case LE_MELD_E_TONE:
    case LE_MELD_E_PAN:
      return (mv_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_MELD_E_VOLUME: return (mv_param_def){0.0f, -50.0f, 24.0f, 0};
    case LE_MELD_E_GLIDE_MODE: return (mv_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_MELD_E_GLIDE_TIME: return (mv_param_def){0.0f, 0.0f, 20.0f, 0};
    default: return (mv_param_def){0.0f, 0.0f, 1.0f, 0}; /* macros, levels */
  }
}

static mv_param_def param_def(int32_t p) {
  if (p < LE_MELD_DRIVE) return engine_field(p / LE_MELD_ENGINE_FIELDS, p % LE_MELD_ENGINE_FIELDS);
  if (p >= LE_MELD_MOD) return (mv_param_def){0.0f, -1.0f, 1.0f, 0};
  switch (p) {
    case LE_MELD_LIMITER: return (mv_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_MELD_LINK_ENVELOPES:
    case LE_MELD_LEGACY_LOOP:
    case LE_MELD_USE_SCALE:
      return (mv_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_MELD_ENGINE_B_DELAY: return (mv_param_def){0.0f, 0.0f, 10.0f, 0};
    case LE_MELD_MONO_POLY: return (mv_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_MELD_POLY_VOICES: return (mv_param_def){5.0f, 0.0f, 6.0f, 1};
    case LE_MELD_UNISON: return (mv_param_def){0.0f, 0.0f, 2.0f, 1};
    case LE_MELD_MONO_LEGATO: return (mv_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_MELD_VOLUME: return (mv_param_def){1.0f, 0.0f, MV_VOLUME_MAX, 0};
    default: return (mv_param_def){0.0f, 0.0f, 1.0f, 0}; /* drive, spread */
  }
}

float le_meld_default(int32_t param) {
  if (param < 0 || param >= LE_MELD_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_meld_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_MELD_PARAMS) return 0.0f;
  const mv_param_def p = param_def(param);
  if (value != value) return p.def;
  if (value < p.lo) value = p.lo;
  if (value > p.hi) value = p.hi;
  return p.step ? floorf(value + 0.5f) : value;
}

static float vf(const le_meld* d, int32_t p) { return d->values[p]; }
static int32_t vi(const le_meld* d, int32_t p) { return (int32_t)d->values[p]; }
static float ef(const le_meld* d, int32_t e, int32_t f) { return d->values[LE_MELD_ENGINE(e, f)]; }
static int32_t ei(const le_meld* d, int32_t e, int32_t f) {
  return (int32_t)d->values[LE_MELD_ENGINE(e, f)];
}

/* An envelope field of engine e: engine A's when Link Envelopes is on. */
static float envf(const le_meld* d, int32_t e, int32_t f) {
  return ef(d, vi(d, LE_MELD_LINK_ENVELOPES) ? 0 : e, f);
}

static float clampf(float x, float lo, float hi) { return x < lo ? lo : x > hi ? hi : x; }

/* The copy's two-word xorshift (shifts 10, 13, 10): its float fills the
 * mantissa of [2, 4) and subtracts 3, giving [-1, 1). */
static uint32_t xs2_next(uint32_t* x, uint32_t* y) {
  const uint32_t t = *x ^ (*x << 10);
  *x = *y;
  *y = (*y >> 10) ^ (t >> 13) ^ *y ^ t;
  return *y;
}
static float xs2_bipolar(uint32_t* x, uint32_t* y) {
  const uint32_t bits = 0x40000000u | (xs2_next(x, y) >> 9);
  float f;
  memcpy(&f, &bits, sizeof(f));
  return f + -3.0f;
}

static void release_sustained(le_meld* d);

static void build_routes(le_meld* d) {
  for (int32_t e = 0; e < 2; ++e) {
    int32_t n = 0;
    for (int32_t t = 0; t < LE_MELD_MOD_TARGETS; ++t) {
      for (int32_t s = 0; s < LE_MELD_MOD_SOURCES; ++s) {
        const float a = vf(d, LE_MELD_MOD_AMOUNT(e, t, s));
        if (a != 0.0f) d->routes[e][n++] = (le_meld_route){(int16_t)t, (int16_t)s, a};
      }
    }
    d->route_n[e] = n;
  }
}

static void lfo1_init(le_meld_lfo1* l, float ctl);
static void lfo2_init(le_meld_lfo2* l, float ctl);
static void lfo_load(le_meld* d);
static float env_knob(float seconds, int attack);
static float filter_pos(float hz);
static float knob_pos(float v, float min, float range, float e);
static float knob_value(float p, float min, float range, float e);
static const float kEnvTimeDefault[3];

int32_t le_meld_init(le_meld* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  le_meld_osc_tables();
  le_meld_filter_tables();
  /* everything but the Noise Loop buffers, which are filled on first use */
  memset(d, 0, offsetof(le_meld, loops));
  le_meld_nl_fill_build(&d->nl_fill, (float)sample_rate);
  d->sample_rate = sample_rate;
  d->bpm = 120.0f;
  d->voice_limit = LE_MELD_VOICE_SLOTS * LE_MELD_COPIES;
  d->current = -1;
  for (int32_t p = 0; p < LE_MELD_PARAMS; ++p) d->values[p] = param_def(p).def;
  /* the controller smoothers' lengths: 10 and 20 ms in control ticks */
  d->mod_wheel_len = (int32_t)((float)sample_rate * 0.00999999978f * 0.0625f);
  d->pressure_len = (int32_t)((float)sample_rate * 0.0199999996f * 0.0625f);
  d->vol_pos = knob_pos(MV_VOLUME_DEFAULT, 0.0f, MV_VOLUME_MAX, MV_VOLUME_POWER);
  d->vol_gain = MV_VOLUME_DEFAULT;
  d->mono_poly = vi(d, LE_MELD_MONO_POLY);
  d->poly_voices = vi(d, LE_MELD_POLY_VOICES);
  const float rate = (float)sample_rate;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    le_meld_voice* v = &d->voices[i];
    /* a new slot: no gain (free), no quiet count yet, a 10 ms quiet
     * count and a 1 ms steal fade */
    v->born = -1;
    v->copies = 1;
    v->gain = 1.0f;
    v->quiet = UINT64_MAX;
    v->quiet_need = (uint64_t)(rate * 0.00999999978f);
    v->fade_len = (uint64_t)(rate * 0.00100000005f);
    for (int32_t c = 0; c < LE_MELD_COPIES; ++c) {
      le_meld_copy* cp = &d->voices[i].c[c];
      /* Live's Meld seeds the copy's generator differently every time,
       * so no seed reproduces its values; these are Segno's [Segno] */
      const uint32_t seed = 0x9e3779b9u ^ (uint32_t)((i * LE_MELD_COPIES + c + 1) * 2654435761u);
      cp->rx = seed;
      cp->ry = seed * 0x85ebca6bu + 0x2545f491u;
      for (int32_t e = 0; e < 2; ++e) {
        le_meld_osc_init(&cp->e[e].osc, rate, seed ^ (uint32_t)(e + 1) * 0x85ebca6bu,
                         d->loops[i][c][e], &d->nl_fill);
        lfo1_init(&cp->e[e].lfo1, rate * 0.0625f);
        lfo2_init(&cp->e[e].lfo2, rate * 0.0625f);
        cp->e[e].det_ratio = cp->e[e].pm_ratio = 1.0f;
        cp->e[e].ff_pos = filter_pos(MV_FILTER_MAX);
        cp->e[e].ff_hz = MV_FILTER_MAX;
        for (int32_t t = 0; t < 3; ++t) {
          cp->e[e].amp_tpos[t] = cp->e[e].mod_tpos[t] = env_knob(kEnvTimeDefault[t], t == 0);
          cp->e[e].amp_tval[t] = cp->e[e].mod_tval[t] = kEnvTimeDefault[t];
        }
        /* a new engine: both envelopes idle */
        cp->e[e].amp.stage = cp->e[e].mod.stage = 6; /* ENV_IDLE */
        le_meld_filter_init(&cp->e[e].filter, rate);
      }
      le_meld_mix_init(&cp->mix, rate);
    }
  }
  build_routes(d);
  lfo_load(d);
  return 0;
}

void le_meld_set_values(le_meld* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t p = 0; p < LE_MELD_PARAMS; ++p) d->values[p] = le_meld_clamp(p, values[p]);
  build_routes(d);
  lfo_load(d);
  /* a new voice count lets go of the voices only the pedal holds */
  if (vi(d, LE_MELD_MONO_POLY) != d->mono_poly || vi(d, LE_MELD_POLY_VOICES) != d->poly_voices) {
    d->mono_poly = vi(d, LE_MELD_MONO_POLY);
    d->poly_voices = vi(d, LE_MELD_POLY_VOICES);
    release_sustained(d);
  }
}

static double lfo_beats(const le_meld* d);
static void lfo_retempo(le_meld* d);

/* A new tempo: the beat clock keeps its position and runs on at the new
 * tempo, and every copy's LFOs take their rates again, a Tempo LFO that
 * does not retrigger its phase from the clock too. */
void le_meld_set_tempo(le_meld* d, float bpm) {
  if (d == NULL || !(bpm > 0.0f) || bpm == d->bpm) return;
  d->beat_at = lfo_beats(d);
  d->beat_from = d->now;
  d->bpm = bpm;
  lfo_retempo(d);
}

/* ---- envelopes ---- */

/* The envelope, shared by the Amp (ticked every sample) and the Mod
 * envelope (every control tick). A stage moves x from 0 to 1 in
 * n = max(1, trunc(time x rate)) steps, x = 1 - left x step; the output is
 * start + delta x c(x) with c(x) = (2^(k x log2 e) - 1) / (2^(k log2 e) -
 * 1), k = -7.5 x slope (straight when |k| <= 0.001). A step outputs the
 * curve at the position before it moves, and on the step that ends a
 * stage the next stage is entered after that output. */
enum {
  ENV_DELAY = 0, ENV_ATTACK, ENV_DECAY, ENV_SUSTAIN, ENV_RELEASE, ENV_TAIL, ENV_IDLE
};

/* One envelope's settings: times in seconds, the steps per second, slopes,
 * levels and loop mode. */
typedef struct env_def {
  float time[3]; /* attack, decay, release */
  float rate;
  float slope[3];
  float initial, peak, sustain, final;
  int32_t loop;
  int mod;     /* the Mod envelope: loops hold through note-off */
  int legacy;  /* LegacyEnvLoopBehaviour */
} env_def;

static float env_curve(const le_meld_env* e, float x) {
  if (e->k == 0.0f) return x;
  return (mm_exp2(x * e->k * 1.44269502f) + -1.0f) * e->norm;
}

/* Enters a ramp from `start` to `target` over `seconds`. */
static void env_ramp(le_meld_env* e, float start, float target, float seconds, float rate,
                     float slope) {
  const float steps = seconds * rate;
  uint32_t n = steps > 0.0f ? (uint32_t)steps : 0u;
  if (n == 0) n = 1;
  e->x = 0.0f;
  e->step = 1.0f / (float)n;
  e->left = (int32_t)n;
  float k = slope * -7.5f;
  if (!(fabsf(k) > 0.00100000005f)) k = 0.0f;
  e->k = k;
  e->norm = k != 0.0f ? 1.0f / (mm_exp2(k * 1.44269502f) + -1.0f) : 0.0f;
  e->start = start;
  e->delta = target - start;
}

static void env_enter(le_meld_env* e, int32_t stage, const env_def* p) {
  const int32_t prev = e->stage;
  const int restart = (p->loop == LOOP_LOOP && prev == ENV_TAIL) ||
                      (p->loop == LOOP_AD && prev == ENV_DECAY);
  e->stage = stage;
  switch (stage) {
    case ENV_DELAY:
      env_ramp(e, p->initial, p->initial, 0.0f, p->rate, 0.0f);
      e->y = p->initial;
      break;
    case ENV_ATTACK:
      env_ramp(e, restart || prev == ENV_IDLE ? p->initial : e->y, p->peak, p->time[0], p->rate,
               p->slope[0]);
      if (restart || prev == ENV_IDLE) {
        /* an attack from idle (a note start) or a loop's restart starts at
         * the initial level and takes no step */
        e->y = p->initial;
      } else {
        /* the entry takes the stage's first step */
        if (e->left != 0) {
          e->left--;
          e->x = fmaf(-(float)e->left, e->step, 1.0f);
        }
        e->y = fmaf(e->delta, env_curve(e, 0.0f), e->start);
      }
      break;
    case ENV_DECAY:
      env_ramp(e, p->peak, p->sustain, p->time[1], p->rate, p->slope[1]);
      break;
    case ENV_SUSTAIN:
      env_ramp(e, p->sustain, p->sustain, 0.0f, p->rate, 0.0f);
      break;
    case ENV_RELEASE:
      env_ramp(e, e->y, p->final, p->time[2], p->rate, p->slope[2]);
      /* the release's entry takes its first step */
      if (e->left != 0) {
        e->left--;
        e->x = fmaf(-(float)e->left, e->step, 1.0f);
      }
      break;
    case ENV_TAIL:
      env_ramp(e, p->sustain, p->final, p->time[2], p->rate, p->slope[2]);
      break;
    default:
      env_ramp(e, p->final, p->final, 0.0f, p->rate, 0.0f);
      break;
  }
}

/* The stage after the decay, by loop mode (None, Trigger, Loop, AD Loop). */
static int32_t env_after_decay(int32_t loop) {
  static const int32_t next[4] = {ENV_SUSTAIN, ENV_TAIL, ENV_TAIL, ENV_ATTACK};
  return loop >= 0 && loop < 4 ? next[loop] : ENV_RELEASE;
}

/* A note start: from idle, into the first stage with a length. */
static void env_start(le_meld_env* e, const env_def* p) {
  e->y = 0.0f;
  env_enter(e, ENV_IDLE, p);
  if (p->time[0] > 0.0f) {
    env_enter(e, ENV_ATTACK, p);
  } else if (p->time[1] > 0.0f) {
    env_enter(e, ENV_DECAY, p);
  } else {
    env_enter(e, env_after_decay(p->loop), p);
  }
}

static void env_release(le_meld_env* e, const env_def* p) {
  if (p->loop == LOOP_TRIGGER || e->stage == ENV_IDLE) return;
  if (p->mod && !p->legacy && (p->loop == LOOP_LOOP || p->loop == LOOP_AD)) return;
  env_enter(e, ENV_RELEASE, p);
}

/* One step: the output into `y`, and whether the stage ends with it, for
 * env_end to enter the next one. */
static int env_run(le_meld_env* e, float* y) {
  const float x = e->x;
  if (e->left != 0) {
    e->left--;
    e->x = fmaf(-(float)e->left, e->step, 1.0f);
  }
  *y = e->delta == 0.0f ? e->start : fmaf(e->delta, env_curve(e, x), e->start);
  return e->left == 0 && e->stage != ENV_SUSTAIN && e->stage != ENV_IDLE;
}

static void env_end(le_meld_env* e, const env_def* p) {
  switch (e->stage) {
    case ENV_DELAY: env_enter(e, ENV_ATTACK, p); break;
    case ENV_ATTACK: env_enter(e, ENV_DECAY, p); break;
    case ENV_DECAY: env_enter(e, env_after_decay(p->loop), p); break;
    case ENV_RELEASE: env_enter(e, ENV_IDLE, p); break;
    case ENV_TAIL:
      if (p->loop == LOOP_AD) {
        env_enter(e, ENV_ATTACK, p);
      } else if (p->loop == LOOP_LOOP) {
        env_enter(e, p->time[0] > 0.0f ? ENV_ATTACK : p->time[1] > 0.0f ? ENV_DECAY : ENV_TAIL, p);
      } else {
        env_enter(e, ENV_IDLE, p);
      }
      break;
    default: break;
  }
}


/* A parameter's knob position: Live's Meld keeps each parameter as a
 * position p = ((v - min) / range)^(1/e) in [0, 1] and the voice reads the
 * value back as min + range p^e; the matrix's sum moves the position.
 * Attack 0..40 s, e = 4; Decay and Release 0.0015..40 s, e = 4; Amp
 * Sustain e = 2. */
static float clamp01(float x) { return x < 0.0f ? 0.0f : fminf(x, 1.0f); }

static float knob_pos(float v, float min, float range, float e) {
  return clamp01(le_powf((v - min) / range, 1.0f / e));
}

static float knob_value(float p, float min, float range, float e) {
  return fmaf(le_powf(p, e), range, min);
}

#define MV_ATTACK_MIN 0.0f
#define MV_ATTACK_RANGE 40.0f
#define MV_TIME_MIN 0.00150000001f
#define MV_TIME_RANGE 39.9985008f

/* The times' defaults, attack 0, decay 0.6 and release 0.05, shared by
 * the Amp and the Mod envelopes. */
static const float kEnvTimeDefault[3] = {0.0f, 0.600000024f, 0.0500000007f};

static float env_knob(float seconds, int attack) {
  return knob_pos(seconds, attack ? MV_ATTACK_MIN : MV_TIME_MIN,
                  attack ? MV_ATTACK_RANGE : MV_TIME_RANGE, 4.0f);
}

/* An envelope time in seconds as the voice reads it: the knob position
 * plus the matrix's sum, held to 0..1, back to seconds. The voice keeps
 * the last position it took and the seconds it made, and recomputes them
 * only when the position changes: a voice starts at its default, so a
 * preset time whose position rounds to the default's (0.6 stored as
 * 0.5999999642) plays as the default (0.6, a 28800-sample decay at
 * 48 kHz, where the preset's value would give 28799). Each tick: position
 * + mod, clamped, compared with the last position, then
 * fmaf(pow(p, e), range, min) [measured: woozy-b, tr-key-ups, p-woozy-bass
 * -108..-114 to -137 dB] */
static float env_time(float* pos, float* val, float seconds, float sum, int attack) {
  const float min = attack ? MV_ATTACK_MIN : MV_TIME_MIN;
  const float range = attack ? MV_ATTACK_RANGE : MV_TIME_RANGE;
  const float p = clamp01(knob_pos(seconds, min, range, 4.0f) + sum);
  if (p != *pos) {
    *pos = p;
    *val = knob_value(p, min, range, 4.0f);
  }
  return *val;
}


/* The Amp Sustain as the voice reads it: its knob position (a square law,
 * e = 2) times the matrix's product, squared back. Both powers go through
 * le_powf, not sqrtf and p * p: those differ from powf in the last place
 * on some inputs, and the renders of chords whose sustain the matrix
 * scales match Live's sample for sample only with powf. */
static float amp_sustain(float level, float prod) {
  return fmaf(le_powf(clamp01(knob_pos(level, 0.0f, 1.0f, 2.0f) * prod), 2.0f), 1.0f, 0.0f);
}



/* ---- LFO 1 and LFO 2 ---- */

/* Both LFOs run once per control tick (the sample rate / 16), in float:
 * the accumulator steps by rate / control rate and wraps by one
 * subtraction; the phase the shapes see is the accumulator before the
 * step plus the phase offset, wrapped the same way. */
static float lfo_wrap(float x) { return x >= 1.0f ? x - 1.0f : x; }

/* The LFOs' random generator (LFO 2, Wander, Pulsate): two words; each
 * draw makes a new word from both and shifts them along. */
static uint32_t lfo_draw(uint32_t s[2]) {
  const uint32_t t = s[0] ^ (s[0] << 10);
  const uint32_t n = (s[1] >> 10) ^ (t >> 13) ^ s[1] ^ t;
  s[0] = s[1];
  s[1] = n;
  return n;
}

/* A draw as a value in [-1, 1): its top 23 bits as the mantissa of a
 * float in [2, 4), less 3. */
static float lfo_draw_value(uint32_t n) {
  const uint32_t u = 0x40000000u | (n >> 9);
  float f;
  memcpy(&f, &u, sizeof(f));
  return f - 3.0f;
}

/* The seeds. Live's Meld starts every generator with the same words, and
 * Wander and Pulsate put them back at each retriggered note, so their
 * draws repeat on every note and in every instance; LFO 2's are set once,
 * when the voice is built, and run on from note to note. */
#define LFO_SEED0 0xffffffffu
#define LFO_SEED_WANDER 0x003f28e2u
#define LFO_SEED_PULSATE 0x003f2a7eu
#define LFO_SEED_LFO2 0x934cc963u

/* A float to a count of ticks as the arm64 conversion does it: truncated,
 * negative and NaN to 0, too large to the largest count. */
static uint64_t lfo_count(float x) {
  if (!(x > 0.0f)) return 0;
  return x >= 18446744073709551616.0f ? UINT64_MAX : (uint64_t)x;
}

/* The fast power both LFOs' curves use: x^p as 2^(p log2 x), x first held
 * at 1e-6 or more. */
static float lfo_pow(float x, float p) { return mm_pow(fmaxf(x, 1e-6f), p); }

/* Generators, in Live's order: Alternate, Basic Shapes, Euclid, Pulsate,
 * Ramp, Wander. The preset's order (Basic Shapes, Ramp, Wander,
 * Alternate, Euclid, Pulsate) maps to it by kGenFromUser. */
enum { GEN_ALTERNATE = 0, GEN_BASIC, GEN_EUCLID, GEN_PULSATE, GEN_RAMP, GEN_WANDER };
static const int32_t kGenFromUser[6] = {GEN_BASIC, GEN_RAMP,   GEN_WANDER,
                                        GEN_ALTERNATE, GEN_EUCLID, GEN_PULSATE};

/* Basic Shapes' four shapes of the phase p: sine, triangle, saw and
 * square. The sine and the triangle are folded: their value times the
 * drive, a quarter of it taken as a phase of the sine, crossfaded with the
 * clean shape by Fold. */
static float basic_shape(const le_meld_lfo1_gen* g, int32_t k, float p) {
  if (k <= 1) {
    const float tri = 1.0f - fabsf(2.0f - fabsf(fmaf(p, 4.0f, -3.0f)));
    const float y = k == 0 ? mm_sin(p) : tri;
    const float s = g->bs_drive * y * 0.25f;
    const float folded = mm_sin(s - floorf(s));
    return fmaf(1.0f - g->bs_fold, y, g->bs_fold * folded);
  }
  if (k == 2) {
    const float w = fmaf(g->bs_fold, -0.5f, 1.0f);
    const float slope = 2.0f / w;
    return p < w ? fmaf(slope, p, -1.0f) : fmaf(slope, p + -1.0f, 1.0f);
  }
  return p < g->bs_width ? 1.0f : -1.0f;
}

/* Euclid's pattern: k = floor(1 + (n - 1) Macro 2) pulses, at most n - 1,
 * spread over n steps by Bjorklund's grouping: the steps start as one run
 * (k ones, then zeros); while the remainder r allows, every run is cut
 * after its first w - r steps (w the first run's length) and the cut-off
 * tails follow the heads; the pattern is read across the runs, column by
 * column. r is k, or w mod k once w / k < 2; the grouping stops at
 * r < 2. */
static void euclid_build(le_meld_lfo1_gen* g) {
  const int32_t n = g->eu_steps;
  int32_t k = (int32_t)floorf((1.0f - g->eu_fill) + g->eu_fill * (float)n);
  if (k > n - 1) k = n - 1;
  int32_t base[16];
  for (int32_t i = 0; i < n; ++i) base[i] = i < k ? 1 : 0;
  int32_t at[16] = {0}, len[16] = {n}, runs = 1;
  int32_t r = k;
  for (;;) {
    const int32_t w = len[0];
    const int32_t q = r != 0 ? w / r : 0;
    if (q < 2) r = w - q * r;
    if (r < 2) break;
    const int32_t cut = w - r;
    int32_t nat[16], nlen[16], m = 0;
    for (int32_t i = 0; i < runs && m < 16; ++i) {
      nat[m] = at[i];
      nlen[m++] = len[i] < cut ? len[i] : cut;
    }
    for (int32_t i = 0; i < runs && m < 16; ++i) {
      if (len[i] > cut) {
        nat[m] = at[i] + cut;
        nlen[m++] = len[i] - cut;
      }
    }
    memcpy(at, nat, sizeof(at));
    memcpy(len, nlen, sizeof(len));
    runs = m;
  }
  int32_t out = 0;
  for (int32_t c = 0; c < len[0]; ++c) {
    for (int32_t i = 0; i < runs; ++i) {
      if (c < len[i] && out < 16) g->eu_pattern[out++] = base[at[i] + c];
    }
  }
  g->eu_len = out;
}

/* A generator as Live's Meld starts it. */
static void gen_init(le_meld_lfo1_gen* g) {
  memset(g, 0, sizeof(*g));
  g->bs_fold = g->bs_drive = g->bs_width = 1.0f;
  g->eu_fill = 0.5f;
  g->eu_steps = 16;
  g->eu_step = -1;
  g->eu_len = 16;
  g->eu_last = 1.0f;
  g->pu_sync = 1;
  g->pu_rng[0] = LFO_SEED0;
  g->pu_rng[1] = LFO_SEED_PULSATE;
  g->wa_rng[0] = LFO_SEED0;
  g->wa_rng[1] = LFO_SEED_WANDER;
  g->wa_last = 1.0f;
}

/* Reset (a retriggered note): Euclid, Pulsate and Wander reset; the
 * others keep their state */
static void gen_reset(le_meld_lfo1_gen* g, int32_t type) {
  switch (type) {
    case GEN_EUCLID:
      g->eu_step = -1;
      g->eu_last = 1.0f;
      break;
    case GEN_PULSATE:
      g->pu_rng[0] = LFO_SEED0;
      g->pu_rng[1] = LFO_SEED_PULSATE;
      g->pu_count = 0;
      g->pu_height = 0.0f;
      g->pu_last = 0.0f;
      g->pu_sync = 1;
      break;
    case GEN_WANDER:
      g->wa_rng[0] = LFO_SEED0;
      g->wa_rng[1] = LFO_SEED_WANDER;
      g->wa_to = g->wa_walk = 0.0f;
      g->wa_last = 1.0f;
      g->wa_from = 0.0f;
      break;
    default:
      break;
  }
}

/* The rate: Pulsate counts its pulse in ticks. */
static void gen_set_rate(le_meld_lfo1_gen* g, int32_t type, float hz, float ctl) {
  if (type == GEN_PULSATE) g->pu_step = hz / ctl;
}

/* The phase offset: Euclid turns it into whole steps and the rest of a
 * step. */
static void gen_set_offset(le_meld_lfo1_gen* g, int32_t type, float off) {
  if (type != GEN_EUCLID) return;
  const float f = (float)g->eu_steps * off;
  g->eu_rot = (int32_t)floorf(f);
  g->eu_frac = (f - (float)(int32_t)floorf(f)) - off;
}

/* Macro 1. */
static void gen_set_m1(le_meld_lfo1_gen* g, int32_t type, float m) {
  switch (type) {
    case GEN_ALTERNATE: {
      const float h = m + -0.5f;
      g->alt[0] = h + h;
      break;
    }
    case GEN_BASIC: {
      /* Shape: x = 3m between the shapes sine, triangle, saw, square,
       * the even neighbour weighted 1 - t, the odd t, t a triangle of x */
      const float x = m * 3.0f;
      const float h = x * 0.5f;
      int32_t even = 2 * (int32_t)roundf(h), odd = 2 * (int32_t)floorf(h) + 1;
      g->bs_shape[0] = even < 3 ? even : 3;
      g->bs_shape[1] = odd < 3 ? odd : 3;
      const float a = fabsf(x);
      float t = fmaf(floorf(a * 0.5f), -2.0f, a);
      t = t < 1.0f ? t : 2.0f - t;
      g->bs_weight[0] = 1.0f - t;
      g->bs_weight[1] = t;
      break;
    }
    case GEN_EUCLID: {
      int32_t n = (int32_t)floorf(fmaf(1.0f - m, 3.0f, m * 17.0f));
      g->eu_steps = n < 16 ? n : 16;
      g->eu_dirty = 1;
      break;
    }
    case GEN_PULSATE: {
      /* the chances at the cycle's start, its middle and the other
       * quarters */
      const float a = fminf(fmaxf(m, 0.0f), 0.333f) / 0.333f;
      const float b = (fminf(fmaxf(m, 0.333f), 0.666f) + -0.333f) / 0.333f;
      const float c = (fminf(fmaxf(m, 0.666f), 1.0f) + -0.666f) / 0.334f;
      g->pu_chance[0] = fmaf(0.1f, 1.0f - a, a * 0.9f);
      g->pu_chance[1] = fmaf(0.0f, 1.0f - b, b * 0.9f);
      g->pu_chance[2] = fmaf(1.0f - c, 0.0f, c * 0.9f);
      break;
    }
    case GEN_RAMP:
      g->ra_peak = m;
      break;
    case GEN_WANDER: {
      /* Morph: the weights of the walk, the draw and its sign */
      const float a = fminf(fmaxf(m, 0.0f), 0.5f);
      const float a2 = a + a;
      g->wa_mix[0] = (1.0f - a2) + a2 * 0.0f;
      const float x = fabsf(m + m);
      const float t = fmaf(floorf(x * 0.5f), -2.0f, x);
      g->wa_mix[1] = t < 1.0f ? t : 2.0f - t;
      const float c = fminf(fmaxf(m, 0.5f), 1.0f) + -0.5f;
      const float c2 = c + c;
      g->wa_mix[2] = fmaf(1.0f - c2, 0.0f, c2);
      break;
    }
    default:
      break;
  }
}

/* Macro 2. */
static void gen_set_m2(le_meld_lfo1_gen* g, int32_t type, float m) {
  switch (type) {
    case GEN_ALTERNATE: {
      const float h = m + -0.5f;
      g->alt[1] = h + h;
      break;
    }
    case GEN_BASIC:
      g->bs_fold = m;
      g->bs_drive = fmaf(m, 4.0f, 1.0f);
      g->bs_width = fmaf(m, 0.45f, 0.5f);
      break;
    case GEN_EUCLID:
      g->eu_fill = m;
      g->eu_dirty = 1;
      break;
    case GEN_PULSATE:
      /* the pulse's length in cycles */
      g->pu_len = fmaf(lfo_pow(m, 2.0f), 2.99f, 0.01f);
      break;
    case GEN_RAMP: {
      g->ra_up = m >= 0.5f;
      const float h = m + -0.5f;
      const float s = h + h;
      g->ra_exp = fmaf(s * s, 6.0f, 1.0f);
      break;
    }
    case GEN_WANDER: {
      /* Step: the glide's length and the S-curve's weight */
      const float lo = fminf(fmaxf(m, 0.0f), 0.4f);
      const float hi = fminf(fmaxf(m, 0.4f), 1.0f) + -0.4f;
      const float u = hi / 0.6f, v = lo / 0.4f;
      g->wa_glide = (1.0f - u) + u * 0.0f;
      g->wa_curve = (1.0f - v) + v * 0.0f;
      break;
    }
    default:
      break;
  }
}

/* One tick of the generator at the phase p. */
static float gen_process(le_meld_lfo1_gen* g, int32_t type, float p) {
  switch (type) {
    case GEN_ALTERNATE:
      return p < 0.5f ? g->alt[0] : g->alt[1];
    case GEN_BASIC: {
      const float a = basic_shape(g, g->bs_shape[0], p);
      const float b = basic_shape(g, g->bs_shape[1], p);
      return fmaf(g->bs_weight[0], a, g->bs_weight[1] * b);
    }
    case GEN_EUCLID: { /* one step per cycle */
      float q = g->eu_frac + p;
      q = q - floorf(q);
      if (q < g->eu_last) {
        if (g->eu_dirty) {
          euclid_build(g);
          g->eu_dirty = 0;
        }
        g->eu_step = g->eu_step + 1 >= g->eu_len ? 0 : g->eu_step + 1;
      }
      g->eu_last = q;
      const int32_t i = g->eu_rot + g->eu_step;
      const int32_t len = g->eu_len;
      const int32_t idx = len != 0 ? i - (i / len) * len : i;
      return (1.0f - q) * (float)g->eu_pattern[idx];
    }
    case GEN_PULSATE: {
      float last, q_last;
      if (g->pu_sync) {
        /* the first tick after a reset: the draws for the quarters the
         * phase has passed are skipped */
        float l = p - g->pu_step;
        last = l - floorf(l);
        g->pu_last = last;
        const float x = p * 4.0f;
        const float qx = x - floorf(x);
        const float y = last * 4.0f;
        q_last = y - floorf(y);
        const int32_t skip = (int32_t)floorf(x) - (qx < q_last ? 1 : 0) + 1;
        for (int32_t i = 0; i < skip; ++i) {
          (void)lfo_draw(g->pu_rng);
          (void)lfo_draw(g->pu_rng);
        }
        g->pu_sync = 0;
      } else {
        last = g->pu_last;
        const float y = last * 4.0f;
        q_last = y - floorf(y);
      }
      const float x = p * 4.0f;
      if (x - floorf(x) < q_last) {
        /* a quarter starts: roll its chance, then draw the height */
        const uint32_t roll = lfo_draw(g->pu_rng);
        const uint32_t height = lfo_draw(g->pu_rng);
        const float u = fmaf(lfo_draw_value(roll), 0.5f, 0.5f);
        const float h2 = p + p, l2 = last + last;
        const float* chance = &g->pu_chance[2];
        if (h2 - floorf(h2) < l2 - floorf(l2)) chance = &g->pu_chance[1];
        if (p - floorf(p) < last - floorf(last)) chance = &g->pu_chance[0];
        if (u < *chance) {
          g->pu_height = lfo_draw_value(height);
          g->pu_count = 0;
        }
      }
      g->pu_last = p;
      const uint64_t ticks = lfo_count(g->pu_len / g->pu_step) + 1u;
      const uint64_t c = g->pu_count++;
      return c < ticks ? g->pu_height : 0.0f;
    }
    case GEN_RAMP: {
      const float s = g->ra_peak;
      float u;
      if (s <= p) {
        const float v = (p - s) / (1.0f - s);
        u = (1.0f - v) - v;
      } else {
        const float v = p / s;
        u = v - (1.0f - v);
      }
      const float z = fmaf(u, 0.5f, 0.5f);
      if (z == 0.0f || z == 1.0f) return u;
      if (g->ra_up) {
        const float w = 1.0f - z;
        const float y = mm_exp2(mm_log2(w) * g->ra_exp) + -0.5f;
        return -(w == 0.0f ? -1.0f : y + y);
      }
      const float y = mm_exp2(mm_log2(z) * g->ra_exp) + -0.5f;
      return y + y;
    }
    case GEN_WANDER: {
      if (p < g->wa_last) {
        /* a new cycle: a new target */
        const float r = lfo_draw_value(lfo_draw(g->wa_rng));
        const float dir = r > 0.0f ? 1.0f : -1.0f;
        const float step = dir * 0.25f;
        const float w = g->wa_walk + step;
        g->wa_walk = (w < -1.0f || w > 1.0f) ? g->wa_walk - step : w;
        g->wa_from = g->wa_to;
        g->wa_to = fmaf(g->wa_mix[2], dir, fmaf(g->wa_mix[0], g->wa_walk, g->wa_mix[1] * r));
      }
      g->wa_last = p;
      const float lin = g->wa_glide == 0.0f ? 1.0f : fminf(p / g->wa_glide, 1.0f);
      const float o = 1.0f - p;
      const float sc = p < 0.5f ? p * p + p * p : fmaf(o * o, -2.0f, 1.0f);
      const float a = fmaf(1.0f - lin, g->wa_from, lin * g->wa_to);
      const float b = fmaf(1.0f - sc, g->wa_from, g->wa_to * sc);
      return fmaf(1.0f - g->wa_curve, a, g->wa_curve * b);
    }
    default:
      return 0.0f;
  }
}

/* Transformers, in Live's order (alphabetical); the preset's order maps
 * to it by kFxFromUser. */
enum {
  FX_ATTENUVERTER = 0, FX_NONE, FX_CLIPPER, FX_FADE_IN, FX_FADE_OUT, FX_GATE, FX_ISH, FX_OFFSET,
  FX_QUANTIZER, FX_SH, FX_UNIPOLARIZER, FX_SKEW_BI, FX_SKEW_UNI, FX_SLEW_DOWN, FX_SLEW_UP,
  FX_SLEW_BOTH, FX_TRIG_ENV, FX_COMPARATOR, FX_SCRAMBLER
};
static const int32_t kFxFromUser[19] = {
    FX_NONE,      FX_OFFSET,     FX_ATTENUVERTER, FX_GATE,       FX_SKEW_UNI,
    FX_SKEW_BI,   FX_UNIPOLARIZER, FX_QUANTIZER,  FX_SH,         FX_ISH,
    FX_CLIPPER,   FX_FADE_IN,    FX_FADE_OUT,     FX_SLEW_DOWN,  FX_SLEW_UP,
    FX_SLEW_BOTH, FX_TRIG_ENV,   FX_COMPARATOR,   FX_SCRAMBLER};

/* The 24 orderings of the four bands, in lexicographic order (as
 * next_permutation makes them from 0 1 2 3). */
static void scramble_perm(int32_t index, int32_t out[4]) {
  int32_t pool[4] = {0, 1, 2, 3};
  int32_t left = 4;
  static const int32_t fact[4] = {6, 2, 1, 1};
  for (int32_t i = 0; i < 4; ++i) {
    const int32_t j = index / fact[i];
    index %= fact[i];
    out[i] = pool[j];
    for (int32_t q = j; q < left - 1; ++q) pool[q] = pool[q + 1];
    left--;
  }
}

/* A slot as Live's Meld starts it. */
static void fx_init(le_meld_fx* s) {
  memset(s, 0, sizeof(*s));
  s->gain = 1.0f;
  for (int i = 0; i < 2; ++i) {
    s->fade[i].ctl = 1.0f;
    s->fade[i].len = 100.0f;
    s->fade[i].macro = 1.0f;
  }
  s->gate.hz = 1.0f;
  s->ish.mult = 2.0f;
  s->ish.last = -1.0f;
  s->offset = 1.0f;
  s->quant = 48.0f;
  s->sh.cells = 33.0f;
  s->sh.last = -1.0f;
  s->uni = 1.0f;
  s->skew[0].e = 1.0f;
  for (int i = 0; i < 3; ++i) s->slew[i].hi = 1.0f;
  s->trig.time = s->trig.ctl = 1.0f;
  for (int i = 0; i < 4; ++i) s->perm[i] = i;
}

/* The fades' length in ticks, and their ramp from where they are to the
 * end value over the rest of it (a Fade In with a Ramp of 0 plays no
 * fade). */
static void fade_retime(le_meld_fx* s, int out) {
  float t;
  const float m = s->fade[out].macro;
  if (!out && m == 0.0f) {
    t = 0.0f;
  } else {
    t = fmaf(lfo_pow(fmaf(1.0f - m, 0.0f, m), 4.0f), 59.99f, 0.01f);
  }
  const float end = out ? 0.0f : 1.0f;
  const float cur = s->fade[out].cur;
  s->fade[out].len = t * s->fade[out].ctl;
  const uint64_t n = lfo_count(s->fade[out].len * fabsf(end - cur));
  s->fade[out].target = end;
  s->fade[out].total = n;
  if (n < 2 || cur == end) {
    s->fade[out].cur = end;
    s->fade[out].left = 0;
  } else {
    s->fade[out].step = (end - cur) / (float)(n - 1);
    s->fade[out].left = n - 1;
  }
}

/* A fade from its start over its whole length (Fade In and Fade Out,
 * reset and note-on alike). */
static void fade_restart(le_meld_fx* s, int out) {
  const uint64_t n = lfo_count(s->fade[out].len);
  s->fade[out].cur = out ? 1.0f : 0.0f;
  s->fade[out].target = out ? 0.0f : 1.0f;
  s->fade[out].left = 0;
  s->fade[out].total = n;
  if (n <= 1) {
    s->fade[out].cur = out ? 0.0f : 1.0f;
  } else {
    s->fade[out].left = n - 1;
    s->fade[out].step = (out ? -1.0f : 1.0f) / (float)(n - 1);
  }
}

/* The slews' limits per tick (Slew Down, Up, and Up & Down). */
static void slew_retime(le_meld_fx* s, int k) {
  const float sl = fmaf(lfo_pow(s->slew[k].macro, 2.0f), 1.998f, 0.002f);
  const float q = sl / s->slew[k].hz * s->slew[k].ctl;
  s->slew[k].lo = k == 1 ? -2.0f : -1.0f / q;
  s->slew[k].hi = k == 0 ? 2.0f : 1.0f / q;
}

/* Trig Env's decay per tick: -60 dB over its time. */
static void trig_retime(le_meld_fx* s) {
  const float x = (-6.90775537f / (s->trig.time * s->trig.ctl)) * 1.44269502f;
  s->trig.coef = mm_exp2m1_near(x) + 1.0f;
}

/* Reset (a retriggered note) and note-on (a free-running one): Fade In,
 * Fade Out and Gate act on both, Independent S&H, S&H and Trig Env on the
 * reset only; the others keep their state */
static void fx_reset(le_meld_fx* s, int32_t type, int note_on) {
  switch (type) {
    case FX_FADE_IN: fade_restart(s, 0); break;
    case FX_FADE_OUT: fade_restart(s, 1); break;
    case FX_GATE: s->gate.count = 0; break;
    case FX_ISH:
      if (!note_on) {
        s->ish.ph = 0.0f;
        s->ish.held = 0.0f;
        s->ish.last = -1.0f;
      }
      break;
    case FX_SH:
      if (!note_on) {
        s->sh.held = 0.0f;
        s->sh.last = -1.0f;
      }
      break;
    case FX_TRIG_ENV:
      if (!note_on) s->trig.last = s->trig.env = 0.0f;
      break;
    default:
      break;
  }
}

/* The LFO's rate and the control rate (Fade, Gate, Independent S&H, the
 * slews, Trig Env). */
static void fx_set_rate(le_meld_fx* s, int32_t type, float hz, float ctl) {
  switch (type) {
    case FX_FADE_IN:
    case FX_FADE_OUT: {
      const int out = type == FX_FADE_OUT;
      s->fade[out].ctl = ctl;
      fade_retime(s, out);
      break;
    }
    case FX_GATE:
      s->gate.ctl = ctl;
      s->gate.hz = hz;
      s->gate.limit = s->gate.open ? UINT64_MAX : lfo_count(1.0f / hz * s->gate.cycles * ctl);
      break;
    case FX_ISH:
      s->ish.rate = hz / ctl;
      break;
    case FX_SLEW_DOWN:
    case FX_SLEW_UP:
    case FX_SLEW_BOTH: {
      const int k = type - FX_SLEW_DOWN;
      s->slew[k].ctl = ctl;
      s->slew[k].hz = hz;
      slew_retime(s, k);
      break;
    }
    case FX_TRIG_ENV:
      s->trig.ctl = ctl;
      trig_retime(s);
      break;
    default:
      break;
  }
}

/* The slot's Macro. */
static void fx_set_macro(le_meld_fx* s, int32_t type, float m) {
  switch (type) {
    case FX_ATTENUVERTER:
      s->gain = (1.0f - m) - m;
      break;
    case FX_CLIPPER:
      if (m < 0.5f) {
        /* a dead zone below the level, the rest stretched to full scale */
        const float a = m + m;
        s->clip_hard = 0;
        s->clip_level = fmaf(1.0f - a, 0.95f, a * 0.0f);
      } else {
        /* a hard clip at the level, made up by its inverse */
        const float h = m + -0.5f;
        const float k = h + h;
        s->clip_hard = 1;
        s->clip_level = (1.0f - k) + k * 0.005f;
        s->clip_inv = 1.0f / s->clip_level;
      }
      break;
    case FX_FADE_IN:
    case FX_FADE_OUT: {
      const int out = type == FX_FADE_OUT;
      s->fade[out].macro = m;
      fade_retime(s, out);
      break;
    }
    case FX_GATE: {
      /* the gate's length in cycles of the LFO; a Time of 1 stays open */
      float g;
      if (m < 0.196078435f) {
        const float a = m * m / 0.0384467542f;
        g = fmaf(1.0f - a, 0.02f, a);
      } else {
        g = fmaf(1.0f - m, 0.02f, m * 5.1f);
      }
      s->gate.cycles = g;
      s->gate.open = 1.0f - m < 0.0001f;
      s->gate.limit =
          s->gate.open ? UINT64_MAX : lfo_count(s->gate.ctl * (g * (1.0f / s->gate.hz)));
      break;
    }
    case FX_ISH:
      s->ish.mult = fmaf(lfo_pow(1.0f - m, 2.0f), 63.4285698f, 0.571428597f);
      break;
    case FX_OFFSET:
      s->offset = m - (1.0f - m);
      break;
    case FX_QUANTIZER: {
      const float v = 1.0f - m;
      s->quant = roundf(fmaf(lfo_pow(fmaf(1.0f - v, 0.0f, v), 2.0f), 45.0f, 3.0f) + -1.0f);
      break;
    }
    case FX_SH:
      s->sh.cells = roundf(fmaf(lfo_pow(1.0f - m, 2.0f), 30.0f, 3.0f) + -1.0f);
      break;
    case FX_UNIPOLARIZER:
      s->uni = m;
      break;
    case FX_SKEW_BI:
    case FX_SKEW_UNI: {
      const int k = type == FX_SKEW_UNI;
      const float h = m + -0.5f;
      const float x = h + h;
      s->skew[k].up = m >= 0.5f;
      s->skew[k].e = fmaf(x * x, 6.0f, 1.0f);
      break;
    }
    case FX_SLEW_DOWN:
    case FX_SLEW_UP:
    case FX_SLEW_BOTH: {
      const int k = type - FX_SLEW_DOWN;
      s->slew[k].macro = m;
      slew_retime(s, k);
      break;
    }
    case FX_TRIG_ENV:
      /* the decay to -60 dB in seconds */
      s->trig.time = fmaf(lfo_pow(m, 3.0f), 9.99f, 0.01f);
      trig_retime(s);
      break;
    case FX_COMPARATOR:
      s->threshold = m - (1.0f - m);
      break;
    case FX_SCRAMBLER: {
      int32_t i = (int32_t)floorf(fmaf(1.0f - m, 0.0f, m * 24.0f));
      scramble_perm(i < 23 ? i : 23, s->perm);
      break;
    }
    default:
      break;
  }
}

/* One tick of the slot: x the input, p the LFO's phase. */
static float fx_process(le_meld_fx* s, int32_t type, float x, float p) {
  switch (type) {
    case FX_ATTENUVERTER:
      return s->gain * x;
    case FX_CLIPPER: {
      const float c = s->clip_level;
      if (s->clip_hard) {
        float y = c < x ? c : x;
        if (-c > x) y = -c;
        return y * s->clip_inv;
      }
      if (x > 0.0f || x != x) {
        const float z = fminf(c > x ? c : x, 1.0f);
        const float y = (z - c) / (1.0f - c);
        return fmaf(1.0f - y, 0.0f, y);
      }
      const float a = fmaxf(x, -1.0f);
      const float z = a > -c ? -c : a;
      const float y = (z + 1.0f) / (1.0f - c);
      return y * 0.0f - (1.0f - y);
    }
    case FX_FADE_IN:
    case FX_FADE_OUT: {
      const int out = type == FX_FADE_OUT;
      const float g = s->fade[out].cur;
      if (s->fade[out].left != 0) {
        s->fade[out].left--;
        s->fade[out].cur =
            fmaf(-(float)s->fade[out].left, s->fade[out].step, s->fade[out].target);
      }
      return g * x;
    }
    case FX_GATE: {
      const uint64_t c = s->gate.count;
      if (c != UINT64_MAX) s->gate.count = c + 1;
      return c > s->gate.limit ? 0.0f : x;
    }
    case FX_ISH: {
      /* its own clock: the LFO's rate times the Rate's multiple */
      s->ish.inc = fminf(s->ish.rate * s->ish.mult, 0.999989986f);
      const float ph = s->ish.ph;
      s->ish.ph = lfo_wrap(ph + s->ish.inc);
      if (ph < s->ish.last) {
        s->ish.held = x;
        s->ish.last = ph;
        return x;
      }
      s->ish.last = ph;
      return s->ish.held;
    }
    case FX_OFFSET: {
      const float y = s->offset + x;
      return y < -1.0f ? -1.0f : fminf(y, 1.0f);
    }
    case FX_QUANTIZER: {
      const float y = roundf(fmaf(x, 0.5f, 0.5f) * s->quant) / s->quant + -0.5f;
      return y + y;
    }
    case FX_SH: {
      const float cell = ceilf(s->sh.cells * p);
      if (cell == s->sh.last) {
        s->sh.last = cell;
        return s->sh.held;
      }
      s->sh.held = x;
      s->sh.last = cell;
      return x;
    }
    case FX_UNIPOLARIZER: {
      const float m = s->uni;
      if (m < 0.5f) {
        /* from (x + 1) / 2 to the half wave */
        const float u = fmaf(x, 0.5f, 0.5f);
        const float a = m + m;
        return fmaf(1.0f - a, u, fmaxf(x, 0.0f) * a);
      }
      /* from the half wave to the full wave */
      const float k = fmaf(m, 2.0f, -1.0f);
      return fmaf(1.0f - k, fmaxf(x, 0.0f), fabsf(x) * k);
    }
    case FX_SKEW_BI: {
      if (x == -1.0f || x == 1.0f || x == 0.0f) return x;
      const float a = fabsf(x);
      float y;
      if (s->skew[0].up) {
        const float v = 1.0f - a;
        y = v == 0.0f ? 1.0f : 1.0f - mm_exp2(mm_log2(v) * s->skew[0].e);
      } else {
        y = le_powf(a, s->skew[0].e);
      }
      return x >= 0.0f ? y : -y;
    }
    case FX_SKEW_UNI: {
      const float z = fmaf(x, 0.5f, 0.5f);
      if (z == 0.0f || z == 1.0f) return x;
      if (s->skew[1].up) {
        const float w = 1.0f - z;
        const float y = mm_exp2(mm_log2(w) * s->skew[1].e) + -0.5f;
        return -(w == 0.0f ? -1.0f : y + y);
      }
      const float y = mm_exp2(mm_log2(z) * s->skew[1].e) + -0.5f;
      return y + y;
    }
    case FX_SLEW_DOWN:
    case FX_SLEW_UP:
    case FX_SLEW_BOTH: {
      const int k = type - FX_SLEW_DOWN;
      float d = x - s->slew[k].v;
      const float lim = s->slew[k].hi < d ? s->slew[k].hi : d;
      d = d < s->slew[k].lo ? s->slew[k].lo : lim;
      s->slew[k].v = s->slew[k].v + d;
      return s->slew[k].v;
    }
    case FX_TRIG_ENV: {
      /* jumps to 1 when the input crosses above 0, else decays */
      float e;
      if (!(x <= 0.0f) && s->trig.last <= 0.0f) e = 1.0f;
      else e = s->trig.env * s->trig.coef;
      s->trig.last = x;
      s->trig.env = e;
      return e;
    }
    case FX_COMPARATOR:
      return (s->threshold <= x && s->threshold != 1.0f) ? 1.0f : -1.0f;
    case FX_SCRAMBLER: {
      int32_t band;
      if (x >= 1.0f) band = 3;
      else if (x <= -1.0f) band = 0;
      else band = (int32_t)(fmaf(x, 0.5f, 0.5f) * 4.0f);
      return 0.5f * (float)(s->perm[band] - band) + x;
    }
    default: /* None */
      return x;
  }
}

/* LFO 1 as Live's Meld starts it: 1 Hz, Alternate in both macros at 0,
 * the slots on Attenuverter. */
static void lfo1_init(le_meld_lfo1* l, float ctl) {
  memset(l, 0, sizeof(*l));
  l->ctl = ctl;
  l->hz = 1.0f;
  l->step = fminf(1.0f, ctl * 0.5f) / ctl;
  gen_init(&l->g);
  l->type = GEN_ALTERNATE;
  gen_set_offset(&l->g, l->type, 0.0f);
  gen_set_m1(&l->g, l->type, 0.0f);
  gen_set_m2(&l->g, l->type, 0.0f);
  for (int i = 0; i < 2; ++i) {
    fx_init(&l->t[i]);
    l->fx_type[i] = FX_ATTENUVERTER;
    fx_set_macro(&l->t[i], FX_ATTENUVERTER, 0.0f);
  }
  l->in.rate = NAN; /* the first parameters always set the rate */
}

/* LFO 2 as Live's Meld starts it. */
static void lfo2_init(le_meld_lfo2* l, float ctl) {
  memset(l, 0, sizeof(*l));
  l->ctl = ctl;
  l->last = 1.0f; /* the first tick of Random S&H draws */
  l->held = 1.0f;
  l->hz = 1.0f;
  l->step = 1.0f / ctl;
  l->rng[0] = LFO_SEED0;
  l->rng[1] = LFO_SEED_LFO2;
  l->in.rate = NAN;
}

/* The Tempo divisions 0..21, slowest first, as bars of 4/4: 8 bars down to
 * 1/64, as (numerator, denominator). */
static const int32_t kSyncBars[22][2] = {
    {8, 1}, {6, 1}, {4, 1}, {3, 1}, {2, 1},  {3, 2},  {1, 1},  {3, 4},  {1, 2},  {3, 8},  {1, 3},
    {5, 16}, {1, 4}, {3, 16}, {1, 6}, {1, 8}, {1, 12}, {1, 16}, {1, 24}, {1, 32}, {1, 48}, {1, 64}};

/* What the rate callback hands an LFO. */
typedef struct lfo_rate_out {
  float hz;
  int lock;    /* Tempo and not retriggered: the phase follows the song */
  float phase;
  int free_run;
} lfo_rate_out;

/* The rate from the Rate knob in Hz, the Rate target's sum, Free or Tempo,
 * the division and Retrigger. Free: the knob's position on its curve
 * (0.01 Hz, 10 Hz at the middle, 200 Hz; powers 3 below the middle and 3.5
 * above), plus the sum, held to 0..1, back to Hz. Tempo: the division
 * moved by 22 per unit of the sum. */
static lfo_rate_out lfo_rate(float knob, float tempo, float mod, double beats, int retrigger,
                             int32_t synced, int sync) {
  lfo_rate_out o = {0.0f, 0, 0.0f, 0};
  if (sync) {
    const float x = mod * 22.0f + (float)synced;
    const int32_t i = (int32_t)(x < 0.0f ? 0.0f : fminf(x, 21.0f));
    o.hz = tempo / ((float)kSyncBars[i][0] / (float)kSyncBars[i][1] * 240.0f);
    if (!retrigger) {
      const double c = beats / ((double)kSyncBars[i][0] / (double)kSyncBars[i][1] * 4.0);
      o.lock = 1;
      o.phase = (float)(c - (double)(uint64_t)c);
    }
    return o;
  }
  const float lo = 0.01f, mid = 10.0f, hi = 200.0f, half = 0.5f, e_lo = 3.0f, e_hi = 3.5f;
  float pos;
  if (mid > knob) {
    const float t = le_powf((knob - lo) / (mid - lo), 1.0f / e_lo);
    pos = fmaf(1.0f - t, 0.0f, half * t);
  } else {
    const float t = le_powf((knob - mid) / (hi - mid), 1.0f / e_hi);
    pos = fmaf(1.0f - t, half, t);
  }
  pos = pos + mod;
  pos = pos < 0.0f ? 0.0f : fminf(pos, 1.0f);
  if (half > pos) {
    const float u = pos / half;
    o.hz = fmaf(le_powf(fmaf(1.0f - u, 0.0f, u), e_lo), mid - lo, lo);
  } else {
    const float u = (pos - half) / (1.0f - half);
    o.hz = fmaf(le_powf(fmaf(1.0f - u, 0.0f, u), e_hi), hi - mid, mid);
  }
  o.free_run = !retrigger;
  return o;
}

/* Whether the rate callback's inputs changed. */
static int rate_in_changed(const le_meld_lfo_rate_in* a, const le_meld_lfo_rate_in* b) {
  return a->rate != b->rate || a->mod != b->mod || a->sync != b->sync || a->synced != b->synced ||
         a->retrigger != b->retrigger;
}

/* The clock the LFOs' phase follows, in beats: the device's beat time,
 * the song position at the last jump plus the samples since times the
 * beats per sample, tempo / (rate x 60), in double. The sample count rises
 * once per sample and restarts at a jump or a tempo change. The renders
 * start at the song's start, so the position is 0. */
static double lfo_beats(const le_meld* d) {
  const double bps = (double)d->bpm / ((double)(float)d->sample_rate * 60.0);
  return d->beat_at + bps * (double)(d->now - d->beat_from);
}

/* LFO 1's setters, each run when its value changes, as Live's Meld runs
 * them: rate, phase, offset (degrees / 360, 360 as 0), generator, its
 * macros, the slots' types and macros */
static void lfo1_apply(le_meld_lfo1* l, const le_meld* d, int32_t e, double beats, float mod,
                       float m1, float m2, float fx1, float fx2) {
  const le_meld_lfo_rate_in in = {ef(d, e, LE_MELD_E_LFO1_RATE), mod, ei(d, e, LE_MELD_E_LFO1_SYNC),
                                  ei(d, e, LE_MELD_E_LFO1_SYNCED_RATE),
                                  ei(d, e, LE_MELD_E_LFO1_RETRIGGER)};
  const float deg = ef(d, e, LE_MELD_E_LFO1_PHASE);
  const float off = deg < 360.0f ? deg / 360.0f : 0.0f;
  if (off != l->off) {
    l->off = off;
    gen_set_offset(&l->g, l->type, off);
  }
  int32_t u = ei(d, e, LE_MELD_E_LFO1_TYPE);
  const int32_t type = kGenFromUser[u < 0 ? 0 : u > 5 ? 5 : u];
  if (type != l->type) {
    l->type = type;
    gen_set_offset(&l->g, type, l->off);
    gen_set_m1(&l->g, type, l->m1);
    gen_set_m2(&l->g, type, l->m2);
    gen_set_rate(&l->g, type, l->hz, l->ctl);
  }
  if (m1 != l->m1) gen_set_m1(&l->g, l->type, l->m1 = m1);
  if (m2 != l->m2) gen_set_m2(&l->g, l->type, l->m2 = m2);
  const float fm[2] = {fx1, fx2};
  const int32_t ft[2] = {ei(d, e, LE_MELD_E_LFO1_FX1_TYPE), ei(d, e, LE_MELD_E_LFO1_FX2_TYPE)};
  for (int i = 0; i < 2; ++i) {
    const int32_t t = kFxFromUser[ft[i] < 0 ? 0 : ft[i] > 18 ? 18 : ft[i]];
    if (t != l->fx_type[i]) {
      l->fx_type[i] = t;
      fx_set_macro(&l->t[i], t, l->fx_macro[i]);
      fx_set_rate(&l->t[i], t, l->hz, l->ctl);
    }
    if (fm[i] != l->fx_macro[i]) fx_set_macro(&l->t[i], l->fx_type[i], l->fx_macro[i] = fm[i]);
  }
  if (rate_in_changed(&in, &l->in)) {
    l->in = in;
    const lfo_rate_out r =
        lfo_rate(in.rate, d->bpm, mod, beats, in.retrigger, in.synced, in.sync);
    l->hz = r.hz;
    l->step = r.hz / l->ctl;
    gen_set_rate(&l->g, l->type, r.hz, l->ctl);
    for (int i = 0; i < 2; ++i) fx_set_rate(&l->t[i], l->fx_type[i], r.hz, l->ctl);
    if (r.lock) l->acc = r.phase;
    l->free_run = r.free_run;
  }
}

/* LFO 2's setters: rate, phase, offset, waveform. */
static void lfo2_apply(le_meld_lfo2* l, const le_meld* d, int32_t e, double beats, float mod) {
  const le_meld_lfo_rate_in in = {ef(d, e, LE_MELD_E_LFO2_RATE), mod, ei(d, e, LE_MELD_E_LFO2_SYNC),
                                  ei(d, e, LE_MELD_E_LFO2_SYNCED_RATE),
                                  ei(d, e, LE_MELD_E_LFO2_RETRIGGER)};
  const float deg = ef(d, e, LE_MELD_E_LFO2_PHASE);
  l->off = deg < 360.0f ? deg / 360.0f : 0.0f;
  l->wave = ei(d, e, LE_MELD_E_LFO2_WAVE);
  if (rate_in_changed(&in, &l->in)) {
    l->in = in;
    const lfo_rate_out r =
        lfo_rate(in.rate, d->bpm, mod, beats, in.retrigger, in.synced, in.sync);
    l->hz = r.hz;
    l->step = r.hz / l->ctl;
    if (r.lock) l->acc = r.phase;
    l->free_run = r.free_run;
  }
}

/* A note on: a free-running LFO takes its phase from the device's clock,
 * rate x seconds, at the rate its last rate callback set. A voice that has
 * never played has run none of the callbacks a preset's parameters queued
 * for it (they run from its queue as it plays), so it still has the rates
 * of the device's default parameters, which reach every voice as the
 * device is built: LFO 1 at 1 Hz, LFO 2 at 6 Hz [measured: tr-rich-n-reich,
 * tr-key-ups, tr-werkstuecktraeger (0.5 and 0.3 Hz presets) and
 * tr-carbon-string (6 Hz, a fresh voice at 2.4 s, phase 0.4) all null
 * with it; the preset's rate loses the first three by 100 dB, 1 Hz for
 * both LFOs loses carbon-string by 48 dB]. The note-on also schedules the
 * rate callbacks again, so a Tempo LFO that does not retrigger takes the
 * phase the rate callback gives it at the next sample (voice_begin clears
 * the callbacks' last inputs) [measured: without that run tr-key-ups
 * falls from -98.7 to -26.5 dB] */
static float lfo_default_hz(const le_meld* d, int32_t field) {
  return lfo_rate(le_meld_default(LE_MELD_ENGINE(0, field)), d->bpm, 0.0f, 0.0, 1, 0, 0).hz;
}

static void lfo_note_on(le_meld_engine* en, const le_meld* d, const le_meld_voice* v) {
  const double beats = lfo_beats(d);
  const double seconds = beats * 60.0 / (double)d->bpm;
  const int fresh = v->born < 0;
  /* a voice that has never played still has the default Retrigger on
   * LFO 1 (Live's default preset), so the note-on leaves its phase at its
   * initial 0 [measured: v-polyplucks, engine B's free LFO 1] */
  if (en->lfo1.free_run && !fresh) {
    const double c = (double)en->lfo1.hz * seconds;
    en->lfo1.acc = (float)(c - floor(c));
  }
  if (en->lfo2.free_run) {
    const double c = (double)(fresh ? lfo_default_hz(d, LE_MELD_E_LFO2_RATE) : en->lfo2.hz) * seconds;
    en->lfo2.acc = (float)(c - floor(c));
  }
}

/* The engine's trigger: a retriggered LFO 1 restarts its phase and
 * resets its generator (which takes its offset, macros and rate again) and
 * both slots; a free-running one gives the slots a note-on. A retriggered
 * LFO 2 restarts its phase. */
static void lfo_trigger(le_meld_engine* en, int retrigger1, int retrigger2) {
  le_meld_lfo1* l = &en->lfo1;
  if (retrigger1) {
    l->acc = 0.0f;
    gen_reset(&l->g, l->type);
    gen_set_offset(&l->g, l->type, l->off);
    gen_set_m1(&l->g, l->type, l->m1);
    gen_set_m2(&l->g, l->type, l->m2);
    gen_set_rate(&l->g, l->type, l->hz, l->ctl);
  }
  for (int i = 0; i < 2; ++i) fx_reset(&l->t[i], l->fx_type[i], !retrigger1);
  if (retrigger2) en->lfo2.acc = 0.0f;
}

/* One tick of LFO 1: the generator at the phase, held to -1..1, through
 * the two slots (the first's output held to -1..1 too). */
static void lfo1_tick(le_meld_lfo1* l) {
  const float a = l->acc;
  l->acc = lfo_wrap(a + l->step);
  const float p = lfo_wrap(a + l->off);
  const float g = gen_process(&l->g, l->type, p);
  l->gen = g;
  float x = g < -1.0f ? -1.0f : fminf(g, 1.0f);
  x = fx_process(&l->t[0], l->fx_type[0], x, p);
  l->fx_out[0] = x;
  x = x < -1.0f ? -1.0f : fminf(x, 1.0f);
  l->fx_out[1] = fx_process(&l->t[1], l->fx_type[1], x, p);
}

/* One tick of LFO 2. */
static void lfo2_tick(le_meld_lfo2* l) {
  const float a = l->acc;
  l->acc = lfo_wrap(a + l->step);
  const float p = lfo_wrap(a + l->off);
  switch (l->wave) {
    case 0: l->out = mm_sin(p); break;
    case 1: l->out = 1.0f - fabsf(2.0f - fabsf(fmaf(p, 4.0f, -3.0f))); break;
    case 2: l->out = fmaf(p, 2.0f, -1.0f); break;
    case 3: l->out = fmaf(p, -2.0f, 1.0f); break;
    case 4: l->out = p < 0.5f ? 1.0f : -1.0f; break;
    case 5:
      /* Random S&H: a new draw at each wrap */
      if (p < l->last) l->held = lfo_draw_value(lfo_draw(l->rng));
      l->out = l->held;
      break;
    default: l->out = p; break;
  }
  l->last = p;
}

/* Both LFOs' setters with the matrix's last sums for their targets (the
 * engine's msum): LFO 1's rate, macros and slot macros, LFO 2's rate. The
 * macros are held to 0..1. */
static void lfo_apply_engine(le_meld_engine* en, const le_meld* d, int32_t e) {
  const double beats = lfo_beats(d);
  const float* s = en->msum;
  lfo1_apply(&en->lfo1, d, e, beats, s[T_LFO1_RATE],
             clamp01(ef(d, e, LE_MELD_E_LFO1_MACRO1) + s[T_LFO1_M1]),
             clamp01(ef(d, e, LE_MELD_E_LFO1_MACRO2) + s[T_LFO1_M2]),
             clamp01(ef(d, e, LE_MELD_E_LFO1_FX1_MACRO) + s[T_LFO1_FX1]),
             clamp01(ef(d, e, LE_MELD_E_LFO1_FX2_MACRO) + s[T_LFO1_FX2]));
  lfo2_apply(&en->lfo2, d, e, beats, s[T_LFO2_RATE]);
}

/* New parameters reach every voice's LFOs at once, sounding or not, as
 * Live's Meld sends parameters to every voice. The matrix's sums stay as
 * they are: a setter runs only when its own inputs change. */
static void lfo_load(le_meld* d) {
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    for (int32_t c = 0; c < LE_MELD_COPIES; ++c) {
      for (int32_t e = 0; e < 2; ++e) lfo_apply_engine(&d->voices[i].c[c].e[e], d, e);
    }
  }
}

/* A tempo change runs every copy's rate updates again, with the matrix's
 * last sums for the rates. */
static void lfo_retempo(le_meld* d) {
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    le_meld_voice* v = &d->voices[i];
    for (int32_t c = 0; c < LE_MELD_COPIES; ++c) {
      for (int32_t e = 0; e < 2; ++e) {
        le_meld_engine* en = &v->c[c].e[e];
        en->lfo1.in.rate = NAN;
        en->lfo2.in.rate = NAN;
        lfo_apply_engine(en, d, e);
      }
    }
  }
}

/* ---- voices ---- */

/* The voice layer: an allocator of 16 voices that steals the oldest, its
 * 16 slots, each slot's unison copies and each copy's two engines. */

static const int32_t kPolyVoices[7] = {2, 3, 4, 5, 6, 8, 12};

/* A slot's state, numbered as Live's Meld numbers it. */
enum { SLOT_HELD = 0, SLOT_RELEASED, SLOT_STEALING, SLOT_FREE };

/* What engine B plays once its delay has passed. */
enum { B_START = 0, B_RESTART, B_LEGATO };

/* the silence threshold and the steal fade's end */
#define MV_QUIET 0.000199999995f

/* The voice count: 1 in Mono, else PolyVoices' entry (an index outside
 * the table gives 8). */
static int32_t live_count(const le_meld* d) {
  if (vi(d, LE_MELD_MONO_POLY) == 0) return 1;
  const int32_t i = vi(d, LE_MELD_POLY_VOICES);
  return i >= 0 && i < 7 ? kPolyVoices[i] : 8;
}

/* The unison copies a note starts. Segno: never more than the voice
 * limit (counted in copies), or the limit would fade each note as it
 * starts and the device would play nothing. */
static int32_t copies_per_note(const le_meld* d) {
  const int32_t n = vi(d, LE_MELD_UNISON) + 1;
  return n < d->voice_limit ? n : d->voice_limit;
}

/* The count within Segno's voice limit (counted in copies). [Segno] */
static int32_t voice_count(const le_meld* d) {
  int32_t n = live_count(d);
  const int32_t lim = d->voice_limit / copies_per_note(d);
  if (n > lim) n = lim;
  return n < 1 ? 1 : n;
}

/* Mono with MonoLegato on (at least 0.5). */
static int mono_legato(const le_meld* d) {
  return live_count(d) == 1 && vf(d, LE_MELD_MONO_LEGATO) >= 0.5f;
}

/* A copy's position among n items: symmetric in [-1, 1], alternating sides
 * outward, the middle item at 0 when n is odd. */
static float spread_position(int32_t u, int32_t n) {
  if (n <= 1) return 0.0f;
  if (n % 2 == 0) {
    const float p = (float)(u / 2 + 1) / (float)(n / 2);
    return u % 2 == 0 ? -p : p;
  }
  if (u == 0) return 0.0f;
  const int32_t w = u - 1;
  const float p = (float)(w / 2 + 1) / (float)((n - 1) / 2);
  return w % 2 == 0 ? -p : p;
}

/* The envelope settings of engine e, with the matrix sums `sum` (times,
 * sustain gains). */
static env_def amp_def(const le_meld* d, int32_t e, const float* dx, float sustain) {
  env_def p;
  p.time[0] = dx[0];
  p.time[1] = dx[1];
  p.time[2] = dx[2];
  p.rate = (float)d->sample_rate;
  p.slope[0] = envf(d, e, LE_MELD_E_AMP_ATTACK_SLOPE);
  p.slope[1] = envf(d, e, LE_MELD_E_AMP_DECAY_SLOPE);
  p.slope[2] = envf(d, e, LE_MELD_E_AMP_RELEASE_SLOPE);
  p.initial = 0.0f;
  p.peak = 1.0f;
  p.sustain = sustain;
  p.final = 0.0f;
  p.loop = (int32_t)envf(d, e, LE_MELD_E_AMP_LOOP);
  p.mod = 0;
  p.legacy = 0;
  return p;
}

static env_def mod_def(const le_meld* d, int32_t e, const float* dx, float sustain) {
  env_def p;
  p.time[0] = dx[0];
  p.time[1] = dx[1];
  p.time[2] = dx[2];
  p.rate = (float)d->sample_rate * 0.0625f;
  p.slope[0] = envf(d, e, LE_MELD_E_MOD_ATTACK_SLOPE);
  p.slope[1] = envf(d, e, LE_MELD_E_MOD_DECAY_SLOPE);
  p.slope[2] = envf(d, e, LE_MELD_E_MOD_RELEASE_SLOPE);
  p.initial = envf(d, e, LE_MELD_E_MOD_INITIAL);
  p.peak = envf(d, e, LE_MELD_E_MOD_PEAK);
  p.sustain = sustain;
  p.final = envf(d, e, LE_MELD_E_MOD_FINAL);
  p.loop = (int32_t)envf(d, e, LE_MELD_E_MOD_LOOP);
  p.mod = 1;
  p.legacy = vi(d, LE_MELD_LEGACY_LOOP);
  return p;
}


/* ---- the pitch: one pitch object per engine ---- */

/* The key an engine plays: the note, or C3 with Keytracking off. */
static float engine_key(const le_meld* d, int32_t e, int32_t key) {
  return ei(d, e, LE_MELD_E_KEYTRACK) ? (float)key : 60.0f;
}

/* Straight to `key`, any glide dropped. */
static void pitch_jump(le_meld_engine* en, float key) {
  en->glide_val = en->glide_to = en->pitch = key;
  en->glide_left = 0;
}

/* A glide from where the last control tick was to `key` over
 * n = trunc(time x rate / 16) ticks, steps of (key - from) / (n - 1);
 * n <= 1, or no distance, jumps. Glissando starts from the whole key
 * behind the pitch (the ceiling going down, the floor going up). */
static void pitch_glide(le_meld_engine* en, float key, int gliss, float seconds, float tick_rate) {
  float from = en->pitch;
  if (gliss) from = from >= en->glide_to ? ceilf(from) : floorf(from);
  en->glide_val = en->pitch = from;
  en->glide_to = key;
  const float steps = seconds * tick_rate;
  const uint64_t n = steps > 0.0f ? (uint64_t)steps : 0u;
  if (n < 2 || from == key) {
    en->glide_val = key;
    en->glide_left = 0;
    return;
  }
  en->glide_left = n - 1;
  en->glide_step = (key - from) / (float)(n - 1);
}

/* One control tick plays the glide's value, then moves it a step
 * (target - left x step, fused). Glissando plays whole keys, rounded back
 * toward where the glide came from. */
static float pitch_tick(le_meld_engine* en, int gliss) {
  const float x = en->glide_val;
  if (en->glide_left != 0) {
    en->glide_left--;
    en->glide_val = fmaf(-(float)en->glide_left, en->glide_step, en->glide_to);
  }
  en->pitch = x;
  if (!gliss) return x;
  return x >= en->glide_to ? ceilf(x) : floorf(x);
}

/* The Glide Time as the voice reads it: its knob position and back, as the
 * envelope times: 0..20 s, e = 4. */
static float glide_time(const le_meld* d, int32_t e) {
  const float t = ef(d, e, LE_MELD_E_GLIDE_TIME);
  return knob_value(knob_pos(t, 0.0f, 20.0f, 4.0f), 0.0f, 20.0f, 4.0f);
}

static void engine_glide(const le_meld* d, le_meld_engine* en, int32_t e, int32_t key) {
  pitch_glide(en, engine_key(d, e, key), ei(d, e, LE_MELD_E_GLIDE_MODE), glide_time(d, e),
              (float)d->sample_rate * 0.0625f);
}

/* A start's pitch: from the glide source when the voice's start chose
 * one */
static void engine_pitch(const le_meld* d, le_meld_engine* en, int32_t e, int32_t key, int32_t from,
                         int has_from) {
  if (!ei(d, e, LE_MELD_E_KEYTRACK)) {
    pitch_jump(en, 60.0f);
    return;
  }
  if (has_from) {
    pitch_jump(en, (float)from);
    engine_glide(d, en, e, key);
  } else {
    pitch_jump(en, (float)key);
  }
}

/* ---- engines ---- */

static void engine_types(le_meld* d, le_meld_engine* en, int32_t e) {
  if (en->osc.type != ei(d, e, LE_MELD_E_OSC_TYPE)) {
    le_meld_osc_set_type(&en->osc, ei(d, e, LE_MELD_E_OSC_TYPE));
  }
  if (en->filter.type != ei(d, e, LE_MELD_E_FILTER_TYPE)) {
    le_meld_filter_set_type(&en->filter, ei(d, e, LE_MELD_E_FILTER_TYPE));
  }
}

/* An envelope's first stage with a length: attack, decay, or the stage
 * after the decay. */
static void env_first(le_meld_env* en, const env_def* p) {
  if (p->time[0] > 0.0f) {
    env_enter(en, ENV_ATTACK, p);
  } else if (p->time[1] > 0.0f) {
    env_enter(en, ENV_DECAY, p);
  } else {
    env_enter(en, env_after_decay(p->loop), p);
  }
}

/* An engine's note start: the oscillator's phase, both envelopes from
 * idle, the gate, the LFOs. With `restart`, a restart in place: the
 * envelopes enter their first stage from where they are, and the
 * oscillator runs on. */
static void engine_start(le_meld* d, le_meld_voice* v, le_meld_copy* cp, int32_t e, int restart) {
  le_meld_engine* en = &cp->e[e];
  en->live = 1;
  engine_types(d, en, e);
  /* the oscillator's phase at a start: with Reset to voice offset on,
   * frac(6 s) by floor, s the copy's Spread source; else 0. With Reset off
   * the start draws the phase instead from the oscillator's own xorshift
   * generator, whose state starts at zero; a zero state stays zero and its
   * draw, 2 + 0 - 3 wrapped by floor, is a phase of 0, so Reset off starts
   * at 0 too. A restart calls the oscillator's retrigger instead, and the
   * phase runs on (Basic Shapes' retrigger does nothing; Tarp's restarts
   * its sweep) */
  if (restart) {
    le_meld_osc_retrigger(&en->osc);
  } else {
    float phase = 0.0f;
    if (ei(d, e, LE_MELD_E_RESET_OFFSET)) {
      /* a single copy passes its Spread source (position x Spread); unison
       * copies, at positions 0 and +-1, play a whole number of cycles as
       * their unscaled position gives, which matches Live's renders
       * (reset-offset-u3, chords-r-us, happy-a). Why the unison copies'
       * source is whole at the start is still open */
      const float f = 6.0f * (v->copies >= 2 ? cp->position : cp->spread);
      phase = f - floorf(f);
    }
    le_meld_osc_reset(&en->osc, phase);
  }
  /* envelopes */
  /* both engines' times are the ones their setters last took: the note's
   * first matrix (note_start_pass) and the ticks since; the start reads
   * the envelope's stored times */
  const env_def a = amp_def(d, e, en->amp_dx, en->amp_sustain);
  const env_def m = mod_def(d, e, en->mod_dx, en->mod_sustain);
  if (restart) {
    env_first(&en->amp, &a);
    env_first(&en->mod, &m);
  } else {
    env_start(&en->amp, &a);
    env_start(&en->mod, &m);
  }
  en->gate = 1;
  /* the LFOs' trigger, at a start and at a restart */
  lfo_trigger(en, ei(d, e, LE_MELD_E_LFO1_RETRIGGER), ei(d, e, LE_MELD_E_LFO2_RETRIGGER));
  if (!restart) en->mix_set = 0; /* the first tick sets the mixer, then snaps the engine's lanes */
}

/* The gate closes; the Amp envelope releases unless it is in Trigger
 * mode or idle, the Mod envelope also holds its loops */
static void engine_release(le_meld* d, le_meld_engine* en, int32_t e) {
  en->gate = 0;
  const env_def a = amp_def(d, e, en->amp_dx, en->amp_sustain);
  const env_def m = mod_def(d, e, en->mod_dx, en->mod_sustain);
  env_release(&en->amp, &a);
  env_release(&en->mod, &m);
}

/* A stolen voice's engine: both envelopes enter their release whatever
 * their mode; the slot's fade ends the sound */
static void engine_kill(le_meld* d, le_meld_engine* en, int32_t e) {
  en->gate = 0;
  const env_def a = amp_def(d, e, en->amp_dx, en->amp_sustain);
  const env_def m = mod_def(d, e, en->mod_dx, en->mod_sustain);
  env_enter(&en->amp, ENV_RELEASE, &a);
  env_enter(&en->mod, ENV_RELEASE, &m);
}

/* ---- copies ---- */

static void b_push(le_meld_copy* cp, int32_t kind, int32_t key, int32_t from, int has_from,
                   uint64_t at) {
  if (cp->bq_n >= LE_MELD_BQ) return;
  cp->bq[cp->bq_n++] = (le_meld_bev){kind, key, from, has_from, at};
}

/* Engine B's part of a note (a start, a restart or a legato move), once
 * its delay has passed */
static void b_fire(le_meld* d, le_meld_voice* v, le_meld_copy* cp, const le_meld_bev* b) {
  le_meld_engine* en = &cp->e[1];
  if (b->kind == B_LEGATO) {
    if (ei(d, 1, LE_MELD_E_KEYTRACK)) engine_glide(d, en, 1, b->key);
    return;
  }
  engine_pitch(d, en, 1, b->key, b->from, b->has_from);
  engine_start(d, v, cp, 1, b->kind == B_RESTART);
}

/* A note starts on the copy. Its Random value is drawn, engine A's pitch
 * set; engine A starts at the copy's next sample and engine B once the
 * copy has played the Engine B delay. The control tick comes on that
 * first sample. */
static void copy_start(le_meld* d, le_meld_copy* cp, int32_t key) {
  cp->random = xs2_bipolar(&cp->rx, &cp->ry);
  for (int32_t e = 0; e < 2; ++e) {
    /* both engines run from here on, engine B silent until it starts */
    cp->e[e].live = 1;
    engine_types(d, &cp->e[e], e);
  }
  engine_pitch(d, &cp->e[0], 0, key, cp->glide_from, cp->has_glide);
  cp->a_trigger = cp->a_start = 1;
  /* the controllers start the note at their latest values */
  mm_ramp_snap(&cp->mod_wheel);
  mm_ramp_snap(&cp->pressure);
  cp->bq_n = 0;
  cp->count = 0;
  b_push(cp, B_START, key, cp->glide_from, cp->has_glide, 0);
  cp->tick_left = 1;
  le_meld_mix_note(&cp->mix);
}

/* A new key on a copy that plays on. A restart (not legato) restarts
 * engine A at once from its glide source, if the voice's start had one,
 * and engine B a delay later; legato glides both from where they are. A
 * new Random value either way. The control ticks keep their phase. */
static void copy_restart(le_meld* d, le_meld_voice* v, le_meld_copy* cp, int32_t key, int legato) {
  cp->random = xs2_bipolar(&cp->rx, &cp->ry);
  if (!legato) {
    engine_pitch(d, &cp->e[0], 0, key, cp->glide_from, cp->has_glide);
    engine_start(d, v, cp, 0, 1);
    b_push(cp, B_RESTART, key, cp->glide_from, cp->has_glide, cp->count);
  } else {
    if (ei(d, 0, LE_MELD_E_KEYTRACK)) engine_glide(d, &cp->e[0], 0, key);
    b_push(cp, B_LEGATO, key, 0, 0, cp->count);
  }
}

/* A release or a steal: engine B's pending part is dropped */
static void copy_release(le_meld* d, le_meld_copy* cp, int kill) {
  for (int32_t e = 0; e < 2; ++e) {
    if (kill) {
      engine_kill(d, &cp->e[e], e);
    } else {
      engine_release(d, &cp->e[e], e);
    }
  }
  cp->a_trigger = cp->a_start = 0;
  cp->bq_n = 0;
  cp->count = 0;
}

/* A gate open, or engine A's start still to come */
static int copy_gated(const le_meld_copy* cp) {
  return cp->e[0].gate || cp->e[1].gate || cp->a_trigger || cp->a_start;
}

/* Both Amp envelopes idle */
static int copy_idle(const le_meld_copy* cp) {
  return cp->e[0].amp.stage == ENV_IDLE && cp->e[1].amp.stage == ENV_IDLE;
}

/* ---- slots ---- */

static int slot_gated(const le_meld_voice* v) {
  for (int32_t c = 0; c < v->copies; ++c) {
    if (copy_gated(&v->c[c])) return 1;
  }
  return 0;
}

static int32_t slot_state(const le_meld_voice* v) {
  if (slot_gated(v)) return SLOT_HELD;
  if (!(v->fade >= MV_QUIET)) return SLOT_FREE;
  if (v->fade_left != 0) return SLOT_STEALING;
  return v->quiet < v->quiet_need ? SLOT_RELEASED : SLOT_FREE;
}

static int slot_free(const le_meld_voice* v) {
  if (slot_gated(v)) return 0;
  if (v->fade < MV_QUIET) return 1;
  return v->quiet >= v->quiet_need && v->fade_left == 0;
}

static void slot_key(le_meld_voice* v, const le_meld_key* k) {
  v->note = k->key;
  v->origin = k->origin;
  v->velocity = k->velocity;
}

static void slot_start(le_meld* d, le_meld_voice* v, const le_meld_key* k) {
  slot_key(v, k);
  v->fade = v->fade_to = 1.0f;
  v->fade_left = 0;
  v->cut = 0;
  v->started = 1;
  v->since = 0;
  /* The delay in samples, down to whole control ticks */
  const float delay =
      knob_value(knob_pos(vf(d, LE_MELD_ENGINE_B_DELAY), 0.0f, 10.0f, 4.0f), 0.0f, 10.0f, 4.0f) *
      (float)d->sample_rate;
  v->b_delay = (int32_t)((int64_t)delay & ~(int64_t)(LE_MELD_TICK - 1));
  if (v->born < 0) v->born = (int64_t)d->now;
  v->start = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  for (int32_t c = 0; c < v->copies; ++c) copy_start(d, &v->c[c], k->key);
}

/* A restart keeps the quiet count; legato keeps the fade too */
static void slot_restart(le_meld* d, le_meld_voice* v, const le_meld_key* k, int legato) {
  if (!legato) {
    v->fade = v->fade_to = 1.0f;
    v->fade_left = 0;
  }
  slot_key(v, k);
  for (int32_t c = 0; c < v->copies; ++c) copy_restart(d, v, &v->c[c], k->key, legato);
}

static void slot_release(le_meld* d, le_meld_voice* v) {
  v->fade = v->fade_to = 1.0f;
  v->fade_left = 0;
  for (int32_t c = 0; c < v->copies; ++c) copy_release(d, &v->c[c], 0);
  v->started = 0;
}

/* A steal: the gain falls linearly to 0 over the fade's length (1 ms),
 * from where it is */
static void slot_kill(le_meld* d, le_meld_voice* v) {
  for (int32_t c = 0; c < v->copies; ++c) copy_release(d, &v->c[c], 1);
  v->started = 0;
  v->fade_to = 0.0f;
  const uint64_t n = v->fade_len;
  if (n < 2 || v->fade == 0.0f) {
    v->fade = 0.0f;
    v->fade_left = 0;
    return;
  }
  v->fade_left = n - 1;
  v->fade_step = (0.0f - v->fade) / (float)(n - 1);
}

/* ---- the allocator ---- */

static int32_t slot_index(const le_meld* d, const le_meld_voice* v) {
  return (int32_t)(v - d->voices);
}

static int in_sustained(const le_meld* d, int32_t s) {
  for (int32_t i = 0; i < d->sustained_n; ++i) {
    if (d->sustained[i] == s) return 1;
  }
  return 0;
}

static void sustained_remove(le_meld* d, int32_t s) {
  int32_t n = 0;
  for (int32_t i = 0; i < d->sustained_n; ++i) {
    if (d->sustained[i] != s) d->sustained[n++] = d->sustained[i];
  }
  d->sustained_n = n;
}

/* CC64 below 64: the pedal lets go */
static void release_sustained(le_meld* d) {
  for (int32_t i = 0; i < d->sustained_n; ++i) slot_release(d, &d->voices[d->sustained[i]]);
  d->sustained_n = 0;
}

/* Segno: the allocator tells keys apart by origin as well as by number,
 * as Drift and Operator do, so one source's note-off leaves another
 * source's same key held. One source gives a key the same origin at
 * every strike, so a single source plays as matching by number alone. */
static int key_is(const le_meld_key* k, int32_t key, uint32_t origin) {
  return k->key == key && k->origin == origin;
}

static void keys_remove(le_meld_key* list, int32_t* n, int32_t key, uint32_t origin) {
  int32_t k = 0;
  for (int32_t i = 0; i < *n; ++i) {
    if (!key_is(&list[i], key, origin)) list[k++] = list[i];
  }
  *n = k;
}

static int keys_have(const le_meld_key* list, int32_t n, const le_meld_key* k) {
  for (int32_t i = 0; i < n; ++i) {
    if (key_is(&list[i], k->key, k->origin)) return 1;
  }
  return 0;
}

/* Mono's held keys: a key from one origin once, at most 16. */
static void stack_push(le_meld* d, const le_meld_key* k) {
  if (d->stack_n >= LE_MELD_HELD_MAX || keys_have(d->stack, d->stack_n, k)) return;
  d->stack[d->stack_n++] = *k;
}

/* The active voices that hold a place in the voice count. Segno: a
 * voice the cut fades holds none, so a note right after a cut (a device
 * or preset change, CC120, CC123) starts while the cut voices fade out. */
static int32_t placed(const le_meld* d) {
  int32_t n = 0;
  for (int32_t i = 0; i < d->active_n; ++i) n += !d->voices[d->active[i]].cut;
  return n;
}

/* Drops the voices that have become free from the active list. */
static void sweep(le_meld* d) {
  int32_t n = 0;
  for (int32_t i = 0; i < d->active_n; ++i) {
    const int32_t s = d->active[i];
    if (!slot_free(&d->voices[s])) {
      d->active[n++] = s;
    } else if (d->current == s) {
      d->current = -1;
    }
  }
  d->active_n = n;
}

/* The lowest slot number free, or the key's own */
static int32_t number_take(le_meld* d, const le_meld_key* k) {
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (d->number_on[i] && key_is(&d->number_key[i], k->key, k->origin)) return i;
  }
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (!d->number_on[i]) {
      d->number_on[i] = 1;
      d->number_key[i] = *k;
      return i;
    }
  }
  return LE_MELD_VOICE_SLOTS - 1;
}

/* The glide tracker's note-off (before the allocator's): the key leaves
 * the held list, the chord size follows the list down, and the key's slot
 * number is free */
static void glide_note_off(le_meld* d, int32_t key, uint32_t origin) {
  keys_remove(d->glide_keys, &d->glide_n, key, origin);
  if (d->chord > (uint64_t)d->glide_n) d->chord = (uint64_t)d->glide_n;
  if (d->glide_n == 0) d->chord_timer = 0;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (d->number_on[i] && key_is(&d->number_key[i], key, origin)) {
      d->number_on[i] = 0;
      break;
    }
  }
}

/* A voice's start: the unison count and its 1/sqrt(N) latched; the key
 * joins the glide tracker (the first held key starts the 15 ms chord
 * timer); a voice glides only when more keys are held than the chord the
 * timer measured, from the held key (count - 1) mod chord; the copies'
 * spread positions: unison copies among themselves, a single copy by its
 * slot number among the voice count */
static void voice_begin(le_meld* d, le_meld_voice* v, const le_meld_key* k) {
  v->copies = copies_per_note(d);
  v->gain = le_powf((float)v->copies, -0.5f);
  if (d->glide_n == 0) {
    d->chord_timer = (uint64_t)((float)d->sample_rate * 0.0149999997f) + 1;
    d->glide_keys[0] = *k;
    d->glide_n = 1;
  } else if (d->glide_n < LE_MELD_HELD_MAX && !keys_have(d->glide_keys, d->glide_n, k)) {
    d->glide_keys[d->glide_n++] = *k;
  }
  const int32_t number = number_take(d, k);
  int has = 0;
  int32_t from = 0;
  if (d->chord != 0 && (uint64_t)d->glide_n > d->chord) {
    from = d->glide_keys[((uint64_t)d->glide_n - 1) % d->chord].key;
    has = 1;
  }
  const int32_t n = live_count(d);
  for (int32_t c = 0; c < v->copies; ++c) {
    le_meld_copy* cp = &v->c[c];
    cp->position = v->copies >= 2 ? spread_position(c, v->copies) : spread_position(number % n, n);
    cp->spread = cp->position * vf(d, LE_MELD_SPREAD);
    cp->glide_from = from;
    cp->has_glide = has;
    /* the LFOs at the note on: a free-running one takes its phase from the
     * voice's clock, and the rate callbacks run again at the next
     * sample */
    for (int32_t e = 0; e < 2; ++e) {
      lfo_note_on(&cp->e[e], d, v);
      cp->e[e].lfo1.in.rate = NAN;
      cp->e[e].lfo2.in.rate = NAN;
    }
  }
}

static void live_note_on(le_meld* d, const le_meld_key* k);

/* A key a held voice already plays, from the same origin, restarts it
 * (unless only the pedal holds it); in Mono with Legato every key moves
 * the current voice: legato while it is held by a key other than this
 * one, else a restart */
static int note_same(le_meld* d, const le_meld_key* k) {
  int32_t found = -1;
  for (int32_t i = d->active_n - 1; i >= 0; --i) {
    const int32_t s = d->active[i];
    const le_meld_voice* v = &d->voices[s];
    if (v->note == k->key && v->origin == k->origin && slot_state(v) == SLOT_HELD) {
      found = s;
      break;
    }
  }
  if (!mono_legato(d)) {
    if (found < 0 || in_sustained(d, found)) return 0;
    slot_restart(d, &d->voices[found], k, 0);
    return 1;
  }
  if (d->current < 0 && found < 0) return 0;
  if (d->current < 0) d->current = found;
  stack_push(d, k);
  const int32_t cur = d->current;
  le_meld_voice* v = &d->voices[cur];
  int legato = 0;
  if (k->key != v->note && slot_state(v) == SLOT_HELD) legato = !in_sustained(d, cur);
  sustained_remove(d, cur);
  slot_restart(d, v, k, legato);
  return 1;
}

/* Below the voice count (or Mono with no current voice), the first free
 * slot starts the note */
static int note_free(le_meld* d, const le_meld_key* k) {
  if (!(placed(d) < voice_count(d) || (live_count(d) == 1 && d->current < 0))) return 0;
  le_meld_voice* v = NULL;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS && v == NULL; ++i) {
    if (slot_state(&d->voices[i]) == SLOT_FREE) v = &d->voices[i];
  }
  if (v == NULL) return 0;
  voice_begin(d, v, k);
  slot_start(d, v, k);
  if (slot_state(v) == SLOT_FREE) return 0;
  const int32_t s = slot_index(d, v);
  if (d->active_n < LE_MELD_VOICE_SLOTS) d->active[d->active_n++] = s;
  if (live_count(d) == 1) {
    d->current = s;
    stack_push(d, k);
  }
  return 1;
}

/* As many voices as the count is exceeded by, plus one, start their
 * steal fade: released voices first, then held ones, oldest first; voices
 * already fading do not count. True when enough were found. */
static int steal(le_meld* d) {
  const int32_t count = voice_count(d), n = placed(d);
  const int32_t need = n >= count ? n - count + 1 : 0;
  int32_t stolen = 0;
  for (int32_t i = 0; i < need; ++i) {
    int32_t victim = -1;
    for (int32_t j = 0; j < d->active_n && victim < 0; ++j) {
      if (slot_state(&d->voices[d->active[j]]) == SLOT_RELEASED) victim = d->active[j];
    }
    for (int32_t j = 0; j < d->active_n && victim < 0; ++j) {
      if (slot_state(&d->voices[d->active[j]]) == SLOT_HELD) victim = d->active[j];
    }
    if (victim < 0) continue;
    sustained_remove(d, victim);
    slot_kill(d, &d->voices[victim]);
    d->stolen++;
    stolen++;
  }
  return stolen == need;
}

/* The note waits, newest first, for the stolen voices' fade; without
 * enough voices to steal it is dropped. A full queue drops its oldest note
 * and steals nothing. */
static void note_queue(le_meld* d, const le_meld_key* k) {
  if (d->queue_n < LE_MELD_HELD_MAX) {
    if (!steal(d)) return;
  } else {
    d->queue_n--;
  }
  memmove(d->queue + 1, d->queue, sizeof(le_meld_key) * (size_t)d->queue_n);
  d->queue[0] = *k;
  d->queue_n++;
}

static void live_note_on(le_meld* d, const le_meld_key* k) {
  sweep(d);
  keys_remove(d->queue, &d->queue_n, k->key, k->origin);
  if (!note_same(d, k) && !note_free(d, k)) note_queue(d, k);
  d->last_velocity = k->velocity;
}

/* A note off: the key leaves the queue and Mono's held keys; the newest
 * held voice that plays it from its origin returns legato to the newest
 * key still held (Mono's current voice, at the last note-on's velocity),
 * else waits for the pedal or releases */
static void live_note_off(le_meld* d, int32_t key, uint32_t origin) {
  keys_remove(d->queue, &d->queue_n, key, origin);
  keys_remove(d->stack, &d->stack_n, key, origin);
  for (int32_t i = d->active_n - 1; i >= 0; --i) {
    const int32_t s = d->active[i];
    le_meld_voice* v = &d->voices[s];
    if (v->note != key || v->origin != origin || slot_state(v) != SLOT_HELD) continue;
    if (live_count(d) == 1 && s == d->current && d->stack_n > 0) {
      le_meld_key back = d->stack[d->stack_n - 1];
      back.velocity = d->last_velocity;
      slot_restart(d, v, &back, 1);
    } else if (d->sustain_n > 0) {
      if (!in_sustained(d, s) && d->sustained_n < LE_MELD_SUSTAIN_MAX) {
        d->sustained[d->sustained_n++] = s;
      }
    } else {
      slot_release(d, v);
    }
    break;
  }
  sweep(d);
}

/* While voices are below the count, the oldest waiting note starts */
static void drain(le_meld* d) {
  const int32_t n = d->queue_n;
  for (int32_t i = 0; i < n && d->queue_n > 0; ++i) {
    if (voice_count(d) <= placed(d)) break;
    const le_meld_key k = d->queue[--d->queue_n];
    live_note_on(d, &k);
  }
}

/* ---- the device's notes ---- */

static void on_remove(le_meld* d, int32_t i) {
  memmove(d->on + i, d->on + i + 1, sizeof(le_meld_key) * (size_t)(d->on_n - i - 1));
  d->on_n--;
}

int32_t le_meld_note_on(le_meld* d, uint32_t origin, int32_t note, float velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  if (!chord) le_meld_note_off(d, origin);
  if (d->on_n == LE_MELD_HELD_MAX) {
    /* Segno: a 17th key held: the oldest leaves the table, and it ends as
     * its note-off would, since the note-off that comes later finds
     * nothing. Left in Mono's held keys and the glide tracker, it would
     * hold the voice for good. */
    const le_meld_key old = d->on[0];
    on_remove(d, 0);
    glide_note_off(d, old.key, old.origin);
    live_note_off(d, old.key, old.origin);
  }
  /* Velocity / 127 */
  const le_meld_key k = {note, velocity / 127.0f, origin};
  d->on[d->on_n++] = k;
  live_note_on(d, &k);
  return 0;
}

void le_meld_note_off(le_meld* d, uint32_t origin) {
  if (d == NULL) return;
  for (int32_t i = d->on_n - 1; i >= 0; --i) {
    if (i >= d->on_n || d->on[i].origin != origin) continue;
    const int32_t key = d->on[i].key;
    on_remove(d, i);
    /* The glide tracker hears the note-off first */
    glide_note_off(d, key, origin);
    live_note_off(d, key, origin);
  }
}

int32_t le_meld_sustain(le_meld* d, uint32_t origin, int on) {
  if (d == NULL) return -1;
  int32_t at = -1;
  for (int32_t i = 0; i < d->sustain_n; ++i) {
    if (d->sustain[i] == origin) at = i;
  }
  if (!on) {
    if (at >= 0) {
      d->sustain[at] = d->sustain[--d->sustain_n];
      if (d->sustain_n == 0) release_sustained(d);
    }
    return 0;
  }
  if (at >= 0) return 0;
  if (d->sustain_n >= LE_MELD_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  return 0;
}

/* A new mod wheel or pressure value reaches every slot's copies, as many
 * as the slot's last note started: each smoother moves to it over its
 * length, or jumps there while its note's first sample is still to come.
 * This is Live's behaviour and is intended: the copies past the slot's
 * last note keep their old value, and a later note with more unison
 * copies starts them there. */
static void controller_to_copies(le_meld* d, int32_t kind, float value) {
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    le_meld_voice* v = &d->voices[i];
    for (int32_t c = 0; c < v->copies; ++c) {
      le_meld_copy* cp = &v->c[c];
      mm_ramp* r = kind == LE_SYNTH_MOD ? &cp->mod_wheel : &cp->pressure;
      if (cp->a_trigger) {
        mm_ramp_jump(r, value);
      } else {
        mm_ramp_set(r, value, kind == LE_SYNTH_MOD ? d->mod_wheel_len : d->pressure_len);
      }
    }
  }
}

void le_meld_expression(le_meld* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  const float lo = kind == LE_SYNTH_BEND ? -1.0f : 0.0f;
  value = clampf(value, lo, 1.0f);
  if (kind == LE_SYNTH_BEND) {
    d->bend = value;
  } else if (kind == LE_SYNTH_SLIDE) {
    d->slide = value;
  } else if (kind == LE_SYNTH_MOD || kind == LE_SYNTH_PRESSURE) {
    controller_to_copies(d, kind, value);
  }
}

void le_meld_release_matching(le_meld* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  const int32_t pedal = d->sustain_n;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) d->sustain[i] = d->sustain[--d->sustain_n];
  }
  if (pedal > 0 && d->sustain_n == 0) release_sustained(d);
  for (int32_t i = d->on_n - 1; i >= 0; --i) {
    if (i < d->on_n && (d->on[i].origin & mask) == value) le_meld_note_off(d, d->on[i].origin);
  }
}

int32_t le_meld_held(const le_meld* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < d->on_n; ++i) {
    if (d->on[i].origin == origin) return 1;
  }
  return 0;
}

/* CC120 / CC123: the queue, Mono's held keys and the pedal's voices are
 * dropped and every voice fades. The note trackers clear too, as no
 * note-off follows [Segno]. Segno: the fading voices give up their places
 * (placed) and Mono's current voice, so the next note starts at once. */
void le_meld_cut(le_meld* d) {
  if (d == NULL) return;
  d->queue_n = 0;
  d->sustained_n = 0;
  d->stack_n = 0;
  for (int32_t i = 0; i < d->active_n; ++i) {
    le_meld_voice* v = &d->voices[d->active[i]];
    slot_kill(d, v);
    v->cut = 1;
  }
  d->current = -1;
  d->sustain_n = 0;
  d->on_n = 0;
  d->glide_n = 0;
  d->chord = d->chord_timer = 0;
  memset(d->number_on, 0, sizeof(d->number_on));
  d->bend = d->slide = 0.0f;
  controller_to_copies(d, LE_SYNTH_MOD, 0.0f);
  controller_to_copies(d, LE_SYNTH_PRESSURE, 0.0f);
}

void le_meld_share_clock(le_meld* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

/* The first sounding (held or released) voice in start order, only one let
 * go (released, or held on by sustain) when `released`, or -1. */
static int32_t oldest_sounding(const le_meld* d, int released) {
  for (int32_t i = 0; i < d->active_n; ++i) {
    const int32_t s = d->active[i];
    const int32_t st = slot_state(&d->voices[s]);
    if (st == SLOT_RELEASED) return s;
    if (st == SLOT_HELD && (!released || in_sustained(d, s))) return s;
  }
  return -1;
}

uint64_t le_meld_oldest(const le_meld* d, int released) {
  if (d == NULL) return UINT64_MAX;
  const int32_t s = oldest_sounding(d, released);
  return s < 0 ? UINT64_MAX : d->voices[s].start;
}

int32_t le_meld_fade_oldest(le_meld* d, int released) {
  if (d == NULL) return 0;
  const int32_t s = oldest_sounding(d, released);
  if (s < 0) return 0;
  le_meld_voice* v = &d->voices[s];
  sustained_remove(d, s);
  slot_kill(d, v);
  d->stolen++;
  return v->copies;
}

int32_t le_meld_active(const le_meld* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < d->active_n; ++i) {
    const le_meld_voice* v = &d->voices[d->active[i]];
    const int32_t st = slot_state(v);
    if (st == SLOT_HELD || st == SLOT_RELEASED) n += v->copies;
  }
  return n;
}

int32_t le_meld_fading(const le_meld* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < d->active_n; ++i) {
    const le_meld_voice* v = &d->voices[d->active[i]];
    if (slot_state(v) == SLOT_STEALING) n += v->copies;
  }
  return n;
}

int32_t le_meld_voices_added(const le_meld* d, int32_t more, int32_t note, float velocity) {
  (void)note;
  (void)velocity;
  const int32_t copies = copies_per_note(d);
  return le_voices_added(le_meld_active(d) + more, copies, voice_count(d) * copies);
}

int32_t le_meld_voices_kept(const le_meld* d) {
  return le_meld_active(d);
}

void le_meld_set_voice_limit(le_meld* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  const int32_t most = LE_MELD_VOICE_SLOTS * LE_MELD_COPIES;
  d->voice_limit = limit > most ? most : limit;
  while (le_meld_active(d) > d->voice_limit) {
    if (!le_meld_fade_oldest(d, 0)) break;
  }
}

/* ---- the control tick ---- */

/* The matrix's two results per target: the adding sum and the gain
 * product. */
typedef struct mv_mods {
  float sum[LE_MELD_MOD_TARGETS];
  float prod[LE_MELD_MOD_TARGETS];
} mv_mods;

/* The sources past the device's 19 (sources 19 and 20): each engine's own
 * note, (n - 60) / 12, which the Note routes into the targets other than
 * the pitch's read. */
enum { S_PITCH_A = LE_MELD_MOD_SOURCES, S_PITCH_B, MV_SOURCES };

/* One engine's targets from the sources (bipolar sb, unipolar su): per
 * target the sum of amount x source and the product of max(1 + amount x
 * unipolar - max(amount, 0), 0), in the route order. The Note source is
 * routed by target: into Pitch or Pitch Quant it takes a quarter of its
 * amount (48 semitones a unit, so an amount of 1 tracks the key), into
 * Detune it is the played note, and into any other target it is the
 * engine's own note. Into Filter Freq its amount spans -0.1..0.1 rather
 * than -1..1, so an amount of 1 moves the filter one octave per octave (the
 * knob spans ten). Bend and Note Bend into Pitch leave the list for the
 * bend (mv_bend). Within a target the sources keep the order they were set
 * in, the source order for a preset. */
static void eval_matrix(const le_meld* d, int32_t e, const float* sb, const float* su,
                        mv_mods* m) {
  for (int32_t t = 0; t < LE_MELD_MOD_TARGETS; ++t) {
    m->sum[t] = 0.0f;
    m->prod[t] = 1.0f;
  }
  for (int32_t i = 0; i < d->route_n[e]; ++i) {
    const le_meld_route* r = &d->routes[e][i];
    int32_t s = r->source;
    float a = r->amount;
    if (r->target == T_PITCH && (s == S_BEND || s == S_NOTE_BEND)) continue;
    if (s == S_NOTE) {
      if (r->target == T_PITCH || r->target == T_PITCH_QUANT) {
        a = a * 0.25f;
      } else if (r->target != T_DETUNE) {
        s = e == 0 ? S_PITCH_A : S_PITCH_B;
        if (r->target == T_FILTER_FREQ) a = a * 0.100000001f;
      }
    }
    m->sum[r->target] = m->sum[r->target] + a * sb[s];
    m->prod[r->target] *= fmaxf(fmaf(a, su[s], 1.0f) - fmaxf(a, 0.0f), 0.0f);
  }
}

/* The bend of engine e in semitones: Bend and Note Bend through their
 * amounts into Pitch, 48 semitones per unit, into the pitch object */
static float mv_bend(const le_meld* d, int32_t e, const float* sb) {
  float ab = 0.0f, an = 0.0f;
  for (int32_t i = 0; i < d->route_n[e]; ++i) {
    const le_meld_route* r = &d->routes[e][i];
    if (r->target != T_PITCH) continue;
    if (r->source == S_BEND) ab = r->amount;
    if (r->source == S_NOTE_BEND) an = r->amount;
  }
  return fmaf(ab, sb[S_BEND], an * sb[S_NOTE_BEND]) * 48.0f;
}

static float unipolar(float b) { return fmaxf(0.0f, 0.5f * b + 0.5f); }

static float sat01(float x) { return clampf(x, 0.0f, 1.0f); }

/* The copy's sources that are not the engines': velocity and note from
 * the note's start, bend, pressure, slide, mod wheel, Random, Spread. */
static void note_sources(const le_meld* d, const le_meld_voice* v, const le_meld_copy* cp,
                         float* sb, float* su) {
  sb[S_VELOCITY] = v->velocity - (1.0f - v->velocity);
  su[S_VELOCITY] = v->velocity;
  sb[S_NOTE] = ((float)v->note - 60.0f) / 12.0f;
  su[S_NOTE] = sat01((float)v->note / 120.0f);
  sb[S_BEND] = d->bend;
  su[S_BEND] = 0.5f * d->bend + 0.5f;
  sb[S_NOTE_BEND] = 0.0f;
  su[S_NOTE_BEND] = 0.5f;
  sb[S_PRESSURE] = su[S_PRESSURE] = cp->pressure.cur;
  sb[S_SLIDE] = su[S_SLIDE] = d->slide;
  sb[S_MOD_WHEEL] = su[S_MOD_WHEEL] = cp->mod_wheel.cur;
  sb[S_RANDOM] = cp->random;
  su[S_RANDOM] = 0.5f * cp->random + 0.5f;
  sb[S_SPREAD] = cp->spread;
  su[S_SPREAD] = unipolar(cp->spread);
}

/* A knob's position, linear: (value - min) / range held to 0..1. The
 * targets add the matrix's sum to it. */
static float knob_lin(float v, float min, float range) { return clamp01((v - min) / range); }

/* The note the pitch object plays from its input (the glide's key plus
 * the bend): Pitch Quant's semitones rounded, Transpose (or Scale Degrees),
 * then the octaves, without a scale. Segno adds Scale Degrees and
 * Transpose both (Live takes one by the scale setting) */
static float pitch_note(const le_meld* d, int32_t e, float in, float quant_st) {
  const int32_t semis = ei(d, e, LE_MELD_E_TRANSPOSE) + ei(d, e, LE_MELD_E_SCALE_DEGREES);
  const float n = (roundf(quant_st) + (float)semis) + in;
  return n + (float)(ei(d, e, LE_MELD_E_OCTAVES) * 12);
}

/* The oscillator's frequency, note and ratio, set at each control tick
 * from the pitch object (hz = detune ratio x Pitch ratio x 440 x
 * 2^((note - 69) / 12)), with the macros the callbacks last gave it. */
static void osc_pitch(le_meld_engine* en, float hz, float note, float ratio) {
  en->osc_hz = hz;
  en->osc_note = note;
  en->osc_ratio = ratio;
  en->osc_set = 1;
  le_meld_osc_set(&en->osc, hz, note, ratio, en->osc_m1, en->osc_m2);
}

/* A new time reaches a running stage: the rest of the way, (1 - x), over
 * the new time: n = trunc(rate (1 - x) t) steps of (1 - x) / n; fewer than
 * one, or x at the end, ends the stage at its next step. This holds for
 * the Amp envelope's attack, decay and release, and the Mod envelope's
 * decay and release. */
static void env_retime(le_meld_env* e, int32_t stage, float seconds, float rate) {
  const int on = stage == ENV_RELEASE ? (e->stage == ENV_RELEASE || e->stage == ENV_TAIL)
                                      : e->stage == stage;
  if (!on) return;
  const float x = e->x;
  const float rest = 1.0f - x;
  const uint64_t n = lfo_count(rate * (rest * seconds));
  if (n + 1u < 2u || x == 1.0f) {
    e->left = 0;
    e->x = 1.0f;
  } else {
    e->step = rest / (float)n;
    e->left = (int32_t)n;
  }
}

/* A new sustain reaches a running decay (its end) or sustain, in both
 * envelopes. */
static void env_resustain(le_meld_env* e, float sustain, float peak) {
  if (e->stage == ENV_SUSTAIN) {
    e->start = sustain;
    e->delta = 0.0f;
  } else if (e->stage == ENV_DECAY) {
    e->start = peak;
    e->delta = sustain - peak;
  }
}

/* The setters run when their value changes, on the running stages too. */
static void env_changes(le_meld* d, le_meld_engine* en, int32_t e, const float* amp,
                        const float* mod, float amp_sus, float mod_sus) {
  const float fs = (float)d->sample_rate;
  static const int32_t kStage[3] = {ENV_ATTACK, ENV_DECAY, ENV_RELEASE};
  for (int i = 0; i < 3; ++i) {
    if (en->amp_dx[i] != amp[i]) env_retime(&en->amp, kStage[i], en->amp_dx[i], fs);
    if (en->mod_dx[i] != mod[i]) env_retime(&en->mod, kStage[i], en->mod_dx[i], fs * 0.0625f);
  }
  if (en->amp_sustain != amp_sus) env_resustain(&en->amp, en->amp_sustain, 1.0f);
  if (en->mod_sustain != mod_sus) {
    env_resustain(&en->mod, en->mod_sustain, envf(d, e, LE_MELD_E_MOD_PEAK));
  }
}

/* The Amp and Mod envelopes' times and sustains from the matrix. */
static void env_targets(le_meld* d, le_meld_copy* cp, le_meld_engine* en, int32_t e,
                        const float* s, const float* p) {
  float amp_old[3], mod_old[3];
  memcpy(amp_old, en->amp_dx, sizeof(amp_old));
  memcpy(mod_old, en->mod_dx, sizeof(mod_old));
  const float amp_sus_old = en->amp_sustain, mod_sus_old = en->mod_sustain;
  en->amp_dx[0] = env_time(&en->amp_tpos[0], &en->amp_tval[0], envf(d, e, LE_MELD_E_AMP_ATTACK),
                             s[T_AMP_ATTACK], 1);
  en->amp_dx[1] = env_time(&en->amp_tpos[1], &en->amp_tval[1], envf(d, e, LE_MELD_E_AMP_DECAY),
                             s[T_AMP_DECAY], 0);
  en->amp_dx[2] = env_time(&en->amp_tpos[2], &en->amp_tval[2], envf(d, e, LE_MELD_E_AMP_RELEASE),
                             s[T_AMP_RELEASE], 0);
  en->mod_dx[0] = env_time(&en->mod_tpos[0], &en->mod_tval[0], envf(d, e, LE_MELD_E_MOD_ATTACK),
                             s[T_MOD_ATTACK], 1);
  en->mod_dx[1] = env_time(&en->mod_tpos[1], &en->mod_tval[1], envf(d, e, LE_MELD_E_MOD_DECAY),
                             s[T_MOD_DECAY], 0);
  en->mod_dx[2] = env_time(&en->mod_tpos[2], &en->mod_tval[2], envf(d, e, LE_MELD_E_MOD_RELEASE),
                             s[T_MOD_RELEASE], 0);
  /* fit: the sustains are gain targets (the Amp Sustain render) */
  en->amp_sustain = amp_sustain(envf(d, e, LE_MELD_E_AMP_SUSTAIN), p[T_AMP_SUSTAIN]);
  en->mod_sustain = clamp01(envf(d, e, LE_MELD_E_MOD_SUSTAIN) * p[T_MOD_SUSTAIN]);
  if (e == 1 && vi(d, LE_MELD_LINK_ENVELOPES)) {
    /* fit: linked, engine B's envelopes take engine A's values as the
     * matrix moved them (Vertical Bass: B's release follows A's) */
    const le_meld_engine* a = &cp->e[0];
    memcpy(en->amp_dx, a->amp_dx, sizeof(en->amp_dx));
    memcpy(en->mod_dx, a->mod_dx, sizeof(en->mod_dx));
    en->amp_sustain = a->amp_sustain;
    en->mod_sustain = a->mod_sustain;
  }
  env_changes(d, en, e, amp_old, mod_old, amp_sus_old, mod_sus_old);
}

/* The mixer: tone, volume, pan and the Volume target's gain, each set when
 * it changes; the engine's first setting (at its start) starts its lanes.
 * Tone and Pan are fmaf(clamp01(p + sum), 2, -1), Volume fmaf(p, 74, -50),
 * the Volume target's gain the matrix's product. */
static void mix_targets(le_meld* d, le_meld_copy* cp, le_meld_engine* en, int32_t e,
                        const float* s, const float* p) {
  const float tone =
      fmaf(clamp01(knob_lin(ef(d, e, LE_MELD_E_TONE), -1.0f, 2.0f) + s[T_TONE]), 2.0f, -1.0f);
  const float pan =
      fmaf(clamp01(knob_lin(ef(d, e, LE_MELD_E_PAN), -1.0f, 2.0f) + s[T_PAN]), 2.0f, -1.0f);
  const float volume = fmaf(knob_lin(ef(d, e, LE_MELD_E_VOLUME), -50.0f, 74.0f), 74.0f, -50.0f);
  const float vmod = p[T_VOLUME];
  if (!en->mix_set || tone != en->mix_tone) le_meld_mix_set_tone(&cp->mix, e, tone);
  if (!en->mix_set || volume != en->mix_volume) le_meld_mix_set_volume(&cp->mix, e, volume);
  if (!en->mix_set || pan != en->mix_pan) le_meld_mix_set_pan(&cp->mix, e, pan);
  if (!en->mix_set || vmod != en->mix_vmod) le_meld_mix_set_vmod(&cp->mix, e, vmod);
  en->mix_tone = tone;
  en->mix_volume = volume;
  en->mix_pan = pan;
  en->mix_vmod = vmod;
  if (!en->mix_set) le_meld_mix_start(&cp->mix, e);
  en->mix_set = 1;
}

/* Filter Freq's knob: a position p in log2 Hz, a = log2 20 and b = log2
 * 20480 - a, read back as 2^(a + b p) through the polynomial power of
 * two (20.0000954 to 20480.0977 Hz). Both in float: log2f(20) is
 * 4.32192802 and log2f(20480) - log2f(20) exactly 10. */
static void filter_span(float* a, float* b) {
  *a = 4.32192802f;
  *b = 10.0f;
}

static float filter_pos(float hz) {
  float a, b;
  filter_span(&a, &b);
  return (le_log2f(hz) - a) / b;
}

/* The Filter Freq target's Hz at position `pos` (the knob plus the
 * matrix's sum, held to 0..1). The engine keeps the last position and its
 * Hz, starting from the default's: a filter at 20480 Hz that the matrix
 * never moves plays 20480 Hz, one the matrix moves to the top plays
 * 20480.0977. */
static float filter_hz(le_meld_engine* en, float pos) {
  if (pos != en->ff_pos) {
    float a, b;
    filter_span(&a, &b);
    en->ff_pos = pos;
    en->ff_hz = mm_exp2(fmaf(pos, b, a));
  }
  return en->ff_hz;
}

/* The matrix's results reach engine e's targets as Live's Meld delivers
 * them: at the start of the copy's next sample, or at once on the note's
 * first tick. The pitch object takes them for the next control tick; the
 * oscillator's macros, the filter, the envelopes, the LFOs and the mixer
 * at once. Detune fmaf(p + sum, 1, -0.5) into the ratio 2^(d / 12); Pitch
 * 48 x sum semitones and their ratio; Pitch Quant 48 x sum; the macros
 * clamp01(p + sum); Filter Freq filter_hz(clamp01(p + sum)), p =
 * filter_pos(f), and its macros likewise. */
static void engine_targets(le_meld* d, le_meld_copy* cp, int32_t e) {
  le_meld_engine* en = &cp->e[e];
  const float* s = en->msum;
  const float* p = en->mprod;
  en->pending = 0;
  const float det = fmaf(knob_lin(ef(d, e, LE_MELD_E_DETUNE), -0.5f, 1.0f) + s[T_DETUNE], 1.0f,
                         -0.5f);
  en->det_ratio = mm_exp2(det / 12.0f);
  en->pm_st = s[T_PITCH] * 48.0f;
  en->pm_ratio = mm_exp2(en->pm_st / 12.0f);
  en->quant_st = s[T_PITCH_QUANT] * 48.0f;
  const float m1 = clamp01(ef(d, e, LE_MELD_E_OSC_MACRO1) + s[T_OSC_M1]);
  const float m2 = clamp01(ef(d, e, LE_MELD_E_OSC_MACRO2) + s[T_OSC_M2]);
  if (m1 != en->osc_m1 || m2 != en->osc_m2) {
    en->osc_m1 = m1;
    en->osc_m2 = m2;
    if (en->osc_set) le_meld_osc_set(&en->osc, en->osc_hz, en->osc_note, en->osc_ratio, m1, m2);
  }
  if (ei(d, e, LE_MELD_E_FILTER_ON)) {
    const float pos = clamp01(filter_pos(ef(d, e, LE_MELD_E_FILTER_FREQ)) + s[T_FILTER_FREQ]);
    const float f1 = clamp01(ef(d, e, LE_MELD_E_FILTER_MACRO1) + s[T_FILTER_M1]);
    const float f2 = clamp01(ef(d, e, LE_MELD_E_FILTER_MACRO2) + s[T_FILTER_M2]);
    if (en->filter.type != ei(d, e, LE_MELD_E_FILTER_TYPE)) {
      le_meld_filter_set_type(&en->filter, ei(d, e, LE_MELD_E_FILTER_TYPE));
      en->flt_set = 0;
    }
    if (!en->flt_set || pos != en->flt_pos || f1 != en->flt_m1 || f2 != en->flt_m2) {
      le_meld_filter_set(&en->filter, filter_hz(en, pos), f1, f2);
      if (!en->flt_set) le_meld_filter_snap(&en->filter);
      en->flt_pos = pos;
      en->flt_m1 = f1;
      en->flt_m2 = f2;
      en->flt_set = 1;
    }
  }
  env_targets(d, cp, en, e, s, p);
  lfo_apply_engine(en, d, e);
  mix_targets(d, cp, en, e, s, p);
}

static void flush_targets(le_meld* d, le_meld_copy* cp) {
  for (int32_t e = 0; e < 2; ++e) {
    if (cp->e[e].pending) engine_targets(d, cp, e);
  }
}

static void store_mods(le_meld_engine* en, const mv_mods* m) {
  memcpy(en->msum, m->sum, sizeof(en->msum));
  memcpy(en->mprod, m->prod, sizeof(en->mprod));
  en->pending = 1;
}

/* The copy's first sample, before engine A starts: the matrix runs with
 * the engines' sources at (0, unipolar 1) and its results reach the
 * targets before the start (the callbacks run first). */
static void note_start_pass(le_meld* d, le_meld_voice* v, le_meld_copy* cp) {
  float sb[MV_SOURCES], su[MV_SOURCES];
  for (int32_t k = 0; k < S_VELOCITY; ++k) {
    sb[k] = 0.0f;
    su[k] = 1.0f;
  }
  note_sources(d, v, cp, sb, su);
  for (int32_t e = 0; e < 2; ++e) {
    le_meld_engine* en = &cp->e[e];
    const float n = en->pm_st + pitch_note(d, e, en->pitch + en->bend, en->quant_st);
    sb[S_PITCH_A + e] = (n + -60.0f) / 12.0f;
    su[S_PITCH_A + e] = clamp01(n / 120.0f);
  }
  for (int32_t e = 0; e < 2; ++e) {
    mv_mods m;
    eval_matrix(d, e, sb, su, &m);
    store_mods(&cp->e[e], &m);
  }
}

/* The copy's control tick: the controller smoothers' steps, each engine's
 * tick (the Mod envelope, LFO 1, LFO 2, then the oscillator's pitch from
 * the pitch object), the sources
 * read after it, the matrix, the bend. The matrix's results reach the
 * targets at the next sample, or now on the note's first tick (`first`). */
static void tick_copy(le_meld* d, le_meld_voice* v, le_meld_copy* cp, int first) {
  float sb[MV_SOURCES], su[MV_SOURCES];
  mm_ramp_tick(&cp->mod_wheel);
  mm_ramp_tick(&cp->pressure);
  note_sources(d, v, cp, sb, su);
  float in[2];
  for (int32_t e = 0; e < 2; ++e) {
    le_meld_engine* en = &cp->e[e];
    const int32_t o = e * 5;
    float y;
    if (env_run(&en->mod, &y)) {
      const env_def m = mod_def(d, e, en->mod_dx, en->mod_sustain);
      env_end(&en->mod, &m);
    }
    en->mod.y = y;
    lfo1_tick(&en->lfo1);
    lfo2_tick(&en->lfo2);
    const float g = pitch_tick(en, ei(d, e, LE_MELD_E_GLIDE_MODE));
    in[e] = g + en->bend;
    const float note =
        pitch_note(d, e, ei(d, e, LE_MELD_E_KEYTRACK) ? in[e] : 60.0f, en->quant_st);
    const float ratio = en->det_ratio * en->pm_ratio;
    const float hz = ratio * (mm_exp2((note + -69.0f) / 12.0f) * 440.0f);
    if (en->osc.type != ei(d, e, LE_MELD_E_OSC_TYPE)) {
      le_meld_osc_set_type(&en->osc, ei(d, e, LE_MELD_E_OSC_TYPE));
      en->osc_set = 0;
    }
    if (ei(d, e, LE_MELD_E_ON)) osc_pitch(en, hz, note, ratio);
    /* the sources: the Amp envelope as this sample left it, the Mod
     * envelope and the LFOs as this tick did */
    sb[o + 0] = su[o + 0] = en->amp.y;
    sb[o + 1] = su[o + 1] = en->mod.y;
    sb[o + 2] = en->lfo1.gen;
    sb[o + 3] = en->lfo1.fx_out[1];
    sb[o + 4] = en->lfo2.out;
    su[o + 2] = unipolar(sb[o + 2]);
    su[o + 3] = unipolar(sb[o + 3]);
    su[o + 4] = unipolar(sb[o + 4]);
  }
  /* each engine's note: its key, bend, Pitch Quant, Transpose, octaves and
   * Pitch's semitones */
  for (int32_t e = 0; e < 2; ++e) {
    const le_meld_engine* en = &cp->e[e];
    const float n = en->pm_st + pitch_note(d, e, in[e], en->quant_st);
    sb[S_PITCH_A + e] = (n + -60.0f) / 12.0f;
    su[S_PITCH_A + e] = clamp01(n / 120.0f);
  }
  for (int32_t e = 0; e < 2; ++e) {
    mv_mods m;
    eval_matrix(d, e, sb, su, &m);
    store_mods(&cp->e[e], &m);
  }
  for (int32_t e = 0; e < 2; ++e) cp->e[e].bend = mv_bend(d, e, sb);
  if (first) flush_targets(d, cp);
  /* an engine whose mixer has not started takes its mixer values now */
  for (int32_t e = 0; e < 2; ++e) {
    le_meld_engine* en = &cp->e[e];
    if (!en->mix_set) mix_targets(d, cp, en, e, en->msum, en->mprod);
  }
  /* an engine's start snaps its oscillator and filter after this tick:
   * engine A's on the note's first sample, engine B's once its delay has
   * passed (through a second event list) */
  for (int32_t e = 0; e < 2; ++e) {
    const int fresh = e == 0 ? v->since == 0 : v->since == v->b_delay;
    if (!fresh) continue;
    le_meld_osc_snap(&cp->e[e].osc);
    if (ei(d, e, LE_MELD_E_FILTER_ON)) le_meld_filter_snap(&cp->e[e].filter);
  }
}

/* ---- rendering ---- */

/* The device's Drive and Limiter, read once per render. */
typedef struct mv_stage {
  float drive;
  int32_t limiter;
} mv_stage;

/* One sample of a copy, in the order Live's Meld uses: engine A's
 * start, engine B's events whose delay has passed, both Amp envelopes'
 * steps, the control tick (every 16 samples from the note's first), then
 * the engines' outputs (oscillator x Amp envelope, then the filter) into
 * the mixer. */
static void copy_sample(le_meld* d, le_meld_voice* v, le_meld_copy* cp, const mv_stage* st,
                        float* out_l, float* out_r) {
  /* the copy's drive and limiter take the device's values (before engine
   * A's start, which snaps the drive) */
  le_meld_mix_set_drive(&cp->mix, st->drive);
  le_meld_mix_set_limiter(&cp->mix, st->limiter);
  /* the note's first sample: the note-start matrix, the callbacks, then
   * engine A's start */
  const int first = cp->a_trigger;
  if (first) note_start_pass(d, v, cp);
  flush_targets(d, cp);
  if (first) {
    engine_start(d, v, cp, 0, 0);
    cp->a_trigger = 0;
  }
  int32_t due = 0;
  while (due < cp->bq_n && (uint64_t)v->b_delay + cp->bq[due].at <= cp->count) {
    b_fire(d, v, cp, &cp->bq[due]);
    due++;
  }
  if (due > 0) {
    cp->bq_n -= due;
    memmove(cp->bq, cp->bq + due, sizeof(le_meld_bev) * (size_t)cp->bq_n);
  }
  cp->count++;
  for (int32_t e = 0; e < 2; ++e) {
    le_meld_engine* en = &cp->e[e];
    float y;
    if (env_run(&en->amp, &y)) {
      const env_def a = amp_def(d, e, en->amp_dx, en->amp_sustain);
      env_end(&en->amp, &a);
    }
    en->amp.y = y;
  }
  if (--cp->tick_left == 0) {
    tick_copy(d, v, cp, first);
    cp->tick_left = LE_MELD_TICK;
  }
  /* engine A's mixer start: the tick's first pass snaps it (tick_copy) */
  cp->a_start = 0;
  float eo[2];
  for (int32_t e = 0; e < 2; ++e) {
    le_meld_engine* en = &cp->e[e];
    float x = ei(d, e, LE_MELD_E_ON) ? le_meld_osc_tick(&en->osc) * en->amp.y : 0.0f;
    if (ei(d, e, LE_MELD_E_FILTER_ON)) x = le_meld_filter_tick(&en->filter, x);
    eo[e] = x;
  }
  le_meld_mix_tick(&cp->mix, eo[0], eo[1], out_l, out_r);
}

/* One sample of a slot: the copies' sum times their 1/sqrt(N), times the
 * steal fade (the gain before its step). The quiet count runs while every
 * Amp envelope is idle, or while the fade runs: a sample at or below the
 * threshold (|L + R|) counts, a louder one resets it. 10 ms of quiet, or
 * the fade's end, frees the slot. */
static void slot_sample(le_meld* d, le_meld_voice* v, const mv_stage* st, float* out_l,
                        float* out_r) {
  if (v->started) {
    v->quiet = 0;
    v->fade = v->fade_to = 1.0f;
    v->fade_left = 0;
    v->started = 0;
  }
  float l = 0.0f, r = 0.0f;
  for (int32_t c = 0; c < v->copies; ++c) {
    float cl, cr;
    copy_sample(d, v, &v->c[c], st, &cl, &cr);
    l += cl;
    r += cr;
  }
  l *= v->gain;
  r *= v->gain;
  const float g = v->fade;
  if (v->fade_left != 0) {
    v->fade_left--;
    v->fade = fmaf(-(float)v->fade_left, v->fade_step, v->fade_to);
  }
  l *= g;
  r *= g;
  int idle = 1;
  for (int32_t c = 0; c < v->copies && idle; ++c) idle = copy_idle(&v->c[c]);
  if (idle || v->fade_left != 0) {
    if (fabsf(l + r) <= MV_QUIET) {
      if (v->quiet != UINT64_MAX) v->quiet++;
    } else {
      v->quiet = 0;
    }
  }
  v->since++;
  *out_l = l;
  *out_r = r;
}

/* The Volume's gain: the knob position, ((v - 0) / 10^0.3)^(1 / 2.5), read
 * back as 10^0.3 x p^2.5 when the position changes. The device keeps the
 * last position and its gain, starting from the default's: a Volume of 1.0
 * plays as 0.99999988, and a Volume whose position equals -6 dB's plays
 * the default's gain exactly. */
static float device_volume(le_meld* d) {
  const float p = knob_pos(vf(d, LE_MELD_VOLUME), 0.0f, MV_VOLUME_MAX, MV_VOLUME_POWER);
  if (p != d->vol_pos) {
    d->vol_pos = p;
    d->vol_gain = knob_value(p, 0.0f, MV_VOLUME_MAX, MV_VOLUME_POWER);
  }
  return d->vol_gain;
}

/* The device's sample: the glide tracker's chord timer, the active
 * voices' sum in start order, the voices that became free leave, waiting
 * notes start; out 0.5 x Volume x the sum. */
void le_meld_render(le_meld* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  mv_stage st;
  st.drive = vf(d, LE_MELD_DRIVE);
  st.limiter = vi(d, LE_MELD_LIMITER);
  const float volume = device_volume(d);
  for (int32_t i = 0; i < frames; ++i) {
    if (d->chord_timer >= 2) {
      d->chord_timer--;
    } else if (d->chord_timer == 1) {
      d->chord = (uint64_t)d->glide_n;
      d->chord_timer = 0;
    }
    float l = 0.0f, r = 0.0f;
    for (int32_t k = 0; k < d->active_n; ++k) {
      float vl, vr;
      slot_sample(d, &d->voices[d->active[k]], &st, &vl, &vr);
      l += vl;
      r += vr;
    }
    sweep(d);
    drain(d);
    left[i] = l * 0.5f * volume;
    right[i] = r * 0.5f * volume;
    d->now++;
  }
}

int32_t le_meld_voice_state(const le_meld* d, int32_t slot) {
  if (d == NULL || slot < 0 || slot >= LE_MELD_VOICE_SLOTS) return LE_MELD_VOICE_FREE;
  int active = 0;
  for (int32_t k = 0; k < d->active_n; ++k) {
    if (d->active[k] == slot) active = 1;
  }
  if (!active) return LE_MELD_VOICE_FREE;
  if (in_sustained(d, slot)) return LE_MELD_VOICE_SUSTAINED;
  switch (slot_state(&d->voices[slot])) {
    case SLOT_HELD: return LE_MELD_VOICE_HELD;
    case SLOT_RELEASED: return LE_MELD_VOICE_RELEASED;
    case SLOT_STEALING: return LE_MELD_VOICE_FADING;
    default: return LE_MELD_VOICE_FREE;
  }
}
