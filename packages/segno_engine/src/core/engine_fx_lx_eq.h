/* The Looper X's parametric EQ (SEG-129): against the rig's captures of
 * the Drum and Vocal racks' EQs it scores -130 dB. Coefficients are
 * float32 and the filters' states double, every operation in a fixed
 * order, which is what holds the match at that level.
 *
 * Six second-order sections in series: the low cut, the low band, the
 * low-mid and high-mid bells, the high band and the high cut. The cuts are
 * 12 dB/octave; the outer bands are shelves or bells. A bell or shelf at
 * 0 dB (within 0.1 dB) and a cut switched off pass the input untouched.
 *
 * A changed band is designed at once, and the section crossfades its
 * coefficients onto the new design over about 20 ms, starting at the end of
 * the block in which the change arrived. Here `begin` is a block's start
 * and `tick` one sample.
 *
 * At a multiple of the design rate the sections run on alternate samples
 * (one state per phase), which keeps the design rate's response exactly;
 * the crossfades step once per design-rate sample. Below 48 kHz each
 * section's design is refined to follow its 48 kHz magnitude response
 * (within 0.5 dB to 16 kHz at 44.1 kHz). */
#ifndef ENGINE_FX_LX_EQ_H
#define ENGINE_FX_LX_EQ_H

#include <stdint.h>

/* The most phases a section runs on (at twice the design rate). */
#define LE_LX_EQ_PHASES 2

enum {
  LE_LX_EQ_LOW_CUT,
  LE_LX_EQ_LOW,
  LE_LX_EQ_LOW_MID,
  LE_LX_EQ_HIGH_MID,
  LE_LX_EQ_HIGH,
  LE_LX_EQ_HIGH_CUT,
  LE_LX_EQ_SECTIONS
};

/* One section: y = s1 + b0 x; s1 = a1 y + b1 x + s2; s2 = a2 y + b2 x,
 * with c = {b0, b1, b2, a1, a2}. */
typedef struct le_lx_eq_section {
  double s[LE_LX_EQ_PHASES][2][2]; /* per phase and side: s1, s2 */
  float c[5];     /* running */
  float next[5];  /* the crossfade's end */
  float diff[5];  /* its start less its end */
  float pending[5]; /* the latest design */
  uint8_t on, next_on, pending_on, fading;
  int32_t designs, faded; /* designs made, and the last one faded to */
  float g;    /* the crossfade, 1 -> 0 */
  float rate; /* its speed: 89.376 / fs */
} le_lx_eq_section;

typedef struct le_lx_eq {
  float w2; /* 2 / fs: Hz to the share of Nyquist */
  int32_t live; /* a design crossfades; before, it lands at once */
  int32_t ph, nph; /* the phase this sample runs, of nph */
  double ratio; /* below 48 kHz the rate over 48 kHz, else 0 */
  le_lx_eq_section sec[LE_LX_EQ_SECTIONS];
} le_lx_eq;

/* Every section flat at design rate [fs], run on [nph] phases (1 or 2);
 * designs made before le_lx_eq_live land at once. */
void le_lx_eq_prepare(le_lx_eq* e, float fs, int nph);
void le_lx_eq_live(le_lx_eq* e);

/* Setting [v] (0..1) as the value it applies, from [lo] to [hi] on an
 * exponential law or a linear one, in float as the Looper X maps it. */
float le_lx_eq_law(float v, float lo, float hi, int exponential);

/* Section [s] as a cut (LE_LX_EQ_LOW_CUT or LE_LX_EQ_HIGH_CUT) at [hz],
 * running or not. */
void le_lx_eq_cut(le_lx_eq* e, int s, float hz, int on);

/* Section [s] as a band (LE_LX_EQ_LOW to LE_LX_EQ_HIGH): a bell, or for
 * the outer two a shelf, at [hz], Q [q] and [db]. */
void le_lx_eq_band(le_lx_eq* e, int s, int shelf, float hz, float q,
                   float db);

void le_lx_eq_begin(le_lx_eq* e);
void le_lx_eq_tick(le_lx_eq* e, float* l, float* r);

#endif
