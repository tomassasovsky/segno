/* engine_quantize.h — Quantize (SEG-306): moves the hits inside a recorded
 * loop onto the beat. Three steps, each usable on its own:
 *
 *   le_quantize_find_hits   where the notes and hits of a stored loop start
 *   le_quantize_plan_moves  which stretches of the loop move, and how far
 *   le_quantize_render      the loop with those moves made
 *
 * A move carries an attack (or several that belong to one line) as it was
 * recorded, sample for sample; only the sound between two moves is stretched
 * or shortened, at the same pitch. The loop's length never changes.
 *
 * Every function is deterministic, holds no state and allocates what it needs
 * for the call. Never call them from the audio thread. */
#ifndef LE_ENGINE_QUANTIZE_H
#define LE_ENGINE_QUANTIZE_H

#include <stdint.h>

#include "segno_engine_api.h" /* le_quantize_note */

#ifdef __cplusplus
extern "C" {
#endif

/* What one render takes: every lane of a track and its recorded effects' two
 * sides. */
#define LE_QUANTIZE_MAX_CHANNELS 24

/* The lines a loop's hits move to. */
typedef struct le_quantize_grid {
  int32_t frames;      /* the loop's length */
  int32_t sample_rate;
  double beats;        /* denominator notes over the whole loop */
  int32_t ts_num;      /* the lines start again at every bar when the beats */
  int32_t ts_den;      /* make whole bars, and only at the loop's start else */
  int32_t note;        /* le_quantize_note */
  float amount;        /* 0 leaves every hit, 1 moves it all the way */
  int32_t cyclic;      /* 1: the end runs into the start. 0: played once, so a
                        * hit nearest the end stays where it is */
} le_quantize_grid;

typedef struct le_quantize_hit {
  int32_t at;  /* frame the sound starts to rise */
  float level; /* how strong the hit is, on a scale of its own */
} le_quantize_hit;

/* One stretch of the loop that keeps its samples: [src, src + len) is heard
 * at src + shift. In a cyclic loop src + len and src + shift may pass either
 * end. */
typedef struct le_quantize_move {
  int32_t src;
  int32_t len;
  int32_t shift;
} le_quantize_move;

#define LE_QUANTIZE_OK 0
#define LE_QUANTIZE_ERR_INVALID (-1)
#define LE_QUANTIZE_ERR_ALLOC (-2)

/* The most hits a loop of `frames` can hold: the capacity that never cuts
 * le_quantize_find_hits or le_quantize_plan_moves short. */
int32_t le_quantize_max_hits(int32_t frames, int32_t sample_rate);

/* Finds the hits in the sum of `channels` planes of `frames` frames, in
 * order. Returns how many (0 for a held sound or silence), or an error. */
int32_t le_quantize_find_hits(const float* const* in, int32_t channels,
                              int32_t frames, int32_t sample_rate,
                              int32_t cyclic, le_quantize_hit* out,
                              int32_t cap);

/* Turns hits into moves, ordered by src and never overlapping. Hits nearest
 * the same line, or so close that they belong to one note (a word's
 * consonants), make one move and keep their spacing. The strongest decides the
 * line, counted less the farther it was from one, so an accented off-beat never
 * takes the place of the hit on the beat; the first strong stroke of those
 * around it lands there, so a strum starts on the line. A hit more than a
 * quarter of the spacing from its line, with the drift of the whole loop
 * allowed for, was not meant for it: it moves in proportion between the moves
 * around it, and keeps its place. A move is cut short where the sound beside it
 * would end up under half or over twice its length. Returns how many moves, 0
 * when nothing moves, or an error. `cap` is that of the
 * hits plus 2. */
int32_t le_quantize_plan_moves(const le_quantize_grid* grid,
                               const le_quantize_hit* hits, int32_t n,
                               le_quantize_move* out, int32_t cap);

/* Where a hit found at frame `at` is heard once `moves` are made: 0 up to
 * `frames`. */
int32_t le_quantize_heard(const le_quantize_move* moves, int32_t n,
                          int32_t frames, int32_t at);

/* Renders `channels` planes with `moves` made. The planes are the inputs of
 * one track: every cut falls on the same frame in all of them, so they stay
 * in phase with each other. Between two moves the sound is read as recorded but
 * for a few cuts that drop or repeat a little of it, away from where something
 * starts to sound. No out[] plane may share memory with an in[] plane. With no
 * moves the output is the input. */
int32_t le_quantize_render(const float* const* in, int32_t channels,
                           int32_t frames, int32_t sample_rate, int32_t cyclic,
                           const le_quantize_move* moves, int32_t n,
                           float* const* out);

#ifdef __cplusplus
}
#endif

#endif /* LE_ENGINE_QUANTIZE_H */
