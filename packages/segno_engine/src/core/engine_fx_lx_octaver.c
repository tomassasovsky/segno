/* The Looper X's Dual Octaver: see engine_fx_lx_octaver.h. Every multiply
 * and add rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_octaver.h"

#include "engine_fx_lx_math.h"

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

static float ratio1(int high) { return high ? 2.0f : 0.5f; }
static float ratio2(int high) { return high ? 4.0f : 0.25f; }

static void octaver_mix(le_lx_octaver* o) {
  le_lx_sincosf(o->mix.value * 1.57079637f, &o->wet, &o->dry);
}

void le_lx_octaver_prepare(le_lx_octaver* o, float fs, int high, float level1,
                           float level2, float mix) {
  o->high = high;
  for (int c = 0; c < 2; c++) {
    le_lx_octave_prepare(&o->v[c], fs, ratio1(high));
    le_lx_octave_tap_prepare(&o->v[c], &o->two[c], ratio2(high));
  }
  le_lx_glide_prepare(&o->level1, fs, level1);
  le_lx_glide_prepare(&o->level2, fs, level2);
  le_lx_glide_prepare(&o->mix, fs, mix);
  octaver_mix(o);
}

void le_lx_octaver_set(le_lx_octaver* o, int high, float level1, float level2,
                       float mix) {
  if (high != o->high) {
    o->high = high;
    for (int c = 0; c < 2; c++) {
      le_lx_octave_set_ratio(&o->v[c], ratio1(high));
      le_lx_octave_tap_set_ratio(&o->two[c], ratio2(high));
    }
  }
  if (level1 != o->level1.target) le_lx_glide_set(&o->level1, level1);
  if (level2 != o->level2.target) le_lx_glide_set(&o->level2, level2);
  if (mix != o->mix.target) le_lx_glide_set(&o->mix, mix);
}

void le_lx_octaver_process(le_lx_octaver* o, float* l, float* r) {
  if (o->level1.moving) le_lx_glide_step(&o->level1);
  if (o->level2.moving) le_lx_glide_step(&o->level2);
  if (o->mix.moving) {
    le_lx_glide_step(&o->mix);
    octaver_mix(o);
  }
  le_lx_octave_tap_follow(&o->v[1].tap, &o->v[0].tap);
  le_lx_octave_tap_follow(&o->two[1], &o->two[0]);
  float* const side[2] = {l, r};
  for (int c = 0; c < 2; c++) {
    const float x = *side[c];
    const float one = le_lx_octave_tick(&o->v[c], x);
    const float two = le_lx_octave_tap_tick(&o->v[c], &o->two[c]);
    const float voices = two * o->level2.value + one * o->level1.value;
    *side[c] = x * o->dry + voices * o->wet;
  }
}
