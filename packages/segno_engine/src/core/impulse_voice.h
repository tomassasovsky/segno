/*
 * impulse_voice.h — the drum sampler (SEG-109): Impulse's eight sample
 * pads, each played by one key (C3, D3, E3, F3, G3, A3, B3 and C4 in Live's
 * names: MIDI 60, 62, 64, 65, 67, 69, 71 and 72). A note plays its pad's
 * sample from its start at the pad's transpose, stretched by one of two
 * stretch modes, then through the pad's saturator, filter and decay, and
 * its volume and pan. Ten voices are shared by the pads, at most three on
 * one pad; pads 7 and 8 can choke each other.
 *
 * Real-time safe like the other devices but for one handover: the samples
 * (le_impulse_begin_samples, _add_sample, _commit_samples) are copied and
 * allocated on the thread that sets them, and the audio thread takes a
 * committed set at its next render. The audio thread never frees: a set it
 * let go is handed back and freed by the setter's next call (or
 * le_impulse_free_samples).
 */
#ifndef SEGNO_IMPULSE_VOICE_H
#define SEGNO_IMPULSE_VOICE_H

#include <stdatomic.h>
#include <stdint.h>

#include "segno_engine_api.h" /* le_impulse_param, LE_IMPULSE_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_IMP_PADS 8
#define LE_IMP_VOICES 10
/* zero frames kept after each channel's samples, so a reader that runs on
 * past the end reads silence */
#define LE_IMP_PAD_FRAMES 4

/* One pad's sample: where it plays, the sample channel by channel, and its
 * markers (the frames its slices start at, the last one its end). */
typedef struct le_imp_sample {
  int32_t pad;
  double start, end; /* frames */
  int32_t frames, channels;
  int32_t rate;      /* the sample's rate, Hz */
  int32_t is16;      /* 16-bit samples: `i16`, else `f32` */
  const int16_t* i16[2]; /* frame 0 of each channel (the right = the left when mono) */
  const float* f32[2];
  const int32_t* markers;
  int32_t marker_count;
  void* mem; /* the allocation the channels and markers live in */
} le_imp_sample;

typedef struct le_imp_set {
  int32_t count;
  le_imp_sample samples[LE_IMP_PADS];
} le_imp_set;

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
  const le_imp_sample* sample;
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
  /* ---- the samples: kept across inits (the first init needs them zeroed,
   * as le_rt_alloc gives them) ---- */
  le_imp_set* live;               /* audio thread: the set notes play */
  le_imp_set* old;                /* audio thread: the set fading voices still read */
  _Atomic(le_imp_set*) pending;   /* setter -> audio: committed, not taken */
  _Atomic(le_imp_set*) retired;   /* audio -> setter: let go, to free */
  le_imp_set* building;           /* setter: begun, not committed */
} le_impulse;

float le_impulse_default(int32_t param);
float le_impulse_clamp(int32_t param, float value);
/* Resets everything but the samples. */
int32_t le_impulse_init(le_impulse* d, int32_t sample_rate);
void le_impulse_set_values(le_impulse* d, const float* values);

/* The setter's calls (le_engine_begin_impulse_samples & co.): 0, or -1 on
 * bad arguments, -2 out of memory. */
int32_t le_impulse_begin_samples(le_impulse* d);
int32_t le_impulse_add_sample(le_impulse* d, const double* zone, const int16_t* int16,
                              const float* float32, int32_t frames, int32_t channels,
                              int32_t sample_rate, const int32_t* markers,
                              int32_t marker_count);
int32_t le_impulse_commit_samples(le_impulse* d);
/* Frees every set, with no audio thread running (the engine's teardown). */
void le_impulse_free_samples(le_impulse* d);

int32_t le_impulse_note_on(le_impulse* d, uint32_t origin, int32_t note, int32_t velocity,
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

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_IMPULSE_VOICE_H */
