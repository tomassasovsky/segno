/* An audio file's import (SEG-225): the Bounce install fed by a decoded buffer.
 * The files are ramps, so every installed sample names the frame it came from.
 * 115,200 frames at 48 kHz are 2.4 s: one bar at 100 BPM, which is what a first
 * recording derives (the nearest to 120), or two at 200. */
#define IT_LEN 115200

/* A stereo file: left ramps up from 1, right is its negative. */
static le_backing_buffer* it_file(int32_t frames, int32_t rate) {
  float* pcm = (float*)malloc(sizeof(float) * 2 * (size_t)frames);
  for (int32_t f = 0; f < frames; ++f) {
    pcm[2 * f] = (float)(f + 1);
    pcm[2 * f + 1] = -(float)(f + 1);
  }
  le_backing_buffer* out = NULL;
  CHECK(le_backing_buffer_from_pcm(pcm, frames, 2, rate, &out) == LE_OK);
  free(pcm);
  return out;
}

/* Posts the import of `frames` frames without running the callback. */
static int32_t it_post(le_engine* e, int32_t ch, int32_t frames,
                       int32_t length, int32_t bars, uint64_t* receipt) {
  le_backing_buffer* file = it_file(frames, RR_SR);
  const le_mix_settings two = bb_lanes(ch, 2);
  le_bounce_request q = {0};
  q.destination = ch;
  q.topology = &two;
  q.buffer = file;
  q.length_frames = length;
  q.bars = bars;
  const int32_t rc = le_engine_bounce(e, &q, receipt);
  le_backing_buffer_free(file); /* the engine copied it */
  return rc;
}

/* The callback's answer, or admission's refusal. */
static int32_t it_import(le_engine* e, int32_t ch, int32_t frames,
                         int32_t length, int32_t bars) {
  uint64_t receipt = 0;
  const int32_t rc = it_post(e, ch, frames, length, bars, &receipt);
  if (rc != LE_OK) return rc;
  drain(e);
  le_engine_drain_events(e);
  int32_t result = LE_ERR_INVALID;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  return result;
}

static le_track_snapshot it_track(le_engine* e, int32_t ch) {
  le_track_snapshot s;
  le_engine_get_track(e, ch, &s);
  return s;
}

static le_snapshot it_rig(le_engine* e) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  return s;
}

/* A rig whose track 0 holds a take of `len` frames in `mode`. */
static le_engine* it_rig_with(int32_t mode, int32_t len) {
  le_engine* e = rr_engine();
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  drain(e);
  float* a = (float*)malloc(sizeof(float) * (size_t)len);
  for (int32_t i = 0; i < len; ++i) a[i] = 0.25f;
  CHECK(le_engine_import_track(e, 0, a, len) == LE_OK);
  free(a);
  const int shared =
      mode != LE_LOOPER_MODE_FREE && mode != LE_LOOPER_MODE_SONG;
  CHECK(le_engine_commit_session(e, shared ? len : 0, 0) == LE_OK);
  drain(e);
  return e;
}

static void test_import_beside_a_playing_loop(void) {
  printf("test_import_beside_a_playing_loop\n");
  le_engine* e = it_rig_with(LE_LOOPER_MODE_MULTI, 4800);
  CHECK(le_engine_play(e, 0) == LE_OK);
  rr_pump(e, NULL, 1000, 100);
  const int32_t at = it_rig(e).master_position_frames;
  CHECK(at == 1000);
  /* The track's own level stays, and only the pair's pans are set. A mute ends,
   * on both sides, as for a recording. */
  le_mix_settings gain;
  memset(&gain, 0, sizeof(gain));
  gain.revision = 1;
  gain.track_gain_mask = 1u << 2;
  gain.track_gain[2] = 0.5f;
  CHECK(le_engine_set_mix(e, &gain) == LE_OK);
  CHECK(le_engine_set_lane_mute(e, 2, 0, 1) == LE_OK);
  drain(e);
  CHECK(it_import(e, 2, 4800, 0, 0) == LE_OK);
  const le_track_snapshot s = it_track(e, 2);
  CHECK(s.state == LE_TRACK_STOPPED && s.length_frames == 4800);
  CHECK(s.multiple == 1 && s.lane_count == 2);
  CHECK(s.undo_depth == 1 && s.redo_depth == 0);
  CHECK(s.muted == 0 && load_i32(&e->tracks[2].lanes[1].a_muted) == 0);
  CHECK(load_f32(&e->tracks[2].a_gain_bits) == 0.5f);
  CHECK(load_f32(&e->tracks[2].lanes[0].a_pan_bits) == -1.0f);
  CHECK(load_f32(&e->tracks[2].lanes[1].a_pan_bits) == 1.0f);
  const float* l = bb_live(e, 2, 0);
  const float* r = bb_live(e, 2, 1);
  int wrong = 0;
  for (int f = 0; f < 4800; ++f) {
    wrong += l[f] != (float)(f + 1) || r[f] != -(float)(f + 1);
  }
  CHECK(wrong == 0);
  /* The playing loop did not move. */
  CHECK(it_track(e, 0).state == LE_TRACK_PLAYING);
  CHECK(it_rig(e).master_position_frames == at);
  CHECK(it_rig(e).master_length_frames == 4800);
  /* It plays in the loop's place, not from its own top. */
  CHECK(le_engine_set_lane_mute(e, 0, 0, 1) == LE_OK);
  CHECK(le_engine_play(e, 2) == LE_OK);
  rr_pump(e, NULL, 1000, 100); /* past the fades */
  float out[2];
  rr_pump(e, out, 1, 1);
  CHECK(out[1] == 0.5f * -2001.0f);
  le_engine_destroy(e);
}

/* A file shorter than its place plays from the top, fades out and leaves
 * silence; a longer one is refused, never cut. */
static void test_import_shorter_and_longer_than_the_loop(void) {
  printf("test_import_shorter_and_longer_than_the_loop\n");
  le_engine* e = it_rig_with(LE_LOOPER_MODE_MULTI, 4800);
  CHECK(it_import(e, 2, 4801, 4800, 0) == LE_ERR_TOO_LONG);
  CHECK(it_import(e, 2, 3000, 0, 0) == LE_ERR_MODE_MISMATCH);
  CHECK(it_import(e, 2, 9600, 0, 0) == LE_ERR_MODE_MISMATCH);
  CHECK(it_track(e, 2).state == LE_TRACK_EMPTY);
  CHECK(it_track(e, 2).lane_count == 1);
  CHECK(it_import(e, 2, 3000, 4800, 0) == LE_OK);
  CHECK(it_track(e, 2).length_frames == 4800);
  const float* r = bb_live(e, 2, 1);
  CHECK(r[0] == -1.0f && r[2519] == -2520.0f); /* 10 ms of fade: 480 frames */
  CHECK(r[2760] > -2761.0f && r[2760] < 0.0f && r[2999] == 0.0f);
  int wrong = 0;
  for (int f = 3000; f < 4800; ++f) wrong += r[f] != 0.0f;
  CHECK(wrong == 0);
  le_engine_destroy(e);

  /* Sync takes a half or twice the loop; Free takes any length. */
  e = it_rig_with(LE_LOOPER_MODE_SYNC, 4800);
  CHECK(it_import(e, 1, 2400, 0, 0) == LE_OK);
  CHECK(it_track(e, 1).sync_divisor == 2);
  CHECK(it_import(e, 2, 9600, 0, 0) == LE_OK);
  CHECK(it_track(e, 2).multiple == 2);
  CHECK(it_import(e, 3, 7200, 0, 0) == LE_ERR_MODE_MISMATCH);
  le_engine_destroy(e);
  e = it_rig_with(LE_LOOPER_MODE_FREE, 4800);
  CHECK(it_import(e, 1, 7201, 0, 0) == LE_OK);
  CHECK(it_track(e, 1).length_frames == 7201);
  CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_NONE);
  le_engine_destroy(e);
}

static void test_import_refusals(void) {
  printf("test_import_refusals\n");
  le_engine* e = it_rig_with(LE_LOOPER_MODE_MULTI, 4800);
  uint64_t receipt = 0;
  CHECK(it_import(e, 0, 4800, 0, 0) == LE_ERR_NOT_READY); /* holds a take */
  CHECK(it_import(e, 2, 4800, 0, 1) == LE_ERR_TRACKS_CHANGED);
  CHECK(it_import(e, 2, 4800, -1, 0) == LE_ERR_INVALID);
  CHECK(it_import(e, 2, 4800, 0, -1) == LE_ERR_INVALID);
  /* Another rate, a render beside the file, a render with an import's fields,
   * a track of one lane. */
  const le_mix_settings two = bb_lanes(2, 2);
  le_backing_buffer* file = it_file(4800, 44100);
  le_bounce_request q = {0};
  q.destination = 2;
  q.topology = &two;
  q.buffer = file;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_INVALID);
  le_backing_buffer_free(file);
  file = it_file(4800, RR_SR);
  q.buffer = file;
  q.job = 1;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_INVALID);
  q.job = 0;
  q.topology = NULL;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_INVALID);
  q.topology = &two;
  q.buffer = NULL;
  q.bars = 1;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_INVALID);
  /* One import at a time on a track. */
  q.buffer = file;
  q.bars = 0;
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_OK);
  CHECK(le_engine_bounce(e, &q, &receipt) == LE_ERR_NOT_READY);
  le_backing_buffer_free(file);
  drain(e);
  CHECK(it_track(e, 2).state == LE_TRACK_STOPPED);
  le_engine_destroy(e);

  /* While a session opens, its first track is loaded and not committed. */
  e = rr_engine();
  float loaded[480] = {0};
  CHECK(le_engine_import_track(e, 0, loaded, 480) == LE_OK);
  CHECK(it_import(e, 2, 4800, 0, 0) == LE_ERR_NOT_READY);
  CHECK(it_import(e, 2, IT_LEN, 0, 2) == LE_ERR_TRACKS_CHANGED);
  le_engine_destroy(e);

  /* Longer than the longest loop. */
  e = le_engine_create();
  CHECK(le_engine_configure(e, RR_SR, 1, 2, 4800) == LE_OK);
  const int32_t max = e->max_loop_frames;
  CHECK(it_import(e, 0, max + 1, 0, 0) == LE_ERR_CAPACITY);
  CHECK(it_track(e, 0).state == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* On an empty rig the file is the loop, its tempo a first recording's guess or
 * the bars the player confirmed; a Clear of the rig forgets either. */
static void test_import_defines_the_loop(void) {
  printf("test_import_defines_the_loop\n");
  for (int bars = 0; bars <= 2; bars += 2) {
    le_engine* e = rr_engine();
    CHECK(it_import(e, 1, IT_LEN, 0, bars) == LE_OK);
    le_snapshot rig = it_rig(e);
    CHECK(rig.master_length_frames == IT_LEN);
    CHECK(rig.tempo_source == LE_TEMPO_SOURCE_DERIVED);
    CHECK(rig.tempo_bpm == (bars ? 200.0f : 100.0f));
    CHECK(rig.loop_bars == (bars ? 2 : 1));
    CHECK(it_track(e, 1).multiple == 1);
    /* Undo empties the rig with its tempo, Redo brings both back. */
    CHECK(le_engine_undo(e, 1) == LE_ERR_INVALID);
    CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
    rig = it_rig(e);
    CHECK(it_track(e, 1).state == LE_TRACK_EMPTY);
    CHECK(rig.master_length_frames == 0);
    CHECK(rig.tempo_source == LE_TEMPO_SOURCE_NONE);
    CHECK(bb_recover(e, 1, 1, NULL, 0, NULL) == LE_OK);
    rig = it_rig(e);
    CHECK(it_track(e, 1).state == LE_TRACK_STOPPED);
    CHECK(rig.master_length_frames == IT_LEN);
    CHECK(rig.tempo_bpm == (bars ? 200.0f : 100.0f));
    CHECK(rig.loop_bars == (bars ? 2 : 1));
    CHECK(le_engine_clear(e, 1) == LE_OK);
    drain(e);
    CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_NONE);
    CHECK(it_rig(e).master_length_frames == 0);
    le_engine_destroy(e);
  }
  /* An undone import took its loop along: another track defines one. */
  for (int bars = 0; bars <= 2; bars += 2) {
    le_engine* u = rr_engine();
    CHECK(it_import(u, 1, IT_LEN, 0, bars) == LE_OK);
    CHECK(bb_recover(u, 1, 0, NULL, 0, NULL) == LE_OK);
    CHECK(it_import(u, 2, IT_LEN / 2, 0, bars / 2) == LE_OK);
    CHECK(it_rig(u).master_length_frames == IT_LEN / 2);
    /* Its Redo waits for that loop to go: Multi has takes of one length. */
    CHECK(it_track(u, 1).redo_depth == 1);
    CHECK(bb_recover(u, 1, 1, NULL, 0, NULL) == LE_ERR_MODE_MISMATCH);
    CHECK(bb_recover(u, 2, 0, NULL, 0, NULL) == LE_OK);
    CHECK(bb_recover(u, 1, 1, NULL, 0, NULL) == LE_OK);
    CHECK(it_rig(u).master_length_frames == IT_LEN);
    le_engine_destroy(u);
  }
  /* 2.4 s cannot be nine bars: 900 BPM. */
  le_engine* e = rr_engine();
  CHECK(it_import(e, 1, IT_LEN, 0, 9) == LE_ERR_INVALID);
  CHECK(it_rig(e).master_length_frames == 0);
  le_engine_destroy(e);
}

/* The bars replace a tempo the player had set; Undo gives it back, and Redo
 * takes it again. Without bars the set tempo stays. */
static void test_import_over_a_set_tempo(void) {
  printf("test_import_over_a_set_tempo\n");
  const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_FREE};
  for (int m = 0; m < 2; ++m) {
    le_engine* e = rr_engine();
    CHECK(le_engine_set_looper_mode(e, modes[m]) == LE_OK);
    CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
    drain(e);
    CHECK(it_import(e, 0, IT_LEN, 0, 0) == LE_OK);
    CHECK(it_rig(e).tempo_bpm == 90.0f);
    CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
    CHECK(it_rig(e).tempo_bpm == 90.0f);
    CHECK(it_import(e, 0, IT_LEN, 0, 2) == LE_OK);
    for (int k = 0; k < 2; ++k) {
      CHECK(it_rig(e).tempo_bpm == 200.0f);
      CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_DERIVED);
      CHECK(it_rig(e).loop_bars == (m == 0 ? 2 : 0));
      CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
      CHECK(it_rig(e).tempo_bpm == 90.0f);
      CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_MANUAL);
      CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
    }
    /* A tempo set after the Undo is newer than the import's. */
    CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
    CHECK(le_engine_set_tempo(e, 80.0f) == LE_OK);
    drain(e);
    CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
    CHECK(it_rig(e).tempo_bpm == 80.0f);
    le_engine_destroy(e);
  }
}

/* Free has no loop to keep the tempo with: a Clear's Undo still brings the
 * bars' tempo back, unless a take was made without one since. */
static void test_import_cleared_in_free(void) {
  printf("test_import_cleared_in_free\n");
  for (int newer = 0; newer < 2; ++newer) {
    le_engine* e = rr_engine();
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    drain(e);
    CHECK(it_import(e, 0, IT_LEN, 0, 2) == LE_OK);
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    drain(e);
    le_engine_drain_events(e);
    CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_NONE);
    if (newer) CHECK(it_import(e, 1, 4800, 0, 0) == LE_OK);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    drain(e);
    CHECK(it_track(e, 0).length_frames == IT_LEN);
    CHECK(it_rig(e).tempo_bpm == (newer ? 0.0f : 200.0f));
    le_engine_destroy(e);
  }
}

/* A recording of `frames` frames on `ch`, closed. */
static void it_record(le_engine* e, int32_t ch, int frames) {
  CHECK(le_engine_record(e, ch) == LE_OK);
  rr_pump(e, NULL, frames, 256);
  CHECK(le_engine_record(e, ch) == LE_OK);
  rr_pump(e, NULL, 1024, 256);
  CHECK(it_track(e, ch).state == LE_TRACK_PLAYING);
}

/* An Undo to empty keeps the loop's length for its Redo. An import on that
 * track is a new first take and defines its own; on another track it joins the
 * loop the Redo still needs. */
static void test_import_after_an_undone_take(void) {
  printf("test_import_after_an_undone_take\n");
  le_engine* e = rr_engine();
  it_record(e, 0, 96000);
  const int32_t was = it_rig(e).master_length_frames;
  CHECK(was > 0 && was != IT_LEN);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  CHECK(it_rig(e).master_length_frames == was);
  CHECK(it_import(e, 1, IT_LEN, 0, 0) == LE_ERR_MODE_MISMATCH);
  CHECK(it_import(e, 1, IT_LEN, 0, 2) == LE_ERR_TRACKS_CHANGED);
  CHECK(it_import(e, 0, IT_LEN, 0, 0) == LE_OK);
  CHECK(it_rig(e).master_length_frames == IT_LEN);
  CHECK(it_rig(e).tempo_bpm == 100.0f);
  CHECK(it_track(e, 0).multiple == 1);
  CHECK(it_track(e, 0).redo_depth == 0);
  le_engine_destroy(e);
}

/* A take cleared on another track was cut to another loop: an import that
 * defines the loop retires its way back, as a recording does. One that joins
 * a loop leaves it alone. */
static void test_import_retires_other_cleared_takes(void) {
  printf("test_import_retires_other_cleared_takes\n");
  le_engine* e = rr_engine();
  it_record(e, 0, 96000);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  rr_pump(e, NULL, 256, 256);
  le_engine_drain_events(e);
  CHECK(it_track(e, 0).clear_restore == 1);
  CHECK(it_import(e, 1, IT_LEN, 0, 0) == LE_OK);
  CHECK(it_track(e, 0).clear_restore == 0);
  CHECK(le_engine_undo(e, 0) != LE_OK);
  le_engine_destroy(e);

  /* The one under the import goes too: Undo leaves the track empty. */
  e = rr_engine();
  it_record(e, 0, 96000);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  rr_pump(e, NULL, 256, 256);
  le_engine_drain_events(e);
  CHECK(it_import(e, 0, IT_LEN, 0, 0) == LE_OK);
  CHECK(it_track(e, 0).undo_depth == 1);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  CHECK(it_track(e, 0).clear_restore == 0);
  CHECK(le_engine_undo(e, 0) != LE_OK);
  CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
  CHECK(bb_live(e, 0, 1)[7] == -8.0f);
  le_engine_destroy(e);

  /* An import the device never applied takes nothing away. */
  e = rr_engine();
  it_record(e, 0, 96000);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  rr_pump(e, NULL, 256, 256);
  le_engine_drain_events(e);
  uint64_t receipt = 0;
  CHECK(it_post(e, 1, IT_LEN, 0, 0, &receipt) == LE_OK);
  le_bounce_abandon_all(e);
  CHECK(it_track(e, 0).clear_restore == 1);
  le_engine_destroy(e);

  e = it_rig_with(LE_LOOPER_MODE_MULTI, 4800);
  CHECK(it_import(e, 1, 4800, 0, 0) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  CHECK(it_import(e, 2, 4800, 0, 0) == LE_OK);
  CHECK(it_track(e, 1).clear_restore == 1);
  CHECK(le_engine_undo(e, 1) == LE_OK); /* the Clear, not the import */
  drain(e);
  CHECK(it_track(e, 1).length_frames == 4800);
  le_engine_destroy(e);
}

/* Another track is recording the take that defines the loop, or starts it
 * between admission and the callback: the import changes nothing. */
static void test_import_yields_to_a_first_recording(void) {
  printf("test_import_yields_to_a_first_recording\n");
  le_engine* e = rr_engine();
  CHECK(le_engine_record(e, 0) == LE_OK);
  rr_pump(e, NULL, 512, 256);
  CHECK(it_import(e, 1, IT_LEN, 0, 0) == LE_ERR_NOT_READY);
  CHECK(it_import(e, 1, IT_LEN, 0, 2) == LE_ERR_TRACKS_CHANGED);
  le_engine_destroy(e);

  e = rr_engine();
  uint64_t receipt = 0;
  CHECK(it_post(e, 1, IT_LEN, 0, 0, &receipt) == LE_OK);
  store_i32(&e->tracks[0].a_state, LE_TRACK_RECORDING); /* a callback start */
  drain(e);
  le_engine_drain_events(e);
  int32_t result = LE_OK;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  CHECK(result == LE_ERR_NOT_READY);
  CHECK(it_track(e, 1).state == LE_TRACK_EMPTY);
  CHECK(it_track(e, 1).undo_depth == 0);
  CHECK(it_rig(e).master_length_frames == 0);
  store_i32(&e->tracks[0].a_state, LE_TRACK_EMPTY);
  CHECK(it_import(e, 1, IT_LEN, 0, 0) == LE_OK);
  le_engine_destroy(e);
}

/* A tempo the player tapped comes back with the Undo, as a typed one does. */
static void test_import_over_a_tapped_tempo(void) {
  printf("test_import_over_a_tapped_tempo\n");
  le_engine* e = rr_engine();
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  drain(e);
  rr_pump(e, NULL, 32000, 256); /* 90 BPM */
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  drain(e);
  const float tapped = it_rig(e).tempo_bpm;
  CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_TAPPED);
  CHECK(it_import(e, 0, IT_LEN, 0, 2) == LE_OK);
  CHECK(it_rig(e).tempo_bpm == 200.0f);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  CHECK(it_rig(e).tempo_bpm == tapped);
  le_engine_destroy(e);
}

/* The callback moves the loop itself, as an external clock does, between
 * admission and the install: the import no longer fits, and changes nothing. */
static void test_import_after_the_loop_moved(void) {
  printf("test_import_after_the_loop_moved\n");
  le_engine* e = it_rig_with(LE_LOOPER_MODE_MULTI, 4800);
  uint64_t receipt = 0;
  CHECK(it_post(e, 2, 4800, 0, 0, &receipt) == LE_OK);
  le_loop_clock_set_length(&e->clock, 6000);
  store_i32(&e->a_master_len, 6000);
  drain(e);
  le_engine_drain_events(e);
  int32_t result = LE_OK;
  CHECK(le_engine_read_request_result(e, receipt, &result) == LE_OK);
  CHECK(result == LE_ERR_NOT_READY);
  CHECK(it_track(e, 2).state == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* Undo gives back the lane count, and a take cleared before the import. */
static void test_import_undo_gives_the_track_back(void) {
  printf("test_import_undo_gives_the_track_back\n");
  le_engine* e = it_rig_with(LE_LOOPER_MODE_MULTI, 4800);
  float take[4800];
  for (int i = 0; i < 4800; ++i) take[i] = 0.5f;
  CHECK(it_import(e, 1, 4800, 0, 0) == LE_OK);
  const le_mix_settings one = bb_lanes(1, 1);
  CHECK(bb_recover(e, 1, 0, NULL, 0, &one) == LE_ERR_INVALID); /* Redo needs 2 */
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  CHECK(it_track(e, 1).state == LE_TRACK_EMPTY);
  CHECK(it_rig(e).master_length_frames == 4800);
  CHECK(bb_recover(e, 1, 1, NULL, 0, NULL) == LE_OK);
  CHECK(it_track(e, 1).length_frames == 4800);
  CHECK(bb_live(e, 1, 1)[7] == -8.0f);
  /* An overdub is an ordinary layer on it: its Undo comes first. */
  CHECK(le_engine_play(e, 1) == LE_OK);
  rr_pump(e, NULL, 256, 256);
  CHECK(le_engine_record(e, 1) == LE_OK);
  for (int k = 0; k < 40; ++k) {
    process_const(e, 0.0f, 0, take);
    rr_pump(e, NULL, 256, 256);
    le_engine_drain_events(e);
  }
  CHECK(le_engine_record(e, 1) == LE_OK);
  rr_pump(e, NULL, 4800, 256);
  le_engine_drain_events(e);
  const int32_t depth = it_track(e, 1).undo_depth;
  CHECK(depth > 1);
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_ERR_TRACKS_CHANGED);
  le_engine_destroy(e);
}

static void test_import_survives_a_reopen(void) {
  printf("test_import_survives_a_reopen\n");
  le_engine* e = rr_engine();
  CHECK(it_import(e, 1, IT_LEN, 0, 2) == LE_OK);
  int32_t outcome = -99, mask = -99;
  CHECK(le_engine_reopen_configured(e, RR_SR, 1, 2, 0, &outcome, &mask) ==
        LE_OK);
  CHECK(outcome == LE_REOPEN_RETAINED && mask == 0);
  CHECK(it_track(e, 1).length_frames == IT_LEN);
  CHECK(it_rig(e).tempo_bpm == 200.0f && it_rig(e).loop_bars == 2);
  CHECK(bb_live(e, 1, 0)[7] == 8.0f);
  /* One the callback never applied leaves the track empty. */
  uint64_t receipt = 0;
  CHECK(it_post(e, 2, IT_LEN, 0, 0, &receipt) == LE_OK);
  CHECK(le_engine_reopen_configured(e, RR_SR, 1, 2, 0, &outcome, &mask) ==
        LE_OK);
  CHECK(e->tracks[2].bounce_inflight == NULL);
  CHECK(it_track(e, 2).state == LE_TRACK_EMPTY);
  CHECK(it_import(e, 2, IT_LEN, 0, 0) == LE_OK);
  le_engine_destroy(e);
}

static void run_import_take_tests(void) {
  test_import_beside_a_playing_loop();
  test_import_shorter_and_longer_than_the_loop();
  test_import_refusals();
  test_import_defines_the_loop();
  test_import_over_a_set_tempo();
  test_import_cleared_in_free();
  test_import_after_an_undone_take();
  test_import_retires_other_cleared_takes();
  test_import_yields_to_a_first_recording();
  test_import_over_a_tapped_tempo();
  test_import_after_the_loop_moved();
  test_import_undo_gives_the_track_back();
  test_import_survives_a_reopen();
}
