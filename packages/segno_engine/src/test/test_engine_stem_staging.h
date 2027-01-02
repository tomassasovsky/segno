/* SEG-50 Part 2: every image a stem needs is written, whenever its pass
 * retires, and a stem whose image or fact is missing fails instead of
 * playing older audio. Each case records the live output of a real capture,
 * finalizes the bundle by the rule performance_repository uses (a lane being
 * written is `deferred`, any other is exported), renders, and
 * compares track 0's dry stem with what was heard. Included by
 * test_engine_core.c after test_engine_overdub_replay.h. */

#define SST_LEN 4096
#define SST_MAX 400000

static float sst_live[SST_MAX], sst_stem[SST_MAX];
static int sst_at;
static int sst_block = ODR_BLOCK;

/* A loop whose every pass is a different whole-cycle sine. */
static void sst_run(le_engine* e, int cycles, float amp, int frames,
                    int poll) {
  float in[ODR_BLOCK];
  while (frames > 0) {
    const int n = frames > sst_block ? sst_block : frames;
    CHECK(sst_at + n <= SST_MAX);
    if (sst_at + n > SST_MAX) return;
    for (int i = 0; i < n; ++i) {
      in[i] = amp * sinf((float)(2.0 * 3.14159265358979 * cycles *
                                 ((sst_at + i) % SST_LEN) / SST_LEN));
    }
    le_engine_process(e, sst_live + sst_at, in, (uint32_t)n);
    if (poll) le_engine_drain_events(e);
    sst_at += n;
    frames -= n;
  }
}

static le_engine* sst_engine(void) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 48000) == LE_OK);
  CHECK(le_perf_set_follow_output(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  return e;
}

/* A take of SST_LEN frames on track 0, playing, its first frame at the loop
 * top; sst_at stays a whole number of loops ahead of the loop position. */
static void sst_take(le_engine* e) {
  sst_at = 0;
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 3, 0.3f, SST_LEN, 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 3, 0.3f, 480, 1);
  sst_run(e, 0, 0.0f, SST_LEN - 480, 1);
}

/* The snapshot performance_repository takes of track 0 (its _captureSettled
 * Lanes): `file` when it is settled, a deferred lane while it is written. */
static void sst_snapshot(le_engine* e, const char* dir, const char* file,
                         char* json, size_t cap) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  const le_track_snapshot* t = &s.tracks[0];
  if (t->state == LE_TRACK_RECORDING || t->state == LE_TRACK_OVERDUBBING ||
      t->layer_in_flight) {
    snprintf(json, cap, "\"tracks\":[{\"channel\":0,\"lanes\":[{\"lane\":0,"
                        "\"deferred\":true}]}]");
    return;
  }
  static float pcm[48000];
  const int32_t n = le_engine_export_track_lane(e, 0, 0, pcm, 48000);
  if (n <= 0) {
    snprintf(json, cap, "\"tracks\":[]");
    return;
  }
  char path[700];
  snprintf(path, sizeof(path), "%s/%s", dir, file);
  test_write_wav_mono(path, pcm, n, 48000);
  snprintf(json, cap, "\"tracks\":[{\"channel\":0,\"volume\":1,\"lanes\":[{"
                      "\"lane\":0,\"deferred\":false,\"takeId\":%d,"
                      "\"pcmRef\":\"%s\"}]}]", t->settled_take_id, file);
}

static char sst_arm_json[400], sst_disarm_json[400];

static void sst_arm(le_engine* e, const char* dir) {
  sst_snapshot(e, dir, "arm.wav", sst_arm_json, sizeof(sst_arm_json));
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  sst_at = 0;
}

typedef enum sst_result { SST_EXACT, SST_FAILED, SST_WRONG } sst_result;

/* Writes the two snapshots into the manifest of a capture that has ended. */
static void sst_finalize(const char* dir) {
  char path[700];
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  char* json = malloc(4 * 1024 * 1024);
  CHECK(json != NULL);
  if (json == NULL) return;
  const size_t n = read_file_for_test(path, json, 4 * 1024 * 1024 - 1);
  CHECK(n > 0);
  json[n] = '\0';
  char* end = strrchr(json, '}');
  FILE* f = fopen(path, "wb");
  CHECK(end != NULL && f != NULL);
  if (end != NULL && f != NULL) {
    fwrite(json, 1, (size_t)(end - json), f);
    fprintf(f, ",\"armSnapshot\":{\"followOutput\":false,\"captureMask\":1,%s}"
               ",\"disarmSnapshot\":{%s}}", sst_arm_json, sst_disarm_json);
  }
  if (f != NULL) CHECK(fclose(f) == 0);
  free(json);
}

/* Finalizes and renders the capture that has ended: track 0's stem equals
 * the live output from `from` on, is reported failed, or neither. */
static sst_result sst_render(le_engine* e, const char* dir, int from) {
  sst_finalize(dir);
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  int32_t channel = -1, succeeded = -1;
  CHECK(le_perf_render_track_status(e, 0, &channel, &succeeded) == LE_OK);
  CHECK(channel == 0);
  if (succeeded == 0) return SST_FAILED;
  CHECK(test_read_stem(dir, 0, sst_stem, SST_MAX) == sst_at);
  int bad = 0, first = -1;
  for (int i = from; i < sst_at; ++i) {
    if (fabsf(sst_stem[i] - sst_live[i]) < 1e-5f) continue;
    if (first < 0) first = i;
    ++bad;
  }
  if (bad == 0) return SST_EXACT;
  printf("    %d frames differ, the first at %d (live %.5f, stem %.5f)\n",
         bad, first, (double)sst_live[first], (double)sst_stem[first]);
  return SST_WRONG;
}

static sst_result sst_finish(le_engine* e, const char* dir, int from) {
  sst_snapshot(e, dir, "disarm.wav", sst_disarm_json, sizeof(sst_disarm_json));
  CHECK(perf_disarm(e) == LE_OK);
  return sst_render(e, dir, from);
}

/* An overdub of `frames` frames, then its punch-out. */
static void sst_dub(le_engine* e, int cycles, int frames) {
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, cycles, 0.2f, frames, 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
}

/* A take that plays when the capture arms, 1000 frames into it. */
static le_engine* sst_armed(const char* name, const char** dir) {
  le_engine* e = sst_engine();
  sst_take(e);
  *dir = render_test_dir(name);
  sst_arm(e, *dir);
  sst_run(e, 0, 0.0f, 1000, 1);
  return e;
}

static void sst_expect(const char* what, sst_result got, sst_result want) {
  static const char* names[] = {"exact", "failed", "wrong"};
  if (got == want) return;
  printf("  FAIL: %s: %s, expected %s\n", what, names[got], names[want]);
  g_failures++;
}

typedef enum sst_step {
  SST_UNDO, SST_UNDO_TO_EMPTY, SST_CLEAR, SST_CLEAR_UNDOABLE, SST_CLEAR_UNDO,
  SST_PEEL, SST_FIRST_HALF, SST_LAST_HALF, SST_DOUBLE, SST_STOP_CLEAR,
  SST_UNDO_REDO, SST_STEPS
} sst_step;

/* The result of an overdub, heard for two loops, then replaced by each
 * operation that can replace it: no snapshot and no retire holds it. */
static void test_stem_keeps_a_replaced_pass(void) {
  printf("test_stem_keeps_a_replaced_pass\n");
  static const char* names[SST_STEPS] = {
      "undo", "undo to empty", "clear", "undoable clear", "clear undo",
      "peel", "first half", "last half", "double", "stop then clear",
      "undo and redo"};
  for (int k = 0; k < SST_STEPS; ++k) {
    char name[32];
    snprintf(name, sizeof(name), "sst-replaced-%d", k);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    sst_dub(e, 7, SST_LEN / 2);
    sst_run(e, 0, 0.0f, 2 * SST_LEN + 100, 1);
    uint64_t id = 0;
    switch ((sst_step)k) {
      case SST_UNDO:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        break;
      case SST_UNDO_TO_EMPTY:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 500, 1);
        CHECK(le_engine_undo(e, 0) == LE_OK);
        break;
      case SST_CLEAR:
        CHECK(le_engine_clear(e, 0) == LE_OK);
        break;
      case SST_CLEAR_UNDOABLE:
        CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
        break;
      case SST_CLEAR_UNDO:
        CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 500, 1);
        CHECK(le_engine_undo(e, 0) == LE_OK);
        break;
      case SST_PEEL:
        CHECK(le_engine_peel(e, 0) == LE_OK);
        break;
      case SST_FIRST_HALF:
        CHECK(le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF, &id) == LE_OK);
        break;
      case SST_LAST_HALF:
        CHECK(le_engine_edit_length(e, 0, LE_LENGTH_LAST_HALF, &id) == LE_OK);
        break;
      case SST_DOUBLE:
        CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
        break;
      case SST_STOP_CLEAR:
        CHECK(le_engine_stop_track(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 1000, 1);
        CHECK(le_engine_clear(e, 0) == LE_OK);
        break;
      case SST_UNDO_REDO:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 500, 1);
        CHECK(le_engine_redo(e, 0) == LE_OK);
        break;
      default:
        break;
    }
    sst_run(e, 0, 0.0f, SST_LEN + 300, 1);
    sst_expect(names[k], sst_finish(e, dir, 0), SST_EXACT);
    /* What the track played was staged once, Redo's own swap included. */
    CHECK(history_manifest_count(dir, "\"kind\": 2") == 1);
    le_engine_destroy(e);
  }
}

static le_engine* sst_racing;

/* The callback takes the Record as the loop is copied. */
static int64_t sst_record_as_copied(void) {
  le_engine* const e = sst_racing;
  if (e != NULL && e->mem_copying) {
    sst_racing = NULL;
    sst_run(e, 5, 0.2f, 256, 0);
  }
  return INT64_MAX;
}

typedef enum sst_press {
  SST_R_UNDO, SST_R_PEEL, SST_R_EMPTY, SST_R_CLEAR, SST_R_CLEAR_UNDOABLE,
  SST_R_HALF, SST_R_PRESSES
} sst_press;

/* A Record, and then a press that replaces what the track plays: before the
 * callback has taken the Record, as it takes it, and in the first lap of the
 * overdub. What was heard until then has no other file, and is in the stem. */
static void test_stem_keeps_what_a_record_goes_over(void) {
  printf("test_stem_keeps_what_a_record_goes_over\n");
  static const char* names[SST_R_PRESSES] = {
      "undo", "peel", "undo to empty", "clear", "undoable clear",
      "first half"};
  static const char* whens[] = {"before", "as", "after"};
  for (int k = 0; k < SST_R_PRESSES * 3; ++k) {
    const sst_press press = (sst_press)(k / 3);
    const int when = k % 3;
    char name[40];
    snprintf(name, sizeof(name), "sst-over-%d", k);
    const char* dir;
    le_engine* e;
    if (press == SST_R_EMPTY) { /* a take with no step below it */
      e = sst_engine();
      dir = render_test_dir(name);
      sst_arm(e, dir);
      CHECK(le_engine_record(e, 0) == LE_OK);
      sst_run(e, 3, 0.3f, SST_LEN, 1);
      CHECK(le_engine_record(e, 0) == LE_OK);
    } else {
      e = sst_armed(name, &dir);
      sst_dub(e, 7, SST_LEN / 2);
    }
    sst_run(e, 0, 0.0f, 2 * SST_LEN + 100, 1);
    CHECK(e->perf.kept[0] == NULL); /* the layer is back */
    CHECK(le_engine_record(e, 0) == LE_OK);
    if (when == 1) sst_racing = e;
    if (when == 2) sst_run(e, 5, 0.2f, 1000, 1);
    le_test_mem_available_hook = sst_record_as_copied;
    uint64_t id = 0;
    int32_t rc = LE_OK;
    switch (press) {
      case SST_R_UNDO: case SST_R_EMPTY: rc = le_engine_undo(e, 0); break;
      case SST_R_PEEL: rc = le_engine_peel(e, 0); break;
      case SST_R_CLEAR: rc = le_engine_clear(e, 0); break;
      case SST_R_CLEAR_UNDOABLE: rc = le_engine_clear_undoable(e, 0); break;
      default:
        rc = le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF, &id);
        break;
    }
    le_test_mem_available_hook = test_mem_unknown;
    if (press == SST_R_PEEL) {
      CHECK(rc == (when == 0 ? LE_OK : LE_ERR_NOT_READY));
    } else if (press != SST_R_HALF) {
      CHECK(rc == LE_OK);
    }
    if (press <= SST_R_PEEL) CHECK(sst_racing == NULL); /* it came to that */
    sst_racing = NULL;
    sst_run(e, 5, 0.2f, 500, 1);
    if (load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING) {
      CHECK(le_engine_record(e, 0) == LE_OK);
    }
    sst_run(e, 0, 0.0f, SST_LEN + 300, 1);
    char what[60];
    snprintf(what, sizeof(what), "%s, %s the Record", names[press],
             whens[when]);
    sst_expect(what, sst_finish(e, dir, 0), SST_EXACT);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* The same under a Record that waits for the loop top: the press comes while it
 * waits, in the block that begins the overdub, and in the first lap. */
static void test_stem_keeps_what_a_waiting_record_goes_over(void) {
  printf("test_stem_keeps_what_a_waiting_record_goes_over\n");
  static const char* names[] = {"undo", "peel", "clear", "undoable clear",
                                "first half"};
  static const char* whens[] = {"before", "as", "after"};
  for (int k = 0; k < 5 * 3; ++k) {
    const int press = k / 3;
    const int when = k % 3;
    char name[40];
    snprintf(name, sizeof(name), "sst-over-waiting-%d", k);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    sst_dub(e, 7, SST_LEN / 2);
    sst_run(e, 0, 0.0f, 2 * SST_LEN + 100, 1);
    timing_gate(e, 1);
    CHECK(le_engine_record(e, 0) == LE_OK);
    /* To the block before the top, or past it. */
    while (load_i32(&e->a_master_pos) + 128 < SST_LEN) {
      sst_run(e, 5, 0.2f, 64, 1);
    }
    CHECK(load_i32(&e->tracks[0].a_pending));
    if (when == 1) sst_racing = e;
    if (when == 2) {
      sst_run(e, 5, 0.2f, 1000, 1);
      CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
      timing_gate(e, 0);
    }
    le_test_mem_available_hook = sst_record_as_copied;
    uint64_t id = 0;
    switch (press) {
      case 0: CHECK(le_engine_undo(e, 0) == LE_OK); break;
      case 1: (void)le_engine_peel(e, 0); break; /* refused in a pass */
      case 2: CHECK(le_engine_clear(e, 0) == LE_OK); break;
      case 3: CHECK(le_engine_clear_undoable(e, 0) == LE_OK); break;
      default:
        (void)le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF, &id);
        break;
    }
    le_test_mem_available_hook = test_mem_unknown;
    if (when == 1 && press <= 1) CHECK(sst_racing == NULL); /* it came to that */
    sst_racing = NULL;
    sst_run(e, 5, 0.2f, 500, 1);
    timing_gate(e, 0);
    if (load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING) {
      CHECK(le_engine_record(e, 0) == LE_OK);
    }
    sst_run(e, 0, 0.0f, SST_LEN + 300, 1);
    char what[60];
    snprintf(what, sizeof(what), "%s, %s a waiting Record begins",
             names[press], whens[when]);
    sst_expect(what, sst_finish(e, dir, 0), SST_EXACT);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* A Record that waits is called off, and then an overdub with another layer or
 * none below it goes over the loop: a Clear in its first lap loses nothing. */
static void test_stem_after_a_record_called_off(void) {
  printf("test_stem_after_a_record_called_off\n");
  for (int dub = 0; dub < 2; ++dub) {
    const char* dir;
    le_engine* e = sst_armed(dub ? "sst-called-off-2" : "sst-called-off", &dir);
    sst_dub(e, 7, SST_LEN / 2);
    sst_run(e, 0, 0.0f, 2 * SST_LEN + 100, 1);
    timing_gate(e, 1);
    CHECK(le_engine_record(e, 0) == LE_OK);
    sst_run(e, 0, 0.0f, 64, 1);
    CHECK(e->perf.kept[0] != NULL && atomic_load(&e->perf.kept[0]->covered));
    CHECK(le_engine_cancel_arm(e, 0) == LE_OK);
    timing_gate(e, 0);
    sst_run(e, 0, 0.0f, SST_LEN, 1);
    if (dub) {
      sst_dub(e, 9, SST_LEN / 2);
      sst_run(e, 0, 0.0f, 2 * SST_LEN, 1);
    }
    CHECK(le_engine_record(e, 0) == LE_OK);
    sst_run(e, 5, 0.2f, 1000, 1);
    CHECK(le_engine_clear(e, 0) == LE_OK);
    sst_run(e, 0, 0.0f, 1000, 1);
    sst_expect("a Record called off", sst_finish(e, dir, 0), SST_EXACT);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* A take recorded and cleared inside the capture sounds in its stem, with
 * and without another take after it. The first heard frame after a take's
 * end is SEG-259's and is not compared. */
static void test_stem_keeps_a_cleared_take(void) {
  printf("test_stem_keeps_a_cleared_take\n");
  for (int again = 0; again < 2; ++again) {
    le_engine* e = sst_engine();
    const char* dir = render_test_dir(again ? "sst-retake" : "sst-cleared");
    sst_arm(e, dir);
    int ends[2] = {-1, -1};
    for (int k = 0; k <= again; ++k) {
      sst_run(e, 0, 0.0f, 300, 1);
      CHECK(le_engine_record(e, 0) == LE_OK);
      sst_run(e, 3 + k, 0.3f, SST_LEN, 1);
      CHECK(le_engine_record(e, 0) == LE_OK);
      ends[k] = sst_at + 480 - 1;
      sst_run(e, 0, 0.0f, 2 * SST_LEN, 1);
      if (k == 0) CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      sst_run(e, 0, 0.0f, 1000, 1);
    }
    sst_result got = sst_finish(e, dir, sst_at);
    if (got == SST_EXACT) {
      for (int i = 0; i < sst_at; ++i) {
        if (i == ends[0] || i == ends[1]) continue;
        if (fabsf(sst_stem[i] - sst_live[i]) >= 1e-5f) got = SST_WRONG;
      }
    }
    sst_expect(again ? "a take, Clear, a take" : "a take, Clear", got,
               SST_EXACT);
    le_engine_destroy(e);
  }
}

/* A capture that ends while a pass is written, the first or a later one, or
 * while its punch-out fades: the stem is exact. So it is after a Clear in the
 * middle of a pass (SEG-389). */
static void test_stem_of_an_unfinished_pass(void) {
  printf("test_stem_of_an_unfinished_pass\n");
  const char* dir;
  le_engine* e = sst_armed("sst-first-pass", &dir);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 7, 0.2f, 2000, 1);
  sst_expect("the first pass runs", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);

  e = sst_armed("sst-second-pass", &dir);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 7, 0.2f, SST_LEN + 2000, 1);
  sst_expect("the second pass runs", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);

  e = sst_armed("sst-punch-out", &dir);
  sst_dub(e, 7, SST_LEN + 2000);
  sst_run(e, 0, 0.0f, 64, 1);
  sst_expect("the punch-out still fades", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);

  /* It settles after the disarm snapshot deferred it, before the disarm. */
  e = sst_armed("sst-settles-late", &dir);
  sst_dub(e, 7, SST_LEN + 2000);
  sst_run(e, 0, 0.0f, 64, 1);
  sst_snapshot(e, dir, "disarm.wav", sst_disarm_json, sizeof(sst_disarm_json));
  CHECK(strstr(sst_disarm_json, "\"deferred\":true") != NULL);
  sst_run(e, 0, 0.0f, SST_LEN, 1);
  CHECK(perf_disarm(e) == LE_OK);
  sst_expect("the last pass settles late", sst_render(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);

  e = sst_armed("sst-clear-in-pass", &dir);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 7, 0.2f, SST_LEN + 2000, 1);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, 1000, 1);
  sst_expect("Clear in the second pass", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);
}

/* A Record as soon as what came before lets it in. */
static void sst_record_soon(le_engine* e) {
  int32_t rc = le_engine_record(e, 0);
  for (int i = 0; i < 100 && rc == LE_ERR_NOT_READY; ++i) {
    sst_run(e, 0, 0.0f, 64, 1);
    rc = le_engine_record(e, 0);
  }
  CHECK(rc == LE_OK);
}

typedef enum sst_cut {
  SST_C_CLEAR, SST_C_CLEAR_TWICE, SST_C_CLEAR_UNDOABLE, SST_C_CLEAR_UNDO,
  SST_C_CLEAR_RECORD,
  SST_C_STOP, SST_C_STOP_GOES_ON, SST_CUTS
} sst_cut;

/* An overdub cut short by a Clear, or by the performance's Stop, in each of its
 * laps, early and late in them and as its punch-out fades (SEG-389). Nothing but
 * the loop and a part of a layer has what was heard last. With [slow] the writer
 * begins only after the loop, the layers and what followed were changed again. */
static void test_stem_keeps_what_a_cut_overdub_played(void) {
  printf("test_stem_keeps_what_a_cut_overdub_played\n");
  static const char* names[SST_CUTS] = {
      "Clear", "Clear twice", "undoable Clear", "Clear and Undo", "Clear and Record",
      "Stop", "Stop under an overdub that goes on"};
  static const int ats[] = {0, 40, 900, SST_LEN / 2, SST_LEN - 30};
  for (int k = 0; k < SST_CUTS * 2 * 3 * 5 * 2; ++k) {
    const sst_cut cut = (sst_cut)(k % SST_CUTS);
    const int slow = k / SST_CUTS % 2;
    const int lap = k / (SST_CUTS * 2) % 3;
    const int at = ats[k / (SST_CUTS * 6) % 5];
    const int out = k / (SST_CUTS * 30); /* in the punch-out's fade */
    char name[32];
    snprintf(name, sizeof(name), "sst-cut-%d", k);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    image_gate gate = {.pass = 0};
    if (slow) le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    /* Each lap another level, and a different one at every frame of it. */
    CHECK(le_engine_record(e, 0) == LE_OK);
    for (int l = 0; l < lap; ++l) sst_run(e, 7 + 2 * l, 0.1f, SST_LEN, 1);
    if (at > 0) sst_run(e, 5, 0.1f, at, 1);
    if (out) {
      CHECK(le_engine_record(e, 0) == LE_OK);
      sst_run(e, 5, 0.1f, 64, 1);
    }
    const int stop = cut >= SST_C_STOP;
    if (!stop) {
      CHECK((cut <= SST_C_CLEAR_TWICE ? le_engine_clear(e, 0)
                                      : le_engine_clear_undoable(e, 0)) ==
            LE_OK);
      if (cut == SST_C_CLEAR_TWICE) CHECK(le_engine_clear(e, 0) == LE_OK);
      if (cut != SST_C_CLEAR_RECORD) sst_run(e, 0, 0.0f, 300, 1);
      if (cut == SST_C_CLEAR_UNDO) CHECK(le_engine_undo(e, 0) == LE_OK);
      if (cut == SST_C_CLEAR_RECORD) sst_record_soon(e);
      sst_run(e, 3, 0.1f, SST_LEN + 100, 1);
      /* A take that records still has no sound in the stem. */
      if (cut == SST_C_CLEAR_RECORD) {
        CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_RECORDING);
        CHECK(le_engine_clear(e, 0) == LE_OK);
      }
      sst_run(e, 0, 0.0f, 200, 1);
    }
    sst_snapshot(e, dir, "disarm.wav", sst_disarm_json,
                 sizeof(sst_disarm_json));
    CHECK(le_perf_disarm(e) == LE_OK);
    if (cut == SST_C_STOP_GOES_ON) { /* over all that the image is read from */
      const int heard = sst_at;
      sst_run(e, 11, 0.2f, 3 * SST_LEN, 1);
      CHECK(le_engine_clear(e, 0) == LE_OK);
      sst_record_soon(e);
      sst_run(e, 2, 0.3f, SST_LEN, 1);
      sst_at = heard;
    }
    atomic_store(&gate.release, 1);
    le_perf_finish(e);
    le_perf_drain_set_image_hook_for_test(NULL, NULL);
    CHECK(e->perf.images == NULL && e->perf.cut[0] == NULL);
    char what[80];
    snprintf(what, sizeof(what), "%s, lap %d frame %d%s%s", names[cut], lap + 1,
             at, out ? ", fading" : "", slow ? ", slow" : "");
    sst_expect(what, sst_render(e, dir, 0), SST_EXACT);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* A second Clear that finds the command ring full takes nothing from the first,
 * which still waits in it. */
static void test_stem_keeps_what_a_refused_clear_finds(void) {
  printf("test_stem_keeps_what_a_refused_clear_finds\n");
  const char* dir;
  le_engine* e = sst_armed("sst-cut-full-ring", &dir);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 7, 0.1f, SST_LEN + 900, 1);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  CHECK(e->perf.cut[0] != NULL);
  int n = 0;
  while (n < 1000 && le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK) ++n;
  CHECK(n < 1000);
  CHECK(le_engine_clear(e, 0) != LE_OK);
  CHECK(e->perf.cut[0] != NULL);
  sst_run(e, 0, 0.0f, 500, 1);
  sst_expect("a refused second Clear", sst_finish(e, dir, 0), SST_EXACT);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  le_engine_destroy(e);
}

/* The performance's Stop times out, for the callback stands still. */
static void sst_stop_in_vain(le_engine* e, const char* dir) {
  sst_snapshot(e, dir, "disarm.wav", sst_disarm_json, sizeof(sst_disarm_json));
  CHECK(le_perf_note_loop(e, 0, le_engine_track_audio_rev(e, 0)) == LE_OK);
  store_i32(&e->a_running, 1);
  CHECK(le_perf_disarm(e) == LE_ERR_DEVICE);
  store_i32(&e->a_running, 0);
  CHECK(e->perf.saving == 0);
}

/* It has not happened: the take goes on, over a loop that was settled or an
 * overdub in any lap, whatever the player does next, and the next Stop ends it,
 * with a snapshot of its own over the first one's files. */
static void test_stem_of_a_stop_that_timed_out(void) {
  printf("test_stem_of_a_stop_that_timed_out\n");
  static const char* thens[] = {"it goes on", "it goes on, unpolled",
                                "it ends, then Undo", "Clear and Record",
                                "it ends, then First half", "at once",
                                "device restart", "Clear, device restart"};
  enum { THENS = 8 };
  for (int k = 0; k < THENS * 4 * 3; ++k) {
    const int then = k % THENS;
    const int lap = k / THENS % 4 - 1; /* -1: no overdub runs */
    const int at = (int[]){0, 900, SST_LEN - 30}[k / (THENS * 4)];
    char name[32];
    snprintf(name, sizeof(name), "sst-cut-late-%d", k);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    if (lap < 0) {
      sst_dub(e, 7, SST_LEN / 2);
      sst_run(e, 0, 0.0f, 2 * SST_LEN + at, 1);
    } else {
      CHECK(le_engine_record(e, 0) == LE_OK);
      for (int l = 0; l < lap; ++l) sst_run(e, 7 + 2 * l, 0.1f, SST_LEN, 1);
      if (at > 0) sst_run(e, 5, 0.1f, at, 1);
    }
    sst_stop_in_vain(e, dir);
    uint64_t id = 0;
    switch (then) {
      case 0: sst_run(e, 11, 0.2f, 3 * SST_LEN + 700, 1); break;
      case 1: sst_run(e, 11, 0.2f, 700, 0); break;
      case 2:
      case 4:
        sst_run(e, 11, 0.2f, SST_LEN, 1);
        if (lap >= 0) CHECK(le_engine_record(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 2 * SST_LEN, 1);
        CHECK((then == 2 ? le_engine_undo(e, 0)
                         : le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF,
                                                 &id)) == LE_OK);
        sst_run(e, 0, 0.0f, 500, 1);
        break;
      case 3:
        CHECK(le_engine_clear(e, 0) == LE_OK);
        sst_record_soon(e);
        sst_run(e, 2, 0.3f, SST_LEN, 1);
        CHECK(le_engine_record(e, 0) == LE_OK);
        sst_run(e, 2, 0.3f, 2 * SST_LEN, 1);
        break;
      case 7: CHECK(le_engine_clear(e, 0) == LE_OK); break;
      default: break;
    }
    if (then >= 6) { /* the take ends with the device */
      CHECK(le_engine_configure(e, 48000, 1, 1, 48000) == LE_OK);
      snprintf(sst_disarm_json, sizeof(sst_disarm_json), "\"tracks\":[]");
    } else {
      sst_snapshot(e, dir, "disarm.wav", sst_disarm_json,
                   sizeof(sst_disarm_json));
      CHECK(le_perf_note_loop(e, 0, le_engine_track_audio_rev(e, 0)) == LE_OK);
      CHECK(le_perf_disarm(e) == LE_OK);
      le_perf_finish(e);
    }
    CHECK(e->perf.images == NULL && e->perf.cut[0] == NULL);
    char what[80];
    snprintf(what, sizeof(what), "%s, lap %d frame %d", thens[then], lap + 1,
             at);
    sst_expect(what, sst_render(e, dir, 0), SST_EXACT);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* A pass that retires after the last poll is staged by whatever ends the
 * capture or empties the track first: the disarm, a Clear the callback
 * applies before the control side reads the retire, a device change. */
static void test_stem_keeps_an_unpolled_retire(void) {
  printf("test_stem_keeps_an_unpolled_retire\n");
  for (int k = 0; k < 3; ++k) {
    static const char* names[] = {"disarm", "racing clear", "device change"};
    const char* dir;
    char name[32];
    snprintf(name, sizeof(name), "sst-unpolled-%d", k);
    le_engine* e = sst_armed(name, &dir);
    sst_dub(e, 7, SST_LEN + 2000);
    sst_snapshot(e, dir, "disarm.wav", sst_disarm_json,
                 sizeof(sst_disarm_json));
    sst_run(e, 0, 0.0f, 1024, 0); /* the second pass retires, unread */
    if (k == 0) {
      CHECK(perf_disarm(e) == LE_OK);
    } else if (k == 1) {
      CHECK(le_push(e, LE_CMD_CLEAR, 0, 0.0f) == LE_OK);
      sst_run(e, 0, 0.0f, 64, 0);
      CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == 0);
      le_engine_drain_events(e);
      CHECK(perf_disarm(e) == LE_OK);
    } else {
      CHECK(le_engine_configure(e, 48000, 1, 1, 48000) == LE_OK);
      CHECK(history_manifest_count(dir, "device_changed") == 1);
    }
    CHECK(history_manifest_count(dir, "\"kind\": 0") == 2);
    sst_expect(names[k], sst_render(e, dir, 0), SST_EXACT);
    le_engine_destroy(e);
  }
}

/* An overdub longer than the slot pool reuses its slots, so two of its
 * passes retire with the same slot and generation. Each pass replaces the
 * loop with its own level; every one plays in turn. */
static void test_stem_of_more_passes_than_slots(void) {
  printf("test_stem_of_more_passes_than_slots\n");
  enum { LEN = 128, PASSES = LE_POOL_SLOTS + 20 };
  le_engine* e = sst_engine();
  CHECK(le_engine_set_overdub_feedback(e, 0.0f) == LE_OK);
  float in[LEN];
  for (int i = 0; i < LEN; ++i) in[i] = 0.3f;
  sst_at = 0;
  CHECK(le_engine_record(e, 0) == LE_OK);
  le_engine_process(e, sst_live, in, LEN);
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  const char* dir = render_test_dir("sst-many-passes");
  sst_arm(e, dir);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int p = 0; p < PASSES; ++p) {
    for (int i = 0; i < LEN; ++i) in[i] = 0.001f * (float)(p + 1);
    le_engine_process(e, sst_live + sst_at, in, LEN);
    le_engine_drain_events(e);
    sst_at += LEN;
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, 3 * LEN, 1);
  settle_layers(e);
  sst_expect("many passes", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);
}

/* Clear while a take records drops the take: it played nothing, so it fails
 * no stem. */
static void test_stem_survives_a_dropped_take(void) {
  printf("test_stem_survives_a_dropped_take\n");
  const char* dir;
  le_engine* e = sst_armed("sst-dropped-take", &dir);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, 500, 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 3, 0.3f, 2000, 1);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, 1000, 1);
  sst_expect("a dropped take", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);
}

/* Undo while a take records drops it too: a track that had no other take in the
 * performance gets no stem. */
static void test_no_stem_of_an_undone_take(void) {
  printf("test_no_stem_of_an_undone_take\n");
  for (int undo = 0; undo < 2; ++undo) {
    le_engine* e = sst_engine();
    const char* dir = render_test_dir("sst-undone-take");
    sst_arm(e, dir);
    CHECK(le_engine_record(e, 0) == LE_OK);
    sst_run(e, 3, 0.3f, 2000, 1);
    CHECK((undo ? le_engine_undo(e, 0) : le_engine_record(e, 0)) == LE_OK);
    sst_run(e, 0, 0.0f, 1000, 1);
    sst_snapshot(e, dir, "disarm.wav", sst_disarm_json, sizeof(sst_disarm_json));
    CHECK(perf_disarm(e) == LE_OK);
    sst_finalize(dir);
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 20000);
    int32_t channel, succeeded;
    CHECK((le_perf_render_track_status(e, 0, &channel, &succeeded) == LE_OK) ==
          !undo);
    le_engine_destroy(e);
  }
}

/* A Record that waits for the loop top writes nothing yet: what plays is
 * staged when a Clear replaces it. */
static void test_stem_keeps_a_pass_under_a_waiting_record(void) {
  printf("test_stem_keeps_a_pass_under_a_waiting_record\n");
  const char* dir;
  le_engine* e = sst_armed("sst-waiting-record", &dir);
  sst_dub(e, 7, SST_LEN / 2);
  sst_run(e, 0, 0.0f, 2 * SST_LEN + 100, 1);
  timing_gate(e, 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, 64, 1);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  CHECK(!load_i32(&e->tracks[0].a_cache_source_readable));
  CHECK(le_engine_clear(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, 1000, 1);
  sst_expect("a waiting Record", sst_finish(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);
}

/* A pass that retired before the arm, still unread by the control thread, is
 * no part of the capture. */
static void test_stem_ignores_a_retire_before_the_arm(void) {
  printf("test_stem_ignores_a_retire_before_the_arm\n");
  le_engine* e = sst_engine();
  sst_take(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 7, 0.2f, SST_LEN / 2, 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  sst_run(e, 0, 0.0f, SST_LEN, 0); /* retires, unread */
  const char* dir = render_test_dir("sst-retired-before");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  sst_run(e, 0, 0.0f, 64, 1);
  CHECK(perf_disarm(e) == LE_OK);
  CHECK(history_manifest_count(dir, "\"kind\": 0") == 0);
  le_engine_destroy(e);
}

/* The arm snapshot is read before the arm applies, so a pass or a take it
 * found running may finish in between, unlogged. The image is staged when it
 * is replaced, and the stem plays it from the start. */
static void test_stem_of_a_track_that_settles_before_the_arm(void) {
  printf("test_stem_of_a_track_that_settles_before_the_arm\n");
  for (int take = 0; take < 2; ++take) {
    for (int clear = 0; clear < 2; ++clear) {
      le_engine* e = sst_engine();
      const char* dir = render_test_dir("sst-settles-before-arm");
      if (take) {
        sst_at = 0;
        CHECK(le_engine_record(e, 0) == LE_OK);
        sst_run(e, 3, 0.3f, SST_LEN, 1);
      } else {
        sst_take(e);
        CHECK(le_engine_record(e, 0) == LE_OK);
        sst_run(e, 7, 0.2f, SST_LEN / 2, 1);
      }
      CHECK(le_engine_record(e, 0) == LE_OK);
      sst_run(e, 3, take ? 0.3f : 0.0f, 480, 1);
      sst_run(e, 0, 0.0f, 3 * SST_LEN - 480, 1);
      snprintf(sst_arm_json, sizeof(sst_arm_json),
               "\"tracks\":[{\"channel\":0,\"state\":\"%s\",\"lanes\":[{"
               "\"lane\":0,\"deferred\":true}]}]",
               take ? "recording" : "overdubbing");
      CHECK(perf_arm_dir_long(e, dir) == LE_OK);
      drain(e);
      sst_at = 0;
      sst_run(e, 0, 0.0f, SST_LEN + 500, 1);
      if (clear) CHECK(le_engine_clear(e, 0) == LE_OK);
      sst_run(e, 0, 0.0f, 1000, 1);
      char what[48];
      snprintf(what, sizeof(what), "%s settles, %s", take ? "a take" : "a pass",
               clear ? "Clear" : "disarm");
      sst_expect(what, sst_finish(e, dir, 0), SST_EXACT);
      le_engine_destroy(e);
    }
  }
}

/* A device change that takes the material away leaves no disarm image: what
 * the track played is staged as the capture ends. */
static void test_stem_outlives_a_device_change(void) {
  printf("test_stem_outlives_a_device_change\n");
  const char* dir;
  le_engine* e = sst_armed("sst-device-change", &dir);
  sst_dub(e, 7, SST_LEN / 2);
  sst_run(e, 0, 0.0f, 2 * SST_LEN + 100, 1);
  CHECK(le_engine_configure(e, 48000, 1, 1, 48000) == LE_OK);
  sst_snapshot(e, dir, "disarm.wav", sst_disarm_json, sizeof(sst_disarm_json));
  CHECK(strcmp(sst_disarm_json, "\"tracks\":[]") == 0);
  sst_expect("a device change", sst_render(e, dir, 0), SST_EXACT);
  le_engine_destroy(e);
}

/* Facts lost to a full log ring fail every stem; the master stays. */
static void test_stem_fails_after_a_lost_fact(void) {
  printf("test_stem_fails_after_a_lost_fact\n");
  for (int ctrl = 0; ctrl < 2; ++ctrl) {
    const char* dir;
    le_engine* e =
        sst_armed(ctrl ? "sst-lost-ctrl-fact" : "sst-lost-fact", &dir);
    atomic_fetch_add(ctrl ? &e->a_perf_log_ctrl_overruns
                          : &e->a_perf_log_overruns, 1u);
    sst_expect("a lost fact", sst_finish(e, dir, 0), SST_FAILED);
    CHECK(history_manifest_count(dir, "\"log_overruns\": 1,") == 1);
    char path[700];
    snprintf(path, sizeof(path), "%s/master-001.wav", dir);
    CHECK(file_size_for_test(path) == 84 + (long)sizeof(float) * sst_at);
    le_engine_destroy(e);
  }
}

/* An overdub on an image a history operation brought back inside the capture:
 * the stem goes from the image to each pass's result, and on to whatever
 * replaces it. */
static void test_stem_of_an_overdub_on_an_image(void) {
  printf("test_stem_of_an_overdub_on_an_image\n");
  static const char* sources[] = {"undo", "redo", "clear undo", "peel",
                                  "first half", "double", "stopped undo",
                                  "undo in the overdub's block"};
  static const char* passes[] = {"half a pass", "one pass", "three passes",
                                 "two overdubs"};
  static const char* ends[] = {"disarm", "undo", "clear", "stop and play",
                               "undo and overdub"};
  for (int k = 0; k < 8 * 4 * 5; ++k) {
    const int source = k / 20, pass = k / 5 % 4, end = k % 5;
    char name[32], what[96];
    snprintf(name, sizeof(name), "sst-image-%d", k);
    snprintf(what, sizeof(what), "%s, %s, %s", sources[source], passes[pass],
             ends[end]);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    sst_dub(e, 7, SST_LEN / 2);
    sst_run(e, 0, 0.0f, SST_LEN + 100, 1);
    uint64_t id = 0;
    switch (source) {
      case 1:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 500, 1);
        CHECK(le_engine_redo(e, 0) == LE_OK);
        break;
      case 2:
        CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 500, 1);
        CHECK(le_engine_undo(e, 0) == LE_OK);
        break;
      case 3:
        CHECK(le_engine_peel(e, 0) == LE_OK);
        break;
      case 4:
        CHECK(le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF, &id) == LE_OK);
        break;
      case 5:
        CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
        break;
      case 6:
        CHECK(le_engine_stop_track(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 1000, 1);
        CHECK(le_engine_undo(e, 0) == LE_OK);
        break;
      default:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        break;
    }
    if (source != 7) sst_run(e, 0, 0.0f, 700, 1);
    const int len = load_i32(&e->tracks[0].lanes[0].a_len);
    sst_dub(e, 5, pass == 0 ? len / 2 : pass == 2 ? 3 * len : len);
    sst_run(e, 0, 0.0f, 1500, 1);
    if (pass == 3) {
      sst_dub(e, 9, len / 2);
      sst_run(e, 0, 0.0f, 1500, 1);
    }
    switch (end) {
      case 1:
      case 4:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 900, 1);
        if (end == 4) sst_dub(e, 11, len / 2);
        break;
      case 2:
        CHECK(le_engine_clear(e, 0) == LE_OK);
        break;
      case 3:
        CHECK(le_engine_stop_track(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 1000, 1);
        CHECK(le_engine_play(e, 0) == LE_OK);
        break;
      default:
        break;
    }
    sst_run(e, 0, 0.0f, SST_LEN + 300, 1);
    sst_expect(what, sst_finish(e, dir, 0), SST_EXACT);
    le_engine_destroy(e);
  }
}

/* A Play that restarts the loop, or a turn, before the loop comes round to
 * an overdub: live reads the overdub at once, and so does the stem. */
static void test_stem_of_a_jump_into_a_pass(void) {
  printf("test_stem_of_a_jump_into_a_pass\n");
  static const char* jumps[] = {"stop and play", "reverse"};
  for (int k = 0; k < 16; ++k) {
    char name[32];
    snprintf(name, sizeof(name), "sst-jump-%d", k);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    sst_run(e, 0, 0.0f, k / 2 * 512, 1);
    sst_dub(e, 9, SST_LEN / 4);
    sst_run(e, 0, 0.0f, 700, 1);
    if (k % 2 == 0) {
      CHECK(le_engine_stop_track(e, 0) == LE_OK);
      sst_run(e, 0, 0.0f, 1000, 1);
      CHECK(le_engine_play(e, 0) == LE_OK);
    } else {
      uint64_t id = 0;
      CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK);
    }
    sst_run(e, 0, 0.0f, 2 * SST_LEN, 1);
    sst_expect(jumps[k % 2], sst_finish(e, dir, 0), SST_EXACT);
    le_engine_destroy(e);
  }
}

/* The same before the overdub has retired, while its undo layer is filled: no
 * fact says where the overdub ends, so the stem fails, for a second overdub
 * there too. */
static void test_stem_of_a_jump_into_an_unfinished_pass(void) {
  printf("test_stem_of_a_jump_into_an_unfinished_pass\n");
  static const char* jumps[] = {"play", "reverse", "speed", "overdub",
                                "play then clear", "none",
                                "reverse while stopped",
                                "reverse in the stop's fade"};
  for (int k = 0; k < 8; ++k) {
    char name[32];
    snprintf(name, sizeof(name), "sst-fill-%d", k);
    const char* dir;
    le_engine* e = sst_armed(name, &dir);
    sst_dub(e, 9, SST_LEN / 4);
    const int play = k == 0 || k == 4;
    if (play || k >= 6) CHECK(le_engine_stop_track(e, 0) == LE_OK);
    sst_block = 1; /* a block fills 512 samples */
    for (int i = 0; i < 2000 && !layer_filling(&e->tracks[0]); ++i) {
      sst_run(e, 0, 0.0f, 1, 1);
    }
    CHECK(layer_filling(&e->tracks[0]));
    if (k == 6) { /* silent, with the event ring too full to retire into */
      le_command junk = {0};
      junk.code = 9999;
      while (le_ring_push(&e->evt_ring, junk)) {
      }
      sst_run(e, 0, 0.0f, 1000, 0);
      CHECK(e->tracks[0].dub_retire_slot >= 0);
    }
    uint64_t id = 0;
    if (play) CHECK(le_engine_play(e, 0) == LE_OK);
    if (k == 1 || k >= 6) CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK);
    if (k == 2) CHECK(le_engine_set_speed(e, 2, 1, &id) == LE_OK);
    if (k == 3) CHECK(le_engine_record(e, 0) == LE_OK);
    sst_run(e, 5, 0.2f, 2, 1);
    if (k == 4) CHECK(le_engine_clear(e, 0) == LE_OK);
    sst_block = ODR_BLOCK;
    if (k >= 6) { /* heard from its Play, after the pass retired */
      sst_run(e, 0, 0.0f, 1000, 1);
      CHECK(le_engine_play(e, 0) == LE_OK);
    }
    if (k == 3) {
      sst_run(e, 5, 0.2f, SST_LEN, 1);
      CHECK(le_engine_record(e, 0) == LE_OK);
    }
    sst_run(e, 0, 0.0f, 2 * SST_LEN, 1);
    sst_expect(jumps[k], sst_finish(e, dir, 0),
               k == 5 || k == 6 ? SST_EXACT : SST_FAILED);
    le_engine_destroy(e);
  }
}

/* A Sync take played past the length it keeps becomes an overdub over its
 * start (SEG-276), laid down over some blocks after the take's end. Until that
 * layer has retired, a jump or another overdub fails the stem; from then on
 * the stem follows a jump, an Undo and an overdub on what the Undo brought
 * back. */
static void test_stem_of_a_take_past_its_length(void) {
  printf("test_stem_of_a_take_past_its_length\n");
  enum { L = 10 * SST_LEN }; /* longer than the fold's first chunk */
  static const struct {
    const char* what;
    int early, rec_dub; /* early: while the overdub is laid down */
    sst_result want;
  } cases[] = {
      {"past its length", 0, 0, SST_EXACT},
      {"past its length, play early", 1, 0, SST_FAILED},
      {"past its length, reverse early", 1, 0, SST_FAILED},
      {"past its length, overdub early", 1, 0, SST_FAILED},
      {"past its length, play", 0, 0, SST_EXACT},
      {"past its length, reverse", 0, 0, SST_EXACT},
      {"past its length, undo", 0, 0, SST_EXACT},
      {"past its length, undo and overdub", 0, 0, SST_EXACT},
      {"past its length, dub on, play", 0, 1, SST_EXACT},
  };
  for (int k = 0; k < 9; ++k) {
    char name[32];
    snprintf(name, sizeof(name), "sst-past-%d", k);
    const char* dir = render_test_dir(name);
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 1, 200000) == LE_OK);
    CHECK(le_perf_set_follow_output(e, 0) == LE_OK);
    CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
    drain(e);
    CHECK(le_engine_crown_primary(e, 1) == LE_OK);
    drain(e);
    sst_arm(e, dir);
    CHECK(le_engine_record(e, 1) == LE_OK);
    sst_run(e, 0, 0.0f, L, 1);
    CHECK(le_engine_record(e, 1) == LE_OK);
    sst_run(e, 0, 0.0f, 480, 1);
    CHECK(le_engine_set_rec_dub(e, cases[k].rec_dub) == LE_OK);
    CHECK(le_engine_record(e, 0) == LE_OK);
    sst_run(e, 0, 0.0f, L - e->clock.position, 1);
    sst_run(e, 3, 0.3f, L * 8 / 5, 1);
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_RECORDING);
    CHECK(le_engine_record(e, 0) == LE_OK);
    if (cases[k].rec_dub) {
      sst_run(e, 5, 0.2f, 3000, 1);
      CHECK(le_engine_record(e, 0) == LE_OK);
    }
    if (cases[k].early) {
      sst_block = 1; /* a block lays down 512 samples */
      sst_run(e, 0, 0.0f, 2, 1);
      CHECK(e->tracks[0].fold.left > 0);
    } else {
      sst_run(e, 0, 0.0f, 2000, 1);
      CHECK(!load_i32(&e->tracks[0].a_layer_in_flight));
    }
    CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == L);
    uint64_t id = 0;
    switch (k) {
      case 1:
      case 4:
      case 8:
        CHECK(le_engine_stop_track(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 2, 1);
        CHECK(le_engine_play(e, 0) == LE_OK);
        break;
      case 2:
      case 5:
        CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK);
        break;
      case 3:
        sst_dub(e, 9, 4);
        break;
      case 6:
      case 7:
        CHECK(le_engine_undo(e, 0) == LE_OK);
        sst_run(e, 0, 0.0f, 700, 1);
        if (k == 7) sst_dub(e, 9, L / 2);
        break;
      default:
        break;
    }
    sst_run(e, 0, 0.0f, 2, 1);
    sst_block = ODR_BLOCK;
    sst_run(e, 0, 0.0f, 2 * L + 300, 1);
    sst_expect(cases[k].what, sst_finish(e, dir, 0), cases[k].want);
    le_engine_destroy(e);
  }
}

static void run_stem_staging_tests(void) {
  test_stem_of_a_take_past_its_length();
  test_stem_of_a_jump_into_an_unfinished_pass();
  test_stem_of_a_jump_into_a_pass();
  test_stem_of_an_overdub_on_an_image();
  test_stem_keeps_a_replaced_pass();
  test_stem_keeps_what_a_record_goes_over();
  test_stem_keeps_what_a_waiting_record_goes_over();
  test_stem_after_a_record_called_off();
  test_stem_keeps_a_cleared_take();
  test_stem_of_an_unfinished_pass();
  test_stem_keeps_what_a_cut_overdub_played();
  test_stem_keeps_what_a_refused_clear_finds();
  test_stem_of_a_stop_that_timed_out();
  test_stem_keeps_an_unpolled_retire();
  test_stem_of_more_passes_than_slots();
  test_stem_survives_a_dropped_take();
  test_no_stem_of_an_undone_take();
  test_stem_keeps_a_pass_under_a_waiting_record();
  test_stem_ignores_a_retire_before_the_arm();
  test_stem_of_a_track_that_settles_before_the_arm();
  test_stem_outlives_a_device_change();
  test_stem_fails_after_a_lost_fact();
}
