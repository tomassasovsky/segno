/* The lo-fi kinds (#887 part 7): Vinyl, Degrade and LPF, against the
 * Looper X's Phase 0 gap captures (#1445,
 * docs/plan/2026-10-23-looperx-gaps-measured.md). Included by
 * test_engine_core.c after the drive tests, whose helpers it reuses
 * (dyn_setting, dyn_run, dyn_state, dyn_free, eq_measured_db). */

/* The response at [hz] of [type] at [p], from a small impulse (the curves
 * stay linear), in dB. */
static double lofi_db(int32_t type, const float* p, int sr, double hz) {
  const int n = 1 << 15;
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* h = (float*)calloc((size_t)n, sizeof(float));
  in[0] = 1e-3f;
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, h, NULL, n, &clock);
  dyn_free(fx);
  const double db = eq_measured_db(h, n, hz, sr) + 60.0;
  free(in);
  free(h);
  return db;
}

/* A [hz] sine of peak [amp] through [type] at [p] for [n] samples at [sr];
 * the output's left side, which the caller frees. */
static float* lofi_tone(int32_t type, const float* p, int sr, double hz,
                        double amp, int n) {
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) in[i] = (float)(amp * sin(2.0 * M_PI * hz * i / sr));
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  free(in);
  return out;
}

/* The amplitude of [y]'s component at [hz] over [len] samples from [from]
 * (whole cycles), or its mean at 0 Hz. */
static double lofi_amp(const float* y, int from, int len, double hz, int sr) {
  double re = 0.0;
  double im = 0.0;
  for (int i = from; i < from + len; ++i) {
    re += y[i] * cos(2.0 * M_PI * hz * i / sr);
    im += y[i] * sin(2.0 * M_PI * hz * i / sr);
  }
  return hz == 0.0 ? re / len : 2.0 * sqrt(re * re + im * im) / len;
}

/* The response of [type] at [p] at each of [hz] (count [m]) to white
 * Gaussian noise at -24 dBFS RMS, the Method's stimulus, in dB into [db]:
 * the cross-spectrum over the input's (Hann windows of 8192, half
 * overlapped, over 4 s after the first). Where the kind saturates at that
 * level, this is what the Looper X's noise responses read. */
static void lofi_noise_db(int32_t type, const float* p, int sr,
                          const double* hz, int m, double* db) {
  const int n = 5 * sr;
  const int w = 8192;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  const double rms = pow(10.0, -24.0 / 20.0);
  uint32_t s = 0x2545F491u;
  for (int i = 0; i < n; i += 2) {
    /* Box-Muller on two xorshift32 draws in (0, 1]. */
    double u[2];
    for (int j = 0; j < 2; ++j) {
      s ^= s << 13;
      s ^= s >> 17;
      s ^= s << 5;
      u[j] = ((double)s + 1.0) / 4294967296.0;
    }
    const double r = rms * sqrt(-2.0 * log(u[0]));
    in[i] = (float)(r * cos(2.0 * M_PI * u[1]));
    if (i + 1 < n) in[i + 1] = (float)(r * sin(2.0 * M_PI * u[1]));
  }
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  for (int k = 0; k < m; ++k) {
    double xy_re = 0.0;
    double xy_im = 0.0;
    double xx = 0.0;
    for (int a = sr; a + w <= n; a += w / 2) {
      double xr = 0.0, xi = 0.0, yr = 0.0, yi = 0.0;
      for (int i = 0; i < w; ++i) {
        const double win = 0.5 - 0.5 * cos(2.0 * M_PI * i / w);
        const double ph = 2.0 * M_PI * hz[k] * i / sr;
        const double c = cos(ph) * win;
        const double sn = sin(ph) * win;
        xr += in[a + i] * c;
        xi -= in[a + i] * sn;
        yr += out[a + i] * c;
        yi -= out[a + i] * sn;
      }
      /* conj(X) Y */
      xy_re += xr * yr + xi * yi;
      xy_im += xr * yi - xi * yr;
      xx += xr * xr + xi * xi;
    }
    db[k] = 20.0 * log10(sqrt(xy_re * xy_re + xy_im * xy_im) / xx);
  }
  free(in);
  free(out);
}

/* ---- Vinyl ---- */

/* The vinyl's ladder (#1445): a 1 kHz tone at -30 and -12 dBFS, against the
 * Looper X's fundamental, DC and 2nd and 4th harmonics, each over the
 * tone's amplitude, at Drive 0, 40 (Freq 251, 50, 1256 and 5000 Hz) and
 * 100 %, and the limiter's hold at 0 dBFS. */
static void test_vinyl_drive(void) {
  printf("test_vinyl_drive\n");
  const int sr = 48000;
  const int n = sr / 2;
  const int from = sr / 4;
  const int len = sr / 5;
  /* drive, Freq, dBFS, then the capture's H1, DC, H2, H4 over A. */
  const double cases[][8] = {
      {0.0, 251, -12, 0.500, 0.0, 0.0, 0.0},
      {0.4, 251, -30, 0.500, 0.439, 0.307, 0.053},
      {0.4, 251, -12, 0.500, 0.739, 0.607, 0.053},
      {0.4, 50, -30, 0.500, 0.425, 0.296, 0.051},
      {0.4, 1256, -30, 0.500, 0.324, 0.224, 0.040},
      {0.4, 5000, -30, 0.500, 0.016, 0.010, 0.002},
      {1.0, 251, -30, 0.500, 2.746, 1.920, 0.329},
      /* Limited: everything scales down together. */
      {0.4, 251, -6, 0.201, 0.0, 0.0, 0.0},
      {0.4, 251, 0, 0.065, 0.0, 0.0, 0.0},
      {1.0, 251, -12, 0.114, 0.0, 0.0, 0.0},
  };
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = (float)cases[c][0];
    p[1] = dyn_setting(LE_FX_VINYL, 1, cases[c][1]);
    p[2] = 0.0f;
    p[3] = 0.9f;
    const double a = pow(10.0, cases[c][2] / 20.0);
    float* y = lofi_tone(LE_FX_VINYL, p, sr, 1000.0, a, n);
    const double h1 = lofi_amp(y, from, len, 1000.0, sr) / a;
    const double dc = lofi_amp(y, from, len, 0.0, sr) / a;
    const double h2 = lofi_amp(y, from, len, 2000.0, sr) / a;
    const double h4 = lofi_amp(y, from, len, 4000.0, sr) / a;
    printf("  drive %.0f %%, %4.0f Hz, %3.0f dBFS: H1 %.3f (%.3f) DC %.3f (%.3f) "
           "H2 %.3f (%.3f) H4 %.4f (%.4f)\n",
           100 * cases[c][0], cases[c][1], cases[c][2], h1, cases[c][3], dc,
           cases[c][4], h2, cases[c][5], h4, cases[c][6]);
    if (cases[c][4] == 0.0 && cases[c][0] > 0.0) {
      /* Limited: the fundamental within 15 %. */
      CHECK(fabs(h1 / cases[c][3] - 1.0) < 0.15);
    } else {
      CHECK(fabs(h1 - cases[c][3]) < 0.005);
      /* The rectifier's DC stays in, as the Looper X's does (SEG-130). */
      CHECK(fabs(dc - cases[c][4]) < 0.06 * cases[c][4] + 0.005);
      CHECK(fabs(h2 - cases[c][5]) < 0.06 * cases[c][5] + 0.005);
      CHECK(fabs(h4 - cases[c][6]) < 0.12 * cases[c][6] + 0.002);
    }
    free(y);
  }
}

/* The vinyl adds no latency (SEG-130): at Drive 0 it passes half its
 * input on the same frame, flat to 16 kHz, at every rate. */
static void test_vinyl_no_latency(void) {
  printf("test_vinyl_no_latency\n");
  const int rates[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    const int sr = rates[k];
    float p[LE_FX_PARAMS] = {0};
    p[1] = dyn_setting(LE_FX_VINYL, 1, 251.0);
    p[3] = 0.9f;
    const int n = 4096;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* h = (float*)calloc((size_t)n, sizeof(float));
    in[0] = 1e-3f;
    le_fx_state* fx = dyn_state(LE_FX_VINYL, sr);
    const int lat = le_fx_added_latency(fx, 0, LE_FX_VINYL, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_VINYL, p, sr, in, h, NULL, n, &clock);
    dyn_free(fx);
    int peak = 0;
    for (int i = 1; i < n; ++i) {
      if (fabsf(h[i]) > fabsf(h[peak])) peak = i;
    }
    const double at1k = lofi_db(LE_FX_VINYL, p, sr, 1000.0);
    const double at16k = lofi_db(LE_FX_VINYL, p, sr, 16000.0);
    printf("  %d Hz: latency %d, impulse at %d, 1 kHz %.3f dB, 16 kHz %.3f dB\n",
           sr, lat, peak, at1k, at16k);
    CHECK(lat == 0);
    CHECK(peak == 0);
    CHECK(fabs(at1k + 6.0206) < 0.02);
    CHECK(fabs(at16k - at1k) < 0.1);
    free(in);
    free(h);
  }
}

/* The limiter's recovery after a loud tone stops (#1445): the Looper X's
 * gain was 0.229 under the tone, 0.458 100 ms after it and 0.842 after
 * 280 ms, at Drive 100 %. */
static void test_vinyl_limiter_release(void) {
  printf("test_vinyl_limiter_release\n");
  const int sr = 48000;
  const int n = sr;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  /* -12 dBFS for 0.5 s, then -48 dBFS: the quiet tone reads the gain. */
  for (int i = 0; i < n; ++i) {
    const double a = i < sr / 2 ? 0.2512 : 0.003981;
    in[i] = (float)(a * sin(2.0 * M_PI * 1000.0 * i / sr));
  }
  float p[LE_FX_PARAMS] = {0};
  p[0] = 1.0f;
  p[1] = dyn_setting(LE_FX_VINYL, 1, 251.0);
  p[3] = 0.9f;
  le_fx_state* fx = dyn_state(LE_FX_VINYL, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_VINYL, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  const double want[3][2] = {{-0.02, 0.229}, {0.10, 0.458}, {0.28, 0.842}};
  for (int k = 0; k < 3; ++k) {
    const int at = sr / 2 + (int)(want[k][0] * sr) - 240;
    const double a = k == 0 ? 0.2512 : 0.003981;
    /* Read under a Hann window: once the loud tone stops, the rectifier's
     * DC moves with the limiter's gain, a slow swing the plain correlation
     * would mix into the quiet tone. */
    double re = 0.0, im = 0.0, wsum = 0.0;
    for (int i = 0; i < 480; ++i) {
      const double w = 0.5 - 0.5 * cos(2.0 * M_PI * (i + 0.5) / 480.0);
      const double ph = 2.0 * M_PI * 1000.0 * (at + i) / sr;
      re += w * out[at + i] * cos(ph);
      im += w * out[at + i] * sin(ph);
      wsum += w;
    }
    const double g = 2.0 * sqrt(re * re + im * im) / wsum / a / 0.5;
    printf("  %+.2f s: gain %.3f (capture %.3f)\n", want[k][0], g, want[k][1]);
    CHECK(fabs(g - want[k][1]) < 0.06);
  }
  free(in);
  free(out);
}

/* ---- Degrade ---- */

/* The held path's response, from tones, against the Looper X's (#1445):
 * at 1 kHz from its 1 kHz tone, elsewhere from its noise responses (which
 * the hold's images ripple by a few dB). Filter 0 % at holds of 5000 and
 * 1581 Hz is the steep low-pass at 0.194 of the hold; Filter 50 % has moved
 * it up past 1 kHz; Filter 100 % is no filter. The Looper X's hold droops
 * less than a sample-and-hold does (-3.1 dB at 1 kHz on a 1581 Hz hold,
 * against -6.8). The hold puts images at the hold rate +- 1 kHz. At 0 %
 * mix the degrade is the identity. */
static void test_degrade(void) {
  printf("test_degrade\n");
  const int sr = 48000;
  const int n = sr / 2;
  const int from = sr / 5;
  const int len = sr / 4;
  /* hold, filter, tone, capture dB, tolerance */
  const double cases[][5] = {
      {5000, 0.0, 400, 2.6, 2.5},    {5000, 0.0, 1000, 3.13, 0.6},
      {5000, 0.0, 1400, -13.7, 5.0}, {5000, 0.0, 2000, -26.4, 2.0},
      {5000, 0.0, 3000, -44.6, 2.0}, {1581, 0.0, 500, -15.2, 2.0},
      {1581, 0.0, 1000, -47.6, 1.5}, {5000, 0.5, 1000, 0.79, 1.5},
      {5000, 1.0, 1000, 0.06, 1.0},  {1581, 1.0, 1000, -3.06, 4.0},
  };
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_DEGRADE, 0, cases[c][0]);
    p[1] = (float)cases[c][1];
    p[2] = 1.0f;
    float* y = lofi_tone(LE_FX_DEGRADE, p, sr, cases[c][2], 0.25, n);
    const double got = 20.0 * log10(lofi_amp(y, from, len, cases[c][2], sr) / 0.25);
    printf("  hold %4.0f Hz, filter %3.0f %%, %4.0f Hz: %6.1f dB (capture %6.1f)\n",
           cases[c][0], 100 * cases[c][1], cases[c][2], got, cases[c][3]);
    CHECK(fabs(got - cases[c][3]) < cases[c][4]);
    free(y);
  }
  /* The images of a 1 kHz tone held at 5000 Hz, no filter: at 4 and 6 kHz,
   * 12 to 17 dB under the tone (the capture). */
  {
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_DEGRADE, 0, 5000.0);
    p[1] = 1.0f;
    p[2] = 1.0f;
    float* y = lofi_tone(LE_FX_DEGRADE, p, sr, 1000.0, 0.25, n);
    const double h = lofi_amp(y, from, len, 1000.0, sr);
    const double lo = 20.0 * log10(lofi_amp(y, from, len, 4000.0, sr) / h);
    const double hi = 20.0 * log10(lofi_amp(y, from, len, 6000.0, sr) / h);
    printf("  images %.1f and %.1f dBc\n", lo, hi);
    CHECK(lo > -18.0 && lo < -11.0 && hi > -18.0 && hi < -11.0);
    free(y);
  }
  /* 0 % mix: the identity. */
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) in[i] = 0.5f * sinf(2.0f * (float)M_PI * 3000.0f * i / sr);
  float p[LE_FX_PARAMS] = {0};
  p[0] = dyn_setting(LE_FX_DEGRADE, 0, 4000.0);
  p[1] = 0.0f;
  p[2] = 0.0f;
  le_fx_state* fx = dyn_state(LE_FX_DEGRADE, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_DEGRADE, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  for (int i = 0; i < n; ++i) CHECK(out[i] == in[i]);
  free(in);
  free(out);
}

/* The Degrade reports no latency at 44.1 and 48 kHz (SEG-130): its
 * anti-aliased hold runs 8 frames behind the dry, as the Looper X's does,
 * so a mix of the two is the Looper X's mix. Not holding (50 kHz) and with
 * the filter off, its impulse comes out 8 frames late. At 96 kHz it runs at
 * 48 kHz between half-bands and reports their latency; the hold's 8 frames
 * are 16 there. */
static void test_degrade_no_latency(void) {
  printf("test_degrade_no_latency\n");
  const int rates[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    const int sr = rates[k];
    float p[LE_FX_PARAMS] = {0};
    p[0] = 1.0f; /* 50 kHz */
    p[1] = 1.0f;
    p[2] = 1.0f;
    const int n = 4096;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* h = (float*)calloc((size_t)n, sizeof(float));
    in[0] = 1e-3f;
    le_fx_state* fx = dyn_state(LE_FX_DEGRADE, sr);
    const int lat = le_fx_added_latency(fx, 0, LE_FX_DEGRADE, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_DEGRADE, p, sr, in, h, NULL, n, &clock);
    dyn_free(fx);
    int peak = 0;
    for (int i = 1; i < n; ++i) {
      if (fabsf(h[i]) > fabsf(h[peak])) peak = i;
    }
    printf("  %d Hz: latency %d, impulse at %d\n", sr, lat, peak);
    if (sr == 96000) {
      CHECK(lat > 0);
      CHECK(abs(peak - (lat + 16)) <= 1);
    } else {
      CHECK(lat == 0);
      CHECK(peak == 8);
    }
    free(in);
    free(h);
  }
}

/* ---- LPF ----
 *
 * The LPF that matches the Looper X's (engine_fx_lx_vf.c, SEG-123; its
 * renders against the reference are test_lpf_matches_the_reference), here
 * against
 * what the pedal itself measured. */

/* The LPF's response at [hz] at [p], from a small impulse a tenth of a
 * second in, once the filter's coefficient has ramped from its start onto
 * the cutoff (the Looper X's starts at 0.45, near 20 kHz), in dB. */
static double lpf_db(const float* p, int sr, double hz) {
  const int d = sr / 10;
  const int n = d + (1 << 15);
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* h = (float*)calloc((size_t)n, sizeof(float));
  in[d] = 1e-3f;
  le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_LPF, p, sr, in, h, NULL, n, &clock);
  dyn_free(fx);
  const double db = eq_measured_db(h + d, 1 << 15, hz, sr) + 60.0;
  free(in);
  free(h);
  return db;
}

/* At 44.1, 48 and 96 kHz the LPF reports no latency, and none hides in
 * it: an impulse's response peaks the same time after it at each rate (the
 * low-pass's own delay, under a fifth of a millisecond at 5 kHz), nothing
 * comes before it; and at 100 % resonance it rings at the same level at 48
 * and 96 kHz. */
static void test_lpf_rates(void) {
  printf("test_lpf_rates\n");
  const int rates[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    const int sr = rates[k];
    float p[LE_FX_PARAMS] = {0};
    p[0] = 0.8f;
    p[1] = 0.2f;
    const int n = sr / 5;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* h = (float*)calloc((size_t)n, sizeof(float));
    const int at = sr / 10;
    in[at] = 0.1f;
    le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
    CHECK(le_fx_added_latency(fx, 0, LE_FX_LPF, sr) == 0);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_LPF, p, sr, in, h, NULL, n, &clock);
    dyn_free(fx);
    for (int i = at - 32; i < at; ++i) CHECK(fabsf(h[i]) < 1e-6f);
    int peak = at;
    for (int i = at; i < n; ++i) {
      if (fabsf(h[i]) > fabsf(h[peak])) peak = i;
    }
    const double ms = 1000.0 * (peak - at) / sr;
    printf("  %d Hz: latency 0, the impulse's peak %.3f ms after it\n", sr, ms);
    CHECK(ms < 0.2);
    free(in);
    free(h);
  }
  double peak_at[2];
  for (int k = 0; k < 2; ++k) {
    const int sr = k == 0 ? 48000 : 96000;
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_LPF, 0, 632.0);
    p[1] = 1.0f;
    const int n = 2 * sr;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* out = (float*)calloc((size_t)n, sizeof(float));
    le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_LPF, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    float pk = 0.0f;
    for (int i = n / 2; i < n; ++i) pk = fabsf(out[i]) > pk ? fabsf(out[i]) : pk;
    peak_at[k] = pk;
    free(in);
    free(out);
  }
  printf("  ringing: peak %.3f at 48 kHz, %.3f at 96 kHz\n", peak_at[0],
         peak_at[1]);
  CHECK(peak_at[0] > 0.1 && fabs(peak_at[1] - peak_at[0]) < 0.05 * peak_at[0]);
}

/* The filter against the Looper X's noise responses (#1445) at the
 * cutoffs gC's screens show (#1888): 117, 647 and 3586 Hz at resonance 0 %
 * from a small impulse (at 0 % the ladder barely saturates), and 647 Hz at
 * 50.2 % from Gaussian noise at -24 dBFS RMS, as the capture was. That last
 * setting is s17rhy's, where the filter matches the pedal to -113 dB on its
 * uniform noise; this stimulus reads it 0.5 dB under the capture's reading
 * at 2 kHz, the deepest point. */
static void test_lpf_response(void) {
  printf("test_lpf_response\n");
  const int sr = 48000;
  /* cutoff, resonance, Hz, capture dB, tolerance */
  const double cases[][5] = {
      {647, 0.0, 20, -3.9, 0.4},     {647, 0.0, 50, -1.1, 0.4},
      {647, 0.0, 500, -5.6, 0.4},    {647, 0.0, 1000, -19.1, 0.4},
      {647, 0.0, 2000, -38.8, 0.4},  {117, 0.0, 100, -7.7, 0.5},
      {117, 0.0, 200, -21.9, 0.5},   {117, 0.0, 500, -49.3, 0.5},
      {3586, 0.0, 2000, -2.0, 0.6},  {3586, 0.0, 3000, -5.6, 1.2},
      {3586, 0.0, 4000, -10.1, 1.8}, {3586, 0.0, 5000, -15.0, 2.0},
  };
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_LPF, 0, cases[c][0]);
    p[1] = (float)cases[c][1];
    const double got = lpf_db(p, sr, cases[c][2]);
    printf("  %4.0f Hz, reso %2.0f %%, at %4.0f Hz: %6.1f dB (capture %6.1f)\n",
           cases[c][0], 100 * cases[c][1], cases[c][2], got, cases[c][3]);
    CHECK(fabs(got - cases[c][3]) < cases[c][4]);
  }
  /* 647 Hz, 50.2 %: Hz, capture dB, tolerance */
  const double res[4][3] = {
      {500, 7.9, 1.0}, {632, 5.3, 0.8}, {1000, -10.3, 0.4}, {2000, -31.0, 0.6}};
  float p[LE_FX_PARAMS] = {0};
  p[0] = dyn_setting(LE_FX_LPF, 0, 647.0);
  p[1] = 0.502f;
  double hz[4];
  double got[4];
  for (int k = 0; k < 4; ++k) hz[k] = res[k][0];
  lofi_noise_db(LE_FX_LPF, p, sr, hz, 4, got);
  for (int k = 0; k < 4; ++k) {
    printf("   647 Hz, reso 50 %%, at %4.0f Hz: %6.1f dB (capture %6.1f), noise\n",
           res[k][0], got[k], res[k][1]);
    CHECK(fabs(got[k] - res[k][1]) < res[k][2]);
  }
}

/* At 100 % resonance the ladder oscillates on its own: excited, it keeps
 * a sine in silence at the Looper X's pitch (644.5 Hz at 647 Hz shown and
 * 3575.5 Hz at 3586, gC's screens; #1888) and about its level (0.25 and
 * 0.28 peak). A loud
 * tone above the corner loses the resonance's lift at the Looper X's
 * levels (#1628). At the top of the range it is off: the identity. */
static void test_lpf_oscillates(void) {
  printf("test_lpf_oscillates\n");
  const int sr = 48000;
  const double want[2][3] = {{647, 644.5, 0.251}, {3586, 3575.5, 0.279}};
  for (int k = 0; k < 2; ++k) {
    const int n = sr;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* out = (float*)calloc((size_t)n, sizeof(float));
    in[0] = 0.1f;
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_LPF, 0, want[k][0]);
    p[1] = 1.0f;
    le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_LPF, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    /* The pitch from the first and last rising zero crossings of the
     * second half, each placed between its samples. */
    float peak = 0.0f;
    int ups = 0;
    double first = 0.0;
    double last = 0.0;
    for (int i = n / 2; i < n; ++i) {
      if (fabsf(out[i]) > peak) peak = fabsf(out[i]);
      if (out[i - 1] < 0.0f && out[i] >= 0.0f) {
        last = i - 1 + out[i - 1] / (double)(out[i - 1] - out[i]);
        if (ups++ == 0) first = last;
      }
    }
    const double hz = (ups - 1) / ((last - first) / sr);
    printf("  %4.0f Hz shown: %.1f Hz (capture %.1f), peak %.3f (capture %.3f)\n",
           want[k][0], hz, want[k][1], peak, want[k][2]);
    CHECK(fabs(hz / want[k][1] - 1.0) < 0.002);
    CHECK(peak > 0.22f && peak < 0.32f);
    CHECK(le_fx_entry_free_running(LE_FX_LPF, p, sr));
    free(in);
    free(out);
  }
  /* From digital silence it starts on its own, within about a second. */
  {
    const int n = 2 * sr;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* out = (float*)calloc((size_t)n, sizeof(float));
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_LPF, 0, 647.0);
    p[1] = 1.0f;
    le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_LPF, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    float peak = 0.0f;
    int at = -1;
    for (int i = 0; i < n; ++i) {
      if (fabsf(out[i]) > peak) peak = fabsf(out[i]);
      if (at < 0 && fabsf(out[i]) > 0.2f) at = i;
    }
    printf("  from silence: 0.2 reached at %.2f s, peak %.3f\n",
           at < 0 ? -1.0 : (double)at / sr, peak);
    CHECK(at >= 0 && at < (int)(1.5 * sr));
    CHECK(peak < 0.32f);
    free(in);
    free(out);
  }
  /* A filter that sat in silence until its state left it, then turned past
   * the oscillation point, starts on its own too. */
  {
    const int n = 3 * sr;
    le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
    fx->clocked = 1;
    static float params[LE_FX_MAX][LE_FX_PARAMS];
    const int32_t types[1] = {LE_FX_LPF};
    params[0][0] = dyn_setting(LE_FX_LPF, 0, 647.0);
    float peak = 0.0f;
    for (int i = 0; i < n; ++i) {
      params[0][1] = i < sr ? 0.0f : 1.0f;
      fx->clock = (uint32_t)i;
      float l = 0.0f;
      float r = 0.0f;
      fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
      if (i >= 2 * sr && fabsf(l) > peak) peak = fabsf(l);
    }
    dyn_free(fx);
    printf("  after 1 s of silence at 0 %%: peak %.3f a second after 100 %%\n", peak);
    CHECK(peak > 0.2f);
  }
  /* Level: a 1 kHz tone above the corner loses resonance with level as the
   * Looper X's does (#1628), at 647 Hz shown and 50.2 %, where gC (#1445)
   * and s17rhy (#1447) captured it. Before #1628 the kernel was 1.6 dB loud
   * at -12 dBFS and 2.7 dB loud at 0 dBFS. */
  const double lvl[3][2] = {{-48, -9.7}, {-12, -11.96}, {0, -17.1}};
  for (int k = 0; k < 3; ++k) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_LPF, 0, 647.0);
    p[1] = 0.502f;
    const double a = pow(10.0, lvl[k][0] / 20.0);
    float* y = lofi_tone(LE_FX_LPF, p, sr, 1000.0, a, sr / 2);
    const double got = 20.0 * log10(lofi_amp(y, sr / 5, sr / 4, 1000.0, sr) / a);
    printf("  1 kHz at %.0f dBFS: %.2f dB (capture %.2f)\n", lvl[k][0], got,
           lvl[k][1]);
    CHECK(fabs(got - lvl[k][1]) < 0.35);
    free(y);
  }
  /* Off at the top, as a fresh filter is: the identity, and its descriptor
   * says so; under the oscillation point it prints. */
  float p[LE_FX_PARAMS] = {0};
  CHECK(fxd_get(LE_FX_LPF, 0).flags & LE_FX_PARAM_OFF_AT_MAX);
  le_fx_defaults(LE_FX_LPF, p);
  CHECK(!le_fx_entry_free_running(LE_FX_LPF, p, sr));
  const int n = 512;
  float in[512];
  float out[512];
  for (int i = 0; i < n; ++i) in[i] = 0.4f * sinf(0.3f * (float)i);
  le_fx_state* fx = dyn_state(LE_FX_LPF, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_LPF, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  for (int i = 0; i < n; ++i) CHECK(out[i] == in[i]);
  p[0] = 0.5f;
  p[1] = 0.9f; /* dies away (test_lpf_rings) */
  CHECK(!le_fx_entry_free_running(LE_FX_LPF, p, sr));
  p[1] = 0.91f;
  CHECK(le_fx_entry_free_running(LE_FX_LPF, p, sr));
}

/* A vinyl at 0 % noise, a degrade that does not hold and an LPF under its
 * oscillation point print; with the noise up the lane stays live. */
static void test_lofi_cache(void) {
  printf("test_lofi_cache\n");
  for (int k = 0; k < 4; ++k) {
    const int32_t ty = k == 2 ? LE_FX_DEGRADE : k == 3 ? LE_FX_LPF : LE_FX_VINYL;
    le_engine* a = cache_engine(LE_CACHE_DEFAULT_CAP_BYTES);
    cache_record_loop(a, CACHE_LOOP, 1.0f);
    CHECK(le_engine_set_lane_fx(a, 0, 0, 0, ty) == LE_OK);
    if (k == 0) CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 2, 0.0f) == LE_OK);
    if (k == 3) {
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 0, 0.5f) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.5f) == LE_OK);
    }
    CHECK(le_engine_set_lane_fx_count(a, 0, 0, 1, 1) == LE_OK);
    drain(a);
    le_lane_cache_info info;
    le_engine_get_lane_cache(a, 0, 0, &info);
    pump_frames(a, 0.0f, CACHE_SETTLE);
    if (k == 1) {
      pump_frames(a, 0.0f, CACHE_LOOP);
      le_engine_get_lane_cache(a, 0, 0, &info);
      CHECK(info.state == LE_CACHE_GAVE_UP);
      CHECK(info.reason == LE_CACHE_REASON_FREE_RUNNING);
    } else {
      CHECK(cache_wait_state(a, 0, 0, LE_CACHE_CACHED, 3000));
    }
    le_engine_destroy(a);
  }
}

/* [y] through a 20-150 Hz band, the range a switched DC thumps in: two
 * Butterworth low-passes at 150 Hz, then two high-passes at 20 Hz. */
static void lofi_thump_band(const float* y, double* out, int n, int sr) {
  for (int i = 0; i < n; ++i) out[i] = y[i];
  for (int k = 0; k < 4; ++k) {
    const int hp = k >= 2;
    const double w0 = 2.0 * M_PI * (hp ? 20.0 : 150.0) / sr;
    const double al = sin(w0) / (2.0 * M_SQRT1_2);
    const double cw = cos(w0);
    const double a0 = 1.0 + al;
    const double b0 = (hp ? (1.0 + cw) : (1.0 - cw)) / 2.0 / a0;
    const double b1 = (hp ? -(1.0 + cw) : (1.0 - cw)) / a0;
    const double a1 = -2.0 * cw / a0;
    const double a2 = (1.0 - al) / a0;
    double x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0;
    for (int i = 0; i < n; ++i) {
      const double x = out[i];
      const double v = b0 * x + b1 * x1 + b0 * x2 - a1 * y1 - a2 * y2;
      x2 = x1;
      x1 = x;
      y2 = y1;
      y1 = v;
      out[i] = v;
    }
  }
}

/* Switching the vinyl on and off over a held tone (SEG-130). Its output
 * carries its rectifier's DC, as the Looper X's does, and a 5 ms crossfade
 * would switch that in and out as a thump. The chain fades what the vinyl
 * adds below LE_FX_LOW_HZ over LE_FX_LOW_FADE_MS instead, after warming
 * the kind for LE_FX_LOW_WARM_MS on an engage. Through a 20-150 Hz band
 * the switch stays 25 dB under a 5 ms crossfade of the same two signals,
 * and no sample steps further than that crossfade lets one. Warming, the
 * output is the input; once the fade in ends it is the kernel's to the
 * bit, and once the fade out ends the input's again. */
static void test_vinyl_switch_no_thump(void) {
  printf("test_vinyl_switch_no_thump\n");
  const int rates[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    const int sr = rates[k];
    const int n = 3 * sr / 2;
    const int on = sr / 2;
    const int off = sr;
    const int warm = sr * LE_FX_LOW_WARM_MS / 1000;
    const int fade = sr * LE_FX_LOW_FADE_MS / 1000 + 16;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* yl = (float*)malloc(sizeof(float) * (size_t)n);
    float* yr = (float*)malloc(sizeof(float) * (size_t)n);
    float* w = (float*)calloc((size_t)n, sizeof(float)); /* the kernel */
    float* pl = (float*)malloc(sizeof(float) * (size_t)n); /* 5 ms fade */
    double* band = (double*)malloc(sizeof(double) * (size_t)n);
    double* pband = (double*)malloc(sizeof(double) * (size_t)n);
    for (int i = 0; i < n; ++i) {
      x[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / sr));
    }
    static float params[LE_FX_MAX][LE_FX_PARAMS];
    const int32_t types[1] = {LE_FX_VINYL};
    le_fx_defaults(LE_FX_VINYL, params[0]);
    params[0][0] = 1.0f; /* Drive 100 %: the most DC */
    params[0][2] = 0.0f; /* no noise bed */
    /* The kernel alone, from the engage: a slot that starts enabled. */
    le_fx_state* ref = dyn_state(LE_FX_VINYL, sr);
    ref->clocked = 1;
    for (int i = on; i < n; ++i) {
      ref->clock = (uint32_t)i;
      float l = x[i];
      float r = x[i];
      fx_apply_chain(ref, sr, sr, &l, &r, 1, types, params, NULL);
      w[i] = l;
    }
    dyn_free(ref);
    /* The switched slot: bypassed, on at [on], off at [off]. */
    le_fx_state* fx = dyn_state(LE_FX_VINYL, sr);
    fx->clocked = 1;
    le_fx_enable_force_bypass(fx, 0);
    int exact = 1;
    for (int i = 0; i < n; ++i) {
      const int32_t en = i >= on && i < off;
      fx->clock = (uint32_t)i;
      float l = x[i];
      float r = x[i];
      fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, &en);
      yl[i] = l;
      yr[i] = r;
      if (i < on + warm || i >= off + fade) {
        exact &= l == x[i] && r == x[i];
      } else if (i >= on + warm + fade && i < off) {
        exact &= l == w[i] && r == w[i];
      }
    }
    dyn_free(fx);
    /* The 5 ms crossfade of the same two signals, as the chain ramps one. */
    const float step = 1000.0f / ((float)LE_FX_ENABLE_RAMP_MS * (float)sr);
    float g = 0.0f;
    for (int i = 0; i < n; ++i) {
      if (i >= on && i < off) {
        g = g + step > 1.0f ? 1.0f : g + step;
      } else {
        g = g - step < 0.0f ? 0.0f : g - step;
      }
      pl[i] = x[i] + g * (w[i] - x[i]);
    }
    lofi_thump_band(yl, band, n, sr);
    lofi_thump_band(pl, pband, n, sr);
    double peak = 0.0;
    double ppeak = 0.0;
    double steady = 0.0;
    for (int i = sr / 4; i < n; ++i) {
      const int sw = (i >= on && i < on + sr / 4) || (i >= off && i < off + sr / 4);
      if (sw) {
        if (fabs(band[i]) > peak) peak = fabs(band[i]);
        if (fabs(pband[i]) > ppeak) ppeak = fabs(pband[i]);
      } else if (fabs(band[i]) > steady) {
        steady = fabs(band[i]);
      }
    }
    /* No sample steps further than the 5 ms crossfade lets one: the larger
     * of the two signals' own steps, plus a ramp step of their gap. */
    double sig = 0.0;
    double gap = 0.0;
    double jump = 0.0;
    for (int i = on + 1; i < n; ++i) {
      const double dx = fabs((double)x[i] - x[i - 1]);
      const double dw = i < off + fade ? fabs((double)w[i] - w[i - 1]) : 0.0;
      if (dx > sig) sig = dx;
      if (dw > sig) sig = dw;
      if (i < off + fade && fabs((double)w[i] - x[i]) > gap) gap = fabs((double)w[i] - x[i]);
      const double dy = fabs((double)yl[i] - yl[i - 1]);
      if (dy > jump) jump = dy;
    }
    double dc = 0.0;
    for (int i = off - sr / 10; i < off; ++i) dc += w[i];
    dc /= sr / 10;
    printf("  %d Hz: DC %.4f; 20-150 Hz peak %.2e (5 ms crossfade %.2e, "
           "steady %.2e, %.1f dB under); step %.5f of %.5f; exact %d\n",
           sr, dc, peak, ppeak, steady, 20.0 * log10(ppeak / peak), jump,
           sig + step * gap, exact);
    CHECK(fabs(dc) > 0.05); /* there is a DC to switch */
    CHECK(peak < pow(10.0, -25.0 / 20.0) * ppeak);
    CHECK(jump <= sig + step * gap);
    CHECK(exact);
    free(x);
    free(yl);
    free(yr);
    free(w);
    free(pl);
    free(band);
    free(pband);
  }
}

/* The 20-150 Hz peak of [y] over [from, to), filtered from its start. */
static double lofi_band_peak(const float* y, int n, int from, int to, int sr) {
  double* band = (double*)malloc(sizeof(double) * (size_t)n);
  lofi_thump_band(y, band, n, sr);
  double peak = 0.0;
  for (int i = from; i < to && i < n; ++i) {
    if (fabs(band[i]) > peak) peak = fabs(band[i]);
  }
  free(band);
  return peak;
}

/* The bar a hand-back is held to: 25 dB under the 20-150 Hz peak of a plain
 * 5 ms crossfade switching the Vinyl (Drive 100 %, no noise) in over a held
 * 1 kHz tone at 0.25 (test_vinyl_switch_no_thump's, at 48 kHz). */
static double lofi_vinyl_hand_back_bar(void) {
  const int sr = 48000;
  const int n = sr;
  const int on = sr / 2;
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_VINYL};
  le_fx_defaults(LE_FX_VINYL, params[0]);
  params[0][0] = 1.0f;
  params[0][2] = 0.0f;
  le_fx_state* ref = dyn_state(LE_FX_VINYL, sr);
  ref->clocked = 1;
  const float step = 1000.0f / ((float)LE_FX_ENABLE_RAMP_MS * (float)sr);
  float g = 0.0f;
  for (int i = 0; i < n; ++i) {
    const float x = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / sr));
    float l = x;
    float r = x;
    ref->clock = (uint32_t)i;
    fx_apply_chain(ref, sr, sr, &l, &r, 1, types, params, NULL);
    if (i >= on) g = g + step > 1.0f ? 1.0f : g + step;
    y[i] = x + g * (l - x);
  }
  dyn_free(ref);
  const double plain = lofi_band_peak(y, n, on, n, sr);
  free(y);
  return pow(10.0, -25.0 / 20.0) * plain;
}

/* A loop of whole 1 kHz cycles at 48 kHz, so its seam is seamless. */
#define LOFI_LOOP 14400
/* A 48 kHz engine playing a loop of a 1 kHz tone at 0.25 through a lane
 * Vinyl (Drive 100 %, no noise), [cap] bytes of print cache. */
static le_engine* lofi_vinyl_loop_on(int64_t cap, int track);
static le_engine* lofi_vinyl_loop(int64_t cap) {
  return lofi_vinyl_loop_on(cap, 0);
}

/* The loop of lofi_vinyl_loop with no effect on it yet. */
static le_engine* lofi_tone_loop(int64_t cap) {
  le_engine* a = cache_engine(cap);
  float in[64];
  float out[64];
  int64_t k = 0;
  le_engine_record(a, 0);
  for (int f = 0; f < LOFI_LOOP + 600; f += 64) {
    if (f == LOFI_LOOP) {
      le_engine_record(a, 0);
      drain(a);
    }
    for (int i = 0; i < 64; ++i, ++k) {
      in[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * (double)k / 48000.0));
    }
    le_engine_process(a, out, in, 64);
  }
  return a;
}

/* As lofi_vinyl_loop, the Vinyl on the track's Pre run when [track]. */
static le_engine* lofi_vinyl_loop_on(int64_t cap, int track) {
  le_engine* a = lofi_tone_loop(cap);
  if (track) {
    CHECK(le_engine_set_track_fx(a, 0, 0, LE_FX_VINYL) == LE_OK);
    CHECK(le_engine_set_track_fx_param(a, 0, 0, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_track_fx_param(a, 0, 0, 2, 0.0f) == LE_OK);
    CHECK(le_engine_set_track_fx_count(a, 0, 1, 1) == LE_OK);
  } else {
    CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_VINYL) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 2, 0.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_count(a, 0, 0, 1, 1) == LE_OK);
  }
  drain(a);
  return a;
}

/* Plays [n] frames of silent input into [y], in 64-frame buffers. */
static void lofi_play(le_engine* a, float* y, int n) {
  for (int f = 0; f < n; f += 64) process_const(a, 0.0f, n - f < 64 ? n - f : 64, y + f);
}

/* Waits for lane 0's print of its current key and for it to engage. */
static int lofi_vinyl_engage(le_engine* a) {
  le_lane_cache_info info;
  le_engine_get_lane_cache(a, 0, 0, &info);
  pump_frames(a, 0.0f, CACHE_SETTLE);
  if (!cache_wait_state(a, 0, 0, LE_CACHE_CACHED, 3000)) return 0;
  for (int lap = 0; lap < 8 && cache_engaged(a, 0, 0) != 1; ++lap) {
    pump_frames(a, 0.0f, LOFI_LOOP);
  }
  return cache_engaged(a, 0, 0) == 1;
}

/* A print handing the vinyl back to live play (SEG-130). A volume step too
 * small to hear drops the print, which plays on while the slot warms under
 * it (its low band found, LE_FX_LOW_WARM_MS, and its 5 ms ramp), then
 * crossfades to the chain, the part above LE_FX_LOW_HZ over 5 ms and the
 * DC below it over LE_FX_LOW_FADE_MS. Through a 20-150 Hz band the
 * hand-back stays 25 dB under a plain 5 ms switch of the same Vinyl. A
 * switch the player makes still warms with the output dry. */
static void test_vinyl_print_hand_back_has_no_thump(void) {
  printf("test_vinyl_print_hand_back_has_no_thump\n");
  const double bar = lofi_vinyl_hand_back_bar();
  le_engine* a = lofi_vinyl_loop(LE_CACHE_DEFAULT_CAP_BYTES);
  CHECK(lofi_vinyl_engage(a));
  const le_lane* ln = &a->tracks[0].lanes[0];
  const le_fx_state* fx = &ln->fx;
  enum { PRE = 24000, POST = 19200 };
  static float y[PRE + POST];
  lofi_play(a, y, PRE);
  /* The book holds the print, a slow-low one: its render kept the DC
   * along the loop, so the mixer follows nothing while it plays. */
  CHECK(ln->print_ent != NULL && ln->print_slow == 1 && ln->run.book == 1);
  CHECK(ln->print_ent->low != NULL && fabsf(ln->print_ent->low[0]) > 0.05f);
  CHECK(ln->back.lo[0] == 0.0f);
  CHECK(le_engine_set_lane_volume(a, 0, 0, 0.999f) == LE_OK);
  drain(a);
  lofi_play(a, y + PRE, 64);
  CHECK(cache_engaged(a, 0, 0) == 0);
  /* Warming under the print, which plays on. */
  CHECK(ln->back_ent != NULL && fx->enable_warmup[0] > 0);
  CHECK(ln->back.w == 1.0f && ln->back.hold > 0);
  lofi_play(a, y + PRE + 64, POST - 64);
  CHECK(ln->back_ent == NULL && ln->run.book == 0);
  CHECK(atomic_load(&ln->a_back_pin) == NULL);
  CHECK(fx->enable_mix[0] == 1.0f && fx->enable_low_mix[0] == 1.0f);
  const int sr = 48000;
  const double steady = lofi_band_peak(y, PRE + POST, PRE - sr / 4, PRE, sr);
  const double peak = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, sr);
  printf("  print hand-back: 20-150 Hz peak %.2e (bar %.2e, steady %.2e)\n",
         peak, bar, steady);
  CHECK(peak < bar);
  /* The player switches it off and on: that warms with the output dry. */
  CHECK(le_engine_set_lane_fx_enabled(a, 0, 0, 0, 0) == LE_OK);
  drain(a);
  pump_frames(a, 0.0f, 48000 / 5);
  CHECK(le_engine_set_lane_fx_enabled(a, 0, 0, 0, 1) == LE_OK);
  drain(a);
  pump_frames(a, 0.0f, 64);
  CHECK(cache_engaged(a, 0, 0) == 0);
  CHECK(fx->enable_warmup[0] > 0 && fx->enable_mix[0] == 0.0f);
  CHECK(ln->back_ent == NULL);
  le_engine_destroy(a);
}

/* Switched off at [delays] frames after a print hands its Vinyl back
 * (SEG-130): no louder in the 20-150 Hz band than switching off a slot that
 * has run for long, and under the hand-back bar, wherever it lands: while
 * the slot warms under the print, on the block where that warm-up ends
 * (1920 frames at 48 kHz) or where the print's hold does, or during the
 * crossfades after. */
static void test_vinyl_switch_off_during_hand_back(void) {
  printf("test_vinyl_switch_off_during_hand_back\n");
  const double bar = lofi_vinyl_hand_back_bar();
  le_engine* a = lofi_vinyl_loop(LE_CACHE_DEFAULT_CAP_BYTES);
  enum { PRE = 24000, POST = 19200, AT_MAX = 19200, N = 12 };
  static float y[PRE + AT_MAX + POST];
  const int delays[N] = {240,  1856, 1888, 1920, 1952, 1984,
                         2048, 2112, 2160, 2208, 2880, 19200};
  double off[N];
  for (int d = 0; d < N; ++d) {
    /* Each round its own volumes: a print is made for the run it engages
     * on (le_run_matches_print). */
    CHECK(le_engine_set_lane_volume(a, 0, 0, 0.99f - 0.002f * (float)d) ==
          LE_OK);
    drain(a);
    CHECK(lofi_vinyl_engage(a));
    lofi_play(a, y, PRE);
    CHECK(le_engine_set_lane_volume(a, 0, 0, 0.989f - 0.002f * (float)d) ==
          LE_OK);
    drain(a);
    const int at = delays[d];
    lofi_play(a, y + PRE, at);
    CHECK(le_engine_set_lane_fx_enabled(a, 0, 0, 0, 0) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE + at, POST);
    off[d] = lofi_band_peak(y, PRE + at + POST, PRE, PRE + at + POST, 48000);
    CHECK(le_engine_set_lane_fx_enabled(a, 0, 0, 0, 1) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 48000 / 2);
  }
  printf("  bar %.2e; switched off at", bar);
  for (int d = 0; d < N; ++d) printf(" %d: %.2e", delays[d], off[d]);
  printf("\n");
  for (int d = 0; d < N; ++d) {
    CHECK(off[d] < bar);
    CHECK(off[d] < 1.5 * off[N - 1]);
  }
  le_engine_destroy(a);
}

/* A printed Vinyl switched off, removed, retyped or its chain emptied while
 * the print plays (SEG-130): the print stood for it, so its DC leaves as a
 * switched-off slot's does, over LE_FX_LOW_FADE_MS, under the hand-back
 * bar. A volume step that drops the print is the reference. */
static void test_printed_vinyl_edits_have_no_thump(void) {
  printf("test_printed_vinyl_edits_have_no_thump\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 19200 };
  static float y[PRE + POST];
  const char* names[5] = {"switched off", "chain emptied", "retyped",
                          "removed mid-chain", "volume (ref)"};
  for (int edit = 0; edit < 5; ++edit) {
    le_engine* a = lofi_vinyl_loop(LE_CACHE_DEFAULT_CAP_BYTES);
    if (edit == 3) {
      /* [Vinyl, Tremolo at depth 0]: the Vinyl goes, the Tremolo moves up. */
      CHECK(le_engine_set_lane_fx(a, 0, 0, 1, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 1, 1, 0.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx_count(a, 0, 0, 2, 2) == LE_OK);
      drain(a);
    }
    CHECK(lofi_vinyl_engage(a));
    lofi_play(a, y, PRE);
    if (edit == 0) {
      CHECK(le_engine_set_lane_fx_enabled(a, 0, 0, 0, 0) == LE_OK);
    } else if (edit == 1) {
      CHECK(le_engine_set_lane_fx_count(a, 0, 0, 0, 0) == LE_OK);
    } else if (edit == 2) {
      CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.0f) == LE_OK);
    } else if (edit == 3) {
      CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx_count(a, 0, 0, 1, 1) == LE_OK);
    } else {
      CHECK(le_engine_set_lane_volume(a, 0, 0, 0.999f) == LE_OK);
    }
    drain(a);
    lofi_play(a, y + PRE, 64);
    const le_lane* ln = &a->tracks[0].lanes[0];
    CHECK(ln->back_ent != NULL);
    lofi_play(a, y + PRE + 64, POST - 64);
    CHECK(ln->run.book == 0 && ln->fx.ghost_slots == 0ull);
    const double peak = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    printf("  %s: 20-150 Hz peak %.2e (bar %.2e)\n", names[edit], peak, bar);
    CHECK(peak < bar);
    le_engine_destroy(a);
  }
}

/* Waits for track 0's whole-track print and for it to engage. */
static int lofi_track_engage(le_engine* a) {
  le_track* tr = &a->tracks[0];
  /* Polling the telemetry drives the cache (le_engine_get_track_cache). */
  for (int f = 0; f < 12 * LOFI_LOOP; f += 256) {
    le_lane_cache_info info;
    for (int k = 0; k < 3000; ++k) {
      le_engine_get_track_cache(a, 0, &info);
      if (info.state != LE_CACHE_RENDERING) break;
      test_sleep_ms(1);
    }
    if (info.engaged) break;
    pump_frames(a, 0.0f, 256);
  }
  pump_frames(a, 0.0f, 64);
  return load_i32(&tr->a_track_cache_active);
}

/* The largest step between consecutive 1 ms means of [y] over 48-frame
 * windows from [from] for [n] windows. A 1 ms window holds whole cycles of
 * the 1 kHz tone and of everything the Vinyl adds above it, so its mean is
 * the low band, give or take what a 5 ms crossfade of the tone leaves in it
 * (a ramped cycle's mean, up to about 0.01 here). */
static double lofi_dc_step(const float* y, int from, int n) {
  double worst = 0.0;
  double prev = 0.0;
  for (int w = 0; w < n; ++w) {
    double m = 0.0;
    for (int i = from + 48 * w; i < from + 48 * (w + 1); ++i) m += y[i];
    m /= 48.0;
    if (w > 0 && fabs(m - prev) > worst) worst = fabs(m - prev);
    prev = m;
  }
  return worst;
}

/* Slot 32 reset in the buffer where the Vinyl in slot 0 is retyped
 * (SEG-130): the set of slots that track a low band
 * (le_fx_state::low_slots) holds every one of LE_FX_MAX, so the reset
 * leaves slot 0's bit, and the Vinyl hands its low band to the chain's
 * fade rather than cutting it: the Tremolo that replaces it starts its
 * own from nothing. */
static void test_vinyl_low_band_survives_a_reset_of_slot_32(void) {
  printf("test_vinyl_low_band_survives_a_reset_of_slot_32\n");
  le_engine* a = lofi_vinyl_loop(0);
  const le_fx_state* fx = &a->tracks[0].lanes[0].fx;
  pump_frames(a, 0.0f, 24000);
  CHECK(fx->low_slots == 1ull && fx->ghost_slots == 0ull);
  CHECK(le_engine_set_lane_fx(a, 0, 0, 32, LE_FX_DRIVE) == LE_OK);
  CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
  drain(a);
  pump_frames(a, 0.0f, 64);
  CHECK(fx->ghost_mix[0] > 0.9f && fabsf(fx->ghost_low[0][0]) > 0.2f);
  /* The Tremolo tracks its own from nothing while the ghost fades. */
  CHECK(fabsf(fx->enable_low[0][0]) < 1e-3f);
  le_engine_destroy(a);
}

/* A lane print that stops partway through a buffer (SEG-130), as one whose
 * lap no longer matches stops at a loop top that falls inside a buffer.
 * The hold the stop takes counts the Vinyl the snapshot had switched on,
 * though the print had masked it for the buffer, so the Vinyl warms under
 * the print and the lane never plays dry. The loop repeats, so each frame
 * for 50 ms after the stop matches the frame a loop before it. */
static void test_print_stopped_mid_buffer_holds_for_the_vinyl(void) {
  printf("test_print_stopped_mid_buffer_holds_for_the_vinyl\n");
  le_engine* a = lofi_vinyl_loop(LE_CACHE_DEFAULT_CAP_BYTES);
  CHECK(lofi_vinyl_engage(a));
  /* The loop top falls 55 frames into a 64-frame buffer here. */
  enum { PRE = 24000, POST = LOFI_LOOP + 4800 };
  static float y[PRE + POST];
  lofi_play(a, y, PRE);
  le_lane* ln = &a->tracks[0].lanes[0];
  ((le_wet_entry*)ln->print_ent)->lap_tag ^= 0x40000000u;
  int stop = -1;
  int32_t hold = -1;
  for (int f = 0; f < POST; f += 64) {
    lofi_play(a, y + PRE + f, 64);
    if (stop < 0 && cache_engaged(a, 0, 0) == 0) {
      stop = f;
      hold = ln->back.hold;
    }
  }
  CHECK(stop >= 0 && stop + 2400 + 64 <= POST);
  double worst = 0.0;
  for (int i = PRE + stop; i < PRE + stop + 64 + 2400; ++i) {
    worst = fmax(worst, fabs((double)y[i] - (double)y[i - LOFI_LOOP]));
  }
  printf("  stopped in the buffer at %d: hold left %d; 50 ms after, at most "
         "%.4f from the loop before\n", stop, hold, worst);
  /* The hold covers the warm-up (LE_FX_LOW_WARM_MS, 1920 frames). */
  CHECK(hold > 1920);
  CHECK(worst < 0.02);
  le_engine_destroy(a);
}

/* An export replays the edits a Vinyl lane took as live play heard them
 * (SEG-130): its chain emptied, its low band fading, a Cut that stops that
 * fade, and a Play. The rendered stem's 1 ms means follow the live ones. */
static void test_vinyl_render_matches_live_emptied_and_cut(void) {
  printf("test_vinyl_render_matches_live_emptied_and_cut\n");
  le_engine* a = lofi_vinyl_loop(0);
  pump_frames(a, 0.0f, 24000);
  const char* dir = render_test_dir("vinyl-emptied-cut");
  static float pcm[LOFI_LOOP];
  CHECK(le_engine_export_track(a, 0, pcm, LOFI_LOOP) == LOFI_LOOP);
  CHECK(perf_arm_dir_long(a, dir) == LE_OK);
  drain(a);
  enum { PRE = 24000, CUT = 960, PLAY = 960, POST = 9600 };
  enum { N = PRE + CUT + PLAY + POST };
  static float live[N];
  static float wet[2 * N];
  lofi_play(a, live, PRE);
  CHECK(le_engine_set_lane_fx_count(a, 0, 0, 0, 0) == LE_OK);
  drain(a);
  lofi_play(a, live + PRE, CUT);
  CHECK(a->tracks[0].lanes[0].fx.ghost_mix[0] > 0.5f);
  CHECK(le_engine_cut_sound(a) == LE_OK);
  drain(a);
  lofi_play(a, live + PRE + CUT, PLAY);
  CHECK(le_engine_play(a, 0) == LE_OK);
  drain(a);
  lofi_play(a, live + PRE + CUT + PLAY, POST);
  CHECK(le_perf_disarm(a) == LE_OK);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, LOFI_LOOP, 48000);
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_VINYL, p);
  p[0] = 1.0f;
  p[2] = 0.0f;
  char params[512];
  int at = 0;
  for (int q = 0; q < le_fx_param_count(LE_FX_VINYL); ++q) {
    at += snprintf(params + at, sizeof(params) - (size_t)at, "%s%.9g",
                   q ? "," : "", (double)p[q]);
  }
  char arm[1400];
  snprintf(arm, sizeof(arm),
           "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{"
           "\"channel\":0,\"volume\":1,\"lanes\":[{\"lane\":0,"
           "\"deferred\":false,\"pcmRef\":\"track.wav\",\"effects\":[{"
           "\"type\":%d,\"enabled\":true,\"params\":[%s]}]}]}]}",
           LE_FX_VINYL, params);
  fade_finalize_manifest(dir, arm);
  CHECK(le_perf_render_begin(a, dir) == LE_OK);
  test_wait_for_render(a, 20000);
  const int frames = test_read_wet_stem(dir, 0, wet, 2 * N);
  CHECK(frames >= N);
  double worst = 0.0;
  int worst_at = -1;
  for (int w = (PRE - 4800) / 48; frames >= N && w < N / 48; ++w) {
    double ml = 0.0;
    double mr = 0.0;
    for (int i = 48 * w; i < 48 * (w + 1); ++i) {
      ml += live[i];
      mr += wet[i];
    }
    const double d = fabs(ml - mr) / 48.0;
    if (d > worst) {
      worst = d;
      worst_at = 48 * w;
    }
  }
  printf("  1 ms means: at most %.4f apart (at %d; the edit at %d, the Cut at "
         "%d, the Play at %d)\n", worst, worst_at, PRE, PRE + CUT,
         PRE + CUT + PLAY);
  CHECK(worst < 0.01);
  le_engine_destroy(a);
}

/* A one-entry recipe: a Vinyl (Drive 100 %, no noise) of identity [id]. */
static void lofi_vinyl_recipe(le_fx_recipe* r, uint64_t id) {
  memset(r, 0, sizeof(*r));
  r->enabled = 1;
  r->count = r->pre_count = 1;
  r->type[0] = LE_FX_VINYL;
  r->slot_enabled[0] = 1;
  r->level[0] = 1.0f;
  r->instance[0] = id;
  le_fx_defaults(LE_FX_VINYL, r->params[0]);
  r->params[0][0] = 1.0f;
  r->params[0][2] = 0.0f;
}

/* Entry [s] of recipe [r]: [type] as instance [id], the Vinyl at Drive
 * 100 % with no noise, the Tremolo at depth 0, the HP/Gate's high-pass on
 * (its first parameter at 0.35). */
static void lofi_recipe_slot(le_fx_recipe* r, int s, int32_t type,
                             uint64_t id) {
  r->type[s] = type;
  r->slot_enabled[s] = 1;
  r->level[s] = 1.0f;
  r->instance[s] = id;
  le_fx_defaults(type, r->params[s]);
  if (type == LE_FX_VINYL) {
    r->params[s][0] = 1.0f;
    r->params[s][2] = 0.0f;
  }
  if (type == LE_FX_TREMOLO) r->params[s][1] = 0.0f;
  if (type == LE_FX_HP_GATE) r->params[s][0] = 0.35f;
}

/* The low band an edit takes out of a slot fades where the slot's output
 * was (SEG-130), so what follows the slot carries it as it carried the
 * entry's own. A high-pass after a Vinyl blocks its DC, and the fading one
 * too: replacing the Vinyl reads as switching it off. A track Pre Vinyl
 * replaced under the track volume fades at that volume. Added at the
 * chain's end instead, after both, the band read up to 21 and 18 times
 * the bar. */
static void test_vinyl_ghost_fades_where_its_slot_was(void) {
  printf("test_vinyl_ghost_fades_where_its_slot_was\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 24000 };
  static float y[PRE + POST];
  const float hps[2] = {0.35f, 0.634f};
  for (int h = 0; h < 2; ++h) {
  double off = 0.0;
  for (int edit = 1; edit >= 0; --edit) {
    le_engine* a = lofi_tone_loop(0);
    le_fx_recipe r;
    memset(&r, 0, sizeof(r));
    r.enabled = 1;
    r.count = r.pre_count = 2;
    lofi_recipe_slot(&r, 0, LE_FX_VINYL, 1);
    lofi_recipe_slot(&r, 1, LE_FX_HP_GATE, 2);
    r.params[1][0] = hps[h];
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 1, &r) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 48000);
    lofi_play(a, y, PRE);
    if (edit == 0) {
      lofi_recipe_slot(&r, 0, LE_FX_TREMOLO, 3);
    } else {
      r.slot_enabled[0] = 0;
    }
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 2, &r) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, POST);
    const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    if (edit == 1) {
      off = pk;
    } else {
      printf("  lane [Vinyl, high-pass %.3f]: 20-150 Hz peak %.2e replaced, "
             "%.2e switched off (bar %.2e)\n",
             hps[h], pk, off, bar);
      CHECK(pk < bar && pk < 1.5 * off);
    }
    le_engine_destroy(a);
  }
  }
  const float vols[2] = {0.8f, 0.25f};
  for (int v = 0; v < 2; ++v) {
    le_engine* a = lofi_tone_loop(0);
    le_fx_recipe r;
    memset(&r, 0, sizeof(r));
    r.enabled = 1;
    r.count = 2;
    r.pre_count = 1;
    lofi_recipe_slot(&r, 0, LE_FX_VINYL, 1);
    lofi_recipe_slot(&r, 1, LE_FX_TREMOLO, 2);
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 1, &r) == LE_OK);
    CHECK(le_engine_set_track_volume(a, 0, vols[v]) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 48000);
    lofi_play(a, y, PRE);
    lofi_recipe_slot(&r, 0, LE_FX_TREMOLO, 3);
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 2, &r) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, POST);
    const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    printf("  track Pre Vinyl replaced at volume %.2f: 20-150 Hz peak %.2e "
           "(bar %.2e)\n",
           vols[v], pk, bar);
    CHECK(pk < bar);
    le_engine_destroy(a);
  }
}

/* A recipe that inserts or deletes an entry moves the low band its Vinyl
 * leaves with the entries around it (SEG-130). An EQ (its low cut on)
 * inserted before a running Vinyl leaves the Vinyl's DC where it was; a
 * track's Pre Vinyl deleted under the track volume, its Post entry moving
 * down a slot, fades at that volume. Placed by slot number, the first read
 * 2.7 times the bar and the second 18 times. */
static void test_vinyl_ghost_moves_with_its_entry(void) {
  printf("test_vinyl_ghost_moves_with_its_entry\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 24000 };
  static float y[PRE + POST];
  {
    le_engine* a = lofi_tone_loop(0);
    le_fx_recipe r;
    memset(&r, 0, sizeof(r));
    r.enabled = 1;
    r.count = r.pre_count = 1;
    lofi_recipe_slot(&r, 0, LE_FX_VINYL, 1);
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 1, &r) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 48000);
    lofi_play(a, y, PRE);
    r.count = r.pre_count = 2;
    lofi_recipe_slot(&r, 0, LE_FX_EQ, 2);
    lofi_recipe_slot(&r, 1, LE_FX_VINYL, 1);
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 2, &r) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, POST);
    const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    printf("  lane EQ inserted before the Vinyl: 20-150 Hz peak %.2e (bar "
           "%.2e)\n", pk, bar);
    CHECK(pk < bar);
    le_engine_destroy(a);
  }
  {
    le_engine* a = lofi_tone_loop(0);
    le_fx_recipe r;
    memset(&r, 0, sizeof(r));
    r.enabled = 1;
    r.count = 2;
    r.pre_count = 1;
    lofi_recipe_slot(&r, 0, LE_FX_VINYL, 1);
    lofi_recipe_slot(&r, 1, LE_FX_TREMOLO, 2);
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 1, &r) == LE_OK);
    CHECK(le_engine_set_track_volume(a, 0, 0.25f) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 48000);
    lofi_play(a, y, PRE);
    memset(&r, 0, sizeof(r));
    r.enabled = 1;
    r.count = 1;
    r.pre_count = 0;
    lofi_recipe_slot(&r, 0, LE_FX_TREMOLO, 2);
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 2, &r) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, POST);
    const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    printf("  track Pre Vinyl deleted at volume 0.25: 20-150 Hz peak %.2e "
           "(bar %.2e)\n", pk, bar);
    CHECK(pk < bar);
    le_engine_destroy(a);
  }
}

/* The largest |1 ms mean| of [y] over 48-frame windows in [from, to). */
static double lofi_mean_peak(const float* y, int from, int to) {
  double worst = 0.0;
  for (int w = from; w + 48 <= to; w += 48) {
    double m = 0.0;
    for (int i = w; i < w + 48; ++i) m += y[i];
    worst = fmax(worst, fabs(m / 48.0));
  }
  return worst;
}

/* A print that stops during a Stop's fade-out hands back what it was
 * playing then (SEG-130): its low band goes out at the weight the fade
 * reads the print at, so the stopped track is quiet once the fade ends. On
 * a lane print and a whole-track one, with the Drive edited 2 ms into the
 * fade. Handed back at full, the DC stood at 0.26 on the stopped track and
 * faded over LE_FX_LOW_FADE_MS. */
static void test_vinyl_hand_back_fades_with_the_stop(void) {
  printf("test_vinyl_hand_back_fades_with_the_stop\n");
  enum { PRE = 9600, AT = 96, POST = 9600 };
  static float y[PRE + AT + POST];
  for (int track = 0; track < 2; ++track) {
    le_engine* a = lofi_vinyl_loop_on(LE_CACHE_DEFAULT_CAP_BYTES, track);
    CHECK(track ? lofi_track_engage(a) : lofi_vinyl_engage(a));
    lofi_play(a, y, PRE);
    CHECK(le_engine_stop_track(a, 0) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, AT);
    CHECK((track ? le_engine_set_track_fx_param(a, 0, 0, 0, 0.9f)
                 : le_engine_set_lane_fx_param(a, 0, 0, 0, 0, 0.9f)) ==
          LE_OK);
    drain(a);
    lofi_play(a, y + PRE + AT, POST);
    /* The fade ends 480 frames after the Stop at 48 kHz. */
    const double after = lofi_mean_peak(y, PRE + 528, PRE + AT + POST);
    printf("  %s print, Drive edited %d frames into the Stop: |1 ms mean| "
           "after the fade at most %.4f\n", track ? "track" : "lane", AT,
           after);
    CHECK(after < 0.01);
    le_engine_destroy(a);
  }
}

/* Whether track 0 and its lane 0 hand nothing back and pin no print
 * (SEG-130): an open book keeps its print pinned in the cache and the
 * hand-back step running every frame, though it is heard at weight 0. */
static int lofi_hands_nothing_back(le_engine* a) {
  const le_track* tr = &a->tracks[0];
  const le_lane* ln = &tr->lanes[0];
  return ln->back_ent == NULL && ln->back.w == 0.0f && ln->back.w_lo == 0.0f &&
         atomic_load(&ln->a_back_pin) == NULL && tr->track_back_ent == NULL &&
         tr->track_back.w == 0.0f && tr->track_back.w_lo == 0.0f &&
         atomic_load(&tr->a_track_back_pin) == NULL;
}

/* A stopped track keeps no print book (SEG-130): an edit while it is
 * stopped hands nothing back, and the next Play does not read the old
 * print as a hand-back. The Drive edited a second after the Stop, then the
 * chain emptied and Play: the stopped track stays silent and plays the
 * clean tone, and from a second after the Stop the lane holds and pins
 * no print. With the book open the print stayed pinned and its hand-back
 * ran on through the Stop, only silenced by the transport's weight. */
static void test_vinyl_stopped_track_hands_nothing_back(void) {
  printf("test_vinyl_stopped_track_hands_nothing_back\n");
  enum { PRE = 9600, WAIT = 48000, POST = 24000 };
  static float y[WAIT + POST];
  le_engine* a = lofi_vinyl_loop(LE_CACHE_DEFAULT_CAP_BYTES);
  CHECK(lofi_vinyl_engage(a));
  lofi_play(a, y, PRE);
  CHECK(le_engine_stop_track(a, 0) == LE_OK);
  drain(a);
  lofi_play(a, y, WAIT);
  const le_lane* ln = &a->tracks[0].lanes[0];
  CHECK(ln->run.book == 0 && ln->print_ent == NULL);
  CHECK(lofi_hands_nothing_back(a));
  CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 0, 0.9f) == LE_OK);
  drain(a);
  lofi_play(a, y, PRE);
  double quiet = 0.0;
  for (int i = 0; i < PRE; ++i) quiet = fmax(quiet, fabs(y[i]));
  CHECK(le_engine_set_lane_fx_count(a, 0, 0, 0, 0) == LE_OK);
  drain(a);
  lofi_play(a, y, PRE);
  CHECK(le_engine_play(a, 0) == LE_OK);
  drain(a);
  lofi_play(a, y, POST);
  /* What a 10 ms fade-in of the tone leaves in a 1 ms mean: under 0.005. */
  const double dc = lofi_mean_peak(y, 0, POST);
  printf("  edited while stopped: |y| %.2e; after an emptied chain's Play, "
         "|1 ms mean| at most %.4f\n", quiet, dc);
  CHECK(quiet < 1e-6);
  CHECK(dc < 0.01);
  le_engine_destroy(a);
}

/* Cut all sound ends a print's hand-back at once (SEG-130), on a lane and
 * on a whole track: the output is silent from 2 ms on and nothing is left
 * handing back or pinned. Without it the stopped print's hand-back ran on,
 * pinned, under the Cut's silence. */
static void test_cut_ends_a_print_hand_back(void) {
  printf("test_cut_ends_a_print_hand_back\n");
  enum { PRE = 9600, AT = 960, POST = 14400 };
  static float y[PRE + AT + POST];
  for (int track = 0; track < 2; ++track) {
    le_engine* a = lofi_vinyl_loop_on(LE_CACHE_DEFAULT_CAP_BYTES, track);
    CHECK(track ? lofi_track_engage(a) : lofi_vinyl_engage(a));
    lofi_play(a, y, PRE);
    /* A lane volume step stops the print: the hand-back begins. */
    CHECK(le_engine_set_lane_volume(a, 0, 0, 0.999f) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, AT);
    const le_track* tr = &a->tracks[0];
    const float w_lo = track ? tr->track_back.w_lo : tr->lanes[0].back.w_lo;
    CHECK(w_lo > 0.0f);
    CHECK(le_engine_cut_sound(a) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE + AT, 64);
    CHECK(lofi_hands_nothing_back(a));
    lofi_play(a, y + PRE + AT + 64, POST - 64);
    double m = 0.0;
    for (int i = PRE + AT + 96; i < PRE + AT + POST; ++i) {
      m = fmax(m, fabs(y[i]));
    }
    printf("  %s hand-back cut: |y| from 2 ms on %.2e\n",
           track ? "track" : "lane", m);
    CHECK(m < 1e-6);
    le_engine_destroy(a);
  }
}

/* The 20-150 Hz peak (lofi_band_peak) of lane 0 of a tone loop playing
 * recipe [from] settled, then recipe [to] from half a second on. */
static double lofi_recipe_edit_peak(const le_fx_recipe* from,
                                    const le_fx_recipe* to) {
  enum { PRE = 24000, POST = 24000 };
  static float y[PRE + POST];
  le_engine* a = lofi_tone_loop(0);
  CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 1, from) == LE_OK);
  drain(a);
  pump_frames(a, 0.0f, 48000);
  lofi_play(a, y, PRE);
  CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 2, to) == LE_OK);
  drain(a);
  lofi_play(a, y + PRE, POST);
  const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
  le_engine_destroy(a);
  return pk;
}

/* A recipe of [n] entries, all Pre, of [types] with instance ids [ids]. */
static void lofi_recipe_of(le_fx_recipe* r, int n, const int32_t* types,
                           const uint64_t* ids) {
  memset(r, 0, sizeof(*r));
  r->enabled = 1;
  r->count = r->pre_count = n;
  for (int s = 0; s < n; ++s) lofi_recipe_slot(r, s, types[s], ids[s]);
}

/* An entry a recipe only moves to another slot takes its DSP state with
 * it (SEG-130): deleting a switched-off entry ahead of them, every heap
 * kind, ring and line after it goes on sample for sample as in the same
 * chain left alone. Each started clean in its new slot before, and the
 * output parted from the untouched chain's at once. */
static void test_moved_entries_go_on_exactly(void) {
  printf("test_moved_entries_go_on_exactly\n");
  enum { PRE = 24000, POST = 24000 };
  static float y[2][PRE + POST];
  static const int32_t types[] = {LE_FX_TREMOLO, LE_FX_VINYL, LE_FX_DELAY,
                                  LE_FX_CHORUS, LE_FX_MODE_DELAY,
                                  LE_FX_DOUBLER, LE_FX_REVERB, LE_FX_EQ};
  static const uint64_t ids[] = {9, 1, 2, 3, 4, 5, 6, 7};
  enum { N = (int)(sizeof(types) / sizeof(types[0])) };
  for (int edited = 0; edited < 2; ++edited) {
    le_engine* a = lofi_tone_loop(0);
    le_fx_recipe r;
    lofi_recipe_of(&r, N, types, ids);
    r.params[1][2] = 0.5f; /* the Vinyl's noise: its generator runs */
    r.slot_enabled[0] = 0;
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 1, &r) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 48000);
    lofi_play(a, y[edited], PRE);
    if (edited) {
      le_fx_recipe d;
      lofi_recipe_of(&d, N - 1, types + 1, ids + 1);
      memcpy(d.params, r.params[1], sizeof(r.params[0]) * (N - 1));
      CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 2, &d) == LE_OK);
      drain(a);
    }
    lofi_play(a, y[edited] + PRE, POST);
    le_engine_destroy(a);
  }
  double worst = 0.0;
  int differ = 0;
  for (int i = PRE; i < PRE + POST; ++i) {
    const double d = fabs((double)y[1][i] - (double)y[0][i]);
    if (d > worst) worst = d;
    if (y[1][i] != y[0][i]) ++differ;
  }
  printf("  after the delete: %d of %d frames differ, at most %.2e\n", differ,
         (int)POST, worst);
  CHECK(differ == 0);
}

/* A recipe that deletes a running Vinyl ahead of a high-pass, which moves
 * down into the Vinyl's slot (SEG-130). The high-pass goes on with its
 * state and takes out the Vinyl's DC as it fades; had it restarted, the
 * low band it took out would fade back as a ghost against the Vinyl's.
 * With neither, the high-pass restarted clean with the DC at its input:
 * 24 times the bar. */
static void test_vinyl_deleted_before_a_high_pass(void) {
  printf("test_vinyl_deleted_before_a_high_pass\n");
  const double bar = lofi_vinyl_hand_back_bar();
  static const float hps[2] = {0.35f, 0.634f};
  for (int h = 0; h < 2; ++h) {
    for (int mid = 0; mid < 2; ++mid) {
      static const int32_t types[] = {LE_FX_TREMOLO, LE_FX_VINYL, LE_FX_HP_GATE};
      static const uint64_t ids[] = {9, 1, 2};
      le_fx_recipe r;
      lofi_recipe_of(&r, 2 + mid, types + 1 - mid, ids + 1 - mid);
      r.params[1 + mid][0] = hps[h];
      le_fx_recipe d;
      static const int32_t left[] = {LE_FX_TREMOLO, LE_FX_HP_GATE};
      static const uint64_t left_ids[] = {9, 2};
      lofi_recipe_of(&d, 1 + mid, left + 1 - mid, left_ids + 1 - mid);
      d.params[mid][0] = hps[h];
      const double pk = lofi_recipe_edit_peak(&r, &d);
      printf("  %s, HP %.3f: Vinyl deleted, 20-150 Hz peak %.2e (bar %.2e)\n",
             mid ? "[Trem, Vinyl, HP]" : "[Vinyl, HP]", hps[h], pk, bar);
      CHECK(pk < bar);
    }
  }
}

/* A high-pass after a running Vinyl takes out its DC (SEG-130). Deleted,
 * alone or with the Vinyl, what it took out comes back over
 * LE_FX_LOW_FADE_MS (a ghost of its low band) instead of in a sample, 25
 * times the bar. */
static void test_high_pass_after_a_vinyl_deleted(void) {
  printf("test_high_pass_after_a_vinyl_deleted\n");
  const double bar = lofi_vinyl_hand_back_bar();
  static const int32_t types[] = {LE_FX_VINYL, LE_FX_HP_GATE};
  static const uint64_t ids[] = {1, 2};
  for (int both = 0; both < 2; ++both) {
    le_fx_recipe r;
    lofi_recipe_of(&r, 2, types, ids);
    le_fx_recipe d;
    lofi_recipe_of(&d, both ? 0 : 1, types, ids);
    const double pk = lofi_recipe_edit_peak(&r, &d);
    printf("  [Vinyl, HP] -> %s: 20-150 Hz peak %.2e (bar %.2e)\n",
           both ? "[]" : "[Vinyl]", pk, bar);
    CHECK(pk < bar);
  }
}

/* A recipe that reorders a chain around a running Vinyl (SEG-130): a
 * Tremolo moves from after the high-pass to the front, and the Vinyl and
 * the high-pass each move up a slot with their state, so the high-pass
 * keeps the Vinyl's DC out (or, restarted, their low bands fade out
 * together as ghosts). With neither, each restarted clean in its new
 * slot and the high-pass let the DC through while it settled: 24 times
 * the bar. */
static void test_reorder_around_a_vinyl(void) {
  printf("test_reorder_around_a_vinyl\n");
  const double bar = lofi_vinyl_hand_back_bar();
  static const int32_t types[] = {LE_FX_VINYL, LE_FX_HP_GATE, LE_FX_TREMOLO};
  static const uint64_t ids[] = {1, 2, 3};
  static const int32_t moved[] = {LE_FX_TREMOLO, LE_FX_VINYL, LE_FX_HP_GATE};
  static const uint64_t moved_ids[] = {3, 1, 2};
  le_fx_recipe r;
  lofi_recipe_of(&r, 3, types, ids);
  le_fx_recipe d;
  lofi_recipe_of(&d, 3, moved, moved_ids);
  const double pk = lofi_recipe_edit_peak(&r, &d);
  printf("  [Vinyl, HP, Trem] -> [Trem, Vinyl, HP]: 20-150 Hz peak %.2e "
         "(bar %.2e)\n", pk, bar);
  CHECK(pk < bar);
}

/* A Pre count edit that stops a lane's print (SEG-130): the print stood for
 * the Pre run it engaged with, so the hand-back runs that run under it and
 * holds while its Vinyl warms, whatever the run became. Run as the new
 * one, the Vinyl warmed after the print's low band had gone: 2.9 times
 * the bar. */
static void test_pre_move_under_a_lane_print(void) {
  printf("test_pre_move_under_a_lane_print\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 24000 };
  static float y[PRE + POST];
  static const int32_t types[] = {LE_FX_HP_GATE, LE_FX_VINYL, LE_FX_HP_GATE};
  static const uint64_t ids[] = {9, 1, 3};
  le_engine* a = lofi_tone_loop(LE_CACHE_DEFAULT_CAP_BYTES);
  le_fx_recipe r;
  lofi_recipe_of(&r, 3, types, ids);
  r.params[0][0] = r.params[2][0] = 0.0f; /* high-pass off: neutral */
  CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_LANE, 0, 0, 1, &r) == LE_OK);
  drain(a);
  CHECK(lofi_vinyl_engage(a));
  lofi_play(a, y, PRE);
  CHECK(le_engine_set_lane_fx_count(a, 0, 0, 3, 1) == LE_OK);
  drain(a);
  lofi_play(a, y + PRE, POST);
  const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
  printf("  printed [N, Vinyl, N], Pre 3 -> 1: 20-150 Hz peak %.2e (bar %.2e)\n",
         pk, bar);
  CHECK(pk < bar);
  le_engine_destroy(a);
}

/* A recipe that moves a printed track's Pre Vinyl to Post (SEG-130), at
 * track volume 1 and 0.5: the whole-track print stood for the Pre run it
 * was made with, so the hand-back runs that run under it and holds while
 * its Vinyl warms, whatever the run became. Run as the new one, the Vinyl
 * warmed after the print's low band had gone: 2.8 times the bar at
 * volume 1. At 0.5 what is left is the move's own step, the Vinyl's DC
 * meeting the track volume, against the same move unprinted. And the run
 * follows its entries through a recipe that inserts ahead of them. */
static void test_pre_move_under_a_track_print(void) {
  printf("test_pre_move_under_a_track_print\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 24000 };
  static float y[PRE + POST];
  static const int32_t types[] = {LE_FX_HP_GATE, LE_FX_VINYL, LE_FX_HP_GATE};
  static const uint64_t ids[] = {9, 1, 3};
  static const float vols[2] = {1.0f, 0.5f};
  for (int v = 0; v < 2; ++v) {
    double pk[2];
    for (int printed = 0; printed < 2; ++printed) {
      le_engine* a = lofi_tone_loop(printed ? LE_CACHE_DEFAULT_CAP_BYTES : 0);
      le_fx_recipe r;
      lofi_recipe_of(&r, 3, types, ids);
      r.params[0][0] = r.params[2][0] = 0.0f; /* high-pass off: neutral */
      r.pre_count = 2;
      CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 1, &r) ==
            LE_OK);
      CHECK(le_engine_set_track_volume(a, 0, vols[v]) == LE_OK);
      drain(a);
      if (printed) {
        CHECK(lofi_track_engage(a));
      } else {
        pump_frames(a, 0.0f, 48000);
      }
      lofi_play(a, y, PRE);
      r.pre_count = 1;
      CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 2, &r) ==
            LE_OK);
      drain(a);
      lofi_play(a, y + PRE, POST);
      pk[printed] = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
      le_engine_destroy(a);
    }
    printf("  volume %.1f, [N, Vinyl | N] -> [N | Vinyl, N]: 20-150 Hz peak "
           "%.2e printed, %.2e live (bar %.2e)\n", vols[v], pk[1], pk[0], bar);
    CHECK(pk[1] < bar || pk[1] < 1.5 * pk[0]);
  }
  /* A high-pass inserted ahead of the printed Pre run, which grows by one:
   * the run the print stood for follows its entries to slots 1 and 2. A
   * count booked at the print left the Vinyl after it, run again over a
   * print that carried it: 8.7 times the bar. */
  {
    le_engine* a = lofi_tone_loop(LE_CACHE_DEFAULT_CAP_BYTES);
    le_fx_recipe r;
    lofi_recipe_of(&r, 3, types, ids);
    r.params[0][0] = r.params[2][0] = 0.0f;
    r.pre_count = 2;
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 1, &r) == LE_OK);
    CHECK(le_engine_set_track_volume(a, 0, 0.5f) == LE_OK);
    drain(a);
    CHECK(lofi_track_engage(a));
    lofi_play(a, y, PRE);
    static const int32_t grown[] = {LE_FX_HP_GATE, LE_FX_HP_GATE, LE_FX_VINYL,
                                    LE_FX_HP_GATE};
    static const uint64_t grown_ids[] = {5, 9, 1, 3};
    le_fx_recipe d;
    lofi_recipe_of(&d, 4, grown, grown_ids);
    d.params[1][0] = d.params[3][0] = 0.0f;
    d.pre_count = 3;
    CHECK(le_engine_set_fx_recipe(a, LE_FX_OWNER_TRACK, 0, 0, 2, &d) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, POST);
    const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    printf("  volume 0.5, HP 0.35 inserted ahead of [N, Vinyl | N]: 20-150 Hz "
           "peak %.2e printed (bar %.2e)\n", pk, bar);
    CHECK(pk < bar);
    le_engine_destroy(a);
  }
}

/* A Vinyl that a single-entry edit brings into a playing chain, by a
 * retype or into a slot a count brings in, enters as a recipe's does
 * (SEG-130): its low band warms with the output dry, then fades in from
 * nothing. Handed the slot's settled ramp, it added its whole DC in one
 * sample, 23 times the bar. */
static void test_vinyl_retyped_in_fades_in(void) {
  printf("test_vinyl_retyped_in_fades_in\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 24000 };
  static float y[PRE + POST];
  for (int mode = 0; mode < 2; ++mode) {
    le_engine* a = lofi_tone_loop(0);
    CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_count(a, 0, 0, 1, 1) == LE_OK);
    drain(a);
    pump_frames(a, 0.0f, 24000);
    lofi_play(a, y, PRE);
    const int s = mode; /* 0: the Tremolo retyped; 1: a slot counted in */
    CHECK(le_engine_set_lane_fx(a, 0, 0, s, LE_FX_VINYL) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, s, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, s, 2, 0.0f) == LE_OK);
    if (mode == 1) CHECK(le_engine_set_lane_fx_count(a, 0, 0, 2, 2) == LE_OK);
    drain(a);
    lofi_play(a, y + PRE, POST);
    const double pk = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
    const double dc = lofi_dc_step(y, PRE - 96, 200);
    printf("  %s: 20-150 Hz peak %.2e (bar %.2e); 1 ms step %.3f\n",
           mode == 0 ? "retyped" : "counted in", pk, bar, dc);
    CHECK(pk < bar);
    le_engine_destroy(a);
  }
}

/* An edit landing on every side of the end of a print's hold (SEG-130):
 * the frames before it, the frame it ends on, and every millisecond of the
 * 5 ms after it, on a lane print and on a whole-track one. The edits
 * retype the Vinyl, empty the chain, or publish a recipe that replaces it
 * with another Vinyl. The low band the Vinyl added leaves once, over
 * LE_FX_LOW_FADE_MS: no 1 ms mean steps by a tenth of the DC, where
 * counting it twice stepped by nearly all of it. */
static void test_vinyl_edit_at_the_hold_end_counts_the_low_band_once(void) {
  printf("test_vinyl_edit_at_the_hold_end_counts_the_low_band_once\n");
  /* The print stops on the volume step at PRE; its hold ends 2160 frames
   * later at 48 kHz. */
  const int ats[] = {2096, 2152, 2160, 2161, 2162, 2168,
                     2209, 2257, 2305, 2353, 2401};
  enum { NA = (int)(sizeof(ats) / sizeof(ats[0])) };
  enum { PRE = 24000, POST = 14400, AT_MAX = 2401 };
  static float y[PRE + AT_MAX + POST];
  const char* names[3] = {"retyped", "emptied", "recipe"};
  for (int track = 0; track < 2; ++track) {
    for (int edit = 0; edit < 3; ++edit) {
      double worst = 0.0;
      int worst_at = 0;
      for (int k = 0; k < NA; ++k) {
        const int at = ats[k];
        le_engine* a = lofi_vinyl_loop_on(LE_CACHE_DEFAULT_CAP_BYTES, track);
        const int32_t owner = track ? LE_FX_OWNER_TRACK : LE_FX_OWNER_LANE;
        le_fx_recipe r;
        if (edit == 2) {
          lofi_vinyl_recipe(&r, 1);
          CHECK(le_engine_set_fx_recipe(a, owner, 0, 0, 1, &r) == LE_OK);
          drain(a);
        }
        CHECK(track ? lofi_track_engage(a) : lofi_vinyl_engage(a));
        lofi_play(a, y, PRE);
        CHECK(le_engine_set_lane_volume(a, 0, 0, 0.999f) == LE_OK);
        drain(a);
        lofi_play(a, y + PRE, at);
        if (edit == 0) {
          CHECK((track ? le_engine_set_track_fx(a, 0, 0, LE_FX_TREMOLO)
                       : le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO)) ==
                LE_OK);
          CHECK((track ? le_engine_set_track_fx_param(a, 0, 0, 1, 0.0f)
                       : le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.0f)) ==
                LE_OK);
        } else if (edit == 1) {
          CHECK((track ? le_engine_set_track_fx_count(a, 0, 0, 0)
                       : le_engine_set_lane_fx_count(a, 0, 0, 0, 0)) == LE_OK);
        } else {
          lofi_vinyl_recipe(&r, 2);
          CHECK(le_engine_set_fx_recipe(a, owner, 0, 0, 2, &r) == LE_OK);
        }
        drain(a);
        lofi_play(a, y + PRE + at, POST);
        const le_track* tr = &a->tracks[0];
        CHECK((track ? tr->bus_run.book : tr->lanes[0].run.book) == 0);
        /* From 2 ms before the edit to 200 ms after it, against the DC the
         * print played before it. */
        const double step = lofi_dc_step(y, PRE + at - 96, 202);
        double dc = 0.0;
        for (int i = PRE - 480; i < PRE; ++i) dc += y[i];
        dc /= 480.0;
        CHECK(dc > 0.2);
        if (step / dc > worst) {
          worst = step / dc;
          worst_at = at;
        }
        le_engine_destroy(a);
      }
      printf("  %s %s: largest 1 ms step %.3f of the DC (at %d)\n",
             track ? "track" : "lane", names[edit], worst, worst_at);
      CHECK(worst < 0.1);
    }
  }
}

/* The track's Vinyl switched off while the whole-track print plays: as
 * test_printed_vinyl_edits_have_no_thump's lane edits. */
static void test_track_printed_vinyl_off_has_no_thump(void) {
  printf("test_track_printed_vinyl_off_has_no_thump\n");
  const double bar = lofi_vinyl_hand_back_bar();
  enum { PRE = 24000, POST = 19200 };
  static float y[PRE + POST];
  le_engine* a = lofi_vinyl_loop_on(LE_CACHE_DEFAULT_CAP_BYTES, 1);
  CHECK(lofi_track_engage(a));
  lofi_play(a, y, PRE);
  CHECK(le_engine_set_track_fx_enabled(a, 0, 0, 0) == LE_OK);
  drain(a);
  lofi_play(a, y + PRE, POST);
  const le_track* tr = &a->tracks[0];
  CHECK(tr->bus_run.book == 0 && tr->track_back_ent == NULL);
  const double peak = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
  printf("  track Vinyl off under its print: 20-150 Hz peak %.2e (bar %.2e)\n",
         peak, bar);
  CHECK(peak < bar);
  le_engine_destroy(a);
}

/* A whole-track print that stops while a part keeps its own print holds
 * only for the chains that come back live (SEG-130). Here the part's Vinyl
 * goes on in its own print and the track's Pre run is a Tremolo, so no
 * chain the print stood for carries a slow DC: the track print stops at
 * once, the part's print carrying the DC on, under the hand-back bar. */
static void test_track_hand_back_hold_skips_printed_parts(void) {
  printf("test_track_hand_back_hold_skips_printed_parts\n");
  const double bar = lofi_vinyl_hand_back_bar();
  le_engine* a = lofi_vinyl_loop(LE_CACHE_DEFAULT_CAP_BYTES);
  CHECK(lofi_vinyl_engage(a));
  CHECK(le_engine_set_track_fx(a, 0, 0, LE_FX_TREMOLO) == LE_OK);
  CHECK(le_engine_set_track_fx_param(a, 0, 0, 1, 0.0f) == LE_OK);
  CHECK(le_engine_set_track_fx_count(a, 0, 1, 1) == LE_OK);
  drain(a);
  le_track* tr = &a->tracks[0];
  for (int f = 0; f < 20 * LOFI_LOOP; f += 256) {
    le_lane_cache_info info;
    for (int k = 0; k < 3000; ++k) {
      le_engine_get_track_cache(a, 0, &info);
      if (info.state != LE_CACHE_RENDERING) break;
      test_sleep_ms(1);
    }
    if (load_i32(&tr->a_track_cache_active) && cache_engaged(a, 0, 0)) break;
    pump_frames(a, 0.0f, 256);
  }
  CHECK(load_i32(&tr->a_track_cache_active) && cache_engaged(a, 0, 0) == 1);
  enum { PRE = 24000, POST = 19200 };
  static float y[PRE + POST];
  lofi_play(a, y, PRE);
  CHECK(le_engine_set_track_fx_param(a, 0, 0, 1, 0.001f) == LE_OK);
  drain(a);
  lofi_play(a, y + PRE, 64);
  CHECK(!load_i32(&tr->a_track_cache_active));
  CHECK(tr->track_back_ent == NULL && tr->bus_run.book == 0);
  lofi_play(a, y + PRE + 64, POST - 64);
  const double peak = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, 48000);
  printf("  track print stopped at once; lane print engaged %d; 20-150 Hz peak "
         "%.2e (bar %.2e)\n", cache_engaged(a, 0, 0), peak, bar);
  CHECK(cache_engaged(a, 0, 0) == 1);
  CHECK(peak < bar);
  le_engine_destroy(a);
}

/* The amplitude at [hz] of [n] frames of [y] at 48 kHz, Hann-windowed (one
 * Goertzel bin). */
static double lofi_bin(const float* y, int n, double hz) {
  const double w = 2.0 * M_PI * hz / 48000.0;
  const double c = 2.0 * cos(w);
  double s1 = 0.0;
  double s2 = 0.0;
  for (int i = 0; i < n; ++i) {
    const double h = 1.0 - cos(2.0 * M_PI * i / n);
    const double v = h * y[i] + c * s1 - s2;
    s2 = s1;
    s1 = v;
  }
  return sqrt(s1 * s1 + s2 * s2 - c * s1 * s2) * 2.0 / n;
}

/* An undo while a lane print plays (SEG-130): the print no longer has the
 * lane's content, so it is not read on, and the undone layer (a 300 Hz
 * tone) is gone as soon as it is from the same lane played live. A printed
 * Vinyl's DC, as the print carried it where it stopped, fades out no
 * louder than the same undo moves it in live play. With a Vinyl and with a
 * Drive. */
static void test_undo_under_a_print_plays_the_undo(void) {
  printf("test_undo_under_a_print_plays_the_undo\n");
  const double bar = lofi_vinyl_hand_back_bar();
  const int32_t kinds[2] = {LE_FX_VINYL, LE_FX_DRIVE};
  for (int k = 0; k < 2; ++k) {
    le_engine* ab[2];
    for (int i = 0; i < 2; ++i) {
      ab[i] = lofi_vinyl_loop(i == 0 ? LE_CACHE_DEFAULT_CAP_BYTES : 0);
      if (kinds[k] != LE_FX_VINYL) {
        CHECK(le_engine_set_lane_fx(ab[i], 0, 0, 0, kinds[k]) == LE_OK);
        drain(ab[i]);
      }
      CHECK(le_engine_record(ab[i], 0) == LE_OK);
      drain(ab[i]);
    }
    float in[64];
    float out[128];
    for (int f = 0; f < LOFI_LOOP; f += 64) {
      for (int i = 0; i < 64; ++i) {
        in[i] = (float)(0.25 * sin(2.0 * M_PI * 300.0 * (double)(f + i) /
                                   48000.0));
      }
      for (int i = 0; i < 2; ++i) le_engine_process(ab[i], out, in, 64);
    }
    for (int i = 0; i < 2; ++i) {
      CHECK(le_engine_record(ab[i], 0) == LE_OK);
      drain(ab[i]);
      pump_frames(ab[i], 0.0f, 4000);
      drain(ab[i]);
      settle_layers(ab[i]);
    }
    /* The print, waited for as the cache tests do (cache_wait_state): a
     * tick registers the key, the settle window passes in frames, the render
     * is waited for without advancing them, and it engages at the next
     * loop top its run allows (le_run_matches_print: within two tops of the
     * take's end). Both engines advance alike, so they stay in step. Polls
     * between pumps let a render slowed by a loaded machine land after
     * that window, and the print then never engaged. */
    {
      le_lane_cache_info info;
      le_engine_get_lane_cache(ab[0], 0, 0, &info);
    }
    for (int i = 0; i < 2; ++i) pump_frames(ab[i], 0.0f, CACHE_SETTLE);
    CHECK(cache_wait_state(ab[0], 0, 0, LE_CACHE_CACHED, 30000));
    for (int q = 0; q < 32 && cache_engaged(ab[0], 0, 0) != 1; ++q) {
      for (int i = 0; i < 2; ++i) pump_frames(ab[i], 0.0f, LOFI_LOOP / 4);
    }
    CHECK(cache_engaged(ab[0], 0, 0) == 1 && cache_engaged(ab[1], 0, 0) == 0);
    enum { PRE = 24000, N = 19200 };
    static float ya[PRE + N];
    static float yb[PRE + N];
    lofi_play(ab[0], ya, PRE);
    lofi_play(ab[1], yb, PRE);
    for (int i = 0; i < 2; ++i) {
      le_snapshot sn;
      le_engine_get_snapshot(ab[i], &sn);
      for (int u = 0; u < sn.tracks[0].undo_depth; ++u) le_engine_undo(ab[i], 0);
    }
    lofi_play(ab[0], ya + PRE, N);
    lofi_play(ab[1], yb + PRE, N);
    const le_lane* ln = &ab[0]->tracks[0].lanes[0];
    CHECK(ln->back_ent == NULL && ln->run.book == 0);
    /* 300 Hz over the 30 ms before the undo and the 30 ms after it, against
     * live play: 1 kHz and 300 Hz each fall on whole bins of 1440 frames. */
    const double before = lofi_bin(ya + PRE - 1440, 1440, 300.0);
    const double ta = lofi_bin(ya + PRE, 1440, 300.0);
    const double tb = lofi_bin(yb + PRE, 1440, 300.0);
    const double peak = lofi_band_peak(ya, PRE + N, PRE, PRE + N, 48000);
    const double live = lofi_band_peak(yb, PRE + N, PRE, PRE + N, 48000);
    printf("  %s: 300 Hz before the undo %.4f, in 30 ms after it %.4f (live "
           "%.4f); 20-150 Hz peak %.2e (live %.2e, bar %.2e)\n",
           k == 0 ? "Vinyl" : "Drive", before, ta, tb, peak, live, bar);
    CHECK(before > 0.005);
    CHECK(ta <= tb + 0.02 * before);
    /* The undo changes what the Vinyl's DC follows, so live play moves it
     * too: the print's DC, kept where it stopped (le_wet_entry.low), fades
     * no louder than that. */
    if (kinds[k] == LE_FX_VINYL) CHECK(peak < live);
    for (int i = 0; i < 2; ++i) le_engine_destroy(ab[i]);
  }
}

/* A whole-track print handing the track's Vinyl back (SEG-130), as
 * test_vinyl_print_hand_back_has_no_thump's lane print does: the part's
 * level moves too little to hear, the print plays on while the track's Pre
 * run warms under it, then crossfades to it. */
static void test_vinyl_track_print_hand_back_has_no_thump(void) {
  printf("test_vinyl_track_print_hand_back_has_no_thump\n");
  const double bar = lofi_vinyl_hand_back_bar();
  le_engine* a = lofi_vinyl_loop_on(LE_CACHE_DEFAULT_CAP_BYTES, 1);
  le_track* tr = &a->tracks[0];
  /* Polling the telemetry drives the cache (le_engine_get_track_cache). */
  for (int f = 0; f < 12 * LOFI_LOOP; f += 256) {
    le_lane_cache_info info;
    for (int k = 0; k < 3000; ++k) {
      le_engine_get_track_cache(a, 0, &info);
      if (info.state != LE_CACHE_RENDERING) break;
      test_sleep_ms(1);
    }
    if (info.engaged) break;
    pump_frames(a, 0.0f, 256);
  }
  pump_frames(a, 0.0f, 64);
  CHECK(load_i32(&tr->a_track_cache_active));
  CHECK(tr->track_print_ent != NULL && tr->track_print_slow == 1);
  enum { PRE = 24000, POST = 19200 };
  static float y[PRE + POST];
  lofi_play(a, y, PRE);
  CHECK(le_engine_set_lane_volume(a, 0, 0, 0.999f) == LE_OK);
  drain(a);
  lofi_play(a, y + PRE, 64);
  CHECK(!load_i32(&tr->a_track_cache_active));
  CHECK(tr->track_back_ent != NULL && tr->track_back.w == 1.0f);
  CHECK(tr->track_back.hold > 0 && tr->bus.fx.enable_warmup[0] > 0);
  lofi_play(a, y + PRE + 64, POST - 64);
  CHECK(tr->track_back_ent == NULL && tr->bus_run.book == 0);
  CHECK(tr->bus.fx.enable_mix[0] == 1.0f);
  const int sr = 48000;
  const double steady = lofi_band_peak(y, PRE + POST, PRE - sr / 4, PRE, sr);
  const double peak = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, sr);
  printf("  track print hand-back: 20-150 Hz peak %.2e (bar %.2e, steady "
         "%.2e)\n", peak, bar, steady);
  CHECK(peak < bar);
  le_engine_destroy(a);
}

/* [n] frames of a 1 kHz tone at 0.25 from frame [k] (or silence, [tone]
 * 0) through stereo [e], its left output into [y] when not NULL. */
static void lofi_feed_stereo(le_engine* e, int64_t k, int n, int tone,
                             float* y) {
  float in[64];
  float o[128];
  for (int f = 0; f < n; f += 64) {
    const int m = n - f < 64 ? n - f : 64;
    for (int i = 0; i < m; ++i) {
      in[i] = tone ? (float)(0.25 * sin(2.0 * M_PI * 1000.0 *
                                        (double)(k + f + i) / 48000.0))
                   : 0.0f;
    }
    le_engine_process(e, o, in, (uint32_t)m);
    if (y != NULL) {
      for (int i = 0; i < m; ++i) y[f + i] = o[2 * i];
    }
  }
}

/* The heard image handing the vinyl back (SEG-130): a take recorded through
 * a monitor Vinyl plays its image, the lane's own Vinyl idle in its Pre
 * run. Switched to the clean take, the image plays on while that Vinyl
 * warms under it, then crossfades to it as a print does. Through a 20-150 Hz
 * band the switch stays 25 dB under a plain 5 ms switch of the Vinyl. */
static void test_vinyl_image_hand_back_has_no_thump(void) {
  printf("test_vinyl_image_hand_back_has_no_thump\n");
  const double bar = lofi_vinyl_hand_back_bar();
  le_engine* e = heard_engine(48000);
  CHECK(le_engine_set_fx_cache_cap(e, 0) == LE_OK); /* no print: the chain */
  CHECK(le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_VINYL) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 0, 1.0f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 2, 0.0f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_count(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_VINYL) == LE_OK);
  CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 0, 1.0f) == LE_OK);
  CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 2, 0.0f) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 1) == LE_OK);
  drain(e);
  /* The monitor's Vinyl settles on the tone before the take starts. */
  int64_t k = 0;
  lofi_feed_stereo(e, k, 24000, 1, NULL);
  k += 24000;
  le_record_image image = heard_image(7, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  lofi_feed_stereo(e, k, LOFI_LOOP, 1, NULL);
  k += LOFI_LOOP;
  CHECK(le_engine_record(e, 0) == LE_OK);
  lofi_feed_stereo(e, k, 640, 1, NULL);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  drain(e);
  lofi_feed_stereo(e, 0, 24000, 0, NULL);
  const le_heard* h = &e->heard[0][0];
  const le_fx_state* fx = &e->tracks[0].lanes[0].fx;
  CHECK(h->mix == 1.0f);
  enum { PRE = 24000, POST = 19200 };
  static float y[PRE + POST];
  lofi_feed_stereo(e, 0, PRE, 0, y);
  CHECK(le_engine_set_lane_source(e, 0, 0, LE_LANE_SOURCE_CLEAN) == LE_OK);
  drain(e);
  lofi_feed_stereo(e, 0, 64, 0, y + PRE);
  /* The image plays on while the lane's Vinyl warms under it. */
  CHECK(h->mix == 1.0f && h->leaving == 1);
  CHECK(h->back.hold > 0 && fx->enable_warmup[0] > 0);
  lofi_feed_stereo(e, 0, POST - 64, 0, y + PRE + 64);
  CHECK(h->mix == 0.0f && h->leaving == 0);
  CHECK(fx->enable_mix[0] == 1.0f);
  const int sr = 48000;
  const double steady = lofi_band_peak(y, PRE + POST, PRE - sr / 4, PRE, sr);
  const double peak = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, sr);
  printf("  image hand-back: 20-150 Hz peak %.2e (bar %.2e, steady %.2e)\n",
         peak, bar, steady);
  CHECK(peak < bar);
  le_engine_destroy(e);
}

/* An input chain edit mid-take (SEG-130), with the take tapped at the
 * chain's Pre run (#1741: its lane has a Post entry) and untapped (it
 * records the whole chain). Each case edits a chain of Vinyls (V),
 * depth-0 Tremolos (T) and a high-pass at 0.35 (H):
 *
 * - an entry taken out lets its DC go where it was: a Pre Vinyl's ahead of
 *   the tap, a Post one's after it, kept while it fades (a count drop can
 *   leave no Post entry);
 * - an edit that moves the tap across a Vinyl (the Pre run moved, or an
 *   entry deleted with it) fades the low band of what crosses out of the
 *   take, which takes the part above 20 Hz in one sample, as a delete does;
 * - a high-pass after a Pre Vinyl, deleted, lets the DC it blocked into
 *   the monitor's output as it does untapped.
 *
 * Each take's 20-150 Hz peak after the edit is under the larger of the
 * untapped take's and the delete's, the Vinyl's own cut above 20 Hz, by
 * 25 % at most; so is the monitor's output against its untapped twin's. */
typedef struct {
  const char* name;
  int bn, bpre;
  int32_t bt[4];
  int kind; /* 0 recipe to [nn, npre, nt, ni], 1 retype slot [arg] to a
             * Tremolo, 2 count to [arg] */
  int arg;
  int nn, npre;
  int32_t nt[4];
  uint64_t ni[4];
} lofi_take_case;

static void lofi_take_recipe(le_engine* e, int n, int pre, const int32_t* t,
                             const uint64_t* ids, uint32_t rev) {
  le_fx_recipe r;
  memset(&r, 0, sizeof(r));
  r.enabled = 1;
  r.count = n;
  r.pre_count = pre;
  for (int s = 0; s < n; ++s) lofi_recipe_slot(&r, s, t[s], ids[s]);
  CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_MONITOR, 0, 0, rev, &r) ==
        LE_OK);
}

static void test_monitor_take_lets_a_vinyl_go_where_it_was(void) {
  printf("test_monitor_take_lets_a_vinyl_go_where_it_was\n");
  enum { V = LE_FX_VINYL, T = LE_FX_TREMOLO, H = LE_FX_HP_GATE };
  static const lofi_take_case cases[] = {
      {"recipe deletes Pre V [V|T]->[|T]", 2, 1, {V, T}, 0, 0, 1, 0, {T},
       {2}},
      {"Pre V retyped [V|T]", 2, 1, {V, T}, 1, 0, 0, 0, {0}, {0}},
      {"count drops Post V [T|V]->[T]", 2, 1, {T, V}, 2, 1, 0, 0, {0}, {0}},
      {"Pre run moved [V|T]->[|V,T]", 2, 1, {V, T}, 0, 0, 2, 0, {V, T},
       {1, 2}},
      {"Pre run moved [|V,T]->[V|T]", 2, 0, {V, T}, 0, 0, 2, 1, {V, T},
       {1, 2}},
      {"count drop [T|V,V]->[T,V]", 3, 1, {T, V, V}, 2, 2, 0, 0, {0}, {0}},
      {"delete Post V, Pre run moved [T|V,T]->[T,T|]", 3, 1, {T, V, T}, 0,
       0, 2, 2, {T, T}, {1, 3}},
      {"delete Pre V, Pre run moved [T,T,V,T|]->[T|T,T]", 4, 4, {T, T, V, T},
       0, 0, 3, 1, {T, T, T}, {1, 2, 4}},
      {"recipe deletes Post H [V|H]->[V|]", 2, 1, {V, H}, 0, 0, 1, 1, {V},
       {1}},
      {"count drops Post H [V|H]->[V]", 2, 1, {V, H}, 2, 1, 0, 0, {0}, {0}},
  };
  enum { N = 48000, EDIT = 24000, CASES = sizeof(cases) / sizeof(cases[0]) };
  static float y[N];
  static float mo[N];
  double cut = 0.0;
  for (int k = 0; k < CASES; ++k) {
    const lofi_take_case* c = &cases[k];
    /* Entry s has id s + 1; a recipe's entries name the ones they keep. */
    uint64_t bi[4];
    for (int s = 0; s < c->bn; ++s) bi[s] = (uint64_t)(1 + s);
    double pk[2];
    double pm[2];
    for (int tapped = 0; tapped < 2; ++tapped) {
      le_engine* e = heard_engine(96000);
      lofi_take_recipe(e, c->bn, c->bpre, c->bt, bi, 1);
      if (tapped) {
        CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
        CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 1, 0.0f) == LE_OK);
        CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
      }
      drain(e);
      lofi_feed_stereo(e, 0, 48000, 1, NULL); /* the Vinyls settle */
      le_record_image image = heard_image(51, 1);
      CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
      lofi_feed_stereo(e, 48000, EDIT, 1, mo);
      if (c->kind == 0) {
        lofi_take_recipe(e, c->nn, c->npre, c->nt, c->ni, 2);
      } else if (c->kind == 1) {
        CHECK(le_engine_set_monitor_input_fx(e, 0, c->arg, LE_FX_TREMOLO) ==
              LE_OK);
        CHECK(le_engine_set_monitor_input_fx_param(e, 0, c->arg, 1, 0.0f) ==
              LE_OK);
      } else {
        CHECK(le_engine_set_monitor_input_fx_count(e, 0, c->arg) == LE_OK);
      }
      lofi_feed_stereo(e, 48000 + EDIT, N - EDIT, 1, mo + EDIT);
      pm[tapped] = lofi_band_peak(mo, N, EDIT, N - 2400, 48000);
      CHECK(le_engine_record(e, 0) == LE_OK);
      CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
      heard_silence(e, 960, 64, NULL);
      float* pl = NULL;
      float* pr = NULL;
      CHECK(le_heard_planes(e, 0, 0,
                            load_i32(&e->tracks[0].lanes[0].a_live), &pl,
                            &pr));
      const int32_t len = load_i32(&e->tracks[0].lanes[0].a_len);
      CHECK(pl != NULL && len >= N);
      pk[tapped] = 1.0;
      if (pl != NULL && len >= N) {
        memcpy(y, pl, sizeof(y));
        pk[tapped] = lofi_band_peak(y, N, EDIT, N - 2400, 48000);
      }
      le_engine_destroy(e);
    }
    if (k == 0) cut = pk[0];
    printf("  %-48s take %.2e tapped, %.2e untapped; monitor %.2e, "
           "%.2e\n", c->name, pk[1], pk[0], pm[1], pm[0]);
    CHECK(pk[1] < 1.25 * (pk[0] > cut ? pk[0] : cut));
    CHECK(pm[1] < 1.25 * pm[0] + 1e-4);
  }
}

/* A reopen resets every chain (le_engine_reset_runtime), and what an edit
 * left fading goes with it: a lane whose Vinyl was removed within 100 ms
 * of a retained reopen plays nothing of that Vinyl after it, as a lane
 * whose fade had ended does. */
static void test_reopen_drops_a_fading_low_band(void) {
  printf("test_reopen_drops_a_fading_low_band\n");
  static float y[48000];
  double pk[2];
  for (int done = 0; done < 2; ++done) {
    le_engine* a = lofi_vinyl_loop(0);
    pump_frames(a, 0.0f, 24000);
    CHECK(le_engine_set_lane_fx_count(a, 0, 0, 0, 0) == LE_OK);
    drain(a);
    lofi_play(a, y, done ? 9600 : 64);
    CHECK((a->tracks[0].lanes[0].fx.ghost_slots != 0ull) == !done);
    int32_t outcome = -1;
    int32_t mask = -1;
    CHECK(le_engine_reopen_configured(a, 48000, 1, 1, 20000, &outcome,
                                      &mask) == LE_OK);
    CHECK(a->tracks[0].lanes[0].fx.ghost_slots == 0ull);
    CHECK(le_engine_play(a, 0) == LE_OK);
    drain(a);
    lofi_play(a, y, 48000);
    pk[done] = lofi_band_peak(y, 48000, 0, 24000, 48000);
    le_engine_destroy(a);
  }
  printf("  Vinyl removed, then a reopen: 20-150 Hz peak %.2e while it "
         "faded, %.2e after\n", pk[0], pk[1]);
  CHECK(pk[0] < 2.0 * pk[1] + 1e-4);
}

/* A Cut clears every chain's tails, and a monitor's input sounds on
 * through it. A monitor Vinyl removed 128 frames before the Cut lets its
 * DC go over LE_FX_LOW_FADE_MS as it would have without the Cut: its
 * 20-150 Hz peak from the delete on is under twice the same Cut's with the
 * Vinyl kept, which is the Cut's own. */
static void test_monitor_cut_lets_a_vinyl_fade(void) {
  printf("test_monitor_cut_lets_a_vinyl_fade\n");
  enum { PRE = 24000, N = PRE + 24000 };
  static float y[N];
  double pk[2];
  for (int del = 0; del < 2; ++del) {
    le_engine* e = heard_engine(96000);
    CHECK(le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_VINYL) == LE_OK);
    CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 2, 0.0f) == LE_OK);
    CHECK(le_engine_set_monitor_input_fx_count(e, 0, 1) == LE_OK);
    drain(e);
    lofi_feed_stereo(e, 0, 48000, 1, NULL); /* the Vinyl settles */
    lofi_feed_stereo(e, 48000, PRE, 1, y);
    if (del) CHECK(le_engine_set_monitor_input_fx_count(e, 0, 0) == LE_OK);
    lofi_feed_stereo(e, 48000 + PRE, 128, 1, y + PRE);
    CHECK(le_engine_cut_sound(e) == LE_OK);
    lofi_feed_stereo(e, 48000 + PRE + 128, N - PRE - 128, 1,
                     y + PRE + 128);
    pk[del] = lofi_band_peak(y, N, PRE, N, 48000);
    le_engine_destroy(e);
  }
  printf("  monitor Cut: 20-150 Hz peak %.2e, %.2e with the Vinyl removed "
         "128 frames before\n", pk[0], pk[1]);
  CHECK(pk[1] < 2.0 * pk[0] + 1e-4);
}

/* The take's left plane after it ends (the monitor muted), into [y]. */
static int lofi_take_plane(le_engine* e, float* y, int n) {
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 960, 64, NULL);
  float* pl = NULL;
  float* pr = NULL;
  const int ok = le_heard_planes(e, 0, 0,
                                 load_i32(&e->tracks[0].lanes[0].a_live), &pl,
                                 &pr) &&
                 pl != NULL && load_i32(&e->tracks[0].lanes[0].a_len) >= n;
  CHECK(ok);
  if (ok) memcpy(y, pl, sizeof(float) * (size_t)n);
  return ok;
}

/* A Cut mid-take ends it while the monitor's Pre Vinyl plays its DC on.
 * The Cut zeroes the low band the slots follow, which is no edit: a take
 * tapped at the Pre run ([Vinyl | Tremolo], its lane has a Post entry)
 * records no correction for it, so the loop it leaves wraps as the
 * untapped take's does (20-150 Hz, the loop played with the monitor muted). */
static void test_monitor_cut_mid_take_keeps_the_take(void) {
  printf("test_monitor_cut_mid_take_keeps_the_take\n");
  enum { EDIT = 24000, N = 72000 };
  static float st[2 * N];
  static float out[N];
  const int32_t t[2] = {LE_FX_VINYL, LE_FX_TREMOLO};
  const uint64_t ids[2] = {1, 2};
  double pk[2];
  for (int tapped = 0; tapped < 2; ++tapped) {
    le_engine* e = heard_engine(96000);
    lofi_take_recipe(e, 2, 1, t, ids, 1);
    if (tapped) {
      CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 1, 0.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
    }
    drain(e);
    lofi_feed_stereo(e, 0, 48000, 1, NULL); /* the Vinyl settles */
    le_record_image image = heard_image(51, 1);
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    lofi_feed_stereo(e, 48000, EDIT, 1, NULL);
    CHECK(le_engine_cut_sound(e) == LE_OK);
    lofi_feed_stereo(e, 48000 + EDIT, 24000, 1, NULL);
    CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
    CHECK(le_engine_play(e, 0) == LE_OK);
    drain(e);
    heard_silence(e, 9600, 64, NULL); /* the Play's fade settles */
    heard_silence(e, N, 64, st);
    for (int i = 0; i < N; ++i) out[i] = st[2 * i];
    pk[tapped] = lofi_band_peak(out, N, 4800, N, 48000);
    le_engine_destroy(e);
  }
  printf("  Cut mid-take, the loop played: 20-150 Hz peak %.2e tapped, "
         "%.2e untapped\n", pk[1], pk[0]);
  CHECK(pk[1] < 1.25 * pk[0] + 1e-4);
}

/* A take records the input chain while the monitor is muted, so what an
 * edit lets go there fades in the take as it does with the monitor on: a
 * Pre Vinyl deleted by recipe ([Vinyl | Tremolo] to [| Tremolo]) or by a
 * count of 0, tapped and untapped. Each muted take's 20-150 Hz peak after
 * the edit is under its unmuted twin's by 25 % at most. */
static void test_muted_monitor_take_lets_a_vinyl_fade(void) {
  printf("test_muted_monitor_take_lets_a_vinyl_fade\n");
  enum { N = 48000, EDIT = 24000 };
  static float y[N];
  const int32_t t[2] = {LE_FX_VINYL, LE_FX_TREMOLO};
  const uint64_t ids[2] = {1, 2};
  const int32_t t1[1] = {LE_FX_TREMOLO};
  const uint64_t i1[1] = {2};
  for (int how = 0; how < 2; ++how) {
    for (int tapped = 0; tapped < 2; ++tapped) {
      double pk[2];
      for (int muted = 0; muted < 2; ++muted) {
        le_engine* e = heard_engine(96000);
        lofi_take_recipe(e, 2, 1, t, ids, 1);
        if (tapped) {
          CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
          CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, 1, 0.0f) == LE_OK);
          CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
        }
        if (muted) CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
        drain(e);
        lofi_feed_stereo(e, 0, 48000, 1, NULL);
        le_record_image image = heard_image(51, 1);
        CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
        lofi_feed_stereo(e, 48000, EDIT, 1, NULL);
        if (how == 0) lofi_take_recipe(e, 1, 0, t1, i1, 2);
        else CHECK(le_engine_set_monitor_input_fx_count(e, 0, 0) == LE_OK);
        lofi_feed_stereo(e, 48000 + EDIT, N - EDIT, 1, NULL);
        pk[muted] = lofi_take_plane(e, y, N)
                        ? lofi_band_peak(y, N, EDIT, N - 2400, 48000) : 1.0;
        le_engine_destroy(e);
      }
      printf("  %s, %s: take %.2e muted, %.2e unmuted\n",
             how ? "count 0" : "recipe delete", tapped ? "tapped" : "untapped",
             pk[1], pk[0]);
      CHECK(pk[1] < 1.25 * pk[0] + 1e-4);
    }
  }
}

/* A Clear takes what an edit left fading with the content: a lane whose
 * Vinyl was removed 64 frames before a Clear plays nothing of it after a
 * session import (Clear, import into lane 0, commit, Play) or after the
 * Clear's undo, as a lane whose fade had ended does. */
/* A lane [Vinyl, [k]] playing live, settled, then slot 1 edited at once:
 * [how] 0 re-sends [k] (le_engine_set_lane_fx), 1 leaves it, 2 retypes it
 * to [to]; [y] gets 9600 frames up to the edit and the 24000 after it. */
static void lofi_retype_run(int32_t k, int how, int32_t to, float* y) {
  le_engine* a = lofi_vinyl_loop_on(0, 0);
  CHECK(le_engine_set_lane_fx(a, 0, 0, 1, k) == LE_OK);
  CHECK(le_engine_set_lane_fx_count(a, 0, 0, 2, 2) == LE_OK);
  drain(a);
  lofi_play(a, y, 14400);
  lofi_play(a, y, 9600);
  if (how != 1) {
    CHECK(le_engine_set_lane_fx(a, 0, 0, 1, how == 2 ? to : k) == LE_OK);
    drain(a);
  }
  lofi_play(a, y + 9600, 24000);
  le_engine_destroy(a);
}

/* A track (0), all-tracks (1) or output (2) chain [Vinyl, Drive] over the
 * tone loop; the Drive's type set again after 9600 frames if [resend]. */
static void lofi_resend_run(int owner, int resend, float* y) {
  le_engine* a = lofi_tone_loop(0);
  for (int s = 0; s < 2; ++s) {
    const int32_t ty = s ? LE_FX_DRIVE : LE_FX_VINYL;
    CHECK((owner == 0   ? le_engine_set_track_fx(a, 0, s, ty)
           : owner == 1 ? le_engine_set_all_tracks_fx(a, s, ty)
                        : le_engine_set_output_fx(a, 0, s, ty)) == LE_OK);
  }
  CHECK((owner == 0   ? le_engine_set_track_fx_count(a, 0, 2, 2)
         : owner == 1 ? le_engine_set_all_tracks_fx_count(a, 2)
                      : le_engine_set_output_fx_count(a, 0, 2)) == LE_OK);
  drain(a);
  lofi_play(a, y, 14400);
  lofi_play(a, y, 9600);
  if (resend) {
    CHECK((owner == 0   ? le_engine_set_track_fx(a, 0, 1, LE_FX_DRIVE)
           : owner == 1 ? le_engine_set_all_tracks_fx(a, 1, LE_FX_DRIVE)
                        : le_engine_set_output_fx(a, 0, 1, LE_FX_DRIVE)) ==
          LE_OK);
    drain(a);
  }
  lofi_play(a, y + 9600, 24000);
  le_engine_destroy(a);
}

/* A granular type set counts the low band behind it once (SEG-130). The
 * type a slot already holds changes nothing: the entry plays on, frame for
 * frame. A new type after a Vinyl, where the old entry was adding a low
 * band (taking the DC out, or driving it), crosses over to the new one's:
 * the new entry warms with the output dry while the old one's fades, then
 * fades its own in, and steps less than the same retype on master. At full
 * at once beside the fading copy, it added the low band twice. */
static void test_granular_retype_counts_a_low_band_once(void) {
  printf("test_granular_retype_counts_a_low_band_once\n");
  enum { N = 9600 + 24000 };
  static float y[N];
  static float r[N];
  static const int32_t kinds[] = {LE_FX_DRIVE,     LE_FX_EQ,
                                  LE_FX_COMPRESSOR, LE_FX_OVERDRIVE,
                                  LE_FX_FILTER,    LE_FX_VINYL};
  for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); ++i) {
    lofi_retype_run(kinds[i], 0, 0, y);
    lofi_retype_run(kinds[i], 1, 0, r);
    double d = 0.0;
    for (int f = 0; f < N; ++f) d = fmax(d, fabs((double)y[f] - r[f]));
    printf("  re-send kind %d: |y - no edit| %.2e\n", (int)kinds[i], d);
    CHECK(d == 0.0);
  }
  for (int owner = 0; owner < 3; ++owner) {
    lofi_resend_run(owner, 0, y);
    lofi_resend_run(owner, 1, r);
    double d = 0.0;
    double level = 0.0;
    for (int f = 0; f < N; ++f) {
      d = fmax(d, fabs((double)y[f] - r[f]));
      level = fmax(level, fabs((double)y[f]));
    }
    printf("  re-send, %s chain: |y - no edit| %.2e\n",
           owner == 0 ? "track" : owner == 1 ? "all-tracks" : "output", d);
    CHECK(level > 0.1);
    CHECK(d == 0.0);
  }
  /* Each retype's step on master, where the Vinyl leaves almost no DC in
   * the chain. The LPF adds nothing at its default, so nothing of it is left
   * to fade; a delay, an echo and a doubler repeat what they are first fed. */
  static const struct {
    int32_t from, to;
    double master;
  } re[] = {{LE_FX_DRIVE, LE_FX_OVERDRIVE, 1.870e-2},
            {LE_FX_DRIVE, LE_FX_DISTORTION, 2.364e-2},
            {LE_FX_DRIVE, LE_FX_TREMOLO, 1.713e-2},
            {LE_FX_DRIVE, LE_FX_DELAY, 1.708e-2},
            {LE_FX_DRIVE, LE_FX_ECHO, 1.708e-2},
            {LE_FX_DRIVE, LE_FX_DOUBLER, 1.758e-2},
            {LE_FX_LPF, LE_FX_DRIVE, 1.656e-2}};
  for (size_t i = 0; i < sizeof(re) / sizeof(re[0]); ++i) {
    lofi_retype_run(re[i].from, 2, re[i].to, y);
    const double pk = lofi_band_peak(y, N, 9600, N, 48000);
    printf("  retype kind %d to %d: 20-150 Hz peak %.2e (master %.2e)\n",
           (int)re[i].from, (int)re[i].to, pk, re[i].master);
    CHECK(pk < re[i].master);
  }
}

/* Records [n] frames of the 1 kHz tone into track [t] (from [k]), closes the
 * loop and stops the track. */
static void lofi_song_take(le_engine* a, int t, int64_t* k, int n) {
  float in[64];
  float out[128];
  le_engine_record(a, t);
  drain(a);
  for (int pass = 0; pass < 2; ++pass) {
    const int len = pass ? 600 : n;
    for (int f = 0; f < len; f += 64) {
      const int m = len - f < 64 ? len - f : 64;
      for (int i = 0; i < m; ++i, ++*k) {
        in[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * (double)*k / 48000.0));
      }
      le_engine_process(a, out, in, (uint32_t)m);
    }
    if (!pass) {
      le_engine_record(a, t);
      drain(a);
    }
  }
  CHECK(le_engine_stop_track(a, t) == LE_OK);
  drain(a);
  pump_frames(a, 0.0f, 960);
}

/* A print book that opens mid-buffer keeps its Vinyl's DC (SEG-130). In
 * Song mode a section whose lane (or, [track], whole track) plays an
 * engaged Vinyl print hands over to another and back, each Play queued to
 * the other's lap end: the 10000-frame section ends partway through a
 * buffer, where the print's slots already read masked for the buffer. The
 * book reads the snapshot's bits, so it knows the print carries the DC, and
 * when the print later stops its hand-back fades that DC instead of
 * dropping it in a sample. */
static void lofi_song_queued_play(int track) {
  enum { LEAD = 4800, POST = 24000 };
  static float y[LEAD + POST];
  le_engine* a = cache_engine(LE_CACHE_DEFAULT_CAP_BYTES);
  CHECK(le_engine_set_looper_mode(a, LE_LOOPER_MODE_SONG) == LE_OK);
  drain(a);
  int64_t k = 0;
  lofi_song_take(a, 0, &k, LOFI_LOOP);
  lofi_song_take(a, 1, &k, 10000);
  if (track) {
    CHECK(le_engine_set_track_fx(a, 0, 0, LE_FX_VINYL) == LE_OK);
    CHECK(le_engine_set_track_fx_param(a, 0, 0, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_track_fx_param(a, 0, 0, 2, 0.0f) == LE_OK);
    CHECK(le_engine_set_track_fx_count(a, 0, 1, 1) == LE_OK);
  } else {
    CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_VINYL) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 0, 1.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 2, 0.0f) == LE_OK);
    CHECK(le_engine_set_lane_fx_count(a, 0, 0, 1, 1) == LE_OK);
  }
  CHECK(le_engine_play(a, 0) == LE_OK);
  drain(a);
  CHECK(track ? lofi_track_engage(a) : lofi_vinyl_engage(a));
  const le_track* tr = &a->tracks[0];
  const le_lane* ln = &tr->lanes[0];
  CHECK((track ? tr->track_print_slow : ln->print_slow) == 1);
  CHECK(le_engine_play(a, 1) == LE_OK); /* at track 0's lap end */
  drain(a);
  pump_frames(a, 0.0f, LOFI_LOOP + 4800);
  CHECK(load_i32(track ? &tr->a_track_cache_active : &ln->a_cache_active));
  CHECK(le_engine_play(a, 0) == LE_OK); /* at track 1's, mid-buffer */
  drain(a);
  pump_frames(a, 0.0f, 10000 + 4800);
  CHECK(load_i32(&tr->a_state) == LE_TRACK_PLAYING);
  CHECK(track ? tr->track_print_ent != NULL : ln->print_ent != NULL);
  const int slow = track ? tr->track_print_slow : ln->print_slow;
  lofi_play(a, y, LEAD);
  CHECK((track ? le_engine_set_track_volume(a, 0, 0.999f)
               : le_engine_set_lane_volume(a, 0, 0, 0.999f)) == LE_OK);
  drain(a);
  lofi_play(a, y + LEAD, POST);
  const double bar = lofi_vinyl_hand_back_bar();
  const double pk = lofi_band_peak(y, LEAD + POST, LEAD, LEAD + POST, 48000);
  printf("  %s print after the queued Play: slow %d; it stops: 20-150 Hz peak "
         "%.2e (bar %.2e)\n", track ? "track" : "lane ", slow, pk, bar);
  CHECK(slow == 1);
  CHECK(pk < bar);
  le_engine_destroy(a);
}

static void test_song_queued_play_keeps_a_slow_print(void) {
  printf("test_song_queued_play_keeps_a_slow_print\n");
  lofi_song_queued_play(0);
  lofi_song_queued_play(1);
}

static void test_clear_drops_a_fading_low_band(void) {
  printf("test_clear_drops_a_fading_low_band\n");
  static float pcm[LOFI_LOOP];
  static float y[48000];
  for (int i = 0; i < LOFI_LOOP; ++i) {
    pcm[i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * i / 48000.0));
  }
  for (int how = 0; how < 2; ++how) {
    double pk[2];
    for (int done = 0; done < 2; ++done) {
      le_engine* a = lofi_vinyl_loop(0);
      pump_frames(a, 0.0f, 24000);
      CHECK(le_engine_set_lane_fx_count(a, 0, 0, 0, 0) == LE_OK);
      drain(a);
      lofi_play(a, y, done ? 9600 : 64);
      CHECK((a->tracks[0].lanes[0].fx.ghost_slots != 0ull) == !done);
      CHECK((how ? le_engine_clear_undoable(a, 0) : le_engine_clear(a, 0)) ==
            LE_OK);
      drain(a);
      CHECK(a->tracks[0].lanes[0].fx.ghost_slots == 0ull);
      lofi_play(a, y, 256);
      if (how == 0) {
        CHECK(le_engine_import_track_lane(a, 0, 0, pcm, LOFI_LOOP) == LE_OK);
        CHECK(le_engine_commit_session(a, LOFI_LOOP, 0) == LE_OK);
      } else {
        CHECK(le_engine_undo(a, 0) == LE_OK);
      }
      drain(a);
      CHECK(le_engine_play(a, 0) == LE_OK);
      drain(a);
      lofi_play(a, y, 48000);
      pk[done] = lofi_band_peak(y, 48000, 0, 24000, 48000);
      le_engine_destroy(a);
    }
    printf("  Vinyl removed, Clear, then %s: 20-150 Hz peak %.2e while it "
           "faded, %.2e after\n", how ? "undo" : "import", pk[0], pk[1]);
    CHECK(pk[0] < 2.0 * pk[1] + 1e-4);
  }
}

/* A Vinyl taken out of the chain while it plays, or replaced by another
 * kind, stops in a sample, as any entry an edit takes out does; its low
 * band fades out over LE_FX_LOW_FADE_MS instead (le_fx_low_let_go). Through
 * the 20-150 Hz band the DC does not thump: against the same edit with the
 * low band cut too, which is what it was. */
static void test_vinyl_edit_lets_its_low_band_go(void) {
  printf("test_vinyl_edit_lets_its_low_band_go\n");
  const int sr = 48000;
  enum { PRE = 24000, POST = 19200, EDITS = 5 };
  static float y[PRE + POST];
  double peak[EDITS];
  for (int edit = 0; edit < EDITS; ++edit) {
    le_engine* a = lofi_vinyl_loop(0); /* no print: the chain plays */
    if (edit >= 2) {
      /* [Tremolo, Vinyl, Tremolo], both Tremolos at depth 0. */
      CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx(a, 0, 0, 1, LE_FX_VINYL) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 1, 0, 1.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 1, 2, 0.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx(a, 0, 0, 2, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 2, 1, 0.0f) == LE_OK);
      CHECK(le_engine_set_lane_fx_count(a, 0, 0, 3, 3) == LE_OK);
      drain(a);
    }
    pump_frames(a, 0.0f, sr / 2);
    lofi_play(a, y, PRE);
    if (edit == 0 || edit == 4) {
      CHECK(le_engine_set_lane_fx_count(a, 0, 0, 0, 0) == LE_OK);
    } else if (edit == 1) {
      CHECK(le_engine_set_lane_fx(a, 0, 0, 0, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 0, 1, 0.0f) == LE_OK);
    } else {
      /* Mid-chain: retyped in place (2), or removed, the entries after it
       * moving up (3). */
      CHECK(le_engine_set_lane_fx(a, 0, 0, 1, LE_FX_TREMOLO) == LE_OK);
      CHECK(le_engine_set_lane_fx_param(a, 0, 0, 1, 1, 0.0f) == LE_OK);
      if (edit == 3) {
        CHECK(le_engine_set_lane_fx_count(a, 0, 0, 2, 2) == LE_OK);
      }
    }
    drain(a);
    lofi_play(a, y + PRE, 64);
    /* The Vinyl's slot holds the ghost: 0, or 1 in the longer chain. */
    CHECK(a->tracks[0].lanes[0].fx.ghost_mix[edit >= 2 ? 1 : 0] > 0.9f);
    lofi_play(a, y + PRE + 64, POST - 64);
    CHECK(a->tracks[0].lanes[0].fx.ghost_slots == 0ull);
    peak[edit] = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, sr);
    le_engine_destroy(a);
  }
  /* The same edits with the DC cut as well: the run before them, less its
   * own low band, then the dry tone. */
  le_engine* a = lofi_vinyl_loop(0);
  pump_frames(a, 0.0f, sr / 2);
  lofi_play(a, y, PRE);
  for (int i = 0; i < POST; ++i) {
    y[PRE + i] = (float)(0.25 * sin(2.0 * M_PI * 1000.0 * (i + 0.5) / sr));
  }
  le_engine_destroy(a);
  const double cut = lofi_band_peak(y, PRE + POST, PRE, PRE + POST, sr);
  printf("  20-150 Hz peak, a cut being %.2e: taken out %.2e, retyped %.2e; "
         "mid-chain retyped %.2e, removed %.2e, chain emptied %.2e\n", cut,
         peak[0], peak[1], peak[2], peak[3], peak[4]);
  for (int edit = 0; edit < EDITS; ++edit) {
    CHECK(peak[edit] < pow(10.0, -20.0 / 20.0) * cut);
  }
}

/* A slot's low band is its entry's (SEG-130). A Vinyl switched off and
 * faded out, its slot retyped to a Chorus that runs and then reset (a Stop,
 * an arm), leaves no ghost: what it tracked went with its entry, and only a
 * sounding slow-low entry an edit takes out leaves one. A Stop with a lane
 * Vinyl running makes none either. A non-finite frame of input does not
 * stay in the low band. */
static void test_vinyl_low_band_is_its_entrys(void) {
  printf("test_vinyl_low_band_is_its_entrys\n");
  const int sr = 48000;
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  le_fx_state* fx = dyn_state(LE_FX_VINYL, sr);
  CHECK(le_fx_prepare(fx, 0, LE_FX_CHORUS, sr) == LE_OK);
  fx->clocked = 1;
  types[0] = LE_FX_VINYL;
  le_fx_defaults(LE_FX_VINYL, params[0]);
  params[0][0] = 1.0f;
  params[0][2] = 0.0f;
  int k = 0;
  for (; k < sr; ++k) {
    float l = 0.25f * sinf(2.0f * 3.14159265f * 1000.0f * k / sr);
    float r = l;
    fx->clock = (uint32_t)k;
    const int32_t en = k < sr / 2;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, &en);
  }
  CHECK(fx->enable_low_mix[0] == 0.0f && (fx->low_slots & 1u));
  le_fx_entry_renew(fx, 0, LE_FX_CHORUS, 1, 0);
  CHECK(fx->ghost_slots == 0ull && !(fx->low_slots & 1u));
  CHECK(fx->enable_low[0][0] == 0.0f && fx->enable_low[0][1] == 0.0f);
  types[0] = LE_FX_CHORUS;
  le_fx_defaults(LE_FX_CHORUS, params[0]);
  for (int i = 0; i < sr / 2; ++i, ++k) {
    float l = 0.25f * sinf(2.0f * 3.14159265f * 1000.0f * k / sr);
    float r = l;
    fx->clock = (uint32_t)k;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
  }
  CHECK(fx->enable_low_mix[0] == 1.0f && !(fx->low_slots & 1u));
  le_fx_entry_retype(fx, 0, LE_FX_CHORUS);
  le_fx_entry_reset(fx, 0, LE_FX_CHORUS);
  CHECK(fx->ghost_slots == 0ull);
  /* A non-finite frame of input does not stay in the low band: switched
   * off after it, the fade out plays finite samples. */
  types[0] = LE_FX_VINYL;
  le_fx_defaults(LE_FX_VINYL, params[0]);
  le_fx_entry_reset(fx, 0, LE_FX_VINYL);
  le_fx_enable_seed_settled(fx, 0);
  int finite = 1;
  for (int i = 0; i < sr / 4; ++i, ++k) {
    const float x = i == 64 ? NAN : 0.25f * sinf(0.13f * (float)i);
    float l = x;
    float r = x;
    fx->clock = (uint32_t)k;
    const int32_t en = i < 128;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, &en);
    if (i > 64) finite &= isfinite(l) && isfinite(r);
  }
  CHECK(finite);
  dyn_free(fx);

  /* A Stop with the lane's Vinyl running, no print. */
  le_engine* a = lofi_vinyl_loop(0);
  pump_frames(a, 0.0f, sr);
  CHECK(le_engine_stop_track(a, 0) == LE_OK);
  float gmax = 0.0f;
  float out[64];
  for (int f = 0; f < sr; f += 64) {
    process_const(a, 0.0f, 64, out);
    const float gm = a->tracks[0].lanes[0].fx.ghost_mix[0];
    if (gm > gmax) gmax = gm;
  }
  printf("  Stop: ghost %.3f\n", gmax);
  CHECK(gmax == 0.0f);
  le_engine_destroy(a);
}

/* ---- all ---- */

static void test_lofi_offline_equals_live(void) {
  printf("test_lofi_offline_equals_live\n");
  const int32_t kinds[3] = {LE_FX_VINYL, LE_FX_DEGRADE, LE_FX_LPF};
  const int sr = 48000;
  const int n = 4096;
  for (int k = 0; k < 3; ++k) {
    const int32_t ty = kinds[k];
    _Atomic uint32_t frame = 1000;
    le_fx_state* live = dyn_state(ty, sr);
    live->clock_src = &frame;
    live->hop_seed = 5;
    live->owner_id = 9;
    le_fx_state* off = dyn_state(ty, sr);
    off->clocked = 1;
    off->hop_seed = 5; /* a render copies the owner's seed and number */
    off->owner_id = 9;
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(ty, p);
    if (ty == LE_FX_DEGRADE) {
      p[0] = 0.4f;
      p[1] = 0.0f;
    }
    if (ty == LE_FX_LPF) p[0] = 0.5f; /* on, and oscillating */
    if (ty == LE_FX_VINYL) p[2] = 1.0f;
    static float params[LE_FX_MAX][LE_FX_PARAMS];
    const int32_t types[1] = {ty};
    for (int i = 0; i < n; ++i) {
      if (i == 777) p[1] = 0.2f;
      memcpy(params[0], p, sizeof(p));
      const float x = 0.5f * sinf((float)i * 0.05f);
      float ll = x, lr = -x, ol = x, orr = -x;
      off->clock = atomic_load(&frame);
      fx_apply_chain(live, sr, sr, &ll, &lr, 1, types, params, NULL);
      fx_apply_chain(off, sr, sr, &ol, &orr, 1, types, params, NULL);
      CHECK(ll == ol && lr == orr);
      atomic_fetch_add(&frame, 1u);
    }
    CHECK(!le_fx_type_drains(ty));
    CHECK(le_fx_type_free_running(ty));
    dyn_free(live);
    dyn_free(off);
  }
  /* What keeps a chain live: vinyl noise, a degrade that holds and is
   * heard, an oscillating LPF (test_lpf_oscillates). */
  float v[LE_FX_PARAMS] = {0};
  le_fx_defaults(LE_FX_VINYL, v);
  CHECK(le_fx_entry_free_running(LE_FX_VINYL, v, 48000));
  v[2] = 0.0f;
  CHECK(!le_fx_entry_free_running(LE_FX_VINYL, v, 48000));
  le_fx_defaults(LE_FX_DEGRADE, v);
  /* 50 kHz: not holding at 48 kHz, nor at 96 kHz, where the kernel runs
   * at 48 kHz (SEG-130). */
  CHECK(!le_fx_entry_free_running(LE_FX_DEGRADE, v, 48000));
  CHECK(!le_fx_entry_free_running(LE_FX_DEGRADE, v, 96000));
  /* 46 kHz: holding at 96 and 48 kHz, not at 44.1. */
  v[0] = dyn_setting(LE_FX_DEGRADE, 0, 46000.0);
  CHECK(le_fx_entry_free_running(LE_FX_DEGRADE, v, 96000));
  CHECK(le_fx_entry_free_running(LE_FX_DEGRADE, v, 48000));
  CHECK(!le_fx_entry_free_running(LE_FX_DEGRADE, v, 44100));
  v[0] = 0.4f;
  CHECK(le_fx_entry_free_running(LE_FX_DEGRADE, v, 48000));
  v[2] = 0.0f;
  CHECK(!le_fx_entry_free_running(LE_FX_DEGRADE, v, 48000));
}

static void test_lofi_on_a_lane(void) {
  printf("test_lofi_on_a_lane\n");
  const int32_t kinds[3] = {LE_FX_VINYL, LE_FX_DEGRADE, LE_FX_LPF};
  for (int k = 0; k < 3; ++k) {
    const int32_t ty = kinds[k];
    const int32_t count = le_fx_param_count(ty);
    le_engine* e = make_configured_engine();
    establish_loop(e, 0.5f);
    CHECK(le_engine_set_lane_fx(e, 0, 0, 0, ty) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, count - 1, 0.5f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, count, 0.5f) == LE_ERR_INVALID);
    CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
    float out[64];
    for (int b = 0; b < 200; ++b) {
      process_const(e, 0.0f, 64, out);
      for (int i = 0; i < 64; ++i) CHECK(isfinite(out[i]));
    }
    le_engine_destroy(e);
  }
}

static void run_lofi_tests(void) {
  test_vinyl_drive();
  test_vinyl_no_latency();
  test_vinyl_limiter_release();
  test_vinyl_switch_no_thump();
  test_vinyl_print_hand_back_has_no_thump();
  test_vinyl_switch_off_during_hand_back();
  test_printed_vinyl_edits_have_no_thump();
  test_track_printed_vinyl_off_has_no_thump();
  test_track_hand_back_hold_skips_printed_parts();
  test_undo_under_a_print_plays_the_undo();
  test_vinyl_image_hand_back_has_no_thump();
  test_monitor_take_lets_a_vinyl_go_where_it_was();
  test_reopen_drops_a_fading_low_band();
  test_monitor_cut_lets_a_vinyl_fade();
  test_monitor_cut_mid_take_keeps_the_take();
  test_muted_monitor_take_lets_a_vinyl_fade();
  test_clear_drops_a_fading_low_band();
  test_granular_retype_counts_a_low_band_once();
  test_song_queued_play_keeps_a_slow_print();
  test_vinyl_track_print_hand_back_has_no_thump();
  test_vinyl_edit_lets_its_low_band_go();
  test_vinyl_low_band_is_its_entrys();
  test_vinyl_edit_at_the_hold_end_counts_the_low_band_once();
  test_vinyl_low_band_survives_a_reset_of_slot_32();
  test_print_stopped_mid_buffer_holds_for_the_vinyl();
  test_vinyl_render_matches_live_emptied_and_cut();
  test_vinyl_ghost_fades_where_its_slot_was();
  test_vinyl_retyped_in_fades_in();
  test_vinyl_ghost_moves_with_its_entry();
  test_vinyl_hand_back_fades_with_the_stop();
  test_vinyl_stopped_track_hands_nothing_back();
  test_cut_ends_a_print_hand_back();
  test_moved_entries_go_on_exactly();
  test_vinyl_deleted_before_a_high_pass();
  test_high_pass_after_a_vinyl_deleted();
  test_reorder_around_a_vinyl();
  test_pre_move_under_a_lane_print();
  test_pre_move_under_a_track_print();
  test_degrade();
  test_degrade_no_latency();
  test_lpf_rates();
  test_lpf_response();
  test_lpf_oscillates();
  test_lofi_cache();
  test_lofi_offline_equals_live();
  test_lofi_on_a_lane();
}
