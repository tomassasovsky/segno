/*
 * instrument_fx_shifter.c — Shifter after an instrument (SEG-109,
 * LE_INST_FX_SHIFTER in instrument_fx.h): the sound moved by a pitch, by a
 * frequency or multiplied by a tone, with a wave and the sound's own level to
 * move it, and a delay in front that takes its output back. What moves it is
 * worked out every 32 frames.
 */
#include "instrument_fx_dsp.h"

enum { SHF_PITCH, SHF_FREQUENCY, SHF_RING };
enum { SHF_EVERY = 32, SHF_SECTIONS = 4 };
enum {
  SHF_SINE,
  SHF_TRIANGLE,
  SHF_ROUNDER,
  SHF_STEPS_8,
  SHF_STEPS_16,
  SHF_SAW_UP,
  SHF_SAW_DOWN,
  SHF_SQUARE,
  SHF_RANDOM,
  SHF_HELD
};

/* The longest delay and pitch window, in seconds. */
#define SHF_DELAY 8
#define SHF_WINDOW 0.35f

/* The last frames of a sound; what is older than `held` is silence. */
typedef struct shf_line {
  float* mem;
  int32_t frames, at, held;
} shf_line;

/* An oscillator as an arrow, and how far it turns a frame. */
typedef struct shf_arrow {
  float c, s;
  float by_c, by_s;
} shf_arrow;

/* Half of a half-band filter: four all-pass sections, one or two frames deep. */
typedef struct shf_branch {
  float in[SHF_SECTIONS][2], out[SHF_SECTIONS][2];
} shf_branch;

typedef struct shf_half {
  shf_branch a, b;
  float late;
} shf_half;

typedef struct shf_channel {
  float control;         /* semitones or Hz */
  float tone;            /* the low-pass's */
  float rumble;          /* the delay's high-pass's */
  float wave;            /* the smoothing of what moves it */
  shf_line taps, delay;
  float phase, by;       /* the two taps' */
  float level, step;     /* how much of them is heard, against a plain delay */
  int32_t fading;
  shf_arrow osc[2];
  shf_half half[2];
} shf_channel;

typedef struct shifter {
  fx_glide v;
  float rate, beats; /* frames a second, beats a minute */
  int32_t mode;
  int32_t count;
  int32_t half_window;
  float dry, wet;
  float tone_k, rumble_k, wave_k;
  float attack, release, envelope;
  float follow, coarse, fine, sweep; /* the mode's own of each */
  float drive;
  double phase[2], by[2]; /* the wave's */
  double lean;            /* added to a step, to stay with the song */
  float offset, ahead;
  fx_song song;
  float before;           /* where the wave was a step ago */
  float rounder[2], rounder_k;
  float held[2], goal[2], ramp[2];
  int32_t ramp_left;
  uint32_t seed[2];
  int32_t linked;
  float link_k;
  float delay, delay_goal, delay_k;
  float peak, peak_k;
  shf_channel ch[2];
  float mem[];
} shifter;

static int32_t shf_window_frames(int32_t rate) { return (int32_t)((float)rate * SHF_WINDOW) + 4; }

static int32_t shf_delay_frames(int32_t rate) { return rate * SHF_DELAY + 4; }

static size_t shf_size(int32_t sample_rate) {
  const size_t frames =
      (size_t)shf_window_frames(sample_rate) + (size_t)shf_delay_frames(sample_rate);
  return sizeof(shifter) + 2 * frames * sizeof(float);
}

static float shf_default(int32_t p) {
  switch (p) {
    case LE_IFX_SHF_ON:
    case LE_IFX_SHF_DRY_WET:
    case LE_IFX_SHF_DELAY_SYNC:
      return 1.0f;
    case LE_IFX_SHF_TONE:
      return 22000.0f;
    case LE_IFX_SHF_WINDOW:
      return 0.08f;
    case LE_IFX_SHF_RING_COARSE:
      return 1000.0f;
    case LE_IFX_SHF_LFO_RATE:
      return 0.5f;
    case LE_IFX_SHF_LFO_BEATS:
      return 12.0f;
    case LE_IFX_SHF_PHASE:
      return 180.0f;
    case LE_IFX_SHF_ATTACK:
      return 0.006f;
    case LE_IFX_SHF_RELEASE:
      return 0.2f;
    case LE_IFX_SHF_DELAY_TIME:
      return 0.25f;
    case LE_IFX_SHF_DELAY_BEATS:
      return 9.0f;
    default:
      return 0.0f;
  }
}

static float shf_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_SHF_MODE:
      return fx_choice(v, 2.0f);
    case LE_IFX_SHF_TONE:
      return fx_clamp(v, 300.0f, 22000.0f);
    case LE_IFX_SHF_PITCH_COARSE:
      return fx_choice(v + 24.0f, 48.0f) - 24.0f;
    case LE_IFX_SHF_PITCH_FINE:
    case LE_IFX_SHF_DUTY:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_SHF_WINDOW:
      return fx_clamp(v, 0.01f, SHF_WINDOW);
    case LE_IFX_SHF_SHIFT_COARSE:
      return fx_clamp(v, -10000.0f, 10000.0f);
    case LE_IFX_SHF_RING_COARSE:
      return fx_clamp(v, 1.0f, 10000.0f);
    case LE_IFX_SHF_SHIFT_FINE:
      return fx_clamp(v, -500.0f, 500.0f);
    case LE_IFX_SHF_DRIVE:
    case LE_IFX_SHF_LFO_PITCH:
      return fx_clamp(v, 0.0f, 24.0f);
    case LE_IFX_SHF_LFO_HZ:
      return fx_clamp(v, 0.0f, 5000.0f);
    case LE_IFX_SHF_LFO_WAVE:
      return fx_choice(v, 9.0f);
    case LE_IFX_SHF_LFO_RATE:
      return fx_clamp(v, 0.01f, 50.0f);
    case LE_IFX_SHF_LFO_BEATS:
    case LE_IFX_SHF_DELAY_BEATS:
      return fx_choice(v, 21.0f);
    case LE_IFX_SHF_PHASE:
    case LE_IFX_SHF_LFO_OFFSET:
      return fx_clamp(v, 0.0f, 360.0f);
    case LE_IFX_SHF_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case LE_IFX_SHF_DRY_WET:
    case LE_IFX_SHF_RANDOM_WIDTH:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_SHF_ATTACK:
      return fx_clamp(v, 0.0001f, 0.03f);
    case LE_IFX_SHF_RELEASE:
      return fx_clamp(v, 0.0001f, 0.4f);
    case LE_IFX_SHF_FOLLOW_HZ:
      return fx_clamp(v, -5000.0f, 5000.0f);
    case LE_IFX_SHF_FOLLOW_PITCH:
      return fx_clamp(v, -24.0f, 24.0f);
    case LE_IFX_SHF_DELAY_TIME:
      return fx_clamp(v, 0.01f, (float)SHF_DELAY);
    case LE_IFX_SHF_FEEDBACK:
      return fx_clamp(v, 0.0f, 1.5f);
    default:
      return fx_switch(v);
  }
}

static int shf_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_SHF_DRY_WET:
    case LE_IFX_SHF_TONE:
    case LE_IFX_SHF_PITCH_FINE:
    case LE_IFX_SHF_SHIFT_COARSE:
    case LE_IFX_SHF_RING_COARSE:
    case LE_IFX_SHF_SHIFT_FINE:
    case LE_IFX_SHF_DRIVE:
    case LE_IFX_SHF_LFO_HZ:
    case LE_IFX_SHF_LFO_PITCH:
    case LE_IFX_SHF_LFO_RATE:
    case LE_IFX_SHF_FOLLOW_HZ:
    case LE_IFX_SHF_FOLLOW_PITCH:
    case LE_IFX_SHF_FEEDBACK:
      return 0;
    default:
      return 1;
  }
}

static int shf_is(const shifter* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* ---- the settings ---- */

/* `v` through its place on a control that bends by `e`, and back, as presets
 * keep it. */
static float shf_bent(float v, float lo, float hi, float e) {
  const float place = fx_clamp(le_powf((v - lo) / (hi - lo), 1.0f / e), 0.0f, 1.0f);
  return le_powf(place, e) * (hi - lo) + lo;
}

/* The same for one that bends both ways from its middle. */
static float shf_bent_both(float v, float most, float e) {
  const float u = le_powf(fabsf(v) / most, 1.0f / e);
  const float place = v < 0.0f ? (1.0f - u) * 0.5f : 0.5f + u * 0.5f;
  return place >= 0.5f ? most * le_powf(2.0f * (place - 0.5f), e)
                       : -(most * le_powf(1.0f - 2.0f * place, e));
}

static float shf_log(float v, float lo, float hi) {
  const float a = le_log10f(lo), range = le_log10f(hi) - a;
  return fx_exp2(((le_log10f(v) - a) / range * range + a) * 3.321928f);
}

/* How far a one-pole goes in a frame that takes `frames` to arrive. */
static float shf_ease(float frames) { return -le_expm1f(-1.0f / fmaxf(frames, 1.0e-6f)); }

static float shf_low_k(float hz, float rate) {
  const float w = 2.0f * fx_tan_half(6.2831855f * hz / rate);
  return w / (w + 2.0f);
}

static inline float shf_low(float k, float* s, float x) {
  const float by = k * (x - *s);
  const float y = *s + by;
  *s = y + by;
  return y;
}

/* Whole notes, longest first. */
static const float kShfNotes[22] = {
    8.0f,        6.0f,        4.0f,         3.0f,         2.0f,         1.5f,
    1.0f,        0.75f,       0.5f,         0.375f,       1.0f / 3.0f,  0.3125f,
    0.25f,       0.1875f,     1.0f / 6.0f,  0.125f,       1.0f / 12.0f, 1.0f / 16.0f,
    1.0f / 24.0f, 1.0f / 32.0f, 1.0f / 48.0f, 1.0f / 64.0f};

/* What moves it: how fast, and how the right side goes. */
static void shf_wave_settings(shifter* d) {
  static const float starts[10] = {0.0f, 0.75f, 0.0f, 0.75f, 0.75f, 0.5f, 0.5f, 0.0f, 0.0f, 0.0f};
  const float* v = d->v.now;
  const int kind = (int)v[LE_IFX_SHF_LFO_WAVE], sync = shf_is(d, LE_IFX_SHF_LFO_SYNC);
  float hz = sync ? d->beats / (240.0f * kShfNotes[(int)v[LE_IFX_SHF_LFO_BEATS]])
                  : shf_log(v[LE_IFX_SHF_LFO_RATE], 0.01f, 50.0f);
  if (kind == SHF_HELD) hz *= 4.0f;
  const float steps = d->rate / (float)SHF_EVERY;
  d->by[0] = d->by[1] = (double)hz / (double)steps;
  d->ahead = kind == SHF_HELD ? v[LE_IFX_SHF_RANDOM_WIDTH] * 0.5f : v[LE_IFX_SHF_PHASE] / 360.0f;
  if (shf_is(d, LE_IFX_SHF_SPIN_ON) && !sync) {
    d->by[1] *= 1.0 + (double)v[LE_IFX_SHF_SPIN];
    if (v[LE_IFX_SHF_SPIN] <= 0.0f) d->ahead = 0.0f;
  }
  d->offset = sync ? v[LE_IFX_SHF_LFO_OFFSET] / 360.01f + starts[kind] : 0.0f;
  d->offset -= (float)(int32_t)d->offset;
}

/* A wave at the tempo goes where the song is, `i` frames on, when that has
 * moved, and otherwise leans towards it for a step. */
static void shf_to_song(shifter* d, int32_t i) {
  d->lean = 0.0;
  if (!shf_is(d, LE_IFX_SHF_LFO_SYNC)) return;
  const float* v = d->v.now;
  const double whole = v[LE_IFX_SHF_LFO_WAVE] == (float)SHF_HELD ? 1.0 : 4.0;
  const double beats = whole * (double)kShfNotes[(int)v[LE_IFX_SHF_LFO_BEATS]];
  if (!d->song.moved) {
    d->lean = fx_song_lean(&d->song, i, beats, d->phase[0], SHF_EVERY) * SHF_EVERY;
    return;
  }
  d->phase[0] = (double)(float)fx_song_turn(&d->song, i, beats);
  d->phase[1] = d->phase[0] + (double)d->ahead;
  if (d->phase[1] >= 1.0) d->phase[1] -= 1.0;
}

static void shf_delay_settings(shifter* d) {
  const float* v = d->v.now;
  const float seconds =
      shf_is(d, LE_IFX_SHF_DELAY_SYNC)
          ? fminf(240.0f * kShfNotes[21 - (int)v[LE_IFX_SHF_DELAY_BEATS]] / d->beats,
                  (float)SHF_DELAY)
          : v[LE_IFX_SHF_DELAY_TIME];
  d->delay_goal = seconds * d->rate;
  /* the pitch's own delay is part of it */
  if (d->mode == SHF_PITCH) d->delay_goal = fmaxf(1.0f, d->delay_goal - (float)d->half_window);
}

static void shf_coefficients(shifter* d) {
  const float* v = d->v.now;
  const float mix = v[LE_IFX_SHF_DRY_WET];
  const int ring = d->mode == SHF_RING;
  d->dry = ring ? 1.0f - mix : sqrtf(1.0f - mix);
  d->wet = ring ? mix : sqrtf(mix);
  const float tone = shf_bent(v[LE_IFX_SHF_TONE], 300.0f, 22000.0f, 3.0f);
  d->tone_k = v[LE_IFX_SHF_TONE] < 22000.0f ? shf_low_k(tone, d->rate) : 0.0f;
  const float window = shf_bent(v[LE_IFX_SHF_WINDOW], 0.01f, SHF_WINDOW, 3.0f);
  d->half_window = (int32_t)(d->rate * window * 0.5f + 0.5f);
  if (d->mode == SHF_PITCH) {
    d->follow = shf_bent_both(v[LE_IFX_SHF_FOLLOW_PITCH], 24.0f, 3.0f);
    d->sweep = shf_bent(v[LE_IFX_SHF_LFO_PITCH], 0.0f, 24.0f, 3.0f);
    d->coarse = v[LE_IFX_SHF_PITCH_COARSE];
    d->fine = v[LE_IFX_SHF_PITCH_FINE];
  } else {
    d->follow = shf_bent_both(v[LE_IFX_SHF_FOLLOW_HZ], 5000.0f, 4.0f);
    d->sweep = shf_bent(v[LE_IFX_SHF_LFO_HZ], 0.0f, 5000.0f, 4.0f);
    d->coarse = ring ? shf_log(v[LE_IFX_SHF_RING_COARSE], 1.0f, 10000.0f)
                     : v[LE_IFX_SHF_SHIFT_COARSE];
    d->fine = shf_bent_both(v[LE_IFX_SHF_SHIFT_FINE], 500.0f, 3.0f);
  }
  if (!shf_is(d, LE_IFX_SHF_FOLLOW_ON)) d->follow = 0.0f;
  d->attack = shf_ease(v[LE_IFX_SHF_ATTACK] * d->rate);
  d->release = shf_ease(v[LE_IFX_SHF_RELEASE] * d->rate);
  d->drive = le_exp10f(v[LE_IFX_SHF_DRIVE] * 0.05f);
  shf_wave_settings(d);
  shf_delay_settings(d);
}

/* ---- starting over ---- */

/* The shifter of the mode and the delay in front of it, from silence. */
static void shf_clear_mode(shifter* d) {
  d->count = 0;
  d->peak = 0.0f;
  d->delay = d->delay_goal;
  for (int k = 0; k < 2; ++k) {
    shf_channel* c = &d->ch[k];
    memset(c->half, 0, sizeof(c->half));
    for (int o = 0; o < 2; ++o) c->osc[o] = (shf_arrow){1.0f, 0.0f, 1.0f, 0.0f};
    c->rumble = 0.0f;
    c->delay.held = 0;
  }
}

static uint32_t shf_draw_bits(shifter* d) {
  const uint32_t t = d->seed[0] ^ (d->seed[0] << 10);
  const uint32_t n = d->seed[1] ^ (d->seed[1] >> 10) ^ t ^ (t >> 13);
  d->seed[0] = d->seed[1];
  return d->seed[1] = n;
}

/* -1..1 */
static float shf_random(shifter* d) {
  const union {
    uint32_t i;
    float f;
  } u = {0x40000000u | (shf_draw_bits(d) >> 9)};
  return u.f - 3.0f;
}

static int shf_reset(void* p) {
  shifter* d = (shifter*)p;
  shf_clear_mode(d);
  d->envelope = 0.0f;
  d->phase[0] = 0.0;
  d->phase[1] = (double)d->ahead;
  if (d->phase[1] >= 1.0) d->phase[1] -= 1.0;
  d->song.moved = 1;
  d->before = 2.0f; /* so the first step draws */
  d->rounder[0] = d->rounder[1] = 0.0f;
  d->held[0] = d->held[1] = shf_random(d);
  d->ramp_left = 0;
  for (int k = 0; k < 2; ++k) {
    shf_channel* c = &d->ch[k];
    c->control = c->tone = c->wave = c->phase = c->by = c->step = 0.0f;
    c->level = 1.0f;
    c->fading = 0;
    c->taps.held = 0;
  }
  return 1;
}

static void shf_init(void* p, int32_t sample_rate, const float* v) {
  shifter* d = (shifter*)p;
  d->rate = (float)sample_rate;
  d->beats = 120.0f;
  d->seed[0] = 0x2F6E2B1u;
  d->seed[1] = 0x9D2C5680u;
  const float steps = d->rate / (float)SHF_EVERY;
  d->rumble_k = shf_low_k(2.5f, d->rate);
  d->wave_k = shf_low_k(150.0f, steps);
  d->rounder_k = shf_ease(1.5915494f * steps);
  d->delay_k = shf_ease(0.4f * d->rate);
  d->peak_k = shf_ease(0.25f * d->rate);
  d->link_k = -le_expm1f(-6.9077554f / (0.4f * d->rate));
  const int32_t window = shf_window_frames(sample_rate), delay = shf_delay_frames(sample_rate);
  for (int k = 0; k < 2; ++k) {
    d->ch[k].taps = (shf_line){.mem = d->mem + k * window, .frames = window};
    d->ch[k].delay = (shf_line){.mem = d->mem + 2 * window + k * delay, .frames = delay};
  }
  fx_song_init(&d->song, sample_rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_SHF_PARAMS);
  d->mode = (int32_t)v[LE_IFX_SHF_MODE];
  shf_coefficients(d);
  (void)shf_reset(d);
}

static void shf_set_values(void* p, const float* v) {
  shifter* d = (shifter*)p;
  const int32_t mode = d->mode;
  const float ahead = d->ahead;
  d->song.moved |= d->v.now[LE_IFX_SHF_LFO_SYNC] != v[LE_IFX_SHF_LFO_SYNC] ||
                   d->v.now[LE_IFX_SHF_LFO_BEATS] != v[LE_IFX_SHF_LFO_BEATS] ||
                   d->v.now[LE_IFX_SHF_LFO_WAVE] != v[LE_IFX_SHF_LFO_WAVE];
  fx_glide_to(&d->v, v, shf_jumps);
  d->mode = (int32_t)v[LE_IFX_SHF_MODE];
  shf_coefficients(d);
  if (d->mode != mode) shf_clear_mode(d);
  if (d->ahead != ahead) {
    d->phase[1] = d->phase[0] + (double)d->ahead;
    if (d->phase[1] >= 1.0) d->phase[1] -= 1.0;
  }
}

static void shf_set_tempo(void* p, float bpm) {
  shifter* d = (shifter*)p;
  if (bpm <= 0.0f) bpm = 120.0f;
  if (bpm == d->beats) return;
  d->beats = bpm;
  shf_wave_settings(d);
  shf_delay_settings(d);
  /* before the first frame there is nothing to glide from */
  if (d->ch[0].delay.held == 0) d->delay = d->delay_goal;
}

static void shf_set_beat(void* p, const le_inst_beat* beat) {
  fx_song_set(&((shifter*)p)->song, beat);
}

/* ---- what moves it ---- */

static float shf_triangle(float p) { return 1.0f - fabsf(2.0f - fabsf(4.0f * p - 3.0f)); }

static float shf_duty(float duty, float x) {
  if (duty == 0.0f) return x;
  const float from = duty > 0.0f ? x - 1.0f : x;
  float e = from * from;
  e *= e;
  e *= e;
  if (duty > 0.0f) return 0.999f * (duty * (1.0f - e) + x * (1.0f - duty));
  return -duty * e + x * (1.0f + duty);
}

static float shf_wave(shifter* d, int kind, int k, float p) {
  const float saw = p < 0.5f ? 2.0f * p : 2.0f * p - 2.0f;
  switch (kind) {
    case SHF_SINE:
      return fx_sin(shf_triangle(p) * 1.5707964f);
    case SHF_TRIANGLE:
      return shf_triangle(p);
    case SHF_ROUNDER:
      d->rounder[k] =
          (p < 0.5f ? d->rounder_k : -d->rounder_k) + (1.0f - d->rounder_k) * d->rounder[k];
      return d->rounder[k];
    case SHF_STEPS_8:
      return shf_triangle(0.999f * floorf(8.0f * p + 0.5f) / 8.0f);
    case SHF_STEPS_16:
      return shf_triangle(0.999f * floorf(16.0f * p + 0.5f) / 16.0f);
    case SHF_SAW_UP:
      return saw;
    case SHF_SAW_DOWN:
      return -saw;
    default:
      return p < 0.5f ? 1.0f : -1.0f;
  }
}

/* A new pair of values each cycle, reached in a line or at once. */
static void shf_random_wave(shifter* d, int kind, int draws, float out[2]) {
  if (draws) {
    d->ramp_left = d->by[0] > 0.0 ? (int32_t)fmin(1.0 / d->by[0], 1.0e9) - 1 : 1;
    if (d->ramp_left < 1) d->ramp_left = 1;
    for (int k = 0; k < 2; ++k) {
      d->goal[k] = shf_random(d);
      d->ramp[k] = (d->goal[k] - d->held[k]) / (float)d->ramp_left;
      if (kind == SHF_HELD) d->held[k] = d->goal[k];
    }
  }
  out[0] = d->held[0];
  out[1] = d->held[0] * shf_triangle(d->ahead + 0.25f) + d->held[1] * shf_triangle(d->ahead);
  if (kind == SHF_RANDOM && d->ramp_left > 0) {
    --d->ramp_left;
    for (int k = 0; k < 2; ++k) d->held[k] = d->goal[k] - d->ramp[k] * (float)d->ramp_left;
  }
}

static void shf_modulation(shifter* d, float out[2]) {
  const int kind = (int)d->v.now[LE_IFX_SHF_LFO_WAVE];
  float x[2];
  for (int k = 0; k < 2; ++k) {
    x[k] = d->offset + (float)d->phase[k];
    x[k] -= (float)(int32_t)x[k];
    d->phase[k] += d->by[k] + d->lean;
    if (d->phase[k] >= 1.0) d->phase[k] -= 1.0;
  }
  if (kind >= SHF_RANDOM) {
    shf_random_wave(d, kind, x[0] < d->before, out);
  } else {
    for (int k = 0; k < 2; ++k) {
      out[k] = shf_wave(d, kind, k, shf_duty(d->v.now[LE_IFX_SHF_DUTY], x[k]));
    }
  }
  d->before = x[0];
  for (int k = 0; k < 2; ++k) out[k] = shf_low(d->wave_k, &d->ch[k].wave, out[k]);
}

/* ---- the oscillators ---- */

static void shf_turn_by(shf_arrow* a, float angle) {
  a->by_c = le_cosf(angle);
  a->by_s = le_sinf(angle);
}

static inline void shf_turn(shf_arrow* a) {
  const float c = a->c * a->by_c - a->s * a->by_s;
  a->s = a->by_c * a->s + a->c * a->by_s;
  a->c = c;
}

static void shf_unit(shf_arrow* a) {
  const float by = 1.0f / sqrtf(a->c * a->c + a->s * a->s);
  a->c *= by;
  a->s *= by;
}

/* `a` turns as `lead` does and closes in on it, a radian a second. */
static void shf_follow(shf_arrow* a, const shf_arrow* lead, float eps) {
  const float by = a->c * lead->s - a->s * lead->c > 0.0f ? eps : -eps;
  const float c = le_cosf(by), s = le_sinf(by);
  a->by_c = lead->by_c * c - lead->by_s * s;
  a->by_s = lead->by_s * c + lead->by_c * s;
}

static void shf_set_frequency(shifter* d, int k, int together) {
  shf_channel* c = &d->ch[k];
  const float hz = c->control, unit = 6.2831855f / d->rate, eps = 1.0f / d->rate;
  if (k == 1 && together) {
    for (int o = 0; o < 2; ++o) shf_follow(&c->osc[o], &d->ch[0].osc[o], eps);
    return;
  }
  shf_turn_by(&c->osc[0], unit * (d->rate * 0.25f - fminf(hz, 0.0f)));
  if (together && hz == 0.0f) {
    shf_follow(&c->osc[1], &c->osc[0], eps);
  } else {
    shf_turn_by(&c->osc[1], unit * (d->rate * 0.25f + fmaxf(hz, 0.0f)));
  }
}

static void shf_set_ring(shifter* d, int k, int together) {
  shf_channel* c = &d->ch[k];
  const float eps = 1.0f / d->rate;
  if (together && c->control == 0.0f) {
    for (int o = 0; o < 2; ++o) shf_turn_by(&c->osc[o], c->osc[o].s > 0.0f ? -eps : eps);
    return;
  }
  if (k == 1 && together) {
    for (int o = 0; o < 2; ++o) shf_follow(&c->osc[o], &d->ch[0].osc[o], eps);
    return;
  }
  const float half = c->control * 3.1415927f * eps;
  shf_arrow* a = &c->osc[0];
  shf_turn_by(a, half);
  c->osc[1] = *a;
  shf_turn(&c->osc[1]); /* the second is half a frame on */
  shf_turn_by(a, 2.0f * half);
  c->osc[1].by_c = a->by_c;
  c->osc[1].by_s = a->by_s;
}

static void shf_set_pitch(shifter* d, int k, float before) {
  shf_channel* c = &d->ch[k];
  const float window = (float)(2 * d->half_window);
  c->by = -(fx_exp2(c->control / 12.0f) - 1.0f) / window;
  if ((c->control == 0.0f) == (before == 0.0f)) return;
  const int32_t frames = (int32_t)(0.02f * d->rate);
  c->fading = frames;
  c->step = ((c->control == 0.0f ? 0.0f : 1.0f) - c->level) / (float)frames;
}

/* The step every 32 frames, at frame `i` of the block. */
static void shf_control(shifter* d, int32_t i) {
  float wave[2];
  shf_to_song(d, i);
  d->song.moved = 0;
  shf_modulation(d, wave);
  const float follow = d->follow * d->envelope;
  float before[2];
  for (int k = 0; k < 2; ++k) {
    shf_channel* c = &d->ch[k];
    const float fine = k == 1 && shf_is(d, LE_IFX_SHF_WIDE) ? -d->fine : d->fine;
    before[k] = c->control;
    c->control = follow + (wave[k] * d->sweep + (d->coarse + fine));
  }
  const int together = d->ch[0].control == d->ch[1].control;
  d->linked = together && d->ch[0].phase != d->ch[1].phase;
  for (int k = 0; k < 2; ++k) {
    if (d->mode == SHF_PITCH) {
      shf_set_pitch(d, k, before[k]);
      continue;
    }
    if (d->mode == SHF_FREQUENCY) {
      shf_set_frequency(d, k, together);
    } else {
      shf_set_ring(d, k, together);
    }
  }
  if (d->mode == SHF_PITCH) return;
  for (int k = 0; k < 2; ++k) {
    for (int o = 0; o < 2; ++o) shf_unit(&d->ch[k].osc[o]);
  }
}

/* ---- the three ways ---- */

static void shf_write(shf_line* l, float x) {
  l->at = l->at + 1 < l->frames ? l->at + 1 : 0;
  l->mem[l->at] = x;
  if (l->held < l->frames) ++l->held;
}

static inline float shf_back(const shf_line* l, int32_t ago) {
  if (ago >= l->held) return 0.0f;
  const int32_t i = l->at - ago;
  return l->mem[i < 0 ? i + l->frames : i];
}

static float shf_read(const shf_line* l, float ago) {
  const int32_t i = (int32_t)ago;
  const float a = shf_back(l, i);
  return a + (ago - (float)i) * (shf_back(l, i + 1) - a);
}

/* Two taps that slide along the last window, each faded out where it jumps. */
static float shf_pitch_run(shifter* d, shf_channel* c, float x) {
  const float window = (float)(2 * d->half_window);
  shf_write(&c->taps, x);
  if (c->fading > 0) {
    --c->fading;
    c->level = (c->control == 0.0f ? 0.0f : 1.0f) - c->step * (float)c->fading;
  }
  const float p = c->phase, q = p < 0.5f ? p + 0.5f : p - 0.5f;
  const float y = 4.0f * p * (1.0f - p) * shf_read(&c->taps, p * window) +
                  4.0f * q * (1.0f - q) * shf_read(&c->taps, q * window);
  c->phase += c->by;
  c->phase -= floorf(c->phase);
  if (c->phase >= 1.0f) c->phase = 0.9999999f;
  return c->level * y + (1.0f - c->level) * shf_back(&c->taps, d->half_window);
}

/* Sides that move alike come together. */
static void shf_link(shifter* d) {
  float by = d->ch[0].phase - d->ch[1].phase;
  by -= by > 0.5f ? 1.0f : by < -0.5f ? -1.0f : 0.0f;
  if (fabsf(by) <= 0.0001f) {
    d->ch[1].phase = d->ch[0].phase;
    d->linked = 0;
    return;
  }
  const float at = d->ch[1].phase + by * d->link_k;
  d->ch[1].phase = at - floorf(at);
}

static const float kShfA[SHF_SECTIONS] = {0.0771150813f, 0.482070625f, 0.796820462f, 0.941251457f};
static const float kShfB[SHF_SECTIONS] = {0.265968531f, 0.665104151f, 0.88410151f, 0.982005417f};

/* `deep`: 1 for sections two frames deep, 0 for one. */
static inline float shf_branch_run(shf_branch* b, const float* k, int deep, float x) {
  for (int n = 0; n < SHF_SECTIONS; ++n) {
    const float y = b->in[n][deep] + k[n] * (x - b->out[n][deep]);
    b->in[n][1] = b->in[n][0];
    b->in[n][0] = x;
    b->out[n][1] = b->out[n][0];
    b->out[n][0] = y;
    x = y;
  }
  return x;
}

static float shf_half_run(shf_half* h, float x) {
  const float b = h->late;
  h->late = shf_branch_run(&h->b, kShfB, 1, x);
  return 0.5f * (shf_branch_run(&h->a, kShfA, 1, x) + b);
}

/* Taken down to a quarter of the rate and back up a little further. */
static float shf_frequency_run(shf_channel* c, float x) {
  shf_turn(&c->osc[0]);
  shf_turn(&c->osc[1]);
  const float u = shf_half_run(&c->half[0], x * c->osc[0].c);
  const float v = shf_half_run(&c->half[1], x * c->osc[0].s);
  return u * c->osc[1].c + v * c->osc[1].s;
}

static float shf_saturate(float v) {
  v = fx_clamp(v, -1.5f, 1.5f);
  return v - 0.14814815f * v * v * v;
}

/* Multiplied by a tone at twice the rate. */
static float shf_ring_run(const shifter* d, shf_channel* c, float x) {
  const int drives = shf_is(d, LE_IFX_SHF_DRIVE_ON);
  if (drives) x *= d->drive;
  float y[2] = {shf_branch_run(&c->half[0].a, kShfA, 0, x),
                shf_branch_run(&c->half[0].b, kShfB, 0, x)};
  for (int o = 0; o < 2; ++o) {
    shf_turn(&c->osc[o]);
    if (drives) y[o] = shf_saturate(y[o]);
    y[o] *= c->osc[o].c;
    if (drives) y[o] = shf_saturate(y[o]);
  }
  const float late = c->half[1].late;
  c->half[1].late = y[1];
  return 0.5f * (shf_branch_run(&c->half[1].a, kShfA, 0, y[0]) +
                 shf_branch_run(&c->half[1].b, kShfB, 0, late));
}

/* ---- the effect ---- */

/* What the delay plays, held under full scale. */
static void shf_delay_read(shifter* d, float s[2]) {
  for (int k = 0; k < 2; ++k) {
    shf_channel* c = &d->ch[k];
    const float r = shf_read(&c->delay, d->delay);
    s[k] = r - shf_low(d->rumble_k, &c->rumble, r);
  }
  const float a = fmaxf(fabsf(s[0]), fabsf(s[1]));
  d->peak = a >= d->peak ? a : (1.0f - d->peak_k) * d->peak + d->peak_k * a;
  const float by = 1.0f / fmaxf(d->peak, 1.0f);
  s[0] *= by;
  s[1] *= by;
}

static void shf_frame(shifter* d, float gain[2], float* left, float* right, int32_t i) {
  float* io[2] = {left, right};
  const float in[2] = {*left, *right};
  if (d->count == 0) {
    shf_control(d, i);
    if (d->mode == SHF_FREQUENCY) {
      /* a decibel down for each kilohertz up */
      for (int k = 0; k < 2; ++k) gain[k] = 2.0f * le_exp10f(-d->ch[k].control / 20000.0f);
    }
  }
  d->count = d->count + 1 < SHF_EVERY ? d->count + 1 : 0;
  const float a = fabsf(in[0] + in[1]);
  const float ease = a > d->envelope ? d->attack : d->release;
  d->envelope = (1.0f - ease) * d->envelope + ease * a;
  const float to = (1.0f - d->delay_k) * d->delay + d->delay_k * d->delay_goal;
  d->delay = to == d->delay ? d->delay_goal : to;
  const int delays = shf_is(d, LE_IFX_SHF_DELAY_ON);
  float s[2] = {in[0], in[1]};
  if (delays) shf_delay_read(d, s);
  if (d->linked && d->mode == SHF_PITCH) shf_link(d);
  for (int k = 0; k < 2; ++k) {
    shf_channel* c = &d->ch[k];
    float w = d->mode == SHF_PITCH       ? shf_pitch_run(d, c, s[k])
              : d->mode == SHF_FREQUENCY ? gain[k] * shf_frequency_run(c, s[k])
                                         : shf_ring_run(d, c, s[k]);
    if (d->tone_k > 0.0f) w = shf_low(d->tone_k, &c->tone, w);
    shf_write(&c->delay, delays ? w * d->v.now[LE_IFX_SHF_FEEDBACK] + in[k] : in[k]);
    *io[k] = d->dry * in[k] + d->wet * w;
  }
}

static void shf_process(void* p, float* left, float* right, int32_t frames) {
  shifter* d = (shifter*)p;
  float gain[2];
  for (int k = 0; k < 2; ++k) gain[k] = 2.0f * le_exp10f(-d->ch[k].control / 20000.0f);
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) shf_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) shf_frame(d, gain, &left[i], &right[i], i);
    at += n;
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_shifter = {
    .id = LE_INST_FX_SHIFTER,
    .params = LE_IFX_SHF_PARAMS,
    .size = shf_size,
    .def = shf_default,
    .clamp = shf_clamp,
    .init = shf_init,
    .set_values = shf_set_values,
    .set_tempo = shf_set_tempo,
    .set_beat = shf_set_beat,
    .reset = shf_reset,
    .process = shf_process,
};
