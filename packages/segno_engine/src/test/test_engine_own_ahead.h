/* The next moment of each loop, converted ahead of its play head (SEG-288,
 * engine_own_ahead.h): that it is there in time, and that nothing else shows it.
 * The tests of test_engine_own_rate.h run once more with it, beside an engine
 * that plays converted loops. Included by test_engine_core.c after
 * test_engine_own_copy.h. */
#include "engine_own_ahead.h"

/* No two pieces of a window share a place, across the loop's end too. */
static void test_own_ahead_places(void) {
  printf("test_own_ahead_places\n");
  int wrong = 0;
  for (int32_t pieces = 1; pieces < 40000; ++pieces) {
    const int32_t m = le_own_ahead_places(pieces * LE_AHEAD_FRAMES);
    wrong += m < 1 || m > LE_AHEAD_PLACES;
    wrong += le_own_ahead_places(pieces * LE_AHEAD_FRAMES - 1) != m;
    if (pieces <= LE_AHEAD_PLACES) {
      wrong += m != pieces;
      continue;
    }
    /* Inside the loop a window is shorter than the table. Across its end the
     * last places are those before pieces % m, or the table's last ones. */
    const int32_t over = pieces % m;
    wrong += m < LE_AHEAD_WINDOW || (over != 0 && over < LE_AHEAD_WINDOW);
  }
  CHECK(wrong == 0);
}

/* Once it runs, the callback converts nothing itself: forwards, backwards, at
 * half and at twice the speed, over the loop's end, with a pass at a time taken
 * back. It plays what it plays without. */
static void test_own_ahead_is_there_in_time(void) {
  printf("test_own_ahead_is_there_in_time\n");
  enum { LEN = 60000, OWN = 55125, RUN = 2 * LEN + 1000, BLOCK = 64 };
  static float pcm[OWN], heard[2 * OWN];
  for (int32_t i = 0; i < OWN; ++i) {
    pcm[i] = own_audio(0, 0, -1, i, OWN);
    heard[2 * i] = .5f * pcm[i];
    heard[2 * i + 1] = -pcm[i];
  }
  le_engine* e[2];
  le_snapshot snap;
  for (int k = 0; k < 2; ++k) {
    e[k] = le_engine_create();
    CHECK(le_engine_configure(e[k], 48000, 1, 2, LEN) == LE_OK);
    CHECK(le_engine_set_looper_mode(e[k], LE_LOOPER_MODE_FREE) == LE_OK);
    drain(e[k]);
    le_own_source src = {.lanes = 2, .frames = OWN, .rate = 44100, .len = LEN};
    src.pcm[0] = src.pcm[1] = pcm;
    src.heard[1] = heard;
    for (int32_t t = 0; t < 2; ++t) {
      CHECK(le_engine_import_own(e[k], t, 0, &src) == LE_OK);
      CHECK(finalize_layer_history(e[k], t, 0, 0, LEN) == LE_OK);
    }
    CHECK(le_engine_commit_session(e[k], 0, 0) == LE_OK);
    drain(e[k]);
  }
  for (int turn = 0; turn < 4; ++turn) {
    float in[BLOCK] = {0}, out[2][2 * BLOCK];
    uint64_t id;
    int wrong = 0, loud = 0;
    int64_t missed = 0;
    for (int k = 0; k < 2; ++k) {
      le_test_own_ahead = k;
      if (turn == 0) {
        for (int32_t t = 0; t < 2; ++t) CHECK(le_engine_play(e[k], t) == LE_OK);
      }
      if (turn == 1) CHECK(le_engine_toggle_reverse(e[k], 0, &id) == LE_OK);
      if (turn == 2) CHECK(le_engine_set_speed(e[k], 1, 2, &id) == LE_OK);
      if (turn == 3) CHECK(le_engine_set_speed(e[k], 2, 1, &id) == LE_OK);
    }
    for (int32_t f = 0; f < RUN; f += BLOCK) {
      if (f == 100 * BLOCK) missed = atomic_load(&le_test_ahead_missed);
      for (int k = 0; k < 2; ++k) {
        le_test_own_ahead = k;
        le_engine_process(e[k], out[k], in, BLOCK);
        le_engine_get_snapshot(e[k], &snap);
      }
      wrong += memcmp(out[0], out[1], sizeof(out[0])) != 0;
      loud += fabsf(out[1][0]) > 1e-3f;
    }
    CHECK(wrong == 0 && loud > RUN / BLOCK / 2);
    CHECK(atomic_load(&le_test_ahead_missed) == missed);
  }
  CHECK(atomic_load(&le_test_ahead_found) > 4 * RUN / LE_AHEAD_FRAMES);
  le_engine_destroy(e[0]);
  le_engine_destroy(e[1]);
  le_test_own_ahead = 0;
}

static void run_own_ahead_tests(void) {
  test_own_ahead_places();
  test_own_ahead_is_there_in_time();
}

/* [test] with it: 1 as control drains, 2 by the thread. */
static void own_ahead(void (*test)(void), int how) {
  le_test_own_ahead = how;
  const int64_t found = atomic_load(&le_test_ahead_found);
  test();
  CHECK(atomic_load(&le_test_ahead_found) > found);
  le_test_own_ahead = 0;
}

static void test_own_ahead_plays_and_edits(void) {
  own_ahead(test_own_rate_plays_and_edits, 1);
  own_ahead(test_own_rate_plays_and_edits_heard, 1);
}
static void test_own_ahead_plays_and_edits_as_jobs(void) {
  own_ahead(test_own_rate_plays_and_edits_as_jobs, 2);
}
static void test_own_ahead_overdubs(void) {
  own_ahead(test_own_rate_overdubs, 1);
  own_ahead(test_own_rate_overdubs_heard, 1);
  own_ahead(test_own_rate_overdub_effects_tail, 1);
}
static void test_own_ahead_lanes_and_prints(void) {
  own_ahead(test_own_rate_lanes, 1);
  own_ahead(test_own_rate_heard_attach, 1);
  own_ahead(test_own_rate_prints, 1);
  own_ahead(test_own_rate_tempo, 1);
}
static void test_own_ahead_random_presses(void) {
  own_ahead(test_own_rate_random_presses, 1);
}
static void test_own_ahead_random_presses_threaded(void) {
  own_ahead(test_own_rate_random_presses, 2);
}
