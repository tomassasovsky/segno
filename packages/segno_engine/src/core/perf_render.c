#include "engine_read_head.h"
#include "../stretch/le_stretch.h" /* Transpose's source renders (#1179) */
#include "engine_cache.h" /* LE_CACHE_SOURCE_SEED / _FOLD_MS: the same render */
#include "engine_platform.h" /* le_platform_name_thread */
#include "engine_fade.h"
/*
 * perf_render.c — see perf_render.h.
 *
 * CONTROL-THREAD OWNERSHIP for le_perf_render_begin/poll/track_status/cancel
 * (the only callers touching `engine->perf_render`). Everything between
 * begin and done/cancel runs on the dedicated render worker thread this file
 * spawns; the worker never touches the audio callback, the command ring, or
 * any live engine state — it reads exclusively from the capture directory on
 * disk (see perf_render.h), so a render has no live-engine dependency at all
 * beyond the `engine*` handle used to reach `engine->perf_render` from the
 * control-thread API calls.
 *
 * Every lane of a track has its own stems (#1824): `stems/dry/track<c>-
 * lane<l>.wav` and `stems/wet/track<c>-lane<l>.wav`, listed in
 * `stems/stems.json`. The lanes share the track's transport, so each is
 * rebuilt from the same facts with its own images, mix and chain.
 *
 * Dry pass (part 7): a per-lane stem is reconstructed as unity-gain loop
 * content — volume/mute are NOT baked into the stem's samples. They remain
 * expressed only in the arm/disarm snapshots + events.log, for the `.als`
 * generator (parts 9-10) to turn into mixer/track-activator automation on
 * top of this stem, the same way a real DAW workflow bounces a dry stem once
 * and then automates its fader rather than destructively baking gain changes
 * into the audio.
 *
 * Wet pass + master reconstruction (part 8): mirrors what the live engine's
 * mix_tracks_frame/output_bus_frame (engine_process.c) actually computed —
 * each lane's volume/mute gate its dry content *before* its logged FX chain (the
 * live mix order: `wl = audible ? loopsample*vol : 0`, then fx_apply_chain),
 * summed across channels, then the capture bus's output chain (and, under
 * Follow output, its level and mute). The capture taps sit before the global
 * master gain and the master limiter, so neither is replayed here. A take
 * armed before capture destinations (#1853) was captured after both, with
 * lane routes it did not record, so it gets no master (#1855). This
 * uses the engine's OWN fx_apply_chain/le_fx_prepare/le_fx_entry_reset
 * (engine_fx.h) rather than reimplementing per-effect DSP — a fresh, heap-
 * owned `le_fx_state` per channel, never touching any live engine state, so
 * the no-live-engine-dependency guarantee above still holds. A hosted
 * LE_FX_PLUGIN slot's `fx->plugin[slot]` stays NULL on this fresh state, so
 * fx_apply_chain already renders it as dry passthrough with no special-
 * casing here (fx_plugin_process's own documented NULL behavior) — the
 * chain data recorded in the manifest (already carrying each plugin entry's
 * `type`/`plugin` fields, part 6) is what part 10's `.als` generator reads to
 * surface the passthrough.
 *
 * Memory (#1747): every channel renders together a block of
 * LE_PR_BLOCK_FRAMES at a time, its stems written as they go, so the render
 * holds the work (each channel's images and segment table, its chains, one
 * block of each signal) and never a buffer the capture's length. A cancel
 * is seen at the next block, and removes the files it had begun.
 */
#include "perf_render.h"

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h> /* nanosleep (le_perf_render_hold_for_test) */

#include "engine_wav.h"      /* le_wav_open/append/seal: the one WAV writer,
                              * whose output is byte-identical to
                              * wav_codec's encodeFloat32 */
#include "engine_fx.h"       /* fx_apply_chain, le_fx_prepare, le_fx_entry_reset,
                              * le_fx_free_octaver — reused verbatim for the wet
                              * pass, not reimplemented */
#include "engine_memory.h"  /* le_mem_wait: the images it reads (SEG-300) */
#include "engine_private.h" /* le_engine, le_perf_capture, LE_MAX_TRACKS */
#include "json_read.h"
#include "segno_engine_api.h" /* le_command_code, le_command, LE_MAX_LANES */
#include "perf_log_ring.h"    /* le_perf_log_code */
#include "perf_render.h"

#if defined(_WIN32)
#include <direct.h> /* _mkdir */
#include <windows.h>
#include <io.h> /* _commit */
#else
#include <pthread.h>
#include <sys/stat.h> /* mkdir */
#include <unistd.h>   /* fsync */
#endif
#if defined(__linux__)
#include <sys/resource.h> /* setpriority */
#include <sys/syscall.h>  /* SYS_gettid */
#endif

/* ---- tuning ---- */
#define LE_PR_PATH_MAX 960
#define LE_PR_FULL_PATH_MAX (LE_PR_PATH_MAX + 64)
#define LE_PR_EVENTS_ENTRY_BYTES 28 /* matches perf_drain.c's on-disk layout,
                                    * docs/formats/performance-event-log-format.md */
#define LE_PR_MAX_SEGMENTS 4096 /* per-track content-source transitions; a
                                * scripted-storm session could retire many
                                * layers, but a single performance realistically
                                * never approaches this */

/* ---- portable thread shim (mirrors perf_drain.c's own; duplicated per
 * translation unit rather than shared, matching this codebase's existing
 * one-file-branch-by-platform convention for background threads). ---- */
#if defined(_WIN32)
typedef HANDLE le_pr_thread_t;
static void le_pr_worker_main(void* arg);
static DWORD WINAPI le_pr_win_trampoline(LPVOID arg) {
  le_pr_worker_main(arg);
  return 0;
}
static int le_pr_thread_start(le_pr_thread_t* out, void* arg) {
  *out = CreateThread(NULL, 0, le_pr_win_trampoline, arg, 0, NULL);
  return *out != NULL;
}
static void le_pr_thread_join(le_pr_thread_t th) {
  WaitForSingleObject(th, INFINITE);
  CloseHandle(th);
}
static int le_pr_mkdir_one(const char* path) {
  if (path[0] == '\0') return 1;
  if (_mkdir(path) == 0) return 1;
  return errno == EEXIST;
}
#else
typedef pthread_t le_pr_thread_t;
static void le_pr_worker_main(void* arg);
static void* le_pr_posix_trampoline(void* arg) {
  le_pr_worker_main(arg);
  return NULL;
}
static int le_pr_thread_start(le_pr_thread_t* out, void* arg) {
  return pthread_create(out, NULL, le_pr_posix_trampoline, arg) == 0;
}
static void le_pr_thread_join(le_pr_thread_t th) { pthread_join(th, NULL); }
static int le_pr_mkdir_one(const char* path) {
  if (path[0] == '\0') return 1;
  if (mkdir(path, 0755) == 0) return 1;
  return errno == EEXIST;
}
#endif

static int le_pr_mkdir_recursive(const char* path) {
  char buf[LE_PR_PATH_MAX];
  snprintf(buf, sizeof(buf), "%s", path);
  size_t len = strlen(buf);
  while (len > 0 && (buf[len - 1] == '/' || buf[len - 1] == '\\')) {
    buf[--len] = '\0';
  }
  for (size_t i = 1; i < len; ++i) {
    if (buf[i] == '/' || buf[i] == '\\') {
      const char sep = buf[i];
      buf[i] = '\0';
      if (!le_pr_mkdir_one(buf)) return 0;
      buf[i] = sep;
    }
  }
  return le_pr_mkdir_one(buf);
}

/* ---- render session ---- */

typedef struct le_pr_track_result {
  _Atomic int32_t channel;
  _Atomic int32_t succeeded;
} le_pr_track_result;

struct le_perf_render {
  le_engine* engine;
  le_pr_thread_t thread;

  _Atomic int running; /* cleared by le_perf_render_cancel to end the loop
                        * early, at the next block (#1747) */
  _Atomic int done;
  _Atomic int progress_pct;
  _Atomic int track_count; /* number of valid entries in results[] so far */
  _Atomic int32_t result;  /* terminal LE_* status, valid once done == 1 */

  le_pr_track_result results[LE_MAX_TRACKS];

  char capture_dir[LE_PR_PATH_MAX];

  /* A remake's alone (le_perf_remake_begin): what to make, owned, NULL for a
   * take's own render; the file it goes to; and how many of its frames can be
   * read there. */
  char* spec;
  char out[LE_PR_PATH_MAX];
  _Atomic uint64_t frames;
};

/* ---- minimal fixed-format WAV reader (this project's own WavCodec output
 * only: a 44-byte header, format code 3 = IEEE float, fmt chunk size 16, no
 * extra chunks before `data` — see packages/wav_codec/lib/src/wav.dart. Not a
 * general WAV parser. ---- */
/* How often a render could not read sound that may be there, for want of
 * memory or a failing drive: tells a track that another render can bring from
 * one whose sound is gone (SEG-327). */
static _Atomic uint32_t g_pr_starved = 0;

static uint32_t le_pr_starved_count(void) {
  return atomic_load_explicit(&g_pr_starved, memory_order_relaxed);
}

/* Passes on [memory], counted when there was none. */
static void* le_pr_starved(void* memory) {
  if (memory == NULL) {
    atomic_fetch_add_explicit(&g_pr_starved, 1u, memory_order_relaxed);
  }
  return memory;
}

/* Opens a file of a take's sound, counted when it is there and does not. */
static FILE* le_pr_open_sound(const char* path) {
  errno = 0;
  FILE* f = fopen(path, "rb");
  if (f == NULL && errno != ENOENT) le_pr_starved(NULL);
  return f;
}

/* Closes it, counted when the drive failed a read. */
static void le_pr_close_sound(FILE* f) {
  if (ferror(f)) le_pr_starved(NULL);
  fclose(f);
}

/* Memory for [samples] of an image, old Undo steps given up for it when it is
 * short (SEG-300). The render's own thread. */
static float* le_pr_image_alloc(size_t samples) {
  const size_t bytes = samples * sizeof(float);
  return (float*)le_pr_starved(
      le_mem_wait((int64_t)bytes, 0) ? malloc(bytes) : NULL);
}

/* The frame count of a WAV in the fixed format le_pr_read_wav_channel
 * reads, from its header alone; -1 when it does not read. */
static int32_t le_pr_wav_frames(const char* path) {
  FILE* f = le_pr_open_sound(path);
  if (f == NULL) return -1;
  unsigned char header[44];
  const int ok = fread(header, 1, sizeof(header), f) == sizeof(header);
  le_pr_close_sound(f);
  if (!ok || memcmp(header, "RIFF", 4) != 0 ||
      memcmp(header + 36, "data", 4) != 0) {
    return -1;
  }
  const uint16_t channels = (uint16_t)(header[22] | (header[23] << 8));
  const uint32_t data_bytes =
      (uint32_t)header[40] | ((uint32_t)header[41] << 8) |
      ((uint32_t)header[42] << 16) | ((uint32_t)header[43] << 24);
  if (channels == 0) return -1;
  return (int32_t)(data_bytes / sizeof(float) / channels);
}

static float* le_pr_read_wav_channel(const char* path, int32_t channel,
                                     int32_t* out_frames) {
  *out_frames = 0;
  FILE* f = le_pr_open_sound(path);
  if (f == NULL) return NULL;
  unsigned char header[44];
  if (fread(header, 1, sizeof(header), f) != sizeof(header) ||
      memcmp(header, "RIFF", 4) != 0 || memcmp(header + 8, "WAVE", 4) != 0 ||
      memcmp(header + 12, "fmt ", 4) != 0 || memcmp(header + 36, "data", 4) != 0) {
    le_pr_close_sound(f);
    return NULL;
  }
  const uint16_t format = (uint16_t)(header[20] | (header[21] << 8));
  const uint16_t channels = (uint16_t)(header[22] | (header[23] << 8));
  const uint32_t data_bytes = (uint32_t)header[40] | ((uint32_t)header[41] << 8) |
                             ((uint32_t)header[42] << 16) |
                             ((uint32_t)header[43] << 24);
  if (format != 3 || channels == 0 || data_bytes == 0 || channel < 0 ||
      channel >= channels) {
    le_pr_close_sound(f);
    return NULL;
  }
  const int32_t total_samples = (int32_t)(data_bytes / sizeof(float));
  const int32_t frames = total_samples / channels;
  float* mono = le_pr_image_alloc((size_t)frames);
  if (mono == NULL) {
    le_pr_close_sound(f);
    return NULL;
  }
  /* A mono source reads straight through, a multi-channel one reads
   * [channel] (0 for a clean take, 0 or 1 for a heard image's side). */
  float* scratch =
      (float*)le_pr_starved(malloc((size_t)channels * sizeof(float)));
  if (scratch == NULL) {
    free(mono);
    le_pr_close_sound(f);
    return NULL;
  }
  int ok = 1;
  for (int32_t i = 0; i < frames && ok; ++i) {
    if (fread(scratch, sizeof(float), (size_t)channels, f) !=
        (size_t)channels) {
      ok = 0;
      break;
    }
    mono[i] = scratch[channel];
  }
  free(scratch);
  le_pr_close_sound(f);
  if (!ok) {
    free(mono);
    return NULL;
  }
  *out_frames = frames;
  return mono;
}

/* Reads a retired-layer raw PCM file (part 5: interleaved by lane, no
 * header; #1713: then the heard images of the lanes in [heard_mask], a
 * (L, R) pair per lane, interleaved the same way) and returns [lane]'s
 * samples (#1824): its clean take for [plane] 0, its heard image's left or
 * right side for 1 or 2 (NULL when the lane has none). A lane past the
 * file's [lane_count] (it was not active when the layer retired) reads as
 * silence of the layer's length: the lane held nothing the pass wrote. */
static float* le_pr_read_layer_lane(const char* path, int32_t frame_count,
                                    int32_t lane_count, uint32_t heard_mask,
                                    int32_t lane, int plane) {
  int32_t heard_n = 0;
  for (uint32_t b = heard_mask; b != 0u; b &= b - 1u) ++heard_n;
  if (frame_count <= 0 || lane_count <= 0 || lane_count > LE_MAX_LANES ||
      lane < 0 || lane >= LE_MAX_LANES ||
      (heard_mask >> lane_count) != 0u || plane < 0 || plane > 2 ||
      (plane > 0 && !((heard_mask >> lane) & 1u))) {
    return NULL;
  }
  if (lane >= lane_count) {
    float* silent = le_pr_image_alloc((size_t)frame_count);
    if (silent != NULL) memset(silent, 0, (size_t)frame_count * sizeof(float));
    return silent;
  }
  const size_t width = (size_t)lane_count + 2 * (size_t)heard_n;
  if ((size_t)frame_count > SIZE_MAX / (sizeof(float) * width)) return NULL;
  FILE* f = le_pr_open_sound(path);
  if (f == NULL) return NULL;
  float* all = le_pr_image_alloc((size_t)frame_count * width);
  if (all == NULL) {
    le_pr_close_sound(f);
    return NULL;
  }
  const size_t want = (size_t)frame_count * width;
  const size_t got = fread(all, sizeof(float), want, f);
  const int complete = got == want && fgetc(f) == EOF && !ferror(f);
  le_pr_close_sound(f);
  if (!complete) {
    free(all);
    return NULL;
  }
  float* mono = le_pr_image_alloc((size_t)frame_count);
  if (mono == NULL) {
    free(all);
    return NULL;
  }
  /* The lane's image is its pair in the heard section, after the pairs of
   * the lanes below it that have one. */
  int32_t pair = 0;
  for (int32_t l = 0; l < lane; ++l) pair += (int32_t)((heard_mask >> l) & 1u);
  const float* from =
      plane == 0 ? all + (size_t)lane
                 : all + (size_t)frame_count * (size_t)lane_count +
                       2 * (size_t)pair + (size_t)(plane - 1);
  const size_t stride = plane == 0 ? (size_t)lane_count : 2 * (size_t)heard_n;
  for (int32_t i = 0; i < frame_count; ++i) mono[i] = from[(size_t)i * stride];
  free(all);
  return mono;
}

/* ---- performance.json access ---- */

typedef struct le_pr_manifest {
  int32_t sample_rate;
  uint64_t capture_frames;
  /* The PERF_ARMED transport fact (#262): the master loop phase at the exact
   * audio-thread frame the capture armed, read from events.log — NOT from the
   * race-stale armSnapshot.clockFrame the control thread sampled before lane
   * capture (that anchor was deleted, no fallback; events.log version 4).
   * `perf_arm_present` is 0 for a pre-4 capture with no such fact, and then the
   * arm image and the no-lock RECORD_END phase both fall to phase 0 — a pre-4
   * capture has no supported anchor. */
  int perf_arm_present;
  int32_t perf_arm_position;   /* master clock.position at the arm frame */
  int32_t perf_arm_master_len; /* master loop length at arm; 0 = no master */
  int32_t perf_arm_iteration;  /* loop_iteration at arm (multi-loop sub-cycle) */
  /* The engine frame (mod 2^32) of capture frame 0 (events.log 13, #941): the
   * live FX clock at frame f is perf_arm_fx_clock + f, so a render anchors
   * its octaver hops where the live chain's were. 0 for an older capture. */
  uint32_t perf_arm_fx_clock;
  const le_json_value* arm_tracks;    /* armSnapshot.tracks array, or NULL */
  const le_json_value* disarm_tracks; /* disarmSnapshot.tracks array, or NULL */
  const le_json_value* arm_track_chains; /* armSnapshot.trackChains, or NULL */
  const le_json_value* layers;        /* layers array, or NULL */
  /* The capture lost facts to a full log ring (SEG-50): no stem of it can be
   * trusted, and every one fails. */
  int log_overruns;
  /* Required capture policy: both taps follow selected output FX. Follow
   * additionally replays that bus's level/mute; neither includes hardware
   * Mono/Balance, global master gain, or limiter. */
  int32_t arm_follow_output;
  /* armSnapshot.captureBus (default 0) and its outputLevel / outputMuted at
   * arm, the replay's starting point under followOutput. */
  int32_t arm_capture_bus;
  float arm_output_level;
  int32_t arm_output_muted;
  uint32_t capture_mask;
  const le_json_value* arm_output;
  uint32_t output_enabled_mask;
  /* armSnapshot.latencyOffsetFrames: the record offset an overdub's write
   * head trails the read head by (#1808), 0 when absent. */
  int32_t latency_offset;
  /* Whether the render writes stems/wet/master.wav: not for an arm snapshot
   * written before capture destinations (#1855). Those builds captured the
   * master after the master gain and limiter, and did not record the lanes'
   * output routes, so no master rebuilt from the lanes matches the captured
   * one. */
  int rebuilds_master;
  /* A remake's spec (le_perf_remake_begin), or NULL. It is about one track,
   * and every chain of that is read from it instead of the arm snapshot. */
  const le_json_value* spec;
  int spec_unmuted;           /* nothing of the track is muted */
  int spec_centred;           /* no lane of it is panned */
  const _Atomic int* running; /* 0 also ends the loading */
} le_pr_manifest;

/* Whether `arm` is an arm snapshot as the builds before capture destinations
 * (f9d8de318, 2026-10-01) wrote it (#1853): FX stages version 1 and no key
 * those builds did not write, so no capture policy or mask and no master
 * chain. The same rule as PerformanceArmSnapshot.writtenBeforeDestinations
 * (performance_repository). Those builds tapped the first two enabled
 * outputs after the master gain and limiter, with no destination level or
 * mute in between: such a snapshot reads as followOutput false on bus 0,
 * with captureMask 3 when channel_layout says the master is stereo. */
static int le_pr_arm_before_destinations(const le_json_value* arm) {
  static const char* const keys[] = {
      "masterGain", "limiterOn", "limiterCeiling", "latencyOffsetFrames",
      "tempoBpm",   "fxStagesVersion", "tracks", "monitors", "trackChains"};
  const le_json_value* stages = le_json_get(arm, "fxStagesVersion");
  if (stages == NULL || stages->type != LE_JSON_NUMBER ||
      stages->number_value != 1) {
    return 0;
  }
  for (const le_json_value* m = arm->first_child; m != NULL;
       m = m->next_sibling) {
    int known = 0;
    for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]) && !known; ++k) {
      known = (size_t)m->key_len == strlen(keys[k]) &&
              strncmp(m->key, keys[k], (size_t)m->key_len) == 0;
    }
    if (!known) return 0;
  }
  return 1;
}

/* Parses [text], [length] bytes long, into nodes that arena->nodes holds,
 * owned by the caller even when this fails. */
static int32_t le_pr_parse_json(const char* text, size_t length,
                                le_json_arena* arena, le_json_value** out) {
  size_t nodes = 1;
  for (size_t i = 0; i < length; ++i) {
    nodes += text[i] == ':' || text[i] == ',' || text[i] == '[';
  }
  if (nodes > (size_t)INT_MAX || nodes > SIZE_MAX / sizeof(le_json_value)) {
    return LE_ERR_INVALID;
  }
  arena->nodes = (le_json_value*)malloc(nodes * sizeof(le_json_value));
  arena->capacity = (int)nodes;
  arena->used = 0;
  if (arena->nodes == NULL) return LE_ERR_DEVICE;
  *out = le_json_parse(text, arena);
  return *out == NULL ? LE_ERR_INVALID : LE_OK;
}

/* Reads and parses the file [name] of the take in [dir]. [text] and
 * arena->nodes hold it, owned by the caller even when this fails. */
static int32_t le_pr_read_json(const char* dir, const char* name, char** text,
                               le_json_arena* arena, le_json_value** out) {
  char path[LE_PR_FULL_PATH_MAX];
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  FILE* f = fopen(path, "rb");
  if (f == NULL) return LE_ERR_INVALID;
  long size = -1;
  if (fseek(f, 0, SEEK_END) == 0) size = ftell(f);
  /* json_read indexes the text with an int: keep it addressable. */
  if (size <= 0 || size >= INT_MAX || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return LE_ERR_INVALID;
  }
  *text = (char*)malloc((size_t)size + 1);
  if (*text == NULL) {
    fclose(f);
    return LE_ERR_DEVICE;
  }
  const size_t got = fread(*text, 1, (size_t)size, f);
  fclose(f);
  if (got != (size_t)size) return LE_ERR_INVALID; /* a short read */
  (*text)[got] = '\0';
  return le_pr_parse_json(*text, got, arena, out);
}

/* Loads and validates performance.json. Returns LE_OK, LE_ERR_INVALID for a
 * missing, short, unparseable or invalid manifest, or LE_ERR_DEVICE when the
 * worker cannot allocate. The parser arena is sized from the complete text:
 * every JSON value after the root follows a ':' (object member), a '['
 * (first array element) or a ',' (later element/member), so counting those
 * bytes bounds the node count without a second parser (punctuation inside
 * strings only overestimates). arena->nodes is owned by the caller even on
 * failure. */
static int32_t le_pr_load_manifest(const char* dir, char** out_text,
                                   le_json_arena* arena,
                                   le_json_value** out_root,
                                   le_pr_manifest* out) {
  char* text = NULL;
  le_json_value* root = NULL;
  const int32_t parsed =
      le_pr_read_json(dir, "performance.json", &text, arena, &root);
  if (parsed != LE_OK) {
    free(text);
    return parsed;
  }

  out->sample_rate = (int32_t)le_json_number(le_json_get(root, "sample_rate"), 0);
  out->capture_frames =
      (uint64_t)le_json_number(le_json_get(root, "capture_frames"), 0);
  const le_json_value* arm = le_json_get(root, "armSnapshot");
  const int before_destinations = le_pr_arm_before_destinations(arm);
  if (before_destinations) {
    const le_json_value* channels = le_json_get(
        le_json_get(root, "channel_layout"), "master_channels");
    if (channels == NULL || channels->type != LE_JSON_NUMBER ||
        channels->number_value != 2) {
      free(text);
      return LE_ERR_INVALID;
    }
  }
  const le_json_value* policy = le_json_get(arm, "followOutput");
  if (!before_destinations &&
      (policy == NULL || policy->type != LE_JSON_BOOL)) {
    free(text);
    return LE_ERR_INVALID;
  }
  /* The master phase anchor is NOT read from armSnapshot any more — the
   * PERF_ARMED fact in events.log supplies it (#262). le_pr_fill_perf_armed
   * populates perf_arm_* after the log is loaded. */
  out->arm_tracks = arm != NULL ? le_json_get(arm, "tracks") : NULL;
  out->arm_track_chains = arm != NULL ? le_json_get(arm, "trackChains") : NULL;
  const le_json_value* disarm = le_json_get(root, "disarmSnapshot");
  out->disarm_tracks = disarm != NULL ? le_json_get(disarm, "tracks") : NULL;
  out->layers = le_json_get(root, "layers");
  out->log_overruns = le_json_number(le_json_get(root, "log_overruns"), 0) > 0;
  out->arm_follow_output = before_destinations ? 0 : policy->bool_value;
  const le_json_value* bus = le_json_get(arm, "captureBus");
  const double bus_number = le_json_number(bus, 0);
  if (bus != NULL && (bus->type != LE_JSON_NUMBER || !isfinite(bus_number) ||
      bus_number < 0 || bus_number >= LE_MAX_OUTPUT_BUSES ||
      floor(bus_number) != bus_number)) {
    free(text);
    return LE_ERR_INVALID;
  }
  out->arm_capture_bus = (int32_t)bus_number;
  const le_json_value* mask = le_json_get(arm, "captureMask");
  const double mask_number = before_destinations ? 3 : le_json_number(mask, 0);
  if (!before_destinations &&
      (mask == NULL || mask->type != LE_JSON_NUMBER || !isfinite(mask_number) ||
       mask_number < 1 || mask_number > UINT32_MAX ||
       floor(mask_number) != mask_number)) {
    free(text);
    return LE_ERR_INVALID;
  }
  out->capture_mask = (uint32_t)mask_number;
  const uint32_t selected_pair = 3u << (2 * out->arm_capture_bus);
  if ((out->capture_mask & ~selected_pair) != 0) {
    free(text);
    return LE_ERR_INVALID;
  }
  const le_json_value* level = le_json_get(arm, "outputLevel");
  const double level_number = le_json_number(level, 1);
  const le_json_value* muted = le_json_get(arm, "outputMuted");
  const le_json_value* enabled = le_json_get(arm, "outputEnabledMask");
  const double enabled_number = le_json_number(enabled, UINT32_MAX);
  if ((level != NULL && (level->type != LE_JSON_NUMBER ||
        !isfinite(level_number) || level_number < 0 || level_number > 1)) ||
      (muted != NULL && muted->type != LE_JSON_BOOL) ||
      (enabled != NULL && (enabled->type != LE_JSON_NUMBER ||
        !isfinite(enabled_number) || enabled_number < 0 ||
        enabled_number > UINT32_MAX || floor(enabled_number) != enabled_number))) {
    free(text);
    return LE_ERR_INVALID;
  }
  const double offset_number =
      le_json_number(le_json_get(arm, "latencyOffsetFrames"), 0);
  out->latency_offset = isfinite(offset_number) && offset_number > 0 &&
                                offset_number < INT32_MAX
                            ? (int32_t)offset_number
                            : 0;
  out->arm_output_level = (float)level_number;
  out->arm_output_muted = le_json_bool(muted, 0);
  out->output_enabled_mask = (uint32_t)enabled_number;
  out->arm_output = arm;
  out->rebuilds_master = !before_destinations;
  *out_text = text;
  *out_root = root;
  return LE_OK;
}

/* Finds channel `channel`'s track entry within a `tracks` array (either
 * armSnapshot's or disarmSnapshot's), or NULL if the channel is absent. The
 * wet pass needs the track-level `volume`/`muted` fields this returns
 * directly, alongside the lane lookup below (which shares this scan). */
static const le_json_value* le_pr_find_track(const le_json_value* tracks,
                                             int32_t channel) {
  if (tracks == NULL) return NULL;
  const int n = le_json_length(tracks);
  for (int i = 0; i < n; ++i) {
    const le_json_value* track = le_json_at(tracks, i);
    if ((int32_t)le_json_number(le_json_get(track, "channel"), -1) == channel) {
      return track;
    }
  }
  return NULL;
}

/* Finds channel `channel`'s entry for lane [lane] within a `tracks` array,
 * or NULL if the channel is absent or has no such lane. */
static const le_json_value* le_pr_find_lane(const le_json_value* tracks,
                                            int32_t channel, int32_t lane) {
  const le_json_value* track = le_pr_find_track(tracks, channel);
  if (track == NULL) return NULL;
  const le_json_value* lanes = le_json_get(track, "lanes");
  const int lane_n = le_json_length(lanes);
  for (int l = 0; l < lane_n; ++l) {
    const le_json_value* entry = le_json_at(lanes, l);
    if ((int32_t)le_json_number(le_json_get(entry, "lane"), -1) == lane) {
      return entry;
    }
  }
  return NULL;
}

typedef struct le_pr_log_entry {
  uint64_t frame;
  int ordinal; /* file order preserves same-frame callback command ordering */
  le_log_command cmd;
} le_pr_log_entry;

/* Whether the take [channel] ended at log entry [i] was dropped on that same
 * frame, having played nothing: cleared as it finished, or cleared while it
 * recorded (the Clear is logged before the finalize it causes). */
static int le_pr_take_dropped(const le_pr_log_entry* log, int log_count, int i,
                              int32_t channel) {
  int j = i;
  while (j > 0 && log[j - 1].frame == log[i].frame) --j;
  for (; j < log_count && log[j].frame == log[i].frame; ++j) {
    if ((log[j].cmd.code == LE_CMD_CLEAR ||
         log[j].cmd.code == LE_CMD_UNDO_TO_EMPTY) &&
        log[j].cmd.arg_i == channel) {
      return 1;
    }
  }
  return 0;
}

/* Snapshot material and callback-confirmed restored material both own stems,
 * including a restore that was cleared again before the disarm snapshot. */
static int le_pr_collect_channels(const le_pr_manifest* m,
                                  const le_pr_log_entry* log, int log_count,
                                  int32_t* out, int cap) {
  int n = 0;
  for (int pass = 0; pass < 2; ++pass) {
    const le_json_value* tracks = pass == 0 ? m->arm_tracks : m->disarm_tracks;
    const int count = le_json_length(tracks);
    for (int i = 0; i < count && n < cap; ++i) {
      const le_json_value* track = le_json_at(tracks, i);
      char state[16];
      if (pass == 0 && le_json_string(le_json_get(track, "state"), state, sizeof(state)) &&
          strcmp(state, "empty") == 0) continue; /* metadata, until an applied source */
      const int32_t channel =
          (int32_t)le_json_number(le_json_get(track, "channel"), -1);
      if (channel < 0 || channel >= LE_MAX_TRACKS) continue;
      int seen = 0;
      for (int k = 0; k < n; ++k) {
        if (out[k] == channel) {
          seen = 1;
          break;
        }
      }
      if (!seen) out[n++] = channel;
    }
  }
  for (int i = 0; i < log_count && n < cap; ++i) {
    int32_t channel;
    if (log[i].cmd.code == LE_PLOG_SOURCE_APPLIED ||
        log[i].cmd.code == LE_PLOG_SOURCE_TRANSPORT) {
      channel = log[i].cmd.restore_log.channel;
    } else if (log[i].cmd.code == LE_PLOG_RECORD_END) {
      /* A take cleared before the disarm (SEG-50), unless it was dropped on
       * the frame it ended, having played nothing. */
      channel = log[i].cmd.take.channel;
      if (le_pr_take_dropped(log, log_count, i, channel)) continue;
    } else {
      continue;
    }
    if (channel < 0 || channel >= LE_MAX_TRACKS) continue;
    int seen = 0;
    for (int k = 0; k < n; ++k) if (out[k] == channel) seen = 1;
    if (!seen) out[n++] = channel;
  }
  return n;
}

/* How many lanes [channel] renders (#1824): up to the last lane that holds
 * material somewhere, a snapshot's take or a layer's lane, so a lane added
 * during the take renders too, and a lane that never held any (listed empty
 * at the arm, or counted active) does not. At least lane 0. */
static int32_t le_pr_channel_lanes(const le_pr_manifest* m,
                                   int32_t channel) {
  int32_t n = 1;
  for (int pass = 0; pass < 2; ++pass) {
    const le_json_value* track =
        le_pr_find_track(pass == 0 ? m->arm_tracks : m->disarm_tracks, channel);
    const le_json_value* lanes = le_json_get(track, "lanes");
    for (int i = 0; i < le_json_length(lanes); ++i) {
      const le_json_value* entry = le_json_at(lanes, i);
      if (le_json_get(entry, "pcmRef") == NULL) continue;
      const int32_t lane =
          (int32_t)le_json_number(le_json_get(entry, "lane"), -1);
      if (lane + 1 > n) n = lane + 1;
    }
  }
  for (int i = 0; i < le_json_length(m->layers); ++i) {
    const le_json_value* v = le_json_at(m->layers, i);
    if ((int32_t)le_json_number(le_json_get(v, "channel"), -1) != channel) {
      continue;
    }
    const int32_t count =
        (int32_t)le_json_number(le_json_get(v, "lane_count"), 1);
    if (count > n) n = count;
  }
  return n > LE_MAX_LANES ? LE_MAX_LANES : n;
}

/* ---- events.log access ---- */



static int le_pr_frame_cmp(const void* a, const void* b) {
  const le_pr_log_entry* ea = (const le_pr_log_entry*)a;
  const le_pr_log_entry* eb = (const le_pr_log_entry*)b;
  if (ea->frame < eb->frame) return -1;
  if (ea->frame > eb->frame) return 1;
  return (ea->ordinal > eb->ordinal) - (ea->ordinal < eb->ordinal);
}

/* Loads and frame-sorts every entry in events.log. Returns the entry count
 * (0 if the file is missing/empty/unreadable — a render with no log is
 * still valid, it just has no stitching transitions beyond the snapshots
 * themselves) and sets *out_entries (caller frees). */
static int le_pr_load_log(const char* dir, le_pr_log_entry** out_entries) {
  *out_entries = NULL;
  char path[LE_PR_FULL_PATH_MAX];
  snprintf(path, sizeof(path), "%s/events.log", dir);
  FILE* f = fopen(path, "rb");
  if (f == NULL) return 0;

  unsigned char header[12];
  if (fread(header, 1, sizeof(header), f) != sizeof(header) ||
      memcmp(header, "PLEV", 4) != 0) {
    fclose(f);
    return 0;
  }

  fseek(f, 0, SEEK_END);
  const long size = ftell(f);
  fseek(f, sizeof(header), SEEK_SET);
  if (size < (long)sizeof(header)) {
    fclose(f);
    return 0;
  }
  const long body_bytes = size - (long)sizeof(header);
  const int max_entries = (int)(body_bytes / LE_PR_EVENTS_ENTRY_BYTES);
  if (max_entries <= 0) {
    fclose(f);
    return 0;
  }

  le_pr_log_entry* entries =
      (le_pr_log_entry*)malloc((size_t)max_entries * sizeof(le_pr_log_entry));
  if (entries == NULL) {
    fclose(f);
    return 0;
  }

  int n = 0;
  unsigned char raw[LE_PR_EVENTS_ENTRY_BYTES];
  while (n < max_entries &&
        fread(raw, 1, LE_PR_EVENTS_ENTRY_BYTES, f) == LE_PR_EVENTS_ENTRY_BYTES) {
    le_pr_log_entry* e = &entries[n++];
    e->ordinal = n - 1;
    memcpy(&e->frame, raw, 8);
    memcpy(&e->cmd.code, raw + 8, 4);
    /* The 16-byte union payload, copied as a block rather than per-arm: every
     * arm is plain 4-byte-aligned int32_t/float/uint32_t fields with no
     * internal padding (see docs/formats/performance-event-log-format.md), so
     * this is equivalent to memcpy-ing whichever specific arm the entry's
     * `code` actually uses. */
    memcpy(((unsigned char*)&e->cmd) + 4, raw + 12, 16);
  }
  fclose(f);

  qsort(entries, (size_t)n, sizeof(le_pr_log_entry), le_pr_frame_cmp);
  *out_entries = entries;
  return n;
}

/* Populates the manifest's perf_arm_* master-phase anchor from the single
 * LE_PLOG_PERF_ARMED fact in the log (#262, events.log version 4). Leaves
 * perf_arm_present at 0 for a pre-4 capture with no such fact — the arm image
 * and no-lock RECORD_END phase then fall to phase 0 (a pre-4 capture has no
 * supported anchor; the old race-stale armSnapshot.clockFrame was deleted with
 * no fallback, AGENTS.md). Exactly one fact is expected, but the first wins
 * defensively. */
static void le_pr_fill_perf_armed(const le_pr_log_entry* log, int log_count,
                                  le_pr_manifest* m) {
  m->perf_arm_present = 0;
  m->perf_arm_position = 0;
  m->perf_arm_master_len = 0;
  m->perf_arm_iteration = 0;
  m->perf_arm_fx_clock = 0;
  for (int i = 0; i < log_count; ++i) {
    if (log[i].cmd.code == LE_PLOG_PERF_ARMED) {
      m->perf_arm_present = 1;
      m->perf_arm_position = log[i].cmd.perf_arm.position;
      m->perf_arm_master_len = log[i].cmd.perf_arm.master_len;
      m->perf_arm_iteration = log[i].cmd.perf_arm.iteration;
      m->perf_arm_fx_clock = log[i].cmd.perf_arm.fx_clock;
      return;
    }
  }
}

/* [lane]'s material of a layer file for [plane] (le_pr_read_layer_lane):
 * its heard image's side when the layer has one for the lane and [plane]
 * asks for it (*heard 1), else its clean take (*heard 0). */
static float* le_pr_read_layer_plane(const char* path, int32_t frame_count,
                                     int32_t lane_count, uint32_t heard_mask,
                                     int32_t lane, int plane, int* heard) {
  *heard = plane > 0 && lane < lane_count && ((heard_mask >> lane) & 1u);
  return le_pr_read_layer_lane(path, frame_count, lane_count, heard_mask, lane,
                               *heard ? plane : 0);
}

/* Resolve the typed image once. Duplicate or missing identity is corruption,
 * not an invitation to substitute the arm image or a recycled layer slot. */
static float* le_pr_restore_image(const char* dir, const le_pr_manifest* m,
                                  int channel, int32_t lane, uint32_t id,
                                  int32_t* len, int plane, int* heard) {
  const le_json_value* found = NULL;
  if (!id) return NULL;
  for (int i = 0; i < le_json_length(m->layers); ++i) {
    const le_json_value* v = le_json_at(m->layers, i);
    if (le_json_number(le_json_get(v, "kind"), 0) != 1 ||
        le_json_number(le_json_get(v, "channel"), -1) != channel ||
        le_json_number(le_json_get(v, "restore_id"), 0) != id) continue;
    if (found) return NULL;
    found = v;
  }
  if (!found) return NULL;
  const double frames = le_json_number(le_json_get(found, "frame_count"), 0);
  const double lanes = le_json_number(le_json_get(found, "lane_count"), 0);
  if (frames <= 0 || frames > INT32_MAX || frames != floor(frames) ||
      lanes < 1 || lanes > LE_MAX_LANES || lanes != floor(lanes)) return NULL;
  char filename[64], path[LE_PR_FULL_PATH_MAX];
  if (!le_json_string(le_json_get(found, "filename"), filename, sizeof(filename))) return NULL;
  snprintf(path, sizeof(path), "%s/%s", dir, filename);
  *len = (int32_t)frames;
  return le_pr_read_layer_plane(
      path, *len, (int32_t)lanes,
      (uint32_t)le_json_number(le_json_get(found, "heard_mask"), 0), lane,
      plane, heard);
}

/* ---- per-track segment reconstruction ---- */

typedef struct le_pr_segment {
  int owns_image, silent;
  uint64_t start_frame;
  double phase0;     /* loop position (image index) the segment plays from at
                      * start_frame — stems are PHASE-LOCKED to what the
                      * performer heard (#255): a layer image is loop-position-
                      * indexed (buffer index == loop position), and the loop's
                      * phase runs as a continuous counter between the LOGGED
                      * transport facts that reset it (LOOP_LENGTH_LOCKED at a
                      * master finalize), so a segment activating at loop phase
                      * p must keep playing from image[p], not restart at
                      * image[0]. A mid-capture transport hold (nothing playing
                      * or recording) pins the live clock's position to 0, and
                      * that reset is now LOGGED as LE_PLOG_TRANSPORT_HELD
                      * (#262, engine_process.c's all-idle branch) rather than
                      * being an unreconstructable residual — and the multi-loop
                      * sub-cycle the PERF_ARMED fact's iteration field resolves
                      * (#260). */
  float* image;      /* owned; NULL = silence */
  int32_t image_len; /* loop period in frames; meaningless if image is NULL */
  /* Read head (#1162 direction, #1179 rate; engine_read_head.h, the
   * callback's own arithmetic): phase0 is the index read at start_frame, and
   * the index then steps `rate` per frame, forward or reversed. A segment
   * appended by a direction or rate fact also mixes the pre-turn head for
   * turn_frames frames: `turn` is that head, its origin set so it reads the
   * pre-turn index at start_frame. Direction is inherited by every later
   * segment of the same material (a new take and an emptying read forward);
   * the rate is the global Speed's, inherited throughout. */
  int reversed;
  double rate;
  int32_t turn_frames;
  int32_t turn_into0; /* frames of the window already mixed at start_frame */
  le_read_head turn;
  /* Transpose (#1179 Part 3a, LE_PLOG_TRANSPOSE): `src` is the source the
   * head reads — the image's pitch-shifted render, or NULL for the image
   * itself — owned by the segment that rendered it (`owns_src`) and borrowed
   * by every later one until the next fact, as the callback keeps reading
   * the render it selected until its next verdict. A swap mixes `turn_src`
   * out with the equal-power law (`turn_power`). */
  float* src;
  int owns_src;
  /* A segment the callback switches to without a fade (#1400): a
   * finalize's take (RECORD_END) starts at full gain, and a Cut stops at
   * once. LE_PR_SNAP_NEXT is a first take that ended after its frame was
   * mixed: it is heard from the next frame (SEG-259). Here, in owns_src's
   * padding, so the per-track build (LE_PR_MAX_SEGMENTS of these) does not
   * grow. */
  int snap_in;
  const float* turn_src;
  int turn_power;
  /* The renders' lengths (#1179 Part 4a-ii, LE_PLOG_SOURCE_LEN): a stretch
   * render is not the image's length and is read mapped
   * (le_head_read_scaled); 0 = the image's. */
  int32_t src_len, turn_src_len;
  /* The pitch bridge (#1675, LE_PLOG_SOURCE_LEN's `bridge`), in the last
   * word's padding so the table does not grow: LE_PR_BRIDGE_ON when this
   * segment's source plays through it, _TURN when a swap's old source did,
   * _RESTART when this swap starts it (its grains are laid on the head
   * again), and the Speed's numer << 8 | denom << 16, the grain rate. */
  int32_t bridge_bits;
} le_pr_segment;

#define LE_PR_SNAP_NEXT 2

#define LE_PR_BRIDGE_ON 1
#define LE_PR_BRIDGE_TURN 2
#define LE_PR_BRIDGE_RESTART 4

/* What the render loop carries for a track's bridge: the lane's grains and
 * the clock they step on. */
typedef struct le_pr_bridge_run {
  le_bridge lane;
  uint32_t clock0; /* the engine frame of capture frame 0 */
  uint32_t offset;
  int32_t hop, sample_rate;
} le_pr_bridge_run;

/* The head segment `seg` reads through, its origin anchored at start_frame. */
static le_read_head le_pr_segment_head(const le_pr_segment* seg) {
  le_read_head h = {seg->reversed, 0.0, seg->rate};
  h.origin = le_head_origin(&h, seg->phase0, 0, seg->image_len);
  return h;
}

/* The image index segment `seg` reads at capture frame `f` (>= start_frame). */
static double le_pr_segment_index(const le_pr_segment* seg, uint64_t f) {
  const le_read_head h = le_pr_segment_head(seg);
  return le_head_index(&h, (int64_t)(f - seg->start_frame), seg->image_len);
}

/* The sample segment `seg` sounds at capture frame `f` (>= start_frame):
 * phase-locked (#255), the segment's image plays from the loop position it
 * was actually at when the segment activated, not from its own index 0, in
 * its own direction (#1162), so stems reproduce exactly what the performer
 * heard. A direction turn mixes the old head out with the callback's
 * equal-gain law for its window. */
static float le_pr_segment_sample(const le_pr_segment* seg, uint64_t f,
                                  le_pr_bridge_run* br) {
  const le_read_head head = le_pr_segment_head(seg);
  const int64_t into = (int64_t)(f - seg->start_frame);
  const float* rb = seg->src != NULL ? seg->src : seg->image;
  const int32_t rl =
      seg->src != NULL && seg->src_len > 0 ? seg->src_len : seg->image_len;
  const double index = le_head_index(&head, into, seg->image_len);
  const int64_t mixed = into + seg->turn_into0;
  const int turning = seg->turn_frames > 0 && mixed < seg->turn_frames;
  /* The pitch bridge (#1675), as mix_tracks_frame runs it: le_bridge_frame
   * steps the grains and reads each bridged side. */
  const uint32_t clock = br->clock0 + (uint32_t)f;
  const int on = (seg->bridge_bits & LE_PR_BRIDGE_ON) != 0;
  const int old_on = turning && (seg->bridge_bits & LE_PR_BRIDGE_TURN);
  const int32_t numer = (seg->bridge_bits >> 8) & 0xff;
  const int32_t denom = (seg->bridge_bits >> 16) & 0xff;
  const double g = denom > 0 ? (double)numer / (double)denom : 1.0;
  const float* ob = seg->turn_src != NULL ? seg->turn_src : seg->image;
  const le_bridge_src rs = le_bridge_buffer(rb);
  const le_bridge_src os = le_bridge_buffer(ob);
  float bx = 0.0f, by = 0.0f;
  le_bridge_frame(&br->lane, on, old_on, &rs, &os, seg->image_len, &head, g,
                  index, into, clock, br->offset, br->hop, br->sample_rate,
                  &bx, &by);
  float x =
      on ? bx : le_head_read_scaled(rb, rl, seg->image_len, &head, index);
  if (turning) {
    const double old = le_head_index(&seg->turn, into, seg->image_len);
    const float a = le_head_turn_mix((int32_t)mixed, seg->turn_frames,
                                     seg->turn_power);
    const float b =
        seg->turn_power
            ? le_head_turn_mix(seg->turn_frames - (int32_t)mixed,
                               seg->turn_frames, 1)
            : 1.0f - a;
    const int32_t ol = seg->turn_src != NULL && seg->turn_src_len > 0
                           ? seg->turn_src_len
                           : seg->image_len;
    const float y =
        old_on ? by
               : le_head_read_scaled(ob, ol, seg->image_len, &seg->turn, old);
    x = x * a + y * b;
  }
  return x;
}

/* Steps a Stop's fade-out (#1400) one frame from *index and returns the
 * sample it sounds at capture frame `f`, as mix_tracks_frame's tail does: it
 * reads the material [seg] holds now through the head it has now, so a rate,
 * direction or source change inside the fade reaches it, and it mixes no
 * turn. It goes on through the pitch bridge (#1675) only while the grains
 * continue from the frame before and nothing else plays the track
 * ([alone]). */
static float le_pr_tail_sample(const le_pr_segment* seg, double* index,
                               uint64_t f, le_pr_bridge_run* br, int alone) {
  const le_read_head head = le_pr_segment_head(seg);
  const float* rb = seg->src != NULL ? seg->src : seg->image;
  const int32_t rl =
      seg->src != NULL && seg->src_len > 0 ? seg->src_len : seg->image_len;
  *index = le_head_wrap(*index + (seg->reversed ? -seg->rate : seg->rate),
                        seg->image_len);
  const uint32_t clock = br->clock0 + (uint32_t)f;
  if (!alone || !(seg->bridge_bits & LE_PR_BRIDGE_ON) ||
      !le_bridge_continues(&br->lane, clock)) {
    return le_head_read_scaled(rb, rl, seg->image_len, &head, *index);
  }
  const int32_t numer = (seg->bridge_bits >> 8) & 0xff;
  const int32_t denom = (seg->bridge_bits >> 16) & 0xff;
  const double g = denom > 0 ? (double)numer / (double)denom : 1.0;
  const le_bridge_src rs = le_bridge_buffer(rb);
  float x = 0.0f, y = 0.0f;
  le_bridge_frame(&br->lane, 1, 0, &rs, NULL, seg->image_len, &head, g, *index,
                  0, clock, br->offset, br->hop, br->sample_rate, &x, &y);
  return x;
}

typedef struct le_pr_track_build {
  le_pr_segment segments[LE_PR_MAX_SEGMENTS];
  int segment_count;
  /* The channel's Speed from its last LE_PLOG_SPEED (#1179) and the span
   * its take plays over from its last LE_PLOG_HEAD_SPAN (Part 4a, 0 = the
   * take's own): a segment reads at le_head_rate of them and its image. */
  int32_t numer, denom, play_len;
  int32_t next_src_len; /* the last LE_PLOG_SOURCE_LEN, for the next 328 */
  int32_t next_bridge;  /* and its bridge flag (#1675) */
  /* #1713: the segments whose own image is a heard image's side (a
   * borrowing segment plays its owner's), by segment index. */
  uint64_t heard_bits[LE_PR_MAX_SEGMENTS / 64];
  int load_failed; /* 1 if a pcmRef/layer file this track's manifest entries
                    * NAME could not actually be read — the per-stem failure
                    * the "partial success" acceptance criterion means. A
                    * genuinely contentless channel (nothing in either
                    * snapshot at all) is NOT a failure — le_pr_collect_
                    * channels never even calls this function for one. */
  /* Where le_pr_track_render left off, so a stem renders a block at a time
   * (#1747): the play and tail gains (#1400) and the index each read last,
   * the segment playing and the one last entered, and the lane's pitch
   * bridge (#1675). They start as the arm found them (LE_PLOG_TRACK_GATE);
   * a play gain below 0 is a track at its gate. */
  float gate_step;
  int32_t gate_min;
  float play_gain;
  float tail_gain;
  double play_index;
  double tail_index;
  int seg_heard; /* #1713: whether the segment plays a heard image */
  int seg_index;
  int entered;
  le_pr_bridge_run bridge;
} le_pr_track_build;

/* The rate a segment over an image of `image_len` frames reads at: the
 * callback's le_track_rate over the logged Speed and span. */
static double le_pr_rate(const le_pr_track_build* b, int32_t image_len) {
  return le_head_rate(b->numer, b->denom, image_len, b->play_len);
}

static void le_pr_append_segment(le_pr_track_build* b, uint64_t start_frame,
                                 double phase0, float* image,
                                 int32_t image_len) {
  if (b->segment_count >= LE_PR_MAX_SEGMENTS) {
    free(image);
    b->load_failed = 1; /* never report a successful truncated reconstruction */
    return;
  }
  /* A later transition can only ever move forward in time; if two events
   * land on the exact same frame, the later one (processed later, since the
   * log is frame-sorted) simply supersedes the earlier by starting at the
   * same instant — le_pr_track_render's lookup (last segment with
   * start_frame <= f) already resolves that correctly without special-casing
   * it here. */
  /* Direction is a property of the material (#1162): a segment inherits the
   * previous one's, and only a direction fact, a new take or an emptying
   * changes it (their call sites set the field after this append). */
  const int reversed =
      b->segment_count > 0 ? b->segments[b->segment_count - 1].reversed : 0;
  float* const src =
      b->segment_count > 0 ? b->segments[b->segment_count - 1].src : NULL;
  const int32_t src_len =
      b->segment_count > 0 ? b->segments[b->segment_count - 1].src_len : 0;
  /* ...and so is the bridge over that source, until the next 328; a
   * restart logged at this same frame stays with the segment that
   * supersedes it. */
  const le_pr_segment* prior =
      b->segment_count > 0 ? &b->segments[b->segment_count - 1] : NULL;
  const int32_t bridge =
      prior == NULL ? 0
      : (prior->bridge_bits & LE_PR_BRIDGE_ON) |
            (prior->start_frame == start_frame
                 ? prior->bridge_bits & LE_PR_BRIDGE_RESTART
                 : 0);
  le_pr_segment* seg = &b->segments[b->segment_count++];
  seg->owns_image = 1;
  seg->silent = 0;
  seg->snap_in = 0;
  seg->start_frame = start_frame;
  seg->phase0 = image_len > 0 ? le_head_wrap(phase0, image_len) : 0.0;
  seg->image = image;
  seg->image_len = image_len;
  seg->reversed = reversed;
  seg->rate = le_pr_rate(b, image_len);
  seg->turn_frames = 0;
  seg->turn_into0 = 0;
  seg->turn = (le_read_head){0, 0.0, 1.0};
  seg->src = src;
  seg->owns_src = 0;
  seg->turn_src = NULL;
  seg->turn_power = 0;
  seg->src_len = src_len;
  seg->turn_src_len = 0;
  seg->bridge_bits = bridge | (b->numer & 0xff) << 8 | (b->denom & 0xff) << 16;
}

/* Marks the last segment's own image a heard image's side (#1713). */
static void le_pr_mark_heard(le_pr_track_build* b, int heard) {
  if (!heard || b->load_failed || b->segment_count <= 0) return;
  const int i = b->segment_count - 1;
  b->heard_bits[i / 64] |= UINT64_C(1) << (i % 64);
}

/* Whether segment [i] plays a heard image: its own, or, borrowing, the
 * image of the segment that owns it. */
static int le_pr_segment_heard(const le_pr_track_build* b, int i) {
  const le_pr_segment* seg = &b->segments[i];
  if (seg->image == NULL) return 0;
  int j = i;
  while (j >= 0 && !(b->segments[j].owns_image &&
                     b->segments[j].image == seg->image)) {
    --j;
  }
  return j >= 0 && ((b->heard_bits[j / 64] >> (j % 64)) & 1u);
}

/* An arm or disarm lane's image for [plane] (#1713): its heard image's side
 * from `heardPcmRef` when it has one and [plane] asks for it (*heard 1),
 * else its clean take from `pcmRef`. NULL with *present 0 when the lane
 * names neither; NULL with *present 1 is a read failure. */
static float* le_pr_snapshot_image(const char* dir, const le_json_value* lane,
                                   int plane, int32_t* frames, int* heard,
                                   int* present) {
  const le_json_value* href =
      plane > 0 ? le_json_get(lane, "heardPcmRef") : NULL;
  const le_json_value* ref = href != NULL ? href : le_json_get(lane, "pcmRef");
  *heard = href != NULL;
  *present = ref != NULL;
  *frames = 0;
  if (ref == NULL) return NULL;
  char name[128];
  if (!le_json_string(ref, name, sizeof(name))) return NULL;
  char path[LE_PR_FULL_PATH_MAX];
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  float* image = le_pr_read_wav_channel(path, href != NULL ? plane - 1 : 0,
                                        frames);
  if (image == NULL || href == NULL) return image;
  /* The heard image must stand frame for frame beside the clean take, or
   * its segments would drift from the dry stem's: a mismatch fails the
   * stem. */
  const le_json_value* cref = le_json_get(lane, "pcmRef");
  char cname[128];
  int32_t clean_frames = -1;
  if (cref != NULL && le_json_string(cref, cname, sizeof(cname))) {
    char cpath[LE_PR_FULL_PATH_MAX];
    snprintf(cpath, sizeof(cpath), "%s/%s", dir, cname);
    clean_frames = le_pr_wav_frames(cpath);
  }
  if (clean_frames != *frames) {
    free(image);
    *frames = 0;
    return NULL;
  }
  return image;
}

/* Lane [lane] of [channel]'s image in a snapshot's [tracks] for [plane],
 * as le_pr_snapshot_image returns one (#1824). A snapshot lists a lane only
 * with a length of its own, every lane of a track that holds a take has the
 * track's length (a lane added after the take too, #1825), and the engine
 * removes only a lane that holds nothing (le_mix_valid refuses one whose
 * take could come back). So a lane the snapshot does not list, or lists with
 * no take, while lane 0 has one held nothing, and reads as silence of lane
 * 0's length, so its segments keep the track's timing (the lanes share one
 * transport). */
static float* le_pr_snapshot_lane_image(const char* dir,
                                        const le_json_value* tracks,
                                        int32_t channel, int32_t lane,
                                        int plane, int32_t* frames,
                                        int* heard, int* present) {
  const le_json_value* own = le_pr_find_lane(tracks, channel, lane);
  *frames = 0;
  *heard = 0;
  *present = 0;
  if (own != NULL && le_json_get(own, "pcmRef") != NULL) {
    return le_pr_snapshot_image(dir, own, plane, frames, heard, present);
  }
  if (lane == 0) return NULL;
  /* Lane 0's take's length, from its header. */
  const le_json_value* first = le_pr_find_lane(tracks, channel, 0);
  const le_json_value* ref = le_json_get(first, "pcmRef");
  char name[128];
  if (ref == NULL) return NULL;
  *present = 1;
  if (!le_json_string(ref, name, sizeof(name))) return NULL;
  char path[LE_PR_FULL_PATH_MAX];
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  const int32_t len = le_pr_wav_frames(path);
  if (len <= 0) return NULL;
  *frames = len;
  return (float*)le_pr_starved(calloc((size_t)len, sizeof(float)));
}

/* The loop phase (image index) the CURRENT last segment would play at
 * `frame` — the loop-position counter a new segment activating at `frame`
 * must inherit to stay phase-locked with live playback (#255), stepped in
 * that segment's direction (#1162). A build whose last segment is silence
 * (baseline, or post-CLEAR) has no phase to carry: the next content supplies
 * its own anchor (the arm image's PERF_ARMED phase, or a RECORD_END's track
 * epoch — le_pr_record_end_phase below). */
static double le_pr_build_phase_at(const le_pr_track_build* b,
                                   uint64_t frame) {
  if (b->segment_count == 0) return 0;
  const le_pr_segment* seg = &b->segments[b->segment_count - 1];
  if (seg->image == NULL || seg->image_len <= 0) return 0;
  return le_pr_segment_index(seg, frame);
}

/* The exact index for a fact that logs an integral one (322/323 phases,
 * 324's read_index): at a rate other than 1 the callback's index can be
 * fractional (#1179), so the continuing head's own index is kept when its
 * integral part is the logged one; otherwise, and always at rate 1 (where
 * the two agree exactly), the logged index. */
static double le_pr_anchor(const le_pr_track_build* b, uint64_t frame,
                           int32_t logged) {
  const double c = le_pr_build_phase_at(b, frame);
  return (int32_t)c == logged ? c : (double)logged;
}

/* Re-anchors the material at `index` (exact) with a new head, mixing the
 * pre-change head out over `turn_frames` (a direction or rate fact). A fact on
 * silence has nothing to read: the next content supplies its own anchor. A
 * source swap (`swap`) always starts its own window, as the callback's
 * le_transpose_select does; a head change inside a window carries it. */
static void le_pr_reanchor(le_pr_track_build* b, uint64_t frame, int reversed,
                           double index, int32_t turn_frames, int swap) {
  if (b->segment_count == 0) return;
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  if (last->image == NULL || last->image_len <= 0) return;
  double old_index = le_pr_build_phase_at(b, frame);
  le_read_head old = {last->reversed, 0.0, last->rate};
  const int silent = last->silent;
  float* image = last->image;
  const int32_t image_len = last->image_len;
  /* A change inside a window still mixing (the callback's le_turn_begin)
   * keeps that window and the head it fades out. */
  const int64_t into0 =
      (int64_t)(frame - last->start_frame) + last->turn_into0;
  const int carry = !swap && turn_frames > 0 && last->turn_frames > 0 &&
                    into0 < last->turn_frames;
  const float* carried_src = last->turn_src;
  const int32_t carried_src_len = last->turn_src_len;
  const int carried_power = last->turn_power;
  const int carried_bridge_turn = (last->bridge_bits & LE_PR_BRIDGE_TURN) != 0;
  const int was_bridged = (last->bridge_bits & LE_PR_BRIDGE_ON) != 0;
  if (carry) {
    old = last->turn;
    old_index = le_head_index(&last->turn,
                              (int64_t)(frame - last->start_frame), image_len);
    turn_frames = last->turn_frames;
  }
  old.origin = le_head_origin(&old, old_index, 0, image_len);
  /* The image stays owned by the segment that loaded it: hand the append no
   * image, so a full segment table frees nothing here, and borrow it after,
   * as the restored-image path does. */
  le_pr_append_segment(b, frame, 0, NULL, 0);
  if (b->load_failed) return;
  le_pr_segment* seg = &b->segments[b->segment_count - 1];
  seg->owns_image = 0;
  seg->image = image;
  seg->image_len = image_len;
  seg->rate = le_pr_rate(b, image_len);
  seg->phase0 = le_head_wrap(index, image_len);
  seg->silent = silent;
  seg->reversed = reversed;
  seg->turn_frames = turn_frames;
  seg->turn_into0 = carry ? (int32_t)into0 : 0;
  seg->turn = old;
  /* the old head reads the source it read (a carried window's own) */
  seg->turn_src = carry ? carried_src : seg->src;
  seg->turn_src_len = carry ? carried_src_len : seg->src_len;
  seg->turn_power = carry ? carried_power : 0;
  /* ...through the pitch bridge if it did (#1675): the callback's turn
   * keeps the bridge it opened with (le_turn_begin) */
  seg->bridge_bits &= ~LE_PR_BRIDGE_TURN;
  if (carry ? carried_bridge_turn : turn_frames > 0 && was_bridged) {
    seg->bridge_bits |= LE_PR_BRIDGE_TURN;
  }
}

/* A direction fact (LE_PLOG_REVERSE, #1162) on this channel. A toggle or
 * install re-anchors the material at the exact index the callback logged and
 * carries the turn the callback mixed, so the stem reproduces the live turn
 * sample-exactly; a reset (read_index < 0) returns a reversed track to
 * forward from its continuation phase. A fact on silence has nothing to
 * read and is ignored: the next content supplies its own direction. */
static void le_pr_apply_direction(le_pr_track_build* b, uint64_t frame,
                                  int reversed, int32_t read_index,
                                  int32_t turn_frames) {
  if (b->segment_count == 0) return;
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  if (last->image == NULL || last->image_len <= 0) return;
  if (read_index < 0) {
    if (!last->reversed) return;
    le_pr_reanchor(b, frame, 0, le_pr_build_phase_at(b, frame), 0, 0);
    return;
  }
  le_pr_reanchor(b, frame, reversed, le_pr_anchor(b, frame, read_index),
                 turn_frames, 0);
}

/* Renders the last segment's image as the cache worker does (engine_cache.c):
 * through the same function, preset, seed and cyclic padding. The two sides of
 * a heard image (#1713) go through one stretcher, so that they keep their phase
 * against each other, and with it what they sum to (SEG-372): the left side's
 * build leaves its buffer to the right side's, opened after it with the same
 * segments ([left], NULL in any other build), which writes both. Returns 0 when
 * the render fails. */
static int le_pr_render_source(const le_pr_track_build* b,
                               const le_pr_track_build* left, int plane,
                               int32_t sample_rate, int32_t semitones,
                               int32_t out_len, float* rendered) {
  const int i = b->segment_count - 1;
  const le_pr_segment* const last = &b->segments[i];
  const float* in[2] = {last->image, NULL};
  float* out[2] = {rendered, NULL};
  int32_t channels = 1;
  if (plane > 0 && le_pr_segment_heard(b, i)) {
    if (plane == 1) return 1;
    /* The segment this render opens is the next one, in either build. */
    if (left == NULL || left->segment_count <= i + 1 ||
        left->segments[i].image_len != last->image_len ||
        !left->segments[i + 1].owns_src ||
        left->segments[i + 1].src_len != out_len) {
      return 0;
    }
    in[0] = left->segments[i].image;
    in[1] = last->image;
    out[0] = left->segments[i + 1].src;
    out[1] = rendered;
    channels = 2;
  }
  const int result = le_stretch_render_loop_planar(
      in, channels, last->image_len, out_len, sample_rate, (float)semitones,
      8000.0f / (float)sample_rate, 1, LE_CACHE_SOURCE_SEED,
      sample_rate * LE_CACHE_SOURCE_FOLD_MS / 1000, out);
  if (result == LE_STRETCH_ERR_ALLOC) le_pr_starved(NULL);
  return result == LE_STRETCH_OK;
}

/* A sounding-pitch fact (LE_PLOG_TRANSPOSE, #1179 Part 3a): the material
 * re-anchors at the logged index and reads a render of its image through the
 * same function, preset, seed and cyclic padding as the cache worker (or the
 * image itself at 0), the old source mixed out with the equal-power law.
 * Returns 0 when the render fails, which fails the stem. */
static int le_pr_apply_transpose(le_pr_track_build* b,
                                 const le_pr_track_build* left, int plane,
                                 uint64_t frame,
                                 const le_log_command* cmd,
                                 int32_t sample_rate) {
  if (b->segment_count == 0) return 1;
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  if (last->image == NULL || last->image_len <= 0) return 1;
  float* rendered = NULL;
  const int32_t st = cmd->transpose_log.effective;
  const int32_t out_len =
      b->next_src_len > 0 ? b->next_src_len : last->image_len;
  const int32_t bridge = b->next_bridge != 0;
  const int32_t was_bridged = (last->bridge_bits & LE_PR_BRIDGE_ON) != 0;
  b->next_src_len = 0;
  b->next_bridge = 0;
  if (st != 0 || out_len != last->image_len) {
    rendered = le_pr_image_alloc((size_t)out_len);
    if (rendered == NULL ||
        !le_pr_render_source(b, left, plane, sample_rate, st, out_len,
                             rendered)) {
      free(rendered);
      return 0;
    }
  }
  const uint64_t q = (uint64_t)cmd->transpose_log.index_lo |
                     ((uint64_t)cmd->transpose_log.index_hi << 32);
  le_pr_reanchor(b, frame, last->reversed, le_head_index_from_q32(q),
                 cmd->transpose_log.turn_frames, 1);
  if (b->load_failed) {
    free(rendered);
    return 1;
  }
  le_pr_segment* seg = &b->segments[b->segment_count - 1];
  seg->src = rendered;
  seg->owns_src = rendered != NULL;
  seg->src_len = rendered != NULL ? out_len : 0;
  seg->turn_power = 1;
  seg->bridge_bits &=
      ~(LE_PR_BRIDGE_ON | LE_PR_BRIDGE_TURN | LE_PR_BRIDGE_RESTART);
  if (bridge) seg->bridge_bits |= LE_PR_BRIDGE_ON;
  if (was_bridged) seg->bridge_bits |= LE_PR_BRIDGE_TURN;
  if (bridge && !was_bridged) seg->bridge_bits |= LE_PR_BRIDGE_RESTART;
  return 1;
}

/* A rate fact (LE_PLOG_SPEED, #1179) on this channel: later segments read at
 * the new rate, and content re-anchors at the exact Q32.32 index the
 * callback logged, mixing the old head out over its turn window. */
static void le_pr_apply_speed(le_pr_track_build* b, uint64_t frame,
                              const le_log_command* cmd) {
  b->numer = cmd->speed_log.numer;
  b->denom = cmd->speed_log.denom;
  if (b->segment_count == 0) return;
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  const uint64_t q = (uint64_t)cmd->speed_log.index_lo |
                     ((uint64_t)cmd->speed_log.index_hi << 32);
  le_pr_reanchor(b, frame, last->reversed, le_head_index_from_q32(q),
                 cmd->speed_log.turn_frames, 0);
}

/* A clock slip (LE_PLOG_CLOCK_SLIP, #1228 Part 3a) on a track it turned:
 * the material re-anchors `slip` song frames on, at the head's rate and in
 * its direction, the old head mixed out over the window as the callback's
 * le_turn_begin does (none on a loop shorter than two windows; a window
 * still mixing carried). */
static void le_pr_apply_slip(le_pr_track_build* b, uint64_t frame,
                             const le_log_command* cmd) {
  if (b->segment_count == 0) return;
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  if (last->image == NULL || last->image_len <= 0) return;
  const double travel = last->rate * (double)cmd->clock_slip_log.slip;
  const double index =
      le_head_wrap(le_pr_build_phase_at(b, frame) +
                       (last->reversed ? -travel : travel),
                   last->image_len);
  int32_t turn = cmd->clock_slip_log.turn_frames;
  if (last->image_len < 2 * turn) turn = 0;
  le_pr_reanchor(b, frame, last->reversed, index, turn, 0);
}

/* A span fact (LE_PLOG_HEAD_SPAN, #1179 Part 4a) on this channel: later
 * segments read at speed * image length / span, and content re-anchors at
 * the exact index the callback logged, a window still mixing carried. */
static void le_pr_apply_span(le_pr_track_build* b, uint64_t frame,
                             const le_log_command* cmd) {
  b->play_len = cmd->span_log.play_len;
  if (b->segment_count == 0) return;
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  const uint64_t q = (uint64_t)cmd->span_log.index_lo |
                     ((uint64_t)cmd->span_log.index_hi << 32);
  le_pr_reanchor(b, frame, last->reversed, le_head_index_from_q32(q),
                 cmd->span_log.turn_frames, 0);
}

/* The latest LE_PLOG_LOOP_LENGTH_LOCKED at or before `frame` (INCLUSIVE, so
 * a same-frame tie with the finalize that pushed the lock resolves correctly
 * regardless of how qsort ordered it). The lock is pushed at the exact frame
 * the master loop length is (re)established AND the loop clock's position
 * restarts (finalize_master -> le_loop_clock_set_length, engine_process.c);
 * it carries the locked base length and the position of its own frame. */
static int le_pr_find_lock(const le_pr_log_entry* log, int log_count,
                           uint64_t frame, uint64_t* out_frame,
                           int32_t* out_base, int32_t* out_pos) {
  int found = 0;
  for (int i = 0; i < log_count && log[i].frame <= frame; ++i) {
    if (log[i].cmd.code == LE_PLOG_LOOP_LENGTH_LOCKED) {
      *out_frame = log[i].frame;
      *out_base = log[i].cmd.lock_log.len;
      /* A snapped late press (SEG-226) goes on past the top. */
      *out_pos = log[i].cmd.lock_log.position;
      found = 1;
    } else if (log[i].cmd.code == LE_PLOG_RETIME) {
      /* A retime (#1179 Part 4a) re-lengths the running clock, which goes
       * on from the logged position instead of the top. */
      *out_frame = log[i].frame;
      *out_base = log[i].cmd.retime_log.length;
      *out_pos = log[i].cmd.retime_log.position;
      found = 2;
    } else if (log[i].cmd.code == LE_PLOG_CLOCK_SLIP && found) {
      /* A clock slip (#1228 Part 3a) moves the running clock too. */
      *out_frame = log[i].frame;
      *out_base = log[i].cmd.clock_slip_log.length;
      *out_pos = log[i].cmd.clock_slip_log.position;
      found = 2;
    } else if (log[i].cmd.code == LE_PLOG_CLOCK_TRANSPORT &&
               log[i].cmd.clock_transport_log.status != 0xFC &&
               log[i].cmd.clock_transport_log.length > 0) {
      /* An external Start or Continue (#1228 Part 4) puts it somewhere. */
      *out_frame = log[i].frame;
      *out_base = log[i].cmd.clock_transport_log.length;
      *out_pos = log[i].cmd.clock_transport_log.position;
      found = 2;
    }
  }
  return found;
}

/* This channel's latest LE_PLOG_RECORD_START at or before `end_frame` — the
 * frame its finalized take actually began capturing (engine_process.c logs
 * the first frame the take captures: the press or sound frame, or the frame
 * after a grid or count-in fire). Falls back to `end_frame` itself
 * when none is logged (a defensive degenerate: zero-length take epoch). */
static uint64_t le_pr_find_record_start(const le_pr_log_entry* log,
                                        int log_count, int32_t channel,
                                        uint64_t end_frame) {
  uint64_t start = end_frame;
  for (int i = 0; i < log_count && log[i].frame <= end_frame; ++i) {
    if (log[i].cmd.code == LE_PLOG_RECORD_START &&
        log[i].cmd.arg_i == channel) {
      start = log[i].frame;
    }
  }
  return start;
}

/* The loop phase a RECORD_END segment (channel's fresh take finalized at
 * `end_frame`, image length `image_len` frames) starts playing from — the
 * TRACK's epoch. A take over a master says where it began (events.log version
 * 29, SEG-276), so the phase is that position plus the run to the finalize,
 * also when the capture was armed inside the take. Otherwise, a take that
 * defined the loop or an older file, the epoch is anchored at its own
 * RECORD_START (#255 re-review):
 *
 *   phase0 = (master_pos_at(start_frame) + (end_frame - start_frame))
 *            % image_len
 *
 * A fresh take's buffer is written phase-locked from the master position at
 * the RECORD_START frame (`record_pos` seeds to `clock.position`,
 * engine_process.c) and the write head then runs CONTINUOUSLY to the
 * finalize; live playback likewise indexes ((loop_iteration - start_iter) %
 * k) * base + position with start_iter fixed at the record start. For a
 * multi-loop take (k > 1, image_len == k * base) the track's epoch and the
 * master lock's epoch agree modulo base but diverge in the sub-cycle
 * whenever start_iter % k != 0 — so the master position at the START is
 * computed modulo the locked BASE length (the lock's own arg_i, never
 * image_len), and only the start->end run is reduced modulo image_len.
 *
 * The exception is a take the master lock landed INSIDE of (lock_frame >=
 * start_frame): that take (re)defined the master, and the lock IS the clock
 * reset — finalize_master logs it at the same frame as the RECORD_END
 * (at the lock's position), and a crossfade-deferred finalize
 * (finalize_master_xfade) resets the clock at the lock frame too, F captured
 * seam frames after the press — so the anchor there is the lock, never the record start. A
 * hand-off lock landing exactly ON this take's RECORD_START yields the same
 * answer either way (the position was 0 right there).
 *
 * With no lock inside the capture at all, the master was locked before arm
 * and the PERF_ARMED fact (perf_arm_position/perf_arm_master_len) anchors
 * capture frame 0 instead — the exact frame the master phase held when
 * LE_CMD_PERF_ARM applied, logged by the audio thread (#262), not the
 * race-stale armSnapshot.clockFrame that anchor used to read. */
static uint64_t le_pr_record_end_phase(const le_pr_manifest* m,
                                       const le_pr_log_entry* log,
                                       int log_count, int32_t channel,
                                       uint64_t end_frame,
                                       const le_log_command* end,
                                       int32_t image_len) {
  if (image_len <= 0) return 0;
  if (end->take.lead > 0) { /* the take says where it began (SEG-276) */
    return ((uint64_t)end->take.start + (uint64_t)end->take.lead) %
           (uint64_t)image_len;
  }
  const uint64_t start_frame =
      le_pr_find_record_start(log, log_count, channel, end_frame);
  uint64_t lock_frame = 0;
  int32_t lock_base = 0, lock_pos = 0;
  const int has_lock = le_pr_find_lock(log, log_count, end_frame, &lock_frame,
                                       &lock_base, &lock_pos);
  /* A retime never lands inside a capture (the callback refuses it then). */
  if (has_lock == 1 && lock_frame >= start_frame) {
    return ((uint64_t)lock_pos + (end_frame - lock_frame)) %
           (uint64_t)image_len;
  }
  uint64_t start_pos = 0;
  if (has_lock && lock_base > 0) {
    start_pos = ((uint64_t)lock_pos + (start_frame - lock_frame)) %
                (uint64_t)lock_base;
  } else if (!has_lock && m->perf_arm_present && m->perf_arm_master_len > 0) {
    start_pos = ((uint64_t)m->perf_arm_position + start_frame) %
                (uint64_t)m->perf_arm_master_len;
  }
  return (start_pos + (end_frame - start_frame)) % (uint64_t)image_len;
}

/* Whether the RECORD_END at log index `at` ended a first take (one with its
 * own lock on that frame) after the frame was mixed, so that the take is
 * heard from the next one (SEG-259). A first take ends before the mix on a
 * Record press (its own, or the one that moved the capture to another
 * track), a Stop or a Clear, all logged on the frame, or when another track's
 * take begins there on a sound. Every other end comes after it: the seam
 * crossfade's, a length preset's, the longest loop's. A take over a running
 * loop has ends the log does not tell apart (an unlogged finalize, a
 * quantized end already on its boundary), so it keeps its logged frame. */
static int le_pr_first_take_after_mix(const le_pr_log_entry* log,
                                      int log_count, int at,
                                      int32_t channel) {
  const uint64_t frame = log[at].frame;
  int i = at;
  while (i > 0 && log[i - 1].frame == frame) --i;
  int locked = 0;
  for (; i < log_count && log[i].frame == frame; ++i) {
    const int32_t code = log[i].cmd.code;
    if (code == LE_PLOG_LOOP_LENGTH_LOCKED) locked = 1;
    if (code == LE_CMD_RECORD) return 0;
    if ((code == LE_CMD_STOP || code == LE_CMD_CLEAR) &&
        log[i].cmd.arg_i == channel) {
      return 0;
    }
    if (code == LE_PLOG_RECORD_START && log[i].cmd.arg_i != channel) return 0;
  }
  return locked;
}

/* Where a channel's audibility fades engage (#1400): the callback fades a
 * mute, a solo or a transport change only on a take at least two fades long
 * and snaps on a shorter one, so the dry pass records, from each listed
 * frame on, whether the material it sounds is long enough, and the wet pass
 * reads it back. One run per segment edge at most. */
typedef struct le_pr_gate_runs {
  int count;
  uint64_t frame[LE_PR_MAX_SEGMENTS];
  uint8_t on[LE_PR_MAX_SEGMENTS];
} le_pr_gate_runs;

/* Whether any image [channel]'s stem of [lane] can play carries a heard
 * image for the lane (#1713): a layer's (heard_mask), or the arm or disarm
 * snapshot's (heardPcmRef). */
static int le_pr_channel_has_heard(const le_pr_manifest* m, int32_t channel,
                                   int32_t lane) {
  for (int i = 0; i < le_json_length(m->layers); ++i) {
    const le_json_value* v = le_json_at(m->layers, i);
    if (le_json_number(le_json_get(v, "channel"), -1) == channel &&
        (((uint32_t)le_json_number(le_json_get(v, "heard_mask"), 0) >> lane) &
         1u)) {
      return 1;
    }
  }
  const le_json_value* arm = le_pr_find_lane(m->arm_tracks, channel, lane);
  const le_json_value* disarm =
      le_pr_find_lane(m->disarm_tracks, channel, lane);
  return (arm != NULL && le_json_get(arm, "heardPcmRef") != NULL) ||
         (disarm != NULL && le_json_get(disarm, "heardPcmRef") != NULL);
}

/* What a remake's spec says of lane [lane], or NULL: it has no pedals then. */
static const le_json_value* le_pr_spec_lane(const le_pr_manifest* m,
                                            int32_t lane) {
  const le_json_value* lanes = le_json_get(m->spec, "lanes");
  for (int i = 0; i < le_json_length(lanes); ++i) {
    const le_json_value* entry = le_json_at(lanes, i);
    if ((int32_t)le_json_number(le_json_get(entry, "lane"), -1) == lane) {
      return entry;
    }
  }
  return NULL;
}

/* The kind-0 `layers` entry of [channel]'s retire of (slot, generation) at
 * capture frame [frame], or -1 when the manifest lists none. The frame tells
 * two passes of a long overdub apart that used the same slot. */
static int le_pr_find_layer(const le_pr_manifest* m, int32_t channel,
                            int32_t slot, uint32_t generation,
                            uint64_t frame) {
  const int n = le_json_length(m->layers);
  for (int i = 0; i < n; ++i) {
    const le_json_value* v = le_json_at(m->layers, i);
    if ((int32_t)le_json_number(le_json_get(v, "channel"), -1) == channel &&
        (int32_t)le_json_number(le_json_get(v, "slot"), -1) == slot &&
        (uint32_t)le_json_number(le_json_get(v, "generation"), 0) ==
            generation &&
        le_json_number(le_json_get(v, "frame"), -1) == (double)frame &&
        le_json_number(le_json_get(v, "kind"), 0) == 0) {
      return i;
    }
  }
  return -1;
}

/* The last kind-2 entry of [channel] copied after `results` of its takes and
 * passes had finished in the capture (SEG-50): what the last of them left
 * playing. -1 when none was. */
static int le_pr_find_played(const le_pr_manifest* m, int32_t channel,
                             uint32_t results) {
  for (int i = le_json_length(m->layers) - 1; i >= 0; --i) {
    const le_json_value* v = le_json_at(m->layers, i);
    if (le_json_number(le_json_get(v, "kind"), 0) == 2 &&
        le_json_number(le_json_get(v, "channel"), -1) == channel &&
        le_json_number(le_json_get(v, "generation"), -1) == results) {
      return i;
    }
  }
  return -1;
}

/* Whether a track the arm snapshot deferred played nothing as the capture
 * began: it was empty, or recorded a take. A take that recorded as the
 * snapshot was read may have finished before the arm applied, unlogged: it
 * was still recording only if its end, or a Clear that dropped it, is the
 * first thing the log has of the track, or if the disarm found it recording
 * still. */
static int le_pr_arm_played_nothing(const le_pr_manifest* m,
                                    const le_pr_log_entry* log, int log_count,
                                    const le_json_value* arm_track,
                                    int32_t channel) {
  char state[16];
  if (!le_json_string(le_json_get(arm_track, "state"), state, sizeof(state))) {
    return 0;
  }
  if (strcmp(state, "empty") == 0) return 1;
  if (strcmp(state, "recording") != 0) return 0;
  for (int i = 0; i < log_count; ++i) {
    const int32_t code = log[i].cmd.code;
    if (code == LE_PLOG_RECORD_END && log[i].cmd.take.channel == channel) {
      return 1;
    }
    if ((code == LE_CMD_CLEAR || code == LE_CMD_UNDO_TO_EMPTY) &&
        log[i].cmd.arg_i == channel) {
      /* A finished take was staged as the Clear replaced it. */
      return le_pr_find_played(m, channel, 0) < 0;
    }
    if (code == LE_PLOG_LAYER_RETIRED && log[i].cmd.evt.channel == channel) {
      return 0;
    }
  }
  return le_json_string(
             le_json_get(le_pr_find_track(m->disarm_tracks, channel), "state"),
             state, sizeof(state)) &&
         strcmp(state, "recording") == 0;
}

/* Lane [lane]'s image of `layers` entry [index] for [plane], its length in
 * *frames and whether it is a heard image's side in *heard. *named is 0
 * when the entry names no file (a writer bug, not this stem's failure);
 * NULL with *named 1 means the file cannot be read. */
static float* le_pr_load_layer(const char* dir, const le_pr_manifest* m,
                               int index, int32_t lane, int plane,
                               int32_t* frames, int* heard, int* named) {
  const le_json_value* layer = le_json_at(m->layers, index);
  *heard = 0;
  *frames = (int32_t)le_json_number(le_json_get(layer, "frame_count"), 0);
  const le_json_value* name = le_json_get(layer, "filename");
  *named = name != NULL;
  if (name == NULL) return NULL;
  char filename[64];
  if (!le_json_string(name, filename, sizeof(filename))) return NULL;
  char path[LE_PR_FULL_PATH_MAX];
  snprintf(path, sizeof(path), "%s/%s", dir, filename);
  return le_pr_read_layer_plane(
      path, *frames,
      (int32_t)le_json_number(le_json_get(layer, "lane_count"), 1),
      (uint32_t)le_json_number(le_json_get(layer, "heard_mask"), 0), lane,
      plane, heard);
}

/* ---- overdub passes (#1808) ----
 *
 * An overdub writes the live buffer in place and backs the old value up into
 * a shadow, so the image a pass retires is the loop as it was BEFORE that
 * pass. The write head trails the read head by the record offset d
 * (le_dub_write_index), so pass j's writes are first read L - d frames after
 * it starts: with a_j the frame of the pass's first write and L the loop
 * length, the track plays
 *
 *   the take                   until a_1 + L - d,
 *   pass j's result            over [a_j + L - d, a_(j+1) + L - d),
 *   the last pass's result     from a_n + L - d,
 *
 * (each switch at the latest on the frame after its pass retires, from which
 * both images read the same until then unless the head jumps), and pass j's
 * result is the image the NEXT pass retires; the last pass's is
 * the disarm image when the track still plays it as the capture ends, else
 * the image staged before the operation that replaced it (a kind-2 entry,
 * SEG-50). A result that was heard and that no image holds fails the stem. A complete pass retires on its last write
 * (le_dub_boundary), so its a_j is r - L + 1 and the next pass of the same
 * session starts on r + 1, or whole loops later when a boundary with no
 * spare shadow merged passes. A pass that a punch-out cut short retires
 * once its remainder has drained, at no fixed distance from its start: it
 * starts where its session's previous pass ended, or on what began the
 * session, the press that punched in (LE_CMD_RECORD, logged as it applies,
 * so the one a later press punched out) or the finalize the take went on
 * from (RECORD_END, the record/dub toggle). A Sync or Band take played past
 * its length lays the rest over its own start (SEG-276): that pass began where
 * the length ran out, L frames after the take's RECORD_START. A quantized punch-in fires
 * unlogged; its pass is taken to be complete. A track the arm found
 * overdubbing (a deferred arm lane) plays its first retired image from
 * frame 0.
 *
 * le_pr_plan_dubs reads a channel's log once and lists these switches, so
 * the segment walk can place each one at its frame, which may come before
 * the retire that names its image. */

#define LE_PR_DUB_NONE (-1)   /* no image */
#define LE_PR_DUB_DISARM (-2) /* the disarm snapshot's image of the lane */

typedef struct le_pr_dub_edge {
  uint64_t frame;
  int32_t image; /* a `layers` index, LE_PR_DUB_DISARM or LE_PR_DUB_NONE */
} le_pr_dub_edge;

typedef struct le_pr_dub_plan {
  le_pr_dub_edge* edges; /* in frame order */
  int edge_count;
  /* By log index, the image a RECORD_END's take plays from its finalize:
   * the first pass's retired image when it was overdubbed, else the disarm
   * image or the one staged before the take was replaced. LE_PR_DUB_NONE (no
   * segment) for a take that never sounded. */
  int32_t* take_image;
  int failed; /* an image that was heard is in no file */
} le_pr_dub_plan;

#define LE_PR_DUB_PRESSES 8 /* the presses a pass's start is read from */

typedef struct le_pr_dub_walk {
  /* The take the passes are laid on: open from a RECORD_END (take_log, its
   * log index), or from the arm or a staged image (322, SEG-50), which have
   * their own segment (take_log -1); closed by anything that replaces the
   * material. results: the takes and passes finished so far, as
   * the engine counts them (le_pr_find_played). */
  int open, take_log;
  int64_t floor; /* no pass is heard before this frame */
  uint32_t results;
  int retires;    /* passes retired on it so far */
  int first_edge; /* its first switch, an index into the plan's edges */
  int last_edge;  /* the switch whose image the next retire names */
  /* The frame that switch is first heard on, unless the head jumped into the
   * pass before it. */
  int64_t due;
  int jumped;
  /* Where the next pass starts: in a session after a complete pass (start),
   * after the take's finalize (take_frame, cont), or idle. */
  enum { LE_PR_DUB_IDLE, LE_PR_DUB_TAKE, LE_PR_DUB_SESSION } state;
  int64_t start, take_frame, cont;
  /* The take's first frame, before the capture (negative) for one the arm
   * found recording; its own frame for a take that defined the loop, or one
   * whose log does not say (before version 29). */
  int64_t take_start;
  /* The Record and Stop presses on the channel since the last retire, the
   * latest LE_PR_DUB_PRESSES of them. Every press is logged as it applies,
   * one that starts nothing included. */
  int presses;
  int64_t press_frame[LE_PR_DUB_PRESSES];
  uint8_t press_record[LE_PR_DUB_PRESSES];
} le_pr_dub_walk;

static void le_pr_dub_press(le_pr_dub_walk* w, uint64_t frame, int record) {
  if (w->presses == LE_PR_DUB_PRESSES) {
    memmove(w->press_frame, w->press_frame + 1,
            (LE_PR_DUB_PRESSES - 1) * sizeof(w->press_frame[0]));
    memmove(w->press_record, w->press_record + 1,
            (LE_PR_DUB_PRESSES - 1) * sizeof(w->press_record[0]));
    w->presses--;
  }
  w->press_frame[w->presses] = (int64_t)frame;
  w->press_record[w->presses] = (uint8_t)record;
  w->presses++;
}

/* Whether a Record press applied on `frame`. */
static int le_pr_dub_record_at(const le_pr_dub_walk* w, int64_t frame) {
  for (int k = 0; k < w->presses; ++k) {
    if (w->press_record[k] && w->press_frame[k] == frame) return 1;
  }
  return 0;
}

/* The latest Record press, or, when a press follows one, the latest one a
 * press follows: the punch-in of a session a press punched out. -1 when
 * there is none. */
static int64_t le_pr_dub_punch_in(const le_pr_dub_walk* w) {
  int64_t latest = -1;
  for (int k = w->presses - 1; k >= 0; --k) {
    if (!w->press_record[k]) continue;
    if (k < w->presses - 1) return w->press_frame[k];
    if (latest < 0) latest = w->press_frame[k];
  }
  return latest;
}

/* Ends the take's run of passes at `frame`, where [image] (LE_PR_DUB_NONE
 * when no file has it) is what the track played until then. A switch at or
 * after `frame` never happened; the last one before it, and a take never
 * overdubbed from its finalize, play that image, and fail the stem without
 * one. */
static void le_pr_dub_close(le_pr_dub_plan* p, le_pr_dub_walk* w,
                            uint64_t frame, int32_t image) {
  if (!w->open) return;
  while (p->edge_count > 0 && p->edges[p->edge_count - 1].frame >= frame) {
    p->edge_count--;
  }
  if (w->last_edge >= 0 && w->last_edge < p->edge_count) {
    if (image == LE_PR_DUB_NONE && !w->jumped && (int64_t)frame <= w->due) {
      p->edge_count = w->last_edge; /* retired, but not heard yet */
    } else {
      p->edges[w->last_edge].image = image;
      if (image == LE_PR_DUB_NONE) p->failed = 1;
    }
  }
  if (w->retires == 0 && w->take_log >= 0 && frame > (uint64_t)w->take_frame) {
    p->take_image[w->take_log] = image;
    if (image == LE_PR_DUB_NONE) p->failed = 1;
  }
  w->open = 0;
  w->last_edge = -1;
  w->state = LE_PR_DUB_IDLE;
  w->presses = 0;
}

/* le_pr_dub_close where an operation at `frame` replaced the material. */
static void le_pr_dub_replaced(const le_pr_manifest* m, int32_t channel,
                               le_pr_dub_plan* p, le_pr_dub_walk* w,
                               uint64_t frame) {
  le_pr_dub_close(p, w, frame,
                  le_pr_find_played(m, channel, w->results));
}

/* The frame of the first write of the pass that retired at `r`, `len` frames
 * long; before the capture (negative) for a pass the arm found running. A
 * complete pass started `len - 1` frames before its retire, so a press on
 * that frame began it. Otherwise (see the section comment): */
static int64_t le_pr_dub_pass_start(const le_pr_dub_walk* w, uint64_t r,
                                    int32_t len) {
  const int64_t full = (int64_t)r + 1 - len;
  if (w->state == LE_PR_DUB_SESSION) {
    /* The session went on: this pass starts where the last one ended, or,
     * after passes that retired nothing (a boundary with no spare shadow
     * merges them), a whole number of loops later. A punch-in a later press
     * punched out began a new session after one that ended on a boundary. */
    if (full >= w->start && (full - w->start) % len == 0) return full;
    if (le_pr_dub_record_at(w, full)) return full;
    for (int k = 0; k + 1 < w->presses; ++k) {
      if (w->press_record[k]) return le_pr_dub_punch_in(w);
    }
    return w->start;
  }
  if (le_pr_dub_record_at(w, full)) return full;
  if (w->state == LE_PR_DUB_TAKE) {
    /* A punch-in after the finalize, punched out by a later press. */
    for (int k = 0; k + 1 < w->presses; ++k) {
      if (w->press_record[k]) return le_pr_dub_punch_in(w);
    }
    /* The dub went on from the finalize: a complete first pass, or one a
     * press (or an unlogged quantized punch-out) cut short. */
    if (full == w->take_frame || full == w->cont) return full;
    if (w->presses > 0 || full < w->take_frame) return w->cont;
    return full; /* an unlogged punch-in, taken to start a complete pass */
  }
  const int64_t in = le_pr_dub_punch_in(w);
  return in >= 0 ? in : full;
}

static void le_pr_dub_plan_free(le_pr_dub_plan* p) {
  free(p->edges);
  free(p->take_image);
}

/* Lists [channel]'s overdub switches (see the section comment). [arm] is 1
 * when an arm image plays from frame 0, 2 when the arm found the track
 * capturing (a deferred lane: its first retire names what it played).
 * Returns 0 when the plan cannot be allocated. */
static int le_pr_plan_dubs(const le_pr_manifest* m, const le_pr_log_entry* log,
                           int log_count, int32_t channel,
                           int32_t disarm_take_id, int arm, le_pr_dub_plan* p) {
  memset(p, 0, sizeof(*p));
  /* One switch per retire, and the deferred arm's. */
  const size_t n = (size_t)(log_count > 0 ? log_count : 0) + 1;
  p->edges = (le_pr_dub_edge*)malloc(n * sizeof(le_pr_dub_edge));
  p->take_image = (int32_t*)malloc(n * sizeof(int32_t));
  if (p->edges == NULL || p->take_image == NULL) {
    le_pr_starved(NULL);
    le_pr_dub_plan_free(p);
    return 0;
  }
  for (int i = 0; i < log_count; ++i) p->take_image[i] = LE_PR_DUB_NONE;

  le_pr_dub_walk w;
  memset(&w, 0, sizeof(w));
  w.last_edge = -1;
  w.take_log = -1;
  w.state = LE_PR_DUB_IDLE;
  w.open = arm != 0;
  if (arm == 2) {
    /* Nothing names what a deferred lane plays at frame 0 but its first
     * retire, the loop before the pass the arm found running. */
    p->edges[0] = (le_pr_dub_edge){.frame = 0, .image = LE_PR_DUB_NONE};
    p->edge_count = 1;
    w.last_edge = 0;
  }

  for (int i = 0; i < log_count; ++i) {
    const le_pr_log_entry* e = &log[i];
    const int32_t code = e->cmd.code;
    if (code == LE_PLOG_RECORD_START && e->cmd.arg_i == channel) {
      le_pr_dub_replaced(m, channel, p, &w, e->frame);
    } else if (code == LE_PLOG_RECORD_END && e->cmd.take.channel == channel) {
      le_pr_dub_replaced(m, channel, p, &w, e->frame);
      w.results++;
      if (le_pr_take_dropped(log, log_count, i, channel)) continue;
      w.open = 1;
      w.take_log = i;
      w.retires = 0;
      w.first_edge = p->edge_count;
      w.state = LE_PR_DUB_TAKE;
      w.take_frame = (int64_t)e->frame;
      w.floor = w.take_frame + 1;
      w.presses = 0;
      /* A dub that goes on from a finalize starts on its frame when a press
       * applied it, before the frame's mix, and on the next frame when the
       * frame loop did, after the mix: a defining take's deferred seam
       * crossfade, an auto-finalize, a quantized finish. */
      int pressed = 0;
      for (int j = i - 1; j >= 0 && log[j].frame == e->frame; --j) {
        if (log[j].cmd.code == LE_CMD_RECORD && log[j].cmd.arg_i == channel) {
          pressed = 1;
        }
      }
      w.cont = w.take_frame + !pressed;
      w.take_start = w.take_frame - e->cmd.take.lead;
    } else if ((code == LE_CMD_RECORD || code == LE_CMD_STOP) &&
               e->cmd.arg_i == channel) {
      le_pr_dub_press(&w, e->frame, code == LE_CMD_RECORD);
    } else if ((code == LE_CMD_CLEAR || code == LE_CMD_UNDO_TO_EMPTY) &&
               e->cmd.arg_i == channel) {
      le_pr_dub_replaced(m, channel, p, &w, e->frame);
    } else if (code == LE_PLOG_SOURCE_APPLIED &&
               e->cmd.restore_log.channel == channel) {
      /* An overdub can start on the image's own first frame: its press is
       * logged as the block begins, before the mix logs the image. */
      const int pressed = le_pr_dub_record_at(&w, (int64_t)e->frame);
      le_pr_dub_replaced(m, channel, p, &w, e->frame);
      w.open = 1;
      w.take_log = -1;
      w.floor = (int64_t)e->frame + 1;
      w.retires = 0;
      w.first_edge = p->edge_count;
      w.last_edge = -1;
      w.state = LE_PR_DUB_IDLE;
      w.presses = 0;
      if (pressed) le_pr_dub_press(&w, e->frame, 1);
    } else if ((code == LE_PLOG_SOURCE_TRANSPORT &&
                e->cmd.restore_log.channel == channel &&
                e->cmd.restore_log.state == LE_TRACK_PLAYING) ||
               (code == LE_PLOG_REVERSE &&
                e->cmd.reverse_log.channel == channel) ||
               (code == LE_PLOG_SPEED && e->cmd.speed_log.channel == channel) ||
               (code == LE_PLOG_HEAD_SPAN &&
                e->cmd.span_log.channel == channel) ||
               (code == LE_PLOG_CLOCK_SLIP && channel >= 0 && channel < 32 &&
                (e->cmd.clock_slip_log.turned & (1u << channel)))) {
      w.jumped = 1;
    } else if (code == LE_PLOG_LAYER_RETIRED &&
               e->cmd.evt.channel == channel) {
      const int layer = le_pr_find_layer(m, channel, e->cmd.evt.slot,
                                         e->cmd.evt.generation, e->frame);
      /* Every logged retire is staged: one the manifest does not list was
       * lost (a full ring or manifest, a take that stopped by itself), and
       * the stem fails rather than play an older image. */
      if (layer < 0) {
        p->failed = 1;
        return 1;
      }
      w.results++;
      if (!w.open) continue;
      const int32_t len = (int32_t)le_json_number(
          le_json_get(le_json_at(m->layers, layer), "frame_count"), 0);
      /* This pass's pre-pass image is what the previous switch plays. */
      if (w.last_edge >= 0) {
        p->edges[w.last_edge].image = layer;
      } else if (w.retires == 0 && w.take_log >= 0) {
        p->take_image[w.take_log] = layer;
      }
      w.retires++;
      w.last_edge = -1;
      if (len <= 0) { /* no length to place this pass by */
        w.state = LE_PR_DUB_IDLE;
        w.presses = 0;
        continue;
      }
      /* The first pass began inside the take when that ran past its length. */
      if (w.state == LE_PR_DUB_TAKE && w.take_start < w.take_frame &&
          w.take_start + len < w.cont) {
        w.cont = w.take_start + len;
      }
      const int64_t a = le_pr_dub_pass_start(&w, e->frame, len);
      int64_t heard = a + len - m->latency_offset % len;
      /* From its retire on, the live buffer is the pass's result wherever it
       * is read: a Play that restarts the loop, or a turn, reads the pass
       * before the loop comes round to it (SEG-50). The callback logs the
       * stem as lost when the head jumps before the retire. */
      w.due = heard;
      w.jumped = 0;
      if (heard > (int64_t)e->frame + 1) heard = (int64_t)e->frame + 1;
      /* Never before the take: a pass is first heard after its finalize or
       * its image's 322 (or at the arm, for a take the arm found). */
      if (heard < w.floor) heard = w.floor;
      /* A switch on or before the take's last one supersedes it. */
      if (p->edge_count > w.first_edge &&
          (uint64_t)heard <= p->edges[p->edge_count - 1].frame) {
        w.last_edge = p->edge_count - 1;
      } else {
        p->edges[p->edge_count] = (le_pr_dub_edge){
            .frame = (uint64_t)heard, .image = LE_PR_DUB_NONE};
        w.last_edge = p->edge_count++;
      }
      if ((int64_t)e->frame == a + len - 1) {
        w.state = LE_PR_DUB_SESSION; /* the next pass goes on from here */
        w.start = (int64_t)e->frame + 1;
      } else {
        w.state = LE_PR_DUB_IDLE; /* cut short: the session ended */
      }
      w.presses = 0;
    }
  }
  /* What the track plays as the capture ends is an image staged since its
   * last change (a device change took the material away), else the disarm
   * snapshot's lane, unless that take is another one or the lane was still
   * being written. */
  const le_json_value* last = le_pr_find_lane(m->disarm_tracks, channel, 0);
  const int32_t take =
      w.take_log >= 0 ? log[w.take_log].cmd.take.take_id : 0;
  const int32_t played =
      le_pr_find_played(m, channel, w.results);
  le_pr_dub_close(p, &w, m->capture_frames,
                  played >= 0 ? played
                  : le_json_get(last, "pcmRef") != NULL &&
                          (take == 0 || take == disarm_take_id)
                      ? LE_PR_DUB_DISARM
                      : LE_PR_DUB_NONE);
  return 1;
}

/* Frees a track's images, its renders and the build itself. */
static void le_pr_track_close(le_pr_track_build* build) {
  if (build == NULL) return;
  for (int i = 0; i < build->segment_count; ++i) {
    if (build->segments[i].owns_image) free(build->segments[i].image);
    if (build->segments[i].owns_src) free(build->segments[i].src);
  }
  free(build);
}

/* The loop phase [arm_track]'s image of `frames` frames plays from at
 * capture frame 0 (see le_pr_track_open's arm segment). */
static uint64_t le_pr_arm_phase(const le_pr_manifest* m,
                                const le_json_value* arm_track,
                                int32_t frames) {
  if (!m->perf_arm_present) return 0;
  const int64_t anchor =
      arm_track != NULL
          ? (int64_t)le_json_number(le_json_get(arm_track, "anchorLap"), 0)
          : 0;
  const int64_t multiple =
      arm_track != NULL
          ? (int64_t)le_json_number(le_json_get(arm_track, "multiple"), 1)
          : 1;
  /* The anchor's laps in the image's own segments (a take laid down at
   * another tempo is not multiple * master frames long), taken off modulo
   * the image so the phase stays non-negative (le_pr_append_segment reduces
   * it). */
  const uint64_t anchor_frames =
      frames > 0 && anchor > 0 && multiple > 1
          ? (uint64_t)(anchor % multiple) * (uint64_t)(frames / multiple)
          : 0;
  return (uint64_t)m->perf_arm_iteration * (uint64_t)m->perf_arm_master_len +
         (uint64_t)m->perf_arm_position +
         (anchor_frames > 0 ? (uint64_t)frames - anchor_frames : 0);
}

/* The image a plan names (a `layers` index or LE_PR_DUB_DISARM) for lane
 * [lane] and [plane], as le_pr_snapshot_image returns one: *present 0 when
 * nothing is named, NULL with *present 1 when it cannot be read. */
static float* le_pr_dub_image(const char* dir, const le_pr_manifest* m,
                              int32_t channel, int32_t lane, int32_t image,
                              int plane, int32_t* frames, int* heard,
                              int* present) {
  *frames = 0;
  *heard = 0;
  *present = 0;
  if (image == LE_PR_DUB_DISARM) {
    return le_pr_snapshot_lane_image(dir, m->disarm_tracks, channel, lane,
                                     plane, frames, heard, present);
  }
  if (image < 0) return NULL;
  return le_pr_load_layer(dir, m, image, lane, plane, frames, heard, present);
}

/* Places an overdub switch (#1808): the track plays [edge]'s image from its
 * frame on, from the loop phase it has reached (#255): a layer image is
 * loop-position-indexed, and live playback kept its position running while
 * the buffer changed under it. A track the arm found capturing has no phase
 * yet: its first image plays from the arm's. Returns 1 when it appended a
 * segment; a named image that cannot be read fails the stem. */
static int le_pr_apply_dub(le_pr_track_build* b, const char* dir,
                           const le_pr_manifest* m,
                           const le_json_value* arm_track, int32_t channel,
                           int32_t lane, int plane,
                           const le_pr_dub_edge* edge) {
  int32_t frames;
  int heard, present;
  float* image = le_pr_dub_image(dir, m, channel, lane, edge->image, plane,
                                 &frames, &heard, &present);
  if (!present) return 0;
  if (image == NULL) {
    b->load_failed = 1;
    return 0;
  }
  const le_pr_segment* last = &b->segments[b->segment_count - 1];
  const double phase = last->image != NULL
                           ? le_pr_build_phase_at(b, edge->frame)
                           : (double)le_pr_arm_phase(m, arm_track, frames);
  const int stopped = last->silent;
  le_pr_append_segment(b, edge->frame, phase, image, frames);
  le_pr_mark_heard(b, heard);
  /* A pass that retires after its track stopped (the drain completes after
   * the Stop) stays silent (#1170). */
  if (!b->load_failed) b->segments[b->segment_count - 1].silent = stopped;
  return !b->load_failed;
}

/* Builds channel `channel`'s reconstruction (its segments, from the
 * snapshots and the log), ready for le_pr_track_render to play it a block
 * at a time, or NULL if a pcmRef/layer file this channel's manifest entries
 * actually name could not be read (the per-stem "partial success" failure
 * this part's acceptance criteria describe) or the build could not be
 * allocated. Channels can come from either snapshot or an applied
 * restoration fact. What it holds is the work (the images it plays and the
 * segment table), never the capture's length (#1747).
 *
 * [lane] is the lane it plays (#1824). The lanes of a track share one
 * transport, so every lane's build has the same segments, from the same
 * facts, and reads its own images in them: lane [lane] of each layer and
 * snapshot, silence where the lane held nothing of the take. The track's
 * arm state and settled take are lane 0's, which every lane shares.
 *
 * [plane] 0 is the clean take; 1 and 2 are the left and right sides of
 * the lane's heard image (#1713), read wherever the material has one and
 * the clean take elsewhere, through the same segments. The right side is opened
 * after the left, and is given it ([left], NULL for the other planes): it
 * finishes the renders that hold both (le_pr_render_source). */
static le_pr_track_build* le_pr_track_open(const char* dir,
                                           const le_pr_manifest* m,
                                           const le_pr_log_entry* log,
                                           int log_count, int32_t channel,
                                           int32_t lane, int plane,
                                           const le_pr_track_build* left) {
  /* On the heap: LE_PR_MAX_SEGMENTS segments are more than a worker
   * thread's default stack holds with room to spare (512 KiB on macOS). */
  le_pr_track_build* build =
      (le_pr_track_build*)le_pr_starved(calloc(1, sizeof(le_pr_track_build)));
  if (build == NULL) return NULL;
  build->numer = 1;
  build->denom = 1;
  build->play_len = 0;
  build->next_src_len = 0;
  build->next_bridge = 0;
  build->play_gain = -1.0f;
  /* A baseline silence segment at frame 0 always exists first — even a
   * track absent from armSnapshot entirely (recorded fresh later, or
   * mid-overdub/deferred at arm) needs SOMETHING covering [0, first real
   * transition), or the render loop below would find zero segments whose
   * start_frame <= an early frame and underflow the unsigned frame math.
   * A real arm-time image, when present, simply appends its own segment
   * right after this one at the same frame 0 (superseding it immediately —
   * see le_pr_append_segment's "later transition supersedes" note). */
  le_pr_append_segment(build, 0, 0, NULL, 0);

  /* An arm-image segment anchors at the master loop phase the PERF_ARMED fact
   * recorded (#262): the exact clock.position (within loop_iteration) the
   * audio thread held when LE_CMD_PERF_ARM applied — capture frame 0. For a
   * multi-loop arm image (image_len > master_len) the sub-cycle matters, so
   * the phase is the absolute master frame `iteration * master_len + position`
   * reduced modulo image_len by le_pr_append_segment (#260). This REPLACES the
   * race-stale armSnapshot.clockFrame the control thread sampled before lane
   * capture and manifest I/O — deleted with no fallback (events.log v4). The
   * mid-cycle layer-retire rotation (#255) shared this "segment restarts its
   * image at index 0" root cause. A pre-4 capture has no fact and anchors at
   * phase 0 — unsupported, per the version bump.
   *
   * The sub-cycle is counted from the take's own anchor (#854): a take of
   * multiple k played from lap `anchorLap` (the arm snapshot's, absent = 0)
   * reads segment (iteration - anchorLap) mod k, as the callback does. */
  const le_json_value* arm_track = le_pr_find_track(m->arm_tracks, channel);
  const le_json_value* arm_lane = le_pr_find_lane(m->arm_tracks, channel, 0);
  /* 1: an arm image plays from frame 0; 2: the arm found the track
   * capturing (le_pr_plan_dubs). Lane 0's, the track's. */
  int arm_take = 0;
  if (arm_lane != NULL &&
      le_json_bool(le_json_get(arm_lane, "deferred"), 0) != 0) {
    if (!le_pr_arm_played_nothing(m, log, log_count, arm_track, channel)) {
      arm_take = 2;
    }
  } else if (arm_lane != NULL) {
    int32_t frames = 0;
    int arm_heard = 0;
    int present = 0;
    float* image = le_pr_snapshot_lane_image(dir, m->arm_tracks, channel, lane,
                                             plane, &frames, &arm_heard,
                                             &present);
    if (present) {
      if (image != NULL) {
        le_pr_append_segment(build, 0, le_pr_arm_phase(m, arm_track, frames),
                             image, frames);
        le_pr_mark_heard(build, arm_heard);
        arm_take = 1;
      } else {
        /* A `pcmRef` key exists but couldn't be read or extracted (e.g. a
         * value longer than the name buffer, or a non-string) — a real
         * data-integrity problem, not "no content here": surface it as a
         * per-stem failure rather than silently treating it as absent. */
        build->load_failed = 1;
      }
    }
  }

  /* The disarm image's take, by TAKE IDENTITY (#819): disarmSnapshot's
   * lane-0 image is the result of the RECORD_END whose logged take id matches
   * the settled take id the manifest recorded for this channel (`takeId`).
   * That id crossed the FFI boundary from the engine snapshot
   * (le_track_snapshot.settled_take_id) into performance.json, so the
   * renderer names the exact finalize the image is the result of — no longer
   * inferring it from "the FIRST RECORD_END while the channel is still
   * content-free". That ordinal proxy (deleted, no fallback) mis-anchored
   * whenever a finalize logged a RECORD_END before content existed (#264) or
   * a clear-then-re-record put the settled take AFTER an earlier END on the
   * same channel. The image plays from that finalize, or, when the take was
   * overdubbed, from where its last pass was first heard (#1808,
   * le_pr_plan_dubs); a settled take that predates the capture plays it after
   * its last pass in the capture, and the arm image before. */
  const le_json_value* disarm_lane =
      le_pr_find_lane(m->disarm_tracks, channel, 0);
  const int32_t disarm_take_id =
      disarm_lane != NULL
          ? (int32_t)le_json_number(le_json_get(disarm_lane, "takeId"), 0)
          : 0;
  /* Callback-applied source images (322/323, #1143): every 322 switches the
   * channel to the staged image it names (a channel may carry several per
   * capture — Clear Undo, layer Undo/Redo, Redo-from-empty), and each 322's
   * segment owns its own image, so a later 322 or a failure frees only the
   * image it loaded itself. */
  uint32_t restore_id = 0;
  float* restore_image = NULL; /* owned by its initial source segment */
  int restore_heard = 0;       /* whether it is a heard image's side */
  int32_t restore_len = 0;
  /* The frame of the last Cut: the callback stops a track there without a
   * fade (#1400), so a 323 STOPPED on it snaps. */
  uint64_t cut_frame = UINT64_MAX;
  /* Overdub passes (#1808): where each take plays which image. */
  le_pr_dub_plan dubs;
  if (!le_pr_plan_dubs(m, log, log_count, channel, disarm_take_id, arm_take,
                       &dubs)) {
    le_pr_track_close(build);
    return NULL;
  }
  if (dubs.failed || m->log_overruns) build->load_failed = 1;
  int next_dub = 0;
  for (int i = 0; i < log_count && !build->load_failed; ++i) {
    if (m->running != NULL &&
        !atomic_load_explicit(m->running, memory_order_acquire)) {
      build->load_failed = 1; /* nobody waits for it any more */
      break;
    }
    const le_pr_log_entry* e = &log[i];
    /* A pass's switch lands before anything logged on its frame. */
    while (next_dub < dubs.edge_count &&
           dubs.edges[next_dub].frame <= e->frame && !build->load_failed) {
      if (le_pr_apply_dub(build, dir, m, arm_track, channel, lane, plane,
                          &dubs.edges[next_dub])) {
        restore_id = 0;
      }
      next_dub++;
    }
    if (build->load_failed) break;
    if (e->cmd.code == LE_CMD_CUT_SOUND) cut_frame = e->frame;
    if (e->cmd.code == LE_PLOG_SOURCE_TRANSPORT &&
        e->cmd.restore_log.channel == channel &&
        e->cmd.restore_log.image_id == 0 &&
        e->cmd.restore_log.state != LE_TRACK_EMPTY) {
      /* The snapshot source's Stop or Play (#1170): the material sounding
       * now, whichever fact loaded it, goes silent or sounds again from the
       * logged phase. An image source names its own id until an overdub
       * writes over it (SEG-50). */
      const le_pr_segment* last = &build->segments[build->segment_count - 1];
      const int32_t state = e->cmd.restore_log.state;
      const int32_t phase = e->cmd.restore_log.phase;
      restore_id = 0; /* an image is no longer the source once overdubbed */
      if ((state != LE_TRACK_PLAYING && state != LE_TRACK_STOPPED) ||
          (last->image != NULL &&
           (phase < 0 || phase >= last->image_len))) {
        build->load_failed = 1;
        break;
      }
      float* const image = last->image;
      const int32_t image_len = last->image_len;
      const double anchor =
          image != NULL ? le_pr_anchor(build, e->frame, phase) : 0.0;
      le_pr_append_segment(build, e->frame, 0, NULL, 0);
      if (build->load_failed) break;
      le_pr_segment* seg = &build->segments[build->segment_count - 1];
      seg->owns_image = 0;
      seg->image = image;
      seg->image_len = image_len;
      seg->rate = le_pr_rate(build, image_len);
      seg->phase0 = anchor;
      seg->silent = state == LE_TRACK_STOPPED;
      seg->snap_in = seg->silent && e->frame == cut_frame;
    } else if ((e->cmd.code == LE_PLOG_SOURCE_APPLIED || e->cmd.code == LE_PLOG_SOURCE_TRANSPORT) &&
        e->cmd.restore_log.channel == channel) {
      const int initial = e->cmd.code == LE_PLOG_SOURCE_APPLIED;
      const uint32_t id = e->cmd.restore_log.image_id;
      const int32_t state = e->cmd.restore_log.state, phase = e->cmd.restore_log.phase;
      if (initial) {
        restore_image = le_pr_restore_image(dir, m, channel, lane, id,
                                            &restore_len, plane,
                                            &restore_heard);
        restore_id = id;
      }
      if (!restore_image || !id || id != restore_id || phase < 0 || phase >= restore_len ||
          (state != LE_TRACK_PLAYING && state != LE_TRACK_STOPPED)) {
        if (initial) free(restore_image);
        build->load_failed = 1;
        break;
      }
      const double anchor = le_pr_anchor(build, e->frame, phase);
      le_pr_append_segment(build, e->frame, anchor,
                           initial ? restore_image : NULL, initial ? restore_len : 0);
      if (initial) le_pr_mark_heard(build, restore_heard);
      if (build->load_failed) break;
      le_pr_segment* seg = &build->segments[build->segment_count - 1];
      seg->silent = state == LE_TRACK_STOPPED;
      seg->snap_in = seg->silent && e->frame == cut_frame;
      if (!initial) {
        seg->owns_image = 0;
        seg->image = restore_image;
        seg->image_len = restore_len;
        seg->rate = le_pr_rate(build, restore_len);
        seg->phase0 = anchor;
      }
    } else if (e->cmd.code == LE_PLOG_RECORD_END &&
               e->cmd.take.channel == channel &&
               dubs.take_image[i] != LE_PR_DUB_NONE) {
      /* A take plays from its finalize: the image its first overdub pass
       * retired, the loop as it was before that pass (#1808), or, never
       * overdubbed, the disarm image when it is the settled take. */
      restore_id = 0;
      int32_t frames;
      int heard, present;
      float* image = le_pr_dub_image(dir, m, channel, lane,
                                     dubs.take_image[i], plane, &frames,
                                     &heard, &present);
      if (present) {
        if (image != NULL) {
          /* The segment anchors at the TRACK's epoch — the master
           * position at its logged RECORD_START plus the continuous
           * run to this finalize — NOT always 0, and NOT the master
           * lock's epoch mod the image length. Only the DEFINING
           * track's finalize (finalize_master, engine_process.c)
           * resets the loop clock; a track recorded fresh while the
           * master already runs finalizes via finalize_new_track,
           * which never touches the clock, and its buffer was WRITTEN
           * phase-locked from the master position at the record-start
           * press — a multi-loop take (k > 1) additionally cycles
           * relative to its own start iteration, which the RECORD_START
           * anchor captures and a lock-epoch derivation would not.
           * le_pr_record_end_phase (above) holds the full derivation,
           * including the defining-take and pre-arm-lock cases. */
          le_pr_append_segment(
              build, e->frame,
              le_pr_record_end_phase(m, log, log_count, channel, e->frame,
                                     &e->cmd, frames),
              image, frames);
          le_pr_mark_heard(build, heard);
          /* A fresh take reads forward (#1162): its direction reset is
           * logged with the finalize, whichever lands first in the file. */
          if (!build->load_failed) {
            build->segments[build->segment_count - 1].reversed = 0;
            build->segments[build->segment_count - 1].snap_in =
                le_pr_first_take_after_mix(log, log_count, i, channel)
                    ? LE_PR_SNAP_NEXT
                    : 1;
          }
        } else {
          build->load_failed = 1; /* present but unreadable, see above */
        }
      }
    } else if ((e->cmd.code == LE_CMD_CLEAR || e->cmd.code == LE_CMD_UNDO_TO_EMPTY) &&
               e->cmd.arg_i == channel) {
      /* Both empty the track at their logged frame: exact silence from here
       * (39 is raw-logged from events.log version 6, #1143). Any image source
       * ends with it; the next content supplies its own 322 or RECORD_END. */
      restore_id = 0;
      le_pr_append_segment(build, e->frame, 0, NULL, 0);
      if (!build->load_failed) {
        build->segments[build->segment_count - 1].reversed = 0; /* #1162 */
      }
    } else if (e->cmd.code == LE_PLOG_TRACK_GATE &&
               e->cmd.gate_log.channel == channel) {
      const double index = le_head_index_from_q32(
          (uint64_t)e->cmd.gate_log.index_lo |
          ((uint64_t)e->cmd.gate_log.index_hi << 32));
      if (e->cmd.gate_log.tail) {
        build->tail_gain = e->cmd.gate_log.gain;
        build->tail_index = index;
      } else {
        build->play_gain = e->cmd.gate_log.gain;
        build->play_index = index;
      }
    } else if (e->cmd.code == LE_PLOG_SPEED &&
               e->cmd.speed_log.channel == channel) {
      le_pr_apply_speed(build, e->frame, &e->cmd);
    } else if (e->cmd.code == LE_PLOG_CLOCK_SLIP && channel >= 0 &&
               channel < 32 &&
               (e->cmd.clock_slip_log.turned & (1u << channel))) {
      le_pr_apply_slip(build, e->frame, &e->cmd);
    } else if (e->cmd.code == LE_PLOG_SOURCE_LEN &&
               e->cmd.lanei.channel == channel) {
      build->next_src_len = e->cmd.lanei.value;
      build->next_bridge = e->cmd.lanei.lane;
    } else if (e->cmd.code == LE_PLOG_HEAD_SPAN &&
               e->cmd.span_log.channel == channel) {
      le_pr_apply_span(build, e->frame, &e->cmd);
    } else if (e->cmd.code == LE_PLOG_TRANSPOSE &&
               e->cmd.transpose_log.channel == channel) {
      if (!le_pr_apply_transpose(build, left, plane, e->frame, &e->cmd,
                                 m->sample_rate)) {
        build->load_failed = 1;
      }
    } else if (e->cmd.code == LE_PLOG_REVERSE &&
               e->cmd.reverse_log.channel == channel) {
      le_pr_apply_direction(build, e->frame, e->cmd.reverse_log.reversed != 0,
                            e->cmd.reverse_log.read_index,
                            e->cmd.reverse_log.turn_frames);
    }
    if (build->load_failed) break;
  }
  /* The switches after the last logged fact: the last pass's, typically. */
  while (next_dub < dubs.edge_count && !build->load_failed) {
    le_pr_apply_dub(build, dir, m, arm_track, channel, lane, plane,
                    &dubs.edges[next_dub]);
    next_dub++;
  }
  le_pr_dub_plan_free(&dubs);

  if (build->load_failed) {
    le_pr_track_close(build);
    return NULL;
  }

  /* The play and tail gains (#1400), stepped exactly as mix_tracks_frame
   * steps the callback's: a segment the track sounds through fades in, a
   * STOPPED one (323) hands the gain to a tail that reads the material on
   * and fades out, an emptying cuts at once, and a finalize's take starts at
   * full gain. */
  build->gate_step = le_gate_step_size(m->sample_rate);
  build->gate_min = 2 * (m->sample_rate / 100 > 0 ? m->sample_rate / 100 : 1);
  build->seg_heard = 0;
  build->seg_index = 0;
  build->entered = -1;
  /* The lane's pitch bridge (#1675), laid on the head at capture frame 0 as
   * the callback lays it at the arm. */
  memset(&build->bridge, 0, sizeof(build->bridge));
  build->bridge.clock0 = m->perf_arm_fx_clock;
  build->bridge.hop = le_bridge_hop(m->sample_rate);
  build->bridge.offset = le_bridge_offset(channel, lane, build->bridge.hop);
  build->bridge.sample_rate = m->sample_rate;
  return build;
}

/* Renders capture frames [f0, f0 + n) of [build]'s stem into out[0..n),
 * going on from where the previous call stopped (calls cover the capture in
 * order). With [heard_out], it notes each frame whose material is a heard
 * image, and with [stopped_out] each at which the track has stopped sounding:
 * where a Stop's fade-out ends, or a Cut or Clear ends it at once. [runs] only
 * from the clean pass. */
static void le_pr_track_render(le_pr_track_build* build, uint64_t f0,
                               int32_t n, float* out, le_pr_gate_runs* runs,
                               uint8_t* stopped_out, uint8_t* heard_out) {
  const float gate_step = build->gate_step;
  const int32_t gate_min = build->gate_min;
  float play_gain = build->play_gain;
  float tail_gain = build->tail_gain;
  double play_index = build->play_index;
  double tail_index = build->tail_index;
  int seg_heard = build->seg_heard;
  int seg_index = build->seg_index;
  int entered = build->entered;
  le_pr_bridge_run* const bridge = &build->bridge;
  for (uint64_t f = f0; f < f0 + (uint64_t)n; ++f) {
    const int sounded = play_gain > 0.0f || tail_gain > 0.0f;
    while (seg_index + 1 < build->segment_count &&
          build->segments[seg_index + 1].start_frame <= f) {
      seg_index++;
    }
    const le_pr_segment* seg = &build->segments[seg_index];
    const int has_image = seg->image != NULL && seg->image_len > 0;
    const int audible = has_image && !seg->silent;
    if (seg_index != entered) {
      entered = seg_index;
      seg_heard = heard_out != NULL && le_pr_segment_heard(build, seg_index);
      if (seg->bridge_bits & LE_PR_BRIDGE_RESTART) bridge->lane.live = 0;
      const uint8_t on = has_image && seg->image_len >= gate_min;
      if (runs != NULL && runs->count < LE_PR_MAX_SEGMENTS &&
          (runs->count == 0 || runs->on[runs->count - 1] != on)) {
        runs->frame[runs->count] = f;
        runs->on[runs->count] = on;
        runs->count++;
      }
      if (!on) {
        play_gain = audible ? 1.0f : 0.0f;
        tail_gain = 0.0f;
      } else if (seg->snap_in) {
        play_gain = audible ? 1.0f : 0.0f; /* a finalize, or a Cut's stop */
        tail_gain = 0.0f;
      } else if (play_gain < 0.0f) {
        play_gain = audible ? 1.0f : 0.0f; /* the arm logged no gain */
      } else if (!audible && play_gain > 0.0f) {
        if (play_gain >= tail_gain) { /* the Stop; the louder voice stays */
          tail_gain = play_gain;
          tail_index = play_index;
        }
        play_gain = 0.0f;
      }
    }
    play_gain = le_gate_step(play_gain, audible ? 1.0f : 0.0f, gate_step);
    tail_gain = le_gate_step(tail_gain, 0.0f, gate_step);
    if (stopped_out != NULL) {
      stopped_out[f - f0] = sounded && !audible && tail_gain == 0.0f;
    }
    float x = 0.0f;
    if (audible) {
      if (seg->snap_in != LE_PR_SNAP_NEXT || f != seg->start_frame) {
        x = le_pr_segment_sample(seg, f, bridge) * play_gain;
      }
      play_index = le_pr_segment_index(seg, f);
    }
    if (tail_gain > 0.0f) {
      x += le_pr_tail_sample(seg, &tail_index, f, bridge, !audible) *
           tail_gain;
    }
    out[f - f0] = x;
    /* Whether the lane's material is a heard image (#1713): the segment's
     * (sounding or stopped: the callback keeps playing the image while its
     * slot holds one). */
    /* 2: a finalize's take with an image, which the callback already
     * plays at full image (its lane crossfaded in while it recorded). */
    if (heard_out != NULL) {
      heard_out[f - f0] = (uint8_t)(seg_heard ? (seg->snap_in ? 2 : 1) : 0);
    }
  }
  build->play_gain = play_gain;
  build->tail_gain = tail_gain;
  build->play_index = play_index;
  build->tail_index = tail_index;
  build->seg_heard = seg_heard;
  build->seg_index = seg_index;
  build->entered = entered;
}

/* ---- wet pass + master reconstruction (part 8) ---- */

/* Reinterprets `bits` as the `float` it was bit-cast from — the same
 * reinterpretation engine_private.h's `bits_to_f32` performs for every
 * atomic float field in this engine, applied here to a plain log payload
 * (LE_PLOG_SET_LANE_FX_PARAM/_MONITOR_FX_PARAM's `fx.type` field carries a
 * param value this way — see perf_log_ring.h). */
static float le_pr_bits_to_f32(uint32_t bits) {
  float f;
  memcpy(&f, &bits, sizeof(f));
  return f;
}

/* One lane's effects chain, mirroring `le_lane`'s
 * a_fx_count/a_fx_type/a_fx_param fields — plus the two enable-flag levels
 * (a_fx_enabled / a_fx_chain_enabled) — closely enough to drive
 * fx_apply_chain directly. The enable bits seed all-1 at arm: the manifest
 * carries no arm-time enabled state until part 3, so a pre-arm disable is
 * invisible to this render (matching the fixed golden-parity protocol, which
 * arms from a default-enabled engine). */
typedef struct le_pr_fx_chain {
  int32_t count;
  int32_t pre; /* leading Pre entries (#1741: what a heard image stands for) */
  int32_t type[LE_FX_MAX];
  float params[LE_FX_MAX][LE_FX_PARAMS];
  int32_t enabled[LE_FX_MAX];
  int32_t chain_enabled;
  /* The frame after the last recipe's (0 none): a switch logged behind it on
   * its own frame was pressed before it (LE_PLOG_FX_ENTRY_CHAIN_ON). */
  uint64_t recipe_end;
} le_pr_fx_chain;

static void le_pr_fx_chain_init_empty(le_pr_fx_chain* c) {
  c->count = 0;
  c->pre = 0;
  c->chain_enabled = 1;
  c->recipe_end = 0;
  for (int i = 0; i < LE_FX_MAX; ++i) {
    c->type[i] = LE_FX_NONE;
    c->enabled[i] = 1;
    for (int p = 0; p < LE_FX_PARAMS; ++p) c->params[i][p] = 0.0f;
  }
}

/* Seeds a chain from a lane's `effects` array (the arm-snapshot's entry
 * for the lane, or NULL for a lane with no arm-time presence — starts empty,
 * exactly like a freshly recorded track's live chain before any FX command
 * has ever touched it). A malformed manifest entry with more than LE_FX_MAX
 * effects is truncated rather than overrunning the fixed arrays. */
static void le_pr_fx_chain_init_from_lane(le_pr_fx_chain* c,
                                          const le_json_value* lane) {
  le_pr_fx_chain_init_empty(c);
  if (lane == NULL) return;
  c->chain_enabled = le_json_bool(le_json_get(lane, "chainEnabled"), 1);
  const le_json_value* effects = le_json_get(lane, "effects");
  const int n = le_json_length(effects);
  c->count = n > LE_FX_MAX ? LE_FX_MAX : n;
  for (int i = 0; i < c->count; ++i) {
    const le_json_value* entry = le_json_at(effects, i);
    c->enabled[i] = le_json_bool(le_json_get(entry, "enabled"), 1);
    c->type[i] =
        (int32_t)le_json_number(le_json_get(entry, "type"), LE_FX_NONE);
    const le_json_value* params = le_json_get(entry, "params");
    for (int p = 0; p < LE_FX_PARAMS; ++p) {
      c->params[i][p] = (float)le_json_number(le_json_at(params, p), 0.0);
    }
    /* The Pre run leads the chain (an entry's "placement", absent = Post). */
    char placement[8];
    if (c->pre == i &&
        le_json_string(le_json_get(entry, "placement"), placement,
                       sizeof(placement)) &&
        strcmp(placement, "pre") == 0) {
      c->pre = i + 1;
    }
  }
}

/* What a live slot goes through when a type lands on it: its buffers (control
 * side, before the command), then the ring handler's reset. The one sequence
 * the arm set-up and the logged type changes both replay. Returns 0 on an
 * allocation failure. */
static int le_pr_reset_slot(le_fx_state* fx, int s, int32_t type,
                            int32_t sample_rate) {
  const int ok = type == LE_FX_NONE ||
                 le_fx_prepare(fx, s, type, sample_rate) == LE_OK;
  le_fx_entry_reset(fx, s, type);
  return ok;
}

/* What the callback does to a live slot when a logged type command lands on
 * it (le_fx_entry_renew): its buffers, then the renewal, which clears its
 * rings through the enable edge. Returns 0 on an allocation failure. */
static int le_pr_renew_slot(le_fx_state* fx, int s, int32_t type,
                            int sounding, int32_t sample_rate) {
  const int ok = type == LE_FX_NONE ||
                 le_fx_prepare(fx, s, type, sample_rate) == LE_OK;
  le_fx_entry_renew(fx, s, type, sounding);
  return ok;
}

/* What a logged recipe entry (LE_PLOG_LANE_FX_ENTRY) does to its slot, as
 * the callback did it (le_fx_recipe_apply): the entry's channel handling, its
 * type and switch, and for a new entry the type's defaults, a reset and the
 * enable ramp where the live one stood. An entry that stayed but is not the
 * type this render holds landed between the arm snapshot and the arm: it
 * starts here (its settings follow, le_perf_capture::lane_fx_logged). Returns
 * 0 on an allocation failure. */
static int le_pr_apply_entry(le_fx_state* fx, le_pr_fx_chain* chain,
                             const le_log_command* cmd, int32_t sample_rate) {
  const int s = cmd->fx_entry_log.index;
  const int32_t type = cmd->fx_entry_log.type;
  const int flags = cmd->fx_entry_log.flags;
  if (s >= LE_FX_MAX) return 1;
  le_fx_chan* const c = &fx->chan[s];
  const int rack_moved = c->rack != cmd->fx_entry_log.rack;
  c->in_mode = cmd->fx_entry_log.in_mode;
  c->out_mode = cmd->fx_entry_log.out_mode;
  c->rack = cmd->fx_entry_log.rack;
  c->level = cmd->fx_entry_log.level;
  le_pan_gains(cmd->fx_entry_log.placement, &c->gl, &c->gr);
  const int renew = (flags & LE_PLOG_FX_ENTRY_RENEWED) ||
                    (type != LE_FX_NONE && chain->type[s] != type);
  chain->type[s] = type;
  chain->enabled[s] = (flags & LE_PLOG_FX_ENTRY_ENABLED) != 0;
  chain->chain_enabled = (flags & LE_PLOG_FX_ENTRY_CHAIN_ON) != 0;
  int ok = 1;
  if (renew) {
    le_fx_defaults(type, chain->params[s]);
    ok = le_pr_reset_slot(fx, s, type, sample_rate);
    fx->steady &= ~((uint64_t)1 << s); /* it starts from power-on */
    le_fx_enable_seed_at(fx, s, !(flags & LE_PLOG_FX_ENTRY_FROM_BYPASS));
  }
  if (rack_moved) le_fx_rack_reset(fx, s);
  return ok;
}

/* Whether the running chain's channel handling does anything, by the live
 * snapshot's rule (le_fx_chan_snapshot). */
static void le_pr_chan_any(le_fx_state* fx, int32_t count) {
  int32_t any = 0;
  for (int32_t s = 0; s < count; ++s) {
    const le_fx_chan* c = &fx->chan[s];
    if (c->in_mode != LE_FX_CHAN_IN_STEREO ||
        c->out_mode != LE_FX_CHAN_OUT_STEREO || c->gl != 1.0f ||
        c->gr != 1.0f || c->level != 1.0f || c->rack != 0) {
      any = 1;
    }
  }
  fx->chan_any = any;
}

/* Puts arm-time slot [s] of [type] in the state the live owner's slot was in
 * when the type landed: the reset the ring handler ran (a raw calloc zero is
 * not that state; the octaver would ramp its shift up from two octaves down
 * and sit at hop phase 0), its buffers, and for an octaver its smoothers
 * already settled at [params], since a slot carrying it at arm is not
 * ramping. Returns 0 on an allocation failure. */
static int le_pr_arm_slot(le_fx_state* fx, int s, int32_t type,
                          const float* params, int32_t sample_rate) {
  const int ok = le_pr_reset_slot(fx, s, type, sample_rate);
  if (type == LE_FX_PUMPER) le_fx_pumper_seed_settled(fx, s, params, sample_rate);
  if (le_fx_type_hops(type)) {
    le_fx_octaver_seed_settled(fx, s, params);
  }
  return ok;
}

/* The index of [value]'s wire name in [names], or 0 (the default) when it is
 * absent or unknown — the Dart FxChannels wire names, in enum order. */
static int32_t le_pr_wire_index(const le_json_value* value,
                                const char* const* names, int count) {
  char name[16];
  if (!le_json_string(value, name, sizeof(name))) return 0;
  for (int i = 0; i < count; ++i) {
    if (strcmp(name, names[i]) == 0) return i;
  }
  return 0;
}

/* Seeds [fx]'s channel cache from a manifest chain's arm-time [effects]: each
 * entry's `channels` (input, output, placement, level) and the rack edges its
 * `rack` ids imply, exactly what the live owner's recipe published
 * (le_fx_recipe.rack: a run of entries sharing one rack id is one rack). So a
 * stem or master render applies per-entry channel handling and the rack rule
 * the way the live chain did. Slots past [count] keep the defaults, so an
 * entry a logged count change adds later renders as an untouched one. */
static void le_pr_seed_channels(le_fx_state* fx, const le_json_value* effects,
                                int count) {
  static const char* const kIn[] = {"stereo", "left", "right", "monoSum"};
  static const char* const kOut[] = {"stereo", "mono"};
  static const char* const kPath[] = {"none", "dub", "amb"};
  static const int32_t kPathBits[] = {0, LE_FX_RACK_DUB_PATH,
                                      LE_FX_RACK_AMB_PATH};
  char ids[LE_FX_MAX][128];
  int racked[LE_FX_MAX] = {0};
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  int32_t any = 0;
  for (int s = 0; s < LE_FX_MAX; ++s) {
    le_fx_chan* c = &fx->chan[s];
    *c = (le_fx_chan){LE_FX_CHAN_IN_STEREO, LE_FX_CHAN_OUT_STEREO, 1.0f, 1.0f,
                      1.0f, 0};
    if (s >= count) continue;
    const le_json_value* entry = le_json_at(effects, s);
    const le_json_value* ch = le_json_get(entry, "channels");
    c->in_mode = le_pr_wire_index(le_json_get(ch, "input"), kIn, 4);
    c->out_mode = le_pr_wire_index(le_json_get(ch, "output"), kOut, 2);
    float placement = (float)le_json_number(le_json_get(ch, "placement"), 0);
    /* NaN reads as centre, the setters' rule. */
    if (!(placement >= -1.0f)) placement = placement < -1.0f ? -1.0f : 0.0f;
    if (placement > 1.0f) placement = 1.0f;
    le_pan_gains(placement, &c->gl, &c->gr);
    float level = (float)le_json_number(le_json_get(ch, "level"), 1);
    if (!(level >= 0.0f)) level = 0.0f;
    if (level > LE_FX_LEVEL_MAX) level = LE_FX_LEVEL_MAX;
    c->level = level;
    racked[s] = le_json_string(le_json_get(le_json_get(entry, "rack"), "id"),
                               ids[s], sizeof(ids[s]));
    /* A path counts inside a rack only, as the live recipe sets it. */
    if (racked[s]) {
      c->rack = kPathBits[le_pr_wire_index(le_json_get(entry, "rackPath"),
                                           kPath, 3)];
    }
    /* The live snapshot's rule: a rack edge sets it too. */
    if (c->in_mode != LE_FX_CHAN_IN_STEREO ||
        c->out_mode != LE_FX_CHAN_OUT_STEREO || c->gl != 1.0f ||
        c->gr != 1.0f || c->level != 1.0f || racked[s]) {
      any = 1;
    }
  }
  for (int s = 0; s < count; ++s) {
    if (!racked[s]) continue;
    if (s == 0 || !racked[s - 1] || strcmp(ids[s - 1], ids[s]) != 0) {
      fx->chan[s].rack |= LE_FX_RACK_FIRST;
    }
    if (s == count - 1 || !racked[s + 1] || strcmp(ids[s + 1], ids[s]) != 0) {
      fx->chan[s].rack |= LE_FX_RACK_LAST;
    }
  }
  fx->chan_any = any;
}


/* This render's heap le_fx_state teardown is the shared offline-state one
 * (le_fx_state_free_buffers, engine_fx.c) — a future heap-owning effect adds
 * its free there once and this renderer inherits it. */

/* The wet pass (le_pr_wet_open, le_pr_wet_render) renders one lane's wet
 * stem a block at a time from its dry content (the dry pass's output for
 * the same frames, not recomputed) at unity gain; it replays the SAME
 * per-frame mix order the live engine's mix_tracks_frame uses for each
 * lane: the lane's volume scales the sample, THEN the logged
 * FX chain processes it, THEN the mute and solo gains scale what the chain
 * sends, fading as the callback fades them (#1400; a muted lane feeds its
 * chain nothing and sends nothing, its tail included) — the chain runs
 * (continuously, every frame,
 * so delay/reverb tails and LFO phase stay continuous exactly as they do
 * live — only whether the result is later summed into the master differs
 * live, and this render has no separate "audible" gate beyond content
 * presence, see the doc note below). A mono source is fed into both L/R
 * (fx_apply_chain always runs stereo per-channel state), and the stem is the
 * mono fold-down of the pair, 0.5 * (L + R): the chain's channel handling
 * (a rack's balance or pan, an entry's output choice) makes the two sides
 * differ, and a single side would read a hard-right balance as silence. The
 * fold-down is the same one this render uses for a pair routed to a single
 * output, and it is exactly L wherever the two sides are equal.
 *
 * Scope note: this reconstructs the lane's volume/mute/pan/route and its FX
 * chain from events.log (LE_CMD_SET_LANE_FX/_FX_COUNT, LE_PLOG_LANE_FX_ENTRY,
 * LE_PLOG_SET_LANE_FX_PARAM, LE_CMD_SET_LANE_VOLUME/_MUTE/_PAN/_OUTPUT for
 * the lane, the track-addressed LE_CMD_SET_MUTE and LE_CMD_SET_OUTPUT_MASK,
 * which map to lane 0, and the track gain LE_CMD_SET_VOLUME, which scales
 * every lane — engine_process.c). The Track stage chain (le_fx_bus) the
 * lanes sum into is not in a lane's stem: the track's heard stem has it
 * (le_pr_track_stage_render). The
 * track's transport arrives through `dry`, which replays every logged Stop
 * and Play (322/323, the snapshot source's included, #1170) with their play
 * and tail fades: content presence is this render's only audibility gate
 * beyond mute, solo and Cut (which silences at once, live and here). Monitor
 * inputs, plugin slots and pre-arm FX tails stay out of its parity protocol
 * by construction. */
/* The render's chains' musical time (le_fx_tempo, #887 part 10): what the
 * live engine runs before its first anchor, 120 BPM in 4/4 from beat 0 at
 * capture frame 0, until the log's first LE_PLOG_FX_TEMPO (version 14). */
static void le_pr_tempo_init(le_fx_tempo* t, const le_pr_manifest* m) {
  const int32_t sr = m->sample_rate > 0 ? m->sample_rate : 48000;
  t->anchor_clock = m->perf_arm_fx_clock;
  t->anchor_beat = 0.0;
  t->qpf = (float)((double)120.0f / 60.0 / (double)sr * 4.0 / 4.0);
  t->num = 4;
  t->den = 4;
  t->chords = 0;
  t->chords_asked = NULL;
}

/* Moves [t] to a logged anchor at the frame whose FX clock is [clock]. */
static void le_pr_tempo_apply(le_fx_tempo* t, const le_log_command* cmd,
                              uint32_t clock);

/* [t] at capture frame 0: the anchors logged there (the arm's), so an
 * arm-time Pumper is seeded at the beat the live one was on. */
static void le_pr_tempo_at_zero(le_fx_tempo* t, const le_pr_manifest* m,
                                const le_pr_log_entry* log, int log_count) {
  for (int i = 0; i < log_count && log[i].frame == 0; ++i) {
    if (log[i].cmd.code == LE_PLOG_FX_TEMPO) {
      le_pr_tempo_apply(t, &log[i].cmd, m->perf_arm_fx_clock);
    } else if (log[i].cmd.code == LE_PLOG_FX_CHORDS) {
      t->chords = (uint32_t)log[i].cmd.arg_i;
    }
  }
}

/* The live chain's settle on leaving the heard image (le_heard_lane_wet):
 * every slot force-bypassed and its rack reset, so it comes back through its
 * re-enable ramp. */
static void le_pr_settle_chain(le_fx_state* fx, int32_t count) {
  for (int32_t s = 0; s < count && s < LE_FX_MAX; ++s) {
    le_fx_enable_force_bypass(fx, s);
    le_fx_rack_reset(fx, s);
  }
}

/* Moves [t] to a logged anchor at the frame whose FX clock is [clock]. */
static void le_pr_tempo_apply(le_fx_tempo* t, const le_log_command* cmd,
                              uint32_t clock) {
  const uint64_t bits = (uint64_t)cmd->fx_tempo_log.beat_lo |
                        ((uint64_t)cmd->fx_tempo_log.beat_hi << 32);
  double beat;
  memcpy(&beat, &bits, sizeof(beat));
  t->anchor_clock = clock;
  t->anchor_beat = beat;
  t->qpf = cmd->fx_tempo_log.qpf;
  t->num = cmd->fx_tempo_log.num;
  t->den = cmd->fx_tempo_log.den;
}

/* The state a chain runs on from capture frame 0: [chain] as the arm held
 * it, its entries' [effects] (their channel handling and racks), the hop
 * seed and number of the live owner it stands for, and its musical time in
 * [tempo]. NULL when it could not be allocated, or a slot's buffers. */
static le_fx_state* le_pr_chain_open(const le_pr_manifest* m,
                                     const le_pr_log_entry* log, int log_count,
                                     const le_pr_fx_chain* chain,
                                     const le_json_value* effects,
                                     le_fx_tempo* tempo, int32_t hop_seed,
                                     uint32_t owner_id) {
  le_fx_state* fx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
  if (fx == NULL) return NULL;
  /* Set BEFORE any octaver's hop counter is seeded from it. */
  fx->hop_seed = hop_seed;
  fx->owner_id = owner_id;
  /* The owner's FX clock at capture frame 0 (#941), so arm-time resets
   * anchor octaver hops where the live chain did. */
  fx->clock = m->perf_arm_fx_clock;
  fx->clocked = 1;
  le_pr_tempo_init(tempo, m);
  fx->tempo = tempo;
  le_pr_tempo_at_zero(tempo, m, log, log_count);
  /* Seed the enable-crossfade runtime SETTLED at each slot's effective arm
   * bit, as the wet cache does (le_fx_frozen_state_init): a calloc'd zero
   * state would fade the whole chain in over the ramp window at frame 0, and
   * an enabled seed on a slot the arm marks disabled would fade an effect out
   * that was never heard. */
  for (int s = 0; s < LE_FX_MAX; ++s) {
    le_fx_enable_seed_at(fx, s, chain->chain_enabled && chain->enabled[s]);
  }
  /* Each entry's channel handling and the rack edges, as the live owner had
   * them at arm: a rack's level reaches the stem. */
  le_pr_seed_channels(fx, effects, chain->count);
  int ok = 1;
  for (int s = 0; s < chain->count; ++s) {
    if (chain->type[s] == LE_FX_NONE) continue;
    ok &= le_pr_arm_slot(fx, s, chain->type[s], chain->params[s],
                         m->sample_rate);
    /* An effect engaged at arm had been running when the performer heard
     * it: it starts in its steady state (le_fx_state::steady). One engaged
     * during the capture replays its logged reset and starts from power-on,
     * as it did live. */
    if (chain->chain_enabled && chain->enabled[s]) {
      fx->steady |= (uint64_t)1 << s;
    }
  }
  if (ok) return fx;
  le_fx_state_free_buffers(fx);
  free(fx);
  return NULL;
}

/* Applies a logged change of the chain [channel]'s lane [lane] runs, or of
 * the track's own (LE_PLOG_LANE_TRACK), to [chain] and its state [fx]; an
 * entry of anything else changes nothing. Returns 0 when a slot's buffers
 * could not be allocated. */
static int le_pr_chain_event(le_fx_state* fx, le_pr_fx_chain* chain,
                             const le_pr_log_entry* entry, int32_t channel,
                             int32_t lane, int32_t sample_rate) {
  const le_log_command* cmd = &entry->cmd;
  int ok = 1;
  switch (cmd->code) {
    case LE_CMD_SET_LANE_FX:
      if (cmd->fx.channel == channel && cmd->fx.lane == lane &&
          cmd->fx.index >= 0 && cmd->fx.index < LE_FX_MAX) {
        /* Mirrors le_engine_set_lane_fx's control-side behavior
         * (engine_commands.c: le_fx_prepare_entry), not just the
         * audio-thread ring handler: a REAL type change silently reseeds
         * that slot's default params via a direct atomic write, with NO
         * corresponding events.log entry (defaults are seeded before the
         * LE_CMD_SET_LANE_FX ring command is even posted, and only the
         * type change itself is logged) — replaying just the type swap
         * without also reseeding defaults here would leave this render
         * holding stale params the live engine never actually used past
         * this instant. Guarded on an ACTUAL change, matching
         * le_fx_prepare_entry's own `!= type` check (a reorder back to
         * the same type must not wipe a listener's tweaks). */
        if (chain->type[cmd->fx.index] != cmd->fx.type) {
          le_fx_defaults(cmd->fx.type, chain->params[cmd->fx.index]);
          /* D-ENSEED mirror: an ACTUAL type change also re-seeds the
           * slot's enabled flag to 1 on the control side (silently, like
           * the defaults — no events.log entry of its own). */
          chain->enabled[cmd->fx.index] = 1;
        }
        chain->type[cmd->fx.index] = cmd->fx.type;
        ok = le_pr_reset_slot(fx, cmd->fx.index, cmd->fx.type, sample_rate);
      }
      break;
    case LE_CMD_SET_LANE_FX_COUNT:
      if (cmd->fxcount.channel == channel && cmd->fxcount.lane == lane) {
        int32_t count = cmd->fxcount.count;
        if (count < 0) count = 0;
        if (count > LE_FX_MAX) count = LE_FX_MAX;
        /* D-ENSEED mirror (le_fx_seed_entering_slots): a slot entering
         * the active window re-seeds enabled=1, silently, like the
         * defaults above. */
        for (int32_t s = chain->count; s < count; ++s) {
          chain->enabled[s] = 1;
        }
        chain->count = count;
        const int32_t pre = cmd->fxcount.pre_count;
        chain->pre = pre < 0 ? 0 : pre > count ? count : pre;
        le_pr_chan_any(fx, count);
      }
      break;
    case LE_PLOG_LANE_FX_ENTRY:
      if (cmd->fx_entry_log.channel == channel &&
          cmd->fx_entry_log.lane == (uint8_t)lane) {
        ok = le_pr_apply_entry(fx, chain, cmd, sample_rate);
        chain->recipe_end = entry->frame + 1;
        le_pr_chan_any(fx, chain->count);
      }
      break;
    case LE_PLOG_SET_LANE_FX_PARAM:
      if (cmd->fx.channel == channel && cmd->fx.lane == lane) {
        const int32_t index = LE_PLOG_FX_PARAM_INDEX(cmd->fx.index);
        const int32_t param = LE_PLOG_FX_PARAM_PARAM(cmd->fx.index);
        if (index >= 0 && index < LE_FX_MAX && param >= 0 &&
            param < LE_FX_PARAMS) {
          chain->params[index][param] =
              le_pr_bits_to_f32((uint32_t)cmd->fx.type);
        }
      }
      break;
    case LE_PLOG_SET_LANE_FX_ENABLED:
      if (cmd->fx.channel == channel && cmd->fx.lane == lane &&
          cmd->fx.index >= 0 && cmd->fx.index < LE_FX_MAX &&
          entry->frame >= chain->recipe_end) {
        chain->enabled[cmd->fx.index] = cmd->fx.type != 0;
      }
      break;
    case LE_PLOG_SET_LANE_FX_CHAIN_ENABLED:
      if (cmd->lanef.channel == channel && cmd->lanef.lane == lane &&
          entry->frame >= chain->recipe_end) {
        chain->chain_enabled = cmd->lanef.value != 0.0f;
      }
      break;
    default:
      break;
  }
  return ok;
}

/* Each slot's EFFECTIVE enable bit (D-EFFBITS), exactly as the live snapshots
 * compute them, and their gap rule (snapshot_lane_fx): a slot that is not
 * processed ([runs] 0: none is) settles at bypass while its bit is 0, so a
 * later re-entry goes through the clean settled-edge reset as it does live.
 * They cannot change between log entries. */
static void le_pr_chain_effective(le_fx_state* fx, const le_pr_fx_chain* chain,
                                  int runs, int32_t* effective) {
  for (int s = 0; s < LE_FX_MAX; ++s) {
    effective[s] = chain->chain_enabled && chain->enabled[s];
    if ((!runs || s >= chain->count || chain->type[s] == LE_FX_NONE) &&
        !effective[s]) {
      le_fx_enable_force_bypass(fx, s);
    }
  }
}

/* A channel's wet pass between blocks (le_pr_wet_open, le_pr_wet_render):
 * its chain and the live state the replay moves, read from the arm
 * snapshot and then the log. */
typedef struct le_pr_wet_run {
  int32_t lane; /* the lane of the channel this run renders (#1824) */
  le_pr_fx_chain chain;
  le_fade fade;
  float track_gain;
  float volume;
  int muted;
  float pan;
  uint32_t route;
  uint32_t output_enabled;
  int cut_silenced;
  /* Solo (slice 3) is an audibility gate across EVERY track: while any is
   * soloed only soloed tracks route. Seeded from the arm manifest (a track
   * absent there reads 0) and moved by the logged LE_CMD_SET_TRACK_SOLO of
   * every channel, not only this one. */
  int solo[LE_MAX_TRACKS];
  le_fx_state* fx;
  le_fx_tempo tempo; /* fx->tempo points here */
  /* A slot whose buffers could not be allocated, at arm or at a logged type
   * change: the stem fails (see le_pr_wet_open). */
  int prepare_failed;
  int32_t effective[LE_FX_MAX]; /* le_pr_chain_effective */
  /* The callback's audibility fades (#1400), stepped the way
   * mix_tracks_frame steps them: the lane's mute gain and the track's solo
   * gain scale what the chain sends (tail included), and Cut's stop fades
   * the feed out as the callback's play gain does. Each starts at its gate:
   * at capture frame 0 the track sounds as the arm found it. */
  float gate_step;
  float mute_gain;
  float solo_gain;
  float cut_gain;
  int run_index;
  int gates_fade;
  int log_index;
  /* The heard image (#1713), as le_heard_lane_wet plays it: where a heard
   * image sounds ([heard]) and the lane's source is HEARD (the logged 333,
   * HEARD until one says otherwise), the image plays at level and the chain
   * idles; a source switch crossfades over 10 ms, the clean side through the
   * chain, and leaving the image settles the chain to bypass. */
  int heard_src;
  int was_image;
  float heard_mix;
  float heard_step;
} le_pr_wet_run;

static void le_pr_wet_close(le_pr_wet_run* w) {
  if (w == NULL) return;
  le_fx_state_free_buffers(w->fx);
  free(w->fx);
  free(w);
}

/* Sets up channel `channel`'s wet pass at capture frame 0, or NULL when it
 * cannot run: its state could not be allocated, or a slot's buffers at arm
 * (a prepare failure, OOM on a delay ring / octaver's phase-vocoder heap,
 * is NOT let through as a silent dry-passthrough degradation: fx_delay/
 * fx_octaver already handle a NULL buffer gracefully at the DSP level,
 * matching the live engine's own OOM posture, but this render treats it as
 * a genuine per-stem failure, the same "partial success, not silent drift"
 * posture load_failed already gives pcmRef/layer read failures, rather than
 * quietly rendering a track's FX chain as if a slot were bypassed). */
static le_pr_wet_run* le_pr_wet_open(const le_pr_manifest* m,
                                     const le_pr_log_entry* log, int log_count,
                                     int32_t channel, int32_t lane) {
  le_pr_wet_run* w = (le_pr_wet_run*)calloc(1, sizeof(le_pr_wet_run));
  if (w == NULL) return NULL;
  w->lane = lane;
  const le_json_value* arm_track = le_pr_find_track(m->arm_tracks, channel);
  const le_json_value* arm_lane =
      le_pr_find_lane(m->arm_tracks, channel, lane);

  const le_json_value* const pedals =
      m->spec != NULL ? le_pr_spec_lane(m, lane) : arm_lane;

  le_pr_fx_chain* const chain = &w->chain;
  le_pr_fx_chain_init_from_lane(chain, pedals);
  w->fade = (le_fade){1, 1, 0};
  w->track_gain = (float)le_json_number(
      arm_track != NULL ? le_json_get(arm_track, "volume") : NULL, 1.0);
  w->volume = (float)le_json_number(le_json_get(arm_lane, "volume"), 1.0);
  /* A track's own mute is lane 0's (LE_CMD_SET_MUTE). */
  w->muted = le_json_bool(
      le_json_get(arm_lane, "muted"),
      lane == 0 ? le_json_bool(le_json_get(arm_track, "muted"), 0) : 0);
  w->pan = m->spec_centred
               ? 0.0f
               : (float)le_json_number(le_json_get(arm_lane, "pan"), 0);
  /* A lane the arm did not list starts as le_lane_reset leaves it: routed
   * to the first pair. (The snapshot writes every listed lane's mask; a
   * listed lane without one reads output 0, as it always has.) */
  w->route = (uint32_t)le_json_number(le_json_get(arm_lane, "outputMask"),
                                      arm_lane != NULL ? 1 : 3);
  w->output_enabled = m->output_enabled_mask;
  w->cut_silenced = 0;
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    const le_json_value* track = le_pr_find_track(m->arm_tracks, t);
    w->solo[t] = le_json_bool(track != NULL ? le_json_get(track, "solo") : NULL,
                              0);
  }

  /* The live lane's hop-stagger seed (#915; this render reconstructs lane
   * [lane] of track [channel]). EXACT for an octaver that lands during the
   * capture through a logged command (LE_CMD_SET_LANE_FX): the replay runs
   * le_fx_entry_reset at the logged frame the audio thread ran it, so both
   * chains start the counter from this lane's phase at the same instant. An
   * entry a recipe published (LE_PLOG_LANE_FX_ENTRY) does the same.
   * An octaver already in the chain at arm keeps the live hop schedule (its
   * heavy ticks follow the clock); its signal history is approximated, like
   * every arm-time slot here (an empty delay ring, a cold reverb). */
  w->fx = le_pr_chain_open(m, log, log_count, chain,
                           le_json_get(pedals, "effects"), &w->tempo,
                           le_fx_lane_hop_seed(channel, lane),
                           le_fx_lane_owner_id(channel, lane));
  if (w->fx == NULL) {
    le_pr_wet_close(w);
    return NULL;
  }
  le_pr_chain_effective(w->fx, chain, 1, w->effective);
  w->gate_step = le_gate_step_size(m->sample_rate);
  w->mute_gain = 1.0f;
  w->solo_gain = 1.0f;
  w->cut_gain = 1.0f;
  w->run_index = -1;
  w->gates_fade = 0;
  w->log_index = 0;
  w->heard_src = LE_PLOG_HEARD_IMAGE;
  w->was_image = 0;
  w->heard_mix = 0.0f;
  w->heard_step =
      1.0f / (float)(m->sample_rate / 100 > 0 ? m->sample_rate / 100 : 1);
  return w;
}

/* A block of what a track's lanes send its own chain, the Track stage: their
 * stereo sum at their pans and mute gains, before the track's gain; the
 * loudest mute gain among them; and the track's gain and solo gain, which
 * every lane of it replays alike. */
typedef struct le_pr_track_feed {
  float* sum; /* stereo */
  float* gate;
  float* gain;
  float* solo;
  uint8_t* stopped; /* where the track stops sounding (le_pr_track_render) */
} le_pr_track_feed;

/* Ends the tails of [chain]'s first [slots] slots, as the callback does
 * (le_fx_state_clear_tails_range): an empty slot is left alone. A Stop ends
 * those of the Pre run, a Cut all of them. */
static void le_pr_cut_tails(le_fx_state* fx, const le_pr_fx_chain* chain,
                            int slots, int32_t sample_rate) {
  for (int s = 0; s < slots; ++s) {
    if (chain->type[s] == LE_FX_NONE) continue;
    le_fx_entry_reset(fx, s, chain->type[s]);
    le_fx_entry_clear_rings(fx, s, sample_rate, chain->type[s]);
  }
}

/* Renders capture frames [f0, f0 + n) of lane w->lane of channel
 * `channel`: its wet stem into
 * wet_out[0..n) and its routed stereo contribution to the capture bus into
 * routed_out[0..2n), going on from where the previous call stopped (calls
 * cover the capture in order). `dry` is that channel's dry content for the
 * same frames (le_pr_track_render's output — same content, not recomputed)
 * at unity gain; [heard_l], [heard_r] and [heard] its heard image's sides
 * and where one sounds, or NULL; [active] whether the lane is among the
 * track's active lanes at each frame (le_pr_lane_activity), or NULL for
 * always; [stopped] where the track stops sounding; [feed] what the track's own chain is fed, to add this lane to, or
 * NULL. A slot that cannot be prepared at a logged type change sets
 * w->prepare_failed, which fails the stem. */
static void le_pr_wet_render(le_pr_wet_run* w, const le_pr_manifest* m,
                             const le_pr_log_entry* log, int log_count,
                             int32_t channel, uint64_t f0, int32_t n,
                             const float* dry, const float* heard_l,
                             const float* heard_r, const uint8_t* heard,
                             const le_pr_gate_runs* runs,
                             const uint8_t* active, const uint8_t* stopped,
                             float* wet_out,
                             float* routed_out, le_pr_track_feed* feed) {
  const int32_t lane = w->lane;
  le_pr_fx_chain* const chain = &w->chain;
  le_fx_state* const fx = w->fx;
  int32_t* const effective = w->effective;
  int* const solo = w->solo;
  const float gate_step = w->gate_step;
  const float heard_step = w->heard_step;
  memset(routed_out, 0, (size_t)n * 2 * sizeof(float));
  for (uint64_t f = f0; f < f0 + (uint64_t)n; ++f) {
    const uint64_t i = f - f0; /* the frame's place in this block */
    /* The live frame this one stands for, before any logged reset below. */
    fx->clock = m->perf_arm_fx_clock + (uint32_t)f;
    /* Apply every logged mutation for this lane at or before
     * this frame, in log order (already frame-sorted by le_pr_load_log),
     * before rendering it — mirrors mix_tracks_frame's per-frame (not
     * per-block) re-read of lane volume/mute/FX state. */
    while (w->log_index < log_count && log[w->log_index].frame <= f) {
      const le_log_command* cmd = &log[w->log_index].cmd;
      if (!le_pr_chain_event(fx, chain, &log[w->log_index], channel, lane,
                             m->sample_rate)) {
        w->prepare_failed = 1;
      }
      switch (cmd->code) {
        case LE_CMD_SET_LANE_PAN:
          if (!m->spec_centred && cmd->lanef.channel == channel &&
              cmd->lanef.lane == lane) {
            w->pan = cmd->lanef.value;
          }
          break;
        case LE_CMD_SET_OUTPUT_MASK: /* lane 0's */
          if (lane == 0 && cmd->trackmask.channel == channel)
            w->route = cmd->trackmask.mask;
          break;
        case LE_CMD_SET_LANE_OUTPUT:
          if (cmd->lanei.channel == channel && cmd->lanei.lane == lane) w->route = (uint32_t)cmd->lanei.value;
          break;
        case LE_CMD_SET_OUTPUT_ENABLED:
          if (cmd->arg_i >= 0 && cmd->arg_i < 32) {
            if (cmd->arg_f != 0) w->output_enabled |= 1u << cmd->arg_i;
            else w->output_enabled &= ~(1u << cmd->arg_i);
          }
          break;
        case LE_CMD_PLAY:
          if (cmd->arg_i == channel) w->cut_silenced = 0;
          break;
        case LE_PLOG_RECORD_START:
          if (cmd->arg_i == channel) w->cut_silenced = 0;
          break;
        case LE_CMD_CUT_SOUND:
          w->cut_silenced = 1;
          w->cut_gain = 0.0f; /* at once, as the callback cuts (#1400) */
          le_pr_cut_tails(fx, chain, LE_FX_MAX, m->sample_rate);
          break;
        case LE_PLOG_TRACK_TAILS_CUT:
          if (cmd->arg_i == channel) {
            le_pr_cut_tails(fx, chain, LE_FX_MAX, m->sample_rate);
          }
          break;
        case LE_CMD_SET_LANE_VOLUME:
          if (cmd->lanef.channel == channel && cmd->lanef.lane == lane) {
            w->volume = cmd->lanef.value;
          }
          break;
        case LE_PLOG_FADE:
          if (cmd->fade_log.channel == channel)
            w->fade = (le_fade){cmd->fade_log.amount, cmd->fade_log.target, cmd->fade_log.seconds};
          break;
        case LE_CMD_SET_VOLUME:
          if (cmd->arg_i == channel) w->track_gain = cmd->arg_f;
          break;
        case LE_CMD_SET_LANE_MUTE:
          if (cmd->lanef.channel == channel && cmd->lanef.lane == lane) {
            w->muted = cmd->lanef.value != 0.0f;
          }
          break;
        case LE_CMD_SET_MUTE: /* lane 0's */
          if (lane == 0 && cmd->arg_i == channel) w->muted = cmd->arg_f != 0.0f;
          break;
        case LE_CMD_SET_TRACK_SOLO:
          if (cmd->arg_i >= 0 && cmd->arg_i < LE_MAX_TRACKS) {
            solo[cmd->arg_i] = cmd->arg_f != 0.0f;
          }
          break;
        case LE_PLOG_FX_TEMPO:
          le_pr_tempo_apply(&w->tempo, cmd, fx->clock);
          break;
        case LE_PLOG_FX_CHORDS:
          w->tempo.chords = (uint32_t)cmd->arg_i;
          break;
        case LE_PLOG_HEARD_SOURCE:
          if (cmd->lanei.channel == channel && cmd->lanei.lane == lane) {
            w->heard_src = cmd->lanei.value;
          }
          break;
        default:
          break;
      }
      w->log_index++;
      le_pr_chain_effective(fx, chain, 1, effective);
    }

    if (stopped[i]) {
      le_pr_cut_tails(fx, chain, chain->pre, m->sample_rate);
      if (feed != NULL) feed->stopped[i] = 1;
    }

    int any_solo = 0;
    for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) any_solo |= solo[t];
    while (runs != NULL && w->run_index + 1 < runs->count &&
           runs->frame[w->run_index + 1] <= f) {
      w->gates_fade = runs->on[++w->run_index];
    }
    const int gates_fade = w->gates_fade;
    const float mute_target = w->muted && !m->spec_unmuted ? 0.0f : 1.0f;
    const float solo_target =
        !any_solo || solo[channel] || m->spec_unmuted ? 1.0f : 0.0f;
    const float cut_target = w->cut_silenced ? 0.0f : 1.0f;
    const int lane_on = active == NULL || active[i];
    if (f == 0 || !gates_fade) {
      if (lane_on) w->mute_gain = mute_target;
      w->solo_gain = solo_target;
      if (!gates_fade) w->cut_gain = cut_target;
    } else {
      if (lane_on) {
        w->mute_gain = le_gate_step(w->mute_gain, mute_target, gate_step);
      }
      w->solo_gain = le_gate_step(w->solo_gain, solo_target, gate_step);
    }
    if (gates_fade) w->cut_gain = le_gate_step(w->cut_gain, cut_target, gate_step);
    const float track_gain =
        w->track_gain * le_fade_tick(&w->fade, m->sample_rate);
    if (feed != NULL) {
      feed->gain[i] = track_gain;
      feed->solo[i] = w->solo_gain;
    }
    if (!lane_on) {
      /* A lane past the track's lane count is not mixed (#1824): no chain
       * runs and nothing routes, and its mute gain holds, as the
       * callback's lane loop leaves it. The track's gains go on. */
      w->was_image = 0;
      wet_out[i] = 0.0f;
      continue;
    }
    const float cut_gain = w->cut_gain;
    const float volume = w->volume;
    const float gate = w->mute_gain * w->solo_gain;
    const int fed = cut_gain > 0.0f && gate > 0.0f;
    const float in = fed ? dry[i] * cut_gain * volume : 0.0f;
    float l = in;
    float r = in;
    /* An image to play: the material holds one and the lane's renders can
     * play it at the track's pitch. */
    const int image = heard != NULL && heard[i];
    /* UNAVAILABLE fades to the clean take as CLEAN does: the callback fades
     * a lane whose render cannot play its image yet. */
    const int to_image = w->heard_src == LE_PLOG_HEARD_IMAGE;
    if (f == 0 || (image && heard[i] == 2 && !w->was_image)) {
      /* At capture frame 0 the lane plays as the arm found it, settled (a
       * crossfade still running at the arm is not in the log); a fresh take
       * starts on its image as the callback's does. */
      w->heard_mix = image && to_image ? 1.0f : 0.0f;
    }
    w->was_image = image;
    /* The image is the take's Pre run (#1741): the Post entries play over
     * it, so only the Pre run idles and settles. */
    const int32_t post_from =
        chain->pre < chain->count ? chain->pre : chain->count;
    if (!image) {
      if (w->heard_mix > 0.0f) le_pr_settle_chain(fx, post_from);
      w->heard_mix = 0.0f;
    } else {
      if (!to_image && w->heard_mix >= 1.0f) le_pr_settle_chain(fx, post_from);
      if (!fed) {
        /* Nothing of the lane is heard: it goes to its target at once, as
         * the callback's does (le_heard_lane_wet, #1914). */
        w->heard_mix = to_image ? 1.0f : 0.0f;
      } else {
        w->heard_mix += to_image ? heard_step : -heard_step;
        w->heard_mix = w->heard_mix > 1.0f ? 1.0f : w->heard_mix < 0.0f ? 0.0f : w->heard_mix;
      }
    }
    const float heard_mix = w->heard_mix;
    if (heard_mix < 1.0f) {
      fx_apply_chain(fx, m->sample_rate, m->sample_rate, &l, &r,
                     heard_mix > 0.0f ? post_from : chain->count, chain->type,
                     chain->params, effective);
    }
    if (heard_mix > 0.0f) {
      /* Fading out because the render cannot play the image: the
       * callback's image side reads the clean render meanwhile. */
      const int unpitched = w->heard_src == LE_PLOG_HEARD_UNAVAILABLE;
      const float hl =
          fed ? (unpitched ? dry[i] : heard_l[i]) * cut_gain * volume : 0.0f;
      const float hr =
          fed ? (unpitched ? dry[i] : heard_r[i]) * cut_gain * volume : 0.0f;
      l = heard_mix * hl + (1.0f - heard_mix) * l;
      r = heard_mix * hr + (1.0f - heard_mix) * r;
      fx_apply_chain_from(fx, m->sample_rate, m->sample_rate, &l, &r,
                          post_from, chain->count, chain->type, chain->params,
                          effective, heard_mix < 1.0f);
    }
    const float pan = w->pan;
    const float far = fabsf(pan) >= 1 ? 0 : cosf(fabsf(pan) * 1.57079632679f);
    /* A lane that is not heard sends nothing on, its tail included. */
    if (feed != NULL && gate > 0.0f) {
      feed->sum[2*i] += l * (pan > 0 ? far : 1) * w->mute_gain;
      feed->sum[2*i+1] += r * (pan < 0 ? far : 1) * w->mute_gain;
      if (w->mute_gain > feed->gate[i]) feed->gate[i] = w->mute_gain;
    }
    const float gain = track_gain * gate;
    l *= gain;
    r *= gain;
    wet_out[i] = 0.5f * (l + r);
    l *= pan > 0 ? far : 1;
    r *= pan < 0 ? far : 1;
    const uint32_t mask = w->route & w->output_enabled;
    int count = 0;
    for (int c = 0; c < LE_MAX_CHANNELS; ++c) if (mask & (1u << c)) count++;
    int index = 0;
    for (int c = 0; c < LE_MAX_CHANNELS; ++c) {
      if (!(mask & (1u << c))) continue;
      const float value = count == 1 ? 0.5f * (l + r) : index == 0 ? l : index == 1 ? r : 0.5f * (l + r);
      if (c / 2 == m->arm_capture_bus) routed_out[2*i + c%2] += value;
      index++;
    }
  }
}

/* A track's own chain, its Track stage, between blocks
 * (le_pr_track_stage_open, le_pr_track_stage_render). */
typedef struct le_pr_track_stage {
  le_pr_fx_chain chain;
  le_fx_state* fx;
  le_fx_tempo tempo; /* fx->tempo points here */
  int32_t effective[LE_FX_MAX];
  int runs; /* the chain holds something: the callback's trk_has_fx */
  int log_index;
  int prepare_failed;
} le_pr_track_stage;

static void le_pr_track_stage_close(le_pr_track_stage* t) {
  if (t == NULL) return;
  if (t->fx != NULL) le_fx_state_free_buffers(t->fx);
  free(t->fx);
  free(t);
}

/* [channel]'s entry in the arm snapshot's `trackChains`, or NULL; in a remake,
 * the track's own chain in the spec. */
static const le_json_value* le_pr_arm_track_chain(const le_pr_manifest* m,
                                                  int32_t channel) {
  if (m->spec != NULL) return le_json_get(m->spec, "track");
  for (int i = 0; i < le_json_length(m->arm_track_chains); ++i) {
    const le_json_value* entry = le_json_at(m->arm_track_chains, i);
    if ((int32_t)le_json_number(le_json_get(entry, "channel"), -1) == channel) {
      return entry;
    }
  }
  return NULL;
}

/* Whether [channel]'s Track stage ever held an effect: at the arm, or by
 * the log. */
static int le_pr_has_track_stage(const le_pr_manifest* m,
                                 const le_pr_log_entry* log, int log_count,
                                 int32_t channel) {
  if (le_json_length(le_json_get(le_pr_arm_track_chain(m, channel),
                                 "effects")) > 0) {
    return 1;
  }
  for (int i = 0; i < log_count; ++i) {
    const le_log_command* cmd = &log[i].cmd;
    if (cmd->code == LE_CMD_SET_LANE_FX && cmd->fx.channel == channel &&
        cmd->fx.lane == LE_PLOG_LANE_TRACK && cmd->fx.type != LE_FX_NONE) {
      return 1;
    }
    if (cmd->code == LE_PLOG_LANE_FX_ENTRY &&
        cmd->fx_entry_log.channel == channel &&
        cmd->fx_entry_log.lane == (uint8_t)LE_PLOG_LANE_TRACK &&
        cmd->fx_entry_log.type != LE_FX_NONE) {
      return 1;
    }
  }
  return 0;
}

/* Reads the chain's switches and whether it runs at all, by the callback's
 * rule (snapshot_bus_fx's bus_has_fx). */
static void le_pr_track_stage_settle(le_pr_track_stage* t) {
  t->runs = t->fx->chan_any != 0;
  for (int32_t s = 0; s < t->chain.count; ++s) {
    if (t->chain.type[s] != LE_FX_NONE) t->runs = 1;
  }
  le_pr_chain_effective(t->fx, &t->chain, t->runs, t->effective);
}

/* Sets up [channel]'s Track stage at capture frame 0, or NULL when it cannot
 * run. A log older than version 30 has none of its changes: the chain stays
 * as the arm held it. */
static le_pr_track_stage* le_pr_track_stage_open(const le_pr_manifest* m,
                                                 const le_pr_log_entry* log,
                                                 int log_count,
                                                 int32_t channel) {
  le_pr_track_stage* t =
      (le_pr_track_stage*)calloc(1, sizeof(le_pr_track_stage));
  if (t == NULL) return NULL;
  const le_json_value* arm = le_pr_arm_track_chain(m, channel);
  le_pr_fx_chain_init_from_lane(&t->chain, arm);
  t->fx = le_pr_chain_open(m, log, log_count, &t->chain,
                           le_json_get(arm, "effects"), &t->tempo,
                           le_fx_bus_hop_seed(channel),
                           le_fx_bus_owner_id(channel));
  if (t->fx == NULL) {
    le_pr_track_stage_close(t);
    return NULL;
  }
  le_pr_track_stage_settle(t);
  return t;
}

/* Renders capture frames [f0, f0 + n) of [channel] as it was heard into
 * out[0..2n), from what its lanes fed it, as mix_tracks_frame does: with an
 * empty chain the lanes' sum at the track's gain and solo; otherwise the
 * chain over the sum, the track's gain between its Pre run and the rest, and
 * then the lanes' loudest mute gain and the solo. */
static void le_pr_track_stage_render(le_pr_track_stage* t,
                                     const le_pr_manifest* m,
                                     const le_pr_log_entry* log, int log_count,
                                     int32_t channel, uint64_t f0, int32_t n,
                                     const le_pr_track_feed* feed,
                                     float* out) {
  le_fx_state* const fx = t->fx;
  for (int32_t i = 0; i < n; ++i) {
    const uint64_t f = f0 + (uint64_t)i;
    fx->clock = m->perf_arm_fx_clock + (uint32_t)f;
    int moved = 0;
    for (; t->log_index < log_count && log[t->log_index].frame <= f;
         ++t->log_index) {
      const le_log_command* cmd = &log[t->log_index].cmd;
      if (!le_pr_chain_event(fx, &t->chain, &log[t->log_index], channel,
                             LE_PLOG_LANE_TRACK, m->sample_rate)) {
        t->prepare_failed = 1;
      }
      switch (cmd->code) {
        case LE_CMD_CUT_SOUND:
          le_pr_cut_tails(fx, &t->chain, LE_FX_MAX, m->sample_rate);
          break;
        case LE_PLOG_TRACK_TAILS_CUT:
          if (cmd->arg_i == channel) {
            le_pr_cut_tails(fx, &t->chain, LE_FX_MAX, m->sample_rate);
          }
          break;
        case LE_PLOG_FX_TEMPO:
          le_pr_tempo_apply(&t->tempo, cmd, fx->clock);
          break;
        case LE_PLOG_FX_CHORDS:
          t->tempo.chords = (uint32_t)cmd->arg_i;
          break;
        default:
          break;
      }
      moved = 1;
    }
    if (moved) le_pr_track_stage_settle(t);
    if (feed->stopped[i]) {
      le_pr_cut_tails(fx, &t->chain, t->chain.pre, m->sample_rate);
    }
    float l = feed->sum[2 * i];
    float r = feed->sum[2 * i + 1];
    float gate = feed->solo[i];
    if (t->runs) {
      const int32_t pre =
          t->chain.pre < t->chain.count ? t->chain.pre : t->chain.count;
      fx_apply_chain_with_gain(fx, m->sample_rate, m->sample_rate, &l, &r,
                               t->chain.count, t->chain.type, t->chain.params,
                               t->effective, pre, feed->gain[i]);
      gate *= feed->gate[i];
    } else {
      gate *= feed->gain[i];
    }
    out[2 * i] = l * gate;
    out[2 * i + 1] = r * gate;
  }
}

/* The capture bus's output stages between blocks (le_pr_master_open,
 * le_pr_master_render): its chain and the level, mute and log position the
 * replay has reached. */
typedef struct le_pr_master_run {
  le_pr_fx_chain chain;
  le_fx_state* fx;
  le_fx_tempo tempo; /* fx->tempo points here */
  float level;
  int muted;
  int at;
  int ok; /* 0 once a slot could not be prepared or a count read wrong */
} le_pr_master_run;

static void le_pr_master_close(le_pr_master_run* run) {
  if (run == NULL) return;
  le_fx_state_free_buffers(run->fx);
  free(run->fx);
  free(run);
}

/* Sets up the replay of the capture bus's output chain over the sum of every
 * channel's wet contribution, then, under Follow output, that bus's level
 * and mute: the same stages output_bus_frame (engine_process.c) runs before
 * the capture tap. Neither tap includes the global master gain or the
 * master limiter (master_bus_frame runs after the buses), so neither is
 * replayed here; an export carries no limiter, live or offline. Uses its
 * own fresh `le_fx_state`, never the live engine's (this render has no
 * live-engine dependency, see the file header). NULL when the arm's chain
 * does not read (more than LE_FX_MAX entries) or the state cannot be
 * allocated: the master fails. */
static le_pr_master_run* le_pr_master_open(const le_pr_manifest* m,
                                           const le_pr_log_entry* log,
                                           int log_count) {
  le_pr_master_run* run =
      (le_pr_master_run*)calloc(1, sizeof(le_pr_master_run));
  if (run == NULL) return NULL;
  le_pr_fx_chain* const chain = &run->chain;
  le_pr_fx_chain_init_empty(chain);
  const le_json_value* effects = le_json_get(m->arm_output, "outputEffects");
  chain->count = le_json_length(effects);
  if (chain->count > LE_FX_MAX) {
    free(run);
    return NULL;
  }
  chain->chain_enabled = le_json_bool(le_json_get(m->arm_output, "outputChainEnabled"), 1);
  for (int i = 0; i < chain->count; ++i) {
    const le_json_value* entry = le_json_at(effects, i);
    chain->type[i] = (int32_t)le_json_number(le_json_get(entry, "type"), 0);
    chain->enabled[i] = le_json_bool(le_json_get(entry, "enabled"), 1);
    for (int p = 0; p < LE_FX_PARAMS; ++p)
      chain->params[i][p] = (float)le_json_number(le_json_at(le_json_get(entry, "params"), p), 0);
  }
  le_fx_state* fx = calloc(1, sizeof(*fx));
  if (!fx) {
    free(run);
    return NULL;
  }
  run->fx = fx;
  /* The captured output bus's hop-stagger seed (#915), and the reset each
   * arm-time slot got when its type landed (see le_pr_wet_open). */
  fx->hop_seed = le_fx_output_hop_seed(m->arm_capture_bus);
  fx->owner_id = le_fx_output_owner_id(m->arm_capture_bus);
  fx->clock = m->perf_arm_fx_clock; /* see le_pr_wet_open */
  fx->clocked = 1;
  le_pr_tempo_init(&run->tempo, m);
  fx->tempo = &run->tempo;
  le_pr_tempo_at_zero(&run->tempo, m, log, log_count);
  le_pr_seed_channels(fx, effects, chain->count); /* see le_pr_wet_open */
  run->ok = 1;
  for (int i = 0; i < LE_FX_MAX; ++i) {
    le_fx_enable_seed_at(fx, i, chain->chain_enabled && chain->enabled[i]);
    /* engaged at arm: its steady state (see le_pr_wet_open) */
    if (chain->chain_enabled && chain->enabled[i] &&
        chain->type[i] != LE_FX_NONE) {
      fx->steady |= (uint64_t)1 << i;
    }
    if (chain->type[i] == LE_FX_NONE) continue;
    if (!le_pr_arm_slot(fx, i, chain->type[i], chain->params[i],
                        m->sample_rate)) {
      run->ok = 0;
    }
  }
  run->level = m->arm_output_level;
  run->muted = m->arm_output_muted;
  run->at = 0;
  return run;
}

/* Runs the output stages over capture frames [f0, f0 + n) of `master` (in
 * place, stereo interleaved, master[0..2n)), going on from where the
 * previous call stopped (calls cover the capture in order). */
static void le_pr_master_render(le_pr_master_run* run, const le_pr_manifest* m,
                                const le_pr_log_entry* log, int log_count,
                                uint64_t f0, int32_t n, float* master) {
  le_pr_fx_chain* const chain = &run->chain;
  le_fx_state* const fx = run->fx;
  for (uint64_t f = f0; f < f0 + (uint64_t)n; ++f) {
    const uint64_t j = f - f0; /* the frame's place in this block */
    fx->clock = m->perf_arm_fx_clock + (uint32_t)f; /* the live frame */
    while (run->at < log_count && log[run->at].frame <= f) {
      const le_log_command* cmd = &log[run->at++].cmd;
      if (cmd->code == LE_PLOG_FX_TEMPO)
        le_pr_tempo_apply(&run->tempo, cmd, fx->clock);
      else if (cmd->code == LE_PLOG_FX_CHORDS)
        run->tempo.chords = (uint32_t)cmd->arg_i;
      else if (cmd->code == LE_CMD_SET_OUTPUT_LEVEL && cmd->lanef.channel == m->arm_capture_bus)
        run->level = cmd->lanef.value;
      else if (cmd->code == LE_CMD_SET_OUTPUT_MUTE && cmd->lanef.channel == m->arm_capture_bus)
        run->muted = cmd->lanef.value != 0;
      else if (cmd->code == LE_CMD_SET_OUTPUT_FX && cmd->fx.channel == m->arm_capture_bus && cmd->fx.index >= 0 && cmd->fx.index < LE_FX_MAX) {
        int i = cmd->fx.index;
        if (chain->type[i] != cmd->fx.type) {
          le_fx_defaults(cmd->fx.type, chain->params[i]);
          chain->enabled[i] = 1;
        }
        chain->type[i] = cmd->fx.type;
        /* lane 1: a recipe kept the entry there (same identity and type),
         * so its state goes on; otherwise the slot renews, as live. */
        if (cmd->fx.lane != 1 &&
            !le_pr_renew_slot(fx, i, chain->type[i], i < chain->count,
                              m->sample_rate)) {
          run->ok = 0;
        }
      } else if (cmd->code == LE_CMD_SET_OUTPUT_FX_COUNT && cmd->fxcount.channel == m->arm_capture_bus) {
        int count = cmd->fxcount.count;
        if (count < 0 || count > LE_FX_MAX) { run->ok = 0; continue; }
        for (int i = chain->count; i < count; ++i) chain->enabled[i] = 1;
        chain->count = count;
      } else if (cmd->code == LE_PLOG_SET_OUTPUT_FX_PARAM && cmd->fx.channel == m->arm_capture_bus) {
        int i = LE_PLOG_FX_PARAM_INDEX(cmd->fx.index), p = LE_PLOG_FX_PARAM_PARAM(cmd->fx.index);
        if (i >= 0 && i < LE_FX_MAX && p >= 0 && p < LE_FX_PARAMS)
          chain->params[i][p] = le_pr_bits_to_f32((uint32_t)cmd->fx.type);
      } else if (cmd->code == LE_PLOG_SET_OUTPUT_FX_ENABLED && cmd->fx.channel == m->arm_capture_bus && cmd->fx.index >= 0 && cmd->fx.index < LE_FX_MAX)
        chain->enabled[cmd->fx.index] = cmd->fx.type != 0;
      else if (cmd->code == LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED && cmd->arg_i == m->arm_capture_bus)
        chain->chain_enabled = cmd->arg_f != 0;
      else if (cmd->code == LE_CMD_CUT_SOUND)
        for (int i = 0; i < LE_FX_MAX; ++i) {
          /* An empty slot is left alone, as the callback's Cut leaves it
           * (le_fx_state_clear_tails). */
          if (chain->type[i] == LE_FX_NONE) continue;
          le_fx_entry_reset(fx, i, chain->type[i]);
          le_fx_entry_clear_rings(fx, i, m->sample_rate, chain->type[i]);
        }
    }
    int32_t effective[LE_FX_MAX];
    for (int i = 0; i < LE_FX_MAX; ++i) effective[i] = chain->chain_enabled && chain->enabled[i];
    float l = master[2*j], r = master[2*j+1];
    fx_apply_chain(fx, m->sample_rate, m->sample_rate, &l, &r,
      chain->count, chain->type, chain->params, effective);
    const float gain = m->arm_follow_output ? (run->muted ? 0 : run->level) : 1;
    master[2*j] = l * gain; master[2*j+1] = r * gain;
  }
}


/* ---- worker thread ---- */

/* Test-only global: forces the dry-stem write for one specific channel below
 * to fail, deterministically simulating a transient I/O error on that one
 * write without touching the filesystem or affecting the wet-stem write, or
 * any other channel's dry write in the same render (engine_internal.h). -1
 * disables it. Relaxed: a lone value a test flips before/after driving a
 * render, not raced against anything else. */
static _Atomic int32_t g_pr_force_dry_write_failure_channel = -1;

void le_perf_render_force_dry_write_failure_for_test(int32_t channel) {
  atomic_store_explicit(&g_pr_force_dry_write_failure_channel, channel,
                        memory_order_relaxed);
}

/* Test-only: the render worker waits after each block while this is 1, and
 * before it seals the files of its nth lane while it is 2 + n (a cancel still
 * ends it), so a test acts on a render known to be there.
 * g_pr_held_for_test reads 1 once a worker is waiting. */
static _Atomic int g_pr_hold_for_test = 0;
static _Atomic int g_pr_held_for_test = 0;

void le_perf_render_hold_for_test(int hold) {
  if (hold) atomic_store_explicit(&g_pr_held_for_test, 0, memory_order_release);
  atomic_store_explicit(&g_pr_hold_for_test, hold, memory_order_release);
}

int le_perf_render_held_for_test(void) {
  return atomic_load_explicit(&g_pr_held_for_test, memory_order_acquire);
}

static void le_pr_sleep_ms(int ms) {
#if defined(_WIN32)
  Sleep((DWORD)ms);
#else
  struct timespec ts = {ms / 1000, (long)(ms % 1000) * 1000000L};
  nanosleep(&ts, NULL);
#endif
}

/* The frames a render works on at once (#1747): every buffer the render
 * holds is this long, whatever the capture's length, so a capture of hours
 * renders in the memory a capture of seconds does. */
#define LE_PR_BLOCK_FRAMES 65536

/* One stem file while it is written: under `<path>.part`, published over
 * `path` once it seals, so a stem on disk is always a whole one, and a
 * render that stops early (a cancel, a failure) leaves an earlier render's
 * stem where it was. */
typedef struct le_pr_stem_file {
  le_wav_writer w;
  int open;
  int made;  /* this render's stem is at `path`, or an earlier one's that is
              * the same */
  int there; /* a whole stem is, an older renderer's too (le_pr_stem_find) */
  int unread; /* what is there cannot be read now, so it may be a whole one */
  char path[LE_PR_FULL_PATH_MAX];
  char part[LE_PR_FULL_PATH_MAX + 8];
} le_pr_stem_file;

static int le_pr_stem_open(le_pr_stem_file* s, const char* path,
                           int32_t sample_rate, int32_t channels) {
  snprintf(s->path, sizeof(s->path), "%s", path);
  snprintf(s->part, sizeof(s->part), "%s.part", path);
  s->open = le_wav_open(&s->w, s->part, sample_rate, channels, NULL, NULL, 0);
  if (!s->open) {
    le_wav_abandon(&s->w);
    remove(s->part);
  }
  return s->open;
}

/* Closes a stem that did not complete and removes what it wrote. */
static void le_pr_stem_drop(le_pr_stem_file* s) {
  if (!s->open) return;
  le_wav_abandon(&s->w);
  remove(s->part);
  s->open = 0;
}

/* Seals the stem (its data synced first, so a power cut after the rename
 * cannot leave a stem shorter than its header says) and publishes it at its
 * path. Returns 1 when it is there. */
static int le_pr_stem_seal(le_pr_stem_file* s) {
  if (!s->open) return 0;
  s->open = 0;
  if (!le_wav_seal(&s->w, 1) || le_wav_publish(s->part, s->path) == 0) {
    remove(s->part);
    return 0;
  }
  s->made = 1;
  return 1;
}

/* Whether a file is at [path] that the drive does not let it read. */
static int le_pr_stem_unread(const char* path) {
  FILE* f = fopen(path, "rb");
  if (f == NULL) return errno != ENOENT;
  (void)fgetc(f);
  const int unread = ferror(f);
  fclose(f);
  return unread;
}

/* Whether a whole stem is at [path], of the take's rate and length. */
static int le_pr_stem_whole(const char* path, const le_pr_manifest* m,
                            int32_t channels) {
  le_wav_reader r;
  if (!le_wav_open_reader(&r, path)) return 0;
  fclose(r.file);
  return r.frames == m->capture_frames && r.sample_rate == m->sample_rate &&
         r.channels == channels;
}

/* Opens a stem, unless an earlier render made it ([kept]) and it is there:
 * then there is nothing to write. Returns 0 when it does not open. */
static int le_pr_stem_begin(le_pr_stem_file* s, const char* path,
                            const le_pr_manifest* m, int32_t channels,
                            int kept) {
  if (kept && le_pr_stem_whole(path, m, channels)) {
    s->made = 1;
    return 1;
  }
  return le_pr_stem_open(s, path, m->sample_rate, channels);
}

/* After a render that ran to its end: looks for the stem that it could not
 * write, which an earlier one may have left (SEG-327). [same] says whether
 * that one's are what this one would write. */
static void le_pr_stem_find(le_pr_stem_file* s, const char* path,
                            const le_pr_manifest* m, int32_t channels,
                            int same) {
  s->there = s->made || le_pr_stem_whole(path, m, channels);
  s->made = s->there && (s->made || same);
  s->unread = !s->there && le_pr_stem_unread(path);
}

/* Removes what is at [path] when it is no stem of the take. */
static void le_pr_stem_settle(const le_pr_stem_file* s, const char* path) {
  if (!s->there && !s->unread) remove(path);
}

/* Which of a track's lanes the callback mixes (#1824): those below its
 * lane count, which the log carries (LE_CMD_SET_LANE_COUNT, events.log
 * version 17) at the arm and at every change. A capture whose log has no
 * count for the track (an older one) mixes every lane throughout. */
typedef struct le_pr_lane_activity {
  int32_t lane;
  int logged; /* the log carries the track's count */
  int active;
  int at;     /* the next log entry to read */
} le_pr_lane_activity;

static void le_pr_lane_activity_init(le_pr_lane_activity* a,
                                     const le_pr_log_entry* log, int log_count,
                                     int32_t channel, int32_t lane) {
  a->lane = lane;
  a->logged = 0;
  a->active = 1;
  a->at = 0;
  for (int i = 0; i < log_count && !a->logged; ++i) {
    a->logged = log[i].cmd.code == LE_CMD_SET_LANE_COUNT &&
                log[i].cmd.lanei.channel == channel;
  }
}

/* Fills active[0..n) for capture frames [f0, f0 + n), going on from where
 * the previous call stopped. */
static void le_pr_lane_activity_render(le_pr_lane_activity* a,
                                       const le_pr_log_entry* log,
                                       int log_count, int32_t channel,
                                       uint64_t f0, int32_t n,
                                       uint8_t* active) {
  for (int32_t i = 0; i < n; ++i) {
    while (a->at < log_count && log[a->at].frame <= f0 + (uint64_t)i) {
      const le_log_command* cmd = &log[a->at++].cmd;
      if (cmd->code == LE_CMD_SET_LANE_COUNT && cmd->lanei.channel == channel) {
        a->active = a->lane < cmd->lanei.value;
      }
    }
    active[i] = (uint8_t)(!a->logged || a->active);
  }
}

/* One lane's stems while the render runs: its reconstruction (dry, and the
 * heard image's sides when it has one), its wet pass, the two files it
 * writes and a block of each signal. */
typedef struct le_pr_channel_run {
  int32_t channel;
  int32_t lane;
  le_pr_lane_activity activity;
  le_pr_gate_runs* runs;
  le_pr_track_build* dry;     /* NULL: the stem failed before a frame */
  le_pr_track_build* heard_l; /* the heard image's sides (#1713), or NULL */
  le_pr_track_build* heard_r;
  le_pr_wet_run* wet;         /* NULL: no wet stem is written */
  le_pr_stem_file dry_file;
  le_pr_stem_file wet_file;
  char dry_path[LE_PR_FULL_PATH_MAX]; /* where its stems go, opened or not */
  char wet_path[LE_PR_FULL_PATH_MAX];
  int ok;        /* both stems are on course */
  int gone;      /* not ok, and no render can make it so: the take does not
                  * hold what the lane played */
  int in_master; /* its routed contribution is summed into the master */
  float* dry_buf;
  float* heard_l_buf;
  float* heard_r_buf;
  float* wet_buf;
  float* routed_buf; /* stereo */
  uint8_t* heard_buf;
  uint8_t* active_buf;
  uint8_t* stopped_buf;
  void* block; /* the one allocation the buffers above point into */
} le_pr_channel_run;

/* Sets up lane [lane] of channel `channel`'s stems at capture frame 0. A
 * stem that cannot start (its material does not read, a file does not open,
 * a slot cannot be prepared) leaves the lane failed and out of the master;
 * the other stem still renders where it can, as each did when they were
 * rendered whole. With [kept] the stems that are there stand, and only the
 * others are written. With no [dry_dir] the lane has no files: a remake wants
 * only what it feeds its track. */
static void le_pr_channel_open(le_pr_channel_run* c, const char* dir,
                               const char* dry_dir, const char* wet_dir,
                               const le_pr_manifest* m,
                               const le_pr_log_entry* log, int log_count,
                               int32_t channel, int32_t lane, int kept) {
  memset(c, 0, sizeof(*c));
  c->channel = channel;
  c->lane = lane;
  le_pr_lane_activity_init(&c->activity, log, log_count, channel, lane);
  const int files = dry_dir != NULL;
  if (files) {
    snprintf(c->dry_path, sizeof(c->dry_path), "%s/track%d-lane%d.wav",
             dry_dir, channel, lane);
    snprintf(c->wet_path, sizeof(c->wet_path), "%s/track%d-lane%d.wav",
             wet_dir, channel, lane);
  }
  c->runs = (le_pr_gate_runs*)calloc(1, sizeof(le_pr_gate_runs));
  const uint32_t starved = le_pr_starved_count();
  c->dry = c->runs == NULL
               ? NULL
               : le_pr_track_open(dir, m, log, log_count, channel, lane, 0,
                                  NULL);
  if (c->dry == NULL) {
    c->gone = c->runs != NULL && starved == le_pr_starved_count();
    return;
  }
  /* The heard images' two sides (#1713) through the same reconstruction,
   * and the frames where one sounds, for a lane that recorded any. */
  const int has_heard =
      le_pr_channel_has_heard(m, channel, lane) &&
      !le_json_bool(le_json_get(le_pr_spec_lane(m, lane), "clean"), 0);
  int heard_failed = 0;
  if (has_heard) {
    c->heard_l =
        le_pr_track_open(dir, m, log, log_count, channel, lane, 1, NULL);
    c->heard_r =
        c->heard_l == NULL
            ? NULL
            : le_pr_track_open(dir, m, log, log_count, channel, lane, 2,
                               c->heard_l);
    heard_failed = c->heard_r == NULL;
    c->gone = heard_failed && starved == le_pr_starved_count();
    if (heard_failed) {
      le_pr_track_close(c->heard_l);
      c->heard_l = NULL;
    }
  }
  const size_t b = LE_PR_BLOCK_FRAMES;
  const int heard = c->heard_l != NULL;
  c->block = malloc(b * sizeof(float) * (heard ? 6 : 4) + (heard ? b : 0) +
                    2 * b);
  if (c->block == NULL) {
    c->gone = 0;
    le_pr_track_close(c->heard_r);
    le_pr_track_close(c->heard_l);
    le_pr_track_close(c->dry);
    c->heard_r = c->heard_l = c->dry = NULL;
    return;
  }
  float* p = (float*)c->block;
  c->dry_buf = p;
  c->wet_buf = p + b;
  c->routed_buf = p + 2 * b;
  if (heard) {
    c->heard_l_buf = p + 4 * b;
    c->heard_r_buf = p + 5 * b;
    c->heard_buf = (uint8_t*)(p + 6 * b);
  }
  c->active_buf = (uint8_t*)(p + (heard ? 6 : 4) * b) + (heard ? b : 0);
  c->stopped_buf = c->active_buf + b;
  int dry_ok = !files;
  if (files && atomic_load_explicit(&g_pr_force_dry_write_failure_channel,
                           memory_order_relaxed) != channel) {
    dry_ok = le_pr_stem_begin(&c->dry_file, c->dry_path, m, 1, kept);
  }
  /* else test-only: a dry-write I/O failure on this one channel without
   * touching the filesystem (le_perf_render_force_dry_write_failure_for_test,
   * above). */
  if (!dry_ok) c->gone = 0;
  if (!heard_failed) c->wet = le_pr_wet_open(m, log, log_count, channel, lane);
  if (c->wet != NULL && files &&
      !le_pr_stem_begin(&c->wet_file, c->wet_path, m, 1, kept)) {
    le_pr_wet_close(c->wet);
    c->wet = NULL;
  }
  /* A lane whose sound is gone is left out of the master; any other that
   * fails leaves no master, since another render can bring them both. */
  c->ok = dry_ok && c->wet != NULL;
  /* With no master to rebuild (#1855), nothing is summed. */
  c->in_master = c->ok && m->rebuilds_master;
}

/* Frees what le_pr_channel_open set up; stems still open are dropped. */
static void le_pr_channel_close(le_pr_channel_run* c) {
  le_pr_stem_drop(&c->dry_file);
  le_pr_stem_drop(&c->wet_file);
  le_pr_wet_close(c->wet);
  le_pr_track_close(c->heard_r);
  le_pr_track_close(c->heard_l);
  le_pr_track_close(c->dry);
  free(c->block);
  free(c->runs);
  memset(c, 0, sizeof(*c));
}

/* Renders and writes capture frames [f0, f0 + n) of lane [c]'s stems, and
 * adds the lane to what its track's own chain is fed ([feed], or NULL). A
 * stem that fails here (a write, or a slot a logged type change could not
 * prepare) is dropped and fails the lane. */
static void le_pr_channel_render(le_pr_channel_run* c, const le_pr_manifest* m,
                                 const le_pr_log_entry* log, int log_count,
                                 uint64_t f0, int32_t n,
                                 le_pr_track_feed* feed) {
  if (!c->dry_file.open && c->wet == NULL) return; /* nothing left to write */
  le_pr_track_render(c->dry, f0, n, c->dry_buf, c->runs, c->stopped_buf, NULL);
  /* A lane the track does not mix sounds nothing (#1824). */
  le_pr_lane_activity_render(&c->activity, log, log_count, c->channel, f0, n,
                             c->active_buf);
  for (int32_t i = 0; i < n; ++i) {
    if (!c->active_buf[i]) c->dry_buf[i] = 0.0f;
  }
  if (c->dry_file.open &&
      !le_wav_append(&c->dry_file.w, c->dry_buf, (uint64_t)n)) {
    le_pr_stem_drop(&c->dry_file);
    c->ok = 0;
    c->gone = 0;
  }
  if (c->wet == NULL) return;
  if (c->heard_l != NULL) {
    le_pr_track_render(c->heard_l, f0, n, c->heard_l_buf, NULL, NULL,
                       c->heard_buf);
    le_pr_track_render(c->heard_r, f0, n, c->heard_r_buf, NULL, NULL, NULL);
  }
  le_pr_wet_render(c->wet, m, log, log_count, c->channel, f0, n, c->dry_buf,
                   c->heard_l_buf, c->heard_r_buf, c->heard_buf, c->runs,
                   c->active_buf, c->stopped_buf, c->wet_buf, c->routed_buf,
                   feed);
  if (c->wet->prepare_failed ||
      (c->wet_file.open &&
       !le_wav_append(&c->wet_file.w, c->wet_buf, (uint64_t)n))) {
    le_pr_stem_drop(&c->wet_file);
    le_pr_wet_close(c->wet);
    c->wet = NULL;
    c->ok = 0;
  }
}

/* Seals and publishes lane [c]'s stems; one that does not is dropped and
 * fails the lane. */
static void le_pr_channel_seal(le_pr_channel_run* c) {
  if (c->dry_file.open && !le_pr_stem_seal(&c->dry_file)) c->ok = c->gone = 0;
  if (c->wet_file.open && !le_pr_stem_seal(&c->wet_file)) c->ok = c->gone = 0;
}

/* One track's heard stem while the render runs (SEG-362): the track as it
 * was played, its lanes at their pans through its own chain, for a track
 * whose Track stage held an effect. Stereo, `stems/heard/track<c>.wav`. */
typedef struct le_pr_heard_run {
  int32_t channel;
  int wanted; /* the track gets one */
  int ok;     /* and it is on course */
  int gone;   /* a lane of the track is, so no render can make it */
  le_pr_track_stage* stage;
  le_pr_stem_file file;
  char path[LE_PR_FULL_PATH_MAX];
  le_pr_track_feed feed;
  float* out; /* stereo */
  float* block; /* the one allocation the buffers above point into */
} le_pr_heard_run;

static void le_pr_heard_open(le_pr_heard_run* h, const char* path,
                             const le_pr_manifest* m,
                             const le_pr_log_entry* log, int log_count,
                             int32_t channel, int kept) {
  memset(h, 0, sizeof(*h));
  h->channel = channel;
  snprintf(h->path, sizeof(h->path), "%s", path);
  /* One past the 32-bit WAV sizes could not be sealed: the take's length was
   * held to its master's, which can be mono. The lane stems stand then. */
  h->wanted = (m->spec != NULL ||
               le_pr_has_track_stage(m, log, log_count, channel)) &&
              m->capture_frames <= le_wav_sealable_frames(2);
  if (!h->wanted) return;
  const size_t b = LE_PR_BLOCK_FRAMES;
  h->block = (float*)malloc(b * 7 * sizeof(float) + b);
  h->stage = h->block != NULL
                 ? le_pr_track_stage_open(m, log, log_count, channel)
                 : NULL;
  if (h->stage == NULL) return;
  h->out = h->block;
  h->feed = (le_pr_track_feed){h->block + 2 * b, h->block + 4 * b,
                               h->block + 5 * b, h->block + 6 * b,
                               (uint8_t*)(h->block + 7 * b)};
  h->ok = le_pr_stem_begin(&h->file, h->path, m, 2, kept);
}

/* Clears what the lanes feed the track over the next n frames. */
static void le_pr_heard_begin(le_pr_heard_run* h, int32_t n) {
  memset(h->feed.sum, 0, (size_t)n * 2 * sizeof(float));
  memset(h->feed.gate, 0, (size_t)n * sizeof(float));
  memset(h->feed.stopped, 0, (size_t)n);
}

static void le_pr_heard_fail(le_pr_heard_run* h) {
  le_pr_stem_drop(&h->file);
  h->ok = 0;
}

/* Renders and writes the track's next n frames from what its lanes fed. */
static void le_pr_heard_render(le_pr_heard_run* h, const le_pr_manifest* m,
                               const le_pr_log_entry* log, int log_count,
                               uint64_t f0, int32_t n) {
  le_pr_track_stage_render(h->stage, m, log, log_count, h->channel, f0, n,
                           &h->feed, h->out);
  if (h->stage->prepare_failed ||
      (h->file.open && !le_wav_append(&h->file.w, h->out, (uint64_t)n))) {
    le_pr_heard_fail(h);
  }
}

static void le_pr_heard_close(le_pr_heard_run* h) {
  le_pr_stem_drop(&h->file);
  le_pr_track_stage_close(h->stage);
  free(h->block);
  memset(h, 0, sizeof(*h));
}

/* The number of this render. Raise it with any change to what a take's stems
 * sound like: a stem of another number does not stand for one of this. */
#define LE_PR_RENDERER 1

/* What the index of an earlier render says of its stems. */
typedef struct le_pr_stem_index {
  int32_t renderer; /* the number of the render that wrote them; 0: unknown */
  int partial;
  int final;
} le_pr_stem_index;

static le_pr_stem_index le_pr_read_stem_index(const char* capture_dir) {
  le_pr_stem_index index = {0};
  char* text = NULL;
  le_json_arena arena = {0};
  le_json_value* root = NULL;
  if (le_pr_read_json(capture_dir, "stems/stems.json", &text, &arena, &root) ==
      LE_OK) {
    index.renderer = (int32_t)le_json_number(le_json_get(root, "renderer"), 0);
    index.partial = le_json_bool(le_json_get(root, "partial"), 0);
    index.final = le_json_bool(le_json_get(root, "final"), 0);
  }
  free(arena.nodes);
  free(text);
  return index;
}

/* Writes `stems/stems.json` (#1824, docs/formats/performance-manifest-
 * format.md): every lane stem the take has, by track and lane, so
 * a reader lists them rather than guessing which lanes a track had, every
 * track's heard stem (SEG-362; the list is there with none in it too), and
 * `partial` when a stem it should have, or the [master] (NULL: the take has
 * none), is missing or an older renderer's, with `final` when another render
 * would change nothing (SEG-327). `renderer` is [earlier] while one of that
 * render's stems stands for one that could not be written: then the next
 * render writes all. Written
 * under `.part`, synced and published like a stem. Returns 0 when it could
 * not be written: then an earlier render's stays, with every stem it names,
 * and the render reports every track failed. */
static int le_pr_write_stem_index(const char* capture_dir,
                                  const le_pr_channel_run* runs, int count,
                                  const le_pr_heard_run* heard, int heard_count,
                                  const le_pr_stem_file* master,
                                  int32_t earlier) {
  char path[LE_PR_FULL_PATH_MAX];
  char part[LE_PR_FULL_PATH_MAX + 8];
  snprintf(path, sizeof(path), "%s/stems/stems.json", capture_dir);
  snprintf(part, sizeof(part), "%s.part", path);
  FILE* f = fopen(part, "wb");
  if (f == NULL) return 0;
  int ok = fprintf(f, "{\"version\":1,\"lanes\":[") > 0;
  int first = 1;
  int partial = master != NULL && !master->made;
  int final = !partial;
  int older = partial && master->there;
  for (int i = 0; i < count && ok; ++i) {
    const le_pr_channel_run* c = &runs[i];
    const le_pr_stem_file* dry = &c->dry_file;
    const le_pr_stem_file* wet = &c->wet_file;
    /* The master lacks one that is gone, its earlier stems there or not. */
    if (!dry->made || !wet->made || c->gone) {
      partial = 1;
      final &= c->gone && !dry->unread && !wet->unread;
    }
    older |= dry->there > dry->made || wet->there > wet->made;
    if (!dry->there && !wet->there) continue;
    ok = fprintf(f, "%s{\"channel\":%d,\"lane\":%d", first ? "" : ",",
                 c->channel, c->lane) > 0;
    if (ok && dry->there) {
      ok = fprintf(f, ",\"dry\":\"stems/dry/track%d-lane%d.wav\"",
                   c->channel, c->lane) > 0;
    }
    if (ok && wet->there) {
      ok = fprintf(f, ",\"wet\":\"stems/wet/track%d-lane%d.wav\"",
                   c->channel, c->lane) > 0;
    }
    ok = ok && fputc('}', f) != EOF;
    first = 0;
  }
  ok = ok && fprintf(f, "],\"tracks\":[") > 0;
  first = 1;
  for (int i = 0; i < heard_count && ok; ++i) {
    const le_pr_heard_run* h = &heard[i];
    if (h->wanted && !h->file.made) {
      partial = 1;
      final &= h->gone && !h->file.unread;
    }
    older |= h->file.there > h->file.made;
    if (!h->file.there) continue;
    ok = fprintf(f,
                 "%s{\"channel\":%d,\"heard\":\"stems/heard/track%d.wav\"}",
                 first ? "" : ",", h->channel, h->channel) > 0;
    first = 0;
  }
  ok = ok && fprintf(f, "],\"renderer\":%d%s%s}\n",
                     older ? earlier : LE_PR_RENDERER,
                     partial ? ",\"partial\":true" : "",
                     partial && final ? ",\"final\":true" : "") > 0 &&
       fflush(f) == 0;
#if defined(_WIN32)
  ok = ok && _commit(_fileno(f)) == 0;
#else
  ok = ok && fsync(fileno(f)) == 0;
#endif
  ok = fclose(f) == 0 && ok;
  if (!ok || le_wav_publish(part, path) == 0) {
    remove(part);
    return 0;
  }
  return 1;
}

/* ---- a remake: one track, or one input, with other pedals (SEG-349) ---- */

/* What a remake makes again: track [index], or input [index]. */
typedef struct le_pr_remade {
  int input;
  int32_t index;
} le_pr_remade;

/* Whether [log] entry is a change of a chain of [what]: a lane's or the
 * track's own, or the input's (le_pr_chain_event reads the same ones). */
static int le_pr_changes_pedals(const le_log_command* cmd, le_pr_remade what) {
  int32_t channel, lane;
  switch (cmd->code) {
    case LE_CMD_SET_LANE_FX:
    case LE_PLOG_SET_LANE_FX_PARAM:
    case LE_PLOG_SET_LANE_FX_ENABLED:
      channel = cmd->fx.channel;
      lane = cmd->fx.lane;
      break;
    case LE_CMD_SET_LANE_FX_COUNT:
      channel = cmd->fxcount.channel;
      lane = cmd->fxcount.lane;
      break;
    case LE_PLOG_LANE_FX_ENTRY:
      channel = cmd->fx_entry_log.channel;
      lane = (int8_t)cmd->fx_entry_log.lane;
      break;
    case LE_PLOG_SET_LANE_FX_CHAIN_ENABLED:
      channel = cmd->lanef.channel;
      lane = cmd->lanef.lane;
      break;
    default:
      return 0;
  }
  return channel == what.index && (lane == LE_PLOG_LANE_INPUT) == what.input;
}

/* Whether [value] is a whole number of [low] to [high]. */
static int le_pr_is_index(const le_json_value* value, int32_t low,
                          int32_t high) {
  if (value == NULL || value->type != LE_JSON_NUMBER) return 0;
  const double n = value->number_value;
  return n >= low && n <= high && n == (double)(int32_t)n;
}

/* Whether [value] is a setting an effect can take. The live setters hold
 * every one to 0..1, and the effects index their buffers by that. */
static int le_pr_is_setting(double value) {
  return value >= 0.0 && value <= 1.0; /* not for NaN */
}

/* Whether the pedals of one of the spec's chains can be played. */
static int le_pr_check_chain(const le_json_value* chain) {
  const le_json_value* effects = le_json_get(chain, "effects");
  if (effects == NULL) return 1;
  if (effects->type != LE_JSON_ARRAY || le_json_length(effects) > LE_FX_MAX) {
    return 0;
  }
  for (const le_json_value* e = effects->first_child; e != NULL;
       e = e->next_sibling) {
    const le_json_value* type = le_json_get(e, "type");
    if (!le_pr_is_index(type, LE_FX_NONE, LE_FX_WIDTHS - 1)) return 0;
    const le_json_value* params = le_json_get(e, "params");
    for (const le_json_value* p = params != NULL ? params->first_child : NULL;
         p != NULL; p = p->next_sibling) {
      if (p->type != LE_JSON_NUMBER || !le_pr_is_setting(p->number_value)) {
        return 0;
      }
    }
  }
  return 1;
}

/* Whether the spec can be played, its moves aside (le_pr_read_move). It can
 * come from another device, unlike the files of the take. */
static int le_pr_check_spec(const le_json_value* spec, le_pr_remade* what) {
  const le_json_value* input = le_json_get(spec, "input");
  const le_json_value* channel = le_json_get(spec, "channel");
  if ((input != NULL) == (channel != NULL)) return 0;
  what->input = input != NULL;
  /* Not an instrument: its raw recording is one channel, the sum of the two
   * that its pedals played. */
  if (!le_pr_is_index(what->input ? input : channel, 0,
                      (what->input ? LE_INSTRUMENT_SOURCE_BASE : LE_MAX_TRACKS) -
                          1)) {
    return 0;
  }
  what->index = (int32_t)(what->input ? input : channel)->number_value;
  if (what->input && !le_pr_check_chain(spec)) return 0;
  const le_json_value* lanes = le_json_get(spec, "lanes");
  if (lanes != NULL &&
      (lanes->type != LE_JSON_ARRAY || le_json_length(lanes) > LE_MAX_LANES)) {
    return 0;
  }
  for (const le_json_value* lane = lanes != NULL ? lanes->first_child : NULL;
       lane != NULL; lane = lane->next_sibling) {
    if (!le_pr_is_index(le_json_get(lane, "lane"), 0, LE_MAX_LANES - 1) ||
        !le_pr_check_chain(lane)) {
      return 0;
    }
  }
  const le_json_value* moves = le_json_get(spec, "moves");
  return (moves == NULL || moves->type == LE_JSON_ARRAY) &&
         le_pr_check_chain(le_json_get(spec, "track"));
}

/* Reads one of the spec's moves, `[frame, lane, slot, param, value]`, as the
 * log entry it stands for. Returns 0 when it is not one. */
static int le_pr_read_move(const le_json_value* move, le_pr_remade what,
                           le_pr_log_entry* out) {
  double field[5];
  const le_json_value* at =
      move->type == LE_JSON_ARRAY ? move->first_child : NULL;
  for (int i = 0; i < 5; ++i, at = at->next_sibling) {
    if (at == NULL || at->type != LE_JSON_NUMBER) return 0;
    field[i] = at->number_value;
  }
  if (at != NULL || !(field[0] >= 0) || field[0] > 9007199254740992.0 ||
      !(field[1] >= LE_PLOG_LANE_TRACK) || !(field[1] < LE_MAX_LANES) ||
      !(field[2] >= -1) || !(field[2] < LE_FX_MAX) || !(field[3] >= -1) ||
      !(field[3] < LE_FX_PARAMS) || !le_pr_is_setting(field[4])) {
    return 0;
  }
  if (what.input && field[1] != LE_PLOG_LANE_TRACK) return 0; /* no lanes */
  const int32_t channel = what.index;
  const int32_t lane = what.input ? LE_PLOG_LANE_INPUT : (int32_t)field[1];
  const int32_t slot = (int32_t)field[2];
  const int32_t param = (int32_t)field[3];
  const float value = (float)field[4];
  memset(out, 0, sizeof(*out));
  out->frame = (uint64_t)field[0];
  le_log_command* const cmd = &out->cmd;
  if (slot < 0) {
    cmd->code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED;
    cmd->lanef.channel = channel;
    cmd->lanef.lane = lane;
    cmd->lanef.value = value;
    return param < 0;
  }
  cmd->fx.channel = channel;
  cmd->fx.lane = lane;
  if (param < 0) {
    cmd->code = LE_PLOG_SET_LANE_FX_ENABLED;
    cmd->fx.index = slot;
    cmd->fx.type = value != 0.0f;
  } else {
    cmd->code = LE_PLOG_SET_LANE_FX_PARAM;
    cmd->fx.index = LE_PLOG_FX_PARAM_PACK(slot, param);
    memcpy(&cmd->fx.type, &value, sizeof(value));
  }
  return 1;
}

/* Puts the spec's moves in the log in place of what was done to the pedals of
 * [what] while the take was recorded. */
static int32_t le_pr_replace_moves(const le_json_value* moves,
                                   le_pr_remade what,
                                   le_pr_log_entry** log, int* log_count) {
  int kept = 0;
  for (int i = 0; i < *log_count; ++i) {
    if (!le_pr_changes_pedals(&(*log)[i].cmd, what)) {
      (*log)[kept++] = (*log)[i];
    }
  }
  const int added = le_json_length(moves);
  if (added > INT_MAX - kept) return LE_ERR_INVALID;
  le_pr_log_entry* all = (le_pr_log_entry*)realloc(
      *log, ((size_t)kept + (size_t)added + 1) * sizeof(le_pr_log_entry));
  if (all == NULL) return LE_ERR_DEVICE;
  *log = all;
  *log_count = kept + added;
  const int first = kept > 0 ? INT_MAX - added : 0;
  int i = 0;
  for (const le_json_value* move = moves != NULL ? moves->first_child : NULL;
       move != NULL; move = move->next_sibling, ++i) {
    if (!le_pr_read_move(move, what, &all[kept + i])) return LE_ERR_INVALID;
    all[kept + i].ordinal = first + i; /* after what else was on its frame */
  }
  qsort(all, (size_t)*log_count, sizeof(le_pr_log_entry), le_pr_frame_cmp);
  return LE_OK;
}

static int le_pr_cancelled(le_perf_render* r) {
  return !atomic_load_explicit(&r->running, memory_order_acquire);
}

/* Whether [r] was cancelled; waits here first while a test holds it [at]
 * (le_perf_render_hold_for_test). */
static int le_pr_stopped(le_perf_render* r, int at) {
  while (atomic_load_explicit(&g_pr_hold_for_test, memory_order_acquire) ==
             at &&
         !le_pr_cancelled(r)) {
    atomic_store_explicit(&g_pr_held_for_test, 1, memory_order_release);
    le_pr_sleep_ms(1);
  }
  return le_pr_cancelled(r);
}

/* Notes that [frames] of [r]'s file can be read. */
static void le_pr_remake_progress(le_perf_render* r, uint64_t frames) {
  atomic_store_explicit(&r->frames, frames, memory_order_release);
  (void)le_pr_stopped(r, 1);
}

/* Renders the track into r->out, its lanes in [lanes] and its own chain in
 * [heard]. */
static int32_t le_pr_remake_track(le_perf_render* r, const le_pr_manifest* m,
                                  const le_pr_log_entry* log, int log_count,
                                  int32_t channel, le_pr_channel_run* lanes,
                                  int32_t lane_count, le_pr_heard_run* heard) {
  for (int32_t l = 0; l < lane_count; ++l) {
    le_pr_channel_open(&lanes[l], r->capture_dir, NULL, NULL, m, log,
                       log_count, channel, l, 0);
    if (!lanes[l].ok) return LE_ERR_INVALID;
  }
  le_pr_heard_open(heard, r->out, m, log, log_count, channel, 0);
  if (!heard->wanted) return LE_ERR_INVALID; /* too long for one file */
  if (!heard->ok) return LE_ERR_DEVICE;
  const uint64_t total = m->capture_frames;
  for (uint64_t f0 = 0; f0 < total;) {
    if (!atomic_load_explicit(&r->running, memory_order_acquire)) {
      return LE_ERR_NOT_READY;
    }
    const int32_t n = total - f0 < LE_PR_BLOCK_FRAMES ? (int32_t)(total - f0)
                                                      : LE_PR_BLOCK_FRAMES;
    le_pr_heard_begin(heard, n);
    for (int32_t l = 0; l < lane_count; ++l) {
      le_pr_channel_render(&lanes[l], m, log, log_count, f0, n, &heard->feed);
      if (lanes[l].wet == NULL) return LE_ERR_DEVICE;
    }
    le_pr_heard_render(heard, m, log, log_count, f0, n);
    if (!heard->ok || !le_wav_flush(&heard->file.w)) return LE_ERR_DEVICE;
    f0 += (uint64_t)n;
    le_pr_remake_progress(r, f0);
  }
  return le_pr_stem_seal(&heard->file) ? LE_OK : LE_ERR_DEVICE;
}

/* An input as it is made again, between blocks: its raw recording, its chain
 * and how it was heard, as the log says so far. */
typedef struct le_pr_input_run {
  int32_t input;
  const char* dir;
  const le_json_value* part; /* the next one of the take's to look at */
  le_wav_reader raw;         /* the open part; its file is NULL without one */
  uint64_t left;             /* frames of it that are not read yet */
  le_pr_fx_chain chain;
  le_fx_state* fx;
  le_fx_tempo tempo; /* fx->tempo points here */
  int32_t effective[LE_FX_MAX];
  int has_fx;
  float volume, pan_l, pan_r;
  int centred;
  float gain, gate_step; /* LE_PLOG_INPUT_HEARD */
  int open, runs;
  int log_index;
  float* in;  /* a block of the recording, both sides */
  float* out; /* and of what it becomes */
  le_pr_stem_file file;
} le_pr_input_run;

/* Opens the next part of the input's raw recording. Returns 0 when there is
 * none, or it cannot be read (then *ok is 0). */
static int le_pr_input_next_part(le_pr_input_run* c, int32_t sample_rate,
                                 int* ok) {
  if (c->raw.file != NULL) fclose(c->raw.file);
  c->raw.file = NULL;
  for (; c->part != NULL; c->part = c->part->next_sibling) {
    if (le_json_number(le_json_get(c->part, "stream"), -1) !=
        LE_PERF_RAW_STREAM_BASE + c->input) {
      continue;
    }
    char name[LE_PR_PATH_MAX], path[LE_PR_FULL_PATH_MAX];
    *ok = le_json_string(le_json_get(c->part, "file"), name, sizeof(name)) &&
          strchr(name, '/') == NULL;
    c->part = c->part->next_sibling;
    if (!*ok) return 0;
    snprintf(path, sizeof(path), "%s/%s", c->dir, name);
    *ok = le_wav_open_reader(&c->raw, path);
    if (!*ok) {
      c->raw.file = NULL;
      return 0;
    }
    *ok = c->raw.sample_rate == sample_rate && c->raw.channels >= 1 &&
          c->raw.channels <= 2;
    c->left = c->raw.frames;
    return *ok;
  }
  return 0;
}

/* Reads the input's next [n] frames into c->in, silence past the end of its
 * recording. Returns 0 when a part of it cannot be read. */
static int le_pr_input_read(le_pr_input_run* c, int32_t sample_rate,
                            int32_t n) {
  int32_t done = 0;
  while (done < n) {
    if (c->left == 0) {
      int ok = 1;
      if (!le_pr_input_next_part(c, sample_rate, &ok)) {
        if (!ok) return 0;
        break;
      }
      continue;
    }
    const int32_t want = n - done;
    const int32_t now = c->left < (uint64_t)want ? (int32_t)c->left : want;
    float* const to = c->in + 2 * (size_t)done;
    const size_t samples = (size_t)now * (size_t)c->raw.channels;
    if (fread(to, sizeof(float), samples, c->raw.file) != samples) return 0;
    if (c->raw.channels == 1) {
      for (int32_t i = now - 1; i >= 0; --i) to[2 * i] = to[2 * i + 1] = to[i];
    }
    c->left -= (uint64_t)now;
    done += now;
  }
  memset(c->in + 2 * (size_t)done, 0, (size_t)(n - done) * 2 * sizeof(float));
  return 1;
}

/* Reads whether the chain does anything and its switches, by the callback's
 * rule (snapshot_monitor_fx). */
static void le_pr_input_settle(le_pr_input_run* c) {
  c->has_fx = c->fx->chan_any != 0;
  for (int32_t s = 0; s < c->chain.count; ++s) {
    if (c->chain.type[s] != LE_FX_NONE) c->has_fx = 1;
  }
  le_pr_chain_effective(c->fx, &c->chain, c->runs && c->has_fx, c->effective);
}

/* Applies the log up to capture frame [f]. Returns 0 when a slot could not be
 * prepared. */
static int le_pr_input_events(le_pr_input_run* c, const le_pr_manifest* m,
                              const le_pr_log_entry* log, int log_count,
                              uint64_t f) {
  int ok = 1;
  int gained = 0;
  int restarted = 0;
  const int first = c->log_index;
  for (; c->log_index < log_count && log[c->log_index].frame <= f;
       ++c->log_index) {
    const le_log_command* cmd = &log[c->log_index].cmd;
    ok &= le_pr_chain_event(c->fx, &c->chain, &log[c->log_index], c->input,
                            LE_PLOG_LANE_INPUT, m->sample_rate);
    switch (cmd->code) {
      case LE_CMD_SET_MONITOR_INPUT_VOLUME:
        if (cmd->arg_i == c->input) {
          c->volume = cmd->arg_f < 0.0f            ? 0.0f
                      : cmd->arg_f > LE_MAX_GAIN ? LE_MAX_GAIN
                                                   : cmd->arg_f;
        }
        break;
      case LE_CMD_SET_MONITOR_INPUT_PAN:
        if (cmd->lanef.channel == c->input && !c->centred) {
          le_pan_gains(cmd->lanef.value, &c->pan_l, &c->pan_r);
        }
        break;
      case LE_PLOG_INPUT_HEARD:
        if (cmd->input_log.input != c->input) break;
        c->runs = (cmd->input_log.flags & LE_PLOG_INPUT_RUNS) != 0;
        c->open = (cmd->input_log.flags & LE_PLOG_INPUT_OPEN) != 0;
        restarted |= (cmd->input_log.flags & LE_PLOG_INPUT_RESTARTED) != 0;
        c->gain = cmd->input_log.gain;
        gained = 1;
        break;
      case LE_CMD_CUT_SOUND:
        le_pr_cut_tails(c->fx, &c->chain, LE_FX_MAX, m->sample_rate);
        break;
      case LE_PLOG_FX_TEMPO:
        le_pr_tempo_apply(&c->tempo, cmd, c->fx->clock);
        break;
      case LE_PLOG_FX_CHORDS:
        c->tempo.chords = (uint32_t)cmd->arg_i;
        break;
      default:
        break;
    }
  }
  if (!gained) {
    c->gain = le_gate_step(c->gain, c->open ? 1.0f : 0.0f, c->gate_step);
  }
  if (restarted) le_pr_settle_chain(c->fx, c->chain.count);
  if (c->log_index != first) le_pr_input_settle(c);
  return ok;
}

/* Renders the input into r->out as mix_monitors_frame played it: the chain
 * while it runs, then its level, its place and its gate. */
static int32_t le_pr_remake_input(le_perf_render* r, const le_pr_manifest* m,
                                  const le_json_value* parts,
                                  const le_pr_log_entry* log, int log_count,
                                  int32_t input, le_pr_input_run* c) {
  /* A log from before version 31, or an input that nobody heard. */
  int heard = 0;
  for (int i = 0; i < log_count && !heard; ++i) {
    heard = log[i].cmd.code == LE_PLOG_INPUT_HEARD &&
            log[i].cmd.input_log.input == input;
  }
  const uint64_t total = m->capture_frames;
  if (!heard || m->log_overruns || total > le_wav_sealable_frames(2)) {
    return LE_ERR_INVALID;
  }
  c->input = input;
  c->dir = r->capture_dir;
  c->part = parts != NULL ? parts->first_child : NULL;
  int ok = 1;
  if (!le_pr_input_next_part(c, m->sample_rate, &ok)) return LE_ERR_INVALID;
  c->volume = c->pan_l = c->pan_r = 1.0f;
  c->centred = m->spec_centred;
  c->gate_step = le_gate_step_size(m->sample_rate);
  le_pr_fx_chain_init_from_lane(&c->chain, m->spec);
  c->fx = le_pr_chain_open(m, log, log_count, &c->chain,
                           le_json_get(m->spec, "effects"), &c->tempo,
                           le_fx_monitor_hop_seed(input),
                           (uint32_t)le_fx_monitor_owner_id(input));
  c->in = (float*)malloc((size_t)LE_PR_BLOCK_FRAMES * 4 * sizeof(float));
  if (c->fx == NULL || c->in == NULL ||
      !le_pr_stem_open(&c->file, r->out, m->sample_rate, 2)) {
    return LE_ERR_DEVICE;
  }
  c->out = c->in + (size_t)LE_PR_BLOCK_FRAMES * 2;
  le_pr_input_settle(c);
  for (uint64_t f0 = 0; f0 < total;) {
    if (!atomic_load_explicit(&r->running, memory_order_acquire)) {
      return LE_ERR_NOT_READY;
    }
    const int32_t n = total - f0 < LE_PR_BLOCK_FRAMES ? (int32_t)(total - f0)
                                                      : LE_PR_BLOCK_FRAMES;
    if (!le_pr_input_read(c, m->sample_rate, n)) return LE_ERR_INVALID;
    for (int32_t i = 0; i < n; ++i) {
      const uint64_t f = f0 + (uint64_t)i;
      c->fx->clock = m->perf_arm_fx_clock + (uint32_t)f;
      if (!le_pr_input_events(c, m, log, log_count, f)) return LE_ERR_DEVICE;
      float left = c->in[2 * i];
      float right = c->in[2 * i + 1];
      if (c->runs && c->has_fx) {
        fx_apply_chain(c->fx, m->sample_rate, m->sample_rate, &left, &right,
                       c->chain.count, c->chain.type, c->chain.params,
                       c->effective);
      }
      c->out[2 * i] = left * (c->volume * c->pan_l) * c->gain;
      c->out[2 * i + 1] = right * (c->volume * c->pan_r) * c->gain;
    }
    if (!le_wav_append(&c->file.w, c->out, (uint64_t)n) ||
        !le_wav_flush(&c->file.w)) {
      return LE_ERR_DEVICE;
    }
    f0 += (uint64_t)n;
    le_pr_remake_progress(r, f0);
  }
  return le_pr_stem_seal(&c->file) ? LE_OK : LE_ERR_DEVICE;
}

static void le_pr_input_close(le_pr_input_run* c) {
  le_pr_stem_drop(&c->file);
  if (c->raw.file != NULL) fclose(c->raw.file);
  if (c->fx != NULL) le_fx_state_free_buffers(c->fx);
  free(c->fx);
  free(c->in);
}

/* What le_perf_remake_poll reports once the worker of [r] is done. */
static int32_t le_pr_remake(le_perf_render* r) {
  le_json_arena spec_arena = {0};
  const le_json_value* spec = NULL;
  int32_t status = le_pr_parse_json(r->spec, strlen(r->spec), &spec_arena,
                                    (le_json_value**)&spec);
  le_pr_remade what = {0, -1};
  if (status == LE_OK && !le_pr_check_spec(spec, &what)) {
    status = LE_ERR_INVALID;
  }

  char* text = NULL;
  le_json_value* root = NULL;
  le_json_arena arena = {0};
  le_pr_manifest manifest = {0};
  le_pr_log_entry* log = NULL;
  int log_count = 0;
  if (status == LE_OK) {
    status = le_pr_load_manifest(r->capture_dir, &text, &arena, &root,
                                 &manifest);
  }
  if (status == LE_OK) {
    log_count = le_pr_load_log(r->capture_dir, &log);
    le_pr_fill_perf_armed(log, log_count, &manifest);
  }
  if (status == LE_OK && !what.input) {
    int32_t channels[LE_MAX_TRACKS];
    const int count = le_pr_collect_channels(&manifest, log, log_count,
                                             channels, LE_MAX_TRACKS);
    status = LE_ERR_INVALID;
    for (int i = 0; i < count; ++i) {
      if (channels[i] == what.index) status = LE_OK;
    }
  }
  if (status == LE_OK) {
    status = le_pr_replace_moves(le_json_get(spec, "moves"), what, &log,
                                 &log_count);
  }
  if (status == LE_OK) {
    manifest.spec = spec;
    manifest.spec_unmuted = le_json_bool(le_json_get(spec, "unmuted"), 0);
    manifest.spec_centred = le_json_bool(le_json_get(spec, "centred"), 0);
    manifest.running = &r->running;
  }
  if (status == LE_OK && what.input) {
    le_pr_input_run run = {0};
    status = le_pr_remake_input(r, &manifest, le_json_get(root, "parts"), log,
                                log_count, what.index, &run);
    le_pr_input_close(&run);
  } else if (status == LE_OK) {
    const int32_t lane_count = le_pr_channel_lanes(&manifest, what.index);
    le_pr_channel_run* lanes = (le_pr_channel_run*)calloc(
        (size_t)lane_count, sizeof(le_pr_channel_run));
    le_pr_heard_run heard;
    memset(&heard, 0, sizeof(heard));
    status = lanes == NULL
                 ? LE_ERR_DEVICE
                 : le_pr_remake_track(r, &manifest, log, log_count, what.index,
                                      lanes, lane_count, &heard);
    le_pr_heard_close(&heard);
    for (int32_t l = 0; lanes != NULL && l < lane_count; ++l) {
      le_pr_channel_close(&lanes[l]);
    }
    free(lanes);
  }
  free(log);
  free(text);
  free(arena.nodes);
  free(spec_arena.nodes);
  /* What a stop left unread is no fault of the take. */
  if (status != LE_OK &&
      !atomic_load_explicit(&r->running, memory_order_acquire)) {
    return LE_ERR_NOT_READY;
  }
  return status;
}

static void le_pr_remake_main(le_perf_render* r) {
  le_platform_name_thread("segno-remake");
  le_flush_denormals();
#if defined(__linux__)
  /* Behind the screen; the audio thread is ahead of both. */
  setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
#endif
  const int32_t result = le_pr_remake(r);
  if (result != LE_OK) {
    /* Its frames went with the file. */
    atomic_store_explicit(&r->frames, 0, memory_order_release);
  }
  atomic_store_explicit(&r->result, result, memory_order_relaxed);
  atomic_store_explicit(&r->done, 1, memory_order_release);
}

static void le_pr_worker_main(void* arg) {
  le_perf_render* r = (le_perf_render*)arg;
  if (r->spec != NULL) {
    le_pr_remake_main(r);
    return;
  }
  le_platform_name_thread("segno-render");
  le_flush_denormals(); /* stems round as the callback does */

  char* text = NULL;
  le_json_value* root = NULL;
  le_json_arena arena = {0};
  le_pr_manifest manifest = {0};
  int32_t status =
      le_pr_load_manifest(r->capture_dir, &text, &arena, &root, &manifest);
  const int loaded = status == LE_OK;

  le_pr_log_entry* log = NULL;
  int log_count = loaded ? le_pr_load_log(r->capture_dir, &log) : 0;
  /* The master-phase anchor comes from the log's PERF_ARMED fact (#262), not
   * the manifest JSON — fill it now that both are loaded. */
  if (loaded) le_pr_fill_perf_armed(log, log_count, &manifest);

  int32_t channels[LE_MAX_TRACKS];
  const int channel_count =
      loaded ? le_pr_collect_channels(&manifest, log, log_count, channels, LE_MAX_TRACKS) : 0;
  /* Every lane of every channel (#1824), lane 0 first. */
  int32_t lane_counts[LE_MAX_TRACKS];
  int run_count = 0;
  for (int i = 0; i < channel_count; ++i) {
    lane_counts[i] = le_pr_channel_lanes(&manifest, channels[i]);
    run_count += lane_counts[i];
  }

  /* Every lane renders together, a block at a time (#1747): its stems are
   * written as they go and its contribution is summed into the master block
   * before the capture bus's output stages run over it — mirrors
   * mix_tracks_frame's additive per-lane sum feeding output_bus_frame. */
  le_pr_channel_run* runs =
      run_count > 0
          ? (le_pr_channel_run*)calloc((size_t)run_count,
                                       sizeof(le_pr_channel_run))
          : NULL;
  le_pr_heard_run heard[LE_MAX_TRACKS]; /* by channels[] */
  memset(heard, 0, sizeof(heard));
  float* master_buf =
      runs != NULL
          ? (float*)malloc((size_t)LE_PR_BLOCK_FRAMES * 2 * sizeof(float))
          : NULL;

  /* A render that cannot allocate its state is a failed render, not an
   * empty one: no track would say so. */
  if (run_count > 0 && (runs == NULL || master_buf == NULL)) {
    status = LE_ERR_DEVICE;
  }
  if (runs != NULL && master_buf != NULL) {
    char dry_dir[LE_PR_FULL_PATH_MAX];
    snprintf(dry_dir, sizeof(dry_dir), "%s/stems/dry", r->capture_dir);
    le_pr_mkdir_recursive(dry_dir);
    char wet_dir[LE_PR_FULL_PATH_MAX];
    snprintf(wet_dir, sizeof(wet_dir), "%s/stems/wet", r->capture_dir);
    le_pr_mkdir_recursive(wet_dir);
    /* A new directory's entry is durable once its parent is synced: on a
     * vfat stick it is otherwise written back about 30 s later, and a stick
     * pulled before that loses the stems with it (#1801). Each stem's own
     * publication syncs dry/, wet/ or heard/. */
    char heard_dir[LE_PR_FULL_PATH_MAX];
    snprintf(heard_dir, sizeof(heard_dir), "%s/stems/heard", r->capture_dir);
    for (int i = 0; i < channel_count; ++i) {
      if (!le_pr_has_track_stage(&manifest, log, log_count, channels[i])) {
        continue;
      }
      le_pr_mkdir_recursive(heard_dir);
      break;
    }
    char stems_dir[LE_PR_FULL_PATH_MAX];
    snprintf(stems_dir, sizeof(stems_dir), "%s/stems", r->capture_dir);
    le_fs_sync_dir(stems_dir);
    le_fs_sync_dir(r->capture_dir);

    /* A render that brings what an earlier one could not write leaves what
     * that one did write, so that it needs no room for it again. */
    const le_pr_stem_index earlier = le_pr_read_stem_index(r->capture_dir);
    const int same = earlier.renderer == LE_PR_RENDERER;
    const int kept = same && earlier.partial;
    /* A cancel joins this thread, on the one that draws the screen: nothing
     * more is loaded, and no further stem is sealed. */
    manifest.running = &r->running;
    for (int i = 0, k = 0; i < channel_count; ++i) {
      if (le_pr_cancelled(r)) break;
      for (int32_t l = 0; l < lane_counts[i]; ++l, ++k) {
        if (le_pr_cancelled(r)) break;
        le_pr_channel_open(&runs[k], r->capture_dir, dry_dir, wet_dir,
                           &manifest, log, log_count, channels[i], l, kept);
      }
      char heard_path[LE_PR_FULL_PATH_MAX];
      snprintf(heard_path, sizeof(heard_path), "%s/stems/heard/track%d.wav",
               r->capture_dir, channels[i]);
      le_pr_heard_open(&heard[i], heard_path, &manifest, log, log_count,
                       channels[i], kept);
    }

    const uint64_t total = manifest.capture_frames;
    const uint32_t pair_mask =
        (manifest.capture_mask >> (2 * manifest.arm_capture_bus)) & 3u;
    const int master_channels = pair_mask == 3 ? 2 : 1;
    const int side = pair_mask == 2 ? 1 : 0;
    /* A master past the 32-bit WAV sizes (a stereo master over 3 h 6 min at
     * 48 kHz) cannot be sealed: it is not rendered, rather than rendered for
     * hours and thrown away, and the stems stand as they are. A take the
     * drain stopped at its longest length always fits (le_wav_max_frames is
     * tighter), and so does one an earlier build stopped at the RIFF limit,
     * whose master a re-render must not lose. */
    const int master_fits = total <= le_wav_sealable_frames(master_channels);
    /* One whose output chain does not read cannot be made either. */
    const int master_wanted =
        manifest.rebuilds_master && master_fits &&
        le_json_length(le_json_get(manifest.arm_output, "outputEffects")) <=
            LE_FX_MAX;
    le_pr_master_run* master =
        manifest.rebuilds_master ? le_pr_master_open(&manifest, log, log_count)
                                 : NULL;
    le_pr_stem_file master_file = {0};
    char master_path[LE_PR_FULL_PATH_MAX];
    snprintf(master_path, sizeof(master_path), "%s/master.wav", wet_dir);
    /* An output chain that could not be set up fails the master from the
     * start: it is not rendered only to be thrown away. */
    if (master != NULL && master->ok && master_fits) {
      /* An earlier one stays when a lane is gone, which it may hold, and when
       * the render brings other stems: none is written without a lane that
       * another render can bring. */
      int keep_master = kept && !earlier.final;
      for (int i = 0; i < run_count; ++i) keep_master |= same && runs[i].gone;
      le_pr_stem_begin(&master_file, master_path, &manifest, master_channels,
                       keep_master);
    }

    int cancelled = le_pr_cancelled(r);
    for (uint64_t f0 = 0; f0 < total;) {
      if (!atomic_load_explicit(&r->running, memory_order_acquire)) {
        cancelled = 1;
        break;
      }
      const int32_t n = total - f0 < LE_PR_BLOCK_FRAMES
                            ? (int32_t)(total - f0)
                            : LE_PR_BLOCK_FRAMES;
      memset(master_buf, 0, (size_t)n * 2 * sizeof(float));
      for (int i = 0; i < channel_count; ++i) {
        if (heard[i].ok) le_pr_heard_begin(&heard[i], n);
      }
      for (int i = 0, k = 0; i < run_count; ++i) {
        le_pr_channel_run* c = &runs[i];
        while (channels[k] != c->channel) ++k; /* its track's place */
        le_pr_channel_render(c, &manifest, log, log_count, f0, n,
                             heard[k].ok ? &heard[k].feed : NULL);
        /* A track that lacks a lane is not as it was heard. */
        if (c->wet == NULL) le_pr_heard_fail(&heard[k]);
        /* A master that lacks a lane cannot be told from a whole one: there
         * is none, unless no render can bring the lane. */
        if (!c->ok && !c->gone) le_pr_stem_drop(&master_file);
        if (!c->in_master || !c->ok) continue;
        for (int32_t j = 0; j < n; ++j) {
          master_buf[2*j] += c->routed_buf[2*j];
          master_buf[2*j+1] += c->routed_buf[2*j+1];
        }
      }
      for (int i = 0; i < channel_count; ++i) {
        if (heard[i].ok) {
          le_pr_heard_render(&heard[i], &manifest, log, log_count, f0, n);
        }
      }
      if (master_file.open) {
        le_pr_master_render(master, &manifest, log, log_count, f0, n,
                            master_buf);
        if (!master->ok) le_pr_stem_drop(&master_file); /* see the seal */
      }
      if (master_file.open) {
        if (master_channels == 1) {
          for (int32_t j = 0; j < n; ++j) master_buf[j] = master_buf[2*j+side];
        }
        if (!le_wav_append(&master_file.w, master_buf, (uint64_t)n)) {
          le_pr_stem_drop(&master_file);
        }
      }
      f0 += (uint64_t)n;
      atomic_store_explicit(&r->progress_pct, (int)(f0 * 100 / total),
                            memory_order_relaxed);
      (void)le_pr_stopped(r, 1);
    }

    for (int i = 0, k = 0; i < run_count && !cancelled; ++i) {
      cancelled = le_pr_stopped(r, 2 + i);
      if (cancelled) break;
      le_pr_channel_run* c = &runs[i];
      while (channels[k] != c->channel) ++k; /* its track's place */
      le_pr_channel_seal(c);
      if (!c->ok && !c->gone) le_pr_stem_drop(&master_file);
      heard[k].gone |= c->gone;
      le_pr_stem_find(&c->dry_file, c->dry_path, &manifest, 1, same);
      le_pr_stem_find(&c->wet_file, c->wet_path, &manifest, 1, same);
    }
    for (int i = 0; i < channel_count && !cancelled; ++i) {
      cancelled = le_pr_cancelled(r);
      le_pr_heard_run* h = &heard[i];
      if (cancelled || !h->wanted) continue;
      if (h->file.open && !le_pr_stem_seal(&h->file)) h->ok = 0;
      le_pr_stem_find(&h->file, h->path, &manifest, 2, same);
    }
    if (!cancelled) cancelled = le_pr_cancelled(r);
    if (!cancelled) {
      le_pr_stem_seal(&master_file);
      if (manifest.rebuilds_master) {
        le_pr_stem_find(&master_file, master_path, &manifest, master_channels,
                        same);
      }
      const int indexed =
          le_pr_write_stem_index(r->capture_dir, runs, run_count, heard,
                                 channel_count, master_wanted ? &master_file : NULL,
                                 earlier.renderer);
      /* Only behind an index that does not name them. Also removes the master
       * an earlier build rebuilt for a take that has none (#1855). */
      for (int i = 0; indexed && i < run_count; ++i) {
        le_pr_stem_settle(&runs[i].dry_file, runs[i].dry_path);
        le_pr_stem_settle(&runs[i].wet_file, runs[i].wet_path);
      }
      for (int i = 0; indexed && i < channel_count; ++i) {
        le_pr_stem_settle(&heard[i].file, heard[i].path);
      }
      if (indexed) le_pr_stem_settle(&master_file, master_path);
      /* A track succeeds when every one of its lanes does, its heard stem
       * where it has one, and the index names them. */
      for (int i = 0, k = 0; i < channel_count; ++i) {
        int ok = indexed && (!heard[i].wanted || heard[i].ok);
        for (int32_t l = 0; l < lane_counts[i]; ++l, ++k) ok &= runs[k].ok;
        const int index =
            atomic_load_explicit(&r->track_count, memory_order_relaxed);
        atomic_store_explicit(&r->results[index].channel, channels[i],
                              memory_order_relaxed);
        atomic_store_explicit(&r->results[index].succeeded, ok ? 1 : 0,
                              memory_order_release);
        atomic_store_explicit(&r->track_count, index + 1,
                              memory_order_release);
      }
      /* The output stages that could not be replayed (a chain that does not
       * read, a slot that could not be prepared) fail the render, as they
       * did: no master, and every track reported failed. A master that only
       * could not be written is left out and the stems stand. */
      const int master_rendered =
          !manifest.rebuilds_master || (master != NULL && master->ok);
      if (!master_rendered) {
        for (int i = 0; i < channel_count; ++i)
          atomic_store_explicit(&r->results[i].succeeded, 0,
                                memory_order_release);
      }
    }
    /* Cancelled, or the master failed: nothing partial stays on disk. Stems
     * sealed before a cancel are whole, and no index names them yet. */
    le_pr_stem_drop(&master_file);
    le_pr_master_close(master);
    for (int i = 0; i < run_count; ++i) le_pr_channel_close(&runs[i]);
    for (int i = 0; i < channel_count; ++i) le_pr_heard_close(&heard[i]);
  } else if (loaded && run_count == 0) {
    /* A take with no looper track has no stems, and its index says so: a
     * reader tells it from a take that was never rendered. */
    char stems_dir[LE_PR_FULL_PATH_MAX];
    snprintf(stems_dir, sizeof(stems_dir), "%s/stems", r->capture_dir);
    le_pr_mkdir_recursive(stems_dir);
    if (!le_pr_write_stem_index(r->capture_dir, NULL, 0, NULL, 0, NULL, 0)) {
      status = LE_ERR_DEVICE;
    }
  }

  free(master_buf);
  free(runs);
  free(log);
  free(text);
  free(arena.nodes);

  /* An unusable manifest is a failed render, not a valid empty one: publish
   * the terminal status before `done`, whose release orders it for pollers. */
  atomic_store_explicit(&r->result, status, memory_order_relaxed);
  atomic_store_explicit(&r->progress_pct, 100, memory_order_relaxed);
  atomic_store_explicit(&r->done, 1, memory_order_release);
}


/* ---- public ABI ---- */

int32_t le_perf_render_begin(le_engine* engine, const char* capture_dir) {
  if (engine == NULL || capture_dir == NULL || capture_dir[0] == '\0') {
    return LE_ERR_INVALID;
  }
  if (engine->perf_render != NULL &&
      !atomic_load_explicit(&engine->perf_render->done, memory_order_acquire)) {
    return LE_ERR_ALREADY_RUNNING;
  }
  if (engine->perf_render != NULL) {
    /* A finished-but-unreaped session from a prior render: join and free it
     * before starting a new one (mirrors le_perf_drain's reaping). */
    le_pr_thread_join(engine->perf_render->thread);
    free(engine->perf_render);
    engine->perf_render = NULL;
  }

  le_perf_render* r = (le_perf_render*)calloc(1, sizeof(le_perf_render));
  if (r == NULL) return LE_ERR_DEVICE;
  r->engine = engine;
  snprintf(r->capture_dir, sizeof(r->capture_dir), "%s", capture_dir);
  atomic_store_explicit(&r->running, 1, memory_order_relaxed);
  atomic_store_explicit(&r->done, 0, memory_order_relaxed);
  atomic_store_explicit(&r->progress_pct, 0, memory_order_relaxed);
  atomic_store_explicit(&r->track_count, 0, memory_order_relaxed);

  if (!le_pr_thread_start(&r->thread, r)) {
    free(r);
    return LE_ERR_DEVICE;
  }

  engine->perf_render = r;
  return LE_OK;
}

int32_t le_perf_render_poll(le_engine* engine, int32_t* done,
                            int32_t* progress_pct, int32_t* track_count) {
  if (engine == NULL) return LE_ERR_INVALID;
  le_perf_render* r = engine->perf_render;
  if (r == NULL) {
    if (done != NULL) *done = 1;
    if (progress_pct != NULL) *progress_pct = 100;
    if (track_count != NULL) *track_count = 0;
    return LE_OK;
  }
  const int finished = atomic_load_explicit(&r->done, memory_order_acquire);
  if (done != NULL) *done = finished;
  if (progress_pct != NULL) {
    *progress_pct = atomic_load_explicit(&r->progress_pct, memory_order_relaxed);
  }
  if (track_count != NULL) {
    *track_count = atomic_load_explicit(&r->track_count, memory_order_acquire);
  }
  return finished ? atomic_load_explicit(&r->result, memory_order_relaxed)
                  : LE_OK;
}

int32_t le_perf_render_track_status(le_engine* engine, int32_t index,
                                    int32_t* channel, int32_t* succeeded) {
  if (engine == NULL || index < 0) return LE_ERR_INVALID;
  le_perf_render* r = engine->perf_render;
  if (r == NULL || index >= atomic_load_explicit(&r->track_count,
                                                 memory_order_acquire)) {
    return LE_ERR_INVALID;
  }
  if (channel != NULL) {
    *channel = atomic_load_explicit(&r->results[index].channel,
                                    memory_order_relaxed);
  }
  if (succeeded != NULL) {
    *succeeded = atomic_load_explicit(&r->results[index].succeeded,
                                      memory_order_acquire);
  }
  return LE_OK;
}

int32_t le_perf_render_cancel(le_engine* engine) {
  if (engine == NULL) return LE_ERR_INVALID;
  le_perf_render* r = engine->perf_render;
  if (r == NULL) return LE_OK;
  atomic_store_explicit(&r->running, 0, memory_order_release);
  le_pr_thread_join(r->thread);
  free(r);
  engine->perf_render = NULL;
  return LE_OK;
}

/* ---- le_perf_remake_* ---- */

int32_t le_perf_remake_begin(le_engine* engine, const char* capture_dir,
                             const char* spec, const char* out) {
  if (engine == NULL || capture_dir == NULL || capture_dir[0] == '\0' ||
      spec == NULL || out == NULL || out[0] == '\0' ||
      strlen(capture_dir) >= LE_PR_PATH_MAX || strlen(out) >= LE_PR_PATH_MAX) {
    return LE_ERR_INVALID;
  }
  if (engine->perf_remake != NULL) {
    if (!atomic_load_explicit(&engine->perf_remake->done,
                              memory_order_acquire)) {
      return LE_ERR_ALREADY_RUNNING;
    }
    le_perf_remake_shutdown(engine);
  }
  le_perf_render* r = (le_perf_render*)calloc(1, sizeof(le_perf_render));
  if (r == NULL) return LE_ERR_DEVICE;
  r->engine = engine;
  snprintf(r->capture_dir, sizeof(r->capture_dir), "%s", capture_dir);
  snprintf(r->out, sizeof(r->out), "%s", out);
  const size_t bytes = strlen(spec) + 1;
  r->spec = (char*)malloc(bytes);
  if (r->spec != NULL) memcpy(r->spec, spec, bytes);
  remove(r->out); /* an earlier one is not this one's result */
  atomic_store_explicit(&r->running, 1, memory_order_relaxed);
  if (r->spec == NULL || !le_pr_thread_start(&r->thread, r)) {
    free(r->spec);
    free(r);
    return LE_ERR_DEVICE;
  }
  engine->perf_remake = r;
  return LE_OK;
}

int32_t le_perf_remake_poll(le_engine* engine, int32_t* done,
                            uint64_t* frames) {
  if (engine == NULL) return LE_ERR_INVALID;
  le_perf_render* r = engine->perf_remake;
  const int finished =
      r == NULL || atomic_load_explicit(&r->done, memory_order_acquire);
  if (done != NULL) *done = finished;
  if (frames != NULL) {
    *frames = r != NULL
                  ? atomic_load_explicit(&r->frames, memory_order_acquire)
                  : 0;
  }
  return r != NULL && finished
             ? atomic_load_explicit(&r->result, memory_order_relaxed)
             : LE_OK;
}

int32_t le_perf_remake_cancel(le_engine* engine) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (engine->perf_remake != NULL) {
    atomic_store_explicit(&engine->perf_remake->running, 0,
                          memory_order_release);
  }
  return LE_OK;
}

void le_perf_remake_shutdown(le_engine* engine) {
  if (engine->perf_remake == NULL) return;
  le_perf_remake_cancel(engine);
  le_pr_thread_join(engine->perf_remake->thread);
  free(engine->perf_remake->spec);
  free(engine->perf_remake);
  engine->perf_remake = NULL;
}
