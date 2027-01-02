/*
 * pad_samples.c — the samples a drum sampler's pads play (pad_samples.h).
 */
#include "pad_samples.h"

#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include "rt_alloc.h"

/* Frees what `z`, which is not in `s`, has for itself: its sample too, unless a
 * pad of the set plays it. */
static void free_sample(const le_pad_set* s, const le_pad_sample* z) {
  free(z->mem);
  for (int32_t i = 0; i < s->count; ++i) {
    if (s->samples[i].samples == z->samples) return;
  }
  le_rt_free(z->samples);
}

static void free_set(le_pad_set* s) {
  if (s == NULL) return;
  while (s->count > 0) {
    const le_pad_sample z = s->samples[--s->count];
    free_sample(s, &z);
  }
  free(s);
}

void le_pad_samples_collect(le_pad_samples* d) {
  if (d == NULL) return;
  free_set(atomic_exchange_explicit(&d->retired, NULL, memory_order_acq_rel));
}

int32_t le_pad_samples_begin(le_pad_samples* d) {
  if (d == NULL) return -1;
  le_pad_samples_collect(d);
  free_set(d->building);
  d->building = (le_pad_set*)calloc(1, sizeof(le_pad_set));
  return d->building != NULL ? 0 : -2;
}

static int sample_valid(const double* zone, const int32_t* markers, int32_t marker_count) {
  if (marker_count < 0 || marker_count > LE_SAMPLER_MARKERS_MAX ||
      (marker_count > 0 && markers == NULL)) {
    return 0;
  }
  for (int32_t i = 0; i < LE_PAD_SAMPLE_SETTINGS; ++i) {
    if (!isfinite(zone[i])) return 0;
  }
  const double pad = zone[LE_PAD_SAMPLE_PAD];
  if (pad < 0.0 || pad > (double)(LE_PADS_MAX - 1) || pad != floor(pad)) return 0;
  for (int32_t i = 0; i < marker_count; ++i) {
    if (markers[i] < 0 || (i > 0 && markers[i] < markers[i - 1])) return 0;
  }
  return 1;
}

static le_pad_sample* of_pad(le_pad_set* s, int32_t pad) {
  for (int32_t i = 0; s != NULL && i < s->count; ++i) {
    if (s->samples[i].pad == pad) return &s->samples[i];
  }
  return NULL;
}

/* Gives a pad `sample`, which has its channels but no more, with its settings
 * and markers, in the place of the one it had. 0, or -2 out of memory. */
static int32_t give_pad(le_pad_set* s, le_pad_sample sample, const double* zone,
                        const int32_t* markers, int32_t marker_count) {
  void* mem = calloc((size_t)marker_count * sizeof(int32_t) + 1u, 1);
  if (mem == NULL) return -2;
  if (marker_count > 0) memcpy(mem, markers, (size_t)marker_count * sizeof(int32_t));
  sample.pad = (int32_t)zone[LE_PAD_SAMPLE_PAD];
  sample.start = zone[LE_PAD_SAMPLE_START];
  sample.end = zone[LE_PAD_SAMPLE_END];
  sample.markers = (const int32_t*)mem;
  sample.marker_count = marker_count;
  sample.mem = mem;
  le_pad_sample* had = of_pad(s, sample.pad);
  if (had == NULL) {
    s->samples[s->count++] = sample;
    return 0;
  }
  const le_pad_sample gone = *had;
  *had = sample;
  free_sample(s, &gone);
  return 0;
}

int32_t le_pad_samples_add(le_pad_samples* d, const double* zone, const int16_t* int16,
                              const float* float32, int32_t frames, int32_t channels,
                              int32_t sample_rate, const int32_t* markers,
                              int32_t marker_count) {
  if (d == NULL || d->building == NULL || zone == NULL || (int16 == NULL) == (float32 == NULL) ||
      frames < 1 || frames > LE_SAMPLER_FRAMES_MAX || channels < 1 || channels > 2 ||
      sample_rate < 1 || sample_rate > 10000000 ||
      !sample_valid(zone, markers, marker_count)) {
    return -1;
  }
  const size_t span = (size_t)frames + LE_PAD_GUARD_FRAMES;
  const size_t elem = int16 != NULL ? sizeof(int16_t) : sizeof(float);
  /* A mapping of its own goes back to the system at once. The heap can keep a
   * freed block, and a session's loops count on that memory (SEG-300). */
  void* samples = le_rt_alloc(span * (size_t)channels * elem);
  if (samples == NULL) return -2;
  le_pad_sample z = {.frames = frames, .channels = channels, .rate = sample_rate,
                     .is16 = int16 != NULL, .samples = samples};
  for (int32_t c = 0; c < 2; ++c) {
    const int32_t from = c < channels ? c : 0;
    if (z.is16) {
      int16_t* ch = (int16_t*)samples + span * (size_t)from;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = int16[(size_t)f * (size_t)channels + (size_t)c];
      }
      z.i16[c] = ch;
    } else {
      float* ch = (float*)samples + span * (size_t)from;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = float32[(size_t)f * (size_t)channels + (size_t)c];
      }
      z.f32[c] = ch;
    }
  }
  const int32_t result = give_pad(d->building, z, zone, markers, marker_count);
  if (result != 0) le_rt_free(samples);
  return result;
}

int32_t le_pad_samples_share(le_pad_samples* d, const double* zone, int32_t of,
                             const int32_t* markers, int32_t marker_count) {
  const le_pad_sample* z = d == NULL ? NULL : of_pad(d->building, of);
  if (z == NULL || zone == NULL || !sample_valid(zone, markers, marker_count)) return -1;
  return give_pad(d->building, *z, zone, markers, marker_count);
}

int32_t le_pad_samples_commit(le_pad_samples* d) {
  if (d == NULL || d->building == NULL) return -1;
  le_pad_samples_collect(d);
  le_pad_set* s = d->building;
  d->building = NULL;
  /* a set committed before and not taken was never read: freed here */
  free_set(atomic_exchange_explicit(&d->pending, s, memory_order_acq_rel));
  return 0;
}

void le_pad_samples_free(le_pad_samples* d) {
  if (d == NULL) return;
  le_pad_samples_collect(d);
  free_set(atomic_exchange_explicit(&d->pending, NULL, memory_order_acq_rel));
  free_set(d->building);
  free_set(d->live);
  free_set(d->old);
  d->building = d->live = d->old = NULL;
}

int le_pad_samples_take(le_pad_samples* d, int old_used) {
  if (d->old != NULL && !old_used &&
      atomic_load_explicit(&d->retired, memory_order_acquire) == NULL) {
    atomic_store_explicit(&d->retired, d->old, memory_order_release);
    d->old = NULL;
  }
  if (d->old != NULL) return 0;
  le_pad_set* p = atomic_exchange_explicit(&d->pending, NULL, memory_order_acq_rel);
  if (p == NULL) return 0;
  d->old = d->live;
  d->live = p;
  return 1;
}

int le_pad_samples_in_old(const le_pad_samples* d, const le_pad_sample* z) {
  return d->old != NULL && z >= d->old->samples && z < d->old->samples + LE_PADS_MAX;
}

const le_pad_sample* le_pad_samples_of(const le_pad_samples* d, int32_t pad) {
  const le_pad_set* s = d->live;
  for (int32_t i = 0; s != NULL && i < s->count; ++i) {
    if (s->samples[i].pad == pad) return &s->samples[i];
  }
  return NULL;
}
