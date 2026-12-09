/* The Amp+Cab: the amp simulator that matches the Looper X's (SEG-120,
 * engine_fx_lx_amp.c). Included by test_engine_core.c after the
 * drive tests, whose stimulus and references it shares
 * (test_engine_lx_refs.h, lx_run, lx_residual_db). */

#include "../core/engine_fx_lx_amp.h"

/* The Amp+Cab's settings: drive, bass, treble, modern, the cabinet (an
 * index of 12) and the voicing (0 AMP, 1 STUDIO). */
static void amp_params(float* p, float d, float b, float t, float m, int cab,
                       int studio) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  p[0] = d;
  p[1] = b;
  p[2] = t;
  p[3] = m;
  p[4] = (float)cab / 11.0f;
  p[5] = studio ? 1.0f : 0.0f;
}

/* At 48 kHz the engine's render of the ladder is the reference model's,
 * from a fresh instance (the bias gliding from its power-on 0.1): every setting
 * within -90 dB of it, the Guitar mapping at three settings and the Studio
 * Dist at one. */
static void test_amp_matches_the_reference(void) {
  printf("test_amp_matches_the_reference\n");
  const struct {
    float d, b, t, m;
    int cab, studio;
    const float* ref;
    const char* name;
  } cases[4] = {
      {0.5f, 0.5f, 0.5f, 0.5f, 7, 0, LX_REF_AMP_DEFAULT, "default"},
      {1.0f, 0.2f, 0.8f, 0.9f, 2, 0, LX_REF_AMP_HOT, "hot 1x8"},
      {0.0f, 1.0f, 0.0f, 0.0f, 0, 0, LX_REF_AMP_CLEAN, "clean D.I."},
      {0.5f, 0.5f, 0.5f, 0.0f, 0, 1, LX_REF_STUDIO, "studio"},
  };
  for (int c = 0; c < 4; ++c) {
    float p[LE_FX_PARAMS];
    amp_params(p, cases[c].d, cases[c].b, cases[c].t, cases[c].m, cases[c].cab,
               cases[c].studio);
    const double db = lx_residual_db(LE_FX_AMP_CAB, p, cases[c].ref);
    printf("  %s: %.1f dB\n", cases[c].name, db);
    CHECK(db <= -90.0);
  }
}

/* Mono: the pair's average in, both sides out. */
static void test_amp_is_mono(void) {
  printf("test_amp_is_mono\n");
  const int sr = 48000, n = 4800;
  float p[LE_FX_PARAMS];
  amp_params(p, 0.7f, 0.5f, 0.5f, 0.5f, 7, 0);
  le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, sr);
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  memcpy(params[0], p, sizeof(p));
  const int32_t types[1] = {LE_FX_AMP_CAB};
  fx->clocked = 1;
  int same = 1;
  for (int i = 0; i < n; ++i) {
    fx->clock = (uint32_t)i;
    const float x = 0.3f * sinf((float)i * 0.07f);
    float l = x, r = 0.25f * x;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    same &= l == r;
  }
  CHECK(same);
  dyn_free(fx);
}

/* At 44.1 and 96 kHz the amp's filters are designed at the rate: a 1 kHz
 * tone comes out finite, within 1 dB of 48 kHz's
 * level at every setting tested, and no latency is reported. */
static void test_amp_at_other_rates(void) {
  printf("test_amp_at_other_rates\n");
  const int rates[3] = {44100, 48000, 96000};
  const float settings[3][4] = {
      {0.5f, 0.5f, 0.5f, 0.5f}, {1.0f, 0.2f, 0.8f, 0.9f}, {0.0f, 1.0f, 0.0f, 0.0f}};
  for (int s = 0; s < 3; ++s) {
    double lv[3];
    for (int k = 0; k < 3; ++k) {
      float p[LE_FX_PARAMS];
      amp_params(p, settings[s][0], settings[s][1], settings[s][2],
                 settings[s][3], 7, 0);
      int finite = 1;
      lv[k] = lx_tone_db(LE_FX_AMP_CAB, p, rates[k], 1000.0, -24.0, &finite);
      CHECK(finite);
      le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, rates[k]);
      CHECK(le_fx_added_latency(fx, 0, LE_FX_AMP_CAB, rates[k]) == 0);
      dyn_free(fx);
    }
    printf("  setting %d: %.2f / %.2f / %.2f dBFS\n", s, lv[0], lv[1], lv[2]);
    CHECK(fabs(lv[0] - lv[1]) < 1.0);
    CHECK(fabs(lv[2] - lv[1]) < 1.0);
  }
}

/* The cabinets are the amp's own IIR sections and comb taps, so the D.I.
 * and every cabinet answer on the input's frame at every rate, which is the
 * latency the table reports (none): an impulse's effect (the render with
 * it less the render without, the amp settling from power-on in both)
 * starts on the impulse's frame. */
static void test_amp_cabinets_start_on_time(void) {
  printf("test_amp_cabinets_start_on_time\n");
  const int rates[4] = {44100, 48000, 88200, 96000};
  const int cabs[3] = {0, 7, 11};
  for (int k = 0; k < 4; ++k) {
    const int n = 2048, at = 1000;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* quiet = (float*)calloc((size_t)n, sizeof(float));
    float* y0 = (float*)malloc(sizeof(float) * n);
    float* y1 = (float*)malloc(sizeof(float) * n);
    in[at] = 0.1f;
    for (int c = 0; c < 3; ++c) {
      float p[LE_FX_PARAMS];
      amp_params(p, 0.5f, 0.5f, 0.5f, 0.5f, cabs[c], 0);
      uint32_t clock = 0;
      le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, rates[k]);
      dyn_run(fx, LE_FX_AMP_CAB, p, rates[k], quiet, y0, NULL, n, &clock);
      dyn_free(fx);
      clock = 0;
      fx = dyn_state(LE_FX_AMP_CAB, rates[k]);
      dyn_run(fx, LE_FX_AMP_CAB, p, rates[k], in, y1, NULL, n, &clock);
      dyn_free(fx);
      int first = -1;
      for (int i = 0; i < n && first < 0; ++i) {
        if (y1[i] != y0[i]) first = i;
      }
      CHECK(first == at);
    }
    free(in);
    free(quiet);
    free(y0);
    free(y1);
  }
}

/* The cabinet choice is the Looper X's Cab Model list: the first 4x10"
 * plays the 2x12"'s row, as on the Looper X, and the second 4x10" has its
 * own. */
static void test_amp_first_4x10_is_the_2x12(void) {
  printf("test_amp_first_4x10_is_the_2x12\n");
  const int n = 9600;
  float* a = (float*)malloc(sizeof(float) * n);
  float* b = (float*)malloc(sizeof(float) * n);
  float* c = (float*)malloc(sizeof(float) * n);
  float* in = (float*)malloc(sizeof(float) * n);
  for (int i = 0; i < n; ++i) in[i] = 0.2f * sinf((float)i * 0.031f);
  float p[LE_FX_PARAMS];
  uint32_t clock = 0;
  amp_params(p, 0.5f, 0.5f, 0.5f, 0.5f, 5, 0);
  le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, 48000);
  dyn_run(fx, LE_FX_AMP_CAB, p, 48000, in, a, NULL, n, &clock);
  dyn_free(fx);
  amp_params(p, 0.5f, 0.5f, 0.5f, 0.5f, 6, 0);
  fx = dyn_state(LE_FX_AMP_CAB, 48000);
  clock = 0;
  dyn_run(fx, LE_FX_AMP_CAB, p, 48000, in, b, NULL, n, &clock);
  dyn_free(fx);
  amp_params(p, 0.5f, 0.5f, 0.5f, 0.5f, 10, 0);
  fx = dyn_state(LE_FX_AMP_CAB, 48000);
  clock = 0;
  dyn_run(fx, LE_FX_AMP_CAB, p, 48000, in, c, NULL, n, &clock);
  dyn_free(fx);
  CHECK(memcmp(a, b, sizeof(float) * n) == 0);
  CHECK(memcmp(a, c, sizeof(float) * n) != 0);
  free(a);
  free(b);
  free(c);
  free(in);
}

/* The Studio Dist reads its drive, not Modern; on the AMP voicing Modern
 * moves the sound. */
static void test_amp_studio_ignores_modern(void) {
  printf("test_amp_studio_ignores_modern\n");
  const int n = 4800;
  float* in = (float*)malloc(sizeof(float) * n);
  float* a = (float*)malloc(sizeof(float) * n);
  float* b = (float*)malloc(sizeof(float) * n);
  for (int i = 0; i < n; ++i) in[i] = 0.2f * sinf((float)i * 0.031f);
  for (int studio = 0; studio < 2; ++studio) {
    float p[LE_FX_PARAMS];
    uint32_t clock = 0;
    amp_params(p, 0.5f, 0.5f, 0.5f, 0.0f, 0, studio);
    le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, 48000);
    dyn_run(fx, LE_FX_AMP_CAB, p, 48000, in, a, NULL, n, &clock);
    dyn_free(fx);
    amp_params(p, 0.5f, 0.5f, 0.5f, 1.0f, 0, studio);
    fx = dyn_state(LE_FX_AMP_CAB, 48000);
    clock = 0;
    dyn_run(fx, LE_FX_AMP_CAB, p, 48000, in, b, NULL, n, &clock);
    dyn_free(fx);
    CHECK((memcmp(a, b, sizeof(float) * n) == 0) == (studio == 1));
  }
  free(in);
  free(a);
  free(b);
}

/* The amp's two float32 glide effects, the Looper X's too, on the kernel
 * itself. The bias glides every frame and stops short of its target, at a
 * point that depends on where it came from: the Studio Dist's 0.37 from
 * the power-on 0.1 stops at 0.369776487. A block glide snaps once its step
 * is under 1e-6, and the makeup, worked out only while a block glides,
 * keeps the value it had just before: Modern 0 to 50 % at Drive 50 % moves
 * the drive furthest of the block glides, so its snap is the last, and the
 * makeup stays a little off 16 / drive^2. */
static void test_amp_glides_stop_where_the_looper_x_does(void) {
  printf("test_amp_glides_stop_where_the_looper_x_does\n");
  static le_lx_amp a;
  le_lx_amp_prepare(&a, 48000);
  le_lx_amp_studio(&a, 0.1f, 0.5f, 0.5f, 0.0f);
  le_lx_amp_settle(&a);
  for (int i = 0; i < 4 * 48000; ++i) (void)le_lx_amp_tick(&a, 0.0f);
  printf("  bias %.9g, target %.9g\n", a.bias, a.bias_tgt);
  CHECK(a.bias == 0.369776487f);
  CHECK(a.bias_tgt - a.bias > 2e-4f);
  le_lx_amp_prepare(&a, 48000);
  le_lx_amp_guitar(&a, 0.5f, 0.5f, 0.5f, 0.0f, 7.0f / 11.0f);
  le_lx_amp_settle(&a);
  le_lx_amp_guitar(&a, 0.5f, 0.5f, 0.5f, 0.5f, 7.0f / 11.0f);
  int blocks = 0;
  do {
    le_lx_amp_block(&a);
    for (int i = 0; i < 64; ++i) (void)le_lx_amp_tick(&a, 0.0f);
  } while (a.dirty && ++blocks < 100000);
  CHECK(!a.dirty);
  CHECK(a.drive == a.drive_tgt);
  const float fresh = 16.0f / (a.drive * a.drive);
  printf("  after %d blocks: makeup %.9g, at the drive's target %.9g\n", blocks,
         a.makeup, fresh);
  CHECK(a.makeup != fresh);
  CHECK(fabsf(a.makeup - fresh) < 1e-2f * fresh);
}

/* A drive change glides: the output does not step. */
static void test_amp_drive_change_glides(void) {
  printf("test_amp_drive_change_glides\n");
  const int sr = 48000, n = sr;
  float p[LE_FX_PARAMS];
  amp_params(p, 0.2f, 0.5f, 0.5f, 0.5f, 7, 0);
  le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, sr);
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_AMP_CAB};
  fx->clocked = 1;
  float prev = 0.0f, jump_before = 0.0f, jump_after = 0.0f;
  for (int i = 0; i < n; ++i) {
    if (i == n / 2) p[0] = 0.9f;
    memcpy(params[0], p, sizeof(p));
    fx->clock = (uint32_t)i;
    float l = 0.1f * sinf((float)i * 0.0654f), r = l;
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    CHECK(isfinite(l));
    const float j = fabsf(l - prev);
    prev = l;
    if (i > n / 4 && i < n / 2) jump_before = fmaxf(jump_before, j);
    if (i >= n / 2 && i < n / 2 + 64) jump_after = fmaxf(jump_after, j);
  }
  printf("  largest step: %.4f before, %.4f across the change\n", jump_before,
         jump_after);
  CHECK(jump_after < 2.0f * jump_before);
  dyn_free(fx);
}

/* A print stands for an amp that has been running: in a 0.5 s loop's kept
 * pass the Studio Dist's bias no longer glides (it would for over a second
 * from a fresh amp's power-on), so the pass repeats: its first and last
 * cycles of a steady tone are the same. */
static void test_amp_print_is_steady(void) {
  printf("test_amp_print_is_steady\n");
  const int sr = 48000, len = sr / 2, period = 96; /* 500 Hz, 250 cycles */
  static float dry[48000 / 2], print[2 * (48000 / 2)];
  for (int i = 0; i < len; ++i) {
    dry[i] = 0.3f * LX_TAB48[(i % period) / 2];
  }
  int32_t types[LE_FX_MAX] = {LE_FX_AMP_CAB};
  int32_t enabled[LE_FX_MAX] = {1};
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  amp_params(params[0], 0.5f, 0.5f, 0.5f, 0.5f, 0, 1);
  le_fx_chan chan[LE_FX_MAX];
  memset(chan, 0, sizeof(chan));
  le_fx_frozen_chain chain;
  le_fx_frozen_fill(&chain, 1, 0, 1, types, enabled, params, chan, 0, 0, 0);
  CHECK(le_fx_print(&chain, 1, dry, 0, 1.0f, len, sr, sr, print, NULL, NULL,
                    NULL) == LE_OK);
  double e = 0.0, r = 0.0;
  for (int i = 0; i < period; ++i) {
    const double a = print[2 * i], b = print[2 * (len - period + i)];
    e += (a - b) * (a - b);
    r += a * a;
  }
  const double db = 10.0 * log10(e / r + 1e-30);
  printf("  first against last cycle: %.1f dB\n", db);
  CHECK(db < -80.0);
}

/* A cabinet change lands at once, as on the Looper X: the new row's
 * coefficients and its level in one step, no fade. */
static void test_amp_cabinet_change_lands_at_once(void) {
  printf("test_amp_cabinet_change_lands_at_once\n");
  static le_lx_amp a, b;
  le_lx_amp_prepare(&a, 48000);
  le_lx_amp_guitar(&a, 0.5f, 0.5f, 0.5f, 0.5f, 7.0f / 11.0f);
  le_lx_amp_settle(&a);
  le_lx_amp_prepare(&b, 48000);
  le_lx_amp_guitar(&b, 0.5f, 0.5f, 0.5f, 0.5f, 2.0f / 11.0f);
  le_lx_amp_settle(&b);
  le_lx_amp_set(&a, LE_LX_AMP_CAB_MODEL, 2.0f / 11.0f);
  CHECK(a.out == b.out);
  CHECK(a.res1_k == b.res1_k && a.res2_k == b.res2_k && a.midf_k == b.midf_k);
  CHECK(a.tap1 == b.tap1 && a.tap2 == b.tap2);
}

/* A performance render stands for what the performer heard: an Amp
 * engaged at arm had been running, so its stem starts in its steady state,
 * as a print does (le_fx_state::steady, per slot). Over the first second
 * of a 0.1 s loop of a steady tone the wet stem repeats: a cycle at 0.1 s
 * and one at 0.9 s are the same. From power-on the Studio Dist's bias would
 * still be gliding there. */
static void test_amp_performance_render_starts_steady(void) {
  printf("test_amp_performance_render_starts_steady\n");
  const char* dir = render_test_dir("wet-amp-steady");
  const int32_t sr = 48000;
  const int32_t loop_len = 4800, period = 96; /* 500 Hz, 50 cycles a loop */
  const uint64_t capture_frames = 48000;
  char loops_dir[700];
  snprintf(loops_dir, sizeof(loops_dir), "%s/loops", dir);
  test_render_mkdir(loops_dir);
  static float base[4800];
  for (int i = 0; i < loop_len; ++i) {
    base[i] = 0.3f * LX_TAB48[(i % period) / 2];
  }
  char wav_path[700];
  snprintf(wav_path, sizeof(wav_path), "%s/track1-lane0.wav", loops_dir);
  test_write_wav_mono(wav_path, base, loop_len, sr);
  char manifest[2048];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\": %d, \"capture_frames\": %llu, "
           "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
           "\"masterGain\": 1.0, \"limiterOn\": false, "
           "\"limiterCeiling\": 0.99, \"tracks\": [{\"channel\": 1, "
           "\"volume\": 1.0, \"muted\": false, \"lanes\": [{\"lane\": 0, "
           "\"deferred\": false, \"pcmRef\": \"loops/track1-lane0.wav\", "
           "\"effects\": [{\"type\": %d, \"enabled\": true, "
           "\"params\": [0.5, 0.5, 0.5, 0.5, 0.0, 1.0]}]}]}]}, "
           "\"disarmSnapshot\": {\"tracks\": []}, \"layers\": []}",
           sr, (unsigned long long)capture_frames, LE_FX_AMP_CAB);
  test_write_manifest(dir, manifest);
  char log_path[700];
  snprintf(log_path, sizeof(log_path), "%s/events.log", dir);
  FILE* lf = fopen(log_path, "wb");
  CHECK(lf != NULL);
  if (lf != NULL) {
    test_write_log_header(lf, sr, LE_TEST_EVENTS_VERSION);
    fclose(lf);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  int32_t done = 0;
  CHECK(le_perf_render_poll(e, &done, NULL, NULL) == LE_OK);
  CHECK(done == 1);
  static float wet[48000];
  CHECK(test_read_wet_stem(dir, 1, wet, (int32_t)capture_frames) ==
        (int32_t)capture_frames);
  double err = 0.0, ref = 0.0;
  for (int i = 0; i < period; ++i) {
    const double a = wet[sr / 10 + i], b = wet[9 * sr / 10 + i];
    err += (a - b) * (a - b);
    ref += b * b;
  }
  const double db = 10.0 * log10(err / ref + 1e-30);
  printf("  the cycle at 0.1 s against the one at 0.9 s: %.1f dB\n", db);
  CHECK(ref > 0.0);
  CHECK(db < -80.0);
  le_engine_destroy(e);
}

/* The steady start belongs to the effect a slot held at arm, once: the
 * Drive engaged at arm uses it up, so an Amp a logged retype puts in that
 * slot mid-capture (a rack switch) starts from power-on, as it did live,
 * its bias still gliding: a cycle 0.1 s after the retype differs from one
 * 0.9 s after. */
static void test_amp_retyped_in_a_performance_glides(void) {
  printf("test_amp_retyped_in_a_performance_glides\n");
  const char* dir = render_test_dir("wet-amp-retype");
  const int32_t sr = 48000;
  const int32_t loop_len = 4800, period = 96;
  const uint64_t capture_frames = 96000, retype_at = 24000;
  char loops_dir[700];
  snprintf(loops_dir, sizeof(loops_dir), "%s/loops", dir);
  test_render_mkdir(loops_dir);
  static float base[4800];
  for (int i = 0; i < loop_len; ++i) {
    base[i] = 0.3f * LX_TAB48[(i % period) / 2];
  }
  char wav_path[700];
  snprintf(wav_path, sizeof(wav_path), "%s/track1-lane0.wav", loops_dir);
  test_write_wav_mono(wav_path, base, loop_len, sr);
  char manifest[2048];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\": %d, \"capture_frames\": %llu, "
           "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
           "\"masterGain\": 1.0, \"limiterOn\": false, "
           "\"limiterCeiling\": 0.99, \"tracks\": [{\"channel\": 1, "
           "\"volume\": 1.0, \"muted\": false, \"lanes\": [{\"lane\": 0, "
           "\"deferred\": false, \"pcmRef\": \"loops/track1-lane0.wav\", "
           "\"effects\": [{\"type\": %d, \"enabled\": true, "
           "\"params\": [0.3, 0.5]}]}]}]}, "
           "\"disarmSnapshot\": {\"tracks\": []}, \"layers\": []}",
           sr, (unsigned long long)capture_frames, LE_FX_DRIVE);
  test_write_manifest(dir, manifest);
  char log_path[700];
  snprintf(log_path, sizeof(log_path), "%s/events.log", dir);
  FILE* lf = fopen(log_path, "wb");
  CHECK(lf != NULL);
  if (lf != NULL) {
    test_write_log_header(lf, sr, LE_TEST_EVENTS_VERSION);
    test_write_log_entry(lf, retype_at,
                         (le_command){.code = LE_CMD_SET_LANE_FX,
                                      .fx = {1, 0, 0, LE_FX_AMP_CAB}});
    fclose(lf);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  int32_t done = 0;
  CHECK(le_perf_render_poll(e, &done, NULL, NULL) == LE_OK);
  CHECK(done == 1);
  static float wet[96000];
  CHECK(test_read_wet_stem(dir, 1, wet, (int32_t)capture_frames) ==
        (int32_t)capture_frames);
  /* the cycles 0.1 s and 0.9 s after the retype, on the same phase */
  const int a0 = (int)retype_at + sr / 10, b0 = (int)retype_at + 9 * sr / 10;
  double err = 0.0, ref = 0.0;
  for (int i = 0; i < period; ++i) {
    const double a = wet[a0 + i], b = wet[b0 + i];
    err += (a - b) * (a - b);
    ref += b * b;
  }
  const double db = 10.0 * log10(err / ref + 1e-30);
  printf("  0.1 s after the retype against 0.9 s after: %.1f dB\n", db);
  CHECK(ref > 0.0);
  CHECK(db > -50.0); /* still gliding: no steady start */
  le_engine_destroy(e);
}

/* On an audio thread (a plugin's state, steady_rt) a steady start only
 * copies a value worked out ahead on a control thread
 * (le_fx_steady_prepare): with one, the Amp renders exactly as the steady
 * start worked out in place; without one, exactly as from power-on, so no
 * stall loop ran in its first block. */
static void test_amp_plugin_steady_start_copies(void) {
  printf("test_amp_plugin_steady_start_copies\n");
  const int sr = 48000, n = sr / 2;
  float p[LE_FX_PARAMS];
  amp_params(p, 0.5f, 0.5f, 0.5f, 0.5f, 0, 1);
  static float in[24000], power_on[24000], rt_bare[24000], steady[24000],
      rt_prepared[24000];
  for (int i = 0; i < n; ++i) in[i] = 0.3f * LX_TAB48[(i % 96) / 2];
  float* outs[4] = {power_on, rt_bare, steady, rt_prepared};
  for (int k = 0; k < 4; ++k) {
    le_fx_state* fx = dyn_state(LE_FX_AMP_CAB, sr);
    if (k >= 1) fx->steady = 1; /* slot 0 stands for a running amp */
    if (k == 1 || k == 3) fx->steady_rt = 1;
    if (k == 3) le_fx_steady_prepare(fx, 0, LE_FX_AMP_CAB, p, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_AMP_CAB, p, sr, in, outs[k], NULL, n, &clock);
    dyn_free(fx);
  }
  CHECK(memcmp(rt_bare, power_on, sizeof(float) * n) == 0);
  CHECK(memcmp(rt_prepared, steady, sizeof(float) * n) == 0);
  CHECK(memcmp(steady, power_on, sizeof(float) * n) != 0);
}

static void run_amp_cab_tests(void) {
  test_amp_matches_the_reference();
  test_amp_is_mono();
  test_amp_at_other_rates();
  test_amp_cabinets_start_on_time();
  test_amp_first_4x10_is_the_2x12();
  test_amp_studio_ignores_modern();
  test_amp_glides_stop_where_the_looper_x_does();
  test_amp_drive_change_glides();
  test_amp_print_is_steady();
  test_amp_cabinet_change_lands_at_once();
  test_amp_performance_render_starts_steady();
  test_amp_retyped_in_a_performance_glides();
  test_amp_plugin_steady_start_copies();
}
