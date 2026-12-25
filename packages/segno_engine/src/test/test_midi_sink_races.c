/*
 * test_midi_sink_races.c - concurrency tests for the native MIDI input sink
 * (#1228 Part 1; le_midi_port.h), the quiescence protocol of the instruments
 * plan review H2.
 *
 * Threads stand in for the real ones: a producer for a capture's OS MIDI
 * thread (le_midi_sink_push and le_midi_sink_mark_lost, the two bracketed
 * writers, on a struct that begins with a le_midi_sink, the
 * layout midi.c pins for struct le_midi), an audio thread running
 * le_engine_process, and the main thread as the control thread attaching,
 * moving, detaching and destroying.
 *
 *   1. Producer and audio thread run while the control thread attaches the
 *      capture to rotating ports, re-attaches it in place and detaches it,
 *      100 000 times. Exact accounting: every push that reported success is
 *      drained by the audio thread as current or stale (none lost, none
 *      double-counted), and nothing remains in any ring.
 *   2. A producer pushes while the control thread creates an engine, attaches
 *      the capture and destroys the engine, 2 000 times: destroy must wait
 *      for any push in flight, so no push ever writes a freed engine.
 *   3. Deterministic: a producer is parked inside the bracket; a detach on
 *      another thread must not return until the producer is released.
 *   4. Clock send (#1228 Part 6): the MIDI-out thread sends Segno's own clock
 *      and relays the producer's, while the control thread attaches, moves,
 *      sets, detaches and frees outputs and changes the source, 3 000 times.
 *   5. Deterministic: the MIDI-out thread is parked inside a send; a detach
 *      must not return until it is released.
 *   6. The MIDI-out thread keeps time: a clock of 120 ticks a second against
 *      audio blocks at their real pace.
 *   7. Thru (#1228 Part 7), with the real serial reader on a pseudo-terminal:
 *      every byte comes back once and in order; then the reader runs against
 *      Thru switched, the output opened and closed, and the input moved.
 *
 * All run in the plain suite (the accounting is a functional property) and
 * in the native-tests-tsan job (NATIVE_TESTS_ONLY=races
 * EXTRA_CFLAGS="-fsanitize=thread -g"), where TSAN checks that every
 * cross-thread access is the atomic the header claims. The ASAN job runs the
 * destroy race against freed memory.
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE /* posix_openpt, for le_test_pty.h */
#endif
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* The park point (le_midi_port.h): a producer can be held inside the
 * quiescence bracket, so test 3 proves unbind waits for it, every run. */
static void race_park(void);
#define LE_MIDI_SINK_TEST_PARK(sink) race_park()

#include "engine_private.h" /* le_engine (the ports, for the final check) */
#include "le_midi_out_port.h"
#include "le_midi_port.h"
#include "le_midi_backend.h"
#include "le_test_pty.h"
#include "segno_engine_api.h"

static int g_failures = 0;

#define CHECK(cond)                                      \
  do {                                                   \
    if (!(cond)) {                                       \
      printf("  FAIL: %s (line %d)\n", #cond, __LINE__); \
      g_failures++;                                      \
    }                                                    \
  } while (0)

typedef struct fake_capture {
  le_midi_sink sink; /* first, like struct le_midi */
} fake_capture;

typedef struct race_ctx {
  fake_capture capture;
  le_engine* engine;
  _Atomic int stop;
  _Atomic uint64_t pushed; /* successful pushes */
} race_ctx;

static void* producer_main(void* arg) {
  race_ctx* c = (race_ctx*)arg;
  uint64_t t = 0;
  while (!atomic_load_explicit(&c->stop, memory_order_acquire)) {
    if (le_midi_sink_push(&c->capture.sink, 0xF8, 0, 0, ++t)) {
      atomic_fetch_add_explicit(&c->pushed, 1u, memory_order_relaxed);
    }
    /* The other bracketed writer: every write a MIDI thread makes into
     * engine memory (the lost mark here; the clock relay and Thru rings
     * in tests 4 and 7) sits inside the same enter/leave bracket as the push. */
    if ((t & 63u) == 0u) le_midi_sink_mark_lost(&c->capture.sink);
  }
  return NULL;
}

/* Spins until the producer has completed another successful push, so each
 * phase races a producer that is really writing. Bounded. */
static void wait_for_push(race_ctx* c) {
  const uint64_t before = atomic_load(&c->pushed);
  for (long spin = 0; spin < 50000000L && atomic_load(&c->pushed) == before;
       ++spin) {
  }
}

static void* audio_main(void* arg) {
  race_ctx* c = (race_ctx*)arg;
  float in[32] = {0}, out[32];
  while (!atomic_load_explicit(&c->stop, memory_order_acquire)) {
    le_engine_process(c->engine, out, in, 32);
  }
  return NULL;
}

static void test_attach_detach_against_producer_and_audio(void) {
  printf("test_attach_detach_against_producer_and_audio\n");
  static race_ctx c;
  memset(&c, 0, sizeof(c));
  c.engine = le_engine_create();
  CHECK(c.engine != NULL);
  le_engine_configure(c.engine, 48000, 1, 1, 1000);
  pthread_t producer, audio;
  pthread_create(&producer, NULL, producer_main, &c);
  pthread_create(&audio, NULL, audio_main, &c);
  le_midi* m = (le_midi*)(void*)&c.capture;
  /* Each round of four: attach to a port, re-attach in place (a new
   * generation), move to another port, detach that port. */
  for (int i = 0; i < 100000; ++i) {
    const int port = (i / 4) % LE_MAX_MIDI_PORTS;
    const int other = (port + 3) % LE_MAX_MIDI_PORTS;
    switch (i % 4) {
      case 0:
      case 1: le_engine_attach_midi_input(c.engine, m, port); break;
      case 2: le_engine_attach_midi_input(c.engine, m, other); break;
      default: le_engine_detach_midi_input(c.engine, other); break;
    }
    if (i % 1000 < 3) wait_for_push(&c);
  }
  atomic_store_explicit(&c.stop, 1, memory_order_release);
  pthread_join(producer, NULL);
  pthread_join(audio, NULL);
  /* One more block on this thread drains what the audio thread left. */
  float in[32] = {0}, out[32];
  le_engine_process(c.engine, out, in, 32);
  le_snapshot s;
  memset(&s, 0, sizeof(s));
  le_engine_get_snapshot(c.engine, &s);
  const uint64_t pushed = atomic_load(&c.pushed);
  CHECK(pushed > 0);
  CHECK((uint64_t)s.midi_in_events + (uint64_t)s.midi_in_stale == pushed);
  for (int p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
    CHECK(atomic_load(&c.engine->midi_ports[p].tail) ==
          atomic_load(&c.engine->midi_ports[p].head));
  }
  printf("  pushed %llu, current %u, stale %u, overflow blocks %u\n",
         (unsigned long long)pushed, s.midi_in_events, s.midi_in_stale,
         s.midi_in_overflows);
  le_engine_destroy(c.engine);
}

static void test_destroy_against_producer(void) {
  printf("test_destroy_against_producer\n");
  static race_ctx c;
  memset(&c, 0, sizeof(c));
  pthread_t producer;
  pthread_create(&producer, NULL, producer_main, &c);
  le_midi* m = (le_midi*)(void*)&c.capture;
  for (int i = 0; i < 2000; ++i) {
    le_engine* e = le_engine_create();
    CHECK(e != NULL);
    le_engine_attach_midi_input(e, m, i % LE_MAX_MIDI_PORTS);
    /* Destroy only once the producer is demonstrably writing this engine. */
    wait_for_push(&c);
    le_engine_destroy(e);
    CHECK(atomic_load_explicit(&c.capture.sink.port, memory_order_acquire) ==
          NULL);
  }
  atomic_store_explicit(&c.stop, 1, memory_order_release);
  pthread_join(producer, NULL);
  CHECK(atomic_load(&c.pushed) > 0);
}

static _Atomic int g_park_armed, g_parked, g_release;

static void race_park(void) {
  if (!atomic_exchange(&g_park_armed, 0)) return;
  atomic_store(&g_parked, 1);
  while (!atomic_load(&g_release)) sched_yield();
}

typedef struct park_ctx {
  le_engine* engine;
  fake_capture capture;
  _Atomic int push_result;
  _Atomic int detached;
} park_ctx;

static void* park_producer(void* arg) {
  park_ctx* c = (park_ctx*)arg;
  atomic_store(&c->push_result,
               le_midi_sink_push(&c->capture.sink, 0xF8, 0, 0, 1));
  return NULL;
}

static void* park_detacher(void* arg) {
  park_ctx* c = (park_ctx*)arg;
  le_engine_detach_midi_input(c->engine, 0);
  atomic_store(&c->detached, 1);
  return NULL;
}

static void test_detach_waits_for_parked_producer(void) {
  printf("test_detach_waits_for_parked_producer\n");
  static park_ctx c;
  memset(&c, 0, sizeof(c));
  c.engine = le_engine_create();
  le_engine_attach_midi_input(c.engine, (le_midi*)(void*)&c.capture, 0);
  atomic_store(&g_parked, 0);
  atomic_store(&g_release, 0);
  atomic_store(&g_park_armed, 1);
  pthread_t producer, detacher;
  pthread_create(&producer, NULL, park_producer, &c);
  while (!atomic_load(&g_parked)) sched_yield();
  pthread_create(&detacher, NULL, park_detacher, &c);
  const struct timespec wait = {0, 20000000}; /* 20 ms */
  nanosleep(&wait, NULL);
  CHECK(atomic_load(&c.detached) == 0); /* still waiting for the producer */
  atomic_store(&g_release, 1);
  pthread_join(producer, NULL);
  pthread_join(detacher, NULL);
  CHECK(atomic_load(&c.detached) == 1);
  CHECK(atomic_load(&c.push_result) == 1); /* it was bound when it entered */
  CHECK(atomic_load(&c.capture.sink.port) == NULL);
  le_engine_destroy(c.engine);
}

/* ---- 4: outputs against the MIDI-out thread ---- */

typedef struct fake_out {
  le_midi_out_port port; /* first, like struct le_midi_out */
  /* Written by the MIDI-out thread alone while attached, read by the control
   * thread after the detach: a plain int, so TSAN sees a send that comes
   * after it. */
  int bytes;
  uint8_t last_transport;
} fake_out;

static int32_t fake_send(le_midi_out_port* p, const uint8_t* data,
                         int32_t len) {
  fake_out* o = (fake_out*)(void*)p;
  o->bytes += len;
  if (data[0] == 0xFA || data[0] == 0xFC) o->last_transport = data[0];
  return LE_OK;
}

static fake_out* fake_out_open(const char* device) {
  fake_out* o = (fake_out*)calloc(1, sizeof(*o));
  o->port.send = fake_send;
  strcpy(o->port.device, device);
  return o;
}

/* An engine with a loop of a beat at 300 BPM that plays. */
static le_engine* clock_engine(void) {
  static float pcm[9600];
  le_engine* e = le_engine_create();
  le_engine_configure(e, 48000, 1, 1, 48000);
  CHECK(le_engine_restore_tempo(e, 300.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  CHECK(le_engine_import_track(e, 0, pcm, 9600) == LE_OK);
  CHECK(le_engine_commit_session(e, 9600, 1) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  return e;
}

static void* clock_producer_main(void* arg) {
  race_ctx* c = (race_ctx*)arg;
  static const uint8_t kinds[] = {0xFA, 0xF8, 0xF8, 0xF8, 0xF2, 0xF8, 0xFC};
  for (uint64_t i = 0;
       !atomic_load_explicit(&c->stop, memory_order_acquire); ++i) {
    (void)le_midi_sink_push(&c->capture.sink, kinds[i % 7], 0, 0, i);
    atomic_fetch_add(&c->pushed, 1);
    sched_yield();
  }
  return NULL;
}

static void test_outputs_against_the_scheduler(void) {
  printf("test_outputs_against_the_scheduler\n");
  static race_ctx c;
  memset(&c, 0, sizeof(c));
  c.engine = clock_engine();
  strcpy(c.capture.sink.device, "source");
  CHECK(le_engine_attach_midi_input(
            c.engine, (le_midi*)(void*)&c.capture, 1) == LE_OK);
  pthread_t producer, audio;
  pthread_create(&producer, NULL, clock_producer_main, &c);
  pthread_create(&audio, NULL, audio_main, &c);
  fake_out* o[3] = {NULL, NULL, NULL};
  long bytes = 0;
  int owed = 0;
  /* A fast machine is through 3000 rounds in 10 ms, before any clock is due:
   * it goes on until an output was sent some. */
  const uint64_t limit = le_now_ns() + 10000000000ull;
  for (int i = 0; i < 3000 || (bytes == 0 && le_now_ns() < limit); ++i) {
    const int s = i % 3;
    if (o[s] != NULL) {
      CHECK(le_engine_detach_midi_out(c.engine, s) == LE_OK);
      bytes += o[s]->bytes;
      /* Never left started, but for the source itself: Segno may have started
       * it before it followed it, and then sends it nothing, not even Stop. */
      owed += s != 0 && o[s]->last_transport == 0xFA;
      free(o[s]);
    }
    o[s] = fake_out_open(s == 0 ? "source" : "other");
    CHECK(le_engine_set_clock_output(c.engine, s, i % 5 != 0, i % 4 != 0,
                                     i % 21 - 10) == LE_OK);
    CHECK(le_engine_attach_midi_out(c.engine, s, (le_midi_out*)(void*)o[s]) ==
          LE_OK);
    /* Clock off and on again under it; Play/Stop stays as it was. */
    CHECK(le_engine_set_clock_output(c.engine, (s + 1) % 3, i % 7 != 0,
                                     (i + 2) % 4 != 0 && i > 2, 0) == LE_OK);
    if (i % 50 == 0) {
      CHECK(le_engine_set_clock_sync(c.engine, i % 100 ? 1 : -1, 0, 0) ==
            LE_OK);
    }
    if (i % 10 == 0) {
      wait_for_push(&c);
    }
    if (i % 300 == 0) { /* the last one off ends the thread */
      for (int k = 0; k < 3; ++k) {
        CHECK(le_engine_detach_midi_out(c.engine, k) == LE_OK);
        free(o[k]);
        o[k] = NULL;
      }
    }
  }
  CHECK(bytes > 0);
  CHECK(owed == 0);
  /* Destroyed with outputs and the capture still attached. */
  atomic_store(&c.stop, 1);
  pthread_join(audio, NULL);
  pthread_join(producer, NULL);
  le_engine_destroy(c.engine);
  for (int k = 0; k < 3; ++k) {
    CHECK(o[k] == NULL || o[k]->port.detach == NULL);
    free(o[k]);
  }
}

/* ---- 5: a detach waits for the send in progress ---- */

static _Atomic int g_send_parked, g_send_release;

static int32_t parked_send(le_midi_out_port* p, const uint8_t* data,
                           int32_t len) {
  if (!atomic_exchange(&g_send_parked, 1)) {
    while (!atomic_load(&g_send_release)) sched_yield();
  }
  return fake_send(p, data, len);
}

static void* out_detacher(void* arg) {
  park_ctx* c = (park_ctx*)arg;
  le_engine_detach_midi_out(c->engine, 0);
  atomic_store(&c->detached, 1);
  return NULL;
}

static void test_detach_waits_for_a_send(void) {
  printf("test_detach_waits_for_a_send\n");
  static park_ctx c;
  memset(&c, 0, sizeof(c));
  c.engine = clock_engine();
  fake_out* o = fake_out_open("other");
  o->port.send = parked_send;
  CHECK(le_engine_set_clock_output(c.engine, 0, 1, 1, 0) == LE_OK);
  CHECK(le_engine_attach_midi_out(c.engine, 0, (le_midi_out*)(void*)o) ==
        LE_OK);
  float in[32] = {0}, out[32];
  while (!atomic_load(&g_send_parked)) {
    le_engine_process(c.engine, out, in, 32);
    sched_yield();
  }
  pthread_t detacher;
  pthread_create(&detacher, NULL, out_detacher, &c);
  const struct timespec ms20 = {0, 20000000};
  nanosleep(&ms20, NULL);
  CHECK(!atomic_load(&c.detached));
  atomic_store(&g_send_release, 1);
  pthread_join(detacher, NULL);
  CHECK(atomic_load(&c.detached));
  free(o);
  le_engine_destroy(c.engine);
}

/* ---- 6: the real clock ---- */

static void test_scheduler_keeps_time(void) {
  printf("test_scheduler_keeps_time\n");
  le_engine* e = clock_engine();
  fake_out* o = fake_out_open("other");
  CHECK(le_engine_set_clock_output(e, 0, 1, 0, 0) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 0, (le_midi_out*)(void*)o) == LE_OK);
  float in[480] = {0}, out[480];
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  const struct timespec ms10 = {0, 10000000};
  for (int i = 0; i < 50; ++i) { /* blocks of 10 ms */
    le_engine_process(e, out, in, 480);
    nanosleep(&ms10, NULL);
  }
  clock_gettime(CLOCK_MONOTONIC, &b);
  CHECK(le_engine_detach_midi_out(e, 0) == LE_OK);
  const double s = (double)(b.tv_sec - a.tv_sec) +
                   (double)(b.tv_nsec - a.tv_nsec) / 1e9;
  printf("  %d ticks in %.3f s\n", o->bytes, s);
  /* A busy machine stretches the sleeps, and the loop with them: the ticks
   * are the loop's, 60 in the 0.5 s that it plays, never one for every time
   * the thread looks. */
  CHECK(o->bytes >= 40 && o->bytes <= (int)(s * 120.0) + 2);
  free(o);
  le_engine_destroy(e);
}

/* ---- 7: Thru ---- */

/* midi.c is linked with the serial backend alone. */
const le_midi_backend* le_midi_apple_backend(void) { return NULL; }
const le_midi_backend* le_midi_linux_backend(void) { return NULL; }
const le_midi_out_backend* le_midi_apple_out_backend(void) { return NULL; }
const le_midi_out_backend* le_midi_linux_out_backend(void) { return NULL; }

static void no_message(uint8_t s, uint8_t a, uint8_t b, uint64_t t) {
  (void)s, (void)a, (void)b, (void)t;
}

typedef struct cable {
  test_pty pty;
  _Atomic int stop;
} cable;

/* A keyboard at the far end: notes in running status, clocks among them. */
static void* cable_main(void* arg) {
  cable* c = (cable*)arg;
  const struct timespec us200 = {0, 200000};
  for (int i = 0; !atomic_load(&c->stop); ++i) {
    const uint8_t b[] = {0x90, (uint8_t)(i & 0x7F), 0xF8, 100,
                         (uint8_t)(i & 0x7F), 0};
    if (write(c->pty.far, b, sizeof(b)) != (ssize_t)sizeof(b)) break;
    uint8_t back[256];
    (void)test_pty_read(&c->pty, back, sizeof(back), 0);
    nanosleep(&us200, NULL);
  }
  return NULL;
}

static void test_thru_on_a_serial_port(void) {
  printf("test_thru_on_a_serial_port\n");
  static race_ctx c;
  static cable k;
  memset(&c, 0, sizeof(c));
  memset(&k, 0, sizeof(k));
  c.engine = clock_engine();
  CHECK(test_pty_open(&k.pty));
  CHECK(le_midi_set_serial_port(k.pty.path) == LE_OK);
  char id[256];
  snprintf(id, sizeof(id), "din:%s", k.pty.path);
  le_midi* in = le_midi_create();
  le_midi_out* out = le_midi_out_create();
  CHECK(le_midi_open(in, id, no_message) == LE_OK);
  CHECK(le_midi_out_open(out, id) == LE_OK);
  CHECK(le_engine_attach_midi_input(c.engine, in, 0) == LE_OK);
  CHECK(le_engine_set_midi_thru(c.engine, 0, 1) == LE_OK);
  CHECK(le_engine_set_clock_output(c.engine, 0, 1, 1, 0) == LE_OK);
  CHECK(le_engine_attach_midi_out(c.engine, 0, out) == LE_OK);
  fake_out* usb = fake_out_open("usb");
  CHECK(le_engine_set_clock_output(c.engine, 1, 1, 1, 0) == LE_OK);
  CHECK(le_engine_attach_midi_out(c.engine, 1, (le_midi_out*)(void*)usb) ==
        LE_OK);
  pthread_t audio, keys;
  pthread_create(&audio, NULL, audio_main, &c);
  int bad = 0;
  for (int i = 0; i < 500; ++i) {
    uint8_t b[] = {0x90, (uint8_t)(i & 0x7F), 0xF8, 100, 0xF0, 1, 0xF7};
    uint8_t back[sizeof(b)];
    CHECK(write(k.pty.far, b, sizeof(b)) == (ssize_t)sizeof(b));
    bad += test_pty_read(&k.pty, back, sizeof(back), 2000) != sizeof(b) ||
           memcmp(b, back, sizeof(b)) != 0;
  }
  CHECK(bad == 0);
  uint8_t more[8];
  CHECK(test_pty_read(&k.pty, more, sizeof(more), 20) == 0);

  pthread_create(&keys, NULL, cable_main, &k);
  for (int i = 0; i < 1000; ++i) {
    const struct timespec us100 = {0, 100000};
    nanosleep(&us100, NULL);
    CHECK(le_engine_set_midi_thru(c.engine, 0, i % 3 != 0) == LE_OK);
    if (i % 5 == 0) CHECK(le_midi_out_open(out, id) == LE_OK);
    if (i % 5 < 2) {
      CHECK(le_engine_attach_midi_out(c.engine, i % 2 ? 0 : 2, out) == LE_OK);
    }
    if (i % 7 == 0) {
      CHECK(le_engine_attach_midi_input(c.engine, in, i % 4) == LE_OK);
    }
    if (i % 50 == 0) {
      CHECK(le_midi_open(in, id, no_message) == LE_OK);
      CHECK(le_engine_attach_midi_input(c.engine, in, 0) == LE_OK);
    }
  }
  /* The input closed, then the engine gone, under the reader. */
  le_midi_destroy(in);
  in = le_midi_create();
  CHECK(le_midi_open(in, id, no_message) == LE_OK);
  CHECK(le_engine_attach_midi_input(c.engine, in, 0) == LE_OK);
  atomic_store(&c.stop, 1);
  pthread_join(audio, NULL);
  le_engine_destroy(c.engine);
  CHECK(usb->bytes > 0);
  free(usb);
  atomic_store(&k.stop, 1);
  pthread_join(keys, NULL);
  le_midi_destroy(in);
  le_midi_out_destroy(out);
  test_pty_close(&k.pty);
}

int main(void) {
  test_attach_detach_against_producer_and_audio();
  test_destroy_against_producer();
  test_detach_waits_for_parked_producer();
  test_outputs_against_the_scheduler();
  test_detach_waits_for_a_send();
  test_scheduler_keeps_time();
  test_thru_on_a_serial_port();
  if (g_failures == 0) {
    printf("ALL PASSED\n");
    return 0;
  }
  printf("%d CHECK(S) FAILED\n", g_failures);
  return 1;
}
