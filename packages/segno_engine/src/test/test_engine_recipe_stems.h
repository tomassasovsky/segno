/* SEG-199: a lane chain edited by recipe during a capture is in events.log,
 * so its wet stem renders the chain that was playing. A real capture through
 * the public API of one track with one lane: a chain at the arm, a take, and
 * then every kind of edit the FX page publishes (a setting, an insert, a
 * move, a replacement, a delete, racks and channel choices, switches), with
 * single commands between them. The track is all that reaches the captured
 * master, so the wet stem must equal it, and so must the rendered master,
 * within the 1e-5 the other stem tests hold. The same edits on the track's own
 * chain (SEG-362) are in the log too, and its heard stem equals what played,
 * both sides of it. Included by test_engine_core.c
 * after test_engine_lane_stems.h (its pump, diff and peak). */

#define RST_LEN 4096
#define RST_EDITS 32

typedef struct rst_run {
  le_engine* e;
  int owner;          /* whose chain: LE_FX_OWNER_LANE or _TRACK */
  int sides;          /* the captured master's channels */
  le_fx_recipe chain; /* as last published */
  uint32_t revision;
  uint64_t edit_at[RST_EDITS]; /* the capture frame each edit landed at */
  const char* edit_name[RST_EDITS];
  int edits;
} rst_run;

/* An entry at its kind's defaults, on, centred, at level 1. */
static void rst_set(le_fx_recipe* r, int s, int32_t type, uint64_t instance) {
  r->type[s] = type;
  r->slot_enabled[s] = 1;
  r->input_mode[s] = LE_FX_CHAN_IN_STEREO;
  r->output_mode[s] = LE_FX_CHAN_OUT_STEREO;
  r->placement[s] = 0.0f;
  r->level[s] = 1.0f;
  r->rack[s] = 0;
  r->instance[s] = instance;
  le_fx_defaults(type, r->params[s]);
}

static void rst_copy(le_fx_recipe* r, int to, const le_fx_recipe* from,
                     int at) {
  r->type[to] = from->type[at];
  r->slot_enabled[to] = from->slot_enabled[at];
  r->input_mode[to] = from->input_mode[at];
  r->output_mode[to] = from->output_mode[at];
  r->placement[to] = from->placement[at];
  r->level[to] = from->level[at];
  r->rack[to] = from->rack[at];
  r->instance[to] = from->instance[at];
  memcpy(r->params[to], from->params[at], sizeof(r->params[to]));
}

/* Opens slot [s] for a new entry, or closes it: the entries after it move. */
static void rst_insert(le_fx_recipe* r, int s, int32_t type,
                       uint64_t instance) {
  for (int i = r->count; i > s; --i) rst_copy(r, i, r, i - 1);
  r->count++;
  rst_set(r, s, type, instance);
}

static void rst_delete(le_fx_recipe* r, int s) {
  r->count--;
  for (int i = s; i < r->count; ++i) rst_copy(r, i, r, i + 1);
}

/* Plays on past the edit [name] just posted, an odd number of blocks, so the
 * edits land all over the loop. */
static void rst_play(rst_run* t, const char* name) {
  le_snapshot snap;
  le_engine_get_snapshot(t->e, &snap);
  CHECK(t->edits < RST_EDITS);
  t->edit_at[t->edits] = (uint64_t)snap.perf_frames;
  t->edit_name[t->edits++] = name;
  lst_pump(t->e, NULL, -1, 47 * LST_BLOCK);
}

static void rst_publish(rst_run* t, const char* name) {
  CHECK(le_engine_set_fx_recipe(t->e, t->owner, 0, 0, ++t->revision,
                                &t->chain) == LE_OK);
  rst_play(t, name);
}

/* The single commands that move the same chain. */
static int32_t rst_cmd_enabled(rst_run* t, int s, int on) {
  return t->owner == LE_FX_OWNER_TRACK
             ? le_engine_set_track_fx_enabled(t->e, 0, s, on)
             : le_engine_set_lane_fx_enabled(t->e, 0, 0, s, on);
}

static int32_t rst_cmd_chain(rst_run* t, int on) {
  return t->owner == LE_FX_OWNER_TRACK
             ? le_engine_set_track_fx_chain_enabled(t->e, 0, on)
             : le_engine_set_lane_fx_chain_enabled(t->e, 0, 0, on);
}

static int32_t rst_cmd_param(rst_run* t, int s, int param, float value) {
  return t->owner == LE_FX_OWNER_TRACK
             ? le_engine_set_track_fx_param(t->e, 0, s, param, value)
             : le_engine_set_lane_fx_param(t->e, 0, 0, s, param, value);
}

static int32_t rst_cmd_type(rst_run* t, int s, int32_t type) {
  return t->owner == LE_FX_OWNER_TRACK
             ? le_engine_set_track_fx(t->e, 0, s, type)
             : le_engine_set_lane_fx(t->e, 0, 0, s, type);
}

static int32_t rst_cmd_count(rst_run* t, int count) {
  return t->owner == LE_FX_OWNER_TRACK
             ? le_engine_set_track_fx_count(t->e, 0, count, 0)
             : le_engine_set_lane_fx_count(t->e, 0, 0, count, 0);
}

static void rst_print_effects(FILE* f, const le_fx_recipe* chain) {
  for (int s = 0; s < chain->count; ++s) {
    fprintf(f, "%s{\"type\":%d,\"enabled\":true,\"params\":[", s ? "," : "",
            chain->type[s]);
    for (int p = 0; p < LE_FX_PARAMS; ++p) {
      fprintf(f, "%s%.9g", p ? "," : "", (double)chain->params[s][p]);
    }
    fprintf(f, "]}");
  }
}

/* The arm and disarm snapshots, appended to the drain's performance.json: an
 * empty track whose lane, or Track stage, holds [chain] at the arm. */
static void rst_finalize_manifest(const char* dir, int owner,
                                  const le_fx_recipe* chain,
                                  int32_t take_id) {
  static char json[1024 * 1024];
  char path[700];
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  const size_t n = read_file_for_test(path, json, sizeof(json) - 1);
  CHECK(n > 0);
  json[n] = '\0';
  char* end = strrchr(json, '}');
  FILE* f = end != NULL ? fopen(path, "wb") : NULL;
  CHECK(f != NULL);
  if (f == NULL) return;
  fwrite(json, 1, (size_t)(end - json), f);
  fprintf(f,
          ",\"armSnapshot\":{\"followOutput\":false,\"captureMask\":1,"
          "\"outputEnabledMask\":1,\"latencyOffsetFrames\":0,\"tracks\":["
          "{\"channel\":0,\"state\":\"empty\",\"volume\":1,\"muted\":false,"
          "\"lanes\":[{\"lane\":0,\"lenFrames\":0,\"deferred\":true,"
          "\"volume\":1,\"pan\":0,\"muted\":false,\"outputMask\":3,"
          "\"chainEnabled\":true,\"effects\":[");
  const int own = owner == LE_FX_OWNER_TRACK;
  if (!own) rst_print_effects(f, chain);
  fprintf(f, "]}]}]");
  if (own) {
    fprintf(f, ",\"trackChains\":[{\"channel\":0,\"effects\":[");
    rst_print_effects(f, chain);
    fprintf(f, "]}]");
  }
  fprintf(f,
          "},\"disarmSnapshot\":{\"tracks\":[{\"channel\":0,"
          "\"state\":\"playing\",\"volume\":1,\"muted\":false,\"lanes\":["
          "{\"lane\":0,\"lenFrames\":%d,\"deferred\":false,\"takeId\":%d,"
          "\"pcmRef\":\"track0-lane0.wav\"}]}]}}",
          RST_LEN, take_id);
  CHECK(fclose(f) == 0);
}

/* Where [stem] leaves [live] by [limit] or more, edit by edit. */
static void rst_check(const rst_run* t, const char* what, const float* stem,
                      const float* live, uint64_t frames) {
  const uint64_t sides = (uint64_t)t->sides;
  for (int i = -1; i < t->edits; ++i) {
    const uint64_t from = i < 0 ? 0 : t->edit_at[i] * sides;
    const uint64_t to = (i + 1 < t->edits ? t->edit_at[i + 1] : frames) * sides;
    uint64_t at = 0;
    const float d = lst_diff(stem + from, live + from, to - from, &at);
    if (d >= 1e-5f) {
      printf("    %s, after \"%s\": max diff %.7f, %llu frames in\n", what,
             i < 0 ? "the arm" : t->edit_name[i], (double)d,
             (unsigned long long)(at / sides));
    }
    CHECK(d < 1e-5f);
  }
}

/* A configured engine whose captured master, [sides] channels of it, is the
 * track alone. */
static le_engine* rst_engine(int sides) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, LST_INPUTS, sides, 48000) == LE_OK);
  CHECK(le_engine_set_fx_cache_cap(e, 0) == LE_OK);
  CHECK(le_perf_set_follow_output(e, 0) == LE_OK);
  for (int c = 0; c < LST_INPUTS; ++c) {
    CHECK(le_engine_set_monitor_input_mute(e, c, 1) == LE_OK);
  }
  CHECK(le_engine_set_record_offset(e, 0) == LE_OK);
  CHECK(le_engine_set_rec_dub(e, 0) == LE_OK);
  return e;
}

/* Arms into [dir] and records the take that loops from then on. */
static void rst_arm_and_take(le_engine* e, const char* dir) {
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  lst_pump(e, NULL, -1, 300);
  lst_signal take[LST_INPUTS] = {{5.0 / RST_LEN, 0.25f, 0.0}};
  CHECK(le_engine_record(e, 0) == LE_OK);
  lst_pump(e, take, -1, RST_LEN);
  CHECK(le_engine_record(e, 0) == LE_OK); /* finalize */
  lst_pump(e, take, -1, 480);             /* the seam crossfade */
  lst_pump(e, NULL, -1, 3000);
}

/* Disarms, renders with [armed] as the arm snapshot's chain, and returns the
 * captured master (*frames long, its sides interleaved; the caller frees).
 * Destroys the engine. */
static float* rst_render(rst_run* t, const char* dir,
                         const le_fx_recipe* armed, uint64_t* frames) {
  le_engine* e = t->e;
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.perf_overruns == 0);
  CHECK(atomic_load(&e->a_perf_log_overruns) == 0);
  *frames = (uint64_t)snap.perf_frames;
  char path[700];
  static float lane[RST_LEN];
  CHECK(le_engine_export_track_lane(e, 0, 0, lane, RST_LEN) == RST_LEN);
  snprintf(path, sizeof(path), "%s/track0-lane0.wav", dir);
  test_write_wav_mono(path, lane, RST_LEN, 48000);
  CHECK(le_perf_disarm(e) == LE_OK);
  const size_t samples = (size_t)*frames * (size_t)t->sides;
  float* live = calloc(samples, sizeof(float));
  CHECK(live != NULL);
  snprintf(path, sizeof(path), "%s/master-001.wav", dir);
  FILE* mf = perf_fopen_payload(path);
  CHECK(mf != NULL);
  if (mf != NULL && live != NULL) {
    CHECK(fread(live, sizeof(float), samples, mf) == samples);
  }
  if (mf != NULL) fclose(mf);
  rst_finalize_manifest(dir, t->owner, armed, snap.tracks[0].settled_take_id);
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  int32_t channel = -1, succeeded = 0;
  CHECK(le_perf_render_track_status(e, 0, &channel, &succeeded) == LE_OK);
  CHECK(channel == 0 && succeeded == 1);
  le_engine_destroy(e);
  return live;
}

/* Every kind of edit on [owner]'s chain, against what played. */
static void rst_edit_run(int owner, const char* dir) {
  const int own = owner == LE_FX_OWNER_TRACK;
  rst_run t;
  memset(&t, 0, sizeof(t));
  t.owner = owner;
  t.sides = own ? 2 : 1;
  le_engine* e = t.e = rst_engine(t.sides);

  le_fx_recipe* const r = &t.chain;
  r->enabled = 1;
  r->count = 2;
  rst_set(r, 0, LE_FX_DELAY, 1);
  rst_set(r, 1, LE_FX_DRIVE, 2);
  CHECK(le_engine_set_fx_recipe(e, owner, 0, 0, ++t.revision, r) == LE_OK);
  lst_pump(e, NULL, -1, 2000);
  const le_fx_recipe armed = *r;

  rst_arm_and_take(e, dir);

  /* A setting: both entries stay and the delay's tail sounds on. */
  r->params[0][2] = 0.8f;
  r->params[1][0] = 0.6f;
  rst_publish(&t, "a setting");
  rst_insert(r, 0, LE_FX_FILTER, 3);
  rst_publish(&t, "an insert at the front");
  /* Slots the chain did not have at the arm. */
  rst_insert(r, 3, LE_FX_TREMOLO, 4);
  rst_insert(r, 4, LE_FX_REVERB, 5);
  rst_publish(&t, "two more at the end");
  r->placement[1] = -0.5f;
  r->level[1] = 0.6f;
  r->input_mode[3] = LE_FX_CHAN_IN_LEFT;
  r->output_mode[4] = LE_FX_CHAN_OUT_MONO;
  rst_publish(&t, "channel choices");
  /* The filter and the delay trade places. */
  const le_fx_recipe before = *r;
  rst_copy(r, 0, &before, 1);
  rst_copy(r, 1, &before, 0);
  rst_publish(&t, "a reorder");
  /* The same kind, another entry: it starts clean. */
  rst_set(r, 0, LE_FX_DELAY, 6);
  r->params[0][1] = 0.7f;
  rst_publish(&t, "a replacement of the same kind");
  /* The first two become a rack. */
  r->rack[0] = LE_FX_RACK_FIRST;
  r->rack[1] = LE_FX_RACK_LAST;
  r->level[1] = 0.5f;
  rst_publish(&t, "a rack");
  r->slot_enabled[1] = 0;
  r->slot_enabled[2] = 0;
  rst_publish(&t, "two switched off");
  r->slot_enabled[1] = 1;
  rst_publish(&t, "one switched on");
  r->enabled = 0;
  rst_publish(&t, "the chain off");
  r->enabled = 1;
  rst_publish(&t, "the chain on");
  rst_delete(r, 0);
  r->rack[0] = LE_FX_RACK_FIRST | LE_FX_RACK_LAST;
  rst_publish(&t, "a delete at the front");
  r->count = 1;
  rst_publish(&t, "a delete of the rest");
  /* Into slots the recipes emptied, one of them held off. */
  rst_insert(r, 1, LE_FX_DELAY, 7);
  rst_insert(r, 2, LE_FX_DRIVE, 8);
  r->slot_enabled[2] = 0;
  rst_publish(&t, "two back, one off");
  /* Kinds with more state: the hop clock's and a heap block's. */
  rst_insert(r, 0, LE_FX_OCTAVER, 9);
  r->params[0][0] = 0.75f;
  rst_insert(r, 4, LE_FX_VINYL, 10);
  rst_publish(&t, "an octaver and a vinyl");
  rst_delete(r, 4);
  rst_delete(r, 0);
  rst_publish(&t, "both gone");
  /* A switch pressed in the block the next recipe lands in: the recipe's
   * own switches stand. */
  CHECK(rst_cmd_enabled(&t, 0, 0) == LE_OK);
  CHECK(rst_cmd_chain(&t, 0) == LE_OK);
  rst_publish(&t, "a recipe behind two switches");
  /* Single commands move the same chain. */
  CHECK(rst_cmd_param(&t, 1, 2, 0.9f) == LE_OK);
  rst_play(&t, "a setting by command");
  CHECK(rst_cmd_enabled(&t, 2, 1) == LE_OK);
  rst_play(&t, "a switch by command");
  r->params[1][2] = 0.2f;
  r->slot_enabled[2] = 1;
  rst_publish(&t, "a setting by recipe again");
  /* A Stop ends the echoes of the Pre run where its fade ends, and leaves
   * those of the rest. */
  r->pre_count = 2;
  rst_publish(&t, "a Pre run");
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  rst_play(&t, "a Stop");
  CHECK(le_engine_play(e, 0) == LE_OK);
  rst_play(&t, "a Play");
  if (own) {
    /* A lane that is not heard feeds the track's chain nothing, its own
     * echoes included. */
    CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DELAY) == LE_OK);
    CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
    rst_play(&t, "a pedal on the lane");
    CHECK(le_engine_set_track_solo(e, 1, 1) == LE_OK);
    rst_play(&t, "another track alone");
    CHECK(le_engine_set_track_solo(e, 1, 0) == LE_OK);
    rst_play(&t, "and no more");
    CHECK(le_engine_set_lane_mute(e, 0, 0, 1) == LE_OK);
    rst_play(&t, "a mute");
    CHECK(le_engine_set_lane_mute(e, 0, 0, 0) == LE_OK);
    rst_play(&t, "and no more of it");
    /* The track's own moves: the gain comes after the Pre run. */
    CHECK(le_engine_set_lane_pan(e, 0, 0, -0.4f) == LE_OK);
    rst_play(&t, "a pan");
    CHECK(le_engine_set_track_volume(e, 0, 0.7f) == LE_OK);
    rst_play(&t, "a volume");
  }
  r->pre_count = 0;
  r->count = 0;
  rst_publish(&t, "an empty chain");
  CHECK(rst_cmd_type(&t, 0, LE_FX_FILTER) == LE_OK);
  CHECK(rst_cmd_count(&t, 1) == LE_OK);
  rst_play(&t, "an effect by command");

  uint64_t frames = 0;
  float* live = rst_render(&t, dir, &armed, &frames);
  const size_t samples = (size_t)frames * (size_t)t.sides;
  float* stem = calloc(samples, sizeof(float));
  CHECK(stem != NULL);
  char path[700];
  if (live != NULL && stem != NULL) {
    /* The edits are in what played. */
    const uint64_t sides = (uint64_t)t.sides;
    for (int i = 0; i < t.edits; ++i) {
      if (strcmp(t.edit_name[i], "another track alone") == 0 ||
          strcmp(t.edit_name[i], "a mute") == 0) {
        continue;
      }
      CHECK(lst_peak(live, t.edit_at[i] * sides,
                     (t.edit_at[i] + 2000) * sides) > 0.01f);
    }
    if (own) {
      snprintf(path, sizeof(path), "%s/stems/heard/track0.wav", dir);
      CHECK(test_read_wav_fixed(path, stem, (int32_t)samples) ==
            (int32_t)samples);
      rst_check(&t, "heard stem", stem, live, frames);
      static char index[4096];
      snprintf(path, sizeof(path), "%s/stems/stems.json", dir);
      const size_t n = read_file_for_test(path, index, sizeof(index) - 1);
      index[n] = '\0';
      CHECK(strstr(index, "\"tracks\":[{\"channel\":0,\"heard\":"
                          "\"stems/heard/track0.wav\"}]") != NULL);
      CHECK(strstr(index, "partial") == NULL);
    } else {
      CHECK(test_read_wet_stem(dir, 0, stem, (int32_t)frames) ==
            (int32_t)frames);
      rst_check(&t, "wet stem", stem, live, frames);
      snprintf(path, sizeof(path), "%s/stems/wet/master.wav", dir);
      CHECK(test_read_wav_fixed(path, stem, (int32_t)frames) ==
            (int32_t)frames);
      rst_check(&t, "rendered master", stem, live, frames);
      snprintf(path, sizeof(path), "%s/stems/heard/track0.wav", dir);
      FILE* none = fopen(path, "rb"); /* no Track stage, no heard stem */
      CHECK(none == NULL);
      if (none != NULL) fclose(none);
    }
  }
  free(live);
  free(stem);
}

static void test_lane_recipe_edits_reach_the_stems(void) {
  printf("test_lane_recipe_edits_reach_the_stems\n");
  rst_edit_run(LE_FX_OWNER_LANE, render_test_dir("rst-edits"));
}

static void test_track_chain_edits_reach_the_heard_stem(void) {
  printf("test_track_chain_edits_reach_the_heard_stem\n");
  rst_edit_run(LE_FX_OWNER_TRACK, render_test_dir("rst-track-edits"));
}

/* The arm snapshot is taken before the arm applies: a recipe in between is in
 * neither it nor the log. The chain's first recipe after the arm puts the
 * render right, the slot it left alone included. */
static void rst_stale_run(int owner, const char* dir) {
  rst_run t;
  memset(&t, 0, sizeof(t));
  t.owner = owner;
  t.sides = owner == LE_FX_OWNER_TRACK ? 2 : 1;
  t.e = rst_engine(t.sides);
  le_fx_recipe* const r = &t.chain;
  r->enabled = 1;
  r->count = 2;
  rst_set(r, 0, LE_FX_DRIVE, 1);
  rst_set(r, 1, LE_FX_DRIVE, 2);
  CHECK(le_engine_set_fx_recipe(t.e, owner, 0, 0, ++t.revision, r) == LE_OK);
  lst_pump(t.e, NULL, -1, 2000);
  const le_fx_recipe armed = *r; /* the snapshot */
  rst_set(r, 0, LE_FX_DELAY, 3); /* needs a line of its own */
  r->params[0][0] = 0.02f;
  r->params[0][1] = 0.0f; /* one repeat, so its memory runs out */
  CHECK(le_engine_set_fx_recipe(t.e, owner, 0, 0, ++t.revision, r) == LE_OK);
  lst_pump(t.e, NULL, -1, 2000);
  rst_arm_and_take(t.e, dir);
  r->params[1][0] = 0.8f;
  rst_publish(&t, "a setting of the other slot");
  lst_pump(t.e, NULL, -1, 8000);
  uint64_t frames = 0;
  float* live = rst_render(&t, dir, &armed, &frames);
  const uint64_t samples = frames * (uint64_t)t.sides;
  float* stem = calloc((size_t)samples, sizeof(float));
  CHECK(stem != NULL);
  if (live != NULL && stem != NULL) {
    char path[700];
    snprintf(path, sizeof(path), "%s/stems/%s.wav", dir,
             owner == LE_FX_OWNER_TRACK ? "heard/track0" : "wet/track0-lane0");
    CHECK(test_read_wav_fixed(path, stem, (int32_t)samples) ==
          (int32_t)samples);
    /* Once what the delay held at the edit has run out. */
    const uint64_t from = (t.edit_at[0] + 4000) * (uint64_t)t.sides;
    uint64_t at = 0;
    CHECK(lst_peak(live, from, samples) > 0.01f);
    CHECK(lst_diff(stem + from, live + from, samples - from, &at) < 1e-5f);
  }
  free(live);
  free(stem);
}

static void test_recipe_before_the_arm_reaches_the_stems(void) {
  printf("test_recipe_before_the_arm_reaches_the_stems\n");
  rst_stale_run(LE_FX_OWNER_LANE, render_test_dir("rst-stale"));
  rst_stale_run(LE_FX_OWNER_TRACK, render_test_dir("rst-track-stale"));
}

/* Every lane's chain and the track's at once, full, and every setting off its
 * default: the log drops nothing. */
static void test_lane_recipes_fit_the_log(void) {
  printf("test_lane_recipes_fit_the_log\n");
  const char* dir = render_test_dir("rst-burst");
  le_engine* e = rst_engine(1);
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  static le_fx_recipe r;
  memset(&r, 0, sizeof(r));
  r.enabled = 1;
  r.count = LE_FX_MAX;
  const int width = le_fx_param_width(LE_FX_EQ);
  CHECK(LE_MAX_LANES * LE_FX_MAX * (1 + width) > 4096);
  for (int s = 0; s < LE_FX_MAX; ++s) {
    rst_set(&r, s, LE_FX_EQ, (uint64_t)s + 1);
    for (int k = 0; k < width; ++k) r.params[s][k] = 0.123f;
  }
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 0, l, 1, &r) == LE_OK);
  }
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_TRACK, 0, 0, 1, &r) == LE_OK);
  lst_pump(e, NULL, -1, LST_BLOCK);
  CHECK(atomic_load(&e->a_perf_log_overruns) == 0);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_engine_destroy(e);
}

static void run_recipe_stems_tests(void) {
  test_lane_recipe_edits_reach_the_stems();
  test_track_chain_edits_reach_the_heard_stem();
  test_recipe_before_the_arm_reaches_the_stems();
  test_lane_recipes_fit_the_log();
}
