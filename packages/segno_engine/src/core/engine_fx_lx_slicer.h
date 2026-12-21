/* The Looper X's Slicer (SEG-123), matching the pedal's to the float floor.
 *
 * The input goes into a ring a second long. Each step of the pattern's cycle
 * reads a slice back from it: the step its pattern names (so AABB plays the
 * first step twice), forwards, or backwards for a "<", at the pattern's gain,
 * fading from the head before over min(4 ms, 0.8 of a step). It runs on
 * blocks and reads the beat once a block: le_lx_slicer_block starts one,
 * and le_lx_slicer_tick runs frame [i] of it. */
#ifndef SEGNO_ENGINE_FX_LX_SLICER_H
#define SEGNO_ENGINE_FX_LX_SLICER_H

#include <stdint.h>

enum {
  LE_LX_SLICE_PATTERN,
  LE_LX_SLICE_STEP,
  LE_LX_SLICE_MIX,
  LE_LX_SLICE_KNOBS
};

/* The Looper X's pattern list (20) and step
 * list (1/4, 1/4T, 1/8, 1/8T, 1/16, 1/16T, 1/32, 1/32T, 1/64). */
#define LE_LX_SLICE_PATTERN_N 20
#define LE_LX_SLICE_STEP_N 9
/* The ring's frames past its top: the reads take two past the one they
 * land on. */
#define LE_LX_SLICE_GUARD 2

typedef struct le_lx_slicer {
  float knob[LE_LX_SLICE_KNOBS];
  float sr;
  float glide;   /* the mix's share of the way a block covers a frame */
  float wet_set; /* the mix's targets: m - m^2 / 2 (doubled in the read) */
  float dry_set; /* and 1 - m^2 */
  float wet, dry;
  float dw, dd;  /* this block's steps of wet and dry a frame */
  int32_t top;   /* the ring's last frame */
  int32_t w;     /* where the newest frame went (the ring runs backwards) */
  float cycle;   /* beats a cycle */
  int32_t steps; /* steps a cycle: 8, or 6 for a triplet step */
  int32_t pattern;
  int32_t triplet;
  float env;      /* the fade from the head before to this one, 0 to 1 */
  float env_step; /* its step a frame */
  float env_rate; /* this step's fade rate, which the next step fades at */
  float gain_new, gain_old;
  float spb;                /* frames a beat */
  float off_new, off_old;   /* each head's distance back at its start */
  float rate_new, rate_old; /* its growth a frame: 0, or 2 backwards */
  float acc_new, acc_old;   /* its growth so far */
  float left;               /* frames left in the step */
  int32_t step;             /* the step playing */
} le_lx_slicer;

/* A fresh Slicer at [sr] and [bps] beats a frame over a ring whose last frame
 * is [top] (sr for a second's reach; it needs top + 1 + LE_LX_SLICE_GUARD
 * frames, zeroed), with the knobs at [pattern], [step] and [mix]. */
void le_lx_slicer_init(le_lx_slicer* s, float sr, double bps, int32_t top,
                       float pattern, float step, float mix);

/* Sets knob [k] to [v]. The pattern and the step are positions
 * in their lists over the list's length less one. */
void le_lx_slicer_set(le_lx_slicer* s, int k, float v);

/* The beats a letter of the pattern lasts at step knob [v]: two of the
 * cycle's steps. */
double le_lx_slicer_letter(float v);

/* The tempo moved: [bps] beats a frame. The step playing keeps its place,
 * its frames left scaled to the new tempo. */
void le_lx_slicer_tempo(le_lx_slicer* s, double bps);

/* Ends the step playing on the next frame, which starts the one the beat
 * is in: the beat left its line, so the step no longer ends on the grid. */
void le_lx_slicer_resync(le_lx_slicer* s);

/* le_lx_slicer_resync once the fade playing is over (4 ms at most), so it is
 * not cut. */
void le_lx_slicer_resync_faded(le_lx_slicer* s);

/* A beat is [by] times as many frames from here on, and the step playing
 * keeps its frames: the cycle's beats changed and its length did not. */
void le_lx_slicer_rebeat(le_lx_slicer* s, double by);

/* Starts a block: the mix's glide for its frames. */
void le_lx_slicer_block(le_lx_slicer* s);

/* Frame [i] of a block whose first frame is at beat [pos] at [bps] beats a
 * frame: writes the input [*l], [*r] into the rings [ring_l], [ring_r] and
 * replaces it with the output. Returns 0 when a head reaches past the ring:
 * the frame keeps its input. */
int le_lx_slicer_tick(le_lx_slicer* s, float* ring_l, float* ring_r,
                      double pos, double bps, int i, float* l, float* r);

#endif /* SEGNO_ENGINE_FX_LX_SLICER_H */
