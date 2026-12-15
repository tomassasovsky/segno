/* The Looper X Studio Rack's Pitch Shift (SEG-135), matching the Looper X
 * sample for sample: each side runs its own octave voice
 * (engine_fx_lx_octave.h), mixed with the dry at equal power.
 *
 * The shift runs over -12 to +12 semitones in the 0.1 semitone steps the
 * Looper X's bar moves in, and glides to a new setting over an eighth of a
 * second. The mix lands at once. */
#ifndef ENGINE_FX_LX_PITCH_H
#define ENGINE_FX_LX_PITCH_H

#include "engine_fx_lx_octave.h"

typedef struct le_lx_pitch {
  le_lx_octave v[2];
  le_lx_glide shift; /* 0.2 .. 1 is -12 .. +12 semitones */
  float ratio;
  float mix, wet, dry;
} le_lx_pitch;

/* The glide's target for [shift], 0 .. 1 over -12 .. +12 semitones. */
float le_lx_pitch_target(float shift);
/* Settled at [shift] (a glide target) and [mix] 0 .. 1. */
void le_lx_pitch_prepare(le_lx_pitch* p, float fs, float shift, float mix);
void le_lx_pitch_set(le_lx_pitch* p, float shift, float mix);
/* One frame of [l] and [r] in place. */
void le_lx_pitch_process(le_lx_pitch* p, float* l, float* r);

#endif
