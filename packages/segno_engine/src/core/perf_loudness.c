/* perf_loudness.c — see perf_loudness.h. Begin, poll, cancel and shutdown are
 * called on the control thread, the only one that touches
 * engine->perf_loudness. */
#include "perf_loudness.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "engine_fx.h"       /* le_flush_denormals */
#include "engine_platform.h" /* le_platform_name_thread */
#include "engine_private.h"
#include "engine_wav.h"
#include "loudness.h"
#include "segno_engine_api.h"

#if defined(_WIN32)
#include <direct.h>
#include <windows.h>
#else
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>
#endif
#if defined(__linux__)
#include <sys/resource.h>
#include <sys/syscall.h>
#endif

enum {
  LE_PL_PATH_MAX = 1024,
  LE_PL_BLOCK_FRAMES = 16384, /* a cancel is seen this often */
  /* The copy is put on the disk as it is written, so that a recording that
   * starts next never waits for more of it than this to be written out. */
  LE_PL_SYNC_FRAMES = 4 * 1024 * 1024,
};

struct le_perf_loudness {
#if defined(_WIN32)
  HANDLE thread;
#else
  pthread_t thread;
#endif
  _Atomic int cancelled;
  _Atomic int done;
  int32_t result; /* read once done */

  char* dir;
  char** files; /* the parts of the main recording, in order */
  int32_t count;
};

/* ---- the worker ---- */

typedef struct le_pl_work {
  const le_perf_loudness* p;
  int32_t sample_rate, channels; /* 0 until the first part is read */
  float in[2 * LE_PL_BLOCK_FRAMES];
  float out[2 * LE_PL_BLOCK_FRAMES];

  /* The copy being written. */
  int32_t part;
  uint64_t left;     /* frames the part still lacks */
  uint64_t unsynced; /* frames written since the last sync */
  le_wav_writer w;
} le_pl_work;

static int pl_path(char* out, const char* dir, const char* folder,
                   const char* file) {
  const int n = snprintf(out, LE_PL_PATH_MAX, "%s%s%s%s", dir, folder,
                         file[0] != '\0' ? "/" : "", file);
  return n > 0 && n < LE_PL_PATH_MAX;
}

#define LE_PL_UNFINISHED "/" LE_PERF_LISTENING_DIR ".part"

/* Opens part `i` of the recording. All of them have one format. */
static int pl_open_part(le_pl_work* k, int32_t i, le_wav_reader* r) {
  char path[LE_PL_PATH_MAX];
  if (!pl_path(path, k->p->dir, "", k->p->files[i]) ||
      !le_wav_open_reader(r, path)) {
    return 0;
  }
  if (k->channels == 0) {
    k->sample_rate = r->sample_rate;
    k->channels = r->channels;
  }
  if (r->sample_rate == k->sample_rate && r->channels == k->channels &&
      r->channels <= 2) {
    return 1;
  }
  fclose(r->file);
  return 0;
}

/* Starts the copy of the next part. */
static int pl_next_copy(le_pl_work* k) {
  char path[LE_PL_PATH_MAX];
  le_wav_reader r;
  if (!pl_open_part(k, k->part, &r)) return 0;
  k->left = r.frames;
  fclose(r.file);
  k->unsynced = 0;
  return pl_path(path, k->p->dir, LE_PL_UNFINISHED, k->p->files[k->part]) &&
         le_wav_open_pcm24(&k->w, path, k->sample_rate, k->channels);
}

/* Writes `frames` more of the copy, across its parts. */
static int pl_write(le_pl_work* k, const float* out, uint64_t frames) {
  while (k->part < k->p->count) {
    const uint64_t now = frames < k->left ? frames : k->left;
    if (!le_wav_append(&k->w, out, now)) return 0;
    out += now * (uint64_t)k->channels;
    frames -= now;
    k->left -= now;
    k->unsynced += now;
    if (k->left > 0) {
      if (k->unsynced < LE_PL_SYNC_FRAMES) return 1;
      k->unsynced = 0;
      return le_wav_sync(&k->w);
    }
    if (!le_wav_seal(&k->w, 1)) return 0;
    k->part++;
    if (k->part < k->p->count && !pl_next_copy(k)) return 0;
  }
  return 1; /* past the end there is only the limiter's own silence */
}

/* Reads the whole recording into the meter, or through the limiter into the
 * copy: one of the two is NULL. */
static int32_t pl_pass(le_pl_work* k, le_loud_meter* meter,
                       le_loud_limiter* limiter) {
  for (int32_t i = 0; i < k->p->count; ++i) {
    le_wav_reader r;
    if (!pl_open_part(k, i, &r)) return LE_ERR_INVALID;
    int32_t result = LE_OK;
    while (r.frames > 0 && result == LE_OK) {
      const int32_t n = r.frames < LE_PL_BLOCK_FRAMES ? (int32_t)r.frames
                                                      : LE_PL_BLOCK_FRAMES;
      if (atomic_load_explicit(&k->p->cancelled, memory_order_relaxed)) {
        result = LE_ERR_NOT_READY;
      } else if (fread(k->in, sizeof(float) * (size_t)k->channels, (size_t)n,
                       r.file) != (size_t)n) {
        result = LE_ERR_INVALID;
      } else if (meter != NULL) {
        le_loud_meter_push(meter, k->in, n);
      } else {
        const int32_t ready = le_loud_limiter_push(limiter, k->in, n, k->out);
        if (!pl_write(k, k->out, (uint64_t)ready)) result = LE_ERR_DEVICE;
      }
      r.frames -= (uint64_t)n;
    }
    fclose(r.file);
    if (result != LE_OK) return result;
  }
  return LE_OK;
}

static int32_t pl_measure(le_pl_work* k, double* gain) {
  le_wav_reader first;
  if (!pl_open_part(k, 0, &first)) return LE_ERR_INVALID;
  fclose(first.file);
  le_loud_meter* meter = le_loud_meter_new(k->sample_rate, k->channels);
  if (meter == NULL) return LE_ERR_DEVICE;
  const int32_t result = pl_pass(k, meter, NULL);
  if (result == LE_OK) *gain = le_loud_meter_gain(meter);
  le_loud_meter_free(meter);
  return result;
}

static int32_t pl_write_copy(le_pl_work* k, double gain) {
  le_loud_limiter* limiter =
      le_loud_limiter_new(k->sample_rate, k->channels, gain);
  if (limiter == NULL) return LE_ERR_DEVICE;
  int32_t result = pl_next_copy(k) ? pl_pass(k, NULL, limiter) : LE_ERR_DEVICE;
  while (result == LE_OK && k->part < k->p->count) {
    /* The last frames, still in the lookahead. */
    const int32_t ready = le_loud_limiter_push(limiter, NULL, 1024, k->out);
    if (!pl_write(k, k->out, (uint64_t)ready)) result = LE_ERR_DEVICE;
  }
  le_wav_abandon(&k->w);
  le_loud_limiter_free(limiter);
  return result;
}

/* Gives the finished folder its name, which is what makes it a copy: a power
 * cut before this leaves a folder nobody reads. */
static int32_t pl_publish(const char* dir, const char* unfinished) {
  char finished[LE_PL_PATH_MAX];
  if (!pl_path(finished, dir, "/" LE_PERF_LISTENING_DIR, "")) {
    return LE_ERR_INVALID;
  }
  if (le_fs_sync_dir(unfinished) != LE_OK ||
      rename(unfinished, finished) != 0) {
    return LE_ERR_DEVICE;
  }
  (void)le_fs_sync_dir(dir); /* it is in place, on the disk now or later */
  return LE_OK;
}

static void pl_remove_unfinished(const le_perf_loudness* p,
                                 const char* unfinished) {
  char path[LE_PL_PATH_MAX];
  for (int32_t i = 0; i < p->count; ++i) {
    if (pl_path(path, p->dir, LE_PL_UNFINISHED, p->files[i])) remove(path);
  }
#if defined(_WIN32)
  _rmdir(unfinished);
#else
  rmdir(unfinished);
#endif
}

static int32_t pl_run(const le_perf_loudness* p) {
  char unfinished[LE_PL_PATH_MAX];
  if (!pl_path(unfinished, p->dir, LE_PL_UNFINISHED, "")) return LE_ERR_INVALID;
  le_pl_work* k = (le_pl_work*)calloc(1, sizeof(*k));
  if (k == NULL) return LE_ERR_DEVICE;
  k->p = p;
  double gain = 1.0;
  int32_t result = pl_measure(k, &gain);
  if (result == LE_OK) {
#if defined(_WIN32)
    const int made = _mkdir(unfinished) == 0 || errno == EEXIST;
#else
    const int made = mkdir(unfinished, 0755) == 0 || errno == EEXIST;
#endif
    result = made ? pl_write_copy(k, gain) : LE_ERR_DEVICE;
    if (result == LE_OK) result = pl_publish(p->dir, unfinished);
    if (result != LE_OK) pl_remove_unfinished(p, unfinished);
  }
  free(k);
  return result;
}

static void pl_worker(le_perf_loudness* p) {
  le_platform_name_thread("segno-loudness");
  le_flush_denormals();
#if defined(__linux__)
  /* Behind the screen and the stems; the audio thread is ahead of both. */
  setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
#endif
  p->result = pl_run(p);
  atomic_store_explicit(&p->done, 1, memory_order_release);
}

#if defined(_WIN32)
static DWORD WINAPI pl_main(LPVOID arg) {
  pl_worker((le_perf_loudness*)arg);
  return 0;
}
static int pl_start(le_perf_loudness* p) {
  p->thread = CreateThread(NULL, 0, pl_main, p, 0, NULL);
  return p->thread != NULL;
}
static void pl_join(le_perf_loudness* p) {
  WaitForSingleObject(p->thread, INFINITE);
  CloseHandle(p->thread);
}
#else
static void* pl_main(void* arg) {
  pl_worker((le_perf_loudness*)arg);
  return NULL;
}
static int pl_start(le_perf_loudness* p) {
  return pthread_create(&p->thread, NULL, pl_main, p) == 0;
}
static void pl_join(le_perf_loudness* p) { pthread_join(p->thread, NULL); }
#endif

/* ---- the control thread ---- */

static char* pl_copy_text(const char* text) {
  const size_t n = strlen(text) + 1;
  char* copy = (char*)malloc(n);
  if (copy != NULL) memcpy(copy, text, n);
  return copy;
}

static void pl_free(le_perf_loudness* p) {
  if (p->files != NULL) {
    for (int32_t i = 0; i < p->count; ++i) free(p->files[i]);
  }
  free(p->files);
  free(p->dir);
  free(p);
}

static le_perf_loudness* pl_new(const char* dir, const char* const* files,
                                int32_t count) {
  le_perf_loudness* p = (le_perf_loudness*)calloc(1, sizeof(*p));
  if (p == NULL) return NULL;
  p->dir = pl_copy_text(dir);
  p->files = (char**)calloc((size_t)count, sizeof(char*));
  if (p->files != NULL) p->count = count;
  int ok = p->dir != NULL && p->files != NULL;
  for (int32_t i = 0; ok && i < count; ++i) {
    p->files[i] = pl_copy_text(files[i]);
    ok = p->files[i] != NULL;
  }
  if (ok) return p;
  pl_free(p);
  return NULL;
}

int32_t le_perf_loudness_begin(le_engine* engine, const char* dir,
                               const char* const* files, int32_t count) {
  if (engine == NULL || dir == NULL || dir[0] == '\0' || files == NULL ||
      count <= 0) {
    return LE_ERR_INVALID;
  }
  for (int32_t i = 0; i < count; ++i) {
    if (files[i] == NULL || files[i][0] == '\0' ||
        strpbrk(files[i], "/\\") != NULL) {
      return LE_ERR_INVALID;
    }
  }
  le_perf_loudness* last = engine->perf_loudness;
  if (last != NULL) {
    if (!atomic_load_explicit(&last->done, memory_order_acquire)) {
      return LE_ERR_ALREADY_RUNNING;
    }
    le_perf_loudness_shutdown(engine);
  }
  le_perf_loudness* p = pl_new(dir, files, count);
  if (p == NULL) return LE_ERR_DEVICE;
  if (!pl_start(p)) {
    pl_free(p);
    return LE_ERR_DEVICE;
  }
  engine->perf_loudness = p;
  return LE_OK;
}

int32_t le_perf_loudness_poll(le_engine* engine, int32_t* done) {
  if (engine == NULL) return LE_ERR_INVALID;
  const le_perf_loudness* p = engine->perf_loudness;
  const int finished =
      p == NULL || atomic_load_explicit(&p->done, memory_order_acquire);
  if (done != NULL) *done = finished;
  return p != NULL && finished ? p->result : LE_OK;
}

int32_t le_perf_loudness_cancel(le_engine* engine) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (engine->perf_loudness != NULL) {
    atomic_store_explicit(&engine->perf_loudness->cancelled, 1,
                          memory_order_relaxed);
  }
  return LE_OK;
}

void le_perf_loudness_shutdown(le_engine* engine) {
  if (engine->perf_loudness == NULL) return;
  le_perf_loudness_cancel(engine);
  pl_join(engine->perf_loudness);
  pl_free(engine->perf_loudness);
  engine->perf_loudness = NULL;
}
