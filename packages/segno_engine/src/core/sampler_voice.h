/*
 * sampler_voice.h — the sample player (SEG-109): Simpler's Classic and
 * One-Shot modes, which also plays Sampler's zones. A note plays
 * every zone whose key and velocity ranges hold it, each through a reader
 * (none, linear, cubic or band-limited interpolation) at the note's rate,
 * with Simpler's start, length and sustain loop, then a filter (Clean or one of the analog
 * circuits), an amp envelope (or the one-shot fades), volume and pan. A
 * warped zone follows the song's tempo instead (sampler_warp.h). A
 * filter envelope, a pitch envelope and an LFO move pitch, cutoff, volume
 * and pan at the modulation rate (every 1 to 128 samples). The envelopes
 * and the Clean filter are Operator's (ableton_env.h), the circuits are
 * ableton_filters.h's.
 *
 * Real-time safe like the other devices but for one handover: the samples
 * (le_sampler_begin_samples, _add_sample, _commit_samples) are copied and
 * allocated on the thread that sets them, and the audio thread takes a
 * committed set at its next render. The audio thread never frees: a set
 * it let go is handed back and freed by the setter's next call (or
 * le_sampler_free_samples).
 */
#ifndef SEGNO_SAMPLER_VOICE_H
#define SEGNO_SAMPLER_VOICE_H

#include <stdatomic.h>
#include <stdint.h>

#include "ableton_env.h"     /* le_env */
#include "ableton_filters.h" /* le_circuit */
#include "sampler_warp.h"
#include "segno_engine_api.h" /* le_sampler_param, LE_SAMPLER_PARAMS */

#ifdef __cplusplus
extern "C" {
#endif

/* 32 notes, each with its Spread partner, and room for stolen voices to
 * fade; a note playing several zones takes a voice for each. */
#define LE_SMP_VOICE_SLOTS 96
#define LE_SMP_SUSTAIN_MAX 16
#define LE_SMP_HELD_MAX 128
/* notes waiting for a voice another note gives up */
#define LE_SMP_QUEUE_MAX 32
/* zero frames kept before and after each channel's samples, so the
 * interpolators read past the ends */
#define LE_SMP_PAD 4

/* One zone: its settings and its sample, channel by channel. */
typedef struct le_smp_zone {
  float z[LE_SAMPLER_ZONE_SETTINGS];
  int32_t frames, channels;
  int32_t is16;      /* 16-bit samples: `i16`, else `f32` */
  double rate;       /* the sample's rate, Hz */
  const int16_t* i16[2]; /* frame 0 of each channel (the right = the left when mono) */
  const float* f32[2];
  /* the sample's transient markers (frames, ascending), which Snap moves
   * the start, the end and the loop's start to */
  const int32_t* marks;
  int32_t mark_n;
  le_smp_warp warp;
  void* samples;     /* the allocation the channels live in, or NULL when they
                      * are those of an earlier zone of the set */
  void* mem;         /* the allocation the markers and warp live in */
} le_smp_zone;

typedef struct le_smp_set {
  int32_t count;
  le_smp_zone zones[LE_SAMPLER_ZONES_MAX];
} le_smp_set;

/* A sample reader: its 32.32 position (frames) and its gain. */
typedef struct le_smp_reader {
  int64_t pos;
  float gain;
} le_smp_reader;

/* The LFO, per voice: each channel's phase (0..512) and smoother. */
typedef struct le_smp_lfo {
  double phase[2], inc[2];
  float x[2], y[2]; /* the smoother's last input and output */
  float out[2];     /* this tick's value */
  float held[2];    /* S&H */
  float b0, a1;
  float att, att_step;
  int32_t att_left;
} le_smp_lfo;

/* The filter on one channel: Clean's two sections or a circuit. */
typedef struct le_smp_filter {
  float s[2][3];
  le_circuit circ;
} le_smp_filter;

/* One-Shot's fades. */
typedef struct le_smp_oneshot {
  int32_t state; /* 0 silent, 1 fade in, 2 hold, 3 fade out, 4 steal */
  int32_t left;  /* samples to the state's end */
  int32_t timer; /* samples to the timed fade-out, or -1 */
  int32_t fade_out; /* the fade-out's length in samples */
  double v, inc;
} le_smp_oneshot;

/* A note waiting for a voice: it starts once a stolen voice has faded. */
typedef struct le_smp_queued {
  uint32_t origin;
  int32_t note;
  float velocity;
  int32_t zones;    /* the voices it needs: one for each zone */
  int32_t glide;    /* glides from `from` */
  float from;
  int32_t released; /* let go while it waited */
} le_smp_queued;

/* A glide in steps of 32 samples (the glide of Simpler's Glide and
 * Portamento, for a voice and for the key the next glide starts from). */
typedef struct le_smp_glide {
  float key, target, step;
  int32_t count, ticks; /* steps taken, and the steps before it lands */
  int32_t wait;         /* samples to the next step; 0 when still */
} le_smp_glide;

typedef struct le_smp_voice {
  int32_t state; /* sampler_voice.c's VOICE_* */
  int32_t note;  /* the note it started with: key tracking follows it */
  int32_t key;   /* the key it plays now, Portamento's moves included */
  uint32_t origin;
  uint64_t serial;
  int32_t side;    /* 0 both channels, 1 left only, 2 right only (Spread) */
  float velocity;
  float spread;    /* semitones */
  float pan_rnd;
  const le_smp_zone* zone;
  /* pitch: the glided key (glide.key), and the rate the readers step at */
  le_smp_glide glide;
  double ratio;
  double warp_ratio; /* the same to more places, for a warped note */
  /* a loop's own detune, which multiplies the rate while the loop plays;
   * left at the release, it holds until the reader passes detune_end */
  double loop_detune;
  int64_t detune_end;
  int32_t detune_held;
  int64_t inc;
  /* the best interpolation's kernel for the rate sinc_inc */
  int64_t sinc_inc;
  int32_t sinc_half; /* taps on each side of the middle one */
  double sinc_gain, sinc_step, sinc_window_step;
  int32_t reverse;   /* the main reader's direction now: 1 backward */
  int32_t backward;  /* the sample's own direction: 1 played backward */
  /* the readers: the main one, and the one a loop's crossfade fades out,
   * with its own direction (a back-and-forth loop turns the main one) */
  le_smp_reader rd, tail;
  int32_t tail_reverse;
  int32_t xfade_left;
  /* a warped zone's player, which reads instead of rd and tail, and the
   * loop crossfade its last pass gave up */
  int32_t warped;
  le_smp_stretch stretch;
  double warp_fade;
  int64_t xfade_end; /* where the reader fading in reaches full level */
  float xfade_ga, xfade_gb, xfade_ka, xfade_kb; /* the two readers' gains and steps */
  /* the region: the loop playing (32.32 frames: where the pass ends, the
   * loop's length, its crossfade), or where the sample stops and its fade */
  int32_t loop;
  int64_t wrap_at, wrap_by;
  /* a back-and-forth loop; leave_turning: released, it leaves the loop at
   * its next turn forward */
  int32_t bounce, leave_turning;
  double loop_fade; /* frames */
  /* the sustain loop (frames), and whether the release loop plays now */
  double sl_start, sl_end, sl_fade;
  int32_t sl_mode, in_release;
  int64_t stop_at, end_at;
  int32_t stop_fade; /* 1: at stop_at the envelope's steal fade starts, the voice ends at end_at */
  int32_t release_leaves; /* 1: the release leaves the loop and plays to the end */
  /* the release loop (frames, its end the region's), and its mode: 1
   * forward, 2 back and forth (0 none), which takes over from the sustain
   * loop at its next wrap or turn after the release (release_next) */
  double rl_start, rl_end, rl_fade;
  int32_t rl_mode, release_next;
  /* the zone's gains (its volume, its pan, the 16-bit scale) and its key
   * and velocity crossfade */
  float zl, zr, zone_xf;
  /* modulation */
  int32_t tick;
  le_env amp, fenv, penv;
  float fenv_out, penv_out;
  le_smp_oneshot one;
  le_smp_lfo lfo;
  /* LFO 2 and LFO 3, and the amounts their connections A and B pass on
   * (the targets that modulate them), per channel, as of the last step */
  le_smp_lfo aux[2];
  float aux_amount[2][2][2];
  /* the filter: Clean's coefficients and their ramps, per channel */
  float f_g[2], f_k[2], f_k2[2], f_w[2][3];
  float f_dg[2], f_dk[2], f_dk2[2], f_dw[2][3];
  int32_t f_key, f_started;
  le_smp_filter flt[2];
  /* the auxiliary envelope, a modulation source */
  le_env aux_env;
  float aux_env_out;
  /* the oscillator: its envelope, its phase and step per channel, its
   * volume's modulation (ramped), the velocity's gain, and the frames one
   * unit of frequency modulation moves the reader by */
  le_env osc_env;
  float osc_ph[2], osc_inc[2];
  float osc_vm[2], osc_dvm[2];
  float osc_vel, fm_k;
  /* the shaper: its dry, wet and drive levels per channel and their ramps,
   * and the filter's last output when the shaper follows the filter */
  float sh[3][2], sh_d[3][2];
  float sh_z[2];
  /* the output gains, ramped */
  float gl, gr, dgl, dgr;
  /* render bookkeeping: drawn this block, and the sample it starts at */
  int32_t drawn, from;
} le_smp_voice;

typedef struct le_sampler {
  int32_t sample_rate;
  float bpm;
  float values[LE_SAMPLER_PARAMS];
  float bend, mod_wheel, pressure, slide;
  uint32_t sustain[LE_SMP_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t sustain_refused;
  /* the notes held, in the order pressed */
  int32_t held_n;
  uint32_t held_origin[LE_SMP_HELD_MAX];
  int32_t held_note[LE_SMP_HELD_MAX];
  le_smp_queued queue[LE_SMP_QUEUE_MAX];
  int32_t queue_n;
  int32_t freed_at_end; /* a slot freed on the last block's last sample */
  int32_t voice_limit;
  uint32_t stolen;
  uint32_t rng;
  uint64_t serial;
  uint64_t* start_clock;
  double lfo_free;    /* the free-running LFO's phase, cycles */
  double aux_free[2]; /* LFO 2's and LFO 3's */
  double clock;    /* samples rendered */
  le_smp_glide gkey; /* the key a Glide starts from: the last note's, gliding */
  le_smp_voice voices[LE_SMP_VOICE_SLOTS];
  /* ---- the samples: kept across inits (the first init needs them zeroed,
   * as le_rt_alloc gives them) ---- */
  le_smp_set* live;               /* audio thread: the set notes play */
  le_smp_set* old;                /* audio thread: the set fading voices still read */
  _Atomic(le_smp_set*) pending;   /* setter -> audio: committed, not taken */
  _Atomic(le_smp_set*) retired;   /* audio -> setter: let go, to free */
  le_smp_set* building;           /* setter: begun, not committed */
} le_sampler;

float le_sampler_default(int32_t param);
float le_sampler_clamp(int32_t param, float value);
/* Resets everything but the samples. */
int32_t le_sampler_init(le_sampler* d, int32_t sample_rate);
void le_sampler_set_values(le_sampler* d, const float* values);

/* The setter's calls (le_engine_begin_instrument_samples & co.): 0, or -1
 * on bad arguments, -2 out of memory. */
int32_t le_sampler_begin_samples(le_sampler* d);
int32_t le_sampler_add_sample(le_sampler* d, const float* zone, const int16_t* int16,
                              const float* float32, int32_t frames, int32_t channels,
                              double sample_rate, const int32_t* markers, int32_t marker_count,
                              const le_sampler_warp* warp);
/* Adds a zone that plays the sample of the zone added as number `of` (from 0). */
int32_t le_sampler_share_sample(le_sampler* d, const float* zone, int32_t of,
                                const int32_t* markers, int32_t marker_count,
                                const le_sampler_warp* warp);
int32_t le_sampler_commit_samples(le_sampler* d);
/* The setter, now and then: frees a set that the audio thread let go. */
void le_sampler_collect(le_sampler* d);
/* The audio thread's half, which a render or a note does too: for an instance
 * that plays nothing, so that it lets its samples go. */
void le_sampler_take_samples(le_sampler* d);
/* Frees every set, with no audio thread running (the engine's teardown). */
void le_sampler_free_samples(le_sampler* d);

int32_t le_sampler_note_on(le_sampler* d, uint32_t origin, int32_t note, float velocity,
                           int chord);
void le_sampler_note_off(le_sampler* d, uint32_t origin);
int32_t le_sampler_sustain(le_sampler* d, uint32_t origin, int on);
void le_sampler_expression(le_sampler* d, int32_t kind, float value);
void le_sampler_release_matching(le_sampler* d, uint32_t mask, uint32_t value);
int32_t le_sampler_held(const le_sampler* d, uint32_t origin);
void le_sampler_cut(le_sampler* d);
void le_sampler_set_voice_limit(le_sampler* d, int32_t limit);
void le_sampler_share_clock(le_sampler* d, uint64_t* clock);
uint64_t le_sampler_oldest(const le_sampler* d, int released);
int32_t le_sampler_fade_oldest(le_sampler* d, int released);
void le_sampler_set_tempo(le_sampler* d, float bpm);
void le_sampler_render(le_sampler* d, float* left, float* right, int32_t frames);
int32_t le_sampler_active(const le_sampler* d);
int32_t le_sampler_fading(const le_sampler* d);
/* instrument_devices.h: the voices `note` adds, and those that play on. */
int32_t le_sampler_voices_added(const le_sampler* d, int32_t more, int32_t note, float velocity);
int32_t le_sampler_voices_kept(const le_sampler* d);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_SAMPLER_VOICE_H */
