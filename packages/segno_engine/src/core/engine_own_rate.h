/*
 * engine_own_rate.h — a recorded image kept at the rate it was recorded at
 * (SEG-288, docs/plan/2026-12-25-feat-session-sample-rate-conversion-plan.md).
 *
 * The engine always runs at the device's rate. A session recorded at another
 * one is not converted: each of its images (a loop, an Undo layer) stays in
 * memory as recorded, and is converted as it is read. So opening one needs
 * no more memory than its files, and is never refused for it.
 *
 * THE OBJECT. le_own_image holds every lane of one image: `frames` recorded
 * frames that stand for `len` frames of the device. Device frame p is the
 * recorded audio at p * frames / len, so a loop's grid is exact at the
 * device's rate whatever the two rates are. It belongs to a slot of its
 * track's pool, in place of the lanes' buffers: while own_image[track][slot]
 * is set, pool[slot] is NULL on every lane, so code that knows only the pool
 * finds nothing there. It can play silence or refuse; it cannot play the
 * audio at the wrong speed.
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
 * are the same samples.
 *
 * Between two device frames (half speed, a changed tempo, a grain of the
 * pitch bridge) the engine draws a straight line. le_own_head_read does the
 * same between two converted frames, so a loop sounds the same through the
 * filter as from a converted copy.
 *
 * THREADS. An image is immutable from le_own_publish on, but for the two
 * masks at its end. Control publishes and drops it; the callback loads it
 * once per frame and lane. A dropped one is freed once the callback has
 * published a command posted after the drop (le_retire_buffer's rule), and
 * by the last of its references, which a performance capture may hold on its
 * own thread.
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
};

struct le_own_image {
  /* Control holds one while the image is published or waits to be freed; a
   * layer staged for a performance capture holds one more. */
  _Atomic int32_t refs;
  uint32_t id;    /* never 0, never used twice: what le_own_row.image names */
  int32_t frames; /* recorded frames */
  int32_t len;    /* the device frames they stand for */
  int32_t rate;   /* the rate they were recorded at */
  const struct le_rate_table* table;
  /* Each lane's clean take: frames + taps of them, the last `taps` the first
   * ones again. NULL for a silent lane. */
  float* pcm[LE_MAX_LANES];
  /* And its heard image (#1713), left and right, where it has one. */
  float* plane[LE_HEARD_PLANES][LE_MAX_LANES];
  /* Lanes whose heard image is their clean take, both sides: a dry take
   * le_engine_heard_attach gave one (le_own_attach). */
  _Atomic uint32_t a_dry_heard;
  /* Lanes silenced since: a Bounce that adds a lane silences the live image
   * of it (control, before the command that lets the callback read it). */
  _Atomic uint32_t a_silent;
  /* Control: the retired list. */
  struct le_own_image* next_retired;
  uint64_t ticket;
};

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

/* An image of [src], not yet any slot's: le_own_publish gives it one, or
 * le_own_release frees it. NULL when the memory for it cannot be had. */
struct le_own_image* le_own_make(le_engine* e, const le_own_source* src);

/* Makes [img] slot [slot]'s. The caller holds the slot's audio (an EMPTY
 * track's, or a slot nothing names) and has dropped the slot's buffers on
 * every lane. */
void le_own_publish(le_engine* e, int32_t ch, int32_t slot,
                    struct le_own_image* img);

/* Makes image [ordinal] of an EMPTY track hold [src] at its own rate:
 * le_engine_import_layer's counterpart (engine_session.c), for every lane at
 * once and under the same rules; le_engine_finalize_history publishes the
 * track afterwards. LE_ERR_INVALID for an image at the device's rate, which
 * is le_engine_import_layer's, and LE_ERR_CAPACITY when the memory cannot be
 * had. */
int32_t le_engine_import_own(le_engine* engine, int32_t channel,
                             int32_t ordinal, const le_own_source* src);

/* Drops the image of a slot that is handed out for new audio, or whose
 * content is replaced. A no-op for a slot without one. The callback may still
 * be reading it: it is freed later (le_own_collect). */
void le_own_drop(le_engine* e, int32_t ch, int32_t slot);

/* Silences lane [l], which no block reads yet, in a slot's image: what a
 * buffer of that lane is cleared for. A no-op for a slot without one. */
void le_own_silence(le_engine* e, int32_t ch, int32_t slot, int32_t l);

/* Frees the dropped images no block can be reading any more, or all of them
 * with [all] (the device closed). le_collect_retired calls it. */
void le_own_collect(le_engine* e, int all);

/* Every image of every track, dropped and freed: the device is closed. */
void le_own_free_all(le_engine* e);

/* The tables and rows, at the end of le_engine_destroy. */
void le_own_shutdown(le_engine* e);

/* A layer staged for a performance capture keeps its image. */
struct le_own_image* le_own_retain(struct le_own_image* img);

/* Any thread but the audio one: gives a reference back, and frees the image
 * with the last. */
void le_own_release(struct le_own_image* img);

/* ---- any slot, at the device's rate ---- */

/* The image of a slot, NULL when it holds none. */
static inline struct le_own_image* le_own_at(const le_engine* e, int32_t ch,
                                             int32_t slot) {
  return slot < 0 || slot >= LE_POOL_SLOTS
             ? NULL
             : atomic_load_explicit(&((le_engine*)e)->own_image[ch][slot],
                                    memory_order_acquire);
}

/* Bit [l] of one of an image's masks. */
static inline int le_own_bit(const _Atomic uint32_t* mask, int32_t l) {
  return (atomic_load_explicit((_Atomic uint32_t*)mask, memory_order_relaxed) >>
          l) &
         1u;
}

/* A lane's clean take in an image, NULL when it is silent. */
static inline const float* le_own_pcm(const struct le_own_image* img,
                                      int32_t l) {
  return le_own_bit(&img->a_silent, l) ? NULL : img->pcm[l];
}

/* Whether a lane of an image has a heard image. */
static inline int le_own_heard(const struct le_own_image* img, int32_t l) {
  return le_own_bit(&img->a_dry_heard, l) ||
         (img->plane[0][l] != NULL && !le_own_bit(&img->a_silent, l));
}

/* Side [p] of the heard image of a lane that has one, NULL when that is
 * silent. */
static inline const float* le_own_plane(const struct le_own_image* img, int p,
                                        int32_t l) {
  return img->plane[p][l] != NULL && !le_own_bit(&img->a_silent, l)
             ? img->plane[p][l]
             : le_own_pcm(img, l);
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

/* The same of an image alone, for a holder of a reference on any thread:
 * frame from + j of pcm[k] into out[j * stride + k]. Each of the [count] is
 * one of the image's lanes or planes, NULL for silence. Reading them together
 * is much cheaper than one after the other. */
void le_own_read(const struct le_own_image* img, const float* const* pcm,
                 int32_t count, int32_t from, int32_t n, float* out,
                 int32_t stride);

/* The time a frame le_slot_read converts takes, in frames it copies: for
 * the callers that budget what they read per tick. */
#define LE_OWN_READ_COST 64

/* ---- audio thread ---- */

/* The callback's half of le_engine_heard_attach: lane [l]'s heard image in
 * [slot] is its clean take from here on. Returns 0 where the slot holds no
 * image at its own rate, or the lane has a heard one already. */
int le_own_attach(le_engine* e, int32_t ch, int32_t slot, int32_t l);

/* Device frame [p] of [pcm], a lane or plane of [img] (NULL: silence), with
 * the coefficients in or put into rows[0]. A frame past the image is
 * silent. */
float le_own_sample(struct le_own_row* rows, const struct le_own_image* img,
                    const float* pcm, int32_t p);

/* le_head_read of the same, over [len] frames: the converted frames around
 * [index], and the line between them. */
float le_own_head_read(struct le_own_row* rows, const struct le_own_image* img,
                       const float* pcm, int32_t len, const le_read_head* h,
                       double index);

/* [n] samples of [pcm] at device frames i, i + by, ... on a loop of [len],
 * read straight off the recorded frames with a line between them. For the
 * pitch bridge's search, which compares thousands of samples in one frame:
 * it needs their shape, not their top octave. */
void le_own_gather(const struct le_own_image* img, const float* pcm,
                   int32_t len, int64_t i, int64_t by, int32_t n, float* out);

/* Where a track's lanes read this frame, as mix_tracks_frame worked it out
 * for a buffer. */
typedef struct le_own_frame {
  int sounding;       /* playing or overdubbing */
  int32_t plain;      /* the index of the plain read */
  double head_i;      /* the play head's, or negative: the plain read */
  int32_t src_n;      /* the length the heads run over */
  double turn_i;      /* a turn window's old head's index, or negative */
  float turn_x;       /* and the new head's share, then the old one's */
  float turn_y;
  float pg;           /* the play gain */
  int tail;           /* whether a Stop's fade-out sounds, ... */
  int tail_head;      /* ... whether through the play head, ... */
  int32_t tail_len;
  double tail_at;     /* ... its index and its gain */
  float tg;
  int bridging;       /* LE_BRIDGE_NEW, LE_BRIDGE_OLD: heads on the bridge */
  int64_t bridge_pos; /* the song position its grains step at */
  uint32_t clock;     /* the engine frame */
} le_own_frame;

/* A lane's clean take this frame, from its track's live image: what the mixer
 * makes of a buffer up to and with the Stop's fade-out, play gain in. Steps
 * the grains of a lane on the pitch bridge, so it runs once per lane and
 * frame. */
float le_own_mix_clean(le_engine* e, int t, int l,
                       const struct le_own_image* img, const le_own_frame* at);

/* The same of side [p] of the lane's heard image, after le_own_mix_clean. */
float le_own_mix_heard(le_engine* e, int t, int l,
                       const struct le_own_image* img, int p,
                       const le_own_frame* at);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_OWN_RATE_H */
