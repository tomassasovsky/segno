/* The Looper X Studio Rack's Pitch Shift: see engine_fx_lx_pitch.h. Every
 * multiply and add rounds on its own: fusing them into FMAs moves the output
 * off the Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_pitch.h"

#include <math.h>

#include "engine_fx_lx_math.h"

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* Where the range starts on the glide's scale: -12 semitones. */
#define PITCH_LOW 0.2f

float le_lx_pitch_target(float shift) {
  const double tenths = round((double)shift * 240.0 - 120.0);
  return (float)(0.6 + tenths / 300.0);
}

static float pitch_ratio(float p) {
  float semitones = -12.0f;
  if (p > PITCH_LOW) {
    semitones = (24.0f * (p - PITCH_LOW)) / (1.0f - PITCH_LOW);
    semitones = semitones + -12.0f;
  }
  return le_lx_expf(semitones * 0.0577623099f);
}

static void pitch_mix(le_lx_pitch* p, float mix) {
  p->mix = mix;
  le_lx_sincosf(mix * 1.57079637f, &p->wet, &p->dry);
}

void le_lx_pitch_prepare(le_lx_pitch* p, float fs, float shift, float mix) {
  le_lx_glide_prepare(&p->shift, fs, shift);
  p->ratio = pitch_ratio(shift);
  for (int c = 0; c < 2; c++) le_lx_octave_prepare(&p->v[c], fs, p->ratio);
  pitch_mix(p, mix);
}

void le_lx_pitch_set(le_lx_pitch* p, float shift, float mix) {
  if (shift != p->shift.target) le_lx_glide_set(&p->shift, shift);
  if (mix != p->mix) pitch_mix(p, mix);
}

void le_lx_pitch_process(le_lx_pitch* p, float* l, float* r) {
  if (p->shift.moving) {
    le_lx_glide_step(&p->shift);
    const float ratio = pitch_ratio(p->shift.value);
    if (ratio != p->ratio) {
      p->ratio = ratio;
      for (int c = 0; c < 2; c++) le_lx_octave_set_ratio(&p->v[c], ratio);
    }
  }
  le_lx_octave_tap_follow(&p->v[1].tap, &p->v[0].tap);
  float* const side[2] = {l, r};
  for (int c = 0; c < 2; c++) {
    const float x = *side[c];
    const float y = le_lx_octave_tick(&p->v[c], x) * p->wet;
    *side[c] = y + x * p->dry;
  }
}
