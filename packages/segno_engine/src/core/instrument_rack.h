/*
 * instrument_rack.h — a rack of instruments side by side (SEG-109,
 * LE_INST_DEVICE_RACK): chains, each an instrument with its own effects,
 * that play the notes in their zones; pads, which answer one key each; and
 * return chains the others send to. A chain's instrument may be a rack.
 *
 * To its slot a rack is a device like the others, so it takes the slot's
 * notes, pedals and voice limit; it gives each chain's instrument its own.
 * What it holds is built whole off the audio thread
 * (le_rack_begin .. le_rack_commit), and the audio thread takes it at its
 * next block. What it lets go fades out and goes back on a list the next
 * call from the other side frees.
 */
#ifndef SEGNO_INSTRUMENT_RACK_H
#define SEGNO_INSTRUMENT_RACK_H

#include <stdatomic.h>
#include <stdint.h>

#include "instrument_cost.h"
#include "instrument_devices.h"
#include "instrument_fx.h"
#include "instrument_note_timed.h"
#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct le_rack_set le_rack_set;

#define LE_RACK_SUSTAIN_MAX 16

/* What a round of chains that play apart takes beside them: the wake, the
 * claims, and the workers' late start. The app charges a round of effects the
 * same, measured on the console with two workers (kFxHandoffUs). */
#define LE_RACK_HANDOFF_NS 5184

/* Calls job(arg, k) for each k under `jobs`, in any order and on any threads,
 * and returns once all are done. */
typedef void (*le_rack_run)(void* ctx, void (*job)(void* arg, uint32_t k), void* arg,
                            uint32_t jobs);
#ifdef LE_NATIVE_TESTS
/* Plays the engine's rounds of chains instead of the workers, `ctx` the engine;
 * for a test's clock. */
extern le_rack_run le_test_rack_run;
#endif

/* The voices the limiter of the notes counts on each chain that can play
 * apart (le_rack_round_ns). */
enum {
  LE_RACK_KEPT = 1,   /* what plays, as le_rack_voices_kept counts */
  LE_RACK_FADING = 2, /* and le_rack_fading */
  LE_RACK_NOTE = 4,   /* what the note last counted adds */
  LE_RACK_LAST = 8,   /* what the last note that started added */
  LE_RACK_LINE = 16,  /* what the notes that wait will add */
  LE_RACK_VOICES = 5,
};

typedef struct le_rack {
  int32_t sample_rate;
  /* setting thread */
  le_rack_set* building;
  _Atomic(le_rack_set*) pending; /* setting -> audio: to take */
  _Atomic(le_rack_set*) retired; /* audio -> setting: a list, to free */
  /* audio thread */
  le_rack_set* live;
  le_rack_set* leaving; /* a list, each fading out */
  uint64_t* clock;      /* the engine's count of note starts */
  int32_t voice_limit;
  float tempo;          /* 0: none yet */
  le_voice_timer* timer; /* NULL: its voices are not timed */
  le_rack_run run; /* NULL: every chain plays on the thread that renders */
  void* run_ctx;
  int32_t threads; /* that `run` plays them on, this one too */
  /* How much longer than planned a round of chains kept this thread, as the
   * others came late or did other work, ns: in the last blocks, and the most
   * of it, which is forgotten with time. */
  le_cost waits;
  float late;
  le_note_time time;    /* where the note effects are in the song */
  /* the pedals, which a set taken later starts with */
  float expression[3];
  uint32_t sustain[LE_RACK_SUSTAIN_MAX];
  int32_t sustain_n;
  uint32_t stolen;      /* by the sets let go */
} le_rack;

/* ---- the setting thread ---- */

/* Starts a new set, dropping one begun and not committed. All return LE_OK,
 * LE_ERR_INVALID or LE_ERR_CAPACITY, and le_rack_add_chain a chain's number;
 * a call that fails leaves the set as it was. */
int32_t le_rack_begin(le_rack* r);
int32_t le_rack_add_chain(le_rack* r, const le_inst_chain* chain, const float* values);
int32_t le_rack_set_effects(le_rack* r, int32_t chain, const int32_t* effects, int32_t count,
                            const float* values, const le_inst_fx_sound* sounds);
/* The instance of `device` chain `chain` of the set being built plays, or
 * NULL: its samples and tables are handed to it as to a slot's. */
int32_t le_rack_set_note_effects(le_rack* r, int32_t chain, const int32_t* effects,
                                 int32_t count, const float* values);
void* le_rack_chain_device(le_rack* r, int32_t chain, int32_t device);
/* The audio thread takes the set at its next block; one with no chains plays
 * nothing. */
int32_t le_rack_commit(le_rack* r);
/* Frees the sets the audio thread has let go. */
void le_rack_collect(le_rack* r);

/* No callback running: frees everything it holds. */
void le_rack_free_sets(le_rack* r);

/* ---- the device's functions (instrument_devices.c) ---- */

float le_rack_default(int32_t p);
float le_rack_clamp(int32_t p, float v);
int32_t le_rack_init(le_rack* r, int32_t sample_rate);
void le_rack_set_values(le_rack* r, const float* values);
int32_t le_rack_note_on(le_rack* r, uint32_t origin, int32_t note, float velocity, int chord);
void le_rack_note_off(le_rack* r, uint32_t origin);
int32_t le_rack_sustain(le_rack* r, uint32_t origin, int on);
void le_rack_expression(le_rack* r, int32_t kind, float value);
void le_rack_release_matching(le_rack* r, uint32_t mask, uint32_t value);
int32_t le_rack_held(const le_rack* r, uint32_t origin);
void le_rack_cut(le_rack* r);
void le_rack_set_voice_limit(le_rack* r, int32_t limit);
void le_rack_share_clock(le_rack* r, uint64_t* clock);
uint64_t le_rack_oldest(const le_rack* r, int released);
int32_t le_rack_fade_oldest(le_rack* r, int released);
void le_rack_set_tempo(le_rack* r, float bpm);
/* The song's beat at the next frame rendered, before each block. */
void le_rack_set_beat(le_rack* r, const le_inst_beat* beat);
/* Times its instruments' voices from the next block on; NULL: no more. */
void le_rack_set_timer(le_rack* r, le_voice_timer* timer);
/* Its chains play through `run` on `threads` threads, each a job with its
 * instruments and effects, when two or more play. The sound is the same. NULL:
 * one after another. */
void le_rack_set_jobs(le_rack* r, le_rack_run run, void* ctx, int32_t threads);

/* ---- what the limiter asks while its chains play apart ---- */

/* Takes the set that waits. Counts LE_RACK_KEPT anew, as le_rack_voices_kept
 * does, and LE_RACK_FADING: what fades, and every voice of the sets that
 * leave. */
void le_rack_count(le_rack* r, int32_t* kept, int32_t* fading);
/* Counts LE_RACK_NOTE: what le_rack_voices_added counts, by chain. */
void le_rack_count_note(le_rack* r, int32_t note, float velocity);
/* What its chains took is no longer its sound's, nor that of the set it takes
 * next. */
void le_rack_forget(le_rack* r);
/* Makes the voices `to` the sum of those `from` names. */
void le_rack_put(le_rack* r, int to, int from);
/* How long a block of `frames` would keep this thread, in ns, for the chains
 * that play apart: with the voices `which` names, each thread taking the next
 * chain as it is free, the dearest first, with the hand-over and what the
 * others were late, and never longer than one after another here. `voices` is
 * how many there are in all; those on no such chain, or on one not measured
 * yet, play on this thread at `voice` ns a frame. */
float le_rack_round_ns(const le_rack* r, int which, int32_t voices, float voice, int32_t frames);
/* Whether it would be shorter without the notes of the chain that plays the
 * oldest one. If not, le_rack_oldest and le_rack_fade_oldest pass over that
 * chain until le_rack_spare_none. */
int le_rack_oldest_helps(le_rack* r, int released, int which, int32_t frames);
void le_rack_spare_none(le_rack* r);

void le_rack_render(le_rack* r, float* left, float* right, int32_t frames);
int32_t le_rack_active(const le_rack* r);
int32_t le_rack_fading(const le_rack* r);
int32_t le_rack_voices_added(const le_rack* r, int32_t more, int32_t note, float velocity);
int32_t le_rack_voices_kept(const le_rack* r);
uint32_t le_rack_stolen(const le_rack* r);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_RACK_H */
