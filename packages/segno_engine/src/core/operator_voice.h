/*
 * operator_voice.h — the Operator device: four table-lookup operators in
 * eleven phase-modulation algorithms, a filter, a shaper, an LFO and a pitch
 * envelope, with stereo output (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Operator: behavior"); this code is written from that
 * description, in a fixed operation order and precision, and its renders
 * null against Live 12.2.7's renders of the same presets.
 *
 * One le_operator per instrument slot that plays the device. Pure and
 * real-time safe like drift_voice.c: no engine types, no allocation, no
 * locks, no syscalls on the audio path. le_operator_init is the slow call
 * (the first one also builds the shared tables). A user wave's tables are
 * built by le_operator_prepare_values, on the thread that sets the values,
 * and handed to the audio thread without a lock (le_operator_apply_values
 * takes them). Everything runs per sample; modulation moves on a 16-sample
 * grid (LE_OPERATOR_TICK), Operator's modulation resolution.
 *
 * Notes follow le_synth's rules: a note belongs to an origin, a repeated
 * strike from the same origin replaces its held note, a note-off releases
 * every voice of its origin, sustain contributors hold released notes, and
 * Cut fades everything. A note takes one voice, or two with Spread.
 *
 * Single-threaded but for one handover: the audio callback calls every
 * function on a given le_operator once the engine owns it, except
 * le_operator_prepare_values, which the thread that sets the values calls.
 */
#ifndef SEGNO_OPERATOR_VOICE_H
#define SEGNO_OPERATOR_VOICE_H

#include <stdatomic.h>
#include <stdint.h>

#include "ableton_filters.h" /* le_circuit */
#include "segno_engine_api.h" /* le_operator_param, LE_OPERATOR_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_OPERATOR_OPS 4
/* 48 voices, each with its Spread partner, and room for stolen voices to
 * fade */
#define LE_OPERATOR_VOICE_SLOTS 104
#define LE_OPERATOR_TICK 16
#define LE_OPERATOR_SUSTAIN_MAX 16
#define LE_OPERATOR_HELD_MAX 16
#define LE_OPERATOR_TABLE 4096
/* A wave's tables: the full one, then band-limited copies keeping 2048,
 * 1024.. 1 harmonics, each a full 4096-sample table with a guard sample */
#define LE_OPERATOR_LEVELS 13
#define LE_OPERATOR_WAVE_FLOATS (LE_OPERATOR_LEVELS * (LE_OPERATOR_TABLE + 1))
/* An operator's user-wave fields: count, expansion, normalize and the 64
 * harmonics */
#define LE_OPERATOR_USER_FIELDS (LE_OPERATOR_OP_FIELDS - LE_OPERATOR_OP_USER_COUNT)

/* One wave: its full table and band-limited copies, and the gain the table
 * was normalised by. */
typedef struct le_operator_wave {
  const float* level[LE_OPERATOR_LEVELS]; /* [0]: the full table */
  int32_t limit[LE_OPERATOR_LEVELS];      /* highest harmonic kept */
  int32_t levels;                         /* tables in use */
  float gain;
  float freq_mult; /* 1, or 1/64 for the noises */
  int32_t white;   /* Noise White: stepped one table sample per sample */
} le_operator_wave;

/* One envelope: the shared ADSR engine. The linear and one-pole segments
 * run as y <- a + b y each sample (the operators', the LFO's); the curved
 * one (the pitch and filter envelopes) reads a shape table. */
typedef struct le_operator_env {
  int32_t state;   /* 0 attack, 1 decay, 2 loop return, 3 sustain, 4 release,
                    * 5 fast fade, 6 off */
  int32_t timer;   /* samples until the state ends, -1: none */
  int32_t since;   /* steps since the state began */
  int32_t fresh;   /* an event envelope's state set at this tick's sample, before it */
  int32_t curved;  /* the curved generator */
  int32_t early;   /* a carrier's: its release ends at -60 dB of its scale */
  float scale;     /* every level is multiplied by it */
  float y, a, b;   /* linear and one-pole */
  uint32_t cphase; /* curved: 30-bit position in the shape */
  int32_t cinc, cshape;
  double cbase, cslope, cscale;
  double repeat;   /* Beat and Sync: samples to the next retrigger, < 0 none */
  float fvel, fglob, fmod; /* the time factors: velocity, EnvTime and key, the Time route */
  float res;       /* samples a step: 1, or the modulation tick for an event envelope */
} le_operator_env;

/* One operator in a voice: the synthesis kernel's state for it. */
typedef struct le_operator_osc {
  float inc;               /* table indices per engine sample */
  float base;              /* inc per Hz: freq_mult x 4096 / engine rate */
  float ratio;             /* the ratio, or Hz in fixed mode */
  float b0, b1, b2, a1;    /* the modulation input's filter: Tone, or the feedback FIR */
  float x0, x1, x2, y;     /* its history */
  float phase;             /* table indices */
  float amp, amp_step;     /* the modulation level, ramped over a tick */
  float out;
  float gain;              /* the wave's gain, the envelope's scale with the level */
  float level;             /* Volume x velocity x key scaling */
  const float* table;
  int32_t on;
  int32_t fixed;           /* Fixed as the increment was set for */
  uint32_t wave;           /* the wave's number (le_operator.wave_serial) it was set for */
} le_operator_osc;

typedef struct le_operator_voice {
  int32_t state; /* LE_OPERATOR_VOICE_* (operator_voice.c) */
  int32_t note;
  int32_t key;    /* the key the voice's key scalings follow: kept through legato */
  uint32_t origin;
  uint64_t serial;
  int32_t side;   /* 0: both channels, 1: left only, 2: right only (Spread) */
  float velocity; /* MIDI velocity, 1..127 */
  float detune;   /* semitones: Spread's -0.1 s or +0.1 s */
  float pan;      /* the note's key and random pan, latched */
  float pan_rnd;  /* its random draw */
  int32_t glide;  /* it glides from the last note */
  int32_t wait;   /* samples before it starts: the voice it took is still fading */
  int32_t done;   /* its carriers have all ended */
  int32_t tick;   /* samples to the next modulation tick */
  int32_t aa;     /* Antialias as the operators were set up for */
  int32_t alg;    /* the algorithm the operators' filters and levels were set for */
  /* glide: the pitch in semitones, its step, the steps it takes, the
   * steps taken and the samples to the next */
  float pitch, pitch_step, glide_from;
  int32_t glide_ticks, glide_count, glide_wait;
  float hz;
  le_operator_osc osc[LE_OPERATOR_OPS];
  le_operator_env env[LE_OPERATOR_OPS];
  float bus[4];
  /* LFO */
  int32_t lfo_kind; /* 0 off, 1 table, 2 S&H, 3 noise */
  const float* lfo_table;
  float lfo_phase, lfo_inc, lfo_pb, lfo_pa, lfo_x0, lfo_x1, lfo_y; /* the table's step and one-pole */
  float sh_phase, sh_inc, sh_val;
  float nz[9]; /* b0 b1 b2 a1 a2 x1 x2 y1 y2 */
  float lfo_hz, lfo_free_hz, lfo_lp_hz;
  float lfo, lfo_a; /* this sample's output, and x amount A */
  float lfo_amount_a;
  le_operator_env lenv;
  /* pitch envelope: its ratio, and the last sample's (what the operators
   * read); its switch as the voice last took it */
  le_operator_env penv;
  float pmul, pmul_prev;
  int32_t penv_on;
  float pmul_level; /* the level / 48 */
  /* filter envelope and filter */
  le_operator_env fenv;
  float f_g, f_k, f_g_step, f_k_step;
  float f_g2, f_k2, f_g2_step, f_k2_step; /* Clean's second 24 dB section */
  float f_w[3], f_w_step[3];
  float f_s[2][3]; /* Clean: band, low, previous input, per section */
  le_circuit f_circ; /* OSR, MS2, SMP or PRD */
  int32_t f_key;        /* the circuit, type and slope f_circ is set up for */
  int32_t f_started;
  float sh_up[4][2], sh_dn[4][2], sh_last; /* the shaper's 2x: sections' (x, y), the late input */
  /* Antialias: the operators' 2x decimator */
  float dec[12];
  /* the output gains, ramped per sample */
  float gl, gr, gl_step, gr_step;
  float gl_to, gr_to; /* the tick's targets */
  int32_t out_fade;   /* the end's output fade has started */
  int32_t mods_fade;  /* the modulators' end fade has started */
  /* the modulation destinations: each one's output, and a smoothed one's
   * own value and glide (steps so far, -1 none); the sources' values
   * (velocity, key, aftertouch, bend, mod wheel, the LFO, the envelope) */
  float mod[LE_OPERATOR_DESTS], mod_cur[LE_OPERATOR_DESTS], mod_step[LE_OPERATOR_DESTS];
  int8_t mod_n[LE_OPERATOR_DESTS];
  float src[LE_OPERATOR_ROUTE_SOURCES + 2];
  float tone_in, fb_in, fixed_in; /* Tone, Feedback and Fixed as last applied */
  /* the pitch envelope's event copy, its destination B's source */
  le_operator_env aenv;
  int32_t aenv_on;
  /* the filter's inputs at the tick: the envelope's output, and the
   * LFO's and the route's one-poles (b0 x before, output) */
  float fenv_out;
  float fm_b0, fm_a1, fl_x, fl_y, fm_x, fm_y;
  /* the Filter Freq route's last value; whether a moving source drove it
   * at the last tick, and whether its one-pole still settles each tick */
  float fm_in;
  int32_t fm_moving, fm_settle;
  int32_t remod; /* a source's connection changed: the destinations are due */
  uint32_t rng;
} le_operator_voice;

typedef struct le_operator {
  int32_t sample_rate;
  uint64_t serial;
  /* the start counter shared with the engine's other instruments
   * (le_operator_share_clock), or NULL: `serial` */
  uint64_t* start_clock;
  float bpm;
  float values[LE_OPERATOR_PARAMS];
  /* instrument-wide expression: bend -1..1, modulation and pressure 0..1 */
  float bend, mod, pressure;
  uint32_t sustain[LE_OPERATOR_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  /* held keys, newest last: mono legato's source */
  int32_t held_n;
  int32_t held_note[LE_OPERATOR_HELD_MAX];
  uint32_t held_origin[LE_OPERATOR_HELD_MAX];
  float last_pitch; /* the last played note, the glide start */
  int32_t played;   /* whether a note has played since init */
  double lfo_free;  /* the free-running LFO phase (Retrigger off), cycles */
  double clock;     /* samples rendered since init */
  int32_t voice_limit;
  uint32_t stolen;
  uint32_t rng;
  /* each operator's user wave, in two sets of tables: the audio thread
   * plays `user_live`'s; the other is the handover (`user_slot`: its index,
   * | 2 once the setting thread has built a wave into it). At init set 0
   * holds a copy of the default wave (built once a process). `user_built`
   * (setting thread): the fields of the newest wave built. */
  le_operator_wave user[LE_OPERATOR_OPS][2];
  int32_t user_live[LE_OPERATOR_OPS];
  _Atomic uint32_t user_slot[LE_OPERATOR_OPS];
  float user_built[LE_OPERATOR_OPS][LE_OPERATOR_USER_FIELDS];
  /* audio thread: each operator's wave, numbered: a new number when its
   * Wave changes or its user wave is replaced */
  uint32_t wave_serial[LE_OPERATOR_OPS];
  float user_tables[LE_OPERATOR_OPS][2][LE_OPERATOR_WAVE_FLOATS];
  le_operator_voice voices[LE_OPERATOR_VOICE_SLOTS];
} le_operator;
/* The default value of each parameter (an initialised device), and its
 * range: le_operator_clamp clamps to it. */
float le_operator_default(int32_t param);
float le_operator_clamp(int32_t param, float value);

/* Prepares `d` for `sample_rate` with every parameter at its default. */
int32_t le_operator_init(le_operator* d, int32_t sample_rate);

/* The setting thread's half of a parameter change: builds the user-wave
 * tables `values` need (an operator whose user-wave fields differ from the
 * newest wave built) and hands each over; the next le_operator_apply_values
 * plays it. Call it before the values reach le_operator_apply_values. */
void le_operator_prepare_values(le_operator* d, const float* values);

/* The audio thread's half: sets every parameter (LE_OPERATOR_PARAMS values,
 * clamped), applied from the next chunk, and takes the user waves handed
 * over. Builds nothing. */
void le_operator_apply_values(le_operator* d, const float* values);

/* Both, on one thread. */
void le_operator_set_values(le_operator* d, const float* values);

/* Starts `note` at `velocity` (1..127) for `origin`. A held note of the same
 * origin is replaced first, unless `chord` (a chord's later notes share
 * their origin with the first). Returns 0, or -1 on bad arguments. */
int32_t le_operator_note_on(le_operator* d, uint32_t origin, int32_t note,
                            int32_t velocity, int chord);

/* Releases every held voice of `origin` (sustained if sustain holds). */
void le_operator_note_off(le_operator* d, uint32_t origin);

/* Adds (on) or removes (off) sustain contributor `origin`. Returns 0, or -1
 * when the table is full (counted). */
int32_t le_operator_sustain(le_operator* d, uint32_t origin, int on);

/* LE_SYNTH_BEND (-1..1), LE_SYNTH_MOD or LE_SYNTH_PRESSURE (0..1). */
void le_operator_expression(le_operator* d, int32_t kind, float value);

/* le_synth_release_matching's rule on this device. */
void le_operator_release_matching(le_operator* d, uint32_t mask,
                                  uint32_t value);

/* Whether a held voice of `origin` exists. */
int32_t le_operator_held(const le_operator* d, uint32_t origin);

/* Fades every voice out and lets go of sustain and expression. */
void le_operator_cut(le_operator* d);

/* At most `limit` sounding voices; the excess fades, oldest first. */
void le_operator_set_voice_limit(le_operator* d, int32_t limit);

/* Numbers every note start from `clock` (NULL: the device's own counter),
 * a counter shared with the engine's other instruments so their voices'
 * ages compare. le_operator_init clears it. */
void le_operator_share_clock(le_operator* d, uint64_t* clock);

/* The start number of the oldest sounding note, or UINT64_MAX when none
 * sounds; le_operator_fade_oldest fades that note (both voices of a Spread
 * pair) and returns the voices it faded, 0 when none sounds. With
 * `released`, only a released or sustained note counts. */
uint64_t le_operator_oldest(const le_operator* d, int released);
int32_t le_operator_fade_oldest(le_operator* d, int released);

/* The tempo the Sync rates and Beat/Sync loops follow (beats per minute). */
void le_operator_set_tempo(le_operator* d, float bpm);

/* Renders `frames` into `left` and `right` (overwritten). */
void le_operator_render(le_operator* d, float* left, float* right,
                        int32_t frames);

/* Sounding voices (held, released or sustained, not fading), and voices
 * still fading. */
int32_t le_operator_active(const le_operator* d);
int32_t le_operator_fading(const le_operator* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_OPERATOR_VOICE_H */
