/*
 * instrument_fx_hybrid.h — the five reverbs of Hybrid Reverb
 * (instrument_fx_hybrid.c, SEG-109): Dark Hall, Quartz, Shimmer, Tides and
 * Prism, one at a time, a stereo frame in and a stereo frame out.
 */
#ifndef SEGNO_INSTRUMENT_FX_HYBRID_H
#define SEGNO_INSTRUMENT_FX_HYBRID_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>

#include "instrument_fx_dsp.h"

#define HY_ROOT2 1.4142135f

/* ---- the filters every part of it uses ---- */

/* A trapezoidal two-pole filter: its coefficients and its state. */
typedef struct hy_svf_c {
  float g, k, d;
} hy_svf_c;

typedef struct hy_svf {
  float s1, s2;
} hy_svf;

typedef struct hy_bands {
  float low, band, high;
} hy_bands;

/* `g`: fx_tan_half of the frequency, times what a shelf moves it by. */
static inline hy_svf_c hy_svf_set(float g, float k) {
  return (hy_svf_c){g, k, 1.0f / (g * (g + k) + 1.0f)};
}

static inline hy_bands hy_svf_run(const hy_svf_c* c, hy_svf* s, float x) {
  hy_bands y;
  y.band = c->d * (c->g * (x - s->s2) + s->s1);
  y.low = s->s2 + c->g * y.band;
  y.high = x - c->k * y.band - y.low;
  s->s1 = 2.0f * y.band - s->s1;
  s->s2 = 2.0f * y.low - s->s2;
  return y;
}

/* A one-pole filter's lowpass; the highpass is what is left of `x`. */
static inline float hy_pole(float c, float* s, float x) {
  const float v = c * (x - *s);
  const float low = *s + v;
  *s = low + v;
  return low;
}

static inline float hy_pole_set(float g) { return g / (g + 1.0f); }

/* The g of a filter at `hz`. */
static inline float hy_g(float hz, float rate) { return fx_tan_half(6.2831855f * hz / rate); }

/* ---- waves ---- */

/* A triangle and a sine over a phase of 0..1, from 0 and rising. */
static inline float hy_triangle(float p) {
  return 1.0f - fabsf(2.0f - fabsf(4.0f * p - 3.0f));
}

static inline float hy_sine(float p) { return fx_sin(hy_triangle(p) * 1.5707964f); }

/* An equal-power crossfade: how much of the first is left at `t`, and how
 * much there is of the second. */
static inline void hy_crossfade(float t, float* first, float* second) {
  const float e =
      fx_clamp(0.5f + 0.5f * fx_sin((2.0f * t - 1.0f) * 1.5707964f), 0.0f, 1.0f);
  *first = fx_clamp(fx_sin((1.0f - e) * 1.5707964f), 0.0f, 1.0f);
  *second = fx_clamp(fx_sin(e * 1.5707964f), 0.0f, 1.0f);
}

/* ---- a delay line ---- */

typedef struct hy_line {
  float* x;
  int32_t len;
  int32_t at; /* where the next frame goes */
} hy_line;

/* The line `delay` frames back, 1 the last one written. */
static inline float hy_tap(const hy_line* l, int32_t delay) {
  const int32_t k = l->at - delay;
  return l->x[k < 0 ? k + l->len : k];
}

/* Between `i` and i + 1 frames back, a cubic through the four around. */
static inline float hy_read(const hy_line* l, int32_t i, float f) {
  const int32_t k = l->at - i;
  float a, b, c, e;
  if (k >= 2 && k + 1 < l->len) {
    a = l->x[k + 1];
    b = l->x[k];
    c = l->x[k - 1];
    e = l->x[k - 2];
  } else {
    a = hy_tap(l, i - 1);
    b = hy_tap(l, i);
    c = hy_tap(l, i + 1);
    e = hy_tap(l, i + 2);
  }
  return b + f * 0.5f *
                 ((c - a) + f * (2.0f * a - 5.0f * b + 4.0f * c - e +
                                 f * (3.0f * (b - c) + e - a)));
}

/* A delay the line can give. */
static inline float hy_within(const hy_line* l, float d) {
  return fx_clamp(d, 1.0f, (float)(l->len - 3));
}

static inline float hy_at(const hy_line* l, float d) {
  const float t = hy_within(l, d);
  const int32_t i = (int32_t)t;
  return hy_read(l, i, t - (float)i);
}

static inline float hy_at_double(const hy_line* l, double d) {
  const double top = (double)(l->len - 3);
  const double t = d < 1.0 ? 1.0 : d > top ? top : d;
  const int32_t i = (int32_t)t;
  return hy_read(l, i, (float)(t - (double)i));
}

static inline void hy_push(hy_line* l, float v) {
  l->x[l->at] = v;
  if (++l->at == l->len) l->at = 0;
}

/* An all-pass around what `l` gives back, `r`. */
static inline float hy_allpass(hy_line* l, float a, float r, float x) {
  const float v = x - a * r;
  hy_push(l, v);
  return r + a * v;
}

/* ---- the reverbs ---- */

enum { HY_HALL, HY_QUARTZ, HY_SHIMMER, HY_TIDES, HY_PRISM, HY_TYPES };

/* A value that goes from one random target to the next in a straight line. */
typedef struct hy_ramp {
  float value, target, step;
  int32_t left;
} hy_ramp;

typedef struct hy_settings {
  int32_t type;
  int32_t frozen;
  float decay, size, damping, diffusion, modulation, shape;
  float bass_multiplier, bass_crossover;
  float shimmer, pitch;
  float tides_amount, tides_hz, tides_wave, tides_offset;
  float low_damping, distance;
  float high_multiplier, low_multiplier, crossover;
} hy_settings;

#define HY_LINES 16
#define PR_SETS 8
#define PR_TAPS 130
#define PR_BATCH 64

typedef struct hy_reverb {
  hy_settings v;
  float host_rate, rate;
  float* memory;
  int32_t floats;
  int32_t clearing; /* floats of the memory still to clear; silent until then */
  uint32_t random[4];
  int32_t ramp_frames;
  /* the reverb playing: what its settings make */
  float gain, tone_low, tone_high, damp;
  float high_gain, low_damp, low_gain;
  float length[HY_LINES];
  float allpass, input_allpass;
  hy_svf_c damp2, block2;
  float rate1, rate2;
  double dlength[4], swing[2];
  float early, direct;
  float ratio, shift;
  hy_svf_c split[7];
  /* Prism's random taps: how far back, and which way up */
  int32_t cell;
  int32_t tap[PR_SETS][2][PR_TAPS];
  float sign[PR_SETS][2][PR_TAPS];
  int32_t taps, span;
  float prism_scale, split_low, split_high;
  /* its sound */
  hy_line line[24];
  struct {
    float fb[2];
    float pole[HY_LINES], shelf[HY_LINES];
    hy_svf svf[2][35]; /* the most, Tides' */
    hy_ramp ramp[HY_LINES];
    float phase, phase2;
    float slow[4]; /* the lines' own phases: a step this small rounds, each its own way */
    double dphase, dphase2;
    /* Prism: what the far taps give the next frames, of two sets a side */
    float set_phase;
    int32_t batch_at, batch_set, batch_span;
    float batch[2][2][PR_BATCH];
  } s;
} hy_reverb;

/* How many floats of memory a reverb takes at `rate`. */
int32_t le_hy_reverb_floats(int32_t rate);

/* Off the audio thread: a zeroed reverb on `memory`, zeroed too. */
void le_hy_reverb_init(hy_reverb* r, float* memory, int32_t rate);

/* New settings, run at `rate`, at most the one of init. Another type starts
 * from silence, once le_hy_reverb_clear is through. */
void le_hy_reverb_set(hy_reverb* r, const hy_settings* v, float rate);

/* Forgets the sound; le_hy_reverb_clear does the work. */
void le_hy_reverb_forget(hy_reverb* r);

/* A bounded piece of what is left to clear: 1 when nothing is. */
int le_hy_reverb_clear(hy_reverb* r);

/* One frame, in place. */
void le_hy_reverb_tick(hy_reverb* r, float x[2]);

#endif /* SEGNO_INSTRUMENT_FX_HYBRID_H */
