/*
 * pad_samples.c — the samples a drum sampler's pads play (pad_samples.h).
 */
#include "pad_samples.h"

#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

static void free_set(le_pad_set* s) {
  if (s == NULL) return;
  for (int32_t i = 0; i < s->count; ++i) free(s->samples[i].mem);
  free(s);
}

/* The setter frees a set the audio thread let go. */
static void collect(le_pad_samples* d) {
  free_set(atomic_exchange_explicit(&d->retired, NULL, memory_order_acq_rel));
}

int32_t le_pad_samples_begin(le_pad_samples* d) {
  if (d == NULL) return -1;
  collect(d);
  free_set(d->building);
  d->building = (le_pad_set*)calloc(1, sizeof(le_pad_set));
  return d->building != NULL ? 0 : -2;
}

int32_t le_pad_samples_add(le_pad_samples* d, const double* zone, const int16_t* int16,
                              const float* float32, int32_t frames, int32_t channels,
                              int32_t sample_rate, const int32_t* markers,
                              int32_t marker_count) {
  if (d == NULL || d->building == NULL || zone == NULL || (int16 == NULL) == (float32 == NULL) ||
      frames < 1 || frames > LE_SAMPLER_FRAMES_MAX || channels < 1 || channels > 2 ||
      sample_rate < 1 || sample_rate > 10000000 || marker_count < 0 ||
      marker_count > LE_SAMPLER_MARKERS_MAX || (marker_count > 0 && markers == NULL)) {
    return -1;
  }
  for (int32_t i = 0; i < LE_PAD_SAMPLE_SETTINGS; ++i) {
    if (!isfinite(zone[i])) return -1;
  }
  const double padf = zone[LE_PAD_SAMPLE_PAD];
  if (padf < 0.0 || padf > (double)(LE_PADS_MAX - 1) || padf != floor(padf)) return -1;
  for (int32_t i = 0; i < marker_count; ++i) {
    if (markers[i] < 0 || (i > 0 && markers[i] < markers[i - 1])) return -1;
  }
  const int32_t pad = (int32_t)padf;
  le_pad_set* s = d->building;
  le_pad_sample* z = NULL;
  for (int32_t i = 0; i < s->count && z == NULL; ++i) {
    if (s->samples[i].pad == pad) z = &s->samples[i];
  }
  if (z == NULL) z = &s->samples[s->count];
  const size_t span = (size_t)frames + LE_PAD_GUARD_FRAMES;
  const size_t elem = int16 != NULL ? sizeof(int16_t) : sizeof(float);
  const size_t data = span * (size_t)channels * elem;
  const size_t at = (data + 7u) & ~(size_t)7u;
  void* mem = calloc(1, at + (size_t)marker_count * sizeof(int32_t) + 1u);
  if (mem == NULL) return -2;
  if (z == &s->samples[s->count]) s->count++;
  else free(z->mem);
  memset(z, 0, sizeof(*z));
  z->pad = pad;
  z->start = zone[LE_PAD_SAMPLE_START];
  z->end = zone[LE_PAD_SAMPLE_END];
  z->frames = frames;
  z->channels = channels;
  z->rate = sample_rate;
  z->mem = mem;
  z->is16 = int16 != NULL;
  for (int32_t c = 0; c < 2; ++c) {
    const int32_t from = c < channels ? c : 0;
    if (z->is16) {
      int16_t* ch = (int16_t*)mem + span * (size_t)from;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = int16[(size_t)f * (size_t)channels + (size_t)c];
      }
      z->i16[c] = ch;
    } else {
      float* ch = (float*)mem + span * (size_t)from;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = float32[(size_t)f * (size_t)channels + (size_t)c];
      }
      z->f32[c] = ch;
    }
  }
  int32_t* m = (int32_t*)((char*)mem + at);
  if (marker_count > 0) memcpy(m, markers, (size_t)marker_count * sizeof(int32_t));
  z->markers = m;
  z->marker_count = marker_count;
  return 0;
}

int32_t le_pad_samples_commit(le_pad_samples* d) {
  if (d == NULL || d->building == NULL) return -1;
  collect(d);
  le_pad_set* s = d->building;
  d->building = NULL;
  /* a set committed before and not taken was never read: freed here */
  free_set(atomic_exchange_explicit(&d->pending, s, memory_order_acq_rel));
  return 0;
}

void le_pad_samples_free(le_pad_samples* d) {
  if (d == NULL) return;
  collect(d);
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
