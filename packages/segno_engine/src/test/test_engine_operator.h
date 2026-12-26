/* SEG-109: the Operator device. Its own module first (operator_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_drift.h (drift_run, the ins_*
 * helpers); SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these with the instrument
 * tests. */

#include "operator_voice.h"

/* Slot k's Operator instance in engine e. */
static le_operator* eng_op(le_engine* e, int32_t k) {
  return (le_operator*)le_instruments_device(e, LE_INST_DEVICE_OPERATOR, k);
}

#define OPR_SR 48000

static le_operator g_opr;

static void opr_init(le_operator* d) {
  CHECK(le_operator_init(d, OPR_SR) == 0);
  le_operator_set_voice_limit(d, LE_OPERATOR_VOICE_SLOTS);
}

/* Sets one parameter, the others as they are. */
static void opr_set(le_operator* d, int32_t p, float v) {
  static float vals[LE_OPERATOR_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_operator_set_values(d, vals);
}

static void opr_op(le_operator* d, int32_t op, int32_t field, float v) {
  opr_set(d, LE_OPERATOR_OP(op, field), v);
}

/* A reference patch: operator A alone, a sine at 0 dB held at full level,
 * filter off, Tone open, no antialiasing. */
static void opr_reference(le_operator* d) {
  opr_init(d);
  opr_set(d, LE_OPERATOR_TONE, 1.0f);
  opr_set(d, LE_OPERATOR_ANTIALIAS, 0.0f);
  opr_set(d, LE_OPERATOR_RETRIGGER_MODE, 0.0f);
}

static float opr_peak(const float* x, int32_t n) {
  float p = 0.0f;
  for (int32_t i = 0; i < n; ++i) p = fabsf(x[i]) > p ? fabsf(x[i]) : p;
  return p;
}

static int opr_finite(const float* x, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    if (!isfinite(x[i])) return 0;
  }
  return 1;
}

/* The magnitude of x's component at `hz` (a single-bin DFT, Hann
 * windowed), as a sine's amplitude. */
static double opr_component(const float* x, int32_t n, double hz) {
  double re = 0.0, im = 0.0, wsum = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    const double w = 0.5 - 0.5 * cos(2.0 * M_PI * i / (n - 1));
    re += w * x[i] * cos(2.0 * M_PI * hz * i / OPR_SR);
    im += w * x[i] * sin(2.0 * M_PI * hz * i / OPR_SR);
    wsum += w;
  }
  return 2.0 * sqrt(re * re + im * im) / wsum;
}

static double opr_note_hz(int32_t note) { return 440.0 * pow(2.0, (note - 69) / 12.0); }

/* One sine carrier at 0 dB with the global volume at 0 dB peaks at 1.0 on
 * each channel at centre pan; both volumes are linear gains. */
static void test_operator_sine_level(void) {
  printf("test_operator_sine_level\n");
  enum { N = 9600 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 1.0f) < 0.01f);
  CHECK(memcmp(l, r, sizeof(l)) == 0);
  CHECK(fabs(opr_component(l + N / 2, N / 2, opr_note_hz(60)) - 1.0) < 0.02);
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOLUME, 0.5f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_VOLUME, 0.5f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.25f) < 0.005f);
}

/* Every waveform and every algorithm, all four operators on, renders
 * finite, audible and bounded, antialiased or not. */
/* The arithmetic: a sine's first sample is one increment in
 * (sin(2 pi f / fs) at Phase 0), and a modulator reaches its carrier a
 * sample late, so a two-operator stack's first sample is the carrier
 * alone. */
static void test_operator_kernel_order(void) {
  printf("test_operator_kernel_order\n");
  static float l[64], r[64];
  opr_reference(&g_opr);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  const double f = opr_note_hz(60);
  CHECK(fabs(l[0] - sin(2.0 * 3.141592653589793 * f / OPR_SR)) < 2e-6);
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_ALGORITHM, 0.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_VOLUME, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  CHECK(fabs(l[0] - sin(2.0 * 3.141592653589793 * f / OPR_SR)) < 2e-6);
  CHECK(fabs(l[1] - sin(2.0 * 3.141592653589793 * 2.0 * f / OPR_SR)) > 1e-3);
}

/* The wave tables come from the transform whose roundings Live's renders
 * fix: a C3 sine's first four samples are Live's to the bit (round 1
 * wave-00). */
static void test_operator_sine_table_rounding(void) {
  printf("test_operator_sine_table_rounding\n");
  static float l[64], r[64];
  static const float want[4] = {0x1.188916p-6f, 0x1.187e84p-5f, 0x1.a4a36ep-5f, 0x1.185464p-4f};
  opr_reference(&g_opr);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  CHECK(memcmp(l, want, sizeof(want)) == 0);
}

/* An LFO at full amount takes the increment's factor below 0, and the
 * phase runs backwards: a Saw Up LFO starts at -1, so a C3 sine's first
 * samples are Live's falling ones (round 12 lfo-zero-a100). */
static void test_operator_lfo_reverses_phase(void) {
  printf("test_operator_lfo_reverses_phase\n");
  static float l[64], r[64];
  static const float want[4] = {-0x1.1887b2p-6f, -0x1.187ac2p-5f, -0x1.a49aa8p-5f, -0x1.184bfcp-4f};
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_LFO_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_TYPE, 3.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_RATE, 105.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_AMOUNT, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_DEST_AMOUNT, 0.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  CHECK(memcmp(l, want, sizeof(want)) == 0);
}

/* The LFO's destination B takes the LFO's output from a tick's sample and
 * the output gain ramps from the sample after: a C4 with an audio-rate LFO
 * on Volume at 50 % holds its gain through sample 16 and ramps after, to
 * Live's samples (round 12 cr-vol). */
static void test_operator_lfo_volume_tick(void) {
  printf("test_operator_lfo_volume_tick\n");
  static float l[64], r[64];
  static const float want[4] = {0x1.a206c8p-2f, 0x1.b93c18p-2f, 0x1.d49ea8p-2f, 0x1.efe8a8p-2f};
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_LFO_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_RANGE, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_RATE, 85.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_AMOUNT, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_DEST, 20.0f); /* Volume */
  opr_set(&g_opr, LE_OPERATOR_LFO_DEST_AMOUNT, 50.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  CHECK(memcmp(l + 15, want, sizeof(want)) == 0);
}

/* Antialias: a band-limited copy of Saw D at C6, played at twice the rate
 * and decimated through the fused allpasses, gives Live's samples to the
 * bit (round 1 aa-saw). */
static void test_operator_antialias_saw(void) {
  printf("test_operator_antialias_saw\n");
  static float l[64], r[64];
  static const float want[8] = {0x1.7f7d2p-6f,   0x1.d5ec5ep-2f, 0x1.270766p+0f, 0x1.aa92f8p-1f,
                                0x1.b7b87p-1f,   0x1.a7dfccp-1f, 0x1.7b760ep-1f, 0x1.7fc2c4p-1f};
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, 1.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 10.0f); /* Saw D */
  CHECK(le_operator_note_on(&g_opr, 1, 84, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  CHECK(memcmp(l, want, sizeof(want)) == 0);
}

/* Once every carrier has begun its last 1 ms fade, the modulators fade
 * with it: a C6 carrier modulated by B at full level ends with Live's
 * samples (round 4 noaa-fm-b1-c6, its fade from sample 145714). */
static void test_operator_modulators_fade_with_carriers(void) {
  printf("test_operator_modulators_fade_with_carriers\n");
  enum { ON = 144000, N = 145720 };
  static float l[N], r[N];
  static const float want[6] = {-0x1.2dc4fep-11f, -0x1.dd8ad2p-12f, -0x1.5bfeb8p-12f,
                                -0x1.b31136p-13f, -0x1.6327bp-14f,  0x1.1e815ep-15f};
  opr_reference(&g_opr);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 84, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, ON);
  le_operator_note_off(&g_opr, 1);
  le_operator_render(&g_opr, l + ON, r + ON, N - ON);
  CHECK(memcmp(l + 145714, want, sizeof(want)) == 0);
}

static void test_operator_every_wave_and_algorithm(void) {
  printf("test_operator_every_wave_and_algorithm\n");
  enum { N = 4800 };
  static float l[N], r[N];
  for (int32_t aa = 0; aa < 2; ++aa) {
    for (int32_t w = 0; w < 23; ++w) {
      opr_reference(&g_opr);
      opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, (float)aa);
      opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, (float)w);
      CHECK(le_operator_note_on(&g_opr, 1, 84, 127, 0) == 0);
      le_operator_render(&g_opr, l, r, N);
      CHECK(opr_finite(l, N));
      CHECK(opr_peak(l, N) > 0.3f && opr_peak(l, N) < 2.0f);
    }
    for (int32_t alg = 0; alg < 11; ++alg) {
      opr_reference(&g_opr);
      opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, (float)aa);
      opr_set(&g_opr, LE_OPERATOR_ALGORITHM, (float)alg);
      for (int32_t op = 1; op < 4; ++op) {
        opr_op(&g_opr, op, LE_OPERATOR_OP_ON, 1.0f);
        opr_op(&g_opr, op, LE_OPERATOR_OP_COARSE, (float)(op + 1));
        opr_op(&g_opr, op, LE_OPERATOR_OP_VOLUME, 0.5f);
        opr_op(&g_opr, op, LE_OPERATOR_OP_FEEDBACK, 50.0f);
      }
      CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
      le_operator_render(&g_opr, l, r, N);
      CHECK(opr_finite(l, N));
      CHECK(opr_peak(l, N) > 0.3f && opr_peak(l, N) < 4.0f);
    }
  }
}

/* A modulator's output phase-modulates its carrier by 2 cycles per unit,
 * below the Tone cutoff: carrier ratio 8, modulator ratio 1 at volume 0.1
 * gives index 4 pi x 0.1, and the first sideband stands at J1/J0 of it. */
static void test_operator_fm_depth(void) {
  printf("test_operator_fm_depth\n");
  enum { N = 24000 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_COARSE, 8.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_VOLUME, 0.1f);
  CHECK(le_operator_note_on(&g_opr, 1, 36, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  const double f = opr_note_hz(36);
  const double c = opr_component(l + 4800, N - 4800, 8.0 * f);
  const double s1 = opr_component(l + 4800, N - 4800, 9.0 * f);
  const double idx = 4.0 * M_PI * 0.1;
  /* J0 and J1 by their series */
  double j0 = 0.0, j1 = 0.0, term0 = 1.0, term1 = idx / 2.0;
  for (int k = 0; k < 20; ++k) {
    j0 += term0;
    j1 += term1;
    term0 *= -(idx * idx / 4.0) / ((k + 1.0) * (k + 1.0));
    term1 *= -(idx * idx / 4.0) / ((k + 1.0) * (k + 2.0));
  }
  CHECK(fabs(c - j0) < 0.02);
  CHECK(fabs(s1 - j1) < 0.02);
}

/* Tone low-passes a modulator's change and the carrier's phase accumulates
 * it, so an audio-rate LFO on Tone modulates the FM index at the low
 * harmonics: C4 into a ratio-1 modulator at volume 0.5, Tone 0.5, a 1.1 kHz
 * sine LFO on Tone at 50 %. Live's component at the LFO rate minus the
 * fundamental stands 17 dB under the third harmonic (round 12 cr-tone);
 * low-passing the input itself puts it 34 dB under. */
static void test_operator_tone_route_accumulates(void) {
  printf("test_operator_tone_route_accumulates\n");
  enum { N = 48000 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_TONE, 0.5f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_VOLUME, 0.5f);
  opr_set(&g_opr, LE_OPERATOR_LFO_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_TYPE, 0.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_RANGE, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_RATE, 85.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_AMOUNT, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_DEST, 22.0f);
  opr_set(&g_opr, LE_OPERATOR_LFO_DEST_AMOUNT, 50.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  const double f0 = opr_note_hz(60), fl = 440.0 * pow(2.0, (85 - 69) / 12.0);
  const double side = opr_component(l + 9600, N - 9600, fl - f0);
  const double h3 = opr_component(l + 9600, N - 9600, 3.0 * f0);
  CHECK(side > 0.07 * h3 && side < 0.28 * h3);
}

/* Noise Looped plays one fixed table: the generator's low 23 bits from the
 * seed 0x275B6ACF, read at the phase after its first step, so every
 * instance starts a C3 at the same values (op-05; Live's round 1 wave-20
 * starts 0.3752467, 0.3621948... 0.3230393). */
static void test_operator_noise_looped_table(void) {
  printf("test_operator_noise_looped_table\n");
  static float l[64], r[64];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 20.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 64);
  CHECK(fabsf(l[0] - 0.3752467f) < 1e-5f);
  CHECK(fabsf(l[1] - 0.3621948f) < 1e-5f);
  CHECK(fabsf(l[4] - 0.3230393f) < 1e-5f);
}

/* Feedback acts only on operators nothing modulates: in algorithm 0, A's
 * feedback changes nothing, D's does; in algorithm 10, A's does. */
static void test_operator_feedback_only_on_unmodulated(void) {
  printf("test_operator_feedback_only_on_unmodulated\n");
  enum { N = 4800 };
  static float a[N], b[N], r[N];
  opr_reference(&g_opr);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, a, r, N);
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FEEDBACK, 100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, b, r, N);
  CHECK(memcmp(a, b, sizeof(a)) == 0);
  opr_set(&g_opr, LE_OPERATOR_ALGORITHM, 10.0f);
  le_operator_cut(&g_opr);
  le_operator_render(&g_opr, b, r, N);
  CHECK(le_operator_note_on(&g_opr, 2, 48, 127, 0) == 0);
  le_operator_render(&g_opr, b, r, N);
  CHECK(opr_component(b + N / 2, N / 2, 2.0 * opr_note_hz(48)) > 0.05);
}

/* Slope 0 is linear, slope 1 a one-pole that lands on its target as its
 * time runs out; any other slope holds the start and jumps at the end (as
 * Live 12.2.7 renders). */
static void test_operator_envelope_slopes(void) {
  printf("test_operator_envelope_slopes\n");
  enum { N = 48000 };
  static float l[N], r[N];
  const int32_t at = LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_ATTACK_TIME);
  const int32_t as = LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_ATTACK_SLOPE);
  const float slopes[3] = {0.0f, 1.0f, 0.5f};
  for (int k = 0; k < 3; ++k) {
    opr_reference(&g_opr);
    opr_set(&g_opr, at, 500.0f);
    opr_set(&g_opr, as, slopes[k]);
    CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    /* the level a quarter of the way in, and after the attack */
    const float q = opr_peak(l + 6000 - 200, 400);
    const float end = opr_peak(l + 30000, 2000);
    CHECK(fabsf(end - 1.0f) < 0.01f);
    if (k == 0) CHECK(fabsf(q - 0.25f) < 0.02f);
    if (k == 1) CHECK(q > 0.85f && q < 0.95f); /* 1 - e^(-9.7 x 0.25) */
    if (k == 2) CHECK(q < 0.001f);
  }
}

/* Spread plays each note twice, 0.1 x Spread semitones apart, one voice on
 * each channel at a single voice's level. */
static void test_operator_spread_pair(void) {
  printf("test_operator_spread_pair\n");
  enum { N = 48000 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_SPREAD, 100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  CHECK(le_operator_active(&g_opr) == 2);
  le_operator_render(&g_opr, l, r, N);
  const double f = opr_note_hz(60);
  CHECK(fabs(opr_component(l + 4800, N - 4800, f * pow(2.0, -0.1 / 12.0)) - 1.0) < 0.05);
  CHECK(fabs(opr_component(r + 4800, N - 4800, f * pow(2.0, 0.1 / 12.0)) - 1.0) < 0.05);
  CHECK(opr_component(l + 4800, N - 4800, f * pow(2.0, 0.1 / 12.0)) < 0.2);
}

/* Voices: a count of 1 plays one note at a time; Retrigger Mode gives a
 * repeated note its own voice back; beyond the count the oldest released
 * note goes first. */
static void test_operator_voices(void) {
  printf("test_operator_voices\n");
  enum { N = 960 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOICES, 0.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  CHECK(le_operator_note_on(&g_opr, 2, 64, 127, 0) == 0);
  CHECK(le_operator_active(&g_opr) == 1);
  le_operator_render(&g_opr, l, r, N);
  CHECK(le_operator_fading(&g_opr) == 0);
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOICES, 1.0f); /* 2 */
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  CHECK(le_operator_note_on(&g_opr, 2, 64, 127, 0) == 0);
  le_operator_note_off(&g_opr, 1);
  CHECK(le_operator_note_on(&g_opr, 3, 67, 127, 0) == 0);
  CHECK(le_operator_active(&g_opr) == 2);
  CHECK(le_operator_held(&g_opr, 2) && le_operator_held(&g_opr, 3));
  opr_set(&g_opr, LE_OPERATOR_RETRIGGER_MODE, 1.0f);
  le_operator_note_off(&g_opr, 3);
  CHECK(le_operator_note_on(&g_opr, 4, 67, 127, 0) == 0);
  CHECK(le_operator_active(&g_opr) == 2);
  CHECK(le_operator_held(&g_opr, 2) && le_operator_held(&g_opr, 4));
}

/* The render is the same at any block size. */
static void test_operator_block_size_invariant(void) {
  printf("test_operator_block_size_invariant\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static const int32_t blocks[] = {1, 7, 64, 333};
  for (int b = -1; b < 4; ++b) {
    opr_reference(&g_opr);
    opr_set(&g_opr, LE_OPERATOR_ALGORITHM, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_LFO_ON, 1.0f);
    opr_op(&g_opr, 0, LE_OPERATOR_OP_LFO_ON, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_LFO_AMOUNT, 0.2f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 2000.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_RES, 0.5f);
    opr_set(&g_opr, LE_OPERATOR_SHAPER_TYPE, 1.0f);
    opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
    opr_op(&g_opr, 1, LE_OPERATOR_OP_VOLUME, 0.4f);
    CHECK(le_operator_note_on(&g_opr, 1, 55, 100, 0) == 0);
    float* ol = b < 0 ? ref_l : l;
    float* orr = b < 0 ? ref_r : r;
    const int32_t blk = b < 0 ? N : blocks[b];
    for (int32_t done = 0; done < N; done += blk) {
      const int32_t n = N - done < blk ? N - done : blk;
      le_operator_render(&g_opr, ol + done, orr + done, n);
    }
    if (b >= 0) {
      CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
      CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    }
  }
}

/* Routes: velocity at 127 through -50 % to Volume halves the level, and at
 * velocity 64 takes off a quarter; a positive amount takes it off at low
 * velocities instead. */
static void test_operator_velocity_route(void) {
  printf("test_operator_velocity_route\n");
  enum { N = 4800 };
  static float l[N], r[N];
  const float amounts[3] = {-50.0f, -50.0f, 50.0f};
  const int32_t vels[3] = {127, 64, 64};
  const float want[3] = {0.5f, 0.75f, 0.75f};
  for (int k = 0; k < 3; ++k) {
    opr_reference(&g_opr);
    opr_set(&g_opr, LE_OPERATOR_ROUTE, 20.0f); /* velocity, route 0: Volume */
    opr_set(&g_opr, LE_OPERATOR_ROUTE + 1, amounts[k]);
    CHECK(le_operator_note_on(&g_opr, 1, 60, vels[k], 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    CHECK(fabsf(opr_peak(l + N / 2, N / 2) - want[k]) < 0.01f);
  }
}

/* Every MIDI source routed to the LFO's rate at full amount, with the LFO
 * and the pitch envelope on it too: the rate stays at its top (or, with
 * the amounts negative, its bottom), and the rate's 2^x stays inside its
 * table (AddressSanitizer reads past it otherwise). */
static void test_operator_lfo_rate_routes_bounded(void) {
  printf("test_operator_lfo_rate_routes_bounded\n");
  enum { N = 480 };
  static float l[N], r[N];
  const float sign[2] = {1.0f, -1.0f};
  for (int k = 0; k < 2; ++k) {
    opr_reference(&g_opr);
    opr_set(&g_opr, LE_OPERATOR_LFO_ON, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_LFO_RANGE, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_LFO_RATE, k == 0 ? 127.0f : 0.0f);
    opr_set(&g_opr, LE_OPERATOR_LFO_DEST, 17.0f);
    opr_set(&g_opr, LE_OPERATOR_LFO_DEST_AMOUNT, 100.0f * sign[k]);
    opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_DEST, 17.0f);
    opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_DEST_AMOUNT, 100.0f * sign[k]);
    opr_set(&g_opr, LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_ATTACK_LEVEL, 48.0f);
    opr_set(&g_opr, LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_DECAY_LEVEL, 48.0f);
    opr_set(&g_opr, LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_SUSTAIN, 48.0f);
    opr_set(&g_opr, LE_OPERATOR_ROUTE_NEUTRAL_KEY, k == 0 ? 0.0f : 127.0f);
    for (int32_t s = 0; s < LE_OPERATOR_ROUTE_SOURCES; ++s) {
      opr_set(&g_opr, LE_OPERATOR_ROUTE + s * 4, 17.0f); /* LFO Rate */
      opr_set(&g_opr, LE_OPERATOR_ROUTE + s * 4 + 1, 100.0f * sign[k]);
    }
    le_operator_expression(&g_opr, LE_SYNTH_BEND, 1.0f);
    le_operator_expression(&g_opr, LE_SYNTH_MOD, 1.0f);
    le_operator_expression(&g_opr, LE_SYNTH_PRESSURE, 1.0f);
    CHECK(le_operator_note_on(&g_opr, 1, k == 0 ? 127 : 0, 127, 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    const le_operator_voice* v = &g_opr.voices[0];
    CHECK(v->state != 0 && v->lfo_hz == (k == 0 ? 18500.0f : 0.001f));
    CHECK(opr_finite(l, N));
  }
}

/* A source drives a destination once: velocity's second connection to
 * Volume, the destination its first already drives, changes nothing. */
static void test_operator_route_once(void) {
  printf("test_operator_route_once\n");
  enum { N = 4800 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_ROUTE, 20.0f); /* velocity, route 0: Volume */
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 1, -50.0f);
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 2, 20.0f); /* route 1: Volume again */
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 3, -100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.5f) < 0.01f);
}

/* A user wave of the second harmonic alone plays an octave up: setting
 * its harmonics builds it. */
static void test_operator_user_wave(void) {
  printf("test_operator_user_wave\n");
  enum { N = 9600 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 22.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_USER_HARMONIC, 0.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_USER_HARMONIC + 1, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  const double f = opr_note_hz(48);
  CHECK(opr_component(l + N / 2, N / 2, 2.0 * f) > 0.95);
  CHECK(opr_component(l + N / 2, N / 2, f) < 0.01);
}

/* The filter: a Clean low-pass well below a saw's harmonics takes them
 * off; with the filter off the shaper is bypassed too. */
static void test_operator_filter_and_shaper(void) {
  printf("test_operator_filter_and_shaper\n");
  enum { N = 9600 };
  static float l[N], r[N], dry[N];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 9.0f); /* Saw 64 */
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, dry, r, N);
  const double f = opr_note_hz(48);
  opr_set(&g_opr, LE_OPERATOR_SHAPER_TYPE, 2.0f); /* Hard, filter off: no effect */
  le_operator_cut(&g_opr);
  le_operator_render(&g_opr, l, r, N);
  CHECK(le_operator_note_on(&g_opr, 2, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(fabs(opr_component(l + N / 2, N / 2, 8.0 * f) -
             opr_component(dry + N / 2, N / 2, 8.0 * f)) < 0.002);
  opr_set(&g_opr, LE_OPERATOR_SHAPER_TYPE, 0.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 300.0f);
  le_operator_cut(&g_opr);
  le_operator_render(&g_opr, l, r, N);
  CHECK(le_operator_note_on(&g_opr, 3, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  /* 12 dB an octave from 300 Hz, Q 0.5: the eighth harmonic (1046 Hz) at
   * about (300 / 1046)^2, the fundamental (131 Hz) at about 0.84 */
  const double h8 = opr_component(l + N / 2, N / 2, 8.0 * f) /
                    opr_component(dry + N / 2, N / 2, 8.0 * f);
  const double h1 = opr_component(l + N / 2, N / 2, f) / opr_component(dry + N / 2, N / 2, f);
  CHECK(h8 > 0.06 && h8 < 0.1);
  CHECK(h1 > 0.78 && h1 < 0.9);
}

/* Every circuit, type and slope, at full resonance and drive, stays finite
 * and bounded, and passes a saw; MS2 and PRD resonate at their cutoff. */
static void test_operator_circuits_bounded(void) {
  printf("test_operator_circuits_bounded\n");
  enum { N = 24000 };
  static float l[N], r[N];
  for (int32_t circuit = 0; circuit < 5; ++circuit) {
    for (int32_t type = 0; type < 5; ++type) {
      for (int32_t slope = 0; slope < 2; ++slope) {
        opr_reference(&g_opr);
        opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 9.0f);
        opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
        opr_set(&g_opr, LE_OPERATOR_FILTER_TYPE, (float)type);
        opr_set(&g_opr, LE_OPERATOR_FILTER_CIRCUIT_LPHP, (float)circuit);
        opr_set(&g_opr, LE_OPERATOR_FILTER_CIRCUIT_BPNOMO, (float)(circuit == 1));
        opr_set(&g_opr, LE_OPERATOR_FILTER_SLOPE, (float)slope);
        opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 800.0f);
        opr_set(&g_opr, LE_OPERATOR_FILTER_RES, 1.25f);
        opr_set(&g_opr, LE_OPERATOR_FILTER_DRIVE, 24.0f);
        CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
        le_operator_render(&g_opr, l, r, N);
        CHECK(opr_finite(l, N));
        CHECK(opr_peak(l, N) > 0.01f && opr_peak(l, N) < 40.0f);
      }
    }
  }
}

/* The analog circuits' output, held fixed: a saw through each circuit at
 * resonance 1 and 6 dB of drive, its energy over 0.1 s, so any change to a
 * circuit's arithmetic shows. */
static void test_operator_circuit_digests(void) {
  printf("test_operator_circuit_digests\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const struct { int32_t circuit, type, slope; double energy; } want[] = {
      {1, 0, 0, 7047.6318575281784}, {1, 2, 1, 440.36812016285154},
      {2, 0, 0, 6212.2772693949673}, {2, 1, 1, 1812.9004848046868},
      {3, 0, 1, 7402.9308195721369}, {3, 1, 0, 3290.8223628903829},
      {4, 0, 1, 6799.1463478867663}, {4, 1, 0, 5087.3043923349924},
  };
  for (size_t c = 0; c < sizeof(want) / sizeof(want[0]); ++c) {
    opr_reference(&g_opr);
    opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 9.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_TYPE, (float)want[c].type);
    opr_set(&g_opr, LE_OPERATOR_FILTER_CIRCUIT_LPHP, (float)want[c].circuit);
    opr_set(&g_opr, LE_OPERATOR_FILTER_CIRCUIT_BPNOMO, want[c].circuit == 1 ? 1.0f : 0.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_SLOPE, (float)want[c].slope);
    opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 700.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_RES, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_DRIVE, 6.0f);
    CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    double e = 0.0;
    for (int32_t i = 0; i < N; ++i) e += (double)l[i] * l[i];
    CHECK(fabs(e - want[c].energy) <= 1e-6 * want[c].energy);
  }
}

/* The pitch envelope switched on while a note sounds starts it from the
 * note's start: an operator that follows it keeps playing, at the
 * envelope's pitch. Switched off, the operator plays the note's pitch. */
static void test_operator_pitch_env_switched_mid_note(void) {
  printf("test_operator_pitch_env_switched_mid_note\n");
  enum { N = 9600 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_PITCH_ENV_ON, 1.0f);
  const int32_t pe = LE_OPERATOR_PITCH_ENV;
  opr_set(&g_opr, pe + LE_OPERATOR_ENV_ATTACK_LEVEL, 12.0f);
  opr_set(&g_opr, pe + LE_OPERATOR_ENV_DECAY_LEVEL, 12.0f);
  opr_set(&g_opr, pe + LE_OPERATOR_ENV_SUSTAIN, 12.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 1.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_peak(l + N / 2, N / 2) > 0.9f);
  CHECK(opr_component(l + N / 2, N / 2, 880.0) > 0.9);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 0.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
}

/* A sounding note follows Antialias, an operator's Fixed switch and its
 * tuning: each change keeps it at the pitch the new setting plays, also
 * during a glide. */
static void test_operator_tuning_follows_mid_note(void) {
  printf("test_operator_tuning_follows_mid_note\n");
  enum { N = 9600 };
  static float l[N], r[N];
  /* Antialias on and off again */
  opr_reference(&g_opr);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
  opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, 1.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
  opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, 0.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
  /* Antialias on 100 ms into a linear 500 ms decay: the segment is aimed
   * afresh over its length less the time gone counted in the new steps,
   * so the decay ends at 250 ms */
  opr_reference(&g_opr);
  const int32_t env = LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_DECAY_TIME, 500.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_DECAY_SLOPE, 0.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_SUSTAIN, 0.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 4800);
  opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, 1.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(fabsf(opr_peak(l + 3600 - 120, 240) - 0.4f) < 0.02f); /* halfway, at 175 ms */
  CHECK(opr_peak(l + 7200 + 240, 1200) < 0.001f);
  /* Fixed at 100 Hz, then off: the note's pitch; Coarse 2: an octave up */
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FIXED_ON, 1.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FIXED_MULTI, 4.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 100.0) > 0.9);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FIXED_ON, 0.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_COARSE, 2.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 880.0) > 0.9);
  /* Fixed switched off during a mono glide: it glides to the note */
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOICES, 0.0f);
  opr_set(&g_opr, LE_OPERATOR_GLIDE_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_GLIDE_TIME, 100.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FIXED_ON, 1.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FIXED_MULTI, 4.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 57, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(le_operator_note_on(&g_opr, 2, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 960);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FIXED_ON, 0.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
}

/* A modulator whose envelope keeps the attack's rise through its decay (a
 * decay slope other than 0 or 1) drives the carrier's phase step far past
 * 2^31 table indices: the carrier still plays finite samples. Likewise the
 * highest notes with every pitch control at its top. */
static void test_operator_phase_wraps(void) {
  printf("test_operator_phase_wraps\n");
  enum { N = 48000 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  const int32_t env = LE_OPERATOR_OP(1, LE_OPERATOR_OP_ENV);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_VEL_SCALE, 100.0f);
  opr_op(&g_opr, 1, LE_OPERATOR_OP_KEY_SCALE, 100.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_ATTACK_TIME, 1.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_DECAY_SLOPE, 0.5f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_DECAY_TIME, 60000.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 127, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_finite(l, N) && opr_finite(r, N));
  CHECK(opr_peak(l, N) <= 1.0f);
  /* note 127, Transpose +48, the bend's 24 semitones up, Coarse 48 */
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_TRANSPOSE, 48.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_BEND_RANGE, 24.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_COARSE, 48.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FEEDBACK, 100.0f);
  opr_set(&g_opr, LE_OPERATOR_ALGORITHM, 10.0f);
  le_operator_expression(&g_opr, LE_SYNTH_BEND, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 127, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_finite(l, N) && opr_finite(r, N));
}

/* Antialias picks the first table whose harmonic limit times the whole
 * increment, a 32-bit product that wraps, is below 2048: at an increment
 * of a million table indices and more the product wraps (defined here;
 * UndefinedBehaviorSanitizer flags a signed overflow otherwise). */
static void test_operator_table_pick_wraps(void) {
  printf("test_operator_table_pick_wraps\n");
  enum { N = 480 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_ANTIALIAS, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_TRANSPOSE, 48.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_BEND_RANGE, 24.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 22.0f); /* a user wave: 2048 harmonics */
  opr_op(&g_opr, 0, LE_OPERATOR_OP_COARSE, 48.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_FINE, 1000.0f);
  le_operator_expression(&g_opr, LE_SYNTH_BEND, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 127, 127, 0) == 0);
  const le_operator_osc* o = &g_opr.voices[0].osc[0];
  const le_operator_wave* w = &g_opr.user[0][g_opr.user_live[0]];
  const int32_t step = (int32_t)o->inc;
  CHECK(o->inc > 1048576.0f && w->limit[0] == 2048);
  int32_t want = w->levels - 1;
  for (int32_t k = w->levels - 1; k >= 0; --k) {
    const int64_t p = ((int64_t)w->limit[k] * step) & 0xffffffff;
    if ((p >= 0x80000000 ? p - 0x100000000 : p) < 2048) want = k;
  }
  CHECK(o->table == w->level[want]);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_finite(l, N));
}

/* The longest decay (60 s, Time<Vel -100 % at velocity 127, Env Time and
 * Time<Key +100 % at key 0) runs past 2^31 samples: its step count holds at
 * INT32_MAX, and the count of steps a segment has run wraps without
 * overflowing. Both overflowed a signed int32 before (UBSan). */
static void test_operator_longest_envelope(void) {
  printf("test_operator_longest_envelope\n");
  enum { N = 4800 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  const int32_t env = LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_DECAY_TIME, 60000.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_RELEASE_TIME, 60000.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_SUSTAIN, 0.5f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_TIME_VEL, -100.0f);
  opr_set(&g_opr, LE_OPERATOR_ENV_TIME, 100.0f);
  opr_set(&g_opr, LE_OPERATOR_ENV_TIME_KEY, 100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 0, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  le_operator_env* e = &g_opr.voices[0].env[0];
  CHECK(e->state == 1); /* decay */
  CHECK(e->timer == INT32_MAX - N); /* the decay from the note, one step a sample */
  e->since = INT32_MAX - 1;
  le_operator_render(&g_opr, l, r, 64);
  CHECK(e->since < 0);
  CHECK(opr_finite(l, 64));
}

/* Operator's arithmetic fuses a multiply-add only where its code says fmaf,
 * in every build, these tests' too: an operator's envelope steps as
 * y = a + y x b, the product rounded before the sum. The envelope is held
 * at sustain and given exact coefficients, so its values come from that
 * one expression and no library function, and the expected values here
 * round the product through a volatile, which no compiler fuses. */
static void test_operator_no_contraction(void) {
  printf("test_operator_no_contraction\n");
  enum { N = 4800 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_DECAY_TIME, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  le_operator_env* e = &g_opr.voices[0].env[0];
  CHECK(e->state == 3 && e->timer == -1); /* sustain, held */
  e->y = 0.75f;
  e->a = 0.0001234f;
  e->b = 0.9998779f;
  float y = 0.75f;
  for (int32_t i = 0; i < N; ++i) {
    volatile float m = y * 0.9998779f;
    y = 0.0001234f + m;
  }
  le_operator_render(&g_opr, l, r, N);
  CHECK(memcmp(&e->y, &y, sizeof(y)) == 0);
}

/* Pitch bend, its range and Transpose reach a note already sounding, as in
 * Live: each change retunes it at once. */
static void test_operator_bend_transpose_mid_note(void) {
  printf("test_operator_bend_transpose_mid_note\n");
  enum { N = 9600 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_PITCH_BEND_RANGE, 12.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.9);
  le_operator_expression(&g_opr, LE_SYNTH_BEND, 1.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l, N, 880.0) > 0.9);
  CHECK(opr_component(l, N, 440.0) < 0.01);
  opr_set(&g_opr, LE_OPERATOR_PITCH_BEND_RANGE, 24.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l, N, 1760.0) > 0.9);
  le_operator_expression(&g_opr, LE_SYNTH_BEND, 0.0f);
  opr_set(&g_opr, LE_OPERATOR_TRANSPOSE, 12.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l, N, 880.0) > 0.9);
  CHECK(opr_component(l, N, 440.0) < 0.01);
}

/* A controller's route to Filter Freq moves the cutoff of a note already
 * sounding: the route's one-pole steps at the change and at each tick until
 * it is within 0.01 of the new value, then settles on it, where a note
 * started at that value begins. */
static void test_operator_filter_route_follows_controller(void) {
  printf("test_operator_filter_route_follows_controller\n");
  enum { N = 9600 };
  static float l[N], r[N];
  double fresh = 0.0;
  for (int k = 0; k < 2; ++k) {
    opr_reference(&g_opr);
    opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
    opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 200.0f);
    opr_set(&g_opr, LE_OPERATOR_ROUTE + 16, 10.0f); /* the mod wheel: Filter Freq */
    opr_set(&g_opr, LE_OPERATOR_ROUTE + 17, 100.0f);
    if (k == 1) le_operator_expression(&g_opr, LE_SYNTH_MOD, 1.0f);
    CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    if (k == 1) fresh = opr_component(l + N / 2, N / 2, 440.0);
  }
  CHECK(fresh > 0.9);
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 200.0f);
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 16, 10.0f);
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 17, 100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  const le_operator_voice* v = &g_opr.voices[0];
  CHECK(opr_component(l + N / 2, N / 2, 440.0) < 0.3);
  le_operator_expression(&g_opr, LE_SYNTH_MOD, 1.0f);
  le_operator_render(&g_opr, l, r, 16); /* the tick: the step at the change */
  CHECK(v->fm_y > 0.0f && v->fm_y < 47.99f && v->fm_settle);
  le_operator_render(&g_opr, l, r, N);
  CHECK(v->fm_y == 48.0f && !v->fm_settle);
  CHECK(fabs(opr_component(l + N / 2, N / 2, 440.0) - fresh) < 0.001);
}

/* A held note plays an operator's new Wave at once, with its gain; On
 * switched off aims the operator's running envelope segment at 0 over the
 * time it has left (the sustain's: 1 ms), and back on at its level again. */
static void test_operator_wave_and_on_mid_note(void) {
  printf("test_operator_wave_and_on_mid_note\n");
  enum { N = 9600 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV) + LE_OPERATOR_ENV_DECAY_TIME, 10.0f);
  opr_set(&g_opr, LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV) + LE_OPERATOR_ENV_SUSTAIN, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 880.0) < 0.001);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 3.0f); /* Saw 3 */
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l, N, 880.0) > 0.2);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_ON, 0.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_peak(l + N / 2, N / 2) < 0.001f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_ON, 1.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_peak(l + N / 2, N / 2) > 0.5f);
}

/* A new algorithm reaches a held note at once: every operator's input filter
 * and its envelope's carrier end are a fresh note's in that algorithm, and
 * the levels a source that does not move (velocity on FM Drive) gives are
 * set at once. */
static void test_operator_algorithm_mid_note(void) {
  printf("test_operator_algorithm_mid_note\n");
  enum { N = 9600 };
  static float l[N], r[N];
  static le_operator fresh;
  le_operator* ds[2] = {&g_opr, &fresh};
  for (int k = 0; k < 2; ++k) {
    le_operator* d = ds[k];
    opr_reference(d);
    opr_set(d, LE_OPERATOR_ALGORITHM, k == 0 ? 10.0f : 0.0f);
    for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
      opr_op(d, op, LE_OPERATOR_OP_ON, 1.0f);
      opr_op(d, op, LE_OPERATOR_OP_VOLUME, 0.25f);
      opr_op(d, op, LE_OPERATOR_OP_FEEDBACK, 40.0f);
    }
    opr_set(d, LE_OPERATOR_ROUTE + 0, 9.0f); /* velocity: FM Drive */
    opr_set(d, LE_OPERATOR_ROUTE + 1, -50.0f);
    CHECK(le_operator_note_on(d, 1, 69, 127, 0) == 0);
  }
  le_operator_render(&g_opr, l, r, N);
  opr_set(&g_opr, LE_OPERATOR_ALGORITHM, 0.0f);
  le_operator_render(&g_opr, l, r, 1);
  le_operator_render(&fresh, l, r, 1);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    const le_operator_osc* a = &g_opr.voices[0].osc[op];
    const le_operator_osc* b = &fresh.voices[0].osc[op];
    CHECK(a->b0 == b->b0 && a->b1 == b->b1 && a->b2 == b->b2 && a->a1 == b->a1);
    CHECK(g_opr.voices[0].env[op].early == fresh.voices[0].env[op].early);
    CHECK(a->amp == b->amp && a->amp_step == 0.0f);
  }
  CHECK(g_opr.voices[0].osc[1].amp < 0.6f);
}

/* The pitch envelope's event copy, destination B's source, runs from the
 * note: switched off it stops at 0, and destination B goes back to what it
 * is without it; switched on again it stays stopped until the next note,
 * and destination B takes its 0. Here the copy holds -1 on Volume, which
 * silences; at 0 it halves. */
static void test_operator_pitch_env_copy_switched(void) {
  printf("test_operator_pitch_env_copy_switched\n");
  enum { N = 9600 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  const int32_t pe = LE_OPERATOR_PITCH_ENV;
  opr_set(&g_opr, pe + LE_OPERATOR_ENV_ATTACK_LEVEL, -48.0f);
  opr_set(&g_opr, pe + LE_OPERATOR_ENV_DECAY_LEVEL, -48.0f);
  opr_set(&g_opr, pe + LE_OPERATOR_ENV_SUSTAIN, -48.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_DEST, 20.0f); /* Volume */
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 69, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_peak(l + N / 2, N / 2) < 0.001f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 0.0f);
  le_operator_render(&g_opr, l, r, N);
  const le_operator_voice* v = &g_opr.voices[0];
  CHECK(!v->aenv_on && v->src[LE_OPERATOR_ROUTE_SOURCES + 1] == 0.0f);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 1.0f) < 0.01f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 1.0f);
  le_operator_render(&g_opr, l, r, N);
  CHECK(!v->aenv_on && v->src[LE_OPERATOR_ROUTE_SOURCES + 1] == 0.0f);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.5f) < 0.01f);
}

/* A user wave is built on the thread that sets the values: the audio
 * thread's half builds nothing and keeps the wave it plays until the
 * setting thread's half has built the new one; then a held note plays the
 * new wave at once. */
static void test_operator_user_wave_handover(void) {
  printf("test_operator_user_wave_handover\n");
  enum { N = 9600 };
  static float l[N], r[N], vals[LE_OPERATOR_PARAMS];
  static float before[LE_OPERATOR_WAVE_FLOATS];
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 22.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_USER_HARMONIC, 1.0f);
  for (int32_t k = 1; k < 64; ++k) opr_op(&g_opr, 0, LE_OPERATOR_OP_USER_HARMONIC + k, 0.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  const double f = opr_note_hz(48);
  CHECK(opr_component(l + N / 2, N / 2, f) > 0.95);
  const int32_t live = g_opr.user_live[0];
  memcpy(before, g_opr.user_tables[0][live], sizeof(before));
  memcpy(vals, g_opr.values, sizeof(vals));
  vals[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC)] = 0.0f;
  vals[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 1)] = 1.0f;
  le_operator_apply_values(&g_opr, vals);
  CHECK(g_opr.user_live[0] == live);
  CHECK(memcmp(before, g_opr.user_tables[0][live], sizeof(before)) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, f) > 0.95);
  le_operator_prepare_values(&g_opr, vals);
  CHECK(atomic_load(&g_opr.user_slot[0]) == (uint32_t)(2 | (1 - live)));
  CHECK(memcmp(before, g_opr.user_tables[0][live], sizeof(before)) == 0);
  le_operator_apply_values(&g_opr, vals);
  CHECK(g_opr.user_live[0] == 1 - live && atomic_load(&g_opr.user_slot[0]) == (uint32_t)live);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l, N, 2.0 * f) > 0.95);
  CHECK(opr_component(l, N, f) < 0.01);
  /* a wave built and taken back before the audio thread took it: the newer
   * one goes into the same set */
  vals[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 1)] = 0.0f;
  vals[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 2)] = 1.0f;
  le_operator_prepare_values(&g_opr, vals);
  vals[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 2)] = 0.0f;
  vals[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 3)] = 1.0f;
  le_operator_prepare_values(&g_opr, vals);
  CHECK(atomic_load(&g_opr.user_slot[0]) == (uint32_t)(2 | live));
  le_operator_apply_values(&g_opr, vals);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l, N, 4.0 * f) > 0.95);
}

/* A fresh instance's user waves are what building each operator's from its
 * default harmonics gives (the build its harmonics changing runs), bit for
 * bit: every table, limit and gain. They sit in the instance's own tables:
 * a change builds into its other set, and back again into the first. */
static void test_operator_default_user_waves(void) {
  printf("test_operator_default_user_waves\n");
  static le_operator built;
  opr_init(&g_opr);
  opr_init(&built);
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    opr_op(&built, op, LE_OPERATOR_OP_USER_HARMONIC, 0.5f);
    CHECK(built.user_live[op] == 1);
  }
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    opr_op(&built, op, LE_OPERATOR_OP_USER_HARMONIC, le_operator_default(LE_OPERATOR_OP(op, LE_OPERATOR_OP_USER_HARMONIC)));
  }
  for (int32_t op = 0; op < LE_OPERATOR_OPS; ++op) {
    CHECK(built.user_live[op] == 0 && g_opr.user_live[op] == 0);
    const le_operator_wave* a = &g_opr.user[op][0];
    const le_operator_wave* b = &built.user[op][0];
    CHECK(b->level[0] == built.user_tables[op][0]);
    CHECK(a->level[0] == g_opr.user_tables[op][0]);
    CHECK(a->levels == b->levels && a->gain == b->gain && a->freq_mult == b->freq_mult &&
          a->white == b->white);
    for (int32_t k = 0; k < b->levels; ++k) {
      CHECK(a->limit[k] == b->limit[k]);
      CHECK(memcmp(a->level[k], b->level[k], sizeof(float) * (LE_OPERATOR_TABLE + 1)) == 0);
    }
  }
}

/* A new voice that glides (Glide on, several voices) sounds at pitch 0
 * until the glide's first step, 32 samples on, which starts from the last
 * note. */
static void test_operator_glide_new_voice(void) {
  printf("test_operator_glide_new_voice\n");
  enum { N = 4800 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_GLIDE_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_GLIDE_TIME, 300.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(le_operator_note_on(&g_opr, 2, 60, 127, 0) == 0);
  le_operator_voice* v = NULL;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    if (g_opr.voices[i].state == 1 && g_opr.voices[i].note == 60) v = &g_opr.voices[i];
  }
  CHECK(v != NULL);
  if (v == NULL) return;
  le_operator_render(&g_opr, l, r, 32);
  CHECK(v->pitch == 0.0f);
  le_operator_render(&g_opr, l, r, 1);
  CHECK(v->pitch > 48.0f && v->pitch < 48.1f);
}

/* Controller routes at rest: aftertouch at 0 through +100 % to Volume
 * silences, through -100 % leaves full level, and moves no filter. */
static void test_operator_controllers_rest(void) {
  printf("test_operator_controllers_rest\n");
  enum { N = 4800 };
  static float l[N], r[N], ref[N];
  const float amounts[2] = {100.0f, -100.0f};
  const float want[2] = {0.0f, 1.0f};
  for (int k = 0; k < 2; ++k) {
    opr_reference(&g_opr);
    opr_set(&g_opr, LE_OPERATOR_ROUTE + 8, 20.0f); /* aftertouch, route 0: Volume */
    opr_set(&g_opr, LE_OPERATOR_ROUTE + 9, amounts[k]);
    CHECK(le_operator_note_on(&g_opr, 1, 60, 100, 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    CHECK(fabsf(opr_peak(l + N / 2, N / 2) - want[k]) < 0.01f);
  }
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 500.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 100, 0) == 0);
  le_operator_render(&g_opr, ref, r, N);
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_FREQ, 500.0f);
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 8, 10.0f); /* aftertouch: Filter Freq */
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 9, 100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 100, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(memcmp(l, ref, sizeof(l)) == 0);
}

/* Fits against the strict score: Spread under 1 % is off; an operator
 * envelope's -70 dB floor is silence, so a sustain there is 0; Noise White
 * never repeats. */
static void test_operator_strict_fits(void) {
  printf("test_operator_strict_fits\n");
  enum { N = 16384 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_SPREAD, 0.5f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  CHECK(le_operator_active(&g_opr) == 1);
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_DECAY_TIME, 10.0f);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_SUSTAIN, 0.00031622799f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_peak(l, 240) > 0.2f);
  CHECK(opr_peak(l + N / 2, N / 2) < 1e-6f); /* not 0.000316 */
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_WAVE, 21.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  double c0 = 0.0, c1 = 0.0;
  for (int32_t i = 0; i < N - 4096; ++i) {
    c0 += (double)l[i] * l[i];
    c1 += (double)l[i] * l[i + 4096];
  }
  CHECK(c0 > 0.0 && fabs(c1 / c0) < 0.1);
}

/* Round 8's fits: the Volume route scales the voice's output and leaves
 * the modulators whole (an FM pair's sideband against its carrier is the
 * same at velocity 64 as at 127 with velocity +100 % on Volume). */
static void test_operator_round8_fits(void) {
  printf("test_operator_round8_fits\n");
  enum { N = 16384 };
  static float l[N], r[N];
  double ratio[2], level[2];
  const int32_t vels[2] = {127, 64};
  for (int k = 0; k < 2; ++k) {
    opr_reference(&g_opr);
    opr_set(&g_opr, LE_OPERATOR_ALGORITHM, 0.0f);
    opr_op(&g_opr, 1, LE_OPERATOR_OP_ON, 1.0f);
    opr_op(&g_opr, 1, LE_OPERATOR_OP_COARSE, 2.0f);
    opr_op(&g_opr, 1, LE_OPERATOR_OP_VOLUME, 0.3f);
    opr_set(&g_opr, LE_OPERATOR_ROUTE, 20.0f); /* velocity, route 0: Volume */
    opr_set(&g_opr, LE_OPERATOR_ROUTE + 1, 100.0f);
    CHECK(le_operator_note_on(&g_opr, 1, 60, vels[k], 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    const double c = opr_component(l + N / 2, N / 2, opr_note_hz(60));
    const double sb = opr_component(l + N / 2, N / 2, 3.0 * opr_note_hz(60));
    ratio[k] = sb / c;
    level[k] = c;
  }
  CHECK(fabs(ratio[1] / ratio[0] - 1.0) < 0.01);
  CHECK(fabs(level[1] / level[0] - 64.0 / 127.0) < 0.01);
  /* round 9: the mod wheel at rest with +100 % on Aux Env silences the
   * pitch envelope (a gain destination); a +12 semitone level then plays
   * the note's own pitch */
  opr_reference(&g_opr);
  opr_op(&g_opr, 0, LE_OPERATOR_OP_PITCH_ENV_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_ATTACK_LEVEL, 12.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_DECAY_LEVEL, 12.0f);
  opr_set(&g_opr, LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_SUSTAIN, 12.0f);
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 16, 19.0f); /* mod wheel, route 0: Aux Env */
  opr_set(&g_opr, LE_OPERATOR_ROUTE + 17, 100.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, opr_note_hz(60)) > 0.9);
}

/* Round 10: each of Spread's two voices draws its own random pan, so the
 * two channels' power summed over a note varies from note to note (with
 * one pan for both it would stay put). */
static void test_operator_round10_fits(void) {
  printf("test_operator_round10_fits\n");
  enum { N = 2400 };
  static float l[N], r[N];
  double lo = 1e30, hi = 0.0;
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_SPREAD, 100.0f);
  opr_set(&g_opr, LE_OPERATOR_PAN_RANDOM, 100.0f);
  for (int k = 0; k < 12; ++k) {
    CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
    le_operator_render(&g_opr, l, r, N);
    double p = 0.0;
    for (int32_t i = N / 2; i < N; ++i) p += (double)l[i] * l[i] + (double)r[i] * r[i];
    lo = p < lo ? p : lo;
    hi = p > hi ? p : hi;
    le_operator_note_off(&g_opr, 1);
    le_operator_render(&g_opr, l, r, N);
  }
  CHECK(hi / lo > 1.5);
}

/* A note that takes a sounding voice's place waits for that voice's 1 ms
 * fade, then starts; a mono chord's middle note, taken before it sounds,
 * never plays (measured: Rhythmic Pong Bass's triad). */
static void test_operator_steal_waits(void) {
  printf("test_operator_steal_waits\n");
  enum { N = 480 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOICES, 0.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 1) == 0);
  CHECK(le_operator_note_on(&g_opr, 1, 64, 127, 1) == 0);
  CHECK(le_operator_note_on(&g_opr, 1, 67, 127, 1) == 0);
  int32_t waiting = 0;
  le_operator_voice* last = NULL;
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    le_operator_voice* v = &g_opr.voices[i];
    if (v->state == 0) continue;
    if (v->wait > 0) {
      waiting++;
      last = v;
    }
  }
  CHECK(waiting == 1 && last != NULL && last->note == 67 && last->wait == OPR_SR / 1000);
  CHECK(le_operator_fading(&g_opr) == 1);
  le_operator_render(&g_opr, l, r, OPR_SR / 1000);
  CHECK(opr_peak(l, OPR_SR / 1000) > 0.01f); /* the first note sounds through its fade */
  CHECK(last->osc[0].phase == 0.0);  /* the last has not started */
  le_operator_render(&g_opr, l, r, N);
  CHECK(last->osc[0].phase != 0.0 && le_operator_fading(&g_opr) == 0);
  CHECK(opr_component(l, N, opr_note_hz(67)) > 0.5);
}

/* A note released under the sustain pedal while it waits for the voice it
 * took stays sustained when it starts, and the pedal's release ends it. */
static void test_operator_sustained_while_waiting(void) {
  printf("test_operator_sustained_while_waiting\n");
  enum { N = 48000 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOICES, 0.0f);
  CHECK(le_operator_sustain(&g_opr, 9, 1) == 0);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 480);
  CHECK(le_operator_note_on(&g_opr, 2, 62, 127, 0) == 0); /* waits for 60's fade */
  le_operator_note_off(&g_opr, 2);
  le_operator_render(&g_opr, l, r, 4800);
  CHECK(le_operator_active(&g_opr) == 1 && le_operator_held(&g_opr, 2) == 0);
  CHECK(le_operator_sustain(&g_opr, 9, 0) == 0);
  le_operator_render(&g_opr, l, r, N);
  CHECK(le_operator_active(&g_opr) == 0 && le_operator_fading(&g_opr) == 0);
}

/* Voice bookkeeping: a mono legato note whose held voice was taken still
 * sounds; glide starts only while a voice sounds; fading a Spread note
 * reports its two voices; a Trigger-mode voice frees once it is silent,
 * key held; a circuit change mid-note starts that circuit clean. */
static void test_operator_voice_bookkeeping(void) {
  printf("test_operator_voice_bookkeeping\n");
  enum { N = 48000 };
  static float l[N], r[N];
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_VOICES, 0.0f);
  opr_set(&g_opr, LE_OPERATOR_GLIDE_ON, 1.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  CHECK(le_operator_fade_oldest(&g_opr, 0) == 1); /* the voice budget takes it */
  CHECK(le_operator_note_on(&g_opr, 2, 64, 127, 0) == 0);
  CHECK(le_operator_held(&g_opr, 2));
  /* glide only while a voice sounds: after silence the note starts on pitch */
  le_operator_cut(&g_opr);
  le_operator_render(&g_opr, l, r, 4800);
  CHECK(le_operator_active(&g_opr) == 0 && le_operator_fading(&g_opr) == 0);
  CHECK(le_operator_note_on(&g_opr, 3, 72, 127, 0) == 0);
  for (int32_t i = 0; i < LE_OPERATOR_VOICE_SLOTS; ++i) {
    if (g_opr.voices[i].state == 1) CHECK(g_opr.voices[i].glide_ticks == 0);
  }
  /* a Spread note fades as two voices */
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_SPREAD, 50.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  CHECK(le_operator_fade_oldest(&g_opr, 0) == 2);
  /* Trigger mode: silent after its decay and release, the key still down */
  opr_reference(&g_opr);
  const int32_t env = LE_OPERATOR_OP(0, LE_OPERATOR_OP_ENV);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_LOOP_MODE, 4.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_DECAY_TIME, 50.0f);
  opr_set(&g_opr, env + LE_OPERATOR_ENV_RELEASE_TIME, 50.0f);
  CHECK(le_operator_note_on(&g_opr, 1, 60, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 24000);
  CHECK(le_operator_active(&g_opr) == 0);
  /* a circuit change mid-note: the new circuit's state starts at zero */
  opr_reference(&g_opr);
  opr_set(&g_opr, LE_OPERATOR_FILTER_ON, 1.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_CIRCUIT_LPHP, 2.0f);
  opr_set(&g_opr, LE_OPERATOR_FILTER_RES, 1.2f);
  CHECK(le_operator_note_on(&g_opr, 1, 48, 127, 0) == 0);
  le_operator_render(&g_opr, l, r, 9600);
  const float before = opr_peak(l + 4800, 4800);
  opr_set(&g_opr, LE_OPERATOR_FILTER_CIRCUIT_LPHP, 4.0f);
  le_operator_render(&g_opr, l, r, 9600);
  CHECK(opr_finite(l, 9600));
  CHECK(opr_peak(l, 960) < 3.0f * fmaxf(before, opr_peak(l + 4800, 4800)));
}

/* ---- the engine: a slot playing Operator ---- */

/* The engine's slot renders what the module renders offline, sample for
 * sample, at any block size; the snapshot names the device. */
static void test_engine_operator_slot_matches_offline(void) {
  printf("test_engine_operator_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float values[LE_OPERATOR_PARAMS];
  for (int p = 0; p < LE_OPERATOR_PARAMS; ++p) values[p] = le_operator_default(p);
  values[LE_OPERATOR_SPREAD] = 60.0f; /* two different sides */
  values[LE_OPERATOR_OP(1, LE_OPERATOR_OP_ON)] = 1.0f;
  values[LE_OPERATOR_OP(1, LE_OPERATOR_OP_VOLUME)] = 0.3f;
  opr_init(&g_opr);
  le_operator_set_values(&g_opr, values);
  le_operator_set_voice_limit(&g_opr, 32); /* the engine's default limit */
  CHECK(le_operator_note_on(&g_opr, ins_origin(1), 57, 100, 0) == 0);
  le_operator_render(&g_opr, ref_l, ref_r, N);
  static const int32_t blocks[] = {64, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_OPERATOR, values) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_OPERATOR);
    CHECK(snap.instrument_voices[0] == 2);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

/* An Operator slot's user wave is built when the parameter is set, on the
 * setting thread, before any block runs; the next block takes it, and the
 * held note plays it. */
static void test_engine_operator_user_wave_built_when_set(void) {
  printf("test_engine_operator_user_wave_built_when_set\n");
  enum { N = 9600 };
  static float l[N], r[N];
  static float values[LE_OPERATOR_PARAMS];
  static le_operator built;
  for (int p = 0; p < LE_OPERATOR_PARAMS; ++p) values[p] = le_operator_default(p);
  values[LE_OPERATOR_OP(0, LE_OPERATOR_OP_WAVE)] = 22.0f;
  values[LE_OPERATOR_ANTIALIAS] = 0.0f;
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_OPERATOR, values) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 48, 127) == LE_OK);
  drift_run(e, 640, 64, 0, NULL, NULL);
  le_operator* d = (le_operator*)le_instruments_device(e, LE_INST_DEVICE_OPERATOR, 0);
  const int32_t live = d->user_live[0];
  for (int32_t k = 0; k < 64; ++k) {
    const float h = k == 1 ? 1.0f : 0.0f;
    CHECK(le_engine_set_instrument_device_param(
              e, 0, LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + k), h) == LE_OK);
    values[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + k)] = h;
  }
  CHECK(atomic_load(&d->user_slot[0]) == (uint32_t)(2 | (1 - live)));
  opr_init(&built);
  le_operator_set_values(&built, values);
  CHECK(memcmp(d->user_tables[0][1 - live], built.user_tables[0][built.user_live[0]],
               sizeof(float) * LE_OPERATOR_WAVE_FLOATS) == 0);
  drift_run(e, N, 64, 0, l, r);
  CHECK(d->user_live[0] == 1 - live);
  CHECK(opr_component(l + N / 2, N / 2, 2.0 * opr_note_hz(48)) > 0.9);
  /* every parameter at once: the third harmonic alone, and the same note */
  values[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 1)] = 0.0f;
  values[LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + 2)] = 1.0f;
  CHECK(le_engine_set_instrument_device_params(e, 0, values) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  CHECK(le_operator_active(d) == 1 && d->user_live[0] == live);
  CHECK(opr_component(l + N / 2, N / 2, 3.0 * opr_note_hz(48)) > 0.9);
  /* a NaN refuses them all, and a slot without a device takes none */
  values[LE_OPERATOR_VOLUME] = NAN;
  CHECK(le_engine_set_instrument_device_params(e, 0, values) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_params(e, 0, NULL) == LE_ERR_INVALID);
  values[LE_OPERATOR_VOLUME] = 1.0f;
  CHECK(le_engine_set_instrument_device_params(e, 1, values) == LE_ERR_NO_INSTRUMENT);
  le_engine_destroy(e);
}

/* A parameter reaches the device and is clamped; switching to Drift and
 * back ends each device in turn; bad parameters are refused. */
static void test_engine_operator_params_and_switching(void) {
  printf("test_engine_operator_params_and_switching\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_OPERATOR, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 1, 60, 100) == LE_OK);
  drift_run(e, 256, 64, 1, NULL, NULL);
  CHECK(le_operator_active(eng_op(e, 1)) == 1);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_OPERATOR_ALGORITHM, 99.0f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_op(e, 1)->values[LE_OPERATOR_ALGORITHM] == 10.0f);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_OPERATOR_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_OPERATOR_VOLUME, NAN) == LE_ERR_INVALID);
  /* Drift ends Operator */
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[1] == LE_INST_DEVICE_DRIFT);
  CHECK(le_operator_active(eng_op(e, 1)) == 0 && le_operator_fading(eng_op(e, 1)) == 0);
  /* a Drift parameter past Drift's count is refused, Operator's taken */
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_DRIFT_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_OPERATOR, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_DRIFT_PARAMS, 0.0f) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

/* MIDI routed to an Operator slot plays it; sustain holds it; Cut fades
 * it. */
static void test_engine_operator_midi(void) {
  printf("test_engine_operator_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_OPERATOR, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 2, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_operator_active(eng_op(e, 2)) == 1);
  ins_send(&cap, 0xB0, 64, 127);
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_op(e, 2)->voices[0].state == 3); /* sustained */
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_op(e, 2)->voices[0].state == 2 || eng_op(e, 2)->voices[0].state == 0);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 4800, 64, 2, NULL, NULL);
  CHECK(le_operator_active(eng_op(e, 2)) == 0 && le_operator_fading(eng_op(e, 2)) == 0);
  le_engine_destroy(e);
}

static int32_t gap_operator_on(void* d, uint32_t o, int32_t n, int32_t v, int c) {
  return le_operator_note_on(d, o, n, v, c);
}
static void gap_operator_off(void* d, uint32_t o) { le_operator_note_off(d, o); }
static void gap_operator_render(void* d, float* l, float* r, int32_t n) {
  le_operator_render(d, l, r, n);
}
static void* gap_operator_inst(le_engine* e) { return eng_op(e, 1); }
static int32_t gap_operator_silent(const void* d) {
  return le_operator_active(d) == 0 && le_operator_fading(d) == 0;
}

/* Operator with its free-running LFO (Retrigger off) on oscillator A's
 * pitch. */
static void test_engine_operator_idle_slot_keeps_time(void) {
  printf("test_engine_operator_idle_slot_keeps_time\n");
  static float values[LE_OPERATOR_PARAMS];
  for (int p = 0; p < LE_OPERATOR_PARAMS; ++p) values[p] = le_operator_default(p);
  values[LE_OPERATOR_OP(0, LE_OPERATOR_OP_LFO_ON)] = 1.0f;
  values[LE_OPERATOR_LFO_ON] = 1.0f;
  values[LE_OPERATOR_LFO_RETRIGGER] = 0.0f;
  values[LE_OPERATOR_LFO_RANGE] = 0.0f;
  values[LE_OPERATOR_LFO_RATE] = 60.0f;
  values[LE_OPERATOR_LFO_AMOUNT] = 1.0f;
  CHECK(le_operator_init(&g_opr, INS_SR) == 0);
  le_operator_set_values(&g_opr, values);
  le_operator_set_voice_limit(&g_opr, 32);
  const gap_device ref = {&g_opr, gap_operator_on, gap_operator_off, gap_operator_render};
  gap_check(LE_INST_DEVICE_OPERATOR, values, ref, gap_operator_inst, gap_operator_silent);
}

static void run_operator_tests(void) {
  test_operator_sine_level();
  test_operator_kernel_order();
  test_operator_sine_table_rounding();
  test_operator_lfo_reverses_phase();
  test_operator_lfo_volume_tick();
  test_operator_antialias_saw();
  test_operator_modulators_fade_with_carriers();
  test_operator_every_wave_and_algorithm();
  test_operator_fm_depth();
  test_operator_tone_route_accumulates();
  test_operator_noise_looped_table();
  test_operator_feedback_only_on_unmodulated();
  test_operator_envelope_slopes();
  test_operator_spread_pair();
  test_operator_voices();
  test_operator_block_size_invariant();
  test_operator_velocity_route();
  test_operator_route_once();
  test_operator_lfo_rate_routes_bounded();
  test_operator_user_wave();
  test_operator_filter_and_shaper();
  test_operator_circuits_bounded();
  test_operator_circuit_digests();
  test_operator_glide_new_voice();
  test_operator_pitch_env_switched_mid_note();
  test_operator_tuning_follows_mid_note();
  test_operator_bend_transpose_mid_note();
  test_operator_filter_route_follows_controller();
  test_operator_wave_and_on_mid_note();
  test_operator_algorithm_mid_note();
  test_operator_pitch_env_copy_switched();
  test_operator_user_wave_handover();
  test_operator_phase_wraps();
  test_operator_table_pick_wraps();
  test_operator_longest_envelope();
  test_operator_no_contraction();
  test_operator_default_user_waves();
  test_operator_controllers_rest();
  test_operator_voice_bookkeeping();
  test_operator_steal_waits();
  test_operator_sustained_while_waiting();
  test_operator_strict_fits();
  test_operator_round8_fits();
  test_operator_round10_fits();
  test_engine_operator_slot_matches_offline();
  test_engine_operator_idle_slot_keeps_time();
  test_engine_operator_params_and_switching();
  test_engine_operator_user_wave_built_when_set();
  test_engine_operator_midi();
}
