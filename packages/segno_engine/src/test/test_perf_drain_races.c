/*
 * test_perf_drain_races.c — the capture drain against a running callback
 * (#1198 Part 2), for ThreadSanitizer.
 *
 * test_engine_core.c drives the drain from a single-threaded pump, so a TSAN
 * run over it would check nothing about the threads that actually share the
 * capture: the audio callback pushing into the rings and publishing
 * a_perf_frames, the drain thread popping them and rolling parts over, and a
 * control thread reading snapshots, plus the checkpoint thread copying the
 * drain's published progress and syncing its parts (#1198 D4). This binary
 * runs them all at once on
 * the production engine (no test hooks compiled in), with parts small enough
 * that the drain seals and opens many of them mid-take, then checks that
 * every frame landed in a sealed part whose header sizes match its file.
 *
 * It also races Track start and Track stop (SEG-201) against the callback.
 *
 * It runs in the plain native suite (the functional check) and in the
 * native-tests-tsan job (NATIVE_TESTS_ONLY=races, -fsanitize=thread).
 */
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "perf_disarm.h"
#include "segno_engine_api.h"

static int g_failures = 0;
#define CHECK(c)                                                       \
  do {                                                                 \
    if (!(c)) {                                                        \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c);     \
      ++g_failures;                                                    \
    }                                                                  \
  } while (0)

#define RACE_BLOCK 256
#define RACE_BLOCKS 400
#define RACE_PART_FRAMES 4096

static le_engine* g_engine;
static _Atomic int g_audio_done;

static void sleep_ms(int ms) {
  struct timespec ts = {0, (long)ms * 1000000L};
  nanosleep(&ts, NULL);
}

/* The callback's role: real-time-paced blocks of a ramp on input 0, which is
 * monitored to both outputs and captured as its own stream. */
static void* audio_thread(void* arg) {
  (void)arg;
  float in[RACE_BLOCK * 2];
  float out[RACE_BLOCK * 2];
  for (int b = 0; b < RACE_BLOCKS; ++b) {
    for (int i = 0; i < RACE_BLOCK * 2; ++i) {
      in[i] = (float)((b * RACE_BLOCK + i / 2) % 1000) * 0.0005f;
    }
    le_engine_process(g_engine, out, in, RACE_BLOCK);
    sleep_ms(5); /* ~51 kHz: the drain keeps up, as it must on a device */
  }
  atomic_store_explicit(&g_audio_done, 1, memory_order_release);
  return NULL;
}

/* A control thread reading published capture state while both run. */
static void* control_thread(void* arg) {
  (void)arg;
  le_snapshot s;
  uint64_t last = 0;
  while (!atomic_load_explicit(&g_audio_done, memory_order_acquire)) {
    le_engine_get_snapshot(g_engine, &s);
    CHECK(s.perf_frames >= last); /* the frame clock never runs backwards */
    last = s.perf_frames;
    sleep_ms(2);
  }
  return NULL;
}

static long file_size(const char* path) {
  FILE* f = fopen(path, "rb");
  if (f == NULL) return -1;
  long n = -1;
  if (fseek(f, 0, SEEK_END) == 0) n = ftell(f);
  fclose(f);
  return n;
}

static uint32_t data_size_of(const char* path) {
  unsigned char h[84];
  FILE* f = fopen(path, "rb");
  if (f == NULL) return 0xFFFFFFFFu;
  const size_t n = fread(h, 1, sizeof(h), f);
  fclose(f);
  if (n != sizeof(h)) return 0xFFFFFFFFu;
  return (uint32_t)h[80] | ((uint32_t)h[81] << 8) | ((uint32_t)h[82] << 16) |
         ((uint32_t)h[83] << 24);
}

/* Sums the frames of every part of `stream`, checking each is sealed: its
 * header's data size equals the bytes after the header. */
static uint64_t stream_frames(const char* dir, const char* stream,
                              int channels, int* parts) {
  uint64_t frames = 0;
  *parts = 0;
  for (int index = 1;; ++index) {
    char path[800];
    snprintf(path, sizeof(path), "%s/%s-%03d.wav", dir, stream, index);
    const long size = file_size(path);
    if (size < 0) break;
    CHECK(data_size_of(path) == (uint32_t)(size - LE_PERF_PART_HEADER_BYTES));
    frames += (uint64_t)(size - LE_PERF_PART_HEADER_BYTES) /
              ((uint64_t)channels * sizeof(float));
    ++*parts;
  }
  return frames;
}

/* ---- a drop while the drain is mid-cycle (#1198 Part 3 review) ----
 *
 * The callback produces as fast as `g_fps` allows (0: unpaced) into rings
 * of one second, with the drain running beside it: near the drain's own
 * throughput the first dropped frame lands while the drain is popping. A
 * take that drops must still end on its own, while armed, as slow_storage,
 * with every stream holding exactly the frames before the drop; a take that
 * never drops keeps every frame. Which runs drop depends on the machine; the
 * invariants hold for all of them. */
static double g_fps;
static _Atomic int g_produce;

static double now_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void* paced_audio_thread(void* arg) {
  (void)arg;
  float in[RACE_BLOCK * 2];
  float out[RACE_BLOCK * 2];
  long n = 0;
  const double t0 = now_s();
  while (atomic_load_explicit(&g_produce, memory_order_acquire)) {
    if (g_fps > 0) {
      while (now_s() - t0 < (double)n / g_fps &&
             atomic_load_explicit(&g_produce, memory_order_acquire)) {
      }
    }
    for (int i = 0; i < RACE_BLOCK * 2; ++i) {
      in[i] = (float)((n + i / 2) % 1000) * 0.0005f;
    }
    le_engine_process(g_engine, out, in, RACE_BLOCK);
    n += RACE_BLOCK;
  }
  return NULL;
}

static void drop_race(double fps, int run) {
  char dir[512];
  const char* tmp = getenv("TMPDIR");
  snprintf(dir, sizeof(dir), "%s/segno_drop_race_%ld_%d",
           tmp ? tmp : "/tmp", (long)time(NULL), run);
  g_engine = le_engine_create();
  CHECK(le_engine_configure(g_engine, 48000, 2, 2, 1000) == LE_OK);
  CHECK(le_engine_set_monitor_input(g_engine, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(g_engine, 0, 3) == LE_OK);
  float out[RACE_BLOCK * 2];
  float in[RACE_BLOCK * 2] = {0};
  le_engine_process(g_engine, out, in, 0);
  le_perf_target target;
  memset(&target, 0, sizeof(target));
  target.capture_dir = dir;
  target.volume_generation = -1;
  target.reserve_bytes = UINT64_MAX;
  target.ring_seconds = 1;
  CHECK(le_perf_arm(g_engine, &target) == LE_OK);
  le_engine_process(g_engine, out, in, 0);

  g_fps = fps;
  atomic_store(&g_produce, 1);
  pthread_t audio;
  pthread_create(&audio, NULL, paced_audio_thread, NULL);
  le_snapshot s;
  for (int i = 0; i < 250; ++i) { /* up to 2.5 s */
    sleep_ms(10);
    le_engine_get_snapshot(g_engine, &s);
    if (s.perf_stopped) break;
  }
  atomic_store_explicit(&g_produce, 0, memory_order_release);
  pthread_join(audio, NULL);
  le_engine_get_snapshot(g_engine, &s);
  const uint64_t first_drop = s.perf_first_drop_frame;
  /* A take that dropped ends on its own, still armed, even when the drop
   * came just before the producer stopped. Generous: the drain runs below
   * normal priority, and a loaded machine (or TSAN) can hold it off. */
  int stopped_while_armed = s.perf_stopped && s.perf_armed;
  for (int i = 0; i < 1000 && first_drop != UINT64_MAX && !stopped_while_armed;
       ++i) {
    sleep_ms(10);
    le_engine_get_snapshot(g_engine, &s);
    stopped_while_armed = s.perf_stopped && s.perf_armed;
  }
  CHECK(perf_disarm(g_engine) == LE_OK);
  le_engine_get_snapshot(g_engine, &s);

  int parts = 0;
  const uint64_t master = stream_frames(dir, "master", 2, &parts);
  const uint64_t input = stream_frames(dir, "input-0", 2, &parts);
  CHECK(master == input);
  if (first_drop != UINT64_MAX) {
    CHECK(stopped_while_armed);
    CHECK(s.perf_stop_reason == LE_PERF_STOP_SLOW_STORAGE);
    CHECK(master == first_drop);
  } else {
    CHECK(master == s.perf_frames);
  }
  printf("  drop race %.0f fps: first drop %llu, %llu frames, reason %d\n", fps,
         (unsigned long long)first_drop, (unsigned long long)master,
         s.perf_stop_reason);
  le_engine_destroy(g_engine);
  g_engine = NULL;
}

/* ---- Track start and Track stop (SEG-201) against the callback ---- */

static _Atomic int g_waits_done;

static void* waits_audio_thread(void* arg) {
  (void)arg;
  float in[RACE_BLOCK * 2] = {0};
  float out[RACE_BLOCK * 2];
  while (!atomic_load(&g_waits_done)) {
    le_engine_process(g_engine, out, in, RACE_BLOCK);
  }
  return NULL;
}

/* Every press that starts, stops or calls off a wait, and the reads of what
 * waits, while the callback lands them. A full ring refuses a press, which is
 * no failure here. */
static void test_track_waits_against_the_callback(void) {
  printf("test_track_waits_against_the_callback\n");
  static float pcm[9600];
  for (int i = 0; i < 9600; ++i) pcm[i] = (float)(i % 100) * 0.001f;
  g_engine = le_engine_create();
  CHECK(le_engine_configure(g_engine, 48000, 2, 2, 48000) == LE_OK);
  /* Sync takes a track of two loops, and its primary stops the others. */
  float out[RACE_BLOCK * 2];
  float in[RACE_BLOCK * 2] = {0};
  CHECK(le_engine_set_looper_mode(g_engine, LE_LOOPER_MODE_SYNC) == LE_OK);
  le_engine_process(g_engine, out, in, RACE_BLOCK);
  for (int c = 0; c < 3; ++c) {
    CHECK(le_engine_import_track(g_engine, c, pcm, 4800 * (c % 2 + 1)) ==
          LE_OK);
  }
  CHECK(le_engine_commit_session(g_engine, 4800, 0) == LE_OK);
  for (int c = 0; c < 3; ++c) CHECK(le_engine_play(g_engine, c) == LE_OK);
  atomic_store(&g_waits_done, 0);
  pthread_t audio;
  pthread_create(&audio, NULL, waits_audio_thread, NULL);
  int seen = 0;
  for (int i = 0; i < 4000; ++i) {
    const int32_t c = i % 3;
    uint64_t id;
    switch (i % 11) {
      case 0: (void)le_engine_stop_track_when(g_engine, c, LE_STOP_END, 0, 0);
        break;
      case 1: (void)le_engine_play_aligned(g_engine, c); break;
      case 2:
        (void)le_engine_stop_track_when(g_engine, c, LE_STOP_FADE, 0.02f,
                                        i % 5 == 0);
        break;
      case 3: (void)le_engine_play_aligned(g_engine, (c + 1) % 3); break;
      case 4: (void)le_engine_stop_track_when(g_engine, c, LE_STOP_NOW, 0, 0);
        break;
      case 5: (void)le_engine_play(g_engine, c); break;
      case 6: (void)le_engine_cancel_arm(g_engine, c); break;
      case 7: (void)le_engine_toggle_fade(g_engine, c, 0.02f, &id); break;
      case 8: (void)le_engine_stop_record_control(g_engine, c); break;
      case 9: (void)le_engine_stop_track(g_engine, c); break;
      default: (void)le_engine_play_aligned(g_engine, c); break;
    }
    for (int32_t t = 0; t < 3; ++t) {
      le_track_snapshot s;
      le_engine_get_track(g_engine, t, &s);
      CHECK(s.transport_wait >= LE_TRACK_WAIT_NONE &&
            s.transport_wait <= LE_TRACK_WAIT_FADE);
      CHECK(s.transport_wait_progress >= 0.0f &&
            s.transport_wait_progress < 1.0f);
      seen += s.transport_wait != LE_TRACK_WAIT_NONE;
    }
    if (i % 20 == 0) sleep_ms(1);
  }
  atomic_store(&g_waits_done, 1);
  pthread_join(audio, NULL);
  CHECK(seen > 0);
  le_engine_destroy(g_engine);
}

/* ---- layers staged while checkpoints describe them (SEG-327) ---- */

/* Every `"filename"` in the file at `path`: the layers it describes. */
static int layers_in(const char* path) {
  static char text[1 << 20];
  FILE* f = fopen(path, "rb");
  if (f == NULL) return -1;
  const size_t n = fread(text, 1, sizeof(text) - 1, f);
  fclose(f);
  text[n] = '\0';
  int count = 0;
  for (const char* p = text; (p = strstr(p, "\"filename\"")) != NULL; ++p) {
    ++count;
  }
  return count;
}

/* Overdubs and Undos stage layers, the drain writes and lists them, and the
 * checkpoint thread reads the list all the while. At the end the newest slot
 * lists what the sidecar does. */
static void test_layers_staged_while_checkpoints_are_written(void) {
  printf("test_layers_staged_while_checkpoints_are_written\n");
  char dir[512];
  const char* tmp = getenv("TMPDIR");
  snprintf(dir, sizeof(dir), "%s/segno_layer_race_%ld", tmp ? tmp : "/tmp",
           (long)time(NULL));
  static float pcm[480];
  for (int i = 0; i < 480; ++i) pcm[i] = (float)(i % 100) * 0.001f;
  g_engine = le_engine_create();
  CHECK(le_engine_configure(g_engine, 48000, 2, 2, 4800) == LE_OK);
  float out[RACE_BLOCK * 2];
  float in[RACE_BLOCK * 2] = {0};
  CHECK(le_engine_import_track(g_engine, 0, pcm, 480) == LE_OK);
  CHECK(le_engine_commit_session(g_engine, 480, 0) == LE_OK);
  CHECK(le_engine_play(g_engine, 0) == LE_OK);
  le_perf_target target;
  memset(&target, 0, sizeof(target));
  target.capture_dir = dir;
  target.volume_generation = -1;
  target.reserve_bytes = UINT64_MAX;
  target.checkpoint_ms = 1;
  CHECK(le_perf_arm(g_engine, &target) == LE_OK);
  le_engine_process(g_engine, out, in, 0);

  atomic_store(&g_audio_done, 0);
  pthread_t audio;
  pthread_create(&audio, NULL, audio_thread, NULL);
  for (int i = 0; !atomic_load_explicit(&g_audio_done, memory_order_acquire);
       ++i) {
    if (i % 8 == 7) {
      (void)le_engine_undo(g_engine, 0);
    } else {
      (void)le_engine_record(g_engine, 0);
    }
    le_snapshot s;
    le_engine_get_snapshot(g_engine, &s);
    sleep_ms(12);
  }
  pthread_join(audio, NULL);
  CHECK(perf_disarm(g_engine) == LE_OK);

  char path[800];
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  const int listed = layers_in(path);
  snprintf(path, sizeof(path), "%s/checkpoint-a.json", dir);
  const int a = layers_in(path);
  snprintf(path, sizeof(path), "%s/checkpoint-b.json", dir);
  const int b = layers_in(path);
  printf("  %d layers\n", listed);
  CHECK(listed > 10);
  CHECK((a > b ? a : b) == listed);
  le_engine_destroy(g_engine);
  g_engine = NULL;
}

int main(void) {
  char dir[512];
  const char* tmp = getenv("TMPDIR");
  snprintf(dir, sizeof(dir), "%s/segno_drain_race_%ld", tmp ? tmp : "/tmp",
           (long)time(NULL));

  g_engine = le_engine_create();
  CHECK(le_engine_configure(g_engine, 48000, 2, 2, 1000) == LE_OK);
  CHECK(le_engine_set_monitor_input(g_engine, 0, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(g_engine, 0, 3) == LE_OK);
  float out[RACE_BLOCK * 2];
  float in[RACE_BLOCK * 2] = {0};
  le_engine_process(g_engine, out, in, 0);

  le_perf_target target;
  memset(&target, 0, sizeof(target));
  target.capture_dir = dir;
  target.volume_generation = -1;
  target.reserve_bytes = UINT64_MAX; /* no budget unless a test sets one */
  target.part_bytes =
      LE_PERF_PART_HEADER_BYTES + (uint64_t)RACE_PART_FRAMES * 2 * 4;
  /* The checkpoint thread runs too, often, so it reads the published
   * progress and syncs parts while the drain seals and opens them. */
  target.checkpoint_ms = 5;
  CHECK(le_perf_arm(g_engine, &target) == LE_OK);
  le_engine_process(g_engine, out, in, 0); /* apply the arm */

  pthread_t audio, control;
  pthread_create(&audio, NULL, audio_thread, NULL);
  pthread_create(&control, NULL, control_thread, NULL);
  pthread_join(audio, NULL);
  pthread_join(control, NULL);

  CHECK(perf_disarm(g_engine) == LE_OK);
  le_snapshot s;
  le_engine_get_snapshot(g_engine, &s);
  const uint64_t elapsed = s.perf_frames;
  CHECK(elapsed == (uint64_t)RACE_BLOCK * RACE_BLOCKS);

  int master_parts = 0;
  int input_parts = 0;
  /* Whatever the drain could not keep up with is zero-filled, so every
   * stream holds exactly the elapsed frames, in sealed parts. */
  CHECK(stream_frames(dir, "master", 2, &master_parts) == elapsed);
  CHECK(stream_frames(dir, "input-0", 2, &input_parts) == elapsed);
  const int expected_parts =
      (int)((elapsed + RACE_PART_FRAMES - 1) / RACE_PART_FRAMES);
  CHECK(master_parts == expected_parts);
  CHECK(input_parts == expected_parts);

  le_engine_destroy(g_engine);

  const double rates[] = {0, 150000, 200000, 255000, 300000, 400000};
  for (int r = 0; r < (int)(sizeof(rates) / sizeof(rates[0])); ++r) {
    drop_race(rates[r], r);
  }
  test_track_waits_against_the_callback();
  test_layers_staged_while_checkpoints_are_written();
  if (g_failures == 0) printf("ALL PASSED\n");
  return g_failures == 0 ? 0 : 1;
}
