/*
 * tension_voice.h — the Tension device: Live 12.2.7's Tension, reimplemented
 * from what its engine does (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Tension: behavior"); this code follows it. Live's
 * engine is a modular patch of 32 voices: per voice a MIDI-to-CV stage, the
 * keyboard, unison detune, a pitch handler that holds the string at the
 * struck pitch, glide, vibrato, the string (a two-rail waveguide with its
 * exciter, damper and finger), a pitch shifter for pitches above the
 * struck one, the filter with its envelope and LFO, and an amp; then the
 * voices' sum through the body and its soundboard. The device runs in
 * blocks of 1 ms, as the engine does: notes, pitch and every control input
 * take effect at a block's first sample, so a note arriving between two
 * render calls starts at the next block.
 *
 * One le_tension per instrument slot that plays the device. Real-time safe:
 * no allocation, no locks, no syscalls on the audio path. Single-threaded.
 */
#ifndef SEGNO_TENSION_VOICE_H
#define SEGNO_TENSION_VOICE_H

#include <stdint.h>

#include "segno_engine_api.h" /* le_tension_param, LE_TENSION_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_TENSION_VOICE_SLOTS 32 /* the engine's voices, whatever the Voices setting */
#define LE_TENSION_BLOCK_MAX 512  /* the longest block (1 ms at 512 kHz) */
#define LE_TENSION_EVENTS 64      /* a voice's queued note events */
#define LE_TENSION_INPUT 256      /* events from the keys waiting for the next block */
#define LE_TENSION_FADE_BLOCKS 3  /* Segno's fade of a voice or a cut, in blocks (3 ms) */
#define LE_TENSION_HELD_MAX 128   /* the keys tracked by origin */
#define LE_TENSION_SUSTAIN_MAX 16
#define LE_TENSION_RAIL 2048   /* a string rail */
#define LE_TENSION_SHIFT 8192  /* the pitch shifter's history */
#define LE_TENSION_BOARD 32768 /* a soundboard line */
#define LE_TENSION_LINKS 130   /* the values Live's parameter list sends */

/* A linear ramp toward a target in a fixed number of steps. */
typedef struct le_tension_ramp {
  float cur, tgt, step;
  int32_t cnt, len;
} le_tension_ramp;

/* A knob as the engine's parameter holds it: its 0..127 step and value. */
typedef struct le_tension_knob {
  float m, v;
} le_tension_knob;

/* A note event in a voice's queue: `at` samples into the block. */
typedef struct le_tension_ev {
  int32_t at;
  uint8_t kind; /* tension_voice.c's EV_* */
  uint8_t note, value, flags;
  float x;
} le_tension_ev;

typedef struct le_tension_queue {
  le_tension_ev ev[LE_TENSION_EVENTS];
  int32_t n;
} le_tension_queue;

/* The string's parameters, which every voice's string holds alike. */
typedef struct le_tension_string_par {
  le_tension_knob decay, ratio, decay_kbd, cutoff, cutoff_kbd, inharm;
  float decay_kbd_sign, cutoff_kbd_sign;
  int32_t type, exc_on; /* engine type: 0 impulse, 1 plectrum, 2 hammer, 3 bouncing, 4 bow */
  le_tension_knob h_mass, h_stiff, h_vel, h_damp;
  le_tension_knob d_mass, d_mass_kbd, d_stiff, d_stiff_kbd, d_vel, d_vel_kbd, d_damp;
  float d_mass_sign, d_stiff_sign, d_vel_sign;
  int32_t damper_on, gated;
  le_tension_knob p_vel, p_prot, p_stiff, p_damp;
  le_tension_knob b_force, b_vel, b_vc;
  int32_t term_on;
  le_tension_knob f_mass, f_mass_kbd, f_mass_vel, f_stiff, a_stiff;
  float f_mass_kbd_sign, f_mass_vel_sign;
  le_tension_knob e_pos, e_kbd, e_vel, dp_pos, dp_kbd, dp_vel, pk_pos;
  float e_kbd_sign, e_vel_sign, dp_kbd_sign, dp_vel_sign;
  int32_t e_abs, dp_abs, pickup_on;
  le_tension_knob x_kbd, x_vel, s_kbd, s_vel, v_kbd, v_vel;
  float x_kbd_sign, x_vel_sign, s_kbd_sign, s_vel_sign, v_kbd_sign, v_vel_sign;
} le_tension_string_par;

/* A string's state (in double, as the engine's). */
typedef struct le_tension_string {
  double a[LE_TENSION_RAIL], b[LE_TENSION_RAIL]; /* the rails: A bridge to nut, B back */
  int32_t len, eoff;
  uint32_t w, nut, rd, ea, eb, da, db, pa, pb;
  float g, g_t, g_s;
  int32_t g_n;
  double c1, c2, c3, c4, c5; /* rail B's fractional read */
  double ap_x, ap_y, lp, lp_b, lp_a, tune;
  double hp_x, hp_y, hp_k, hp_c;
  double X, S, V;
  double yp, ysp, cfp, slope_p;       /* the plectrum */
  double yh, vh, felth, ysh, slope_h; /* the hammer */
  double bow_f;                       /* the bow's force */
  int32_t damp_act;                   /* the damper */
  double yd, vd, feltd, ysd, kd, md, rdmp, slope_d;
  int32_t term_act; /* the finger on the fret */
  double t_q1, t_q2, t_fall, c_11, c_12, c_21, c_22, kf, mf, ka, g_f;
  int32_t gate, retrig, dirty;
} le_tension_string;

/* The engine's segment envelope (Analog's). */
typedef struct le_tension_seg {
  int32_t curve;
  float level, time, vel_level, vel_time;
  uint8_t skip;
} le_tension_seg;

typedef struct le_tension_env {
  int32_t on, loop, free_run, legato, lin[4];
  float attack, decay, sustain, sustain_time, release, amp_mod, attack_mod;
  le_tension_seg seg[5];
  float y, t, target, inc, ovr, cm1, c;
  int32_t count, linear, cur, loop_start, loop_end;
  uint8_t declick, prev_gate, was_active, pending, force, free_flag;
  float vel_l, vel_t;
} le_tension_env;

typedef struct le_tension_lfo {
  int32_t on, wave, steps, pw_m;
  float rate, delay, fade;
  float u, w, kr, kf, c;
  float phase, inc, rnd, gl_cur, gl_tgt, gl_step, offset, clk_lvl, iclk;
  int32_t spp, npulse, gl_cnt, gate_hi, clk_edge;
  uint32_t lcg;
  int32_t df_state, df_fcnt, df_dlen, df_dcnt;
  float df_val, df_tgt, df_step, df_fade_old;
  uint8_t df_prev;
} le_tension_lfo;

/* One 2-pole section's coefficients and state. */
typedef struct le_tension_pole {
  float a00, a01, a10, a11, b0, b1, c0, c1, d;
  float x0, x1;
} le_tension_pole;

typedef struct le_tension_filter {
  int32_t on, type, resp;
  le_tension_ramp cutoff, res, kbd_cut, env_cut, kbd_q, env_q, lfo_cut, lfo_q;
  float g, g_tgt, g_step;
  int32_t g_cnt, fade_len, is_on, fading, reset_state, reset_fade;
  le_tension_pole st[3];
  float gain[3], gain_step[3];
  int32_t formant_first;
  float hp_s;
} le_tension_filter;

typedef struct le_tension_amp {
  int32_t tick, n;
  le_tension_ramp lvl, gl;
} le_tension_amp;

typedef struct le_tension_voice {
  /* midi to cv */
  le_tension_queue q;
  int32_t note, held, prev_trig;
  float vel_cv, bend, pressure;
  float gate, trig, vel, pitch_nb, pitch_b; /* this block's */
  /* the keyboard, unison detune, the pitch handler */
  float kerr;
  uint8_t kprev;
  float det_factor, dmod, dmod_m, key; /* key: unison detune's output */
  float ph_p0, ph_w, ph_w_tgt, ph_step, ph_out1, ph_out2;
  int32_t ph_cnt, ph_len, ph_prev, ph_reset;
  /* glide and vibrato */
  float pg_y, pg_x, pg_d, pg_a, pg_am1;
  int32_t pg_cnt;
  int32_t vib_stage, vib_cnt;
  float vib_e, vib_tgt, vib_step, vib_ph, vib_rf, vib_prev;
  /* the voice's record: activity and the level follower */
  uint8_t active, was_active;
  int32_t pending, countdown;
  /* Segno's voice budget: a fade's samples of gain left (of
   * LE_TENSION_FADE_BLOCKS blocks) and its direction: -1 out, +1 back in
   * after a new note, 0 none */
  int32_t fade_left, fade_dir;
  float follow;
  /* the modules */
  le_tension_string s;
  float sh_buf[LE_TENSION_SHIFT];
  int32_t sh_w;
  float sh_d;
  le_tension_lfo lfo;
  le_tension_env fenv;
  le_tension_filter filt;
  le_tension_amp amp;
  float mm[25]; /* the modulation matrix's outputs this block */
  /* the connections, which hold their last block between blocks */
  float glide_out[LE_TENSION_BLOCK_MAX], vib_out[LE_TENSION_BLOCK_MAX];
  float str_out[LE_TENSION_BLOCK_MAX], mix_out[LE_TENSION_BLOCK_MAX];
  float lfo_out[LE_TENSION_BLOCK_MAX], env_out[LE_TENSION_BLOCK_MAX];
  float filt_out[LE_TENSION_BLOCK_MAX], amp_out[LE_TENSION_BLOCK_MAX];
} le_tension_voice;

/* The controls every voice's copy of a module holds alike. */
typedef struct le_tension_ctl {
  int32_t oct, semi;
  float fine, stretch, error;
  int32_t vib_on;
  float vib_rate, vib_fade, vib_fade_m, vib_amount, vib_amount_m, vib_error, vib_delay, vib_wheel, vib_wheel_m;
  /* the knobs behind those values: fine, stretch, error; the vibrato's
   * rate, fade, amount, error, delay and wheel; the LFO's rate, delay and
   * fade; the filter envelope's attack, decay, sustain, release, attack <
   * velocity and velocity */
  le_tension_knob k_fine, k_stretch, k_error, k_vib[6], k_lfo[3], k_env[6];
  int32_t glide_on, glide_prop_cst, glide_legato;
  float glide_t;
  float mm_amt[2][12]; /* pressure's and slide's amount per destination */
} le_tension_ctl;

/* The soundboard: four lines, each a Schroeder all-pass, a delay, a low
 * cut and an absorbing low-pass, fed back. */
typedef struct le_tension_board {
  float line[4][LE_TENSION_BOARD];
  int32_t len[4], ap[4];
  uint32_t w[4], r[4], p;
  float g[4], b[4], a[4], h[4], prev[4], f[4], a_lc;
  le_tension_knob size, decay, low, high, diff, mix;
  float F;
  int32_t type;
  le_tension_ramp dry, wet;
} le_tension_board;

/* The keys held, by origin, as the engine reports them. */
typedef struct le_tension_key {
  uint32_t origin;
  int32_t note;
} le_tension_key;

typedef struct le_tension {
  int32_t sample_rate, block;
  float values[LE_TENSION_PARAMS];
  float live[LE_TENSION_LINKS]; /* the values as Live's parameter list sends them */
  int32_t loaded;
  uint32_t stolen;
  float bpm;
  uint32_t rng; /* the engine's random stream (the C library's, seeded) */
  le_tension_ctl ctl;
  le_tension_string_par sp;
  /* the keys in flight to the next block */
  le_tension_ev input[LE_TENSION_INPUT];
  int32_t input_n, event_at, ev_at;
  le_tension_key keys[LE_TENSION_HELD_MAX];
  int32_t keys_n;
  uint32_t sustain[LE_TENSION_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  int32_t voice_limit;
  /* the key cleaner */
  uint8_t c_held[128], c_sounding[128], c_sustain;
  /* the voice allocator */
  uint8_t s_on[128], s_sus[128];
  uint32_t s_stamp[128], stamp;
  int32_t s_note[128], busy, a_poly, notes_off;
  uint8_t m_active[16];
  int32_t m_note[16], m_cur, m_count, m_vel, m_priority;
  le_tension_queue slot_q[LE_TENSION_VOICE_SLOTS];
  /* the unison orchestration */
  float o_poly, o_unison, o_detune, o_delay;
  int32_t o_dirty, groups, copies, u_copies, u_flush;
  int32_t u_active[LE_TENSION_VOICE_SLOTS], u_note[LE_TENSION_VOICE_SLOTS];
  /* the filter's amounts as magnitude and sign: key, LFO, envelope to
   * cutoff, then to Q */
  float f_mag[6], f_sign[6];
  le_tension_knob a_cut, a_q; /* the filter adapter's own knobs for cutoff and Q */
  /* the device's controls */
  float bend_range, note_bend, cc1, slide;
  int32_t count, rr;
  /* each voice's start number, and the counter shared with the engine's
   * other instruments (le_tension_share_clock), or NULL: `serial` */
  uint64_t v_start[LE_TENSION_VOICE_SLOTS];
  uint64_t serial;
  uint64_t* start_clock;
  /* the transport clock */
  float clk_cnt, clk_lvl;
  /* the body and the soundboard */
  le_tension_knob body_level;
  int32_t body_preset;
  le_tension_ramp body_g;
  le_tension_board board;
  /* Segno: a follower on the body's output, for when the device may stop */
  float tail_env;
  int32_t tail_count, tail_active;
  /* the output */
  float blk_l[LE_TENSION_BLOCK_MAX], blk_r[LE_TENSION_BLOCK_MAX];
  int32_t avail, rd;
  le_tension_voice voices[LE_TENSION_VOICE_SLOTS];
  /* a cut's fade (Segno's): the samples rendered ahead and
   * LE_TENSION_FADE_BLOCKS more blocks, ramped to 0, played after the cut */
  float cut_l[(LE_TENSION_FADE_BLOCKS + 1) * LE_TENSION_BLOCK_MAX];
  float cut_r[(LE_TENSION_FADE_BLOCKS + 1) * LE_TENSION_BLOCK_MAX];
  int32_t cut_n, cut_rd, cut_voices;
} le_tension;

float le_tension_default(int32_t param);
float le_tension_clamp(int32_t param, float value);
int32_t le_tension_init(le_tension* d, int32_t sample_rate);
/* Seeds the device's random stream (Keyboard Error, Vibrato Error), as the
 * C library's srand() seeds rand(). le_tension_init seeds it with 1; the
 * engine does not reseed it, so every instance draws the same values. */
void le_tension_seed(le_tension* d, uint32_t seed);
void le_tension_set_values(le_tension* d, const float* values);
/* A key struck by `origin`. Without `chord`, the keys the origin holds are
 * let go first; with it, the origin holds this key too, as the engine
 * sends a chord's notes. le_tension_note_off lets go every key the origin
 * holds. */
int32_t le_tension_note_on(le_tension* d, uint32_t origin, int32_t note, float velocity, int chord);
void le_tension_note_off(le_tension* d, uint32_t origin);
int32_t le_tension_sustain(le_tension* d, uint32_t origin, int on);
void le_tension_expression(le_tension* d, int32_t kind, float value);
void le_tension_release_matching(le_tension* d, uint32_t mask, uint32_t value);
int32_t le_tension_held(const le_tension* d, uint32_t origin);
/* Every voice out (Segno's: Live has no cut). The samples rendered ahead
 * and LE_TENSION_FADE_BLOCKS more blocks fade to 0 and play over the next
 * render calls (le_tension_fading counts them); the voices and the body
 * stop at once, so the next note starts on a clean block. */
void le_tension_cut(le_tension* d);
/* Caps the notes the allocator plays and the unison copies of each, and
 * fades the voices over the limit. */
void le_tension_set_voice_limit(le_tension* d, int32_t limit);
/* The voice budget: the start number of the oldest voice playing and not
 * fading, or UINT64_MAX when none plays (le_tension_share_clock numbers
 * them from a counter shared with the engine's other instruments; a new
 * note on a voice numbers it again); le_tension_fade_oldest fades that
 * voice's note with its unison copies over LE_TENSION_FADE_BLOCKS blocks
 * and returns how many voices that was. With `released`, only a note let
 * go (released, or held on by the sustain pedal) counts. */
void le_tension_share_clock(le_tension* d, uint64_t* clock);
uint64_t le_tension_oldest(const le_tension* d, int released);
int32_t le_tension_fade_oldest(le_tension* d, int released);
void le_tension_set_tempo(le_tension* d, float bpm);
void le_tension_render(le_tension* d, float* left, float* right, int32_t frames);
/* The voices playing and not fading, or 1 while a note waits or the body
 * still rings. */
int32_t le_tension_active(const le_tension* d);
/* The voices fading out, and while a cut's fade plays, the voices it cut. */
int32_t le_tension_fading(const le_tension* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_tension_voices_added(const le_tension* d, int32_t more, int32_t note, float velocity);
int32_t le_tension_voices_kept(const le_tension* d);
/* The samples rendered ahead and not yet delivered (0 at a block's edge). */
int32_t le_tension_buffered(const le_tension* d);
/* The samples into the next block that the following notes fall (0 by
 * default; a host with sample-exact events places them so; only a
 * delayed unison copy's start hears it). */
void le_tension_set_event_offset(le_tension* d, int32_t offset);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_TENSION_VOICE_H */
