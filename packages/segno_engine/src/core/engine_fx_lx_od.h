/*
 * engine_fx_lx_od.h — an overdrive that matches the Looper X's (SEG-120): a
 * diode-clipper pedal model of the Tube Screamer kind.
 *
 * LE_FX_OVERDRIVE runs it as the Guitar and Ed's racks' OvDrive (level 1)
 * and as the Lo-Fi Rack's Distort (level 1.6). It runs in float32 in a fixed
 * operation order, and its output is the Looper X's to a residual of -92 to
 * -111 dB on the rig's captures:
 *
 *   an 18 Hz high-pass at the rate, then at twice the rate (the racks run
 *   it 2x oversampled): a curve, a 10 Hz high-pass, two 820 Hz sections, the
 *   clean side's curve and the drive side's curve (whose output, low-passed
 *   at the drive's corner, feeds back into its input), their sum through
 *   the tone, back to the rate, an 8 Hz high-pass and the level.
 *
 * The resampler is the Looper X's: up, each phase's taps weigh the one
 * input sample (a scaled hold); down, each phase's taps weigh its one
 * output. Each channel runs alone. No latency.
 * Audio thread, allocation-free.
 */
#ifndef ENGINE_FX_LX_OD_H
#define ENGINE_FX_LX_OD_H

#include <stdint.h>

/* A curve table and its lookup's range. */
typedef struct le_lx_od_table {
  float max, scale, off;
  float t[1025];
} le_lx_od_table;

/* A first-order section, out = b0 x + b1 x[-1] - a1 out[-1]. */
typedef struct le_lx_od_fo {
  float a1, b0, b1;
} le_lx_od_fo;

/* What both channels share: the rate's and the settings' coefficients. */
typedef struct le_lx_od_coefs {
  le_lx_od_fo in_hp;     /* 18 Hz, at the rate */
  le_lx_od_fo os_hp;     /* 10 Hz, oversampled */
  le_lx_od_fo clean;     /* the clean side's 820 Hz section */
  le_lx_od_fo drive;     /* the drive side's, its gain from the drive */
  le_lx_od_fo out_hp;    /* 8 Hz, at the rate */
  float fb_k, fb_one;    /* the drive side's feedback low-pass */
  float tone[5];         /* the tone's section: a1 a2 b0 b1 b2 */
  float level;
  int32_t phases, taps;  /* 2 and 8 or 6; 1 and 1 at 176.4 kHz and up */
  const float* up;       /* [phases][taps] */
  const float* dn;
} le_lx_od_coefs;

/* One channel's state. */
typedef struct le_lx_od_ch {
  float in_hp, os_hp, out_hp; /* the high-passes' states */
  float clean, drive;         /* the 820 Hz sections' */
  float tone1, tone2;         /* the tone section's */
  float fb;                   /* the feedback low-pass's output */
} le_lx_od_ch;

/* The rate's coefficients and the resampler at [sr]. */
void le_lx_od_rate(le_lx_od_coefs* c, int sr);

/* The settings' (each 0..1, the level a gain): the drive's sections and
 * the tone's, at the rate le_lx_od_rate set. */
void le_lx_od_settings(le_lx_od_coefs* c, int sr, float drive, float tone,
                       float level);

/* One sample of one channel. */
float le_lx_od_tick(const le_lx_od_coefs* c, le_lx_od_ch* s, float x);

#endif /* ENGINE_FX_LX_OD_H */
