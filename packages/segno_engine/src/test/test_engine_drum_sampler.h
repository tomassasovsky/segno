/* SEG-109: the Drum Sampler. Its own module first (drum_sampler_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_impulse.h (ins_* helpers, drift_run,
 * drift_peak, the imp_* sample). The samples are made up here, never a
 * file. */

#include "drum_sampler_voice.h"

static le_drum_sampler g_drs;

enum { DRS_SR = 48000, DRS_FRAMES = 6000 };

typedef struct {
  int32_t param;
  float value;
} drs_setting;

static void drs_set(le_drum_sampler* d, int32_t p, float v) {
  float vals[LE_DRUM_SAMPLER_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_drum_sampler_set_values(d, vals);
}

static int32_t drs_give(le_drum_sampler* d, const int16_t* i16, const float* f32, int32_t frames,
                        int32_t channels, int32_t rate) {
  const double z[LE_PAD_SAMPLE_SETTINGS] = {0};
  if (le_pad_samples_begin(&d->samples) != 0) return -1;
  const int32_t r =
      le_pad_samples_add(&d->samples, z, i16, f32, frames, channels, rate, NULL, 0);
  return r != 0 ? r : le_pad_samples_commit(&d->samples);
}

/* A fresh device at `rate` holding a mono sine of DRS_FRAMES at 44.1 kHz,
 * level at 0 dB whatever the velocity, a short envelope, no filter and no
 * effect. */
static void drs_reference(le_drum_sampler* d, int32_t rate) {
  static float s[DRS_FRAMES];
  for (int32_t i = 0; i < DRS_FRAMES; ++i) s[i] = (float)(0.5 * sin(0.05 * i));
  le_pad_samples_free(&d->samples);
  CHECK(le_drum_sampler_init(d, rate) == 0);
  CHECK(drs_give(d, NULL, s, DRS_FRAMES, 1, 44100) == 0);
  static const drs_setting base[] = {{LE_DRS_VOLUME, 0.0f}, {LE_DRS_VOLUME_VEL, 0.0f},
                                     {LE_DRS_HOLD, 0.02f},  {LE_DRS_DECAY, 0.1f},
                                     {LE_DRS_FILTER_ON, 0}, {LE_DRS_FX_ON, 0}};
  for (size_t i = 0; i < sizeof(base) / sizeof(base[0]); ++i) {
    drs_set(d, base[i].param, base[i].value);
  }
}

/* What each setting gives against reference values, a note of 2500 samples
 * at key 60: six samples of the left side. */
static void test_drum_sampler_values(void) {
  printf("test_drum_sampler_values\n");
  enum { N = 4001 };
  static const int32_t at[6] = {0, 1, 10, 500, 2000, 4000};
  static const struct {
    int32_t velocity;
    int32_t rate;
    drs_setting set[6]; /* to the first pair of zeroes after the first */
    float want[6];
  } cases[] = {
      {127, DRS_SR, {{0, 1}}, {0, 0.0047832f, 0.1849400f, -0.3810744f, -0.0430122f, 0.0010954f}},
      {127, DRS_SR, {{LE_DRS_TRANSPOSE, 7}, {LE_DRS_DETUNE, 0.3f}},
       {0, 0.0072867f, 0.2688574f, -0.2032759f, 0.0597596f, -0.0004761f}},
      {40, DRS_SR, {{LE_DRS_VOLUME_VEL, 0.35f}},
       {0, 0.0029493f, 0.1140338f, -0.2349700f, -0.0265212f, 0.0006754f}},
      {127, DRS_SR, {{LE_DRS_VOLUME, -12}, {LE_DRS_PAN, 0.5f}},
       {0, 0.0006502f, 0.0251411f, -0.0518041f, -0.0058472f, 0.0001489f}},
      {127, DRS_SR, {{LE_DRS_START, 0.25f}, {LE_DRS_LENGTH, 0.3f}},
       {0, -0.0407797f, 0.0046504f, -0.2320917f, 0, 0}},
      {127, DRS_SR, {{LE_DRS_ENV_MODE, 1}, {LE_DRS_ATTACK, 0.01f}},
       {0, 0.0000478f, 0.0046177f, -0.4144577f, -0.3475327f, 0.0242611f}},
      {127, DRS_SR,
       {{LE_DRS_FILTER_ON, 1}, {LE_DRS_FILTER_TYPE, 0}, {LE_DRS_FILTER_FREQ, 1000},
        {LE_DRS_FILTER_RES, 0.5f}},
       {0, 0.0000199f, 0.0440485f, -0.3780077f, -0.0399190f, 0.0012110f}},
      {127, DRS_SR,
       {{LE_DRS_FILTER_ON, 1}, {LE_DRS_FILTER_FREQ, 1000}, {LE_DRS_FILTER_RES, 0.5f}},
       {0, 0.0000001f, 0.0032116f, -0.1933360f, -0.0116335f, 0.0010180f}},
      {127, DRS_SR,
       {{LE_DRS_FILTER_ON, 1}, {LE_DRS_FILTER_TYPE, 2}, {LE_DRS_FILTER_FREQ, 1000},
        {LE_DRS_FILTER_RES, 0.5f}},
       {0, 0.0042860f, 0.0217047f, -0.0028997f, -0.0001714f, 0.0000156f}},
      {127, DRS_SR,
       {{LE_DRS_FILTER_ON, 1}, {LE_DRS_FILTER_TYPE, 3}, {LE_DRS_FILTER_FREQ, 1000},
        {LE_DRS_FILTER_PEAK, 3}},
       {0, 0.0057216f, 0.3814764f, -0.8523126f, -0.1104747f, 0.0018019f}},
      {100, DRS_SR,
       {{LE_DRS_FILTER_ON, 1}, {LE_DRS_FILTER_FREQ, 500},
        {LE_DRS_MOD_TARGET, LE_DRS_TARGET_FILTER}, {LE_DRS_MOD_AMOUNT, 0.5f}},
       {0, 0.0000002f, 0.0050604f, 0.0162462f, 0.0133803f, 0.0004774f}},
      {100, DRS_SR,
       {{LE_DRS_MOD_TARGET, LE_DRS_TARGET_DECAY}, {LE_DRS_MOD_AMOUNT, -0.5f}},
       {0, 0.0047832f, 0.1849400f, -0.3810744f, 0, 0}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 0}, {LE_DRS_STRETCH_FACTOR, 2},
        {LE_DRS_STRETCH_GRAIN, 0.01f}},
       {0, 0.0047832f, 0.1849400f, -0.1042576f, -0.0418509f, 0.0010917f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 1}, {LE_DRS_LOOP_OFFSET, 0.1f},
        {LE_DRS_LOOP_LENGTH, 0.02f}},
       {0, 0.0047832f, 0.1849400f, -0.3810744f, -0.0367122f, 0.0009968f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 2}, {LE_DRS_PITCH_AMOUNT, 0.5f},
        {LE_DRS_PITCH_DECAY, 0.05f}},
       {0, 0.0189531f, 0.4064355f, -0.0594015f, -0.0516616f, 0.0001635f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 3}, {LE_DRS_PUNCH_AMOUNT, 0.8f},
        {LE_DRS_PUNCH_TIME, 0.06f}},
       {0, 0.0072321f, 0.2796018f, -0.3976384f, -0.0245715f, 0.0015614f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 4}, {LE_DRS_8BIT_RATE, 5000},
        {LE_DRS_8BIT_DECAY, 0.5f}},
       {0, 0, 0.1030101f, -0.2796963f, -0.0354051f, 0.0010067f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 5}, {LE_DRS_FM_AMOUNT, 0.5f}, {LE_DRS_FM_FREQ, 200}},
       {0, 0.0047832f, 0.3029962f, 0.4587629f, 0.0326003f, -0.0006530f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 6}, {LE_DRS_RING_AMOUNT, 0.7f},
        {LE_DRS_RING_FREQ, 300}},
       {0, 0.0052393f, 0.1633050f, -0.3040943f, -0.0482798f, 0.0012295f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 7}, {LE_DRS_SUB_AMOUNT, 0.8f}, {LE_DRS_SUB_FREQ, 60}},
       {0.0006974f, 0.0068725f, 0.1992891f, -0.4729004f, -0.0444228f, 0.0007396f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 7}, {LE_DRS_SUB_AMOUNT, 0.8f}, {LE_DRS_SUB_FREQ, 60},
        {LE_DRS_ENV_MODE, 1}},
       {0.0006974f, 0.0068735f, 0.2360985f, -0.4774655f, -0.3448763f, 0.0227787f}},
      {127, DRS_SR,
       {{LE_DRS_FX_ON, 1}, {LE_DRS_FX_TYPE, 5}, {LE_DRS_FM_AMOUNT, 0.5f}, {LE_DRS_FM_FREQ, 200},
        {LE_DRS_ENV_MODE, 1}},
       {0, 0.0047832f, 0.3636072f, -0.3042610f, -0.2238602f, 0.0195461f}},
      {127, 96000,
       {{LE_DRS_TRANSPOSE, 7}, {LE_DRS_FILTER_ON, 1}, {LE_DRS_FILTER_FREQ, 1000}},
       {0, 0, 0.0001652f, 0.1237787f, -0.2270919f, -0.0224861f}},
  };
  static float l[N], r[N];
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    drs_reference(&g_drs, cases[c].rate);
    for (int32_t i = 0; i < 6 && (i == 0 || cases[c].set[i].param != 0); ++i) {
      drs_set(&g_drs, cases[c].set[i].param, cases[c].set[i].value);
    }
    CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, cases[c].velocity, 0) == 0);
    le_drum_sampler_render(&g_drs, l, r, 2500);
    le_drum_sampler_note_off(&g_drs, 1);
    le_drum_sampler_render(&g_drs, l + 2500, r + 2500, N - 2500);
    for (int32_t i = 0; i < 6; ++i) {
      const float got = l[at[i]];
      if (fabsf(got - cases[c].want[i]) > 1.5e-3f) {
        printf("  case %zu sample %d: %.7f, not %.7f\n", c, at[i], (double)got,
               (double)cases[c].want[i]);
      }
      CHECK(fabsf(got - cases[c].want[i]) <= 1.5e-3f);
    }
  }
  le_pad_samples_free(&g_drs.samples);
}

/* 16-bit samples play as the same floats, each channel on its side; Noise
 * and Sub Osc sound on a mono sample's both sides. */
static void test_drum_sampler_samples(void) {
  printf("test_drum_sampler_samples\n");
  enum { N = 1000 };
  static float l[N], r[N], l16[N], r16[N];
  imp_fixture();
  for (int32_t fx = -1; fx < 9; ++fx) {
    for (int32_t channels = 1; channels <= 2; ++channels) {
      for (int32_t is16 = 0; is16 < 2; ++is16) {
        drs_reference(&g_drs, DRS_SR);
        CHECK(drs_give(&g_drs, is16 ? g_imp_i : NULL, is16 ? NULL : g_imp_f, IMP_FRAMES, channels,
                       DRS_SR) == 0);
        drs_set(&g_drs, LE_DRS_FX_ON, fx < 0 ? 0.0f : 1.0f);
        drs_set(&g_drs, LE_DRS_FX_TYPE, (float)fx);
        drs_set(&g_drs, LE_DRS_NOISE_AMOUNT, 1.0f);
        drs_set(&g_drs, LE_DRS_SUB_AMOUNT, 1.0f);
        CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 100, 0) == 0);
        le_drum_sampler_render(&g_drs, is16 ? l16 : l, is16 ? r16 : r, N);
      }
      CHECK(drift_peak(l, N) > 0.1f);
      CHECK(memcmp(l, l16, sizeof(l)) == 0 && memcmp(r, r16, sizeof(r)) == 0);
      CHECK((memcmp(l, r, sizeof(l)) == 0) == (channels == 1));
    }
  }
  le_pad_samples_free(&g_drs.samples);
}

/* One voice: a second note waits 1 ms for the first to fade, then plays as
 * if it were alone; a third takes the waiting one's place. */
static void test_drum_sampler_one_voice(void) {
  printf("test_drum_sampler_one_voice\n");
  enum { N = 1000, FADE = 48 };
  static float al[N], ar[N], l[N], r[N];
  for (int32_t fx = 0; fx < 8; ++fx) { /* Noise plays on from where it was */
    drs_reference(&g_drs, DRS_SR);
    drs_set(&g_drs, LE_DRS_FX_ON, 1.0f);
    drs_set(&g_drs, LE_DRS_FX_TYPE, (float)fx);
    CHECK(le_drum_sampler_note_on(&g_drs, 1, 67, 90, 0) == 0);
    le_drum_sampler_render(&g_drs, al, ar, N);
    drs_reference(&g_drs, DRS_SR);
    drs_set(&g_drs, LE_DRS_FX_ON, 1.0f);
    drs_set(&g_drs, LE_DRS_FX_TYPE, (float)fx);
    CHECK(le_drum_sampler_oldest(&g_drs, 0) == UINT64_MAX);
    CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
    CHECK(le_drum_sampler_active(&g_drs) == 1 && le_drum_sampler_fading(&g_drs) == 0);
    le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(le_drum_sampler_note_on(&g_drs, 2, 50, 127, 0) == 0);
    CHECK(le_drum_sampler_note_on(&g_drs, 3, 67, 90, 0) == 0);
    CHECK(le_drum_sampler_active(&g_drs) == 1 && le_drum_sampler_fading(&g_drs) == 1);
    CHECK(!le_drum_sampler_held(&g_drs, 2) && le_drum_sampler_held(&g_drs, 3));
    CHECK(le_drum_sampler_oldest(&g_drs, 0) == 3);
    le_drum_sampler_render(&g_drs, l, r, FADE);
    CHECK(drift_peak(l, FADE) > 0.0f);
    le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(memcmp(l, al, sizeof(l)) == 0 && memcmp(r, ar, sizeof(r)) == 0);
    CHECK(le_drum_sampler_active(&g_drs) == 1 && le_drum_sampler_fading(&g_drs) == 0);
  }
  le_pad_samples_free(&g_drs.samples);
}

/* A gate note plays until its key is let go, the pedal or not; a trigger
 * note plays to its end. A gate note let go while it waited decays as soon
 * as it has risen. */
static void test_drum_sampler_gate(void) {
  printf("test_drum_sampler_gate\n");
  enum { N = 4000 };
  static float l[N], r[N];
  for (int32_t gate = 0; gate < 2; ++gate) {
    drs_reference(&g_drs, DRS_SR);
    drs_set(&g_drs, LE_DRS_FX_ON, 1.0f);
    drs_set(&g_drs, LE_DRS_FX_TYPE, 1.0f); /* the loop has no end of its own */
    drs_set(&g_drs, LE_DRS_LOOP_LENGTH, 0.05f);
    drs_set(&g_drs, LE_DRS_ENV_MODE, (float)gate);
    drs_set(&g_drs, LE_DRS_HOLD, 60.0f);
    drs_set(&g_drs, LE_DRS_DECAY, 0.01f);
    CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
    CHECK(le_drum_sampler_sustain(&g_drs, 1, 1) == 0);
    for (int32_t k = 0; k < 30; ++k) le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(drift_peak(l, N) > 0.3f && le_drum_sampler_held(&g_drs, 1));
    CHECK(le_drum_sampler_oldest(&g_drs, 1) == UINT64_MAX);
    le_drum_sampler_note_off(&g_drs, 2);
    CHECK(le_drum_sampler_held(&g_drs, 1));
    le_drum_sampler_release_matching(&g_drs, UINT32_MAX, 1);
    CHECK(!le_drum_sampler_held(&g_drs, 1));
    CHECK(le_drum_sampler_oldest(&g_drs, 1) == 1);
    le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(le_drum_sampler_active(&g_drs) == !gate);
    if (!gate) continue;
    CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
    le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(le_drum_sampler_note_on(&g_drs, 2, 60, 127, 0) == 0);
    le_drum_sampler_note_off(&g_drs, 2);
    le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(drift_peak(l + 60, 200) > 0.1f && le_drum_sampler_active(&g_drs) == 0);
  }
  le_pad_samples_free(&g_drs.samples);
}

/* Loop points set while the loop crosses back to its start are played from
 * the end of that crossfade on. */
static void test_drum_sampler_loop_moves(void) {
  float l, r;
  drs_reference(&g_drs, DRS_SR);
  drs_set(&g_drs, LE_DRS_FX_ON, 1.0f);
  drs_set(&g_drs, LE_DRS_FX_TYPE, 1.0f);
  drs_set(&g_drs, LE_DRS_LOOP_OFFSET, 0.0f);
  drs_set(&g_drs, LE_DRS_LOOP_LENGTH, 0.01f);
  drs_set(&g_drs, LE_DRS_ENV_MODE, 1.0f);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  const le_drs_voice* v = &g_drs.v;
  int32_t n = 0;
  while (!v->crossing && ++n < DRS_SR) le_drum_sampler_render(&g_drs, &l, &r, 1);
  CHECK(v->crossing);
  const double end = v->loop_end;
  drs_set(&g_drs, LE_DRS_LOOP_LENGTH, 0.02f);
  CHECK(v->loop_end == end); /* the crossfade that runs keeps its points */
  for (n = 0; v->crossing && n < DRS_SR; ++n) le_drum_sampler_render(&g_drs, &l, &r, 1);
  CHECK(!v->crossing && v->loop_end > 1.9 * end);
  le_pad_samples_free(&g_drs.samples);
}

/* What the shared voice budget and a choke ask of it. */
static void test_drum_sampler_cut(void) {
  printf("test_drum_sampler_cut\n");
  static float l[256], r[256];
  drs_reference(&g_drs, DRS_SR);
  uint64_t clock = 40;
  le_drum_sampler_share_clock(&g_drs, &clock);
  le_drum_sampler_set_voice_limit(&g_drs, 1);
  le_drum_sampler_set_tempo(&g_drs, 120.0f);
  le_drum_sampler_expression(&g_drs, 0, 0.5f);
  CHECK(le_drum_sampler_fade_oldest(&g_drs, 0) == 0);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  CHECK(le_drum_sampler_oldest(&g_drs, 0) == 41);
  le_drum_sampler_render(&g_drs, l, r, 64);
  CHECK(le_drum_sampler_fade_oldest(&g_drs, 1) == 0 && g_drs.stolen == 0);
  CHECK(le_drum_sampler_fade_oldest(&g_drs, 0) == 1 && g_drs.stolen == 1);
  CHECK(le_drum_sampler_active(&g_drs) == 0 && le_drum_sampler_fading(&g_drs) == 1);
  CHECK(le_drum_sampler_fade_oldest(&g_drs, 0) == 0);
  le_drum_sampler_render(&g_drs, l, r, 64);
  CHECK(l[10] != 0.0f && drift_peak(l + 48, 16) == 0.0f);
  CHECK(le_drum_sampler_fading(&g_drs) == 0);
  /* a note that waits goes with the one it waits for */
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  le_drum_sampler_render(&g_drs, l, r, 64);
  CHECK(le_drum_sampler_note_on(&g_drs, 2, 60, 127, 0) == 0);
  le_drum_sampler_cut(&g_drs);
  le_drum_sampler_render(&g_drs, l, r, 64);
  CHECK(drift_peak(l + 48, 16) == 0.0f && le_drum_sampler_active(&g_drs) == 0);
  le_pad_samples_free(&g_drs.samples);
}

/* No sample plays nothing; another one fades the note that plays the first,
 * and the next note plays it. */
static void test_drum_sampler_handover(void) {
  printf("test_drum_sampler_handover\n");
  static float l[256], r[256];
  le_pad_samples_free(&g_drs.samples);
  CHECK(le_drum_sampler_init(&g_drs, DRS_SR) == 0);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  CHECK(le_drum_sampler_active(&g_drs) == 0);
  drs_reference(&g_drs, DRS_SR);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  le_drum_sampler_render(&g_drs, l, r, 256);
  float level[64];
  for (int32_t i = 0; i < 64; ++i) level[i] = 0.25f;
  CHECK(drs_give(&g_drs, NULL, level, 64, 1, DRS_SR) == 0);
  le_drum_sampler_render(&g_drs, l, r, 256);
  CHECK(l[10] != 0.0f && drift_peak(l + 48, 208) == 0.0f);
  drs_set(&g_drs, LE_DRS_ATTACK, 0.0f);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  le_drum_sampler_render(&g_drs, l, r, 256);
  CHECK(l[8] > 0.2f && l[8] <= 0.25f && l[100] == 0.0f);
  /* a note that waits when the samples go is silent */
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 127, 0) == 0);
  le_drum_sampler_render(&g_drs, l, r, 8);
  CHECK(le_drum_sampler_note_on(&g_drs, 2, 60, 127, 0) == 0);
  CHECK(le_pad_samples_begin(&g_drs.samples) == 0);
  CHECK(le_pad_samples_commit(&g_drs.samples) == 0);
  le_drum_sampler_render(&g_drs, l, r, 256);
  CHECK(drift_peak(l + 48, 208) == 0.0f && le_drum_sampler_active(&g_drs) == 0);
  le_pad_samples_free(&g_drs.samples);
}

/* Settings moved while a note plays, each to the ends of its range and
 * between, with short and long samples: always finite, and it ends. */
static void test_drum_sampler_extremes(void) {
  printf("test_drum_sampler_extremes\n");
  enum { N = 512 };
  static float l[N], r[N];
  static const int32_t rates[] = {8000, 48000, 192000};
  static const int32_t lengths[] = {1, 2, 3, 700, IMP_FRAMES};
  uint32_t s = 1u;
  int finite = 1;
  imp_fixture();
  for (int32_t k = 0; k < 600; ++k) {
    le_pad_samples_free(&g_drs.samples);
    CHECK(le_drum_sampler_init(&g_drs, rates[k % 3]) == 0);
    CHECK(drs_give(&g_drs, NULL, g_imp_f, lengths[k % 5], 1 + k % 2, k % 7 == 0 ? 192000 : 44100) ==
          0);
    for (int32_t b = 0; b < 6; ++b) {
      float vals[LE_DRUM_SAMPLER_PARAMS];
      for (int32_t p = 0; p < LE_DRUM_SAMPLER_PARAMS; ++p) {
        const float lo = le_drum_sampler_clamp(p, -INFINITY), hi = le_drum_sampler_clamp(p, INFINITY);
        s = s * 1664525u + 1013904223u;
        const uint32_t pick = s >> 29;
        const float u = (float)((s >> 8) & 0xffffu) / 65535.0f;
        vals[p] = pick == 0 ? lo : pick == 1 ? hi : lo + (hi - lo) * u;
      }
      vals[LE_DRS_FX_ON] = 1.0f;
      if (b < 3) vals[LE_DRS_FX_TYPE] = (float)(k % 9);
      le_drum_sampler_set_values(&g_drs, vals);
      if (b % 2 == 0) {
        CHECK(le_drum_sampler_note_on(&g_drs, 1, (int32_t)(s >> 25), 1 + k % 127, 0) == 0);
      }
      le_drum_sampler_render(&g_drs, l, r, N);
      for (int32_t i = 0; i < N; ++i) finite &= isfinite(l[i]) && isfinite(r[i]);
    }
    le_drum_sampler_cut(&g_drs);
    le_drum_sampler_render(&g_drs, l, r, N);
    CHECK(le_drum_sampler_active(&g_drs) == 0 && le_drum_sampler_fading(&g_drs) == 0);
  }
  CHECK(finite);
  le_pad_samples_free(&g_drs.samples);
}

static void test_drum_sampler_arguments(void) {
  printf("test_drum_sampler_arguments\n");
  float l[4] = {1, 1, 1, 1}, r[4] = {1, 1, 1, 1};
  CHECK(le_drum_sampler_init(NULL, DRS_SR) == -1 && le_drum_sampler_init(&g_drs, 0) == -1);
  drs_reference(&g_drs, DRS_SR);
  CHECK(le_drum_sampler_note_on(NULL, 1, 60, 100, 0) == -1);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, -1, 100, 0) == -1);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 128, 100, 0) == -1);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 0, 0) == -1);
  CHECK(le_drum_sampler_note_on(&g_drs, 1, 60, 128, 0) == -1);
  le_drum_sampler_render(&g_drs, l, r, 0);
  CHECK(l[0] == 1.0f);
  le_drum_sampler_render(&g_drs, l, r, 4);
  CHECK(l[0] == 0.0f && r[3] == 0.0f);
  CHECK(le_drum_sampler_sustain(NULL, 1, 1) == -1);
  CHECK(le_drum_sampler_clamp(LE_DRS_VOLUME, 99.0f) == 36.0f);
  CHECK(le_drum_sampler_clamp(LE_DRS_FX_TYPE, 2.6f) == 3.0f);
  CHECK(le_drum_sampler_clamp(LE_DRS_DECAY, NAN) == 1.0f);
  CHECK(le_drum_sampler_clamp(LE_DRUM_SAMPLER_PARAMS, 1.0f) == 0.0f);
  CHECK(le_drum_sampler_default(LE_DRS_FILTER_FREQ) == 22000.0f);
  le_pad_samples_free(&g_drs.samples);
}

/* An engine slot plays what the module plays offline, in any block size,
 * beside the drum pads' own samples; only a device with pads takes them. */
static void test_engine_drum_sampler_slot_matches_offline(void) {
  printf("test_engine_drum_sampler_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  const double z[LE_PAD_SAMPLE_SETTINGS] = {0};
  imp_fixture();
  le_pad_samples_free(&g_drs.samples);
  CHECK(le_drum_sampler_init(&g_drs, INS_SR) == 0);
  CHECK(drs_give(&g_drs, g_imp_i, NULL, IMP_FRAMES, 2, 44100) == 0);
  CHECK(le_drum_sampler_note_on(&g_drs, ins_origin(1), 67, 100, 0) == 0);
  le_drum_sampler_render(&g_drs, ref_l, ref_r, N);
  CHECK(drift_peak(ref_l, N) > 0.01f);
  static const int32_t blocks[] = {48, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    const int32_t id = LE_INST_DEVICE_DRUM_SAMPLER;
    CHECK(le_engine_begin_pad_samples(e, id, 0, -1) == LE_OK);
    CHECK(le_engine_add_pad_sample(e, id, 0, -1, z, g_imp_i, NULL, IMP_FRAMES, 2, 44100, NULL,
                                   0) == LE_OK);
    CHECK(le_engine_commit_pad_samples(e, id, 0, -1) == LE_OK);
    CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_IMPULSE, 0, -1) == LE_OK);
    CHECK(le_engine_commit_pad_samples(e, LE_INST_DEVICE_IMPULSE, 0, -1) == LE_OK);
    CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_SAMPLER, 0, -1) == LE_ERR_INVALID);
    CHECK(le_engine_begin_pad_samples(e, id + 1, 0, -1) == LE_ERR_INVALID);
    CHECK(le_engine_set_instrument_device(e, 0, id, NULL) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 67, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_engine_destroy(e);
  }
  le_pad_samples_free(&g_drs.samples);
}

/* Hands the slot's `device` its samples, or none, as the app does. */
static void drs_hand(le_engine* e, int32_t device, int some) {
  if (device == LE_INST_DEVICE_SAMPLER) {
    float z[LE_SAMPLER_ZONE_SETTINGS];
    smp_zone(z, SMP_FRAMES, 60);
    CHECK(le_engine_begin_instrument_samples(e, 0, -1) == LE_OK);
    if (some) {
      CHECK(le_engine_add_instrument_sample(e, 0, -1, z, g_smp_i, NULL, SMP_FRAMES, 2, 44100,
                                            NULL, 0, NULL) == LE_OK);
    }
    CHECK(le_engine_commit_instrument_samples(e, 0, -1) == LE_OK);
    return;
  }
  const double z[LE_PAD_SAMPLE_SETTINGS] = {0.0, 0.0, (double)IMP_FRAMES};
  CHECK(le_engine_begin_pad_samples(e, device, 0, -1) == LE_OK);
  if (some) {
    CHECK(le_engine_add_pad_sample(e, device, 0, -1, z, g_imp_i, NULL, IMP_FRAMES, 2, 44100,
                                   NULL, 0) == LE_OK);
  }
  CHECK(le_engine_commit_pad_samples(e, device, 0, -1) == LE_OK);
}

/* How many sets the slot's `device` holds, and the samples of the live one. */
static int32_t drs_sets(le_engine* e, int32_t device, int32_t* samples) {
  void* d = le_instruments_device(e, device, 0);
  if (device == LE_INST_DEVICE_SAMPLER) {
    const le_sampler* s = (const le_sampler*)d;
    *samples = s->live != NULL ? s->live->count : 0;
    return (s->live != NULL) + (s->old != NULL) + (s->building != NULL) +
           (atomic_load(&s->pending) != NULL) + (atomic_load(&s->retired) != NULL);
  }
  const le_pad_samples* s = le_inst_device_pads(device, d);
  *samples = s->live != NULL ? s->live->count : 0;
  return (s->live != NULL) + (s->old != NULL) + (s->building != NULL) +
         (atomic_load(&s->pending) != NULL) + (atomic_load(&s->retired) != NULL);
}

/* A replaced set is gone at the poll after it fades, and the samples are gone
 * once the slot plays another instrument, or none (SEG-333). */
static void test_samples_are_let_go(void) {
  printf("test_samples_are_let_go\n");
  static const int32_t devices[] = {LE_INST_DEVICE_SAMPLER, LE_INST_DEVICE_IMPULSE,
                                    LE_INST_DEVICE_DRUM_SAMPLER};
  static const int32_t next[] = {LE_INST_DEVICE_DRIFT, LE_INST_DEVICE_NONE};
  smp_fixture();
  imp_fixture();
  for (int i = 0; i < 3; ++i) {
    for (int n = 0; n < 2; ++n) {
      const int32_t device = devices[i];
      const le_inst_device* dv = le_inst_device_find(device);
      le_engine* e = ins_engine(INS_SR);
      le_snapshot snap;
      int32_t samples = 0;
      drs_hand(e, device, 1);
      CHECK(le_engine_set_instrument_device(e, 0, device, NULL) == LE_OK);
      CHECK(le_engine_instrument_note_on(e, 0, 1, 60, 100) == LE_OK);
      drift_run(e, 1024, 64, 0, NULL, NULL);
      CHECK(dv->active(le_instruments_device(e, device, 0)) > 0);
      CHECK(drs_sets(e, device, &samples) == 1 && samples == 1);

      drs_hand(e, device, 1);
      drift_run(e, INS_SR / 10, 64, 0, NULL, NULL); /* the old voices fade */
      le_engine_get_snapshot(e, &snap);
      CHECK(drs_sets(e, device, &samples) == 1 && samples == 1);

      CHECK(le_engine_instrument_note_on(e, 0, 2, 60, 100) == LE_OK);
      drift_run(e, 1024, 64, 0, NULL, NULL);
      drs_hand(e, device, 0);
      CHECK((next[n] == LE_INST_DEVICE_NONE
                 ? le_engine_set_instrument(e, 0, -1, NULL)
                 : le_engine_set_instrument_device(e, 0, next[n], NULL)) == LE_OK);
      drift_run(e, INS_SR / 10, 64, 0, NULL, NULL);
      le_engine_get_snapshot(e, &snap);
      CHECK(drs_sets(e, device, &samples) == 1 && samples == 0);

      /* Handed over while the slot plays another, they still sound in time. */
      drs_hand(e, device, 1);
      drift_run(e, 128, 64, 0, NULL, NULL);
      CHECK(le_engine_set_instrument_device(e, 0, device, NULL) == LE_OK);
      CHECK(le_engine_instrument_note_on(e, 0, 3, 60, 100) == LE_OK);
      drift_run(e, 1024, 64, 0, NULL, NULL);
      CHECK(dv->active(le_instruments_device(e, device, 0)) > 0);
      le_engine_destroy(e);
    }
  }
}

static void run_drum_sampler_tests(void) {
  test_samples_are_let_go();
  test_drum_sampler_values();
  test_drum_sampler_samples();
  test_drum_sampler_one_voice();
  test_drum_sampler_gate();
  test_drum_sampler_loop_moves();
  test_drum_sampler_cut();
  test_drum_sampler_handover();
  test_drum_sampler_extremes();
  test_drum_sampler_arguments();
  test_engine_drum_sampler_slot_matches_offline();
}
