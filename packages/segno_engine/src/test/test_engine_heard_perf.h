/* #1713 part 2c: the heard image in a performance capture. Its layers and
 * restore images are staged with their heard images, the lanes' sources are
 * logged (LE_PLOG_HEARD_SOURCE), and the offline render's wet stem plays a
 * heard image where the rig played it. Included by test_engine_core.c after
 * test_engine_heard_edits.h (shares its fixtures and the perf render
 * helpers). */

/* A 32-bit float stereo WAV of `count` (L, R) pairs, the format
 * performance_repository writes a heard image's snapshot in. */
static void heard_write_wav_stereo(const char* path, const float* pairs,
                                   int32_t count, int32_t sample_rate) {
  FILE* f = fopen(path, "wb");
  CHECK(f != NULL);
  if (f == NULL) return;
  unsigned char header[44] = {0};
  const uint32_t data_bytes = (uint32_t)count * 2u * (uint32_t)sizeof(float);
  const uint32_t riff_size = 36 + data_bytes;
  const uint32_t fmt_size = 16;
  const uint16_t format = 3;
  const uint16_t channels = 2;
  const uint32_t rate = (uint32_t)sample_rate;
  const uint32_t byte_rate = rate * 2u * (uint32_t)sizeof(float);
  const uint16_t align = 2 * sizeof(float);
  const uint16_t bits = 32;
  memcpy(header + 0, "RIFF", 4);
  memcpy(header + 4, &riff_size, 4);
  memcpy(header + 8, "WAVE", 4);
  memcpy(header + 12, "fmt ", 4);
  memcpy(header + 16, &fmt_size, 4);
  memcpy(header + 20, &format, 2);
  memcpy(header + 22, &channels, 2);
  memcpy(header + 24, &rate, 4);
  memcpy(header + 28, &byte_rate, 4);
  memcpy(header + 32, &align, 2);
  memcpy(header + 34, &bits, 2);
  memcpy(header + 36, "data", 4);
  memcpy(header + 40, &data_bytes, 4);
  fwrite(header, 1, sizeof(header), f);
  fwrite(pairs, sizeof(float), 2 * (size_t)count, f);
  fclose(f);
}

enum { HP_SR = 4800, HP_LOOP = 8 };

/* render_test_dir for a test that may run before any perf test made the
 * captures' parent directory. */
static const char* heard_perf_dir(const char* name) {
  test_render_mkdir(perf_test_dir());
  return render_test_dir(name);
}

/* An arm snapshot for track 0 whose lane 0 holds a clean take of 0.5 and a
 * heard image of (0.3, 0.1), and the events.log header with the arm fact. */
static FILE* heard_perf_fixture(const char* dir, uint64_t capture_frames,
                                const char* layers) {
  char loops[700];
  snprintf(loops, sizeof(loops), "%s/loops", dir);
  test_render_mkdir(loops);
  float clean[HP_LOOP];
  float pairs[2 * HP_LOOP];
  for (int i = 0; i < HP_LOOP; ++i) {
    clean[i] = 0.5f;
    pairs[2 * i] = 0.3f;
    pairs[2 * i + 1] = 0.1f;
  }
  char path[760];
  snprintf(path, sizeof(path), "%s/clean.wav", loops);
  test_write_wav_mono(path, clean, HP_LOOP, HP_SR);
  snprintf(path, sizeof(path), "%s/heard.wav", loops);
  heard_write_wav_stereo(path, pairs, HP_LOOP, HP_SR);
  char manifest[2048];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\": %d, \"capture_frames\": %llu, "
           "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
           "\"tracks\": [{\"channel\": 0, \"lanes\": [{\"lane\": 0, "
           "\"deferred\": false, \"pcmRef\": \"loops/clean.wav\", "
           "\"heardPcmRef\": \"loops/heard.wav\"}]}]}, "
           "\"disarmSnapshot\": {\"tracks\": []}, \"layers\": [%s]}",
           HP_SR, (unsigned long long)capture_frames, layers);
  test_write_manifest(dir, manifest);
  snprintf(path, sizeof(path), "%s/events.log", dir);
  FILE* lf = fopen(path, "wb");
  CHECK(lf != NULL);
  if (lf == NULL) return NULL;
  test_write_log_header(lf, HP_SR, LE_TEST_EVENTS_VERSION);
  test_write_log_entry(
      lf, 0,
      (le_command){.code = LE_PLOG_PERF_ARMED,
                   .perf_arm = {.position = 0, .master_len = HP_LOOP,
                                .iteration = 0}});
  return lf;
}

/* The dry stem is the clean takes and the wet stem the heard images (their
 * sides' mean): the arm image's from frame 0, then, from the frame after the
 * first pass retires, its result, the image the second pass retires (#1808:
 * a pass retires the loop as it was before it), read from the heard section
 * after its clean lanes. */
static void test_heard_perf_wet_stem_plays_the_images(void) {
  printf("test_heard_perf_wet_stem_plays_the_images\n");
  enum { CAP = 64, RETIRE = 24 };
  const char* dir = heard_perf_dir("heard-layers");
  /* Two complete passes: the first retires the arm image (0.5 | 0.3, 0.1),
   * the second the first pass's result (1.0 | 0.6, 0.2). */
  for (int k = 0; k < 2; ++k) {
    float layer[3 * HP_LOOP];
    for (int i = 0; i < HP_LOOP; ++i) {
      layer[i] = k == 0 ? 0.5f : 1.0f;                   /* clean */
      layer[HP_LOOP + 2 * i] = k == 0 ? 0.3f : 0.6f;     /* heard L */
      layer[HP_LOOP + 2 * i + 1] = k == 0 ? 0.1f : 0.2f; /* heard R */
    }
    char path[700];
    snprintf(path, sizeof(path), "%s/layer-heard-%d.pcm", dir, k);
    FILE* pf = fopen(path, "wb");
    CHECK(pf != NULL);
    if (pf != NULL) {
      fwrite(layer, sizeof(float), 3 * HP_LOOP, pf);
      fclose(pf);
    }
  }
  char layers[800];
  snprintf(layers, sizeof(layers),
           "{\"channel\": 0, \"slot\": 1, \"generation\": 0, \"frame\": %d, "
           "\"frame_count\": %d, \"lane_count\": 1, \"kind\": 0, "
           "\"restore_id\": 0, \"filename\": \"layer-heard-0.pcm\", "
           "\"heard_mask\": 1}, "
           "{\"channel\": 0, \"slot\": 2, \"generation\": 0, \"frame\": %d, "
           "\"frame_count\": %d, \"lane_count\": 1, \"kind\": 0, "
           "\"restore_id\": 0, \"filename\": \"layer-heard-1.pcm\", "
           "\"heard_mask\": 1}",
           RETIRE, HP_LOOP, RETIRE + HP_LOOP, HP_LOOP);
  FILE* lf = heard_perf_fixture(dir, CAP, layers);
  if (lf != NULL) {
    test_write_log_entry(
        lf, RETIRE,
        (le_command){.code = LE_PLOG_LAYER_RETIRED,
                     .evt = {.channel = 0, .slot = 1, .generation = 0}});
    test_write_log_entry(
        lf, RETIRE + HP_LOOP,
        (le_command){.code = LE_PLOG_LAYER_RETIRED,
                     .evt = {.channel = 0, .slot = 2, .generation = 0}});
    fclose(lf);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 2000);
  int32_t channel = -1, ok = 0;
  CHECK(le_perf_render_track_status(e, 0, &channel, &ok) == LE_OK);
  CHECK(channel == 0 && ok == 1);
  float dry[CAP];
  float wet[CAP];
  CHECK(test_read_stem(dir, 0, dry, CAP) == CAP);
  CHECK(test_read_wet_stem(dir, 0, wet, CAP) == CAP);
  for (int f = 0; f < CAP; ++f) {
    CHECK(fabsf(dry[f] - (f <= RETIRE ? 0.5f : 1.0f)) < 1e-6f);
    CHECK(fabsf(wet[f] - (f <= RETIRE ? 0.2f : 0.4f)) < 1e-6f);
  }
  le_engine_destroy(e);
}

/* A logged source switch crossfades the wet stem over 10 ms, as the rig
 * does: from the image to the clean take through its (empty) chain, and
 * back; an image its renders cannot play yet fades to the clean take the
 * same way. */
static void test_heard_perf_source_switch(void) {
  printf("test_heard_perf_source_switch\n");
  enum {
    CAP = 240,
    TO_CLEAN = 16,
    TO_HEARD = 120,
    UNAVAILABLE = 200,
    XF = HP_SR / 100
  };
  const char* dir = heard_perf_dir("heard-source");
  FILE* lf = heard_perf_fixture(dir, CAP, "");
  if (lf != NULL) {
    test_write_log_entry(lf, TO_CLEAN,
                         (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                      .lanei = {0, 0, 0}});
    test_write_log_entry(lf, TO_HEARD,
                         (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                      .lanei = {0, 0, 1}});
    test_write_log_entry(lf, UNAVAILABLE,
                         (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                      .lanei = {0, 0, 2}});
    fclose(lf);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 2000);
  float wet[CAP];
  CHECK(test_read_wet_stem(dir, 0, wet, CAP) == CAP);
  for (int f = 0; f < CAP; ++f) {
    if (f < TO_CLEAN || (f >= TO_HEARD + XF && f < UNAVAILABLE)) {
      CHECK(fabsf(wet[f] - 0.2f) < 1e-5f);
    } else if ((f >= TO_CLEAN + XF && f < TO_HEARD) ||
               f >= UNAVAILABLE + XF) {
      CHECK(fabsf(wet[f] - 0.5f) < 1e-5f);
    } else {
      CHECK(wet[f] > 0.2f - 1e-5f && wet[f] < 0.5f + 1e-5f);
    }
  }
  CHECK(wet[TO_CLEAN + XF / 2] > 0.3f && wet[TO_CLEAN + XF / 2] < 0.4f);
  le_engine_destroy(e);
}

/* A live capture: an overdub through the reverb on a heard take retires a
 * layer whose file carries its heard image after the clean lane (and the
 * manifest says so), and events.log names the lane's source at the arm and
 * at a switch. */
static void test_heard_perf_capture_stages_images(void) {
  printf("test_heard_perf_capture_stages_images\n");
  enum { N = 4800 };
  const char* dir = heard_perf_dir("heard-capture");
  le_engine* e = heard_take_fixture(N, 31);
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  heard_silence(e, 256, 64, NULL);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_feed(e, 0, N, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_silence(e, 2 * N, 64, NULL);
  settle_layers(e);
  CHECK(le_engine_set_lane_source(e, 0, 0, LE_LANE_SOURCE_CLEAN) == LE_OK);
  heard_silence(e, 256, 64, NULL);
  CHECK(le_perf_disarm(e) == LE_OK);

  char path[760];
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  static char json[65536];
  const size_t jn = read_binary_file_for_test(path, (unsigned char*)json,
                                              sizeof(json) - 1);
  json[jn] = '\0';
  const char* hm = strstr(json, "\"heard_mask\": 1");
  CHECK(hm != NULL);
  /* That layer's own entry: back to its opening brace. */
  const char* open = hm;
  while (open > json && *open != '{') --open;
  int frame_count = 0, lane_count = 0;
  char filename[64] = {0};
  const char* fc = strstr(open, "\"frame_count\": ");
  const char* lc = strstr(open, "\"lane_count\": ");
  const char* fnm = strstr(open, "\"filename\": \"");
  CHECK(fc != NULL && lc != NULL && fnm != NULL && fnm < hm);
  if (fc != NULL && lc != NULL && fnm != NULL) {
    sscanf(fc, "\"frame_count\": %d", &frame_count);
    sscanf(lc, "\"lane_count\": %d", &lane_count);
    sscanf(fnm, "\"filename\": \"%63[^\"]", filename);
  }
  CHECK(frame_count == N && lane_count == 1);
  snprintf(path, sizeof(path), "%s/%s", dir, filename);
  static float file[3 * N + 1];
  const size_t got = read_binary_file_for_test(path, (unsigned char*)file,
                                               sizeof(file));
  CHECK(got == 3 * (size_t)N * sizeof(float)); /* clean, then (L, R) */
  /* The heard section is the layer's image: an image the reverb made,
   * whose sides differ from each other and from the clean take. */
  double side_diff = 0.0;
  double clean_diff = 0.0;
  for (int i = 0; i < N && got == 3 * (size_t)N * sizeof(float); ++i) {
    side_diff += fabs((double)file[N + 2 * i] - (double)file[N + 2 * i + 1]);
    clean_diff += fabs((double)file[N + 2 * i] - (double)file[i]);
  }
  CHECK(side_diff > 1e-3 && clean_diff > 1e-3);

  snprintf(path, sizeof(path), "%s/events.log", dir);
  static unsigned char buf[1 << 20];
  const size_t n = read_binary_file_for_test(path, buf, sizeof(buf));
  const size_t count = log_entry_count(n);
  le_perf_log_entry entry;
  const int first = find_log_entry(buf, count, 0, LE_PLOG_HEARD_SOURCE, &entry);
  CHECK(first >= 0);
  CHECK(entry.cmd.lanei.channel == 0 && entry.cmd.lanei.lane == 0 &&
        entry.cmd.lanei.value == 1);
  const int second =
      find_log_entry(buf, count, first + 1, LE_PLOG_HEARD_SOURCE, &entry);
  CHECK(second > first);
  CHECK(entry.cmd.lanei.value == 0);
  le_engine_destroy(e);
}

/* A take finalized during the capture plays its image at level from its
 * RECORD_END, as the callback's lane does (it crossfaded in while it
 * recorded), with no fade from the clean take; and a heard WAV whose length
 * differs from the clean take's fails the stem. */
static void test_heard_perf_fresh_take(void) {
  printf("test_heard_perf_fresh_take\n");
  enum { CAP = 64, END = 8 };
  for (int bad = 0; bad < 2; ++bad) {
    const char* dir = heard_perf_dir(bad ? "heard-fresh-bad" : "heard-fresh");
    char loops[700];
    snprintf(loops, sizeof(loops), "%s/loops", dir);
    test_render_mkdir(loops);
    float clean[HP_LOOP];
    float pairs[2 * (HP_LOOP + 1)];
    for (int i = 0; i < HP_LOOP + 1; ++i) {
      if (i < HP_LOOP) clean[i] = 0.5f;
      pairs[2 * i] = 0.3f;
      pairs[2 * i + 1] = 0.1f;
    }
    char path[760];
    snprintf(path, sizeof(path), "%s/clean.wav", loops);
    test_write_wav_mono(path, clean, HP_LOOP, HP_SR);
    snprintf(path, sizeof(path), "%s/heard.wav", loops);
    heard_write_wav_stereo(path, pairs, HP_LOOP + bad, HP_SR);
    char manifest[2048];
    snprintf(manifest, sizeof(manifest),
             "{\"sample_rate\": %d, \"capture_frames\": %d, "
             "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
             "\"tracks\": []}, "
             "\"disarmSnapshot\": {\"tracks\": [{\"channel\": 0, \"lanes\": "
             "[{\"lane\": 0, \"deferred\": false, \"takeId\": 1, "
             "\"pcmRef\": \"loops/clean.wav\", "
             "\"heardPcmRef\": \"loops/heard.wav\"}]}]}, \"layers\": []}",
             HP_SR, CAP);
    test_write_manifest(dir, manifest);
    snprintf(path, sizeof(path), "%s/events.log", dir);
    FILE* lf = fopen(path, "wb");
    CHECK(lf != NULL);
    if (lf == NULL) return;
    test_write_log_header(lf, HP_SR, LE_TEST_EVENTS_VERSION);
    test_write_log_entry(lf, END,
                         (le_command){.code = LE_PLOG_RECORD_END,
                                      .take = {.channel = 0, .take_id = 1}});
    fclose(lf);
    le_engine* e = le_engine_create();
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 2000);
    int32_t channel = -1, ok = 0;
    CHECK(le_perf_render_track_status(e, 0, &channel, &ok) == LE_OK);
    CHECK(ok == !bad);
    if (!bad) {
      float wet[CAP];
      CHECK(test_read_wet_stem(dir, 0, wet, CAP) == CAP);
      for (int f = END; f < CAP; ++f) CHECK(fabsf(wet[f] - 0.2f) < 1e-6f);
    }
    le_engine_destroy(e);
  }
}

/* One step of heard_switch_run: at [at] frames, [what] 0 the lane's source
 * to CLEAN, 1 to HEARD, 2 the lane muted, 3 unmuted. */
typedef struct {
  int32_t at;
  int32_t what;
} heard_switch_step;

/* A take recorded through a monitor Vinyl, its lane [Vinyl or, [plain], a
 * Drive | Tremolo if [post]] in the same place, plays its image for [n]
 * frames with [steps] on the way: as it played into [live], and as
 * perf_render renders that same take, chain and log into [wet]. */
static void heard_switch_run(const char* name, int plain, int post,
                             const heard_switch_step* steps, int count, int n,
                             float* live, float* wet) {
  const int32_t pre = plain ? LE_FX_DRIVE : LE_FX_VINYL;
  le_engine* e = heard_engine(48000);
  CHECK(le_engine_set_fx_cache_cap(e, 0) == LE_OK); /* no print: the chain */
  CHECK(le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_VINYL) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 0, 1.0f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 2, 0.0f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_count(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 0, 0, 0, pre) == LE_OK);
  if (!plain) {
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 2, 0.0f) == LE_OK);
  }
  CHECK(le_engine_set_lane_fx(e, 0, 0, 1, LE_FX_TREMOLO) == LE_OK);
  CHECK(le_engine_set_lane_fx_param(e, 0, 0, 1, 1, 0.0f) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 0, 0, post ? 2 : 1, 1) == LE_OK);
  drain(e);
  int64_t k = 0;
  lofi_feed_stereo(e, k, 24000, 1, NULL);
  k += 24000;
  le_record_image image = heard_image(7, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  lofi_feed_stereo(e, k, LOFI_LOOP, 1, NULL);
  k += LOFI_LOOP;
  CHECK(le_engine_record(e, 0) == LE_OK);
  lofi_feed_stereo(e, k, 640, 1, NULL);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  drain(e);
  lofi_feed_stereo(e, 0, 24000, 0, NULL);
  const le_lane* ln = &e->tracks[0].lanes[0];
  const le_heard* h = &e->heard[0][0];
  CHECK(h->mix == 1.0f);

  /* The take as the manifest names it, where the lane stands now. */
  const char* dir = heard_perf_dir(name);
  char loops[700];
  snprintf(loops, sizeof(loops), "%s/loops", dir);
  test_render_mkdir(loops);
  const int32_t slot = load_i32(&ln->a_live);
  const float* pl = le_heard_plane(h, 0, slot);
  const float* pr = le_heard_plane(h, 1, slot);
  CHECK(pl != NULL && pr != NULL);
  static float pairs[2 * LOFI_LOOP];
  for (int i = 0; pl != NULL && pr != NULL && i < LOFI_LOOP; ++i) {
    pairs[2 * i] = pl[i];
    pairs[2 * i + 1] = pr[i];
  }
  char path[760];
  snprintf(path, sizeof(path), "%s/clean.wav", loops);
  test_write_wav_mono(path, ln->pool[slot], LOFI_LOOP, 48000);
  snprintf(path, sizeof(path), "%s/heard.wav", loops);
  heard_write_wav_stereo(path, pairs, LOFI_LOOP, 48000);
  char fx[2][512];
  for (int s = 0; s < 2; ++s) {
    const int32_t ty = s ? LE_FX_TREMOLO : pre;
    int at = snprintf(fx[s], sizeof(fx[s]),
                      "{\"type\": %d, \"enabled\": true, \"placement\": "
                      "\"%s\", \"params\": [", ty, s ? "post" : "pre");
    for (int q = 0; q < le_fx_param_count(ty); ++q) {
      at += snprintf(fx[s] + at, sizeof(fx[s]) - (size_t)at, "%s%.9g",
                     q ? ", " : "", (double)load_f32(&ln->a_fx_param[s][q]));
    }
    snprintf(fx[s] + at, sizeof(fx[s]) - (size_t)at, "]}");
  }
  char manifest[4096];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\": 48000, \"capture_frames\": %d, "
           "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
           "\"tracks\": [{\"channel\": 0, \"volume\": 1, \"lanes\": "
           "[{\"lane\": 0, \"deferred\": false, "
           "\"pcmRef\": \"loops/clean.wav\", "
           "\"heardPcmRef\": \"loops/heard.wav\", \"effects\": [%s%s%s]}]}]}, "
           "\"disarmSnapshot\": {\"tracks\": []}, \"layers\": []}",
           n, fx[0], post ? ", " : "", post ? fx[1] : "");
  test_write_manifest(dir, manifest);
  snprintf(path, sizeof(path), "%s/events.log", dir);
  FILE* lf = fopen(path, "wb");
  CHECK(lf != NULL);
  if (lf == NULL) return;
  test_write_log_header(lf, 48000, LE_TEST_EVENTS_VERSION);
  test_write_log_entry(
      lf, 0,
      (le_command){.code = LE_PLOG_PERF_ARMED,
                   .perf_arm = {.position = load_i32(&e->a_master_pos),
                                .master_len = LOFI_LOOP, .iteration = 0}});
  int f = 0;
  for (int c = 0; c <= count; ++c) {
    const int to = c < count ? steps[c].at : n;
    lofi_feed_stereo(e, 0, to - f, 0, live + f);
    f = to;
    if (c == count) break;
    const int32_t w = steps[c].what;
    if (w < 2) {
      CHECK(le_engine_set_lane_source(e, 0, 0, w ? LE_LANE_SOURCE_HEARD
                                                 : LE_LANE_SOURCE_CLEAN) ==
            LE_OK);
      test_write_log_entry(lf, (uint64_t)f,
                           (le_command){.code = LE_PLOG_HEARD_SOURCE,
                                        .lanei = {0, 0, w}});
    } else {
      CHECK(le_engine_set_lane_mute(e, 0, 0, w == 2) == LE_OK);
      test_write_log_entry(lf, (uint64_t)f,
                           (le_command){.code = LE_CMD_SET_LANE_MUTE,
                                        .lanef = {0, 0, w == 2 ? 1.0f : 0.0f}});
    }
    drain(e);
  }
  fclose(lf);
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  CHECK(test_read_wet_stem(dir, 0, wet, n) == n);
  le_engine_destroy(e);
}

/* The render switches a lane's source as live play did (SEG-130): with a
 * Pre Vinyl, an image left for the clean take plays on while the Vinyl warms
 * under it and then hands back, so the stem keeps the DC too. Rendered from
 * the take's own planes, each stem follows what played: to the clean take,
 * back to the image during the hold and during the fade, muted on the way,
 * and under a Post entry. A Drive in the Vinyl's place just crossfades. */
static void test_heard_perf_switch_renders_as_live(void) {
  printf("test_heard_perf_switch_renders_as_live\n");
  enum { N = 48000, AT = 24000 };
  static float live[N];
  static float wet[N];
  static const struct {
    const char* name;
    int plain, post, count;
    heard_switch_step steps[3];
  } cases[] = {
      {"to clean", 0, 0, 1, {{AT, 0}}},
      {"to clean, Post entry", 0, 1, 1, {{AT, 0}}},
      {"to clean and back", 0, 0, 2, {{AT, 0}, {AT + 14400, 1}}},
      {"back in the hold", 0, 0, 2, {{AT, 0}, {AT + 960, 1}}},
      {"back in the fade", 0, 0, 2, {{AT, 0}, {AT + 4800, 1}}},
      {"muted in the hold", 0, 0, 3, {{AT, 0}, {AT + 960, 2}, {AT + 9600, 3}}},
      {"to clean, a Drive", 1, 0, 1, {{AT, 0}}},
  };
  const double bar = lofi_vinyl_hand_back_bar();
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    char name[32];
    snprintf(name, sizeof(name), "heard-switch-%d", (int)c);
    heard_switch_run(name, cases[c].plain, cases[c].post, cases[c].steps,
                     cases[c].count, N, live, wet);
    const double pl = lofi_band_peak(live, N, AT, N, 48000);
    const double pw = lofi_band_peak(wet, N, AT, N, 48000);
    double worst = 0.0;
    for (int f = AT - 4800; f < N; ++f) {
      worst = fmax(worst, fabs((double)wet[f] - live[f]));
    }
    printf("  %-22s 20-150 Hz peak live %.2e, render %.2e; samples within "
           "%.2e\n", cases[c].name, pl, pw, worst);
    CHECK(worst < 1e-6);
    if (!cases[c].plain && cases[c].count == 1) CHECK(pw < bar);
  }
}

static void run_heard_perf_tests(void) {
  test_heard_perf_wet_stem_plays_the_images();
  test_heard_perf_source_switch();
  test_heard_perf_switch_renders_as_live();
  test_heard_perf_fresh_take();
  test_heard_perf_capture_stages_images();
}
