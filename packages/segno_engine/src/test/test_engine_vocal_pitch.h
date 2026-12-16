/* The Vocal Pitch Shift (SEG-208) against reference renders generated at
 * 48 kHz (test_engine_vocal_pitch_ref.inc). Included by test_engine_core.c,
 * after test_engine_pitch.h, whose input and helpers it uses; that file's
 * tests of every pitch kind cover this one too. */
#ifndef TEST_ENGINE_VOCAL_PITCH_H
#define TEST_ENGINE_VOCAL_PITCH_H

#include "test_engine_vocal_pitch_ref.inc"

/* Each setting renders what the reference renders, to the bit, on both
 * sides, with the sides different: an octave up, +7 semitones at half mix,
 * -4.9, an octave down and unison. So does the last row, whose settings move
 * while it plays, once in the middle of a change of direction, and whose
 * input falls silent for a while. */
static void test_vocal_pitch_matches_the_reference(void) {
  printf("test_vocal_pitch_matches_the_reference\n");
  float d[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_VOCAL_PITCH, d);
  CHECK(d[0] == 0.5f && d[1] == 1.0f); /* unison, all wet */
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* right = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_sides_input(x, right, n);
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  const int32_t types[1] = {LE_FX_VOCAL_PITCH};
  for (int m = 0; m < 6; ++m) {
    const int moves = m == 5;
    params[0][0] = moves ? VOCAL_REF_MOVES[0].shift : VOCAL_REF[m][0];
    params[0][1] = moves ? VOCAL_REF_MOVES[0].mix : VOCAL_REF[m][1];
    le_fx_state* fx = dyn_state(LE_FX_VOCAL_PITCH, PITCH_SR);
    fx->clocked = 1;
    int next = 1;
    for (int i = 0; i < n; ++i) {
      if (moves && next < 4 && i == VOCAL_REF_MOVES[next].at) {
        params[0][0] = VOCAL_REF_MOVES[next].shift;
        params[0][1] = VOCAL_REF_MOVES[next].mix;
        ++next;
      }
      const int silent = moves && i >= 36000 && i < 42000;
      float l = silent ? 0.0f : x[i];
      float r = silent ? 0.0f : right[i];
      fx->clock = (uint32_t)i;
      fx_apply_chain(fx, PITCH_SR, PITCH_SR, &l, &r, 1, types, params, NULL);
      /* The stored frames are the left's and the right's in turn. */
      y[i] = ((i - PITCH_REF_FROM) / PITCH_REF_STEP) % 2 == 0 ? l : r;
    }
    dyn_free(fx);
    double db;
    const int miss = pitch_ref_misses(y, VOCAL_REF_OUT[m], &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
  }
  free(x);
  free(right);
  free(y);
}

/* The energy of [x] at [hz]. */
static double vocal_level_at(const float* x, int n, int sr, double hz) {
  double c = 0.0, s = 0.0;
  for (int i = 0; i < n; ++i) {
    const double w = 0.5 - 0.5 * cos(2.0 * M_PI * i / n);
    c += w * x[i] * cos(2.0 * M_PI * hz * i / sr);
    s += w * x[i] * sin(2.0 * M_PI * hz * i / sr);
  }
  return 10.0 * log10(4.0 * 4.0 * (c * c + s * s) / ((double)n * n) + 1e-30);
}

/* A 220 Hz tone comes out at the shifted pitch, at its own level (within
 * 1 dB), at every rate. */
static void test_vocal_pitch_shifts_a_tone_at_every_rate(void) {
  printf("test_vocal_pitch_shifts_a_tone_at_every_rate\n");
  static const int rates[4] = {44100, 48000, 96000, 192000};
  static const int semitones[4] = {-12, -5, 7, 12};
  for (int k = 0; k < 4; ++k) {
    const int sr = rates[k], n = 2 * sr;
    float* x = (float*)malloc(sizeof(float) * (size_t)n);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    for (int i = 0; i < n; ++i) {
      x[i] = 0.5f * (float)sin(2.0 * M_PI * 220.0 * i / sr);
    }
    const double in = 20.0 * log10(0.5);
    for (int s = 0; s < 4; ++s) {
      float p[LE_FX_PARAMS] = {0.0f};
      p[0] = (float)((semitones[s] + 12) / 24.0);
      p[1] = 1.0f;
      pitch_run(LE_FX_VOCAL_PITCH, p, sr, x, y, NULL, n);
      const double hz = 220.0 * pow(2.0, semitones[s] / 12.0);
      const double out = vocal_level_at(y + sr, sr, sr, hz);
      printf("  %d Hz, %+d: %.2f dB\n", sr, semitones[s], out - in);
      CHECK(fabs(out - in) < 1.0);
    }
    free(x);
    free(y);
  }
}

/* A crossing so small that the product of its two sides is a denormal is no
 * crossing, whatever mode the FPU is in: the period stays. */
static void test_vocal_pitch_flushes_the_tracker(void) {
  printf("test_vocal_pitch_flushes_the_tracker\n");
  const float before[2] = {-1e-10f, -1e-25f}; /* counted, flushed */
  for (int c = 0; c < 2; ++c) {
    le_lx_vocal_pitch* k =
        (le_lx_vocal_pitch*)calloc(1, sizeof(le_lx_vocal_pitch));
    le_lx_vocal_pitch_prepare(k, 48000.0f, 0.75f, 1.0f);
    /* The tracker's input is 1e-8 in silence: from just under it, the band
     * rises through zero by about 1e-17. */
    k->low = 0.0f;
    k->slow = c == 0 ? -1e-6f : nextafterf(1e-8f, 0.0f);
    k->band = before[c];
    k->since = k->shortest + 100.0f;
    const float period = k->period;
    float l = 0.0f, r = 0.0f;
    le_lx_vocal_pitch_process(k, &l, &r);
    CHECK(k->band > 0.0f);
    CHECK((k->period == period) == (c == 1));
    free(k);
  }
}

/* A shift that comes back through unison before its turn is over moves the
 * heads off the end of the line: what they read stays in it, so the output
 * stays within the input's range. */
static void test_vocal_pitch_turned_back_stays_in_range(void) {
  printf("test_vocal_pitch_turned_back_stays_in_range\n");
  static le_lx_vocal_pitch k;
  static const int rates[3] = {44100, 48000, 192000};
  for (int t = 0; t < 3; ++t) {
    const int sr = rates[t];
    for (int up = 0; up < 2; ++up) {
      const float from = up ? 1.0f : 0.0f, to = up ? 0.0f : 1.0f;
      le_lx_vocal_pitch_prepare(&k, (float)sr, from, 1.0f);
      float peak = 0.0f;
      int left = 0;
      /* Across unison every 25 to 50 ms, in steps of 1 ms. */
      int move = sr / 10, at = 0;
      for (int i = 0; i < 4 * sr; ++i) {
        if (i == move) {
          ++at;
          le_lx_vocal_pitch_set(&k, at % 2 ? to : from, 1.0f);
          move += sr / 40 + (at % 26) * (sr / 1000);
        }
        float l = 0.5f * (float)sin(2.0 * M_PI * 220.0 * i / sr);
        float r = -l;
        le_lx_vocal_pitch_process(&k, &l, &r);
        if (!(fabsf(l) <= peak)) peak = fabsf(l);
        if (!(fabsf(r) <= peak)) peak = fabsf(r);
        left += k.head < 0.0f || k.head > (float)k.last;
      }
      printf("  %d Hz, %s first: peak %.3f, %d frames off the line\n", sr,
             up ? "up" : "down", peak, left);
      CHECK(left > 0);
      CHECK(peak < 1.0f);
    }
  }
}

/* Turned back below unison, the head can end its turn just past the end of
 * the line, with no window left to splice over. The crossover's gain would
 * reach hundreds for a frame (159 at 44.1 kHz and 237 at 48 here, from 0.5),
 * and with the head on the end exactly it would divide by zero. */
static void test_vocal_pitch_splices_past_the_end_in_range(void) {
  printf("test_vocal_pitch_splices_past_the_end_in_range\n");
  static le_lx_vocal_pitch k;
  static const struct {
    int sr, up, down;
    float back;
  } turns[3] = {{44100, 5733, 968, 0.233102024f},
                {48000, 6192, 1056, 0.231316015f},
                {96000, 12384, 2112, 0.222120002f}};
  for (int t = 0; t < 3; ++t) {
    const int sr = turns[t].sr, down = turns[t].up + turns[t].down;
    uint32_t seed = 1;
    float peak = 0.0f;
    int past = 0;
    le_lx_vocal_pitch_prepare(&k, (float)sr, 0.0767f, 1.0f);
    for (int i = 0; i < down + sr / 10; ++i) {
      if (i == turns[t].up) le_lx_vocal_pitch_set(&k, 0.8533f, 1.0f);
      if (i == down) le_lx_vocal_pitch_set(&k, turns[t].back, 1.0f);
      /* A triangle and noise: the two heads read different values. */
      seed = seed * 1664525u + 1013904223u;
      const float phase = (float)(i * 220 % sr) / (float)sr;
      float l = 0.35f * (fabsf(phase - 0.5f) * 4.0f - 1.0f) +
                0.15f * ((float)(seed >> 16) / 32768.0f - 1.0f);
      float r = -l;
      le_lx_vocal_pitch_process(&k, &l, &r);
      if (!(fabsf(l) <= peak)) peak = fabsf(l);
      if (!(fabsf(r) <= peak)) peak = fabsf(r);
      past += i > turns[t].up && !k.up && k.blend_step < 0.0f;
    }
    printf("  %d Hz: peak %.3f, %d splices past the end\n", sr, peak, past);
    CHECK(past > 0);
    CHECK(peak < 1.0f);
  }
  /* The head on the end exactly. */
  le_lx_vocal_pitch_prepare(&k, 48000.0f, 0.25f, 1.0f);
  k.frame = 1; /* no new block: the settings below hold */
  k.up = 0;
  k.rate = -0.25f;
  k.head = (float)(k.last - 1) - 0.25f;
  for (int i = 0; i < 8; ++i) {
    float l = 0.5f, r = -0.5f;
    le_lx_vocal_pitch_process(&k, &l, &r);
    CHECK(fabsf(l) <= 1.0f && fabsf(r) <= 1.0f);
    CHECK(isfinite(k.blend) && isfinite(k.blend_step));
    if (i == 0) CHECK(k.head == (float)(k.last - 1) && k.blend_step < 0.0f);
  }
}

static void run_vocal_pitch_tests(void) {
  test_vocal_pitch_matches_the_reference();
  test_vocal_pitch_shifts_a_tone_at_every_rate();
  test_vocal_pitch_flushes_the_tracker();
  test_vocal_pitch_turned_back_stays_in_range();
  test_vocal_pitch_splices_past_the_end_in_range();
}

#endif
