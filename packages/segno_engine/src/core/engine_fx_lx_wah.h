/* The Looper X's wah, as its Guitar and Ed's racks build it (SEG-130).
 * It matches the Looper X: against the rig's captures, -125 to -133 dB.
 * It runs in float32, every operation in a fixed order, which is what
 * holds the match at that level.
 *
 * A state-variable filter, f = 2 pi fc / fs (not prewarped), mixes its
 * high-pass, band-pass and low-pass outputs, and a static curve shapes the
 * mix: a memoryless 2x stage sends it through the curve twice, at two
 * gains, and sums the two. The pedal sets the corner, the damping, the
 * three shares and the level through five tapers, each linear between
 * eleven points. The pedal glides: a one-pole over fs / 8 samples, then
 * it lands. Both sides run the same coefficients, each its own filter. */
#ifndef ENGINE_FX_LX_WAH_H
#define ENGINE_FX_LX_WAH_H

#include <stdint.h>

/* The curve's 1024 points and the last. */
#define LE_LX_WAH_CURVE_N 1025

typedef struct le_lx_wah {
  float fs;
  /* the pedal's glide */
  float target;
  float pedal;
  float last;     /* the target the glide is running to */
  int32_t left;   /* samples of the glide still to run */
  int32_t moving; /* a new target to take up */
  int32_t glide_n;
  float glide_a; /* the one-pole's pole */
  float glide_b; /* 1 - glide_a */
  /* the coefficients the pedal sets */
  float f;     /* 2 pi fc / fs */
  float damp;  /* 1 / Q */
  float lp;    /* the low-pass's share */
  float bp;    /* the band-pass's, 1 - lp */
  float hp;    /* the high-pass's */
  float level;
  /* each side's filter */
  float s_lp[2];
  float s_bp[2];
  /* the curve, shifted so that it passes through 0 */
  float curve[LE_LX_WAH_CURVE_N];
} le_lx_wah;

/* Prepares the wah at [fs] with the pedal [pedal] (0..1) settled. */
void le_lx_wah_prepare(le_lx_wah* w, float fs, float pedal);
/* The pedal's new target: it glides there. */
void le_lx_wah_set(le_lx_wah* w, float pedal);
/* One frame: the glide, then each side. */
void le_lx_wah_tick(le_lx_wah* w, float* l, float* r);

#endif
