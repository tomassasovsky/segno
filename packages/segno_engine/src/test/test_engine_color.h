/* The Wah, Doubler, Vinyl and Degrade (SEG-130): the Looper X's own. Each
 * kind is checked against a reference render that matches the pedal's
 * captures (the same arithmetic); the tables are
 * test_engine_color_ref.inc. Also the generators the Doubler,
 * Vinyl and Degrade draw from, and how each instance seeds its own.
 * Included by test_engine_core.c after the Mod tests; reuses the dynamics
 * tests' helpers (dyn_state, dyn_run, dyn_free). */

#include "engine_fx_lx_degrade.h"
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
 * at 0.05 (the reference renders, generated at 48 kHz, use the same). */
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
 * seeds from its owner's number and its slot: the reference test's slot 0
 * of owner 0 runs the Vinyl and the Degrade from 1. A fresh instance
 * renders the same each time; the doublers and vinyls of two owners that
 * share a hop seed differ. The Wah draws nothing,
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
    /* Track 0's lane 0 (the runs above: owner 0, hop seed 0) and track 4's
     * share a hop seed, but not a number. */
    CHECK(le_fx_lane_hop_seed(4, 0) == le_fx_lane_hop_seed(0, 0));
    le_fx_state* fx = dyn_state(COLOR_KINDS[k], COLOR_SR);
    fx->hop_seed = le_fx_lane_hop_seed(4, 0);
    fx->owner_id = le_fx_lane_owner_id(4, 0);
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

/* An input too large for the Degrade's envelope (its depth up, so the
 * envelope moves the period) leaves the period at 1 and the phase a
 * number, so every take reads inside the step table. */
static void test_degrade_huge_input_keeps_its_period(void) {
  printf("test_degrade_huge_input_keeps_its_period\n");
  float v[LE_LX_DEGRADE_PARAMS] = {
      1.0f, 0.0f, 0.0f, 0.0f, 0.5f, 1.0f, 0.5f, 0.75f, 0.0f,
      0.5f, 0.0f, 0.5f, 0.33f, 0.33f, 1.0f, 1.0f, 0.5f};
  static le_lx_degrade d;
  le_lx_degrade_prepare(&d, 48000.0f, v, 1u);
  int ok = 1;
  for (int i = 0; i < 48000; ++i) {
    if (i % LE_LX_DEGRADE_BLOCK == 0) le_lx_degrade_begin(&d);
    float l = (i & 1) ? 3e38f : -3e38f, r = l;
    le_lx_degrade_tick(&d, &l, &r);
    ok &= d.per >= 1.0f && d.per <= d.per_max && d.ph == d.ph &&
          d.ph >= -1.0f && d.ph <= d.per_max;
  }
  printf("  period %g, phase %g\n", d.per, d.ph);
  CHECK(ok);
}

/* The degrade at 96 kHz sounds as it does at 48 kHz: it runs at 48 kHz
 * between half-bands. A 1 kHz tone through it at each hold the tone
 * passes, the top of the range (where 48 kHz holds every sample) too, is
 * read in three parts against the 1 kHz it keeps: below 20 kHz the tone
 * comes out within 0.5 dB of 48 kHz's and the rest (the hold's images and
 * folds) within 1 dB, and above 20 kHz there is no more than 48 kHz has
 * between 20 and 24 kHz, give or take 1 dB. Under -60 dB of the tone the
 * half-bands' stopband sets the floor (-63 to -84 dB here), so the parts
 * only need to be under it there. The holds put no strong image between
 * 20 and 24 kHz, where the half-bands roll off. The dry path (mix 0) comes
 * out the reported latency late, to a frame. */
typedef struct deg_parts {
  double tone; /* the 1 kHz component, dB */
  double rest; /* the rest below 20 kHz, dB under the tone */
  double above; /* above 20 kHz, dB under the tone */
} deg_parts;

/* [y] through a 4th-order Butterworth at 20 kHz (bilinear) run twice,
 * high-pass with [hp], its power from frame [from] on. */
static double deg_band(const float* y, int n, int from, int sr, int hp) {
  double z[4][2] = {{0}};
  const double k = tan(3.14159265358979 * 20000.0 / (double)sr);
  const double q[2] = {0.5411961, 1.3065630};
  double e = 0.0;
  for (int i = 0; i < n; ++i) {
    double v = y[i];
    for (int s2 = 0; s2 < 4; ++s2) {
      const double qq = q[s2 & 1];
      const double nrm = 1.0 / (1.0 + k / qq + k * k);
      const double b0 = hp ? nrm : k * k * nrm;
      const double b1 = hp ? -2.0 * nrm : 2.0 * k * k * nrm;
      const double a1 = 2.0 * (k * k - 1.0) * nrm;
      const double a2 = (1.0 - k / qq + k * k) * nrm;
      const double o = b0 * v + z[s2][0];
      z[s2][0] = b1 * v - a1 * o + z[s2][1];
      z[s2][1] = b0 * v - a2 * o;
      v = o;
    }
    if (i >= from) e += v * v;
  }
  return e / (double)(n - from);
}

static deg_parts deg_tone(int sr, float hold) {
  const int n = sr, from = sr / 10; /* 900 whole cycles from [from] */
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) {
    x[i] = 0.3f * sinf(2.0f * 3.14159265f * 1000.0f * (float)i / (float)sr);
  }
  float p[LE_FX_PARAMS] = {0};
  p[0] = hold;
  p[1] = 1.0f;
  p[2] = 1.0f;
  color_run(LE_FX_DEGRADE, p, sr, x, y, NULL, n);
  double re = 0.0, im = 0.0;
  for (int i = from; i < n; ++i) {
    const double w = 2.0 * 3.14159265358979 * 1000.0 * i / sr;
    re += y[i] * cos(w);
    im += y[i] * sin(w);
  }
  const double amp = 2.0 * sqrt(re * re + im * im) / (double)(n - from);
  const double tone = amp * amp / 2.0;
  const double below = deg_band(y, n, from, sr, 0);
  const double above = deg_band(y, n, from, sr, 1);
  deg_parts r;
  r.tone = 10.0 * log10(tone + 1e-30);
  r.rest = 10.0 * log10(fmax(below - tone, 0.0) / tone + 1e-30);
  r.above = 10.0 * log10(above / tone + 1e-30);
  free(x);
  free(y);
  return r;
}

static void test_degrade_at_96k_sounds_as_48k(void) {
  printf("test_degrade_at_96k_sounds_as_48k\n");
  const float holds[4] = {0.3f, 0.5f, 0.6f, 1.0f};
  for (int h = 0; h < 4; ++h) {
    const deg_parts a = deg_tone(48000, holds[h]);
    const deg_parts b = deg_tone(96000, holds[h]);
    printf("  hold %.1f: tone %.2f / %.2f dB, the rest below 20 kHz %.1f / "
           "%.1f dB, above %.1f / %.1f dB\n",
           holds[h], a.tone, b.tone, a.rest, b.rest, a.above, b.above);
    CHECK(fabs(b.tone - a.tone) < 0.5);
    CHECK(fabs(b.rest - a.rest) < 1.0 || (b.rest < -60.0 && a.rest < -60.0));
    CHECK(b.above < a.above + 1.0 || b.above < -60.0);
  }
  /* the dry path's delay is the reported latency */
  le_fx_state* fx = dyn_state(LE_FX_DEGRADE, 96000);
  const int lat = le_fx_added_latency(fx, 0, LE_FX_DEGRADE, 96000);
  dyn_free(fx);
  enum { M = 256 };
  float x[M] = {0}, y[M];
  for (int i = 0; i < M; ++i) {
    x[i] = 0.5f * sinf(2.0f * 3.14159265f * 500.0f * (float)i / 96000.0f);
  }
  float p[LE_FX_PARAMS] = {0};
  color_run(LE_FX_DEGRADE, p, 96000, x, y, NULL, M);
  int best = 0;
  double bd = 1e30;
  for (int d = 0; d < 32; ++d) {
    double e = 0.0;
    for (int i = 64; i < M; ++i) {
      const double u = (double)y[i] - x[i - d];
      e += u * u;
    }
    if (e < bd) {
      bd = e;
      best = d;
    }
  }
  printf("  latency %d, the dry comes %d late\n", lat, best);
  CHECK(lat > 0 && abs(best - lat) <= 1);
  fx = dyn_state(LE_FX_DEGRADE, 48000);
  CHECK(le_fx_added_latency(fx, 0, LE_FX_DEGRADE, 48000) == 0);
  dyn_free(fx);
}

/* Every live chain owner has its own number, whatever hop seed it shares
 * (le_fx_*_owner_id): the lanes, the buses, the monitors, the all-tracks
 * instances and the output buses. */
static void test_fx_owner_ids_differ(void) {
  printf("test_fx_owner_ids_differ\n");
  le_engine* e = le_engine_create();
  enum {
    N = LE_MAX_TRACKS * (LE_MAX_LANES + 1) + LE_MAX_MONITORED_INPUTS +
        2 * LE_MAX_OUTPUT_BUSES
  };
  static int32_t ids[N];
  int n = 0;
  for (int t = 0; t < LE_MAX_TRACKS; ++t) {
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      ids[n++] = e->tracks[t].lanes[l].fx.owner_id;
    }
    ids[n++] = e->tracks[t].bus.fx.owner_id;
  }
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    ids[n++] = e->monitors[c].fx.owner_id;
  }
  for (int k = 0; k < LE_MAX_OUTPUT_BUSES; ++k) {
    ids[n++] = e->all_tracks_fx[k].owner_id;
    ids[n++] = e->outputs[k].fx.fx.owner_id;
  }
  CHECK(n == N);
  int dup = 0;
  for (int i = 0; i < n; ++i) {
    for (int j = i + 1; j < n; ++j) dup += ids[i] == ids[j];
  }
  printf("  %d owners, %d sharing a number\n", n, dup);
  CHECK(dup == 0);
  /* live input 0 and track 1's lane 0 share a hop seed */
  CHECK(e->monitors[0].fx.hop_seed == e->tracks[1].lanes[0].fx.hop_seed);
  CHECK(e->monitors[0].fx.owner_id != e->tracks[1].lanes[0].fx.owner_id);
  /* The owner numbers' names leave the API's le_fx_owner values alone: a
   * caller outside C (the app) passes those as numbers. */
  CHECK(LE_FX_OWNER_LANE == 0 && LE_FX_OWNER_TRACK == 1 &&
        LE_FX_OWNER_MONITOR == 2 && LE_FX_OWNER_ALL_TRACKS == 3 &&
        LE_FX_OWNER_OUTPUT == 4);
  le_engine_destroy(e);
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
  test_fx_owner_ids_differ();
  test_degrade_huge_input_keeps_its_period();
  test_degrade_at_96k_sounds_as_48k();
  test_vinyl_bed_follows_the_input();
}
