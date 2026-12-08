/* The Looper X's dynamics effects: see engine_fx_lx_dynamics.h. Every
 * multiply and add rounds on its own: fusing them into FMAs moves the
 * output off the Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_dynamics.h"
#include "engine_fx_sanitize.h"

#include <math.h>
#include <string.h>

/* A tick's body, inlined into both its exported tick and the engine's entry
 * (the compilers otherwise keep a large one out of line and pass the pair
 * through memory on every sample). */
#define LE_LX_INLINE static inline __attribute__((always_inline))

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_dynamics_tables.inc"

/* A control's value on an exponential law from [mn] to [mx]. */
static float le_lx_exp_law(float v, float mn, float mx) {
  const float lg = logf(mx / mn);
  return expf(v * lg) * mn;
}

/* A control's value on a linear law from [lo] to [hi]. */
static float le_lx_lin_law(float v, float lo, float hi) {
  return lo + (hi - lo) * v;
}

/* ---- The compressor ---- */

/* The make-up control's law, in octaves: 0 to +3.5 (21.08 dB). */
static float le_lx_comp_makeup(float v) {
  const float t = 0.00233000005f + v * v;
  return 3.5f + log10f(t) * 1.32877123f;
}

/* The static curve's targets from the threshold, ratio and knee: three
 * quadratics in octaves, each nudged by 1e-14 as the Looper X's are. */
static void le_lx_comp_curve(le_lx_comp* c) {
  const float e14 = 9.99999982e-15f, e14x2 = 1.99999996e-14f;
  const float kw = c->knee, thr = c->threshold;
  const float ir = 1.0f / c->ratio;
  const float hiw = thr + kw * 0.5f;
  const float hi = hiw + e14;
  const float lo = (thr - kw * 0.5f) + e14;
  float a = e14, cc = e14, b = e14;
  if (kw != 0.0f) {
    const float kc = ((1.0f - ir) * 0.5f) / kw;
    b = (lo - hi) * kc;
    a = e14 - kc;
    cc = ((-(hi * hi) - lo * lo) + (hi + hi) * lo) * kc + e14;
    b = b + b + e14;
  }
  c->knee_lo = lo;
  c->knee_span = (hiw + e14x2) - lo;
  c->curve[0] = e14; /* below the knee */
  c->curve[1] = e14;
  c->curve[2] = e14;
  c->curve[3] = a; /* the knee */
  c->curve[4] = b;
  c->curve[5] = cc;
  c->curve[6] = e14; /* above it */
  c->curve[7] = ir - 1.0f;
  c->curve[8] = thr * (1.0f - ir) + (ir - 1.0f) * hi + e14;
}

/* The envelope's coefficient for a time of [t] seconds: it covers 90 % of
 * a step in t. */
static float le_lx_comp_coef(float t, float fs) {
  return -2.30258512f / (-2.30258512f - t * fs);
}

void le_lx_comp_set(le_lx_comp* c, int param, float v) {
  c->p[param] = v;
  switch (param) {
    case 0:
      c->threshold = v * -9.96578312f;
      le_lx_comp_curve(c);
      break;
    case 1:
      c->ratio = 1.0f / (1.0f - v * 0.99000001f);
      le_lx_comp_curve(c);
      break;
    case 2:
      c->attack = le_lx_comp_coef(
          le_lx_exp_law(v, 9.99999975e-05f, 0.300000012f), c->fs);
      break;
    case 3:
      c->release =
          le_lx_comp_coef(le_lx_exp_law(v, 0.00999999978f, 4.0f), c->fs);
      break;
    case 4: c->makeup = le_lx_comp_makeup(v); break;
    default: break;
  }
}

void le_lx_comp_prepare(le_lx_comp* c, float fs, const float* p) {
  memset(c, 0, sizeof(*c));
  c->fs = fs;
  c->inv_fs = 1.0f / fs;
  c->count = 1;
  c->knee = 0.5f * 4.98289204f; /* 15 dB */
  /* At the detector's floor, as the transient's envelopes start. The
   * Looper X starts it at -20 dBFS, which ducks quiet material by up to
   * 21 dB for about 80 ms after an insert, a reset or a re-enable; from
   * the floor the first attack rises to the signal. The two starts meet
   * well inside the first second, so a settled compressor runs as the
   * Looper X's does. */
  c->env = 1.00000001e-10f;
  c->glide = c->inv_fs * 265.0f;
  c->threshold = 0.0f;
  c->ratio = 1.0f;
  for (int i = 0; i < 5; ++i) le_lx_comp_set(c, i, p[i]);
  /* Settled where the settings are. */
  memcpy(c->curve_now, c->curve, sizeof(c->curve));
  c->makeup_now = c->makeup;
  c->knee_lo_now = c->knee_lo;
  c->knee_span_now = c->knee_span;
}

LE_LX_INLINE void le_lx_comp_run(le_lx_comp* c, float* l, float* r) {
  if (--c->count == 0) { /* every 8 samples: a glide step */
    const float k = c->glide;
    c->count = 8;
    c->makeup_now = c->makeup_now + (c->makeup - c->makeup_now) * k;
    c->knee_lo_now = c->knee_lo_now + (c->knee_lo - c->knee_lo_now) * k;
    c->knee_span_now =
        c->knee_span_now + (c->knee_span - c->knee_span_now) * k;
    for (int i = 0; i < 9; ++i) {
      c->curve_now[i] = c->curve_now[i] + (c->curve[i] - c->curve_now[i]) * k;
    }
  }
  const float xl = *l, xr = *r;
  float a = fabsf(xr);
  const float al = fabsf(xl);
  if (a < al) a = al;
  float env = c->env;
  const float d = (a + 1.00000001e-10f) - env;
  if (!(d < 0.0f)) {
    env = env + d * c->attack;
  } else {
    env = (1.0f - c->release) * env;
  }
  c->env = env;
  /* The level in octaves, from the table below full scale. The table ends
   * at full scale, where reading past it would extrapolate its last step
   * (+12 dBFS reads as about +26 dB), so a louder envelope takes log2f.
   * The Looper X's input never reaches full scale. */
  float v;
  if (env < 1.0f) {
    const float t = env * 4095.99902f;
    int ix = 0.0f < t ? (int)t : 0;
    if (ix > 0xffe) ix = 0xfff;
    const float t0 = LE_LX_COMP_LOG2[ix];
    v = (t0 - c->knee_lo_now) +
        (t - (float)ix) * (LE_LX_COMP_LOG2[ix + 1] - t0);
  } else {
    v = log2f(env) - c->knee_lo_now;
  }
  const float* q = c->curve_now; /* below the knee */
  if (!(v < 0.0f)) {
    v = v - c->knee_span_now;
    q = v < 0.0f ? c->curve_now + 3 : c->curve_now + 6;
  }
  const float g = q[2] + (q[1] + v * q[0]) * v;
  const float gain = expf((g + c->makeup_now) * 0.693147182f);
  *l = gain * xl;
  *r = gain * xr;
}

/* ---- The transient shaper ---- */

/* An envelope's coefficient at setting [v]: w = e^(12 (1 - v)) rad/s, or
 * instant under 0.001. */
static float le_lx_transient_env(const le_lx_transient* t, float v) {
  if (!(v < 0.00100000005f)) {
    const float w = expf((1.0f - v) * 12.0f);
    return 1.0f - expf(-(t->inv_fs * w));
  }
  return 1.0f;
}

/* A setting applies from the next sample, as on the Looper X, which sets
 * the amounts from its controls at each block's start without a glide. */
void le_lx_transient_set(le_lx_transient* t, int param, float v) {
  t->p[param] = v;
  switch (param) {
    case 0:
      t->cut_attack = v < 0.5f;
      t->attack_amount = fabsf((v - 0.5f) * 5.0f);
      break;
    case 1: {
      const float isr = t->inv_fs;
      float w = expf((0.569999993f - v * 0.140000001f) * 12.0f);
      t->attack_fast = 1.0f - expf(-isr * w);
      w = expf((0.459999979f - v * 0.159999996f) * 12.0f);
      t->attack_slow = 1.0f - expf(-isr * w);
      break;
    }
    case 2:
      t->cut_sustain = v < 0.5f;
      t->sustain_amount = fabsf((v - 0.5f) * 10.0f);
      break;
    default: break;
  }
}

void le_lx_transient_prepare(le_lx_transient* t, float fs, const float* p) {
  memset(t, 0, sizeof(*t));
  t->inv_fs = 1.0f / fs;
  for (int i = 0; i < 3; ++i) le_lx_transient_set(t, i, p[i]);
  t->sustain_fast = le_lx_transient_env(t, 0.5f);
  t->sustain_slow = le_lx_transient_env(t, 0.8f);
  t->smooth = le_lx_transient_env(t, 0.8f);
  t->curve = 0.100000001f + 0.35f * 0.899999976f;
  /* The detector's high-pass at 100 Hz (200 x its 0.5 setting). Its
   * corner stays far below the band where the design bends (0.75 rad). */
  float w = (0.5f * 200.0f) / fs;
  w = w * 3.14159274f;
  w = w - w * w * 0.0416000001f * w;
  t->g1 = w;
  t->g2 = w;
  t->damp = 1.5f;
  t->out_coef = 1.89999998f - (w > 1.0f ? 1.0f : w);
  /* The held level and the four envelopes start together at the
   * detector's floor, where silence holds them, so every ratio starts at 1
   * and the gains at unity. The Looper X starts the held level at full
   * scale: from its power-on, in silence, that is never heard, but here a
   * shaper inserted, retyped or reset under a note would boost or cut it by
   * the ratio of the two for some 100 ms, and clip. */
  t->level = t->af = t->as = t->sf = t->ss = 9.99999994e-09f;
}

/* One side of the detector's high-pass on [x]: its output, before the
 * halving. */
static inline float le_lx_transient_hp(const le_lx_transient* t,
                                       le_lx_transient_side* s, float x) {
  float v = x + s->x1;
  v = v - s->s0;
  v = v - t->damp * s->s1;
  const float b = s->s1 + t->g1 * v;
  const float h = s->h + (v - s->h) * t->out_coef;
  const float a = s->s0 + t->g2 * b;
  s->x1 = 9.99999994e-09f + x;
  s->s0 = a;
  s->s1 = b;
  s->h = h;
  return h;
}

/* A ratio past 2 grows only by the curve's share. */
static inline float le_lx_transient_bend(const le_lx_transient* t, float r) {
  return r > 2.0f ? 2.0f + (r - 2.0f) * t->curve : r;
}

LE_LX_INLINE void le_lx_transient_run(le_lx_transient* t, float* l, float* r) {
  const float xl = *l, xr = *r;
  const float hpl = le_lx_transient_hp(t, &t->side[0], xl) * 0.5f;
  const float hpr = le_lx_transient_hp(t, &t->side[1], xr) * 0.5f;
  float lvl = fabsf(hpl) + 9.99999994e-09f;
  const float dl = xl - hpl;
  const float dr = xr - hpr;
  const float ar = fabsf(hpr);
  if (lvl < ar) lvl = ar;
  /* The held level: rises at once, falls through the smoothing. */
  if (!(t->level < lvl)) lvl = t->level + (lvl - t->level) * t->smooth;
  t->level = lvl;
  t->af = t->af + t->attack_fast * (lvl - t->af);
  t->as = t->as + t->attack_slow * (lvl - t->as);
  t->sf = t->sf + t->sustain_fast * (lvl - t->sf);
  t->ss = t->ss + t->sustain_slow * (lvl - t->ss);
  float ga = 1.0f, gs = 1.0f;
  if (t->af > t->as) {
    ga = 1.0f + (le_lx_transient_bend(t, t->af / t->as) - 1.0f) *
                    t->attack_amount;
  }
  if (t->ss > t->sf) {
    gs = 1.0f + (le_lx_transient_bend(t, t->ss / t->sf) - 1.0f) *
                    t->sustain_amount;
  }
  if (t->cut_attack) ga = 1.0f / ga;
  if (t->cut_sustain) gs = 1.0f / gs;
  float yl = (dl + ga * hpl) * gs;
  float yr = (dr + ga * hpr) * gs;
  /* The clip at full scale: the Looper X's limit, on in every rack, so the
   * shaper never outputs past full scale. At neutral the output is the
   * input, which from the interface is within full scale, so the clip
   * changes nothing there; an effect ahead of it that peaks past full scale
   * is clipped here, as on the Looper X. */
  if (fabsf(yl) > 1.0f) yl = signbit(yl) ? -1.0f : 1.0f;
  if (fabsf(yr) > 1.0f) yr = signbit(yr) ? -1.0f : 1.0f;
  *l = yl;
  *r = yr;
}

/* ---- The high-pass ---- */

void le_lx_hp_set(le_lx_hp* h, float corner) {
  h->p = corner;
  h->corner = corner < 0.00100000005f
                  ? 0.0f
                  : le_lx_exp_law(corner, 1.0f, 1000.0f) / h->fs;
}

void le_lx_hp_prepare(le_lx_hp* h, float fs, float corner) {
  memset(h, 0, sizeof(*h));
  h->fs = fs;
  le_lx_hp_set(h, corner);
  h->count = 1;
  h->period = (int32_t)(fs * 0.00100000005f + 0.5f);
  h->corner_now = h->corner;
}

/* The corner's glide step and the coefficients it gives. With no
 * resonance the damping is 1.5, and at any corner the Looper X's law
 * reaches (1 kHz) the design stays below the band where it bends. */
static void le_lx_hp_coefs(le_lx_hp* h) {
  const float f =
      h->corner_now + (h->corner - h->corner_now) * 0.00999999978f;
  h->corner_now = f;
  h->count = h->period;
  float w = f * 3.14159274f;
  const float c =
      f < 0.795774698f ? w * w * 0.0416000001f * w : 0.649999976f;
  w = w - c;
  h->g = w;
  h->out_coef = 1.89999998f - (w <= 1.0f ? w : 1.0f);
}

static inline float le_lx_hp_side_tick(const le_lx_hp* h, le_lx_hp_side* s,
                                       float x) {
  float v = x + s->x1;
  v = v - s->s0;
  v = v - s->s1 * 1.5f;
  const float b = s->s1 + h->g * v;
  const float hh = s->h + h->out_coef * (v - s->h);
  const float a = s->s0 + h->g * b;
  s->x1 = x + 9.99999994e-09f;
  s->s0 = a;
  s->s1 = b;
  s->h = hh;
  return hh * 0.5f;
}

LE_LX_INLINE void le_lx_hp_run(le_lx_hp* h, float* l, float* r) {
  if (--h->count == 0) le_lx_hp_coefs(h);
  *l = le_lx_hp_side_tick(h, &h->side[0], *l);
  *r = le_lx_hp_side_tick(h, &h->side[1], *r);
}

/* ---- The gate ---- */

void le_lx_gate_set(le_lx_gate* g, int param, float v) {
  g->p[param] = v;
  if (param == 0) {
    const float t = le_lx_lin_law(v, -120.0f, 0.0f);
    float a = t * 0.0500000007f;
    a = a * 2.30258512f;
    float b = (t - 6.0f) * 0.0500000007f;
    b = b * 2.30258512f;
    g->open = expf(a);
    g->close = expf(b);
    const float c = expf((t + 10.0f) * 0.115129255f);
    g->crest = c;
  } else if (param == 1) {
    const float s = le_lx_exp_law(v, 1.0f, 3000.0f) * g->fs;
    g->fall = s * 0.00100000005f > 0.0f
                  ? (float)exp((double)(999.999939f / s) * -2.30258509299404568)
                  : 0.0f;
  }
}

void le_lx_gate_prepare(le_lx_gate* g, float fs, const float* p,
                        float detector_ms) {
  memset(g, 0, sizeof(*g));
  g->fs = fs;
  le_lx_gate_set(g, 0, p[0]);
  le_lx_gate_set(g, 1, p[1]);
  /* Attack 0.18 ms (the racks' 0.25 on 0.01..1000 ms): the full ramp. */
  const float s = le_lx_exp_law(0.25f, 0.00999999978f, 1000.0f) * fs;
  g->rise = s >= 999.999939f ? 999.999939f / s : 1.0f;
  /* Hold 250 ms. */
  float h = fs * 0.00100000005f;
  h = h * 250.0f;
  g->hold = (int32_t)((double)floorf(h) + 0.5);
  g->floor = expf(-120.0f * 0.115129255f); /* depth -120 dB */
  g->thr = g->close;
  g->count = 0; /* open, its hold run out: as the Looper X's starts */
  g->gain = 1.0f;
  le_lx_gate_detector(g, detector_ms);
  if (g->rms) {
    g->count = -1;
    g->gain = g->floor;
  }
}

void le_lx_gate_detector(le_lx_gate* g, float detector_ms) {
  const int rms = detector_ms > 0.0f;
  if (rms && !g->rms) g->env = 0.0f;
  g->rms = rms;
  g->env_coef = rms ? expf(-1.0f / (detector_ms * 1e-3f * g->fs)) : 0.0f;
}

LE_LX_INLINE void le_lx_gate_run(le_lx_gate* g, float* l, float* r) {
  const float xl = *l, xr = *r;
  const float lvl = (fabsf(xr) + fabsf(xl)) * 0.5f;
  float thr = g->open;
  int above;
  if (g->rms) {
    g->env = lvl * lvl + g->env_coef * (g->env - lvl * lvl);
    above = lvl >= g->crest || g->env > g->thr * g->thr;
  } else {
    above = !(lvl <= g->thr);
  }
  const int32_t c = above ? g->hold : g->count;
  /* Falling past the hold, else rising, chosen without a branch. */
  const float falling = g->gain * g->fall;
  const float rising = g->gain + g->rise;
  float gain = c < 0 ? falling : rising;
  if (c >= 0) thr = g->close;
  g->thr = thr;
  /* Past the hold the count stays at -1, which is all the gain's fall reads
   * (it falls while the count is under 0): counting on would wrap the
   * int32 after 2^31 quiet samples, 12.4 h at 48 kHz, and open the gate. */
  g->count = c < 0 ? -1 : c - 1;
  if (g->floor > gain) gain = g->floor;
  if (gain > 1.0f) gain = 1.0f;
  g->gain = gain;
  *l = gain * xl;
  *r = xr * gain;
}

/* ---- The ticks, and the engine's entries ---- */

void le_lx_comp_tick(le_lx_comp* c, float* l, float* r) {
  le_lx_comp_run(c, l, r);
}

void le_lx_transient_tick(le_lx_transient* t, float* l, float* r) {
  le_lx_transient_run(t, l, r);
}

void le_lx_hp_tick(le_lx_hp* h, float* l, float* r) { le_lx_hp_run(h, l, r); }

void le_lx_gate_tick(le_lx_gate* g, float* l, float* r) {
  le_lx_gate_run(g, l, r);
}

void le_lx_comp_kprocess(void* ks, float* l, float* r) {
  float x0 = fx_sanitize(*l), x1 = fx_sanitize(*r);
  le_lx_comp_run((le_lx_comp*)ks, &x0, &x1);
  *l = x0;
  *r = x1;
}

void le_lx_transient_kprocess(void* ks, float* l, float* r) {
  float x0 = fx_sanitize(*l), x1 = fx_sanitize(*r);
  le_lx_transient_run((le_lx_transient*)ks, &x0, &x1);
  *l = x0;
  *r = x1;
}

void le_lx_hp_gate_kprocess(void* ks, float* l, float* r) {
  le_lx_hp_gate* k = (le_lx_hp_gate*)ks;
  float x0 = fx_sanitize(*l), x1 = fx_sanitize(*r);
  le_lx_hp_run(&k->hp, &x0, &x1);
  le_lx_gate_run(&k->gate, &x0, &x1);
  *l = x0;
  *r = x1;
}
