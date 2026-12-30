/* SEG-109: the effects after an instrument (instrument_fx.c): the strip
 * driven directly, then a slot of the engine playing through one. Included
 * from test_engine_core.c after test_engine_impulse.h (ins_*, drift_*). */

#include "instrument_fx.h"
#include "instrument_fx_convolver.h"
#include "rt_alloc.h"

enum { IFX_N = 2048 };
static float g_ifx_l[IFX_N], g_ifx_r[IFX_N];

/* A block of ones on the left and halves on the right through the slot. */
static void ifx_ones(le_fx_slot* s, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    g_ifx_l[i] = 1.0f;
    g_ifx_r[i] = 0.5f;
  }
  le_fx_slot_process(s, g_ifx_l, g_ifx_r, n, &(le_inst_beat){0});
}

static void test_instrument_fx_strip(void) {
  printf("test_instrument_fx_strip\n");
  static le_fx_slot s;
  const int32_t two[] = {LE_INST_FX_MIXER, LE_INST_FX_MIXER};
  const float v[] = {1.0f, 0.5f, 0.0f, 1.0f, 0.5f, -1.0f};
  /* no strip: nothing to run, and the bus is left alone */
  CHECK(!le_fx_slot_live(&s));
  ifx_ones(&s, 64);
  CHECK(g_ifx_l[0] == 1.0f && g_ifx_r[63] == 0.5f);
  /* in series: 0.5 centred, then 0.5 hard left, reached in 5 ms */
  CHECK(le_fx_slot_set(&s, 48000, two, 2, v, NULL) == LE_OK);
  CHECK(le_fx_slot_live(&s));
  ifx_ones(&s, IFX_N);
  CHECK(g_ifx_l[0] > 0.99f && g_ifx_l[0] < 1.0f);
  CHECK(fabsf(g_ifx_l[240] - 0.25f * 1.41421356f) < 1e-6f);
  CHECK(fabsf(g_ifx_l[IFX_N - 1] - 0.25f * 1.41421356f) < 1e-6f);
  CHECK(fabsf(g_ifx_r[IFX_N - 1]) < 1e-6f);
  /* a centred mixer leaves the balance and level as they are */
  CHECK(le_fx_slot_set(&s, 48000, two, 1, NULL, NULL) == LE_OK);
  ifx_ones(&s, IFX_N);
  float step = fabsf(g_ifx_l[0] - 0.25f * 1.41421356f);
  for (int i = 1; i < IFX_N; ++i) step = fmaxf(step, fabsf(g_ifx_l[i] - g_ifx_l[i - 1]));
  CHECK(step < 0.003f); /* from the strip before without a jump */
  CHECK(g_ifx_l[240] == 1.0f && g_ifx_r[240] == 0.5f);
  /* values are clamped, and glide */
  const float loud[] = {1.0f, 9.0f, 0.0f};
  CHECK(le_fx_slot_set_params(&s, 0, LE_INST_FX_MIXER, loud) == LE_OK);
  ifx_ones(&s, IFX_N);
  CHECK(g_ifx_l[0] > 1.0f && g_ifx_l[0] < 1.05f);
  for (int b = 0; b < 4; ++b) ifx_ones(&s, IFX_N);
  CHECK(fabsf(g_ifx_l[IFX_N - 1] - 2.0f) < 1e-5f);
  /* switched off, it fades to what came in, then costs nothing */
  const float off[] = {0.0f, 2.0f, 0.0f};
  CHECK(le_fx_slot_set_params(&s, 0, LE_INST_FX_MIXER, off) == LE_OK);
  ifx_ones(&s, IFX_N);
  CHECK(g_ifx_l[0] > 1.98f && g_ifx_l[120] < 1.6f && g_ifx_l[120] > 1.4f);
  CHECK(g_ifx_l[241] == 1.0f && g_ifx_l[IFX_N - 1] == 1.0f);
  /* and on again */
  CHECK(le_fx_slot_set_params(&s, 0, LE_INST_FX_MIXER, loud) == LE_OK);
  ifx_ones(&s, IFX_N);
  CHECK(g_ifx_l[0] < 1.02f && fabsf(g_ifx_l[IFX_N - 1] - 2.0f) < 1e-5f);
  le_fx_slot_clear(&s);
  CHECK(!le_fx_slot_live(&s));
}

/* Strips handed over faster than blocks come: the last wins, and none is
 * lost or freed twice (the address sanitizer's run checks both). */
static void test_instrument_fx_handover(void) {
  printf("test_instrument_fx_handover\n");
  static le_fx_slot s;
  const int32_t one[] = {LE_INST_FX_MIXER};
  for (int i = 0; i < 50; ++i) {
    const float v[] = {1.0f, (float)(i % 5) * 0.25f, 0.0f};
    CHECK(le_fx_slot_set(&s, 48000, one, 1, v, NULL) == LE_OK);
    if (i % 3 == 0) ifx_ones(&s, 32);
    if (i % 7 == 0) ifx_ones(&s, IFX_N);
  }
  ifx_ones(&s, IFX_N); /* the fade before the last hand-over ends */
  ifx_ones(&s, IFX_N); /* and the last strip is taken */
  ifx_ones(&s, 1);
  CHECK(g_ifx_l[0] == 1.0f); /* 49 % 5 = 4: a gain of 1 */
  CHECK(le_fx_slot_set(&s, 48000, NULL, 0, NULL, NULL) == LE_OK);
  ifx_ones(&s, IFX_N);
  CHECK(g_ifx_l[240] == 1.0f && !le_fx_slot_live(&s));
  le_fx_slot_clear(&s);
}

static void test_instrument_fx_arguments(void) {
  printf("test_instrument_fx_arguments\n");
  float v[LE_IFX_MIXER_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_MIXER, v, LE_IFX_MIXER_PARAMS) == LE_OK);
  CHECK(v[0] == 1.0f && v[1] == 1.0f && v[2] == 0.0f);
  CHECK(le_inst_fx_defaults(LE_INST_FX_MIXER, v, 1) == LE_ERR_INVALID);
  CHECK(le_inst_fx_defaults(LE_INST_FX_MIXER, NULL, LE_IFX_MIXER_PARAMS) == LE_ERR_INVALID);
  CHECK(le_inst_fx_defaults(999, v, LE_IFX_MIXER_PARAMS) == LE_ERR_INVALID);
  const int32_t good[] = {LE_INST_FX_MIXER}, bad[] = {999};
  const float nan_v[] = {1.0f, NAN, 0.0f};
  le_engine* e = le_engine_create();
  CHECK(le_engine_set_instrument_effects(e, 0, good, 1, NULL, NULL) == LE_ERR_NOT_RUNNING);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 0, LE_INST_FX_MIXER, v) == LE_ERR_NOT_RUNNING);
  le_engine_destroy(e);
  e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_effects(NULL, 0, good, 1, NULL, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, LE_MAX_INSTRUMENTS, good, 1, NULL, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, 0, good, -1, NULL, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, 0, good, LE_INST_FX_MAX + 1, NULL, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, 0, NULL, 1, NULL, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, 0, bad, 1, NULL, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, 0, good, 1, nan_v, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 0, LE_INST_FX_MIXER, v) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effects(e, 0, good, 1, NULL, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_effect_params(NULL, 0, 0, LE_INST_FX_MIXER, v) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, -1, 0, LE_INST_FX_MIXER, v) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 1, LE_INST_FX_MIXER, v) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 0, LE_INST_FX_MIXER, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 0, LE_INST_FX_MIXER, nan_v) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 0, LE_INST_FX_REVERB, v) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_effect_params(e, 0, 0, LE_INST_FX_MIXER, v) == LE_OK);
  /* the strip last set, never taken, is freed with the engine */
  le_engine_destroy(e);
}

/* A slot plays the same through its effects at any block size, only the
 * slot given them, and without them again after a reconfigure. */
static void test_engine_instrument_fx(void) {
  printf("test_engine_instrument_fx\n");
  enum { N = 4800 };
  static float dry_l[N], dry_r[N], l[N], r[N];
  const int32_t fx[] = {LE_INST_FX_MIXER};
  const float half[] = {1.0f, 0.5f, 0.0f};
  static const int32_t blocks[] = {64, 48, 1, 127, 512};
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
  drift_run(e, N, 64, 0, dry_l, dry_r);
  CHECK(drift_peak(dry_l, N) > 0.01f);
  le_engine_destroy(e);
  for (int b = 0; b < 5; ++b) {
    e = ins_engine(INS_SR);
    CHECK(le_engine_set_instrument_effects(e, b == 4 ? 1 : 0, fx, 1, half, NULL) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    const float g = b == 4 ? 1.0f : 0.5f;
    int same = 1;
    /* past the 5 ms the effects come in over */
    for (int32_t i = 240; i < N; ++i) same &= l[i] == dry_l[i] * g && r[i] == dry_r[i] * g;
    CHECK(same);
    le_engine_destroy(e);
  }
}

/* ---- each effect on its own ---- */

enum { IFX_LONG = 48000 };
static float g_ifx_in[2][IFX_LONG], g_ifx_out[2][IFX_LONG], g_ifx_ref[2][IFX_LONG];

/* A burst of noise for a tenth of `n`, the sides unlike, then silence. */
static void ifx_burst(int32_t n) {
  uint32_t seed = 22222;
  for (int32_t i = 0; i < n; ++i) {
    for (int c = 0; c < 2; ++c) {
      seed = seed * 1664525u + 1013904223u;
      g_ifx_in[c][i] = i < n / 10 ? (float)(int32_t)seed * 2.0e-10f : 0.0f;
    }
  }
}

/* The burst through `fx` with `v`; at half way `then`, unless NULL. */
static void ifx_run(int32_t fx, const float* v, const float* then, int32_t rate, int32_t n,
                    int32_t block, float bpm, float out[2][IFX_LONG]) {
  static le_fx_slot s;
  memcpy(out[0], g_ifx_in[0], sizeof(float) * (size_t)n);
  memcpy(out[1], g_ifx_in[1], sizeof(float) * (size_t)n);
  CHECK(le_fx_slot_set(&s, rate, &fx, 1, v, NULL) == LE_OK);
  static float quiet[2][1024];
  memset(quiet, 0, sizeof(quiet));
  le_inst_beat beat = {
      .bpm = bpm, .frame = (bpm > 0.0f ? bpm : 120.0) / 60.0 / rate, .bar = 4.0, .at = 4.0,
      .running = bpm > 0.0f};
  le_fx_slot_process(&s, quiet[0], quiet[1], rate / 200, &beat); /* its fade in */
  for (int32_t at = 0; at < n;) {
    const int32_t stop = at < n / 2 ? n / 2 : n;
    const int32_t m = stop - at < block ? stop - at : block;
    if (at == n / 2 && then != NULL) CHECK(le_fx_slot_set_params(&s, 0, fx, then) == LE_OK);
    beat.at = 4.0 + (rate / 200 + at) * beat.frame;
    le_fx_slot_process(&s, out[0] + at, out[1] + at, m, &beat);
    at += m;
  }
  le_fx_slot_clear(&s);
}

static double ifx_energy(float x[2][IFX_LONG], int32_t from, int32_t to) {
  double e = 0.0;
  for (int32_t i = from; i < to; ++i) e += (double)x[0][i] * x[0][i] + (double)x[1][i] * x[1][i];
  return e;
}

/* The loudest sample, or infinity for one that is no number. */
static float ifx_peak(float x[2][IFX_LONG], int32_t n) {
  float peak = 0.0f;
  for (int32_t i = 0; i < n; ++i) {
    for (int c = 0; c < 2; ++c) {
      if (!isfinite(x[c][i])) return INFINITY;
      if (fabsf(x[c][i]) > peak) peak = fabsf(x[c][i]);
    }
  }
  return peak;
}

/* How much source `s` moves target `t` of Roar. */
#define ROA_MOVE(t, s) (LE_IFX_ROA_MATRIX + 4 * (t) + (s))

static const int32_t kIfxAll[] = {LE_INST_FX_MIXER, LE_INST_FX_SATURATOR, LE_INST_FX_DELAY,
                                  LE_INST_FX_REVERB, LE_INST_FX_CHANNEL_EQ, LE_INST_FX_CHORUS,
                                  LE_INST_FX_PHASER, LE_INST_FX_LIMITER, LE_INST_FX_EQ_EIGHT,
                                  LE_INST_FX_UTILITY, LE_INST_FX_COMPRESSOR, LE_INST_FX_DRUM_BUSS,
                                  LE_INST_FX_ECHO, LE_INST_FX_REDUX, LE_INST_FX_GLUE,
                                  LE_INST_FX_EQ_THREE, LE_INST_FX_HYBRID, LE_INST_FX_OVERDRIVE,
                                  LE_INST_FX_PEDAL, LE_INST_FX_OLD_CHORUS, LE_INST_FX_AUTO_PAN,
                                  LE_INST_FX_SHIFTER, LE_INST_FX_AUTO_FILTER,
                                  LE_INST_FX_OLD_AUTO_FILTER, LE_INST_FX_MULTIBAND,
                                  LE_INST_FX_GRAIN_DELAY, LE_INST_FX_EROSION, LE_INST_FX_TUBE,
                                  LE_INST_FX_VINYL, LE_INST_FX_GATE, LE_INST_FX_OLD_FLANGER,
                                  LE_INST_FX_OLD_PHASER, LE_INST_FX_OLD_REDUX,
                                  LE_INST_FX_FILTER_DELAY, LE_INST_FX_ROAR,
                                  LE_INST_FX_SPECTRAL_TIME, LE_INST_FX_VOCODER,
                                  LE_INST_FX_RESONATORS, LE_INST_FX_CORPUS,
                                  LE_INST_FX_BEAT_REPEAT, LE_INST_FX_SPECTRAL_RESONATOR};
enum { IFX_ALL = sizeof(kIfxAll) / sizeof(kIfxAll[0]) };

/* Every parameter at both its limits, reached from the default and back:
 * the sound stays finite and bounded, at the lowest and highest rates. */
static void test_instrument_fx_limits(void) {
  printf("test_instrument_fx_limits\n");
  enum { N = 6000 };
  ifx_burst(N);
  for (int k = 0; k < IFX_ALL; ++k) {
    const le_inst_fx* fx = le_inst_fx_find(kIfxAll[k]);
    CHECK(fx != NULL && fx->params <= LE_INST_FX_MAX_PARAMS);
    float def[LE_INST_FX_MAX_PARAMS], v[LE_INST_FX_MAX_PARAMS];
    CHECK(le_inst_fx_defaults(kIfxAll[k], def, fx->params) == LE_OK);
    CHECK(def[0] == 1.0f);
    for (int32_t p = 0; p < fx->params; ++p) {
      CHECK(fx->clamp(p, def[p]) == def[p]);
      const float lo = fx->clamp(p, -1.0e9f), hi = fx->clamp(p, 1.0e9f);
      CHECK(lo < hi && fx->clamp(p, lo) == lo && fx->clamp(p, hi) == hi);
      for (int side = 0; side < 2; ++side) {
        memcpy(v, def, sizeof(v));
        v[p] = side == 0 ? lo : hi;
        const int32_t rate = (p + side) % 2 == 0 ? 44100 : 96000;
        ifx_run(kIfxAll[k], v, def, rate, N, 256, 120.0f, g_ifx_out);
        const float there = ifx_peak(g_ifx_out, N);
        ifx_run(kIfxAll[k], def, v, rate, N, 256, 120.0f, g_ifx_out);
        const float back = ifx_peak(g_ifx_out, N);
        if (!(there < 40.0f && back < 40.0f)) {
          printf("  effect %d parameter %d at %g: %g, %g\n", kIfxAll[k], p, v[p], there, back);
        }
        CHECK(there < 40.0f && back < 40.0f);
      }
    }
  }
}

/* A change on the way included, the result does not depend on how the host
 * cuts the time into blocks. */
static void test_instrument_fx_blocks(void) {
  printf("test_instrument_fx_blocks\n");
  enum { N = 9600 };
  ifx_burst(N);
  static const int32_t blocks[] = {1, 48, 333, 4096};
  for (int k = 0; k < IFX_ALL; ++k) {
    const le_inst_fx* fx = le_inst_fx_find(kIfxAll[k]);
    float v[LE_INST_FX_MAX_PARAMS], then[LE_INST_FX_MAX_PARAMS];
    CHECK(le_inst_fx_defaults(kIfxAll[k], v, fx->params) == LE_OK);
    memcpy(then, v, sizeof(then));
    switch (kIfxAll[k]) {
      case LE_INST_FX_MIXER:
        then[LE_IFX_MIXER_VOLUME] = 0.25f;
        break;
      case LE_INST_FX_SATURATOR:
        v[LE_IFX_SAT_COLOR_ON] = then[LE_IFX_SAT_COLOR_ON] = 1.0f;
        then[LE_IFX_SAT_PRE_DRIVE] = 20.0f;
        then[LE_IFX_SAT_COLOR_FREQ] = 300.0f;
        break;
      case LE_INST_FX_DELAY:
        v[LE_IFX_DELAY_SYNC_L] = then[LE_IFX_DELAY_SYNC_L] = 0.0f;
        v[LE_IFX_DELAY_TIME_L] = 0.02f;
        then[LE_IFX_DELAY_TIME_L] = 0.03f;
        v[LE_IFX_DELAY_MOD_TIME] = then[LE_IFX_DELAY_MOD_TIME] = 0.5f;
        then[LE_IFX_DELAY_FEEDBACK] = 0.9f;
        break;
      case LE_INST_FX_CHANNEL_EQ:
        v[LE_IFX_CEQ_LOW_CUT] = then[LE_IFX_CEQ_LOW_CUT] = 1.0f;
        then[LE_IFX_CEQ_HIGH] = 0.2f;
        then[LE_IFX_CEQ_MID_FREQ] = 400.0f;
        break;
      case LE_INST_FX_CHORUS:
        v[LE_IFX_CHO_FEEDBACK] = then[LE_IFX_CHO_FEEDBACK] = 0.8f;
        then[LE_IFX_CHO_AMOUNT] = 1.0f;
        then[LE_IFX_CHO_MODE] = 1.0f;
        break;
      case LE_INST_FX_PHASER:
        v[LE_IFX_PHA_SYNC] = then[LE_IFX_PHA_SYNC] = 0.0f;
        v[LE_IFX_PHA_RATE] = 5.0f;
        v[LE_IFX_PHA_FEEDBACK] = then[LE_IFX_PHA_FEEDBACK] = 0.8f;
        then[LE_IFX_PHA_RATE] = 9.0f;
        then[LE_IFX_PHA_WAVE] = 8.0f;
        then[LE_IFX_PHA_MODE] = 1.0f;
        break;
      case LE_INST_FX_LIMITER:
        v[LE_IFX_LIM_GAIN] = 18.0f;
        v[LE_IFX_LIM_ROUTING] = 1.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_LIM_GAIN] = 24.0f;
        then[LE_IFX_LIM_MODE] = 2.0f;
        then[LE_IFX_LIM_LOOKAHEAD] = 1.0f;
        break;
      case LE_INST_FX_EQ_EIGHT:
        v[LE_IFX_EQ8_OVERSAMPLE] = then[LE_IFX_EQ8_OVERSAMPLE] = 1.0f;
        v[LE_IFX_EQ8_CHANNELS] = then[LE_IFX_EQ8_CHANNELS] = 2.0f;
        for (int b = 0; b < 16; ++b) {
          const int at = LE_IFX_EQ8_BANDS + b * LE_IFX_EQ8_BAND_PARAMS;
          v[at + LE_IFX_EQ8_BAND_ON] = then[at + LE_IFX_EQ8_BAND_ON] = 1.0f;
          then[at + LE_IFX_EQ8_BAND_GAIN] = 6.0f;
          then[at + LE_IFX_EQ8_BAND_FREQ] = 900.0f;
        }
        break;
      case LE_INST_FX_UTILITY:
        v[LE_IFX_UTL_BASS_MONO] = then[LE_IFX_UTL_BASS_MONO] = 1.0f;
        v[LE_IFX_UTL_DC] = then[LE_IFX_UTL_DC] = 1.0f;
        then[LE_IFX_UTL_WIDTH] = 3.0f;
        then[LE_IFX_UTL_BASS_FREQ] = 400.0f;
        then[LE_IFX_UTL_BALANCE] = -0.5f;
        break;
      case LE_INST_FX_COMPRESSOR:
        v[LE_IFX_CMP_EQ_ON] = v[LE_IFX_CMP_LOOKAHEAD] = 1.0f;
        v[LE_IFX_CMP_THRESHOLD] = 0.1f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_CMP_THRESHOLD] = 0.02f;
        then[LE_IFX_CMP_MODEL] = 1.0f;
        then[LE_IFX_CMP_LOOKAHEAD] = 2.0f;
        break;
      case LE_INST_FX_DRUM_BUSS:
        v[LE_IFX_DB_COMPRESS] = then[LE_IFX_DB_COMPRESS] = 1.0f;
        v[LE_IFX_DB_BOOM] = then[LE_IFX_DB_BOOM] = 0.7f;
        then[LE_IFX_DB_TYPE] = 2.0f;
        then[LE_IFX_DB_BOOM_FREQ] = 80.0f;
        then[LE_IFX_DB_TRANSIENTS] = -0.6f;
        break;
      case LE_INST_FX_ECHO:
        v[LE_IFX_ECHO_SYNC_L] = v[LE_IFX_ECHO_REPITCH] = 0.0f;
        v[LE_IFX_ECHO_TIME_L] = 0.02f;
        v[LE_IFX_ECHO_MOD_TIME] = v[LE_IFX_ECHO_MOD_FILTER] = 0.5f;
        v[LE_IFX_ECHO_MOD_WAVE] = 5.0f;
        v[LE_IFX_ECHO_NOISE_ON] = v[LE_IFX_ECHO_WOBBLE_ON] = 1.0f;
        v[LE_IFX_ECHO_NOISE] = v[LE_IFX_ECHO_WOBBLE] = 0.5f;
        v[LE_IFX_ECHO_REVERB] = 0.4f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_ECHO_TIME_L] = 0.03f;
        then[LE_IFX_ECHO_LOW_PASS] = 900.0f;
        then[LE_IFX_ECHO_REVERB_PLACE] = 2.0f;
        then[LE_IFX_ECHO_REPITCH] = 1.0f;
        break;
      case LE_INST_FX_REDUX:
        v[LE_IFX_RDX_RATE] = 9000.0f;
        v[LE_IFX_RDX_JITTER] = 0.3f;
        v[LE_IFX_RDX_BITS] = 5.0f;
        v[LE_IFX_RDX_PRE] = v[LE_IFX_RDX_POST] = 1.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_RDX_RATE] = 3000.0f;
        then[LE_IFX_RDX_SHAPE] = 0.6f;
        then[LE_IFX_RDX_DRY_WET] = 0.5f;
        break;
      case LE_INST_FX_GLUE:
        v[LE_IFX_GLU_OVERSAMPLE] = v[LE_IFX_GLU_EQ_ON] = 1.0f;
        v[LE_IFX_GLU_THRESHOLD] = -20.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_GLU_THRESHOLD] = -35.0f;
        then[LE_IFX_GLU_MAKEUP] = 12.0f;
        then[LE_IFX_GLU_CLIP] = 1.0f;
        then[LE_IFX_GLU_RELEASE] = 6.0f;
        break;
      case LE_INST_FX_EQ_THREE:
        then[LE_IFX_EQ3_LOW] = 0.3f;
        then[LE_IFX_EQ3_MID_ON] = 0.0f;
        then[LE_IFX_EQ3_FREQ_HIGH] = 6000.0f;
        break;
      case LE_INST_FX_HYBRID:
        v[LE_IFX_HYBRID_ROUTING] = 2.0f;
        v[LE_IFX_HYBRID_VINTAGE] = 2.0f;
        v[LE_IFX_HYBRID_PEAK1_GAIN] = 2.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_HYBRID_PRE_DELAY] = 0.05f;
        then[LE_IFX_HYBRID_SIZE] = 0.8f;
        then[LE_IFX_HYBRID_LOW_FREQUENCY] = 300.0f;
        then[LE_IFX_HYBRID_DRY_WET] = 0.8f;
        break;
      case LE_INST_FX_OVERDRIVE:
        then[LE_IFX_OVD_FREQUENCY] = 400.0f;
        then[LE_IFX_OVD_DRIVE] = 90.0f;
        then[LE_IFX_OVD_TONE] = 20.0f;
        break;
      case LE_INST_FX_PEDAL:
        v[LE_IFX_PED_TYPE] = 2.0f;
        v[LE_IFX_PED_OVERSAMPLE] = 1.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_PED_GAIN] = 0.8f;
        then[LE_IFX_PED_BASS] = 0.5f;
        then[LE_IFX_PED_SUB] = 1.0f;
        break;
      case LE_INST_FX_OLD_CHORUS:
        v[LE_IFX_OCH_FEEDBACK] = 0.6f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_OCH_DELAY_1] = 9.0f;
        then[LE_IFX_OCH_HIGH_PASS] = 200.0f;
        then[LE_IFX_OCH_AMOUNT] = 4.0f;
        break;
      case LE_INST_FX_AUTO_PAN:
        v[LE_IFX_APN_AMOUNT] = 1.0f;
        v[LE_IFX_APN_RATE] = 5.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_APN_SHAPE] = 0.7f;
        then[LE_IFX_APN_RATE] = 11.0f;
        break;
      case LE_INST_FX_SHIFTER:
        v[LE_IFX_SHF_DELAY_ON] = 1.0f;
        v[LE_IFX_SHF_DELAY_SYNC] = 0.0f;
        v[LE_IFX_SHF_DELAY_TIME] = 0.02f;
        v[LE_IFX_SHF_FEEDBACK] = 0.7f;
        v[LE_IFX_SHF_LFO_PITCH] = 3.0f;
        v[LE_IFX_SHF_LFO_WAVE] = 8.0f;
        v[LE_IFX_SHF_LFO_RATE] = 20.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_SHF_MODE] = 1.0f;
        then[LE_IFX_SHF_SHIFT_COARSE] = 300.0f;
        then[LE_IFX_SHF_LFO_HZ] = 200.0f;
        then[LE_IFX_SHF_TONE] = 3000.0f;
        break;
      case LE_INST_FX_AUTO_FILTER:
        v[LE_IFX_AFL_CIRCUIT] = 1.0f;
        v[LE_IFX_AFL_DRIVE] = v[LE_IFX_AFL_LFO_AMOUNT] = 0.3f;
        v[LE_IFX_AFL_FREQUENCY] = 800.0f;
        v[LE_IFX_AFL_LFO_WAVE] = 6.0f;
        v[LE_IFX_AFL_LFO_HZ] = 20.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_AFL_FREQUENCY] = 2000.0f;
        then[LE_IFX_AFL_ENV_AMOUNT] = 0.4f;
        then[LE_IFX_AFL_TYPE] = 6.0f;
        break;
      case LE_INST_FX_OLD_AUTO_FILTER:
        v[LE_IFX_OAF_CIRCUIT] = 2.0f;
        v[LE_IFX_OAF_CUTOFF] = 70.0f;
        v[LE_IFX_OAF_LFO_AMOUNT] = 12.0f;
        v[LE_IFX_OAF_LFO_RATE] = 9.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_OAF_CUTOFF] = 90.0f;
        then[LE_IFX_OAF_RESONANCE] = 0.8f;
        then[LE_IFX_OAF_CIRCUIT] = 4.0f;
        break;
      case LE_INST_FX_EROSION:
        v[LE_IFX_ERO_AMOUNT] = 100.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_ERO_FREQUENCY] = 900.0f;
        then[LE_IFX_ERO_MODE] = 2.0f;
        break;
      case LE_INST_FX_TUBE:
        v[LE_IFX_TUB_OVERSAMPLE] = 1.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_TUB_DRIVE] = 12.0f;
        then[LE_IFX_TUB_ENVELOPE] = 2.0f;
        then[LE_IFX_TUB_TONE] = -0.7f;
        then[LE_IFX_TUB_TYPE] = 2.0f;
        break;
      case LE_INST_FX_VINYL:
        v[LE_IFX_VNL_PINCH] = v[LE_IFX_VNL_TRACE] = v[LE_IFX_VNL_CRACKLE] = 0.5f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_VNL_TRACE_FREQUENCY] = 3000.0f;
        then[LE_IFX_VNL_HARD] = 1.0f;
        then[LE_IFX_VNL_DENSITY] = 40.0f;
        break;
      case LE_INST_FX_GATE:
        v[LE_IFX_GAT_EQ_ON] = 1.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_GAT_THRESHOLD] = 0.05f;
        then[LE_IFX_GAT_EQ_FREQ] = 700.0f;
        then[LE_IFX_GAT_LOOKAHEAD] = 2.0f;
        break;
      case LE_INST_FX_OLD_FLANGER:
        v[LE_IFX_OFL_LFO_RATE] = 9.0f;
        v[LE_IFX_OFL_ENV_AMOUNT] = 0.3f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_OFL_TIME] = 6.0f;
        then[LE_IFX_OFL_FEEDBACK] = 0.3f;
        then[LE_IFX_OFL_LFO_WAVE] = 5.0f;
        break;
      case LE_INST_FX_OLD_PHASER:
        v[LE_IFX_OPH_LFO_AMOUNT] = 0.8f;
        v[LE_IFX_OPH_LFO_RATE] = 9.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_OPH_FREQUENCY] = 300.0f;
        then[LE_IFX_OPH_SPACE] = 0.0f;
        then[LE_IFX_OPH_POLES] = 7.0f;
        break;
      case LE_INST_FX_OLD_REDUX:
        v[LE_IFX_ORX_HARD_ON] = 0.0f;
        v[LE_IFX_ORX_SOFT] = 3.3f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_ORX_BITS_ON] = 1.0f;
        then[LE_IFX_ORX_BITS] = 5.0f;
        then[LE_IFX_ORX_SOFT] = 7.1f;
        break;
      case LE_INST_FX_FILTER_DELAY:
        v[LE_IFX_FDL_SYNC_1] = v[LE_IFX_FDL_SYNC_2] = 0.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_FDL_TIME_1] = 40.0f;
        then[LE_IFX_FDL_FREQUENCY_2] = 3000.0f;
        then[LE_IFX_FDL_MODE] = 0.0f;
        break;
      case LE_INST_FX_ROAR:
        v[LE_IFX_ROA_SHAPER_1] = 4.0f;
        v[LE_IFX_ROA_SHAPER_2] = 11.0f;
        v[LE_IFX_ROA_FILTER_2] = 6.0f;
        v[LE_IFX_ROA_AMOUNT_1] = v[LE_IFX_ROA_AMOUNT_2] = 0.6f;
        v[LE_IFX_ROA_FEEDBACK] = 0.7f;
        v[ROA_MOVE(6, 0)] = v[ROA_MOVE(26, 3)] = v[ROA_MOVE(12, 2)] = 0.4f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_ROA_FREQUENCY_1] = 700.0f;
        then[LE_IFX_ROA_SHAPER_3] = 3.0f;
        then[LE_IFX_ROA_FEEDBACK_TIME] = 0.004f;
        then[ROA_MOVE(6, 0)] = -0.4f;
        break;
      case LE_INST_FX_SPECTRAL_TIME:
        v[LE_IFX_SPT_FREEZER] = v[LE_IFX_SPT_FREEZE] = v[LE_IFX_SPT_RETRIGGER] = 1.0f;
        v[LE_IFX_SPT_TIME] = 0.02f;
        v[LE_IFX_SPT_FEEDBACK] = 0.6f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_SPT_DRY_WET] = 0.9f;
        then[LE_IFX_SPT_FEEDBACK] = 0.3f;
        then[LE_IFX_SPT_SPRAY] = 0.05f;
        then[LE_IFX_SPT_FREEZE] = 0.0f;
        break;
      case LE_INST_FX_VOCODER:
        v[LE_IFX_VOC_UNVOICED] = 0.3f;
        v[LE_IFX_VOC_NOISE_DENSITY] = 0.7f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_VOC_BANDS] = 7.0f;
        then[LE_IFX_VOC_FORMANT] = 5.0f;
        then[LE_IFX_VOC_ENHANCE] = 1.0f;
        then[LE_IFX_VOC_STEREO] = 2.0f;
        then[LE_IFX_VOC_DEPTH] = 0.5f;
        break;
      case LE_INST_FX_RESONATORS:
        v[LE_IFX_RSN_ON_2] = 1.0f;
        v[LE_IFX_RSN_PITCH_2] = 7.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_RSN_NOTE] = 55.0f;
        then[LE_IFX_RSN_ON_2 + 4] = 1.0f;
        then[LE_IFX_RSN_POSITIVE] = 0.0f;
        then[LE_IFX_RSN_FILTER_MODE] = 0.0f;
        break;
      case LE_INST_FX_CORPUS:
        v[LE_IFX_CRP_LFO_ON] = 1.0f;
        v[LE_IFX_CRP_LFO_WAVE] = 6.0f;
        v[LE_IFX_CRP_LFO_AMOUNT] = 0.3f;
        v[LE_IFX_CRP_BLEED] = 0.6f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_CRP_TYPE] = 3.0f;
        then[LE_IFX_CRP_RATIO] = 0.8f;
        then[LE_IFX_CRP_LISTEN_L] = -0.7f;
        then[LE_IFX_CRP_FILTER_ON] = 1.0f;
        then[LE_IFX_CRP_DRY_WET] = 0.8f;
        break;
      case LE_INST_FX_BEAT_REPEAT:
        v[LE_IFX_BRP_INTERVAL] = 1.0f;
        v[LE_IFX_BRP_GRID] = 2.0f;
        v[LE_IFX_BRP_VARIATION] = 5.0f;
        v[LE_IFX_BRP_VARIES] = 4.0f;
        v[LE_IFX_BRP_PITCH_DECAY] = 0.4f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_BRP_GRID] = 4.0f;
        then[LE_IFX_BRP_OFFSET] = 1.0f;
        then[LE_IFX_BRP_MIX] = 1.0f;
        then[LE_IFX_BRP_FILTER_ON] = 1.0f;
        then[LE_IFX_BRP_VOLUME] = 0.7f;
        break;
      case LE_INST_FX_SPECTRAL_RESONATOR:
        v[LE_IFX_SRS_MODE] = 2.0f;
        v[LE_IFX_SRS_RATE] = 0.6f;
        v[LE_IFX_SRS_PITCH] = 1.0f;
        memcpy(then, v, sizeof(then));
        then[LE_IFX_SRS_RATE] = 0.9f;
        then[LE_IFX_SRS_FREQUENCY] = 200.0f;
        then[LE_IFX_SRS_UNISON] = 2.0f;
        then[LE_IFX_SRS_DRY_WET] = 0.7f;
        break;
      default:
        then[LE_IFX_REVERB_SIZE] = 20.0f;
        then[LE_IFX_REVERB_DECAY] = 5000.0f;
        break;
    }
    ifx_run(kIfxAll[k], v, then, 48000, N, 64, 120.0f, g_ifx_ref);
    for (int b = 0; b < 4; ++b) {
      ifx_run(kIfxAll[k], v, then, 48000, N, blocks[b], 120.0f, g_ifx_out);
      CHECK(memcmp(g_ifx_out[0], g_ifx_ref[0], sizeof(float) * N) == 0);
      CHECK(memcmp(g_ifx_out[1], g_ifx_ref[1], sizeof(float) * N) == 0);
    }
  }
}

static void test_instrument_fx_saturator(void) {
  printf("test_instrument_fx_saturator\n");
  enum { N = 4800 };
  float v[LE_IFX_SAT_PARAMS];
  for (int c = 0; c < 2; ++c) {
    for (int32_t i = 0; i < N; ++i) {
      g_ifx_in[c][i] = 0.5f * sinf((float)i * (c == 0 ? 0.02f : 0.031f));
    }
  }
  CHECK(le_inst_fx_defaults(LE_INST_FX_SATURATOR, v, LE_IFX_SAT_PARAMS) == LE_OK);
  /* a hard clip at +12 dB: flat at 1, and the straight part 12 dB louder */
  v[LE_IFX_SAT_OVERSAMPLING] = 0.0f;
  v[LE_IFX_SAT_TYPE] = 6.0f;
  v[LE_IFX_SAT_PRE_DRIVE] = 12.0f;
  ifx_run(LE_INST_FX_SATURATOR, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 1.0f);
  CHECK(fabsf(g_ifx_out[0][3] / g_ifx_in[0][3] - 3.981072f) < 1e-3f);
  /* every curve is odd, keeps silence silent, and stays about in range */
  for (int t = 0; t < 8; ++t) {
    v[LE_IFX_SAT_TYPE] = (float)t;
    ifx_run(LE_INST_FX_SATURATOR, v, NULL, 48000, N, 64, 0.0f, g_ifx_ref);
    CHECK(g_ifx_ref[0][0] == 0.0f && ifx_peak(g_ifx_ref, N) < 3.0f);
    CHECK(ifx_energy(g_ifx_ref, 0, N) > 100.0);
  }
  /* the bells undo each other around a straight curve */
  v[LE_IFX_SAT_TYPE] = 6.0f;
  v[LE_IFX_SAT_PRE_DRIVE] = -30.0f;
  v[LE_IFX_SAT_COLOR_ON] = 1.0f;
  v[LE_IFX_SAT_BASE_DRIVE] = 9.0f;
  v[LE_IFX_SAT_COLOR_DEPTH] = 12.0f;
  ifx_run(LE_INST_FX_SATURATOR, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  int straight = 1;
  for (int32_t i = 0; i < N; ++i) {
    straight &= fabsf(g_ifx_out[1][i] - 0.031622777f * g_ifx_in[1][i]) < 1e-5f;
  }
  CHECK(straight);
  /* fully dry, with the oversampler: the input 3 frames late */
  v[LE_IFX_SAT_DRY_WET] = 0.0f;
  v[LE_IFX_SAT_OVERSAMPLING] = 1.0f;
  ifx_run(LE_INST_FX_SATURATOR, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(memcmp(g_ifx_out[0] + 3, g_ifx_in[0], sizeof(float) * (N - 3)) == 0);
}

static void test_instrument_fx_delay(void) {
  printf("test_instrument_fx_delay\n");
  enum { N = 48000 };
  float v[LE_IFX_DELAY_PARAMS];
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][10] = 1.0f;
  CHECK(le_inst_fx_defaults(LE_INST_FX_DELAY, v, LE_IFX_DELAY_PARAMS) == LE_OK);
  /* wet, unfiltered: an eighth at 120 is 12000 frames, then the repeats */
  v[LE_IFX_DELAY_DRY_WET] = 1.0f;
  v[LE_IFX_DELAY_FILTER_ON] = 0.0f;
  v[LE_IFX_DELAY_SIXTEENTH_L] = 1.0f;
  for (int mode = 0; mode < 3; ++mode) {
    v[LE_IFX_DELAY_MODE] = (float)mode;
    ifx_run(LE_INST_FX_DELAY, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
    CHECK(fabsf(g_ifx_out[0][12010] - 1.0f) < 1e-2f);
    CHECK(fabsf(g_ifx_out[0][24010] - 0.5f) < 1e-2f);
    CHECK(fabsf(g_ifx_out[0][36010] - 0.25f) < 1e-2f);
    CHECK(fabsf(g_ifx_out[0][12000]) < 1e-3f && ifx_energy(g_ifx_out, 0, 11990) < 1e-6);
  }
  /* the tempo moves a synced time; no tempo is 120 */
  ifx_run(LE_INST_FX_DELAY, v, NULL, 48000, N, 64, 60.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][24010] - 1.0f) < 1e-2f);
  ifx_run(LE_INST_FX_DELAY, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][12010] - 1.0f) < 1e-2f);
  /* ping pong: the left's sound first, then the right's */
  v[LE_IFX_DELAY_PING_PONG] = 1.0f;
  ifx_run(LE_INST_FX_DELAY, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][12010] - 0.70710677f) < 1e-2f && fabsf(g_ifx_out[1][12010]) < 1e-6f);
  CHECK(fabsf(g_ifx_out[1][24010] - 0.70710677f) < 1e-2f && fabsf(g_ifx_out[0][24010]) < 1e-6f);
  /* frozen half way, it repeats without fading */
  v[LE_IFX_DELAY_PING_PONG] = 0.0f;
  float held[LE_IFX_DELAY_PARAMS];
  memcpy(held, v, sizeof(held));
  held[LE_IFX_DELAY_FREEZE] = 1.0f;
  v[LE_IFX_DELAY_SIXTEENTH_L] = held[LE_IFX_DELAY_SIXTEENTH_L] = 0.0f;
  ifx_run(LE_INST_FX_DELAY, v, held, 48000, N, 64, 120.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][36010] - g_ifx_out[0][30010]) < 1e-3f);
  CHECK(fabsf(g_ifx_out[0][42010] - g_ifx_out[0][30010]) < 1e-3f);
  CHECK(g_ifx_out[0][30010] > 0.05f);
}

/* The level of a sine of `hz` through an effect, in dB. */
static double ifx_level(int32_t fx, const float* v, float hz) {
  enum { N = 24000 };
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.1f * sinf((float)i * 6.2831855f * hz / 48000.0f);
  }
  ifx_run(fx, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  return 10.0 * log10(ifx_energy(g_ifx_out, N / 2, N) / ifx_energy(g_ifx_in, N / 2, N));
}

static void test_instrument_fx_channel_eq(void) {
  printf("test_instrument_fx_channel_eq\n");
  float v[LE_IFX_CEQ_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_CHANNEL_EQ, v, LE_IFX_CEQ_PARAMS) == LE_OK);
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 1000.0f)) < 0.05); /* flat, as it starts */
  /* the bell reaches its gain at its centre */
  v[LE_IFX_CEQ_MID] = 4.0f;
  v[LE_IFX_CEQ_MID_FREQ] = 1000.0f;
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 1000.0f) - 12.04) < 0.1);
  v[LE_IFX_CEQ_MID] = 1.0f;
  /* the low shelf below its corner, and the output's gain */
  v[LE_IFX_CEQ_LOW] = 2.0f;
  v[LE_IFX_CEQ_GAIN] = 0.5f;
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 20.0f)) < 0.2);
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 3000.0f) + 6.02) < 0.1);
  v[LE_IFX_CEQ_LOW] = v[LE_IFX_CEQ_GAIN] = 1.0f;
  /* the low cut is 3 dB down at 80 Hz, and gentle */
  v[LE_IFX_CEQ_LOW_CUT] = 1.0f;
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 80.0f) + 3.01) < 0.1);
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 40.0f) + 6.99) < 0.1);
  v[LE_IFX_CEQ_LOW_CUT] = 0.0f;
  /* the high shelf turned down closes a low-pass too */
  v[LE_IFX_CEQ_HIGH] = 0.25f;
  CHECK(fabs(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 6000.0f) + 12.0) < 2.0);
  CHECK(ifx_level(LE_INST_FX_CHANNEL_EQ, v, 18000.0f) < -20.0);
}

/* Where band `b`'s setting `p` is, `second` the one for right or sides. */
static int ifx_eq8(int b, int second, int p) {
  return LE_IFX_EQ8_BANDS + (2 * b + second) * LE_IFX_EQ8_BAND_PARAMS + p;
}

static void ifx_eq8_band(float* v, int b, int second, float type, float hz, float db, float q) {
  v[ifx_eq8(b, second, LE_IFX_EQ8_BAND_ON)] = 1.0f;
  v[ifx_eq8(b, second, LE_IFX_EQ8_BAND_TYPE)] = type;
  v[ifx_eq8(b, second, LE_IFX_EQ8_BAND_FREQ)] = hz;
  v[ifx_eq8(b, second, LE_IFX_EQ8_BAND_GAIN)] = db;
  v[ifx_eq8(b, second, LE_IFX_EQ8_BAND_Q)] = q;
}

static void test_instrument_fx_eq_eight(void) {
  printf("test_instrument_fx_eq_eight\n");
  enum { N = 4096, EQ = LE_INST_FX_EQ_EIGHT };
  float flat[LE_IFX_EQ8_PARAMS], v[LE_IFX_EQ8_PARAMS];
  CHECK(le_inst_fx_defaults(EQ, flat, LE_IFX_EQ8_PARAMS) == LE_OK);
  /* as it starts, its bands are on and flat: the sound to the bit */
  ifx_burst(N);
  ifx_run(EQ, flat, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(memcmp(g_ifx_out[0], g_ifx_in[0], sizeof(float) * N) == 0);
  CHECK(memcmp(g_ifx_out[1], g_ifx_in[1], sizeof(float) * N) == 0);
  /* each type; a bell reaches its gain at its centre, a shelf half of it */
  const float q = 0.70710677f;
#define EQ8_ONE(type, db, width)                      \
  memcpy(v, flat, sizeof(v));                         \
  ifx_eq8_band(v, 0, 0, (type), 1000.0f, (db), (width))
  EQ8_ONE(3.0f, 9.0f, 1.0f);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) - 9.0) < 0.05);
  v[LE_IFX_EQ8_SCALE] = -1.0f;
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) + 9.0) < 0.05);
  v[LE_IFX_EQ8_SCALE] = 1.0f;
  /* Adaptive Q narrows a bell over 6 dB */
  const double narrow = ifx_level(EQ, v, 1500.0f);
  v[LE_IFX_EQ8_ADAPTIVE] = 0.0f;
  CHECK(ifx_level(EQ, v, 1500.0f) > narrow + 0.3);
  EQ8_ONE(2.0f, 8.0f, q);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) - 4.0) < 0.05);
  CHECK(fabs(ifx_level(EQ, v, 40.0f) - 8.0) < 0.05);
  CHECK(fabs(ifx_level(EQ, v, 20000.0f)) < 0.05);
  EQ8_ONE(5.0f, 8.0f, q);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) - 4.0) < 0.05);
  CHECK(fabs(ifx_level(EQ, v, 20000.0f) - 8.0) < 0.05);
  EQ8_ONE(4.0f, 0.0f, 2.0f);
  CHECK(ifx_level(EQ, v, 1000.0f) < -60.0);
  /* the cuts are 3 dB down at the corner, 12 or 48 dB an octave below */
  EQ8_ONE(1.0f, 0.0f, q);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) + 3.01) < 0.05);
  CHECK(fabs(ifx_level(EQ, v, 500.0f) + 12.3) < 0.1);
  EQ8_ONE(0.0f, 0.0f, q);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) + 3.01) < 0.05);
  CHECK(fabs(ifx_level(EQ, v, 500.0f) + 48.2) < 0.3);
  EQ8_ONE(7.0f, 0.0f, q);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) + 3.01) < 0.05);
  CHECK(ifx_level(EQ, v, 2000.0f) < -47.0);
  EQ8_ONE(6.0f, 0.0f, q);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f) + 3.01) < 0.05);
  /* the output's gain */
  v[LE_IFX_EQ8_GAIN] = 6.0f;
  CHECK(fabs(ifx_level(EQ, v, 100.0f) - 6.0) < 0.05);
#undef EQ8_ONE
  /* the second setting plays on the right, or on the sides */
  memcpy(v, flat, sizeof(v));
  ifx_eq8_band(v, 0, 1, 3.0f, 1000.0f, 12.0f, 1.0f);
  CHECK(fabs(ifx_level(EQ, v, 1000.0f)) < 0.01);
  v[LE_IFX_EQ8_CHANNELS] = 1.0f;
  ifx_level(EQ, v, 1000.0f);
  CHECK(fabsf(g_ifx_out[0][20012] - g_ifx_in[0][20012]) < 1e-5f);
  CHECK(fabsf(g_ifx_out[1][20012]) > 3.5f * fabsf(g_ifx_in[1][20012]));
  v[LE_IFX_EQ8_CHANNELS] = 2.0f;
  CHECK(fabs(ifx_level(EQ, v, 1000.0f)) < 0.01); /* no sides in it */
  /* at twice the rate: 16 frames late, flat below the top octave; the way
   * of older versions is flat too */
  memcpy(v, flat, sizeof(v));
  v[LE_IFX_EQ8_OVERSAMPLE] = 1.0f;
  CHECK(fabs(ifx_level(EQ, v, 5000.0f)) < 0.01);
  CHECK(fabsf(g_ifx_out[0][20016] - g_ifx_in[0][20000]) < 1e-4f);
  v[LE_IFX_EQ8_OLD_SHELVES] = 1.0f;
  CHECK(fabs(ifx_level(EQ, v, 5000.0f)) < 0.01);
  /* from 88.2 kHz up there is nothing to double */
  ifx_burst(N);
  ifx_run(EQ, v, NULL, 96000, N, 64, 0.0f, g_ifx_out);
  CHECK(memcmp(g_ifx_out[0], g_ifx_in[0], sizeof(float) * N) == 0);
}

static void test_instrument_fx_utility(void) {
  printf("test_instrument_fx_utility\n");
  enum { N = 4096, UT = LE_INST_FX_UTILITY };
  float v[LE_IFX_UTL_PARAMS];
  CHECK(le_inst_fx_defaults(UT, v, LE_IFX_UTL_PARAMS) == LE_OK);
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][0] = 0.5f;
  g_ifx_in[1][0] = 0.25f;
#define UTL_IS(l, r)                                        \
  do {                                                      \
    ifx_run(UT, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);    \
    CHECK(fabsf(g_ifx_out[0][0] - (float)(l)) < 1e-5f);     \
    CHECK(fabsf(g_ifx_out[1][0] - (float)(r)) < 1e-5f);     \
  } while (0)
  UTL_IS(0.5, 0.25);
  v[LE_IFX_UTL_CHANNELS] = 0.0f;
  UTL_IS(0.5, 0.5);
  v[LE_IFX_UTL_CHANNELS] = 2.0f;
  UTL_IS(0.25, 0.25);
  v[LE_IFX_UTL_CHANNELS] = 3.0f;
  UTL_IS(0.25, 0.5);
  v[LE_IFX_UTL_CHANNELS] = 1.0f;
  v[LE_IFX_UTL_INVERT_RIGHT] = 1.0f;
  UTL_IS(0.5, -0.25);
  /* inverted first, so mono then plays the difference */
  v[LE_IFX_UTL_MONO] = 1.0f;
  UTL_IS(0.125, 0.125);
  v[LE_IFX_UTL_INVERT_RIGHT] = v[LE_IFX_UTL_MONO] = 0.0f;
  v[LE_IFX_UTL_WIDTH] = 2.0f;
  UTL_IS(0.625, 0.125);
  v[LE_IFX_UTL_MID_SIDE_ON] = 1.0f; /* the width gives way to it */
  UTL_IS(0.5, 0.25);
  v[LE_IFX_UTL_MID_SIDE] = 2.0f;
  UTL_IS(0.125, -0.125);
  v[LE_IFX_UTL_MID_SIDE] = 0.0f;
  UTL_IS(0.375, 0.375);
  v[LE_IFX_UTL_MID_SIDE_ON] = 0.0f;
  v[LE_IFX_UTL_WIDTH] = 1.0f;
  /* balance keeps the power, and gain is a factor */
  v[LE_IFX_UTL_BALANCE] = 1.0f;
  v[LE_IFX_UTL_GAIN] = 2.0f;
  UTL_IS(0.0, 0.5 * 1.4142136);
  /* the laws of older versions: a gain in dB, the balance from sines, the
   * middle and the sides whatever MID_SIDE_ON says, inverted last */
  v[LE_IFX_UTL_OLD] = v[LE_IFX_UTL_MID_SIDE] = 1.0f;
  v[LE_IFX_UTL_OLD_GAIN] = 20.0f;
  v[LE_IFX_UTL_INVERT_RIGHT] = 1.0f;
  UTL_IS(0.00005, -2.5 * 1.4142136);
  v[LE_IFX_UTL_BALANCE] = v[LE_IFX_UTL_INVERT_RIGHT] = v[LE_IFX_UTL_OLD_GAIN] = 0.0f;
  v[LE_IFX_UTL_MID_SIDE] = 0.0f;
  UTL_IS(0.375, 0.375);
  v[LE_IFX_UTL_OLD] = 0.0f;
  v[LE_IFX_UTL_GAIN] = v[LE_IFX_UTL_MID_SIDE] = 1.0f;
  v[LE_IFX_UTL_MUTE] = 1.0f;
  UTL_IS(0.0, 0.0);
  v[LE_IFX_UTL_MUTE] = 0.0f;
#undef UTL_IS
  /* Bass Mono leaves what is the same in both, and what is low in the sides
   * goes: a sound on the left alone is in both below the corner */
  v[LE_IFX_UTL_BASS_MONO] = 1.0f;
  CHECK(fabs(ifx_level(UT, v, 30.0f)) < 0.001);
  enum { LONG = 24000 };
  for (int k = 0; k < 2; ++k) {
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    for (int32_t i = 0; i < LONG; ++i) {
      g_ifx_in[0][i] = 0.1f * sinf((float)i * 6.2831855f * (k == 0 ? 20.0f : 5000.0f) / 48000.0f);
    }
    ifx_run(UT, v, NULL, 48000, LONG, 64, 0.0f, g_ifx_out);
    const float right = ifx_peak(g_ifx_out + 0, LONG);
    float other = 0.0f;
    for (int32_t i = LONG / 2; i < LONG; ++i) other = fmaxf(other, fabsf(g_ifx_out[1][i]));
    CHECK(right > 0.04f);
    CHECK(k == 0 ? other > 0.045f : other < 0.005f);
  }
  /* and it can be heard alone */
  v[LE_IFX_UTL_BASS_MONO] = 0.0f;
  v[LE_IFX_UTL_BASS_HEAR] = 1.0f;
  CHECK(fabs(ifx_level(UT, v, 120.0f) + 3.01) < 0.05);
  CHECK(fabs(ifx_level(UT, v, 240.0f) + 18.1) < 0.1);
  /* what does not move goes, in the way of older versions too */
  v[LE_IFX_UTL_BASS_HEAR] = 0.0f;
  v[LE_IFX_UTL_DC] = 1.0f;
  for (int old = 0; old < 2; ++old) {
    v[LE_IFX_UTL_OLD] = (float)old;
    CHECK(fabs(ifx_level(UT, v, 1000.0f)) < 0.01);
    for (int32_t i = 0; i < LONG; ++i) g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f;
    ifx_run(UT, v, NULL, 48000, LONG, 64, 0.0f, g_ifx_out);
    CHECK(fabsf(g_ifx_out[0][LONG - 1]) < 1e-4f && g_ifx_out[0][0] > 0.49f);
  }
}

/* 200 Hz at a half for half a second, then at a tenth. */
static void ifx_step(int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    const double t = (double)i / 48000.0;
    g_ifx_in[0][i] = g_ifx_in[1][i] =
        (float)((t < 0.5 ? 0.5 : 0.1) * sin(6.283185307179586 * 200.0 * t));
  }
}

static void test_instrument_fx_compressor(void) {
  printf("test_instrument_fx_compressor\n");
  enum { N = 36100, CMP = LE_INST_FX_COMPRESSOR };
  static const int32_t at[5] = {60, 300, 23820, 24060, 36060};
  /* the model, the envelope's kind, Auto, and what plays at each place */
  static const struct {
    float model, log, automatic;
    float is[5];
  } kinds[] = {
      {0, 1, 0, {0.318165f, 0.148188f, 0.096148f, 0.019664f, 0.062533f}},
      {0, 0, 0, {0.266180f, 0.125366f, 0.093932f, 0.018987f, 0.062707f}},
      {1, 1, 0, {0.480365f, 0.264505f, 0.114760f, 0.022954f, 0.067340f}},
      {1, 0, 0, {0.244006f, 0.146502f, 0.099779f, 0.020170f, 0.066240f}},
      {2, 1, 0, {0.540894f, 0.617765f, 0.666034f, 0.132690f, 0.108507f}},
      {0, 1, 1, {0.318165f, 0.148666f, 0.097989f, 0.020219f, 0.062817f}},
  };
  float def[LE_IFX_CMP_PARAMS], v[LE_IFX_CMP_PARAMS];
  CHECK(le_inst_fx_defaults(CMP, def, LE_IFX_CMP_PARAMS) == LE_OK);
  def[LE_IFX_CMP_THRESHOLD] = 0.05f;
  def[LE_IFX_CMP_ATTACK] = 3.0f;
  def[LE_IFX_CMP_RELEASE] = 80.0f;
  ifx_step(N);
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    memcpy(v, def, sizeof(v));
    v[LE_IFX_CMP_MODEL] = kinds[k].model;
    v[LE_IFX_CMP_LOG] = kinds[k].log;
    v[LE_IFX_CMP_AUTO] = kinds[k].automatic;
    ifx_run(CMP, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    for (int i = 0; i < 5; ++i) {
      CHECK(fabsf(g_ifx_out[0][at[i]] - kinds[k].is[i]) < 5e-6f);
      CHECK(g_ifx_out[1][at[i]] == g_ifx_out[0][at[i]]);
    }
  }
  /* a level held 20 dB over the threshold, past the knee: at 4 to 1 it is
   * 15 dB down, at no bound 20, and the makeup is 0.7 of the threshold's */
  for (int32_t i = 0; i < N; ++i) g_ifx_in[0][i] = g_ifx_in[1][i] = i % 2 ? 0.5f : -0.5f;
  ifx_run(CMP, def, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][N - 1] / 0.5f - 0.17782794f) < 1e-4f);
  memcpy(v, def, sizeof(v));
  v[LE_IFX_CMP_RATIO] = 3.4028e38f;
  ifx_run(CMP, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][N - 1] / 0.5f - 0.1f) < 1e-4f);
  v[LE_IFX_CMP_RATIO] = 4.0f;
  v[LE_IFX_CMP_MAKEUP] = 1.0f;
  ifx_run(CMP, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][N - 1] / 0.5f - 0.17782794f * powf(0.05f, -0.525f)) < 1e-3f);
  /* the dry sound beside it, and the gain on the wet alone */
  v[LE_IFX_CMP_MAKEUP] = 0.0f;
  v[LE_IFX_CMP_DRY_WET] = 0.5f;
  v[LE_IFX_CMP_GAIN] = 6.0f;
  ifx_run(CMP, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][N - 1] / 0.5f - 0.5f * (1.0f + 0.17782794f * 1.9952623f)) < 1e-3f);
  /* one gain for both channels: a loud left turns the right down */
  for (int32_t i = 0; i < N; ++i) g_ifx_in[1][i] *= 0.01f;
  ifx_run(CMP, def, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[1][N - 1] / g_ifx_in[1][N - 1] - g_ifx_out[0][N - 1] / g_ifx_in[0][N - 1]) <
        1e-4f);
  /* looking ahead plays the sound late, but not with the feedback model */
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][0] = 0.01f;
  static const int32_t late[3] = {0, 48, 480};
  for (int k = 0; k < 3; ++k) {
    v[LE_IFX_CMP_LOOKAHEAD] = (float)k;
    v[LE_IFX_CMP_FEEDBACK] = 1.0f;
    ifx_run(CMP, v, NULL, 48000, 1000, 64, 0.0f, g_ifx_out);
    CHECK(g_ifx_out[0][late[k]] > 0.005f);
    v[LE_IFX_CMP_FEEDBACK] = 2.0f;
    ifx_run(CMP, v, NULL, 48000, 1000, 64, 0.0f, g_ifx_out);
    CHECK(g_ifx_out[0][0] > 0.005f);
  }
  /* what the detector hears, through each kind of filter: at its corner, and
   * far to either side */
  static const struct {
    float mode, below, corner, above;
  } eq[] = {{0, 12, 6, 0},       {1, 0, 12, 0},      {2, 0, 6, 12},
            {3, 0, -3.01f, -60}, {4, -30, -3.01f, -30}, {5, -60, -3.01f, 0}};
  memcpy(v, def, sizeof(v));
  v[LE_IFX_CMP_LISTEN] = v[LE_IFX_CMP_EQ_ON] = 1.0f;
  v[LE_IFX_CMP_EQ_FREQ] = 630.0f;
  v[LE_IFX_CMP_EQ_GAIN] = 12.0f;
  for (size_t k = 0; k < sizeof(eq) / sizeof(eq[0]); ++k) {
    v[LE_IFX_CMP_EQ_MODE] = eq[k].mode;
    const double below = ifx_level(CMP, v, 20.0f), above = ifx_level(CMP, v, 18000.0f);
    CHECK(fabs(ifx_level(CMP, v, 630.0f) - (double)eq[k].corner) < 0.05);
    CHECK(eq[k].below <= -30.0f ? below < -29.0 : fabs(below - (double)eq[k].below) < 0.2);
    CHECK(eq[k].above <= -30.0f ? above < -29.0 : fabs(above - (double)eq[k].above) < 0.2);
  }
}

static void test_instrument_fx_drum_buss(void) {
  printf("test_instrument_fx_drum_buss\n");
  enum { N = 48000, DB = LE_INST_FX_DRUM_BUSS };
  float v[LE_IFX_DB_PARAMS];
  /* settings, and what an impulse and two tones come out as */
  static const struct {
    float compress, type, drive, crunch, damp, transients, freq, boom, decay, trim;
    float impulse[5], tone[3];
    double level;
  } kinds[] = {
      {0, 0, 0, 0, 20000, 0, 50, 0, 1, 1,
       {0.1514676f, -0.2539756f, 0.4286173f, 0.4007405f, 0.1072825f},
       {0.0121350f, 0.1339730f, -0.1051761f}, 0.2779510},
      {0, 0, 0.2f, 0, 9200, 0, 50, 0, 1, 1,
       {0.1241731f, -0.1783354f, 0.3138882f, 0.4028863f, 0.1934655f},
       {0.0103844f, 0.1288921f, -0.1061261f}, 0.3133225},
      {1, 2, 0.6f, 0.5f, 9200, 0.5f, 50, 0.5f, 0.5f, 0.5f,
       {0.5592264f, -0.4454455f, 0.9613137f, 0.9988521f, 0.2242780f},
       {0.0932385f, 1.0f, 1.0f}, 0.7562732},
      {1, 1, 0.4f, 0, 9200, -0.5f, 50, 0, 1, 0.5f,
       {0.2240928f, -0.2967297f, 0.4675649f, 0.5447588f, 0.2433355f},
       {0.0376862f, 0.5487074f, -0.0161084f}, 0.4324903},
  };
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    CHECK(le_inst_fx_defaults(DB, v, LE_IFX_DB_PARAMS) == LE_OK);
    v[LE_IFX_DB_COMPRESS] = kinds[k].compress;
    v[LE_IFX_DB_TYPE] = kinds[k].type;
    v[LE_IFX_DB_DRIVE] = kinds[k].drive;
    v[LE_IFX_DB_CRUNCH] = kinds[k].crunch;
    v[LE_IFX_DB_DAMP] = kinds[k].damp;
    v[LE_IFX_DB_TRANSIENTS] = kinds[k].transients;
    v[LE_IFX_DB_BOOM_FREQ] = kinds[k].freq;
    v[LE_IFX_DB_BOOM] = kinds[k].boom;
    v[LE_IFX_DB_BOOM_DECAY] = kinds[k].decay;
    v[LE_IFX_DB_TRIM] = kinds[k].trim;
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    g_ifx_in[0][0] = g_ifx_in[1][0] = 0.5f;
    ifx_run(DB, v, NULL, 48000, 256, 64, 0.0f, g_ifx_out);
    for (int i = 0; i < 5; ++i) CHECK(fabsf(g_ifx_out[0][i] - kinds[k].impulse[i]) < 5e-5f);
    for (int32_t i = 0; i < N; ++i) {
      const double t = 6.283185307179586 * (double)i / 48000.0;
      g_ifx_in[0][i] = g_ifx_in[1][i] = (float)(0.25 * sin(50.0 * t) + 0.1 * sin(3000.0 * t));
    }
    ifx_run(DB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    static const int32_t at[3] = {1, 100, 1000};
    for (int i = 0; i < 3; ++i) CHECK(fabsf(g_ifx_out[0][at[i]] - kinds[k].tone[i]) < 5e-5f);
    const double level = sqrt(ifx_energy(g_ifx_out, N / 2, N) / (double)N);
    CHECK(fabs(level - kinds[k].level) < 1e-4);
    CHECK(memcmp(g_ifx_out[0], g_ifx_out[1], sizeof(float) * N) == 0);
  }
  /* fully dry, only its phase turns; heard alone, the low end has no top */
  CHECK(le_inst_fx_defaults(DB, v, LE_IFX_DB_PARAMS) == LE_OK);
  v[LE_IFX_DB_DRY_WET] = 0.0f;
  CHECK(fabs(ifx_level(DB, v, 116.0f)) < 0.01 && fabs(ifx_level(DB, v, 5000.0f)) < 0.01);
  v[LE_IFX_DB_BOOM_HEAR] = 1.0f;
  CHECK(ifx_level(DB, v, 60.0f) > -6.0 && ifx_level(DB, v, 2000.0f) < -60.0);
  /* it falls silent after a sound */
  ifx_burst(N);
  v[LE_IFX_DB_BOOM_HEAR] = 0.0f;
  v[LE_IFX_DB_DRY_WET] = 1.0f;
  ifx_run(DB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_energy(g_ifx_out, 0, 4000) > 1.0 && g_ifx_out[0][N - 1] == 0.0f);
}

/* Two tones on the left and one on the right, played from silence. */
static void ifx_tones(void) {
  for (int32_t i = 0; i < 24000; ++i) {
    const double t = 6.283185307179586 * (double)i / 48000.0;
    g_ifx_in[0][i] = (float)(0.5 * sin(220.0 * t) + 0.2 * sin(3000.0 * t));
    g_ifx_in[1][i] = (float)(0.4 * sin(330.0 * t));
  }
}

/* What the tones come out of a new effect as at frames 100, 1000 and 5000: left, right. */
static void ifx_tones_are(int32_t fx, const float* v, const float* want, float within) {
  static const int32_t at[3] = {100, 1000, 5000};
  const le_inst_fx* e = le_inst_fx_find(fx);
  void* d = calloc(1, e->size(48000));
  CHECK(d != NULL);
  e->init(d, 48000, v);
  memcpy(g_ifx_out, g_ifx_in, sizeof(g_ifx_out));
  e->process(d, g_ifx_out[0], g_ifx_out[1], 24000);
  free(d);
  for (int k = 0; k < 6; ++k) {
    const float got = g_ifx_out[k % 2][at[k / 2]];
    if (!(fabsf(got - want[k]) < within)) printf("  %d: %g for %g\n", k, got, want[k]);
    CHECK(fabsf(got - want[k]) < within);
  }
}

static void test_instrument_fx_redux(void) {
  printf("test_instrument_fx_redux\n");
  enum { N = 24000, RDX = LE_INST_FX_REDUX };
  float v[LE_IFX_RDX_PARAMS];
  static const struct {
    float rate, bits, shape, dc, pre, post, octaves, eco, wet;
    float want[6];
  } kinds[] = {
      {40000, 16, 0, 0, 0, 0, 0, 0, 1,
       {0.622936f, 0.393954f, 0.441954f, 0.143543f, -0.393528f, -0.147083f}},
      {9000, 16, 0, 0, 0, 0, 0, 0, 1,
       {0.560889f, 0.392808f, 0.530253f, 0.161206f, -0.298920f, -0.164743f}},
      {9000, 16, 0, 0, 0, 0, 0, 1, 1,
       {0.225229f, -0.355160f, -0.127886f, -0.301688f, -0.146690f, 0.298311f}},
      {9000, 5, 0.6f, 0, 0, 0, 0, 0, 1,
       {0.506277f, 0.392593f, 0.491818f, 0.150353f, -0.325314f, -0.153860f}},
      {9000, 4, 0, 1, 0, 0, 0, 0, 1,
       {0.568080f, 0.431236f, 0.554287f, 0.176689f, -0.323474f, -0.180279f}},
      {9000, 2, 1, 1, 0, 0, 0, 0, 1,
       {0.177047f, 0.176791f, 0.176631f, 0.176449f, -0.183553f, -0.178481f}},
      {9000, 16, 0, 0, 1, 1, 0.5f, 0, 1,
       {0.173619f, 0.080501f, 0.511823f, 0.391122f, 0.153353f, -0.394719f}},
      {9000, 16, 0, 0, 0, 0, 0, 0, 0.4f,
       {0.602578f, 0.397094f, 0.502676f, 0.159798f, -0.329467f, -0.161213f}},
      {4000, 6, 0, 0, 0, 0, 0, 1, 0.5f,
       {0.279191f, -0.361437f, -0.148566f, -0.297375f, -0.246394f, 0.311605f}},
  };
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    CHECK(le_inst_fx_defaults(RDX, v, LE_IFX_RDX_PARAMS) == LE_OK);
    v[LE_IFX_RDX_RATE] = kinds[k].rate;
    v[LE_IFX_RDX_BITS] = kinds[k].bits;
    v[LE_IFX_RDX_SHAPE] = kinds[k].shape;
    v[LE_IFX_RDX_DC_SHIFT] = kinds[k].dc;
    v[LE_IFX_RDX_PRE] = kinds[k].pre;
    v[LE_IFX_RDX_POST] = kinds[k].post;
    v[LE_IFX_RDX_POST_OCTAVES] = kinds[k].octaves;
    v[LE_IFX_RDX_ECO] = kinds[k].eco;
    v[LE_IFX_RDX_DRY_WET] = kinds[k].wet;
    ifx_tones();
    ifx_tones_are(RDX, v, kinds[k].want, 1e-4f);
  }
  /* jitter moves the clock's ticks, each channel's by itself */
  CHECK(le_inst_fx_defaults(RDX, v, LE_IFX_RDX_PARAMS) == LE_OK);
  v[LE_IFX_RDX_RATE] = 6000.0f;
  v[LE_IFX_RDX_JITTER] = 0.5f;
  memcpy(g_ifx_in[1], g_ifx_in[0], sizeof(float) * N);
  ifx_run(RDX, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  double apart = 0.0;
  for (int32_t i = 0; i < N; ++i) {
    apart += (double)(g_ifx_out[0][i] - g_ifx_out[1][i]) * (g_ifx_out[0][i] - g_ifx_out[1][i]);
  }
  CHECK(apart > 1.0 && ifx_peak(g_ifx_out, N) < 1.5f);
  /* after a pause the clock starts with the sound: it plays as before */
  v[LE_IFX_RDX_JITTER] = 0.0f;
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int32_t i = 0; i < 1000; ++i) {
    g_ifx_in[0][i] = g_ifx_in[0][40005 + i] = 0.5f * sinf((float)(i + 1) * 0.05f);
  }
  ifx_run(RDX, v, NULL, 48000, 48000, 64, 0.0f, g_ifx_out);
  for (int32_t i = 0; i < 1200; ++i) {
    CHECK(fabsf(g_ifx_out[0][i] - g_ifx_out[0][40005 + i]) < 1e-5f);
  }
}

static void test_instrument_fx_glue(void) {
  printf("test_instrument_fx_glue\n");
  enum { N = 24000, GLU = LE_INST_FX_GLUE };
  float v[LE_IFX_GLU_PARAMS];
  static const struct {
    int32_t p[3];
    float to[3];
    float want[6];
  } kinds[] = {
      {{0}, {1}, {0.147996f, -0.166031f, -0.072363f, -0.081869f, -0.069473f, 0.078599f}},
      {{LE_IFX_GLU_RATIO}, {0},
       {0.162940f, -0.182797f, -0.064478f, -0.072948f, -0.060761f, 0.068744f}},
      {{LE_IFX_GLU_RATIO, LE_IFX_GLU_ATTACK, LE_IFX_GLU_RELEASE}, {2, 0, 0},
       {0.094380f, -0.105881f, -0.068410f, -0.077397f, -0.066865f, 0.075649f}},
      {{LE_IFX_GLU_RELEASE}, {6},
       {0.149694f, -0.167936f, -0.081314f, -0.091996f, -0.078003f, 0.088250f}},
      {{LE_IFX_GLU_THRESHOLD, LE_IFX_GLU_RANGE}, {-30, 10},
       {0.228720f, -0.256592f, -0.087005f, -0.098435f, -0.082389f, 0.093213f}},
      {{LE_IFX_GLU_MAKEUP, LE_IFX_GLU_CLIP}, {12, 1},
       {0.589182f, -0.660981f, -0.288082f, -0.325928f, -0.276576f, 0.312910f}},
      {{LE_IFX_GLU_DRY_WET}, {0.4f},
       {0.281773f, -0.316110f, -0.203355f, -0.230070f, -0.202596f, 0.229211f}},
      {{LE_IFX_GLU_EQ_ON}, {1},
       {0.193561f, -0.217149f, -0.082668f, -0.093528f, -0.079945f, 0.090448f}},
      {{LE_IFX_GLU_OVERSAMPLE}, {1},
       {0.325967f, 0.039884f, 0.055903f, -0.095452f, -0.138250f, 0.092202f}},
      {{LE_IFX_GLU_OVERSAMPLE, LE_IFX_GLU_MAKEUP, LE_IFX_GLU_CLIP}, {1, 12, 1},
       {0.943903f, 0.158783f, 0.222553f, -0.380000f, -0.550383f, 0.367064f}},
  };
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    CHECK(le_inst_fx_defaults(GLU, v, LE_IFX_GLU_PARAMS) == LE_OK);
    v[LE_IFX_GLU_THRESHOLD] = -20.0f;
    for (int i = 0; i < 3 && (i == 0 || kinds[k].p[i] != 0); ++i) v[kinds[k].p[i]] = kinds[k].to[i];
    ifx_tones();
    ifx_tones_are(GLU, v, kinds[k].want, 5e-5f);
  }
  /* what a tone of 1 kHz at full scale comes out as, threshold at -20 dB:
   * more the higher the ratio starts */
  static const float gains[3] = {-15.09f, -14.20f, -14.57f};
  for (int32_t i = 0; i < 48000; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = sinf((float)(i % 48) * 6.2831855f / 48.0f);
  }
  for (int ratio = 0; ratio < 3; ++ratio) {
    CHECK(le_inst_fx_defaults(GLU, v, LE_IFX_GLU_PARAMS) == LE_OK);
    v[LE_IFX_GLU_THRESHOLD] = -20.0f;
    v[LE_IFX_GLU_RATIO] = (float)ratio;
    ifx_run(GLU, v, NULL, 48000, 48000, 64, 0.0f, g_ifx_out);
    float peak = 0.0f;
    for (int32_t i = 40000; i < 48000; ++i) peak = fmaxf(peak, fabsf(g_ifx_out[0][i]));
    CHECK(fabsf(20.0f * log10f(peak) - gains[ratio]) < 0.05f);
  }
  /* listening, the detector's filter is heard as it is */
  v[LE_IFX_GLU_LISTEN] = v[LE_IFX_GLU_EQ_ON] = 1.0f;
  CHECK(fabs(ifx_level(GLU, v, 200.0f) + 3.01) < 0.05 && fabs(ifx_level(GLU, v, 5000.0f)) < 0.05);
  v[LE_IFX_GLU_EQ_MODE] = 3.0f;
  CHECK(fabs(ifx_level(GLU, v, 200.0f) + 3.01) < 0.05 && ifx_level(GLU, v, 5000.0f) < -50.0);
}

static void test_instrument_fx_eq_three(void) {
  printf("test_instrument_fx_eq_three\n");
  enum { EQ3 = LE_INST_FX_EQ_THREE };
  float v[LE_IFX_EQ3_PARAMS];
  static const float plain[2][6] = {
      {-0.087476f, 0.163514f, 0.296329f, 0.382332f, 0.070191f, -0.382334f},
      {0.211610f, 0.161321f, -0.321187f, 0.048784f, 0.289379f, -0.048772f},
  };
  static const float mixed[6] = {-0.096851f, 0.077192f, 0.063516f,
                                 0.049649f,  -0.031516f, -0.049649f};
  for (int slope = 0; slope < 2; ++slope) {
    CHECK(le_inst_fx_defaults(EQ3, v, LE_IFX_EQ3_PARAMS) == LE_OK);
    v[LE_IFX_EQ3_SLOPE] = (float)slope;
    ifx_tones();
    ifx_tones_are(EQ3, v, plain[slope], 1e-4f);
    /* the bands add up to the whole; each alone is 6 dB down where it ends */
    CHECK(fabs(ifx_level(EQ3, v, 1000.0f)) < 0.05 && fabs(ifx_level(EQ3, v, 2500.0f)) < 0.05);
    v[LE_IFX_EQ3_MID_ON] = v[LE_IFX_EQ3_HIGH_ON] = 0.0f;
    CHECK(fabs(ifx_level(EQ3, v, 250.0f) + 6.02) < 0.05);
    const double octave = ifx_level(EQ3, v, 1000.0f) - ifx_level(EQ3, v, 500.0f);
    CHECK(fabs(octave + (slope ? 48.0 : 24.0)) < 1.0);
  }
  /* a band all the way down is as silent as one switched off */
  for (int off = 0; off < 2; ++off) {
    CHECK(le_inst_fx_defaults(EQ3, v, LE_IFX_EQ3_PARAMS) == LE_OK);
    v[LE_IFX_EQ3_SLOPE] = 0.0f;
    v[LE_IFX_EQ3_LOW] = 0.5f;
    v[LE_IFX_EQ3_HIGH] = 1.5f;
    v[off ? LE_IFX_EQ3_MID_ON : LE_IFX_EQ3_MID] = off ? 0.0f : 0.000316227f;
    ifx_tones();
    ifx_tones_are(EQ3, v, mixed, 1e-4f);
  }
}

/* Echo with neither filter nor dry sound, at `seconds`. */
/* The effects of older presets, each setting against reference values. */
static void test_instrument_fx_older(void) {
  printf("test_instrument_fx_older\n");
  static const struct {
    int32_t fx;
    struct {
      int32_t p;
      float to;
    } set[8]; /* parameter 0 is On, and ends them */
    float want[6];
  } kinds[] = {
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 5}, {LE_IFX_OVD_DRIVE, 50},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 50}, {LE_IFX_OVD_DYNAMICS, 0.5f},
     {LE_IFX_OVD_FREQUENCY, 1000}},
     {-0.491328f, -0.479653f, -0.258723f, -0.245641f, 0.633236f, 0.543926f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 5}, {LE_IFX_OVD_DRIVE, 100},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 50}, {LE_IFX_OVD_DYNAMICS, 0},
     {LE_IFX_OVD_FREQUENCY, 1000}},
     {-0.831824f, -0.830816f, -0.717077f, -0.681735f, 0.675330f, 0.669462f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 5}, {LE_IFX_OVD_DRIVE, 100},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 50}, {LE_IFX_OVD_DYNAMICS, 1},
     {LE_IFX_OVD_FREQUENCY, 1000}},
     {-0.844247f, -0.852682f, -0.211034f, -0.201006f, 1.012984f, 1.029611f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 5}, {LE_IFX_OVD_DRIVE, 50},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 0}, {LE_IFX_OVD_DYNAMICS, 0.5f},
     {LE_IFX_OVD_FREQUENCY, 1000}},
     {-0.326735f, -0.513097f, -0.298475f, -0.307479f, 0.146461f, 0.723588f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 5}, {LE_IFX_OVD_DRIVE, 50},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 100}, {LE_IFX_OVD_DYNAMICS, 0.5f},
     {LE_IFX_OVD_FREQUENCY, 1000}},
     {-0.403789f, -0.142504f, -0.055012f, -0.019985f, 0.721865f, 0.016070f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 0.5f}, {LE_IFX_OVD_DRIVE, 50},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 50}, {LE_IFX_OVD_DYNAMICS, 0.5f},
     {LE_IFX_OVD_FREQUENCY, 400}},
     {-0.305338f, -0.299014f, -0.259657f, -0.249994f, 0.254468f, 0.234251f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 9}, {LE_IFX_OVD_DRIVE, 50},
     {LE_IFX_OVD_DRY_WET, 100}, {LE_IFX_OVD_TONE, 50}, {LE_IFX_OVD_DYNAMICS, 0.5f},
     {LE_IFX_OVD_FREQUENCY, 5000}},
     {-0.312299f, -0.307128f, -0.252957f, 0.174067f, 0.609945f, -0.016340f}},
    {LE_INST_FX_OVERDRIVE, {{LE_IFX_OVD_WIDTH, 5}, {LE_IFX_OVD_DRIVE, 50},
     {LE_IFX_OVD_DRY_WET, 30}, {LE_IFX_OVD_TONE, 50}, {LE_IFX_OVD_DYNAMICS, 0.5f},
     {LE_IFX_OVD_FREQUENCY, 1000}},
     {-0.115393f, -0.510151f, -0.117906f, -0.411687f, 0.176311f, 0.547106f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}},
     {0.063034f, -0.373716f, -0.152931f, -0.099209f, 0.018995f, 0.096712f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 1}},
     {0.062724f, -0.374063f, -0.152752f, -0.098856f, 0.019380f, 0.096357f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}, {LE_IFX_PED_OVERSAMPLE, 1}},
     {-0.010634f, 0.235035f, 0.277049f, 0.384903f, -0.164551f, -0.387699f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}, {LE_IFX_PED_TYPE, 1}},
     {0.096540f, -0.177390f, -0.182507f, 0.142719f, 0.194772f, -0.143631f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 1}, {LE_IFX_PED_TYPE, 1}},
     {0.091572f, -0.182103f, -0.187985f, -0.171408f, 0.054888f, 0.171301f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}, {LE_IFX_PED_TYPE, 1},
     {LE_IFX_PED_OVERSAMPLE, 1}},
     {-0.180826f, 0.185531f, 0.173594f, 0.172548f, -0.188841f, -0.172782f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}, {LE_IFX_PED_TYPE, 2}},
     {0.245057f, -0.112876f, -0.104588f, -0.082340f, -0.070476f, 0.190113f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0}, {LE_IFX_PED_TYPE, 2}},
     {0.248068f, -0.095637f, -0.099444f, -0.076131f, -0.069276f, 0.180714f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}, {LE_IFX_PED_TYPE, 2},
     {LE_IFX_PED_OVERSAMPLE, 1}},
     {0.188986f, 0.276731f, 0.277437f, 0.220251f, -0.133432f, -0.091560f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0}, {LE_IFX_PED_BASS, 0.6f}, {LE_IFX_PED_MID, -0.7f},
     {LE_IFX_PED_TREBLE, 0.5f}, {LE_IFX_PED_OUTPUT, -6}, {LE_IFX_PED_MID_FREQUENCY, 0}},
     {0.191867f, -0.152939f, 0.010599f, -0.084453f, -0.068414f, 0.083513f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0}, {LE_IFX_PED_BASS, 0.6f}, {LE_IFX_PED_MID, -0.7f},
     {LE_IFX_PED_TREBLE, 0.5f}, {LE_IFX_PED_OUTPUT, -6}, {LE_IFX_PED_MID_FREQUENCY, 2}},
     {0.145852f, -0.168609f, -0.020904f, -0.122743f, -0.111179f, 0.121809f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.2f}, {LE_IFX_PED_SUB, 1}},
     {0.278412f, -0.519928f, -0.132116f, -0.414213f, -0.251133f, 0.407798f}},
    {LE_INST_FX_PEDAL, {{LE_IFX_PED_GAIN, 0.5f}, {LE_IFX_PED_DRY_WET, 0.4f}},
     {0.222859f, -0.371218f, -0.211172f, -0.209389f, -0.142402f, 0.208391f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}},
     {0.164705f, -0.184776f, -0.294662f, -0.022091f, -0.046555f, 0.127266f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}, {LE_IFX_OCH_HIGH_QUALITY, 0}},
     {0.164705f, -0.184776f, -0.295108f, -0.022100f, -0.047544f, 0.127277f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 1}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}},
     {0.164705f, -0.184776f, -0.404504f, -0.272003f, 0.013204f, 0.341746f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 0}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}},
     {0.164705f, -0.184776f, -0.323233f, -0.192233f, 0.144631f, 0.279410f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}, {LE_IFX_OCH_FEEDBACK, 0.7f}},
     {0.164705f, -0.184776f, -0.363724f, -0.263239f, -0.079682f, 0.119753f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}, {LE_IFX_OCH_FEEDBACK, 0.7f}, {LE_IFX_OCH_POSITIVE, 0}},
     {0.164705f, -0.184776f, -0.235073f, 0.018162f, -0.022421f, 0.053954f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 3}, {LE_IFX_OCH_TIMES_20, 1}},
     {0.164705f, -0.184776f, 0.190475f, -0.180359f, -0.082197f, 0.180377f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 1500}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 2},
     {LE_IFX_OCH_RATE, 1.3f}, {LE_IFX_OCH_DRY_WET, 1}},
     {0.000000f, 0.000000f, -0.132345f, 0.335318f, -0.183585f, -0.242763f}},
    {LE_INST_FX_OLD_CHORUS, {{LE_IFX_OCH_DELAY_1, 5}, {LE_IFX_OCH_DELAY_2, 9},
     {LE_IFX_OCH_HIGH_PASS, 200}, {LE_IFX_OCH_MODE_2, 2}, {LE_IFX_OCH_AMOUNT, 6.5f},
     {LE_IFX_OCH_RATE, 1.3f}, {LE_IFX_OCH_LINK, 1}},
     {0.164705f, -0.307856f, -0.039293f, -0.047851f, -0.532002f, -0.056277f}},
    {LE_INST_FX_AUTO_PAN, {{LE_IFX_APN_AMOUNT, 1}, {LE_IFX_APN_RATE, 3}},
     {0.168639f, -0.180363f, -0.173563f, -0.086479f, -0.242466f, 0.008522f}},
    {LE_INST_FX_AUTO_PAN, {{LE_IFX_APN_AMOUNT, 0.7f}, {LE_IFX_APN_WAVE, 1}, {LE_IFX_APN_RATE, 3},
     {LE_IFX_APN_SHAPE, 0.6f}},
     {0.099558f, -0.368727f, -0.075806f, -0.281931f, -0.241789f, 0.094143f}},
    {LE_INST_FX_AUTO_PAN, {{LE_IFX_APN_AMOUNT, 1}, {LE_IFX_APN_WAVE, 2}, {LE_IFX_APN_RATE, 5},
     {LE_IFX_APN_PHASE, 90}, {LE_IFX_APN_INVERT, 1}},
     {0.025672f, -0.104962f, -0.022206f, -0.095884f, -0.129470f, 0.221025f}},
    {LE_INST_FX_AUTO_PAN, {{LE_IFX_APN_AMOUNT, 1}, {LE_IFX_APN_SYNC, 1}, {LE_IFX_APN_BEATS, 6}},
     {0.305428f, -0.026904f, -0.236595f, -0.015166f, -0.016405f, 0.264284f}},
    {LE_INST_FX_AUTO_PAN, {{LE_IFX_APN_AMOUNT, 1}, {LE_IFX_APN_WAVE, 1}, {LE_IFX_APN_SYNC, 1},
     {LE_IFX_APN_BEATS, 9}, {LE_IFX_APN_OFFSET, 60}, {LE_IFX_APN_PHASE, 90}},
     {0.212314f, -0.074591f, -0.148541f, -0.022098f, -0.060021f, 0.065492f}},
    {LE_INST_FX_AUTO_PAN, {{LE_IFX_APN_AMOUNT, 1}, {LE_IFX_APN_RATE, 3}, {LE_IFX_APN_SPIN_ON, 1},
     {LE_IFX_APN_SPIN, 0.3f}},
     {0.168639f, -0.190512f, -0.173563f, -0.211217f, -0.242466f, 0.227038f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_PITCH_COARSE, -12}, {LE_IFX_SHF_WINDOW, 0.03f}},
     {0.085419f, 0.044589f, 0.619161f, 0.138836f, 0.718018f, 0.231255f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_PITCH_COARSE, 3}, {LE_IFX_SHF_PITCH_FINE, 0.2f}, {LE_IFX_SHF_WIDE, 1}},
     {0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.536754f, 0.323241f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_LFO_PITCH, 2}},
     {0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.574086f, -0.454308f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}},
     {0.457963f, 0.104969f, 0.653890f, 0.040797f, -0.193540f, 0.360985f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, -350}, {LE_IFX_SHF_SHIFT_FINE, 5},
     {LE_IFX_SHF_WIDE, 1}},
     {0.159232f, -0.045381f, 0.038223f, -0.189183f, 0.209315f, -0.124842f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_LFO_HZ, 200},
     {LE_IFX_SHF_LFO_WAVE, 1}},
     {0.457251f, -0.394198f, 0.007241f, 0.387336f, 0.193551f, 0.120268f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_LFO_HZ, 200},
     {LE_IFX_SHF_LFO_WAVE, 5}, {LE_IFX_SHF_DUTY, 0.5f}},
     {0.456361f, 0.408443f, -0.674517f, 0.400801f, 0.112319f, 0.320821f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_LFO_HZ, 200},
     {LE_IFX_SHF_LFO_WAVE, 7}, {LE_IFX_SHF_SPIN_ON, 1}, {LE_IFX_SHF_SPIN, 0.25f}},
     {-0.133405f, -0.394627f, 0.668790f, 0.121618f, -0.113429f, -0.121424f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_LFO_HZ, 200},
     {LE_IFX_SHF_LFO_WAVE, 6}, {LE_IFX_SHF_LFO_SYNC, 1}, {LE_IFX_SHF_LFO_BEATS, 6}},
     {-0.133056f, -0.202162f, 0.665819f, 0.170626f, 0.020892f, -0.178920f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_LFO_HZ, 200},
     {LE_IFX_SHF_LFO_WAVE, 2}},
     {0.457770f, 0.104971f, 0.611331f, -0.022484f, -0.174979f, -0.060331f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_LFO_HZ, 200},
     {LE_IFX_SHF_LFO_WAVE, 3}},
     {0.457963f, -0.394466f, 0.653890f, 0.130649f, 0.293198f, -0.015226f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_FOLLOW_ON, 1}, {LE_IFX_SHF_FOLLOW_HZ, 300}},
     {0.362934f, 0.413307f, 0.680361f, 0.127123f, -0.251043f, 0.037460f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 2}, {LE_IFX_SHF_RING_COARSE, 300}},
     {-0.188581f, 0.252499f, -0.000372f, -0.004377f, -0.001216f, 0.004056f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 2}, {LE_IFX_SHF_RING_COARSE, 300}, {LE_IFX_SHF_DRIVE_ON, 1},
     {LE_IFX_SHF_DRIVE, 12}},
     {-0.593991f, 0.662714f, -0.001330f, -0.013401f, -0.004786f, 0.012419f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_DRY_WET, 0.5f},
     {LE_IFX_SHF_TONE, 2000}},
     {0.453496f, -0.140830f, 0.208825f, -0.115541f, -0.254768f, 0.467397f}},
    {LE_INST_FX_SHIFTER, {{LE_IFX_SHF_LFO_RATE, 1.3f}, {LE_IFX_SHF_PHASE, 90},
     {LE_IFX_SHF_MODE, 1}, {LE_IFX_SHF_SHIFT_COARSE, 100}, {LE_IFX_SHF_DELAY_ON, 1},
     {LE_IFX_SHF_DELAY_SYNC, 0}, {LE_IFX_SHF_FEEDBACK, 0.8f}, {LE_IFX_SHF_DELAY_TIME, 0.01f}},
     {0.000000f, 0.000000f, 0.424333f, 0.386020f, -0.512530f, -0.032739f}},
  };
  ifx_tones();
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    float v[LE_INST_FX_MAX_PARAMS];
    const int32_t params = le_inst_fx_find(kinds[k].fx)->params;
    CHECK(le_inst_fx_defaults(kinds[k].fx, v, params) == LE_OK);
    for (int i = 0; i < 8 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    ifx_tones_are(kinds[k].fx, v, kinds[k].want, 2e-4f);
  }
}

/* How much of `hz` the left of the output holds over `n` frames from `from`. */
static double ifx_holds(float hz, int32_t from, int32_t n) {
  double c = 0.0, s = 0.0;
  for (int32_t i = 0; i < n; ++i) {
    const double t = 6.283185307179586 * hz * i / 48000.0;
    c += g_ifx_out[0][from + i] * cos(t);
    s += g_ifx_out[0][from + i] * sin(t);
  }
  return 2.0 * sqrt(c * c + s * s) / n;
}

/* After a long pause every pedal starts from where it did at first. */
static void test_instrument_fx_pedal(void) {
  printf("test_instrument_fx_pedal\n");
  float v[LE_IFX_PED_PARAMS];
  for (int type = 0; type < 3; ++type) {
    CHECK(le_inst_fx_defaults(LE_INST_FX_PEDAL, v, LE_IFX_PED_PARAMS) == LE_OK);
    v[LE_IFX_PED_TYPE] = (float)type;
    v[LE_IFX_PED_GAIN] = 0.7f;
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    for (int32_t i = 0; i < 2000; ++i) {
      g_ifx_in[0][i] = g_ifx_in[0][40000 + i] = 0.4f * sinf((float)(i + 1) * 0.05f);
      g_ifx_in[1][i] = g_ifx_in[1][40000 + i] = 0.1f * sinf((float)(i + 1) * 0.09f);
    }
    ifx_run(LE_INST_FX_PEDAL, v, NULL, 48000, 48000, 64, 0.0f, g_ifx_out);
    CHECK(ifx_peak(g_ifx_out, 2000) > 0.05f);
    CHECK(g_ifx_out[0][39999] == 0.0f && g_ifx_out[1][39999] == 0.0f);
    float apart = 0.0f;
    for (int32_t i = 0; i < 4000; ++i) {
      apart = fmaxf(apart, fabsf(g_ifx_out[i % 2][i / 2] - g_ifx_out[i % 2][40000 + i / 2]));
    }
    CHECK(apart < 1e-4f);
  }
}

static void test_instrument_fx_auto_pan(void) {
  printf("test_instrument_fx_auto_pan\n");
  enum { N = 48000, APN = LE_INST_FX_AUTO_PAN };
  float v[LE_IFX_APN_PARAMS];
  for (int c = 0; c < 2; ++c) {
    for (int32_t i = 0; i < N; ++i) g_ifx_in[c][i] = 1.0f;
  }
  /* half a cycle apart, the sides add up to the whole; together they match */
  for (int together = 0; together < 2; ++together) {
    CHECK(le_inst_fx_defaults(APN, v, LE_IFX_APN_PARAMS) == LE_OK);
    v[LE_IFX_APN_AMOUNT] = 1.0f;
    v[LE_IFX_APN_RATE] = 4.0f;
    if (together) v[LE_IFX_APN_PHASE] = 0.0f;
    ifx_run(APN, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    float lo = 1.0f, hi = 0.0f;
    for (int32_t i = 480; i < N; ++i) {
      const float l = g_ifx_out[0][i], r = g_ifx_out[1][i];
      CHECK(fabsf(together ? l - r : l + r - 1.0f) < 1e-3f);
      lo = fminf(lo, l);
      hi = fmaxf(hi, l);
    }
    CHECK(lo < 0.01f && hi > 0.99f);
  }
  /* switched off, the wave stands in the middle */
  v[LE_IFX_APN_LFO_ON] = 0.0f;
  ifx_run(APN, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][N - 1] - 0.5f) < 1e-6f && fabsf(g_ifx_out[1][N - 1] - 0.5f) < 1e-6f);
  /* at the tempo a beat's cycle comes round every beat */
  v[LE_IFX_APN_LFO_ON] = v[LE_IFX_APN_SYNC] = 1.0f;
  v[LE_IFX_APN_BEATS] = 9.0f;
  for (int fast = 0; fast < 2; ++fast) {
    ifx_run(APN, v, NULL, 48000, N, 64, fast ? 240.0f : 120.0f, g_ifx_out);
    const int32_t beat = fast ? 12000 : 24000;
    for (int32_t i = 960; i < N - beat; i += 7) {
      CHECK(fabsf(g_ifx_out[0][i] - g_ifx_out[0][i + beat]) < 0.01f);
    }
    CHECK(fabsf(g_ifx_out[0][4000] - g_ifx_out[0][4000 + beat / 2]) > 0.3f);
  }
  /* the random wave moves, further apart the wider it is */
  double apart[2];
  for (int wide = 0; wide < 2; ++wide) {
    CHECK(le_inst_fx_defaults(APN, v, LE_IFX_APN_PARAMS) == LE_OK);
    v[LE_IFX_APN_AMOUNT] = 1.0f;
    v[LE_IFX_APN_RATE] = 10.0f;
    v[LE_IFX_APN_WAVE] = 3.0f;
    v[LE_IFX_APN_WIDTH] = (float)wide;
    ifx_run(APN, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    apart[wide] = 0.0;
    float lo = 1.0f, hi = 0.0f;
    for (int32_t i = 480; i < N; ++i) {
      apart[wide] += fabs((double)g_ifx_out[0][i] - g_ifx_out[1][i]) / N;
      lo = fminf(lo, g_ifx_out[0][i]);
      hi = fmaxf(hi, g_ifx_out[0][i]);
    }
    CHECK(lo >= 0.0f && hi <= 1.0f && hi - lo > 0.3f);
  }
  CHECK(apart[0] < 1e-6 && apart[1] > 0.1);
}

static void test_instrument_fx_shifter(void) {
  printf("test_instrument_fx_shifter\n");
  enum { N = 48000, SHF = LE_INST_FX_SHIFTER };
  float v[LE_IFX_SHF_PARAMS];
  for (int c = 0; c < 2; ++c) {
    for (int32_t i = 0; i < N; ++i) {
      g_ifx_in[c][i] = 0.5f * (float)sin(6.283185307179586 * 1000.0 * i / 48000.0);
    }
  }
  /* an octave up, a hundred hertz up, and both sides of the tone */
  static const struct {
    float mode, there, other;
  } kinds[] = {{0, 2000, 1000}, {1, 1100, 900}, {2, 700, 1000}, {2, 1300, 1000}};
  for (int k = 0; k < 4; ++k) {
    CHECK(le_inst_fx_defaults(SHF, v, LE_IFX_SHF_PARAMS) == LE_OK);
    v[LE_IFX_SHF_MODE] = kinds[k].mode;
    v[LE_IFX_SHF_PITCH_COARSE] = 12.0f;
    v[LE_IFX_SHF_SHIFT_COARSE] = 100.0f;
    v[LE_IFX_SHF_RING_COARSE] = 300.0f;
    ifx_run(SHF, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(ifx_holds(kinds[k].there, N / 2, N / 2) > 0.2);
    CHECK(ifx_holds(kinds[k].other, N / 2, N / 2) < 0.02);
  }
  /* a click comes back a delay later, and again by the feedback */
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int32_t i = 0; i < 240; ++i) g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f;
  CHECK(le_inst_fx_defaults(SHF, v, LE_IFX_SHF_PARAMS) == LE_OK);
  v[LE_IFX_SHF_MODE] = 1.0f;
  v[LE_IFX_SHF_DELAY_ON] = 1.0f;
  v[LE_IFX_SHF_DELAY_BEATS] = 6.0f; /* an eighth */
  v[LE_IFX_SHF_FEEDBACK] = 0.5f;
  ifx_run(SHF, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  const double first = ifx_energy(g_ifx_out, 11900, 13900), second = ifx_energy(g_ifx_out, 23900, 25900);
  CHECK(ifx_energy(g_ifx_out, 0, 11900) < 1e-9);
  CHECK(first > 10.0 && second > 0.15 * first && second < 0.35 * first);
  /* and from the first note on at the tempo there is */
  ifx_run(SHF, v, NULL, 48000, N, 64, 80.0f, g_ifx_out);
  CHECK(ifx_energy(g_ifx_out, 0, 17900) < 1e-9);
  CHECK(ifx_energy(g_ifx_out, 17900, 19900) > 0.9 * first);
  /* a random wave moves the pitch, whatever its rate */
  for (int wave = 8; wave < 10; ++wave) {
    CHECK(le_inst_fx_defaults(SHF, v, LE_IFX_SHF_PARAMS) == LE_OK);
    v[LE_IFX_SHF_LFO_WAVE] = (float)wave;
    v[LE_IFX_SHF_LFO_PITCH] = 12.0f;
    v[LE_IFX_SHF_LFO_RATE] = 50.0f;
    v[LE_IFX_SHF_RANDOM_WIDTH] = 1.0f;
    ifx_burst(N);
    ifx_run(SHF, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(ifx_peak(g_ifx_out, N) < 2.0f && ifx_energy(g_ifx_out, 0, N) > 1.0);
  }
}

static void ifx_echo_plain(float* v, float seconds) {
  CHECK(le_inst_fx_defaults(LE_INST_FX_ECHO, v, LE_IFX_ECHO_PARAMS) == LE_OK);
  v[LE_IFX_ECHO_DRY_WET] = 1.0f;
  v[LE_IFX_ECHO_FILTER_ON] = v[LE_IFX_ECHO_SYNC_L] = 0.0f;
  v[LE_IFX_ECHO_TIME_L] = seconds;
}

static void test_instrument_fx_echo(void) {
  printf("test_instrument_fx_echo\n");
  enum { N = 48000, EC = LE_INST_FX_ECHO };
  float v[LE_IFX_ECHO_PARAMS], then[LE_IFX_ECHO_PARAMS];
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][10] = 1.0f;
  /* 0.1 s; each repeat halves and passes the saturator */
  for (int glides = 0; glides < 2; ++glides) {
    ifx_echo_plain(v, 0.1f);
    v[LE_IFX_ECHO_REPITCH] = (float)glides;
    ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(fabsf(g_ifx_out[0][4810] - 0.84883f) < 0.01f);
    CHECK(fabsf(g_ifx_out[0][9610] - 0.41f) < 0.03f);
    CHECK(ifx_energy(g_ifx_out, 0, 4800) < 1e-6 && g_ifx_out[1][4810] == 0.0f);
  }
  /* turned over, and across: the sum on the left, then whole on the right */
  v[LE_IFX_ECHO_INVERT] = 1.0f;
  ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(g_ifx_out[0][4810] > 0.8f && g_ifx_out[0][9610] < -0.35f);
  v[LE_IFX_ECHO_INVERT] = 0.0f;
  v[LE_IFX_ECHO_CHANNELS] = 1.0f;
  ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(g_ifx_out[0][4810] > 0.6f && fabsf(g_ifx_out[1][4810]) < 1e-6f);
  CHECK(g_ifx_out[1][9610] > 0.5f && fabsf(g_ifx_out[0][9610]) < 1e-6f);
  /* an eighth follows the tempo: 12000 frames at 120, 16000 at 90 */
  CHECK(le_inst_fx_defaults(EC, v, LE_IFX_ECHO_PARAMS) == LE_OK);
  v[LE_IFX_ECHO_FILTER_ON] = 0.0f;
  v[LE_IFX_ECHO_DRY_WET] = 1.0f;
  ifx_run(EC, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  CHECK(g_ifx_out[0][12010] > 0.8f);
  ifx_run(EC, v, NULL, 48000, N, 64, 90.0f, g_ifx_out);
  CHECK(g_ifx_out[0][16010] > 0.8f && fabsf(g_ifx_out[0][12010]) < 1e-6f);

  /* the filters: high-pass, low-pass and resonances, then dB at 100 Hz to 10 kHz */
  static const struct { float set[4]; double level[5]; } kinds[] = {
      {{50, 0, 5000, 0}, {-2.06, -0.24, -0.40, -1.25, -15.51}},
      {{1000, 0, 20000, 0}, {-40.38, -14.22, -6.20, -2.05, -0.49}},
      {{1000, 0.3f, 20000, 0}, {-35.34, -9.10, 0.81, 3.02, -0.36}},
      {{20, 0, 1000, 0.3f}, {-0.27, 3.21, 1.08, -8.69, -37.45}},
  };
  static const float hz[5] = {100, 500, 1000, 2000, 10000};
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    ifx_echo_plain(v, 0.01f);
    v[LE_IFX_ECHO_FILTER_ON] = 1.0f;
    v[LE_IFX_ECHO_FEEDBACK] = 0.0f;
    v[LE_IFX_ECHO_INPUT] = -20.0f; /* what ifx_level plays, at 0.01 */
    v[LE_IFX_ECHO_HIGH_PASS] = kinds[k].set[0];
    v[LE_IFX_ECHO_HIGH_PASS_RES] = kinds[k].set[1];
    v[LE_IFX_ECHO_LOW_PASS] = kinds[k].set[2];
    v[LE_IFX_ECHO_LOW_PASS_RES] = kinds[k].set[3];
    for (int i = 0; i < 5; ++i) {
      CHECK(fabs(ifx_level(EC, v, hz[i]) + 20.0 - kinds[k].level[i]) < 0.1);
    }
  }

  /* the gate keeps what is quiet out; the ducking holds the wet sound down */
  ifx_echo_plain(v, 0.01f);
  v[LE_IFX_ECHO_FEEDBACK] = 0.0f;
  const double open = ifx_level(EC, v, 1000.0f);
  v[LE_IFX_ECHO_GATE_ON] = 1.0f;
  v[LE_IFX_ECHO_GATE_THRESHOLD] = -10.0f;
  CHECK(ifx_level(EC, v, 1000.0f) < -100.0);
  v[LE_IFX_ECHO_GATE_THRESHOLD] = -40.0f;
  CHECK(fabs(ifx_level(EC, v, 1000.0f) - open) < 0.01);
  v[LE_IFX_ECHO_DUCK_ON] = 1.0f;
  v[LE_IFX_ECHO_DUCK_THRESHOLD] = -40.0f; /* 20 dB over at its peaks: up to 16 dB down */
  const double ducked = ifx_level(EC, v, 1000.0f) - open;
  if (!(ducked > -16.0 && ducked < -12.0)) printf("  ducked %g\n", ducked);
  CHECK(ducked > -16.0 && ducked < -12.0);

  /* the reverb rings past the last repeat, wherever it sits */
  ifx_burst(N);
  ifx_echo_plain(v, 0.01f);
  v[LE_IFX_ECHO_FEEDBACK] = 0.0f;
  ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_energy(g_ifx_out, N / 5, N) == 0.0);
  for (int place = 0; place < 3; ++place) {
    v[LE_IFX_ECHO_REVERB] = 1.0f;
    v[LE_IFX_ECHO_REVERB_PLACE] = (float)place;
    ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(ifx_energy(g_ifx_out, N / 5, N) > 0.1);
  }

  /* the hiss needs no sound to start and sits at its levels, 18 dB under
   * full; shut in by the gate it is silent */
  static const double kinds_of_noise[5] = {-23.5, -25.3, -8.5, -15.7, -12.5};
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int k = 0; k < 5; ++k) {
    ifx_echo_plain(v, 0.01f);
    v[LE_IFX_ECHO_FEEDBACK] = 0.0f;
    v[LE_IFX_ECHO_NOISE_ON] = 1.0f;
    v[LE_IFX_ECHO_NOISE] = 0.7f;
    v[LE_IFX_ECHO_NOISE_TYPE] = (float)k * 0.25f;
    ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    const double level = 10.0 * log10(ifx_energy(g_ifx_out, N / 4, N) / (1.5 * (double)N));
    if (!(fabs(level + 18.0 - kinds_of_noise[k]) < 1.5)) printf("  noise %d: %g\n", k, level + 18.0);
    CHECK(fabs(level + 18.0 - kinds_of_noise[k]) < 1.5);
  }
  v[LE_IFX_ECHO_GATE_ON] = 1.0f;
  ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);

  /* wobble and a random modulation bend what plays, the same every time */
  ifx_level(EC, v, 440.0f);
  for (int k = 0; k < 2; ++k) {
    ifx_echo_plain(v, 0.1f);
    ifx_run(EC, v, NULL, 48000, N, 64, 0.0f, g_ifx_ref);
    memcpy(then, v, sizeof(then));
    if (k == 0) {
      then[LE_IFX_ECHO_WOBBLE_ON] = 1.0f;
      then[LE_IFX_ECHO_WOBBLE] = 0.5f;
    } else {
      then[LE_IFX_ECHO_MOD_WAVE] = 5.0f;
      then[LE_IFX_ECHO_MOD_TIME] = 0.4f;
    }
    ifx_run(EC, then, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    double apart = 0.0;
    for (int32_t i = 0; i < N; ++i) apart += fabs((double)(g_ifx_out[0][i] - g_ifx_ref[0][i]));
    CHECK(apart > 1.0 && ifx_peak(g_ifx_out, N) < 1.0f);
  }

  /* eight silent seconds after its last repeat it sleeps, and what comes
   * next plays as the first sound did */
  static le_fx_slot s;
  static float l[IFX_LONG], r[IFX_LONG];
  const int32_t fx = EC;
  ifx_echo_plain(v, 0.1f);
  v[LE_IFX_ECHO_MOD_TIME] = 0.3f;
  CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
  for (int turn = 0; turn < 14; ++turn) {
    memset(l, 0, sizeof(l));
    memset(r, 0, sizeof(r));
    if (turn == 1 || turn == 13) l[0] = r[0] = 0.8f;
    le_fx_slot_process(&s, l, r, IFX_LONG, &(le_inst_beat){.bpm = 120.0f});
    if (turn == 1) memcpy(g_ifx_ref[0], l, sizeof(l));
    if (turn == 12) CHECK(l[0] == 0.0f && l[IFX_LONG - 1] == 0.0f);
  }
  CHECK(memcmp(g_ifx_ref[0], l, sizeof(l)) == 0 && l[0] == 0.0f);
  le_fx_slot_clear(&s);
}

static void test_instrument_fx_chorus(void) {
  printf("test_instrument_fx_chorus\n");
  enum { N = 24000 };
  float v[LE_IFX_CHO_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_CHORUS, v, LE_IFX_CHO_PARAMS) == LE_OK);
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][0] = 1.0f;
  /* Vibrato is all wet, and at no depth one frame late */
  v[LE_IFX_CHO_MODE] = 2.0f;
  v[LE_IFX_CHO_AMOUNT] = v[LE_IFX_CHO_DRY_WET] = 0.0f;
  ifx_run(LE_INST_FX_CHORUS, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(g_ifx_out[0][0] == 0.0f && fabsf(g_ifx_out[0][1] - 1.0f) < 1e-6f);
  /* Ensemble's voices are 13.6 ms late, the mono sound at a quarter */
  v[LE_IFX_CHO_MODE] = 1.0f;
  v[LE_IFX_CHO_DRY_WET] = 1.0f;
  ifx_run(LE_INST_FX_CHORUS, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][653] + g_ifx_out[0][652] - 0.5f) < 0.05f);
  CHECK(fabsf(g_ifx_out[0][653] - g_ifx_out[1][653]) < 1e-6f);
  CHECK(ifx_energy(g_ifx_out, 0, 640) < 1e-9);
  /* feedback repeats it, its sign turned round with Invert */
  v[LE_IFX_CHO_FEEDBACK] = 0.9f;
  ifx_run(LE_INST_FX_CHORUS, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  v[LE_IFX_CHO_INVERT] = 1.0f;
  ifx_run(LE_INST_FX_CHORUS, v, NULL, 48000, N, 64, 0.0f, g_ifx_ref);
  CHECK(g_ifx_out[0][1306] > 0.05f && g_ifx_ref[0][1306] < -0.05f);
  /* fully dry it passes the sound */
  ifx_burst(N);
  v[LE_IFX_CHO_DRY_WET] = 0.0f;
  ifx_run(LE_INST_FX_CHORUS, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  int same = 1;
  for (int32_t i = 0; i < N; ++i) same &= fabsf(g_ifx_out[0][i] - g_ifx_in[0][i]) < 1e-5f;
  CHECK(same);
  /* silence in, silence out, warm or not; and a sound after a rest plays as
   * the first did, the oscillator from its start */
  v[LE_IFX_CHO_FEEDBACK] = 0.0f;
  v[LE_IFX_CHO_AMOUNT] = v[LE_IFX_CHO_DRY_WET] = v[LE_IFX_CHO_WARMTH] = 1.0f;
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int32_t i = 0; i < 500; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.3f * sinf((float)i * 0.1f + 0.5f);
    g_ifx_in[0][i + 18000] = g_ifx_in[1][i + 18000] = g_ifx_in[0][i];
  }
  ifx_run(LE_INST_FX_CHORUS, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_energy(g_ifx_out, 0, 3000) > 1.0);
  CHECK(memcmp(g_ifx_out[0], g_ifx_out[0] + 18000, sizeof(float) * 3000) == 0);
  CHECK(g_ifx_out[0][17999] == 0.0f);
}

static void test_instrument_fx_phaser(void) {
  printf("test_instrument_fx_phaser\n");
  enum { N = 48000 };
  float v[LE_IFX_PHA_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_PHASER, v, LE_IFX_PHA_PARAMS) == LE_OK);
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][0] = 1.0f;
  /* Doubler standing still: half at once, half its time and a frame later */
  v[LE_IFX_PHA_AMOUNT] = 0.0f;
  v[LE_IFX_PHA_SAFE_BASS] = 5.0f;
  v[LE_IFX_PHA_MODE] = 2.0f;
  v[LE_IFX_PHA_DOUBLER_TIME] = 0.1f;
  ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][0] - 0.5f) < 1e-3f && fabsf(g_ifx_out[0][4801] - 0.5f) < 0.05f);
  CHECK(ifx_peak(g_ifx_out, N) < 0.51f && g_ifx_out[1][4801] == 0.0f);
  /* turned round, the late half is */
  v[LE_IFX_PHA_INVERT] = 1.0f;
  ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][0] - 0.5f) < 1e-3f && fabsf(g_ifx_out[0][4801] + 0.5f) < 0.05f);
  v[LE_IFX_PHA_INVERT] = 0.0f;
  /* Phaser standing still cuts the frequency its notch is at, not the rest:
   * one stage has it at the centre, and the lows go round it */
  v[LE_IFX_PHA_MODE] = 0.0f;
  v[LE_IFX_PHA_STAGES] = 1.0f;
  static const float hz[3] = {1000.0f, 100.0f, 10000.0f};
  for (int k = 0; k < 3; ++k) {
    for (int32_t i = 0; i < N; ++i) {
      g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f * sinf((float)i * 6.2831855f * hz[k] / 48000.0f);
    }
    ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    const double level =
        10.0 * log10(ifx_energy(g_ifx_out, N / 2, N) / ifx_energy(g_ifx_in, N / 2, N));
    CHECK(k == 0 ? level < -30.0 : level > -1.5);
  }
  /* every wave moves it, each its own way and within bounds, and a synced
   * one follows the tempo */
  v[LE_IFX_PHA_AMOUNT] = 1.0f;
  v[LE_IFX_PHA_SYNC] = 0.0f;
  v[LE_IFX_PHA_RATE] = 4.0f;
  v[LE_IFX_PHA_FEEDBACK] = 0.5f;
  float before = 0.0f;
  for (int w = 0; w < 10; ++w) {
    v[LE_IFX_PHA_WAVE] = (float)w;
    ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(ifx_peak(g_ifx_out, N) < 2.0f && ifx_energy(g_ifx_out, 0, N) > 10.0);
    CHECK(g_ifx_out[0][9000] != before);
    before = g_ifx_out[0][9000];
  }
  v[LE_IFX_PHA_WAVE] = 1.0f;
  v[LE_IFX_PHA_SYNC] = 1.0f;
  v[LE_IFX_PHA_SYNCED] = 8.0f; /* half a bar: 1 Hz at 120, 0.5 at 60 */
  ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 60.0f, g_ifx_ref);
  CHECK(memcmp(g_ifx_out[0], g_ifx_ref[0], sizeof(float) * N) != 0);
  ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 0.0f, g_ifx_ref); /* none is 120 */
  CHECK(memcmp(g_ifx_out[0], g_ifx_ref[0], sizeof(float) * N) == 0);
  /* silence in, silence out */
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  v[LE_IFX_PHA_WARMTH] = 1.0f;
  ifx_run(LE_INST_FX_PHASER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
}

static void test_instrument_fx_limiter(void) {
  printf("test_instrument_fx_limiter\n");
  enum { N = 24000 };
  float v[LE_IFX_LIM_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_LIMITER, v, LE_IFX_LIM_PARAMS) == LE_OK);
  /* under the ceiling the sound passes, its look-ahead late */
  ifx_burst(N);
  static const int32_t late[3][2] = {{64, 128}, {64, 64}, {70, 134}};
  for (int la = 0; la < 3; ++la) {
    for (int k = 0; k < 6; ++k) {
      v[LE_IFX_LIM_LOOKAHEAD] = (float)la;
      v[LE_IFX_LIM_MODE] = (float)(k / 2);
      v[LE_IFX_LIM_ROUTING] = (float)(k % 2);
      v[LE_IFX_LIM_GAIN] = -20.0f;
      ifx_run(LE_INST_FX_LIMITER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
      const int32_t by = late[k / 2][k % 2] + (64 << la) - 64;
      int same = 1;
      for (int32_t i = by; i < N; ++i) {
        same &= fabsf(g_ifx_out[0][i] - 0.1f * g_ifx_in[0][i - by]) < 1e-4f &&
                fabsf(g_ifx_out[1][i] - 0.1f * g_ifx_in[1][i - by]) < 1e-4f;
      }
      CHECK(same);
      /* pushed far over, it never passes the ceiling, and comes close, less
       * so when it counts what is between the samples */
      v[LE_IFX_LIM_GAIN] = 24.0f;
      v[LE_IFX_LIM_CEILING] = -6.0f;
      ifx_run(LE_INST_FX_LIMITER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
      const float peak = ifx_peak(g_ifx_out, N);
      CHECK(peak < 0.50119f * 1.001f && peak > (k / 2 == 2 ? 0.3f : 0.4f));
      v[LE_IFX_LIM_CEILING] = -0.3f;
    }
  }
  /* Maximize brings what it holds under the threshold up to the output */
  CHECK(le_inst_fx_defaults(LE_INST_FX_LIMITER, v, LE_IFX_LIM_PARAMS) == LE_OK);
  v[LE_IFX_LIM_MAXIMIZE] = 1.0f;
  v[LE_IFX_LIM_THRESHOLD] = -20.0f;
  ifx_run(LE_INST_FX_LIMITER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) <= 1.0f && ifx_peak(g_ifx_out, N) > 0.9f);
  /* after a peak the gain comes back with the release, in each way it can */
  CHECK(le_inst_fx_defaults(LE_INST_FX_LIMITER, v, LE_IFX_LIM_PARAMS) == LE_OK);
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = (i < 2400 ? 4.0f : 0.1f) * (i % 2 == 0 ? 1.0f : -1.0f);
  }
  v[LE_IFX_LIM_RELEASE] = 50.0f;
  for (int k = 0; k < 4; ++k) {
    v[LE_IFX_LIM_AUTO_RELEASE] = (float)(k / 2);
    v[LE_IFX_LIM_LEGACY] = (float)(k % 2);
    ifx_run(LE_INST_FX_LIMITER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(fabsf(g_ifx_out[0][2700]) < 0.09f);
    CHECK(fabsf(g_ifx_out[0][N - 1]) > (k < 2 ? 0.099f : 0.07f));
  }
  /* silence in, silence out */
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  ifx_run(LE_INST_FX_LIMITER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
}

static void test_instrument_fx_reverb(void) {
  printf("test_instrument_fx_reverb\n");
  enum { N = 48000 };
  float v[LE_IFX_REVERB_PARAMS], held[LE_IFX_REVERB_PARAMS];
  ifx_burst(N);
  CHECK(le_inst_fx_defaults(LE_INST_FX_REVERB, v, LE_IFX_REVERB_PARAMS) == LE_OK);
  v[LE_IFX_REVERB_DRY_WET] = 1.0f;
  for (int q = 0; q < 4; ++q) {
    v[LE_IFX_REVERB_DENSITY] = (float)q;
    /* it rings on after the burst, on both sides, and fades with its decay */
    v[LE_IFX_REVERB_DECAY] = 600.0f;
    ifx_run(LE_INST_FX_REVERB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    const double early = ifx_energy(g_ifx_out, 9600, 14400);
    const double late = ifx_energy(g_ifx_out, 24000, 28800);
    const double drop = 10.0 * log10(early / late); /* over 0.3 s of a 0.6 s decay */
    CHECK(early > 1e-4 && drop > 25.0 && drop < 50.0);
    v[LE_IFX_REVERB_DECAY] = 6000.0f;
    ifx_run(LE_INST_FX_REVERB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(10.0 * log10(ifx_energy(g_ifx_out, 9600, 14400) /
                       ifx_energy(g_ifx_out, 24000, 28800)) < 12.0);
    /* frozen half way, it keeps its level */
    memcpy(held, v, sizeof(held));
    held[LE_IFX_REVERB_FREEZE] = 1.0f;
    ifx_run(LE_INST_FX_REVERB, v, held, 48000, N, 64, 0.0f, g_ifx_out);
    const double level = 10.0 * log10(ifx_energy(g_ifx_out, 28800, 36000) /
                                      ifx_energy(g_ifx_out, 40800, 48000));
    CHECK(fabs(level) < 1.5);
  }
  /* silence in, silence out: it sleeps, and dry it passes the sound */
  v[LE_IFX_REVERB_DRY_WET] = 0.0f;
  ifx_run(LE_INST_FX_REVERB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(memcmp(g_ifx_out[0], g_ifx_in[0], sizeof(float) * N) == 0);
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  v[LE_IFX_REVERB_DRY_WET] = 1.0f;
  ifx_run(LE_INST_FX_REVERB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
}

/* A setting of an effect, and more of them with what the tones then come out
 * as; parameter 0 is On, and ends a list. */
typedef struct ifx_setting {
  int32_t p;
  float to;
} ifx_setting;

typedef struct ifx_kind {
  ifx_setting set[12];
  float want[6];
} ifx_kind;

static void ifx_kinds_are(int32_t fx, const ifx_setting* all, const ifx_kind* kinds, size_t n) {
  ifx_tones();
  for (size_t k = 0; k < n; ++k) {
    float v[LE_INST_FX_MAX_PARAMS];
    CHECK(le_inst_fx_defaults(fx, v, le_inst_fx_find(fx)->params) == LE_OK);
    for (const ifx_setting* s = all; s->p != 0; ++s) v[s->p] = s->to;
    for (int i = 0; i < 12 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    ifx_tones_are(fx, v, kinds[k].want, 2e-4f);
  }
}

static void test_instrument_fx_auto_filter(void) {
  printf("test_instrument_fx_auto_filter\n");
  enum { N = 48000, AFL = LE_INST_FX_AUTO_FILTER };
  static const ifx_setting all[] = {{LE_IFX_AFL_FREQUENCY, 900}, {LE_IFX_AFL_RESONANCE, 0.6f},
                                    {LE_IFX_AFL_MORPH, 0.3f}, {LE_IFX_AFL_DRIVE, 0.2f},
                                    {LE_IFX_AFL_LFO_HZ, 1.3f}, {0, 0}};
  static const ifx_kind kinds[] = {
    {{{LE_IFX_AFL_TYPE, 0}},
     {0.825892f, -0.677884f, -0.209021f, -1.196713f, -0.977153f, 1.196713f}},
    {{{LE_IFX_AFL_TYPE, 1}, {LE_IFX_AFL_STEEP, 0}},
     {0.424140f, 0.184488f, 0.017681f, 0.008417f, 0.015261f, -0.008417f}},
    {{{LE_IFX_AFL_TYPE, 2}},
     {-0.150412f, 0.040786f, 0.032958f, 0.157935f, 0.089866f, -0.157935f}},
    {{{LE_IFX_AFL_TYPE, 3}},
     {1.083070f, -0.525637f, -0.409325f, -0.898899f, -1.071137f, 0.898899f}},
    {{{LE_IFX_AFL_TYPE, 4}, {LE_IFX_AFL_MORPH_SLOPE, 0}},
     {0.253857f, -0.494460f, -0.251705f, -0.370752f, -0.200997f, 0.370752f}},
    {{{LE_IFX_AFL_TYPE, 4}, {LE_IFX_AFL_MORPH_SLOPE, 1}},
     {-0.064419f, -0.648785f, -0.403486f, -0.108143f, 0.009836f, 0.108143f}},
    {{{LE_IFX_AFL_TYPE, 4}, {LE_IFX_AFL_MORPH_SLOPE, 3}},
     {0.034674f, -0.008309f, -0.118236f, 0.154606f, -0.019560f, -0.154606f}},
    {{{LE_IFX_AFL_TYPE, 5}, {LE_IFX_AFL_DJ_CONTROL, 0.4f}},
     {0.028762f, -0.260373f, -0.217725f, 1.796933f, 0.138789f, -1.796885f}},
    {{{LE_IFX_AFL_TYPE, 5}, {LE_IFX_AFL_DJ_CONTROL, -0.4f}},
     {0.213605f, -0.982535f, -0.574371f, -0.912036f, -0.525472f, 0.912036f}},
    {{{LE_IFX_AFL_TYPE, 6}},
     {0.928388f, 0.053886f, -0.020927f, -0.746877f, -0.923925f, 0.746877f}},
    {{{LE_IFX_AFL_FREQUENCY, 9000}, {LE_IFX_AFL_TYPE, 7}},
     {0.629890f, -0.941652f, -0.299086f, -0.893328f, -0.469234f, 0.893328f}},
    {{{LE_IFX_AFL_TYPE, 8}},
     {0.100934f, -0.831333f, -0.788446f, -0.733550f, 0.093552f, 0.731234f}},
    {{{LE_IFX_AFL_DRIVE, 0}, {LE_IFX_AFL_TYPE, 9}, {LE_IFX_AFL_PITCH, 3},
      {LE_IFX_AFL_FORMANT, 0.4f}},
     {-0.068983f, -0.246569f, -0.266272f, 0.165592f, -0.030707f, -0.169620f}},
    {{{LE_IFX_AFL_CIRCUIT, 2}},
     {0.886429f, -0.498217f, -0.076792f, -0.965169f, -1.052994f, 0.963080f}},
    {{{LE_IFX_AFL_CIRCUIT, 2}, {LE_IFX_AFL_TYPE, 1}, {LE_IFX_AFL_STEEP, 0}},
     {0.438968f, 0.064884f, -0.021837f, 0.107730f, -0.006955f, -0.107774f}},
    {{{LE_IFX_AFL_CIRCUIT, 2}, {LE_IFX_AFL_TYPE, 4}},
     {-0.162808f, -0.212997f, -0.213425f, -0.044021f, 0.036117f, 0.039728f}},
    {{{LE_IFX_AFL_CIRCUIT, 3}},
     {0.772723f, -0.692360f, -0.273616f, -1.068766f, -1.008448f, 1.051114f}},
    {{{LE_IFX_AFL_CIRCUIT, 3}, {LE_IFX_AFL_TYPE, 1}},
     {0.431965f, 0.034632f, -0.144232f, 0.002584f, -0.177369f, -0.002330f}},
    {{{LE_IFX_AFL_LFO_HZ, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_WAVE, 0},
      {LE_IFX_AFL_LFO_PHASE, 90}},
     {0.820918f, -0.893135f, -0.647709f, -0.910328f, -1.619946f, 1.078188f}},
    {{{LE_IFX_AFL_LFO_HZ, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_WAVE, 1},
      {LE_IFX_AFL_LFO_BEND, 0.5f}},
     {0.780585f, -0.790887f, -0.444063f, -0.955766f, -1.783709f, 0.710675f}},
    {{{LE_IFX_AFL_LFO_HZ, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_WAVE, 2},
      {LE_IFX_AFL_LFO_BEND, -0.5f}},
     {0.825656f, -0.681753f, -0.298419f, -1.019426f, -0.917133f, 0.920818f}},
    {{{LE_IFX_AFL_LFO_HZ, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_WAVE, 3},
      {LE_IFX_AFL_LFO_SPIN_ON, 1}, {LE_IFX_AFL_LFO_SPIN, 0.3f}},
     {-0.178302f, -0.893259f, -1.237058f, -0.867506f, -1.106991f, -2.004526f}},
    {{{LE_IFX_AFL_LFO_HZ, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_WAVE, 5},
      {LE_IFX_AFL_LFO_TIME, 1}, {LE_IFX_AFL_LFO_SECONDS, 0.12f}},
     {-0.085108f, -0.892621f, -0.916389f, -0.891661f, -0.950917f, 1.008429f}},
    {{{LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_TIME, 2}, {LE_IFX_AFL_LFO_BEATS, 12},
      {LE_IFX_AFL_LFO_QUANTIZE, 1}, {LE_IFX_AFL_LFO_STEPS, 5}},
     {0.825892f, -0.677884f, -0.209021f, -1.196713f, -1.078043f, 0.873961f}},
    {{{LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_TIME, 5}, {LE_IFX_AFL_LFO_BEATS, 12},
      {LE_IFX_AFL_LFO_QUANTIZE, 1}, {LE_IFX_AFL_LFO_STEPS, 5}, {LE_IFX_AFL_LFO_SIXTEENTHS, 1},
      {LE_IFX_AFL_LFO_OFFSET, 90}},
     {-0.178302f, -0.893259f, -1.237058f, -0.867506f, -0.915072f, 0.945079f}},
    {{{LE_IFX_AFL_LFO_AMOUNT, 0.2f}, {LE_IFX_AFL_LFO_TIME, 3}, {LE_IFX_AFL_LFO_BEATS, 12},
      {LE_IFX_AFL_LFO_QUANTIZE, 2}, {LE_IFX_AFL_LFO_STEPS, 5}, {LE_IFX_AFL_LFO_GRID, -6}},
     {0.825892f, -0.677884f, -0.209021f, -1.196713f, -1.100434f, 0.870006f}},
    {{{LE_IFX_AFL_ENV_AMOUNT, 0.3f}, {LE_IFX_AFL_ATTACK, 0.002f}, {LE_IFX_AFL_RELEASE, 0.1f}},
     {0.637297f, -0.954992f, -0.773716f, -0.899586f, -0.981474f, 0.901673f}},
    {{{LE_IFX_AFL_ENV_AMOUNT, -0.3f}, {LE_IFX_AFL_HOLD, 0}},
     {0.973047f, -0.193435f, 0.487031f, -1.497694f, -1.670622f, 1.340284f}},
    {{{LE_IFX_AFL_ENV_AMOUNT, 0.3f}, {LE_IFX_AFL_ENV_HELD, 1}, {LE_IFX_AFL_ENV_GRID, -6}},
     {0.825892f, -0.677884f, -0.209021f, -1.196713f, -0.997795f, 0.898150f}},
    {{{LE_IFX_AFL_ENV_AMOUNT, 0.3f}, {LE_IFX_AFL_KEY_EQ, 1}, {LE_IFX_AFL_KEY_MODE, 4},
      {LE_IFX_AFL_KEY_FREQUENCY, 300}, {LE_IFX_AFL_KEY_Q, 2}, {LE_IFX_AFL_KEY_MONO, 0}},
     {0.695125f, -0.871602f, -1.280745f, -0.852581f, -1.083299f, 0.852955f}},
    {{{LE_IFX_AFL_ENV_AMOUNT, 0.3f}, {LE_IFX_AFL_KEY_EQ, 1}, {LE_IFX_AFL_KEY_MODE, 1},
      {LE_IFX_AFL_KEY_GAIN, 9}, {LE_IFX_AFL_KEY_LISTEN, 1}},
     {-0.098241f, -0.098241f, -0.614694f, -0.614694f, -0.047492f, -0.047492f}},
    {{{LE_IFX_AFL_KEY_EQ, 1}, {LE_IFX_AFL_KEY_MODE, 0}, {LE_IFX_AFL_KEY_GAIN, -9},
      {LE_IFX_AFL_KEY_LISTEN, 1}},
     {-0.164725f, -0.164725f, -0.218944f, -0.218944f, 0.107764f, 0.107764f}},
    {{{LE_IFX_AFL_SOFT_CLIP, 1}, {LE_IFX_AFL_OUTPUT, 0.5f}, {LE_IFX_AFL_DRY_WET, 0.6f}},
     {0.362760f, -0.344475f, -0.162685f, -0.396490f, -0.358411f, 0.396490f}},
  };
  ifx_kinds_are(AFL, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  float v[LE_IFX_AFL_PARAMS];
  /* the circuit that hisses does so only under a sound */
  CHECK(le_inst_fx_defaults(AFL, v, LE_IFX_AFL_PARAMS) == LE_OK);
  v[LE_IFX_AFL_CIRCUIT] = 1.0f;
  v[LE_IFX_AFL_FREQUENCY] = 1000.0f;
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] =
        i < N / 2 ? 0.1f * (float)sin(6.283185307179586 * 200.0 * i / 48000.0) : 0.0f;
  }
  ifx_run(AFL, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_holds(200.0f, 4800, 19200) > 0.05 && ifx_holds(200.0f, 4800, 19200) < 0.2);
  CHECK(ifx_energy(g_ifx_out, N - 4800, N) < 1e-6);
  /* a square wave at the tempo closes the filter every other beat */
  CHECK(le_inst_fx_defaults(AFL, v, LE_IFX_AFL_PARAMS) == LE_OK);
  v[LE_IFX_AFL_FREQUENCY] = 1000.0f;
  v[LE_IFX_AFL_LFO_AMOUNT] = 0.5f;
  v[LE_IFX_AFL_LFO_WAVE] = 3.0f;
  v[LE_IFX_AFL_LFO_TIME] = 2.0f;
  v[LE_IFX_AFL_LFO_BEATS] = 8.0f; /* a half note */
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f * (float)sin(6.283185307179586 * 1000.0 * i / 48000.0);
  }
  ifx_run(AFL, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  CHECK(ifx_holds(1000.0f, 4800, 14400) > 0.45 && ifx_holds(1000.0f, 28800, 14400) < 0.01);
  /* the random waves move it, each side its own way when they are apart */
  for (int wave = 6; wave < 8; ++wave) {
    v[LE_IFX_AFL_LFO_WAVE] = (float)wave;
    v[LE_IFX_AFL_LFO_TIME] = 0.0f;
    v[LE_IFX_AFL_LFO_HZ] = 20.0f;
    for (int apart = 0; apart < 2; ++apart) {
      v[LE_IFX_AFL_LFO_PHASE] = apart ? 90.0f : 0.0f;
      ifx_run(AFL, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
      double differs = 0.0, lo = 1.0, hi = 0.0;
      for (int32_t i = 0; i < N; ++i) differs += fabs((double)g_ifx_out[0][i] - g_ifx_out[1][i]) / N;
      for (int32_t i = 480; i + 480 <= N; i += 480) {
        lo = fmin(lo, ifx_holds(1000.0f, i, 480));
        hi = fmax(hi, ifx_holds(1000.0f, i, 480));
      }
      CHECK(hi > 0.4 && lo < 0.2);
      CHECK(apart ? differs > 0.01 : differs == 0.0);
    }
  }
}

static void test_instrument_fx_old_auto_filter(void) {
  printf("test_instrument_fx_old_auto_filter\n");
  enum { N = 48000, OAF = LE_INST_FX_OLD_AUTO_FILTER };
  static const ifx_setting all[] = {{LE_IFX_OAF_CUTOFF, 70}, {LE_IFX_OAF_RESONANCE, 0.5f},
                                    {LE_IFX_OAF_MORPH, 0.3f}, {LE_IFX_OAF_DRIVE, 6},
                                    {LE_IFX_OAF_LFO_RATE, 1.3f}, {0, 0}};
  static const ifx_kind kinds[] = {
    {{{LE_IFX_OAF_TYPE, 0}},
     {0.644232f, 0.327047f, 0.219184f, -0.507959f, -0.639488f, 0.507957f}},
    {{{LE_IFX_OAF_TYPE, 1}, {LE_IFX_OAF_STEEP, 0}},
     {0.100592f, 0.124301f, 0.026355f, 0.336668f, 0.083211f, -0.336667f}},
    {{{LE_IFX_OAF_TYPE, 2}},
     {-0.221751f, -0.262341f, -0.047604f, 0.254473f, 0.143547f, -0.254470f}},
    {{{LE_IFX_OAF_TYPE, 3}},
     {0.522146f, 0.031613f, 0.084112f, -0.126497f, -0.434810f, 0.126498f}},
    {{{LE_IFX_OAF_MORPH, 0.7f}, {LE_IFX_OAF_TYPE, 4}},
     {0.378923f, 0.018813f, 0.024247f, -0.045421f, -0.262013f, 0.045422f}},
    {{{LE_IFX_OAF_CIRCUIT, 1}},
     {0.939521f, 0.523504f, 0.689231f, -0.099889f, -0.888325f, 0.088003f}},
    {{{LE_IFX_OAF_CIRCUIT, 2}},
     {0.934077f, 0.555745f, 0.743094f, -0.142665f, -1.066954f, 0.125999f}},
    {{{LE_IFX_OAF_CIRCUIT, 3}},
     {1.191058f, 0.724797f, 0.678059f, 0.069514f, -1.308194f, -0.087358f}},
    {{{LE_IFX_OAF_CIRCUIT, 4}},
     {0.881283f, 0.566867f, 0.788994f, -0.043260f, -0.983140f, 0.025228f}},
    {{{LE_IFX_OAF_TYPE, 1}, {LE_IFX_OAF_CIRCUIT, 4}, {LE_IFX_OAF_STEEP, 0}},
     {0.078728f, 0.106356f, -0.154356f, 0.584684f, 0.309508f, -0.585196f}},
    {{{LE_IFX_OAF_TYPE, 2}, {LE_IFX_OAF_OSR_CIRCUIT, 1}},
     {-0.242128f, -0.254346f, -0.153307f, 0.044324f, 0.229784f, -0.045162f}},
    {{{LE_IFX_OAF_MORPH, 0.7f}, {LE_IFX_OAF_TYPE, 4}, {LE_IFX_OAF_OSR_CIRCUIT, 1}},
     {0.375267f, 0.025366f, 0.016994f, -0.010981f, -0.266312f, 0.007855f}},
    {{{LE_IFX_OAF_ENV_AMOUNT, 40}, {LE_IFX_OAF_ATTACK, 2}},
     {0.640911f, 0.311006f, -0.112523f, -0.471061f, -0.384285f, 0.422329f}},
    {{{LE_IFX_OAF_ENV_AMOUNT, -40}, {LE_IFX_OAF_RELEASE, 30}},
     {0.644593f, 0.329066f, 0.516059f, -0.083610f, 0.431956f, -0.114867f}},
    {{{LE_IFX_OAF_LFO_RATE, 9}, {LE_IFX_OAF_LFO_AMOUNT, 12}},
     {0.644232f, 0.327047f, -0.050533f, 0.390011f, -0.890196f, 0.521886f}},
    {{{LE_IFX_OAF_LFO_RATE, 9}, {LE_IFX_OAF_LFO_AMOUNT, 12}, {LE_IFX_OAF_LFO_WAVE, 1}},
     {0.644232f, 0.327047f, -0.071924f, 0.114352f, 0.162850f, 0.457104f}},
    {{{LE_IFX_OAF_LFO_RATE, 9}, {LE_IFX_OAF_LFO_AMOUNT, 12}, {LE_IFX_OAF_LFO_WAVE, 2},
      {LE_IFX_OAF_LFO_SPIN_ON, 1}, {LE_IFX_OAF_LFO_SPIN, 0.4f}},
     {0.644232f, 0.327047f, 0.490499f, -0.464835f, -0.708972f, 0.580925f}},
    {{{LE_IFX_OAF_LFO_AMOUNT, 12}, {LE_IFX_OAF_LFO_SYNC, 1}, {LE_IFX_OAF_LFO_BEATS, 2},
      {LE_IFX_OAF_LFO_WAVE, 3}, {LE_IFX_OAF_LFO_OFFSET, 90}},
     {0.644232f, 0.327047f, 0.143148f, 0.421140f, -0.449166f, 0.265004f}},
    {{{LE_IFX_OAF_LFO_RATE, 9}, {LE_IFX_OAF_LFO_AMOUNT, 12}, {LE_IFX_OAF_LFO_WAVE, 4},
      {LE_IFX_OAF_LFO_PHASE, 90}},
     {0.644232f, 0.327047f, -0.011902f, -0.545520f, -0.522356f, 0.503480f}},
    {{{LE_IFX_OAF_LFO_RATE, 9}, {LE_IFX_OAF_LFO_AMOUNT, 12}, {LE_IFX_OAF_LFO_QUANTIZE, 1},
      {LE_IFX_OAF_LFO_GRID, 0}},
     {0.644232f, 0.327047f, 0.219184f, -0.507959f, -0.639488f, 0.507957f}},
    {{{LE_IFX_OAF_CUTOFF, 125}, {LE_IFX_OAF_LFO_RATE, 9}, {LE_IFX_OAF_LFO_AMOUNT, 30},
      {LE_IFX_OAF_LIMIT, 127}},
     {0.339887f, -0.363635f, -0.178562f, -0.343071f, 0.022818f, 0.291942f}},
  };
  ifx_kinds_are(OAF, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  float v[LE_IFX_OAF_PARAMS];
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f * (float)sin(6.283185307179586 * 1000.0 * i / 48000.0);
  }
  /* a random wave of its own on each side, or one for both */
  for (int wave = 5; wave < 7; ++wave) {
    CHECK(le_inst_fx_defaults(OAF, v, LE_IFX_OAF_PARAMS) == LE_OK);
    v[LE_IFX_OAF_CUTOFF] = 83.0f;
    v[LE_IFX_OAF_LFO_AMOUNT] = 30.0f;
    v[LE_IFX_OAF_LFO_WAVE] = (float)wave;
    v[LE_IFX_OAF_LFO_RATE] = 5.0f;
    ifx_run(OAF, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    double differs = 0.0;
    for (int32_t i = 0; i < N; ++i) differs += fabs((double)g_ifx_out[0][i] - g_ifx_out[1][i]) / N;
    CHECK(wave == 5 ? differs > 0.01 : differs == 0.0);
  }
  /* in steps it plays each value of the wave a step late: a square wave of
   * two beats, taken every beat */
  CHECK(le_inst_fx_defaults(OAF, v, LE_IFX_OAF_PARAMS) == LE_OK);
  v[LE_IFX_OAF_CUTOFF] = 83.0f;
  v[LE_IFX_OAF_LFO_AMOUNT] = 30.0f;
  v[LE_IFX_OAF_LFO_WAVE] = 1.0f;
  v[LE_IFX_OAF_LFO_SYNC] = v[LE_IFX_OAF_LFO_QUANTIZE] = 1.0f;
  v[LE_IFX_OAF_LFO_BEATS] = 9.0f; /* a beat */
  v[LE_IFX_OAF_LFO_GRID] = 2.0f;  /* half of one */
  ifx_run(OAF, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  CHECK(ifx_holds(1000.0f, 12000 + 2400, 9600) > 0.45);
  CHECK(ifx_holds(1000.0f, 24000 + 2400, 9600) < 0.05);
  CHECK(ifx_holds(1000.0f, 36000 + 2400, 9600) > 0.45);
  /* and one that starts near the end of its cycle stays within it */
  v[LE_IFX_OAF_CUTOFF] = 60.0f;
  v[LE_IFX_OAF_LFO_AMOUNT] = 12.0f;
  v[LE_IFX_OAF_LFO_BEATS] = v[LE_IFX_OAF_LFO_PHASE] = 0.0f;
  v[LE_IFX_OAF_LFO_OFFSET] = 355.0f;
  ifx_run(OAF, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
  for (int step = 0; step < 4; ++step) CHECK(ifx_holds(1000.0f, step * 12000 + 2400, 9600) < 0.2);
}

/* A setting of all three bands. */
#define IFX_MBD_EACH(p, x)                                        \
  {LE_IFX_MBD_BANDS + (p), x},                                    \
      {LE_IFX_MBD_BANDS + LE_IFX_MBD_BAND_PARAMS + (p), x}, {     \
    LE_IFX_MBD_BANDS + 2 * LE_IFX_MBD_BAND_PARAMS + (p), x        \
  }

static void test_instrument_fx_multiband(void) {
  printf("test_instrument_fx_multiband\n");
  enum {
    N = 48000,
    MBD = LE_INST_FX_MULTIBAND,
    ABOVE = LE_IFX_MBD_BAND_ABOVE_RATIO,
    BELOW = LE_IFX_MBD_BAND_BELOW_RATIO,
    UNDER = LE_IFX_MBD_BAND_BELOW,
    MID = LE_IFX_MBD_BANDS + LE_IFX_MBD_BAND_PARAMS,
    HIGH = MID + LE_IFX_MBD_BAND_PARAMS
  };
  static const ifx_setting all[] = {{0, 0}};
  static const ifx_kind kinds[] = {
    {{{0, 0}}, {-0.275626f, -0.323109f, -0.677744f, -0.082100f, 0.164513f, 0.082097f}},
    /* one band and two */
    {{{LE_IFX_MBD_LOW_ON, 0}},
     {0.278725f, -0.253629f, -0.297698f, -0.382838f, -0.575717f, 0.382838f}},
    {{{LE_IFX_MBD_HIGH_ON, 0}},
     {-0.170564f, -0.257775f, -0.265677f, 0.066864f, 0.599928f, -0.066864f}},
    {{{LE_IFX_MBD_LOW_ON, 0}, {LE_IFX_MBD_HIGH_ON, 0}},
     {0.262891f, -0.349240f, -0.040395f, -0.313849f, -0.107696f, 0.313849f}},
    /* the splits the wrong way round */
    {{{LE_IFX_MBD_LOW_MID, 3000}, {LE_IFX_MBD_MID_HIGH, 1000}},
     {0.628441f, 0.306623f, 0.211042f, -0.122063f, -0.632269f, 0.122062f}},
    {{IFX_MBD_EACH(ABOVE, -0.8f)},
     {-0.154864f, -0.178581f, -0.315464f, -0.028474f, 0.010177f, 0.028989f}},
    {{IFX_MBD_EACH(ABOVE, -0.8f), {LE_IFX_MBD_PEAK, 1}},
     {-0.179692f, -0.207301f, -0.337891f, -0.029388f, 0.000611f, 0.029958f}},
    {{IFX_MBD_EACH(ABOVE, -0.8f), {LE_IFX_MBD_PEAK, 1}, {LE_IFX_MBD_SOFT_KNEE, 0}},
     {-0.199280f, -0.230376f, -0.348054f, -0.029390f, -0.009549f, 0.029960f}},
    {{IFX_MBD_EACH(UNDER, -10), IFX_MBD_EACH(BELOW, 0.5f)},
     {-0.367696f, -0.425148f, -0.887255f, -0.091791f, 0.142178f, 0.093855f}},
    {{IFX_MBD_EACH(UNDER, -10), IFX_MBD_EACH(BELOW, -2)},
     {-0.086453f, -0.103994f, -0.355333f, -0.054807f, 0.169919f, 0.054046f}},
    {{IFX_MBD_EACH(ABOVE, -0.8f), {LE_IFX_MBD_AMOUNT, 0.5f}, {LE_IFX_MBD_TIME, 0.3f},
      {MID + LE_IFX_MBD_BAND_GAIN, 6}, {MID + LE_IFX_MBD_BAND_INPUT, 6}, {LE_IFX_MBD_OUTPUT, -3}},
     {-0.277565f, -0.328217f, -0.560502f, -0.069196f, 0.155231f, 0.071072f}},
    {{{HIGH + LE_IFX_MBD_BAND_SOLO, 1}},
     {-0.014557f, -0.000158f, -0.134332f, -0.000025f, -0.134282f, 0.000025f}},
  };
  ifx_kinds_are(MBD, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  float v[LE_IFX_MBD_PARAMS], then[LE_IFX_MBD_PARAMS];
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f * (float)sin(6.283185307179586 * 700.0 * i / 48000.0);
  }
  /* a band that is not active leaves its sound as it is */
  CHECK(le_inst_fx_defaults(MBD, v, LE_IFX_MBD_PARAMS) == LE_OK);
  v[MID + LE_IFX_MBD_BAND_GAIN] = -20.0f;
  ifx_run(MBD, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabs(ifx_holds(700.0f, 9600, 9600) - 0.05) < 0.005);
  v[MID + LE_IFX_MBD_BAND_ACTIVE] = 0.0f;
  ifx_run(MBD, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(fabs(ifx_holds(700.0f, 9600, 9600) - 0.5) < 0.02);
  /* peaks instead of the power, chosen while it plays: the level it follows
   * carries on, so nothing jumps */
  CHECK(le_inst_fx_defaults(MBD, v, LE_IFX_MBD_PARAMS) == LE_OK);
  v[MID + ABOVE] = -1.0f;
  v[MID + LE_IFX_MBD_BAND_ATTACK] = v[MID + LE_IFX_MBD_BAND_RELEASE] = 5000.0f;
  v[LE_IFX_MBD_TIME] = 10.0f;
  memcpy(then, v, sizeof(then));
  then[LE_IFX_MBD_PEAK] = 1.0f;
  ifx_run(MBD, v, then, 48000, N, 64, 0.0f, g_ifx_out);
  const double before = ifx_holds(700.0f, N / 2 - 4800, 4800);
  CHECK(fabs(ifx_holds(700.0f, N / 2 + 480, 4800) - before) < 0.05 * before);
}

/* A split or a solo thrown at the crest of a low tone. */
static void test_instrument_fx_multiband_switches(void) {
  printf("test_instrument_fx_multiband_switches\n");
  enum { N = 48000 };
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f * (float)cos(6.283185307179586 * 60.0 * i / 48000.0);
  }
  static const int32_t throws[] = {LE_IFX_MBD_LOW_ON, LE_IFX_MBD_HIGH_ON,
                                   LE_IFX_MBD_BANDS + LE_IFX_MBD_BAND_SOLO,
                                   LE_IFX_MBD_BANDS + LE_IFX_MBD_BAND_PARAMS + LE_IFX_MBD_BAND_SOLO};
  for (int k = 0; k < 8; ++k) {
    float v[LE_IFX_MBD_PARAMS], then[LE_IFX_MBD_PARAMS];
    CHECK(le_inst_fx_defaults(LE_INST_FX_MULTIBAND, v, LE_IFX_MBD_PARAMS) == LE_OK);
    memcpy(then, v, sizeof(then));
    v[throws[k / 2]] = (float)(k % 2);
    then[throws[k / 2]] = 1.0f - v[throws[k / 2]];
    ifx_run(LE_INST_FX_MULTIBAND, v, then, 48000, N, 64, 0.0f, g_ifx_out);
    float step = 0.0f;
    for (int32_t i = N / 2 - 2; i < N / 2 + 2400; ++i) {
      step = fmaxf(step, fabsf(g_ifx_out[0][i + 1] - g_ifx_out[0][i]));
    }
    CHECK(step < 0.008f);
  }
}

static void test_instrument_fx_grain_delay(void) {
  printf("test_instrument_fx_grain_delay\n");
  enum { N = 48000, GDL = LE_INST_FX_GRAIN_DELAY };
  static const ifx_setting all[] = {{LE_IFX_GDL_TIME, 20}, {LE_IFX_GDL_FREQUENCY, 10}, {0, 0}};
  static const ifx_kind kinds[] = {
    {{{LE_IFX_GDL_SYNC, 0}},
     {0.000000f, 0.000000f, 0.456777f, 0.395076f, -0.052259f, -0.395076f}},
    {{{LE_IFX_GDL_SYNC, 0}, {LE_IFX_GDL_PITCH, 12}},
     {0.000000f, -0.160418f, -0.157194f, -0.004771f, 0.266394f, -0.034587f}},
    {{{LE_IFX_GDL_SYNC, 0}, {LE_IFX_GDL_PITCH, -5}, {LE_IFX_GDL_FREQUENCY, 30}},
     {0.000000f, 0.000000f, -0.071680f, -0.231232f, 0.604023f, 0.173373f}},
    {{{LE_IFX_GDL_SYNC, 0}, {LE_IFX_GDL_PITCH, 7}, {LE_IFX_GDL_FEEDBACK, 0.7f}},
     {0.000000f, 0.000000f, -0.040641f, -0.005251f, -0.458700f, 0.263647f}},
    {{{LE_IFX_GDL_SYNC, 1}, {LE_IFX_GDL_BEATS, 0}, {LE_IFX_GDL_SWING, -0.3f},
      {LE_IFX_GDL_DRY_WET, 0.5f}},
     {0.164705f, -0.184776f, -0.125000f, -0.141421f, -0.341523f, 0.141426f}},
    {{{LE_IFX_GDL_SYNC, 0}, {LE_IFX_GDL_SPRAY, 20}},
     {0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.182361f, -0.091699f}},
    {{{LE_IFX_GDL_SYNC, 0}, {LE_IFX_GDL_FREQUENCY, 60}, {LE_IFX_GDL_SPRAY, 5},
      {LE_IFX_GDL_RANDOM_PITCH, 10}, {LE_IFX_GDL_PITCH, 0.5f}, {LE_IFX_GDL_FEEDBACK, 0.5f}},
     {0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.500863f, -0.208681f}},
  };
  ifx_kinds_are(GDL, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  float v[LE_IFX_GDL_PARAMS], then[LE_IFX_GDL_PARAMS];
  /* a click comes back an eighth late, then on the other side a frame less
   * than twice as late: the left goes to the right at once */
  CHECK(le_inst_fx_defaults(GDL, v, LE_IFX_GDL_PARAMS) == LE_OK);
  v[LE_IFX_GDL_FEEDBACK] = 0.5f;
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][0] = 1.0f;
  ifx_run(GDL, v, NULL, 48000, N, 64, 150.0f, g_ifx_out);
  CHECK(fabsf(g_ifx_out[0][9600] - 1.0f) < 2e-3f);
  CHECK(fabsf(g_ifx_out[1][19200] - 0.5f) < 2e-3f);
  CHECK(fabsf(g_ifx_out[0][28801] - 0.25f) < 2e-3f);
  /* an octave up, and back while it plays */
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.5f * (float)sin(6.283185307179586 * 1000.0 * i / 48000.0);
  }
  CHECK(le_inst_fx_defaults(GDL, v, LE_IFX_GDL_PARAMS) == LE_OK);
  v[LE_IFX_GDL_SYNC] = 0.0f;
  v[LE_IFX_GDL_FREQUENCY] = 10.0f;
  v[LE_IFX_GDL_TIME] = 100.0f;
  memcpy(then, v, sizeof(then));
  v[LE_IFX_GDL_PITCH] = 12.0f;
  ifx_run(GDL, v, then, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_holds(2000.0f, 9600, 9600) > 0.2 && ifx_holds(1000.0f, 9600, 9600) < 0.02);
  CHECK(ifx_holds(1000.0f, 36000, 9600) > 0.45 && ifx_holds(2000.0f, 36000, 9600) < 0.01);
  /* sprayed grains no longer add up to the tone */
  v[LE_IFX_GDL_PITCH] = 0.0f;
  v[LE_IFX_GDL_SPRAY] = 100.0f;
  ifx_run(GDL, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_holds(1000.0f, 24000, 19200) < 0.4);
}

/* Switches of the Auto Filters' waves, thrown while they play. */
static void test_instrument_fx_erosion(void) {
  printf("test_instrument_fx_erosion\n");
  enum { N = 24000, ERO = LE_INST_FX_EROSION };
  static const ifx_setting all[] = {
      {LE_IFX_ERO_FREQUENCY, 3000}, {LE_IFX_ERO_AMOUNT, 60}, {LE_IFX_ERO_WIDTH, 1}, {0, 0}};
  static const ifx_kind kinds[] = {
      {{{LE_IFX_ERO_MODE, 2}}, {0, 0, -0.027860f, 0.397133f, -0.518924f, -0.397133f}},
      {{{LE_IFX_ERO_MODE, 2}, {LE_IFX_ERO_FREQUENCY, 800}, {LE_IFX_ERO_AMOUNT, 200}},
       {0, 0, -0.123916f, 0.395740f, -0.358168f, -0.364269f}},
      {{{LE_IFX_ERO_MODE, 0}}, {0, 0, -0.003591f, 0.396510f, -0.540402f, -0.397767f}},
      {{{LE_IFX_ERO_MODE, 0},
        {LE_IFX_ERO_FREQUENCY, 500},
        {LE_IFX_ERO_AMOUNT, 200},
        {LE_IFX_ERO_WIDTH, 0.3f}},
       {0, 0, 0.120519f, 0.392768f, -0.627959f, -0.399920f}},
      {{{LE_IFX_ERO_MODE, 1}}, {0, 0, 0.020249f, 0.399392f, -0.520404f, -0.396786f}},
  };
  ifx_kinds_are(ERO, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* with nothing to move it, the sound 5 ms later */
  float v[LE_IFX_ERO_PARAMS], loud[LE_IFX_ERO_PARAMS];
  CHECK(le_inst_fx_defaults(ERO, v, LE_IFX_ERO_PARAMS) == LE_OK);
  ifx_run(ERO, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  for (int32_t i = 240; i < N; ++i) {
    CHECK(fabsf(g_ifx_out[0][i] - g_ifx_in[0][i - 240]) < 1e-5f); /* 5 ms is not quite 240 */
  }
  /* one noise moves both sides alike, two do not */
  memcpy(g_ifx_in[1], g_ifx_in[0], sizeof(g_ifx_in[0]));
  memcpy(loud, v, sizeof(loud));
  loud[LE_IFX_ERO_AMOUNT] = 200.0f;
  for (int wide = 0; wide < 2; ++wide) {
    loud[LE_IFX_ERO_MODE] = (float)wide;
    ifx_run(ERO, loud, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    double apart = 0.0;
    for (int32_t i = 0; i < N; ++i) apart += fabs(g_ifx_out[0][i] - g_ifx_out[1][i]);
    CHECK(wide ? apart > 10.0 : apart == 0.0);
  }
}

static void test_instrument_fx_tube(void) {
  printf("test_instrument_fx_tube\n");
  enum { N = 24000, TUB = LE_INST_FX_TUBE };
  static const ifx_setting all[] = {{LE_IFX_TUB_DRIVE, 6}, {LE_IFX_TUB_BIAS, 0.3f}, {0, 0}};
  static const ifx_kind kinds[] = {
      {{{0, 0}}, {0.269942f, -0.156138f, -0.253522f, -0.193256f, -0.224304f, 0.201439f}},
      {{{LE_IFX_TUB_TYPE, 1}},
       {0.269940f, -0.172542f, -0.263591f, -0.204960f, -0.233497f, 0.205299f}},
      {{{LE_IFX_TUB_TYPE, 2}},
       {0.257574f, -0.171931f, -0.242780f, -0.191136f, -0.213112f, 0.192245f}},
      {{{LE_IFX_TUB_DRIVE, 15}, {LE_IFX_TUB_BIAS, 1}},
       {0.172461f, -0.018360f, -0.118423f, -0.071051f, -0.108531f, 0.083971f}},
      {{{LE_IFX_TUB_TYPE, 1}, {LE_IFX_TUB_ENVELOPE, 2}},
       {0.151500f, -0.160444f, -0.085224f, -0.073042f, -0.024458f, 0.035721f}},
      {{{LE_IFX_TUB_TYPE, 1},
        {LE_IFX_TUB_ENVELOPE, -2},
        {LE_IFX_TUB_ATTACK, 1},
        {LE_IFX_TUB_RELEASE, 100}},
       {0.598810f, -0.148387f, -0.215959f, -0.240376f, -0.246636f, 0.256696f}},
      {{{LE_IFX_TUB_TYPE, 1}, {LE_IFX_TUB_TONE, 1}},
       {0.269726f, -0.250965f, -0.345639f, -0.141464f, -0.122393f, 0.218879f}},
      {{{LE_IFX_TUB_TYPE, 1}, {LE_IFX_TUB_TONE, -1}},
       {0.276424f, -0.160365f, -0.171671f, -0.227113f, -0.245836f, 0.190728f}},
      {{{LE_IFX_TUB_TYPE, 1}, {LE_IFX_TUB_OUTPUT, 6}, {LE_IFX_TUB_DRY_WET, 0.5f}},
       {0.434006f, -0.356909f, -0.387967f, -0.345896f, -0.357944f, 0.346234f}},
      {{{LE_IFX_TUB_OVERSAMPLE, 1}},
       {0.189429f, -0.156857f, -0.151753f, -0.194128f, -0.193673f, 0.236409f}},
      {{{LE_IFX_TUB_TYPE, 2},
        {LE_IFX_TUB_OVERSAMPLE, 1},
        {LE_IFX_TUB_TONE, 1},
        {LE_IFX_TUB_DRY_WET, 0.5f}},
       {0.184568f, -0.295026f, -0.064480f, -0.238903f, -0.116625f, 0.287186f}},
  };
  ifx_kinds_are(TUB, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* a bias that lets current through at rest is not heard as a thump */
  float v[LE_IFX_TUB_PARAMS];
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int over = 0; over < 2; ++over) {
    CHECK(le_inst_fx_defaults(TUB, v, LE_IFX_TUB_PARAMS) == LE_OK);
    v[LE_IFX_TUB_DRIVE] = 15.0f;
    v[LE_IFX_TUB_OVERSAMPLE] = (float)over;
    ifx_run(TUB, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
  }
}

static void test_instrument_fx_vinyl(void) {
  printf("test_instrument_fx_vinyl\n");
  enum { N = 24000, VNL = LE_INST_FX_VINYL };
  static const ifx_setting all[] = {
      {LE_IFX_VNL_PINCH, 0.5f},           {LE_IFX_VNL_TRACE, 0.5f},
      {LE_IFX_VNL_PINCH_FREQUENCY, 1000}, {LE_IFX_VNL_TRACE_FREQUENCY, 1000},
      {LE_IFX_VNL_PINCH_WIDTH, 1},        {LE_IFX_VNL_TRACE_WIDTH, 1},
      {0, 0}};
  static const ifx_kind kinds[] = {
      {{{0, 0}}, {0, 0, -0.044457f, -0.406569f, 0.893843f, 0.075789f}},
      {{{LE_IFX_VNL_HARD, 1}}, {0, 0, -0.154877f, -0.296150f, 0.772289f, 0.197343f}},
      {{{LE_IFX_VNL_MONO, 1}}, {0, 0, -0.044457f, -0.077335f, 0.893843f, 0.658806f}},
      {{{LE_IFX_VNL_TRACE_ON, 0}}, {0, 0, -0.067030f, -0.429142f, 0.791071f, -0.026983f}},
      {{{LE_IFX_VNL_TRACE_ON, 0}, {LE_IFX_VNL_HARD, 1}},
       {-0.049768f, -0.049768f, -0.101339f, -0.242612f, 0.395157f, -0.179789f}},
      {{{LE_IFX_VNL_PINCH_ON, 0},
        {LE_IFX_VNL_TRACE_FREQUENCY, 7000},
        {LE_IFX_VNL_TRACE_WIDTH, 0.32f},
        {LE_IFX_VNL_TRACE, 1}},
       {0, 0, -0.214614f, -0.247492f, 0.410282f, 0.175245f}},
      {{{LE_IFX_VNL_PINCH_FREQUENCY, 7500}, {LE_IFX_VNL_PINCH_WIDTH, 3}, {LE_IFX_VNL_DRIVE, 0.25f}},
       {0, 0, -0.114252f, -0.298185f, 0.715134f, 0.153044f}},
      {{{LE_IFX_VNL_PINCH_ON, 0},
        {LE_IFX_VNL_TRACE_ON, 0},
        {LE_IFX_VNL_CRACKLE, 1},
        {LE_IFX_VNL_DENSITY, 50}},
       {0.318693f, -0.380257f, -0.250000f, -0.282843f, -0.249856f, 0.289266f}},
  };
  ifx_kinds_are(VNL, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* it crackles without a sound, more the denser, and not at all at 0 */
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  double before = 0.0;
  for (int k = 0; k < 3; ++k) {
    static const float density[3] = {0.0f, 5.0f, 50.0f};
    float v[LE_IFX_VNL_PARAMS];
    CHECK(le_inst_fx_defaults(VNL, v, LE_IFX_VNL_PARAMS) == LE_OK);
    v[LE_IFX_VNL_CRACKLE] = 0.5f;
    v[LE_IFX_VNL_DENSITY] = density[k];
    ifx_run(VNL, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    const double energy = ifx_energy(g_ifx_out, 0, N);
    CHECK(k == 0 ? energy == 0.0 : energy > 2.0 * before);
    before = energy;
  }
}

static void test_instrument_fx_gate(void) {
  printf("test_instrument_fx_gate\n");
  enum { N = 48000, GAT = LE_INST_FX_GATE };
  static const ifx_setting all[] = {{LE_IFX_GAT_THRESHOLD, 0.1f}, {LE_IFX_GAT_ATTACK, 0.5f},
                                    {LE_IFX_GAT_RELEASE, 50},     {LE_IFX_GAT_EQ_FREQ, 800},
                                    {0, 0}};
  static const ifx_kind kinds[] = {
      {{{0, 0}}, {0.154681f, 0.359759f, 0.499890f, 0.273819f, -0.259014f, -0.273819f}},
      {{{LE_IFX_GAT_FLOOR, -75},
        {LE_IFX_GAT_THRESHOLD, 0.45f},
        {LE_IFX_GAT_RETURN, 1},
        {LE_IFX_GAT_HOLD, 1},
        {LE_IFX_GAT_RELEASE, 5}},
       {0, 0, 0.499890f, 0.273819f, -0.259014f, -0.273819f}},
      {{{LE_IFX_GAT_FLIP, 1}},
       {0.007808f, 0.018161f, 0.004999f, 0.002738f, -0.002590f, -0.002738f}},
      {{{LE_IFX_GAT_LOOKAHEAD, 0}, {LE_IFX_GAT_THRESHOLD, 0.4f}, {LE_IFX_GAT_HOLD, 1}},
       {0.003245f, -0.003641f, -0.250000f, -0.282843f, -0.250000f, 0.282843f}},
      {{{LE_IFX_GAT_LOOKAHEAD, 2}, {LE_IFX_GAT_ATTACK, 30}, {LE_IFX_GAT_RELEASE, 400}},
       {0, 0, 0.164954f, -0.089534f, -0.473658f, 0.175872f}},
      {{{LE_IFX_GAT_EQ_ON, 1},
        {LE_IFX_GAT_EQ_FREQ, 2000},
        {LE_IFX_GAT_THRESHOLD, 0.13f},
        {LE_IFX_GAT_RETURN, 0},
        {LE_IFX_GAT_HOLD, 1}},
       {0.001585f, 0.003686f, 0.499890f, 0.273819f, -0.259014f, -0.273819f}},
      {{{LE_IFX_GAT_EQ_ON, 1}, {LE_IFX_GAT_EQ_MODE, 3}, {LE_IFX_GAT_LISTEN, 1}},
       {0.208551f, 0.212196f, 0.458428f, 0.386124f, -0.078003f, -0.386124f}},
  };
  ifx_kinds_are(GAT, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* loud, then soft, then loud after a pause, the threshold between them */
  float v[LE_IFX_GAT_PARAMS];
  CHECK(le_inst_fx_defaults(GAT, v, LE_IFX_GAT_PARAMS) == LE_OK);
  v[LE_IFX_GAT_THRESHOLD] = 0.1f;
  v[LE_IFX_GAT_LOOKAHEAD] = 0.0f;
  v[LE_IFX_GAT_HOLD] = 50.0f;
  v[LE_IFX_GAT_RELEASE] = 3000.0f;
  for (int32_t i = 0; i < N; ++i) {
    const float level = i < 9600 ? 0.5f : i < 19200 ? 0.05f : i < 36000 ? 0.0f : 0.5f;
    g_ifx_in[0][i] = g_ifx_in[1][i] = level * sinf(0.13f * (float)(i % 36000));
  }
  ifx_run(GAT, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  const double loud = ifx_energy(g_ifx_in, 4800, 9600);
  CHECK(ifx_energy(g_ifx_out, 4800, 9600) > 0.99 * loud);
  /* it holds for 50 ms, then closes slowly */
  CHECK(ifx_energy(g_ifx_out, 9800, 11000) > 0.98 * ifx_energy(g_ifx_in, 9800, 11000));
  const double closing = ifx_energy(g_ifx_out, 18000, 19200) / ifx_energy(g_ifx_in, 18000, 19200);
  CHECK(closing > 0.8 && closing < 0.95);
  /* and after the pause opens from closed, as it does at first */
  for (int32_t i = 0; i < 2000; ++i) CHECK(g_ifx_out[0][i] == g_ifx_out[0][36000 + i]);
  /* closed all the way it is silent */
  v[LE_IFX_GAT_FLOOR] = -75.0f;
  v[LE_IFX_GAT_THRESHOLD] = 0.9f;
  ifx_run(GAT, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
  /* the threshold goes over full scale, up to 6 dB */
  for (int32_t i = 0; i < N; ++i) g_ifx_in[0][i] = g_ifx_in[1][i] = 1.5f;
  v[LE_IFX_GAT_THRESHOLD] = 1.9952623f;
  ifx_run(GAT, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
  v[LE_IFX_GAT_THRESHOLD] = 1.4f;
  ifx_run(GAT, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_peak(g_ifx_out, N) > 1.4f);
}

static void test_instrument_fx_auto_filter_live(void) {
  printf("test_instrument_fx_auto_filter_live\n");
  float v[LE_INST_FX_MAX_PARAMS], x[2][64];
  /* stepped, moving and stepped again, the old one plays on as loud */
  const le_inst_fx* fx = le_inst_fx_find(LE_INST_FX_OLD_AUTO_FILTER);
  void* d = calloc(1, fx->size(48000));
  CHECK(le_inst_fx_defaults(LE_INST_FX_OLD_AUTO_FILTER, v, LE_IFX_OAF_PARAMS) == LE_OK);
  v[LE_IFX_OAF_CUTOFF] = 70.0f;
  v[LE_IFX_OAF_LFO_AMOUNT] = 30.0f;
  v[LE_IFX_OAF_LFO_RATE] = 5.0f;
  v[LE_IFX_OAF_LFO_GRID] = 9.0f;
  v[LE_IFX_OAF_LFO_QUANTIZE] = 1.0f;
  fx->init(d, 48000, v);
  float peak = 0.0f;
  for (int32_t b = 0; b < 1500; ++b) {
    if (b == 20 || b == 60) {
      v[LE_IFX_OAF_LFO_QUANTIZE] = b == 20 ? 0.0f : 1.0f;
      fx->set_values(d, v);
    }
    for (int32_t i = 0; i < 64; ++i) x[0][i] = x[1][i] = 0.3f * sinf((float)(b * 64 + i) * 0.05f);
    fx->process(d, x[0], x[1], 64);
    for (int32_t i = 0; i < 64; ++i) peak = isfinite(x[0][i]) ? fmaxf(peak, fabsf(x[0][i])) : INFINITY;
  }
  CHECK(peak > 0.1f && peak < 1.0f);
  free(d);
  /* after spinning, the sides are as far apart as the phase says */
  fx = le_inst_fx_find(LE_INST_FX_AUTO_FILTER);
  d = calloc(1, fx->size(48000));
  CHECK(le_inst_fx_defaults(LE_INST_FX_AUTO_FILTER, v, LE_IFX_AFL_PARAMS) == LE_OK);
  v[LE_IFX_AFL_FREQUENCY] = 800.0f;
  v[LE_IFX_AFL_LFO_AMOUNT] = 0.4f;
  v[LE_IFX_AFL_LFO_HZ] = 5.0f;
  v[LE_IFX_AFL_LFO_SPIN_ON] = 1.0f;
  v[LE_IFX_AFL_LFO_SPIN] = 0.3f;
  fx->init(d, 48000, v);
  float spinning = 0.0f, after = 0.0f;
  for (int32_t b = 0; b < 1500; ++b) {
    if (b == 700) {
      v[LE_IFX_AFL_LFO_SPIN_ON] = 0.0f;
      fx->set_values(d, v);
    }
    for (int32_t i = 0; i < 64; ++i) x[0][i] = x[1][i] = 0.3f * sinf((float)(b * 64 + i) * 0.05f);
    fx->process(d, x[0], x[1], 64);
    float* apart = b < 700 ? &spinning : &after;
    for (int32_t i = 0; b < 700 || b > 1000 ? i < 64 : 0; ++i) {
      *apart = fmaxf(*apart, fabsf(x[0][i] - x[1][i]));
    }
  }
  CHECK(spinning > 0.05f && after < 1e-4f);
  free(d);
}

/* Switched off while it rings and on again later, an effect starts from
 * silence. */
static void test_instrument_fx_off_and_on(void) {
  printf("test_instrument_fx_off_and_on\n");
  static float l[IFX_LONG], r[IFX_LONG];
  for (int k = 1; k < IFX_ALL; ++k) {
    static le_fx_slot s;
    const le_inst_fx* fx = le_inst_fx_find(kIfxAll[k]);
    float on[LE_INST_FX_MAX_PARAMS], off[LE_INST_FX_MAX_PARAMS];
    CHECK(le_inst_fx_defaults(kIfxAll[k], on, fx->params) == LE_OK);
    if (kIfxAll[k] == LE_INST_FX_DELAY) on[LE_IFX_DELAY_FEEDBACK] = 0.9f;
    if (kIfxAll[k] == LE_INST_FX_REVERB) on[LE_IFX_REVERB_DECAY] = 60000.0f;
    if (kIfxAll[k] == LE_INST_FX_EQ_EIGHT) on[LE_IFX_EQ8_GAIN] = 6.0f;
    if (kIfxAll[k] == LE_INST_FX_UTILITY) on[LE_IFX_UTL_GAIN] = 0.5f;
    if (kIfxAll[k] == LE_INST_FX_COMPRESSOR) on[LE_IFX_CMP_THRESHOLD] = 0.01f;
    if (kIfxAll[k] == LE_INST_FX_GLUE) on[LE_IFX_GLU_MAKEUP] = 6.0f;
    if (kIfxAll[k] == LE_INST_FX_GRAIN_DELAY) on[LE_IFX_GDL_FEEDBACK] = 0.9f;
    if (kIfxAll[k] == LE_INST_FX_AUTO_PAN) on[LE_IFX_APN_AMOUNT] = 1.0f;
    if (kIfxAll[k] == LE_INST_FX_OLD_REDUX) on[LE_IFX_ORX_HARD] = 9.0f;
    if (kIfxAll[k] == LE_INST_FX_BEAT_REPEAT) on[LE_IFX_BRP_MIX] = 2.0f;
    memcpy(off, on, sizeof(off));
    off[0] = 0.0f;
    CHECK(le_fx_slot_set(&s, 48000, &kIfxAll[k], 1, on, NULL) == LE_OK);
    ifx_burst(IFX_LONG);
    memcpy(l, g_ifx_in[0], sizeof(l));
    memcpy(r, g_ifx_in[1], sizeof(r));
    le_fx_slot_process(&s, l, r, 9600, &(le_inst_beat){.bpm = 120.0f});
    CHECK(le_fx_slot_set_params(&s, 0, kIfxAll[k], off) == LE_OK);
    memset(l, 0, sizeof(l));
    memset(r, 0, sizeof(r));
    le_fx_slot_process(&s, l, r, IFX_LONG, &(le_inst_beat){.bpm = 120.0f});
    CHECK(le_fx_slot_set_params(&s, 0, kIfxAll[k], on) == LE_OK);
    memset(l, 0, sizeof(l));
    memset(r, 0, sizeof(r));
    le_fx_slot_process(&s, l, r, IFX_LONG, &(le_inst_beat){.bpm = 120.0f});
    float peak = 0.0f;
    for (int32_t i = 0; i < IFX_LONG; ++i) peak = fmaxf(peak, fmaxf(fabsf(l[i]), fabsf(r[i])));
    CHECK(peak < 1e-15f); /* some keep a hair above 0 against denormals */
    /* and it plays: something other than what came in */
    for (int32_t i = 0; i < 960; ++i) l[i] = r[i] = 0.5f;
    le_fx_slot_process(&s, l, r, IFX_LONG, &(le_inst_beat){.bpm = 120.0f});
    float other = 0.0f;
    for (int32_t i = 0; i < 960; ++i) other = fmaxf(other, fabsf(l[i] - 0.5f));
    CHECK(other > 0.0f);
    le_fx_slot_clear(&s);
  }
}

/* Cut all sound ends what a slot's effects ring with, and they play on. */
static void test_engine_instrument_fx_cut(void) {
  printf("test_engine_instrument_fx_cut\n");
  enum { N = 24000 };
  static float l[N], r[N];
  const int32_t fx[] = {LE_INST_FX_REVERB, LE_INST_FX_DELAY};
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_effects(e, 0, fx, 2, NULL, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  CHECK(drift_peak(l, N) > 0.01f);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  /* once the voice's 3 ms fade is over */
  CHECK(drift_peak(l + 240, N - 240) < 1e-4f && drift_peak(r + 240, N - 240) < 1e-4f);
  CHECK(le_engine_instrument_note_on(e, 0, 2, 57, 100) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  CHECK(drift_peak(l, N) > 0.01f);
  le_engine_destroy(e);
}

/* The tempo counts the signature's beat, an effect's note values quarter
 * notes: 240 eighths a minute are 120 of those. */
static void test_engine_instrument_fx_signature(void) {
  printf("test_engine_instrument_fx_signature\n");
  enum { N = 24000 };
  static float l[3][N], r[3][N];
  static const struct {
    float bpm;
    int32_t num, den;
  } songs[] = {{120.0f, 4, 4}, {240.0f, 6, 8}, {240.0f, 4, 4}};
  const int32_t fx[] = {LE_INST_FX_DELAY};
  for (int k = 0; k < 3; ++k) {
    le_engine* e = ins_engine(INS_SR);
    CHECK(le_engine_set_time_signature(e, songs[k].num, songs[k].den) == LE_OK);
    CHECK(le_engine_set_tempo(e, songs[k].bpm) == LE_OK);
    drift_run(e, 512, 64, 0, l[k], r[k]);
    CHECK(le_engine_set_instrument_effects(e, 0, fx, 1, NULL, NULL) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, 64, 0, l[k], r[k]);
    CHECK(drift_peak(l[k], N) > 0.01f);
    le_engine_destroy(e);
  }
  CHECK(memcmp(l[0], l[1], sizeof(l[0])) == 0 && memcmp(r[0], r[1], sizeof(r[0])) == 0);
  CHECK(memcmp(l[0], l[2], sizeof(l[0])) != 0);
}

/* Without a tempo an effect keeps the last one, and so do the song's beats. */
static void test_engine_instrument_fx_no_tempo(void) {
  printf("test_engine_instrument_fx_no_tempo\n");
  enum { N = 48000 };
  static float l[2][N], r[2][N];
  const int32_t fx[] = {LE_INST_FX_AUTO_PAN};
  float v[LE_IFX_APN_PARAMS];
  CHECK(le_inst_fx_defaults(fx[0], v, LE_IFX_APN_PARAMS) == LE_OK);
  v[LE_IFX_APN_SYNC] = v[LE_IFX_APN_AMOUNT] = 1.0f;
  v[LE_IFX_APN_BEATS] = 13.0f; /* two beats */
  for (int k = 0; k < 2; ++k) {
    le_engine* e = ins_engine(INS_SR);
    CHECK(le_engine_set_instrument_effects(e, 0, fx, 1, v, NULL) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
    CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
    drift_run(e, 512, 64, 0, l[k], r[k]);
    if (k == 1) CHECK(le_engine_clear_tempo(e) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, 64, 0, l[k], r[k]);
    CHECK(drift_peak(l[k], N) > 0.01f);
    le_engine_destroy(e);
  }
  CHECK(memcmp(l[0], l[1], sizeof(l[0])) == 0 && memcmp(r[0], r[1], sizeof(r[0])) == 0);
}

/* A delay taken at a tempo of its own plays its first echo in time and in
 * tune: the pulse comes back whole, an eighth note later. */
static void test_instrument_fx_delay_tempo(void) {
  printf("test_instrument_fx_delay_tempo\n");
  float v[LE_IFX_DELAY_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_DELAY, v, LE_IFX_DELAY_PARAMS) == LE_OK);
  v[LE_IFX_DELAY_FILTER_ON] = 0.0f;
  v[LE_IFX_DELAY_DRY_WET] = 1.0f;
  v[LE_IFX_DELAY_SIXTEENTH_L] = 1.0f;
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][0] = 1.0f;
  ifx_run(LE_INST_FX_DELAY, v, NULL, 48000, IFX_LONG, 256, 90.0f, g_ifx_out);
  int32_t at = 0;
  for (int32_t i = 0; i < IFX_LONG; ++i) {
    if (fabsf(g_ifx_out[0][i]) > fabsf(g_ifx_out[0][at])) at = i;
  }
  CHECK(at >= 15999 && at <= 16001);
  CHECK(g_ifx_out[0][at] > 0.99f);
}

/* The convolver against the sum it stands for: each shape of response, as
 * long as each kind of block it is applied in takes, in blocks of any size,
 * and again once it is told to forget. */
static void test_instrument_fx_convolver(void) {
  printf("test_instrument_fx_convolver\n");
  enum { N = 36000, LONG = 27000 };
  static float h[4 * LONG];
  static const int32_t lengths[] = {1, 100, 129, 9000, LONG};
  static const int32_t blocks[] = {64, 37, 256};
  CHECK(le_fx_convolver_new(h, 100, 3) == NULL);
  CHECK(le_fx_convolver_new(h, 0, 2) == NULL);
  uint32_t seed = 1;
  for (int32_t i = 0; i < 4 * LONG; ++i) {
    seed = seed * 1664525u + 1013904223u;
    h[i] = (float)(int32_t)seed * 7.0e-12f;
  }
  for (int32_t i = 0; i < N; ++i) {
    for (int c = 0; c < 2; ++c) {
      seed = seed * 1664525u + 1013904223u;
      g_ifx_in[c][i] = (float)(int32_t)seed * 4.0e-10f;
    }
  }
  for (int k = 0; k < 15; ++k) {
    const int32_t frames = lengths[k % 5], channels = 1 << (k / 5);
    const int32_t block = blocks[k % 3];
    le_fx_convolver* c = le_fx_convolver_new(h, frames, channels);
    CHECK(c != NULL);
    if (c == NULL) return;
    le_fx_convolver_process(c, g_ifx_in[0], g_ifx_in[1], g_ifx_out[0], g_ifx_out[1], 200);
    while (!le_fx_convolver_reset(c)) {
    }
    for (int32_t i = 0; i < N; i += block) {
      const int32_t n = N - i < block ? N - i : block;
      le_fx_convolver_process(c, g_ifx_in[0] + i, g_ifx_in[1] + i, g_ifx_out[0] + i,
                              g_ifx_out[1] + i, n);
    }
    le_rt_free(c);
    double worst = 0.0;
    for (int32_t i = 0; i < N; i += 331) {
      for (int side = 0; side < 2; ++side) {
        double want = 0.0;
        for (int32_t j = 0; j < frames && j <= i; ++j) {
          if (channels < 4) {
            want += (double)h[(channels - 1) * side * frames + j] * g_ifx_in[side][i - j];
          } else {
            want += (double)h[side * frames + j] * g_ifx_in[0][i - j] +
                    (double)h[(2 + side) * frames + j] * g_ifx_in[1][i - j];
          }
        }
        worst = fmax(worst, fabs(want - g_ifx_out[side][i]));
      }
    }
    CHECK(worst < 3.0e-6);
  }
}

/* A click in the left through each reverb with nothing moving: where the
 * first sound of each side is and what it is, and the level of each quarter
 * of a second. */
static void test_instrument_fx_hybrid(void) {
  printf("test_instrument_fx_hybrid\n");
  enum { N = 48000 };
  static const struct {
    int32_t type, at[2];
    float first[2][4];
    double level[2][4];
  } want[] = {
      {0,
       {723, 940},
       {{0.0290289f, 0.00111872f, 0.000555246f, 0.000275581f},
        {0.00856681f, 0.000660235f, 0.00034044f, 0.000175283f}},
       {{-8.214, -15.727, -24.529, -32.557}, {-11.338, -19.025, -28.133, -36.176}}},
      {1,
       {482, 483},
       {{0.45983f, 0.0371897f, 0.168214f, 0.0270126f},
        {0.257505f, 0.0208263f, 0.0942f, 0.0151271f}},
       {{-3.755, -17.320, -24.596, -31.522}, {-8.097, -15.957, -24.319, -31.119}}},
      {2,
       {482, 483},
       {{0.0402881f, 0.0683997f, 0.0771851f, 0.0668508f},
        {0.000354834f, 0.00120485f, 0.00238235f, 0.00348566f}},
       {{-9.609, -13.252, -15.774, -18.349}, {-27.795, -26.883, -27.418, -28.978}}},
      {3,
       {1117, 1503},
       {{-1.05762e-05f, 0.000196807f, 0.00258338f, -0.00524744f},
        {-3.72645e-07f, 1.47022e-05f, -7.23762e-05f, -0.00171854f}},
       {{-9.158, -21.588, -30.155, -38.204}, {-10.624, -21.379, -31.072, -39.041}}},
  };
  const le_inst_fx* fx = le_inst_fx_find(LE_INST_FX_HYBRID);
  float v[LE_IFX_HYBRID_PARAMS];
  for (int k = 0; k < 4; ++k) {
    CHECK(le_inst_fx_defaults(LE_INST_FX_HYBRID, v, LE_IFX_HYBRID_PARAMS) == LE_OK);
    v[LE_IFX_HYBRID_ROUTING] = 2.0f;
    v[LE_IFX_HYBRID_EQ_ON] = 0.0f;
    v[LE_IFX_HYBRID_DRY_WET] = 1.0f;
    v[LE_IFX_HYBRID_DECAY] = 2.0f;
    v[LE_IFX_HYBRID_MODULATION] = 0.0f;
    v[LE_IFX_HYBRID_TYPE] = (float)want[k].type;
    void* d = calloc(1, fx->size(48000));
    CHECK(d != NULL);
    if (d == NULL) return;
    fx->init(d, 48000, v);
    memset(g_ifx_out, 0, sizeof(g_ifx_out));
    g_ifx_out[0][0] = 1.0f;
    fx->process(d, g_ifx_out[0], g_ifx_out[1], N);
    free(d);
    for (int side = 0; side < 2; ++side) {
      const float* y = g_ifx_out[side];
      int32_t at = 0;
      while (at < N - 4 && fabsf(y[at]) <= 1.0e-7f) ++at;
      CHECK(at == want[k].at[side]);
      for (int i = 0; i < 4; ++i) CHECK(fabsf(y[at + i] - want[k].first[side][i]) < 1.0e-6f);
      for (int q = 0; q < 4; ++q) {
        double e = 0.0;
        for (int32_t i = q * N / 4; i < (q + 1) * N / 4; ++i) e += (double)y[i] * y[i];
        CHECK(fabs(10.0 * log10(e) - want[k].level[side][q]) < 0.01);
      }
    }
  }
  /* Prism, which moves by chance, rings and fades too */
  ifx_burst(N);
  v[LE_IFX_HYBRID_TYPE] = 4.0f;
  ifx_run(LE_INST_FX_HYBRID, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  const double early = ifx_energy(g_ifx_out, 9600, 19200);
  CHECK(early > 1.0e-3 && ifx_energy(g_ifx_out, 38400, 48000) < 0.1 * early);
}

/* The response alone, handed over with the effects. */
static void ifx_respond(const le_inst_fx_sound* sound, const float* v, int32_t n) {
  static le_fx_slot s;
  static float quiet[2][240];
  const int32_t fx = LE_INST_FX_HYBRID;
  memset(quiet, 0, sizeof(quiet));
  CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, sound) == LE_OK);
  le_fx_slot_process(&s, quiet[0], quiet[1], 240, &(le_inst_beat){.bpm = 120.0f});
  memset(g_ifx_out, 0, sizeof(g_ifx_out));
  g_ifx_out[0][0] = 1.0f;
  for (int32_t i = 0; i < n; i += 256) {
    le_fx_slot_process(&s, g_ifx_out[0] + i, g_ifx_out[1] + i, n - i < 256 ? n - i : 256, &(le_inst_beat){.bpm = 120.0f});
  }
  le_fx_slot_clear(&s);
}

static void test_instrument_fx_hybrid_response(void) {
  printf("test_instrument_fx_hybrid_response\n");
  enum { N = 9600, FRAMES = 3000 };
  static float h[4 * FRAMES];
  le_inst_fx_sound sound = {h, FRAMES, 4, 48000};
  float v[LE_IFX_HYBRID_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_HYBRID, v, LE_IFX_HYBRID_PARAMS) == LE_OK);
  v[LE_IFX_HYBRID_ROUTING] = 3.0f;
  v[LE_IFX_HYBRID_EQ_ON] = 0.0f;
  v[LE_IFX_HYBRID_DRY_WET] = 1.0f;
  /* none: silence */
  ifx_respond(NULL, v, N);
  CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
  for (int c = 0; c < 4; ++c) {
    for (int32_t i = 0; i < FRAMES; ++i) h[c * FRAMES + i] = c == 0 ? 0.5f : c == 1 ? 0.25f : 0.0f;
  }
  /* the left input reaches both sides as the first two channels say */
  ifx_respond(&sound, v, N);
  const double left = ifx_energy(g_ifx_out, 0, N);
  CHECK(left > 0.0);
  const float ratio = g_ifx_out[1][1500] / g_ifx_out[0][1500];
  CHECK(fabsf(ratio - 0.5f) < 1.0e-3f);
  /* two channels are a side each: nothing crosses over */
  sound.channels = 2;
  ifx_respond(&sound, v, N);
  CHECK(fabsf(g_ifx_out[0][1500]) > 0.0f && g_ifx_out[1][1500] == 0.0f);
  /* a damaged file's frames are silence */
  const float whole = g_ifx_out[0][1500];
  h[100] = NAN;
  h[200] = INFINITY;
  ifx_respond(&sound, v, N);
  CHECK(fabsf(g_ifx_out[0][1500] / whole - 1.0f) < 1.0e-2f);
  h[100] = h[200] = 0.5f;
  /* the sound was copied, and one at half the rate lasts as long in time */
  sound.sample_rate = 24000;
  ifx_respond(&sound, v, N);
  CHECK(fabsf(g_ifx_out[0][5000]) > 0.0f);
  CHECK(fabsf(g_ifx_out[0][7500]) < 1.0e-4f * fabsf(g_ifx_out[0][5000]));
  /* what is no response is refused, and so is one for another effect */
  static le_fx_slot s;
  const int32_t hybrid = LE_INST_FX_HYBRID, reverb = LE_INST_FX_REVERB;
  sound.sample_rate = 48000;
  CHECK(le_fx_slot_set(&s, 48000, &reverb, 1, NULL, &sound) == LE_ERR_INVALID);
  const le_inst_fx_sound bad[] = {
      {h, FRAMES, 3, 48000}, {h, -1, 2, 48000}, {NULL, FRAMES, 2, 48000}, {h, FRAMES, 2, 0}};
  for (int k = 0; k < 4; ++k) {
    CHECK(le_fx_slot_set(&s, 48000, &hybrid, 1, NULL, &bad[k]) == LE_ERR_INVALID);
  }
  /* 0 frames are none, and strips with a response are freed, taken or not */
  sound.frames = 0;
  CHECK(le_fx_slot_set(&s, 48000, &reverb, 1, NULL, &sound) == LE_OK);
  sound.frames = FRAMES;
  CHECK(le_fx_slot_set(&s, 48000, &hybrid, 1, NULL, &sound) == LE_OK);
  CHECK(le_fx_slot_set(&s, 48000, &hybrid, 1, NULL, &sound) == LE_OK);
  le_fx_slot_clear(&s);
}

static void test_instrument_fx_old_flanger(void) {
  printf("test_instrument_fx_old_flanger\n");
  enum { N = 24000, OFL = LE_INST_FX_OLD_FLANGER };
  static const ifx_setting all[] = {
      {LE_IFX_OFL_TIME, 2.5f}, {LE_IFX_OFL_FEEDBACK, 0}, {LE_IFX_OFL_HIGH_PASS, 20},
      {LE_IFX_OFL_LFO_AMOUNT, 0}, {LE_IFX_OFL_LFO_RATE, 1.3f}, {0, 0}};
  static const ifx_kind kinds[] = {
      {{{0, 0}}, {0.329410f, -0.369552f, -0.446142f, -0.433557f, -0.577289f, 0.438540f}},
      {{{LE_IFX_OFL_HIGH_PASS, 900}},
       {0.329410f, -0.369552f, -0.337448f, -0.294714f, -0.305597f, 0.294714f}},
      {{{LE_IFX_OFL_FEEDBACK, 0.8f}},
       {0.329410f, -0.369552f, -0.443750f, -0.842559f, -0.428883f, 0.664256f}},
      {{{LE_IFX_OFL_FEEDBACK, 0.8f}, {LE_IFX_OFL_POSITIVE, 0}},
       {0.329410f, -0.369552f, -0.350738f, -0.219090f, -1.640620f, 0.256799f}},
      {{{LE_IFX_OFL_ENV_AMOUNT, 0.7f}},
       {0.329410f, -0.369552f, -0.453821f, -0.510361f, -0.665342f, 0.649483f}},
      {{{LE_IFX_OFL_ENV_AMOUNT, -0.7f}, {LE_IFX_OFL_DRY_WET, 0.5f}},
       {0.329410f, -0.369552f, -0.503432f, -0.362751f, -0.005069f, 0.296310f}},
      {{{LE_IFX_OFL_LFO_AMOUNT, 1}, {LE_IFX_OFL_HIGH_PASS, 100}},
       {0.329410f, -0.369552f, -0.035678f, 0.092691f, -0.010912f, 0.579911f}},
      {{{LE_IFX_OFL_LFO_AMOUNT, 1}, {LE_IFX_OFL_HIGH_QUALITY, 1}, {LE_IFX_OFL_LFO_RATE, 20}},
       {0.329410f, -0.369552f, 0.100654f, -0.491740f, 0.021432f, 0.177041f}},
      {{{LE_IFX_OFL_LFO_AMOUNT, 1}, {LE_IFX_OFL_LFO_WAVE, 2}, {LE_IFX_OFL_LFO_SPIN_ON, 1},
        {LE_IFX_OFL_LFO_SPIN, 0.3f}},
       {0.329410f, -0.369552f, -0.627719f, -0.653501f, 0.275330f, 0.102074f}},
      {{{LE_IFX_OFL_LFO_AMOUNT, 1}, {LE_IFX_OFL_LFO_SYNC, 1}, {LE_IFX_OFL_LFO_BEATS, 6},
        {LE_IFX_OFL_LFO_PHASE, 90}, {LE_IFX_OFL_LFO_OFFSET, 90}},
       {0.329410f, -0.369552f, 0.034596f, -0.314098f, -0.406691f, 0.375945f}},
      {{{LE_IFX_OFL_LFO_AMOUNT, 1}, {LE_IFX_OFL_LFO_WAVE, 5}, {LE_IFX_OFL_LFO_RATE, 5}},
       {0.329410f, -0.369552f, -0.183903f, 0.068131f, 0.001207f, 0.191347f}},
      {{{LE_IFX_OFL_FEEDBACK, 0.9f}, {LE_IFX_OFL_LFO_AMOUNT, 0.5f}, {LE_IFX_OFL_HIGH_PASS, 100},
        {LE_IFX_OFL_LFO_WAVE, 1}},
       {0.329410f, -0.369552f, -0.843155f, -0.678517f, 0.162106f, 0.582128f}},
  };
  ifx_kinds_are(OFL, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* the copy is heard 14 ms from the start, and never without its level */
  float v[LE_IFX_OFL_PARAMS];
  CHECK(le_inst_fx_defaults(OFL, v, LE_IFX_OFL_PARAMS) == LE_OK);
  for (int wet = 0; wet < 2; ++wet) {
    v[LE_IFX_OFL_DRY_WET] = (float)wet;
    void* d = calloc(1, le_inst_fx_find(OFL)->size(48000));
    CHECK(d != NULL);
    le_inst_fx_find(OFL)->init(d, 48000, v);
    memcpy(g_ifx_out, g_ifx_in, sizeof(g_ifx_out));
    le_inst_fx_find(OFL)->process(d, g_ifx_out[0], g_ifx_out[1], N);
    free(d);
    int32_t same = 0;
    while (same < N && g_ifx_out[0][same] == g_ifx_in[0][same]) ++same;
    CHECK(wet ? same >= 672 && same < 700 : same == N);
  }
}

static void test_instrument_fx_old_phaser(void) {
  printf("test_instrument_fx_old_phaser\n");
  enum { N = 24000, OPH = LE_INST_FX_OLD_PHASER };
  static const ifx_setting all[] = {{LE_IFX_OPH_LFO_RATE, 1.3f}, {0, 0}};
  static const ifx_kind kinds[] = {
      {{{0, 0}}, {0.295610f, -0.053871f, 0.008242f, -0.008180f, -0.403174f, -0.136752f}},
      {{{LE_IFX_OPH_SPACE, 0}},
       {0.180532f, -0.168949f, 0.043379f, 0.026958f, 0.125596f, 0.392017f}},
      {{{LE_IFX_OPH_POLES, 8}, {LE_IFX_OPH_COLOR, 1}},
       {0.371490f, 0.022009f, -0.121207f, -0.137628f, -0.461551f, -0.195130f}},
      {{{LE_IFX_OPH_FEEDBACK, 0.8f}},
       {0.305249f, -0.026602f, 0.067070f, 0.051477f, -0.262229f, -0.009248f}},
      {{{LE_IFX_OPH_SPACE, 0}, {LE_IFX_OPH_POLES, 8}, {LE_IFX_OPH_FEEDBACK, 0.9f}},
       {0.093252f, -0.111694f, 0.168979f, 0.159349f, -0.283615f, -0.127377f}},
      {{{LE_IFX_OPH_ENV_AMOUNT, 0.8f}, {LE_IFX_OPH_DRY_WET, 0.4f}},
       {0.446686f, -0.324205f, -0.294878f, -0.331101f, -0.393470f, 0.194208f}},
      {{{LE_IFX_OPH_LFO_AMOUNT, 1}},
       {0.295913f, -0.054009f, 0.044339f, -0.003562f, -0.328990f, 0.178101f}},
      {{{LE_IFX_OPH_LFO_AMOUNT, 1}, {LE_IFX_OPH_LFO_WAVE, 2}, {LE_IFX_OPH_LFO_SPIN_ON, 1},
        {LE_IFX_OPH_LFO_SPIN, 0.3f}},
       {0.246548f, -0.103265f, -0.223546f, -0.296559f, -0.091211f, 0.184720f}},
      {{{LE_IFX_OPH_LFO_AMOUNT, 0.6f}, {LE_IFX_OPH_LFO_SYNC, 1}, {LE_IFX_OPH_LFO_BEATS, 6},
        {LE_IFX_OPH_LFO_OFFSET, 90}, {LE_IFX_OPH_LFO_PHASE, 90}},
       {0.424569f, -0.054016f, -0.064284f, -0.005153f, -0.103789f, -0.016533f}},
      {{{LE_IFX_OPH_LFO_AMOUNT, 1}, {LE_IFX_OPH_LFO_WAVE, 5}, {LE_IFX_OPH_LFO_RATE, 5}},
       {0.295610f, -0.053871f, 0.008242f, -0.008180f, -0.102769f, 0.219766f}},
  };
  ifx_kinds_are(OPH, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* the left goes through both rows, the right through none */
  float v[LE_IFX_OPH_PARAMS];
  CHECK(le_inst_fx_defaults(OPH, v, LE_IFX_OPH_PARAMS) == LE_OK);
  for (int side = 0; side < 2; ++side) {
    ifx_tones();
    memset(g_ifx_in[side], 0, sizeof(g_ifx_in[side]));
    ifx_run(OPH, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    double heard = 0.0;
    for (int32_t i = 0; i < N; ++i) heard += fabs(g_ifx_out[side][i]);
    CHECK(side ? heard > 100.0 : heard == 0.0);
  }
}

static void test_instrument_fx_old_redux(void) {
  printf("test_instrument_fx_old_redux\n");
  enum { N = 24000, ORX = LE_INST_FX_OLD_REDUX };
  static const ifx_setting all[] = {{0, 0}};
  static const ifx_kind kinds[] = {
      {{{LE_IFX_ORX_BITS_ON, 1}},
       {0.329386f, -0.369579f, -0.250008f, -0.282846f, -0.250008f, 0.282815f}},
      {{{LE_IFX_ORX_BITS_ON, 1}, {LE_IFX_ORX_BITS, 8}},
       {0.333333f, -0.372549f, -0.254902f, -0.286274f, -0.254902f, 0.286275f}},
      {{{LE_IFX_ORX_BITS_ON, 1}, {LE_IFX_ORX_BITS, 1}},
       {1.000000f, -1.000000f, -1.000000f, -1.000000f, -1.000000f, 1.000000f}},
      {{{LE_IFX_ORX_HARD, 9}},
       {0.298418f, -0.354965f, -0.083238f, -0.306193f, -0.179303f, 0.345885f}},
      {{{LE_IFX_ORX_HARD, 200}},
       {0.000000f, 0.000000f, -0.160892f, -0.294793f, -0.185828f, 0.294793f}},
      {{{LE_IFX_ORX_HARD_ON, 0}, {LE_IFX_ORX_SOFT, 2.5f}},
       {0.328038f, -0.362597f, -0.160892f, -0.294793f, -0.185828f, 0.294793f}},
      {{{LE_IFX_ORX_BITS_ON, 1}, {LE_IFX_ORX_BITS, 5}, {LE_IFX_ORX_HARD_ON, 0},
        {LE_IFX_ORX_SOFT, 6.4f}},
       {0.096774f, -0.354839f, -0.032258f, -0.354839f, -0.096774f, 0.354839f}},
  };
  ifx_kinds_are(ORX, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* new, it changes nothing */
  float v[LE_IFX_ORX_PARAMS];
  CHECK(le_inst_fx_defaults(ORX, v, LE_IFX_ORX_PARAMS) == LE_OK);
  ifx_run(ORX, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(memcmp(g_ifx_out[0], g_ifx_in[0], sizeof(float) * N) == 0);
  /* past full scale it stays there above, and is silent below */
  v[LE_IFX_ORX_BITS_ON] = 1.0f;
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = 1.2f;
    g_ifx_in[1][i] = -1.2f;
  }
  ifx_run(ORX, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(g_ifx_out[0][N - 1] == 1.0f && g_ifx_out[1][N - 1] == 0.0f);
}

static void test_instrument_fx_filter_delay(void) {
  printf("test_instrument_fx_filter_delay\n");
  enum { N = 48000, FDL = LE_INST_FX_FILTER_DELAY };
  static const ifx_setting all[] = {
      {LE_IFX_FDL_FREQUENCY_1, 1000}, {LE_IFX_FDL_FREQUENCY_2, 1000},
      {LE_IFX_FDL_FREQUENCY_3, 1000}, {LE_IFX_FDL_SYNC_1, 0}, {LE_IFX_FDL_SYNC_2, 0},
      {LE_IFX_FDL_SYNC_3, 0}, {LE_IFX_FDL_VOLUME_1, 1}, {LE_IFX_FDL_VOLUME_2, 1},
      {LE_IFX_FDL_VOLUME_3, 1}, {LE_IFX_FDL_TIME_1, 5}, {LE_IFX_FDL_TIME_2, 12.3f},
      {LE_IFX_FDL_TIME_3, 20.7f}, {LE_IFX_FDL_FEEDBACK_1, 0.3f}, {LE_IFX_FDL_FEEDBACK_2, 0.5f},
      {LE_IFX_FDL_FEEDBACK_3, 0.3f}, {LE_IFX_FDL_DRY, 1}, {0, 0}};
  static const ifx_kind kinds[] = {
      {{{0, 0}}, {0.329410f, -0.369552f, -0.259589f, -0.117848f, 0.016879f, -0.015855f}},
      {{{LE_IFX_FDL_FILTER_1, 0}, {LE_IFX_FDL_FILTER_2, 0}, {LE_IFX_FDL_FILTER_3, 0}},
       {0.329410f, -0.369552f, -0.607337f, -0.538444f, -0.337974f, 0.526368f}},
      {{{LE_IFX_FDL_FREQUENCY_1, 100}, {LE_IFX_FDL_FREQUENCY_2, 100},
        {LE_IFX_FDL_FREQUENCY_3, 100}, {LE_IFX_FDL_WIDTH_1, 9}, {LE_IFX_FDL_WIDTH_2, 9},
        {LE_IFX_FDL_WIDTH_3, 9}},
       {0.329410f, -0.369552f, -0.441339f, -0.476942f, -0.051451f, 0.647635f}},
      {{{LE_IFX_FDL_MODE, 0}},
       {0.329410f, -0.369552f, -0.261527f, -0.084876f, 0.016472f, -0.016103f}},
      {{{LE_IFX_FDL_MODE, 2}},
       {0.329410f, -0.369552f, -0.199618f, -0.079172f, 0.078102f, 0.008386f}},
      {{{LE_IFX_FDL_DRY, 0}, {LE_IFX_FDL_VOLUME_1, 0.5f}, {LE_IFX_FDL_VOLUME_2, 0.5f},
        {LE_IFX_FDL_VOLUME_3, 0.5f}},
       {0.000000f, 0.000000f, -0.004795f, 0.082497f, 0.133439f, -0.149349f}},
      {{{LE_IFX_FDL_PAN_1, 0.4f}, {LE_IFX_FDL_PAN_2, 0.4f}, {LE_IFX_FDL_PAN_3, 0.4f}},
       {0.329410f, -0.369552f, -0.211044f, -0.206388f, -0.276625f, 0.230589f}},
      {{{LE_IFX_FDL_SYNC_1, 1}, {LE_IFX_FDL_SYNC_2, 1}, {LE_IFX_FDL_SYNC_3, 1},
        {LE_IFX_FDL_BEATS_1, 0}, {LE_IFX_FDL_BEATS_2, 0}, {LE_IFX_FDL_BEATS_3, 0},
        {LE_IFX_FDL_SWING_1, -0.1f}, {LE_IFX_FDL_SWING_2, -0.1f}, {LE_IFX_FDL_SWING_3, -0.1f}},
       {0.329410f, -0.369552f, -0.250000f, -0.282843f, -0.250000f, 0.282843f}},
  };
  ifx_kinds_are(FDL, all, kinds, sizeof(kinds) / sizeof(kinds[0]));
  /* the left's alone: three sixteenths at the tempo, once, on the left */
  float v[LE_IFX_FDL_PARAMS];
  CHECK(le_inst_fx_defaults(FDL, v, LE_IFX_FDL_PARAMS) == LE_OK);
  v[LE_IFX_FDL_IN_2] = v[LE_IFX_FDL_IN_3] = v[LE_IFX_FDL_FILTER_1] = 0.0f;
  v[LE_IFX_FDL_FEEDBACK_1] = v[LE_IFX_FDL_DRY] = 0.0f;
  v[LE_IFX_FDL_VOLUME_1] = 1.0f;
  v[LE_IFX_FDL_MODE] = 2.0f;
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  g_ifx_in[0][100] = g_ifx_in[1][100] = 1.0f;
  for (int fast = 0; fast < 2; ++fast) {
    const int32_t late = fast ? 9001 : 18001; /* a hair over the whole frame */
    ifx_run(FDL, v, NULL, 48000, N, 64, fast ? 240.0f : 120.0f, g_ifx_out);
    for (int32_t i = 0; i < N; ++i) {
      const float want = i == 100 + late ? 1.0f : 0.0f;
      CHECK(fabsf(g_ifx_out[0][i] - want) < 1e-6f && fabsf(g_ifx_out[1][i]) < 1e-6f);
    }
  }
  /* off to a jump while the first fade still runs and, a second later, back:
   * no louder than it was */
  static const int32_t frames[3] = {480, 48000, 4800};
  const le_inst_fx* e = le_inst_fx_find(FDL);
  void* d = calloc(1, e->size(48000));
  CHECK(d != NULL);
  v[LE_IFX_FDL_SYNC_1] = 0.0f;
  for (int turn = 0; turn < 3; ++turn) {
    v[LE_IFX_FDL_MODE] = turn == 1 ? 2.0f : 1.0f;
    if (turn == 0) {
      e->init(d, 48000, v);
    } else {
      e->set_values(d, v);
    }
    for (int32_t i = 0; i < N; ++i) g_ifx_out[0][i] = g_ifx_out[1][i] = 0.5f;
    e->process(d, g_ifx_out[0], g_ifx_out[1], frames[turn]);
    CHECK(ifx_peak(g_ifx_out, frames[turn]) < 0.51f);
  }
  free(d);
}

static void test_instrument_fx_roar(void) {
  printf("test_instrument_fx_roar\n");
  enum { N = 24000, ROA = LE_INST_FX_ROAR };
  /* one stage */
  static const ifx_setting all0[] = {{LE_IFX_ROA_COMPRESSION, 0}, {LE_IFX_ROA_FILTER_ON_1, 0},
      {LE_IFX_ROA_FILTER_ON_2, 0}, {LE_IFX_ROA_FILTER_ON_3, 0}, {LE_IFX_ROA_ROUTING, 0}, {0, 0}};
  static const ifx_kind kinds0[] = {
      {{{LE_IFX_ROA_COMPRESSION, 0.25f}, {LE_IFX_ROA_FILTER_ON_1, 1}, {LE_IFX_ROA_FILTER_ON_2, 1},
        {LE_IFX_ROA_FILTER_ON_3, 1}, {LE_IFX_ROA_ROUTING, 3}},
       {-0.228467f, -0.047077f, -0.164580f, 0.265962f, 0.237123f, -0.254469f}},
      {{{LE_IFX_ROA_SHAPER_1, 0}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.559267f, -0.762071f, -0.744500f, -0.606042f, -0.625061f, 0.510768f}},
      {{{LE_IFX_ROA_SHAPER_1, 1}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.560539f, -0.761732f, -0.746521f, -0.609195f, -0.628051f, 0.514805f}},
      {{{LE_IFX_ROA_SHAPER_1, 2}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.437761f, -0.796285f, -0.634628f, -0.521790f, -0.535996f, 0.576603f}},
      {{{LE_IFX_ROA_SHAPER_1, 3}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.619981f, -0.858697f, -0.818705f, -0.646480f, -0.667959f, 0.539431f}},
      {{{LE_IFX_ROA_SHAPER_1, 4}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.701725f, -0.646690f, -0.753505f, -0.575007f, -0.569498f, 0.562062f}},
      {{{LE_IFX_ROA_SHAPER_1, 5}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.982755f, -0.170251f, -0.553105f, -0.447389f, -0.506620f, 0.546694f}},
      {{{LE_IFX_ROA_SHAPER_1, 6}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.791440f, 0.839968f, 0.136826f, 0.171136f, -0.041613f, 0.165871f}},
      {{{LE_IFX_ROA_SHAPER_1, 7}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.356724f, -0.031958f, -0.631798f, -0.558247f, -0.682339f, 0.386503f}},
      {{{LE_IFX_ROA_SHAPER_1, 8}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.340624f, -0.475910f, -0.464479f, -0.416790f, -0.532938f, 0.541718f}},
      {{{LE_IFX_ROA_SHAPER_1, 9}, {LE_IFX_ROA_AMOUNT_1, 0.5f}, {LE_IFX_ROA_BIAS_1, 0.3f}},
       {0.036387f, 0.272883f, -0.321994f, -0.247322f, -0.593787f, 0.068868f}},
      {{{LE_IFX_ROA_TONE, 0.6f}, {LE_IFX_ROA_TONE_HZ, 300}},
       {0.098989f, -0.272536f, -0.484107f, 0.046863f, -0.034188f, -0.046669f}},
      {{{LE_IFX_ROA_TONE, 0.6f}, {LE_IFX_ROA_TONE_HZ, 300}, {LE_IFX_ROA_COLOR, 1},
        {LE_IFX_ROA_AMOUNT_1, 0.5f}},
       {0.224684f, -0.610883f, -1.000000f, -0.314185f, -0.263328f, 0.300569f}},
      {{{LE_IFX_ROA_COMPRESSION, 0.8f}, {LE_IFX_ROA_INPUT, 3}},
       {0.610271f, -0.821817f, -0.220399f, -0.175709f, -0.116127f, 0.118527f}},
      {{{LE_IFX_ROA_COMPRESSION, 0.8f}, {LE_IFX_ROA_INPUT, 3}, {LE_IFX_ROA_COMPRESSOR_PASS, 0}},
       {0.543887f, -0.800037f, -0.224907f, -0.205716f, -0.124637f, 0.153332f}},
      {{{LE_IFX_ROA_FILTER_ON_1, 1}, {LE_IFX_ROA_FREQUENCY_1, 900}, {LE_IFX_ROA_LFO1_TIME, 0},
        {LE_IFX_ROA_LFO1_HZ, 10}, {LE_IFX_ROA_LFO1_WAVE, 0}, {LE_IFX_ROA_LFO1_MORPH, 0.4f},
        {ROA_MOVE(7, 0), 0.5f}},
       {0.119305f, -0.403528f, -0.219660f, -0.327346f, -0.129403f, 0.356434f}},
      {{{LE_IFX_ROA_AMOUNT_1, 0.6f}, {LE_IFX_ROA_LFO2_SYNC, -6}, {LE_IFX_ROA_LFO2_MORPH, -0.5f},
        {ROA_MOVE(4, 1), -0.7f}},
       {0.638118f, -0.875756f, -0.739347f, -0.602428f, -0.584255f, 0.611602f}},
      {{{LE_IFX_ROA_LFO1_TIME, 4}, {LE_IFX_ROA_LFO1_SIXTEENTHS, 1}, {LE_IFX_ROA_LFO1_WAVE, 3},
        {ROA_MOVE(29, 0), 0.2f}, {ROA_MOVE(30, 0), 0.5f}},
       {0.302689f, -0.422372f, -0.360763f, -0.342245f, -0.708857f, 0.906838f}},
      {{{LE_IFX_ROA_AMOUNT_1, 0.3f}, {LE_IFX_ROA_LFO1_SYNC, -6}, {LE_IFX_ROA_LFO1_WAVE, 2},
        {ROA_MOVE(5, 0), 0.4f}},
       {0.651548f, -0.872678f, -0.824895f, -0.709219f, 0.265573f, 0.286532f}},
      {{{LE_IFX_ROA_ENV_AMOUNT, 2}, {LE_IFX_ROA_ENV_THRESHOLD, 0.05f}, {ROA_MOVE(6, 2), -0.5f}},
       {0.012921f, -0.061656f, -0.024053f, -0.020766f, -0.015106f, 0.019396f}},
      {{{LE_IFX_ROA_ENV_AMOUNT, 2}, {LE_IFX_ROA_ENV_HOLD, 0}, {ROA_MOVE(1, 2), 0.5f},
        {LE_IFX_ROA_MODULATION, 1.5f}},
       {0.089628f, -0.231919f, -0.559407f, 0.162760f, -0.154788f, -0.163446f}},
      {{{LE_IFX_ROA_AMOUNT_1, 0.6f}, {LE_IFX_ROA_LFO1_SYNC, -6}, {LE_IFX_ROA_LFO2_SYNC, -4},
        {ROA_MOVE(31, 1), 0.5f}, {ROA_MOVE(4, 0), 0.7f}},
       {0.583577f, -0.792708f, -0.740250f, -0.603462f, -0.561646f, 0.535510f}},
      {{{LE_IFX_ROA_HIGH_QUALITY, 1}, {LE_IFX_ROA_SHAPER_1, 1}, {LE_IFX_ROA_AMOUNT_1, 0.6f}},
       {0.248712f, -0.723388f, -0.488205f, -0.573249f, -0.560295f, 0.539270f}},
      {{{LE_IFX_ROA_HIGH_QUALITY, 1}, {LE_IFX_ROA_SHAPER_1, 1}, {LE_IFX_ROA_AMOUNT_1, 0.6f},
        {LE_IFX_ROA_ROUTING, 1}, {LE_IFX_ROA_DRY_WET, 0.5f}},
       {0.404833f, -0.499768f, -0.426709f, -0.490337f, -0.566992f, 0.473400f}},
  };
  ifx_kinds_are(ROA, all0, kinds0, sizeof(kinds0) / sizeof(kinds0[0]));
  /* its filter */
  static const ifx_setting all1[] = {{LE_IFX_ROA_COMPRESSION, 0}, {LE_IFX_ROA_FILTER_ON_1, 0},
      {LE_IFX_ROA_FILTER_ON_2, 0}, {LE_IFX_ROA_FILTER_ON_3, 0}, {LE_IFX_ROA_ROUTING, 0},
      {LE_IFX_ROA_FILTER_ON_1, 1}, {LE_IFX_ROA_FILTER_FIRST_1, 1}, {LE_IFX_ROA_FREQUENCY_1, 900},
      {LE_IFX_ROA_RESONANCE_1, 0.4f}, {LE_IFX_ROA_MORPH_1, 0.3f}, {LE_IFX_ROA_PEAK_1, 2}, {0, 0}};
  static const ifx_kind kinds1[] = {
      {{{LE_IFX_ROA_FILTER_1, 0}},
       {0.138136f, -0.439283f, -0.259835f, -0.435817f, -0.342546f, 0.434487f}},
      {{{LE_IFX_ROA_FILTER_1, 1}},
       {-0.121626f, -0.111867f, -0.064370f, 0.100254f, 0.197407f, -0.100199f}},
      {{{LE_IFX_ROA_FILTER_1, 2}},
       {0.231752f, 0.054799f, -0.048265f, 0.060405f, -0.042781f, -0.060406f}},
      {{{LE_IFX_ROA_FILTER_1, 3}},
       {0.358304f, -0.388884f, -0.306357f, -0.381054f, -0.382121f, 0.379664f}},
      {{{LE_IFX_ROA_FILTER_1, 4}},
       {0.205930f, -0.515682f, -0.383817f, -0.247999f, -0.130289f, 0.246478f}},
      {{{LE_IFX_ROA_FILTER_1, 5}},
       {-0.072613f, -0.098721f, -0.072697f, 0.110268f, 0.185025f, -0.110214f}},
      {{{LE_IFX_ROA_FILTER_1, 6}},
       {0.277480f, -0.349896f, -0.285123f, -0.352525f, -0.391671f, 0.351112f}},
      {{{LE_IFX_ROA_FILTER_1, 7}},
       {0.608677f, 0.292006f, 0.306638f, -0.286662f, -0.505112f, 0.285825f}},
      {{{LE_IFX_ROA_FILTER_1, 8}},
       {-0.259530f, 0.004249f, -0.348379f, -0.443991f, -0.268171f, 0.424304f}},
  };
  ifx_kinds_are(ROA, all1, kinds1, sizeof(kinds1) / sizeof(kinds1[0]));
  /* several */
  static const ifx_setting all2[] = {{LE_IFX_ROA_COMPRESSION, 0}, {LE_IFX_ROA_FILTER_ON_1, 0},
      {LE_IFX_ROA_FILTER_ON_2, 0}, {LE_IFX_ROA_FILTER_ON_3, 0}, {LE_IFX_ROA_ROUTING, 0},
      {LE_IFX_ROA_AMOUNT_1, 0.4f}, {LE_IFX_ROA_SHAPER_2, 3}, {LE_IFX_ROA_AMOUNT_2, 0.4f},
      {LE_IFX_ROA_SHAPER_3, 5}, {LE_IFX_ROA_AMOUNT_3, 0.4f}, {LE_IFX_ROA_BLEND, 0.3f},
      {LE_IFX_ROA_DRY_WET, 0.8f}, {0, 0}};
  static const ifx_kind kinds2[] = {
      {{{LE_IFX_ROA_ROUTING, 1}},
       {0.564023f, -0.746877f, -0.689040f, -0.565428f, -0.558772f, 0.525497f}},
      {{{LE_IFX_ROA_ROUTING, 2}},
       {0.558320f, -0.740520f, -0.682650f, -0.564859f, -0.554742f, 0.528127f}},
      {{{LE_IFX_ROA_ROUTING, 3}},
       {-0.385841f, -0.263948f, -0.332574f, 0.657689f, 0.613336f, -0.594015f}},
      {{{LE_IFX_ROA_ROUTING, 4}},
       {0.067688f, -0.417871f, -0.401342f, -0.559919f, -0.145278f, 0.316279f}},
      {{{LE_IFX_ROA_ROUTING, 5}, {LE_IFX_ROA_FEEDBACK, 0.6f}, {LE_IFX_ROA_FEEDBACK_TIME, 0.005f}},
       {0.548725f, -0.724668f, -0.388645f, -0.575792f, -0.731781f, 0.594065f}},
  };
  ifx_kinds_are(ROA, all2, kinds2, sizeof(kinds2) / sizeof(kinds2[0]));
  /* fed back */
  static const ifx_setting all3[] = {{LE_IFX_ROA_COMPRESSION, 0}, {LE_IFX_ROA_FILTER_ON_1, 0},
      {LE_IFX_ROA_FILTER_ON_2, 0}, {LE_IFX_ROA_FILTER_ON_3, 0}, {LE_IFX_ROA_ROUTING, 0},
      {LE_IFX_ROA_FEEDBACK, 0.8f}, {LE_IFX_ROA_FEEDBACK_TIME, 0.004f},
      {LE_IFX_ROA_FEEDBACK_HZ, 800}, {LE_IFX_ROA_FEEDBACK_WIDTH, 4}, {0, 0}};
  static const ifx_kind kinds3[] = {
      {{{0, 0}},
       {0.272617f, -0.467449f, -0.295219f, -0.461229f, -0.001660f, 0.459499f}},
      {{{LE_IFX_ROA_FEEDBACK_MODE, 4}, {LE_IFX_ROA_FEEDBACK_NOTE, 60},
        {LE_IFX_ROA_FEEDBACK_INVERT, 1}},
       {0.272617f, -0.467449f, -0.213348f, -0.160647f, -0.403477f, 0.161263f}},
      {{{LE_IFX_ROA_FEEDBACK_MODE, 2}, {LE_IFX_ROA_FEEDBACK_SYNC, -7}},
       {0.272617f, -0.467449f, -0.385946f, -0.406691f, -0.454583f, 0.336915f}},
      {{{LE_IFX_ROA_FEEDBACK_MODE, 4}, {LE_IFX_ROA_FEEDBACK_NOTE, 60}, {LE_IFX_ROA_LFO1_SYNC, -5},
        {ROA_MOVE(26, 0), 0.4f}},
       {0.272617f, -0.467449f, -0.133941f, -0.159904f, -0.110809f, 0.387914f}},
  };
  ifx_kinds_are(ROA, all3, kinds3, sizeof(kinds3) / sizeof(kinds3[0]));
  /* the two curves that use chance: as loud as they should be */
  float v[LE_IFX_ROA_PARAMS];
  static const double loud[2] = {12490.0, 23879.0};
  for (int k = 0; k < 2; ++k) {
    CHECK(le_inst_fx_defaults(ROA, v, LE_IFX_ROA_PARAMS) == LE_OK);
    for (const ifx_setting* s = all0; s->p != 0; ++s) v[s->p] = s->to;
    v[LE_IFX_ROA_SHAPER_1] = (float)(10 + k);
    v[LE_IFX_ROA_AMOUNT_1] = 0.5f;
    ifx_run(ROA, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(fabs(ifx_energy(g_ifx_out, 0, N) / loud[k] - 1.0) < 0.1);
  }
  /* with every stage off there is only the dry sound */
  CHECK(le_inst_fx_defaults(ROA, v, LE_IFX_ROA_PARAMS) == LE_OK);
  v[LE_IFX_ROA_ON_1] = v[LE_IFX_ROA_ON_2] = v[LE_IFX_ROA_ON_3] = 0.0f;
  v[LE_IFX_ROA_ROUTING] = 0.0f;
  v[LE_IFX_ROA_DRY_WET] = 0.5f;
  ifx_run(ROA, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  for (int32_t i = 0; i < N; ++i) CHECK(g_ifx_out[0][i] == 0.5f * g_ifx_in[0][i]);
  /* the noise moves what it is told to, and only then */
  CHECK(le_inst_fx_defaults(ROA, v, LE_IFX_ROA_PARAMS) == LE_OK);
  ifx_run(ROA, v, NULL, 48000, N, 64, 0.0f, g_ifx_ref);
  for (int type = 0; type < 4; ++type) {
    v[LE_IFX_ROA_NOISE_TYPE] = (float)type;
    v[LE_IFX_ROA_NOISE_SYNC] = -6.0f;
    v[ROA_MOVE(29, 3)] = 0.0f;
    ifx_run(ROA, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    CHECK(memcmp(g_ifx_out[0], g_ifx_ref[0], sizeof(float) * N) == 0);
    v[ROA_MOVE(29, 3)] = 0.5f;
    ifx_run(ROA, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
    float least = INFINITY, most = 0.0f;
    for (int32_t i = 0; i < N; ++i) {
      if (fabsf(g_ifx_ref[1][i]) < 0.1f || fabsf(g_ifx_out[1][i]) >= 1.0f) continue;
      const float by = g_ifx_out[1][i] / g_ifx_ref[1][i];
      least = fminf(least, by);
      most = fmaxf(most, by);
    }
    CHECK(most > 1.2f * least && least > 0.03f && most < 33.0f);
  }
  /* two waves at their top send its rate past the sample rate: the noise
   * still only goes from -1 to 1, which is half to twice the output */
  CHECK(le_inst_fx_defaults(ROA, v, LE_IFX_ROA_PARAMS) == LE_OK);
  v[LE_IFX_ROA_LFO1_WAVE] = v[LE_IFX_ROA_LFO2_WAVE] = 2.0f;
  v[LE_IFX_ROA_LFO1_SYNC] = v[LE_IFX_ROA_LFO2_SYNC] = 3.0f;
  v[LE_IFX_ROA_NOISE_SYNC] = -6.0f;
  v[ROA_MOVE(35, 0)] = v[ROA_MOVE(35, 1)] = -1.0f;
  v[ROA_MOVE(29, 3)] = 0.1f;
  for (int type = 0; type < 4; ++type) {
    v[LE_IFX_ROA_NOISE_TYPE] = (float)type;
    ifx_run(ROA, v, NULL, 48000, N, 64, 120.0f, g_ifx_out);
    int within = 1;
    for (int32_t i = 0; i < N; ++i) {
      const float dry = fabsf(g_ifx_ref[1][i]), wet = fabsf(g_ifx_out[1][i]);
      within &= wet < 2.01f * dry + 1e-5f && wet > 0.49f * dry - 1e-5f;
    }
    CHECK(within);
  }
}

/* What is fed back goes on for as long as there is sound, and then dies. */
static void test_instrument_fx_roar_gate(void) {
  printf("test_instrument_fx_roar_gate\n");
  enum { N = 48000, ROA = LE_INST_FX_ROAR };
  float v[LE_IFX_ROA_PARAMS];
  CHECK(le_inst_fx_defaults(ROA, v, LE_IFX_ROA_PARAMS) == LE_OK);
  v[LE_IFX_ROA_FEEDBACK] = 1.0f;
  v[LE_IFX_ROA_AMOUNT_1] = v[LE_IFX_ROA_AMOUNT_2] = v[LE_IFX_ROA_AMOUNT_3] = 0.8f;
  double heard[2];
  const le_inst_fx* e = le_inst_fx_find(ROA);
  for (int gate = 0; gate < 2; ++gate) {
    v[LE_IFX_ROA_FEEDBACK_GATE] = (float)gate;
    void* d = calloc(1, e->size(48000));
    CHECK(d != NULL);
    e->init(d, 48000, v);
    ifx_burst(N);
    for (int second = 0; second < 7; ++second) {
      memcpy(g_ifx_out, g_ifx_in, sizeof(g_ifx_out));
      e->process(d, g_ifx_out[0], g_ifx_out[1], N);
      memset(g_ifx_in, 0, sizeof(g_ifx_in));
    }
    heard[gate] = ifx_energy(g_ifx_out, 0, N);
    /* forgotten, it is silent at once */
    CHECK(e->reset(d) == 1);
    memset(g_ifx_out, 0, sizeof(g_ifx_out));
    e->process(d, g_ifx_out[0], g_ifx_out[1], N);
    CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
    free(d);
  }
  CHECK(heard[0] > 100.0 && heard[1] < 1e-6);
}

/* Any settings at all give a sound that is one. */
static void test_instrument_fx_roar_any(void) {
  printf("test_instrument_fx_roar_any\n");
  enum { N = 3000, ROA = LE_INST_FX_ROAR };
  const le_inst_fx* e = le_inst_fx_find(ROA);
  static const int32_t rates[3] = {44100, 48000, 96000};
  uint32_t seed = 4242;
  ifx_burst(N);
  for (int32_t i = N / 10; i < N; ++i) g_ifx_in[0][i] = 4.0f * g_ifx_in[0][i % (N / 10)];
  for (int turn = 0; turn < 300; ++turn) {
    float v[LE_IFX_ROA_PARAMS];
    for (int32_t p = 0; p < LE_IFX_ROA_PARAMS; ++p) {
      seed = seed * 1664525u + 1013904223u;
      const float at = (float)(seed >> 8) * 0x1p-24f;
      const float lo = e->clamp(p, -1.0e9f), hi = e->clamp(p, 1.0e9f);
      const int32_t how = (seed >> 3) % 8;
      v[p] = e->clamp(p, how == 0 ? lo : how == 1 ? hi : lo + at * (hi - lo));
      if (p >= LE_IFX_ROA_MATRIX && how > 3) v[p] = 0.0f;
    }
    v[0] = v[LE_IFX_ROA_DRY_WET] = 1.0f;
    ifx_run(ROA, v, NULL, rates[turn % 3], N, 256, 120.0f, g_ifx_out);
    CHECK(ifx_peak(g_ifx_out, N) < 5.0f);
  }
}

/* Strokes that die away, on the left of two tones. */
static void ifx_strokes(int32_t n, float by) {
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int32_t i = 0; i < n; ++i) {
    const double e = by * exp(-(double)(i % 6000) / 1500.0);
    g_ifx_in[0][i] = (float)(e * (0.5 * sin(0.05 * i) + 0.3 * sin(0.31 * i)));
    g_ifx_in[1][i] = (float)(e * 0.6 * sin(0.083 * i + 1.0));
  }
}

/* `v` as the strokes come out, once it has caught up: at frames 100, 3000,
 * 7000, 12000 and 20000 on the left, 3000 and 12000 on the right. */
static void spt_is_like(const float* v, int32_t rate, const float* want, int32_t wants) {
  static const int32_t at[7] = {100, 3000, 7000, 12000, 20000, 3000, 12000};
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_SPECTRAL_TIME);
  const int32_t late = e->latency(rate, v);
  void* d = calloc(1, e->size(rate));
  CHECK(d != NULL);
  e->init(d, rate, v);
  memcpy(g_ifx_out, g_ifx_in, sizeof(g_ifx_out));
  e->process(d, g_ifx_out[0], g_ifx_out[1], 24000 + late);
  free(d);
  for (int32_t k = 0; k < wants; ++k) {
    const float got = g_ifx_out[k < 5 ? 0 : 1][late + at[k]];
    if (!(fabsf(got - want[k]) < 1e-4f)) printf("  %d: %g for %g\n", k, got, want[k]);
    CHECK(fabsf(got - want[k]) < 1e-4f);
  }
}

static void spt_settings(float* v, const ifx_setting* set, int32_t n) {
  CHECK(le_inst_fx_defaults(LE_INST_FX_SPECTRAL_TIME, v, LE_IFX_SPT_PARAMS) == LE_OK);
  v[LE_IFX_SPT_TIME] = 0.05f;
  v[LE_IFX_SPT_FEEDBACK] = 0.5f;
  v[LE_IFX_SPT_DELAY_DRY_WET] = v[LE_IFX_SPT_DRY_WET] = 1.0f;
  for (int32_t i = 0; i < n && set[i].p != 0; ++i) v[set[i].p] = set[i].to;
}

static void test_instrument_fx_spectral_time(void) {
  printf("test_instrument_fx_spectral_time\n");
  static const struct {
    ifx_setting set[12];
    float want[7];
  } kinds[] = {
      {{{LE_IFX_SPT_DELAY, 0}},
       {-0.561907f, -0.044783f, -0.131419f, 0.126125f, 0.030079f, -0.078808f, -0.538527f}},
      {{{0, 0}},
       {0.000000f, 0.084240f, -0.034921f, -0.112104f, 0.021415f, 0.300659f, -0.061185f}},
      {{{LE_IFX_SPT_RESOLUTION, 0}},
       {0.000000f, -0.012049f, 0.052035f, -0.019667f, -0.034153f, -0.350124f, 0.067292f}},
      {{{LE_IFX_SPT_RESOLUTION, 3}},
       {0.000001f, -0.151464f, 0.041124f, -0.019231f, -0.008366f, -0.316706f, -0.058643f}},
      {{{LE_IFX_SPT_TILT, 0.1f}},
       {0.000000f, -0.000713f, 0.101739f, -0.268530f, 0.019821f, -0.001746f, -0.047004f}},
      {{{LE_IFX_SPT_TILT, -0.1f}, {LE_IFX_SPT_SPREAD, 1}},
       {0.000000f, -0.000069f, -0.071585f, -0.432027f, 0.049831f, -0.001746f, -0.047004f}},
      {{{LE_IFX_SPT_SPRAY, 0.1f}},
       {0.000000f, 0.044128f, -0.063087f, 0.116104f, 0.082679f, -0.011916f, 0.025854f}},
      {{{LE_IFX_SPT_SPRAY, 0.1f}, {LE_IFX_SPT_MASK, 0.8f}, {LE_IFX_SPT_SPREAD, 0.5f}},
       {0.000000f, -0.057251f, -0.110420f, -0.017893f, 0.091761f, 0.303456f, -0.059395f}},
      {{{LE_IFX_SPT_SPRAY, 0.1f}, {LE_IFX_SPT_MASK, -0.3f}},
       {0.000000f, 0.040594f, 0.008233f, -0.007428f, 0.042277f, -0.000353f, 0.029318f}},
      {{{LE_IFX_SPT_SPRAY, 0.1f}, {LE_IFX_SPT_MASK, -0.9f}},
       {0.000000f, 0.148183f, 0.047264f, -0.145730f, 0.016234f, 0.299299f, -0.059364f}},
      {{{LE_IFX_SPT_SPRAY, 0.1f}, {LE_IFX_SPT_MASK, 0.4f}},
       {0.000000f, -0.010512f, 0.031784f, -0.221926f, 0.054836f, -0.057170f, 0.011418f}},
      {{{LE_IFX_SPT_SHIFT, 100}},
       {0.000000f, -0.388485f, 0.072315f, 0.145295f, 0.001300f, -0.316917f, 0.119726f}},
      {{{LE_IFX_SPT_TIME_UNIT, 4}, {LE_IFX_SPT_SIXTEENTHS, 1}},
       {0.000000f, 0.000000f, 0.000000f, 0.058421f, -0.069838f, 0.000000f, 0.072135f}},
      {{{LE_IFX_SPT_DELAY_DRY_WET, 0.5f}, {LE_IFX_SPT_DRY_WET, 0.4f}},
       {-0.686394f, -0.023939f, -0.173281f, 0.113163f, 0.044562f, 0.013532f, -0.680373f}},
      {{{LE_IFX_SPT_DELAY_DRY_WET, 0.5f}, {LE_IFX_SPT_DRY_WET, 0.4f}, {LE_IFX_SPT_DRY_AT_ONCE, 1}},
       {-0.481195f, -0.118535f, -0.151224f, 0.051792f, -0.007233f, -0.115108f, -0.491029f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_DELAY, 0},
        {LE_IFX_SPT_FADE_IN, 0.05f}},
       {-0.434288f, 0.337342f, -0.099597f, -0.033767f, -0.047951f, -0.311317f, -0.084211f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_DELAY, 0},
        {LE_IFX_SPT_RETRIGGER, 1}, {LE_IFX_SPT_FADE_IN, 0.03f}},
       {-0.066276f, 0.337342f, -0.294399f, 0.006007f, -0.239932f, -0.311317f, -0.095510f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_DELAY, 0},
        {LE_IFX_SPT_RETRIGGER, 1}, {LE_IFX_SPT_FADE_IN, 0.03f}, {LE_IFX_SPT_FADE, 1},
        {LE_IFX_SPT_FADE_OUT, 0.05f}},
       {-0.066276f, 0.014634f, -0.256468f, 0.004681f, -0.110710f, -0.017769f, -0.019715f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_RETRIGGER, 1},
        {LE_IFX_SPT_RETRIGGER_SYNC, 1}, {LE_IFX_SPT_INTERVAL, 0.1f}, {LE_IFX_SPT_CROSSFADE, 0.5f},
        {LE_IFX_SPT_DELAY, 0}},
       {0.000003f, 0.000363f, -0.011924f, 0.012513f, 0.043506f, -0.000596f, -0.053441f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_DELAY, 0},
        {LE_IFX_SPT_RETRIGGER, 1}, {LE_IFX_SPT_RETRIGGER_SYNC, 1}, {LE_IFX_SPT_INTERVAL_SYNC, 1},
        {LE_IFX_SPT_INTERVAL_NOTE, 4}, {LE_IFX_SPT_FADE, 1}, {LE_IFX_SPT_FADE_IN, 0.02f},
        {LE_IFX_SPT_FADE_OUT, 0.03f}},
       {0.000013f, 0.000000f, -0.082374f, 0.030756f, 0.000000f, 0.000000f, -0.026789f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_RETRIGGER, 1},
        {LE_IFX_SPT_RETRIGGER_SYNC, 1}, {LE_IFX_SPT_INTERVAL, 0.1f}, {LE_IFX_SPT_CROSSFADE, 0.5f}},
       {0.000000f, 0.000095f, -0.012239f, 0.015892f, -0.045695f, -0.000184f, 0.019610f}},
      {{{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_RETRIGGER, 1},
        {LE_IFX_SPT_RETRIGGER_SYNC, 1}, {LE_IFX_SPT_INTERVAL, 0.1f}, {LE_IFX_SPT_CROSSFADE, 0.5f},
        {LE_IFX_SPT_DELAY_FIRST, 1}},
       {0.000000f, 0.000000f, -0.027219f, 0.284190f, -0.073439f, 0.000000f, 0.067695f}},
  };
  float v[LE_IFX_SPT_PARAMS];
  ifx_strokes(24000, 1.0f);
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    spt_settings(v, kinds[k].set, 12);
    spt_is_like(v, 48000, kinds[k].want, 7);
  }
  /* its bands are as wide at other rates */
  static const ifx_setting spread[] = {{LE_IFX_SPT_SPRAY, 0.1f}, {LE_IFX_SPT_TILT, 0.05f}};
  spt_settings(v, spread, 2);
  spt_is_like(v, 44100, (float[]){0.0f, -0.005091f, -0.118521f, -0.045471f, 0.205128f}, 5);
  spt_is_like(v, 96000, (float[]){0.0f, 0.0f, 0.001690f, 0.008731f, 0.212398f}, 5);
  /* what comes in too loud is brought down */
  static const ifx_setting plain[] = {{LE_IFX_SPT_DELAY, 0}};
  spt_settings(v, plain, 1);
  ifx_strokes(24000, 4.0f);
  spt_is_like(v, 48000,
              (float[]){-1.361124f, -0.098266f, -0.247575f, 0.306761f, 0.059316f, -0.187120f,
                        -1.397865f},
              7);
}

/* Runs `n` frames of the strokes from `from` on, into the output. */
static void spt_go(void* d, int32_t from, int32_t n) {
  for (int k = 0; k < 2; ++k) {
    memcpy(g_ifx_out[k] + from, g_ifx_in[k] + from, sizeof(float) * (size_t)n);
  }
  le_inst_fx_find(LE_INST_FX_SPECTRAL_TIME)->process(d, g_ifx_out[0] + from, g_ifx_out[1] + from,
                                                     n);
}

/* Freeze holds the sound for as long as it is on, in each of its ways, and
 * then lets the one that is played through again. */
static void test_instrument_fx_spectral_time_freeze(void) {
  printf("test_instrument_fx_spectral_time_freeze\n");
  enum { N = 48000, SPT = LE_INST_FX_SPECTRAL_TIME };
  const le_inst_fx* e = le_inst_fx_find(SPT);
  void* d = calloc(1, e->size(48000));
  CHECK(d != NULL);
  for (int way = 0; way < 4; ++way) {
    float v[LE_IFX_SPT_PARAMS];
    static const ifx_setting set[] = {{LE_IFX_SPT_DELAY, 0}, {LE_IFX_SPT_FREEZER, 1},
                                      {LE_IFX_SPT_FADE_IN, 0.02f}, {LE_IFX_SPT_INTERVAL, 0.1f},
                                      {LE_IFX_SPT_CROSSFADE, 0.5f}};
    spt_settings(v, set, 5);
    v[LE_IFX_SPT_RETRIGGER] = way > 0;
    v[LE_IFX_SPT_RETRIGGER_SYNC] = way > 1;
    v[LE_IFX_SPT_FADE] = way > 2;
    /* a tone up to the middle of the time it is frozen, and another late on */
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    for (int32_t i = 0; i < N; ++i) {
      if (i < 12000 || i >= 36000) g_ifx_in[0][i] = g_ifx_in[1][i] = 0.4f * sinf((float)i * 0.05f);
    }
    memset(d, 0, e->size(48000));
    e->init(d, 48000, v);
    spt_go(d, 0, 10000);
    v[LE_IFX_SPT_FREEZE] = 1.0f;
    e->set_values(d, v);
    spt_go(d, 10000, 18000);
    v[LE_IFX_SPT_FREEZE] = 0.0f;
    e->set_values(d, v);
    spt_go(d, 28000, N - 28000);
    /* a frozen tone goes on by itself; frozen again and again, what there is
     * then is silence */
    const double held = ifx_energy(g_ifx_out, 20000, 28000), tone = 8000.0 * 0.16;
    if (way == 0) CHECK(held > 0.9 * tone && held < 1.1 * tone);
    if (way > 1) CHECK(held < 1e-3 * tone);
    /* the tone after it is as it came in */
    float worst = 0.0f;
    for (int32_t i = 44000; i < N; ++i) {
      worst = fmaxf(worst, fabsf(g_ifx_out[0][i] - g_ifx_in[0][i - 1280]));
    }
    CHECK(worst < 1e-4f);
  }
  free(d);
}

/* A freeze that is on before there is any sound holds the start of the first
 * one, and once that is over and all has long been quiet, of the next. */
static void test_instrument_fx_spectral_time_waits(void) {
  printf("test_instrument_fx_spectral_time_waits\n");
  enum { N = 48000, SPT = LE_INST_FX_SPECTRAL_TIME, PIECE = 256 };
  const le_inst_fx* e = le_inst_fx_find(SPT);
  static const ifx_setting set[] = {
      {LE_IFX_SPT_DELAY, 0}, {LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}};
  float v[LE_IFX_SPT_PARAMS];
  spt_settings(v, set, 3);
  void* d = calloc(1, e->size(48000));
  CHECK(d != NULL);
  e->init(d, 48000, v);
  static float want[2][N];
  for (int turn = 0; turn < 3; ++turn) {
    /* a tone after half a second of nothing, the last one at once */
    const int32_t from = turn < 2 ? 24000 : 0;
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    for (int32_t i = 0; i < 12000; ++i) {
      g_ifx_in[0][from + i] = g_ifx_in[1][from + i] = 0.4f * cosf((float)i * 0.05f);
    }
    for (int32_t at = 0; at < N; at += PIECE) spt_go(d, at, N - at < PIECE ? N - at : PIECE);
    CHECK(ifx_peak(g_ifx_out, from + 64) < 1e-6f);
    const double held = ifx_energy(g_ifx_out, 40000, 44000), tone = 4000.0 * 0.16;
    /* its window was not full yet */
    CHECK(held > 0.2 * tone && held < 0.5 * tone);
    if (turn == 0) memcpy(want, g_ifx_out, sizeof(want));
    if (turn == 1) CHECK(memcmp(want, g_ifx_out, sizeof(want)) == 0);
    if (turn == 2) {
      for (int32_t i = 0; i < 24000; i += 97) CHECK(g_ifx_out[0][i] == want[0][24000 + i]);
    }
    /* let go of, it falls quiet, and in six seconds it waits again */
    v[LE_IFX_SPT_FREEZE] = 0.0f;
    e->set_values(d, v);
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    for (int second = 0; second < 7; ++second) spt_go(d, 0, N);
    CHECK(ifx_peak(g_ifx_out, N) == 0.0f);
    v[LE_IFX_SPT_FREEZE] = 1.0f;
    e->set_values(d, v);
  }
  free(d);
}

/* What was held before the freezer was switched off, or in another of its
 * ways, is not heard again. */
static void test_instrument_fx_spectral_time_lets_go(void) {
  printf("test_instrument_fx_spectral_time_lets_go\n");
  enum { N = 48000, SPT = LE_INST_FX_SPECTRAL_TIME };
  const le_inst_fx* e = le_inst_fx_find(SPT);
  void* d = calloc(1, e->size(48000));
  CHECK(d != NULL);
  for (int way = 0; way < 3; ++way) {
    static const ifx_setting set[] = {{LE_IFX_SPT_DELAY, 0}, {LE_IFX_SPT_FREEZER, 1}};
    float v[LE_IFX_SPT_PARAMS];
    spt_settings(v, set, 2);
    v[LE_IFX_SPT_FREEZE] = way > 0;
    v[LE_IFX_SPT_RETRIGGER] = way > 1;
    memset(g_ifx_in, 0, sizeof(g_ifx_in));
    for (int32_t i = 0; i < 12000; ++i) {
      g_ifx_in[0][i] = g_ifx_in[1][i] = 0.4f * cosf((float)i * 0.05f);
    }
    memset(d, 0, e->size(48000));
    e->init(d, 48000, v);
    spt_go(d, 0, 10000);
    if (way == 0) {
      /* off within the tone, and on, frozen, after it */
      v[LE_IFX_SPT_FREEZER] = 0.0f;
      e->set_values(d, v);
      spt_go(d, 10000, 10000);
      v[LE_IFX_SPT_FREEZER] = v[LE_IFX_SPT_FREEZE] = 1.0f;
      e->set_values(d, v);
      spt_go(d, 20000, N - 20000);
      CHECK(ifx_energy(g_ifx_out, 20000, N) < 1e-6);
      continue;
    }
    v[LE_IFX_SPT_RETRIGGER] = v[LE_IFX_SPT_FADE] = 1.0f;
    e->set_values(d, v);
    spt_go(d, 10000, 4000);
    v[LE_IFX_SPT_FREEZE] = 0.0f;
    e->set_values(d, v);
    spt_go(d, 14000, N - 14000);
    CHECK(ifx_energy(g_ifx_out, 1000, 10000) > 100.0);
    CHECK(ifx_energy(g_ifx_out, 24000, N) < 1e-6);
  }
  free(d);
}

/* Started over, by a reset or by another size of its bands, it plays as a new
 * one does, whatever it held. */
static void test_instrument_fx_spectral_time_anew(void) {
  printf("test_instrument_fx_spectral_time_anew\n");
  enum { N = 24000, SPT = LE_INST_FX_SPECTRAL_TIME };
  const le_inst_fx* e = le_inst_fx_find(SPT);
  static float want[2][N];
  void* d = calloc(1, e->size(48000));
  void* used = calloc(1, e->size(48000));
  CHECK(d != NULL && used != NULL);
  static const ifx_setting set[] = {
      {LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_RETRIGGER, 1},
      {LE_IFX_SPT_FADE_IN, 0.02f}, {LE_IFX_SPT_SPRAY, 0.1f}, {LE_IFX_SPT_SHIFT, 60},
      {LE_IFX_SPT_DRY_WET, 0.6f}};
  float v[LE_IFX_SPT_PARAMS], other[LE_IFX_SPT_PARAMS];
  spt_settings(v, set, 7);
  memcpy(other, v, sizeof(other));
  other[LE_IFX_SPT_RESOLUTION] = 2.0f;
  ifx_strokes(N, 1.0f);
  e->init(d, 48000, v);
  spt_go(d, 0, N);
  memcpy(want[0], g_ifx_out[0], sizeof(want[0]));
  memcpy(want[1], g_ifx_out[1], sizeof(want[1]));
  for (int way = 0; way < 2; ++way) {
    memset(used, 0, e->size(48000));
    e->init(used, 48000, way == 0 ? v : other);
    spt_go(used, 0, N);
    if (way == 0) while (!e->reset(used)) {}
    else e->set_values(used, v);
    spt_go(used, 0, N);
    CHECK(memcmp(want[0], g_ifx_out[0], sizeof(want[0])) == 0);
    CHECK(memcmp(want[1], g_ifx_out[1], sizeof(want[1])) == 0);
  }
  free(d);
  free(used);
}

/* Any settings at all give a sound that is one. */
static void test_instrument_fx_spectral_time_any(void) {
  printf("test_instrument_fx_spectral_time_any\n");
  enum { N = 24000, SPT = LE_INST_FX_SPECTRAL_TIME };
  const le_inst_fx* e = le_inst_fx_find(SPT);
  static const int32_t rates[3] = {44100, 48000, 96000};
  uint32_t seed = 77;
  ifx_strokes(N, 1.0f);
  for (int turn = 0; turn < 60; ++turn) {
    float v[2][LE_IFX_SPT_PARAMS];
    for (int32_t i = 0; i < 2 * LE_IFX_SPT_PARAMS; ++i) {
      seed = seed * 1664525u + 1013904223u;
      const int32_t p = i % LE_IFX_SPT_PARAMS;
      const float at = (float)(seed >> 8) * 0x1p-24f;
      const float lo = e->clamp(p, -1.0e9f), hi = e->clamp(p, 1.0e9f);
      const int32_t how = (seed >> 3) % 8;
      const float to = how == 0 ? lo : how == 1 ? hi : lo + at * (hi - lo);
      v[i / LE_IFX_SPT_PARAMS][p] = e->clamp(p, to);
    }
    v[0][0] = v[1][0] = 1.0f;
    ifx_run(SPT, v[0], v[1], rates[turn % 3], N, 256, 30.0f + 5.0f * (float)turn, g_ifx_out);
    CHECK(ifx_peak(g_ifx_out, N) < 5.0f);
  }
}

/* The frames a strip plays behind, at the values it is built with: what its
 * effects that are on add up to. */
static void test_instrument_fx_latency(void) {
  printf("test_instrument_fx_latency\n");
  const struct {
    int32_t fx, rate, p, late, q;
    float v, w;
  } cases[] = {
      {LE_INST_FX_MIXER, 48000, 0, 0, 0, 1.0f, 1.0f},
      {LE_INST_FX_SATURATOR, 48000, LE_IFX_SAT_OVERSAMPLING, 0, 0, 0.0f, 1.0f},
      {LE_INST_FX_SATURATOR, 48000, LE_IFX_SAT_OVERSAMPLING, 2, 0, 1.0f, 1.0f},
      {LE_INST_FX_LIMITER, 48000, LE_IFX_LIM_LOOKAHEAD, 256, 0, 2.0f, 1.0f},
      {LE_INST_FX_LIMITER, 96000, LE_IFX_LIM_LOOKAHEAD, 256, 0, 1.0f, 1.0f},
      {LE_INST_FX_LIMITER, 48000, LE_IFX_LIM_ROUTING, 128, 0, 1.0f, 1.0f},
      {LE_INST_FX_LIMITER, 48000, LE_IFX_LIM_ROUTING, 64, LE_IFX_LIM_MODE, 1.0f, 1.0f},
      {LE_INST_FX_LIMITER, 48000, LE_IFX_LIM_ROUTING, 134, LE_IFX_LIM_MODE, 1.0f, 2.0f},
      {LE_INST_FX_LIMITER, 48000, 0, 0, 0, 0.0f, 0.0f},
      {LE_INST_FX_EQ_EIGHT, 48000, LE_IFX_EQ8_OVERSAMPLE, 16, 0, 1.0f, 1.0f},
      {LE_INST_FX_EQ_EIGHT, 96000, LE_IFX_EQ8_OVERSAMPLE, 0, 0, 1.0f, 1.0f},
      {LE_INST_FX_COMPRESSOR, 48000, LE_IFX_CMP_LOOKAHEAD, 480, 0, 2.0f, 1.0f},
      {LE_INST_FX_COMPRESSOR, 48000, LE_IFX_CMP_LOOKAHEAD, 0, LE_IFX_CMP_FEEDBACK, 2.0f, 2.0f},
      {LE_INST_FX_REDUX, 48000, LE_IFX_RDX_ECO, 64, 0, 0.0f, 1.0f},
      {LE_INST_FX_REDUX, 48000, LE_IFX_RDX_ECO, 0, 0, 1.0f, 1.0f},
      {LE_INST_FX_GLUE, 48000, LE_IFX_GLU_OVERSAMPLE, 32, 0, 1.0f, 1.0f},
      {LE_INST_FX_OVERDRIVE, 48000, 0, 5, 0, 1.0f, 1.0f},
      {LE_INST_FX_PEDAL, 48000, LE_IFX_PED_OVERSAMPLE, 86, 0, 1.0f, 1.0f},
      {LE_INST_FX_PEDAL, 48000, LE_IFX_PED_OVERSAMPLE, 0, 0, 0.0f, 1.0f},
      {LE_INST_FX_EROSION, 48000, 0, 240, 0, 1.0f, 1.0f},
      {LE_INST_FX_TUBE, 48000, LE_IFX_TUB_OVERSAMPLE, 4, 0, 1.0f, 1.0f},
      {LE_INST_FX_TUBE, 48000, LE_IFX_TUB_OVERSAMPLE, 0, 0, 0.0f, 1.0f},
      {LE_INST_FX_VINYL, 96000, 0, 288, 0, 1.0f, 1.0f},
      {LE_INST_FX_GATE, 48000, LE_IFX_GAT_LOOKAHEAD, 72, 0, 1.0f, 1.0f},
      {LE_INST_FX_GATE, 48000, LE_IFX_GAT_LOOKAHEAD, 480, 0, 2.0f, 1.0f},
      {LE_INST_FX_ROAR, 48000, LE_IFX_ROA_HIGH_QUALITY, 0, 0, 0.0f, 1.0f},
      {LE_INST_FX_ROAR, 48000, LE_IFX_ROA_HIGH_QUALITY, 7, 0, 1.0f, 1.0f},
      {LE_INST_FX_ROAR, 48000, LE_IFX_ROA_HIGH_QUALITY, 14, LE_IFX_ROA_ROUTING, 1.0f, 1.0f},
      {LE_INST_FX_ROAR, 96000, LE_IFX_ROA_HIGH_QUALITY, 5, 0, 1.0f, 1.0f},
      {LE_INST_FX_ROAR, 192000, LE_IFX_ROA_HIGH_QUALITY, 0, 0, 1.0f, 1.0f},
      {LE_INST_FX_SPECTRAL_TIME, 48000, 0, 1280, 0, 1.0f, 1.0f},
      {LE_INST_FX_SPECTRAL_TIME, 48000, LE_IFX_SPT_RESOLUTION, 5120, 0, 3.0f, 1.0f},
      {LE_INST_FX_SPECTRAL_TIME, 96000, LE_IFX_SPT_RESOLUTION, 1280, 0, 0.0f, 1.0f},
      {LE_INST_FX_SPECTRAL_TIME, 48000, LE_IFX_SPT_DRY_AT_ONCE, 0, 0, 1.0f, 1.0f},
      {LE_INST_FX_SPECTRAL_RESONATOR, 48000, 0, 1536, 0, 1.0f, 1.0f},
      {LE_INST_FX_SPECTRAL_RESONATOR, 96000, LE_IFX_SRS_DRY_WET, 1536, 0, 0.0f, 1.0f},
  };
  CHECK(le_fx_strip_latency(NULL) == 0);
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    float v[2 * LE_INST_FX_MAX_PARAMS];
    const int32_t n = le_inst_fx_find(cases[i].fx)->params;
    CHECK(le_inst_fx_defaults(cases[i].fx, v, n) == LE_OK);
    v[0] = 1.0f;
    v[cases[i].p] = cases[i].v;
    v[cases[i].q] = cases[i].w;
    memcpy(v + n, v, sizeof(float) * (size_t)n);
    const int32_t two[2] = {cases[i].fx, cases[i].fx};
    le_fx_strip* s = NULL;
    CHECK(le_fx_strip_new(cases[i].rate, two, 2, v, NULL, &s) == LE_OK);
    CHECK(le_fx_strip_latency(s) == 2 * cases[i].late);
    le_fx_strip_free(s);
  }
}

/* Two tones on the left and one on the right, at any rate. */
static void ifx_two_tones(int32_t rate, int32_t n, float out[2][IFX_LONG]) {
  const double turn = 6.283185307179586 / rate;
  for (int32_t i = 0; i < n; ++i) {
    out[0][i] = (float)(0.5 * sin(turn * 220.0 * i) + 0.2 * sin(turn * 3000.0 * i));
    out[1][i] = (float)(0.4 * sin(turn * 330.0 * i));
  }
}

/* How far apart two outputs are from `from` on, at the most. */
static float ifx_apart(float a[2][IFX_LONG], float b[2][IFX_LONG], int32_t from, int32_t n) {
  float most = 0.0f;
  for (int32_t i = from; i < n; ++i) {
    most = fmaxf(most, fmaxf(fabsf(a[0][i] - b[0][i]), fabsf(a[1][i] - b[1][i])));
  }
  return most;
}

/* `d` over the first `n` frames of the input, into the output. */
static void srs_go(void* d, int32_t n) {
  memcpy(g_ifx_out, g_ifx_in, sizeof(g_ifx_out));
  for (int32_t at = 0; at < n; at += 500) {
    le_inst_fx_find(LE_INST_FX_SPECTRAL_RESONATOR)
        ->process(d, g_ifx_out[0] + at, g_ifx_out[1] + at, n - at < 500 ? n - at : 500);
  }
}

static void* srs_new(int32_t rate, const float* v) {
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_SPECTRAL_RESONATOR);
  void* d = calloc(1, e->size(rate));
  CHECK(d != NULL);
  e->init(d, rate, v);
  return d;
}

/* The fresh effect with `set` over the first `n` frames of the input. */
static void srs_run_once(const ifx_setting* set, int32_t sets, int32_t rate, int32_t n) {
  float v[LE_IFX_SRS_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_SPECTRAL_RESONATOR, v, LE_IFX_SRS_PARAMS) == LE_OK);
  for (int32_t i = 0; i < sets && set[i].p != 0; ++i) v[set[i].p] = set[i].to;
  void* d = srs_new(rate, v);
  srs_go(d, n);
  free(d);
}

/* Noise for `loud` frames, then none. */
static void srs_noise(int32_t loud) {
  uint32_t x = 1;
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int32_t i = 0; i < loud; ++i) {
    for (int c = 0; c < 2; ++c) {
      x = x * 1664525u + 1013904223u;
      g_ifx_in[c][i] = (float)(int32_t)x * 0x1p-32f;
    }
  }
}

static void test_instrument_fx_spectral_resonator(void) {
  printf("test_instrument_fx_spectral_resonator\n");
  static const struct {
    int32_t rate;
    ifx_setting set[8];
    float want[8]; /* frames 3000, 9000, 15000 and 21000, left and right */
  } kinds[] = {
      {48000,
       {{LE_IFX_SRS_BY_NOTE, 1}},
       {-0.0998951f, -0.1155929f, -0.1072080f, -0.1021960f, -0.0039818f, 0.1196185f, -0.0017597f,
        0.1017715f}},
      {48000, /* with a peak that is held down */
       {{LE_IFX_SRS_FREQUENCY, 75}, {LE_IFX_SRS_SHIFT, -3.348007f},
        {LE_IFX_SRS_STRETCH, 0.015625f}, {LE_IFX_SRS_DECAY, 1.17721f},
        {LE_IFX_SRS_HIGH_DAMP, 0.7222222f}, {LE_IFX_SRS_LOW_DAMP, 0.5f}, {LE_IFX_SRS_INPUT, 6},
        {LE_IFX_SRS_DRY_WET, 0.5f}},
       {0.0078166f, -0.5227858f, 0.3746176f, 0.5762028f, -0.3539099f, -0.3867276f, 0.1058744f,
        0.0767645f}},
      {44100,
       {{LE_IFX_SRS_BY_NOTE, 1}},
       {0.1126578f, 0.1048552f, 0.0233375f, 0.0893639f, -0.0401121f, 0.0679871f, -0.0493158f,
        0.0447103f}},
      {96000,
       {{LE_IFX_SRS_BY_NOTE, 1}},
       {0.3923452f, 0.2604809f, 0.1128534f, 0.0871421f, -0.1188844f, -0.0965541f, -0.4208941f,
        -0.2665975f}},
      {48000, /* tuned by notes that never come: the sound itself, late */
       {{LE_IFX_SRS_NOTES, 1}, {LE_IFX_SRS_POLY, 1}, {LE_IFX_SRS_DRY_WET, 0.5f}},
       {0.0920967f, -0.1689630f, 0.2617804f, 0.2452768f, -0.3796286f, -0.2810715f, 0.2435018f,
        0.2704341f}},
  };
  enum { N = 21001 };
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    for (int32_t i = 0; i < N; ++i) {
      const double t = i / (double)kinds[k].rate;
      g_ifx_in[0][i] = (float)(0.5 * sin(220.0 * t) + 0.2 * sin(3000.0 * t));
      g_ifx_in[1][i] = (float)(0.4 * sin(330.0 * t));
    }
    srs_run_once(kinds[k].set, 8, kinds[k].rate, N);
    for (int i = 0; i < 8; ++i) {
      const float got = g_ifx_out[i & 1][3000 + i / 2 * 6000], want = kinds[k].want[i];
      if (!(fabsf(got - want) < 2e-5f)) printf("  %d, %d: %g for %g\n", (int)k, i, got, want);
      CHECK(fabsf(got - want) < 2e-5f);
    }
  }
}

/* What rings on after a burst: which sines, how loud and for how long. */
static void test_instrument_fx_spectral_resonator_rings(void) {
  printf("test_instrument_fx_spectral_resonator_rings\n");
  enum { N = 48000 };
  srs_noise(4800);
  /* the harmonics of a note, 6 dB quieter each fifth of a second */
  static const ifx_setting two[] = {{LE_IFX_SRS_FREQUENCY, 440}, {LE_IFX_SRS_DECAY, 2}};
  srs_run_once(two, 2, 48000, N);
  for (int n = 1; n <= 3; ++n) {
    const double at = ifx_holds(440.0f * (float)n, 9600, 9600);
    CHECK(at > 1e-3 && ifx_holds(440.0f * ((float)n + 0.5f), 9600, 9600) < 0.02 * at);
    CHECK(fabs(20.0 * log10(ifx_holds(440.0f * (float)n, 19200, 9600) / at) + 6.0) < 0.05);
  }
  /* four sines for one, up on the left and down on the right */
  static const ifx_setting more[] = {{LE_IFX_SRS_FREQUENCY, 440}, {LE_IFX_SRS_DECAY, 20},
                                     {LE_IFX_SRS_HARMONICS, 1}, {LE_IFX_SRS_UNISON, 2},
                                     {LE_IFX_SRS_UNISON_AMOUNT, 0.8f}};
  srs_run_once(more, 5, 48000, N);
  for (int c = 0; c < 2; ++c) {
    if (c == 1) memcpy(g_ifx_out[0], g_ifx_out[1], sizeof(g_ifx_out[0]));
    for (int u = 0; u < 4; ++u) {
      const float by = (float)u * 440.0f * (exp2f(0.8f / 12.0f) - 1.0f);
      const double there = ifx_holds(440.0f + (c == 0 ? by : -by), 9600, 38400);
      CHECK(there > 1e-3);
      if (u > 0) CHECK(ifx_holds(440.0f + (c == 0 ? -by : by), 9600, 38400) < 0.2 * there);
    }
  }
  /* each harmonic counts */
  static const ifx_setting three[] = {{LE_IFX_SRS_FREQUENCY, 440}, {LE_IFX_SRS_DECAY, 2},
                                      {LE_IFX_SRS_HARMONICS, 3}};
  srs_run_once(three, 3, 48000, N);
  CHECK(ifx_holds(1320.0f, 9600, 9600) > 1e-3);
  CHECK(ifx_holds(1760.0f, 9600, 9600) < 0.02 * ifx_holds(1320.0f, 9600, 9600));
  /* tuned by notes that never come, one at a time it rings where it was */
  static const ifx_setting notes[] = {{LE_IFX_SRS_FREQUENCY, 440}, {LE_IFX_SRS_DECAY, 2},
                                      {LE_IFX_SRS_NOTES, 1}};
  srs_run_once(two, 2, 48000, N);
  memcpy(g_ifx_ref, g_ifx_out, sizeof(g_ifx_ref));
  srs_run_once(notes, 3, 48000, N);
  CHECK(memcmp(g_ifx_ref, g_ifx_out, sizeof(g_ifx_ref)) == 0);
  /* a grain rings from its start on: none, then twice as loud */
  memset(g_ifx_in, 0, sizeof(g_ifx_in));
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = g_ifx_in[1][i] = 0.1f * sinf(6.2831855f * 0.01f * (float)(i % 100));
  }
  static const ifx_setting grains[] = {{LE_IFX_SRS_FREQUENCY, 480}, {LE_IFX_SRS_HARMONICS, 1},
                                       {LE_IFX_SRS_DECAY, 0.3f}, {LE_IFX_SRS_MODE, 3},
                                       {LE_IFX_SRS_RATE, 0.5f}};
  srs_run_once(grains, 5, 48000, N);
  float least = 1.0f, most = 0.0f;
  for (int32_t at = 4800; at + 500 <= N; at += 500) {
    float peak = 0.0f;
    for (int32_t i = 0; i < 500; ++i) peak = fmaxf(peak, fabsf(g_ifx_out[0][at + i]));
    least = fminf(least, peak);
    most = fmaxf(most, peak);
  }
  CHECK(least < 0.03f && most > 0.12f && most < 0.21f);
}

/* Sines that rang and are taken away do not ring on when they are back. */
static void test_instrument_fx_spectral_resonator_fewer(void) {
  printf("test_instrument_fx_spectral_resonator_fewer\n");
  enum { N = 48000 };
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_SPECTRAL_RESONATOR);
  float v[LE_IFX_SRS_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_SPECTRAL_RESONATOR, v, LE_IFX_SRS_PARAMS) == LE_OK);
  v[LE_IFX_SRS_FREQUENCY] = 60.0f;
  v[LE_IFX_SRS_DECAY] = 20.0f;
  v[LE_IFX_SRS_VOICES] = 1.0f;
  v[LE_IFX_SRS_UNISON] = 3.0f;
  void* d = srs_new(48000, v);
  srs_noise(N);
  srs_go(d, N);
  CHECK(ifx_energy(g_ifx_out, 24000, N) > 1.0);
  /* only the lowest 512 for a second, whose own ring dies away at once; the
   * sound is a tone below them all, so that it does not fall asleep */
  v[LE_IFX_SRS_UNISON] = 0.0f;
  v[LE_IFX_SRS_DECAY] = 0.01f;
  e->set_values(d, v);
  for (int32_t i = 0; i < N; ++i) g_ifx_in[0][i] = g_ifx_in[1][i] = 0.001f;
  srs_go(d, N);
  CHECK(ifx_peak(g_ifx_out, N) > 0.0f && ifx_energy(g_ifx_out, 24000, N) < 0.1);
  v[LE_IFX_SRS_UNISON] = 3.0f;
  v[LE_IFX_SRS_DECAY] = 20.0f;
  e->set_values(d, v);
  srs_go(d, N);
  const double back = ifx_energy(g_ifx_out, 0, N);
  if (!(back < 1.0)) printf("  %g\n", back);
  CHECK(back < 1.0);
  free(d);
}

/* Each way it moves its sines: at every rate the sound stays about as loud
 * and changes, and it is the same each time. */
static void test_instrument_fx_spectral_resonator_moves(void) {
  printf("test_instrument_fx_spectral_resonator_moves\n");
  enum { N = 48000 };
  srs_noise(N);
  static float still[2][IFX_LONG];
  static const ifx_setting none[] = {{LE_IFX_SRS_DECAY, 0.5f}};
  srs_run_once(none, 1, 48000, N);
  memcpy(still, g_ifx_out, sizeof(still));
  const double plain = ifx_energy(still, 9600, N);
  for (int mode = 1; mode <= 3; ++mode) {
    float v[LE_IFX_SRS_PARAMS];
    CHECK(le_inst_fx_defaults(LE_INST_FX_SPECTRAL_RESONATOR, v, LE_IFX_SRS_PARAMS) == LE_OK);
    v[LE_IFX_SRS_DECAY] = 0.5f;
    v[LE_IFX_SRS_MODE] = (float)mode;
    v[LE_IFX_SRS_PITCH] = 0.5f;
    v[LE_IFX_SRS_RATE] = 0.6f;
    void* d = srs_new(48000, v);
    srs_go(d, N);
    const double moved = ifx_energy(g_ifx_out, 9600, N);
    if (!(moved > 0.3 * plain && moved < 3.0 * plain)) printf("  %d: %g\n", mode, moved / plain);
    CHECK(moved > 0.3 * plain && moved < 3.0 * plain);
    CHECK(ifx_apart(g_ifx_out, still, 9600, N) > 0.05f);
    memcpy(g_ifx_ref, g_ifx_out, sizeof(g_ifx_ref));
    CHECK(le_inst_fx_find(LE_INST_FX_SPECTRAL_RESONATOR)->reset(d) == 1);
    srs_go(d, N);
    CHECK(memcmp(g_ifx_out, g_ifx_ref, sizeof(g_ifx_ref)) == 0);
    /* another rate, mode, and number of sines while it sounds */
    for (int i = 0; i < 12; ++i) {
      v[LE_IFX_SRS_RATE] = (float)(i % 5) * 0.25f;
      v[LE_IFX_SRS_MODE] = (float)((mode + i / 3) % 4);
      v[LE_IFX_SRS_UNISON] = (float)(i % 4);
      v[LE_IFX_SRS_VOICES] = (float)(1 + i % 3);
      v[LE_IFX_SRS_NOTES] = (float)(i % 2);
      le_inst_fx_find(LE_INST_FX_SPECTRAL_RESONATOR)->set_values(d, v);
      srs_go(d, 6000);
      CHECK(ifx_peak(g_ifx_out, 6000) < 5.0f);
    }
    free(d);
  }
}

/* Once all is quiet it plays nothing at all, and comes back with a sound. */
static void test_instrument_fx_spectral_resonator_waits(void) {
  printf("test_instrument_fx_spectral_resonator_waits\n");
  enum { N = 48000 };
  float v[LE_IFX_SRS_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_SPECTRAL_RESONATOR, v, LE_IFX_SRS_PARAMS) == LE_OK);
  void* d = srs_new(48000, v);
  srs_noise(4800);
  srs_go(d, N);
  const double first = ifx_energy(g_ifx_out, 0, N);
  CHECK(first > 1.0);
  CHECK(ifx_energy(g_ifx_out, 40000, N) == 0.0);
  srs_go(d, N);
  CHECK(ifx_peak(g_ifx_out, 512) == 0.0f); /* nothing is left of the first */
  const double again = ifx_energy(g_ifx_out, 0, N);
  CHECK(again > 0.8 * first && again < 1.25 * first);
  free(d);
}

static void test_instrument_fx_vocoder(void) {
  printf("test_instrument_fx_vocoder\n");
  enum { N = 4800 };
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_VOCODER);
  static const struct {
    int32_t rate, quiet; /* `quiet`: the lowest eight bands turned down */
    ifx_setting set[6];
    float want[6]; /* frames 100, 1000 and 4000 of each side */
  } kinds[] = {
      {48000, 0, {{LE_IFX_VOC_CARRIER, 2}}, {0.0710754f, 0.0017784f, -0.6691540f, 0.5432047f, 0.6072209f, -0.4915441f}},
      {44100, 0, {{LE_IFX_VOC_CARRIER, 2}}, {-0.0442139f, 0.0020076f, 0.3769906f, -0.5135725f, 0.2716859f, 0.5433242f}},
      {96000, 0, {{LE_IFX_VOC_CARRIER, 2}}, {0.0232683f, 0.0001666f, 0.2322160f, -0.2876774f, 1.0114129f, 0.2203330f}},
      {48000, 0, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_BANDS, 9}, {LE_IFX_VOC_FORMANT, 5}, {LE_IFX_VOC_RETRO, 1}, {LE_IFX_VOC_WIDTH, 0.5f}}, {0.0023181f, -0.0000409f, -0.0224205f, -0.0304749f, -0.0151656f, 0.1824597f}},
      {48000, 0, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_ENHANCE, 1}, {LE_IFX_VOC_STEREO, 0}}, {0.0578880f, 0.0578880f, -0.0398698f, -0.0398698f, 0.0076981f, 0.0076981f}},
      {44100, 0, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_ENHANCE, 1}, {LE_IFX_VOC_STEREO, 0}}, {-0.0318397f, -0.0318397f, -0.0340973f, -0.0340973f, 0.3096859f, 0.3096859f}},
      {96000, 0, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_ENHANCE, 1}, {LE_IFX_VOC_STEREO, 0}}, {0.0326330f, 0.0326330f, -0.0198711f, -0.0198711f, 0.3818615f, 0.3818615f}},
      {48000, 0, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_ENHANCE, 1}, {LE_IFX_VOC_STEREO, 2}, {LE_IFX_VOC_DEPTH, 0}}, {0.0378830f, 0.0081429f, -0.0572885f, 0.0433255f, 0.0444649f, -0.0362645f}},
      {48000, 0, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_DEPTH, 1.5f}, {LE_IFX_VOC_GATE, -25}, {LE_IFX_VOC_OUTPUT, 6}}, {0.0931006f, 0.0001756f, -1.6058248f, 1.5140952f, 1.8307432f, -1.3294851f}},
      {48000, 0, {{LE_IFX_VOC_NOISE_RATE, 2000}, {LE_IFX_VOC_NOISE_DENSITY, 0.5f}, {LE_IFX_VOC_STEREO, 2}}, {0.0755360f, -0.0012025f, 0.0345796f, -0.2816869f, -0.2240124f, -0.1311085f}},
      {44100, 0, {{LE_IFX_VOC_NOISE_RATE, 2000}, {LE_IFX_VOC_NOISE_DENSITY, 0.5f}, {LE_IFX_VOC_STEREO, 2}}, {0.0209476f, -0.0045949f, -0.1034163f, -0.0140032f, 0.0182337f, 0.0655437f}},
      {96000, 0, {{LE_IFX_VOC_NOISE_RATE, 2000}, {LE_IFX_VOC_NOISE_DENSITY, 0.5f}, {LE_IFX_VOC_STEREO, 2}}, {0.0150405f, 0.0032254f, 0.0406790f, -0.0372601f, 0.0496558f, -0.0660160f}},
      {48000, 1, {{LE_IFX_VOC_CARRIER, 2}, {LE_IFX_VOC_UNVOICED, 1}, {LE_IFX_VOC_UNVOICED_SENSITIVITY, 0.7f}, {LE_IFX_VOC_DRY_WET, 0.6f}}, {0.2266217f, -0.1496314f, -0.0439774f, -0.0714133f, 0.0664292f, -0.0369327f}},
      {48000, 0, {{LE_IFX_VOC_STEREO, 0}, {LE_IFX_VOC_UNVOICED_SLOW, 1}, {LE_IFX_VOC_UNVOICED, 0.1f}}, {-0.1076818f, -0.1076818f, -0.1716469f, -0.1716469f, 0.1332731f, 0.1332731f}},
  };
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    float v[LE_IFX_VOC_PARAMS];
    CHECK(le_inst_fx_defaults(LE_INST_FX_VOCODER, v, LE_IFX_VOC_PARAMS) == LE_OK);
    for (int i = 0; i < 6 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    for (int i = 0; i < 8 && kinds[k].quiet; ++i) v[LE_IFX_VOC_LEVEL + i] = 0.5f;
    ifx_two_tones(kinds[k].rate, N, g_ifx_out);
    void* d = calloc(1, e->size(kinds[k].rate));
    CHECK(d != NULL);
    e->init(d, kinds[k].rate, v);
    e->process(d, g_ifx_out[0], g_ifx_out[1], N);
    free(d);
    static const int32_t at[] = {100, 1000, 4000};
    for (int i = 0; i < 6; ++i) {
      const float got = g_ifx_out[i % 2][at[i / 2]];
      if (!(fabsf(got - kinds[k].want[i]) < 5e-5f)) {
        printf("  kind %zu value %d: %.7f, not %.7f\n", k, i, got, kinds[k].want[i]);
      }
      CHECK(fabsf(got - kinds[k].want[i]) < 5e-5f);
    }
  }
}

/* It closes on silence, and what it is turned to while it plays holds. */
static void test_instrument_fx_vocoder_changes(void) {
  printf("test_instrument_fx_vocoder_changes\n");
  enum { N = 48000 };
  float v[LE_IFX_VOC_PARAMS], then[LE_IFX_VOC_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_VOCODER, v, LE_IFX_VOC_PARAMS) == LE_OK);
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = i < N / 2 ? 0.5f * sinf((float)i * 0.03f) : 0.0f;
    g_ifx_in[1][i] = g_ifx_in[0][i];
  }
  ifx_run(LE_INST_FX_VOCODER, v, NULL, 48000, N, 64, 0.0f, g_ifx_out);
  CHECK(ifx_energy(g_ifx_out, 4800, N / 2) > 10.0);
  CHECK(ifx_energy(g_ifx_out, N - 4800, N) < 1e-3 * ifx_energy(g_ifx_out, 4800, 9600));
  /* turned to a wider spread on the way, it ends as if it had always been so */
  ifx_tones();
  v[LE_IFX_VOC_CARRIER] = 2.0f;
  v[LE_IFX_VOC_RELEASE] = 10.0f;
  memcpy(then, v, sizeof(then));
  then[LE_IFX_VOC_BANDS] = 6.0f;
  then[LE_IFX_VOC_LOW] = 200.0f;
  then[LE_IFX_VOC_WIDTH] = 0.6f;
  then[LE_IFX_VOC_OUTPUT] = -6.0f;
  ifx_run(LE_INST_FX_VOCODER, v, then, 48000, N, 64, 0.0f, g_ifx_out);
  ifx_run(LE_INST_FX_VOCODER, then, NULL, 48000, N, 64, 0.0f, g_ifx_ref);
  for (int32_t i = N - 480; i < N; ++i) {
    CHECK(fabsf(g_ifx_out[0][i] - g_ifx_ref[0][i]) < 1e-3f);
    CHECK(fabsf(g_ifx_out[1][i] - g_ifx_ref[1][i]) < 1e-3f);
  }
}

static void test_instrument_fx_resonators(void) {
  printf("test_instrument_fx_resonators\n");
  enum { N = 24000 };
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_RESONATORS);
  static const struct {
    int32_t rate;
    ifx_setting set[8];
    float want[8]; /* frames 400, 1000, 5000 and 12000 of each side */
  } kinds[] = {
      {48000, {{0, 0}}, {0.0613133f, 0.0613133f, 0.0104364f, 0.0104364f, -0.0855459f, -0.0855459f, 0.1071605f, 0.1071605f}},
      {48000, {{LE_IFX_RSN_POSITIVE, 0}}, {0.0613133f, 0.0613133f, 0.0044188f, 0.0044188f, -0.2015708f, -0.2015708f, -0.0652761f, -0.0652761f}},
      {48000, {{LE_IFX_RSN_EVEN, 0}, {LE_IFX_RSN_DECAY, 80}, {LE_IFX_RSN_COLOR, 20}}, {0.0443120f, 0.0443120f, 0.0324271f, 0.0324271f, 0.0020231f, 0.0020231f, 0.0037687f, 0.0037687f}},
      {48000, {{LE_IFX_RSN_ON_2 + 0, 1}, {LE_IFX_RSN_ON_2 + 4, 1}, {LE_IFX_RSN_ON_2 + 8, 1}, {LE_IFX_RSN_ON_2 + 12, 1}}, {-0.0400448f, -0.0133676f, 0.1128317f, -0.2395190f, -0.3602519f, 0.0073961f, 0.0756995f, 0.2424008f}},
      {48000, {{LE_IFX_RSN_ON_2 + 0, 1}, {LE_IFX_RSN_ON_2 + 4, 1}, {LE_IFX_RSN_ON_2 + 8, 1}, {LE_IFX_RSN_ON_2 + 12, 1}, {LE_IFX_RSN_WIDTH, 0.3f}, {LE_IFX_RSN_DRY_WET, 0.4f}, {LE_IFX_RSN_GAIN, 6}}, {-0.3045788f, -0.2774547f, -0.1708591f, -0.2652224f, -0.3232625f, 0.1015186f, 0.0924034f, 0.1268778f}},
      {48000, {{LE_IFX_RSN_ON_1, 0}, {LE_IFX_RSN_ON_2, 1}, {LE_IFX_RSN_TUNE_1, 22}, {LE_IFX_RSN_TUNE_2, -8}, {LE_IFX_RSN_GAIN_2, 0.5f}}, {-0.0468332f, 0.0000000f, 0.0249449f, 0.0000000f, -0.0484907f, 0.0000000f, -0.0624589f, 0.0000000f}},
      {48000, {{LE_IFX_RSN_FILTER_ON, 1}, {LE_IFX_RSN_FILTER_FREQUENCY, 600}, {LE_IFX_RSN_FILTER_MODE, 0}}, {0.0339287f, 0.0339287f, 0.0266648f, 0.0266648f, 0.0036820f, 0.0036820f, -0.0043002f, -0.0043002f}},
      {48000, {{LE_IFX_RSN_FILTER_ON, 1}, {LE_IFX_RSN_FILTER_FREQUENCY, 600}, {LE_IFX_RSN_FILTER_MODE, 1}}, {0.0078800f, 0.0078800f, -0.0342316f, -0.0342316f, -0.1087659f, -0.1087659f, 0.1306688f, 0.1306688f}},
      {48000, {{LE_IFX_RSN_FILTER_ON, 1}, {LE_IFX_RSN_FILTER_FREQUENCY, 600}}, {0.0199884f, 0.0199884f, 0.0191968f, 0.0191968f, 0.0199525f, 0.0199525f, -0.0199248f, -0.0199248f}},
      {48000, {{LE_IFX_RSN_FILTER_ON, 1}, {LE_IFX_RSN_FILTER_FREQUENCY, 600}, {LE_IFX_RSN_FILTER_MODE, 3}}, {0.0413250f, 0.0413250f, -0.0087605f, -0.0087605f, -0.1054984f, -0.1054984f, 0.1270856f, 0.1270856f}},
      {44100, {{0, 0}}, {0.0066710f, 0.0066710f, 0.0098417f, 0.0098417f, 0.1629276f, 0.1629276f, 0.1131040f, 0.1131040f}},
      {44100, {{LE_IFX_RSN_ON_2 + 0, 1}, {LE_IFX_RSN_ON_2 + 4, 1}, {LE_IFX_RSN_ON_2 + 8, 1}, {LE_IFX_RSN_ON_2 + 12, 1}}, {-0.0043666f, -0.0971399f, -0.2191161f, 0.2210322f, 0.0487057f, 0.2735818f, -0.0844266f, 0.0303551f}},
      {44100, {{LE_IFX_RSN_FILTER_ON, 1}, {LE_IFX_RSN_FILTER_FREQUENCY, 600}, {LE_IFX_RSN_FILTER_MODE, 1}}, {0.0095480f, 0.0095480f, 0.0348534f, 0.0348534f, 0.1516135f, 0.1516135f, 0.0381586f, 0.0381586f}},
      {96000, {{0, 0}}, {0.0000000f, 0.0000000f, -0.0116516f, -0.0116516f, 0.0378723f, 0.0378723f, 0.0548679f, 0.0548679f}},
      {96000, {{LE_IFX_RSN_ON_2 + 0, 1}, {LE_IFX_RSN_ON_2 + 4, 1}, {LE_IFX_RSN_ON_2 + 8, 1}, {LE_IFX_RSN_ON_2 + 12, 1}}, {0.0000000f, 0.0472516f, 0.0431610f, 0.1023925f, 0.1093989f, 0.0012305f, 0.1677109f, 0.1306901f}},
      {96000, {{LE_IFX_RSN_FILTER_ON, 1}, {LE_IFX_RSN_FILTER_FREQUENCY, 600}, {LE_IFX_RSN_FILTER_MODE, 1}}, {0.0000000f, 0.0000000f, 0.0248238f, 0.0248238f, 0.0195539f, 0.0195539f, 0.0790125f, 0.0790125f}},
  };
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    float v[LE_IFX_RSN_PARAMS];
    CHECK(le_inst_fx_defaults(LE_INST_FX_RESONATORS, v, LE_IFX_RSN_PARAMS) == LE_OK);
    v[LE_IFX_RSN_FILTER_ON] = 0.0f;
    v[LE_IFX_RSN_DRY_WET] = 1.0f;
    v[LE_IFX_RSN_PITCH_2] = 7.0f;
    v[LE_IFX_RSN_PITCH_2 + 4] = 12.0f;
    v[LE_IFX_RSN_PITCH_2 + 8] = -12.0f;
    v[LE_IFX_RSN_PITCH_2 + 12] = 3.0f;
    for (int i = 0; i < 8 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    ifx_two_tones(kinds[k].rate, N, g_ifx_out);
    void* d = calloc(1, e->size(kinds[k].rate));
    CHECK(d != NULL);
    e->init(d, kinds[k].rate, v);
    e->process(d, g_ifx_out[0], g_ifx_out[1], N);
    static const int32_t at[] = {400, 1000, 5000, 12000};
    for (int i = 0; i < 8; ++i) {
      const float got = g_ifx_out[i % 2][at[i / 2]];
      if (!(fabsf(got - kinds[k].want[i]) < 2e-4f)) {
        printf("  kind %zu value %d: %.7f, not %.7f\n", k, i, got, kinds[k].want[i]);
      }
      CHECK(fabsf(got - kinds[k].want[i]) < 2e-4f);
    }
    /* it forgets what it rang with */
    CHECK(e->reset(d) == 1);
    memset(g_ifx_out, 0, sizeof(g_ifx_out));
    e->process(d, g_ifx_out[0], g_ifx_out[1], N);
    CHECK(ifx_energy(g_ifx_out, 0, N) == 0.0);
    free(d);
  }
}

static void test_instrument_fx_corpus(void) {
  printf("test_instrument_fx_corpus\n");
  enum { N = 16000 };
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_CORPUS);
  static const struct {
    int32_t rate;
    ifx_setting set[7];
    float want[8]; /* frames 150, 1000, 5000 and 12000 of each side */
  } kinds[] = {
      {48000, {{0, 0}}, {0.0000000f, 0.0000000f, -0.0554486f, -0.1861526f, -0.2047981f, 0.1577596f, -0.3084037f, 0.2752371f}},
      {48000, {{LE_IFX_CRP_TYPE, 1}}, {0.0000000f, 0.0000000f, 0.0622500f, 0.0033023f, -0.2745569f, -0.4069257f, -0.3623580f, -0.1525257f}},
      {48000, {{LE_IFX_CRP_TYPE, 2}, {LE_IFX_CRP_DRIVE, 0}}, {-0.0000121f, 0.0000002f, -0.0914881f, -0.0039538f, 0.0221250f, 0.0399058f, 0.0723048f, -0.0022188f}},
      {48000, {{LE_IFX_CRP_TYPE, 3}, {LE_IFX_CRP_RATIO, 0.7f}, {LE_IFX_CRP_DRIVE, 0}, {LE_IFX_CRP_DECAY, 0.2f}}, {-0.0001108f, 0.0008151f, -0.5259873f, -0.0660203f, -0.3267670f, 0.1451699f, 0.1288987f, -0.1330545f}},
      {48000, {{LE_IFX_CRP_TYPE, 4}, {LE_IFX_CRP_QUALITY, 1}}, {0.0002142f, 0.0052350f, 0.8251097f, -0.0260841f, -0.5870327f, -0.2705067f, -0.7257561f, -0.2830645f}},
      {48000, {{LE_IFX_CRP_TYPE, 5}, {LE_IFX_CRP_DRIVE, 0}}, {0.0000000f, 0.0000000f, -0.1217589f, -0.0045775f, 0.0261608f, 0.1927666f, 0.1662965f, 0.2563418f}},
      {48000, {{LE_IFX_CRP_TYPE, 6}, {LE_IFX_CRP_DRIVE, 0}}, {0.0000000f, 0.0000000f, 0.2357665f, -0.0503473f, 0.0763264f, 0.0915502f, 0.0273768f, 0.0004670f}},
      {48000, {{LE_IFX_CRP_DECAY, 0.3f}, {LE_IFX_CRP_MATERIAL, -0.5f}, {LE_IFX_CRP_BRIGHTNESS, 0.4f}, {LE_IFX_CRP_INHARMONICS, 0.6f}}, {0.0000000f, 0.0000000f, 0.2308333f, -0.2695411f, 0.1486832f, 0.2242666f, -0.3912410f, 0.2751783f}},
      {48000, {{LE_IFX_CRP_SPREAD, 0.7f}, {LE_IFX_CRP_WIDTH, 0.4f}, {LE_IFX_CRP_DRY_WET, 0.4f}, {LE_IFX_CRP_DRIVE, 0.3f}}, {-0.1513037f, 0.0368377f, -0.2472946f, -0.2856722f, -0.2012685f, 0.3179083f, -0.0631955f, 0.0418800f}},
      {48000, {{LE_IFX_CRP_LFO_ON, 1}, {LE_IFX_CRP_LFO_AMOUNT, 0.8f}, {LE_IFX_CRP_DRIVE, 0.1f}}, {0.0000000f, 0.0000000f, -0.0180907f, -0.0290273f, 0.0146104f, 0.0701168f, -0.1433376f, -0.1455916f}},
      {48000, {{LE_IFX_CRP_LFO_ON, 1}, {LE_IFX_CRP_LFO_AMOUNT, 0.15f}, {LE_IFX_CRP_LFO_SYNC, 1}, {LE_IFX_CRP_LFO_WAVE, 2}, {LE_IFX_CRP_TYPE, 5}, {LE_IFX_CRP_DRIVE, 0}}, {0.0000000f, 0.0000000f, -0.2944341f, 0.0203058f, 0.2709467f, 0.0380794f, 0.1295131f, 0.1153484f}},
      {48000, {{LE_IFX_CRP_FILTER_ON, 1}, {LE_IFX_CRP_FILTER_FREQUENCY, 800}, {LE_IFX_CRP_FILTER_WIDTH, 2}}, {0.0000000f, 0.0000000f, -0.1075872f, -0.1211623f, 0.0475414f, 0.1105124f, 0.0428159f, 0.0152406f}},
      {48000, {{LE_IFX_CRP_GATE, 1}, {LE_IFX_CRP_OFF_DECAY, 0.25f}}, {0.0000000f, 0.0000000f, 0.1277107f, -0.2050994f, -0.1509017f, 0.2082639f, -0.2390223f, 0.2674944f}},
      {48000, {{LE_IFX_CRP_NOTES, 1}, {LE_IFX_CRP_TRANSPOSE, 36}, {LE_IFX_CRP_FINE, 20}, {LE_IFX_CRP_QUALITY, 0}, {LE_IFX_CRP_MATERIAL, 0.5f}, {LE_IFX_CRP_DRIVE, 0}}, {0.0001593f, 0.0007370f, 0.0569667f, -0.0580715f, -0.0360055f, 0.0426138f, -0.0447509f, 0.0549952f}},
      {48000, {{LE_IFX_CRP_LFO_ON, 1}, {LE_IFX_CRP_LFO_AMOUNT, 0.3f}, {LE_IFX_CRP_LFO_SPIN_ON, 1}, {LE_IFX_CRP_LFO_SPIN, 0.4f}, {LE_IFX_CRP_LFO_WAVE, 3}, {LE_IFX_CRP_DRIVE, 0.1f}}, {0.0000000f, 0.0000000f, 0.1013831f, -0.0747111f, -0.0263884f, 0.0261565f, 0.0253989f, 0.0826866f}},
      {44100, {{0, 0}}, {0.0000000f, 0.0000000f, -0.3500868f, 0.4724587f, -0.3123443f, 0.3288941f, -0.1211884f, -0.0277799f}},
      {44100, {{LE_IFX_CRP_TYPE, 6}, {LE_IFX_CRP_DRIVE, 0}}, {0.0000000f, 0.0000000f, -0.0528927f, -0.0581715f, 0.0694741f, 0.0363773f, 0.1518651f, -0.0971118f}},
      {96000, {{LE_IFX_CRP_TYPE, 4}, {LE_IFX_CRP_QUALITY, 1}}, {-0.0002365f, -0.0020166f, 0.2162913f, -0.0195579f, 0.5629580f, 0.1483840f, 0.5632031f, -0.0482854f}},
      {96000, {{LE_IFX_CRP_TYPE, 5}, {LE_IFX_CRP_DRIVE, 0}}, {0.0000000f, 0.0000000f, -0.0012032f, 0.0054417f, -0.1055853f, -0.0146324f, -0.0609924f, 0.0408374f}},
  };
  static const ifx_setting all[] = {{LE_IFX_CRP_QUALITY, 3},    {LE_IFX_CRP_OPENING, 0.8f},
                                    {LE_IFX_CRP_TUNE, 0.3f},    {LE_IFX_CRP_HIT, 0.2f},
                                    {LE_IFX_CRP_BLEED, 0.3f},   {LE_IFX_CRP_LFO_RATE, 0.6f},
                                    {LE_IFX_CRP_DRY_WET, 1.0f}, {0, 0}};
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    float v[LE_IFX_CRP_PARAMS];
    CHECK(le_inst_fx_defaults(LE_INST_FX_CORPUS, v, LE_IFX_CRP_PARAMS) == LE_OK);
    for (const ifx_setting* s = all; s->p != 0; ++s) v[s->p] = s->to;
    for (int i = 0; i < 7 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    ifx_two_tones(kinds[k].rate, N, g_ifx_out);
    void* d = calloc(1, e->size(kinds[k].rate));
    CHECK(d != NULL);
    e->init(d, kinds[k].rate, v);
    e->process(d, g_ifx_out[0], g_ifx_out[1], N);
    const int32_t late = e->latency(kinds[k].rate, v);
    static const int32_t at[] = {150, 1000, 5000, 12000};
    for (int i = 0; i < 8; ++i) {
      const float got = g_ifx_out[i % 2][at[i / 2] + late];
      if (!(fabsf(got - kinds[k].want[i]) < 2e-4f)) {
        printf("  kind %zu value %d: %.7f, not %.7f\n", k, i, got, kinds[k].want[i]);
      }
      CHECK(fabsf(got - kinds[k].want[i]) < 2e-4f);
    }
    /* it forgets what it rang with */
    CHECK(e->reset(d) == 1);
    memset(g_ifx_out, 0, sizeof(g_ifx_out));
    e->process(d, g_ifx_out[0], g_ifx_out[1], N);
    CHECK(ifx_peak(g_ifx_out, N) < 1e-12f);
    free(d);
  }
}

/* Whatever it is turned to while it plays, it soon sounds as if it had always
 * been so, and never louder than full scale. */
static void test_instrument_fx_corpus_changes(void) {
  printf("test_instrument_fx_corpus_changes\n");
  enum { N = 48000 };
  static const ifx_setting to[][4] = {
      {{LE_IFX_CRP_TYPE, 5}},
      {{LE_IFX_CRP_TYPE, 4}, {LE_IFX_CRP_RATIO, 0.9f}},
      {{LE_IFX_CRP_QUALITY, 0}},
      {{LE_IFX_CRP_LISTEN_L, -0.8f}, {LE_IFX_CRP_HIT, -0.3f}},
      {{LE_IFX_CRP_GATE, 1}, {LE_IFX_CRP_OFF_DECAY, 0.3f}},
      {{LE_IFX_CRP_TUNE, 0.6f}, {LE_IFX_CRP_MATERIAL, 0.5f}, {LE_IFX_CRP_INHARMONICS, 0.4f}},
      {{LE_IFX_CRP_FILTER_ON, 1}, {LE_IFX_CRP_DRY_WET, 0.7f}, {LE_IFX_CRP_DRIVE, 0.4f}},
  };
  for (int32_t i = 0; i < N; ++i) {
    g_ifx_in[0][i] = 0.2f * sinf((float)i * 0.03f) + 0.1f * sinf((float)i * 0.31f);
    g_ifx_in[1][i] = 0.2f * sinf((float)i * 0.05f);
  }
  float v[LE_IFX_CRP_PARAMS], then[LE_IFX_CRP_PARAMS];
  CHECK(le_inst_fx_defaults(LE_INST_FX_CORPUS, v, LE_IFX_CRP_PARAMS) == LE_OK);
  v[LE_IFX_CRP_DECAY] = 0.1f;
  v[LE_IFX_CRP_DRIVE] = 0.0f;
  for (size_t k = 0; k < sizeof(to) / sizeof(to[0]); ++k) {
    memcpy(then, v, sizeof(then));
    for (int i = 0; i < 4 && to[k][i].p != 0; ++i) then[to[k][i].p] = to[k][i].to;
    ifx_run(LE_INST_FX_CORPUS, v, then, 48000, N, 64, 0.0f, g_ifx_out);
    ifx_run(LE_INST_FX_CORPUS, then, NULL, 48000, N, 64, 0.0f, g_ifx_ref);
    CHECK(ifx_peak(g_ifx_out, N) <= 1.0f && ifx_energy(g_ifx_ref, N - 4800, N) > 1.0);
    float apart = 0.0f;
    for (int32_t i = N - 4800; i < N; ++i) {
      apart = fmaxf(apart, fabsf(g_ifx_out[0][i] - g_ifx_ref[0][i]));
      apart = fmaxf(apart, fabsf(g_ifx_out[1][i] - g_ifx_ref[1][i]));
    }
    if (!(apart < 1e-3f)) printf("  change %zu: %g apart\n", k, apart);
    CHECK(apart < 1e-3f);
  }
}

/* The song's beats at frame `at` of a block, at 120 to the minute. */
static le_inst_beat ifx_beat(int32_t rate, double at) {
  const double frame = 2.0 / rate;
  return (le_inst_beat){
      .bpm = 120.0f, .frame = frame, .bar = 4.0, .at = at * frame, .running = 1};
}

/* Against values worked out beforehand: what repeats, when and how, and what
 * the dice of a fresh one say. */
static void test_instrument_fx_beat_repeat(void) {
  printf("test_instrument_fx_beat_repeat\n");
  enum { N = 24000 };
  const le_inst_fx* e = le_inst_fx_find(LE_INST_FX_BEAT_REPEAT);
#define BRP(P) LE_IFX_BRP_##P
  static const struct {
    int32_t rate;
    ifx_setting set[8];
    float want[7];
  } kinds[] = {
      {48000, {{0, 0}}, {0.5831883f, 0.2665684f, -0.1167841f, -0.4330127f, 0.2665684f, 0.1167841f, 0.2500000f}},
      {48000, {{BRP(MIX), 1}, {BRP(PITCH), 5}, {BRP(PITCH_DECAY), 0.5f}, {BRP(DECAY), 0.5f}, {BRP(GATE), 1}}, {0.2591281f, 0.1945398f, -0.2756486f, -0.1342612f, 0.1945398f, 0.2756486f, -0.1147724f}},
      {44100, {{BRP(MIX), 1}, {BRP(PITCH), 5}, {BRP(PITCH_DECAY), 0.5f}, {BRP(DECAY), 0.5f}, {BRP(GATE), 1}}, {0.1665782f, -0.3486058f, -0.2303229f, -0.0461801f, 0.0857150f, -0.2136952f, -0.6410304f}},
      {96000, {{BRP(MIX), 1}, {BRP(PITCH), 5}, {BRP(PITCH_DECAY), 0.5f}, {BRP(DECAY), 0.5f}, {BRP(GATE), 1}}, {0.1629594f, 0.3294095f, 0.3695518f, 0.1857554f, -0.3503123f, -0.0309278f, 0.2658305f}},
      {48000, {{BRP(MIX), 2}, {BRP(FILTER_ON), 1}, {BRP(FILTER_FREQUENCY), 900}, {BRP(FILTER_WIDTH), 3}, {BRP(VOLUME), 0.7f}, {BRP(OFFSET), 1}, {BRP(GRID), 3}}, {0.0000000f, 0.0000000f, 0.0000000f, 0.1537171f, 0.0000000f, 0.0000000f, 0.0820478f}},
      {44100, {{BRP(MIX), 2}, {BRP(FILTER_ON), 1}, {BRP(FILTER_FREQUENCY), 900}, {BRP(FILTER_WIDTH), 3}, {BRP(VOLUME), 0.7f}, {BRP(OFFSET), 1}, {BRP(GRID), 3}}, {0.0000000f, 0.0000000f, 0.0000000f, -0.1226581f, 0.0000000f, 0.0000000f, 0.0000000f}},
      {96000, {{BRP(MIX), 2}, {BRP(FILTER_ON), 1}, {BRP(FILTER_FREQUENCY), 900}, {BRP(FILTER_WIDTH), 3}, {BRP(VOLUME), 0.7f}, {BRP(OFFSET), 1}, {BRP(GRID), 3}}, {0.0000000f, 0.0000000f, 0.0000000f, 0.0000000f, 0.1609971f, 0.1674733f, 0.1638544f}},
      {48000, {{BRP(MIX), 2}, {BRP(REPEAT), 1}, {BRP(GRID), 4}, {BRP(NO_TRIPLETS), 1}}, {-0.2714628f, 0.3922131f, 0.2076585f, -0.4001904f, 0.4776085f, 0.2363831f, 0.3922131f}},
      {48000, {{BRP(MIX), 1}, {BRP(CHANCE), 0.7f}, {BRP(VARIATION), 4}, {BRP(INTERVAL), 1}, {BRP(GATE), 1}}, {0.2829629f, -0.2500000f, 0.2828427f, -0.4330127f, -0.2500000f, -0.2828427f, -0.3139649f}},
      {48000, {{BRP(MIX), 1}, {BRP(VARIATION), 6}, {BRP(VARIES), 3}, {BRP(INTERVAL), 3}, {BRP(GATE), 3}}, {0.3280382f, -0.0070606f, -0.0056327f, -0.1608915f, -0.3964804f, 0.2439198f, -0.1858278f}},
      {48000, {{BRP(MIX), 1}, {BRP(VARIATION), 6}, {BRP(VARIES), 4}, {BRP(INTERVAL), 3}, {BRP(GATE), 3}}, {0.3002253f, 0.5465320f, 0.1040333f, 0.5946020f, -0.1858278f, 0.2947930f, -0.6829111f}},
  };
  static const ifx_setting all[] = {{BRP(INTERVAL), 2}, {BRP(GATE), 0}, {BRP(GRID), 5}};
#undef BRP
  static const int32_t at[7][2] = {{3100, 0},  {5000, 0},  {5000, 1}, {10000, 0},
                                   {17000, 0}, {17000, 1}, {23000, 0}};
  static const int32_t blocks[] = {64, 256, 177};
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    float v[LE_IFX_BRP_PARAMS];
    CHECK(le_inst_fx_defaults(LE_INST_FX_BEAT_REPEAT, v, LE_IFX_BRP_PARAMS) == LE_OK);
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); ++i) v[all[i].p] = all[i].to;
    for (int i = 0; i < 8 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    ifx_two_tones(kinds[k].rate, N, g_ifx_out);
    void* d = calloc(1, e->size(kinds[k].rate));
    CHECK(d != NULL);
    e->init(d, kinds[k].rate, v);
    for (int32_t i = 0; i < N;) {
      const int32_t block = blocks[k % 3], n = N - i < block ? N - i : block;
      const le_inst_beat beat = ifx_beat(kinds[k].rate, i);
      e->set_beat(d, &beat);
      e->process(d, g_ifx_out[0] + i, g_ifx_out[1] + i, n);
      i += n;
    }
    for (int i = 0; i < 7; ++i) {
      const float got = g_ifx_out[at[i][1]][at[i][0]];
      if (!(fabsf(got - kinds[k].want[i]) < 2e-5f)) {
        printf("  kind %zu value %d: %.7f, not %.7f\n", k, i, got, kinds[k].want[i]);
      }
      CHECK(fabsf(got - kinds[k].want[i]) < 2e-5f);
    }
    free(d);
  }
}

/* The first frame that is a repeat's, in the place of a steady sound, or -1. */
static int32_t ifx_first_repeat(le_fx_slot* s, double beat, double lap, int running,
                                int32_t frames) {
  float l[64], r[64];
  for (int32_t i = 0; i < frames; i += 64) {
    le_inst_beat b = ifx_beat(48000, 0.0);
    b.at = running ? beat + i * b.frame : 0.0;
    b.lap = lap;
    b.running = running;
    if (lap > 0.0) b.at = fmod(b.at, lap);
    for (int j = 0; j < 64; ++j) l[j] = r[j] = 0.5f;
    le_fx_slot_process(s, l, r, 64, &b);
    for (int j = 0; j < 64; ++j) {
      if (l[j] < 0.3f) return i + j;
    }
  }
  return -1;
}

/* It repeats at the song's beats: where the song is when it comes in, where
 * it jumps to, on through a loop that starts over, and by itself without one.
 */
static void test_instrument_fx_beat_repeat_song(void) {
  printf("test_instrument_fx_beat_repeat_song\n");
  const int32_t fx = LE_INST_FX_BEAT_REPEAT;
  static le_fx_slot s;
  float v[LE_IFX_BRP_PARAMS];
  CHECK(le_inst_fx_defaults(fx, v, LE_IFX_BRP_PARAMS) == LE_OK);
  v[LE_IFX_BRP_MIX] = 1.0f;
  v[LE_IFX_BRP_VOLUME] = 0.1f;
  v[LE_IFX_BRP_INTERVAL] = 5.0f; /* 4 beats */
  v[LE_IFX_BRP_GRID] = 7.0f;     /* a quarter of one */
  v[LE_IFX_BRP_GATE] = 3.0f;
  /* a beat before the bar: a beat and a slice until the first repeat */
  CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
  int32_t at = ifx_first_repeat(&s, 3.0, 0.0, 1, 60000);
  CHECK(at > 24000 + 5900 && at < 24000 + 6100);
  /* the song jumps from a bar's second beat to half a beat before another */
  le_fx_slot_clear(&s);
  CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
  CHECK(ifx_first_repeat(&s, 1.0, 0.0, 1, 12000) == -1);
  at = ifx_first_repeat(&s, 11.5, 0.0, 1, 60000);
  CHECK(at > 12000 + 5900 && at < 12000 + 6100);
  /* a loop of six beats, from its fifth: the eighth beat of the song is two
   * into the second lap */
  le_fx_slot_clear(&s);
  CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
  at = ifx_first_repeat(&s, 5.0, 6.0, 1, 120000);
  CHECK(at > 3 * 24000 + 5900 && at < 3 * 24000 + 6100);
  /* without a song it starts at once, and again after every interval */
  le_fx_slot_clear(&s);
  CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
  at = ifx_first_repeat(&s, 0.0, 0.0, 0, 60000);
  CHECK(at > 5900 && at < 6100);
  /* turned to hold, it repeats until it is let go */
  const le_inst_beat none = {.frame = 2.0 / 48000.0, .bar = 4.0};
  v[LE_IFX_BRP_REPEAT] = 1.0f;
  v[LE_IFX_BRP_CHANCE] = 0.0f;
  CHECK(le_fx_slot_set_params(&s, 0, fx, v) == LE_OK);
  float l[512], r[512], most = 0.0f;
  for (int i = 0; i < 400; ++i) {
    for (int j = 0; j < 512; ++j) l[j] = r[j] = 0.5f;
    le_fx_slot_process(&s, l, r, 512, &none);
    for (int j = 0; j < 512 && i > 60; ++j) most = fmaxf(most, l[j]);
  }
  CHECK(most < 0.3f);
  v[LE_IFX_BRP_REPEAT] = 0.0f;
  CHECK(le_fx_slot_set_params(&s, 0, fx, v) == LE_OK);
  for (int j = 0; j < 512; ++j) l[j] = r[j] = 0.5f;
  le_fx_slot_process(&s, l, r, 512, &none);
  CHECK(l[511] == 0.5f);
  le_fx_slot_clear(&s);
}

/* `n` frames of the burst through `fx`, at 120 to the minute: the song at
 * beat `at`, or going on by itself unless it `runs`; `lap` as in a beat. */
static void ifx_at_beat(le_fx_slot* s, double at, double lap, int runs, int32_t n,
                        float out[2][IFX_LONG]) {
  memcpy(out[0], g_ifx_in[0], sizeof(float) * (size_t)n);
  memcpy(out[1], g_ifx_in[1], sizeof(float) * (size_t)n);
  for (int32_t i = 0; i < n; i += 64) {
    le_inst_beat beat = ifx_beat(48000, i);
    beat.at += at;
    beat.lap = lap;
    beat.running = runs;
    if (lap > 0.0) beat.at = fmod(beat.at, lap);
    le_fx_slot_process(s, out[0] + i, out[1] + i, n - i < 64 ? n - i : 64, &beat);
  }
}

/* What moves an effect at the tempo has its place in the song: the same for
 * every pass of the same bar, however the song came to it, and another in
 * between. */
static void test_instrument_fx_follow_the_song(void) {
  printf("test_instrument_fx_follow_the_song\n");
  enum { N = 36000 }; /* a beat and a half */
  /* Each set to a wave of a bar at the tempo, wide and without feedback, or
   * to act once a bar. `same`: how close two passes come; 0 for one with a
   * tone of its own, which only plays alike from its start. */
  static const struct {
    int32_t fx;
    ifx_setting set[8];
    float same;
  } kinds[] = {
      {LE_INST_FX_AUTO_PAN,
       {{LE_IFX_APN_SYNC, 1}, {LE_IFX_APN_BEATS, 15}, {LE_IFX_APN_AMOUNT, 1}}, 1e-5f},
      {LE_INST_FX_OLD_AUTO_FILTER,
       {{LE_IFX_OAF_LFO_SYNC, 1}, {LE_IFX_OAF_LFO_BEATS, 15}, {LE_IFX_OAF_CUTOFF, 70},
        {LE_IFX_OAF_LFO_AMOUNT, 24}}, 1e-3f},
      {LE_INST_FX_OLD_FLANGER,
       {{LE_IFX_OFL_LFO_SYNC, 1}, {LE_IFX_OFL_LFO_BEATS, 15}, {LE_IFX_OFL_LFO_AMOUNT, 1},
        {LE_IFX_OFL_FEEDBACK, 0}, {LE_IFX_OFL_DRY_WET, 1}}, 1e-3f},
      {LE_INST_FX_OLD_PHASER,
       {{LE_IFX_OPH_LFO_SYNC, 1}, {LE_IFX_OPH_LFO_BEATS, 15}, {LE_IFX_OPH_LFO_AMOUNT, 1},
        {LE_IFX_OPH_FEEDBACK, 0}, {LE_IFX_OPH_DRY_WET, 1}}, 1e-3f},
      {LE_INST_FX_PHASER,
       {{LE_IFX_PHA_SYNC, 1}, {LE_IFX_PHA_SYNCED, 6}, {LE_IFX_PHA_AMOUNT, 1}}, 1e-3f},
      {LE_INST_FX_AUTO_FILTER,
       {{LE_IFX_AFL_LFO_TIME, 2}, {LE_IFX_AFL_LFO_BEATS, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.5f},
        {LE_IFX_AFL_FREQUENCY, 800}}, 1e-3f},
      {LE_INST_FX_ROAR,
       {{LE_IFX_ROA_LFO1_TIME, 1}, {LE_IFX_ROA_LFO1_SYNC, 0}, {LE_IFX_ROA_COMPRESSION, 0},
        {LE_IFX_ROA_MATRIX, 0.5f}}, 1e-3f},
      {LE_INST_FX_ECHO,
       {{LE_IFX_ECHO_MOD_RATE, 6}, {LE_IFX_ECHO_SYNC_L, 0}, {LE_IFX_ECHO_SYNC_R, 0},
        {LE_IFX_ECHO_TIME_L, 0.02f}, {LE_IFX_ECHO_TIME_R, 0.02f}, {LE_IFX_ECHO_FEEDBACK, 0},
        {LE_IFX_ECHO_MOD_TIME, 1}}, 1e-3f},
      {LE_INST_FX_SHIFTER,
       {{LE_IFX_SHF_LFO_SYNC, 1}, {LE_IFX_SHF_LFO_BEATS, 6}, {LE_IFX_SHF_MODE, 1},
        {LE_IFX_SHF_LFO_HZ, 2000}}, 0.0f},
      {LE_INST_FX_SPECTRAL_TIME,
       {{LE_IFX_SPT_FREEZER, 1}, {LE_IFX_SPT_FREEZE, 1}, {LE_IFX_SPT_DELAY, 0},
        {LE_IFX_SPT_RETRIGGER, 1}, {LE_IFX_SPT_RETRIGGER_SYNC, 1}, {LE_IFX_SPT_INTERVAL_SYNC, 1},
        {LE_IFX_SPT_INTERVAL_NOTE, 15}, {LE_IFX_SPT_DRY_WET, 1}}, 0.0f},
  };
  ifx_two_tones(48000, N, g_ifx_in);
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    const int32_t fx = kinds[k].fx;
    const le_inst_fx* e = le_inst_fx_find(fx);
    static le_fx_slot s;
    static float fourth[2][IFX_LONG], first[2][IFX_LONG];
    float v[LE_INST_FX_MAX_PARAMS];
    CHECK(e->set_beat != NULL);
    CHECK(le_inst_fx_defaults(fx, v, e->params) == LE_OK);
    for (int i = 0; i < 8 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
    ifx_at_beat(&s, 9.0, 0.0, 1, N, g_ifx_ref); /* from a bar's second beat */
    if (kinds[k].same == 0.0f) {
      CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
      ifx_at_beat(&s, 21.0, 0.0, 1, N, g_ifx_out);
      CHECK(ifx_apart(g_ifx_out, g_ifx_ref, N / 2, N) < 1e-5f);
      CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
      ifx_at_beat(&s, 3.0, 0.0, 1, N, fourth);
      if (!(ifx_apart(fourth, g_ifx_ref, N / 2, N) > 0.05f)) printf("  effect %d stays\n", fx);
      CHECK(ifx_apart(fourth, g_ifx_ref, N / 2, N) > 0.05f);
      le_fx_slot_clear(&s);
      continue;
    }
    ifx_at_beat(&s, 21.0, 0.0, 1, N, g_ifx_out); /* another's, by a jump */
    const float jumped = ifx_apart(g_ifx_out, g_ifx_ref, N / 2, N);
    ifx_at_beat(&s, 3.0, 0.0, 1, N, fourth);
    const float other = ifx_apart(fourth, g_ifx_ref, N / 2, N);
    ifx_at_beat(&s, 8.0, 0.0, 1, N, first);
    /* a loop of three beats, from its second: the next time round that is
     * the song's fifth, a bar's first */
    ifx_at_beat(&s, 1.0, 3.0, 1, N, g_ifx_out);
    ifx_at_beat(&s, 2.5, 3.0, 1, N, g_ifx_out);
    ifx_at_beat(&s, 1.0, 3.0, 1, N, g_ifx_out);
    const float lapped = ifx_apart(g_ifx_out, first, N / 2, N);
    /* and by itself it goes on, to the bar's fourth */
    ifx_at_beat(&s, 0.0, 0.0, 0, N, g_ifx_out);
    ifx_at_beat(&s, 0.0, 0.0, 0, N, g_ifx_out);
    const float alone = ifx_apart(g_ifx_out, fourth, N / 2, N);
    /* a wave that adds up its steps may stray by 1/500 of a cycle */
    const float near = other * 0.4f;
    if (!(jumped < kinds[k].same && lapped < near && alone < near && other > 0.05f)) {
      printf("  effect %d: %g %g %g apart, %g\n", fx, jumped, lapped, alone, other);
    }
    CHECK(jumped < kinds[k].same && lapped < near && alone < near && other > 0.05f);
    le_fx_slot_clear(&s);
  }
}

/* Set to other note values as it plays, an effect plays as one that had them
 * all along, and a new list of effects goes on in the same lap of a loop. */
static void test_instrument_fx_changes_in_the_song(void) {
  printf("test_instrument_fx_changes_in_the_song\n");
  enum { N = 36000 };
  static const struct {
    int32_t fx;
    ifx_setting set[8];
    ifx_setting from;
  } kinds[] = {
      /* the wave held at each half note, and at each sixteenth before */
      {LE_INST_FX_AUTO_FILTER,
       {{LE_IFX_AFL_LFO_TIME, 2}, {LE_IFX_AFL_LFO_BEATS, 6}, {LE_IFX_AFL_LFO_AMOUNT, 0.5f},
        {LE_IFX_AFL_FREQUENCY, 800}, {LE_IFX_AFL_LFO_QUANTIZE, 2}, {LE_IFX_AFL_LFO_GRID, -1}},
       {LE_IFX_AFL_LFO_GRID, -4}},
      {LE_INST_FX_PHASER,
       {{LE_IFX_PHA_SYNC, 1}, {LE_IFX_PHA_SYNCED, 6}, {LE_IFX_PHA_AMOUNT, 1}},
       {LE_IFX_PHA_SYNCED, 3}},
      {LE_INST_FX_ROAR,
       {{LE_IFX_ROA_LFO1_TIME, 1}, {LE_IFX_ROA_LFO1_SYNC, 0}, {LE_IFX_ROA_COMPRESSION, 0},
        {LE_IFX_ROA_MATRIX, 0.5f}},
       {LE_IFX_ROA_LFO1_SYNC, 1}},
      {LE_INST_FX_ECHO,
       {{LE_IFX_ECHO_MOD_RATE, 6}, {LE_IFX_ECHO_SYNC_L, 0}, {LE_IFX_ECHO_SYNC_R, 0},
        {LE_IFX_ECHO_TIME_L, 0.02f}, {LE_IFX_ECHO_TIME_R, 0.02f}, {LE_IFX_ECHO_FEEDBACK, 0},
        {LE_IFX_ECHO_MOD_TIME, 0.1f}},
       {LE_IFX_ECHO_MOD_RATE, 3}},
  };
  static le_fx_slot s;
  float v[LE_INST_FX_MAX_PARAMS], w[LE_INST_FX_MAX_PARAMS];
  ifx_two_tones(48000, N, g_ifx_in);
  for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); ++k) {
    const int32_t fx = kinds[k].fx;
    const int32_t params = le_inst_fx_find(fx)->params;
    CHECK(le_inst_fx_defaults(fx, v, params) == LE_OK);
    for (int i = 0; i < 8 && kinds[k].set[i].p != 0; ++i) v[kinds[k].set[i].p] = kinds[k].set[i].to;
    memcpy(w, v, sizeof(v));
    w[kinds[k].from.p] = kinds[k].from.to;
    CHECK(le_fx_slot_set(&s, 48000, &fx, 1, v, NULL) == LE_OK);
    ifx_at_beat(&s, 9.3, 0.0, 1, N, g_ifx_out);
    ifx_at_beat(&s, 10.8, 0.0, 1, N, g_ifx_ref);
    le_fx_slot_clear(&s);
    CHECK(le_fx_slot_set(&s, 48000, &fx, 1, w, NULL) == LE_OK);
    ifx_at_beat(&s, 9.3, 0.0, 1, N, g_ifx_out);
    CHECK(le_fx_slot_set_params(&s, 0, fx, v) == LE_OK);
    ifx_at_beat(&s, 10.8, 0.0, 1, N, g_ifx_out);
    /* once the song's twelfth beat has come, for the held wave */
    const float apart = ifx_apart(g_ifx_out, g_ifx_ref, 30000, N);
    if (!(apart < 0.02f)) printf("  effect %d: %g apart\n", fx, apart);
    CHECK(apart < 0.02f);
    le_fx_slot_clear(&s);
  }
  /* freezes at each half note, set to that from a time in seconds */
  const int32_t spt = LE_INST_FX_SPECTRAL_TIME;
  int32_t loud[2] = {0, 0};
  for (int k = 0; k < 2; ++k) {
    const le_inst_fx* e = le_inst_fx_find(spt);
    void* d = calloc(1, e->size(48000));
    CHECK(d != NULL);
    CHECK(le_inst_fx_defaults(spt, v, e->params) == LE_OK);
    v[LE_IFX_SPT_FREEZER] = v[LE_IFX_SPT_FREEZE] = v[LE_IFX_SPT_RETRIGGER] = 1.0f;
    v[LE_IFX_SPT_RETRIGGER_SYNC] = v[LE_IFX_SPT_INTERVAL_SYNC] = v[LE_IFX_SPT_DRY_WET] = 1.0f;
    v[LE_IFX_SPT_DELAY] = 0.0f;
    v[LE_IFX_SPT_INTERVAL_NOTE] = 13.0f;
    v[LE_IFX_SPT_INTERVAL] = 10.0f;
    memcpy(w, v, sizeof(v));
    if (k == 1) w[LE_IFX_SPT_INTERVAL_SYNC] = 0.0f;
    e->init(d, 48000, w);
    float l[64], r[64];
    /* quiet, and loud from the song's eleventh beat on: heard once it is
     * frozen, at the twelfth */
    for (int32_t i = 0; i < 6 * 24000; i += 64) {
      const le_inst_beat beat = {.bpm = 120.0f, .frame = 1.0 / 24000, .bar = 4.0,
                                 .at = 8.3 + i / 24000.0, .running = 1};
      if (i == 64 * 562) e->set_values(d, v);
      const float g = beat.at > 11.0 ? 0.5f : 0.01f;
      for (int j = 0; j < 64; ++j) {
        l[j] = r[j] = g * (float)sin(6.283185307179586 * 440.0 * (i + j) / 48000.0);
      }
      e->set_tempo(d, 120.0f);
      e->set_beat(d, &beat);
      e->process(d, l, r, 64);
      for (int j = 0; j < 64 && loud[k] == 0; ++j) {
        if (fabsf(l[j]) > 0.2f) loud[k] = i + j;
      }
    }
    free(d);
  }
  if (abs(loud[1] - loud[0]) > 2048) printf("  frozen at %d and %d\n", loud[0], loud[1]);
  CHECK(loud[0] > 0 && abs(loud[1] - loud[0]) <= 2048);
  /* a pan of four bars in a loop of one: the second bar is the second still */
  const int32_t pan = LE_INST_FX_AUTO_PAN, both[2] = {pan, LE_INST_FX_MIXER};
  CHECK(le_inst_fx_defaults(pan, v, LE_IFX_APN_PARAMS) == LE_OK);
  v[LE_IFX_APN_SYNC] = v[LE_IFX_APN_AMOUNT] = 1.0f;
  v[LE_IFX_APN_BEATS] = 19.0f;
  CHECK(le_inst_fx_defaults(both[1], v + LE_IFX_APN_PARAMS, 3) == LE_OK);
  CHECK(le_fx_slot_set(&s, 48000, &pan, 1, v, NULL) == LE_OK);
  ifx_at_beat(&s, 5.6, 0.0, 1, N, g_ifx_ref);
  le_fx_slot_clear(&s);
  CHECK(le_fx_slot_set(&s, 48000, &pan, 1, v, NULL) == LE_OK);
  for (int k = 0; k < 4; ++k) ifx_at_beat(&s, 0.1 + k * 1.375, 4.0, 1, 33000, g_ifx_out);
  CHECK(le_fx_slot_set(&s, 48000, both, 2, v, NULL) == LE_OK);
  ifx_at_beat(&s, 5.6, 4.0, 1, N, g_ifx_out);
  CHECK(ifx_apart(g_ifx_out, g_ifx_ref, N / 2, N) < 0.01f);
  le_fx_slot_clear(&s);
}

static void run_instrument_fx_tests(void) {
  test_instrument_fx_off_and_on();
  test_engine_instrument_fx_cut();
  test_engine_instrument_fx_signature();
  test_engine_instrument_fx_no_tempo();
  test_instrument_fx_delay_tempo();
  test_instrument_fx_strip();
  test_instrument_fx_latency();
  test_instrument_fx_handover();
  test_instrument_fx_arguments();
  test_engine_instrument_fx();
  test_instrument_fx_limits();
  test_instrument_fx_blocks();
  test_instrument_fx_saturator();
  test_instrument_fx_delay();
  test_instrument_fx_reverb();
  test_instrument_fx_channel_eq();
  test_instrument_fx_chorus();
  test_instrument_fx_phaser();
  test_instrument_fx_limiter();
  test_instrument_fx_eq_eight();
  test_instrument_fx_utility();
  test_instrument_fx_compressor();
  test_instrument_fx_drum_buss();
  test_instrument_fx_echo();
  test_instrument_fx_redux();
  test_instrument_fx_glue();
  test_instrument_fx_eq_three();
  test_instrument_fx_older();
  test_instrument_fx_pedal();
  test_instrument_fx_auto_pan();
  test_instrument_fx_shifter();
  test_instrument_fx_auto_filter();
  test_instrument_fx_old_auto_filter();
  test_instrument_fx_auto_filter_live();
  test_instrument_fx_multiband();
  test_instrument_fx_multiband_switches();
  test_instrument_fx_grain_delay();
  test_instrument_fx_erosion();
  test_instrument_fx_tube();
  test_instrument_fx_vinyl();
  test_instrument_fx_gate();
  test_instrument_fx_old_flanger();
  test_instrument_fx_old_phaser();
  test_instrument_fx_old_redux();
  test_instrument_fx_filter_delay();
  test_instrument_fx_roar();
  test_instrument_fx_roar_gate();
  test_instrument_fx_roar_any();
  test_instrument_fx_spectral_time();
  test_instrument_fx_spectral_time_freeze();
  test_instrument_fx_spectral_time_waits();
  test_instrument_fx_spectral_time_lets_go();
  test_instrument_fx_spectral_time_anew();
  test_instrument_fx_spectral_time_any();
  test_instrument_fx_spectral_resonator();
  test_instrument_fx_spectral_resonator_rings();
  test_instrument_fx_spectral_resonator_fewer();
  test_instrument_fx_spectral_resonator_moves();
  test_instrument_fx_spectral_resonator_waits();
  test_instrument_fx_vocoder();
  test_instrument_fx_vocoder_changes();
  test_instrument_fx_resonators();
  test_instrument_fx_corpus();
  test_instrument_fx_corpus_changes();
  test_instrument_fx_beat_repeat();
  test_instrument_fx_beat_repeat_song();
  test_instrument_fx_follow_the_song();
  test_instrument_fx_changes_in_the_song();
  test_instrument_fx_convolver();
  test_instrument_fx_hybrid();
  test_instrument_fx_hybrid_response();
}
