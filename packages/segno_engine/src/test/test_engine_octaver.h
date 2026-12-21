/* Ed's Rack's Dual Octaver (SEG-207), sample for sample the Looper X's, and
 * the octaver on a mono pair. The Dual Octaver is checked against reference
 * renders generated at 48 kHz (test_engine_octaver_ref.inc). Included by
 * test_engine_core.c after the pitch tests, whose stimulus and runs it
 * reuses. */

#include "engine_fx_lx_octaver.h"
#include "test_engine_octaver_ref.inc"

#define DO_SR 48000
static int do_sr = DO_SR; /* the rate do_render runs at */

/* Each setting renders what the reference renders, to the bit: Octave 1
 * down alone, Octave 2 down alone, both up at half mix, both down mixed,
 * and Octave 2 up alone. The sides are the same, as their inputs are. */
static void test_dual_octaver_matches_the_reference(void) {
  printf("test_dual_octaver_matches_the_reference\n");
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int m = 0; m < 5; ++m) {
    float p[LE_FX_PARAMS];
    pitch_dual_params(p, OCTAVER_REF[m]);
    pitch_run(LE_FX_DUAL_OCTAVER, p, PITCH_SR, x, l, r, n);
    double db;
    const int miss = pitch_ref_misses(l, OCTAVER_REF_OUT[m], &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
    CHECK(memcmp(l, r, sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  free(l);
  free(r);
}

/* With the sides different, both voices' right reads where the left
 * does. */
static void test_dual_octaver_right_follows_the_left(void) {
  printf("test_dual_octaver_right_follows_the_left\n");
  float p[LE_FX_PARAMS];
  pitch_dual_params(p, OCTAVER_REF[2]);
  pitch_check_sides(LE_FX_DUAL_OCTAVER, p, OCTAVER_SIDES_OUT[0]);
}

/* Moved while it plays, through the chain: the levels and the mix glide, one
 * move interrupting the glides before it, and high mode changes both ratios
 * at once, as the reference's do, to the bit. */
static void test_dual_octaver_moves_as_the_reference(void) {
  printf("test_dual_octaver_moves_as_the_reference\n");
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_DUAL_OCTAVER};
  le_fx_state* fx = dyn_state(LE_FX_DUAL_OCTAVER, PITCH_SR);
  fx->clocked = 1;
  int m = 0;
  for (int i = 0; i < n; ++i) {
    if (m < 6 && i == OCTAVER_REF_MOVES[m].at) {
      pitch_dual_params(params[0], OCTAVER_REF_MOVES[m++].v);
    }
    fx->clock = (uint32_t)i;
    float l = x[i], r = x[i];
    fx_apply_chain(fx, PITCH_SR, PITCH_SR, &l, &r, 1, types, params, NULL);
    y[i] = l;
  }
  dyn_free(fx);
  double db;
  const int miss = pitch_ref_misses(y, OCTAVER_REF_OUT[5], &db);
  printf("  %d of %d frames differ (%.1f dB)\n", miss, PITCH_REF_N, db);
  CHECK(miss == 0);
  free(x);
  free(y);
}

/* ---- On bass, at every rate ---- */

/* The amplitude of [hz] in [y] over [n] frames. */
static double do_amp(const float* y, int n, double hz) {
  double c = 0.0, s = 0.0, w = 0.0;
  for (int i = 0; i < n; ++i) {
    const double h = 0.5 - 0.5 * cos(2.0 * 3.14159265358979 * i / (n - 1));
    const double ph = 2.0 * 3.14159265358979 * hz * i / do_sr;
    c += y[i] * h * cos(ph);
    s += y[i] * h * sin(ph);
    w += h;
  }
  return 2.0 * sqrt(c * c + s * s) / w;
}

/* A tone through the Dual Octaver at [p]: harmonics 1 to 10 of [hz] at 1/k,
 * peaking near -12 dBFS; the level at [hz] / [div] over the second second,
 * in dB against the input's fundamental. */
static double do_bass_level(const float* p, double hz, double div) {
  const int n = 2 * do_sr;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) {
    const double t = 2.0 * 3.14159265358979 * hz * i / do_sr;
    double v = 0.0;
    for (int k = 1; k <= 10; ++k) v += sin(k * t) / k;
    x[i] = (float)(0.14 * v);
  }
  pitch_run(LE_FX_DUAL_OCTAVER, p, do_sr, x, y, NULL, n);
  const double db =
      20.0 * log10(do_amp(y + do_sr, do_sr, hz / div) / 0.14 + 1e-12);
  free(x);
  free(y);
  return db;
}

/* The down voices hold their level on bass at each rate the app runs at:
 * the phase vocoder alone lost 25 to 39 dB at 96 kHz (SEG-12). Below about
 * 60 Hz the Looper X shifts nothing, and neither does this. */
static void test_dual_octaver_holds_bass_at_every_rate(void) {
  printf("test_dual_octaver_holds_bass_at_every_rate\n");
  static const int rates[3] = {44100, 48000, 96000};
  static const double hz[2] = {82.41, 110.0};
  const float oct1[LE_FX_PARAMS] = {0.0f, 1.0f, 1.0f, 0.0f};
  const float oct2[LE_FX_PARAMS] = {0.0f, 0.0f, 1.0f, 1.0f};
  for (int k = 0; k < 2; ++k) {
    for (int r = 0; r < 3; ++r) {
      do_sr = rates[r];
      const double d1 = do_bass_level(oct1, hz[k], 2.0);
      const double d2 = do_bass_level(oct2, hz[k], 4.0);
      printf("  %5.1f Hz at %d: Octave 1 %+5.1f dB, Octave 2 %+5.1f\n", hz[k],
             do_sr, d1, d2);
      CHECK(fabs(d1) < 0.5);
      CHECK(fabs(d2) < 1.0);
    }
  }
  do_sr = DO_SR;
}

/* ---- Steady under a small change ---- */

static void do_render_notes(const float* p, int noisy, float* y, int n) {
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  static const double hz[4] = {110.0, 146.83, 196.0, 246.94};
  uint32_t seed = 1580u;
  for (int i = 0; i < n; ++i) {
    double x = 0.0;
    for (int k = 0; k < 4; ++k) {
      const double t = (double)i / do_sr - 0.1 - 0.4 * k;
      if (t < 0.0 || t >= 0.6) continue;
      double v = 0.0;
      for (int h = 1; h <= 10; ++h) {
        v += sin(2.0 * 3.14159265358979 * hz[k] * h * t) / h;
      }
      x += 0.1 * (t < 0.002 ? t / 0.002 : 1.0) * exp(-t / 0.25) * v;
    }
    seed = seed * 1664525u + 1013904223u;
    if (noisy && x != 0.0) {
      x += 1e-5 * ((double)(seed >> 8) / 8388608.0 - 1.0);
    }
    in[i] = (float)x;
  }
  pitch_run(LE_FX_DUAL_OCTAVER, p, do_sr, in, y, NULL, n);
  free(in);
}

/* How far the noise moves [p]'s level at do_sr: the 98th percentile of
 * the windows' change, in dB, and the most in [most]. */
static float do_noise_moves(const float* p, float* most) {
  const int n = 2 * do_sr;
  const int win = do_sr / 50;
  const int hop = do_sr / 200;
  const int nf = (n - win) / hop;
  float* a = (float*)malloc(sizeof(float) * (size_t)n);
  float* b = (float*)malloc(sizeof(float) * (size_t)n);
  float* la = (float*)malloc(sizeof(float) * (size_t)nf);
  float* lb = (float*)malloc(sizeof(float) * (size_t)nf);
  float* d = (float*)malloc(sizeof(float) * (size_t)nf);
  CHECK(a != NULL && b != NULL && la != NULL && lb != NULL && d != NULL);
  do_render_notes(p, 0, a, n);
  do_render_notes(p, 1, b, n);
  float top = -400.0f;
  for (int f = 0; f < nf; ++f) {
    double ea = 0.0;
    double eb = 0.0;
    for (int i = 0; i < win; ++i) {
      const double w = 0.5 - 0.5 * cos(2.0 * 3.14159265358979 * i / win);
      ea += w * a[f * hop + i] * a[f * hop + i];
      eb += w * b[f * hop + i] * b[f * hop + i];
    }
    la[f] = (float)(10.0 * log10(ea + 1e-30));
    lb[f] = (float)(10.0 * log10(eb + 1e-30));
    if (la[f] > top) top = la[f];
  }
  int m = 0;
  for (int f = 0; f < nf; ++f) {
    if (la[f] > top - 40.0f) d[m++] = fabsf(lb[f] - la[f]);
  }
  qsort(d, (size_t)m, sizeof(float), cmp_float);
  const float p98 = d[(int)ceil(0.98 * m) - 1];
  *most = d[m - 1];
  free(a);
  free(b);
  free(la);
  free(lb);
  free(d);
  return p98;
}

/* Both voices together hold their level under a change far below hearing
 * (SEG-86): harmonic notes from 110 to 247 Hz with -100 dB of noise added
 * while they sound. The phase vocoder's two voices summed at a phase that
 * moved with the noise: 0.6 to 3.8 dB of level. */
static void test_dual_octaver_is_steady(void) {
  printf("test_dual_octaver_is_steady\n");
  static const float ps[3][LE_FX_PARAMS] = {
      {0.0f, 1.0f, 1.0f, 0.6f}, /* Bass Octave Layer */
      {1.0f, 1.0f, 1.0f, 0.6f}, /* the same in high mode */
      {0.0f, 0.0f, 1.0f, 1.0f}, /* Octave 2 alone */
  };
  static const int rates[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    for (int i = 0; i < 3; ++i) {
      do_sr = rates[i];
      float most = 0.0f;
      const float p98 = do_noise_moves(ps[k], &most);
      printf("  setting %d at %d: the noise moves the level %.3f dB (98th "
             "percentile), at most %.3f\n",
             k, do_sr, p98, most);
      CHECK(p98 < 0.05f);
    }
  }
  do_sr = DO_SR;
}

/* ---- The octaver on a mono pair ---- */

/* #1914: on a mono pair the octaver runs its left channel alone
 * (le_oct_run_pair). Two chains on the same input, one free to do so and one
 * held to both channels (le_fx_test_oct_stereo), must give the same output
 * bit for bit, through a landing on the mono run (which keeps it), a setting
 * change, a stereo stretch that ends it (the right's state brought up to the
 * left's), a landing after it (the channels now differ, so the slot stays
 * on both), and a retype to Smart Tune. */
static int do_mono_bits(float a, float b) {
  uint32_t x, y;
  memcpy(&x, &a, 4);
  memcpy(&y, &b, 4);
  return x == y;
}

static le_fx_state* do_mono_state(int32_t type) {
  le_fx_state* fx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
  CHECK(fx != NULL);
  for (int s = 0; s < LE_FX_MAX; ++s) le_fx_enable_seed_settled(fx, s);
  CHECK(le_fx_prepare(fx, 0, type, DO_SR) == LE_OK);
  /* Smart Tune, a kind off the octaver's kernel, lands on the slot later. */
  CHECK(le_fx_prepare(fx, 0, LE_FX_SMART_TUNE, DO_SR) == LE_OK);
  le_fx_entry_reset(fx, 0, type);
  fx->clocked = 1;
  return fx;
}

static void do_mono_pair_kind(int32_t type, const float* p0, const float* p1,
                              const char* name) {
  le_fx_state* a = do_mono_state(type);
  le_fx_state* b = do_mono_state(type);
  int32_t types[LE_FX_MAX];
  float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  memset(params, 0, sizeof(params));
  types[0] = type;
  for (int q = 0; q < LE_FX_PARAMS; ++q) params[0][q] = p0[q];
  const int n = 4 * DO_SR;
  int differ = 0, mono_before = 0, mono_after_landing = 0, mono_late = 0;
  uint32_t seed = 12345u;
  for (int i = 0; i < n; ++i) {
    const double t = (double)i / DO_SR;
    float x = 0.0f;
    static const double hz[3] = {98.0, 146.83, 220.0};
    for (int k = 0; k < 3; ++k) {
      x += (float)(0.08 * sin(2.0 * 3.14159265358979 * hz[k] * (k + 1) * t));
    }
    seed = seed * 1664525u + 1013904223u;
    x += (float)((int32_t)(seed >> 8) - (1 << 23)) * 1e-9f;
    /* 2.5 to 3 s: a stereo pair, which ends the mono run. */
    const float xr = t >= 2.5 && t < 3.0 ? 0.5f * x : x;
    if (i == DO_SR || i == 3 * DO_SR) { /* a landing (an enable edge) */
      le_fx_entry_reset(a, 0, type);
      le_fx_entry_reset(b, 0, type);
    }
    if (i == 3 * DO_SR / 2) { /* a setting change: a switch or a mode */
      for (int q = 0; q < LE_FX_PARAMS; ++q) params[0][q] = p1[q];
    }
    if (i == 7 * DO_SR / 2) { /* a retype to a kind off the kernel */
      types[0] = LE_FX_SMART_TUNE;
      le_fx_defaults(LE_FX_SMART_TUNE, params[0]);
      le_fx_entry_reset(a, 0, LE_FX_SMART_TUNE);
      le_fx_entry_reset(b, 0, LE_FX_SMART_TUNE);
    }
    a->clock = (uint32_t)i;
    b->clock = (uint32_t)i;
    float al = x, ar = xr, bl = x, br = xr;
    fx_apply_chain(a, DO_SR, DO_SR, &al, &ar, 1, types, params, NULL);
    le_fx_test_oct_stereo = 1;
    fx_apply_chain(b, DO_SR, DO_SR, &bl, &br, 1, types, params, NULL);
    le_fx_test_oct_stereo = 0;
    if (!do_mono_bits(al, bl) || !do_mono_bits(ar, br)) ++differ;
    if (a->oct_mono[0] == LE_OCT_MONO) {
      if (t < 1.0) ++mono_before;
      if (t >= 1.0 && t < 2.5) ++mono_after_landing;
      if (t >= 2.5) ++mono_late;
    }
  }
  printf("  %s: %d samples differ; mono %.2f s before the landing, %.2f s "
         "after it, %.2f s after the stereo stretch\n",
         name, differ, (double)mono_before / DO_SR,
         (double)mono_after_landing / DO_SR, (double)mono_late / DO_SR);
  CHECK(differ == 0);
  CHECK(mono_before > DO_SR * 9 / 10); /* the path under test ran */
  CHECK(mono_after_landing == DO_SR * 3 / 2); /* the landing kept it */
  CHECK(mono_late == 0); /* the channels differ from the stretch on */
  CHECK(a->oct_mono[0] == LE_OCT_STEREO); /* left with the kernel */
  le_fx_state_free_buffers(a);
  le_fx_state_free_buffers(b);
  free(a);
  free(b);
}

static void test_octaver_mono_pair_matches_stereo(void) {
  printf("test_octaver_mono_pair_matches_stereo\n");
  /* The Octaver from its phase vocoder to PSOLA (a mode switch's dip). */
  float o0[LE_FX_PARAMS], o1[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_OCTAVER, o0);
  le_fx_defaults(LE_FX_OCTAVER, o1);
  o1[3] = 1.0f;
  do_mono_pair_kind(LE_FX_OCTAVER, o0, o1, "Octaver");
}

static void run_octaver_tests(void) {
  test_dual_octaver_matches_the_reference();
  test_dual_octaver_right_follows_the_left();
  test_dual_octaver_moves_as_the_reference();
  test_dual_octaver_holds_bass_at_every_rate();
  test_dual_octaver_is_steady();
  test_octaver_mono_pair_matches_stereo();
}
