/*
 * instrument_fx_side_eq.h — the filter a compressor's detector may hear
 * through (SEG-109), as Compressor, Glue Compressor and Gate after an
 * instrument share it: trapezoidal, one of six shapes.
 */
#ifndef SEGNO_INSTRUMENT_FX_SIDE_EQ_H
#define SEGNO_INSTRUMENT_FX_SIDE_EQ_H

#include "instrument_fx_dsp.h"

enum {
  FX_SIDE_LOW_SHELF = 0,
  FX_SIDE_BELL,
  FX_SIDE_HIGH_SHELF,
  FX_SIDE_LOW_PASS,
  FX_SIDE_BAND_PASS,
  FX_SIDE_HIGH_PASS
};

/* How its integrators move, and what it mixes of the input and of each. */
typedef struct fx_side_eq {
  float g, h, r;
  float in, dry, band, low;
} fx_side_eq;

typedef struct fx_side_state {
  float up, s1, s2;
} fx_side_state;

/* `v`: the shape, the frequency in Hz, the Q and the gain in dB. */
static inline fx_side_eq fx_side_eq_at(const float* v, float rate) {
  const float a = le_exp10f(v[3] * 0.025f);
  float w = 3.1415927f * v[1] / rate;
  if (w > 1.5676547f) w = 1.5676547f;
  float g = le_tanf(w);
  float r = 1.0f / v[2];
  fx_side_eq f = {.in = 1.0f};
  switch ((int)v[0]) {
    case FX_SIDE_LOW_SHELF:
      r = 1.0f / 0.98f;
      g /= sqrtf(a);
      f.in = a - 1.0f;
      f.dry = 1.0f;
      f.band = r;
      f.low = a + 1.0f;
      break;
    case FX_SIDE_BELL:
      r = 0.5f / a;
      f.in = r * (a * a - 1.0f);
      f.dry = f.band = 1.0f;
      break;
    case FX_SIDE_HIGH_SHELF:
      r = 1.0f / 0.98f;
      g *= sqrtf(a);
      f.in = a - 1.0f;
      f.dry = a * a;
      f.band = -r * a;
      f.low = -(a + 1.0f);
      break;
    case FX_SIDE_LOW_PASS:
      f.low = 1.0f;
      break;
    case FX_SIDE_BAND_PASS:
      f.band = 1.0f;
      break;
    default:
      f.dry = 1.0f;
      f.band = -r;
      f.low = -1.0f;
      break;
  }
  f.g = g;
  f.r = r;
  f.h = g / (1.0f + g * (g + r));
  return f;
}

static inline float fx_side_eq_run(const fx_side_eq* f, fx_side_state* z, float x) {
  const float u = f->in * x;
  const float e = u + z->up - 2.0f * z->s2;
  const float s1 = z->s1 - 2.0f * f->h * (f->g + f->r) * z->s1 + f->h * e;
  const float s2 = z->s2 + 2.0f * f->h * z->s1 + f->g * f->h * e;
  z->up = u;
  z->s1 = s1;
  z->s2 = s2;
  return f->dry * x + f->band * s1 + f->low * s2;
}

#endif /* SEGNO_INSTRUMENT_FX_SIDE_EQ_H */
