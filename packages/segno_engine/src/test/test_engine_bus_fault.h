/* test_engine_bus_fault.h — the output buses' non-finite guard (SEG-73).
 *
 * A NaN or an infinity that gets into an output's effects stays in their
 * memory for good. A bad sample must play as silence and never reach them;
 * effects that make one themselves must start again at the end of that block;
 * and the snapshot must count both. Bad samples come in through a monitored
 * input, a path that carries whatever the device delivers.
 */

#define BF_BLOCK 64

/* Inputs 0 and 1 monitored on the outputs in mask0 and mask1, at unity. */
static le_engine* bf_engine(int out_ch, uint32_t mask0, uint32_t mask1) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 2, out_ch, 48000) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 0, mask0) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 1, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 1, mask1) == LE_OK);
  return e;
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

/* Whichever effect comes first: some turn a NaN at their input into silence,
 * which would hide one kept by the effect before them. */
static void test_output_bus_recovers_from_a_bad_frame_in_one_block(void) {
  printf("test_output_bus_recovers_from_a_bad_frame_in_one_block\n");
  const float bads[] = {NAN, INFINITY, -INFINITY};
  const int32_t chains[][2] = {{LE_FX_REVERB, LE_FX_FILTER},
                               {LE_FX_FILTER, LE_FX_REVERB},
                               {LE_FX_FILTER, LE_FX_COMPRESSOR}};
  for (int c = 0; c < 3; ++c) {
    for (int b = 0; b < 3; ++b) {
      le_engine* e = bf_engine(4, 0x3, 0xC);
      CHECK(le_engine_set_output_fx(e, 0, 0, chains[c][0]) == LE_OK);
      CHECK(le_engine_set_output_fx(e, 0, 1, chains[c][1]) == LE_OK);
      CHECK(le_engine_set_output_fx_count(e, 0, 2) == LE_OK);
      float out[4 * BF_BLOCK];
      float settled = 0.0f;
      for (int i = 0; i < 1500; ++i) settled = bf_block(e, 4, -1, 0.0f, out);
      CHECK(settled > .01f);
      CHECK(bf_count(e, 0) == 0);

      (void)bf_block(e, 4, 20, bads[b], out);
      for (int f = 0; f < BF_BLOCK; ++f) {
        CHECK(fabsf(out[4 * f + 2] - .25f) < 1e-6f); /* the other pair */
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
}

/* A bus at its defaults: only the bad sample goes, on its own jack, and an
 * infinity no longer makes the limiter duck what follows it. */
static void test_plain_output_bus_drops_only_the_bad_sample(void) {
  printf("test_plain_output_bus_drops_only_the_bad_sample\n");
  const float bads[] = {NAN, INFINITY};
  /* 1 and 3 outputs: a last bus of one channel. */
  for (int out_ch = 1; out_ch <= 4; ++out_ch) {
    for (int b = 0; b < 2; ++b) {
      le_engine* e = bf_engine(out_ch, 0x1, out_ch > 1 ? 0x2 : 0x0);
      float out[4 * BF_BLOCK];
      for (int i = 0; i < 100; ++i) (void)bf_block(e, out_ch, -1, 0.0f, out);
      (void)bf_block(e, out_ch, 20, bads[b], out);
      for (int f = 0; f < BF_BLOCK; ++f) {
        CHECK(fabsf(out[out_ch * f] - (f == 20 ? 0.0f : .25f)) < 1e-6f);
        if (out_ch > 1) CHECK(fabsf(out[out_ch * f + 1] - .25f) < 1e-6f);
      }
      CHECK(bf_count(e, 0) == 1);
      le_engine_destroy(e);
    }
  }
}

/* An effect that goes bad by itself: the filter's memory is broken by hand,
 * once and then in every block of a second. With a reverb after it, which
 * reads a NaN as silence; and right after a bad input sample, whose wait must
 * not hold the reset back. */
static void test_output_bus_resets_an_effect_that_breaks(void) {
  printf("test_output_bus_resets_an_effect_that_breaks\n");
  for (int count = 1; count <= 2; ++count) {
    le_engine* e = bf_engine(4, 0x3, 0xC);
    CHECK(le_engine_set_output_fx(e, 0, 0, LE_FX_FILTER) == LE_OK);
    CHECK(le_engine_set_output_fx(e, 0, 1, LE_FX_REVERB) == LE_OK);
    CHECK(le_engine_set_output_fx_count(e, 0, count) == LE_OK);
    float* const memory = e->outputs[0].fx.fx.svf_ic1[0];
    float out[4 * BF_BLOCK];
    float settled = 0.0f;
    for (int i = 0; i < 1500; ++i) settled = bf_block(e, 4, -1, 0.0f, out);
    CHECK(settled > .01f);

    (void)bf_block(e, 4, 20, NAN, out);
    CHECK(bf_count(e, 0) == 1);
    memory[0] = NAN;
    const float peak = bf_block(e, 4, -1, 0.0f, out);
    if (count == 1) CHECK(peak == 0.0f);
    CHECK(bf_count(e, 0) == 2);
    CHECK(isfinite(memory[0]));
    float after = 0.0f;
    for (int i = 0; i < 1500; ++i) after = bf_block(e, 4, -1, 0.0f, out);
    CHECK(fabsf(after - settled) < 1e-3f);
    CHECK(bf_count(e, 0) == 2);

    const int blocks = 48000 / BF_BLOCK;
    for (int i = 0; i < blocks; ++i) {
      memory[0] = NAN;
      (void)bf_block(e, 4, -1, 0.0f, out);
      CHECK(fabsf(out[2] - .25f) < 1e-6f);
    }
    const uint32_t resets = bf_count(e, 0) - 2;
    CHECK(resets >= 9 && resets <= 10);
    for (int i = 0; i < 48000 / 10 / BF_BLOCK + 2; ++i) {
      (void)bf_block(e, 4, -1, 0.0f, out);
    }
    CHECK(isfinite(memory[0])); /* reset again within the wait */
    for (int i = 0; i < 1500; ++i) after = bf_block(e, 4, -1, 0.0f, out);
    CHECK(fabsf(after - settled) < 1e-3f);
    le_engine_destroy(e);
  }
}
