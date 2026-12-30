/* SEG-109: the Wavetable device. Its own module first (wavetable_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_collision.h (opr_* helpers,
 * drift_run, the ins_* helpers). The wavetables here are made up: a sine
 * frame and a saw frame, never a file. */

#include "wavetable_voice.h"

static le_wavetable g_wavetable;

/* Slot k's Wavetable instance in engine e. */
static le_wavetable* eng_wavetable(le_engine* e, int32_t k) {
  return (le_wavetable*)le_instruments_device(e, LE_INST_DEVICE_WAVETABLE, k);
}

/* Two frames: a sine, then a band-limited saw (16 harmonics). */
static float g_wt_frames[2 * LE_WT_FRAME];
static void wt_fixture_frames(void) {
  for (int32_t i = 0; i < LE_WT_FRAME; ++i) {
    const double ph = 2.0 * 3.14159265358979323846 * (double)i / LE_WT_FRAME;
    g_wt_frames[i] = (float)sin(ph);
    double saw = 0.0;
    for (int32_t h = 1; h <= 16; ++h) saw += sin(ph * h) / h;
    g_wt_frames[LE_WT_FRAME + i] = (float)(saw * 0.5);
  }
}

static void wavetable_reference(le_wavetable* d) {
  CHECK(le_wavetable_init(d, OPR_SR) == 0);
  wt_fixture_frames();
  CHECK(le_wavetable_prepare_table(d, 0, g_wt_frames, 2) == 0);
  CHECK(le_wavetable_prepare_table(d, 1, g_wt_frames, 2) == 0);
}

static void wavetable_set(le_wavetable* d, int32_t p, float v) {
  static float vals[LE_WT_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_wavetable_set_values(d, vals);
}

/* A note plays the first frame (a sine) at its pitch; position 1 plays the
 * saw, with its harmonics; the release ends the voice. */
static void test_wavetable_plays(void) {
  printf("test_wavetable_plays\n");
  enum { N = 24000 };
  static float l[N], r[N];
  wavetable_reference(&g_wavetable);
  CHECK(le_wavetable_note_on(&g_wavetable, 1, 69, 127, 0) == 0);
  le_wavetable_render(&g_wavetable, l, r, N);
  CHECK(opr_peak(l, N) > 0.01f);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.003);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 30.0 * opr_component(l + N / 2, N / 2, 880.0));
  CHECK(memcmp(l, r, sizeof(l)) == 0);
  wavetable_reference(&g_wavetable);
  wavetable_set(&g_wavetable, LE_WT_OSC1 + LE_WT_OSC_POSITION, 1.0f);
  CHECK(le_wavetable_note_on(&g_wavetable, 1, 69, 127, 0) == 0);
  le_wavetable_render(&g_wavetable, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 880.0) > 0.25 * opr_component(l + N / 2, N / 2, 440.0));
  le_wavetable_note_off(&g_wavetable, 1);
  for (int32_t k = 0; k < 4; ++k) le_wavetable_render(&g_wavetable, l, r, N);
  CHECK(le_wavetable_active(&g_wavetable) == 0);
  CHECK(opr_peak(l, N) == 0.0f);
}

/* Without a wavetable an oscillator plays the built-in one: its first frame
 * a sine. Bad hand-overs are refused. */
static void test_wavetable_no_table(void) {
  printf("test_wavetable_no_table\n");
  enum { N = 24000 };
  static float l[N], r[N];
  CHECK(le_wavetable_init(&g_wavetable, OPR_SR) == 0);
  CHECK(le_wavetable_prepare_table(&g_wavetable, 0, NULL, 0) == 0);
  CHECK(le_wavetable_note_on(&g_wavetable, 1, 69, 127, 0) == 0);
  le_wavetable_render(&g_wavetable, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 0.003);
  CHECK(opr_component(l + N / 2, N / 2, 440.0) > 30.0 * opr_component(l + N / 2, N / 2, 880.0));
  CHECK(le_wavetable_prepare_table(&g_wavetable, 2, g_wt_frames, 1) == -1);
  CHECK(le_wavetable_prepare_table(&g_wavetable, 0, g_wt_frames, LE_WT_FRAMES_MAX + 1) == -1);
  CHECK(le_wavetable_prepare_table(&g_wavetable, 0, NULL, 1) == -1);
}

/* Every parameter at both ends, on a low and a high note: finite. */
static void test_wavetable_extremes(void) {
  printf("test_wavetable_extremes\n");
  enum { N = 2400 };
  static float l[N], r[N];
  static const int32_t notes[2] = {0, 127};
  for (int32_t p = 0; p < LE_WT_MOD; ++p) {
    for (int m = 0; m < 2; ++m) {
      for (int k = 0; k < 2; ++k) {
        wavetable_reference(&g_wavetable);
        wavetable_set(&g_wavetable, LE_WT_OSC2 + LE_WT_OSC_ON, 1.0f);
        wavetable_set(&g_wavetable, LE_WT_SUB_ON, 1.0f);
        wavetable_set(&g_wavetable, LE_WT_FILTER2 + LE_WT_FILTER_ON, 1.0f);
        wavetable_set(&g_wavetable, p, m ? 1e9f : -1e9f);
        CHECK(le_wavetable_note_on(&g_wavetable, 1, notes[k], 127, 0) == 0);
        le_wavetable_render(&g_wavetable, l, r, N);
        int finite = 1;
        for (int32_t i = 0; i < N; ++i) finite &= isfinite(l[i]) && isfinite(r[i]);
        if (!finite) printf("  param %d %s note %d: not finite\n", p, m ? "max" : "min", notes[k]);
        CHECK(finite);
      }
    }
  }
}

/* The voice count: eight by default, the oldest stolen past it; mono
 * keeps one. */
static void test_wavetable_voices(void) {
  printf("test_wavetable_voices\n");
  enum { N = 480 };
  static float l[N], r[N];
  wavetable_reference(&g_wavetable);
  for (int32_t k = 0; k < 10; ++k) {
    CHECK(le_wavetable_note_on(&g_wavetable, (uint32_t)(k + 1), 60 + k, 100, 0) == 0);
    le_wavetable_render(&g_wavetable, l, r, N);
  }
  CHECK(le_wavetable_active(&g_wavetable) == 8);
  CHECK(g_wavetable.stolen == 2);
  wavetable_reference(&g_wavetable);
  wavetable_set(&g_wavetable, LE_WT_MONO_POLY, 0.0f);
  CHECK(le_wavetable_note_on(&g_wavetable, 1, 60, 100, 0) == 0);
  CHECK(le_wavetable_note_on(&g_wavetable, 2, 64, 100, 0) == 0);
  le_wavetable_render(&g_wavetable, l, r, N);
  CHECK(le_wavetable_active(&g_wavetable) == 1);
  CHECK(g_wavetable.voices[0].note == 64);
  le_wavetable_note_off(&g_wavetable, 2);
  CHECK(g_wavetable.voices[0].note == 60);
}

/* An engine slot plays what the module plays offline, in any block size. */
static void test_engine_wavetable_slot_matches_offline(void) {
  printf("test_engine_wavetable_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  wavetable_reference(&g_wavetable);
  le_wavetable_set_voice_limit(&g_wavetable, 32);
  CHECK(le_wavetable_note_on(&g_wavetable, ins_origin(1), 57, 100, 0) == 0);
  le_wavetable_render(&g_wavetable, ref_l, ref_r, N);
  static const int32_t blocks[] = {48, 64, 1, 127, 512};
  for (int b = 0; b < 5; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_wavetable(e, 0, -1, 0, g_wt_frames, 2) == LE_OK);
    CHECK(le_engine_set_instrument_wavetable(e, 0, -1, 1, g_wt_frames, 2) == LE_OK);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_WAVETABLE, NULL) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_WAVETABLE);
    CHECK(snap.instrument_voices[0] == 1);
    CHECK(le_wavetable_active(eng_wavetable(e, 0)) == 1);
    CHECK(le_engine_set_instrument_wavetable(e, 0, -1, 2, g_wt_frames, 1) == LE_ERR_INVALID);
    le_engine_destroy(e);
  }
}

/* One setting of test_wavetable_shared_waves. */
typedef struct wt_share_case {
  int32_t rate, unison, voices, effect, moving;
} wt_share_case;

enum { WT_SHARE_N = 9600, WT_SHARE_BLOCK = 32 };

/* Plays both oscillators through what makes a voice build a wave: notes that
 * overlap, one of them gliding, Position moved by hand and by an LFO, unison
 * voices taken away and given back, and another wavetable. Returns how many
 * waves the first block copied. */
static int wavetable_share_render(le_wavetable* d, const wt_share_case* c, float* l, float* r) {
  CHECK(le_wavetable_init(d, c->rate) == 0);
  wt_fixture_frames();
  CHECK(le_wavetable_prepare_table(d, 0, g_wt_frames, 2) == 0);
  CHECK(le_wavetable_prepare_table(d, 1, NULL, 0) == 0);
  wavetable_set(d, LE_WT_OSC2 + LE_WT_OSC_ON, 1.0f);
  wavetable_set(d, LE_WT_OSC2 + LE_WT_OSC_DETUNE, 0.13f);
  wavetable_set(d, LE_WT_OSC1 + LE_WT_OSC_POSITION, 0.35f);
  wavetable_set(d, LE_WT_OSC2 + LE_WT_OSC_POSITION, 0.6f);
  for (int32_t o = LE_WT_OSC1; o <= LE_WT_OSC2; o += LE_WT_OSC2 - LE_WT_OSC1) {
    wavetable_set(d, o + LE_WT_OSC_EFFECT_MODE, (float)c->effect);
    wavetable_set(d, o + LE_WT_OSC_EFFECT1, 0.4f);
    wavetable_set(d, o + LE_WT_OSC_EFFECT2, 0.3f);
  }
  wavetable_set(d, LE_WT_UNISON_MODE, (float)c->unison);
  wavetable_set(d, LE_WT_UNISON_VOICES, (float)c->voices);
  wavetable_set(d, LE_WT_UNISON_AMOUNT, 0.5f);
  if (c->moving) {
    wavetable_set(d, LE_WT_LFO1 + LE_WT_LFO_RATE, 6.0f);
    wavetable_set(d, LE_WT_MOD_INDEX(1, 3), 0.4f); /* LFO 1 to oscillator 1's position */
  }
  const int before = le_wavetable_test_copies;
  int first = 0;
  for (int32_t b = 0; b * WT_SHARE_BLOCK < WT_SHARE_N; ++b) {
    switch (b) {
      case 0: CHECK(le_wavetable_note_on(d, 1, 45, 100, 0) == 0); break;
      case 40: CHECK(le_wavetable_note_on(d, 2, 45, 60, 0) == 0); break;
      case 60: wavetable_set(d, LE_WT_OSC2 + LE_WT_OSC_POSITION, 0.2f); break;
      case 100: wavetable_set(d, LE_WT_UNISON_VOICES, 2.0f); break;
      case 110: wavetable_set(d, LE_WT_OSC2 + LE_WT_OSC_POSITION, 0.9f); break;
      case 130: wavetable_set(d, LE_WT_UNISON_VOICES, (float)c->voices); break;
      case 150: wavetable_set(d, LE_WT_GLIDE, 0.05f); break;
      case 151: CHECK(le_wavetable_note_on(d, 3, 93, 100, 0) == 0); break;
      case 200: le_wavetable_note_off(d, 1); break;
      case 230: CHECK(le_wavetable_prepare_table(d, 1, g_wt_frames, 2) == 0); break;
      default: break;
    }
    le_wavetable_render(d, l + b * WT_SHARE_BLOCK, r + b * WT_SHARE_BLOCK, WT_SHARE_BLOCK);
    if (b == 0) first = le_wavetable_test_copies - before;
  }
  return first;
}

/* Unison voices copy the wave a sibling has built, and the output is, to the
 * bit, the one of every voice building its own. */
static void test_wavetable_shared_waves(void) {
  printf("test_wavetable_shared_waves\n");
  static float ref_l[WT_SHARE_N], ref_r[WT_SHARE_N], l[WT_SHARE_N], r[WT_SHARE_N];
  /* unison off, Classic, and Position Spread, where the first voice's wave is its own */
  static const int32_t unison[5][2] = {{0, 2}, {1, 2}, {1, 8}, {5, 2}, {5, 8}};
  for (int i = 0; i < 2 * 5 * 4 * 2; ++i) {
    const int32_t* u = unison[i / 8 % 5];
    const wt_share_case c = {i / 40 ? 96000 : 48000, u[0], u[1], i / 2 % 4, i % 2};
    le_wavetable_test_no_copy = 1;
    CHECK(wavetable_share_render(&g_wavetable, &c, ref_l, ref_r) == 0);
    le_wavetable_test_no_copy = 0;
    const int copied = wavetable_share_render(&g_wavetable, &c, l, r);
    CHECK(copied == 2 * (u[0] == 0 ? 0 : u[0] == 5 ? u[1] - 2 : u[1] - 1));
    const int same = memcmp(ref_l, l, sizeof(l)) == 0 && memcmp(ref_r, r, sizeof(r)) == 0;
    if (!same) {
      printf("  %d Hz, unison mode %d with %d voices, effect %d, moving %d: differs\n", c.rate,
             c.unison, c.voices, c.effect, c.moving);
    }
    CHECK(same);
    CHECK(opr_peak(ref_l, WT_SHARE_N) > 0.01);
  }
}

static void run_wavetable_tests(void) {
  test_wavetable_plays();
  test_wavetable_no_table();
  test_wavetable_extremes();
  test_wavetable_voices();
  test_wavetable_shared_waves();
  test_engine_wavetable_slot_matches_offline();
}
