/* #1741: a take records its input chain's Pre run; the chain's Post entries
 * belong to the lane and run live over the image, so they ring out past a
 * Stop. Included by test_engine_core.c after test_engine_heard_tail.h
 * (shares the heard fixtures). */

/* Input 0's monitor chain through a recipe: a reverb, then a delay, with
 * the first [pre] entries Pre. */
static void heard_post_monitor(le_engine* e, int32_t count, int32_t pre,
                               uint32_t revision) {
  le_fx_recipe r;
  memset(&r, 0, sizeof(r));
  r.count = count;
  r.pre_count = pre;
  r.enabled = 1;
  const int32_t types[2] = {LE_FX_REVERB, LE_FX_DELAY};
  for (int s = 0; s < count; ++s) {
    r.type[s] = types[s];
    r.slot_enabled[s] = 1;
    r.level[s] = 1.0f;
    r.params[s][0] = 0.5f;
    r.params[s][1] = 0.5f;
    r.params[s][2] = 0.5f;
    r.instance[s] = 100u + (uint64_t)s;
  }
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, revision, &r) ==
        LE_OK);
  drain(e);
}

/* A take of [n] frames through input 0's chain, closed into play with the
 * monitor muted after it; returns its live image's left plane. */
static const float* heard_post_take(le_engine* e, int32_t n) {
  le_record_image image = heard_image(51, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  heard_feed(e, 0, n, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 960, 64, NULL);
  float* pl = NULL;
  float* pr = NULL;
  CHECK(le_heard_planes(e, 0, 0, load_i32(&e->tracks[0].lanes[0].a_live), &pl,
                        &pr));
  return pl;
}

/* The lane takes the take's copy of the input chain: a reverb at Pre and a
 * delay at Post. */
static void heard_post_lane_copy(le_engine* e) {
  CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_REVERB) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 0, 0, 1, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 0, 0, 2, 1) == LE_OK);
  drain(e);
}

/* The image holds what the lane does not run live: the input chain's Pre
 * run where the lane carries the Post entries (the same as a take through
 * the reverb alone), and the whole chain where the lane has none (an
 * overdub over a take recorded dry). */
static void test_heard_records_the_pre_run(void) {
  printf("test_heard_records_the_pre_run\n");
  enum { N = 4800, F = 480 };
  le_engine* both = heard_engine(48000);
  heard_post_monitor(both, 2, 1, 1);
  heard_post_lane_copy(both);
  le_engine* bare = heard_engine(48000);
  heard_post_monitor(bare, 2, 1, 1);
  le_engine* pre = heard_engine(48000);
  heard_post_monitor(pre, 1, 1, 1);
  const float* a = heard_post_take(both, N);
  const float* w = heard_post_take(bare, N);
  const float* b = heard_post_take(pre, N);
  CHECK(a != NULL && b != NULL && w != NULL);
  int same = a != NULL && b != NULL;
  int whole = 0;
  double energy = 0.0;
  for (int32_t i = F; same && i < N; ++i) {
    if (a[i] != b[i]) same = 0;
    if (w != NULL && w[i] != b[i]) whole = 1;
    energy += fabs((double)a[i]);
  }
  CHECK(same);
  CHECK(whole);
  CHECK(energy > 1e-2);
  le_engine_destroy(both);
  le_engine_destroy(bare);
  le_engine_destroy(pre);
}

/* The lane's Post delay plays over the image and rings out past a Stop; the
 * same delay at Pre is printed and Stop cuts it, as the take's Pre run is. */
static void test_heard_post_rings_past_stop(void) {
  printf("test_heard_post_rings_past_stop\n");
  enum { N = 9600 };
  for (int post = 0; post < 2; ++post) {
    le_engine* e = heard_engine(48000);
    heard_post_monitor(e, 1, 1, 1);
    /* The take's lane: the reverb (Pre, the image stands for it), then a
     * delay at Post or at Pre. */
    CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_REVERB) == LE_OK);
    CHECK(le_engine_set_lane_fx(e, 0, 0, 1, LE_FX_DELAY) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 1, 0, 0.5f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 1, 1, 0.7f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 1, 2, 0.5f) == LE_OK);
    CHECK(le_engine_set_lane_fx_count(e, 0, 0, 2, post ? 1 : 2) == LE_OK);
    drain(e);
    heard_post_take(e, N);
    heard_silence(e, 2 * N, 64, NULL); /* laps of the image */
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    heard_silence(e, 4800, 64, NULL); /* past the Stop fade */
    static float out[2 * 24000];
    heard_silence(e, 24000, 64, out);
    float peak = 0.0f;
    for (int32_t i = 0; i < 2 * 24000; ++i) peak = fmaxf(peak, fabsf(out[i]));
    if (post) {
      CHECK(peak > 1e-3f);
    } else {
      CHECK(peak == 0.0f);
    }
    le_engine_destroy(e);
  }
}

/* #1713, option A: a take whose Post entries did not fit records them in.
 * The lane's copy of the chain has no Post entry (all of it Pre), so the
 * image is the input chain's whole output: exactly what the monitor played
 * (the device output, while nothing else sounds), delay included. */
static void test_heard_printed_post_records_the_whole_chain(void) {
  printf("test_heard_printed_post_records_the_whole_chain\n");
  enum { N = 4800, F = 480 };
  le_engine* e = heard_engine(48000);
  heard_post_monitor(e, 2, 1, 1);
  CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_REVERB) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 0, 0, 1, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 0, 0, 2, 2) == LE_OK);
  drain(e);
  le_record_image image = heard_image(52, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  static float out[2 * N];
  heard_feed(e, 0, N, 64, out);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_feed(e, N, 2 * F, 64, NULL);
  float* pl = NULL;
  float* pr = NULL;
  CHECK(le_heard_planes(e, 0, 0, load_i32(&e->tracks[0].lanes[0].a_live), &pl,
                        &pr));
  /* The Pre run alone (the reverb): what a lane running the delay live
   * would have recorded. */
  le_engine* pre = heard_engine(48000);
  heard_post_monitor(pre, 1, 1, 1);
  const float* b = heard_post_take(pre, N);
  int same = pl != NULL && pr != NULL;
  int differs = 0;
  for (int32_t i = F; same && i < N; ++i) {
    if (pl[i] != out[2 * i] || pr[i] != out[2 * i + 1]) same = 0;
    if (b != NULL && pl[i] != b[i]) differs = 1;
  }
  CHECK(same);
  CHECK(differs);
  le_lane_snapshot ls;
  le_engine_get_lane(e, 0, 0, &ls);
  CHECK(ls.heard == 1);
  CHECK(ls.source == LE_LANE_SOURCE_HEARD);
  le_engine_destroy(e);
  le_engine_destroy(pre);
}

/* One short reverb at Post: the lane's chain, and input 0's, in the tests
 * below. */
static void heard_post_recipe(le_fx_recipe* r) {
  memset(r, 0, sizeof(*r));
  r->enabled = 1;
  r->count = 1;
  r->type[0] = LE_FX_REVERB;
  r->slot_enabled[0] = 1;
  r->level[0] = 1.0f;
  r->params[0][0] = 0.1f;
  r->params[0][1] = 0.5f;
  r->params[0][2] = 0.5f;
  r->instance[0] = 100u;
}

/* SEG-198: a take cleared and recorded again in one block starts on its own
 * source: what comes ahead of the Post reverb it lands with, the input bit
 * for bit, with nothing of the reverb the take before it recorded. */
static void test_heard_retake_starts_on_its_own_source(void) {
  printf("test_heard_retake_starts_on_its_own_source\n");
  enum { N = 4800 };
  le_engine* e = heard_engine(48000);
  le_fx_recipe r[LE_MAX_LANES];
  memset(r, 0, sizeof(r));
  heard_post_recipe(&r[0]);
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, 1, &r[0]) ==
        LE_OK);
  drain(e);
  le_record_image image = heard_image(51, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  heard_feed(e, 0, N, 64, NULL);
  le_record_image again = heard_image(52, 1);
  again.fx_lane_mask = 1;
  again.lane_fx = r;
  CHECK(le_engine_clear(e, 0) == LE_OK);
  CHECK(le_engine_record_with_image(e, 0, &again) == LE_OK);
  heard_feed(e, 0, N, 64, NULL);
  const float* take = le_heard_plane(
      &e->heard[0][0], 0, load_i32(&e->tracks[0].lanes[0].a_live));
  CHECK(take != NULL);
  int same = take != NULL;
  for (int32_t i = 0; same && i < N; ++i) same = take[i] == heard_signal(i);
  CHECK(same);
  le_engine_destroy(e);
}

/* The tail of a take that ends as its lane's Post reverb goes ([gain] 0) or
 * comes (1), [late] frames before the last write; -1 changes nothing. With
 * [plugin] input 0's reverb is at Pre and a hosted plugin follows it at Post. */
enum { HEARD_FADE_N = 24000 };
static void heard_fading_tail(int gain, int32_t late, int plugin,
                              float* tail) {
  enum { N = HEARD_FADE_N, F = 480 };
  le_fx_recipe post;
  heard_post_recipe(&post);
  le_fx_recipe none = {.enabled = 1};
  le_engine* e = heard_engine(48000 * 4);
  le_fx_recipe input = post;
  if (plugin) {
    input.count = 2;
    input.pre_count = 1;
    input.type[1] = LE_FX_EQ;
    input.slot_enabled[1] = 1;
    input.level[1] = 1.0f;
    input.instance[1] = 101u;
  }
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, 1, &input) ==
        LE_OK);
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 0, 0, 1,
                                gain ? &none : &post) == LE_OK);
  drain(e);
  /* A plugin that is not loaded passes its input on. */
  if (plugin) store_i32(&e->monitors[0].a_fx_type[1], LE_FX_PLUGIN);
  le_record_image image = heard_image(51, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e);
  /* The take goes on through the seam's overlap, F frames past its end. */
  heard_feed(e, 0, N, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_feed(e, N, late > 0 ? F - late : F, 64, NULL);
  if (late > 0) {
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_LANE, 0, 0, 2,
                                  gain ? &post : &none) == LE_OK);
    heard_feed(e, N + F - late, late, 64, NULL);
  }
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, F, 64, NULL);
  static float before[N], after[N], right[N];
  tail_image(e, 0, N, before, right);
  CHECK(tail_settle(e, 0, 4 * N) < 4 * N);
  tail_image(e, 0, N, after, right);
  for (int32_t k = 0; k < N; ++k) {
    tail[k] = after[(F + k) % N] - before[(F + k) % N];
  }
  le_engine_destroy(e);
}

/* SEG-198: a take that ends on its way from one source to the other goes on
 * fading in its tail. The Post reverb's ring-out, all of which a take of the
 * whole chain keeps, comes in, or goes, from where the last write left it;
 * ahead of the reverb nothing rings. */
static void test_heard_tail_goes_on_fading(void) {
  printf("test_heard_tail_goes_on_fading\n");
  enum { LATE = 64, RAMP = 48 * LE_FX_ENABLE_RAMP_MS };
  static float whole[HEARD_FADE_N], tail[HEARD_FADE_N];
  heard_fading_tail(1, -1, 0, whole);
  float peak = 0.0f;
  for (int32_t k = 0; k < RAMP; ++k) peak = fmaxf(peak, fabsf(whole[k]));
  CHECK(peak > 1e-3f);
  for (int gain = 0; gain < 2; ++gain) {
    heard_fading_tail(gain, LATE, 0, tail);
    float off = 0.0f;
    for (int32_t k = 0; k < HEARD_FADE_N; ++k) {
      const float at = fminf(1.0f, (float)(LATE + k + 1) / RAMP);
      off = fmaxf(off, fabsf(tail[k] - whole[k] * (gain ? 1.0f - at : at)));
    }
    printf("  %s: %.1e off, of %.1e\n", gain ? "comes" : "goes", off, peak);
    /* A tail that fades out is cut where it stays under -80 dBFS. */
    CHECK(off < (gain ? 1e-4f : 1e-6f));
  }
  /* A chain with a hosted plugin cannot be rendered, but its Pre run can: a
   * take on its way there keeps the Pre reverb's ring-out. */
  heard_fading_tail(1, LATE, 1, tail);
  float off = 0.0f;
  for (int32_t k = 0; k < HEARD_FADE_N; ++k) {
    off = fmaxf(off, fabsf(tail[k] - whole[k]));
  }
  CHECK(off < 1e-6f);
}

static void run_heard_post_tests(void) {
  test_heard_records_the_pre_run();
  test_heard_post_rings_past_stop();
  test_heard_printed_post_records_the_whole_chain();
  test_heard_retake_starts_on_its_own_source();
  test_heard_tail_goes_on_fading();
}
