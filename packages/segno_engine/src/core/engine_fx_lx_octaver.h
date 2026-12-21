/* The Looper X's Dual Octaver (SEG-207), matching the Looper X sample for
 * sample: each side runs two octave voices (engine_fx_lx_octave.h), one and
 * two octaves down, or up in high mode, each at its level, mixed with the
 * dry at equal power. The right side's voices read at the left's delays.
 *
 * The levels and the mix glide to a new setting over an eighth of a second.
 * High mode changes the voices' ratios at once, where they stand. */
#ifndef ENGINE_FX_LX_OCTAVER_H
#define ENGINE_FX_LX_OCTAVER_H

#include "engine_fx_lx_octave.h"

typedef struct le_lx_octaver {
  /* Octave 1, on each side's line. */
  le_lx_octave v[2];
  /* Octave 2, reading the same line: both voices hear one input from one
   * start, so their lines and detectors would hold the same. */
  le_lx_octave_tap two[2];
  le_lx_glide level1, level2, mix;
  float wet, dry;
  int32_t high;
} le_lx_octaver;

/* Settled at [high] mode, the octaves' levels and [mix], 0 .. 1. */
void le_lx_octaver_prepare(le_lx_octaver* o, float fs, int high, float level1,
                           float level2, float mix);
void le_lx_octaver_set(le_lx_octaver* o, int high, float level1, float level2,
                       float mix);
/* One frame of [l] and [r] in place. */
void le_lx_octaver_process(le_lx_octaver* o, float* l, float* r);

#endif
