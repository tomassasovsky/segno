/* The Looper X Mod pedal's effects, ported from its firmware (SEG-124):
 * Air::WZ::VintageChorus, VintagePhaser, VintageFlanger and VintageTremolo.
 *
 * Each is the firmware class as the offline port in the rig repository has
 * it (looperx-rig fxwave/mod, FINDINGS 18), which matches the pedal's
 * captures to -113 dB (chorus, flanger), -97 dB (phaser) and -115 dB
 * (tremolo). The float32 operations run in the firmware's order.
 *
 * The firmware processes a host block at a time: a block starts with its
 * glides (each setting moves toward its target by a step worked out once
 * for the block) and then runs the samples. Here `begin` is that start and
 * `tick` one sample, so the engine runs a block at its update cadence.
 * Every block is processed: the firmware's silence countdown is left out,
 * because the Looper X host never flags a silent block.
 *
 * Params are the firmware's own, each 0..1, at the firmware's indices
 * (`set`). The buffers hold what each class needs at LE_LX_MAX_RATE. */
#ifndef ENGINE_FX_LX_MOD_H
#define ENGINE_FX_LX_MOD_H

#include <stdint.h>

#define LE_LX_MAX_RATE 192000
/* The chorus's line: (int)(0.012 fs) samples plus its three guard copies. */
#define LE_LX_CHORUS_BUF 2312
/* The flanger's line: 2 (int)(0.015 fs) interleaved samples plus two guard
 * copies. */
#define LE_LX_FLANGER_BUF 5768

/* What every Air::WZ effect's prepare sets (FUN_002ccb9c). */
typedef struct le_lx_base {
  float fs;
  float inv_fs;
  float glide; /* the share of the way a glide covers a sample: 32 / fs */
} le_lx_base;

/* VintageChorus. Params: 0 rate (0.4 + 2.8 v Hz), 1 depth, 2 mix,
 * 3 feedback. A triangle LFO, bent and smoothed, sweeps a Catmull-Rom tap
 * on a line fed with both sides' sum through four one-poles. */
typedef struct le_lx_chorus {
  le_lx_base b;
  float p[4];
  int32_t gliding;
  int32_t len;  /* the line's length */
  int32_t widx; /* where the next sample is written; counts down */
  float phase;  /* the LFO, 0..2 */
  float inc;
  float lfo; /* the bent triangle, smoothed */
  float lfo_coef;
  float base; /* the shortest delay, samples */
  float depth, depth_tgt; /* the sweep, samples */
  float fb, fb_tgt;
  float dry, dry_tgt;
  float wet, wet_tgt;
  float filt_coef;
  float filt[4];
  /* the block's glide: whether it runs and its per-sample steps */
  int32_t block_gliding;
  float step_depth, step_dry, step_wet, step_fb;
  float buf[LE_LX_CHORUS_BUF];
} le_lx_chorus;

/* VintagePhaser. Params: 0 rate (0.1 x 100^v Hz), 1 depth, 2 feedback,
 * 3 offset (the right side's LFO phase), 4 offset type (only Phase is
 * ported), 5 model (Vibe, Stone, Ninety, Tron: round(3 v); Tron is not
 * ported and passes the input), 6 mix. Four first-order allpasses on each
 * side, their two coefficients ramped toward the LFO's every 64 samples. */
typedef struct le_lx_phaser_side {
  float a, a_slope; /* the first and third stages' coefficient */
  float b, b_slope; /* the second and fourth's */
  float last;       /* the fourth stage's output, fed back */
  float s[4];       /* the stages' states */
} le_lx_phaser_side;

typedef struct le_lx_phaser {
  le_lx_base b;
  float p[7];
  int32_t model;
  int32_t left; /* samples to the next coefficient update */
  float mix;
  float fb_raw; /* feedback before the model's scaling */
  float fb;
  float wet, dry;
  float inc; /* the LFO's step per update */
  float base, sweep;
  float phase; /* the left side's LFO, -1..1 */
  float offset, offset_tgt;
  le_lx_phaser_side side[2];
  float step_wet, step_dry, step_fb;
} le_lx_phaser;

/* VintageFlanger. Params: 0 rate (0.016 x 625^v Hz), 1 depth, 2 feedback,
 * 3 headroom, 4 mix. A triangle sweeps a linearly interpolated tap on an
 * interleaved stereo line; the two taps' sum feeds back through a
 * two-pole low-pass, floored at the headroom. */
typedef struct le_lx_flanger {
  le_lx_base b;
  float p[5];
  float fb_state, fb_lp; /* the feedback's two poles */
  float fb_coef;
  float dc; /* the feedback's DC, removed */
  int32_t len;
  int32_t widx; /* the right side's slot of the next pair; counts down */
  float min_delay, sweep;
  float delay; /* samples, smoothed */
  float gain, gain_tgt; /* the input's */
  float mix, mix_tgt;
  float inc;
  float phase; /* 0..1 */
  float fb_gain;
  float floor;
  float smooth; /* the delay's and the DC's one-pole coefficient */
  float step_gain, step_mix;
  float buf[LE_LX_FLANGER_BUF];
} le_lx_flanger;

/* VintageTremolo. Params: 0 depth, 1 sync (not ported: off), 2 rate
 * (0.25 x 52^v Hz), 3 shape (sine or square), 4 sync phase (not ported),
 * 5 stereo (the right side half a cycle on). */
typedef struct le_lx_tremolo {
  le_lx_base b;
  float p[6];
  int32_t square;
  float depth;
  float depth_glide; /* the sine's depth, gliding */
  float inc;
  float r_offset;
  float rise, threshold, fall; /* the square's */
  float phase; /* 0..1 */
  float gain[2];
  float step_depth; /* the sine's, this block */
  float low;        /* the square's off gain, this block */
} le_lx_tremolo;

void le_lx_chorus_prepare(le_lx_chorus* c, float fs, const float* p);
void le_lx_chorus_set(le_lx_chorus* c, int param, float v);
void le_lx_chorus_begin(le_lx_chorus* c);
void le_lx_chorus_tick(le_lx_chorus* c, float* l, float* r);

void le_lx_phaser_prepare(le_lx_phaser* c, float fs, const float* p);
void le_lx_phaser_set(le_lx_phaser* c, int param, float v);
void le_lx_phaser_begin(le_lx_phaser* c);
void le_lx_phaser_tick(le_lx_phaser* c, float* l, float* r);

void le_lx_flanger_prepare(le_lx_flanger* c, float fs, const float* p);
void le_lx_flanger_set(le_lx_flanger* c, int param, float v);
void le_lx_flanger_begin(le_lx_flanger* c);
void le_lx_flanger_tick(le_lx_flanger* c, float* l, float* r);

void le_lx_tremolo_prepare(le_lx_tremolo* c, float fs, const float* p);
void le_lx_tremolo_set(le_lx_tremolo* c, int param, float v);
void le_lx_tremolo_begin(le_lx_tremolo* c);
void le_lx_tremolo_tick(le_lx_tremolo* c, float* l, float* r);

#endif
