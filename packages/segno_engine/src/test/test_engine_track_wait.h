/* Track start and Track stop (SEG-201): a Play that waits for the loop's next
 * top and starts the track from its beginning, and a stop of one track, now,
 * at the end of its pass, or faded out. Included by test_engine_core.c. */

#define TW_BASE 100

/* Tracks 0..n-1 imported at [lens], all playing on a loop of TW_BASE frames
 * from its top, in [mode]. Frame i of track c holds (c + 1) + i / 1024. */
static le_engine* tw_engine(int32_t mode, const int32_t* lens, int n) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 4000) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  drain(e);
  const int own = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  static float pcm[4000];
  for (int c = 0; c < n; ++c) {
    for (int i = 0; i < lens[c]; ++i) pcm[i] = (float)(c + 1) + i / 1024.0f;
    CHECK(le_engine_import_track(e, c, pcm, lens[c]) == LE_OK);
  }
  CHECK(le_engine_commit_session(e, own ? 0 : TW_BASE, 0) == LE_OK);
  for (int c = 0; c < n; ++c) CHECK(le_engine_play(e, c) == LE_OK);
  drain(e);
  return e;
}

static int32_t tw_state(le_engine* e, int32_t ch) {
  return load_i32(&e->tracks[ch].a_state);
}

static le_track_snapshot tw_snap(le_engine* e, int32_t ch) {
  le_track_snapshot s;
  le_engine_get_track(e, ch, &s);
  return s;
}

static void tw_run(le_engine* e, int frames) {
  feed_const(e, 0.0f, frames, NULL, NULL);
}

/* Record timing on the loop: a press lands on its next top. */
static void tw_quantize(le_engine* e) {
  le_record_timing_settings timing = timing_vector(e);
  timing.default_timing = 1;
  CHECK(le_engine_set_record_timing_settings(e, &timing) == LE_OK);
  drain(e);
}

/* The index track [ch] reads on the next frame, played one frame. */
static int32_t tw_read(le_engine* e, int32_t ch) {
  tw_run(e, 1);
  return e->trk_play_pos[ch];
}

/* The repro: a 4-lap chorus goes on, and the verse comes back from its bar 1
 * at the loop's top, wherever it was stopped. */
static void test_track_start_aligned(void) {
  printf("test_track_start_aligned\n");
  const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC};
  for (int m = 0; m < 2; ++m) {
    const int32_t lens[] = {TW_BASE, m == 0 ? TW_BASE : 4 * TW_BASE};
    le_engine* e = tw_engine(modes[m], lens, 2);
    tw_run(e, 130);
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
    drain(e);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
    tw_run(e, 100); /* 230: lap 2, frame 30 */
    CHECK(le_engine_play_aligned(e, 1) == LE_OK);
    drain(e);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_START);
    tw_run(e, 35);
    const float p = tw_snap(e, 1).transport_wait_progress;
    CHECK(p > 0.4f && p < 0.6f);
    tw_run(e, 34);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(tw_snap(e, 1).transport_wait_progress > 0.9f);
    CHECK(tw_snap(e, 1).transport_wait_progress < 1.0f);
    tw_run(e, 1); /* 300: the top */
    CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_NONE);
    CHECK(tw_read(e, 1) == 0);
    CHECK(tw_read(e, 1) == 1);
    CHECK(e->trk_play_pos[0] == 1); /* the primary never moved */
    /* Immediate is what a Play always did: in phase with the loop. */
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 20);
    CHECK(le_engine_play(e, 1) == LE_OK);
    const int32_t at = tw_read(e, 1);
    CHECK(at == 22);
    le_engine_destroy(e);
  }
}

/* A reversed track begins at its end, and one at half speed at its start. */
static void test_track_start_aligned_transforms(void) {
  printf("test_track_start_aligned_transforms\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
  uint64_t id;
  CHECK(le_engine_toggle_reverse(e, 1, &id) == LE_OK);
  tw_run(e, 130);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 70);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_read(e, 1) == 2 * TW_BASE - 1);
  /* Reversed while it waits: it starts at the other end. */
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 10);
  CHECK(le_engine_toggle_reverse(e, 1, &id) == LE_OK);
  CHECK(le_engine_set_speed(e, 1, 2, &id) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_START);
  tw_run(e, 69);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_read(e, 1) == 0);
  tw_run(e, 9);
  CHECK(tw_read(e, 1) == 5);
  le_engine_destroy(e);
}

/* Whatever else is pressed on a waiting track calls the start off. */
static void test_track_start_called_off(void) {
  printf("test_track_start_called_off\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  for (int how = 0; how < 8; ++how) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
    tw_run(e, 10);
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
    CHECK(le_engine_play_aligned(e, 1) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_START);
    int32_t want = LE_TRACK_STOPPED;
    if (how == 0) CHECK(le_engine_play_aligned(e, 1) == LE_OK);
    if (how == 1) CHECK(le_engine_play(e, 1) == LE_OK);
    if (how == 2) CHECK(le_engine_stop_track(e, 1) == LE_OK);
    if (how == 3)
      CHECK(le_engine_stop_track_when(e, 1, LE_STOP_END, 0, 0) == LE_OK);
    if (how == 4) CHECK(le_engine_cancel_arm(e, 1) == LE_OK);
    if (how == 5) {
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      want = LE_TRACK_EMPTY;
    }
    if (how == 6)
      CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 1) == LE_OK);
    if (how == 7) {
      CHECK(le_engine_record(e, 1) == LE_OK); /* it overdubs from here */
      want = LE_TRACK_OVERDUBBING;
    }
    tw_run(e, 1);
    CHECK(tw_state(e, 1) == want);
    CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_NONE);
    CHECK(e->waits == 0u && e->start_waits == 0u);
    tw_run(e, 2 * TW_BASE);
    CHECK(tw_state(e, 1) == want);
    CHECK(tw_state(e, 2) == (how == 6 ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
    le_engine_destroy(e);
  }
}

/* The clock runs on for a waiting track when everything else stops, and is
 * held again when the wait is called off. Only what was asked for starts. */
static void test_track_start_keeps_the_clock(void) {
  printf("test_track_start_keeps_the_clock\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
  tw_run(e, 10);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  CHECK(le_engine_stop_track(e, 2) == LE_OK);
  tw_run(e, 89);
  CHECK(e->clock.position == 99);
  tw_run(e, 1);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 2) == LE_TRACK_STOPPED);
  CHECK(tw_read(e, 1) == 0);

  CHECK(le_engine_play(e, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(e->clock.position > 0);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK); /* called off */
  tw_run(e, 5);
  CHECK(e->clock.position == 0);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* From a stopped rig there is no top to wait for: everything starts now, each
 * track from its own beginning, whatever lap it was recorded on. */
static void test_track_start_aligned_held(void) {
  printf("test_track_start_aligned_held\n");
  const int32_t lens[] = {TW_BASE, 4 * TW_BASE, 2 * TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
  le_track_anchor_set(&e->tracks[1], 2);
  le_track_anchor_set(&e->tracks[2], 1);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 5);
  for (int c = 0; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 1);
  for (int c = 0; c < 3; ++c) {
    CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
    CHECK(e->trk_play_pos[c] == 0);
  }
  /* Free and Song: no shared loop, so it starts at once from its top. */
  le_engine_destroy(e);
  const int32_t own[] = {TW_BASE, 70};
  e = tw_engine(LE_LOOPER_MODE_FREE, own, 2);
  tw_run(e, 30);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  CHECK(tw_read(e, 1) == 0);
  CHECK(e->trk_play_pos[0] == 40);
  le_engine_destroy(e);
}

/* End: the pass plays out, in each clock, direction and speed, and the track
 * stops on its lap's edge. A second press stops now; a Play calls it off. */
static void test_track_stop_end(void) {
  printf("test_track_stop_end\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  for (int how = 0; how < 5; ++how) {
    const int free_mode = how == 1;
    le_engine* e = tw_engine(
        free_mode ? LE_LOOPER_MODE_FREE : LE_LOOPER_MODE_SYNC, lens, 2);
    uint64_t id;
    int left = 2 * TW_BASE - 130;
    tw_run(e, 130);
    if (how == 2) {
      CHECK(le_engine_toggle_reverse(e, 1, &id) == LE_OK);
      drain(e);
      left = 130 + 1; /* back over what it has played */
    }
    if (how == 3) {
      CHECK(le_engine_set_speed(e, 1, 2, &id) == LE_OK);
      drain(e);
      left *= 2;
    }
    if (how == 4) {
      CHECK(le_engine_set_one_shot(e, 1, 1) == LE_OK);
    }
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_END, 0, 0) == LE_OK);
    drain(e);
    CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_END);
    tw_run(e, left - 1);
    CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(tw_snap(e, 1).transport_wait_progress > 0.9f);
    tw_run(e, 1);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_NONE);
    CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
  tw_run(e, 30);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_END, 0, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_NONE);
  tw_run(e, 3 * TW_BASE);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_END, 0, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_END, 0, 0) == LE_OK);
  drain(e);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* Fade: down to silence, then stopped, with the player's own Fade as it was. */
static void test_track_stop_fade(void) {
  printf("test_track_stop_fade\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  const int F = 4800;
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
  tw_run(e, 1000);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  tw_run(e, F / 2);
  CHECK(fabs(e->tracks[1].fade.amount - 0.5) < 0.01);
  le_track_snapshot s = tw_snap(e, 1);
  CHECK(s.transport_wait == LE_TRACK_WAIT_FADE);
  CHECK(s.transport_wait_progress > 0.45f && s.transport_wait_progress < 0.55f);
  CHECK(s.state == LE_TRACK_PLAYING);
  CHECK(s.fade.amount == 1.0f && s.fade.target == 1.0f);
  tw_run(e, F / 2 + 1);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  tw_run(e, 1200);
  CHECK(e->tracks[1].fade.amount == 1.0 && !e->wait[1].fade_kept);
  CHECK(tw_snap(e, 1).fade.amount == 1.0f);
  /* A Play mid-fade calls it off and comes back at the same pace. */
  CHECK(le_engine_play(e, 1) == LE_OK);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  tw_run(e, F / 4);
  CHECK(le_engine_play(e, 1) == LE_OK);
  tw_run(e, F / 8);
  CHECK(fabs(e->tracks[1].fade.amount - 0.875) < 0.01);
  tw_run(e, F / 8 + 10);
  CHECK(e->tracks[1].fade.amount == 1.0);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  /* A second press stops now. */
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 1.0f, 0) == LE_OK);
  tw_run(e, 100);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 1.0f, 0) == LE_OK);
  drain(e);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  tw_run(e, 1200);
  CHECK(e->tracks[1].fade.amount == 1.0);
  /* The Fade pedal during the fade-out: the stop is off, the Fade is on. */
  uint64_t id;
  CHECK(le_engine_play(e, 1) == LE_OK);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  tw_run(e, 100);
  CHECK(le_engine_toggle_fade(e, 1, 0.1f, &id) == LE_OK);
  tw_run(e, F + 10);
  s = tw_snap(e, 1);
  CHECK(s.state == LE_TRACK_PLAYING && s.fade.target == 0.0f &&
        s.fade.amount == 0.0f);
  /* Faded out already: there is nothing to wait for, and the Fade stays. */
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  drain(e);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  tw_run(e, 1200);
  CHECK(tw_snap(e, 1).fade.target == 0.0f);
  /* Cleared mid-fade: the track comes back whole. */
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  tw_run(e, 100);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  drain(e);
  CHECK(e->waits == 0u && !e->wait[0].fade_kept);
  le_engine_drain_events(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_snap(e, 0).fade.amount == 1.0f);
  le_engine_destroy(e);
}

/* In Sync the primary's stop is everybody's, on one frame; REC/PLAY brings it
 * all back. A track stopped alone stays stopped then. */
static void test_track_stop_primary(void) {
  printf("test_track_stop_primary\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE, 4 * TW_BASE};
  const int32_t whens[] = {LE_STOP_NOW, LE_STOP_END, LE_STOP_FADE};
  for (int w = 0; w < 3; ++w) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
    CHECK(load_i32(&e->a_primary_track) == 0);
    tw_run(e, 1030);
    CHECK(le_engine_stop_track_when(e, 0, whens[w], 0.1f, 0) == LE_OK);
    drain(e);
    if (w > 0) {
      for (int c = 0; c < 3; ++c) {
        CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
        CHECK(tw_snap(e, c).transport_wait ==
              (w == 1 ? LE_TRACK_WAIT_END : LE_TRACK_WAIT_FADE));
      }
      const int left = w == 1 ? 70 : 4800;
      tw_run(e, left - 1);
      for (int c = 0; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
      tw_run(e, 2);
    }
    for (int c = 0; c < 3; ++c) {
      CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
      CHECK(!e->wait[c].alone);
    }
    tw_run(e, 1200);
    CHECK(le_engine_play(e, 0) == LE_OK);
    tw_run(e, 1);
    for (int c = 0; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
    CHECK(le_engine_stop_track_when(e, 2, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(le_engine_play(e, 0) == LE_OK);
    tw_run(e, 1);
    CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
    CHECK(tw_state(e, 2) == LE_TRACK_STOPPED);
    CHECK(le_engine_play(e, 2) == LE_OK);
    drain(e);
    CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
  /* A Play on a track the primary takes along keeps only that one. */
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
  tw_run(e, 30);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 1) == LE_OK);
  tw_run(e, 70);
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_state(e, 2) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* Captures end in the stop: an overdub at once, at its pass's end, or on its
 * record-timing grid, and a take on the grid. A mute, a second press and a
 * Play during the wait each do what they say. */
static void test_track_stop_captures(void) {
  printf("test_track_stop_captures\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  for (int quantize = 0; quantize < 2; ++quantize) {
    for (int w = 0; w < 3; ++w) {
      le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
      tw_run(e, 30);
      if (quantize) tw_quantize(e);
      CHECK(le_engine_record(e, 1) == LE_OK);
      tw_run(e, quantize ? 80 : 10);
      CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
      const int32_t whens[] = {LE_STOP_NOW, LE_STOP_END, LE_STOP_FADE};
      CHECK(le_engine_stop_track_when(e, 1, whens[w], 0.02f, 0) == LE_OK);
      drain(e);
      if (w == 1) {
        CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
        CHECK(!tw_snap(e, 1).pending);
        tw_run(e, quantize ? 90 : 160);
        CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
      } else {
        if (quantize) {
          CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
          CHECK(tw_snap(e, 1).pending);
          tw_run(e, 90); /* the loop's top */
          CHECK(!tw_snap(e, 1).pending);
        }
        CHECK(tw_state(e, 1) ==
              (w == 0 ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
        tw_run(e, 961);
        CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
      }
      CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
      CHECK(e->waits == 0u);
      le_engine_destroy(e);
    }
  }
  for (int how = 0; how < 3; ++how) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
    tw_quantize(e);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tw_run(e, 110);
    CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
    if (how == 0) {
      CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
      drain(e);
      CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    } else {
      if (how == 1) CHECK(le_engine_play(e, 1) == LE_OK);
      if (how == 2) CHECK(le_engine_set_lane_mute(e, 1, 0, 1) == LE_OK);
      tw_run(e, 200);
      CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
    }
    CHECK(e->waits == 0u);
    le_engine_destroy(e);
  }
  /* A take over the loop: stopped, whole, at the top. */
  le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 1);
  tw_quantize(e);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tw_run(e, 140);
  CHECK(tw_state(e, 1) == LE_TRACK_RECORDING);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 1.0f, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_state(e, 1) == LE_TRACK_RECORDING && tw_snap(e, 1).pending);
  tw_run(e, 60);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(tw_snap(e, 1).length_frames == TW_BASE);
  le_engine_destroy(e);
  /* The defining take ends where it is pressed. */
  e = make_configured_engine();
  CHECK(le_engine_record(e, 0) == LE_OK);
  tw_run(e, 100);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
  tw_run(e, 600);
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(tw_snap(e, 0).length_frames == 100);
  le_engine_destroy(e);
}

/* Song and Band: one section sounds. */
static void test_track_wait_sections(void) {
  printf("test_track_wait_sections\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE, TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_BAND, lens, 3);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  CHECK(le_engine_stop_track(e, 2) == LE_OK);
  tw_run(e, 130);
  /* No section sounds: the Aligned one waits for the top, and a later one
   * takes its place. */
  CHECK(le_engine_play_aligned(e, 2) == LE_OK);
  drain(e);
  CHECK(tw_snap(e, 2).transport_wait == LE_TRACK_WAIT_START);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  drain(e);
  CHECK(tw_snap(e, 2).transport_wait == LE_TRACK_WAIT_NONE);
  tw_run(e, 70);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_state(e, 2) == LE_TRACK_STOPPED);
  CHECK(tw_read(e, 1) == 0);
  /* A section after a sounding one lands on its own bar 1. */
  tw_run(e, 199);
  CHECK(le_engine_play_aligned(e, 2) == LE_OK);
  drain(e);
  CHECK(e->song_target == 2);
  tw_run(e, 200);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(tw_read(e, 2) == 0);
  /* End on the sounding section, then another section: it takes over. */
  CHECK(le_engine_stop_track_when(e, 2, LE_STOP_END, 0, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 99);
  CHECK(tw_state(e, 2) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(tw_read(e, 1) == 0);
  /* Faded: the next one need not wait for the whole pass. */
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.01f, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 2) == LE_OK);
  tw_run(e, 600);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
  le_engine_destroy(e);

  e = tw_engine(LE_LOOPER_MODE_SONG, lens, 2);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  tw_run(e, 30);
  CHECK(le_engine_cancel_arm(e, 1) == LE_OK);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
  tw_run(e, 69);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  tw_run(e, 1);
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  CHECK(tw_read(e, 1) == 0);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.01f, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 0) == LE_OK);
  tw_run(e, 482);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* What replaces the rig's loops forgets every wait. */
static void test_track_wait_forgotten(void) {
  printf("test_track_wait_forgotten\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  for (int how = 0; how < 5; ++how) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
    tw_run(e, 10);
    CHECK(le_engine_stop_track(e, 1) == LE_OK);
    CHECK(le_engine_play_aligned(e, 1) == LE_OK);
    CHECK(le_engine_stop_track_when(e, 2, LE_STOP_FADE, 1.0f, 0) == LE_OK);
    CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(e->waits == 7u && e->start_waits == 2u);
    if (how == 0)
      CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    if (how == 1) CHECK(le_engine_cut_sound(e) == LE_OK);
    if (how == 2)
      for (int c = 0; c < 3; ++c) CHECK(le_engine_clear(e, c) == LE_OK);
    if (how == 3)
      for (int c = 0; c < 3; ++c) CHECK(le_engine_stop_track(e, c) == LE_OK);
    if (how == 4) CHECK(le_engine_configure(e, 48000, 1, 1, 4000) == LE_OK);
    drain(e);
    CHECK(e->waits == 0u && e->start_waits == 0u);
    tw_run(e, 1200);
    for (int c = 0; c < 3; ++c) {
      CHECK(tw_state(e, c) != LE_TRACK_PLAYING);
      CHECK(tw_snap(e, c).transport_wait == LE_TRACK_WAIT_NONE);
      CHECK(e->tracks[c].fade.amount == 1.0);
    }
    le_engine_destroy(e);
  }
  le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 1);
  CHECK(le_engine_stop_track_when(NULL, 0, 0, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_stop_track_when(e, 99, 0, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_stop_track_when(e, 0, 3, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_FADE, NAN, 0) ==
        LE_ERR_INVALID);
  CHECK(le_engine_play_aligned(e, 99) == LE_ERR_INVALID);
  /* An empty or stopped track has nothing to stop. */
  CHECK(le_engine_stop_track_when(e, 3, LE_STOP_END, 0, 1) == LE_OK);
  drain(e);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING && e->waits == 0u);
  le_engine_destroy(e);
}

/* A capture replays what was heard: the fade-out, the silence, the start on
 * the top from the track's beginning, and the stop at its pass's end. */
static void test_track_wait_render_matches_live(void) {
  printf("test_track_wait_render_matches_live\n");
  const int len = 1000;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 4000) == LE_OK);
  static float pcm[1000], zeros[1000];
  for (int i = 0; i < len; ++i) pcm[i] = (float)i;
  CHECK(le_engine_import_track(e, 0, pcm, len) == LE_OK);
  CHECK(le_engine_import_track(e, 1, zeros, len) == LE_OK);
  CHECK(le_engine_commit_session(e, len, 0) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  static float live[12000], replay[12000];
  rev_process(e, live, len, 512);
  const char* dir = render_test_dir("track-wait");
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  int at = 0;
  rev_process(e, live, 300, 64), at += 300;
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_FADE, 0.05f, 0) == LE_OK);
  rev_process(e, live + at, 3400, 64), at += 3400;
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(live[at - 1] == 0.0f);
  CHECK(le_engine_play_aligned(e, 0) == LE_OK);
  rev_process(e, live + at, 2000, 64), at += 2000;
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
  rev_process(e, live + at, 1000, 64), at += 1000;
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(le_perf_disarm(e) == LE_OK);
  rev_render_track_wav(e, dir, len);
  const int frames = test_read_wet_stem(dir, 0, replay, 12000);
  CHECK(frames == at);
  CHECK(gf_stem_mismatches(live, replay, frames) == 0);
  le_engine_destroy(e);
}

/* Undo of a layer, solo, Transpose and a tempo change during a wait leave it
 * waiting, and it lands where it would have. */
static void test_track_wait_edits(void) {
  printf("test_track_wait_edits\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  const int32_t kinds[] = {LE_TRACK_WAIT_START, LE_TRACK_WAIT_END,
                           LE_TRACK_WAIT_FADE};
  for (int k = 0; k < 3; ++k) {
    const int unit = k == 2 ? 80 : 1; /* the fade takes 60 of them */
    for (int edit = 0; edit < 4; ++edit) {
      le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
      uint64_t id;
      CHECK(le_engine_record(e, 1) == LE_OK);
      feed_const(e, 0.25f, 2 * TW_BASE, NULL, NULL);
      CHECK(le_engine_record(e, 1) == LE_OK);
      tw_run(e, 2 * TW_BASE - 60); /* 60 frames before both tops */
      CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
      const int32_t layers = tw_snap(e, 1).undo_depth;
      CHECK(layers > 0);
      if (k == 0) {
        CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
        CHECK(le_engine_play_aligned(e, 1) == LE_OK);
      } else {
        CHECK(le_engine_stop_track_when(
                  e, 1, k == 1 ? LE_STOP_END : LE_STOP_FADE,
                  0.1f, 0) == LE_OK);
      }
      tw_run(e, 20 * unit);
      CHECK(tw_snap(e, 1).transport_wait == kinds[k]);
      if (edit == 0) CHECK(le_engine_undo(e, 1) == LE_OK);
      if (edit == 1) CHECK(le_engine_set_track_solo(e, 0, 1) == LE_OK);
      if (edit == 2) CHECK(le_engine_transpose_step(e, 1, 1, &id) == LE_OK);
      if (edit == 3) (void)le_engine_set_tempo(e, 90.0f);
      tw_run(e, 20 * unit);
      CHECK(tw_snap(e, 1).transport_wait == kinds[k]);
      if (edit == 0) CHECK(tw_snap(e, 1).undo_depth == layers - 1);
      tw_run(e, 25 * unit);
      CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_NONE);
      CHECK(tw_state(e, 1) == (k == 0 ? LE_TRACK_PLAYING : LE_TRACK_STOPPED));
      CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
      le_engine_destroy(e);
    }
  }
}

/* A Play just behind the top still counts as on it, as if it had started
 * there. So one press that starts several tracks starts them together, a
 * track stopped on its own included. */
static void test_track_start_just_late(void) {
  printf("test_track_start_just_late\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE, 2 * TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
  tw_run(e, 130);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(le_engine_play_aligned(e, 0) == LE_OK);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK); /* the same callback */
  drain(e);
  CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(tw_read(e, 1) == 0);
  /* A callback later, reading as if it had started at the top. */
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, TW_BASE - 1 + 4);
  CHECK(e->clock.position == 4);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  CHECK(tw_read(e, 1) == e->trk_play_pos[0]);
  CHECK(e->trk_play_pos[1] >= 4 && e->trk_play_pos[1] <= 5);
  /* Any later waits. */
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 1);
  CHECK(tw_snap(e, 1).transport_wait == LE_TRACK_WAIT_START);
  le_engine_destroy(e);
}

/* A fade-out lasts until the loudest track that stops is silent, and one that
 * Once ends first takes the others along. The capture of a track that goes
 * along ends as the fade begins. */
static void test_track_stop_fade_group(void) {
  printf("test_track_stop_fade_group\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE, 4 * TW_BASE};
  const int F = 4800;
  uint64_t id;
  /* The primary is faded out already; the others are heard. */
  le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
  CHECK(le_engine_toggle_fade(e, 0, 0.01f, &id) == LE_OK);
  tw_run(e, 600);
  CHECK(e->tracks[0].fade.amount == 0);
  CHECK(le_engine_record(e, 2) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_state(e, 2) == LE_TRACK_OVERDUBBING);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  tw_run(e, F / 2);
  for (int c = 0; c < 3; ++c) {
    CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
    CHECK(tw_snap(e, c).transport_wait == LE_TRACK_WAIT_FADE);
    const float p = tw_snap(e, c).transport_wait_progress;
    CHECK(p > 0.45f && p < 0.55f);
  }
  CHECK(fabs(e->tracks[1].fade.amount - 0.5) < 0.01);
  CHECK(fabs(e->tracks[2].fade.amount - 0.5) < 0.01);
  tw_run(e, F / 2 + 1);
  for (int c = 0; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
  le_engine_destroy(e);

  /* Once ends the primary's pass long before the fade is over. */
  e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
  tw_run(e, 230);
  CHECK(le_engine_set_one_shot(e, 0, 1) == LE_OK);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_FADE, 0.1f, 0) == LE_OK);
  tw_run(e, 171);
  for (int c = 0; c < 3; ++c) {
    CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
    CHECK(!e->wait[c].alone);
  }
  CHECK(e->waits == 0u);
  tw_run(e, 1200);
  for (int c = 0; c < 3; ++c) CHECK(e->tracks[c].fade.amount == 1.0);
  le_engine_destroy(e);
}

/* A Fade press takes over a fade-out, and nothing else: a stop waiting for
 * the pass, or for the capture, to end goes on waiting. */
static void test_track_stop_fade_press(void) {
  printf("test_track_stop_fade_press\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  uint64_t id;
  for (int grid = 0; grid < 2; ++grid) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
    if (grid) {
      tw_quantize(e);
      CHECK(le_engine_record(e, 1) == LE_OK);
      tw_run(e, 110);
      CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
    } else {
      tw_run(e, 110);
    }
    CHECK(le_engine_stop_track_when(e, 1, grid ? LE_STOP_NOW : LE_STOP_END, 0,
                                    0) == LE_OK);
    tw_run(e, 10);
    CHECK(le_engine_toggle_fade(e, 1, 1.0f, &id) == LE_OK);
    tw_run(e, 10);
    CHECK(e->waits == 2u);
    CHECK(e->tracks[1].fade.target == 0);
    tw_run(e, 200);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
}

/* Stop on a track armed to record forgets the arm on both sides, so the next
 * Record arms and the one after it cancels. */
static void test_track_stop_armed(void) {
  printf("test_track_stop_armed\n");
  const int32_t lens[] = {TW_BASE, TW_BASE};
  for (int empty = 0; empty < 2; ++empty) {
    const int ch = empty ? 2 : 1;
    le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
    tw_quantize(e);
    if (!empty) CHECK(le_engine_stop_track(e, ch) == LE_OK);
    tw_run(e, 10);
    CHECK(le_engine_record(e, ch) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_snap(e, ch).pending);
    CHECK(le_engine_stop_track_when(e, ch, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(!tw_snap(e, ch).pending);
    CHECK(le_engine_record(e, ch) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_snap(e, ch).pending);
    CHECK(le_engine_record(e, ch) == LE_OK);
    tw_run(e, 10);
    CHECK(!tw_snap(e, ch).pending);
    tw_run(e, TW_BASE);
    CHECK(tw_state(e, ch) == (empty ? LE_TRACK_EMPTY : LE_TRACK_STOPPED));
    le_engine_destroy(e);
  }
}

/* A Play on a section waiting to stop keeps it, whatever was asked to follow
 * it. */
static void test_track_stop_kept_section(void) {
  printf("test_track_stop_kept_section\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE, TW_BASE};
  for (int song = 0; song < 2; ++song) {
    const int from = song ? 0 : 1, to = song ? 1 : 2;
    le_engine* e = tw_engine(
        song ? LE_LOOPER_MODE_SONG : LE_LOOPER_MODE_BAND, lens, 3);
    for (int c = 0; c < 3; ++c) CHECK(le_engine_stop_track(e, c) == LE_OK);
    drain(e);
    if (!song) CHECK(le_engine_play(e, 0) == LE_OK);
    CHECK(le_engine_play(e, from) == LE_OK);
    tw_run(e, 30);
    CHECK(tw_state(e, from) == LE_TRACK_PLAYING);
    CHECK(le_engine_stop_track_when(e, from, LE_STOP_END, 0, 0) == LE_OK);
    drain(e);
    CHECK(le_engine_play(e, to) == LE_OK);
    drain(e);
    CHECK(e->song_target == to);
    CHECK(le_engine_play(e, from) == LE_OK);
    drain(e);
    CHECK(e->song_target < 0 && e->waits == 0u);
    tw_run(e, 4 * TW_BASE);
    CHECK(tw_state(e, from) == LE_TRACK_PLAYING);
    CHECK(tw_state(e, to) == LE_TRACK_STOPPED);
    le_engine_destroy(e);
  }
}

/* Tracks that stop on one top stop together, whatever their order: when they
 * leave the rig still, a later Play brings them all back. */
static void test_track_stop_same_top(void) {
  printf("test_track_stop_same_top\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  for (int rest = 0; rest < 2; ++rest) { /* whether track 2 plays on */
    le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
    tw_run(e, 10);
    for (int c = 0; c < 3 - rest; ++c) {
      CHECK(le_engine_stop_track_when(e, c, LE_STOP_END, 0, 0) == LE_OK);
    }
    tw_run(e, 100);
    for (int c = 0; c < 3 - rest; ++c) {
      CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
      CHECK(e->wait[c].alone == rest);
    }
    if (rest) CHECK(le_engine_stop_track(e, 2) == LE_OK);
    tw_run(e, 10);
    CHECK(le_engine_play(e, 2) == LE_OK);
    tw_run(e, 1);
    CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
    for (int c = 0; c < 2; ++c) {
      CHECK(tw_state(e, c) == (rest ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
    }
    le_engine_destroy(e);
  }
}

/* The Rec-mode Stop calls a waiting start off, plain and with its park. */
static void test_track_start_rec_stop(void) {
  printf("test_track_start_rec_stop\n");
  const int32_t lens[] = {TW_BASE, TW_BASE};
  for (int park = 0; park < 2; ++park) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
    tw_run(e, 10);
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
    CHECK(le_engine_play_aligned(e, 1) == LE_OK);
    tw_run(e, 10);
    CHECK(e->start_waits == 2u);
    CHECK((park ? le_engine_stop_record_park(e, 1, 0)
                : le_engine_stop_record_control(e, 1)) == LE_OK);
    tw_run(e, 1);
    CHECK(e->waits == 0u && e->start_waits == 0u);
    tw_run(e, 2 * TW_BASE);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
}

static void run_track_wait_tests(void) {
  test_track_start_aligned();
  test_track_start_aligned_transforms();
  test_track_start_called_off();
  test_track_start_keeps_the_clock();
  test_track_start_aligned_held();
  test_track_start_just_late();
  test_track_start_rec_stop();
  test_track_stop_end();
  test_track_stop_fade();
  test_track_stop_fade_group();
  test_track_stop_fade_press();
  test_track_stop_armed();
  test_track_stop_kept_section();
  test_track_stop_same_top();
  test_track_stop_primary();
  test_track_stop_captures();
  test_track_wait_sections();
  test_track_wait_forgotten();
  test_track_wait_edits();
  test_track_wait_render_matches_live();
}
