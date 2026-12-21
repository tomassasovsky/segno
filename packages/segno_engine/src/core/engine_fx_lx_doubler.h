/* The Looper X's doubler, as its Dub, Studio, Vocal and Vocal Tuner racks
 * build it (SEG-130). It matches the Looper X: against the rig's captures,
 * -129 to -131 dB once the generator is at the capture's state. It runs
 * in float32, every operation in a fixed order.
 *
 * Each side plays one copy of its own input at a whole-sample delay. When
 * a side's period runs out it draws a new period, fs / 8 plus up to half
 * that again (125 to 187.5 ms), and a new delay, floor(longest u^ex) for
 * u uniform in [0, 1), then crossfades to it at equal power over fs / 8
 * samples. Out: dry 0.309 and copy 0.951, the equal-power law at the
 * racks' fixed mix of 0.8.
 * - The longest delay is the delay control in ms (at least 1), times
 *   fs / 1000; it glides as a one-pole over fs / 8 samples.
 * - The spread control sets the exponent: ex = 1 + 999 (spread - 1)^10, so
 *   at 1 the delays are uniform, and towards 0 they crowd at 0 samples,
 *   where the copy sums with the dry signal. A new spread applies from
 *   the next draw.
 * - Both sides draw from one minimal-standard generator (16807 x mod
 *   2^31 - 1), the left side first within a frame. The Looper X seeds its
 *   generator from a hardware source at power-up, so no fixed sequence is
 *   the pedal's: the engine seeds each instance from its slot's seed
 *   (le_lx_doubler_seed).
 * After a prepare, each side plays the dry signal at delay 0 and fades from
 * there to its first draw. */
#ifndef ENGINE_FX_LX_DOUBLER_H
#define ENGINE_FX_LX_DOUBLER_H

#include <stdint.h>

/* The line: holds the longest delay, 101 ms, up to 162 kHz. Past that the
 * longest delay stops at the line's length. */
#define LE_LX_DOUBLER_RING 16384u

typedef struct le_lx_doubler_side {
  uint32_t tap;   /* the delay played */
  uint32_t next;  /* the delay faded to */
  int32_t hold;   /* frames until the next draw */
  int32_t fade;   /* frames of the crossfade left */
} le_lx_doubler_side;

typedef struct le_lx_doubler {
  float fs;
  uint32_t n;   /* fs / 8: the shortest period and the crossfade */
  uint32_t rng; /* the generator's state, 1 .. 2^31 - 2 */
  uint32_t w;   /* where the next frame is written */
  float dry;
  float wet;
  float ms_to_n; /* fs / 1000 */
  /* the delay control's glide, in ms */
  float ms_target;
  float ms;
  float ms_last;
  int32_t ms_left;
  int32_t ms_moving;
  int32_t glide_n;
  float glide_a;
  float glide_b;
  float longest; /* the longest delay, samples */
  float ex;      /* the draw's exponent */
  le_lx_doubler_side side[2];
  float ring[2][LE_LX_DOUBLER_RING];
} le_lx_doubler;

/* The generator's state for an engine seed: the seed mod 2^31 - 1, with 0
 * taken as 1, as the Looper X reduces its power-up seed. */
uint32_t le_lx_doubler_seed(uint32_t seed);
/* Prepares the doubler at [fs] with the delay [ms] and the spread [spread]
 * settled, and the generator at [rng] (le_lx_doubler_seed). The line is
 * left as it is: zero in a fresh instance, else emptied with
 * le_lx_doubler_clear. */
void le_lx_doubler_prepare(le_lx_doubler* d, float fs, float ms, float spread,
                           uint32_t rng);
/* Empties the line (128 KB). */
void le_lx_doubler_clear(le_lx_doubler* d);
/* The delay control's new target, in ms: the longest delay glides there. */
void le_lx_doubler_set_ms(le_lx_doubler* d, float ms);
/* The spread control (0..1): the next draws' exponent. */
void le_lx_doubler_set_spread(le_lx_doubler* d, float spread);
/* One frame: the glide, then the left side and the right. */
void le_lx_doubler_tick(le_lx_doubler* d, float* l, float* r);

#endif
