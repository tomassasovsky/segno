/* Band's rhythm tracks (SEG-203): the tracks marked before recording play
 * under every section, a section can set the loop, and the rest of the rig
 * works as with one rhythm track. */

/* A Band rig with the tracks in [mask] marked rhythm. */
static le_engine* br_engine(uint32_t mask) {
  le_engine* e = make_configured_engine();
  CHECK(le_engine_set_rhythm_tracks(e, mask) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
  drain(e);
  return e;
}

static int32_t br_state(le_engine* e, int32_t ch) {
  return load_i32(&e->tracks[ch].a_state);
}

/* Records the first take of the rig on [ch], one loop of SB_BASE. */
static void br_first_take(le_engine* e, int32_t ch, float value) {
  float out[64];
  CHECK(le_engine_record(e, ch) == LE_OK);
  process_const(e, value, SB_BASE, out);
  CHECK(le_engine_record(e, ch) == LE_OK);
  drain(e);
  CHECK(br_state(e, ch) == LE_TRACK_PLAYING);
  CHECK(e->clock.length == SB_BASE);
}

/* Records [frames] on [ch] from the loop top. */
static void br_take(le_engine* e, int32_t ch, int32_t frames, float value) {
  float out[128];
  sb_arm_and_start(e, ch);
  process_const(e, value, frames, out);
  CHECK(le_engine_record(e, ch) == LE_OK);
  drain(e);
  CHECK(br_state(e, ch) == LE_TRACK_PLAYING);
}

/* Runs until [ch] reaches [state]. */
static void br_until(le_engine* e, int32_t ch, int32_t state) {
  for (int i = 0; i < 8 * SB_BASE && br_state(e, ch) != state; ++i) {
    tg_advance(e, 1);
  }
  CHECK(br_state(e, ch) == state);
}

static void test_band_rhythm_setting(void) {
  printf("test_band_rhythm_setting\n");
  le_engine* e = make_configured_engine();
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  CHECK(s.rhythm_mask == 1u);
  CHECK(le_engine_set_rhythm_tracks(NULL, 1u) == LE_ERR_INVALID);
  CHECK(le_engine_set_rhythm_tracks(e, 0x5u) == LE_OK);
  le_engine_get_snapshot(e, &s);
  CHECK(s.rhythm_mask == 0x5u);
  CHECK(le_engine_configure(e, 48000, 1, 1, 100000) == LE_OK);
  le_engine_get_snapshot(e, &s);
  CHECK(s.rhythm_mask == 0x5u);
  /* Song's sections and the other modes do not read it. */
  const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC,
                           LE_LOOPER_MODE_SONG, LE_LOOPER_MODE_BAND,
                           LE_LOOPER_MODE_FREE};
  for (int m = 0; m < 5; ++m) {
    CHECK(le_engine_set_looper_mode(e, modes[m]) == LE_OK);
    drain(e);
    for (int32_t c = 0; c < 4; ++c) {
      const int want = modes[m] == LE_LOOPER_MODE_SONG ||
                       (modes[m] == LE_LOOPER_MODE_BAND && c != 0 && c != 2);
      CHECK(le_section(e, c) == want);
    }
  }
  le_engine_destroy(e);
}

/* Tracks 1 and 2 are the rhythm, 3 and 4 the sections. */
static void test_band_two_rhythm_tracks(void) {
  printf("test_band_two_rhythm_tracks\n");
  le_engine* e = br_engine(0x3u);
  float out[64];
  br_first_take(e, 0, 1.0f);
  br_take(e, 1, 2 * SB_BASE, 2.0f);
  br_take(e, 2, SB_BASE, 3.0f); /* a section: nothing to wait for */
  CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);

  /* The second section waits for the first, and only that one stops. */
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  CHECK(e->song_target == 3 && e->song_source == 2);
  br_until(e, 3, LE_TRACK_RECORDING);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  process_const(e, 4.0f, SB_BASE, out);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);

  /* A rhythm track is overdubbed, stopped and started beside a section. */
  CHECK(timing_gate(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  br_until(e, 1, LE_TRACK_OVERDUBBING);
  process_const(e, 0.5f, 2 * SB_BASE, out);
  CHECK(br_state(e, 3) == LE_TRACK_PLAYING);
  CHECK(le_engine_record(e, 1) == LE_OK);
  br_until(e, 1, LE_TRACK_PLAYING);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 1) == LE_OK);
  drain(e);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(e->song_target == -1);

  /* From a stopped rig a section wakes both rhythm tracks and no other
   * section. */
  for (int32_t c = 0; c < 4; ++c) CHECK(le_engine_stop_track(e, c) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 3) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* Undo, Redo and Clear: a rhythm track comes back playing beside a section,
 * and a section comes back stopped while another one plays. */
static void test_band_rhythm_undo_redo_clear(void) {
  printf("test_band_rhythm_undo_redo_clear\n");
  le_engine* e = br_engine(0x3u);
  br_first_take(e, 0, 1.0f);
  br_take(e, 1, SB_BASE, 2.0f);
  br_take(e, 2, SB_BASE, 3.0f);
  for (int32_t c = 0; c < 3; ++c) {
    CHECK(le_engine_undo(e, c) == LE_OK);
    tg_advance(e, 1);
    CHECK(br_state(e, c) == LE_TRACK_EMPTY);
    CHECK(le_engine_redo(e, c) == LE_OK);
    tg_advance(e, 1);
    CHECK(br_state(e, c) == LE_TRACK_PLAYING);
  }
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  br_until(e, 3, LE_TRACK_RECORDING);
  tg_advance(e, SB_BASE);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  tg_advance(e, 1);
  CHECK(le_engine_redo(e, 2) == LE_OK);
  tg_advance(e, 1);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);

  /* The track that set the loop is cleared, and the rest goes on: the
   * sections still take turns, and its next take is one loop again. */
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  tg_advance(e, 1);
  CHECK(br_state(e, 0) == LE_TRACK_EMPTY);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 3) == LE_TRACK_PLAYING);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  CHECK(e->song_target == 2);
  br_until(e, 2, LE_TRACK_PLAYING);
  CHECK(br_state(e, 3) == LE_TRACK_STOPPED);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  tg_advance(e, 1);
  CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(e->clock.length == SB_BASE);
  le_engine_destroy(e);
}

/* The song opens with a section: it sets the loop, the rhythm is fitted to
 * it, and the next section takes its place while the rhythm goes on. */
static void test_band_section_sets_the_loop(void) {
  printf("test_band_section_sets_the_loop\n");
  static const struct {
    int32_t frames, multiple, divisor;
  } cases[] = {{SB_BASE / 2, 1, 2},
               {SB_BASE, 1, 0},
               {2 * SB_BASE - 1, 2, 0},
               {4 * SB_BASE - 2, 4, 0}};
  for (int i = 0; i < 4; ++i) {
    le_engine* e = br_engine(0x1u);
    float before[SB_BASE], after[SB_BASE];
    br_first_take(e, 2, 3.0f);
    CHECK(load_i32(&e->a_primary_track) == 2);
    CHECK(le_engine_read_lane_live_for_test(e, 2, 0, before, SB_BASE) ==
          SB_BASE);
    br_take(e, 0, cases[i].frames, 1.0f);
    CHECK(br_state(e, 2) == LE_TRACK_PLAYING);
    CHECK(load_i32(&e->tracks[0].a_multiple) == cases[i].multiple);
    CHECK(load_i32(&e->tracks[0].a_sync_divisor) == cases[i].divisor);
    CHECK(e->clock.length == SB_BASE);

    CHECK(le_engine_record(e, 3) == LE_OK);
    drain(e);
    CHECK(e->song_target == 3 && e->song_source == 2);
    br_until(e, 3, LE_TRACK_RECORDING);
    CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
    CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
    tg_advance(e, SB_BASE);
    CHECK(le_engine_record(e, 3) == LE_OK);
    drain(e);
    CHECK(load_i32(&e->tracks[3].a_multiple) == 1);

    /* The section that set the loop is cleared; the loop stays. */
    CHECK(le_engine_read_lane_live_for_test(e, 2, 0, after, SB_BASE) ==
          SB_BASE);
    CHECK(memcmp(before, after, sizeof(before)) == 0);
    CHECK(le_engine_clear_undoable(e, 2) == LE_OK);
    tg_advance(e, 2 * SB_BASE);
    CHECK(e->clock.length == SB_BASE);
    CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(br_state(e, 3) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
}

/* A second section asked for during the first one's opening take waits for
 * that take and its first lap, as in Song. A rhythm track does not wait. */
static void test_band_section_waits_for_the_opening_take(void) {
  printf("test_band_section_waits_for_the_opening_take\n");
  le_engine* e = br_engine(0x1u);
  float out[64];
  CHECK(le_engine_record(e, 2) == LE_OK);
  process_const(e, 1.0f, SB_BASE / 2, out);
  CHECK(le_engine_record(e, 3) == LE_OK);
  process_const(e, 1.0f, SB_BASE / 2, out);
  CHECK(br_state(e, 2) == LE_TRACK_RECORDING);
  CHECK(br_state(e, 3) == LE_TRACK_EMPTY);
  CHECK(le_engine_record(e, 2) == LE_OK);
  drain(e);
  CHECK(br_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(e->clock.length == SB_BASE);
  br_until(e, 3, LE_TRACK_RECORDING);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* A section's Record that waits never cuts a rhythm track's take short: the
 * take pressed last wins, and the waiting Record is dropped. */
static void test_band_rhythm_take_beside_a_waiting_record(void) {
  printf("test_band_rhythm_take_beside_a_waiting_record\n");
  le_engine* e = br_engine(0x3u);
  float out[64];
  br_first_take(e, 0, 1.0f);
  br_take(e, 2, 2 * SB_BASE, 3.0f);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  CHECK(e->song_target == 3);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  br_until(e, 1, LE_TRACK_RECORDING);
  CHECK(e->song_target == -1);
  CHECK(load_i32(&e->tracks[3].a_pending) == 0);
  process_const(e, 2.0f, 2 * SB_BASE, out);
  CHECK(br_state(e, 1) == LE_TRACK_RECORDING);

  /* Closing the take and asking for the section in one go waits as usual. */
  CHECK(le_engine_record(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 2 * SB_BASE);
  CHECK(e->song_target == 3);
  br_until(e, 3, LE_TRACK_RECORDING);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* A section's Record pressed during a rhythm track's take is refused at the
 * press, so the take undone on that section can still be redone. */
static void test_band_section_record_refused_during_a_rhythm_take(void) {
  printf("test_band_section_record_refused_during_a_rhythm_take\n");
  le_engine* e = br_engine(0x3u);
  br_first_take(e, 0, 1.0f);
  br_take(e, 3, SB_BASE, 4.0f);
  CHECK(le_engine_undo(e, 3) == LE_OK);
  drain(e);
  CHECK(br_state(e, 3) == LE_TRACK_EMPTY);
  br_take(e, 2, SB_BASE, 3.0f);
  sb_arm_and_start(e, 1);
  drain(e);
  CHECK(br_state(e, 1) == LE_TRACK_RECORDING);
  CHECK(le_engine_record(e, 3) == LE_ERR_INVALID);
  drain(e);
  CHECK(br_state(e, 1) == LE_TRACK_RECORDING);
  CHECK(le_engine_redo(e, 3) == LE_OK);
  drain(e);
  CHECK(load_i32(&e->tracks[3].lanes[0].a_len) == SB_BASE);
  le_engine_destroy(e);
}

/* With Record timing on the loop, a rhythm take whose finish is armed ends
 * at the top, and the section asked for in the same gesture still records. */
static void test_band_section_record_after_an_armed_rhythm_finish(void) {
  printf("test_band_section_record_after_an_armed_rhythm_finish\n");
  for (int same_block = 0; same_block < 2; ++same_block) {
    le_engine* e = br_engine(0x3u);
    float out[64];
    br_first_take(e, 0, 1.0f);
    br_take(e, 2, SB_BASE, 3.0f);
    le_record_timing_settings timing = timing_vector(e);
    timing.default_timing = 1; /* loop start */
    CHECK(le_engine_set_record_timing_settings(e, &timing) == LE_OK);
    drain(e);
    sb_arm_and_start(e, 1);
    process_const(e, 2.0f, SB_BASE / 2, out);
    CHECK(br_state(e, 1) == LE_TRACK_RECORDING);
    CHECK(le_engine_record(e, 1) == LE_OK);
    if (!same_block) drain(e);
    CHECK(le_engine_record(e, 3) == LE_OK);
    drain(e);
    CHECK(br_state(e, 1) == LE_TRACK_RECORDING);
    CHECK(e->song_target == 3);
    br_until(e, 3, LE_TRACK_RECORDING);
    CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == SB_BASE);
    CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
    le_engine_destroy(e);
  }
}

/* With the section that set the loop cleared, the next section's first take
 * still starts on the loop's top. */
static void test_band_section_starts_at_the_top_without_its_timing_take(void) {
  printf("test_band_section_starts_at_the_top_without_its_timing_take\n");
  for (int32_t ch = 2; ch < 4; ++ch) { /* the cleared one, and another */
    le_engine* e = br_engine(0x1u);
    br_first_take(e, 2, 3.0f);
    br_take(e, 0, SB_BASE, 1.0f);
    CHECK(le_engine_clear_undoable(e, 2) == LE_OK);
    drain(e);
    while (e->clock.position != 5) tg_advance(e, 1);
    CHECK(le_engine_record(e, ch) == LE_OK);
    drain(e);
    CHECK(br_state(e, ch) == LE_TRACK_EMPTY);
    br_until(e, ch, LE_TRACK_RECORDING);
    CHECK(e->clock.position == 0);
    tg_advance(e, SB_BASE);
    CHECK(le_engine_record(e, ch) == LE_OK);
    drain(e);
    CHECK(load_i32(&e->tracks[ch].lanes[0].a_len) == SB_BASE);
    le_engine_destroy(e);
  }
}

/* Changing the marks touches no take. A playing track that becomes a section
 * beside another one stops at the next section change, and a request whose
 * ends stop being sections is dropped. */
static void test_band_rhythm_marks_change_live(void) {
  printf("test_band_rhythm_marks_change_live\n");
  le_engine* e = br_engine(0x3u);
  br_first_take(e, 0, 1.0f);
  br_take(e, 1, 2 * SB_BASE, 2.0f);
  br_take(e, 2, SB_BASE, 3.0f);
  CHECK(le_engine_set_rhythm_tracks(e, 0x1u) == LE_OK);
  tg_advance(e, 2 * SB_BASE);
  for (int32_t c = 0; c < 3; ++c) CHECK(br_state(e, c) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 2 * SB_BASE);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  CHECK(e->song_target == 3);
  CHECK(le_engine_set_rhythm_tracks(e, 0x9u) == LE_OK);
  tg_advance(e, 1);
  CHECK(e->song_target == -1);
  CHECK(load_i32(&e->tracks[3].a_pending) == 0);
  CHECK(le_engine_set_rhythm_tracks(e, 0x1u) == LE_OK);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  br_until(e, 3, LE_TRACK_RECORDING);
  CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* A count-in that starts a rhythm track and a section keeps both, and stops
 * nothing else that is rhythm. */
static void test_band_rhythm_count_in(void) {
  printf("test_band_rhythm_count_in\n");
  le_engine* e = br_engine(0x3u);
  for (int32_t c = 0; c < 4; ++c) {
    CHECK(le_engine_import_track(e, c, (float[SB_BASE]){0.5f}, SB_BASE) ==
          LE_OK);
  }
  CHECK(le_engine_commit_session(e, SB_BASE, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_set_tempo(e, 300.0f) == LE_OK);
  CHECK(record_start_count(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 1) == LE_OK);
  CHECK(le_engine_play(e, 3) == LE_OK);
  drain(e);
  for (int i = 0; i < 4000 && br_state(e, 3) != LE_TRACK_PLAYING; ++i) {
    tg_advance(e, 16);
  }
  CHECK(br_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  CHECK(br_state(e, 3) == LE_TRACK_PLAYING);
  le_engine_destroy(e);
}

/* The loops follow a tempo change with a section as the timing track and two
 * rhythm tracks fitted to it. */
static void test_band_rhythm_follows_the_tempo(void) {
  printf("test_band_rhythm_follows_the_tempo\n");
  le_engine* e = tf_fixture(0, 0, 4 * TF_LEN);
  CHECK(le_engine_set_rhythm_tracks(e, 0x3u) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
  drain(e);
  tf_record_pulse(e, 2, TF_LEN);
  for (int32_t c = 0; c < 2; ++c) {
    sync_record_at_loop_top(e, c);
    tf_process(e, NULL, (c + 1) * TF_LEN - 64, 0.25f);
    CHECK(le_engine_record(e, c) == LE_OK);
    tf_process(e, NULL, 128, 0.0f);
  }
  const uint64_t id = tf_follow(e, -1, 1);
  drain(e);
  fade_result(e, id, LE_OK);
  CHECK(load_i32(&e->a_primary_track) == 2);
  tf_tempo(e, 60.0f, 2 * TF_LEN);
  tf_check_take(e, 0, 1, 0, 500);
  tf_check_take(e, 1, 2, 0, 500);
  tf_check_take(e, 2, 1, 0, 500);
  for (int32_t c = 0; c < 3; ++c) CHECK(br_state(e, c) == LE_TRACK_PLAYING);
  tf_tempo(e, 120.0f, TF_LEN);
  tf_check_take(e, 1, 2, 0, 1000);
  le_engine_destroy(e);
}

/* A performance that opens with a section, lays two rhythm tracks under it
 * and changes section exports what was heard. */
static void test_band_rhythm_performance_export(void) {
  printf("test_band_rhythm_performance_export\n");
  const char* dir = render_test_dir("bandrhythm");
  const int32_t sr = 4800;
  float out[64];
  le_engine* e = le_engine_create();
  le_engine_configure(e, sr, 1, 1, 1000);
  CHECK(le_engine_set_rhythm_tracks(e, 0x3u) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 2) == LE_OK);
  for (int32_t i = 0; i < 8; ++i) {
    const float in = 0.03f * (float)(i + 1);
    le_engine_process(e, out, &in, 1);
  }
  CHECK(le_engine_record(e, 2) == LE_OK);
  drain(e);
  record_ramp_at_loop_top(e, 0, 4, 0.02f);
  record_ramp_at_loop_top(e, 1, 16, 0.005f);
  record_ramp_at_loop_top(e, 3, 8, 0.01f);
  CHECK(br_state(e, 2) == LE_TRACK_STOPPED);
  process_const(e, 0.0f, 13, out);
  CHECK(le_engine_play(e, 2) == LE_OK);
  process_const(e, 0.0f, 27, out);
  CHECK(br_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(br_state(e, 3) == LE_TRACK_STOPPED);
  check_offline_master_is_live(e, dir, sr, 4);
  le_engine_destroy(e);
}

static void run_band_rhythm_tests(void) {
  test_band_rhythm_setting();
  test_band_two_rhythm_tracks();
  test_band_rhythm_undo_redo_clear();
  test_band_section_sets_the_loop();
  test_band_section_waits_for_the_opening_take();
  test_band_rhythm_take_beside_a_waiting_record();
  test_band_section_record_refused_during_a_rhythm_take();
  test_band_section_record_after_an_armed_rhythm_finish();
  test_band_section_starts_at_the_top_without_its_timing_take();
  test_band_rhythm_marks_change_live();
  test_band_rhythm_count_in();
  test_band_rhythm_follows_the_tempo();
  test_band_rhythm_performance_export();
}
