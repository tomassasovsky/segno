/* Bounce with Clear sources (#1202, Part 4b): the result takes over from its
 * sources on one frame, and one Undo or Redo moves them all together. Included
 * by test_engine_core.c after test_engine_bounce.h (shares its helpers). */

#define BG_A 2048
#define BG_C 4096

static float bg_a(int64_t i) { return 0.1f + 0.0001f * (float)(i % BG_A); }
static float bg_c(int64_t i) { return 0.4f - 0.00005f * (float)(i % BG_C); }
static float bg_d(int64_t i) { return (i % BG_A) < BG_A / 2 ? 0.2f : -0.1f; }

/* A Sync rig: A on track 0 (one loop), C on track 1 (two), loops long enough
 * for the play fades (#1400). */
static le_engine* bg_fixture(void) {
  static float a[BG_A], c[BG_C];
  le_engine* e = rr_engine();
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  for (int i = 0; i < BG_A; ++i) a[i] = bg_a(i);
  for (int i = 0; i < BG_C; ++i) c[i] = bg_c(i);
  CHECK(le_engine_import_track(e, 0, a, BG_A) == LE_OK);
  CHECK(le_engine_import_track(e, 1, c, BG_C) == LE_OK);
  CHECK(le_engine_commit_session(e, BG_A, 0) == LE_OK);
  drain(e);
  return e;
}

/* `ref` receives one 4096-frame cycle of the rig as it plays now, its fades
 * over. The next frame out of the engine is ref[0]'s place again. */
static void bg_reference(le_engine* e, float* ref) {
  rr_pump(e, NULL, BG_C, 64);
  rr_pump(e, ref, BG_C, 64);
}

/* Pumps `frames` and holds them against the cycle `ref` from *at on. */
static void bg_carries_on(le_engine* e, const float* ref, int* at, int frames,
                          float tolerance, const char* what) {
  static float out[2 * 4 * BG_C];
  rr_pump(e, out, frames, 64);
  int bad = 0, first = -1;
  for (int f = 0; f < frames; ++f) {
    for (int c = 0; c < 2; ++c) {
      const float want = ref[2 * ((*at + f) % BG_C) + c];
      if (fabsf(out[2 * f + c] - want) > tolerance && bad++ == 0) first = f;
    }
  }
  if (bad) {
    printf("  %s: %d samples differ, first at %d: %f, want %f\n", what, bad,
           first, out[2 * first], ref[2 * ((*at + first) % BG_C)]);
  }
  CHECK(bad == 0);
  *at = (*at + frames) % BG_C;
}

static uint32_t bg_render(le_engine* e, uint32_t mask, int32_t tails) {
  le_render_request q = rr_request(mask, tails);
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  return id;
}

/* Admits a Bounce with Clear sources into `dest`, on two lanes. */
static int32_t bg_post(le_engine* e, uint32_t job, int32_t dest,
                       uint64_t* receipt) {
  const le_mix_settings two = bb_lanes(dest, 2);
  const le_bounce_request q = {job, dest, 0, &two, NULL, 0, NULL};
  return le_engine_bounce(e, &q, receipt);
}

static int32_t bg_result(le_engine* e, uint64_t receipt) {
  le_engine_drain_events(e);
  int32_t result = LE_ERR_INVALID;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  return result;
}

static int32_t bg_bounce(le_engine* e, uint32_t job, int32_t dest) {
  uint64_t receipt = 0;
  const int32_t rc = bg_post(e, job, dest, &receipt);
  if (rc != LE_OK) return rc;
  drain(e);
  return bg_result(e, receipt);
}

static void bg_state(le_engine* e, int32_t ch, int32_t state, int32_t len,
                     int32_t undo, int32_t redo) {
  le_track_snapshot s;
  le_engine_get_track(e, ch, &s);
  if (s.state != state || s.length_frames != len || s.undo_depth != undo ||
      s.redo_depth != redo) {
    printf("  track %d: state %d len %d undo %d redo %d, want %d %d %d %d\n",
           ch, s.state, s.length_frames, s.undo_depth, s.redo_depth, state,
           len, undo, redo);
  }
  CHECK(s.state == state && s.length_frames == len);
  CHECK(s.undo_depth == undo && s.redo_depth == redo);
}

/* A and C hold the takes the fixture gave them. */
static void bg_takes_intact(le_engine* e) {
  const float* a = bb_live(e, 0, 0);
  const float* c = bb_live(e, 1, 0);
  int bad = 0;
  for (int i = 0; i < BG_A; ++i) bad += a[i] != bg_a(i);
  for (int i = 0; i < BG_C; ++i) bad += c[i] != bg_c(i);
  CHECK(bad == 0);
}

/* Every take of the rig, playing, into an empty track: the sound carries on
 * sample for sample through the Bounce, its Undo and its Redo, and the loop
 * and its count never restart. */
static void test_bounce_clear_carries_on(void) {
  printf("test_bounce_clear_carries_on\n");
  static float ref[2 * BG_C];
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  bg_reference(e, ref);
  int at = 0;
  bg_carries_on(e, ref, &at, 1000, 1e-6f, "sources");
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_WRAP);
  bg_carries_on(e, ref, &at, 777, 1e-6f, "rendered");
  const uint64_t laps = e->loop_iteration;
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  bg_carries_on(e, ref, &at, 1500, 1e-5f, "bounced");
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 1, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 2, LE_TRACK_PLAYING, BG_C, 1, 0);
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  CHECK(s.master_length_frames == BG_A);
  CHECK(e->loop_iteration == laps + 1);
  bg_carries_on(e, ref, &at, BG_C, 1e-5f, "bounced lap");

  le_bounce_recover_request u = {2, 0, NULL, NULL, 0, NULL};
  CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
  bg_carries_on(e, ref, &at, 1500, 1e-5f, "undone");
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, 0, 1);
  bg_state(e, 1, LE_TRACK_PLAYING, BG_C, 0, 1);
  bg_state(e, 2, LE_TRACK_EMPTY, 0, 0, 1);
  bg_takes_intact(e);
  bg_carries_on(e, ref, &at, BG_C, 1e-5f, "undone lap");

  u.redo = 1;
  CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
  bg_carries_on(e, ref, &at, BG_C + 300, 1e-5f, "redone");
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 1, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 2, LE_TRACK_PLAYING, BG_C, 1, 0);
  le_engine_get_snapshot(e, &s);
  CHECK(s.master_length_frames == BG_A);
  /* And back once more: the pair is symmetric. */
  u.redo = 0;
  CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
  bg_carries_on(e, ref, &at, BG_C, 1e-5f, "undone again");
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_takes_intact(e);
  le_engine_destroy(e);
}

/* Onto one of its own sources, playing with a chain: the result goes in at
 * once (no wait for the chain's tail, which would be a gap), and Undo brings
 * back both takes. */
static void test_bounce_clear_onto_a_source(void) {
  printf("test_bounce_clear_onto_a_source\n");
  static float ref[2 * BG_C];
  le_engine* e = bg_fixture();
  CHECK(le_engine_set_lane_fx_count(e, 1, 0, 1, 0) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 1, 0, 0, LE_FX_DRIVE) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  drain(e);
  rr_pump(e, NULL, 4 * BG_C, 64); /* the Drive settles */
  bg_reference(e, ref);
  int at = 0;
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_WRAP);
  bg_carries_on(e, ref, &at, 700, 1e-4f, "rendered");
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 1, &receipt) == LE_OK);
  rr_pump(e, NULL, 64, 64);
  at += 64;
  CHECK(e->tracks[1].bounce_parked == NULL);
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 1, LE_TRACK_PLAYING, BG_C, 1, 0);
  bg_carries_on(e, ref, &at, BG_C, 2e-3f, "bounced");
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, 0, 1);
  bg_state(e, 1, LE_TRACK_PLAYING, BG_C, 0, 1);
  bg_takes_intact(e);
  le_engine_destroy(e);
}

/* The result starts only where a source was heard: not over stopped ones,
 * and not over ones the pedal's Stop muted while they play on. */
static void test_bounce_clear_start_rule(void) {
  printf("test_bounce_clear_start_rule\n");
  for (int how = 0; how < 4; ++how) {
    le_engine* e = bg_fixture();
    if (how > 0) {
      CHECK(le_engine_play(e, 0) == LE_OK);
      CHECK(le_engine_play(e, 1) == LE_OK);
      drain(e);
    }
    if (how == 1 || how == 2) {
      CHECK(le_engine_set_track_mute(e, 0, 1) == LE_OK);
    }
    if (how == 2) CHECK(le_engine_set_track_mute(e, 1, 1) == LE_OK);
    rr_pump(e, NULL, BG_C, 64);
    const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
    CHECK(bg_bounce(e, job, how == 3 ? 0 : 2) == LE_OK);
    const int32_t dest = how == 3 ? 0 : 2;
    const int plays = how == 1 || how == 3;
    bg_state(e, dest, plays ? LE_TRACK_PLAYING : LE_TRACK_STOPPED, BG_C, 1, 0);
    float out[2 * 1024];
    rr_pump(e, out, 1024, 64);
    CHECK((rr_energy(out, 0, 1024) > 0.0f) == plays);
    /* Undo brings each source back as it was, its mute with it. */
    CHECK(bb_recover(e, dest, 0, NULL, 0, NULL) == LE_OK);
    const int32_t was = how > 0 ? LE_TRACK_PLAYING : LE_TRACK_STOPPED;
    bg_state(e, 0, was, BG_A, 0, 1);
    bg_state(e, 1, was, BG_C, 0, 1);
    le_track_snapshot s;
    le_engine_get_track(e, 0, &s);
    CHECK(s.muted == (how == 1 || how == 2));
    le_engine_get_track(e, 1, &s);
    CHECK(s.muted == (how == 2));
    bg_takes_intact(e);
    le_engine_destroy(e);
  }
}

/* A track bounced onto itself keeps playing: it is its only source. */
static void test_bounce_clear_single_source_onto_itself(void) {
  printf("test_bounce_clear_single_source_onto_itself\n");
  static float ref[2 * BG_C];
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  bg_reference(e, ref);
  int at = 0;
  const uint32_t job = bg_render(e, 0x1, LE_RENDER_CUT);
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 0, &receipt) == LE_OK);
  bg_carries_on(e, ref, &at, BG_C, 1e-5f, "bounced");
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, 1, 0);
  bg_state(e, 1, LE_TRACK_PLAYING, BG_C, 0, 0);
  le_engine_destroy(e);
}

/* The echo of an impulse near the loop's end sounds in the next lap. Wrap put
 * it in the result, so the source's own is cut and it sounds once. Cut left it
 * out, so the source's drains over the result's first lap and is not in the
 * second. */
static void test_bounce_clear_tails(void) {
  printf("test_bounce_clear_tails\n");
  static float ref[2 * 6000], lap[2 * 6000];
  for (int cut = 0; cut < 2; ++cut) {
    le_engine* e = rr_delay_fixture(0);
    CHECK(le_engine_play(e, 0) == LE_OK);
    rr_pump(e, NULL, 5 * 6000, 60);
    rr_pump(e, ref, 6000, 60);
    const float echo = rr_energy(ref, 1300, 1500);
    CHECK(echo > 0.01f);
    const uint32_t job =
        bg_render(e, 0x1, cut ? LE_RENDER_CUT : LE_RENDER_WRAP);
    rr_pump(e, NULL, 5400, 60); /* past the impulse, its echo still to come */
    uint64_t receipt = 0;
    CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
    rr_pump(e, NULL, 600, 60);
    CHECK(bg_result(e, receipt) == LE_OK);
    bg_state(e, 2, LE_TRACK_PLAYING, 6000, 1, 0);
    rr_pump(e, lap, 6000, 60);
    const float first = rr_energy(lap, 1300, 1500);
    CHECK(fabsf(first - echo) < 0.1f * echo); /* once, never doubled */
    rr_pump(e, lap, 6000, 60);
    const float second = rr_energy(lap, 1300, 1500);
    if (cut) {
      CHECK(second < 0.5f * echo);
    } else {
      CHECK(fabsf(second - echo) < 0.1f * echo);
    }
    le_engine_destroy(e);
  }
}

/* The group's steps move only together: plain Undo and Redo refuse on every
 * member, and each member names the group. */
static void test_bounce_clear_members_never_split(void) {
  printf("test_bounce_clear_members_never_split\n");
  le_engine* e = bg_fixture();
  uint64_t rq = 0;
  CHECK(le_engine_toggle_reverse(e, 1, &rq) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  le_bounce_group g;
  CHECK(le_engine_bounce_group(e, 0, 0, &g) == LE_ERR_INVALID);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  for (int32_t c = 0; c < 3; ++c) {
    CHECK(le_engine_undo(e, c) == LE_ERR_INVALID);
    CHECK(le_engine_bounce_group(e, c, 0, &g) == LE_OK);
    CHECK(g.destination == 2 && g.source_mask == 0x3 && g.whole == 1);
    CHECK(le_engine_bounce_group(e, c, 1, &g) == LE_ERR_INVALID);
  }
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  CHECK(s.reversed == 1 && s.multiple == 2);
  for (int32_t c = 0; c < 3; ++c) {
    CHECK(le_engine_redo(e, c) == LE_ERR_INVALID);
    CHECK(le_engine_bounce_group(e, c, 1, &g) == LE_OK);
    CHECK(g.destination == 2 && g.source_mask == 0x3 && g.whole == 1);
  }
  /* Keep sources names no source. */
  const uint32_t again = bg_render(e, 0x3, LE_RENDER_CUT);
  const le_mix_settings two = bb_lanes(3, 2);
  CHECK(bb_bounce(e, again, 3, &two) == LE_OK);
  CHECK(le_engine_bounce_group(e, 3, 0, &g) == LE_OK);
  CHECK(g.destination == 3 && g.source_mask == 0 && g.whole == 1);
  le_engine_destroy(e);
}

/* A newer edit on any member comes first: the group refuses, changes nothing,
 * and moves again once that edit is undone. */
static void test_bounce_clear_newer_edit_first(void) {
  printf("test_bounce_clear_newer_edit_first\n");
  le_engine* e = bg_fixture();
  uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  /* A second Bounce, of the result into the track A was cleared from. */
  job = bg_render(e, 0x4, LE_RENDER_CUT);
  const le_mix_settings two = bb_lanes(0, 2);
  CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
  le_bounce_group g;
  CHECK(le_engine_bounce_group(e, 2, 0, &g) == LE_OK);
  CHECK(g.destination == 2 && g.whole == 0);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_ERR_TRACKS_CHANGED);
  bg_state(e, 1, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 2, LE_TRACK_STOPPED, BG_C, 1, 0);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_state(e, 0, LE_TRACK_STOPPED, BG_A, 0, 2);
  bg_state(e, 1, LE_TRACK_STOPPED, BG_C, 0, 1);
  bg_takes_intact(e);
  /* An edit on the destination: its Clear. */
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 2) == LE_OK);
  drain(e);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_ERR_TRACKS_CHANGED);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  drain(e);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_takes_intact(e);
  le_engine_destroy(e);
}

/* A new edit after an Undo retires the group's Redo on every member, never on
 * one alone. */
static void test_bounce_clear_stale_redo_retires(void) {
  printf("test_bounce_clear_stale_redo_retires\n");
  for (int on = 0; on < 2; ++on) { /* the edit: on a source, on the result */
    le_engine* e = bg_fixture();
    const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
    CHECK(bg_bounce(e, job, 2) == LE_OK);
    CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
    bg_state(e, 0, LE_TRACK_STOPPED, BG_A, 0, 1);
    if (on == 0) {
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      drain(e);
    } else {
      const uint32_t keep = bg_render(e, 0x1, LE_RENDER_CUT);
      const le_mix_settings two = bb_lanes(2, 2);
      CHECK(bb_bounce(e, keep, 2, &two) == LE_OK);
    }
    le_engine_drain_events(e);
    for (int32_t c = 0; c < 3; ++c) {
      le_track_snapshot s;
      le_engine_get_track(e, c, &s);
      CHECK(s.redo_depth == 0);
    }
    CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_ERR_INVALID);
    /* The edit itself still undoes, and no take went with the Redo. */
    CHECK((on == 0 ? le_engine_undo(e, 0) : bb_recover(e, 2, 0, NULL, 0, NULL)) ==
          LE_OK);
    drain(e);
    bg_takes_intact(e);
    le_engine_destroy(e);
  }
}

/* A new take over a cleared source ends the group. That take replaces the
 * source's, as over any cleared track; every other source and the destination
 * can still be taken back, each by itself. */
static void test_bounce_clear_new_take_frees_the_rest(void) {
  printf("test_bounce_clear_new_take_frees_the_rest\n");
  le_engine* e = bg_fixture();
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.5f, 3 * BG_A);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 2 * BG_C);
  le_engine_drain_events(e);
  le_bounce_group g;
  CHECK(le_engine_bounce_group(e, 1, 0, &g) == LE_ERR_INVALID);
  CHECK(le_engine_bounce_group(e, 2, 0, &g) == LE_OK);
  CHECK(g.destination == 2 && g.source_mask == 0 && g.whole == 1);
  CHECK(le_engine_undo(e, 1) == LE_OK); /* C, by an ordinary Undo */
  drain(e);
  le_engine_drain_events(e);
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  CHECK(s.length_frames == BG_C && s.multiple == 2);
  const float* c = bb_live(e, 1, 0);
  int bad = 0;
  for (int i = 0; i < BG_C; ++i) bad += c[i] != bg_c(i);
  CHECK(bad == 0);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* A source that is busy, or has no room to file its Clear, refuses the whole
 * Bounce; so does the callback, and no track changes either way. */
static void test_bounce_clear_refuses_whole(void) {
  printf("test_bounce_clear_refuses_whole\n");
  le_engine* e = bg_fixture();
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  uint64_t receipt = 0;
  e->tracks[1].undo_count = LE_POOL_SLOTS;
  CHECK(bg_post(e, job, 2, &receipt) == LE_ERR_NOT_READY);
  e->tracks[1].undo_count = 0;
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  drain(e);
  e->armed[1] = 1;
  CHECK(bg_post(e, job, 2, &receipt) == LE_ERR_NOT_READY);
  e->armed[1] = 0;
  CHECK(e->tracks[0].bounce_inflight == NULL);
  CHECK(e->tracks[2].bounce_inflight == NULL);
  /* The callback finds a source still being written. */
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_ERR_NOT_READY);
  CHECK(le_engine_clear_undoable(e, 1) == LE_ERR_NOT_READY);
  CHECK(le_engine_undo(e, 1) == LE_ERR_NOT_READY);
  atomic_store(&e->tracks[1].a_layer_in_flight, 1);
  drain(e);
  atomic_store(&e->tracks[1].a_layer_in_flight, 0);
  CHECK(bg_result(e, receipt) == LE_ERR_NOT_READY);
  bg_state(e, 0, LE_TRACK_STOPPED, BG_A, 0, 0);
  bg_state(e, 1, LE_TRACK_STOPPED, BG_C, 0, 0);
  bg_state(e, 2, LE_TRACK_EMPTY, 0, 0, 0);
  bg_takes_intact(e);
  for (int32_t c = 0; c < 3; ++c) {
    le_track* t = &e->tracks[c];
    CHECK(t->bounce_inflight == NULL);
    CHECK(t->state_cmds_posted == atomic_load(&t->a_state_acks));
    CHECK(t->dub_generation == t->dub_gen_audio);
  }
  /* The same render still goes in. */
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(e->tracks[0].dub_generation == e->tracks[0].dub_gen_audio);
  le_engine_destroy(e);
}

/* A device lost between the request and the callback leaves the rig as it
 * was, for the Bounce, its Undo and its Redo. */
static void test_bounce_clear_interrupted(void) {
  printf("test_bounce_clear_interrupted\n");
  for (int step = 0; step < 3; ++step) {
    le_engine* e = bg_fixture();
    const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
    if (step > 0) CHECK(bg_bounce(e, job, 2) == LE_OK);
    if (step > 1) CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
    uint64_t receipt = 0;
    if (step == 0) {
      CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
    } else {
      le_bounce_recover_request r = {2, step - 1, NULL, NULL, 0, NULL};
      CHECK(le_engine_bounce_recover(e, &r, &receipt) == LE_OK);
    }
    int32_t outcome = -99, mask = -99;
    CHECK(le_engine_reopen_configured(e, RR_SR, 1, 2, 0, &outcome, &mask) ==
          LE_OK);
    CHECK(outcome == LE_REOPEN_RETAINED && mask == 0);
    drain(e);
    le_engine_drain_events(e);
    if (step == 1) {
      bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
      bg_state(e, 2, LE_TRACK_STOPPED, BG_C, 1, 0);
      CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
    }
    le_track_snapshot s;
    for (int32_t c = 0; c < 2; ++c) {
      le_engine_get_track(e, c, &s);
      CHECK(s.state == LE_TRACK_STOPPED);
      CHECK(s.length_frames == (c == 0 ? BG_A : BG_C));
    }
    bg_takes_intact(e);
    if (step == 2) CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
    le_engine_destroy(e);
  }
}

/* A chosen length the loop cannot hold moves the loop with the result; Undo
 * gives the rig its old loop back with the takes, Redo the new one. */
static void test_bounce_clear_moves_the_loop(void) {
  printf("test_bounce_clear_moves_the_loop\n");
  static float a[7000];
  for (int i = 0; i < 7000; ++i) a[i] = 0.25f;
  le_engine* e = rr_engine();
  CHECK(le_engine_import_track(e, 0, a, 7000) == LE_OK);
  CHECK(le_engine_import_track(e, 1, a, 7000) == LE_OK);
  CHECK(le_engine_commit_session(e, 7000, 0) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  le_render_request q = rr_request(0x3, LE_RENDER_CUT);
  q.length_bars = 1; /* 96,000 frames */
  uint32_t job = 0;
  CHECK(le_engine_render_begin(e, &q, &job) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, job, &result) == LE_RENDER_DONE);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  le_snapshot s;
  for (int k = 0; k < 2; ++k) {
    le_engine_get_snapshot(e, &s);
    CHECK(s.master_length_frames == 96000);
    bg_state(e, 2, LE_TRACK_STOPPED, 96000, 1, 0);
    CHECK(s.tracks[2].multiple == 1);
    CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
    le_engine_get_snapshot(e, &s);
    CHECK(s.master_length_frames == 7000);
    for (int32_t c = 0; c < 2; ++c) {
      bg_state(e, c, LE_TRACK_STOPPED, 7000, 0, 1);
      CHECK(s.tracks[c].multiple == 1);
      CHECK(s.tracks[c].head_rate_milli == 1000);
    }
    CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  }
  le_engine_destroy(e);
}

/* Over a playing track that is no source, with an echo on it: the old take's
 * tail drains first, the sources play on through the wait, and the result
 * takes over from them. */
static void test_bounce_clear_waits_beside_playing_sources(void) {
  printf("test_bounce_clear_waits_beside_playing_sources\n");
  static float ref[2 * BG_C], d[BG_A];
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  bg_reference(e, ref);
  int at = 0;
  const uint32_t made = bg_render(e, 0x1, LE_RENDER_CUT);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, made, 2, &two) == LE_OK);
  for (int i = 0; i < BG_A; ++i) d[i] = bg_d(i);
  CHECK(le_engine_set_lane_fx(e, 2, 0, 0, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 2, 0, 1, 1) == LE_OK);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  memcpy(e->tracks[2].lanes[0].pool[atomic_load(&e->tracks[2].lanes[0].a_live)],
         d, sizeof(d));
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  rr_pump(e, NULL, 4096, 64);
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  rr_pump(e, NULL, 1024, 64);
  at += 1024;
  CHECK(e->tracks[2].bounce_parked != NULL);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, 0, 0);
  int waited = 0;
  while (e->tracks[2].bounce_parked != NULL && waited < 9 * RR_SR) {
    rr_pump(e, NULL, 64, 64);
    waited += 64;
  }
  at = (at + waited) % BG_C;
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
  bg_state(e, 2, LE_TRACK_PLAYING, BG_C, 2, 0);
  bg_carries_on(e, ref, &at, BG_C, 1e-5f, "bounced");
  /* Undo brings the replaced take back beside its sources, playing. */
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, 0, 1);
  bg_state(e, 1, LE_TRACK_PLAYING, BG_C, 0, 1);
  bg_state(e, 2, LE_TRACK_PLAYING, BG_A, 1, 1);
  bg_takes_intact(e);
  le_engine_destroy(e);
}

/* Free: each take runs its own clock. The result starts on its own, and Undo
 * gives every take its own length back. */
static void test_bounce_clear_in_free(void) {
  printf("test_bounce_clear_in_free\n");
  le_engine* e = rr_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  rr_pump(e, NULL, 37, 5);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  bg_state(e, 2, LE_TRACK_PLAYING, 48, 1, 0);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_state(e, 0, LE_TRACK_PLAYING, 16, 0, 1);
  bg_state(e, 1, LE_TRACK_PLAYING, 24, 0, 1);
  bg_state(e, 2, LE_TRACK_EMPTY, 0, 0, 1);
  const float* b = bb_live(e, 1, 0);
  for (int i = 0; i < 24; ++i) CHECK(b[i] == rr_b(i));
  /* Based modes hold neither: a switch to Sync refuses the Undo of a group
   * whose takes would not fit, and the switch back allows it again. */
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_ERR_MODE_MISMATCH);
  bg_state(e, 2, LE_TRACK_STOPPED, 48, 1, 0); /* the switch stops it */
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_state(e, 1, LE_TRACK_PLAYING, 24, 0, 1);
  le_engine_destroy(e);
}

/* Takes from two tempos, one bar each: the group's Undo gives each its own
 * reading speed back, also after a tempo change made since. */
static void test_bounce_clear_keeps_each_tempo(void) {
  printf("test_bounce_clear_keeps_each_tempo\n");
  le_engine* e = tf_two_tempos();
  const le_snapshot was = tf_snap(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(tf_snap(e).tracks[2].state == LE_TRACK_PLAYING);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  for (int32_t c = 0; c < 2; ++c) {
    bt_check_track(e, c, was.tracks[c].length_frames, 1,
                   was.tracks[c].head_rate_milli);
  }
  tf_check_in_time(e, 2);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  bt_tempo(e, 120.0f);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN, 1, 1000);
  bt_check_track(e, 1, TF_LEN90, 1, 1333);
  le_engine_destroy(e);
}

/* A source's layers come back under its take, and still undo one by one. */
static void test_bounce_clear_keeps_layers(void) {
  printf("test_bounce_clear_keeps_layers\n");
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  bb_pump_const(e, 0.0f, 16);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.25f, BG_A);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int k = 0; k < 64; ++k) {
    bb_pump_const(e, 0.0f, BG_A);
    le_engine_drain_events(e);
    if (!atomic_load(&e->tracks[0].a_layer_in_flight)) break;
  }
  const int depth = e->tracks[0].undo_count;
  CHECK(depth >= 1);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
  CHECK(e->tracks[0].undo_count == depth + 1);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, depth, 1);
  for (int k = 0; k < depth; ++k) CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  bg_takes_intact(e);
  le_engine_destroy(e);
}

/* During a performance capture the cleared source's take is named again on
 * the frame Undo brings it back. */
static void test_bounce_clear_keeps_provenance(void) {
  printf("test_bounce_clear_keeps_provenance\n");
  le_engine* e = history_fixture();
  const char* dir = render_test_dir("bounce-group-provenance");
  (void)history_arm_image(e, dir);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  static float live[4096];
  int at = history_process(e, live, 0, 37, 16);
  const le_render_request q = rr_request(0x1, LE_RENDER_CUT);
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  at = history_process(e, live, at, 16, 16);
  int32_t result = LE_ERR_INVALID;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  uint64_t receipt = 0;
  CHECK(bg_post(e, id, 1, &receipt) == LE_OK);
  at = history_process(e, live, at, 64, 16);
  CHECK(bg_result(e, receipt) == LE_OK);
  CHECK(e->tracks[0].undo_count > 0);
  const int32_t slot = e->tracks[0].undo_stack[e->tracks[0].undo_count - 1].slot;
  const le_bounce_recover_request u = {1, 0, NULL, NULL, 0, NULL};
  CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
  /* Admission staged it, before the callback brings it back. */
  const uint32_t image = atomic_load(&e->perf.slot_image[0][slot]);
  CHECK(image != 0);
  const int back = at;
  at = history_process(e, live, at, 64, 16);
  CHECK(bg_result(e, receipt) == LE_OK);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_perf_log_entry facts[16];
  const int n = history_source_facts(dir, 0, facts, 16);
  int named = 0;
  for (int i = 0; i < n; ++i) {
    if (facts[i].frame < (uint64_t)back) continue;
    CHECK(facts[i].cmd.restore_log.image_id != 0);
    named += facts[i].cmd.code == LE_PLOG_SOURCE_APPLIED &&
             facts[i].cmd.restore_log.image_id == image &&
             facts[i].frame == (uint64_t)back;
  }
  CHECK(named == 1);
  le_engine_destroy(e);
}

/* A soloed source passes its solo to the result, which would else be silenced
 * by a track with nothing on it; Undo and Redo move it with the takes. A
 * source another track's solo silences was not heard, so it starts nothing. */
static void test_bounce_clear_moves_the_solo(void) {
  printf("test_bounce_clear_moves_the_solo\n");
  static float ref[2 * BG_C];
  le_engine* e = bg_fixture();
  CHECK(le_engine_set_track_solo(e, 0, 1) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  bg_reference(e, ref);
  int at = 0;
  const uint32_t job = bg_render(e, 0x1, LE_RENDER_CUT);
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  bg_carries_on(e, ref, &at, 3000, 1e-5f, "bounced");
  CHECK(bg_result(e, receipt) == LE_OK);
  le_bounce_recover_request u = {2, 0, NULL, NULL, 0, NULL};
  for (int redo = 0; redo < 2; ++redo) {
    CHECK(atomic_load(&e->tracks[0].a_solo) == 0);
    CHECK(atomic_load(&e->tracks[2].a_solo) == 1);
    u.redo = 0;
    CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
    bg_carries_on(e, ref, &at, 3000, 1e-5f, "undone");
    CHECK(bg_result(e, receipt) == LE_OK);
    CHECK(atomic_load(&e->tracks[0].a_solo) == 1);
    CHECK(atomic_load(&e->tracks[2].a_solo) == 0);
    u.redo = 1;
    CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
    bg_carries_on(e, ref, &at, 3000, 1e-5f, "redone");
    CHECK(bg_result(e, receipt) == LE_OK);
  }
  u.redo = 0;
  CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
  drain(e);
  const uint32_t unheard = bg_render(e, 0x2, LE_RENDER_CUT);
  CHECK(bg_bounce(e, unheard, 2) == LE_OK);
  bg_state(e, 2, LE_TRACK_STOPPED, BG_C, 1, 0);
  CHECK(atomic_load(&e->tracks[0].a_solo) == 1);
  le_engine_destroy(e);
}

/* A take turned around in mid-loop comes back where it sat against the rest,
 * and so does one the destination held. (The host restores the destination's
 * pans, so the left channel is what compares there.) */
static void test_bounce_clear_keeps_the_head(void) {
  printf("test_bounce_clear_keeps_the_head\n");
  static float ref[2 * BG_C];
  for (int dest = 1; dest < 3; ++dest) {
    le_engine* e = bg_fixture();
    CHECK(le_engine_play(e, 0) == LE_OK);
    CHECK(le_engine_play(e, 1) == LE_OK);
    rr_pump(e, NULL, 1333, 31);
    uint64_t rq = 0;
    CHECK(le_engine_toggle_reverse(e, 1, &rq) == LE_OK);
    bg_reference(e, ref);
    CHECK(e->tracks[1].head.origin != 0.0);
    int at = 0;
    const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
    uint64_t receipt = 0;
    CHECK(bg_post(e, job, dest, &receipt) == LE_OK);
    bg_carries_on(e, ref, &at, 1500, 1e-5f, "bounced");
    CHECK(bg_result(e, receipt) == LE_OK);
    const le_bounce_recover_request u = {dest, 0, NULL, NULL, 0, NULL};
    CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_OK);
    static float out[2 * BG_C];
    rr_pump(e, out, BG_C, 64);
    int bad = 0;
    for (int f = 0; f < BG_C; ++f) {
      bad += fabsf(out[2 * f] - ref[2 * ((at + f) % BG_C)]) > 1e-5f;
    }
    CHECK(bad == 0);
    CHECK(bg_result(e, receipt) == LE_OK);
    le_engine_destroy(e);
  }
}

/* The loop a Bounce moved is not given back in Free, which has none: every
 * take runs its own clock, and a switch back to Multi finds them as they
 * were. */
static void test_bounce_clear_moved_loop_undone_in_free(void) {
  printf("test_bounce_clear_moved_loop_undone_in_free\n");
  static float a[7000];
  for (int i = 0; i < 7000; ++i) a[i] = 0.25f;
  le_engine* e = rr_engine();
  CHECK(le_engine_import_track(e, 0, a, 7000) == LE_OK);
  CHECK(le_engine_import_track(e, 1, a, 7000) == LE_OK);
  CHECK(le_engine_commit_session(e, 7000, 0) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  le_render_request q = rr_request(0x3, LE_RENDER_CUT);
  q.length_bars = 1;
  uint32_t job = 0;
  CHECK(le_engine_render_begin(e, &q, &job) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, job, &result) == LE_RENDER_DONE);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(e->clock.length == 0);
  CHECK(atomic_load(&e->a_master_len) == 0);
  for (int32_t c = 0; c < 2; ++c) {
    bg_state(e, c, LE_TRACK_STOPPED, 7000, 0, 1);
    CHECK(e->tracks[c].free_clock.length == 7000);
  }
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  drain(e);
  for (int32_t c = 0; c < 2; ++c) {
    bg_state(e, c, LE_TRACK_STOPPED, 7000, 0, 1);
    CHECK(atomic_load(&e->tracks[c].a_multiple) == 1);
  }
  le_engine_destroy(e);
}

/* In Free every take starts from its own top, so what comes in fades in. */
static void test_bounce_clear_in_free_fades_in(void) {
  printf("test_bounce_clear_in_free_fades_in\n");
  static float dc[8000];
  for (int i = 0; i < 8000; ++i) dc[i] = 0.5f;
  le_engine* e = rr_engine();
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  CHECK(le_engine_import_track(e, 0, dc, 8000) == LE_OK);
  CHECK(le_engine_commit_session(e, 0, 0) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  rr_pump(e, NULL, 3000, 64);
  const uint32_t job = bg_render(e, 0x1, LE_RENDER_CUT);
  float out[2 * 1024];
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  for (int undo = 0; undo < 2; ++undo) {
    if (undo) CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
    rr_pump(e, out, 1024, 64);
    CHECK(fabsf(out[0]) < 0.05f);
    CHECK(fabsf(out[2 * 1000]) > 0.2f);
    for (int f = 1; f < 1024; ++f) {
      CHECK(fabsf(out[2 * f] - out[2 * f - 2]) < 0.01f);
    }
  }
  le_engine_destroy(e);
}

/* What the host reads: a source a Bounce cleared offers no plain Undo or
 * Redo, until its group has ended. */
static void test_bounce_clear_offers_no_plain_restore(void) {
  printf("test_bounce_clear_offers_no_plain_restore\n");
  le_engine* e = bg_fixture();
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  le_track_snapshot s;
  for (int32_t c = 0; c < 2; ++c) {
    CHECK(le_engine_undo_restores_clear(e, c) == 0);
    le_engine_get_track(e, c, &s);
    CHECK(s.clear_restore == 0);
  }
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_redo_reclears(e, 0) == 0);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.5f, 3 * BG_A);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 2 * BG_C);
  CHECK(le_engine_undo_restores_clear(e, 1) == 1);
  le_engine_get_track(e, 1, &s);
  CHECK(s.clear_restore == 1);
  le_engine_destroy(e);
}

/* While the Bounce waits for the destination's echo its sources play on, and
 * a quantized Record still waits for the grid. */
static void test_bounce_clear_waiting_counts_as_playing(void) {
  printf("test_bounce_clear_waiting_counts_as_playing\n");
  le_engine* e = bg_fixture();
  const uint32_t made = bg_render(e, 0x1, LE_RENDER_CUT);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, made, 2, &two) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 2, 0, 0, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 2, 0, 1, 1) == LE_OK);
  for (int32_t c = 0; c < 3; ++c) CHECK(le_engine_play(e, c) == LE_OK);
  CHECK(timing_gate(e, 1) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  rr_pump(e, NULL, 3000, 64);
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  rr_pump(e, NULL, 64, 64);
  CHECK(e->tracks[2].bounce_parked != NULL);
  CHECK(le_engine_record(e, 3) == LE_OK);
  drain(e);
  CHECK(atomic_load(&e->tracks[3].a_state) == LE_TRACK_EMPTY);
  CHECK(e->armed[3] != 0);
  CHECK(le_engine_cancel_arm(e, 3) == LE_OK);
  drain(e);
  /* Which takes another mode would hold is not known until it lands. */
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_MULTI) ==
        LE_MODE_GATE_QUEUED);
  /* Refused at the end of the wait: the destination plays on. */
  e->launch_action[0] = 1;
  int waited = 0;
  while (e->tracks[2].bounce_parked != NULL && waited < 9 * RR_SR) {
    e->launch_action[0] = 1;
    rr_pump(e, NULL, 64, 64);
    waited += 64;
  }
  e->launch_action[0] = 0;
  CHECK(bg_result(e, receipt) == LE_ERR_NOT_READY);
  bg_state(e, 0, LE_TRACK_PLAYING, BG_A, 0, 0);
  bg_state(e, 1, LE_TRACK_PLAYING, BG_C, 0, 0);
  bg_state(e, 2, LE_TRACK_PLAYING, BG_A, 1, 0);
  le_engine_destroy(e);
}

/* The player acts on one of its tracks while it waits: the Bounce ends at the
 * next block's end and every track is as it was. A destination the player
 * silenced with everything else stays silent. */
static void test_bounce_clear_withdrawn(void) {
  printf("test_bounce_clear_withdrawn\n");
  for (int stopped = 0; stopped < 2; ++stopped) {
    le_engine* e = bg_fixture();
    const uint32_t made = bg_render(e, 0x1, LE_RENDER_CUT);
    const le_mix_settings two = bb_lanes(2, 2);
    CHECK(bb_bounce(e, made, 2, &two) == LE_OK);
    CHECK(le_engine_set_lane_fx(e, 2, 0, 0, LE_FX_DELAY) == LE_OK);
    CHECK(le_engine_set_lane_fx_count(e, 2, 0, 1, 1) == LE_OK);
    for (int32_t c = 0; c < 3; ++c) CHECK(le_engine_play(e, c) == LE_OK);
    drain(e);
    const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
    rr_pump(e, NULL, 3000, 64);
    CHECK(le_engine_bounce_withdraw(e, 0) == LE_ERR_INVALID);
    uint64_t receipt = 0;
    CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
    rr_pump(e, NULL, 64, 64);
    CHECK(e->tracks[2].bounce_parked != NULL);
    CHECK(le_engine_bounce_withdraw(e, 3) == LE_ERR_INVALID);
    CHECK(le_engine_clear_undoable(e, 0) == LE_ERR_NOT_READY);
    if (stopped) {
      CHECK(le_engine_stop_track(e, 0) == LE_OK);
      CHECK(le_engine_stop_track(e, 1) == LE_OK);
      rr_pump(e, NULL, 64, 64);
    }
    CHECK(le_engine_bounce_withdraw(e, 0) == LE_OK); /* a source names it */
    rr_pump(e, NULL, 64, 64);
    CHECK(e->tracks[2].bounce_parked == NULL);
    CHECK(bg_result(e, receipt) == LE_ERR_TRACKS_CHANGED);
    const int32_t was = stopped ? LE_TRACK_STOPPED : LE_TRACK_PLAYING;
    bg_state(e, 0, was, BG_A, 0, 0);
    bg_state(e, 1, was, BG_C, 0, 0);
    bg_state(e, 2, was, BG_A, 1, 0);
    bg_takes_intact(e);
    /* The player's Clear goes in, and gives its take back. */
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    drain(e);
    bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    drain(e);
    bg_takes_intact(e);
    le_engine_destroy(e);
  }
}

/* Withdrawn before the callback saw it, a Bounce that would not have waited
 * changes nothing either; one already in cannot be withdrawn. */
static void test_bounce_clear_withdrawn_unseen(void) {
  printf("test_bounce_clear_withdrawn_unseen\n");
  le_engine* e = bg_fixture();
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  CHECK(le_engine_bounce_withdraw(e, 2) == LE_OK);
  drain(e);
  CHECK(bg_result(e, receipt) == LE_ERR_TRACKS_CHANGED);
  bg_state(e, 0, LE_TRACK_STOPPED, BG_A, 0, 0);
  bg_state(e, 2, LE_TRACK_EMPTY, 0, 0, 0);
  bg_takes_intact(e);
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  drain(e);
  CHECK(le_engine_bounce_withdraw(e, 2) == LE_ERR_INVALID);
  CHECK(bg_result(e, receipt) == LE_OK);
  bg_state(e, 0, LE_TRACK_EMPTY, 0, 0, 0);
  le_engine_destroy(e);
}

/* A source comes back at its pitch, and so does the destination's take. */
static void test_bounce_clear_keeps_the_transpose(void) {
  printf("test_bounce_clear_keeps_the_transpose\n");
  le_engine* e = bg_fixture();
  uint64_t rq = 0;
  CHECK(le_engine_transpose_step(e, 0, 1, &rq) == LE_OK);
  CHECK(le_engine_transpose_step(e, 1, -1, &rq) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 1) == LE_OK);
  CHECK(atomic_load(&e->tracks[0].a_transpose_st) == 0);
  CHECK(atomic_load(&e->tracks[1].a_transpose_st) == 0);
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  CHECK(atomic_load(&e->tracks[0].a_transpose_st) == 1);
  CHECK(atomic_load(&e->tracks[1].a_transpose_st) == -1);
  le_engine_destroy(e);
}

/* On a stopped rig every take comes back from the top, together. */
static void test_bounce_clear_undone_while_stopped(void) {
  printf("test_bounce_clear_undone_while_stopped\n");
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  rr_pump(e, NULL, 1333, 31);
  uint64_t rq = 0;
  CHECK(le_engine_toggle_reverse(e, 1, &rq) == LE_OK);
  rr_pump(e, NULL, 4096, 64);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 1) == LE_OK);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  rr_pump(e, NULL, 4096, 64);
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  CHECK(e->tracks[0].head.origin == 0.0);
  CHECK(e->tracks[1].head.reversed == 1 && e->tracks[1].head.origin == 0.0);
  le_engine_destroy(e);
}

/* Once a new take has ended the group, each step still brings back what it
 * alone took: the soloed source its solo, a Redo a playing result. */
static void test_bounce_clear_ended_group_steps(void) {
  printf("test_bounce_clear_ended_group_steps\n");
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  CHECK(le_engine_set_track_solo(e, 1, 1) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.5f, 3 * BG_A);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 2 * BG_C);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  drain(e);
  CHECK(atomic_load(&e->tracks[1].a_solo) == 1);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(atomic_load(&e->tracks[2].a_solo) == 0); /* empty, it silences none */
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  le_track_snapshot s;
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_PLAYING && s.solo == 1);
  le_engine_destroy(e);
}

/* Once a new take has ended the group, a plain Undo of a source's Clear brings
 * it back as the Bounce found it: turned around, transposed, muted and in its
 * place against the rest; and so does an Undo after a Redo. */
static void test_bounce_clear_ended_group_keeps_transforms(void) {
  printf("test_bounce_clear_ended_group_keeps_transforms\n");
  static float ref[2 * BG_C], out[2 * BG_C];
  le_engine* e = bg_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  rr_pump(e, NULL, 1333, 31);
  uint64_t rq = 0;
  CHECK(le_engine_toggle_reverse(e, 1, &rq) == LE_OK);
  rr_pump(e, NULL, BG_C, 64);
  const double origin = e->tracks[1].head.origin;
  CHECK(origin != 0.0);
  /* The take alone, over one cycle from the loop's top. */
  CHECK(le_engine_set_lane_mute(e, 0, 0, 1) == LE_OK);
  rr_pump(e, NULL, 2 * BG_C - atomic_load(&e->a_master_pos), 64);
  CHECK(atomic_load(&e->a_master_pos) == 0);
  const uint64_t lap = e->loop_iteration % 2;
  rr_pump(e, ref, BG_C, 64);
  CHECK(le_engine_set_lane_mute(e, 0, 0, 0) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(e->tracks[1].head.reversed == 0);
  /* A silent take over the other source ends the group. */
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 3 * BG_A);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 2 * BG_C);
  CHECK(le_engine_set_lane_mute(e, 2, 0, 1) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 2, 1, 1) == LE_OK);
  for (int again = 0; again < 2; ++again) {
    CHECK(le_engine_bounce_group(e, 1, 0, &(le_bounce_group){0}) != LE_OK);
    CHECK(le_engine_undo(e, 1) == LE_OK);
    drain(e);
    CHECK(e->tracks[1].head.reversed == 1);
    CHECK(e->tracks[1].head.origin == origin);
    CHECK(atomic_load(&e->tracks[1].a_reversed) == 1);
    /* And it sounds as it did. */
    rr_pump(e, NULL, 2 * BG_C - atomic_load(&e->a_master_pos), 64);
    if (e->loop_iteration % 2 != lap) rr_pump(e, NULL, BG_A, 64);
    CHECK(e->loop_iteration % 2 == lap);
    rr_pump(e, out, BG_C, 64);
    int bad = 0;
    for (int i = 0; i < 2 * BG_C; ++i) bad += fabsf(out[i] - ref[i]) > 1e-5f;
    CHECK(bad == 0);
    if (again) break;
    CHECK(le_engine_redo(e, 1) == LE_OK);
    drain(e);
    bg_state(e, 1, LE_TRACK_EMPTY, 0, 0, 0);
    CHECK(le_engine_undo_restores_clear(e, 1) == 1);
  }
  le_engine_destroy(e);

  e = bg_fixture();
  CHECK(le_engine_transpose_step(e, 1, -1, &rq) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 1, 0, 1) == LE_OK);
  drain(e);
  const uint32_t pitched = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, pitched, 2) == LE_OK);
  CHECK(atomic_load(&e->tracks[1].a_transpose_st) == 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 3 * BG_A);
  CHECK(le_engine_record(e, 0) == LE_OK);
  bb_pump_const(e, 0.0f, 2 * BG_C);
  for (int again = 0; again < 2; ++again) {
    CHECK(le_engine_undo(e, 1) == LE_OK);
    drain(e);
    CHECK(atomic_load(&e->tracks[1].a_transpose_st) == -1);
    CHECK(atomic_load(&e->tracks[1].lanes[0].a_muted) == 1);
    if (again) break;
    CHECK(le_engine_redo(e, 1) == LE_OK);
    drain(e);
  }
  le_engine_destroy(e);
}

/* The track files of a capture hold a tail once: a source a Bounce with Wrap
 * tails cleared goes silent there where it did live, since the result's first
 * lap carries its echo. With Cut the echo rings out in the source's file. */
static void test_bounce_clear_tails_in_stems(void) {
  printf("test_bounce_clear_tails_in_stems\n");
  enum { LAP = 6000, FRAMES = 3 * LAP };
  static float source[FRAMES], live[2 * LAP], pcm[LAP];
  float p[LE_FX_PARAMS] = {0};
  le_fx_defaults(LE_FX_DELAY, p);
  p[0] = 2400.0f / (float)(RR_SR - 1);
  char params[LE_FX_PARAMS * 16], arm[1024], path[700];
  for (int i = 0, n = 0; i < LE_FX_PARAMS; ++i) {
    n += snprintf(params + n, sizeof(params) - (size_t)n, "%s%.7g",
                  i ? "," : "", p[i]);
  }
  snprintf(arm, sizeof(arm),
           "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,"
           "\"volume\":1,\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":"
           "\"track.wav\",\"effects\":[{\"type\":%d,\"enabled\":true,"
           "\"params\":[%s]}]}]}]}", LE_FX_DELAY, params);
  for (int cut = 0; cut < 2; ++cut) {
    le_engine* e = rr_delay_fixture(0);
    CHECK(le_engine_export_track(e, 0, pcm, LAP) == LAP);
    CHECK(le_engine_play(e, 0) == LE_OK);
    rr_pump(e, NULL, 5 * LAP, 60);
    const uint32_t job =
        bg_render(e, 0x1, cut ? LE_RENDER_CUT : LE_RENDER_WRAP);
    const char* dir = render_test_dir(cut ? "bounce-stem-cut"
                                          : "bounce-stem-wrap");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    rr_pump(e, NULL, 5400, 60); /* past the impulse, its echo still to come */
    uint64_t receipt = 0;
    CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
    rr_pump(e, NULL, 600, 60);
    CHECK(bg_result(e, receipt) == LE_OK);
    rr_pump(e, live, LAP, 60);
    CHECK(rr_energy(live, 1300, 1500) > 0.01f);
    CHECK(le_perf_disarm(e) == LE_OK);
    snprintf(path, sizeof(path), "%s/track.wav", dir);
    test_write_wav_mono(path, pcm, LAP, RR_SR);
    fade_finalize_manifest(dir, arm);
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 20000);
    const int frames = test_read_wet_stem(dir, 0, source, FRAMES);
    CHECK(frames == 2 * LAP);
    float before = 0.0f, after = 0.0f;
    for (int f = 0; f < 5400; ++f) before += fabsf(source[f]);
    for (int f = 5400; f < frames; ++f) after += fabsf(source[f]);
    printf("  %s: %g before the bounce, %g after\n", cut ? "cut" : "wrap",
           before, after);
    CHECK(before > 0.5f);
    CHECK(cut ? after > 0.01f : after == 0.0f);
    le_engine_destroy(e);
  }
}

/* A take recorded while a Bounce that would move the loop waits keeps its
 * loop: the Bounce is refused, and nothing changes. */
static void test_bounce_clear_wait_spares_a_new_take(void) {
  printf("test_bounce_clear_wait_spares_a_new_take\n");
  static float a[7000];
  for (int i = 0; i < 7000; ++i) a[i] = 0.25f;
  le_engine* e = rr_engine();
  for (int c = 0; c < 3; ++c) {
    CHECK(le_engine_import_track(e, c, a, 7000) == LE_OK);
  }
  CHECK(le_engine_commit_session(e, 7000, 0) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 2, 0, 0, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 2, 0, 1, 1) == LE_OK);
  for (int c = 0; c < 3; ++c) CHECK(le_engine_play(e, c) == LE_OK);
  drain(e);
  le_render_request q = rr_request(0x3, LE_RENDER_CUT);
  q.length_bars = 1;
  uint32_t job = 0;
  CHECK(le_engine_render_begin(e, &q, &job) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, job, &result) == LE_RENDER_DONE);
  rr_pump(e, NULL, 4096, 64);
  uint64_t receipt = 0;
  CHECK(bg_post(e, job, 2, &receipt) == LE_OK);
  rr_pump(e, NULL, 64, 64);
  CHECK(e->tracks[2].bounce_parked != NULL);
  CHECK(le_engine_record(e, 3) == LE_OK);
  int waited = 0;
  while (e->tracks[2].bounce_parked != NULL && waited < 9 * RR_SR) {
    rr_pump(e, NULL, 64, 64);
    waited += 64;
  }
  CHECK(bg_result(e, receipt) == LE_ERR_NOT_READY);
  CHECK(e->clock.length == 7000);
  for (int c = 0; c < 3; ++c) bg_state(e, c, LE_TRACK_PLAYING, 7000, 0, 0);
  le_engine_destroy(e);
}

/* A mute Stop made after the Bounce, on a track that was muted before it: the
 * Undo brings the ordinary mute back, and Stop's mark goes (SEG-125). */
static void test_bounce_undo_drops_a_stop_mute(void) {
  printf("test_bounce_undo_drops_a_stop_mute\n");
  le_engine* e = bg_fixture();
  CHECK(le_engine_set_lane_mute(e, 1, 0, 1) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x1, LE_RENDER_CUT);
  const le_mix_settings two = bb_lanes(1, 2);
  CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_muted) == 0);
  CHECK(le_engine_set_lane_mute(e, 1, 0, LE_LANE_MUTE_STOP) == LE_OK);
  drain(e);
  CHECK(e->tracks[1].stop_muted == 1u);
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_muted) == 1);
  CHECK(e->tracks[1].stop_muted == 0u);
  le_engine_destroy(e);
}

static void run_bounce_group_tests(void) {
  test_bounce_undo_drops_a_stop_mute();
  test_bounce_clear_carries_on();
  test_bounce_clear_onto_a_source();
  test_bounce_clear_start_rule();
  test_bounce_clear_single_source_onto_itself();
  test_bounce_clear_tails();
  test_bounce_clear_members_never_split();
  test_bounce_clear_newer_edit_first();
  test_bounce_clear_stale_redo_retires();
  test_bounce_clear_new_take_frees_the_rest();
  test_bounce_clear_refuses_whole();
  test_bounce_clear_interrupted();
  test_bounce_clear_moves_the_loop();
  test_bounce_clear_waits_beside_playing_sources();
  test_bounce_clear_in_free();
  test_bounce_clear_keeps_each_tempo();
  test_bounce_clear_keeps_layers();
  test_bounce_clear_keeps_provenance();
  test_bounce_clear_moves_the_solo();
  test_bounce_clear_keeps_the_head();
  test_bounce_clear_moved_loop_undone_in_free();
  test_bounce_clear_in_free_fades_in();
  test_bounce_clear_offers_no_plain_restore();
  test_bounce_clear_waiting_counts_as_playing();
  test_bounce_clear_withdrawn();
  test_bounce_clear_withdrawn_unseen();
  test_bounce_clear_keeps_the_transpose();
  test_bounce_clear_undone_while_stopped();
  test_bounce_clear_ended_group_steps();
  test_bounce_clear_ended_group_keeps_transforms();
  test_bounce_clear_tails_in_stems();
  test_bounce_clear_wait_spares_a_new_take();
}
