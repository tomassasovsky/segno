/*
 * engine_own_ahead.h — the next moment of each loop, converted ahead of its
 * play head (SEG-288).
 *
 * A loop kept at the rate it was recorded at is converted as it plays
 * (engine_own_rate.h), which costs the callback processor time. A background
 * thread does that for the LE_AHEAD_WINDOW pieces in front of each play head,
 * and the callback reads those. What is not there, for a moment after a loop
 * starts or jumps, it converts itself as before. The samples are the same.
 *
 * This takes the same small memory however long the loops are (LE_AHEAD_BLOCKS).
 *
 * THREADS. Control says which image each track plays (le_own_ahead_tick). The
 * thread holds a reference to it and reads where the callback is. It fills a
 * block that nobody has and hands it over; the callback puts it in the track's
 * table and hands back the one it replaces. So a block always has one owner.
 * Every block that is handed over is put in the table, so the thread knows what
 * the tables hold.
 */
#ifndef SEGNO_ENGINE_OWN_AHEAD_H
#define SEGNO_ENGINE_OWN_AHEAD_H

#include <stdint.h>

#include "engine_own_rate.h"
#include "engine_private.h"

#ifdef __cplusplus
extern "C" {
#endif

#define LE_AHEAD_SHIFT 8
#define LE_AHEAD_FRAMES (1 << LE_AHEAD_SHIFT)
/* Pieces kept converted for a track: half a second at 48 kHz. */
#define LE_AHEAD_WINDOW 96
/* Places in a track's table. */
#define LE_AHEAD_PLACES 192
/* Every lane's clean take, then every left side and every right side. */
#define LE_AHEAD_PARTS (LE_MAX_LANES * (1 + LE_HEARD_PLANES))

/* What a place of a track's table holds. */
typedef struct le_ahead_entry {
  uint32_t image; /* le_own_image.id, 0 for none */
  int32_t piece;
  const float* pcm; /* LE_AHEAD_PARTS times LE_AHEAD_FRAMES */
  int32_t block;
} le_ahead_entry;

/* A track's part of it, the callback's. */
struct le_ahead_track {
  le_ahead_entry at[LE_AHEAD_PLACES];
  uint32_t changes; /* counts the blocks put in [at] */
  /* Pieces the callback began to read: there, and not there. Each is counted
   * once, as the lanes read it in turn. */
  uint32_t found, missed;
  uint32_t counted_image;
  int32_t counted_piece;
  /* Where the callback read last: the image above, the piece below. */
  _Atomic uint64_t reads;
  _Atomic int32_t back; /* the play head runs backwards */
};

/* How many places of the table an image of [len] frames uses: such that no two
 * pieces of a window share one, across the loop's end too. */
int32_t le_own_ahead_places(int32_t len);

/* Control thread, from the event drain: which image each track plays. */
void le_own_ahead_tick(le_engine* e);

/* Control thread: track [ch] lets go of [img]. */
void le_own_ahead_lost(le_engine* e, int32_t ch,
                       const struct le_own_image* img);

/* Joins the thread and frees everything. No callback runs. */
void le_own_ahead_shutdown(le_engine* e);

/* Audio thread, as a callback begins: takes what was converted. */
void le_own_ahead_block(le_engine* e);

#ifdef LE_NATIVE_TESTS
/* As le_test_own_copies: 0 never, 1 on the control thread as it drains, 2 on
 * the background thread, as in the app. */
extern int le_test_own_ahead;
/* The pieces the callback has begun to read: those that were there, and those
 * that were not. */
extern _Atomic int64_t le_test_ahead_found, le_test_ahead_missed;
#endif

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_OWN_AHEAD_H */
