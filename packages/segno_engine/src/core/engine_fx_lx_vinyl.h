/* The Looper X's vinyl, as its Lo-Fi rack builds it (SEG-130). It
 * matches the Looper X: against the rig's captures, -121 to -138 dB with
 * the noise off and -129 to -139 dB sample by sample with it on, once the
 * generator is at the capture's place in its sequence. It runs in float32,
 * every operation in a fixed order.
 *
 * The signal path: x + 1e-8 feeds a state-variable filter (f = 2 pi Freq /
 * fs, damping 1 - 0.7 Reso); its high-pass h drives a full-wave rectifier
 * and a square law added to the dry, x + g (|h| + (4 h^2 - |h|) (1 -
 * Sat^2)) with g = 16 Drive^2 (1 - 0.3 Reso), the right side's copy times
 * -1 when Wide is on. Then a noise bed, a peak limiter and 0.5 out:
 * - a gate opens the bed's level when |L + R| passes 0.003, holds it for
 *   Hold after the input goes quiet, then lets it fall at Release;
 * - rumble: white noise plus the pops, through a 2-pole low-pass at
 *   500 / fs; crackles: impulses at random spacings (Density), each
 *   through a resonant filter whose frequency is drawn per crackle (Tone);
 *   pops: random events a second or so apart;
 * - the limiter's envelope takes max(|L| + 0.01, |R|) at once and falls
 *   back toward 0.99; above 1 it divides the output by it.
 * The bed draws from the C library's rand(), the additive feedback
 * generator of degree 31 (glibc's TYPE_3). Each instance has its own,
 * seeded at prepare: with 1, as the Looper X seeds it at power-up, a fresh
 * instance plays what a freshly started Looper X plays.
 *
 * It runs a block at a time: `begin` is a block's start, where the crackle
 * countdown and the rumble's level are checked, and `tick` one frame. The
 * Looper X's blocks are 64 frames (LE_LX_VINYL_BLOCK).
 *
 * Params, each 0..1, by index (`set`): 0 Drive, 1 Freq (50 x 100^v Hz),
 * 2 Reso, 3 Saturation, 4 Wide, 5 Noise, 6 Density, 7 Tone (3.5 x 4^v kHz),
 * 8 Pops, 9 Hold (0.01 x 1000^v s), 10 Release. */
#ifndef ENGINE_FX_LX_VINYL_H
#define ENGINE_FX_LX_VINYL_H

#include <stdint.h>

#include "engine_fx_lx_rand.h"

#define LE_LX_VINYL_PARAMS 11
#define LE_LX_VINYL_BLOCK 64

typedef struct le_lx_vinyl {
  float p[LE_LX_VINYL_PARAMS];
  float fs, inv_fs;
  int32_t crk_reset; /* Noise or Tone moved: restart the crackle countdown */
  float drive;       /* 16 Drive^2 (1 - 0.3 Reso) */
  float f;           /* the filter's coefficient, min(1, 2 pi Freq / fs) */
  float q;           /* its damping, 1 - 0.7 Reso */
  float sat;         /* 1 - Saturation^2: the square law's share */
  float wide;        /* the right side's copy: +1, or -1 with Wide on */
  float bp[2], lp[2]; /* the filter's states */
  float lvl_t;       /* the bed's level: v^2, or 0.25 + 10 (v - 0.5)^2 */
  float lvl;         /* the gated level */
  float dens_t;      /* the crackles' spacing, s: expf(1.69 - 4.69 Density) */
  float tone;        /* the crackle filters' coefficient */
  float dens_g;      /* 40 */
  float dens_p;      /* 0.01 + 0.07 Density */
  int32_t crk_cnt;   /* samples to the next crackle */
  float ck[2][2];    /* the crackle filters' states */
  float ck_f;        /* their coefficient, drawn per crackle */
  float ck_q;        /* their damping, 0.35 + 0.35 Tone */
  float ck_spread;   /* 0.16 + 0.5 Tone */
  float rb_bp, rb_lp; /* the rumble's filter */
  float rb_f;        /* 500 / fs */
  float rb_lvl;      /* the rumble's level */
  int32_t pop_cnt;   /* samples to the next pop */
  int32_t pop_at;    /* a second pop inside the countdown, or -1 */
  float pop;
  float pop_k;       /* 32 / fs */
  float pop_gate;    /* 1: the pop goes to the rumble; 0: to the crackles */
  int32_t hold;      /* Hold, samples */
  int32_t hold_cnt;
  float rel;         /* Release, per sample */
  float lim;         /* the limiter's envelope */
  float lim_k;       /* 1 - expf(-10 / fs) */
  le_lx_rand rng;
} le_lx_vinyl;

/* Prepares the vinyl at [fs] with params [p] and the generator seeded
 * with [seed] (le_lx_srand). */
void le_lx_vinyl_prepare(le_lx_vinyl* v, float fs, const float* p,
                         uint32_t seed);
void le_lx_vinyl_set(le_lx_vinyl* v, int param, float x);
/* A block's start. */
void le_lx_vinyl_begin(le_lx_vinyl* v);
/* One frame. */
void le_lx_vinyl_tick(le_lx_vinyl* v, float* l, float* r);

#endif
