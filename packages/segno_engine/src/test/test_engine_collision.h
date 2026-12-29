/* SEG-109: the Collision device. Its own module first (collision_voice.c,
 * driven directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_tension.h (opr_* helpers,
 * drift_run, the ins_* helpers); SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these
 * with the instrument tests. */

#include "collision_voice.h"

/* Slot k's Collision instance in engine e. */
static le_collision* eng_collision(le_engine* e, int32_t k) {
  return (le_collision*)le_instruments_device(e, LE_INST_DEVICE_COLLISION, k);
}

static le_collision g_collision;

static void collision_reference(le_collision* d) {
  CHECK(le_collision_init(d, OPR_SR) == 0);
  le_collision_set_voice_limit(d, LE_COLLISION_VOICE_SLOTS);
}

static void collision_set(le_collision* d, int32_t p, float v) {
  static float vals[LE_COLLISION_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_collision_set_values(d, vals);
}

/* Every resonator type rings at the note's pitch: the string's harmonic,
 * the beam's 2.76, the tube's odd partials only. */
static void test_collision_types(void) {
  printf("test_collision_types\n");
  enum { N = 24000 };
  static float l[N], r[N];
  for (int32_t type = 0; type < 7; ++type) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), (float)type);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_render(&g_collision, l, r, N);
    CHECK(opr_finite(l, N) && opr_finite(r, N));
    CHECK(opr_peak(l, N) > 0.001f);
    const double f0 = opr_note_hz(60);
    CHECK(opr_component(l + 2400, 9600, f0) > 4.0 * opr_component(l + 2400, 9600, 1.5 * f0));
  }
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 2.0f); /* string */
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_HIT), 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(opr_component(l + 2400, 9600, 2.0 * opr_note_hz(60)) > 0.01 * opr_component(l + 2400, 9600, opr_note_hz(60)));
  /* the pipe has every harmonic, the tube (its far end closed) the odd ones */
  double second[2];
  for (int32_t k = 0; k < 2; ++k) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 5.0f + (float)k);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_render(&g_collision, l, r, N);
    second[k] = opr_component(l + 2400, 9600, 2.0 * opr_note_hz(60)) / opr_component(l + 2400, 9600, opr_note_hz(60));
  }
  CHECK(second[0] > 0.01 && second[1] < 0.001);
}

/* Every sounding resonator is stable (each mode's poles inside the unit
 * circle, each waveguide losing energy a round trip) and its state finite. */
static int collision_stable(const le_collision* d) {
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) {
    const le_collision_voice* v = &d->voices[i];
    if (!v->active) continue;
    for (int32_t r = 0; r < 2; ++r) {
      const le_collision_res* rs = &v->r[r];
      if (d->table[r].type < 6) {
        for (int32_t k = 0; k < rs->used; ++k) {
          if (!(fabsf(rs->a2[k]) < 1.0f) || !isfinite(rs->s1[k]) || !isfinite(rs->s2[k])) return 0;
        }
      } else {
        if (!(rs->loss < 1.0f)) return 0;
        for (int32_t k = 0; k < LE_COLLISION_LINE; ++k) {
          if (!isfinite(rs->fw[k]) || !isfinite(rs->bw[k])) return 0;
        }
      }
    }
  }
  return 1;
}

/* Every control at its ends, on the keyboard's ends, at 44.1, 48 and
 * 96 kHz and at both velocity ends: finite, every resonator stable. */
static void test_collision_extremes(void) {
  printf("test_collision_extremes\n");
  enum { N = 4800 };
  static float l[N], r[N];
  static const int32_t notes[3] = {0, 60, 127};
  static const int32_t rates[3] = {44100, OPR_SR, 96000};
  for (int32_t p = 0; p < LE_COLLISION_PARAMS; ++p) {
    for (int m = 0; m < 2; ++m) {
      for (int k = 0; k < 3; ++k) {
        CHECK(le_collision_init(&g_collision, rates[(p + k) % 3]) == 0);
        collision_set(&g_collision, LE_COLLISION_NOISE_ON, 1.0f);
        collision_set(&g_collision, LE_COLLISION_RES(1, LE_COLLISION_R_ON), 1.0f);
        collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), (float)(p % 7));
        collision_set(&g_collision, LE_COLLISION_RES(1, LE_COLLISION_R_TYPE), (float)((p / 7) % 6));
        collision_set(&g_collision, p, le_collision_clamp(p, m ? 1e9f : -1e9f));
        CHECK(le_collision_note_on(&g_collision, 1, notes[k], (p + m) % 2 ? 1 : 127, 0) == 0);
        le_collision_render(&g_collision, l, r, N);
        CHECK(opr_finite(l, N) && opr_finite(r, N));
        CHECK(collision_stable(&g_collision));
        le_collision_note_off(&g_collision, 1);
        le_collision_render(&g_collision, l, r, N);
        CHECK(opr_finite(l, N) && opr_finite(r, N));
        CHECK(collision_stable(&g_collision));
      }
    }
  }
}

/* Renders until no voice is left, at most `seconds`; the seconds taken. */
static float collision_until_free(le_collision* d, float* l, float* r, int32_t n, float seconds) {
  int32_t k = 0;
  const int32_t limit = (int32_t)(seconds * (float)d->sample_rate / (float)n);
  while (k < limit && le_collision_active(d) > 0) {
    le_collision_render(d, l, r, n);
    k++;
  }
  return (float)k * (float)n / (float)d->sample_rate;
}

/* A released voice ends: two pipes with the decays at their longest, the
 * off decay keeping them and the decay routes at their ends, in parallel
 * and in series; when Noise is turned off while it sounds. (With the
 * modal types the same settings ring for far longer, some never
 * ending.) */
static void test_collision_voices_end(void) {
  printf("test_collision_voices_end\n");
  enum { N = 4800 };
  static float l[N], r[N];
  for (int32_t c = 3; c < 8; c += 4) {
    collision_reference(&g_collision);
    const float s = c & 1 ? 1.0f : -1.0f;
    for (int32_t q = 0; q < 2; ++q) {
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_ON), 1.0f);
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_TYPE), c & 2 ? 5.0f : (float)q * 2.0f);
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_DECAY), 1.0f);
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_OFF_DECAY), 0.0f);
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_DECAY_VEL), 5.0f * s);
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_DECAY_KEY), 2.0f * s);
      collision_set(&g_collision, LE_COLLISION_RES(q, LE_COLLISION_R_MATERIAL), c & 4 ? 1.0f : -1.0f);
    }
    collision_set(&g_collision, LE_COLLISION_STRUCTURE, (float)((c >> 2) & 1));
    CHECK(le_collision_note_on(&g_collision, 1, s > 0 ? 120 : 6, s > 0 ? 127 : 1, 0) == 0);
    le_collision_render(&g_collision, l, r, N);
    le_collision_note_off(&g_collision, 1);
    CHECK(collision_until_free(&g_collision, l, r, N, 200.0f) < 200.0f);
  }
  /* Noise turned off while the note sounds */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_NOISE_ON, 1.0f);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_OFF_DECAY), 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  collision_set(&g_collision, LE_COLLISION_NOISE_ON, 0.0f);
  le_collision_note_off(&g_collision, 1);
  CHECK(collision_until_free(&g_collision, l, r, N, 10.0f) < 10.0f);
  /* a pipe into a pipe, note 12, released at once: resonator 2 speaks
   * after both lines, and the voice lasts until it has */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 5.0f);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_VOLUME), 0.0f);
  collision_set(&g_collision, LE_COLLISION_RES(1, LE_COLLISION_R_ON), 1.0f);
  collision_set(&g_collision, LE_COLLISION_RES(1, LE_COLLISION_R_TYPE), 5.0f);
  collision_set(&g_collision, LE_COLLISION_STRUCTURE, 0.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 12, 100, 0) == 0);
  le_collision_note_off(&g_collision, 1);
  le_collision_render(&g_collision, l, r, N);
  CHECK(opr_peak(l, N) > 0.01f);
}

/* The matrix: the wheel on Res 1 Hit moves the hit. */
static void test_collision_matrix(void) {
  printf("test_collision_matrix\n");
  enum { N = 9600 };
  static float a_l[N], a_r[N];
  /* the wheel on Res 1 Hit: a string struck at its middle loses its even
   * partials; moved off the middle, the second comes back */
  double second[2];
  for (int32_t k = 0; k < 2; ++k) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 2.0f);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_HIT), 0.0f);
    collision_set(&g_collision, LE_COLLISION_WHEEL_TARGET1, (float)LE_COLLISION_D_R1_HIT);
    collision_set(&g_collision, LE_COLLISION_WHEEL_AMOUNT1, 0.2f);
    le_collision_expression(&g_collision, LE_SYNTH_MOD, (float)k);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_render(&g_collision, a_l, a_r, N);
    second[k] = opr_component(a_l + 2400, 7200, 2.0 * opr_note_hz(60)) /
                opr_component(a_l + 2400, 7200, opr_note_hz(60));
  }
  CHECK(second[1] > 10.0 * second[0]);
}

/* The voice budget: a lower limit fades the oldest, fade_oldest fades one
 * note, release_matching lets go of the matching origins. Notes reach the
 * voices at the next block. */
static void test_collision_budget(void) {
  printf("test_collision_budget\n");
  enum { N = 480 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  for (uint32_t o = 1; o <= 4; ++o) CHECK(le_collision_note_on(&g_collision, o, 60 + (int)o, 100, 0) == 0);
  CHECK(le_collision_active(&g_collision) == 1); /* waiting for the block */
  le_collision_render(&g_collision, l, r, 48);
  CHECK(le_collision_active(&g_collision) == 4);
  le_collision_set_voice_limit(&g_collision, 2);
  CHECK(le_collision_fading(&g_collision) == 2);
  CHECK(le_collision_held(&g_collision, 4) == 1);
  CHECK(le_collision_fade_oldest(&g_collision, 0) == 1);
  CHECK(le_collision_fading(&g_collision) == 3);
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_fading(&g_collision) == 0);
  CHECK(le_collision_active(&g_collision) == 1);
  le_collision_release_matching(&g_collision, 0xffu, 4u);
  CHECK(le_collision_held(&g_collision, 4) == 0);
}

/* Voice counts, a key struck again, mono, sustain, the release and Cut. */
static void test_collision_voices(void) {
  printf("test_collision_voices\n");
  enum { N = 4800 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 1.0f); /* 2 voices */
  collision_set(&g_collision, LE_COLLISION_RETRIGGER, 0.0f);
  for (uint32_t o = 1; o <= 3; ++o) CHECK(le_collision_note_on(&g_collision, o, 60 + (int)o, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, 48);
  /* the third note takes the oldest note's voice */
  CHECK(le_collision_active(&g_collision) == 2);
  CHECK(le_collision_fading(&g_collision) == 0);
  CHECK(g_collision.stolen == 1);
  CHECK(le_collision_held(&g_collision, 1) == 0 && le_collision_held(&g_collision, 3) == 1);
  /* Retrigger: the same key strikes its own voice again */
  collision_reference(&g_collision);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_note_on(&g_collision, 2, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, 48);
  CHECK(le_collision_active(&g_collision) == 1);
  /* mono: one voice moves to each key */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 48, 100, 0) == 0);
  CHECK(le_collision_note_on(&g_collision, 2, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, 48);
  CHECK(le_collision_active(&g_collision) == 1);
  /* a short off decay: the voice ends after the release */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_OFF_DECAY), 0.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  le_collision_note_off(&g_collision, 1);
  for (int k = 0; k < 20 && le_collision_active(&g_collision) > 0; ++k) le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_active(&g_collision) == 0);
  /* Round Robin takes the next voice in turn; Retrigger (Smart) returns a
   * key to the voice that last played it */
  for (int32_t smart = 0; smart < 2; ++smart) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 0.0f);
    collision_set(&g_collision, LE_COLLISION_RETRIGGER, (float)smart);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_note_off(&g_collision, 1);
    for (int k = 0; k < 10; ++k) le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_active(&g_collision) == 0);
    CHECK(le_collision_note_on(&g_collision, 2, 60, 100, 0) == 0);
    le_collision_render(&g_collision, l, r, 48);
    CHECK(g_collision.voices[0].active == smart && g_collision.voices[1].active == !smart);
  }
  /* a Random LFO on Res 1 Pan starts a fresh voice off centre: its ramp
   * begins at a value the voice already holds, not at 0 */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_SHAPE), 6.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_RATE), 0.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_DEPTH), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_TARGET1), (float)LE_COLLISION_D_R1_PAN);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_AMOUNT1), 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  {
    const double pl = opr_peak(l + 2400, 2400), pr = opr_peak(r + 2400, 2400);
    CHECK(pl > 1.05 * pr || pr > 1.05 * pl);
  }
  /* the pedal holds a released note's gate; Cut fades everything */
  collision_reference(&g_collision);
  CHECK(le_collision_sustain(&g_collision, 9, 1) == 0);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_note_off(&g_collision, 1);
  le_collision_render(&g_collision, l, r, 48);
  CHECK(g_collision.voices[0].active && g_collision.voices[0].held == 1);
  CHECK(le_collision_held(&g_collision, 1) == 0);
  le_collision_cut(&g_collision);
  le_collision_render(&g_collision, l, r, N);
  le_collision_render(&g_collision, l, r, N); /* the limiter's run on silence */
  CHECK(le_collision_active(&g_collision) == 0 && le_collision_fading(&g_collision) == 0);
}

/* A block takes every event the allocator gives a voice: a five-note chord
 * in mono sends the voice nine (each new key lets the last go), and the
 * voice ends on the chord's last key, held. */
static void test_collision_events(void) {
  printf("test_collision_events\n");
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
  for (int32_t k = 0; k < 5; ++k) CHECK(le_collision_note_on(&g_collision, 1u + (uint32_t)k, 60 + k, 100, 1) == 0);
  static float l[48], r[48];
  le_collision_render(&g_collision, l, r, 48);
  CHECK(g_collision.voices[0].note == 64 && g_collision.voices[0].held == 1);
  CHECK(g_collision.voices[0].gate_cv == 1.0f);
}

/* The voices whose gate is held. */
static int32_t collision_gates(const le_collision* d) {
  int32_t n = 0;
  for (int32_t i = 0; i < LE_COLLISION_VOICE_SLOTS; ++i) n += d->voices[i].held;
  return n;
}

/* A key belongs to the origin that pressed it last: when B presses A's key
 * and A lets go in the same period, A's note off leaves B's note held,
 * with the pedal up or down, and B's own note off ends it. */
static void test_collision_key_origin(void) {
  printf("test_collision_key_origin\n");
  enum { N = 480 };
  static float l[N], r[N];
  for (int32_t sus = 0; sus < 2; ++sus) {
    collision_reference(&g_collision);
    if (sus) CHECK(le_collision_sustain(&g_collision, 9, 1) == 0);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_note_on(&g_collision, 2, 60, 100, 0) == 0);
    le_collision_note_off(&g_collision, 1);
    le_collision_render(&g_collision, l, r, N);
    if (sus) {
      CHECK(le_collision_sustain(&g_collision, 9, 0) == 0);
      le_collision_render(&g_collision, l, r, N);
    }
    CHECK(le_collision_held(&g_collision, 1) == 0 && le_collision_held(&g_collision, 2) == 1);
    CHECK(collision_gates(&g_collision) == 1);
    le_collision_note_off(&g_collision, 2);
    le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_held(&g_collision, 2) == 0 && collision_gates(&g_collision) == 0 && g_collision.busy == 0);
  }
}

/* release_matching lets go of every key a matching origin holds once the
 * waiting events have run: one already down and one whose note on still
 * waits for the next block, as when a port goes away in the period its
 * note arrived. Another origin's key stays held. */
static void test_collision_release_queued(void) {
  printf("test_collision_release_queued\n");
  enum { N = 480 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  CHECK(le_collision_note_on(&g_collision, 0x105u, 60, 100, 1) == 0);
  CHECK(le_collision_note_on(&g_collision, 0x207u, 62, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_note_on(&g_collision, 0x105u, 64, 100, 1) == 0);
  le_collision_release_matching(&g_collision, 0xffu, 0x05u);
  CHECK(le_collision_held(&g_collision, 0x105u) == 0 && le_collision_held(&g_collision, 0x207u) == 1);
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_held(&g_collision, 0x105u) == 0 && le_collision_held(&g_collision, 0x207u) == 1);
  CHECK(collision_gates(&g_collision) == 1 && g_collision.busy == 1);
}

/* A period may bring more events than the queue holds (a MIDI port
 * delivers up to 256 a block): none is lost. A note off is queued once
 * for each key its origin holds, so a key pressed and let go again and
 * again in one period queues one event a press and one a release. */
static void test_collision_queue_full(void) {
  printf("test_collision_queue_full\n");
  enum { N = 480 };
  static float l[N], r[N];
  /* 40 chord keys and their note offs in one period */
  collision_reference(&g_collision);
  for (int32_t k = 0; k < 40; ++k) CHECK(le_collision_note_on(&g_collision, 100u + (uint32_t)k, 40 + k, 100, 1) == 0);
  for (int32_t k = 0; k < 40; ++k) le_collision_note_off(&g_collision, 100u + (uint32_t)k);
  le_collision_render(&g_collision, l, r, N);
  for (int32_t k = 0; k < 40; ++k) CHECK(le_collision_held(&g_collision, 100u + (uint32_t)k) == 0);
  CHECK(collision_gates(&g_collision) == 0 && g_collision.busy == 0);
  /* one key pressed and let go 40 times in one period */
  collision_reference(&g_collision);
  for (int32_t k = 0; k < 40; ++k) {
    CHECK(le_collision_note_on(&g_collision, 7, 60, 100, 0) == 0);
    le_collision_note_off(&g_collision, 7);
    CHECK(k >= 31 || g_collision.queue_n == 2 * (k + 1));
  }
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_held(&g_collision, 7) == 0 && collision_gates(&g_collision) == 0 && g_collision.busy == 0);
  /* a note woken by a full queue starts as one woken at the block: a
   * second voice with its LFO free-running takes the first voice's phase,
   * and the 64 pedal moves after it are kept (the last lifts the pedal, so
   * the note off ends the note) */
  static float out_l[2][N], out_r[2][N];
  for (int32_t full = 0; full < 2; ++full) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 1.0f);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_RETRIGGER), 0.0f);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_TARGET1), (float)LE_COLLISION_D_VOLUME);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_AMOUNT1), 1.0f);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
    le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_note_on(&g_collision, 2, 67, 100, 1) == 0);
    for (int32_t k = 0; full && k < 32; ++k) {
      CHECK(le_collision_sustain(&g_collision, 9, 1) == 0);
      CHECK(le_collision_sustain(&g_collision, 9, 0) == 0);
    }
    le_collision_render(&g_collision, out_l[full], out_r[full], N);
    CHECK(g_collision.voices[1].active && g_collision.voices[1].note == 67);
    le_collision_note_off(&g_collision, 2);
    le_collision_render(&g_collision, l, r, 48);
    CHECK(g_collision.voices[1].held == 0 && le_collision_held(&g_collision, 2) == 0);
  }
  CHECK(opr_peak(out_l[0], N) > 0.01f);
  CHECK(memcmp(out_l[0], out_l[1], sizeof(out_l[0])) == 0 && memcmp(out_r[0], out_r[1], sizeof(out_r[0])) == 0);
}

/* A voice that stops keeps its last block in the sum (a quiet voice's
 * final block repeats far below the level), but a value in it that is not
 * finite is cleared rather than holding the output at 0 at its sample in
 * every block. */
static void test_collision_idle_block(void) {
  printf("test_collision_idle_block\n");
  enum { N = 4800 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  for (int k = 0; k < 2; ++k) {
    collision_reference(&g_collision);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_render(&g_collision, l, r, 480);
    CHECK(g_collision.voices[0].active && !g_collision.voices[5].active);
    if (k) {
      g_collision.voices[5].out_l[3] = NAN;
      g_collision.voices[5].out_r[7] = INFINITY;
    }
    le_collision_render(&g_collision, k ? l : ref_l, k ? r : ref_r, N);
  }
  CHECK(memcmp(ref_l, l, sizeof(l)) == 0 && memcmp(ref_r, r, sizeof(r)) == 0);
  /* a finite last block stays */
  g_collision.voices[5].out_l[3] = 1e-6f;
  le_collision_render(&g_collision, l, r, 48);
  CHECK(g_collision.voices[5].out_l[3] == 1e-6f);
}

/* Energy of x[0..n). */
static double collision_energy(const float* x, int32_t n) {
  double e = 0.0;
  for (int32_t i = 0; i < n; ++i) e += (double)x[i] * x[i];
  return e;
}

/* A voice the engine ends fades out over the next block, and the fade is
 * heard: the output (64 samples late behind the limiter) ramps down across
 * that block instead of going out at full level and stopping. */
static void test_collision_fade_heard(void) {
  printf("test_collision_fade_heard\n");
  enum { N = 4800, M = 160 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 2.0f); /* string */
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 48, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N); /* whole blocks: none left over */
  CHECK(le_collision_buffered(&g_collision) == 0);
  CHECK(le_collision_fade_oldest(&g_collision, 0) == 1);
  le_collision_render(&g_collision, l, r, M);
  /* l[16..64): the block before the fade; l[64..112): the faded block */
  const double before = collision_energy(l + 16, 48), faded = collision_energy(l + 64, 48);
  CHECK(before > 1e-6);
  CHECK(faded < 0.6 * before && faded > 0.1 * before);
  CHECK(fabsf(l[111]) < 0.1f * opr_peak(l + 16, 48));
  CHECK(opr_peak(l + 112, M - 112) < 1e-6);
}

/* The fade is heard whole when the faded block is handed out over two
 * render calls: with periods shorter than two blocks, the call that ends
 * the faded block and runs the next one still plays the end of the fade
 * rather than going silent part way down it. Budget and Cut alike, with
 * the fade starting at every point of a block. */
static void test_collision_fade_split(void) {
  printf("test_collision_fade_split\n");
  enum { N = 9600, PRE = 2048 };
  static float l[N], r[N];
  static const int32_t periods[] = {32, 40, 64, 80};
  for (int32_t pi = 0; pi < 4; ++pi) {
    for (int32_t off = 0; off < 48; off += 4) {
      for (int32_t cut = 0; cut < 2; ++cut) {
        const int32_t p = periods[pi];
        collision_reference(&g_collision);
        collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 2.0f); /* string */
        collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 1.0f);
        CHECK(le_collision_note_on(&g_collision, 1, 48, 100, 0) == 0);
        le_collision_render(&g_collision, l, r, PRE + off);
        int32_t at = PRE + off;
        for (int32_t k = 0; k < 4; ++k) {
          le_collision_render(&g_collision, l + at, r + at, p);
          at += p;
        }
        const int32_t from = at;
        if (cut) {
          le_collision_cut(&g_collision);
        } else {
          CHECK(le_collision_fade_oldest(&g_collision, 0) == 1);
        }
        while (at + p <= N) {
          le_collision_render(&g_collision, l + at, r + at, p);
          at += p;
        }
        float before = 0.0f, after = 0.0f;
        for (int32_t i = from - 1024; i < from; ++i) before = fmaxf(before, fabsf(l[i] - l[i - 1]));
        for (int32_t i = from; i < at; ++i) after = fmaxf(after, fabsf(l[i] - l[i - 1]));
        CHECK(before > 1e-3f);
        CHECK(after < 2.0f * before); /* the ramp adds a step of at most 1/48 of the level */
        CHECK(opr_peak(l + from + 256, at - from - 256) < 1e-6f);
      }
    }
  }
}

/* A voice the engine has faded out keeps its settings: with the noise
 * source on, the next note on that voice sounds and stays finite (its
 * filters and pickups are not zeroed, which made it divide 0 by 0). */
static void test_collision_after_fade(void) {
  printf("test_collision_after_fade\n");
  enum { N = 4800 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_NOISE_ON, 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  le_collision_cut(&g_collision);
  le_collision_render(&g_collision, l, r, 480);
  CHECK(le_collision_fading(&g_collision) == 0 && !g_collision.voices[0].active);
  CHECK(le_collision_note_on(&g_collision, 2, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[0].active);
  CHECK(opr_finite(l, N) && opr_finite(r, N) && collision_stable(&g_collision));
  CHECK(opr_peak(l + 480, N - 480) > 0.01f);
  for (int32_t k = 0; k < 2; ++k) CHECK(isfinite(g_collision.voices[0].nx[k][2]));
}

/* A note given a voice the engine is fading out is not lost: it takes a
 * fading voice only when no free one is left, the voice plays it, and the
 * count of busy voices stays right. In mono, the one voice plays it. */
static void test_collision_fading_slot(void) {
  printf("test_collision_fading_slot\n");
  enum { N = 4800 };
  static float l[N], r[N];
  for (int32_t smart = 0; smart < 2; ++smart) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_POLYPHONY, 1.0f); /* 2 voices */
    collision_set(&g_collision, LE_COLLISION_RETRIGGER, (float)smart);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
    CHECK(le_collision_note_on(&g_collision, 2, 64, 100, 1) == 0);
    le_collision_render(&g_collision, l, r, 480);
    CHECK(g_collision.busy == 2);
    CHECK(le_collision_fade_oldest(&g_collision, 0) == 1); /* voice 0 */
    CHECK(le_collision_note_on(&g_collision, 3, 67, 100, 1) == 0);
    le_collision_render(&g_collision, l, r, N);
    CHECK(g_collision.voices[0].active && g_collision.voices[0].held == 1 && g_collision.voices[0].note == 67);
    CHECK(g_collision.slot[0].held == 1 && g_collision.busy == 2);
    CHECK(le_collision_held(&g_collision, 3) == 1);
    le_collision_note_off(&g_collision, 2);
    le_collision_note_off(&g_collision, 3);
    le_collision_render(&g_collision, l, r, 48);
    CHECK(g_collision.busy == 0);
  }
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, 480);
  CHECK(le_collision_fade_oldest(&g_collision, 0) == 1);
  CHECK(le_collision_note_on(&g_collision, 2, 62, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[0].active && g_collision.voices[0].held == 1 && g_collision.voices[0].note == 62);
  CHECK(opr_peak(l + N / 2, N / 2) > 0.001f);
}

/* Mono after Cut or the voice budget: the keys it held are gone, so
 * letting go of a later key does not bring back an earlier one, which no
 * note off would ever end. */
static void test_collision_mono_cut(void) {
  printf("test_collision_mono_cut\n");
  enum { N = 480 };
  static float l[N], r[N];
  for (int32_t k = 0; k < 2; ++k) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
    le_collision_render(&g_collision, l, r, N);
    if (k) {
      CHECK(le_collision_fade_oldest(&g_collision, 0) == 1);
    } else {
      le_collision_cut(&g_collision);
    }
    le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_note_on(&g_collision, 2, 62, 100, 1) == 0);
    le_collision_render(&g_collision, l, r, N);
    CHECK(g_collision.voices[0].note == 62 && g_collision.voices[0].held == 1);
    le_collision_note_off(&g_collision, 2);
    le_collision_render(&g_collision, l, r, N);
    CHECK(g_collision.voices[0].note == 62 && g_collision.voices[0].held == 0);
    CHECK(le_collision_held(&g_collision, 1) == 0 && le_collision_held(&g_collision, 2) == 0);
  }
}

/* Mono and the voice budget: the key the player holds is not a released
 * voice, so the released pass leaves it alone; once let go, its tail is. */
static void test_collision_mono_held_budget(void) {
  printf("test_collision_mono_held_budget\n");
  enum { N = 480 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_held(&g_collision, 1) == 1);
  CHECK(le_collision_oldest(&g_collision, 0) != UINT64_MAX);
  CHECK(le_collision_oldest(&g_collision, 1) == UINT64_MAX);
  CHECK(le_collision_fade_oldest(&g_collision, 1) == 0 && le_collision_fading(&g_collision) == 0);
  le_collision_note_off(&g_collision, 1);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[0].active);
  CHECK(le_collision_oldest(&g_collision, 1) == le_collision_oldest(&g_collision, 0));
  CHECK(le_collision_fade_oldest(&g_collision, 1) == 1 && le_collision_fading(&g_collision) == 1);
}

/* The voice budget's released pass and the pedal: a key let go while the
 * pedal is down leaves a voice only sustain holds, which counts as
 * released, in poly and in mono. In mono the voice stays held while any
 * key is down. */
static void test_collision_sustain_budget(void) {
  printf("test_collision_sustain_budget\n");
  enum { N = 480 };
  static float l[N], r[N];
  for (int32_t mono = 0; mono < 2; ++mono) {
    collision_reference(&g_collision);
    if (mono) collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
    CHECK(le_collision_sustain(&g_collision, 9, 1) == 0);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
    CHECK(le_collision_note_on(&g_collision, 2, 64, 100, 1) == 0);
    le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_oldest(&g_collision, 1) == UINT64_MAX);
    le_collision_note_off(&g_collision, mono ? 2 : 1);
    le_collision_render(&g_collision, l, r, N);
    if (mono) {
      /* 60 is still down */
      CHECK(le_collision_oldest(&g_collision, 1) == UINT64_MAX);
      le_collision_note_off(&g_collision, 1);
      le_collision_render(&g_collision, l, r, N);
    }
    CHECK(g_collision.voices[0].active && g_collision.voices[0].gate_cv == 1.0f); /* the pedal holds it */
    CHECK(le_collision_oldest(&g_collision, 1) != UINT64_MAX);
    CHECK(le_collision_oldest(&g_collision, 1) == le_collision_oldest(&g_collision, 0));
    CHECK(le_collision_fade_oldest(&g_collision, 1) == 1 && le_collision_fading(&g_collision) == 1);
    /* in poly, 64 is still down, so its voice is not released */
    CHECK(mono || le_collision_fade_oldest(&g_collision, 1) == 0);
  }
}

/* A voice the voice budget faded out while its key was held retriggers its
 * LFOs on its next note, as a voice that went quiet with its gate low
 * does: voice 1's LFO starts at the Phase setting, as voice 0's does. */
static void test_collision_lfo_after_fade(void) {
  printf("test_collision_lfo_after_fade\n");
  enum { N = 4800 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_PHASE), 180.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
  CHECK(le_collision_note_on(&g_collision, 2, 64, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(le_collision_fade_oldest(&g_collision, 0) == 1 && le_collision_fade_oldest(&g_collision, 0) == 1);
  le_collision_render(&g_collision, l, r, 480);
  CHECK(!g_collision.voices[0].active && !g_collision.voices[1].active);
  le_collision_note_off(&g_collision, 1);
  le_collision_note_off(&g_collision, 2);
  le_collision_render(&g_collision, l, r, 480);
  CHECK(le_collision_note_on(&g_collision, 3, 60, 100, 1) == 0);
  CHECK(le_collision_note_on(&g_collision, 4, 64, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, 1);
  CHECK(g_collision.voices[0].note == 60 && g_collision.voices[1].note == 64);
  CHECK(g_collision.voices[1].lfo[0].ph == g_collision.voices[0].lfo[0].ph);
  CHECK(fabsf(g_collision.voices[0].lfo[0].ph - 0.5f) < 0.01f);
}

/* A change in the number of voices lets go of every note, as Polyphony
 * does: no voice past a lowered count, or left over from poly in mono,
 * keeps a gate that no note off can reach. Another parameter keeps the
 * notes held. */
static void test_collision_voice_count_change(void) {
  printf("test_collision_voice_count_change\n");
  enum { N = 480 };
  static float l[N], r[N];
  /* Round Robin over 8 voices, four keys held, the limit lowered to 2 */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RETRIGGER, 0.0f);
  for (uint32_t o = 1; o <= 4; ++o) CHECK(le_collision_note_on(&g_collision, o, 59 + (int)o, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, N);
  collision_set(&g_collision, LE_COLLISION_VOLUME, 0.5f);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.busy == 4 && g_collision.voices[3].held == 1);
  le_collision_set_voice_limit(&g_collision, 2);
  le_collision_render(&g_collision, l, r, N);
  le_collision_note_off(&g_collision, 3);
  le_collision_note_off(&g_collision, 4);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[2].held == 0 && g_collision.voices[3].held == 0);
  CHECK(g_collision.busy == 0 && le_collision_held(&g_collision, 3) == 0 && le_collision_held(&g_collision, 4) == 0);
  /* Polyphony to mono with two keys held: both voices let go */
  collision_reference(&g_collision);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
  CHECK(le_collision_note_on(&g_collision, 2, 64, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, N);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[0].held == 0 && g_collision.voices[1].held == 0 && g_collision.busy == 0);
  /* mono to poly with a key held: the mono voice lets go */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 1) == 0);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[0].held == 1);
  collision_set(&g_collision, LE_COLLISION_POLYPHONY, 1.0f);
  le_collision_render(&g_collision, l, r, N);
  CHECK(g_collision.voices[0].held == 0 && le_collision_held(&g_collision, 1) == 0);
}

/* Rendering in any block size gives the same samples. */
static void collision_play(le_collision* d, float* l, float* r, int32_t n, int32_t block) {
  static const int32_t at[2] = {4000, 6000};
  int32_t i = 0, ev = 0;
  while (i < n) {
    int32_t m = n - i < block ? n - i : block;
    if (ev < 2 && i + m > at[ev]) m = at[ev] - i;
    if (m > 0) le_collision_render(d, l + i, r + i, m);
    i += m;
    if (ev < 2 && i == at[ev]) {
      if (ev == 0) CHECK(le_collision_note_on(d, 2, 64, 100, 0) == 0);
      else le_collision_note_off(d, 2);
      ev++;
    }
  }
}

static void test_collision_block_size(void) {
  printf("test_collision_block_size\n");
  enum { N = 12000 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static const int32_t blocks[] = {1, 7, 64, 333};
  for (int b = -1; b < 4; ++b) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_POLYPHONY, 0.0f);
    collision_set(&g_collision, LE_COLLISION_NOISE_ON, 1.0f);
    collision_set(&g_collision, LE_COLLISION_RES(1, LE_COLLISION_R_ON), 1.0f);
    collision_set(&g_collision, LE_COLLISION_RES(1, LE_COLLISION_R_TYPE), 5.0f);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 1.0f);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_TARGET1), (float)LE_COLLISION_D_R1_PITCH);
    collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_AMOUNT1), 0.2f);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_PITCH_ENV), 0.5f);
    CHECK(le_collision_note_on(&g_collision, 1, 57, 100, 0) == 0);
    collision_play(&g_collision, b < 0 ? ref_l : l, b < 0 ? ref_r : r, N, b < 0 ? N : blocks[b]);
    if (b < 0) continue;
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
  }
}

/* ---- the engine: a slot playing Collision ---- */

static void test_engine_collision_slot_matches_offline(void) {
  printf("test_engine_collision_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float values[LE_COLLISION_PARAMS];
  for (int p = 0; p < LE_COLLISION_PARAMS; ++p) values[p] = le_collision_default(p);
  values[LE_COLLISION_RES(0, LE_COLLISION_R_TYPE)] = 4.0f;
  values[LE_COLLISION_NOISE_ON] = 1.0f;
  CHECK(le_collision_init(&g_collision, OPR_SR) == 0);
  le_collision_set_values(&g_collision, values);
  le_collision_set_voice_limit(&g_collision, 32); /* the engine's default limit */
  CHECK(le_collision_note_on(&g_collision, ins_origin(1), 57, 100, 0) == 0);
  le_collision_render(&g_collision, ref_l, ref_r, N);
  static const int32_t blocks[] = {64, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_COLLISION, values) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_COLLISION);
    CHECK(snap.instrument_voices[0] == 1);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

static void test_engine_collision_params_and_switching(void) {
  printf("test_engine_collision_params_and_switching\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_COLLISION, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 1, 60, 100) == LE_OK);
  drift_run(e, 256, 64, 1, NULL, NULL);
  CHECK(le_collision_active(eng_collision(e, 1)) == 1);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_COLLISION_RES(0, LE_COLLISION_R_TUNE), 99.0f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_collision(e, 1)->values[LE_COLLISION_RES(0, LE_COLLISION_R_TUNE)] == 48.0f);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_COLLISION_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_COLLISION_VOLUME, NAN) == LE_ERR_INVALID);
  /* Tension ends Collision */
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_TENSION, NULL) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[1] == LE_INST_DEVICE_TENSION);
  CHECK(le_collision_active(eng_collision(e, 1)) == 0 && le_collision_fading(eng_collision(e, 1)) == 0);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

static void test_engine_collision_midi(void) {
  printf("test_engine_collision_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_COLLISION, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 2, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_collision_active(eng_collision(e, 2)) == 1);
  ins_send(&cap, 0xB0, 64, 127);
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_collision(e, 2)->voices[0].held == 1); /* the pedal holds the gate */
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_collision(e, 2)->voices[0].held == 0 && eng_collision(e, 2)->voices[0].active); /* ringing out */
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 4800, 64, 2, NULL, NULL);
  CHECK(le_collision_active(eng_collision(e, 2)) == 0 && le_collision_fading(eng_collision(e, 2)) == 0);
  le_engine_destroy(e);
}

/* Live's Collision: Off Decay 1 cuts a released note to
 * 50 ms and 0 leaves it ringing (Live sends the knob inverted); the synced
 * LFO's fifth length is two whole notes (a quarter of a hertz at 120 bpm);
 * a held note ends 0.4 s after its resonators' leaky average falls below
 * 1e-5. */
static void test_collision_fits(void) {
  printf("test_collision_fits\n");
  enum { N = 9600 };
  static float l[N], r[N];
  double tail[2];
  for (int32_t k = 0; k < 2; ++k) {
    collision_reference(&g_collision);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 1.0f);
    collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_OFF_DECAY), (float)k);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    le_collision_render(&g_collision, l, r, N);
    le_collision_note_off(&g_collision, 1);
    le_collision_render(&g_collision, l, r, N); /* 200 ms after the release */
    tail[k] = opr_peak(l + N - 480, 480);
  }
  CHECK(tail[0] > 0.05 && tail[1] < 1e-4);
  /* the synced LFO on Res 1 Pan: index 4 swings once in 4 s */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_SYNC), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_SYNC_RATE), 4.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_DEPTH), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_TARGET1), (float)LE_COLLISION_D_R1_PAN);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_AMOUNT1), 1.0f);
  le_collision_set_tempo(&g_collision, 120.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N); /* 0.2 s: a fifth of the way up */
  const double left = opr_peak(l + N - 480, 480), right = opr_peak(r + N - 480, 480);
  CHECK(right > 1.2 * left && right < 4.0 * left);
  /* a held note ends once it has decayed: the reference beam (T 1.36 s)
   * within 2 s, a 35 s one not */
  for (int32_t k = 0; k < 2; ++k) {
    collision_reference(&g_collision);
    if (k) collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 1.0f);
    CHECK(le_collision_note_on(&g_collision, 1, 60, 100, 0) == 0);
    for (int32_t b = 0; b < 10; ++b) le_collision_render(&g_collision, l, r, N);
    CHECK(le_collision_active(&g_collision) == k);
  }
}

/* Live's per-block behavior: the voice gain ramps across each tick, so a
 * tremolo leaves no 1.5 kHz zipper on a dull note; the noise source's
 * filters restart every 10 ms, which leaks the noise below a high-pass's
 * cutoff (without the restarts the low band sits 9 dB lower). */
static void test_collision_ticks(void) {
  printf("test_collision_ticks\n");
  enum { N = 28800 };
  static float l[N], r[N];
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_MATERIAL), -1.0f);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_DECAY), 0.8f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_RATE), 0.9f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_DEPTH), 1.0f);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_TARGET1), (float)LE_COLLISION_D_VOLUME);
  collision_set(&g_collision, LE_COLLISION_LFO(0, LE_COLLISION_L_AMOUNT1), 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 36, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  double e = 0.0, h = 0.0;
  for (int32_t i = N / 2; i < N; ++i) {
    const double t = l[i] - 3.0 * l[i - 1] + 3.0 * l[i - 2] - l[i - 3];
    h += t * t;
    e += (double)l[i] * l[i];
  }
  CHECK(10.0 * log10(h / e) < -80.0); /* -47.5 dB stepped per tick */
  collision_reference(&g_collision);
  collision_set(&g_collision, LE_COLLISION_MALLET_ON, 0.0f);
  collision_set(&g_collision, LE_COLLISION_NOISE_ON, 1.0f);
  collision_set(&g_collision, LE_COLLISION_NOISE_FILTER, 1.0f);
  collision_set(&g_collision, LE_COLLISION_NOISE_FREQ, 0.8f);
  collision_set(&g_collision, LE_COLLISION_NOISE_SUSTAIN, 1.0f);
  collision_set(&g_collision, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 2.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 36, 100, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  double lo = 0.0, all = 0.0, y = 0.0;
  for (int32_t i = 4800; i < N; ++i) {
    y += 0.02 * (l[i] - y);
    lo += y * y;
    all += (double)l[i] * l[i];
  }
  CHECK(10.0 * log10(lo / all) > -18.0); /* -23.2 dB without the restarts */
}

/* As in Live, a look-ahead limiter holds the output to full scale:
 * the output runs 64 samples late at 48 kHz (128 at 96 kHz), a loud strike
 * peaks at exactly 1; the call in which the voices stop is silent, and the
 * limiter runs on through 512 samples of silence before the device can
 * rest. */
static void test_collision_limiter(void) {
  printf("test_collision_limiter\n");
  enum { N = 9600, B = 128 };
  static float l[N], r[N];
  CHECK(le_collision_init(&g_collision, 96000) == 0 && g_collision.limiter.n == 128);
  collision_reference(&g_collision);
  CHECK(g_collision.limiter.n == 64);
  collision_set(&g_collision, LE_COLLISION_MALLET_VOLUME, 1.0f);
  collision_set(&g_collision, LE_COLLISION_VOLUME, 1.0f);
  CHECK(le_collision_note_on(&g_collision, 1, 48, 127, 0) == 0);
  le_collision_render(&g_collision, l, r, N);
  int silent = 1;
  for (int32_t i = 0; i < 64; ++i) silent &= l[i] == 0.0f && r[i] == 0.0f;
  CHECK(silent && l[64] != 0.0f);
  CHECK(opr_peak(l, N) == 1.0 && opr_peak(r, N) == 1.0);
  le_collision_note_off(&g_collision, 1);
  for (int32_t k = 0; k < 1000 && g_collision.limiter.idle == 0; ++k) le_collision_render(&g_collision, l, r, B);
  /* the call in which the voices stopped hands out silence once the limiter's
   * delay has emptied */
  CHECK(g_collision.limiter.idle == B && le_collision_active(&g_collision) == 1);
  CHECK(opr_peak(l + 64, B - 64) == 0.0);
  le_collision_render(&g_collision, l, r, B);
  le_collision_render(&g_collision, l, r, B);
  CHECK(le_collision_active(&g_collision) == 1);
  le_collision_render(&g_collision, l, r, B);
  CHECK(le_collision_active(&g_collision) == 0);
  CHECK(opr_peak(l, B) == 0.0);
}

/* FNV-1a over the bits of `n` samples. */
static uint32_t collision_hash(const float* x, int32_t n) {
  uint32_t h = 2166136261u;
  for (int32_t i = 0; i < n; ++i) {
    uint32_t u;
    memcpy(&u, &x[i], sizeof(u));
    h = (h ^ u) * 16777619u;
  }
  return h;
}

/* Collision's arithmetic fuses a multiply-add only where its code says
 * fmaf, in every build, these tests' too: a sounding voice whose resonator
 * 1 rings one mode and the bleed from a set state (no strike, no retune;
 * the mallet, the noise, resonator 2 and the LFOs off) gives the same bits
 * as the build its renders are checked with. That path calls no library
 * function but fmaf, modff, ldexpf, fabsf and lroundf, so the bits do not
 * depend on the C library; the state set here is exact, so this file's own
 * arithmetic cannot change it; and the output stays below full scale, so
 * the limiter's gain stays 1 whatever its release coefficients. */
static void test_collision_no_contraction(void) {
  printf("test_collision_no_contraction\n");
  enum { N = 4800 };
  static float l[N], r[N];
  le_collision* d = &g_collision;
  collision_reference(d);
  collision_set(d, LE_COLLISION_MALLET_ON, 0.0f);
  collision_set(d, LE_COLLISION_NOISE_ON, 0.0f);
  collision_set(d, LE_COLLISION_RES(1, LE_COLLISION_R_ON), 0.0f);
  collision_set(d, LE_COLLISION_LFO(0, LE_COLLISION_L_ON), 0.0f);
  collision_set(d, LE_COLLISION_LFO(1, LE_COLLISION_L_ON), 0.0f);
  collision_set(d, LE_COLLISION_RES(0, LE_COLLISION_R_TYPE), 0.0f); /* beam: the modal bank */
  collision_set(d, LE_COLLISION_RES(0, LE_COLLISION_R_BLEED), 0.0f); /* exactly 0.01 */
  le_collision_voice* v = &d->voices[0];
  le_collision_res* rs = &v->r[0];
  v->active = 1;
  v->countdown = N;
  rs->grid_left = rs->pick_left = 1 << 20;
  rs->gate_low = rs->in6_low = 1;
  rs->trig_high = 0;
  rs->used = 1;
  rs->a1[0] = -0x1.fep+0f;
  rs->a2[0] = 0x1.fep-1f;
  rs->gain[0] = 0x1p-18f;
  rs->exc[0] = 0.0f;
  rs->pl[0] = 0.75f;
  rs->pr[0] = 0.3125f;
  rs->s1[0] = 0.5f;
  rs->s2[0] = 0.0f;
  rs->bleed = 1;
  rs->ba1 = -0x1.f8p+0f;
  rs->ba2 = 0x1.fcp-1f;
  rs->bgain = 0x1.8p-10f;
  rs->b1 = 0.375f;
  rs->b2 = -0.125f;
  le_collision_render(d, l, r, N);
  CHECK(v->active && opr_peak(l, N) > 0.01 && opr_peak(l, N) < 1.0 && opr_peak(r, N) < 1.0);
  CHECK(collision_hash(l, N) == 0xbbbf9381u && collision_hash(r, N) == 0x780fc567u);
}

static void run_collision_tests(void) {
  test_collision_no_contraction();
  test_collision_ticks();
  test_collision_types();
  test_collision_extremes();
  test_collision_voices_end();
  test_collision_fits();
  test_collision_limiter();
  test_collision_matrix();
  test_collision_budget();
  test_collision_voices();
  test_collision_events();
  test_collision_key_origin();
  test_collision_release_queued();
  test_collision_queue_full();
  test_collision_idle_block();
  test_collision_fade_heard();
  test_collision_fade_split();
  test_collision_after_fade();
  test_collision_fading_slot();
  test_collision_mono_cut();
  test_collision_mono_held_budget();
  test_collision_sustain_budget();
  test_collision_lfo_after_fade();
  test_collision_voice_count_change();
  test_collision_block_size();
  test_engine_collision_slot_matches_offline();
  test_engine_collision_params_and_switching();
  test_engine_collision_midi();
}
