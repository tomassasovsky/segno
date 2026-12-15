/* The Looper X Guitar Rack's Whammy (SEG-132): a pitch shifter that
 * matches the Looper X sample for sample. Each side runs its own octave
 * voice (engine_fx_lx_octave.h), 100 % wet.
 *
 * The pedal sets the ratio: below 0.2 nothing moves, from there to 1 the
 * shift rises to the range (+12 or -12 semitones) in semitones. */
#ifndef ENGINE_FX_LX_WHAMMY_H
#define ENGINE_FX_LX_WHAMMY_H

#include "engine_fx_lx_octave.h"

typedef struct le_lx_whammy {
  le_lx_octave v[2];
  float semitones; /* the range: +12 or -12 */
  float pedal;
} le_lx_whammy;

/* The ratio for [pedal] 0..1 over [semitones] (the range). */
float le_lx_whammy_ratio(float semitones, float pedal);

void le_lx_whammy_prepare(le_lx_whammy* w, float fs, float semitones,
                          float pedal);
void le_lx_whammy_set(le_lx_whammy* w, float semitones, float pedal);
/* [n] frames of [l] and [r] in place. */
void le_lx_whammy_process(le_lx_whammy* w, float* l, float* r, int n);

#endif
