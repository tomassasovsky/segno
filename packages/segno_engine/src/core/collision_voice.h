/*
 * collision_voice.h — the Collision device: per voice a mallet and a noise
 * source strike two resonators (modal banks for beam, marimba, string,
 * membrane and plate; waveguides for pipe and tube), in series or in
 * parallel, with two LFOs and a modulation matrix (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Collision: behavior"), which describes Live 12.2.7's
 * Collision; this code is written from that description.
 *
 * Like Live's Collision, the device runs in blocks of 1 ms (48
 * samples at 48 kHz): render() hands out samples from the last block and
 * runs the next when it runs dry, and a note reaches the voices at the start
 * of the next block. Within a block each voice runs its parts in turn over
 * the whole block. 16 voices; the matrix, the LFOs' reads and the MIDI
 * values move once a block, the exciters and resonators every sample. The
 * output then passes through a peak limiter, as in Live, so it runs
 * limiter.n samples (1.3 ms) late and never leaves +-1.
 *
 * One le_collision per instrument slot that plays the device. Pure and
 * real-time safe like the other devices. Single-threaded.
 */
#ifndef SEGNO_COLLISION_VOICE_H
#define SEGNO_COLLISION_VOICE_H

#include <stdint.h>

#include "segno_engine_api.h" /* le_collision_param, LE_COLLISION_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_COLLISION_VOICE_SLOTS 16
#define LE_COLLISION_MODES 70
#define LE_COLLISION_GRID (LE_COLLISION_MODES * 121) /* a mode table's shape grid: 72 or 11 x 11 points a mode */
#define LE_COLLISION_LINE 2048                        /* a waveguide line */
#define LE_COLLISION_BLOCK_MAX 192                    /* the block at 192 kHz */
#define LE_COLLISION_SUSTAIN_MAX 16
#define LE_COLLISION_QUEUE 64 /* note events waiting for the next block */
#define LE_COLLISION_MATRIX_OUT 29
#define LE_COLLISION_LIMIT_MAX 256 /* the output limiter's look-ahead at 192 kHz */

/* The matrix's destinations, in Live's chooser order (1..17). */
enum {
  LE_COLLISION_D_NONE = 0,
  LE_COLLISION_D_STIFFNESS,
  LE_COLLISION_D_NOISE_FREQ,
  LE_COLLISION_D_NOISE_VOLUME,
  LE_COLLISION_D_R1_PITCH,
  LE_COLLISION_D_R1_HIT,
  LE_COLLISION_D_R1_PAN,
  LE_COLLISION_D_R1_OPENING,
  LE_COLLISION_D_R2_INPUT,
  LE_COLLISION_D_R2_PITCH,
  LE_COLLISION_D_R2_HIT,
  LE_COLLISION_D_R2_PAN,
  LE_COLLISION_D_R2_OPENING,
  LE_COLLISION_D_VOLUME,
  LE_COLLISION_D_LFO1_RATE,
  LE_COLLISION_D_LFO1_DEPTH,
  LE_COLLISION_D_LFO2_RATE,
  LE_COLLISION_D_LFO2_DEPTH,
  LE_COLLISION_D_CHOOSER /* the chooser's destinations end here */
};

/* A linear ramp: the smoothed values and gains. */
typedef struct le_collision_ramp {
  float cur, target, step;
  int32_t left, len;
} le_collision_ramp;

/* A segment envelope (the noise source's ADSR, the pitch envelope). */
typedef struct le_collision_seg {
  int32_t exp_; /* 1: an exponential segment, else linear */
  float level, time, level_vel;
} le_collision_seg;

typedef struct le_collision_env {
  float y, target, step, over, c, c1; /* level, segment target, linear step, exponential target and rates */
  int32_t left;                     /* samples left in the segment */
  int32_t linear;
  int32_t cur;                      /* segment, -1 idle */
  int32_t sustain;                  /* the sustain segment, -1 none */
  int32_t nseg;
  int32_t trig, gate, gated;        /* a strike waiting, the last gate, the gate seen high */
  le_collision_seg seg[3];
} le_collision_env;

/* A resonator's mode table, shared by the device's voices: the ratios and
 * the mode shapes sampled on their grid. */
typedef struct le_collision_table {
  int32_t type;  /* 1 beam, 2 marimba, 3 string, 4 membrane, 5 plate, 6 tube, 7 pipe */
  int32_t n, g;  /* modes, grid points an axis */
  int32_t two_d; /* membrane, plate */
  float ratio[LE_COLLISION_MODES];
  float grid[LE_COLLISION_GRID];
} le_collision_table;

/* A type's modes: their ratios, and of a membrane or plate, how many times
 * each one's shape crosses both ways. */
typedef struct le_collision_modes {
  int32_t n;      /* 0: a waveguide */
  int32_t points; /* of a shape, an axis */
  int32_t two_d;
  float ratio[LE_COLLISION_MODES];
  int32_t across[LE_COLLISION_MODES], up[LE_COLLISION_MODES];
} le_collision_modes;

typedef struct le_collision_res {
  /* the modal bank */
  int32_t used;    /* modes in use */
  float tuned;     /* the pitch the coefficients were set at */
  int32_t grid_left, pick_left; /* samples to the next 200-sample retune and 20-sample listening update */
  int32_t gate_low, in6_low, trig_high; /* the inputs at the last sample */
  int32_t dirty, exc_dirty;     /* coefficients and excitation weights to recompute */
  int32_t pend_grid, pend_strike, listen_dirty; /* a table setup waiting for the retune or the strike; a listening move */
  float chi, mat;               /* inharmonicity and material, as last struck */
  float gain[LE_COLLISION_MODES], a1[LE_COLLISION_MODES], a2[LE_COLLISION_MODES];
  float exc[LE_COLLISION_MODES], pl[LE_COLLISION_MODES], pr[LE_COLLISION_MODES];
  float s1[LE_COLLISION_MODES], s2[LE_COLLISION_MODES], om[LE_COLLISION_MODES];
  int32_t bleed;
  float b1, b2, bgain, ba1, ba2;
  float ratio_last;
  le_collision_ramp listen[2];
  /* the waveguide */
  float fw[LE_COLLISION_LINE], bw[LE_COLLISION_LINE];
  uint32_t fw_w, fw_r, bw_w, bw_r;
  float ft[5], bt[5];  /* the 5-tap reads' windows */
  float lc[5];         /* their Lagrange weights */
  float rb0, rb1, ra1; /* the far end's reflection */
  float rx1, ry1;
  float hp1;           /* the input high-pass's state */
  float hp_a, hp_b;    /* its coefficients */
  float loss, gain_wg, radius;
  int32_t wg_left, retune, open_end;
  float out_l[LE_COLLISION_BLOCK_MAX], out_r[LE_COLLISION_BLOCK_MAX];
} le_collision_res;

typedef struct le_collision_lfo {
  float ph, inc, rnd, rnd_prev;
  int32_t gate_high;
  le_collision_ramp depth;
  float out[LE_COLLISION_BLOCK_MAX];
} le_collision_lfo;

typedef struct le_collision_voice {
  /* the activity record */
  int32_t active, countdown;
  float level;
  /* MidiToCv */
  int32_t note, held, trig, last_trig, has_note;
  float vel;
  float gate_cv, trig_cv;
  int32_t ev_on; /* a note on reached it this block */
  float dest[LE_COLLISION_MATRIX_OUT];
  le_collision_lfo lfo[2];
  /* the mallet */
  float m_b0, m_b1, m_b2, m_a1, m_a2, m_v1, m_v2;
  float n_b0, n_b1, n_b2, n_a1, n_a2, n_v1, n_v2;
  int32_t m_latched;
  float m_w, m_colour;
  /* the noise source */
  float nfa[2][6]; /* the biquads' b0 b1 b2 a0 a1 a2 */
  float nx[2][4];  /* their x1 x2 y1 y2 */
  int32_t n_left;
  float n_g;
  le_collision_ramp n_vol;
  le_collision_env nenv;
  /* the pitch modules */
  le_collision_env penv[2];
  le_collision_res r[2];
  /* the amps */
  le_collision_ramp amp[2][2];
  float amp_in3[2]; /* the pan route they last saw */
  /* the mixer and resonator 2's input */
  float mix_g, in2_g;
  int32_t mix_first, in2_first;
  float out_l[LE_COLLISION_BLOCK_MAX], out_r[LE_COLLISION_BLOCK_MAX]; /* the voice's last block */
  /* Segno: an output fade when the engine ends the voice */
  int32_t fade_left;
} le_collision_voice;

/* The allocator's slots. */
typedef struct le_collision_slot {
  int32_t held, sustained, note;
  uint32_t origin, stamp;
  uint64_t start; /* the note's start number (le_collision_share_clock) */
} le_collision_slot;

typedef struct le_collision_event {
  int32_t kind; /* 0 note off, 1 note on, 2 pedal */
  uint32_t origin;
  int32_t note, vel;
  uint64_t start; /* a note on's start number (le_collision_share_clock) */
} le_collision_event;

/* The output limiter: as in Live, the output is held to full scale by a
 * linked, look-ahead peak limiter whose release follows the gain. */
typedef struct le_collision_limiter {
  int32_t n;          /* the look-ahead: the output runs this many samples late */
  int32_t idle;       /* samples run on silence since the voices last ran */
  float fast, slow;   /* the release coefficients, 5 ms and 250 ms */
  float g;            /* the gain before smoothing */
  float avg_scale;    /* 1 / avg_len */
  int32_t avg_len;    /* each moving average's length, n/2 + 1 */
  int32_t avg_at[2];
  double avg_sum[2];
  float avg[2][LE_COLLISION_LIMIT_MAX / 2 + 1];
  /* the window's peak: a queue of falling peaks with their times */
  float peak[LE_COLLISION_LIMIT_MAX];
  uint32_t peak_t[LE_COLLISION_LIMIT_MAX];
  int32_t peak_head, peak_n;
  uint32_t clock;
  float line[2][LE_COLLISION_LIMIT_MAX + 1]; /* the delayed output */
  int32_t line_at;
} le_collision_limiter;

void le_collision_limiter_reset(le_collision_limiter* m, int32_t sample_rate);
/* A frame through it, in place, `n` frames late. */
void le_collision_limiter_tick(le_collision_limiter* m, float* l, float* r);

/* The modes of a type (le_collision_table's numbers) at a quality 0..3. */
void le_collision_choose(le_collision_modes* t, int32_t type, int32_t quality, float aspect);

typedef struct le_collision {
  int32_t sample_rate, block;
  float values[LE_COLLISION_PARAMS];
  uint32_t rng; /* the random stream */
  float bpm;
  float bend, mod, pressure, slide;
  uint32_t sustain[LE_COLLISION_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  int32_t voice_limit;
  uint32_t stolen;
  /* the block's output and how much of it is left */
  float fifo_l[LE_COLLISION_BLOCK_MAX], fifo_r[LE_COLLISION_BLOCK_MAX];
  int32_t fifo_left;
  le_collision_event queue[LE_COLLISION_QUEUE];
  int32_t queue_n;
  uint32_t woke; /* Segno: the voices a full queue's events woke before the block */
  /* the MIDI cleaner and the allocator */
  uint8_t down[128], sounding[128];
  uint32_t down_origin[128];
  int32_t pedal;
  le_collision_slot slot[LE_COLLISION_VOICE_SLOTS];
  uint32_t stamp;
  /* the start counter shared with the engine's other instruments
   * (le_collision_share_clock), or NULL: `serial` */
  uint64_t serial;
  uint64_t* start_clock;
  int32_t rr, busy, mono_cur;
  int32_t release_all; /* the number of voices changed: let go of every note */
  int32_t mono_active[16], mono_note[16];
  int32_t mono_vel;
  int32_t can_stop;
  int32_t fifo_faded; /* Segno: a fade the engine asked for ended in the block in the FIFO */
  /* the module parameters (stage() sets them from values) */
  float p[96];
  float cell[8][LE_COLLISION_MATRIX_OUT]; /* the matrix: source row, destination column */
  le_collision_table table[2];
  le_collision_ramp volume;
  int32_t configured;
  float lfo_offset[2];        /* the LFO offsets the voices' phases were last moved by */
  float table_key[2][3];      /* type, quality and ratio each table was built from */
  le_collision_voice voices[LE_COLLISION_VOICE_SLOTS];
  le_collision_limiter limiter;
} le_collision;

float le_collision_default(int32_t param);
float le_collision_clamp(int32_t param, float value);
int32_t le_collision_init(le_collision* d, int32_t sample_rate);
void le_collision_set_values(le_collision* d, const float* values);
/* Seeds the device's random stream (Live seeds it from the clock). */
void le_collision_seed(le_collision* d, uint32_t seed);
int32_t le_collision_note_on(le_collision* d, uint32_t origin, int32_t note, float velocity, int chord);
void le_collision_note_off(le_collision* d, uint32_t origin);
int32_t le_collision_sustain(le_collision* d, uint32_t origin, int on);
void le_collision_expression(le_collision* d, int32_t kind, float value);
void le_collision_release_matching(le_collision* d, uint32_t mask, uint32_t value);
int32_t le_collision_held(const le_collision* d, uint32_t origin);
void le_collision_cut(le_collision* d);
void le_collision_set_voice_limit(le_collision* d, int32_t limit);
/* The voice budget: the start number of the oldest voice playing, or
 * UINT64_MAX when none plays (le_collision_share_clock numbers them from a counter
 * shared with the engine's other instruments); le_collision_fade_oldest fades that
 * voice and returns 1, or 0 when none plays. With `released`, only a voice
 * whose key was let go (released, or held on by sustain) counts. */
void le_collision_share_clock(le_collision* d, uint64_t* clock);
uint64_t le_collision_oldest(const le_collision* d, int released);
int32_t le_collision_fade_oldest(le_collision* d, int released);
void le_collision_set_tempo(le_collision* d, float bpm);
/* The samples the block already run holds: a note reaches the voices after
 * them. The output runs limiter.n samples behind the voices. */
int32_t le_collision_buffered(const le_collision* d);
void le_collision_render(le_collision* d, float* left, float* right, int32_t frames);
/* The voices sounding, or 1 while notes wait, the last block still
 * sounded or the limiter still runs on after the voices: 0 means the device
 * can stop rendering. */
int32_t le_collision_active(const le_collision* d);
int32_t le_collision_fading(const le_collision* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_collision_voices_added(const le_collision* d, int32_t more, int32_t note, float velocity);
int32_t le_collision_voices_kept(const le_collision* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_COLLISION_VOICE_H */
