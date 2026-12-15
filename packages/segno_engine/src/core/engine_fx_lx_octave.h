/* The Looper X's octave voice: the pitch shifter its Whammy (SEG-132), its
 * Studio Rack's Pitch Shift (SEG-135) and its Dual Octaver (SEG-207) run,
 * sample for sample, and the one-pole glide its settings move by.
 *
 * A voice low-passes its input at 10 kHz into a line and reads it back
 * through a delay that grows or shrinks at the pitch ratio. When the
 * delay runs out of range it splices: it searches a 1 kHz low-passed,
 * level-normalised copy of the input for the offset that best matches the
 * current read point (an AMDF over 3/8 of a 60 Hz period, every 12th
 * sample at 48 kHz), jumps there, and crossfades from the old read point
 * over a Hann window of half a 60 Hz period, shortened as the ratio moves
 * away from 1.
 *
 * The read delay and its splice are a tap. A voice has one; a second voice
 * on the same input is one more tap on the same line.
 *
 * Every operation runs in float32 in a fixed order, and the sine, cosine
 * and exponential round as on the Looper X (engine_fx_lx_math.c). */
#ifndef ENGINE_FX_LX_OCTAVE_H
#define ENGINE_FX_LX_OCTAVE_H

#include <stdint.h>

#define LE_LX_OCTAVE_MAX_RATE 192000
/* 8 / 60 s of input, plus a guard sample. */
#define LE_LX_OCTAVE_LINE (LE_LX_OCTAVE_MAX_RATE * 2 / 15 + 2)
/* Half a 60 Hz period, and one more entry. */
#define LE_LX_OCTAVE_FADE (LE_LX_OCTAVE_MAX_RATE / 120 + 2)
/* The detection filter's taps, and its 21 distinct coefficients. */
#define LE_LX_OCTAVE_FIR 41
#define LE_LX_OCTAVE_FIR_HALF 21

typedef struct le_lx_octave_tap {
  /* The read delay, the one fading out, and ratio - 1. */
  float d, d_old, rate;
  /* The splice crossfade's position and step, and the last jump. */
  float fade_pos, fade_step, jump;
} le_lx_octave_tap;

typedef struct le_lx_octave {
  /* The input, low-passed at 10 kHz (two cascaded biquads with the same
   * coefficients), and the detection signal; the newest sample of both at
   * [newest], the next one's place at [head]. */
  float line[LE_LX_OCTAVE_LINE];
  float det[LE_LX_OCTAVE_LINE];
  int32_t line_len, newest, head;
  float x1, x2, y1, y2;
  float a1, a2, b0, b1, b2;
  /* The detection low-pass (1 kHz, windowless sinc) and its envelope. */
  float fir[LE_LX_OCTAVE_FIR];
  int32_t fir_pos;
  float h[LE_LX_OCTAVE_FIR_HALF];
  float env, attack, release;
  /* The splice crossfade: the fade-in gain at each position (1 .. 0,
   * read backwards). */
  float fade[LE_LX_OCTAVE_FADE];
  int32_t fade_len;
  /* The delay's range, the splice search's window and lag (3/8 and 5/8
   * of a 60 Hz period), its stride, and the delay it jumps up to. */
  int32_t d_max, d_min;
  int32_t win, lag;
  float d_up;
  int32_t stride;
  le_lx_octave_tap tap; /* the voice's own */
} le_lx_octave;

/* The frames a voice delays its input at [fs] at unison: the read delay
 * it starts at (d_min + 1), and the two 10 kHz sections' (22.5 us each). */
int le_lx_octave_latency(float fs);
void le_lx_octave_prepare(le_lx_octave* v, float fs, float ratio);
void le_lx_octave_set_ratio(le_lx_octave* v, float ratio);
/* The voice's output for its next input [x]. */
float le_lx_octave_tick(le_lx_octave* v, float x);
/* One more voice on [v]'s line: set with [v] (after its prepare), ticked
 * after each of its ticks. */
void le_lx_octave_tap_prepare(const le_lx_octave* v, le_lx_octave_tap* t,
                              float ratio);
void le_lx_octave_tap_set_ratio(le_lx_octave_tap* t, float ratio);
/* Puts [right]'s read delays where [left]'s are, before a frame's ticks: on
 * the Looper X the left side's read points lead and the right side reads at
 * the same, each side choosing its own crossfade. */
void le_lx_octave_tap_follow(le_lx_octave_tap* right,
                             const le_lx_octave_tap* left);
float le_lx_octave_tap_tick(const le_lx_octave* v, le_lx_octave_tap* t);

/* A setting that glides to its target: one pole over an eighth of a
 * second, the last step landing on it. */
typedef struct le_lx_glide {
  float target, value;
  float last; /* the target the running glide started for */
  int32_t left; /* steps to go; 0 starts a new glide */
  int32_t moving;
  int32_t steps;
  float a, b; /* the pole, and 1 - a */
} le_lx_glide;

/* Settled at [value]. */
void le_lx_glide_prepare(le_lx_glide* g, float fs, float value);
void le_lx_glide_set(le_lx_glide* g, float target);
/* One step, while [moving]. */
void le_lx_glide_step(le_lx_glide* g);

#endif
