/* The Volume pedal (LE_FX_VOLUME, SEG-285): a gain of -12 to 12 dB.
 * Included by test_engine_core.c after the dynamics tests, whose runners it
 * uses. */

/* The setting that reads [db]. */
static float vol_setting(float db) { return (db + 12.0f) / 24.0f; }

/* Each level is what the knob says, on both sides, at every rate; 0 dB
 * passes the sound through to the bit. */
static void test_volume_is_a_plain_gain(void) {
  printf("test_volume_is_a_plain_gain\n");
  enum { N = 512 };
  const int rates[4] = {44100, 48000, 88200, 96000};
  const float levels[5] = {-12.0f, -2.5f, 0.0f, 7.0f, 12.0f};
  for (int r = 0; r < 4; ++r) {
    for (int k = 0; k < 5; ++k) {
      float p[LE_FX_PARAMS] = {vol_setting(levels[k])};
      le_fx_state* fx = dyn_state(LE_FX_VOLUME, rates[r]);
      float in[N], out[N];
      for (int i = 0; i < N; ++i) in[i] = 0.2f * sinf(0.05f * (float)i);
      uint32_t clock = 0;
      dyn_run(fx, LE_FX_VOLUME, p, rates[r], in, out, NULL, N, &clock);
      const float g = powf(10.0f, levels[k] / 20.0f);
      for (int i = 0; i < N; ++i) {
        if (levels[k] == 0.0f) {
          CHECK(out[i] == in[i]);
        } else {
          CHECK(fabsf(out[i] - g * in[i]) < 1e-5f);
        }
      }
      dyn_free(fx);
    }
  }
}

/* A knob turned from one end to the other glides: no sample steps by more
 * than a hundredth of the way, and it is there, to 0.03 dB, within a
 * tenth of a second. */
static void test_volume_glides(void) {
  printf("test_volume_glides\n");
  enum { N = 4800 };
  static float in[N], out[N];
  for (int i = 0; i < N; ++i) in[i] = 0.1f;
  le_fx_state* fx = dyn_state(LE_FX_VOLUME, 48000);
  uint32_t clock = 0;
  float p[LE_FX_PARAMS] = {0.0f};
  dyn_run(fx, LE_FX_VOLUME, p, 48000, in, out, NULL, N, &clock);
  float last = out[N - 1];
  p[0] = 1.0f;
  dyn_run(fx, LE_FX_VOLUME, p, 48000, in, out, NULL, N, &clock);
  const float way = 0.1f * (powf(10.0f, 0.6f) - powf(10.0f, -0.6f));
  float step = 0.0f;
  for (int i = 0; i < N; ++i) {
    step = fmaxf(step, fabsf(out[i] - last));
    last = out[i];
  }
  CHECK(step < 0.01f * way);
  CHECK(fabsf(last - 0.1f * powf(10.0f, 0.6f)) < 1e-3f);
  dyn_free(fx);
}

static void run_volume_tests(void) {
  test_volume_is_a_plain_gain();
  test_volume_glides();
}
