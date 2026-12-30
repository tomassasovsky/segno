/* Bounce (#1202, Part 4a: Keep sources): literal-PCM oracles through the
 * production entry points. Built on the render-recipe fixture (track 0 holds
 * A[i] = i + 1 over 16 frames, track 1 holds B[i] = 100 (i + 1) over 24, on
 * an 8-frame base), so the bounced pair is A[f % 16] + B[f % 24] over 48
 * frames and every installed sample names where it came from. */

/* A finished memory render of `mask` (Cut), its job id returned. */
static uint32_t bb_render(le_engine* e, uint32_t mask) {
  le_render_request q = rr_request(mask, LE_RENDER_CUT);
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  return id;
}

/* A topology that gives track `ch` `lanes` lanes. */
static le_mix_settings bb_lanes(int32_t ch, int32_t lanes) {
  le_mix_settings mix;
  memset(&mix, 0, sizeof(mix));
  mix.revision = 1;
  mix.lane_count_mask = 1u << ch;
  mix.lane_count[ch] = lanes;
  return mix;
}

/* Admits, lets the callback apply, collects; returns the callback result or
 * the admission refusal. */
static int32_t bb_bounce(le_engine* e, uint32_t job, int32_t dest,
                         const le_mix_settings* topology) {
  le_bounce_request q = {job, dest, 1, topology, NULL, 0, NULL};
  uint64_t receipt = 0;
  const int32_t rc = le_engine_bounce(e, &q, &receipt);
  if (rc != LE_OK) return rc;
  drain(e);
  le_engine_drain_events(e);
  int32_t result = LE_ERR_INVALID;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  return result;
}

static int32_t bb_recover(le_engine* e, int32_t dest, int redo,
                          const le_fx_recipe* lane_fx, int32_t lane_fx_count,
                          const le_mix_settings* topology) {
  le_bounce_recover_request q = {dest, redo, topology, lane_fx, lane_fx_count,
                                 NULL};
  uint64_t receipt = 0;
  const int32_t rc = le_engine_bounce_recover(e, &q, &receipt);
  if (rc != LE_OK) return rc;
  drain(e);
  le_engine_drain_events(e);
  int32_t result = LE_ERR_INVALID;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  return result;
}

static const float* bb_live(le_engine* e, int32_t ch, int32_t lane) {
  le_lane* ln = &e->tracks[ch].lanes[lane];
  return ln->pool[atomic_load(&ln->a_live)];
}

static void test_bounce_into_empty_destination(void) {
  printf("test_bounce_into_empty_destination\n");
  le_engine* e = rr_fixture();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  le_track_snapshot s;
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_STOPPED); /* Keep sources: the destination waits */
  CHECK(s.length_frames == 48);
  CHECK(s.multiple == 1); /* Free: the take runs its own 48-frame clock */
  CHECK(s.lane_count == 2);
  CHECK(s.undo_depth == 1 && s.redo_depth == 0);
  const float* l = bb_live(e, 2, 0);
  const float* r = bb_live(e, 2, 1);
  for (int f = 0; f < 48; ++f) {
    CHECK(l[f] == rr_a(f) + rr_b(f));
    CHECK(r[f] == rr_a(f) + rr_b(f));
  }
  /* The stereo pair: lane 0 hard left, lane 1 hard right, unity. */
  float gl, gr;
  le_pan_gains(-1.0f, &gl, &gr);
  CHECK(load_f32(&e->tracks[2].lanes[0].a_pan_gl_bits) == gl);
  CHECK(load_f32(&e->tracks[2].lanes[0].a_pan_gr_bits) == gr);
  CHECK(load_f32(&e->tracks[2].lanes[0].a_vol_bits) == 1.0f);
  CHECK(load_f32(&e->tracks[2].a_gain_bits) == 1.0f);
  /* Sources are untouched. */
  le_engine_get_track(e, 0, &s);
  CHECK(s.state == LE_TRACK_STOPPED && s.length_frames == 16);
  /* Played from the loop top with the sources muted (Play unparks every
   * stopped track), the pair is the bounce. */
  CHECK(le_engine_set_lane_mute(e, 0, 0, 1) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 1, 0, 1) == LE_OK);
  CHECK(le_engine_play(e, 2) == LE_OK);
  float out[2 * 48];
  rr_pump(e, out, 48, 7);
  for (int f = 0; f < 48; ++f) {
    CHECK(out[2 * f] == (rr_a(f) + rr_b(f)) * gl);
    CHECK(out[2 * f + 1] == rr_a(f) + rr_b(f)); /* lane 1, hard right */
  }
  /* Undo empties it again on its own slot; Redo reinstalls the bounce. */
  CHECK(le_engine_stop_track(e, 2) == LE_OK);
  drain(e);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_EMPTY && s.length_frames == 0);
  CHECK(s.undo_depth == 0 && s.redo_depth == 1);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_STOPPED && s.length_frames == 48);
  CHECK(s.undo_depth == 1 && s.redo_depth == 0);
  l = bb_live(e, 2, 0);
  for (int f = 0; f < 48; ++f) CHECK(l[f] == rr_a(f) + rr_b(f));
  le_engine_destroy(e);
}

/* A Sync rig whose spans fit (A: 16 frames, C: 32 frames of 100 (i + 1)),
 * so the replaced take passes the history gate on its way back. Multi holds
 * no 2x track (SEG-200). */
static float bb_c(int64_t i) { return 100.0f * (float)(i % 32 + 1); }

static le_engine* bb_fit_fixture(void) {
  le_engine* e = rr_engine();
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  float a[16];
  float c[32];
  for (int i = 0; i < 16; ++i) a[i] = (float)(i + 1);
  for (int i = 0; i < 32; ++i) c[i] = bb_c(i);
  CHECK(le_engine_import_track(e, 0, a, 16) == LE_OK);
  CHECK(le_engine_import_track(e, 1, c, 32) == LE_OK);
  CHECK(le_engine_commit_session(e, 16, 0) == LE_OK);
  drain(e);
  return e;
}

static void test_bounce_replaces_and_restores(void) {
  printf("test_bounce_replaces_and_restores\n");
  le_engine* e = bb_fit_fixture();
  /* Track 1 (B) is both a source and the destination, with processing the
   * bounce must reset: half gain, a Drive on its part, Reverse, a mute. */
  le_mix_settings gain;
  memset(&gain, 0, sizeof(gain));
  gain.revision = 1;
  gain.track_gain_mask = 1u << 1;
  gain.track_gain[1] = 0.5f;
  CHECK(le_engine_set_mix(e, &gain) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 1, 0, 1, 0) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 1, 0, 0, LE_FX_DRIVE) == LE_OK);
  uint64_t rq;
  CHECK(le_engine_toggle_reverse(e, 1, &rq) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 1, 0, 1) == LE_OK);
  drain(e);
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(1, 2);
  CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  CHECK(s.length_frames == 32 && s.multiple == 2 && s.lane_count == 2);
  CHECK(s.reversed == 0 && s.muted == 0);
  CHECK(load_f32(&e->tracks[1].a_gain_bits) == 1.0f);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_fx_count) == 0);
  const float* l = bb_live(e, 1, 0);
  /* The render printed the Drive, the half gain, the reverse — not the mute. */
  float sum = 0.0f;
  for (int f = 0; f < 32; ++f) sum += fabsf(l[f]);
  CHECK(sum > 0.0f);
  /* Undo puts B back: its exact samples, length, multiple, state, mute,
   * direction, and (through the given recipe and topology) its Drive and
   * gain. */
  le_fx_recipe drive;
  memset(&drive, 0, sizeof(drive));
  drive.count = 1;
  drive.enabled = 1;
  drive.type[0] = LE_FX_DRIVE;
  drive.slot_enabled[0] = 1;
  drive.level[0] = 1.0f;
  le_fx_defaults(LE_FX_DRIVE, drive.params[0]);
  le_fx_recipe lanes_fx[2];
  memset(lanes_fx, 0, sizeof(lanes_fx));
  lanes_fx[0] = drive;
  lanes_fx[1].enabled = 1;
  CHECK(bb_recover(e, 1, 0, lanes_fx, 2, &gain) == LE_OK);
  le_engine_get_track(e, 1, &s);
  CHECK(s.state == LE_TRACK_STOPPED && s.length_frames == 32);
  CHECK(s.multiple == 2 && s.reversed == 1 && s.muted == 1);
  CHECK(s.undo_depth == 0 && s.redo_depth == 1);
  CHECK(load_f32(&e->tracks[1].a_gain_bits) == 0.5f);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_fx_count) == 1);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_fx_type[0]) == LE_FX_DRIVE);
  l = bb_live(e, 1, 0);
  for (int f = 0; f < 32; ++f) CHECK(l[f] == bb_c(f));
  /* Redo reapplies the bounce and its reset. */
  CHECK(bb_recover(e, 1, 1, NULL, 0, NULL) == LE_OK);
  le_engine_get_track(e, 1, &s);
  CHECK(s.length_frames == 32 && s.reversed == 0 && s.muted == 0);
  CHECK(load_f32(&e->tracks[1].a_gain_bits) == 1.0f);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_fx_count) == 0);
  le_engine_destroy(e);
}

static void test_bounce_phase_continues(void) {
  printf("test_bounce_phase_continues\n");
  /* A destination later played next to a kept source stays in phase: its
   * segment origin is the iteration the render froze in. */
  le_engine* e = rr_fixture();
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  rr_pump(e, NULL, 37, 5);
  le_render_request q = rr_request(0x3, LE_RENDER_CUT);
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  float live[2 * 64];
  rr_pump(e, live, 1, 1); /* the freeze lands at 37 */
  int32_t result;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  float render[2 * 48];
  CHECK(le_engine_render_copy(e, id, render, 48) == 48);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, id, 2, &two) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 0, 0, 1) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 1, 0, 1) == LE_OK);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  /* The destination reads the render at the frames since the freeze's
   * iteration top. */
  const int64_t pos = (int64_t)snap.master_position_frames;
  const uint64_t iter = e->loop_iteration;
  const int64_t since =
      (int64_t)(iter - e->tracks[2].start_iter) * 8 + pos;
  float gl, gr;
  le_pan_gains(-1.0f, &gl, &gr);
  rr_pump(e, live, 32, 4);
  for (int m = 0; m < 32; ++m) {
    const int f = (int)((since + m) % 48);
    CHECK(live[2 * m] == render[2 * f] * gl);
  }
  le_engine_destroy(e);
}

/* Multi holds one loop length (SEG-200): a one-bar render over a half-bar
 * loop is a 2x take, which an empty destination refuses while the loop
 * plays. Before SEG-200 a whole multiple fitted. */
static void test_bounce_multi_refuses_a_longer_take(void) {
  printf("test_bounce_multi_refuses_a_longer_take\n");
  le_engine* e = rr_engine();
  static float a[48000];
  for (int i = 0; i < 48000; ++i) a[i] = 0.25f;
  CHECK(le_engine_import_track(e, 0, a, 48000) == LE_OK);
  CHECK(le_engine_commit_session(e, 48000, 0) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.looper_mode == LE_LOOPER_MODE_MULTI);
  le_render_request q = rr_request(0x1, LE_RENDER_CUT);
  q.length_bars = 1; /* 96,000 frames: twice the loop */
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, id, 2, &two) == LE_ERR_MODE_MISMATCH);
  le_track_snapshot s;
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

static void test_bounce_mode_fit_and_reclock(void) {
  printf("test_bounce_mode_fit_and_reclock\n");
  le_engine* e = rr_engine();
  static float a[7000];
  for (int i = 0; i < 7000; ++i) a[i] = 0.25f;
  CHECK(le_engine_import_track(e, 0, a, 7000) == LE_OK);
  CHECK(le_engine_commit_session(e, 7000, 0) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  /* One bar at 120 BPM is 96,000 frames: not a multiple of the 7,000 base. */
  le_render_request q = rr_request(0x1, LE_RENDER_CUT);
  q.length_bars = 1;
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, id, 2, &two) == LE_ERR_MODE_MISMATCH);
  /* Into the source itself, the bounce is the only content: the master
   * follows it and keeps running. */
  const le_mix_settings src = bb_lanes(0, 2);
  CHECK(bb_bounce(e, id, 0, &src) == LE_OK);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.master_length_frames == 96000);
  le_track_snapshot s;
  le_engine_get_track(e, 0, &s);
  CHECK(s.length_frames == 96000 && s.multiple == 1);
  /* Its undo restores the 7,000-frame master with the take. */
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.master_length_frames == 7000);
  le_engine_get_track(e, 0, &s);
  CHECK(s.length_frames == 7000 && s.multiple == 1);
  le_engine_destroy(e);
}

static void test_bounce_refusals_and_history(void) {
  printf("test_bounce_refusals_and_history\n");
  le_engine* e = rr_fixture();
  uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  le_bounce_request q = {job, 2, 1, &two, NULL, 0, NULL};
  uint64_t receipt;
  q.topology = NULL;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_INVALID); /* one lane */
  q.topology = &two;
  q.job = job + 1;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_NOT_READY); /* no such job */
  q.job = job;
  /* A source that changed after the render. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_TRACKS_CHANGED);
  le_engine_destroy(e);

  e = rr_fixture();
  job = bb_render(e, 0x3);
  q.job = job;
  /* A busy destination. */
  CHECK(le_engine_record(e, 2) == LE_OK);
  drain(e);
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_NOT_READY);
  le_engine_destroy(e);

  e = rr_fixture();
  job = bb_render(e, 0x3);
  q.job = job;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_OK);
  /* In flight: every other history motion on the destination waits. */
  CHECK(le_engine_undo(e, 2) == LE_ERR_NOT_READY);
  CHECK(le_engine_record(e, 2) == LE_ERR_NOT_READY);
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_NOT_READY);
  drain(e);
  le_engine_drain_events(e);
  /* Plain Undo/Redo never split a bounce; Peel stops at it. */
  CHECK(le_engine_undo(e, 2) == LE_ERR_INVALID);
  CHECK(le_engine_peel(e, 2) != LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_redo(e, 2) == LE_ERR_INVALID);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_ERR_INVALID); /* nothing on top */
  /* Raw posts of either command are refused. */
  CHECK(le_engine_post_command(e, LE_CMD_BOUNCE, 2, 0.0f) != LE_OK);
  CHECK(le_engine_post_command(e, LE_CMD_BOUNCE_RECOVER, 2, 0.0f) != LE_OK);
  le_engine_destroy(e);
}

/* A saved Session never carries a Bounce: export starts above the newest
 * BOUNCE on the Undo side and stops at one on the Redo side, and the images
 * it names follow the same cut (review H6). */
static void test_bounce_export_cut(void) {
  printf("test_bounce_export_cut\n");
  le_engine* e = bb_fit_fixture();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(1, 2);
  CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
  int32_t kinds[8], skipped[8], starts[8], undo = -1;
  CHECK(le_engine_export_history(e, 1, kinds, skipped, starts, 8, &undo) == 0);
  CHECK(undo == 0);
  float img[64];
  CHECK(le_engine_export_layer(e, 1, 0, 0, img, 64) == 32); /* live: bounce */
  CHECK(img[0] == rr_a(0) + bb_c(0));
  CHECK(le_engine_export_layer(e, 1, 0, 1, img, 64) == LE_ERR_INVALID);
  /* After its undo the Redo side holds the bounce; nothing is exported. */
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_export_history(e, 1, kinds, skipped, starts, 8, &undo) == 0);
  CHECK(undo == 0);
  CHECK(le_engine_export_layer(e, 1, 0, 0, img, 64) == 32); /* live: C */
  CHECK(img[0] == bb_c(0));
  CHECK(le_engine_export_layer(e, 1, 0, 1, img, 64) == LE_ERR_INVALID);
  /* And the validator refuses a BOUNCE kind outright. */
  int32_t bounce_kind[1] = {LE_HIST_BOUNCE}, zero[1] = {0};
  const int32_t lens[1] = {32};
  CHECK(le_engine_finalize_history(e, 3, bounce_kind, zero, zero, 1, 0, lens,
                                   1) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

/* A bounce the callback never applied (the device went away first) leaves
 * nothing behind: no bundle, no pinned slot, no history (ASAN checks the
 * frees). */
static void test_bounce_abandoned_by_configure(void) {
  printf("test_bounce_abandoned_by_configure\n");
  le_engine* e = rr_fixture();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  le_bounce_request q = {job, 2, 1, &two, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_OK);
  CHECK(e->tracks[2].bounce_inflight != NULL);
  CHECK(le_engine_configure(e, RR_SR, 1, 2, 0) == LE_OK);
  CHECK(e->tracks[2].bounce_inflight == NULL);
  CHECK(e->tracks[2].undo_count == 0);
  le_engine_destroy(e);
}

/* A Bounce in flight refuses a length edit on its destination until the
 * drain files the outcome. The bundle names two slots no stack holds yet, and
 * the edit would take one of them. The callback acknowledges the Bounce as a
 * state command before it stores the bundle's result, so a drain in that
 * window skips the bundle and the acknowledgement alone would let the edit
 * through; holding the result at pending reproduces the window. */
static void test_bounce_in_flight_refuses_length_edit(void) {
  printf("test_bounce_in_flight_refuses_length_edit\n");
  le_engine* e = bb_fit_fixture();
  const uint32_t job = bb_render(e, 0x3); /* A[f % 16] + C[f % 32], 32 frames */
  const le_mix_settings two = bb_lanes(1, 2);
  le_bounce_request q = {job, 1, 1, &two, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_OK);
  le_track* t = &e->tracks[1];
  uint64_t id = 0;
  /* Posted, not yet applied. */
  CHECK(le_engine_edit_length(e, 1, LE_LENGTH_DOUBLE, &id) ==
        LE_ERR_NOT_READY);
  /* Applied and acknowledged, the result not yet stored. */
  drain(e);
  CHECK(t->bounce_inflight != NULL);
  le_bounce_bundle* b = t->bounce_inflight;
  const int32_t applied = b != NULL ? atomic_load(&b->a_result) : -1;
  CHECK(applied == LE_OK);
  CHECK(t->state_cmds_posted == atomic_load(&t->a_state_acks));
  if (b != NULL) atomic_store(&b->a_result, 1);
  CHECK(le_engine_edit_length(e, 1, LE_LENGTH_DOUBLE, &id) ==
        LE_ERR_NOT_READY);
  CHECK(t->bounce_inflight == b);
  CHECK(t->undo_count == 0 && !t->length_pending);
  /* The result lands: the drain files the Bounce and its image plays. */
  if (b != NULL) atomic_store(&b->a_result, applied);
  le_engine_drain_events(e);
  CHECK(t->bounce_inflight == NULL);
  int32_t result = LE_ERR_INVALID;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  CHECK(result == LE_OK);
  const float* l = bb_live(e, 1, 0);
  const float* r = bb_live(e, 1, 1);
  for (int f = 0; f < 32; ++f) {
    CHECK(l[f] == rr_a(f) + bb_c(f));
    CHECK(r[f] == rr_a(f) + bb_c(f));
  }
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  CHECK(s.undo_depth == 1);
  le_engine_destroy(e);
}

/* The session imports write a track's pool slots and rebuild its stacks
 * directly, so they refuse while a Bounce is in flight. Undo of a Bounce into
 * an empty destination leaves the track EMPTY with its acknowledgement in
 * before the drain files the bounced take on the Redo side. */
static void test_bounce_in_flight_refuses_import(void) {
  printf("test_bounce_in_flight_refuses_import\n");
  le_engine* e = rr_fixture();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  le_bounce_recover_request rq = {2, 0, NULL, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce_recover(e, &rq, &receipt) == LE_OK);
  drain(e); /* applied and acknowledged, not yet filed */
  le_track* t = &e->tracks[2];
  CHECK(t->bounce_inflight != NULL);
  CHECK(atomic_load(&t->a_state) == LE_TRACK_EMPTY);
  /* Caught up: the imports' own unacked-state check passes. */
  CHECK(t->state_cmds_posted == atomic_load(&t->a_state_acks));
  float pcm[16];
  for (int i = 0; i < 16; ++i) pcm[i] = -1.0f;
  CHECK(le_engine_import_track_lane(e, 2, 0, pcm, 16) == LE_ERR_INVALID);
  CHECK(le_engine_import_layer(e, 2, 0, 0, pcm, 16) == LE_ERR_INVALID);
  const int32_t lens[1] = {16};
  CHECK(le_engine_finalize_history(e, 2, NULL, NULL, NULL, 0, 0, lens, 1) ==
        LE_ERR_INVALID);
  /* Filed: the bounced take sits on the Redo side, intact. */
  le_engine_drain_events(e);
  CHECK(t->bounce_inflight == NULL);
  le_track_snapshot s;
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_EMPTY && s.redo_depth == 1);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  const float* l = bb_live(e, 2, 0);
  for (int f = 0; f < 48; ++f) CHECK(l[f] == rr_a(f) + rr_b(f));
  le_engine_destroy(e);
}

/* Pumps `frames` frames of [value] on the one input, in 16-frame blocks. */
static void bb_pump_const(le_engine* e, float value, int frames) {
  float in[16];
  float out[32];
  for (int i = 0; i < 16; ++i) in[i] = value;
  for (int at = 0; at < frames; at += 16) {
    const int n = frames - at < 16 ? frames - at : 16;
    le_engine_process(e, out, in, (uint32_t)n);
  }
}

/* A layer filed on top of a Bounce is undone first, by plain Undo; the
 * Bounce's own recovery is refused until the Bounce is on top again. */
static void test_bounce_layer_on_top_undoes_first(void) {
  printf("test_bounce_layer_on_top_undoes_first\n");
  le_engine* e = rr_fixture();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  /* One overdub pass over the bounced take files a layer above it. */
  CHECK(le_engine_play(e, 2) == LE_OK);
  bb_pump_const(e, 0.0f, 16);
  CHECK(le_engine_record(e, 2) == LE_OK); /* punch in */
  bb_pump_const(e, 0.5f, 48);
  CHECK(le_engine_record(e, 2) == LE_OK); /* punch out */
  le_snapshot snap;
  for (int k = 0; k < 64; ++k) {
    bb_pump_const(e, 0.0f, 48);
    le_engine_drain_events(e);
    le_engine_get_snapshot(e, &snap);
    if (!snap.tracks[2].layer_in_flight) break;
  }
  CHECK(!snap.tracks[2].layer_in_flight);
  CHECK(le_engine_stop_track(e, 2) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  le_track_snapshot s;
  le_engine_get_track(e, 2, &s);
  CHECK(s.undo_depth == 2);
  /* The Bounce sits under a newer edit (review L of Part 4a). */
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_ERR_TRACKS_CHANGED);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  const float* l = bb_live(e, 2, 0);
  for (int f = 0; f < 48; ++f) CHECK(l[f] == rr_a(f) + rr_b(f));
  CHECK(le_engine_undo(e, 2) == LE_ERR_INVALID); /* the Bounce is on top */
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  le_engine_get_track(e, 2, &s);
  CHECK(s.state == LE_TRACK_EMPTY && s.undo_depth == 0);
  le_engine_destroy(e);
}

/* The topology rides the structural path: a pending lane-count change on the
 * rig refuses the Bounce until it is published, and a one-lane PLAYING
 * destination grows to two lanes in the drain that installs the image. */
static void test_bounce_topology_grows_playing_destination(void) {
  printf("test_bounce_topology_grows_playing_destination\n");
  le_engine* e = bb_fit_fixture();
  CHECK(le_engine_play(e, 1) == LE_OK);
  rr_pump(e, NULL, 21, 5);
  const uint32_t job = bb_render(e, 0x3);
  float render[2 * 32]; /* frozen mid-loop: the image the bounce installs */
  CHECK(le_engine_render_copy(e, job, render, 32) == 32);
  const le_mix_settings three = bb_lanes(0, 3);
  CHECK(le_engine_set_mix(e, &three) == LE_OK); /* not yet applied */
  const le_mix_settings two = bb_lanes(1, 2);
  le_bounce_request q = {job, 1, 1, &two, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_NOT_READY);
  drain(e);
  CHECK(e->tracks[1].lane_count == 1);
  CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  CHECK(s.lane_count == 2 && s.length_frames == 32);
  const float* l = bb_live(e, 1, 0);
  const float* r = bb_live(e, 1, 1);
  for (int f = 0; f < 32; ++f) {
    CHECK(l[f] == render[2 * f]);
    CHECK(r[f] == render[2 * f + 1]);
  }
  /* Its recovery, which carries no topology of its own here, waits for a
   * lane-count change the callback has not published yet. */
  const le_mix_settings two_on_zero = bb_lanes(0, 2);
  CHECK(le_engine_set_mix(e, &two_on_zero) == LE_OK);
  le_bounce_recover_request u = {1, 0, NULL, NULL, 0, NULL};
  CHECK(le_engine_bounce_recover(e, &u, &receipt) == LE_ERR_NOT_READY);
  drain(e);
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  le_engine_destroy(e);
}

/* During an armed performance capture the installed image is staged first
 * (#1143): the callback's 322 names it at the frame it starts mixing, and
 * the stem never loses provenance (no 323/0). */
static void test_bounce_names_its_image(void) {
  printf("test_bounce_names_its_image\n");
  le_engine* e = history_fixture();
  const char* dir = render_test_dir("bounce-provenance");
  (void)history_arm_image(e, dir);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  static float live[4096];
  int at = history_process(e, live, 0, 37, 16);
  le_render_request q = rr_request(0x1, LE_RENDER_CUT);
  uint32_t id = 0;
  CHECK(le_engine_render_begin(e, &q, &id) == LE_OK);
  at = history_process(e, live, at, 16, 16); /* the freeze lands */
  int32_t result = LE_OK;
  CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
  const le_mix_settings two = bb_lanes(0, 2);
  le_bounce_request b = {id, 0, 1, &two, NULL, 0, NULL};
  uint64_t receipt = 0;
  /* The overdubbed track holds spare shadows; they do not refuse it. */
  CHECK(e->tracks[0].outstanding_count > 0);
  CHECK(le_engine_bounce(e, &b, &receipt) == LE_OK);
  const int32_t slot = e->tracks[0].bounce_inflight->target.slot;
  CHECK(slot >= 0);
  const uint32_t staged =
      slot >= 0 ? atomic_load(&e->perf.slot_image[0][slot]) : 0;
  CHECK(staged != 0);
  const int swap = at;
  at = history_process(e, live, at, 64, 16);
  le_engine_drain_events(e);
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  CHECK(result == LE_OK);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_perf_log_entry facts[16];
  const int n = history_source_facts(dir, 0, facts, 16);
  int named = 0;
  for (int i = 0; i < n; ++i) {
    if (facts[i].frame < (uint64_t)swap) continue;
    CHECK(facts[i].cmd.restore_log.image_id != 0); /* never 323/0 */
    if (facts[i].cmd.code == LE_PLOG_SOURCE_APPLIED &&
        facts[i].cmd.restore_log.image_id == staged) {
      CHECK(facts[i].frame == (uint64_t)swap);
      ++named;
    }
  }
  CHECK(named == 1);
  /* The install dropped the old-length shadows and the control side took
   * their slots back; an overdub on the bounce gets fresh ones and files
   * one layer. */
  CHECK(e->tracks[0].outstanding_count == 0);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  const int depth = e->tracks[0].undo_count;
  float more[HR_LEN];
  for (int i = 0; i < HR_LEN; ++i) more[i] = 0.125f;
  history_overdub_pass(e, more);
  CHECK(e->tracks[0].undo_count == depth + 1);
  le_engine_destroy(e);
}

/* A Bounce the callback never applied before the device was lost never
 * happened: a retained reopen keeps the destination's take, where an
 * unapplied state command of another kind drops its track (#1140). */
static void test_bounce_unapplied_at_reopen_keeps_track(void) {
  printf("test_bounce_unapplied_at_reopen_keeps_track\n");
  le_engine* e = rr_fixture();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(1, 2);
  le_bounce_request q = {job, 1, 1, &two, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_OK);
  int32_t outcome = -99, mask = -99;
  CHECK(le_engine_reopen_configured(e, RR_SR, 1, 2, 0, &outcome, &mask) ==
        LE_OK);
  CHECK(outcome == LE_REOPEN_RETAINED && mask == 0);
  CHECK(e->tracks[1].bounce_inflight == NULL);
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  CHECK(s.state == LE_TRACK_STOPPED && s.length_frames == 24);
  CHECK(s.undo_depth == 0 && s.lane_count == 1);
  const float* l = bb_live(e, 1, 0);
  for (int f = 0; f < 24; ++f) CHECK(l[f] == rr_b(f));
  le_engine_get_track(e, 0, &s);
  CHECK(s.state == LE_TRACK_STOPPED && s.length_frames == 16);
  le_engine_destroy(e);
}

/* ---- SEG-212: a song whose tempo changed after a take was recorded ---- */

/* Runs `e` to the top of its loop, then keeps one lap of its output. */
static void bt_live_lap(le_engine* e, float* out, int32_t lap) {
  tf_process(e, NULL, 1024, 0.0f);
  for (int i = 0; i < 2 * lap && tf_snap(e).master_position_frames != 0; ++i) {
    tf_process(e, NULL, 1, 0.0f);
  }
  tf_process(e, out, lap, 0.0f);
}

/* Renders `mask` and compares the lap, as the mono output sums it, with
 * `live`: within `tolerance`, plus `shift` of a frame where a head plays
 * between two frames (a render starts on a whole one). Returns the job. */
static uint32_t bt_check_render(le_engine* e, uint32_t mask, const float* live,
                                int32_t lap, float tolerance, float shift) {
  static float out[2 * 3 * PK_LEN90];
  le_render_request q = rr_request(mask, LE_RENDER_CUT);
  le_render_plan plan;
  CHECK(le_engine_render_measure(e, &q, &plan) == LE_OK);
  CHECK(plan.frames == lap);
  if (plan.frames != lap) {
    printf("  the render is %d frames, the loop %d\n", plan.frames, lap);
    return 0;
  }
  const uint32_t job = bb_render(e, mask);
  CHECK(le_engine_render_copy(e, job, out, lap) == lap);
  for (int i = 0; i < lap; ++i) out[i] = 0.5f * (out[2 * i] + out[2 * i + 1]);
  int bad = 0, first = -1;
  for (int i = 0; i < lap; ++i) {
    const float before = fabsf(out[i] - out[(i + lap - 1) % lap]);
    const float after = fabsf(out[i] - out[(i + 1) % lap]);
    const float step = before > after ? before : after;
    if (fabsf(out[i] - live[i]) > tolerance + shift * step && bad++ == 0) {
      first = i;
    }
  }
  if (bad) {
    printf("  %d of %d frames differ, first at %d: live %f render %f\n", bad,
           lap, first, live[first], out[first]);
  }
  CHECK(bad == 0);
  return job;
}

/* One bar at 120 and one at 90 play together at 90: a Bounce of both is that
 * one bar, as it sounds, and plays in time with them. */
static void test_bounce_two_tempos_matches_live(void) {
  printf("test_bounce_two_tempos_matches_live\n");
  static float live[TF_LEN90];
  le_engine* e = tf_two_tempos();
  bt_live_lap(e, live, TF_LEN90);
  const uint32_t job = bt_check_render(e, 0x3, live, TF_LEN90, 1e-3f, 0.0f);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  const le_snapshot s = tf_snap(e);
  CHECK(s.tracks[2].length_frames == TF_LEN90 && s.tracks[2].multiple == 1);
  CHECK(s.tracks[2].head_rate_milli == 1000);
  CHECK(s.tempo_bpm == 90.0f && s.master_length_frames == TF_LEN90);
  tf_check_in_time(e, 3);
  le_engine_destroy(e);
}

static void bt_tempo(le_engine* e, float bpm) {
  CHECK(le_engine_set_tempo(e, bpm) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
}

/* Track `ch` as published: its length, laps and reading speed. */
static void bt_check_track(le_engine* e, int32_t ch, int32_t len,
                           int32_t multiple, int32_t rate_milli) {
  const le_track_snapshot t = tf_snap(e).tracks[ch];
  if (t.length_frames != len || t.multiple != multiple ||
      t.head_rate_milli != rate_milli) {
    printf("  track %d: %d frames x%d at %d, want %d x%d at %d\n", ch,
           t.length_frames, t.multiple, t.head_rate_milli, len, multiple,
           rate_milli);
  }
  CHECK(t.length_frames == len && t.multiple == multiple);
  CHECK(t.head_rate_milli == rate_milli);
}

/* `tracks` one-bar takes at 90 BPM in Sync, following the tempo, playing. */
static le_engine* bt_sync_at_90(int tracks) {
  static float bar[TF_LEN90];
  for (int i = 0; i < TF_LEN90; ++i) bar[i] = 0.25f;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  for (int t = 0; t < tracks; ++t) {
    CHECK(le_engine_import_track(e, t, bar, TF_LEN90) == LE_OK);
  }
  CHECK(le_engine_commit_session(e, TF_LEN90, 4) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 90.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  drain(e);
  tf_varispeed(e);
  const uint64_t id = tf_follow(e, -1, 1);
  for (int t = 0; t < tracks; ++t) CHECK(le_engine_play(e, t) == LE_OK);
  drain(e);
  fade_result(e, id, LE_OK);
  return e;
}

/* A reversed take over another span renders as it sounds, in the place it
 * has in the loop. */
static void test_bounce_reversed_at_another_tempo(void) {
  printf("test_bounce_reversed_at_another_tempo\n");
  static float live[TF_LEN90];
  le_engine* e = tf_two_tempos();
  uint64_t id = 0;
  CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK);
  tf_process(e, NULL, 1234, 0.0f);
  bt_live_lap(e, live, TF_LEN90);
  (void)bt_check_render(e, 0x3, live, TF_LEN90, 1e-3f, 0.5f);
  le_engine_destroy(e);
}

/* With Pitch Unchanged the render is the stretch the live rig plays: 220 Hz
 * at 90 BPM, not the varispeed's 165. Forward and reversed, for a plain take,
 * for a lane that plays its heard image, and through a Pre chain. */
static void test_bounce_pitch_unchanged_matches_live(void) {
  printf("test_bounce_pitch_unchanged_matches_live\n");
  static float live[PK_LEN90];
  enum { PLAIN, HEARD, CHAIN };
  for (int kind = PLAIN; kind <= CHAIN; ++kind) {
    le_engine* e = pk_fixture(1);
    if (kind == CHAIN) {
      CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DRIVE) == LE_OK);
      CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 1) == LE_OK);
      drain(e);
    }
    if (kind == HEARD) {
      CHECK(le_engine_heard_attach(e, 0, 0) == LE_OK);
      drain(e);
      le_engine_drain_events(e);
      float *l, *r;
      const int32_t slot = load_i32(&e->tracks[0].lanes[0].a_live);
      CHECK(le_heard_planes(e, 0, 0, slot, &l, &r));
      /* Not the dry take, so a render of that would differ. */
      for (int i = 0; l != NULL && i < PK_LEN; ++i) l[i] = r[i] = 0.5f * l[i];
    }
    bt_tempo(e, 90.0f);
    CHECK(pk_until_render(e, 0, PK_LEN90, NULL, NULL, 40 * PK_LEN) >= 0);
    bt_live_lap(e, live, PK_LEN90);
    CHECK(stretch_power_at(live, 0, PK_LEN90, 220.0, PK_SR) >
          100.0 * stretch_power_at(live, 0, PK_LEN90, 165.0, PK_SR));
    (void)bt_check_render(e, 0x1, live, PK_LEN90, 1e-6f, 0.0f);
    uint64_t id = 0;
    CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    bt_live_lap(e, live, PK_LEN90);
    (void)bt_check_render(e, 0x1, live, PK_LEN90, 1e-6f, 0.0f);
    le_engine_destroy(e);
  }
}

/* Undo of a Bounce over a take from another tempo brings it back at its
 * ratio, and Redo the Bounce at its own, also after the tempo moved again. */
static void test_bounce_undo_keeps_the_ratio(void) {
  printf("test_bounce_undo_keeps_the_ratio\n");
  le_engine* e = tf_two_tempos();
  bt_check_track(e, 0, TF_LEN, 1, 749);
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(0, 2);
  CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
  bt_check_track(e, 0, TF_LEN90, 1, 1000);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN, 1, 749);
  tf_check_in_time(e, 2);
  CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN90, 1, 1000);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  tf_check_in_time(e, 2);
  bt_tempo(e, 100.0f);
  bt_check_track(e, 0, TF_LEN90, 1, 1111);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN, 1, 833);
  bt_tempo(e, 90.0f);
  CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN90, 1, 1000);
  /* Back at the first tempo the first take reads as recorded. */
  bt_tempo(e, 120.0f);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN, 1, 1000);
  le_engine_destroy(e);
}

/* The same into an empty track, whose Redo finds no take to measure by. */
static void test_bounce_redo_into_empty_keeps_the_ratio(void) {
  printf("test_bounce_redo_into_empty_keeps_the_ratio\n");
  le_engine* e = tf_two_tempos();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(tf_snap(e).tracks[2].state == LE_TRACK_EMPTY);
  bt_tempo(e, 100.0f);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 2, TF_LEN90, 1, 1111);
  bt_tempo(e, 90.0f);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  tf_check_in_time(e, 3);
  le_engine_destroy(e);
}

/* A Bounce into a track whose take was cleared: the emptied track then holds
 * two takes from two tempos, one for Undo and one for Redo, and each returns
 * at its own ratio (SEG-211). Also when the result was cleared in between. */
static void test_bounce_over_a_cleared_take_keeps_both_ratios(void) {
  printf("test_bounce_over_a_cleared_take_keeps_both_ratios\n");
  for (int clear_result = 0; clear_result < 2; ++clear_result) {
    le_engine* e = tf_two_tempos();
    const le_mix_settings two = bb_lanes(0, 2);
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    const uint32_t job = bb_render(e, 0x2);
    CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
    bt_check_track(e, 0, TF_LEN90, 1, 1000);
    bt_tempo(e, 100.0f);
    if (clear_result) {
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      tf_process(e, NULL, 1024, 0.0f);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      tf_process(e, NULL, 1024, 0.0f);
      bt_check_track(e, 0, TF_LEN90, 1, 1111);
    }
    CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
    CHECK(tf_snap(e).tracks[0].state == LE_TRACK_EMPTY);
    CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
    bt_check_track(e, 0, TF_LEN90, 1, 1111);
    CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    bt_check_track(e, 0, TF_LEN, 1, 833);
    bt_tempo(e, 90.0f);
    tf_check_in_time(e, 2);
    le_engine_destroy(e);
  }
}

/* The same with the Bounce undone in Free, where no take has a lap: the
 * cleared take still returns at its own. */
static void test_bounce_undone_in_free_keeps_the_cleared_ratio(void) {
  printf("test_bounce_undone_in_free_keeps_the_cleared_ratio\n");
  for (int clear_result = 0; clear_result < 2; ++clear_result) {
    le_engine* e = tf_two_tempos();
    const le_mix_settings two = bb_lanes(0, 2);
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    const uint32_t job = bb_render(e, 0x2);
    CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
    if (clear_result) {
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      tf_process(e, NULL, 1024, 0.0f);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      tf_process(e, NULL, 1024, 0.0f);
    }
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    CHECK(le_engine_stop_track(e, 1) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    tf_process(e, NULL, 64, 0.0f);
    CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
    CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
    tf_process(e, NULL, 64, 0.0f);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    CHECK(tf_snap(e).master_length_frames == TF_LEN90);
    bt_check_track(e, 0, TF_LEN, 1, 749);
    le_engine_destroy(e);
  }
}

/* A Bounce made and undone in Free counts against the loop the next mode
 * sets, and follows its tempo. */
static void test_bounce_made_in_free_follows_the_next_loop(void) {
  printf("test_bounce_made_in_free_follows_the_next_loop\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  const uint32_t job = bb_render(e, 0x1);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  bt_tempo(e, 90.0f);
  bt_check_track(e, 0, TF_LEN, 1, 749);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 2, TF_LEN, 1, 749);
  le_engine_destroy(e);
}

/* Redo of a Bounce into an empty rig brings the loop back at the tempo in
 * force, with the result and the cleared takes at their ratios. */
static void test_bounce_redo_into_an_empty_rig(void) {
  printf("test_bounce_redo_into_an_empty_rig\n");
  le_engine* e = tf_two_tempos();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  bt_tempo(e, 100.0f);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(tf_snap(e).master_length_frames == 0);
  /* Posted and not applied, the mode gate already sees where it lands. */
  le_bounce_recover_request q = {2, 1, NULL, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce_recover(e, &q, &receipt) == LE_OK);
  CHECK(le_engine_history_mode_gate(e, 0x1, 0) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  const le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == 9600 && s.loop_bars == 1);
  CHECK(s.recorded_length_frames == TF_LEN);
  CHECK(s.recorded_tempo_bpm == 120.0f);
  bt_check_track(e, 2, TF_LEN90, 1, 1111);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  bt_check_track(e, 0, TF_LEN, 1, 833);
  bt_check_track(e, 1, TF_LEN90, 1, 1111);
  bt_tempo(e, 90.0f);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  tf_check_in_time(e, 3);
  le_engine_destroy(e);
}

/* The same once the mode no longer allows the result's length over its lap:
 * the loop becomes the result's length, at the tempo in force. */
static void test_bounce_redo_into_an_empty_rig_after_a_mode_switch(void) {
  printf("test_bounce_redo_into_an_empty_rig_after_a_mode_switch\n");
  static float bar[TF_LEN];
  static float pcm[2 * TF_LEN];
  /* The result's length, the tempo at the Redo, and the loop it sets. */
  static const struct { int32_t len; float bpm; int32_t loop, rate; } k[] = {
      {2 * TF_LEN, 120.0f, 2 * TF_LEN, 1000},
      {TF_LEN / 2, 120.0f, TF_LEN / 2, 1000},
      {2 * TF_LEN, 100.0f, 19200, 833},
  };
  for (int i = 0; i < 3; ++i) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
    drain(e);
    CHECK(le_engine_import_track(e, 0, bar, TF_LEN) == LE_OK);
    CHECK(le_engine_import_track(e, 1, pcm, k[i].len) == LE_OK);
    CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    drain(e);
    tf_varispeed(e);
    (void)tf_follow(e, -1, 1);
    drain(e);
    const uint32_t job = bb_render(e, 0x2);
    const le_mix_settings two = bb_lanes(2, 2);
    CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
    CHECK(tf_snap(e).tracks[2].length_frames == k[i].len);
    bt_tempo(e, k[i].bpm);
    CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
    CHECK(le_engine_clear(e, 0) == LE_OK);
    CHECK(le_engine_clear(e, 1) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
    tf_process(e, NULL, 64, 0.0f);
    CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
    CHECK(tf_snap(e).master_length_frames == k[i].loop);
    bt_check_track(e, 2, k[i].len, 1, k[i].rate);
    le_engine_destroy(e);
  }
}

/* Control knows the loop a posted Redo will set before the callback has run:
 * a cleared take that would not fit beside it is refused at once. */
static void test_bounce_redo_into_an_empty_rig_is_seen_in_flight(void) {
  printf("test_bounce_redo_into_an_empty_rig_is_seen_in_flight\n");
  static float pcm[2 * TF_LEN];
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  CHECK(le_engine_import_track(e, 0, pcm, TF_LEN) == LE_OK);
  CHECK(le_engine_import_track(e, 1, pcm, 2 * TF_LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
  drain(e);
  const uint32_t job = bb_render(e, 0x2);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  le_bounce_recover_request q = {2, 1, NULL, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce_recover(e, &q, &receipt) == LE_OK);
  CHECK(le_engine_undo(e, 0) == LE_ERR_MODE_MISMATCH);
  CHECK(le_engine_history_mode_gate(e, 0x2, 0) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  CHECK(tf_snap(e).master_length_frames == 2 * TF_LEN);
  CHECK(le_engine_undo(e, 0) == LE_ERR_MODE_MISMATCH);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  le_engine_destroy(e);
}

/* A Bounce made in Free over an older shared loop does not bring that loop's
 * length back: its own becomes the loop, and the Free take it was made from
 * fits beside it. */
static void test_bounce_made_in_free_ignores_an_older_loop(void) {
  printf("test_bounce_made_in_free_ignores_an_older_loop\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  tf_record_pulse(e, 0, 6000);
  tf_process(e, NULL, 1024, 0.0f);
  const int32_t len = tf_snap(e).tracks[0].length_frames;
  CHECK(len == 6000);
  const uint32_t job = bb_render(e, 0x1);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  CHECK(tf_snap(e).master_length_frames == len);
  bt_check_track(e, 2, len, 1, 1000);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  bt_check_track(e, 0, len, 1, 1000);
  le_engine_destroy(e);
}

/* The loop changes while a Bounce waits for its Redo. Over a new loop twice
 * as long the result is a half, and follows that loop's tempo. */
static void test_bounce_redo_beside_a_new_loop(void) {
  printf("test_bounce_redo_beside_a_new_loop\n");
  le_engine* e = bt_sync_at_90(1);
  const uint32_t job = bb_render(e, 0x1);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(tf_snap(e).master_length_frames == 0);
  tg_keep_pressed_length(e, 1); /* 8 beats are a frame less than twice 4 */
  tf_record_pulse(e, 0, 2 * TF_LEN90);
  tf_process(e, NULL, 1024, 0.0f);
  tg_keep_pressed_length(e, 0);
  CHECK(tf_snap(e).master_length_frames == 2 * TF_LEN90);
  bt_tempo(e, 120.0f);
  bt_check_track(e, 0, 2 * TF_LEN90, 1, 1333);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 2, TF_LEN90, 1, 1333);
  CHECK(tf_snap(e).tracks[2].sync_divisor == 2);
  le_engine_destroy(e);
}

/* The same when the loop itself was doubled at the same tempo. */
static void test_bounce_redo_after_a_doubled_loop(void) {
  printf("test_bounce_redo_after_a_doubled_loop\n");
  le_engine* e = bt_sync_at_90(1);
  const uint32_t job = bb_render(e, 0x1);
  const le_mix_settings two = bb_lanes(2, 2);
  CHECK(bb_bounce(e, job, 2, &two) == LE_OK);
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  uint64_t id = 0;
  CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(tf_snap(e).master_length_frames == 2 * TF_LEN90);
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 2, TF_LEN90, 1, 1000); /* a half, not one lap at 500 */
  CHECK(tf_snap(e).tracks[2].sync_divisor == 2);
  le_engine_destroy(e);
}

/* A tempo change between the render and the Bounce: the result still counts
 * one bar, and plays at its ratio. */
static void test_bounce_after_a_tempo_change(void) {
  printf("test_bounce_after_a_tempo_change\n");
  le_engine* e = tf_two_tempos();
  const uint32_t job = bb_render(e, 0x3);
  bt_tempo(e, 100.0f);
  const le_mix_settings two = bb_lanes(2, 2);
  /* Posted and not applied, the mode gate already sees where it lands. */
  le_bounce_request q = {job, 2, 1, &two, NULL, 0, NULL};
  uint64_t receipt = 0;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_OK);
  CHECK(le_engine_looper_mode_unfit(e, LE_LOOPER_MODE_SYNC) == 0);
  drain(e);
  le_engine_drain_events(e);
  bt_check_track(e, 2, TF_LEN90, 1, 1111);
  bt_tempo(e, 90.0f);
  bt_check_track(e, 2, TF_LEN90, 1, 1000);
  CHECK(le_engine_play(e, 2) == LE_OK);
  drain(e);
  tf_check_in_time(e, 3);
  le_engine_destroy(e);
}

/* One lap of a 10667-frame loop fits beside a half of a 9600-frame one,
 * though half of 10667 is no whole number of frames. */
static void test_bounce_beside_a_half_from_another_tempo(void) {
  printf("test_bounce_beside_a_half_from_another_tempo\n");
  le_engine* e = bt_sync_at_90(1);
  const uint32_t job = bb_render(e, 0x1);
  bt_tempo(e, 100.0f);
  CHECK(tf_snap(e).master_length_frames == 9600);
  CHECK(le_engine_record(e, 1) == LE_OK);
  for (int i = 0; i < 2 * 9600 &&
                  tf_snap(e).tracks[1].state != LE_TRACK_RECORDING; ++i) {
    tf_process(e, NULL, 1, 0.25f);
  }
  tf_process(e, NULL, 4800 - 64, 0.25f);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(tf_snap(e).tracks[1].length_frames == 4800);
  const le_mix_settings two = bb_lanes(0, 2);
  CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
  bt_check_track(e, 0, TF_LEN90, 1, 1111);
  le_engine_destroy(e);
}

/* A playing track 1 with an echo on its lane, and a Bounce of track 0 posted
 * onto it with `lane_fx`: the callback stops the track and the Bounce waits
 * for the echo to end. `bpm` > 0 changes the tempo after the render. */
static le_engine* bt_waiting_bounce(float bpm, const le_fx_recipe* lane_fx,
                                    int32_t lane_fx_count, uint64_t* receipt) {
  le_engine* e = bt_sync_at_90(2);
  CHECK(le_engine_set_lane_fx(e, 1, 0, 0, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 1, 0, 1, 1) == LE_OK);
  tf_process(e, NULL, TF_LEN90, 0.0f);
  const uint32_t job = bb_render(e, 0x1);
  if (bpm > 0.0f) bt_tempo(e, bpm);
  const le_mix_settings two = bb_lanes(1, 2);
  le_bounce_request q = {job, 1, 1, &two, lane_fx, lane_fx_count, NULL};
  CHECK(le_engine_bounce(e, &q, receipt) == LE_OK);
  drain(e);
  CHECK(e->tracks[1].bounce_parked != NULL);
  return e;
}

/* A Bounce that waits for the old take's tail still lands at its ratio when
 * its source is cleared meanwhile. */
static void test_bounce_waiting_outlives_its_source(void) {
  printf("test_bounce_waiting_outlives_its_source\n");
  uint64_t receipt = 0;
  le_engine* e = bt_waiting_bounce(100.0f, NULL, 0, &receipt);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  tf_process(e, NULL, 9 * TF_SR, 0.0f);
  le_engine_drain_events(e);
  CHECK(e->tracks[1].bounce_inflight == NULL);
  bt_check_track(e, 1, TF_LEN90, 1, 1111);
  le_engine_destroy(e);
}

/* A waiting Bounce has been dequeued but not applied (SEG-213): control keeps
 * its prepared chains, its receipt and its claim on the lane count until the
 * callback installs it, however many drains run meanwhile. */
static void test_bounce_waiting_keeps_its_claims(void) {
  printf("test_bounce_waiting_keeps_its_claims\n");
  le_fx_recipe drive[2] = {{.count = 1, .enabled = 1},
                           {.count = 1, .enabled = 1}};
  for (int l = 0; l < 2; ++l) {
    drive[l].type[0] = LE_FX_DRIVE;
    drive[l].slot_enabled[0] = 1;
    drive[l].level[0] = 1.0f;
    drive[l].params[0][0] = 0.25f + 0.25f * (float)l;
  }
  uint64_t receipt = 0;
  le_engine* e = bt_waiting_bounce(0.0f, drive, 2, &receipt);
  le_engine_drain_events(e);
  le_engine_drain_events(e);
  CHECK(le_fx_edit_pending(e, LE_FX_OWNER_LANE, 1, 0));
  CHECK(le_fx_edit_pending(e, LE_FX_OWNER_LANE, 1, 1));
  CHECK(le_fx_edit_pending(e, LE_FX_OWNER_TRACK, 1, 0));
  CHECK(!le_fx_edit_pending(e, LE_FX_OWNER_LANE, 0, 0));
  /* The receipt stays this Bounce's: a later request takes another one. */
  int32_t result = 123;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_ERR_NOT_READY);
  CHECK(result == 123);
  uint64_t reverse = 0;
  CHECK(le_engine_toggle_reverse(e, 0, &reverse) == LE_OK);
  drain(e);
  fade_result(e, reverse, LE_OK);
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_ERR_NOT_READY);
  /* Lanes: the Bounce's own count is still to come; other tracks are free. */
  CHECK(le_engine_set_lane_count(e, 1, 4) == LE_ERR_INVALID);
  CHECK(le_engine_set_lane_count(e, 0, 2) == LE_OK);
  drain(e);
  CHECK(e->tracks[1].bounce_parked != NULL);

  tf_process(e, NULL, 9 * TF_SR, 0.0f);
  CHECK(e->tracks[1].bounce_parked == NULL);
  fade_result(e, receipt, LE_OK);
  le_engine_drain_events(e);
  CHECK(e->tracks[1].bounce_inflight == NULL);
  CHECK(e->tracks[1].undo_count == 1);
  CHECK(tf_snap(e).tracks[1].lane_count == 2);
  for (int l = 0; l < 2; ++l) {
    le_lane* ln = &e->tracks[1].lanes[l];
    CHECK(load_i32(&ln->a_fx_count) == 1);
    CHECK(load_i32(&ln->a_fx_type[0]) == LE_FX_DRIVE);
    CHECK(load_f32(&ln->a_fx_param[0][0]) == drive[l].params[0][0]);
    CHECK(!le_fx_edit_pending(e, LE_FX_OWNER_LANE, 1, l));
  }
  CHECK(!le_fx_edit_pending(e, LE_FX_OWNER_TRACK, 1, 0));
  CHECK(e->pending_fx_edits == NULL);
  CHECK(le_engine_set_lane_fx_count(e, 1, 0, 0, 0) == LE_OK);
  CHECK(le_engine_set_lane_count(e, 1, 4) == LE_OK);
  le_engine_destroy(e);
}

/* A waiting Bounce dropped by a configure, a reopen or a destroy leaves
 * nothing behind, after drains have run during the wait (ASan checks the
 * frees). */
static void test_bounce_waiting_abandoned(void) {
  printf("test_bounce_waiting_abandoned\n");
  for (int how = 0; how < 3; ++how) {
    uint64_t receipt = 0;
    le_engine* e = bt_waiting_bounce(0.0f, NULL, 0, &receipt);
    le_engine_drain_events(e);
    CHECK(e->pending_fx_edits != NULL);
    if (how == 0) {
      CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
    } else if (how == 1) {
      int32_t outcome = -99, mask = -99;
      CHECK(le_engine_reopen_configured(e, TF_SR, 1, 1, 4 * TF_LEN, &outcome,
                                        &mask) == LE_OK);
      CHECK(outcome == LE_REOPEN_RETAINED && mask == 0);
      bt_check_track(e, 1, TF_LEN90, 1, 1000); /* its take stays */
    }
    if (how < 2) {
      CHECK(e->pending_fx_edits == NULL);
      CHECK(e->tracks[1].bounce_inflight == NULL);
      CHECK(e->tracks[1].bounce_parked == NULL);
      CHECK(e->tracks[1].undo_count == 0);
      tf_process(e, NULL, 1024, 0.0f);
    }
    le_engine_destroy(e);
  }
}

/* A mode switch is no tempo change: takes and renders of one tempo keep
 * their speed through one, and Undo still finds an older take's ratio. */
static void test_bounce_across_a_mode_switch(void) {
  printf("test_bounce_across_a_mode_switch\n");
  le_engine* e = tf_two_tempos();
  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(0, 2);
  CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).looper_mode == LE_LOOPER_MODE_SYNC);
  bt_check_track(e, 0, TF_LEN90, 1, 1000);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, TF_LEN, 1, 749);
  le_engine_destroy(e);

  /* Two laps of an 8-frame loop become one lap of a 16-frame one. */
  e = rr_engine();
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  static float a[16];
  for (int i = 0; i < 16; ++i) a[i] = (float)i;
  CHECK(le_engine_import_track(e, 0, a, 16) == LE_OK);
  CHECK(le_engine_import_track(e, 1, a, 16) == LE_OK);
  CHECK(le_engine_commit_session(e, 8, 0) == LE_OK);
  drain(e);
  bt_check_track(e, 0, 16, 2, 1000);
  const uint32_t first = bb_render(e, 0x3);
  CHECK(bb_bounce(e, first, 0, &two) == LE_OK);
  const uint32_t second = bb_render(e, 0x2);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  drain(e);
  CHECK(tf_snap(e).master_length_frames == 16);
  const le_mix_settings onto = bb_lanes(2, 2);
  CHECK(bb_bounce(e, second, 2, &onto) == LE_OK);
  bt_check_track(e, 2, 16, 1, 1000);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  bt_check_track(e, 0, 16, 1, 1000);
  le_engine_destroy(e);
}

/* A Bounce that re-clocks a lone take makes its own length the recorded one:
 * a tempo change and the way back return to it. Its Undo restores the loop,
 * the take's ratio and the recorded tempo, at whatever tempo plays then. */
static void test_bounce_reclock_moves_the_recorded_length(void) {
  printf("test_bounce_reclock_moves_the_recorded_length\n");
  le_engine* e = tf_fixture(1, 1, 8 * TF_LEN);
  bt_tempo(e, 90.0f);
  bt_check_track(e, 0, TF_LEN, 1, 749);
  le_render_request q = rr_request(0x1, LE_RENDER_CUT);
  q.length_bars = 2;
  uint32_t job = 0;
  CHECK(le_engine_render_begin(e, &q, &job) == LE_OK);
  drain(e);
  int32_t result;
  CHECK(rr_wait(e, job, &result) == LE_RENDER_DONE);
  const int32_t two_bars = 21333;
  const le_mix_settings two = bb_lanes(0, 2);
  CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == two_bars && s.loop_bars == 2);
  CHECK(s.recorded_length_frames == two_bars);
  CHECK(s.recorded_tempo_bpm == 90.0f);
  bt_check_track(e, 0, two_bars, 1, 1000);
  bt_tempo(e, 120.0f);
  bt_check_track(e, 0, two_bars, 1, 1333);
  bt_tempo(e, 90.0f);
  CHECK(tf_snap(e).master_length_frames == two_bars);
  bt_check_track(e, 0, two_bars, 1, 1000);

  bt_tempo(e, 100.0f);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  s = tf_snap(e);
  CHECK(s.master_length_frames == 9600 && s.loop_bars == 1);
  CHECK(s.recorded_length_frames == TF_LEN);
  CHECK(s.recorded_tempo_bpm == 120.0f);
  bt_check_track(e, 0, TF_LEN, 1, 833);
  bt_tempo(e, 120.0f);
  CHECK(tf_snap(e).master_length_frames == TF_LEN);
  bt_check_track(e, 0, TF_LEN, 1, 1000);

  CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
  s = tf_snap(e);
  CHECK(s.master_length_frames == 2 * TF_LEN && s.loop_bars == 2);
  bt_check_track(e, 0, two_bars, 1, 1333);
  bt_tempo(e, 90.0f);
  CHECK(tf_snap(e).master_length_frames == two_bars);
  bt_check_track(e, 0, two_bars, 1, 1000);
  le_engine_destroy(e);

  /* The same with the tempo changed between the render and the Bounce. */
  e = tf_fixture(1, 1, 8 * TF_LEN);
  CHECK(le_engine_render_begin(e, &q, &job) == LE_OK);
  drain(e);
  CHECK(rr_wait(e, job, &result) == LE_RENDER_DONE);
  bt_tempo(e, 90.0f);
  CHECK(bb_bounce(e, job, 0, &two) == LE_OK);
  s = tf_snap(e);
  CHECK(s.master_length_frames >= two_bars &&
        s.master_length_frames <= two_bars + 1);
  CHECK(s.recorded_length_frames == s.master_length_frames);
  bt_check_track(e, 0, 2 * TF_LEN, 1, 749);
  le_engine_destroy(e);
}

static void run_bounce_tests(void) {
  test_bounce_into_empty_destination();
  test_bounce_replaces_and_restores();
  test_bounce_phase_continues();
  test_bounce_multi_refuses_a_longer_take();
  test_bounce_mode_fit_and_reclock();
  test_bounce_refusals_and_history();
  test_bounce_export_cut();
  test_bounce_abandoned_by_configure();
  test_bounce_in_flight_refuses_length_edit();
  test_bounce_in_flight_refuses_import();
  test_bounce_layer_on_top_undoes_first();
  test_bounce_topology_grows_playing_destination();
  test_bounce_names_its_image();
  test_bounce_unapplied_at_reopen_keeps_track();
  test_bounce_two_tempos_matches_live();
  test_bounce_reversed_at_another_tempo();
  test_bounce_pitch_unchanged_matches_live();
  test_bounce_undo_keeps_the_ratio();
  test_bounce_redo_into_empty_keeps_the_ratio();
  test_bounce_over_a_cleared_take_keeps_both_ratios();
  test_bounce_undone_in_free_keeps_the_cleared_ratio();
  test_bounce_made_in_free_follows_the_next_loop();
  test_bounce_redo_into_an_empty_rig();
  test_bounce_redo_into_an_empty_rig_after_a_mode_switch();
  test_bounce_redo_into_an_empty_rig_is_seen_in_flight();
  test_bounce_made_in_free_ignores_an_older_loop();
  test_bounce_redo_beside_a_new_loop();
  test_bounce_redo_after_a_doubled_loop();
  test_bounce_after_a_tempo_change();
  test_bounce_beside_a_half_from_another_tempo();
  test_bounce_waiting_outlives_its_source();
  test_bounce_waiting_keeps_its_claims();
  test_bounce_waiting_abandoned();
  test_bounce_across_a_mode_switch();
  test_bounce_reclock_moves_the_recorded_length();
}
