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
    /* Lane 2 holds nothing. */
    le_own_source src = {.lanes = 4, .frames = OWN, .rate = 44100, .len = LEN};
    src.pcm[0] = src.pcm[1] = src.pcm[3] = pcm;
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
        /* Not in every block: what is converted then has to be enough. */
        if (f / BLOCK % 16 == 0) le_engine_get_snapshot(e[k], &snap);
      }
      wrong += memcmp(out[0], out[1], sizeof(out[0])) != 0;
      loud += fabsf(out[1][0]) > 1e-3f;
    }
    CHECK(wrong == 0 && loud > RUN / BLOCK / 2);
    CHECK(atomic_load(&le_test_ahead_missed) == missed);
  }
  CHECK(atomic_load(&le_test_ahead_found) > 4 * RUN / LE_AHEAD_FRAMES);
  /* With nobody converting, the callback does it and the count shows it. */
  const _Atomic uint64_t* const late = &e[1]->cb_timing.session.a_ahead_missed;
  const uint64_t before = atomic_load(late);
  for (int32_t f = 0; f < LEN; f += BLOCK) {
    float in[BLOCK] = {0}, out[2 * BLOCK];
    le_engine_process(e[1], out, in, BLOCK);
  }
  CHECK(atomic_load(late) > before);
  le_engine_destroy(e[0]);
  le_engine_destroy(e[1]);
  le_test_own_ahead = 0;
}

/* It keeps up with eight tracks in long buffers and at high speed, and each
 * piece counts once. */
static void test_own_ahead_keeps_up(void) {
  printf("test_own_ahead_keeps_up\n");
  enum { LEN = 240000, TRACKS = 8, MOST = 512 };
  static const struct {
    int block, speed;
  } runs[] = {{512, 1}, {64, 8}, {512, 8}};
  static float pcm[LEN], in[MOST], out[2 * MOST];
  for (int32_t i = 0; i < LEN; ++i) pcm[i] = own_audio(0, 0, -1, i, LEN);
  le_test_own_ahead = 1;
  for (int r = 0; r < 3; ++r) {
    const int block = runs[r].block, speed = runs[r].speed;
    le_snapshot snap;
    uint64_t id;
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 2, LEN) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    drain(e);
    const le_own_source src = own_source(pcm, LEN * 2 / 3, 32000, LEN);
    for (int32_t t = 0; t < TRACKS; ++t) {
      CHECK(le_engine_import_own(e, t, 0, &src) == LE_OK);
      CHECK(finalize_layer_history(e, t, 0, 0, LEN) == LE_OK);
    }
    CHECK(le_engine_commit_session(e, 0, 0) == LE_OK);
    drain(e);
    for (int32_t t = 0; t < TRACKS; ++t) CHECK(le_engine_play(e, t) == LE_OK);
    if (speed != 1) CHECK(le_engine_set_speed(e, speed, 1, &id) == LE_OK);
    int64_t found = 0, missed = 0;
    const int warm = 200, blocks = 8 * LE_AHEAD_FRAMES;
    for (int k = 0; k < warm + blocks; ++k) {
      if (k == warm) {
        found = atomic_load(&le_test_ahead_found);
        missed = atomic_load(&le_test_ahead_missed);
      }
      le_engine_process(e, out, in, (uint32_t)block);
      le_engine_get_snapshot(e, &snap);
    }
    CHECK(atomic_load(&le_test_ahead_missed) == missed);
    const int64_t pieces = (int64_t)TRACKS * blocks * block * speed /
                           LE_AHEAD_FRAMES;
    const int64_t counted = atomic_load(&le_test_ahead_found) - found;
    CHECK(counted > pieces * 95 / 100 && counted < pieces * 105 / 100);
    le_engine_destroy(e);
  }
  le_test_own_ahead = 0;
}

/* A read that comes back to a piece after others took its place finds that it is
 * gone: a play head that was away at another speed keeps no old block. */
static void test_own_ahead_comes_back(void) {
  printf("test_own_ahead_comes_back\n");
  enum { LEN = 200000, AT = 1300, BLOCK = 64 };
  static float pcm[LEN];
  float in[BLOCK] = {0}, out[2 * BLOCK];
  le_snapshot snap;
  for (int32_t i = 0; i < LEN; ++i) pcm[i] = own_audio(0, 0, -1, i, LEN);
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 2, LEN) == LE_OK);
  const le_own_source src = own_source(pcm, LEN * 2 / 3, 32000, LEN);
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  const struct le_own_slot* own =
      le_own_at(e, 0, load_i32(&e->tracks[0].lanes[0].a_live));
  const struct le_own_image* img = le_own_image_of(own);
  const le_own_view v = le_own_look(own, img, 0, LE_SLOT_CLEAN, NULL);
  struct le_own_row row = {0}, filter = {0};
  const float x = le_own_sample(&filter, &v, AT);
  le_test_own_ahead = 1;
  int there = 0;
  for (int32_t f = 0; f < LEN / 2; f += BLOCK) {
    if (f / BLOCK % 4 == 0) le_engine_get_snapshot(e, &snap);
    le_engine_process(e, out, in, BLOCK);
    if (f != AT / BLOCK * BLOCK) continue;
    row.ahead = e->own_rows[0].ahead;
    CHECK(le_own_sample(&row, &v, AT) == x);
    there = row.ahead_pcm != NULL;
  }
  CHECK(there);
  CHECK(le_own_sample(&row, &v, AT) == x);
  CHECK(row.ahead_pcm == NULL);
  le_engine_destroy(e);
  le_test_own_ahead = 0;
}

static void run_own_ahead_tests(void) {
  test_own_ahead_places();
  test_own_ahead_comes_back();
  test_own_ahead_is_there_in_time();
  test_own_ahead_keeps_up();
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
