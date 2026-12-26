/* bench_pitch_time.c — the #1179 Part 1 CPU spike (pitch and time core).
 *
 * Standalone harness built by bench_pitch_time.sh against the real engine
 * sources and the Signalsmith Stretch C shim. NOT part of the test gate; the
 * native-tests CI job smoke-runs it and native-bench-pitch-arm64 asserts the
 * proxy thresholds. Numbers and verdicts live in
 * docs/plan/2026-10-06-pitch-time-spike-findings.md.
 *
 * Scenarios (each over --seconds of simulated audio at --rate / --period):
 *   baseline  le_engine_process with 8 tracks x {1, 8} lanes of --loop-seconds
 *             content PLAYING, per-period cost. The control everything else is
 *             added to. Then the same loops kept at 44.1 kHz and converted
 *             as they play (SEG-288).
 *   head      the fractional read-head kernel (engine_read_head.h) over 8 and
 *             64 lanes at the five Speed factors and two tempo ratios, in a loop
 *             shaped like the mixer's lane loop; reported as the cost ADDED over
 *             the mixer's integer path (`lbuf[seg_base + position % len]`,
 *             which Part 2a keeps for identity heads). The identity head is
 *             timed too, as a row of its own.
 *   render    le_stretch_render_offline throughput (seconds of audio per
 *             second) for one --loop-seconds mono lane, both presets, +-12 st
 *             and the two tempo ratios; idle, then under load (a second engine
 *             paced at the period on a real-time thread). The renders run on
 *             their own SCHED_OTHER thread at nice +10, the cache worker's
 *             priority, and the report prints the policy and nice read back on
 *             that thread.
 *   inline    streaming le_stretch_process at --period output frames per call
 *             for 1 / 8 / 64 streams, hop-aligned and hop-staggered, plus one
 *             seek re-prime; informational (the plan's D2 does not stream it).
 *             Every operator new during the process calls, the seeks and a
 *             flush of each stream is counted (bench_alloc.cpp): any one
 *             fails the run, in every mode, since those three are the calls
 *             le_stretch.h names real-time safe.
 *   memory    live C++ heap per stretcher instance and the peak C++ heap
 *             during each render (bench_alloc.cpp counts operator new), from
 *             which the render's worker scratch = peak - one stretcher; bytes
 *             per rendered entry; peak RSS.
 *
 * Scheduling: SCHED_FIFO (priority BENCH_RT_PRIO, below the app's audio thread
 * at 80, so a run beside the app never starves its callback) is held only
 * around the timed per-period loops of baseline, head and inline, and dropped
 * back to SCHED_OTHER in between.
 *
 * Thresholds (--assert): the Pi 5 set, refused on anything but a Cortex-A76
 * unless --proxy, which swaps in the arm64 CI proxy set (p50 and throughput
 * only, at twice the margin). Under the Pi set, a baseline p99 over half the
 * period is reported on its own instead of failing the head gate: the plan
 * makes that a pre-existing finding for its own issue. --smoke: one second,
 * two-second loops, 48 kHz / 128 frames, no assertions.
 *
 * --part 1 or 2 runs half of the scenarios, so CI times the two halves on
 * two runners at once (#1771); each scenario is timed as in a whole run, and
 * each part judges the thresholds its scenarios measure. Part 1: baseline at
 * 1x, of loops at 44.1 kHz and at the Speed factors, the pitch bridge, head
 * and inline. Part 2:
 * baseline with Pre chains (plain and transposed), render and memory.
 *
 * --wav DIR writes listening files before the timing (32-bit float WAV, one
 * channel): the source; the source read through the head at 1/2x, 2x, 2.5x,
 * 4x and 8x forward and at 4x reversed, so the decimation can be heard; and
 * each render configuration's output.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <sys/sysctl.h>
#endif
#if defined(__linux__)
#include <sys/syscall.h>
#endif

#include "engine_own_rate.h"
#include "engine_read_head.h"
#include "segno_engine_api.h"
#include "../../stretch/le_stretch.h"

/* bench_alloc.cpp: the counting global operator new. */
long long bench_cxx_heap_live(void);
void bench_cxx_heap_reset_peak(void);
long long bench_cxx_heap_peak(void);
long long bench_cxx_heap_allocs(void);

/* Below the app's audio thread (SCHED_FIFO 80, segno.service), so the bench
 * run beside the app on the appliance can be preempted by its callback rather
 * than starving it. */
#define BENCH_RT_PRIO 70

/* ---------------- options ---------------- */

typedef struct {
  double seconds;      /* simulated audio per timed scenario */
  double loop_seconds; /* content length per lane */
  int32_t rate;        /* sample rate */
  int32_t period;      /* frames per callback */
  double budget_us;    /* 0 = period / rate */
  int do_assert;
  int proxy;
  int smoke;
  const char* wav_dir; /* NULL: no listening files */
  int part;            /* 0: every scenario; 1 or 2: that half (--part) */
} bench_opts;

static void usage(void) {
  fprintf(stderr,
          "bench_pitch_time [--smoke] [--seconds N] [--loop-seconds N] "
          "[--rate HZ] [--period FRAMES] [--budget-us N] [--assert] [--proxy] "
          "[--wav DIR] [--part 1|2]\n");
}

/* ---------------- timing ---------------- */

static double now_us(void) {
  struct timespec ts;
#if defined(__APPLE__)
  clock_gettime(CLOCK_MONOTONIC_RAW, &ts); /* ns granularity (mach ticks) */
#else
  clock_gettime(CLOCK_MONOTONIC, &ts);
#endif
  return (double)ts.tv_sec * 1e6 + (double)ts.tv_nsec / 1e3;
}

static void sleep_until_us(double target) {
  for (;;) {
    const double d = target - now_us();
    if (d <= 0) return;
    struct timespec ts;
    ts.tv_sec = (time_t)(d / 1e6);
    ts.tv_nsec = (long)((d - (double)ts.tv_sec * 1e6) * 1e3);
    nanosleep(&ts, NULL);
  }
}

typedef struct {
  double p50, p99, max, mean;
  size_t n;
} stats;

static int cmp_double(const void* a, const void* b) {
  const double x = *(const double*)a, y = *(const double*)b;
  return x < y ? -1 : x > y;
}

static stats stats_of(double* v, size_t n) {
  stats s = {0, 0, 0, 0, n};
  if (n == 0) return s;
  qsort(v, n, sizeof(double), cmp_double);
  double sum = 0;
  for (size_t i = 0; i < n; ++i) sum += v[i];
  size_t i50 = (size_t)ceil(0.50 * (double)n), i99 = (size_t)ceil(0.99 * (double)n);
  if (i50) i50--;
  if (i99) i99--;
  s.p50 = v[i50];
  s.p99 = v[i99];
  s.max = v[n - 1];
  s.mean = sum / (double)n;
  return s;
}

/* ---------------- machine ---------------- */

static char g_cpu_name[256] = "unknown";
static uint32_t g_cpu_part = 0; /* ARM "CPU part" (0xd0b = Cortex-A76) */

static void detect_cpu(void) {
#if defined(__APPLE__)
  size_t n = sizeof(g_cpu_name);
  if (sysctlbyname("machdep.cpu.brand_string", g_cpu_name, &n, NULL, 0) != 0) {
    snprintf(g_cpu_name, sizeof(g_cpu_name), "Apple (unknown)");
  }
#else
  FILE* f = fopen("/proc/cpuinfo", "r");
  if (f == NULL) return;
  char line[512];
  int have_name = 0;
  while (fgets(line, sizeof(line), f)) {
    char* colon = strchr(line, ':');
    if (colon == NULL) continue;
    if (!have_name && (strncmp(line, "model name", 10) == 0 ||
                       strncmp(line, "Model", 5) == 0 ||
                       strncmp(line, "Hardware", 8) == 0)) {
      const char* v = colon + 1;
      while (*v == ' ' || *v == '\t') v++;
      snprintf(g_cpu_name, sizeof(g_cpu_name), "%s", v);
      g_cpu_name[strcspn(g_cpu_name, "\n")] = 0;
      have_name = 1;
    }
    if (g_cpu_part == 0 && strncmp(line, "CPU part", 8) == 0) {
      g_cpu_part = (uint32_t)strtoul(colon + 1, NULL, 16);
    }
  }
  fclose(f);
  if (g_cpu_part != 0) {
    const char* arm = g_cpu_part == 0xd0b   ? "Cortex-A76"
                      : g_cpu_part == 0xd49 ? "Neoverse-N2"
                      : g_cpu_part == 0xd4f ? "Neoverse-V2"
                      : g_cpu_part == 0xd0c ? "Neoverse-N1"
                      : g_cpu_part == 0xd40 ? "Neoverse-V1"
                                            : "ARM (other)";
    /* without a model-name line the part is the whole label, not
     * "unknown" + part */
    const size_t len = have_name ? strlen(g_cpu_name) : 0;
    snprintf(g_cpu_name + len, sizeof(g_cpu_name) - len, "%s%s (part 0x%x)",
             have_name ? " / " : "", arm, g_cpu_part);
  }
#endif
}

/* ---------------- scheduling ---------------- */

/* The calling thread's policy, priority and nice, read back from the kernel
 * (not inferred from a call's return code). */
static void describe_sched(char* buf, size_t n) {
  int policy = 0;
  struct sched_param sp;
  memset(&sp, 0, sizeof(sp));
  pthread_getschedparam(pthread_self(), &policy, &sp);
  const char* name = policy == SCHED_FIFO ? "SCHED_FIFO"
                     : policy == SCHED_RR ? "SCHED_RR"
                                          : "SCHED_OTHER";
#if defined(__linux__)
  errno = 0;
  const int nice_v = getpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid));
#else
  errno = 0;
  const int nice_v = getpriority(PRIO_PROCESS, 0); /* process-wide here */
#endif
  if (policy == SCHED_FIFO || policy == SCHED_RR) {
    snprintf(buf, n, "%s %d", name, sp.sched_priority);
  } else if (errno == 0) {
    snprintf(buf, n, "%s, nice %d", name, nice_v);
  } else {
    snprintf(buf, n, "%s", name);
  }
}

/* Raises the calling thread to SCHED_FIFO BENCH_RT_PRIO for a timed loop and
 * records, once, what the kernel granted. A no-op where there is no real-time
 * scheduling. */
static char g_timed_sched[96] = "";

static void rt_enter(void) {
#if defined(__linux__)
  struct sched_param sp;
  memset(&sp, 0, sizeof(sp));
  sp.sched_priority = BENCH_RT_PRIO;
  const int rc = pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp);
  if (g_timed_sched[0] == 0) {
    char got[64];
    describe_sched(got, sizeof(got));
    snprintf(g_timed_sched, sizeof(g_timed_sched), "%s%s", got,
             rc == 0        ? ""
             : rc == EPERM ? " (SCHED_FIFO refused: EPERM)"
                           : " (SCHED_FIFO refused)");
  }
#else
  if (g_timed_sched[0] == 0) {
    char got[64];
    describe_sched(got, sizeof(got));
    snprintf(g_timed_sched, sizeof(g_timed_sched),
             "%s (no real-time scheduling on this platform)", got);
  }
#endif
}

/* Back to SCHED_OTHER between timed loops (setup, renders, reporting). */
static void rt_leave(void) {
#if defined(__linux__)
  struct sched_param sp;
  memset(&sp, 0, sizeof(sp));
  pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
#endif
}

/* Lowers the calling thread to nice +10, the cache worker's level. Per thread
 * on Linux (nice is a per-task attribute there); process-wide elsewhere,
 * which is why the renders run last. */
static void lower_to_worker_nice(void) {
#if defined(__linux__)
  setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
#else
  setpriority(PRIO_PROCESS, 0, 10);
#endif
}

/* Peak resident set (ru_maxrss never falls). */
static double peak_rss_bytes(void) {
  struct rusage ru;
  getrusage(RUSAGE_SELF, &ru);
#if defined(__APPLE__)
  return (double)ru.ru_maxrss; /* bytes */
#else
  return (double)ru.ru_maxrss * 1024.0; /* KiB */
#endif
}

/* ---------------- source signal (the D0 bench's) ---------------- */

static float* make_source(int32_t frames, int32_t sr) {
  float* s = (float*)calloc((size_t)frames, sizeof(float));
  const double freqs[] = {82.41, 220.0, 330.0, 587.33, 1244.5};
  const double amps[] = {0.28, 0.22, 0.16, 0.10, 0.06};
  for (int32_t i = 0; i < frames; ++i) {
    const double t = (double)i / sr;
    double x = 0;
    for (int k = 0; k < 5; ++k) {
      const double am = 0.7 + 0.3 * sin(2 * M_PI * (0.31 + 0.17 * k) * t);
      x += amps[k] * am * sin(2 * M_PI * freqs[k] * t);
    }
    s[i] = (float)x;
  }
  uint32_t rng = 12345u;
  const int32_t burst = sr * 30 / 1000;
  for (int32_t start = 0; start + sr / 2 <= frames; start += sr / 2) {
    for (int32_t i = 0; i < burst; ++i) {
      rng = rng * 1664525u + 1013904223u;
      const float u = (float)(rng >> 8) / 8388608.0f - 1.0f;
      s[start + i] += 0.4f * (float)exp(-6.0 * i / burst) * u;
    }
  }
  return s;
}

/* ---------------- a playing rig ---------------- */

typedef struct {
  le_engine* e;
  float* in;
  float* out;
  int32_t period;
} rig;

/* The rate the own-rate rows' loops are kept at (SEG-288). */
#define BENCH_OWN_RATE 44100

/* How a rig holds its loops: at the device's rate, or as recorded at
 * BENCH_OWN_RATE. */
static int g_rig_own_rate;

/* Track [t]'s loop as le_engine_import_own takes it, published. */
static int rig_import_own(le_engine* e, int32_t t, int lanes, const float* src,
                          int32_t frames, int32_t rate) {
  le_own_source s;
  memset(&s, 0, sizeof(s));
  s.lanes = lanes;
  s.frames = (int32_t)((int64_t)frames * BENCH_OWN_RATE / rate);
  s.rate = BENCH_OWN_RATE;
  s.len = frames;
  for (int l = 0; l < lanes; ++l) s.pcm[l] = src; /* its first frames */
  const int32_t lens[1] = {frames};
  return le_engine_import_own(e, t, 0, &s) == LE_OK &&
         le_engine_finalize_history(e, t, NULL, NULL, NULL, 0, 0, lens, 1) ==
             LE_OK;
}

/* A rig with `chains` set gives every lane a two-entry Pre chain (filter,
 * drive): off 1x no print engages, so the chains run live on the callback
 * (#1179 Part 2a review, L-D2). */
static int rig_create_chains(rig* r, const bench_opts* o, int lanes_per_track,
                             const float* src, int32_t frames, int chains);

static int rig_create(rig* r, const bench_opts* o, int lanes_per_track,
                      const float* src, int32_t frames) {
  return rig_create_chains(r, o, lanes_per_track, src, frames, 0);
}

static int rig_create_chains(rig* r, const bench_opts* o, int lanes_per_track,
                             const float* src, int32_t frames, int chains) {
  memset(r, 0, sizeof(*r));
  r->period = o->period;
  r->e = le_engine_create();
  if (r->e == NULL) return 0;
  if (le_engine_configure(r->e, o->rate, 2, 2, frames) != LE_OK) return 0;
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    if (g_rig_own_rate &&
        !rig_import_own(r->e, t, lanes_per_track, src, frames, o->rate)) {
      fprintf(stderr, "import track %d at its own rate failed\n", t);
      return 0;
    }
    for (int32_t l = 0; l < lanes_per_track && !g_rig_own_rate; ++l) {
      const int32_t rc = le_engine_import_track_lane(r->e, t, l, src, frames);
      if (rc != LE_OK) {
        fprintf(stderr, "import track %d lane %d failed: %d\n", t, l, rc);
        return 0;
      }
      if (chains &&
          (le_engine_set_lane_fx(r->e, t, l, 0, LE_FX_FILTER) != LE_OK ||
           le_engine_set_lane_fx(r->e, t, l, 1, LE_FX_DRIVE) != LE_OK ||
           le_engine_set_lane_fx_count(r->e, t, l, 2, 2) != LE_OK)) {
        fprintf(stderr, "chain on track %d lane %d failed\n", t, l);
        return 0;
      }
    }
  }
  if (le_engine_commit_session(r->e, frames, 0) != LE_OK) return 0;
  r->in = (float*)calloc((size_t)o->period * 2, sizeof(float));
  r->out = (float*)calloc((size_t)o->period * 2, sizeof(float));
  le_engine_process(r->e, r->out, r->in, 0); /* apply the commit */
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    if (le_engine_play(r->e, t) != LE_OK) return 0;
  }
  le_engine_process(r->e, r->out, r->in, 0);
  for (int k = 0; k < 200; ++k) le_engine_process(r->e, r->out, r->in, (uint32_t)o->period);
  return 1;
}

static void rig_destroy(rig* r) {
  if (r->e) le_engine_destroy(r->e);
  free(r->in);
  free(r->out);
}

/* ---------------- scenarios ---------------- */

static double g_budget_us;

static void print_row(const char* label, stats s) {
  printf("| %-34s | %8.1f | %8.1f | %8.1f | %8.1f | %6.1f%% | %6.1f%% |\n", label,
         s.p50, s.p99, s.max, s.mean, 100.0 * s.p50 / g_budget_us,
         100.0 * s.p99 / g_budget_us);
}

static void print_header(void) {
  printf("| scenario                           |  p50 us |  p99 us |  max us | mean us | p50/bud | p99/bud |\n");
  printf("|------------------------------------|---------|---------|---------|---------|---------|---------|\n");
}

/* The real mixer path at a Speed (#1179 Part 2a): le_engine_process with
 * every track read through its head at numer/denom (1/1 is the baseline). */
static stats scenario_baseline_chains(const bench_opts* o,
                                      int lanes_per_track, const float* src,
                                      int32_t frames, int numer, int denom,
                                      int chains, int semitones);

static stats scenario_baseline(const bench_opts* o, int lanes_per_track,
                               const float* src, int32_t frames, int numer,
                               int denom) {
  return scenario_baseline_chains(o, lanes_per_track, src, frames, numer,
                                  denom, 0, 0);
}

/* The pitch bridge (#1675): every track follows a 120 -> 100 BPM retime
 * with Pitch Unchanged and the cache capped so no stretch render lands, so
 * the timed loop is the mixer reading every lane through the bridge (two
 * grains per lane per frame, one alignment search per lane per hop). */
static stats scenario_bridge(const bench_opts* o, int lanes_per_track,
                             const float* src, int32_t frames) {
  rig r;
  memset(&r, 0, sizeof(r));
  r.period = o->period;
  r.e = le_engine_create();
  /* a whole number of 120 BPM beats */
  const int32_t beats = (int32_t)((int64_t)frames * 2 / o->rate);
  if (r.e == NULL || beats < 1 ||
      le_engine_configure(r.e, o->rate, 2, 2, 2 * frames) != LE_OK) {
    fprintf(stderr, "bridge rig failed\n");
    exit(3);
  }
  const int32_t len = (int32_t)((int64_t)beats * o->rate / 2);
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    for (int32_t l = 0; l < lanes_per_track; ++l) {
      if (le_engine_import_track_lane(r.e, t, l, src, len) != LE_OK) {
        fprintf(stderr, "bridge import failed\n");
        exit(3);
      }
    }
  }
  uint64_t request = 0;
  if (le_engine_commit_session(r.e, len, beats) != LE_OK ||
      le_engine_restore_tempo(r.e, 120.0f, LE_TEMPO_SOURCE_MANUAL) != LE_OK) {
    fprintf(stderr, "bridge commit failed\n");
    exit(3);
  }
  r.in = (float*)calloc((size_t)o->period * 2, sizeof(float));
  r.out = (float*)calloc((size_t)o->period * 2, sizeof(float));
  le_engine_process(r.e, r.out, r.in, 0);
  if (le_engine_set_follow_tempo(r.e, -1, 1, &request) != LE_OK) exit(3);
  (void)le_engine_set_fx_cache_cap(r.e, 1024); /* no stretch render fits */
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    if (le_engine_play(r.e, t) != LE_OK) exit(3);
  }
  for (int k = 0; k < 200; ++k) {
    le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
  }
  if (le_engine_set_tempo(r.e, 100.0f) != LE_OK) {
    fprintf(stderr, "bridge retime refused\n");
    exit(3);
  }
  /* past the swap window, so the timed loop is the steady bridge */
  for (int k = 0; k < 200; ++k) {
    le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
  }
  le_track_snapshot ts;
  le_engine_get_track(r.e, 0, &ts);
  if (ts.pitch_effective_cents != 0) {
    fprintf(stderr, "bridge not engaged (%d cents)\n",
            ts.pitch_effective_cents);
    exit(3);
  }
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * periods);
  le_snapshot* snap = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
    t[k] = now_us() - a;
    if ((k & 63) == 0) le_engine_get_snapshot(r.e, snap); /* the UI's poll */
  }
  rt_leave();
  free(snap);
  const stats st = stats_of(t, periods);
  free(t);
  rig_destroy(&r);
  return st;
}

/* Tracks the transposed scenario saw sounding their pitch when timing began,
 * the seconds the renders took, and the peak RSS after them. */
static int g_transposed_engaged;
static double g_transposed_render_s, g_transposed_rss;

/* Transposes every track to `semitones` and drives the rig (periods plus the
 * UI's cache poll) until every track sounds it, so the timed loop reads the
 * renders. The cap is raised to hold all of them: this measures the audio
 * thread with every print off and every chain live, not the cap policy. */
static void rig_transpose_all(rig* r, const bench_opts* o, int semitones) {
  (void)le_engine_set_fx_cache_cap(r->e, 4ll * 1024 * 1024 * 1024);
  for (int t = 0; t < LE_MAX_TRACKS; ++t) {
    uint64_t request = 0;
    if (le_engine_install_transpose(r->e, t, semitones, &request) != LE_OK) {
      fprintf(stderr, "transpose track %d refused\n", t);
      exit(3);
    }
  }
  const double start = now_us();
  le_snapshot* snap = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  int engaged = 0;
  while (now_us() - start < 600e6) {
    for (int k = 0; k < 64; ++k) {
      le_engine_process(r->e, r->out, r->in, (uint32_t)o->period);
    }
    le_engine_get_snapshot(r->e, snap); /* drives the cache, as the UI does */
    engaged = 0;
    for (int t = 0; t < LE_MAX_TRACKS; ++t) {
      engaged += snap->tracks[t].transpose_effective_st == semitones;
    }
    if (engaged == LE_MAX_TRACKS) break;
    struct timespec ts = {0, 2000000};
    nanosleep(&ts, NULL);
  }
  free(snap);
  g_transposed_engaged = engaged;
  g_transposed_render_s = (now_us() - start) / 1e6;
  g_transposed_rss = peak_rss_bytes();
}

static stats scenario_baseline_chains(const bench_opts* o,
                                      int lanes_per_track, const float* src,
                                      int32_t frames, int numer, int denom,
                                      int chains, int semitones) {
  rig r;
  if (!rig_create_chains(&r, o, lanes_per_track, src, frames, chains)) {
    fprintf(stderr, "baseline rig failed\n");
    exit(3);
  }
  if (numer != denom) {
    uint64_t request = 0;
    int32_t result = LE_ERR_NOT_READY;
    if (le_engine_set_speed(r.e, numer, denom, &request) != LE_OK) {
      fprintf(stderr, "set speed %d/%d refused\n", numer, denom);
      exit(3);
    }
    /* past the turn window, so the timed loop is the steady head path */
    for (int k = 0; k < 64; ++k) le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
    if (le_engine_read_request_result(r.e, request, &result) != LE_OK ||
        result != LE_OK) {
      fprintf(stderr, "set speed %d/%d not applied\n", numer, denom);
      exit(3);
    }
  }
  if (semitones != 0) rig_transpose_all(&r, o, semitones);
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * periods);
  le_snapshot* snap = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
    t[k] = now_us() - a;
    if ((k & 63) == 0) le_engine_get_snapshot(r.e, snap); /* the UI's poll */
  }
  rt_leave();
  free(snap);
  const stats s = stats_of(t, periods);
  free(t);
  rig_destroy(&r);
  return s;
}

static volatile float g_sink;

static stats scenario_head(const bench_opts* o, int total_lanes, double rate,
                           float** lane_bufs, int32_t len) {
  const int lanes_per_track = total_lanes / LE_MAX_TRACKS;
  le_read_head heads[LE_MAX_TRACKS];
  for (int t = 0; t < LE_MAX_TRACKS; ++t) {
    heads[t].reversed = 0;
    heads[t].origin = (double)(t * 977 % len);
    heads[t].rate = rate;
  }
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* tm = (double*)malloc(sizeof(double) * periods);
  float* acc = (float*)calloc((size_t)o->period, sizeof(float));
  int64_t base = 0;
  const int decimate = rate >= 2.0;
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    for (int32_t f = 0; f < o->period; ++f) {
      const int64_t pos = base + f;
      float sum = 0.0f;
      for (int t = 0; t < LE_MAX_TRACKS; ++t) {
        const double idx = le_head_index(&heads[t], pos, len);
        for (int l = 0; l < lanes_per_track; ++l) {
          const float* buf = lane_bufs[t * lanes_per_track + l];
          sum += decimate ? le_head_sample_decimated(buf, len, idx, rate, 0)
                          : le_head_sample(buf, len, idx);
        }
      }
      acc[f] = sum;
    }
    base += o->period;
    tm[k] = now_us() - a;
    g_sink = acc[(k * 7) % (size_t)o->period];
  }
  rt_leave();
  free(acc);
  const stats s = stats_of(tm, periods);
  free(tm);
  return s;
}

/* The control the head's cost is ADDED to: the mixer's integer read as it is
 * today and as Part 2a keeps it for identity heads, one `position % len` per
 * track per frame and one `lbuf[seg_base + trk_pos]` load per lane
 * (engine_process.c mix loop), in the same loop shape as scenario_head. */
static stats scenario_int(const bench_opts* o, int total_lanes,
                          float** lane_bufs, int32_t len) {
  const int lanes_per_track = total_lanes / LE_MAX_TRACKS;
  int64_t origin[LE_MAX_TRACKS];
  for (int t = 0; t < LE_MAX_TRACKS; ++t) origin[t] = t * 977 % len;
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* tm = (double*)malloc(sizeof(double) * periods);
  float* acc = (float*)calloc((size_t)o->period, sizeof(float));
  int64_t base = 0;
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    for (int32_t f = 0; f < o->period; ++f) {
      const int64_t pos = base + f;
      float sum = 0.0f;
      for (int t = 0; t < LE_MAX_TRACKS; ++t) {
        const int64_t trk_pos = (pos + origin[t]) % len;
        for (int l = 0; l < lanes_per_track; ++l) {
          sum += lane_bufs[t * lanes_per_track + l][trk_pos];
        }
      }
      acc[f] = sum;
    }
    base += o->period;
    tm[k] = now_us() - a;
    g_sink = acc[(k * 7) % (size_t)o->period];
  }
  rt_leave();
  free(acc);
  const stats s = stats_of(tm, periods);
  free(tm);
  return s;
}

typedef struct {
  int cheaper;
  float semitones;
  double ratio;
} render_cfg;

/* One render of a mono lane: returns x real time and stores the peak C++ heap
 * the call held above what was live before it (the stretcher plus the
 * render's scratch; the entry itself, `out`, is the caller's and is not in
 * it). */
static double scenario_render_once(const render_cfg* c, const float* src,
                                   int32_t frames, int32_t sr,
                                   double* peak_heap_bytes) {
  const int32_t out_frames = (int32_t)llround((double)frames * c->ratio);
  float* out = (float*)calloc((size_t)out_frames, sizeof(float));
  const float* in[1] = {src};
  float* outs[1] = {out};
  const long long before = bench_cxx_heap_live();
  bench_cxx_heap_reset_peak();
  const double a = now_us();
  const int32_t rc = le_stretch_render_offline(in, frames, 1, sr, c->ratio,
                                               c->semitones, 8000.0f / (float)sr,
                                               c->cheaper, 7u, 1, outs, out_frames);
  const double el = (now_us() - a) / 1e6;
  *peak_heap_bytes = (double)(bench_cxx_heap_peak() - before);
  free(out);
  if (rc != LE_STRETCH_OK) {
    fprintf(stderr, "render failed: %d\n", rc);
    exit(3);
  }
  return ((double)frames / sr) / el; /* x real time */
}

/* The renders, on a thread of their own at the cache worker's priority. */
typedef struct {
  const render_cfg* cfgs;
  int n;
  const float* src;
  int32_t frames;
  int32_t rate;
  double* xrt;       /* [n] x real time */
  double* peak_heap; /* [n] bytes */
  char sched[96];    /* read back on the thread */
} render_job;

static void* render_thread_main(void* p) {
  render_job* j = (render_job*)p;
  lower_to_worker_nice();
  describe_sched(j->sched, sizeof(j->sched));
  for (int c = 0; c < j->n; ++c) {
    j->xrt[c] = scenario_render_once(&j->cfgs[c], j->src, j->frames, j->rate,
                                     &j->peak_heap[c]);
  }
  return NULL;
}

static void run_render_job(render_job* j) {
  pthread_t th;
  if (pthread_create(&th, NULL, render_thread_main, j) != 0) {
    fprintf(stderr, "render thread failed\n");
    exit(3);
  }
  pthread_join(th, NULL);
}

typedef struct {
  const bench_opts* o;
  const float* src;
  int32_t frames;
  volatile int stop;
  volatile int running;
  char sched[96];
} load_thread_args;

/* The load: a second engine paced at the period on a real-time thread, as
 * the app's callback would be (at BENCH_RT_PRIO, like the timed loops). */
static void* load_thread_main(void* p) {
  load_thread_args* a = (load_thread_args*)p;
  rig r;
  if (!rig_create(&r, a->o, 1, a->src, a->frames)) {
    a->running = -1;
    return NULL;
  }
  rt_enter();
  describe_sched(a->sched, sizeof(a->sched));
  a->running = 1;
  const double period_us = 1e6 * a->o->period / a->o->rate;
  double next = now_us();
  while (!a->stop) {
    le_engine_process(r.e, r.out, r.in, (uint32_t)a->o->period);
    next += period_us;
    sleep_until_us(next);
  }
  rt_leave();
  rig_destroy(&r);
  return NULL;
}

/* operator new calls the inline scenario saw inside le_stretch_process,
 * le_stretch_seek and le_stretch_flush: each must stay 0. */
static long long g_allocs_process, g_allocs_seek, g_allocs_flush;

static stats scenario_inline(const bench_opts* o, int streams, int staggered,
                             const float* src, int32_t frames) {
  le_stretch** st = (le_stretch**)calloc((size_t)streams, sizeof(le_stretch*));
  int64_t* pos = (int64_t*)calloc((size_t)streams, sizeof(int64_t));
  float* in = (float*)calloc((size_t)o->period, sizeof(float));
  float* out = (float*)calloc((size_t)o->period, sizeof(float));
  const float* ins[1] = {in};
  float* outs[1] = {out};
  for (int i = 0; i < streams; ++i) {
    st[i] = le_stretch_create(1, o->rate, 1, (uint32_t)(100 + i));
    le_stretch_set_semitones(st[i], 3.0f, 8000.0f / (float)o->rate);
    if (staggered) {
      int32_t prime = (int32_t)((int64_t)le_stretch_interval_samples(st[i]) * i / streams);
      while (prime > 0) {
        const int32_t n = prime < o->period ? prime : o->period;
        for (int32_t f = 0; f < n; ++f) in[f] = src[(pos[i] + f) % frames];
        pos[i] += n;
        le_stretch_process(st[i], ins, n, outs, n);
        prime -= n;
      }
    }
  }
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* tm = (double*)malloc(sizeof(double) * periods);
  const long long allocs_before = bench_cxx_heap_allocs();
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    for (int i = 0; i < streams; ++i) {
      for (int32_t f = 0; f < o->period; ++f) in[f] = src[(pos[i] + f) % frames];
      pos[i] += o->period;
      le_stretch_process(st[i], ins, o->period, outs, o->period);
    }
    tm[k] = now_us() - a;
    g_sink = out[0];
  }
  rt_leave();
  g_allocs_process += bench_cxx_heap_allocs() - allocs_before;
  /* what is left after the last input, a period at a time */
  const long long flush_before = bench_cxx_heap_allocs();
  for (int i = 0; i < streams; ++i) {
    for (int32_t left = le_stretch_output_latency(st[i]); left > 0;
         left -= o->period) {
      le_stretch_flush(st[i], outs, left < o->period ? left : o->period);
    }
  }
  g_allocs_flush += bench_cxx_heap_allocs() - flush_before;
  for (int i = 0; i < streams; ++i) le_stretch_destroy(st[i]);
  free(st);
  free(pos);
  free(in);
  free(out);
  const stats s = stats_of(tm, periods);
  free(tm);
  return s;
}

static double scenario_seek_us(const bench_opts* o, const float* src) {
  le_stretch* s = le_stretch_create(1, o->rate, 1, 5u);
  const int32_t n = le_stretch_block_samples(s) + le_stretch_interval_samples(s);
  const float* ins[1] = {src};
  double total = 0;
  for (int k = 0; k < 8; ++k) {
    le_stretch_reset(s);
    const long long allocs_before = bench_cxx_heap_allocs();
    const double a = now_us();
    le_stretch_seek(s, ins, n, 1.0);
    total += now_us() - a;
    g_allocs_seek += bench_cxx_heap_allocs() - allocs_before;
  }
  le_stretch_destroy(s);
  return total / 8.0;
}

/* Live C++ heap per mono stretcher instance (exact: bench_alloc.cpp counts
 * every operator new the shim and the library make). */
static double scenario_memory_per_instance(const bench_opts* o, int cheaper) {
  const long long before = bench_cxx_heap_live();
  le_stretch* st[16];
  for (int i = 0; i < 16; ++i) {
    st[i] = le_stretch_create(1, o->rate, cheaper, (uint32_t)i);
  }
  const long long after = bench_cxx_heap_live();
  for (int i = 0; i < 16; ++i) le_stretch_destroy(st[i]);
  return (double)(after - before) / 16.0;
}

/* ---------------- listening files (--wav) ---------------- */

static void put_u32(FILE* f, uint32_t v) {
  const unsigned char b[4] = {(unsigned char)v, (unsigned char)(v >> 8),
                              (unsigned char)(v >> 16), (unsigned char)(v >> 24)};
  fwrite(b, 1, 4, f);
}

static void put_u16(FILE* f, uint16_t v) {
  const unsigned char b[2] = {(unsigned char)v, (unsigned char)(v >> 8)};
  fwrite(b, 1, 2, f);
}

/* `x` as DIR/name.wav: one channel of 32-bit float (WAVE_FORMAT_IEEE_FLOAT,
 * with the fact chunk that format asks for). Exits on an I/O failure. */
static void write_wav(const char* dir, const char* name, const float* x,
                      int32_t frames, int32_t rate) {
  char path[1024];
  snprintf(path, sizeof(path), "%s/%s.wav", dir, name);
  FILE* f = fopen(path, "wb");
  if (f == NULL) {
    fprintf(stderr, "--wav: cannot write %s: %s\n", path, strerror(errno));
    exit(3);
  }
  const uint32_t data = (uint32_t)frames * 4u;
  fwrite("RIFF", 1, 4, f);
  put_u32(f, 4u + (8u + 18u) + (8u + 4u) + (8u + data));
  fwrite("WAVE", 1, 4, f);
  fwrite("fmt ", 1, 4, f);
  put_u32(f, 18u);
  put_u16(f, 3u); /* IEEE float */
  put_u16(f, 1u);
  put_u32(f, (uint32_t)rate);
  put_u32(f, (uint32_t)rate * 4u);
  put_u16(f, 4u);
  put_u16(f, 32u);
  put_u16(f, 0u); /* no extension */
  fwrite("fact", 1, 4, f);
  put_u32(f, 4u);
  put_u32(f, (uint32_t)frames);
  fwrite("data", 1, 4, f);
  put_u32(f, data);
  for (int32_t i = 0; i < frames; ++i) {
    uint32_t bits;
    memcpy(&bits, &x[i], 4);
    put_u32(f, bits);
  }
  if (fclose(f) != 0) {
    fprintf(stderr, "--wav: cannot write %s: %s\n", path, strerror(errno));
    exit(3);
  }
  printf("- %s (%d frames)\n", path, frames);
}

typedef struct {
  const char* name;
  double rate;
  int32_t reversed;
} wav_head;

/* The listening files (see the header): the source, the source read through
 * the head (one lap at each rate, so a faster head is a shorter file), and
 * each render configuration. */
static void dump_wavs(const bench_opts* o, const float* src, int32_t frames,
                      const render_cfg* cfgs, const char* const* cfg_files,
                      int n_cfgs) {
  printf("## listening files (--wav)\n\n");
  write_wav(o->wav_dir, "source", src, frames, o->rate);
  const wav_head heads[] = {{"head-1_2x", 0.5, 0},   {"head-2x", 2.0, 0},
                            {"head-2.5x", 2.5, 0},   {"head-4x", 4.0, 0},
                            {"head-8x", 8.0, 0},     {"head-4x-reversed", 4.0, 1}};
  for (size_t k = 0; k < sizeof(heads) / sizeof(heads[0]); ++k) {
    const le_read_head h = {heads[k].reversed, 0.0, heads[k].rate};
    const int32_t n = (int32_t)((double)frames / heads[k].rate);
    float* y = (float*)malloc(sizeof(float) * (size_t)n);
    for (int32_t pos = 0; pos < n; ++pos) {
      y[pos] = le_head_read(src, frames, &h, le_head_index(&h, pos, frames));
    }
    write_wav(o->wav_dir, heads[k].name, y, n, o->rate);
    free(y);
  }
  for (int c = 0; c < n_cfgs; ++c) {
    const int32_t n = (int32_t)llround((double)frames * cfgs[c].ratio);
    float* y = (float*)calloc((size_t)n, sizeof(float));
    const float* in[1] = {src};
    float* out[1] = {y};
    if (le_stretch_render_offline(in, frames, 1, o->rate, cfgs[c].ratio,
                                  cfgs[c].semitones, 8000.0f / (float)o->rate,
                                  cfgs[c].cheaper, 7u, 1, out, n) != LE_STRETCH_OK) {
      fprintf(stderr, "--wav: render %s failed\n", cfg_files[c]);
      exit(3);
    }
    write_wav(o->wav_dir, cfg_files[c], y, n, o->rate);
    free(y);
  }
  printf("\n");
}

/* ---------------- main ---------------- */

typedef struct {
  const char* what;
  double value, limit;
  int pass;
} verdict;

static verdict g_verdicts[64];
static int g_nverdicts;

static void judge(const char* what, double value, double limit, int at_most) {
  verdict* v = &g_verdicts[g_nverdicts++];
  v->what = what;
  v->value = value;
  v->limit = limit;
  v->pass = at_most ? value <= limit : value >= limit;
}

int main(int argc, char** argv) {
  bench_opts o = {60.0, 30.0, 96000, 64, 0.0, 0, 0, 0, NULL, 0};
  for (int i = 1; i < argc; ++i) {
    if (!strcmp(argv[i], "--smoke")) o.smoke = 1;
    else if (!strcmp(argv[i], "--assert")) o.do_assert = 1;
    else if (!strcmp(argv[i], "--proxy")) o.proxy = 1;
    else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) o.seconds = atof(argv[++i]);
    else if (!strcmp(argv[i], "--loop-seconds") && i + 1 < argc) o.loop_seconds = atof(argv[++i]);
    else if (!strcmp(argv[i], "--rate") && i + 1 < argc) o.rate = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--period") && i + 1 < argc) o.period = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--budget-us") && i + 1 < argc) o.budget_us = atof(argv[++i]);
    else if (!strcmp(argv[i], "--wav") && i + 1 < argc) o.wav_dir = argv[++i];
    else if (!strcmp(argv[i], "--part") && i + 1 < argc) o.part = atoi(argv[++i]);
    else { usage(); return 2; }
  }
  if (o.part < 0 || o.part > 2) {
    usage();
    return 2;
  }
  if (o.smoke) {
    o.seconds = 1.0;
    o.loop_seconds = 2.0;
    o.rate = 48000;
    o.period = 128;
    o.do_assert = 0;
  }
  if (o.budget_us <= 0) o.budget_us = 1e6 * o.period / o.rate;
  g_budget_us = o.budget_us;
  detect_cpu();
  if (o.do_assert && !o.proxy && g_cpu_part != 0xd0b) {
    fprintf(stderr,
            "--assert carries the Pi 5 (Cortex-A76) thresholds; this is %s. "
            "Use --assert --proxy for the arm64 CI proxy set.\n",
            g_cpu_name);
    return 2;
  }
  /* what the timed loops get: raise once, read it back, drop again */
  rt_enter();
  rt_leave();

  printf("# bench_pitch_time\n\n");
  printf("- CPU: %s\n- timed loops (baseline, head, inline): %s, held only "
         "for the loop\n",
         g_cpu_name, g_timed_sched);
  printf("- rate %d Hz, period %d frames, budget %.1f us, %.0f s per scenario, "
         "%.0f s loops%s\n",
         o.rate, o.period, o.budget_us, o.seconds, o.loop_seconds,
         o.smoke ? " (smoke)" : "");
  if (o.part != 0) {
    printf("- part %d of 2: %s\n", o.part,
           o.part == 1 ? "baseline, of 44.1 kHz loops and at the Speed "
                         "factors, bridge, head, inline"
                       : "baseline with Pre chains, render, memory");
  }
  printf("\n");
  /* Which half runs (--part). */
  const int part1 = o.part != 2, part2 = o.part != 1;

  const int32_t frames = (int32_t)(o.loop_seconds * o.rate);
  float* src = make_source(frames, o.rate);

  enum { kCfgs = 6 };
  const render_cfg cfgs[kCfgs] = {{1, 12.0f, 1.0}, {1, -12.0f, 1.0}, {1, 0.0f, 0.75},
                                  {1, 0.0f, 4.0 / 3.0}, {0, 12.0f, 1.0}, {0, 0.0f, 0.75}};
  const char* cfg_names[kCfgs] = {"cheaper +12 st ratio 1", "cheaper -12 st ratio 1",
                                  "cheaper stretch 0.75", "cheaper stretch 4/3",
                                  "default +12 st ratio 1", "default stretch 0.75"};
  const char* cfg_files[kCfgs] = {"render-cheaper-up12", "render-cheaper-down12",
                                  "render-cheaper-stretch-0.75", "render-cheaper-stretch-4_3",
                                  "render-default-up12", "render-default-stretch-0.75"};
  if (o.wav_dir != NULL) dump_wavs(&o, src, frames, cfgs, cfg_files, kCfgs);

  /* baseline */
  printf("## baseline (le_engine_process, 8 tracks PLAYING)\n\n");
  print_header();
  stats base1 = {0}, base8 = {0}, speed_worst = {0}, speed_worst8 = {0};
  stats chained = {0}, transposed = {0};
  if (part1) {
    base1 = scenario_baseline(&o, 1, src, frames, 1, 1);
    print_row("8 tracks x 1 lane", base1);
    base8 = scenario_baseline(&o, 8, src, frames, 1, 1);
    print_row("8 tracks x 8 lanes", base8);
    /* Every loop read through the filter that brings it to the device's rate
     * (SEG-288, informational). */
    g_rig_own_rate = 1;
    for (int lanes = 1; lanes <= 8; lanes += 7) {
      char label[64];
      snprintf(label, sizeof(label), "8 tracks x %d lane%s of 44.1 kHz", lanes,
               lanes > 1 ? "s" : "");
      print_row(label, scenario_baseline(&o, lanes, src, frames, 1, 1));
    }
    g_rig_own_rate = 0;
    /* The same mixer at 1/2x, 4x and 8x (the Part 2a gate on the real mixer
     * path): every read through the head, decimated at 4x and 8x. */
    const int factors[3][2] = {{1, 2}, {4, 1}, {8, 1}};
    speed_worst = base1;
    speed_worst8 = base8;
    for (int f = 0; f < 3; ++f) {
      for (int lanes = 1; lanes <= 8; lanes += 7) {
        const stats s = scenario_baseline(&o, lanes, src, frames, factors[f][0],
                                          factors[f][1]);
        char label[64];
        snprintf(label, sizeof(label), "8 tracks x %d lane%s at %d/%d", lanes,
                 lanes > 1 ? "s" : "", factors[f][0], factors[f][1]);
        print_row(label, s);
        stats* worst = lanes == 1 ? &speed_worst : &speed_worst8;
        if (o.proxy ? s.p50 > worst->p50 : s.p99 > worst->p99) *worst = s;
      }
    }
  }
  if (part2) {
    /* The appliance rig: 8 x 8 with a Pre chain on every lane at 8x, so no
     * print engages and every chain runs live. */
    chained = scenario_baseline_chains(&o, 8, src, frames, 8, 1, 1, 0);
    print_row("8 x 8 with Pre chains at 8/1", chained);
    /* ...and every track transposed (#1179 Part 3a review, M3): the reads
     * come from the renders, prints stay off, every chain runs live. */
    transposed = scenario_baseline_chains(&o, 8, src, frames, 8, 1, 1, 7);
    print_row("8 x 8, Pre chains, 8/1, all +7 st", transposed);
  }
  if (part1) {
    /* The pitch bridge (#1675, informational): the mixer with every lane
     * keeping its pitch through a retime while its stretch is pending. */
    print_row("8 tracks x 1 lane bridged 120->100",
              scenario_bridge(&o, 1, src, frames));
    print_row("8 tracks x 8 lanes bridged 120->100",
              scenario_bridge(&o, 8, src, frames));
  }
  if (part2) {
    printf("\n- transposed rig: %d of 8 tracks sounding +7 st when timed; "
           "renders took %.1f s; peak RSS after them %.0f MiB\n",
           g_transposed_engaged, g_transposed_render_s,
           g_transposed_rss / 1048576.0);
  }
  printf("\n");

  double worst_added_p50[2] = {0, 0}, worst_added_p99[2] = {0, 0};
  int allocated = 0;
  if (part1) {
    /* head */
    printf("## head (engine_read_head.h kernel; 'added' = minus the mixer's "
           "integer read)\n\n");
    print_header();
    const double rates[] = {0.5, 2.0, 4.0, 8.0, 0.75, 4.0 / 3.0};
    const char* rate_names[] = {"1/2x", "2x", "4x", "8x", "ratio 0.75", "ratio 4/3"};
    const int lane_counts[] = {8, 64};
    for (int lc = 0; lc < 2; ++lc) {
      const int lanes = lane_counts[lc];
      float** bufs = (float**)calloc((size_t)lanes, sizeof(float*));
      for (int l = 0; l < lanes; ++l) {
        bufs[l] = (float*)malloc(sizeof(float) * (size_t)frames);
        memcpy(bufs[l], src, sizeof(float) * (size_t)frames);
      }
      const stats ctl = scenario_int(&o, lanes, bufs, frames);
      char label[64];
      snprintf(label, sizeof(label), "%d lanes integer read (control)", lanes);
      print_row(label, ctl);
      const stats id = scenario_head(&o, lanes, 1.0, bufs, frames);
      snprintf(label, sizeof(label), "%d lanes identity head", lanes);
      print_row(label, id);
      for (int r = 0; r < 6; ++r) {
        const stats s = scenario_head(&o, lanes, rates[r], bufs, frames);
        snprintf(label, sizeof(label), "%d lanes %s", lanes, rate_names[r]);
        print_row(label, s);
        const double ap50 = s.p50 - ctl.p50 > 0 ? s.p50 - ctl.p50 : 0;
        const double ap99 = s.p99 - ctl.p99 > 0 ? s.p99 - ctl.p99 : 0;
        if (ap50 > worst_added_p50[lc]) worst_added_p50[lc] = ap50;
        if (ap99 > worst_added_p99[lc]) worst_added_p99[lc] = ap99;
      }
      printf("| %-34s | %8.1f | %8.1f |          |          | %6.1f%% | %6.1f%% |\n",
             lc == 0 ? "8 lanes worst ADDED" : "64 lanes worst ADDED",
             worst_added_p50[lc], worst_added_p99[lc], 100.0 * worst_added_p50[lc] / g_budget_us,
             100.0 * worst_added_p99[lc] / g_budget_us);
      for (int l = 0; l < lanes; ++l) free(bufs[l]);
      free(bufs);
    }
    printf("\n");

    /* inline (informational) */
    const int stream_counts[] = {1, 8, 64};
    stats inl[3][2];
    for (int sc = 0; sc < 3; ++sc) {
      for (int stg = 0; stg < 2; ++stg) {
        inl[sc][stg] = scenario_inline(&o, stream_counts[sc], stg, src, frames);
      }
    }
    const double seek_us = scenario_seek_us(&o, src);
    printf("## inline (streaming le_stretch_process, %d frames per call; informational)\n\n", o.period);
    print_header();
    for (int sc = 0; sc < 3; ++sc) {
      char label[64];
      snprintf(label, sizeof(label), "%d streams aligned", stream_counts[sc]);
      print_row(label, inl[sc][0]);
      snprintf(label, sizeof(label), "%d streams staggered", stream_counts[sc]);
      print_row(label, inl[sc][1]);
    }
    printf("\nseek re-prime (block + interval frames): %.1f us (%.1f%% of the period)\n",
           seek_us, 100.0 * seek_us / g_budget_us);
    allocated = g_allocs_process != 0 || g_allocs_seek != 0 || g_allocs_flush != 0;
    printf("operator new calls in process / seek / flush: %lld / %lld / %lld%s\n\n",
           g_allocs_process, g_allocs_seek, g_allocs_flush,
           allocated ? " (FAIL: these are the real-time calls)" : "");
  }

  double per_cheaper = 0, loaded_cheaper_min = 1e9, scratch_max = 0;
  if (part2) {
    /* memory per instance */
    per_cheaper = scenario_memory_per_instance(&o, 1);
    const double per_default = scenario_memory_per_instance(&o, 0);

    /* render: last, because outside Linux nice +10 is process-wide */
    double idle[kCfgs], loaded[kCfgs], idle_heap[kCfgs], loaded_heap[kCfgs];
    render_job idle_job = {cfgs, kCfgs, src, frames, o.rate, idle, idle_heap, ""};
    run_render_job(&idle_job);

    load_thread_args la;
    memset(&la, 0, sizeof(la));
    la.o = &o;
    la.src = src;
    la.frames = frames;
    pthread_t lt;
    pthread_create(&lt, NULL, load_thread_main, &la);
    while (la.running == 0) usleep(1000);
    render_job loaded_job = {cfgs, kCfgs, src, frames, o.rate, loaded, loaded_heap, ""};
    if (la.running > 0) {
      run_render_job(&loaded_job);
    } else {
      for (int c = 0; c < kCfgs; ++c) loaded[c] = loaded_heap[c] = 0;
    }
    la.stop = 1;
    pthread_join(lt, NULL);

    printf("## render (le_stretch_render_offline, %.0f s mono, x real time)\n\n", o.loop_seconds);
    printf("| configuration              |   idle |   loaded | peak heap KiB | scratch KiB |\n");
    printf("|----------------------------|--------|----------|---------------|-------------|\n");
    for (int c = 0; c < kCfgs; ++c) {
      if (cfgs[c].cheaper && loaded[c] < loaded_cheaper_min) loaded_cheaper_min = loaded[c];
      const double peak = idle_heap[c] > loaded_heap[c] ? idle_heap[c] : loaded_heap[c];
      const double scratch = peak - (cfgs[c].cheaper ? per_cheaper : per_default);
      if (scratch > scratch_max) scratch_max = scratch;
      printf("| %-26s | %6.1fx | %7.1fx | %13.0f | %11.0f |\n", cfg_names[c], idle[c],
             loaded[c], peak / 1024.0, scratch / 1024.0);
    }
    printf("\nrenderer thread (read back): %s; load thread (read back): %s\n\n",
           idle_job.sched, la.running > 0 ? la.sched : "FAILED");

    printf("## memory\n\n");
    printf("- stretcher live heap per mono instance: cheaper %.0f KiB, default %.0f KiB\n",
           per_cheaper / 1024.0, per_default / 1024.0);
    printf("- render worker scratch (peak C++ heap during a render minus one "
           "stretcher), worst recipe: %.0f KiB\n",
           scratch_max / 1024.0);
    printf("- rendered entry: %d frames x 4 = %.1f MiB per mono lane (the "
           "caller's buffer, outside the scratch)\n",
           frames, (double)frames * 4.0 / 1048576.0);
    printf("- peak RSS: %.0f MiB\n\n", peak_rss_bytes() / 1048576.0);
  }

  /* verdicts, each in the part that measures it */
  int baseline_over = 0;
  if (o.do_assert) {
    if (o.proxy) {
      if (part1) {
        judge("head added p50 at 8 lanes <= 5% of period", 100.0 * worst_added_p50[0] / g_budget_us, 5.0, 1);
        judge("head added p50 at 64 lanes <= 17% of period", 100.0 * worst_added_p50[1] / g_budget_us, 17.0, 1);
      }
      if (part2) {
        judge("render cheaper under load >= 40x real time", loaded_cheaper_min, 40.0, 0);
      }
      if (part1) {
        judge("mixer at 1/2x, 4x, 8x p50 (8 lanes) <= 25% of period",
              100.0 * speed_worst.p50 / g_budget_us, 25.0, 1);
        /* 27, not half the Pi's 50 (#1192): on the CI runner this row is the
         * mixer's own cost, not a margin under it. Seventeen 20 s runs read
         * 24.24 to 24.80 (sd 0.25), and the plan's 60 s reads about 0.9
         * higher (25.36, 25.40), so 25 failed on a shared machine's noise.
         * 27 sits 1.6 points over the worst reading and still fails a
         * regression of the size this gate is for: a head path that loses its
         * decimation or the integer path costs tens of percent. */
        judge("mixer at 1/2x, 4x, 8x p50 (64 lanes) <= 27% of period",
              100.0 * speed_worst8.p50 / g_budget_us, 27.0, 1);
      }
      /* The live-chain row is the appliance's question (plan decision 27):
       * it prints here and is judged on the Pi only. */
    } else {
      if (part1) {
        judge("head added p99 at 8 lanes <= 10% of period", 100.0 * worst_added_p99[0] / g_budget_us, 10.0, 1);
        judge("head added p99 at 64 lanes <= 35% of period", 100.0 * worst_added_p99[1] / g_budget_us, 35.0, 1);
        /* The plan's carve-out: a baseline that is already over half the
         * period is the engine's own finding, reported here for an issue of
         * its own, not a failure of the head. */
        if (100.0 * base1.p99 / g_budget_us <= 50.0) {
          judge("baseline p99 + head added p99 (8 lanes) <= 50% of period",
                100.0 * (base1.p99 + worst_added_p99[0]) / g_budget_us, 50.0, 1);
        } else {
          baseline_over = 1;
        }
      }
      if (part2) {
        judge("render cheaper under load >= 20x real time", loaded_cheaper_min, 20.0, 0);
      }
      if (part1) {
        judge("mixer at 1/2x, 4x, 8x p99 (8 lanes) <= 50% of period",
              100.0 * speed_worst.p99 / g_budget_us, 50.0, 1);
        judge("mixer at 1/2x, 4x, 8x p99 (64 lanes) <= 50% of period",
              100.0 * speed_worst8.p99 / g_budget_us, 50.0, 1);
      }
      if (part2) {
        judge("8 x 8 with live Pre chains at 8x p99 <= 50% of period",
              100.0 * chained.p99 / g_budget_us, 50.0, 1);
        judge("8 x 8, chains, 8x, all transposed p99 <= 50% of period",
              100.0 * transposed.p99 / g_budget_us, 50.0, 1);
        judge("transposed rig: every track sounding its pitch",
              (double)g_transposed_engaged, (double)LE_MAX_TRACKS, 0);
      }
    }
    if (part2) {
      judge("render worker scratch under 1 MiB", scratch_max / 1048576.0, 1.0, 1);
      judge("stretcher heap per instance (cheaper) <= 4 MiB", per_cheaper / 1048576.0, 4.0, 1);
    }
    printf("## verdict (%s thresholds%s)\n\n", o.proxy ? "arm64 proxy" : "Pi 5",
           o.part == 1 ? ", part 1 of 2" : o.part == 2 ? ", part 2 of 2" : "");
    if (baseline_over) {
      printf("- NOTE: baseline p99 alone is %.1f%% of the period, over 50%%: a "
             "pre-existing finding for its own issue; the baseline + head gate "
             "is not judged\n",
             100.0 * base1.p99 / g_budget_us);
    }
    int failed = 0;
    for (int i = 0; i < g_nverdicts; ++i) {
      printf("- %s: %s (%.2f vs %.2f)\n", g_verdicts[i].pass ? "PASS" : "FAIL",
             g_verdicts[i].what, g_verdicts[i].value, g_verdicts[i].limit);
      if (!g_verdicts[i].pass) failed++;
    }
    printf("\n%s\n", failed ? "THRESHOLDS FAILED" : "ALL THRESHOLDS MET");
    if (allocated) printf("ALLOCATED IN A REAL-TIME CALL (see inline)\n");
    free(src);
    return failed || allocated ? 1 : 0;
  }
  free(src);
  printf("(no assertions requested)\n");
  return allocated ? 1 : 0;
}
