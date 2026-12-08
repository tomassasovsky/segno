/* Smart Tune and the Whammy (SEG-132), sample for sample the Looper X's.
 * Each is checked against reference renders generated at 48 kHz
 * (test_engine_pitch_ref.inc). The stimulus calls no libm
 * function, so every platform renders the same bits and the match is
 * exact. Included by test_engine_core.c after the Mod tests; reuses the
 * dynamics tests' helpers (dyn_state, dyn_run, dyn_free). */

#include "engine_fx_lx_tune.h"
#include "engine_fx_lx_whammy.h"
#include "test_engine_pitch_ref.inc"

#define PITCH_SR 48000

/* A uniform sample in [-1, 1) (xorshift32). */
static float pitch_noise(uint32_t* s) {
  *s ^= *s << 13;
  *s ^= *s >> 17;
  *s ^= *s << 5;
  return (float)(int32_t)*s * (1.0f / 2147483648.0f);
}

/* The reference renders' stimulus at [sr] (the renders used the same at
 * 48 kHz): 0.1 s of silence, then a saw at 207 Hz (311 Hz from 0.8 s) with
 * a 5 Hz triangle vibrato of +-2 %, at 0.3, and noise at 0.01. No
 * multiply and add is fused into one rounding, as in the reference build;
 * the pragma covers only this function. */
#if defined(__GNUC__) && !defined(__clang__)
__attribute__((optimize("fp-contract=off")))
#endif
static void pitch_ref_input(float* x, int n, int sr) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
  uint32_t s = 7u;
  float ph = 0.0f, lp = 0.0f;
  for (int i = 0; i < n; ++i) {
    lp += 5.0f / (float)sr;
    if (lp >= 1.0f) lp -= 1.0f;
    const float tri = lp < 0.5f ? 4.0f * lp - 1.0f : 3.0f - 4.0f * lp;
    const float f = (i < 4 * sr / 5 ? 207.0f : 311.0f) * (1.0f + 0.02f * tri);
    ph += f / (float)sr;
    if (ph >= 1.0f) ph -= 1.0f;
    const float v = 0.3f * (2.0f * ph - 1.0f) + 0.01f * pitch_noise(&s);
    x[i] = i < sr / 10 ? 0.0f : v;
  }
}

static void pitch_tune_params(float* p, const float* v) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  for (int k = 0; k < 4; ++k) p[k] = v[k];
}

static void pitch_whammy_params(float* p, const float* v) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  p[0] = v[0];
  p[1] = v[1];
}

/* [n] frames of [in], on both sides, through a fresh slot of [type] at
 * [p] and [sr]: the left output to [l], the right to [r]. */
static void pitch_run(int32_t type, const float* p, int sr, const float* in,
                      float* l, float* r, int n) {
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, l, r, n, &clock);
  dyn_free(fx);
}

/* The stored frames of [y] against reference row [ref]: how many differ,
 * and the error's level, dB under the reference's. */
static int pitch_ref_misses(const float* y, const float* ref, double* db) {
  double e = 0.0, a = 0.0;
  int miss = 0;
  for (int k = 0; k < PITCH_REF_N; ++k) {
    const float v = y[PITCH_REF_FROM + k * PITCH_REF_STEP];
    const double d = (double)v - (double)ref[k];
    miss += v != ref[k];
    e += d * d;
    a += (double)ref[k] * ref[k];
  }
  *db = 10.0 * log10(e / a + 1e-30);
  return miss;
}

/* ---- Against the reference ---- */

/* Each setting renders what the reference renders, to the bit, on both
 * sides. The first setting is Smart Tune's defaults: Speed at 32 ms, the
 * Looper X's, C Major, 440 Hz. */
static void test_smart_tune_matches_the_reference(void) {
  printf("test_smart_tune_matches_the_reference\n");
  float d[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_SMART_TUNE, d);
  for (int k = 0; k < 4; ++k) CHECK(d[k] == PITCH_REF_TUNE[0][k]);
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int m = 0; m < 3; ++m) {
    float p[LE_FX_PARAMS];
    pitch_tune_params(p, PITCH_REF_TUNE[m]);
    pitch_run(LE_FX_SMART_TUNE, p, PITCH_SR, x, l, r, n);
    double db;
    const int miss = pitch_ref_misses(l, PITCH_REF_TUNE_OUT[m], &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
    CHECK(memcmp(l, r, sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  free(l);
  free(r);
}

/* Each setting renders what the reference renders, to the bit, each side
 * its own voice. The last is below the pedal's 20 %, where the pitch
 * stays. */
static void test_whammy_matches_the_reference(void) {
  printf("test_whammy_matches_the_reference\n");
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int m = 0; m < 4; ++m) {
    float p[LE_FX_PARAMS];
    pitch_whammy_params(p, PITCH_REF_WHAMMY[m]);
    pitch_run(LE_FX_WHAMMY, p, PITCH_SR, x, l, r, n);
    double db;
    const int miss = pitch_ref_misses(l, PITCH_REF_WHAMMY_OUT[m], &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
    CHECK(memcmp(l, r, sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  free(l);
  free(r);
}

/* At 44.1, 96 and 192 kHz each kind is finite and as loud as at 48 kHz
 * (within 1.5 dB): each works its buffers and filters out from the
 * rate. */
static void test_pitch_kinds_run_at_every_rate(void) {
  printf("test_pitch_kinds_run_at_every_rate\n");
  const int rates[4] = {48000, 44100, 96000, 192000};
  const int32_t types[2] = {LE_FX_SMART_TUNE, LE_FX_WHAMMY};
  for (int t = 0; t < 2; ++t) {
    double at48 = 0.0;
    for (int k = 0; k < 4; ++k) {
      const int sr = rates[k], n = sr + sr / 2;
      float* x = (float*)malloc(sizeof(float) * (size_t)n);
      float* y = (float*)malloc(sizeof(float) * (size_t)n);
      pitch_ref_input(x, n, sr);
      float p[LE_FX_PARAMS];
      if (types[t] == LE_FX_SMART_TUNE) {
        pitch_tune_params(p, PITCH_REF_TUNE[0]);
      } else {
        pitch_whammy_params(p, PITCH_REF_WHAMMY[0]);
      }
      pitch_run(types[t], p, sr, x, y, NULL, n);
      double a = 0.0;
      int finite = 1;
      for (int i = sr / 2; i < n; ++i) {
        finite &= isfinite(y[i]) != 0;
        a += (double)y[i] * y[i];
      }
      CHECK(finite);
      const double db = 10.0 * log10(a / (double)(n - sr / 2) + 1e-30);
      printf("  %s at %d: %.2f dB\n", t ? "whammy" : "smart tune", sr, db);
      if (k == 0) at48 = db;
      CHECK(db > -30.0);
      CHECK(fabs(db - at48) < 1.5);
      free(x);
      free(y);
    }
  }
}

/* ---- Off and on ---- */

/* [n] frames of [in] through slot 0 of [fx] as [type] at [p] and [sr],
 * switched off for frames [off, on): the left output to [y]. */
static void pitch_run_off_on(le_fx_state* fx, int32_t type, const float* p,
                             int sr, const float* in, float* y, int n,
                             int off, int on) {
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  memcpy(params[0], p, sizeof(float) * LE_FX_PARAMS);
  const int32_t types[1] = {type};
  fx->clocked = 1;
  for (int i = 0; i < n; ++i) {
    fx->clock = (uint32_t)i;
    const int32_t enabled[1] = {i < off || i >= on};
    float l = in[i];
    float r = in[i];
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, enabled);
    y[i] = l;
  }
}

/* How many frames a slot switched off keeps running its kind: the
 * crossfade out, LE_FX_ENABLE_RAMP_MS, step by step as the chain takes
 * it. */
static int pitch_fade_frames(int sr) {
  const float step = 1000.0f / ((float)LE_FX_ENABLE_RAMP_MS * (float)sr);
  float mix = 1.0f;
  int k = 0;
  while (mix > 0.0f) {
    mix -= step;
    if (mix < 0.0f) mix = 0.0f;
    ++k;
  }
  return k;
}

/* The first frame a slot of [type] switched on at frame [on] plays its
 * kernel alone: the warm-up over its latency, then the crossfade in. */
static int pitch_faded_in(int32_t type, int on) {
  return on + le_fx_added_latency(NULL, 0, type, PITCH_SR) +
         pitch_fade_frames(PITCH_SR);
}

/* Switched off and on, Smart Tune goes on from what the Looper X keeps
 * (le_lx_tune_reset): once faded in, the output is the kernel's run with
 * that reset at the switch, to the bit. */
static void test_smart_tune_keeps_its_state_through_off_and_on(void) {
  printf("test_smart_tune_keeps_its_state_through_off_and_on\n");
  const int n = PITCH_REF_LEN, off = 36000, on = 40800;
  const int ran = off + pitch_fade_frames(PITCH_SR);
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float* z = (float*)malloc(sizeof(float) * (size_t)n);
  float* w = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  float p[LE_FX_PARAMS];
  pitch_tune_params(p, PITCH_REF_TUNE[0]);
  le_fx_state* fx = dyn_state(LE_FX_SMART_TUNE, PITCH_SR);
  pitch_run_off_on(fx, LE_FX_SMART_TUNE, p, PITCH_SR, x, y, n, off, on);
  dyn_free(fx);
  /* The kernel alone: run to the end of the fade out, reset, then on from
   * the switch. */
  static le_lx_tune kept;
  const float v[LE_LX_TUNE_PARAMS] = {p[0], 0.25f, 0.5f, p[1], p[2], p[3]};
  memcpy(z, x, sizeof(float) * (size_t)n);
  memcpy(w, x, sizeof(float) * (size_t)n);
  le_lx_tune_prepare(&kept, (float)PITCH_SR, v);
  for (int i = 0; i < ran; ++i) le_lx_tune_process(&kept, &z[i], &w[i], 1);
  le_lx_tune_reset(&kept);
  memcpy(w, x, sizeof(float) * (size_t)n);
  for (int i = on; i < n; ++i) le_lx_tune_process(&kept, &z[i], &w[i], 1);
  int miss = 0;
  for (int i = pitch_faded_in(LE_FX_SMART_TUNE, on); i < n; ++i) {
    miss += y[i] != z[i];
  }
  printf("  after the switch: %d frames off the kept run\n", miss);
  CHECK(miss == 0);
  free(x);
  free(y);
  free(z);
  free(w);
}

/* Switched off and on, the Whammy starts afresh, as on the Looper X: once
 * faded in, the output is a fresh kernel's from the switch. */
static void test_whammy_starts_afresh_after_off_and_on(void) {
  printf("test_whammy_starts_afresh_after_off_and_on\n");
  const int n = PITCH_REF_LEN, off = 36000, on = 40800;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float* z = (float*)malloc(sizeof(float) * (size_t)n);
  float* w = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  float p[LE_FX_PARAMS];
  pitch_whammy_params(p, PITCH_REF_WHAMMY[0]);
  le_fx_state* fx = dyn_state(LE_FX_WHAMMY, PITCH_SR);
  pitch_run_off_on(fx, LE_FX_WHAMMY, p, PITCH_SR, x, y, n, off, on);
  dyn_free(fx);
  static le_lx_whammy fresh;
  le_lx_whammy_prepare(&fresh, (float)PITCH_SR, 12.0f, p[0]);
  memcpy(z, x, sizeof(float) * (size_t)n);
  memcpy(w, x, sizeof(float) * (size_t)n);
  for (int i = on; i < n; ++i) le_lx_whammy_process(&fresh, &z[i], &w[i], 1);
  int miss = 0;
  for (int i = pitch_faded_in(LE_FX_WHAMMY, on); i < n; ++i) {
    miss += y[i] != z[i];
  }
  CHECK(miss == 0);
  free(x);
  free(y);
  free(z);
  free(w);
}

/* ---- Prints and sleep ---- */

/* Both keep running from lap to lap and through silence, as the Looper X's
 * voices do between passes: a lane holding either is never printed (even
 * the Whammy at unison) and its chain never sleeps. */
static void test_pitch_kinds_keep_running(void) {
  printf("test_pitch_kinds_keep_running\n");
  const int32_t kinds[2] = {LE_FX_SMART_TUNE, LE_FX_WHAMMY};
  for (int k = 0; k < 2; ++k) {
    float p[LE_FX_PARAMS];
    le_fx_defaults(kinds[k], p);
    CHECK(le_fx_entry_free_running(kinds[k], p, PITCH_SR));
    p[0] = 0.0f; /* the Whammy's pedal down, Smart Tune's fastest Speed */
    CHECK(le_fx_entry_free_running(kinds[k], p, PITCH_SR));
    le_fx_state* fx = dyn_state(kinds[k], PITCH_SR);
    const int32_t chain[2] = {LE_FX_DRIVE, kinds[k]};
    CHECK(le_fx_chain_quiet_frames(fx, 2, chain, NULL, PITCH_SR, PITCH_SR) ==
          -1);
    /* Switched off, it no longer keeps the chain awake. */
    const int32_t on[2] = {1, 0};
    CHECK(le_fx_chain_quiet_frames(fx, 2, chain, on, PITCH_SR, PITCH_SR) > 0);
    dyn_free(fx);
  }
}

/* ---- Switching on ----
 *
 * Each delays its input (the Whammy's voices by about 8 ms at 48 kHz,
 * Smart Tune's grains by about 19 ms) and starts silent after its reset.
 * Switched on, the slot passes the dry input while the kernel fills, then
 * crossfades, so the output never falls silent: no stretch of the switch
 * stays under -60 dBFS for a quarter of a millisecond, at any rate the
 * kernels run at. */
static void test_pitch_kinds_switch_on_without_a_gap(void) {
  printf("test_pitch_kinds_switch_on_without_a_gap\n");
  const int32_t kinds[2] = {LE_FX_SMART_TUNE, LE_FX_WHAMMY};
  const int rates[3] = {44100, 48000, 96000};
  for (int k = 0; k < 2; ++k) {
    for (int ri = 0; ri < 3; ++ri) {
      const int sr = rates[ri];
      const int lat = le_fx_added_latency(NULL, 0, kinds[k], sr);
      CHECK(lat > sr / 200 && lat < sr / 40);
      const int n = sr, off = sr / 2, on = off + sr / 10;
      float* x = (float*)malloc(sizeof(float) * (size_t)n);
      float* y = (float*)malloc(sizeof(float) * (size_t)n);
      pitch_ref_input(x, n, sr);
      float p[LE_FX_PARAMS];
      if (kinds[k] == LE_FX_SMART_TUNE) {
        pitch_tune_params(p, PITCH_REF_TUNE[0]);
      } else {
        pitch_whammy_params(p, PITCH_REF_WHAMMY[0]);
      }
      le_fx_state* fx = dyn_state(kinds[k], sr);
      pitch_run_off_on(fx, kinds[k], p, sr, x, y, n, off, on);
      dyn_free(fx);
      int run = 0, longest = 0;
      const int end = on + lat + 4 * pitch_fade_frames(sr);
      for (int i = on; i < end; ++i) {
        run = fabsf(y[i]) < 1e-3f ? run + 1 : 0;
        if (run > longest) longest = run;
      }
      printf("  %s at %d Hz: latency %d, longest quiet stretch %d frames\n",
             kinds[k] == LE_FX_WHAMMY ? "whammy" : "smart tune", sr, lat,
             longest);
      CHECK(longest < sr / 4000);
      free(x);
      free(y);
    }
  }
}

static void run_pitch_tests(void) {
  test_smart_tune_matches_the_reference();
  test_whammy_matches_the_reference();
  test_pitch_kinds_run_at_every_rate();
  test_smart_tune_keeps_its_state_through_off_and_on();
  test_whammy_starts_afresh_after_off_and_on();
  test_pitch_kinds_keep_running();
  test_pitch_kinds_switch_on_without_a_gap();
}
