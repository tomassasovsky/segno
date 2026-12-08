/* The reverb kinds (#887 part 8): Spring (SEG-122),
 * Dub-Verb and Amb-Verb (SEG-131). Included by test_engine_core.c after the lo-fi
 * tests, whose helpers it reuses (dyn_setting, dyn_run, dyn_state,
 * dyn_free). */

/* The decay of [h] (n samples at sr) from [from_s] to [to_s], as the time to
 * fall 60 dB: a line through the energies of [win_s] windows, in dB. */
static double verb_t60_win(const float* h, int sr, double from_s, double to_s,
                           double win_s) {
  const int win = (int)(win_s * sr + 0.5);
  double sx = 0, sy = 0, sxx = 0, sxy = 0;
  int n = 0;
  for (int a = (int)(from_s * sr); a + win <= (int)(to_s * sr); a += win) {
    double e = 0.0;
    for (int i = a; i < a + win; ++i) e += (double)h[i] * h[i];
    const double x = (double)a / sr;
    const double y = 10.0 * log10(e / win + 1e-30);
    sx += x; sy += y; sxx += x * x; sxy += x * y;
    n++;
  }
  const double slope = (n * sxy - sx * sy) / (n * sxx - sx * sx);
  return -60.0 / slope;
}

/* verb_t60_win in 20 ms windows. */
static double verb_t60(const float* h, int sr, double from_s, double to_s) {
  return verb_t60_win(h, sr, from_s, to_s, 0.020);
}

/* ---- The references (SEG-122) ----
 *
 * The Spring and the Room reverb match the Looper X's captures
 * (engine_fx_lx_spring.c, engine_fx_lx_reverb.c). Each case renders
 * ref_stimulus through the kind and compares the frames at ref_checkpoints
 * with the reference render of the same case (test_engine_verb_refs.h),
 * the one the captures were matched with. A change case runs its first
 * settings to REF_AT and its second after; both apply it at the next
 * 256-frame block. */
#include "test_engine_verb_refs.h"

#define REF_SR 48000
#define REF_STATIC 72000  /* 1.5 s */
#define REF_CHANGE 120000 /* 1 s, then 1.5 s after the change */
#define REF_AT 48000

/* 0.5 at frame 0, then 50 ms of noise at 0.25 from 0.25 s. */
static float* ref_stimulus(int n) {
  float* x = (float*)calloc((size_t)n, sizeof(float));
  x[0] = 0.5f;
  uint32_t seed = 12345u;
  for (int i = 12000; i < 14400; ++i) {
    seed = seed * 1664525u + 1013904223u;
    x[i] = 0.25f * ((float)(seed >> 8) / 8388608.0f - 1.0f);
  }
  return x;
}

/* The frames a case is compared at: 32 across the render, and for a change
 * 24 more across its crossfade. */
static int ref_checkpoints(int change, int* at) {
  int n = 0;
  for (int k = 0; k < 32; ++k) at[n++] = 7 + (change ? 3739 : 2237) * k;
  if (change) {
    for (int k = 0; k < 24; ++k) at[n++] = 48100 + 100 * k;
  }
  return n;
}

/* The residual in dB of [type] at settings [a] (to REF_AT, then [b]; NULL
 * for none) against the reference [ref], at 48 kHz. */
static double ref_residual(int32_t type, const float* a, const float* b,
                            const float (*ref)[2]) {
  const int n = b != NULL ? REF_CHANGE : REF_STATIC;
  float* x = ref_stimulus(n);
  float* l = (float*)calloc((size_t)n, sizeof(float));
  float* r = (float*)calloc((size_t)n, sizeof(float));
  le_fx_state* fx = dyn_state(type, REF_SR);
  uint32_t clock = 0;
  const int first = b != NULL ? REF_AT : n;
  dyn_run(fx, type, a, REF_SR, x, l, r, first, &clock);
  if (b != NULL) {
    dyn_run(fx, type, b, REF_SR, x + first, l + first, r + first, n - first,
            &clock);
  }
  dyn_free(fx);
  int at[56];
  const int m = ref_checkpoints(b != NULL, at);
  double err = 0.0, sig = 0.0;
  for (int k = 0; k < m; ++k) {
    const double el = (double)l[at[k]] - ref[k][0];
    const double er = (double)r[at[k]] - ref[k][1];
    err += el * el + er * er;
    sig += (double)ref[k][0] * ref[k][0] + (double)ref[k][1] * ref[k][1];
  }
  free(x);
  free(l);
  free(r);
  return 10.0 * log10(err / sig + 1e-30);
}

/* The energy of h[from..to). */
static double ref_energy(const float* h, int from, int to) {
  double e = 0.0;
  for (int i = from; i < to; ++i) e += (double)h[i] * h[i];
  return e;
}

/* The first frame from [from] at which |h| passes [floor]. */
static int verb_onset(const float* h, int n, int from, float floor) {
  for (int i = from; i < n; ++i) {
    if (fabsf(h[i]) > floor) return i;
  }
  return -1;
}

/* 0.2 s of a 500 Hz cosine at 0.25 from frame 0 at [sr], then silence to
 * [n]: the same sound at every rate, where an impulse is not (a sample
 * holds half the energy at twice the rate). */
static float* ref_burst(int sr, int n) {
  float* x = (float*)calloc((size_t)n, sizeof(float));
  for (int i = 0; i < sr / 5; ++i) {
    x[i] = 0.25f * (float)cos(2.0 * 3.14159265358979 * 500.0 * i / sr);
  }
  return x;
}

/* ---- Spring ---- */

/* The spring's decay from [from_s] to [to_s] in windows a 38 ms trip long:
 * its echoes come every trip with little between them, so 20 ms windows
 * alternate between an echo and the gap. */
static double spring_t60(const float* h, int sr, double from_s, double to_s) {
  return verb_t60_win(h, sr, from_s, to_s, 0.038);
}

/* The spring's impulse response at [sr], Time [time] s and Mix [mix],
 * [n] samples, its first sample (the dry spike) zeroed. */
static float* spring_ir(int sr, double time, float mix, int n) {
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* h = (float*)calloc((size_t)n, sizeof(float));
  in[0] = 1.0f;
  float p[LE_FX_PARAMS] = {0};
  p[0] = dyn_setting(LE_FX_SPRING, 0, time);
  p[1] = mix;
  le_fx_state* fx = dyn_state(LE_FX_SPRING, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_SPRING, p, sr, in, h, NULL, n, &clock);
  dyn_free(fx);
  h[0] = 0.0f;
  free(in);
  return h;
}

/* The Guitar Rack's spring against the reference at 48 kHz, the Looper X's rate:
 * Time from 1 to 10 s (the rack's whole seconds), Mix from the Lead Crunch
 * preset's 28.9 % to 100 %, and a change of each mid-stream. */
static void test_spring_matches_the_reference(void) {
  printf("test_spring_matches_the_reference\n");
  static const struct {
    const char* name;
    double time[2];
    float mix[2];
    int change;
  } c[6] = {{"1 s", {1, 1}, {0.28899368f, 0.28899368f}, 0},
            {"2 s", {2, 2}, {0.5f, 0.5f}, 0},
            {"5 s", {5, 5}, {0.28899368f, 0.28899368f}, 0},
            {"10 s", {10, 10}, {1.0f, 1.0f}, 0},
            {"Time 2 to 8 s", {2, 8}, {0.4f, 0.4f}, 1},
            {"Mix 20 to 90 %", {3, 3}, {0.2f, 0.9f}, 1}};
  for (int k = 0; k < 6; ++k) {
    float a[LE_FX_PARAMS] = {0}, b[LE_FX_PARAMS] = {0};
    a[0] = dyn_setting(LE_FX_SPRING, 0, c[k].time[0]);
    a[1] = c[k].mix[0];
    b[0] = dyn_setting(LE_FX_SPRING, 0, c[k].time[1]);
    b[1] = c[k].mix[1];
    const double db = ref_residual(LE_FX_SPRING, a, c[k].change ? b : NULL,
                                    SPR_REF[k]);
    printf("  %s: %.1f dB against the reference\n", c[k].name, db);
    CHECK(db <= -90.0);
  }
  /* A setting between whole seconds plays the nearest one. */
  float a[LE_FX_PARAMS] = {0};
  a[0] = dyn_setting(LE_FX_SPRING, 0, 2.3);
  a[1] = 0.5f;
  CHECK(ref_residual(LE_FX_SPRING, a, NULL, SPR_REF[1]) <= -90.0);
}

/* At 44.1 and 88.2 kHz (the 244-tap kernel, every third and
 * every sixth sample) and 96 and 192 kHz (its 266-tap one, every sixth and
 * every twelfth) the spring decays as at 48 on the same sound, at the level
 * and with the first echo where 48 kHz has them; at 0 % Mix it is the
 * identity. */
static void test_spring_at_other_rates(void) {
  printf("test_spring_at_other_rates\n");
  const int rates[5] = {48000, 44100, 88200, 96000, 192000};
  double t48 = 0.0, e48 = 0.0, o48 = 0.0;
  for (int k = 0; k < 5; ++k) {
    const int sr = rates[k], n = 3 * sr;
    float* x = ref_burst(sr, n);
    float* h = (float*)calloc((size_t)n, sizeof(float));
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_SPRING, 0, 3.0);
    p[1] = 1.0f; /* the wet alone: a dry of 0 */
    le_fx_state* fx = dyn_state(LE_FX_SPRING, sr);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_SPRING, p, sr, x, h, NULL, n, &clock);
    dyn_free(fx);
    int finite = 1;
    for (int i = 0; i < n; ++i) finite &= isfinite(h[i]) && fabsf(h[i]) < 2.0f;
    CHECK(finite);
    const double t = spring_t60(h, sr, 0.5, 2.0);
    const double e = ref_energy(h, 0, n) / sr;
    const double o = verb_onset(h, n, 0, 1e-3f) / (double)sr;
    if (k == 0) {
      t48 = t;
      e48 = e;
      o48 = o;
    } else {
      printf("  %d Hz: decay %.2f s (48 kHz %.2f), level %+.2f dB, first "
             "echo %.2f ms (48 kHz %.2f)\n",
             sr, t, t48, 10.0 * log10(e / e48), 1000.0 * o, 1000.0 * o48);
      CHECK(fabs(t - t48) < 0.05 * t48);
      CHECK(fabs(10.0 * log10(e / e48)) < 1.0);
      CHECK(fabs(o - o48) < 0.0005);
    }
    free(x);
    free(h);
  }
  const int all[3] = {44100, 48000, 96000};
  for (int k = 0; k < 3; ++k) {
    float* x = ref_stimulus(REF_STATIC);
    float* l = (float*)calloc(REF_STATIC, sizeof(float));
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_SPRING, 0, 4.0);
    le_fx_state* fx = dyn_state(LE_FX_SPRING, all[k]);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_SPRING, p, all[k], x, l, NULL, REF_STATIC, &clock);
    dyn_free(fx);
    int same = 1;
    for (int i = 0; i < REF_STATIC; ++i) same &= l[i] == x[i];
    CHECK(same);
    free(x);
    free(l);
  }
}

/* At the longest Time, with noise in the loop, the spring stays finite and
 * dies away once the input stops; stale rings are never heard. */
static void test_spring_stable_at_ten_seconds(void) {
  printf("test_spring_stable_at_ten_seconds\n");
  const int sr = 48000;
  const int n = 12 * sr;
  float* in = (float*)calloc((size_t)n, sizeof(float));
  float* out = (float*)calloc((size_t)n, sizeof(float));
  uint32_t seed = 12345u;
  for (int i = 0; i < sr; ++i) {
    seed = seed * 1664525u + 1013904223u;
    in[i] = 0.5f * ((float)(seed >> 8) / 8388608.0f - 1.0f);
  }
  float p[LE_FX_PARAMS] = {0};
  p[0] = 1.0f; /* 10 s */
  p[1] = 1.0f;
  le_fx_state* fx = dyn_state(LE_FX_SPRING, sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_SPRING, p, sr, in, out, NULL, n, &clock);
  dyn_free(fx);
  double early = 0.0;
  double late = 0.0;
  for (int i = 0; i < n; ++i) {
    CHECK(isfinite(out[i]));
    if (i >= sr && i < 2 * sr) early += (double)out[i] * out[i];
    if (i >= 11 * sr) late += (double)out[i] * out[i];
  }
  /* Ten seconds on, well over 20 dB down. */
  CHECK(late < early * 0.01);
  /* Its lines are the slot's rings: old audio there is never heard, and
   * with silence in what comes out is the kernel's own denormal guards
   * (1e-8 at the input, -1e-10 in the all-passes). */
  fx = dyn_state(LE_FX_SPRING, sr);
  for (int c = 0; c < 2; ++c) {
    for (int i = 0; i < sr; ++i) fx->delay[0][c][i] = 0.5f;
  }
  memset(in, 0, sizeof(float) * (size_t)n);
  clock = 0;
  dyn_run(fx, LE_FX_SPRING, p, sr, in, out, NULL, 2 * sr, &clock);
  dyn_free(fx);
  float loud = 0.0f;
  for (int i = 0; i < 2 * sr; ++i) loud = fmaxf(loud, fabsf(out[i]));
  CHECK(loud < 1e-6f);
  free(in);
  free(out);
}

/* ---- Dub-Verb and Amb-Verb (SEG-131) ----
 *
 * The Dub Rack's two reverbs are the Room reverb's kernel at the rack's
 * fixed settings. Each case renders ref_stimulus through the kind and
 * compares it with the reference render of the same case
 * (test_engine_dub_verb_refs.h), as the Room reverb's are. */
#include "test_engine_dub_verb_refs.h"

/* An impulse response: left and right, [n] frames. */
typedef struct verb_ir {
  float* l;
  float* r;
  int n;
} verb_ir;

static void verb_free(verb_ir h) {
  free(h.l);
  free(h.r);
}

/* One reverb pass at [sr], Vol 100 %: the impulse response's left and
 * right with the dry spike removed, as the captures were read. */
static verb_ir verb_run_at(int32_t ty, float dec, int n, int sr) {
  float* in = (float*)calloc((size_t)n, sizeof(float));
  verb_ir h = {(float*)calloc((size_t)n, sizeof(float)),
               (float*)calloc((size_t)n, sizeof(float)), n};
  in[0] = 1.0f;
  float p[LE_FX_PARAMS] = {0};
  le_fx_defaults(ty, p);
  p[0] = dec;
  p[1] = 1.0f;
  le_fx_state* fx = dyn_state(ty, sr);
  uint32_t clock = 0;
  dyn_run(fx, ty, p, sr, in, h.l, h.r, n, &clock);
  dyn_free(fx);
  h.l[0] = 0.0f;
  h.r[0] = 0.0f;
  free(in);
  return h;
}

static verb_ir verb_run(int32_t ty, float dec, int n) {
  return verb_run_at(ty, dec, n, 48000);
}

/* The first frame from [from] within 20 dB of [h]'s peak. */
static int verb_first(const float* h, int n, int from) {
  float pk = 0.0f;
  for (int i = from; i < n; ++i) pk = fabsf(h[i]) > pk ? fabsf(h[i]) : pk;
  for (int i = from; i < n; ++i) {
    if (fabsf(h[i]) > 0.1f * pk) return i;
  }
  return -1;
}

static double verb_corr(const float* a, const float* b, int from, int to) {
  double sab = 0, saa = 0, sbb = 0;
  for (int i = from; i < to; ++i) {
    sab += (double)a[i] * b[i];
    saa += (double)a[i] * a[i];
    sbb += (double)b[i] * b[i];
  }
  return sab / sqrt(saa * sbb + 1e-30);
}

/* Dec and Vol at the rack's settings and at the ends of their ranges, and
 * a change of both mid-stream, against the reference at 48 kHz. */
static void test_dub_verbs_match_the_reference(void) {
  printf("test_dub_verbs_match_the_reference\n");
  static const struct {
    const char* name;
    int32_t ty;
    float a[2], b[2]; /* b[0] < 0: no change */
  } c[8] = {
      {"Dub-Verb, the rack's", LE_FX_DUB_VERB, {0.7f, 0.2f}, {-1, 0}},
      {"Dub-Verb Dec 0.3, Vol 100 %", LE_FX_DUB_VERB, {0.3f, 1.0f}, {-1, 0}},
      {"Dub-Verb Dec 0.99, Vol 50 %", LE_FX_DUB_VERB, {0.99f, 0.5f}, {-1, 0}},
      {"Amb-Verb, the rack's", LE_FX_AMB_VERB, {0.2f, 0.4f}, {-1, 0}},
      {"Amb-Verb Dec 0.6, Vol 100 %", LE_FX_AMB_VERB, {0.6f, 1.0f}, {-1, 0}},
      {"Amb-Verb Dec 0.99, Vol 50 %", LE_FX_AMB_VERB, {0.99f, 0.5f}, {-1, 0}},
      {"Dub-Verb Dec and Vol", LE_FX_DUB_VERB, {0.5f, 0.5f}, {0.8f, 0.9f}},
      {"Amb-Verb Dec and Vol", LE_FX_AMB_VERB, {0.3f, 0.6f}, {0.7f, 0.3f}},
  };
  for (int k = 0; k < 8; ++k) {
    float a[LE_FX_PARAMS] = {0}, b[LE_FX_PARAMS] = {0};
    le_fx_defaults(c[k].ty, a);
    le_fx_defaults(c[k].ty, b);
    a[0] = c[k].a[0];
    a[1] = c[k].a[1];
    b[0] = c[k].b[0];
    b[1] = c[k].b[1];
    const double db =
        ref_residual(c[k].ty, a, c[k].b[0] < 0.0f ? NULL : b, DV_REF[k]);
    printf("  %s: %.1f dB against the reference\n", c[k].name, db);
    CHECK(db <= -90.0);
  }
}

/* Each reverb against its #891 captures, with the numbers read off the
 * captures' impulse responses the same way: the decay (a line through 20 ms
 * energies over the window given), the wet energy (whole, and the first
 * 90 ms, which does not move with Dec), the first arrival (left and right),
 * and the left-right correlation. The references above are the renders
 * that match those captures sample by sample; this checks them against the
 * captures' own figures, in the tolerances the fitted kernels were held
 * to. */
static void verb_against(int32_t ty, const char* name, float dec, double from_s,
                         double to_s, double t_cap, double e_cap,
                         double early_cap, double first_l_ms,
                         double first_r_ms) {
  const int sr = 48000;
  const int n = (int)((to_s + 2.0) * sr);
  verb_ir h = verb_run(ty, dec, n);
  const double t = 0.5 * (verb_t60(h.l, sr, from_s, to_s) +
                          verb_t60(h.r, sr, from_s, to_s));
  const double e = 0.5 * (ref_energy(h.l, 1, n) + ref_energy(h.r, 1, n));
  const int e90 = (int)(0.09 * sr);
  const double early =
      0.5 * (ref_energy(h.l, 1, e90) + ref_energy(h.r, 1, e90));
  const int skip = ty == LE_FX_DUB_VERB ? 5 : 1; /* past the immediate tail */
  const double fl = 1000.0 * verb_first(h.l, n, skip) / sr;
  const double fr = 1000.0 * verb_first(h.r, n, skip) / sr;
  const double c = verb_corr(h.l, h.r, 100, sr);
  printf("  %s Dec %.1f: decay %.2f s (capture %.2f), energy %.1f dB "
         "(capture %.1f), early %.1f dB (capture %.1f), first %.2f / %.2f ms "
         "(capture %.2f / %.2f), L/R correlation %.2f\n",
         name, (double)dec, t, t_cap, 10.0 * log10(e), 10.0 * log10(e_cap),
         10.0 * log10(early), 10.0 * log10(early_cap), fl, fr, first_l_ms,
         first_r_ms, c);
  CHECK(fabs(t - t_cap) < 0.12 * t_cap);
  CHECK(fabs(10.0 * log10(e / e_cap)) < 1.0);
  CHECK(fabs(10.0 * log10(early / early_cap)) < 1.0);
  CHECK(fabs(fl - first_l_ms) < 0.1);
  CHECK(fabs(fr - first_r_ms) < 0.1);
  CHECK(fabs(c) < 0.1);
  verb_free(h);
}

static void test_dub_verbs_match_the_captures(void) {
  printf("test_dub_verbs_match_the_captures\n");
  verb_against(LE_FX_DUB_VERB, "Dub-Verb", 0.5f, 0.2, 1.2, 2.39, 0.1071,
               0.0715, 10.17, 10.62);
  verb_against(LE_FX_DUB_VERB, "Dub-Verb", 0.8f, 0.3, 2.5, 6.06, 0.1771,
               0.0715, 10.17, 10.62);
  verb_against(LE_FX_AMB_VERB, "Amb-Verb", 0.2f, 0.12, 0.5, 0.60, 0.2377,
               0.1938, 24.58, 24.56);
  verb_against(LE_FX_AMB_VERB, "Amb-Verb", 0.8f, 0.2, 1.5, 3.66, 0.3100,
               0.1939, 24.58, 24.56);
}

/* Vol 0 % passes the input untouched; at 100 % (Mix 0.5) the dry is
 * equal power with the wet, 0.71, which the Dub-Verb's 7.9 Hz low cut
 * brings to 0.66 on the first frame. */
static void test_dub_verbs_volume(void) {
  printf("test_dub_verbs_volume\n");
  const int32_t types[2] = {LE_FX_DUB_VERB, LE_FX_AMB_VERB};
  const double dry_full[2] = {0.6616, 0.7062};
  for (int k = 0; k < 2; ++k) {
    for (int v = 0; v < 2; ++v) {
      const int sr = 48000;
      const int n = sr / 10;
      float* in = (float*)calloc((size_t)n, sizeof(float));
      float* out = (float*)calloc((size_t)n, sizeof(float));
      in[0] = 1.0f;
      float p[LE_FX_PARAMS] = {0};
      le_fx_defaults(types[k], p);
      p[1] = (float)v;
      le_fx_state* fx = dyn_state(types[k], sr);
      uint32_t clock = 0;
      dyn_run(fx, types[k], p, sr, in, out, NULL, n, &clock);
      dyn_free(fx);
      const double wet = ref_energy(out, 1, n);
      if (v == 0) {
        CHECK(out[0] == 1.0f);
        CHECK(wet == 0.0);
      } else {
        CHECK(fabs(out[0] - dry_full[k]) < 1e-3);
        CHECK(wet > 0.01);
      }
      free(in);
      free(out);
    }
  }
}

/* The wet alone, both sides, at Vol 100 % ([p] with p[1] = 1): the run at
 * Vol 100 % less the dry, which is the run at Vol 0 % (the input as the
 * kernel mixes it) times the dry gain at Mix 0.5 (0.70625). The gains are
 * set at prepare and only change on a setting, so the dry cancels to the
 * float floor. */
static verb_ir dv_wet(int32_t ty, const float* p, const float* x, int sr,
                      int n) {
  verb_ir w = {(float*)calloc((size_t)n, sizeof(float)),
               (float*)calloc((size_t)n, sizeof(float)), n};
  float* dl = (float*)calloc((size_t)n, sizeof(float));
  float* dr = (float*)calloc((size_t)n, sizeof(float));
  float q[LE_FX_PARAMS];
  memcpy(q, p, sizeof(q));
  for (int v = 0; v < 2; ++v) {
    q[1] = (float)v;
    le_fx_state* fx = dyn_state(ty, sr);
    uint32_t clock = 0;
    dyn_run(fx, ty, q, sr, x, v ? w.l : dl, v ? w.r : dr, n, &clock);
    dyn_free(fx);
  }
  const float gd = 1.0f + (0.5f * 0.35f - 1.35f) * (0.5f * 0.5f);
  for (int i = 0; i < n; ++i) {
    w.l[i] -= gd * dl[i];
    w.r[i] -= gd * dr[i];
  }
  free(dl);
  free(dr);
  return w;
}

/* At 44.1 and 96 kHz the kernel lays its lines out at the rate: on the
 * same sound the wet alone decays as at 48 kHz, at its level, and its
 * impulse response's first arrival (read as the captures were, past the
 * Dub-Verb's immediate tail) comes at the same time. */
static void test_dub_verbs_at_44k_and_96k(void) {
  printf("test_dub_verbs_at_44k_and_96k\n");
  const int32_t types[2] = {LE_FX_DUB_VERB, LE_FX_AMB_VERB};
  const int rates[3] = {48000, 44100, 96000};
  for (int k = 0; k < 2; ++k) {
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(types[k], p);
    p[0] = 0.5f;
    p[1] = 1.0f;
    double ta = 0.0, ea = 0.0, la = 0.0, ra = 0.0;
    for (int q = 0; q < 3; ++q) {
      const int sr = rates[q], n = 3 * sr;
      float* x = ref_burst(sr, n);
      verb_ir b = dv_wet(types[k], p, x, sr, n);
      int finite = 1;
      for (int i = 0; i < b.n; ++i) {
        finite &= isfinite(b.l[i]) && fabsf(b.l[i]) < 2.0f;
        finite &= isfinite(b.r[i]) && fabsf(b.r[i]) < 2.0f;
      }
      CHECK(finite);
      const double tb =
          0.5 * (verb_t60(b.l, sr, 0.3, 0.9) + verb_t60(b.r, sr, 0.3, 0.9));
      const double eb = (ref_energy(b.l, 0, b.n) + ref_energy(b.r, 0, b.n)) / sr;
      /* 0.1 ms, the 5 frames at 48 kHz the captures were read past. */
      const int skip = (sr + 9999) / 10000;
      verb_ir h = verb_run_at(types[k], p[0], sr / 2, sr);
      const double lb = verb_first(h.l, h.n, skip) / (double)sr;
      const double rb = verb_first(h.r, h.n, skip) / (double)sr;
      verb_free(h);
      if (q == 0) {
        ta = tb;
        ea = eb;
        la = lb;
        ra = rb;
      } else {
        printf("  %s at %d Hz: decay %.2f s (48 kHz %.2f), level %+.2f dB, "
               "first %.2f / %.2f ms (48 kHz %.2f / %.2f)\n",
               k == 0 ? "Dub-Verb" : "Amb-Verb", sr, tb, ta,
               10.0 * log10(eb / ea), 1000.0 * lb, 1000.0 * rb, 1000.0 * la,
               1000.0 * ra);
        CHECK(fabs(tb - ta) < 0.05 * ta);
        CHECK(fabs(10.0 * log10(eb / ea)) < 1.0);
        CHECK(fabs(lb - la) < 0.0005);
        CHECK(fabs(rb - ra) < 0.0005);
      }
      free(x);
      verb_free(b);
    }
  }
}

/* At 32 kHz, the kernel's shortest lines, both run; at 22.05 kHz those
 * lines outgrow the one-second rings and each passes the input through. */
static void test_dub_verbs_below_44k(void) {
  printf("test_dub_verbs_below_44k\n");
  const int32_t types[2] = {LE_FX_DUB_VERB, LE_FX_AMB_VERB};
  const int low[2] = {32000, 22050};
  for (int k = 0; k < 2; ++k) {
    for (int q = 0; q < 2; ++q) {
      const int sr = low[q], n = 2 * sr;
      float* in = (float*)calloc((size_t)n, sizeof(float));
      verb_ir h = {(float*)calloc((size_t)n, sizeof(float)),
                   (float*)calloc((size_t)n, sizeof(float)), n};
      in[0] = 1.0f;
      float p[LE_FX_PARAMS] = {0};
      le_fx_defaults(types[k], p);
      p[0] = 0.99f;
      p[1] = 1.0f;
      le_fx_state* fx = dyn_state(types[k], sr);
      uint32_t clock = 0;
      dyn_run(fx, types[k], p, sr, in, h.l, h.r, n, &clock);
      dyn_free(fx);
      int finite = 1;
      double wet = 0.0;
      for (int i = 0; i < n; ++i) {
        finite &= isfinite(h.l[i]) && fabsf(h.l[i]) < 4.0f;
        finite &= isfinite(h.r[i]) && fabsf(h.r[i]) < 4.0f;
        if (i > 0) wet += (double)h.l[i] * h.l[i];
      }
      CHECK(finite);
      if (q == 0) {
        CHECK(wet > 1e-4);
      } else {
        CHECK(h.l[0] == 1.0f && wet == 0.0);
      }
      free(in);
      verb_free(h);
    }
  }
}

/* The rings can hold another type's audio (a retype keeps them) or this
 * type's at another rate: nothing the reverb did not write since its state
 * was cleared may sound. With rings full of old audio and silence in, what
 * comes out is the kernel's own denormal guards, far under the old 0.5. */
static void test_dub_verbs_ignore_stale_rings(void) {
  printf("test_dub_verbs_ignore_stale_rings\n");
  const int32_t types[2] = {LE_FX_DUB_VERB, LE_FX_AMB_VERB};
  for (int k = 0; k < 2; ++k) {
    const int sr = 48000;
    const int n = 2 * sr;
    le_fx_state* fx = dyn_state(types[k], sr);
    for (int c = 0; c < 2; ++c) {
      CHECK(fx->delay[0][c] != NULL);
      for (int i = 0; i < sr; ++i) fx->delay[0][c][i] = 0.5f;
    }
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* out = (float*)calloc((size_t)n, sizeof(float));
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(types[k], p);
    p[0] = 0.9f;
    p[1] = 1.0f;
    uint32_t clock = 0;
    dyn_run(fx, types[k], p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    float loud = 0.0f;
    for (int i = 0; i < n; ++i) loud = fmaxf(loud, fabsf(out[i]));
    CHECK(loud < 1e-6f);
    free(in);
    free(out);
  }
}

/* At the longest Dec, with noise in, both stay finite and bounded. */
static void test_dub_verbs_stable_at_the_longest_decay(void) {
  printf("test_dub_verbs_stable_at_the_longest_decay\n");
  const int32_t types[2] = {LE_FX_DUB_VERB, LE_FX_AMB_VERB};
  for (int k = 0; k < 2; ++k) {
    const int sr = 48000;
    const int n = 12 * sr;
    float* in = (float*)calloc((size_t)n, sizeof(float));
    float* out = (float*)calloc((size_t)n, sizeof(float));
    uint32_t seed = 12345u;
    for (int i = 0; i < sr; ++i) {
      seed = seed * 1664525u + 1013904223u;
      in[i] = 0.5f * ((float)(seed >> 8) / 8388608.0f - 1.0f);
    }
    float p[LE_FX_PARAMS] = {0};
    le_fx_defaults(types[k], p);
    p[0] = 1.0f; /* 144 s */
    p[1] = 1.0f;
    le_fx_state* fx = dyn_state(types[k], sr);
    uint32_t clock = 0;
    dyn_run(fx, types[k], p, sr, in, out, NULL, n, &clock);
    dyn_free(fx);
    float peak = 0.0f;
    for (int i = 0; i < n; ++i) {
      CHECK(isfinite(out[i]));
      if (fabsf(out[i]) > peak) peak = fabsf(out[i]);
    }
    CHECK(peak < 4.0f);
    free(in);
    free(out);
  }
}

/* ---- all ---- */

static void verb_offline_equals_live(int32_t ty) {
  const int sr = 48000;
  const int n = 4096;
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
  CHECK(le_fx_type_drains(ty));
  CHECK(!le_fx_type_free_running(ty));
  dyn_free(live);
  dyn_free(off);
}

static void test_verb_offline_equals_live(void) {
  printf("test_verb_offline_equals_live\n");
  verb_offline_equals_live(LE_FX_SPRING);
  verb_offline_equals_live(LE_FX_DUB_VERB);
  verb_offline_equals_live(LE_FX_AMB_VERB);
  verb_offline_equals_live(LE_FX_ROOM_VERB);
}

static void verb_on_a_lane(int32_t ty) {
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

static void test_verb_on_a_lane(void) {
  printf("test_verb_on_a_lane\n");
  verb_on_a_lane(LE_FX_SPRING);
  verb_on_a_lane(LE_FX_DUB_VERB);
  verb_on_a_lane(LE_FX_AMB_VERB);
  verb_on_a_lane(LE_FX_ROOM_VERB);
}

static void run_verb_tests(void) {
  test_spring_matches_the_reference();
  test_spring_at_other_rates();
  test_spring_stable_at_ten_seconds();
  test_dub_verbs_match_the_reference();
  test_dub_verbs_match_the_captures();
  test_dub_verbs_volume();
  test_dub_verbs_at_44k_and_96k();
  test_dub_verbs_below_44k();
  test_dub_verbs_stable_at_the_longest_decay();
  test_dub_verbs_ignore_stale_rings();
  test_verb_offline_equals_live();
  test_verb_on_a_lane();
}
