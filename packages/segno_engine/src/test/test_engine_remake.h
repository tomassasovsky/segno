/* SEG-349: a track of a finished take rendered again with other pedals
 * (le_perf_remake_begin), and more of its heard stem (SEG-362). A real capture
 * through the public API of one track with two lanes, each recording its own
 * input, with pedals on the lanes and on the track. The track is all that
 * reaches the captured master.
 *
 * The same take is played again with other pedals: what was captured then is
 * what the first take must sound like once it is remade with those. Included
 * by test_engine_core.c after test_engine_recipe_stems.h. */

/* The pedals of a take: the lanes' chains and the track's own. */
typedef struct rmk_pedals {
  le_fx_recipe lane[2];
  le_fx_recipe track;
} rmk_pedals;

typedef struct rmk_take {
  char dir[600];
  rmk_pedals pedals; /* at the arm */
  uint64_t frames;
  float* live; /* the captured master, stereo; the caller frees */
  /* Where the second lane, and then the first, is muted for MUTED frames. */
  uint64_t muted_at[2];
  int moves;     /* how many switches and settings its log has */
  int succeeded; /* the track, as the render reports it */
  float pan;     /* of the second lane, when the take begins */
} rmk_take;

enum {
  RMK_MUTED = 47 * LST_BLOCK,
  RMK_BLOCK = 65536, /* LE_PR_BLOCK_FRAMES */
  /* What happens in a take. */
  RMK_MUTES = 1, /* its lanes and, for another track's solo, all of it */
  RMK_MOVES = 2, /* switches and settings of its pedals */
  RMK_LOST = 4,  /* what its lanes played is not in it any more */
  RMK_PANS = 8,  /* its lanes go to one side */
  RMK_CENTRED = 16, /* both of its lanes are in the middle */
};

static rmk_pedals rmk_first_pedals(void) {
  rmk_pedals p;
  memset(&p, 0, sizeof(p));
  p.lane[0].enabled = p.lane[1].enabled = p.track.enabled = 1;
  p.lane[1].count = 1;
  rst_set(&p.lane[1], 0, LE_FX_TREMOLO, 1);
  p.track.count = 2;
  p.track.pre_count = 1;
  rst_set(&p.track, 0, LE_FX_DELAY, 2);
  rst_set(&p.track, 1, LE_FX_DRIVE, 3);
  return p;
}

/* None of them where the first ones are. */
static rmk_pedals rmk_other_pedals(void) {
  rmk_pedals p;
  memset(&p, 0, sizeof(p));
  p.lane[0].enabled = p.lane[1].enabled = p.track.enabled = 1;
  p.lane[0].count = 1;
  rst_set(&p.lane[0], 0, LE_FX_DELAY, 1);
  p.lane[0].level[0] = 0.7f;
  p.track.count = 3;
  rst_set(&p.track, 0, LE_FX_FILTER, 2);
  p.track.level[0] = 0.8f;
  rst_set(&p.track, 1, LE_FX_REVERB, 3);
  p.track.placement[1] = 0.3f;
  rst_set(&p.track, 2, LE_FX_OCTAVER, 4);
  return p;
}

static void rmk_print_chain(FILE* f, const le_fx_recipe* r) {
  fprintf(f, "\"chainEnabled\":true,\"effects\":[");
  for (int s = 0; s < r->count; ++s) {
    fprintf(f,
            "%s{\"type\":%d,\"enabled\":true,\"placement\":\"%s\","
            "\"channels\":{\"placement\":%.9f,\"level\":%.9f},\"params\":[",
            s ? "," : "", r->type[s], s < r->pre_count ? "pre" : "post",
            (double)r->placement[s], (double)r->level[s]);
    for (int p = 0; p < LE_FX_PARAMS; ++p) {
      fprintf(f, "%s%.12f", p ? "," : "", (double)r->params[s][p]);
    }
    fprintf(f, "]}");
  }
  fprintf(f, "]");
}

static void rmk_finalize_manifest(const rmk_take* t, int32_t take_id) {
  static char json[1024 * 1024];
  char path[700];
  snprintf(path, sizeof(path), "%s/performance.json", t->dir);
  const size_t n = read_file_for_test(path, json, sizeof(json) - 1);
  CHECK(n > 0);
  json[n] = '\0';
  char* end = strrchr(json, '}');
  FILE* f = end != NULL ? fopen(path, "wb") : NULL;
  CHECK(f != NULL);
  if (f == NULL) return;
  fwrite(json, 1, (size_t)(end - json), f);
  fprintf(f,
          ",\"armSnapshot\":{\"followOutput\":false,\"captureMask\":3,"
          "\"outputEnabledMask\":3,\"latencyOffsetFrames\":0,\"tracks\":["
          "{\"channel\":0,\"state\":\"empty\",\"volume\":1,\"muted\":false,"
          "\"lanes\":[");
  for (int l = 0; l < 2; ++l) {
    fprintf(f,
            "%s{\"lane\":%d,\"lenFrames\":0,\"deferred\":true,\"volume\":1,"
            "\"pan\":%.1f,\"muted\":false,\"outputMask\":3,",
            l ? "," : "", l, l ? (double)t->pan : 0.0);
    rmk_print_chain(f, &t->pedals.lane[l]);
    fprintf(f, "}");
  }
  fprintf(f, "]}],\"trackChains\":[{\"channel\":0,");
  rmk_print_chain(f, &t->pedals.track);
  fprintf(f,
          "}]},\"disarmSnapshot\":{\"tracks\":[{\"channel\":0,"
          "\"state\":\"playing\",\"volume\":1,\"muted\":false,\"lanes\":["
          "{\"lane\":0,\"lenFrames\":%d,\"deferred\":false,\"takeId\":%d,"
          "\"pcmRef\":\"track0-lane0.wav\"},{\"lane\":1,\"lenFrames\":%d,"
          "\"deferred\":false,\"pcmRef\":\"track0-lane1.wav\"}]}]}}",
          RST_LEN, take_id, RST_LEN);
  CHECK(fclose(f) == 0);
}

/* Where the second lane is when the take begins. */
static float rmk_pan(int events) { return events & RMK_CENTRED ? 0.0f : 0.5f; }

static void rmk_some(le_engine* e) { lst_pump(e, NULL, -1, 47 * LST_BLOCK); }

/* Plays the take with [pedals] and renders it, with what [events] says. */
static rmk_take rmk_play(const char* name, rmk_pedals pedals, int events) {
  const int mutes = events & RMK_MUTES;
  const int moves = events & RMK_MOVES;
  rmk_take t;
  memset(&t, 0, sizeof(t));
  snprintf(t.dir, sizeof(t.dir), "%s", render_test_dir(name));
  t.pedals = pedals;
  t.pan = rmk_pan(events);
  t.moves = moves ? 8 : 0;
  le_engine* e = rst_engine(2);
  CHECK(set_lane_count_and_publish(e, 0, 2) == LE_OK);
  CHECK(le_engine_set_lane_pan(e, 0, 1, rmk_pan(events)) == LE_OK);
  for (int l = 0; l < 2; ++l) {
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 0, l, 1,
                                  &pedals.lane[l]) == LE_OK);
  }
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_TRACK, 0, 0, 1,
                                &pedals.track) == LE_OK);
  lst_pump(e, NULL, -1, 2000);

  CHECK(perf_arm_dir_long(e, t.dir) == LE_OK);
  drain(e);
  lst_pump(e, NULL, -1, 300);
  lst_signal take[LST_INPUTS] = {{5.0 / RST_LEN, 0.25f, 0.0},
                                 {8.0 / RST_LEN, 0.2f, 0.0}};
  CHECK(le_engine_record(e, 0) == LE_OK);
  lst_pump(e, take, -1, RST_LEN);
  CHECK(le_engine_record(e, 0) == LE_OK);
  lst_pump(e, take, -1, 480);
  rmk_some(e);

  if (moves) CHECK(le_engine_set_track_fx_param(e, 0, 0, 1, 0.8f) == LE_OK);
  rmk_some(e);
  for (int l = 0; l < 2; ++l) {
    if (events & RMK_PANS) CHECK(le_engine_set_lane_pan(e, 0, l, 1) == LE_OK);
  }
  const int with = pedals.lane[0].count > 0 ? 0 : 1;
  if (moves) CHECK(le_engine_set_lane_fx_param(e, 0, with, 0, 0, 0.8f) == LE_OK);
  rmk_some(e);
  if (moves) CHECK(le_engine_set_track_fx_enabled(e, 0, 1, 0) == LE_OK);
  rmk_some(e);
  if (moves) CHECK(le_engine_set_track_fx_enabled(e, 0, 1, 1) == LE_OK);
  rmk_some(e);
  if (moves) CHECK(le_engine_set_track_fx_chain_enabled(e, 0, 0) == LE_OK);
  rmk_some(e);
  if (moves) CHECK(le_engine_set_track_fx_chain_enabled(e, 0, 1) == LE_OK);
  rmk_some(e);
  if (moves) CHECK(le_engine_set_lane_fx_enabled(e, 0, with, 0, 0) == LE_OK);
  rmk_some(e);
  if (moves) CHECK(le_engine_set_lane_fx_enabled(e, 0, with, 0, 1) == LE_OK);
  rmk_some(e);
  for (int l = 1; l >= 0; --l) {
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    t.muted_at[1 - l] = (uint64_t)snap.perf_frames;
    if (mutes) CHECK(le_engine_set_lane_mute(e, 0, l, 1) == LE_OK);
    lst_pump(e, NULL, -1, RMK_MUTED);
    if (mutes) CHECK(le_engine_set_lane_mute(e, 0, l, 0) == LE_OK);
    rmk_some(e);
  }
  if (mutes) CHECK(le_engine_set_track_solo(e, 1, 1) == LE_OK);
  rmk_some(e);
  if (mutes) CHECK(le_engine_set_track_solo(e, 1, 0) == LE_OK);
  rmk_some(e);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  rmk_some(e);
  CHECK(le_engine_play(e, 0) == LE_OK);
  rmk_some(e);
  CHECK(le_engine_set_track_volume(e, 0, 0.7f) == LE_OK);
  /* Into the render's second block. */
  lst_pump(e, NULL, -1, RMK_BLOCK / 2);

  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.perf_overruns == 0);
  t.frames = (uint64_t)snap.perf_frames;
  CHECK(t.frames > RMK_BLOCK && t.frames < 2 * RMK_BLOCK);
  char path[700];
  for (int l = 0; l < 2; ++l) {
    static float lane[RST_LEN];
    CHECK(le_engine_export_track_lane(e, 0, l, lane, RST_LEN) == RST_LEN);
    snprintf(path, sizeof(path), "%s/track0-lane%d.wav", t.dir, l);
    test_write_wav_mono(path, lane, RST_LEN, 48000);
  }
  CHECK(le_perf_disarm(e) == LE_OK);
  t.live = calloc((size_t)t.frames * 2, sizeof(float));
  snprintf(path, sizeof(path), "%s/master-001.wav", t.dir);
  FILE* mf = perf_fopen_payload(path);
  CHECK(mf != NULL && t.live != NULL);
  if (mf != NULL && t.live != NULL) {
    CHECK(fread(t.live, 2 * sizeof(float), (size_t)t.frames, mf) == t.frames);
  }
  if (mf != NULL) fclose(mf);
  rmk_finalize_manifest(&t, snap.tracks[0].settled_take_id);
  if (events & RMK_LOST) {
    /* The file with what the lanes played. */
    static char json[1024 * 1024];
    snprintf(path, sizeof(path), "%s/performance.json", t.dir);
    json[read_file_for_test(path, json, sizeof(json) - 1)] = '\0';
    char* file = strstr(json, "played-");
    CHECK(file != NULL);
    if (file != NULL) {
      *strchr(file, '"') = '\0';
      snprintf(path, sizeof(path), "%s/%s", t.dir, file);
      CHECK(remove(path) == 0);
    }
  }
  CHECK(le_perf_render_begin(e, t.dir) == LE_OK);
  test_wait_for_render(e, 20000);
  int32_t channel = -1, succeeded = -1;
  CHECK(le_perf_render_track_status(e, 0, &channel, &succeeded) == LE_OK);
  CHECK(channel == 0);
  t.succeeded = succeeded;
  le_engine_destroy(e);
  return t;
}

/* The spec that says what take [t] says: its pedals at the arm, and every
 * switch and setting its log has. The caller frees it. */
static char* rmk_spec(const rmk_take* t, int unmuted) {
  char path[700];
  snprintf(path, sizeof(path), "%s/spec.json", t->dir);
  FILE* f = fopen(path, "wb");
  CHECK(f != NULL);
  if (f == NULL) return NULL;
  fprintf(f, "{\"channel\":0,\"unmuted\":%s,\"lanes\":[{\"lane\":0,",
          unmuted ? "true" : "false");
  rmk_print_chain(f, &t->pedals.lane[0]);
  fprintf(f, "},{\"lane\":1,");
  rmk_print_chain(f, &t->pedals.lane[1]);
  fprintf(f, "}],\"track\":{");
  rmk_print_chain(f, &t->pedals.track);
  fprintf(f, "},\"moves\":[");

  char log_path[700];
  snprintf(log_path, sizeof(log_path), "%s/events.log", t->dir);
  static unsigned char buf[1 << 20];
  const size_t n = read_binary_file_for_test(log_path, buf, sizeof(buf));
  int moves = 0;
  for (size_t i = 0; i < log_entry_count(n); ++i) {
    const unsigned char* raw = buf + 12 + i * 28;
    uint64_t frame;
    le_log_command cmd;
    memset(&cmd, 0, sizeof(cmd));
    memcpy(&frame, raw, 8);
    memcpy(&cmd, raw + 8, 20);
    const char* comma = moves ? "," : "";
    if (cmd.code == LE_PLOG_SET_LANE_FX_PARAM) {
      float value;
      memcpy(&value, &cmd.fx.type, sizeof(value));
      fprintf(f, "%s[%llu,%d,%d,%d,%.12f]", comma, (unsigned long long)frame,
              cmd.fx.lane, LE_PLOG_FX_PARAM_INDEX(cmd.fx.index),
              LE_PLOG_FX_PARAM_PARAM(cmd.fx.index), (double)value);
    } else if (cmd.code == LE_PLOG_SET_LANE_FX_ENABLED) {
      fprintf(f, "%s[%llu,%d,%d,-1,%d]", comma, (unsigned long long)frame,
              cmd.fx.lane, cmd.fx.index, cmd.fx.type != 0);
    } else if (cmd.code == LE_PLOG_SET_LANE_FX_CHAIN_ENABLED) {
      fprintf(f, "%s[%llu,%d,-1,-1,%d]", comma, (unsigned long long)frame,
              cmd.lanef.lane, cmd.lanef.value != 0.0f);
    } else {
      continue;
    }
    ++moves;
  }
  CHECK(moves == t->moves);
  fprintf(f, "]}");
  CHECK(fclose(f) == 0);
  char* spec = calloc(1, 1 << 20);
  CHECK(spec != NULL);
  if (spec != NULL) {
    CHECK(read_file_for_test(path, spec, (1 << 20) - 1) > 0);
  }
  return spec;
}

static int32_t rmk_wait(le_engine* e, uint64_t* frames) {
  int32_t done = 0;
  int32_t result = LE_OK;
  for (int i = 0; i < 20000 && !done; ++i) {
    result = le_perf_remake_poll(e, &done, frames);
    if (!done) test_sleep_ms(1);
  }
  CHECK(done);
  return result;
}

/* Remakes the track of [t] by [spec] and returns it, stereo, or NULL; the
 * caller frees. */
static float* rmk_remake(const rmk_take* t, const char* spec) {
  char out[700];
  snprintf(out, sizeof(out), "%s/remade.wav", t->dir);
  remove(out);
  le_engine* e = le_engine_create();
  CHECK(le_perf_remake_begin(e, t->dir, spec, out) == LE_OK);
  uint64_t frames = 0;
  const int32_t result = rmk_wait(e, &frames);
  CHECK(result == LE_OK);
  CHECK(frames == t->frames);
  le_engine_destroy(e);
  float* samples = calloc((size_t)t->frames * 2, sizeof(float));
  CHECK(samples != NULL);
  if (samples != NULL) {
    CHECK(test_read_wav_fixed(out, samples, (int32_t)t->frames * 2) ==
          (int32_t)t->frames * 2);
  }
  return samples;
}

static void rmk_expect(const char* what, const float* a, const float* b,
                       uint64_t frames) {
  if (a == NULL || b == NULL) return;
  uint64_t at = 0;
  const float d = lst_diff(a, b, frames * 2, &at);
  if (d >= 1e-5f) {
    printf("    %s: max diff %.7f at frame %llu\n", what, (double)d,
           (unsigned long long)(at / 2));
  }
  CHECK(d < 1e-5f);
}

static int rmk_same_bytes(const char* a, const char* b) {
  FILE* fa = fopen(a, "rb");
  FILE* fb = fopen(b, "rb");
  int same = fa != NULL && fb != NULL;
  while (same) {
    const int ca = fgetc(fa);
    const int cb = fgetc(fb);
    same = ca == cb;
    if (ca == EOF) break;
  }
  if (fa != NULL) fclose(fa);
  if (fb != NULL) fclose(fb);
  return same;
}

static int rmk_exists(const char* path) {
  FILE* f = fopen(path, "rb");
  if (f != NULL) fclose(f);
  return f != NULL;
}

static void test_a_remade_track_is_as_if_played_with_its_pedals(void) {
  printf("test_a_remade_track_is_as_if_played_with_its_pedals\n");
  rmk_take first = rmk_play("rmk-first", rmk_first_pedals(),
                            RMK_MUTES | RMK_MOVES);
  rmk_take other = rmk_play("rmk-other", rmk_other_pedals(),
                            RMK_MUTES | RMK_MOVES);
  rmk_take open = rmk_play("rmk-open", rmk_first_pedals(), RMK_MOVES);
  rmk_take still = rmk_play("rmk-still", rmk_first_pedals(), RMK_MUTES);
  CHECK(first.succeeded == 1);
  CHECK(first.frames == other.frames && first.frames == open.frames &&
        first.frames == still.frames);
  char stem_path[700], remade_path[700];
  snprintf(stem_path, sizeof(stem_path), "%s/stems/heard/track0.wav",
           first.dir);
  snprintf(remade_path, sizeof(remade_path), "%s/remade.wav", first.dir);
  float* stem = calloc((size_t)first.frames * 2, sizeof(float));
  CHECK(stem != NULL && first.live != NULL && other.live != NULL &&
        open.live != NULL && still.live != NULL);
  if (stem == NULL || first.live == NULL || other.live == NULL ||
      open.live == NULL || still.live == NULL) {
    goto done;
  }

  /* The render's own: the lane that is not muted is heard. */
  CHECK(test_read_wav_fixed(stem_path, stem, (int32_t)first.frames * 2) ==
        (int32_t)first.frames * 2);
  rmk_expect("heard stem", stem, first.live, first.frames);
  for (int i = 0; i < 2; ++i) {
    const uint64_t at = first.muted_at[i] * 2;
    CHECK(lst_peak(first.live, at + 2000, at + 2 * RMK_MUTED) > 0.01f);
  }

  /* The pedals of the take: the same file. */
  char* spec = rmk_spec(&first, 0);
  float* same = rmk_remake(&first, spec);
  CHECK(rmk_same_bytes(stem_path, remade_path));
  free(same);
  free(spec);

  /* Other ones: the file of the take that was played with those. An octaver
   * that ran before the arm starts anew in a render, and is off by a little. */
  uint64_t at = 0;
  CHECK(lst_diff(first.live, other.live, first.frames * 2, &at) > 0.05f);
  spec = rmk_spec(&other, 0);
  float* changed = rmk_remake(&first, spec);
  snprintf(stem_path, sizeof(stem_path), "%s/stems/heard/track0.wav",
           other.dir);
  CHECK(rmk_same_bytes(stem_path, remade_path));
  CHECK(changed != NULL &&
        lst_diff(changed, other.live, first.frames * 2, &at) < 1e-3f);
  free(changed);
  free(spec);

  /* No switch pressed and no setting moved. */
  CHECK(lst_diff(first.live, still.live, first.frames * 2, &at) > 0.05f);
  spec = rmk_spec(&still, 0);
  free(rmk_remake(&first, spec));
  snprintf(stem_path, sizeof(stem_path), "%s/stems/heard/track0.wav",
           still.dir);
  CHECK(rmk_same_bytes(stem_path, remade_path));
  free(spec);

  /* Nothing muted: as the take in which nothing was. */
  CHECK(lst_diff(first.live, open.live, first.frames * 2, &at) > 0.05f);
  spec = rmk_spec(&first, 1);
  float* unmuted = rmk_remake(&first, spec);
  rmk_expect("unmuted", unmuted, open.live, first.frames);
  snprintf(stem_path, sizeof(stem_path), "%s/stems/heard/track0.wav",
           open.dir);
  CHECK(rmk_same_bytes(stem_path, remade_path));
  free(unmuted);
  free(spec);

done:
  free(stem);
  free(first.live);
  free(other.live);
  free(open.live);
  free(still.live);
}

/* What was panned hard to one side is on both in a centred one. */
static void test_a_centred_remake_has_no_pans(void) {
  printf("test_a_centred_remake_has_no_pans\n");
  rmk_take panned = rmk_play("rmk-panned", rmk_first_pedals(), RMK_PANS);
  rmk_take centred = rmk_play("rmk-centred", rmk_first_pedals(), RMK_CENTRED);
  CHECK(panned.frames == centred.frames);
  char* spec = rmk_spec(&panned, 0);
  char* open = spec != NULL ? malloc(strlen(spec) + 32) : NULL;
  CHECK(open != NULL);
  if (open != NULL) {
    sprintf(open, "{\"centred\":true,%s", spec + 1);
    char stem_path[700], remade_path[700];
    snprintf(stem_path, sizeof(stem_path), "%s/stems/heard/track0.wav",
             centred.dir);
    snprintf(remade_path, sizeof(remade_path), "%s/remade.wav", panned.dir);
    free(rmk_remake(&panned, spec));
    CHECK(!rmk_same_bytes(stem_path, remade_path));
    free(rmk_remake(&panned, open));
    CHECK(rmk_same_bytes(stem_path, remade_path));
  }
  free(open);
  free(spec);
  free(panned.live);
  free(centred.live);
}

/* What can be read while it is made, a stop, and requests that fail. */
static void test_a_remake_in_the_making(void) {
  printf("test_a_remake_in_the_making\n");
  rmk_take t = rmk_play("rmk-making", rmk_first_pedals(), RMK_MUTES | RMK_MOVES);
  char* spec = rmk_spec(&t, 0);
  char out[700], part[710];
  snprintf(out, sizeof(out), "%s/remade.wav", t.dir);
  snprintf(part, sizeof(part), "%s.part", out);
  le_engine* e = le_engine_create();
  int32_t done = 0;
  uint64_t frames = 1;
  CHECK(le_perf_remake_poll(e, &done, &frames) == LE_OK);
  CHECK(done == 1 && frames == 0);
  CHECK(le_perf_remake_cancel(e) == LE_OK);

  le_perf_render_hold_for_test(1);
  CHECK(le_perf_remake_begin(e, t.dir, spec, out) == LE_OK);
  for (int i = 0; i < 20000 && !le_perf_render_held_for_test(); ++i) {
    test_sleep_ms(1);
  }
  CHECK(le_perf_render_held_for_test());
  CHECK(le_perf_remake_poll(e, &done, &frames) == LE_OK);
  CHECK(done == 0 && frames == RMK_BLOCK);
  CHECK(!rmk_exists(out));
  static float early[RMK_BLOCK * 2];
  FILE* f = fopen(part, "rb");
  CHECK(f != NULL);
  if (f != NULL) {
    CHECK(fseek(f, 44, SEEK_SET) == 0);
    CHECK(fread(early, 2 * sizeof(float), RMK_BLOCK, f) ==
          RMK_BLOCK);
    fclose(f);
    if (t.live != NULL) {
      rmk_expect("the first frames", early, t.live, RMK_BLOCK);
    }
  }
  CHECK(le_perf_remake_begin(e, t.dir, spec, out) == LE_ERR_ALREADY_RUNNING);
  /* A stop leaves nothing behind. */
  CHECK(le_perf_remake_cancel(e) == LE_OK);
  CHECK(rmk_wait(e, NULL) == LE_ERR_NOT_READY);
  CHECK(!rmk_exists(out) && !rmk_exists(part));
  CHECK(le_perf_remake_poll(e, &done, &frames) == LE_ERR_NOT_READY);
  CHECK(done == 1 && frames == 0);
  le_perf_render_hold_for_test(0);

  /* And so does what cannot be read, over one that could. */
  CHECK(le_perf_remake_begin(e, t.dir, spec, out) == LE_OK);
  CHECK(rmk_wait(e, NULL) == LE_OK && rmk_exists(out));
  static const char* const kWrong[] = {
      "", "{", "[]", "{\"channel\":1}", "{\"channel\":0,\"moves\":[[0,0,0,0]]}",
      "{\"channel\":0,\"moves\":[[0,0,0,0,1,1]]}",
      "{\"channel\":0,\"moves\":[[-1,0,0,0,1]]}",
      "{\"channel\":0,\"moves\":[[0,-2,0,0,1]]}",
      "{\"channel\":0,\"moves\":[[0,8,0,0,1]]}",
      "{\"channel\":0,\"moves\":[[0,0,64,0,1]]}",
      "{\"channel\":0,\"moves\":[[0,0,-1,0,1]]}",
      "{\"channel\":0,\"moves\":[7]}",
      "{\"channel\":0,\"moves\":7}",
      "{\"channel\":0,\"moves\":[[0,0,0,0,5]]}",
      "{\"channel\":0,\"moves\":[[0,0,0,0,-nan]]}",
      "{\"channel\":0.5}",
      "{\"channel\":0,\"lanes\":7}",
      "{\"channel\":0,\"lanes\":[{}]}",
      "{\"channel\":0,\"lanes\":[{\"lane\":8}]}",
      "{\"channel\":0,\"lanes\":[{\"lane\":0},{\"lane\":0},{\"lane\":0},"
      "{\"lane\":0},{\"lane\":0},{\"lane\":0},{\"lane\":0},{\"lane\":0},"
      "{\"lane\":0}]}",
      "{\"channel\":0,\"track\":{\"effects\":7}}",
      "{\"channel\":0,\"track\":{\"effects\":[{}]}}",
      "{\"channel\":0,\"track\":{\"effects\":[{\"type\":999}]}}",
      "{\"channel\":0,\"track\":{\"effects\":[{\"type\":-5}]}}",
      "{\"channel\":0,\"track\":{\"effects\":[{\"type\":3,"
      "\"params\":[5,0.3,0.5]}]}}",
      "{\"channel\":0,\"lanes\":[{\"lane\":0,\"effects\":[{\"type\":3,"
      "\"params\":[-0.1]}]}]}",
      "{\"channel\":0,\"lanes\":[{\"lane\":0,\"effects\":[{\"type\":3,"
      "\"params\":[0,-nan]}]}]}",
  };
  for (size_t i = 0; i < sizeof(kWrong) / sizeof(kWrong[0]); ++i) {
    CHECK(le_perf_remake_begin(e, t.dir, kWrong[i], out) == LE_OK);
    const int32_t result = rmk_wait(e, NULL);
    if (result != LE_ERR_INVALID) printf("    %s: %d\n", kWrong[i], result);
    CHECK(result == LE_ERR_INVALID);
    CHECK(!rmk_exists(out) && !rmk_exists(part));
  }
  /* Brackets without end do not run the worker off its stack. */
  enum { RMK_NESTED = 200000 };
  char* nested = (char*)malloc(RMK_NESTED + 1);
  CHECK(nested != NULL);
  if (nested != NULL) {
    memset(nested, '[', RMK_NESTED);
    nested[RMK_NESTED] = '\0';
    CHECK(le_perf_remake_begin(e, t.dir, nested, out) == LE_OK);
    CHECK(rmk_wait(e, NULL) == LE_ERR_INVALID);
    free(nested);
  }
  char nowhere[720];
  snprintf(nowhere, sizeof(nowhere), "%s/none/remade.wav", t.dir);
  CHECK(le_perf_remake_begin(e, t.dir, spec, nowhere) == LE_OK);
  CHECK(rmk_wait(e, NULL) == LE_ERR_DEVICE);
  snprintf(nowhere, sizeof(nowhere), "%s/none", t.dir);
  CHECK(le_perf_remake_begin(e, nowhere, spec, out) == LE_OK);
  CHECK(rmk_wait(e, NULL) == LE_ERR_INVALID);
  CHECK(le_perf_remake_begin(e, t.dir, NULL, out) == LE_ERR_INVALID);
  CHECK(le_perf_remake_begin(e, t.dir, spec, "") == LE_ERR_INVALID);
  CHECK(le_perf_remake_begin(NULL, t.dir, spec, out) == LE_ERR_INVALID);
  /* An engine goes while its remake runs. */
  CHECK(le_perf_remake_begin(e, t.dir, spec, out) == LE_OK);
  le_engine_destroy(e);
  CHECK(!rmk_exists(part));
  free(spec);
  free(t.live);
}

/* A track that lacks a lane is not as it was heard: it has no heard stem, and
 * the index says that something is missing. */
static void test_lost_lanes_leave_no_heard_stem(void) {
  printf("test_lost_lanes_leave_no_heard_stem\n");
  rmk_take t = rmk_play("rmk-lost", rmk_first_pedals(),
                        RMK_MUTES | RMK_MOVES | RMK_LOST);
  CHECK(t.succeeded == 0);
  char path[700];
  snprintf(path, sizeof(path), "%s/stems/heard/track0.wav", t.dir);
  CHECK(!rmk_exists(path));
  static char index[4096];
  snprintf(path, sizeof(path), "%s/stems/stems.json", t.dir);
  const size_t n = read_file_for_test(path, index, sizeof(index) - 1);
  index[n] = '\0';
  CHECK(strstr(index, "\"tracks\":[]") != NULL);
  /* Its sound is gone from the take: no other render brings it. */
  CHECK(strstr(index, "\"partial\":true,\"final\":true}") != NULL);
  char* spec = rmk_spec(&t, 0);
  snprintf(path, sizeof(path), "%s/remade.wav", t.dir);
  le_engine* e = le_engine_create();
  CHECK(le_perf_remake_begin(e, t.dir, spec, path) == LE_OK);
  CHECK(rmk_wait(e, NULL) == LE_ERR_INVALID);
  CHECK(!rmk_exists(path));
  le_engine_destroy(e);
  free(spec);
  free(t.live);
}

/* A lane that was recorded through its pedals plays that sound, until the spec
 * asks for its clean recording: the pedals in front are other ones then. */
static void test_a_remake_from_the_clean_recording(void) {
  printf("test_a_remake_from_the_clean_recording\n");
  const char* dir = heard_perf_dir("rmk-clean");
  FILE* lf = heard_perf_fixture(dir, 4 * HP_LOOP, "");
  if (lf != NULL) fclose(lf);
  char out[700];
  snprintf(out, sizeof(out), "%s/remade.wav", dir);
  le_engine* e = le_engine_create();
  for (int clean = 0; clean < 2; ++clean) {
    CHECK(le_perf_remake_begin(
              e, dir,
              clean ? "{\"channel\":0,\"lanes\":[{\"lane\":0,\"clean\":true}]}"
                    : "{\"channel\":0,\"lanes\":[{\"lane\":0}]}",
              out) == LE_OK);
    CHECK(rmk_wait(e, NULL) == LE_OK);
    float got[8 * HP_LOOP];
    CHECK(test_read_wav_fixed(out, got, 8 * HP_LOOP) == 8 * HP_LOOP);
    for (int f = 0; f < 4 * HP_LOOP; ++f) {
      CHECK(fabsf(got[2 * f] - (clean ? 0.5f : 0.3f)) < 1e-6f);
      CHECK(fabsf(got[2 * f + 1] - (clean ? 0.5f : 0.1f)) < 1e-6f);
    }
  }
  le_engine_destroy(e);
}

static void run_remake_tests(void) {
  test_a_remake_from_the_clean_recording();
  test_a_remade_track_is_as_if_played_with_its_pedals();
  test_a_centred_remake_has_no_pans();
  test_a_remake_in_the_making();
  test_lost_lanes_leave_no_heard_stem();
}
