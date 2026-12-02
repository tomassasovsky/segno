/* The Looper X's Pumper (SEG-123), matching the pedal's to the float floor.
 *
 * A gain envelope that ducks on a beat grid: at each grid point (Rate
 * triggers a beat) it falls towards (1 - Depth)^2, holds, and recovers along
 * a curve. It runs on blocks of frames and reads the beat once a block;
 * le_lx_pumper_gain takes that block's beat and the frame's index in it, so
 * a caller can run it a frame at a time. */
#ifndef SEGNO_ENGINE_FX_LX_PUMPER_H
#define SEGNO_ENGINE_FX_LX_PUMPER_H

#include <stdint.h>

/* The Looper X's controls, in its order. Every one is a 0..1 knob. */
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

/* A fresh Pumper with the Looper X's defaults at [sr] and [bpm]. It looks
 * at the grid on its first frame and ducks first on the grid point after
 * it (le_fx_pumper_seed_settled starts one mid-line instead). */
void le_lx_pumper_init(le_lx_pumper* p, float sr, double bpm);

/* Sets knob [k] to [v]. */
void le_lx_pumper_set(le_lx_pumper* p, int k, float v);

/* The rate list's position for the Rate knob at [v] (0 is Bar). */
int le_lx_pumper_rate_index(float v);

/* Sets the rate to [rate] triggers a beat, as the Rate knob does for its
 * positions (Bar's 0.25 is a 4/4 bar). */
void le_lx_pumper_set_rate(le_lx_pumper* p, float rate);

/* Counts the frames to the next grid point again, from frame [i] of the
 * block at beat [pos] (as le_lx_pumper_gain takes them): the beat left its
 * line, so the count no longer lands on the grid. On a grid point (to a
 * frame) it looks at the grid on this frame, so the duck there plays. */
void le_lx_pumper_resync(le_lx_pumper* p, double pos, double len, double bps,
                         int i);

/* Puts a set-up Pumper where one that has run on the beat's line is at
 * beat [pos], at [bps] beats a frame, in closed form: the duck since the
 * last grid point (the one before it too, where they overlap), and the
 * count to the next. */
void le_lx_pumper_seed(le_lx_pumper* p, double pos, double len, double bps);

/* The tempo moved to [bpm]. */
void le_lx_pumper_tempo(le_lx_pumper* p, double bpm);

/* The gain for frame [i] of a block whose first frame is at beat [pos]
 * (quarter notes) at [bps] beats a frame. The beat wraps by [len] beats
 * while it is below 0. */
float le_lx_pumper_gain(le_lx_pumper* p, double pos, double len, double bps,
                        int i);

#endif /* SEGNO_ENGINE_FX_LX_PUMPER_H */
