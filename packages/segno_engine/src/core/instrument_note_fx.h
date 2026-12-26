/*
 * instrument_note_fx.h — the note effects a rack's chain plays its notes
 * through before its instrument (LE_NOTE_FX_*, SEG-109). Each takes one note
 * and gives none, one or several.
 */
#ifndef SEGNO_INSTRUMENT_NOTE_FX_H
#define SEGNO_INSTRUMENT_NOTE_FX_H

#include <stdint.h>

#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct le_note_fx le_note_fx;

/* Takes what comes out: a note, 0..127, and its velocity, 1..127. */
typedef void (*le_note_fx_play)(void* to, int32_t note, float velocity);

/* ---- the setting thread ---- */

/* Builds `count` effects in series into `*out`, NULL for none, with every
 * effect's values one after another. Returns LE_OK, LE_ERR_INVALID or
 * LE_ERR_CAPACITY. */
int32_t le_note_fx_new(const int32_t* effects, int32_t count, const float* values,
                       le_note_fx** out);
void le_note_fx_free(le_note_fx* fx);

/* ---- the audio thread ---- */

/* Plays a note through the effects; what comes out goes to `play`, in the
 * order it is played. */
void le_note_fx_note(le_note_fx* fx, int32_t note, float velocity, le_note_fx_play play, void* to);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_NOTE_FX_H */
