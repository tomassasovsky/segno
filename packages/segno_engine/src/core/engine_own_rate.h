/*
 * engine_own_rate.h — a recorded image kept at the rate it was recorded at
 * (SEG-288, docs/plan/2026-12-25-feat-session-sample-rate-conversion-plan.md).
 *
 * The engine always runs at the device's rate. A session recorded at another
 * one is not converted: each of its images (a loop, an Undo layer) stays in
 * memory as recorded, and is converted as it is read. So opening one needs
 * no more memory than its files, and is never refused for it.
 *
 * THE IMAGE. le_own_image holds every lane of one image: `frames` recorded
 * frames that stand for `len` frames of the device. Device frame p is the
 * recorded audio at p * frames / len, so a loop's grid is exact at the
 * device's rate whatever the two rates are. Nothing ever changes one.
 *
 * THE SLOT. le_own_slot is what a slot of a track's pool has of an image, in
 * one of two ways:
 *
 *   - Alone: the image is all the slot's audio, and pool[slot] is NULL on
 *     every lane. Code that knows only the pool finds nothing there. It can
 *     play silence or refuse; it cannot play the audio at the wrong speed.
 *   - Behind buffers: the slot has buffers at the device's rate like any
 *     other, and a map of the pieces of them that hold audio. The image has
 *     the rest.
 *
 * A slot gets its buffers just before its track plays it (le_own_open). They
 * are fresh mappings that nothing has touched, so they cost no memory yet, and
 * a Record press finds a loop it can write whatever rate that was recorded at.
 * The memory for them is asked for with that press (engine_memory.h), and until
 * it was granted no pass writes the slot (le_own_unwritable).
 *
 * WRITING. Whatever writes a piece has it made from the image first
 * (le_own_fill), and from then on the buffers hold it. The undo layer the pass
 * leaves is copied by chunks as any is, and what a chunk's pieces hold is
 * copied with it: a piece missing here is missing there, and both slots hold
 * on to the image (le_own_before_copy). So the layer of the first pass over an
 * image has no piece made: it is the image alone again (le_own_filed). A slot
 * all of whose pieces are made lets go of the image, and is a slot like any
 * other (le_own_settle).
 *
 * THE COPY. The filter costs processor time while the loop plays, so a worker
 * converts the image a track plays, and the callback puts the pieces into the
 * slot's buffers (engine_own_copy.h). Such a piece is marked clean until
 * something is written over it: it holds what the image does, so a layer takes
 * it from there, and a loop all of whose pieces are clean is still the original
 * (le_own_untouched).
 *
 * THE FILTER. A windowed sinc (Kaiser, beta 10.06: the window
 * le_resample_offline converts files with) over 32 recorded frames each side,
 * more when the device's rate is the lower one, so nothing above its half
 * folds back. The coefficients come from a table of LE_OWN_PHASES positions
 * between two frames, straight lines between them. One table serves every
 * image recorded at one rate. The loop repeats, so the frame before its first
 * is its last; the first frames are stored again after the last one, which
 * makes every window a contiguous run.
 *
 * WHO READS. The mixer (one sample per lane and frame, coefficients shared by
 * a track's lanes through le_own_row), and everything outside it through
 * le_slot_read, which gives any slot's audio at the device's rate. All of it
 * is compiled once, in engine_own_rate.c, so a loop, its export and its stem
 * are the same samples, and so is a piece made from it.
 *
 * Between two device frames (half speed, a changed tempo, a grain of the
 * pitch bridge) the engine draws a straight line. le_own_head_read does the
 * same between two converted frames, so a loop sounds the same through the
 * filter as from a converted copy.
 *
 * THREADS. Control publishes a slot's object and drops it; the callback loads
 * it anew each frame. The callback alone makes pieces and marks them, in the
 * slot a track plays and in the layers it fills, and gives such a layer its
 * reference to the image; control does so only with the device closed. A
 * dropped object is freed once the callback has published a command posted
 * after the drop (le_retire_buffer's rule), and gives its reference back then.
 * An image goes with its last reference, which a performance capture may hold
 * on its own thread.
 */
#ifndef SEGNO_ENGINE_OWN_RATE_H
#define SEGNO_ENGINE_OWN_RATE_H

#include <stdint.h>

#include "engine_private.h"
#include "engine_read_head.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Positions between two recorded frames the table holds. */
#define LE_OWN_PHASES 512
/* Recorded frames each side of the filter at rates up to the device's. */
#define LE_OWN_HALF 32
/* The widest filter: 192 kHz on a 44.1 kHz device needs 280. A rate further
 * above the device's reads through this many, with a softer top end. */
#define LE_OWN_MAX_TAPS 288
/* The coefficient rows a track keeps: [0] for the plain read, the rest by
 * the low bits of the position a play head reads (a read at eight times the
 * speed spans nine). */
#define LE_OWN_HEAD_ROWS 16
#define LE_OWN_ROWS (1 + LE_OWN_HEAD_ROWS)

/* The coefficients for one cutoff. */
struct le_rate_table {
  struct le_rate_table* next;
  double cutoff; /* of the recorded rate: 1, or device / recorded below it */
  int32_t taps;  /* a multiple of 8 */
  float* row;    /* (LE_OWN_PHASES + 1) rows of `taps` */
};

/* The coefficients for one device frame of one image, kept while a track's
 * lanes and planes read the same frame. */
struct le_own_row {
  uint32_t image; /* le_own_image.id, 0 for none */
  int32_t p;      /* the device frame */
  int32_t first;  /* the first recorded frame of its window */
  int32_t taps;
  float w[LE_OWN_MAX_TAPS];
  /* The callback's rows: what was converted ahead of the track's play head
   * (engine_own_ahead.h), and its piece that this row read last. */
  struct le_ahead_track* ahead;
  uint32_t ahead_image;
  int32_t ahead_piece;
  uint32_t ahead_changes;
  const float* ahead_pcm; /* NULL: not there */
};

struct le_own_image {
  /* One for each slot that has it, and for each layer staged for a performance
   * capture. */
  _Atomic int32_t refs;
  /* Control: plan [mem_plan] of engine_memory.c drops [mem_refs] of the slots
   * that have it. */
  uint32_t mem_plan;
  int32_t mem_refs;
  uint32_t id;    /* never 0, never used twice: what le_own_row.image names */
  int32_t frames; /* recorded frames */
  int32_t len;    /* the device frames they stand for */
  int32_t rate;   /* the rate they were recorded at */
  int32_t lanes;  /* the lanes it has audio for are below this */
  int32_t ahead_places; /* le_own_ahead_places */
  const struct le_rate_table* table;
  /* Each lane's clean take: frames + taps of them, the last `taps` the first
   * ones again. NULL for a silent lane. */
  float* pcm[LE_MAX_LANES];
  /* And its heard image (#1713), left and right, where it has one. */
  float* plane[LE_HEARD_PLANES][LE_MAX_LANES];
};

/* The frames made from an image at once. Eight such pieces are the chunk an
 * undo layer is filled by (LE_DUB_CHUNK), so a byte marks a chunk's. */
#define LE_OWN_PIECE_SHIFT (LE_DUB_CHUNK_SHIFT - 3)
#define LE_OWN_PIECE (1 << LE_OWN_PIECE_SHIFT)

/* What a slot has of an image. */
struct le_own_slot {
  /* One of its references. NULL in a layer the callback has been given to
   * fill until a chunk arrives there with a piece missing. */
  struct le_own_image* _Atomic img;
  /* Alone: lanes whose heard image is their clean take, both sides: what
   * le_engine_heard_attach gave a dry take, in buffers a filed layer needs no
   * more (le_own_filed). */
  uint32_t dry_heard;
  /* Behind buffers: which pieces they hold, a byte for each of [chunks]
   * chunks. NULL: alone. Set and cleared while the callback cannot name the
   * slot. */
  _Atomic uint8_t* map;
  int32_t chunks;
  _Atomic int32_t a_made; /* how many pieces [map] marks */
  /* Which of those were converted for the loop to play from (engine_own_copy.h)
   * and not written since: they hold what the image does. A byte per chunk, NULL
   * before the first. The callback sets and clears it. */
  _Atomic uint8_t* _Atomic clean;
  _Atomic int32_t a_clean; /* how many pieces [clean] marks */
  /* Control: the buffers whose memory the copy brought, which counts as free
   * (le_own_copy_lent) until a pass asks for it. Bits as in a_unfilled. Then
   * whether all of the buffers are in memory for certain, whether that is being
   * given back, how far that is, and the block it waits for. */
  uint32_t lent;
  int resident;
  int giving;
  int gave_marks;
  uint64_t give_ticket;
  /* Which of the buffers hold no memory yet, for nothing has asked for their
   * pages: bit l is lane l's, bit LE_MAX_LANES + l both of its heard image's.
   * Control writes it. */
  _Atomic uint32_t a_unfilled;
  /* The pieces of lane l's clean take that control copied for its heard image
   * (le_own_attaching). */
  uint8_t* copied[LE_MAX_LANES];
  /* Control: whether own_count and a_own_images count it, and the retired
   * list. */
  int listed;
  struct le_own_slot* next_retired;
  uint64_t ticket;
};

/* One lane's audio in a slot, or one side of its heard image: the frames the
 * slot's buffer holds, and the image's for the rest. */
typedef struct le_own_view {
  const struct le_own_image* img;
  const float* pcm;           /* the image's recorded frames, NULL: silence */
  const float* made;          /* the slot's buffer */
  const _Atomic uint8_t* map; /* the pieces it holds, NULL: none */
  int32_t part;               /* which part of a converted piece [pcm] is */
} le_own_view;

/* What an image is made from. The audio is copied. */
typedef struct le_own_source {
  int32_t lanes;
  int32_t frames;                    /* recorded frames per lane */
  int32_t rate;                      /* the rate they were recorded at */
  int32_t len;                       /* the device frames they stand for */
  const float* pcm[LE_MAX_LANES];    /* `frames` each, NULL for a silent lane */
  const float* heard[LE_MAX_LANES];  /* `frames` (L, R) pairs, or NULL; only
                                      * for a lane that is not silent */
} le_own_source;

/* ---- control thread ---- */

/* An image of [frames] recorded frames that has no lane yet, nor a slot:
 * le_own_publish gives it one, or le_own_release frees it. NULL when the memory
 * for it cannot be had. */
struct le_own_image* le_own_begin(le_engine* e, int32_t frames, int32_t rate,
                                  int32_t len);

/* Gives [img], which no slot has yet, room for the clean take of lane [l], or for
 * its heard image; it has none there. Returns 0 when the memory cannot be
 * had. */
int le_own_add(struct le_own_image* img, int32_t l, int heard);

/* Puts [n] frames of [pcm], (L, R) pairs for a heard image, at frame [at] of
 * what le_own_add gave room for. They come in order, to the last frame, and
 * before a block can read the image. */
void le_own_put(struct le_own_image* img, int32_t l, int heard, int32_t at,
                const float* pcm, int32_t n);

/* An image of [src], whole. */
struct le_own_image* le_own_make(le_engine* e, const le_own_source* src);

/* le_own_add for the image alone in slot [slot] of an EMPTY track, which no
 * block reads. */
int le_own_stage(le_engine* e, int32_t ch, int32_t slot, int32_t l, int heard);

/* Makes [img] all the audio of slot [slot], and takes the caller's reference.
 * The caller holds the slot (an EMPTY track's, or one nothing names) and takes
 * its buffers from every lane. Returns 0, with nothing changed, when the memory
 * for it cannot be had. */
int le_own_publish(le_engine* e, int32_t ch, int32_t slot,
                   struct le_own_image* img);

/* Gives a slot that holds an image alone its buffers, untouched and with no
 * piece made, for the track to play it next: a pass may write them once their
 * pages are there (le_own_filled). The slot must be one the callback cannot
 * name. Nothing for any other slot. Returns 0
 * when the memory cannot be had: the slot is as it was, plays, and takes no
 * overdub. */
int le_own_open(le_engine* e, int32_t ch, int32_t slot);

/* For a slot of [frames] frames about to be posted as the shadow of a pass over
 * track [ch]: room for the marks of what the pass finds, on a track that has an
 * image. Returns 0 when the memory cannot be had. */
int le_own_shadow(le_engine* e, int32_t ch, int32_t slot, int32_t frames);

/* The layer in [slot] has come back from the callback: the image alone where no
 * piece of it is made, a slot like any other where all are. */
void le_own_filed(le_engine* e, int32_t ch, int32_t slot);

/* Lets go of the image behind every slot of [ch] whose buffers hold all of its
 * pieces by now. Not while a heard image is on its way to it, which copies the
 * pieces made meanwhile: the caller sees to that. Nothing while a layer that
 * needs an image is still to be filed: the callback may put it back
 * (le_dub_revert), it is not counted yet (a_own_images), and an Undo could make
 * it live in a block that began with none. */
void le_own_settle(le_engine* e, int32_t ch);

/* Makes image [ordinal] of an EMPTY track hold [src] at its own rate:
 * le_engine_import_layer's counterpart (engine_session.c), for every lane at
 * once and under the same rules; le_engine_finalize_history publishes the
 * track afterwards. LE_ERR_INVALID for an image at the device's rate, which
 * is le_engine_import_layer's, and LE_ERR_CAPACITY when the memory cannot be
 * had. An image that comes in blocks is le_engine_import_begin_own's. */
int32_t le_engine_import_own(le_engine* engine, int32_t channel,
                             int32_t ordinal, const le_own_source* src);

/* Lets go of what a slot has of an image: it is handed out for new audio, or
 * its content is replaced. Its buffers stay. A no-op for a slot without one.
 * A save that reads the slot gets it (le_hold_take_own); else it goes the way
 * of le_own_retire. */
void le_own_drop(le_engine* e, int32_t ch, int32_t slot);

/* The same for a slot no block can be reading any more: the memory is given
 * back now (engine_memory.h). */
void le_own_free(le_engine* e, int32_t ch, int32_t slot);

/* Frees [own], which no slot has any more, once no block can be reading it
 * (le_own_collect). */
void le_own_retire(le_engine* e, struct le_own_slot* own);

/* The bytes of audio an image holds. */
int64_t le_own_bytes(const struct le_own_image* img);

/* The bytes that filling the buffers of slot [slot] takes which le_own_open
 * gave it and whose pages nothing has asked for yet. 0 for any other slot. */
int64_t le_own_unfilled_bytes(const le_engine* e, int32_t ch, int32_t slot);

/* Those pages are there now: a pass may write the slot. */
void le_own_filled(le_engine* e, int32_t ch, int32_t slot);

/* Which buffers slot [slot] has: a_unfilled with none of them filled. */
uint32_t le_own_buffers(const le_engine* e, int32_t ch, int32_t slot);

/* How far lane [l]'s buffers of slot [slot] are filled for a loop at a rate of
 * its own: a lane that joined later has room for the longest take in them. */
int32_t le_own_fill_frames(const le_engine* e, int32_t ch, int32_t slot,
                           int32_t l);

/* Frames [from, from + n) of everything [img] holds, one after the other: each
 * lane's clean take, then its heard image's sides, as far as it has them. The
 * worker's half of a copy. */
void le_own_convert(const struct le_own_image* img, int32_t from, int32_t n,
                    float* out);

/* Piece [piece] of everything [img] holds, as the play head reads it
 * (engine_own_ahead.h): each part of each lane has its place in [out], the clean
 * take's where the lane has no heard image, and silence where it is silent. */
void le_own_convert_piece(const struct le_own_image* img, int32_t piece,
                          float* out);

/* How many of those [img] has. */
int32_t le_own_parts(const struct le_own_image* img);

/* Lane [l], which joins the track, has just got a buffer in slot [slot] whose
 * pages are not there yet. */
void le_own_joined(le_engine* e, int32_t ch, int32_t slot, int32_t l);

/* le_engine_heard_attach's copy of a clean take where an image is behind the
 * buffers of slot [slot]: the pieces they hold of lane [l]'s, into both sides of
 * its heard image. The callback copies those made later (le_own_attached).
 * Returns 0 when the memory for it cannot be had. */
int le_own_attaching(le_engine* e, int32_t ch, int32_t slot, int32_t l,
                     float* const plane[LE_HEARD_PLANES]);

/* Takes back the heard image lane [l] has in an image alone that was recorded
 * without one, as the lane, silent there and read by no block yet, joins the
 * track again. A no-op for any other slot. */
void le_own_detach(le_engine* e, int32_t ch, int32_t slot, int32_t l);

/* Frees what was dropped once no block can be reading it any more, or all of it
 * with [all] (the device closed). le_collect_retired calls it. */
void le_own_collect(le_engine* e, int all);

/* What every slot of every track has of an image, dropped and freed: the device
 * is closed. */
void le_own_free_all(le_engine* e);

/* The tables and rows, at the end of le_engine_destroy. */
void le_own_shutdown(le_engine* e);

/* Any thread that knows another reference stays meanwhile: one more. */
struct le_own_image* le_own_retain(struct le_own_image* img);

/* Any thread but the audio one: gives a reference back, and frees the image
 * with the last. */
void le_own_release(struct le_own_image* img);

/* ---- any slot, at the device's rate ---- */

/* What a slot has of an image, NULL for a slot like any other. */
static inline struct le_own_slot* le_own_at(const le_engine* e, int32_t ch,
                                            int32_t slot) {
  return slot < 0 || slot >= LE_POOL_SLOTS
             ? NULL
             : atomic_load_explicit(&((le_engine*)e)->own[ch][slot],
                                    memory_order_acquire);
}

static inline struct le_own_image* le_own_image_of(
    const struct le_own_slot* own) {
  return atomic_load_explicit(&((struct le_own_slot*)own)->img,
                              memory_order_acquire);
}

/* The pieces [len] frames take, the last one short. */
static inline int32_t le_own_pieces(int32_t len) {
  return (len + LE_OWN_PIECE - 1) >> LE_OWN_PIECE_SHIFT;
}

/* The image a slot is still read from, for all of its frames or for the pieces
 * its buffers do not hold. NULL when they hold everything. */
static inline const struct le_own_image* le_own_needs(
    const struct le_own_slot* own) {
  if (own == NULL) return NULL;
  const struct le_own_image* img = le_own_image_of(own);
  if (img == NULL) return NULL;
  return own->map == NULL || atomic_load_explicit(
                                 &((struct le_own_slot*)own)->a_made,
                                 memory_order_acquire) < le_own_pieces(img->len)
             ? img
             : NULL;
}

/* Whether what a slot holds is what its image does: nothing was written over it.
 * It can go back to the image alone. */
static inline int le_own_untouched(const struct le_own_slot* own) {
  struct le_own_slot* o = (struct le_own_slot*)own;
  if (o == NULL || le_own_image_of(o) == NULL) return 0;
  /* A piece is counted clean before it is counted made. */
  const int32_t made = atomic_load_explicit(&o->a_made, memory_order_acquire);
  return o->map == NULL ||
         made <= atomic_load_explicit(&o->a_clean, memory_order_acquire);
}

/* Whether slot [slot] is an image alone, with no buffer to write. */
static inline int le_own_alone(const le_engine* e, int32_t ch, int32_t slot) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  return own != NULL && own->map == NULL;
}

/* Which of a slot's buffers hold no memory yet (le_own_slot.a_unfilled). */
static inline uint32_t le_own_unfilled(const struct le_own_slot* own) {
  return own == NULL
             ? 0u
             : atomic_load_explicit(&((struct le_own_slot*)own)->a_unfilled,
                                    memory_order_acquire);
}

/* Whether no pass may write slot [slot] yet: it is an image alone, or the
 * memory for its buffers has not been had (le_own_open). */
static inline int le_own_unwritable(const le_engine* e, int32_t ch,
                                    int32_t slot) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  return own != NULL && (own->map == NULL || le_own_unfilled(own) != 0u);
}

/* Which of its buffers a pass has to ask the memory for: those, and what a copy
 * was lent. Control thread. */
static inline uint32_t le_own_owed(const struct le_own_slot* own) {
  return own == NULL ? 0u : le_own_unfilled(own) | own->lent;
}

/* How many of lane [l]'s buffers those are. */
static inline int le_own_owed_buffers(const struct le_own_slot* own,
                                      int32_t l) {
  const uint32_t u = le_own_owed(own) >> l;
  return (u & 1u ? 1 : 0) + ((u >> LE_MAX_LANES) & 1u ? LE_HEARD_PLANES : 0);
}

/* Whether lane [l] of an image alone has a heard image. */
static inline int le_own_heard(const struct le_own_slot* own, int32_t l) {
  return le_own_image_of(own)->plane[0][l] != NULL ||
         ((own->dry_heard >> l) & 1u);
}

/* Side [p] of the heard image of a lane that has one, NULL when that is
 * silent: the clean take where the lane was recorded without one. */
static inline const float* le_own_plane(const struct le_own_image* img, int p,
                                        int32_t l) {
  return img->plane[p][l] != NULL ? img->plane[p][l] : img->pcm[l];
}

/* Lane [l]'s clean take, or side [plane] of the heard image of a lane that has
 * one, in a slot that has [own] of the image [img]: [made] is the slot's buffer
 * of it, NULL when it has none. */
static inline le_own_view le_own_look(const struct le_own_slot* own,
                                      const struct le_own_image* img, int32_t l,
                                      int plane, const float* made) {
  const le_own_view v = {
      img, plane < 0 ? img->pcm[l] : le_own_plane(img, plane, l), made,
      made != NULL ? own->map : NULL,
      LE_MAX_LANES * (1 + plane) + l};
  return v;
}

/* The frames lane [l]'s slot [slot] can be read for: its buffer's, or the
 * device frames its image stands for. 0 when it holds neither. */
int32_t le_slot_frames(const le_engine* e, int32_t ch, int32_t l,
                       int32_t slot);

/* Whether that slot has a heard image, in either form. */
int le_slot_heard(const le_engine* e, int32_t ch, int32_t l, int32_t slot);

/* What le_slot_read reads. */
#define LE_SLOT_CLEAN -1
#define LE_SLOT_HEARD_L 0
#define LE_SLOT_HEARD_R 1

/* Frames [from, from + n) of lane [l]'s slot [slot], at the device's rate,
 * into out[0], out[stride], ... The range must lie inside le_slot_frames.
 * Returns 0, and writes nothing, for a slot that holds no such audio. Not
 * for the audio thread: a converted frame costs about 0.1 us on the
 * console. */
int le_slot_read(const le_engine* e, int32_t ch, int32_t l, int32_t slot,
                 int plane, int32_t from, int32_t n, float* out,
                 int32_t stride);

/* The same of [count] views of one image, for a holder of a reference to it on
 * any thread: frame from + j of view k into out[j * stride + k]. Reading them
 * together is much cheaper than one after the other. */
void le_own_read(const le_own_view* view, int32_t count, int32_t from,
                 int32_t n, float* out, int32_t stride);

/* The time a frame le_slot_read converts takes, in frames it copies: for
 * the callers that budget what they read per tick. */
#define LE_OWN_READ_COST 64

/* That of a frame of slot [slot]. */
static inline int32_t le_slot_read_cost(const le_engine* e, int32_t ch,
                                        int32_t slot) {
  return le_own_needs(le_own_at(e, ch, slot)) != NULL ? LE_OWN_READ_COST : 1;
}

/* ---- audio thread ---- */

/* The callback's half of le_engine_heard_attach: lane [l] gets [plane], which
 * control has copied its clean take in [slot] into, and here the pieces made
 * since. */
void le_own_attached(le_engine* e, int32_t ch, int32_t slot, int32_t l,
                     float* const plane[LE_HEARD_PLANES]);

/* Makes every piece that holds one of the [n] frames of slot [slot] from [from]
 * on and is still missing in its buffers, on [lanes] lanes: what is about to be
 * written there. Returns how many it made. Nothing for a slot that needs no
 * image. */
int32_t le_own_fill(le_engine* e, int32_t ch, int32_t slot, int32_t lanes,
                    int32_t from, int32_t n);

/* Puts what le_own_convert made of image [id] at [from], whole chunks, into the
 * live slot of [ch], where that is still played from it: the pieces its buffers
 * do not hold. */
void le_own_take_in(le_engine* e, int32_t ch, uint32_t id, int32_t from,
                    int32_t n, const float* parts);

/* Before the chunks (LE_DUB_CHUNK) that the [n] frames from [at] on are, whole
 * ones, are copied on [lanes] lanes from slot [from] to slot [to], one of them
 * the live one and the other a layer of it: from here on [to] holds the pieces
 * of them [from] does. Nothing for two slots like any other. */
void le_own_before_copy(le_engine* e, int32_t ch, int32_t lanes, int32_t from,
                        int32_t to, int32_t at, int32_t n);

/* Device frame [p] of [view], with the coefficients in or put into rows[0]. A
 * frame past the image is silent. */
float le_own_sample(struct le_own_row* rows, const le_own_view* view,
                    int32_t p);

/* le_head_read of the same, over [len] frames: the converted frames around
 * [index], and the line between them. */
float le_own_head_read(struct le_own_row* rows, const le_own_view* view,
                       int32_t len, const le_read_head* h, double index);

/* [n] samples of [view] at device frames i, i + by, ... on a loop of [len],
 * those the image has read straight off the recorded frames with a line between
 * them. For the pitch bridge's search, which compares thousands of samples in
 * one frame: it needs their shape, not their top octave. */
void le_own_gather(const le_own_view* view, int32_t len, int64_t i, int64_t by,
                   int32_t n, float* out);

/* Where a track's lanes read this frame, as mix_tracks_frame worked it out
 * for a buffer. */
typedef struct le_own_frame {
  /* The live slot, and what it has of an image it still needs
   * (le_own_frame_at). */
  int32_t slot;
  const struct le_own_slot* own;
  const struct le_own_image* img;
  int32_t plain;      /* the index of the plain read */
  double head_i;      /* the play head's, or negative: the plain read */
  int32_t src_n;      /* the length the heads run over */
  double turn_i;      /* a turn window's old head's index, or negative */
  float turn_x;       /* and the new head's share, then the old one's */
  float turn_y;
  int sounding;       /* playing or overdubbing */
  int tail_head;      /* a Stop's fade-out reads through the play head */
  int32_t tail_len;
  double tail_at;     /* and its index */
  int bridging;       /* LE_BRIDGE_NEW, LE_BRIDGE_OLD: heads on the bridge */
  int64_t bridge_pos; /* the song position its grains step at */
  uint32_t clock;     /* the engine frame */
} le_own_frame;

/* Puts live slot [slot] of track [t] into [at] when it still needs its image.
 * Returns 0 for any other: its buffers have all there is to read. */
int le_own_frame_at(const le_engine* e, int t, int32_t slot, le_own_frame* at);

/* A lane's clean take this frame, from such a slot, while the track sounds, and
 * at the place its Stop's fade-out reads: what the mixer reads of a buffer.
 * They step the grains of a lane on the pitch bridge, so each runs once per
 * lane and frame. */
float le_own_mix_clean(le_engine* e, int t, int l, const le_own_frame* at);
float le_own_mix_tail(le_engine* e, int t, int l, const le_own_frame* at);

/* The same of side [p] of the lane's heard image, after those two. */
float le_own_heard_clean(const le_engine* e, int t, int l, int p,
                         const le_own_frame* at);
float le_own_heard_tail(const le_engine* e, int t, int l, int p,
                        const le_own_frame* at);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_OWN_RATE_H */
