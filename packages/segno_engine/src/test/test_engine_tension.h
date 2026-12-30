/* SEG-109: the Tension device. Its own module first (tension_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_electric.h (opr_* helpers,
 * drift_run, the ins_* helpers); SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these
 * with the instrument tests. The device is checked against Live's renders
 * outside the repo; these tests hold the behavior that check found. */

#include "tension_voice.h"

/* Slot k's Tension instance in engine e. */
static le_tension* eng_tension(le_engine* e, int32_t k) {
  return (le_tension*)le_instruments_device(e, LE_INST_DEVICE_TENSION, k);
}

static le_tension g_tension;
static float g_tension_values[LE_TENSION_PARAMS];

/* The defaults with `n` changes (parameter, value), loaded at once as a
 * preset is. */
static void tension_load(le_tension* d, int32_t n, const float* changes) {
  for (int32_t p = 0; p < LE_TENSION_PARAMS; ++p) g_tension_values[p] = le_tension_default(p);
  for (int32_t i = 0; i < n; ++i) g_tension_values[(int32_t)changes[2 * i]] = changes[2 * i + 1];
  CHECK(le_tension_init(d, OPR_SR) == 0);
  le_tension_set_values(d, g_tension_values);
}

static void tension_reference(le_tension* d) {
  const float c[] = {LE_TENSION_BODY_ON, 0.0f};
  tension_load(d, 1, c);
}

/* Sets one parameter, the others as they are. */
static void tension_set(le_tension* d, int32_t p, float v) {
  static float vals[LE_TENSION_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_tension_set_values(d, vals);
}

/* Each exciter sounds at the note's pitch, mono; the hammer, bouncing
 * hammer and plectrum ring out while held, the bow keeps sounding until
 * the key is let go; then every voice ends. */
static void test_tension_exciters(void) {
  printf("test_tension_exciters\n");
  enum { N = 48000 };
  static float l[N], r[N];
  for (int32_t type = 0; type < 4; ++type) {
    const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_EXC_TYPE, (float)type};
    tension_load(&g_tension, 2, c);
    CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
    le_tension_render(&g_tension, l, r, N);
    CHECK(opr_finite(l, N));
    CHECK(memcmp(l, r, sizeof(l)) == 0);
    CHECK(opr_peak(l, N) > 0.05f);
    CHECK(opr_component(l + 2400, 9600, opr_note_hz(60)) > 10.0 * opr_component(l + 2400, 9600, 1.5 * opr_note_hz(60)));
    if (type == 0) CHECK(opr_peak(l + N - 4800, 4800) > 0.05f); /* bowed on */
    else CHECK(opr_peak(l + N - 4800, 4800) < 0.1f * opr_peak(l, N)); /* rung out */
    le_tension_note_off(&g_tension, 1);
    int32_t k = 0;
    while (k < 200 && le_tension_active(&g_tension) > 0) le_tension_render(&g_tension, l, r, 4800), k++;
    CHECK(k < 200);
  }
  /* the string is in tune across the keyboard */
  for (int32_t note = 36; note <= 96; note += 12) {
    tension_reference(&g_tension);
    CHECK(le_tension_note_on(&g_tension, 1, note, 100, 0) == 0);
    le_tension_render(&g_tension, l, r, N);
    const double f = opr_note_hz(note), c0 = opr_component(l + 4800, 24000, f);
    CHECK(c0 > opr_component(l + 4800, 24000, f * pow(2.0, 10.0 / 1200.0)));
    CHECK(c0 > opr_component(l + 4800, 24000, f * pow(2.0, -10.0 / 1200.0)));
  }
}

/* Every control at its ends on the keyboard's ends, with every exciter,
 * the damper and the finger on: finite, and under the output's full scale
 * of 4 (its soft clip). */
static void test_tension_extremes(void) {
  printf("test_tension_extremes\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const int32_t notes[3] = {0, 60, 127};
  for (int32_t p = 0; p < LE_TENSION_PARAMS; ++p) {
    for (int32_t type = 0; type < 4; ++type) {
      if (p == LE_TENSION_EXC_TYPE && type > 0) continue;
      for (int m = 0; m < 2; ++m) {
        const float c[] = {LE_TENSION_EXC_TYPE, (float)type, LE_TENSION_DAMPER_ON, 1.0f, LE_TENSION_TERM_ON, 1.0f,
                           (float)p, le_tension_clamp(p, m ? 1e9f : -1e9f)};
        tension_load(&g_tension, 4, c);
        for (int k = 0; k < 3; ++k) CHECK(le_tension_note_on(&g_tension, (uint32_t)k + 1, notes[k], k == 1 ? 1 : 127, 0) == 0);
        le_tension_render(&g_tension, l, r, N);
        CHECK(opr_finite(l, N) && opr_peak(l, N) <= 4.0f);
        for (int k = 0; k < 3; ++k) le_tension_note_off(&g_tension, (uint32_t)k + 1);
        le_tension_render(&g_tension, l, r, N);
        CHECK(opr_finite(l, N) && opr_peak(l, N) <= 4.0f);
      }
    }
  }
}

/* The device runs in 1 ms blocks rendered ahead: a note given between
 * render calls starts at the next block, and the samples are the same
 * whatever the calls' sizes. */
static void test_tension_block_timing(void) {
  printf("test_tension_block_timing\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  tension_reference(&g_tension);
  le_tension_render(&g_tension, l, r, 10);
  CHECK(le_tension_buffered(&g_tension) == 38);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 38);
  CHECK(opr_peak(l, 38) == 0.0f);
  static const int32_t blocks[] = {N, 1, 7, 64, 333};
  for (int b = 0; b < 5; ++b) {
    const float c[] = {LE_TENSION_UNISON_ON, 1.0f, LE_TENSION_UNISON_DELAY, 0.4f, LE_TENSION_FILTER_ON, 1.0f,
                       LE_TENSION_LFO_ON, 1.0f, LE_TENSION_FILTER_LFO_CUTOFF, 0.5f, LE_TENSION_VIBRATO_ON, 1.0f,
                       LE_TENSION_VIBRATO_AMOUNT, 0.5f, LE_TENSION_GLIDE_ON, 1.0f};
    tension_load(&g_tension, 8, c);
    CHECK(le_tension_note_on(&g_tension, 1, 57, 100, 0) == 0);
    float* L = b == 0 ? ref_l : l;
    float* R = b == 0 ? ref_r : r;
    for (int32_t i = 0; i < N;) {
      int32_t m = N - i < blocks[b] ? N - i : blocks[b];
      if (i < 4800 && i + m > 4800) m = 4800 - i;
      le_tension_render(&g_tension, L + i, R + i, m);
      i += m;
      if (i == 4800) {
        CHECK(le_tension_note_on(&g_tension, 2, 64, 100, 0) == 0);
        le_tension_expression(&g_tension, LE_SYNTH_BEND, 0.5f);
      }
    }
    if (b > 0) CHECK(memcmp(ref_l, l, sizeof(l)) == 0 && memcmp(ref_r, r, sizeof(r)) == 0);
  }
}

/* At load the engine saves itself as text and rebuilds itself for the
 * host's rate (any but 44.1 kHz): a value on a whole step comes back at six
 * figures, and a key amount left at 0 keeps the engine's own 0.1. */
static void test_tension_load(void) {
  printf("test_tension_load\n");
  tension_reference(&g_tension);
  CHECK(g_tension.sp.decay.m == 64.0f && g_tension.sp.decay.v == 3.24946f);
  CHECK(g_tension.sp.decay_kbd.m == 0.0f && g_tension.sp.decay_kbd.v == 0.1f);
  CHECK(g_tension.sp.type == 2); /* Live's hammer */
  CHECK(le_tension_init(&g_tension, 44100) == 0);
  for (int32_t p = 0; p < LE_TENSION_PARAMS; ++p) g_tension_values[p] = le_tension_default(p);
  le_tension_set_values(&g_tension, g_tension_values);
  CHECK(g_tension.sp.decay.v == 3.24945927f); /* no rebuild: the exact value */
}

/* Above the struck pitch the string is held and a pitch shifter takes the
 * rise, crossfaded over 100 ms; the string itself follows a bend down. */
static void test_tension_pitch_above(void) {
  printf("test_tension_pitch_above\n");
  enum { N = 9600 };
  static float l[N], r[N];
  tension_reference(&g_tension);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 480);
  le_tension_voice* v = NULL;
  for (int32_t i = 0; i < LE_TENSION_VOICE_SLOTS; ++i) {
    if (g_tension.voices[i].active) v = &g_tension.voices[i];
  }
  CHECK(v != NULL && v->ph_w == 1.0f);
  if (v == NULL) return;
  le_tension_expression(&g_tension, LE_SYNTH_BEND, 1.0f);
  le_tension_render(&g_tension, l, r, 2448);
  CHECK(v->ph_out2 > 0.16f && v->ph_w > 0.4f && v->ph_w < 0.6f); /* halfway */
  le_tension_render(&g_tension, l, r, 2448);
  CHECK(v->ph_w == 0.0f);
  CHECK(opr_finite(l, 2448) && opr_peak(l, 2448) > 0.01f);
  le_tension_expression(&g_tension, LE_SYNTH_BEND, -1.0f);
  le_tension_render(&g_tension, l, r, 480);
  CHECK(v->ph_out2 == 0.0f && v->ph_out1 < 0.0f);
}

/* The first voice playing, or NULL. */
static le_tension_voice* tension_playing(le_tension* d) {
  for (int32_t i = 0; i < LE_TENSION_VOICE_SLOTS; ++i) {
    if (d->voices[i].active) return &d->voices[i];
  }
  return NULL;
}

/* Segno: the lowest notes and the deepest bends down stay inside the
 * string's rails and the shifter's history. A string longer than its rail
 * is held to the longest one the rail holds and still sounds (note 5 was
 * silent, note 0 a wrong pitch); rail B's read lags the write by the string
 * and the bend, never by the rail or more; the shifter's taps stay a
 * period apart inside its history. */
static void test_tension_low_notes_fit(void) {
  printf("test_tension_low_notes_fit\n");
  enum { N = 9600 };
  static float l[N], r[N];
  static const int32_t notes[2] = {0, 5};
  for (int32_t k = 0; k < 2; ++k) {
    tension_reference(&g_tension);
    CHECK(le_tension_note_on(&g_tension, 1, notes[k], 100, 0) == 0);
    le_tension_render(&g_tension, l, r, N);
    const le_tension_voice* v = tension_playing(&g_tension);
    CHECK(v != NULL && v->s.len <= LE_TENSION_RAIL - 8);
    CHECK(opr_finite(l, N) && opr_peak(l, N) > 0.01f);
  }
  const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_BEND_RANGE, 12.0f};
  tension_load(&g_tension, 2, c);
  CHECK(le_tension_note_on(&g_tension, 1, 24, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 480);
  le_tension_expression(&g_tension, LE_SYNTH_BEND, -1.0f);
  le_tension_render(&g_tension, l, r, 4800);
  const le_tension_voice* v = tension_playing(&g_tension);
  CHECK(v != NULL);
  if (v == NULL) return;
  const uint32_t lag = (v->s.w - v->s.rd) & (LE_TENSION_RAIL - 1);
  CHECK(lag + 1u >= (uint32_t)v->s.len && lag < LE_TENSION_RAIL - 4);
  CHECK(opr_finite(l, 4800) && opr_peak(l, 4800) > 0.01f);
  tension_load(&g_tension, 2, c);
  CHECK(le_tension_note_on(&g_tension, 1, 0, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 480);
  le_tension_expression(&g_tension, LE_SYNTH_BEND, 1.0f);
  float most = 0.0f;
  for (int32_t j = 0; j < 200; ++j) {
    le_tension_render(&g_tension, l, r, 48);
    v = tension_playing(&g_tension);
    if (v != NULL && v->sh_d > most) most = v->sh_d;
  }
  CHECK(most > 0.0f && most <= (float)(LE_TENSION_SHIFT / 2 - 4));
}

/* Segno: a rise of more than the held pitch's period a sample (the top
 * note three octaves up, bent an octave) keeps the shifter's delay inside
 * the period: the taps stay inside the weight table and the output does
 * not grow to the clip. */
static void test_tension_shifter_wraps(void) {
  printf("test_tension_shifter_wraps\n");
  enum { N = 4800 };
  static float l[N], r[N];
  const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_OCTAVE, 3.0f, LE_TENSION_TRANSPOSE, 12.0f,
                     LE_TENSION_BEND_RANGE, 12.0f};
  tension_load(&g_tension, 4, c);
  CHECK(le_tension_note_on(&g_tension, 1, 127, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 480);
  le_tension_expression(&g_tension, LE_SYNTH_BEND, 1.0f);
  float least = 0.0f, peak = 0.0f;
  for (int32_t j = 0; j < 100; ++j) {
    le_tension_render(&g_tension, l, r, 480);
    const le_tension_voice* v = tension_playing(&g_tension);
    if (v != NULL && v->sh_d < least) least = v->sh_d;
    if (opr_peak(l, 480) > peak) peak = opr_peak(l, 480);
  }
  CHECK(tension_playing(&g_tension) != NULL && tension_playing(&g_tension)->ph_out2 > 0.9f);
  CHECK(least == 0.0f && peak < 2.0f);
}

/* Segno: a key scaling past int32's range (C7 with Position's key amount
 * at its end) gives the exciter's and the damper's offsets their
 * largest place on every CPU, as arm64's saturating conversion does: the
 * exciter one short of the string's middle, the damper at it (an x86 cast
 * gave INT32_MIN, which put both at 1). */
static void test_tension_offsets_saturate(void) {
  printf("test_tension_offsets_saturate\n");
  enum { N = 480 };
  static float l[N], r[N];
  for (int32_t k = 0; k < 2; ++k) {
    const int32_t p = k == 0 ? LE_TENSION_EXC_POS_KEY : LE_TENSION_DAMPER_POS_KEY;
    const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_DAMPER_ON, 1.0f, (float)p, le_tension_clamp(p, 1e9f)};
    tension_load(&g_tension, 3, c);
    CHECK(le_tension_note_on(&g_tension, 1, 96, 100, 0) == 0);
    le_tension_render(&g_tension, l, r, N);
    const le_tension_voice* v = tension_playing(&g_tension);
    CHECK(v != NULL && v->s.len / 2 > 2);
    if (v == NULL) continue;
    const int32_t half = v->s.len / 2;
    if (k == 0) CHECK(v->s.eoff == half - 1);
    else CHECK((int32_t)((v->s.da - v->s.nut) & (LE_TENSION_RAIL - 1)) == half);
    CHECK(opr_finite(l, N));
  }
}

/* A released voice ends once its filter's output has stayed under the
 * threshold for 4000 samples (0.005 with the damper on); an idle voice
 * runs a block in 32 after a change, which settles its amp at the centre
 * pan's gain before any note. */
static void test_tension_voice_end_and_visits(void) {
  printf("test_tension_voice_end_and_visits\n");
  enum { N = 4800 };
  static float l[N], r[N];
  const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_DAMPER_ON, 1.0f, LE_TENSION_DAMPER_GATED, 0.0f};
  tension_load(&g_tension, 3, c);
  CHECK(g_tension.voices[5].amp.gl.cur == 0.0f);
  for (int32_t k = 0; k < 43 * 32 + 6; ++k) le_tension_render(&g_tension, l, r, 48);
  CHECK(g_tension.voices[5].amp.gl.cur == 0x1.6ff0ecp-1f && g_tension.voices[5].pending == 0);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  CHECK(g_tension.count == 1);
  le_tension_note_off(&g_tension, 1);
  int32_t blocks = 0;
  while (g_tension.count > 0 && blocks < 1000) le_tension_render(&g_tension, l, r, 48), blocks++;
  CHECK(blocks >= 84 && blocks < 200);
}

/* Voice counts, unison, mono, the same key again, sustain and Cut. */
static void test_tension_voices(void) {
  printf("test_tension_voices\n");
  enum { N = 4800 };
  static float l[N], r[N];
  /* Voices 2: a third key takes the oldest's voice */
  {
    const float c[] = {LE_TENSION_POLYPHONY, 1.0f};
    tension_load(&g_tension, 1, c);
  }
  for (uint32_t o = 1; o <= 3; ++o) CHECK(le_tension_note_on(&g_tension, o, 60 + (int)o, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 48);
  CHECK(g_tension.count == 2);
  /* four unison strings a note */
  {
    const float c[] = {LE_TENSION_UNISON_ON, 1.0f, LE_TENSION_UNISON, 1.0f};
    tension_load(&g_tension, 2, c);
  }
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 48);
  CHECK(le_tension_active(&g_tension) == 4);
  CHECK(le_tension_fade_oldest(&g_tension, 0) == 4 && g_tension.stolen == 1);
  /* mono: a second key moves the one string */
  {
    const float c[] = {LE_TENSION_POLYPHONY, 0.0f};
    tension_load(&g_tension, 1, c);
  }
  CHECK(le_tension_note_on(&g_tension, 1, 48, 100, 0) == 0);
  CHECK(le_tension_note_on(&g_tension, 2, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 48);
  CHECK(g_tension.count == 1 && g_tension.voices[0].note == 60);
  /* the same key again strikes its sounding string */
  tension_reference(&g_tension);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  CHECK(le_tension_note_on(&g_tension, 2, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  CHECK(g_tension.count == 1 && opr_finite(l, N) && opr_peak(l, N) > 0.05f);
  /* sustain holds a released key; Cut ends everything */
  tension_reference(&g_tension);
  CHECK(le_tension_sustain(&g_tension, 9, 1) == 0);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_note_off(&g_tension, 1);
  le_tension_render(&g_tension, l, r, N);
  CHECK(le_tension_held(&g_tension, 1) == 0 && g_tension.c_sounding[60] == 1 && g_tension.voices[0].gate == 1.0f);
  le_tension_cut(&g_tension);
  CHECK(le_tension_active(&g_tension) == 0);
  le_tension_render(&g_tension, l, r, N);
  CHECK(opr_peak(l + (LE_TENSION_FADE_BLOCKS + 1) * 48, N - (LE_TENSION_FADE_BLOCKS + 1) * 48) == 0.0f);
}

/* Segno's voice budget fades the oldest note with its unison copies, over
 * 3 blocks: the keys stay held and the newer notes keep sounding (the
 * whole device was cut, the held keys with it). With `released`, a note
 * let go counts while other keys are down. */
static void test_tension_fade_oldest(void) {
  printf("test_tension_fade_oldest\n");
  enum { N = 4800 };
  static float l[N], r[N];
  const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_POLYPHONY, 3.0f, LE_TENSION_UNISON_ON, 1.0f,
                     LE_TENSION_UNISON, 0.0f}; /* 8 voices, 2 copies a note */
  tension_load(&g_tension, 4, c);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 96);
  CHECK(le_tension_note_on(&g_tension, 2, 64, 100, 0) == 0);
  CHECK(le_tension_note_on(&g_tension, 3, 67, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 96);
  CHECK(le_tension_active(&g_tension) == 6);
  const uint64_t first = le_tension_oldest(&g_tension, 0);
  CHECK(le_tension_fade_oldest(&g_tension, 0) == 2 && g_tension.stolen == 1);
  CHECK(le_tension_active(&g_tension) == 4 && le_tension_fading(&g_tension) == 2);
  CHECK(le_tension_oldest(&g_tension, 0) > first);
  le_tension_render(&g_tension, l, r, LE_TENSION_FADE_BLOCKS * 48);
  CHECK(le_tension_active(&g_tension) == 4 && le_tension_fading(&g_tension) == 0);
  CHECK(g_tension.voices[0].active == 0 && g_tension.voices[16].active == 0);
  CHECK(g_tension.keys_n == 3 && le_tension_held(&g_tension, 2) && le_tension_held(&g_tension, 3));
  CHECK(g_tension.voices[1].gate == 1.0f && g_tension.voices[2].gate == 1.0f);
  le_tension_render(&g_tension, l, r, N);
  CHECK(opr_peak(l + N / 2, N / 2) > 0.01f);
  /* the key's release later sends nothing; a new note takes the slot */
  le_tension_note_off(&g_tension, 1);
  CHECK(le_tension_note_on(&g_tension, 4, 72, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 96);
  CHECK(le_tension_active(&g_tension) == 6);
  /* with `released`: none while every key is down, then key 3's note,
   * with its copy, while keys 2 and 4 stay down */
  CHECK(le_tension_oldest(&g_tension, 1) == UINT64_MAX);
  CHECK(le_tension_fade_oldest(&g_tension, 1) == 0);
  le_tension_note_off(&g_tension, 3);
  le_tension_render(&g_tension, l, r, 48);
  CHECK(le_tension_oldest(&g_tension, 1) != UINT64_MAX);
  CHECK(le_tension_fade_oldest(&g_tension, 1) == 2);
  CHECK(le_tension_oldest(&g_tension, 1) == UINT64_MAX);
  CHECK(le_tension_held(&g_tension, 2) && le_tension_held(&g_tension, 4));
}

/* A voice limit caps the notes the allocator plays and the unison copies
 * of each; lowered under the voices playing, the oldest note fades. */
static void test_tension_voice_limit(void) {
  printf("test_tension_voice_limit\n");
  float l[96], r[96];
  tension_reference(&g_tension);
  le_tension_set_voice_limit(&g_tension, 2);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  CHECK(le_tension_note_on(&g_tension, 2, 64, 100, 0) == 0);
  CHECK(le_tension_note_on(&g_tension, 3, 67, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 96);
  CHECK(le_tension_active(&g_tension) == 2);
  CHECK(g_tension.voices[0].note == 67 && g_tension.voices[1].note == 64 && g_tension.voices[0].gate == 1.0f);
  le_tension_set_voice_limit(&g_tension, 1);
  CHECK(le_tension_active(&g_tension) == 1 && le_tension_fading(&g_tension) == 1);
  CHECK(g_tension.voices[0].fade_dir == 0 && g_tension.voices[0].note == 67);
  /* four unison copies under a limit of 2: two */
  {
    const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_UNISON_ON, 1.0f, LE_TENSION_UNISON, 1.0f};
    tension_load(&g_tension, 3, c);
  }
  le_tension_set_voice_limit(&g_tension, 2);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 96);
  CHECK(g_tension.copies == 2 && le_tension_active(&g_tension) == 2);
}

/* A chord's notes share their origin (the engine's chord_on): each holds
 * its key, and the origin's note-off lets all of them go. Without `chord`
 * the origin's next note lets go of the keys it held. */
static void test_tension_chord(void) {
  printf("test_tension_chord\n");
  enum { N = 4800 };
  static float l[N], r[N];
  tension_reference(&g_tension);
  CHECK(le_tension_note_on(&g_tension, 7, 60, 100, 1) == 0);
  CHECK(le_tension_note_on(&g_tension, 7, 64, 100, 1) == 0);
  CHECK(le_tension_note_on(&g_tension, 7, 67, 100, 1) == 0);
  le_tension_render(&g_tension, l, r, N);
  int32_t held = 0;
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) held += g_tension.voices[v].active && g_tension.voices[v].gate == 1.0f;
  CHECK(held == 3 && g_tension.keys_n == 3);
  CHECK(g_tension.c_held[60] && g_tension.c_held[64] && g_tension.c_held[67]);
  le_tension_note_off(&g_tension, 7);
  le_tension_render(&g_tension, l, r, 48);
  CHECK(g_tension.keys_n == 0 && !le_tension_held(&g_tension, 7));
  CHECK(!g_tension.c_held[60] && !g_tension.c_held[64] && !g_tension.c_held[67]);
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) CHECK(g_tension.voices[v].gate == 0.0f);
  /* a chord, then the origin's next note without `chord` */
  CHECK(le_tension_note_on(&g_tension, 7, 60, 100, 1) == 0);
  CHECK(le_tension_note_on(&g_tension, 7, 64, 100, 1) == 0);
  CHECK(le_tension_note_on(&g_tension, 7, 72, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, 48);
  CHECK(g_tension.keys_n == 1 && g_tension.c_held[72] && !g_tension.c_held[60] && !g_tension.c_held[64]);
}

/* Unison 4 at the longest delay with the bend moving every block: every
 * copy's queue keeps the release, and the bend's latest value. */
static void test_tension_queues_keep_keys(void) {
  printf("test_tension_queues_keep_keys\n");
  enum { N = 4800 };
  static float l[N], r[N];
  const float c[] = {LE_TENSION_BODY_ON, 0.0f, LE_TENSION_UNISON_ON, 1.0f, LE_TENSION_UNISON, 1.0f,
                     LE_TENSION_UNISON_DELAY, 1.0f, LE_TENSION_DAMPER_ON, 1.0f};
  tension_load(&g_tension, 5, c);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  float last = 0.0f;
  for (int32_t k = 0; k < 500; ++k) {
    last = (float)(k % 50) / 50.0f;
    le_tension_expression(&g_tension, LE_SYNTH_BEND, last);
    le_tension_render(&g_tension, l, r, 48);
  }
  le_tension_note_off(&g_tension, 1);
  for (int32_t k = 0; k < 10; ++k) le_tension_render(&g_tension, l, r, N);
  const float bend = 0x1.0008p-13f * (float)(int32_t)lrintf(last * 8192.0f);
  for (int32_t j = 0; j < 4; ++j) {
    const le_tension_voice* v = &g_tension.voices[j * 8];
    CHECK(v->held == 0 && v->gate == 0.0f && v->bend == bend);
  }
}

/* A cut fades: what was rendered ahead and 3 more blocks play ramped down
 * to 0 after it, sample for sample the device's sound times the ramp,
 * also when the cut falls on a block's edge (it stopped at once there). */
static void test_tension_cut_fades(void) {
  printf("test_tension_cut_fades\n");
  enum { N = 400 };
  static le_tension twin;
  static float al[4810], ar[4810], bl[4810], br[4810];
  static const int32_t warm[2] = {4810, 4800};
  for (int32_t w = 0; w < 2; ++w) {
    tension_reference(&g_tension);
    tension_reference(&twin);
    CHECK(le_tension_note_on(&g_tension, 1, 60, 127, 0) == 0);
    CHECK(le_tension_note_on(&twin, 1, 60, 127, 0) == 0);
    le_tension_render(&g_tension, al, ar, warm[w]);
    le_tension_render(&twin, bl, br, warm[w]);
    const int32_t ahead = le_tension_buffered(&g_tension);
    CHECK(ahead == (w == 0 ? 38 : 0));
    le_tension_cut(&g_tension);
    CHECK(le_tension_active(&g_tension) == 0 && le_tension_fading(&g_tension) == 1);
    CHECK(le_tension_buffered(&g_tension) == 0);
    le_tension_render(&g_tension, al, ar, N);
    le_tension_render(&twin, bl, br, N);
    const int32_t len = ahead + LE_TENSION_FADE_BLOCKS * 48;
    int exact = 1;
    for (int32_t j = 0; j < N; ++j) {
      const float g = j < len ? (float)(len - 1 - j) / (float)len : 0.0f;
      exact &= al[j] == bl[j] * g && ar[j] == br[j] * g;
    }
    CHECK(exact);
    CHECK(opr_peak(al, 20) > 0.05f);
    CHECK(le_tension_fading(&g_tension) == 0);
  }
}

/* Segno: expression moves to an idle device count as activity, so the
 * engine renders the next block and they reach the device; a stream of
 * them never fills its queue, and the next note sounds. A flood within one
 * block keeps the last value of each kind and leaves room for the notes
 * and their releases: the note sounds bent as the last move says, and ends
 * when it is let go. */
static void test_tension_idle_expression(void) {
  printf("test_tension_idle_expression\n");
  enum { N = 4800 };
  static float l[N], r[N];
  tension_reference(&g_tension);
  for (int32_t k = 0; k < 300; ++k) {
    le_tension_expression(&g_tension, LE_SYNTH_BEND, (float)(k % 9) / 8.0f - 0.5f);
    le_tension_expression(&g_tension, LE_SYNTH_PRESSURE, (float)(k % 5) / 4.0f);
    CHECK(le_tension_active(&g_tension) == 1);
    while (le_tension_active(&g_tension) > 0) le_tension_render(&g_tension, l, r, 48);
  }
  CHECK(g_tension.input_n == 0);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  CHECK(g_tension.count == 1 && opr_peak(l, N) > 0.05f);
  tension_reference(&g_tension);
  for (int32_t k = 0; k < 300; ++k) {
    le_tension_expression(&g_tension, LE_SYNTH_BEND, (float)(k % 9) / 8.0f - 0.5f);
    le_tension_expression(&g_tension, LE_SYNTH_MOD, (float)(k % 3) / 2.0f);
  }
  le_tension_expression(&g_tension, LE_SYNTH_BEND, 1.0f);
  CHECK(g_tension.input_n <= LE_TENSION_EVENTS / 2);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  const le_tension_voice* v = tension_playing(&g_tension);
  CHECK(g_tension.count == 1 && v != NULL && v->bend == 0x1.0008p-13f * 8191.0f);
  CHECK(g_tension.cc1 == 127.0f);
  le_tension_note_off(&g_tension, 1);
  int32_t k = 0;
  while (k < 400 && le_tension_active(&g_tension) > 0) le_tension_render(&g_tension, l, r, N), k++;
  CHECK(k < 400 && g_tension.count == 0);
}

/* The body rings on after the strings, and the device stays active while
 * it does; then it reports it can stop. */
static void test_tension_body_tail(void) {
  printf("test_tension_body_tail\n");
  enum { N = 4800 };
  static float l[N], r[N];
  const float c[] = {LE_TENSION_BODY_ON, 1.0f, LE_TENSION_BODY_MIX, 1.0f, LE_TENSION_BODY_DECAY, 1.0f};
  tension_load(&g_tension, 3, c);
  CHECK(le_tension_active(&g_tension) == 0);
  CHECK(le_tension_note_on(&g_tension, 1, 60, 100, 0) == 0);
  le_tension_render(&g_tension, l, r, N);
  CHECK(le_tension_active(&g_tension) >= 1 && opr_peak(l, N) > 0.0f);
  le_tension_note_off(&g_tension, 1);
  int32_t k = 0;
  while (k < 400 && le_tension_active(&g_tension) > 0) le_tension_render(&g_tension, l, r, N), k++;
  CHECK(k < 400 && g_tension.count == 0);
}

/* Segno: with 128 keys held (by origin), a new key is refused rather than
 * played with no way to release it; a held key may still be struck again,
 * and once every key is let go the device ends. */
static void test_tension_keys_full(void) {
  printf("test_tension_keys_full\n");
  enum { N = 4800 };
  static float l[N], r[N];
  tension_reference(&g_tension);
  for (uint32_t o = 1; o <= LE_TENSION_HELD_MAX; ++o) {
    CHECK(le_tension_note_on(&g_tension, o, (int32_t)(o % 64), 100, 0) == 0);
    if (o % 32 == 0) le_tension_render(&g_tension, l, r, 48);
  }
  CHECK(le_tension_note_on(&g_tension, 1000, 100, 100, 0) == -1);
  CHECK(le_tension_held(&g_tension, 1000) == 0);
  CHECK(le_tension_note_on(&g_tension, 5, 70, 100, 0) == 0 && le_tension_held(&g_tension, 5) == 1);
  le_tension_render(&g_tension, l, r, N);
  le_tension_note_off(&g_tension, 1000);
  for (uint32_t o = 1; o <= LE_TENSION_HELD_MAX; ++o) le_tension_note_off(&g_tension, o);
  int32_t k = 0;
  while (k < 400 && le_tension_active(&g_tension) > 0) le_tension_render(&g_tension, l, r, N), k++;
  CHECK(k < 400 && g_tension.count == 0);
}

/* The random stream seeded as srand() seeds rand(): a seed that is a
 * multiple of 2^31 - 1 draws 0 once and then starts over, rather than
 * drawing 0 for ever. */
static void test_tension_seed(void) {
  printf("test_tension_seed\n");
  static const uint32_t seeds[2] = {0x7fffffffu, 0xfffffffeu};
  for (int32_t k = 0; k < 2; ++k) {
    tension_reference(&g_tension);
    le_tension_seed(&g_tension, seeds[k]);
    CHECK(g_tension.rng != 0u);
  }
}

static void* tension_init_on_thread(void* arg) {
  CHECK(le_tension_init((le_tension*)arg, OPR_SR) == 0);
  return NULL;
}

/* Devices initialized on two threads at once share the pitch shifter's
 * tables, built once: each plays a bent note exactly as a device
 * initialized here. */
static void test_tension_tables_built_once(void) {
  printf("test_tension_tables_built_once\n");
  enum { N = 4800 };
  static le_tension dev[2];
  static float out[3][N], r[N];
  pthread_t t[2];
  for (int32_t k = 0; k < 2; ++k) CHECK(pthread_create(&t[k], NULL, tension_init_on_thread, &dev[k]) == 0);
  for (int32_t k = 0; k < 2; ++k) CHECK(pthread_join(t[k], NULL) == 0);
  CHECK(le_tension_init(&g_tension, OPR_SR) == 0);
  for (int32_t k = 0; k < 3; ++k) {
    le_tension* d = k < 2 ? &dev[k] : &g_tension;
    for (int32_t p = 0; p < LE_TENSION_PARAMS; ++p) g_tension_values[p] = le_tension_default(p);
    le_tension_set_values(d, g_tension_values);
    CHECK(le_tension_note_on(d, 1, 60, 100, 0) == 0);
    le_tension_expression(d, LE_SYNTH_BEND, 1.0f);
    le_tension_render(d, out[k], r, N);
  }
  CHECK(opr_peak(out[2], N) > 0.01f);
  CHECK(memcmp(out[0], out[2], sizeof out[0]) == 0);
  CHECK(memcmp(out[1], out[2], sizeof out[1]) == 0);
}

/* ---- the engine: a slot playing Tension ---- */

static void test_engine_tension_slot_matches_offline(void) {
  printf("test_engine_tension_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float values[LE_TENSION_PARAMS];
  for (int p = 0; p < LE_TENSION_PARAMS; ++p) values[p] = le_tension_default(p);
  values[LE_TENSION_EXC_TYPE] = 3.0f;
  values[LE_TENSION_PICKUP_ON] = 1.0f;
  CHECK(le_tension_init(&g_tension, OPR_SR) == 0);
  le_tension_set_values(&g_tension, values);
  le_tension_set_voice_limit(&g_tension, 32); /* the engine's default limit */
  CHECK(le_tension_note_on(&g_tension, ins_origin(1), 57, 100, 0) == 0);
  le_tension_render(&g_tension, ref_l, ref_r, N);
  static const int32_t blocks[] = {64, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_TENSION, values) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_TENSION);
    CHECK(snap.instrument_voices[0] == 1);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

static void test_engine_tension_params_and_switching(void) {
  printf("test_engine_tension_params_and_switching\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_TENSION, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 1, 60, 100) == LE_OK);
  drift_run(e, 256, 64, 1, NULL, NULL);
  CHECK(le_tension_active(eng_tension(e, 1)) == 1);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_TENSION_EXC_TYPE, 99.0f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_tension(e, 1)->values[LE_TENSION_EXC_TYPE] == 3.0f);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_TENSION_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_TENSION_BODY_LEVEL, NAN) == LE_ERR_INVALID);
  /* Electric ends Tension */
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_ELECTRIC, NULL) == LE_OK);
  drift_run(e, 48000, 512, 1, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[1] == LE_INST_DEVICE_ELECTRIC);
  CHECK(le_tension_active(eng_tension(e, 1)) == 0 && le_tension_fading(eng_tension(e, 1)) == 0);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

static void test_engine_tension_midi(void) {
  printf("test_engine_tension_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_TENSION, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 2, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_tension_active(eng_tension(e, 2)) == 1);
  ins_send(&cap, 0xB0, 64, 127);
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_tension(e, 2)->c_sustain == 1 && eng_tension(e, 2)->c_sounding[60] == 1); /* held by the pedal */
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_tension(e, 2)->c_sounding[60] == 0 && le_tension_active(eng_tension(e, 2)) == 1); /* ringing out */
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 48000, 512, 2, NULL, NULL);
  CHECK(le_tension_active(eng_tension(e, 2)) == 0 && le_tension_fading(eng_tension(e, 2)) == 0);
  le_engine_destroy(e);
}

/* The review's case: a pad and Tension (Unison 2) over the engine's limit:
 * the oldest Tension note fades, the newer one keeps sounding and its key
 * stays held (the whole device was cut). */
static void test_engine_tension_budget(void) {
  printf("test_engine_tension_budget\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  CHECK(le_engine_set_voice_limit(e, 6) == LE_OK);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_TENSION, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_TENSION_UNISON_ON, 1.0f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 1, 10, 48, 100) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 1, 11, 55, 100) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_tension_active(eng_tension(e, 1)) == 4);
  for (int32_t k = 0; k < 3; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 20 + (uint32_t)k, 60 + k, 100) == LE_OK);
  }
  drift_run(e, 960, 64, 1, NULL, NULL);
  CHECK(le_synth_active(s, 0) == 3);
  CHECK(le_tension_active(eng_tension(e, 1)) == 2 && le_tension_fading(eng_tension(e, 1)) == 0);
  CHECK(le_tension_held(eng_tension(e, 1), ins_origin(11)));
  le_engine_destroy(e);
}

static int32_t gap_tension_on(void* d, uint32_t o, int32_t n, int32_t v, int c) {
  return le_tension_note_on(d, o, n, v, c);
}
static void gap_tension_off(void* d, uint32_t o) { le_tension_note_off(d, o); }
static void gap_tension_render(void* d, float* l, float* r, int32_t n) {
  le_tension_render(d, l, r, n);
}
static void* gap_tension_inst(le_engine* e) { return eng_tension(e, 1); }
static int32_t gap_tension_silent(const void* d) {
  return le_tension_active(d) == 0 && le_tension_fading(d) == 0;
}

/* Tension with its LFO on the filter cutoff. */
static void test_engine_tension_idle_slot_keeps_time(void) {
  printf("test_engine_tension_idle_slot_keeps_time\n");
  static float values[LE_TENSION_PARAMS];
  for (int p = 0; p < LE_TENSION_PARAMS; ++p) values[p] = le_tension_default(p);
  values[LE_TENSION_LFO_ON] = 1.0f;
  values[LE_TENSION_LFO_SPEED] = 0.3f;
  values[LE_TENSION_FILTER_ON] = 1.0f;
  values[LE_TENSION_FILTER_LFO_CUTOFF] = 0.6f;
  CHECK(le_tension_init(&g_tension, INS_SR) == 0);
  le_tension_set_values(&g_tension, values);
  le_tension_set_voice_limit(&g_tension, 32);
  const gap_device ref = {&g_tension, gap_tension_on, gap_tension_off, gap_tension_render};
  gap_check(LE_INST_DEVICE_TENSION, values, ref, gap_tension_inst, gap_tension_silent);
}

static void run_tension_tests(void) {
  test_tension_exciters();
  test_tension_extremes();
  test_tension_block_timing();
  test_tension_load();
  test_tension_pitch_above();
  test_tension_low_notes_fit();
  test_tension_shifter_wraps();
  test_tension_offsets_saturate();
  test_tension_voice_end_and_visits();
  test_tension_voices();
  test_tension_fade_oldest();
  test_tension_voice_limit();
  test_tension_chord();
  test_tension_queues_keep_keys();
  test_tension_cut_fades();
  test_tension_body_tail();
  test_tension_idle_expression();
  test_tension_keys_full();
  test_tension_seed();
  test_tension_tables_built_once();
  test_engine_tension_slot_matches_offline();
  test_engine_tension_idle_slot_keeps_time();
  test_engine_tension_params_and_switching();
  test_engine_tension_midi();
  test_engine_tension_budget();
}
