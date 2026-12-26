/* SEG-109: the Electric device. Its own module first (electric_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_analog.h (opr_* helpers, drift_run,
 * the ins_* helpers); SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these with the
 * instrument tests. */

#include "electric_voice.h"

/* Slot k's Electric instance in engine e. */
static le_electric* eng_electric(le_engine* e, int32_t k) {
  return (le_electric*)le_instruments_device(e, LE_INST_DEVICE_ELECTRIC, k);
}

static le_electric g_electric;

/* The top of parameter p's range. */
static float param_hi(int32_t p) { return le_electric_clamp(p, 1e9f); }

static void electric_reference(le_electric* d) {
  CHECK(le_electric_init(d, OPR_SR) == 0);
  le_electric_set_voice_limit(d, LE_ELECTRIC_VOICE_SLOTS);
}

/* Sets one parameter, the others as they are. */
static void electric_set(le_electric* d, int32_t p, float v) {
  static float vals[LE_ELECTRIC_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_electric_set_values(d, vals);
}

/* A note strikes one 1 ms block after it arrives, rings at its pitch on
 * the tone bar, the same on both channels, and keeps ringing while held. */
static void test_electric_strike(void) {
  printf("test_electric_strike\n");
  enum { N = 48000 };
  static float l[N], r[N];
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_peak(l, 48) == 0.0f);
  CHECK(opr_peak(l + 48, 480) > 0.05f);
  CHECK(memcmp(l, r, sizeof(l)) == 0);
  CHECK(opr_component(l + N / 2, N / 2, opr_note_hz(60)) > 0.03);
  CHECK(opr_component(l + N / 2, N / 2, opr_note_hz(60)) >
        10.0 * opr_component(l + N / 2, N / 2, 1.5 * opr_note_hz(60)));
  CHECK(opr_peak(l + N - 4800, 4800) > 0.03f);
  /* Semitone 24 is an octave up */
  electric_reference(&g_electric);
  electric_set(&g_electric, LE_ELECTRIC_SEMITONE, 24.0f);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_component(l + N / 2, N / 2, opr_note_hz(72)) >
        10.0 * opr_component(l + N / 2, N / 2, opr_note_hz(60)));
  /* a released key's ringing dies away: the voice ends, and 3 s later the
   * master stage too */
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 4800);
  le_electric_note_off(&g_electric, 1);
  le_electric_render(&g_electric, l, r, N);
  CHECK(g_electric.active_n == 0);
  CHECK(opr_peak(l + N - 4800, 4800) == 0.0f);
  for (int32_t k = 0; k < 3; ++k) le_electric_render(&g_electric, l, r, N);
  CHECK(le_electric_active(&g_electric) == 0);
}

/* Every control at its ends, both pickups: finite on any note, and never
 * past the output stage's ceiling of 4, even where the key and velocity
 * scalings drive the voice without bound. */
static void test_electric_extremes(void) {
  printf("test_electric_extremes\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const int32_t notes[4] = {21, 108, 0, 127};
  for (int32_t p = 0; p < LE_ELECTRIC_PARAMS; ++p) {
    for (int m = 0; m < 2; ++m) {
      for (int model = 0; model < 2; ++model) {
        for (int k = 0; k < 4; ++k) {
          electric_reference(&g_electric);
          electric_set(&g_electric, LE_ELECTRIC_PICKUP_MODEL, (float)model);
          if (p != LE_ELECTRIC_PICKUP_MODEL) electric_set(&g_electric, p, m ? param_hi(p) : 0.0f);
          CHECK(le_electric_note_on(&g_electric, 1, notes[k], 127, 0) == 0);
          le_electric_render(&g_electric, l, r, N);
          CHECK(opr_finite(l, N));
          CHECK(opr_peak(l, N) <= 4.0f);
          le_electric_note_off(&g_electric, 1);
          le_electric_render(&g_electric, l, r, N);
          CHECK(opr_finite(l, N));
          CHECK(opr_peak(l, N) <= 4.0f);
        }
      }
    }
  }
}

/* The output stage passes a quiet note unchanged and bends a loud one's
 * peaks toward 4: full Force < Velocity at velocity 127 would peak past 6
 * without it. */
static void test_electric_output_stage(void) {
  printf("test_electric_output_stage\n");
  enum { N = 4800 };
  static float l[N], r[N];
  electric_reference(&g_electric);
  electric_set(&g_electric, LE_ELECTRIC_FORCE_VEL, 1.0f);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 127, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_peak(l, N) > 3.0f);
  CHECK(opr_peak(l, N) < 4.0f);
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_peak(l, N) < 1.0f);
}

/* A centred Noise Pitch puts the mallet noise exactly half an octave over
 * its base, 367.3 Hz (the line's own midpoint, not 64/127 of the way). */
static void test_electric_centred_noise_pitch(void) {
  printf("test_electric_centred_noise_pitch\n");
  enum { N = 48000 };
  static float l[N], r[N];
  electric_reference(&g_electric);
  electric_set(&g_electric, LE_ELECTRIC_NOISE_AMOUNT, 1.0f);
  electric_set(&g_electric, LE_ELECTRIC_NOISE_DECAY, 1.0f);
  electric_set(&g_electric, LE_ELECTRIC_TONE_VOLUME, 0.0f);
  electric_set(&g_electric, LE_ELECTRIC_TINE_VOLUME, 0.0f);
  electric_set(&g_electric, LE_ELECTRIC_DAMPER_AMOUNT, 0.0f);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  const double at = opr_component(l + 480, N - 480, 367.31 * 1.41421356);
  CHECK(at > 3.0 * opr_component(l + 480, N - 480, 533.7));
  CHECK(at > 3.0 * opr_component(l + 480, N - 480, 505.6));
}

/* Notes ended, stolen or struck again before their strike stay silent and
 * finite. */
static void test_electric_before_the_strike(void) {
  printf("test_electric_before_the_strike\n");
  enum { N = 960 };
  static float l[N], r[N];
  /* the same key twice before any render: the second takes a voice of its
   * own, the first keeps its */
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  CHECK(le_electric_note_on(&g_electric, 2, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_finite(l, N) && opr_peak(l, N) > 0.0f);
  CHECK(g_electric.active_n == 2);
  /* a three-note chord on two voices steals a voice that never struck */
  electric_reference(&g_electric);
  electric_set(&g_electric, LE_ELECTRIC_VOICES, 0.0f);
  for (int32_t n = 0; n < 3; ++n) CHECK(le_electric_note_on(&g_electric, 7, 60 + 4 * n, 100, 1) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_finite(l, N));
  CHECK(g_electric.stolen == 1);
  /* Cut within the first block */
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 16);
  le_electric_cut(&g_electric);
  le_electric_render(&g_electric, l, r, N);
  CHECK(opr_finite(l, N) && opr_peak(l + 96, N - 96) == 0.0f);
  CHECK(le_electric_active(&g_electric) == 0 && le_electric_fading(&g_electric) == 0);
}

/* Voice counts, the same key again, sustain and Cut. */
static void test_electric_voices(void) {
  printf("test_electric_voices\n");
  enum { N = 4800 };
  static float l[N], r[N];
  /* two voices: a third note steals the next in turn, the first */
  electric_reference(&g_electric);
  electric_set(&g_electric, LE_ELECTRIC_VOICES, 0.0f);
  for (uint32_t o = 1; o <= 2; ++o) CHECK(le_electric_note_on(&g_electric, o, 60 + (int)o, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 960); /* both struck */
  CHECK(le_electric_note_on(&g_electric, 3, 63, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 48);
  CHECK(g_electric.stolen == 1);
  CHECK(g_electric.slot[0].note == 63 && g_electric.slot[1].note == 62);
  CHECK(le_electric_active(&g_electric) == 2);
  /* the same key again: the ringing voice keeps sounding, the new note
   * strikes its own; the key's release ends both */
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, N);
  CHECK(le_electric_note_on(&g_electric, 2, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(g_electric.slot[0].sustained == 1 && g_electric.slot[1].held == 1);
  CHECK(g_electric.voices[0].gate > 0.5f);
  le_electric_note_off(&g_electric, 2);
  le_electric_render(&g_electric, l, r, 48);
  CHECK(!g_electric.slot[0].sustained && !g_electric.slot[1].held);
  CHECK(g_electric.voices[0].gate < 0.5f && g_electric.voices[1].gate < 0.5f);
  /* sustain holds a released key; Cut fades everything */
  electric_reference(&g_electric);
  CHECK(le_electric_sustain(&g_electric, 9, 1) == 0);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_note_off(&g_electric, 1);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(g_electric.slot[0].held == 1 && g_electric.sounding[60] && !g_electric.down[60]);
  CHECK(le_electric_held(&g_electric, 1) == 0);
  CHECK(le_electric_active(&g_electric) == 1);
  CHECK(le_electric_sustain(&g_electric, 9, 0) == 0);
  le_electric_render(&g_electric, l, r, 48);
  CHECK(g_electric.slot[0].held == 0 && g_electric.voices[0].gate < 0.5f);
  le_electric_cut(&g_electric);
  le_electric_render(&g_electric, l, r, N);
  CHECK(le_electric_active(&g_electric) == 0 && le_electric_fading(&g_electric) == 0);
}

/* Renders up to `seconds` and reports whether every voice has ended. */
static int electric_rings_out(le_electric* d, int32_t seconds) {
  static float l[4800], r[4800];
  for (int32_t k = 0; k < seconds * 10 && d->active_n > 0; ++k) le_electric_render(d, l, r, 4800);
  return d->active_n == 0;
}

/* Voices dropping below the keys held: the voices past the new count still
 * end when their keys are let go. */
static void test_electric_voices_shrink(void) {
  printf("test_electric_voices_shrink\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  for (int32_t n = 0; n < 10; ++n) CHECK(le_electric_note_on(&g_electric, (uint32_t)n + 1, 60 + n, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 960);
  CHECK(g_electric.busy == 10);
  electric_set(&g_electric, LE_ELECTRIC_VOICES, 0.0f); /* two voices */
  for (int32_t n = 0; n < 10; ++n) le_electric_note_off(&g_electric, (uint32_t)n + 1);
  le_electric_render(&g_electric, l, r, 48);
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    CHECK(!g_electric.slot[i].held && !g_electric.slot[i].sustained);
    CHECK(g_electric.voices[i].gate < 0.5f);
  }
  CHECK(g_electric.busy == 0);
  CHECK(electric_rings_out(&g_electric, 5));
}

/* More events in one block than the queue holds: none is lost. Fast single
 * notes from one origin queue one note off each, the last note sounds and
 * held; 70 keys let go at once all end. */
static void test_electric_queue_overflow(void) {
  printf("test_electric_queue_overflow\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  for (int32_t n = 0; n < 40; ++n) {
    CHECK(le_electric_note_on(&g_electric, 1, 40 + n, 100, 0) == 0);
    if (n == 19) CHECK(g_electric.queue_n == 39); /* 20 notes, 19 note offs */
  }
  le_electric_render(&g_electric, l, r, 96);
  CHECK(le_electric_held(&g_electric, 1) == 1);
  int32_t held = 0, on79 = 0;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    held += g_electric.slot[i].held;
    on79 += g_electric.slot[i].held && g_electric.slot[i].note == 79 && g_electric.voices[i].note == 79;
  }
  CHECK(held == 1 && on79 == 1);
  le_electric_note_off(&g_electric, 1);
  le_electric_render(&g_electric, l, r, 48);
  CHECK(g_electric.busy == 0);
  electric_reference(&g_electric);
  for (int32_t n = 0; n < 70; ++n) {
    CHECK(le_electric_note_on(&g_electric, (uint32_t)n + 1, 30 + n, 100, 1) == 0);
    if (n == 34) le_electric_render(&g_electric, l, r, 48);
  }
  le_electric_render(&g_electric, l, r, 960);
  CHECK(g_electric.busy == LE_ELECTRIC_VOICE_SLOTS);
  for (int32_t n = 0; n < 70; ++n) le_electric_note_off(&g_electric, (uint32_t)n + 1);
  le_electric_render(&g_electric, l, r, 48);
  CHECK(g_electric.busy == 0);
  for (int32_t k = 0; k < 128; ++k) CHECK(!g_electric.down[k] && !g_electric.sounding[k]);
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) CHECK(!g_electric.slot[i].held && g_electric.voices[i].gate < 0.5f);
  CHECK(electric_rings_out(&g_electric, 5));
  /* Cut after the queue has handed its events on: none of them sounds */
  electric_reference(&g_electric);
  for (int32_t n = 0; n < 70; ++n) CHECK(le_electric_note_on(&g_electric, (uint32_t)n + 1, 30 + n, 100, 1) == 0);
  le_electric_cut(&g_electric);
  le_electric_render(&g_electric, l, r, 48);
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) CHECK(g_electric.voices[i].gate < 0.5f);
  le_electric_render(&g_electric, l, r, 960);
  CHECK(opr_peak(l, 960) == 0.0f);
  CHECK(le_electric_active(&g_electric) == 0 && le_electric_fading(&g_electric) == 0);
}

/* Releasing the origins that match a mask (a port going away) also ends
 * their notes still waiting for the next block; other origins keep theirs. */
static void test_electric_release_matching_waiting(void) {
  printf("test_electric_release_matching_waiting\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 0x02000001u, 64, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(le_electric_note_on(&g_electric, 0x01000005u, 60, 100, 0) == 0);
  le_electric_release_matching(&g_electric, 0xFF000000u, 0x01000000u);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(le_electric_held(&g_electric, 0x01000005u) == 0 && !g_electric.down[60]);
  CHECK(!g_electric.slot[1].held && g_electric.voices[1].gate < 0.5f);
  CHECK(le_electric_held(&g_electric, 0x02000001u) == 1 && g_electric.voices[0].gate > 0.5f);
}

/* Two origins on one key: the key is the last one's, and the first one's
 * note off, in the same block, does not end it. */
static void test_electric_key_two_origins(void) {
  printf("test_electric_key_two_origins\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(le_electric_note_on(&g_electric, 2, 60, 100, 0) == 0);
  le_electric_note_off(&g_electric, 1);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(le_electric_held(&g_electric, 2) == 1);
  CHECK(g_electric.slot[1].held && g_electric.slot[1].note == 60 && g_electric.voices[1].gate > 0.5f);
  le_electric_note_off(&g_electric, 2);
  le_electric_render(&g_electric, l, r, 48);
  for (int32_t i = 0; i < 2; ++i) CHECK(!g_electric.slot[i].held && g_electric.voices[i].gate < 0.5f);
}

/* Many notes for one voice in one block: the voice ends up on the last,
 * and lets it go with its key. */
static void test_electric_many_events_one_voice(void) {
  printf("test_electric_many_events_one_voice\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  le_electric_set_voice_limit(&g_electric, 1);
  CHECK(le_electric_note_on(&g_electric, 9, 50, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 960);
  for (int32_t n = 0; n < 10; ++n) CHECK(le_electric_note_on(&g_electric, 1, 60 + n, 100, 1) == 0);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(g_electric.slot[0].note == 69 && g_electric.voices[0].note == 69);
  le_electric_note_off(&g_electric, 1);
  le_electric_note_off(&g_electric, 9);
  le_electric_render(&g_electric, l, r, 48);
  CHECK(g_electric.voices[0].gate < 0.5f);
  CHECK(electric_rings_out(&g_electric, 5));
}

/* A note that arrives while the engine fades voices out (its voice limit,
 * Cut) sounds and stays held. */
static void test_electric_note_during_fade(void) {
  printf("test_electric_note_during_fade\n");
  static float l[960], r[960];
  for (int c = 0; c < 2; ++c) {
    electric_reference(&g_electric);
    electric_set(&g_electric, LE_ELECTRIC_VOICES, 0.0f); /* two voices */
    CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
    CHECK(le_electric_note_on(&g_electric, 2, 64, 100, 0) == 0);
    le_electric_render(&g_electric, l, r, 960);
    if (c) le_electric_cut(&g_electric);
    else CHECK(le_electric_fade_oldest(&g_electric, 0) == 1);
    CHECK(le_electric_note_on(&g_electric, 3, 67, 100, 0) == 0);
    le_electric_render(&g_electric, l, r, 960);
    CHECK(le_electric_held(&g_electric, 3) == 1);
    int32_t on = -1;
    for (int32_t i = 0; i < 2; ++i) {
      if (g_electric.slot[i].held && g_electric.slot[i].note == 67) on = i;
    }
    CHECK(on >= 0 && g_electric.voices[on].gate > 0.5f && g_electric.voices[on].rec.active);
    CHECK(opr_peak(l + 480, 480) > 0.01f);
  }
}

/* A voice that ends in the block its note starts keeps no trigger, damper
 * burst or strike fade from that block for the next note it plays. A full
 * queue hands a note to the voice; the pedal event waits; the engine fades
 * the voice before the block runs, so the voice starts and ends in it. */
static void test_electric_reset_clears_delays(void) {
  printf("test_electric_reset_clears_delays\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  le_electric_set_voice_limit(&g_electric, 1);
  for (int32_t n = 0; n < LE_ELECTRIC_QUEUE; ++n) {
    CHECK(le_electric_note_on(&g_electric, (uint32_t)n + 1, 30 + n, 100, 1) == 0);
  }
  CHECK(le_electric_sustain(&g_electric, 999, 1) == 0);
  CHECK(g_electric.queue_n == 1);
  CHECK(le_electric_fade_oldest(&g_electric, 0) == 1);
  le_electric_render(&g_electric, l, r, 96);
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    const le_electric_voice* v = &g_electric.voices[i];
    CHECK(!v->rec.active);
    CHECK(v->trig_s == 0.0f && v->damp_s == 0.0f && v->fade_prev == 0 && v->last_trig == 0);
  }
}

/* A note on that arrives at a full queue is numbered after every note
 * before it, so the engine's budget never takes it for the oldest. */
static void test_electric_overflow_start(void) {
  printf("test_electric_overflow_start\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  for (int32_t n = 0; n < LE_ELECTRIC_QUEUE; ++n) {
    CHECK(le_electric_note_on(&g_electric, (uint32_t)n + 1, 30 + n, 100, 1) == 0);
  }
  CHECK(g_electric.queue_n == LE_ELECTRIC_QUEUE);
  CHECK(le_electric_note_on(&g_electric, 999, 100, 100, 1) == 0);
  CHECK(g_electric.queue_n == 1);
  uint64_t newest = 0;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    if (g_electric.slot[i].held && g_electric.slot[i].start > newest) newest = g_electric.slot[i].start;
  }
  CHECK(newest > 0 && g_electric.queue[0].start > newest);
  le_electric_render(&g_electric, l, r, 96);
  int32_t at = -1;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    if (g_electric.slot[i].held && g_electric.slot[i].note == 100) at = i;
  }
  CHECK(at >= 0 && le_electric_oldest(&g_electric, 0) < g_electric.slot[at].start);
}

/* A voice the engine has begun to fade counts as fading, not active, from
 * the moment the fade starts, as the other devices count theirs. */
static void test_electric_fade_counts(void) {
  printf("test_electric_fade_counts\n");
  static float l[960], r[960];
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 1) == 0);
  CHECK(le_electric_note_on(&g_electric, 2, 64, 100, 1) == 0);
  le_electric_render(&g_electric, l, r, 96);
  CHECK(le_electric_active(&g_electric) == 2 && le_electric_fading(&g_electric) == 0);
  CHECK(le_electric_fade_oldest(&g_electric, 0) == 1);
  CHECK(le_electric_active(&g_electric) == 1 && le_electric_fading(&g_electric) == 1);
}

/* Any positive rate starts the device afresh: above 192 kHz the block
 * stops at its largest size. */
static void test_electric_high_rate(void) {
  printf("test_electric_high_rate\n");
  static float l[3840], r[3840];
  electric_reference(&g_electric);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  CHECK(le_electric_init(&g_electric, 384000) == 0);
  CHECK(g_electric.sample_rate == 384000 && g_electric.block == LE_ELECTRIC_BLOCK_MAX);
  CHECK(g_electric.queue_n == 0 && le_electric_active(&g_electric) == 0);
  CHECK(le_electric_note_on(&g_electric, 1, 60, 100, 0) == 0);
  le_electric_render(&g_electric, l, r, 3840);
  CHECK(opr_peak(l, 3840) > 0.0f);
  for (int32_t i = 0; i < 3840; ++i) CHECK(isfinite(l[i]));
}

/* The stream is the Mac's rand(): seeded, it draws 128 times, and its
 * state is then the last draw, as rand() returns it after srand() with the
 * same seed (the values below come from rand()). A seed that is a multiple
 * of 2^31 - 1 draws 0 once, then runs on as seed 0 does, so the damper's
 * noise never stops. */
static void test_electric_seed_zero_state(void) {
  printf("test_electric_seed_zero_state\n");
  static const uint32_t seeds[4] = {0u, 1u, 0x7fffffffu, 0xfffffffeu};
  static const uint32_t after[4] = {448799654u, 515204530u, 607971440u, 607971440u};
  for (int32_t k = 0; k < 4; ++k) {
    electric_reference(&g_electric);
    le_electric_seed(&g_electric, seeds[k]);
    CHECK(g_electric.rng == after[k]);
  }
}

/* Rendering in any block size gives the same samples. */
static void test_electric_block_size(void) {
  printf("test_electric_block_size\n");
  enum { N = 24000 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static const int32_t blocks[] = {1, 7, 64, 333};
  for (int b = -1; b < 4; ++b) {
    electric_reference(&g_electric);
    electric_set(&g_electric, LE_ELECTRIC_RELEASE, 0.0f);
    electric_set(&g_electric, LE_ELECTRIC_DAMPER_AMOUNT, 1.0f);
    electric_set(&g_electric, LE_ELECTRIC_NOISE_AMOUNT, 0.8f);
    CHECK(le_electric_note_on(&g_electric, 1, 57, 100, 0) == 0);
    if (b < 0) {
      le_electric_render(&g_electric, ref_l, ref_r, 4000);
      le_electric_note_off(&g_electric, 1);
      le_electric_render(&g_electric, ref_l + 4000, ref_r + 4000, N - 4000);
      CHECK(g_electric.active_n == 0); /* it ends inside the render */
      continue;
    }
    for (int32_t i = 0; i < N; i += blocks[b]) {
      if (i <= 4000 && i + blocks[b] > 4000) {
        /* the note-off at 4000, inside this block */
        le_electric_render(&g_electric, l + i, r + i, 4000 - i);
        le_electric_note_off(&g_electric, 1);
        const int32_t rest = N - 4000 < i + blocks[b] - 4000 ? N - 4000 : i + blocks[b] - 4000;
        le_electric_render(&g_electric, l + 4000, r + 4000, rest);
        continue;
      }
      const int32_t n = N - i < blocks[b] ? N - i : blocks[b];
      le_electric_render(&g_electric, l + i, r + i, n);
    }
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
  }
}

/* Reference samples of the Electric (a 32-sample call before the render,
 * 512-sample calls, the device's random stream seeded with 1) on the
 * defaults, then the W pickup at full Damper
 * Amount and Force < Vel: two notes, 60 at 0 s and 67 (velocity 127) at
 * 0.25 s, each held 0.5 s. The device must give these samples bit for
 * bit. */
static void test_electric_live_samples(void) {
  printf("test_electric_live_samples\n");
  enum { N = 48000, H = 512 };
  /* one block past N: the last 512-sample call runs past 48000 */
  static float l[N + H], r[N + H], pre[2][32];
  static const int32_t at[8] = {80, 600, 5000, 12000, 20000, 24100, 30000, 47000};
  static const float live[2][8] = {
      {0x1.246462p-4f, -0x1.d653bp-4f, -0x1.39662p-4f, -0x1.7675f6p-4f, 0x1.b8a8cp-2f, 0x1.bdedb8p-3f,
       -0x1.0367d2p-3f, 0.0f},
      {0x1.fba1fep-3f, -0x1.5489ep-6f, -0x1.1024eap-6f, -0x1.708b8p-1f, 0x1.dc5e98p-3f, -0x1.8473b8p-4f,
       -0x1.34e102p-5f, 0x1.da030cp-22f}};
  /* note on at sample 0 and 12000, off at 24000 and 36000 */
  static const struct { int32_t t, on, note, vel; } ev[4] = {
      {0, 1, 60, 100}, {12000, 1, 67, 127}, {24000, 0, 60, 0}, {36000, 0, 67, 0}};
  for (int32_t c = 0; c < 2; ++c) {
    CHECK(le_electric_init(&g_electric, OPR_SR) == 0);
    le_electric_seed(&g_electric, 1);
    float v[LE_ELECTRIC_PARAMS];
    for (int32_t p = 0; p < LE_ELECTRIC_PARAMS; ++p) v[p] = le_electric_default(p);
    if (c) {
      v[LE_ELECTRIC_PICKUP_MODEL] = 1.0f;
      v[LE_ELECTRIC_DAMPER_AMOUNT] = 1.0f;
      v[LE_ELECTRIC_FORCE_VEL] = 1.0f;
    }
    le_electric_set_values(&g_electric, v);
    le_electric_render(&g_electric, pre[0], pre[1], 32);
    memset(l, 0, sizeof(l));
    int32_t e = 0, active = 0;
    for (int32_t t = 0; t < N; t += H) {
      const int has = e < 4 && ev[e].t < t + H;
      if (!has && !active) continue;
      const int32_t avail = le_electric_buffered(&g_electric);
      int32_t done = 0;
      for (; e < 4 && ev[e].t < t + H; ++e) {
        const int32_t rel = ev[e].t - t - avail;
        const int32_t target = avail + (rel <= 0 ? 0 : rel / g_electric.block * g_electric.block);
        if (target > done) le_electric_render(&g_electric, l + t + done, r + t + done, target - done);
        done = target > done ? target : done;
        if (ev[e].on) CHECK(le_electric_note_on(&g_electric, (uint32_t)ev[e].note, ev[e].note, ev[e].vel, 1) == 0);
        else le_electric_note_off(&g_electric, (uint32_t)ev[e].note);
      }
      if (H > done) le_electric_render(&g_electric, l + t + done, r + t + done, H - done);
      active = le_electric_active(&g_electric) != 0;
    }
    for (int32_t k = 0; k < 8; ++k) CHECK(l[at[k]] == live[c][k]);
  }
}

/* ---- the engine: a slot playing Electric ---- */

static void test_engine_electric_slot_matches_offline(void) {
  printf("test_engine_electric_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float values[LE_ELECTRIC_PARAMS];
  for (int p = 0; p < LE_ELECTRIC_PARAMS; ++p) values[p] = le_electric_default(p);
  values[LE_ELECTRIC_DAMPER_AMOUNT] = 0.8f;
  values[LE_ELECTRIC_PICKUP_MODEL] = 1.0f;
  CHECK(le_electric_init(&g_electric, OPR_SR) == 0);
  le_electric_set_values(&g_electric, values);
  le_electric_set_voice_limit(&g_electric, 32); /* the engine's default limit */
  CHECK(le_electric_note_on(&g_electric, ins_origin(1), 57, 100, 0) == 0);
  le_electric_render(&g_electric, ref_l, ref_r, N);
  static const int32_t blocks[] = {48, 64, 1, 127, 512};
  for (int b = 0; b < 5; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ELECTRIC, values) == LE_OK);
    /* the device's 1 ms blocks start with its first render, as the
     * reference's do */
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_ELECTRIC);
    CHECK(snap.instrument_voices[0] == 1);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

static void test_engine_electric_params_and_switching(void) {
  printf("test_engine_electric_params_and_switching\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_ELECTRIC, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 1, 60, 100) == LE_OK);
  drift_run(e, 256, 64, 1, NULL, NULL);
  CHECK(le_electric_active(eng_electric(e, 1)) == 1);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ELECTRIC_SEMITONE, 99.0f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_electric(e, 1)->values[LE_ELECTRIC_SEMITONE] == 24.0f);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ELECTRIC_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ELECTRIC_VOLUME, NAN) == LE_ERR_INVALID);
  /* Analog ends Electric */
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[1] == LE_INST_DEVICE_ANALOG);
  CHECK(le_electric_active(eng_electric(e, 1)) == 0 && le_electric_fading(eng_electric(e, 1)) == 0);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

static void test_engine_electric_midi(void) {
  printf("test_engine_electric_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_ELECTRIC, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 2, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_electric_active(eng_electric(e, 2)) == 1);
  ins_send(&cap, 0xB0, 64, 127);
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  /* the pedal holds the key: its voice's gate stays open */
  CHECK(eng_electric(e, 2)->slot[0].held == 1 && eng_electric(e, 2)->voices[0].gate > 0.5f);
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  /* released, ringing out */
  CHECK(eng_electric(e, 2)->slot[0].held == 0 && eng_electric(e, 2)->voices[0].gate < 0.5f);
  CHECK(eng_electric(e, 2)->voices[0].rec.active == 1);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 4800, 64, 2, NULL, NULL);
  CHECK(le_electric_active(eng_electric(e, 2)) == 0 && le_electric_fading(eng_electric(e, 2)) == 0);
  le_engine_destroy(e);
}

static void run_electric_tests(void) {
  test_electric_strike();
  test_electric_extremes();
  test_electric_output_stage();
  test_electric_centred_noise_pitch();
  test_electric_before_the_strike();
  test_electric_voices();
  test_electric_voices_shrink();
  test_electric_queue_overflow();
  test_electric_release_matching_waiting();
  test_electric_key_two_origins();
  test_electric_many_events_one_voice();
  test_electric_note_during_fade();
  test_electric_reset_clears_delays();
  test_electric_overflow_start();
  test_electric_fade_counts();
  test_electric_high_rate();
  test_electric_seed_zero_state();
  test_electric_block_size();
  test_electric_live_samples();
  test_engine_electric_slot_matches_offline();
  test_engine_electric_params_and_switching();
  test_engine_electric_midi();
}
