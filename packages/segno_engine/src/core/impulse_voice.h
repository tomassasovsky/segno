/*
 * impulse_voice.h — the drum pads (SEG-109): Impulse's eight sample
 * pads, each played by one key (C3, D3, E3, F3, G3, A3, B3 and C4 in Live's
 * names: MIDI 60, 62, 64, 65, 67, 69, 71 and 72). A note plays its pad's
 * sample from its start at the pad's transpose, stretched by one of two
 * stretch modes, then through the pad's saturator, filter and decay, and
 * its volume and pan. Ten voices are shared by the pads, at most three on
 * one pad; pads 7 and 8 can choke each other.
 *
 * Real-time safe like the other devices but for the samples' handover
 * (pad_samples.h).
 */
#ifndef SEGNO_IMPULSE_VOICE_H
#define SEGNO_IMPULSE_VOICE_H

#include <stdint.h>

#include "pad_samples.h"
#include "segno_engine_api.h" /* le_impulse_param, LE_IMPULSE_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_IMP_PADS LE_PADS_MAX
#define LE_IMP_VOICES 10

/* A sample reader: its 32.32 position (frames), its step, and its gain and
 * the gain's step per sample. */
typedef struct le_imp_reader {
  int64_t pos, inc;
  float gain, step;
  int32_t on;
} le_imp_reader;

/* One channel's filter state. */
typedef struct le_imp_filter {
  float x1, x2, y1, y2; /* the biquad */
  float lx[4], ls[4];   /* the ladder: each stage's last input and output */
  float hx[4], hy[4];   /* the high-pass chain: each stage's last input and output */
} le_imp_filter;

typedef struct le_imp_voice {
  /* the voice table's entry */
  int32_t table;  /* impulse_voice.c's ENTRY_* */
  int32_t key, pad;
  uint64_t stamp;  /* when it last changed hands */
  uint64_t serial; /* the engine's note number */
  uint32_t origin;
  int32_t sounding; /* rendering */
  int32_t stolen;   /* fading out over its steal */
  const le_pad_sample* sample;
  float velocity;
  /* the player: the reader playing (a) and the one fading out (b) */
  le_imp_reader a, b;
  float level;     /* the sample's gain */
  int32_t xstate;  /* the segment's stage: impulse_voice.c's SEG_* */
  int32_t timer;   /* samples to the stage's end */
  double seg_end;  /* where the segment playing ends, frames */
  double rate;     /* source frames per output sample */
  double pos, end, stretch, accum, fade, ahead;
  int32_t mode;    /* 0 Mode A (slices), 1 Mode B (grains) */
  /* the filter, saturator and decay */
  int32_t kind;    /* 0 none, 1 biquad, 2 band-pass biquad, 3 ladder low-pass, 4 ladder
                    * high-pass, 5 ladder band-pass */
  int32_t sat, gate, decaying;
  float drive, gl, gr, q;
  /* the pan and volume gains before Global Volume, and the Moog make-up
   * (1 without), kept so Global Volume can change while the voice plays */
  float pl, pr, comp;
  float env, env_target, env_c, decay_ms;
  int32_t env_left; /* samples to the cut, or -1 */
  float bq[6];      /* b0, b1, b2, 1/a0, a1, a2 */
  float mg[8];      /* the ladder's coefficients */
  le_imp_filter flt[2];
} le_imp_voice;

typedef struct le_impulse {
  int32_t sample_rate;
  float values[LE_IMPULSE_PARAMS];
  int32_t sustain_n; /* always 0: the pedal holds nothing (le_impulse_sustain) */
  int32_t voice_limit;
  uint32_t stolen;
  uint32_t rng;
  uint64_t serial;
  uint64_t* start_clock;
  uint64_t clock; /* samples rendered */
  le_imp_voice voices[LE_IMP_VOICES];
  le_pad_samples samples; /* kept across inits */
} le_impulse;

float le_impulse_default(int32_t param);
float le_impulse_clamp(int32_t param, float value);
/* Resets everything but the samples. */
int32_t le_impulse_init(le_impulse* d, int32_t sample_rate);
void le_impulse_set_values(le_impulse* d, const float* values);

/* Audio thread: takes the samples last committed and lets go of those before,
 * as a render or a note does too: for an instance that plays nothing. */
void le_impulse_take_samples(le_impulse* d);
int32_t le_impulse_note_on(le_impulse* d, uint32_t origin, int32_t note, float velocity,
                           int chord);
void le_impulse_note_off(le_impulse* d, uint32_t origin);
int32_t le_impulse_sustain(le_impulse* d, uint32_t origin, int on);
void le_impulse_expression(le_impulse* d, int32_t kind, float value);
void le_impulse_release_matching(le_impulse* d, uint32_t mask, uint32_t value);
int32_t le_impulse_held(const le_impulse* d, uint32_t origin);
void le_impulse_cut(le_impulse* d);
void le_impulse_set_voice_limit(le_impulse* d, int32_t limit);
void le_impulse_share_clock(le_impulse* d, uint64_t* clock);
uint64_t le_impulse_oldest(const le_impulse* d, int released);
int32_t le_impulse_fade_oldest(le_impulse* d, int released);
void le_impulse_set_tempo(le_impulse* d, float bpm);
void le_impulse_render(le_impulse* d, float* left, float* right, int32_t frames);
int32_t le_impulse_active(const le_impulse* d);
int32_t le_impulse_fading(const le_impulse* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_impulse_voices_added(const le_impulse* d, int32_t more, int32_t note, float velocity);
int32_t le_impulse_voices_kept(const le_impulse* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_IMPULSE_VOICE_H */
