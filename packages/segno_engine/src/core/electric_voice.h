/*
 * electric_voice.h — the Electric device: per voice a mallet strikes a
 * fork of four resonators (the tone bar, two tine partials and a fixed
 * "mallet noise" resonance), a damper's noise burst thumps it at note-on
 * and note-off, and a pickup turns the fork's motion into the output
 * (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Electric: behavior"), which describes Live 12.2.7's
 * Electric; this code is written from that description.
 *
 * Like the engine it reproduces, the device runs in blocks of 1 ms (48
 * samples at 48 kHz): render() hands out samples from the last block and
 * runs the next when it runs dry, and a note reaches the voices at the start
 * of the next block. Within a block each voice runs its parts in turn over
 * the whole block. 32 voices; the MIDI values, the delays and the gains move
 * once a block, the mallet, damper, fork and pickup every sample.
 *
 * One le_electric per instrument slot that plays the device. Pure and
 * real-time safe like the other devices. Single-threaded.
 */
#ifndef SEGNO_ELECTRIC_VOICE_H
#define SEGNO_ELECTRIC_VOICE_H

#include <stdint.h>

#include "segno_engine_api.h" /* le_electric_param, LE_ELECTRIC_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_ELECTRIC_VOICE_SLOTS 32
#define LE_ELECTRIC_BLOCK_MAX 192 /* the block at 192 kHz */
#define LE_ELECTRIC_SUSTAIN_MAX 16
#define LE_ELECTRIC_QUEUE 64 /* note events waiting for the next block */

/* A linear ramp: the master volume and the force gains. */
typedef struct le_electric_ramp {
  float cur, target, step;
  int32_t left, len;
} le_electric_ramp;

/* An activity record: a leaky level of a part's output, and a countdown
 * of quiet samples. */
typedef struct le_electric_record {
  int32_t active, countdown, init;
  float level;
} le_electric_record;

/* One resonator of the fork. */
typedef struct le_electric_res {
  int32_t on;
  float b, a1, a2, y1, y2;
} le_electric_res;

typedef struct le_electric_voice {
  le_electric_record rec;
  /* MidiToCv: what the allocator's events since the last block did to the
   * flags (a note started, the damper's on and off) */
  int32_t ev_on, ev_on_flag, ev_off_flag;
  int32_t note, held, last_trig;
  float vel_cv, tuned; /* the velocity and the tuning, as the last note set them */
  float gate, trig, key, pitch, vel, on_flag, off_flag; /* this block's values */
  /* the one-block delays (the trigger, the damper's trigger, the pitch):
   * what they hold, and their outputs this block */
  float trig_s, damp_s, pitch_s;
  float trig_d, damp_d, pitch_d;
  float f_exp; /* the force exponent this block */
  /* the mallet */
  float m_a, m_p, m_b, m_p2;
  float m_s[4];
  int32_t m_latch, m_started;
  /* the damper */
  float d_a, d_p, d_b, d_p2;
  float d_e[2], d_n[2];
  int32_t d_on, d_off;
  /* the fork */
  float x1, x2, prev_trig, prev_pitch;
  int32_t gate_on;
  le_electric_res r[4];
  /* the pickup: its settings as the last strike latched them, its state */
  float pk_a, pk_b, pk_in, pk_g;
  float u1, vv, w1;
  int32_t armed, latch_due, model, model_want;
  le_electric_ramp pk_ramp;
  /* the strike's fade of the voice's last note */
  int32_t fade_prev;
  float out[LE_ELECTRIC_BLOCK_MAX]; /* the voice's last block */
  /* Segno: an output fade when the engine ends the voice */
  int32_t cut_left;
} le_electric_voice;

/* The allocator's slots. */
typedef struct le_electric_slot {
  int32_t held, sustained, note;
  uint32_t origin, stamp;
  uint64_t start; /* the note's start number (le_electric_share_clock) */
} le_electric_slot;

typedef struct le_electric_event {
  int32_t kind; /* 0 note off, 1 note on, 2 pedal, 3 bend */
  uint32_t origin;
  int32_t note, vel;
  uint64_t start; /* a note on's start number (le_electric_share_clock) */
} le_electric_event;

/* The engine's values, derived from the controls. */
typedef struct le_electric_params {
  int32_t voices;
  float bend_range, tuning, stretch, volume, key_gain, vel_gain;
  float stiff, strength, k_key, k_vel, force_exp, log2_sr;
  float d_tone, d_amount, d_balance;
  float tone_amp, tone_damp, tine_amp, tine_bal, tine_cos, tine_sin, tine_damp, tine_exp;
  float noise_amp, noise_damp, noise_exp, noise_pitch, release;
  float om_tone, om_tine, om_noise;
  float pk_a, pk_b, pk_in, pk_out, pk_kbd;
  int32_t pk_model;
  /* the knob steps the integer-driven values were set from */
  int32_t m_balance, m_tine_bal, m_noise_pitch, m_sym, m_dist, m_kbd;
  float m_stretch, m_volume;
} le_electric_params;

typedef struct le_electric {
  int32_t sample_rate, block;
  float values[LE_ELECTRIC_PARAMS];
  uint32_t rng; /* the engine's random stream */
  float bend, mod, pressure;
  uint32_t sustain[LE_ELECTRIC_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  int32_t voice_limit;
  uint32_t stolen;
  /* the block's output and how much of it is left */
  float fifo[LE_ELECTRIC_BLOCK_MAX];
  int32_t fifo_left;
  le_electric_event queue[LE_ELECTRIC_QUEUE];
  int32_t queue_n;
  /* the MIDI cleaner and the allocator */
  uint8_t down[128], sounding[128];
  uint32_t down_origin[128];
  int32_t pedal;
  float bend_cv; /* the last bend the voices were sent */
  le_electric_slot slot[LE_ELECTRIC_VOICE_SLOTS];
  uint32_t stamp;
  /* the start counter shared with the engine's other instruments
   * (le_electric_share_clock), or NULL: `serial` */
  uint64_t serial;
  uint64_t* start_clock;
  int32_t rr, busy;
  /* the engine's values and the parts that run for the whole instrument */
  le_electric_params p;
  int32_t loaded;
  le_electric_ramp key_gain, vel_gain, volume;
  le_electric_record master;
  int32_t active_n; /* voices whose record is on */
  int32_t hold;     /* samples the master runs on after a volume change */
  int32_t can_stop;
  int32_t cut_pending; /* Segno: a cut stops the master once its fades end */
  le_electric_voice voices[LE_ELECTRIC_VOICE_SLOTS];
} le_electric;

float le_electric_default(int32_t param);
float le_electric_clamp(int32_t param, float value);
int32_t le_electric_init(le_electric* d, int32_t sample_rate);
void le_electric_set_values(le_electric* d, const float* values);
/* Seeds the device's random stream (the engine's clock-seeded one). */
void le_electric_seed(le_electric* d, uint32_t seed);
int32_t le_electric_note_on(le_electric* d, uint32_t origin, int32_t note, float velocity, int chord);
void le_electric_note_off(le_electric* d, uint32_t origin);
int32_t le_electric_sustain(le_electric* d, uint32_t origin, int on);
void le_electric_expression(le_electric* d, int32_t kind, float value);
void le_electric_release_matching(le_electric* d, uint32_t mask, uint32_t value);
int32_t le_electric_held(const le_electric* d, uint32_t origin);
void le_electric_cut(le_electric* d);
void le_electric_set_voice_limit(le_electric* d, int32_t limit);
/* The voice budget: the start number of the oldest voice playing, or
 * UINT64_MAX when none plays (le_electric_share_clock numbers them from a counter
 * shared with the engine's other instruments); le_electric_fade_oldest fades that
 * voice and returns 1, or 0 when none plays. With `released`, only a voice
 * whose key was let go (released, or held on by sustain) counts. */
void le_electric_share_clock(le_electric* d, uint64_t* clock);
uint64_t le_electric_oldest(const le_electric* d, int released);
int32_t le_electric_fade_oldest(le_electric* d, int released);
void le_electric_set_tempo(le_electric* d, float bpm);
/* The samples the block already run holds: a note reaches the voices after
 * them. */
int32_t le_electric_buffered(const le_electric* d);
void le_electric_render(le_electric* d, float* left, float* right, int32_t frames);
/* The voices sounding, or 1 while notes wait or the master still runs: 0
 * means the device can stop rendering. */
int32_t le_electric_active(const le_electric* d);
int32_t le_electric_fading(const le_electric* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_electric_voices_added(const le_electric* d, int32_t more, int32_t note, float velocity);
int32_t le_electric_voices_kept(const le_electric* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ELECTRIC_VOICE_H */
