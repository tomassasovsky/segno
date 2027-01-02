/*
 * engine_image.h — writing loop images to a performance's folder straight from
 * the engine's memory (SEG-327).
 *
 * A capture writes every layer that retires and every image that is replaced
 * (le_staged_layer). The thread that writes them reads the pool's own buffers,
 * so an entry keeps what it reads until it is written:
 *
 *   - its pool slot is not handed out while another is free (le_track.held),
 *     and no step on it goes for memory, which would give nothing back yet;
 *   - a buffer that would be freed or replaced goes to the entry instead
 *     (le_image_take, from le_free_audio_buffer and le_retire_buffer);
 *   - before the callback may write a loop that is still being read, the part
 *     that is not written yet is copied (le_image_before_write). That is the
 *     one case that costs memory and time, and it is never more than the whole
 *     copy each image took before.
 *
 * A save's hold (engine_hold.h) cannot do this: it follows the content of an
 * image, which a later pass's layer has no key for, it is lost when memory or a
 * slot runs short, and a Clear in the middle of an overdub drops what it
 * followed. Here the buffers themselves are kept.
 *
 * All of it runs on the control thread, but for le_image_read. The callback
 * knows nothing of it.
 */
#ifndef SEGNO_ENGINE_IMAGE_H
#define SEGNO_ENGINE_IMAGE_H

#include <stdint.h>

#include "engine_private.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The samples le_image_read returns at most. */
#define LE_IMAGE_CHUNK_SAMPLES 4096

/* Starts an entry for [frames] frames of [slot] of [ch] on its active lanes,
 * which keeps the slot's audio from here on. NULL when a lane has no such audio
 * or memory ran out. */
le_staged_layer* le_image_new(le_engine* e, int32_t ch, int32_t slot,
                              int32_t frames);

/* Lets go of [y], which no other thread has. */
void le_image_drop(le_engine* e, le_staged_layer* y);

/* Something other than a layer's own pass may write [slot] of [ch] from here
 * on, or its live slot, with -1: copies what is still read of it, so that it
 * may. An image that cannot be copied is lost, and counted as a layer overrun. */
void le_image_before_write(le_engine* e, int32_t ch, int32_t slot);

/* Copies [y], which no other thread has, from the loop that plays. The callback
 * may start to write there meanwhile: the caller looks whether it did, and drops
 * the copy then. Apart from the above, so that the thread checker is told of this
 * copy alone (test_memory_races.c). */
void le_image_copy_played(le_engine* e, le_staged_layer* y);

/* Offers a buffer that is about to be freed or retired to the entries that read
 * it. Returns 1 when one has it now: the caller lets go of it. */
int le_image_take(le_engine* e, float* buf);

/* The most frames that are still read of [slot] of [ch], 0 for none. */
int32_t le_image_keeps(const le_engine* e, int32_t ch, int32_t slot);

/* [slot] of [ch], which nothing but an image uses, is given out for new PCM: the
 * image keeps the buffers, and the slot has none. */
void le_image_part(le_engine* e, int32_t ch, int32_t slot);

/* The bytes that no loop and no step has any more and that the entries free once
 * they are written. */
int64_t le_image_gives_back(const le_engine* e);

/* Lets go of the images that are written. [all]: of every one, once no thread
 * reads them any more. */
void le_image_collect(le_engine* e, int all);

/* Any thread: fills [chunk] with the next frames of [y] as its file holds them,
 * and returns how many; 0 at the end, -1 when the image is lost. The clean takes
 * come first, interleaved (lane0[0], lane1[0], ..., lane0[1], ...), then the
 * heard images of the lanes in `heard_mask` as (L, R) pairs (#1713). *width is
 * the samples per frame. */
int32_t le_image_read(le_staged_layer* y, float* chunk, int32_t* width);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_IMAGE_H */
