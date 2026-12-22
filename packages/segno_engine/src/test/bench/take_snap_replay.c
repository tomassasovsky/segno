/*
 * take_snap_replay.c — replays the first takes of real captures through the
 * engine with the take snap on (SEG-226), offline.
 *
 * NOT part of the test gate. Build and run it with ./take_snap_replay.sh; it
 * needs no sound card. The captures stay out of the repository.
 *
 * A capture (#1805) records every input raw, in input-raw-<n>-NNN.wav parts,
 * beside events.log. Each first take there starts at a RECORD_START (300)
 * and closes at the LOOP_LENGTH_LOCKED (302) after it, whose length is the
 * press's only when nothing trimmed the take: record the captures with Auto
 * loop detection Off (Setup > Loop). With it on, the log holds the trimmed
 * length, and every press reads as on the beat. For each one, a fresh engine records the same input from the
 * same frame, the close is pressed at the same length, and the input runs on
 * under it as it did live. It prints the press, the length the engine closed
 * at, whether the close snapped, and the tempo it derived.
 *
 *   ./take_snap_replay.sh <capture dir> [--input N]
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "segno_engine_api.h"

enum { CODE_RECORD_START = 300, CODE_LOOP_LENGTH_LOCKED = 302 };

typedef struct {
  uint64_t frame;
  int32_t code;
  int32_t a, b;
} entry;

static entry* read_log(const char* dir, int32_t* sr, int* count) {
  char path[1024];
  snprintf(path, sizeof(path), "%s/events.log", dir);
  FILE* f = fopen(path, "rb");
  if (f == NULL) return NULL;
  unsigned char h[12];
  if (fread(h, 1, 12, f) != 12 || memcmp(h, "PLEV", 4) != 0) {
    fclose(f);
    return NULL;
  }
  memcpy(sr, h + 8, 4);
  int cap = 1024, n = 0;
  entry* v = (entry*)malloc(sizeof(entry) * (size_t)cap);
  unsigned char r[28];
  while (v != NULL && fread(r, 1, 28, f) == 28) {
    if (n == cap) {
      cap *= 2;
      v = (entry*)realloc(v, sizeof(entry) * (size_t)cap);
      if (v == NULL) break;
    }
    memcpy(&v[n].frame, r, 8);
    memcpy(&v[n].code, r + 8, 4);
    memcpy(&v[n].a, r + 12, 4);
    memcpy(&v[n].b, r + 16, 4);
    ++n;
  }
  fclose(f);
  *count = n;
  return v;
}

/* Input [input]'s raw parts, joined: float, mono, a 44-byte header each. */
static float* read_input(const char* dir, int input, int64_t* frames) {
  float* x = NULL;
  int64_t n = 0, cap = 0;
  for (int part = 1; part < 1000; ++part) {
    char path[1024];
    snprintf(path, sizeof(path), "%s/input-raw-%d-%03d.wav", dir, input, part);
    FILE* f = fopen(path, "rb");
    if (f == NULL) break;
    unsigned char h[44];
    if (fread(h, 1, 44, f) != 44 || memcmp(h, "RIFF", 4) != 0 ||
        h[20] != 3 || h[22] != 1) {
      fclose(f);
      break;
    }
    float buf[4096];
    size_t got;
    while ((got = fread(buf, sizeof(float), 4096, f)) > 0) {
      if (n + (int64_t)got > cap) {
        cap = (n + (int64_t)got) * 2;
        x = (float*)realloc(x, sizeof(float) * (size_t)cap);
        if (x == NULL) {
          fclose(f);
          return NULL;
        }
      }
      memcpy(x + n, buf, got * sizeof(float));
      n += (int64_t)got;
    }
    fclose(f);
  }
  *frames = n;
  return x;
}

static void sleep_ms(int ms) {
  struct timespec ts = {0, (long)ms * 1000000L};
  nanosleep(&ts, NULL);
}

/* Feeds [n] frames of [x] from [at] (silence past [len]) in 512-frame
 * blocks, pausing now and then so the analysis worker keeps up. */
static void feed(le_engine* e, const float* x, int64_t len, int64_t at,
                 int64_t n) {
  float in[512], out[512];
  for (int64_t f = 0; f < n; f += 512) {
    const int k = (int)(n - f < 512 ? n - f : 512);
    for (int i = 0; i < k; ++i) {
      const int64_t j = at + f + i;
      in[i] = j >= 0 && j < len ? x[j] : 0.0f;
    }
    le_engine_process(e, out, in, (uint32_t)k);
    if ((f / 512) % 16 == 15) sleep_ms(40); /* about 4x real time */
  }
}

int main(int argc, char** argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: %s <capture dir> [--input N]\n", argv[0]);
    return 2;
  }
  const char* dir = argv[1];
  int input = 0;
  for (int i = 2; i + 1 < argc; ++i) {
    if (strcmp(argv[i], "--input") == 0) input = atoi(argv[i + 1]);
  }
  int32_t sr = 0;
  int count = 0;
  entry* log = read_log(dir, &sr, &count);
  if (log == NULL || sr <= 0) {
    fprintf(stderr, "no events.log in %s\n", dir);
    return 1;
  }
  int64_t frames = 0;
  float* x = read_input(dir, input, &frames);
  if (x == NULL || frames == 0) {
    fprintf(stderr, "no input-raw-%d parts in %s\n", input, dir);
    return 1;
  }
  printf("%s: %d Hz, input %d, %.1f s\n", dir, sr, input,
         (double)frames / sr);
  printf("%10s %10s %10s %6s %8s\n", "start", "press", "closed", "snap",
         "BPM");
  int takes = 0;
  for (int i = 0; i < count; ++i) {
    if (log[i].code != CODE_RECORD_START) continue;
    const int32_t ch = log[i].a;
    int lock = -1;
    for (int j = i + 1; j < count && lock < 0; ++j) {
      if (log[j].code == CODE_LOOP_LENGTH_LOCKED) lock = j;
      if (log[j].code == CODE_RECORD_START && log[j].a == ch) break;
    }
    if (lock < 0) continue; /* not a first take */
    const int64_t start = (int64_t)log[i].frame;
    const int32_t press = log[lock].a;
    if (press <= 0 || start + press > frames) continue;
    le_engine* e = le_engine_create();
    le_engine_configure(e, sr, 1, 1, sr * 120);
    le_engine_set_take_snap(e, 1);
    le_engine_record(e, 0);
    feed(e, x, frames, start, press);
    le_engine_record(e, 0);
    /* As live: the input goes on under the close, for the longest wait
     * an early press can make and its seam. */
    feed(e, x, frames, start + press, (int64_t)sr * 4 / 10);
    le_snapshot s;
    for (int k = 0; k < 3000; ++k) {
      le_engine_get_snapshot(e, &s);
      if (!s.tempo_settling) break;
      feed(e, x, 0, 0, 64);
      sleep_ms(1);
    }
    le_engine_get_snapshot(e, &s);
    printf("%10lld %10d %10d %6s %8.2f\n", (long long)start, press,
           s.master_length_frames, s.master_length_frames != press ? "yes" : "no",
           s.tempo_bpm);
    le_engine_destroy(e);
    ++takes;
  }
  if (takes == 0) printf("no first take found\n");
  free(x);
  free(log);
  return 0;
}
