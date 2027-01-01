/* SEG-349: an input as it was heard in a take, made again with other pedals
 * (le_perf_remake_begin with "input"). A real capture through the public API
 * of a monitored input that is played all along: its pedals are moved, it is
 * muted, switched off, put under the tuner and under While recording, and its
 * level and place change. What the take wrote down as heard is what the remake
 * has to give, sample by sample, from the clean recording and the log.
 *
 * As in test_engine_remake.h, the same take is played again with other pedals
 * for what the first one must sound like with those. Included by
 * test_engine_core.c after that file. */

typedef struct inr_take {
  char dir[600];
  le_fx_recipe pedals; /* at the arm */
  uint64_t frames;
  float* live; /* input 0 as heard, stereo; the caller frees */
  uint64_t silent[8][2]; /* where it must be silent */
  int silences;
  uint64_t restart_at; /* where a take on it starts its chain anew */
} inr_take;

enum {
  INR_MOVES = 1,    /* switches and settings of its pedals */
  INR_REARRANGE = 2, /* a pedal is put in, and another taken out */
  INR_CENTRED = 4,  /* it is never moved to a side */
};

static le_fx_recipe inr_first_pedals(void) {
  le_fx_recipe r;
  memset(&r, 0, sizeof(r));
  r.enabled = 1;
  r.count = 2;
  rst_set(&r, 0, LE_FX_DRIVE, 1);
  rst_set(&r, 1, LE_FX_DELAY, 2);
  r.level[1] = 0.8f;
  return r;
}

static le_fx_recipe inr_other_pedals(void) {
  le_fx_recipe r;
  memset(&r, 0, sizeof(r));
  r.enabled = 1;
  r.count = 3;
  rst_set(&r, 0, LE_FX_FILTER, 1);
  rst_set(&r, 1, LE_FX_REVERB, 2);
  r.placement[1] = 0.3f;
  rst_set(&r, 2, LE_FX_TREMOLO, 3);
  return r;
}

static uint64_t inr_now(le_engine* e) {
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  return (uint64_t)snap.perf_frames;
}

/* Notes that the input is silent from [from], a fade after it, to now. */
static void inr_was_silent(inr_take* t, le_engine* e, uint64_t from) {
  CHECK(t->silences < 8);
  t->silent[t->silences][0] = from + 600;
  t->silent[t->silences++][1] = inr_now(e);
}

static inr_take inr_play(const char* name, le_fx_recipe pedals, int events) {
  const int moves = events & INR_MOVES;
  const int some = 47 * LST_BLOCK;
  inr_take t;
  memset(&t, 0, sizeof(t));
  snprintf(t.dir, sizeof(t.dir), "%s", render_test_dir(name));
  t.pedals = pedals;
  le_engine* e = rst_engine(2);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 0, 0x3) == LE_OK);
  CHECK(le_engine_set_monitor_input_volume(e, 0, 0.8f) == LE_OK);
  if (!(events & INR_CENTRED)) {
    CHECK(le_engine_set_monitor_input_pan(e, 0, -0.3f) == LE_OK);
  }
  uint32_t revision = 0;
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, ++revision,
                                &pedals) == LE_OK);
  /* Silent until the arm: what rings on from before a take is in none of its
   * recordings. */
  lst_pump(e, NULL, -1, 2000);
  lst_signal sig[LST_INPUTS] = {{0.0021, 0.3f, 0.0}};
  CHECK(perf_arm_dir_long(e, t.dir) == LE_OK);
  drain(e);
  lst_pump(e, sig, -1, some);

  if (moves) CHECK(le_engine_set_monitor_input_fx_param(e, 0, 1, 0, 0.4f) == LE_OK);
  lst_pump(e, sig, -1, some);
  if (moves) CHECK(le_engine_set_monitor_input_fx_enabled(e, 0, 0, 0) == LE_OK);
  lst_pump(e, sig, -1, some);
  if (moves) CHECK(le_engine_set_monitor_input_fx_enabled(e, 0, 0, 1) == LE_OK);
  lst_pump(e, sig, -1, some);
  if (moves) CHECK(le_engine_set_monitor_input_fx_chain_enabled(e, 0, 0) == LE_OK);
  lst_pump(e, sig, -1, some);
  if (moves) CHECK(le_engine_set_monitor_input_fx_chain_enabled(e, 0, 1) == LE_OK);
  lst_pump(e, sig, -1, some);
  if (events & INR_REARRANGE) {
    le_fx_recipe r = pedals;
    rst_insert(&r, 0, LE_FX_REVERB, 9);
    r.params[2][1] = 0.7f;
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, ++revision,
                                  &r) == LE_OK);
    lst_pump(e, sig, -1, some);
    rst_delete(&r, 1);
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, ++revision,
                                  &r) == LE_OK);
    lst_pump(e, sig, -1, some);
  }

  /* Off by each of its switches: its chain stands still and goes on later. */
  uint64_t at = inr_now(e);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  lst_pump(e, sig, -1, some);
  inr_was_silent(&t, e, at);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  lst_pump(e, sig, -1, some);
  at = inr_now(e);
  CHECK(le_engine_set_monitor_input(e, 0, 0) == LE_OK);
  lst_pump(e, sig, -1, some);
  inr_was_silent(&t, e, at);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  lst_pump(e, sig, -1, some);
  at = inr_now(e);
  CHECK(le_engine_set_tuner_input(e, 0) == LE_OK);
  CHECK(le_engine_set_tuner_mute(e, 1u) == LE_OK);
  lst_pump(e, sig, -1, some);
  inr_was_silent(&t, e, at);
  CHECK(le_engine_set_tuner_input(e, -1) == LE_OK);
  lst_pump(e, sig, -1, some);

  CHECK(le_engine_set_monitor_input_volume(e, 0, 0.5f) == LE_OK);
  lst_pump(e, sig, -1, some);
  if (!(events & INR_CENTRED)) {
    CHECK(le_engine_set_monitor_input_pan(e, 0, 0.6f) == LE_OK);
  }
  lst_pump(e, sig, -1, some);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  lst_pump(e, sig, -1, some);

  /* A take of what its pedals play runs them while it is muted, unheard. */
  at = inr_now(e);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  lst_pump(e, sig, -1, some);
  t.restart_at = inr_now(e);
  le_record_image image = heard_image(1, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  lst_pump(e, sig, -1, RST_LEN);
  CHECK(le_engine_record(e, 0) == LE_OK);
  lst_pump(e, sig, -1, some);
  inr_was_silent(&t, e, at);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  lst_pump(e, sig, -1, some);

  /* While recording: it fades out, in with a take, and out again. */
  CHECK(le_engine_set_monitor_while_recording(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_track_monitor_through(
            e, 0, LE_MONITOR_THROUGH_RECORDING) == LE_OK);
  at = inr_now(e);
  lst_pump(e, sig, -1, some);
  inr_was_silent(&t, e, at);
  CHECK(le_engine_record(e, 0) == LE_OK);
  lst_pump(e, sig, -1, some);
  CHECK(le_engine_record(e, 0) == LE_OK);
  lst_pump(e, sig, -1, RST_LEN);
  CHECK(le_engine_set_monitor_while_recording(e, 0, 0) == LE_OK);
  /* Into the render's second block. */
  lst_pump(e, sig, -1, RMK_BLOCK / 4);

  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.perf_overruns == 0);
  CHECK(atomic_load(&e->a_perf_log_overruns) == 0);
  t.frames = (uint64_t)snap.perf_frames;
  CHECK(t.frames > RMK_BLOCK && t.frames < 2 * RMK_BLOCK);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_engine_destroy(e);

  t.live = calloc((size_t)t.frames * 2, sizeof(float));
  char path[700];
  snprintf(path, sizeof(path), "%s/input-0-001.wav", t.dir);
  FILE* f = perf_fopen_payload(path);
  CHECK(f != NULL && t.live != NULL);
  if (f != NULL && t.live != NULL) {
    CHECK(fread(t.live, 2 * sizeof(float), (size_t)t.frames, f) == t.frames);
  }
  if (f != NULL) fclose(f);

  static char json[1024 * 1024];
  snprintf(path, sizeof(path), "%s/performance.json", t.dir);
  json[read_file_for_test(path, json, sizeof(json) - 1)] = '\0';
  char* end = strrchr(json, '}');
  f = end != NULL ? fopen(path, "wb") : NULL;
  CHECK(f != NULL);
  if (f != NULL) {
    fwrite(json, 1, (size_t)(end - json), f);
    fprintf(f, ",\"armSnapshot\":{\"followOutput\":false,\"captureMask\":3,"
               "\"outputEnabledMask\":3,\"tracks\":[]}}");
    CHECK(fclose(f) == 0);
  }
  return t;
}

/* The spec that says what take [t]'s log says of the input's pedals. The
 * caller frees it. */
static char* inr_spec(const inr_take* t, const char* more) {
  char path[700];
  snprintf(path, sizeof(path), "%s/spec.json", t->dir);
  FILE* f = fopen(path, "wb");
  CHECK(f != NULL);
  if (f == NULL) return NULL;
  fprintf(f, "{\"input\":0,%s", more);
  rmk_print_chain(f, &t->pedals);
  fprintf(f, ",\"moves\":[");
  static unsigned char buf[1 << 20];
  snprintf(path, sizeof(path), "%s/events.log", t->dir);
  const size_t n = read_binary_file_for_test(path, buf, sizeof(buf));
  const char* comma = "";
  for (size_t i = 0; i < log_entry_count(n); ++i) {
    le_perf_log_entry entry;
    decode_log_entry_at(buf, i, &entry);
    const le_log_command* cmd = &entry.cmd;
    const unsigned long long frame = entry.frame;
    if (cmd->code == LE_PLOG_SET_LANE_FX_PARAM &&
        cmd->fx.lane == LE_PLOG_LANE_INPUT) {
      fprintf(f, "%s[%llu,-1,%d,%d,%.12f]", comma, frame,
              LE_PLOG_FX_PARAM_INDEX(cmd->fx.index),
              LE_PLOG_FX_PARAM_PARAM(cmd->fx.index),
              (double)bits_to_f32((uint32_t)cmd->fx.type));
    } else if (cmd->code == LE_PLOG_SET_LANE_FX_ENABLED &&
               cmd->fx.lane == LE_PLOG_LANE_INPUT) {
      fprintf(f, "%s[%llu,-1,%d,-1,%d]", comma, frame, cmd->fx.index,
              cmd->fx.type != 0);
    } else if (cmd->code == LE_PLOG_SET_LANE_FX_CHAIN_ENABLED &&
               cmd->lanef.lane == LE_PLOG_LANE_INPUT) {
      fprintf(f, "%s[%llu,-1,-1,-1,%d]", comma, frame,
              cmd->lanef.value != 0.0f);
    } else {
      continue;
    }
    comma = ",";
  }
  fprintf(f, "]}");
  CHECK(fclose(f) == 0);
  char* spec = calloc(1, 1 << 16);
  CHECK(spec != NULL);
  snprintf(path, sizeof(path), "%s/spec.json", t->dir);
  if (spec != NULL) CHECK(read_file_for_test(path, spec, (1 << 16) - 1) > 0);
  return spec;
}

/* Remakes the input of [t] with [spec] and holds it against [want]. */
static void inr_expect(const char* what, const inr_take* t, const char* spec,
                       const float* want, float limit) {
  rmk_take take;
  memset(&take, 0, sizeof(take));
  snprintf(take.dir, sizeof(take.dir), "%s", t->dir);
  take.frames = t->frames;
  float* got = spec != NULL ? rmk_remake(&take, spec) : NULL;
  CHECK(got != NULL && want != NULL);
  if (got != NULL && want != NULL) {
    uint64_t at = 0;
    const float d = lst_diff(got, want, t->frames * 2, &at);
    if (d >= limit) {
      printf("    %s: max diff %.7f at frame %llu of %llu\n", what, (double)d,
             (unsigned long long)(at / 2), (unsigned long long)t->frames);
    }
    CHECK(d < limit);
    for (int i = 0; i < t->silences; ++i) {
      CHECK(lst_peak(want, t->silent[i][0] * 2, t->silent[i][1] * 2) == 0.0f);
      CHECK(lst_peak(got, t->silent[i][0] * 2, t->silent[i][1] * 2) == 0.0f);
    }
  }
  free(got);
}

static void test_a_remade_input_is_as_if_played_with_its_pedals(void) {
  printf("test_a_remade_input_is_as_if_played_with_its_pedals\n");
  inr_take first = inr_play("inr-first", inr_first_pedals(), INR_MOVES);
  inr_take other = inr_play("inr-other", inr_other_pedals(), 0);
  CHECK(first.frames == other.frames);
  uint64_t at = 0;
  if (first.live != NULL && other.live != NULL) {
    CHECK(lst_diff(first.live, other.live, first.frames * 2, &at) > 0.05f);
    CHECK(lst_peak(first.live, 0, first.frames * 2) > 0.05f);
  }
  char* spec = inr_spec(&first, "");
  inr_expect("its own pedals", &first, spec, first.live, 1e-5f);
  free(spec);
  spec = inr_spec(&other, "");
  inr_expect("other pedals", &first, spec, other.live, 1e-5f);
  free(spec);

  /* None at all where there were some, and some where there were none. */
  le_fx_recipe none;
  memset(&none, 0, sizeof(none));
  none.enabled = 1;
  inr_take plain = inr_play("inr-plain", none, 0);
  spec = inr_spec(&plain, "");
  inr_expect("no pedals", &first, spec, plain.live, 1e-6f);
  free(spec);
  spec = inr_spec(&other, "");
  inr_expect("pedals on a plain one", &plain, spec, other.live, 1e-5f);
  free(spec);

  /* Its pans left out: as if it had stood in the middle. */
  inr_take centred = inr_play("inr-centred", inr_first_pedals(),
                              INR_MOVES | INR_CENTRED);
  spec = inr_spec(&first, "\"centred\":true,");
  inr_expect("centred", &first, spec, centred.live, 1e-5f);
  free(spec);
  free(first.live);
  free(other.live);
  free(plain.live);
  free(centred.live);
}

/* A pedal put in and one taken out reach the log as the lane LE_PLOG_LANE_INPUT
 * of the input: what each slot holds, and its settings. */
static void test_input_recipes_are_logged(void) {
  printf("test_input_recipes_are_logged\n");
  inr_take t = inr_play("inr-rearranged", inr_first_pedals(), INR_REARRANGE);
  static unsigned char buf[1 << 20];
  char path[700];
  snprintf(path, sizeof(path), "%s/events.log", t.dir);
  const size_t entries =
      log_entry_count(read_binary_file_for_test(path, buf, sizeof(buf)));
  static const struct { int slot, type, renewed; } want[] = {
      {0, LE_FX_REVERB, 1}, {1, LE_FX_DRIVE, 1}, {2, LE_FX_DELAY, 1},
      {0, LE_FX_REVERB, 0}, {1, LE_FX_DELAY, 1}, {2, LE_FX_NONE, 0}};
  int seen = 0;
  int counts = 0;
  int moved = 0;
  int restarts = 0;
  int with_take = 0;
  for (size_t i = 0; i < entries; ++i) {
    le_perf_log_entry entry;
    decode_log_entry_at(buf, i, &entry);
    const le_log_command* cmd = &entry.cmd;
    if (cmd->code == LE_PLOG_LANE_FX_ENTRY) {
      CHECK(cmd->fx_entry_log.channel == 0);
      CHECK(cmd->fx_entry_log.lane == (uint8_t)LE_PLOG_LANE_INPUT);
      if (seen < 6) {
        CHECK(cmd->fx_entry_log.index == want[seen].slot);
        CHECK(cmd->fx_entry_log.type == want[seen].type);
        CHECK(((cmd->fx_entry_log.flags & LE_PLOG_FX_ENTRY_RENEWED) != 0) ==
              want[seen].renewed);
      }
      ++seen;
    } else if (cmd->code == LE_CMD_SET_LANE_FX_COUNT) {
      CHECK(cmd->fxcount.lane == LE_PLOG_LANE_INPUT);
      CHECK(cmd->fxcount.count == (counts == 0 ? 3 : 2));
      ++counts;
    } else if (cmd->code == LE_PLOG_SET_LANE_FX_PARAM &&
               cmd->fx.index == LE_PLOG_FX_PARAM_PACK(2, 1)) {
      moved |= bits_to_f32((uint32_t)cmd->fx.type) == 0.7f;
    } else if (cmd->code == LE_PLOG_INPUT_HEARD) {
      CHECK(cmd->input_log.input == 0); /* the only one that is captured */
      if (cmd->input_log.flags & LE_PLOG_INPUT_RESTARTED) {
        ++restarts;
        with_take |= entry.frame == t.restart_at;
      }
    }
  }
  CHECK(seen == 6);
  CHECK(counts == 2);
  CHECK(moved);
  /* With the take on the muted input, and twice under While recording. */
  CHECK(with_take);
  CHECK(restarts == 3);
  free(t.live);
}

/* What cannot be made again is refused, and leaves nothing. */
static void test_an_input_that_cannot_be_remade(void) {
  printf("test_an_input_that_cannot_be_remade\n");
  inr_take t = inr_play("inr-refused", inr_first_pedals(), 0);
  char out[700];
  snprintf(out, sizeof(out), "%s/remade.wav", t.dir);
  static const char* const specs[] = {
      "{\"input\":0,\"channel\":0}",
      "{\"input\":-1}",
      "{\"input\":4096}",
      "{\"input\":32}", /* an instrument */
      "{\"input\":1}", /* nobody heard it */
      "{\"input\":0,\"effects\":[{\"type\":0}],\"moves\":[[0,0,0,0,0.5]]}",
      "{\"input\":0,\"effects\":[{\"type\":99999}]}"};
  le_engine* e = le_engine_create();
  uint64_t frames = 0;
  for (size_t i = 0; i < sizeof(specs) / sizeof(specs[0]); ++i) {
    CHECK(le_perf_remake_begin(e, t.dir, specs[i], out) == LE_OK);
    CHECK(rmk_wait(e, &frames) == LE_ERR_INVALID);
    CHECK(!rmk_exists(out));
  }
  /* Its clean recording is gone. */
  char raw[700];
  snprintf(raw, sizeof(raw), "%s/input-raw-0-001.wav", t.dir);
  CHECK(remove(raw) == 0);
  CHECK(le_perf_remake_begin(e, t.dir, "{\"input\":0}", out) == LE_OK);
  CHECK(rmk_wait(e, &frames) == LE_ERR_INVALID);
  CHECK(!rmk_exists(out));
  le_engine_destroy(e);
  free(t.live);
}

static void run_input_remake_tests(void) {
  test_a_remade_input_is_as_if_played_with_its_pedals();
  test_input_recipes_are_logged();
  test_an_input_that_cannot_be_remade();
}
