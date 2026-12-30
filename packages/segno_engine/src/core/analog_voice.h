/*
 * analog_voice.h — the Analog device: Live 12.2.7's Analog, reimplemented
 * from what its engine does (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Analog: behavior"); this code follows it. Live's
 * engine is a modular patch: per voice a MIDI-to-CV stage, the keyboard, glide,
 * vibrato, two LFOs and their router, a noise source, two oscillators, two
 * filters with drive, four envelopes and two amplifiers, mixed into a
 * stereo pair. The device runs 32 voices in blocks of 1 ms, as the engine
 * does: notes, pitch and every control input take effect at a block's
 * first sample, so a note arriving between two render calls starts at the
 * next block.
 *
 * One le_analog per instrument slot that plays the device. Real-time safe:
 * no allocation, no locks, no syscalls on the audio path. Single-threaded.
 */
#ifndef SEGNO_ANALOG_VOICE_H
#define SEGNO_ANALOG_VOICE_H

#include <stdint.h>

#include "segno_engine_api.h" /* le_analog_param, LE_ANALOG_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_ANALOG_VOICES 32     /* the engine's voices, whatever the Voices setting */
#define LE_ANALOG_BLOCK_MAX 512 /* the longest block (1 ms at 512 kHz) */
#define LE_ANALOG_EVENTS 64     /* a voice's queued note events */
#define LE_ANALOG_INPUT 256     /* events from the keys waiting for the next block */
#define LE_ANALOG_HELD_MAX 128  /* the keys tracked by origin */
#define LE_ANALOG_SUSTAIN_MAX 16
#define LE_ANALOG_RING 16       /* an oscillator's band-limited impulses */
#define LE_ANALOG_BLIT 833      /* the band-limited impulse's table */
#define LE_ANALOG_FADE_BLOCKS 3 /* a faded voice's fade, in blocks (3 ms) */

/* A linear ramp toward a target in a fixed number of steps. */
typedef struct le_analog_ramp {
  float cur, tgt, step;
  int32_t cnt, len;
} le_analog_ramp;

/* A note event in a voice's queue: `at` samples into the block. */
typedef struct le_analog_ev {
  int32_t at;
  uint8_t kind; /* analog_voice.c's EV_* */
  uint8_t note, value, flags;
  float x;
} le_analog_ev;

typedef struct le_analog_queue {
  le_analog_ev ev[LE_ANALOG_EVENTS];
  int32_t n;
} le_analog_queue;

/* One impulse of an oscillator's ring. */
typedef struct le_analog_imp {
  float a, b, amp, elapsed, frac;
  int32_t idx;
  uint8_t active;
  int32_t type;
} le_analog_imp;

typedef struct le_analog_osc {
  int32_t wave, oct, semi, sync, on;
  float det, k1, k2, kpw, sign_lfo, sign_pw, sign_env;
  float sub, ratio_m, env_depth, env_time;
  int32_t depth_on;
  le_analog_ramp p0, per, pw, width, pm, rr;
  float env, env_inc;
  int32_t env_n, latch, tick;
  float slope, p, integ, phase, phase2, last_sub, m_time;
  le_analog_imp ring[LE_ANALOG_RING];
  int32_t cur;
} le_analog_osc;

/* A source's level and its split between the two filters. */
typedef struct le_analog_route {
  le_analog_ramp level, balance, ga, gb;
  int32_t tick;
} le_analog_route;

/* One 2-pole section's coefficients and state. */
typedef struct le_analog_pole {
  float a00, a01, a10, a11, b0, b1, c0, c1, d;
  float x0, x1;
} le_analog_pole;

typedef struct le_analog_filter {
  int32_t on, type, resp, drive, slave;
  float slave_ratio;
  le_analog_ramp cutoff, res, kbd_cut, env_cut, kbd_q, env_q, lfo_cut, lfo_q;
  float g, g_tgt, g_step;
  int32_t g_cnt, fade_len, is_on, fading, reset_state, reset_fade;
  le_analog_pole st[3];
  float base[LE_ANALOG_BLOCK_MAX], e[LE_ANALOG_BLOCK_MAX]; /* per sub-block, for a follower */
  float gain[3], gain_step[3];                            /* the formant bands' levels */
  int32_t formant_first;
  float hp_s;
} le_analog_filter;

typedef struct le_analog_seg {
  int32_t curve;
  float level, time, vel_level, vel_time;
  uint8_t skip;
} le_analog_seg;

typedef struct le_analog_env {
  int32_t on, loop, free_run, legato, lin[4];
  float attack, decay, sustain, sustain_time, release, amp_mod, attack_mod;
  le_analog_seg seg[5];
  float y, t, target, inc, ovr, cm1, c;
  int32_t count, linear, cur, loop_start, loop_end;
  uint8_t declick, prev_gate, was_active, pending, force, free_flag;
  float vel_l, vel_t;
} le_analog_env;

typedef struct le_analog_lfo {
  int32_t on, wave, steps, reset_on_gate, pw_m;
  float rate, phase_knob, phase_last, delay, fade;
  float u, w, kr, kf, c;
  float phase, inc, rnd, gl_cur, gl_tgt, gl_step, offset, clk_lvl, iclk;
  int32_t spp, npulse, gl_cnt, gate_hi, resync, clk_edge, copy_pending, master_set;
  uint32_t lcg;
  float snap_phase, snap_clk_lvl, snap_iclk;
  int32_t snap_npulse, snap_clk_edge, snap_spp;
  /* the delay and fade-in */
  int32_t df_state, df_fcnt, df_dlen, df_dcnt;
  float df_val, df_tgt, df_step, df_fade_old;
  uint8_t df_prev;
} le_analog_lfo;

typedef struct le_analog_amp {
  int32_t on, tick;
  float level, kbd, pan, kbd_pan, env_pan;
  int32_t kbd_inv, kbd_pan_inv, env_pan_inv;
  le_analog_ramp lvl, pn, gl, gr;
  float last_g, last_p;
  int32_t n;
} le_analog_amp;

typedef struct le_analog_voice {
  /* midi to cv */
  le_analog_queue q;
  int32_t note, held, prev_trig;
  float vel_cv, bend, pressure;
  /* the keyboard, unison detune, glide, vibrato */
  float kerr;
  uint8_t kprev;
  float det_factor, dmod, dmod_m;
  float pg_y, pg_x, pg_d, pg_a, pg_am1;
  int32_t pg_cnt;
  int32_t vib_stage, vib_cnt;
  float vib_e, vib_tgt, vib_step, vib_ph, vib_rf, vib_prev;
  /* the voice's record */
  uint8_t active, was_active;
  int32_t idle, pending;
  /* Segno's voice budget: a fade's samples of gain left (of
   * LE_ANALOG_FADE_BLOCKS blocks) and its direction: -1 out, +1 back in
   * after a new note, 0 none */
  int32_t fade_left, fade_dir;
  /* the modules */
  le_analog_lfo lfo[2];
  le_analog_osc osc[2];
  le_analog_route route[2], noise_route;
  float noise_y, noise_a, noise_b;
  le_analog_ramp noise_cut;
  int32_t noise_tick;
  le_analog_filter filt[2];
  le_analog_ramp link;
  le_analog_env fenv[2], aenv[2];
  le_analog_amp amp[2];
  uint32_t rng;
} le_analog_voice;

/* The controls every voice's copy of a module holds alike. */
typedef struct le_analog_ctl {
  int32_t oct, semi;
  float fine, stretch, error;
  int32_t vib_on;
  float vib_rate, vib_fade, vib_fade_m, vib_amount, vib_amount_m, vib_error, vib_delay, vib_wheel, vib_wheel_m;
  int32_t glide_on, glide_prop_cst, glide_legato;
  float glide_t;
  int32_t noise_on;
  float lfo_amt[2][6]; /* the router's: pitch, pw, cutoff, Q, volume, pan */
  float mm_amt[2][46]; /* pressure's and slide's amount per destination */
} le_analog_ctl;

/* A block's working buffers. */
typedef struct le_analog_bufs {
  float pitch[LE_ANALOG_BLOCK_MAX], key[LE_ANALOG_BLOCK_MAX];
  float lfo[2][LE_ANALOG_BLOCK_MAX], rt[12][LE_ANALOG_BLOCK_MAX];
  float noise[LE_ANALOG_BLOCK_MAX], nr[2][LE_ANALOG_BLOCK_MAX];
  float osc[LE_ANALOG_BLOCK_MAX], route[2][2][LE_ANALOG_BLOCK_MAX];
  float pre[LE_ANALOG_BLOCK_MAX], fenv[LE_ANALOG_BLOCK_MAX], filt[2][LE_ANALOG_BLOCK_MAX];
  float link[LE_ANALOG_BLOCK_MAX], aenv[LE_ANALOG_BLOCK_MAX], l[LE_ANALOG_BLOCK_MAX], r[LE_ANALOG_BLOCK_MAX];
} le_analog_bufs;

/* The keys held, by origin, as the engine reports them. */
typedef struct le_analog_key {
  uint32_t origin;
  int32_t note;
} le_analog_key;

typedef struct le_analog {
  int32_t sample_rate, block;
  float values[LE_ANALOG_PARAMS];
  float live[203]; /* the values in the form the engine takes them */
  int32_t loaded;
  int32_t reload;  /* the second pass of a load, after the saved state */
  int32_t restart; /* a cut came and no voice started since: the next
                    * values load a new instance */
  uint32_t stolen;
  float bpm;
  le_analog_ctl ctl;
  /* the keys in flight to the next block */
  le_analog_ev input[LE_ANALOG_INPUT];
  int32_t input_n, event_at, ev_at;
  le_analog_key keys[LE_ANALOG_HELD_MAX];
  int32_t keys_n;
  uint32_t sustain[LE_ANALOG_SUSTAIN_MAX];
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
  int32_t m_sound; /* the note the stack has sounding on voice 0, or -1 */
  le_analog_queue slot_q[LE_ANALOG_VOICES];
  /* the unison orchestration */
  float o_poly, o_unison, o_detune, o_delay;
  int32_t o_dirty, groups, copies, u_copies, u_flush;
  int32_t u_active[LE_ANALOG_VOICES], u_note[LE_ANALOG_VOICES];
  /* the filter and router amounts as magnitude and sign */
  float lfo_mag[2][6], f_mag[2][4], f_sign[2][4];
  int32_t lfo_inv[2][6], lfo_resync_all[2];
  /* the shared filter envelopes (poly, legato) */
  le_analog_env shared[2];
  float shared_env[2][LE_ANALOG_BLOCK_MAX], shared_acc[2];
  int32_t shared_on[2];
  /* the device's controls */
  float bend_range, note_bend, cc1, slide;
  int32_t count, rr;
  /* each voice's start number, and the counter shared with the engine's
   * other instruments (le_analog_share_clock), or NULL: `serial` */
  uint64_t v_start[LE_ANALOG_VOICES];
  uint64_t serial;
  uint64_t* start_clock;
  int32_t can_stop;
  /* the transport clock */
  float clk_cnt, clk_lvl;
  /* the output */
  le_analog_ramp vol[2];
  float tail_env;
  int32_t tail_count, tail_active;
  float out_l[LE_ANALOG_BLOCK_MAX], out_r[LE_ANALOG_BLOCK_MAX];
  float blk_l[LE_ANALOG_BLOCK_MAX], blk_r[LE_ANALOG_BLOCK_MAX];
  int32_t avail, rd;
  uint32_t rng;
  le_analog_bufs bufs;
  le_analog_voice voices[LE_ANALOG_VOICES];
  float blit[LE_ANALOG_BLIT];
  /* a cut's fade (Segno's): the samples rendered ahead and
   * LE_ANALOG_FADE_BLOCKS more blocks, ramped to 0, played after the cut.
   * Last, so a restart keeps it */
  float cut_l[(LE_ANALOG_FADE_BLOCKS + 1) * LE_ANALOG_BLOCK_MAX];
  float cut_r[(LE_ANALOG_FADE_BLOCKS + 1) * LE_ANALOG_BLOCK_MAX];
  int32_t cut_n, cut_rd, cut_voices;
} le_analog;

float le_analog_default(int32_t param);
float le_analog_clamp(int32_t param, float value);
int32_t le_analog_init(le_analog* d, int32_t sample_rate);
/* Sets every parameter. The first values after le_analog_init, or after a
 * cut with no voice started since, load as a preset into a new instance
 * (the engine assigns a device to a slot with a cut and its values; keys,
 * pedal and events that came between are kept); later ones change what
 * differs. */
void le_analog_set_values(le_analog* d, const float* values);
int32_t le_analog_note_on(le_analog* d, uint32_t origin, int32_t note, float velocity, int chord);
void le_analog_note_off(le_analog* d, uint32_t origin);
int32_t le_analog_sustain(le_analog* d, uint32_t origin, int on);
void le_analog_expression(le_analog* d, int32_t kind, float value);
void le_analog_release_matching(le_analog* d, uint32_t mask, uint32_t value);
int32_t le_analog_held(const le_analog* d, uint32_t origin);
void le_analog_cut(le_analog* d);
void le_analog_set_voice_limit(le_analog* d, int32_t limit);
/* The voice budget: the start number of the oldest voice playing and not
 * fading, or UINT64_MAX when none plays (le_analog_share_clock numbers them
 * from a counter shared with the engine's other instruments; a new note on
 * a voice numbers it again); le_analog_fade_oldest fades that voice's note
 * with its unison copies over LE_ANALOG_FADE_BLOCKS blocks and returns how
 * many voices that was. With `released`, only a note let go (released, or
 * held on by the sustain pedal) counts. A voice limit caps the notes the
 * allocator plays and the unison copies of each, and fades the voices over
 * it. */
void le_analog_share_clock(le_analog* d, uint64_t* clock);
uint64_t le_analog_oldest(const le_analog* d, int released);
int32_t le_analog_fade_oldest(le_analog* d, int released);
void le_analog_set_tempo(le_analog* d, float bpm);
void le_analog_render(le_analog* d, float* left, float* right, int32_t frames);
int32_t le_analog_active(const le_analog* d);
int32_t le_analog_fading(const le_analog* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_analog_voices_added(const le_analog* d, int32_t more, int32_t note, float velocity);
int32_t le_analog_voices_kept(const le_analog* d);
/* The samples rendered ahead and not yet delivered (0 at a block's edge). */
int32_t le_analog_buffered(const le_analog* d);
/* 1 when the last block found every voice idle (Live stops rendering the
 * device then). */
int32_t le_analog_can_stop(const le_analog* d);
/* The samples into the next block that the following notes fall (0 by
 * default; a host with sample-exact events places them so; only a
 * delayed unison copy's start hears it). */
void le_analog_set_event_offset(le_analog* d, int32_t offset);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ANALOG_VOICE_H */
