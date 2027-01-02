/* SEG-109: the drum pads. Its own module first (impulse_voice.c, driven
 * directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_sampler.h (ins_* helpers,
 * drift_run, drift_peak). The samples are made up here, never a file. */

#include "impulse_voice.h"
#include "le_math.h" /* le_cosf, the pan gains the tests expect */

static le_impulse g_imp;

enum { IMP_SR = 48000, IMP_FRAMES = 6000 };
/* a sample of whole 16-bit steps, the same as floats and as int16,
 * interleaved stereo (mono reads the first IMP_FRAMES) */
static float g_imp_f[2 * IMP_FRAMES];
static int16_t g_imp_i[2 * IMP_FRAMES];

static void imp_fixture(void) {
  uint32_t s = 777u;
  for (int32_t i = 0; i < 2 * IMP_FRAMES; ++i) {
    s = s * 1664525u + 1013904223u;
    const int16_t v = (int16_t)((int32_t)(s >> 16) - 32768);
    g_imp_i[i] = v;
    g_imp_f[i] = (float)v / 32768.0f;
  }
}

static void imp_set(le_impulse* d, int32_t p, float v) {
  static float vals[LE_IMPULSE_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_impulse_set_values(d, vals);
}

/* Markers with the first slice past the first 40 ms, so the first segment
 * plays the sample as it is. */
static const int32_t kImpMarkers[3] = {0, 3000, IMP_FRAMES};

/* A fresh device whose pad `pad` holds the fixture (int16 or float, mono
 * or stereo) at the engine's rate, from frame 0 to the end; Gate decay, so
 * a held note keeps its level. */
static void imp_reference(le_impulse* d, int32_t pad, int is16, int32_t channels) {
  le_pad_samples_free(&d->samples);
  CHECK(le_impulse_init(d, IMP_SR) == 0);
  imp_fixture();
  const double z[LE_PAD_SAMPLE_SETTINGS] = {(double)pad, 0.0, (double)IMP_FRAMES};
  CHECK(le_pad_samples_begin(&d->samples) == 0);
  CHECK(le_pad_samples_add(&d->samples, z, is16 ? g_imp_i : NULL, is16 ? NULL : g_imp_f, IMP_FRAMES,
                              channels, IMP_SR, kImpMarkers, 3) == 0);
  CHECK(le_pad_samples_commit(&d->samples) == 0);
  imp_set(d, LE_IMP_PAD_INDEX(pad, LE_IMP_DECAY_MODE), 1.0f);
}

/* The first segment plays the sample as it is, times the centre pan's gain
 * on each side; 16-bit samples play as the same floats. */
static void test_impulse_plays_the_sample(void) {
  printf("test_impulse_plays_the_sample\n");
  enum { N = 2000 };
  static float l[N], r[N], l16[N], r16[N];
  for (int32_t channels = 1; channels <= 2; ++channels) {
    imp_reference(&g_imp, 0, 0, channels);
    CHECK(le_impulse_note_on(&g_imp, 1, 60, 100, 0) == 0);
    le_impulse_render(&g_imp, l, r, N);
    /* the centre pan: cos(pi/4) on the left, cos(pi/2 - pi/4) on the right,
     * each angle rounded to a float */
    const float cl = le_cosf(0.78539819f);
    const float cr = le_cosf((float)(1.5707963267948966 - (double)0.78539819f));
    int same = 1;
    for (int32_t i = 0; i < N; ++i) {
      const float x = channels == 1 ? g_imp_f[i] : g_imp_f[2 * i];
      const float y = channels == 1 ? g_imp_f[i] : g_imp_f[2 * i + 1];
      same &= l[i] == x * cl && r[i] == y * cr;
    }
    CHECK(same);
    imp_reference(&g_imp, 0, 1, channels);
    CHECK(le_impulse_note_on(&g_imp, 1, 60, 100, 0) == 0);
    le_impulse_render(&g_imp, l16, r16, N);
    CHECK(memcmp(l, l16, sizeof(l)) == 0 && memcmp(r, r16, sizeof(r)) == 0);
  }
  le_pad_samples_free(&g_imp.samples);
}

/* Each pad has its key; another key, or a pad with no sample, is silent. */
static void test_impulse_keys(void) {
  printf("test_impulse_keys\n");
  enum { N = 256 };
  static float l[N], r[N];
  static const int32_t keys[8] = {60, 62, 64, 65, 67, 69, 71, 72};
  for (int32_t pad = 0; pad < 8; ++pad) {
    imp_reference(&g_imp, pad, 0, 1);
    for (int32_t k = 0; k < 128; ++k) {
      if (k == keys[pad]) continue;
      CHECK(le_impulse_note_on(&g_imp, (uint32_t)k, k, 100, 1) == 0);
    }
    le_impulse_render(&g_imp, l, r, N);
    CHECK(drift_peak(l, N) == 0.0f && le_impulse_active(&g_imp) == 0);
    CHECK(le_impulse_note_on(&g_imp, 200, keys[pad], 100, 1) == 0);
    le_impulse_render(&g_imp, l, r, N);
    CHECK(drift_peak(l, N) > 0.0f && le_impulse_active(&g_imp) == 1);
    CHECK(le_impulse_held(&g_imp, 200));
  }
  CHECK(le_impulse_note_on(&g_imp, 1, -1, 100, 0) == -1);
  CHECK(le_impulse_note_on(&g_imp, 1, 60, 0, 0) == -1);
  le_pad_samples_free(&g_imp.samples);
}

/* Solo plays only the highest soloed pad; Mute silences a pad unless it is
 * soloed. */
static void test_impulse_solo_and_mute(void) {
  printf("test_impulse_solo_and_mute\n");
  imp_reference(&g_imp, 0, 0, 1);
  const double z[LE_PAD_SAMPLE_SETTINGS] = {2.0, 0.0, (double)IMP_FRAMES};
  CHECK(le_pad_samples_begin(&g_imp.samples) == 0);
  const double z0[LE_PAD_SAMPLE_SETTINGS] = {0.0, 0.0, (double)IMP_FRAMES};
  CHECK(le_pad_samples_add(&g_imp.samples, z0, NULL, g_imp_f, IMP_FRAMES, 1, IMP_SR, NULL, 0) == 0);
  CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, IMP_FRAMES, 1, IMP_SR, NULL, 0) == 0);
  /* in a mapping of its own, which the system has back once it is freed */
  CHECK(le_rt_size(g_imp.samples.building->samples[0].samples) >= IMP_FRAMES * sizeof(float));
  CHECK(le_pad_samples_commit(&g_imp.samples) == 0);
  imp_set(&g_imp, LE_IMP_PAD_INDEX(2, LE_IMP_SOLO), 1.0f);
  CHECK(le_impulse_note_on(&g_imp, 1, 60, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 0); /* the samples are taken at this note */
  CHECK(le_impulse_note_on(&g_imp, 2, 64, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 1);
  imp_set(&g_imp, LE_IMP_PAD_INDEX(2, LE_IMP_MUTE), 1.0f);
  le_impulse_note_off(&g_imp, 2);
  CHECK(le_impulse_note_on(&g_imp, 3, 64, 90, 1) == 0); /* soloed and muted plays */
  CHECK(le_impulse_active(&g_imp) == 2);
  imp_set(&g_imp, LE_IMP_PAD_INDEX(2, LE_IMP_SOLO), 0.0f);
  le_impulse_cut(&g_imp);
  CHECK(le_impulse_active(&g_imp) == 0 && le_impulse_fading(&g_imp) == 2);
  CHECK(le_impulse_note_on(&g_imp, 4, 64, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 0);
  CHECK(le_impulse_note_on(&g_imp, 5, 60, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 1);
  le_pad_samples_free(&g_imp.samples);
}

/* Trigger: the decay runs from the note's start and ends the voice after
 * the decay's length, whatever the note-off; Gate holds until the note-off
 * and then decays. */
static void test_impulse_decay(void) {
  printf("test_impulse_decay\n");
  enum { N = 4800 };
  static float l[N], r[N];
  imp_reference(&g_imp, 0, 0, 1);
  imp_set(&g_imp, LE_IMP_PAD_INDEX(0, LE_IMP_DECAY_MODE), 0.0f);
  imp_set(&g_imp, LE_IMP_PAD_INDEX(0, LE_IMP_DECAY), 50.0f);
  CHECK(le_impulse_note_on(&g_imp, 1, 60, 100, 0) == 0);
  le_impulse_note_off(&g_imp, 1);
  le_impulse_render(&g_imp, l, r, N);
  /* 50 ms at 48 kHz: 2400 samples, the last of them near -84 dB */
  int32_t last = -1;
  for (int32_t i = 0; i < N; ++i) {
    if (l[i] != 0.0f) last = i;
  }
  CHECK(last >= 2390 && last < 2400);
  CHECK(fabsf(l[2398]) < 1e-3f);
  CHECK(le_impulse_active(&g_imp) == 0);
  /* Gate: full level while held, then the same decay */
  imp_set(&g_imp, LE_IMP_PAD_INDEX(0, LE_IMP_DECAY_MODE), 1.0f);
  CHECK(le_impulse_note_on(&g_imp, 2, 60, 100, 0) == 0);
  le_impulse_render(&g_imp, l, r, 1000);
  CHECK(l[999] == g_imp_f[999] * le_cosf(0.78539819f));
  le_impulse_note_off(&g_imp, 2);
  CHECK(!le_impulse_held(&g_imp, 2));
  le_impulse_render(&g_imp, l, r, 2400);
  CHECK(le_impulse_active(&g_imp) == 0);
  le_pad_samples_free(&g_imp.samples);
}

/* Ten voices, at most three on a pad; a held key does not start again;
 * with the link on, pads 7 and 8 choke each other. */
static void test_impulse_voices(void) {
  printf("test_impulse_voices\n");
  enum { N = 64 };
  static float l[N], r[N];
  imp_reference(&g_imp, 0, 0, 1);
  CHECK(le_impulse_note_on(&g_imp, 1, 60, 100, 1) == 0);
  CHECK(le_impulse_note_on(&g_imp, 2, 60, 100, 1) == 0); /* held: dropped */
  CHECK(le_impulse_active(&g_imp) == 1);
  for (uint32_t k = 3; k < 9; ++k) {
    le_impulse_note_off(&g_imp, k - 1 == 2 ? 1 : k - 1);
    CHECK(le_impulse_note_on(&g_imp, k, 60, 100, 1) == 0);
    le_impulse_render(&g_imp, l, r, N);
    CHECK(le_impulse_active(&g_imp) <= 3);
  }
  CHECK(le_impulse_active(&g_imp) == 3);
  le_impulse_cut(&g_imp);
  le_impulse_render(&g_imp, l, r, N);
  /* the link */
  const double z7[LE_PAD_SAMPLE_SETTINGS] = {6.0, 0.0, (double)IMP_FRAMES};
  const double z8[LE_PAD_SAMPLE_SETTINGS] = {7.0, 0.0, (double)IMP_FRAMES};
  CHECK(le_pad_samples_begin(&g_imp.samples) == 0);
  CHECK(le_pad_samples_add(&g_imp.samples, z7, NULL, g_imp_f, IMP_FRAMES, 1, IMP_SR, NULL, 0) == 0);
  CHECK(le_pad_samples_add(&g_imp.samples, z8, NULL, g_imp_f, IMP_FRAMES, 1, IMP_SR, NULL, 0) == 0);
  CHECK(le_pad_samples_commit(&g_imp.samples) == 0);
  for (int32_t k = 0; k < 15; ++k) le_impulse_render(&g_imp, l, r, N);
  CHECK(le_impulse_note_on(&g_imp, 10, 71, 100, 1) == 0);
  CHECK(le_impulse_note_on(&g_imp, 11, 72, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 2);
  imp_set(&g_imp, LE_IMP_LINK_7_8, 1.0f);
  le_impulse_note_off(&g_imp, 10);
  CHECK(le_impulse_note_on(&g_imp, 12, 71, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 2); /* the 72 stopped, the first 71 rings */
  CHECK(!le_impulse_held(&g_imp, 11) && le_impulse_held(&g_imp, 12));
  le_impulse_set_voice_limit(&g_imp, 1);
  CHECK(le_impulse_active(&g_imp) == 1);
  CHECK(le_impulse_oldest(&g_imp, 0) != UINT64_MAX);
  CHECK(le_impulse_fade_oldest(&g_imp, 0) == 1);
  CHECK(le_impulse_oldest(&g_imp, 0) == UINT64_MAX);
  le_pad_samples_free(&g_imp.samples);
}

/* A voice that ends after its note-off frees its place in the table, so a
 * later note takes that place instead of stealing a voice still sounding;
 * a voice that ends while its key is held keeps its place. A key held by
 * one origin is not struck again from the same origin. */
static void test_impulse_ended_voices_free_their_place(void) {
  printf("test_impulse_ended_voices_free_their_place\n");
  enum { N = 960 };
  static float l[N], r[N];
  le_pad_samples_free(&g_imp.samples);
  CHECK(le_impulse_init(&g_imp, IMP_SR) == 0);
  imp_fixture();
  CHECK(le_pad_samples_begin(&g_imp.samples) == 0);
  for (int32_t pad = 0; pad < 4; ++pad) {
    const double z[LE_PAD_SAMPLE_SETTINGS] = {(double)pad, 0.0, (double)IMP_FRAMES};
    CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, IMP_FRAMES, 1, IMP_SR, NULL, 0) == 0);
  }
  CHECK(le_pad_samples_commit(&g_imp.samples) == 0);
  static const int32_t keys[4] = {60, 62, 64, 65};
  uint32_t origin = 1;
  /* six notes on three pads, let go, played to their ends */
  for (int32_t pad = 0; pad < 3; ++pad) {
    for (int32_t k = 0; k < 2; ++k) {
      CHECK(le_impulse_note_on(&g_imp, origin, keys[pad], 100, 1) == 0);
      le_impulse_note_off(&g_imp, origin++);
      for (int32_t t = 0; t < IMP_FRAMES + N; t += N) le_impulse_render(&g_imp, l, r, N);
      CHECK(le_impulse_active(&g_imp) == 0);
    }
  }
  /* three on the fourth pad, the first two still sounding when the third
   * starts: none is stolen */
  for (int32_t k = 0; k < 3; ++k) {
    CHECK(le_impulse_note_on(&g_imp, origin, 65, 100, 1) == 0);
    le_impulse_note_off(&g_imp, origin++);
    le_impulse_render(&g_imp, l, r, N);
  }
  CHECK(le_impulse_active(&g_imp) == 3);
  le_impulse_cut(&g_imp);
  le_impulse_render(&g_imp, l, r, N);
  /* a held key: the same origin striking it again is dropped */
  CHECK(le_impulse_note_on(&g_imp, 50, 60, 100, 0) == 0);
  le_impulse_render(&g_imp, l, r, 100);
  CHECK(le_impulse_note_on(&g_imp, 50, 60, 100, 0) == 0);
  CHECK(le_impulse_active(&g_imp) == 1);
  CHECK(le_impulse_held(&g_imp, 50));
  /* played to its end while held, it still holds the key */
  for (int32_t t = 0; t < IMP_FRAMES + N; t += N) le_impulse_render(&g_imp, l, r, N);
  CHECK(le_impulse_active(&g_imp) == 0);
  CHECK(le_impulse_note_on(&g_imp, 51, 60, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 0);
  le_impulse_note_off(&g_imp, 50);
  CHECK(le_impulse_note_on(&g_imp, 51, 60, 100, 1) == 0);
  CHECK(le_impulse_active(&g_imp) == 1);
  /* the sustain pedal holds nothing: the note-off lets the key go */
  CHECK(le_impulse_sustain(&g_imp, 99, 1) == 0);
  CHECK(g_imp.sustain_n == 0);
  le_impulse_note_off(&g_imp, 51);
  CHECK(!le_impulse_held(&g_imp, 51));
  CHECK(le_impulse_note_on(&g_imp, 52, 60, 100, 1) == 0);
  CHECK(le_impulse_held(&g_imp, 52));
  CHECK(le_impulse_sustain(NULL, 99, 1) == -1);
  le_pad_samples_free(&g_imp.samples);
}

/* Global Volume follows a playing voice; a slot's own volume waits for the
 * next note. */
static void test_impulse_global_volume_is_live(void) {
  printf("test_impulse_global_volume_is_live\n");
  enum { N = 100 };
  static float a[N], b[N], c[N], r[N];
  imp_reference(&g_imp, 0, 0, 1);
  CHECK(le_impulse_note_on(&g_imp, 1, 60, 100, 1) == 0);
  le_impulse_render(&g_imp, a, r, N);
  imp_set(&g_imp, LE_IMP_PAD_INDEX(0, LE_IMP_VOLUME), -20.0f);
  le_impulse_render(&g_imp, b, r, N);
  imp_set(&g_imp, LE_IMP_GLOBAL_VOLUME, -20.0f);
  le_impulse_render(&g_imp, c, r, N);
  const float gv = le_exp10f(-1.0f);
  for (int32_t i = 0; i < N; ++i) {
    CHECK(b[i] == g_imp_f[N + i] * le_cosf(0.78539819f));
    CHECK(c[i] == g_imp_f[2 * N + i] * (le_cosf(0.78539819f) * gv));
  }
  (void)a;
  le_pad_samples_free(&g_imp.samples);
}

/* Every stretch mode, filter, saturator and random amount plays a bounded
 * sound that ends. */
static void test_impulse_extremes(void) {
  printf("test_impulse_extremes\n");
  enum { N = 48000 };
  static float l[N], r[N];
  for (int32_t mode = 0; mode < 2; ++mode) {
    for (int32_t type = -1; type < 7; ++type) {
      imp_reference(&g_imp, 3, mode, 2);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_DECAY_MODE), 0.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_STRETCH_MODE), (float)mode);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_STRETCH), 0.7f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_TUNE), -12.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_TUNE_RANDOM), 1.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_SOFT), 1.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_START), 10.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_SAT_ON), 1.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_DRIVE), 36.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_FILTER_ON), type >= 0 ? 1.0f : 0.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_FILTER_TYPE), (float)(type < 0 ? 0 : type));
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_FILTER_FREQ), 800.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_FILTER_RES), 10.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_FILTER_RANDOM), 1.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_PAN_RANDOM), 1.0f);
      imp_set(&g_imp, LE_IMP_PAD_INDEX(3, LE_IMP_DECAY), 500.0f);
      imp_set(&g_imp, LE_IMP_GLOBAL_TIME, 0.5f);
      CHECK(le_impulse_note_on(&g_imp, 1, 65, 127, 0) == 0);
      le_impulse_render(&g_imp, l, r, N);
      int ok = 1;
      for (int32_t i = 0; i < N; ++i) ok &= isfinite(l[i]) && fabsf(l[i]) < 64.0f;
      CHECK(ok);
      CHECK(drift_peak(l, N) > 0.0f);
      CHECK(le_impulse_active(&g_imp) == 0);
    }
  }
  le_pad_samples_free(&g_imp.samples);
}

/* The sample calls check their arguments, and the values their ranges. */
static void test_impulse_arguments(void) {
  printf("test_impulse_arguments\n");
  le_pad_samples_free(&g_imp.samples);
  CHECK(le_impulse_init(&g_imp, IMP_SR) == 0);
  const double z[LE_PAD_SAMPLE_SETTINGS] = {0.0, 0.0, 100.0};
  const double bad_pad[LE_PAD_SAMPLE_SETTINGS] = {8.0, 0.0, 100.0};
  const double nan_pad[LE_PAD_SAMPLE_SETTINGS] = {0.0, NAN, 100.0};
  static const int32_t back[2] = {10, 5};
  CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, 100, 1, IMP_SR, NULL, 0) == -1);
  CHECK(le_pad_samples_commit(&g_imp.samples) == -1);
  CHECK(le_pad_samples_begin(&g_imp.samples) == 0);
  CHECK(le_pad_samples_add(&g_imp.samples, bad_pad, NULL, g_imp_f, 100, 1, IMP_SR, NULL, 0) == -1);
  CHECK(le_pad_samples_add(&g_imp.samples, nan_pad, NULL, g_imp_f, 100, 1, IMP_SR, NULL, 0) == -1);
  CHECK(le_pad_samples_add(&g_imp.samples, z, g_imp_i, g_imp_f, 100, 1, IMP_SR, NULL, 0) == -1);
  CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, 100, 3, IMP_SR, NULL, 0) == -1);
  CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, 100, 1, IMP_SR, back, 2) == -1);
  CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, 100, 1, IMP_SR, NULL, 2) == -1);
  CHECK(le_pad_samples_add(&g_imp.samples, z, NULL, g_imp_f, 100, 1, IMP_SR, NULL, 0) == 0);
  /* a pad given twice plays the last */
  CHECK(le_pad_samples_add(&g_imp.samples, z, g_imp_i, NULL, 100, 1, IMP_SR, NULL, 0) == 0);
  CHECK(g_imp.samples.building->count == 1 && g_imp.samples.building->samples[0].is16);
  CHECK(le_pad_samples_commit(&g_imp.samples) == 0);
  CHECK(le_impulse_clamp(LE_IMP_GLOBAL_VOLUME, 99.0f) == 36.0f);
  CHECK(le_impulse_clamp(LE_IMP_PAD_INDEX(7, LE_IMP_FILTER_TYPE), 2.6f) == 3.0f);
  CHECK(le_impulse_clamp(LE_IMP_PAD_INDEX(7, LE_IMP_DECAY), NAN) == 1000.0f);
  CHECK(le_impulse_clamp(LE_IMPULSE_PARAMS, 1.0f) == 0.0f);
  CHECK(le_impulse_default(LE_IMP_PAD_INDEX(0, LE_IMP_FILTER_FREQ)) == 18500.0f);
  le_pad_samples_free(&g_imp.samples);
}

/* An engine slot plays what the module plays offline, in any block size;
 * the engine's sample calls check their slot. */
static void test_engine_impulse_slot_matches_offline(void) {
  printf("test_engine_impulse_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  imp_fixture();
  const double z[LE_PAD_SAMPLE_SETTINGS] = {4.0, 100.0, (double)IMP_FRAMES};
  le_pad_samples_free(&g_imp.samples);
  CHECK(le_impulse_init(&g_imp, INS_SR) == 0);
  le_impulse_set_voice_limit(&g_imp, 32);
  CHECK(le_pad_samples_begin(&g_imp.samples) == 0);
  CHECK(le_pad_samples_add(&g_imp.samples, z, g_imp_i, NULL, IMP_FRAMES, 2, 44100, kImpMarkers, 3) ==
        0);
  CHECK(le_pad_samples_commit(&g_imp.samples) == 0);
  CHECK(le_impulse_note_on(&g_imp, ins_origin(1), 67, 100, 0) == 0);
  le_impulse_render(&g_imp, ref_l, ref_r, N);
  CHECK(drift_peak(ref_l, N) > 0.01f);
  static const int32_t blocks[] = {48, 64, 1, 127, 512};
  for (int b = 0; b < 5; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_IMPULSE, 0, -1) == LE_OK);
    CHECK(le_engine_add_pad_sample(e, LE_INST_DEVICE_IMPULSE, 0, -1, z, g_imp_i, NULL, IMP_FRAMES, 2, 44100, kImpMarkers,
                                       3) == LE_OK);
    CHECK(le_engine_commit_pad_samples(e, LE_INST_DEVICE_IMPULSE, 0, -1) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_IMPULSE, NULL) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 67, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_IMPULSE);
    CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_IMPULSE, LE_MAX_INSTRUMENTS, -1) == LE_ERR_INVALID);
    CHECK(le_engine_add_pad_sample(e, LE_INST_DEVICE_IMPULSE, -1, -1, z, g_imp_i, NULL, IMP_FRAMES, 1, 44100, NULL, 0) ==
          LE_ERR_INVALID);
    CHECK(le_engine_add_pad_sample(e, LE_INST_DEVICE_IMPULSE, 0, -1, z, g_imp_i, NULL, IMP_FRAMES, 1, 44100, NULL, 0) ==
          LE_ERR_INVALID);
    CHECK(le_engine_commit_pad_samples(e, LE_INST_DEVICE_IMPULSE, 0, -1) == LE_ERR_INVALID);
    CHECK(le_engine_commit_pad_samples(NULL, LE_INST_DEVICE_IMPULSE, 0, -1) == LE_ERR_INVALID);
    /* a set committed and never taken is freed with the engine */
    CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_IMPULSE, 1, -1) == LE_OK);
    CHECK(le_engine_add_pad_sample(e, LE_INST_DEVICE_IMPULSE, 1, -1, z, NULL, g_imp_f, IMP_FRAMES, 1, 44100, NULL, 0) ==
          LE_OK);
    CHECK(le_engine_commit_pad_samples(e, LE_INST_DEVICE_IMPULSE, 1, -1) == LE_OK);
    CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_IMPULSE, 2, -1) == LE_OK);
    le_engine_destroy(e);
  }
  le_pad_samples_free(&g_imp.samples);
}

/* Pads of one file share its samples (SEG-333), also once the pad they were
 * copied for plays another. */
static void test_pads_share_a_sample(void) {
  printf("test_pads_share_a_sample\n");
  imp_fixture();
  static le_pad_samples d;
  double z[LE_PAD_SAMPLE_SETTINGS] = {2.0, 100.0, 500.0};
  CHECK(le_pad_samples_share(&d, z, 2, NULL, 0) == -1);
  CHECK(le_pad_samples_begin(&d) == 0);
  CHECK(le_pad_samples_share(&d, z, 2, NULL, 0) == -1);
  CHECK(le_pad_samples_add(&d, z, g_imp_i, NULL, IMP_FRAMES, 2, 44100, kImpMarkers, 3) == 0);
  for (int pad = 3; pad < 5; ++pad) {
    z[LE_PAD_SAMPLE_PAD] = pad;
    CHECK(le_pad_samples_share(&d, z, pad - 1, kImpMarkers, 2) == 0);
  }
  /* the pad's own sample again, then another for it */
  z[LE_PAD_SAMPLE_PAD] = 2.0;
  CHECK(le_pad_samples_share(&d, z, 2, kImpMarkers, 1) == 0);
  CHECK(d.building->samples[0].marker_count == 1);
  CHECK(d.building->samples[0].samples == d.building->samples[1].samples);
  CHECK(le_pad_samples_add(&d, z, NULL, g_imp_f, IMP_FRAMES, 1, 44100, NULL, 0) == 0);
  CHECK(le_pad_samples_commit(&d) == 0);
  CHECK(le_pad_samples_take(&d, 0) == 1);
  CHECK(d.live->count == 3);
  const le_pad_sample* three = le_pad_samples_of(&d, 3);
  const le_pad_sample* four = le_pad_samples_of(&d, 4);
  CHECK(three != NULL && four != NULL && three->samples == four->samples);
  CHECK(four != NULL && four->marker_count == 2 && four->markers[1] == kImpMarkers[1]);
  for (int32_t f = 0; four != NULL && f < IMP_FRAMES; ++f) {
    if (four->i16[1][f] == g_imp_i[2 * f + 1]) continue;
    CHECK(!"the shared sample is as it was given");
    break;
  }
  le_pad_samples_free(&d);
}

static void run_impulse_tests(void) {
  test_pads_share_a_sample();
  test_impulse_plays_the_sample();
  test_impulse_keys();
  test_impulse_solo_and_mute();
  test_impulse_decay();
  test_impulse_voices();
  test_impulse_ended_voices_free_their_place();
  test_impulse_global_volume_is_live();
  test_impulse_extremes();
  test_impulse_arguments();
  test_engine_impulse_slot_matches_offline();
}
