/* The dynamics kinds (SEG-129): the Looper X's Compressor, Transient and
 * HP/Gate, checked against reference renders that match the pedal's
 * captures (a model of each kind made apart from the engine, the same
 * arithmetic; test_engine_dyn_ref.inc) and against its measured behaviour
 * (#891, docs/plan/2026-10-23-looperx-dynamics-measured.md). Included by
 * test_engine_core.c after the EQ tests, whose reference stimulus and
 * helper eq_measured_db, and the descriptor helpers (fxd_state, fxd_get),
 * it reuses. */

/* The setting that gives `value` on descriptor row [p] of [type]. */
static float dyn_setting(int32_t type, int32_t p, double value) {
  const le_fx_param_desc d = fxd_get(type, p);
  double v;
  if (d.curve == LE_FX_CURVE_EXPONENTIAL) {
    v = log(value / d.at_min) / log((double)d.at_max / d.at_min);
  } else if (d.curve == LE_FX_CURVE_RECIPROCAL) {
    const double lo = 1.0 / d.at_min;
    v = (1.0 / value - lo) / (1.0 / d.at_max - lo);
  } else {
    v = (value - d.at_min) / ((double)d.at_max - d.at_min);
  }
  return (float)v;
}

/* Runs [n] samples through slot 0 of [fx] as [type], clocked like an offline
 * render so the update cadence is real. The input is in[i] on both channels,
 * or in[i] left and -in[i] right when [mirror] is set; out_r may be NULL. */
static void dyn_run(le_fx_state* fx, int32_t type, const float* p, int sr,
                    const float* in, float* out_l, float* out_r, int n,
                    uint32_t* clock) {
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  memcpy(params[0], p, sizeof(float) * LE_FX_PARAMS);
  const int32_t types[1] = {type};
  fx->clocked = 1;
  for (int i = 0; i < n; ++i) {
    fx->clock = (*clock)++;
    float l = in[i];
    float r = in[i];
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    out_l[i] = l;
    if (out_r) out_r[i] = r;
  }
}

static le_fx_state* dyn_state(int32_t type, int sr) {
  return fxd_state(type, sr);
}

static void dyn_free(le_fx_state* fx) {
  le_fx_state_free_buffers(fx);
  free(fx);
}

static float dyn_db(float x) { return 20.0f * log10f(fabsf(x)); }

/* ---- The #891 stimulus ----
 *
 * The measured passes (docs/plan/2026-10-23-looperx-dynamics-measured.md)
 * ran a 1 kHz sine through each module in level steps. Every step here is
 * a whole number of cycles (24 samples at 48 kHz), so the sine's crests sit
 * at samples 12 + 24k throughout, and the gain is read there, as the
 * captures were. */

#define DYN_SR 48000

typedef struct dyn_step {
  float db; /* peak dBFS */
  float s;  /* seconds */
} dyn_step;

/* Fills a new buffer with [k] steps; *n gets its length. */
static float* dyn_steps(const dyn_step* st, int k, int* n) {
  int total = 0;
  for (int i = 0; i < k; ++i) total += (int)(st[i].s * DYN_SR);
  float* x = (float*)malloc(sizeof(float) * (size_t)total);
  int at = 0;
  for (int i = 0; i < k; ++i) {
    const float a = powf(10.0f, st[i].db / 20.0f);
    const int len = (int)(st[i].s * DYN_SR);
    for (int j = 0; j < len; ++j, ++at) {
      x[at] = a * sinf(2.0f * (float)M_PI * 1000.0f * (float)at / DYN_SR);
    }
  }
  *n = total;
  return x;
}

/* The gain in dB at the crest nearest [ms] after sample [from]. */
static float dyn_crest_db(const float* x, const float* y, int from, double ms) {
  int i = from + (int)lround(ms * DYN_SR / 1000.0);
  i = 12 + 24 * (int)lround((double)(i - 12) / 24.0);
  return dyn_db(y[i] / x[i]);
}

/* The mean crest gain over [from, to). */
static float dyn_mean_db(const float* x, const float* y, int from, int to) {
  double sum = 0.0;
  int k = 0;
  for (int i = 12 + 24 * ((from + 11) / 24); i < to; i += 24, ++k) {
    sum += dyn_db(y[i] / x[i]);
  }
  return (float)(sum / (k > 0 ? k : 1));
}

/* The first crest time in ms after [from] where the gain has gone [frac]
 * of the way from [a] to [b] dB. */
static double dyn_cross_ms(const float* x, const float* y, int from, int to,
                           float a, float b, float frac) {
  const float tgt = a + frac * (b - a);
  for (int i = 12 + 24 * ((from + 11) / 24); i < to; i += 24) {
    const float g = dyn_db(y[i] / x[i]);
    if ((b < a && g <= tgt) || (b > a && g >= tgt)) {
      return (double)(i - from) * 1000.0 / DYN_SR;
    }
  }
  return -1.0;
}

/* ---- Against the reference ---- */

/* Each kind's settings at reference case [c], in [p]. */
static void dyn_ref_params(float* p, int32_t ty, int c) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  if (ty == LE_FX_COMPRESSOR) {
    memcpy(p, COMP_REF_SETTINGS[c], sizeof(COMP_REF_SETTINGS[c]));
  } else if (ty == LE_FX_TRANSIENT) {
    memcpy(p, TR_REF_SETTINGS[c], sizeof(TR_REF_SETTINGS[c]));
  } else {
    memcpy(p, HPG_REF_SETTINGS[c], sizeof(HPG_REF_SETTINGS[c]));
  }
}

/* The reference stimulus at [sr], doubled for the Transient (to reach its
 * clip). */
static void dyn_ref_input_for(float* x, int n, int sr, int32_t ty) {
  dyn_ref_input(x, n, sr);
  if (ty == LE_FX_TRANSIENT) {
    for (int i = 0; i < n; ++i) x[i] *= 2.0f;
  }
}

/* Each kind at each reference case renders what the reference renders, to
 * -90 dB or better (the same arithmetic, so the only difference is the
 * platform's sinf and powf in the stimulus). */
static void test_dynamics_match_the_reference(void) {
  printf("test_dynamics_match_the_reference\n");
  const int32_t kinds[3] = {LE_FX_COMPRESSOR, LE_FX_TRANSIENT, LE_FX_HP_GATE};
  const char* names[3] = {"compressor", "transient", "hp/gate"};
  const float(*refs[3])[DYN_REF_N] = {COMP_REF, TR_REF, HPG_REF};
  const int n = DYN_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  for (int k = 0; k < 3; ++k) {
    dyn_ref_input_for(x, n, 48000, kinds[k]);
    for (int c = 0; c < 2; ++c) {
      float p[LE_FX_PARAMS];
      dyn_ref_params(p, kinds[k], c);
      le_fx_state* fx = dyn_state(kinds[k], 48000);
      uint32_t clock = 0;
      dyn_run(fx, kinds[k], p, 48000, x, y, NULL, n, &clock);
      dyn_free(fx);
      const double db = dyn_ref_db(y, refs[k][c]);
      printf("  %s %d: %.1f dB\n", names[k], c, db);
      CHECK(db <= -90.0);
    }
  }
  free(x);
  free(y);
}

/* At 44.1 and 96 kHz each kind at the reference cases is finite and as loud
 * as at 48 kHz (within 1 dB: each works its times out from the rate); the
 * compressor below its threshold and the transient shaper at 50 % scale the
 * input by a constant on the same frame: no latency at any rate. (The
 * compressor's make-up at 0 is +0.012 dB, as the Looper X's is.) */
static void test_dynamics_hold_level_at_every_rate(void) {
  printf("test_dynamics_hold_level_at_every_rate\n");
  const int32_t kinds[3] = {LE_FX_COMPRESSOR, LE_FX_TRANSIENT, LE_FX_HP_GATE};
  const int rates[3] = {44100, 48000, 96000};
  double rms[3][2][3];
  for (int r = 0; r < 3; ++r) {
    const int sr = rates[r], n = 2 * sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    for (int k = 0; k < 3; ++k) {
      dyn_ref_input_for(x, n, sr, kinds[k]);
      for (int c = 0; c < 2; ++c) {
        float p[LE_FX_PARAMS];
        dyn_ref_params(p, kinds[k], c);
        le_fx_state* fx = dyn_state(kinds[k], sr);
        uint32_t clock = 0;
        dyn_run(fx, kinds[k], p, sr, x, y, NULL, n, &clock);
        dyn_free(fx);
        double a = 0.0;
        int finite = 1;
        for (int i = 0; i < n; ++i) {
          finite &= isfinite(y[i]) != 0;
          a += (double)y[i] * y[i];
        }
        CHECK(finite);
        rms[k][c][r] = 10.0 * log10(a / (double)n);
      }
    }
    /* The compressor at threshold 0 dB and no make-up, on the stimulus at
     * -20 dB at most; the transient shaper at 50 % everywhere. */
    for (int k = 0; k < 2; ++k) {
      dyn_ref_input(x, n, sr);
      float p[LE_FX_PARAMS] = {0};
      if (kinds[k] == LE_FX_COMPRESSOR) {
        for (int i = 0; i < n; ++i) x[i] *= 0.1f;
      } else {
        p[0] = p[1] = p[2] = 0.5f;
      }
      le_fx_state* fx = dyn_state(kinds[k], sr);
      uint32_t clock = 0;
      dyn_run(fx, kinds[k], p, sr, x, y, NULL, n, &clock);
      dyn_free(fx);
      double xy = 0.0, xx = 0.0;
      for (int i = 0; i < n; ++i) {
        xy += (double)x[i] * y[i];
        xx += (double)x[i] * x[i];
      }
      const double g = xy / xx;
      double worst = 0.0;
      for (int i = 0; i < n; ++i) {
        const double d = fabs((double)y[i] - g * x[i]);
        if (d > worst) worst = d;
      }
      printf("  kind %d at %d Hz: neutral gain %+.4f dB, off it by %g\n", k,
             sr, 20.0 * log10(g), worst);
      CHECK(fabs(20.0 * log10(g)) < 0.02);
      CHECK(worst <= 1e-6);
    }
    free(x);
    free(y);
  }
  for (int k = 0; k < 3; ++k) {
    for (int c = 0; c < 2; ++c) {
      printf("  kind %d case %d: %.2f / %.2f / %.2f dB\n", k, c, rms[k][c][0],
             rms[k][c][1], rms[k][c][2]);
      CHECK(fabs(rms[k][c][0] - rms[k][c][1]) < 1.0);
      CHECK(fabs(rms[k][c][2] - rms[k][c][1]) < 1.0);
    }
  }
}

/* ---- Compressor ---- */

/* Ed's Rack's measured ladders: a 1 kHz sine stepping up 3 dB every 0.4 s,
 * at Ed's default attack and release and no make-up. Each step's settled
 * gain is the capture's within 0.05 dB. */
static void test_comp_matches_measured_ladders(void) {
  printf("test_comp_matches_measured_ladders\n");
  static const struct {
    double thr, ratio;
    float want[13]; /* -36 .. 0 dBFS */
  } cases[] = {
      {-21.0, 4.0, {0.01f, 0.01f, 0.01f, 0.00f, -0.32f, -1.09f, -2.31f, -3.98f,
                    -6.09f, -8.34f, -10.59f, -12.84f, -15.09f}},
      {-30.2, 4.0, {-0.01f, -0.36f, -1.16f, -2.41f, -4.11f, -6.24f, -8.49f,
                    -10.74f, -12.99f, -15.24f, -17.49f, -19.74f, -21.99f}},
      {-21.0, 100.0, {0.01f, 0.01f, 0.01f, -0.00f, -0.43f, -1.44f, -3.05f,
                      -5.26f, -8.05f, -11.02f, -13.99f, -16.96f, -19.93f}},
      {-21.0, 2.0, {0.01f, 0.01f, 0.01f, 0.00f, -0.21f, -0.72f, -1.54f, -2.65f,
                    -4.06f, -5.56f, -7.06f, -8.56f, -10.06f}},
  };
  dyn_step st[21];
  for (int i = 0; i < 21; ++i) st[i] = (dyn_step){-60.0f + 3.0f * i, 0.4f};
  int n = 0;
  float* x = dyn_steps(st, 21, &n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float worst = 0.0f;
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(LE_FX_COMPRESSOR, p);
    p[0] = dyn_setting(LE_FX_COMPRESSOR, 0, cases[c].thr);
    p[1] = dyn_setting(LE_FX_COMPRESSOR, 1, cases[c].ratio);
    p[2] = 0.5f; /* Ed's attack and release */
    p[3] = 0.5f;
    p[4] = 0.0f;
    le_fx_state* fx = dyn_state(LE_FX_COMPRESSOR, DYN_SR);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_COMPRESSOR, p, DYN_SR, x, y, NULL, n, &clock);
    dyn_free(fx);
    for (int k = 0; k < 13; ++k) {
      const int end = (int)((8 + k + 1) * 0.4f * DYN_SR);
      const float got = dyn_mean_db(x, y, end - DYN_SR / 1000 * 120,
                                    end - DYN_SR / 1000 * 20);
      const float err = fabsf(got - cases[c].want[k]);
      if (err > worst) worst = err;
      if (err >= 0.05f) {
        printf("  thr %.1f ratio %.0f at %d dBFS: measured %.2f, kernel %.2f\n",
               cases[c].thr, cases[c].ratio, -36 + 3 * k, cases[c].want[k], got);
      }
      CHECK(err < 0.05f);
    }
  }
  printf("  worst ladder error: %.2f dB\n", worst);
  free(x);
  free(y);
}

/* Ed's Rack's measured bursts: a 1 kHz sine at -40 dBFS, -10 dBFS for 1 s,
 * then -40 dBFS again, threshold -30.2 dB at 4:1, at the attack and release
 * settings captured. The reduction at -10 dBFS is the capture's within
 * 0.2 dB, and the times to half and 90 % of each change are the capture's
 * within 2 %, give or take one crest (0.5 ms, the resolution the times are
 * read at). */
static void test_comp_matches_measured_bursts(void) {
  printf("test_comp_matches_measured_bursts\n");
  static const struct {
    float att, rel; /* the settings */
    double gr, a50, a90, r50, r90;
  } cases[] = {
      {0.5f, 0.5f, 14.5, 1.75, 7.25, 96.8, 191.8},
      {0.7756f, 0.5f, 12.9, 10.75, 42.75, 86.2, 174.8},
      {0.7756f, 0.7916f, 14.3, 12.25, 60.25, 546.2, 1089.2},
      {0.0f, 0.7916f, 15.1, 0.25, 0.25, 579.2, 1142.2},
      {0.0f, 0.0f, 14.9, 0.25, 0.25, 5.2, 9.8},
  };
  const dyn_step st[3] = {{-40.0f, 1.0f}, {-10.0f, 1.0f}, {-40.0f, 1.5f}};
  int n = 0;
  float* x = dyn_steps(st, 3, &n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  const int hi = DYN_SR;
  const int lo2 = 2 * DYN_SR;
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_COMPRESSOR, 0, -30.2);
    p[1] = dyn_setting(LE_FX_COMPRESSOR, 1, 4.0);
    p[2] = cases[c].att;
    p[3] = cases[c].rel;
    p[4] = 0.0f;
    le_fx_state* fx = dyn_state(LE_FX_COMPRESSOR, DYN_SR);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_COMPRESSOR, p, DYN_SR, x, y, NULL, n, &clock);
    dyn_free(fx);
    const float pre = dyn_mean_db(x, y, hi - DYN_SR / 10, hi);
    const float fin = dyn_mean_db(x, y, lo2 - DYN_SR / 10, lo2);
    const double a50 = dyn_cross_ms(x, y, hi, lo2, pre, fin, 0.5f);
    const double a90 = dyn_cross_ms(x, y, hi, lo2, pre, fin, 0.9f);
    const double r50 = dyn_cross_ms(x, y, lo2, n, fin, pre, 0.5f);
    const double r90 = dyn_cross_ms(x, y, lo2, n, fin, pre, 0.9f);
    printf("  %.2f / %.2f: GR %.1f (%.1f), attack %.2f / %.2f (%.2f / %.2f),"
           " release %.1f / %.1f (%.1f / %.1f)\n",
           cases[c].att, cases[c].rel, pre - fin, cases[c].gr, a50, a90,
           cases[c].a50, cases[c].a90, r50, r90, cases[c].r50, cases[c].r90);
    CHECK(fabs((pre - fin) - cases[c].gr) < 0.2);
    const double got[4] = {a50, a90, r50, r90};
    const double want[4] = {cases[c].a50, cases[c].a90, cases[c].r50,
                            cases[c].r90};
    for (int k = 0; k < 4; ++k) {
      CHECK(got[k] > 0.0);
      CHECK(fabs(got[k] - want[k]) <= want[k] * 0.02 + 0.5);
    }
  }
  free(x);
  free(y);
}

/* A make-up change glides instead of stepping, and both channels take one
 * gain (stereo-linked): a loud left side compresses a quiet right side by
 * the same amount. */
static void test_comp_glides_and_links(void) {
  printf("test_comp_glides_and_links\n");
  const int sr = 48000;
  const int n = sr;
  float p[LE_FX_PARAMS] = {0};
  le_fx_defaults(LE_FX_COMPRESSOR, p);
  p[0] = 0.0f; /* threshold 0 dB: nothing compresses */
  p[4] = 0.0f;
  le_fx_state* fx = dyn_state(LE_FX_COMPRESSOR, sr);
  fx->clocked = 1;
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_COMPRESSOR};
  float prev = 0.0f;
  float max_step = 0.0f;
  float peak = 0.0f;
  for (int i = 0; i < n; ++i) {
    if (i == n / 2) p[4] = 1.0f; /* +21.08 dB applied */
    memcpy(params[0], p, sizeof(p));
    fx->clock = (uint32_t)i;
    const float x = 0.01f * sinf(2.0f * (float)M_PI * 1000.0f * i / sr);
    float l = x;
    float r = x;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    if (i > n / 2 - 10 && i < n / 2 + sr / 100) {
      const float step = fabsf(l - prev);
      if (step > max_step) max_step = step;
    }
    if (i > n / 2 + 3 * sr / 10 && fabsf(l) > peak) peak = fabsf(l);
    prev = l;
  }
  /* At +21.08 dB the sine is 0.113 peak; its own largest step at 48 kHz
   * is 0.113 * 2 sin(pi / 48) = 0.0148. */
  printf("  make-up at the top: %+.2f dB, largest step %.4f\n",
         dyn_db(peak / 0.01f), max_step);
  CHECK(max_step < 0.016f);
  CHECK(fabsf(dyn_db(peak / 0.01f) - 21.08f) < 0.2f);
  dyn_free(fx);

  /* Linked: left at 0 dB, right at -40 dB, threshold -20 dB at 4:1. The
   * right side is reduced by the left side's 15 dB. */
  le_fx_defaults(LE_FX_COMPRESSOR, p);
  p[0] = dyn_setting(LE_FX_COMPRESSOR, 0, -20.0);
  p[1] = dyn_setting(LE_FX_COMPRESSOR, 1, 4.0);
  p[4] = 0.0f;
  fx = dyn_state(LE_FX_COMPRESSOR, sr);
  memcpy(params[0], p, sizeof(p));
  float l = 0.0f;
  float r = 0.0f;
  for (int i = 0; i < sr / 2; ++i) {
    fx->clock = (uint32_t)i;
    l = 1.0f;
    r = 0.01f;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
  }
  CHECK(fabsf(dyn_db(l) + 15.0f) < 0.1f);
  CHECK(fabsf(dyn_db(r) + 55.0f) < 0.1f);
  dyn_free(fx);
}

/* ---- Transient ---- */

/* A burst at -12 dB starting from silence. */
static void tr_burst(float* in, int n, int start, float decay_s, float hz,
                     int sr) {
  for (int i = 0; i < n; ++i) {
    const float t = (float)(i - start) / (float)sr;
    if (i < start) {
      in[i] = 0.00025f * sinf(2.0f * (float)M_PI * hz * t);
      continue;
    }
    const float env = decay_s > 0.0f ? expf(-t / decay_s) : 1.0f;
    in[i] = 0.25f * env * sinf(2.0f * (float)M_PI * hz * t);
  }
}

static float tr_peak(const float* x, int from, int to) {
  float m = 0.0f;
  for (int i = from; i < to; ++i) {
    if (fabsf(x[i]) > m) m = fabsf(x[i]);
  }
  return m;
}

/* At 50 % everywhere the shaper is the identity, sample for sample. Attack
 * at 100 % lifts an onset and at 0 % cuts it, while a held tone settles back
 * to its own level; sustain at 100 % lifts a decay and at 0 % shortens it. */
static void test_transient_shapes(void) {
  printf("test_transient_shapes\n");
  const int sr = 48000;
  const int n = sr;
  const int start = sr / 2;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  float p[LE_FX_PARAMS] = {0};
  le_fx_defaults(LE_FX_TRANSIENT, p);
  CHECK(p[0] == 0.5f && p[1] == 0.5f && p[2] == 0.5f);

  /* Neutral. */
  for (int i = 0; i < n; ++i) in[i] = (float)((i * 7919) % 2001 - 1000) / 1000.0f;
  le_fx_state* fx = dyn_state(LE_FX_TRANSIENT, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  for (int i = 0; i < n; ++i) CHECK(fabsf(out[i] - in[i]) <= 1e-7f);

  /* Attack, on a held 1 kHz burst: the first 5 ms against the input's. */
  tr_burst(in, n, start, 0.0f, 1000.0f, sr);
  const float onset_in = tr_peak(in, start, start + sr / 200);
  float onset[2];
  for (int k = 0; k < 2; ++k) {
    le_fx_defaults(LE_FX_TRANSIENT, p);
    p[0] = k == 0 ? 1.0f : 0.0f;
    fx = dyn_state(LE_FX_TRANSIENT, sr);
    clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    onset[k] = dyn_db(tr_peak(out, start, start + sr / 200) / onset_in);
  }
  printf("  attack 100%%: onset %+.1f dB; 0%%: onset %+.1f dB\n", onset[0],
         onset[1]);
  CHECK(onset[0] > 6.0f);
  CHECK(onset[1] < -6.0f);

  /* A held tone keeps its level 300 ms in, whatever the settings: within
   * 0.2 dB at 1 kHz, and within 1 dB on a 100 Hz note, where the peak
   * envelope ripples. */
  const float hzs[2] = {1000.0f, 100.0f};
  const float tol[2] = {0.2f, 1.0f};
  for (int f = 0; f < 2; ++f) {
    tr_burst(in, n, start, 0.0f, hzs[f], sr);
    const int at = start + 3 * sr / 10;
    const float held_in = tr_peak(in, at, at + sr / 20);
    for (int k = 0; k < 2; ++k) {
      le_fx_defaults(LE_FX_TRANSIENT, p);
      p[k < 2 ? 0 : 2] = (k % 2 == 0) ? 1.0f : 0.0f;
      fx = dyn_state(LE_FX_TRANSIENT, sr);
      clock = 0;
      dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
      dyn_free(fx);
      const float held = dyn_db(tr_peak(out, at, at + sr / 20) / held_in);
      if (fabsf(held) >= tol[f]) {
        printf("  %.0f Hz, %s %s: held %+.2f dB\n", hzs[f],
               k < 2 ? "attack" : "sustain", k % 2 == 0 ? "100%" : "0%", held);
      }
      CHECK(fabsf(held) < tol[f]);
    }
  }

  /* Sustain, on a burst decaying with a 100 ms time constant: the tail
   * 200 ms in. */
  tr_burst(in, n, start, 0.1f, 1000.0f, sr);
  const int tail = start + sr / 5;
  const float tail_in = tr_peak(in, tail, tail + sr / 50);
  float tails[2];
  for (int k = 0; k < 2; ++k) {
    le_fx_defaults(LE_FX_TRANSIENT, p);
    p[2] = k == 0 ? 1.0f : 0.0f;
    fx = dyn_state(LE_FX_TRANSIENT, sr);
    clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    tails[k] = dyn_db(tr_peak(out, tail, tail + sr / 50) / tail_in);
  }
  printf("  sustain 100%%: tail %+.1f dB; 0%%: tail %+.1f dB\n", tails[0],
         tails[1]);
  CHECK(tails[0] > 3.0f);
  CHECK(tails[1] < -3.0f);

  /* A longer attack length lifts more of the onset: the second 5 ms. */
  float second[2];
  tr_burst(in, n, start, 0.0f, 1000.0f, sr);
  for (int k = 0; k < 2; ++k) {
    le_fx_defaults(LE_FX_TRANSIENT, p);
    p[0] = 1.0f;
    p[1] = k == 0 ? 0.0f : 1.0f;
    fx = dyn_state(LE_FX_TRANSIENT, sr);
    clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    second[k] = tr_peak(out, start + sr / 200, start + sr / 100);
  }
  printf("  second 5 ms: length 0 %.4f, 100 %% %.4f\n", second[0], second[1]);
  CHECK(second[1] > second[0] * 1.5f);
  free(in);
  free(out);
}

/* The Transient on a held note (#1547). Its peak envelope ripples once a
 * cycle; read on samples alone, the ripple beat with the rate and folded
 * at -47 dB on E6 at the Drum Rack's Solid setting (attack 93 %, length
 * 48 %, sustain 55 %). With the true peak between samples and the gain
 * smoothed, the folds stay under -66 dB at 44.1, 48 and 96 kHz (about
 * -70, -71 and -82 today; either fix alone leaves them near -61 or -48).
 * And at attack 100 % the held note's gain moves within each cycle by no
 * more than the figures engine_fx.c gives for 40, 80 and 160 Hz (1.6, 0.9
 * and 0.5 dB), within 0.1 dB. */
static void test_transient_does_not_alias(void) {
  printf("test_transient_does_not_alias\n");
  const int rates[3] = {44100, 48000, 96000};
  const float solid[3] = {0.93f, 0.48f, 0.55f};
  for (int ri = 0; ri < 3; ++ri) {
    const int sr = rates[ri];
    const int win = sr > 48000 ? 131072 : 65536;
    int bin = (int)lround(1318.51 * win / sr);
    if (bin % 2 == 0) ++bin;
    const double hz = (double)bin * sr / win;
    const int settle = sr;
    const int n = settle + win;
    float* in = (float*)malloc(sizeof(float) * (size_t)n);
    float* out = (float*)malloc(sizeof(float) * (size_t)n);
    for (int i = 0; i < n; ++i) {
      const double t = (double)i / sr;
      const double fade = t < 0.01 ? 0.5 - 0.5 * cos(M_PI * t / 0.01) : 1.0;
      in[i] = (float)(0.25 * fade * sin(2.0 * M_PI * hz * t));
    }
    float p[LE_FX_PARAMS] = {0};
    memcpy(p, solid, sizeof(solid));
    le_fx_state* fx = dyn_state(LE_FX_TRANSIENT, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    const alias_spectrum a = alias_analyze(out + settle, win, sr, bin, NULL);
    printf("  %d Hz: folds %.1f dB\n", sr, a.alias_db);
    CHECK(a.alias_db < -66.0);
    free(in);
    free(out);
  }
  /* The held-note ripple at attack 100 %, 48 kHz: the gain's swing over
   * a second, read where the input is above a tenth of its peak. */
  const float notes[3] = {40.0f, 80.0f, 160.0f};
  const float most[3] = {1.7f, 1.0f, 0.6f};
  const int sr = DYN_SR;
  const int n = 2 * sr;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  for (int k = 0; k < 3; ++k) {
    for (int i = 0; i < n; ++i) {
      in[i] = 0.25f * sinf(2.0f * (float)M_PI * notes[k] * (float)i / (float)sr);
    }
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(LE_FX_TRANSIENT, p);
    p[0] = 1.0f;
    le_fx_state* fx = dyn_state(LE_FX_TRANSIENT, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    float lo = 1e9f;
    float hi = -1e9f;
    for (int i = sr; i < n; ++i) {
      if (fabsf(in[i]) < 0.025f) continue;
      const float g = dyn_db(out[i] / in[i]);
      lo = fminf(lo, g);
      hi = fmaxf(hi, g);
    }
    printf("  attack 100 %%, %.0f Hz held: gain swings %.2f dB\n",
           (double)notes[k], (double)(hi - lo));
    CHECK(hi - lo <= most[k]);
  }
  /* A hard-clipped 110 Hz note: its flat tops are no peak between samples,
   * so the held gain barely swings (0.06 dB; a vertex read on each flat
   * top's first sample made it 0.25). */
  {
    for (int i = 0; i < n; ++i) {
      const float v = 10.0f * sinf(2.0f * (float)M_PI * 110.0f * (float)i / (float)sr);
      in[i] = 0.25f * fmaxf(-1.0f, fminf(1.0f, v));
    }
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(LE_FX_TRANSIENT, p);
    p[0] = 1.0f;
    le_fx_state* fx = dyn_state(LE_FX_TRANSIENT, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    float lo = 1e9f;
    float hi = -1e9f;
    for (int i = sr; i < n; ++i) {
      if (fabsf(in[i]) < 0.025f) continue;
      const float g = dyn_db(out[i] / in[i]);
      lo = fminf(lo, g);
      hi = fmaxf(hi, g);
    }
    printf("  attack 100 %%, 110 Hz clipped: gain swings %.2f dB\n",
           (double)(hi - lo));
    CHECK(hi - lo <= 0.12f);
  }
  /* Huge finite samples (an unstable plugin upstream) leave the state
   * finite: the note after them plays. */
  {
    for (int i = 0; i < n; ++i) {
      in[i] = 0.25f * sinf(2.0f * (float)M_PI * 440.0f * (float)i / (float)sr);
    }
    in[100] = 0.5e20f;
    in[101] = 1e20f;
    in[102] = 0.8e20f;
    float p[LE_FX_PARAMS] = {0};
    memcpy(p, (const float[3]){0.93f, 0.48f, 0.55f}, 3 * sizeof(float));
    le_fx_state* fx = dyn_state(LE_FX_TRANSIENT, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_TRANSIENT, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    int finite = 1;
    for (int i = 0; i < n; ++i) finite &= isfinite(out[i]) ? 1 : 0;
    CHECK(finite);
    CHECK(fabsf(out[n - sr / 4]) <= 1.0f);
  }
  free(in);
  free(out);
}

/* ---- HP/Gate ---- */

/* The high-pass lands on the Vocal Rack's measured responses (#891) within
 * 0.15 dB from 20 Hz to 4 kHz, at the three settings captured (shown there
 * as 31.6, 177.8 and 1000 Hz). The gate,
 * at -120 dB, lets the whole response through. Just above off it is still a
 * filter: DC goes, 20 Hz stays. At off it still averages each sample with
 * the one before through a pole at -0.9, as the Looper X's does: DC and
 * the tone pass at their level. */
static void test_hp_gate_highpass_matches_measured(void) {
  printf("test_hp_gate_highpass_matches_measured\n");
  static const struct {
    double shown;
    double want[9];
  } cases[] = {
      {31.6228, {-1.955, -0.502, -0.075, -0.006, 0.009, 0.013, 0.013, 0.014,
                 0.014}},
      {177.828, {-26.098, -18.080, -7.478, -1.406, -0.142, 0.035, 0.067, 0.075,
                 0.076}},
      {1000.0, {-55.857, -47.756, -36.007, -24.185, -12.622, -3.521, -0.219,
                0.326, 0.419}},
  };
  const double probes[9] = {20, 32, 63, 125, 250, 500, 1000, 2000, 4000};
  const int sr = 48000;
  const int n = 1 << 17;
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* h = (float*)calloc((size_t)n, sizeof(float));
  in[0] = 1.0f;
  double worst = 0.0;
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_HP_GATE, 0, cases[c].shown);
    p[1] = 0.0f; /* gate at -120 dB */
    le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_HP_GATE, p, sr, in, h, NULL, n, &clock);
    dyn_free(fx);
    for (int i = 0; i < 9; ++i) {
      const double got = eq_measured_db(h, n, probes[i], sr);
      const double err = fabs(got - cases[c].want[i]);
      if (err > worst) worst = err;
      if (err >= 0.15) {
        printf("  shown %.1f Hz at %.0f Hz: measured %.3f, kernel %.3f\n",
               cases[c].shown, probes[i], cases[c].want[i], got);
      }
      CHECK(err < 0.15);
    }
  }
  printf("  worst error against the captures: %.3f dB\n", worst);
  free(in);
  free(h);

  /* Just above off, at 1.07 Hz: a DC offset under a 20 Hz tone is gone
   * within three seconds and the tone is untouched. */
  const int sr2 = 96000;
  const int m = 4 * sr2;
  float* x = (float*)malloc(sizeof(float) * (size_t)m);
  float* y = (float*)malloc(sizeof(float) * (size_t)m);
  for (int i = 0; i < m; ++i) {
    x[i] = 0.3f + 0.25f * sinf(2.0f * (float)M_PI * 20.0f * i / sr2);
  }
  float p[LE_FX_PARAMS] = {0};
  p[0] = 0.01f;
  le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr2);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_HP_GATE, p, sr2, x, y, NULL, m, &clock);
  dyn_free(fx);
  double mean = 0.0;
  float peak = 0.0f;
  for (int i = m - sr2 / 2; i < m; ++i) {
    mean += y[i];
    if (fabsf(y[i]) > peak) peak = fabsf(y[i]);
  }
  mean /= sr2 / 2;
  CHECK(fabs(mean) < 0.003);
  CHECK(fabsf(dyn_db(peak / 0.25f)) < 0.05f);
  p[0] = 0.0f;
  CHECK(fxd_get(LE_FX_HP_GATE, 0).flags & LE_FX_PARAM_OFF_AT_MIN);
  fx = dyn_state(LE_FX_HP_GATE, sr2);
  clock = 0;
  dyn_run(fx, LE_FX_HP_GATE, p, sr2, x, y, NULL, sr2, &clock);
  dyn_free(fx);
  double off_mean = 0.0;
  float off_peak = 0.0f;
  for (int i = sr2 / 2; i < sr2; ++i) off_mean += y[i];
  off_mean /= sr2 / 2;
  for (int i = sr2 / 2; i < sr2; ++i) {
    if (fabsf(y[i] - (float)off_mean) > off_peak) {
      off_peak = fabsf(y[i] - (float)off_mean);
    }
  }
  printf("  off: DC %.5f, tone %+.4f dB\n", off_mean,
         (double)dyn_db(off_peak / 0.25f));
  CHECK(fabs(off_mean - 0.3) < 1e-4);
  CHECK(fabsf(dyn_db(off_peak / 0.25f)) < 0.01f);
  free(x);
  free(y);
}

/* The Vocal Rack's measured gate timing (#891), at a -40 dB threshold: a
 * 1 kHz sine at -20 dBFS dropping to -80 dBFS holds the gate open for
 * 250 ms and then falls 2.7 dB/ms, within 1 dB of every capture point while
 * open and 2 dB on the fall (one 0.25 ms crest is 0.7 dB of it). Coming back
 * it opens by the first crest. And the detector is the peak: a sine whose
 * peak is at the threshold opens it; one 1 dB under it does not. */
static void test_hp_gate_matches_measured(void) {
  printf("test_hp_gate_matches_measured\n");
  const dyn_step st[4] = {
      {-20.0f, 1.0f}, {-80.0f, 1.0f}, {-20.0f, 0.5f}, {-80.0f, 0.5f}};
  int n = 0;
  float* x = dyn_steps(st, 4, &n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float p[LE_FX_PARAMS] = {0};
  p[1] = dyn_setting(LE_FX_HP_GATE, 1, -40.0);
  p[2] = 0.25f;
  le_fx_state* fx = dyn_state(LE_FX_HP_GATE, DYN_SR);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_HP_GATE, p, DYN_SR, x, y, NULL, n, &clock);
  dyn_free(fx);
  static const double ms[8] = {1, 100, 240, 248, 250, 252, 256, 260};
  static const double want[8] = {0.0, 0.0, 0.0, 0.0, -0.7, -6.1, -16.9, -26.4};
  for (int k = 0; k < 8; ++k) {
    const float got = dyn_crest_db(x, y, DYN_SR, ms[k]);
    const float tol = want[k] > -1.0 ? 1.0f : 2.0f;
    if (fabsf(got - (float)want[k]) >= tol) {
      printf("  %.0f ms after the drop: measured %.1f dB, kernel %.1f dB\n",
             ms[k], want[k], got);
    }
    CHECK(fabsf(got - (float)want[k]) < tol);
  }
  /* Shut by 300 ms, and open again at the first crest of the return. */
  CHECK(dyn_crest_db(x, y, DYN_SR, 300) < -100.0f);
  CHECK(fabsf(dyn_crest_db(x, y, 2 * DYN_SR, 0.25)) < 1.0f);
  free(x);
  free(y);

  /* The peak decides: after silence, a -42 dBFS sine opens a gate half a
   * dB under its peak and not one half a dB over it. */
  const dyn_step st2[2] = {{-120.0f, 0.5f}, {-42.0f, 0.5f}};
  x = dyn_steps(st2, 2, &n);
  y = (float*)malloc(sizeof(float) * (size_t)n);
  const double thr[2] = {-42.5, -41.5};
  for (int k = 0; k < 2; ++k) {
    p[1] = dyn_setting(LE_FX_HP_GATE, 1, thr[k]);
    fx = dyn_state(LE_FX_HP_GATE, DYN_SR);
    clock = 0;
    dyn_run(fx, LE_FX_HP_GATE, p, DYN_SR, x, y, NULL, n, &clock);
    dyn_free(fx);
    const float g = dyn_crest_db(x, y, DYN_SR / 2, 100);
    CHECK(k == 0 ? fabsf(g) < 0.1f : g < -100.0f);
  }
  free(x);
  free(y);
}

/* The gate at -40 dB: a -30 dB tone passes at unity, a -43 dB one that
 * follows it keeps the gate open (hysteresis), a -50 dB one is shut out by
 * more than 40 dB within 300 ms (the 250 ms hold, then the fall), and the
 * -30 dB tone coming back opens it again within 2 ms. */
static void test_hp_gate_gates(void) {
  printf("test_hp_gate_gates\n");
  const int sr = 48000;
  const int seg = sr * 3 / 10;
  const int n = 4 * seg;
  const float levels[4] = {-30.0f, -43.0f, -50.0f, -30.0f};
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) {
    const float a = powf(10.0f, levels[i / seg] / 20.0f);
    in[i] = a * sinf(2.0f * (float)M_PI * 1000.0f * i / sr);
  }
  float p[LE_FX_PARAMS] = {0};
  p[0] = 0.0f; /* the high-pass off */
  p[1] = dyn_setting(LE_FX_HP_GATE, 1, -40.0);
  le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_HP_GATE, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  const int w = sr / 50;
  /* Open at unity. */
  CHECK(fabsf(dyn_db(tr_peak(out, seg - w, seg) / tr_peak(in, seg - w, seg))) < 0.05f);
  /* Held open between the thresholds. */
  CHECK(fabsf(dyn_db(tr_peak(out, 2 * seg - w, 2 * seg) /
                     tr_peak(in, 2 * seg - w, 2 * seg))) < 0.05f);
  /* Shut. */
  CHECK(dyn_db(tr_peak(out, 3 * seg - w, 3 * seg) / tr_peak(in, 3 * seg - w, 3 * seg)) <
        -40.0f);
  /* Open again within 2 ms. */
  const int back = 3 * seg + sr / 500;
  CHECK(fabsf(dyn_db(tr_peak(out, back, back + w) / tr_peak(in, back, back + w))) < 0.5f);
  free(in);
  free(out);
}

/* Moving the detector mid-note leaves the gate where it is: a -30 dB tone
 * through an open gate, while the detector is dragged from off through
 * several RMS times and back block by block, comes out as it does with the
 * detector left off (the gate at unity throughout). */
static void test_hp_gate_detector_change_keeps_it_open(void) {
  printf("test_hp_gate_detector_change_keeps_it_open\n");
  const int sr = 48000;
  const int n = sr;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  float* ref = (float*)malloc(sizeof(float) * (size_t)n);
  const float a = powf(10.0f, -30.0f / 20.0f);
  for (int i = 0; i < n; ++i) {
    in[i] = a * sinf(2.0f * (float)M_PI * 1000.0f * i / sr);
  }
  float p[LE_FX_PARAMS] = {0};
  p[1] = dyn_setting(LE_FX_HP_GATE, 1, -40.0);
  le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_HP_GATE, p, sr, in, ref, NULL, n, &clock);
  dyn_free(fx);
  fx = dyn_state(LE_FX_HP_GATE, sr);
  clock = 0;
  const int open = sr / 4;
  dyn_run(fx, LE_FX_HP_GATE, p, sr, in, out, NULL, open, &clock);
  const int step = LE_FX_UPDATE_FRAMES * 4;
  for (int i = open; i < n; i += step) {
    const int k = (i - open) / step;
    p[3] = (k % 8) / 8.0f; /* off, then longer RMS times, then off again */
    dyn_run(fx, LE_FX_HP_GATE, p, sr, in + i, out + i, NULL,
            i + step <= n ? step : n - i, &clock);
  }
  dyn_free(fx);
  float worst = 0.0f;
  for (int i = 0; i < n; ++i) {
    const float d = fabsf(out[i] - ref[i]);
    if (d > worst) worst = d;
  }
  printf("  worst difference from the detector left off %.2e\n", worst);
  CHECK(worst == 0.0f);
  free(in);
  free(out);
  free(ref);
}

/* The hold restarts whenever the level comes back within the hysteresis:
 * after a dip that ran part of the hold down, a return to between the two
 * thresholds and a second dip keep the gate open for a whole hold again. */
static void test_hp_gate_hold_restarts(void) {
  printf("test_hp_gate_hold_restarts\n");
  const int sr = 48000;
  /* -30 dB, then -60 dB for 150 ms (150 ms of the 250 ms hold run down),
   * -43 dB for 30 ms, then -60 dB again. */
  const int a = sr / 10;
  const int b = a + 3 * sr / 20;
  const int c = b + 3 * sr / 100;
  const int n = c + 2 * sr / 5;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) {
    const float db = i < a ? -30.0f : i < b ? -60.0f : i < c ? -43.0f : -60.0f;
    in[i] = powf(10.0f, db / 20.0f) * sinf(2.0f * (float)M_PI * 1000.0f * i / sr);
  }
  float p[LE_FX_PARAMS] = {0};
  p[1] = dyn_setting(LE_FX_HP_GATE, 1, -40.0);
  le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_HP_GATE, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  /* 200 to 240 ms into the second dip it is still open; a hold left at
   * 100 ms would have closed it 100 ms in. */
  const int from = c + 200 * sr / 1000;
  const int to = c + 240 * sr / 1000;
  CHECK(fabsf(dyn_db(tr_peak(out, from, to) / tr_peak(in, from, to))) < 0.3f);
  /* And it does close after that. */
  const int late = c + 300 * sr / 1000;
  CHECK(dyn_db(tr_peak(out, late, late + sr / 100) / tr_peak(in, late, late + sr / 100)) <
        -40.0f);
  free(in);
  free(out);
}

/* The RMS of [x] over [from, to). */
static double gate_rms(const float* x, int from, int to) {
  double e = 0.0;
  for (int i = from; i < to; ++i) e += (double)x[i] * x[i];
  return sqrt(e / (to - from));
}

/* An idle input's floor at [dbfs] RMS: white noise, or 50 Hz hum with its
 * odd harmonics to 950 Hz (60 % of the power) plus white noise (#1644). */
static void gate_floor(float* x, int n, int sr, double dbfs, int hum,
                       uint32_t seed) {
  double* w = (double*)malloc(sizeof(double) * (size_t)n);
  double* h = (double*)calloc((size_t)n, sizeof(double));
  double pw = 0.0, ph = 0.0;
  for (int i = 0; i < n; ++i) {
    seed = seed * 1664525u + 1013904223u;
    w[i] = ((seed >> 8) / 16777216.0) * 2.0 - 1.0;
    pw += w[i] * w[i];
    for (int k = 1; k <= 19 && hum; k += 2) {
      h[i] += sin(2.0 * M_PI * 50.0 * k * i / sr + k) / k;
    }
    ph += h[i] * h[i];
  }
  const double total = pow(10.0, dbfs / 10.0);
  const double gw = sqrt((hum ? 0.4 : 1.0) * total / (pw / n));
  const double gh = hum ? sqrt(0.6 * total / (ph / n)) : 0.0;
  for (int i = 0; i < n; ++i) x[i] = (float)(gw * w[i] + gh * h[i]);
  free(w);
  free(h);
}

/* The Guitar Rack's gate (#1644; looper_repository's _guitarGate): -70.5 dB
 * on the RMS over 10 ms, a crest at -60.5 dBFS opening it at once, the
 * Looper X's 250 ms hold, a 276 ms release.
 * - It starts shut: an idle floor of -90 to -80 dBFS RMS, white or hum, is
 *   40 dB down from the first 50 ms on.
 * - A plucked note on that floor (A2 and its harmonics, -20 dBFS at the
 *   pluck, falling 10 dB a second) plays untouched while it is louder than
 *   the floor the gate is set for: in every 50 ms window where the note
 *   alone is over -80 dBFS RMS (or the floor, if higher), the output is
 *   within 1 dB of the input. On a -80 dBFS floor the gate takes the tail
 *   only after it has sunk into the floor. On a quieter one it takes the
 *   tail at about -78 dBFS, and fades it: never faster than 1 dB in 10 ms.
 * - Soft picks, -50 and -55 dBFS at their peaks, keep their attack: their
 *   first 5 ms come out within 1 dB. (At -60 dBFS the first crest misses
 *   the -60.5 dBFS opening peak, and the average opens the gate a few
 *   milliseconds in.) */
static void test_hp_gate_guitar_keeps_the_tail(void) {
  printf("test_hp_gate_guitar_keeps_the_tail\n");
  const int sr = 48000;
  float p[LE_FX_PARAMS] = {0};
  p[1] = dyn_setting(LE_FX_HP_GATE, 1, -70.5);
  p[2] = dyn_setting(LE_FX_HP_GATE, 2, 276.0);
  p[3] = dyn_setting(LE_FX_HP_GATE, 3, 10.0);
  const int n = 8 * sr;
  float* floor_ = (float*)malloc(sizeof(float) * (size_t)n);
  float* note = (float*)calloc((size_t)n, sizeof(float));
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  const int at = 2 * sr; /* the pluck */
  double peak = 0.0;
  for (int i = at; i < n; ++i) {
    const double t = (double)(i - at) / sr;
    double v = 0.0;
    for (int k = 1; k <= 12; ++k) v += sin(2.0 * M_PI * 110.0 * k * t) / k;
    note[i] = (float)(v * pow(10.0, -10.0 * t / 20.0) * fmin(1.0, t / 0.001));
    if (fabs(note[i]) > peak) peak = fabs(note[i]);
  }
  for (int i = at; i < n; ++i) note[i] *= (float)(pow(10.0, -20.0 / 20.0) / peak);
  const int w = sr / 20;
  for (int hum = 0; hum < 2; ++hum) {
    for (int lv = 0; lv < 2; ++lv) {
      const double fdb = lv ? -90.0 : -80.0;
      gate_floor(floor_, n, sr, fdb, hum, 1644u + 7u * (uint32_t)(hum + 2 * lv));
      /* The floor alone, then the floor and the note. */
      for (int with = 0; with < 2; ++with) {
        for (int i = 0; i < n; ++i) in[i] = floor_[i] + (with ? note[i] : 0.0f);
        le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr);
        uint32_t clock = 0;
        dyn_run(fx, LE_FX_HP_GATE, p, sr, in, out, NULL, n, &clock);
        dyn_free(fx);
        const int idle_to = with ? at : n;
        const double shut = dyn_db((float)(gate_rms(out, sr / 20, idle_to) /
                                           gate_rms(in, sr / 20, idle_to)));
        if (shut > -40.0) {
          printf("  %s floor at %.0f dBFS: %.1f dB from 50 ms\n",
                 hum ? "hum" : "white", fdb, shut);
        }
        CHECK(shut <= -40.0);
        if (!with) continue;
        const double floor_rms = fmax(gate_rms(floor_, at, n), 1e-4);
        double worst = 0.0, last_over = 0.0;
        for (int s0 = at; s0 + w <= n; s0 += w) {
          if (gate_rms(note, s0, s0 + w) <= floor_rms) break;
          const double e = dyn_db((float)(gate_rms(out, s0, s0 + w) /
                                          gate_rms(in, s0, s0 + w)));
          if (fabs(e) > fabs(worst)) worst = e;
          last_over = (double)(s0 - at) / sr;
        }
        if (fabs(worst) >= 1.0) {
          printf("  %s floor at %.0f dBFS: the tail off by %.2f dB (over the "
                 "floor for %.2f s)\n",
                 hum ? "hum" : "white", fdb, worst, last_over);
        }
        CHECK(fabs(worst) < 1.0);
        CHECK(last_over > 4.0); /* the note was heard over the floor */
        /* The fade: the gain falls by at most 1 dB in 10 ms. */
        const int cs = sr / 100;
        double prev = 0.0, steep = 0.0;
        for (int s0 = at; s0 + cs <= n; s0 += cs) {
          const double g = dyn_db((float)(gate_rms(out, s0, s0 + cs) /
                                          gate_rms(in, s0, s0 + cs)));
          if (s0 > at && g > -60.0 && prev - g > steep) steep = prev - g;
          prev = g;
        }
        if (steep >= 1.0) {
          printf("  %s floor at %.0f dBFS: the gain fell %.2f dB in 10 ms\n",
                 hum ? "hum" : "white", fdb, steep);
        }
        CHECK(steep < 1.0);
      }
    }
  }
  /* Soft picks after an idle -80 dBFS floor keep their attack. */
  gate_floor(floor_, n, sr, -80.0, 1, 99u);
  const double soft[2] = {-30.0, -35.0}; /* under the -20 dBFS pluck */
  for (int k = 0; k < 2; ++k) {
    const float g = (float)pow(10.0, soft[k] / 20.0);
    for (int i = 0; i < n; ++i) in[i] = floor_[i] + note[i] * g;
    le_fx_state* fx = dyn_state(LE_FX_HP_GATE, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_HP_GATE, p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    const double e = dyn_db((float)(gate_rms(out, at, at + sr / 200) /
                                    gate_rms(in, at, at + sr / 200)));
    if (fabs(e) >= 1.0) {
      printf("  a pick at %.0f dBFS: its first 5 ms off by %.2f dB\n",
             -20.0 + soft[k], e);
    }
    CHECK(fabs(e) < 1.0);
  }
  free(floor_);
  free(note);
  free(in);
  free(out);
}

/* A glide the slot stops processing part-way (the chain skipped for a
 * while, the engine clock running on) resumes from where it stood, never
 * jumping: the compressor's make-up rising 0 -> 21.08 dB, paused for 1000
 * frames after 40 samples. */
static void test_dynamics_paused_glide_resumes_smoothly(void) {
  printf("test_dynamics_paused_glide_resumes_smoothly\n");
  const int sr = 48000;
  float p[LE_FX_PARAMS] = {0};
  le_fx_defaults(LE_FX_COMPRESSOR, p);
  p[0] = 0.0f;
  p[4] = 0.0f;
  le_fx_state* fx = dyn_state(LE_FX_COMPRESSOR, sr);
  fx->clocked = 1;
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_COMPRESSOR};
  uint32_t clock = 0;
  float prev = 0.0f;
  float max_step = 0.0f;
  const float a = 0.01f;
  for (int i = 0; i < sr / 2; ++i) {
    if (i == 4800) p[4] = 1.0f;
    if (i == 4840) clock += 1000; /* not processed for 1000 frames */
    memcpy(params[0], p, sizeof(p));
    fx->clock = clock++;
    /* A constant level, so any change sample to sample is the gain's. */
    float l = a;
    float r = a;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    if (i > 4790) {
      const float step = fabsf(l - prev);
      if (step > max_step) max_step = step;
    }
    prev = l;
  }
  /* The gain moves one glide step every 8 samples: 21.08 dB with a 30 ms
   * time constant starts at about 0.12 dB a step (0.0014 x the level). */
  printf("  paused glide: %+.2f dB, largest step %.5f\n", dyn_db(prev / a),
         max_step);
  CHECK(max_step < 0.002f);
  CHECK(fabsf(dyn_db(prev / a) - 21.08f) < 0.05f);
  dyn_free(fx);
}

/* ---- all three ---- */

/* A live owner and an offline render update on the same frames and produce
 * the same samples while the settings move; none of the three drains on
 * bypass. */
static void test_dynamics_offline_equals_live(void) {
  printf("test_dynamics_offline_equals_live\n");
  const int32_t kinds[3] = {LE_FX_COMPRESSOR, LE_FX_TRANSIENT, LE_FX_HP_GATE};
  const int sr = 48000;
  const int n = 4096;
  for (int k = 0; k < 3; ++k) {
    const int32_t ty = kinds[k];
    _Atomic uint32_t frame = 1000;
    le_fx_state* live = dyn_state(ty, sr);
    live->clock_src = &frame;
    le_fx_state* off = dyn_state(ty, sr);
    off->clocked = 1;
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(ty, p);
    static float params[LE_FX_MAX][LE_FX_PARAMS];
    const int32_t types[1] = {ty};
    for (int i = 0; i < n; ++i) {
      if (i == 777) p[0] = 0.9f; /* a move mid-run */
      if (i == 2222) p[1] = 0.2f;
      memcpy(params[0], p, sizeof(p));
      const float x = 0.5f * sinf((float)i * 0.05f) * (i % 1500 < 700 ? 1.0f : 0.01f);
      float ll = x, lr = -x, ol = x, orr = -x;
      off->clock = atomic_load(&frame);
      fx_apply_chain(live, sr, sr, &ll, &lr, 1, types, params, NULL);
      fx_apply_chain(off, sr, sr, &ol, &orr, 1, types, params, NULL);
      CHECK(ll == ol && lr == orr);
      atomic_fetch_add(&frame, 1u);
    }
    CHECK(!le_fx_type_drains(ty));
    dyn_free(live);
    dyn_free(off);
  }
}

/* Each kind runs on a lane through the engine's setters, takes exactly its
 * own parameters, and a non-finite sample does not latch. */
static void test_dynamics_on_a_lane(void) {
  printf("test_dynamics_on_a_lane\n");
  const int32_t kinds[3] = {LE_FX_COMPRESSOR, LE_FX_TRANSIENT, LE_FX_HP_GATE};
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
    for (int b = 0; b < 200; ++b) process_const(e, 0.0f, 64, out);
    for (int i = 0; i < 64; ++i) CHECK(isfinite(out[i]));
    le_engine_destroy(e);

    /* NaN in, then a clean signal: the output is finite again at once. */
    le_fx_state* fx = dyn_state(ty, 48000);
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(ty, p);
    float in[256];
    float o[256];
    for (int i = 0; i < 256; ++i) in[i] = i == 10 ? NAN : 0.3f * sinf(0.1f * i);
    uint32_t clock = 0;
    dyn_run(fx, ty, p, 48000, in, o, NULL, 256, &clock);
    for (int i = 0; i < 256; ++i) CHECK(isfinite(o[i]));
    dyn_free(fx);
  }
}

static void run_dynamics_tests(void) {
  test_dynamics_match_the_reference();
  test_dynamics_hold_level_at_every_rate();
  test_comp_matches_measured_ladders();
  test_comp_matches_measured_bursts();
  test_comp_glides_and_links();
  test_transient_shapes();
  test_transient_does_not_alias();
  test_hp_gate_highpass_matches_measured();
  test_hp_gate_matches_measured();
  test_hp_gate_gates();
  test_hp_gate_detector_change_keeps_it_open();
  test_hp_gate_hold_restarts();
  test_hp_gate_guitar_keeps_the_tail();
  test_dynamics_paused_glide_resumes_smoothly();
  test_dynamics_offline_equals_live();
  test_dynamics_on_a_lane();
}
