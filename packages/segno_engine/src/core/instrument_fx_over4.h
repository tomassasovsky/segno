/*
 * instrument_fx_over4.h — a shaper's way up to four times the rate and back
 * (SEG-109), as Overdrive and Dynamic Tube after an instrument share it: at
 * each of the four steps two all-pass branches, of two sections each, which
 * add up to a half-band low-pass. Left and right run together: the branch
 * that plays the even frames and the odd one's of the left, then of the
 * right.
 */
#ifndef SEGNO_INSTRUMENT_FX_OVER4_H
#define SEGNO_INSTRUMENT_FX_OVER4_H

#include "engine_fx_simd.h"
#include "instrument_fx_dsp.h"

/* The two sections of the four branches. */
typedef struct fx_over4_design {
  float section[2][4];
} fx_over4_design;

/* Of the even branch's two sections, and of the odd one's. */
#define FX_OVER4_DESIGN(even0, even1, odd0, odd1) \
  {{{even0, odd0, even0, odd0}, {even1, odd1, even1, odd1}}}

typedef struct fx_over4_branches {
  float in[2][4], out[2][4];
} fx_over4_branches;

typedef struct fx_over4 {
  fx_over4_branches up, up4, down4, down;
  float late4[4], late2[4]; /* odd frames waiting for the next pair */
} fx_over4;

/* At rest with `in` going in and `shaped` coming back. */
static inline void fx_over4_rest(fx_over4* o, float in, float shaped) {
  for (int s = 0; s < 2; ++s) {
    for (int b = 0; b < 4; ++b) {
      o->up.in[s][b] = o->up.out[s][b] = o->up4.in[s][b] = o->up4.out[s][b] = in;
      o->down4.in[s][b] = o->down4.out[s][b] = shaped;
      o->down.in[s][b] = o->down.out[s][b] = shaped;
    }
  }
  for (int b = 0; b < 4; ++b) o->late4[b] = o->late2[b] = shaped;
}

static inline le_f4 fx_over4_pass(fx_over4_branches* s, const fx_over4_design* c, le_f4 x) {
  for (int k = 0; k < 2; ++k) {
    const le_f4 y =
        le_f4_load(s->in[k]) + (x - le_f4_load(s->out[k])) * le_f4_load(c->section[k]);
    le_f4_store(s->in[k], x);
    le_f4_store(s->out[k], y);
    x = y;
  }
  return x;
}

/* One frame, {left, left, right, right}, as four: two of the left, then of
 * the right, in each of `four`. */
static inline void fx_over4_up(fx_over4* o, const fx_over4_design* c, le_f4 x, le_f4 four[2]) {
  const le_f4 half = fx_over4_pass(&o->up, c, x);
  four[0] = fx_over4_pass(&o->up4, c, le_f4_evens(half));
  four[1] = fx_over4_pass(&o->up4, c, le_f4_odds(half));
}

/* And four as one, the left in lane 0 and the right in lane 2. */
static inline le_f4 fx_over4_down(fx_over4* o, const fx_over4_design* c, const le_f4 four[2]) {
  le_f4 half[2];
  for (int k = 0; k < 2; ++k) {
    const le_f4 y = fx_over4_pass(&o->down4, c, le_f4_weave(four[k], le_f4_load(o->late4)));
    half[k] = 0.5f * (le_f4_evens(y) + le_f4_odds(y));
    le_f4_store(o->late4, le_f4_odds(four[k]));
  }
  const le_f4 y = fx_over4_pass(&o->down, c, le_f4_weave(half[0], le_f4_load(o->late2)));
  le_f4_store(o->late2, half[1]);
  return 0.5f * (le_f4_evens(y) + le_f4_odds(y));
}

#endif /* SEGNO_INSTRUMENT_FX_OVER4_H */
