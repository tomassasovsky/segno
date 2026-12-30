/* SEG-109 P3: the Drift device. Its own module first (drift_voice.c, driven
 * directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_instruments.h (ins_* helpers) and
 * bench/alias_spectrum.h; SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these with the
 * instrument tests. */

#include "drift_voice.h"

/* Slot k's Drift instance in engine e. */
static le_drift* eng_drift(le_engine* e, int32_t k) {
  return (le_drift*)le_instruments_device(e, LE_INST_DEVICE_DRIFT, k);
}

#define DRIFT_SR 48000

static le_drift g_drift;

static void drift_init(le_drift* d, int32_t sr) { CHECK(le_drift_init(d, sr) == 0); }

/* Sets one parameter, the others as they are. */
static void drift_set(le_drift* d, int32_t p, float v) {
  float vals[LE_DRIFT_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_drift_set_values(d, vals);
}

static float drift_peak(const float* x, int32_t n) {
  float p = 0.0f;
  for (int32_t i = 0; i < n; ++i) p = fabsf(x[i]) > p ? fabsf(x[i]) : p;
  return p;
}

static float drift_hz(int32_t note) { return 440.0f * exp2f((note - 69) / 12.0f); }

static int drift_finite(const float* x, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    if (!isfinite(x[i])) return 0;
  }
  return 1;
}

/* Every oscillator type through both filters renders finite, audible
 * stereo with headroom. */
static void test_drift_every_type_renders(void) {
  printf("test_drift_every_type_renders\n");
  enum { N = 9600 };
  static float l[N], r[N];
  for (int ft = 0; ft < 2; ++ft) {
    for (int t1 = 0; t1 < 7; ++t1) {
      for (int t2 = 0; t2 < 5; t2 += 2) {
        drift_init(&g_drift, DRIFT_SR);
        drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, (float)ft);
        drift_set(&g_drift, LE_DRIFT_OSC1_TYPE, (float)t1);
        drift_set(&g_drift, LE_DRIFT_OSC2_TYPE, (float)t2);
        drift_set(&g_drift, LE_DRIFT_OSC1_SHAPE, 0.6f);
        drift_set(&g_drift, LE_DRIFT_FILTER_RES, 0.8f);
        CHECK(le_drift_note_on(&g_drift, 1, 57, 110, 0) == 0);
        le_drift_render(&g_drift, l, r, N);
        CHECK(drift_finite(l, N) && drift_finite(r, N));
        CHECK(drift_peak(l, N) > 0.005f);
        CHECK(drift_peak(l, N) < 2.0f);
      }
    }
  }
}

/* Resonance modulated past 1 (here velocity through the matrix, to 1.3)
 * self-oscillates on both filter types with both oscillators and the noise
 * off (filter I's own noise starts it, filter II's start-up kick), and
 * stays bounded. */
static void test_drift_filter_self_oscillates(void) {
  printf("test_drift_filter_self_oscillates\n");
  enum { N = 48000 };
  static float l[N], r[N];
  for (int ft = 0; ft < 2; ++ft) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, (float)ft);
    drift_set(&g_drift, LE_DRIFT_OSC1_ON, 0.0f);
    drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
    drift_set(&g_drift, LE_DRIFT_FILTER_RES, 1.01f);
    drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 2000.0f); /* below the guard */
    drift_set(&g_drift, LE_DRIFT_MATRIX_SOURCE1, 4.0f); /* Velocity */
    drift_set(&g_drift, LE_DRIFT_MATRIX_TARGET1, 7.0f); /* LP Resonance */
    drift_set(&g_drift, LE_DRIFT_MATRIX_AMOUNT1, 1.0f);
    CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
    le_drift_render(&g_drift, l, r, N);
    CHECK(drift_finite(l, N));
    CHECK(drift_peak(l + N / 2, N / 2) > 0.005f);
    CHECK(drift_peak(l, N) < 4.0f);
  }
}

/* The band-limited oscillators alias far less than their naive forms would:
 * a 2.4 kHz tone on an FFT bin at 48 kHz, around the filters. */
static double drift_alias_db(int32_t type) {
  enum { WIN = 8192, SETTLE = 4096 };
  static float l[WIN + SETTLE], r[WIN + SETTLE];
  const int bin = 409; /* odd: 2398.7 Hz */
  const double hz = (double)bin * DRIFT_SR / WIN;
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
  drift_set(&g_drift, LE_DRIFT_OSC1_TYPE, (float)type);
  drift_set(&g_drift, LE_DRIFT_OSC1_GAIN, 1.0f);
  drift_set(&g_drift, LE_DRIFT_FILTER_OSC1_THROUGH, 0.0f); /* around the filters */
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
  drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.0f);
  drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 1.0f);
  drift_set(&g_drift, LE_DRIFT_PITCH_BEND_RANGE, 2.0f);
  /* note 74 (587.3 Hz) two octaves up: the bend finishes the tuning */
  drift_set(&g_drift, LE_DRIFT_OSC1_TRANSPOSE, 2.0f);
  const double base = 440.0 * pow(2.0, (74.0 - 69.0) / 12.0) * 4.0;
  le_drift_expression(&g_drift, LE_SYNTH_BEND, (float)(6.0 * log2(hz / base)));
  CHECK(le_drift_note_on(&g_drift, 1, 74, 127, 0) == 0);
  le_drift_render(&g_drift, l, r, WIN + SETTLE);
  return alias_analyze(l + SETTLE, WIN, DRIFT_SR, bin, NULL).alias_db;
}

static void test_drift_oscillators_band_limited(void) {
  printf("test_drift_oscillators_band_limited\n");
  /* Measured on macOS arm64 at 2026-11-25: Saw -32.3, Rectangle -36.3,
   * Shark Tooth -34.8, Pulse -30.1, Triangle -58.3 dB; the limits keep 4 dB
   * of that */
  static const struct { int32_t type; double most; } kinds[] = {
      {4, -28.0}, {6, -32.0}, {2, -30.0}, {5, -26.0}, {1, -54.0}};
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    const double alias = drift_alias_db(kinds[k].type);
    printf("  type %d: alias %.1f dB\n", kinds[k].type, alias);
    CHECK(alias < kinds[k].most);
  }
}

/* A lane of the device: voice i is lane i % 4 of block i / 4. */
static le_drift_lane* drift_lane(le_drift* d, int32_t i) {
  return &d->blocks[i / LE_DRIFT_LANES].lane[i % LE_DRIFT_LANES];
}

/* Attack rises linearly to 1 over its time, decay settles at Sustain, and a
 * release ends the voice once it falls below -60 dB: from Sustain 0.3, at
 * 0.25 s x ln(300) / ln(1000), 0.206 s. */
static void test_drift_envelope_shapes(void) {
  printf("test_drift_envelope_shapes\n");
  static float l[DRIFT_SR], r[DRIFT_SR];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.1f);
  drift_set(&g_drift, LE_DRIFT_ENV1_DECAY, 0.2f);
  drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 0.3f);
  drift_set(&g_drift, LE_DRIFT_ENV1_RELEASE, 0.25f);
  le_drift_render(&g_drift, l, r, 64); /* the values reach the chunk grid */
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  const le_drift_lane* v = drift_lane(&g_drift, 0);
  le_drift_render(&g_drift, l, r, 2400);
  CHECK(fabsf(v->env[0] - 0.5f) < 0.01f);
  le_drift_render(&g_drift, l, r, 2400);
  CHECK(v->env[0] > 0.99f);
  le_drift_render(&g_drift, l, r, 9600); /* the decay's time */
  CHECK(fabsf(v->env[0] - 0.3f) < 0.001f);
  le_drift_note_off(&g_drift, 1);
  le_drift_render(&g_drift, l, r, 9400);
  CHECK(le_drift_active(&g_drift) == 1); /* 0.196 s: still releasing */
  le_drift_render(&g_drift, l, r, 1000);
  CHECK(le_drift_active(&g_drift) == 0); /* 0.217 s: ended */
}

/* The same notes and parameter changes render the same samples at any
 * block size: parameters land on the 32-frame grid. */
static void test_drift_block_size_invariant(void) {
  printf("test_drift_block_size_invariant\n");
  enum { N = 6000 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static const int32_t blocks[] = {N, 1, 37, 256};
  for (int b = 0; b < 4; ++b) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 3.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_AMOUNT, 1.0f);
    drift_set(&g_drift, LE_DRIFT_FILTER_MOD_AMOUNT2, 0.3f);
    CHECK(le_drift_note_on(&g_drift, 1, 52, 90, 0) == 0);
    float* ol = b == 0 ? ref_l : l;
    float* orr = b == 0 ? ref_r : r;
    for (int32_t done = 0; done < N;) {
      int32_t n = N - done < blocks[b] ? N - done : blocks[b];
      if (done < 3000 && done + n > 3000) n = 3000 - done; /* change at 3000 */
      if (done == 3000) drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 600.0f);
      le_drift_render(&g_drift, ol + done, orr + done, n);
      done += n;
    }
    if (b > 0) {
      CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
      CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    }
  }
}

/* Poly takes a voice a note, Stereo two, Unison four (panned apart), Mono
 * four for its one note; Mono returns to the held note under the released
 * one, without a new attack when Legato is on. */
static void test_drift_voice_modes(void) {
  printf("test_drift_voice_modes\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const int32_t per_note[4] = {1, 4, 2, 4};
  for (int32_t mode = 0; mode < 4; ++mode) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_VOICE_MODE, (float)mode);
    drift_set(&g_drift, LE_DRIFT_UNISON_DEPTH, 1.0f);
    drift_set(&g_drift, LE_DRIFT_STEREO_DEPTH, 1.0f);
    drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.5f); /* the Stereo pair differs */
    CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
    CHECK(le_drift_note_on(&g_drift, 2, 64, 100, 0) == 0);
    le_drift_render(&g_drift, l, r, N);
    CHECK(le_drift_active(&g_drift) == (mode == 1 ? 4 : 2 * per_note[mode]));
    double side = 0.0;
    for (int32_t i = 0; i < N; ++i) side += fabs((double)l[i] - r[i]);
    if (mode >= 2) {
      CHECK(side > 1.0);
    } else {
      CHECK(side == 0.0);
    }
  }
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_LEGATO, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, N);
  CHECK(le_drift_note_on(&g_drift, 2, 67, 100, 0) == 0);
  CHECK(g_drift.mono_current == 67);
  le_drift_render(&g_drift, l, r, 32);
  CHECK(drift_lane(&g_drift, 0)->env_stage[0] == 2.0f); /* legato: no new attack */
  le_drift_note_off(&g_drift, 2);
  CHECK(g_drift.mono_current == 60);
  CHECK(le_drift_held(&g_drift, 1));
  le_drift_note_off(&g_drift, 1);
  CHECK(!le_drift_held(&g_drift, 1));
  le_drift_render(&g_drift, l, r, 32);
  CHECK(drift_lane(&g_drift, 0)->env_stage[0] == 0.0f); /* releasing */
}

/* Nine notes on eight voices steal the oldest; a restrike from one origin
 * lets go of its last note; a note its origin already sounds reuses its
 * voice. */
static void test_drift_allocation(void) {
  printf("test_drift_allocation\n");
  static float l[256], r[256];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_COUNT, 1.0f); /* 8 voices */
  for (uint32_t k = 0; k < 9; ++k) {
    CHECK(le_drift_note_on(&g_drift, 10 + k, 40 + (int32_t)k, 100, 0) == 0);
  }
  le_drift_render(&g_drift, l, r, 256);
  CHECK(le_drift_active(&g_drift) == 8);
  CHECK(g_drift.stolen == 1);
  CHECK(!le_drift_held(&g_drift, 10)); /* the oldest went */
  CHECK(le_drift_held(&g_drift, 18));
  CHECK(g_drift.slots[0].note == 48); /* on the oldest's voice */
  drift_init(&g_drift, DRIFT_SR);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 32);
  CHECK(le_drift_note_on(&g_drift, 1, 62, 100, 0) == 0); /* 60 rings on */
  CHECK(g_drift.slots[0].held == 0 && g_drift.slots[1].held == 1);
  CHECK(le_drift_note_on(&g_drift, 1, 62, 100, 0) == 0); /* 62 sounds: reused */
  CHECK(le_drift_active(&g_drift) == 2);
  CHECK(le_drift_held(&g_drift, 1));
  /* a chord's notes share an origin: each keeps its own voice */
  CHECK(le_drift_note_on(&g_drift, 3, 70, 100, 0) == 0);
  CHECK(le_drift_note_on(&g_drift, 3, 74, 100, 1) == 0);
  CHECK(le_drift_active(&g_drift) == 4);
  le_drift_note_off(&g_drift, 3);
  CHECK(!le_drift_held(&g_drift, 3));
  /* a note after the last one fell silent takes the same voice again */
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_ENV1_RELEASE, 0.01f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  CHECK(le_drift_note_on(&g_drift, 2, 64, 100, 0) == 0);
  le_drift_note_off(&g_drift, 1);
  le_drift_note_off(&g_drift, 2);
  le_drift_render(&g_drift, l, r, 256);
  le_drift_render(&g_drift, l, r, 256);
  CHECK(le_drift_note_on(&g_drift, 3, 67, 100, 0) == 0);
  CHECK(g_drift.slots[1].note == 67 && g_drift.last_slot == 1);
}

/* Sustain holds released notes until its last contributor lets go; Cut
 * fades everything in 1 ms and drops sustain; a release by port drops only
 * that port's notes and sustain. */
static void test_drift_sustain_cut_and_release_matching(void) {
  printf("test_drift_sustain_cut_and_release_matching\n");
  static float l[4800], r[4800];
  drift_init(&g_drift, DRIFT_SR);
  CHECK(le_drift_sustain(&g_drift, 100, 1) == 0);
  CHECK(le_drift_sustain(&g_drift, 101, 1) == 0);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_note_off(&g_drift, 1);
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(le_drift_active(&g_drift) == 1);
  CHECK(g_drift.slots[0].sustained == 1 && drift_lane(&g_drift, 0)->gate == 1.0f);
  CHECK(le_drift_sustain(&g_drift, 100, 0) == 0);
  CHECK(g_drift.slots[0].sustained == 1);
  CHECK(le_drift_sustain(&g_drift, 101, 0) == 0);
  CHECK(g_drift.slots[0].sustained == 0 && drift_lane(&g_drift, 0)->gate == 0.0f);
  CHECK(le_drift_note_on(&g_drift, 2, 64, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 32);
  le_drift_cut(&g_drift);
  CHECK(le_drift_active(&g_drift) == 0);
  CHECK(le_drift_fading(&g_drift) >= 1);
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(le_drift_fading(&g_drift) == 0);
  CHECK(drift_peak(l + 480, 4320) == 0.0f);
  drift_init(&g_drift, DRIFT_SR);
  CHECK(le_drift_note_on(&g_drift, 0x01000005u, 60, 100, 0) == 0); /* port 1 */
  CHECK(le_drift_note_on(&g_drift, 0x02000005u, 64, 100, 0) == 0); /* port 2 */
  le_drift_release_matching(&g_drift, 0xFF000000u, 0x01000000u);
  CHECK(!le_drift_held(&g_drift, 0x01000005u));
  CHECK(le_drift_held(&g_drift, 0x02000005u));
}

/* A Voice Mode change resets every voice (as Live's does): held notes stop
 * at once, and Mono's stack starts empty. */
static void test_drift_mode_change_resets_voices(void) {
  printf("test_drift_mode_change_resets_voices\n");
  static float l[9600], r[9600];
  drift_init(&g_drift, DRIFT_SR);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  CHECK(le_drift_note_on(&g_drift, 2, 64, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 64);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f); /* Mono */
  le_drift_render(&g_drift, l, r, 64);
  CHECK(le_drift_active(&g_drift) == 0);
  CHECK(!le_drift_held(&g_drift, 1) && !le_drift_held(&g_drift, 2));
  CHECK(le_drift_note_on(&g_drift, 3, 60, 100, 0) == 0);
  CHECK(g_drift.mono_n == 1);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 0.0f);
  le_drift_render(&g_drift, l, r, 64);
  CHECK(g_drift.mono_n == 0 && !le_drift_held(&g_drift, 3));
  CHECK(le_drift_active(&g_drift) == 0);
}

/* A retriggered attack rises from the level it starts at over the whole
 * Attack time. */
static void test_drift_retriggered_attack_keeps_its_time(void) {
  printf("test_drift_retriggered_attack_keeps_its_time\n");
  static float l[DRIFT_SR], r[DRIFT_SR];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  const le_drift_lane* v = drift_lane(&g_drift, 0);
  le_drift_render(&g_drift, l, r, DRIFT_SR / 2);
  CHECK(fabsf(v->env[0] - 0.5f) < 0.01f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0); /* restrike */
  le_drift_render(&g_drift, l, r, DRIFT_SR / 4);
  CHECK(fabsf(v->env[0] - 0.625f) < 0.01f); /* 0.5 + 0.5 / 4 */
  le_drift_render(&g_drift, l, r, DRIFT_SR * 3 / 4 - 100);
  CHECK(v->env_stage[0] == 1.0f);
  le_drift_render(&g_drift, l, r, 200);
  CHECK(v->env_stage[0] == 2.0f); /* the top at 1 s, not 0.5 s */
}

/* The LFO's rate modes in their stored order (Freq, Time, Ratio, Sync),
 * the Sync divisions slowest first, and Retrigger's start phase. */
static void test_drift_lfo_rate_modes(void) {
  printf("test_drift_lfo_rate_modes\n");
  static float l[12000], r[12000];
  static const struct {
    int32_t mode, sync;
    float time, ratio, cycles; /* cycles over 0.25 s at note 69 */
  } k[] = {
      {1, 0, 0.5f, 1.0f, 0.5f},   /* Time 0.5 s: 2 Hz */
      {3, 12, 1.0f, 1.0f, 0.5f},  /* Sync 1 beat at 120 BPM: 2 Hz */
      {3, 6, 1.0f, 1.0f, 0.125f}, /* 4 beats */
      {2, 0, 1.0f, 0.25f, 27.5f}, /* Ratio 0.25 of 440 Hz */
  };
  for (size_t i = 0; i < sizeof(k) / sizeof(k[0]); ++i) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_RETRIGGER, 1.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_MODE, (float)k[i].mode);
    drift_set(&g_drift, LE_DRIFT_LFO_TIME, k[i].time);
    drift_set(&g_drift, LE_DRIFT_LFO_RATIO, k[i].ratio);
    drift_set(&g_drift, LE_DRIFT_LFO_SYNCED_RATE, (float)k[i].sync);
    le_drift_render(&g_drift, l, r, 32); /* the values apply from a chunk */
    CHECK(le_drift_note_on(&g_drift, 1, 69, 100, 0) == 0);
    const le_drift_lane* v = drift_lane(&g_drift, 0);
    CHECK(v->lfo_ph == 0.25f); /* a sine restarts at its peak */
    le_drift_render(&g_drift, l, r, 12000);
    const float want = fmodf(0.25f + k[i].cycles, 1.0f);
    CHECK(fabsf(v->lfo_ph - want) < 0.01f);
  }
}

/* Shark Tooth: a triangle with a narrow falling ramp at shape 0, a falling
 * saw at shape 1 (and past it), around the filters. */
static void test_drift_shark_tooth_shape(void) {
  printf("test_drift_shark_tooth_shape\n");
  static float l[DRIFT_SR], r[DRIFT_SR];
  static const float shapes[] = {0.0f, 1.0f, 1.5f};
  for (size_t i = 0; i < sizeof(shapes) / sizeof(shapes[0]); ++i) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_OSC1_TYPE, 2.0f);
    drift_set(&g_drift, LE_DRIFT_OSC1_SHAPE, shapes[i] > 1.0f ? 1.0f : shapes[i]);
    drift_set(&g_drift, LE_DRIFT_MATRIX_SOURCE1, (float)LE_DRIFT_SRC_VELOCITY);
    drift_set(&g_drift, LE_DRIFT_MATRIX_TARGET1, (float)LE_DRIFT_TGT_OSC1_SHAPE);
    drift_set(&g_drift, LE_DRIFT_MATRIX_AMOUNT1, shapes[i] > 1.0f ? 1.0f : 0.0f);
    drift_set(&g_drift, LE_DRIFT_FILTER_OSC1_THROUGH, 0.0f);
    drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
    drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.0f);
    drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 1.0f);
    drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
    le_drift_render(&g_drift, l, r, 32);
    CHECK(le_drift_note_on(&g_drift, 1, 57, 127, 0) == 0);
    le_drift_render(&g_drift, l, r, 4800);
    le_drift_render(&g_drift, l, r, DRIFT_SR);
    int32_t falls = 0;
    for (int32_t f = 1; f < DRIFT_SR; ++f) falls += l[f] < l[f - 1];
    if (shapes[i] >= 1.0f) {
      CHECK(falls > DRIFT_SR * 9 / 10);
    } else {
      CHECK(falls > DRIFT_SR * 4 / 10 && falls < DRIFT_SR * 6 / 10);
    }
  }
}

/* With Reset Oscillator Phase off a voice keeps the phase its last note
 * left; on, a silent voice starts at 0. */
static void test_drift_reset_phase(void) {
  printf("test_drift_reset_phase\n");
  static float l[9600], r[9600];
  for (int reset = 0; reset < 2; ++reset) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_RESET_OSC_PHASE, (float)reset);
    drift_set(&g_drift, LE_DRIFT_ENV1_RELEASE, 0.01f);
    CHECK(le_drift_note_on(&g_drift, 1, 61, 100, 0) == 0);
    le_drift_render(&g_drift, l, r, 1000);
    le_drift_note_off(&g_drift, 1);
    le_drift_render(&g_drift, l, r, 9600);
    CHECK(le_drift_active(&g_drift) == 0);
    const le_drift_lane* v = drift_lane(&g_drift, 0);
    const float left_at = v->ph[0];
    CHECK(left_at != 0.0f);
    CHECK(le_drift_note_on(&g_drift, 2, 66, 100, 0) == 0);
    CHECK(g_drift.slots[0].note == 66);
    CHECK(v->ph[0] == (reset ? 0.0f : left_at));
  }
}

/* With Reset Oscillator Phase on, a note struck on a sounding voice (here
 * Mono legato) waits while the voice falls silent in about 1 ms, then
 * starts at phase 0 with a new attack, its glide running on; with it off
 * the legato note only changes pitch. */
static void test_drift_reset_phase_restart_waits(void) {
  printf("test_drift_reset_phase_restart_waits\n");
  static float l[4800], r[4800];
  for (int reset = 0; reset < 2; ++reset) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
    drift_set(&g_drift, LE_DRIFT_LEGATO, 1.0f);
    drift_set(&g_drift, LE_DRIFT_GLIDE, 0.5f);
    drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
    drift_set(&g_drift, LE_DRIFT_RESET_OSC_PHASE, (float)reset);
    CHECK(le_drift_note_on(&g_drift, 1, 48, 100, 0) == 0);
    le_drift_render(&g_drift, l, r, 4800);
    CHECK(le_drift_note_on(&g_drift, 2, 60, 100, 0) == 0);
    const le_drift_lane* v = drift_lane(&g_drift, 0);
    CHECK(v->pending == reset);
    le_drift_render(&g_drift, l, r, 40); /* 0.83 ms: still falling */
    CHECK(v->pending == reset);
    if (reset) CHECK(v->env[0] < 0.01f && v->env[0] > 0.001f);
    le_drift_render(&g_drift, l, r, 20); /* 1.25 ms: restarted */
    CHECK(v->pending == 0);
    CHECK(v->env_stage[0] == (reset ? 1.0f : 2.0f)); /* a new attack, or legato */
    if (reset) CHECK(v->ph[0] < 60.0f * 262.0f / DRIFT_SR);
    CHECK(v->hz_glide > drift_hz(48) && v->hz_glide < drift_hz(60)); /* gliding */
  }
}

/* Glide (Mono, a second key held) moves evenly in hertz: the distance to
 * the new note falls to -60 dB in the Glide time, 1/e of it in
 * Glide / ln(1000). */
static void test_drift_glide_in_hertz(void) {
  printf("test_drift_glide_in_hertz\n");
  static float l[13896], r[13896];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_LEGATO, 1.0f);
  drift_set(&g_drift, LE_DRIFT_GLIDE, 2.0f);
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 48, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 480);
  CHECK(le_drift_note_on(&g_drift, 2, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 13896); /* 2 / ln(1000) s */
  const float lo = drift_hz(48), hi = drift_hz(60);
  const float left = (hi - drift_lane(&g_drift, 0)->hz_glide) / (hi - lo);
  CHECK(fabsf(left - 0.3679f) < 0.01f);
}

/* The first chunk rendered resets the voice blocks: a free-running LFO
 * (Retrigger off) starts at its shape's start phase and runs while the
 * voices are idle, in Ratio mode at Ratio x the never-played voices'
 * step of 0.01. */
static void test_drift_block_reset_lfo_phase(void) {
  printf("test_drift_block_reset_lfo_phase\n");
  static float l[480], r[480];
  for (int ratio = 0; ratio < 2; ++ratio) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_LFO_MODE, ratio ? 2.0f : 0.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_SHAPE, 2.0f); /* a saw: starts at 0.5 */
    drift_set(&g_drift, LE_DRIFT_LFO_RATE, 2.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_RATIO, 0.25f);
    le_drift_render(&g_drift, l, r, 480);
    const float cycles = ratio ? 0.25f * 0.01f * 480.0f : 2.0f * 0.01f;
    const float want = fmodf(0.5f + cycles, 1.0f);
    CHECK(fabsf(drift_lane(&g_drift, 5)->lfo_ph - want) < 0.002f);
  }
}

/* Filter II starts a voice at rest: with every source off, a note through
 * it stays silent. A retriggered Sample & Hold starts on a drawn value. */
static void test_drift_filter2_starts_at_rest(void) {
  printf("test_drift_filter2_starts_at_rest\n");
  static float l[4800], r[4800];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_OSC1_ON, 0.0f);
  drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(drift_peak(l, 4800) < 1e-4f);
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_LFO_SHAPE, 5.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_RETRIGGER, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
  CHECK(drift_lane(&g_drift, 0)->lfo_b != 0.0f);
}

/* Drift Depth: each voice's offsets come from the preset's SerialNumber
 * (an mt19937 seeded with it), and a key from C1 to B5 blends toward its
 * own tuning. At w = depth / 0.58 = 1, serial 0's voice 0 sits +2.48
 * cents sharp on osc 1 and +0.21 more on osc 2, and serials 2217915 and
 * 8388607 put voice 0 at -11.79 and -3.90 (Live's renders, rounds 17 and
 * 20); key 59 adds +12.98 (Live's table), keys outside C1..B5 nothing. */
static void test_drift_depth_offsets(void) {
  printf("test_drift_depth_offsets\n");
  static float l[32], r[32];
  static const struct { float serial, voice0; } k[] = {
      {0.0f, 2.48f}, {2217915.0f, -11.79f}, {8388607.0f, -3.90f}};
  for (int i = 0; i < 3; ++i) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.58f);
    drift_set(&g_drift, LE_DRIFT_SERIAL_NUMBER, k[i].serial);
    le_drift_render(&g_drift, l, r, 32);
    const le_drift_lane* v = drift_lane(&g_drift, 0);
    CHECK(fabsf(1200.0f * log2f(v->drift1) - k[i].voice0) < 0.01f);
    if (i == 0) CHECK(fabsf(1200.0f * log2f(v->drift2 / v->drift1) - 0.21f) < 0.01f);
  }
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.58f);
  CHECK(le_drift_note_on(&g_drift, 1, 59, 100, 0) == 0);
  CHECK(fabsf(100.0f * (drift_lane(&g_drift, 0)->note_target - 59.0f) - 12.98f) < 0.02f);
  CHECK(le_drift_note_on(&g_drift, 2, 84, 100, 0) == 0);
  CHECK(drift_lane(&g_drift, 1)->note_target == 84.0f);
  /* Unison's first lane is the sharpest, panned left */
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 3.0f);
  drift_set(&g_drift, LE_DRIFT_UNISON_DEPTH, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  CHECK(drift_lane(&g_drift, 0)->ratio1 > drift_lane(&g_drift, 3)->ratio1);
  CHECK(g_drift.unison_gain[0][0] > g_drift.unison_gain[0][1]);
}

/* Sample & Hold changes its value only at half-cycle boundaries (twice per
 * cycle), while its generator steps every sample: 100 Hz over 0.1 s holds
 * 20 values after the first, each in -1..1. */
static void test_drift_sample_hold_steps(void) {
  printf("test_drift_sample_hold_steps\n");
  static float l[1], r[1];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_LFO_SHAPE, 5.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_MODE, 0.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_RATE, 100.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_AMOUNT, 1.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_RETRIGGER, 1.0f);
  le_drift_render(&g_drift, l, r, 1);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  const le_drift_lane* v = drift_lane(&g_drift, 0);
  float last = v->lfo_b;
  const uint32_t gy = v->lfo_y;
  int changes = 0;
  const int n = DRIFT_SR / 10;
  for (int i = 0; i < n; ++i) {
    le_drift_render(&g_drift, l, r, 1);
    CHECK(v->lfo_b >= -1.0f && v->lfo_b < 1.0f);
    if (v->lfo_b != last) ++changes;
    last = v->lfo_b;
  }
  CHECK(changes >= 19 && changes <= 21);
  CHECK(v->lfo_y != gy);
}

/* An LFO in Ratio mode routed to pitch moves the oscillators' phase, not
 * their frequency: the phase accumulators run as without it. In Freq mode
 * the same routing is vibrato and they do not. The cycling envelope in
 * Ratio mode is phase modulation too (run 3). */
static void test_drift_ratio_lfo_is_phase_modulation(void) {
  printf("test_drift_ratio_lfo_is_phase_modulation\n");
  static float l[4800], r[4800];
  float ph[4];
  for (int run = 0; run < 4; ++run) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_LFO_MODE, run == 2 ? 0.0f : 2.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_RATE, 7.0f);
    drift_set(&g_drift, LE_DRIFT_LFO_RATIO, 2.375f);
    drift_set(&g_drift, LE_DRIFT_LFO_AMOUNT, 1.0f);
    drift_set(&g_drift, LE_DRIFT_ENV2_CYCLING, 1.0f);
    drift_set(&g_drift, LE_DRIFT_CYC_MODE, 2.0f);
    drift_set(&g_drift, LE_DRIFT_CYC_RATIO, 3.0f);
    drift_set(&g_drift, LE_DRIFT_PITCH_MOD_SOURCE1,
              (float)(run == 3 ? LE_DRIFT_SRC_ENV2 : LE_DRIFT_SRC_LFO));
    drift_set(&g_drift, LE_DRIFT_PITCH_MOD_AMOUNT1, run == 0 ? 0.0f : 0.5f);
    le_drift_render(&g_drift, l, r, 32);
    CHECK(le_drift_note_on(&g_drift, 1, 48, 100, 0) == 0);
    le_drift_render(&g_drift, l, r, 4800);
    ph[run] = drift_lane(&g_drift, 0)->ph[0];
  }
  CHECK(fabsf(ph[1] - ph[0]) < 1e-3f);
  CHECK(fabsf(ph[2] - ph[0]) > 1e-2f);
  CHECK(fabsf(ph[3] - ph[0]) < 1e-3f);
}

/* Mono's four lanes play at 0, -12, -12 and -24 semitones: a Ratio-mode
 * LFO follows each lane's octave, and each lane keys as the note it
 * plays (log2(f / 440) / 10). */
static void test_drift_mono_lanes(void) {
  printf("test_drift_mono_lanes\n");
  static float l[480], r[480];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_MONO_DEPTH, 1.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_MODE, 2.0f);
  drift_set(&g_drift, LE_DRIFT_LFO_RATIO, 1.0f);
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
  le_drift_render(&g_drift, l, r, 32);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 480);
  const float top = drift_lane(&g_drift, 0)->lfo_inc;
  CHECK(top > 0.0f);
  CHECK(fabsf(drift_lane(&g_drift, 1)->lfo_inc - 0.5f * top) < 1e-6f);
  CHECK(fabsf(drift_lane(&g_drift, 3)->lfo_inc - 0.25f * top) < 1e-6f);
  CHECK(fabsf(drift_lane(&g_drift, 0)->key - (60.0f - 69.0f) / 120.0f) < 1e-4f);
  CHECK(fabsf(drift_lane(&g_drift, 1)->key - (48.0f - 69.0f) / 120.0f) < 1e-4f);
  CHECK(fabsf(drift_lane(&g_drift, 3)->key - (36.0f - 69.0f) / 120.0f) < 1e-4f);
}

/* The filters' input stage: a sine at Gain 0.5 passes clean, one at Gain
 * 1 clips its positive side first (-1.6 below, +0.8 above). */
static void test_drift_filter_input_clips_asymmetrically(void) {
  printf("test_drift_filter_input_clips_asymmetrically\n");
  static float l[9600], r[9600];
  float ratio[2];
  for (int k = 0; k < 2; ++k) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_OSC1_TYPE, 0.0f);
    drift_set(&g_drift, LE_DRIFT_OSC1_GAIN, k ? 1.0f : 0.5f);
    drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
    drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 20000.0f);
    drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.0f);
    drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 1.0f);
    le_drift_render(&g_drift, l, r, 32);
    CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
    le_drift_render(&g_drift, l, r, 9600);
    le_drift_render(&g_drift, l, r, 9600);
    float hi = 0.0f, lo = 0.0f;
    for (int32_t f = 0; f < 9600; ++f) {
      hi = l[f] > hi ? l[f] : hi;
      lo = l[f] < lo ? l[f] : lo;
    }
    ratio[k] = hi / -lo;
  }
  CHECK(fabsf(ratio[0] - 1.0f) < 0.02f);
  CHECK(ratio[1] < 0.95f);
}

/* Voices run in blocks of four: a silent voice in a running block keeps
 * turning its oscillators, one in an idle block does not; blocks that run
 * the same samples step their noise generators alike, while the voices of
 * one block differ. */
static void test_drift_voice_blocks(void) {
  printf("test_drift_voice_blocks\n");
  static float l[4800], r[4800];
  drift_init(&g_drift, DRIFT_SR);
  le_drift_render(&g_drift, l, r, 32);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0); /* voice 0, block 0 */
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(drift_lane(&g_drift, 1)->gate == 0.0f && drift_lane(&g_drift, 1)->ph[0] != 0.0f);
  CHECK(drift_lane(&g_drift, 4)->ph[0] == 0.0f);
  drift_init(&g_drift, DRIFT_SR);
  le_drift_render(&g_drift, l, r, 32);
  for (uint32_t k = 0; k < 5; ++k) {
    CHECK(le_drift_note_on(&g_drift, 1 + k, 50 + 2 * (int32_t)k, 100, 0) == 0);
  }
  CHECK(drift_lane(&g_drift, 4)->gate == 1.0f); /* the fifth note opened block 1 */
  le_drift_render(&g_drift, l, r, 480);
  CHECK(drift_lane(&g_drift, 0)->nz_y == drift_lane(&g_drift, 4)->nz_y);
  CHECK(drift_lane(&g_drift, 0)->nz_y != drift_lane(&g_drift, 1)->nz_y);
}

/* While a block runs, its silent voices run their whole chain: a voice
 * released below the threshold that freed it keeps falling while its
 * block runs; a block with nothing sounding stops. With Reset Oscillator
 * Phase on a note on a silent voice starts its low-pass from rest. */
static void test_drift_silent_voices_run(void) {
  printf("test_drift_silent_voices_run\n");
  static float l[4800], r[4800];
  for (int reset = 0; reset < 2; ++reset) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, 1.0f);
    drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 800.0f);
    drift_set(&g_drift, LE_DRIFT_RESET_OSC_PHASE, (float)reset);
    CHECK(le_drift_note_on(&g_drift, 1, 36, 100, 0) == 0); /* voice 0 */
    le_drift_render(&g_drift, l, r, 4800);
    le_drift_lane* v = drift_lane(&g_drift, 1);
    le_drift_ms2_state before[2];
    memcpy(before, v->ms2, sizeof(before));
    CHECK(le_drift_note_on(&g_drift, 2, 55, 100, 0) == 0); /* voice 1 */
    CHECK(g_drift.slots[1].note == 55);
    CHECK((memcmp(before, v->ms2, sizeof(before)) != 0) == reset);
  }
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 4.0f);
  drift_set(&g_drift, LE_DRIFT_ENV1_RELEASE, 0.1f);
  CHECK(le_drift_note_on(&g_drift, 1, 36, 100, 0) == 0); /* voice 0 holds */
  CHECK(le_drift_note_on(&g_drift, 2, 60, 100, 0) == 0); /* voice 1 */
  le_drift_render(&g_drift, l, r, 4800);
  le_drift_note_off(&g_drift, 2);
  const le_drift_lane* v = drift_lane(&g_drift, 1);
  for (int i = 0; i < 100 && v->env[0] > 0.001f; ++i) le_drift_render(&g_drift, l, r, 48);
  CHECK(le_drift_active(&g_drift) == 1);
  const float freed_at = v->env[0];
  le_drift_render(&g_drift, l, r, 480);
  CHECK(v->env[0] > 0.0f && v->env[0] < freed_at);
  le_drift_note_off(&g_drift, 1);
  le_drift_render(&g_drift, l, r, 4800);
  le_drift_render(&g_drift, l, r, 4800); /* voice 0 freed: block 0 stops */
  CHECK(le_drift_active(&g_drift) == 0);
  const float held = v->env[0];
  le_drift_render(&g_drift, l, r, 480);
  CHECK(v->env[0] == held && drift_peak(l, 480) == 0.0f);
}

/* In Mono a second key held glides; a key struck alone does not, even
 * after an earlier one ended. */
static void test_drift_mono_glides_only_held(void) {
  printf("test_drift_mono_glides_only_held\n");
  static float l[4800], r[4800];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_GLIDE, 0.1f);
  drift_set(&g_drift, LE_DRIFT_ENV1_RELEASE, 0.01f);
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 48, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(le_drift_note_on(&g_drift, 2, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 48);
  CHECK(drift_lane(&g_drift, 0)->hz_glide < drift_hz(60) - 1.0f);
  le_drift_note_off(&g_drift, 1);
  le_drift_note_off(&g_drift, 2);
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(le_drift_note_on(&g_drift, 3, 48, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 1);
  CHECK(fabsf(drift_lane(&g_drift, 0)->hz_glide - drift_hz(48)) < 0.01f);
}

/* Filter I's output saturates softly: through the open filter a sine at
 * Gain 1 against one at Gain 0.25 comes out lower than through filter II
 * (both share the input clip and the voice's output limit). */
static void test_drift_filter1_output_saturates(void) {
  printf("test_drift_filter1_output_saturates\n");
  static float l[9600], r[9600];
  float rms[2][2];
  for (int type = 0; type < 2; ++type) {
    for (int k = 0; k < 2; ++k) {
      drift_init(&g_drift, DRIFT_SR);
      drift_set(&g_drift, LE_DRIFT_OSC1_TYPE, 0.0f); /* sine */
      drift_set(&g_drift, LE_DRIFT_OSC1_GAIN, k ? 1.0f : 0.25f);
      drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
      drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, (float)type);
      drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 20000.0f);
      drift_set(&g_drift, LE_DRIFT_FILTER_RES, 0.0f);
      CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
      le_drift_render(&g_drift, l, r, 9600);
      double s = 0.0;
      for (int i = 4800; i < 9600; ++i) s += (double)l[i] * l[i];
      rms[type][k] = (float)sqrt(s / 4800.0);
    }
  }
  const float f1 = 20.0f * log10f(rms[0][1] / (4.0f * rms[0][0]));
  const float f2 = 20.0f * log10f(rms[1][1] / (4.0f * rms[1][0]));
  CHECK(f1 < f2 - 0.1f);
}

/* Filter I limits its resonance at the output node: a saw at resonance 1
 * shows no ringing peak at the cutoff, only a broad plateau. */
static void test_drift_filter1_no_ringing_peak(void) {
  printf("test_drift_filter1_no_ringing_peak\n");
  enum { N = 48000 };
  static float l[N], r[N];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_OSC1_TYPE, 4.0f); /* saw */
  drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, 0.0f);
  drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 2000.0f);
  drift_set(&g_drift, LE_DRIFT_FILTER_RES, 1.0f);
  drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 36, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, N);
  const double f0 = drift_hz(36);
  double h[41];
  for (int k = 1; k <= 40; ++k) {
    double re = 0.0, im = 0.0;
    for (int i = N / 2; i < N; ++i) {
      const double w = 2.0 * M_PI * k * f0 * i / DRIFT_SR;
      re += l[i] * cos(w);
      im += l[i] * sin(w);
    }
    h[k] = 10.0 * log10(re * re + im * im + 1e-30);
  }
  double base = 0.0, top = -1e30;
  for (int k = 18; k <= 22; ++k) base += h[k] / 5.0;
  for (int k = 25; k <= 36; ++k) top = h[k] > top ? h[k] : top;
  CHECK(top < base + 8.0);
}

/* A block that starts after it stopped starts its voices' low-pass from
 * rest and keeps their high-pass state. */
static void test_drift_stopped_block_restarts_lowpass(void) {
  printf("test_drift_stopped_block_restarts_lowpass\n");
  static float l[4800], r[4800];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 800.0f);
  drift_set(&g_drift, LE_DRIFT_FILTER_HP_FREQ, 200.0f);
  drift_set(&g_drift, LE_DRIFT_ENV1_RELEASE, 0.01f);
  CHECK(le_drift_note_on(&g_drift, 1, 48, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 4800);
  le_drift_note_off(&g_drift, 1);
  le_drift_render(&g_drift, l, r, 4800);
  CHECK(le_drift_active(&g_drift) == 0);
  const le_drift_lane* v = drift_lane(&g_drift, 0);
  le_drift_ms2_state lp[2];
  memcpy(lp, v->ms2, sizeof(lp));
  const float hp0 = v->hp[0], hp1 = v->hp[1];
  CHECK(hp0 != 0.0f || hp1 != 0.0f);
  CHECK(le_drift_note_on(&g_drift, 2, 48, 100, 0) == 0);
  CHECK(memcmp(lp, v->ms2, sizeof(lp)) != 0);
  CHECK(v->hp[0] == hp0 && v->hp[1] == hp1);
}

/* A Filter Type change while a note sounds starts the new filter from
 * rest: no jolt from the other filter's state, either way round. */
static void test_drift_filter_type_switch_is_smooth(void) {
  printf("test_drift_filter_type_switch_is_smooth\n");
  enum { N = 9600, AFTER = 960 };
  static float l[N], r[N];
  for (int from = 0; from < 2; ++from) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, (float)from);
    drift_set(&g_drift, LE_DRIFT_FILTER_FREQ, 800.0f);
    drift_set(&g_drift, LE_DRIFT_FILTER_RES, 0.9f);
    drift_set(&g_drift, LE_DRIFT_OSC1_GAIN, 1.0f);
    drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.0f);
    drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 1.0f);
    le_drift_render(&g_drift, l, r, 32);
    CHECK(le_drift_note_on(&g_drift, 1, 45, 127, 0) == 0);
    le_drift_render(&g_drift, l, r, N);
    const float before = drift_peak(l + N / 2, N / 2);
    drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, (float)(1 - from));
    le_drift_render(&g_drift, l, r, N);
    const float settled = drift_peak(l + N / 2, N / 2);
    const float jolt = drift_peak(l, AFTER);
    CHECK(before > 0.01f && settled > 0.01f);
    CHECK(jolt < 1.5f * fmaxf(before, settled));
  }
}

/* The noise is never silent: switched off (or at level 0) its gain stops
 * at a floor of 1e-4, -80 dB below the noise at full level, and its scale
 * follows sqrt(rate / 48000), as in Live's mixer.
 * Routed around the filters the path is linear, and both renders draw the
 * same noise, so the ratios are exact up to rounding. Filter II, because
 * filter I injects noise of its own. */
static float drift_noise_rms(int32_t sr, float on, float level) {
  enum { N = 24000, SKIP = 4800 };
  static float l[N], r[N];
  drift_init(&g_drift, sr);
  drift_set(&g_drift, LE_DRIFT_OSC1_ON, 0.0f);
  drift_set(&g_drift, LE_DRIFT_OSC2_ON, 0.0f);
  drift_set(&g_drift, LE_DRIFT_NOISE_ON, on);
  drift_set(&g_drift, LE_DRIFT_NOISE_GAIN, level);
  drift_set(&g_drift, LE_DRIFT_FILTER_NOISE_THROUGH, 0.0f);
  drift_set(&g_drift, LE_DRIFT_FILTER_TYPE, 1.0f);
  drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.0f);
  drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
  le_drift_render(&g_drift, l, r, N);
  double e = 0.0;
  for (int32_t i = SKIP; i < N; ++i) e += (double)l[i] * l[i];
  return (float)sqrt(e / (N - SKIP));
}

static void test_drift_noise_floor(void) {
  printf("test_drift_noise_floor\n");
  const float full = drift_noise_rms(DRIFT_SR, 1.0f, 1.0f);
  const float off = drift_noise_rms(DRIFT_SR, 0.0f, 1.0f);
  const float zero = drift_noise_rms(DRIFT_SR, 1.0f, 0.0f);
  CHECK(full > 0.01f);
  CHECK(off > 0.0f && fabsf(off / full - 1e-4f) < 1e-6f);
  CHECK(fabsf(zero / off - 1.0f) < 1e-4f);
  const float fast = drift_noise_rms(2 * DRIFT_SR, 1.0f, 1.0f);
  CHECK(fast > full * 1.40f && fast < full * 1.43f);
}

/* ---- the engine: a slot playing Drift ---- */

/* Processes [frames] in blocks of [block]; when [l] and [r] are given,
 * appends slot [slot]'s bus. */
static void drift_run(le_engine* e, int32_t frames, int32_t block, int32_t slot,
                      float* l, float* r) {
  static float in[2 * 512], o[2 * 512];
  memset(in, 0, sizeof(in));
  for (int32_t done = 0; done < frames;) {
    int32_t n = frames - done < block ? frames - done : block;
    if (n > 512) n = 512;
    le_engine_process(e, o, in, (uint32_t)n);
    if (l != NULL) memcpy(l + done, le_instrument_bus(e, slot, 0), sizeof(float) * (size_t)n);
    if (r != NULL) memcpy(r + done, le_instrument_bus(e, slot, 1), sizeof(float) * (size_t)n);
    done += n;
  }
}

/* The engine's slot renders what the module renders offline, sample for
 * sample, at any block size; the snapshot names the device. */
static void test_engine_drift_slot_matches_offline(void) {
  printf("test_engine_drift_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  float values[LE_DRIFT_PARAMS];
  for (int p = 0; p < LE_DRIFT_PARAMS; ++p) values[p] = le_drift_default(p);
  values[LE_DRIFT_VOICE_MODE] = 3.0f; /* Unison: two different sides */
  values[LE_DRIFT_UNISON_DEPTH] = 0.8f;
  drift_init(&g_drift, INS_SR);
  le_drift_set_values(&g_drift, values);
  le_drift_set_voice_limit(&g_drift, 32);
  CHECK(le_drift_note_on(&g_drift, ins_origin(1), 57, 100, 0) == 0);
  le_drift_render(&g_drift, ref_l, ref_r, N);
  static const int32_t blocks[] = {64, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL); /* silent blocks first */
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, values) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_DRIFT);
    CHECK(snap.instrument_patch[0] == -1);
    CHECK(snap.instrument_voices[0] == 4);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

/* The defaults read back are the device's own; a bad ask is refused. */
static void test_inst_device_defaults(void) {
  printf("test_inst_device_defaults\n");
  float out[LE_DRIFT_PARAMS];
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, out, LE_DRIFT_PARAMS) == LE_OK);
  for (int32_t p = 0; p < LE_DRIFT_PARAMS; ++p) CHECK(out[p] == le_drift_default(p));
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_NONE, out, LE_DRIFT_PARAMS) ==
        LE_ERR_INVALID);
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, out, LE_DRIFT_PARAMS - 1) ==
        LE_ERR_INVALID);
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, NULL, LE_DRIFT_PARAMS) ==
        LE_ERR_INVALID);
}

/* A parameter set on the slot reaches the device; a note-off releases; a
 * patch given to the slot ends the device, and a device given ends the
 * patch. */
static void test_engine_drift_params_and_switching(void) {
  printf("test_engine_drift_params_and_switching\n");
  enum { N = 4800 };
  static float l[N], r[N];
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 2, 1, 60, 100) == LE_OK);
  drift_run(e, N, 64, 2, l, r);
  CHECK(memcmp(l, r, sizeof(l)) == 0); /* Poly: centred */
  CHECK(le_engine_set_instrument_device_param(e, 2, LE_DRIFT_VOICE_MODE, 2.0f) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 2, 2, 64, 100) == LE_OK);
  drift_run(e, N, 64, 2, l, r);
  CHECK(memcmp(l, r, sizeof(l)) != 0); /* Stereo */
  CHECK(eng_drift(e, 2)->values[LE_DRIFT_VOICE_MODE] == 2.0f);
  /* clamped to its range */
  CHECK(le_engine_set_instrument_device_param(e, 2, LE_DRIFT_FILTER_FREQ, 1e6f) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_drift(e, 2)->values[LE_DRIFT_FILTER_FREQ] == 20000.0f);
  CHECK(le_engine_instrument_note_off(e, 1) == LE_OK);
  CHECK(le_engine_instrument_note_off(e, 2) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(!le_drift_held(eng_drift(e, 2), ins_origin(1)));
  /* a sustain contributor on the device's slot is reported on the
   * snapshot, and gone once it lets go */
  CHECK(le_engine_instrument_sustain(e, 2, 9, 1) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  le_snapshot held;
  le_engine_get_snapshot(e, &held);
  CHECK(held.instrument_sustain_mask == 1u << 2);
  CHECK(le_engine_instrument_sustain(e, 2, 9, 0) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  le_engine_get_snapshot(e, &held);
  CHECK(held.instrument_sustain_mask == 0u);
  /* a patch ends the device */
  CHECK(le_engine_instrument_note_on(e, 2, 3, 60, 100) == LE_OK);
  CHECK(le_engine_set_instrument(e, 2, syn_patch("pad"), NULL) == LE_OK);
  drift_run(e, 960, 64, 2, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[2] == LE_INST_DEVICE_NONE);
  CHECK(snap.instrument_patch[2] == syn_patch("pad"));
  CHECK(le_drift_active(eng_drift(e, 2)) == 0 && le_drift_fading(eng_drift(e, 2)) == 0);
  CHECK(le_engine_set_instrument_device_param(e, 2, LE_DRIFT_VOLUME, 0.5f) ==
        LE_ERR_NO_INSTRUMENT);
  /* and a device ends the patch */
  CHECK(le_engine_instrument_note_on(e, 2, 4, 60, 100) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  drift_run(e, 960, 64, 2, NULL, NULL);
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[2] == LE_INST_DEVICE_DRIFT);
  CHECK(snap.instrument_patch[2] == -1);
  CHECK(le_synth_active((le_synth*)e->synth, 2) == 0);
  CHECK(le_engine_set_instrument_param(e, 2, 0, 50.0f) == LE_ERR_NO_INSTRUMENT);
  le_engine_destroy(e);
}

/* The voice limit bounds every instrument together: two device slots and a
 * patch slot share it, and a limit below one Unison note's four voices
 * still holds. */
static void test_engine_drift_voice_budget(void) {
  printf("test_engine_drift_voice_budget\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_voice_limit(e, 8) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_set_instrument(e, 2, syn_patch("pad"), NULL) == LE_OK);
  for (int32_t k = 0; k < 6; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 10 + (uint32_t)k, 48 + k, 100) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 1, 20 + (uint32_t)k, 60 + k, 100) == LE_OK);
  }
  CHECK(le_engine_instrument_note_on(e, 2, 30, 72, 100) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 2, 31, 76, 100) == LE_OK);
  drift_run(e, 64, 64, 0, NULL, NULL);
  const int32_t total = le_synth_active((le_synth*)e->synth, -1) +
                        le_drift_active(eng_drift(e, 0)) + le_drift_active(eng_drift(e, 1));
  CHECK(total == 8);
  CHECK(le_synth_active((le_synth*)e->synth, 2) == 2);
  CHECK(le_drift_active(eng_drift(e, 0)) == 3 && le_drift_active(eng_drift(e, 1)) == 3);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.voices_stolen >= 6);
  /* a limit of 2 with a Unison note */
  CHECK(le_engine_cut_sound(e) == LE_OK);
  CHECK(le_engine_set_voice_limit(e, 2) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 0, LE_DRIFT_VOICE_MODE, 3.0f) == LE_OK);
  drift_run(e, 960, 64, 0, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 0, 40, 60, 100) == LE_OK);
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 0)) == 2);
  le_engine_destroy(e);
}

/* The budget fades the oldest voice whichever instrument plays it: with
 * the limit filled by pad voices, a new device note sounds and the oldest
 * pad voice fades (the review of #1989). */
static void test_engine_drift_budget_fades_oldest_patch_voice(void) {
  printf("test_engine_drift_budget_fades_oldest_patch_voice\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  CHECK(le_engine_set_voice_limit(e, 32) == LE_OK);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  for (int32_t k = 0; k < 32; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 100 + (uint32_t)k, 40 + k, 100) == LE_OK);
  }
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_synth_active(s, 0) == 32);
  CHECK(le_engine_instrument_note_on(e, 1, 200, 60, 100) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL); /* past the 3 ms fade */
  CHECK(le_drift_held(eng_drift(e, 1), ins_origin(200)));
  CHECK(le_drift_active(eng_drift(e, 1)) == 1 && le_drift_fading(eng_drift(e, 1)) == 0);
  CHECK(le_synth_active(s, 0) == 31);
  CHECK(!le_synth_has_origin(s, ins_origin(100)));
  for (uint32_t k = 1; k < 32; ++k) CHECK(le_synth_has_origin(s, ins_origin(100 + k)));
  le_engine_destroy(e);
}

/* And the reverse: an old device voice fades before a new patch voice. */
static void test_engine_drift_budget_fades_oldest_device_voice(void) {
  printf("test_engine_drift_budget_fades_oldest_device_voice\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  CHECK(le_engine_set_voice_limit(e, 32) == LE_OK);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 200, 60, 100) == LE_OK);
  for (int32_t k = 0; k < 31; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 100 + (uint32_t)k, 40 + k, 100) == LE_OK);
  }
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 1)) == 1 && le_synth_active(s, 0) == 31);
  CHECK(le_engine_instrument_note_on(e, 0, 131, 71, 100) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 1)) == 0 && le_drift_fading(eng_drift(e, 1)) == 0);
  CHECK(le_synth_active(s, 0) == 32);
  for (uint32_t k = 0; k < 32; ++k) CHECK(le_synth_has_origin(s, ins_origin(100 + k)));
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.voices_stolen == 1);
  le_engine_destroy(e);
}

/* Over the limit by fewer voices than one Unison note holds: the budget
 * fades the oldest note, counts the four voices that fade removed, and the
 * newer note keeps sounding. */
static void test_engine_drift_budget_unison_counts_what_it_faded(void) {
  printf("test_engine_drift_budget_unison_counts_what_it_faded\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  CHECK(le_engine_set_voice_limit(e, 8) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 0, LE_DRIFT_VOICE_MODE, 3.0f) == LE_OK);
  CHECK(le_engine_set_instrument(e, 1, syn_patch("pad"), NULL) == LE_OK);
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 0, 10, 48, 100) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 11, 55, 100) == LE_OK);
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 0)) == 8);
  CHECK(le_engine_instrument_note_on(e, 1, 20, 72, 100) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 21, 76, 100) == LE_OK);
  drift_run(e, 960, 64, 0, NULL, NULL);
  CHECK(le_synth_active(s, 1) == 2);
  CHECK(le_drift_active(eng_drift(e, 0)) == 4);
  CHECK(le_drift_held(eng_drift(e, 0), ins_origin(11)));
  le_engine_destroy(e);
}

/* A chain of a rack that plays every note on `device`. */
static le_inst_chain ins_chain(int32_t rack, int32_t device) {
  const le_inst_range all = {0, 127, 0, 127};
  return (le_inst_chain){.rack = rack, .device = device, .pad_note = -1, .key = all,
                         .velocity = all, .out = -1};
}

/* The sample player plays only the samples it is given: a slot's sampler
 * gets a second of a 220 Hz sine over every key. A rack gets one chain, a
 * Drift. Other devices need none. */
static void ins_device_samples(le_engine* e, int32_t slot, int32_t id) {
  if (id == LE_INST_DEVICE_RACK) {
    const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
    CHECK(le_engine_begin_instrument_rack(e, slot) == LE_OK);
    CHECK(le_engine_add_rack_chain(e, slot, &c, NULL) == 0);
    CHECK(le_engine_commit_instrument_rack(e, slot) == LE_OK);
    return;
  }
  const int pads = id == LE_INST_DEVICE_IMPULSE || id == LE_INST_DEVICE_DRUM_SAMPLER;
  if (id != LE_INST_DEVICE_SAMPLER && !pads) return;
  static float wave[INS_SR];
  for (int32_t i = 0; i < INS_SR; ++i) wave[i] = 0.5f * sinf(6.2831853f * 220.0f * (float)i / INS_SR);
  if (pads) {
    /* the first pad, which Impulse plays by key 60 */
    const double pad[LE_PAD_SAMPLE_SETTINGS] = {0.0, 0.0, (double)(INS_SR - 1)};
    CHECK(le_engine_begin_pad_samples(e, id, slot, -1) == LE_OK);
    CHECK(le_engine_add_pad_sample(e, id, slot, -1, pad, NULL, wave, INS_SR, 1, INS_SR, NULL, 0) ==
          LE_OK);
    CHECK(le_engine_commit_pad_samples(e, id, slot, -1) == LE_OK);
    return;
  }
  float z[LE_SAMPLER_ZONE_SETTINGS] = {0};
  z[LE_SMP_ZONE_KEY_MAX] = z[LE_SMP_ZONE_KEY_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_VEL_MIN] = z[LE_SMP_ZONE_VEL_FADE_MIN] = 1.0f;
  z[LE_SMP_ZONE_VEL_MAX] = z[LE_SMP_ZONE_VEL_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_ROOT_KEY] = 60.0f;
  z[LE_SMP_ZONE_TUNE_SCALE] = 100.0f;
  z[LE_SMP_ZONE_VOLUME] = 1.0f;
  z[LE_SMP_ZONE_END] = (float)(INS_SR - 1);
  z[LE_SMP_ZONE_RELEASE_MODE] = 3.0f;
  CHECK(le_engine_begin_instrument_samples(e, slot, -1) == LE_OK);
  CHECK(le_engine_add_instrument_sample(e, slot, -1, z, NULL, wave, INS_SR, 1, INS_SR, NULL, 0, NULL) == LE_OK);
  CHECK(le_engine_commit_instrument_samples(e, slot, -1) == LE_OK);
}

/* A key every device plays: Impulse plays only its pads' keys. */
static int32_t ins_device_key(int32_t id) { return id == LE_INST_DEVICE_IMPULSE ? 60 : 57; }

/* Every device under the budget, the review's case: with the limit filled
 * by pad voices, the device's new note sounds and the oldest pad voices
 * fade, as many as the note takes; and the reverse, a device's old note
 * fades before a new pad voice. */
static void test_engine_devices_budget_fades_oldest(void) {
  printf("test_engine_devices_budget_fades_oldest\n");
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    const le_inst_device* dv = &le_inst_devices[i];
    le_engine* e = ins_engine(INS_SR);
    le_synth* s = (le_synth*)e->synth;
    const void* d = le_instruments_device(e, dv->id, 1);
    CHECK(le_engine_set_voice_limit(e, 32) == LE_OK);
    CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 1, dv->id, NULL) == LE_OK);
    ins_device_samples(e, 1, dv->id);
    for (int32_t k = 0; k < 32; ++k) {
      CHECK(le_engine_instrument_note_on(e, 0, 100 + (uint32_t)k, 40 + k, 100) == LE_OK);
    }
    drift_run(e, 64, 64, 0, NULL, NULL);
    CHECK(le_synth_active(s, 0) == 32);
    CHECK(le_engine_instrument_note_on(e, 1, 200, 60, 100) == LE_OK);
    drift_run(e, 960, 64, 1, NULL, NULL);
    const int32_t n = dv->active(d);
    CHECK(n >= 1 && n <= 32);
    CHECK(dv->held(d, ins_origin(200)));
    CHECK(le_synth_active(s, 0) == 32 - n);
    for (int32_t k = 0; k < 32; ++k) {
      CHECK(le_synth_has_origin(s, ins_origin(100 + (uint32_t)k)) == (k >= n));
    }
    le_engine_destroy(e);

    e = ins_engine(INS_SR);
    s = (le_synth*)e->synth;
    d = le_instruments_device(e, dv->id, 1);
    CHECK(le_engine_set_voice_limit(e, 32) == LE_OK);
    CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 1, dv->id, NULL) == LE_OK);
    ins_device_samples(e, 1, dv->id);
    CHECK(le_engine_instrument_note_on(e, 1, 200, 60, 100) == LE_OK);
    drift_run(e, 64, 64, 1, NULL, NULL);
    const int32_t m = dv->active(d);
    CHECK(m >= 1);
    for (int32_t k = 0; k < 32 - m; ++k) {
      CHECK(le_engine_instrument_note_on(e, 0, 100 + (uint32_t)k, 40 + k, 100) == LE_OK);
    }
    drift_run(e, 64, 64, 0, NULL, NULL);
    CHECK(dv->held(d, ins_origin(200)));
    CHECK(le_engine_instrument_note_on(e, 0, 150, 80, 100) == LE_OK);
    drift_run(e, 960, 64, 1, NULL, NULL);
    CHECK(dv->oldest(d, 0) == UINT64_MAX); /* nothing of it left to fade */
    CHECK(le_synth_active(s, 0) == 33 - m);
    CHECK(le_synth_has_origin(s, ins_origin(150)));
    le_engine_destroy(e);
  }
}

/* The budget takes a released tail before a held voice, as the synth's own
 * stealing does: with a pad holding seven notes and a released Drift note
 * still ringing out a long release, a new Drift note fades that tail, not
 * one of the older held pad notes (the second review of #1989). */
static void test_engine_drift_budget_fades_released_tail_first(void) {
  printf("test_engine_drift_budget_fades_released_tail_first\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  CHECK(le_engine_set_voice_limit(e, 8) == LE_OK);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  float values[LE_DRIFT_PARAMS];
  for (int p = 0; p < LE_DRIFT_PARAMS; ++p) values[p] = le_drift_default(p);
  values[LE_DRIFT_ENV1_RELEASE] = 10.0f;
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, values) == LE_OK);
  for (int32_t k = 0; k < 7; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 100 + (uint32_t)k, 48 + k, 100) == LE_OK);
  }
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 1, 200, 60, 100) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_engine_instrument_note_off(e, 200) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 1)) == 1);
  CHECK(!le_drift_held(eng_drift(e, 1), ins_origin(200)));
  CHECK(le_engine_instrument_note_on(e, 1, 201, 64, 100) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  CHECK(le_synth_active(s, 0) == 7);
  for (uint32_t k = 0; k < 7; ++k) CHECK(le_synth_has_origin(s, ins_origin(100 + k)));
  CHECK(le_drift_active(eng_drift(e, 1)) == 1);
  CHECK(le_drift_held(eng_drift(e, 1), ins_origin(201)));
  le_engine_destroy(e);
}

/* A MIDI note counts against the limit in the block it arrives: the
 * budget runs after the MIDI drain, so the total never stands over the
 * limit for a block (the second review of #1989). */
static void test_engine_drift_budget_counts_midi_notes(void) {
  printf("test_engine_drift_budget_counts_midi_notes\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_voice_limit(e, 4) == LE_OK);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 1, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  for (int32_t k = 0; k < 4; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 100 + (uint32_t)k, 48 + k, 100) == LE_OK);
  }
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_synth_active(s, 0) == 4);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 1)) == 1);
  CHECK(le_synth_active(s, 0) == 3);
  le_engine_destroy(e);
}

/* A preset load cuts the slot's held chord, which fades in the values it
 * played, as the module renders a cut; the new values reach the device
 * once the fade is over (the second review of #1989). */
static void test_engine_drift_preset_load_fades_in_its_own_values(void) {
  printf("test_engine_drift_preset_load_fades_in_its_own_values\n");
  enum { HELD = 4800, FADE = 960, N = HELD + FADE };
  static float ref_l[N], ref_r[N], l[N], r[N];
  float a[LE_DRIFT_PARAMS], b[LE_DRIFT_PARAMS];
  for (int p = 0; p < LE_DRIFT_PARAMS; ++p) a[p] = b[p] = le_drift_default(p);
  b[LE_DRIFT_VOLUME] = 1.0f;
  static const int32_t chord[3] = {48, 55, 60};
  drift_init(&g_drift, INS_SR);
  le_drift_set_values(&g_drift, a);
  le_drift_set_voice_limit(&g_drift, 32);
  for (int n = 0; n < 3; ++n) {
    CHECK(le_drift_note_on(&g_drift, ins_origin(1), chord[n], 100, n > 0) == 0);
  }
  for (int32_t i = 0; i < HELD; i += 64) le_drift_render(&g_drift, ref_l + i, ref_r + i, 64);
  le_drift_cut(&g_drift);
  for (int32_t i = HELD; i < N; i += 64) le_drift_render(&g_drift, ref_l + i, ref_r + i, 64);
  le_engine* e = ins_engine(INS_SR);
  drift_run(e, 640, 64, 1, NULL, NULL);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, a) == LE_OK);
  CHECK(le_engine_instrument_chord_on(e, 1, 1, chord, 3, 100) == LE_OK);
  drift_run(e, HELD, 64, 1, l, r);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, b) == LE_OK);
  drift_run(e, FADE, 64, 1, l + HELD, r + HELD);
  CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
  CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
  CHECK(le_drift_active(eng_drift(e, 1)) == 0 && le_drift_fading(eng_drift(e, 1)) == 0);
  CHECK(eng_drift(e, 1)->values[LE_DRIFT_VOLUME] == 1.0f);
  le_engine_destroy(e);
}

static void test_engine_drift_refusals(void) {
  printf("test_engine_drift_refusals\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) ==
        LE_ERR_NOT_RUNNING);
  le_engine_destroy(e);
  e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, -1, LE_INST_DEVICE_DRIFT, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device(e, LE_MAX_INSTRUMENTS, LE_INST_DEVICE_DRIFT, NULL) ==
        LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_NONE, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  float values[LE_DRIFT_PARAMS];
  for (int p = 0; p < LE_DRIFT_PARAMS; ++p) values[p] = le_drift_default(p);
  values[LE_DRIFT_GLIDE] = NAN;
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, values) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 0, LE_DRIFT_VOLUME, 0.5f) ==
        LE_ERR_NO_INSTRUMENT);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 0, -1, 0.5f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 0, LE_DRIFT_PARAMS, 0.5f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 0, LE_DRIFT_VOLUME, NAN) == LE_ERR_INVALID);
  /* a device slot is a source a take can arm on */
  CHECK(le_engine_set_lane_input(e, 0, 0, 32) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  le_engine_destroy(e);
}

/* MIDI routed to a device slot plays it; its note-off and a sustain pedal
 * act on it; Cut all sound fades it. */
static void test_engine_drift_midi(void) {
  printf("test_engine_drift_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 1, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 1)) == 1);
  ins_send(&cap, 0xB0, 64, 127); /* sustain */
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_drift(e, 1)->slots[0].sustained == 1);
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_drift(e, 1)->slots[0].sustained == 0);
  CHECK(eng_drift(e, 1)->blocks[0].lane[0].gate == 0.0f); /* released */
  ins_send(&cap, 0x90, 62, 100);
  ins_send(&cap, 0xE0, 0, 127); /* bend up: (16256 - 8192) / 8192 */
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(fabsf(eng_drift(e, 1)->bend - 0.984375f) < 1e-6f);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  CHECK(le_drift_active(eng_drift(e, 1)) == 0 && le_drift_fading(eng_drift(e, 1)) == 0);
  le_engine_destroy(e);
}

/* ---- configure re-initialises only the device instances a slot used ---- */

/* The largest device instance, for the byte copies below. */
static size_t cfg_largest(void) {
  size_t n = 0;
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    if (le_inst_devices[i].size > n) n = le_inst_devices[i].size;
  }
  return n;
}

/* Whether slot k's instance of table entry i is, byte for byte, what a
 * fresh init at `sr` with the engine's default voice limit gives. The init
 * runs in place, as the engine's does: an instance may point into itself
 * (Operator's user waves), so a fresh one anywhere else differs. It leaves
 * the instance freshly initialised either way. */
static int cfg_fresh(le_engine* e, int i, int32_t k, int32_t sr,
                     unsigned char* save) {
  const le_inst_device* dv = &le_inst_devices[i];
  void* d = le_instruments_device(e, dv->id, k);
  memcpy(save, d, dv->size);
  CHECK(dv->init(d, sr) == 0);
  dv->share_clock(d, &e->inst_clock); /* as the engine's init is followed */
  dv->set_voice_limit(d, 32);
  return memcmp(save, d, dv->size) == 0;
}

/* Whether every slot's instance of every device is fresh (cfg_fresh). */
static int cfg_all_fresh(le_engine* e, int32_t sr, unsigned char* save) {
  int same = 1;
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
      same = cfg_fresh(e, i, k, sr, save) && same;
    }
  }
  return same;
}

/* A parameter of `dv` that can leave its default, and a value for it. */
static int32_t cfg_param(const le_inst_device* dv, float* value) {
  for (int32_t p = 0; p < dv->params; ++p) {
    const float def = dv->def(p);
    for (int s = -1; s <= 1; s += 2) {
      const float v = dv->clamp(p, def + (float)s);
      if (v != def) {
        *value = v;
        return p;
      }
    }
  }
  return -1;
}

/* A configure at the same rate re-initialises only the device instances a
 * slot was given (le_instruments_reset); for every device, every instance
 * afterwards is what a fresh init gives: the played one with no voice held
 * and its values back to the defaults, an unused one rendering silence.
 * Every device's cut, which reaches every instance, leaves an unused one
 * as it is. A rate change re-initialises every one. */
static void test_engine_devices_configure_reinitialises_used(void) {
  printf("test_engine_devices_configure_reinitialises_used\n");
  enum { N = 960 };
  static float l[N], r[N];
  unsigned char* save = (unsigned char*)malloc(cfg_largest());
  CHECK(save != NULL);
  if (save == NULL) return;
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    const le_inst_device* dv = &le_inst_devices[i];
    float value = 0.0f;
    const int32_t param = cfg_param(dv, &value);
    CHECK(param >= 0 || dv->params == 0);
    le_engine* e = ins_engine(INS_SR);
    CHECK(cfg_all_fresh(e, INS_SR, save));
    CHECK(le_engine_set_voice_limit(e, 8) == LE_OK); /* every instance's */
    CHECK(le_engine_set_instrument_device(e, 2, dv->id, NULL) == LE_OK);
    ins_device_samples(e, 2, dv->id);
    CHECK(le_engine_instrument_note_on(e, 2, 1, ins_device_key(dv->id), 100) == LE_OK);
    CHECK(le_engine_instrument_sustain(e, 2, 2, 1) == LE_OK);
    drift_run(e, N, 64, 2, l, r);
    CHECK(drift_peak(l, N) > 0.0f);
    CHECK(dv->active(le_instruments_device(e, dv->id, 2)) > 0);
    if (param >= 0) CHECK(le_engine_set_instrument_device_param(e, 2, param, value) == LE_OK);
    drift_run(e, 64, 64, 2, NULL, NULL);
    for (int j = 0; j < LE_INST_DEVICE_COUNT; ++j) {
      CHECK(e->inst_dev_used[2][j] == (j == i));
      CHECK(e->inst_dev_used[0][j] == 0);
    }
    CHECK(le_engine_cut_sound(e) == LE_OK); /* a cut reaches every instance */
    drift_run(e, 64, 64, 2, NULL, NULL);
    CHECK(le_engine_configure(e, INS_SR, 2, 2, INS_SR * 4) == LE_OK);
    for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
      for (int j = 0; j < LE_INST_DEVICE_COUNT; ++j) CHECK(e->inst_dev_used[k][j] == 0);
    }
    CHECK(dv->active(le_instruments_device(e, dv->id, 2)) == 0);
    CHECK(cfg_all_fresh(e, INS_SR, save));
    /* an unused instance of every device renders silence (in place; the
     * init after it leaves it fresh). Collision's voice sum carries its
     * engine's 1e-22 offset against denormals, x4, as Live's does, and the
     * engine renders a slot's own device every block, idle or not, so that
     * offset can reach the slot's output. */
    for (int j = 0; j < LE_INST_DEVICE_COUNT; ++j) {
      le_inst_devices[j].render(le_instruments_device(e, le_inst_devices[j].id, 5), l, r, N);
      const float quiet = le_inst_devices[j].id == LE_INST_DEVICE_COLLISION ? 1e-21f : 0.0f;
      CHECK(drift_peak(l, N) <= quiet && drift_peak(r, N) <= quiet);
      cfg_fresh(e, j, 5, INS_SR, save);
    }
    /* the slot plays again after it */
    CHECK(le_engine_set_instrument_device(e, 2, dv->id, NULL) == LE_OK);
    ins_device_samples(e, 2, dv->id);
    CHECK(le_engine_instrument_note_on(e, 2, 1, ins_device_key(dv->id), 100) == LE_OK);
    drift_run(e, N, 64, 2, l, r);
    CHECK(drift_peak(l, N) > 0.0f);
    /* a rate change re-initialises every instance at the new rate */
    CHECK(le_engine_configure(e, 44100, 2, 2, 44100 * 4) == LE_OK);
    CHECK(cfg_all_fresh(e, 44100, save));
    CHECK(e->inst_dev_rate == 44100);
    le_engine_destroy(e);
  }
  free(save);
}

/* Mono: a chord from one source, let go at once, releases its sounding
 * note (G4) in place instead of stepping down the chord to C4; with Reset
 * Oscillator Phase on, the tail rings rather than cutting off in 1 ms. */
static void test_drift_mono_chord_release_keeps_its_note(void) {
  printf("test_drift_mono_chord_release_keeps_its_note\n");
  static float l[480], r[480];
  for (int reset = 0; reset < 2; ++reset) {
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
    drift_set(&g_drift, LE_DRIFT_DRIFT_DEPTH, 0.0f);
    drift_set(&g_drift, LE_DRIFT_RESET_OSC_PHASE, (float)reset);
    CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
    CHECK(le_drift_note_on(&g_drift, 1, 64, 100, 1) == 0);
    CHECK(le_drift_note_on(&g_drift, 1, 67, 100, 1) == 0);
    le_drift_render(&g_drift, l, r, 480);
    le_drift_note_off(&g_drift, 1);
    CHECK(g_drift.mono_n == 0 && !le_drift_held(&g_drift, 1));
    CHECK(g_drift.mono_current == 67);
    const le_drift_lane* v = drift_lane(&g_drift, 0);
    CHECK(fabsf(v->hz_target - drift_hz(67)) < 0.01f);
    CHECK(v->gate == 0.0f && v->pending == 0);
    le_drift_render(&g_drift, l, r, 480); /* 10 ms of the 0.6 s release */
    CHECK(v->env_stage[0] == 0.0f && v->env[0] > 0.1f);
  }
}

/* Mono: two sources holding the same note; one letting go leaves the
 * other's note sounding, and the second release ends it. */
static void test_drift_mono_same_note_two_sources(void) {
  printf("test_drift_mono_same_note_two_sources\n");
  static float l[480], r[480];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  CHECK(le_drift_note_on(&g_drift, 2, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 480);
  const le_drift_lane* v = drift_lane(&g_drift, 0);
  le_drift_note_off(&g_drift, 1);
  CHECK(!le_drift_held(&g_drift, 1) && le_drift_held(&g_drift, 2));
  CHECK(v->gate == 1.0f);
  le_drift_render(&g_drift, l, r, 32);
  CHECK(v->env_stage[0] == 2.0f); /* no new attack, no release */
  le_drift_note_off(&g_drift, 2);
  CHECK(v->gate == 0.0f && g_drift.mono_n == 0);
}

/* Mono: a 33rd held note pushes the oldest off the stack; it sounds, and
 * letting every note go ends it. */
static void test_drift_mono_full_stack(void) {
  printf("test_drift_mono_full_stack\n");
  static float l[64], r[64];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  for (uint32_t k = 0; k <= LE_DRIFT_MONO_STACK; ++k) {
    CHECK(le_drift_note_on(&g_drift, 1 + k, 40 + (int32_t)k, 100, 0) == 0);
  }
  le_drift_render(&g_drift, l, r, 64);
  CHECK(g_drift.mono_n == LE_DRIFT_MONO_STACK);
  CHECK(g_drift.mono_current == 40 + LE_DRIFT_MONO_STACK);
  CHECK(!le_drift_held(&g_drift, 1)); /* the oldest went */
  CHECK(le_drift_held(&g_drift, 1 + LE_DRIFT_MONO_STACK));
  le_drift_note_off(&g_drift, 1 + LE_DRIFT_MONO_STACK);
  CHECK(g_drift.mono_current == 39 + LE_DRIFT_MONO_STACK); /* the next held */
  for (uint32_t k = 0; k < LE_DRIFT_MONO_STACK; ++k) le_drift_note_off(&g_drift, 1 + k);
  CHECK(g_drift.mono_n == 0);
  for (int32_t k = 0; k < LE_DRIFT_LANES; ++k) CHECK(drift_lane(&g_drift, k)->gate == 0.0f);
}

/* A note struck again on its sounding voice keeps that voice's place in
 * the device's steal order (Live stamps a voice only when it allocates
 * one), but the engine's budget fades the voice struck longest ago. */
static void test_drift_restruck_note_order(void) {
  printf("test_drift_restruck_note_order\n");
  static float l[64], r[64];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_COUNT, 0.0f); /* 4 voices */
  for (uint32_t k = 0; k < 4; ++k) {
    CHECK(le_drift_note_on(&g_drift, 1 + k, 60 + 2 * (int32_t)k, 100, 0) == 0);
  }
  le_drift_render(&g_drift, l, r, 64); /* the restrike's release leaves it busy */
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0); /* reuses voice 0 */
  CHECK(g_drift.stolen == 0);
  CHECK(le_drift_note_on(&g_drift, 6, 70, 100, 0) == 0); /* steals voice 0 */
  CHECK(g_drift.slots[0].note == 70 && g_drift.stolen == 1);
  drift_init(&g_drift, DRIFT_SR);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  CHECK(le_drift_note_on(&g_drift, 2, 64, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 64);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0); /* reuses voice 0 */
  CHECK(g_drift.slots[2].note == -1);
  le_drift_render(&g_drift, l, r, 64);
  CHECK(le_drift_fade_oldest(&g_drift, 0) == 1);
  CHECK(g_drift.slots[1].fading && !g_drift.slots[0].fading);
  CHECK(le_drift_held(&g_drift, 1));
}

/* Mono under an engine voice limit below four plays only that many of its
 * lanes, as a slot does. */
static void test_drift_mono_voice_limit(void) {
  printf("test_drift_mono_voice_limit\n");
  static float l[64], r[64];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  le_drift_set_voice_limit(&g_drift, 2);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 64);
  CHECK(le_drift_active(&g_drift) == 2);
  CHECK(drift_lane(&g_drift, 1)->gate == 1.0f && drift_lane(&g_drift, 2)->gate == 0.0f);
}

/* Mono: a voice limit just below the sounding lanes fades only the
 * highest (3, then 2, then 1) and the note stays held on the rest; lane 0
 * fading ends it. A slot's fade counts every lane it fades. */
static void test_drift_mono_limit_fades_highest_lanes(void) {
  printf("test_drift_mono_limit_fades_highest_lanes\n");
  static float l[480], r[480];
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 64);
  CHECK(le_drift_active(&g_drift) == 4);
  le_drift_set_voice_limit(&g_drift, 3);
  CHECK(le_drift_active(&g_drift) == 3 && le_drift_fading(&g_drift) == 1);
  CHECK(drift_lane(&g_drift, 3)->env_stage[0] == (float)LE_DRIFT_STAGE_FADE);
  for (int32_t k = 0; k < 3; ++k) CHECK(drift_lane(&g_drift, k)->gate == 1.0f);
  CHECK(le_drift_held(&g_drift, 1) && g_drift.mono_n == 1);
  le_drift_render(&g_drift, l, r, 480);
  CHECK(le_drift_fading(&g_drift) == 0 && le_drift_active(&g_drift) == 3);
  CHECK(drift_peak(l + 240, 240) > 0.0f);
  CHECK(le_drift_fade_oldest(&g_drift, 0) == 1); /* lane 2 */
  CHECK(drift_lane(&g_drift, 2)->gate == 0.0f && drift_lane(&g_drift, 1)->gate == 1.0f);
  le_drift_set_voice_limit(&g_drift, 1);
  CHECK(le_drift_active(&g_drift) == 1 && le_drift_held(&g_drift, 1));
  CHECK(drift_lane(&g_drift, 0)->gate == 1.0f);
  CHECK(le_drift_fade_oldest(&g_drift, 0) == 1); /* lane 0: the note ends */
  CHECK(le_drift_active(&g_drift) == 0 && !le_drift_held(&g_drift, 1));
  CHECK(g_drift.mono_n == 0 && le_drift_fade_oldest(&g_drift, 0) == 0);
  drift_init(&g_drift, DRIFT_SR);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 3.0f); /* Unison: 4 lanes a slot */
  CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
  le_drift_render(&g_drift, l, r, 64);
  CHECK(le_drift_fade_oldest(&g_drift, 0) == 4);
}

/* Poly, Stereo and Unison: a second source striking a note already
 * sounding takes a slot of its own, so its release leaves the first
 * source's note held; one source striking the note again reuses its
 * slot, as Live does. */
static void test_drift_same_note_two_sources(void) {
  printf("test_drift_same_note_two_sources\n");
  static float l[64], r[64];
  static const int32_t modes[3] = {0, 2, 3};
  static const int32_t lanes[3] = {1, 2, 4};
  for (int32_t m = 0; m < 3; ++m) {
    const int32_t per = lanes[m];
    drift_init(&g_drift, DRIFT_SR);
    drift_set(&g_drift, LE_DRIFT_VOICE_MODE, (float)modes[m]);
    drift_set(&g_drift, LE_DRIFT_VOICE_COUNT, 1.0f); /* 8 lanes */
    CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0);
    CHECK(le_drift_note_on(&g_drift, 2, 60, 100, 0) == 0);
    le_drift_render(&g_drift, l, r, 64);
    CHECK(le_drift_active(&g_drift) == 2 * per);
    CHECK(g_drift.slots[0].origin == 1 && g_drift.slots[1].origin == 2);
    CHECK(g_drift.slots[1].note == 60 && g_drift.stolen == 0);
    le_drift_note_off(&g_drift, 2);
    CHECK(le_drift_held(&g_drift, 1) && !le_drift_held(&g_drift, 2));
    CHECK(drift_lane(&g_drift, 0)->gate == 1.0f && drift_lane(&g_drift, per)->gate == 0.0f);
    le_drift_note_off(&g_drift, 1);
    CHECK(drift_lane(&g_drift, 0)->gate == 0.0f);
    CHECK(le_drift_note_on(&g_drift, 1, 60, 100, 0) == 0); /* reuses slot 0 */
    CHECK(g_drift.slots[0].held == 1 && g_drift.slots[1].held == 0);
    CHECK(le_drift_active(&g_drift) == 2 * per);
  }
}

/* A preset load fades the voices (Cut) and then sets its values. A Poly
 * chord switched to Mono, or to the other filter, fades exactly as it
 * would with no switch: the reset waits for the fade, then applies. A
 * note during the fade applies it at once. */
static void test_drift_switch_waits_for_fade(void) {
  printf("test_drift_switch_waits_for_fade\n");
  enum { N = 4800 };
  static float a[N], b[N], r[N];
  for (int32_t what = 0; what < 2; ++what) {
    const int32_t p = what == 0 ? LE_DRIFT_VOICE_MODE : LE_DRIFT_FILTER_TYPE;
    for (int32_t run = 0; run < 2; ++run) {
      float* out = run == 0 ? a : b;
      drift_init(&g_drift, DRIFT_SR);
      drift_set(&g_drift, LE_DRIFT_ENV1_ATTACK, 0.0f);
      drift_set(&g_drift, LE_DRIFT_ENV1_SUSTAIN, 1.0f);
      CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
      CHECK(le_drift_note_on(&g_drift, 2, 64, 127, 0) == 0);
      CHECK(le_drift_note_on(&g_drift, 3, 67, 127, 0) == 0);
      le_drift_render(&g_drift, out, r, N);
      le_drift_cut(&g_drift);
      if (run == 1) drift_set(&g_drift, p, 1.0f);
      le_drift_render(&g_drift, out, r, N);
      if (run == 1) {
        CHECK(le_drift_fading(&g_drift) == 0);
        CHECK(what == 0 ? g_drift.mode == 1 : g_drift.c.filter_type == 1);
      }
    }
    const float level = drift_peak(a, 32);
    float diff = 0.0f;
    for (int32_t i = 0; i < N; ++i) diff = fmaxf(diff, fabsf(a[i] - b[i]));
    CHECK(level > 0.05f);
    CHECK(diff < 1e-3f * level);
  }
  drift_init(&g_drift, DRIFT_SR);
  CHECK(le_drift_note_on(&g_drift, 1, 60, 127, 0) == 0);
  CHECK(le_drift_note_on(&g_drift, 2, 64, 127, 0) == 0);
  le_drift_render(&g_drift, a, r, 64);
  le_drift_cut(&g_drift);
  drift_set(&g_drift, LE_DRIFT_VOICE_MODE, 1.0f);
  le_drift_render(&g_drift, a, r, 32);
  CHECK(g_drift.mode == 0 && le_drift_fading(&g_drift) == 2);
  CHECK(le_drift_note_on(&g_drift, 3, 67, 127, 0) == 0);
  CHECK(g_drift.mode == 1 && g_drift.mono_n == 1 && g_drift.mono_current == 67);
}

static void* drift_init_on_thread(void* arg) {
  CHECK(le_drift_init((le_drift*)arg, DRIFT_SR) == 0);
  return NULL;
}

/* Devices initialized on two threads at once share the note-gain table,
 * built once: each plays a note exactly as a device initialized here. */
static void test_drift_tables_built_once(void) {
  printf("test_drift_tables_built_once\n");
  enum { N = 480 };
  static le_drift dev[2];
  static float out[3][N], r[N];
  pthread_t t[2];
  for (int32_t k = 0; k < 2; ++k) CHECK(pthread_create(&t[k], NULL, drift_init_on_thread, &dev[k]) == 0);
  for (int32_t k = 0; k < 2; ++k) CHECK(pthread_join(t[k], NULL) == 0);
  drift_init(&g_drift, DRIFT_SR);
  for (int32_t k = 0; k < 3; ++k) {
    le_drift* d = k < 2 ? &dev[k] : &g_drift;
    CHECK(le_drift_note_on(d, 1, 30, 100, 0) == 0);
    le_drift_render(d, out[k], r, N);
    const float g = drift_lane(d, 0)->note_gain;
    CHECK(g > 0.0f && g < 1.0f);
  }
  CHECK(drift_peak(out[2], N) > 0.0f);
  CHECK(memcmp(out[0], out[2], sizeof out[0]) == 0);
  CHECK(memcmp(out[1], out[2], sizeof out[1]) == 0);
}

/* FNV-1a over the bits of `n` samples, continuing from `h`. */
static uint32_t drift_hash(uint32_t h, const float* x, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    uint32_t u;
    memcpy(&u, &x[i], sizeof(u));
    h = (h ^ u) * 16777619u;
  }
  return h;
}

/* Drift's arithmetic fuses a multiply-add only where its code says fmaf, in
 * every build, these tests' too: a note through each filter gives the same
 * bits as the build its renders are checked with. No C library's rounding
 * reaches these bits, so they are the same on every platform. The settings
 * sit where the parameter curves take pow of 0 or 1, which C defines
 * exactly. The two filter frequencies, the curve that takes log2, end up at
 * the filters' limits: velocity drives the low-pass past 20 kHz, and the
 * high-pass sits below its 20 Hz floor. The note is below the loudness
 * table's first band. The rest calls only sqrtf, fmaf, fabsf, fminf,
 * fmaxf, floorf and copysign, which are exact everywhere. */
static void test_drift_no_contraction(void) {
  printf("test_drift_no_contraction\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const int32_t lo[] = {
      LE_DRIFT_ENV1_ATTACK, LE_DRIFT_ENV1_DECAY, LE_DRIFT_ENV1_RELEASE,
      LE_DRIFT_ENV2_ATTACK, LE_DRIFT_ENV2_DECAY, LE_DRIFT_ENV2_RELEASE,
      LE_DRIFT_CYC_RATE,    LE_DRIFT_CYC_TIME,   LE_DRIFT_LFO_RATE,
      LE_DRIFT_LFO_TIME,    LE_DRIFT_FILTER_HP_FREQ};
  static const int32_t hi[] = {LE_DRIFT_OSC1_GAIN, LE_DRIFT_OSC2_GAIN,
                               LE_DRIFT_FILTER_FREQ, LE_DRIFT_FILTER_MOD_AMOUNT1,
                               LE_DRIFT_VOLUME};
  uint32_t h = 2166136261u;
  for (int32_t type = 0; type < 2; ++type) {
    float v[LE_DRIFT_PARAMS];
    for (int32_t p = 0; p < LE_DRIFT_PARAMS; ++p) v[p] = le_drift_default(p);
    /* le_drift_clamp takes these to the ends of their ranges */
    for (size_t i = 0; i < sizeof lo / sizeof lo[0]; ++i) v[lo[i]] = -1e9f;
    for (size_t i = 0; i < sizeof hi / sizeof hi[0]; ++i) v[hi[i]] = 1e9f;
    v[LE_DRIFT_FILTER_TYPE] = (float)type;
    v[LE_DRIFT_FILTER_MOD_SOURCE1] = (float)LE_DRIFT_SRC_VELOCITY;
    v[LE_DRIFT_TRANSPOSE] = 48.0f;
    drift_init(&g_drift, DRIFT_SR);
    le_drift_set_values(&g_drift, v);
    CHECK(le_drift_note_on(&g_drift, 1, 12, 127, 0) == 0);
    le_drift_render(&g_drift, l, r, N / 2);
    le_drift_note_off(&g_drift, 1);
    le_drift_render(&g_drift, l + N / 2, r + N / 2, N / 2);
    CHECK(drift_peak(l, N) > 0.01f);
    h = drift_hash(drift_hash(h, l, N), r, N);
  }
  CHECK(h == 0xb3fc97d1u);
}

/* ---- an idle slot keeps the device's time running ---- */

/* A device driven directly, as the gap tests compare a slot with it. */
typedef struct gap_device {
  void* d;
  int32_t (*note_on)(void* d, uint32_t origin, int32_t note, int32_t velocity, int chord);
  void (*note_off)(void* d, uint32_t origin);
  void (*render)(void* d, float* left, float* right, int32_t frames);
} gap_device;

enum { GAP_N = 96000, GAP_OFF = 4800, GAP_AGAIN = 81600 };

/* A note at frame 0, released at GAP_OFF, a second note at GAP_AGAIN after
 * the device has fallen silent, GAP_N frames in all in 64-frame blocks: slot
 * 1 playing device `id` with `values` against `ref`, a fresh instance of the
 * device rendered every block through the same notes. `inst` gives the
 * slot's instance; it must have gone silent (no voice active or fading)
 * before the second note. */
static void gap_check(int32_t id, const float* values, gap_device ref,
                      void* (*inst)(le_engine* e), int32_t (*silent)(const void* d)) {
  static float ref_l[GAP_N], ref_r[GAP_N], l[GAP_N], r[GAP_N];
  le_engine* e = ins_engine(INS_SR);
  drift_run(e, 640, 64, 1, NULL, NULL);
  CHECK(le_engine_set_instrument_device(e, 1, id, values) == LE_OK);
  int went_silent = 0;
  for (int32_t at = 0; at < GAP_N; at += 64) {
    if (at == 0 || at == GAP_AGAIN) {
      CHECK(ref.note_on(ref.d, ins_origin(1), 57, 100, 0) == 0);
      CHECK(le_engine_instrument_note_on(e, 1, 1, 57, 100) == LE_OK);
    } else if (at == GAP_OFF) {
      ref.note_off(ref.d, ins_origin(1));
      CHECK(le_engine_instrument_note_off(e, 1) == LE_OK);
    }
    ref.render(ref.d, ref_l + at, ref_r + at, 64);
    drift_run(e, 64, 64, 1, l + at, r + at);
    if (at > GAP_OFF && at < GAP_AGAIN && silent(inst(e))) went_silent = 1;
  }
  CHECK(went_silent);
  CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
  CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
  le_engine_destroy(e);
}

static int32_t gap_drift_on(void* d, uint32_t o, int32_t n, int32_t v, int c) {
  return le_drift_note_on(d, o, n, v, c);
}
static void gap_drift_off(void* d, uint32_t o) { le_drift_note_off(d, o); }
static void gap_drift_render(void* d, float* l, float* r, int32_t n) {
  le_drift_render(d, l, r, n);
}
static void* gap_drift_inst(le_engine* e) { return eng_drift(e, 1); }
static int32_t gap_drift_silent(const void* d) {
  return le_drift_active(d) == 0 && le_drift_fading(d) == 0;
}

/* Drift with a slow LFO on pitch that the notes do not restart. */
static void test_engine_drift_idle_slot_keeps_time(void) {
  printf("test_engine_drift_idle_slot_keeps_time\n");
  float values[LE_DRIFT_PARAMS];
  for (int p = 0; p < LE_DRIFT_PARAMS; ++p) values[p] = le_drift_default(p);
  values[LE_DRIFT_LFO_RETRIGGER] = 0.0f;
  values[LE_DRIFT_LFO_RATE] = 0.7f;
  values[LE_DRIFT_LFO_AMOUNT] = 1.0f;
  values[LE_DRIFT_PITCH_MOD_SOURCE1] = (float)LE_DRIFT_SRC_LFO;
  values[LE_DRIFT_PITCH_MOD_AMOUNT1] = 0.5f;
  values[LE_DRIFT_ENV1_RELEASE] = 0.05f;
  drift_init(&g_drift, INS_SR);
  le_drift_set_values(&g_drift, values);
  le_drift_set_voice_limit(&g_drift, 32);
  const gap_device ref = {&g_drift, gap_drift_on, gap_drift_off, gap_drift_render};
  gap_check(LE_INST_DEVICE_DRIFT, values, ref, gap_drift_inst, gap_drift_silent);
}

static void run_drift_tests(void) {
  test_drift_no_contraction();
  test_drift_tables_built_once();
  test_drift_every_type_renders();
  test_drift_filter_self_oscillates();
  test_drift_oscillators_band_limited();
  test_drift_envelope_shapes();
  test_drift_block_size_invariant();
  test_drift_voice_modes();
  test_drift_allocation();
  test_drift_sustain_cut_and_release_matching();
  test_drift_mode_change_resets_voices();
  test_drift_retriggered_attack_keeps_its_time();
  test_drift_lfo_rate_modes();
  test_drift_shark_tooth_shape();
  test_drift_reset_phase();
  test_drift_reset_phase_restart_waits();
  test_drift_glide_in_hertz();
  test_drift_block_reset_lfo_phase();
  test_drift_filter2_starts_at_rest();
  test_drift_depth_offsets();
  test_drift_sample_hold_steps();
  test_drift_ratio_lfo_is_phase_modulation();
  test_drift_mono_lanes();
  test_drift_filter_input_clips_asymmetrically();
  test_drift_voice_blocks();
  test_drift_silent_voices_run();
  test_drift_filter1_output_saturates();
  test_drift_mono_glides_only_held();
  test_drift_filter_type_switch_is_smooth();
  test_drift_noise_floor();
  test_drift_filter1_no_ringing_peak();
  test_drift_stopped_block_restarts_lowpass();
  test_drift_mono_chord_release_keeps_its_note();
  test_drift_mono_same_note_two_sources();
  test_drift_mono_full_stack();
  test_drift_restruck_note_order();
  test_drift_mono_voice_limit();
  test_drift_mono_limit_fades_highest_lanes();
  test_drift_same_note_two_sources();
  test_drift_switch_waits_for_fade();
  test_engine_drift_slot_matches_offline();
  test_engine_drift_idle_slot_keeps_time();
  test_engine_drift_voice_budget();
  test_engine_drift_budget_fades_oldest_patch_voice();
  test_engine_drift_budget_fades_oldest_device_voice();
  test_engine_drift_budget_unison_counts_what_it_faded();
  test_engine_devices_budget_fades_oldest();
  test_engine_drift_budget_fades_released_tail_first();
  test_engine_drift_budget_counts_midi_notes();
  test_engine_drift_preset_load_fades_in_its_own_values();
  test_inst_device_defaults();
  test_engine_drift_params_and_switching();
  test_engine_drift_refusals();
  test_engine_drift_midi();
  test_engine_devices_configure_reinitialises_used();
}
