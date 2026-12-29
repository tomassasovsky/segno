/*
 * instrument_note_fx.h — the note effects a rack's chain plays its notes
 * through before its instrument (LE_NOTE_FX_*, SEG-109). Each takes one note
 * and gives none, one or several. They keep who holds each key that comes out,
 * so the instrument is played by key: one struck again while it is held plays
 * on in its own voice, and ends with the first of its holders to let go.
 */
#ifndef SEGNO_INSTRUMENT_NOTE_FX_H
#define SEGNO_INSTRUMENT_NOTE_FX_H

#include <stdint.h>

#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct le_note_fx le_note_fx;

/* Takes what comes out: a key, 0..127, and the velocity it is struck at, above
 * 0 to 127, or 0 when it is let go. */
typedef void (*le_note_fx_play)(void* to, int32_t note, float velocity);

/* ---- the setting thread ---- */

/* Builds `count` effects in series into `*out`, NULL for none, with every
 * effect's values one after another. Returns LE_OK, LE_ERR_INVALID or
 * LE_ERR_CAPACITY. */
int32_t le_note_fx_new(const int32_t* effects, int32_t count, const float* values,
                       le_note_fx** out);
void le_note_fx_free(le_note_fx* fx);

/* ---- the audio thread ---- */

/* Plays `origin`'s note through the effects; what comes out goes to `play`, in
 * the order it is played. Unless it joins a `chord`, it takes the place of
 * what the origin holds. */
void le_note_fx_note(le_note_fx* fx, uint32_t origin, int32_t note, float velocity, int chord,
                     le_note_fx_play play, void* to);
/* Lets go of what `origin` holds, or every origin whose `mask` bits are
 * `value`. */
void le_note_fx_off(le_note_fx* fx, uint32_t origin, le_note_fx_play play, void* to);
void le_note_fx_off_matching(le_note_fx* fx, uint32_t mask, uint32_t value, le_note_fx_play play,
                             void* to);
int le_note_fx_held(const le_note_fx* fx, uint32_t origin);
/* Forgets who holds what: the instrument was cut. */
void le_note_fx_cut(le_note_fx* fx);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_NOTE_FX_H */
