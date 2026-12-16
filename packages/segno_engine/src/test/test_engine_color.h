/* The Wah, Doubler, Vinyl and Degrade (SEG-130, SEG-206): the Looper X's
 * own. Each kind is checked against a reference render that matches the
 * pedal's captures (the same arithmetic); the tables are
 * test_engine_color_ref.inc. Also the generators the Doubler, Vinyl and
 * Degrade draw from, and how each instance seeds its own.
 * Included by test_engine_core.c after the Mod tests; reuses the dynamics
 * tests' helpers (dyn_state, dyn_run, dyn_free). */

#include "engine_fx_lx_degrade.h"
#include "engine_fx_lx_doubler.h"
#include "engine_fx_lx_rand.h"
#include "engine_fx_lx_vinyl.h"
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

/* The Looper X's vinyl alone, without the high-pass Segno puts after it, at
 * the settings the engine gives it for [p], seeded as a fresh slot 0. */
static void color_vinyl_alone(const float* p, int sr, const float* in,
                              float* l, float* r, int n) {
  static le_lx_vinyl v;
  const float all[LE_LX_VINYL_PARAMS] = {p[0], p[1], 0.2f,  0.7f, 0.0f,  p[2],
                                         0.5f, p[3], 0.33f, 0.334f, 0.667f};
  le_lx_vinyl_prepare(&v, (float)sr, all, 1);
  for (int i = 0; i < n; ++i) {
    if (i % LE_LX_VINYL_BLOCK == 0) le_lx_vinyl_begin(&v);
    l[i] = r[i] = in[i];
    le_lx_vinyl_tick(&v, &l[i], &r[i]);
  }
}

/* Each kind at its reference settings renders what the reference renders (the
 * vinyl before its high-pass: test_vinyl_is_high_passed covers that),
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
  float* right = (float*)malloc(sizeof(float) * (size_t)n);
  color_ref_input(x, n, COLOR_SR);
  for (int k = 0; k < 4; ++k) {
    float p[LE_FX_PARAMS];
    color_params(k, p);
    if (COLOR_KINDS[k] == LE_FX_VINYL) {
      color_vinyl_alone(p, COLOR_SR, x, y, right, n);
    } else {
      color_run(COLOR_KINDS[k], p, COLOR_SR, x, y, NULL, n);
    }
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
  free(right);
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

/* The generators. The Degrade draws from the C library's rand() as glibc
 * builds it: seeded with 1, its first draws are glibc's.
 * Seeds reduce mod 2^31 - 1, 0 as 1, for both generators. Each instance
 * seeds from its owner's number and its slot: the reference test's slot 0
 * of owner 0 runs the Degrade from 1. A fresh instance
 * renders the same each time; the doublers of two owners that share a hop seed
 * differ. The Wah draws nothing,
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

/* The seeds (le_fx_owner_seed): every slot of every owner its own, after
 * either generator's reduction too, and neighbours start far apart. The
 * Doubler's first draw, which sets its first period, is the seed times
 * 16807 mod 2^31 - 1: of the pairs of neighbouring slots, of neighbouring
 * owners, and of one's next slot and the next one's slot, about 2 in 100
 * fall within 1 % of each other, as unrelated draws do. */
static int color_u32_cmp(const void* a, const void* b) {
  const uint32_t x = *(const uint32_t*)a, y = *(const uint32_t*)b;
  return x < y ? -1 : x > y;
}

static void test_color_seeds_are_apart(void) {
  printf("test_color_seeds_are_apart\n");
  enum {
    OWNERS = LE_MAX_TRACKS * (LE_MAX_LANES + 1) + LE_MAX_MONITORED_INPUTS +
             2 * LE_MAX_OUTPUT_BUSES,
    N = OWNERS * LE_FX_MAX
  };
  CHECK(le_fx_owner_seed(0, 0) == 2654435761u);
  uint32_t* d = (uint32_t*)malloc(sizeof(uint32_t) * (size_t)N);
  uint32_t* r = (uint32_t*)malloc(sizeof(uint32_t) * (size_t)N);
  for (int o = 0; o < OWNERS; ++o) {
    for (int s = 0; s < LE_FX_MAX; ++s) {
      const uint32_t seed = le_fx_owner_seed(o, s);
      d[o * LE_FX_MAX + s] = (uint32_t)le_lx_doubler_seed(seed);
      r[o * LE_FX_MAX + s] = (uint32_t)le_lx_rand_seed(
          seed - LE_FX_KIND_SEED_FIRST + 1u);
    }
  }
  const int to[3][2] = {{0, 1}, {1, 0}, {1, -1}}; /* owners on, slots on */
  for (int k = 0; k < 3; ++k) {
    int pairs = 0, close = 0;
    for (int o = 0; o + to[k][0] < OWNERS; ++o) {
      for (int s = k == 2; s + to[k][1] < LE_FX_MAX; ++s) {
        const uint32_t a = d[o * LE_FX_MAX + s];
        const uint32_t b = d[(o + to[k][0]) * LE_FX_MAX + s + to[k][1]];
        const double m = 2147483647.0;
        const double u = (double)((uint64_t)a * 16807u % 2147483647u) / m;
        const double v = (double)((uint64_t)b * 16807u % 2147483647u) / m;
        ++pairs;
        close += fabs(u - v) < 0.01;
      }
    }
    printf("  owner +%d slot %+d: %d of %d first draws within 1 %%\n",
           to[k][0], to[k][1], close, pairs);
    CHECK(close < pairs * 3 / 100);
  }
  qsort(d, (size_t)N, sizeof(uint32_t), color_u32_cmp);
  qsort(r, (size_t)N, sizeof(uint32_t), color_u32_cmp);
  int dup = 0;
  for (int i = 1; i < N; ++i) dup += (d[i] == d[i - 1]) + (r[i] == r[i - 1]);
  printf("  %d slots, %d seeds shared\n", N, dup);
  CHECK(dup == 0);
  free(d);
  free(r);
}

/* A Degrade at the top of its range after its Frequency went down and back
 * (the sweeps leave the hold at different fractions of a sample), against
 * one that never moved: what the first plays live, a print or a render,
 * which start afresh, play as the second. Within 150 ms of the return the
 * two are the same to -80 dB, and the phase gets there with no step: across
 * the return's 150 ms the tone's level in each 1 ms stays within 0.15 dB of
 * the millisecond before it. */
static double deg_tone_ms(const float* y, int from, int n, double w) {
  double re = 0.0, im = 0.0;
  for (int i = from; i < from + n; ++i) {
    re += y[i] * cos(w * i);
    im += y[i] * sin(w * i);
  }
  return 20.0 * log10(2.0 * sqrt(re * re + im * im) / n);
}

static void test_degrade_swept_to_the_top_plays_as_fresh(void) {
  printf("test_degrade_swept_to_the_top_plays_as_fresh\n");
  const int rates[3] = {44100, 48000, 96000};
  for (int q = 0; q < 3; ++q) {
    const int sr = rates[q], n = sr;
    const double w = 2.0 * 3.14159265358979 * 15000.0 / (double)sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* a = (float*)malloc(sizeof(float) * (size_t)n);
    float* b = (float*)malloc(sizeof(float) * (size_t)n);
    for (int i = 0; i < n; ++i) x[i] = (float)(0.25 * sin(w * i));
    float p[LE_FX_PARAMS] = {1.0f, 1.0f, 1.0f};
    color_run(LE_FX_DEGRADE, p, sr, x, a, NULL, n);
    double worst = -200.0, step = 0.0;
    for (int m = 0; m < 12; ++m) {
      const int down = sr / 10, up = down + sr / 10 + 137 * m;
      le_fx_state* fx = dyn_state(LE_FX_DEGRADE, sr);
      uint32_t clock = 0;
      p[0] = 1.0f;
      dyn_run(fx, LE_FX_DEGRADE, p, sr, x, b, NULL, down, &clock);
      p[0] = 0.2f + 0.06f * (float)m;
      dyn_run(fx, LE_FX_DEGRADE, p, sr, x + down, b + down, NULL, up - down,
              &clock);
      p[0] = 1.0f;
      dyn_run(fx, LE_FX_DEGRADE, p, sr, x + up, b + up, NULL, n - up, &clock);
      dyn_free(fx);
      const int from = up + sr * 3 / 20;
      double e = 0.0, r = 0.0;
      for (int i = from; i < n; ++i) {
        const double d = (double)b[i] - a[i];
        e += d * d;
        r += (double)a[i] * a[i];
      }
      const double db = 10.0 * log10(e / r + 1e-30);
      if (db > worst) worst = db;
      /* from 20 ms after the return, the hold's last take and the wet
       * path's DC over */
      const int ms = sr / 1000;
      double last = deg_tone_ms(b, up + 20 * ms, ms, w);
      for (int k = 21; k < 170; ++k) {
        const double now = deg_tone_ms(b, up + k * ms, ms, w);
        if (fabs(now - last) > step) step = fabs(now - last);
        last = now;
      }
    }
    printf("  %d Hz: swept minus fresh %.1f dB, largest step %.3f dB\n", sr,
           worst, step);
    CHECK(worst < -80.0);
    CHECK(step < 0.15);
    free(x);
    free(a);
    free(b);
  }
}

/* [e] looping CACHE_LOOP frames of a 15 kHz tone (a whole number of cycles)
 * on track 0, through a Degrade at the top of its range before its volume. */
static void deg_tone_lane(le_engine* e) {
  le_engine_record(e, 0);
  for (int i = 0, n; i < CACHE_LOOP + 640; i += n) {
    float in[64], out[64];
    n = i < CACHE_LOOP && CACHE_LOOP - i < 64 ? CACHE_LOOP - i : 64;
    if (i == CACHE_LOOP) {
      le_engine_record(e, 0);
      drain(e);
    }
    for (int k = 0; k < n; ++k) {
      in[k] = (float)(0.25 * sin(2.0 * 3.14159265358979 * 15000.0 *
                                 (double)(i + k) / 48000.0));
    }
    le_engine_process(e, out, in, (uint32_t)n);
  }
  CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DEGRADE) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 1) == LE_OK);
  drain(e);
}

static void deg_set_frequency(le_engine* e, float v) {
  CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 0, v) == LE_OK);
  drain(e);
}

/* A performance render of a take against what the lane played: the Degrade
 * went down and back before the arm (the render starts afresh there) and
 * again during the take. */
static void test_degrade_renders_as_it_plays_after_a_sweep(void) {
  printf("test_degrade_renders_as_it_plays_after_a_sweep\n");
  enum { DOWN = 14400, UP = DOWN + 4937, N = 48000, SETTLED = 7200 };
  static float live[N], wet[N], loop[CACHE_LOOP];
  le_engine* e = cache_engine(0);
  deg_tone_lane(e);
  deg_set_frequency(e, 0.4f);
  pump_frames(e, 0.0f, 4937);
  deg_set_frequency(e, 1.0f);
  pump_frames(e, 0.0f, 2 * CACHE_LOOP - cache_master_pos(e));
  CHECK(le_engine_export_track(e, 0, loop, CACHE_LOOP) == CACHE_LOOP);
  const char* dir = render_test_dir("degrade-sweep");
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, loop, CACHE_LOOP, 48000);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  pump_capture(e, 0.0f, DOWN, live);
  deg_set_frequency(e, 0.6f);
  pump_capture(e, 0.0f, UP - DOWN, live + DOWN);
  deg_set_frequency(e, 1.0f);
  pump_capture(e, 0.0f, N - UP, live + UP);
  CHECK(le_perf_disarm(e) == LE_OK);
  fade_finalize_manifest(
      dir,
      "{\"followOutput\":false,\"captureMask\":1,\"fxStagesVersion\":1,"
      "\"tracks\":[{\"channel\":0,\"volume\":1,\"lanes\":[{\"lane\":0,"
      "\"deferred\":false,\"pcmRef\":\"track.wav\",\"effects\":[{\"type\":19,"
      "\"params\":[1,1,1]}]}]}]}");
  fade_render_status(e, dir, 1);
  CHECK(test_read_wet_stem(dir, 0, wet, N) == N);
  const double w = 2.0 * 3.14159265358979 * 15000.0 / 48000.0;
  const float before = cache_max_diff(live, wet, DOWN, 2400);
  const float after = cache_max_diff(live, wet, N, UP + SETTLED);
  printf("  15 kHz live %.2f and %.2f dB; render minus live at most %g and %g\n",
         deg_tone_ms(live, 2400, DOWN - 2400, w),
         deg_tone_ms(live, UP + SETTLED, N - UP - SETTLED, w), before, after);
  CHECK(deg_tone_ms(live, 2400, DOWN - 2400, w) > -20.0);
  CHECK(before < CACHE_TOL);
  CHECK(after < CACHE_TOL);
  le_engine_destroy(e);
}

/* The same on a looping lane: the print that takes over a Degrade swept
 * down and back plays what the lane played live (SEG-130). */
static void test_degrade_prints_as_it_plays_after_a_sweep(void) {
  printf("test_degrade_prints_as_it_plays_after_a_sweep\n");
  static float live[CACHE_LOOP], print[CACHE_LOOP];
  for (int m = 0; m < 4; ++m) {
    le_engine* e = cache_engine(LE_CACHE_DEFAULT_CAP_BYTES);
    deg_tone_lane(e);
    /* back to the top just past a loop top, so a whole lap plays live before
     * the print takes over at the second top after it (#1620) */
    const int down = 4800 + 137 * m;
    pump_frames(e, 0.0f, 2 * CACHE_LOOP + 64 - down - cache_master_pos(e));
    deg_set_frequency(e, 0.2f + 0.2f * (float)m);
    pump_frames(e, 0.0f, down);
    deg_set_frequency(e, 1.0f);
    CHECK(cache_engaged(e, 0, 0) == 0); /* a tick: sees the new key */
    pump_frames(e, 0.0f, CACHE_SETTLE);
    CHECK(cache_wait_state(e, 0, 0, LE_CACHE_CACHED, 3000));
    pump_frames(e, 0.0f, CACHE_LOOP - cache_master_pos(e));
    CHECK(cache_engaged(e, 0, 0) == 0);
    pump_capture(e, 0.0f, CACHE_LOOP, live);
    CHECK(cache_engaged(e, 0, 0) == 0);
    pump_capture(e, 0.0f, CACHE_LOOP, print);
    CHECK(cache_engaged(e, 0, 0) == 1);
    const double w = 2.0 * 3.14159265358979 * 15000.0 / 48000.0;
    const double a = deg_tone_ms(live, 0, CACHE_LOOP, w);
    const double b = deg_tone_ms(print, 0, CACHE_LOOP, w);
    printf("  sweep %d: 15 kHz live %.2f dB, printed %.2f dB, apart %g\n", m,
           a, b, cache_max_diff(live, print, CACHE_LOOP, 0));
    CHECK(a > -20.0);
    CHECK(cache_max_diff(live, print, CACHE_LOOP, 0) < CACHE_TOL);
    le_engine_destroy(e);
  }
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
  /* daw_export writes these numbers into an exported plugin's state
   * (device_chain_test.dart checks the same ones). */
  CHECK(le_fx_lane_owner_id(3, 2) == 26 && le_fx_lane_owner_id(7, 7) == 63);
  CHECK(le_fx_bus_owner_id(0) == 64 && le_fx_bus_owner_id(3) == 67);
  CHECK(le_fx_monitor_owner_id(0) == 72 && le_fx_monitor_owner_id(3) == 75);
  /* The owner numbers' names leave the API's le_fx_owner values alone: a
   * caller outside C (the app) passes those as numbers. */
  CHECK(LE_FX_OWNER_LANE == 0 && LE_FX_OWNER_TRACK == 1 &&
        LE_FX_OWNER_MONITOR == 2 && LE_FX_OWNER_ALL_TRACKS == 3 &&
        LE_FX_OWNER_OUTPUT == 4);
  le_engine_destroy(e);
}

/* The kind is the Looper X's vinyl and, on each side, a first-order 5 Hz
 * high-pass (SEG-206) at every rate: from half a second after a reset, by
 * when the faster start has died out (a 32 ms time constant), its output is
 * the vinyl's own through y = b (x - x') + a y', to -120 dB; what is left of
 * the offset the pedal would put out is under 1e-4; and a reset clears the
 * filter. */
static void test_vinyl_is_high_passed(void) {
  printf("test_vinyl_is_high_passed\n");
  const int rates[5] = {44100, 48000, 88200, 96000, 192000};
  for (int r = 0; r < 5; ++r) {
    const int sr = rates[r], n = 2 * sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y[2];
    float* v[2];
    for (int c = 0; c < 2; ++c) {
      y[c] = (float*)malloc(sizeof(float) * (size_t)n);
      v[c] = (float*)malloc(sizeof(float) * (size_t)n);
    }
    for (int i = 0; i < n; ++i) {
      x[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / sr));
    }
    const float p[LE_FX_PARAMS] = {1.0f, 0.35f, 0.5f, 0.9f};
    color_vinyl_alone(p, sr, x, v[0], v[1], n);
    le_fx_state* fx = dyn_state(LE_FX_VINYL, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_VINYL, p, sr, x, y[0], y[1], n, &clock);
    const double g = tan(M_PI * 5.0 / sr);
    double worst = -300.0, left = 0.0, taken = 0.0;
    for (int c = 0; c < 2; ++c) {
      double e = 0.0, s = 0.0, was = 0.0, out = 0.0, after = 0.0, before = 0.0;
      for (int i = 0; i < n; ++i) {
        out = (v[c][i] - was) / (1.0 + g) + (1.0 - g) / (1.0 + g) * out;
        was = v[c][i];
        if (2 * i >= sr) {
          e += (y[c][i] - out) * (y[c][i] - out);
          s += out * out;
        }
        if (i >= sr) { /* a second of whole cycles */
          after += y[c][i] / sr;
          before += v[c][i] / sr;
        }
      }
      worst = fmax(worst, 10.0 * log10(e / s + 1e-30));
      left = fmax(left, fabs(after));
      taken = before;
    }
    printf("  %d Hz: %.1f dB from the vinyl high-passed; offset %.3f, %.1e "
           "left\n", sr, worst, taken, left);
    CHECK(worst < -120.0);
    CHECK(taken > 0.2);
    CHECK(left < 1e-4);
    /* Reset after a second of offset: what a fresh entry plays. */
    le_fx_entry_reset(fx, 0, LE_FX_VINYL);
    dyn_run(fx, LE_FX_VINYL, p, sr, x, v[0], v[1], n, &clock);
    CHECK(memcmp(v[0], y[0], sizeof(float) * (size_t)n) == 0);
    CHECK(memcmp(v[1], y[1], sizeof(float) * (size_t)n) == 0);
    dyn_free(fx);
    free(x);
    for (int c = 0; c < 2; ++c) {
      free(y[c]);
      free(v[c]);
    }
  }
}

/* The Vinyl over [n] frames with Drive and Freq at [knob] (a pair every 64
 * frames), as the engine is to play it: the Looper X's vinyl, each setting a
 * step of a straight line nearer its knob at every 64-frame block, the full
 * range taking a quarter second, then the 5 Hz high-pass. [at] takes the
 * settings each block played. */
static void color_vinyl_gliding(const float* p, float (*knob)[2],
                                float (*at)[2], int sr, const float* in,
                                float* y, int n) {
  static le_lx_vinyl v;
  const float all[LE_LX_VINYL_PARAMS] = {p[0], p[1], 0.2f,  0.7f, 0.0f,  p[2],
                                         0.5f, p[3], 0.33f, 0.334f, 0.667f};
  const double g = tan(M_PI * 5.0 / sr);
  const float most = (float)(64.0 / (0.25 * sr));
  double was = 0.0, out = 0.0;
  float now[2] = {p[0], p[1]};
  le_lx_vinyl_prepare(&v, (float)sr, all, 1);
  for (int i = 0; i < n; ++i) {
    const int b = i / 64;
    if (i % 64 == 0) {
      for (int k = 0; k < 2; ++k) {
        const float far = knob[b][k] - now[k];
        now[k] = fabsf(far) <= most ? knob[b][k]
                                    : now[k] + (far > 0.0f ? most : -most);
        le_lx_vinyl_set(&v, k, now[k]);
        at[b][k] = now[k];
      }
      le_lx_vinyl_begin(&v);
    }
    float l = in[i], r = in[i];
    le_lx_vinyl_tick(&v, &l, &r);
    out = (l - was) / (1.0 + g) + (1.0 - g) / (1.0 + g) * out;
    was = l;
    y[i] = (float)out;
  }
}

/* Drive and Freq glide, a full sweep in 250 ms at every rate, half of one in
 * half that. A knob that moves in many small steps, as MIDI and a pedal send
 * them, is followed within one of its steps while it is slower than that;
 * one that jumps about is reached at most 250 ms after its last move. */
static void test_vinyl_drive_and_freq_glide(void) {
  printf("test_vinyl_drive_and_freq_glide\n");
  const int rates[5] = {44100, 48000, 88200, 96000, 192000};
  for (int r = 0; r < 5; ++r) {
    const int sr = rates[r], blocks = 26 * sr / 640, n = 64 * blocks;
    float(*knob)[2] = malloc(sizeof(*knob) * (size_t)blocks);
    float(*at)[2] = malloc(sizeof(*at) * (size_t)blocks);
    float* x = malloc(sizeof(float) * (size_t)n);
    float* y = malloc(sizeof(float) * (size_t)n);
    float* want = malloc(sizeof(float) * (size_t)n);
    for (int i = 0; i < n; ++i) {
      x[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / sr));
    }
    for (int b = 0; b < blocks; ++b) {
      const double s = 64.0 * b / sr;
      const double turns = (s - 1.5) * 2.0; /* a full turn in half a second */
      knob[b][0] = s < 0.6   ? 1.0f
                   : s < 1.0 ? 0.0f
                   : s < 1.3 ? 0.5f
                   : s < 1.5 ? 0.0f
                   : s < 2.0 ? (float)(floor(turns * 127.0) / 127.0)
                   : s < 2.1 ? (float)((int)((s - 2.0) * 50.0) % 2)
                             : 0.3f;
      knob[b][1] = s < 1.0 ? 0.35f : 1.0f;
    }
    const float p[LE_FX_PARAMS] = {1.0f, 0.35f, 0.5f, 0.9f};
    color_vinyl_gliding(p, knob, at, sr, x, want, n);
    le_fx_state* fx = dyn_state(LE_FX_VINYL, sr);
    uint32_t clock = 0;
    for (int b = 0; b < blocks; ++b) {
      const float q[LE_FX_PARAMS] = {knob[b][0], knob[b][1], p[2], p[3]};
      dyn_run(fx, LE_FX_VINYL, q, sr, x + 64 * b, y + 64 * b, NULL, 64,
              &clock);
    }
    dyn_free(fx);
    double e = 0.0, s = 0.0;
    for (int i = sr / 2; i < n; ++i) {
      e += ((double)y[i] - want[i]) * ((double)y[i] - want[i]);
      s += (double)want[i] * want[i];
    }
    const double db = 10.0 * log10(e / s + 1e-30);
    /* What the settings did: how long the moves at 0.6 and 1.0 s and the
     * last one took, and the furthest the turned knob got ahead. */
    const double from[3] = {0.6, 1.0, 2.1};
    double took[3];
    for (int k = 0; k < 3; ++k) {
      int b = (int)ceil(from[k] * sr / 64.0);
      const int first = b;
      while (b < blocks && at[b][0] != knob[b][0]) ++b;
      CHECK(b < blocks);
      took[k] = 64.0 * (b + 1 - first) / sr;
    }
    double behind = 0.0;
    for (int b = 0; b < blocks; ++b) {
      const double t = 64.0 * b / sr;
      if (t >= 1.5 && t < 2.0) {
        behind = fmax(behind, fabs((double)knob[b][0] - at[b][0]));
      }
    }
    printf("  %d Hz: %.1f dB from the glide; a full sweep %.1f ms, half %.1f, "
           "after jumps %.1f, a turned knob at most %.4f ahead\n",
           sr, db, 1e3 * took[0], 1e3 * took[1], 1e3 * took[2], behind);
    CHECK(db < -100.0);
    CHECK(fabs(took[0] - 0.25) < 2 * 64.0 / sr);
    CHECK(fabs(took[1] - 0.125) < 2 * 64.0 / sr);
    CHECK(took[2] < 0.25);
    CHECK(behind <= 1.0 / 127.0 + 1e-6);
    CHECK(at[blocks - 1][0] == 0.3f && at[blocks - 1][1] == 1.0f);
    free(knob);
    free(at);
    free(x);
    free(y);
    free(want);
  }
}

/* Nothing glides from an older setting: a Vinyl that is cleared, or switched
 * on again, after its knobs moved plays, bit for bit, what one that had those
 * settings all along plays. */
static void test_vinyl_starts_at_its_settings(void) {
  printf("test_vinyl_starts_at_its_settings\n");
  enum { N = 24000 };
  static float x[N], y[2][N];
  for (int i = 0; i < N; ++i) {
    x[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / COLOR_SR));
  }
  const float old[LE_FX_PARAMS] = {1.0f, 0.35f, 0.5f, 0.9f};
  const float set[LE_FX_PARAMS] = {0.2f, 0.9f, 0.5f, 0.9f};
  for (int how = 0; how < 2; ++how) {
    for (int k = 0; k < 2; ++k) {
      le_fx_state* fx = dyn_state(LE_FX_VINYL, COLOR_SR);
      uint32_t clock = 0;
      const float* before = k == 0 ? old : set;
      dyn_run(fx, LE_FX_VINYL, before, COLOR_SR, x, y[k], NULL, N, &clock);
      if (how == 0) {
        le_fx_entry_reset(fx, 0, LE_FX_VINYL);
        dyn_run(fx, LE_FX_VINYL, set, COLOR_SR, x, y[k], NULL, N, &clock);
      } else {
        static float params[LE_FX_MAX][LE_FX_PARAMS];
        const int32_t types[1] = {LE_FX_VINYL};
        for (int i = 0; i < 2 * N; ++i) { /* off, then on */
          const int32_t on[1] = {i >= N};
          /* the knobs move halfway through the time off */
          memcpy(params[0], i < N / 2 ? before : set,
                 sizeof(float) * LE_FX_PARAMS);
          fx->clock = clock++;
          float l = x[i % N], r = x[i % N];
          fx_apply_chain(fx, COLOR_SR, COLOR_SR, &l, &r, 1, types, params, on);
          y[k][i % N] = l;
        }
      }
      dyn_free(fx);
    }
    CHECK(memcmp(y[0], y[1], sizeof(y[0])) == 0);
    CHECK(memcmp(y[0], x, sizeof(x)) != 0);
  }
}

/* Every kind that runs unheard before it fades in hears the entry's input
 * choice from its first frame: once it has faded in it plays, bit for bit,
 * what it plays when the chosen pair is what arrives. The two sides differ,
 * which is when the choice matters. */
static void test_fx_warms_up_on_its_input_choice(void) {
  printf("test_fx_warms_up_on_its_input_choice\n");
  enum { N = 24000, ON = 4800, FADED = ON + 12000 };
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  static float y[2][2 * N];
  int warm = 0;
  for (int32_t type = LE_FX_NONE + 1; le_fx_param_count(type) >= 0; ++type) {
    if (type == LE_FX_PLUGIN) continue;
    const int32_t types[1] = {type};
    le_fx_defaults(type, params[0]);
    for (int mode = LE_FX_CHAN_IN_LEFT; mode <= LE_FX_CHAN_IN_MONO; ++mode) {
      for (int chosen = 0; chosen < 2; ++chosen) {
        le_fx_state* fx = dyn_state(type, COLOR_SR);
        if (mode == LE_FX_CHAN_IN_LEFT && chosen == 0) {
          warm += le_fx_added_latency(fx, 0, type, COLOR_SR) > 0;
        }
        fx->clocked = 1;
        fx->chan_any = 1;
        fx->chan[0].gl = fx->chan[0].gr = fx->chan[0].level = 1.0f;
        fx->chan[0].in_mode = chosen ? LE_FX_CHAN_IN_STEREO : mode;
        for (int i = 0; i < N; ++i) {
          const int32_t on[1] = {i >= ON};
          fx->clock = (uint32_t)i;
          float l = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / COLOR_SR));
          float r = (float)(0.1 * sin(2.0 * M_PI * 300.0 * i / COLOR_SR));
          if (chosen) {
            const float one = mode == LE_FX_CHAN_IN_LEFT    ? l
                              : mode == LE_FX_CHAN_IN_RIGHT ? r
                                                            : 0.5f * (l + r);
            l = r = one;
          }
          fx_apply_chain(fx, COLOR_SR, COLOR_SR, &l, &r, 1, types, params, on);
          y[chosen][2 * i] = l;
          y[chosen][2 * i + 1] = r;
        }
        dyn_free(fx);
      }
      const int same = memcmp(y[0] + 2 * FADED, y[1] + 2 * FADED,
                              sizeof(float) * 2 * (N - FADED)) == 0;
      if (!same) printf("  type %d, input choice %d\n", type, mode);
      CHECK(same);
    }
  }
  CHECK(warm >= 8); /* and the Vinyl, whose warm-up is not a latency */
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

/* One sample too large for the curve to square leaves the limiter working:
 * that frame is silent, and once the limiter has let the spike go at its own
 * release, the tone is limited as before. */
static void test_vinyl_limiter_survives_a_huge_sample(void) {
  printf("test_vinyl_limiter_survives_a_huge_sample\n");
  static le_lx_vinyl v;
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_VINYL, p);
  p[0] = 1.0f;
  le_lx_vinyl_prepare(&v, 48000.0f, p, 1);
  int bad = 0;
  double before = 0.0;
  double after = 0.0;
  int back = -1; /* the first frame of the tone heard again */
  for (int i = 0; i < 600000; ++i) {
    if (i % 64 == 0) le_lx_vinyl_begin(&v);
    float l = (float)(0.9 * sin(2.0 * M_PI * 1000.0 * i / 48000.0));
    if (i == 24000) l = 1e20f;
    float r = i == 24000 ? 0.0f : l; /* the two sides apart */
    le_lx_vinyl_tick(&v, &l, &r);
    if (!isfinite(l) || !isfinite(r)) ++bad;
    if (i > 12000 && i < 24000) before = fmax(before, fabs((double)l));
    if (i > 25000 && back < 0 && fabsf(l) > 0.4f) back = i;
    if (i > 552000) after = fmax(after, fabs((double)l));
  }
  printf("  non-finite frames %d; peak %.3f before, %.3f 11 s after, heard "
         "again after %.1f s\n", bad, before, after,
         back < 0 ? -1.0 : (back - 24000) / 48000.0);
  CHECK(bad == 0);
  CHECK(before > 0.4 && after > 0.4 && after <= 0.5001);
}

static void run_color_tests(void) {
  test_color_matches_the_reference();
  test_color_holds_level_at_every_rate();
  test_color_generators();
  test_fx_owner_ids_differ();
  test_color_seeds_are_apart();
  test_degrade_swept_to_the_top_plays_as_fresh();
  test_degrade_prints_as_it_plays_after_a_sweep();
  test_degrade_renders_as_it_plays_after_a_sweep();
  test_degrade_huge_input_keeps_its_period();
  test_degrade_at_96k_sounds_as_48k();
  test_vinyl_is_high_passed();
  test_vinyl_drive_and_freq_glide();
  test_vinyl_starts_at_its_settings();
  test_fx_warms_up_on_its_input_choice();
  test_vinyl_bed_follows_the_input();
  test_vinyl_limiter_survives_a_huge_sample();
}
