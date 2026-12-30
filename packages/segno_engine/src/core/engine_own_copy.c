/*
 * engine_own_copy.c — the converted copy a loop plays from (engine_own_copy.h).
 *
 * The thread and the callback share a ring of LE_COPY_PARTS parts, each some
 * chunks of one image. The thread fills them and the callback empties them.
 * A part names its image, whose number is never used twice, so one that comes
 * too late fits nothing and is passed over.
 *
 * The thread holds a reference to the image it reads, and knows nothing of the
 * slots.
 */
#include "engine_own_copy.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#if defined(__linux__)
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>
#endif

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_memory.h"
#include "engine_own_rate.h"
#include "engine_platform.h" /* le_platform_name_thread */
#include "engine_prefault.h"
#include "rt_alloc.h"

#ifdef LE_NATIVE_TESTS
int le_test_own_copies = 0;
#define LE_COPY_OFF (le_test_own_copies == 0)
#define LE_COPY_INLINE (le_test_own_copies == 1)
#else
#define LE_COPY_OFF 0
#define LE_COPY_INLINE 0
#endif

/* The most the callback copies at once: 64 KB, a hundredth of a 64 frame block
 * at 96 kHz. A callback of more frames takes several. */
#define LE_COPY_SAMPLES 16384
#define LE_COPY_PARTS 8 /* a power of two */
#define LE_COPY_FRAMES_PER_PART 64
#define LE_COPY_BUFFERS (LE_MAX_LANES * (1 + LE_HEARD_PLANES))
/* How long the thread waits for the callback to empty a part. */
#define LE_COPY_WAIT_NS 1000000L

typedef struct le_copy_part {
  uint32_t image;
  int32_t ch;
  int32_t from;
  int32_t n;
  float* pcm; /* LE_COPY_SAMPLES */
} le_copy_part;

/* What the thread converts. */
typedef struct le_copy_work {
  struct le_own_image* img; /* a reference, NULL: nothing */
  uint8_t* made;            /* the slot's marks as it began */
  int32_t ch;
  int32_t at; /* the next frame */
} le_copy_work;

struct le_own_copier {
  pthread_t thread;
  int running;
  pthread_mutex_t mu;
  pthread_cond_t cv; /* work, or the end */
  /* Under [mu]. */
  le_copy_work next;
  int stop;
  int busy;
  /* Tells the thread to let go of what it converts. */
  atomic_int cancel;
  /* The control thread's own, for the tests. */
  le_copy_work inline_work;

  _Atomic uint32_t head; /* the callback's: the next part to empty */
  _Atomic uint32_t tail; /* the thread's: the next one to fill */
  le_copy_part part[LE_COPY_PARTS];
  float* pcm;

  /* Control: the slot a copy is being made in, NULL for none. */
  struct le_own_slot* own;
  int32_t ch;
  int filling; /* its buffers are being faulted in, else it is converted */
  float* buf[LE_COPY_BUFFERS]; /* those, only to be compared */
  _Atomic int32_t ready[LE_COPY_BUFFERS];
  int32_t bufs;
  uint64_t looked_at; /* a_frames when the free memory was last read, plus 1 */
  int64_t spare;      /* and what was free then, with the copies counted as used */
};

/* ---- the thread ---- */

static void le_copy_work_end(le_copy_work* w) {
  le_own_release(w->img);
  free(w->made);
  *w = (le_copy_work){0};
}

/* Converts one part of [w], or lets go of it at its end. Returns 0 when there
 * is no empty part. */
static int le_copy_step(struct le_own_copier* c, le_copy_work* w) {
  const struct le_own_image* img = w->img;
  while (w->at < img->len && w->made[w->at >> LE_DUB_CHUNK_SHIFT]) {
    w->at += LE_DUB_CHUNK;
  }
  if (w->at >= img->len) {
    le_copy_work_end(w);
    return 1;
  }
  const uint32_t tail = atomic_load_explicit(&c->tail, memory_order_relaxed);
  if (tail - atomic_load_explicit(&c->head, memory_order_acquire) ==
      LE_COPY_PARTS) {
    return 0;
  }
  const int32_t parts = le_own_parts(img);
  int32_t n = LE_COPY_SAMPLES / (parts > 0 ? parts : 1);
  n &= ~(LE_DUB_CHUNK - 1);
  le_copy_part* p = &c->part[tail & (LE_COPY_PARTS - 1)];
  p->image = img->id;
  p->ch = w->ch;
  p->from = w->at;
  p->n = n;
  le_own_convert(img, w->at, n, p->pcm);
  atomic_store_explicit(&c->tail, tail + 1u, memory_order_release);
  w->at += n;
  return 1;
}

static void* le_copy_main(void* arg) {
  struct le_own_copier* c = (struct le_own_copier*)arg;
  le_platform_name_thread("segno-copies");
  le_flush_denormals(); /* it rounds as the callback does */
#if defined(__linux__)
  /* The screen goes first, as with the cache's worker (engine_cache.c). */
  setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
#endif
  pthread_mutex_lock(&c->mu);
  while (!c->stop) {
    if (c->next.img == NULL) {
      pthread_cond_wait(&c->cv, &c->mu);
      continue;
    }
    le_copy_work w = c->next;
    c->next = (le_copy_work){0};
    c->busy = 1;
    atomic_store(&c->cancel, 0);
    pthread_mutex_unlock(&c->mu);
    while (w.img != NULL) {
      if (atomic_load(&c->cancel)) {
        le_copy_work_end(&w);
      } else if (!le_copy_step(c, &w)) {
        const struct timespec ts = {0, LE_COPY_WAIT_NS};
        nanosleep(&ts, NULL);
      }
    }
    pthread_mutex_lock(&c->mu);
    c->busy = 0;
  }
  pthread_mutex_unlock(&c->mu);
  return NULL;
}

/* ---- control's side of it ---- */

static struct le_own_copier* le_copier_get(le_engine* e) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_relaxed);
  if (c != NULL) return c;
  c = (struct le_own_copier*)calloc(1, sizeof(*c));
  if (c == NULL) return NULL;
  c->pcm = (float*)le_rt_alloc_prefaulted((size_t)LE_COPY_PARTS *
                                          LE_COPY_SAMPLES * sizeof(float));
  if (c->pcm == NULL) {
    free(c);
    return NULL;
  }
  for (int i = 0; i < LE_COPY_PARTS; ++i) {
    c->part[i].pcm = c->pcm + (size_t)i * LE_COPY_SAMPLES;
  }
  pthread_mutex_init(&c->mu, NULL);
  pthread_cond_init(&c->cv, NULL);
  atomic_store_explicit(&e->own_copier, c, memory_order_release);
  return c;
}

/* Hands [w] over. Returns 0 when there is no thread to take it. */
static int le_copy_post(struct le_own_copier* c, le_copy_work w) {
  if (LE_COPY_INLINE) {
    c->inline_work = w;
    return 1;
  }
  pthread_mutex_lock(&c->mu);
  if (!c->running) {
    c->running = pthread_create(&c->thread, NULL, le_copy_main, c) == 0;
  }
  const int ok = c->running;
  if (ok) {
    c->next = w;
    pthread_cond_signal(&c->cv);
  }
  pthread_mutex_unlock(&c->mu);
  return ok;
}

/* Whether nothing is being converted, and the callback has taken all that
 * was. */
static int le_copy_idle(struct le_own_copier* c) {
  if (c->inline_work.img != NULL) return 0;
  pthread_mutex_lock(&c->mu);
  const int idle = !c->busy && c->next.img == NULL;
  pthread_mutex_unlock(&c->mu);
  return idle && atomic_load_explicit(&c->tail, memory_order_acquire) ==
                     atomic_load_explicit(&c->head, memory_order_acquire);
}

/* Whether the buffers of the copy in the making are all faulted in. */
static int le_copy_ready(struct le_own_copier* c) {
  for (int32_t i = 0; i < c->bufs; ++i) {
    if (!atomic_load_explicit(&c->ready[i], memory_order_acquire)) return 0;
  }
  return 1;
}

/* No longer makes the copy it is at. */
static void le_copy_cancel(le_engine* e, struct le_own_copier* c) {
  if (!le_copy_ready(c)) {
    for (int32_t i = 0; i < c->bufs; ++i) le_prefault_forget(e, c->buf[i]);
  }
  c->bufs = 0;
  c->own = NULL;
  c->filling = 0;
  le_copy_work_end(&c->inline_work);
  pthread_mutex_lock(&c->mu);
  le_copy_work_end(&c->next);
  if (c->busy) atomic_store(&c->cancel, 1);
  pthread_mutex_unlock(&c->mu);
}

void le_own_copy_stop(le_engine* e) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_relaxed);
  if (c != NULL) le_copy_cancel(e, c);
}

/* ---- the slot ---- */

/* Slot [slot]'s buffers and how long they are. Returns how many. */
static int32_t le_copy_buffers(const le_engine* e, int32_t ch, int32_t slot,
                               float** buf, int32_t* frames) {
  int32_t n = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    float* own[1 + LE_HEARD_PLANES];
    const int have = le_lane_slot_buffers(e, ch, l, slot, own);
    for (int b = 0; b < have; ++b) {
      frames[n] = le_own_fill_frames(e, ch, slot, l);
      buf[n++] = own[b];
    }
  }
  return n;
}

static int64_t le_copy_bytes(const le_engine* e, int32_t ch, int32_t slot) {
  float* buf[LE_COPY_BUFFERS];
  int32_t frames[LE_COPY_BUFFERS];
  const int32_t n = le_copy_buffers(e, ch, slot, buf, frames);
  int64_t sum = 0;
  for (int32_t i = 0; i < n; ++i) sum += frames[i];
  return sum * (int64_t)sizeof(float);
}

/* Gives the memory of its buffers back, which nothing reads. */
static void le_copy_discard(le_engine* e, int32_t ch, int32_t slot) {
  float* buf[LE_COPY_BUFFERS];
  int32_t frames[LE_COPY_BUFFERS];
  const int32_t n = le_copy_buffers(e, ch, slot, buf, frames);
  for (int32_t i = 0; i < n; ++i) {
    le_prefault_forget(e, buf[i]);
    le_rt_discard(buf[i], (size_t)frames[i] * sizeof(float));
  }
  atomic_store_explicit(&le_own_at(e, ch, slot)->a_unfilled,
                        le_own_buffers(e, ch, slot), memory_order_release);
}

/* Whether a pass runs on [ch], or may begin without another press, or its
 * history is about to change. */
static int le_copy_track_busy(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  const int32_t st = atomic_load_explicit(&t->a_state, memory_order_acquire);
  return st == LE_TRACK_OVERDUBBING || st == LE_TRACK_RECORDING ||
         atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) ||
         e->armed[ch] || load_i32(&t->a_pending) ||
         load_i32(&t->a_pending_launch) || load_i32(&e->a_counting_in) ||
         t->clear_restore_pending || t->length_pending ||
         t->bounce_inflight != NULL || le_heard_attach_pending(e, ch);
}

static int le_copy_commands_run(le_engine* e) {
  return e->commands_posted <=
         atomic_load_explicit(&e->a_commands_published, memory_order_acquire);
}

static struct le_own_slot* le_copy_live(le_engine* e, int32_t ch,
                                        int32_t* slot) {
  *slot = load_i32(&e->tracks[ch].lanes[0].a_live);
  return le_own_at(e, ch, *slot);
}

/* Whether the buffers of the slot that has [own] are being faulted in: what is
 * not yet is the prefaulter's to count. */
static int le_copy_filling(const struct le_own_copier* c,
                           const struct le_own_slot* own) {
  return c->own == own && c->filling && le_own_unfilled(own) != 0u;
}

/* What slot [slot] was lent. */
static int64_t le_copy_lent(const le_engine* e, const struct le_own_copier* c,
                            int32_t ch, int32_t slot) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL || own->lent == 0u) return 0;
  uint32_t has = own->lent & le_own_buffers(e, ch, slot);
  if (!own->giving && !le_copy_filling(c, own)) has &= ~le_own_unfilled(own);
  int64_t frames = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    const int n = (has >> l & 1u ? 1 : 0) +
                  (has >> (LE_MAX_LANES + l) & 1u ? LE_HEARD_PLANES : 0);
    if (n > 0) frames += (int64_t)n * le_own_fill_frames(e, ch, slot, l);
  }
  return frames * (int64_t)sizeof(float);
}

/* The sum of that, of the copies on their way back only with [giving]. */
static int64_t le_copy_sum(const le_engine* e, int giving) {
  const struct le_own_copier* c = atomic_load_explicit(
      &((le_engine*)e)->own_copier, memory_order_relaxed);
  int64_t sum = 0;
  for (int32_t ch = 0; c != NULL && ch < LE_MAX_TRACKS; ++ch) {
    if (e->own_count[ch] == 0) continue;
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      const struct le_own_slot* own = le_own_at(e, ch, s);
      if (own != NULL && (!giving || own->giving)) {
        sum += le_copy_lent(e, c, ch, s);
      }
    }
  }
  return sum;
}

int64_t le_own_copy_lent(const le_engine* e) { return le_copy_sum(e, 0); }

/* ---- giving a copy up ---- */

static void le_copy_give_up(le_engine* e, struct le_own_copier* c, int32_t ch,
                            int32_t slot) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  own->giving = 1; /* before the cancel: all of it counts */
  own->gave_marks = 0;
  if (own == c->own) le_copy_cancel(e, c);
  /* No pass begins from here on, and no part of the copy arrives. */
  atomic_store_explicit(&own->a_unfilled, le_own_buffers(e, ch, slot),
                        memory_order_release);
  own->give_ticket = le_block_ticket(e);
}

/* The slot of [ch]'s loop, where that has a copy that can go now, else -1. The
 * commands first: one that has not run yet may put another image there. */
static int32_t le_copy_can_give(le_engine* e, int32_t ch) {
  if (!le_copy_commands_run(e) || le_copy_track_busy(e, ch)) return -1;
  int32_t slot;
  const struct le_own_slot* own = le_copy_live(e, ch, &slot);
  return own != NULL && own->lent != 0u && !own->giving &&
                 le_own_untouched(own)
             ? slot
             : -1;
}

int64_t le_own_copy_give(le_engine* e, int64_t bytes) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_relaxed);
  int64_t given = 0;
  /* The loops that stand still first. */
  for (int playing = 0; c != NULL && playing < 2; ++playing) {
    for (int32_t ch = 0; ch < e->track_count && given < bytes; ++ch) {
      if ((load_i32(&e->tracks[ch].a_state) == LE_TRACK_PLAYING) != playing) {
        continue;
      }
      const int32_t slot = le_copy_can_give(e, ch);
      if (slot < 0) continue;
      le_copy_give_up(e, c, ch, slot);
      given += le_copy_lent(e, c, ch, slot);
    }
  }
  return given;
}

void le_own_copy_lost(le_engine* e, struct le_own_slot* own) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_relaxed);
  own->lent = 0u;
  own->giving = 0;
  if (c != NULL && c->own == own) le_copy_cancel(e, c);
}

/* The next step of slot [slot], which gives its copy up. */
static void le_copy_give_step(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (!le_block_over(e, own->give_ticket)) return;
  if (!own->gave_marks) {
    if (!le_own_untouched(own)) { /* a pass began in the last moment */
      le_own_filled(e, ch, slot);
      return;
    }
    atomic_store_explicit(&own->a_made, 0, memory_order_release);
    atomic_store_explicit(&own->a_clean, 0, memory_order_release);
    _Atomic uint8_t* const clean =
        atomic_load_explicit(&own->clean, memory_order_relaxed);
    for (int32_t k = 0; k < own->chunks; ++k) {
      atomic_store_explicit(&own->map[k], 0u, memory_order_relaxed);
      if (clean != NULL) {
        atomic_store_explicit(&clean[k], 0u, memory_order_relaxed);
      }
    }
    own->gave_marks = 1;
    own->give_ticket = le_block_ticket(e);
    return;
  }
  own->resident = 0;
  le_copy_discard(e, ch, slot);
  own->lent = 0u;
  own->giving = 0;
}

/* ---- making one ---- */

/* The track whose loop gets the next copy, the playing ones first, and in
 * [slot] where that is; -1 for none. The callback may put another image there at
 * any time, so it is read once. */
static int32_t le_copy_choose(le_engine* e, int32_t* slot) {
  int32_t best = -1;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    if (e->own_count[ch] == 0) continue;
    le_track* t = &e->tracks[ch];
    int32_t live;
    const struct le_own_slot* own = le_copy_live(e, ch, &live);
    const int32_t st = load_i32(&t->a_state);
    if (le_own_needs(own) == NULL || own->map == NULL || own->giving != 0 ||
        le_own_image_of(own)->lanes > le_lanes_active(t) ||
        st == LE_TRACK_EMPTY || st == LE_TRACK_RECORDING ||
        t->clear_restore_pending || le_heard_attach_pending(e, ch)) {
      continue;
    }
    if (best >= 0 && st == LE_TRACK_STOPPED) continue;
    best = ch;
    *slot = live;
    if (st != LE_TRACK_STOPPED) break;
  }
  return best;
}

/* Reads how much memory is free, sixteen times a second at most. */
static void le_copy_look(le_engine* e, struct le_own_copier* c) {
  const uint64_t now = atomic_load_explicit(&e->a_frames, memory_order_relaxed);
  if (c->looked_at != 0 &&
      now + 1 - c->looked_at < (uint64_t)e->sample_rate / 16) {
    return;
  }
  c->looked_at = now + 1;
  const int64_t left = le_mem_free(e);
  c->spare = left == INT64_MAX
                 ? left
                 : left - le_copy_sum(e, 0) + le_copy_sum(e, 1);
  if (c->spare < LE_OWN_COPY_GIVE_BYTES) {
    c->spare += le_own_copy_give(e, LE_OWN_COPY_GIVE_BYTES - c->spare);
  }
}

static void le_copy_start(le_engine* e, struct le_own_copier* c) {
  int32_t slot;
  const int32_t ch = le_copy_choose(e, &slot);
  if (ch < 0 || !le_copy_idle(c)) return;
  struct le_own_slot* own = le_own_at(e, ch, slot);
  const int fill = le_own_unfilled(own) != 0u;
  if (fill && c->spare != INT64_MAX) {
    const int64_t bytes = le_copy_bytes(e, ch, slot);
    if (c->spare < bytes + LE_OWN_COPY_MAKE_BYTES) return;
    c->spare -= bytes;
  }
  if (atomic_load_explicit(&own->clean, memory_order_relaxed) == NULL) {
    _Atomic uint8_t* const clean =
        (_Atomic uint8_t*)le_rt_alloc_prefaulted((size_t)own->chunks);
    if (clean == NULL) return;
    atomic_store_explicit(&own->clean, clean, memory_order_release);
  }
  c->own = own;
  c->ch = ch;
  c->filling = 1;
  c->bufs = 0;
  if (!fill) return; /* le_copy_go_on converts at once */
  own->lent = le_own_buffers(e, ch, slot);
  int32_t frames[LE_COPY_BUFFERS];
  c->bufs = le_copy_buffers(e, ch, slot, c->buf, frames);
  for (int32_t i = 0; i < c->bufs; ++i) {
    atomic_store_explicit(&c->ready[i], 0, memory_order_relaxed);
  }
  for (int32_t i = 0; i < c->bufs; ++i) {
    le_prefault_buffer(e, c->buf[i], frames[i], &c->ready[i]);
  }
}

/* Goes on with the copy in the making. */
static void le_copy_go_on(le_engine* e, struct le_own_copier* c) {
  int32_t slot;
  struct le_own_slot* own = le_copy_live(e, c->ch, &slot);
  if (own != c->own) { /* it plays another image: le_copy_sweep has this one */
    le_copy_cancel(e, c);
    return;
  }
  if (!c->filling) {
    /* A press can have come before all of its buffers were in. */
    if (le_copy_ready(c) && le_copy_idle(c)) c->own = NULL;
    return;
  }
  if (le_own_unfilled(own) != 0u) {
    float* buf[LE_COPY_BUFFERS];
    int32_t frames[LE_COPY_BUFFERS];
    const int32_t n = le_copy_buffers(e, c->ch, slot, buf, frames);
    if (n != c->bufs || memcmp(buf, c->buf, (size_t)n * sizeof(*buf)) != 0) {
      le_copy_give_up(e, c, c->ch, slot); /* the lanes changed: from the start */
      return;
    }
    if (!le_copy_ready(c)) return;
    own->resident = 1;
    atomic_store_explicit(&own->a_unfilled, 0u, memory_order_release);
  }
  struct le_own_image* img = le_own_image_of(own);
  const int32_t chunks = le_dub_chunks(img->len);
  uint8_t* const made = (uint8_t*)malloc((size_t)chunks);
  if (made == NULL) {
    le_copy_cancel(e, c);
    return;
  }
  for (int32_t k = 0; k < chunks; ++k) {
    const int32_t left = le_own_pieces(img->len) - (k << 3);
    const uint8_t all = left >= 8 ? 0xffu : (uint8_t)((1u << left) - 1u);
    made[k] = atomic_load_explicit(&own->map[k], memory_order_acquire) == all;
  }
  c->filling = 0;
  const le_copy_work w = {le_own_retain(img), made, c->ch, 0};
  if (!le_copy_post(c, w)) {
    le_copy_work_end((le_copy_work*)&w);
    le_copy_cancel(e, c);
  }
}

/* Goes over the slots that have a copy, or part of one. */
static void le_copy_sweep(le_engine* e, struct le_own_copier* c) {
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    if (e->own_count[ch] == 0) continue;
    le_track* t = &e->tracks[ch];
    /* The commands first: one that has not run yet may put another slot
     * there, which has to keep its buffers. */
    const int run = le_copy_commands_run(e);
    const int32_t live = load_i32(&t->lanes[0].a_live);
    const int calm = run && !le_copy_track_busy(e, ch);
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      struct le_own_slot* own = le_own_at(e, ch, s);
      if (own == NULL || !own->listed || own->map == NULL) continue;
      if (s != live) { /* an Undo or a Redo left it behind */
        if (own->giving) le_own_filled(e, ch, s); /* it goes as a whole */
        if (run &&
            atomic_load_explicit(&own->clean, memory_order_relaxed) != NULL &&
            le_own_untouched(own) && t->held[s] == 0 &&
            le_block_over(e, e->slot_ticket[ch][s])) {
          le_own_filed(e, ch, s);
        }
      } else if (own->giving) {
        le_copy_give_step(e, ch, s);
      } else if (!le_own_untouched(own)) {
        own->lent = 0u; /* no longer a copy */
      } else if (calm && load_i32(&t->a_state) == LE_TRACK_EMPTY) {
        if (own->lent != 0u) le_copy_give_up(e, c, ch, s); /* it is silent */
      } else if (calm && le_own_unfilled(own) == 0u &&
                 le_own_needs(own) == NULL) {
        /* The press that brought this memory has written nothing. */
        own->lent = le_own_buffers(e, ch, s);
        own->resident = 1;
      }
    }
  }
}

void le_own_copy_tick(le_engine* e) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_relaxed);
  if (c == NULL) {
    if (LE_COPY_OFF || load_i32(&e->a_own_images) == 0) return;
    c = le_copier_get(e);
    if (c == NULL) return;
  }
  if (c->own != NULL) le_copy_go_on(e, c);
  if (load_i32(&e->a_own_images) > 0) {
    le_copy_sweep(e, c);
    le_copy_look(e, c);
  }
  if (c->own == NULL && !LE_COPY_OFF) le_copy_start(e, c);
  if (LE_COPY_INLINE) {
    while (c->inline_work.img != NULL && le_copy_step(c, &c->inline_work)) {
    }
  }
}

void le_own_copy_shutdown(le_engine* e) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_relaxed);
  if (c == NULL) return;
  le_copy_cancel(e, c);
  pthread_mutex_lock(&c->mu);
  c->stop = 1;
  pthread_cond_signal(&c->cv);
  pthread_mutex_unlock(&c->mu);
  if (c->running) pthread_join(c->thread, NULL);
  pthread_cond_destroy(&c->cv);
  pthread_mutex_destroy(&c->mu);
  le_rt_free(c->pcm);
  free(c);
  atomic_store_explicit(&e->own_copier, NULL, memory_order_relaxed);
}

/* ---- audio thread ---- */

void le_own_copy_block(le_engine* e, uint32_t frames) {
  struct le_own_copier* c =
      atomic_load_explicit(&e->own_copier, memory_order_acquire);
  if (c == NULL) return;
  uint32_t head = atomic_load_explicit(&c->head, memory_order_relaxed);
  const uint32_t tail = atomic_load_explicit(&c->tail, memory_order_acquire);
  for (uint32_t n = 0; head != tail && (n == 0 || n * LE_COPY_FRAMES_PER_PART <
                                                      frames);
       ++n, ++head) {
    const le_copy_part* p = &c->part[head & (LE_COPY_PARTS - 1)];
    le_own_take_in(e, p->ch, p->image, p->from, p->n, p->pcm);
  }
  atomic_store_explicit(&c->head, head, memory_order_release);
}
