/*
 * pad_samples.h — the samples a drum sampler's pads play (SEG-109), and
 * their way to the audio thread: the drum pads (impulse_voice.h) and the
 * one-sample drum sampler (drum_voice.h) each hold a le_pad_samples.
 *
 * The samples (le_pad_samples_begin, _add, _commit) are copied and
 * allocated on the thread that sets them, and the audio thread takes a
 * committed set with le_pad_samples_take. The audio thread never frees: a
 * set it let go is handed back and freed by the setter's next call
 * (le_pad_samples_collect is one that does no more).
 */
#ifndef SEGNO_PAD_SAMPLES_H
#define SEGNO_PAD_SAMPLES_H

#include <stdatomic.h>
#include <stdint.h>

#include "segno_engine_api.h" /* le_pad_sample_setting */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_PADS_MAX 8
/* zero frames kept after each channel's samples, so a reader that runs on
 * past the end reads silence */
#define LE_PAD_GUARD_FRAMES 4

/* One pad's sample: where it plays, the sample channel by channel, and its
 * markers (the frames its slices start at, the last one its end). */
typedef struct le_pad_sample {
  int32_t pad;
  double start, end; /* frames */
  int32_t frames, channels;
  int32_t rate;      /* the sample's rate, Hz */
  int32_t is16;      /* 16-bit samples: `i16`, else `f32` */
  const int16_t* i16[2]; /* frame 0 of each channel (the right = the left when mono) */
  const float* f32[2];
  const int32_t* markers;
  int32_t marker_count;
  void* samples; /* the allocation the channels live in; pads that play one
                  * sample have the same */
  void* mem;     /* the allocation the markers live in */
} le_pad_sample;

typedef struct le_pad_set {
  int32_t count;
  le_pad_sample samples[LE_PADS_MAX];
} le_pad_set;

/* Starts zeroed, as le_rt_alloc gives it. */
typedef struct le_pad_samples {
  le_pad_set* live;             /* audio thread: the set notes play */
  le_pad_set* old;              /* audio thread: the set fading voices still read */
  _Atomic(le_pad_set*) pending; /* setter -> audio: committed, not taken */
  _Atomic(le_pad_set*) retired; /* audio -> setter: let go, to free */
  le_pad_set* building;         /* setter: begun, not committed */
} le_pad_samples;

/* The setter's calls (le_engine_begin_pad_samples & co.): 0, or -1 on bad
 * arguments, -2 out of memory. */
int32_t le_pad_samples_begin(le_pad_samples* d);
int32_t le_pad_samples_add(le_pad_samples* d, const double* zone, const int16_t* int16,
                           const float* float32, int32_t frames, int32_t channels,
                           int32_t sample_rate, const int32_t* markers, int32_t marker_count);
/* Gives a pad the sample pad `of` has in the set being built. */
int32_t le_pad_samples_share(le_pad_samples* d, const double* zone, int32_t of,
                             const int32_t* markers, int32_t marker_count);
int32_t le_pad_samples_commit(le_pad_samples* d);
/* The setter, now and then: frees a set that the audio thread let go. */
void le_pad_samples_collect(le_pad_samples* d);
/* Frees every set, with no audio thread running (the engine's teardown). */
void le_pad_samples_free(le_pad_samples* d);

/* The audio thread's half: lets the old set go once no voice reads it
 * (`old_used` 0) and takes a committed one after that. Returns 1 when it
 * took one: the voices that sound then read the old set, and fade. */
int le_pad_samples_take(le_pad_samples* d, int old_used);
/* Whether `z` is one of the old set's samples. */
int le_pad_samples_in_old(const le_pad_samples* d, const le_pad_sample* z);
/* The sample of pad `pad`, or NULL when it has none. */
const le_pad_sample* le_pad_samples_of(const le_pad_samples* d, int32_t pad);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_PAD_SAMPLES_H */
