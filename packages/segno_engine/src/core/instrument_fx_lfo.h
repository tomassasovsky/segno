/*
 * instrument_fx_lfo.h — the slow wave of Live's older effects (SEG-109), as
 * Auto Pan and the older Auto Filter, Flanger and Phaser after an instrument
 * share it: its shapes and its times at the tempo. The older Flanger and
 * Phaser share all of it, a step every 16 frames, with the follower that
 * moves them by the level.
 */
#ifndef SEGNO_INSTRUMENT_FX_LFO_H
#define SEGNO_INSTRUMENT_FX_LFO_H

#include "instrument_fx_dsp.h"

enum { FX_LFO_WAVE_POINTS = 512, FX_LFO_EVERY = 16 };

/* Beats a cycle. */
static const float kFxLfoBeats[22] = {
    1.0f / 16.0f, 1.0f / 12.0f, 1.0f / 8.0f, 1.0f / 6.0f, 0.25f, 1.0f / 3.0f, 0.5f, 2.0f / 3.0f,
    0.75f,        1.0f,         1.25f,       4.0f / 3.0f, 1.5f,  2.0f,        3.0f, 4.0f,
    6.0f,         8.0f,         12.0f,       16.0f,       24.0f, 32.0f};

/* Point `i` of a cycle: a sine, a square, a triangle, a saw up or down. */
static inline float fx_lfo_point(int kind, int32_t i) {
  const float x = (float)i;
  switch (kind) {
    case 0:
      return le_sinf(0.012271847f * x);
    case 1:
      return i < 256 || i == FX_LFO_WAVE_POINTS ? 1.0f : -1.0f;
    case 2:
      return i < 256 ? -1.0f + x / 128.0f : 1.0f - (x - 256.0f) / 128.0f;
    case 3:
      return i >= FX_LFO_WAVE_POINTS - 1 ? -1.0f : -1.0f + 0.0039138943f * x;
    default:
      return i >= FX_LFO_WAVE_POINTS - 1 ? 1.0f : 1.0f - 0.0039138943f * x;
  }
}

/* ---- the older Flanger's and Phaser's ---- */

/* Its settings, in the order both list them. */
enum {
  FX_LFO_SHAPE = 0, /* the five above, 5 random, 6 a sine too */
  FX_LFO_RATE,
  FX_LFO_SYNC,
  FX_LFO_BEATS,
  FX_LFO_SPIN_ON,
  FX_LFO_SPIN,
  FX_LFO_PHASE,
  FX_LFO_OFFSET,
  FX_LFO_ON,
  FX_LFO_WIDTH,
  FX_LFO_SETTINGS
};

enum { FX_LFO_RANDOM = 5 };

typedef struct fx_lfo {
  float ticks; /* a second */
  float beats; /* a second */
  float b, a;  /* the smoothing's */
  float by[2]; /* points a tick */
  float phase[2], in[2], out[2];
  float clock, drawn[2]; /* the random one's */
  uint32_t seed;
  fx_song song;
  double cycle; /* of the song's, as fx_song_starts counts them */
} fx_lfo;

static inline float fx_lfo_default(int32_t s) {
  switch (s) {
    case FX_LFO_ON:
    case FX_LFO_RATE:
      return 1.0f;
    case FX_LFO_BEATS:
      return 4.0f;
    case FX_LFO_PHASE:
      return 180.0f;
    case FX_LFO_WIDTH:
      return 0.5f;
    default:
      return 0.0f;
  }
}

static inline float fx_lfo_clamp(int32_t s, float v) {
  switch (s) {
    case FX_LFO_SHAPE:
      return fx_choice(v, 6.0f);
    case FX_LFO_RATE:
      return fx_clamp(v, 0.01f, 90.0f);
    case FX_LFO_BEATS:
      return fx_choice(v, 21.0f);
    case FX_LFO_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case FX_LFO_PHASE:
    case FX_LFO_OFFSET:
      return fx_clamp(v, 0.0f, 360.0f);
    case FX_LFO_WIDTH:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static inline float fx_lfo_wrap(float p) {
  const int32_t i = (int32_t)p;
  return p - (float)i + (float)(i & (FX_LFO_WAVE_POINTS - 1));
}

/* How far a random wave, which draws four times a cycle, is to its next. */
static inline float fx_lfo_drawn(double turn) { return (float)(4.0 * turn - floor(4.0 * turn)); }

/* `v`: its settings. */
static inline void fx_lfo_rates(fx_lfo* l, const float* v) {
  const int sync = v[FX_LFO_SYNC] >= 0.5f;
  const float hz = sync ? l->beats / kFxLfoBeats[(int)v[FX_LFO_BEATS]] : v[FX_LFO_RATE];
  const float spin = !sync && v[FX_LFO_SPIN_ON] >= 0.5f ? v[FX_LFO_SPIN] : 0.0f;
  const float points = (float)FX_LFO_WAVE_POINTS / l->ticks;
  l->by[0] = hz * points;
  l->by[1] = (hz + hz * spin) * points;
}

/* The right side as far ahead of the left as its phase says. */
static inline void fx_lfo_place(fx_lfo* l, const float* v) {
  const int spins = v[FX_LFO_SYNC] < 0.5f && v[FX_LFO_SPIN_ON] >= 0.5f;
  const float ahead = spins ? 0.0f : v[FX_LFO_PHASE] * 1.4222223f;
  l->phase[1] = fx_lfo_wrap(l->phase[0] + ahead);
}

/* A cycle at the tempo starts at its offset; `turn` into it. */
static inline void fx_lfo_start(fx_lfo* l, const float* v, double turn) {
  const float from = v[FX_LFO_SYNC] >= 0.5f ? v[FX_LFO_OFFSET] : 0.0f;
  l->phase[0] = fx_lfo_wrap(from * 1.4222223f + (float)(turn * (double)FX_LFO_WAVE_POINTS));
  l->clock = from / 360.0f + fx_lfo_drawn(turn);
  fx_lfo_place(l, v);
}

static inline void fx_lfo_reset(fx_lfo* l, const float* v) {
  for (int k = 0; k < 2; ++k) l->in[k] = l->out[k] = l->drawn[k] = 0.0f;
  l->cycle = NAN;
  fx_lfo_start(l, v, 0.0);
}

static inline void fx_lfo_init(fx_lfo* l, int32_t sample_rate, const float* v) {
  l->ticks = (float)sample_rate / (float)FX_LFO_EVERY;
  l->beats = 2.0f;
  l->seed = 12345u;
  fx_song_init(&l->song, sample_rate);
  /* jumps are rounded by a low-pass at 150 Hz */
  const float k = 1.0f / le_tanf(fminf(150.0f / l->ticks, 0.5f) * 3.1415927f);
  l->b = 1.0f / (k + 1.0f);
  l->a = (1.0f - k) / (k + 1.0f);
  fx_lfo_rates(l, v);
  fx_lfo_reset(l, v);
}

/* From the settings `was` to `v`: a wave at the tempo goes where the song has
 * it by them, a free one goes on. */
static inline void fx_lfo_set(fx_lfo* l, const float* was, const float* v) {
  const int starts = was[FX_LFO_SYNC] != v[FX_LFO_SYNC] || was[FX_LFO_BEATS] != v[FX_LFO_BEATS] ||
                     was[FX_LFO_OFFSET] != v[FX_LFO_OFFSET];
  const int moves =
      was[FX_LFO_PHASE] != v[FX_LFO_PHASE] || was[FX_LFO_SPIN_ON] != v[FX_LFO_SPIN_ON];
  if (starts && v[FX_LFO_SYNC] >= 0.5f) {
    l->cycle = NAN;
  } else if (starts || moves) {
    fx_lfo_place(l, v);
  }
}

static inline void fx_lfo_tempo(fx_lfo* l, float bpm, const float* v) {
  l->beats = (bpm > 0.0f ? bpm : 120.0f) / 60.0f;
  fx_lfo_rates(l, v);
}

static inline void fx_lfo_beat(fx_lfo* l, const le_inst_beat* beat) {
  fx_song_set(&l->song, beat);
  if (beat->jumped) l->cycle = NAN;
}

/* The random one draws four times a cycle, the sides as unlike as its width. */
static inline void fx_lfo_draw(fx_lfo* l, float width) {
  l->clock += l->by[0] * 4.0f / (float)FX_LFO_WAVE_POINTS;
  if (l->clock <= 1.0f) return;
  l->clock -= (float)(int32_t)l->clock;
  const float shared = fx_white(&l->seed), own = fx_white(&l->seed), w = width * width;
  l->drawn[0] = fmaf(shared, 1.0f - w, w * own);
  l->drawn[1] = fmaf(shared, 1.0f - w, -w * own);
}

/* A step of both sides, each from -1 to 1 in `out`, at frame `i` of the
 * block. A wave at the tempo starts over with each of its cycles in the
 * song. */
static inline void fx_lfo_tick(fx_lfo* l, const float* v, int32_t i) {
  const int kind = (int)v[FX_LFO_SHAPE], random = kind == FX_LFO_RANDOM;
  const double beats = (double)kFxLfoBeats[(int)v[FX_LFO_BEATS]];
  double turn;
  if (v[FX_LFO_SYNC] >= 0.5f && fx_song_starts(&l->song, i, beats, &l->cycle, &turn)) {
    fx_lfo_start(l, v, turn);
  }
  if (random) fx_lfo_draw(l, v[FX_LFO_WIDTH]);
  for (int k = 0; k < 2; ++k) {
    l->phase[k] = fx_lfo_wrap(l->by[k] + l->phase[k]);
    const int32_t at = (int32_t)l->phase[k];
    float x = l->drawn[k];
    if (!random) {
      const int table = kind < FX_LFO_RANDOM ? kind : 0;
      const float a = fx_lfo_point(table, at);
      x = fmaf(l->phase[k] - (float)at, fx_lfo_point(table, at + 1) - a, a);
    }
    if (v[FX_LFO_ON] < 0.5f) x = 0.0f;
    l->out[k] = fmaf(-l->a, l->out[k], fmaf(l->b, x, l->b * l->in[k]));
    l->in[k] = x;
  }
}

/* What a frame keeps of a level that rises, and of one that falls. */
typedef struct fx_follower {
  double attack, release;
} fx_follower;

static inline fx_follower fx_follower_at(float attack_ms, float release_ms, float per_ms) {
  return (fx_follower){le_exp(-1.0 / ((double)attack_ms * (double)per_ms)),
                       le_exp(-1.0 / ((double)release_ms * (double)per_ms))};
}

static inline double fx_follow(const fx_follower* f, double level, float x) {
  const double a = (double)fabsf(x);
  return a + (level <= a ? f->attack : f->release) * (level - a);
}

/* `v` as a parameter that runs from 0 to `top` along powers of `base` keeps
 * it: in its last bits, which a feedback makes heard. */
static inline float fx_bent_param(float v, float base, float top) {
  const double whole = le_pow((double)base, (double)top);
  const float n = (float)((le_pow((double)base, (double)v) - 1.0) / (whole - 1.0));
  return le_logf(fmaf(n, (float)whole - 1.0f, 1.0f)) * (1.0f / le_logf(base));
}

#endif /* SEGNO_INSTRUMENT_FX_LFO_H */
