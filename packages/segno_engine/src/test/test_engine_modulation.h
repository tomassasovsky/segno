/* The Mod kind (SEG-124): the Looper X firmware's VintageChorus,
 * VintagePhaser, VintageFlanger and VintageTremolo, ported. Each mode is
 * checked against a render of the offline port (looperx-rig fxwave/mod),
 * which matches the pedal's captures; the tables are
 * test_engine_mod_ref.inc. Included by test_engine_core.c after the Amp+Cab
 * tests; reuses the dynamics tests' helpers (dyn_state, dyn_run,
 * dyn_free). */

#define MOD_SR 48000
#define MOD_CHORUS 0.0f
#define MOD_PHASER (1.0f / 3.0f)
#define MOD_FLANGER (2.0f / 3.0f)
#define MOD_TREMOLO 1.0f

#include "test_engine_mod_ref.inc"

/* Runs [n] samples of [in] through the Mod at [p] and [sr], left output to
 * [out]. */
static void mod_run_at(const float* p, int sr, const float* in, float* out,
                       int n) {
  le_fx_state* fx = dyn_state(LE_FX_MOD, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_MOD, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
}

static void mod_run(const float* p, const float* in, float* out, int n) {
  mod_run_at(p, MOD_SR, in, out, n);
}

/* A uniform sample in [-1, 1) (xorshift32). */
static float mod_noise(uint32_t* s) {
  *s ^= *s << 13;
  *s ^= *s >> 17;
  *s ^= *s << 5;
  return (float)(int32_t)*s * (1.0f / 2147483648.0f);
}

static void mod_params(float* p, float rate, float depth, float mix,
                       float mode) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  p[0] = rate;
  p[1] = depth;
  p[2] = mix;
  p[3] = mode;
}

/* The reference renders' stimulus at [sr]: a 440 Hz sine at 0.2 and noise
 * at 0.05 (gen_ref.c builds the same at 48 kHz). */
static void mod_ref_input(float* x, int n, int sr) {
  uint32_t s = 7u;
  for (int i = 0; i < n; ++i) {
    x[i] = 0.2f * sinf(2.0f * 3.14159265f * 440.0f * (float)i / (float)sr) +
           0.05f * mod_noise(&s);
  }
}

/* ---- Each mode against the firmware ---- */

/* Each mode at its reference settings renders what the offline port
 * renders, to -90 dB or better (the port is the same arithmetic, so the
 * only difference is the platform's sinf in the stimulus). */
static void test_mod_matches_the_firmware(void) {
  printf("test_mod_matches_the_firmware\n");
  const char* names[4] = {"chorus", "phaser", "flanger", "tremolo"};
  const int n = MOD_SR;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  mod_ref_input(x, n, MOD_SR);
  for (int m = 0; m < 4; ++m) {
    float p[LE_FX_PARAMS];
    const float* v = MOD_REF_SETTINGS[m];
    mod_params(p, v[0], v[1], v[2], (float)m / 3.0f);
    mod_run(p, x, y, n);
    double e = 0.0, r = 0.0;
    for (int k = 0; k < MOD_REF_N; ++k) {
      const double d = (double)y[MOD_REF_FROM + k * MOD_REF_STEP] - MOD_REF[m][k];
      e += d * d;
      r += (double)MOD_REF[m][k] * MOD_REF[m][k];
    }
    const double db = 10.0 * log10(e / r + 1e-30);
    printf("  %s %.1f dB\n", names[m], db);
    CHECK(db <= -90.0);
  }
  free(x);
  free(y);
}

/* At 44.1 and 96 kHz each mode at the reference settings is finite and as
 * loud as at 48 kHz (within 1 dB; the firmware works its coefficients out
 * from the rate), and at Mix 0 (the Tremolo at Depth 0) passes the input
 * on the same frame: no latency at any rate. */
static void test_mod_holds_level_at_every_rate(void) {
  printf("test_mod_holds_level_at_every_rate\n");
  const int rates[3] = {44100, 48000, 96000};
  double rms[4][3];
  for (int r = 0; r < 3; ++r) {
    const int sr = rates[r], n = sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    mod_ref_input(x, n, sr);
    for (int m = 0; m < 4; ++m) {
      float p[LE_FX_PARAMS];
      const float* v = MOD_REF_SETTINGS[m];
      mod_params(p, v[0], v[1], v[2], (float)m / 3.0f);
      mod_run_at(p, sr, x, y, n);
      double a = 0.0;
      int finite = 1;
      for (int i = sr / 10; i < n; ++i) {
        finite &= isfinite(y[i]) != 0;
        a += (double)y[i] * y[i];
      }
      CHECK(finite);
      rms[m][r] = 10.0 * log10(a / (double)(n - sr / 10));
      /* Mix 0, or the Tremolo at Depth 0: the input, on its own frame (the
       * phaser adds 1e-8 to its input before the dry gain, as the
       * firmware does). */
      if (m == 3) {
        p[1] = 0.0f;
      } else {
        p[2] = 0.0f;
      }
      mod_run_at(p, sr, x, y, n);
      float worst = 0.0f;
      for (int i = 0; i < n; ++i) {
        const float d = fabsf(y[i] - x[i]);
        if (d > worst) worst = d;
      }
      CHECK(worst <= 1e-7f);
    }
    free(x);
    free(y);
  }
  for (int m = 0; m < 4; ++m) {
    printf("  mode %d: %.2f / %.2f / %.2f dB\n", m, rms[m][0], rms[m][1],
           rms[m][2]);
    CHECK(fabs(rms[m][0] - rms[m][1]) < 1.0);
    CHECK(fabs(rms[m][2] - rms[m][1]) < 1.0);
  }
}

/* A setting moved while the Mod runs glides as the firmware's does: a
 * Depth change on the chorus, or a Mix change on the phaser and the
 * flanger, never steps the output further than the sine itself moves. */
static void test_mod_settings_glide(void) {
  printf("test_mod_settings_glide\n");
  const int n = MOD_SR;
  const float modes[3] = {MOD_CHORUS, MOD_PHASER, MOD_FLANGER};
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_MOD};
  for (int m = 0; m < 3; ++m) {
    le_fx_state* fx = dyn_state(LE_FX_MOD, MOD_SR);
    fx->clocked = 1;
    float p[LE_FX_PARAMS];
    mod_params(p, 0.3f, 0.2f, 0.2f, modes[m]);
    float prev = 0.0f, max_step = 0.0f;
    for (int i = 0; i < n; ++i) {
      if (i == n / 2) {
        p[1] = 1.0f;
        p[2] = 1.0f;
      }
      memcpy(params[0], p, sizeof(p));
      fx->clock = (uint32_t)i;
      const float x =
          0.2f * sinf(2.0f * (float)M_PI * 200.0f * (float)i / MOD_SR);
      float l = x, r = x;
      fx_apply_chain(fx, MOD_SR, MOD_SR, &l, &r, 1, types, params, NULL);
      CHECK(isfinite(l));
      if (i > n / 4) {
        const float step = fabsf(l - prev);
        if (step > max_step) max_step = step;
      }
      prev = l;
    }
    dyn_free(fx);
    printf("  mode %d: largest step %.4f\n", m, max_step);
    CHECK(max_step < 0.012f); /* the 200 Hz sine's own: 0.0052 */
  }
}

/* ---- Every mode ---- */

/* A mode change crossfades: through a 900 Hz sine at 0.2, no sample steps
 * further than 0.06 (the sine's own largest step is 0.024; the same changes
 * made at once step 0.12). */
static void test_mod_change_crossfades(void) {
  printf("test_mod_change_crossfades\n");
  const int n = MOD_SR;
  le_fx_state* fx = dyn_state(LE_FX_MOD, MOD_SR);
  fx->clocked = 1;
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  float p[LE_FX_PARAMS];
  mod_params(p, 0.5f, 1.0f, 1.0f, MOD_CHORUS);
  const int32_t types[1] = {LE_FX_MOD};
  float prev = 0.0f;
  float max_step = 0.0f;
  const float modes[5] = {MOD_CHORUS, MOD_FLANGER, MOD_PHASER, MOD_TREMOLO,
                          MOD_CHORUS};
  for (int i = 0; i < n; ++i) {
    p[3] = modes[i / (n / 5)];
    memcpy(params[0], p, sizeof(p));
    fx->clock = (uint32_t)i;
    const float x = 0.2f * sinf(2.0f * (float)M_PI * 900.0f * (float)i / MOD_SR);
    float l = x, r = x;
    fx_apply_chain(fx, MOD_SR, MOD_SR, &l, &r, 1, types, params, NULL);
    CHECK(isfinite(l) && isfinite(r));
    if (i > 0) {
      const float step = fabsf(l - prev);
      if (step > max_step) max_step = step;
    }
    prev = l;
  }
  dyn_free(fx);
  printf("  largest step %.3f\n", max_step);
  CHECK(max_step < 0.06f);
}

/* A change picked during a fade lands once it ends: from the chorus to the
 * phaser, then to the tremolo 100 frames into that fade. On a steady
 * input the phaser holds level, so only the tremolo's off part reaches
 * silence. */
static void test_mod_change_during_a_fade_lands(void) {
  printf("test_mod_change_during_a_fade_lands\n");
  const int n = MOD_SR;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) in[i] = 0.5f;
  le_fx_state* fx = dyn_state(LE_FX_MOD, MOD_SR);
  fx->clocked = 1;
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  float p[LE_FX_PARAMS];
  mod_params(p, 0.5f, 1.0f, 0.5f, MOD_CHORUS);
  const int32_t types[1] = {LE_FX_MOD};
  float least = 1.0f;
  for (int i = 0; i < n; ++i) {
    if (i == 1000) p[3] = MOD_PHASER;
    if (i == 1100) p[3] = MOD_TREMOLO;
    memcpy(params[0], p, sizeof(p));
    fx->clock = (uint32_t)i;
    float l = in[i], r = in[i];
    fx_apply_chain(fx, MOD_SR, MOD_SR, &l, &r, 1, types, params, NULL);
    if (i > n / 3 && fabsf(l) < least) least = fabsf(l);
  }
  dyn_free(fx);
  free(in);
  printf("  quietest %.4f\n", least);
  CHECK(least < 0.01f);
}

/* A lane holding the Mod prints where nothing in it moves: at Mix 0 % the
 * chorus, phaser and flanger are the identity (the phaser to its 1e-8
 * bias), and so is the tremolo at Depth 0 % (its Mix does nothing). At
 * Depth 0 % the phaser is a fixed filter, its output the same whatever the
 * LFO's phase, even after a Depth that swept has glided down to 0 %; the
 * chorus and the flanger are not (the chorus's LFO also sets its voice's
 * level, and the flanger still sweeps 0.1 ms). */
static void test_mod_free_running_rule(void) {
  printf("test_mod_free_running_rule\n");
  /* The chain runs as the callback runs it, denormals flushed; without this
   * the two impulse responses below differ in their denormal tails when no
   * earlier test has left the thread flushing (a shard, #1771). */
  le_flush_denormals();
  float p[LE_FX_PARAMS];
  const float modes[3] = {MOD_CHORUS, MOD_PHASER, MOD_FLANGER};
  for (int m = 0; m < 3; ++m) {
    mod_params(p, 0.5f, 0.5f, 0.5f, modes[m]);
    CHECK(le_fx_entry_free_running(LE_FX_MOD, p, MOD_SR));
    p[1] = 0.0f;
    CHECK(le_fx_entry_free_running(LE_FX_MOD, p, MOD_SR) ==
          (modes[m] != MOD_PHASER));
    p[1] = 0.5f;
    p[2] = 0.0f;
    CHECK(!le_fx_entry_free_running(LE_FX_MOD, p, MOD_SR));
  }
  mod_params(p, 0.5f, 0.5f, 0.0f, MOD_TREMOLO);
  CHECK(le_fx_entry_free_running(LE_FX_MOD, p, MOD_SR));
  p[1] = 0.0f;
  p[2] = 1.0f;
  CHECK(!le_fx_entry_free_running(LE_FX_MOD, p, MOD_SR));
  /* Still, each is the identity: a steady sine comes back unchanged. */
  const int n = MOD_SR / 4;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) x[i] = 0.3f * sinf(0.05f * (float)i);
  for (int m = 0; m < 3; ++m) {
    mod_params(p, 0.5f, 0.5f, 0.0f, modes[m]);
    mod_run(p, x, y, n);
    for (int i = 0; i < n; ++i) {
      if (modes[m] == MOD_PHASER) {
        CHECK(fabsf(y[i] - x[i]) <= 1e-7f);
      } else {
        CHECK(y[i] == x[i]);
      }
    }
  }
  mod_params(p, 0.5f, 0.0f, 1.0f, MOD_TREMOLO);
  mod_run(p, x, y, n);
  for (int i = 0; i < n; ++i) CHECK(y[i] == x[i]);
  free(x);
  free(y);
  /* The phaser's Depth swept at 60 %, then 0 %: a second on, two impulse
   * responses 0.37 s apart (no whole number of LFO periods) are the
   * same. */
  const int len = 20000, gap = MOD_SR * 37 / 100;
  const int total = 2 * MOD_SR + gap + len;
  float* in = (float*)calloc((size_t)total, sizeof(float));
  float* out = (float*)malloc(sizeof(float) * (size_t)total);
  const int at1 = 2 * MOD_SR, at2 = at1 + gap;
  in[at1] = 1.0f;
  in[at2] = 1.0f;
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_MOD};
  le_fx_state* fx = dyn_state(LE_FX_MOD, MOD_SR);
  fx->clocked = 1;
  mod_params(p, 0.5f, 0.6f, 0.5f, MOD_PHASER);
  for (int i = 0; i < total; ++i) {
    if (i == MOD_SR / 4) p[1] = 0.0f;
    memcpy(params[0], p, sizeof(p));
    fx->clock = (uint32_t)i;
    float l = in[i], r = in[i];
    fx_apply_chain(fx, MOD_SR, MOD_SR, &l, &r, 1, types, params, NULL);
    out[i] = l;
  }
  dyn_free(fx);
  int same = 1;
  for (int i = 0; i < gap && i < len; ++i) {
    if (out[at1 + i] != out[at2 + i]) same = 0;
  }
  CHECK(same);
  free(in);
  free(out);
}

/* Every mode runs at 44.1, 96, 192 and 384 kHz at its extremes without a
 * non-finite sample or a runaway (above 192 kHz the lines stop growing;
 * ASan checks the taps stay on them). */
static void test_mod_runs_at_every_rate(void) {
  printf("test_mod_runs_at_every_rate\n");
  const int rates[4] = {44100, 96000, 192000, 384000};
  for (int r = 0; r < 4; ++r) {
    for (int m = 0; m < 4; ++m) {
      const int n = rates[r] / 2;
      le_fx_state* fx = dyn_state(LE_FX_MOD, rates[r]);
      float p[LE_FX_PARAMS];
      mod_params(p, 1.0f, 1.0f, 1.0f, (float)m / 3.0f);
      float* x = (float*)malloc(sizeof(float) * (size_t)n);
      float* y = (float*)malloc(sizeof(float) * (size_t)n);
      uint32_t s = 99u;
      for (int i = 0; i < n; ++i) x[i] = 0.5f * mod_noise(&s);
      uint32_t clock = 0;
      dyn_run(fx, LE_FX_MOD, p, rates[r], x, y, NULL, n, &clock);
      float peak = 0.0f;
      for (int i = 0; i < n; ++i) {
        CHECK(isfinite(y[i]));
        if (fabsf(y[i]) > peak) peak = fabsf(y[i]);
      }
      CHECK(peak < 4.0f);
      dyn_free(fx);
      free(x);
      free(y);
    }
  }
}

static void run_modulation_tests(void) {
  test_mod_matches_the_firmware();
  test_mod_holds_level_at_every_rate();
  test_mod_settings_glide();
  test_mod_change_crossfades();
  test_mod_change_during_a_fade_lands();
  test_mod_free_running_rule();
  test_mod_runs_at_every_rate();
}
