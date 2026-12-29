/* Track start and Track stop (SEG-201): a Play that waits for the loop's next
 * top and starts the track from its beginning, and a stop of one track, now,
 * at the end of its pass, or faded out. Included by test_engine_core.c. */

#define TW_BASE 100

/* Tracks 0..n-1 imported at [lens], all playing on a loop of [base] frames
 * from its top, in [mode]. Frame i of track c holds (c + 1) + i / 1024. */
static le_engine* tw_engine_over(int32_t mode, const int32_t* lens, int n,
                                 int32_t base) {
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
  CHECK(le_engine_commit_session(e, own ? 0 : base, 0) == LE_OK);
  for (int c = 0; c < n; ++c) CHECK(le_engine_play(e, c) == LE_OK);
  drain(e);
  return e;
}

static le_engine* tw_engine(int32_t mode, const int32_t* lens, int n) {
  return tw_engine_over(mode, lens, n, TW_BASE);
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

/* Fade all takes a track over from a stop that fades it out, in both
 * directions and at its own pace. */
static void test_track_stop_fade_all(void) {
  printf("test_track_stop_fade_all\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE};
  const int F = 4800;
  for (int in = 0; in < 2; ++in) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 2);
    uint64_t id;
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.1f, 0) == LE_OK);
    tw_run(e, F / 2);
    CHECK(le_engine_fade_to(e, 1, in, 0.2f, &id) == LE_OK);
    tw_run(e, F / 2);
    CHECK(fabs(e->tracks[1].fade.amount - (in ? 0.75 : 0.25)) < 0.01);
    tw_run(e, F / 2 + 10);
    const le_track_snapshot s = tw_snap(e, 1);
    CHECK(s.state == LE_TRACK_PLAYING && s.fade.target == (float)in &&
          s.fade.amount == (float)in);
    CHECK(e->waits == 0u && !e->wait[1].fade_kept);
    le_engine_destroy(e);
  }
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
  tw_run(e, 1);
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
      /* The mute ends the capture early, and the stop follows it. */
      CHECK(tw_state(e, 1) ==
            (how == 1 ? LE_TRACK_PLAYING : LE_TRACK_STOPPED));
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
  CHECK(le_engine_stop_track_when(e, 3, LE_STOP_END, 0, 0) == LE_OK);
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

/* A fade-out lasts until the loudest track that stops is silent, whether or
 * not Once ends the one it was asked on first. The capture of a track that goes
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
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  for (int c = 1; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
  tw_run(e, F - 170);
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

/* Record timing on the loop for every track but [now], whose presses act at
 * once. */
static void tw_quantize_but(le_engine* e, int32_t now) {
  le_record_timing_settings timing = timing_vector(e);
  timing.default_timing = 1;
  timing.track_timing[now] = 0;
  CHECK(le_engine_set_record_timing_settings(e, &timing) == LE_OK);
  drain(e);
}

/* A stop that waits for a capture's end lands however that capture ends: a
 * capture on another track, a mute, an Undo, its record timing. Only a press
 * that calls it off keeps the track playing. */
static void test_track_stop_outlives_capture(void) {
  printf("test_track_stop_outlives_capture\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  for (int swap = 0; swap < 2; ++swap) {
    const int ch = swap ? 2 : 1, other = swap ? 1 : 2;
    for (int how = 0; how < 5; ++how) {
      le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
      tw_quantize_but(e, other);
      CHECK(le_engine_record(e, ch) == LE_OK);
      tw_run(e, 110);
      CHECK(tw_state(e, ch) == LE_TRACK_OVERDUBBING);
      CHECK(le_engine_stop_track_when(e, ch, LE_STOP_NOW, 0, 0) == LE_OK);
      tw_run(e, 5);
      CHECK(tw_state(e, ch) == LE_TRACK_OVERDUBBING);
      if (how == 0) CHECK(le_engine_record(e, other) == LE_OK);
      if (how == 1) CHECK(le_engine_set_lane_mute(e, ch, 0, 1) == LE_OK);
      if (how == 2) CHECK(le_engine_undo(e, ch) == LE_OK);
      if (how == 3) {
        le_record_timing_settings timing = timing_vector(e);
        timing.default_timing = 0;
        (void)le_engine_set_record_timing_settings(e, &timing);
      }
      if (how == 4) CHECK(le_engine_cancel_arm(e, ch) == LE_OK);
      tw_run(e, how == 3 ? 100 : 2);
      CHECK(tw_state(e, ch) ==
            (how == 4 ? LE_TRACK_OVERDUBBING : LE_TRACK_STOPPED));
      CHECK(tw_state(e, other) ==
            (how == 0 ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
      CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
      CHECK(e->waits == 0u);
      le_engine_destroy(e);
    }
  }
}

/* The primary's stop while it overdubs: a second press stops the whole rig,
 * and so does the grid end that Once shares. */
static void test_track_stop_primary_capture(void) {
  printf("test_track_stop_primary_capture\n");
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE, 4 * TW_BASE};
  for (int once = 0; once < 2; ++once) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
    tw_quantize(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    tw_run(e, 110);
    CHECK(tw_state(e, 0) == LE_TRACK_OVERDUBBING);
    if (once) CHECK(le_engine_set_one_shot(e, 0, 1) == LE_OK);
    CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 10);
    for (int c = 1; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
    if (once) {
      tw_run(e, 80);
    } else {
      CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0) == LE_OK);
      drain(e);
    }
    for (int c = 0; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
    le_engine_destroy(e);
  }
}

/* A stop with nothing else heard stops the whole rig when it lands at once,
 * whatever it was asked for; one that waits stops its own track, and one on a
 * track that does not run stops nothing. */
static void test_track_stop_last(void) {
  printf("test_track_stop_last\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  const int32_t whens[] = {LE_STOP_NOW, LE_STOP_END, LE_STOP_FADE};
  for (int w = 0; w < 3; ++w) {
    for (int on = 0; on < 3; ++on) { /* stopped, empty, about to start */
      le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
      tw_run(e, 10);
      if (on != 1) CHECK(le_engine_stop_track(e, 1) == LE_OK);
      if (on == 2) CHECK(le_engine_play_aligned(e, 1) == LE_OK);
      tw_run(e, 10);
      CHECK(le_engine_stop_track_when(e, on == 1 ? 5 : 1, whens[w], 0.01f,
                                      1) == LE_OK);
      tw_run(e, 500);
      CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
      CHECK(e->waits == 0u);
      le_engine_destroy(e);
    }
    /* Playing, overdubbing, faded out, and pressed twice. */
    for (int how = 0; how < 4; ++how) {
      le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
      tw_run(e, 10);
      CHECK(le_engine_stop_track(e, 2) == LE_OK);
      CHECK(le_engine_play_aligned(e, 2) == LE_OK);
      if (how == 1) CHECK(le_engine_record(e, 0) == LE_OK);
      if (how == 2) e->tracks[0].fade = (le_fade){0, 0, 0};
      tw_run(e, 10);
      CHECK(tw_state(e, 0) ==
            (how == 1 ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
      CHECK(le_engine_stop_track_when(e, 0, whens[w], 0.01f, 1) == LE_OK);
      if (how == 3) {
        tw_run(e, 1);
        CHECK(le_engine_stop_track_when(e, 0, whens[w], 0.01f, 1) == LE_OK);
      }
      tw_run(e, 1);
      const int at_once =
          w == 0 || how == 3 || (how == 2 && whens[w] == LE_STOP_FADE);
      CHECK(tw_state(e, 1) ==
            (at_once ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      tw_run(e, 700);
      CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
      for (int c = 1; c < 3; ++c) {
        CHECK(tw_state(e, c) ==
              (at_once ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      }
      CHECK(e->waits == 0u);
      le_engine_destroy(e);
    }
  }
}

/* A stop of the primary in Sync stops whatever runs when it lands, one started
 * since included, and every track counts to the end of the pass it plays
 * out. */
static void test_track_stop_all_at_landing(void) {
  printf("test_track_stop_all_at_landing\n");
  const int32_t whens[] = {LE_STOP_NOW, LE_STOP_END, LE_STOP_FADE};
  const int32_t lens[] = {TW_BASE, TW_BASE, 2 * TW_BASE};
  {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
    tw_run(e, 30);
    CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
    tw_run(e, 10);
    const int32_t left = TW_BASE - e->clock.position;
    for (int c = 0; c < 3; ++c) {
      CHECK(tw_snap(e, c).transport_wait == LE_TRACK_WAIT_END);
      CHECK(tw_snap(e, c).transport_wait_frames == left);
    }
    tw_run(e, left);
    for (int c = 0; c < 3; ++c) {
      CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
      CHECK(tw_snap(e, c).transport_wait_frames == 0);
    }
    le_engine_destroy(e);
  }
  for (int w = 1; w < 3; ++w) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
    tw_run(e, 210);
    CHECK(le_engine_stop_track_when(e, 2, LE_STOP_NOW, 0, 0) == LE_OK);
    CHECK(le_engine_stop_track_when(e, 0, whens[w], 0.01f, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(le_engine_play(e, 2) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
    tw_run(e, 500);
    for (int c = 0; c < 3; ++c) CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
    le_engine_destroy(e);
  }
}

/* What runs the loop is judged one way: a start that a press calls off is not
 * a clock to wait for, and one that stays is a rig that runs. */
static void test_track_wait_runs_the_loop(void) {
  printf("test_track_wait_runs_the_loop\n");
  const int32_t lens[] = {TW_BASE, TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
  tw_quantize(e);
  tw_run(e, 10);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 5);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(e->start_waits == 2u);
  CHECK(le_engine_restore_tempo(e, 90.0f, LE_TEMPO_SOURCE_MANUAL) ==
        LE_ERR_NOT_READY);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tw_run(e, 5);
  CHECK(tw_state(e, 1) == LE_TRACK_OVERDUBBING);
  CHECK(e->waits == 0u && !tw_snap(e, 1).pending);
  le_engine_destroy(e);
  /* A Stop and an Aligned Play in one block: from the loop's top. */
  e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
  tw_run(e, 30);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 1) == LE_OK);
  CHECK(le_engine_play_aligned(e, 0) == LE_OK);
  CHECK(tw_read(e, 0) == 0);
  CHECK(e->clock.position == 1);
  le_engine_destroy(e);
}

/* Band: the section asked to follow one that stops begins on the loop's top,
 * whether nothing else runs or a rhythm track records its first take. */
static void test_track_stop_band_follows(void) {
  printf("test_track_stop_band_follows\n");
  const int32_t lens[] = {1000, 500, 1000};
  for (int take = 0; take < 2; ++take) {
    for (int fade = 0; fade < 2; ++fade) {
      le_engine* e = tw_engine_over(LE_LOOPER_MODE_BAND, lens, 3, 1000);
      CHECK(le_engine_stop_track(e, 1) == LE_OK);
      CHECK(le_engine_stop_track(e, 2) == LE_OK);
      CHECK(le_engine_play(e, 1) == LE_OK);
      tw_run(e, 1000);
      CHECK(le_engine_play(e, 2) == LE_OK);
      drain(e);
      if (take) {
        CHECK(le_engine_set_rhythm_tracks(e, 1 | 8) == LE_OK);
        CHECK(le_engine_record(e, 3) == LE_OK);
        tw_run(e, 1000);
        CHECK(tw_state(e, 3) == LE_TRACK_RECORDING);
        CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
        CHECK(le_engine_play(e, 1) == LE_OK);
        tw_run(e, 1005);
        CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
      }
      CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0) == LE_OK);
      tw_run(e, 5);
      CHECK(tw_state(e, 1) == LE_TRACK_PLAYING);
      CHECK(le_engine_stop_track_when(e, 1, fade ? LE_STOP_FADE : LE_STOP_END,
                                      0.0105f, 0) == LE_OK);
      drain(e);
      CHECK(le_engine_play(e, 2) == LE_OK);
      int last = 1;
      for (int f = 0; f < 1500 && tw_state(e, 2) != LE_TRACK_PLAYING; ++f) {
        last = tw_state(e, 1) == LE_TRACK_PLAYING;
        tw_run(e, 1);
      }
      CHECK(!last); /* there was a wait after the stop */
      CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
      CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
      CHECK(e->clock.position == 0);
      CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
      le_engine_destroy(e);
    }
  }
}

/* A track stopped on its own stays so through a Clear and its Undo, and no
 * longer once it has started, however soon it stops with the rest. */
static void test_track_stop_alone_kept(void) {
  printf("test_track_stop_alone_kept\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  for (int restarted = 0; restarted < 2; ++restarted) {
    le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
    tw_run(e, 10);
    CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
    tw_run(e, 10);
    CHECK(e->wait[1].alone);
    if (restarted) {
      CHECK(le_engine_play(e, 1) == LE_OK); /* both in one block */
    } else {
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      tw_run(e, 10);
      le_engine_drain_events(e);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      tw_run(e, 10);
      CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    }
    CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 1) == LE_OK);
    tw_run(e, 10);
    CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
    CHECK(le_engine_play(e, 0) == LE_OK);
    tw_run(e, 1);
    CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
    CHECK(tw_state(e, 1) ==
          (restarted ? LE_TRACK_PLAYING : LE_TRACK_STOPPED));
    le_engine_destroy(e);
  }
}

/* An Aligned Play after a fade-out begins at full level: the track takes its
 * own Fade back while it waits. */
static void test_track_start_after_fade(void) {
  printf("test_track_start_after_fade\n");
  const int32_t lens[] = {2000, 2000};
  le_engine* e = tw_engine_over(LE_LOOPER_MODE_MULTI, lens, 2, 2000);
  tw_run(e, 100);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_FADE, 0.01f, 0) == LE_OK);
  while (tw_state(e, 1) == LE_TRACK_PLAYING) tw_run(e, 1);
  CHECK(le_engine_play_aligned(e, 1) == LE_OK);
  tw_run(e, 1000);
  CHECK(e->start_waits == 2u);
  CHECK(e->tracks[1].fade.amount == 1.0 && !e->wait[1].fade_kept);
  le_engine_destroy(e);
}

/* ---- random presses ----
 *
 * Presses on five tracks in every mode, with what must hold afterwards kept
 * beside the engine in tw_rig: a Stop is carried out unless a press called it
 * off; a track plays in phase with the shared loop; a result of LE_OK was
 * applied; and once the presses end nothing goes on waiting. Each script runs
 * a second time with tracks 1 and 2, and 3 and 4, exchanged, and must give the
 * exchanged result. SEGNO_TRACK_WAIT_RUNS sets how many scripts run a mode,
 * SEGNO_TRACK_WAIT_MODE runs one mode alone, and SEGNO_TRACK_WAIT_SEED runs
 * one script and prints it. */
#define TW_TRACKS 5

enum { TW_PLAY, TW_ALIGNED, TW_NOW, TW_END, TW_FADE_OUT, TW_LAST_NOW, TW_LAST_END,
       TW_LAST_FADE, TW_RECORD, TW_CLEAR, TW_UNDO, TW_FADE_PRESS, TW_TIMING,
       TW_TEMPO, TW_OPS };
static const char* const tw_op_names[] = {
    "play", "aligned", "stop", "stop-end", "stop-fade", "last", "last-end",
    "last-fade", "record", "clear", "undo", "fade", "timing", "tempo"};

typedef struct tw_press {
  int op, ch, arg, frames; /* frames 0: the next press shares its block */
} tw_press;

typedef struct tw_rig {
  le_engine* e;
  int swap;
  int own[TW_TRACKS], all[TW_TRACKS]; /* stops still owed, by script track */
  int lead;                           /* of the stop of all tracks; or -1 */
  uint32_t spared;
  int unread; /* the last press shares this one's block, so what the engine
               * shows is older than both */
  int uneven; /* channel order decides from here on (tw_same) */
  int settling; /* a stopped track has its own Fade back in one rig alone */
  int faults;
  const char* fault;
} tw_rig;

static uint32_t tw_seed;
static int tw_random(int below) {
  tw_seed = tw_seed * 1664525u + 1013904223u;
  return (int)((tw_seed >> 8) % (uint32_t)below);
}

static int tw_ch(const tw_rig* r, int c) {
  return !r->swap || c == 0 ? c : ((c - 1) ^ 1) + 1;
}

static void tw_fault(tw_rig* r, const char* what) {
  if (r->faults++ == 0) r->fault = what;
}

static int tw_runs(const tw_rig* r, int c) {
  return tw_state(r->e, tw_ch(r, c)) != LE_TRACK_EMPTY &&
         tw_state(r->e, tw_ch(r, c)) != LE_TRACK_STOPPED;
}

static int tw_sections(le_engine* e) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  return mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_BAND;
}

static int tw_running_sections(const tw_rig* r) {
  int n = 0;
  for (int c = 0; c < TW_TRACKS; ++c) n += tw_runs(r, c);
  return n;
}

/* Whether a take or an overdub runs: Song and Band refuse a request then. */
static int tw_captures(const tw_rig* r) {
  for (int c = 0; c < TW_TRACKS; ++c) {
    const int32_t st = tw_state(r->e, tw_ch(r, c));
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) return 1;
  }
  return 0;
}

/* What the tracks do now: a track that no longer runs has stopped, and one
 * that runs under a stop of all tracks owes it one. */
static void tw_look(tw_rig* r, int moved) {
  le_engine* e = r->e;
  const int waiting = e->stop_all.w.kind != LE_WAIT_NONE;
  if (!waiting) r->lead = -1;
  if (waiting && r->lead < 0) { /* of the presses that shared a block */
    r->lead = tw_ch(r, e->stop_all.lead);
    r->spared = 0;
    for (int c = 0; c < TW_TRACKS; ++c) {
      if (e->stop_all.spared & (1u << tw_ch(r, c))) r->spared |= 1u << c;
    }
  }
  int arms = 0;
  for (int c = 0; c < TW_TRACKS; ++c) arms += e->tracks[c].pending_record != 0;
  if (arms > 1 || (tw_sections(e) && tw_running_sections(r) > 1)) r->uneven = 1;
  for (int c = 0; c < TW_TRACKS; ++c) {
    if (!tw_runs(r, c)) {
      r->own[c] = r->all[c] = 0;
    } else if (waiting && !(r->spared & (1u << c))) {
      r->all[c] = 1;
    }
    const int ch = tw_ch(r, c);
    const int32_t len = load_i32(&e->tracks[ch].lanes[0].a_len);
    if (!moved || e->clock.length <= 0 || len <= 0 ||
        tw_state(e, ch) != LE_TRACK_PLAYING || e->trk_play_gain[ch] <= 0) {
      continue;
    }
    const int32_t span = len < e->clock.length ? len : e->clock.length;
    if ((e->trk_play_pos[ch] + 1 - e->clock.position) % span != 0) {
      tw_fault(r, "a track plays off the loop");
    }
  }
}

static void tw_frames(tw_rig* r, int frames) {
  while (frames > 0) {
    const int n = frames < 13 ? frames : 13;
    tw_run(r->e, n);
    tw_look(r, 1);
    frames -= n;
  }
}

/* A press on [c] that calls off what waits on it. */
static void tw_called_off(tw_rig* r, int c) {
  r->own[c] = 0;
  if (r->lead < 0) return;
  if (r->lead == c) {
    memset(r->all, 0, sizeof(r->all));
    r->lead = -1;
  } else {
    r->all[c] = 0;
    r->spared |= 1u << c;
  }
}

/* Whether an Undo waits for its Clear on any track (SEG-311): every Play and
 * every stop is refused until it has it. */
static int tw_undo_held(const le_engine* e) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_track* t = &e->tracks[c];
    if (t->queued_undo > 0 && t->undo_count > 0 &&
        t->undo_stack[t->undo_count - 1].kind == LE_HIST_CLEAR) {
      return 1;
    }
  }
  return 0;
}

static uint32_t tw_word(const tw_rig* r, int c) {
  const le_track_snapshot s = tw_snap(r->e, tw_ch(r, c));
  return (uint32_t)s.state | (uint32_t)s.pending << 4 |
         (uint32_t)s.transport_wait << 8 |
         (uint32_t)(r->e->song_target == tw_ch(r, c)) << 12;
}

static void tw_do(tw_rig* r, const tw_press* p) {
  le_engine* e = r->e;
  const int c = p->ch, ch = tw_ch(r, c);
  if (p->op == TW_FADE_PRESS || p->op == TW_TEMPO) drain(e);
  const uint32_t was = tw_word(r, c);
  const int32_t st = tw_state(e, ch);
  const int ran = tw_runs(r, c);
  /* Whether what a press does can be told from the track before and after:
   * not when a stop may land meanwhile. */
  const int told = !r->unread && e->waits == e->start_waits &&
                   !(tw_sections(e) && !ran && tw_captures(r));
  const int unread = r->unread, may_run = ran || unread;
  r->unread = p->frames == 0;
  if (unread && (p->op == TW_PLAY || p->op == TW_ALIGNED ||
                 p->op == TW_RECORD)) {
    /* A Stop may have landed in this block and this press started the rig
     * again: neither is seen. */
    memset(r->own, 0, sizeof(r->own));
    memset(r->all, 0, sizeof(r->all));
  }
  uint64_t id;
  switch (p->op) {
    case TW_PLAY:
    case TW_ALIGNED: {
      const int32_t rc = p->op == TW_PLAY ? le_engine_play(e, ch)
                                          : le_engine_play_aligned(e, ch);
      CHECK(rc == (tw_undo_held(e) ? LE_ERR_NOT_READY : LE_OK));
      if (rc != LE_OK) break;
      if (may_run) tw_called_off(r, c);
      if (p->frames == 0) break;
      drain(e);
      tw_run(e, 1);
      if (told && st == LE_TRACK_STOPPED && tw_word(r, c) == was) {
        tw_fault(r, "a Play did nothing");
      }
      break;
    }
    case TW_RECORD: {
      int armed = 0; /* another Record, which may win the grid they share */
      for (int o = 0; o < TW_TRACKS; ++o) {
        armed |= o != ch && e->tracks[o].pending_record;
      }
      r->uneven |= armed;
      const int32_t rc = le_engine_record(e, ch);
      if (rc == LE_OK && may_run) tw_called_off(r, c);
      if (rc != LE_OK || p->frames == 0) break;
      drain(e);
      tw_run(e, 1);
      /* A first take may go on to its bar's end. */
      if (told && !armed && st != LE_TRACK_RECORDING && tw_word(r, c) == was) {
        tw_fault(r, "a Record did nothing");
      }
      break;
    }
    case TW_CLEAR:
      (void)le_engine_clear_undoable(e, ch);
      break;
    case TW_UNDO:
      (void)le_engine_undo(e, ch);
      break;
    case TW_FADE_PRESS:
      if (le_engine_toggle_fade(e, ch, 0.02f, &id) == LE_OK &&
          e->wait[ch].fading) {
        tw_called_off(r, c);
      }
      break;
    case TW_TIMING: {
      le_record_timing_settings timing = timing_vector(e);
      if (p->ch == 0) {
        timing.default_timing = p->arg & 1;
      } else {
        timing.track_timing[ch] = (p->arg & 3) - 1 > 1 ? 0 : (p->arg & 3) - 1;
      }
      (void)le_engine_set_record_timing_settings(e, &timing);
      break;
    }
    case TW_TEMPO: {
      const float bpm = (float)(80 + p->arg % 40);
      if (le_engine_restore_tempo(e, bpm, LE_TEMPO_SOURCE_MANUAL) != LE_OK) {
        break;
      }
      drain(e);
      if (load_f32(&e->a_tempo_bpm_bits) != bpm) {
        tw_fault(r, "a tempo restore was not applied");
      }
      break;
    }
    default: {
      const int last = p->op >= TW_LAST_NOW;
      const int when = (p->op - (last ? TW_LAST_NOW : TW_NOW));
      const int32_t rc = le_engine_stop_track_when(e, ch, when, 0.011f, last);
      CHECK(rc == (tw_undo_held(e) ? LE_ERR_NOT_READY : LE_OK));
      if (rc != LE_OK) break;
      const int primary = ran && !unread &&
                          load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SYNC &&
                          load_i32(&e->a_primary_track) == ch;
      if (primary || r->lead == c) {
        if (r->lead < 0) r->spared = 0;
        r->lead = c;
        for (int o = 0; o < TW_TRACKS; ++o) {
          if (tw_runs(r, o) && !(r->spared & (1u << o))) r->all[o] = 1;
        }
      } else if (ran && !unread) {
        r->own[c] = 1;
        for (int o = 0; o < TW_TRACKS; ++o) { /* it lands at once */
          if (last && when == LE_STOP_NOW && st == LE_TRACK_PLAYING &&
              tw_runs(r, o)) {
            r->all[o] = 1;
          }
        }
      }
      break;
    }
  }
  if (p->frames == 0) return;
  drain(e);
  tw_look(r, 0);
  tw_frames(r, p->frames);
}

/* A new rig on [e], whatever the last script left there: making an engine
 * takes far longer than playing one. */
static void tw_rig_open(tw_rig* r, le_engine* e, int32_t mode, int swap) {
  *r = (tw_rig){.e = e, .swap = swap, .lead = -1};
  const int32_t lens[] = {TW_BASE, 2 * TW_BASE,
                          mode == LE_LOOPER_MODE_MULTI ? TW_BASE : TW_BASE / 2,
                          mode == LE_LOOPER_MODE_MULTI ? TW_BASE : 4 * TW_BASE,
                          0};
  static float pcm[4 * TW_BASE];
  CHECK(le_engine_cut_sound(e) == LE_OK);
  for (int c = 0; c < e->track_count; ++c) {
    CHECK(le_engine_clear(e, c) == LE_OK);
  }
  tw_run(e, 200);
  le_engine_drain_events(e);
  le_record_timing_settings timing = timing_vector(e);
  timing.default_timing = 0;
  for (int c = 0; c < LE_MAX_TRACKS; ++c) timing.track_timing[c] = -1;
  CHECK(le_engine_set_record_timing_settings(e, &timing) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 0.0f, LE_TEMPO_SOURCE_NONE) == LE_OK);
  drain(e);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  CHECK(le_engine_crown_primary(e, 0) == LE_OK);
  CHECK(le_engine_set_rhythm_tracks(e, 1 | 8 | 16) == LE_OK);
  drain(e);
  for (int c = 0; c < TW_TRACKS - 1; ++c) {
    const int32_t len =
        mode == LE_LOOPER_MODE_MULTI ? TW_BASE : lens[c];
    for (int i = 0; i < len; ++i) pcm[i] = (float)(c + 1);
    CHECK(le_engine_import_track(e, tw_ch(r, c), pcm, len) == LE_OK);
  }
  const int own = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  CHECK(le_engine_commit_session(e, own ? 0 : TW_BASE, 0) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
}

/* Once the presses end, whatever waited has landed. */
static void tw_rig_close(tw_rig* r) {
  le_engine* e = r->e;
  /* A take ends at 2000 frames at the latest, and a section asked to follow it
   * waits for it to play once. */
  tw_frames(r, 4500);
  for (int c = 0; c < TW_TRACKS; ++c) {
    if (r->own[c] || r->all[c]) tw_fault(r, "a Stop was lost");
    if (e->wait[c].fade_kept) tw_fault(r, "a Fade never came back");
    if (e->transport_held && e->tracks[c].pending_record &&
        e->tracks[c].pending_trigger != 1) {
      tw_fault(r, "a Record waits on a held rig");
    }
  }
  if (e->waits != 0u || e->song_target >= 0) {
    tw_fault(r, "something still waits");
  }
}

static int tw_rising(const le_fade* f) {
  return f->amount != f->target && f->seconds <= LE_FADE_MIN_SECONDS;
}

/* Four things go by channel order, and the two rigs are not compared after
 * one: which of two Records armed for one grid starts, which of two sounding
 * sections a request follows, which of two passes that end together an End of
 * the whole rig follows, and in which of the blocks after a stop a track takes
 * its own Fade back, which shows for 10 ms if it plays again by then. */
static int tw_same(tw_rig* a, const tw_rig* b) {
  for (int c = 0; c < TW_TRACKS && !a->uneven; ++c) {
    const le_fade* x = &a->e->tracks[tw_ch(a, c)].fade;
    const le_fade* y = &b->e->tracks[tw_ch(b, c)].fade;
    a->uneven = tw_runs(a, c) && x->amount != y->amount &&
                (a->settling || tw_rising(x) || tw_rising(y));
  }
  if (a->e->stop_all.w.kind == LE_WAIT_END &&
      b->e->stop_all.w.kind == LE_WAIT_END &&
      tw_ch(a, a->e->stop_all.follow) != tw_ch(b, b->e->stop_all.follow)) {
    a->uneven = 1;
  }
  if (a->uneven) return 1;
  a->settling = 0;
  for (int c = 0; c < TW_TRACKS; ++c) {
    a->settling |= a->e->tracks[tw_ch(a, c)].fade.amount !=
                   b->e->tracks[tw_ch(b, c)].fade.amount;
  }
  for (int c = 0; c < TW_TRACKS; ++c) {
    const int32_t x = tw_ch(a, c), y = tw_ch(b, c);
    if (tw_word(a, c) != tw_word(b, c) ||
        a->e->trk_play_pos[x] != b->e->trk_play_pos[y] ||
        (tw_runs(a, c) &&
         a->e->tracks[x].fade.amount != b->e->tracks[y].fade.amount)) {
      return 0;
    }
  }
  return a->e->clock.position == b->e->clock.position;
}

static void tw_print(const tw_rig* r) {
  for (int c = 0; c < TW_TRACKS; ++c) {
    const le_track_snapshot s = tw_snap(r->e, tw_ch(r, c));
    printf(" %d:%s%s%s@%d~%.3f", c, (const char*[]){"-", "REC", "DUB", "play",
                                               "stop"}[s.state % 5],
           s.pending ? "!" : "",
           (const char*[]){"", "+start", "+end", "+fade"}[s.transport_wait % 4],
           r->e->trk_play_pos[tw_ch(r, c)],
           r->e->tracks[tw_ch(r, c)].fade.amount);
  }
  printf(" | %d %s\n",
         r->e->clock.position, r->fault ? r->fault : "");
}

static int tw_script(le_engine* const* rigs, int32_t mode, uint32_t seed,
                     int show) {
  enum { PRESSES = 24 };
  tw_press script[PRESSES];
  tw_seed = seed;
  for (int i = 0; i < PRESSES; ++i) {
    script[i] = (tw_press){tw_random(TW_OPS), tw_random(TW_TRACKS),
                           tw_random(1 << 16), 0};
    const int gap = tw_random(8);
    script[i].frames = gap == 0 ? 0 : gap < 5 ? 1 + tw_random(40)
                                              : 1 + tw_random(300);
  }
  script[PRESSES - 1].frames = 1;
  tw_rig a, b;
  tw_rig_open(&a, rigs[0], mode, 0);
  tw_rig_open(&b, rigs[1], mode, 1);
  const char* fault = NULL;
  int at = 0;
  for (; at < PRESSES && fault == NULL; ++at) {
    tw_do(&a, &script[at]);
    tw_do(&b, &script[at]);
    if (show) {
      printf("%2d %s %d, %d frames\n", at, tw_op_names[script[at].op],
             script[at].ch, script[at].frames);
      tw_print(&a);
      tw_print(&b);
    }
    fault = a.fault ? a.fault : b.fault;
    if (!fault && script[at].frames > 0 && !tw_same(&a, &b)) {
      fault = "the exchanged tracks differ";
    }
  }
  if (!fault) {
    tw_rig_close(&a);
    tw_rig_close(&b);
    if (show) tw_print(&a), tw_print(&b);
    fault = a.fault ? a.fault : b.fault;
    if (!fault && !tw_same(&a, &b)) fault = "the exchanged tracks differ";
  }
  if (fault) {
    printf("  mode %d seed %u, press %d: %s\n", mode, seed, at, fault);
  }
  return fault == NULL;
}

static void test_track_wait_random(void) {
  printf("test_track_wait_random\n");
  const char* runs = getenv("SEGNO_TRACK_WAIT_RUNS");
  const char* one = getenv("SEGNO_TRACK_WAIT_SEED");
  const char* only = getenv("SEGNO_TRACK_WAIT_MODE");
  const int n = runs ? atoi(runs) : 40;
  le_engine* rigs[2];
  for (int i = 0; i < 2; ++i) {
    rigs[i] = le_engine_create();
    CHECK(le_engine_configure(rigs[i], 48000, 1, 1, 2000) == LE_OK);
  }
  int bad = 0;
  for (int32_t mode = LE_LOOPER_MODE_MULTI; mode <= LE_LOOPER_MODE_FREE;
       ++mode) {
    if (only && atoi(only) != mode) continue;
    if (one) {
      bad += !tw_script(rigs, mode, (uint32_t)atoi(one), 1);
      continue;
    }
    for (int i = 0; i < n && bad < 40; ++i) {
      bad += !tw_script(rigs, mode, (uint32_t)(1 + i), 0);
    }
  }
  CHECK(bad == 0);
  for (int i = 0; i < 2; ++i) le_engine_destroy(rigs[i]);
}

/* What the random presses found, kept apart: an Undo in the block of the Stop
 * that ended its pass starts no new one, a one-frame loop has an end, and a
 * Record armed for the grid of a loop that is cleared does not wait on. */
static void test_track_wait_found(void) {
  printf("test_track_wait_found\n");
  const int32_t lens[] = {TW_BASE, TW_BASE, TW_BASE};
  le_engine* e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tw_run(e, 10);
  CHECK(tw_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 1) == LE_OK);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  tw_run(e, 10);
  for (int c = 0; c < 2; ++c) CHECK(tw_state(e, c) == LE_TRACK_STOPPED);
  le_engine_destroy(e);

  /* An Undo that empties the track an Aligned Play starts, in the block of
   * the stop: the others still start with the loop. */
  e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 3);
  tw_run(e, 45);
  CHECK(le_engine_stop_track_when(e, 2, LE_STOP_NOW, 0, 1) == LE_OK);
  CHECK(le_engine_play_aligned(e, 2) == LE_OK);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  tw_run(e, 10);
  for (int c = 0; c < 2; ++c) {
    CHECK(tw_state(e, c) == LE_TRACK_PLAYING);
    CHECK(e->trk_play_pos[c] == e->clock.position - 1);
  }
  le_engine_destroy(e);

  /* An End of the whole rig follows another track once the one it followed
   * stops, in the last frame of the pass too. */
  for (int ch = 1; ch < 3; ++ch) {
    e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
    tw_run(e, 10);
    CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
    tw_run(e, 89);
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    CHECK(le_engine_play(e, ch) == LE_OK);
    tw_run(e, 2);
    for (int c = 0; c < 3; ++c) {
      CHECK(tw_state(e, c) ==
            (c == ch ? LE_TRACK_PLAYING : LE_TRACK_STOPPED));
    }
    le_engine_destroy(e);
  }

  /* A track's own End and the rig's on one frame: the track was stopped
   * alone, so it stays stopped when the rest start again. */
  e = tw_engine(LE_LOOPER_MODE_SYNC, lens, 3);
  tw_run(e, 10);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_END, 0, 0) == LE_OK);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
  CHECK(le_engine_play(e, 2) == LE_OK);
  tw_run(e, 100);
  CHECK(tw_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(le_engine_stop_track(e, 2) == LE_OK);
  tw_run(e, 10);
  CHECK(le_engine_play(e, 2) == LE_OK);
  tw_run(e, 5);
  CHECK(tw_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(tw_state(e, 0) == LE_TRACK_PLAYING);
  le_engine_destroy(e);

  /* Free: a Stop on a first take that runs on for its seam holds when
   * another track's Record ends the take first. */
  for (int stop = 0; stop < 2; ++stop) {
    e = tw_engine_over(LE_LOOPER_MODE_FREE, lens, 0, TW_BASE);
    CHECK(le_engine_record(e, 0) == LE_OK);
    tw_run(e, 1000);
    CHECK((stop ? le_engine_stop_track_when(e, 0, LE_STOP_NOW, 0, 0)
                : le_engine_record(e, 0)) == LE_OK);
    tw_run(e, 5);
    CHECK(tw_state(e, 0) == LE_TRACK_RECORDING);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tw_run(e, 5);
    CHECK(tw_state(e, 0) == (stop ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
    CHECK(tw_state(e, 1) == LE_TRACK_RECORDING);
    le_engine_destroy(e);
  }

  const int32_t one[] = {1};
  e = tw_engine(LE_LOOPER_MODE_FREE, one, 1);
  tw_run(e, 5);
  CHECK(le_engine_stop_track_when(e, 0, LE_STOP_END, 0, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(tw_state(e, 0) == LE_TRACK_STOPPED);
  le_engine_destroy(e);

  e = tw_engine(LE_LOOPER_MODE_MULTI, lens, 2);
  tw_quantize(e);
  tw_run(e, 10);
  CHECK(le_engine_stop_track_when(e, 1, LE_STOP_NOW, 0, 0) == LE_OK);
  tw_run(e, 5);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tw_run(e, 5);
  CHECK(tw_snap(e, 1).pending);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  tw_run(e, 200);
  CHECK(!tw_snap(e, 1).pending);
  le_engine_destroy(e);
}

static void run_track_wait_tests(void) {
  test_track_wait_random();
  test_track_wait_found();
  test_track_stop_outlives_capture();
  test_track_stop_primary_capture();
  test_track_stop_last();
  test_track_stop_all_at_landing();
  test_track_wait_runs_the_loop();
  test_track_stop_band_follows();
  test_track_stop_alone_kept();
  test_track_start_after_fade();
  test_track_start_aligned();
  test_track_start_aligned_transforms();
  test_track_start_called_off();
  test_track_start_keeps_the_clock();
  test_track_start_aligned_held();
  test_track_start_just_late();
  test_track_start_rec_stop();
  test_track_stop_end();
  test_track_stop_fade();
  test_track_stop_fade_all();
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
