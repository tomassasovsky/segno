/*
 * instrument_cost.h — what a part of the instruments takes, as it is measured
 * from one block to the next (SEG-341). Audio thread only.
 */
#ifndef SEGNO_INSTRUMENT_COST_H
#define SEGNO_INSTRUMENT_COST_H

#include <stdint.h>

#define LE_COST_WINDOW 16

/* A cost, measured once a block. It counts as the third largest of the last
 * LE_COST_WINDOW: two odd blocks change nothing, and a device that works in
 * steps of 1 ms and does nothing in some blocks counts as in the others. With
 * fewer than three it is not known, so one odd block at the start fades no
 * note either. */
typedef struct le_cost {
  float last[LE_COST_WINDOW];
  int32_t n, at;
  float ns; /* 0: not known yet */
} le_cost;

static inline void le_cost_put(le_cost* c, float ns) {
  c->last[c->at] = ns > 0.0f ? ns : 0.0f;
  c->at = (c->at + 1) % LE_COST_WINDOW;
  if (c->n < LE_COST_WINDOW) c->n++;
  float top[3] = {0.0f, 0.0f, 0.0f};
  for (int32_t i = 0; i < c->n; ++i) {
    float x = c->last[i];
    for (int32_t k = 0; k < 3; ++k) {
      if (x <= top[k]) continue;
      const float t = top[k];
      top[k] = x;
      x = t;
    }
  }
  c->ns = top[2]; /* 0 with fewer than three: not known */
}

#endif /* SEGNO_INSTRUMENT_COST_H */
