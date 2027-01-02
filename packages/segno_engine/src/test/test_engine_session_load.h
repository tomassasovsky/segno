/* Opening a session straight into the engine (SEG-288): an image that comes in
 * blocks (le_engine_import_begin, le_engine_import_write), and the memory of the
 * loops it replaces (le_engine_release_loops). Included by test_engine_core.c
 * after test_engine_memory.h (reuses its helpers and those of
 * test_engine_heard.h). */

#define SL_LEN 30011 /* no multiple of a block, nor of LE_LAYER_QUANTUM */

/* One image, [block] frames at a time. */
static void sl_image(le_engine* e, int32_t lane, int32_t ordinal, int32_t heard,
                     const float* pcm, int32_t frames, int32_t block) {
  CHECK(le_engine_import_begin(e, 0, lane, ordinal, heard, frames) == LE_OK);
  for (int32_t at = 0; at < frames; at += block) {
    const int32_t n = frames - at < block ? frames - at : block;
    CHECK(le_engine_import_write(e, 0, lane, ordinal, heard,
                                 pcm + at * (heard ? 2 : 1), n) == LE_OK);
  }
}

/* A session that comes in blocks is the one that comes whole, sample for sample,
 * also in slots that held longer images before. */
static void test_session_load_in_blocks(void) {
  printf("test_session_load_in_blocks\n");
  enum { IMAGES = 3, LANES = 2 };
  static float clean[SL_LEN], heard[2 * SL_LEN], got[2 * SL_LEN];
  static float old[6 * SL_LEN];
  for (int32_t i = 0; i < 6 * SL_LEN; ++i) old[i] = 9.0f;
  le_engine* e = heard_engine(48000 * 4);
  for (int32_t l = 0; l < LANES; ++l) {
    for (int32_t o = 0; o < IMAGES; ++o) {
      CHECK(le_engine_import_layer(e, 0, l, o, old, 3 * SL_LEN) == LE_OK);
      CHECK(le_engine_import_layer_heard(e, 0, l, o, old, 3 * SL_LEN) == LE_OK);
    }
  }
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  const int32_t blocks[IMAGES] = {1 << 15, 777, SL_LEN};
  for (int32_t l = 0; l < LANES; ++l) {
    for (int32_t o = 0; o < IMAGES; ++o) {
      for (int32_t i = 0; i < SL_LEN; ++i) {
        clean[i] = (float)(i + 1 + 100000 * (o + IMAGES * l));
        heard[2 * i] = clean[i] + 0.25f;
        heard[2 * i + 1] = -clean[i];
      }
      sl_image(e, l, o, 0, clean, SL_LEN, blocks[o]);
      if (o != 1) sl_image(e, l, o, 1, heard, SL_LEN, blocks[o]);
    }
  }
  CHECK(finalize_layer_history(e, 0, 1, 1, SL_LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, SL_LEN, 0) == LE_OK);
  drain(e);
  for (int32_t l = 0; l < LANES; ++l) {
    for (int32_t o = 0; o < IMAGES; ++o) {
      const float first = (float)(1 + 100000 * (o + IMAGES * l));
      CHECK(le_engine_export_layer(e, 0, l, o, got, SL_LEN) == SL_LEN);
      int32_t wrong = 0;
      for (int32_t i = 0; i < SL_LEN; ++i) wrong += got[i] != first + (float)i;
      CHECK(wrong == 0);
      const int32_t n = le_engine_export_layer_heard(e, 0, l, o, got, SL_LEN);
      CHECK(n == (o == 1 ? 0 : SL_LEN));
      for (int32_t i = 0; i < n; ++i) {
        wrong += got[2 * i] != first + (float)i + 0.25f ||
                 got[2 * i + 1] != -(first + (float)i);
      }
      CHECK(wrong == 0);
      /* Nothing of the longer image is left behind this one. */
      const le_lane* ln = &e->tracks[0].lanes[l];
      for (int32_t i = SL_LEN; i < ln->pool_cap[o]; ++i) {
        wrong += i < LE_LAYER_QUANTUM && ln->pool[o][i] != 0.0f;
      }
      CHECK(wrong == 0);
    }
  }
  le_engine_destroy(e);
}

/* What an import refuses: a history over an image that is not whole, the next
 * image before that, more than it asked for, another image, and a track that was
 * cleared or plays. */
static void test_session_load_refusals(void) {
  printf("test_session_load_refusals\n");
  static float pcm[2 * SL_LEN];
  le_engine* e = heard_engine(48000 * 4);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 1) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 1, 100) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 48000 * 4 + 1) ==
        LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 100) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, NULL, 1) == LE_ERR_INVALID);
  CHECK(finalize_layer_history(e, 0, 0, 0, 100) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 60) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 41) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 1, 0, pcm, 40) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 1, 100) == LE_ERR_INVALID);
  CHECK(finalize_layer_history(e, 0, 0, 0, 100) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 40) == LE_OK);
  /* The heard image is as long as the clean one, and has to be whole too. */
  CHECK(le_engine_import_begin(e, 0, 0, 0, 1, 99) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 1, 100) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, 100) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 1, pcm, 99) == LE_OK);
  /* A Clear ends it. What comes after starts over. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_import_write(e, 0, 0, 0, 1, pcm, 1) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 50) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 50) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, 50) == LE_OK);
  CHECK(le_engine_commit_session(e, 50, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 50) == LE_ERR_INVALID);
  /* Every lane has to be whole, not only the first, which comes first. */
  CHECK(le_engine_import_begin(e, 1, 1, 0, 0, 100) == LE_ERR_INVALID);
  CHECK(le_engine_import_layer(e, 1, 0, 0, pcm, 100) == LE_OK);
  CHECK(le_engine_import_begin(e, 1, 1, 0, 0, 100) == LE_OK);
  CHECK(finalize_layer_history(e, 1, 0, 0, 100) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

/* No image that lacks audio is ever published: not one passed over, not one of
 * a lane that started over, not with the history left out, and nothing written
 * late changes what is whole. */
static void test_session_load_torn(void) {
  printf("test_session_load_torn\n");
  static float pcm[6000], got[6000];
  for (int32_t i = 0; i < 6000; ++i) pcm[i] = 0.5f;
  le_engine* e = heard_engine(48000);
  /* Passed over for the next. */
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 200) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 60) == LE_OK);
  CHECK(le_engine_import_layer(e, 0, 0, 1, pcm, 200) == LE_ERR_INVALID);
  CHECK(le_engine_commit_session(e, 200, 0) == LE_ERR_INVALID);
  /* Its lane started over. */
  CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, 200) == LE_OK);
  CHECK(le_engine_import_begin(e, 0, 0, 1, 0, 200) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 1, 0, pcm, 60) == LE_OK);
  CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, 200) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 1, 0, 200) == LE_ERR_INVALID);
  /* The one that the lane had before it started over is of another session. */
  CHECK(le_engine_import_layer(e, 0, 0, 1, pcm, 200) == LE_OK);
  CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, 200) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 1, 0, 200) == LE_ERR_INVALID);
  /* Without a history the commit refuses it, in every mode. */
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 200) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 60) == LE_OK);
  CHECK(le_engine_commit_session(e, 200, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  CHECK(le_engine_commit_session(e, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  /* A whole take in its place ends it, and a late block does not reach it. */
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 6000) == LE_OK);
  CHECK(le_engine_import_track_lane(e, 0, 0, pcm, 100) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 100) == LE_ERR_INVALID);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  /* So does a Clear: what a lane had before it is not of the next session, and
   * does not keep that back. */
  CHECK(le_engine_import_layer(e, 1, 0, 0, pcm, 200) == LE_OK);
  CHECK(le_engine_import_layer(e, 1, 1, 0, pcm, 200) == LE_OK);
  CHECK(le_engine_clear(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_import_layer(e, 1, 0, 0, pcm, 200) == LE_OK);
  CHECK(finalize_layer_history(e, 1, 0, 0, 200) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 1, 1, 0, 0, 200) == LE_OK);
  CHECK(le_engine_clear(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_import_track_lane(e, 1, 0, pcm, 100) == LE_OK);
  CHECK(le_engine_commit_session(e, 100, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_clear(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 6000) == LE_OK);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_import_track_lane(e, 0, 0, pcm, 100) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 100) == LE_ERR_INVALID);
  CHECK(le_engine_commit_session(e, 100, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  /* Nor does one change an image with a history. */
  CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, 200) == LE_OK);
  CHECK(le_engine_import_begin(e, 0, 0, 1, 0, 200) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, 200) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 1, 0, pcm, 60) == LE_ERR_INVALID);
  CHECK(le_engine_commit_session(e, 200, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_export_layer(e, 0, 0, 0, got, 200) == 200);
  CHECK(got[0] == 0.5f && got[199] == 0.5f);
  le_engine_destroy(e);
  /* A device that opens anew in the middle of an import ends it: the next
   * session does not need that track. */
  for (int reopen = 0; reopen < 2; ++reopen) {
    e = heard_engine(48000);
    CHECK(le_engine_import_begin(e, 1, 0, 0, 0, 200) == LE_OK);
    CHECK(le_engine_import_write(e, 1, 0, 0, 0, pcm, 60) == LE_OK);
    if (reopen) {
      int32_t outcome = 0;
      int32_t dropped = 0;
      CHECK(le_engine_reopen_configured(e, 48000, 1, 2, 48000, &outcome,
                                        &dropped) == LE_OK);
      CHECK(dropped == 1 << 1);
    } else {
      CHECK(le_engine_configure(e, 48000, 1, 2, 48000) == LE_OK);
    }
    CHECK(le_engine_import_write(e, 1, 0, 0, 0, pcm, 60) == LE_ERR_INVALID);
    CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, 200) == LE_OK);
    CHECK(finalize_layer_history(e, 0, 0, 0, 200) == LE_OK);
    CHECK(le_engine_commit_session(e, 200, 0) == LE_OK);
    le_engine_destroy(e);
  }
}

/* The loops of the session before give their memory back, and only once nothing
 * can bring them back and the callback is through with them. */
static void test_session_release_loops(void) {
  printf("test_session_release_loops\n");
  enum { LEN = 6000 };
  static float pcm[2 * LEN];
  for (int32_t i = 0; i < 2 * LEN; ++i) pcm[i] = 0.5f;
  le_engine* e = heard_engine(48000 * 4);
  le_engine_drain_events(e);
  drain(e);
  CHECK(le_engine_release_loops(NULL) == LE_ERR_INVALID);
  for (int round = 0; round < 2; ++round) {
    for (int32_t o = 0; o < 4; ++o) {
      sl_image(e, 0, o, 0, pcm, LEN, 1000);
      sl_image(e, 0, o, 1, pcm, LEN, 1000);
    }
    CHECK(le_engine_release_loops(e) == LE_ERR_INVALID); /* staged */
    CHECK(finalize_layer_history(e, 0, 2, 1, LEN) == LE_OK);
    CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
    drain(e);
    CHECK(le_engine_play(e, 0) == LE_OK);
    drain(e);
    le_engine_drain_events(e);
    CHECK(le_engine_release_loops(e) == LE_ERR_INVALID); /* it plays */
    CHECK(mem_held(e) >= (int64_t)4 * 3 * LEN * (int64_t)sizeof(float));
    CHECK(le_engine_clear(e, 0) == LE_OK);
    CHECK(le_engine_release_loops(e) != LE_OK); /* the Clear has not run */
    int32_t rc = LE_ERR_NOT_READY;
    for (int i = 0; i < 8 && rc == LE_ERR_NOT_READY; ++i) {
      drain(e); /* blocks of the callback, and nothing else */
      rc = le_engine_release_loops(e);
    }
    CHECK(rc == LE_OK);
    CHECK(mem_held(e) == 0);
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      if (s == load_i32(&e->tracks[0].lanes[0].a_live)) continue;
      CHECK(e->tracks[0].lanes[0].pool[s] == NULL);
      CHECK(!le_heard_has(e, 0, 0, s));
    }
  }
  /* A take a Clear can bring back stays. */
  sl_image(e, 0, 0, 0, pcm, LEN, LEN);
  CHECK(finalize_layer_history(e, 0, 0, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  CHECK(le_engine_release_loops(e) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

/* A take that only Redo has keeps its memory, one on any track counts, and so
 * does a step that a save still reads. */
static void test_session_release_checks(void) {
  printf("test_session_release_checks\n");
  enum { LEN = 6000 };
  static float pcm[LEN], got[LEN];
  for (int32_t i = 0; i < LEN; ++i) pcm[i] = 0.5f;
  le_engine* e = heard_engine(48000 * 4);
  CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, LEN) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_undo(e, 0) == LE_OK); /* to EMPTY */
  drain(e);
  le_engine_drain_events(e);
  drain(e);
  CHECK(e->tracks[0].undo_count == 0 && e->tracks[0].redo_count == 1);
  CHECK(le_engine_release_loops(e) == LE_ERR_INVALID);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  for (int32_t o = 0; o < 2; ++o) {
    CHECK(le_engine_import_layer(e, 1, 0, o, pcm, LEN) == LE_OK);
  }
  CHECK(finalize_layer_history(e, 1, 1, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  drain(e);
  CHECK(le_engine_release_loops(e) == LE_ERR_INVALID);
  const int32_t step = le_engine_hold_image(e, 1, 0);
  const int32_t loop = le_engine_hold_image(e, 1, 1);
  CHECK(step > 0 && loop > 0);
  CHECK(le_engine_clear(e, 1) == LE_OK);
  for (int i = 0; i < 8; ++i) {
    drain(e);
    le_engine_drain_events(e);
    CHECK(le_engine_release_loops(e) != LE_OK);
  }
  uint32_t stamp = 0;
  CHECK(le_engine_hold_read(e, step, 0, 0, 0, LEN, got, &stamp) == LEN);
  CHECK(got[0] == 0.5f && got[LEN - 1] == 0.5f);
  CHECK(le_engine_hold_read(e, loop, 0, 0, 0, LEN, got, &stamp) == LEN);
  CHECK(le_engine_hold_release(e, step) == LE_OK);
  CHECK(le_engine_hold_release(e, loop) == LE_OK);
  CHECK(le_engine_release_loops(e) == LE_OK);
  CHECK(mem_held(e) == 0);
  le_engine_destroy(e);
}

#define SLO_RATE 44100
#define SLO_FRAMES 27573 /* no multiple of a block */
#define SLO_LEN 30013    /* a little more than they take at 48 kHz */
#define SLO_IMAGES 3
#define SLO_LANES 2

static float slo_clean[SLO_IMAGES][SLO_LANES][SLO_FRAMES];
static float slo_heard[SLO_IMAGES][SLO_LANES][2 * SLO_FRAMES];

static void slo_audio(void) {
  for (int32_t o = 0; o < SLO_IMAGES; ++o) {
    for (int32_t l = 0; l < SLO_LANES; ++l) {
      for (int32_t i = 0; i < SLO_FRAMES; ++i) {
        const float x = sinf((float)i * (.01f + .013f * (float)(o + 3 * l)));
        slo_clean[o][l][i] = x;
        slo_heard[o][l][2 * i] = .5f * x;
        slo_heard[o][l][2 * i + 1] = -.25f * x;
      }
    }
  }
}

/* Image 1 was recorded without an input chain. */
static int slo_has_heard(int32_t o) { return o != 1; }

/* One part of an image at a rate of its own, [block] frames at a time. */
static void slo_image(le_engine* e, int32_t lane, int32_t o, int heard,
                      int32_t block) {
  const float* pcm = heard ? slo_heard[o][lane] : slo_clean[o][lane];
  CHECK(le_engine_import_begin_own(e, 0, lane, o, heard, SLO_FRAMES, SLO_RATE,
                                   SLO_LEN) == LE_OK);
  for (int32_t at = 0; at < SLO_FRAMES; at += block) {
    const int32_t n = SLO_FRAMES - at < block ? SLO_FRAMES - at : block;
    CHECK(le_engine_import_write(e, 0, lane, o, heard,
                                 pcm + at * (heard ? 2 : 1), n) == LE_OK);
  }
}

/* A session recorded at another rate that comes in blocks is the one that comes
 * whole: what it holds, what it takes, and what is heard of it. */
static void test_session_load_own_rate_in_blocks(void) {
  printf("test_session_load_own_rate_in_blocks\n");
  static float a[2 * SLO_LEN], b[2 * SLO_LEN];
  slo_audio();
  le_engine* e[2];
  for (int k = 0; k < 2; ++k) {
    e[k] = heard_engine(48000 * 4);
    /* The slots had longer images of the device's rate before. */
    for (int32_t i = 0; i < 2 * SLO_LEN; ++i) a[i] = 9.0f;
    for (int32_t l = 0; l < SLO_LANES; ++l) {
      CHECK(le_engine_import_layer(e[k], 0, l, 0, a, 2 * SLO_LEN) == LE_OK);
      CHECK(le_engine_import_layer_heard(e[k], 0, l, 0, a, SLO_LEN) != LE_OK);
    }
    CHECK(le_engine_clear(e[k], 0) == LE_OK);
    drain(e[k]);
  }
  const int32_t blocks[SLO_IMAGES] = {1 << 15, 777, SLO_FRAMES};
  for (int32_t l = 0; l < SLO_LANES; ++l) {
    for (int32_t o = 0; o < SLO_IMAGES; ++o) {
      slo_image(e[0], l, o, 0, blocks[o]);
      if (slo_has_heard(o)) slo_image(e[0], l, o, 1, blocks[o]);
    }
  }
  for (int32_t o = 0; o < SLO_IMAGES; ++o) {
    le_own_source src = {.lanes = SLO_LANES, .frames = SLO_FRAMES,
                         .rate = SLO_RATE, .len = SLO_LEN};
    for (int32_t l = 0; l < SLO_LANES; ++l) {
      src.pcm[l] = slo_clean[o][l];
      if (slo_has_heard(o)) src.heard[l] = slo_heard[o][l];
    }
    CHECK(le_engine_import_own(e[1], 0, o, &src) == LE_OK);
  }
  CHECK(mem_own_held(e[0]) == mem_own_held(e[1]));
  /* No more than was said, but for the filter's reach at most. */
  const int64_t said =
      SLO_LANES *
      (3 * le_engine_import_bytes(e[0], SLO_FRAMES, SLO_RATE, SLO_LEN, 0) +
       2 * le_engine_import_bytes(e[0], SLO_FRAMES, SLO_RATE, SLO_LEN, 1));
  CHECK(mem_own_held(e[0]) <= said);
  CHECK(mem_own_held(e[0]) >= said - SLO_LANES * 7 * LE_OWN_MAX_TAPS *
                                         (int64_t)sizeof(float));
  for (int k = 0; k < 2; ++k) {
    CHECK(finalize_layer_history(e[k], 0, 1, 1, SLO_LEN) == LE_OK);
    CHECK(le_engine_commit_session(e[k], SLO_LEN, 0) == LE_OK);
    drain(e[k]);
  }
  for (int32_t l = 0; l < SLO_LANES; ++l) {
    CHECK(atomic_load(&e[0]->heard[0][l].a_slots) ==
          atomic_load(&e[1]->heard[0][l].a_slots));
    for (int32_t o = 0; o < SLO_IMAGES; ++o) {
      CHECK(le_engine_export_layer(e[0], 0, l, o, a, SLO_LEN) == SLO_LEN);
      CHECK(le_engine_export_layer(e[1], 0, l, o, b, SLO_LEN) == SLO_LEN);
      CHECK(memcmp(a, b, SLO_LEN * sizeof(float)) == 0);
      CHECK(fabsf(a[0] - slo_clean[o][l][0]) < 1e-3f);
      const int32_t n = slo_has_heard(o) ? SLO_LEN : 0;
      CHECK(le_engine_export_layer_heard(e[0], 0, l, o, a, SLO_LEN) == n);
      CHECK(le_engine_export_layer_heard(e[1], 0, l, o, b, SLO_LEN) == n);
      CHECK(memcmp(a, b, 2 * (size_t)n * sizeof(float)) == 0);
    }
  }
  for (int k = 0; k < 2; ++k) CHECK(le_engine_play(e[k], 0) == LE_OK);
  float in[256] = {0}, out[2][512];
  float peak = 0.0f;
  for (int32_t at = 0; at < 2 * SLO_LEN; at += 256) { /* over the loop's end */
    for (int k = 0; k < 2; ++k) le_engine_process(e[k], out[k], in, 256);
    CHECK(memcmp(out[0], out[1], sizeof(out[0])) == 0);
    for (int i = 0; i < 512; ++i) peak = fmaxf(peak, fabsf(out[0][i]));
  }
  CHECK(peak > .1f);
  for (int k = 0; k < 2; ++k) le_engine_destroy(e[k]);
}

/* What such an import refuses, and that no image that lacks audio is ever
 * published. */
static void test_session_load_own_rate_refusals(void) {
  printf("test_session_load_own_rate_refusals\n");
  slo_audio();
  const float* pcm = slo_heard[0][0];
  le_engine* e = heard_engine(48000);
#define SLO_BEGIN(lane, o, heard, frames, rate, len) \
  le_engine_import_begin_own(e, 0, lane, o, heard, frames, rate, len)
  CHECK(SLO_BEGIN(0, 0, 0, 100, 48000, 100) == LE_ERR_INVALID); /* no rate of its own */
  CHECK(SLO_BEGIN(0, 0, 0, 0, 44100, 100) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 0, 100, 0, 100) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 0, INT32_MAX, 44100, 100) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 0) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 48001) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 1, 100, 44100, 109) == LE_ERR_INVALID); /* no clean one */
  CHECK(SLO_BEGIN(1, 0, 0, 100, 44100, 109) == LE_ERR_INVALID); /* nor lane 0's */
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 109) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 60) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 41) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 0) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 1, pcm, 1) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 1, 100, 44100, 109) == LE_ERR_INVALID); /* not whole */
  CHECK(SLO_BEGIN(1, 0, 0, 100, 44100, 109) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 1, 0, 100, 44100, 109) == LE_ERR_INVALID);
  CHECK(le_engine_import_begin(e, 0, 0, 1, 0, 109) == LE_ERR_INVALID);
  CHECK(finalize_layer_history(e, 0, 0, 0, 109) == LE_ERR_INVALID);
  CHECK(le_engine_commit_session(e, 109, 0) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 40) == LE_OK);
  /* Every part of an image has the same length and rate. */
  CHECK(SLO_BEGIN(0, 0, 1, 99, 44100, 109) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 1, 100, 44099, 109) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(1, 0, 0, 100, 44100, 108) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(0, 0, 1, 100, 44100, 109) == LE_OK);
  CHECK(SLO_BEGIN(0, 0, 1, 100, 44100, 109) == LE_ERR_INVALID);
  CHECK(finalize_layer_history(e, 0, 0, 0, 109) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 1, pcm, 100) == LE_OK);
  CHECK(SLO_BEGIN(1, 0, 0, 100, 44100, 109) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, 109) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 1, 0, 0, pcm, 100) == LE_OK);
  /* It is not the length that it was said to stand for. */
  CHECK(finalize_layer_history(e, 0, 0, 0, 108) == LE_ERR_INVALID);
  /* Lane 0 began it anew: what lane 1 had of it is gone. */
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 109) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 100) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, 109) == LE_ERR_INVALID);
  CHECK(SLO_BEGIN(1, 0, 0, 100, 44100, 109) == LE_OK);
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 109) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 1, 0, 0, pcm, 100) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 100) == LE_OK);
  /* Nor is an image half at one rate and half at the other. */
  CHECK(le_engine_import_layer(e, 0, 1, 0, pcm, 109) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 0, 0, 109) == LE_ERR_INVALID);
  CHECK(le_engine_import_layer(e, 0, 0, 0, pcm, 109) == LE_OK);
  CHECK(SLO_BEGIN(1, 0, 0, 100, 44100, 109) == LE_ERR_INVALID);
  /* A Clear ends it. */
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 109) == LE_OK);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 1) == LE_ERR_INVALID);
  /* One image at the device's rate and one at its own: a session saved after a
   * pass over an opened loop. */
  for (int32_t l = 0; l < 2; ++l) {
    CHECK(SLO_BEGIN(l, 0, 0, 100, 44100, 109) == LE_OK);
    CHECK(le_engine_import_write(e, 0, l, 0, 0, pcm, 100) == LE_OK);
    CHECK(le_engine_import_layer(e, 0, l, 1, pcm, 109) == LE_OK);
  }
  CHECK(finalize_layer_history(e, 0, 1, 0, 109) == LE_OK);
  CHECK(le_engine_commit_session(e, 109, 0) == LE_OK);
  drain(e);
  CHECK(SLO_BEGIN(0, 0, 0, 100, 44100, 109) == LE_ERR_INVALID);
#undef SLO_BEGIN
  le_engine_destroy(e);
}

/* What a session may take is the same before the loops it replaces are cleared,
 * once they are, and when they are given back; and an image takes what it was
 * said to. */
static void test_session_room(void) {
  printf("test_session_room\n");
  enum { LEN = 48000, LONG = 60000, MB64 = 64 << 20 };
  static float pcm[2 * LONG];
  for (int32_t i = 0; i < 2 * LONG; ++i) pcm[i] = 0.5f;
  le_engine* e = heard_engine(48000 * 4);
  le_engine_drain_events(e);
  drain(e);
  CHECK(le_engine_session_room(NULL, 0) == 0);
  CHECK(le_engine_session_room(e, 0) == INT64_MAX); /* not known: no limit */
  CHECK(le_engine_session_room(e, 1) == INT64_MAX);
  CHECK(le_engine_import_bytes(NULL, LEN, 48000, LEN, 0) == 0);
  CHECK(le_engine_import_bytes(e, 0, 48000, LEN, 0) == 0);
  CHECK(le_engine_import_bytes(e, LEN, -1, LEN, 0) == 0);
  CHECK(le_engine_import_bytes(e, LEN, 48000, 48000 * 4 + 1, 0) == 0);

  g_mem_rig = e;
  g_mem_budget = MB64;
  le_test_mem_available_hook = mem_avail_rig;
  mem_fill(e);
  CHECK(le_engine_session_room(e, 0) == MB64);
  CHECK(le_engine_session_room(e, 1) == MB64 + LE_MEM_RESERVE_BYTES / 2);
  /* A track's first buffer is as long as the longest take, and only filled as
   * far as its image goes; the others are as long as they are said to be. */
  const int32_t lens[] = {LEN, LONG, 48000 * 4, 1};
  CHECK(le_engine_import_layer(e, 1, 0, 0, pcm, 1) == LE_OK);
  for (int i = 0; i < 4; ++i) {
    CHECK(le_engine_import_begin(e, 1, 0, i + 1, 0, lens[i]) == LE_OK);
    const int64_t bytes = le_engine_import_bytes(e, lens[i], 0, 0, 0);
    CHECK(bytes == e->tracks[1].lanes[0].pool_cap[i + 1] *
                       (int64_t)sizeof(float));
    CHECK(le_engine_import_bytes(e, lens[i], 48000, lens[i], 1) == 2 * bytes);
    for (int32_t at = 0; at < lens[i]; at += LEN) {
      const int32_t n = lens[i] - at < LEN ? lens[i] - at : LEN;
      CHECK(le_engine_import_write(e, 1, 0, i + 1, 0, pcm, n) == LE_OK);
    }
  }
  CHECK(le_engine_clear(e, 1) == LE_OK);
  int32_t rc = LE_ERR_NOT_READY;
  for (int i = 0; i < 8 && rc != LE_OK; ++i) {
    drain(e);
    rc = le_engine_release_loops(e);
  }
  CHECK(rc == LE_OK);

  for (int32_t o = 0; o < 4; ++o) {
    sl_image(e, 0, o, 0, pcm, LEN, 1000);
    sl_image(e, 0, o, 1, pcm, LEN, 1000);
  }
  CHECK(finalize_layer_history(e, 0, 2, 1, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  mem_fill(e);
  const int64_t held = (int64_t)4 * 3 * LEN * (int64_t)sizeof(float);
  const int64_t pages = 4 * 3 * 4096; /* the last one of each is part filled */
  CHECK(llabs(MB64 - held - le_mem_free(e)) <= pages);
  CHECK(llabs(MB64 - le_engine_session_room(e, 0)) <= pages);
  CHECK(e->tracks[0].undo_count == 2 && e->tracks[0].redo_count == 1);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  rc = LE_ERR_NOT_READY;
  for (int i = 0; i < 8 && rc != LE_OK; ++i) {
    drain(e);
    rc = le_engine_release_loops(e);
  }
  CHECK(rc == LE_OK);
  mem_fill(e);
  CHECK(le_engine_session_room(e, 0) == MB64);

  /* A loop at a rate of its own counts with its steps, and the empty buffer that
   * the loop before left does not. */
  const le_own_source src = {
      .lanes = 1, .frames = LEN, .rate = 44100, .len = LEN, .pcm = {pcm}};
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
  CHECK(le_engine_import_own(e, 0, 1, &src) == LE_OK);
  CHECK(finalize_layer_history(e, 0, 1, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  drain(e);
  mem_fill(e);
  CHECK(mem_own_held(e) > LEN * (int64_t)sizeof(float));
  CHECK(llabs(MB64 - le_engine_session_room(e, 0)) <= pages);
  le_test_mem_available_hook = test_mem_unknown;
  le_engine_destroy(e);
}
