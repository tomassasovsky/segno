/*
 * engine_own_copy.h — the converted copy a loop plays from (SEG-288,
 * docs/plan/2026-12-25-feat-session-sample-rate-conversion-plan.md).
 *
 * A loop kept at the rate it was recorded at is converted as it plays
 * (engine_own_rate.h), which costs processor time for as long as it does. So
 * a background thread converts it whole, and the callback puts that into the
 * buffers the live slot has for overdubs, a little in every block, and plays
 * it from there. The samples are the filter's own, so nothing is heard, and
 * Record, Undo and everything else may come at any moment.
 *
 *   - One loop at a time: control faults its buffers in, then has the thread
 *     convert what they lack.
 *   - The original stays behind the copy. What was not written over is marked
 *     clean, and Undo steps and a performance recording take it from there.
 *   - Undo and Redo steps have no copy: they do not play. A loop that an Undo
 *     takes off the track is its original alone again.
 *
 * MEMORY. What a copy fills is lent: it counts as free (le_own_copy_lent), and a
 * pass over the loop asks for it like for any memory (le_own_owed). So every
 * press finds what it would without the copy. A copy is made only while
 * LE_OWN_COPY_MAKE_BYTES stay free beyond the reserve (LE_MEM_RESERVE_BYTES),
 * and copies are given up below LE_OWN_COPY_GIVE_BYTES. Both leave the room for
 * the sounds of the instruments (LE_MEM_SOUNDS_BYTES), which are written at
 * once. The loop plays on through the filter:
 *
 *   1. no pass may write the slot any more (le_own_unwritable), and a block
 *      later none does;
 *   2. its marks are cleared, and a block later nothing reads the buffers;
 *   3. their memory is given back. The buffers stay, as le_own_open left them.
 *
 * What is written before that comes out of the reserve. A press on the loop in
 * between keeps the copy (le_own_filled).
 *
 * Control thread, but for the callback's le_own_copy_block.
 */
#ifndef SEGNO_ENGINE_OWN_COPY_H
#define SEGNO_ENGINE_OWN_COPY_H

#include <stdint.h>

#include "engine_memory.h"
#include "engine_private.h"

#ifdef __cplusplus
extern "C" {
#endif

#define LE_OWN_COPY_MAKE_BYTES (LE_MEM_FOR_SOUNDS + 512ll * 1024 * 1024)
#define LE_OWN_COPY_GIVE_BYTES (LE_MEM_FOR_SOUNDS + 256ll * 1024 * 1024)

/* Goes on with the copies. From the event drain, after the slots were settled
 * (le_own_settle). */
void le_own_copy_tick(le_engine* e);

/* Has copies given up until [bytes] are on their way back, or there are no more
 * that can go now. Returns the bytes. */
int64_t le_own_copy_give(le_engine* e, int64_t bytes);

/* The bytes the copies hold, which the kernel counts as used. */
int64_t le_own_copy_lent(const le_engine* e);

/* Lets go of the copy in the making; the next drain begins it again. Before the
 * prefaulter drops its jobs (le_prefault_clear), which that waits for. */
void le_own_copy_stop(le_engine* e);

/* The slot lets go of [own], or of its buffers. */
void le_own_copy_lost(le_engine* e, struct le_own_slot* own);

/* Joins the thread and frees everything. No callback runs, and no slot has an
 * image. */
void le_own_copy_shutdown(le_engine* e);

/* Audio thread, once per callback of [frames]: puts what was converted into the
 * slots. */
void le_own_copy_block(le_engine* e, uint32_t frames);

#ifdef LE_NATIVE_TESTS
/* In the tests copies are made only when one asks for them: 0 none, 1 on the
 * control thread as it drains, 2 on the background thread, as in the app. */
extern int le_test_own_copies;
#endif

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_OWN_COPY_H */
