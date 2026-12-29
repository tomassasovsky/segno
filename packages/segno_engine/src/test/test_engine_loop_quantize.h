/* Quantize in the engine (SEG-306): the cache worker renders a take with its
 * notes moved onto the beat, and the callback swaps to it. The fixture is one
 * 4/4 bar at 120 BPM with four hits early or late by up to 20 ms, so a lap of
 * the output says what sounds: the take, or what engine_quantize.h makes of
 * it. */

#define LQ_SR 48000
#define LQ_LEN (4 * 24000)

static float lq_take[2][LQ_LEN];

/* What sounds with [note] at [percent], lane by lane. */
static void lq_want(const float* const* in, int lanes, int32_t note,
                    float amount, int cyclic, float* const* out) {
  static le_quantize_hit hits[256];
  static le_quantize_move moves[258];
  const le_quantize_grid g = {LQ_LEN, LQ_SR, 4.0, 4, 4, note, amount, cyclic};
  int32_t n =
      le_quantize_find_hits(in, lanes, LQ_LEN, LQ_SR, cyclic, hits, 256);
  CHECK(n >= 4);
  n = le_quantize_plan_moves(&g, hits, n, moves, 258);
  CHECK(n > 0);
  CHECK(le_quantize_render(in, lanes, LQ_LEN, LQ_SR, cyclic, moves, n, out) ==
        LE_QUANTIZE_OK);
}

static void lq_fill(void) {
  static const int32_t at[] = {900, 24000 - 800, 48000 + 700, 72000 + 960};
  memset(lq_take, 0, sizeof(lq_take));
  for (int i = 0; i < 4; ++i) {
    qz_hit(lq_take[0], LQ_LEN, at[i], 0.4f);
    qz_hit(lq_take[1], LQ_LEN, at[i] + 200, 0.2f);
  }
}

/* Commits the takes to a bar at 120 BPM and plays track 0 for a lap, so the
 * Play's fade-in (#1400) is over. */
static void lq_play(le_engine* e) {
  static float lap[LQ_LEN];
  CHECK(le_engine_commit_session(e, LQ_LEN, 4) == LE_OK);
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  rev_process(e, lap, LQ_LEN, 512);
}

static le_engine* lq_engine(int tracks) {
  lq_fill();
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, LQ_SR, 1, 1, 2 * LQ_LEN) == LE_OK);
  for (int t = 0; t < tracks; ++t) {
    CHECK(le_engine_import_track(e, t, lq_take[0], LQ_LEN) == LE_OK);
  }
  lq_play(e);
  return e;
}

static void lq_set(le_engine* e, int ch, int note, int amount) {
  float out[64];
  uint64_t id = 0;
  CHECK(le_engine_set_loop_quantize(e, ch, note, amount, &id) == LE_OK && id);
  rev_process(e, out, 64, 64);
  fade_result(e, id, LE_OK);
}

static int32_t lq_state(le_engine* e, int ch) {
  le_track_snapshot s;
  le_engine_get_track(e, ch, &s);
  return s.loop_quantize_state;
}

/* Plays until track ch's state is [want]; 0 if it never is. */
static int lq_until(le_engine* e, int ch, int32_t want) {
  float out[256];
  le_lane_cache_info info;
  for (int k = 0; k < 4000; ++k) {
    if (lq_state(e, ch) == want) return 1;
    le_engine_get_transpose_cache(e, ch, &info);
    test_sleep_ms(1);
    rev_process(e, out, 256, 256);
  }
  return 0;
}

/* Whether the next whole lap sounds [want] (past any swap window). */
static int lq_sounds(le_engine* e, const float* want) {
  static float lap[LQ_LEN];
  rev_process(e, lap, 1024, 64);
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  const int32_t at = s.master_position_frames;
  rev_process(e, lap, LQ_LEN, 256);
  int bad = 0;
  for (int32_t k = 0; k < LQ_LEN; ++k) {
    bad += fabsf(lap[k] - want[(at + k) % LQ_LEN]) > 1e-6f;
  }
  return bad == 0;
}

/* The take plays until its corrected copy is ready, a change of the setting
 * keeps the copy before until the next, and Off is the take again. */
static void test_loop_quantize_corrects_a_take(void) {
  printf("test_loop_quantize_corrects_a_take\n");
  static float full[LQ_LEN], half[LQ_LEN];
  le_engine* e = lq_engine(1);
  const float* in[1] = {lq_take[0]};
  float* out[1] = {full};
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 1, out);
  out[0] = half;
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 0.5f, 1, out);
  CHECK(lq_sounds(e, lq_take[0]) && lq_state(e, 0) == LE_LOOP_QUANTIZE_AS_PLAYED);
  lq_set(e, -1, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_PREPARING);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(lq_sounds(e, full));
  /* The new amount is not rendered while nothing polls the cache. */
  lq_set(e, -1, LE_QUANTIZE_QUARTER, 50);
  CHECK(e->tracks[0].src_ent[0] != NULL &&
        le_loop_quant_percent(e->tracks[0].src_ent[0]->quant.set) == 100);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_PREPARING);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(lq_sounds(e, half));
  /* Back to the setting before: its copy is still there. */
  lq_set(e, -1, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  CHECK(lq_sounds(e, full));
  lq_set(e, -1, LE_QUANTIZE_OFF, 100);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_AS_PLAYED);
  CHECK(lq_sounds(e, lq_take[0]));
  le_lane_cache_info info;
  le_engine_get_transpose_cache(e, 0, &info);
  CHECK(info.renders == 2);
  le_engine_destroy(e);
}

/* The setting's receipts, a track's own against the default, the as-played
 * switch, and the modes with no shared beat. */
static void test_loop_quantize_settings(void) {
  printf("test_loop_quantize_settings\n");
  static float full[LQ_LEN];
  float block[64];
  le_engine* e = lq_engine(2);
  CHECK(le_engine_set_lane_volume(e, 1, 0, 0.0f) == LE_OK);
  const float* in[1] = {lq_take[0]};
  float* out[1] = {full};
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 1, out);
  uint64_t id = 7;
  CHECK(le_engine_set_loop_quantize(e, -1, -1, 100, &id) == LE_ERR_INVALID);
  CHECK(id == 0);
  CHECK(le_engine_set_loop_quantize(e, 0, 6, 100, &id) == LE_ERR_INVALID);
  CHECK(le_engine_set_loop_quantize(e, 0, 1, 101, &id) == LE_ERR_INVALID);
  CHECK(le_engine_set_loop_quantize(e, 0, 1, -1, &id) == LE_ERR_INVALID);
  CHECK(le_engine_set_loop_quantize(e, LE_MAX_TRACKS, 1, 0, &id) ==
        LE_ERR_INVALID);
  lq_set(e, -1, LE_QUANTIZE_QUARTER, 100);
  lq_set(e, 1, LE_QUANTIZE_OFF, 30);
  le_track_snapshot t;
  le_snapshot s;
  le_engine_get_track(e, 0, &t);
  CHECK(t.loop_quantize == -1 && t.loop_quantize_amount == 100);
  le_engine_get_track(e, 1, &t);
  CHECK(t.loop_quantize == LE_QUANTIZE_OFF && t.loop_quantize_amount == 30);
  le_engine_get_snapshot(e, &s);
  CHECK(s.loop_quantize == LE_QUANTIZE_QUARTER && s.loop_quantize_amount == 100 &&
        s.loop_quantize_bypass == 0);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(lq_state(e, 1) == LE_LOOP_QUANTIZE_AS_PLAYED);
  CHECK(le_engine_set_loop_quantize_bypass(e, 1, &id) == LE_OK);
  rev_process(e, block, 64, 64);
  fade_result(e, id, LE_OK);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_AS_PLAYED);
  CHECK(lq_sounds(e, lq_take[0]));
  CHECK(le_engine_set_loop_quantize_bypass(e, 0, &id) == LE_OK);
  rev_process(e, block, 64, 64);
  fade_result(e, id, LE_OK);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  CHECK(lq_sounds(e, full));
  /* Free and Song have no shared beat, nor has a loop without a grid. */
  store_i32(&e->a_looper_mode, LE_LOOPER_MODE_FREE);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_AS_PLAYED);
  store_i32(&e->a_looper_mode, LE_LOOPER_MODE_SONG);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_AS_PLAYED);
  store_i32(&e->a_looper_mode, LE_LOOPER_MODE_BAND);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  store_i32(&e->a_loop_beats, 0);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_AS_PLAYED);
  le_engine_destroy(e);
}

/* Every lane gets the moves found in all of them together. */
static void test_loop_quantize_moves_lanes_together(void) {
  printf("test_loop_quantize_moves_lanes_together\n");
  static float a[LQ_LEN], b[LQ_LEN], sum[LQ_LEN];
  lq_fill();
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, LQ_SR, 1, 1, 2 * LQ_LEN) == LE_OK);
  CHECK(le_engine_import_track_lane(e, 0, 0, lq_take[0], LQ_LEN) == LE_OK);
  CHECK(le_engine_import_track_lane(e, 0, 1, lq_take[1], LQ_LEN) == LE_OK);
  lq_play(e);
  const float* in[2] = {lq_take[0], lq_take[1]};
  float* out[2] = {a, b};
  lq_want(in, 2, LE_QUANTIZE_EIGHTH, 1.0f, 1, out);
  for (int i = 0; i < LQ_LEN; ++i) sum[i] = a[i] + b[i];
  lq_set(e, 0, LE_QUANTIZE_EIGHTH, 100);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(lq_sounds(e, sum));
  le_engine_destroy(e);
}

/* A transposed track's notes move first and are pitched after. */
static void test_loop_quantize_with_transpose(void) {
  printf("test_loop_quantize_with_transpose\n");
  static float moved[LQ_LEN], want[LQ_LEN];
  float block[64];
  le_engine* e = lq_engine(1);
  const float* in[1] = {lq_take[0]};
  float* out[1] = {moved};
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 1, out);
  CHECK(le_stretch_render_loop(moved, LQ_LEN, LQ_LEN, LQ_SR, 3.0f,
                               8000.0f / LQ_SR, 1, LE_CACHE_SOURCE_SEED,
                               LQ_SR * LE_CACHE_SOURCE_FOLD_MS / 1000,
                               want) == LE_STRETCH_OK);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  const uint64_t id = tp_install(e, 0, 3);
  rev_process(e, block, 64, 64);
  fade_result(e, id, LE_OK);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(tp_effective(e, 0) == 3);
  CHECK(lq_sounds(e, want));
  le_engine_destroy(e);
}

/* A print is of the take as played, so none plays while the notes move. */
static void test_loop_quantize_holds_back_prints(void) {
  printf("test_loop_quantize_holds_back_prints\n");
  static float out[2 * LQ_LEN];
  le_engine* e = lq_engine(1);
  CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 1) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DRIVE) == LE_OK);
  le_lane_cache_info print;
  rev_process(e, out, 64, 64);
  le_engine_get_lane_cache(e, 0, 0, &print);
  rev_process(e, out, CACHE_SETTLE, 64);
  CHECK(cache_wait_state(e, 0, 0, LE_CACHE_CACHED, 3000));
  rev_process(e, out, 2 * LQ_LEN - CACHE_SETTLE, 64);
  CHECK(cache_engaged(e, 0, 0) == 1);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  int ever = 0;
  for (int k = 0; k < 3 * LQ_LEN / 512; ++k) {
    le_engine_get_lane_cache(e, 0, 0, &print);
    ever |= print.engaged;
    test_sleep_ms(1);
    rev_process(e, out, 512, 64);
  }
  CHECK(!ever && lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  /* Off again: after a complete lap as played, the print takes over. */
  lq_set(e, 0, LE_QUANTIZE_OFF, 100);
  CHECK(cache_engaged(e, 0, 0) == 0);
  rev_process(e, out, 2 * LQ_LEN, 64);
  CHECK(cache_engaged(e, 0, 0) == 1);
  le_engine_destroy(e);
}

/* An overdub that starts on a sounding note fades from the corrected copy to
 * the take, and a length edit leaves no pitch shift behind. */
static void test_loop_quantize_drops_its_copy(void) {
  printf("test_loop_quantize_drops_its_copy\n");
  static float full[LQ_LEN], lap[LQ_LEN];
  float out[64];
  le_engine* e = lq_engine(1);
  const float* in[1] = {lq_take[0]};
  float* want[1] = {full};
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 1, want);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  /* The frame of a block start in the second half of the lap where the two
   * are farthest apart. */
  int32_t at = LQ_LEN / 2;
  for (int32_t k = at; k < LQ_LEN; k += 64) {
    if (fabsf(full[k] - lq_take[0][k]) > fabsf(full[at] - lq_take[0][at])) {
      at = k;
    }
  }
  CHECK(fabsf(full[at] - lq_take[0][at]) > 0.1f);
  le_snapshot s;
  rev_process(e, lap, 1024, 64);
  le_engine_get_snapshot(e, &s);
  rev_process(e, lap, (at - s.master_position_frames + LQ_LEN) % LQ_LEN, 64);
  CHECK(le_engine_record(e, 0) == LE_OK);
  rev_process(e, out, 64, 64);
  CHECK(e->tracks[0].src_ent[0] == NULL);
  CHECK(fabsf(out[0] - full[at]) < 0.02f);
  CHECK(le_engine_record(e, 0) == LE_OK);
  settle_layers(e);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(len_edit(e, 0, LE_LENGTH_FIRST_HALF) == LE_OK);
  le_track_snapshot t;
  le_engine_get_track(e, 0, &t);
  CHECK(t.pitch_effective_cents == 0);
  le_engine_destroy(e);
}

/* An overdub is heard with the loop as played, and the loop it leaves is
 * corrected again; Undo has the copy of the loop before. */
static void test_loop_quantize_after_an_overdub(void) {
  printf("test_loop_quantize_after_an_overdub\n");
  static float full[LQ_LEN];
  float out[64];
  le_engine* e = lq_engine(1);
  const float* in[1] = {lq_take[0]};
  float* want[1] = {full};
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 1, want);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int k = 0; k < 64; ++k) process_const(e, 0.05f, 64, out);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_PREPARING);
  CHECK(e->tracks[0].src_ent[0] == NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  settle_layers(e);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(!lq_sounds(e, full));
  CHECK(le_engine_undo(e, 0) == LE_OK);
  rev_process(e, out, 64, 64);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  CHECK(lq_sounds(e, full));
  le_engine_destroy(e);
}

/* A retime moves no line: the take is corrected on the grid it was recorded
 * on, then stretched to the new span. */
static void test_loop_quantize_across_a_retime(void) {
  printf("test_loop_quantize_across_a_retime\n");
  float out[64];
  le_engine* e = lq_engine(1);
  const uint64_t id = tf_follow(e, -1, 1);
  rev_process(e, out, 64, 64);
  fade_result(e, id, LE_OK);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(le_engine_set_tempo(e, 100.0f) == LE_OK);
  rev_process(e, out, 64, 64);
  /* The bridge plays the corrected copy until the stretched one lands. */
  CHECK(e->bridges[0].on && e->tracks[0].src_ent[0] != NULL);
  CHECK(e->tracks[0].src_ent[0]->out_len == LQ_LEN);
  for (int k = 0; k < 4000 && e->bridges[0].on; ++k) {
    le_lane_cache_info info;
    le_engine_get_transpose_cache(e, 0, &info);
    test_sleep_ms(1);
    rev_process(e, out, 64, 64);
  }
  const le_wet_entry* src = e->tracks[0].src_ent[0];
  CHECK(!e->bridges[0].on && src != NULL);
  CHECK(src->out_len == LQ_LEN * 6 / 5 && src->quant.span == LQ_LEN);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  le_engine_destroy(e);
}

/* A tempo change right after a change of setting: the bridge plays on from the
 * copy the track sounds, so a transposed one never drops its pitch. */
static void test_loop_quantize_retime_keeps_the_pitch(void) {
  printf("test_loop_quantize_retime_keeps_the_pitch\n");
  float out[64];
  le_engine* e = lq_engine(1);
  uint64_t id = tf_follow(e, -1, 1);
  rev_process(e, out, 64, 64);
  fade_result(e, id, LE_OK);
  id = tp_install(e, 0, 3);
  rev_process(e, out, 64, 64);
  fade_result(e, id, LE_OK);
  le_lane_cache_info info;
  for (int k = 0; k < 4000 && tp_effective(e, 0) != 3; ++k) {
    le_engine_get_transpose_cache(e, 0, &info);
    test_sleep_ms(1);
    rev_process(e, out, 64, 64);
  }
  CHECK(tp_effective(e, 0) == 3);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  CHECK(tp_effective(e, 0) == 3);
  CHECK(le_engine_set_tempo(e, 100.0f) == LE_OK);
  int dropped = 0;
  for (int k = 0; k < 4000 && lq_state(e, 0) != LE_LOOP_QUANTIZE_CORRECTED;
       ++k) {
    rev_process(e, out, 64, 64);
    dropped += tp_effective(e, 0) != 3;
    le_engine_get_transpose_cache(e, 0, &info);
    test_sleep_ms(1);
  }
  CHECK(dropped == 0 && lq_state(e, 0) == LE_LOOP_QUANTIZE_CORRECTED);
  le_engine_destroy(e);
}

/* The recorded effects move with the take: over an empty chain both of the
 * image's sides are the take, so all three planes stay the same. And a track
 * that plays once is corrected as one, its end not joined to its start. */
static void test_loop_quantize_image_and_once(void) {
  printf("test_loop_quantize_image_and_once\n");
  static float want[LQ_LEN];
  float out[64];
  lq_fill();
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, LQ_SR, 1, 1, 2 * LQ_LEN) == LE_OK);
  CHECK(le_engine_import_layer(e, 0, 0, 0, lq_take[0], LQ_LEN) == LE_OK);
  int32_t lens[1] = {LQ_LEN};
  CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, lens, 1) ==
        LE_OK);
  lq_play(e);
  CHECK(le_engine_heard_attach(e, 0, 0) == LE_OK);
  rev_process(e, out, 64, 64);
  le_engine_drain_events(e);
  CHECK(le_heard_has(e, 0, 0, load_i32(&e->tracks[0].lanes[0].a_live)));
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  const float* in[1] = {lq_take[0]};
  float* to[1] = {want};
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 1, to);
  const le_wet_entry* src = e->tracks[0].src_ent[0];
  CHECK(src != NULL && src->planes == 3 && src->quant.once == 0);
  for (int p = 0; p < 3 && src != NULL && src->planes == 3; ++p) {
    int bad = 0;
    for (int i = 0; i < LQ_LEN; ++i) {
      bad += fabsf(src->pcm[p * LQ_LEN + i] - want[i]) > 1e-6f;
    }
    CHECK(bad == 0);
  }
  CHECK(le_engine_set_one_shot(e, 0, 1) == LE_OK);
  rev_process(e, out, 64, 64);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_PREPARING);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  lq_want(in, 1, LE_QUANTIZE_QUARTER, 1.0f, 0, to);
  src = e->tracks[0].src_ent[0];
  CHECK(src != NULL && src->quant.once == 1 &&
        memcmp(src->pcm, want, sizeof(want)) == 0);
  le_engine_destroy(e);
}

/* The places of track ch's notes in lq_note, in frames; -1 while unknown. */
static int32_t lq_note[8][2];
static int32_t lq_notes(le_engine* e, int ch) {
  float at[16], out[256];
  le_lane_cache_info info;
  for (int k = 0; k < 4000; ++k) {
    const int32_t n = le_engine_read_loop_notes(e, ch, at, 8);
    for (int i = 0; i < n && i < 8; ++i) {
      for (int j = 0; j < 2; ++j) {
        lq_note[i][j] = (int32_t)lround(at[2 * i + j] * (double)LQ_LEN);
      }
    }
    if (n >= 0) return n;
    CHECK(n == LE_ERR_NOT_READY);
    le_engine_get_transpose_cache(e, ch, &info);
    test_sleep_ms(1);
    rev_process(e, out, 256, 256);
  }
  return -1;
}

/* The marks: where each note was played, and where the copy that sounds has
 * it. A change of setting moves them once its copy sounds, an Undo or a new
 * layer has its own, and a track nobody asks about is not looked at. */
static void test_loop_quantize_notes(void) {
  printf("test_loop_quantize_notes\n");
  static const int32_t at[] = {900, 24000 - 800, 48000 + 700, 72000 + 960};
  float out[64];
  le_engine* e = lq_engine(2);
  CHECK(le_engine_read_loop_notes(e, 8, out, 8) == LE_ERR_INVALID);
  CHECK(le_engine_read_loop_notes(e, 0, NULL, 8) == LE_ERR_INVALID);
  CHECK(le_engine_read_loop_notes(e, 0, out, 8) == LE_ERR_NOT_READY);
  CHECK(lq_notes(e, 0) == 4);
  for (int i = 0; i < 4; ++i) {
    CHECK(abs(lq_note[i][0] - at[i]) <= 96);
    CHECK(lq_note[i][1] == lq_note[i][0]);
  }
  CHECK(le_engine_read_loop_notes(e, 0, NULL, 0) == 4);
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 100);
  CHECK(lq_notes(e, 0) == 4 && lq_note[0][1] == lq_note[0][0]);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(lq_notes(e, 0) == 4);
  for (int i = 0; i < 4; ++i) {
    const int32_t off = lq_note[i][1] - i * 24000;
    CHECK(abs(off) <= 1 || abs(off - LQ_LEN) <= 1);
    CHECK(abs(lq_note[i][0] - at[i]) <= 96);
  }
  /* The copy before still sounds, so its places stand. */
  lq_set(e, 0, LE_QUANTIZE_QUARTER, 50);
  CHECK(lq_state(e, 0) == LE_LOOP_QUANTIZE_PREPARING);
  CHECK(lq_notes(e, 0) == 4 && abs(lq_note[1][1] - 24000) <= 1);
  CHECK(lq_until(e, 0, LE_LOOP_QUANTIZE_CORRECTED));
  CHECK(lq_notes(e, 0) == 4 && abs(lq_note[1][1] - 23600) <= 96);
  uint64_t id = 0;
  CHECK(le_engine_set_loop_quantize_bypass(e, 1, &id) == LE_OK && id);
  rev_process(e, out, 64, 64);
  CHECK(lq_notes(e, 0) == 4 && lq_note[1][1] == lq_note[1][0]);
  /* A cache full of copies nobody plays makes room to look: a loop played
   * once is looked at again. */
  const int64_t full = le_engine_fx_cache_used_bytes(e);
  CHECK(full > 0 && le_engine_set_fx_cache_cap(e, full) == LE_OK);
  CHECK(le_engine_set_one_shot(e, 0, 1) == LE_OK);
  rev_process(e, out, 64, 64);
  CHECK(le_engine_read_loop_notes(e, 0, out, 8) == LE_ERR_NOT_READY);
  CHECK(lq_notes(e, 0) == 4);
  CHECK(le_engine_fx_cache_used_bytes(e) < full);
  CHECK(le_engine_set_one_shot(e, 0, 0) == LE_OK);
  CHECK(le_engine_set_fx_cache_cap(e, 64 << 20) == LE_OK);
  /* Its own notes after a layer, and the ones before after an Undo. The layer
   * starts at the top, so its hit falls between two of the take's. */
  static float hit[LQ_LEN], lap[LQ_LEN];
  memset(hit, 0, sizeof(hit));
  qz_hit(hit, LQ_LEN, 12000, 0.4f);
  le_snapshot now;
  le_engine_get_snapshot(e, &now);
  if (now.master_position_frames > 0) {
    rev_process(e, lap, LQ_LEN - now.master_position_frames, 64);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int32_t k = 0; k < LQ_LEN / 4; k += 64) { /* inside one lap: one layer */
    le_engine_process(e, lap + k, hit + k, 64);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  settle_layers(e);
  CHECK(lq_notes(e, 0) == 5);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  rev_process(e, out, 64, 64);
  CHECK(lq_notes(e, 0) == 4);
  CHECK(le_engine_read_loop_notes(e, 1, out, 8) == LE_ERR_NOT_READY);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  rev_process(e, out, 64, 64);
  CHECK(le_engine_read_loop_notes(e, 0, out, 8) == LE_ERR_NOT_READY);
  le_engine_destroy(e);
}

static void run_loop_quantize_tests(void) {
  test_loop_quantize_notes();
  test_loop_quantize_corrects_a_take();
  test_loop_quantize_settings();
  test_loop_quantize_moves_lanes_together();
  test_loop_quantize_with_transpose();
  test_loop_quantize_holds_back_prints();
  test_loop_quantize_drops_its_copy();
  test_loop_quantize_after_an_overdub();
  test_loop_quantize_across_a_retime();
  test_loop_quantize_retime_keeps_the_pitch();
  test_loop_quantize_image_and_once();
}
