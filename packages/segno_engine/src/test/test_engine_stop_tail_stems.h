/* SEG-70: a Stop's fade-out (#1400) in a lane's wet stem is the one the live
 * mix played, where the capture arms inside a fade and where the track's
 * rate, direction or source changes inside one. Each case is one run of a
 * track whose output is the captured mix, compared frame by frame. Included
 * by test_engine_core.c after test_engine_recipe_stems.h. */

#define STT_MAX (3 * PK_LEN)

static float stt_live[STT_MAX], stt_stem[STT_MAX];

/* Disarms, renders the stem of the take [e] holds, and checks it against the
 * [frames] of stt_live. */
static void stt_check(le_engine* e, const char* dir, const char* name,
                      int frames, int len, int sr, float limit) {
  CHECK(le_perf_disarm(e) == LE_OK);
  static float pcm[PK_LEN];
  CHECK(le_engine_export_track(e, 0, pcm, len) == len);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, len, sr);
  fade_finalize_manifest(dir,
    "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
    "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  CHECK(test_read_wet_stem(dir, 0, stt_stem, STT_MAX) == frames);
  int bad = 0, first = -1;
  float worst = 0.0f;
  for (int i = 0; i < frames; ++i) {
    const float d = fabsf(stt_stem[i] - stt_live[i]);
    if (d < limit) continue;
    if (first < 0) first = i;
    if (d > worst) worst = d;
    ++bad;
  }
  if (bad) {
    printf("  %s: %d mismatched from %d (live %.5f, stem %.5f), worst %.5f\n",
           name, bad, first, (double)stt_live[first], (double)stt_stem[first],
           (double)worst);
  }
  CHECK(bad == 0);
  le_engine_destroy(e);
}

typedef enum stt_step {
  STT_NONE,
  STT_STOP,
  STT_PLAY,
  STT_REVERSE,
  STT_HALF,   /* Speed 1/2 */
  STT_DOUBLE, /* Speed 2x */
  STT_ONE,    /* Speed 1x */
  STT_CUT,
} stt_step;

static void stt_do(le_engine* e, stt_step step) {
  uint64_t id = 0;
  switch (step) {
    case STT_NONE: break;
    case STT_STOP: CHECK(le_engine_stop_track(e, 0) == LE_OK); break;
    case STT_PLAY: CHECK(le_engine_play(e, 0) == LE_OK); break;
    case STT_REVERSE: CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK); break;
    case STT_HALF: CHECK(le_engine_set_speed(e, 1, 2, &id) == LE_OK); break;
    case STT_DOUBLE: CHECK(le_engine_set_speed(e, 2, 1, &id) == LE_OK); break;
    case STT_ONE: CHECK(le_engine_set_speed(e, 1, 1, &id) == LE_OK); break;
    case STT_CUT: CHECK(le_engine_cut_sound(e) == LE_OK); break;
  }
}

#define STT_STEPS 5

typedef struct stt_case {
  const char* name;
  /* Each step, then the frames played after it. Before the arm... */
  struct { stt_step step; int frames; } before[STT_STEPS];
  /* ...and in the capture. */
  struct { stt_step step; int frames; } after[STT_STEPS];
} stt_case;

/* A ramp of 1000 frames at 48 kHz: a fade is 480 frames, and a read one frame
 * off is off by up to 1. */
static void stt_run(const stt_case* c) {
  const int len = 1000;
  le_engine* e = reverse_fixture(48000, len, len);
  static float skipped[STT_MAX];
  for (int i = 0; i < STT_STEPS; ++i) {
    stt_do(e, c->before[i].step);
    if (c->before[i].frames > 0) {
      rev_process(e, skipped, c->before[i].frames, 64);
    }
  }
  char tag[64];
  snprintf(tag, sizeof(tag), "stt-%s", c->name);
  const char* dir = render_test_dir(tag);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  int at = 0;
  for (int i = 0; i < STT_STEPS; ++i) {
    stt_do(e, c->after[i].step);
    if (c->after[i].frames > 0) {
      rev_process(e, stt_live + at, c->after[i].frames, 64);
      at += c->after[i].frames;
    }
  }
  rev_process(e, stt_live + at, 700, 64);
  at += 700;
  stt_check(e, dir, c->name, at, len, 48000, 2e-3f);
}

/* The capture arms while the track fades: the tail of a Stop, a Play's
 * fade-in, or both. The arm lands on capture frame 0, before what is pressed
 * in its own block. */
static void test_stop_tail_stems_across_the_arm(void) {
  printf("test_stop_tail_stems_across_the_arm\n");
  static const stt_case cases[] = {
      {"stop", {{STT_NONE, 300}, {STT_STOP, 100}}, {{STT_NONE, 600}}},
      {"stop-in-the-arm-block", {{STT_NONE, 300}, {STT_STOP, 0}},
       {{STT_NONE, 600}}},
      {"stop-at-frame-0", {{STT_NONE, 300}}, {{STT_STOP, 600}}},
      {"stop-reversed",
       {{STT_NONE, 37}, {STT_REVERSE, 700}, {STT_STOP, 100}},
       {{STT_NONE, 600}}},
      {"stop-at-half-speed",
       {{STT_HALF, 601}, {STT_STOP, 101}}, {{STT_NONE, 600}}},
      {"stop-then-play", {{STT_NONE, 300}, {STT_STOP, 100}},
       {{STT_NONE, 50}, {STT_PLAY, 700}}},
      {"play-inside-the-tail",
       {{STT_NONE, 300}, {STT_STOP, 100}, {STT_PLAY, 60}}, {{STT_NONE, 800}}},
      {"play", {{STT_STOP, 700}, {STT_PLAY, 100}}, {{STT_NONE, 800}}},
      {"play-in-the-arm-block", {{STT_STOP, 700}, {STT_PLAY, 0}},
       {{STT_NONE, 800}}},
      {"stop-inside-a-play",
       {{STT_STOP, 700}, {STT_PLAY, 100}}, {{STT_NONE, 50}, {STT_STOP, 600}}},
      {"stop-then-speed", {{STT_NONE, 300}, {STT_STOP, 100}},
       {{STT_NONE, 40}, {STT_DOUBLE, 600}}},
      {"stop-then-cut", {{STT_NONE, 300}, {STT_STOP, 100}},
       {{STT_NONE, 40}, {STT_CUT, 600}}},
      {"cut-at-frame-0", {{STT_NONE, 300}, {STT_STOP, 100}},
       {{STT_CUT, 600}}},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    stt_run(&cases[i]);
  }
}

/* The track's head changes inside a Stop's fade: the callback's tail goes on
 * at the new rate, in the new direction. */
static void test_stop_tail_stems_across_a_head_change(void) {
  printf("test_stop_tail_stems_across_a_head_change\n");
  static const stt_case cases[] = {
      {"half", {{STT_NONE, 0}}, {{STT_NONE, 300}, {STT_STOP, 100}, {STT_HALF, 600}}},
      {"double", {{STT_NONE, 0}}, {{STT_NONE, 300}, {STT_STOP, 100}, {STT_DOUBLE, 600}}},
      {"reverse", {{STT_NONE, 0}}, {{STT_NONE, 300}, {STT_STOP, 100}, {STT_REVERSE, 600}}},
      {"reverse-with-the-stop", {{STT_NONE, 0}},
       {{STT_NONE, 300}, {STT_STOP, 0}, {STT_REVERSE, 600}}},
      {"two", {{STT_NONE, 0}},
       {{STT_NONE, 300}, {STT_STOP, 100}, {STT_REVERSE, 100}, {STT_HALF, 600}}},
      {"back-to-1x", {{STT_HALF, 601}},
       {{STT_NONE, 301}, {STT_STOP, 101}, {STT_ONE, 600}}},
      /* A turn still mixing at the Stop is not in the tail. */
      {"stop-inside-a-turn", {{STT_NONE, 0}},
       {{STT_NONE, 300}, {STT_HALF, 101}, {STT_STOP, 600}}},
      {"play-after", {{STT_NONE, 0}},
       {{STT_NONE, 300}, {STT_STOP, 100}, {STT_HALF, 60}, {STT_PLAY, 700}}},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    stt_run(&cases[i]);
  }
}

/* A tempo change inside a Stop's fade retimes the take under it: read faster
 * or slower (Pitch Follows speed), or through the pitch bridge. */
static void test_stop_tail_stems_across_a_retime(void) {
  printf("test_stop_tail_stems_across_a_retime\n");
  for (int follows = 0; follows < 2; ++follows) {
    for (int arm_inside = 0; arm_inside < 2; ++arm_inside) {
      le_engine* e = pk_fixture(1);
      CHECK(le_engine_set_fx_cache_cap(e, 1024) == LE_OK); /* no render */
      pk_pitch(e, -1, follows);
      static float skipped[4096];
      tf_process(e, skipped, 2000, 0.0f);
      CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
      tf_process(e, skipped, 4000, 0.0f);
      if (arm_inside) {
        CHECK(le_engine_stop_track(e, 0) == LE_OK);
        rev_process(e, skipped, 10, 10);
      }
      char name[64];
      snprintf(name, sizeof(name), "retime-%d-%d", follows, arm_inside);
      const char* dir = render_test_dir(name);
      CHECK(perf_arm_dir_long(e, dir) == LE_OK);
      int at = 0;
      if (!arm_inside) {
        rev_process(e, stt_live, 1000, 64);
        CHECK(le_engine_stop_track(e, 0) == LE_OK);
        at = 1000;
      }
      rev_process(e, stt_live + at, 20, 20);
      at += 20;
      CHECK(le_engine_set_tempo(e, 150.0f) == LE_OK);
      rev_process(e, stt_live + at, 1000, 64);
      at += 1000;
      CHECK(stt_live[at - 1] == 0.0f);
      stt_check(e, dir, name, at, PK_LEN, PK_SR, 1e-4f);
    }
  }
}

/* A take that ends in the arm's own block, before it: stopped, it never
 * sounds, so the arm logs it silent; into playback, it starts at full gain. */
static void test_stop_tail_stems_take_ends_with_the_arm(void) {
  printf("test_stop_tail_stems_take_ends_with_the_arm\n");
  for (int stops = 0; stops < 2; ++stops) {
    le_engine* e = gf_fixture(2, 1); /* track 1 silent: cleared for a take */
    CHECK(le_engine_clear(e, 1) == LE_OK);
    drain(e);
    CHECK(le_engine_record(e, 1) == LE_OK);
    drain(e);
    feed_const(e, 0.25f, 2000, NULL, NULL);
    CHECK((stops ? le_engine_stop_track(e, 1) : le_engine_record(e, 1)) ==
          LE_OK);
    const char* dir = render_test_dir(stops ? "stt-take-stop" : "stt-take");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    feed_const(e, 0.0f, 64, NULL, NULL);
    le_track_snapshot snap;
    le_engine_get_track(e, 1, &snap);
    CHECK((snap.state == LE_TRACK_STOPPED) == stops);
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", dir);
    static unsigned char buf[65536];
    const size_t count =
        log_entry_count(read_binary_file_for_test(path, buf, sizeof(buf)));
    int found = 0;
    le_perf_log_entry entry;
    for (int at = find_log_entry(buf, count, 0, LE_PLOG_TRACK_GATE, &entry);
         at >= 0; at = find_log_entry(buf, count, at + 1,
                                      LE_PLOG_TRACK_GATE, &entry)) {
      if (entry.cmd.gate_log.channel != 1) continue;
      ++found;
      CHECK(entry.cmd.gate_log.tail == 0);
      CHECK(entry.cmd.gate_log.gain == (stops ? 0.0f : 1.0f));
    }
    CHECK(found == 1);
    le_engine_destroy(e);
  }
}

static void run_stop_tail_stems_tests(void) {
  test_stop_tail_stems_take_ends_with_the_arm();
  test_stop_tail_stems_across_the_arm();
  test_stop_tail_stems_across_a_head_change();
  test_stop_tail_stems_across_a_retime();
}
