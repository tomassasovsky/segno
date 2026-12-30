/*
 * ableton_filters.h — the analog filter circuits (OSR, MS2, SMP, PRD) that
 * Operator's and Wavetable's filters share (SEG-109). See ableton_filters.c.
 */
#ifndef SEGNO_ABLETON_FILTERS_H
#define SEGNO_ABLETON_FILTERS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The circuits: Clean is each device's own state-variable filter. */
enum { LE_CIRC_CLEAN = 0, LE_CIRC_OSR, LE_CIRC_MS2, LE_CIRC_SMP, LE_CIRC_PRD };

/* The filter's analog circuits (ableton_filters.c):
 * each section's components, the per-sample coefficients and the states. */
typedef struct {
  /* components */
  double gi, inject_c, inject_1, inject_2, fb_scale, pi, vs;
  /* derived */
  double g_cin, g_c1, g_c2, g_cout, a_in, b_in, a_out, b_out, kappa, g_ota, inv_gi, inv_fs;
  double buf_lo, buf_hi;
  /* per-sample coefficients */
  double kg, g, kfb;
  /* states: capacitor histories, last solution */
  double s_in, s_1, s_2, s_out;
  double vin, b1, nb1, b2, nb2, wo, xd, v1;
} le_circ_ms2;

typedef struct {
  double gi, fb_scale, pi, vs;
  double g_c1, g_c2, g_cout, a_out, b_out, kappa, g_ota, inv_gi, inv_fs, buf_lo, buf_hi;
  double kg, g, kfb;
  double s_1, s_2, s_out;
  double b1, nb1, b2, nb2, wo, xd;
} le_circ_ms2hp;

typedef struct {
  double gi, damp, peak_scale, pi, vs;
  double g_cin, g_c1, g_c2, ig_c1, ig_c2, a_in, b_in, kappa, g_ota, inv_gi, inv_fs, buf_lo, buf_hi;
  double dc_g, dc_g2, dc_a, dc_b;     /* the output coupling's trapezoid */
  double w_bp, w_hp, w_lp;            /* output mix */
  double kg, g, k;
  double s_in, s_1, s_2, s_dc;
  double v, b1, nb1, b2;
} le_circ_osr;

typedef struct {
  double gi, fb_scale, pi, vs, peak_scale;
  double g_cin, g_c1, g_c2, a_in, b_in, kappa, g_ota, inv_gi, inv_fs, buf_lo, buf_hi;
  double dc_g, dc_g2, dc_a, dc_b;
  double w_bp, w_hp, w_lp;
  double kg, g, kfb;
  double s_in, s_1, s_2, s_dc;
  double n0, b1, n1, b2, n2, xd;
} le_circ_smp;

typedef struct {
  double gi, fb_scale, pi, vs;
  double g_cin, g_c1, g_c2, ig_c1, a_in, b_in, kappa, g_ota, inv_gi, inv_fs, buf_lo, buf_hi;
  double dc_g, dc_g2, dc_a, dc_b;
  double kg, g, kfb;
  double s_in, s_1, s_2, s_dc;
  double n0, b1, n1, b2, n2, xd;
} le_circ_smphp;

typedef struct {
  double in_scale, vbias, vt_k, kappa, kappa_o, gm_o, sat, out_scale, g_ota, pi, inv_fs;
  double g_cin, g_cfb, g_c[4];
  double in_a, in_b, in_c, in_d, in_e, in_f;       /* the input coupling network */
  double fb_a, fb_b, fb_c, fb_d, fb_e, fb_f;       /* the feedback coupling network */
  double fb_scale, fb_bias, sat_lo, sat_hi, out_k, out_gain;
  double dc_g, dc_g2, dc_a, dc_b;
  double w[5];
  double kg, g, k4, kk, den, gnorm;
  double s_in, s_fb, s[4], s_dc;
  double ein, efb, n[4];
} le_circ_prd;

typedef struct {
  double in_k, pre, kk_scale, in_bias, vs, pi, inv_fs;
  double g_cin, g_c[4], g_cout, a_in, b_in, a_out, b_out, kappa, g_ota, gd_k, gd_k2, out_k, b_lo, b_hi, g_lim;
  double dc_g, dc_g2, dc_a, dc_b;
  double w[2];
  double g, k4, kk, cur_k, cur_g;
  double s_in, s[4], s_out, s_dc;
  double b[4], vd;
} le_circ_prdhp;

typedef struct le_circuit {
  int32_t type, circuit, slope, rest;
  double inv_fs, qa, qb, qc, rmax;
  float level; /* the input level the drive scales; the output undoes it */
  double fc, dfc, r, dr, gin, dgin, gout;
  double wm[3], dwm[3];
  double at_fc, at_r; /* what `u`'s coefficients stand for; at_fc < 0: nothing yet */
  union {
    le_circ_ms2 ms2[2];
    le_circ_ms2hp ms2hp[2];
    le_circ_osr osr[2];
    le_circ_smp smp[2];
    le_circ_smphp smphp[2];
    le_circ_prd prd;
    le_circ_prdhp prdhp;
  } u;
} le_circuit;

/* Builds the circuits' curve tables: once, before the first init. */
void le_circuit_tables(void);
/* A circuit of `type` (0 lowpass, 1 highpass, 2 bandpass, 3 notch, 4 morph)
 * and `slope` (0: 12 dB, 1: 24 dB) at rate `fs`. `level` is the gain into
 * the circuit at 0 dB drive (Operator's 0.5, the sample player's 1); the
 * output divides it back out, so it moves only where the circuit saturates. */
void le_circuit_init(le_circuit* f, double fs, int32_t type, int32_t circuit, int32_t slope,
                     float level);
/* The morph position; `ramp` > 0 moves to it by that fraction a sample. */
void le_circuit_set_morph(le_circuit* f, float morph, float ramp);
/* Cutoff (Hz), resonance and drive gain; `ramp` as for the morph. */
void le_circuit_set(le_circuit* f, float fc, float r, float drive, float ramp);
/* Starts the circuit from its rest point at the next sample. */
void le_circuit_reset(le_circuit* f);
float le_circuit_tick(le_circuit* f, float x);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ABLETON_FILTERS_H */
