/*
 * wavetable_voice.c — the Wavetable device (SEG-109). See wavetable_voice.h
 * and the behavior doc's "Wavetable: behavior".
 *
 * A voice runs every sample: its envelopes and LFOs, the matrix, the two
 * oscillators and the sub oscillator, the two filters and the Amp envelope.
 * What a sample needs of the settings is worked out once and kept until a
 * value or the matrix moves it: a voice is heavy, and most of it stands still.
 */
#include "wavetable_voice.h"

#include <math.h>
#include <pthread.h>
#include <stddef.h> /* offsetof */
#include <string.h>

#include "fft.h"
#include "le_math.h"
#include "meld_dsp.h"    /* mm_exp2, mm_sin: the same fast curves */
#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

#define WT_PI 3.14159265358979323846

enum { V_FREE = 0, V_HELD, V_RELEASED, V_SUSTAINED };
enum { ENV_DELAY = 0, ENV_ATTACK, ENV_DECAY, ENV_SUSTAIN, ENV_RELEASE, ENV_TAIL, ENV_IDLE };
enum { LOOP_NONE = 0, LOOP_TRIGGER, LOOP_LOOP };

/* The matrix's targets, in the order the presets list them. */
enum {
  T_OSC1 = 0, /* pitch, position, effect 1, effect 2, pan, gain */
  T_OSC2 = 6,
  T_SUB_TONE = 12, T_SUB_GAIN,
  T_F1 = 14, /* frequency, resonance, drive, morph */
  T_F2 = 18,
  T_AMP = 22, /* attack, decay, release, sustain */
  T_ENV2 = 26, /* attack, decay, release, initial, peak, sustain, final */
  T_ENV3 = 33,
  T_LFO1 = 40, /* amount, shaping, rate */
  T_LFO2 = 43,
  T_TIME_SCALE = 46, T_MOD_AMOUNT, T_UNISON_AMOUNT, T_AMP_MOD, T_PITCH_MOD, T_GLIDE
};
enum { TO_PITCH = 0, TO_POS, TO_FX1, TO_FX2, TO_PAN, TO_GAIN };

/* The sources. */
enum {
  S_AMP = 0, S_ENV2, S_ENV3, S_LFO1, S_LFO2, S_VELOCITY, S_NOTE, S_BEND, S_PRESSURE, S_WHEEL,
  S_RANDOM, S_NOTE_BEND, S_SLIDE
};

/* ---- parameters ---- */

typedef struct wt_def {
  float min, max, def;
  int whole; /* rounded to a whole number */
} wt_def;

static wt_def osc_field(int32_t o, int32_t f) {
  switch (f) {
    case LE_WT_OSC_ON: return (wt_def){0, 1, o == 0 ? 1.0f : 0.0f, 1};
    case LE_WT_OSC_TRANSPOSE: return (wt_def){-24, 24, 0, 1};
    case LE_WT_OSC_DETUNE: return (wt_def){-0.5f, 0.5f, 0, 0};
    case LE_WT_OSC_POSITION: return (wt_def){0, 1, 0, 0};
    case LE_WT_OSC_EFFECT_MODE: return (wt_def){0, 3, o == 0 ? 3.0f : 0.0f, 1};
    case LE_WT_OSC_EFFECT1: return (wt_def){-1, 1, 0, 0};
    case LE_WT_OSC_EFFECT2: return (wt_def){0, 1, 0, 0};
    case LE_WT_OSC_PAN: return (wt_def){-1, 1, 0, 0};
    default: return (wt_def){0, 1, 1, 0};
  }
}

static wt_def filter_field(int32_t i, int32_t f) {
  switch (f) {
    case LE_WT_FILTER_ON: return (wt_def){0, 1, i == 0 ? 1.0f : 0.0f, 1};
    case LE_WT_FILTER_TYPE: return (wt_def){0, 4, i == 0 ? 0.0f : 1.0f, 1};
    case LE_WT_FILTER_CIRCUIT_LPHP: return (wt_def){0, 4, 0, 1};
    case LE_WT_FILTER_CIRCUIT_BPNOMO: return (wt_def){0, 1, 0, 1};
    case LE_WT_FILTER_SLOPE: return (wt_def){0, 1, 0, 1};
    case LE_WT_FILTER_FREQUENCY:
      return (wt_def){19.9999981f, 20479.998f, i == 0 ? 20479.998f : 20.000309f, 0};
    case LE_WT_FILTER_RESONANCE: return (wt_def){0, 1.25f, 0, 0};
    case LE_WT_FILTER_DRIVE: return (wt_def){0, 24, 0, 0};
    default: return (wt_def){0, 1, 0, 0};
  }
}

static wt_def env_field(int32_t e, int32_t f) {
  if (e == 0 && f == LE_WT_AMP_SUSTAIN) return (wt_def){0, 1, 0.5011875629f, 0};
  if (e == 0 && f == LE_WT_AMP_LOOP_MODE) return (wt_def){0, 2, 0, 1};
  switch (f) {
    case LE_WT_ENV_ATTACK: return (wt_def){0, 20, 0.001000000164f, 0};
    case LE_WT_ENV_DECAY:
    case LE_WT_ENV_RELEASE: return (wt_def){0.001500000013f, 20, 0.5999999642f, 0};
    case LE_WT_ENV_ATTACK_SLOPE: return (wt_def){-1, 1, 0, 0};
    case LE_WT_ENV_DECAY_SLOPE:
    case LE_WT_ENV_RELEASE_SLOPE: return (wt_def){-1, 1, 0.5f, 0};
    case LE_WT_ENV_INITIAL: return (wt_def){0, 1, 0, 0};
    case LE_WT_ENV_PEAK: return (wt_def){0, 1, 1, 0};
    case LE_WT_ENV_SUSTAIN: return (wt_def){0, 1, 0.5f, 0};
    case LE_WT_ENV_FINAL: return (wt_def){0, 1, 0, 0};
    default: return (wt_def){0, 2, 0, 1};
  }
}

static wt_def lfo_field(int32_t f) {
  switch (f) {
    case LE_WT_LFO_RETRIGGER: return (wt_def){0, 1, 1, 1};
    case LE_WT_LFO_TYPE: return (wt_def){0, 4, 0, 1};
    case LE_WT_LFO_AMOUNT: return (wt_def){0, 1, 1, 0};
    case LE_WT_LFO_SHAPING: return (wt_def){-1, 1, 0, 0};
    case LE_WT_LFO_PHASE_OFFSET: return (wt_def){0, 360, 0, 0};
    case LE_WT_LFO_SYNC: return (wt_def){0, 1, 0, 1};
    case LE_WT_LFO_RATE: return (wt_def){0.009999999776f, 30, 0.9999998808f, 0};
    case LE_WT_LFO_SYNCED_RATE: return (wt_def){0, 21, 15, 1};
    default: return (wt_def){0, 20, 0, 0};
  }
}

/* The default patch's matrix: the mod wheel and Slide move oscillator 1's
 * position, pressure its effect, velocity the amp, and the bends the
 * pitch. */
static float mod_default(int32_t target, int32_t source) {
  if (target == T_OSC1 + TO_POS && source == S_WHEEL) return 1.0f;
  if (target == T_OSC1 + TO_POS && source == S_SLIDE) return 0.3300000131f;
  if (target == T_OSC1 + TO_FX1 && source == S_PRESSURE) return 0.0700000003f;
  if (target == T_AMP_MOD && source == S_VELOCITY) return 0.5f;
  if (target == T_PITCH_MOD && source == S_BEND) return 0.04166662693f;
  if (target == T_PITCH_MOD && source == S_NOTE_BEND) return 1.0f;
  return 0.0f;
}

static wt_def param_def(int32_t p) {
  if (p < LE_WT_OSC2) return osc_field(0, p - LE_WT_OSC1);
  if (p < LE_WT_SUB_ON) return osc_field(1, p - LE_WT_OSC2);
  switch (p) {
    case LE_WT_SUB_ON: return (wt_def){0, 1, 0, 1};
    case LE_WT_SUB_TONE: return (wt_def){0, 1, 0, 0};
    case LE_WT_SUB_GAIN: return (wt_def){0, 1, 0.5011875033f, 0};
    case LE_WT_SUB_TRANSPOSE: return (wt_def){0, 2, 1, 1};
    default: break;
  }
  if (p < LE_WT_FILTER2) return filter_field(0, p - LE_WT_FILTER1);
  if (p < LE_WT_AMP_ENV) return filter_field(1, p - LE_WT_FILTER2);
  if (p < LE_WT_ENV2) return env_field(0, p - LE_WT_AMP_ENV);
  if (p < LE_WT_ENV3) return env_field(1, p - LE_WT_ENV2);
  if (p < LE_WT_LFO1) return env_field(2, p - LE_WT_ENV3);
  if (p < LE_WT_LFO2) return lfo_field(p - LE_WT_LFO1);
  if (p < LE_WT_TIME_SCALE) return lfo_field(p - LE_WT_LFO2);
  switch (p) {
    case LE_WT_TIME_SCALE: return (wt_def){-1, 1, 0, 0};
    case LE_WT_MOD_AMOUNT_ALL: return (wt_def){0, 2, 1, 0};
    case LE_WT_UNISON_MODE: return (wt_def){0, 6, 0, 1};
    case LE_WT_UNISON_VOICES: return (wt_def){2, 8, 3, 1};
    case LE_WT_UNISON_AMOUNT: return (wt_def){0, 1, 0.3000000119f, 0};
    case LE_WT_TRANSPOSE: return (wt_def){-48, 48, 0, 1};
    case LE_WT_FILTER_ROUTING: return (wt_def){0, 2, 0, 1};
    case LE_WT_GLIDE: return (wt_def){0, 20, 0, 0};
    case LE_WT_VOLUME: return (wt_def){0, 1, 0.3548134267f, 0};
    case LE_WT_MONO_POLY: return (wt_def){0, 1, 1, 1};
    case LE_WT_POLY_VOICES: return (wt_def){0, 6, 6, 1};
    case LE_WT_HIGH_QUALITY: return (wt_def){0, 1, 0, 1};
    default: break;
  }
  const int32_t m = p - LE_WT_MOD;
  return (wt_def){-1, 1, mod_default(m / LE_WT_MOD_SOURCES, m % LE_WT_MOD_SOURCES), 0};
}

float le_wavetable_default(int32_t param) {
  if (param < 0 || param >= LE_WT_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_wavetable_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_WT_PARAMS || value != value) return 0.0f;
  const wt_def d = param_def(param);
  float v = value < d.min ? d.min : fminf(value, d.max);
  if (d.whole) v = roundf(v);
  return v;
}

static float vf(const le_wavetable* d, int32_t p) { return d->values[p]; }
static int32_t vi(const le_wavetable* d, int32_t p) { return (int32_t)d->values[p]; }
static float clampf(float x, float lo, float hi) { return x < lo ? lo : fminf(x, hi); }
static float clamp01(float x) { return clampf(x, 0.0f, 1.0f); }

/* ---- the wavetables ---- */

static le_rfft_plan g_plan;
static pthread_once_t g_once = PTHREAD_ONCE_INIT;

/* The table an oscillator plays until it is handed one: four frames, a
 * sine, a triangle, a saw and a square, each band-limited to the harmonics
 * a frame holds and peaking at 1. */
enum { DEFAULT_FRAMES = 4 };
static float g_default_spec[DEFAULT_FRAMES][2 * LE_WT_BINS];

static void spectrum_of(const float* frame, float* spec) {
  float re[LE_WT_BINS], im[LE_WT_BINS];
  le_rfft_fwd(&g_plan, frame, re, im);
  for (int32_t k = 0; k < LE_WT_BINS; ++k) {
    spec[2 * k] = re[k];
    spec[2 * k + 1] = im[k];
  }
}

static void default_table_build(void) {
  static float frame[LE_WT_FRAME];
  for (int32_t f = 0; f < DEFAULT_FRAMES; ++f) {
    float peak = 0.0f;
    for (int32_t i = 0; i < LE_WT_FRAME; ++i) {
      const double ph = 2.0 * WT_PI * (double)i / (double)LE_WT_FRAME;
      double y = 0.0;
      for (int32_t h = 1; h < LE_WT_BINS - 1; ++h) {
        double a = 0.0;
        if (f == 0) a = h == 1 ? 1.0 : 0.0;
        else if (f == 1) a = (h & 1) ? (((h >> 1) & 1) ? -1.0 : 1.0) / ((double)h * h) : 0.0;
        else if (f == 2) a = 1.0 / (double)h;
        else a = (h & 1) ? 1.0 / (double)h : 0.0;
        if (a != 0.0) y += a * sin(ph * (double)h);
      }
      frame[i] = (float)y;
      peak = fmaxf(peak, fabsf((float)y));
    }
    for (int32_t i = 0; i < LE_WT_FRAME; ++i) frame[i] /= peak;
    spectrum_of(frame, g_default_spec[f]);
  }
}

static void tables_build(void) {
  (void)le_rfft_plan_init(&g_plan, LE_WT_FRAME);
  le_circuit_tables();
  default_table_build();
}
static void tables_ensure(void) { (void)pthread_once(&g_once, tables_build); }

int32_t le_wavetable_prepare_table(le_wavetable* d, int32_t osc, const float* samples,
                                   int32_t frames) {
  if (d == NULL || osc < 0 || osc > 1 || frames < 0 || frames > LE_WT_FRAMES_MAX ||
      (frames > 0 && samples == NULL)) {
    return -1;
  }
  tables_ensure();
  /* handover holds the live set (bit 0) and whether the other set is built
   * and not taken (bit 1). Taking a pending set back leaves the live bit as
   * it is; if the audio thread takes it first, the reload sees the new live
   * set. Only this setter raises bit 1, so the set it builds into is never
   * the one the audio thread reads. */
  uint32_t h = atomic_load_explicit(&d->handover[osc], memory_order_acquire);
  while (!atomic_compare_exchange_weak_explicit(&d->handover[osc], &h, h & 1u,
                                                memory_order_acq_rel, memory_order_acquire)) {
  }
  const uint32_t live = h & 1u;
  le_wt_table* t = &d->tables[osc][1u - live];
  for (int32_t f = 0; f < frames; ++f) spectrum_of(samples + (size_t)f * LE_WT_FRAME, t->spec[f]);
  t->frames = frames;
  atomic_store_explicit(&d->handover[osc], live | 2u, memory_order_release);
  return 0;
}

/* The audio thread takes up a set handed over. */
static void take_tables(le_wavetable* d) {
  for (int32_t o = 0; o < 2; ++o) {
    uint32_t h = atomic_load_explicit(&d->handover[o], memory_order_acquire);
    const uint32_t next = 1u - (h & 1u);
    if ((h & 2u) != 0u && atomic_compare_exchange_strong_explicit(&d->handover[o], &h, next,
                                                                  memory_order_acq_rel,
                                                                  memory_order_acquire)) {
      d->live[o] = (int32_t)next;
      for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) {
        for (int32_t u = 0; u < LE_WT_UNISON_MAX; ++u) d->voices[i].osc[o].u[u].built = 0;
      }
    }
  }
}

/* ---- envelopes (the same core as Meld's) ---- */

typedef struct env_def {
  float time[3];
  float rate;
  float slope[3];
  float initial, peak, sustain, final;
  int32_t loop;
} env_def;

static float env_curve(const le_wt_env* e, float x) {
  if (e->k == 0.0f) return x;
  return (mm_exp2(x * e->k * 1.44269502f) + -1.0f) * e->norm;
}

static void env_ramp(le_wt_env* e, float start, float target, float seconds, float rate,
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

static void env_enter(le_wt_env* e, int32_t stage, const env_def* p) {
  const int32_t prev = e->stage;
  const int restart = p->loop == LOOP_LOOP && prev == ENV_TAIL;
  e->stage = stage;
  switch (stage) {
    case ENV_ATTACK:
      env_ramp(e, restart || prev == ENV_IDLE ? p->initial : e->y, p->peak, p->time[0], p->rate,
               p->slope[0]);
      if (restart || prev == ENV_IDLE) {
        e->y = p->initial;
      } else {
        if (e->left != 0) {
          e->left--;
          e->x = fmaf(-(float)e->left, e->step, 1.0f);
        }
        e->y = fmaf(e->delta, env_curve(e, 0.0f), e->start);
      }
      break;
    case ENV_DECAY: env_ramp(e, p->peak, p->sustain, p->time[1], p->rate, p->slope[1]); break;
    case ENV_SUSTAIN: env_ramp(e, p->sustain, p->sustain, 0.0f, p->rate, 0.0f); break;
    case ENV_RELEASE:
      env_ramp(e, e->y, p->final, p->time[2], p->rate, p->slope[2]);
      if (e->left != 0) {
        e->left--;
        e->x = fmaf(-(float)e->left, e->step, 1.0f);
      }
      break;
    case ENV_TAIL: env_ramp(e, p->sustain, p->final, p->time[2], p->rate, p->slope[2]); break;
    default: env_ramp(e, p->final, p->final, 0.0f, p->rate, 0.0f); break;
  }
}

static int32_t env_after_decay(int32_t loop) {
  return loop == LOOP_NONE ? ENV_SUSTAIN : ENV_TAIL;
}

static void env_start(le_wt_env* e, const env_def* p) {
  e->y = 0.0f;
  e->stage = ENV_IDLE;
  env_enter(e, ENV_IDLE, p);
  if (p->time[0] > 0.0f) env_enter(e, ENV_ATTACK, p);
  else if (p->time[1] > 0.0f) env_enter(e, ENV_DECAY, p);
  else env_enter(e, env_after_decay(p->loop), p);
}

static void env_release(le_wt_env* e, const env_def* p) {
  if (p->loop == LOOP_TRIGGER || e->stage == ENV_IDLE) return;
  env_enter(e, ENV_RELEASE, p);
}

static env_def env_settings(const le_wavetable* d, const le_wt_voice* v, int32_t i);

static void env_step(const le_wavetable* d, le_wt_voice* v, int32_t i) {
  le_wt_env* e = &v->env[i];
  const float x = e->x;
  if (e->left != 0) {
    e->left--;
    e->x = fmaf(-(float)e->left, e->step, 1.0f);
  }
  const float start = e->start, delta = e->delta;
  const float c = env_curve(e, x);
  if (e->left == 0 && e->stage != ENV_SUSTAIN && e->stage != ENV_IDLE) {
    /* only here do its settings matter: at the end of a stage */
    const env_def now = env_settings(d, v, i), *p = &now;
    switch (e->stage) {
      case ENV_ATTACK: env_enter(e, ENV_DECAY, p); break;
      case ENV_DECAY: env_enter(e, env_after_decay(p->loop), p); break;
      case ENV_RELEASE: env_enter(e, ENV_IDLE, p); break;
      case ENV_TAIL:
        if (p->loop == LOOP_LOOP) {
          env_enter(e, p->time[0] > 0.0f ? ENV_ATTACK : p->time[1] > 0.0f ? ENV_DECAY : ENV_TAIL,
                    p);
        } else {
          env_enter(e, ENV_IDLE, p);
        }
        break;
      default: break;
    }
  }
  e->y = fmaf(delta, c, start);
}

/* A knob's position p = ((v - min) / range)^(1/e) and back: the matrix's
 * sum moves the position. */
static float knob_pos(float v, float min, float range, float e) {
  const float x = clamp01((v - min) / range);
  return e == 1.0f ? x : powf(x, 1.0f / e);
}
static float knob_value(float p, float min, float range, float e) {
  p = clamp01(p);
  return e == 1.0f ? fmaf(p, range, min) : fmaf(powf(p, e), range, min);
}

static float env_time(float seconds, float sum, int attack) {
  const float min = attack ? 0.0f : 0.001500000013f;
  const float range = 20.0f - min;
  return knob_value(knob_pos(seconds, min, range, 4.0f) + sum, min, range, 4.0f);
}

static env_def env_settings(const le_wavetable* d, const le_wt_voice* v, int32_t e) {
  const int32_t base = e == 0 ? LE_WT_AMP_ENV : e == 1 ? LE_WT_ENV2 : LE_WT_ENV3;
  const int32_t t = e == 0 ? T_AMP : e == 1 ? T_ENV2 : T_ENV3;
  const le_wt_mod* m = &v->mod;
  env_def p;
  p.rate = (float)d->sample_rate;
  for (int32_t i = 0; i < 3; ++i) {
    p.time[i] = env_time(vf(d, base + LE_WT_ENV_ATTACK + i), m->add[t + i], i == 0);
    p.slope[i] = vf(d, base + LE_WT_ENV_ATTACK_SLOPE + i);
  }
  if (e == 0) {
    p.initial = 0.0f;
    p.peak = 1.0f;
    p.sustain = clamp01(vf(d, base + LE_WT_AMP_SUSTAIN) + m->add[T_AMP + 3]);
    p.final = 0.0f;
  } else {
    p.initial = clamp01(vf(d, base + LE_WT_ENV_INITIAL) + m->add[t + 3]);
    p.peak = clamp01(vf(d, base + LE_WT_ENV_PEAK) + m->add[t + 4]);
    p.sustain = clamp01(vf(d, base + LE_WT_ENV_SUSTAIN) + m->add[t + 5]);
    p.final = clamp01(vf(d, base + LE_WT_ENV_FINAL) + m->add[t + 6]);
  }
  p.loop = vi(d, base + (e == 0 ? LE_WT_AMP_LOOP_MODE : LE_WT_ENV_LOOP_MODE));
  return p;
}

/* ---- LFOs ---- */

/* xorshift: the LFOs' random source, a value in [-1, 1) from its bits */
static float lfo_random(uint32_t s[2]) {
  const uint32_t a = s[0] ^ (s[0] << 10);
  const uint32_t b = s[1];
  const uint32_t n = (b >> 10) ^ (a >> 13) ^ b ^ a;
  s[0] = b;
  s[1] = n;
  const uint32_t bits = (n >> 9) | 0x40000000u;
  float f;
  memcpy(&f, &bits, sizeof f);
  return f - 3.0f;
}

/* The Shaping knob's curve: a table from -1 to 1 in steps of 0.04. */
static const float k_shaping[51] = {
    0.0f,    0.0835f, 0.1465f, 0.1955f, 0.2355f, 0.2675f, 0.2935f, 0.3155f, 0.3345f,
    0.3515f, 0.3655f, 0.3785f, 0.3895f, 0.3995f, 0.4085f, 0.4165f, 0.4235f, 0.4305f,
    0.4365f, 0.4435f, 0.4485f, 0.4545f, 0.4605f, 0.4675f, 0.4745f, 0.5f,    0.5825f,
    0.5945f, 0.6035f, 0.6105f, 0.6165f, 0.6235f, 0.6295f, 0.6355f, 0.6415f, 0.6475f,
    0.6545f, 0.6615f, 0.6685f, 0.6765f, 0.6855f, 0.6955f, 0.7055f, 0.7185f, 0.7325f,
    0.7495f, 0.7705f, 0.7975f, 0.8335f, 0.8885f, 1.0f};

/* Shaping s bends a shape y: a > 0 an arctangent of y a over that of a,
 * a < 0 a tangent of y b over a (b = atan a). */
typedef struct lfo_bend {
  float s, a, b;
} lfo_bend;

static lfo_bend lfo_bend_of(float s) {
  float x = (s + 1.0f) * 25.0f;
  const uint32_t i = (uint32_t)x;
  const float f = x - (float)i;
  const uint32_t j = i > 48u ? 49u : i;
  float v = (f * k_shaping[j + 1] + k_shaping[i] * (1.0f - f)) * 2.0f + -1.0f;
  float w = fabsf(sqrtf(fabsf(v))) * -0.8f;
  if (v >= 0.0f) w = v;
  const float a = powf(w, 3.0f) * 100.0f + 1e-06f;
  return (lfo_bend){s, a, atanf(a)};
}

static float lfo_tan(float x) {
  const float x2 = x * x;
  return (x * (x2 * -0.09652461f + 0.99999946f)) / ((x2 * 0.009981878f + -0.42986727f) * x2 + 1.0f);
}

static float lfo_bent(const lfo_bend* k, float y) {
  if (k->a >= 0.0f) return atanf(y * k->a) / k->b;
  return lfo_tan(y * k->b) / k->a;
}

/* The shape at phase p: 0 sine, 1 triangle, 2 saw, 3 square, 4 random.
 * Shaping skews the triangle and widens the square. */
static float lfo_shape(le_wt_lfo* l, int32_t type, float p, const lfo_bend* k) {
  switch (type) {
    case 0: {
      float y = mm_sin(p);
      if (y < -1.0f) y = -1.0f;
      return k->s != 0.0f ? lfo_bent(k, y) : y;
    }
    case 1: {
      const float w = k->s * 0.5f + 0.5f;
      const float up = fminf(2.0f / w, 3.4028235e+38f);
      const float down = fminf(2.0f / (1.0f - w), 3.4028235e+38f);
      const float c = clampf((0.5f - p) * down, -1.0f, 1.0f);
      return (fminf(p * up, 1.0f) - fminf((1.0f - p) * up, 1.0f)) + c;
    }
    case 2: {
      const float y = (p >= 0.5f ? p - 1.0f : p) * -2.0f;
      return k->s != 0.0f ? lfo_bent(k, y) : y;
    }
    case 3: return k->s * 0.45f + 0.5f <= p ? -1.0f : 1.0f;
    case 4: {
      if (l->last_phase <= p) return l->held;
      float y = lfo_random(l->rng);
      const float s = k->s;
      if (s > 0.0f) {
        y = lfo_bent(k, y);
      } else if (s < 0.0f) {
        /* negative Shaping flattens the middle into steps */
        const float m = (s + 1.0f) * 0.83000004f + 0.02f;
        const float e = (1.0f - m) / 0.14999998f;
        if (y > 0.85f) y = (y + -1.0f) * e + 1.0f;
        else if (y < -0.85f) y = (y + 1.0f) * e + -1.0f;
        else y = (m / 0.85f) * y;
      }
      return l->held = y;
    }
    default: return 0.0f;
  }
}

/* The synced rates, longest first, in whole notes: 8 bars to 1/64. */
static float synced_hz(int32_t idx, float bpm) {
  static const int32_t len[22][2] = {{8, 1},  {6, 1},  {4, 1},  {3, 1},  {2, 1},  {3, 2},
                                     {1, 1},  {3, 4},  {1, 2},  {3, 8},  {1, 3},  {5, 16},
                                     {1, 4},  {3, 16}, {1, 6},  {1, 8},  {1, 12}, {1, 16},
                                     {1, 24}, {1, 32}, {1, 48}, {1, 64}};
  idx = idx < 0 ? 0 : idx > 21 ? 21 : idx;
  return bpm / (((float)len[idx][0] / (float)len[idx][1]) * 240.0f);
}

static float lfo_hz(const le_wavetable* d, int32_t l, float rate_sum) {
  const int32_t base = LE_WT_LFO1 + l * LE_WT_LFO_FIELDS;
  if (vi(d, base + LE_WT_LFO_SYNC)) {
    const float idx = rate_sum * 0.5f * 22.0f + vf(d, base + LE_WT_LFO_SYNCED_RATE);
    return synced_hz((int32_t)fmaxf(idx, 0.0f), d->bpm);
  }
  const float min = 0.009999999776f, range = 30.0f - min;
  const float hz = knob_value(knob_pos(vf(d, base + LE_WT_LFO_RATE), min, range, 3.0f) + rate_sum,
                              min, range, 3.0f);
  return fmaxf(hz, 0.0f);
}

static void lfo_start(le_wavetable* d, le_wt_voice* v, int32_t l) {
  const int32_t base = LE_WT_LFO1 + l * LE_WT_LFO_FIELDS;
  le_wt_lfo* o = &v->lfo[l];
  if (o->rng[0] == 0u && o->rng[1] == 0u) {
    o->rng[0] = 0x9E3779B9u ^ (d->rng += 0x6D2B79F5u);
    o->rng[1] = 0x85EBCA6Bu ^ (uint32_t)(l + 1);
  }
  const float offset = vf(d, base + LE_WT_LFO_PHASE_OFFSET) / 360.0f;
  float p = offset;
  if (!vi(d, base + LE_WT_LFO_RETRIGGER)) {
    /* free running: the phase the device clock has reached */
    const double hz = (double)lfo_hz(d, l, 0.0f);
    p = (float)fmod((double)offset + hz * (double)d->clock / (double)d->sample_rate, 1.0);
  }
  p -= (float)(int32_t)p;
  o->phase = p;
  o->last_phase = p;
  const int32_t n = (int32_t)(vf(d, base + LE_WT_LFO_ATTACK) * (float)d->sample_rate);
  o->fade_to = 1.0f;
  if (n <= 1) {
    o->fade = 1.0f;
    o->fade_left = 0;
  } else {
    o->fade = 0.0f;
    o->fade_left = n - 1;
    o->fade_step = 1.0f / (float)(n - 1);
  }
  o->held = lfo_random(o->rng);
}

static void lfo_tick(le_wavetable* d, le_wt_voice* v, int32_t l) {
  const int32_t base = LE_WT_LFO1 + l * LE_WT_LFO_FIELDS;
  const int32_t t = l == 0 ? T_LFO1 : T_LFO2;
  le_wt_lfo* o = &v->lfo[l];
  const float p = o->phase, sum = v->mod.add[t + 2];
  if (!o->fresh || sum != o->sum) {
    o->sum = sum;
    o->step = lfo_hz(d, l, sum) / (float)d->sample_rate;
  }
  const float np = p + o->step;
  o->phase = np < 1.0f ? np : np + -1.0f;
  const float shaping = clampf(vf(d, base + LE_WT_LFO_SHAPING) + v->mod.add[t + 1], -1.0f, 1.0f);
  if (!o->fresh || shaping != o->shaping) {
    const lfo_bend to = lfo_bend_of(shaping);
    o->shaping = shaping;
    o->bend[0] = to.a;
    o->bend[1] = to.b;
  }
  o->fresh = 1;
  const int32_t type = vi(d, base + LE_WT_LFO_TYPE);
  const int used = (d->cells.uses >> (S_LFO1 + l)) & 1;
  const lfo_bend k = {shaping, o->bend[0], o->bend[1]};
  /* one nothing listens to still draws its random values */
  const float y = used || type == 4 ? lfo_shape(o, type, p, &k) : 0.0f;
  o->last_phase = p;
  const float fade = o->fade;
  if (o->fade_left != 0) {
    o->fade_left--;
    o->fade = o->fade_to - o->fade_step * (float)o->fade_left;
  }
  if (!used) return;
  const float amount = clamp01(vf(d, base + LE_WT_LFO_AMOUNT) + v->mod.add[t]) * v->mod.mul[t];
  const float a = fade * amount;
  const float yb = y * a;
  /* the unipolar value spans [1 - a, 1] below full amount */
  const float half = (a + yb) * 0.5f;
  o->out_b = yb;
  o->out_u = a >= 1.0f ? half : (half + 1.0f) - a;
}

/* ---- the matrix ---- */

/* Goes through the amounts once, when a value changes. */
static void find_cells(le_wavetable* d) {
  le_wt_cells* c = &d->cells;
  const float depth = vf(d, LE_WT_MOD_AMOUNT_ALL);
  int32_t n = 0;
  c->targets = c->uses = 0;
  for (int32_t t = 0; t < LE_WT_MOD_TARGETS; ++t) {
    const float* amt = &d->values[LE_WT_MOD_INDEX(t, 0)];
    const int32_t before = n;
    for (int32_t s = 0; s < LE_WT_MOD_SOURCES; ++s) {
      if (amt[s] == 0.0f) continue;
      const float a = amt[s] * (t == T_MOD_AMOUNT ? 1.0f : depth);
      c->at[n].amount = a;
      c->at[n].over = fmaxf(a, 0.0f);
      c->at[n++].source = s;
      c->uses |= 1 << s;
    }
    if (n == before) continue;
    c->of[c->targets].target = t;
    c->of[c->targets++].end = n;
  }
}

static void eval_matrix(le_wavetable* d, le_wt_voice* v, float note, float bend, float wheel,
                        float pressure) {
  if (v->clear) {
    v->clear = 0;
    for (int32_t t = 0; t < LE_WT_MOD_TARGETS; ++t) {
      v->mod.add[t] = 0.0f;
      v->mod.mul[t] = 1.0f;
    }
  }
  const le_wt_cells* c = &d->cells;
  if (c->targets == 0) return;
  float sb[LE_WT_MOD_SOURCES], su[LE_WT_MOD_SOURCES];
  for (int32_t e = 0; e < 3; ++e) sb[S_AMP + e] = su[S_AMP + e] = v->env[e].y;
  for (int32_t l = 0; l < 2; ++l) {
    sb[S_LFO1 + l] = v->lfo[l].out_b;
    su[S_LFO1 + l] = v->lfo[l].out_u;
  }
  sb[S_VELOCITY] = v->velocity - (1.0f - v->velocity);
  su[S_VELOCITY] = v->velocity;
  sb[S_NOTE] = (note + -60.0f) / 12.0f;
  su[S_NOTE] = clamp01(note / 120.0f);
  sb[S_BEND] = su[S_BEND] = bend;
  sb[S_PRESSURE] = su[S_PRESSURE] = pressure;
  sb[S_WHEEL] = su[S_WHEEL] = wheel;
  sb[S_RANDOM] = v->random - (1.0f - v->random);
  su[S_RANDOM] = v->random;
  sb[S_NOTE_BEND] = su[S_NOTE_BEND] = 0.0f;
  sb[S_SLIDE] = su[S_SLIDE] = d->slide;
  int32_t n = 0;
  for (int32_t i = 0; i < c->targets; ++i) {
    float add = 0.0f, mul = 1.0f;
    for (; n < c->of[i].end; ++n) {
      const float a = c->at[n].amount;
      add += a * sb[c->at[n].source];
      mul *= fmaxf(0.0f, (su[c->at[n].source] * a + 1.0f) - c->at[n].over);
    }
    v->mod.add[c->of[i].target] = add;
    v->mod.mul[c->of[i].target] = mul;
  }
}

/* ---- oscillators ---- */

/* 440 x 2^((note - 69) / 12), the fast curve. */
static float note_hz(float note) {
  float z = (note + -69.0f) / 12.0f + 127.0f;
  z = z < 0.0f ? 0.0f : fminf(z, 255.0f);
  const int32_t e = (int32_t)z;
  return mm_exp2_poly(z - (float)e) * mm_pow2_bits(e) * 440.0f;
}

/* The unison voices' spread: each voice's detune (-1..1) and pan. */
static void unison_layout(int32_t n, int32_t k, float* detune, float* pan) {
  if (n <= 1) {
    *detune = 0.0f;
    *pan = 0.0f;
    return;
  }
  const float x = (float)k / (float)(n - 1) * 2.0f - 1.0f;
  *detune = x;
  *pan = (k & 1) ? -fabsf(x) : fabsf(x);
}

/* The wave of the table at `pos` with harmonics 1..harmonics. */
static void table_wave(const le_wt_table* t, float pos, int32_t harmonics, float* y) {
  float re[LE_WT_BINS], im[LE_WT_BINS];
  /* no table handed over: the built-in one */
  const float(*spec)[2 * LE_WT_BINS] = t->frames > 0 ? t->spec : g_default_spec;
  const int32_t n = t->frames > 0 ? t->frames : DEFAULT_FRAMES;
  if (n <= 0) {
    memset(re, 0, sizeof re);
    memset(im, 0, sizeof im);
  } else {
    const float x = clamp01(pos) * (float)(n - 1);
    const int32_t i = (int32_t)x;
    const int32_t j = i + 1 < n ? i + 1 : n - 1;
    const float f = x - (float)i;
    for (int32_t k = 0; k < LE_WT_BINS; ++k) {
      if (k >= harmonics) {
        re[k] = im[k] = 0.0f;
        continue;
      }
      const float ar = spec[i][2 * k], ai = spec[i][2 * k + 1];
      const float br = spec[j][2 * k], bi = spec[j][2 * k + 1];
      re[k] = ar + (br - ar) * f;
      im[k] = ai + (bi - ai) * f;
    }
  }
  le_rfft_inv(&g_plan, re, im, y);
}

#ifdef LE_NATIVE_TESTS
int le_wavetable_test_no_copy;
_Atomic int le_wavetable_test_copies;
#endif

/* Copies the wave from a unison voice of the oscillator that has built the
 * same one; 0 when none has. The table, the position and the harmonic limit
 * are all that shape a wave, and a new table clears `built` (take_tables). */
static int copy_wave(const le_wt_osc* s, float pos, int32_t harmonics, float* y) {
#ifdef LE_NATIVE_TESTS
  if (le_wavetable_test_no_copy) return 0;
#endif
  for (int32_t k = 0; k < LE_WT_UNISON_MAX; ++k) {
    const le_wt_uvoice* u = &s->u[k];
    if (!u->built || u->pos != pos || u->harmonics != harmonics) continue;
    const int32_t lane = 1 - u->lane; /* the one built last */
    for (int32_t i = 0; i < LE_WT_FRAME; ++i) y[i] = u->wave[i][lane];
#ifdef LE_NATIVE_TESTS
    atomic_fetch_add_explicit(&le_wavetable_test_copies, 1, memory_order_relaxed);
#endif
    return 1;
  }
  return 0;
}

/* Puts the wave for `pos` and `harmonics` into the next lane of `u`, a unison
 * voice of `s`, and starts the crossfade to it. */
static void build_wave(const le_wt_table* t, const le_wt_osc* s, le_wt_uvoice* u, float pos,
                       int32_t harmonics, int32_t fade) {
  float y[LE_WT_FRAME];
  if (!copy_wave(s, pos, harmonics, y)) table_wave(t, pos, harmonics, y);
  const int32_t lane = u->built ? u->lane : 0;
  for (int32_t i = 0; i < LE_WT_FRAME; ++i) u->wave[i][lane] = y[i];
  u->pos = pos;
  u->harmonics = harmonics;
  if (!u->built || fade < 2) {
    if (!u->built) {
      for (int32_t i = 0; i < LE_WT_FRAME; ++i) u->wave[i][1 - lane] = y[i];
    }
    u->x = (float)lane;
    u->x_left = 0;
  } else {
    u->x_to = (float)lane;
    u->x_step = (u->x_to - u->x) / (float)(fade - 1);
    u->x_left = fade - 1;
  }
  u->lane = 1 - lane;
  u->built = 1;
}

static float wave_read(const le_wt_uvoice* u, double phase) {
  const float p = (float)phase * (float)LE_WT_FRAME;
  int32_t i = (int32_t)p;
  if (i >= LE_WT_FRAME) i = LE_WT_FRAME - 1;
  const float f = p - (float)i;
  const int32_t j = (i + 1) & (LE_WT_FRAME - 1);
  const float a0 = u->wave[i][0] + (u->wave[j][0] - u->wave[i][0]) * f;
  const float a1 = u->wave[i][1] + (u->wave[j][1] - u->wave[i][1]) * f;
  return (1.0f - u->x) * a0 + u->x * a1;
}

/* The Classic effect: Effect 1 squeezes the wave into part of the cycle
 * (its width pw, the rest reading the wave's start), from the front for a
 * positive Effect 1 and from the back for a negative one; Effect 2 syncs
 * the read phase to s cycles a cycle. */
typedef struct classic {
  int32_t side; /* of the cycle that is squeezed: 1, -1 or 0 */
  double pw, sync;
} classic;

static classic classic_of(float fx1, float fx2) {
  classic c = {0, 1.0, 1.0 + (double)fx2 * 7.0};
  if (fx1 > 0.0f) {
    c.side = 1;
    c.pw = 1.0 - (double)fx1 * 0.99;
  } else if (fx1 < 0.0f) {
    c.side = -1;
    c.pw = -(1.0 + (double)fx1 * 0.99);
  }
  return c;
}

static double classic_phase(const classic* c, double p) {
  double q = p;
  if (c->side > 0) q = p < c->pw ? p / c->pw : 0.0;
  else if (c->side < 0) q = p > c->pw + 1.0 ? ((c->pw + 1.0) - p) / c->pw : 0.0;
  if (c->sync != 1.0) {
    q = q * c->sync;
    q -= floor(q);
  }
  return q;
}

/* Lays the unison voices out for an amount: each one's detune and pan. */
static void osc_spread(le_wt_osc* s, int32_t mode, int32_t count, float amount) {
  for (int32_t k = 0; k < count; ++k) {
    le_wt_uvoice* u = &s->u[k];
    float det, pan;
    unison_layout(count, k, &det, &pan);
    u->ratio = mode >= 1 && mode <= 3 ? mm_exp2(det * amount * (0.5f / 12.0f)) : 1.0f;
    const float a = (pan + 1.0f) * 0.125f; /* a quarter turn across */
    u->gl = mm_sin(a + 0.25f);
    u->gr = mm_sin(a);
  }
  s->share = 1.0f / sqrtf((float)count);
  s->spread = amount;
  s->moved = 1;
}

/* The pan: a balance of the stereo pair. */
static void osc_pan(le_wt_osc* s, float pan) {
  s->panned = pan;
  s->m[0] = s->m[3] = 1.0f;
  s->m[1] = s->m[2] = 0.0f;
  if (pan > 0.0f) {
    const float q = pan * 2.0f + -1.0f;
    s->m[0] = mm_sin((1.0f - q) * 0.125f);
    s->m[2] = mm_sin((q + 1.0f) * 0.125f);
  } else {
    const float q = pan * 2.0f + 1.0f;
    s->m[1] = mm_sin((1.0f - q) * 0.125f);
    s->m[3] = mm_sin((q + 1.0f) * 0.125f);
  }
}

static void osc_tick(le_wavetable* d, le_wt_voice* v, int32_t o, float pitch, float* out_l,
                     float* out_r) {
  const int32_t base = LE_WT_OSC1 + o * LE_WT_OSC_FIELDS;
  const int32_t t = o == 0 ? T_OSC1 : T_OSC2;
  le_wt_osc* s = &v->osc[o];
  *out_l = *out_r = 0.0f;
  if (!vi(d, base + LE_WT_OSC_ON)) return;
  const le_wt_table* tab = &d->tables[o][d->live[o]];
  const float note = clampf(((v->mod.add[t + TO_PITCH] * 24.0f + pitch) +
                             vf(d, base + LE_WT_OSC_TRANSPOSE)) + vf(d, base + LE_WT_OSC_DETUNE),
                            0.0f, 136.765594f);
  if (note != s->note_cache) {
    s->note_cache = note;
    s->hz = note_hz(note);
    s->harmonics = (int32_t)fminf(512.0f, (float)d->sample_rate / (2.0f * s->hz)) + 1;
    s->moved = 1;
  }
  const float hz = s->hz;
  const float sr = (float)d->sample_rate;
  const int32_t harmonics = s->harmonics;
  const int32_t mode = vi(d, LE_WT_UNISON_MODE);
  const int32_t count = mode == 0 ? 1 : vi(d, LE_WT_UNISON_VOICES);
  const float amount = clamp01(vf(d, LE_WT_UNISON_AMOUNT) + v->mod.add[T_UNISON_AMOUNT]);
  const float pos = clamp01(vf(d, base + LE_WT_OSC_POSITION) + v->mod.add[t + TO_POS]);
  const int32_t fx_mode = vi(d, base + LE_WT_OSC_EFFECT_MODE);
  const float fx1 = clampf(vf(d, base + LE_WT_OSC_EFFECT1) + v->mod.add[t + TO_FX1], -1.0f, 1.0f);
  const float fx2 = clamp01(vf(d, base + LE_WT_OSC_EFFECT2) + v->mod.add[t + TO_FX2]);
  /* the frames are rebuilt a unison voice at a time, round robin, every
   * period, and when the voice has none */
  if (--s->rebuild_left < 0) {
    s->rebuild_left += s->rebuild_period;
    int32_t k = s->rebuild_slot;
    if (k >= count) k = 0;
    le_wt_uvoice* u = &s->u[k];
    float upos = pos;
    if (mode == 5 && count > 1) {
      float det, pan;
      unison_layout(count, k, &det, &pan);
      upos = clamp01(pos + det * amount * 0.5f);
    }
    if (!u->built || upos != u->pos || harmonics != u->harmonics) {
      build_wave(tab, s, u, upos, harmonics, (int32_t)(0.007f * sr));
    }
    s->rebuild_slot = k + 1 < count ? k + 1 : 0;
  }
  if (amount != s->spread) osc_spread(s, mode, count, amount);
  if (s->moved) {
    s->moved = 0;
    for (int32_t k = 0; k < count; ++k) s->u[k].inc = (double)(hz * s->u[k].ratio) / (double)sr;
  }
  classic how = {0, 1.0, 1.0};
  double mratio = 0.0, depth = 0.0;
  if (fx_mode == 2) {
    how = classic_of(fx1, fx2);
  } else if (fx_mode == 1) {
    mratio = 1.0 + floor((double)fx2 * 8.0);
    depth = (double)(fx1 * 0.5f + 0.5f);
  }
  float l = 0.0f, r = 0.0f;
  for (int32_t k = 0; k < count; ++k) {
    le_wt_uvoice* u = &s->u[k];
    if (!u->built) build_wave(tab, s, u, pos, harmonics, 0);
    const double p = u->phase;
    double q = p;
    if (fx_mode == 2) {
      q = classic_phase(&how, p);
    } else if (fx_mode == 1) {
      /* FM: a sine at a ratio of the pitch moves the read phase */
      s->fm_phase += u->inc * mratio;
      s->fm_phase -= floor(s->fm_phase);
      q = p + depth * (double)mm_sin((float)s->fm_phase) * 0.5;
      q -= floor(q);
    }
    const float y = wave_read(u, q);
    double np = p + u->inc;
    if (np >= 1.0) np -= 1.0;
    u->phase = np;
    if (u->x_left > 0) {
      u->x += u->x_step;
      if (--u->x_left == 0) u->x = u->x_to;
    }
    if (count == 1) {
      l = r = y * 0.70710677f;
    } else {
      l += y * u->gl;
      r += y * u->gr;
    }
  }
  if (count > 1) {
    l *= s->share;
    r *= s->share;
  }
  /* the pan, then the gain */
  const float pan = clampf(vf(d, base + LE_WT_OSC_PAN) + v->mod.add[t + TO_PAN], -1.0f, 1.0f);
  if (pan != 0.0f) {
    if (pan != s->panned) osc_pan(s, pan);
    const float nl = l * s->m[0] + r * s->m[1];
    const float nr = l * s->m[2] + r * s->m[3];
    l = nl;
    r = nr;
  }
  const float gain = vf(d, base + LE_WT_OSC_GAIN) * v->mod.mul[t + TO_GAIN];
  *out_l = l * gain;
  *out_r = r * gain;
}

/* The sub oscillator: a sine, its shaped copy high-passed, Tone mixing the
 * two. */
static float sub_tick(le_wavetable* d, le_wt_voice* v, float pitch) {
  le_wt_sub* s = &v->sub;
  if (!vi(d, LE_WT_SUB_ON)) return 0.0f;
  const float note = pitch - 12.0f * vf(d, LE_WT_SUB_TRANSPOSE);
  const float sr = (float)d->sample_rate;
  if (note != s->note_cache) {
    s->note_cache = note;
    s->hz = fmaxf(0.0f, fminf(note_hz(note), sr / 2.001f));
  }
  const float x = mm_sin((float)s->phase);
  s->phase += (double)s->hz / (double)sr;
  if (s->phase >= 1.0) s->phase -= 1.0;
  const float y = (x + 0.3f) * 2.0f;
  const float tt = fmaxf(fabsf(y * 0.625f) - 0.5f, -0.5f);
  const float w = copysignf((tt + (0.75f - tt * tt)) * 0.9216685f, y);
  const float h = -s->h1 * d->sub_c + (w - s->w1) * d->sub_g;
  s->h1 = h;
  s->w1 = w;
  const float tone = clamp01(vf(d, LE_WT_SUB_TONE) + v->mod.add[T_SUB_TONE]);
  const float gain = vf(d, LE_WT_SUB_GAIN) * v->mod.mul[T_SUB_GAIN];
  return (tone * h + (1.0f - tone) * x) * gain;
}

/* ---- filters ---- */

/* tan(a) as a rational of a: the Clean filter's prewarp. */
static double tan_p(double a) {
  const double a2 = a * a;
  return (a * (a2 * -0.096524608111 + 0.999999492001)) /
         (1.0 + (a2 * 0.009981877999 + -0.429867256894) * a2);
}

static int32_t filter_circuit(const le_wavetable* d, int32_t base) {
  const int32_t type = vi(d, base + LE_WT_FILTER_TYPE);
  return type <= 1 ? vi(d, base + LE_WT_FILTER_CIRCUIT_LPHP)
                   : vi(d, base + LE_WT_FILTER_CIRCUIT_BPNOMO);
}

/* Sets filter i up for the values and the matrix of now. */
static void filter_set(const le_wavetable* d, le_wt_filter* f, int32_t base, const float* add) {
  const int32_t type = vi(d, base + LE_WT_FILTER_TYPE);
  const int32_t slope = vi(d, base + LE_WT_FILTER_SLOPE);
  const int32_t circuit = filter_circuit(d, base);
  const float sr = (float)d->sample_rate;
  /* the frequency on a ten-octave knob from 20 Hz, the matrix moving it */
  if (!f->fresh) f->place = log2f(vf(d, base + LE_WT_FILTER_FREQUENCY) / 20.0f) / 10.0f;
  f->fresh = 1;
  memcpy(f->add, add, sizeof f->add);
  const float hz = 20.0f * exp2f(clamp01(f->place + add[0]) * 10.0f);
  const float res = clampf(vf(d, base + LE_WT_FILTER_RESONANCE) + add[1] * 1.25f, 0.0f, 1.25f);
  const float drive_db = clampf(vf(d, base + LE_WT_FILTER_DRIVE) + add[2] * 24.0f, 0.0f, 24.0f);
  const float morph = clamp01(vf(d, base + LE_WT_FILTER_MORPH) + add[3]);
  const int32_t key = ((circuit * 8 + type) * 2 + slope) + 1;
  const int fresh = f->key != key;
  f->key = key;
  if (circuit != LE_CIRC_CLEAN) {
    const float drive = mm_db_gain(drive_db);
    for (int32_t c = 0; c < 2; ++c) {
      if (fresh) le_circuit_init(&f->circ[c], (double)sr, type, circuit, slope, 0.5f);
      le_circuit_set(&f->circ[c], hz, res, drive, 0.0f);
      if (type == 4) le_circuit_set_morph(&f->circ[c], morph, 0.0f);
      if (fresh) le_circuit_reset(&f->circ[c]);
    }
    return;
  }
  if (fresh) memset(f->s, 0, sizeof f->s);
  const double w = fmin(2.0 * WT_PI * (double)hz / (double)sr, 3.1337);
  const double q = fmin(fmax((double)res, 0.0), 0.99);
  f->g = tan_p(w * 0.5);
  f->k[0] = 2.0 * (1.0 - q);
  f->k[1] = 2.0 * (1.0 - q * 0.5);
  for (int32_t st = 0; st < 2; ++st) f->h[st] = f->g / (f->g * (f->g + f->k[st]) + 1.0);
  /* the morph's weights: low, band, high */
  const float u = morph * 4.0f;
  const float cl = clamp01(fabsf(u - 1.5f) - 0.5f);
  const float ch = clamp01(1.5f - fabsf(u - 2.5f));
  const float sw = cl + ch;
  f->w[0] = (double)cl;
  f->w[1] = (double)sqrtf(fmaxf(0.0f, 1.0f - sw * sw));
  f->w[2] = (double)ch;
}

static void filter_tick(le_wavetable* d, le_wt_voice* v, int32_t i, double* l, double* r) {
  const int32_t base = LE_WT_FILTER1 + i * LE_WT_FILTER_FIELDS;
  const float* add = &v->mod.add[i == 0 ? T_F1 : T_F2];
  le_wt_filter* f = &v->filter[i];
  if (!vi(d, base + LE_WT_FILTER_ON)) return;
  if (!f->fresh || f->key == 0 || memcmp(add, f->add, sizeof f->add) != 0) {
    filter_set(d, f, base, add);
  }
  if (filter_circuit(d, base) != LE_CIRC_CLEAN) {
    *l = (double)le_circuit_tick(&f->circ[0], (float)*l);
    *r = (double)le_circuit_tick(&f->circ[1], (float)*r);
    return;
  }
  const int32_t type = vi(d, base + LE_WT_FILTER_TYPE);
  const int32_t stages = vi(d, base + LE_WT_FILTER_SLOPE) ? 2 : 1;
  const double g = f->g;
  double* io[2] = {l, r};
  for (int32_t st = 0; st < stages; ++st) {
    const double k = f->k[st], h = f->h[st];
    for (int32_t c = 0; c < 2; ++c) {
      double* s = f->s[st][c];
      const double x = *io[c];
      const double vb = h * ((x - s[1]) - (g + k) * s[0]);
      const double vl = h * (s[0] + g * (x - s[1]));
      const double band = s[0] + vb;
      const double low = s[1] + vl;
      s[0] = s[0] + vb + vb;
      s[1] = s[1] + vl + vl;
      const double high = (x - k * band) - low;
      double y;
      switch (type) {
        case 0: y = low; break;
        case 1: y = high; break;
        case 2: y = band; break;
        case 3: y = low + high; break;
        default: y = f->w[0] * low + f->w[1] * band + f->w[2] * high; break;
      }
      *io[c] = y;
    }
  }
}

/* ---- voices ---- */

static void voice_note(le_wavetable* d, le_wt_voice* v) {
  for (int32_t e = 0; e < 3; ++e) {
    const env_def p = env_settings(d, v, e);
    env_start(&v->env[e], &p);
  }
  for (int32_t l = 0; l < 2; ++l) lfo_start(d, v, l);
}

static void voice_start(le_wavetable* d, le_wt_voice* v, const le_wt_key* k, int legato) {
  const float glide = vf(d, LE_WT_GLIDE);
  const float to = (float)k->key;
  if (glide > 0.0f && d->has_last) {
    v->pitch = legato || v->state != V_FREE ? v->pitch : d->last_note;
    v->glide_left = (int32_t)(glide * (float)d->sample_rate);
    if (v->glide_left < 1) v->glide_left = 1;
    v->glide_step = (to - v->pitch) / (float)v->glide_left;
  } else {
    v->pitch = to;
    v->glide_left = 0;
  }
  d->last_note = to;
  d->has_last = 1;
  v->note = k->key;
  v->origin = k->origin;
  v->velocity = k->velocity;
  v->start = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  if (!legato) {
    const int was_free = v->state == V_FREE;
    uint32_t seed[2] = {d->rng += 0x9E3779B9u, 0x2545F491u};
    v->random = lfo_random(seed) * 0.5f + 0.5f;
    if (was_free) {
      memset(&v->mod, 0, sizeof v->mod);
      for (int32_t t = 0; t < LE_WT_MOD_TARGETS; ++t) v->mod.mul[t] = 1.0f;
      for (int32_t o = 0; o < 2; ++o) {
        le_wt_osc* s = &v->osc[o];
        s->note_cache = -1.0f;
        s->rebuild_left = 0;
        s->rebuild_slot = 0;
        s->rebuild_period = (int32_t)fmaxf(1.0f, (float)d->sample_rate * 0.007f * 0.125f);
        for (int32_t u = 0; u < LE_WT_UNISON_MAX; ++u) {
          s->u[u].phase = 0.0;
          s->u[u].built = 0;
        }
      }
      v->sub.phase = 0.0;
      v->sub.note_cache = -1.0f;
      v->sub.h1 = v->sub.w1 = 0.0f;
      for (int32_t i = 0; i < 2; ++i) v->filter[i].key = 0;
    }
    voice_note(d, v);
  }
  v->state = V_HELD;
  v->fade = 1.0f;
  v->fade_left = 0;
}

static void voice_release(le_wavetable* d, le_wt_voice* v) {
  if (v->state == V_FREE) return;
  for (int32_t e = 0; e < 3; ++e) {
    const env_def p = env_settings(d, v, e);
    env_release(&v->env[e], &p);
  }
  v->state = V_RELEASED;
}

static void voice_fade(le_wavetable* d, le_wt_voice* v) {
  if (v->state == V_FREE || v->fade_left > 0) return;
  v->fade_left = (int32_t)(0.005f * (float)d->sample_rate);
  if (v->fade_left < 1) v->fade_left = 1;
  v->fade_step = -v->fade / (float)v->fade_left;
}

static int32_t voice_count(const le_wavetable* d) {
  static const int32_t counts[7] = {2, 3, 4, 5, 6, 7, 8};
  if (vi(d, LE_WT_MONO_POLY) == 0) return 1;
  int32_t n = counts[vi(d, LE_WT_POLY_VOICES)];
  return n < d->voice_limit ? n : d->voice_limit;
}

static int voice_sounding(const le_wt_voice* v) {
  return v->state != V_FREE && v->fade_left == 0;
}

static int32_t sounding_count(const le_wavetable* d) {
  int32_t n = 0;
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) n += voice_sounding(&d->voices[i]);
  return n;
}

static le_wt_voice* oldest(le_wavetable* d, int released_only) {
  le_wt_voice* best = NULL;
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) {
    le_wt_voice* v = &d->voices[i];
    if (!voice_sounding(v)) continue;
    if (released_only && v->state == V_HELD) continue;
    if (best == NULL || v->start < best->start) best = v;
  }
  return best;
}

int32_t le_wavetable_init(le_wavetable* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  tables_ensure();
  /* the wavetables stay: a device keeps its tables across re-inits */
  const size_t keep = offsetof(le_wavetable, live);
  memset(d, 0, keep);
  d->sample_rate = sample_rate;
  d->bpm = 120.0f;
  d->voice_limit = LE_WT_VOICE_SLOTS;
  d->rng = 0x1234567u;
  for (int32_t p = 0; p < LE_WT_PARAMS; ++p) d->values[p] = le_wavetable_default(p);
  const double sr = (double)(float)sample_rate;
  const float c = (float)tan(WT_PI * fmin(20.0, sr * 0.45) / sr);
  d->sub_g = 1.0f / (1.0f + c);
  d->sub_c = (c - 1.0f) / (c + 1.0f);
  d->rev = 1;
  find_cells(d);
  return 0;
}

void le_wavetable_set_values(le_wavetable* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t p = 0; p < LE_WT_PARAMS; ++p) d->values[p] = le_wavetable_clamp(p, values[p]);
  ++d->rev;
  find_cells(d);
}

void le_wavetable_set_tempo(le_wavetable* d, float bpm) {
  if (d == NULL || !(bpm > 0.0f) || bpm == d->bpm) return;
  d->bpm = bpm;
  ++d->rev;
}

static void held_remove(le_wavetable* d, uint32_t origin) {
  int32_t w = 0;
  for (int32_t i = 0; i < d->held_n; ++i) {
    if (d->held[i].origin != origin) d->held[w++] = d->held[i];
  }
  d->held_n = w;
}

int32_t le_wavetable_note_on(le_wavetable* d, uint32_t origin, int32_t note, float velocity,
                             int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  if (!chord) le_wavetable_note_off(d, origin);
  const le_wt_key k = {note, velocity / 127.0f, origin};
  if (d->held_n == LE_WT_HELD_MAX) {
    memmove(&d->held[0], &d->held[1], sizeof(le_wt_key) * (LE_WT_HELD_MAX - 1));
    d->held_n--;
  }
  d->held[d->held_n++] = k;
  if (vi(d, LE_WT_MONO_POLY) == 0) {
    le_wt_voice* v = &d->voices[0];
    const int legato = v->state == V_HELD || v->state == V_SUSTAINED;
    voice_start(d, v, &k, legato);
    return 0;
  }
  /* a free voice, else the oldest is stolen */
  le_wt_voice* v = NULL;
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS && v == NULL; ++i) {
    if (d->voices[i].state == V_FREE) v = &d->voices[i];
  }
  while (sounding_count(d) >= voice_count(d)) {
    le_wt_voice* o = oldest(d, 0);
    if (o == NULL) break;
    voice_fade(d, o);
    d->stolen++;
  }
  if (v == NULL) {
    /* every slot busy: the quietest fading one restarts */
    for (int32_t i = 0; i < LE_WT_VOICE_SLOTS && v == NULL; ++i) {
      if (d->voices[i].fade_left > 0) v = &d->voices[i];
    }
    if (v == NULL) v = oldest(d, 0);
    if (v == NULL) return -1;
    v->state = V_FREE;
  }
  voice_start(d, v, &k, 0);
  return 0;
}

void le_wavetable_note_off(le_wavetable* d, uint32_t origin) {
  if (d == NULL) return;
  held_remove(d, origin);
  if (vi(d, LE_WT_MONO_POLY) == 0) {
    le_wt_voice* v = &d->voices[0];
    if (v->origin != origin || v->state != V_HELD) return;
    if (d->held_n > 0) {
      voice_start(d, v, &d->held[d->held_n - 1], 1);
      return;
    }
    if (d->sustain_n > 0) v->state = V_SUSTAINED;
    else voice_release(d, v);
    return;
  }
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) {
    le_wt_voice* v = &d->voices[i];
    if (v->state != V_HELD || v->origin != origin) continue;
    if (d->sustain_n > 0) v->state = V_SUSTAINED;
    else voice_release(d, v);
  }
}

static void release_sustained(le_wavetable* d) {
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) {
    if (d->voices[i].state == V_SUSTAINED) voice_release(d, &d->voices[i]);
  }
}

int32_t le_wavetable_sustain(le_wavetable* d, uint32_t origin, int on) {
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
  if (d->sustain_n >= LE_WT_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  return 0;
}

void le_wavetable_expression(le_wavetable* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  if (kind == LE_SYNTH_BEND) d->bend = clampf(value, -1.0f, 1.0f);
  else if (kind == LE_SYNTH_MOD) d->mod_wheel = clamp01(value);
  else if (kind == LE_SYNTH_PRESSURE) d->pressure = clamp01(value);
  else if (kind == LE_SYNTH_SLIDE) d->slide = clamp01(value);
}

void le_wavetable_release_matching(le_wavetable* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  const int32_t pedal = d->sustain_n;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) d->sustain[i] = d->sustain[--d->sustain_n];
  }
  if (pedal > 0 && d->sustain_n == 0) release_sustained(d);
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) {
    const le_wt_voice* v = &d->voices[i];
    if (v->state == V_HELD && (v->origin & mask) == value) le_wavetable_note_off(d, v->origin);
  }
  for (int32_t i = d->held_n - 1; i >= 0; --i) {
    if (i < d->held_n && (d->held[i].origin & mask) == value) held_remove(d, d->held[i].origin);
  }
}

int32_t le_wavetable_held(const le_wavetable* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < d->held_n; ++i) {
    if (d->held[i].origin == origin) return 1;
  }
  return 0;
}

void le_wavetable_cut(le_wavetable* d) {
  if (d == NULL) return;
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) voice_fade(d, &d->voices[i]);
  d->held_n = 0;
  d->sustain_n = 0;
  d->bend = d->mod_wheel = d->pressure = d->slide = 0.0f;
}

void le_wavetable_set_voice_limit(le_wavetable* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_WT_VOICE_SLOTS ? LE_WT_VOICE_SLOTS : limit;
  while (sounding_count(d) > d->voice_limit) {
    if (!le_wavetable_fade_oldest(d, 0)) break;
  }
}

void le_wavetable_share_clock(le_wavetable* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

uint64_t le_wavetable_oldest(const le_wavetable* d, int released) {
  if (d == NULL) return UINT64_MAX;
  le_wt_voice* v = oldest((le_wavetable*)d, released);
  return v == NULL ? UINT64_MAX : v->start;
}

int32_t le_wavetable_fade_oldest(le_wavetable* d, int released) {
  if (d == NULL) return 0;
  le_wt_voice* v = oldest(d, released);
  if (v == NULL) return 0;
  voice_fade(d, v);
  d->stolen++;
  return 1;
}

int32_t le_wavetable_active(const le_wavetable* d) {
  return d == NULL ? 0 : sounding_count(d);
}

int32_t le_wavetable_fading(const le_wavetable* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_WT_VOICE_SLOTS; ++i) {
    n += d->voices[i].state != V_FREE && d->voices[i].fade_left > 0;
  }
  return n;
}

int32_t le_wavetable_voices_added(const le_wavetable* d, int32_t more, int32_t note, float velocity) {
  (void)velocity;
  /* at its own limit a note plays beside the one it takes over from, which
   * fades */
  return vi(d, LE_WT_MONO_POLY) == 0 ? le_voices_added(sounding_count(d) + more, 1, 1) : 1;
}

int32_t le_wavetable_voices_kept(const le_wavetable* d) {
  return le_wavetable_active(d);
}

/* One voice, one sample, into l and r. */
static void voice_sample(le_wavetable* d, le_wt_voice* v, float bend, float wheel, float pressure,
                         double* out_l, double* out_r) {
  /* the envelopes and the LFOs, then the matrix */
  for (int32_t e = 0; e < 3; ++e) env_step(d, v, e);
  for (int32_t l = 0; l < 2; ++l) lfo_tick(d, v, l);
  if (v->glide_left > 0) {
    v->pitch += v->glide_step;
    if (--v->glide_left == 0) v->pitch = (float)v->note;
  }
  eval_matrix(d, v, v->pitch, bend, wheel, pressure);
  const float pitch = v->pitch + v->mod.add[T_PITCH_MOD] * 48.0f + vf(d, LE_WT_TRANSPOSE);
  const float s = sub_tick(d, v, pitch);
  float l1, r1, l2, r2;
  osc_tick(d, v, 0, pitch, &l1, &r1);
  osc_tick(d, v, 1, pitch, &l2, &r2);
  double l, r;
  const int32_t routing = vi(d, LE_WT_FILTER_ROUTING);
  if (routing == 2) {
    double al = (double)s * 0.5 + (double)l1, ar = (double)s * 0.5 + (double)r1;
    double bl = (double)s * 0.5 + (double)l2, br = (double)s * 0.5 + (double)r2;
    filter_tick(d, v, 0, &al, &ar);
    filter_tick(d, v, 1, &bl, &br);
    l = al + bl;
    r = ar + br;
  } else if (routing == 1) {
    double al = (((double)s + (double)l1) + (double)l2) * 0.5;
    double ar = (((double)s + (double)r1) + (double)r2) * 0.5;
    double bl = al, br = ar;
    filter_tick(d, v, 0, &al, &ar);
    filter_tick(d, v, 1, &bl, &br);
    l = al + bl;
    r = ar + br;
  } else {
    l = ((double)s + (double)l1) + (double)l2;
    r = ((double)s + (double)r1) + (double)r2;
    filter_tick(d, v, 0, &l, &r);
    filter_tick(d, v, 1, &l, &r);
  }
  const float amp = v->env[0].y * v->mod.mul[T_AMP_MOD];
  float g = amp;
  if (v->fade_left > 0) {
    v->fade += v->fade_step;
    if (--v->fade_left == 0) {
      v->fade = 0.0f;
      v->state = V_FREE;
    }
    g *= v->fade;
  }
  *out_l += l * (double)g;
  *out_r += r * (double)g;
  if (v->env[0].stage == ENV_IDLE && v->state == V_RELEASED) v->state = V_FREE;
}

/* What a voice keeps from sample to sample, to be worked out again once a
 * value has changed. */
static void voice_refresh(const le_wavetable* d, le_wt_voice* v) {
  if (v->rev == d->rev) return;
  v->rev = d->rev;
  v->clear = 1;
  for (int32_t i = 0; i < 2; ++i) {
    v->lfo[i].fresh = v->filter[i].fresh = 0;
    v->osc[i].spread = -1.0f;
    v->osc[i].panned = 0.0f;
  }
}

void le_wavetable_render(le_wavetable* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  take_tables(d);
  const float volume = vf(d, LE_WT_VOLUME);
  /* a voice at a time: each is large, and none hears another */
  for (int32_t from = 0; from < frames; from += LE_WT_BLOCK) {
    const int32_t n = frames - from < LE_WT_BLOCK ? frames - from : LE_WT_BLOCK;
    double l[LE_WT_BLOCK] = {0.0}, r[LE_WT_BLOCK] = {0.0};
    for (int32_t k = 0; k < LE_WT_VOICE_SLOTS; ++k) {
      le_wt_voice* v = &d->voices[k];
      if (v->state != V_FREE) voice_refresh(d, v);
      for (int32_t i = 0; i < n && v->state != V_FREE; ++i) {
        voice_sample(d, v, d->bend, d->mod_wheel, d->pressure, &l[i], &r[i]);
      }
    }
    for (int32_t i = 0; i < n; ++i) {
      left[from + i] = (float)(l[i] * (double)volume);
      right[from + i] = (float)(r[i] * (double)volume);
    }
  }
  d->clock += (uint64_t)frames;
}
