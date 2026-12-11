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
 * (within 0.5 dB to 16 kHz at 44.1 kHz). The refinement runs at blocks'
 * starts, one section at a time and a bounded share of its work a block,
 * starting once that section can start a crossfade; until it is done the
 * section keeps what it runs, or, on a fresh EQ, the plain design. With
 * all six sections changed at once, the last match lands within about
 * 120 ms at 44.1 kHz / 32. */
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

/* Two doubles, one a side, for the sections' states: each lane does what
 * the scalar code does for its side, in the same order. */
typedef double le_lx_eq_d2 __attribute__((vector_size(16)));

/* One section: y = s1 + b0 x; s1 = a1 y + b1 x + s2; s2 = a2 y + b2 x,
 * with c = {b0, b1, b2, a1, a2}. */
typedef struct le_lx_eq_section {
  le_lx_eq_d2 s[LE_LX_EQ_PHASES][2]; /* per phase: s1, s2, both sides */
  double cd[5];   /* c, as the samples use it */
  float c[5];     /* running */
  float next[5];  /* the crossfade's end */
  float diff[5];  /* its start less its end */
  float pending[5]; /* the latest design */
  uint8_t on, next_on, pending_on, fading;
  /* Below 48 kHz, a design waiting for its match (le_lx_eq_begin): its
   * share of Nyquist, 1 / Q, gain and type; and the requests made */
  uint8_t fit, fit_type;
  float fit_w, fit_q, fit_gain;
  int32_t req;
  int32_t designs, faded; /* designs made, and the last one faded to */
  float g;    /* the crossfade, 1 -> 0 */
  float rate; /* its speed: 89.376 / fs */
} le_lx_eq_section;

/* The frequencies the match fits at: LE_LX_EQ_FIT_LOG log-spaced over
 * the band and LE_LX_EQ_FIT_MID around the section's centre. */
#define LE_LX_EQ_FIT_LOG 64
#define LE_LX_EQ_FIT_MID 16
#define LE_LX_EQ_FIT_N (LE_LX_EQ_FIT_LOG + LE_LX_EQ_FIT_MID)

/* The match under way below 48 kHz (engine_fx_lx_eq.c): one section's at a
 * time, run a share a block. Small enough to keep the EQ's state under the
 * size whose reset the engine spaces out (LE_FX_SPACED_CLEAR_BYTES). */
typedef struct le_lx_eq_fitter {
  int32_t stage;    /* idle, or the next thing it does */
  int32_t sec, req; /* the section, and the request it matches */
  int32_t i, n;     /* setup's next frequency, and the frequencies kept */
  int32_t at;       /* the Jacobian's next frequency */
  int32_t step;     /* the refinement steps taken */
  double x[5], cost, lambda; /* the design so far, its error, the damping */
  double h[5][5], g[5];      /* the step's normal equations */
  double ref[5], ratio, thc, loud; /* for the setup */
  double c[LE_LX_EQ_FIT_N], s[LE_LX_EQ_FIT_N]; /* cos and sin there */
  double want[LE_LX_EQ_FIT_N]; /* the 48 kHz design's dB */
  uint8_t tenth[LE_LX_EQ_FIT_N]; /* more than 40 dB under its loudest */
} le_lx_eq_fitter;

typedef struct le_lx_eq {
  float w2; /* 2 / fs: Hz to the share of Nyquist */
  int32_t live; /* a design crossfades; before, it lands at once */
  int32_t ph, nph; /* the phase this sample runs, of nph */
  double ratio; /* below 48 kHz the rate over 48 kHz, else 0 */
  le_lx_eq_section sec[LE_LX_EQ_SECTIONS];
  le_lx_eq_fitter fit;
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
/* The engine's per-sample entry (the EQ kind's kprocess), on a state that
 * starts with an le_lx_eq: the input through fx_sanitize (a non-finite
 * sample would latch into the band memory for good), then the tick.
 * Defined beside the tick so it inlines it and keeps the pair in
 * registers. */
void le_lx_eq_kprocess(void* ks, float* l, float* r);

#endif
