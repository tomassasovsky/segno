/* SEG-109: the sample player. Its own module first (sampler_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_wavetable.h (opr_* helpers,
 * drift_run, the ins_* helpers). The samples are made up here, never a
 * file. */

#include "sampler_voice.h"

/* the sine: Operator's first wave */
#define LE_OPR_WAVE_FOR_TEST 0

static le_sampler g_smp;

enum { SMP_FRAMES = 4000 };
/* a mono sample of whole 16-bit steps, the same as floats and as int16 */
static float g_smp_f[2 * SMP_FRAMES];
static int16_t g_smp_i[2 * SMP_FRAMES];

static void smp_fixture(void) {
  uint32_t s = 12345u;
  for (int32_t i = 0; i < 2 * SMP_FRAMES; ++i) {
    s = s * 1664525u + 1013904223u;
    const int16_t v = (int16_t)((int32_t)(s >> 16) - 32768);
    g_smp_i[i] = v;
    g_smp_f[i] = (float)v / 32768.0f;
  }
}

/* A zone over every key and velocity, its root `root`, the whole sample. */
static void smp_zone(float* z, int32_t frames, int32_t root) {
  memset(z, 0, sizeof(float) * LE_SAMPLER_ZONE_SETTINGS);
  z[LE_SMP_ZONE_KEY_MAX] = 127.0f;
  z[LE_SMP_ZONE_KEY_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_VEL_MIN] = 1.0f;
  z[LE_SMP_ZONE_VEL_MAX] = 127.0f;
  z[LE_SMP_ZONE_VEL_FADE_MIN] = 1.0f;
  z[LE_SMP_ZONE_VEL_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_SEL_MAX] = 127.0f;
  z[LE_SMP_ZONE_SEL_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_ROOT_KEY] = (float)root;
  z[LE_SMP_ZONE_TUNE_SCALE] = 100.0f;
  z[LE_SMP_ZONE_VOLUME] = 1.0f;
  z[LE_SMP_ZONE_END] = (float)(frames - 1);
  z[LE_SMP_ZONE_SUSTAIN_END] = (float)(frames - 1);
  z[LE_SMP_ZONE_RELEASE_END] = (float)(frames - 1);
  z[LE_SMP_ZONE_RELEASE_MODE] = 3.0f;
}

static void smp_set(le_sampler* d, int32_t p, float v) {
  static float vals[LE_SAMPLER_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_sampler_set_values(d, vals);
}

/* A fresh device with one zone (the fixture as int16 or float, at `rate`)
 * and an amp envelope that holds at 1: a linear decay from 1 to 1. */
static void smp_reference(le_sampler* d, int is16, double rate, int32_t channels) {
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  smp_fixture();
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, is16 ? g_smp_i : NULL, is16 ? NULL : g_smp_f, SMP_FRAMES,
                              channels, rate, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_DECAY_SLOPE, 0.0f);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_DECAY_TIME, 60000.0f);
}

/* The samples' handover: bad calls are refused, a set replaces the last
 * and the one it replaced goes back to be freed. */
static void test_sampler_handover(void) {
  printf("test_sampler_handover\n");
  enum { N = 480 };
  static float l[N], r[N];
  le_sampler* d = &g_smp;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  smp_fixture();
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == -1);
  CHECK(le_sampler_commit_samples(d) == -1);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, NULL, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, g_smp_i, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, 0, 1, 48000.0, NULL, 0, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 3, 48000.0, NULL, 0, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 0.0, NULL, 0, NULL) == -1);
  CHECK(le_sampler_add_sample(d, NULL, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == -1);
  z[LE_SMP_ZONE_DETUNE] = NAN;
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == -1);
  z[LE_SMP_ZONE_DETUNE] = 0.0f;
  for (int32_t i = 0; i < LE_SAMPLER_ZONES_MAX; ++i) {
    CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, 64, 1, 48000.0, NULL, 0, NULL) == 0);
  }
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, 64, 1, 48000.0, NULL, 0, NULL) == -1);
  CHECK(d->building->count == LE_SAMPLER_ZONES_MAX);
  /* begun again: the set begun is dropped */
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(d->building->count == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  CHECK(d->building == NULL);
  CHECK(d->live == NULL);
  le_sampler_render(d, l, r, N);
  le_smp_set* first = d->live;
  CHECK(first != NULL && first->count == 1);
  /* in a mapping of its own, which the system has back once it is freed */
  CHECK(le_rt_size(first->zones[0].samples) >= SMP_FRAMES * sizeof(float));
  CHECK(le_sampler_note_on(d, 1, 60, 100, 0) == 0);
  le_sampler_render(d, l, r, N);
  CHECK(le_sampler_active(d) == 1);
  /* a new set: the voice of the first fades, then the first goes back */
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, g_smp_i, NULL, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  le_sampler_render(d, l, r, N);
  CHECK(d->live != first && d->old == first);
  CHECK(le_sampler_active(d) == 0);
  le_sampler_render(d, l, r, N);
  le_sampler_render(d, l, r, N);
  CHECK(d->old == NULL);
  CHECK(atomic_load(&d->retired) == first);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(atomic_load(&d->retired) == NULL);
  /* two commits before the audio thread takes either: the first is freed */
  CHECK(le_sampler_commit_samples(d) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  le_sampler_render(d, l, r, N);
  CHECK(d->live != NULL && d->live->count == 0);
  /* an empty set plays silence */
  CHECK(le_sampler_note_on(d, 1, 60, 100, 0) == 0);
  le_sampler_render(d, l, r, N);
  CHECK(le_sampler_active(d) == 0);
  CHECK(opr_peak(l, N) == 0.0f && opr_peak(r, N) == 0.0f);
  le_sampler_free_samples(d);
  CHECK(d->live == NULL && d->old == NULL && d->building == NULL);
}

/* Without samples, a note plays nothing. */
static void test_sampler_no_samples(void) {
  printf("test_sampler_no_samples\n");
  enum { N = 2400 };
  static float l[N], r[N];
  le_sampler_free_samples(&g_smp);
  CHECK(le_sampler_init(&g_smp, OPR_SR) == 0);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_active(&g_smp) == 0);
  CHECK(opr_peak(l, N) == 0.0f && opr_peak(r, N) == 0.0f);
}

/* At the root key, with the sample at the engine's rate, the reader steps
 * one frame a sample: the output is the sample times the voice's gain,
 * bit for bit, whatever the interpolation. An octave up reads every other
 * frame. */
static void test_sampler_rates(void) {
  printf("test_sampler_rates\n");
  enum { N = 1500 };
  static float l[N], r[N];
  for (int32_t mode = 0; mode < 4; ++mode) {
    smp_reference(&g_smp, 0, (double)OPR_SR, 1);
    smp_set(&g_smp, LE_SMP_INTERPOLATION, (float)mode);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    CHECK(g_smp.voices[0].inc == (int64_t)1 << 32);
    const float g = g_smp.voices[0].gl;
    CHECK(fabsf(g - 1.0f) < 1e-5f && g == g_smp.voices[0].gr);
    le_sampler_render(&g_smp, l, r, N);
    /* the cubic plays a frame ahead of the linear */
    const int32_t ahead = mode == 2;
    int same = 1;
    for (int32_t i = 0; i < N; ++i) same &= l[i] == g_smp_f[i + ahead] * g && r[i] == l[i];
    CHECK(same);
  }
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_INTERPOLATION, 3.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 72, 100, 0) == 0);
  CHECK(g_smp.voices[0].inc == (int64_t)2 << 32);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, N);
  int every_other = 1;
  for (int32_t i = 0; i < N; ++i) every_other &= l[i] == g_smp_f[2 * i] * g;
  CHECK(every_other);
}

/* The peak of a tone of `cycles` per frame, read 3.5 frames a sample. */
static float smp_fast_tone(int32_t mode, double cycles) {
  enum { FRAMES = 40000, N = 8000 };
  static float x[FRAMES], l[N], r[N];
  for (int32_t i = 0; i < FRAMES; ++i) x[i] = (float)sin(2.0 * M_PI * cycles * i);
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, FRAMES, 60);
  CHECK(le_sampler_begin_samples(&g_smp) == 0);
  CHECK(le_sampler_add_sample(&g_smp, z, NULL, x, FRAMES, 1, 3.5 * OPR_SR, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(&g_smp) == 0);
  smp_set(&g_smp, LE_SMP_INTERPOLATION, (float)mode);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  return opr_peak(l + 100, N - 200) / g_smp.voices[0].gl;
}

/* The best interpolation holds back what the faster rate would fold over,
 * which the cubic lets through, and keeps what is below it. */
static void test_sampler_best_interpolation(void) {
  printf("test_sampler_best_interpolation\n");
  CHECK(smp_fast_tone(2, 0.3) > 0.2f);
  CHECK(smp_fast_tone(3, 0.3) < 1e-3f);
  CHECK(fabsf(smp_fast_tone(3, 0.02) - 0.99f) < 0.01f);
}

/* A one-shot whose fade-out lasts longer than its sample fades from the
 * first frame, no louder than the sample. */
static void test_sampler_oneshot_long_fade(void) {
  printf("test_sampler_oneshot_long_fade\n");
  static float x[SMP_FRAMES], l[SMP_FRAMES], r[SMP_FRAMES];
  for (int32_t i = 0; i < SMP_FRAMES; ++i) x[i] = 0.5f;
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  CHECK(le_sampler_begin_samples(&g_smp) == 0);
  CHECK(le_sampler_add_sample(&g_smp, z, NULL, x, SMP_FRAMES, 1, (double)OPR_SR, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(&g_smp) == 0);
  smp_set(&g_smp, LE_SMP_PLAYBACK_MODE, 1.0f);
  smp_set(&g_smp, LE_SMP_ONE_SHOT_FADE_IN, 0.0f);
  smp_set(&g_smp, LE_SMP_ONE_SHOT_FADE_OUT, 2000.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, SMP_FRAMES);
  CHECK(opr_peak(l, SMP_FRAMES) <= 0.5f * g * 1.0001f);
  CHECK(l[SMP_FRAMES / 4] > 0.1f * g && l[SMP_FRAMES / 4] > 2.0f * l[SMP_FRAMES - 200]);
}

/* Linear interpolation halfway: a sample at half the engine's rate lands
 * on every half frame. 16-bit and float samples play alike. */
static void test_sampler_linear_and_int16(void) {
  printf("test_sampler_linear_and_int16\n");
  enum { N = 2000 };
  static float l[N], r[N], l16[N], r16[N];
  smp_reference(&g_smp, 0, (double)OPR_SR / 2.0, 1);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  CHECK(g_smp.voices[0].inc == (int64_t)1 << 31);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, N);
  CHECK(l[0] == g_smp_f[0] * g);
  CHECK(l[1] == fmaf(g_smp_f[0], 0.5f, g_smp_f[1] * 0.5f) * g);
  CHECK(l[7] == fmaf(g_smp_f[3], 0.5f, g_smp_f[4] * 0.5f) * g);
  for (int32_t mode = 1; mode < 4; ++mode) {
    for (int k = 0; k < 2; ++k) {
      smp_reference(&g_smp, k, (double)OPR_SR * 0.7, 2);
      smp_set(&g_smp, LE_SMP_INTERPOLATION, (float)mode);
      smp_set(&g_smp, LE_SMP_FILTER_ON, 1.0f);
      smp_set(&g_smp, LE_SMP_FILTER_FREQ, 2000.0f);
      CHECK(le_sampler_note_on(&g_smp, 1, 61, 100, 0) == 0);
      le_sampler_render(&g_smp, k ? l16 : l, k ? r16 : r, N);
    }
    CHECK(memcmp(l, l16, sizeof(l)) == 0);
    CHECK(memcmp(r, r16, sizeof(r)) == 0);
    CHECK(memcmp(l, r, sizeof(l)) != 0);
  }
}

/* The loop: Loop on with half the sample looped; past the loop's end the
 * reader plays from its start, and the note sounds on. Its release then
 * ends the voice. */
static void test_sampler_loop_and_release(void) {
  printf("test_sampler_loop_and_release\n");
  enum { N = 3 * SMP_FRAMES };
  static float l[N], r[N];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_INTERPOLATION, 0.0f);
  smp_set(&g_smp, LE_SMP_LOOP_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_LOOP_LENGTH, 0.5f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  /* the loop runs from frame 2000 up to frame 3999, its last */
  const int64_t loop_start = SMP_FRAMES / 2, loop_end = SMP_FRAMES;
  CHECK(g_smp.voices[0].loop == 1);
  CHECK(g_smp.voices[0].wrap_at == loop_end << 32);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_active(&g_smp) == 1);
  int ok = 1;
  for (int32_t i = 0; i < N; ++i) {
    const int64_t at = i < loop_end ? i : loop_start + (i - loop_end) % (loop_end - loop_start);
    ok &= l[i] == g_smp_f[at] * g;
  }
  CHECK(ok);
  le_sampler_note_off(&g_smp, 1);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_active(&g_smp) == 0);
  CHECK(le_sampler_fading(&g_smp) == 0);
  CHECK(opr_peak(l + N / 2, N / 2) == 0.0f);
  /* without a loop the note ends with its sample, its last ms fading */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_active(&g_smp) == 0);
  CHECK(opr_peak(l + SMP_FRAMES, N - SMP_FRAMES) == 0.0f);
  CHECK(fabsf(l[SMP_FRAMES - 3]) < 0.07f);
}

/* The voice count: NumVoices 1 (two voices) keeps two notes, the oldest
 * stolen; Spread starts two voices a note. */
static void test_sampler_voices(void) {
  printf("test_sampler_voices\n");
  enum { N = 480 };
  static float l[N], r[N];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_VOICES, 1.0f);
  for (int32_t k = 0; k < 4; ++k) {
    CHECK(le_sampler_note_on(&g_smp, (uint32_t)(k + 1), 60 + k, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, N);
  }
  CHECK(le_sampler_active(&g_smp) == 2);
  CHECK(g_smp.stolen == 2);
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_SPREAD, 50.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_active(&g_smp) == 2);
  CHECK(opr_peak(l, N) > 0.0f && opr_peak(r, N) > 0.0f);
  CHECK(memcmp(l, r, sizeof(l)) != 0);
}

/* Sampler's modulation connections: LFO 2 on the volume, read as 0..1
 * and multiplied in; the velocity pulling the volume down with a negative
 * amount; a second connection of the same source to the same target
 * dropped; LFO 3 scaling LFO 2's connection; the key added to the pan. */
static const le_smp_voice* smp_voice_of(uint32_t origin) {
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (g_smp.voices[i].state != 0 && g_smp.voices[i].origin == origin) return &g_smp.voices[i];
  }
  return &g_smp.voices[0];
}

/* Each zone a note plays takes a voice: with fewer voices the first zones
 * play, and a new note has as many stolen as it needs. */
static void test_sampler_zone_voices(void) {
  printf("test_sampler_zone_voices\n");
  enum { N = 480 };
  static float l[N], r[N];
  le_sampler* d = &g_smp;
  /* one voice, two, three and four: three zones on every key */
  static const int32_t active[4] = {1, 2, 3, 3}, left[4] = {0, 0, 0, 0};
  for (int32_t k = 0; k < 4; ++k) {
    smp_reference(d, 0, (double)OPR_SR, 1);
    CHECK(le_sampler_begin_samples(d) == 0);
    for (int32_t i = 0; i < 3; ++i) {
      float z[LE_SAMPLER_ZONE_SETTINGS];
      smp_zone(z, SMP_FRAMES, 60 + i);
      CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
    }
    CHECK(le_sampler_commit_samples(d) == 0);
    smp_set(d, LE_SMP_VOICES, (float)k);
    CHECK(le_sampler_note_on(d, 1, 60, 100, 0) == 0);
    le_sampler_render(d, l, r, 64);
    CHECK(le_sampler_active(d) == active[k]);
    int32_t roots = 0;
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      const le_smp_voice* v = &d->voices[i];
      if (v->state != 0) roots |= 1 << ((int32_t)v->zone->z[LE_SMP_ZONE_ROOT_KEY] - 60);
    }
    CHECK(roots == (1 << active[k]) - 1);
    /* the next note waits for all it needs, and the first is gone */
    CHECK(le_sampler_note_on(d, 2, 64, 100, 0) == 0);
    CHECK(d->queue_n == 1 && le_sampler_active(d) == left[k]);
    le_sampler_render(d, l, r, N);
    CHECK(d->queue_n == 0 && le_sampler_active(d) == active[k]);
    /* of two at once the later one plays, and the other never does */
    CHECK(le_sampler_note_on(d, 3, 65, 100, 0) == 0);
    CHECK(le_sampler_note_on(d, 4, 67, 100, 0) == 0);
    CHECK(d->queue_n == 1 && d->queue[0].note == 67);
    le_sampler_render(d, l, r, N);
    le_sampler_note_off(d, 4);
    le_sampler_render(d, l, r, N);
    CHECK(d->queue_n == 0);
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      if (d->voices[i].state != 0) CHECK(d->voices[i].note == 67);
    }
  }
  /* a one-shot has one voice, whatever the count */
  smp_reference(d, 0, (double)OPR_SR, 1);
  smp_set(d, LE_SMP_VOICES, 7.0f);
  smp_set(d, LE_SMP_PLAYBACK_MODE, 1.0f);
  for (uint32_t k = 1; k < 4; ++k) {
    CHECK(le_sampler_note_on(d, k, 60 + (int32_t)k, 100, 0) == 0);
    le_sampler_render(d, l, r, N);
    CHECK(le_sampler_active(d) == 1 && d->queue_n == 0);
    CHECK(smp_voice_of(k)->state != 0);
  }
  le_sampler_free_samples(d);
}

/* Snap: the start and the loop's start move to the marker at or before
 * them; bad markers are refused, and two segments are too few. */
static void test_sampler_snap(void) {
  printf("test_sampler_snap\n");
  static const int32_t marks[9] = {0, 500, 1000, 1500, 2000, 2500, 3000, 3500, SMP_FRAMES};
  le_sampler* d = &g_smp;
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  for (int32_t snap = 0; snap < 2; ++snap) {
    le_sampler_free_samples(d);
    CHECK(le_sampler_init(d, OPR_SR) == 0);
    smp_fixture();
    CHECK(le_sampler_begin_samples(d) == 0);
    CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, marks, 9, NULL) == 0);
    CHECK(le_sampler_commit_samples(d) == 0);
    smp_set(d, LE_SMP_SNAP, (float)snap);
    smp_set(d, LE_SMP_START, 0.3125f);
    smp_set(d, LE_SMP_LOOP_ON, 1.0f);
    smp_set(d, LE_SMP_LOOP_LENGTH, 0.375f);
    CHECK(le_sampler_note_on(d, 1, 60, 100, 0) == 0);
    const le_smp_voice* v = &d->voices[0];
    /* the start at 1250 snaps to 1000 and the end to 3500, the last
     * marker before the sample's end; then the loop's start at 2562.5 to
     * 2500. Unsnapped the loop runs from 2968.75 to the end */
    CHECK(v->rd.pos == (snap ? (int64_t)1000 << 32 : (int64_t)1250 << 32));
    CHECK(v->loop == 1);
    CHECK(v->wrap_by == (snap ? (int64_t)1000 << 32 : (int64_t)(1031.25 * 4294967296.0)));
  }
  /* three markers bound two segments: no snap */
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  static const int32_t few[3] = {0, 1000, SMP_FRAMES};
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, few, 3, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_SNAP, 1.0f);
  smp_set(d, LE_SMP_START, 0.3125f);
  CHECK(le_sampler_note_on(d, 1, 60, 100, 0) == 0);
  CHECK(d->voices[0].rd.pos == (int64_t)1250 << 32);
  /* out of order, past the sample, missing, or too many */
  static const int32_t back[3] = {0, 900, 800};
  static const int32_t past[2] = {0, SMP_FRAMES + 1};
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, back, 3, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, past, 2, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 2, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, few, -1, NULL) == -1);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, few,
                              LE_SAMPLER_MARKERS_MAX + 1, NULL) == -1);
  le_sampler_free_samples(d);
}

/* One voice: a note that steals waits for the stolen voice's 1 ms fade;
 * of the notes that wait only the newest starts. */
static void test_sampler_steal_waits(void) {
  printf("test_sampler_steal_waits\n");
  enum { N = 480 };
  static float l[N], r[N];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_VOICES, 0.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, 64);
  CHECK(le_sampler_note_on(&g_smp, 2, 64, 100, 1) == 0);
  CHECK(le_sampler_note_on(&g_smp, 3, 67, 100, 1) == 0);
  CHECK(le_sampler_active(&g_smp) == 0 && le_sampler_fading(&g_smp) == 1);
  CHECK(g_smp.queue_n == 1 && g_smp.queue[0].note == 67);
  CHECK(le_sampler_held(&g_smp, 3) == 1);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_active(&g_smp) == 1 && le_sampler_fading(&g_smp) == 0);
  const le_smp_voice* v = NULL;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (g_smp.voices[i].state != 0) v = &g_smp.voices[i];
  }
  CHECK(v != NULL && v->note == 67);
  /* it began where the fade ended, 1 ms in */
  const int32_t ms = OPR_SR / 1000;
  CHECK(l[ms - 1] != 0.0f || l[ms] != 0.0f);
  /* a waiting note let go starts and is let go at once */
  CHECK(le_sampler_note_on(&g_smp, 4, 72, 100, 0) == 0);
  le_sampler_note_off(&g_smp, 4);
  CHECK(g_smp.queue_n == 1 && g_smp.queue[0].released == 1);
  CHECK(le_sampler_held(&g_smp, 4) == 0);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(g_smp.queue_n == 0);
  CHECK(le_sampler_active(&g_smp) == 1);
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (g_smp.voices[i].state != 0) CHECK(g_smp.voices[i].state == 2);
  }
  /* a note's first LFO value is the shape as read, and the smoother starts
   * settled on it: a square that starts low stays at -1 */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_LFO_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_LFO_TYPE, 1.0f);
  smp_set(&g_smp, LE_SMP_LFO_RETRIGGER, 1.0f);
  smp_set(&g_smp, LE_SMP_LFO_OFFSET, 270.0f);
  smp_set(&g_smp, LE_SMP_LFO_RATE, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, 1);
  v = NULL;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (g_smp.voices[i].state == 1) v = &g_smp.voices[i];
  }
  CHECK(v != NULL && v->lfo.out[0] == -1.0f);
  le_sampler_render(&g_smp, l, r, 64);
  CHECK(fabsf(v->lfo.out[0] + 1.0f) < 1e-6f);
  /* its saws: 3 starts at the top and falls, 4 starts at the bottom */
  for (int32_t t = 3; t <= 4; ++t) {
    smp_reference(&g_smp, 0, (double)OPR_SR, 1);
    smp_set(&g_smp, LE_SMP_LFO_ON, 1.0f);
    smp_set(&g_smp, LE_SMP_LFO_TYPE, (float)t);
    smp_set(&g_smp, LE_SMP_LFO_RETRIGGER, 1.0f);
    smp_set(&g_smp, LE_SMP_LFO_RATE, 1.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, 1);
    v = NULL;
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      if (g_smp.voices[i].state == 1) v = &g_smp.voices[i];
    }
    CHECK(v != NULL && v->lfo.out[0] == (t == 3 ? 1.0f : -1.0f));
  }
  /* Retrigger: the key's own voice fades first, even with voices to spare */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_VOICES, 7.0f);
  smp_set(&g_smp, LE_SMP_RETRIGGER, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, 64);
  CHECK(le_sampler_note_on(&g_smp, 2, 60, 100, 0) == 0);
  CHECK(g_smp.queue_n == 1 && le_sampler_active(&g_smp) == 0);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(g_smp.queue_n == 0 && le_sampler_active(&g_smp) == 1);
  le_sampler_cut(&g_smp);
  CHECK(g_smp.queue_n == 0 && g_smp.held_n == 0);
}

/* Portamento: a note while another is held moves the held voice there,
 * gliding in steps of 32 samples, with no new voice and its key tracking
 * unchanged; letting it go moves
 * the voice back to the note still held. Glide slides a new voice from
 * the last note's key. */
/* A One-Shot voice stolen for a waiting note fades over 1 ms; the waiting
 * note starts on the sample after the fade's last, in the next block when
 * the fade ends on a block's last sample. */
static void test_sampler_oneshot_steal_start(void) {
  printf("test_sampler_oneshot_steal_start\n");
  const int32_t ms = OPR_SR / 1000;
  static float l[256], r[256];
  for (int32_t split = 0; split < 2; ++split) {
    smp_reference(&g_smp, 0, (double)OPR_SR, 1);
    smp_set(&g_smp, LE_SMP_VOICES, 0.0f);
    smp_set(&g_smp, LE_SMP_PLAYBACK_MODE, 1.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, 64);
    CHECK(le_sampler_note_on(&g_smp, 2, 60, 100, 0) == 0);
    CHECK(g_smp.queue_n == 1);
    if (split) {
      le_sampler_render(&g_smp, l, r, ms);
      CHECK(g_smp.queue_n == 1 && le_sampler_fading(&g_smp) == 0);
      le_sampler_render(&g_smp, l, r, 1);
    } else {
      le_sampler_render(&g_smp, l, r, ms + 1);
    }
    CHECK(g_smp.queue_n == 0);
    const le_smp_voice* v = NULL;
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      if (g_smp.voices[i].state != 0) v = &g_smp.voices[i];
    }
    CHECK(v != NULL && v->origin == 2 && v->rd.pos == (int64_t)1 << 32);
  }
}

/* The modulation ticks fall on the device's grid of steps: a note that
 * starts between two points takes its first tick at the next. A note that
 * waited starts on a point of the grid while another note plays: it joins
 * the running ticks there and takes that tick at once, its LFO a step on. */
static void test_sampler_tick_grid(void) {
  printf("test_sampler_tick_grid\n");
  static float l[256], r[256];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  le_sampler_render(&g_smp, l, r, 5);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  CHECK(g_smp.voices[0].tick == 11);
  for (int32_t other = 0; other < 2; ++other) {
    smp_reference(&g_smp, 0, (double)OPR_SR, 1);
    smp_set(&g_smp, LE_SMP_VOICES, 7.0f);
    smp_set(&g_smp, LE_SMP_RETRIGGER, 1.0f);
    smp_set(&g_smp, LE_SMP_LFO_ON, 1.0f);
    smp_set(&g_smp, LE_SMP_LFO_RETRIGGER, 1.0f);
    smp_set(&g_smp, LE_SMP_LFO_RATE, 5.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    if (other) CHECK(le_sampler_note_on(&g_smp, 2, 64, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, 64);
    CHECK(le_sampler_note_on(&g_smp, 3, 60, 100, 0) == 0);
    CHECK(g_smp.queue_n == 1);
    le_sampler_render(&g_smp, l, r, OPR_SR / 1000 + 1);
    CHECK(g_smp.queue_n == 0);
    const le_smp_voice* v = NULL;
    for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
      if (g_smp.voices[i].state != 0 && g_smp.voices[i].origin == 3) v = &g_smp.voices[i];
    }
    CHECK(v != NULL);
    const double step = v->lfo.inc[0];
    const double ph = v->lfo.phase[0];
    if (other) CHECK(fabs(ph - step) < 1e-9);
    else CHECK(ph < 1e-9 || ph > 512.0 - 1e-9);
  }
}

static void test_sampler_portamento(void) {
  printf("test_sampler_portamento\n");
  enum { N = 64 };
  static float l[N], r[N];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_VOICES, 0.0f);
  smp_set(&g_smp, LE_SMP_GLIDE_MODE, 2.0f);
  smp_set(&g_smp, LE_SMP_GLIDE_TIME, 10.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  const uint64_t serial = g_smp.voices[0].serial;
  CHECK(le_sampler_note_on(&g_smp, 2, 72, 100, 0) == 0);
  CHECK(le_sampler_active(&g_smp) == 1 && le_sampler_fading(&g_smp) == 0);
  const le_smp_voice* v = &g_smp.voices[0];
  /* the key moves; key tracking keeps the note it started with */
  CHECK(v->serial == serial && v->key == 72 && v->note == 60 && v->origin == 2);
  /* 10 ms counted at 44.1 kHz: 13 steps of 12/13.78 semitones */
  CHECK(v->glide.ticks == 13);
  le_sampler_render(&g_smp, l, r, 32);
  CHECK(v->glide.key == 60.0f);
  le_sampler_render(&g_smp, l, r, 1);
  CHECK(v->glide.key > 60.0f && v->glide.key < 61.0f);
  for (int32_t i = 0; i < 20; ++i) le_sampler_render(&g_smp, l, r, N);
  CHECK(v->glide.key == 72.0f);
  /* letting go of the top note: back to the held one, no release */
  le_sampler_note_off(&g_smp, 2);
  CHECK(v->state == 1 && v->key == 60 && v->origin == 1);
  for (int32_t i = 0; i < 20; ++i) le_sampler_render(&g_smp, l, r, N);
  CHECK(v->glide.key == 60.0f);
  le_sampler_note_off(&g_smp, 1);
  CHECK(v->state == 2);
  /* Glide: a new voice starts at the held note's key and slides */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_GLIDE_MODE, 1.0f);
  smp_set(&g_smp, LE_SMP_GLIDE_TIME, 10.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  CHECK(le_sampler_note_on(&g_smp, 2, 67, 100, 1) == 0);
  CHECK(le_sampler_active(&g_smp) == 2);
  const le_smp_voice* w = NULL;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    if (g_smp.voices[i].state == 1 && g_smp.voices[i].note == 67) w = &g_smp.voices[i];
  }
  CHECK(w != NULL && w->glide.key == 60.0f && w->glide.target == 67.0f);
  /* the key the next glide starts from follows the held notes */
  CHECK(g_smp.gkey.target == 67.0f);
  le_sampler_note_off(&g_smp, 2);
  CHECK(g_smp.gkey.target == 60.0f);
}

/* Every parameter at both ends, on a low and a high note: finite. */
static void test_sampler_extremes(void) {
  printf("test_sampler_extremes\n");
  enum { N = 2400 };
  static float l[N], r[N];
  static const int32_t notes[2] = {0, 127};
  for (int32_t p = 0; p < LE_SAMPLER_PARAMS; ++p) {
    for (int m = 0; m < 2; ++m) {
      for (int k = 0; k < 2; ++k) {
        smp_reference(&g_smp, k, (double)OPR_SR, 2);
        smp_set(&g_smp, LE_SMP_FILTER_ON, 1.0f);
        smp_set(&g_smp, LE_SMP_FILTER_ENV_ON, 1.0f);
        smp_set(&g_smp, LE_SMP_PITCH_ENV_ON, 1.0f);
        smp_set(&g_smp, LE_SMP_LFO_ON, 1.0f);
        smp_set(&g_smp, LE_SMP_LOOP_ON, 1.0f);
        smp_set(&g_smp, p, m ? 1e9f : -1e9f);
        CHECK(le_sampler_note_on(&g_smp, 1, notes[k], 127, 0) == 0);
        le_sampler_render(&g_smp, l, r, N);
        int finite = 1;
        for (int32_t i = 0; i < N; ++i) finite &= isfinite(l[i]) && isfinite(r[i]);
        if (!finite) printf("  param %d %s note %d: not finite\n", p, m ? "max" : "min", notes[k]);
        CHECK(finite);
      }
    }
  }
}

/* An engine slot plays what the module plays offline, in any block size;
 * the engine's sample calls check their slot. */
static void test_engine_sampler_slot_matches_offline(void) {
  printf("test_engine_sampler_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  smp_fixture();
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  le_sampler_free_samples(&g_smp);
  CHECK(le_sampler_init(&g_smp, INS_SR) == 0);
  le_sampler_set_voice_limit(&g_smp, 32);
  CHECK(le_sampler_begin_samples(&g_smp) == 0);
  CHECK(le_sampler_add_sample(&g_smp, z, g_smp_i, NULL, SMP_FRAMES, 2, 44100.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(&g_smp) == 0);
  CHECK(le_sampler_note_on(&g_smp, ins_origin(1), 57, 100, 0) == 0);
  le_sampler_render(&g_smp, ref_l, ref_r, N);
  CHECK(opr_peak(ref_l, N) > 0.01f);
  static const int32_t blocks[] = {48, 64, 1, 127, 512};
  for (int b = 0; b < 5; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_begin_instrument_samples(e, 0, -1) == LE_OK);
    CHECK(le_engine_add_instrument_sample(e, 0, -1, z, g_smp_i, NULL, SMP_FRAMES, 2, 44100.0, NULL, 0, NULL) == LE_OK);
    CHECK(le_engine_commit_instrument_samples(e, 0, -1) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_SAMPLER, NULL) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_SAMPLER);
    CHECK(le_engine_begin_instrument_samples(e, LE_MAX_INSTRUMENTS, -1) == LE_ERR_INVALID);
    CHECK(le_engine_add_instrument_sample(e, -1, -1, z, g_smp_i, NULL, SMP_FRAMES, 1, 44100.0, NULL, 0, NULL) ==
          LE_ERR_INVALID);
    CHECK(le_engine_add_instrument_sample(e, 0, -1, z, g_smp_i, NULL, SMP_FRAMES, 1, 44100.0, NULL, 0, NULL) ==
          LE_ERR_INVALID);
    CHECK(le_engine_commit_instrument_samples(e, 0, -1) == LE_ERR_INVALID);
    CHECK(le_engine_commit_instrument_samples(NULL, 0, -1) == LE_ERR_INVALID);
    /* a set committed and never taken is freed with the engine */
    CHECK(le_engine_begin_instrument_samples(e, 1, -1) == LE_OK);
    CHECK(le_engine_add_instrument_sample(e, 1, -1, z, NULL, g_smp_f, SMP_FRAMES, 1, 44100.0, NULL, 0, NULL) == LE_OK);
    CHECK(le_engine_commit_instrument_samples(e, 1, -1) == LE_OK);
    CHECK(le_engine_begin_instrument_samples(e, 2, -1) == LE_OK);
    le_engine_destroy(e);
  }
  le_sampler_free_samples(&g_smp);
}

/* The filter's older types 1, 3 and 5 play 6 dB quieter while the filter
 * is on; the others, and any type with the filter off, do not. */
static void test_sampler_legacy_filter_level(void) {
  printf("test_sampler_legacy_filter_level\n");
  float g[7];
  for (int32_t t = 0; t < 7; ++t) {
    smp_reference(&g_smp, 0, (double)OPR_SR, 1);
    smp_set(&g_smp, LE_SMP_FILTER_ON, 1.0f);
    smp_set(&g_smp, LE_SMP_FILTER_LEGACY_TYPE, (float)t);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    g[t] = g_smp.voices[0].gl;
  }
  for (int32_t t = 0; t < 7; ++t) {
    CHECK(g[t] == (t == 1 || t == 3 || t == 5 ? g[0] * 0.5011872f : g[0]));
  }
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_FILTER_LEGACY_TYPE, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  CHECK(g_smp.voices[0].gl == g[0]);
}

/* A pitch change during a loop's crossfade: the fade ends where the reader
 * fading in reaches the fade's last frame, at the new rate, not after the
 * count of samples the old rate gave. */
static void test_sampler_crossfade_rate(void) {
  printf("test_sampler_crossfade_rate\n");
  float l[1], r[1];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_LOOP_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_LOOP_LENGTH, 0.5f);
  smp_set(&g_smp, LE_SMP_LOOP_FADE, 0.2f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const le_smp_voice* v = &g_smp.voices[0];
  int32_t i = 0;
  while (v->xfade_left == 0 && i < 2 * SMP_FRAMES) {
    le_sampler_render(&g_smp, l, r, 1);
    ++i;
  }
  CHECK(v->xfade_left > 300);
  smp_set(&g_smp, LE_SMP_TRANSPOSE, 12.0f);
  while (v->xfade_left > 0 && i < 4 * SMP_FRAMES) {
    le_sampler_render(&g_smp, l, r, 1);
    ++i;
  }
  CHECK(v->ratio == 2.0);
  const double at = (double)v->rd.pos / 4294967296.0;
  const double end = (double)v->xfade_end / 4294967296.0;
  CHECK(at <= end && at >= end - 2.0 * v->ratio);
  CHECK(v->xfade_ga == 1.0f);
}

/* An LFO's stereo phase sets its right channel when the LFO retriggers; a
 * free-running LFO runs the same on both channels. */
static void test_sampler_lfo_stereo_phase(void) {
  printf("test_sampler_lfo_stereo_phase\n");
  const int32_t lfo2 = LE_SMP_AUX_LFO;
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_ON, 1.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_TYPE, 1.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_OFFSET, 270.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_PHASE, 180.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_RETRIGGER, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  CHECK(smp_voice_of(1)->aux[0].out[0] == -1.0f);
  CHECK(smp_voice_of(1)->aux[0].out[1] == 1.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_RETRIGGER, 0.0f);
  CHECK(le_sampler_note_on(&g_smp, 2, 62, 100, 0) == 0);
  CHECK(smp_voice_of(2)->aux[0].out[0] == smp_voice_of(2)->aux[0].out[1]);
}

/* A modulation tick's new rate and cutoff reach the voice from the sample
 * after the tick's own: with a step of 16, the voice's first 16 samples
 * keep the note's rate and filter, the 17th takes the transpose and the
 * cutoff set during them. */
static void test_sampler_tick_applies_next_sample(void) {
  printf("test_sampler_tick_applies_next_sample\n");
  float l[1], r[1];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_FILTER_ON, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const le_smp_voice* v = &g_smp.voices[0];
  const int64_t start = v->rd.pos;
  smp_set(&g_smp, LE_SMP_TRANSPOSE, 12.0f);
  smp_set(&g_smp, LE_SMP_FILTER_FREQ, 1000.0f);
  for (int32_t i = 0; i < 16; ++i) le_sampler_render(&g_smp, l, r, 1);
  CHECK(v->rd.pos - start == (int64_t)16 << 32);
  CHECK(v->f_dg[0] != 0.0f);
  le_sampler_render(&g_smp, l, r, 1);
  CHECK(v->rd.pos - start == (int64_t)18 << 32);
}

static void test_sampler_connections(void) {
  printf("test_sampler_connections\n");
  const int32_t lfo2 = LE_SMP_AUX_LFO, lfo3 = LE_SMP_AUX_LFO + LE_SMP_AUX_LFO_FIELDS;
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float g0 = g_smp.voices[0].gl;
  /* a square read at 270 degrees from the note starts at -1: 0 as 0..1 */
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_ON, 1.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_TYPE, 1.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_OFFSET, 270.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_RETRIGGER, 1.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_AMOUNT_A, 50.0f);
  smp_set(&g_smp, lfo2 + LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_VOLUME);
  CHECK(le_sampler_note_on(&g_smp, 2, 61, 100, 0) == 0);
  CHECK(smp_voice_of(2)->aux[0].out[0] == -1.0f);
  CHECK(fabsf(smp_voice_of(2)->gl - g0 * 0.5f) < 1e-6f);
  /* LFO 3 at -1 on LFO 2's amount A, fully: LFO 2's connection passes 0 */
  smp_set(&g_smp, lfo3 + LE_SMP_AUX_LFO_ON, 1.0f);
  smp_set(&g_smp, lfo3 + LE_SMP_AUX_LFO_TYPE, 1.0f);
  smp_set(&g_smp, lfo3 + LE_SMP_AUX_LFO_OFFSET, 270.0f);
  smp_set(&g_smp, lfo3 + LE_SMP_AUX_LFO_RETRIGGER, 1.0f);
  smp_set(&g_smp, lfo3 + LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(&g_smp, lfo3 + LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_TARGET_A,
          (float)LE_SMP_TARGET_LFO2_AMOUNT_A);
  CHECK(le_sampler_note_on(&g_smp, 3, 62, 100, 0) == 0);
  CHECK(smp_voice_of(3)->aux_amount[0][0][0] == 0.0f);
  CHECK(fabsf(smp_voice_of(3)->gl - g0 * 0.75f) < 1e-6f);
  /* the velocity, -40 %: the volume times 0.6 + (1 - u) * 0.4, u its 0..1
   * reading; its connection B to the same target is dropped */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_MOD_VEL + LE_SMP_MOD_AMOUNT_A, -40.0f);
  smp_set(&g_smp, LE_SMP_MOD_VEL + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_VOLUME);
  smp_set(&g_smp, LE_SMP_MOD_VEL + LE_SMP_MOD_AMOUNT_B, 100.0f);
  smp_set(&g_smp, LE_SMP_MOD_VEL + LE_SMP_MOD_TARGET_B, (float)LE_SMP_TARGET_VOLUME);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float u = ((100.0f - 64.0f) / 127.0f * 2.0f + 1.0f) * 0.5f;
  CHECK(fabsf(g_smp.voices[0].gl - g0 * (0.6f + (1.0f - u) * 0.4f)) < 1e-6f);
  /* the key, 50 %, added to the pan as it comes (-1..1): as if Pan were set
   * to that */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_MOD_KEY + LE_SMP_MOD_AMOUNT_A, 50.0f);
  smp_set(&g_smp, LE_SMP_MOD_KEY + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_PAN);
  CHECK(le_sampler_note_on(&g_smp, 1, 40, 100, 0) == 0);
  const float kl = g_smp.voices[0].gl, kr = g_smp.voices[0].gr;
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_PAN, (40.0f - 64.0f) / 127.0f * 2.0f * 0.5f);
  CHECK(le_sampler_note_on(&g_smp, 1, 40, 100, 0) == 0);
  CHECK(kl != kr);
  CHECK(fabsf(g_smp.voices[0].gl - kl) < 1e-6f && fabsf(g_smp.voices[0].gr - kr) < 1e-6f);
}

/* The mono fixture's frame i: silence outside its frames, as the zone's
 * padding reads. */
static float smp_frame(int64_t i) { return i >= 0 && i < SMP_FRAMES ? g_smp_f[i] : 0.0f; }

/* The linear reading of the fixture at frame i and fraction f. */
static float smp_linear(int64_t i, float f) {
  return fmaf(smp_frame(i), 1.0f - f, smp_frame(i + 1) * f);
}

/* The oscillator's wave one step on from the note's start. */
static float smp_osc_first(const le_smp_voice* v, int c, int32_t wave) {
  const float* t = le_operator_wave_table(wave);
  const float p = v->osc_inc[c];
  const int32_t i = (int32_t)p;
  const float f = p - (float)i;
  return fmaf(f, t[i + 1] - t[i], t[i]);
}

static void test_sampler_oscillator(void) {
  printf("test_sampler_oscillator\n");
  enum { N = 64 };
  static float l[N], r[N];
  const float k = 4096.0f / (float)OPR_SR;
  /* its frequency: the key's at ratio 1, half of it at 0, or fixed */
  smp_reference(&g_smp, 0, (double)OPR_SR / 2.0, 1);
  smp_set(&g_smp, LE_SMP_INTERPOLATION, 1.0f);
  smp_set(&g_smp, LE_SMP_OSC_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_OSC_TYPE, (float)LE_OPR_WAVE_FOR_TEST);
  CHECK(le_sampler_note_on(&g_smp, 1, 69, 100, 0) == 0);
  CHECK(fabsf(g_smp.voices[0].osc_inc[0] - 440.0f * k) < 1e-4f);
  smp_set(&g_smp, LE_SMP_OSC_COARSE, 0.0f);
  smp_set(&g_smp, LE_SMP_OSC_FINE, 500.0f);
  CHECK(le_sampler_note_on(&g_smp, 2, 57, 100, 0) == 0);
  CHECK(fabsf(smp_voice_of(2)->osc_inc[0] - 165.0f * k) < 1e-3f);
  smp_set(&g_smp, LE_SMP_OSC_FIXED, 1.0f);
  smp_set(&g_smp, LE_SMP_OSC_FREQ, 250.0f);
  smp_set(&g_smp, LE_SMP_OSC_FREQ_MUL, 4.0f);
  CHECK(le_sampler_note_on(&g_smp, 3, 40, 100, 0) == 0);
  CHECK(fabsf(smp_voice_of(3)->osc_inc[0] - 2500.0f * k) < 1e-3f);
  /* FM: the wave times its envelope and volume moves the reader by that
   * many units of ten middle-C cycles in the sample's frames; the noise
   * (20) reads as a table like the others */
  for (int32_t n = 0; n < 2; ++n) {
    const int32_t wave = n ? 20 : LE_OPR_WAVE_FOR_TEST;
    smp_reference(&g_smp, 0, (double)OPR_SR / 2.0, 1);
    smp_set(&g_smp, LE_SMP_INTERPOLATION, 1.0f);
    smp_set(&g_smp, LE_SMP_OSC_ON, 1.0f);
    smp_set(&g_smp, LE_SMP_OSC_TYPE, (float)wave);
    smp_set(&g_smp, LE_SMP_OSC_COARSE, 48.0f);
    smp_set(&g_smp, LE_SMP_OSC_ENV + LE_SMP_ENV_ATTACK_LEVEL, 1.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    const le_smp_voice* v = &g_smp.voices[0];
    const float g = v->gl;
    CHECK(fabsf(v->fm_k - 10.0f * (float)OPR_SR / 2.0f / 261.62558f) < 0.01f);
    const float w = smp_osc_first(v, 0, wave);
    const float e = v->osc_env.y;
    CHECK(w != 0.0f && e == 1.0f);
    const float x = ((w * e) * ((1.0f * v->osc_vel) * v->osc_vm[0])) * v->fm_k;
    const float fl = floorf(x);
    le_sampler_render(&g_smp, l, r, 1);
    CHECK(l[0] == smp_linear((int64_t)fl, x - fl) * g);
  }
  /* a sample at a higher rate moves at most 1024 frames per unit */
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_OSC_ON, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 2, 61, 100, 0) == 0);
  CHECK(smp_voice_of(2)->fm_k == 1024.0f);
  /* AM/RM: the level times 1 - (wave + 1) x envelope x volume */
  smp_reference(&g_smp, 0, (double)OPR_SR / 2.0, 1);
  smp_set(&g_smp, LE_SMP_INTERPOLATION, 1.0f);
  smp_set(&g_smp, LE_SMP_OSC_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_OSC_MODE, 1.0f);
  smp_set(&g_smp, LE_SMP_OSC_VOLUME, 0.5f);
  smp_set(&g_smp, LE_SMP_OSC_TYPE, (float)LE_OPR_WAVE_FOR_TEST);
  smp_set(&g_smp, LE_SMP_OSC_COARSE, 48.0f);
  smp_set(&g_smp, LE_SMP_OSC_ENV + LE_SMP_ENV_ATTACK_LEVEL, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 2, 60, 100, 0) == 0);
  const le_smp_voice* v = &g_smp.voices[0];
  const float wa = smp_osc_first(v, 0, LE_OPR_WAVE_FOR_TEST);
  const float ga = fmaf((1.0f * 0.5f) * 1.0f * -(wa + 1.0f), v->osc_env.y, 1.0f) * v->zl;
  const float g2 = v->gl;
  le_sampler_render(&g_smp, l, r, 1);
  CHECK(l[0] == (g_smp_f[0] * ga) * g2);
}

/* The shaper: before the filter, or after it a sample late; its amount
 * sets the dry and wet levels and the drive. */
static void test_sampler_shaper(void) {
  printf("test_sampler_shaper\n");
  enum { N = 64 };
  static float l[N], r[N], lf[N], rf[N];
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  smp_set(&g_smp, LE_SMP_SHAPER_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_SHAPER_AMOUNT, 50.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, 4);
  for (int32_t i = 0; i < 4; ++i) {
    const float x = g_smp_f[i];
    const float y = fmaf(x, 0.5f, le_operator_shaper_curve(1, x * 3.0f) * 0.5f);
    CHECK(l[i] == y * g);
  }
  /* after the filter: the shaper reads the filter's output a sample late */
  for (int k = 0; k < 2; ++k) {
    smp_reference(&g_smp, 0, (double)OPR_SR, 1);
    smp_set(&g_smp, LE_SMP_FILTER_ON, 1.0f);
    smp_set(&g_smp, LE_SMP_FILTER_FREQ, 3000.0f);
    smp_set(&g_smp, LE_SMP_SHAPER_ON, (float)k);
    smp_set(&g_smp, LE_SMP_SHAPER_TYPE, 2.0f);
    smp_set(&g_smp, LE_SMP_SHAPER_AMOUNT, 100.0f);
    smp_set(&g_smp, LE_SMP_SHAPER_STRUCTURE, 1.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, k ? l : lf, k ? r : rf, 8);
  }
  CHECK(l[0] == le_operator_shaper_curve(3, 0.0f) * g);
  for (int32_t i = 0; i < 7; ++i) {
    CHECK(fabsf(l[i + 1] - le_operator_shaper_curve(3, (lf[i] / g) * 5.0f) * g) < 1e-6f);
  }
}

/* The auxiliary envelope as a source: 0..1, from its attack level. */
static void test_sampler_aux_envelope(void) {
  printf("test_sampler_aux_envelope\n");
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float g0 = g_smp.voices[0].gl;
  smp_set(&g_smp, LE_SMP_AUX_ENV_ON, 1.0f);
  smp_set(&g_smp, LE_SMP_AUX_ENV + LE_SMP_ENV_ATTACK_TIME, 1000.0f);
  smp_set(&g_smp, LE_SMP_MOD_AUX_ENV + LE_SMP_MOD_AMOUNT_A, 50.0f);
  smp_set(&g_smp, LE_SMP_MOD_AUX_ENV + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_VOLUME);
  CHECK(le_sampler_note_on(&g_smp, 2, 61, 100, 0) == 0);
  CHECK(smp_voice_of(2)->aux_env_out == 0.0f);
  CHECK(fabsf(smp_voice_of(2)->gl - g0 * 0.5f) < 1e-6f);
  smp_set(&g_smp, LE_SMP_AUX_ENV + LE_SMP_ENV_ATTACK_LEVEL, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 3, 62, 100, 0) == 0);
  CHECK(smp_voice_of(3)->aux_env_out == 1.0f);
  CHECK(fabsf(smp_voice_of(3)->gl - g0) < 1e-6f);
  /* off, it passes nothing: the volume stays whole */
  smp_set(&g_smp, LE_SMP_AUX_ENV_ON, 0.0f);
  CHECK(le_sampler_note_on(&g_smp, 4, 63, 100, 0) == 0);
  CHECK(fabsf(smp_voice_of(4)->gl - g0) < 1e-6f);
}

/* A zone's back-and-forth loop: the forward leg turns at end - fade and
 * goes back from the loop's end, the backward leg turns before its start
 * and goes forward from start - fade; while a turn's crossfade runs, the
 * reader fading out keeps its own direction. Released going backward, it
 * turns forward once more and plays on to the end. */
static void test_sampler_back_and_forth(void) {
  printf("test_sampler_back_and_forth\n");
  enum { N = 400 };
  static float l[N], r[N];
  le_sampler* d = &g_smp;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  smp_fixture();
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  z[LE_SMP_ZONE_SUSTAIN_START] = 100.0f;
  z[LE_SMP_ZONE_SUSTAIN_END] = 199.0f;
  z[LE_SMP_ZONE_SUSTAIN_MODE] = 2.0f;
  z[LE_SMP_ZONE_RELEASE_MODE] = 0.0f;
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, (double)OPR_SR, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_DECAY_SLOPE, 0.0f);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_DECAY_TIME, 60000.0f);
  smp_set(d, LE_SMP_INTERPOLATION, 0.0f);
  smp_set(d, LE_SMP_LOOP_MODULATED, 0.0f);
  CHECK(le_sampler_note_on(d, 1, 60, 127, 0) == 0);
  const le_smp_voice* v = smp_voice_of(1);
  const float g = v->gl;
  le_sampler_render(d, l, r, N - 1);
  /* 0..199, 199..100, 100..198 */
  for (int32_t i = 0; i < N - 1; ++i) {
    const int32_t f = i < 200 ? i : i < 300 ? 399 - i : i - 200;
    CHECK(l[i] == g_smp_f[f] * g);
  }
  /* released while going forward: it plays on past the loop */
  le_sampler_note_off(d, 1);
  le_sampler_render(d, l, r, 1);
  CHECK(!smp_voice_of(1)->loop && smp_voice_of(1)->rd.pos >> 32 == 200);
  /* with a fade of 10: the turn at 190 goes back from 199 while the reader
   * fading out goes on forward */
  z[LE_SMP_ZONE_SUSTAIN_FADE] = 10.0f;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, (double)OPR_SR, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_DECAY_SLOPE, 0.0f);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_DECAY_TIME, 60000.0f);
  smp_set(d, LE_SMP_LOOP_MODULATED, 0.0f);
  CHECK(le_sampler_note_on(d, 2, 60, 127, 0) == 0);
  const le_smp_voice* w = smp_voice_of(2);
  le_sampler_render(d, l, r, 190);
  CHECK(w->reverse && w->rd.pos >> 32 == 199 && !w->tail_reverse && w->tail.pos >> 32 == 190);
  le_sampler_render(d, l, r, 1);
  CHECK(w->rd.pos >> 32 == 198 && w->tail.pos >> 32 == 191);
  /* released going backward: at the next turn it goes forward and
   * leaves the loop */
  le_sampler_note_off(d, 2);
  CHECK(w->loop);
  le_sampler_render(d, l, r, 100);
  CHECK(!w->loop && !w->reverse);
}

/* A zone's own region (Sampler's): its loop, snapped to the markers, Link,
 * and the loop length a connection moves. */
static void smp_zone_region_note(const float* z, const int32_t* marks, int32_t mark_n, int snap,
                                 float vel_to_length) {
  le_sampler* d = &g_smp;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, marks, mark_n, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_LOOP_MODULATED, 0.0f);
  smp_set(d, LE_SMP_SNAP, (float)snap);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_AMOUNT_A, vel_to_length);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_LOOP_LENGTH);
  CHECK(le_sampler_note_on(d, 1, 60, 127, 0) == 0);
}

static void test_sampler_zone_region(void) {
  printf("test_sampler_zone_region\n");
  static const int32_t marks[9] = {0, 500, 1000, 1500, 2000, 2500, 3000, 3500, SMP_FRAMES};
  smp_fixture();
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  z[LE_SMP_ZONE_SUSTAIN_START] = 1100.0f;
  z[LE_SMP_ZONE_SUSTAIN_END] = 2700.0f;
  z[LE_SMP_ZONE_SUSTAIN_MODE] = 1.0f;
  z[LE_SMP_ZONE_SUSTAIN_FADE] = 300.0f;
  const le_smp_voice* v = &g_smp.voices[0];
  /* unsnapped: the stored loop, the whole zone */
  smp_zone_region_note(z, marks, 9, 0, 0.0f);
  CHECK(v->rd.pos == 0 && v->loop);
  CHECK(v->wrap_at == (int64_t)2401 << 32 && v->wrap_by == (int64_t)1601 << 32);
  CHECK(v->end_at == (int64_t)4000 << 32);
  /* snapped: the loop from the marker at 1000 to just past the one at
   * 2500, the zone's end just past the last marker inside it */
  smp_zone_region_note(z, marks, 9, 1, 0.0f);
  CHECK(v->rd.pos == 0);
  CHECK(v->wrap_at == (int64_t)2202 << 32 && v->wrap_by == (int64_t)1502 << 32);
  CHECK(v->end_at == (int64_t)3502 << 32);
  /* the crossfade keeps within the frames before the loop */
  z[LE_SMP_ZONE_SUSTAIN_FADE] = 1500.0f;
  smp_zone_region_note(z, marks, 9, 0, 0.0f);
  CHECK(v->wrap_at == (int64_t)1601 << 32);
  z[LE_SMP_ZONE_SUSTAIN_FADE] = 300.0f;
  /* Link starts the zone at the loop's start */
  z[LE_SMP_ZONE_LINK] = 1.0f;
  smp_zone_region_note(z, marks, 9, 0, 0.0f);
  CHECK(v->rd.pos == (int64_t)1100 << 32);
  z[LE_SMP_ZONE_LINK] = 0.0f;
  /* the velocity lengthens the loop from its start */
  smp_zone_region_note(z, marks, 9, 0, 50.0f);
  CHECK(v->wrap_at > (int64_t)2401 << 32 && v->wrap_by > (int64_t)1601 << 32);
  CHECK(llabs((v->wrap_at - v->wrap_by) - ((int64_t)800 << 32)) < (1 << 16));
  le_sampler_free_samples(&g_smp);
}

/* The release loop: released, the sustain loop hands over at its next wrap,
 * from outside the release loop playing on to it, from inside going on at
 * its start (less the sustain loop's fade), or back from its end when it
 * goes back and forth. */
static const le_smp_voice* smp_release_loop_note(float rl_start, float rl_mode, float sl_fade) {
  le_sampler* d = &g_smp;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  z[LE_SMP_ZONE_END] = 399.0f;
  z[LE_SMP_ZONE_SUSTAIN_START] = 100.0f;
  z[LE_SMP_ZONE_SUSTAIN_END] = 199.0f;
  z[LE_SMP_ZONE_SUSTAIN_MODE] = 1.0f;
  z[LE_SMP_ZONE_SUSTAIN_FADE] = sl_fade;
  z[LE_SMP_ZONE_RELEASE_START] = rl_start;
  z[LE_SMP_ZONE_RELEASE_MODE] = rl_mode;
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, (double)OPR_SR, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_LOOP_MODULATED, 0.0f);
  smp_set(d, LE_SMP_INTERPOLATION, 0.0f);
  CHECK(le_sampler_note_on(d, 1, 60, 127, 0) == 0);
  return smp_voice_of(1);
}

static void test_sampler_release_loop(void) {
  printf("test_sampler_release_loop\n");
  static float l[400], r[400];
  le_sampler* d = &g_smp;
  smp_fixture();
  /* from outside: plays on to the release loop's end, then loops it */
  const le_smp_voice* v = smp_release_loop_note(300.0f, 1.0f, 0.0f);
  le_sampler_render(d, l, r, 250);
  CHECK(v->rd.pos >> 32 == 150);
  le_sampler_note_off(d, 1);
  CHECK(v->release_next);
  le_sampler_render(d, l, r, 50);
  CHECK(v->rd.pos >> 32 == 200 && !v->release_next && v->wrap_at == (int64_t)400 << 32);
  le_sampler_render(d, l, r, 200);
  CHECK(v->rd.pos >> 32 == 300 && v->loop);
  /* from inside: on at its start, then around it */
  v = smp_release_loop_note(150.0f, 1.0f, 0.0f);
  le_sampler_render(d, l, r, 250);
  le_sampler_note_off(d, 1);
  le_sampler_render(d, l, r, 50);
  CHECK(v->rd.pos >> 32 == 150 && !v->reverse);
  le_sampler_render(d, l, r, 250);
  CHECK(v->rd.pos >> 32 == 150);
  /* back and forth: back from its end, forward again at its start */
  v = smp_release_loop_note(150.0f, 2.0f, 0.0f);
  le_sampler_render(d, l, r, 250);
  le_sampler_note_off(d, 1);
  le_sampler_render(d, l, r, 50);
  CHECK(v->rd.pos >> 32 == 399 && v->reverse);
  le_sampler_render(d, l, r, 250);
  CHECK(v->rd.pos >> 32 == 150 && !v->reverse);
  /* the sustain loop's fade: on at the start less that fade, crossfading */
  v = smp_release_loop_note(150.0f, 1.0f, 10.0f);
  le_sampler_note_off(d, 1);
  le_sampler_render(d, l, r, 190);
  CHECK(v->rd.pos >> 32 == 140 && v->xfade_left > 0 && v->tail.pos >> 32 == 190);
  /* the loop a connection moves: the next pass takes it */
  v = smp_release_loop_note(0.0f, 3.0f, 0.0f);
  CHECK(v->wrap_at == (int64_t)200 << 32);
  smp_set(d, LE_SMP_MOD_CTRL + 2 * LE_SMP_MOD_FIELDS + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, LE_SMP_MOD_CTRL + 2 * LE_SMP_MOD_FIELDS + LE_SMP_MOD_TARGET_A,
          (float)LE_SMP_TARGET_LOOP_START);
  le_sampler_expression(d, LE_SYNTH_MOD, 1.0f);
  le_sampler_render(d, l, r, 200);
  CHECK(v->rd.pos >> 32 == 300 && v->wrap_at == (int64_t)400 << 32);
  le_sampler_expression(d, LE_SYNTH_MOD, 0.0f);
  /* a sample played backward keeps its sustain loop */
  v = smp_release_loop_note(150.0f, 1.0f, 0.0f);
  smp_set(d, LE_SMP_REVERSE, 1.0f);
  CHECK(le_sampler_note_on(d, 2, 60, 127, 0) == 0);
  le_sampler_note_off(d, 2);
  CHECK(!smp_voice_of(2)->release_next && smp_voice_of(2)->loop);
  le_sampler_free_samples(d);
}

/* Time: the velocity's connection stretches the envelopes as the note
 * starts, EnvTime kept within +-100 % (each note on a key of its own, so
 * none retriggers another). */
static void test_sampler_time(void) {
  printf("test_sampler_time\n");
  le_sampler* d = &g_smp;
  smp_reference(d, 0, (double)OPR_SR, 1);
  CHECK(le_sampler_note_on(d, 1, 60, 127, 0) == 0);
  CHECK(smp_voice_of(1)->amp.fglob == 1.0f);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_TIME);
  CHECK(le_sampler_note_on(d, 2, 62, 127, 0) == 0);
  const float e = (2.0f * 63.0f / 127.0f) * 100.0f * 0.01f;
  CHECK(fabsf(smp_voice_of(2)->amp.fglob - le_exp2_linear(e * 3.0f)) < 1e-4f);
  smp_set(d, LE_SMP_ENV_TIME, 50.0f);
  CHECK(le_sampler_note_on(d, 3, 64, 127, 0) == 0);
  CHECK(smp_voice_of(3)->amp.fglob == le_exp2_linear(3.0f));
  /* the mod wheel moved during a note: the running segments take the new
   * length from the next step */
  smp_set(d, LE_SMP_ENV_TIME, 0.0f);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_AMOUNT_A, 0.0f);
  smp_set(d, LE_SMP_MOD_CTRL + 2 * LE_SMP_MOD_FIELDS + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, LE_SMP_MOD_CTRL + 2 * LE_SMP_MOD_FIELDS + LE_SMP_MOD_TARGET_A,
          (float)LE_SMP_TARGET_TIME);
  smp_set(d, LE_SMP_AMP_ENV + LE_SMP_ENV_ATTACK_TIME, 1000.0f);
  CHECK(le_sampler_note_on(d, 4, 66, 127, 0) == 0);
  const le_smp_voice* v = smp_voice_of(4);
  CHECK(v->amp.fglob == 1.0f);
  const int32_t timer = v->amp.timer;
  static float l[256], r[256];
  le_sampler_expression(d, LE_SYNTH_MOD, 1.0f);
  le_sampler_render(d, l, r, 256);
  CHECK(v->amp.fglob == le_exp2_linear(3.0f));
  CHECK(v->amp.timer > 4 * timer);
  le_sampler_expression(d, LE_SYNTH_MOD, 0.0f);
  le_sampler_free_samples(d);
}

/* The selector: a note plays the zones whose selector range holds it, the
 * device's selector moved by its connections as the note arrives, and a
 * zone's selector fade scales it. */
static void test_sampler_selector(void) {
  printf("test_sampler_selector\n");
  le_sampler* d = &g_smp;
  smp_fixture();
  float lo[LE_SAMPLER_ZONE_SETTINGS], hi[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(lo, SMP_FRAMES, 60);
  smp_zone(hi, SMP_FRAMES, 72);
  lo[LE_SMP_ZONE_SEL_MAX] = 63.0f;
  lo[LE_SMP_ZONE_SEL_FADE_MAX] = 63.0f;
  hi[LE_SMP_ZONE_SEL_MIN] = 64.0f;
  hi[LE_SMP_ZONE_SEL_FADE_MIN] = 96.0f;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, lo, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_add_sample(d, hi, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  CHECK(le_sampler_note_on(d, 1, 60, 100, 0) == 0);
  CHECK(smp_voice_of(1)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 60.0f);
  CHECK(smp_voice_of(1)->zone_xf == 1.0f);
  /* 80 picks the upper zone, (80 - 64 + 1) / (96 - 64 + 1) into its fade */
  smp_set(d, LE_SMP_SAMPLE_SELECTOR, 80.0f);
  CHECK(le_sampler_note_on(d, 2, 62, 100, 0) == 0);
  CHECK(smp_voice_of(2)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 72.0f);
  CHECK(fabsf(smp_voice_of(2)->zone_xf - 17.0f / 33.0f) < 1e-6f);
  /* from 0, the velocity takes it up: 127 * (1 + 126 / 127) / 2, past the
   * upper zone's fade */
  smp_set(d, LE_SMP_SAMPLE_SELECTOR, 0.0f);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_SAMPLE_SELECTOR);
  CHECK(le_sampler_note_on(d, 3, 64, 127, 0) == 0);
  CHECK(smp_voice_of(3)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 72.0f);
  CHECK(smp_voice_of(3)->zone_xf == 1.0f);
  /* and the lowest velocity leaves it at 0.5, which rounds away from 0 */
  CHECK(le_sampler_note_on(d, 4, 65, 1, 0) == 0);
  CHECK(smp_voice_of(4)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 60.0f);
  /* LFO 2 moves it by the first value the note's voice starts it at, taken
   * 0..1: a sine retriggered at its top takes it to 127, at its bottom
   * leaves it at 0 */
  smp_set(d, LE_SMP_MOD_VEL + LE_SMP_MOD_TARGET_A, 0.0f);
  const int32_t lfo2 = LE_SMP_AUX_LFO;
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_ON, 1.0f);
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_TYPE, 0.0f);
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_RETRIGGER, 1.0f);
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_OFFSET, 90.0f);
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_SAMPLE_SELECTOR);
  CHECK(le_sampler_note_on(d, 5, 66, 100, 0) == 0);
  CHECK(smp_voice_of(5)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 72.0f);
  CHECK(smp_voice_of(5)->zone_xf == 1.0f);
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_OFFSET, 270.0f);
  CHECK(le_sampler_note_on(d, 6, 67, 100, 0) == 0);
  CHECK(smp_voice_of(6)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 60.0f);
  /* the auxiliary envelope by its first value too */
  smp_set(d, lfo2 + LE_SMP_AUX_LFO_ON, 0.0f);
  smp_set(d, LE_SMP_AUX_ENV_ON, 1.0f);
  smp_set(d, LE_SMP_MOD_AUX_ENV + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, LE_SMP_MOD_AUX_ENV + LE_SMP_MOD_TARGET_A, (float)LE_SMP_TARGET_SAMPLE_SELECTOR);
  CHECK(le_sampler_note_on(d, 7, 68, 100, 0) == 0);
  const float env = smp_voice_of(7)->aux_env_out;
  CHECK(smp_voice_of(7)->zone->z[LE_SMP_ZONE_ROOT_KEY] == (roundf(127.0f * env) >= 64.0f ? 72.0f : 60.0f));
  /* CC 74 is a rack chain's slide, and a cut puts it back to 0 */
  smp_set(d, LE_SMP_AUX_ENV_ON, 0.0f);
  smp_set(d, LE_SMP_MOD_CTRL + 4 * LE_SMP_MOD_FIELDS + LE_SMP_MOD_AMOUNT_A, 100.0f);
  smp_set(d, LE_SMP_MOD_CTRL + 4 * LE_SMP_MOD_FIELDS + LE_SMP_MOD_TARGET_A,
          (float)LE_SMP_TARGET_SAMPLE_SELECTOR);
  smp_set(d, LE_SMP_VOICES, 13.0f);
  le_sampler_expression(d, LE_SYNTH_SLIDE, 80.0f / 127.0f);
  CHECK(le_sampler_note_on(d, 8, 69, 100, 0) == 0);
  CHECK(smp_voice_of(8)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 72.0f);
  CHECK(fabsf(smp_voice_of(8)->zone_xf - 17.0f / 33.0f) < 1e-6f);
  le_sampler_cut(d);
  CHECK(le_sampler_note_on(d, 9, 70, 100, 0) == 0);
  CHECK(smp_voice_of(9)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 60.0f);
  le_sampler_free_samples(d);
}

/* A velocity between two zones is in the lower one, and in its fade as the
 * whole number below it. */
static void test_sampler_velocity_between_zones(void) {
  printf("test_sampler_velocity_between_zones\n");
  le_sampler* d = &g_smp;
  smp_fixture();
  float lo[LE_SAMPLER_ZONE_SETTINGS], hi[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(lo, SMP_FRAMES, 60);
  smp_zone(hi, SMP_FRAMES, 72);
  lo[LE_SMP_ZONE_VEL_MAX] = 71.0f;
  lo[LE_SMP_ZONE_VEL_FADE_MAX] = 61.0f;
  hi[LE_SMP_ZONE_VEL_MIN] = hi[LE_SMP_ZONE_VEL_FADE_MIN] = 72.0f;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, lo, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_add_sample(d, hi, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  CHECK(le_sampler_note_on(d, 1, 60, 71.9f, 0) == 0);
  const le_smp_voice* v = smp_voice_of(1);
  CHECK(v->zone != NULL && v->zone->z[LE_SMP_ZONE_ROOT_KEY] == 60.0f);
  CHECK(fabsf(v->zone_xf - 1.0f / 11.0f) < 1e-6f);
  CHECK(le_sampler_note_on(d, 2, 62, 72.0f, 0) == 0);
  CHECK(smp_voice_of(2)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 72.0f);
  le_sampler_free_samples(d);
}

/* Zone Shift moves the key zones are chosen by; their key crossfades keep
 * the note's own key, and a key outside a zone's range takes it whole. The
 * crossfades run on a line or a quarter sine. */
static void test_sampler_zone_shift(void) {
  printf("test_sampler_zone_shift\n");
  le_sampler* d = &g_smp;
  smp_fixture();
  float lo[LE_SAMPLER_ZONE_SETTINGS], hi[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(lo, SMP_FRAMES, 48);
  smp_zone(hi, SMP_FRAMES, 60);
  lo[LE_SMP_ZONE_KEY_MIN] = 48.0f;
  lo[LE_SMP_ZONE_KEY_FADE_MIN] = 48.0f;
  lo[LE_SMP_ZONE_KEY_MAX] = 59.0f;
  lo[LE_SMP_ZONE_KEY_FADE_MAX] = 59.0f;
  hi[LE_SMP_ZONE_KEY_MIN] = 48.0f;
  hi[LE_SMP_ZONE_KEY_FADE_MIN] = 60.0f;
  hi[LE_SMP_ZONE_KEY_MAX] = 71.0f;
  hi[LE_SMP_ZONE_KEY_FADE_MAX] = 71.0f;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, lo, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_add_sample(d, hi, NULL, g_smp_f, SMP_FRAMES, 1, 48000.0, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_ZONE_SHIFT, 12.0f);
  /* 36 chooses as 48: both zones, the upper one whole although 48 is in
   * its fade, since 36 is below its range */
  CHECK(le_sampler_note_on(d, 1, 36, 100, 0) == 0);
  int32_t n = 0;
  for (int32_t i = 0; i < LE_SMP_VOICE_SLOTS; ++i) {
    const le_smp_voice* v = &d->voices[i];
    if (v->state == 0 || v->origin != 1) continue;
    CHECK(v->zone_xf == 1.0f);
    ++n;
  }
  CHECK(n == 2);
  /* 48 chooses as 60: the upper zone alone, at 48's place in its fade */
  CHECK(le_sampler_note_on(d, 2, 48, 100, 0) == 0);
  CHECK(smp_voice_of(2)->zone->z[LE_SMP_ZONE_ROOT_KEY] == 60.0f);
  CHECK(fabsf(smp_voice_of(2)->zone_xf - 1.0f / 13.0f) < 1e-6f);
  /* the sine crossfade: a quarter sine over the same line */
  smp_set(d, LE_SMP_LAYER_CROSSFADE, 1.0f);
  CHECK(le_sampler_note_on(d, 3, 50, 100, 0) == 0);
  CHECK(fabsf(smp_voice_of(3)->zone_xf - (float)sin(1.5707963267948966 * 3.0 / 13.0)) < 1e-6f);
  le_sampler_free_samples(d);
}

/* A loop's own detune: the rate it plays at inside the loop (an octave
 * here), from the first pass, or from the start when the zone starts in
 * it; a release that leaves the loop keeps it until the reader passes
 * where the loop would have wrapped. Simpler's loop takes the zone's
 * sustain loop detune as well. */
static const le_smp_voice* smp_detuned_loop_note(float link, int simpler) {
  le_sampler* d = &g_smp;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  z[LE_SMP_ZONE_END] = 399.0f;
  z[LE_SMP_ZONE_SUSTAIN_START] = 100.0f;
  z[LE_SMP_ZONE_SUSTAIN_END] = 199.0f;
  z[LE_SMP_ZONE_SUSTAIN_MODE] = 1.0f;
  z[LE_SMP_ZONE_SUSTAIN_DETUNE] = 1200.0f;
  z[LE_SMP_ZONE_RELEASE_MODE] = 0.0f;
  z[LE_SMP_ZONE_LINK] = link;
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 1, (double)OPR_SR, NULL, 0, NULL) == 0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_LOOP_MODULATED, simpler ? 1.0f : 0.0f);
  smp_set(d, LE_SMP_LOOP_ON, simpler ? 1.0f : 0.0f);
  smp_set(d, LE_SMP_LOOP_LENGTH, 0.5f);
  smp_set(d, LE_SMP_INTERPOLATION, 0.0f);
  CHECK(le_sampler_note_on(d, 1, 60, 127, 0) == 0);
  return smp_voice_of(1);
}

static void test_sampler_loop_detune(void) {
  printf("test_sampler_loop_detune\n");
  static float l[400], r[400];
  le_sampler* d = &g_smp;
  smp_fixture();
  const int64_t one = (int64_t)1 << 32;
  const le_smp_voice* v = smp_detuned_loop_note(0.0f, 0);
  CHECK(v->inc == one);
  le_sampler_render(d, l, r, 200);
  CHECK(v->rd.pos >> 32 == 100 && v->inc == 2 * one);
  le_sampler_note_off(d, 1);
  le_sampler_render(d, l, r, 49);
  CHECK(v->rd.pos >> 32 == 198 && v->inc == 2 * one && !v->loop);
  le_sampler_render(d, l, r, 1);
  CHECK(v->rd.pos >> 32 == 200 && v->inc == one);
  v = smp_detuned_loop_note(1.0f, 0);
  CHECK(v->rd.pos >> 32 == 100 && v->inc == 2 * one);
  /* Simpler's own loop, over the zone's last half, plays the zone's
   * sustain loop detune too */
  v = smp_detuned_loop_note(0.0f, 1);
  CHECK(v->inc == one);
  le_sampler_render(d, l, r, 400);
  CHECK(v->loop && v->inc == 2 * one);
  le_sampler_free_samples(d);
}

/* ---- warped zones (sampler_warp.h) ---- */

enum { WARP_FRAMES = 48000 };
static float g_warp_x[WARP_FRAMES];
static const int32_t g_warp_onsets[4] = {0, 12000, 24000, 36000};
static const double g_warp_frames[2] = {0.0, 24000.0};
static const double g_warp_beats[2] = {0.0, 1.0};

/* A second of a decaying tone struck every quarter second: at 120 beats a
 * minute, four half beats. */
static void warp_fixture(void) {
  for (int32_t i = 0; i < WARP_FRAMES; ++i) {
    const double t = (double)(i % 12000);
    g_warp_x[i] = (float)(0.8 * exp(-t / 9000.0) * sin(2.0 * M_PI * 0.01 * t));
  }
}

static le_sampler_warp warp_of(int32_t mode, int32_t repeat, float envelope) {
  const le_sampler_warp w = {
      .mode = mode,
      .repeat = repeat,
      .envelope = envelope,
      .point_count = 2,
      .frames = g_warp_frames,
      .beats = g_warp_beats,
      .onsets = g_warp_onsets,
      .onset_count = 4,
  };
  return w;
}

/* The device playing the fixture warped by `w` (NULL: as it is) with the
 * song at `bpm`. */
static void warp_reference(le_sampler* d, const le_sampler_warp* w, float bpm) {
  smp_reference(d, 0, (double)OPR_SR, 1);
  warp_fixture();
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, WARP_FRAMES, 60);
  CHECK(le_sampler_begin_samples(d) == 0);
  CHECK(le_sampler_add_sample(d, z, NULL, g_warp_x, WARP_FRAMES, 1, (double)OPR_SR, NULL, 0, w) ==
        0);
  CHECK(le_sampler_commit_samples(d) == 0);
  smp_set(d, LE_SMP_INTERPOLATION, 1.0f);
  le_sampler_set_tempo(d, bpm);
}

/* The last sample of x past 1e-4, or -1. */
static int32_t warp_last(const float* x, int32_t n) {
  while (n > 0 && fabsf(x[n - 1]) < 1e-4f) --n;
  return n - 1;
}

/* A warp the engine cannot play is refused, the zone with it. */
static void test_sampler_warp_refused(void) {
  printf("test_sampler_warp_refused\n");
  smp_reference(&g_smp, 0, (double)OPR_SR, 1);
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, WARP_FRAMES, 60);
  const double same[2] = {1.0, 1.0}, bad[2] = {0.0, (double)NAN};
  const int32_t late[2] = {0, WARP_FRAMES + 1}, twice[2] = {5, 5};
  le_sampler_warp w[12];
  for (int32_t i = 0; i < 12; ++i) w[i] = warp_of(0, 1, 1.0f);
  w[0].mode = LE_SAMPLER_WARP_MODES;
  w[1].repeat = -1;
  w[2].grid = -1.0;
  w[3].envelope = 1.5f;
  w[4].point_count = 1;
  w[5].frames = same;
  w[6].beats = same;
  w[7].beats = bad;
  w[8].onsets = late;
  w[8].onset_count = 2;
  w[9].onsets = twice;
  w[9].onset_count = 2;
  w[10].onsets = NULL;
  w[11].point_count = LE_SAMPLER_WARP_POINTS_MAX + 1;
  CHECK(le_sampler_begin_samples(&g_smp) == 0);
  for (int32_t i = 0; i < 12; ++i) {
    CHECK(le_sampler_add_sample(&g_smp, z, NULL, g_warp_x, WARP_FRAMES, 1, 48000.0, NULL, 0,
                                &w[i]) == -1);
  }
  CHECK(le_sampler_commit_samples(&g_smp) == 0);
}

/* At the sample's own tempo a warped note plays the sample as it is,
 * whatever fills its gaps; its length follows the tempo while its pitch
 * stays. */
static void test_sampler_warp_beats(void) {
  printf("test_sampler_warp_beats\n");
  enum { N = 3 * WARP_FRAMES };
  static float plain[N], l[N], r[N];
  warp_reference(&g_smp, NULL, 120.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, plain, r, N);
  for (int32_t repeat = 0; repeat < LE_SAMPLER_WARP_REPEATS; ++repeat) {
    const le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, repeat, 1.0f);
    warp_reference(&g_smp, &w, 120.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, N);
    float off = 0.0f;
    for (int32_t i = 0; i < N; ++i) off = fmaxf(off, fabsf(l[i] - plain[i]));
    CHECK(off < 1e-3f);

    /* half as fast: twice as long, each hit on its beat */
    warp_reference(&g_smp, &w, 60.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, N);
    const int32_t end = warp_last(l, N);
    CHECK(end > 95000 && end < 96100);
    for (int32_t hit = 0; hit < 4; ++hit) {
      float d = 0.0f;
      for (int32_t i = 0; i < 4000; ++i) {
        d = fmaxf(d, fabsf(l[hit * 24000 + i] - plain[hit * 12000 + i]));
      }
      CHECK(d < 1e-3f);
    }
    /* the rest of each segment: silent, or its second half again */
    const float fill = opr_peak(l + 14000, 6000);
    CHECK(repeat == 0 ? fill == 0.0f : fill > 0.02f);

    /* twice as fast: half as long */
    warp_reference(&g_smp, &w, 240.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, l, r, N);
    CHECK(warp_last(l, N) > 23000 && warp_last(l, N) < 24100);
    float d = 0.0f;
    for (int32_t i = 0; i < 4000; ++i) d = fmaxf(d, fabsf(l[18000 + i] - plain[36000 + i]));
    CHECK(d < 1e-3f);
  }
}

/* The key moves a warped note's pitch, not its time: an octave up, each
 * segment reads twice as fast and starts where it did. */
static void test_sampler_warp_key(void) {
  printf("test_sampler_warp_key\n");
  enum { N = 60000 };
  static float l[N], r[N];
  const le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, LE_SAMPLER_WARP_REPEAT_OFF, 1.0f);
  warp_reference(&g_smp, &w, 120.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 72, 100, 0) == 0);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, N);
  float d = 0.0f;
  for (int32_t hit = 0; hit < 4; ++hit) {
    for (int32_t i = 0; i < 4000; ++i) {
      d = fmaxf(d, fabsf(l[hit * 12000 + i] - g_warp_x[hit * 12000 + 2 * i] * g));
    }
  }
  CHECK(d < 1e-3f);
  CHECK(opr_peak(l + 7000, 4000) == 0.0f);
}

/* Each segment dies away by the envelope, and starts at full level. */
static void test_sampler_warp_envelope(void) {
  printf("test_sampler_warp_envelope\n");
  enum { N = 48000 };
  static float full[N], l[N], r[N];
  for (int32_t k = 0; k < 2; ++k) {
    const le_sampler_warp w =
        warp_of(LE_SAMPLER_WARP_BEATS, LE_SAMPLER_WARP_REPEAT_OFF, k ? 0.0f : 1.0f);
    warp_reference(&g_smp, &w, 120.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, k ? l : full, r, N);
  }
  for (int32_t hit = 0; hit < 4; ++hit) {
    const int32_t at = hit * 12000;
    CHECK(fabsf(l[at + 25] / full[at + 25] - 1.0f) < 0.05f);
    /* 84 dB over 150 ms: 28 dB in 50 */
    const float half = opr_peak(l + at + 2400, 100) / opr_peak(full + at + 2400, 100);
    CHECK(half > 0.03f && half < 0.05f);
  }
}

/* Between frames a warped note is read in a line, whatever Interpolation
 * is; at a whole rate linear and none read frame by frame. */
static void test_sampler_warp_interpolation(void) {
  printf("test_sampler_warp_interpolation\n");
  enum { N = 20000 };
  static float x[4][N], r[N];
  const le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, LE_SAMPLER_WARP_REPEAT_OFF, 1.0f);
  for (int32_t key = 60; key < 64; key += 3) {
    for (int32_t mode = 0; mode < 4; ++mode) {
      warp_reference(&g_smp, &w, 120.0f);
      smp_set(&g_smp, LE_SMP_INTERPOLATION, (float)mode);
      CHECK(le_sampler_note_on(&g_smp, 1, key, 100, 0) == 0);
      le_sampler_render(&g_smp, x[mode], r, N);
    }
    CHECK(memcmp(x[0], x[1], sizeof(r)) == 0);
    CHECK(memcmp(x[2], x[3], sizeof(r)) == 0);
    float d = 0.0f;
    for (int32_t i = 0; i < 5000; ++i) d = fmaxf(d, fabsf(x[1][i] - x[2][i]));
    CHECK(d < 1e-6f);
  }
}

/* A note whose first segment is over within 2 ms plays on through it; after
 * a longer one the next segment's reader takes over. */
static void test_sampler_warp_opening(void) {
  printf("test_sampler_warp_opening\n");
  static const int32_t brief[2] = {0, 200}, longer[2] = {0, 1000};
  for (int32_t k = 0; k < 2; ++k) {
    le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, LE_SAMPLER_WARP_REPEAT_OFF, 1.0f);
    w.onsets = k == 0 ? brief : longer;
    w.onset_count = 2;
    warp_reference(&g_smp, &w, 60.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    float l, r;
    double at = 0.0;
    int32_t jump = 0;
    for (int32_t i = 1; i < 4000 && jump == 0; ++i) {
      le_sampler_render(&g_smp, &l, &r, 1);
      const double now = (double)smp_voice_of(1)->stretch.rd.pos / 4294967296.0;
      if (fabs(now - at - 1.0) > 0.5) jump = i;
      at = now;
    }
    CHECK(k == 0 ? jump == 0 || jump > 1000 : jump > 500 && jump < 540);
  }
}

/* With no transients a segment is a grid of beats. */
static void test_sampler_warp_grid(void) {
  printf("test_sampler_warp_grid\n");
  enum { N = 96000 };
  static float l[N], r[N];
  le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, LE_SAMPLER_WARP_REPEAT_OFF, 1.0f);
  w.grid = 0.5;
  warp_reference(&g_smp, &w, 60.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, N);
  float d = 0.0f;
  for (int32_t hit = 0; hit < 4; ++hit) {
    for (int32_t i = 0; i < 4000; ++i) {
      d = fmaxf(d, fabsf(l[hit * 24000 + i] - g_warp_x[hit * 12000 + i] * g));
    }
  }
  CHECK(d < 1e-3f);
  /* no transients and no grid: quarter beats */
  w.grid = 0.0;
  w.onset_count = 0;
  warp_reference(&g_smp, &w, 60.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  d = 0.0f;
  for (int32_t i = 0; i < 4000; ++i) d = fmaxf(d, fabsf(l[12000 + i] - g_warp_x[6000 + i] * g));
  CHECK(d < 1e-3f);
}

/* Re-Pitch reads at the tempo's speed, whatever the key; the tempo may
 * change while it plays. */
static void test_sampler_warp_repitch(void) {
  printf("test_sampler_warp_repitch\n");
  enum { N = 110000 };
  static float l[N], r[N];
  const le_sampler_warp w = warp_of(LE_SAMPLER_WARP_REPITCH, 0, 1.0f);
  for (int32_t key = 60; key < 73; key += 12) {
    warp_reference(&g_smp, &w, 60.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, key, 100, 0) == 0);
    const float g = g_smp.voices[0].gl;
    le_sampler_render(&g_smp, l, r, N);
    float d = 0.0f;
    for (int32_t i = 0; i < 40000; ++i) d = fmaxf(d, fabsf(l[2 * i] - g_warp_x[i] * g));
    CHECK(d < 1e-3f);
    CHECK(warp_last(l, N) > 95000 && warp_last(l, N) < 96100);
  }
  warp_reference(&g_smp, &w, 60.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, 48000);
  le_sampler_set_tempo(&g_smp, 120.0f);
  le_sampler_render(&g_smp, l + 48000, r, N - 48000);
  CHECK(warp_last(l, N) > 71000 && warp_last(l, N) < 72100);
}

/* A warped loop comes round on the beat, and a one-shot's fade-out ends
 * with the stretched sample. */
static void test_sampler_warp_region(void) {
  printf("test_sampler_warp_region\n");
  enum { N = 4 * WARP_FRAMES + 8000 };
  static float l[N], r[N];
  const le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, LE_SAMPLER_WARP_REPEAT_FORWARD, 1.0f);
  warp_reference(&g_smp, &w, 60.0f);
  smp_set(&g_smp, LE_SMP_LOOP_ON, 1.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  le_sampler_render(&g_smp, l, r, N);
  float d = 0.0f;
  for (int32_t i = 0; i < 4000; ++i) {
    d = fmaxf(d, fabsf(l[96000 + i] - l[i]));
    d = fmaxf(d, fabsf(l[192000 + i] - l[i]));
  }
  CHECK(d < 0.03f);
  CHECK(opr_peak(l, N) < 1.0f);

  warp_reference(&g_smp, &w, 60.0f);
  smp_set(&g_smp, LE_SMP_PLAYBACK_MODE, 1.0f);
  smp_set(&g_smp, LE_SMP_ONE_SHOT_FADE_IN, 0.0f);
  smp_set(&g_smp, LE_SMP_ONE_SHOT_FADE_OUT, 1000.0f);
  CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
  const float g = g_smp.voices[0].gl;
  le_sampler_render(&g_smp, l, r, N);
  /* the last second fades: untouched at its start, half way at its middle */
  CHECK(fabsf(opr_peak(l + 48000, 300) / (opr_peak(g_warp_x, 300) * g) - 1.0f) < 0.02f);
  CHECK(fabsf(opr_peak(l + 72000, 300) / (opr_peak(g_warp_x, 300) * g) - 0.5f) < 0.02f);
  CHECK(warp_last(l, N) < 96100);
}

/* A sample played backward is not stretched. */
static void test_sampler_warp_backward(void) {
  printf("test_sampler_warp_backward\n");
  enum { N = 60000 };
  static float plain[N], l[N], r[N];
  for (int32_t k = 0; k < 2; ++k) {
    const le_sampler_warp w = warp_of(LE_SAMPLER_WARP_BEATS, 1, 1.0f);
    warp_reference(&g_smp, k ? &w : NULL, 90.0f);
    smp_set(&g_smp, LE_SMP_REVERSE, 1.0f);
    CHECK(le_sampler_note_on(&g_smp, 1, 60, 100, 0) == 0);
    le_sampler_render(&g_smp, k ? l : plain, r, N);
  }
  CHECK(memcmp(plain, l, sizeof(l)) == 0);
}

/* Any key, tempo, map and block size: bounded, and the same whatever the
 * blocks. */
static void test_sampler_warp_extremes(void) {
  printf("test_sampler_warp_extremes\n");
  enum { N = 60000 };
  static float a[N], b[N], r[N];
  static const float kBpm[4] = {20.0f, 97.3f, 240.0f, 999.0f};
  static const int32_t close[5] = {1, 3, 40, 41, WARP_FRAMES};
  static const double steep[3] = {0.0, 100.0, 40000.0}, late[3] = {-3.0, 1.0, 1.01};
  for (int32_t k = 0; k < 48; ++k) {
    le_sampler_warp w = warp_of(k & 1, (k >> 1) % 3, k % 5 ? 0.4f : 0.0f);
    if (k % 3 == 1) {
      w.onsets = close;
      w.onset_count = 5;
    } else if (k % 3 == 2) {
      w.grid = 0.125;
    }
    if (k % 4 > 1) {
      w.frames = steep;
      w.beats = late;
      w.point_count = 3;
    }
    for (int32_t pass = 0; pass < 2; ++pass) {
      float* out = pass ? b : a;
      warp_reference(&g_smp, &w, kBpm[(k / 6) % 4]);
      smp_set(&g_smp, LE_SMP_LOOP_ON, (float)((k >> 3) & 1));
      smp_set(&g_smp, LE_SMP_LOOP_FADE, 0.5f);
      smp_set(&g_smp, LE_SMP_PLAYBACK_MODE, (float)((k >> 4) & 1));
      CHECK(le_sampler_note_on(&g_smp, 1, k * 37 % 128, 100, 0) == 0);
      for (int32_t i = 0; i < N;) {
        const int32_t n = pass ? (i % 97) + 1 : 512;
        const int32_t m = n < N - i ? n : N - i;
        le_sampler_render(&g_smp, out + i, r, m);
        i += m;
      }
    }
    int fine = 1;
    for (int32_t i = 0; i < N; ++i) fine &= isfinite(a[i]) && fabsf(a[i]) < 4.0f;
    CHECK(fine);
    CHECK(memcmp(a, b, sizeof(a)) == 0);
  }
}

/* Zones of one file share its samples (SEG-333), and sound as with a copy each,
 * bit for bit, when the set is replaced and freed too. */
static void test_sampler_zones_share_a_sample(void) {
  printf("test_sampler_zones_share_a_sample\n");
  enum { N = 9600 };
  static float l[2][N], r[2][N];
  static const int32_t marks[] = {100, 900};
  const double frames[] = {0.0, 1000.0, (double)SMP_FRAMES};
  const double beats[] = {0.0, 1.0, 2.0};
  const le_sampler_warp warp = {.grid = 1.0, .envelope = 1.0f, .point_count = 3,
                                .frames = frames, .beats = beats};
  smp_fixture();
  for (int is16 = 0; is16 < 2; ++is16) {
    for (int warped = 0; warped < 2; ++warped) {
      const le_sampler_warp* w = warped ? &warp : NULL;
      for (int shared = 0; shared < 2; ++shared) {
        le_sampler* d = &g_smp;
        le_sampler_free_samples(d);
        CHECK(le_sampler_init(d, OPR_SR) == 0);
        le_sampler_set_voice_limit(d, 32);
        CHECK(le_sampler_share_sample(d, NULL, 0, NULL, 0, NULL) == -1);
        for (int set = 0; set < 2; ++set) { /* the second replaces the first */
          float z[LE_SAMPLER_ZONE_SETTINGS];
          CHECK(le_sampler_begin_samples(d) == 0);
          smp_zone(z, SMP_FRAMES, 60);
          CHECK(le_sampler_share_sample(d, z, 0, NULL, 0, NULL) == -1);
          for (int k = 0; k < 3; ++k) {
            smp_zone(z, SMP_FRAMES, 60 + 5 * k);
            z[LE_SMP_ZONE_START] = (float)(50 * k);
            CHECK((shared && k > 0
                       ? le_sampler_share_sample(d, z, k - 1, marks, k, w)
                       : le_sampler_add_sample(d, z, is16 ? g_smp_i : NULL,
                                               is16 ? NULL : g_smp_f, SMP_FRAMES, 2,
                                               44100.0, marks, k, w)) == 0);
          }
          CHECK(le_sampler_share_sample(d, z, 3, NULL, 0, NULL) == -1);
          const le_smp_zone* zones = d->building->zones;
          CHECK(d->building->count == 3);
          CHECK((zones[1].samples == NULL) == shared);
          CHECK((zones[2].i16[1] == zones[0].i16[1] && zones[2].f32[1] == zones[0].f32[1]) ==
                shared);
          CHECK(zones[2].mark_n == 2 && zones[2].marks[1] == 900);
          CHECK(le_sampler_commit_samples(d) == 0);
          CHECK(le_sampler_note_on(d, ins_origin(1), 57, 100, 0) == 0);
          le_sampler_render(d, l[shared], r[shared], N);
          CHECK(opr_peak(l[shared], N) > 0.01f);
        }
      }
      CHECK(memcmp(l[0], l[1], sizeof(l[0])) == 0);
      CHECK(memcmp(r[0], r[1], sizeof(r[0])) == 0);
    }
  }
  le_sampler_free_samples(&g_smp);
}

/* A zone that shares a sample is held to that sample's length, and has the warp
 * it was given, not the one of the zone it shares with. */
static void test_sampler_shared_zone_is_its_own(void) {
  printf("test_sampler_shared_zone_is_its_own\n");
  const double frames[] = {0.0, (double)SMP_FRAMES};
  const double beats[] = {0.0, 1.0};
  const int32_t past[] = {SMP_FRAMES + 1};
  const le_sampler_warp warp = {.grid = 1.0, .envelope = 1.0f, .point_count = 2,
                                .frames = frames, .beats = beats};
  le_sampler_warp late = warp;
  late.onset_count = 1;
  late.onsets = past;
  smp_fixture();
  le_sampler* d = &g_smp;
  le_sampler_free_samples(d);
  CHECK(le_sampler_init(d, OPR_SR) == 0);
  CHECK(le_sampler_begin_samples(d) == 0);
  float z[LE_SAMPLER_ZONE_SETTINGS];
  smp_zone(z, SMP_FRAMES, 60);
  CHECK(le_sampler_add_sample(d, z, NULL, g_smp_f, SMP_FRAMES, 2, 44100.0, NULL, 0, &warp) == 0);
  CHECK(le_sampler_share_sample(d, z, 0, past, 1, NULL) == -1);
  CHECK(le_sampler_share_sample(d, z, 0, NULL, 0, &late) == -1);
  CHECK(d->building->count == 1);
  CHECK(le_sampler_share_sample(d, z, 0, NULL, 0, NULL) == 0);
  CHECK(d->building->zones[0].warp.mode == 0 && d->building->zones[1].warp.mode == -1);
  le_sampler_free_samples(d);
}

static void run_sampler_tests(void) {
  test_sampler_zones_share_a_sample();
  test_sampler_shared_zone_is_its_own();
  test_sampler_handover();
  test_sampler_back_and_forth();
  test_sampler_zone_region();
  test_sampler_release_loop();
  test_sampler_time();
  test_sampler_selector();
  test_sampler_velocity_between_zones();
  test_sampler_zone_shift();
  test_sampler_loop_detune();
  test_sampler_no_samples();
  test_sampler_rates();
  test_sampler_best_interpolation();
  test_sampler_oneshot_long_fade();
  test_sampler_linear_and_int16();
  test_sampler_loop_and_release();
  test_sampler_voices();
  test_sampler_zone_voices();
  test_sampler_snap();
  test_sampler_steal_waits();
  test_sampler_oneshot_steal_start();
  test_sampler_tick_grid();
  test_sampler_portamento();
  test_sampler_extremes();
  test_sampler_legacy_filter_level();
  test_sampler_crossfade_rate();
  test_sampler_tick_applies_next_sample();
  test_sampler_connections();
  test_sampler_lfo_stereo_phase();
  test_sampler_oscillator();
  test_sampler_shaper();
  test_sampler_aux_envelope();
  test_engine_sampler_slot_matches_offline();
  test_sampler_warp_refused();
  test_sampler_warp_beats();
  test_sampler_warp_key();
  test_sampler_warp_envelope();
  test_sampler_warp_interpolation();
  test_sampler_warp_opening();
  test_sampler_warp_grid();
  test_sampler_warp_repitch();
  test_sampler_warp_region();
  test_sampler_warp_backward();
  test_sampler_warp_extremes();
}
