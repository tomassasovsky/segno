/* Instrument note rings across two threads (#1197 Part 2a, PR #1234 review
 * M1): a control thread posts note-on/note-off pairs while an audio thread
 * drains in a hot loop. Each pair is posted the moment the note-on ring is
 * empty, so the drain often peeks the note ring just before the pair lands
 * and the release ring just after: without the published high-water mark it
 * applies the note-off before its own note-on, and the voice stays held
 * forever. Every origin gets its release, so any voice still HELD at the end
 * is a stuck note.
 *
 * The second scenario (#1197 Part 2c) runs MIDI routing for real: a MIDI
 * thread pushes Note On/Note Off pairs into a capture's sink, the audio
 * thread runs le_engine_process, and the control thread republishes the
 * route tables (moving the range and the channel, adding and removing a
 * remap) and, in the second half, re-attaches the capture. Every Note On is followed by its Note
 * Off or by a loss, so no MIDI voice may stay held, and TSAN checks the
 * route-table handover.
 *
 * The third (#1814) starts and stops the callback over and over, each start
 * after a publish made while stopped, and publishes again as the first block
 * runs: TSAN checks that publish waits for the block to leave the table it
 * held.
 *
 * Built by run_native_tests.sh in every configuration, including the
 * ThreadSanitizer job (fewer iterations there).
 *
 * The fourth hands Operator's user waves over: the control thread changes
 * one harmonic at a time, so each change builds a wave on that thread,
 * while the audio thread plays a held note on that wave. TSAN checks that
 * no set is written while the callback plays it, and at the end the set
 * played is the wave of the last values.
 *
 * The fifth (SEG-341) floods a small notes' room while the control thread
 * changes the room, the sounds, a rack and the MIDI port.
 *
 * The sixth (SEG-341) plays every device and every effect twice, in the
 * chains of a rack that the callback and two workers play at the same time,
 * with arpeggios among them, while the control thread plays notes and hands
 * the rack over anew: TSAN checks that no two of them share anything. */
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "engine_instruments.h"
#include "engine_private.h"
#include "instrument_budget.h"
#include "operator_voice.h"
#include "le_midi_port.h"
#include "segno_engine_api.h"
#include "synth_voice.h"

#if defined(__SANITIZE_THREAD__)
#define RACE_TSAN 1
#elif defined(__has_feature)
#if __has_feature(thread_sanitizer)
#define RACE_TSAN 1
#endif
#endif
#ifdef RACE_TSAN
#define RACE_PAIRS 20000
#define ROUTE_PUBLISHES 2000
#define USER_WAVE_SETS 300
#else
#define RACE_PAIRS 300000
#define ROUTE_PUBLISHES 40000
#define USER_WAVE_SETS 3000
#endif

static le_engine* g_engine;
static atomic_int g_done;

static int note_ring_empty(le_engine* e) {
  return atomic_load_explicit(&e->inst_ring.head, memory_order_acquire) ==
         atomic_load_explicit(&e->inst_ring.tail, memory_order_acquire);
}

static void* producer(void* arg) {
  (void)arg;
  for (uint32_t o = 1; o <= RACE_PAIRS; ++o) {
    while (!note_ring_empty(g_engine)) {
    }
    while (le_engine_instrument_note_on(g_engine, 0, o, 60, 100) != LE_OK) {
    }
    while (le_engine_instrument_note_off(g_engine, o) != LE_OK) {
    }
  }
  atomic_store(&g_done, 1);
  return NULL;
}

static void* consumer(void* arg) {
  (void)arg;
  while (!atomic_load(&g_done)) le_instruments_block(g_engine, 0);
  return NULL;
}

static int rings_scenario(void) {
  g_engine = le_engine_create();
  if (g_engine == NULL ||
      le_engine_configure(g_engine, 48000, 2, 2, 48000) != LE_OK ||
      le_engine_set_instrument(g_engine, 0, le_synth_patch_find("pad"), NULL) != LE_OK) {
    printf("FAIL: setup\n");
    return 1;
  }
  le_instruments_block(g_engine, 0); /* apply the patch */
  le_synth* s = (le_synth*)g_engine->synth;
  le_synth_set_voice_limit(s, LE_SYNTH_MAX_VOICES);
  pthread_t p, c;
  pthread_create(&c, NULL, consumer, NULL);
  pthread_create(&p, NULL, producer, NULL);
  pthread_join(p, NULL);
  pthread_join(c, NULL);
  for (int k = 0; k < 8; ++k) le_instruments_block(g_engine, 0); /* drain */
  int held = 0;
  for (int i = 0; i < s->voice_count; ++i) held += s->voices[i].state == 1;
  printf("instrument rings: %d pairs, %d stuck notes\n", RACE_PAIRS, held);
  le_engine_destroy(g_engine);
  if (held != 0) {
    printf("FAIL: a note-off was applied before its own note-on\n");
    return 1;
  }
  return 0;
}

/* ---- MIDI routing against route publishes and re-attaches ---- */

typedef struct route_capture {
  le_midi_sink sink; /* first, like struct le_midi */
} route_capture;

static route_capture g_capture;
static atomic_int g_stop;
static atomic_ullong g_pairs;

static void* midi_main(void* arg) {
  (void)arg;
  uint64_t t = 0;
  uint8_t note = 0;
  while (!atomic_load(&g_stop)) {
    note = (uint8_t)((note + 7u) & 0x7Fu);
    const uint8_t ch = (uint8_t)(note & 1u);
    if (!le_midi_sink_push(&g_capture.sink, (uint8_t)(0x90u | ch), note, 100, ++t)) {
      continue;
    }
    /* Its Note Off: pushed, or lost to a full ring (a loss the drain
     * answers by releasing the port's notes), or the capture moved. */
    for (int tries = 0; tries < 1000; ++tries) {
      if (le_midi_sink_push(&g_capture.sink, (uint8_t)(0x80u | ch), note, 0, ++t)) {
        break;
      }
    }
    atomic_fetch_add_explicit(&g_pairs, 1u, memory_order_relaxed);
  }
  return NULL;
}

static void* audio_main(void* arg) {
  (void)arg;
  float in[64] = {0}, out[64];
  while (!atomic_load(&g_stop)) le_engine_process(g_engine, out, in, 32);
  return NULL;
}

static int routing_scenario(void) {
  memset(&g_capture, 0, sizeof(g_capture));
  g_engine = le_engine_create();
  if (g_engine == NULL ||
      le_engine_configure(g_engine, 48000, 2, 2, 48000) != LE_OK ||
      le_engine_set_instrument(g_engine, 0, le_synth_patch_find("pad"), NULL) != LE_OK ||
      le_engine_set_instrument(g_engine, 1, le_synth_patch_find("keys"), NULL) != LE_OK) {
    printf("FAIL: routing setup\n");
    return 1;
  }
  le_midi* m = (le_midi*)(void*)&g_capture;
  le_engine_attach_midi_input(g_engine, m, 2);
  le_inst_routes r;
  memset(&r, 0, sizeof(r));
  for (int k = 0; k < 2; ++k) {
    r.inst[k].midi_enabled = 1;
    r.inst[k].port = 2;
    r.inst[k].high = 127;
  }
  le_engine_set_instrument_routes(g_engine, &r);
  /* The callback is now the only reader of the tables, as when started. */
  atomic_store(&g_engine->a_running, 1);
  pthread_t midi, audio;
  pthread_create(&audio, NULL, audio_main, NULL);
  pthread_create(&midi, NULL, midi_main, NULL);
  int published = 0, refused = 0;
  for (int i = 0; published < ROUTE_PUBLISHES; ++i) {
    r.inst[0].low = (int32_t)(i % 64);
    r.inst[0].channel = i % 3;
    r.inst[1].midi_enabled = (i & 4) == 0;
    r.inst[1].remap_count = i & 1;
    r.inst[1].remaps[0] = (le_inst_remap){2, 0, LE_INST_REMAP_NOTE, (uint8_t)(i & 0x7F), 2, {40, 47}};
    const int32_t rc = le_engine_set_instrument_routes(g_engine, &r);
    if (rc == LE_OK) {
      ++published;
    } else if (rc == LE_ERR_NOT_READY) {
      ++refused;
    } else {
      printf("FAIL: route publish returned %d\n", rc);
      atomic_store(&g_stop, 1);
      break;
    }
    /* Rebinds only in the second half: an attach is a seq_cst handover the
     * MIDI thread then carries to the audio thread, which would hide a
     * missing release on the table flip in the first half from TSAN. */
    if (published >= ROUTE_PUBLISHES / 2 && i % 500 == 0) {
      le_engine_attach_midi_input(g_engine, m, 2); /* rebind */
    }
  }
  atomic_store(&g_stop, 1);
  pthread_join(midi, NULL);
  pthread_join(audio, NULL);
  float in[64] = {0}, out[64];
  le_engine_process(g_engine, out, in, 32); /* drain what is left */
  le_synth* s = (le_synth*)g_engine->synth;
  int held = 0;
  for (int i = 0; i < s->voice_count; ++i) {
    held += s->voices[i].state == 1 &&
            (s->voices[i].origin & LE_INST_CONTROL_ORIGIN) == 0u;
  }
  le_snapshot snap;
  memset(&snap, 0, sizeof(snap));
  le_engine_get_snapshot(g_engine, &snap);
  printf("instrument routing: %llu pairs, %d publishes (%d not ready), %u "
         "overflow blocks, %d stuck notes\n",
         (unsigned long long)atomic_load(&g_pairs), published, refused,
         snap.midi_in_overflows, held);
  atomic_store(&g_engine->a_running, 0);
  le_engine_destroy(g_engine);
  if (atomic_load(&g_pairs) == 0 || held != 0) {
    printf("FAIL: a MIDI note stayed held under routing\n");
    return 1;
  }
  return 0;
}

/* ---- the first running publish after one made while stopped (#1814) ----
 *
 * A publish while stopped flips the live table, but the callback still holds
 * the other one until its first block, which reads it as `prev` to retire
 * moved routes. A publish right after the start must wait for that block's
 * acknowledgement: before #1814 the stopped publish claimed it, so the next
 * one took the held table and overwrote it while the first block read it.
 *
 * Each trial is a stop and start: the audio thread is parked (a real stop
 * joins the callback), the control thread publishes, marks the engine
 * running, releases the audio thread and publishes again at once. Only a
 * trial whose first block starts during that second publish shows the race,
 * so the audio thread runs the block start itself (the step that switches
 * tables) and starts it a little later each trial, sweeping three times the
 * measured length of a publish. Without the fix it reports the race on every
 * run with GCC's TSan on Linux (CI's job). Apple clang's TSan does not:
 * there a memcpy into a table never conflicts with a plain read of it. */

#ifdef RACE_TSAN
#define START_TRIALS 4000
#else
#define START_TRIALS 20000
#endif

static atomic_int g_go;     /* trial number the audio thread may run */
static atomic_int g_parked; /* last trial the audio thread finished */
static atomic_int g_halt;   /* the current trial's blocks may stop */
static int g_sweep_spins;   /* set before the audio thread starts */

static void spin(int n) {
  for (volatile int i = n; i > 0; --i) {
  }
}

static void* start_audio_main(void* arg) {
  (void)arg;
  for (int trial = 1; trial <= START_TRIALS; ++trial) {
    while (atomic_load(&g_go) < trial) {
    }
    /* Spinning orders nothing between the threads. */
    spin((int)((int64_t)g_sweep_spins * ((trial * 7919) % START_TRIALS) /
               START_TRIALS));
    while (!atomic_load(&g_halt)) le_instruments_midi_begin(g_engine);
    atomic_store(&g_parked, trial);
  }
  return NULL;
}

static uint64_t now_ns(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}

static int stopped_publish_scenario(void) {
  g_engine = le_engine_create();
  if (g_engine == NULL ||
      le_engine_configure(g_engine, 48000, 2, 2, 48000) != LE_OK ||
      le_engine_set_instrument(g_engine, 0, le_synth_patch_find("pad"), NULL) != LE_OK) {
    printf("FAIL: stopped publish setup\n");
    return 1;
  }
  le_inst_routes r;
  memset(&r, 0, sizeof(r));
  r.inst[0].midi_enabled = 1;
  r.inst[0].high = 127;
  /* Size the sweep here, sanitizer included: a publish (stopped, so it
   * always lands) against the audio thread's spin. */
  uint64_t t0 = now_ns();
  for (int i = 0; i < 1000; ++i) le_engine_set_instrument_routes(g_engine, &r);
  const uint64_t publish_ns = (now_ns() - t0) / 1000u;
  t0 = now_ns();
  spin(1000000);
  const uint64_t million_spins_ns = now_ns() - t0 + 1u;
  g_sweep_spins = (int)(3u * publish_ns * 1000000u / million_spins_ns) + 1;
  atomic_store(&g_go, 0);
  atomic_store(&g_parked, 0);
  pthread_t audio;
  pthread_create(&audio, NULL, start_audio_main, NULL);
  long long waited = 0;
  int32_t rc = LE_OK;
  int trial = 1;
  for (; trial <= START_TRIALS; ++trial) {
    /* Stopped: the callback holds the live table. Moving instrument 0's
     * port makes the first block retire it, reading the held table. */
    atomic_store(&g_engine->a_running, 0);
    r.inst[0].port = trial % 2;
    rc = le_engine_set_instrument_routes(g_engine, &r);
    if (rc != LE_OK) break;
    atomic_store(&g_engine->a_running, 1);
    atomic_store(&g_halt, 0);
    atomic_store(&g_go, trial);
    r.inst[0].channel = trial % 3;
    while ((rc = le_engine_set_instrument_routes(g_engine, &r)) ==
           LE_ERR_NOT_READY) {
      ++waited;
    }
    if (rc != LE_OK) break;
    /* Stop once the callback holds the table just published, so the next
     * trial's stopped publish again leaves it on the other one. */
    while (atomic_load(&g_engine->a_inst_routes_seen) !=
           atomic_load(&g_engine->a_inst_routes_live)) {
    }
    atomic_store(&g_halt, 1);
    while (atomic_load(&g_parked) < trial) {
    }
  }
  if (rc != LE_OK) { /* release the audio thread through every trial */
    atomic_store(&g_halt, 1);
    atomic_store(&g_go, START_TRIALS);
  }
  pthread_join(audio, NULL);
  atomic_store(&g_engine->a_running, 0);
  le_engine_destroy(g_engine);
  if (rc != LE_OK) {
    printf("FAIL: a route publish returned %d at trial %d\n", rc, trial);
    return 1;
  }
  printf("instrument publish after start: %d trials over %d spins, %lld "
         "publishes waited for the first block\n",
         START_TRIALS, g_sweep_spins, waited);
  return 0;
}

/* ---- Operator user waves built by the control thread ---- */

static int user_wave_scenario(void) {
  static float values[LE_OPERATOR_PARAMS];
  static le_operator fresh;
  for (int p = 0; p < LE_OPERATOR_PARAMS; ++p) values[p] = le_operator_default(p);
  values[LE_OPERATOR_OP(0, LE_OPERATOR_OP_WAVE)] = 22.0f;
  g_engine = le_engine_create();
  if (g_engine == NULL ||
      le_engine_configure(g_engine, 48000, 2, 2, 48000) != LE_OK ||
      le_engine_set_instrument_device(g_engine, 0, LE_INST_DEVICE_OPERATOR, values) != LE_OK ||
      le_engine_instrument_note_on(g_engine, 0, 1, 48, 127) != LE_OK) {
    printf("FAIL: user wave setup\n");
    return 1;
  }
  float in[64] = {0}, out[64];
  for (int b = 0; b < 40; ++b) le_engine_process(g_engine, out, in, 32);
  atomic_store(&g_stop, 0);
  atomic_store(&g_engine->a_running, 1);
  pthread_t audio;
  pthread_create(&audio, NULL, audio_main, NULL);
  for (int i = 0; i < USER_WAVE_SETS; ++i) {
    const int32_t p = LE_OPERATOR_OP(0, LE_OPERATOR_OP_USER_HARMONIC + i % 16);
    values[p] = (float)((i * 7) % 11) / 10.0f;
    if (le_engine_set_instrument_device_param(g_engine, 0, p, values[p]) != LE_OK) {
      printf("FAIL: user wave set %d refused\n", i);
      atomic_store(&g_stop, 1);
      pthread_join(audio, NULL);
      return 1;
    }
  }
  atomic_store(&g_stop, 1);
  pthread_join(audio, NULL);
  atomic_store(&g_engine->a_running, 0);
  le_engine_process(g_engine, out, in, 32); /* takes the last values */
  le_operator_init(&fresh, 48000);
  le_operator_set_values(&fresh, values);
  const le_operator* d =
      (const le_operator*)le_instruments_device(g_engine, LE_INST_DEVICE_OPERATOR, 0);
  const int played = memcmp(d->user_tables[0][d->user_live[0]],
                            fresh.user_tables[0][fresh.user_live[0]],
                            sizeof(float) * LE_OPERATOR_WAVE_FLOATS) == 0;
  printf("operator user waves: %d sets, %s\n", USER_WAVE_SETS,
         played ? "the last one plays" : "a stale wave plays");
  le_engine_destroy(g_engine);
  if (!played) {
    printf("FAIL: the set played is not the last values' wave\n");
    return 1;
  }
  return 0;
}

/* ---- the notes' room, with notes in the line (SEG-341) ----
 *
 * MIDI notes flood a small room, so the line always holds some, while the
 * control thread changes the room and the sounds, replaces a rack, resets an
 * instrument and unplugs the port. When the keys are up nothing is left. */

#ifdef RACE_TSAN
#define ROOM_CHANGES 600
#else
#define ROOM_CHANGES 4000
#endif

static int put_rack(int32_t slot) {
  const le_inst_range all = {0, 127, 0, 127};
  const le_inst_chain c = {.rack = -1, .device = LE_INST_DEVICE_DRIFT, .pad_note = -1,
                           .key = all, .velocity = all, .out = -1};
  return le_engine_begin_instrument_rack(g_engine, slot) == LE_OK &&
         le_engine_add_rack_chain(g_engine, slot, &c, NULL) == 0 &&
         le_engine_commit_instrument_rack(g_engine, slot) == LE_OK &&
         le_engine_set_instrument_device(g_engine, slot, LE_INST_DEVICE_RACK, NULL) == LE_OK;
}

static int room_scenario(void) {
  g_engine = le_engine_create();
  le_inst_routes r;
  memset(&r, 0, sizeof(r));
  for (int k = 0; k < 2; ++k) {
    r.inst[k].midi_enabled = 1;
    r.inst[k].port = 2;
    r.inst[k].high = 127;
  }
  memset(&g_capture, 0, sizeof(g_capture));
  le_midi* m = (le_midi*)(void*)&g_capture;
  if (g_engine == NULL || le_engine_configure(g_engine, 48000, 2, 2, 48000) != LE_OK ||
      le_engine_set_instrument_device(g_engine, 0, LE_INST_DEVICE_DRIFT, NULL) != LE_OK ||
      !put_rack(1) || le_engine_set_instrument_routes(g_engine, &r) != LE_OK ||
      le_engine_set_notes_room(g_engine, 2000) != LE_OK ||
      le_engine_attach_midi_input(g_engine, m, 2) != LE_OK) {
    printf("FAIL: notes room setup\n");
    return 1;
  }
  atomic_store(&g_stop, 0);
  atomic_store(&g_pairs, 0);
  atomic_store(&g_engine->a_running, 1);
  pthread_t audio, midi;
  pthread_create(&audio, NULL, audio_main, NULL);
  pthread_create(&midi, NULL, midi_main, NULL);
  for (int i = 0; i < ROOM_CHANGES; ++i) {
    switch (i % 6) {
      case 0: le_engine_set_notes_room(g_engine, i % 4 == 0 ? 0 : 500 + i % 3000); break;
      case 1: put_rack(1); break;
      case 2: le_engine_reset_instrument(g_engine, 0); break;
      case 3: le_engine_set_instrument(g_engine, 0, le_synth_patch_find("pad"), NULL); break;
      case 4: le_engine_set_instrument_device(g_engine, 0, LE_INST_DEVICE_DRIFT, NULL); break;
      default:
        le_engine_detach_midi_input(g_engine, 2);
        le_engine_attach_midi_input(g_engine, m, 2);
        break;
    }
    spin(2000);
  }
  le_engine_detach_midi_input(g_engine, 2);
  atomic_store(&g_stop, 1);
  pthread_join(midi, NULL);
  pthread_join(audio, NULL);
  atomic_store(&g_engine->a_running, 0);
  static float in[64], out[64];
  for (int b = 0; b < 6000; ++b) le_engine_process(g_engine, out, in, 32);
  int32_t left = le_synth_active(g_engine->synth, -1) + g_engine->inst_budget->count;
  for (int k = 0; k < 2; ++k) {
    for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      left += le_inst_devices[i].active(le_instruments_device(g_engine, le_inst_devices[i].id, k));
    }
  }
  printf("notes room: %llu pairs, %d changes, %d notes left\n",
         (unsigned long long)atomic_load(&g_pairs), ROOM_CHANGES, left);
  le_engine_destroy(g_engine);
  if (atomic_load(&g_pairs) == 0 || left != 0) {
    printf("FAIL: a note stayed in the line or held\n");
    return 1;
  }
  return 0;
}

/* ---- a rack's chains on several threads (SEG-341) ---- */

static int g_chain_failures;
#define CHECK(cond)                                      \
  do {                                                   \
    if (!(cond)) {                                       \
      printf("FAIL: %s (line %d)\n", #cond, __LINE__);   \
      ++g_chain_failures;                                \
    }                                                    \
  } while (0)
#include "rack_every.h"

#ifdef RACE_TSAN
#define CHAIN_RACKS 4
#define CHAIN_ROUNDS 300
#else
#define CHAIN_RACKS 12
#define CHAIN_ROUNDS 2000
#endif

/* Each chain beside its like, so that two threads take them together. */
static void every_twice(void) {
  CHECK(le_engine_begin_instrument_rack(g_engine, 0) == LE_OK);
  for (int32_t i = 0; i < 2 * RKE_CHAINS; ++i) {
    const int32_t at = rke_every(g_engine, 0, i / 2);
    if (i / 2 % 3 == 0) rke_arp(g_engine, 0, at, 20);
  }
  CHECK(le_engine_commit_instrument_rack(g_engine, 0) == LE_OK);
}

static int chains_scenario(void) {
  g_engine = le_engine_create();
  CHECK(le_engine_configure(g_engine, 48000, 2, 2, 48000) == LE_OK);
  CHECK(le_engine_set_fx_workers(g_engine, 2, NULL) == LE_OK);
  CHECK(le_engine_set_notes_room(g_engine, 100000000) == LE_OK); /* timed, no limit */
  every_twice();
  CHECK(le_engine_set_instrument_device(g_engine, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  atomic_store(&g_stop, 0);
  atomic_store(&g_engine->a_running, 1);
  pthread_t audio;
  pthread_create(&audio, NULL, audio_main, NULL);
  le_fx_workers_telemetry tm;
  uint64_t jobs = 0;
  for (uint32_t i = 0; i < CHAIN_RACKS; ++i) {
    if (i > 0) every_twice();
    const uint64_t from = atomic_load(&g_engine->inst_round_tm.a_rounds);
    for (uint32_t k = 0; atomic_load(&g_engine->inst_round_tm.a_rounds) < from + CHAIN_ROUNDS; ++k) {
      le_engine_instrument_note_on(g_engine, 0, 1 + k % 3, 60 + (int32_t)(k % 3), 100);
      spin(200000);
      if (k % 2 == 1) le_engine_instrument_note_off(g_engine, 1 + k % 3);
    }
  }
  atomic_store(&g_stop, 1);
  pthread_join(audio, NULL);
  atomic_store(&g_engine->a_running, 0);
  le_engine_get_fx_workers_telemetry(g_engine, &tm);
  for (int w = 0; w < 2; ++w) jobs += tm.worker[w].jobs;
  printf("chains: %llu rounds, %llu jobs on the workers, %llu on the callback\n",
         (unsigned long long)atomic_load(&g_engine->inst_round_tm.a_rounds),
         (unsigned long long)jobs,
         (unsigned long long)atomic_load(&g_engine->inst_round_tm.a_callback_jobs));
#if LE_CALLBACK_TELEMETRY /* counts the workers' jobs */
  CHECK(jobs > CHAIN_ROUNDS);
#endif
  le_engine_destroy(g_engine);
  return g_chain_failures;
}

int main(void) {
  if (rings_scenario() != 0 || routing_scenario() != 0 ||
      stopped_publish_scenario() != 0 || user_wave_scenario() != 0 ||
      room_scenario() != 0 || chains_scenario() != 0) {
    return 1;
  }
  printf("ALL PASSED\n");
  return 0;
}
