/*
 * engine_take.h — how long a take can get (SEG-300).
 *
 * A take has a limit of its own, up to the longest one there is
 * (max_loop_frames). Control moves it ahead of the recording, by a minute or by
 * what the memory has, and gives up old Undo steps for it as for an overdub
 * (engine_memory.h). When none are left the limit stays where it is, and the
 * callback ends the take there as it ends one at the maximum: it plays on as a
 * loop.
 *
 *   - The limit counts the frames that were played (record_pos - record_start).
 *     Over another loop it is always a length the take can have, so nothing
 *     that was played is cut: the loop in Multi; half of it, one, two or four
 *     in Sync and Band. With the tempo from another device it is whole bars.
 *     With a tempo of our own the callback ends the take on the beat nearest to
 *     the limit, as a press there would (SEG-321).
 *   - It only goes up while the take runs. The callback may read it at any
 *     time.
 *   - What lies between the recording and its limit is spoken for
 *     (le_take_claimed): le_mem_free leaves it out.
 *
 * Control thread, but for le_take_cap.
 */
#ifndef SEGNO_ENGINE_TAKE_H
#define SEGNO_ENGINE_TAKE_H

#include <stdint.h>

#include "engine_private.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The most frames a take on [ch] may play. Any thread. */
static inline int32_t le_take_cap(le_engine* e, int32_t ch) {
  return load_i32(&e->a_take_cap[ch]);
}

/* The buffer an undo layer for a settled `len`-frame loop needs: the length
 * rounded up to LE_LAYER_QUANTUM, capped at the recording cap — a 2 s loop's
 * layer costs ~2 s of floats, not the cap. `len <= 0` (not settled — a pre-arm
 * posted while the loop is still being recorded) can only be served by the full
 * cap; le_handle_retired shrinks such a slot back to size once its pass retires
 * and the real length is known. */
static inline int32_t le_layer_slot_frames(const le_engine* engine, int32_t len) {
  if (len <= 0) return engine->max_loop_frames;
  const int32_t want =
      ((len + LE_LAYER_QUANTUM - 1) / LE_LAYER_QUANTUM) * LE_LAYER_QUANTUM;
  return want > engine->max_loop_frames ? engine->max_loop_frames : want;
}

/* The bytes of one Undo step of the largest loop. Whatever asks for memory
 * leaves as much, free or in steps that can go, so that the next overdub can
 * always be undone. */
int64_t le_take_step_bytes(le_engine* e);

/* Makes room for [bytes] that no take and no edit writes (a sound's samples, an
 * audio file). The last edit can still be undone. LE_OK, LE_ERR_NOT_READY or
 * LE_ERR_CAPACITY, as le_mem_ask. */
int32_t le_take_room(le_engine* e, int64_t bytes);

/* Makes room for an edit of [ch] that writes [bytes] and leaves it a loop of
 * [len] frames in [buffers] buffers a slot. With [replaces] the loop it had
 * becomes the edit's Undo step. Returns as le_take_room; before any pool slot is
 * chosen. */
int32_t le_take_room_edit(le_engine* e, int32_t ch, int64_t bytes, int32_t len,
                          int32_t buffers, int replaces);

/* A Record press on an EMPTY [ch] is about to be prepared: makes room for the
 * shortest take worth having and sets its first limit. [over_loop]: another
 * loop gives the length. [may_dub]: it may go on as an overdub. [heard_mask]:
 * the lanes that are recorded with their effects. [at_once]: it starts with the
 * next block, and a take on another track ends there. LE_ERR_CAPACITY when the
 * memory is full of loops, LE_ERR_NOT_READY when something that may go cannot go
 * yet. Before any pool slot is chosen. */
int32_t le_take_admit(le_engine* e, int32_t ch, int over_loop, int may_dub,
                      uint32_t heard_mask, int at_once);

/* That press was posted. */
void le_take_posted(le_engine* e, int32_t ch, int at_once);

/* Moves the limits of the takes that run. From the event drain. */
void le_take_follow(le_engine* e);

/* Bytes the takes may still write. */
int64_t le_take_claimed(le_engine* e);

/* No take has a limit: the engine is configured. */
void le_take_reset(le_engine* e);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_TAKE_H */
