/*
 * test_perf_loudness_races.c — the worker that writes a recording's listening
 * copy (SEG-350): the files it reads and writes, what it leaves when it fails
 * or is stopped, and its thread beside a running audio callback, for
 * ThreadSanitizer. What the copy sounds like is test_loudness.c's.
 *
 * It runs in the plain native suite and in the native-tests-tsan job
 * (NATIVE_TESTS_ONLY=races, -fsanitize=thread), which runs only what shares
 * the engine between threads: the rest takes minutes there.
 */
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <mach/mach.h>
#endif

#include "engine_wav.h"
#include "loudness.h"
#include "segno_engine_api.h"

#if defined(__SANITIZE_THREAD__)
enum { THREADS_ONLY = 1 };
#elif defined(__has_feature)
enum { THREADS_ONLY = __has_feature(thread_sanitizer) };
#else
enum { THREADS_ONLY = 0 };
#endif

/* AddressSanitizer keeps memory of its own for the code it watches, tens of
 * megabytes here, so what the process holds says nothing about the copy. */
#if defined(__SANITIZE_ADDRESS__)
enum { OWN_MEMORY_ONLY = 0 };
#elif defined(__has_feature)
enum { OWN_MEMORY_ONLY = !__has_feature(address_sanitizer) };
#else
enum { OWN_MEMORY_ONLY = 1 };
#endif

static int g_failures = 0;
#define CHECK(c)                                                   \
  do {                                                             \
    if (!(c)) {                                                    \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); \
      ++g_failures;                                                \
    }                                                              \
  } while (0)

enum { SR = 48000 };

/* Interleaved samples. */
typedef struct sound {
  float* x;
  int64_t frames;
  int channels, rate;
} sound;

static sound sound_new(int64_t frames, int channels) {
  sound s = {NULL, frames, channels, SR};
  s.x = (float*)calloc((size_t)(s.frames * channels) + 1, sizeof(float));
  if (s.x == NULL) abort();
  return s;
}

/* Something with loud and soft parts, whose peaks go over full scale. */
static sound music(int64_t frames, int channels) {
  sound s = sound_new(frames, channels);
  for (int64_t i = 0; i < frames; ++i) {
    const double beat = (double)(i % (SR / 2)) / SR;
    const double x = 1.4 * exp(-beat * 18.0) * sin(390.0 * beat) +
                     0.05 * sin(0.03 * (double)i);
    for (int c = 0; c < channels; ++c) {
      s.x[i * channels + c] = (float)(c == 0 ? x : 0.8 * x);
    }
  }
  return s;
}

/* ---- recordings on the disk ---- */

static char g_root[600];

static const char* take_dir(const char* name) {
  static char dir[700];
  snprintf(dir, sizeof(dir), "%s/%s", g_root, name);
  mkdir(dir, 0755);
  return dir;
}

static int exists(const char* dir, const char* name) {
  char path[900];
  struct stat st;
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  return stat(path, &st) == 0;
}

/* Writes frames [from, to) as a part, with the chunk the capture gives one. */
static void write_part(const char* dir, const char* name, const sound* s,
                       int64_t from, int64_t to) {
  char path[900];
  char chunk[32] = "the take this part belongs to";
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  le_wav_writer w;
  CHECK(le_wav_open(&w, path, s->rate, s->channels, "sgno", chunk, 32));
  CHECK(le_wav_append(&w, s->x + from * s->channels, (uint64_t)(to - from)));
  CHECK(le_wav_seal(&w, 0));
}

static uint32_t u32(const unsigned char* p) {
  return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
         (uint32_t)p[3] << 24;
}

/* Adds the samples of a copy to `to` at `at`; the frames it holds, -1 when it
 * is not the file it should be. */
static int64_t read_copy(const char* dir, const char* name, sound* to,
                         int64_t at) {
  char path[900];
  snprintf(path, sizeof(path), "%s/listening/%s", dir, name);
  FILE* f = fopen(path, "rb");
  if (f == NULL) return -1;
  unsigned char h[44];
  const int whole = fread(h, 1, 44, f) == 44;
  const uint32_t bytes = u32(h + 40);
  const uint32_t width = 3u * (uint32_t)to->channels;
  fseek(f, 0, SEEK_END);
  const long size = ftell(f);
  fseek(f, 44, SEEK_SET);
  int64_t frames = -1;
  if (whole && memcmp(h, "RIFF", 4) == 0 && memcmp(h + 8, "WAVEfmt ", 8) == 0 &&
      memcmp(h + 36, "data", 4) == 0 && u32(h + 16) == 16 &&
      h[20] == 1 && h[22] == to->channels && u32(h + 24) == (uint32_t)to->rate &&
      u32(h + 28) == (uint32_t)to->rate * width && h[32] == width &&
      h[34] == 24 && size == 44 + (long)bytes + (long)(bytes & 1u) &&
      u32(h + 4) == (uint32_t)size - 8 && bytes % width == 0 &&
      at + bytes / width <= to->frames) {
    frames = bytes / width;
    for (int64_t i = 0; i < frames * to->channels; ++i) {
      unsigned char b[3];
      if (fread(b, 1, 3, f) != 3) {
        frames = -1;
        break;
      }
      const int32_t v =
          (int32_t)((uint32_t)b[0] << 8 | (uint32_t)b[1] << 16 |
                    (uint32_t)b[2] << 24) >> 8;
      to->x[at * to->channels + i] = (float)v / 8388608.0f;
    }
  }
  fclose(f);
  return frames;
}

static void sleep_ms(int ms) {
  struct timespec ts = {0, ms * 1000000L};
  nanosleep(&ts, NULL);
}

static int32_t wait_done(le_engine* e) {
  int32_t done = 0;
  for (int i = 0; i < 120000; ++i) {
    const int32_t result = le_perf_loudness_poll(e, &done);
    if (done) return result;
    sleep_ms(1);
  }
  CHECK(!"the work ended");
  return LE_ERR_DEVICE;
}

static const char* const k_parts[] = {"master-001.wav", "master-002.wav",
                                      "master-003.wav"};

/* What loudness.c makes of a sound, in 24 bits. */
static sound copy_expected(const sound* s) {
  le_loud_meter* m = le_loud_meter_new(s->rate, s->channels);
  le_loud_meter_push(m, s->x, (int32_t)s->frames);
  le_loud_limiter* l =
      le_loud_limiter_new(s->rate, s->channels, le_loud_meter_gain(m));
  le_loud_meter_free(m);
  sound copy = sound_new(s->frames + 1024, s->channels);
  const int32_t ready =
      le_loud_limiter_push(l, s->x, (int32_t)s->frames, copy.x);
  le_loud_limiter_push(l, NULL, 1024, copy.x + ready * s->channels);
  le_loud_limiter_free(l);
  copy.frames = s->frames;
  for (int64_t i = 0; i < copy.frames * copy.channels; ++i) {
    copy.x[i] = (float)(floor(copy.x[i] * 8388608.0 + 0.5) / 8388608.0);
  }
  return copy;
}

/* The copy of a recording holds what loudness.c makes of the whole of it,
 * sample for sample, however many parts it is in. */
static void check_copy(const char* name, sound s, int parts) {
  const char* dir = take_dir(name);
  for (int i = 0; i < parts; ++i) {
    write_part(dir, k_parts[i], &s, s.frames * i / parts,
               s.frames * (i + 1) / parts);
  }
  le_engine* e = le_engine_create();
  CHECK(le_perf_loudness_begin(e, dir, k_parts, parts) == LE_OK);
  CHECK(wait_done(e) == LE_OK);
  le_engine_destroy(e);
  CHECK(!exists(dir, "listening.part"));
  sound copy = sound_new(s.frames, s.channels);
  int64_t at = 0;
  for (int i = 0; i < parts; ++i) {
    const int64_t frames = read_copy(dir, k_parts[i], &copy, at);
    CHECK(frames == s.frames * (i + 1) / parts - s.frames * i / parts);
    at += frames > 0 ? frames : 0;
  }
  CHECK(at == s.frames);
  sound want = copy_expected(&s);
  CHECK(memcmp(want.x, copy.x,
               (size_t)(s.frames * s.channels) * sizeof(float)) == 0);
  free(want.x);
  free(copy.x);
  free(s.x);
}

static void test_the_copy(void) {
  check_copy("whole", music(10 * SR, 2), 1);
  check_copy("parts", music(10 * SR + 1, 2), 3);
  /* An odd number of 24-bit samples ends in a byte of padding. */
  check_copy("mono", music(5 * SR + 1, 1), 1);
  /* Parts shorter than the lookahead, and one with nothing in it. */
  check_copy("brief", music(100, 2), 3);
  check_copy("empty", music(0, 2), 1);
}

/* ---- the work ---- */

static uint64_t file_sum(const char* dir, const char* name) {
  char path[900];
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  FILE* f = fopen(path, "rb");
  uint64_t sum = 1469598103934665603ull;
  for (int c; f != NULL && (c = fgetc(f)) != EOF;) {
    sum = (sum ^ (uint64_t)c) * 1099511628211ull;
  }
  if (f != NULL) fclose(f);
  return sum;
}

static void test_refusals_and_failures(void) {
  le_engine* e = le_engine_create();
  int32_t done = 0;
  CHECK(le_perf_loudness_poll(e, &done) == LE_OK && done == 1);
  CHECK(le_perf_loudness_cancel(e) == LE_OK);
  static const char* const up[] = {"../master-001.wav"};
  CHECK(le_perf_loudness_begin(NULL, "x", k_parts, 1) == LE_ERR_INVALID);
  CHECK(le_perf_loudness_begin(e, "", k_parts, 1) == LE_ERR_INVALID);
  CHECK(le_perf_loudness_begin(e, "x", k_parts, 0) == LE_ERR_INVALID);
  CHECK(le_perf_loudness_begin(e, "x", up, 1) == LE_ERR_INVALID);

  /* No recording there; a part missing; parts of two formats; a part shorter
   * than it says. */
  const char* dir = take_dir("broken");
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 2) == LE_OK);
  CHECK(wait_done(e) == LE_ERR_INVALID);
  sound s = music(SR, 2);
  write_part(dir, k_parts[0], &s, 0, SR);
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 2) == LE_OK);
  CHECK(wait_done(e) == LE_ERR_INVALID);
  s.rate = 44100;
  write_part(dir, k_parts[1], &s, 0, SR);
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 2) == LE_OK);
  CHECK(wait_done(e) == LE_ERR_INVALID);
  s.rate = SR;
  write_part(dir, k_parts[1], &s, 0, SR);
  char path[900];
  snprintf(path, sizeof(path), "%s/%s", dir, k_parts[1]);
  CHECK(truncate(path, 1000) == 0);
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 2) == LE_OK);
  CHECK(wait_done(e) == LE_ERR_INVALID);
  CHECK(!exists(dir, "listening") && !exists(dir, "listening.part"));

  /* What a power cut left is written over; what is in place is not. */
  snprintf(path, sizeof(path), "%s/listening.part", dir);
  CHECK(mkdir(path, 0755) == 0);
  snprintf(path, sizeof(path), "%s/listening.part/%s", dir, k_parts[0]);
  FILE* f = fopen(path, "wb");
  fputs("half", f);
  fclose(f);
  const uint64_t before = file_sum(dir, k_parts[0]);
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 1) == LE_OK);
  CHECK(wait_done(e) == LE_OK);
  sound copy = sound_new(SR, 2);
  CHECK(read_copy(dir, k_parts[0], &copy, 0) == SR);
  CHECK(!exists(dir, "listening.part"));
  const uint64_t made = file_sum(dir, "listening/master-001.wav");
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 1) == LE_OK);
  CHECK(wait_done(e) == LE_ERR_DEVICE);
  CHECK(!exists(dir, "listening.part"));
  CHECK(file_sum(dir, "listening/master-001.wav") == made);
  CHECK(file_sum(dir, k_parts[0]) == before);

  /* A folder that cannot be written, as on a full disk. */
  dir = take_dir("locked");
  write_part(dir, k_parts[0], &s, 0, SR);
  chmod(dir, 0555);
  if (geteuid() != 0) {
    CHECK(le_perf_loudness_begin(e, dir, k_parts, 1) == LE_OK);
    CHECK(wait_done(e) == LE_ERR_DEVICE);
  }
  chmod(dir, 0755);
  free(copy.x);
  free(s.x);
  le_engine_destroy(e);
}

/* Sets the sizes a part states, as before it is sealed. */
static void unseal(const char* dir, const char* name) {
  char path[900];
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  FILE* f = fopen(path, "r+b");
  unsigned char h[256];
  const size_t n = fread(h, 1, sizeof(h), f);
  size_t at = 12;
  while (at + 8 <= n && memcmp(h + at, "data", 4) != 0) at += 8 + u32(h + at + 4);
  CHECK(at + 8 <= n);
  const unsigned char zero[4] = {0};
  fseek(f, (long)at + 4, SEEK_SET);
  CHECK(fwrite(zero, 1, 4, f) == 4);
  CHECK(fclose(f) == 0);
}

/* A part that was never sealed says it is empty with its audio behind it. A
 * copy of it would be silent for good. One that is empty is a part. */
static void test_a_part_that_was_never_sealed(void) {
  const char* dir = take_dir("unsealed");
  sound s = music(SR, 2);
  write_part(dir, k_parts[0], &s, 0, SR);
  write_part(dir, k_parts[1], &s, 0, SR);
  unseal(dir, k_parts[1]);
  le_engine* e = le_engine_create();
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 2) == LE_OK);
  CHECK(wait_done(e) == LE_ERR_INVALID);
  CHECK(!exists(dir, "listening") && !exists(dir, "listening.part"));
  write_part(dir, k_parts[1], &s, 0, 0);
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 2) == LE_OK);
  CHECK(wait_done(e) == LE_OK);
  sound copy = sound_new(SR, 2);
  CHECK(read_copy(dir, k_parts[0], &copy, 0) == SR);
  CHECK(read_copy(dir, k_parts[1], &copy, SR) == 0);
  free(copy.x);
  free(s.x);
  le_engine_destroy(e);
}

/* The memory the process holds, -1 where it cannot be read. */
static int64_t memory_now(void) {
#if defined(__APPLE__)
  task_vm_info_data_t vm;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) ==
      KERN_SUCCESS) {
    return (int64_t)vm.phys_footprint;
  }
#elif defined(__linux__)
  long size = 0, resident = 0;
  FILE* f = fopen("/proc/self/statm", "r");
  if (f != NULL) {
    const int got = fscanf(f, "%ld %ld", &size, &resident);
    fclose(f);
    if (got == 2) return (int64_t)resident * sysconf(_SC_PAGESIZE);
  }
#endif
  return -1;
}

/* A recording of `seconds`, written a second at a time. */
static const char* long_take(const char* name, int seconds) {
  const char* dir = take_dir(name);
  char path[900];
  snprintf(path, sizeof(path), "%s/%s", dir, k_parts[0]);
  sound s = music(SR, 2);
  le_wav_writer w;
  CHECK(le_wav_open(&w, path, SR, 2, NULL, NULL, 0));
  for (int i = 0; i < seconds; ++i) CHECK(le_wav_append(&w, s.x, SR));
  CHECK(le_wav_seal(&w, 0));
  free(s.x);
  return dir;
}

/* A recording that cannot be read to its end is not a full disk. */
static void test_a_part_cut_while_it_is_read(void) {
  const char* dir = long_take("cut", 180);
  char copy[900], part[900];
  struct stat st;
  snprintf(copy, sizeof(copy), "%s/listening.part/%s", dir, k_parts[0]);
  snprintf(part, sizeof(part), "%s/%s", dir, k_parts[0]);
  le_engine* e = le_engine_create();
  CHECK(le_perf_loudness_begin(e, dir, k_parts, 1) == LE_OK);
  /* Audio in the copy: the part is open, and its size was looked at. */
  int copying = 0;
  for (int i = 0; i < 120000 && !copying; ++i) {
    copying = stat(copy, &st) == 0 && st.st_size > 44;
    if (!copying) sleep_ms(1);
  }
  CHECK(copying);
  CHECK(truncate(part, 1000) == 0);
  CHECK(wait_done(e) == LE_ERR_INVALID);
  CHECK(!exists(dir, "listening") && !exists(dir, "listening.part"));
  le_engine_destroy(e);
}

/* A take of three minutes needs the memory one of five seconds does. */
static void test_memory_is_bounded(void) {
  for (int seconds = 5; seconds <= 180; seconds += 175) {
    const char* dir = long_take(seconds == 5 ? "five" : "long", seconds);
    le_engine* e = le_engine_create();
    const int64_t before = memory_now();
    int64_t most = before;
    CHECK(le_perf_loudness_begin(e, dir, k_parts, 1) == LE_OK);
    for (int32_t done = 0; !done;) {
      const int64_t now = memory_now();
      most = now > most ? now : most;
      le_perf_loudness_poll(e, &done);
      if (!done) sleep_ms(1);
    }
    CHECK(le_perf_loudness_poll(e, NULL) == LE_OK);
    printf("  %3d s: %lld KB more while it works\n", seconds,
           (long long)(most - before) / 1024);
    CHECK(most - before < 8 * 1024 * 1024);
    le_engine_destroy(e);
  }
}

/* ---- beside a running callback ---- */

static le_engine* g_engine;
static _Atomic int g_play;

static void* audio_thread(void* arg) {
  (void)arg;
  float in[2 * 128], out[2 * 128];
  for (int i = 0; i < 256; ++i) in[i] = (float)(0.3 * sin(0.05 * i));
  while (atomic_load(&g_play)) {
    le_engine_process(g_engine, out, in, 128);
    sleep_ms(1);
  }
  return NULL;
}

static void test_beside_the_callback(void) {
  const char* dir = long_take("live", 60);
  char other[900], path[900];
  g_engine = le_engine_create();
  CHECK(le_engine_configure(g_engine, SR, 2, 2, 30.0f) == LE_OK);
  atomic_store(&g_play, 1);
  pthread_t audio;
  CHECK(pthread_create(&audio, NULL, audio_thread, NULL) == 0);

  /* Stopped before it wrote, and while it writes; at once, and with nothing
   * left behind. A second one waits for the first to stop. */
  for (int writing = 0; writing < 2; ++writing) {
    CHECK(le_perf_loudness_begin(g_engine, dir, k_parts, 1) == LE_OK);
    CHECK(le_perf_loudness_begin(g_engine, dir, k_parts, 1) ==
          LE_ERR_ALREADY_RUNNING);
    while (writing && !exists(dir, "listening.part/master-001.wav")) {
      sleep_ms(1);
    }
    CHECK(le_perf_loudness_cancel(g_engine) == LE_OK);
    CHECK(wait_done(g_engine) == LE_ERR_NOT_READY);
    CHECK(!exists(dir, "listening") && !exists(dir, "listening.part"));
  }

  /* Its folder gets another name meanwhile: no copy appears under either. */
  snprintf(other, sizeof(other), "%s/renamed", g_root);
  CHECK(le_perf_loudness_begin(g_engine, dir, k_parts, 1) == LE_OK);
  while (!exists(dir, "listening.part/master-001.wav")) sleep_ms(1);
  CHECK(rename(dir, other) == 0);
  /* it fails at what it opens next: the recording, or the copy's next file */
  const int32_t renamed = wait_done(g_engine);
  CHECK(renamed == LE_ERR_INVALID || renamed == LE_ERR_DEVICE);
  CHECK(!exists(dir, "") && !exists(other, "listening"));
  CHECK(rename(other, dir) == 0);

  /* The engine goes while it works. */
  CHECK(le_perf_loudness_begin(g_engine, dir, k_parts, 1) == LE_OK);
  atomic_store(&g_play, 0);
  pthread_join(audio, NULL);
  le_engine_destroy(g_engine);
  CHECK(!exists(dir, "listening"));
  snprintf(path, sizeof(path), "%s/%s", dir, k_parts[0]);
  le_wav_reader r;
  CHECK(le_wav_open_reader(&r, path) && r.frames == 60 * SR);
  if (r.file != NULL) fclose(r.file);
}

int main(void) {
  const char* tmp = getenv("TMPDIR");
  snprintf(g_root, sizeof(g_root), "%s/segno_perf_loudness_%d",
           tmp != NULL && tmp[0] != '\0' ? tmp : "/tmp", (int)getpid());
  mkdir(g_root, 0755);
  if (!THREADS_ONLY) {
    test_the_copy();
    test_refusals_and_failures();
    test_a_part_that_was_never_sealed();
    test_a_part_cut_while_it_is_read();
    if (OWN_MEMORY_ONLY) test_memory_is_bounded();
  }
  test_beside_the_callback();
  char clean[700];
  snprintf(clean, sizeof(clean), "rm -rf '%s'", g_root);
  if (system(clean) != 0) fprintf(stderr, "could not remove %s\n", g_root);
  printf(g_failures ? "%d FAILED\n" : "all passed\n", g_failures);
  return g_failures ? 1 : 0;
}
