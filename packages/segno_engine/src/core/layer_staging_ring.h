/*
 * layer_staging_ring.h — single-producer/single-consumer ring of the loop
 * images a performance capture still has to write (part 5, D-LAYER).
 *
 * A completed overdub pass ("layer") lives in a fixed-size per-track pool
 * (LE_POOL_SLOTS), and so does what an Undo, a Redo, a Clear or an edit
 * replaces. Eviction, a Clear or a fresh punch-in gives such a slot away, and
 * the next write to it would destroy audio that played. So while a capture is
 * armed, the control thread posts an entry for every image that retires or is
 * replaced (le_stage_layer, engine_commands.c), and the image stays readable
 * until its file is written (engine_image.h, SEG-327).
 *
 * Two of these rings carry an entry: from the control thread to the drain
 * thread, which checks it against the reserve, and from there to the thread
 * that writes the files (perf_drain.c).
 */
#ifndef SEGNO_LAYER_STAGING_RING_H
#define SEGNO_LAYER_STAGING_RING_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "segno_engine_api.h" /* LE_MAX_LANES */

#ifdef __cplusplus
extern "C" {
#endif

struct le_own_image; /* engine_own_rate.h */
struct le_dub_saved; /* engine_private.h */

/* A lane's buffers: its clean take, then the two sides of its heard image. */
#define LE_IMAGE_BUFFERS 3

/* Buffers of one pool slot, or a copy of them. */
typedef struct le_image_bufs {
  const float* buf[LE_MAX_LANES][LE_IMAGE_BUFFERS];
  /* The chunks that are to be read here (two maps, le_dub_saved.map), NULL for
   * all of them. */
  uint32_t* chunks[2];
  /* Control thread only. A bit per buffer that is the entry's to free, and per
   * one the slot has let go of, to this entry or to another. */
  uint8_t ours[LE_MAX_LANES];
  uint8_t apart[LE_MAX_LANES];
  int32_t slot;
  int in_slot; /* it still reads some of `slot`'s own buffers */
} le_image_bufs;

/* Where an entry's audio is. A chunk is in the first part that has it, and the
 * last part has all of them. The writer may be reading one of these while the
 * control thread puts the next in its place, so they stay until the entry goes. */
typedef struct le_image_source {
  uint32_t* chunks; /* the maps that came with this source */
  struct le_image_source* before;
  int parts;
  le_image_bufs part[];
} le_image_source;

/* One image to write. The control thread makes the entry and frees it once it
 * is `done`. Its audio is the first `frame_count` frames of `source`
 * (engine_image.h).
 *
 * With `own` the image was recorded at a rate of its own (SEG-288) and is
 * converted as it is written, but for the pieces `own_map` marks
 * (le_own_slot.map as it was; NULL for none), which are in `source`.
 *
 * `frame` is a control-thread snapshot of a_perf_frames: a best-effort anchor
 * for the filename and the manifest, NOT sample-accurate. For the exact frame
 * see events.log's LE_PLOG_LAYER_RETIRED entry with the same (channel, slot,
 * generation), docs/formats/performance-event-log-format.md. */
typedef struct le_staged_layer {
  int32_t channel;
  int32_t kind; /* 0: retired overdub layer; 1: the image a callback-applied
                 * source fact names; 2: what the track played until an
                 * operation replaced it (SEG-50) */
  uint32_t restore_id; /* nonzero only for kind 1, unique within this capture */
  int32_t lane_count;
  int32_t frame_count;
  int32_t slot;
  uint32_t generation; /* kind 2: the takes and passes the track had
                        * finished in the capture (perf.a_results) */
  uint32_t heard_mask; /* the lanes with a heard image (#1713) */
  uint64_t frame;
  struct le_own_image* own; /* the entry's reference, or NULL */
  _Atomic uint8_t* own_map;

  _Atomic(le_image_source*) source;
  /* 1: a chunk that the track's first saved shadow has is read there
   * (le_track.a_first_saved), or the one that a Clear or the performance's Stop
   * found (le_track.a_cut_saved). */
  _Atomic int covered;
  _Atomic(struct le_dub_saved* _Atomic*) first_saved;
  _Atomic int lost; /* its audio is gone: no file */

  /* The writer's. */
  _Atomic(le_image_source*) reading; /* NULL between two chunks */
  _Atomic int64_t at; /* the next frame: the clean takes', then the heard
                       * images' from frame_count on */
  _Atomic int done;   /* it is through with the entry */

  /* Control thread only. */
  struct le_staged_layer* next;
} le_staged_layer;

/* Fixed-capacity SPSC ring of entries. `capacity` is a power of two; one slot
 * is kept empty to distinguish full from empty, so usable slots ==
 * capacity - 1. */
typedef struct le_layer_staging_ring {
  le_staged_layer** buffer;
  size_t capacity; /* power of two */
  size_t mask;     /* capacity - 1 */
  _Atomic size_t head; /* consumer index */
  _Atomic size_t tail; /* producer index */
} le_layer_staging_ring;

/* Initialises `ring` to use `buffer` of `capacity` entries. `capacity` must
 * be a power of two and >= 2. Returns 1 on success, 0 on invalid arguments. */
int le_layer_staging_ring_init(le_layer_staging_ring* ring,
                               le_staged_layer** buffer, size_t capacity);

/* Producer side. Returns 1 if the entry was enqueued, 0 if the ring is full. */
int le_layer_staging_ring_push(le_layer_staging_ring* ring,
                               le_staged_layer* entry);

/* Consumer side. Writes the next entry into *out and returns 1, or returns 0
 * if the ring is empty. */
int le_layer_staging_ring_pop(le_layer_staging_ring* ring,
                              le_staged_layer** out);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_LAYER_STAGING_RING_H */
