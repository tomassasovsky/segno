/*
 * bench_memory_full.c — what happens when loops and Undo layers fill the RAM
 * (SEG-300).
 *
 * NOT part of the test gate. Run it with ./bench_memory_full.sh, in a
 * container or a VM with a memory limit and no swap: without the memory rule
 * the kernel ends it (exit 137), and on a machine with no limit it would take
 * all of the RAM.
 *
 * It drives the engine with no sound card, a block at a time and faster than
 * real time, polling the snapshot as the app does:
 *
 *   overdub  one loop of --loop seconds on --lanes inputs, overdubbed lap
 *            after lap, so every lap adds an Undo layer;
 *   loops    one take after another on tracks 0..7, each of --lanes inputs
 *            and up to --loop seconds, in Free mode, with no overdub: no Undo
 *            layer exists to drop.
 *
 * --heard records each input with its effects as well (three buffers instead
 * of one). It prints the memory as it goes, one line a lap or a minute, and
 * stops by itself after --minutes of audio.
 */
#define _GNU_SOURCE 1

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "segno_engine_api.h"

/* The value after `key` in a /proc file, in MB; -1 when it is not there. */
static long proc_mb(const char* path, const char* key) {
  FILE* f = fopen(path, "r");
  if (f == NULL) return -1;
  char line[256];
  long kb = -1;
  while (fgets(line, sizeof(line), f) != NULL) {
    if (strncmp(line, key, strlen(key)) == 0) {
      kb = atol(line + strlen(key));
      break;
    }
  }
  fclose(f);
  return kb < 0 ? -1 : kb / 1024;
}

static void report(const char* what, double minutes, const le_snapshot* s) {
  int layers = 0;
  double loops = 0.0;
  for (int32_t t = 0; t < s->track_count; ++t) {
    layers += s->tracks[t].undo_depth;
    loops += (double)s->tracks[t].length_frames;
  }
  printf("%s: %6.1f min of audio, %3d Undo layers, %6.1f s of loops, "
         "process %ld MB, free %ld MB\n",
         what, minutes, layers, loops / s->sample_rate,
         proc_mb("/proc/self/status", "VmRSS:"),
         proc_mb("/proc/meminfo", "MemAvailable:"));
  fflush(stdout);
}

static int arm(le_engine* e, int32_t track, int32_t lanes, int heard,
               uint32_t revision) {
  le_record_image im;
  memset(&im, 0, sizeof(im));
  im.revision = revision;
  im.lane_mask = (1u << lanes) - 1u;
  for (int l = 0; l < LE_MAX_LANES; ++l) im.gain[l] = 1.0f;
  im.heard_mask = heard ? im.lane_mask : 0u;
  return le_engine_record_with_image(e, track, &im);
}

int main(int argc, char** argv) {
  int32_t rate = 96000, lanes = 1, period = 256;
  double loop_s = 60.0, minutes = 600.0;
  int heard = 0, loops = 0;
  for (int i = 1; i < argc; ++i) {
    if (!strcmp(argv[i], "overdub")) loops = 0;
    else if (!strcmp(argv[i], "loops")) loops = 1;
    else if (!strcmp(argv[i], "--heard")) heard = 1;
    else if (!strcmp(argv[i], "--rate") && i + 1 < argc) rate = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--lanes") && i + 1 < argc) lanes = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--loop") && i + 1 < argc) loop_s = atof(argv[++i]);
    else if (!strcmp(argv[i], "--minutes") && i + 1 < argc) minutes = atof(argv[++i]);
    else {
      fprintf(stderr, "usage: %s overdub|loops [--heard] [--lanes N] "
                      "[--loop S] [--rate HZ] [--minutes N]\n", argv[0]);
      return 2;
    }
  }
  const int32_t loop = (int32_t)(loop_s * rate);
  le_engine* e = le_engine_create();
  if (e == NULL || le_engine_configure(e, rate, 2, 2, loop) != LE_OK) {
    fprintf(stderr, "engine failed\n");
    return 3;
  }
  if (loops) le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE);
  float* in = (float*)calloc((size_t)period * 2, sizeof(float));
  float* out = (float*)calloc((size_t)period * 2, sizeof(float));
  le_snapshot* s = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  le_engine_process(e, out, in, 0);
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    le_engine_set_lane_count(e, t, lanes);
    le_engine_process(e, out, in, 0);
    for (int32_t l = 0; l < lanes; ++l) le_engine_set_lane_input(e, t, l, l & 1);
  }
  le_engine_process(e, out, in, 0);
  le_engine_get_snapshot(e, s);
  printf("bench_memory_full: %s, %d input%s %s, loops up to %.0f s at %d Hz; "
         "%ld MB in all, %ld MB swap\n",
         loops ? "loops" : "overdub", lanes, lanes == 1 ? "" : "s",
         heard ? "with effects" : "clean", loop_s, rate,
         proc_mb("/proc/meminfo", "MemTotal:"),
         proc_mb("/proc/meminfo", "SwapTotal:"));
  report("start", 0.0, s);

  int32_t track = 0;
  if (arm(e, track, lanes, heard, 1) != LE_OK) return 3;
  const int64_t total = (int64_t)(minutes * 60.0 * rate);
  const int64_t line = loops ? (int64_t)60 * rate : (int64_t)loop;
  int64_t next = line;
  for (int64_t frame = 0, block = 0; frame < total; frame += period, ++block) {
    for (int32_t f = 0; f < period; ++f) {
      const double x = 2.0 * 3.14159265358979 * 110.0 *
                       (double)((frame + f) % rate) / rate;
      in[2 * f] = in[2 * f + 1] = 0.05f * (float)sin(x);
    }
    le_engine_process(e, out, in, (uint32_t)period);
    if (block % 16 != 0) continue; /* the app polls about every 33 ms */
    le_engine_get_snapshot(e, s);
    if (frame + period >= next) {
      report(loops ? "recording" : "overdubbing",
             (double)(frame + period) / rate / 60.0, s);
      next += line;
    }
    const int32_t st = s->tracks[track].state;
    if (!loops) {
      /* The first take closes into playing at the loop's length: overdub it
       * from then on. */
      if (st == LE_TRACK_PLAYING && le_engine_record(e, track) != LE_OK) {
        printf("the overdub was refused\n");
        return 4;
      }
    } else if (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING) {
      if (st == LE_TRACK_OVERDUBBING) le_engine_play(e, track);
      report("a take ended", (double)(frame + period) / rate / 60.0, s);
      if (++track == LE_MAX_TRACKS) break;
      if (arm(e, track, lanes, heard, (uint32_t)track + 1u) != LE_OK) {
        printf("track %d refused to record\n", track + 1);
        return 4;
      }
    }
  }
  le_engine_get_snapshot(e, s);
  report("done", 0.0, s);
  le_engine_destroy(e);
  printf("finished\n");
  return 0;
}
