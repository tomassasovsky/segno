/*
 * instrument_fx_dsp.h — what the effects after an instrument share
 * (instrument_fx.h, SEG-109): the fast approximations their sound includes,
 * and the glide a live parameter change takes. Included by each effect's own
 * file; every one compiles with -ffp-contract=off, so it rounds the same on
 * every machine.
 */
#ifndef SEGNO_INSTRUMENT_FX_DSP_H
#define SEGNO_INSTRUMENT_FX_DSP_H

#include <math.h>
#include <stdint.h>
#include <string.h>

#include "instrument_fx.h"
#include "le_math.h"

/* The effects' table entries, one per file. */
extern const le_inst_fx le_ifx_saturator;
extern const le_inst_fx le_ifx_delay;
extern const le_inst_fx le_ifx_reverb;
extern const le_inst_fx le_ifx_channel_eq;
extern const le_inst_fx le_ifx_chorus;
extern const le_inst_fx le_ifx_phaser;
extern const le_inst_fx le_ifx_limiter;
extern const le_inst_fx le_ifx_eq_eight;
extern const le_inst_fx le_ifx_utility;
extern const le_inst_fx le_ifx_compressor;
extern const le_inst_fx le_ifx_drum_buss;
extern const le_inst_fx le_ifx_echo;
extern const le_inst_fx le_ifx_redux;
extern const le_inst_fx le_ifx_glue;
extern const le_inst_fx le_ifx_eq_three;
extern const le_inst_fx le_ifx_hybrid;
extern const le_inst_fx le_ifx_overdrive;
extern const le_inst_fx le_ifx_pedal;
extern const le_inst_fx le_ifx_old_chorus;
extern const le_inst_fx le_ifx_auto_pan;
extern const le_inst_fx le_ifx_shifter;
extern const le_inst_fx le_ifx_auto_filter;
extern const le_inst_fx le_ifx_old_auto_filter;
extern const le_inst_fx le_ifx_multiband;
extern const le_inst_fx le_ifx_grain_delay;
extern const le_inst_fx le_ifx_erosion;
extern const le_inst_fx le_ifx_tube;
extern const le_inst_fx le_ifx_vinyl;
extern const le_inst_fx le_ifx_gate;
extern const le_inst_fx le_ifx_old_flanger;
extern const le_inst_fx le_ifx_old_phaser;
extern const le_inst_fx le_ifx_old_redux;
extern const le_inst_fx le_ifx_filter_delay;
extern const le_inst_fx le_ifx_roar;
extern const le_inst_fx le_ifx_spectral_time;
extern const le_inst_fx le_ifx_vocoder;
extern const le_inst_fx le_ifx_resonators;
extern const le_inst_fx le_ifx_corpus;
extern const le_inst_fx le_ifx_beat_repeat;
extern const le_inst_fx le_ifx_spectral_resonator;

/* ---- what an effect keeps of where the song is ---- */

typedef struct fx_song {
  double at, frame; /* beats, at the next frame, and of one */
  int moved;        /* a wave at the tempo is to go where the song is */
} fx_song;

/* At 120 to the minute until it is told. */
static inline void fx_song_init(fx_song* s, int32_t sample_rate) {
  *s = (fx_song){.frame = 2.0 / (double)sample_rate, .moved = 1};
}

static inline void fx_song_set(fx_song* s, const le_inst_beat* beat) {
  s->at = beat->at;
  s->frame = beat->frame;
  s->moved |= beat->jumped;
}

/* After a block. */
static inline void fx_song_pass(fx_song* s, int32_t frames) { s->at += (double)frames * s->frame; }

/* How far the song is into a cycle of `beats`, `i` frames on: 0..1. */
static inline double fx_song_turn(const fx_song* s, int32_t i, double beats) {
  const double x = (s->at + (double)i * s->frame) / beats;
  return fmax(x - floor(x + 1e-7), 0.0); /* the place is a sum: just short of a cycle is one */
}

/* What each of the next `frames` frames adds to a wave at `phase` of a cycle
 * of `beats`, whose own steps have added up to be off the song's: it goes up
 * to a tenth faster or slower until it is there. */
static inline double fx_song_lean(const fx_song* s, int32_t i, double beats, double phase,
                                  int32_t frames) {
  double off = fx_song_turn(s, i, beats) - phase;
  off -= round(off);
  if (fabs(off) <= 0.002) return 0.0;
  const double most = 0.1 * s->frame / beats;
  return fmax(-most, fmin(off / (double)frames, most));
}

/* Whether a cycle of `beats` has started since the one numbered `cycle`, NAN
 * for a wave that is to go where the song is: then the wave starts over,
 * `turn` into its cycle. */
static inline int fx_song_starts(const fx_song* s, int32_t i, double beats, double* cycle,
                                 double* turn) {
  const double now = floor((s->at + (double)i * s->frame) / beats + 1e-7);
  if (now == *cycle) return 0;
  *turn = *cycle != *cycle ? fx_song_turn(s, i, beats) : 0.0;
  *cycle = now;
  return 1;
}

static inline float fx_clamp(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }

/* `rests` of an effect that keeps nothing but what is heard ringing. */
static inline int32_t fx_rests_at_once(int32_t sample_rate, const float* v) {
  (void)sample_rate;
  (void)v;
  return 0;
}

static inline float fx_switch(float v) { return v >= 0.5f ? 1.0f : 0.0f; }

/* A choice among 0..last. */
static inline float fx_choice(float v, float last) {
  return (float)(int32_t)(fx_clamp(v, 0.0f, last) + 0.5f);
}

/* 2^x to 3.6e-6, exactly 1 at 0. */
static inline float fx_exp2(float x) {
  float y = x + 127.0f;
  y = fx_clamp(y, 0.0f, 254.0f);
  const int32_t e = (int32_t)y;
  const float f = y - (float)e;
  const union {
    uint32_t i;
    float f;
  } power = {(uint32_t)e << 23};
  return power.f *
         ((((0.013487903f * f + 0.0521745f) * f + 0.24128748f) * f + 0.6930501f) * f + 1.0f);
}

/* log2, to a few thousandths. */
static inline float fx_log2(float x) {
  union {
    float f;
    uint32_t i;
  } u = {x};
  const float e = (float)((int32_t)(u.i >> 23) - 127);
  u.i = (u.i & 0x007FFFFFu) | 0x3F800000u;
  const float t = u.f - 1.0f;
  return t * ((-0.038423624f * t + 0.3883265f) * t + 2.1196218f) / (t + 1.4695246f) + e;
}

/* Decibels to a gain. */
static inline float fx_db(float db) { return fx_exp2(db * 0.05f * 3.321928f); }

/* tan(h), for h up to just under a quarter turn. */
static inline float fx_tan(float h) {
  const float s = h * h;
  return h * (0.99999946f - 0.09652461f * s) / (1.0f + (0.009981878f * s - 0.42986727f) * s);
}

/* The g of a trapezoidal filter at `w` radians a sample. */
static inline float fx_tan_half(float w) {
  return fx_tan((w > 3.1337388f ? 3.1337388f : w) * 0.5f);
}

/* sin(v), for v within a quarter turn. */
static inline float fx_sin(float v) {
  const float s = v * v;
  return v * (((-0.00018284567f * s + 0.008304825f) * s - 0.16664949f) * s + 0.99999833f);
}

/* `v` as it is up to 0.7, then bent to end at 1 from 2 on. */
static inline float fx_soft_clip(float v) {
  float a = fabsf(v);
  if (a < 0.7079f) return v;
  if (a > 2.0f) a = 2.0f;
  const float y = (((1.5589f - 0.2274f * a) * a - 4.0289f) * a + 4.6832f) * a - 1.0843f;
  return copysignf(y, v);
}

typedef struct fx_biquad {
  float b0, b1, b2, a1, a2;
} fx_biquad;

/* A second-order low or high-pass at `hz`. */
static inline fx_biquad fx_biquad_design(float hz, float rate, int high) {
  float w = (1.0f / rate) * (hz * 6.2831855f);
  if (w > 3.1101768f) w = 3.1101768f;
  const float c = le_cosf(w), a = le_sinf(w) / 1.414f;
  const float n = 1.0f / (a + 1.0f);
  fx_biquad f = {.a1 = c * -2.0f * n, .a2 = (1.0f - a) * n};
  if (high) {
    f.b0 = f.b2 = (c + 1.0f) * 0.5f * n;
    f.b1 = n * -(c + 1.0f);
  } else {
    f.b1 = (1.0f - c) * n;
    f.b0 = f.b2 = f.b1 * 0.5f;
  }
  return f;
}

/* `z`: the last two in, then the last two out. */
static inline float fx_biquad_run(const fx_biquad* f, float* z, float x) {
  const float y = f->b0 * x + f->b1 * z[0] + f->b2 * z[1] - f->a1 * z[2] - f->a2 * z[3];
  z[1] = z[0];
  z[0] = x;
  z[3] = z[2];
  z[2] = y;
  return y;
}

/* The same, each product rounded together with the sum it joins: near the
 * bottom of the spectrum the difference is heard. */
static inline float fx_biquad_fused(const fx_biquad* f, float* z, float x) {
  float y = fmaf(f->b2, z[1], fmaf(f->b0, x, f->b1 * z[0]));
  y = fmaf(-f->a2, z[3], fmaf(-f->a1, z[2], y));
  z[1] = z[0];
  z[0] = x;
  z[3] = z[2];
  z[2] = y;
  return y;
}

/* A second-order band-pass `octaves` wide at `hz`, which it leaves as loud. */
static inline fx_biquad fx_band_design(float hz, float octaves, float rate) {
  const float w = fminf(hz * 6.2831855f * (1.0f / rate), 2.984513f);
  const float s = le_sinf(w);
  const float h = le_sinhf(octaves * 0.3465736f * w / s) * s;
  const float n = 1.0f / (h + 1.0f);
  return (fx_biquad){
      .b0 = h * n, .b2 = -(h * n), .a1 = le_cosf(w) * -2.0f * n, .a2 = (1.0f - h) * n};
}

/* A sine `p` 512ths of a turn in, on a line between them. */
static inline float fx_sine(float p) {
  const int32_t i = (int32_t)p;
  const float a = le_sinf((float)i * 0.012271847f);
  return a + (le_sinf((float)(i + 1) * 0.012271847f) - a) * (p - (float)i);
}

/* From 0 to 1; `state` starts anywhere but at 0. */
static inline float fx_random(int32_t* state) {
  *state = (int32_t)((int64_t)*state * 48271 % 2147483647);
  return (float)*state / 2147483648.0f;
}

/* From -1 to 1, by another generator. */
static inline float fx_white(uint32_t* state) {
  *state = *state * 0x19660Du + 0x3C6EF35Fu;
  return (float)(*state & 0x7FFFFFu) * 2.3841858e-7f - 1.0f;
}

/* 2^x on a line between points a 512th apart, for x from -31 to 31. */
static inline float fx_exp2_line(float x) {
  const float u = (fx_clamp(x, -31.0f, 31.0f) + 32.0f) * 512.0f;
  const int32_t i = (int32_t)u;
  const float a = le_exp2f((float)i / 512.0f - 32.0f);
  return a + (u - (float)i) * (le_exp2f((float)(i + 1) / 512.0f - 32.0f) - a);
}

/* The Bessel function a Kaiser window is made of, I0. Not on the audio thread. */
static inline double fx_bessel(double x) {
  double sum = 1.0, term = 1.0;
  for (int k = 1; k < 64 && term > 1e-17 * sum; ++k) {
    term *= (x * 0.5 / k) * (x * 0.5 / k);
    sum += term;
  }
  return sum;
}

/* `v` as a logarithmic parameter over lo..hi keeps it: through its place in
 * the range and back, a few parts per million off. */
static inline float fx_log_param(float v, float lo, float hi) {
  const float a = le_log2f(lo);
  const float range = le_log2f(hi) - a;
  return fx_exp2(a + range * ((le_log2f(v) - a) / range));
}

/* The same for one over lo..hi whose place in it is raised to `curve`. */
static inline float fx_curve_param(float v, float lo, float hi, float curve) {
  const float place = (v - lo) / (hi - lo);
  if (curve == 1.0f) return lo + (hi - lo) * place;
  return lo + (hi - lo) * le_powf(le_powf(place, 1.0f / curve), curve);
}

/* A dry/wet of 0..1 that has both at -3 dB half way. */
static inline void fx_even_mix(float mix, float* dry, float* wet) {
  const float s = fx_clamp(0.5f + 0.5f * fx_sin((2.0f * mix - 1.0f) * 1.5707964f), 0.0f, 1.0f);
  *dry = fx_clamp(fx_sin((1.0f - s) * 1.5707964f), 0.0f, 1.0f);
  *wet = fx_clamp(fx_sin(s * 1.5707964f), 0.0f, 1.0f);
}

/* Holds a sound under full scale: down within a millisecond or so, up again
 * over a quarter of a second. */
typedef struct fx_ceiling {
  float down, up;
  float db[2]; /* what each side is turned by */
} fx_ceiling;

static inline void fx_ceiling_init(fx_ceiling* c, float rate) {
  *c = (fx_ceiling){.down = -le_expm1f(-1.0f / (rate * 0.001f)),
                    .up = -le_expm1f(-1.0f / (rate * 0.25f))};
}

static inline float fx_ceiling_run(fx_ceiling* c, int side, float x) {
  const float db = 6.0206f * fx_log2(fmaxf(fabsf(x), 1.0e-6f));
  const float to = -0.999999f * fmaxf(db, 0.0f);
  c->db[side] += (to < c->db[side] ? c->down : c->up) * (to - c->db[side]);
  return x * fx_db(c->db[side]);
}

/* 0..1 out of two numbers it goes on with; `b` is where it starts, `a` all
 * ones or another start. */
static inline float fx_shifted_random(uint32_t* a, uint32_t* b) {
  const uint32_t t = *a ^ *a << 10;
  *a = *b;
  *b = t >> 13 ^ *b >> 10 ^ *b ^ t;
  return (float)(*b >> 9) * 0x1p-23f;
}

/* ---- live changes ---- */

/* How often a gliding effect works its coefficients out again. */
#define FX_GLIDE_FRAMES 16

/* A new set of parameters is reached over 8 ms, in steps of
 * FX_GLIDE_FRAMES; the switches and choices among them jump. */
typedef struct fx_glide {
  float now[LE_INST_FX_MAX_PARAMS];
  float goal[LE_INST_FX_MAX_PARAMS];
  float step[LE_INST_FX_MAX_PARAMS];
  int32_t count;
  int32_t steps; /* of a whole glide */
  int32_t left;  /* steps to go */
  int32_t tick;  /* frames into this step */
} fx_glide;

static inline void fx_glide_init(fx_glide* g, int32_t sample_rate, const float* v, int32_t count) {
  memcpy(g->now, v, sizeof(float) * (size_t)count);
  g->count = count;
  g->steps = sample_rate / (125 * FX_GLIDE_FRAMES) + 1;
  g->left = g->tick = 0;
}

/* `jumps(p)`: whether parameter p takes its value at once. */
static inline void fx_glide_to(fx_glide* g, const float* v, int (*jumps)(int32_t p)) {
  int moving = 0;
  for (int32_t p = 0; p < g->count; ++p) {
    if (jumps(p)) g->now[p] = v[p];
    g->goal[p] = v[p];
    g->step[p] = (v[p] - g->now[p]) / (float)g->steps;
    moving |= g->now[p] != v[p];
  }
  g->left = moving ? g->steps : 0;
  g->tick = 0;
}

/* How many of the next `frames` keep the coefficients as they are; `*moved`
 * when the values changed and they are to be worked out first. */
static inline int32_t fx_glide_run(fx_glide* g, int32_t frames, int* moved) {
  *moved = 0;
  if (g->left == 0) return frames;
  if (g->tick == 0) {
    --g->left;
    for (int32_t p = 0; p < g->count; ++p) {
      g->now[p] = g->left == 0 ? g->goal[p] : g->now[p] + g->step[p];
    }
    *moved = 1;
  }
  const int32_t rest = FX_GLIDE_FRAMES - g->tick;
  const int32_t n = frames < rest ? frames : rest;
  g->tick = (g->tick + n) % FX_GLIDE_FRAMES;
  return n;
}

#endif /* SEGNO_INSTRUMENT_FX_DSP_H */
