/*
 * drift_voice.h — the Drift device: a two-oscillator subtractive synth with
 * its own modulation, voice modes and stereo output (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Drift: behavior"), which describes Live 12.2.7's
 * Drift; this code is Segno's own implementation of that description, in the same operation order and
 * precision so that a render matches Live's sample for sample.
 *
 * One le_drift per instrument slot that plays the device. Pure and real-time
 * safe like synth_voice.c: no engine types, no allocation, no locks, no
 * syscalls; le_drift_init is the only slow call.
 *
 * The 32 voices run in eight blocks of four lanes, one sample at a time.
 * Stored parameter values apply at the start of each 32-frame chunk counted
 * from init (LE_DRIFT_CHUNK), or at once when a note-on or note-off
 * arrives first. Tempo, pitch bend, modulation, pressure and sustain apply
 * when they arrive, as in Live, which takes a tempo change between buffers
 * and MIDI at its sample. A render therefore depends on the sample each
 * call arrives at, not on how the frames are split into render calls;
 * everything else runs every sample.
 *
 * Notes follow le_synth's rules: a note belongs to an origin, a repeated
 * strike from the same origin replaces its held note, a note-off releases
 * every voice of its origin, sustain contributors hold released notes, and
 * Cut fades everything. A note takes one voice (Poly), two (Stereo) or four
 * (Mono, Unison).
 *
 * Single-threaded: the audio callback calls every function on a given
 * le_drift once the engine owns it.
 */
#ifndef SEGNO_DRIFT_VOICE_H
#define SEGNO_DRIFT_VOICE_H

#include <stdint.h>

#include "segno_engine_api.h" /* le_drift_param, LE_DRIFT_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_DRIFT_VOICES 32
#define LE_DRIFT_LANES 4
#define LE_DRIFT_BLOCKS (LE_DRIFT_VOICES / LE_DRIFT_LANES)
#define LE_DRIFT_CHUNK 32
#define LE_DRIFT_SUSTAIN_MAX 16
#define LE_DRIFT_MONO_STACK 32

/* Modulation sources, in the stored order. */
enum {
  LE_DRIFT_SRC_ENV1 = 0,
  LE_DRIFT_SRC_ENV2 = 1, /* Envelope 2, or the cycling envelope */
  LE_DRIFT_SRC_LFO = 2,
  LE_DRIFT_SRC_KEY = 3,
  LE_DRIFT_SRC_VELOCITY = 4,
  LE_DRIFT_SRC_MODWHEEL = 5,
  LE_DRIFT_SRC_PRESSURE = 6,
  LE_DRIFT_SRC_SLIDE = 7,
  LE_DRIFT_SOURCES = 8
};

/* Matrix targets, in the stored order. */
enum {
  LE_DRIFT_TGT_NONE = 0,
  LE_DRIFT_TGT_OSC1_GAIN,
  LE_DRIFT_TGT_OSC1_SHAPE,
  LE_DRIFT_TGT_OSC2_GAIN,
  LE_DRIFT_TGT_OSC2_DETUNE,
  LE_DRIFT_TGT_NOISE_GAIN,
  LE_DRIFT_TGT_LP_FREQ,
  LE_DRIFT_TGT_LP_RES,
  LE_DRIFT_TGT_HP_FREQ,
  LE_DRIFT_TGT_LFO_RATE,
  LE_DRIFT_TGT_CYC_RATE,
  LE_DRIFT_TGT_MAIN_VOLUME,
  LE_DRIFT_TARGETS
};

/* Envelope stages: release doubles as idle. */
enum {
  LE_DRIFT_STAGE_FADE = -1, /* the 1 ms fade before a waiting note */
  LE_DRIFT_STAGE_RELEASE = 0,
  LE_DRIFT_STAGE_ATTACK = 1,
  LE_DRIFT_STAGE_DECAY = 2,
};

/* A linear smoother (velocity, pressure, slide). */
typedef struct le_drift_ramp {
  float value, target, step, count;
} le_drift_ramp;

/* One section of filter II: four capacitor states and the last estimates
 * the next sample's solve starts from. */
typedef struct le_drift_ms2_state {
  float c_in, c1, c2, c_out; /* trapezoidal capacitor states */
  float vin, b1, w;          /* the last input, first buffer and output */
} le_drift_ms2_state;

/* One voice: a lane of a block. Words of 32 bits only: the samples run on
 * drift_voice.c's lanes4, the same fields in the same order. */
typedef struct le_drift_lane {
  /* envelopes 1 and 2: level, gate product, stage (LE_DRIFT_STAGE_*, kept
   * as a float), attack samples left and the attack's step */
  float env[2], env_gate[2], env_stage[2], env_count[2], env_step[2];
  /* the cycling envelope's phase and increment */
  float cyc_ph, cyc_inc;
  /* the LFO: phase, increment, the random shapes' generator, the last
   * half-cycle phase (or the one-shot shapes' end flag), the held value or
   * Wander's base, and Wander's delta */
  float lfo_ph, lfo_inc;
  uint32_t lfo_x, lfo_y;
  float lfo_prev, lfo_b, lfo_d;
  /* oscillators: phase, clamped increment, last phase offset */
  float ph[2], inc[2], off[2];
  /* filter I: the two integrators and its noise generator */
  float f1[2];
  uint32_t f1_x, f1_y;
  /* filter II: two sections */
  le_drift_ms2_state ms2[2];
  /* the cutoff and resonance the low-pass last ran at (a restart's rest
   * state is computed at them) */
  float lp_fc, lp_res;
  /* the high-pass's two states */
  float hp[2];
  /* the noise source's generator */
  uint32_t nz_x, nz_y;
  /* pitch: target and glided note (semitones) and frequency (Hz), and the
   * phase increment the oscillators and Ratio rates read */
  float note_target, note_glide, hz_target, hz_glide, note_inc;
  /* per-voice factors: Drift Depth's for osc 1, osc 2 and the cutoff, the
   * voice mode's detune, the note's pitch bend, the filter's key tracking,
   * and their products */
  float drift1, drift2, drift_cut, detune, note_bend, tracking;
  float ratio1, ratio2, bend, cut;
  float note_gain; /* loudness compensation by pitch */
  float key;       /* the Key source: log2(f / 440) / 10 */
  float gate;
  le_drift_ramp vel, pressure, slide;
  /* a note waiting for the lane's fade (Reset Oscillator Phase) */
  int32_t pending, pending_note;
  float pending_vel;
  /* the modulation outputs of this sample that the LFO rates read next */
  float lfo_rate_mod, cyc_rate_mod;
} le_drift_lane;

typedef struct le_drift_block {
  le_drift_lane lane[LE_DRIFT_LANES];
} le_drift_block;

/* What filter II's sections derive from their components and the rate. */
typedef struct le_drift_ms2_setup {
  float vb, buf_lo, buf_hi; /* the buffers' offset and clip */
  float inv_fs, top, kappa, g_scale;
  float gc_in, gc1, gc2, gc_out;
  float a_in, b_in, a_out, b_out;
} le_drift_ms2_setup;

/* What the voices read, set from the stored values at a chunk start (only
 * what changed: the setters of drift_voice.c). */
typedef struct le_drift_config {
  int32_t osc1, osc2; /* DSP waveform kinds */
  float osc1_ratio, osc2_ratio, osc2_transpose, osc2_detune, shape;
  int32_t on1, on2, on_noise;          /* the mixer's switches */
  int32_t thru1, thru2, thru_noise;    /* routed through the filters */
  float gain1, gain2, gain_noise;
  float limit; /* the voice's output clip, from the oscillators' gains */
  int32_t filter_type;
  float lp_hz, res, hp_hz, tracking;
  /* envelopes: attack samples and their reciprocal, decay and release
   * coefficients, the fade coefficient, sustain */
  float att_n[2], att_f[2], dec_k[2], rel_k[2], fade_k, sustain[2];
  float att_s[2], dec_s[2], rel_s[2]; /* their times in seconds */
  int32_t cycling;
  /* the LFO's and the cycling envelope's rate objects */
  int32_t lfo_mode, cyc_mode;
  float lfo_rate, lfo_time, lfo_sync, lfo_ratio, lfo_step;
  float cyc_rate, cyc_time, cyc_sync, cyc_ratio, cyc_step;
  int32_t lfo_sync_index, cyc_sync_index;
  int32_t lfo_shape, lfo_retrigger;
  float lfo_amount, lfo_mod_amount, cyc_mid, cyc_hold;
  int32_t lfo_mod_src, shape_src;
  float shape_mod;
  int32_t pm_src[2], fm_src[2];
  float pm_amt[2], fm_amt[2];
  int32_t mtx_src[3], mtx_tgt[3];
  float mtx_amt[3];
  float vol_vel, volume, transpose_ratio, bend_range;
  int32_t reset_phase, legato;
  float glide_s, glide_k;
  float drift_depth;
  le_drift_ms2_setup ms2;
} le_drift_config;

/* Poly, Stereo and Unison allocate slots of one, two or four lanes. */
typedef struct le_drift_slot {
  int32_t note;
  uint64_t stamp;  /* the allocation's order (the device's steal takes the
                    * oldest; a same-note reuse keeps it, as Live's does) */
  uint64_t struck; /* the last strike's order (the engine's budget fades
                    * the oldest) */
  uint32_t origin;
  int32_t held;      /* not yet let go by its origin */
  int32_t sustained; /* let go while sustain holds it */
  int32_t fading;    /* Cut, a steal or the voice limit ends it */
} le_drift_slot;

typedef struct le_drift {
  int32_t sample_rate; /* the host's */
  float rate;          /* the voices' */
  float bpm;
  int32_t chunk_left;
  /* the stored parameter values, those last applied, and what the voices
   * read */
  float values[LE_DRIFT_PARAMS];
  float applied[LE_DRIFT_PARAMS];
  int32_t applied_any;
  le_drift_config c;
  /* instrument-wide expression: bend -1..1, modulation, pressure
   * and slide 0..1 */
  float bend, mod, pressure, slide;
  float global_bend; /* the bend factor every voice reads */
  uint32_t sustain[LE_DRIFT_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  /* the voice mode in force and its slots */
  int32_t mode;
  int32_t lanes;      /* VoiceCount's lanes */
  int32_t voice_limit;
  le_drift_slot slots[LE_DRIFT_VOICES];
  int32_t last_slot;
  uint64_t counter;
  /* the strike counter shared with the engine's other instruments
   * (le_drift_share_clock), or NULL: `counter` */
  uint64_t* start_clock;
  uint32_t stolen;
  /* Mono: the held notes, newest last, the note sounding, Thickness's
   * gains */
  int32_t mono_n;
  int32_t mono_note[LE_DRIFT_MONO_STACK];
  uint32_t mono_origin[LE_DRIFT_MONO_STACK];
  float mono_vel[LE_DRIFT_MONO_STACK];
  int32_t mono_current;
  uint32_t mono_origin_current;
  int32_t mono_held;
  int32_t mono_fading; /* bit k: lane k fades (Cut, the voice limit) */
  uint64_t mono_struck; /* the sounding Mono note's strike */
  float mono_gain[LE_DRIFT_LANES];
  int32_t glide_on;
  /* Stereo's spread; Unison's lane gains (left, right) and detunes */
  float spread;
  float unison_gain[LE_DRIFT_LANES][2];
  float unison_detune[LE_DRIFT_LANES];
  le_drift_block blocks[LE_DRIFT_BLOCKS];
} le_drift;

/* The default value of each parameter (an initialised device), and its
 * range: le_drift_clamp clamps to it. */
float le_drift_default(int32_t param);
float le_drift_clamp(int32_t param, float value);

/* Prepares `d` for `sample_rate` with every parameter at its default. */
int32_t le_drift_init(le_drift* d, int32_t sample_rate);

/* Sets every parameter (LE_DRIFT_PARAMS values, clamped). They apply at the
 * next chunk start, or at the next note-on or note-off if that comes
 * first. A Voice Mode or Filter Type change waits while a lane is in its
 * 1 ms fade (after le_drift_cut, say), until the next note-on at most. */
void le_drift_set_values(le_drift* d, const float* values);

/* Starts `note` at `velocity` (1..127) for `origin`. A held note of the same
 * origin is replaced first, unless `chord` (a chord's later notes share
 * their origin with the first). Returns 0, or -1 on bad arguments. */
int32_t le_drift_note_on(le_drift* d, uint32_t origin, int32_t note,
                         float velocity, int chord);

/* Releases every held voice of `origin` (sustained if sustain holds). */
void le_drift_note_off(le_drift* d, uint32_t origin);

/* Adds (on) or removes (off) sustain contributor `origin`. Returns 0, or -1
 * when the table is full (counted). */
int32_t le_drift_sustain(le_drift* d, uint32_t origin, int on);

/* LE_SYNTH_BEND (-1..1), LE_SYNTH_MOD or LE_SYNTH_PRESSURE (0..1). */
void le_drift_expression(le_drift* d, int32_t kind, float value);

/* le_synth_release_matching's rule on this device: drops the sustain
 * contributors whose origin, masked, equals `value`, lets go of the matching
 * held voices and releases what nothing sustains any more. */
void le_drift_release_matching(le_drift* d, uint32_t mask, uint32_t value);

/* Whether a held voice of `origin` exists. */
int32_t le_drift_held(const le_drift* d, uint32_t origin);

/* Fades every voice out and lets go of sustain and expression. */
void le_drift_cut(le_drift* d);

/* At most `limit` sounding voices; the excess fades, the one struck
 * longest ago first (in Mono, the highest lanes first, the note held). */
void le_drift_set_voice_limit(le_drift* d, int32_t limit);

/* Numbers every strike from `clock` (NULL: the device's own counter), a
 * counter shared with the engine's other instruments so their voices' ages
 * compare. le_drift_init clears it. */
void le_drift_share_clock(le_drift* d, uint64_t* clock);

/* The strike number of the voice le_drift_fade_oldest fades, or UINT64_MAX
 * when none sounds. With `released`, only a note let go (released, or held
 * on by sustain) counts, as the synth's stealing takes those first. */
uint64_t le_drift_oldest(const le_drift* d, int released);

/* Fades the sounding voice struck longest ago (the engine's budget across
 * every instrument), only a note let go with `released`: a slot's lanes,
 * or in Mono its highest sounding lane (3, then 2, then 1, the note
 * staying held; lane 0 ends it). Returns the number of lanes it faded, 0
 * when none sounds. */
int32_t le_drift_fade_oldest(le_drift* d, int released);

/* The tempo the Sync rate modes follow (beats per minute, > 0). */
void le_drift_set_tempo(le_drift* d, float bpm);

/* Renders `frames` into `left` and `right` (overwritten). */
void le_drift_render(le_drift* d, float* left, float* right, int32_t frames);

/* Sounding voices (busy and not fading), and voices still fading. */
int32_t le_drift_active(const le_drift* d);
int32_t le_drift_fading(const le_drift* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_drift_voices_added(const le_drift* d, int32_t more, int32_t note, float velocity);
int32_t le_drift_voices_kept(const le_drift* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_DRIFT_VOICE_H */
