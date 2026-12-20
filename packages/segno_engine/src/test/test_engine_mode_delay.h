/* The Mode delay, the Looper X's (SEG-121), against its reference renders.
 * Included by test_engine_core.c. */

#define MD_SR 48000

/* [bpm] in 4/4 at [sr], as the engine publishes it. */
static le_fx_tempo md_tempo(double bpm, int sr) {
  le_fx_tempo t;
  memset(&t, 0, sizeof(t));
  t.qpf = (float)(bpm / 60.0 / (double)sr);
  t.num = 4;
  t.den = 4;
  return t;
}

/* A one-slot Mode delay on [t] at [sr], its line ready. */
static le_fx_state* md_state_at(const le_fx_tempo* t, int sr) {
  le_fx_state* fx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
  CHECK(fx != NULL);
  for (int s = 0; s < LE_FX_MAX; ++s) le_fx_enable_seed_settled(fx, s);
  CHECK(le_fx_prepare(fx, 0, LE_FX_MODE_DELAY, sr) == LE_OK);
  le_fx_entry_reset(fx, 0, LE_FX_MODE_DELAY);
  fx->tempo = t;
  fx->clocked = 1;
  return fx;
}

static le_fx_state* md_state(const le_fx_tempo* t) {
  return md_state_at(t, MD_SR);
}

/* Runs frames [from, to) of [in] (both sides) through the Mode delay at
 * [p] and [sr], writing each side's output at the same frames. */
static void md_run_span(le_fx_state* fx, int sr, const float* p,
                        const float* in, float* out_l, float* out_r, int from,
                        int to) {
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = LE_FX_MODE_DELAY;
  for (int q = 0; q < LE_FX_PARAMS; ++q) params[0][q] = p[q];
  for (int i = from; i < to; ++i) {
    fx->clock = (uint32_t)i;
    float l = in[i];
    float r = in[i];
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, NULL);
    out_l[i] = l;
    if (out_r) out_r[i] = r;
  }
}

static void md_run(le_fx_state* fx, const float* p, const float* in,
                   float* out_l, float* out_r, int n) {
  md_run_span(fx, MD_SR, p, in, out_l, out_r, 0, n);
}

/* The stored setting of choice position [k] of [n]. */
static float md_choice(int k, int n) { return (float)k / (float)(n - 1); }

/* The reference's signal: a 100 ms 440 Hz burst fading out from frame 0,
 * and a click at 9000 (the reference renders the same). */
static float md_sig(int i) {
  float x = 0.0f;
  if (i < 4800) {
    x = 0.6f * sinf(0.0575958653f * (float)i) * (1.0f - (float)i / 4800.0f);
  }
  if (i == 9000) x += 0.8f;
  return x;
}

#include "test_engine_mode_delay_ref.inc"

/* At 48 kHz the kernel renders what the reference renders, on every
 * rack: the Guitar's DIGI, DIGI L/R, RES HI GRV and RESO LO at full
 * Feedback (its limiter holding the loop), the Drum's, the Dub's at its
 * defaults and with its sides apart at full Reso, and a time change's
 * crossfade. Within -90 dB on each side (the reference's own rounding). */
static void test_mode_delay_matches_the_port(void) {
  printf("test_mode_delay_matches_the_port\n");
  const le_fx_tempo t = md_tempo(120.0, MD_SR);
  const float c8 = md_choice(8, 20);
  const float cases[8][LE_FX_PARAMS] = {
      {c8, 0.5f, 0.3f, md_choice(0, 14)},
      {c8, 0.5f, 0.5f, md_choice(1, 14)},
      {c8, 0.5f, 0.3f, md_choice(11, 14)},
      {c8, 1.0f, 0.3f, md_choice(6, 14)},
      {md_choice(6, 20), 0.5f, 0.6f, md_choice(12, 14), 0.25f},
      {c8, 0.5f, 1.0f, md_choice(13, 14), 0.25f, 0.35f, 0.0f, 0.5f, 0.35f},
      {c8, 0.5f, 1.0f, md_choice(13, 14), 0.25f, 0.0f, 1.0f, 1.0f, 0.5f},
      {c8, 0.5f, 0.5f, md_choice(0, 14)},
  };
  const int n = 60000;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* yl = (float*)malloc(sizeof(float) * (size_t)n);
  float* yr = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) x[i] = md_sig(i);
  for (int c = 0; c < 8; ++c) {
    le_fx_state* fx = md_state(&t);
    if (c == 7) { /* 1/8D, then 1/4 from frame 30000 */
      float p[LE_FX_PARAMS];
      memcpy(p, cases[c], sizeof p);
      md_run_span(fx, MD_SR, p, x, yl, yr, 0, 30000);
      p[0] = md_choice(9, 20);
      md_run_span(fx, MD_SR, p, x, yl, yr, 30000, n);
    } else {
      md_run(fx, cases[c], x, yl, yr, n);
    }
    le_fx_state_free_buffers(fx);
    free(fx);
    for (int s = 0; s < 2; ++s) {
      const float* y = s ? yr : yl;
      double e = 0.0, ref = 0.0;
      for (int k = 0; k < 64; ++k) {
        const double want = (double)MD_REF[c][s][k];
        const double d = (double)y[500 + 937 * k] - want;
        e += d * d;
        ref += want * want;
      }
      const double db = 10.0 * log10(e / ref + 1e-30);
      printf("  case %d side %d: %.1f dB from the reference\n", c, s, db);
      CHECK(db < -90.0);
    }
  }
  free(x);
  free(yl);
  free(yr);
}

/* At 44.1, 48 and 96 kHz the echo comes back at the note value's frames
 * (1/8D at 120 BPM: the left output reads the right channel T frames back,
 * the right the left T - 1 back), finite, and at the input's level (a
 * 1 kHz burst through DIGI at Mix 50 %, Feedback 0: within 1 dB, and
 * within 0.3 dB of the 48 kHz echo). */
static void test_mode_delay_at_rates(void) {
  printf("test_mode_delay_at_rates\n");
  const int rates[3] = {44100, MD_SR, 96000};
  const float p[LE_FX_PARAMS] = {md_choice(8, 20), 0.0f, 0.5f,
                                 md_choice(0, 14)};
  double at48 = 0.0;
  for (int k = 0; k < 3; ++k) {
    const int sr = rates[k];
    const le_fx_tempo t = md_tempo(120.0, sr);
    const int frames = (int)((float)(sr / 2) * 0.5f * 1.5f); /* 1/8D */
    const int start = sr / 2;
    const int n = start + 2 * frames;
    float* x = (float*)calloc((size_t)n, sizeof(float));
    float* yl = (float*)malloc(sizeof(float) * (size_t)n);
    float* yr = (float*)malloc(sizeof(float) * (size_t)n);
    /* A click: when it comes back. */
    x[start] = 0.5f;
    le_fx_state* fx = md_state_at(&t, sr);
    md_run_span(fx, sr, p, x, yl, yr, 0, n);
    le_fx_state_free_buffers(fx);
    free(fx);
    int at_l = 0, at_r = 0;
    float pk_l = 0.0f, pk_r = 0.0f;
    for (int i = start + 1; i < n; ++i) {
      CHECK(isfinite(yl[i]) && isfinite(yr[i]));
      if (fabsf(yl[i]) > pk_l) pk_l = fabsf(yl[i]), at_l = i - start;
      if (fabsf(yr[i]) > pk_r) pk_r = fabsf(yr[i]), at_r = i - start;
    }
    /* A 1 kHz burst, 100 ms: how loud it comes back. */
    const int len = sr / 10;
    memset(x, 0, sizeof(float) * (size_t)n);
    for (int i = 0; i < len; ++i) {
      x[start + i] = 0.25f * (float)sin(2.0 * 3.14159265358979 * 1000.0 *
                                        (double)i / (double)sr);
    }
    fx = md_state_at(&t, sr);
    md_run_span(fx, sr, p, x, yl, yr, 0, n);
    le_fx_state_free_buffers(fx);
    free(fx);
    double e = 0.0;
    const int from = start + frames + len / 4, to = start + frames + 3 * len / 4;
    for (int i = from; i < to; ++i) e += (double)yl[i] * yl[i];
    const double db =
        10.0 * log10(e / (0.25 * 0.25 / 2.0 * (double)(to - from)) + 1e-30);
    if (sr == MD_SR) at48 = db;
    printf("  %d Hz: echo at %d / %d frames (want %d / %d), %.2f dB\n", sr,
           at_l, at_r, frames, frames - 1, db);
    CHECK(at_l == frames);
    CHECK(at_r == frames - 1);
    CHECK(fabs(db) < 1.0);
    if (sr != MD_SR) CHECK(fabs(db - at48) < 0.3);
    free(x);
    free(yl);
    free(yr);
  }
}

/* The time is the note value at the live tempo: 1/4 at 90 BPM is 32000
 * frames, and 2/4 at 60 BPM (96000, past the 1 s line) halves to 48000. */
static void test_mode_delay_follows_the_tempo(void) {
  printf("test_mode_delay_follows_the_tempo\n");
  const struct {
    double bpm;
    int note, frames;
  } cases[2] = {{90.0, 9, 32000}, {60.0, 12, 48000}};
  for (int c = 0; c < 2; ++c) {
    const le_fx_tempo t = md_tempo(cases[c].bpm, MD_SR);
    const float p[LE_FX_PARAMS] = {md_choice(cases[c].note, 20), 0.0f, 0.5f,
                                   md_choice(0, 14)};
    const int start = MD_SR / 2;
    const int n = start + cases[c].frames + 100;
    float* x = (float*)calloc((size_t)n, sizeof(float));
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    x[start] = 0.5f;
    le_fx_state* fx = md_state(&t);
    md_run(fx, p, x, y, NULL, n);
    le_fx_state_free_buffers(fx);
    free(fx);
    int at = 0;
    float pk = 0.0f;
    for (int i = start + 1; i < n; ++i) {
      if (fabsf(y[i]) > pk) pk = fabsf(y[i]), at = i - start;
    }
    printf("  %.0f BPM: echo at %d frames (want %d)\n", cases[c].bpm, at,
           cases[c].frames);
    CHECK(at == cases[c].frames);
    free(x);
    free(y);
  }
}

/* Where the loudest frame of the first echo of a click lies, at [p] and
 * [sr] on [t]. */
static int md_echo_at(const le_fx_tempo* t, int sr, const float* p) {
  const int start = sr / 2;
  const int n = start + sr + 100;
  float* x = (float*)calloc((size_t)n, sizeof(float));
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  x[start] = 0.5f;
  le_fx_state* fx = md_state_at(t, sr);
  md_run_span(fx, sr, p, x, y, NULL, 0, n);
  le_fx_state_free_buffers(fx);
  free(fx);
  int at = 0;
  float pk = 0.0f;
  for (int i = start + 1; i < n; ++i) {
    if (fabsf(y[i]) > pk) pk = fabsf(y[i]), at = i - start;
  }
  free(x);
  free(y);
  return at;
}

/* The setting that reads [ms] on the Mode delay's time. */
static float md_ms(double ms) { return (float)(log(ms) / log(1000.0)); }

/* Set in ms (SEG-218), the echo is that far away at every rate, whatever the
 * tempo and the note it keeps. */
static void test_mode_delay_by_time(void) {
  printf("test_mode_delay_by_time\n");
  static const int kRate[3] = {44100, 48000, 96000};
  static const double kMs[4] = {1.0, 33.0, 300.0, 1000.0};
  static const double kBpm[3] = {120.0, 47.0, 0.0};
  for (int r = 0; r < 3; ++r) {
    for (int m = 0; m < 4; ++m) {
      const int want = (int)floor(kMs[m] * kRate[r] / 1000.0 + 0.5);
      for (int b = 0; b < 3; ++b) {
        const le_fx_tempo t = md_tempo(kBpm[b], kRate[r]);
        const float p[LE_FX_PARAMS] = {md_choice(3 + 6 * b, 20), 0.0f, 0.5f,
                                       0, 0, 0, 0, 0, 0, 1.0f, md_ms(kMs[m])};
        const int at = md_echo_at(&t, kRate[r], p);
        if (at != want) {
          printf("  %d Hz, %.0f ms at %.0f BPM: %d frames (want %d)\n",
                 kRate[r], kMs[m], kBpm[b], at, want);
        }
        CHECK(at == want);
      }
    }
  }
}

/* In ms at a note's own length it is the note, in every mode; and a tempo
 * change while it plays moves nothing. */
static void test_mode_delay_time_equals_its_note(void) {
  printf("test_mode_delay_time_equals_its_note\n");
  const int n = MD_SR * 2;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* out[4];
  for (int k = 0; k < 4; ++k) out[k] = (float*)malloc(sizeof(float) * (size_t)n);
  for (int i = 0; i < n; ++i) x[i] = md_sig(i);
  for (int mode = 0; mode < 14; ++mode) {
    le_fx_tempo t = md_tempo(120.0, MD_SR);
    float p[LE_FX_PARAMS];
    le_fx_defaults(LE_FX_MODE_DELAY, p);
    p[3] = md_choice(mode, 14);
    p[2] = 0.5f;
    le_fx_state* fx = md_state(&t);
    md_run(fx, p, x, out[0], out[1], n);
    le_fx_state_free_buffers(fx);
    free(fx);
    p[9] = 1.0f; /* the time it starts at: 1/8D at 120 BPM */
    fx = md_state(&t);
    md_run_span(fx, MD_SR, p, x, out[2], out[3], 0, n / 2);
    t = md_tempo(73.0, MD_SR);
    md_run_span(fx, MD_SR, p, x, out[2], out[3], n / 2, n);
    le_fx_state_free_buffers(fx);
    free(fx);
    CHECK(memcmp(out[0], out[2], sizeof(float) * (size_t)n) == 0);
    CHECK(memcmp(out[1], out[3], sizeof(float) * (size_t)n) == 0);
  }
  for (int k = 0; k < 4; ++k) free(out[k]);
  free(x);
}

/* A reset or a ring clear after the first echo leaves nothing old to
 * hear: the echo stops at once and the second never comes (what the line
 * writes from silence, 1e-8 a frame, stays below -120 dBFS). */
static void test_mode_delay_clear_reads_nothing_old(void) {
  printf("test_mode_delay_clear_reads_nothing_old\n");
  const le_fx_tempo t = md_tempo(120.0, MD_SR);
  const int n = MD_SR;
  const int start = MD_SR / 2;
  const int period = MD_SR * 375 / 1000;
  const int at = start + period + MD_SR / 50; /* inside the first echo */
  float* x = (float*)calloc((size_t)(at + 1), sizeof(float));
  float* z = (float*)calloc((size_t)n, sizeof(float));
  float* y = (float*)malloc(sizeof(float) * (size_t)(n > at ? n : at));
  for (int i = 0; i < MD_SR / 20; ++i) {
    x[start + i] = 0.25f * (float)sin(2.0 * 3.14159265358979 * 250.0 *
                                      (double)i / (double)MD_SR);
  }
  const float p[LE_FX_PARAMS] = {md_choice(8, 20), 0.5f, 0.3f, 0.0f};
  for (int k = 0; k < 2; ++k) {
    le_fx_state* fx = md_state(&t);
    md_run(fx, p, x, y, NULL, at);
    float heard = 0.0f;
    for (int i = at - 2000; i < at; ++i) heard = fmaxf(heard, fabsf(y[i]));
    CHECK(heard > 0.01f); /* the echo was sounding */
    if (k == 0) {
      le_fx_entry_reset(fx, 0, LE_FX_MODE_DELAY);
    } else {
      le_fx_entry_clear_rings(fx, 0, MD_SR, LE_FX_MODE_DELAY);
    }
    md_run(fx, p, z, y, NULL, n);
    float peak = 0.0f;
    for (int i = 0; i < n; ++i) peak = fmaxf(peak, fabsf(y[i]));
    printf("  after the %s: peak %.2e\n", k == 0 ? "reset" : "clear",
           (double)peak);
    CHECK(peak < 1e-6f);
    le_fx_state_free_buffers(fx);
    free(fx);
  }
  free(x);
  free(z);
  free(y);
}

/* On the song's tempo, which a print would not keep: a lane holding one
 * that is heard is never printed. */
static void test_mode_delay_is_not_printed(void) {
  printf("test_mode_delay_is_not_printed\n");
  float p[LE_FX_PARAMS] = {0};
  le_fx_defaults(LE_FX_MODE_DELAY, p);
  CHECK(le_fx_type_free_running(LE_FX_MODE_DELAY));
  CHECK(le_fx_entry_free_running(LE_FX_MODE_DELAY, p, MD_SR));
  p[2] = 0.0f;
  CHECK(!le_fx_entry_free_running(LE_FX_MODE_DELAY, p, MD_SR));
}

/* A Mode delay's re-enable empties its line at once (an O(1) reset), so
 * it neither waits on the ring-clear spacing a stomp leaves nor sets it:
 * with the spacing running, it starts its ramp on the edge's own sample. */
static void test_mode_delay_reenable_skips_the_spacing(void) {
  printf("test_mode_delay_reenable_skips_the_spacing\n");
  const le_fx_tempo t = md_tempo(120.0, MD_SR);
  le_fx_state* fx = md_state(&t);
  static int32_t types[LE_FX_MAX];
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  static int32_t enabled[LE_FX_MAX];
  for (int s = 0; s < LE_FX_MAX; ++s) types[s] = LE_FX_NONE;
  types[0] = LE_FX_MODE_DELAY;
  const float p[LE_FX_PARAMS] = {md_choice(8, 20), 0.0f, 0.5f, 0.0f};
  for (int q = 0; q < LE_FX_PARAMS; ++q) params[0][q] = p[q];
  /* Bypassed long enough to have settled. */
  enabled[0] = 0;
  int i = 0;
  for (; i < 5 * MD_SR; ++i) {
    fx->clock = (uint32_t)i;
    float l = i >= 1000 && i < 1100 ? 0.5f : 0.0f;
    float r = l;
    fx_apply_chain(fx, MD_SR, MD_SR, &l, &r, 1, types, params, enabled);
  }
  CHECK(fx->enable_drain[0] == 0);
  fx->enable_clear_cooldown = 128; /* LE_FX_ENABLE_CLEAR_SPACING */
  enabled[0] = 1;
  fx->clock = (uint32_t)i;
  float l = 0.0f, r = 0.0f;
  fx_apply_chain(fx, MD_SR, MD_SR, &l, &r, 1, types, params, enabled);
  CHECK(fx->enable_target[0] == 1);
  CHECK(fx->enable_mix[0] > 0.0f);
  /* The spacing ran on by the one sample, not restarted. */
  CHECK(fx->enable_clear_cooldown == 127);
  le_fx_state_free_buffers(fx);
  free(fx);
}

static void run_mode_delay_tests(void) {
  test_mode_delay_is_not_printed();
  test_mode_delay_matches_the_port();
  test_mode_delay_at_rates();
  test_mode_delay_follows_the_tempo();
  test_mode_delay_by_time();
  test_mode_delay_time_equals_its_note();
  test_mode_delay_clear_reads_nothing_old();
  test_mode_delay_reenable_skips_the_spacing();
}
