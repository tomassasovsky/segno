/*
 * meld_voice.h — the Meld device: two engines per voice, each an oscillator
 * (meld_osc.h), a filter (meld_filter.h), an amplitude and a modulation
 * envelope and two LFOs, a modulation matrix, then the voice's drive and
 * limiter, with stereo output (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Meld: behavior"), the behavior of Live 12.2.7's Meld
 * written in Segno's words; this code is written from that description.
 * Values it leaves open are fitted against Live renders and marked "fit"
 * in meld_voice.c.
 *
 * One le_meld per instrument slot that plays the device. Pure and real-time
 * safe like operator_voice.c: no engine types, no allocation, no locks, no
 * syscalls on the audio path; le_meld_init is the slow call. A note takes
 * one voice of up to three unison copies; each copy runs both engines. The
 * modulation (the Mod envelope, the LFOs, the matrix) runs once per 16
 * samples (LE_MELD_TICK), the oscillators, filters and Amp envelopes every
 * sample.
 *
 * The voices behave as Live's Meld does (meld_voice.c): 16 slots stolen
 * oldest first with a 1 ms fade and a queue for the notes that
 * wait for it, a slot's end after 10 ms of quiet, Mono and its legato,
 * glide, the unison latch and Engine B's delay.
 *
 * Notes follow le_synth's rules: a note belongs to an origin, a repeated
 * strike from the same origin replaces its held note, a note-off releases
 * every voice of its origin, sustain contributors hold released notes, and
 * Cut fades everything.
 *
 * Single-threaded: the audio callback calls every function on a given
 * le_meld once the engine owns it.
 */
#ifndef SEGNO_MELD_VOICE_H
#define SEGNO_MELD_VOICE_H

#include <stdint.h>

#include "meld_filter.h"
#include "meld_mix.h"
#include "meld_osc.h"
#include "segno_engine_api.h" /* le_meld_param, LE_MELD_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_MELD_VOICE_SLOTS 16
#define LE_MELD_COPIES 3
#define LE_MELD_TICK 16
#define LE_MELD_SUSTAIN_MAX 16
#define LE_MELD_HELD_MAX 16
#define LE_MELD_ROUTES (LE_MELD_MOD_TARGETS * LE_MELD_MOD_SOURCES)

/* One envelope's run state: seven stages (delay, attack, decay,
 * sustain, release, the loop's tail, idle), each a ramp of x from 0 to 1
 * over a whole number of steps, the output start + delta x curve(x). */
typedef struct le_meld_env {
  int32_t stage;
  int32_t left;  /* steps left in the stage */
  float x, step; /* position and its step */
  float k, norm; /* the curve's exponent and 1 / (e^k - 1) */
  float start, delta;
  float y;       /* the output */
} le_meld_env;

/* LFO 1's generators. Live keeps one object per type, each with its own
 * state, and switches between them. */
typedef struct le_meld_lfo1_gen {
  float alt[2];                    /* Alternate: the two levels */
  int32_t bs_shape[2];             /* Basic Shapes: the two shapes mixed */
  float bs_weight[2];              /* ... and their weights */
  float bs_fold, bs_drive, bs_width;
  float eu_fill;                   /* Euclid: Macro 2 (the pulses) */
  int32_t eu_steps, eu_step, eu_rot;
  float eu_frac, eu_last;
  int32_t eu_pattern[16], eu_len, eu_dirty;
  int32_t pu_sync;                 /* Pulsate: the draws still to catch up */
  uint32_t pu_rng[2];
  float pu_step, pu_height, pu_len, pu_last, pu_chance[3];
  uint64_t pu_count;
  float ra_peak, ra_exp;           /* Ramp */
  int32_t ra_up;
  uint32_t wa_rng[2];              /* Wander */
  float wa_mix[3], wa_glide, wa_curve, wa_last, wa_from, wa_to, wa_walk;
} le_meld_lfo1_gen;

/* One of LFO 1's two transformer slots: each type's own state, as Live
 * keeps one object per type and slot. */
typedef struct le_meld_fx {
  float gain;                      /* Attenuverter */
  int32_t clip_hard;               /* Clipper */
  float clip_level, clip_inv;
  struct {
    float ctl, len, macro, cur, target, step;
    uint64_t left, total;
  } fade[2];                       /* Fade In, Fade Out */
  struct {
    float ctl, hz, cycles;
    int32_t open;
    uint64_t limit, count;
  } gate;
  struct {
    float ph, inc, rate, mult, held, last;
  } ish;                           /* Independent S&H */
  float offset;
  float quant;                     /* Quantizer's levels */
  struct {
    float cells, held, last;
  } sh;
  float uni;                       /* Unipolarizer's Morph */
  struct {
    int32_t up;
    float e;
  } skew[2];                       /* Skew Bipolar, Skew Unipolar */
  struct {
    float ctl, hz, macro, lo, hi, v;
  } slew[3];                       /* Slew Down, Up, Up & Down */
  struct {
    float time, ctl, last, env, coef;
  } trig;
  float threshold;                 /* Comparator */
  int32_t perm[4];                 /* Scrambler */
} le_meld_fx;

/* What the rate update last took: it runs when one of these changes. */
typedef struct le_meld_lfo_rate_in {
  float rate, mod;
  int32_t sync, synced, retrigger;
} le_meld_lfo_rate_in;

/* LFO 1 as Live 12.2.7's Meld runs it, on the engine control tick. The
 * generator and transformer indices are in Live's own (alphabetical)
 * order. */
typedef struct le_meld_lfo1 {
  float ctl;            /* the control rate */
  float hz, off, acc, step;
  int32_t type;         /* the generator */
  float m1, m2;
  float gen;            /* the generator's output: the "LFO 1" source */
  int32_t fx_type[2];
  float fx_macro[2];
  float fx_out[2];      /* fx_out[1] is the "LFO1 FX" source */
  le_meld_lfo1_gen g;
  le_meld_fx t[2];
  le_meld_lfo_rate_in in;
  int32_t free_run;     /* Free and not retriggered: the phase follows the song */
} le_meld_lfo1;

/* LFO 2. */
typedef struct le_meld_lfo2 {
  float ctl;
  float off, last, held, out, hz, acc, step;
  int32_t wave;
  uint32_t rng[2];
  le_meld_lfo_rate_in in;
  int32_t free_run;
} le_meld_lfo2;

typedef struct le_meld_engine {
  le_meld_osc osc;
  le_meld_filter filter;
  le_meld_env amp, mod;
  le_meld_lfo1 lfo1;
  le_meld_lfo2 lfo2;
  /* the pitch: the key (semitones) the last control tick played, and the
   * glide's ramp, one step per control tick (meld_voice.c pitch_*) */
  float pitch, glide_val, glide_to, glide_step;
  uint64_t glide_left;
  int32_t live; /* the slot has played: both engines run, B's start waits */
  int32_t gate; /* the Amp envelope's gate */
  /* the pitch object's modulation (meld_voice.c pitch_hz): the detune and
   * Pitch ratios, Pitch's semitones, Pitch Quant's semitones, the bend */
  float det_ratio, pm_st, pm_ratio, quant_st, bend;
  /* the matrix's last results for the engine's targets, still to reach
   * them when `pending` (queued like Live's parameter callbacks) */
  float msum[LE_MELD_MOD_TARGETS], mprod[LE_MELD_MOD_TARGETS];
  int32_t pending;
  /* what the oscillator and the filter were last set to */
  float osc_hz, osc_note, osc_ratio, osc_m1, osc_m2;
  int32_t osc_set;
  float flt_pos, flt_m1, flt_m2;
  int32_t flt_set;
  /* the Filter Freq target's last knob position (the matrix's sum
   * included) and the Hz it made, from the default's (20480 Hz): the voice
   * recomputes the Hz only when that position changes (meld_voice.c
   * filter_hz) */
  float ff_pos, ff_hz;
  /* the envelope times (seconds) the matrix last set */
  float amp_dx[3], mod_dx[3];
  /* each time's knob position as the voice last took it (the matrix's
   * sum included) and the seconds it made: the voice recomputes a time
   * only when that position changes (meld_voice.c env_time) */
  float amp_tpos[3], mod_tpos[3], amp_tval[3], mod_tval[3];
  float amp_sustain, mod_sustain;
  /* the tone, volume (dB), pan and Volume gain the mixer last took; the
   * mixer's setters run only when one changes, as Live's do */
  float mix_tone, mix_volume, mix_pan, mix_vmod;
  int32_t mix_set;
} le_meld_engine;

/* An event engine B plays once the copy's sample count reaches the Engine
 * B delay past `at` (meld_voice.c b_*). */
typedef struct le_meld_bev {
  int32_t kind;
  int32_t key, from; /* the key, and the glide's source when has_from */
  int32_t has_from;
  uint64_t at;
} le_meld_bev;

#define LE_MELD_BQ 32

typedef struct le_meld_copy {
  le_meld_engine e[2];
  le_meld_mix mix; /* the engines' tone, gains, their sum, drive and limiter */
  float random; /* the Random source, drawn at the note */
  float spread; /* the Spread source: the copy's position x Spread */
  float position;
  uint32_t rx, ry; /* the Random source's generator */
  /* the glide source the voice's start chose (a restart reuses it) */
  int32_t glide_from, has_glide;
  /* the mod wheel and pressure sources, 0..1, each moving linearly to a
   * new value over its smoother's length, one step per control tick */
  mm_ramp mod_wheel, pressure;
  int32_t a_trigger; /* engine A starts at the copy's next sample */
  int32_t a_start;   /* engine A's mixer start is still to come */
  int32_t tick_left; /* samples to the next control tick */
  uint64_t count;    /* samples since the note (engine B's events) */
  le_meld_bev bq[LE_MELD_BQ];
  int32_t bq_n;
} le_meld_copy;

/* One of the 16 voice slots: its unison
 * copies, the steal fade and the quiet count that ends it. */
typedef struct le_meld_voice {
  int32_t note;   /* the key it plays */
  uint32_t origin;
  float velocity; /* 0..1 */
  int32_t copies; /* latched at the voice's start */
  float gain;     /* the copies' 1/sqrt(N) */
  int32_t since;   /* samples since the note started */
  int32_t b_delay; /* samples */
  int32_t started; /* the note's first sample is still to come */
  int32_t cut;     /* le_meld_cut fades it: it holds no place in the count */
  uint64_t quiet;  /* samples at or below the silence threshold (~0: none) */
  uint64_t quiet_need, fade_len;
  float fade, fade_to, fade_step; /* the steal fade's gain and ramp */
  uint64_t fade_left;
  int64_t born;    /* d->now at the slot's first note, -1 before */
  uint64_t start;  /* the note's start number (le_meld_share_clock) */
  le_meld_copy c[LE_MELD_COPIES];
} le_meld_voice;

/* A key as the allocator keeps it. */
typedef struct le_meld_key {
  int32_t key;
  float velocity;
  uint32_t origin;
} le_meld_key;

/* One non-zero matrix amount. */
typedef struct le_meld_route {
  int16_t target, source;
  float amount;
} le_meld_route;

typedef struct le_meld {
  int32_t sample_rate;
  uint64_t now; /* samples rendered since the device was built */
  float bpm;
  /* the beat clock (meld_voice.c lfo_beats): its position, in beats, at
   * the last tempo change and `now` then */
  double beat_at;
  uint64_t beat_from;
  float values[LE_MELD_PARAMS];
  /* the Volume's last knob position and the gain it made (meld_voice.c
   * device_volume) */
  float vol_pos, vol_gain;
  /* instrument-wide pitch bend -1..1 and slide 0..1 (the mod wheel and
   * pressure reach each copy's smoothers, le_meld_copy) */
  float bend, slide;
  /* the smoothers' lengths in control ticks: 10 ms for the mod wheel,
   * 20 ms for pressure */
  int32_t mod_wheel_len, pressure_len;
  uint32_t sustain[LE_MELD_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  /* the keys le_meld_note_on started and no note-off has ended */
  le_meld_key on[LE_MELD_HELD_MAX];
  int32_t on_n;
  int32_t voice_limit;
  uint32_t stolen;
  /* the start counter shared with the engine's other instruments
   * (le_meld_share_clock), or NULL: `serial` */
  uint64_t serial;
  uint64_t* start_clock;
  /* the allocator (16 voices, the oldest stolen first): the
   * voices playing, in start order; Mono's current voice; the notes that
   * wait for a stolen voice's fade, newest first; Mono's held keys; the
   * voices the pedal holds */
  int32_t active[LE_MELD_VOICE_SLOTS];
  int32_t active_n;
  int32_t current;
  le_meld_key queue[LE_MELD_HELD_MAX];
  int32_t queue_n;
  le_meld_key stack[LE_MELD_HELD_MAX];
  int32_t stack_n;
  int32_t sustained[LE_MELD_SUSTAIN_MAX];
  int32_t sustained_n;
  float last_velocity;
  int32_t mono_poly, poly_voices; /* the voice count's settings */
  /* the glide source tracker: keys held in arrival order, the chord size
   * and its 15 ms timer; and the 16 slot numbers Spread fans notes by */
  le_meld_key glide_keys[LE_MELD_HELD_MAX];
  int32_t glide_n;
  uint64_t chord, chord_timer;
  le_meld_key number_key[LE_MELD_VOICE_SLOTS];
  uint8_t number_on[LE_MELD_VOICE_SLOTS];
  le_meld_route routes[2][LE_MELD_ROUTES];
  int32_t route_n[2];
  le_meld_voice voices[LE_MELD_VOICE_SLOTS];
  /* Noise Loop's construction fill at the device's rate, which each
   * oscillator copies into its buffers on first use */
  le_meld_nl_fill nl_fill;
  /* each oscillator's three Noise Loop buffers, last so le_meld_init can
   * leave them out of its clear: they are filled on first use */
  float loops[LE_MELD_VOICE_SLOTS][LE_MELD_COPIES][2][3][LE_MELD_LOOP_MAX];
} le_meld;

/* The default value of each parameter (an initialised device), and its
 * range: le_meld_clamp clamps to it. */
float le_meld_default(int32_t param);
float le_meld_clamp(int32_t param, float value);

/* Prepares `d` for `sample_rate` with every parameter at its default. */
int32_t le_meld_init(le_meld* d, int32_t sample_rate);

/* Sets every parameter (LE_MELD_PARAMS values, clamped), applied from the
 * next tick. */
void le_meld_set_values(le_meld* d, const float* values);

/* Starts `note` at `velocity` (1..127) for `origin`. A held note of the same
 * origin is replaced first, unless `chord`. Returns 0, or -1 on bad
 * arguments. */
int32_t le_meld_note_on(le_meld* d, uint32_t origin, int32_t note, float velocity, int chord);

/* Releases every held voice of `origin` (sustained if sustain holds). */
void le_meld_note_off(le_meld* d, uint32_t origin);

/* Adds (on) or removes (off) sustain contributor `origin`. Returns 0, or -1
 * when the table is full (counted). */
int32_t le_meld_sustain(le_meld* d, uint32_t origin, int on);

/* LE_SYNTH_BEND (-1..1), LE_SYNTH_MOD or LE_SYNTH_PRESSURE (0..1). */
void le_meld_expression(le_meld* d, int32_t kind, float value);

/* le_synth_release_matching's rule on this device. */
void le_meld_release_matching(le_meld* d, uint32_t mask, uint32_t value);

/* Whether a held voice of `origin` exists. */
int32_t le_meld_held(const le_meld* d, uint32_t origin);

/* Fades every voice out and lets go of sustain and expression. */
void le_meld_cut(le_meld* d);

/* At most `limit` sounding copies; the excess fades, oldest note first. */
void le_meld_set_voice_limit(le_meld* d, int32_t limit);

/* Numbers every note start from `clock` (NULL: the device's own counter),
 * a counter shared with the engine's other instruments so their voices'
 * ages compare. le_meld_init clears it. */
void le_meld_share_clock(le_meld* d, uint64_t* clock);

/* The start number of the oldest sounding note, or UINT64_MAX when none
 * sounds; le_meld_fade_oldest fades that note and returns the copies it
 * faded, 0 when none sounds. With `released`, only a note let go
 * (released, or held on by sustain) counts. */
uint64_t le_meld_oldest(const le_meld* d, int released);
int32_t le_meld_fade_oldest(le_meld* d, int released);

/* The tempo the Tempo rates follow (beats per minute). */
void le_meld_set_tempo(le_meld* d, float bpm);

/* A slot's state, for tests and meters. */
enum {
  LE_MELD_VOICE_FREE = 0,
  LE_MELD_VOICE_HELD,
  LE_MELD_VOICE_RELEASED,
  LE_MELD_VOICE_SUSTAINED,
  LE_MELD_VOICE_FADING
};
int32_t le_meld_voice_state(const le_meld* d, int32_t slot);

/* Renders `frames` into `left` and `right` (overwritten). */
void le_meld_render(le_meld* d, float* left, float* right, int32_t frames);

/* Sounding copies (of held, released or sustained voices, not fading), and
 * copies still fading. */
int32_t le_meld_active(const le_meld* d);
int32_t le_meld_fading(const le_meld* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_meld_voices_added(const le_meld* d, int32_t more, int32_t note, float velocity);
int32_t le_meld_voices_kept(const le_meld* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_MELD_VOICE_H */
