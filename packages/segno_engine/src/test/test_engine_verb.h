/* The reverb kinds (#887 part 8): Spring (the firmware's, SEG-122),
 * Dub-Verb and Amb-Verb. Included by test_engine_core.c after the lo-fi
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

/* ---- The firmware ports' references (SEG-122) ----
 *
 * The Spring and the Room reverb are the Looper X firmware's SpringReverb
 * and StereoReverb, ported (engine_fx_lx_spring.c, engine_fx_lx_reverb.c).
 * Each case renders port_stimulus through the kind and compares the frames
 * at port_checkpoint with what the offline port rendered there
 * (test_engine_verb_port_refs.h). A change case runs its first settings to
 * PORT_AT and its second after; both apply it at the next 256-frame block,
 * as the firmware sets a parameter between blocks. */
#include "test_engine_verb_port_refs.h"

#define PORT_SR 48000
#define PORT_STATIC 72000  /* 1.5 s */
#define PORT_CHANGE 120000 /* 1 s, then 1.5 s after the change */
#define PORT_AT 48000

/* 0.5 at frame 0, then 50 ms of noise at 0.25 from 0.25 s. */
static float* port_stimulus(int n) {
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
static int port_checkpoints(int change, int* at) {
  int n = 0;
  for (int k = 0; k < 32; ++k) at[n++] = 7 + (change ? 3739 : 2237) * k;
  if (change) {
    for (int k = 0; k < 24; ++k) at[n++] = 48100 + 100 * k;
  }
  return n;
}

/* The residual in dB of [type] at settings [a] (to PORT_AT, then [b]; NULL
 * for none) against the reference [ref], at 48 kHz. */
static double port_residual(int32_t type, const float* a, const float* b,
                            const float (*ref)[2]) {
  const int n = b != NULL ? PORT_CHANGE : PORT_STATIC;
  float* x = port_stimulus(n);
  float* l = (float*)calloc((size_t)n, sizeof(float));
  float* r = (float*)calloc((size_t)n, sizeof(float));
  le_fx_state* fx = dyn_state(type, PORT_SR);
  uint32_t clock = 0;
  const int first = b != NULL ? PORT_AT : n;
  dyn_run(fx, type, a, PORT_SR, x, l, r, first, &clock);
  if (b != NULL) {
    dyn_run(fx, type, b, PORT_SR, x + first, l + first, r + first, n - first,
            &clock);
  }
  dyn_free(fx);
  int at[56];
  const int m = port_checkpoints(b != NULL, at);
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
static double port_energy(const float* h, int from, int to) {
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
static float* port_burst(int sr, int n) {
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

/* The Guitar Rack's spring against the port at 48 kHz, the Looper X's rate:
 * Time from 1 to 10 s (the rack's whole seconds), Mix from the Lead Crunch
 * preset's 28.9 % to 100 %, and a change of each mid-stream. */
static void test_spring_matches_the_port(void) {
  printf("test_spring_matches_the_port\n");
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
    const double db = port_residual(LE_FX_SPRING, a, c[k].change ? b : NULL,
                                    SPR_PORT_REF[k]);
    printf("  %s: %.1f dB against the port\n", c[k].name, db);
    CHECK(db <= -90.0);
  }
  /* A setting between whole seconds plays the nearest one. */
  float a[LE_FX_PARAMS] = {0};
  a[0] = dyn_setting(LE_FX_SPRING, 0, 2.3);
  a[1] = 0.5f;
  CHECK(port_residual(LE_FX_SPRING, a, NULL, SPR_PORT_REF[1]) <= -90.0);
}

/* At 44.1 and 88.2 kHz (the firmware's 244-tap kernel, every third and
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
    float* x = port_burst(sr, n);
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
    const double e = port_energy(h, 0, n) / sr;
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
    float* x = port_stimulus(PORT_STATIC);
    float* l = (float*)calloc(PORT_STATIC, sizeof(float));
    float p[LE_FX_PARAMS] = {0};
    p[0] = dyn_setting(LE_FX_SPRING, 0, 4.0);
    le_fx_state* fx = dyn_state(LE_FX_SPRING, all[k]);
    uint32_t clock = 0;
    dyn_run(fx, LE_FX_SPRING, p, all[k], x, l, NULL, PORT_STATIC, &clock);
    dyn_free(fx);
    int same = 1;
    for (int i = 0; i < PORT_STATIC; ++i) same &= l[i] == x[i];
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
   * with silence in what comes out is the firmware's own denormal guards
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

/* ---- Dub-Verb and Amb-Verb ---- */

/* One reverb pass at 48 kHz, Vol 100 %: the impulse response's left and
 * right with the dry spike removed, as the captures were read. */
typedef struct verb_ir {
  float* l;
  float* r;
  int n;
} verb_ir;

static verb_ir verb_run(int32_t ty, float dec, int n) {
  const int sr = 48000;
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

static void verb_free(verb_ir h) {
  free(h.l);
  free(h.r);
}

static double verb_energy(const float* h, int from, int to) {
  double e = 0.0;
  for (int i = from; i < to; ++i) e += (double)h[i] * h[i];
  return e;
}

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

/* Each reverb against its Phase 0 captures (#891), the numbers read off the
 * captures' impulse responses the same way: the decay (a line through 20 ms
 * energies over the window given), the wet energy (whole, and the first
 * 90 ms, which does not move with Dec), the first arrival (left and right),
 * and the left-right correlation. */
static void verb_against(int32_t ty, const char* name, float dec, double from_s,
                         double to_s, double t_cap, double e_cap,
                         double early_cap, double first_l_ms,
                         double first_r_ms) {
  const int sr = 48000;
  const int n = (int)((to_s + 2.0) * sr);
  verb_ir h = verb_run(ty, dec, n);
  const double t = 0.5 * (verb_t60(h.l, sr, from_s, to_s) +
                          verb_t60(h.r, sr, from_s, to_s));
  const double e =
      0.5 * (verb_energy(h.l, 1, n) + verb_energy(h.r, 1, n));
  const int e90 = (int)(0.09 * sr);
  const double early = 0.5 * (verb_energy(h.l, 1, e90) + verb_energy(h.r, 1, e90));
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

/* Vol is a partial crossfade, as measured: at 0 % the dry passes untouched
 * and no wet; at 100 % the dry is 0.66 (Dub) or 0.71 (Amb) of the input. */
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
      const double wet = verb_energy(out, 1, n);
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

/* The rings can hold another type's audio (a retype keeps them) or this
 * type's at another rate: nothing the reverb did not write since its state
 * was cleared may sound. Rings full of old audio and silence in give
 * silence out. */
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
    int loud = 0;
    for (int i = 0; i < n; ++i) loud += out[i] != 0.0f;
    CHECK(loud == 0);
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
  test_spring_matches_the_port();
  test_spring_at_other_rates();
  test_spring_stable_at_ten_seconds();
  test_dub_verbs_match_the_captures();
  test_dub_verbs_volume();
  test_dub_verbs_stable_at_the_longest_decay();
  test_dub_verbs_ignore_stale_rings();
  test_verb_offline_equals_live();
  test_verb_on_a_lane();
}
