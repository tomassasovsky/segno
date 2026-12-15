/* The Harmonizer (SEG-85). Its kernel renders the reference to the bit at
 * 48 kHz (test_engine_harmonizer_ref.inc), and the engine's slot renders
 * what the kernel does. The reference's detector hears the input
 * throughout, as ours does and the Looper X's does not, so the voices
 * follow the sung note. Included by test_engine_core.c after the pitch
 * tests, whose stimulus and runners it uses. */

#include "engine_fx_lx_harmonizer.h"
#include "engine_fx_lx_math.h"
#include "test_engine_harmonizer_ref.inc"

#define HARM_PRE 200   /* silent blocks before the reference's stimulus */
#define HARM_BLOCK 256 /* frames */
#define HARM_LEN PITCH_REF_LEN

static float harm_db(float db) { return le_lx_expf(db * 0.115129255f); }
static float harm_level(float v) {
  const float s = v * v;
  return (s + s) * v;
}

/* The Looper X's defaults, as the kernel takes them. */
static le_lx_harm_params harm_defaults(void) {
  const float level = harm_level(0.7943282f);
  const le_lx_harm_params p = {
      .mode = LE_LX_HARM_SCALE,
      .stereo = 1,
      .lead = level,
      .harmony = level,
      .low = 1.0f,
      .mid = 1.0f,
      .high = 1.0f,
      .low_hz = 410.0f,
      .mid_hz = 2100.0f,
      .high_hz = 10500.0f,
      .voice = {{1, 3, 1.0f, 0.5f, 0.5f, 0.0f}, {1, 5, 1.0f, 0.5f, 0.5f, 0.0f}},
  };
  return p;
}

/* HARM_REF row [row]'s settings from its block [block] on, over [p]. */
static void harm_ref_settings(int row, int block, le_lx_harm_params* p) {
  if (row == 1) { /* key C, a fourth and a sixth down */
    p->key = 3;
    p->harmony = harm_level(0.70794576f);
    p->voice[0].pitch = 9;
    p->voice[1].pitch = 11;
  } else if (row == 2) { /* one voice, an eighth late at 120 BPM */
    p->key = 3;
    p->harmony = harm_level(0.6786825f);
    p->voice[0].pitch = 5;
    p->voice[0].delay_ms = p->voice[1].delay_ms = 250.0f;
    p->voice[1].on = 0;
    p->voice[1].pitch = 3;
  } else if (row == 3) { /* Auto, on F minor */
    p->mode = LE_LX_HARM_AUTO;
    p->key = 3;
    p->chord = 25;
    p->harmony = harm_level(0.70794576f);
    p->voice[0].pitch = 1;
    p->voice[1].pitch = 2;
  } else if (row == 4) { /* everything off its default */
    *p = (le_lx_harm_params){
        .mode = LE_LX_HARM_SCALE,
        .key = 5,
        .scale = 4,
        .lead = harm_level(0.5f),
        .harmony = harm_level(0.9f),
        .low = harm_db(6.0f),
        .mid = harm_db(-4.5f),
        .high = harm_db(-9.0f),
        .low_hz = 200.0f,
        .mid_hz = 900.0f,
        .high_hz = 6000.0f,
        .voice = {{1, 0, harm_db(-6.0f), 0.8f, 0.2f, 23.0f},
                  {1, 12, harm_db(3.0f), 0.15f, 0.9f, 120.0f}},
    };
  } else if (row == 5 && block == 60) { /* moved while it plays */
    p->key = 7;
    p->scale = 1;
    p->harmony = harm_level(0.6f);
    p->low = harm_db(3.0f);
    p->high = harm_db(-6.0f);
    p->voice[0] = (le_lx_harm_voice_params){1, 7, 1.0f, 0.7f, 0.1f, 0.0f};
    p->voice[1] =
        (le_lx_harm_voice_params){1, 5, harm_db(-6.0f), 0.5f, 0.8f, 0.0f};
  } else if (row == 5 && block == 130) {
    p->mode = LE_LX_HARM_AUTO;
    p->chord = 9;
    p->low_hz = 300.0f;
    p->high_hz = 9000.0f;
    p->voice[0].pitch = 0;
    p->voice[0].delay_ms = 93.0f;
    p->voice[1].pitch = 4;
    p->voice[1].on = 0;
  } else if (row == 5 && block == 200) {
    p->chord = 17;
    p->stereo = 0;
    p->lead = harm_level(0.9f);
    p->voice[0].gender = 0.3f;
    p->voice[1].on = 1;
  }
}

static int harm_ref_moves(int row, int block) {
  return block == 0 || (row == 5 && (block == 60 || block == 130 ||
                                     block == 200));
}

/* FNV-1a over the bits of [x], -0 as 0. */
static uint64_t harm_hash(uint64_t h, float x) {
  x += 0.0f;
  uint32_t u;
  memcpy(&u, &x, sizeof u);
  for (int i = 0; i < 4; ++i) {
    h ^= (u >> (8 * i)) & 255u;
    h *= 1099511628211ull;
  }
  return h;
}

/* Two delay lines of a kernel at [sr], full of rubbish: the kernel never
 * reads what it has not written. */
static void harm_lines(int16_t* line[LE_LX_HARM_VOICES], int sr) {
  uint32_t s = 99u;
  for (int v = 0; v < LE_LX_HARM_VOICES; ++v) {
    const size_t n = (size_t)le_lx_harm_line_len((float)sr);
    line[v] = (int16_t*)malloc(n * sizeof(int16_t));
    for (size_t i = 0; i < n; ++i) {
      line[v][i] = (int16_t)(pitch_noise(&s) * 32000.0f);
    }
  }
}

/* Every reference row to the bit, both sides, every frame: the defaults,
 * the factory presets' kinds of setting (Scale, a delayed voice, Auto on a
 * chord), everything off its default, and settings moved while it plays. */
static void test_harmonizer_matches_the_reference(void) {
  printf("test_harmonizer_matches_the_reference\n");
  static le_lx_harm h;
  int16_t* line[LE_LX_HARM_VOICES];
  harm_lines(line, PITCH_SR);
  float* l = (float*)malloc(sizeof(float) * HARM_LEN);
  float* r = (float*)malloc(sizeof(float) * HARM_LEN);
  for (int row = 0; row < HARM_REF_ROWS; ++row) {
    le_lx_harm_params p = harm_defaults();
    le_lx_harm_prepare(&h, (float)PITCH_SR, &p, HARM_REF_SEED);
    harm_ref_settings(row, 0, &p);
    le_lx_harm_set(&h, &p);
    for (int i = 0; i < HARM_PRE * HARM_BLOCK; ++i) {
      float a = 0.0f, b = 0.0f;
      le_lx_harm_process(&h, line, &a, &b, 1);
    }
    pitch_ref_input(l, HARM_LEN, PITCH_SR);
    memcpy(r, l, sizeof(float) * HARM_LEN);
    for (int i = 0; i < HARM_LEN; i += HARM_BLOCK) {
      const int block = i / HARM_BLOCK;
      if (block > 0 && harm_ref_moves(row, block)) {
        harm_ref_settings(row, block, &p);
        le_lx_harm_set(&h, &p);
      }
      const int n = HARM_LEN - i < HARM_BLOCK ? HARM_LEN - i : HARM_BLOCK;
      le_lx_harm_process(&h, line, l + i, r + i, n);
    }
    int miss = 0;
    for (int k = 0; k < PITCH_REF_N; ++k) {
      const int at = PITCH_REF_FROM + k * PITCH_REF_STEP;
      miss += (k % 2 ? r : l)[at] != HARM_REF_OUT[row][k];
    }
    uint64_t hash = 14695981039346656037ull;
    for (int i = 0; i < HARM_LEN; ++i) {
      hash = harm_hash(harm_hash(hash, l[i]), r[i]);
    }
    printf("  row %d: %d of %d frames differ, every frame %s\n", row, miss,
           PITCH_REF_N, hash == HARM_REF_HASH[row] ? "equal" : "NOT equal");
    CHECK(miss == 0);
    CHECK(hash == HARM_REF_HASH[row]);
  }
  free(l);
  free(r);
  free(line[0]);
  free(line[1]);
}

/* ---- The engine's slot ---- */

/* A slot's rings start out full of rubbish, as a kind before it may leave
 * them. */
static le_fx_state* harm_state(int sr) {
  le_fx_state* fx = dyn_state(LE_FX_HARMONIZER, sr);
  for (int c = 0; c < 2; ++c) {
    CHECK(fx->delay[0][c] != NULL);
    memset(fx->delay[0][c], 0x35, sizeof(float) * (size_t)sr);
  }
  return fx;
}

static void harm_run(const float* p, int sr, const float* in, float* l,
                     float* r, int n) {
  le_fx_state* fx = harm_state(sr);
  uint32_t clock = 0;
  dyn_run(fx, LE_FX_HARMONIZER, p, sr, in, l, r, n, &clock);
  dyn_free(fx);
}

/* How many frames of the slot at [p] differ from the kernel's at [want]. */
static int harm_slot_misses(const float* p, const le_lx_harm_params* want) {
  const int n = PITCH_SR;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  harm_run(p, PITCH_SR, x, l, r, n);
  static le_lx_harm h;
  int16_t* line[LE_LX_HARM_VOICES];
  harm_lines(line, PITCH_SR);
  le_lx_harm_prepare(&h, (float)PITCH_SR, want, 1u); /* slot 0 of owner 0 */
  int miss = 0;
  for (int i = 0; i < n; ++i) {
    float a = x[i], b = x[i];
    le_lx_harm_process(&h, line, &a, &b, 1);
    miss += a != l[i] || b != r[i];
  }
  free(x);
  free(l);
  free(r);
  free(line[0]);
  free(line[1]);
  return miss;
}

/* The slot hands the kernel its settings: the defaults, a factory preset's
 * stored values in Scale and in Auto (which sings on A major), a delayed
 * voice, and every other control off its default. */
static void test_harmonizer_slot_runs_the_kernel(void) {
  printf("test_harmonizer_slot_runs_the_kernel\n");
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_HARMONIZER, p);
  le_lx_harm_params want = harm_defaults();
  /* At the top, where the decibels round alike however they are worked out. */
  p[15] = p[22] = 1.0f;
  want.voice[0].volume = want.voice[1].volume = harm_db(6.0f);
  int miss = harm_slot_misses(p, &want);
  printf("  defaults: %d frames differ\n", miss);
  CHECK(miss == 0);

  /* Scale Harm's key and intervals, as stored. */
  p[1] = 0.272727281f;
  p[5] = 0.707945764f;
  p[13] = p[14] = 0.692307711f;
  p[20] = p[21] = 0.846153855f;
  want.key = 3;
  want.harmony = harm_level(0.707945764f);
  want.voice[0].pitch = 9;
  want.voice[1].pitch = 11;
  miss = harm_slot_misses(p, &want);
  printf("  scale: %d frames differ\n", miss);
  CHECK(miss == 0);

  /* Auto reads the same stored pitch on its own list of seven. */
  p[0] = 0.0f;
  p[13] = p[14] = 0.166666672f;
  p[20] = p[21] = 0.333333343f;
  want.mode = LE_LX_HARM_AUTO;
  want.chord = 0;
  want.voice[0].pitch = 1;
  want.voice[1].pitch = 2;
  miss = harm_slot_misses(p, &want);
  printf("  auto: %d frames differ\n", miss);
  CHECK(miss == 0);

  /* Delayed Harmonies: an eighth, 250 ms at the 120 BPM of no tempo. */
  p[0] = 1.0f;
  p[13] = p[14] = 0.384615391f;
  p[18] = p[25] = 0.590909064f;
  p[19] = 0.0f;
  p[20] = p[21] = 0.230769232f;
  want.mode = LE_LX_HARM_SCALE;
  want.voice[0].pitch = 5;
  want.voice[0].delay_ms = want.voice[1].delay_ms = 250.0f;
  want.voice[1].on = 0;
  want.voice[1].pitch = 3;
  miss = harm_slot_misses(p, &want);
  printf("  delayed: %d frames differ\n", miss);
  CHECK(miss == 0);

  p[2] = 0.5f; /* dorian */
  p[3] = 0.0f;
  p[4] = 0.5f;
  p[6] = 0.75f;
  p[7] = 0.25f;
  p[8] = 0.25f;
  p[9] = 0.75f;
  p[10] = 0.0f;
  p[11] = 0.25f;
  p[15] = 0.0f;
  p[16] = 0.75f;
  p[17] = 0.25f;
  p[19] = 1.0f;
  p[22] = 1.0f;
  p[23] = 0.25f;
  p[24] = 1.0f;
  want.scale = 4;
  want.stereo = 0;
  want.lead = harm_level(0.5f);
  want.low = harm_db(6.0f);
  want.low_hz = 215.0f;
  want.mid = harm_db(-6.0f);
  want.mid_hz = 3050.0f;
  want.high = harm_db(-12.0f);
  want.high_hz = 5750.0f;
  want.voice[0].volume = harm_db(-60.0f);
  want.voice[0].gender = 0.75f;
  want.voice[0].pan = 0.25f;
  want.voice[1].on = 1;
  want.voice[1].volume = harm_db(6.0f);
  want.voice[1].gender = 0.25f;
  want.voice[1].pan = 1.0f;
  miss = harm_slot_misses(p, &want);
  printf("  all moved: %d frames differ\n", miss);
  CHECK(miss == 0);
}

/* ---- What it sings ---- */

/* [x]'s level at [hz], over [n] frames under a Hann window, dB. */
static double harm_tone_at(const float* x, int n, double hz, int sr) {
  double re = 0.0, im = 0.0;
  for (int i = 0; i < n; ++i) {
    const double w = 0.5 - 0.5 * cos(2.0 * M_PI * i / n);
    re += w * x[i] * cos(2.0 * M_PI * hz * i / sr);
    im += w * x[i] * sin(2.0 * M_PI * hz * i / sr);
  }
  return 20.0 * log10(4.0 * sqrt(re * re + im * im) / n + 1e-12);
}

/* [x]'s level at its loudest within 20 cents of [hz], dB. */
static double harm_tone_db(const float* x, int n, double hz, int sr) {
  double top = -240.0;
  for (int c = -20; c <= 20; c += 4) {
    top = fmax(top, harm_tone_at(x, n, hz * pow(2.0, c / 1200.0), sr));
  }
  return top;
}

/* Steady notes, 1.5 s each, sung one after another in A major: the voices
 * sing the third and the fifth the key has above each, and go on doing so
 * however long the effect has run. On B and F# the third is a minor one. */
static void test_harmonizer_follows_the_sung_note(void) {
  printf("test_harmonizer_follows_the_sung_note\n");
  static const struct {
    double hz;
    int third, not_third;
  } kNotes[] = {
      {110.0, 4, 3},  {220.0, 4, 3},         {246.941650628, 3, 4},
      {440.0, 4, 3},  {184.997211356, 3, 4}, {146.832383959, 4, 3},
      {220.0, 4, 3},
  };
  const int notes = (int)(sizeof kNotes / sizeof kNotes[0]);
  const int rates[3] = {44100, 48000, 96000};
  for (int ri = 0; ri < 3; ++ri) {
    const int sr = rates[ri], each = sr + sr / 2, n = notes * each;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    double phase = 0.0;
    for (int i = 0; i < n; ++i) {
      phase += kNotes[i / each].hz / sr;
      double v = 0.0;
      for (int k = 1; k <= 6; ++k) v += sin(2.0 * M_PI * k * phase) / k;
      x[i] = (float)(0.2 * v);
    }
    float p[LE_FX_PARAMS];
    le_fx_defaults(LE_FX_HARMONIZER, p);
    p[3] = 0.0f; /* the sides as one, without the random delays */
    p[4] = 0.0f; /* the voices alone */
    harm_run(p, sr, x, y, NULL, n);
    for (int k = 0; k < notes; ++k) {
      const float* tail = y + (k + 1) * each - sr / 2;
      double at[8];
      for (int s = 0; s < 8; ++s) {
        at[s] = harm_tone_db(tail, sr / 2, kNotes[k].hz * pow(2.0, s / 12.0), sr);
      }
      const double third = at[kNotes[k].third], fifth = at[7];
      printf("  %d Hz, sung %.0f Hz: third %.1f dB, fifth %.1f dB, "
             "other third %.1f, itself %.1f\n",
             sr, kNotes[k].hz, third, fifth, at[kNotes[k].not_third], at[0]);
      CHECK(third > -30.0);
      CHECK(fifth > -30.0);
      CHECK(third > at[kNotes[k].not_third] + 12.0);
      CHECK(third > at[0] + 12.0);
      CHECK(fifth > at[6] + 12.0);
    }
    free(x);
    free(y);
  }
}

/* The loudest frame of [y] from [from] on. */
static int harm_crest(const float* y, int from, int n) {
  int at = from;
  for (int i = from; i < n; ++i) {
    if (fabsf(y[i]) > fabsf(y[at])) at = i;
  }
  return at;
}

/* With no Voice Delay the lead is as late as the kind reports. With one the
 * lead is on time, and the voice comes in that long after it at the song's
 * tempo, also when the tempo moves. */
static void test_harmonizer_delay_follows_the_tempo(void) {
  printf("test_harmonizer_delay_follows_the_tempo\n");
  const int n = PITCH_SR;
  float* x = (float*)calloc((size_t)n, sizeof(float));
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  x[1000] = 0.5f;
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_HARMONIZER, p);
  p[5] = 0.0f; /* the lead alone */
  harm_run(p, PITCH_SR, x, y, NULL, n);
  const int late = le_fx_added_latency(NULL, 0, LE_FX_HARMONIZER, PITCH_SR);
  CHECK(late == 815);
  CHECK(harm_crest(y, 0, n) == 1000 + late);
  p[18] = 13.0f / 22.0f;
  harm_run(p, PITCH_SR, x, y, NULL, n);
  CHECK(harm_crest(y, 0, n) == 1000);

  /* A voice in unison is the input again: an eighth late. */
  p[0] = 0.0f;
  p[3] = p[4] = 0.0f;
  p[5] = 0.7943282f;
  p[14] = 0.5f;
  p[19] = 0.0f;
  static const double kTempo[3] = {120.0, 90.0, 133.0};
  le_fx_tempo tempo;
  memset(&tempo, 0, sizeof tempo);
  le_fx_state* fx = harm_state(PITCH_SR);
  fx->tempo = &tempo;
  uint32_t clock = 0;
  int base = 0;
  for (int k = 0; k < 3; ++k) {
    tempo.qpf = (float)(kTempo[k] / 60.0 / PITCH_SR);
    /* Let the delay move to the tempo, then time a click. */
    memset(y, 0, sizeof(float) * (size_t)n);
    float* quiet = (float*)calloc((size_t)n, sizeof(float));
    dyn_run(fx, LE_FX_HARMONIZER, p, PITCH_SR, quiet, y, NULL, n, &clock);
    dyn_run(fx, LE_FX_HARMONIZER, p, PITCH_SR, x, y, NULL, n, &clock);
    free(quiet);
    const int ms = (int)(30000.0 / kTempo[k]);
    const int got = harm_crest(y, 0, n) - 1000;
    printf("  %.0f BPM: %d ms, %d frames\n", kTempo[k], ms, got);
    if (k == 0) base = got - ms * 48;
    CHECK(got - ms * 48 == base);
    CHECK(abs(base) < 480); /* what the voices' own path adds */
  }
  fx->tempo = NULL;
  dyn_free(fx);
  free(x);
  free(y);
}

/* ---- Rates, switching and sleep ---- */

/* At every rate it is finite and as loud as at 48 kHz, also with every
 * frequency and delay at its top; at a rate it cannot hold it passes its
 * input and reports no latency. */
static void test_harmonizer_runs_at_every_rate(void) {
  printf("test_harmonizer_runs_at_every_rate\n");
  const int rates[7] = {48000, 44100, 88200, 96000, 192000, 32000, 16000};
  double at48 = 0.0;
  for (int k = 0; k < 7; ++k) {
    const int sr = rates[k], n = 2 * sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    pitch_ref_input(x, n, sr);
    for (int full = 0; full < 2; ++full) {
      float p[LE_FX_PARAMS];
      le_fx_defaults(LE_FX_HARMONIZER, p);
      if (full) {
        p[6] = p[7] = p[8] = p[9] = p[10] = p[11] = 1.0f;
        p[18] = p[25] = 1.0f;
      }
      harm_run(p, sr, x, y, NULL, n);
      double a = 0.0;
      int finite = 1;
      for (int i = sr / 2; i < n; ++i) {
        finite &= isfinite(y[i]) && fabsf(y[i]) < 20.0f;
        a += (double)y[i] * y[i];
      }
      CHECK(finite);
      const double db = 10.0 * log10(a / (double)(n - sr / 2) + 1e-30);
      printf("  %d Hz%s: %.2f dB\n", sr, full ? ", all up" : "", db);
      if (k == 0 && !full) at48 = db;
      if (!full) CHECK(fabs(db - at48) < 1.5);
    }
    free(x);
    free(y);
  }
  CHECK(le_fx_added_latency(NULL, 0, LE_FX_HARMONIZER, 384000) == 0);
}

/* Switched on, the slot passes the dry input while the lead's delay fills,
 * then crossfades: no gap. It starts afresh. */
static void test_harmonizer_switches_on_without_a_gap(void) {
  printf("test_harmonizer_switches_on_without_a_gap\n");
  const int rates[3] = {44100, 48000, 96000};
  for (int ri = 0; ri < 3; ++ri) {
    const int sr = rates[ri], n = sr, off = sr / 2, on = off + sr / 10;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    float* z = (float*)malloc(sizeof(float) * (size_t)n);
    pitch_ref_input(x, n, sr);
    float p[LE_FX_PARAMS];
    le_fx_defaults(LE_FX_HARMONIZER, p);
    le_fx_state* fx = harm_state(sr);
    pitch_run_off_on(fx, LE_FX_HARMONIZER, p, sr, x, y, n, off, on);
    dyn_free(fx);
    const int lat = le_fx_added_latency(NULL, 0, LE_FX_HARMONIZER, sr);
    int run = 0, longest = 0;
    for (int i = on; i < on + lat + 4 * pitch_fade_frames(sr); ++i) {
      run = fabsf(y[i]) < 1e-3f ? run + 1 : 0;
      if (run > longest) longest = run;
    }
    printf("  %d Hz: latency %d, longest quiet stretch %d\n", sr, lat, longest);
    CHECK(longest < sr / 4000);
    harm_run(p, sr, x + on, z, NULL, n - on);
    int miss = 0;
    for (int i = on + lat + pitch_fade_frames(sr); i < n; ++i) {
      miss += y[i] != z[i - on];
    }
    CHECK(miss == 0);
    free(x);
    free(y);
    free(z);
  }
}

/* Its grains and random delays run on from lap to lap and through silence:
 * a lane holding one is never printed, and its chain never sleeps. */
static void test_harmonizer_keeps_running(void) {
  printf("test_harmonizer_keeps_running\n");
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_HARMONIZER, p);
  CHECK(le_fx_entry_free_running(LE_FX_HARMONIZER, p, PITCH_SR));
  p[2] = 0.0f;
  CHECK(le_fx_entry_free_running(LE_FX_HARMONIZER, p, PITCH_SR));
  le_fx_state* fx = harm_state(PITCH_SR);
  const int32_t chain[2] = {LE_FX_DRIVE, LE_FX_HARMONIZER};
  CHECK(le_fx_chain_quiet_frames(fx, 2, chain, NULL, PITCH_SR, PITCH_SR) == -1);
  const int32_t on[2] = {1, 0};
  CHECK(le_fx_chain_quiet_frames(fx, 2, chain, on, PITCH_SR, PITCH_SR) > 0);
  dyn_free(fx);
}

static void run_harmonizer_tests(void) {
  test_harmonizer_matches_the_reference();
  test_harmonizer_slot_runs_the_kernel();
  test_harmonizer_follows_the_sung_note();
  test_harmonizer_delay_follows_the_tempo();
  test_harmonizer_runs_at_every_rate();
  test_harmonizer_switches_on_without_a_gap();
  test_harmonizer_keeps_running();
}
