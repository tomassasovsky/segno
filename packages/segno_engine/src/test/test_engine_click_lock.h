/* The click locks to the loop (SEG-318): in every looper mode, wherever a
 * later Record press falls and however roughly the first take was closed.
 *
 * Every case runs one frame at a time and works out for itself, from the loop
 * that plays and the tempo the take was played to, whether a click must begin
 * on that frame. A click anywhere else fails, and so does a missing one. A
 * change to the click's schedule belongs in this oracle first.
 *
 * Included by test_engine_core.c. */

#define CKL_SR 1000 /* the schedule is read, not heard: a low rate is enough */
#define CKL_FPB 500 /* 120 BPM */

typedef struct {
  int clicks;  /* begun where a beat is */
  int stray;   /* begun anywhere else */
  int missing; /* beats with no click */
  int pitch;   /* a downbeat at a beat's pitch, or the reverse */
} ckl_score;

static le_engine* ckl_rig(int32_t mode, int32_t click, float bpm) {
  le_engine* e = le_engine_create();
  le_engine_configure(e, CKL_SR, 1, 1, CKL_SR * 30);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  if (bpm > 0.0f) CHECK(le_engine_set_tempo(e, bpm) == LE_OK);
  CHECK(le_engine_set_click_mode(e, click) == LE_OK);
  CHECK(le_engine_set_click_output(e, 1) == LE_OK);
  le_engine_process(e, NULL, NULL, 0);
  return e;
}

static int32_t ckl_state(le_engine* e, int32_t ch) {
  return load_i32(&e->tracks[ch].a_state);
}

/* One frame. Returns 0, or 1 for a beat's click and 2 for a downbeat's. */
static int ckl_frame(le_engine* e) {
  const float in = 0.0f;
  float out = 0.0f;
  e->click_len = 0; /* a click that begins sets it */
  le_engine_process(e, &out, &in, 1);
  if (e->click_len == 0) return 0;
  return e->click_freq > 1200.0f ? 2 : 1;
}

/* The control thread's poll, which hands over the overdub's layers. */
static void ckl_poll(le_engine* e) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
}

static void ckl_run(le_engine* e, int32_t frames) {
  for (int32_t i = 0; i < frames; ++i) {
    ckl_frame(e);
    if (i % 64 == 0) ckl_poll(e);
  }
}

static int ckl_own_clocks(le_engine* e) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  return mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
}

/* What the next frame must sound over the loop on track [ch] (the shared loop
 * outside Free and Song), [fpb] frames a beat when it was played. */
static int ckl_expected(le_engine* e, int32_t ch, double fpb) {
  const le_loop_clock* c =
      ckl_own_clocks(e) ? &e->tracks[ch].free_clock : &e->clock;
  int64_t beats = llround((double)c->length / fpb);
  if (beats < 1) beats = 1;
  const int64_t at = (int64_t)c->position * beats;
  /* Beat k begins at the first frame at or after k / beats of the loop. */
  const int64_t beat = at / c->length;
  if (c->position > 0 && (at - beats) / c->length == beat) return 0;
  return beat % 4 == 0 ? 2 : 1;
}

/* [frames] frames that must click on the beats of [ch]'s loop. */
static ckl_score ckl_follow_loop(le_engine* e, int32_t ch, double fpb,
                               int32_t frames) {
  ckl_score s = {0};
  for (int32_t i = 0; i < frames; ++i) {
    const int want = ckl_expected(e, ch, fpb);
    const int got = ckl_frame(e);
    if (i % 64 == 0) ckl_poll(e);
    s.stray += got && !want;
    s.missing += want && !got;
    s.pitch += got && want && got != want;
    s.clicks += got && want;
  }
  return s;
}

/* Records track 0 for [take] frames and closes it, on the nearest beat with a
 * tempo set (SEG-321). */
static void ckl_first_take(le_engine* e, int32_t take) {
  CHECK(le_engine_record(e, 0) == LE_OK);
  ckl_run(e, take);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ckl_run(e, CKL_SR / 100 + 2); /* the seam */
  for (int i = 0; i < CKL_FPB && ckl_state(e, 0) == LE_TRACK_RECORDING; ++i) {
    ckl_run(e, 1);
  }
  CHECK(ckl_state(e, 0) == LE_TRACK_PLAYING);
}

/* Closed on the beat, a little late, a little early, off by a beat (no whole
 * bars), half a beat out, and shorter than a bar. */
static const int32_t ckl_takes[] = {8 * CKL_FPB,      8 * CKL_FPB + 39,
                                   8 * CKL_FPB - 36, 7 * CKL_FPB,
                                   6 * CKL_FPB + 13, 5 * CKL_FPB + 237,
                                   3 * CKL_FPB + 7,  CKL_FPB + 75};
/* Where the second press falls, in thousandths of the loop. */
static const int32_t ckl_presses[] = {13, 290, 555, 871};

#define CKL_COUNT(a) ((int)(sizeof(a) / sizeof((a)[0])))

/* [pressed]: the loop keeps the length the take was closed at, as an Undo of
 * its close gives it. */
static void ckl_locks_in_mode(int32_t mode, int pressed) {
  static const int32_t clicks[] = {LE_CLICK_REC, LE_CLICK_PLAY_REC};
  for (int c = 0; c < CKL_COUNT(clicks); ++c) {
    for (int t = 0; t < CKL_COUNT(ckl_takes); ++t) {
      for (int p = 0; p < CKL_COUNT(ckl_presses); ++p) {
        const int32_t closed = ckl_takes[t];
        const int32_t beat = (closed + CKL_FPB / 2) / CKL_FPB * CKL_FPB;
        const int32_t take = pressed ? closed : beat;
        if (pressed && closed == beat) continue;
        le_engine* e = ckl_rig(mode, clicks[c], 120.0f);
        tg_keep_pressed_length(e, pressed);
        ckl_first_take(e, closed);
        tg_keep_pressed_length(e, 0);
        const le_loop_clock* loop =
            ckl_own_clocks(e) ? &e->tracks[0].free_clock : &e->clock;
        CHECK(loop->length == take);
        const int32_t at = (int32_t)((int64_t)take * ckl_presses[p] / 1000);
        ckl_run(e, (at - loop->position + take) % take);
        CHECK(loop->position == at);

        CHECK(le_engine_record(e, 1) == LE_OK);
        int bad = 0;
        int heard = 0;
        /* In Sync, Band and Song the take waits for a loop top. Until then
         * only Always clicks. */
        if (mode != LE_LOOPER_MODE_MULTI && mode != LE_LOOPER_MODE_FREE) {
          int32_t waited = 0;
          while (ckl_state(e, 1) != LE_TRACK_RECORDING && waited++ <= take) {
            const int want =
                clicks[c] == LE_CLICK_REC ? 0 : ckl_expected(e, 0, CKL_FPB);
            bad += ckl_frame(e) != want;
          }
          CHECK(ckl_state(e, 1) == LE_TRACK_RECORDING);
        }
        if (mode == LE_LOOPER_MODE_SONG) {
          /* The section starts its own count, on a downbeat. */
          CHECK(ckl_state(e, 0) != LE_TRACK_PLAYING);
          for (int32_t f = 0; f < 6 * CKL_FPB; ++f) {
            const int want =
                f % CKL_FPB ? 0 : (f / CKL_FPB) % 4 == 0 ? 2 : 1;
            const int got = ckl_frame(e);
            bad += got != want;
            heard += got != 0;
          }
        } else {
          const ckl_score s = ckl_follow_loop(e, 0, CKL_FPB, 2 * take);
          bad += s.stray + s.missing + s.pitch;
          heard += s.clicks;
        }
        if (bad != 0 || heard == 0) {
          printf("  mode %d click %d take %d press %d: %d wrong, %d heard\n",
                 mode, clicks[c], take, at, bad, heard);
        }
        CHECK(bad == 0);
        CHECK(heard > 0);
        le_engine_destroy(e);
      }
    }
  }
}

static void test_click_locks_in_multi(void) {
  printf("test_click_locks_in_multi\n");
  ckl_locks_in_mode(LE_LOOPER_MODE_MULTI, 0);
  ckl_locks_in_mode(LE_LOOPER_MODE_MULTI, 1);
}

static void test_click_locks_in_sync(void) {
  printf("test_click_locks_in_sync\n");
  ckl_locks_in_mode(LE_LOOPER_MODE_SYNC, 0);
  ckl_locks_in_mode(LE_LOOPER_MODE_SYNC, 1);
}

static void test_click_locks_in_song(void) {
  printf("test_click_locks_in_song\n");
  ckl_locks_in_mode(LE_LOOPER_MODE_SONG, 0);
  ckl_locks_in_mode(LE_LOOPER_MODE_SONG, 1);
}

static void test_click_locks_in_band(void) {
  printf("test_click_locks_in_band\n");
  ckl_locks_in_mode(LE_LOOPER_MODE_BAND, 0);
  ckl_locks_in_mode(LE_LOOPER_MODE_BAND, 1);
}

static void test_click_locks_in_free(void) {
  printf("test_click_locks_in_free\n");
  ckl_locks_in_mode(LE_LOOPER_MODE_FREE, 0);
  ckl_locks_in_mode(LE_LOOPER_MODE_FREE, 1);
}

/* The reported case: Multi, the click on Recording, 7 beats at 120. They were
 * counted as 2 bars, and the click ran 8 beats over them, at 137 BPM. */
static void test_click_keeps_the_tempo_of_the_take(void) {
  printf("test_click_keeps_the_tempo_of_the_take\n");
  for (int32_t beats = 1; beats <= 9; ++beats) {
    le_engine* e = ckl_rig(LE_LOOPER_MODE_MULTI, LE_CLICK_REC, 120.0f);
    ckl_first_take(e, beats * CKL_FPB);
    le_snapshot s;
    le_engine_get_snapshot(e, &s);
    CHECK(s.loop_beats == beats);
    CHECK(s.loop_bars == (beats % 4 == 0 ? beats / 4 : 0));
    CHECK(s.tempo_bpm == 120.0f);
    ckl_run(e, CKL_FPB / 3);
    CHECK(le_engine_record(e, 1) == LE_OK);
    int32_t last = -1;
    int intervals = 0;
    for (int32_t f = 0; f < 4 * CKL_FPB; ++f) {
      if (!ckl_frame(e)) continue;
      if (last >= 0) {
        CHECK(f - last == CKL_FPB);
        ++intervals;
      }
      last = f;
    }
    CHECK(intervals == 3);
    le_engine_destroy(e);
  }
}

/* A grid set again while the loop plays shows the beat under way without a
 * click; the next beat clicks on time. */
static void test_click_new_grid_waits_for_its_beat(void) {
  printf("test_click_new_grid_waits_for_its_beat\n");
  /* No tempo set: two bars of 120 BPM derive it. */
  for (int32_t at = 40; at < 8 * CKL_FPB; at += 330) {
    le_engine* e = ckl_rig(LE_LOOPER_MODE_MULTI, LE_CLICK_PLAY_REC, 0.0f);
    ckl_first_take(e, 8 * CKL_FPB);
    e->ana_wait = 0; /* the bar count changes here, not when it answers */
    store_i32(&e->a_tempo_settling, 0);
    CHECK(load_i32(&e->a_loop_beats) == 8);
    ckl_run(e, at - e->clock.position);
    CHECK(le_engine_scale_loop_bars(e, 1) == LE_OK);
    const ckl_score s = ckl_follow_loop(e, 0, CKL_FPB / 2.0, 8 * CKL_FPB);
    CHECK(load_i32(&e->a_loop_beats) == 16);
    CHECK(s.stray == 0);
    CHECK(s.missing == 0);
    CHECK(s.pitch == 0);
    CHECK(s.clicks == 16);
    le_engine_destroy(e);
  }
}

/* A first take closed on a beat clicks once there: at its loop's top. */
static void test_click_closing_a_take_sounds_once(void) {
  printf("test_click_closing_a_take_sounds_once\n");
  static const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SONG,
                                  LE_LOOPER_MODE_FREE};
  for (int m = 0; m < CKL_COUNT(modes); ++m) {
    le_engine* e = ckl_rig(modes[m], LE_CLICK_PLAY_REC, 120.0f);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ckl_run(e, 4 * CKL_FPB);
    CHECK(le_engine_record(e, 0) == LE_OK);
    int clicks = 0;
    for (int32_t f = 0; f < CKL_FPB / 2; ++f) clicks += ckl_frame(e) != 0;
    CHECK(ckl_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(clicks == 1);
    le_engine_destroy(e);
  }
}

/* The beat a first take closes on sounds even where no click follows at the
 * loop's top: with the click on Recording, and in Free and Song under an
 * external clock. */
static void test_click_closing_beat_is_not_lost(void) {
  printf("test_click_closing_beat_is_not_lost\n");
  static const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SONG,
                                  LE_LOOPER_MODE_FREE};
  for (int m = 0; m < CKL_COUNT(modes); ++m) {
    for (int external = 0; external < 2; ++external) {
      if (external && modes[m] == LE_LOOPER_MODE_MULTI) continue;
      le_engine* e = ckl_rig(
          modes[m], external ? LE_CLICK_PLAY_REC : LE_CLICK_REC, 120.0f);
      CHECK(le_engine_record(e, 0) == LE_OK);
      ckl_run(e, 4 * CKL_FPB);
      if (external) e->clock_source = 0;
      CHECK(le_engine_record(e, 0) == LE_OK);
      int clicks = 0;
      for (int32_t f = 0; f < CKL_FPB / 2; ++f) clicks += ckl_frame(e) != 0;
      CHECK(ckl_state(e, 0) == LE_TRACK_PLAYING);
      CHECK(clicks == 1);
      le_engine_destroy(e);
    }
  }
}

/* A loop recorded before a tempo was set has no say in the click: the next
 * take clicks at the tempo that was set, from a downbeat at its start. */
static void test_click_ignores_a_loop_without_tempo(void) {
  printf("test_click_ignores_a_loop_without_tempo\n");
  static const int32_t modes[] = {LE_LOOPER_MODE_SONG, LE_LOOPER_MODE_FREE};
  for (int m = 0; m < CKL_COUNT(modes); ++m) {
    le_engine* e = ckl_rig(modes[m], LE_CLICK_REC, 0.0f);
    CHECK(le_engine_set_sync_tempo(e, 0) == LE_OK);
    ckl_first_take(e, 2 * CKL_FPB + 300);
    CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
    ckl_run(e, 777);
    CHECK(load_f32(&e->a_tempo_bpm_bits) == 120.0f);
    CHECK(le_engine_record(e, 1) == LE_OK);
    int wrong = 0, at = 0; /* frames since the take began */
    for (int32_t f = 0; f < 10 * CKL_FPB; ++f) {
      /* A Song section waits for the one that plays to end. */
      const int records = ckl_state(e, 1) == LE_TRACK_RECORDING || at > 0 ||
                          load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_FREE;
      const int got = ckl_frame(e);
      if (!records) {
        wrong += got != 0;
        continue;
      }
      wrong += got != (at % CKL_FPB ? 0 : at / CKL_FPB % 4 ? 1 : 2);
      ++at;
    }
    CHECK(at > 7 * CKL_FPB);
    CHECK(wrong == 0);
    le_engine_destroy(e);
  }
}

/* A sole loop of 7 beats does not halve at a kept tempo, as one beat does
 * not: half a beat would be left. One of 6 does. */
static void test_click_odd_beats_do_not_halve(void) {
  printf("test_click_odd_beats_do_not_halve\n");
  for (int beats = 6; beats <= 7; ++beats) {
    le_engine* e = ckl_rig(LE_LOOPER_MODE_MULTI, LE_CLICK_REC, 120.0f);
    ckl_first_take(e, beats * CKL_FPB);
    uint64_t id = 0;
    CHECK(le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF, &id) ==
          (beats == 6 ? LE_OK : LE_ERR_MODE_MISMATCH));
    le_engine_destroy(e);
  }
}

/* Free: the beat goes on when the loop it counted from stops, and it does not
 * move to another loop while its own plays. */
static void test_click_free_beat_goes_on(void) {
  printf("test_click_free_beat_goes_on\n");
  le_engine* e = ckl_rig(LE_LOOPER_MODE_FREE, LE_CLICK_PLAY_REC, 120.0f);
  ckl_first_take(e, 8 * CKL_FPB);
  ckl_run(e, 190);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ckl_run(e, 5 * CKL_FPB + 90);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ckl_score s = ckl_follow_loop(e, 0, CKL_FPB, 9 * CKL_FPB);
  CHECK(ckl_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(s.stray + s.missing + s.pitch == 0);

  /* Track 0 stops while track 2 records alone: the beats stay in step. */
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  ckl_run(e, 13);
  CHECK(le_engine_record(e, 2) == LE_OK);
  ckl_run(e, 125);
  const int32_t since = e->tracks[0].free_clock.position;
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  int beats = 0;
  for (int32_t f = 0; f < 4 * CKL_FPB; ++f) {
    const int got = ckl_frame(e);
    if (!got) continue;
    CHECK((since + f) % CKL_FPB == 0);
    CHECK(got == ((since + f) / CKL_FPB % 4 == 0 ? 2 : 1));
    ++beats;
  }
  CHECK(ckl_state(e, 0) != LE_TRACK_PLAYING);
  CHECK(beats == 4);
  le_engine_destroy(e);
}

/* First loop is the first one in every mode, Free and Song too. */
static void test_click_first_loop_in_every_mode(void) {
  printf("test_click_first_loop_in_every_mode\n");
  for (int32_t mode = LE_LOOPER_MODE_MULTI; mode <= LE_LOOPER_MODE_FREE;
       ++mode) {
    le_engine* e = ckl_rig(mode, LE_CLICK_REC_FIRST, 120.0f);
    CHECK(le_engine_record(e, 0) == LE_OK);
    int first = 0;
    for (int32_t f = 0; f < 3 * CKL_FPB + 110; ++f) first += ckl_frame(e) != 0;
    CHECK(first == 4);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ckl_run(e, CKL_FPB / 2);
    CHECK(le_engine_record(e, 1) == LE_OK);
    int later = 0;
    for (int32_t f = 0; f < 8 * CKL_FPB; ++f) later += ckl_frame(e) != 0;
    CHECK(ckl_state(e, 1) != LE_TRACK_EMPTY);
    CHECK(later == 0);
    le_engine_destroy(e);
  }
}

/* A loop that is not whole bars still follows a new tempo, beat for beat. */
static void test_click_after_a_retime_of_a_beat_grid(void) {
  printf("test_click_after_a_retime_of_a_beat_grid\n");
  le_engine* e = ckl_rig(LE_LOOPER_MODE_MULTI, LE_CLICK_PLAY_REC, 120.0f);
  ckl_first_take(e, 7 * CKL_FPB);
  uint64_t request = 0;
  CHECK(le_engine_set_follow_tempo(e, -1, 1, &request) == LE_OK);
  ckl_run(e, 250);
  CHECK(le_tempo_follow_now(e) == LE_TEMPO_FOLLOW_RETIMES);
  CHECK(le_engine_set_tempo(e, 96.0f) == LE_OK);
  ckl_run(e, 1);
  CHECK(e->clock.length == 7 * 625);
  const ckl_score s = ckl_follow_loop(e, 0, 625.0, 2 * 7 * 625);
  CHECK(s.clicks == 14);
  CHECK(s.stray + s.missing + s.pitch == 0);
  le_engine_destroy(e);
}
