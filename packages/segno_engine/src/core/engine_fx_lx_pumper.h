/* The Looper X's Pumper (Air::WZ::Pumper), ported from its firmware (SEG-123).
 *
 * A gain envelope that ducks on a beat grid: at each grid point (Rate
 * triggers a beat) it falls towards (1 - Depth)^2, holds, and recovers along
 * a curve. The firmware runs it on blocks of frames and reads the strip's
 * beat position once a block; le_lx_pumper_gain takes that block position
 * and the frame's index in the block, so a per-frame caller reproduces the
 * firmware's float arithmetic exactly. The tables and constants are the
 * firmware's (fxwave/pumper in the rig notes, FINDINGS section 16). */
#ifndef SEGNO_ENGINE_FX_LX_PUMPER_H
#define SEGNO_ENGINE_FX_LX_PUMPER_H

#include <stdint.h>

/* The firmware's parameters, in its order. Every one is a 0..1 knob. */
enum {
  LE_LX_PUMP_DEPTH,
  LE_LX_PUMP_ATTACK,
  LE_LX_PUMP_HOLD,
  LE_LX_PUMP_RELEASE,
  LE_LX_PUMP_SHAPE,
  LE_LX_PUMP_OFFSET, /* the trigger offset, +-100 ms, 0 at 0.5 */
  LE_LX_PUMP_RATE,   /* a position in LE_LX_PUMP_RATES */
  LE_LX_PUMP_KNOBS
};

/* The rate list's length: Bar, 1/2, 1/2T, 1/4, 1/4T, 1/8, 1/8T, 1/16, 1/16T,
 * 1/32, 1/32T. */
#define LE_LX_PUMP_RATE_N 11

typedef struct le_lx_pumper {
  float knob[LE_LX_PUMP_KNOBS];
  float sr;
  float floor_now;  /* the gain this duck falls to */
  float floor_set;  /* (1 - Depth)^2, the next duck's */
  float step[4];    /* each stage's progress a frame (the idle stage's 0) */
  int32_t stage;    /* 0 attack, 1 hold, 2 release, 3 idle */
  float progress;   /* through the stage, 0 to 1 */
  float gain;       /* the gain the last frame took */
  float span;       /* the stage's swing above the floor */
  float shape_pow;  /* the release curve's exponent */
  float drop;       /* the curves' depth, in steps of 0.9 */
  float hold_level; /* the hold stage's swing */
  int32_t count;    /* frames to the next look at the grid */
  float spb;        /* frames a beat */
  float rate;       /* triggers a beat */
  float rel_from;   /* the release curve's point before rel_to */
  float rel_start;  /* where the release curve starts */
  float rel_to;     /* its point now (one every 20 frames) */
  float rel_frac;   /* the way from rel_from to rel_to */
  float level;      /* the stage curve's last value */
  float attack_k;   /* ln 0.9 */
  float offset_ms;  /* the trigger offset */
  float period;     /* beats a trigger, 1 / rate */
  int32_t since;    /* frames since the last trigger */
} le_lx_pumper;

/* A fresh Pumper with the firmware's defaults at [sr] and [bpm]. Unlike the
 * firmware's constructor, whose first look at the grid comes 22050 frames
 * after it is made (one duck off the grid, which the pedal never shows: its
 * strip runs from boot), it looks at the grid on its first frame and ducks
 * first on the grid point after it. */
void le_lx_pumper_init(le_lx_pumper* p, float sr, double bpm);

/* Sets knob [k] to [v] (setParam). */
void le_lx_pumper_set(le_lx_pumper* p, int k, float v);

/* The tempo moved to [bpm]. */
void le_lx_pumper_tempo(le_lx_pumper* p, double bpm);

/* The gain for frame [i] of a block whose first frame is at beat [pos]
 * (quarter notes) at [bps] beats a frame. The beat wraps by [len] beats
 * while it is below 0. */
float le_lx_pumper_gain(le_lx_pumper* p, double pos, double len, double bps,
                        int i);

#endif /* SEGNO_ENGINE_FX_LX_PUMPER_H */
