/* The drive kinds: the Overdrive (the one that matches the Looper X's,
 * SEG-120) and the Distortion. Included by test_engine_core.c after the
 * modulation tests, whose helpers it reuses (dyn_run, dyn_state, dyn_free,
 * dyn_db). The Looper X kernels' shared stimulus and references
 * (test_engine_lx_refs.h, the reference model's renders) and helpers are
 * here; the Amp+Cab's tests use them too. */

#include "test_engine_lx_refs.h"

/* The references' stimulus at 48 kHz, frame [n]: one product, so it is the
 * same float on every compiler. */
static float lx_stim(int n) {
  const int k = n / LX_STEP;
  return k % 2 == 0 ? LX_AMP[k] * LX_TAB48[n % 48] : LX_AMP[k] * LX_TAB64[n % 64];
}

/* The residual of [type] at [p] on the stimulus at 48 kHz against [ref]
 * (the left output at the reference frames), dB under the reference. */
static double lx_residual_db(int32_t type, const float* p, const float* ref) {
  const int n = LX_STEPS * LX_STEP;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) in[i] = lx_stim(i);
  le_fx_state* fx = dyn_state(type, 48000);
  uint32_t clock = 0;
  dyn_run(fx, type, p, 48000, in, out, NULL, n, &clock);
  dyn_free(fx);
  double e = 0.0, r = 0.0;
  for (int j = 0; j < LX_NREF; ++j) {
    const double d = (double)out[LX_REF_AT + LX_REF_STEP * j] - ref[j];
    e += d * d;
    r += (double)ref[j] * ref[j];
  }
  free(in);
  free(out);
  return 10.0 * log10(e / r + 1e-30);
}

/* The level of a [hz] sine at [dbfs] through [type] at [p] and [sr], dBFS
 * (peak), over the second half of half a second; [finite] is cleared by any
 * output that is not. */
static double lx_tone_db(int32_t type, const float* p, int sr, double hz,
                         double dbfs, int* finite) {
  const int n = sr / 2;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  const double a = pow(10.0, dbfs / 20.0);
  for (int i = 0; i < n; ++i) in[i] = (float)(a * sin(2.0 * M_PI * hz * i / sr));
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  double c = 0.0, q = 0.0;
  const int from = n / 2, len = n - from;
  for (int i = 0; i < n; ++i) {
    if (!isfinite(out[i])) *finite = 0;
    if (i < from) continue;
    const double ph = 2.0 * M_PI * hz * i / sr;
    c += out[i] * cos(ph);
    q += out[i] * sin(ph);
  }
  free(in);
  free(out);
  return 20.0 * log10(2.0 * sqrt(c * c + q * q) / len + 1e-12);
}

/* The fundamental of a 1 kHz tone at [dbfs] through [type] at [p], 96 kHz,
 * in dBFS (peak), measured over 250 whole cycles after 150 ms; [sign] gets
 * the sign of its in-phase part against the input's sine. */
static double drive_h1(int32_t type, const float* p, double dbfs, int* sign) {
  const int sr = 96000;
  const int n = sr / 2;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* out = (float*)malloc(sizeof(float) * (size_t)n);
  const float a = (float)pow(10.0, dbfs / 20.0);
  for (int i = 0; i < n; ++i) in[i] = a * sinf(2.0f * (float)M_PI * 1000.0f * i / sr);
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  const int from = (int)(0.15 * sr);
  const int len = sr / 4;
  double re = 0.0;
  double im = 0.0;
  for (int i = from; i < from + len; ++i) {
    const double ph = 2.0 * M_PI * 1000.0 * i / sr;
    re += out[i] * sin(ph);
    im += out[i] * cos(ph);
  }
  re *= 2.0 / len;
  im *= 2.0 / len;
  if (sign) *sign = re < 0.0 ? -1 : 1;
  free(in);
  free(out);
  return 20.0 * log10(sqrt(re * re + im * im));
}

/* ---- Overdrive ---- */

/* At 48 kHz the engine's render of the ladder is the reference model's, the
 * OvDrive's and the Lo-Fi Distort's, within -90 dB. */
static void test_overdrive_matches_the_reference(void) {
  printf("test_overdrive_matches_the_reference\n");
  float p[LE_FX_PARAMS] = {0.5f, 0.5f, 0.0f};
  double db = lx_residual_db(LE_FX_OVERDRIVE, p, LX_REF_OD);
  printf("  OvDrive: %.1f dB\n", db);
  CHECK(db <= -90.0);
  p[0] = 1.0f;
  p[1] = 0.2f;
  p[2] = (float)(20.0 * log10(1.6) / 12.0);
  db = lx_residual_db(LE_FX_OVERDRIVE, p, LX_REF_LOFI);
  printf("  Lo-Fi Distort: %.1f dB\n", db);
  CHECK(db <= -90.0);
}

/* At 44.1 and 96 kHz the pedal runs at twice the rate on the resampler
 * taps for that pair (88.2 and 192 kHz): a 1 kHz tone comes out
 * finite and within 1 dB of 48 kHz's level, and no latency is reported. */
static void test_overdrive_at_other_rates(void) {
  printf("test_overdrive_at_other_rates\n");
  const int rates[3] = {44100, 48000, 96000};
  const float settings[3][2] = {{0.0f, 0.5f}, {0.5f, 0.5f}, {1.0f, 0.1f}};
  for (int s = 0; s < 3; ++s) {
    double lv[3];
    for (int k = 0; k < 3; ++k) {
      float p[LE_FX_PARAMS] = {settings[s][0], settings[s][1], 0.0f};
      int finite = 1;
      lv[k] = lx_tone_db(LE_FX_OVERDRIVE, p, rates[k], 1000.0, -24.0, &finite);
      CHECK(finite);
      le_fx_state* fx = dyn_state(LE_FX_OVERDRIVE, rates[k]);
      CHECK(le_fx_added_latency(fx, 0, LE_FX_OVERDRIVE, rates[k]) == 0);
      dyn_free(fx);
    }
    printf("  drive %.1f tone %.1f: %.2f / %.2f / %.2f dBFS\n", settings[s][0],
           settings[s][1], lv[0], lv[1], lv[2]);
    CHECK(fabs(lv[0] - lv[1]) < 1.0);
    CHECK(fabs(lv[2] - lv[1]) < 1.0);
  }
}


/* The overdrive reproduces the Guitar Rack's OvDrive captures (#891,
 * session fxlive, Tone 50 %): the 1 kHz fundamental at -48, -24 and
 * 0 dBFS in at Drive 10.7, 50 and 90 %, within 1 dB, and the input's
 * polarity (#1743, s20pol: Phase 0 read the impulse's later negative swing
 * as an inversion). */
static void test_overdrive_matches_the_capture(void) {
  printf("test_overdrive_matches_the_capture\n");
  const float drives[3] = {0.107f, 0.5f, 0.9f};
  /* Captured fundamentals, dBFS, at -48, -24 and 0 dBFS in. */
  const double want[3][3] = {{-34.53, -22.46, -9.96},
                             {-30.44, -22.43, -9.96},
                             {-27.82, -22.42, -9.96}};
  const double levels[3] = {-48.0, -24.0, 0.0};
  for (int d = 0; d < 3; ++d) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = drives[d];
    p[1] = 0.5f;
    for (int l = 0; l < 3; ++l) {
      int sign = 0;
      const double got = drive_h1(LE_FX_OVERDRIVE, p, levels[l], &sign);
      if (fabs(got - want[d][l]) >= 1.0) {
        printf("  drive %.3f at %.0f dBFS: %.2f, capture %.2f\n", drives[d],
               levels[l], got, want[d][l]);
      }
      CHECK(fabs(got - want[d][l]) < 1.0);
      if (l == 0) CHECK(sign > 0);
    }
  }
}

/* The drive control raises a quiet input. */
static void test_overdrive_controls(void) {
  printf("test_overdrive_controls\n");
  float lo[LE_FX_PARAMS] = {0};
  float hi[LE_FX_PARAMS] = {0};
  lo[1] = hi[1] = 0.5f;
  hi[0] = 1.0f;
  CHECK(drive_h1(LE_FX_OVERDRIVE, hi, -60.0, NULL) >
        drive_h1(LE_FX_OVERDRIVE, lo, -60.0, NULL) + 10.0);
}

/* The level is a gain after the pedal: the Lo-Fi Rack's Distort is the
 * OvDrive at a level of 1.6, which its +4.08 dB gives sample for sample,
 * and the default, 0 dB, is the OvDrive's 1. */
static void test_overdrive_level(void) {
  printf("test_overdrive_level\n");
  const le_fx_param_desc level = fxd_get(LE_FX_OVERDRIVE, 2);
  CHECK(level.unit == LE_FX_UNIT_DB);
  CHECK(level.def == 0.0f);
  CHECK(fxd_value(&level, 0.0) == 0.0);
  const int sr = 48000;
  const int n = sr / 4;
  float* in = (float*)malloc(sizeof(float) * (size_t)n);
  float* plain = (float*)malloc(sizeof(float) * (size_t)n);
  float* lofi = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) {
    in[i] = 0.25f * sinf(2.0f * (float)M_PI * 220.0f * (float)i / sr);
  }
  float p[LE_FX_PARAMS] = {0.535f, 0.901f, 0.0f};
  le_fx_state* fx = dyn_state(LE_FX_OVERDRIVE, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_OVERDRIVE, p, sr, in, plain, NULL, n, &clock);
  dyn_free(fx);
  p[2] = (float)(20.0 * log10(1.6) / 12.0);
  fx = dyn_state(LE_FX_OVERDRIVE, sr);
  clock = 0;
  dyn_run(fx, LE_FX_OVERDRIVE, p, sr, in, lofi, NULL, n, &clock);
  dyn_free(fx);
  double worst = 0.0;
  for (int i = 0; i < n; ++i) {
    const double d = fabs((double)lofi[i] - 1.6 * (double)plain[i]);
    if (d > worst) worst = d;
  }
  CHECK(worst < 1e-5);

  /* Changed on a running pedal, the level lands at the next update, as
   * on the Looper X. */
  float* moved = (float*)malloc(sizeof(float) * (size_t)n);
  fx = dyn_state(LE_FX_OVERDRIVE, sr);
  clock = 0;
  p[2] = 0.0f;
  dyn_run(fx, LE_FX_OVERDRIVE, p, sr, in, moved, NULL, n / 2, &clock);
  p[2] = (float)(20.0 * log10(1.6) / 12.0);
  dyn_run(fx, LE_FX_OVERDRIVE, p, sr, in + n / 2, moved + n / 2, NULL,
          n - n / 2, &clock);
  dyn_free(fx);
  int first = n / 2;
  while (first < n && moved[first] == plain[first]) ++first;
  CHECK(first < n / 2 + LE_FX_UPDATE_FRAMES);
  double after = 0.0;
  for (int i = first; i < n; ++i) {
    const double d = fabs((double)moved[i] - (double)lofi[i]);
    if (d > after) after = d;
  }
  CHECK(after < 1e-5);
  free(moved);
  free(in);
  free(plain);
  free(lofi);
}

/* The pedal keeps the input's polarity (#1743, session s20pol): a positive
 * impulse's onset comes out positive, as the Looper X's does: its first
 * five samples, peaking at 0.036 for an impulse of 0.5, before it swings
 * negative. */
static void test_overdrive_keeps_polarity(void) {
  printf("test_overdrive_keeps_polarity\n");
  const int sr = 48000;
  const int n = 256;
  float in[256] = {0};
  float out[256];
  in[64] = 0.5f;
  const float p[LE_FX_PARAMS] = {0.5f, 0.5f, 0.0f};
  le_fx_state* fx = dyn_state(LE_FX_OVERDRIVE, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_OVERDRIVE, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  float peak = 0.0f;
  for (int i = 64; i < 69; ++i) {
    CHECK(out[i] > 0.0f);
    peak = fmaxf(peak, out[i]);
  }
  CHECK(peak > 0.03f && peak < 0.04f);
  CHECK(out[80] < 0.0f);
}

/* ---- Distortion ---- */

/* The distortion reproduces the amp captures with the 4x12" cabinet (#891:
 * s3/3, s3/1, s4/16 and s3/2 at Drive 10, 22.7, 50 and 80 %): the 1 kHz
 * fundamental at -48, -24 and 0 dBFS within 2.5 dB (the fit's error is
 * within 2 dB; the s3 captures also had Bass 60 % and Modern 66.7 %). */
static void test_distortion_matches_the_capture(void) {
  printf("test_distortion_matches_the_capture\n");
  const float drives[4] = {0.10f, 0.227f, 0.5f, 0.8f};
  const double want[4][3] = {{-51.12, -27.13, -15.29},
                             {-49.34, -25.36, -15.63},
                             {-45.42, -21.62, -16.11},
                             {-28.26, -16.72, -16.34}};
  const double levels[3] = {-48.0, -24.0, 0.0};
  for (int d = 0; d < 4; ++d) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = drives[d];
    p[1] = 0.5f;
    for (int l = 0; l < 3; ++l) {
      const double got = drive_h1(LE_FX_DISTORTION, p, levels[l], NULL);
      if (fabs(got - want[d][l]) >= 2.5) {
        printf("  drive %.3f at %.0f dBFS: %.2f, capture %.2f\n", drives[d],
               levels[l], got, want[d][l]);
      }
      CHECK(fabs(got - want[d][l]) < 2.5);
    }
  }
}

/* The cabinet's response, with the curve near linear, is the 4x12"
 * capture's (s4/16) within 1.5 dB, relative to 1 kHz, at 48 kHz, the
 * Looper X's rate. */
static void test_distortion_cabinet(void) {
  printf("test_distortion_cabinet\n");
  const int sr = 48000;
  const int n = 1 << 15;
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* h = (float*)calloc((size_t)n, sizeof(float));
  in[0] = 1e-4f;
  float p[LE_FX_PARAMS] = {0};
  p[0] = 0.5f;
  p[1] = 0.5f;
  le_fx_state* fx = dyn_state(LE_FX_DISTORTION, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_DISTORTION, p, sr, in, h, NULL, n, &clock);
  dyn_free(fx);
  const double ref = eq_measured_db(h, n, 1000.0, sr);
  const double want[5][2] = {{92, 2.0}, {263, 2.8}, {2639, 3.7}, {7524, -6.7},
                             {11439, -26.5}};
  for (int i = 0; i < 5; ++i) {
    const double got = eq_measured_db(h, n, want[i][0], sr) - ref;
    if (fabs(got - want[i][1]) >= 1.5) {
      printf("  %.0f Hz: %.2f dB, capture %.2f\n", want[i][0], got, want[i][1]);
    }
    CHECK(fabs(got - want[i][1]) < 1.5);
  }
  free(in);
  free(h);
}

/* The drive's law follows the Studio Rack's Dist's small-signal gain
 * (#1731, session s19std, the Dist alone at Drive 0 to 100 % as the Looper
 * X shows them): the 1 kHz
 * fundamental at -48 dBFS in is within 3.1 dB of the capture at every
 * setting (the largest, 3.05 dB, at 100 %; the same at 48 and 96 kHz), and
 * rises with it as the capture does. The check allows 3.2 dB. */
static void test_distortion_drive_law(void) {
  printf("test_distortion_drive_law\n");
  const float drives[8] = {0.0f,  0.056f, 0.10f, 0.233f,
                           0.5f,  0.665f, 0.80f, 1.0f};
  const double want[8] = {-56.35, -55.85, -55.08, -51.77,
                          -46.06, -37.50, -27.93, -19.88};
  double last = -1e9;
  for (int d = 0; d < 8; ++d) {
    float p[LE_FX_PARAMS] = {0};
    p[0] = drives[d];
    p[1] = 0.5f;
    const double got = drive_h1(LE_FX_DISTORTION, p, -48.0, NULL);
    if (fabs(got - want[d]) >= 3.2) {
      printf("  drive %.3f: %.2f, capture %.2f\n", drives[d], got, want[d]);
    }
    CHECK(fabs(got - want[d]) < 3.2);
    CHECK(got > last);
    last = got;
  }
}

/* The tone reads as the Looper X's 0 to 100 % and plays as its 2 kHz
 * shelf: at 16 kHz, with the curve near linear, each setting moves the
 * response from the flat middle by 6 x (2 tone - 1) dB (LE_DIST_TONE_DB)
 * within 0.5 dB. */
static void test_distortion_tone_is_its_shelf(void) {
  printf("test_distortion_tone_is_its_shelf\n");
  const int sr = 48000;
  const int n = 1 << 15;
  const float tones[5] = {0.0f, 0.25f, 0.5f, 0.9f, 1.0f};
  const le_fx_param_desc tone = fxd_get(LE_FX_DISTORTION, 1);
  CHECK(tone.unit == LE_FX_UNIT_PERCENT);
  CHECK(tone.at_min == 0.0f && tone.at_max == 100.0f);
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* h = (float*)calloc((size_t)n, sizeof(float));
  in[0] = 1e-4f;
  double flat = 0.0;
  double got[5];
  for (int t = 0; t < 5; ++t) {
    float p[LE_FX_PARAMS] = {0};
    p[1] = tones[t];
    le_fx_state* fx = dyn_state(LE_FX_DISTORTION, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_DISTORTION, p, sr, in, h, NULL, n, &clock);
    dyn_free(fx);
    got[t] = eq_measured_db(h, n, 16000.0, sr);
    if (tones[t] == 0.5f) flat = got[t];
  }
  for (int t = 0; t < 5; ++t) {
    const double want = 6.0 * (2.0 * tones[t] - 1.0);
    if (fabs(got[t] - flat - want) >= 0.5) {
      printf("  tone %.2f: %.2f dB, shelf %.2f\n", tones[t], got[t] - flat,
             want);
    }
    CHECK(fabs(got[t] - flat - want) < 0.5);
  }
  free(in);
  free(h);
}

/* ---- all ---- */

static void test_drive_offline_equals_live(void) {
  printf("test_drive_offline_equals_live\n");
  const int32_t kinds[2] = {LE_FX_OVERDRIVE, LE_FX_DISTORTION};
  const int sr = 48000;
  const int n = 4096;
  for (int k = 0; k < 2; ++k) {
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
      if (i == 777) p[0] = 0.8f;
      if (i == 2222) p[1] = 0.2f;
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
    CHECK(!le_fx_type_free_running(ty));
    dyn_free(live);
    dyn_free(off);
  }
}

static void test_drive_on_a_lane(void) {
  printf("test_drive_on_a_lane\n");
  const int32_t kinds[2] = {LE_FX_OVERDRIVE, LE_FX_DISTORTION};
  for (int k = 0; k < 2; ++k) {
    const int32_t ty = kinds[k];
    const int32_t count = le_fx_param_count(ty);
    le_engine* e = make_configured_engine();
    establish_loop(e, 0.5f);
    CHECK(le_engine_set_lane_fx(e, 0, 0, 0, ty) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, count - 1, 0.5f) == LE_OK);
    CHECK(le_engine_set_lane_fx_param(e, 0, 0, 0, count, 0.5f) == LE_ERR_INVALID);
    CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
    /* The loop plays a steady 0.5 through the drive: the output stays
     * finite, and the drive's response to the loop starting is heard (its
     * high-pass then removes the steady part; the capture tests check what
     * it does to signal). */
    float out[64];
    double energy = 0.0;
    for (int b = 0; b < 200; ++b) {
      process_const(e, 0.0f, 64, out);
      for (int i = 0; i < 64; ++i) {
        CHECK(isfinite(out[i]));
        if (b < 4) energy += (double)out[i] * out[i];
      }
    }
    CHECK(energy > 0.0);
    le_engine_destroy(e);
  }
}

/* The snapshot sums a chain's latency: the Overdrive, the Looper X's, adds
 * none (#1547's oversampling is gone with SEG-120), so after an octaver the
 * chain has the octaver's; and the Distortion, which runs at 1x at 96 kHz,
 * adds there only the few frames of the half-band that keeps its curve's
 * harmonics off its 48 kHz cabinet (le_hb), and nothing once bypassed. */
static void test_drive_latency_sums_in_a_chain(void) {
  printf("test_drive_latency_sums_in_a_chain\n");
  le_engine* e = make_configured_engine(); /* 48 kHz */
  le_snapshot s;
  le_engine_set_monitor_input(e, 0, 1);
  le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_OVERDRIVE);
  le_engine_set_monitor_input_fx_count(e, 0, 1);
  drain(e);
  le_engine_get_snapshot(e, &s);
  CHECK(s.fx_added_latency_frames == 0);
  le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_OCTAVER);
  le_engine_set_monitor_input_fx_param(e, 0, 0, 3, 0.0f); /* PV mode */
  le_engine_set_monitor_input_fx(e, 0, 1, LE_FX_OVERDRIVE);
  le_engine_set_monitor_input_fx_count(e, 0, 2);
  drain(e);
  le_engine_get_snapshot(e, &s);
  CHECK(s.fx_added_latency_frames == LE_PV_LATENCY);
  le_engine_destroy(e);

  e = le_engine_create();
  le_engine_configure(e, 96000, 1, 1, 1000);
  le_engine_set_monitor_input(e, 0, 1);
  le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_DISTORTION);
  le_engine_set_monitor_input_fx_count(e, 0, 1);
  drain(e);
  le_engine_get_snapshot(e, &s);
  printf("  the Distortion at 96 kHz: %d frames\n", s.fx_added_latency_frames);
  CHECK(s.fx_added_latency_frames > 0 && s.fx_added_latency_frames < 8);
  /* a bypassed slot adds nothing */
  le_engine_set_monitor_input_fx_enabled(e, 0, 0, 0);
  drain(e);
  le_engine_get_snapshot(e, &s);
  CHECK(s.fx_added_latency_frames == 0);
  le_engine_destroy(e);
}

/* The oversamplers' designs are made once a rate (#1914): a second slot
 * landing on the Distortion at the same rate designs nothing, and runs as
 * the first did. */
extern _Atomic int le_test_os_designs;
static void test_drive_design_made_once(void) {
  printf("test_drive_design_made_once\n");
  const int sr = 50000; /* no other test runs it: the designs are the process's */
  float p[LE_FX_PARAMS] = {0};
  p[0] = 0.6f;
  p[1] = 0.5f;
  enum { N = 256 };
  float in[N], a_l[N], a_r[N], b_l[N], b_r[N];
  for (int i = 0; i < N; ++i) in[i] = 0.3f * sinf(2.0f * (float)M_PI * 440.0f * i / sr);
  const int before = le_test_os_designs;
  le_fx_state* a = dyn_state(LE_FX_DISTORTION, sr);
  uint32_t clock = 0;
  dyn_run(a, LE_FX_DISTORTION, p, sr, in, a_l, a_r, N, &clock);
  const int first = le_test_os_designs - before;
  CHECK(first > 0);
  le_fx_state* b = dyn_state(LE_FX_DISTORTION, sr);
  clock = 0;
  dyn_run(b, LE_FX_DISTORTION, p, sr, in, b_l, b_r, N, &clock);
  CHECK(le_test_os_designs - before == first);
  CHECK(memcmp(a_l, b_l, sizeof(a_l)) == 0 && memcmp(a_r, b_r, sizeof(a_r)) == 0);
  dyn_free(a);
  dyn_free(b);
}

static void run_drive_tests(void) {
  test_drive_design_made_once();
  test_drive_latency_sums_in_a_chain();
  test_overdrive_matches_the_reference();
  test_overdrive_at_other_rates();
  test_overdrive_matches_the_capture();
  test_overdrive_controls();
  test_overdrive_level();
  test_overdrive_keeps_polarity();
  test_distortion_matches_the_capture();
  test_distortion_cabinet();
  test_distortion_drive_law();
  test_distortion_tone_is_its_shelf();
  test_drive_offline_equals_live();
  test_drive_on_a_lane();
}
