/* The Wah, Doubler, Vinyl and Degrade (SEG-130): the Looper X's own. Each
 * kind is checked against a reference render that matches the pedal's
 * captures (the rig repository's model of each, the same arithmetic); the
 * tables are test_engine_color_ref.inc. Also the generators the Doubler,
 * Vinyl and Degrade draw from, and how each instance seeds its own.
 * Included by test_engine_core.c after the Mod tests; reuses the dynamics
 * tests' helpers (dyn_state, dyn_run, dyn_free). */

#include "engine_fx_lx_doubler.h"
#include "engine_fx_lx_rand.h"
#include "test_engine_color_ref.inc"

#define COLOR_SR 48000

static const int32_t COLOR_KINDS[4] = {LE_FX_WAH, LE_FX_DOUBLER, LE_FX_VINYL,
                                       LE_FX_DEGRADE};

/* A uniform sample in [-1, 1) (xorshift32). */
static float color_noise(uint32_t* s) {
  *s ^= *s << 13;
  *s ^= *s >> 17;
  *s ^= *s << 5;
  return (float)(int32_t)*s * (1.0f / 2147483648.0f);
}

/* The reference renders' stimulus at [sr]: a 440 Hz sine at 0.2 and noise
 * at 0.05 (gen_ref.c builds the same at 48 kHz). */
static void color_ref_input(float* x, int n, int sr) {
  uint32_t s = 7u;
  for (int i = 0; i < n; ++i) {
    x[i] = 0.2f * sinf(2.0f * 3.14159265f * 440.0f * (float)i / (float)sr) +
           0.05f * color_noise(&s);
  }
}

/* Kind [k]'s reference settings into [p]. */
static void color_params(int k, float* p) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  const float* v = k == 0   ? COLOR_REF_WAH
                   : k == 1 ? COLOR_REF_DOUBLER
                   : k == 2 ? COLOR_REF_VINYL
                            : COLOR_REF_DEGRADE;
  const int m = k == 0 ? 1 : k == 1 ? 2 : k == 2 ? 4 : 3;
  for (int i = 0; i < m; ++i) p[i] = v[i];
}

/* Runs [n] frames of [in] through a fresh kind [ty] at [p] and [sr]. */
static void color_run(int32_t ty, const float* p, int sr, const float* in,
                      float* out_l, float* out_r, int n) {
  le_fx_state* fx = dyn_state(ty, sr);
  uint32_t clock = 0;
  dyn_run(fx, ty, p, sr, in, out_l, out_r, n, &clock);
  dyn_free(fx);
}

/* Each kind at its reference settings renders what the reference renders,
 * to -90 dB or better (the same arithmetic, so the only difference is the
 * platform's sinf in the stimulus). The Doubler's generator starts where a
 * fresh slot 0 seeds it. */
static void test_color_matches_the_reference(void) {
  printf("test_color_matches_the_reference\n");
  const char* names[4] = {"wah", "doubler", "vinyl", "degrade"};
  CHECK(le_lx_doubler_seed(2654435761u) == COLOR_REF_DOUBLER_RNG);
  const int n = COLOR_SR;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  color_ref_input(x, n, COLOR_SR);
  for (int k = 0; k < 4; ++k) {
    float p[LE_FX_PARAMS];
    color_params(k, p);
    color_run(COLOR_KINDS[k], p, COLOR_SR, x, y, NULL, n);
    double e = 0.0, r = 0.0;
    for (int i = 0; i < COLOR_REF_N; ++i) {
      const double d =
          (double)y[COLOR_REF_FROM + i * COLOR_REF_STEP] - COLOR_REF[k][i];
      e += d * d;
      r += (double)COLOR_REF[k][i] * COLOR_REF[k][i];
    }
    const double db = 10.0 * log10(e / r + 1e-30);
    printf("  %s %.1f dB\n", names[k], db);
    CHECK(db <= -90.0);
  }
  free(x);
  free(y);
}

/* At 44.1 and 96 kHz each kind at the reference settings is finite and as
 * loud as at 48 kHz (within 0.5 dB; each works its coefficients out from
 * the rate). */
static void test_color_holds_level_at_every_rate(void) {
  printf("test_color_holds_level_at_every_rate\n");
  const int rates[3] = {44100, 48000, 96000};
  double rms[4][3];
  for (int r = 0; r < 3; ++r) {
    const int sr = rates[r], n = sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    color_ref_input(x, n, sr);
    for (int k = 0; k < 4; ++k) {
      float p[LE_FX_PARAMS];
      color_params(k, p);
      color_run(COLOR_KINDS[k], p, sr, x, y, NULL, n);
      double a = 0.0;
      int finite = 1;
      for (int i = sr / 10; i < n; ++i) {
        finite &= isfinite(y[i]) != 0;
        a += (double)y[i] * y[i];
      }
      CHECK(finite);
      rms[k][r] = 10.0 * log10(a / (double)(n - sr / 10));
    }
    free(x);
    free(y);
  }
  for (int k = 0; k < 4; ++k) {
    printf("  kind %d: %.2f / %.2f / %.2f dB\n", COLOR_KINDS[k], rms[k][0],
           rms[k][1], rms[k][2]);
    CHECK(fabs(rms[k][0] - rms[k][1]) < 0.5);
    CHECK(fabs(rms[k][2] - rms[k][1]) < 0.5);
  }
}

/* The generators. The Vinyl and the Degrade draw from the C library's
 * rand() as glibc builds it: seeded with 1, its first draws are glibc's.
 * Seeds reduce mod 2^31 - 1, 0 as 1, for both generators. Each instance
 * seeds from its slot: the reference test's slot 0 (hop seed 0) runs the
 * Vinyl and the Degrade from 1. A fresh instance renders the same each
 * time; two owners' doublers and vinyls differ. The Wah draws nothing,
 * and the Degrade as the rack sets it plays nothing that depends on its
 * draws, so their two owners sound alike. */
static void test_color_generators(void) {
  printf("test_color_generators\n");
  le_lx_rand g;
  le_lx_srand(&g, 1u);
  const int32_t first[5] = {1804289383, 846930886, 1681692777, 1714636915,
                            1957747793};
  for (int i = 0; i < 5; ++i) CHECK(le_lx_rand_next(&g) == first[i]);
  CHECK(le_lx_doubler_seed(0u) == 1u);
  CHECK(le_lx_doubler_seed(0x7fffffffu) == 1u);
  CHECK(le_lx_doubler_seed(5u) == 5u);
  CHECK(le_lx_doubler_seed(0xffffffffu) == 1u);
  CHECK(le_lx_rand_seed(0u) == 1u);
  CHECK(le_lx_rand_seed(0x7fffffffu) == 1u);
  CHECK(le_lx_rand_seed(5u) == 5u);
  CHECK(le_lx_rand_seed(0xffffffffu) == 1u);
  const int n = COLOR_SR / 2;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* a = (float*)malloc(sizeof(float) * (size_t)n);
  float* b = (float*)malloc(sizeof(float) * (size_t)n);
  color_ref_input(x, n, COLOR_SR);
  for (int k = 0; k < 4; ++k) {
    float p[LE_FX_PARAMS];
    color_params(k, p);
    color_run(COLOR_KINDS[k], p, COLOR_SR, x, a, NULL, n);
    color_run(COLOR_KINDS[k], p, COLOR_SR, x, b, NULL, n);
    CHECK(memcmp(a, b, sizeof(float) * (size_t)n) == 0);
    le_fx_state* fx = dyn_state(COLOR_KINDS[k], COLOR_SR);
    fx->hop_seed = 77; /* another owner */
    uint32_t clock = 0;
    dyn_run(fx, COLOR_KINDS[k], p, COLOR_SR, x, b, NULL, n, &clock);
    dyn_free(fx);
    const int same = memcmp(a, b, sizeof(float) * (size_t)n) == 0;
    printf("  kind %d: another owner %s\n", COLOR_KINDS[k],
           same ? "the same" : "differs");
    CHECK(same == (COLOR_KINDS[k] == LE_FX_WAH ||
                   COLOR_KINDS[k] == LE_FX_DEGRADE));
  }
  free(x);
  free(a);
  free(b);
}

/* The vinyl's bed follows the input, as the Looper X's does: in digital
 * silence it stays shut; while |L + R| passes 0.003 it sounds, holds 0.1 s
 * after the input goes quiet, then falls away at the Release (about 15 dB
 * a second). The two sides differ. */
static void test_vinyl_bed_follows_the_input(void) {
  printf("test_vinyl_bed_follows_the_input\n");
  const int sr = COLOR_SR;
  const int n = 4 * sr;
  float* x = (float*)calloc((size_t)n, sizeof(float));
  float* l = (float*)calloc((size_t)n, sizeof(float));
  float* r = (float*)calloc((size_t)n, sizeof(float));
  float p[LE_FX_PARAMS] = {0.4f, 0.35f, 1.0f, 0.9f};
  color_run(LE_FX_VINYL, p, sr, x, l, r, n);
  float most = 0.0f;
  for (int i = 0; i < n; ++i) most = fmaxf(most, fabsf(l[i]));
  printf("  silence: largest %.3g\n", most);
  CHECK(most < 1e-6f);
  /* -30 dBFS for 0.5 s, then silence. */
  for (int i = 0; i < sr / 2; ++i) {
    x[i] = 0.0316f * sinf(2.0f * (float)M_PI * 1000.0f * (float)i / (float)sr);
  }
  color_run(LE_FX_VINYL, p, sr, x, l, r, n);
  const double at[3] = {0.52, 1.6, 3.5};
  double db[3];
  for (int k = 0; k < 3; ++k) {
    const int a = (int)(at[k] * sr);
    double e = 0.0;
    for (int i = a; i < a + sr / 50; ++i) e += (double)l[i] * l[i];
    db[k] = 10.0 * log10(e / (sr / 50) + 1e-30);
    printf("  %.2f s: %.1f dB\n", at[k], db[k]);
  }
  CHECK(db[0] > -50.0);
  CHECK(db[1] < db[0] - 15.0);
  CHECK(db[2] < -90.0);
  int same = 1;
  for (int i = sr / 2; i < sr; ++i) same &= l[i] == r[i];
  CHECK(!same);
  free(x);
  free(l);
  free(r);
}

static void run_color_tests(void) {
  test_color_matches_the_reference();
  test_color_holds_level_at_every_rate();
  test_color_generators();
  test_vinyl_bed_follows_the_input();
}
