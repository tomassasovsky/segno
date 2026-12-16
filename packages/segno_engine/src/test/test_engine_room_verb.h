/* The Room reverb (LE_FX_ROOM_VERB, SEG-122), which matches the Looper X's
 * captures (engine_fx_lx_reverb.c). Included by
 * test_engine_core.c after the reverb tests, whose helpers it reuses
 * (ref_residual, ref_stimulus, ref_burst, ref_energy, verb_onset,
 * verb_t60, verb_ir, verb_free, dyn_run, dyn_state, dyn_free). */

#define RV_SR 48000

/* The Room reverb's impulse response at [sr]: both sides, [n] frames, for
 * an impulse of 1 at frame 0, dry included. */
static verb_ir rv_run_at(const float* p, int n, int sr) {
  float* in = (float*)calloc((size_t)n, sizeof(float));
  verb_ir h = {(float*)calloc((size_t)n, sizeof(float)),
               (float*)calloc((size_t)n, sizeof(float)), n};
  in[0] = 1.0f;
  le_fx_state* fx = dyn_state(LE_FX_ROOM_VERB, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_ROOM_VERB, p, sr, in, h.l, h.r, n, &clock);
  dyn_free(fx);
  free(in);
  return h;
}

/* The settings: length, mix, room (of 19), bright, lo/hi, tail/ER,
 * density. */
static void rv_params(float* p, float length, float mix, int room,
                      float bright, float lo_hi, float tail_er,
                      float density) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  p[0] = length;
  p[1] = mix;
  p[2] = (float)room / 18.0f;
  p[3] = bright;
  p[4] = lo_hi;
  p[5] = tail_er;
  p[6] = density;
}

/* Every way the racks show it against the reference at 48 kHz: the four modes,
 * six of the Drum Rack's ER rooms across Lo/Hi, Tail/ER and Density, and
 * changes mid-stream (a mode, which fades both the ER section and the
 * tanks; a room, the ER section; Density, the tanks; and the settings
 * that ramp or step). */
static void test_room_verb_matches_the_reference(void) {
  printf("test_room_verb_matches_the_reference\n");
  static const struct {
    const char* name;
    float a[7], b[7]; /* b[2] < 0: no change */
  } c[14] = {
      {"HALL", {0.4f, 0.5f, 0, 0.8f, 0.5f, 0.3f, 1.0f}, {0, 0, -1}},
      {"STADIUM", {0.6f, 1.0f, 1, 0.75f, 0.5f, 0.3f, 1.0f}, {0, 0, -1}},
      {"ROOM", {0.3f, 0.3f, 2, 0.5f, 0.5f, 0.3f, 1.0f}, {0, 0, -1}},
      {"BOX", {0.9f, 0.7f, 3, 1.0f, 0.5f, 0.3f, 1.0f}, {0, 0, -1}},
      {"LARGE STUDIO", {0.16f, 0.3f, 11, 0.8f, 0.5f, 0.3f, 1.0f}, {0, 0, -1}},
      {"BOOTH", {0.5f, 1.0f, 4, 0.8f, 0.2f, 0.8f, 0.25f}, {0, 0, -1}},
      {"CHURCH", {0.9f, 0.6f, 15, 0.8f, 0.9f, 0.0f, 0.6f}, {0, 0, -1}},
      {"HALL to STADIUM",
       {0.4f, 0.5f, 0, 0.8f, 0.5f, 0.3f, 1.0f},
       {0.4f, 0.5f, 1, 0.8f, 0.5f, 0.3f, 1.0f}},
      {"LARGE STUDIO to SMALL CHAMBER",
       {0.3f, 0.6f, 11, 0.8f, 0.5f, 0.3f, 1.0f},
       {0.3f, 0.6f, 7, 0.8f, 0.5f, 0.3f, 1.0f}},
      {"Density 100 to 30 %",
       {0.3f, 0.6f, 11, 0.8f, 0.5f, 0.3f, 1.0f},
       {0.3f, 0.6f, 11, 0.8f, 0.5f, 0.3f, 0.3f}},
      {"Length, Mix and Bright",
       {0.2f, 0.3f, 0, 0.8f, 0.5f, 0.3f, 1.0f},
       {0.8f, 0.9f, 0, 0.3f, 0.5f, 0.3f, 1.0f}},
      {"OPERA HOUSE",
       {0.5f, 0.6f, 16, 0.8f, 0.5f, 0.3f, 1.0f},
       {0, 0, -1}},
      {"VINTAGE 1",
       {0.2f, 1.0f, 17, 0.8f, 0.3f, 0.8f, 0.4f},
       {0, 0, -1}},
      {"VINTAGE 2",
       {0.7f, 0.4f, 18, 0.8f, 0.6f, 0.5f, 1.0f},
       {0, 0, -1}},
  };
  for (int k = 0; k < 14; ++k) {
    float a[LE_FX_PARAMS], b[LE_FX_PARAMS];
    const float* x = c[k].a;
    const float* y = c[k].b;
    rv_params(a, x[0], x[1], (int)x[2], x[3], x[4], x[5], x[6]);
    rv_params(b, y[0], y[1], (int)y[2], y[3], y[4], y[5], y[6]);
    const double db = ref_residual(LE_FX_ROOM_VERB, a, y[2] < 0.0f ? NULL : b,
                                    RV_REF[k]);
    printf("  %s: %.1f dB against the reference\n", c[k].name, db);
    CHECK(db <= -90.0);
  }
}

/* Ed's reverb's Mode (row 7) is shown and saved, and never heard. */
static void test_room_verb_mode_is_not_heard(void) {
  printf("test_room_verb_mode_is_not_heard\n");
  const int n = 48000;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y[4];
  for (int c = 0; c < 4; ++c) y[c] = (float*)malloc(sizeof(float) * (size_t)n);
  uint32_t s = 7u;
  for (int i = 0; i < n; ++i) {
    s = s * 1664525u + 1013904223u;
    x[i] = 0.2f * (float)(int32_t)s / 2147483648.0f;
  }
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_ROOM_VERB, p);
  for (int k = 0; k < 2; ++k) {
    p[7] = (float)k;
    le_fx_state* fx = dyn_state(LE_FX_ROOM_VERB, 48000);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_ROOM_VERB, p, 48000, x, y[2 * k], y[2 * k + 1], n,
            &clock);
    dyn_free(fx);
  }
  CHECK(memcmp(y[0], x, sizeof(float) * (size_t)n) != 0);
  for (int c = 0; c < 2; ++c) {
    CHECK(memcmp(y[c], y[2 + c], sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  for (int c = 0; c < 4; ++c) free(y[c]);
}

/* At 44.1 and 96 kHz the kernel lays its lines out at the rate: on the
 * same sound each room decays as at 48 kHz, at its level, with its first
 * arrival at the same time; at 0 % Mix it is the identity. */
static void test_room_verb_at_44k_and_96k(void) {
  printf("test_room_verb_at_44k_and_96k\n");
  const int rooms[3] = {0, 3, 11};
  const int rates[3] = {48000, 44100, 96000};
  for (int k = 0; k < 3; ++k) {
    float p[LE_FX_PARAMS];
    rv_params(p, 0.5f, 1.0f, rooms[k], 0.75f, 0.5f, 0.3f, 1.0f);
    double ta = 0.0, ea = 0.0, oa = 0.0;
    for (int q = 0; q < 3; ++q) {
      const int sr = rates[q], n = 3 * sr;
      float* x = ref_burst(sr, n);
      verb_ir b = {(float*)calloc((size_t)n, sizeof(float)),
                   (float*)calloc((size_t)n, sizeof(float)), n};
      le_fx_state* fx = dyn_state(LE_FX_ROOM_VERB, sr);
      uint32_t clock = 0;
      dyn_run(fx, LE_FX_ROOM_VERB, p, sr, x, b.l, b.r, n, &clock);
      dyn_free(fx);
      free(x);
      int finite = 1;
      for (int i = 0; i < b.n; ++i) {
        finite &= isfinite(b.l[i]) && fabsf(b.l[i]) < 2.0f;
        finite &= isfinite(b.r[i]) && fabsf(b.r[i]) < 2.0f;
      }
      CHECK(finite);
      const double tb =
          0.5 * (verb_t60(b.l, sr, 0.3, 0.9) + verb_t60(b.r, sr, 0.3, 0.9));
      const double eb = (ref_energy(b.l, 0, b.n) + ref_energy(b.r, 0, b.n)) / sr;
      const double ob = verb_onset(b.l, b.n, 0, 1e-3f) / (double)sr;
      if (q == 0) {
        ta = tb;
        ea = eb;
        oa = ob;
      } else {
        printf("  room %d at %d Hz: decay %.2f s (48 kHz %.2f), level "
               "%+.2f dB, first %.2f ms (48 kHz %.2f)\n",
               rooms[k], sr, tb, ta, 10.0 * log10(eb / ea), 1000.0 * ob,
               1000.0 * oa);
        CHECK(fabs(tb - ta) < 0.05 * ta);
        CHECK(fabs(10.0 * log10(eb / ea)) < 1.0);
        CHECK(fabs(ob - oa) < 0.0005);
      }
      verb_free(b);
    }
  }
  const int all[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    float p[LE_FX_PARAMS];
    rv_params(p, 0.5f, 0.0f, 11, 0.75f, 0.5f, 0.3f, 1.0f);
    float* x = ref_stimulus(REF_STATIC);
    float* l = (float*)calloc(REF_STATIC, sizeof(float));
    le_fx_state* fx = dyn_state(LE_FX_ROOM_VERB, all[k]);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_ROOM_VERB, p, all[k], x, l, NULL, REF_STATIC, &clock);
    dyn_free(fx);
    int same = 1;
    for (int i = 0; i < REF_STATIC; ++i) same &= l[i] == x[i];
    CHECK(same);
    free(x);
    free(l);
  }
  /* At 32 kHz, the kernel's shortest lines, it runs; at 22.05 kHz those
   * lines outgrow the one-second rings and it passes the input through. */
  const int low[2] = {32000, 22050};
  for (int k = 0; k < 2; ++k) {
    for (int room = 0; room < 16; ++room) {
      float p[LE_FX_PARAMS];
      rv_params(p, 0.5f, 1.0f, room, 1.0f, 1.0f, 0.3f, 1.0f);
      verb_ir h = rv_run_at(p, low[k], low[k]);
      int finite = 1;
      double wet = 0.0;
      for (int i = 0; i < h.n; ++i) {
        finite &= isfinite(h.l[i]) && fabsf(h.l[i]) < 4.0f;
        finite &= isfinite(h.r[i]) && fabsf(h.r[i]) < 4.0f;
        if (i > 0) wet += (double)h.l[i] * h.l[i];
      }
      CHECK(finite);
      if (k == 0) {
        CHECK(wet > 1e-4);
      } else {
        CHECK(h.l[0] == 1.0f && wet == 0.0);
      }
      verb_free(h);
    }
  }
}

/* With noise in at the longest Length it stays finite and bounded. Rings
 * full of old audio are never heard: with silence in, what comes out is
 * the kernel's own denormal guards (1e-8 at the input, 1e-18 in each
 * tank) through the network, far under the old 0.5. */
static void test_room_verb_stable_and_clean(void) {
  printf("test_room_verb_stable_and_clean\n");
  for (int room = 0; room < 16; room += 5) {
    const int n = 12 * RV_SR;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* out = (float*)calloc((size_t)n, sizeof(float));
    uint32_t seed = 12345u;
    for (int i = 0; i < RV_SR; ++i) {
      seed = seed * 1664525u + 1013904223u;
      in[i] = 0.5f * ((float)(seed >> 8) / 8388608.0f - 1.0f);
    }
    float p[LE_FX_PARAMS];
    rv_params(p, 1.0f, 1.0f, room, 1.0f, 1.0f, 0.0f, 1.0f);
    le_fx_state* fx = dyn_state(LE_FX_ROOM_VERB, RV_SR);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_ROOM_VERB, p, RV_SR, in, out, NULL, n, &clock);
    dyn_free(fx);
    float peak = 0.0f;
    for (int i = 0; i < n; ++i) {
      CHECK(isfinite(out[i]));
      peak = fmaxf(peak, fabsf(out[i]));
    }
    CHECK(peak < 4.0f);
    /* Stale rings */
    fx = dyn_state(LE_FX_ROOM_VERB, RV_SR);
    for (int c = 0; c < 2; ++c) {
      for (int i = 0; i < RV_SR; ++i) fx->delay[0][c][i] = 0.5f;
    }
    memset(in, 0, sizeof(float) * (size_t)n);
    clock = 0;
    dyn_run(fx, LE_FX_ROOM_VERB, p, RV_SR, in, out, NULL, 2 * RV_SR, &clock);
    dyn_free(fx);
    float loud = 0.0f;
    for (int i = 0; i < 2 * RV_SR; ++i) loud = fmaxf(loud, fabsf(out[i]));
    CHECK(loud < 1e-6f);
    free(in);
    free(out);
  }
}

static void run_room_verb_tests(void) {
  test_room_verb_matches_the_reference();
  test_room_verb_mode_is_not_heard();
  test_room_verb_at_44k_and_96k();
  test_room_verb_stable_and_clean();
}
