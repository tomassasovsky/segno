/* One take waits for sound at a time (SEG-258). Included by
 * test_engine_core.c.
 *
 * Record on a second empty track moves the wait to it. Two tracks that waited
 * together both started on the first sound, and starting the second ended the
 * first: a loop one frame long, which on an empty session set the loop length. */

/* One block of `value` on input `ch` of `channels`, silence on the others. */
static void sound_wait_play(le_engine* e, int channels, int ch, float value,
                            int frames) {
  float in[64 * 2] = {0}, out[64 * 2];
  CHECK(frames <= 64 && channels <= 2);
  for (int i = 0; i < frames; ++i) in[i * channels + ch] = value;
  le_engine_process(e, out, in, (uint32_t)frames);
}

/* Which tracks the snapshot shows waiting, one bit each. */
static uint32_t sound_wait_pending(le_engine* e) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  uint32_t waiting = 0;
  for (int c = 0; c < e->track_count; ++c) {
    if (s.tracks[c].pending) waiting |= 1u << c;
  }
  return waiting;
}

/* Which tracks control holds an arm for: with none pending either, nothing
 * makes Speed, Reverse or the clock's source wait. */
static uint32_t sound_wait_armed(le_engine* e) {
  uint32_t armed = 0;
  for (int c = 0; c < e->track_count; ++c) {
    if (e->armed[c]) armed |= 1u << c;
  }
  return armed;
}

static int sound_wait_state(le_engine* e, int ch) {
  return load_i32(&e->tracks[ch].a_state);
}

/* The ticket's steps: Record on track 1, then on track 2, then play. */
static void test_sound_wait_moves_on_an_empty_session(void) {
  printf("test_sound_wait_moves_on_an_empty_session\n");
  for (int image = 0; image < 2; ++image) {
    le_engine* e = tg_make_engine(1000);
    CHECK(record_start_sound(e, 1) == LE_OK);
    const le_record_image take = {.revision = 7, .lane_mask = 1, .gain = {1}};
    for (int c = 0; c < 2; ++c) {
      CHECK((image ? le_engine_record_with_image(e, c, &take)
                   : le_engine_record(e, c)) == LE_OK);
      drain(e);
      CHECK(sound_wait_pending(e) == 1u << c);
      CHECK(sound_wait_armed(e) == 1u << c);
    }
    tg_advance(e, 50);
    sound_wait_play(e, 1, 0, 0.5f, 64);
    CHECK(sound_wait_state(e, 0) == LE_TRACK_EMPTY);
    CHECK(sound_wait_state(e, 1) == LE_TRACK_RECORDING);
    CHECK(e->clock.length == 0);
    sound_wait_play(e, 1, 0, 0.5f, 36);
    CHECK(e->tracks[1].record_pos == 100);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tg_advance(e, 30);
    CHECK(sound_wait_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(e->clock.length == 100);
    CHECK(sound_wait_state(e, 0) == LE_TRACK_EMPTY);
    CHECK(sound_wait_pending(e) == 0 && sound_wait_armed(e) == 0);
    le_engine_destroy(e);
  }
}

/* Over a loop that plays, the same: the track pressed last records, and no
 * other track takes a lap of near silence. */
static void test_sound_wait_moves_over_a_loop(void) {
  printf("test_sound_wait_moves_over_a_loop\n");
  le_engine* e = tg_make_engine(1000);
  tg_record_defining_loop(e, 100);
  CHECK(record_start_sound(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 2) == LE_OK);
  drain(e);
  CHECK(sound_wait_pending(e) == 4u && sound_wait_armed(e) == 4u);
  sound_wait_play(e, 1, 0, 0.5f, 60);
  CHECK(sound_wait_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
  CHECK(sound_wait_state(e, 2) == LE_TRACK_RECORDING);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 0);
  CHECK(le_engine_record(e, 2) == LE_OK);
  tg_advance(e, 150);
  CHECK(sound_wait_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[2].lanes[0].a_len) == 100);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* Tracks on different inputs share the one wait too: sound on the input of
 * the track pressed first starts nothing, neither before the take nor during
 * it, where it would have ended it. */
static void test_sound_wait_moves_between_inputs(void) {
  printf("test_sound_wait_moves_between_inputs\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 1000, 2, 1, 20000) == LE_OK);
  CHECK(le_engine_set_lane_input(e, 0, 0, 0) == LE_OK);
  CHECK(le_engine_set_lane_input(e, 1, 0, 1) == LE_OK);
  drain(e);
  CHECK(record_start_sound(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  sound_wait_play(e, 2, 0, 0.5f, 40);
  CHECK(sound_wait_state(e, 0) == LE_TRACK_EMPTY);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
  CHECK(sound_wait_pending(e) == 2u);
  for (int i = 0; i < 5; ++i) sound_wait_play(e, 2, 0, 0.0f, 40);
  sound_wait_play(e, 2, 1, 0.5f, 40);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_RECORDING);
  for (int i = 0; i < 5; ++i) sound_wait_play(e, 2, 0, 0.0f, 40);
  sound_wait_play(e, 2, 0, 0.5f, 40);
  CHECK(sound_wait_state(e, 0) == LE_TRACK_EMPTY);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_RECORDING);
  CHECK(e->tracks[1].record_pos >= 240);
  le_engine_destroy(e);
}

/* Whatever ends the wait after it moved, the track it left stays free: no
 * later sound starts a take there, and Speed no longer waits for its arm. */
static void test_sound_wait_leaves_no_stale_arm(void) {
  printf("test_sound_wait_leaves_no_stale_arm\n");
  enum { SECOND_PRESS, CLEAR, CANCEL, SOUND_START_OFF, WAYS };
  for (int way = 0; way < WAYS; ++way) {
    le_engine* e = tg_make_engine(1000);
    tg_record_defining_loop(e, 100);
    CHECK(record_start_sound(e, 1) == LE_OK);
    /* There and back: the last press wins each time. */
    static const int presses[] = {1, 2, 1, 2};
    for (int i = 0; i < 4; ++i) {
      CHECK(le_engine_record(e, presses[i]) == LE_OK);
      drain(e);
      CHECK(sound_wait_pending(e) == 1u << presses[i]);
      CHECK(sound_wait_armed(e) == 1u << presses[i]);
    }
    /* Nothing to undo on either: the wait stands. */
    CHECK(le_engine_undo(e, 1) == LE_ERR_INVALID);
    CHECK(le_engine_undo(e, 2) == LE_ERR_INVALID);
    drain(e);
    CHECK(sound_wait_pending(e) == 4u);
    /* Clear on the track the wait left changes nothing on the other. */
    CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
    drain(e);
    CHECK(sound_wait_pending(e) == 4u);
    switch (way) {
      case SECOND_PRESS: CHECK(le_engine_record(e, 2) == LE_OK); break;
      case CLEAR: CHECK(le_engine_clear_undoable(e, 2) == LE_OK); break;
      case CANCEL: CHECK(le_engine_cancel_arm(e, 2) == LE_OK); break;
      default: CHECK(record_start_sound(e, 0) == LE_OK); break;
    }
    drain(e);
    CHECK(sound_wait_pending(e) == 0 && sound_wait_armed(e) == 0);
    sound_wait_play(e, 1, 0, 0.5f, 60);
    CHECK(sound_wait_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
    CHECK(sound_wait_state(e, 2) == LE_TRACK_EMPTY);
    uint64_t request = 0;
    CHECK(le_engine_set_speed(e, 1, 2, &request) == LE_OK);
    drain(e);
    le_engine_destroy(e);
  }
}

/* A take that waits for the loop top gives way to a later wait for sound: it
 * would start and be ended by the first note. An overdub waiting to end on
 * the top belongs to a take with content, and stays. */
static void test_sound_wait_replaces_a_grid_start(void) {
  printf("test_sound_wait_replaces_a_grid_start\n");
  le_engine* e = tg_make_engine(1000);
  tg_record_defining_loop(e, 100);
  CHECK(timing_gate(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 1) == LE_OK); /* waits for the loop top */
  drain(e);
  CHECK(record_start_sound(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK); /* a punch-in, on the grid too */
  drain(e);
  CHECK(sound_wait_pending(e) == 3u);
  CHECK(le_engine_record(e, 2) == LE_OK);
  drain(e);
  CHECK(sound_wait_pending(e) == 5u);
  CHECK(sound_wait_armed(e) == 5u);
  tg_advance(e, 110);
  CHECK(sound_wait_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
  CHECK(sound_wait_pending(e) == 4u);
  le_engine_destroy(e);
}

/* Song: a Record that waits for the sounding section's end is the one take
 * that waits. A section still waiting for sound would begin once that take
 * ended, with no press. */
static void test_sound_wait_gives_way_to_a_section_wait(void) {
  printf("test_sound_wait_gives_way_to_a_section_wait\n");
  le_engine* e = song_queue_fixture();
  CHECK(record_start_sound(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 3) == LE_OK); /* nothing sounds: for sound */
  drain(e);
  CHECK(sound_wait_pending(e) == 8u);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 4) == LE_OK); /* waits for section 0's end */
  drain(e);
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  CHECK(s.song_queued_track == 4 && s.song_queue_record == 1);
  CHECK(sound_wait_pending(e) == 16u && sound_wait_armed(e) == 16u);
  tg_advance(e, 110);
  CHECK(sound_wait_state(e, 4) == LE_TRACK_RECORDING);
  sound_wait_play(e, 1, 0, 0.5f, 40);
  CHECK(sound_wait_state(e, 4) == LE_TRACK_RECORDING);
  CHECK(sound_wait_pending(e) == 0);
  le_engine_destroy(e);
}

/* An overdub that starts ends the wait too: the first note would end it. */
static void test_sound_wait_gives_way_to_an_overdub(void) {
  printf("test_sound_wait_gives_way_to_an_overdub\n");
  le_engine* e = tg_make_engine(1000);
  tg_record_defining_loop(e, 100);
  CHECK(record_start_sound(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  CHECK(sound_wait_pending(e) == 2u);
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  CHECK(sound_wait_pending(e) == 0 && sound_wait_armed(e) == 0);
  sound_wait_play(e, 1, 0, 0.5f, 40);
  CHECK(sound_wait_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* A wait for the external clock moves as one for sound does (#1228 Part 5):
 * whichever a track waits for, a later press for sound, for the clock or for a
 * section's end ends it. */
static void test_take_wait_moves_from_sound_and_clock(void) {
  printf("test_take_wait_moves_from_sound_and_clock\n");
  for (int v = 0; v < 6; ++v) {
    const int first = (v & 1) ? LE_ARM_CLOCK : 1, later = 1 + v / 2;
    le_engine* e = song_queue_fixture();
    CHECK(record_start_sound(e, 1) == LE_OK);
    CHECK(le_engine_record(e, 3) == LE_OK);
    drain(e);
    CHECK(e->tracks[3].pending_trigger == 1);
    e->tracks[3].pending_trigger = first;
    if (later == 3) {
      CHECK(le_engine_play(e, 0) == LE_OK);
      drain(e);
    }
    if (later == LE_ARM_CLOCK) {
      e->clock_source = 0; /* there, and not running yet */
      e->clock_wait = 1;
    }
    CHECK(le_push(e, LE_CMD_ARM, 4, (float)later) == LE_OK);
    drain(e);
    CHECK(e->tracks[4].pending_record &&
          e->tracks[4].pending_trigger == later);
    CHECK(!e->tracks[3].pending_record);
    CHECK(load_i32(&e->tracks[3].a_pending) == 0);
    le_engine_destroy(e);
  }
}

/* ---- An overdub on another track takes the wait's place (SEG-260) ---- */

/* A 100-frame loop on track 0, then track 1 waiting for sound. */
static le_engine* sound_wait_over_a_loop(void) {
  le_engine* e = tg_make_engine(1000);
  tg_record_defining_loop(e, 100);
  tg_advance(e, 100);
  CHECK(record_start_sound(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  CHECK(sound_wait_pending(e) == 2u && sound_wait_armed(e) == 2u);
  return e;
}

/* The ticket's steps: the overdub outlasts the first sound and leaves its layers,
 * and the track that waited is free. */
static void test_sound_wait_ends_at_an_overdub(void) {
  printf("test_sound_wait_ends_at_an_overdub\n");
  for (int stopped = 0; stopped < 2; ++stopped) {
    for (int grid = 0; grid < 2; ++grid) {
      le_engine* e = sound_wait_over_a_loop();
      if (stopped) CHECK(le_engine_stop_track(e, 0) == LE_OK);
      if (grid) CHECK(timing_gate(e, 1) == LE_OK);
      drain(e);
      CHECK(le_engine_record(e, 0) == LE_OK);
      drain(e);
      /* A stopped rig has no bar to wait for. */
      CHECK(sound_wait_pending(e) == (grid && !stopped ? 1u : 0u));
      CHECK((sound_wait_armed(e) & 2u) == 0);
      /* Sound before the bar starts nothing on the track that waited. */
      if (grid && !stopped) {
        sound_wait_play(e, 1, 0, 0.5f, 10);
        CHECK(sound_wait_state(e, 0) == LE_TRACK_PLAYING);
        CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
        tg_advance(e, 100);
      }
      CHECK(sound_wait_state(e, 0) == LE_TRACK_OVERDUBBING);
      sound_wait_play(e, 1, 0, 0.5f, 60);
      CHECK(sound_wait_state(e, 0) == LE_TRACK_OVERDUBBING);
      CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
      CHECK(le_engine_record(e, 0) == LE_OK);
      tg_advance(e, 140); /* past the bar, where the grid ends it */
      drain(e);
      le_snapshot s;
      le_engine_get_snapshot(e, &s);
      CHECK(s.tracks[0].state == LE_TRACK_PLAYING);
      CHECK(s.tracks[0].undo_depth >= 1);
      CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
      CHECK(sound_wait_pending(e) == 0 && sound_wait_armed(e) == 0);
      /* It waits again when it is pressed again. */
      CHECK(le_engine_record(e, 1) == LE_OK);
      drain(e);
      CHECK(sound_wait_pending(e) == 2u);
      le_engine_destroy(e);
    }
  }
}

/* Undo right after the overdub's press, or a second press before the bar,
 * takes the overdub back, and the wait it ended does not return. */
static void test_sound_wait_stays_ended_after_undo(void) {
  printf("test_sound_wait_stays_ended_after_undo\n");
  for (int grid = 0; grid < 2; ++grid) {
    le_engine* e = sound_wait_over_a_loop();
    if (grid) CHECK(timing_gate(e, 1) == LE_OK);
    drain(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    tg_advance(e, 5);
    CHECK(sound_wait_state(e, 0) ==
          (grid ? LE_TRACK_PLAYING : LE_TRACK_OVERDUBBING));
    CHECK((grid ? le_engine_record(e, 0) : le_engine_undo(e, 0)) == LE_OK);
    tg_advance(e, 40);
    drain(e);
    for (int i = 0; i < 3; ++i) { /* its spare laps go back (SEG-343) */
      le_engine_drain_events(e);
      tg_advance(e, 1);
    }
    CHECK(sound_wait_pending(e) == 0 && sound_wait_armed(e) == 0);
    sound_wait_play(e, 1, 0, 0.5f, 60);
    tg_advance(e, 100);
    drain(e);
    CHECK(sound_wait_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(sound_wait_state(e, 1) == LE_TRACK_EMPTY);
    uint64_t request = 0;
    CHECK(le_engine_set_speed(e, 1, 2, &request) == LE_OK);
    le_engine_destroy(e);
  }
}

/* A press that ends a take or an overdub starts nothing, so the wait stays:
 * at once, and on the bar. */
static void test_sound_wait_outlasts_an_ending_press(void) {
  printf("test_sound_wait_outlasts_an_ending_press\n");
  for (int dub = 0; dub < 2; ++dub) {
    for (int grid = 0; grid < 2; ++grid) {
      le_engine* e = tg_make_engine(1000);
      tg_record_defining_loop(e, 100);
      tg_advance(e, 100);
      CHECK(record_start_sound(e, 1) == LE_OK);
      if (grid) CHECK(timing_gate(e, 1) == LE_OK);
      drain(e);
      const int ends = dub ? 0 : 1;
      CHECK(le_engine_record(e, ends) == LE_OK);
      tg_advance(e, dub && grid ? 110 : 10);
      sound_wait_play(e, 1, 0, 0.5f, 10);
      tg_advance(e, 40);
      CHECK(sound_wait_state(e, ends) ==
            (dub ? LE_TRACK_OVERDUBBING : LE_TRACK_RECORDING));
      CHECK(le_engine_record(e, 2) == LE_OK);
      drain(e);
      CHECK(sound_wait_pending(e) == 4u);
      CHECK(le_engine_record(e, ends) == LE_OK);
      drain(e);
      CHECK((sound_wait_pending(e) & 4u) && (sound_wait_armed(e) & 4u));
      tg_advance(e, 210);
      CHECK(sound_wait_state(e, ends) == LE_TRACK_PLAYING);
      CHECK(sound_wait_pending(e) == 4u);
      sound_wait_play(e, 1, 0, 0.5f, 20);
      CHECK(sound_wait_state(e, 2) == LE_TRACK_RECORDING);
      le_engine_destroy(e);
    }
  }
}

/* An overdub the engine refuses leaves the wait: refused at the press, and in
 * the callback when a retime overtook the press. */
static void test_sound_wait_outlasts_a_refused_overdub(void) {
  printf("test_sound_wait_outlasts_a_refused_overdub\n");
  for (int late = 0; late < 2; ++late) {
    for (int grid = 0; grid < 2; ++grid) {
      le_engine* e = tg_make_engine(1000);
      tg_record_defining_loop(e, 100);
      tg_advance(e, 100);
      if (!late) {
        uint64_t request = 0;
        CHECK(le_engine_toggle_reverse(e, 0, &request) == LE_OK);
        tg_advance(e, 100);
      }
      CHECK(record_start_sound(e, 1) == LE_OK);
      CHECK(le_engine_record(e, 1) == LE_OK);
      if (grid) CHECK(timing_gate(e, 1) == LE_OK);
      drain(e);
      if (late) e->tracks[0].span_clock = 50; /* the callback's view alone */
      CHECK(le_engine_record(e, 0) == (late ? LE_OK : LE_ERR_REVERSED));
      drain(e);
      CHECK((sound_wait_pending(e) & 2u) && (sound_wait_armed(e) & 2u));
      tg_advance(e, 110);
      CHECK(sound_wait_state(e, 0) == LE_TRACK_PLAYING);
      CHECK(sound_wait_pending(e) == 2u);
      sound_wait_play(e, 1, 0, 0.5f, 20);
      CHECK(sound_wait_state(e, 1) == LE_TRACK_RECORDING);
      le_engine_destroy(e);
    }
  }
}

/* Song: section 3 waits for sound, then section 0 plays. An overdub on it
 * starts at once; one on stopped section 1 waits for its end. Either ends the
 * wait, and a hand-off the engine would refuse leaves it. */
static void test_sound_wait_ends_at_a_song_overdub(void) {
  printf("test_sound_wait_ends_at_a_song_overdub\n");
  for (int way = 0; way < 3; ++way) {
    le_engine* e = song_queue_fixture();
    CHECK(record_start_sound(e, 1) == LE_OK);
    CHECK(le_engine_record(e, 3) == LE_OK);
    drain(e);
    CHECK(le_engine_play(e, 0) == LE_OK);
    drain(e);
    CHECK(sound_wait_pending(e) == 8u);
    const int dub = way == 0 ? 0 : 1;
    if (way == 2) {
      e->tracks[1].span_clock = 50;
      e->clock.length = 60; /* so the callback refuses it (above) */
    }
    CHECK(le_engine_record(e, dub) == LE_OK);
    if (way == 2) {
      drain(e);
      CHECK((sound_wait_pending(e) & 8u) && (sound_wait_armed(e) & 8u));
      le_engine_destroy(e);
      continue;
    }
    drain(e);
    CHECK(sound_wait_pending(e) == (way == 0 ? 0u : 2u));
    CHECK((sound_wait_armed(e) & 8u) == 0);
    if (way == 1) tg_advance(e, 110);
    CHECK(sound_wait_state(e, dub) == LE_TRACK_OVERDUBBING);
    sound_wait_play(e, 1, 0, 0.5f, 40);
    CHECK(sound_wait_state(e, dub) == LE_TRACK_OVERDUBBING);
    CHECK(sound_wait_state(e, 3) == LE_TRACK_EMPTY);
    CHECK(sound_wait_pending(e) == 0);
    le_engine_destroy(e);
  }
}

/* Band: an overdub on the primary starts at once, and one on a stopped
 * section waits for the sounding section's end. Either ends section 3's wait. */
static void test_sound_wait_ends_at_a_band_overdub(void) {
  printf("test_sound_wait_ends_at_a_band_overdub\n");
  for (int section = 0; section < 2; ++section) {
    le_engine* e = make_configured_engine();
    float out[64];
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
    drain(e);
    sb_make_primary(e, 1.0f);
    for (int c = 1; c < 3; ++c) {
      sb_arm_and_start(e, c);
      process_const(e, 2.0f, SB_BASE, out);
      CHECK(le_engine_record(e, c) == LE_OK);
      drain(e);
      CHECK(le_engine_stop_track(e, c) == LE_OK);
      drain(e);
    }
    tg_advance(e, 4000); /* the trigger's filter settles after the takes */
    CHECK(record_start_sound(e, 1) == LE_OK);
    CHECK(le_engine_record(e, 3) == LE_OK);
    drain(e);
    CHECK(sound_wait_pending(e) == 8u);
    CHECK(le_engine_play(e, 2) == LE_OK);
    drain(e);
    process_const(e, 0.0f, 3, out);
    CHECK(sound_wait_pending(e) == 8u);
    CHECK(le_engine_record(e, section) == LE_OK);
    drain(e);
    CHECK(sound_wait_pending(e) == (section ? 2u : 0u));
    CHECK((sound_wait_armed(e) & 8u) == 0);
    for (int i = 0; section && i < 3 * SB_BASE &&
                    sound_wait_state(e, 1) == LE_TRACK_STOPPED; ++i) {
      tg_advance(e, 1);
    }
    CHECK(sound_wait_state(e, section) == LE_TRACK_OVERDUBBING);
    process_const(e, 0.5f, 8, out);
    CHECK(sound_wait_state(e, section) == LE_TRACK_OVERDUBBING);
    CHECK(sound_wait_state(e, 3) == LE_TRACK_EMPTY);
    CHECK(sound_wait_pending(e) == 0);
    le_engine_destroy(e);
  }
}
