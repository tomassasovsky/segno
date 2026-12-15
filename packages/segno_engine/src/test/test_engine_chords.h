/* The chords the Harmonizer's Auto mode sings on (SEG-85): the detector and
 * the MIDI reader name the reference's chords (test_engine_chords_ref.inc),
 * and the engine carries them from an input or a MIDI port to the chains and
 * into a capture. Included by test_engine_core.c after the Harmonizer's and
 * the MIDI input's tests, whose helpers it uses. */

#include "engine_chords.h"
#include "engine_fx_lx_chord.h"
#include "test_engine_chords_ref.inc"

/* A chord by its root's distance above A. */
#define CHORD_MAJ(root) (3 * (root))
#define CHORD_MIN(root) (3 * (root) + 1)

/* Every chord the reference names, in the block it names it in. A frame of
 * the spectrum is four blocks: another machine's logarithm may move a chord
 * by one. */
static void test_chords_detector_matches_the_reference(void) {
  printf("test_chords_detector_matches_the_reference\n");
  static le_lx_chord_detector d;
  static le_lx_chord_tables t;
  static float z[LE_LX_CD_LONG][2];
  float* x = (float*)malloc(sizeof(float) * CHORD_REF_LEN);
  chord_ref_input(x);
  le_lx_chord_tables_init(&t);
  le_lx_chord_init(&d);
  const int want = (int)(sizeof CHORD_REF_CHANGES / sizeof *CHORD_REF_CHANGES);
  int n = 0, wrong = 0, moved = 0;
  uint32_t was = 0;
  for (int b = 0; b < CHORD_REF_LEN / LE_LX_CD_BLOCK; ++b) {
    le_lx_chord_block(&d, &t, x + b * LE_LX_CD_BLOCK, z);
    if (d.word == was) continue;
    was = d.word;
    if (n < want) {
      wrong += CHORD_REF_CHANGES[n][1] != was ||
               abs(CHORD_REF_CHANGES[n][0] - b) > 4;
      moved += CHORD_REF_CHANGES[n][0] != b;
    }
    ++n;
  }
  printf("  %d changes, %d wrong, %d in another block\n", n, wrong, moved);
  CHECK(n == want);
  CHECK(wrong == 0);
  free(x);
}

/* 20000 notes pressed and let go, up to six at a time: the reference's chord
 * after each. The hash is the reference's. */
static void test_chords_midi_matches_the_reference(void) {
  printf("test_chords_midi_matches_the_reference\n");
  le_chords* c = le_chords_create(48000);
  CHECK(c != NULL);
  uint32_t s = 5u;
  uint64_t h = 14695981039346656037ull;
  uint8_t held[8];
  int k = 0;
  for (int e = 0; e < 20000; ++e) {
    s = s * 1664525u + 1013904223u;
    const uint32_t r = s >> 8;
    const uint8_t note = (uint8_t)(36u + r % 49u);
    int i = 0;
    if (r / 49u % 97u == 0) {
      k = 0;
      le_chords_midi(c, 3, 0xB0, 123, 0);
    } else {
      while (i < k && held[i] != note) ++i;
      if (i == k && k < 6) {
        held[k++] = note;
        le_chords_midi(c, 3, (uint8_t)(0x90 | (r >> 20)), note, 90);
      } else {
        if (i == k) i = 0; /* a seventh: the oldest goes instead */
        /* A Note On at velocity 0 is a Note Off. */
        le_chords_midi(c, 3, e % 2 ? 0x90 : 0x80, held[i], e % 2 ? 0 : 64);
        memmove(held + i, held + i + 1, (size_t)(--k - i));
      }
    }
    h = (h ^ (uint64_t)le_chord_of(le_chords_now(c), LE_CHORD_MIDI)) *
        1099511628211ull;
  }
  CHECK(h == 0x3376a3a925f07354ull);
  le_chords_destroy(c);
}

static int32_t chord_midi_now(const le_chords* c) {
  return le_chord_of(le_chords_now(c), LE_CHORD_MIDI);
}

/* What a player meets: A major at first; the chord stays once the keys are
 * up, or the device is gone; the sustain pedal holds no note; two ports play
 * one chord; another port's notes outlive a lost one's. */
static void test_chords_midi_holds_the_last_chord(void) {
  printf("test_chords_midi_holds_the_last_chord\n");
  le_chords* c = le_chords_create(48000);
  CHECK(chord_midi_now(c) == 0);
  static const uint8_t kC[3] = {60, 64, 67}, kAm[3] = {57, 60, 64};
  for (int i = 0; i < 3; ++i) le_chords_midi(c, 0, 0x93, kC[i], 100);
  CHECK(chord_midi_now(c) == CHORD_MAJ(3));
  le_chords_midi(c, 0, 0xB3, 64, 127); /* sustain */
  for (int i = 0; i < 3; ++i) le_chords_midi(c, 0, 0x83, kC[i], 0);
  CHECK(chord_midi_now(c) == CHORD_MAJ(3));
  /* Had the pedal held C, E and G, A C E would not be A minor alone. */
  for (int i = 0; i < 3; ++i) le_chords_midi(c, 0, 0x90, kAm[i], 100);
  CHECK(chord_midi_now(c) == CHORD_MIN(0));
  le_chords_midi_gone(c, 0);
  CHECK(chord_midi_now(c) == CHORD_MIN(0));
  /* D and F# on one port, A on another. */
  le_chords_midi(c, 1, 0x90, 62, 100);
  le_chords_midi(c, 1, 0x90, 66, 100);
  le_chords_midi(c, 2, 0x90, 69, 100);
  CHECK(chord_midi_now(c) == CHORD_MAJ(5));
  le_chords_midi_gone(c, 1);
  le_chords_midi(c, 1, 0x90, 60, 100); /* C and the A still held */
  le_chords_midi(c, 1, 0x90, 65, 100);
  CHECK(chord_midi_now(c) == CHORD_MAJ(8)); /* F major */
  /* Out of range and unrelated messages change nothing. */
  le_chords_midi(c, -1, 0x90, 60, 100);
  le_chords_midi(c, LE_MAX_MIDI_PORTS, 0x90, 60, 100);
  le_chords_midi(c, 1, 0xE0, 61, 100);
  CHECK(chord_midi_now(c) == CHORD_MAJ(8));
  le_chords_destroy(c);
}

/* A chord of three tones struck every 0.7 s, from frame [*at] on: a triangle
 * and a quieter saw each, as in the reference's signal. */
static void chord_tone(float* x, int n, const double* hz, int sr,
                       uint64_t* at) {
  for (int i = 0; i < n; ++i, ++*at) {
    const double s = fmod((double)*at / sr, 0.7);
    double v = 0.0;
    for (int k = 0; k < 3; ++k) {
      const double p = fmod(s * hz[k], 1.0);
      v += 2.0 * (p < 0.5 ? 4.0 * p - 1.0 : 3.0 - 4.0 * p) +
           0.25 * (2.0 * p - 1.0);
    }
    x[i] = (float)(0.16 * exp(-2.88 * s) * v);
  }
}

static const double kChordC[3] = {261.625565, 329.627557, 391.995436};
static const double kChordAm[3] = {220.0, 261.625565, 329.627557};

/* The worker names an input's chord at every device rate, each input's on
 * its own, and keeps it through silence. What it is handed is never loud or
 * broken enough to trouble it. */
static void test_chords_inputs_at_every_rate(void) {
  printf("test_chords_inputs_at_every_rate\n");
  const int rates[5] = {32000, 44100, 48000, 96000, 192000};
  for (int ri = 0; ri < 5; ++ri) {
    const int sr = rates[ri], part = sr / 100;
    le_chords* c = le_chords_create(sr);
    CHECK(c != NULL);
    float a[1920], b[1920], bad[1920];
    for (int i = 0; i < part; ++i) {
      bad[i] = i % 3 == 0 ? NAN : i % 3 == 1 ? INFINITY : -1e30f;
    }
    uint64_t at = 0, bt = 0;
    int tries = 0;
    for (; tries < 2000; ++tries) {
      chord_tone(a, part, kChordC, sr, &at);
      chord_tone(b, part, kChordAm, sr, &bt);
      le_chords_push(c, 0, a, 1, 1.0f, part);
      le_chords_push(c, 2, b, 1, 0.5f, part);
      le_chords_push(c, 3, bad, 1, 1.0f, part);
      ana_sleep_us(5000);
      const uint32_t now = le_chords_now(c);
      if (le_chord_of(now, 0) == CHORD_MAJ(3) &&
          le_chord_of(now, 2) == CHORD_MIN(0)) {
        break;
      }
    }
    printf("  %d Hz: %.2f s of sound\n", sr, (tries + 1) * 0.01);
    CHECK(tries < 2000);
    memset(a, 0, sizeof a);
    for (int i = 0; i < 100; ++i) {
      le_chords_push(c, 0, a, 1, 1.0f, part);
      ana_sleep_us(1000);
    }
    CHECK(le_chord_of(le_chords_now(c), 0) == CHORD_MAJ(3));
    CHECK(le_chord_of(le_chords_now(c), 1) == 0); /* never fed */
    le_chords_destroy(c);
  }
}

/* An engine whose input 1 is monitored through a Harmonizer. */
static le_engine* chord_engine(float mode, int source) {
  le_engine* e = le_engine_create();
  le_engine_configure(e, 48000, 2, 2, 1000);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 0, 1) == LE_OK);
  le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_HARMONIZER);
  le_engine_set_monitor_input_fx_param(e, 0, 0, 0, mode);
  le_engine_set_monitor_input_fx_param(
      e, 0, 0, 26, (float)source / (float)(LE_CHORD_SOURCES - 1));
  le_engine_set_monitor_input_fx_count(e, 0, 1);
  return e;
}

/* [blocks] blocks of a sung A with an A minor chord on input 2. */
static void chord_engine_run(le_engine* e, int blocks, uint64_t* at) {
  float in[128], out[128], chord[64];
  for (int b = 0; b < blocks; ++b) {
    const uint64_t from = *at;
    chord_tone(chord, 64, kChordAm, 48000, at);
    for (int i = 0; i < 64; ++i) {
      in[2 * i] =
          0.3f * (float)sin(2.0 * M_PI * 220.0 * (double)(from + i) / 48000.0);
      in[2 * i + 1] = chord[i];
    }
    le_engine_process(e, out, in, 64);
  }
}

/* An input is heard while a Harmonizer in Auto asks for it, and only then;
 * the chains read its chord. */
static void test_chords_engine_hears_the_asked_input(void) {
  printf("test_chords_engine_hears_the_asked_input\n");
  le_engine* e = chord_engine(0.0f, 1);
  uint64_t at = 0;
  int tries = 0;
  for (; tries < 2000; ++tries) {
    chord_engine_run(e, 8, &at);
    if (le_chord_of(e->fx_tempo.chords, 1) == CHORD_MIN(0)) break;
    ana_sleep_us(5000);
  }
  CHECK(tries < 2000);
  CHECK(atomic_load(&e->a_chords_asked) == 2u);
  CHECK(e->fx_tempo.chords == (uint32_t)CHORD_MIN(0) << LE_CHORD_BITS);
  /* Scale asks for none; the chord stays for when Auto is back. */
  le_engine_set_monitor_input_fx_param(e, 0, 0, 0, 1.0f);
  chord_engine_run(e, 8, &at);
  CHECK(atomic_load(&e->a_chords_asked) == 0u);
  CHECK(le_chord_of(e->fx_tempo.chords, 1) == CHORD_MIN(0));
  le_engine_destroy(e);
}

/* Notes on a MIDI port reach the chains in the block that drains them, and a
 * capture logs the chords at the arm and at every change after it. */
static void test_chords_engine_midi_and_its_log(void) {
  printf("test_chords_engine_midi_and_its_log\n");
  le_engine* e = chord_engine(0.0f, LE_CHORD_MIDI);
  char path[600];
  snprintf(path, sizeof(path), "%s/events.log", perf_test_dir());
  remove(path);
  mi_fake_capture c;
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 2) == LE_OK);
  static const uint8_t kC[3] = {60, 64, 67}, kFm[3] = {53, 56, 60};
  uint64_t at = 0;
  for (int i = 0; i < 3; ++i) {
    CHECK(le_midi_sink_push(&c.sink, 0x90, kC[i], 100, 1000000000ull) == 1);
  }
  chord_engine_run(e, 1, &at);
  CHECK(le_chord_of(e->fx_tempo.chords, LE_CHORD_MIDI) == CHORD_MAJ(3));
  CHECK(atomic_load(&e->a_chords_asked) == 1u << LE_CHORD_MIDI);
  CHECK(perf_arm_dir(e, perf_test_dir()) == LE_OK);
  chord_engine_run(e, 4, &at);
  for (int i = 0; i < 3; ++i) {
    CHECK(le_midi_sink_push(&c.sink, 0x80, kC[i], 0, 1000000000ull) == 1);
  }
  chord_engine_run(e, 4, &at);
  CHECK(le_chord_of(e->fx_tempo.chords, LE_CHORD_MIDI) == CHORD_MAJ(3));
  for (int i = 0; i < 3; ++i) {
    CHECK(le_midi_sink_push(&c.sink, 0x90, kFm[i], 100, 1000000000ull) == 1);
  }
  chord_engine_run(e, 4, &at);
  CHECK(le_chord_of(e->fx_tempo.chords, LE_CHORD_MIDI) == CHORD_MIN(8));
  /* The device goes with its keys down: the chord stays. */
  CHECK(le_engine_detach_midi_input(e, 2) == LE_OK);
  chord_engine_run(e, 4, &at);
  CHECK(le_chord_of(e->fx_tempo.chords, LE_CHORD_MIDI) == CHORD_MIN(8));
  CHECK(le_perf_disarm(e) == LE_OK);

  static unsigned char buf[65536];
  const size_t n = read_binary_file_for_test(path, buf, sizeof(buf));
  const size_t count = log_entry_count(n);
  le_perf_log_entry got[4];
  int k = 0, from = 0;
  while (k < 4 && (from = find_log_entry(buf, count, from, LE_PLOG_FX_CHORDS,
                                         &got[k])) >= 0) {
    ++k;
    ++from;
  }
  CHECK(k == 2);
  if (k == 2) {
    const int shift = LE_CHORD_BITS * LE_CHORD_MIDI;
    CHECK(got[0].cmd.arg_i == CHORD_MAJ(3) << shift);
    CHECK(got[1].cmd.arg_i == CHORD_MIN(8) << shift);
    CHECK(got[1].frame == got[0].frame + 8 * 64);
  }
  le_engine_destroy(e);
}

/* A render sings on the chords the log holds: a sung A over A major, then
 * over F minor, whose notes nearest above it are C and F. */
static void test_chords_render_replays_the_log(void) {
  printf("test_chords_render_replays_the_log\n");
  const char* dir = render_test_dir("wet-harm-chords");
  const int32_t sr = 48000, loop_len = 4800, capture = 96000;
  char at[700];
  snprintf(at, sizeof(at), "%s/loops", dir);
  test_render_mkdir(at);
  static float base[4800];
  for (int i = 0; i < loop_len; ++i) {
    base[i] = 0.3f * (float)sin(2.0 * M_PI * 220.0 * i / sr);
  }
  snprintf(at, sizeof(at), "%s/loops/track1-lane0.wav", dir);
  test_write_wav_mono(at, base, loop_len, sr);
  float p[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_HARMONIZER, p);
  p[0] = 0.0f;
  p[13] = p[14] = 2.0f / 6.0f; /* the chord note above, and the next */
  p[20] = p[21] = 1.0f / 6.0f;
  p[26] = 1.0f;
  char params[700];
  int len = 0;
  for (int i = 0; i < 27; ++i) {
    len += snprintf(params + len, sizeof(params) - (size_t)len, "%s%.6f",
                    i ? ", " : "", p[i]);
  }
  char manifest[3000];
  snprintf(manifest, sizeof(manifest),
           "{\"sample_rate\": %d, \"capture_frames\": %d, "
           "\"armSnapshot\": {\"followOutput\": false, \"captureMask\": 1, "
           "\"masterGain\": 1.0, \"limiterOn\": false, "
           "\"limiterCeiling\": 0.99, \"tracks\": [{\"channel\": 1, "
           "\"volume\": 1.0, \"muted\": false, \"lanes\": [{\"lane\": 0, "
           "\"deferred\": false, \"pcmRef\": \"loops/track1-lane0.wav\", "
           "\"effects\": [{\"type\": %d, \"enabled\": true, "
           "\"params\": [%s]}]}]}]}, "
           "\"disarmSnapshot\": {\"tracks\": []}, \"layers\": []}",
           sr, capture, LE_FX_HARMONIZER, params);
  test_write_manifest(dir, manifest);
  snprintf(at, sizeof(at), "%s/events.log", dir);
  FILE* lf = fopen(at, "wb");
  CHECK(lf != NULL);
  if (lf != NULL) {
    test_write_log_header(lf, sr, LE_TEST_EVENTS_VERSION);
    test_write_log_entry(
        lf, 48000,
        (le_command){.code = LE_PLOG_FX_CHORDS,
                     .arg_i = CHORD_MIN(8) << (LE_CHORD_BITS * LE_CHORD_MIDI)});
    fclose(lf);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 20000);
  int32_t done = 0;
  CHECK(le_perf_render_poll(e, &done, NULL, NULL) == LE_OK);
  CHECK(done == 1);
  static float wet[96000];
  CHECK(test_read_wet_stem(dir, 1, wet, capture) == capture);
  static const double kHz[4] = {277.182631, 329.627557, 261.625565,
                                349.228231}; /* C#, E, C, F */
  double db[2][4];
  for (int half = 0; half < 2; ++half) {
    for (int i = 0; i < 4; ++i) {
      db[half][i] = harm_tone_db(wet + 48000 * half + 24000, 24000, kHz[i], sr);
    }
    printf("  C# %.0f, E %.0f, C %.0f, F %.0f dB\n", db[half][0], db[half][1],
           db[half][2], db[half][3]);
  }
  for (int i = 0; i < 4; ++i) {
    CHECK(db[0][i] > -30.0 == (i < 2));
    CHECK(db[1][i] > -30.0 == (i >= 2));
  }
  le_engine_destroy(e);
}

static void run_chords_tests(void) {
  test_chords_detector_matches_the_reference();
  test_chords_midi_matches_the_reference();
  test_chords_midi_holds_the_last_chord();
  test_chords_inputs_at_every_rate();
  test_chords_engine_hears_the_asked_input();
  test_chords_engine_midi_and_its_log();
  test_chords_render_replays_the_log();
}
