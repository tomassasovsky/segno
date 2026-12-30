/*
 * engine_hold.h — reading recorded images while the player plays on (SEG-300).
 *
 * A save reads its loops and steps in blocks, over seconds, instead of copying
 * them all first. A hold names one image (a loop, or an Undo or Redo step) by
 * its content key and keeps what it holds readable until it is released:
 *
 *   - its pool slot is not handed out for new PCM (le_track.held);
 *   - a buffer that would be freed or replaced goes to the hold instead
 *     (le_hold_take, from le_free_audio_buffer and le_retire_buffer);
 *   - an overdub moves the image from the live slot to its layer, and the hold
 *     follows the key there (le_hold_moved).
 *
 * Of a loop recorded at another rate (SEG-288, engine_own_rate.h) the slot's
 * buffers hold only the pieces that were written since, or none, and its marks
 * say which. A hold reads both where they are, and when the slot lets go of the
 * marks it gets them with the image behind them (le_hold_take_own).
 *
 * A held step still gives way when memory runs short, or when a track has no
 * other slot left for a new layer; its hold is then lost. An
 * image that was the loop when it was taken never does. It is lost only when a
 * Clear cuts off an overdub over it: the layer that was to have it is dropped
 * half filled, as without a hold.
 *
 * All of it is control-thread state. The callback knows nothing of holds.
 */
#ifndef SEGNO_ENGINE_HOLD_H
#define SEGNO_ENGINE_HOLD_H

#include <stdint.h>

#include "engine_heard.h"
#include "engine_private.h"

#ifdef __cplusplus
extern "C" {
#endif

#define LE_HOLD_BUFFERS (1 + LE_HEARD_PLANES)

struct le_hold {
  int32_t id;   /* 0: this entry is free */
  int32_t refs; /* how often it was taken: an image has one hold */
  int32_t ch;
  int32_t slot; /* where the image was last seen, -1: in no slot */
  int32_t len;
  uint32_t key;   /* its content, before its own endings were added */
  uint32_t stamp; /* its content as last seen, endings included */
  int loop;       /* it was the loop when it was taken */
  int lost;
  float* buf[LE_MAX_LANES][LE_HOLD_BUFFERS];
  uint8_t own[LE_MAX_LANES]; /* bit per buffer that is the hold's now */
  struct le_own_slot* marks; /* what the slot had of an image at a rate of its
                              * own (SEG-288), once that is the hold's */
};

/* Offers a buffer that is about to be freed or retired to the hold that reads
 * it. Returns 1 when the hold has it now: the caller lets go of it. */
int le_hold_take(le_engine* e, float* buf);

/* Offers [own], what [slot] of [ch] has of an image at a rate of its own and is
 * about to let go of, to the hold that reads the slot, before its buffers.
 * Returns 1 when the hold has it now. */
int le_hold_take_own(le_engine* e, int32_t ch, int32_t slot,
                     struct le_own_slot* own);

/* The callback filed the layer in [slot] of [ch]: a held image may be there
 * now. Before anything else can take the slot, and once the slot has the buffers
 * it keeps (le_own_filed). */
void le_hold_moved(le_engine* e, int32_t ch, int32_t slot);

/* Whether [slot] of [ch] holds an image that must stay until it is read. */
int le_hold_keeps(const le_engine* e, int32_t ch, int32_t slot);

/* [slot] of [ch] is given up, for memory or for new PCM: its holds are lost. */
void le_hold_lose(le_engine* e, int32_t ch, int32_t slot);

/* Frees the steps only holds still have. Returns whether there were any. */
int le_hold_give_up(le_engine* e);

/* Every hold is lost: the engine is configured again or destroyed. No callback
 * runs. */
void le_hold_drop_all(le_engine* e);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_HOLD_H */
