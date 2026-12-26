/*
 * instrument_fx_phaser.c — LE_INST_FX_PHASER (SEG-109): Phaser, a chain of
 * all-pass filters whose feedback is solved within the frame; Flanger, a
 * short delay; and Doubler, a longer one. Two oscillators and an envelope
 * follower move them. The lows below Safe Bass go round the effect, and
 * Warmth mixes in a filtered, clipped copy.
 *
 * It sleeps once it has been silent for the length of its line, the free
 * oscillators waiting and the synced ones running on.
 */
#include "instrument_fx_dsp.h"

#define PHA_SECONDS 0.3f
#define PHA_STAGES 42
/* The warm copy's clipper is off centre: what it gives for silence. */
#define PHA_WARM_REST (0.25f * 0.15643427f)

enum { PHA_PHASER = 0, PHA_FLANGER, PHA_DOUBLER };
enum {
  PHA_SINE = 0,
  PHA_TRIANGLE,
  PHA_TRIANGLE_ANALOG,
  PHA_TRIANGLE_8,
  PHA_TRIANGLE_16,
  PHA_SAW_UP,
  PHA_SAW_DOWN,
  PHA_RECTANGLE,
  PHA_RANDOM,
  PHA_RANDOM_HOLD
};

/* One side of the sound. */
typedef struct pha_side {
  float env;
  float bass;                                       /* the low split */
  float z1[PHA_STAGES], z2[PHA_STAGES];             /* the all-passes */
  float slow;                                       /* Doubler's modulation */
  float w_band, w_low, w_in, w_out;                 /* the warm copy */
  float analog;                                     /* the rounded triangle */
  float* line;
} pha_side;

typedef struct phaser {
  fx_glide v;
  float fs, bpm;
  int32_t size, head; /* of the lines; the newest frame */
  /* the choices */
  int32_t mode, wave, stages, spin, env_on;
  /* the oscillators: [0] left, [1] right */
  double phase1[2], inc1[2];
  float phase2[2], inc2;
  double lean1; /* added to each step of those at the tempo, to stay with the song */
  float lean2;
  float turn; /* the right side's offset, in turns */
  float duty, blend;
  float analog_a;
  /* the random waves */
  uint32_t seed[2];
  float drawn[2], drawn_step[2], last;
  int32_t ramp, ramp_frames, fresh;
  /* the depth and the delay, gliding frame by frame */
  float amount, amount_goal, amount_step;
  float time, time_goal, time_step;
  int32_t glide_left;
  float env_amount, attack, release;
  float bass_g;
  float centre, to_freq, to_q, q;
  float feedback, sign, warmth, dry, wet, output;
  float slow_a;
  float w_g, w_h, w_gk, w_b, w_r;
  int32_t awake, quiet;
  fx_song song;
  pha_side side[2];
} phaser;

static int32_t pha_line(int32_t rate) { return (int32_t)((float)rate * PHA_SECONDS) + 3; }

static size_t pha_size(int32_t rate) {
  return sizeof(phaser) + 2 * (size_t)pha_line(rate) * sizeof(float);
}

static float pha_default(int32_t p) {
  switch (p) {
    case LE_IFX_PHA_ON:
    case LE_IFX_PHA_AMOUNT:
    case LE_IFX_PHA_WAVE:
    case LE_IFX_PHA_SYNC:
    case LE_IFX_PHA_SYNC_2:
    case LE_IFX_PHA_ENV_ON:
    case LE_IFX_PHA_OUTPUT:
    case LE_IFX_PHA_DRY_WET:
      return 1.0f;
    case LE_IFX_PHA_RATE:
    case LE_IFX_PHA_RATE_2:
    case LE_IFX_PHA_ENV_RELEASE:
      return 0.2f;
    case LE_IFX_PHA_SYNCED:
    case LE_IFX_PHA_SYNCED_2:
    case LE_IFX_PHA_STAGES:
      return 4.0f;
    case LE_IFX_PHA_PHASE:
      return 180.0f;
    case LE_IFX_PHA_ENV_ATTACK:
      return 0.006f;
    case LE_IFX_PHA_FLANGER_TIME:
      return 0.0025f;
    case LE_IFX_PHA_DOUBLER_TIME:
      return 0.08f;
    case LE_IFX_PHA_FREQ:
      return 1000.0f;
    case LE_IFX_PHA_SPREAD:
      return 0.5f;
    case LE_IFX_PHA_SAFE_BASS:
      return 100.0f;
    default:
      return 0.0f;
  }
}

static float pha_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_PHA_WAVE:
      return fx_choice(v, 9.0f);
    case LE_IFX_PHA_RATE:
    case LE_IFX_PHA_RATE_2:
      return fx_clamp(v, 0.01f, 40.0f);
    case LE_IFX_PHA_SYNCED:
    case LE_IFX_PHA_SYNCED_2:
      return fx_choice(v, 21.0f);
    case LE_IFX_PHA_PHASE:
      return fx_clamp(v, 0.0f, 360.0f);
    case LE_IFX_PHA_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case LE_IFX_PHA_DUTY:
    case LE_IFX_PHA_ENV_AMOUNT:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_PHA_ENV_ATTACK:
      return fx_clamp(v, 0.0001f, 0.03f);
    case LE_IFX_PHA_ENV_RELEASE:
      return fx_clamp(v, 0.0001f, 0.4f);
    case LE_IFX_PHA_MODE:
      return fx_choice(v, 2.0f);
    case LE_IFX_PHA_STAGES:
      return v < 1.0f ? 1.0f : fx_choice(v, (float)PHA_STAGES);
    case LE_IFX_PHA_FLANGER_TIME:
      return fx_clamp(v, 0.0001f, 0.02f);
    case LE_IFX_PHA_DOUBLER_TIME:
      return fx_clamp(v, 0.02f, 0.15f);
    case LE_IFX_PHA_FREQ:
      return fx_clamp(v, 70.0f, 18500.0f);
    case LE_IFX_PHA_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.99f);
    case LE_IFX_PHA_SAFE_BASS:
      return fx_clamp(v, 5.0f, 3000.0f);
    case LE_IFX_PHA_OUTPUT:
      return fx_clamp(v, 0.0f, 2.0f);
    case LE_IFX_PHA_AMOUNT:
    case LE_IFX_PHA_LFO_BLEND:
    case LE_IFX_PHA_MOD_BLEND:
    case LE_IFX_PHA_SPREAD:
    case LE_IFX_PHA_WARMTH:
    case LE_IFX_PHA_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static int pha_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_PHA_ON:
    case LE_IFX_PHA_WAVE:
    case LE_IFX_PHA_SYNC:
    case LE_IFX_PHA_SYNC_2:
    case LE_IFX_PHA_SYNCED:
    case LE_IFX_PHA_SYNCED_2:
    case LE_IFX_PHA_SPIN_ON:
    case LE_IFX_PHA_ENV_ON:
    case LE_IFX_PHA_MODE:
    case LE_IFX_PHA_STAGES:
    case LE_IFX_PHA_INVERT:
      return 1;
    default:
      return 0;
  }
}

/* How far a one-pole of `t` frames goes in one: 1 - e^(-1/t). */
static float pha_pole(float t) {
  const float x = fx_clamp(-1.442695f / (t < 1.0e-6f ? 1.0e-6f : t), -127.0f, 128.0f);
  const float n = floorf(x + 0.5f);
  const float f = x - n;
  const float p = fx_exp2(n);
  return -(p * f * (0.6931186f + f * (0.24024054f + f * (0.055952948f + f * 0.009600587f))) +
           (p - 1.0f));
}

/* Whole notes a cycle. */
static const float kPhaNotes[22] = {8.0f,         6.0f,         4.0f,         3.0f,
                                    2.0f,         1.5f,         1.0f,         0.75f,
                                    0.5f,         0.375f,       0.33333334f,  0.3125f,
                                    0.25f,        0.1875f,      0.16666667f,  0.125f,
                                    0.083333336f, 0.0625f,      0.041666668f, 0.03125f,
                                    0.020833334f, 0.015625f};

static float pha_rate(const phaser* h, int32_t sync, int32_t synced, int32_t rate) {
  const float* v = h->v.now;
  if (v[sync] != 0.0f) return h->bpm / (kPhaNotes[(int32_t)v[synced]] * 240.0f);
  return fx_log_param(v[rate], 0.01f, 40.0f);
}

static void pha_rates(phaser* h) {
  const float* v = h->v.now;
  const float rate = pha_rate(h, LE_IFX_PHA_SYNC, LE_IFX_PHA_SYNCED, LE_IFX_PHA_RATE);
  const float spin = h->spin ? v[LE_IFX_PHA_SPIN] : 0.0f;
  h->inc1[0] = (double)rate / (double)h->fs;
  h->inc1[1] = (double)((1.0f + spin) * rate) / (double)h->fs;
  h->inc2 = pha_rate(h, LE_IFX_PHA_SYNC_2, LE_IFX_PHA_SYNCED_2, LE_IFX_PHA_RATE_2) / h->fs;
  h->ramp_frames = (int32_t)(h->fs / rate);
  /* the right side from the left, unless it spins away */
  const float turn = h->spin ? 0.0f : h->turn;
  if (spin == 0.0f) {
    h->phase1[1] = h->phase1[0] + (double)turn;
    if (h->phase1[1] >= 1.0) h->phase1[1] -= 1.0;
  }
  h->phase2[1] = h->phase2[0] + turn;
  if (h->phase2[1] >= 1.0f) h->phase2[1] -= 1.0f;
}

/* The oscillators at the tempo go where the song is, `i` frames on. */
static void pha_to_song(phaser* h, int32_t i) {
  const float* v = h->v.now;
  const float turn = h->spin ? 0.0f : h->turn;
  if (v[LE_IFX_PHA_SYNC] != 0.0f) {
    const double beats = 4.0 * (double)kPhaNotes[(int32_t)v[LE_IFX_PHA_SYNCED]];
    h->phase1[0] = (double)(float)fx_song_turn(&h->song, i, beats);
    h->phase1[1] = h->phase1[0] + (double)turn;
    if (h->phase1[1] >= 1.0) h->phase1[1] -= 1.0;
  }
  if (v[LE_IFX_PHA_SYNC_2] != 0.0f) {
    const double beats = 4.0 * (double)kPhaNotes[(int32_t)v[LE_IFX_PHA_SYNCED_2]];
    h->phase2[0] = (float)fx_song_turn(&h->song, i, beats);
    h->phase2[1] = h->phase2[0] + turn;
    if (h->phase2[1] >= 1.0f) h->phase2[1] -= 1.0f;
  }
}

/* For the next `frames`; one that spins goes by itself. */
static void pha_lean(phaser* h, int32_t frames) {
  const float* v = h->v.now;
  const double beats = 4.0 * (double)kPhaNotes[(int32_t)v[LE_IFX_PHA_SYNCED]];
  const double beats_2 = 4.0 * (double)kPhaNotes[(int32_t)v[LE_IFX_PHA_SYNCED_2]];
  h->lean1 = h->lean2 = 0.0f;
  if (h->spin || !h->awake) return;
  if (v[LE_IFX_PHA_SYNC] != 0.0f) {
    h->lean1 = fx_song_lean(&h->song, 0, beats, h->phase1[0], frames);
  }
  if (v[LE_IFX_PHA_SYNC_2] != 0.0f) {
    h->lean2 = (float)fx_song_lean(&h->song, 0, beats_2, (double)h->phase2[0], frames);
  }
}

/* What a mode change and a wake forget. */
static void pha_clear(phaser* h) {
  for (int s = 0; s < 2; ++s) {
    pha_side* c = &h->side[s];
    memset(c->z1, 0, sizeof(c->z1));
    memset(c->z2, 0, sizeof(c->z2));
    memset(c->line, 0, (size_t)h->size * sizeof(float));
    c->slow = c->w_band = c->w_low = c->w_out = 0.0f;
    c->w_in = PHA_WARM_REST;
  }
}

static void pha_coefficients(phaser* h) {
  const float* v = h->v.now;
  const int32_t mode = (int32_t)v[LE_IFX_PHA_MODE];
  if (mode != h->mode) {
    pha_clear(h);
    h->time = 0.0f; /* the new mode's at once */
  }
  h->mode = mode;
  h->wave = (int32_t)v[LE_IFX_PHA_WAVE];
  h->stages = (int32_t)v[LE_IFX_PHA_STAGES];
  h->spin = v[LE_IFX_PHA_SPIN_ON] != 0.0f;
  h->env_on = v[LE_IFX_PHA_ENV_ON] != 0.0f;
  h->turn = v[LE_IFX_PHA_PHASE] / 360.0f;
  h->duty = v[LE_IFX_PHA_DUTY];
  h->blend = v[LE_IFX_PHA_LFO_BLEND];
  pha_rates(h);
  h->amount_goal = v[LE_IFX_PHA_AMOUNT];
  h->time_goal = mode == PHA_DOUBLER ? fx_log_param(v[LE_IFX_PHA_DOUBLER_TIME], 0.02f, 0.15f)
                                     : fx_log_param(v[LE_IFX_PHA_FLANGER_TIME], 0.0001f, 0.02f);
  h->time_goal *= h->fs;
  if (h->time == 0.0f) h->time = h->time_goal;
  h->env_amount = h->env_on ? 4.0f * v[LE_IFX_PHA_ENV_AMOUNT] : 0.0f;
  h->attack = pha_pole(v[LE_IFX_PHA_ENV_ATTACK] * h->fs);
  h->release = pha_pole(v[LE_IFX_PHA_ENV_RELEASE] * h->fs);
  const float bass =
      fx_tan_half(6.2831855f * fx_log_param(v[LE_IFX_PHA_SAFE_BASS], 5.0f, 3000.0f) / h->fs);
  h->bass_g = bass / (1.0f + bass);
  h->centre = fx_log_param(v[LE_IFX_PHA_FREQ], 70.0f, 18500.0f);
  h->to_q = 4.0f * v[LE_IFX_PHA_MOD_BLEND];
  h->to_freq = 4.0f * (1.0f - v[LE_IFX_PHA_MOD_BLEND]);
  const float spread = 2.0f * v[LE_IFX_PHA_SPREAD];
  h->q = spread < 1.0f ? 2.0f * (1.0f - spread) + 0.5f * spread
                       : 0.5f * (2.0f - spread) + 0.1f * (spread - 1.0f);
  h->feedback = v[LE_IFX_PHA_FEEDBACK];
  h->sign = v[LE_IFX_PHA_INVERT] != 0.0f ? -1.0f : 1.0f;
  h->warmth = v[LE_IFX_PHA_WARMTH];
  h->dry = 1.0f - v[LE_IFX_PHA_DRY_WET];
  h->wet = v[LE_IFX_PHA_DRY_WET] * v[LE_IFX_PHA_OUTPUT];
}

static int pha_reset(void* d) {
  phaser* h = (phaser*)d;
  pha_clear(h);
  for (int s = 0; s < 2; ++s) {
    h->side[s].env = 0.0f;
    h->side[s].bass = 0.0f;
  }
  h->awake = 0;
  return 1;
}

static void pha_init(void* d, int32_t sample_rate, const float* v) {
  phaser* h = (phaser*)d;
  h->fs = (float)sample_rate;
  h->bpm = 120.0f;
  h->size = pha_line(sample_rate);
  h->side[0].line = (float*)(h + 1);
  h->side[1].line = h->side[0].line + h->size;
  h->seed[0] = 123456789u;
  h->seed[1] = 362436069u;
  h->fresh = 1;
  h->analog_a = pha_pole(1.5915494f * h->fs);
  h->slow_a = pha_pole(0.005305165f * h->fs);
  const float g = fx_tan_half(42455.484f / h->fs);
  h->w_g = g;
  h->w_gk = g + 1.4142135f;
  h->w_h = g / (1.0f + g * h->w_gk);
  const float dc = 2.0f * fx_tan_half(31.415928f / h->fs);
  h->w_b = 2.0f / (2.0f + dc);
  h->w_r = (dc - 2.0f) / (dc + 2.0f);
  fx_song_init(&h->song, sample_rate);
  fx_glide_init(&h->v, sample_rate, v, LE_IFX_PHA_PARAMS);
  pha_coefficients(h);
  h->amount = h->amount_goal;
  pha_reset(h);
}

static void pha_set_values(void* d, const float* v) {
  phaser* h = (phaser*)d;
  static const int32_t times[4] = {LE_IFX_PHA_SYNC, LE_IFX_PHA_SYNCED, LE_IFX_PHA_SYNC_2,
                                   LE_IFX_PHA_SYNCED_2};
  for (int i = 0; i < 4; ++i) h->song.moved |= h->v.now[times[i]] != v[times[i]];
  fx_glide_to(&h->v, v, pha_jumps);
  pha_coefficients(h);
}

static void pha_set_tempo(void* d, float bpm) {
  phaser* h = (phaser*)d;
  const float now = bpm > 0.0f ? bpm : 120.0f;
  if (now == h->bpm) return;
  h->bpm = now;
  pha_rates(h);
}

static void pha_set_beat(void* d, const le_inst_beat* beat) {
  fx_song_set(&((phaser*)d)->song, beat);
}

/* ---- the oscillators ---- */

static inline float pha_tri(float p) { return 1.0f - fabsf(2.0f - fabsf(4.0f * p - 3.0f)); }

static inline float pha_eighth(float x) {
  const float x2 = x * x;
  const float x4 = x2 * x2;
  return x4 * x4;
}

/* The next random value, -1..1. */
static inline float pha_draw(phaser* h) {
  const uint32_t t = h->seed[0] ^ (h->seed[0] << 11);
  h->seed[0] = h->seed[1];
  h->seed[1] = h->seed[1] ^ (h->seed[1] >> 19) ^ t ^ (t >> 8);
  return (float)(int32_t)h->seed[1] * 4.656613e-10f;
}

/* The random waves draw a pair of values each turn: Random goes there in a
 * line, Random S&H at once. */
static void pha_run_random(phaser* h) {
  const float now = (float)h->phase1[0];
  if (h->fresh || now < h->last) {
    if (h->fresh) h->drawn[0] = h->drawn[1] = pha_draw(h);
    h->fresh = 0;
    const int32_t steps = h->ramp_frames > 2 ? h->ramp_frames - 1 : 1;
    for (int k = 0; k < 2; ++k) {
      const float to = pha_draw(h);
      if (h->wave == PHA_RANDOM_HOLD) h->drawn[k] = to;
      h->drawn_step[k] = (to - h->drawn[k]) / (float)steps;
    }
    h->ramp = steps;
  } else if (h->ramp > 0) {
    --h->ramp;
    for (int k = 0; k < 2; ++k) h->drawn[k] += h->drawn_step[k];
  }
  h->last = now;
}

static inline float pha_wave(phaser* h, int s) {
  if (h->wave >= PHA_RANDOM) {
    if (s == 0) return h->drawn[0];
    return h->drawn[0] * pha_tri(h->turn + 0.25f - floorf(h->turn + 0.25f)) +
           h->drawn[1] * pha_tri(h->turn - floorf(h->turn));
  }
  float p = (float)h->phase1[s];
  p -= floorf(p);
  if (h->duty > 0.0f) {
    p = 0.999f * (h->duty * (1.0f - pha_eighth(p - 1.0f)) + p * (1.0f - h->duty));
  } else if (h->duty < 0.0f) {
    p = -h->duty * pha_eighth(p) + p * (1.0f + h->duty);
  }
  switch (h->wave) {
    case PHA_SINE:
      return fx_sin(pha_tri(p) * 1.5707964f);
    case PHA_TRIANGLE_ANALOG: {
      pha_side* c = &h->side[s];
      c->analog = (p < 0.5f ? h->analog_a : -h->analog_a) + (1.0f - h->analog_a) * c->analog;
      return c->analog;
    }
    case PHA_TRIANGLE_8:
      return pha_tri(0.999f * floorf(8.0f * p + 0.5f) * 0.125f);
    case PHA_TRIANGLE_16:
      return pha_tri(0.999f * floorf(16.0f * p + 0.5f) * 0.0625f);
    case PHA_SAW_UP:
      return p < 0.5f ? 2.0f * p : 2.0f * p - 2.0f;
    case PHA_SAW_DOWN:
      return p < 0.5f ? -2.0f * p : 2.0f - 2.0f * p;
    case PHA_RECTANGLE:
      return p < 0.5f ? 1.0f : -1.0f;
    default:
      return pha_tri(p);
  }
}

static inline void pha_turn_1(phaser* h) {
  for (int s = 0; s < 2; ++s) {
    h->phase1[s] += h->inc1[s] + h->lean1;
    if (h->phase1[s] >= 1.0) h->phase1[s] -= 1.0;
  }
}

static inline void pha_turn_2(phaser* h) {
  for (int s = 0; s < 2; ++s) {
    h->phase2[s] += h->inc2 + h->lean2;
    if (h->phase2[s] >= 1.0f) h->phase2[s] -= 1.0f;
  }
}

/* ---- the sound ---- */

/* The all-passes: what comes out of the last one is known, but for the part
 * that goes round, before any of them runs. */
static float pha_all_passes(const phaser* h, pha_side* c, float x, float m) {
  const float g = fx_tan_half(6.2831855f * h->centre * fx_exp2(h->to_freq * m) / h->fs);
  float q = h->q * fx_exp2(h->to_q * m);
  if (q < 0.01f) q = 0.01f;
  const float k = 1.0f / q;
  const float r = k + g;
  const float d = g / (g * r + 1.0f);
  const float a = 2.0f * k * d;
  const float b1 = 2.0f * k * (r * d - 1.0f);
  float held = 0.0f, through = 1.0f;
  if (h->feedback > 0.0f) {
    for (int32_t i = h->stages - 1; i >= 0; --i) {
      held += through * (b1 * c->z1[i] + a * c->z2[i]);
      through *= 1.0f - a;
    }
  }
  const float sb = h->sign * h->feedback;
  const float in = (x + sb * held) / (1.0f - sb * through);
  float y = in;
  for (int32_t i = 0; i < h->stages; ++i) {
    const float v = y - c->z2[i];
    const float p1 = d * (v - r * c->z1[i]);
    const float p2 = d * (c->z1[i] + g * v);
    y -= 2.0f * k * (c->z1[i] + p1);
    c->z1[i] += 2.0f * p1;
    c->z2[i] += 2.0f * p2;
  }
  return in + h->sign * y;
}

/* The line, read `x` frames behind its newest, between frames by a cubic. */
static float pha_read(const phaser* h, const float* line, float x) {
  const int32_t i = (int32_t)x;
  const float f = x - (float)i;
  float y[4];
  int32_t at = h->head - i + 1;
  if (at < 0) at += h->size;
  if (at >= h->size) at -= h->size;
  for (int k = 0; k < 4; ++k) {
    y[k] = line[at];
    at = at == 0 ? h->size - 1 : at - 1;
  }
  const float c1 = 0.5f * (y[2] - y[0]);
  const float c3 = 0.5f * (y[3] - y[0]) + 1.5f * (y[1] - y[2]);
  const float c2 = c1 + (y[0] - y[1]) - c3;
  return y[1] + f * (c1 + f * (c2 + f * c3));
}

/* `next`: where the line's coming frame goes. */
static float pha_delay(const phaser* h, pha_side* c, float x, float m, int32_t next) {
  float frames;
  if (h->mode == PHA_FLANGER) {
    frames = h->time * fx_exp2(-3.0f * m);
  } else {
    c->slow = h->slow_a * m + (1.0f - h->slow_a) * c->slow;
    frames = h->time * fx_exp2(0.5f * c->slow);
  }
  const float late =
      h->sign * pha_read(h, c->line, fx_clamp(frames, 1.0f, PHA_SECONDS * h->fs));
  const float in = x + h->feedback * late;
  c->line[next] = in;
  return in + late;
}

static inline float pha_warm(const phaser* h, pha_side* c, float x) {
  const float e = x - c->w_low;
  const float band = h->w_h * (e - h->w_gk * c->w_band);
  const float low = h->w_h * (c->w_band + h->w_g * e);
  const float filtered = c->w_low + low;
  c->w_band += 2.0f * band;
  c->w_low += 2.0f * low;
  const float in = 0.25f * fx_sin(1.5707964f * fx_clamp(4.0f * filtered + 0.1f, -1.0f, 1.0f));
  const float out = h->w_b * (in - c->w_in) - h->w_r * c->w_out;
  c->w_in = in;
  c->w_out = out;
  return x * (1.0f - h->warmth) + out * h->warmth;
}

/* A frame, in place; returns the louder side of the wet sound. */
static float pha_frame(phaser* h, float* left, float* right) {
  float* const io[2] = {left, right};
  float peak = 0.0f;
  if (h->wave >= PHA_RANDOM) pha_run_random(h);
  const int32_t next = h->head + 1 == h->size ? 0 : h->head + 1;
  for (int s = 0; s < 2; ++s) {
    pha_side* c = &h->side[s];
    const float x = *io[s];
    const float level = fabsf(x);
    const float a = level > c->env ? h->attack : h->release;
    c->env = a * level + (1.0f - a) * c->env;
    const float lfo =
        pha_wave(h, s) * (1.0f - h->blend) + pha_tri(h->phase2[s]) * h->blend;
    const float m =
        h->amount * (lfo + (h->mode == PHA_FLANGER ? 1.0f : 0.0f)) + h->env_amount * c->env;
    const float v = (x - c->bass) * h->bass_g;
    const float low = c->bass + v;
    c->bass = low + v;
    const float high = x - low;
    const float y =
        h->mode == PHA_PHASER ? pha_all_passes(h, c, high, m) : pha_delay(h, c, high, m, next);
    const float wet = low + pha_warm(h, c, 0.5f * y);
    if (fabsf(wet) > peak) peak = fabsf(wet);
    *io[s] = x * h->dry + h->wet * wet;
  }
  h->head = next;
  pha_turn_1(h);
  pha_turn_2(h);
  return peak;
}

static void pha_process(void* d, float* left, float* right, int32_t frames) {
  phaser* h = (phaser*)d;
  const int32_t rest = (int32_t)(PHA_SECONDS * h->fs);
  if (h->awake && h->song.moved) pha_to_song(h, 0);
  h->song.moved = 0; /* asleep, it goes there as it wakes */
  pha_lean(h, frames);
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&h->v, frames - at, &moved);
    if (moved) {
      pha_coefficients(h);
      h->amount_step = (h->amount_goal - h->amount) / (float)FX_GLIDE_FRAMES;
      h->time_step = (h->time_goal - h->time) / (float)FX_GLIDE_FRAMES;
      h->glide_left = FX_GLIDE_FRAMES;
    }
    for (int32_t i = at; i < at + n; ++i) {
      if (h->glide_left > 0) {
        --h->glide_left;
        h->amount = h->glide_left == 0 ? h->amount_goal : h->amount + h->amount_step;
        h->time = h->glide_left == 0 ? h->time_goal : h->time + h->time_step;
      }
      const int still = left[i] == 0.0f && right[i] == 0.0f;
      if (!h->awake) {
        if (still) continue;
        pha_clear(h);
        pha_to_song(h, i);
        h->awake = 1;
        h->quiet = 0;
      }
      const float peak = pha_frame(h, &left[i], &right[i]);
      h->quiet = still && peak <= 1.0e-6f ? h->quiet + 1 : 0;
      if (h->quiet >= rest) h->awake = 0;
    }
    at += n;
  }
  fx_song_pass(&h->song, frames);
}

const le_inst_fx le_ifx_phaser = {
    .id = LE_INST_FX_PHASER,
    .params = LE_IFX_PHA_PARAMS,
    .size = pha_size,
    .def = pha_default,
    .clamp = pha_clamp,
    .init = pha_init,
    .set_values = pha_set_values,
    .set_tempo = pha_set_tempo,
    .set_beat = pha_set_beat,
    .reset = pha_reset,
    .process = pha_process,
};
