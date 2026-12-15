/* The Looper X's degrade, as its Lo-Fi rack builds it (SEG-130). It
 * matches the Looper X: against the rig's captures, -112 to -149 dB once
 * the hold's grid is at the capture's. It runs in float32, every operation
 * in a fixed order.
 *
 * A hold at a free-running fractional period: the period is
 * fs / (500 x 100^Freq) samples, 1 to fs / 440. With anti-aliasing on (the
 * rack's setting), a two-stage pre filter tracking the hold rate feeds the
 * take, which reads the filtered input at the take's fraction of a sample;
 * the take is quantised (BitDepth) and rectified (Rectify), and each new
 * level goes in as a band-limited step (LE_LX_DEGRADE_STEP, 16 taps) into a
 * 10 ms leaky integrator; a two-stage post filter at PostFilter's multiple
 * of the hold rate follows. With it off the hold is a plain
 * sample-and-hold. On both paths the wet signal loses a one-pole low-pass
 * at 100 / fs (its DC) and the mix crossfades from the dry input.
 * - Noise and Clip act on each take when either is up; the noise draws
 *   from the C library's rand() (engine_fx_lx_rand.h), each instance its
 *   own, seeded at prepare (the Looper X's starts from 1).
 * - An envelope and an LFO move the period's log every
 *   (int)(0.00073 fs) samples, by EnvDepth and LfoDepth. The LFO runs
 *   free: LfoSync is not modelled. Its random waves draw from the same
 *   generator, and the LFO draws at each cycle whatever its depth.
 *
 * It runs a block at a time: `begin` is a block's start, where Mix, Clip
 * and Rectify take a glide step for the block (32 / fs of the way a
 * sample), and `tick` one frame. Blocks are LE_LX_DEGRADE_BLOCK frames, as
 * the Looper X's Lo-Fi rack runs them.
 *
 * Params, each 0..1, by index (`set`): 0 BitDepth, 1 Clip, 2 Rectify,
 * 3 Noise, 4 SampleRate (Freq), 5 AntiAlias, 6 PreFilter, 7 PostFilter,
 * 8 LfoSync (stored, not used), 9 LfoRate, 10 LfoWave (Sine, Tri, Saw,
 * Square, Morse, S&H, Random), 11 LfoDepth, 12 EnvAttack, 13 EnvRelease,
 * 14 EnvDepth, 15 Mix, 16 DcBias. */
#ifndef ENGINE_FX_LX_DEGRADE_H
#define ENGINE_FX_LX_DEGRADE_H

#include <stdint.h>

#include "engine_fx_lx_rand.h"

#define LE_LX_DEGRADE_PARAMS 17
#define LE_LX_DEGRADE_BLOCK 64
/* The phase a prepared degrade starts from. At a period of 1, where every
 * sample is a take, the phase never moves by itself: it is the fraction of
 * a sample each take reads at, and that sets the treble (at 15 kHz by up to
 * 5 dB). The Looper X keeps the fraction its last sweep left. Here it goes
 * back to the start's, LE_LX_DEGRADE_PHASE_STEP a sample (at most 85 ms at
 * 48 kHz), so a degrade swept down and back plays what a print or a render
 * of it, which start afresh, play. The step is the pitch moved by 0.2 cents
 * for that long. One that starts at a period of 1 is there already, and one
 * that holds longer is left alone. */
#define LE_LX_DEGRADE_PHASE 0.5f
#define LE_LX_DEGRADE_PHASE_STEP (1.0f / 8192.0f)

typedef struct le_lx_degrade_lfo {
  int32_t wave;
  float inc; /* the phase's step per envelope period */
  float ph;
  float rv;  /* the latest random value */
  float rd;  /* the previous random value minus the latest */
} le_lx_degrade_lfo;

typedef struct le_lx_degrade {
  float p[LE_LX_DEGRADE_PARAMS];
  float fs, inv_fs;
  float rate;               /* a glide's share a sample: 32 / fs */
  int32_t env_cnt, env_per; /* the envelope's countdown and period */
  float att, rel;
  float env_depth;
  float peak, env;
  float lfo_depth;
  float mix_t, mix;
  float qoff;               /* the quantiser's offset: 100 + DcBias */
  float levels;             /* expf(15.942 BitDepth^2) */
  float qstep;              /* 1 / levels, 0.25 below 4 */
  float rect_t, rect;
  float drv_t, drv, drv_inv; /* Clip's drive, and 0.5 / drive */
  float noise;
  float ph;                 /* samples to the next take */
  float lper0;              /* the period's log: logf(fs / 500) - 4.6 Freq */
  float per;                /* the period, samples */
  float per_max;            /* fs / 440 */
  float iper;               /* 1 / period */
  float held[2];            /* the integrators (off: the held values) */
  float prev[2];            /* the pre filter's last output */
  float dc[2];              /* the wet path's low-pass, taken out */
  float dc_k;               /* 100 / fs */
  float qprev[2];           /* the last level taken */
  float pre_k, post_k;      /* 3.2 x 16^(v - 0.5) */
  int32_t aa;
  float pre[2][5];          /* each side: stage 1's two states, stage 2's two, stage 1's last output */
  float post[2][5];
  int32_t ri[2];            /* each step ring's read point */
  float ring[2][16];
  le_lx_degrade_lfo lfo;
  /* the block under way */
  int32_t started; /* a block has run */
  int32_t block_aa;
  int32_t gliding;
  int32_t noisy;   /* Noise or Clip act on the takes */
  float s_mix, s_drv, s_inv, s_rect;
  float g1, g2, gp, gp2; /* the pre and post filters' coefficients */
  le_lx_rand rng;
} le_lx_degrade;

/* Prepares the degrade at [fs] with params [p] and the generator seeded
 * with [seed] (le_lx_srand). */
void le_lx_degrade_prepare(le_lx_degrade* d, float fs, const float* p,
                           uint32_t seed);
void le_lx_degrade_set(le_lx_degrade* d, int param, float v);
/* A block's start (and the end of the block before it). */
void le_lx_degrade_begin(le_lx_degrade* d);
/* One frame. */
void le_lx_degrade_tick(le_lx_degrade* d, float* l, float* r);

#endif
