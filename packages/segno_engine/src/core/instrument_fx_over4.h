/*
 * instrument_fx_over4.h — a shaper's way up to four times the rate and back
 * (SEG-109), as Overdrive and Dynamic Tube after an instrument share it: at
 * each of the four steps two all-pass branches, of two sections each, which
 * add up to a half-band low-pass.
 */
#ifndef SEGNO_INSTRUMENT_FX_OVER4_H
#define SEGNO_INSTRUMENT_FX_OVER4_H

#include "instrument_fx_dsp.h"

/* The two sections of the branch that plays the even frames, and of the odd
 * one's. */
typedef struct fx_over4_design {
  float even[2], odd[2];
} fx_over4_design;

typedef struct fx_over4_branch {
  float in[2], out[2];
} fx_over4_branch;

typedef struct fx_over4 {
  fx_over4_branch up[2], up4[2], down4[2], down[2];
  float late4, late2; /* odd frames waiting for the next pair */
} fx_over4;

/* At rest with `in` going in and `shaped` coming back. */
static inline void fx_over4_rest(fx_over4* o, float in, float shaped) {
  for (int b = 0; b < 2; ++b) {
    for (int s = 0; s < 2; ++s) {
      o->up[b].in[s] = o->up[b].out[s] = o->up4[b].in[s] = o->up4[b].out[s] = in;
      o->down4[b].in[s] = o->down4[b].out[s] = shaped;
      o->down[b].in[s] = o->down[b].out[s] = shaped;
    }
  }
  o->late4 = o->late2 = shaped;
}

static inline float fx_over4_pass(fx_over4_branch* s, const float* c, float x) {
  for (int k = 0; k < 2; ++k) {
    const float y = s->in[k] + (x - s->out[k]) * c[k];
    s->in[k] = x;
    s->out[k] = y;
    x = y;
  }
  return x;
}

/* One frame as four. */
static inline void fx_over4_up(fx_over4* o, const fx_over4_design* c, float x, float* four) {
  const float half[2] = {fx_over4_pass(&o->up[0], c->even, x), fx_over4_pass(&o->up[1], c->odd, x)};
  for (int k = 0; k < 2; ++k) {
    four[2 * k] = fx_over4_pass(&o->up4[0], c->even, half[k]);
    four[2 * k + 1] = fx_over4_pass(&o->up4[1], c->odd, half[k]);
  }
}

/* And four as one. */
static inline float fx_over4_down(fx_over4* o, const fx_over4_design* c, const float* four) {
  float half[2];
  for (int k = 0; k < 2; ++k) {
    half[k] = 0.5f * (fx_over4_pass(&o->down4[0], c->even, four[2 * k]) +
                      fx_over4_pass(&o->down4[1], c->odd, o->late4));
    o->late4 = four[2 * k + 1];
  }
  const float y = 0.5f * (fx_over4_pass(&o->down[0], c->even, half[0]) +
                          fx_over4_pass(&o->down[1], c->odd, o->late2));
  o->late2 = half[1];
  return y;
}

#endif /* SEGNO_INSTRUMENT_FX_OVER4_H */
