/* The C library's rand() as glibc makes it (TYPE_3): an additive feedback
 * generator of degree 31, separation 3, its first 310 words dropped. The
 * Looper X's vinyl and degrade draw from it (SEG-130); each instance here
 * holds its own, seeded by the engine per slot (le_fx_kind_rand_seed). */
#ifndef ENGINE_FX_LX_RAND_H
#define ENGINE_FX_LX_RAND_H

#include <stdint.h>

/* The last 34 words of the sequence, [i] the oldest. */
typedef struct le_lx_rand {
  int32_t r[34];
  int32_t i;
} le_lx_rand;

/* The next word, w[n] = w[n - 31] + w[n - 3], and rand()'s value: its top
 * 31 bits. */
static inline int32_t le_lx_rand_next(le_lx_rand* g) {
  const int32_t k = g->i;
  const uint32_t w = (uint32_t)g->r[(k + 3) % 34] + (uint32_t)g->r[(k + 31) % 34];
  g->r[k] = (int32_t)w;
  g->i = (k + 1) % 34;
  return (int32_t)(w >> 1);
}

/* A seed le_lx_srand takes as glibc's srand() does, from any 32-bit
 * value: [s] mod 2^31 - 1, 0 as 1. */
static inline uint32_t le_lx_rand_seed(uint32_t s) {
  s %= 2147483647u;
  return s == 0u ? 1u : s;
}

/* srand(seed), 0 taken as 1: 31 words of 16807 x mod 2^31 - 1, the first
 * three again, then 310 words dropped. */
static inline void le_lx_srand(le_lx_rand* g, uint32_t seed) {
  g->r[0] = seed == 0u ? 1 : (int32_t)seed;
  for (int i = 1; i < 31; ++i) {
    int64_t v = (16807LL * g->r[i - 1]) % 2147483647LL;
    if (v < 0) v += 2147483647LL;
    g->r[i] = (int32_t)v;
  }
  for (int i = 31; i < 34; ++i) g->r[i] = g->r[i - 31];
  g->i = 0;
  for (int i = 0; i < 310; ++i) (void)le_lx_rand_next(g);
}

#endif
