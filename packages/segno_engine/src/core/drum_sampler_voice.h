/*
 * drum_sampler_voice.h — Live's Drum Sampler (SEG-109): one sample, one
 * voice. A note plays part of the sample at its key's pitch through one of
 * nine playback effects (stretch, loop, pitch envelope, punch, 8-bit, FM,
 * ring modulation, sub oscillator, noise), then a filter and an envelope.
 * A note that comes while the voice sounds waits 1 ms for it to fade.
 *
 * Real-time safe like the other devices but for the sample's handover
 * (pad_samples.h); the sample is pad 0's.
 */
#ifndef SEGNO_DRUM_SAMPLER_VOICE_H
#define SEGNO_DRUM_SAMPLER_VOICE_H

#include <stdint.h>

#include "pad_samples.h"
#include "segno_engine_api.h" /* le_drum_sampler_param, LE_DRUM_SAMPLER_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

/* One section of the state-variable filter. */
typedef struct le_drs_svf {
  float s1, s2;
} le_drs_svf;

typedef struct le_drs_envelope {
  int32_t stage; /* drum_sampler_voice.c's ENV_* */
  int32_t left;  /* samples to the segment's end */
  float value, target;
  float a, b; /* value <- a value + b */
} le_drs_envelope;

/* A note waiting for the voice, or the one it plays. */
typedef struct le_drs_note {
  uint32_t origin;
  uint64_t serial;
  int32_t key;
  float velocity; /* 0..1 */
  int32_t on;
  int32_t held;
} le_drs_note;

/* The note that sounds. What it keeps from its start, then what the
 * settings give it (drum_sampler_voice.c's follow()), then what moves. */
typedef struct le_drs_voice {
  le_drs_note note;
  const le_pad_sample* sample;
  int32_t first, frames; /* the part of the sample it plays */
  int32_t effect;        /* LE_DRS_FX_*, or -1 */
  int32_t gate;          /* envelope mode 1 */
  float gain, velocity_gain;
  /* from the settings */
  double ratio, inc; /* the pitch; sample frames an output sample */
  float p1, p2;      /* the effect's two settings, modulated */
  int32_t filter_on, filter_type;
  float w, r1, r2, peak;
  float attack, hold, decay; /* samples */
  float fall, held_fall; /* the effect's decay a sample; while a gate note is held */
  float step;    /* an oscillator's phase step */
  float shape;   /* the effect's own: see follow() */
  double grain;  /* Stretch: frames a grain */
  double loop_at, loop_end;       /* Loop: the points it plays between */
  double loop_at_set, loop_end_set; /* and those set, taken once no crossfade runs */
  int32_t punch_dip, punch_rise; /* samples */
  float punch_power, punch_depth;
  float sub[4]; /* b0, a1, a2; the output's level */
  int32_t sub_quiet; /* silent samples after which it is over */
  /* moving */
  int32_t filtered; /* the filter has run: it stays in */
  le_drs_svf flt[2][2];
  le_drs_envelope env;
  double pos;
  double fade_from; /* where the fade at the end starts */
  float fade_step, fade;
  int32_t fading;
  int32_t ended;
  float e; /* the effect's decay */
  float phase, last_phase;
  double g_at, g_from, g_len, g_size; /* Stretch: the grain playing */
  double cross_from; /* Loop: where the crossfade began */
  int32_t crossing;
  int32_t count; /* Punch: samples since the start */
  float level;
  float in[2], held_in[2]; /* 8-Bit: the last input and the value it holds */
  le_drs_svf fx[2][2];
  float follow[2];
  float z1, z2;
  int32_t quiet;
} le_drs_voice;

typedef struct le_drum_sampler {
  int32_t sample_rate;
  float values[LE_DRUM_SAMPLER_PARAMS]; /* as set */
  float used[LE_DRUM_SAMPLER_PARAMS];   /* as played */
  float volume, pan[2];
  float slide; /* 0..1 */
  int32_t sustain_n; /* always 0: the pedal holds nothing */
  uint32_t stolen;
  uint32_t noise[2];
  uint64_t serial;
  uint64_t* start_clock;
  le_drs_voice v; /* sounding while v.note.on */
  le_drs_note next;
  le_pad_samples samples; /* kept across inits */
} le_drum_sampler;

float le_drum_sampler_default(int32_t param);
float le_drum_sampler_clamp(int32_t param, float value);
/* Resets everything but the sample. */
int32_t le_drum_sampler_init(le_drum_sampler* d, int32_t sample_rate);
void le_drum_sampler_set_values(le_drum_sampler* d, const float* values);
/* Audio thread: takes the samples last committed and lets go of those before,
 * as a render or a note does too: for an instance that plays nothing. */
void le_drum_sampler_take_samples(le_drum_sampler* d);
int32_t le_drum_sampler_note_on(le_drum_sampler* d, uint32_t origin, int32_t note,
                                float velocity, int chord);
void le_drum_sampler_note_off(le_drum_sampler* d, uint32_t origin);
int32_t le_drum_sampler_sustain(le_drum_sampler* d, uint32_t origin, int on);
void le_drum_sampler_expression(le_drum_sampler* d, int32_t kind, float value);
void le_drum_sampler_release_matching(le_drum_sampler* d, uint32_t mask, uint32_t value);
int32_t le_drum_sampler_held(const le_drum_sampler* d, uint32_t origin);
void le_drum_sampler_cut(le_drum_sampler* d);
void le_drum_sampler_set_voice_limit(le_drum_sampler* d, int32_t limit);
void le_drum_sampler_share_clock(le_drum_sampler* d, uint64_t* clock);
uint64_t le_drum_sampler_oldest(const le_drum_sampler* d, int released);
int32_t le_drum_sampler_fade_oldest(le_drum_sampler* d, int released);
void le_drum_sampler_set_tempo(le_drum_sampler* d, float bpm);
void le_drum_sampler_render(le_drum_sampler* d, float* left, float* right, int32_t frames);
int32_t le_drum_sampler_active(const le_drum_sampler* d);
int32_t le_drum_sampler_fading(const le_drum_sampler* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_drum_sampler_voices_added(const le_drum_sampler* d, int32_t more, int32_t note, float velocity);
int32_t le_drum_sampler_voices_kept(const le_drum_sampler* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_DRUM_SAMPLER_VOICE_H */
