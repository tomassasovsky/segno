/* The Looper X's Slicer (SEG-123): its setup, its knobs and its frame, the
 * float operations in a fixed order. Both channels read their own rings
 * at the same heads. */
#include "engine_fx_lx_slicer.h"

#include <math.h>
#include <string.h>

/* No fused multiply-adds: the kernel rounds every product, in a fixed
 * operation order, and a contracted build drifts off it an ulp at a
 * time. */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_slicer_tables.inc"

/* The list quantizer: round((N - 1) v), capped. */
static int le_lx_slice_index(float v, int n) {
  const int i = (int)((double)((float)(n - 1) * v) + 0.5);
  return i > n - 1 ? n - 1 : i < 0 ? 0 : i;
}

void le_lx_slicer_set(le_lx_slicer* s, int k, float v) {
  if (k < 0 || k >= LE_LX_SLICE_KNOBS) return;
  s->knob[k] = v;
  if (k == LE_LX_SLICE_STEP) {
    const int u = le_lx_slice_index(v, LE_LX_SLICE_STEP_N);
    s->triplet = u & 1;
    s->steps = s->triplet ? 6 : 8;
    s->cycle = LE_LX_SLICE_CYCLE[u / 2];
  } else if (k == LE_LX_SLICE_MIX) {
    s->dry_set = 1.0f - v * v;
    s->wet_set = v - v * v * 0.5f;
  } else {
    s->pattern = le_lx_slice_index(v, LE_LX_SLICE_PATTERN_N);
  }
}

double le_lx_slicer_letter(float v) {
  const int u = le_lx_slice_index(v, LE_LX_SLICE_STEP_N);
  return 2.0 * (double)LE_LX_SLICE_CYCLE[u / 2] / ((u & 1) ? 6.0 : 8.0);
}

void le_lx_slicer_tempo(le_lx_slicer* s, double bps) {
  const float spb = (float)(1.0 / bps);
  /* The step playing ends where its beat now falls: the frames left in it
   * follow the tempo, and the step goes on. */
  if (s->spb > 0.0f) s->left = s->left * (spb / s->spb);
  s->spb = spb;
}

void le_lx_slicer_init(le_lx_slicer* s, float sr, double bps, int32_t top,
                       float pattern, float step, float mix) {
  memset(s, 0, sizeof(*s));
  s->sr = sr;
  s->top = top;
  le_lx_slicer_tempo(s, bps);
  s->glide = (1.0f / sr) * 32.0f;
  s->w = 0;
  s->env = 1.0f;
  s->env_step = 0.0f;
  /* The first step fades in over 4 ms from the head before (the input,
   * read at 0 back), as every later one does. A fade rate of 0 left the
   * first step silent: the pedal's Slicer, made once at boot, never shows
   * it, but one that lands on a live slot would drop out for a step. */
  s->env_rate = 1.0f / (sr * 0.004f);
  s->gain_new = 1.0f;
  s->gain_old = 1.0f;
  le_lx_slicer_set(s, LE_LX_SLICE_PATTERN, pattern);
  le_lx_slicer_set(s, LE_LX_SLICE_STEP, step);
  le_lx_slicer_set(s, LE_LX_SLICE_MIX, mix);
  s->wet = s->wet_set;
  s->dry = s->dry_set;
}

void le_lx_slicer_resync(le_lx_slicer* s) { s->left = 0.0f; }

void le_lx_slicer_resync_faded(le_lx_slicer* s) {
  const float fade =
      s->env_step > 0.0f ? ceilf((1.0f - s->env) / s->env_step) : 0.0f;
  if (s->left > fade) s->left = fade;
}

void le_lx_slicer_rebeat(le_lx_slicer* s, double by) {
  s->spb = (float)((double)s->spb * by);
}

void le_lx_slicer_block(le_lx_slicer* s) {
  float dw = (s->wet_set - s->wet) * s->glide;
  if (fabsf(dw) < 9.999999974752427e-07f) {
    s->wet = s->wet_set;
    dw = 0.0f;
  }
  float dd = (s->dry_set - s->dry) * s->glide;
  if (fabsf(dd) < 9.999999974752427e-07f) {
    s->dry = s->dry_set;
    dd = 0.0f;
  }
  s->dw = dw;
  s->dd = dd;
}

/* What a head [hp] back from the newest frame [w] reads from [ring], at
 * gain [g] (doubled for the frames before the half-way point). */
static inline float le_lx_slice_read(const float* ring, int32_t top, int32_t w,
                                     float hp, float g) {
  const int k = (int)hp;
  const float fk = (float)k;
  int r = k + w;
  if (top < r) r = r - (top + 1);
  const float fr = hp - fk;
  const float a = ring[r];
  const float b = ring[r + 1];
  if (fr <= 0.5f) return (a + (b - a) * (fr + 0.25f)) * (g + g);
  const float q = (1.0f - hp) + fk;
  float y = b * 1.5f;
  y = y + (fr - 0.5f) * ring[r + 2];
  y = y + q * a;
  return y * g;
}

int le_lx_slicer_tick(le_lx_slicer* s, float* ring_l, float* ring_r,
                      double pos, double bps, int i, float* l, float* r) {
  const int32_t top = s->top;
  const float ftop = (float)top;
  const float x[2] = {*l, *r};
  int32_t w = s->w - 1;
  if (w < 0) {
    for (int k = 0; k < LE_LX_SLICE_GUARD; ++k) {
      ring_l[top + 1 + k] = ring_l[k];
      ring_r[top + 1 + k] = ring_r[k];
    }
    w = top;
  }
  s->w = w;
  ring_l[w] = x[0];
  ring_r[w] = x[1];
  float hp, env, acc, oldpos, dc;
  if (s->left < 0.1f) {
    /* A step boundary: where the beat is, and the step it starts. */
    const int32_t steps = s->steps;
    const float cyc = s->cycle;
    const float e0 = s->env_rate;
    const float off0 = s->off_new;
    const float acc0 = s->acc_new;
    const int32_t prevstep = s->step;
    const float cyc_frames = cyc * s->spb;
    s->env = 0.0f;
    s->env_step = e0;
    s->off_old = off0;
    s->rate_old = s->rate_new;
    s->gain_old = s->gain_new;
    s->acc_old = acc0;
    /* The beat read in float, as the pedal reads it (its captures match
     * only so): from 2048 beats to 6 to 12 frames. From 4096 beats on,
     * where the float's step would keep doubling, the beat comes back by
     * whole double cycles (the pattern's own period) to between 2048 and
     * 2048 + two cycles, so the rounding never grows. Below beat 0 the
     * pattern carries on by whole double cycles too. */
    const double two = 2.0 * (double)cyc;
    if (fabs(pos) >= 4096.0 && two > 0.0) {
      pos = 2048.0 + fmod(pos - 2048.0, two);
      if (pos < 2048.0) pos += two;
    }
    float fpos = (float)pos;
    fpos = fpos + (float)bps * (float)i;
    if (fpos < 0.0f) {
      fpos = fmodf(fpos, cyc + cyc);
      if (fpos < 0.0f) fpos = fpos + (cyc + cyc);
    }
    const float fsteps = (float)steps;
    const float step_frames = cyc_frames / fsteps;
    const float fm1 = fmodf(fpos, cyc);
    const float fm2 = fmodf(fpos, cyc + cyc);
    const float stepf = (fm1 / cyc) * fsteps;
    int step = (int)stepf;
    /* The second-cycle index is cyc * steps * fm2, not fm2 / cyc * steps,
     * as the pedal's output requires. It only picks the gain's half. */
    int half = (int)((cyc * fsteps) * fm2);
    const float frac = fmodf(stepf, 1.0f);
    float s0, s14;
    if (frac <= 0.5f) {
      s0 = -(frac * step_frames);
      s14 = (float)step * step_frames;
    } else {
      s0 = (1.0f - frac) * step_frames;
      half = half + 1;
      step = step + 1;
      if (step >= steps) {
        step = 0;
        s14 = 0.0f;
      } else {
        s14 = (float)step * step_frames;
      }
      if (half >= steps * 2) half = 0;
    }
    (void)s14;
    const float s11 = step_frames + s0;
    float fade = s->sr * 0.004f;
    s->left = s11;
    s->step = step;
    const float a8 = s11 * 0.8f;
    if (fade > a8) fade = a8;
    s->env_rate = 1.0f / fade;
    const int gi = (steps > half ? 0 : steps) + step;
    int src, rev;
    float g;
    const int pat = s->pattern;
    if (s->triplet) {
      src = LE_LX_SLICE_T_SRC[pat][step];
      g = LE_LX_SLICE_T_GAIN[pat][gi];
      rev = LE_LX_SLICE_T_REV[pat][step];
    } else {
      src = LE_LX_SLICE_S_SRC[pat][step];
      g = LE_LX_SLICE_S_GAIN[pat][gi];
      rev = LE_LX_SLICE_S_REV[pat][step];
    }
    const float off = (float)(step - src) * step_frames;
    s->gain_new = g;
    s->off_new = off;
    dc = e0;
    env = e0;
    oldpos = s->off_old + acc0;
    if (rev == 0) {
      s->rate_new = 0.0f;
      s->acc_new = 0.0f;
      acc = 0.0f;
      hp = off;
    } else {
      s->rate_new = 2.0f;
      if ((prevstep & 1) == 0 && (step & 1) != 0) {
        const float o2 = off + 2.0f;
        s->off_new = o2;
        acc = acc0 + 2.0f;
        hp = acc0 + o2;
      } else {
        s->acc_new = 0.0f;
        acc = 2.0f;
        hp = off;
      }
    }
  } else {
    acc = s->acc_new;
    dc = s->env_step;
    hp = acc + s->off_new;
    env = dc + s->env;
    acc = acc + s->rate_new;
    oldpos = s->off_old + s->acc_old;
  }
  int out = 1;
  if (env > 1.0f) {
    s->env = 1.0f;
    s->env_step = 0.0f;
    if (ftop <= hp || hp < 0.0f) out = 0;
    dc = 0.0f;
  } else {
    s->env = env;
    if (ftop <= hp || hp < 0.0f) {
      out = 0;
    } else if (dc != 0.0f && (oldpos < 0.0f || oldpos >= ftop)) {
      out = 0;
    }
  }
  if (out) {
    const float e = s->env;
    const float gg = e * s->gain_new;
    float y[2] = {le_lx_slice_read(ring_l, top, w, hp, gg),
                  le_lx_slice_read(ring_r, top, w, hp, gg)};
    if (dc != 0.0f) {
      const float g2 = (1.0f - e) * s->gain_old;
      y[0] = y[0] + le_lx_slice_read(ring_l, top, w, oldpos, g2);
      y[1] = y[1] + le_lx_slice_read(ring_r, top, w, oldpos, g2);
    }
    *l = s->wet * y[0] + s->dry * x[0];
    *r = s->wet * y[1] + s->dry * x[1];
  }
  s->acc_new = acc;
  s->acc_old = s->acc_old + s->rate_old;
  s->left = s->left - 1.0f;
  if (out) {
    s->wet = s->wet + s->dw;
    s->dry = s->dry + s->dd;
  }
  return out;
}
