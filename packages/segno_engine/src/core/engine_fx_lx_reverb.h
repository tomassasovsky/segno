/* Air::WZ::StereoReverb, the Looper X firmware's reverb, ported for the
 * Room reverb kind (LE_FX_ROOM_VERB, SEG-122). engine_fx_lx_reverb.c has
 * the chain and where each piece comes from in the firmware.
 *
 * The state is sized up front and holds no pointers: the delay lines live
 * in the chain slot's two one-second rings, which the caller passes on
 * every sample. Nothing here allocates, locks or calls into the system. */
#ifndef ENGINE_FX_LX_REVERB_H
#define ENGINE_FX_LX_REVERB_H

#include <stdint.h>

#define LX_REV_PARAMS 18 /* the firmware's parameters, normalized 0..1 */
#define LX_REV_BLOCK 256 /* the firmware's processing block (its context's) */
#define LX_REV_TANKS 4
#define LX_REV_STAGES 6 /* series all-passes per tank */
#define LX_REV_ER_TAPS 8

/* The parameters by index (descriptor table at Ghidra VA 0x24250d0). */
enum {
  LX_REV_LOW_CUT,
  LX_REV_PRE_DELAY,
  LX_REV_ER_TAIL_MIX,
  LX_REV_ROOM_SIZE,
  LX_REV_TIME,
  LX_REV_TIME_HIGH,
  LX_REV_FREQ_HIGH,
  LX_REV_HIGH_CUT,
  LX_REV_MIX,
  LX_REV_IN_WIDTH,
  LX_REV_ER_TYPE,
  LX_REV_ER_LENGTH,
  LX_REV_DELAY,
  LX_REV_DENSITY,
  LX_REV_AMBIENCE,
  LX_REV_TIME_LOW,
  LX_REV_FREQ_LOW,
  LX_REV_OUT_WIDTH,
};

/* A delay line's place in one of the two rings: [len] samples from [at],
 * written at [w], which counts down. */
typedef struct lx_rev_line {
  uint32_t ring, at, len, w;
} lx_rev_line;

/* One side's early reflections (the firmware's ER struct at 0x108 left and
 * 0x1bc right). */
typedef struct lx_rev_er {
  int32_t pre;               /* Pre-Delay, samples */
  int32_t rev_delay;         /* Reverb Delay: the tail's further delay */
  int32_t tap[LX_REV_ER_TAPS]; /* the room's taps as designed, samples */
  float gain[LX_REV_ER_TAPS];
  int32_t designed_on;       /* the designed room is a room, not Off */
  int32_t on;                /* ... as applied */
  int32_t at[1 + LX_REV_ER_TAPS]; /* applied: the tail's read, then the taps */
  float g[LX_REV_ER_TAPS];   /* applied gains */
  float out;                 /* the taps' sum this sample */
  lx_rev_line line;
} lx_rev_er;

typedef struct lx_rev_tank {
  float coef[LX_REV_STAGES]; /* Density x 0.7 .. 0.2 */
  int32_t n[LX_REV_STAGES];  /* the all-passes' delays */
  float tap;                 /* the third all-pass's output, the tail's tap */
  float bias;                /* 1e-18 added at the input */
  lx_rev_line ap[LX_REV_STAGES];
} lx_rev_tank;

typedef struct lx_reverb {
  int32_t prepared;
  int32_t fits; /* the lines fit the rings at [cap] */
  int32_t cap;
  float p[LX_REV_PARAMS];    /* the parameters set */
  float want[LX_REV_PARAMS]; /* the ones asked for, set at the next block */
  int32_t pending;
  float sr, inv_sr;
  float ramp_k; /* a gain's per-sample share of its distance (0x84) */
  int32_t pos;  /* the sample's place in the block */
  uint32_t run; /* samples since prepare: a line read older is silence */
  int32_t running; /* prepared: a change crossfades (0x105, 0x2c9) */

  /* Input low cut (a state-variable filter) and input width. */
  float lc_tgt, lc_cur, lc_glide; /* coefficient, glided 1 % a step */
  int32_t lc_count, lc_period;    /* a step every millisecond */
  float lc_g, lc_r, lc_g3;
  float lc_z[2][4];
  float in_w[4], out_w[4];

  /* Early reflections, and their crossfade when Pre-Delay, Reverb Delay or
   * the room changes. */
  float er_sr, er_spread;
  int32_t er_type;
  lx_rev_er er[2];
  int32_t er_mode;     /* ER (1) or a plain pre-delay (0) (0x106) */
  int32_t er_mode_out; /* the mode the block's gains stage runs */
  int32_t er_fading;   /* 0xec */
  int32_t er_swap;     /* fading out to apply a change (0x107) */
  uint32_t er_req, er_done;
  float er_fade, er_fade_k, er_fade_floor;
  float er_xf, er_xf_base, er_xf_dir;
  float er_c[LX_REV_BLOCK], er_d[LX_REV_BLOCK]; /* the ER sums, held a block */

  /* The tail: four tanks in a feedback matrix, and their crossfade when Room
   * Size or Density changes. */
  float tank_sr;
  float dens_cur, dens_tgt, room_cur, room_tgt;
  float rt, rt_lo, rt_hi;
  float g_mid, g_lo, g_hi;
  float tap_g, amb_g;
  lx_rev_tank tank[LX_REV_TANKS];
  int32_t tank_fading, tank_swap;
  uint32_t tank_req, tank_done;
  float tank_fade, tank_fade_k, tank_fade_floor;
  float tank_xf, tank_xf_base, tank_xf_dir;
  float y[LX_REV_TANKS];
  float lp_a, lp_b, hp_a, hp_b;
  float lp_z[LX_REV_TANKS][2], hp_z[LX_REV_TANKS][2];

  /* ER and tail gains, output high cut, dry and wet. */
  float er_tgt, tail_tgt, er_cur, tail_cur;
  float hc_a, hc_b, hc_z[2][2];
  float dry_tgt, wet_tgt, dry_cur, wet_cur;
  /* The block's ramp steps, from its first sample. */
  float er_step, tail_step, dry_step, wet_step;
} lx_reverb;

/* The parameters' defaults (the descriptors'). */
void lx_reverb_defaults(float p[LX_REV_PARAMS]);
/* The Studio, Ed's, Vocal, Rhythmic and Vocal Tuner strips' Rev Mode [mode]
 * (0 HALL, 1 STADIUM, 2 ROOM, 3 BOX) onto [p]. */
void lx_reverb_mode(int mode, float p[LX_REV_PARAMS]);
/* The Drums strip's Lo/Hi [v] onto Low Cut, Rev Freq High, High Cut and Rev
 * Freq Low. */
void lx_reverb_lo_hi(float v, float p[LX_REV_PARAMS]);

/* Prepares [s] at [sr] with the parameters [p] applied at once, its lines
 * laid out in two rings of [cap] samples (lx_reverb_fits says whether they
 * fit). The rings need no clearing: a line reads silence where it has not
 * written since. */
void lx_reverb_prepare(lx_reverb* s, float sr, int cap,
                       const float p[LX_REV_PARAMS]);
/* Asks for [p]: what changed is set at the next block, as the firmware's
 * setParameter between blocks, and crossfades where the firmware does. */
void lx_reverb_request(lx_reverb* s, const float p[LX_REV_PARAMS]);
/* One stereo sample in place, [r0] and [r1] the rings. */
void lx_reverb_tick(lx_reverb* s, float* r0, float* r1, float* l, float* r);

#endif
