/* The Looper X Vocal Rack's Pitch Shift (SEG-208), matching the Looper X
 * sample for sample.
 *
 * Both sides are written to a 40 ms line and read by one head that moves at
 * the shift's rate. Before the head runs out of line, a second one is placed
 * a whole number of the sound's periods away and the two crossfade over
 * 15 ms. A tracker on the sum of the sides measures the period between the
 * low-passed sound's upward zero crossings.
 *
 * A change of the shift's direction passes through the dry sound, 25 ms each
 * way, and starts the heads again.
 *
 * Settings land on the Looper X's 64-frame blocks: the rate glides a step a
 * block, and lands whenever a crossfade ends. The mix glides over frames. */
#ifndef ENGINE_FX_LX_VOCAL_PITCH_H
#define ENGINE_FX_LX_VOCAL_PITCH_H

#include <stdint.h>

/* The highest rate the line holds 40 ms at. */
#define LE_LX_VOCAL_PITCH_MAX_RATE 192000
#define LE_LX_VOCAL_PITCH_LINE (LE_LX_VOCAL_PITCH_MAX_RATE / 25)

typedef struct le_lx_vocal_pitch {
  /* Settings. A rate is how much faster than the write the head moves: -0.5
   * at -12 semitones, 0 at unison, 1 at +12. */
  float shift, mix;
  float target;             /* the rate the shift asks for */
  float wet_to, dry_to;     /* the gains the mix asks for */

  /* At prepare, from the sample rate. */
  float window;             /* a crossfade, frames */
  float shortest;           /* the shortest period taken, frames */
  float low_pass;           /* the tracker's coefficient */
  float mix_glide;          /* a mix glide's step, of what is left */
  float turn_rate;          /* a frame's step through the dry */
  int32_t last;             /* the line is last + 1 frames long */

  /* The block. */
  int32_t frame;            /* 0 .. 63 */
  float wet, dry, wet_step, dry_step;
  float glide;              /* the rate on its way to the target */
  int32_t rising;           /* whether the glide is at or above unison */

  /* The heads. A position is the delay in frames. */
  float rate;               /* the one the heads move at */
  int32_t up;               /* which way the heads run */
  int32_t direction;        /* what rising was when the heads last started */
  float head, next;
  float blend, blend_step;  /* from head to next; a step of 0 is no crossfade */

  /* A change of direction, through the dry. */
  int32_t turning;
  float turn, turn_step;

  /* The tracker. */
  float low, slow, band;
  float period, since;      /* frames; since the last crossing */

  float fade, fade_step;    /* in over 10 ms from prepare */
  int32_t at;               /* where the next frame was written; runs down */
  float line[2][LE_LX_VOCAL_PITCH_LINE + 3];
} le_lx_vocal_pitch;

/* The delay at unison after prepare, frames. */
int le_lx_vocal_pitch_latency(float fs);
/* [shift] 0 .. 1 is -12 .. +12 semitones, [mix] 0 .. 1. */
void le_lx_vocal_pitch_prepare(le_lx_vocal_pitch* p, float fs, float shift,
                               float mix);
void le_lx_vocal_pitch_set(le_lx_vocal_pitch* p, float shift, float mix);
/* One frame of [l] and [r] in place. */
void le_lx_vocal_pitch_process(le_lx_vocal_pitch* p, float* l, float* r);

#endif
