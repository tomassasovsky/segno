/*
 * test_own_rate_races.c — a running callback against the control thread that
 * publishes, swaps and drops images kept at the rate they were recorded at
 * (SEG-288), for ThreadSanitizer.
 *
 * test_engine_own_rate.h drives both from one thread, so a TSAN run over it
 * would check nothing about the threads that share an image: the callback
 * reading one through the filter, and making the pieces of it a pass writes,
 * while control swaps another in (Undo, Redo), files the layers, edits a loop
 * made of one, gives a lane a heard image, replaces one for a new take and
 * frees it. Here the callback never stops, on the production engine (no test
 * hooks compiled in).
 *
 * It runs in the plain native suite (the functional check) and in the
 * native-tests-tsan job (NATIVE_TESTS_ONLY=races, -fsanitize=thread).
 */
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "engine_own_copy.h"
#include "engine_own_rate.h"
#include "engine_private.h"
#include "segno_engine_api.h"

/* On macOS le_rt_prefault faults a page in with an atomic add of zero, which
 * may meet the callback's reads and writes and changes nothing (rt_alloc.h).
 * Linux 5.14 and later has no such store. */
const char* __tsan_default_suppressions(void);
const char* __tsan_default_suppressions(void) {
  return "race:le_rt_prefault\n";
}

static int g_failures = 0;
#define CHECK(c)                                                   \
  do {                                                             \
    if (!(c)) {                                                    \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); \
      ++g_failures;                                                \
    }                                                              \
  } while (0)

enum {
  RATE = 44100,
  DEVICE_RATE = 48000,
  FRAMES = 4410, /* a tenth of a second */
  LEN = 4800,
  LANES = 2,
  IMAGES = 3, /* one Undo step, the live one, one Redo step */
  BLOCK = 64,
  PASS = 125, /* blocks of an overdub, at most */
  ROUNDS = 40
};
#define LEVEL 0.2f

static le_engine* g_engine;
static _Atomic int g_stop;
static _Atomic long g_blocks;
static _Atomic int g_bad_blocks;

static void sleep_us(long us) {
  struct timespec ts = {0, us * 1000L};
  nanosleep(&ts, NULL);
}

static void* audio_thread(void* arg) {
  (void)arg;
  float in[BLOCK * 2], out[BLOCK * 2];
  int dubbed = 0;
  while (!atomic_load_explicit(&g_stop, memory_order_acquire)) {
    /* Each lap of a pass adds the input once more. However late control ends
     * it, it adds no more than PASS blocks. */
    const int state = atomic_load_explicit(&g_engine->tracks[0].a_state,
                                           memory_order_relaxed);
    dubbed = state == LE_TRACK_OVERDUBBING ? dubbed + 1 : 0;
    for (int i = 0; i < BLOCK * 2; ++i) in[i] = dubbed < PASS ? 0.05f : 0.0f;
    le_engine_process(g_engine, out, in, BLOCK);
    for (int i = 0; i < BLOCK * 2; ++i) {
      /* Two lanes, and a turn over the old audio at most. */
      if (!(fabsf(out[i]) <= 8.0f * LEVEL)) {
        atomic_fetch_add_explicit(&g_bad_blocks, 1, memory_order_relaxed);
        break;
      }
    }
    atomic_fetch_add_explicit(&g_blocks, 1, memory_order_relaxed);
    sleep_us(50);
  }
  return NULL;
}

/* Waits until [cond], which may have to wait for the callback... */
#define UNTIL(cond) UNTIL_IN(200000, cond)
#define UNTIL_IN(most, cond)                           \
  do {                                                 \
    int tries = 0;                                     \
    while (!(cond) && ++tries < (most)) sleep_us(100); \
    CHECK(tries < (most));                             \
  } while (0)
/* ...and [call], until the engine takes it. */
#define UNTIL_OK(call) UNTIL((call) == LE_OK)

static void blocks_pass(long n) {
  const long from = atomic_load_explicit(&g_blocks, memory_order_relaxed);
  while (atomic_load_explicit(&g_blocks, memory_order_relaxed) < from + n) {
    sleep_us(50);
  }
}

/* The block that applies a Clear may still read the track's buffer pointers,
 * which every import replaces: an import that stages its length before that
 * block has mixed a frame has it fade the loop out. The buffers outlive that
 * (le_retire_buffer); the pointers are plain. */
static void clear_lands(void) { blocks_pass(2); }

/* Image [o] of a history: lane 1 has a heard image in every other round. */
static void load_images(int round) {
  static float pcm[LANES][FRAMES], heard[2 * FRAMES];
  int32_t kinds[IMAGES], zeros[IMAGES], lens[IMAGES];
  for (int32_t o = 0; o < IMAGES; ++o) {
    for (int l = 0; l < LANES; ++l) {
      for (int i = 0; i < FRAMES; ++i) {
        pcm[l][i] = LEVEL * (float)sin(0.05 * (o + 1) * (l + 1) * i);
        heard[2 * i] = heard[2 * i + 1] = pcm[l][i];
      }
    }
    le_own_source s;
    memset(&s, 0, sizeof(s));
    s.lanes = LANES;
    s.frames = FRAMES;
    s.rate = RATE;
    s.len = LEN;
    s.pcm[0] = pcm[0];
    s.pcm[1] = pcm[1];
    s.heard[1] = round & 1 ? heard : NULL;
    UNTIL_OK(le_engine_import_own(g_engine, 0, o, &s));
    kinds[o] = LE_HIST_LAYER;
    zeros[o] = 0;
    lens[o] = LEN;
  }
  CHECK(le_engine_finalize_history(g_engine, 0, kinds, zeros, zeros,
                                   IMAGES - 1, 1, lens, IMAGES) == LE_OK);
  CHECK(le_engine_commit_session(g_engine, 0, 0) == LE_OK);
}

/* What control reads of an image the callback plays. */
static void check_export(float* first, int round) {
  static float now[LEN];
  CHECK(le_engine_export_track_lane(g_engine, 0, 0, now, LEN) == LEN);
  if (round == 0) memcpy(first, now, sizeof(now));
  CHECK(memcmp(first, now, sizeof(now)) == 0);
}

/* What the engine reports of the track, once it has taken in what the callback
 * told it. */
static le_track_snapshot track_now(void) {
  static le_snapshot snap;
  le_engine_get_snapshot(g_engine, &snap);
  return snap.tracks[0];
}

/* Whether the live image has the echoes of its last pass: the engine keeps the
 * key it had without them (le_audio_rev_bump_finished). */
static int echoes_added(void) {
  le_track* t = &g_engine->tracks[0];
  (void)track_now(); /* drains */
  const uint32_t key = atomic_load(&t->a_src_key);
  return le_track_unfinished_key(t, key) != key;
}

/* Passes over the live image, the last ones over what the first left, with a
 * heard image for a lane that has none in between. In some rounds the echoes of
 * the last are added to the lanes'. Taken back, the last one often while its
 * layer is still on its way, the loop is as it was. */
static void overdub(int round) {
  static float before[LANES][LEN], after[LEN];
  le_engine* e = g_engine;
  const int echoes = round % 20 == 1;
  if (echoes) {
    /* They are added only while the loop plays at its own timing. Speed and
     * Reverse have moved it off that; a Clear and its Undo put it back. */
    UNTIL_OK(le_engine_clear_undoable(e, 0));
    UNTIL_OK(le_engine_undo(e, 0));
  }
  UNTIL(track_now().undo_depth == 1);
  for (int l = 0; l < LANES; ++l) {
    CHECK(le_engine_export_track_lane(e, 0, l, before[l], LEN) == LEN);
  }
  for (int pass = 0; pass < 3; ++pass) {
    UNTIL_OK(le_engine_record(e, 0));
    blocks_pass(5 + (7 * round + 40 * pass) % (PASS - 5)); /* a lap is 75 */
    UNTIL_OK(le_engine_record(e, 0));
    blocks_pass(2 + (round + pass) % 4);
    if (pass == 1) UNTIL_OK(le_engine_heard_attach(e, 0, LANES));
  }
  if (echoes) {
    blocks_pass(20); /* the last pass has faded out */
    /* The worker renders them first, at a low priority: with a sanitizer on a
     * busy machine that took 16 s. */
    UNTIL_IN(1000000, echoes_added());
    blocks_pass(10);
  }
  do {
    UNTIL_OK(le_engine_undo(e, 0));
    UNTIL(!track_now().layer_in_flight);
    blocks_pass(round % 3);
  } while (track_now().undo_depth > 1);
  for (int l = 0; l < LANES; ++l) {
    CHECK(le_engine_export_track_lane(e, 0, l, after, LEN) == LEN);
    CHECK(memcmp(before[l], after, sizeof(after)) == 0);
  }
}

/* Whether the track plays its original from a whole copy of it. */
static int copy_plays(void) {
  (void)track_now(); /* drains */
  const struct le_own_slot* own = le_own_at(
      g_engine, 0, atomic_load(&g_engine->tracks[0].lanes[0].a_live));
  return own != NULL && own->map != NULL && le_own_needs(own) == NULL &&
         le_own_untouched(own) && !own->giving;
}

/* The copy of the live image is made, given up and made again, and what comes
 * next finds it at any of that. */
static void copies(int round) {
  static float before[LEN], after[LEN];
  CHECK(le_engine_export_track_lane(g_engine, 0, 0, before, LEN) == LEN);
  UNTIL(copy_plays());
  CHECK(le_engine_export_track_lane(g_engine, 0, 0, after, LEN) == LEN);
  CHECK(memcmp(before, after, sizeof(after)) == 0);
  if (round % 4 == 0) return;
  UNTIL((track_now(), le_own_copy_give(g_engine, INT64_MAX) > 0));
  if (round % 4 == 1) return;
  const struct le_own_slot* own = le_own_at(
      g_engine, 0, atomic_load(&g_engine->tracks[0].lanes[0].a_live));
  UNTIL((track_now(), !own->giving)); /* and the next one begins */
  CHECK(le_engine_export_track_lane(g_engine, 0, 0, after, LEN) == LEN);
  CHECK(memcmp(before, after, sizeof(after)) == 0);
  if (round % 4 == 2) UNTIL(copy_plays());
}

int main(void) {
  static float first[LEN];
  uint64_t id;
  le_engine* e = g_engine = le_engine_create();
  CHECK(le_engine_configure(e, DEVICE_RATE, 2, 2, DEVICE_RATE) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  CHECK(le_engine_set_rec_dub(e, 0) == LE_OK);
  /* What is recorded has echoes that go on after it. */
  for (int c = 0; c < 2; ++c) {
    CHECK(le_engine_set_monitor_input(e, c, 1) == LE_OK);
    CHECK(le_engine_set_monitor_input_fx(e, c, 0, LE_FX_DELAY) == LE_OK);
    CHECK(le_engine_set_monitor_input_fx_count(e, c, 1) == LE_OK);
  }
  pthread_t audio;
  CHECK(pthread_create(&audio, NULL, audio_thread, NULL) == 0);
  blocks_pass(2);

  for (int round = 0; round < ROUNDS; ++round) {
    load_images(round);
    UNTIL_OK(le_engine_play(e, 0));
    blocks_pass(round % 7);
    check_export(first, round);
    if (round % 3 != 0) copies(round);
    UNTIL_OK(le_engine_undo(e, 0));
    UNTIL_OK(le_engine_redo(e, 0));
    UNTIL_OK(le_engine_redo(e, 0));
    blocks_pass(round % 3);
    UNTIL_OK(le_engine_undo(e, 0));
    UNTIL_OK(le_engine_heard_attach(e, 0, 0));
    UNTIL_OK(le_engine_set_speed(e, 2, 1, &id));
    UNTIL_OK(le_engine_toggle_reverse(e, 0, &id));
    blocks_pass(round % 5);
    UNTIL_OK(le_engine_set_speed(e, 1, 1, &id));
    UNTIL_OK(le_engine_set_lane_count(e, 0, LANES + 1));
    UNTIL_OK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id));
    UNTIL_OK(le_engine_undo(e, 0));
    UNTIL_OK(le_engine_toggle_reverse(e, 0, &id)); /* forwards again */
    blocks_pass(1);
    if (round % 5 == 0) copies(round);
    overdub(round);
    UNTIL_OK(le_engine_clear_undoable(e, 0));
    blocks_pass(round % 4);
    UNTIL_OK(le_engine_undo(e, 0)); /* the Clear */
    blocks_pass(round % 4);
    UNTIL_OK(le_engine_clear(e, 0));
    if (round & 1) {
      /* Its lanes go, and the images with them. */
      UNTIL_OK(le_engine_set_lane_count(e, 0, 1));
      for (int i = 0; i < 20000 && e->own_count[0] > 0; ++i) {
        (void)track_now(); /* drains */
        sleep_us(100);
      }
      CHECK(e->own_count[0] == 0);
      clear_lands();
      continue;
    }
    clear_lands();
    /* A new take in its place. */
    UNTIL_OK(le_engine_record(e, 0));
    blocks_pass(3);
    UNTIL_OK(le_engine_record(e, 0));
    blocks_pass(3);
    UNTIL_OK(le_engine_clear(e, 0));
    clear_lands();
  }

  atomic_store_explicit(&g_stop, 1, memory_order_release);
  CHECK(pthread_join(audio, NULL) == 0);
  printf("  %d rounds, %ld blocks\n", (int)ROUNDS, (long)atomic_load(&g_blocks));
  CHECK(atomic_load(&g_bad_blocks) == 0);
  le_engine_destroy(e);
  if (g_failures) {
    printf("%d CHECK(S) FAILED\n", g_failures);
    return 1;
  }
  printf("ALL PASSED\n");
  return 0;
}
