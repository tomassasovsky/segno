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
 *   - an overdub may write a loop that is still being read. Its undo layer gets
 *     each chunk before the pass writes it (le_dub_guard), so the writer reads a
 *     chunk from the loop, looks whether the layer has it by then, and if so
 *     reads it again there (le_dub_saved). Nothing is copied, and nobody waits;
 *   - anything else that writes a loop keeps nothing of it, so the part that is
 *     not written yet is copied before (le_image_before_write): a tail of the
 *     effects, or an overdub without an undo layer.
 *
 * The control thread and the writer share no lock. The writer is a low-priority
 * thread, and could lose its turn for long while it had one. Control puts a new
 * source in place of the old, and the writer reads a chunk again when it finds
 * that its source has changed.
 *
 * A save's hold (engine_hold.h) cannot do this: it follows the content of an
 * image, which a later pass's layer has no key for, it is lost when memory or a
 * slot runs short, and a Clear in the middle of an overdub drops what it
 * followed. Here the buffers themselves are kept.
 *
 * All of it runs on the control thread, but for le_image_read. The callback only
 * marks what its layers hold.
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

/* Something that keeps nothing of it is about to write [slot] of [ch], or its
 * live slot, with -1: copies every image that still reads some of it there. An image that cannot be
 * copied is lost, and counted as a layer overrun. */
void le_image_before_write(le_engine* e, int32_t ch, int32_t slot);

/* An overdub of [ch] is about to be posted, its shadows are: from here on the
 * images of the track's slots are read with what the first of them saves. With
 * [calm] nothing writes the loop, or is about to. Copies only what no shadow can
 * hold. */
void le_image_before_pass(le_engine* e, int32_t ch, int calm);

/* [y] is what its track plays when the callback applies a Clear or the
 * performance's Stop: it is read with the shadow found then
 * (le_track.a_cut_saved), which stays pinned for it. */
void le_image_expect_cut(le_engine* e, le_staged_layer* y);

/* The callback has applied that, as [cut] says (le_track.a_cut), and [y] is
 * perf.cut of its track still. Returns 0 when its audio is lost, or nothing shows
 * that it is what the track played then. */
int le_image_take_cut(le_engine* e, le_staged_layer* y, uint32_t cut);

/* [slot] of [ch] is about to be posted as a shadow. */
void le_image_shadow(le_engine* e, int32_t ch, int32_t slot);

/* The layer in [slot] of [ch] is whole: what was saved there is read there. */
void le_image_layer_whole(le_engine* e, int32_t ch, int32_t slot);

/* The shadows posted for [ch] are about to count as control's again. The
 * callback may have filled one in part, which a Clear does, and may go on until
 * it takes the command. What an image may need stays pinned until the track is
 * settled. */
void le_image_shadows_back(le_engine* e, int32_t ch);

/* Whether [slot] is pinned so: it must not be given out. */
int le_image_pinned(const le_track* t, int32_t slot);

/* Nothing writes the loop of [ch], or is about to: notes what the last passes
 * saved of the images, and begins anew. */
void le_image_settle(le_engine* e, int32_t ch);

/* Offers a buffer that is about to be freed or retired to the entries that read
 * it, in the loop or where a layer saved some of it. Returns 1 when one has it
 * now: the caller lets go of it. */
int le_image_take(le_engine* e, float* buf);

/* Whether the writer is in the middle of a chunk of a source that its entry has
 * no more: until it is past that, no buffer is freed. */
int le_image_reading(const le_engine* e);

/* The most frames that are still read of [slot] of [ch], 0 for none. */
int32_t le_image_keeps(const le_engine* e, int32_t ch, int32_t slot);

/* [slot] of [ch], which nothing but an image uses, is given out for new PCM: the
 * image keeps the buffers, and the slot has none. */
void le_image_part(le_engine* e, int32_t ch, int32_t slot);

/* The bytes that no loop and no step has any more and that the entries free once
 * they are written. LE_IMAGE_UNTOLD while the writer is in the middle of a chunk
 * that keeps every retired buffer (le_image_reading). */
#define LE_IMAGE_UNTOLD (INT64_MAX / 4)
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

#ifdef LE_NATIVE_TESTS
/* Runs on the writer's thread once it knows where to read a chunk, and before
 * it does. */
extern void (*_Atomic le_test_image_hook)(void*);
/* The same as it begins to look for that, and again between the loop that a
 * shadow was filled from and the chunks it has. */
extern void (*_Atomic le_test_image_find_hook)(void*);
extern void* _Atomic le_test_image_ctx;
#endif

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_IMAGE_H */
