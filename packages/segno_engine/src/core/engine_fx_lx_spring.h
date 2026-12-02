/* Air::WZ::SpringReverb, the Looper X firmware's spring, ported for the
 * Spring kind (LE_FX_SPRING, SEG-122). engine_fx_lx_spring.c has the chain
 * and where each piece comes from in the firmware.
 *
 * The state is sized up front; the delay lines live in the chain slot's two
 * one-second rings, which the caller passes on every sample. Nothing here
 * allocates, locks or calls into the system. */
#ifndef ENGINE_FX_LX_SPRING_H
#define ENGINE_FX_LX_SPRING_H

#include <stdint.h>

#define LX_SPRING_PARAMS 6
#define LX_SPRING_BLOCK 256 /* the firmware's processing block */
#define LX_SPRING_HISTORY 1000 /* the FIR's input history */

/* The parameters by index (descriptor table at Ghidra VA 0x2423ddc). */
enum {
  LX_SPRING_PRE_DELAY,
  LX_SPRING_TIME,
  LX_SPRING_LOW_CUT,
  LX_SPRING_DIFFUSION,
  LX_SPRING_WIDTH,
  LX_SPRING_MIX,
};

/* Two second-order all-pass sections on one input, in double (the
 * firmware's pairs at 0x1180 and 0x118). */
typedef struct lx_spring_ap {
  double x1, x2;   /* the input's last two samples */
  double b1, b2;   /* section B's outputs */
  double a1, a2;   /* section A's outputs */
  double z;        /* section A through a first-order all-pass */
  double a, b_c1, b_c2, a_c1, a_c2;
  double bias;
} lx_spring_ap;

typedef struct lx_spring {
  int32_t prepared;
  int32_t fits; /* the lines fit the rings at [cap] */
  int32_t cap;
  float p[LX_SPRING_PARAMS];
  float want[LX_SPRING_PARAMS];
  int32_t pending;
  float sr, inv_sr;
  float ramp_k;
  int32_t pos;
  uint32_t run; /* samples since prepare: a line read older is silence */

  /* Ring 0: the input line, which also holds the pre-delay taps and the
   * four diffusing all-passes. Ring 1: the tank's four lines. */
  int32_t in_len, in_w;
  int32_t tank_len, tank_w;
  int32_t pre;    /* the pre-delay in samples */
  float tank_n;   /* the tank's longest line, samples */

  float lc_z, lc_g_tgt, lc_fb_tgt, lc_g, lc_fb; /* the low cut, with feedback */
  float damp;                                   /* the tank's damping */
  float c1_tgt, c2_tgt, c1, c2;                 /* the diffusers' coefficients */
  float fb_tgt, fb;                             /* the tank's feedback */
  float tank_y[4];
  float wet_tgt, wet, dry_tgt, dry, width_tgt, width;
  lx_spring_ap ap_in, ap_out;

  /* The FIR, run every fir_period samples and held between. */
  float fir_held;
  float hist[LX_SPRING_HISTORY];
  int32_t hist_at, fir_count, fir_period, fir_taps;

  int32_t mute, mute_count; /* a Pre-Delay change mutes the wet first */

  /* The block's read positions and their ages, and its ramp steps. */
  int32_t at_pre, at_pre2, at_ap[5];
  int32_t at_t0, at_t1, at_t2, at_t3, at_e0, at_e1;
  int32_t age_pre, age_pre2, age_ap[4];
  int32_t age_t0, age_t1, age_t2, age_t3, age_e;
  float st_c1, st_c2, st_fb, st_lc_g, st_lc_fb, st_width, st_dry, st_wet;
} lx_spring;

/* The parameters' defaults (the descriptors'). */
void lx_spring_defaults(float p[LX_SPRING_PARAMS]);
/* Prepares [s] at [sr] with [p] applied at once, its lines in two rings of
 * [cap] samples (s->fits says whether they fit). The rings need no
 * clearing: a line reads silence where it has not written since. */
void lx_spring_prepare(lx_spring* s, float sr, int cap,
                       const float p[LX_SPRING_PARAMS]);
/* Asks for [p]: what changed is set at the next block. */
void lx_spring_request(lx_spring* s, const float p[LX_SPRING_PARAMS]);
/* One stereo sample in place, [r0] and [r1] the rings. */
void lx_spring_tick(lx_spring* s, float* r0, float* r1, float* l, float* r);

#endif
