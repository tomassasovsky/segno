/* SEG-109: the Meld device. Its own module first (meld_voice.c, driven
 * directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_operator.h (opr_* helpers, drift_run,
 * the ins_* helpers); SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these with the
 * instrument tests. */

#include "meld_voice.h"
#include "rt_alloc.h" /* LE_RT_ALLOC_USES_HEAP */

#if !LE_RT_ALLOC_USES_HEAP
#include <sys/mman.h> /* mincore */
#endif

/* Slot k's Meld instance in engine e. */
static le_meld* eng_meld(le_engine* e, int32_t k) {
  return (le_meld*)le_instruments_device(e, LE_INST_DEVICE_MELD, k);
}

static le_meld g_meld;

static void meld_init_ref(le_meld* d) {
  CHECK(le_meld_init(d, OPR_SR) == 0);
  le_meld_set_voice_limit(d, LE_MELD_VOICE_SLOTS * LE_MELD_COPIES);
}

/* Sets one parameter, the others as they are. */
static void meld_set(le_meld* d, int32_t p, float v) {
  static float vals[LE_MELD_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_meld_set_values(d, vals);
}

static void meld_eng(le_meld* d, int32_t e, int32_t field, float v) {
  meld_set(d, LE_MELD_ENGINE(e, field), v);
}

/* A reference patch: engine A's Basic Shapes sine at 0 dB held at full
 * level, the limiter off, attack immediate. */
static void meld_reference(le_meld* d) {
  meld_init_ref(d);
  meld_set(d, LE_MELD_LIMITER, 0.0f);
  meld_eng(d, 0, LE_MELD_E_AMP_ATTACK, 0.0f);
}

/* A sine at 0 dB peaks at 0.5 x 0.707 per channel at centre pan: the
 * device's output is half the voice sum and the pan law constant power. */
static void test_meld_sine_level(void) {
  printf("test_meld_sine_level\n");
  enum { N = 9600 };
  static float l[N], r[N];
  meld_reference(&g_meld);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.3536f) < 0.005f);
  CHECK(memcmp(l, r, sizeof(l)) == 0);
  CHECK(fabs(opr_component(l + N / 2, N / 2, opr_note_hz(60)) - 0.3536) < 0.01);
  /* engine volume in dB, the global volume linear, pan constant power */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_VOLUME, -6.0206f);
  meld_set(&g_meld, LE_MELD_VOLUME, 0.5f);
  meld_eng(&g_meld, 0, LE_MELD_E_PAN, -1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.125f) < 0.003f);
  CHECK(opr_peak(r + N / 2, N / 2) < 1e-4f);
}

/* Every oscillator at three macro settings and every filter at full
 * resonance and drive stays finite and bounded, on both engines. */
static void test_meld_every_osc_and_filter(void) {
  printf("test_meld_every_osc_and_filter\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const float macros[3] = {0.0f, 0.5f, 1.0f};
  for (int32_t t = 0; t < LE_MELD_OSC_TYPES; ++t) {
    for (int m = 0; m < 3; ++m) {
      meld_reference(&g_meld);
      meld_eng(&g_meld, 0, LE_MELD_E_OSC_TYPE, (float)t);
      meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, macros[m]);
      meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO2, macros[2 - m]);
      CHECK(le_meld_note_on(&g_meld, 1, m == 1 ? 96 : 36, 127, 0) == 0);
      le_meld_render(&g_meld, l, r, N);
      CHECK(opr_finite(l, N) && opr_finite(r, N));
      /* Rain's drops ring louder as the pitch rises */
      CHECK(opr_peak(l, N) < (t == LE_MELD_OSC_RAIN ? 32.0f : 4.0f));
    }
  }
  for (int32_t t = 0; t < LE_MELD_FILTER_TYPES; ++t) {
    for (int m = 0; m < 3; ++m) {
      meld_reference(&g_meld);
      meld_eng(&g_meld, 1, LE_MELD_E_ON, 1.0f);
      for (int32_t e = 0; e < 2; ++e) {
        meld_eng(&g_meld, e, LE_MELD_E_OSC_MACRO1, 2.0f / 3.0f); /* a saw */
        meld_eng(&g_meld, e, LE_MELD_E_FILTER_ON, 1.0f);
        meld_eng(&g_meld, e, LE_MELD_E_FILTER_TYPE, (float)t);
        meld_eng(&g_meld, e, LE_MELD_E_FILTER_FREQ, m == 0 ? 20.0f : m == 1 ? 1000.0f : 20480.0f);
        meld_eng(&g_meld, e, LE_MELD_E_FILTER_MACRO1, 1.0f);
        meld_eng(&g_meld, e, LE_MELD_E_FILTER_MACRO2, macros[m]);
      }
      CHECK(le_meld_note_on(&g_meld, 1, 36, 127, 0) == 0);
      le_meld_render(&g_meld, l, r, N);
      CHECK(opr_finite(l, N) && opr_finite(r, N));
      /* the Phaser's negative feedback near 0.98 rings up to 2 / (1 - fb) */
      CHECK(opr_peak(l, N) < (t == LE_MELD_FILTER_PHASER ? 32.0f : 8.0f));
    }
  }
}

/* The matrix: an adding target takes amount x the bipolar source, a gain
 * target only attenuates, by 1 - a+ + a u. */
static void test_meld_matrix(void) {
  printf("test_meld_matrix\n");
  enum { N = 9600 };
  static float l[N], r[N];
  /* velocity 127 into Pitch Mod at 0.25: an octave up (48 semitones per
   * unit) */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 1, 10), 0.25f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, 2.0 * opr_note_hz(60)) > 0.3);
  /* velocity into Volume at +1: velocity 1 is nearly silent, 127 full */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 24, 10), 1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 1, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  const float soft = opr_peak(l + N / 2, N / 2);
  CHECK(soft > 0.002f && soft < 0.004f);
  /* at -1 it is the other way round: velocity 1 nearly full */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 24, 10), -1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 1, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(opr_peak(l + N / 2, N / 2) > 0.34f);
  /* the mod wheel at rest moves nothing */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 1, 16), 1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, opr_note_hz(60)) > 0.34);
  /* the mod wheel into Volume at +1: a note started with the wheel down
   * is silent; the wheel moved up during the note reaches the copy over
   * 10 ms (30 control ticks), one step a tick */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 24, 16), 1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 4800);
  CHECK(opr_peak(l + 2400, 2400) < 1e-6f);
  le_meld_expression(&g_meld, LE_SYNTH_MOD, 1.0f);
  le_meld_render(&g_meld, l, r, 4800);
  const le_meld_copy* cp = NULL;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (le_meld_voice_state(&g_meld, i) != 0) cp = &g_meld.voices[i].c[0];
  }
  CHECK(cp != NULL && cp->mod_wheel.cur == 1.0f);
  CHECK(opr_peak(l, 160) < 0.1f);
  CHECK(opr_peak(l + 2400, 2400) > 0.34f);
  /* pressure takes 20 ms (60 ticks): a quarter of the way after 15 */
  le_meld_expression(&g_meld, LE_SYNTH_PRESSURE, 1.0f);
  le_meld_render(&g_meld, l, r, 240);
  CHECK(cp->pressure.cur > 0.2f && cp->pressure.cur < 0.3f);
}

/* A linear attack is halfway at half its time; a Trigger-mode envelope
 * ends with the key held. */
static void test_meld_envelopes(void) {
  printf("test_meld_envelopes\n");
  enum { N = 48000 };
  static float l[N], r[N];
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_ATTACK, 0.5f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  const float half = opr_peak(l + 11800, 400) / 0.3536f;
  CHECK(half > 0.47f && half < 0.53f);
  CHECK(opr_peak(l + 26000, 2000) > 0.35f);
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_LOOP, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_DECAY, 0.05f);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_SUSTAIN, 0.5f);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_RELEASE, 0.05f);
  meld_eng(&g_meld, 1, LE_MELD_E_AMP_LOOP, 1.0f);
  meld_eng(&g_meld, 1, LE_MELD_E_AMP_DECAY, 0.05f);
  meld_eng(&g_meld, 1, LE_MELD_E_AMP_RELEASE, 0.05f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 24000);
  /* Trigger plays through without the key, but the held key keeps the
   * voice; released, it ends at once (its envelopes are idle) */
  CHECK(le_meld_active(&g_meld) == 1);
  CHECK(opr_peak(l + 12000, 12000) < 1e-6f);
  le_meld_note_off(&g_meld, 1);
  le_meld_render(&g_meld, l, r, 960);
  CHECK(le_meld_active(&g_meld) == 0);
}

/* The Amp Sustain gain is (knob^(1/2) x the matrix's product)^2 through
 * le_powf: at 0.081 it is 0.081 exactly, where sqrtf and p * p give one
 * unit in the last place more (0x1.4bc6aap-4); at 0.555, where the root
 * differs too, 0x1.1c28f4p-1 (sqrtf and p * p: 0x1.1c28f8p-1). */
static void test_meld_amp_sustain_powers(void) {
  printf("test_meld_amp_sustain_powers\n");
  static const float knob[2] = {0x1.4bc6a8p-4f, 0x1.1c28f6p-1f};
  static const float gain[2] = {0x1.4bc6a8p-4f, 0x1.1c28f4p-1f};
  static float l[480], r[480];
  for (int32_t k = 0; k < 2; ++k) {
    meld_reference(&g_meld);
    meld_eng(&g_meld, 0, LE_MELD_E_AMP_SUSTAIN, knob[k]);
    CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
    le_meld_render(&g_meld, l, r, 480);
    int32_t found = 0;
    for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
      if (le_meld_voice_state(&g_meld, i) == 0) continue;
      found++;
      CHECK(g_meld.voices[i].c[0].e[0].amp_sustain == gain[k]);
    }
    CHECK(found == 1);
  }
}

/* Unison copies sum coherently at 1 / sqrt(N); Spread fans them by the
 * matrix. */
static void test_meld_unison(void) {
  printf("test_meld_unison\n");
  enum { N = 9600 };
  static float l[N], r[N];
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_UNISON, 2.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  CHECK(le_meld_active(&g_meld) == 3);
  le_meld_render(&g_meld, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.3536f * sqrtf(3.0f)) < 0.01f);
  /* two copies panned hard apart by Spread */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_UNISON, 1.0f);
  meld_set(&g_meld, LE_MELD_SPREAD, 1.0f);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 23, 18), 0.5f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - 0.3536f) < 0.01f);
  CHECK(fabsf(opr_peak(r + N / 2, N / 2) - 0.3536f) < 0.01f);
  CHECK(le_meld_fade_oldest(&g_meld, 0) == 2);
}

/* Poly counts, stealing, mono legato and the voice end. */
static void test_meld_voices(void) {
  printf("test_meld_voices\n");
  enum { N = 4800 };
  static float l[N], r[N];
  /* Poly at 2 voices: a third note steals the oldest and waits for its
   * 1 ms fade */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_POLY_VOICES, 0.0f);
  for (uint32_t o = 1; o <= 3; ++o) CHECK(le_meld_note_on(&g_meld, o, 60 + (int)o, 100, 0) == 0);
  CHECK(le_meld_active(&g_meld) == 1);
  CHECK(le_meld_fading(&g_meld) == 1);
  CHECK(g_meld.stolen == 1);
  le_meld_render(&g_meld, l, r, 100);
  CHECK(le_meld_active(&g_meld) == 2 && le_meld_fading(&g_meld) == 0);
  /* Mono legato: one voice moves from key to key and back */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MONO_POLY, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_RELEASE, 0.01f);
  meld_eng(&g_meld, 1, LE_MELD_E_AMP_RELEASE, 0.01f);
  CHECK(le_meld_note_on(&g_meld, 1, 48, 100, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 2, 60, 100, 0) == 0);
  CHECK(le_meld_active(&g_meld) == 1 && le_meld_fading(&g_meld) == 0);
  le_meld_note_off(&g_meld, 2);
  CHECK(le_meld_active(&g_meld) == 1);
  le_meld_render(&g_meld, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, opr_note_hz(48)) > 0.3);
  /* a released voice ends after its release and 10 ms of silence */
  le_meld_note_off(&g_meld, 1);
  le_meld_render(&g_meld, l, r, N);
  le_meld_render(&g_meld, l, r, N);
  CHECK(le_meld_active(&g_meld) == 0);
  /* a note released before engine B's delay still ends */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 1, LE_MELD_E_ON, 1.0f);
  meld_set(&g_meld, LE_MELD_ENGINE_B_DELAY, 0.05f);
  for (int32_t e = 0; e < 2; ++e) meld_eng(&g_meld, e, LE_MELD_E_AMP_RELEASE, 0.01f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 100, 0) == 0);
  le_meld_render(&g_meld, l, r, 480);
  le_meld_note_off(&g_meld, 1);
  for (int k = 0; k < 4; ++k) le_meld_render(&g_meld, l, r, N);
  CHECK(le_meld_active(&g_meld) == 0);
  /* a Poly patch the voice budget squeezes to one note steals, not legato */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_UNISON, 2.0f);
  le_meld_set_voice_limit(&g_meld, 3);
  CHECK(le_meld_note_on(&g_meld, 1, 48, 100, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 2, 60, 100, 0) == 0);
  CHECK(g_meld.stolen == 1 && le_meld_fading(&g_meld) == 3);
  le_meld_render(&g_meld, l, r, 100);
  CHECK(le_meld_active(&g_meld) == 3 && le_meld_fading(&g_meld) == 0);
  /* a chord's notes start at their own pitch, without glide */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_GLIDE_TIME, 0.2f);
  CHECK(le_meld_note_on(&g_meld, 7, 60, 100, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 7, 64, 100, 1) == 0);
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (le_meld_voice_state(&g_meld, i) == 1) CHECK(g_meld.voices[i].c[0].e[0].glide_left == 0);
  }
  /* sustain holds a released note; Cut fades everything */
  meld_reference(&g_meld);
  CHECK(le_meld_sustain(&g_meld, 9, 1) == 0);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 100, 0) == 0);
  le_meld_note_off(&g_meld, 1);
  CHECK(le_meld_voice_state(&g_meld, 0) == 3);
  CHECK(le_meld_held(&g_meld, 1) == 0);
  le_meld_cut(&g_meld);
  le_meld_render(&g_meld, l, r, N);
  CHECK(le_meld_active(&g_meld) == 0 && le_meld_fading(&g_meld) == 0);
}

/* Parameters republished during a note leave the LFOs the matrix moves
 * as they are: velocity into LFO 1's rate holds it above the knob's 1 Hz
 * through the republish, and a Tempo LFO 2 that does not retrigger keeps
 * its phase. */
static void test_meld_republish_keeps_lfo_mods(void) {
  printf("test_meld_republish_keeps_lfo_mods\n");
  enum { N = 4800 };
  static float l[N], r[N];
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_RATE, 1.0f);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 8, 10), 0.2f);   /* velocity into LFO 1 Rate */
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_SYNC, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_RETRIGGER, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_SYNCED_RATE, 15.0f);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 13, 10), 0.01f); /* velocity into LFO 2 Rate */
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  const le_meld_engine* en = &g_meld.voices[0].c[0].e[0];
  const float hz1 = en->lfo1.hz, acc2 = en->lfo2.acc;
  CHECK(hz1 > 2.0f);
  le_meld_set_values(&g_meld, g_meld.values);
  CHECK(en->lfo1.hz == hz1);
  CHECK(en->lfo2.acc == acc2);
}

/* Noise Loop's fill belongs to the device's rate: a second device built
 * at another rate leaves the first's notes as they were. */
static void test_meld_noise_loop_per_rate(void) {
  printf("test_meld_noise_loop_per_rate\n");
  enum { N = 4800 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static le_meld other;
  for (int run = 0; run < 2; ++run) {
    meld_reference(&g_meld);
    meld_eng(&g_meld, 0, LE_MELD_E_OSC_TYPE, (float)LE_MELD_OSC_NOISE_LOOP);
    if (run == 1) CHECK(le_meld_init(&other, 44100) == 0);
    CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
    le_meld_render(&g_meld, run == 0 ? ref_l : l, run == 0 ? ref_r : r, N);
  }
  CHECK(opr_peak(ref_l, N) > 0.01f);
  CHECK(memcmp(ref_l, l, sizeof(l)) == 0 && memcmp(ref_r, r, sizeof(r)) == 0);
}

/* A tempo change reaches a held note's Tempo LFOs at once: 1/8 at 120 BPM
 * is 4 Hz, at 90 BPM 3 Hz. LFO 1 does not retrigger, so its phase locks
 * to the beat clock, which keeps its position across the change. */
static void test_meld_tempo_change(void) {
  printf("test_meld_tempo_change\n");
  enum { N = 4800 };
  static float l[N], r[N];
  meld_reference(&g_meld);
  le_meld_set_tempo(&g_meld, 120.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_SYNC, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_RETRIGGER, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_SYNCED_RATE, 15.0f); /* 1/8 */
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_SYNC, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_SYNCED_RATE, 15.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N); /* 0.1 s: 0.2 beats */
  const le_meld_engine* en = &g_meld.voices[0].c[0].e[0];
  CHECK(en->lfo1.hz == 4.0f && en->lfo2.hz == 4.0f);
  le_meld_set_tempo(&g_meld, 90.0f);
  CHECK(en->lfo1.hz == 3.0f && en->lfo2.hz == 3.0f);
  /* 0.2 beats into a half-beat cycle */
  CHECK(fabsf(en->lfo1.acc - 0.4f) < 1e-6f);
  le_meld_render(&g_meld, l, r, N); /* 0.1 s more at 90 BPM: 0.35 beats */
  le_meld_set_tempo(&g_meld, 60.0f);
  CHECK(fabs(g_meld.beat_at - 0.35) < 1e-9);
  CHECK(en->lfo1.hz == 2.0f && fabsf(en->lfo1.acc - 0.7f) < 1e-6f);
}

/* A 17th key held from its own origin: the oldest ends as its note-off
 * would, so once every key is released nothing is left held, in Mono and
 * Poly, and the glide tracker is empty again. */
static void test_meld_seventeen_keys(void) {
  printf("test_meld_seventeen_keys\n");
  enum { N = 4800 };
  static float l[N], r[N];
  for (int mono = 1; mono >= 0; --mono) {
    meld_reference(&g_meld);
    meld_set(&g_meld, LE_MELD_MONO_POLY, mono ? 0.0f : 1.0f);
    for (int32_t e = 0; e < 2; ++e) meld_eng(&g_meld, e, LE_MELD_E_AMP_RELEASE, 0.01f);
    for (uint32_t o = 1; o <= LE_MELD_HELD_MAX + 1; ++o) {
      CHECK(le_meld_note_on(&g_meld, o, 40 + (int32_t)o, 100, 0) == 0);
      le_meld_render(&g_meld, l, r, 64);
    }
    for (uint32_t o = 1; o <= LE_MELD_HELD_MAX + 1; ++o) le_meld_note_off(&g_meld, o);
    for (int k = 0; k < 4; ++k) le_meld_render(&g_meld, l, r, N);
    CHECK(le_meld_active(&g_meld) == 0 && le_meld_fading(&g_meld) == 0);
    CHECK(g_meld.glide_n == 0 && g_meld.stack_n == 0 && g_meld.on_n == 0);
  }
}

/* A note right after a cut starts while the cut voices fade: in Mono
 * without legato, and in Poly at its lowest count with more notes than
 * voices (the third steals the first new one and waits for its fade). */
static void test_meld_note_after_cut(void) {
  printf("test_meld_note_after_cut\n");
  enum { N = 4800 };
  static float l[N], r[N];
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MONO_POLY, 0.0f);
  meld_set(&g_meld, LE_MELD_MONO_LEGATO, 0.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 48, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 64);
  le_meld_cut(&g_meld);
  CHECK(le_meld_note_on(&g_meld, 2, 64, 127, 0) == 0);
  CHECK(le_meld_active(&g_meld) == 1);
  le_meld_render(&g_meld, l, r, N);
  CHECK(fabs(opr_component(l + N / 2, N / 2, opr_note_hz(64)) - 0.3536) < 0.01);
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_POLY_VOICES, 0.0f);
  for (uint32_t o = 1; o <= 2; ++o) CHECK(le_meld_note_on(&g_meld, o, 48 + (int)o, 100, 0) == 0);
  le_meld_render(&g_meld, l, r, 64);
  le_meld_cut(&g_meld);
  for (uint32_t o = 3; o <= 5; ++o) CHECK(le_meld_note_on(&g_meld, o, 60 + (int)o, 100, 0) == 0);
  CHECK(le_meld_active(&g_meld) == 1);
  le_meld_render(&g_meld, l, r, 100);
  CHECK(le_meld_active(&g_meld) == 2 && le_meld_fading(&g_meld) == 0);
  int held = 0;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    const int32_t note = g_meld.voices[i].note;
    if (le_meld_voice_state(&g_meld, i) == 1) held += note == 64 || note == 65;
  }
  CHECK(held == 2);
}

/* Noise Loop's buffers hold a tenth of a second at every engine rate, so
 * a 24.5 Hz note's loop is a full cycle of half its pitch at 88.2 and 96
 * kHz as at 48 kHz. */
static void test_meld_noise_loop_high_rates(void) {
  printf("test_meld_noise_loop_high_rates\n");
  enum { N = 512 };
  static float l[N], r[N];
  static const int32_t rates[] = {44100, 48000, 88200, 96000};
  for (size_t i = 0; i < sizeof(rates) / sizeof(rates[0]); ++i) {
    CHECK(le_meld_init(&g_meld, rates[i]) == 0);
    le_meld_set_voice_limit(&g_meld, LE_MELD_VOICE_SLOTS * LE_MELD_COPIES);
    CHECK(g_meld.nl_fill.n == rates[i] / 10);
    meld_eng(&g_meld, 0, LE_MELD_E_OSC_TYPE, (float)LE_MELD_OSC_NOISE_LOOP);
    CHECK(le_meld_note_on(&g_meld, 1, 19, 127, 0) == 0);
    le_meld_render(&g_meld, l, r, N);
    const le_meld_nloop* nl = &g_meld.voices[0].c[0].e[0].osc.nloop;
    CHECK(nl->n == rates[i] / 10);
    CHECK(nl->hz > 24.0f && nl->hz < 25.0f);
    CHECK(nl->L == nl->rate / (nl->hz * 0.5f));
  }
}

/* A mod wheel value reaches only the copies the slot's last note
 * started, as in Live: a fresh slot's last note had one copy, so a Unison
 * 2 note after the wheel moved to 1 starts its copies at 1, 0 and 0. */
static void test_meld_controller_reaches_started_copies(void) {
  printf("test_meld_controller_reaches_started_copies\n");
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_UNISON, 2.0f);
  le_meld_expression(&g_meld, LE_SYNTH_MOD, 1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  const le_meld_voice* v = &g_meld.voices[0];
  CHECK(v->copies == LE_MELD_COPIES);
  CHECK(v->c[0].mod_wheel.cur == 1.0f);
  CHECK(v->c[1].mod_wheel.cur == 0.0f);
  CHECK(v->c[2].mod_wheel.cur == 0.0f);
}

/* Two sources hold the same key: each plays its own voice, and one
 * source's note-off, or a release of everything from that source, leaves
 * the other's held. Origins here are a source in the high byte and the
 * key in the low one. */
static void test_meld_note_off_by_origin(void) {
  printf("test_meld_note_off_by_origin\n");
  enum { N = 64 };
  static float l[N], r[N];
  for (int how = 0; how < 2; ++how) {
    meld_reference(&g_meld);
    CHECK(le_meld_note_on(&g_meld, 0x100 | 60, 60, 100, 0) == 0);
    CHECK(le_meld_note_on(&g_meld, 0x200 | 60, 60, 100, 0) == 0);
    CHECK(le_meld_active(&g_meld) == 2);
    le_meld_render(&g_meld, l, r, N);
    if (how == 0) {
      le_meld_note_off(&g_meld, 0x100 | 60);
    } else {
      le_meld_release_matching(&g_meld, 0xff00u, 0x100u);
    }
    int held = 0, released = 0;
    for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
      const int32_t st = le_meld_voice_state(&g_meld, i);
      if (st == 1) {
        held++;
        CHECK(g_meld.voices[i].origin == (0x200u | 60u));
      }
      released += st == 2;
    }
    CHECK(held == 1 && released == 1);
    CHECK(le_meld_held(&g_meld, 0x200 | 60) == 1);
  }
  /* Mono: the other source's key stays the one to return to */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MONO_POLY, 0.0f);
  meld_set(&g_meld, LE_MELD_MONO_LEGATO, 1.0f);
  CHECK(le_meld_note_on(&g_meld, 0x100 | 60, 60, 100, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 0x200 | 60, 60, 100, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 0x200 | 64, 64, 100, 0) == 0);
  le_meld_note_off(&g_meld, 0x100 | 60);
  le_meld_note_off(&g_meld, 0x200 | 64);
  CHECK(g_meld.current >= 0);
  if (g_meld.current < 0) return;
  const le_meld_voice* v = &g_meld.voices[g_meld.current];
  CHECK(v->note == 60 && v->origin == (0x200u | 60u));
  CHECK(le_meld_voice_state(&g_meld, g_meld.current) == 1);
}

/* Rendering in any block size gives the same samples; Engine B waits out
 * its delay. */
static void test_meld_block_size_and_delay(void) {
  printf("test_meld_block_size_and_delay\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static const int32_t blocks[] = {1, 7, 64, 333};
  for (int b = -1; b < 4; ++b) {
    meld_reference(&g_meld);
    meld_eng(&g_meld, 0, LE_MELD_E_OSC_TYPE, 13.0f); /* Simple FM */
    meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, 0.6f);
    meld_eng(&g_meld, 0, LE_MELD_E_FILTER_ON, 1.0f);
    meld_eng(&g_meld, 0, LE_MELD_E_FILTER_FREQ, 800.0f);
    meld_eng(&g_meld, 1, LE_MELD_E_ON, 1.0f);
    meld_set(&g_meld, LE_MELD_ENGINE_B_DELAY, 0.05f);
    meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 5, 4), 0.2f); /* LFO 2 into the filter */
    CHECK(le_meld_note_on(&g_meld, 1, 57, 100, 0) == 0);
    if (b < 0) {
      le_meld_render(&g_meld, ref_l, ref_r, N);
      continue;
    }
    for (int32_t i = 0; i < N; i += blocks[b]) {
      const int32_t n = N - i < blocks[b] ? N - i : blocks[b];
      le_meld_render(&g_meld, l + i, r + i, n);
    }
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
  }
  /* engine B alone: silent until its 50 ms (2400 samples, a multiple of 16) */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_ON, 0.0f);
  meld_eng(&g_meld, 1, LE_MELD_E_ON, 1.0f);
  meld_eng(&g_meld, 1, LE_MELD_E_AMP_ATTACK, 0.0f);
  meld_set(&g_meld, LE_MELD_ENGINE_B_DELAY, 0.05f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  CHECK(opr_peak(l, 2400) == 0.0f);
  CHECK(opr_peak(l + 2416, 400) > 0.3f);
}

/* ---- the engine: a slot playing Meld ---- */

static void test_engine_meld_slot_matches_offline(void) {
  printf("test_engine_meld_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float values[LE_MELD_PARAMS];
  for (int p = 0; p < LE_MELD_PARAMS; ++p) values[p] = le_meld_default(p);
  values[LE_MELD_UNISON] = 1.0f;
  values[LE_MELD_SPREAD] = 1.0f;
  values[LE_MELD_MOD_AMOUNT(0, 23, 18)] = 0.3f;
  values[LE_MELD_ENGINE(0, LE_MELD_E_OSC_TYPE)] = 8.0f; /* Swarm Saw */
  meld_init_ref(&g_meld);
  le_meld_set_values(&g_meld, values);
  le_meld_set_voice_limit(&g_meld, 32); /* the engine's default limit */
  CHECK(le_meld_note_on(&g_meld, ins_origin(1), 57, 100, 0) == 0);
  le_meld_render(&g_meld, ref_l, ref_r, N);
  static const int32_t blocks[] = {64, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_MELD, values) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_MELD);
    CHECK(snap.instrument_voices[0] == 2);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

/* A voice limit below a note's unison copies: the note starts as many
 * copies as the limit allows and keeps sounding. */
static void test_engine_meld_limit_below_unison(void) {
  printf("test_engine_meld_limit_below_unison\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static float values[LE_MELD_PARAMS];
  for (int p = 0; p < LE_MELD_PARAMS; ++p) values[p] = le_meld_default(p);
  values[LE_MELD_UNISON] = 2.0f; /* three copies */
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_voice_limit(e, 2) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_MELD, values) == LE_OK);
  drift_run(e, 64, 64, 0, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  CHECK(le_meld_active(eng_meld(e, 0)) == 2 && le_meld_fading(eng_meld(e, 0)) == 0);
  CHECK(opr_peak(l + N / 2, N / 2) > 0.05f);
  le_engine_destroy(e);
}

static void test_engine_meld_params_and_switching(void) {
  printf("test_engine_meld_params_and_switching\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_MELD, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 1, 60, 100) == LE_OK);
  drift_run(e, 256, 64, 1, NULL, NULL);
  CHECK(le_meld_active(eng_meld(e, 1)) == 1);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_MELD_ENGINE(0, LE_MELD_E_OSC_TYPE), 99.0f) ==
        LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_meld(e, 1)->values[LE_MELD_ENGINE(0, LE_MELD_E_OSC_TYPE)] == 24.0f);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_MELD_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_MELD_VOLUME, NAN) == LE_ERR_INVALID);
  /* a matrix amount reaches the device's routes */
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_MELD_MOD_AMOUNT(1, 24, 10), 0.5f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_meld(e, 1)->route_n[1] == 1);
  /* Operator ends Meld */
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_OPERATOR, NULL) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[1] == LE_INST_DEVICE_OPERATOR);
  CHECK(le_meld_active(eng_meld(e, 1)) == 0 && le_meld_fading(eng_meld(e, 1)) == 0);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_OPERATOR_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_MELD, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_OPERATOR_PARAMS, 0.0f) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

static void test_engine_meld_midi(void) {
  printf("test_engine_meld_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_MELD, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 2, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_meld_active(eng_meld(e, 2)) == 1);
  ins_send(&cap, 0xB0, 64, 127);
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_meld_voice_state(eng_meld(e, 2), 0) == 3); /* sustained */
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_meld_voice_state(eng_meld(e, 2), 0) == 2 || le_meld_voice_state(eng_meld(e, 2), 0) == 0);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 4800, 64, 2, NULL, NULL);
  CHECK(le_meld_active(eng_meld(e, 2)) == 0 && le_meld_fading(eng_meld(e, 2)) == 0);
  le_engine_destroy(e);
}

/* What the strict fit settled (SEG-109): linked envelopes carry engine A's
 * modulated times to B, the Note source reaches Tone in octaves from C3,
 * and the Quantizer is symmetric about 0. */
static void test_meld_fits(void) {
  printf("test_meld_fits\n");
  enum { N = 48000 };
  static float l[N], r[N];
  /* engine B alone sounding, its release linked to A's, which velocity
   * stretches from 0.05 s to about 0.3 s: B still sounds 0.1 s after the
   * note ends */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_ON, 0.0f);
  meld_eng(&g_meld, 1, LE_MELD_E_ON, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_RELEASE, 0.05f);
  meld_eng(&g_meld, 1, LE_MELD_E_AMP_RELEASE, 0.05f);
  meld_set(&g_meld, LE_MELD_LINK_ENVELOPES, 1.0f);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 16, 10), 0.109375f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 9600);
  const float held = opr_peak(l + 4800, 4800);
  le_meld_note_off(&g_meld, 1);
  le_meld_render(&g_meld, l, r, 9600);
  CHECK(opr_peak(l + 4800, 480) > 0.2f * held);
  /* Note into Tone at 0.5 plays C1 as Tone -1 does */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, 0.67f);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 22, 11), 0.5f);
  CHECK(le_meld_note_on(&g_meld, 1, 24, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 9600);
  const float by_note = opr_peak(l + 4800, 4800);
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, 0.67f);
  meld_eng(&g_meld, 0, LE_MELD_E_TONE, -1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 24, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 9600);
  CHECK(fabsf(by_note - opr_peak(l + 4800, 4800)) < 1e-4f);
  /* LFO 1 through the Quantizer at 0.8 into Pan at 0.5: the steps include
   * both ends, so each channel falls silent once a cycle */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX1_TYPE, 7.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX1_MACRO, 0.8f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX2_TYPE, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_RATE, 2.0f);
  meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 23, 3), 0.5f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  float lmin = 1.0f, rmin = 1.0f;
  for (int32_t i = 0; i + 480 <= N; i += 480) {
    lmin = fminf(lmin, opr_peak(l + i, 480));
    rmin = fminf(rmin, opr_peak(r + i, 480));
  }
  CHECK(lmin < 0.01f && rmin < 0.01f);
  /* Mono without legato, three keys at once: the second steals the first
   * and starts after its 1 ms fade, the third finds nothing to steal and
   * is dropped */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MONO_POLY, 0.0f);
  meld_set(&g_meld, LE_MELD_MONO_LEGATO, 0.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 2, 64, 127, 0) == 0);
  CHECK(le_meld_note_on(&g_meld, 3, 67, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 4800);
  int sounding = 0, note = -1;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (le_meld_voice_state(&g_meld, i) != 0) sounding++, note = g_meld.voices[i].note;
  }
  CHECK(sounding == 1 && note == 64);
  CHECK(fabs(opr_component(l + 2400, 2400, opr_note_hz(64)) - 0.3536) < 0.01);
  /* LFO 1's Pulsate draws the same pulses on every retriggered note */
  {
    static float a[4800], b[4800];
    meld_reference(&g_meld);
    meld_eng(&g_meld, 0, LE_MELD_E_LFO1_TYPE, 5.0f);
    meld_eng(&g_meld, 0, LE_MELD_E_LFO1_MACRO1, 0.34f);
    meld_eng(&g_meld, 0, LE_MELD_E_LFO1_MACRO2, 1.0f);
    meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX1_TYPE, 0.0f);
    meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX2_TYPE, 0.0f);
    meld_eng(&g_meld, 0, LE_MELD_E_LFO1_RATE, 20.0f);
    meld_set(&g_meld, LE_MELD_MOD_AMOUNT(0, 1, 2), 0.02f);
    CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
    le_meld_render(&g_meld, a, r, 4800);
    le_meld_note_off(&g_meld, 1);
    le_meld_render(&g_meld, l, r, 24000);
    CHECK(le_meld_note_on(&g_meld, 2, 60, 127, 0) == 0);
    le_meld_render(&g_meld, b, r, 4800);
    float diff = 0.0f;
    for (int32_t i = 0; i < 4800; ++i) diff = fmaxf(diff, fabsf(a[i] - b[i]));
    /* the tone filter's state carries a trace of the first note (0.007);
     * a different pulse sequence would detune the second by up to two
     * semitones */
    CHECK(diff < 0.02f);
  }
}

/* The values measured from Live's renders: LFO 1's Pulsate heights, LFO
 * 2's S&H steps, Wander's targets, Fold FM's intervals. */
static void test_meld_measured(void) {
  printf("test_meld_measured\n");
  enum { N = 24000 };
  static float l[N], r[N];
  /* Pulsate at 4 Hz, every chance taken, pulses a fifth of a cycle: the
   * first quarter's pulse +0.974, the second's -0.462 (pul-c100, which
   * nulls against Live's render with Live's generator and seed) */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_TYPE, 5.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_MACRO1, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_MACRO2, 0.252f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX1_TYPE, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX2_TYPE, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_RATE, 4.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_WAVE, 5.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_RATE, 8.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_RETRIGGER, 1.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_voice* v = NULL;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (le_meld_voice_state(&g_meld, i) != 0) v = &g_meld.voices[i];
  }
  CHECK(v != NULL);
  const le_meld_engine* en = &v->c[0].e[0];
  le_meld_render(&g_meld, l, r, 1440); /* 30 ms */
  CHECK(fabsf(en->lfo1.gen - 0.974f) < 1e-3f);
  CHECK(fabsf(en->lfo2.held - 0.152f) < 1e-3f); /* S&H's first step (sh-8hz) */
  le_meld_render(&g_meld, l, r, 3000); /* 92.5 ms */
  CHECK(fabsf(en->lfo1.gen + 0.462f) < 1e-3f);
  le_meld_render(&g_meld, l, r, 4800); /* 192.5 ms: S&H's second step */
  CHECK(fabsf(en->lfo2.held + 0.600f) < 1e-3f);
  /* Wander as plain random steps (Morph 0.5, Step 1): the first cycle
   * holds -0.998, the second +0.974 (wander-step) */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_TYPE, 2.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_MACRO1, 0.5f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_MACRO2, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX1_TYPE, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_FX2_TYPE, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO1_RATE, 4.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (le_meld_voice_state(&g_meld, i) != 0) v = &g_meld.voices[i];
  }
  en = &v->c[0].e[0];
  le_meld_render(&g_meld, l, r, 6000);
  CHECK(fabsf(en->lfo1.gen + 0.998f) < 1e-3f);
  le_meld_render(&g_meld, l, r, 12000);
  CHECK(fabsf(en->lfo1.gen - 0.974f) < 1e-3f);
  /* a free LFO 2 (no retrigger) at 2 Hz runs on through the silence
   * between notes: a note 1.25 s after the first starts it at phase 0.5
   * (free2-poly) */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_WAVE, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_RATE, 2.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_LFO2_RETRIGGER, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_AMP_RELEASE, 0.05f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 24000);
  le_meld_note_off(&g_meld, 1);
  le_meld_render(&g_meld, l, r, 24000);
  le_meld_render(&g_meld, l, r, 12000); /* 1.25 s */
  CHECK(le_meld_note_on(&g_meld, 2, 60, 127, 0) == 0);
  v = NULL;
  for (int32_t i = 0; i < LE_MELD_VOICE_SLOTS; ++i) {
    if (le_meld_voice_state(&g_meld, i) != 0) v = &g_meld.voices[i];
  }
  CHECK(v != NULL);
  CHECK(fabs(v->c[0].e[0].lfo2.acc - 0.5) < 1e-3);
  /* Fold FM at Macro 1 squared = 3/7, on 7 semitones alone: a line at G4
   * (1.498 f0), none at 1.26 f0 where the neighbouring 4 semitones would
   * sit */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_TYPE, (float)LE_MELD_OSC_FOLD_FM);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, sqrtf(3.0f / 7.0f));
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO2, 0.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  const double f0 = opr_note_hz(60);
  const double fund = opr_component(l + N / 2, N / 2, f0);
  CHECK(opr_component(l + N / 2, N / 2, f0 * 1.4983071) > 0.003 * fund);
  CHECK(opr_component(l + N / 2, N / 2, f0 * 1.2599210) < 0.0003 * fund);
  /* a voice ends on its own sample whatever the block size: the quiet
   * count runs from the release's last step and the oscillators stop with
   * the voice (nloop-55-notes) */
  int32_t ends[2];
  for (int run = 0; run < 2; ++run) {
    meld_reference(&g_meld);
    /* engine B, off, still has its Amp envelope to finish */
    for (int32_t e = 0; e < 2; ++e) meld_eng(&g_meld, e, LE_MELD_E_AMP_RELEASE, 0.05f);
    CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
    le_meld_render(&g_meld, l, r, 4800);
    le_meld_note_off(&g_meld, 1);
    const le_meld_voice* w = &g_meld.voices[0];
    for (int32_t k = 0; k < N && le_meld_voice_state(&g_meld, 0) != 0; k += run == 0 ? 1 : 7) {
      le_meld_render(&g_meld, l, r, run == 0 ? 1 : 7);
    }
    CHECK(le_meld_voice_state(&g_meld, 0) == 0);
    ends[run] = w->since;
  }
  CHECK(ends[0] == ends[1]);
  CHECK(ends[0] > 4800 + 2400 + 470 && ends[0] < 4800 + 2400 + 1200);
  /* a legato restart of a ringing voice lets the oscillator run on, Reset
   * on (The Rhythm's Noise Loop, Plate Kick's FM) */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_MONO_POLY, 0.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 60, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 1000);
  le_meld_note_off(&g_meld, 1);
  le_meld_render(&g_meld, l, r, 100);
  const double ph = g_meld.voices[0].c[0].e[0].osc.s.basic.ph;
  CHECK(ph > 0.01);
  CHECK(le_meld_note_on(&g_meld, 2, 67, 127, 0) == 0);
  CHECK(le_meld_voice_state(&g_meld, 0) == 1);
  CHECK(g_meld.voices[0].c[0].e[0].osc.s.basic.ph == ph);
  /* Sub at A6: its f/2 sine rescaled to unit length every 16 samples
   * steps in amplitude, a line at |3 x 880 - 3000| = 360 Hz about 40 dB
   * under the 880 Hz sine (the Sub's model; the sub-m*-n93 renders) */
  meld_reference(&g_meld);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_TYPE, (float)LE_MELD_OSC_SUB);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, 0.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO2, 0.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 93, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, 9600);
  {
    const double main = opr_component(l + 4800, 4800, 880.0);
    const double line = opr_component(l + 4800, 4800, 360.0);
    CHECK(main > 0.3);
    CHECK(line > main * 0.005 && line < main * 0.02);
  }
  /* the limiter hears a peak envelope: a saw 12 dB up, its peak held near
   * Live's 0.712 (lim-u1; the sample's own level lets 1.04 through) */
  meld_reference(&g_meld);
  meld_set(&g_meld, LE_MELD_LIMITER, 1.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_OSC_MACRO1, 2.0f / 3.0f);
  meld_eng(&g_meld, 0, LE_MELD_E_VOLUME, 12.0f);
  CHECK(le_meld_note_on(&g_meld, 1, 48, 127, 0) == 0);
  le_meld_render(&g_meld, l, r, N);
  {
    const float pk = opr_peak(l + N / 2, N / 2);
    CHECK(pk > 0.68f && pk < 0.74f);
  }
  /* engine B's first tick takes its own attack, before the matrix moves
   * it: 4.6e-5 s with Note into the attack is at full level within a
   * millisecond (aat-note-b-n81), while the same route on A lengthens it */
  for (int32_t e = 0; e < 2; ++e) {
    meld_reference(&g_meld);
    meld_eng(&g_meld, 0, LE_MELD_E_ON, e == 0 ? 1.0f : 0.0f);
    meld_eng(&g_meld, 1, LE_MELD_E_ON, e == 1 ? 1.0f : 0.0f);
    meld_eng(&g_meld, e, LE_MELD_E_AMP_ATTACK, 4.6e-5f);
    meld_set(&g_meld, LE_MELD_MOD_AMOUNT(e, 14, 11), 0.28f);
    CHECK(le_meld_note_on(&g_meld, 1, 81, 127, 0) == 0);
    le_meld_render(&g_meld, l, r, 96);
    const float pk = opr_peak(l + 48, 48);
    if (e == 1) CHECK(pk > 0.3f);
    else CHECK(pk < 0.01f);
  }
}

/* FNV-1a over the bits of `n` samples. */
static uint32_t meld_hash(const float* x, int32_t n) {
  uint32_t h = 2166136261u;
  for (int32_t i = 0; i < n; ++i) {
    uint32_t u;
    memcpy(&u, &x[i], sizeof(u));
    h = (h ^ u) * 16777619u;
  }
  return h;
}

/* Meld's arithmetic fuses a multiply-add only where its code says fmaf, in
 * every build, these tests' too: the Sub oscillator, its pitch and Macro 1
 * moving every control tick, gives the same bits as the build its renders
 * are checked with. It calls no library function but fmaf, floorf and
 * roundf, so the bits do not depend on the C library, and the settings
 * here are exact, so this file's own arithmetic cannot change them. */
static void test_meld_no_contraction(void) {
  printf("test_meld_no_contraction\n");
  enum { N = 4800 };
  static float loops[3][LE_MELD_LOOP_MAX];
  static le_meld_nl_fill fill;
  static le_meld_osc o;
  static float y[N];
  le_meld_nl_fill_build(&fill, 48000.0f);
  le_meld_osc_init(&o, 48000.0f, 1u, loops, &fill);
  le_meld_osc_set_type(&o, LE_MELD_OSC_SUB);
  le_meld_osc_set(&o, 440.0f, 69.0f, 1.0f, 0.3f, 0.6f);
  le_meld_osc_snap(&o);
  le_meld_osc_reset(&o, 0.0f);
  for (int32_t i = 0; i < N; ++i) {
    if (i % LE_MELD_TICK == 0) {
      const float k = (float)(i / LE_MELD_TICK);
      le_meld_osc_set(&o, 440.0f + k * 0.5f, 69.0f, 1.0f, 0.3f + k * 0.0009765625f, 0.6f);
    }
    y[i] = le_meld_osc_tick(&o);
  }
  CHECK(meld_hash(y, N) == 0x3e81a18bu);
}

#if !LE_RT_ALLOC_USES_HEAP
/* Resident pages of [p, p + bytes) and the pages it spans, by mincore. */
static size_t meld_resident(const void* p, size_t bytes, size_t* pages) {
  const size_t page = (size_t)sysconf(_SC_PAGESIZE);
  const uintptr_t lo = (uintptr_t)p & ~(uintptr_t)(page - 1);
  const uintptr_t hi = ((uintptr_t)p + bytes + page - 1) & ~(uintptr_t)(page - 1);
  *pages = (hi - lo) / page;
  unsigned char* vec = (unsigned char*)malloc(*pages);
  if (vec == NULL) return (size_t)-1;
  size_t resident = 0;
  if (mincore((void*)lo, hi - lo, (void*)vec) == 0) {
    for (size_t i = 0; i < *pages; ++i) resident += vec[i] & 1u;
  } else {
    resident = (size_t)-1;
  }
  free(vec);
  return resident;
}

/* The engine prefaults each Meld slot but its Noise Loop buffers, which
 * fault in when an oscillator first plays Noise Loop: the rest is
 * resident, the buffers are not (but for the pages they share with their
 * neighbours, and the huge pages those may take where they are always on). */
static void test_engine_meld_loops_not_prefaulted(void) {
  printf("test_engine_meld_loops_not_prefaulted\n");
  size_t huge = 0;
#if defined(__linux__)
  FILE* f = fopen("/sys/kernel/mm/transparent_hugepage/enabled", "r");
  if (f != NULL) {
    char mode[128] = {0};
    if (fgets(mode, sizeof(mode), f) != NULL && strstr(mode, "[always]") != NULL) {
      huge = ((size_t)2 << 20) / (size_t)sysconf(_SC_PAGESIZE);
    }
    fclose(f);
  }
#endif
  le_engine* e = ins_engine(INS_SR);
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    size_t pages = 0;
    const size_t front = meld_resident(eng_meld(e, k), offsetof(le_meld, loops), &pages);
    CHECK(front == pages);
    const size_t loops = meld_resident(eng_meld(e, k)->loops, sizeof(eng_meld(e, k)->loops), &pages);
    CHECK(loops <= 2 + 2 * huge && loops < pages);
  }
  le_engine_destroy(e);
}
#endif

static int32_t gap_meld_on(void* d, uint32_t o, int32_t n, int32_t v, int c) {
  return le_meld_note_on(d, o, n, v, c);
}
static void gap_meld_off(void* d, uint32_t o) { le_meld_note_off(d, o); }
static void gap_meld_render(void* d, float* l, float* r, int32_t n) {
  le_meld_render(d, l, r, n);
}
static void* gap_meld_inst(le_engine* e) { return eng_meld(e, 1); }
static int32_t gap_meld_silent(const void* d) {
  return le_meld_active(d) == 0 && le_meld_fading(d) == 0;
}

/* Meld with engine A's LFO 2 free-running (no retrigger, not synced) into
 * its pitch. */
static void test_engine_meld_idle_slot_keeps_time(void) {
  printf("test_engine_meld_idle_slot_keeps_time\n");
  static float values[LE_MELD_PARAMS];
  for (int p = 0; p < LE_MELD_PARAMS; ++p) values[p] = le_meld_default(p);
  values[LE_MELD_ENGINE(0, LE_MELD_E_LFO2_RETRIGGER)] = 0.0f;
  values[LE_MELD_ENGINE(0, LE_MELD_E_LFO2_SYNC)] = 0.0f;
  values[LE_MELD_ENGINE(0, LE_MELD_E_LFO2_RATE)] = 0.7f;
  values[LE_MELD_MOD_AMOUNT(0, 1, 4)] = 0.5f; /* LFO 2 into the pitch */
  CHECK(le_meld_init(&g_meld, INS_SR) == 0);
  le_meld_set_values(&g_meld, values);
  le_meld_set_voice_limit(&g_meld, 32);
  const gap_device ref = {&g_meld, gap_meld_on, gap_meld_off, gap_meld_render};
  gap_check(LE_INST_DEVICE_MELD, values, ref, gap_meld_inst, gap_meld_silent);
}

static void run_meld_tests(void) {
  test_meld_no_contraction();
  test_meld_sine_level();
  test_meld_fits();
  test_meld_measured();
  test_meld_every_osc_and_filter();
  test_meld_matrix();
  test_meld_envelopes();
  test_meld_amp_sustain_powers();
  test_meld_unison();
  test_meld_voices();
  test_meld_seventeen_keys();
  test_meld_note_after_cut();
  test_meld_noise_loop_high_rates();
  test_meld_controller_reaches_started_copies();
  test_meld_note_off_by_origin();
  test_meld_tempo_change();
  test_meld_noise_loop_per_rate();
  test_meld_republish_keeps_lfo_mods();
  test_meld_block_size_and_delay();
  test_engine_meld_slot_matches_offline();
  test_engine_meld_limit_below_unison();
  test_engine_meld_idle_slot_keeps_time();
  test_engine_meld_params_and_switching();
  test_engine_meld_midi();
#if !LE_RT_ALLOC_USES_HEAP
  test_engine_meld_loops_not_prefaulted();
#endif
}
