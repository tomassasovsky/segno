/*
 * engine_fx_sanitize.h — what every kernel's input passes through first.
 *
 * Shared by engine_fx.c and the kernel files whose per-sample entry points
 * the engine calls directly (engine_fx_lx_eq.c, engine_fx_lx_dynamics.c).
 */
#ifndef SEGNO_ENGINE_FX_SANITIZE_H
#define SEGNO_ENGINE_FX_SANITIZE_H

#include <math.h>

/* D-RT: bound a sample so it cannot poison a kernel's state, downstream
 * lanes or the master sum (a hosted plugin's output, a dynamics kind's
 * input): NaN and Inf map to 0, and denormals flush to 0. */
static inline float fx_sanitize(float x) {
  if (!isfinite(x)) return 0.0f;
  if (x < 1e-30f && x > -1e-30f) return 0.0f;
  return x;
}

#endif
