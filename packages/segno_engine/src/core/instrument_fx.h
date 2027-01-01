/*
 * instrument_fx.h — the effects after an instrument (SEG-109): an instrument
 * slot's strip of LE_INST_FX_* effects in series, on the slot's stereo bus,
 * as a rack's chain plays them.
 *
 * A strip is built whole off the audio thread, in one allocation sized for
 * the effects it holds, and handed over by a pointer. The audio thread takes
 * it at the start of a block and crossfades to it from the strip before,
 * which goes back on a list the next call from the other side frees. The
 * audio thread allocates and frees nothing.
 */
#ifndef SEGNO_INSTRUMENT_FX_H
#define SEGNO_INSTRUMENT_FX_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The song's beats, in quarter notes, at the next frame played. */
typedef struct le_inst_beat {
  float bpm;    /* <= 0: no tempo */
  double frame; /* what one frame is */
  double bar;
  double at;    /* where the song is, while it has beats to follow */
  double lap;   /* and after how many it is back at 0; 0: never */
  int running;  /* whether it has any */
  int jumped;   /* set for an effect: the song is not where it had counted to */
} le_inst_beat;

/* One effect. Parameter 0 of every effect is On, which the strip handles:
 * an effect that is off passes its input through. */
typedef struct le_inst_fx {
  int32_t id;     /* LE_INST_FX_* */
  int32_t params; /* its parameter count */
  /* bytes of one instance at a sample rate, its buffers included */
  size_t (*size)(int32_t sample_rate);
  float (*def)(int32_t param);
  float (*clamp)(int32_t param, float value);
  /* a zeroed instance, off the audio thread; `values` are clamped */
  void (*init)(void* d, int32_t sample_rate, const float* values);
  /* What the effect makes of the sound it is handed, off the audio thread:
   * one allocation of its own (rt_alloc.h), which the strip frees with it;
   * NULL when it can make nothing of it, or out of memory. `give` then hands
   * it to the instance, after init. Both NULL for an effect that takes no
   * sound. */
  void* (*load)(int32_t sample_rate, const float* values, const le_inst_fx_sound* sound);
  void (*give)(void* d, void* loaded);
  /* the bytes `load` takes for it, what it needs beside it meanwhile included */
  size_t (*load_bytes)(int32_t sample_rate, const float* values, const le_inst_fx_sound* sound);
  /* new values, on the audio thread, between blocks */
  void (*set_values)(void* d, const float* values);
  /* the tempo, before a block; NULL for an effect that takes none */
  void (*set_tempo)(void* d, float bpm);
  /* Where the song is, before a block, for an effect whose doings have a
   * place in it; NULL for the others. `at` goes on when a loop starts over,
   * and at the tempo by itself when there is no song to follow. */
  void (*set_beat)(void* d, const le_inst_beat* beat);
  /* whether it counts the frames to what it does next, and so has to run
   * through silence too */
  int counts;
  /* forgets the sound so far, on the audio thread, a bounded piece a call:
   * 1 once all of it is gone. NULL for an effect that keeps none */
  int (*reset)(void* d);
  /* in place */
  void (*process)(void* d, float* left, float* right, int32_t frames);
  /* The frames it plays behind what it is handed, its dry sound with them,
   * at these clamped values; NULL for none. */
  int32_t (*latency)(int32_t sample_rate, const float* values);
  /* The frames it can play nothing for before sound it keeps comes out, at
   * these clamped values; NULL where that is never ten seconds. */
  int32_t (*holds)(int32_t sample_rate, const float* values);
  /* The frames of silence, in and out, after which it may stop until the next
   * sound, at these clamped values, INT32_MAX for never. NULL is never for an
   * effect with a `reset`, at once for the others. */
  int32_t (*rests)(int32_t sample_rate, const float* values);
  /* the frames of silence it was stopped for, on the audio thread, at a fixed
   * cost; NULL where nothing it keeps is missed */
  void (*rest)(void* d, int32_t frames);
} le_inst_fx;

/* The entry for `id`, or NULL when it names no effect. */
const le_inst_fx* le_inst_fx_find(int32_t id);

typedef struct le_fx_strip le_fx_strip;

/* The most frames le_fx_strip_run takes at once. */
#define LE_FX_STRIP_FRAMES 256

/* A strip by itself, as a rack's chain holds one: le_fx_slot_set's arguments
 * and results, the strip in `out`. Off the audio thread. */
int32_t le_fx_strip_new(int32_t sample_rate, const int32_t* effects, int32_t count,
                        const float* values, const le_inst_fx_sound* sounds, le_fx_strip** out);

/* The bytes such a strip takes, with what its sounds need while it is built; 0
 * for one le_fx_strip_new refuses. */
int64_t le_fx_strip_bytes(int32_t sample_rate, const int32_t* effects, int32_t count,
                          const float* values, const le_inst_fx_sound* sounds);

/* The frames it can play nothing for before sound it keeps (a delay) comes
 * out; 0 when none of its effects keeps any. */
int32_t le_fx_strip_keeps(const le_fx_strip* s);

/* The frames of silence, in and out, after which it need not run until the
 * next sound, if le_fx_strip_rest then hears for how long; INT32_MAX: never. */
int32_t le_fx_strip_rests(const le_fx_strip* s);

/* The frames it plays behind what it was handed, at the values it was built
 * with; NULL is none. */
int32_t le_fx_strip_latency(const le_fx_strip* s);

/* Whether one of its effects `counts`; 0 for NULL. */
int le_fx_strip_counts(const le_fx_strip* s);

/* Off the audio thread; NULL is nothing. */
void le_fx_strip_free(le_fx_strip* s);

/* Audio thread. At most LE_FX_STRIP_FRAMES frames through the strip, in
 * place. */
void le_fx_strip_run(le_fx_strip* s, float* left, float* right, int32_t frames,
                     const le_inst_beat* beat);

/* Audio thread, at a fixed cost. What `frames` of silence would have done to
 * it, before it runs again. */
void le_fx_strip_rest(le_fx_strip* s, int32_t frames);

/* Audio thread. As le_fx_slot_cut; NULL is nothing. */
void le_fx_strip_cut(le_fx_strip* s);

/* What the engine keeps per slot. Zeroed, it plays no effects. */
typedef struct le_fx_slot {
  /* control thread: the strip last handed over (NULL: none), whose
   * parameters it may set; the audio thread never lets go of it */
  le_fx_strip* current;
  _Atomic(le_fx_strip*) pending; /* control -> audio: to take */
  _Atomic(le_fx_strip*) retired; /* audio -> control: a list, to free */
  /* audio thread: the strip playing (NULL: none yet) and the one fading out
   * (NULL with `fading`: the plain bus) */
  le_fx_strip* playing;
  le_fx_strip* leaving;
  int32_t fading;    /* whether a fade runs */
  int32_t leave_pos; /* frames into it */
} le_fx_slot;

/* Control thread. Builds a strip of `count` effects at `sample_rate` and
 * hands it over; `values` are every effect's parameters one after another,
 * or NULL for the defaults. `sounds`: one for each effect, those without one
 * with no frames, or NULL for none; copied. 0 effects: an empty strip, which
 * passes the bus through. Returns LE_OK, LE_ERR_INVALID (nothing changed) or
 * LE_ERR_CAPACITY (out of memory: nothing changed). */
int32_t le_fx_slot_set(le_fx_slot* s, int32_t sample_rate, const int32_t* effects, int32_t count,
                       const float* values, const le_inst_fx_sound* sounds);

/* Control thread. Frees the strips the audio thread is through with. */
void le_fx_slot_collect(le_fx_slot* s);

/* Control thread. Sets every parameter of effect `index` of the strip last
 * handed over, which is an `effect`. Returns LE_OK or LE_ERR_INVALID. */
int32_t le_fx_slot_set_params(le_fx_slot* s, int32_t index, int32_t effect, const float* values);

/* Audio thread. Whether the slot has effects to run: they run on through
 * silence, so their tails ring out. */
int le_fx_slot_live(const le_fx_slot* s);

/* Audio thread. Runs a block of the slot's bus through its effects, in
 * place. */
void le_fx_slot_process(le_fx_slot* s, float* left, float* right, int32_t frames,
                        const le_inst_beat* beat);

/* Audio thread. Silences what the effects still ring with at once; they play
 * on, from silence, with what comes next. */
void le_fx_slot_cut(le_fx_slot* s);

/* No callback running: frees every strip and leaves the slot without one. */
void le_fx_slot_clear(le_fx_slot* s);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_FX_H */
