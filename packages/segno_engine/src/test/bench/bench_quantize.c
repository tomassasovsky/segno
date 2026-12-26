/* bench_quantize.c — Quantize (SEG-306) on real recordings, and its cost.
 *
 *   bench_quantize time [--rate HZ] [--loop-seconds N] [--runs N]
 *     times a loop of plucked notes played loosely: finding the hits, then
 *     each render, for one input and for eight, at nice +10 as the cache
 *     worker runs. Prints seconds and times real time.
 *
 *   bench_quantize file IN OUT_PREFIX --beats B [--ts N/D] [--note 1..5]
 *                  [--amount 0..1] [--once] [--laps N]
 *     reads one loop (any file miniaudio decodes, at its own rate), prints its
 *     hits and moves, and writes PREFIX-played, PREFIX-splice and
 *     PREFIX-spectral, each repeated N times (32-bit float WAV).
 *
 * Built and run by bench_quantize.sh; not part of the test gate. */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

#include "miniaudio.h"

#include "engine_quantize.h"

#define MAX_PLANES 16

static double now_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void* need(void* p) {
  if (p == NULL) {
    fprintf(stderr, "out of memory\n");
    exit(1);
  }
  return p;
}

static float** planes(int32_t channels, int32_t frames) {
  float** p = (float**)need(calloc((size_t)channels, sizeof(float*)));
  for (int32_t c = 0; c < channels; ++c) {
    p[c] = (float*)need(calloc((size_t)frames, sizeof(float)));
  }
  return p;
}

static const char* arg(int argc, char** argv, const char* name,
                       const char* otherwise) {
  for (int i = 2; i + 1 < argc; ++i) {
    if (strcmp(argv[i], name) == 0) return argv[i + 1];
  }
  return otherwise;
}

static int flag(int argc, char** argv, const char* name) {
  for (int i = 2; i < argc; ++i) {
    if (strcmp(argv[i], name) == 0) return 1;
  }
  return 0;
}

/* A plucked string (Karplus-Strong) every eighth at 120 BPM, each up to 35 ms
 * off its line. */
static void loose_plucks(float* x, int32_t frames, int32_t sr) {
  uint32_t rng = 7;
  const double hz[] = {110.0, 146.8, 164.8, 220.0, 196.0, 164.8, 146.8, 123.5};
  const int32_t eighth = sr / 4;
  float line[4096];
  for (int32_t n = 0; (n + 1) * eighth <= frames; ++n) {
    const int32_t period = (int32_t)(sr / hz[n % 8]);
    for (int32_t i = 0; i < period; ++i) {
      rng = rng * 1664525u + 1013904223u;
      line[i] = (float)((int32_t)rng / 2147483648.0) * 0.4f;
    }
    rng = rng * 1664525u + 1013904223u;
    const int32_t off = (int32_t)((rng >> 8) % (uint32_t)(sr * 7 / 100)) -
                        sr * 35 / 1000;
    for (int32_t i = 0; i < eighth * 3 / 2; ++i) {
      const int32_t j = i % period;
      const float v = line[j];
      line[j] = 0.498f * (v + line[(j + 1) % period]);
      const int64_t at = (int64_t)n * eighth + off + i;
      x[(at % frames + frames) % frames] += v;
    }
  }
}

static int run_time(int argc, char** argv) {
  const int32_t sr = atoi(arg(argc, argv, "--rate", "96000"));
  const int32_t seconds = atoi(arg(argc, argv, "--loop-seconds", "30"));
  const int32_t runs = atoi(arg(argc, argv, "--runs", "5"));
  if (sr < 8000 || sr > 192000 || seconds < 2 || seconds > 600 || runs < 1) {
    fprintf(stderr, "bad --rate, --loop-seconds or --runs\n");
    return 2;
  }
  const int32_t frames = sr * (seconds / 2 * 2);
  setpriority(PRIO_PROCESS, 0, 10);
  float** in = planes(8, frames);
  float** out = planes(8, frames);
  loose_plucks(in[0], frames, sr);
  for (int32_t c = 1; c < 8; ++c) {
    memcpy(in[c], in[0], (size_t)frames * sizeof(float));
  }
  const int32_t cap = le_quantize_max_hits(frames, sr);
  le_quantize_hit* hits =
      (le_quantize_hit*)need(malloc((size_t)cap * sizeof(*hits)));
  le_quantize_move* mv =
      (le_quantize_move*)need(malloc((size_t)(cap + 2) * sizeof(*mv)));
  const double lap = (double)frames / sr;
  printf("rate %d Hz, loop %.0f s, %d runs, worst of them\n\n", sr, lap, runs);
  printf("| step                | seconds | x real time |\n");
  printf("|---------------------|---------|-------------|\n");
  double worst = 0.0;
  int32_t n = 0;
  for (int r = 0; r < runs; ++r) {
    const double t = now_s();
    n = le_quantize_find_hits((const float* const*)in, 1, frames, sr, 1, hits,
                              cap);
    const double d = now_s() - t;
    if (d > worst) worst = d;
  }
  printf("| hits, 1 input       | %7.3f | %11.1f |\n", worst, lap / worst);
  const le_quantize_grid g = {frames, sr, lap * 2.0, 4, 4,
                              LE_QUANTIZE_EIGHTH, 1.0f, 1};
  const int32_t m = n < 0 ? n : le_quantize_plan_moves(&g, hits, n, mv, cap + 2);
  if (m <= 0) {
    fprintf(stderr, "no moves (%d hits)\n", n);
    return 1;
  }
  const char* names[] = {"splice", "spectral"};
  for (int method = 0; method < 2; ++method) {
    for (int32_t ch = 1; ch <= 8; ch *= 8) {
      worst = 0.0;
      for (int r = 0; r < runs; ++r) {
        const double t = now_s();
        if (le_quantize_render((const float* const*)in, ch, frames, sr, 1, mv,
                               m, method, out) != LE_QUANTIZE_OK) {
          fprintf(stderr, "render failed\n");
          return 1;
        }
        const double d = now_s() - t;
        if (d > worst) worst = d;
      }
      printf("| %-8s, %d input%s  | %7.3f | %11.1f |\n", names[method], ch,
             ch > 1 ? "s" : " ", worst, lap / worst);
    }
  }
  printf("\n%d hits, %d moves\n", n, m);
  return 0;
}

static void put32(FILE* f, uint32_t v) {
  for (int i = 0; i < 4; ++i) fputc((int)(v >> (8 * i) & 0xff), f);
}

static int write_laps(const char* path, float* const* x, int32_t channels,
                      int32_t frames, int32_t sr, int32_t laps) {
  FILE* f = fopen(path, "wb");
  if (f == NULL) return 0;
  const uint32_t frame = (uint32_t)channels * 4;
  const uint32_t bytes = (uint32_t)frames * (uint32_t)laps * frame;
  fputs("RIFF", f);
  put32(f, 36 + bytes);
  fputs("WAVEfmt ", f);
  put32(f, 16);
  put32(f, 3u | (uint32_t)channels << 16); /* float samples, channels */
  put32(f, (uint32_t)sr);
  put32(f, (uint32_t)sr * frame);
  put32(f, frame | 32u << 16);
  fputs("data", f);
  put32(f, bytes);
  for (int32_t l = 0; l < laps; ++l) {
    for (int32_t i = 0; i < frames; ++i) {
      for (int32_t c = 0; c < channels; ++c) fwrite(&x[c][i], 4, 1, f);
    }
  }
  return fclose(f) == 0;
}

static int run_file(int argc, char** argv) {
  if (argc < 4) return 2;
  ma_decoder_config cfg = ma_decoder_config_init(ma_format_f32, 0, 0);
  ma_uint64 total = 0;
  void* pcm = NULL;
  if (ma_decode_file(argv[2], &cfg, &total, &pcm) != MA_SUCCESS ||
      total < 1000 || total > INT32_MAX / 4 || cfg.channels < 1 ||
      cfg.channels > MAX_PLANES) {
    fprintf(stderr, "cannot read %s\n", argv[2]);
    return 1;
  }
  const int32_t channels = (int32_t)cfg.channels, frames = (int32_t)total;
  const int32_t sr = (int32_t)cfg.sampleRate;
  float** in = planes(channels, frames);
  float** out = planes(channels, frames);
  for (int32_t i = 0; i < frames; ++i) {
    for (int32_t c = 0; c < channels; ++c) {
      in[c][i] = ((const float*)pcm)[i * channels + c];
    }
  }
  ma_free(pcm, NULL);
  int num = 4, den = 4;
  sscanf(arg(argc, argv, "--ts", "4/4"), "%d/%d", &num, &den);
  const le_quantize_grid g = {frames,
                              sr,
                              atof(arg(argc, argv, "--beats", "0")),
                              num,
                              den,
                              atoi(arg(argc, argv, "--note", "2")),
                              (float)atof(arg(argc, argv, "--amount", "1")),
                              !flag(argc, argv, "--once")};
  const int32_t laps = atoi(arg(argc, argv, "--laps", "1"));
  const int32_t cap = le_quantize_max_hits(frames, sr);
  le_quantize_hit* hits =
      (le_quantize_hit*)need(malloc((size_t)cap * sizeof(*hits)));
  le_quantize_move* mv =
      (le_quantize_move*)need(malloc((size_t)(cap + 2) * sizeof(*mv)));
  const int32_t n = le_quantize_find_hits((const float* const*)in, channels,
                                          frames, sr, g.cyclic, hits, cap);
  const int32_t m = n < 0 ? n : le_quantize_plan_moves(&g, hits, n, mv, cap + 2);
  if (m < 0) {
    fprintf(stderr, "refused (%d hits, %d); is --beats given?\n", n, m);
    return 1;
  }
  printf("%s: %d hits, %d moves\n  hits at beat:", argv[2], n, m);
  for (int32_t i = 0; i < n; ++i) {
    printf(" %.2f", hits[i].at * g.beats / frames);
  }
  printf("\n  moves, ms:");
  for (int32_t i = 0; i < m; ++i) printf(" %+.0f", mv[i].shift * 1000.0 / sr);
  printf("\n");
  char path[1024];
  const char* names[] = {"splice", "spectral"};
  snprintf(path, sizeof path, "%s-played.wav", argv[3]);
  if (!write_laps(path, in, channels, frames, sr, laps)) return 1;
  for (int method = 0; method < 2; ++method) {
    if (le_quantize_render((const float* const*)in, channels, frames, sr,
                           g.cyclic, mv, m, method, out) != LE_QUANTIZE_OK) {
      return 1;
    }
    snprintf(path, sizeof path, "%s-%s.wav", argv[3], names[method]);
    if (!write_laps(path, out, channels, frames, sr, laps)) return 1;
  }
  return 0;
}

int main(int argc, char** argv) {
  if (argc >= 2 && strcmp(argv[1], "time") == 0) return run_time(argc, argv);
  if (argc >= 2 && strcmp(argv[1], "file") == 0) return run_file(argc, argv);
  fprintf(stderr, "usage: bench_quantize time|file ... (see the source)\n");
  return 2;
}
