/*
 * engine_fx_lx_amp.h — an amp simulator that matches the Looper X's
 * (SEG-120).
 *
 * The Amp+Cab (LE_FX_AMP_CAB) runs it as the Guitar Rack's Amp and as the
 * Studio Rack's Dist. Three curves with couplings and integrators between
 * them, a bass, mid and treble stage, and a cabinet: two resonances, a mid
 * filter and two comb taps, set from twelve rows of cabinet parameters
 * (D.I. is row 0). It runs in float32 in a fixed operation order, and its
 * output is the Looper X's to a residual of -78 to -120 dB on the rig's
 * captures. Mono: both racks run the Looper X's amp in stereo with
 * Feedback 0, where the left output reads only the left side, whose input
 * is the left input twice; this is that side.
 *
 * Audio thread, allocation-free: the state is one fixed block, the comb line
 * sized for 192 kHz.
 */
#ifndef ENGINE_FX_LX_AMP_H
#define ENGINE_FX_LX_AMP_H

#include <stdint.h>

/* The amp's 24 parameters, normalized 0..1 as the Looper X's racks set
 * them. 12 to 23 are the cabinet's, which LE_LX_AMP_CAB_MODEL sets from its
 * row. */
enum {
  LE_LX_AMP_DRIVE = 0,
  LE_LX_AMP_SOFT_CLIP = 1,
  LE_LX_AMP_MID_BOOST = 2,
  LE_LX_AMP_BIAS = 3,
  LE_LX_AMP_FEEDBACK = 4,
  LE_LX_AMP_BASS = 5,
  LE_LX_AMP_MID = 6,
  LE_LX_AMP_MID_FREQ = 7,
  LE_LX_AMP_TREBLE = 8,
  LE_LX_AMP_LEVEL = 9,
  LE_LX_AMP_CAB_MODEL = 10,
  LE_LX_AMP_STEREO = 11,
  LE_LX_AMP_PARAMS = 24
};

/* The comb line's length at 192 kHz, (int)(sr * 0.01) + 1 frames, and a
 * spare. */
#define LE_LX_AMP_COMB 1924

typedef struct le_lx_amp {
  float sr, isr;    /* the rate and its inverse */
  float glide_rate; /* the block glides' share a frame: 32 / sr */
  float p[LE_LX_AMP_PARAMS];
  int32_t dirty;    /* a parameter moved: the next block glides */
  int32_t glide;    /* this block glides */
  /* Block-glided values (current, target, this block's step a frame): the
   * drive's gain into the first two curves, the mid boost into the second,
   * the third curve's gain and softness, and the output level. */
  float drive, drive_tgt, drive_step;
  float boost, boost_tgt, boost_step;
  float gain3, gain3_tgt, gain3_step;
  float soft3, soft3_tgt, soft3_step;
  float out, out_tgt, out_step;
  /* The third curve's makeup, 16 / drive^2 (1 above a drive of 4). It is
   * worked out only while a block glides, so it keeps the value it had
   * just before the glide snapped, as the Looper X's does. */
  float makeup;
  /* The bias into the first curve, glided every frame at a tenth of the
   * block rate. Float rounding stalls it short of its target, at a point
   * that depends on where it came from, as the Looper X's does. */
  float bias, bias_tgt;
  /* coefficients */
  float lp_k;     /* the curves' coupling low-pass, from the drive */
  float hp60_k;   /* the 60 Hz couplings and the integrators' leak */
  float svf_k;    /* the 5.5 kHz band before the second curve */
  uint32_t clip3; /* the third curve's hard-clip mask (none at low drive) */
  float bass_g, bass_k, mid_g, mid_k, treble_k;
  /* the cabinet: its first resonance (parameters 14 and 15) and how much
   * of its band and its high-pass the mid filter takes (16, 17), the comb
   * taps' share (20), the mid filter (21, 22), the second resonance
   * (12, 13) */
  float res1_k, res1_damp, res1_band_mix, res1_high_mix;
  float comb_mix;
  float midf_k, midf_damp;
  float res2_k, res2_damp;
  int32_t comb_last, tap1, tap2; /* the line's last index, the two taps */
  /* states */
  float int1, int2;          /* the first two curves' integrators */
  float lp1, lp2;            /* their coupling low-passes */
  float svf_a, svf_b;        /* the 5.5 kHz band */
  float hp_out;              /* the third curve's 60 Hz coupling */
  float bass_s, mid_a, mid_b, tre_a, tre_b; /* the tone */
  float res1_a, res1_b, res2_a, res2_b; /* the cabinet's resonances */
  float midf_a, midf_b, midf_in; /* its mid filter, and its last input */
  int32_t comb_w;            /* the comb line's write index */
  float comb[LE_LX_AMP_COMB];
} le_lx_amp;

/* Clears [a] and sets it up at [sr]: the parameters at the amp's defaults,
 * the bias at its power-on 0.1. Call le_lx_amp_settle after the rack's
 * mapping. */
void le_lx_amp_prepare(le_lx_amp* a, int sr);

/* Parameter [k] to [v]: its coefficients, and the next block glides. */
void le_lx_amp_set(le_lx_amp* a, int k, float v);

/* The Guitar Rack's Amp: Drive and Modern into four
 * of the amp's parameters, Bass and Treble straight, the cabinet as the
 * Cab Model (UI cabinet i at i / 11), Feedback 0, Mid Freq 50 %, stereo. */
void le_lx_amp_guitar(le_lx_amp* a, float drive, float bass, float treble,
                      float modern, float cab);

/* The Studio Rack's Dist: Dist Drive into the
 * amp's Drive and Soft Clip, Mid Boost 0, Bias 0.3, stereo; Bass, Treble and
 * the cabinet as the Guitar Rack's. */
void le_lx_amp_studio(le_lx_amp* a, float drive, float bass, float treble,
                      float cab);

/* Lands every block glide at once and works the makeup out from it (a
 * fresh instance). The bias keeps gliding per frame. */
void le_lx_amp_settle(le_lx_amp* a);

/* Runs the bias glide from where it is until float rounding stalls it, the
 * point a running amp's bias sits at: some 1e5 steps at 48 kHz, so not on
 * the audio thread. */
void le_lx_amp_stall_bias(le_lx_amp* a);

/* The start of a block: each glide's step for the block, or the glide
 * snapped once its step is under 1e-6. */
void le_lx_amp_block(le_lx_amp* a);

/* One frame: [x] is the amp's input (the left input; the chain takes it
 * twice). */
float le_lx_amp_tick(le_lx_amp* a, float x);

#endif /* ENGINE_FX_LX_AMP_H */
