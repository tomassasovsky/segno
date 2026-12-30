/*
 * wavetable_voice.h — the Wavetable device (SEG-109): two wavetable
 * oscillators with unison and an effect each, a sub oscillator, two filters
 * routed serial, parallel or split, three envelopes, two LFOs and a matrix of
 * 13 sources into 52 targets, eight voices. The behavior doc's "Wavetable:
 * behavior" section says what each part does and where it was checked.
 *
 * The oscillators read wavetables the app hands over apart from the values
 * (le_wavetable_prepare_table): frames of 1024 samples, kept as their
 * spectra, built on the thread that sets them and taken up by the audio
 * thread at its next block.
 */
#ifndef SEGNO_WAVETABLE_VOICE_H
#define SEGNO_WAVETABLE_VOICE_H

#include <stdatomic.h>
#include <stdint.h>

#include "ableton_filters.h" /* le_circuit */
#include "segno_engine_api.h" /* le_wavetable_param, LE_WT_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_WT_VOICE_SLOTS 8
#define LE_WT_UNISON_MAX 8
#define LE_WT_FRAME LE_WAVETABLE_FRAME
#define LE_WT_BINS (LE_WT_FRAME / 2 + 1)
#define LE_WT_FRAMES_MAX LE_WAVETABLE_FRAMES_MAX
#define LE_WT_BLOCK 32 /* the control block: matrix sources move per block */
#define LE_WT_SUSTAIN_MAX 16
#define LE_WT_HELD_MAX 16

/* One oscillator's wavetable: each frame's half spectrum, bin k's real part
 * at [2k] and its imaginary part at [2k + 1]. */
typedef struct le_wt_table {
  int32_t frames;
  float spec[LE_WT_FRAMES_MAX][2 * LE_WT_BINS];
} le_wt_table;

/* An envelope (the same core as Meld's): seven stages, each a curved ramp
 * from `start` by `delta`. */
typedef struct le_wt_env {
  int32_t stage, left;
  float x, step, k, norm, start, delta, y;
} le_wt_env;

typedef struct le_wt_lfo {
  float phase, last_phase; /* the phase, and the one the last sample read */
  float held;              /* the sample-and-hold value */
  float out_b, out_u;      /* the matrix's bipolar and unipolar values */
  float fade, fade_to, fade_step;
  int32_t fade_left;
  uint32_t rng[2];
  /* what stands until a value or the matrix moves it */
  float sum, step;        /* the rate's part from the matrix, and a sample's turn */
  float shaping, bend[2]; /* and its curve's two numbers */
  int32_t fresh;          /* they stand for the values of now */
} le_wt_lfo;

/* One unison voice of an oscillator: its phase and step, its pan gains, and
 * the wave it reads: two lanes it crossfades between as frames are rebuilt. */
typedef struct le_wt_uvoice {
  double phase;
  double inc;                /* a sample */
  float ratio, gl, gr;
  float pos;              /* the frame position this voice's lanes were built at */
  float wave[LE_WT_FRAME][2];
  float x, x_to, x_step;  /* the lanes' crossfade */
  int32_t x_left;
  int32_t lane;           /* the lane the next build writes */
  int32_t built;
  int32_t harmonics;      /* the harmonic limit its lanes were built with */
} le_wt_uvoice;

typedef struct le_wt_osc {
  float hz, note_cache;
  int32_t count;          /* unison voices sounding */
  int32_t rebuild_left, rebuild_slot, rebuild_period;
  int32_t harmonics;
  le_wt_uvoice u[LE_WT_UNISON_MAX];
  /* the Classic effect's phase distortion and sync, the FM's modulator */
  double fm_phase;
  /* what stands until a value moves */
  float spread;       /* the unison amount the voices are laid out for; < 0: none */
  int32_t moved;      /* hz has moved since their steps were worked out */
  float share;        /* 1 / sqrt(count) */
  float panned, m[4]; /* the pan its gains stand for, and those */
} le_wt_osc;

typedef struct le_wt_sub {
  double phase;
  float hz, note_cache, w1, h1;
} le_wt_sub;

/* A filter: the Clean state-variable filter on both channels, or a circuit
 * per channel. */
typedef struct le_wt_filter {
  int32_t key; /* type, circuit and slope it was built for; 0: not yet */
  double s[2][2][2]; /* Clean: [stage][channel] band, low */
  double g, k[2], h[2]; /* and its coefficients, k and h a stage */
  double w[3];
  float add[4];         /* the matrix's part they stand for */
  int32_t fresh;        /* and the values of now */
  float place;          /* the frequency's, on its knob */
  le_circuit circ[2];
} le_wt_filter;

/* What a matrix target took this block: the sum of amount x bipolar source
 * and the product of the unipolar terms. */
typedef struct le_wt_mod {
  float add[LE_WT_MOD_TARGETS], mul[LE_WT_MOD_TARGETS];
} le_wt_mod;

typedef struct le_wt_voice {
  int32_t state; /* 0 free, 1 held, 2 released, 3 sustained */
  int32_t note;
  uint32_t origin;
  uint64_t start;
  float velocity, random;
  float pitch, glide_from, glide_step; /* the glide, in semitones */
  int32_t glide_left;
  int32_t block_left;
  le_wt_env env[3];
  le_wt_lfo lfo[2];
  le_wt_mod mod;
  uint32_t rev;  /* the values what it keeps stands for */
  int32_t clear; /* the targets no cell moves are to be cleared */
  le_wt_osc osc[2];
  le_wt_sub sub;
  le_wt_filter filter[2];
  /* Segno: a fade when a voice is stolen or the engine ends it */
  float fade, fade_step;
  int32_t fade_left;
} le_wt_voice;

typedef struct le_wt_key {
  int32_t key;
  float velocity;
  uint32_t origin;
} le_wt_key;

/* The matrix's cells that do anything, target by target: worked out when a
 * value changes, as a voice goes through them every sample. */
typedef struct le_wt_cells {
  int32_t targets;
  struct {
    int32_t target, end; /* its cells end before `end` */
  } of[LE_WT_MOD_TARGETS];
  struct {
    float amount, over; /* the amount, and its part above 0 */
    int32_t source;
  } at[LE_WT_MOD_TARGETS * LE_WT_MOD_SOURCES];
  int32_t uses; /* a bit for each source */
} le_wt_cells;

typedef struct le_wavetable {
  int32_t sample_rate;
  float bpm;
  float values[LE_WT_PARAMS];
  float bend, mod_wheel, pressure, slide;
  uint32_t rng;
  uint32_t sustain[LE_WT_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  le_wt_key held[LE_WT_HELD_MAX]; /* Mono's keys, newest last */
  int32_t held_n;
  int32_t voice_limit;
  uint32_t stolen;
  uint64_t serial;
  uint64_t* start_clock;
  uint64_t clock; /* samples rendered: the free-running LFOs' time */
  float last_note; /* the glide's source */
  int32_t has_last;
  uint32_t rev; /* counts the changes of `values` and `bpm` */
  le_wt_cells cells;
  float sub_g, sub_c; /* the sub oscillator's high-pass */
  le_wt_voice voices[LE_WT_VOICE_SLOTS];
  /* the wavetables: two sets an oscillator, the live one and the one the
   * setter builds (le_wavetable_prepare_table) */
  int32_t live[2]; /* the audio thread's copy of handover's live bit */
  /* bit 0: the live set; bit 1: the other set is built and not taken */
  _Atomic uint32_t handover[2];
  le_wt_table tables[2][2];
} le_wavetable;

float le_wavetable_default(int32_t param);
float le_wavetable_clamp(int32_t param, float value);
/* Resets everything but the wavetables, which stay across inits: the first
 * init needs `d` zeroed (as le_rt_alloc gives it). */
int32_t le_wavetable_init(le_wavetable* d, int32_t sample_rate);
void le_wavetable_set_values(le_wavetable* d, const float* values);
/* Builds oscillator `osc`'s wavetable from `frames` frames of 1024 samples
 * (`samples`, frame after frame) into the set the audio thread is not
 * reading, and hands it over. Off the audio thread. 0 frames: back to the
 * built-in table (a sine, a triangle, a saw and a square). */
int32_t le_wavetable_prepare_table(le_wavetable* d, int32_t osc, const float* samples,
                                   int32_t frames);
int32_t le_wavetable_note_on(le_wavetable* d, uint32_t origin, int32_t note, float velocity,
                             int chord);
void le_wavetable_note_off(le_wavetable* d, uint32_t origin);
int32_t le_wavetable_sustain(le_wavetable* d, uint32_t origin, int on);
void le_wavetable_expression(le_wavetable* d, int32_t kind, float value);
void le_wavetable_release_matching(le_wavetable* d, uint32_t mask, uint32_t value);
int32_t le_wavetable_held(const le_wavetable* d, uint32_t origin);
void le_wavetable_cut(le_wavetable* d);
void le_wavetable_set_voice_limit(le_wavetable* d, int32_t limit);
void le_wavetable_share_clock(le_wavetable* d, uint64_t* clock);
uint64_t le_wavetable_oldest(const le_wavetable* d, int released);
int32_t le_wavetable_fade_oldest(le_wavetable* d, int released);
void le_wavetable_set_tempo(le_wavetable* d, float bpm);
void le_wavetable_render(le_wavetable* d, float* left, float* right, int32_t frames);
int32_t le_wavetable_active(const le_wavetable* d);
int32_t le_wavetable_fading(const le_wavetable* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_wavetable_voices_added(const le_wavetable* d, int32_t more, int32_t note, float velocity);
int32_t le_wavetable_voices_kept(const le_wavetable* d);

#ifdef LE_NATIVE_TESTS
extern int le_wavetable_test_no_copy;        /* 1: every voice builds its own wave */
extern _Atomic int le_wavetable_test_copies; /* waves copied from a sibling */
#endif

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_WAVETABLE_VOICE_H */
