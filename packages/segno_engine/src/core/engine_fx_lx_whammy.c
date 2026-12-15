/* The Looper X Whammy: see engine_fx_lx_whammy.h. Every multiply and add
 * rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_whammy.h"

#include "engine_fx_lx_math.h"

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* Below this pedal position the pitch does not move. */
#define WHAMMY_THRESHOLD 0.2f

float le_lx_whammy_ratio(float semitones, float pedal) {
  if (!(pedal > WHAMMY_THRESHOLD)) return 1.0f;
  const float s = ((pedal - WHAMMY_THRESHOLD) / (1.0f - WHAMMY_THRESHOLD)) *
                  semitones;
  return le_lx_expf(s * 0.0577623099f);
}

void le_lx_whammy_prepare(le_lx_whammy* w, float fs, float semitones,
                          float pedal) {
  w->semitones = semitones;
  w->pedal = pedal;
  const float ratio = le_lx_whammy_ratio(semitones, pedal);
  for (int c = 0; c < 2; c++) le_lx_octave_prepare(&w->v[c], fs, ratio);
}

void le_lx_whammy_set(le_lx_whammy* w, float semitones, float pedal) {
  w->semitones = semitones;
  w->pedal = pedal;
  const float ratio = le_lx_whammy_ratio(semitones, pedal);
  for (int c = 0; c < 2; c++) le_lx_octave_set_ratio(&w->v[c], ratio);
}

void le_lx_whammy_process(le_lx_whammy* w, float* l, float* r, int n) {
  for (int i = 0; i < n; i++) {
    le_lx_octave_tap_follow(&w->v[1].tap, &w->v[0].tap);
    l[i] = le_lx_octave_tick(&w->v[0], l[i]);
    r[i] = le_lx_octave_tick(&w->v[1], r[i]);
  }
}
