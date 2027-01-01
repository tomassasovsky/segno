/* Audio & tempo follow (#1179 Part 4a): a song-tempo change retimes the
 * shared clock and every following track reads its take at speed * len /
 * span. Literal oracles: every fixture imports a ramp (pcm[i] == i), so the
 * dry output IS the read index. At 4 kHz one 4/4 bar at 120 BPM is 8000
 * frames; at 90 BPM the retimed master is round(8000 * 120 / 90) = 10667. */

#define TF_SR 4000
#define TF_LEN 8000
#define TF_LEN90 10667
#define TF_TURN (TF_SR / 100) /* the turn window a retime opens (4a L1) */

static float tf_ramp[TF_LEN];

static uint64_t tf_follow(le_engine* e, int channel, int value) {
  uint64_t id = 0;
  CHECK(le_engine_set_follow_tempo(e, channel, value, &id) == LE_OK && id);
  return id;
}

/* Pitch Follows speed for every track: the ramp oracles read the varispeed
 * head itself. With Pitch Unchanged (the default) a retimed track plays
 * through the pitch bridge until its stretch render lands (#1675), which
 * test_engine_pitch_keep.h covers. */
static void tf_varispeed(le_engine* e) {
  uint64_t id = 0;
  CHECK(le_engine_set_pitch_mode(e, -1, 1, &id) == LE_OK && id);
}

/* Processes `frames` frames of `input` in blocks of 64 into out (or a
 * scratch buffer). */
static void tf_process(le_engine* e, float* out, int frames, float input) {
  float scratch[64];
  for (int at = 0; at < frames; at += 64) {
    const int n = frames - at < 64 ? frames - at : 64;
    process_const(e, input, n, out ? out + at : scratch);
  }
}

/* `tracks` ramps of TF_LEN on a one-bar 120 BPM grid, Follow default
 * `follow`, playing from the top. */
static le_engine* tf_fixture(int tracks, int follow, int max_frames) {
  for (int i = 0; i < TF_LEN; ++i) tf_ramp[i] = (float)i;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, max_frames) == LE_OK);
  for (int t = 0; t < tracks; ++t) {
    CHECK(le_engine_import_track(e, t, tf_ramp, TF_LEN) == LE_OK);
  }
  CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  drain(e);
  tf_varispeed(e);
  if (follow) {
    const uint64_t id = tf_follow(e, -1, 1);
    drain(e);
    fade_result(e, id, LE_OK);
  }
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  tf_process(e, NULL, TF_LEN, 0.0f); /* one lap: the Play's fade-in (#1400) */
  return e;
}

static le_snapshot tf_snap(le_engine* e) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  return s;
}

/* Retiming to 90 scales the clock and the phase, keeps the bar, moves the
 * beats and reads the take at 8000 / 10667 with the origin kept; the wrap
 * lands exactly on the clock's. The old head reads on through a turn window
 * (4a L1), after which the read is the ramp oracle exactly. Back to 120 is
 * the identity head again, bit-exact, the phase carrying its fraction. */
static void test_follow_retime_ratio_and_identity(void) {
  printf("test_follow_retime_ratio_and_identity\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  static float out[3 * TF_LEN];
  tf_process(e, out, 2000, 0.0f);
  CHECK(out[1999] == 1999.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tempo_follow == LE_TEMPO_FOLLOW_RETIMES);
  CHECK(s.recorded_tempo_bpm == 120.0f && s.follow_tempo == 1);
  CHECK(s.current_beat == 0); /* the last frame read is 1999, beat 0 */
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  const int n = TF_LEN90 - 2666 + 1000; /* across the wrap */
  tf_process(e, out, n, 0.0f);
  const double r = 8000.0 / 10667.0;
  int bad = 0;
  for (int k = TF_TURN; k < n; ++k) {
    bad += fabs(out[k] - speed_ramp_at(le_head_wrap(r * (2666 + k), TF_LEN),
                                       TF_LEN)) >= 2e-3;
  }
  CHECK(bad == 0);
  /* Inside the window the blend stays between the two heads' reads: the
   * old one on at 1 from 2000, the new one at 0.75 from 1999.5 (the
   * clock's whole 2666 x 0.75; the old head alone was a half-sample step
   * back). No step: each frame moves less than 1.1. */
  for (int k = 0; k < TF_TURN; ++k) {
    CHECK(out[k] >= 1999.49f + 0.75f * k && out[k] <= 2000.01f + k);
    if (k > 0) CHECK(out[k] - out[k - 1] > 0.5f && out[k] - out[k - 1] < 1.1f);
  }
  CHECK(out[TF_LEN90 - 2666] == 0.0f); /* the clock's top is the take's */
  s = tf_snap(e);
  CHECK(s.tempo_bpm == 90.0f && s.master_length_frames == TF_LEN90);
  CHECK(s.loop_bars == 1 && s.recorded_tempo_bpm == 120.0f);
  CHECK(s.tracks[0].head_rate_milli == 749);
  CHECK(s.tracks[0].length_frames == TF_LEN); /* the take is untouched */
  /* The beats divide the new length: beat 2 starts at 5334, not 4000. */
  tf_process(e, NULL, 5333 - 1000 + 1, 0.0f); /* last frame at 5333 */
  CHECK(tf_snap(e).current_beat == 1);
  tf_process(e, NULL, 1, 0.0f);
  CHECK(tf_snap(e).current_beat == 2);
  /* Back to the recorded tempo: the recorded length and the identity head,
   * continuing from the scaled phase. */
  const int32_t at90 = tf_snap(e).master_position_frames;
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, out, 9000, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN && s.tracks[0].head_rate_milli == 1000);
  bad = 0;
  for (int k = TF_TURN + 1; k < 9000; ++k) {
    const float want = out[k - 1] == TF_LEN - 1 ? 0.0f : out[k - 1] + 1.0f;
    bad += out[k] != want || out[k] != (float)(int)out[k];
  }
  CHECK(bad == 0);
  /* 2000 scaled to 2666.75: the 0.75 rides into the way back. */
  const int64_t home = (int64_t)floor((at90 + 0.75) * TF_LEN / TF_LEN90);
  CHECK(out[TF_TURN] == (float)((home + TF_TURN) % TF_LEN));
  le_engine_destroy(e);
}

/* A take recorded at the new tempo plays at its own speed while the old one
 * stretches; back at the old tempo they swap roles, and a punch-in is
 * refused on whichever take a retime moved off its span. */
static void test_follow_new_take_at_new_tempo(void) {
  printf("test_follow_new_take_at_new_tempo\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 128, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_record(e, 0) == LE_ERR_TRANSFORMED); /* off its span */
  /* ...and a punch-in that fires anyway is dropped by the callback. */
  static float before[TF_LEN], after[TF_LEN];
  CHECK(le_engine_export_track(e, 0, before, TF_LEN) == TF_LEN);
  CHECK(le_push(e, LE_CMD_RECORD, 0, 0.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.25f);
  CHECK(tf_snap(e).tracks[0].state == LE_TRACK_PLAYING);
  CHECK(le_engine_export_track(e, 0, after, TF_LEN) == TF_LEN);
  int changed = 0;
  for (int i = 0; i < TF_LEN; ++i) changed += after[i] != before[i];
  CHECK(changed == 0);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tf_process(e, NULL, 4000, 0.25f);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tracks[1].state == LE_TRACK_PLAYING);
  CHECK(s.tracks[1].length_frames == TF_LEN90);
  CHECK(s.tracks[1].head_rate_milli == 1000);
  CHECK(s.tracks[0].head_rate_milli == 749);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  CHECK(s.tracks[1].head_rate_milli == 1333); /* 10667 / 8000 */
  CHECK(le_engine_record(e, 1) == LE_ERR_TRANSFORMED);
  CHECK(le_engine_record(e, 0) == LE_OK); /* home again */
  le_engine_destroy(e);
}

/* A track that keeps its recorded speed reads on continuously through the
 * retime at rate 1, its lap its own; its punch-in is refused all the same;
 * Stop/Play re-anchors it on the song clock; turning Follow on for it
 * re-rates it from the index it was reading. */
static void test_follow_off_detaches(void) {
  printf("test_follow_off_detaches\n");
  le_engine* e = tf_fixture(2, 1, 4 * TF_LEN);
  uint64_t id = tf_follow(e, 1, 0);
  CHECK(le_engine_set_track_mute(e, 0, 1) == LE_OK); /* hear track 1 alone */
  tf_process(e, NULL, TF_LEN, 0.0f); /* a lap: the mute's fade (#1400) ends */
  static float out[2 * TF_LEN];
  tf_process(e, out, 3000, 0.0f);
  fade_result(e, id, LE_OK);
  le_snapshot s = tf_snap(e);
  CHECK(s.tracks[1].follow_override == 0 && s.tracks[0].follow_override == -1);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, out + 3000, 9000, 0.0f);
  int bad = 0;
  for (int k = 1; k < 12000; ++k) bad += out[k] != (float)(k % TF_LEN);
  CHECK(bad == 0); /* one continuous lap of 8000, not the song's 10667 */
  s = tf_snap(e);
  CHECK(s.tracks[1].head_rate_milli == 1000 && s.tracks[0].head_rate_milli == 749);
  CHECK(le_engine_record(e, 1) == LE_ERR_TRANSFORMED);
  /* Follow on for it: the index continues, then advances at 0.75. */
  id = tf_follow(e, 1, -1);
  tf_process(e, out, 400, 0.0f);
  fade_result(e, id, LE_OK);
  CHECK(fabsf(out[0] - (float)(12000 % TF_LEN)) < 1.0f);
  for (int k = 200; k < 400; ++k) {
    CHECK(fabsf(out[k] - out[k - 1] - (float)(8000.0 / 10667.0)) < 1e-3f);
  }
  CHECK(tf_snap(e).tracks[1].head_rate_milli == 749);
  le_engine_destroy(e);
}

/* What keeps the tempo locked: no follower, no bar grid, a capture or its
 * punch tail, and a length the buffers cannot hold. The setting validates
 * its arguments. */
static void test_follow_guards(void) {
  printf("test_follow_guards\n");
  uint64_t id;
  {
    le_engine* idle = le_engine_create();
    CHECK(le_engine_set_follow_tempo(idle, -1, 1, &id) == LE_ERR_NOT_RUNNING);
    le_engine_destroy(idle);
  }
  le_engine* e = tf_fixture(1, 0, 4 * TF_LEN);
  CHECK(le_engine_set_follow_tempo(e, -1, -1, &id) == LE_ERR_INVALID && !id);
  CHECK(le_engine_set_follow_tempo(e, -2, 1, &id) == LE_ERR_INVALID);
  CHECK(le_engine_set_follow_tempo(e, 0, 2, &id) == LE_ERR_INVALID);
  CHECK(le_engine_set_follow_tempo(e, LE_MAX_TRACKS, 1, &id) == LE_ERR_INVALID);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_NO_FOLLOWER);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == TF_LEN);
  /* An override alone makes a follower. */
  id = tf_follow(e, 0, 1);
  drain(e);
  fade_result(e, id, LE_OK);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_RETIMES);
  /* Overdubbing, then its punch tail, keep it locked. */
  CHECK(le_engine_record(e, 0) == LE_OK);
  tf_process(e, NULL, 64, 0.25f);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_BUSY);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).tempo_bpm == 120.0f);
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f); /* the tail is still writing */
  CHECK(tf_snap(e).tempo_bpm == 120.0f);
  settle_layers(e);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).master_length_frames == TF_LEN90);
  le_engine_destroy(e);
  /* 10667 frames do not fit a 10000-frame rig: nothing changes. */
  e = tf_fixture(1, 1, 10000);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_ERR_CAPACITY);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == TF_LEN);
  CHECK(le_engine_set_tempo(e, 100.0f) == LE_OK); /* 9600 fits */
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).master_length_frames == 9600);
  le_engine_destroy(e);
  /* No bar grid: nothing to follow, the tempo stays. */
  e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  CHECK(le_engine_import_track(e, 0, tf_ramp, TF_LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, TF_LEN, 0) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  drain(e);
  id = tf_follow(e, -1, 1);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  fade_result(e, id, LE_OK);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_NO_GRID);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == TF_LEN);
  le_engine_destroy(e);
}

/* A Sync division keeps whole slices: 10667 rounds up to 10668, the half
 * reads 4000 / 5334 and laps twice per bar. A switch to Free re-clocks
 * every take at its own length. */
static void test_follow_division_and_mode_switch(void) {
  printf("test_follow_division_and_mode_switch\n");
  for (int i = 0; i < TF_LEN; ++i) tf_ramp[i] = (float)i;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  /* Sync before the import: Multi holds no division (SEG-200). */
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  CHECK(le_engine_import_track(e, 0, tf_ramp, TF_LEN) == LE_OK);
  CHECK(le_engine_import_track(e, 1, tf_ramp, TF_LEN / 2) == LE_OK);
  CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  drain(e);
  tf_varispeed(e);
  uint64_t id = tf_follow(e, -1, 1);
  CHECK(le_engine_set_track_mute(e, 0, 1) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  fade_result(e, id, LE_OK);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  static float out[2 * TF_LEN];
  tf_process(e, out, 2 * 5334 + 10, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == 10668 && s.master_length_frames % 2 == 0);
  CHECK(s.tracks[1].head_rate_milli == 749 && s.tracks[0].head_rate_milli == 749);
  const double r = 4000.0 / 5334.0;
  int bad = 0;
  for (int k = TF_TURN; k < 2 * 5334 + 10; ++k) {
    bad += fabs(out[k] - speed_ramp_at(le_head_wrap(r * k, 4000), 4000)) >= 2e-3;
  }
  CHECK(bad == 0);
  CHECK(out[5334] == 0.0f && out[2 * 5334] == 0.0f); /* two laps a bar */
  /* Stopped, a switch to Free re-clocks the takes at their own lengths:
   * each plays at its recorded rate again. (Before SEG-200 the switch went
   * to Multi, which now refuses the half.) */
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_MULTI) ==
        LE_MODE_GATE_SPANS);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  s = tf_snap(e);
  CHECK(s.tracks[0].head_rate_milli == 1000 && s.tracks[1].head_rate_milli == 1000);
  CHECK(le_engine_record(e, 0) == LE_OK); /* back on its span */
  le_engine_destroy(e);
}

/* A take cleared and restored after a retime comes back at the retimed
 * clock's ratio, its punch-in refused until the tempo returns. */
static void test_follow_clear_undo_keeps_ratio(void) {
  printf("test_follow_clear_undo_keeps_ratio\n");
  le_engine* e = tf_fixture(2, 1, 4 * TF_LEN);
  tf_process(e, NULL, 128, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).tracks[1].head_rate_milli == 1000); /* empty: the Speed */
  CHECK(le_engine_undo(e, 1) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tracks[1].state == LE_TRACK_PLAYING);
  CHECK(s.tracks[1].head_rate_milli == 749);
  CHECK(le_engine_record(e, 1) == LE_ERR_TRANSFORMED);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).tracks[1].head_rate_milli == 1000);
  CHECK(le_engine_record(e, 1) == LE_OK);
  le_engine_destroy(e);
}

/* The offline stem reproduces the live mix sample-exactly through a retime,
 * a Speed step composing with it (1/2 * 8000 / 10667), a Follow-off turn and
 * the way back, from the logged spans and indices. */
static void test_follow_render_parity(void) {
  printf("test_follow_render_parity\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  const char* dir = render_test_dir("follow-render");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  static float live[5 * TF_LEN], replay[5 * TF_LEN];
  int at = 0;
  tf_process(e, live, 2000, 0.0f);
  at += 2000;
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, live + at, 9000, 0.0f);
  at += 9000;
  uint64_t id = speed_set(e, 1, 2);
  tf_process(e, live + at, 3001, 0.0f);
  at += 3001;
  fade_result(e, id, LE_OK);
  CHECK(tf_snap(e).tracks[0].head_rate_milli == 374);
  id = tf_follow(e, 0, 0); /* keeps its recorded speed: 1/2 alone */
  tf_process(e, live + at, 2003, 0.0f);
  at += 2003;
  fade_result(e, id, LE_OK);
  id = tf_follow(e, 0, -1);
  tf_process(e, live + at, 1000, 0.0f);
  at += 1000;
  fade_result(e, id, LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, live + at, 1500, 0.0f);
  at += 1500;
  id = speed_set(e, 1, 1);
  tf_process(e, live + at, 1500, 0.0f);
  at += 1500;
  fade_result(e, id, LE_OK);
  CHECK(le_perf_disarm(e) == LE_OK);
  CHECK(tf_snap(e).tracks[0].head_rate_milli == 1000);
  float pcm[TF_LEN];
  CHECK(le_engine_export_track(e, 0, pcm, TF_LEN) == TF_LEN);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, TF_LEN, TF_SR);
  fade_finalize_manifest(dir,
    "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
    "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  const int frames = test_read_wet_stem(dir, 0, replay, 5 * TF_LEN);
  CHECK(frames == at);
  int bad = 0, first = -1;
  for (int i = 0; i < frames; ++i) {
    if (fabsf(replay[i] - live[i]) >= 2e-3f) {
      if (first < 0) first = i;
      ++bad;
    }
  }
  if (bad) printf("  first mismatch at %d: live %f replay %f\n", first,
                  live[first], replay[first]);
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* A master recorded live at a set tempo latches it as the recorded tempo
 * (the snapshot shows it), and a later retime scales from it. */
static void test_follow_live_master_latches(void) {
  printf("test_follow_live_master_latches\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tf_process(e, NULL, TF_LEN, 0.25f);
  CHECK(le_engine_record(e, 0) == LE_OK); /* finalize: one bar */
  tf_process(e, NULL, 1024, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN && s.loop_bars == 1);
  CHECK(s.recorded_tempo_bpm == 120.0f);
  const uint64_t id = tf_follow(e, -1, 1);
  tf_process(e, NULL, 64, 0.0f);
  fade_result(e, id, LE_OK);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN90 && s.recorded_tempo_bpm == 120.0f);
  /* Clearing the last take: no recorded tempo, and the tempo is free. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.recorded_tempo_bpm == 0.0f && s.tempo_follow == LE_TEMPO_FOLLOW_FREE);
  le_engine_destroy(e);
}

/* A capture armed after a retime renders the stem from the span the arm
 * logs (PERF_ARM's 329), sample-exactly. */
static void test_follow_arm_while_retimed(void) {
  printf("test_follow_arm_while_retimed\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 1500, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 777, 0.0f);
  const char* dir = render_test_dir("follow-arm");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  static float live[3 * TF_LEN], replay[3 * TF_LEN];
  const int total = 2 * TF_LEN90;
  tf_process(e, live, total, 0.0f);
  CHECK(le_perf_disarm(e) == LE_OK);
  float pcm[TF_LEN];
  CHECK(le_engine_export_track(e, 0, pcm, TF_LEN) == TF_LEN);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, TF_LEN, TF_SR);
  fade_finalize_manifest(dir,
    "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
    "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  const int frames = test_read_wet_stem(dir, 0, replay, 3 * TF_LEN);
  CHECK(frames == total);
  int bad = 0;
  for (int i = 0; i < frames; ++i) bad += fabsf(replay[i] - live[i]) >= 2e-3f;
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* 4a H1: after a retime, clearing the LAST take and undoing it brings the
 * take back on the retimed clock at the retimed ratio, the recorded tempo
 * still the one it was laid down at; the way home is exact. */
static void test_follow_clear_last_take_undo(void) {
  printf("test_follow_clear_last_take_undo\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 128, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == 0 && s.tracks[0].state == LE_TRACK_EMPTY);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.tracks[0].state == LE_TRACK_PLAYING);
  CHECK(s.master_length_frames == TF_LEN90 && s.tempo_bpm == 90.0f);
  CHECK(s.tracks[0].head_rate_milli == 749);
  CHECK(s.recorded_tempo_bpm == 120.0f);
  CHECK(le_engine_record(e, 0) == LE_ERR_TRANSFORMED);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN && s.tracks[0].head_rate_milli == 1000);
  CHECK(le_engine_record(e, 0) == LE_OK);
  le_engine_destroy(e);
}

/* 4a M1: within LE_TEMPO_SNAP_BPM of the recorded tempo the song returns
 * to it exactly (tempo, length, every take on its span); beyond it the
 * bar count sets the length and the take stays off its span. */
static void test_follow_snap_to_recorded(void) {
  printf("test_follow_snap_to_recorded\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 128, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_set_tempo(e, 120.04f) == LE_OK); /* a rounded display */
  tf_process(e, NULL, 64, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == TF_LEN);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_set_tempo(e, 120.06f) == LE_OK); /* a real change */
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.tempo_bpm == 120.06f && s.master_length_frames == 7996);
  CHECK(le_engine_record(e, 0) == LE_ERR_TRANSFORMED);
  le_engine_destroy(e);
}

/* 4a M2 (plan 4.2): the new length is round(bars x frames_per_bar), not the
 * recorded length scaled. A master played a little long (8010 frames, one
 * bar at 120) retimes to the bar at 90, 10667, not 10680; the recorded
 * tempo brings back its own 8010. */
static void test_follow_length_on_the_bar(void) {
  printf("test_follow_length_on_the_bar\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tf_process(e, NULL, 8010, 0.25f);
  tg_keep_pressed_length(e, 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  tg_keep_pressed_length(e, 0);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == 8010 && s.loop_bars == 1);
  CHECK(s.recorded_tempo_bpm == 120.0f);
  const uint64_t id = tf_follow(e, -1, 1);
  tf_process(e, NULL, 64, 0.0f);
  fade_result(e, id, LE_OK);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).master_length_frames == TF_LEN90);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == 8010 && s.tracks[0].head_rate_milli == 1000);
  le_engine_destroy(e);
}

/* 4a L1: a retime neither clicks nor drifts. Across twenty retimes at
 * assorted positions the ramp's output bends without a corner: the step
 * from one frame to the next changes by under 0.4 (a linear window at two
 * rates bends it by up to their difference, 0.25; a bare switch adds up to a
 * sample of index), because the old head reads on through the turn window.
 * Fifty immediate 90/120 pairs leave the song where it would have been
 * without them (the phase keeps its fraction). */
static void test_follow_retime_no_click_no_drift(void) {
  printf("test_follow_retime_no_click_no_drift\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  static float out[40 * 211];
  int at = 0;
  for (int i = 0; i < 20; ++i) {
    CHECK(le_engine_set_tempo(e, i % 2 ? 120.0f : 90.0f) == LE_OK);
    tf_process(e, out + at, 211 + 13 * i, 0.0f);
    at += 211 + 13 * i;
  }
  int corners = 0;
  for (int k = 2; k < at; ++k) {
    if (out[k] > 7900.0f || out[k - 2] > 7900.0f || out[k] < 100.0f) continue;
    const float bend = (out[k] - out[k - 1]) - (out[k - 1] - out[k - 2]);
    if ((bend > 0.4f || bend < -0.4f) && corners++ == 0) {
      printf("  first corner at %d: %f %f %f\n", k, out[k - 2], out[k - 1],
             out[k]);
    }
  }
  CHECK(corners == 0);
  le_engine_destroy(e);
  e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 1201, 0.0f);
  const int32_t start = tf_snap(e).master_position_frames;
  for (int i = 0; i < 50; ++i) {
    CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
    CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
    tf_process(e, NULL, 64, 0.0f);
  }
  const int32_t end = tf_snap(e).master_position_frames;
  const int32_t want = (start + 50 * 64) % TF_LEN;
  CHECK(end - want <= 1 && want - end <= 1);
  le_engine_destroy(e);
}

/* Part 4b: a Session recall of a retimed rig with takes at two tempi. The
 * snapshot carries the recorded pair and each take's span; a fresh engine
 * restores the recorded tempo, imports the takes with their spans, commits
 * at the recorded length and retimes: every take reads at the ratio it had,
 * the clock exactly the saved one. */
static void test_follow_session_recall_spans(void) {
  printf("test_follow_session_recall_spans\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 128, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tf_process(e, NULL, 4000, 0.25f);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.recorded_tempo_bpm == 120.0f && s.recorded_length_frames == TF_LEN);
  CHECK(s.master_length_frames == TF_LEN90);
  CHECK(s.tracks[0].span_frames == TF_LEN && s.tracks[1].span_frames == 0);
  CHECK(s.tracks[1].length_frames == TF_LEN90);
  static float take0[TF_LEN], take1[TF_LEN90];
  CHECK(le_engine_export_track(e, 0, take0, TF_LEN) == TF_LEN);
  CHECK(le_engine_export_track(e, 1, take1, TF_LEN90) == TF_LEN90);
  le_engine_destroy(e);
  /* What a Session saves for track 1: span 0 means the clock in force. */
  const int32_t span1 = s.tracks[1].span_frames > 0 ? s.tracks[1].span_frames
                                                     : s.master_length_frames;
  e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  CHECK(le_engine_import_span(e, 0, TF_LEN) == LE_ERR_INVALID); /* no take */
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  /* The recall installs Follow before the takes (Part 4b's order). */
  const uint64_t id = tf_follow(e, -1, 1);
  drain(e);
  fade_result(e, id, LE_OK);
  CHECK(le_engine_import_track(e, 0, take0, TF_LEN) == LE_OK);
  CHECK(le_engine_import_track(e, 1, take1, TF_LEN90) == LE_OK);
  CHECK(le_engine_import_span(e, 1, 4 * TF_LEN + 1) == LE_ERR_INVALID);
  CHECK(le_engine_import_span(e, 1, span1) == LE_OK);
  CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
  drain(e);
  CHECK(le_engine_import_span(e, 1, span1) == LE_ERR_INVALID); /* committed */
  s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN && s.recorded_tempo_bpm == 120.0f);
  CHECK(s.tracks[1].span_frames == TF_LEN90 && s.tracks[1].multiple == 1);
  CHECK(s.tracks[1].head_rate_milli == 1333); /* parked at its span's rate */
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  drain(e);
  s = tf_snap(e);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  CHECK(s.tracks[1].head_rate_milli == 1333); /* its take over the bar */
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN90 && s.recorded_tempo_bpm == 120.0f);
  CHECK(s.tracks[0].head_rate_milli == 749 && s.tracks[1].head_rate_milli == 1000);
  CHECK(le_engine_record(e, 1) == LE_OK); /* on its span: overdub allowed */
  le_engine_destroy(e);
  /* A span belongs to the take it was given for: a fresh lane-0 import
   * (a retried load) starts without one. */
  e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  /* Sync: track 1 is two laps of its span, which Multi does not hold
   * (SEG-200). */
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  CHECK(le_engine_import_track(e, 0, take0, TF_LEN) == LE_OK);
  CHECK(le_engine_import_span(e, 0, TF_LEN90) == LE_OK);
  CHECK(le_engine_import_track(e, 0, take0, TF_LEN) == LE_OK);
  /* Two laps laid down at 180 BPM (5333 each) on the 8000 recorded clock:
   * the laps come from the span, 10666 / 5333 = 2, not from the clock. */
  CHECK(le_engine_import_track(e, 1, take1, 2 * 5333) == LE_OK);
  CHECK(le_engine_import_span(e, 1, 5333) == LE_OK);
  /* The layered import's first image starts a new take the same way. */
  CHECK(le_engine_import_track(e, 2, take0, TF_LEN) == LE_OK);
  CHECK(le_engine_import_span(e, 2, TF_LEN90) == LE_OK);
  CHECK(le_engine_import_layer(e, 2, 0, 0, take0, TF_LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
  drain(e);
  s = tf_snap(e);
  CHECK(s.tracks[0].span_frames == 0 && s.tracks[0].head_rate_milli == 1000);
  CHECK(s.tracks[1].multiple == 2 && s.tracks[1].span_frames == 5333);
  CHECK(s.tracks[2].span_frames == 0);
  le_engine_destroy(e);
}

/* ---- SEG-209: a switch between Multi, Sync and Band keeps the tempo ----
 * A pulse on beat 3 of each take shows where it plays. */

/* Waits for the top of the loop, then records one pass of `bar` frames on
 * `ch` with a pulse at its half. */
static void tf_record_pulse(le_engine* e, int ch, int bar) {
  while (tf_snap(e).master_length_frames > 0 &&
         tf_snap(e).master_position_frames != 0) {
    tf_process(e, NULL, 1, 0.0f);
  }
  CHECK(le_engine_record(e, ch) == LE_OK);
  tf_process(e, NULL, bar / 2, 0.0f);
  tf_process(e, NULL, 200, 0.5f);
  tf_process(e, NULL, bar - bar / 2 - 200, 0.0f);
  CHECK(le_engine_record(e, ch) == LE_OK);
  drain(e);
}

/* Follow on in Multi: one bar at 120 on track 0, then one at 90 on track 1,
 * left running. */
static le_engine* tf_two_tempos(void) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  tf_varispeed(e);
  const uint64_t id = tf_follow(e, -1, 1);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  drain(e);
  fade_result(e, id, LE_OK);
  tf_record_pulse(e, 0, TF_LEN);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  tf_record_pulse(e, 1, TF_LEN90);
  tf_process(e, NULL, 1024, 0.0f);
  const le_snapshot s = tf_snap(e);
  CHECK(s.tracks[0].length_frames == TF_LEN);
  CHECK(s.tracks[1].length_frames == TF_LEN90);
  return e;
}

/* Where `ch` alone pulses in its first three laps from the loop's top. */
static void tf_pulses(le_engine* e, int ch, int32_t at[3]) {
  for (int t = 0; t < 3; ++t) le_engine_set_track_mute(e, t, t != ch);
  drain(e);
  /* A lap for the mutes' ramps, then from the top. */
  tf_process(e, NULL, 1024, 0.0f);
  while (tf_snap(e).master_position_frames != 0) tf_process(e, NULL, 1, 0.0f);
  int found = 0, quiet = 1000;
  at[0] = at[1] = at[2] = -1;
  for (int i = 0; i < 3 * TF_LEN90 + 64; ++i) {
    float out;
    process_const(e, 0.0f, 1, &out);
    if (fabsf(out) > 0.1f) {
      if (quiet > 400 && found < 3) at[found++] = i;
      quiet = 0;
    } else {
      ++quiet;
    }
  }
}

static void tf_check_in_time(le_engine* e, int tracks) {
  for (int ch = 0; ch < tracks; ++ch) {
    int32_t at[3];
    tf_pulses(e, ch, at);
    for (int k = 0; k < 3; ++k) {
      const int32_t want = TF_LEN90 / 2 + k * TF_LEN90;
      if (at[k] < want - 2 || at[k] > want + 2) {
        printf("  track %d lap %d pulses at %d, want %d\n", ch, k, at[k], want);
      }
      CHECK(at[k] >= want - 2 && at[k] <= want + 2);
    }
  }
}

/* Two one-bar takes recorded at 120 and at 90 play together in Multi, so
 * Sync and Band take them, and back to Multi: the song stays at 90, each take
 * keeps its ratio, and their pulses still fall together. */
static void test_follow_mode_switch_keeps_tempo(void) {
  printf("test_follow_mode_switch_keeps_tempo\n");
  le_engine* e = tf_two_tempos();
  tf_check_in_time(e, 2);
  static const int32_t modes[] = {LE_LOOPER_MODE_SYNC, LE_LOOPER_MODE_BAND,
                                  LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_BAND};
  for (int m = 0; m < 4; ++m) {
    CHECK(le_engine_looper_mode_gate(e, modes[m]) == LE_MODE_GATE_PLAYING);
    CHECK(le_engine_looper_mode_unfit(e, modes[m]) == 0);
    CHECK(le_engine_set_looper_mode(e, modes[m]) == LE_OK);
    tf_process(e, NULL, 1024, 0.0f);
    le_snapshot s = tf_snap(e);
    CHECK(s.looper_mode == modes[m]);
    CHECK(s.tempo_bpm == 90.0f && s.recorded_tempo_bpm == 120.0f);
    CHECK(s.master_length_frames == TF_LEN90 && s.loop_bars == 1);
    CHECK(s.tracks[0].head_rate_milli == 749);
    CHECK(s.tracks[1].head_rate_milli == 1000);
    for (int t = 0; t < 2; ++t) {
      CHECK(s.tracks[t].state == LE_TRACK_STOPPED);
      CHECK(s.tracks[t].multiple == 1 && s.tracks[t].sync_divisor == 0);
      CHECK(le_engine_play(e, t) == LE_OK);
    }
    drain(e);
    /* Band's sections play one at a time (#1323). */
    if (modes[m] != LE_LOOPER_MODE_BAND) tf_check_in_time(e, 2);
  }
  /* The way home still works: the recorded tempo and length, exactly. */
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == TF_LEN && s.tempo_bpm == 120.0f);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  CHECK(s.tracks[1].head_rate_milli == 1333);
  le_engine_destroy(e);
}

/* SEG-200's lengths hold across tempos, counted in laps: a half recorded at
 * 120 beside a loop recorded at 90 fits Sync and Band and not Multi, and the
 * half is the track to clear. */
static void test_follow_mode_gate_counts_laps(void) {
  printf("test_follow_mode_gate_counts_laps\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
  /* Two bars, so the half is a whole one. */
  CHECK(le_engine_set_time_signature(e, 2, 4) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  for (int i = 0; i < TF_LEN; ++i) tf_ramp[i] = (float)i;
  CHECK(le_engine_import_track(e, 0, tf_ramp, TF_LEN) == LE_OK);
  CHECK(le_engine_import_track(e, 1, tf_ramp, TF_LEN / 2) == LE_OK);
  CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  drain(e);
  tf_varispeed(e);
  const uint64_t id = tf_follow(e, -1, 1);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  fade_result(e, id, LE_OK);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  const int32_t clock = tf_snap(e).master_length_frames;
  CHECK(clock == 10668); /* whole for the half */
  /* A Sync take starts and ends at the loop's top. */
  CHECK(le_engine_record(e, 2) == LE_OK);
  for (int i = 0; i < 2 * clock &&
                  tf_snap(e).tracks[2].state != LE_TRACK_RECORDING; ++i) {
    tf_process(e, NULL, 1, 0.25f);
  }
  tf_process(e, NULL, clock - 64, 0.25f);
  CHECK(le_engine_record(e, 2) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tracks[2].length_frames == clock && s.tracks[2].multiple == 1);
  for (int t = 0; t < 3; ++t) CHECK(le_engine_stop_track(e, t) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_BAND) ==
        LE_MODE_GATE_OPEN);
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_MULTI) ==
        LE_MODE_GATE_SPANS);
  CHECK(le_engine_looper_mode_unfit(e, LE_LOOPER_MODE_MULTI) == 0x2);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.looper_mode == LE_LOOPER_MODE_BAND && s.tempo_bpm == 90.0f);
  CHECK(s.master_length_frames == clock);
  CHECK(s.tracks[1].sync_divisor == 2 && s.tracks[1].head_rate_milli == 749);
  CHECK(s.tracks[2].multiple == 1 && s.tracks[2].head_rate_milli == 1000);
  /* The half as the timing track: the loop becomes it, at the same tempo,
   * and the others are two laps of it, each at its ratio. */
  CHECK(le_engine_crown_primary(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.looper_mode == LE_LOOPER_MODE_SYNC && s.tempo_bpm == 90.0f);
  CHECK(s.master_length_frames == clock / 2);
  CHECK(s.tracks[0].multiple == 2 && s.tracks[0].head_rate_milli == 749);
  CHECK(s.tracks[1].multiple == 1 && s.tracks[1].sync_divisor == 0);
  CHECK(s.tracks[1].head_rate_milli == 749);
  CHECK(s.tracks[2].multiple == 2 && s.tracks[2].head_rate_milli == 1000);
  le_engine_destroy(e);
}

/* Free and Song have no shared loop: each take returns to its own length
 * there, and two lengths from two tempos do not make a shared loop again. */
static void test_follow_mode_switch_to_free_drops_the_ratio(void) {
  printf("test_follow_mode_switch_to_free_drops_the_ratio\n");
  le_engine* e = tf_two_tempos();
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  const le_snapshot s = tf_snap(e);
  CHECK(s.looper_mode == LE_LOOPER_MODE_FREE);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  CHECK(s.tracks[1].head_rate_milli == 1000);
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_SYNC) ==
        LE_MODE_GATE_SPANS);
  le_engine_destroy(e);
}

/* Undo of a clear measures the takes that stay in laps too: with one take
 * from 90 running at 100, the take from 120 comes back. The gate sees that
 * restore before the callback has applied it. */
static void test_follow_undo_beside_another_tempo(void) {
  printf("test_follow_undo_beside_another_tempo\n");
  le_engine* e = tf_two_tempos();
  CHECK(le_engine_set_tempo(e, 100.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).master_length_frames == 9600);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).tracks[0].state == LE_TRACK_EMPTY);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_SYNC) ==
        LE_MODE_GATE_PLAYING); /* not applied yet */
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  const le_snapshot s = tf_snap(e);
  CHECK(s.looper_mode == LE_LOOPER_MODE_SYNC && s.tempo_bpm == 100.0f);
  CHECK(s.master_length_frames == 9600);
  CHECK(s.tracks[0].length_frames == TF_LEN);
  CHECK(s.tracks[0].head_rate_milli == 833);
  CHECK(s.tracks[1].head_rate_milli == 1111);
  le_engine_destroy(e);
}

/* Multiply and Divide re-clock a lone take to its own length, which is not
 * the loop while the take plays at another tempo: refused until the tempo
 * returns, and so is the Undo of one (SEG-209). */
static void test_follow_length_edit_waits_for_the_tempo(void) {
  printf("test_follow_length_edit_waits_for_the_tempo\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  uint64_t id = 0;
  CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) ==
        LE_ERR_MODE_MISMATCH);
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
  tf_process(e, NULL, 512, 0.0f);
  le_snapshot s = tf_snap(e);
  CHECK(s.tracks[0].length_frames == 2 * TF_LEN);
  CHECK(s.master_length_frames == 2 * TF_LEN && s.loop_bars == 2);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  const int32_t clock = tf_snap(e).master_length_frames;
  CHECK(clock == 21333);
  CHECK(le_engine_undo(e, 0) == LE_ERR_MODE_MISMATCH);
  /* The switch leaves the loop as it is. */
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.looper_mode == LE_LOOPER_MODE_SYNC && s.tempo_bpm == 90.0f);
  CHECK(s.master_length_frames == clock);
  CHECK(s.tracks[0].length_frames == 2 * TF_LEN);
  CHECK(s.tracks[0].head_rate_milli == 750);
  /* Back at 120 the doubled take is the whole loop, at its own speed. */
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  s = tf_snap(e);
  CHECK(s.master_length_frames == 2 * TF_LEN);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  tf_process(e, NULL, 512, 0.0f);
  s = tf_snap(e);
  CHECK(s.tracks[0].length_frames == TF_LEN);
  CHECK(s.master_length_frames == TF_LEN);
  le_engine_destroy(e);
}

/* A capture across such a switch: the stem renders the stopped gap and the
 * take at its kept ratio from the top, as it was heard. */
static void test_follow_mode_switch_render_parity(void) {
  printf("test_follow_mode_switch_render_parity\n");
  le_engine* e = tf_fixture(1, 1, 4 * TF_LEN);
  const char* dir = render_test_dir("follow-mode-switch");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  static float live[5 * TF_LEN], replay[5 * TF_LEN];
  int at = 0;
  tf_process(e, live, 2000, 0.0f);
  at += 2000;
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  tf_process(e, live + at, 3000, 0.0f);
  at += 3000;
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  tf_process(e, live + at, 1500, 0.0f);
  at += 1500;
  CHECK(tf_snap(e).looper_mode == LE_LOOPER_MODE_SYNC);
  CHECK(tf_snap(e).tracks[0].state == LE_TRACK_STOPPED);
  CHECK(le_engine_play(e, 0) == LE_OK);
  tf_process(e, live + at, 12000, 0.0f);
  at += 12000;
  CHECK(le_perf_disarm(e) == LE_OK);
  CHECK(tf_snap(e).tracks[0].head_rate_milli == 749);
  float pcm[TF_LEN];
  CHECK(le_engine_export_track(e, 0, pcm, TF_LEN) == TF_LEN);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, TF_LEN, TF_SR);
  fade_finalize_manifest(dir,
    "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
    "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  const int frames = test_read_wet_stem(dir, 0, replay, 5 * TF_LEN);
  CHECK(frames == at);
  int bad = 0, first = -1;
  for (int i = 0; i < frames; ++i) {
    if (fabsf(replay[i] - live[i]) >= 2e-3f && bad++ == 0) first = i;
  }
  if (bad) printf("  %d mismatches, first at %d: live %f replay %f\n", bad,
                  first, live[first], replay[first]);
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* ---- SEG-211: a take an Undo or Redo brings back keeps its ratio ----
 * Its laps count against the loop it was recorded on, whatever happened to
 * the song's loop while the track was empty. */

static void tf_tempo(le_engine* e, float bpm, int32_t loop) {
  CHECK(le_engine_set_tempo(e, bpm) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  const le_snapshot s = tf_snap(e);
  if (s.master_length_frames != loop) {
    printf("  loop %d at %g, want %d\n", s.master_length_frames, bpm, loop);
  }
  CHECK(s.master_length_frames == loop);
}

static void tf_clear(le_engine* e, int ch) {
  CHECK(le_engine_clear_undoable(e, ch) == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
  CHECK(tf_snap(e).tracks[ch].state == LE_TRACK_EMPTY);
}

/* Track `ch` holds a take of `multiple` laps (or 1 / `divisor` of one) read
 * at `rate` thousandths of its speed. */
static void tf_check_take(le_engine* e, int ch, int32_t multiple,
                          int32_t divisor, int32_t rate) {
  const le_snapshot s = tf_snap(e);
  const le_track_snapshot* t = &s.tracks[ch];
  if (t->multiple != multiple || t->sync_divisor != divisor ||
      t->head_rate_milli != rate) {
    printf("  track %d: multiple %d divisor %d rate %d, want %d %d %d\n", ch,
           t->multiple, t->sync_divisor, t->head_rate_milli, multiple, divisor,
           rate);
  }
  CHECK(t->state == LE_TRACK_PLAYING || t->state == LE_TRACK_STOPPED);
  CHECK(t->multiple == multiple && t->sync_divisor == divisor);
  CHECK(t->head_rate_milli == rate);
}

static void tf_undo(le_engine* e, int ch) {
  const int32_t rc = le_engine_undo(e, ch);
  if (rc != LE_OK) printf("  undo of track %d: %d\n", ch, rc);
  CHECK(rc == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
}

static void tf_redo(le_engine* e, int ch) {
  const int32_t rc = le_engine_redo(e, ch);
  if (rc != LE_OK) printf("  redo of track %d: %d\n", ch, rc);
  CHECK(rc == LE_OK);
  tf_process(e, NULL, 64, 0.0f);
}

/* At half the recorded tempo the take's length divides the loop: it is still
 * one lap at half speed, not a half of the loop at full speed. The tempo
 * moves before the clear, or between the clear and its Undo. */
static void test_follow_undo_at_half_tempo(void) {
  printf("test_follow_undo_at_half_tempo\n");
  for (int late = 0; late < 2; ++late) {
    le_engine* e = tf_fixture(2, 1, 4 * TF_LEN);
    if (!late) tf_tempo(e, 60.0f, 2 * TF_LEN);
    tf_clear(e, 1);
    if (late) tf_tempo(e, 60.0f, 2 * TF_LEN);
    tf_undo(e, 1);
    tf_check_take(e, 0, 1, 0, 500);
    tf_check_take(e, 1, 1, 0, 500);
    tf_tempo(e, 120.0f, TF_LEN);
    tf_check_take(e, 1, 1, 0, 1000);
    le_engine_destroy(e);
  }
}

/* A take from neither the first nor the current tempo comes back, beside
 * another take and as the last one of the rig. */
static void test_follow_undo_from_a_third_tempo(void) {
  printf("test_follow_undo_from_a_third_tempo\n");
  le_engine* e = tf_two_tempos();
  tf_tempo(e, 100.0f, 9600);
  tf_clear(e, 1);
  CHECK(le_engine_history_mode_gate(e, 2, 0) == LE_OK);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  CHECK(le_engine_looper_mode_gate(e, LE_LOOPER_MODE_SYNC) ==
        LE_MODE_GATE_PLAYING); /* it fits before the callback applies it */
  tf_process(e, NULL, 64, 0.0f);
  tf_check_take(e, 0, 1, 0, 833);
  tf_check_take(e, 1, 1, 0, 1111);
  tf_clear(e, 0);
  tf_clear(e, 1);
  CHECK(tf_snap(e).master_length_frames == 0);
  tf_undo(e, 1);
  le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == 9600 && s.recorded_tempo_bpm == 120.0f);
  tf_check_take(e, 1, 1, 0, 1111);
  tf_undo(e, 0);
  tf_check_take(e, 0, 1, 0, 833);
  tf_tempo(e, 120.0f, TF_LEN);
  tf_check_take(e, 0, 1, 0, 1000);
  tf_check_take(e, 1, 1, 0, 1333);
  le_engine_destroy(e);
}

/* Undo past the base take and its Redo follow the same rule, also when the
 * Redo comes before the callback has applied the Undo, and when the rest of
 * the rig was cleared in between. */
static void test_follow_redo_keeps_ratio(void) {
  printf("test_follow_redo_keeps_ratio\n");
  le_engine* e = tf_fixture(2, 1, 4 * TF_LEN);
  tf_undo(e, 1);
  CHECK(tf_snap(e).tracks[1].state == LE_TRACK_EMPTY);
  tf_tempo(e, 60.0f, 2 * TF_LEN);
  tf_redo(e, 1);
  tf_check_take(e, 1, 1, 0, 500);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  tf_redo(e, 1);
  tf_check_take(e, 1, 1, 0, 500);
  tf_undo(e, 1);
  tf_clear(e, 0);
  CHECK(tf_snap(e).master_length_frames == 0);
  tf_redo(e, 1);
  CHECK(tf_snap(e).master_length_frames == 2 * TF_LEN);
  tf_check_take(e, 1, 1, 0, 500);
  tf_undo(e, 0);
  tf_check_take(e, 0, 1, 0, 500);
  le_engine_destroy(e);
  /* The same from a third tempo, without the callback between the two. */
  e = tf_two_tempos();
  tf_tempo(e, 100.0f, 9600);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  tf_redo(e, 1);
  tf_check_take(e, 1, 1, 0, 1111);
  le_engine_destroy(e);
}

/* Takes from two tempos cleared together, or around a tempo change, come
 * back in one group before the callback runs, in either order. */
static void test_follow_grouped_undo_keeps_ratios(void) {
  printf("test_follow_grouped_undo_keeps_ratios\n");
  for (int first = 0; first < 2; ++first) {
    for (int between = 0; between < 2; ++between) {
      le_engine* e = tf_two_tempos();
      if (!between) tf_tempo(e, 100.0f, 9600);
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      if (between) {
        tf_process(e, NULL, 64, 0.0f);
        tf_tempo(e, 100.0f, 9600);
      }
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      tf_process(e, NULL, 64, 0.0f);
      CHECK(tf_snap(e).master_length_frames == 0);
      CHECK(le_engine_history_mode_gate(e, 3, 0) == LE_OK);
      CHECK(le_engine_undo(e, first) == LE_OK);
      CHECK(le_engine_undo(e, 1 - first) == LE_OK);
      tf_process(e, NULL, 64, 0.0f);
      CHECK(tf_snap(e).master_length_frames == 9600);
      tf_check_take(e, 0, 1, 0, 833);
      tf_check_take(e, 1, 1, 0, 1111);
      /* Redo clears them again, and Undo brings them back once more. */
      CHECK(le_engine_history_mode_gate(e, 3, 1) == LE_OK);
      for (int c = 0; c < 2; ++c) CHECK(le_engine_redo(e, c) == LE_OK);
      tf_process(e, NULL, 64, 0.0f);
      CHECK(tf_snap(e).master_length_frames == 0);
      for (int c = 0; c < 2; ++c) CHECK(le_engine_undo(e, c) == LE_OK);
      tf_process(e, NULL, 64, 0.0f);
      tf_check_take(e, 0, 1, 0, 833);
      tf_check_take(e, 1, 1, 0, 1111);
      le_engine_destroy(e);
    }
  }
}

/* A Multiply of the take that stays makes the loop longer at the same tempo:
 * the cleared take comes back at its own speed, half of the new loop. With
 * the doubled take cleared too, the first take alone is the loop again. */
static void test_follow_undo_after_a_length_edit(void) {
  printf("test_follow_undo_after_a_length_edit\n");
  le_engine* e = tf_fixture(2, 1, 8 * TF_LEN);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  tf_process(e, NULL, 1024, 0.0f);
  tf_clear(e, 1);
  uint64_t id = 0;
  CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
  tf_process(e, NULL, 512, 0.0f);
  CHECK(tf_snap(e).master_length_frames == 2 * TF_LEN);
  tf_undo(e, 1);
  tf_check_take(e, 1, 1, 2, 1000);
  tf_clear(e, 1);
  tf_tempo(e, 60.0f, 4 * TF_LEN);
  tf_undo(e, 1);
  tf_check_take(e, 0, 1, 0, 500);
  tf_check_take(e, 1, 1, 2, 500);
  le_engine_destroy(e);

  e = tf_fixture(2, 1, 8 * TF_LEN);
  tf_process(e, NULL, 1024, 0.0f);
  tf_clear(e, 1);
  CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
  tf_process(e, NULL, 512, 0.0f);
  tf_tempo(e, 60.0f, 4 * TF_LEN);
  tf_clear(e, 0);
  tf_undo(e, 1);
  CHECK(tf_snap(e).master_length_frames == 2 * TF_LEN);
  tf_check_take(e, 1, 1, 0, 500);
  le_engine_destroy(e);
}

/* A mode switch that makes a half the timing track halves the loop at the
 * same tempo: the cleared take comes back two laps long, at its ratio. */
static void test_follow_undo_after_a_mode_switch(void) {
  printf("test_follow_undo_after_a_mode_switch\n");
  for (int retimed = 0; retimed < 2; ++retimed) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, TF_SR, 1, 1, 4 * TF_LEN) == LE_OK);
    /* Two bars, so the half is a whole one. */
    CHECK(le_engine_set_time_signature(e, 2, 4) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
    drain(e);
    for (int i = 0; i < TF_LEN; ++i) tf_ramp[i] = (float)i;
    CHECK(le_engine_import_track(e, 0, tf_ramp, TF_LEN) == LE_OK);
    CHECK(le_engine_import_track(e, 1, tf_ramp, TF_LEN / 2) == LE_OK);
    CHECK(le_engine_commit_session(e, TF_LEN, 4) == LE_OK);
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    drain(e);
    tf_varispeed(e);
    const uint64_t id = tf_follow(e, -1, 1);
    CHECK(le_engine_play(e, 0) == LE_OK);
    drain(e);
    fade_result(e, id, LE_OK);
    if (retimed) tf_tempo(e, 90.0f, TF_LEN90 + 1);
    tf_clear(e, 0);
    CHECK(le_engine_crown_primary(e, 1) == LE_OK);
    drain(e);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
    tf_process(e, NULL, 64, 0.0f);
    CHECK(tf_snap(e).master_length_frames ==
          (retimed ? (TF_LEN90 + 1) / 2 : TF_LEN / 2));
    tf_undo(e, 0);
    tf_check_take(e, 0, 2, 0, retimed ? 749 : 1000);
    le_engine_destroy(e);
  }
}

/* A loop recorded on an empty rig is another loop. A take undone to empty
 * before it can still be redone, and compares in frames with it. */
static void test_follow_redo_beside_a_new_loop(void) {
  printf("test_follow_redo_beside_a_new_loop\n");
  static const int32_t loops[] = {TF_LEN, 6000};
  for (int k = 0; k < 2; ++k) {
    le_engine* e = tf_fixture(2, 1, 4 * TF_LEN);
    tf_tempo(e, 90.0f, TF_LEN90);
    tf_undo(e, 1);
    tf_clear(e, 0);
    CHECK(tf_snap(e).master_length_frames == 0);
    CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
    drain(e);
    tf_record_pulse(e, 2, loops[k]);
    tf_process(e, NULL, 64, 0.0f);
    CHECK(tf_snap(e).master_length_frames == loops[k]);
    if (loops[k] == TF_LEN) {
      tf_redo(e, 1);
      tf_check_take(e, 1, 1, 0, 1000);
      tf_undo(e, 1);
      tf_clear(e, 2);
      tf_record_pulse(e, 2, TF_LEN);
      tf_process(e, NULL, 64, 0.0f);
      tf_tempo(e, 90.0f, TF_LEN90); /* it follows the new loop's tempo */
      tf_redo(e, 1);
      tf_check_take(e, 1, 1, 0, 749);
    } else {
      CHECK(le_engine_redo(e, 1) == LE_ERR_MODE_MISMATCH);
    }
    le_engine_destroy(e);
  }
}

/* A tempo at which the loop would pass the longest loop is refused before it
 * is posted, and one that just fits is taken. */
static void test_follow_too_slow_is_refused(void) {
  printf("test_follow_too_slow_is_refused\n");
  /* 8000 frames at 120: 80 BPM needs 12000, 60 needs 16000. */
  le_engine* e = tf_fixture(1, 1, 12000);
  CHECK(le_engine_set_tempo(e, 60.0f) == LE_ERR_CAPACITY);
  CHECK(le_engine_set_tempo(e, 79.0f) == LE_ERR_CAPACITY);
  CHECK(le_engine_set_tempo(e, 0.0f) == LE_ERR_CAPACITY); /* clamps to 30 */
  drain(e);
  CHECK(tf_snap(e).tempo_bpm == 120.0f);
  CHECK(tf_snap(e).master_length_frames == TF_LEN);
  tf_tempo(e, 80.0f, 12000);
  CHECK(le_engine_set_tempo(e, 79.0f) == LE_ERR_CAPACITY);
  tf_tempo(e, 120.0f, TF_LEN);
  /* With no loop to retime any tempo goes. */
  tf_clear(e, 0);
  CHECK(le_engine_set_tempo(e, 60.0f) == LE_OK);
  drain(e);
  CHECK(tf_snap(e).tempo_bpm == 60.0f);
  le_engine_destroy(e);
  /* One that passes it by a rounding stops there (SEG-288): the loop was as
   * long as can be at another rate, and a frame at 44.1 kHz is up to five at
   * 192 kHz. 90 BPM needs 10667 frames. */
  e = tf_fixture(1, 1, TF_LEN90 - 5);
  tf_tempo(e, 90.0f, TF_LEN90 - 5);
  le_engine_destroy(e);
  e = tf_fixture(1, 1, TF_LEN90 - LE_RETIME_SLACK_FRAMES - 2);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_ERR_CAPACITY);
  le_engine_destroy(e);
}

/* A tapped tempo is known only to the callback, so one too slow for the loops
 * changes nothing and is counted; a tap that fits, or that finds no loop to
 * retime, is not. */
static void test_follow_too_slow_tap_is_counted(void) {
  printf("test_follow_too_slow_tap_is_counted\n");
  le_engine* e = tf_fixture(1, 1, 12000);
  CHECK(tf_snap(e).tap_tempo_refusals == 0u);
  /* A second apart: 60 BPM, a loop of 16000. */
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  tf_process(e, NULL, TF_SR, 0.0f);
  CHECK(tf_snap(e).tap_tempo_refusals == 0u);
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  drain(e);
  CHECK(tf_snap(e).tap_tempo_refusals == 1u);
  CHECK(tf_snap(e).tempo_bpm == 120.0f);
  CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_MANUAL);
  CHECK(tf_snap(e).master_length_frames == TF_LEN);
  /* 0.6 s: 100 BPM, 9600 frames, fits. */
  tf_process(e, NULL, TF_SR * 6 / 10, 0.0f);
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  drain(e);
  CHECK(tf_snap(e).tap_tempo_refusals == 1u);
  CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_TAPPED);
  CHECK(tf_snap(e).master_length_frames > TF_LEN);
  /* With no loop any tempo goes. */
  tf_clear(e, 0);
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  tf_process(e, NULL, TF_SR, 0.0f);
  CHECK(le_engine_tap_tempo(e) == LE_OK);
  drain(e);
  CHECK(tf_snap(e).tap_tempo_refusals == 1u);
  CHECK(tf_snap(e).tempo_bpm < 62.0f);
  le_engine_destroy(e);
}

static void run_tempo_follow_tests(void) {
  test_follow_too_slow_is_refused();
  test_follow_too_slow_tap_is_counted();
  test_follow_undo_at_half_tempo();
  test_follow_undo_from_a_third_tempo();
  test_follow_redo_keeps_ratio();
  test_follow_grouped_undo_keeps_ratios();
  test_follow_undo_after_a_length_edit();
  test_follow_undo_after_a_mode_switch();
  test_follow_redo_beside_a_new_loop();
  test_follow_mode_switch_render_parity();
  test_follow_length_edit_waits_for_the_tempo();
  test_follow_mode_switch_keeps_tempo();
  test_follow_mode_gate_counts_laps();
  test_follow_mode_switch_to_free_drops_the_ratio();
  test_follow_undo_beside_another_tempo();
  test_follow_session_recall_spans();
  test_follow_clear_last_take_undo();
  test_follow_snap_to_recorded();
  test_follow_length_on_the_bar();
  test_follow_retime_no_click_no_drift();
  test_follow_live_master_latches();
  test_follow_arm_while_retimed();
  test_follow_retime_ratio_and_identity();
  test_follow_new_take_at_new_tempo();
  test_follow_off_detaches();
  test_follow_guards();
  test_follow_division_and_mode_switch();
  test_follow_clear_undo_keeps_ratio();
  test_follow_render_parity();
}
