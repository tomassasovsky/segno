/* engine_image.c — see engine_image.h. */
#include "engine_image.h"

#include <stdlib.h>
#include <string.h>

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_memory.h"
#include "engine_own_rate.h"
#include "rt_alloc.h"

_Static_assert(LE_IMAGE_BUFFERS == 1 + LE_HEARD_PLANES,
               "an entry has every buffer of a lane");

/* The callback may be writing what is read here; le_image_find says afterwards
 * whether it was, and then it is read again elsewhere. */
#if defined(__GNUC__)
#define LE_IMAGE_RACY __attribute__((noinline, no_sanitize_thread))
#else
#define LE_IMAGE_RACY
#endif

static le_image_source* le_image_now(const le_staged_layer* y) {
  return atomic_load_explicit(&y->source, memory_order_relaxed);
}

static le_image_bufs* le_image_last(le_image_source* s) {
  return &s->part[s->parts - 1];
}

/* ---- any thread ---- */

#ifdef LE_NATIVE_TESTS
void (*_Atomic le_test_image_hook)(void*) = NULL;
void (*_Atomic le_test_image_find_hook)(void*) = NULL;
void* _Atomic le_test_image_ctx = NULL;
#define LE_IMAGE_TEST(hook)                    \
  do {                                         \
    if (hook != NULL) hook(le_test_image_ctx); \
  } while (0)
#else
#define LE_IMAGE_TEST(hook) ((void)0)
#endif

static int le_image_has(const uint32_t* map, int32_t c) {
  return (int)((map[c >> 5] >> (c & 31)) & 1u);
}

/* One buffer of an entry: lane [l]'s clean take (0) or a side of its heard
 * image. */
typedef struct le_image_column {
  int32_t l;
  int b;
} le_image_column;

/* What has a chunk: a part of the source, or the track's first shadow. */
typedef struct le_image_place {
  const le_image_bufs* part;
  const le_dub_saved* saved;
} le_image_place;

/* The shadow that [y] is read with while it is covered, or NULL. */
static const le_dub_saved* le_image_shadow_of(const le_staged_layer* y) {
  return atomic_load_explicit(
      atomic_load_explicit(&y->first_saved, memory_order_relaxed),
      memory_order_acquire);
}

/* Where chunk [c] of [y] is, of the clean takes or of the heard images. */
static le_image_place le_image_find(const le_staged_layer* y,
                                    const le_image_source* s, int heard,
                                    int32_t c) {
  LE_IMAGE_TEST(le_test_image_find_hook);
  const int last = s->parts - 1;
  for (int i = 0; i < last; ++i) {
    if (le_image_has(s->part[i].chunks[heard], c)) {
      return (le_image_place){&s->part[i], NULL};
    }
  }
  if (atomic_load_explicit(&y->covered, memory_order_acquire)) {
    const le_dub_saved* f = le_image_shadow_of(y);
    /* Which loop first: the shadow may be given to a pass over this one between
     * the two, and its map holds nothing of the loop before by then. */
    const int same =
        f != NULL && atomic_load_explicit(&f->from, memory_order_acquire) ==
                         s->part[last].buf[0][0];
    LE_IMAGE_TEST(le_test_image_find_hook);
    if (same &&
        ((atomic_load_explicit(&f->map[heard][c >> 5], memory_order_acquire) >>
          (c & 31)) & 1u)) {
      return (le_image_place){NULL, f};
    }
  }
  return (le_image_place){&s->part[last], NULL};
}

/* NULL when a shadow was given other buffers since: then the source is another
 * one too, and what was read of this one is dropped (le_image_read). */
static const float* le_image_buf(le_image_place in, le_image_column col) {
  return in.part != NULL
             ? in.part->buf[col.l][col.b]
             : atomic_load_explicit(&in.saved->buf[col.l][col.b],
                                    memory_order_acquire);
}

static LE_IMAGE_RACY void le_image_take_frames(const float* from, int32_t n,
                                               float* out, int32_t stride) {
  for (int32_t i = 0; i < n; ++i) out[(size_t)i * (size_t)stride] = from[i];
}

/* Fills [out], a row per frame, with the [n] frames of [cols] from [from] on,
 * which are in one chunk. Without [own] only what the buffers hold is right. */
static void le_image_chunk(const le_staged_layer* y, const le_image_source* s,
                           const le_image_column* cols, int32_t count,
                           int32_t from, int32_t n, float* out, int own) {
  const int heard = cols[0].b > 0;
  const int32_t c = from >> LE_DUB_CHUNK_SHIFT;
  uint8_t made = UINT8_MAX;
  if (own && y->own != NULL) {
    made = y->own_map != NULL
               ? atomic_load_explicit(&y->own_map[c], memory_order_relaxed)
               : 0u;
    if (made != UINT8_MAX) {
      le_own_view view[LE_HEARD_PLANES * LE_MAX_LANES];
      for (int32_t k = 0; k < count; ++k) {
        const int32_t l = cols[k].l;
        const int b = cols[k].b;
        view[k] = (le_own_view){
            y->own, b == 0 ? y->own->pcm[l] : le_own_plane(y->own, b - 1, l),
            NULL, NULL};
      }
      le_own_read(view, count, from, n, out, count);
    }
  }
  if (made == 0u) return;
  le_image_place got = {NULL, NULL};
  for (;;) {
    const le_image_place in = le_image_find(y, s, heard, c);
    /* Nothing was written there before it was read. */
    if (in.part == got.part && in.saved == got.saved) return;
    got = in;
    if (own) LE_IMAGE_TEST(le_test_image_hook);
    for (int32_t at = from; at < from + n;) {
      int32_t end = (at | (LE_OWN_PIECE - 1)) + 1;
      if (end > from + n) end = from + n;
      if ((made >> ((at >> LE_OWN_PIECE_SHIFT) & 7)) & 1u) {
        for (int32_t k = 0; k < count; ++k) {
          const float* const buf = le_image_buf(in, cols[k]);
          if (buf == NULL) return;
          le_image_take_frames(buf + at, end - at,
                               out + (size_t)(at - from) * (size_t)count + k,
                               count);
        }
      }
      at = end;
    }
    atomic_thread_fence(memory_order_acquire);
  }
}

/* ---- control thread ---- */

/* Lets go of [p], which no thread reads from here on, unless it is reading now
 * (le_image_take). The caller has put another source in its place, or given the
 * image up, and may write these buffers next with plain stores. The fence keeps
 * those behind that: its pair is the acquire fence in le_image_read, so who read
 * any of them sees the new source, or `lost`, and drops what it read. */
static void le_image_let_go(le_engine* e, int32_t ch, le_image_bufs* p) {
  atomic_thread_fence(memory_order_release);
  if (p->in_slot) e->tracks[ch].held[p->slot]--;
  p->in_slot = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
      const int ours = (p->ours[l] >> b) & 1;
      p->ours[l] &= (uint8_t)~(1u << b);
      /* Retired: the block that runs may still read what was live. */
      if (ours) le_retire_buffer(e, (float*)p->buf[l][b]);
    }
  }
}

static void le_image_free(le_engine* e, le_staged_layer* y) {
  if (e->perf.kept[y->channel] == y) e->perf.kept[y->channel] = NULL;
  if (e->perf.cut[y->channel] == y) e->perf.cut[y->channel] = NULL;
  le_image_source* s = le_image_now(y);
  atomic_store_explicit(&y->source, NULL, memory_order_relaxed);
  for (int i = 0; s != NULL && i < s->parts; ++i) {
    le_image_let_go(e, y->channel, &s->part[i]);
  }
  while (s != NULL) {
    le_image_source* const before = s->before;
    free(s->chunks);
    free(s);
    s = before;
  }
  if (y->own != NULL) le_own_release(y->own);
  free((void*)y->own_map);
  free(y);
}

static le_image_source* le_image_source_of(int parts) {
  le_image_source* const s = (le_image_source*)calloc(
      1, sizeof(*s) + (size_t)parts * sizeof(s->part[0]));
  if (s != NULL) s->parts = parts;
  return s;
}

/* A source to put in place of [y]'s: the same parts, and room for [more]. */
static le_image_source* le_image_next(const le_staged_layer* y, int more) {
  le_image_source* const was = le_image_now(y);
  le_image_source* const s = le_image_source_of(was->parts + more);
  if (s == NULL) return NULL;
  memcpy(s->part, was->part, (size_t)was->parts * sizeof(s->part[0]));
  s->before = was;
  return s;
}

/* The writer reads [s] from here on. What it was reading it drops if this comes
 * before it is done with it (le_image_read). */
static void le_image_put(le_staged_layer* y, le_image_source* s) {
  atomic_store_explicit(&y->source, s, memory_order_seq_cst);
  atomic_store_explicit(&y->covered, 0, memory_order_release);
}

/* Points [y] at the audio of its slot. */
static int le_image_look(le_engine* e, le_staged_layer* y) {
  const int32_t ch = y->channel;
  const struct le_own_slot* own = le_own_at(e, ch, y->slot);
  const int untouched = le_own_untouched(own);
  if (untouched || le_own_needs(own) != NULL) {
    struct le_own_image* img = le_own_image_of(own);
    if (img->len < y->frame_count) return 0;
    y->own = le_own_retain(img);
    for (int32_t l = 0; l < y->lane_count; ++l) {
      if (le_slot_heard(e, ch, l, y->slot)) y->heard_mask |= 1u << l;
    }
    if (untouched) return 1; /* nothing changes an image */
    const int32_t chunks = le_dub_chunks(y->frame_count);
    y->own_map = (_Atomic uint8_t*)malloc((size_t)chunks);
    if (y->own_map == NULL) return 0;
    /* The marks first: what they name was there before them. */
    for (int32_t c = 0; c < chunks; ++c) {
      atomic_init(&y->own_map[c],
                  atomic_load_explicit(&own->map[c], memory_order_acquire));
    }
  }
  le_image_bufs* const p = le_image_now(y)->part;
  for (int32_t l = 0; l < y->lane_count; ++l) {
    float* buf[LE_IMAGE_BUFFERS];
    const int have = le_lane_slot_buffers(e, ch, l, y->slot, buf);
    if (y->own == NULL && have > 1) y->heard_mask |= 1u << l;
    const int want = (y->heard_mask >> l) & 1u ? LE_IMAGE_BUFFERS : 1;
    if (have != want ||
        e->tracks[ch].lanes[l].pool_cap[y->slot] < y->frame_count ||
        (have > 1 && e->heard[ch][l].cap[y->slot] < y->frame_count)) {
      return 0;
    }
    for (int b = 0; b < have; ++b) p->buf[l][b] = buf[b];
  }
  p->slot = y->slot;
  p->in_slot = 1;
  e->tracks[ch].held[y->slot]++;
  return 1;
}

le_staged_layer* le_image_new(le_engine* e, int32_t ch, int32_t slot,
                              int32_t frames) {
  le_staged_layer* y = (le_staged_layer*)calloc(1, sizeof(*y));
  le_image_source* s = le_image_source_of(1);
  if (y == NULL || s == NULL) {
    free(y);
    free(s);
    return NULL;
  }
  atomic_store_explicit(&y->source, s, memory_order_relaxed);
  y->channel = ch;
  y->slot = slot;
  y->frame_count = frames;
  y->lane_count = le_lanes_active(&e->tracks[ch]);
  atomic_store_explicit(&y->first_saved, &e->tracks[ch].a_first_saved,
                        memory_order_relaxed);
  y->next = e->perf.images;
  e->perf.images = y;
  if (le_image_look(e, y)) return y;
  le_image_drop(e, y);
  return NULL;
}

void le_image_drop(le_engine* e, le_staged_layer* y) {
  le_staged_layer** at = &e->perf.images;
  while (*at != y) at = &(*at)->next;
  *at = y->next;
  le_image_free(e, y);
}

/* How many frames at the end of buffer [b] of lane [l] [y] has still to read: 0
 * for a buffer that it has none of. */
static int32_t le_image_left(const le_staged_layer* y, int32_t l, int b) {
  if (le_image_last(le_image_now(y))->buf[l][b] == NULL) return 0;
  const int64_t to = (b > 0 ? 2 : 1) * (int64_t)y->frame_count;
  const int64_t left = to - atomic_load_explicit(&y->at, memory_order_acquire);
  return left <= 0                ? 0
         : left > y->frame_count ? y->frame_count
                                 : (int32_t)left;
}

/* Copies what [y] has still to read, and lets go of everything else. Without
 * the memory for it the image is lost, and counted as a layer overrun. One that
 * may never be written (perf.kept, perf.cut) is given up instead. */
static void le_image_copy(le_engine* e, le_staged_layer* y) {
  const int kept = e->perf.kept[y->channel] == y ||
                   e->perf.cut[y->channel] == y;
  le_image_source* const s = le_image_now(y);
  le_image_source* const to = kept ? NULL : le_image_next(y, 0);
  const int32_t len = y->frame_count;
  int64_t frames = 0;
  for (int32_t l = 0; l < y->lane_count; ++l) {
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) frames += le_image_left(y, l, b);
  }
  int ok = to != NULL &&
           (frames == 0 || le_mem_ask_copy(e, y->channel,
                                           frames * (int64_t)sizeof(float)) ==
                               LE_OK);
  le_image_bufs copy = {.slot = -1};
  for (int32_t l = 0; l < y->lane_count; ++l) {
    for (int b = 0; ok && b < LE_IMAGE_BUFFERS; ++b) {
      int32_t at = len - le_image_left(y, l, b);
      if (at == len) continue;
      /* A mapping: what the writer is past is never touched, and costs nothing. */
      float* const buf = (float*)le_rt_alloc((size_t)len * sizeof(float));
      copy.buf[l][b] = buf;
      ok = buf != NULL;
      if (!ok) break;
      copy.ours[l] |= (uint8_t)(1u << b);
      copy.apart[l] = copy.ours[l];
      while (at < len) {
        int32_t end = (at | (LE_DUB_CHUNK - 1)) + 1;
        if (end > len) end = len;
        le_image_chunk(y, s, &(le_image_column){l, b}, 1, at, end - at,
                       buf + at, 0);
        at = end;
      }
    }
  }
  if (ok) {
    to->parts = 1;
    to->part[0] = copy;
    le_image_put(y, to);
  } else {
    free(to);
    for (int32_t l = 0; l < y->lane_count; ++l) {
      for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
        le_rt_free((float*)copy.buf[l][b]);
      }
    }
    /* Before the writer could see anything else in the buffers. */
    atomic_store_explicit(&y->lost, 1, memory_order_seq_cst);
    atomic_store_explicit(&y->covered, 0, memory_order_release);
    atomic_fetch_add_explicit(&e->a_perf_layer_overruns, kept ? 0u : 1u,
                              memory_order_relaxed);
  }
  for (int i = 0; i < s->parts; ++i) {
    le_image_let_go(e, y->channel, &s->part[i]);
  }
}

static int le_image_open(const le_staged_layer* y, int32_t ch) {
  return y->channel == ch &&
         !atomic_load_explicit(&y->done, memory_order_acquire) &&
         !atomic_load_explicit(&y->lost, memory_order_relaxed);
}

/* Whether shadow [f] was filled from the buffers that [y] reads. */
static int le_image_saved_by(const le_staged_layer* y, const le_dub_saved* f) {
  return f != NULL && atomic_load_explicit(&y->covered, memory_order_relaxed) &&
         atomic_load_explicit(&f->from, memory_order_relaxed) ==
             le_image_last(le_image_now(y))->buf[0][0];
}

/* Whether [y] is read with the one shadow that a Clear or a Stop found
 * (le_track.a_cut_saved), whatever shadows follow it. */
static int le_image_is_cut(const le_engine* e, const le_staged_layer* y) {
  return atomic_load_explicit(&y->first_saved, memory_order_relaxed) ==
         &e->tracks[y->channel].a_cut_saved;
}

/* Whether [y] reads anything in [slot] of its track, or in any slot with -1. */
static int le_image_reads(const le_staged_layer* y, int32_t slot) {
  const le_image_source* s = le_image_now(y);
  for (int i = 0; i < s->parts; ++i) {
    if (s->part[i].in_slot && (slot < 0 || s->part[i].slot == slot)) return 1;
  }
  const le_dub_saved* f = le_image_shadow_of(y);
  return slot >= 0 && le_image_saved_by(y, f) &&
         atomic_load_explicit(&f->slot, memory_order_relaxed) == slot;
}

void le_image_before_write(le_engine* e, int32_t ch, int32_t slot) {
  /* With a command on its way another slot may be the live one by then. */
  const int any = slot < 0 && !le_commands_applied(e);
  if (slot < 0 && !any) slot = load_i32(&e->tracks[ch].lanes[0].a_live);
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (le_image_open(y, ch) && le_image_reads(y, slot)) le_image_copy(e, y);
  }
}

/* Shadow [f] was posted before anyone knew that [y] would be read with it
 * (perf.cut), and may lack buffers that [y] has. A heard image that it does not
 * hold is gone, and [y] goes on without it, as a layer that has none: counted,
 * for the clean take alone is less than what was heard. Returns 0 when [y] is
 * lost. */
static int le_image_match_cut(le_engine* e, le_staged_layer* y,
                              const le_dub_saved* f) {
  const int32_t slot = atomic_load_explicit(&f->slot, memory_order_relaxed);
  le_image_bufs* const p = le_image_last(le_image_now(y));
  for (int32_t l = 0; l < y->lane_count; ++l) {
    if (p->buf[l][0] == NULL) continue;
    if (atomic_load_explicit(&f->buf[l][0], memory_order_relaxed) == NULL ||
        e->tracks[y->channel].lanes[l].pool_cap[slot] < y->frame_count) {
      atomic_store_explicit(&y->lost, 1, memory_order_seq_cst);
      atomic_store_explicit(&y->covered, 0, memory_order_release);
      return 0;
    }
    if (!((y->heard_mask >> l) & 1u) ||
        (atomic_load_explicit(&f->buf[l][1], memory_order_relaxed) != NULL &&
         e->heard[y->channel][l].cap[slot] >= y->frame_count)) {
      continue;
    }
    y->heard_mask &= ~(1u << l);
    for (int b = 1; b < LE_IMAGE_BUFFERS; ++b) p->buf[l][b] = NULL;
    atomic_fetch_add_explicit(&e->a_perf_layer_overruns, 1u,
                              memory_order_relaxed);
  }
  return 1;
}

/* Has [y] read what shadow [f] holds from that slot, whatever becomes of the
 * rest: [all] of it, or the chunks [f] has, which no pass adds to any more. */
static void le_image_keep_saved(le_engine* e, le_staged_layer* y,
                                const le_dub_saved* f, int all) {
  if (e->perf.cut[y->channel] == y && !le_image_match_cut(e, y, f)) return;
  const int32_t chunks = le_dub_chunks(y->frame_count);
  const size_t words = le_dub_map_words(y->frame_count);
  const int heard = y->heard_mask != 0u;
  if (!all) {
    all = 1;
    for (int32_t c = 0; c < chunks && all; ++c) {
      all = le_dub_map_has(f->map[0], c) &&
            (!heard || le_dub_map_has(f->map[1], c));
    }
  }
  le_image_source* const was = le_image_now(y);
  le_image_source* const s = le_image_next(y, !all);
  if (s != NULL && !all) {
    s->chunks = (uint32_t*)malloc(2u * words * sizeof(uint32_t));
  }
  if (s == NULL || (!all && s->chunks == NULL)) {
    free(s);
    le_image_copy(e, y);
    return;
  }
  le_image_bufs p = {.slot = atomic_load_explicit(&f->slot,
                                                  memory_order_relaxed),
                     .in_slot = 1};
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
      if (le_image_last(was)->buf[l][b] == NULL) continue; /* not [y]'s */
      p.buf[l][b] = atomic_load_explicit(&f->buf[l][b], memory_order_relaxed);
    }
  }
  e->tracks[y->channel].held[p.slot]++;
  if (all) {
    *le_image_last(s) = p;
  } else {
    for (int k = 0; k < 2; ++k) {
      p.chunks[k] = s->chunks + (size_t)k * words;
      for (size_t w = 0; w < words; ++w) {
        p.chunks[k][w] =
            atomic_load_explicit(&f->map[k][w], memory_order_relaxed);
      }
    }
    s->part[s->parts - 1] = s->part[s->parts - 2];
    s->part[s->parts - 2] = p;
  }
  le_image_put(y, s);
  if (all) le_image_let_go(e, y->channel, le_image_last(was));
}

void le_image_expect_cut(le_engine* e, le_staged_layer* y) {
  atomic_store_explicit(&y->first_saved, &e->tracks[y->channel].a_cut_saved,
                        memory_order_relaxed);
  atomic_store_explicit(&y->covered, 1, memory_order_release);
}

/* The shadow of a loop at a rate of its own misses what the loop missed when it
 * was saved (SEG-288): there [y] is read from the recorded take too. */
static int le_image_cut_own(le_engine* e, le_staged_layer* y,
                            const le_dub_saved* f) {
  const int32_t chunks = le_dub_chunks(y->frame_count);
  const struct le_own_slot* own = le_own_at(
      e, y->channel, atomic_load_explicit(&f->slot, memory_order_relaxed));
  struct le_own_image* img =
      le_own_needs(own) != NULL ? le_own_image_of(own) : NULL;
  if (y->own == NULL && img != NULL) { /* live misses nothing any more */
    if (img->len < y->frame_count) return 0;
    y->own_map = (_Atomic uint8_t*)malloc((size_t)chunks);
    if (y->own_map == NULL) return 0;
    for (int32_t c = 0; c < chunks; ++c) atomic_init(&y->own_map[c], UINT8_MAX);
    y->own = le_own_retain(img);
  }
  for (int32_t c = 0; y->own_map != NULL && c < chunks; ++c) {
    if (!le_dub_map_has(f->map[0], c)) continue;
    atomic_store_explicit(
        &y->own_map[c],
        img != NULL ? atomic_load_explicit(&own->map[c], memory_order_acquire)
                    : UINT8_MAX,
        memory_order_relaxed);
  }
  return 1;
}

int le_image_take_cut(le_engine* e, le_staged_layer* y, uint32_t cut) {
  const le_track* const t = &e->tracks[y->channel];
  const int runs = (cut & LE_CUT_RUNS) != 0u;
  const int32_t len = atomic_load_explicit(&t->a_cut_len, memory_order_relaxed);
  if (atomic_load_explicit(&y->lost, memory_order_relaxed) ||
      atomic_load_explicit(&t->a_cut_slot, memory_order_relaxed) != y->slot ||
      (len != y->frame_count && len != 0)) {
    return 0;
  }
  const le_image_source* const s = le_image_now(y);
  if (y->own != NULL && y->own_map == NULL) { /* the recorded take alone */
    atomic_store_explicit(&y->covered, 0, memory_order_release);
    return 1;
  }
  const int from_live = s->parts == 1 && s->part[0].slot == y->slot;
  const le_dub_saved* f = le_image_shadow_of(y);
  if (from_live && le_image_saved_by(y, f)) {
    if (!le_image_cut_own(e, y, f)) return 0;
    if (!runs) {
      le_image_keep_saved(e, y, f, 0);
    } else if (!le_image_match_cut(e, y, f)) {
      return 0;
    }
  } else if (from_live && (cut & LE_CUT_SAVED)) {
    return 0; /* the shadow is of another loop: some of this one is gone */
  } else if (from_live && runs && f != NULL && !le_image_match_cut(e, y, f)) {
    return 0; /* it has nothing yet, and will */
  }
  if (!runs || f == NULL) {
    atomic_store_explicit(&y->covered, 0, memory_order_release);
  }
  return !atomic_load_explicit(&y->lost, memory_order_relaxed);
}

void le_image_layer_whole(le_engine* e, int32_t ch, int32_t slot) {
  const le_dub_saved* whole = le_dub_saved_of(&e->tracks[ch], slot);
  if (atomic_load_explicit(&whole->slot, memory_order_relaxed) != slot) return;
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    const le_dub_saved* f = le_image_shadow_of(y);
    if (f == whole && le_image_open(y, ch) && le_image_saved_by(y, f)) {
      le_image_keep_saved(e, y, f, 1);
    }
  }
}

static void le_image_unpin(le_track* t) {
  while (t->image_pin_count > 0) t->held[t->image_pins[--t->image_pin_count]]--;
}

void le_image_settle(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    const le_dub_saved* f = le_image_shadow_of(y);
    if (le_image_open(y, ch) && le_image_saved_by(y, f)) {
      le_image_keep_saved(e, y, f, 0);
    }
    if (y->channel == ch) {
      atomic_store_explicit(&y->covered, 0, memory_order_release);
    }
  }
  le_image_unpin(t);
  atomic_store_explicit(&t->a_first_saved, NULL, memory_order_seq_cst);
  t->image_cover = 0;
}

/* Notes the buffers of shadow [f] for the writer. */
static void le_image_note(le_engine* e, int32_t ch, le_dub_saved* f) {
  const int32_t slot = atomic_load_explicit(&f->slot, memory_order_relaxed);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    float* buf[LE_IMAGE_BUFFERS];
    const int have = le_lane_slot_buffers(e, ch, l, slot, buf);
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
      atomic_store_explicit(&f->buf[l][b], b < have ? buf[b] : NULL,
                            memory_order_release);
    }
  }
}

/* Whether they can hold what [y] reads. */
static int le_image_fits(const le_engine* e, const le_staged_layer* y,
                         const le_dub_saved* f) {
  const int32_t slot = atomic_load_explicit(&f->slot, memory_order_relaxed);
  const le_image_bufs* p = le_image_last(le_image_now(y));
  for (int32_t l = 0; l < y->lane_count; ++l) {
    if (p->buf[l][0] == NULL) continue;
    if (atomic_load_explicit(&f->buf[l][0], memory_order_relaxed) == NULL ||
        e->tracks[y->channel].lanes[l].pool_cap[slot] < y->frame_count ||
        (((y->heard_mask >> l) & 1u) &&
         (atomic_load_explicit(&f->buf[l][1], memory_order_relaxed) == NULL ||
          e->heard[y->channel][l].cap[slot] < y->frame_count))) {
      return 0;
    }
  }
  return 1;
}

void le_image_before_pass(le_engine* e, int32_t ch, int calm) {
  le_track* t = &e->tracks[ch];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  if (calm) le_image_settle(e, ch);
  for (int k = 0; calm && k < t->outstanding_count; ++k) {
    le_image_note(e, ch, le_dub_saved_of(t, t->outstanding_slots[k]));
  }
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (!le_image_open(y, ch)) continue;
    const le_image_bufs* p = le_image_last(le_image_now(y));
    if (!p->in_slot) continue;
    int kept = (t->image_cover || le_image_is_cut(e, y)) &&
               atomic_load_explicit(&y->covered, memory_order_relaxed);
    if (calm) {
      atomic_store_explicit(&y->first_saved, &t->a_first_saved,
                            memory_order_relaxed);
      kept = t->outstanding_count > 0;
      for (int k = 0; kept && k < t->outstanding_count; ++k) {
        kept = le_image_fits(e, y,
                             le_dub_saved_of(t, t->outstanding_slots[k]));
      }
      atomic_store_explicit(&y->covered, kept, memory_order_release);
    }
    if (!kept && p->slot == live) le_image_copy(e, y);
  }
  if (calm) t->image_cover = 1;
}

static int le_image_named(const int32_t* slots, int count, int32_t slot) {
  for (int k = 0; k < count; ++k) {
    if (slots[k] == slot) return 1;
  }
  return 0;
}

int le_image_pinned(const le_track* t, int32_t slot) {
  return le_image_named(t->image_pins, t->image_pin_count, slot);
}

void le_image_shadow(le_engine* e, int32_t ch, int32_t slot) {
  le_track* t = &e->tracks[ch];
  const le_dub_saved* const first =
      atomic_load_explicit(&t->a_first_saved, memory_order_acquire);
  int i = 0;
  for (; i < LE_DUB_SAVES - 1; ++i) {
    const le_dub_saved* const at = &t->dub_saves[i];
    if (at == first) continue; /* the writer can look into it */
    const int32_t has = atomic_load_explicit(&at->slot, memory_order_relaxed);
    if (has < 0 || at != le_dub_saved_of(t, has) ||
        (!le_image_pinned(t, has) &&
         !le_image_named(t->outstanding_slots, t->outstanding_count, has))) {
      break;
    }
  }
  le_dub_saved* const f = &t->dub_saves[i];
  atomic_store_explicit(&f->slot, slot, memory_order_relaxed);
  atomic_store_explicit(&t->a_dub_save_of[slot], (uint8_t)i,
                        memory_order_relaxed);
  le_image_note(e, ch, f);
  const int32_t live = load_i32(&t->lanes[0].a_live);
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (!le_image_open(y, ch)) continue;
    /* A pass writes the live loop: of any other this shadow has to hold nothing. */
    const le_image_bufs* const p = le_image_last(le_image_now(y));
    if (p->in_slot && p->slot == live &&
        atomic_load_explicit(&y->covered, memory_order_relaxed) &&
        !le_image_is_cut(e, y) && !le_image_fits(e, y, f)) {
      le_image_copy(e, y);
    }
  }
}

void le_image_shadows_back(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  t->image_cover = 0;
  const int room =
      t->image_pin_count + t->outstanding_count <= LE_IMAGE_PINS;
  int covered = 0;
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (!le_image_open(y, ch) ||
        !atomic_load_explicit(&y->covered, memory_order_relaxed)) {
      continue;
    }
    covered = 1;
    if (!room) le_image_copy(e, y);
  }
  for (int k = 0; covered && room && k < t->outstanding_count; ++k) {
    t->image_pins[t->image_pin_count++] = t->outstanding_slots[k];
    t->held[t->outstanding_slots[k]]++;
  }
}

/* [buf] is about to go. Where the first shadow of a track has it, no pass writes
 * there any more, and what it saved is a part of the images from here on. */
static void le_image_take_saved(le_engine* e, const float* buf) {
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    const le_dub_saved* f = le_image_shadow_of(y);
    if (!le_image_open(y, y->channel) || !le_image_saved_by(y, f)) continue;
    int has = 0;
    for (int32_t l = 0; l < y->lane_count; ++l) {
      for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
        has |= atomic_load_explicit(&f->buf[l][b], memory_order_relaxed) == buf;
      }
    }
    if (has) le_image_keep_saved(e, y, f, 0);
  }
}

int le_image_take(le_engine* e, float* buf) {
  le_image_take_saved(e, buf);
  int taken = 0;
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    le_image_source* const s = le_image_now(y);
    const int lost = atomic_load_explicit(&y->lost, memory_order_relaxed);
    for (int i = 0; s != NULL && !lost && i < s->parts; ++i) {
      le_image_bufs* const p = &s->part[i];
      int shares = 0;
      for (int32_t l = 0; l < y->lane_count; ++l) {
        for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
          if (p->buf[l][b] == buf && !((p->ours[l] >> b) & 1)) {
            /* One entry has it, and offers it to the next as it goes. */
            if (!taken) p->ours[l] |= (uint8_t)(1u << b);
            p->apart[l] |= (uint8_t)(1u << b);
            taken = 1;
          }
          shares |= p->buf[l][b] != NULL && !((p->apart[l] >> b) & 1);
        }
      }
      if (!shares && p->in_slot) {
        p->in_slot = 0;
        e->tracks[y->channel].held[p->slot]--;
      }
    }
  }
  return taken;
}

int le_image_reading(const le_engine* e) {
  for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    const le_image_source* const s =
        atomic_load_explicit(&y->reading, memory_order_seq_cst);
    if (s != NULL && (s != le_image_now(y) ||
                      atomic_load_explicit(&y->lost, memory_order_relaxed))) {
      return 1;
    }
  }
  return 0;
}

int32_t le_image_keeps(const le_engine* e, int32_t ch, int32_t slot) {
  if (slot < 0 || e->tracks[ch].held[slot] == 0) return 0;
  /* A pinned shadow has chunks of any image of the track. */
  const int pinned = le_image_pinned(&e->tracks[ch], slot);
  int32_t frames = pinned;
  for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    const le_image_source* s = le_image_now(y);
    for (int i = 0; y->channel == ch && i < s->parts; ++i) {
      if ((pinned || (s->part[i].in_slot && s->part[i].slot == slot)) &&
          y->frame_count > frames) {
        frames = y->frame_count;
      }
    }
  }
  return frames;
}

void le_image_part(le_engine* e, int32_t ch, int32_t slot) {
  if (le_image_keeps(e, ch, slot) == 0) return;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_lane* ln = &e->tracks[ch].lanes[l];
    (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
    le_free_audio_buffer(e, ln->pool[slot]);
    ln->pool[slot] = NULL;
    ln->pool_cap[slot] = 0;
  }
}

int64_t le_image_gives_back(const le_engine* e) {
  if (e->retired_count > 0 && le_image_reading(e)) return LE_IMAGE_UNTOLD;
  int64_t frames = 0;
  for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    const le_image_source* s = le_image_now(y);
    for (int i = 0; i < s->parts; ++i) {
      for (int32_t l = 0; l < y->lane_count; ++l) {
        for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
          if ((s->part[i].ours[l] >> b) & 1) frames += y->frame_count;
        }
      }
    }
  }
  return frames * (int64_t)sizeof(float);
}

void le_image_collect(le_engine* e, int all) {
  uint32_t covered = 0;
  le_staged_layer** at = &e->perf.images;
  while (*at != NULL) {
    le_staged_layer* y = *at;
    /* The layer of the pass it was kept for has its file. */
    const int over = y == e->perf.kept[y->channel] &&
                     y->generation !=
                         atomic_load_explicit(&e->perf.a_results[y->channel],
                                              memory_order_acquire);
    if (!all && !over &&
        !atomic_load_explicit(&y->done, memory_order_acquire)) {
      if (atomic_load_explicit(&y->covered, memory_order_relaxed)) {
        covered |= 1u << y->channel;
      }
      at = &y->next;
      continue;
    }
    *at = y->next;
    le_image_free(e, y);
  }
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    if (!(covered & (1u << ch))) le_image_unpin(&e->tracks[ch]);
  }
}

/* ---- the writer's thread ---- */

int32_t le_image_read(le_staged_layer* y, float* chunk, int32_t* width) {
  const int32_t len = y->frame_count;
  const int64_t done = atomic_load_explicit(&y->at, memory_order_relaxed);
  const int heard = done >= len && y->heard_mask != 0u;
  const int32_t from = (int32_t)(done - (heard ? len : 0));
  le_image_column cols[LE_HEARD_PLANES * LE_MAX_LANES];
  int32_t per = 0;
  for (int32_t l = 0; l < y->lane_count; ++l) {
    if (heard && !((y->heard_mask >> l) & 1u)) continue;
    for (int b = heard; b < (heard ? LE_IMAGE_BUFFERS : 1); ++b) {
      cols[per++] = (le_image_column){l, b};
    }
  }
  *width = per;
  int32_t n = LE_IMAGE_CHUNK_SAMPLES / per;
  if (n > len - from) n = len - from;
  le_image_source* s = atomic_load_explicit(&y->source, memory_order_seq_cst);
  for (;;) {
    atomic_store_explicit(&y->reading, s, memory_order_seq_cst);
    le_image_source* now = atomic_load_explicit(&y->source, memory_order_seq_cst);
    const int lost = atomic_load_explicit(&y->lost, memory_order_seq_cst);
    for (int32_t at = from; now == s && !lost && at < from + n;) {
      int32_t end = (at | (LE_DUB_CHUNK - 1)) + 1;
      if (end > from + n) end = from + n;
      le_image_chunk(y, s, cols, per, at, end - at,
                     chunk + (size_t)(at - from) * (size_t)per, 1);
      at = end;
    }
    atomic_thread_fence(memory_order_acquire);
    /* Another source: the callback may write this one's buffers now. */
    now = atomic_load_explicit(&y->source, memory_order_seq_cst);
    if (now == s) break;
    s = now;
  }
  if (atomic_load_explicit(&y->lost, memory_order_seq_cst)) n = -1;
  atomic_store_explicit(&y->reading, NULL, memory_order_seq_cst);
  if (n > 0) atomic_store_explicit(&y->at, done + n, memory_order_release);
  return n;
}
