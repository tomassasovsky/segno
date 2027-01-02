/*
 * engine_own_ahead.c — the next moment of each loop, converted ahead of its play
 * head (engine_own_ahead.h).
 */
#include "engine_own_ahead.h"

#include <pthread.h>
#include <stdlib.h>
#include <time.h>

#include "engine_core.h"
#include "engine_fx.h"       /* le_flush_denormals */
#include "engine_platform.h" /* le_platform_name_thread */
#include "rt_alloc.h"

#ifdef LE_NATIVE_TESTS
int le_test_own_ahead = 0;
_Atomic int64_t le_test_ahead_found, le_test_ahead_missed;
#define LE_AHEAD_OFF (le_test_own_ahead == 0)
#define LE_AHEAD_INLINE (le_test_own_ahead == 1)
#else
#define LE_AHEAD_OFF 0
#define LE_AHEAD_INLINE 0
#endif

/* Blocks on their way between the two threads, a power of two. They change hands
 * once a callback, so this is how many pieces can come in one: twice what eight
 * tracks read in the longest buffer (512 frames) at the highest speed (8). */
#define LE_AHEAD_SPARE 256
#define LE_AHEAD_BLOCKS (LE_MAX_TRACKS * LE_AHEAD_PLACES + LE_AHEAD_SPARE)
#define LE_AHEAD_SAMPLES (LE_AHEAD_PARTS * LE_AHEAD_FRAMES)
/* Pieces behind the play head that stay, for the grains that read there. */
#define LE_AHEAD_BEHIND 2
/* How long the thread waits when there is nothing to convert. */
#define LE_AHEAD_WAIT_NS 2000000L

typedef struct le_ahead_done {
  int32_t ch;
  int32_t place;
  uint32_t image;
  int32_t piece;
  int32_t block;
} le_ahead_done;

/* What the thread has handed over for a place. */
typedef struct le_ahead_sent {
  uint32_t image;
  int32_t piece;
} le_ahead_sent;

struct le_own_ahead {
  struct le_ahead_track track[LE_MAX_TRACKS];
  float* pcm;

  /* Thread to callback, and the blocks that come back. Each is as long as there
   * are spare blocks, so neither is ever full. */
  le_ahead_done done[LE_AHEAD_SPARE];
  _Atomic uint32_t done_head, done_tail;
  int32_t idle[LE_AHEAD_SPARE];
  _Atomic uint32_t idle_head, idle_tail;

  pthread_t thread;
  int running;
  pthread_mutex_t mu;
  pthread_cond_t cv;
  /* Under [mu]: what each track plays, a reference each. */
  struct le_own_image* plays[LE_MAX_TRACKS];
  int32_t count;
  int stop;

  le_ahead_sent sent[LE_MAX_TRACKS][LE_AHEAD_PLACES]; /* the thread's */
};

int32_t le_own_ahead_places(int32_t len) {
  const int32_t pieces = (len + LE_AHEAD_FRAMES - 1) >> LE_AHEAD_SHIFT;
  if (pieces <= LE_AHEAD_PLACES) return pieces > 0 ? pieces : 1;
  for (int32_t m = LE_AHEAD_PLACES; m > LE_AHEAD_WINDOW; --m) {
    const int32_t over = pieces % m;
    if (over == 0 || over >= LE_AHEAD_WINDOW) return m;
  }
  return LE_AHEAD_PLACES; /* some pieces near the loop's end come late */
}

/* ---- the thread ---- */

/* The nearest piece in front of the play head of track [ch] that its table lacks,
 * and in [piece] which; LE_AHEAD_WINDOW for none. */
static int32_t le_ahead_next(struct le_own_ahead* a, int32_t ch,
                             const struct le_own_image* img, int32_t* piece) {
  const int32_t pieces = (img->len + LE_AHEAD_FRAMES - 1) >> LE_AHEAD_SHIFT;
  const uint64_t reads =
      atomic_load_explicit(&a->track[ch].reads, memory_order_relaxed);
  const int32_t at =
      (uint32_t)(reads >> 32) == img->id ? (int32_t)(uint32_t)reads : 0;
  const int back = atomic_load_explicit(&a->track[ch].back,
                                        memory_order_relaxed);
  const int32_t n = pieces < LE_AHEAD_WINDOW ? pieces : LE_AHEAD_WINDOW;
  for (int32_t d = 0; d < n; ++d) {
    /* The play head's own first, those behind it last. */
    const int32_t by = d < n - LE_AHEAD_BEHIND ? d : d - n;
    int32_t p = (at + (back ? -by : by)) % pieces;
    if (p < 0) p += pieces;
    const le_ahead_sent* s = &a->sent[ch][p % img->ahead_places];
    if (s->image != img->id || s->piece != p) {
      *piece = p;
      return d;
    }
  }
  return LE_AHEAD_WINDOW;
}

/* Converts one piece, of the track that needs it soonest. Returns 0 when there is
 * none to convert, or no block for it. */
static int le_ahead_step(struct le_own_ahead* a) {
  const uint32_t head = atomic_load_explicit(&a->idle_head,
                                             memory_order_relaxed);
  if (head == atomic_load_explicit(&a->idle_tail, memory_order_acquire)) {
    return 0;
  }
  int32_t best = LE_AHEAD_WINDOW, ch = -1, piece = 0;
  struct le_own_image* img = NULL;
  pthread_mutex_lock(&a->mu);
  for (int32_t t = 0; t < LE_MAX_TRACKS && best > 0; ++t) {
    int32_t p;
    if (a->plays[t] == NULL) continue;
    const int32_t d = le_ahead_next(a, t, a->plays[t], &p);
    if (d < best) {
      best = d;
      ch = t;
      piece = p;
    }
  }
  if (ch >= 0) img = le_own_retain(a->plays[ch]);
  pthread_mutex_unlock(&a->mu);
  if (img == NULL) return 0;

  const int32_t block = a->idle[head % LE_AHEAD_SPARE];
  atomic_store_explicit(&a->idle_head, head + 1u, memory_order_release);
  le_own_convert_piece(img, piece,
                       a->pcm + (size_t)block * LE_AHEAD_SAMPLES);
  const int32_t place = piece % img->ahead_places;
  a->sent[ch][place] = (le_ahead_sent){img->id, piece};
  const uint32_t tail = atomic_load_explicit(&a->done_tail,
                                             memory_order_relaxed);
  a->done[tail % LE_AHEAD_SPARE] =
      (le_ahead_done){ch, place, img->id, piece, block};
  atomic_store_explicit(&a->done_tail, tail + 1u, memory_order_release);
  le_own_release(img);
  return 1;
}

static void* le_ahead_main(void* arg) {
  struct le_own_ahead* a = (struct le_own_ahead*)arg;
  le_platform_name_thread("segno-ahead");
  le_flush_denormals(); /* it rounds as the callback does */
  pthread_mutex_lock(&a->mu);
  while (!a->stop) {
    if (a->count == 0) {
      pthread_cond_wait(&a->cv, &a->mu);
      continue;
    }
    pthread_mutex_unlock(&a->mu);
    if (!le_ahead_step(a)) {
      const struct timespec ts = {0, LE_AHEAD_WAIT_NS};
      nanosleep(&ts, NULL);
    }
    pthread_mutex_lock(&a->mu);
  }
  pthread_mutex_unlock(&a->mu);
  return NULL;
}

/* ---- control ---- */

static struct le_own_ahead* le_ahead_get(le_engine* e) {
  struct le_own_ahead* a =
      atomic_load_explicit(&e->own_ahead, memory_order_relaxed);
  if (a != NULL) return a;
  a = (struct le_own_ahead*)le_rt_alloc_prefaulted(sizeof(*a));
  if (a == NULL) return NULL;
  a->pcm = (float*)le_rt_alloc((size_t)LE_AHEAD_BLOCKS * LE_AHEAD_SAMPLES *
                               sizeof(float));
  if (a->pcm == NULL) {
    le_rt_free(a);
    return NULL;
  }
  int32_t block = 0;
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    for (int32_t i = 0; i < LE_AHEAD_PLACES; ++i) {
      a->track[ch].at[i].block = block++;
    }
  }
  for (int32_t i = 0; i < LE_AHEAD_SPARE; ++i) a->idle[i] = block++;
  atomic_init(&a->idle_tail, LE_AHEAD_SPARE);
  pthread_mutex_init(&a->mu, NULL);
  pthread_cond_init(&a->cv, NULL);
  atomic_store_explicit(&e->own_ahead, a, memory_order_release);
  return a;
}

/* Track [ch] plays [img] from now on, NULL for none that needs converting. */
static void le_ahead_play(struct le_own_ahead* a, int32_t ch,
                          struct le_own_image* img) {
  struct le_own_image* const was = a->plays[ch]; /* control alone writes it */
  if (was == img) return;
  if (img != NULL) le_own_retain(img);
  pthread_mutex_lock(&a->mu);
  a->plays[ch] = img;
  a->count += (img != NULL) - (was != NULL);
  if (img != NULL) pthread_cond_signal(&a->cv);
  pthread_mutex_unlock(&a->mu);
  le_own_release(was);
}

void le_own_ahead_tick(le_engine* e) {
  struct le_own_ahead* a =
      atomic_load_explicit(&e->own_ahead, memory_order_relaxed);
  if (a == NULL) {
    if (LE_AHEAD_OFF || load_i32(&e->a_own_images) == 0) return;
    a = le_ahead_get(e);
    if (a == NULL) return;
  }
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    const le_track* t = &e->tracks[ch];
    const struct le_own_image* img = NULL;
    if (!LE_AHEAD_OFF && ch < e->track_count && e->own_count[ch] > 0 &&
        load_i32(&t->a_state) != LE_TRACK_EMPTY) {
      img = le_own_needs(le_own_at(e, ch, load_i32(&t->lanes[0].a_live)));
    }
    le_ahead_play(a, ch, (struct le_own_image*)img);
  }
  if (LE_AHEAD_INLINE) {
    while (le_ahead_step(a)) {
    }
  } else if (!a->running && a->count > 0) {
    a->running = pthread_create(&a->thread, NULL, le_ahead_main, a) == 0;
  }
}

void le_own_ahead_lost(le_engine* e, int32_t ch,
                       const struct le_own_image* img) {
  struct le_own_ahead* a =
      atomic_load_explicit(&e->own_ahead, memory_order_relaxed);
  if (a != NULL && img != NULL && a->plays[ch] == img) {
    le_ahead_play(a, ch, NULL);
  }
}

void le_own_ahead_shutdown(le_engine* e) {
  struct le_own_ahead* a =
      atomic_load_explicit(&e->own_ahead, memory_order_relaxed);
  if (a == NULL) return;
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) le_ahead_play(a, ch, NULL);
  pthread_mutex_lock(&a->mu);
  a->stop = 1;
  pthread_cond_signal(&a->cv);
  pthread_mutex_unlock(&a->mu);
  if (a->running) pthread_join(a->thread, NULL);
  pthread_cond_destroy(&a->cv);
  pthread_mutex_destroy(&a->mu);
  le_rt_free(a->pcm);
  le_rt_free(a);
  atomic_store_explicit(&e->own_ahead, NULL, memory_order_relaxed);
}

/* ---- audio thread ---- */

void le_own_ahead_block(le_engine* e) {
  struct le_own_ahead* a =
      atomic_load_explicit(&e->own_ahead, memory_order_acquire);
  if (a == NULL) return;
  uint64_t found = 0, missed = 0; /* of the last callback */
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    struct le_own_row* rows = &e->own_rows[ch * LE_OWN_ROWS];
    if (rows[0].ahead == NULL) {
      for (int i = 0; i < LE_OWN_ROWS; ++i) rows[i].ahead = &a->track[ch];
    }
    atomic_store_explicit(&a->track[ch].back, e->tracks[ch].head.reversed != 0,
                          memory_order_relaxed);
    found += a->track[ch].found;
    missed += a->track[ch].missed;
    a->track[ch].found = a->track[ch].missed = 0;
  }
  le_cb_window* const w = &e->cb_timing.session;
  atomic_fetch_add_explicit(&w->a_ahead_found, found, memory_order_relaxed);
  atomic_fetch_add_explicit(&w->a_ahead_missed, missed, memory_order_relaxed);
#ifdef LE_NATIVE_TESTS
  atomic_fetch_add_explicit(&le_test_ahead_found, found, memory_order_relaxed);
  atomic_fetch_add_explicit(&le_test_ahead_missed, missed, memory_order_relaxed);
#endif
  uint32_t head = atomic_load_explicit(&a->done_head, memory_order_relaxed);
  uint32_t back = atomic_load_explicit(&a->idle_tail, memory_order_relaxed);
  const uint32_t tail = atomic_load_explicit(&a->done_tail,
                                             memory_order_acquire);
  for (; head != tail; ++head, ++back) {
    const le_ahead_done* d = &a->done[head % LE_AHEAD_SPARE];
    le_ahead_entry* at = &a->track[d->ch].at[d->place];
    a->idle[back % LE_AHEAD_SPARE] = at->block;
    *at = (le_ahead_entry){d->image, d->piece,
                           a->pcm + (size_t)d->block * LE_AHEAD_SAMPLES,
                           d->block};
    ++a->track[d->ch].changes;
  }
  atomic_store_explicit(&a->done_head, head, memory_order_release);
  atomic_store_explicit(&a->idle_tail, back, memory_order_release);
}
