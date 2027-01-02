/*
 * test_memory_races.c — steps given up while the callback runs (SEG-300). One
 * thread runs le_engine_process in small blocks. The control thread presses
 * Record, Undo, Redo, Clear, Peel, Stop, Play and the length edits as fast as
 * it can, on three tracks, while the free memory it reads goes up and down, so
 * steps, leftover buffers and erased takes are freed all the time. A save goes
 * on meanwhile: images are held, read in blocks and let go. So do
 * performances, one after another, whose loop images are written from the same
 * memory (SEG-327).
 *
 * What it proves, under AddressSanitizer (the ASan job runs the whole script)
 * and ThreadSanitizer (the native-tests-tsan job runs it through
 * NATIVE_TESTS_ONLY=races):
 *   - the callback never reads or writes a buffer that was given back. Without
 *     a sanitizer it would crash too: the buffers are unmapped;
 *   - what decides that a buffer may go is synchronized with the blocks that
 *     may still hold it;
 *   - no step that is left has lost its buffer;
 *   - a held image is read from memory that is still there;
 *   - an image of a performance is read from memory that is still there, and
 *     that nothing writes to.
 * What the loops hold and play then is test_engine_memory.h's part. The
 * presses are the same in every run (fixed seed, or SEGNO_MEMORY_SEED); the
 * interleaving is not.
 */
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "engine_core.h"
#include "engine_memory.h"
#include "engine_private.h"
#include "perf_disarm.h"
#include "segno_engine_api.h"

#define SR 48000
#define TRACKS 3
#define CAP 4096 /* the longest take, and so the size of every buffer */
#define OPS 8000

/* Places where the looper shares memory on purpose, in ways ThreadSanitizer
 * cannot follow. None of them gives a buffer back. */
const char* __tsan_default_suppressions(void);
const char* __tsan_default_suppressions(void) {
  return
      /* A length edit copies the live image. The callback refuses the edit if
       * it wrote to the image after the revision the edit names. */
      "race:le_length_build_buffer\n"
      /* A sequence lock: a copy the callback wrote into is thrown away. */
      "race:le_heard_tail_build\n"
      /* The same: a block of the live image that the callback wrote into while
       * it was copied is refused, and read again. */
      "race:le_engine_hold_read\n"
      /* Two takes cancelled within one block: control may take the first
       * one's report for the second's. */
      "race:le_fold_finish_held\n"
      /* An atomic add of zero faults a page in, where the kernel cannot. */
      "race:le_rt_prefault\n";
}

/* The core test binary supplies these. */
void le_test_after_clear_posted(le_engine* e) { (void)e; }
void le_test_record_image_staged(le_engine* e) { (void)e; }

static atomic_int g_stop;
static atomic_long g_blocks;
static int g_failures;

#define CHECK(cond)                                                    \
  do {                                                                 \
    if (!(cond)) {                                                     \
      printf("  FAIL: %s (line %d)\n", #cond, __LINE__);               \
      ++g_failures;                                                    \
    }                                                                  \
  } while (0)

static uint32_t g_seed = 0x300u;
static uint32_t next_rand(void) {
  g_seed = g_seed * 1664525u + 1013904223u;
  return g_seed >> 8;
}

static int64_t g_left; /* what the loops may still take; control thread only */
static int64_t mem_available(void) { return LE_MEM_RESERVE_BYTES + g_left; }

static void* audio_thread(void* arg) {
  le_engine* e = (le_engine*)arg;
  float in[64];
  float out[64 * 2];
  for (int i = 0; i < 64; ++i) in[i] = (float)(i % 7) / 64.0f;
  uint32_t n = 1;
  while (!atomic_load_explicit(&g_stop, memory_order_acquire)) {
    le_engine_process(e, out, in, n);
    atomic_fetch_add_explicit(&g_blocks, 1, memory_order_relaxed);
    n = n % 61 + 1; /* every block length 1..61 */
  }
  return NULL;
}

static void wait_blocks(int n) {
  const long until =
      atomic_load_explicit(&g_blocks, memory_order_relaxed) + n;
  while (atomic_load_explicit(&g_blocks, memory_order_relaxed) < until) {
    sched_yield();
  }
}

static int32_t record(le_engine* e, int32_t ch) {
  le_record_image image = {.revision = 1, .lane_mask = 1, .gain = {1.0f}};
  image.heard_mask = next_rand() % 2u; /* half the takes with effects */
  return le_engine_record_with_image(e, ch, &image);
}

static void check_buffers(le_engine* e) {
  for (int32_t c = 0; c < TRACKS; ++c) {
    const le_track* t = &e->tracks[c];
    for (int i = 0; i < t->undo_count; ++i) {
      const int32_t s = t->undo_stack[i].slot;
      if (s >= 0) CHECK(t->lanes[0].pool[s] != NULL);
    }
    for (int i = 0; i < t->redo_count; ++i) {
      const int32_t s = t->redo_stack[i].slot;
      if (s >= 0) CHECK(t->lanes[0].pool[s] != NULL);
    }
  }
}

/* One step of a save: an image is held, or a block of one is read, or one is
 * let go. */
static long g_reads;
static void save_some(le_engine* e) {
  static int32_t held[8];
  int32_t* h = &held[next_rand() % 8u];
  if (*h == 0) {
    const int32_t id = le_engine_hold_image(e, (int32_t)(next_rand() % TRACKS),
                                            (int32_t)(next_rand() % 3u));
    if (id > 0) *h = id;
    return;
  }
  float out[2 * 256];
  uint32_t stamp = 0;
  const int32_t got = le_engine_hold_read(
      e, *h, 0, (int32_t)(next_rand() % 2u), (int32_t)(next_rand() % CAP), 256,
      out, &stamp);
  CHECK(got >= 0 || got == LE_ERR_NOT_READY || got == LE_ERR_NOT_FOUND);
  if (got > 0) ++g_reads;
  if (got == LE_ERR_NOT_FOUND || next_rand() % 8u == 0) {
    CHECK(le_engine_hold_release(e, *h) == LE_OK);
    *h = 0;
  }
}

/* Ends the performance that runs, if any, and starts the next. */
static void next_performance(le_engine* e, int arm) {
  static char dir[512];
  const char* tmp = getenv("TMPDIR");
  CHECK(perf_disarm(e) == LE_OK);
  CHECK(e->perf.images == NULL);
  if (!arm) return;
  snprintf(dir, sizeof(dir), "%s/segno_memory_races", tmp ? tmp : "/tmp");
  le_perf_target target;
  memset(&target, 0, sizeof(target));
  target.capture_dir = dir;
  target.volume_generation = -1;
  target.reserve_bytes = UINT64_MAX;
  CHECK(le_perf_arm(e, &target) == LE_OK);
}

/* Lets the writer catch up. The presses come faster than a disk takes the files,
 * and a step whose file is still to be written is not given up. Not for ever: an
 * overdub of a loop of a few frames brings an image every lap, faster than they
 * are written, and only the next press ends it. */
static void wait_images(le_engine* e, int most) {
  const long until =
      atomic_load_explicit(&g_blocks, memory_order_relaxed) + 50000;
  while (atomic_load_explicit(&g_blocks, memory_order_relaxed) < until) {
    int n = 0;
    for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) ++n;
    if (n <= most) return;
    sched_yield();
    le_engine_drain_events(e);
  }
}

int main(void) {
  /* SEGNO_MEMORY_SEED runs another set of presses. */
  const char* seed = getenv("SEGNO_MEMORY_SEED");
  if (seed != NULL) g_seed = (uint32_t)strtoul(seed, NULL, 10);
  printf("test_memory_races\n");
  le_test_mem_available_hook = mem_available;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, SR, 1, 2, CAP) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_REVERB) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_count(e, 0, 1) == LE_OK);
  /* As with a device: a hold waits for what the callback still has to say. */
  atomic_store(&e->a_running, 1);
  pthread_t audio;
  CHECK(pthread_create(&audio, NULL, audio_thread, e) == 0);

  const int64_t step = (int64_t)CAP * (int64_t)sizeof(float);
  int taken = 0, refused = 0, undone = 0;
  unsigned long images = 0;
  for (int op = 0; op < OPS && g_failures == 0; ++op) {
    if (op % (OPS / 8) == 0) {
      images += e->perf.next_image_id;
      next_performance(e, 1);
    }
    /* Every second performance the writer falls as far behind as it will. */
    if (op / (OPS / 8) % 2 == 0) wait_images(e, 8);
    const int32_t ch = (int32_t)(next_rand() % TRACKS);
    /* From less than nothing to room for a few steps. */
    g_left = ((int64_t)(next_rand() % 8u) - 1) * step;
    int32_t rc = LE_OK;
    switch (next_rand() % 20u) {
      case 0: case 1: case 2: case 3: case 4: case 5: case 6:
        rc = record(e, ch);
        break;
      case 7: case 8: case 9:
        rc = le_engine_undo(e, ch);
        undone += rc == LE_OK;
        break;
      case 10: case 11:
        rc = le_engine_redo(e, ch);
        break;
      case 12:
        rc = next_rand() % 4u ? le_engine_clear_undoable(e, ch)
                              : le_engine_clear(e, ch);
        break;
      case 13: case 14:
        rc = le_engine_peel(e, ch);
        break;
      case 15:
        rc = le_engine_stop_track(e, ch);
        break;
      case 16: case 17:
        rc = le_engine_play(e, ch);
        break;
      case 18: {
        uint64_t id;
        rc = le_engine_edit_length(e, ch, (int32_t)(next_rand() % 3u), &id);
        break;
      }
      default:
        (void)le_mem_make_room(e, ch, step * (int64_t)(1 + next_rand() % 4u),
                               (le_mem_who)(next_rand() % 3u));
        break;
    }
    rc == LE_OK ? ++taken : ++refused;
    if (next_rand() % 4u) le_engine_drain_events(e); /* the app's poll */
    check_buffers(e);
    for (int i = 0; i < 4; ++i) save_some(e);
    /* Often no block between two presses, and never too many. */
    if (next_rand() % 3u == 0) wait_blocks((int)(1 + next_rand() % 12u));
  }
  next_performance(e, 0);
  atomic_store_explicit(&g_stop, 1, memory_order_release);
  CHECK(pthread_join(audio, NULL) == 0);
  atomic_store(&e->a_running, 0);
  printf("  %d presses taken, %d refused, %d undone, %llu steps given up, "
         "%ld blocks, %ld held blocks read, %lu images brought back\n",
         taken, refused, undone, (unsigned long long)e->steps_dropped,
         (long)atomic_load(&g_blocks), g_reads, images);
  /* The interleaving is the scheduler's; these only prove that it was
   * exercised, with margins no machine should miss. */
  CHECK(e->steps_dropped >= 100);
  CHECK(undone >= 100);
  CHECK(g_reads >= 100);
  CHECK(images >= 100);
  CHECK(atomic_load(&g_blocks) >= 1000);
  le_engine_destroy(e);
  le_test_mem_available_hook = NULL;
  if (g_failures) {
    printf("%d CHECK(S) FAILED\n", g_failures);
    return 1;
  }
  printf("ALL PASSED\n");
  return 0;
}
