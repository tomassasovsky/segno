/* The Looper X's LPF (SEG-123), matching the pedal's to the float floor.
 *
 * A four-pole ladder of bilinear one-poles run twice a frame (the second
 * pass with no input), with saturating feedback k sat(y4 - Fat x); after it
 * two filter sections a channel, a DC blocker and the drive gain. Every
 * 0.5 ms the cutoff's coefficient takes a new target, the glided knob times
 * exp(Env Depth (ln env + 9.21) + 16 Depth^2 p (1 - |p|)), p the LFO's phase
 * in [-1, 1), and ramps to it. The LFO runs on the beat: once a block its
 * phase is pulled toward the beat's. le_lx_vf_block starts a block and
 * le_lx_vf_tick runs a frame.
 *
 * What the Looper X's filter has and this one leaves at the Rhythmic
 * Rack's values: Mode LP24 (the rack never changes it; there is no mode
 * crossfade), LFO Sync on (no free-running LFO), Fat 0.5, Env Depth 0.5
 * (none), Attack 0.1, Release 0.25 and Drive 1. */
#ifndef SEGNO_ENGINE_FX_LX_VF_H
#define SEGNO_ENGINE_FX_LX_VF_H

#include <stdint.h>

/* The Looper X's controls, in its order. */
enum {
  LE_LX_VF_MODE,
  LE_LX_VF_CUTOFF,
  LE_LX_VF_RESONANCE,
  LE_LX_VF_FAT,
  LE_LX_VF_ENV_DEPTH,
  LE_LX_VF_ATTACK,
  LE_LX_VF_RELEASE,
  LE_LX_VF_LFO_DEPTH,
  LE_LX_VF_LFO_RATE,
  LE_LX_VF_LFO_SYNC,
  LE_LX_VF_DRIVE,
  LE_LX_VF_KNOBS
};

/* The LFO's rate list: 8/4, 6/4, 5/4, 4/4, 3/4, 1T, 2, 4D, 2T, 4, 8D, 4T, 8,
 * 16D, 8T, 16. */
#define LE_LX_VF_RATE_N 16

typedef struct le_lx_vf {
  float knob[LE_LX_VF_KNOBS];
  float sr, inv_sr;
  float bps;       /* beats a frame, as the LFO's rate reads it */
  float out_glide; /* the drive's share of the way a block covers a frame */
  float g_set;     /* the cutoff's coefficient for the knob */
  float g_glide;   /* glided toward it, 3 % an update */
  float res;       /* 0.05 + 0.9 Resonance */
  float fat;       /* 8 Fat^3 */
  float g_now;     /* the coefficient now */
  float g_inc;     /* its step a frame to the update's target */
  float drive_set, drive;
  float xf;        /* the mode crossfade (always 0: LP24 only) */
  float sum_lp;    /* the input's slow mean, for the envelope */
  float sum_k;
  float lad[14];   /* the ladder's states, both channels */
  float post[20];  /* the sections' and the DC blockers' */
  float dc_k;      /* the DC blocker's coefficient */
  int32_t count;   /* frames to the next update */
  int32_t n;       /* frames an update, 0.5 ms */
  float inv_n;
  float att, rel;  /* the envelope's */
  float energy, env, env_depth;
  float phase;     /* the LFO's, -1 to 1 */
  float lfo_depth; /* 16 Depth^2 */
  float lfo_inc;   /* the phase's step an update, for the rate and tempo */
  float lfo_rate2; /* twice the LFO's cycles a beat */
  /* This block's: */
  float incr, dg, dc;
} le_lx_vf;

/* A fresh filter at [sr] and [bps] beats a frame, with knob [k] at
 * [knob[k]] (the Looper X's defaults where [knob] is NULL). */
void le_lx_vf_init(le_lx_vf* q, float sr, double bps, const float* knob);

/* The Looper X's default for knob [k]. */
float le_lx_vf_default(int k);

/* Sets knob [k] to [v]. Mode and LFO Sync keep their values. */
void le_lx_vf_set(le_lx_vf* q, int k, float v);

/* The tempo moved: [bps] beats a frame. */
void le_lx_vf_tempo(le_lx_vf* q, double bps);

/* Puts the LFO's phase where the beat at [pos] has it, the point each block
 * pulls it toward. */
void le_lx_vf_lock(le_lx_vf* q, double pos);

/* Starts a block whose first frame is at beat [pos] (quarter notes). */
void le_lx_vf_block(le_lx_vf* q, double pos);

/* One frame: [*l], [*r] in, the output out. */
void le_lx_vf_tick(le_lx_vf* q, float* l, float* r);

/* Whether the filter at resonance knob [res] rings on in silence. */
int le_lx_vf_rings(float res);

#endif /* SEGNO_ENGINE_FX_LX_VF_H */
