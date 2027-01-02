/*
 * instrument_note_fx.h — the note effects a rack's chain plays its notes
 * through before its instrument (LE_NOTE_FX_*, SEG-109). Each takes one note
 * and gives none, one or several, at once or in time (instrument_note_timed.h).
 * They keep who holds each key that comes out,
 * so the instrument is played by key: one struck again while it is held plays
 * on in its own voice, and ends with the first of its holders to let go.
 */
#ifndef SEGNO_INSTRUMENT_NOTE_FX_H
#define SEGNO_INSTRUMENT_NOTE_FX_H

#include <stdint.h>

#include "instrument_note_timed.h"
#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct le_note_fx le_note_fx;

/* The time it is, and who plays what comes out. */
typedef struct le_note_out {
  const le_note_time* time;
  le_note_fx_play play;
  void* to;
} le_note_out;

/* ---- the setting thread ---- */

/* How many values note effect `kind` takes; below 0: there is no such one. */
int32_t le_note_fx_params(int32_t kind);
/* Builds `count` effects in series into `*out`, NULL for none, with every
 * effect's values one after another. Returns LE_OK, LE_ERR_INVALID or
 * LE_ERR_CAPACITY. */
int32_t le_note_fx_new(const int32_t* effects, int32_t count, const float* values,
                       le_note_fx** out);
void le_note_fx_free(le_note_fx* fx);

/* ---- the audio thread ---- */

/* Plays `origin`'s note through the effects; what comes out of them goes to
 * `out`, in the order it is played. Unless it joins a `chord`, it takes the
 * place of what the origin holds. */
void le_note_fx_note(le_note_fx* fx, uint32_t origin, int32_t note, float velocity, int chord,
                     const le_note_out* out);
/* Lets go of what `origin` holds, or every origin whose `mask` bits are
 * `value`. */
void le_note_fx_off(le_note_fx* fx, uint32_t origin, const le_note_out* out);
void le_note_fx_off_matching(le_note_fx* fx, uint32_t mask, uint32_t value,
                             const le_note_out* out);
int le_note_fx_held(const le_note_fx* fx, uint32_t origin);
/* Forgets who holds what: the instrument was cut. */
void le_note_fx_cut(le_note_fx* fx);
/* Whether any of them keeps time: only then is there anything to run. */
int le_note_fx_keeps_time(const le_note_fx* fx);
/* Does all that is due by now, and returns how many frames later something is
 * next, 1 or more and at most `frames`. */
int32_t le_note_fx_run(le_note_fx* fx, int32_t frames, const le_note_out* out);
/* Whether anything is still to come of itself. */
int le_note_fx_waits(const le_note_fx* fx);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_NOTE_FX_H */
