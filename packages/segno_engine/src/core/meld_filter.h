/*
 * meld_filter.h — Meld's filters: one per engine, any of the 17 types, a
 * frequency and two macros (SEG-109).
 *
 * Every type matches Live 12.2.7's Meld, checked by nulling against Live's
 * renders. The circuit filters (Lowpass, Highpass, Bandpass) use the shaper
 * curves Live's Meld uses (meld_shapers.h).
 *
 * The engine sets the frequency and macros once per control tick and runs
 * the filter every sample. Pure and real-time safe.
 */
#ifndef SEGNO_MELD_FILTER_H
#define SEGNO_MELD_FILTER_H

#include <stdint.h>

#include "meld_osc.h" /* le_meld_svf_state */

#ifdef __cplusplus
extern "C" {
#endif

/* The filter types, in Live's order. */
enum {
  LE_MELD_FILTER_SVF12 = 0,
  LE_MELD_FILTER_SVF24,
  LE_MELD_FILTER_LOWPASS,
  LE_MELD_FILTER_HIGHPASS,
  LE_MELD_FILTER_BANDPASS,
  LE_MELD_FILTER_DFM,
  LE_MELD_FILTER_SRF,
  LE_MELD_FILTER_FILTHER,
  LE_MELD_FILTER_EQ_PEAK,
  LE_MELD_FILTER_EQ_NOTCH,
  LE_MELD_FILTER_PHASER,
  LE_MELD_FILTER_REDUX,
  LE_MELD_FILTER_VOWEL,
  LE_MELD_FILTER_COMB,
  LE_MELD_FILTER_COMB_INVERTED,
  LE_MELD_FILTER_PLATE,
  LE_MELD_FILTER_MEMBRANE,
  LE_MELD_FILTER_TYPES
};

/* The combs' delay line: rate / 20 + 4 samples (Live's), room for rates up
 * to 96 kHz */
#define LE_MELD_COMB_LEN 4804
#define LE_MELD_MODES 32

typedef struct le_meld_filter {
  int32_t type;
  float rate;
  float hz, m1, m2; /* the last values set */
  /* the coefficients the last set computed */
  float g, k1, k2, w[3], w_to[3], w_coef;
  float gin, gout, gin_to, gout_to, glide; /* drive gains and their glide */
  int32_t fresh_type; /* the type was just set: the next set runs the type change */
  union {
    struct {
      le_meld_svf_state a, b;
    } svf;
    struct {
      /* the wrapper: the setters' values, the drive gains and their glide,
       * the note start's settling still to run */
      float c, hz, r, gin, gin_to, gout, gout_to;
      int32_t settle;
      float last_hz, last_m1, last_m2;
      /* the circuit's constants at this rate (see meld_filter.c) */
      double inv_rate, lim, lim3, c_in, c1, c2, c3, k_in, g_in, k_out, g_out, kap, g_scale;
      double b_lo, b_hi;
      /* the per-sample coefficients: integrator gain, its OTA product, loop
       * gain */
      double g, gk, kfb;
      /* the circuit's state: the capacitors and the last node estimates */
      double s[4], vin, y1, b1, y2, b2, w, x;
    } ms2; /* Lowpass and Highpass */
    struct {
      float hz, r, pre;   /* the setters' values */
      int32_t dirty;      /* the coefficients wait for the next sample */
      float w_in, g1, g2, k, c1a, c3a; /* the coefficients */
      float s1, s2;
      float last_hz, last_m1, last_m2;
    } dfm;
    struct {
      float c;                    /* the gains' glide */
      float gin, gin_to, gin2, gin2_to, gout, gout_to;
      float g, k;                 /* the low-pass */
      float s[2];
      float dk, ds, dv;           /* the diode clipper: rate RC, state, voltage */
      float g_bw, bw[2];          /* the fixed low-pass */
      float b0, a1, dc_x, dc_y;   /* the DC blocker */
      float last_hz, last_m1, last_m2;
    } filther;
    struct {
      float c; /* the weights' glide */
      float g, k1, k2;
      float w[3], w_to[3];
      float s[4];
      float last_hz, last_m1, last_m2;
    } lsvf; /* SVF 12 and 24 */
    struct {
      float c; /* the trim's glide */
      float hz, g, k, w_bp, q, a, db, db_scale, trim, trim_to;
      float s[2];
      float last_hz, last_m1, last_m2;
    } peak;
    struct {
      float g_on, g_bw;      /* the integrators' on gain (2x rate), the input low-pass */
      float duty, dclk, k;   /* the setters' values */
      float bw[2], s[2], ph; /* the input low-pass, the SVF, the clock's phase */
      float up_a[4], up_b[3], dn_a[4], dn_b[3]; /* the half-band all-passes' states */
      float dn_last;
      float last_hz, last_m1, last_m2;
    } srf;
    struct {
      float c, hz, r, gin, gin_to; /* the setters' values, the drive's glide */
      int32_t settle;
      float last_hz, last_m1, last_m2;
      /* the circuit's constants at this rate (see meld_filter.c) */
      double inv_rate, lim, lim3, c_in, c1, c2, ic1, ic2, k_in, g_in, kap, g_scale;
      double b_lo, b_hi, c_out, c_out2, cg_out, g_out;
      double g, gk, k; /* the per-sample coefficients */
      /* the circuit's state: the capacitors, the output coupling, the last
       * node estimates */
      double s[3], so, vh, v1, b1, v2;
    } osr; /* Bandpass */
    /* types 9 to 16 (see meld_filter.c) */
    struct {
      float s1, s2, g, k, w_lp, w_bp, w_hp; /* the bell's SVF and tap weights */
      float glide, hz, q, cut, trim_db, trim_scale, trim, trim_to;
    } notch;
    struct {
      float glide, g, k, k_to, fb, st[12]; /* six all-pass stages' (s1, s2) */
    } phaser;
    struct {
      float off, levels, inc, ph, last, hist[5], lofi, x1, y1, b0, a1;
      int32_t w, hold;
    } redux;
    struct {
      float glide, scale, k, morph, st[10], g[5], gain1, gain[4], gain_to[4];
      int32_t dirty;
    } vowel;
    struct {
      float buf[LE_MELD_COMB_LEN];
      int32_t len, w, count, count_max;
      float c, pol, delay, delay_max, loops, decay, fb;
      float lp, lp_g, lp_a, lp_b; /* the damping filter */
    } comb;
    struct {
      float hz, prm, decay, damp;
      float freq[LE_MELD_MODES], amp[LE_MELD_MODES], s1[LE_MELD_MODES], s2[LE_MELD_MODES];
      float g[LE_MELD_MODES], gk[LE_MELD_MODES], h[LE_MELD_MODES];
      int32_t freq_dirty, coef_dirty, countdown;
    } modal;
  } s;
} le_meld_filter;

/* Builds the shared tables, once per process (pthread_once: any thread,
 * but call it from a slow path first). */
void le_meld_filter_tables(void);

void le_meld_filter_init(le_meld_filter* f, float rate);

/* Selects `type` (LE_MELD_FILTER_*), its state cleared. */
void le_meld_filter_set_type(le_meld_filter* f, int32_t type);

/* Sets the frequency (Hz, 20.0000954 to 20480.0977 as the voice's Filter
 * Freq gives it) and macros (0..1), once per control tick. */
void le_meld_filter_set(le_meld_filter* f, float hz, float m1, float m2);

/* Clears the filter's state. */
void le_meld_filter_reset(le_meld_filter* f);

/* Jumps the gains and weights that glide to their targets (a new type, a
 * note's first values). For every type it is the type's per-note reset. */
void le_meld_filter_snap(le_meld_filter* f);

/* Filters one sample. */
float le_meld_filter_tick(le_meld_filter* f, float x);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_MELD_FILTER_H */
