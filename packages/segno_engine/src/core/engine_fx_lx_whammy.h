/* The Looper X Guitar Rack's Whammy (SEG-132): a pitch shifter that
 * matches the Looper X sample for sample. Each side runs its own voice,
 * 100 % wet.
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
 * The pedal sets the ratio: below 0.2 nothing moves, from there to 1 the
 * shift rises to the range (+12 or -12 semitones) in semitones. Every
 * operation runs in float32 in a fixed order, and the sine, cosine and
 * exponential round as on the Looper X (engine_fx_lx_math.c). */
#ifndef ENGINE_FX_LX_WHAMMY_H
#define ENGINE_FX_LX_WHAMMY_H

#include <stdint.h>

#define LE_LX_WHAMMY_MAX_RATE 192000
/* 8 / 60 s of input, plus a guard sample. */
#define LE_LX_WHAMMY_LINE (LE_LX_WHAMMY_MAX_RATE * 2 / 15 + 2)
/* Half a 60 Hz period, and one more entry. */
#define LE_LX_WHAMMY_FADE (LE_LX_WHAMMY_MAX_RATE / 120 + 2)
/* The detection filter's taps, and its 21 distinct coefficients. */
#define LE_LX_WHAMMY_FIR 41
#define LE_LX_WHAMMY_FIR_HALF 21

typedef struct le_lx_whammy_voice {
  /* The input, low-passed at 10 kHz (two cascaded biquads with the same
   * coefficients), and the detection signal; both written at [head]. */
  float line[LE_LX_WHAMMY_LINE];
  float det[LE_LX_WHAMMY_LINE];
  int32_t line_len, head;
  float x1, x2, y1, y2;
  float a1, a2, b0, b1, b2;
  /* The detection low-pass (1 kHz, windowless sinc) and its envelope. */
  float fir[LE_LX_WHAMMY_FIR];
  int32_t fir_pos;
  float h[LE_LX_WHAMMY_FIR_HALF];
  float env, attack, release;
  /* The splice crossfade: the fade-in gain at each position (1 .. 0,
   * read backwards), its position and step, and the last jump. */
  float fade[LE_LX_WHAMMY_FADE];
  int32_t fade_len;
  float fade_pos, fade_step, jump;
  /* The read delay, the one fading out, and ratio - 1. */
  float d, d_old, rate;
  /* The delay's range, the splice search's window and lag (3/8 and 5/8
   * of a 60 Hz period), its stride, and the delay it jumps up to. */
  int32_t d_max, d_min;
  int32_t win, lag;
  float d_up;
  int32_t stride;
} le_lx_whammy_voice;

typedef struct le_lx_whammy {
  le_lx_whammy_voice v[2];
  float semitones; /* the range: +12 or -12 */
  float pedal;
} le_lx_whammy;

/* The ratio for [pedal] 0..1 over [semitones] (the range). */
float le_lx_whammy_ratio(float semitones, float pedal);
/* The frames a voice delays its input at [fs] at unison: the read delay
 * it starts at (d_min + 1), and the two 10 kHz sections' (22.5 us each). */
int le_lx_whammy_latency(float fs);
void le_lx_whammy_voice_prepare(le_lx_whammy_voice* v, float fs, float ratio);
void le_lx_whammy_voice_set_ratio(le_lx_whammy_voice* v, float ratio);
float le_lx_whammy_voice_tick(le_lx_whammy_voice* v, float x);

void le_lx_whammy_prepare(le_lx_whammy* w, float fs, float semitones,
                          float pedal);
void le_lx_whammy_set(le_lx_whammy* w, float semitones, float pedal);
/* [n] frames of [l] and [r] in place. */
void le_lx_whammy_process(le_lx_whammy* w, float* l, float* r, int n);

#endif
