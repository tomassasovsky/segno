/* SEG-259: the stem of a first take against what the live engine played,
 * from the first frame the take is heard, in every looper mode and for each
 * way a take ends. The monitor is muted and no effect runs, so the captured
 * master is the track's own output and the dry stem must equal it sample for
 * sample. The input is never near zero, so a stem one frame early differs at
 * the frame it starts on. Included by test_engine_core.c after
 * test_engine_stop_tail_stems.h; it uses test_engine_overdub_replay.h's
 * manifest helper. */

#define FTS_TAKE 20000

typedef enum fts_end {
  FTS_PRESS,       /* a second Record press; the seam crossfade defers it */
  FTS_PRESS_SHORT, /* the same on a take too short for the crossfade */
  FTS_PRESET,      /* a one-bar length preset, which goes on into overdub */
  FTS_HAND_OFF,    /* Record on another empty track */
} fts_end;

static float fts_input(uint64_t frame) {
  return 0.1f + (float)(frame % 1009) / 4000.0f;
}

static void fts_pump(le_engine* e, uint64_t* at, int frames, int quiet) {
  float in[ODR_BLOCK], out[ODR_BLOCK];
  while (frames > 0) {
    const int n = frames > ODR_BLOCK ? ODR_BLOCK : frames;
    for (int i = 0; i < n; ++i) {
      in[i] = quiet ? 0.0f : fts_input(*at + (uint64_t)i);
    }
    le_engine_process(e, out, in, (uint32_t)n);
    le_engine_drain_events(e);
    *at += (uint64_t)n;
    frames -= n;
  }
}

static void run_first_take_case(int32_t mode, const char* mode_name,
                                fts_end end, const char* end_name) {
  char name[64];
  snprintf(name, sizeof(name), "first-take-%s-%s", mode_name, end_name);
  printf("  %s\n", name);
  const char* dir = render_test_dir(name);
  const int32_t sr = 48000;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, sr, 1, 1, 8 * sr) == LE_OK);
  CHECK(le_perf_set_follow_output(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  if (end == FTS_PRESET) {
    /* A bar of 38400 frames, counted by a silent click. (A preset needs room
     * for its bars at the slowest tempo, hence the 8 s loops.) */
    CHECK(le_engine_set_tempo(e, 300.0f) == LE_OK);
    CHECK(le_engine_set_click_volume(e, 0.0f) == LE_OK);
    CHECK(le_engine_set_click_mode(e, LE_CLICK_REC) == LE_OK);
    CHECK(le_engine_set_track_length_preset(e, 0, 1) == LE_OK);
  }
  drain(e);
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);

  uint64_t at = 0;
  fts_pump(e, &at, 300, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  int32_t len = FTS_TAKE;
  switch (end) {
    case FTS_PRESS:
      fts_pump(e, &at, len, 0);
      CHECK(le_engine_record(e, 0) == LE_OK);
      break;
    case FTS_PRESS_SHORT:
      len = 700;
      fts_pump(e, &at, len, 0);
      CHECK(le_engine_record(e, 0) == LE_OK);
      break;
    case FTS_PRESET:
      len = 38400;
      fts_pump(e, &at, len, 0);
      break;
    case FTS_HAND_OFF:
      fts_pump(e, &at, len, 0);
      CHECK(le_engine_record(e, 1) == LE_OK);
      break;
  }
  fts_pump(e, &at, sr / 100, 0); /* the crossfade's overlap */
  if (end == FTS_PRESET) {
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
    fts_pump(e, &at, 1000, 1);
    CHECK(le_engine_record(e, 0) == LE_OK); /* punch out */
  }
  /* Past two loop tops, but short of the end of the hand-off's second take,
   * which would join the master. */
  fts_pump(e, &at, end == FTS_HAND_OFF ? len - 1000 : 2 * len + 777, 1);
  settle_layers(e);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == len);

  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  const int32_t frames = (int32_t)snap.perf_frames;
  float* take = malloc((size_t)len * sizeof(float));
  float* live = calloc((size_t)frames, sizeof(float));
  float* stem = calloc((size_t)frames, sizeof(float));
  CHECK(take != NULL && live != NULL && stem != NULL);
  if (take == NULL || live == NULL || stem == NULL) {
    free(take);
    free(live);
    free(stem);
    le_engine_destroy(e);
    return;
  }
  CHECK(le_engine_export_track_lane(e, 0, 0, take, len) == len);
  char path[700];
  snprintf(path, sizeof(path), "%s/track0-lane0.wav", dir);
  test_write_wav_mono(path, take, len, sr);
  CHECK(le_perf_disarm(e) == LE_OK);
  char layers[2][64];
  odr_finalize_manifest(dir, 0, 0, snap.tracks[0].settled_take_id, 0, 0,
                        layers, 2);
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  snprintf(path, sizeof(path), "%s/master-001.wav", dir);
  FILE* mf = perf_fopen_payload(path);
  CHECK(mf != NULL);
  if (mf != NULL) {
    CHECK(fread(live, sizeof(float), (size_t)frames, mf) == (size_t)frames);
    fclose(mf);
  }
  CHECK(test_read_stem(dir, 0, stem, frames) == frames);

  int heard = -1, bad = 0, first_bad = -1;
  for (int i = 0; i < frames; ++i) {
    if (heard < 0 && live[i] != 0.0f) heard = i;
    if (fabsf(stem[i] - live[i]) > 1e-5f) {
      if (first_bad < 0) first_bad = i;
      ++bad;
    }
  }
  CHECK(heard >= 300 + len);
  CHECK(bad == 0);
  if (bad > 0) {
    printf("    heard from %d; %d frames differ, the first at %d\n", heard,
           bad, first_bad);
  }
  free(take);
  free(live);
  free(stem);
  le_engine_destroy(e);
}

static void test_first_take_stem_matches_live(void) {
  printf("test_first_take_stem_matches_live\n");
  static const struct {
    int32_t mode;
    const char* name;
  } modes[] = {{LE_LOOPER_MODE_MULTI, "multi"},
               {LE_LOOPER_MODE_SYNC, "sync"},
               {LE_LOOPER_MODE_SONG, "song"},
               {LE_LOOPER_MODE_BAND, "band"},
               {LE_LOOPER_MODE_FREE, "free"}};
  for (size_t m = 0; m < sizeof(modes) / sizeof(modes[0]); ++m) {
    run_first_take_case(modes[m].mode, modes[m].name, FTS_PRESS, "press");
    run_first_take_case(modes[m].mode, modes[m].name, FTS_PRESS_SHORT,
                        "short");
    run_first_take_case(modes[m].mode, modes[m].name, FTS_PRESET, "preset");
    if (modes[m].mode == LE_LOOPER_MODE_SONG) continue; /* waits its turn */
    run_first_take_case(modes[m].mode, modes[m].name, FTS_HAND_OFF,
                        "hand-off");
  }
}

static void run_first_take_stems_tests(void) {
  test_first_take_stem_matches_live();
}
