/* test_engine_bus_fault.h — the output buses' non-finite guard (SEG-73).
 *
 * A NaN or an infinity that reaches an output's effects stays in their memory
 * for good. The bad frame must play as silence, the effects must start again
 * at the end of that block, and the snapshot must count the recovery. The bad
 * samples come in through a monitored input, a path that carries whatever the
 * device delivers.
 */

#define BF_BLOCK 64

/* Inputs 0 and 1 monitored on output pairs 0 and 1 (outputs 0-1, 2-3), at
 * unity, with `out_ch` device outputs. */
static le_engine* bf_engine(int out_ch) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 2, out_ch, 48000) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 0, 0x3) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 1, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 1, 0xC) == LE_OK);
  return e;
}

/* The room reverb into the filter on bus 0. */
static void bf_effects(le_engine* e) {
  CHECK(le_engine_set_output_fx(e, 0, 0, LE_FX_REVERB) == LE_OK);
  CHECK(le_engine_set_output_fx(e, 0, 1, LE_FX_FILTER) == LE_OK);
  CHECK(le_engine_set_output_fx_count(e, 0, 2) == LE_OK);
}

/* One block of a .25 level on both inputs, with [bad] on input 0 at frame
 * [at] (-1: none). Checks that every output is finite and returns the peak
 * on output 0. */
static float bf_block(le_engine* e, int out_ch, int at, float bad, float* out) {
  float in[2 * BF_BLOCK];
  for (int i = 0; i < 2 * BF_BLOCK; ++i) in[i] = .25f;
  if (at >= 0) in[2 * at] = bad;
  le_engine_process(e, out, in, BF_BLOCK);
  float peak = 0.0f;
  int bad_out = 0;
  for (int i = 0; i < out_ch * BF_BLOCK; ++i) {
    if (!isfinite(out[i])) bad_out++;
    if (i % out_ch == 0 && fabsf(out[i]) > peak) peak = fabsf(out[i]);
  }
  CHECK(bad_out == 0);
  return peak;
}

static uint32_t bf_count(le_engine* e, int bus) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  return s.output_fault_count[bus];
}

static void test_output_bus_recovers_from_a_bad_frame_in_one_block(void) {
  printf("test_output_bus_recovers_from_a_bad_frame_in_one_block\n");
  const float bads[] = {NAN, INFINITY, -INFINITY};
  for (int b = 0; b < 3; ++b) {
    le_engine* e = bf_engine(4);
    bf_effects(e);
    float out[4 * BF_BLOCK];
    float settled = 0.0f;
    for (int i = 0; i < 1500; ++i) settled = bf_block(e, 4, -1, 0.0f, out);
    CHECK(settled > .01f);
    CHECK(bf_count(e, 0) == 0);

    const int at = 20;
    (void)bf_block(e, 4, at, bads[b], out);
    CHECK(out[4 * (at - 1)] != 0.0f);
    CHECK(out[4 * at] == 0.0f && out[4 * at + 1] == 0.0f);
    for (int f = 0; f < BF_BLOCK; ++f) {
      CHECK(fabsf(out[4 * f + 2] - .25f) < 1e-6f); /* the other pair plays on */
    }
    CHECK(bf_count(e, 0) == 1);
    CHECK(bf_count(e, 1) == 0);

    /* The very next block sounds, and in time settles where it was. */
    CHECK(bf_block(e, 4, -1, 0.0f, out) > .001f);
    float after = 0.0f;
    for (int i = 0; i < 1500; ++i) after = bf_block(e, 4, -1, 0.0f, out);
    CHECK(fabsf(after - settled) < 1e-3f);
    CHECK(bf_count(e, 0) == 1);
    le_engine_destroy(e);
  }
}

/* A bus at its defaults has nothing to reset: only the bad frame goes, and an
 * infinity no longer makes the limiter duck what follows it. */
static void test_plain_output_bus_drops_only_the_bad_frame(void) {
  printf("test_plain_output_bus_drops_only_the_bad_frame\n");
  const float bads[] = {NAN, INFINITY};
  /* 1 output: a last bus of one channel. */
  for (int out_ch = 1; out_ch <= 4; ++out_ch) {
    for (int b = 0; b < 2; ++b) {
      le_engine* e = bf_engine(out_ch);
      float out[4 * BF_BLOCK];
      for (int i = 0; i < 100; ++i) (void)bf_block(e, out_ch, -1, 0.0f, out);
      (void)bf_block(e, out_ch, 20, bads[b], out);
      for (int f = 0; f < BF_BLOCK; ++f) {
        CHECK(fabsf(out[out_ch * f] - (f == 20 ? 0.0f : .25f)) < 1e-6f);
      }
      CHECK(bf_count(e, 0) == 1);
      le_engine_destroy(e);
    }
  }
}

/* A source that never stops sending NaN: silence, a bounded number of resets,
 * and sound again soon after it stops. */
static void test_output_bus_bounds_resets_under_a_constant_fault(void) {
  printf("test_output_bus_bounds_resets_under_a_constant_fault\n");
  le_engine* e = bf_engine(4);
  bf_effects(e);
  float out[4 * BF_BLOCK];
  for (int i = 0; i < 100; ++i) (void)bf_block(e, 4, -1, 0.0f, out);
  const int blocks = 48000 / BF_BLOCK; /* one second */
  for (int i = 0; i < blocks; ++i) {
    (void)bf_block(e, 4, 0, NAN, out);
    CHECK(fabsf(out[2] - .25f) < 1e-6f);
  }
  const uint32_t resets = bf_count(e, 0);
  CHECK(resets >= 9 && resets <= 10);
  float peak = 0.0f;
  int block = 0;
  while (peak < .001f && block < blocks) {
    peak = bf_block(e, 4, -1, 0.0f, out);
    block++;
  }
  CHECK(block * BF_BLOCK <= 48000 / 10 + 2 * BF_BLOCK);
  CHECK(bf_count(e, 0) <= resets + 1);
  le_engine_destroy(e);
}
