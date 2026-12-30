/*
 * meld_osc.c — Meld's oscillators (SEG-109). See meld_osc.h.
 */
#include "meld_osc.h"

#include <math.h>
#include <pthread.h>
#include <string.h>

#include "engine_fx_simd.h"
#include "le_math.h"

#define MO_PI 3.14159265358979323846
#define MO_TWO_PI 6.28318530717958647692

/* ---- small parts ---- */

static uint32_t mo_next(uint32_t* s) {
  uint32_t x = *s;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  *s = x;
  return x;
}

/* Uniform in [0, 1), and in [-1, 1). */
static float mo_uniform(uint32_t* s) { return (float)(mo_next(s) >> 8) * (1.0f / 16777216.0f); }
static float mo_bipolar(uint32_t* s) { return 2.0f * mo_uniform(s) - 1.0f; }

static double mo_wrap(double ph) { return ph - floor(ph); }

static float mo_clamp(float x, float lo, float hi) { return x < lo ? lo : x > hi ? hi : x; }

/* The distance from `edge` to `ph` in samples, both phases in [0, 1),
 * taken the short way round. */
static float mo_dist(double ph, double edge, float dt) {
  double d = ph - edge;
  if (d < -0.5) d += 1.0;
  if (d >= 0.5) d -= 1.0;
  return (float)(d / dt);
}

/* The two-sample correction for a unit step up at `edge`. */
static float mo_blep(double ph, double edge, float dt) {
  const float t = mo_dist(ph, edge, dt);
  if (t >= 1.0f || t <= -1.0f) return 0.0f;
  if (t >= 0.0f) {
    const float u = 1.0f - t;
    return -0.5f * u * u;
  }
  const float u = 1.0f + t;
  return 0.5f * u * u;
}

/* Its integral: the correction for a unit change of slope per sample at
 * `edge`. */
static float mo_blamp(double ph, double edge, float dt) {
  const float t = fabsf(mo_dist(ph, edge, dt));
  if (t >= 1.0f) return 0.0f;
  const float u = 1.0f - t;
  return u * u * u * (1.0f / 6.0f);
}

/* The band-limited waves: sine, triangle (0 at phase 0, 1 at a quarter),
 * saw (0 at phase 0, its step at a half) and pulse (+1 before `duty`). */
static float mo_sine(double ph) { return le_sinf((float)(MO_TWO_PI * ph)); }

/* A parabolic sine: 16 |t| (0.5 - |t|) with t = 0.5 - phase (odd partials
 * at 1/n^3). */
static float mo_parabolic(double ph) {
  const float t = (float)(0.5 - ph);
  const float at = fabsf(t);
  return (t < 0.0f ? -1.0f : 1.0f) * 16.0f * at * (0.5f - at);
}

static float mo_tri_naive(double ph) {
  return ph < 0.25 ? (float)(4.0 * ph) : ph < 0.75 ? (float)(2.0 - 4.0 * ph) : (float)(4.0 * ph - 4.0);
}

static float mo_triangle(double ph, float dt) {
  return mo_tri_naive(ph) + 8.0f * dt * (mo_blamp(ph, 0.75, dt) - mo_blamp(ph, 0.25, dt));
}

static float mo_saw(double ph, float dt) {
  const float p = ph < 0.5 ? (float)ph : (float)(ph - 1.0);
  return 2.0f * p - 2.0f * mo_blep(ph, 0.5, dt);
}

static float mo_pulse(double ph, float duty, float dt) {
  const float v = ph < duty ? 1.0f : -1.0f;
  return v + 2.0f * (mo_blep(ph, 0.0, dt) - mo_blep(ph, duty, dt));
}

static float mo_tan(float f, float rate) {
  return le_tanf(fminf((float)MO_PI * fmaxf(f, 1.0f) / rate, 1.56685f));
}

/* ---- shared tables ---- */

/* Basic Shapes' sine fold: the mean of sin(pi/2 (K sin + 1.01)) over a
 * cycle, sin(1.01 pi/2) J0(pi K/2), for K from 1 to 5. */
#define MO_FOLD_DC_N 128
static float g_fold_dc[MO_FOLD_DC_N + 1];

static double mo_j0(double x) {
  /* the power series, exact enough below 8 */
  double term = 1.0, sum = 1.0;
  const double q = -0.25 * x * x;
  for (int k = 1; k < 40; ++k) {
    term *= q / ((double)k * (double)k);
    sum += term;
  }
  return sum;
}

static void mo_build_tables(void) {
  for (int i = 0; i <= MO_FOLD_DC_N; ++i) {
    const double k = 1.0 + 4.0 * (double)i / MO_FOLD_DC_N;
    g_fold_dc[i] = (float)(le_sin(1.01 * MO_PI / 2.0) * mo_j0(MO_PI * k / 2.0));
  }
}

/* Built once per process: devices are initialised on any thread, and
 * pthread_once orders the table's stores before every reader. */
static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

void le_meld_osc_tables(void) { (void)pthread_once(&g_tables_once, mo_build_tables); }

static float mo_fold_dc(float k) {
  const float x = mo_clamp((k - 1.0f) * (MO_FOLD_DC_N / 4.0f), 0.0f, (float)MO_FOLD_DC_N);
  const int i = (int)x < MO_FOLD_DC_N ? (int)x : MO_FOLD_DC_N - 1;
  const float f = x - (float)i;
  return g_fold_dc[i] + f * (g_fold_dc[i + 1] - g_fold_dc[i]);
}

/* ---- the 44.1 kHz resampler ---- */

/* Runs `gen` at the internal rate and reads it at the host rate through a
 * 4-point cubic Hermite. */
static float mo_resampled(le_meld_osc* o, float rate, float (*gen)(le_meld_osc*)) {
  le_meld_resampler* rs = &o->rs;
  rs->pos += rate / o->rate;
  while (rs->pos >= 1.0) {
    rs->pos -= 1.0;
    rs->h[0] = rs->h[1];
    rs->h[1] = rs->h[2];
    rs->h[2] = rs->h[3];
    rs->h[3] = gen(o);
  }
  const float t = (float)rs->pos;
  const float* h = rs->h;
  const float c1 = 0.5f * (h[2] - h[0]);
  const float c2 = h[0] - 2.5f * h[1] + 2.0f * h[2] - 0.5f * h[3];
  const float c3 = 0.5f * (h[3] - h[0]) + 1.5f * (h[1] - h[2]);
  return ((c3 * t + c2) * t + c1) * t + h[1];
}

static float mo_r44(le_meld_osc* o, float (*gen)(le_meld_osc*)) {
  return mo_resampled(o, o->irate, gen);
}

/* ---- Basic Shapes ---- */

/* Basic Shapes. The phase is a float that wraps by subtracting 1; a
 * sample reads the phase before its increment. Macro 1 x 3 is a
 * position over sine (0), triangle (1), saw (2) and pulse (3): the even
 * shape is twice the position's half rounded, the odd one twice it
 * floored plus one, and their weights fold the position into [0, 1]. */

/* The correction around a step at phase 0 for a wave read at phase p with
 * increment dt: -(p/dt - 1)^2 after it, ((p - (1 - dt))/dt)^2 before it,
 * halved. */
static float basic_blep(float p, float dt) {
  if (!(p < dt) && !(p > 1.0f - dt)) return 0.0f; /* most of the cycle */
  float after = p / dt + -1.0f;
  after = 0.0f - after * after;
  if (!(p < dt)) after = 0.0f;
  const float edge = 1.0f - dt;
  float before = (p - edge) / dt;
  before = before * before;
  if (!(p > edge)) before = 0.0f;
  return (before + after) * 0.5f;
}

/* The phase p moved back by `at` and wrapped into [0, 1). */
static float basic_from(float p, float at) {
  const float q = p + -at;
  return q < 0.0f ? q + 1.0f : q;
}

/* The triangle's corner correction at phase p (its corner at phase 0). */
static float basic_blamp(float p, float dt) {
  if (!(p < dt) && !(p > 1.0f - dt)) return 0.0f;
  float after = p / dt + -1.0f;
  after = 0.0f - after * after * after;
  if (!(p < dt)) after = 0.0f;
  float before = (p + -1.0f) / dt + 1.0f;
  before = before * before * before;
  if (!(p > 1.0f - dt)) before = 0.0f;
  return (before + after) / 6.0f;
}

/* The sine of the fraction of x/4 + const that folds a shape. */
static float basic_fold(float x) {
  return mm_sin(x - floorf(x));
}

static float basic_shape(const le_meld_osc* o, int32_t k, float p, float inc) {
  const float dt = fabsf(inc);
  switch (k) {
    case 0: {
      const float s = mm_sin(p);
      const float w = o->s.basic.m2.cur;
      const float f = basic_fold(fmaf(o->s.basic.fold.cur, s, 1.00999999f) * 0.25f);
      return fmaf(1.0f - w, s, w * (f - o->s.basic.dc.cur));
    }
    case 1: {
      const float d8 = dt * 8.0f;
      float t = 1.0f - fabsf(2.0f - fabsf(fmaf(p, 4.0f, -3.0f)));
      t = fmaf(-d8, basic_blamp(basic_from(p, 0.25f), dt), t);
      t = fmaf(d8, basic_blamp(basic_from(p, 0.75f), dt), t);
      const float w = o->s.basic.m2.cur;
      const float f = basic_fold(o->s.basic.fold.cur * t * 0.25f);
      return fmaf(1.0f - w, t, w * f);
    }
    case 2: {
      const float w = o->s.basic.m2.cur;
      float a = p < 0.5f ? p : p + -1.0f;
      a = fmaf(basic_blep(basic_from(p, 0.5f), dt), -2.0f, a + a);
      float q = fmaf(w, 0.5f, p);
      q = q - floorf(q);
      float b = q < 0.5f ? q : q + -1.0f;
      b = fmaf(basic_blep(basic_from(q, 0.5f), dt), -2.0f, b + b);
      return fmaf(w, b, a);
    }
    case 3: {
      const float d = o->s.basic.duty;
      float y = p < d ? 1.0f : -1.0f;
      y = fmaf(basic_blep(p, dt), 2.0f, y);
      y = fmaf(basic_blep(basic_from(p, d), dt), -2.0f, y);
      return fmaf(d, -2.0f, 1.0f) + y;
    }
    default:
      return 0.0f;
  }
}

/* The two shapes and their weights at shape position `pos`. */
static void basic_weights(le_meld_osc* o, float pos) {
  const float h = pos * 0.5f;
  int32_t ia = h <= 0.0f ? 0 : (int32_t)roundf(h) * 2;
  int32_t ib = (h <= 0.0f ? 0 : (int32_t)floorf(h) * 2) | 1;
  if (ia > 3) ia = 3;
  if (ib > 3) ib = 3;
  const float a = fabsf(pos);
  float f = fmaf(floorf(a * 0.5f), -2.0f, a);
  if (!(f < 1.0f)) f = 2.0f - f;
  o->s.basic.ia = ia;
  o->s.basic.wa = 1.0f - f;
  o->s.basic.ib = ib;
  o->s.basic.wb = f;
}

static void basic_init(le_meld_osc* o) {
  o->s.basic.wa = 1.0f;
  o->s.basic.ib = 1;
  mm_ramp_jump(&o->s.basic.fold, 1.0f);
  mm_ramp_jump(&o->s.basic.dc, 0.968953729f);
  o->s.basic.duty = 0.5f;
}

static void basic_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float top = o->rate * 0.25f;
  o->s.basic.inc = (top < hz ? top : hz) / o->rate;
  if (o->c1) mm_ramp_set(&o->s.basic.shape, m1 * 3.0f, o->ramp_n);
  if (!o->c2) return;
  const float k = fmaf(m2, 4.0f, 1.0f);
  mm_ramp_set(&o->s.basic.fold, k, o->ramp_n);
  mm_ramp_set(&o->s.basic.m2, m2, o->ramp_n);
  o->s.basic.duty = fmaf(m2, -0.999000013f, 1.0f) * 0.5f;
  const float x = k + -3.0f;
  float c = fmaf(x, 0.0114344005f, 0.0249856003f);
  c = fmaf(x, c, 0.157964006f);
  c = fmaf(x, c, -0.287126005f);
  mm_ramp_set(&o->s.basic.dc, fmaf(x, c, -0.22022f), o->ramp_n);
}

static void basic_snap(le_meld_osc* o) {
  mm_ramp_snap(&o->s.basic.fold);
  mm_ramp_snap(&o->s.basic.dc);
  mm_ramp_snap(&o->s.basic.shape);
  mm_ramp_snap(&o->s.basic.m2);
  basic_weights(o, o->s.basic.shape.cur);
}

static void basic_reset(le_meld_osc* o, float phase) {
  o->s.basic.ph = phase;
  basic_snap(o);
}

static float basic_tick(le_meld_osc* o) {
  const float p = o->s.basic.ph, inc = o->s.basic.inc;
  const float n = p + inc;
  o->s.basic.ph = n < 1.0f ? n : n + -1.0f;
  if (o->s.basic.shape.left != 0) {
    basic_weights(o, o->s.basic.shape.cur);
    mm_ramp_tick(&o->s.basic.shape);
  }
  const float ya = basic_shape(o, o->s.basic.ia, p, inc);
  const float yb = basic_shape(o, o->s.basic.ib, p, inc);
  mm_ramp_tick(&o->s.basic.fold);
  mm_ramp_tick(&o->s.basic.dc);
  mm_ramp_tick(&o->s.basic.m2);
  return fmaf(o->s.basic.wa, ya, yb * o->s.basic.wb);
}

/* ---- Dual Basic Shapes ---- */

/* Dual Basic Shapes. Two oscillators at the host rate share one shape
 * mix: the first at the note (at most rate / 2), the second 2^M2 times
 * higher. The phases are floats that wrap by subtracting 1; a sample
 * reads the phases before their increments. Use Scale (the second
 * oscillator on a scale degree) is not carried by this interface, so only
 * the plain 2^M2 path is written. */

/* The plain shapes, 0 sine, 1 triangle, 2 saw, 3 square, at phase p with
 * increment inc: Basic Shapes' four without their Macro 2 parts. Noisy
 * Shapes uses the last three. */
static float dual_shape(int32_t k, float p, float inc) {
  const float dt = fabsf(inc);
  switch (k) {
    case 0:
      return mm_sin(p);
    case 1: {
      const float d8 = dt * 8.0f;
      const float t = 1.0f - fabsf(2.0f - fabsf(fmaf(p, 4.0f, -3.0f)));
      const float c = fmaf(-d8, basic_blamp(basic_from(p, 0.25f), dt), t);
      return fmaf(d8, basic_blamp(basic_from(p, 0.75f), dt), c);
    }
    case 2: {
      const float a = p < 0.5f ? p : p + -1.0f;
      return fmaf(basic_blep(basic_from(p, 0.5f), dt), -2.0f, a + a);
    }
    default: {
      float y = p < 0.5f ? 1.0f : -1.0f;
      y = fmaf(basic_blep(p, dt), 2.0f, y);
      return fmaf(basic_blep(basic_from(p, 0.5f), dt), -2.0f, y);
    }
  }
}

/* The two shapes a position mixes and their weights: the even one twice
 * the position's half rounded, the odd one twice it floored plus one,
 * both at most `top`, the weights the position folded into [0, 1]
 * (Dual Basic Shapes top 3, Noisy Shapes top 2). */
static void mo_pair(float pos, int32_t top, int32_t* ia, float* wa, int32_t* ib, float* wb) {
  const float h = pos * 0.5f;
  int32_t a = h > 0.0f ? (int32_t)roundf(h) * 2 : 0;
  int32_t b = (h > 0.0f ? (int32_t)floorf(h) * 2 : 0) | 1;
  if (a > top) a = top;
  if (b > top) b = top;
  const float x = fabsf(pos);
  float f = fmaf(floorf(x * 0.5f), -2.0f, x);
  if (!(f < 1.0f)) f = 2.0f - f;
  *ia = a;
  *wa = 1.0f - f;
  *ib = b;
  *wb = f;
}

/* An oscillator's level at increment inc: 0.5 up to rate / 8, fading as
 * (1 - x)^4 to 0 at rate / 4. */
static float dual_level(float inc) {
  float x = fminf(fmaxf(inc, 0.125f), 0.25f);
  x = (x + -0.125f) * 8.0f;
  float w = (1.0f - x) + x * 0.0f;
  w = w * w;
  return w * w * 0.5f;
}

static void dual_init(le_meld_osc* o) {
  o->s.dual.wa = 1.0f;
  o->s.dual.ib = 1;
  o->s.dual.fresh = 1;
}

static void dual_weights(le_meld_osc* o) {
  mo_pair(o->s.dual.shape.cur, 3, &o->s.dual.ia, &o->s.dual.wa, &o->s.dual.ib, &o->s.dual.wb);
}

/* The shape position jumps to its target. */
static void dual_snap(le_meld_osc* o) {
  mm_ramp_snap(&o->s.dual.shape);
  dual_weights(o);
}

static void dual_set(le_meld_osc* o, float hz, float m1, float m2) {
  if (o->s.dual.fresh || m1 != o->s.dual.m1_in) {
    mm_ramp_set(&o->s.dual.shape, m1 * 3.0f, o->ramp_n);
  }
  if (o->s.dual.fresh || m2 != o->s.dual.m2_in) o->s.dual.m2 = fmaf(1.0f - m2, 0.0f, m2);
  o->s.dual.m1_in = m1;
  o->s.dual.m2_in = m2;
  const float half = o->rate * 0.5f;
  const float inc = (half < hz ? half : hz) / o->rate;
  o->s.dual.inc1 = inc;
  o->s.dual.w1 = dual_level(inc);
  /* a type change ends with a snap */
  if (o->s.dual.fresh) {
    dual_snap(o);
    o->s.dual.fresh = 0;
  }
}

/* Both phases, and the shape position snaps. */
static void dual_reset(le_meld_osc* o, float phase) {
  o->s.dual.ph1 = o->s.dual.ph2 = phase;
  dual_snap(o);
}

static float dual_tick(le_meld_osc* o) {
  if (o->s.dual.shape.left != 0) {
    dual_weights(o);
    mm_ramp_tick(&o->s.dual.shape);
  }
  /* the second oscillator: 2^M2 times the first, its level from that, at
   * most half the rate */
  float i2 = o->s.dual.inc1 * mm_exp2(o->s.dual.m2);
  o->s.dual.w2 = dual_level(i2);
  i2 = fminf(i2, 0.5f);
  o->s.dual.inc2 = i2;
  const float i1 = o->s.dual.inc1;
  /* at unison the first oscillator is pulled to the second at 10 / rate
   * of their difference per sample */
  float lock = 0.0f;
  if (fabsf(i1 - i2) < 9.99999997e-07f) lock = 10.0f / o->rate;
  o->s.dual.lock = lock;
  const float p1 = o->s.dual.ph1, p2 = o->s.dual.ph2;
  float n1 = p1 + i1;
  n1 = n1 >= 1.0f ? n1 + -1.0f : n1;
  float n2 = p2 + i2;
  n2 = n2 >= 1.0f ? n2 + -1.0f : n2;
  o->s.dual.ph2 = n2;
  if (lock > 0.0f) {
    float d = n2 - n1;
    if (fabsf(n2 - n1) > 0.5f) d = -d;
    n1 = fmaf(d, lock, n1);
    n1 = n1 - floorf(n1);
  }
  o->s.dual.ph1 = n1;
  const int32_t ia = o->s.dual.ia, ib = o->s.dual.ib;
  const float wa = o->s.dual.wa, wb = o->s.dual.wb;
  const float y1 = fmaf(wa, dual_shape(ia, p1, i1), wb * dual_shape(ib, p1, i1));
  const float y2 = fmaf(wa, dual_shape(ia, p2, i2), wb * dual_shape(ib, p2, i2));
  return fmaf(o->s.dual.w1, y1, o->s.dual.w2 * y2);
}

/* ---- Noisy Shapes ---- */

/* Noisy Shapes. The core runs at 44.1 kHz: two lanes, each a mix of
 * triangle, saw and square plus a noise burst gated to the first tenth of
 * its cycle (at least one sample) and high-passed at the lane's
 * frequency, the second lane pulled to the first below Macro 2 = 0.5;
 * their sum, driven, goes through sin with first-order antiderivative
 * anti-aliasing. Above 44.1 kHz host rates a 4-point cubic reads the core
 * at the host rate; the core is not reset at a note start. Live's Meld
 * seeds each lane's noise generator differently in every instance and
 * never reseeds it, so its noise differs in every instance: Segno seeds
 * it from the oscillator's own generator. */
#define NOISY_RATE 44100.0f

/* 2 tan(min(2 pi f / rate, 3.1337388) / 2) through the rational tan. */
static float noisy_tan2(float f, float rate) {
  const float x = fminf(f * 6.28318548f / rate, 3.13373876f) * 0.5f;
  const float x2 = x * x;
  const float n = x * fmaf(x2, -0.0965246111f, 0.999999464f);
  const float t = n / fmaf(x2, fmaf(x2, 0.0099818781f, -0.429867268f), 1.0f);
  return t + t;
}

/* The xorshift (10, 13, 10) and its uniform in [-1, 1). */
static float noisy_noise(le_meld_noisy_lane* l) {
  const uint32_t t = l->gx ^ (l->gx << 10);
  const uint32_t y = (l->gy >> 10) ^ (t >> 13) ^ l->gy ^ t;
  l->gx = l->gy;
  l->gy = y;
  return (float)(y >> 9) * (1.0f / 4194304.0f) - 1.0f;
}

static void noisy_init(le_meld_osc* o) {
  for (int k = 0; k < 2; ++k) {
    le_meld_noisy_lane* l = &o->s.noisy.lane[k];
    l->inc = 100.0f / NOISY_RATE;
    l->g = noisy_tan2(100.0f, NOISY_RATE);
    l->wa = 1.0f;
    l->ib = 1;
    l->gx = mo_next(&o->rng);
    l->gy = mo_next(&o->rng);
    if (l->gx == 0 && l->gy == 0) l->gx = 0xFFFFFFFFu;
  }
  o->s.noisy.pull = 20.0f / NOISY_RATE;
  o->s.noisy.hz = 100.0f;
  o->s.noisy.rprev = 1.0f;
  o->s.noisy.ron = o->rate > NOISY_RATE;
  if (o->s.noisy.ron) o->s.noisy.rinc = NOISY_RATE / o->rate;
  o->s.noisy.fresh = 1;
}

/* Everything the frequency sets: the lanes at f + spread and
 * max(f - spread, 1), f at most 22050 - spread, the f/2 phase's increment
 * and the drive's depth, Macro 2 falling to 0 between 500 Hz and 4 kHz.
 * Macro 2's setter does the same. */
static void noisy_tune(le_meld_osc* o) {
  const float hz = o->s.noisy.hz, sp = o->s.noisy.spread;
  float f = 22050.0f - sp;
  f = f < hz ? f : hz;
  o->s.noisy.hinc = f * 0.5f / NOISY_RATE;
  const float f1 = sp + f;
  o->s.noisy.lane[0].g = noisy_tan2(f1, NOISY_RATE);
  o->s.noisy.lane[0].inc = f1 / NOISY_RATE;
  const float f2 = fmaxf(f - sp, 1.0f);
  o->s.noisy.lane[1].g = noisy_tan2(f2, NOISY_RATE);
  o->s.noisy.lane[1].inc = f2 / NOISY_RATE;
  const float a = (fminf(fmaxf(hz, 500.0f), 4000.0f) + -500.0f) / 3500.0f;
  o->s.noisy.depth = ((1.0f - a) + a * 0.0f) * o->s.noisy.m2;
}

/* Macro 1: the shape position 2 M1, then on to 1.8 at M1 = 1 (80 %
 * square). */
static void noisy_m1(le_meld_osc* o, float m1) {
  float s;
  if (m1 <= 0.5f) {
    s = m1 + m1;
  } else {
    float t = fminf(fmaxf(m1, 0.5f), 1.0f) + -0.5f;
    t = t + t;
    s = (1.0f - t) + t * 1.79999995f;
  }
  le_meld_noisy_lane* l = o->s.noisy.lane;
  mo_pair(s, 2, &l[0].ia, &l[0].wa, &l[0].ib, &l[0].wb);
  l[1].ia = l[0].ia;
  l[1].wa = l[0].wa;
  l[1].ib = l[0].ib;
  l[1].wb = l[0].wb;
}

/* Macro 2: the spread 2 (2 max(M2 - 0.5, 0))^2 Hz, the pull
 * 1 - 2 min(M2, 0.5), the noise level 0.1 + 0.9 M2. */
static void noisy_m2(le_meld_osc* o, float m2) {
  float t = fminf(fmaxf(m2, 0.5f), 1.0f) + -0.5f;
  t = t + t;
  t = fmaf(1.0f - t, 0.0f, t);
  t = t * t;
  float l = fminf(fmaxf(m2, 0.0f), 0.5f);
  l = l + l;
  o->s.noisy.lock = (1.0f - l) + l * 0.0f;
  const float level = fmaf(1.0f - m2, 0.100000001f, m2);
  o->s.noisy.m2 = m2;
  o->s.noisy.spread = t + t;
  o->s.noisy.lane[0].level = level;
  o->s.noisy.lane[1].level = level;
  noisy_tune(o);
}

static void noisy_set(le_meld_osc* o, float hz, float m1, float m2) {
  if (o->s.noisy.fresh || m1 != o->s.noisy.m1_in) noisy_m1(o, m1);
  if (o->s.noisy.fresh || m2 != o->s.noisy.m2_in) noisy_m2(o, m2);
  o->s.noisy.m1_in = m1;
  o->s.noisy.m2_in = m2;
  o->s.noisy.fresh = 0;
  o->s.noisy.hz = hz;
  noisy_tune(o);
}

/* The note start: the phases, the high-passes and the shaper; the
 * resampler runs on. */
static void noisy_reset(le_meld_osc* o, float phase) {
  for (int k = 0; k < 2; ++k) {
    o->s.noisy.lane[k].ph = phase;
    o->s.noisy.lane[k].ic1 = o->s.noisy.lane[k].ic2 = 0.0f;
  }
  o->s.noisy.hph = phase;
  o->s.noisy.sf = o->s.noisy.sx = 0.0f;
}

/* One lane's sample with the burst scaled by `mod`. */
static float noisy_lane(le_meld_noisy_lane* l, float mod) {
  const float p = l->ph, inc = l->inc;
  const float n = p + inc;
  l->ph = n >= 1.0f ? n + -1.0f : n;
  const float dt = fabsf(inc);
  /* the gate: a unipolar pulse, high for max(inc, 0.1) of the cycle */
  const float duty = fmaxf(inc, 0.100000001f);
  float sq = p < duty ? 1.0f : -1.0f;
  sq = fmaf(basic_blep(p, dt), 2.0f, sq);
  sq = fmaf(basic_blep(basic_from(p, duty), dt), -2.0f, sq);
  const float gate = fmaf(sq, 0.5f, 0.5f);
  const float x = l->level * gate * mod * noisy_noise(l);
  /* the high-pass: a trapezoidal state-variable filter, damping 10 */
  const float g = l->g * 0.5f;
  const float gk = g + 10.0f;
  const float h = g / fmaf(g, gk, 1.0f);
  const float v = x - l->ic2;
  const float d1 = h * fmaf(-gk, l->ic1, v);
  const float d2 = h * fmaf(g, v, l->ic1);
  const float band = l->ic1 + d1, low = l->ic2 + d2;
  l->ic1 = fmaf(d1, 2.0f, l->ic1);
  l->ic2 = fmaf(d2, 2.0f, l->ic2);
  const float hp = fmaf(band, -10.0f, x) - low;
  return hp + fmaf(l->wa, dual_shape(l->ia + 1, p, inc), l->wb * dual_shape(l->ib + 1, p, inc));
}

/* The shaper's fold of x to [-pi/2, pi/2]: x less its whole turns (2 pi
 * in two parts), then folded as the sine's phase is. */
static float noisy_fold(float x) {
  const float k = floorf(x / 6.28318548f);
  float r = fmaf(-k, 6.28125f, x);
  return fmaf(-k, 0.00193530717f, r);
}

/* sin(x) through first-order antiderivative anti-aliasing: the difference
 * of 1 - cos over the input's step, or sin of the midpoint when the step
 * is below 1e-4. 1 - cos is the integral of the sine polynomial: its
 * coefficients over 2, 4, 6 and 8, the third one ulp below that quotient,
 * as in Live's Meld. */
static float noisy_shaper(le_meld_osc* o, float x) {
  const float xp = o->s.noisy.sx;
  const float r = noisy_fold(x);
  float t = (1.0f - fabsf(2.0f - fabsf(fmaf(r, 0.636619747f, -3.0f)))) * 1.57079637f;
  t = t * t;
  float c = fmaf(t, -2.28557092e-05f, 0.00138413743f);
  c = fmaf(t, c, -0.0416623726f);
  c = fmaf(t, c, 0.499999166f);
  const float v = t * c;
  const float F = fabsf(r + -3.14159274f) <= 1.57079637f ? 2.0f - v : v;
  const float rm = noisy_fold((x + xp) * 0.5f);
  const float u = (1.0f - fabsf(2.0f - fabsf(fmaf(rm, 0.636619747f, -3.0f)))) * 1.57079637f;
  const float u2 = u * u;
  float s = fmaf(u2, -0.000182845673f, 0.00830482505f);
  s = fmaf(u2, s, -0.166649491f);
  s = fmaf(u2, s, 0.999998331f);
  s = u * s;
  const float q = (F - o->s.noisy.sf) / (x - xp);
  o->s.noisy.sf = F;
  o->s.noisy.sx = x;
  return fabsf(x - xp) < 9.99999975e-05f ? s : q;
}

/* One core sample. */
static float noisy_core(le_meld_osc* o) {
  /* above Macro 2 = 0.75 the bursts and the drive follow a parabolic sine
   * at f/2 */
  float b = (fminf(fmaxf(o->s.noisy.m2, 0.75f), 1.0f) + -0.75f) * 4.0f;
  b = fmaf(1.0f - b, 0.0f, b);
  const float hp = o->s.noisy.hph;
  const float hn = hp + o->s.noisy.hinc;
  o->s.noisy.hph = hn >= 1.0f ? hn + -1.0f : hn;
  const float at = fabsf(0.5f - hp);
  const float v = copysignf(at * (0.5f - at) * 16.0f, 0.5f - hp);
  const float mod = fmaf(-fmaf(v, 0.5f, 0.5f), b, 1.0f);
  const float y = noisy_lane(&o->s.noisy.lane[0], mod) + noisy_lane(&o->s.noisy.lane[1], mod);
  /* the second lane's pull to the first */
  const float p1 = o->s.noisy.lane[0].ph, p2 = o->s.noisy.lane[1].ph;
  float d = p1 - p2;
  if (fabsf(p1 - p2) > 0.5f) d = -d;
  const float p = fmaf(o->s.noisy.pull * d, o->s.noisy.lock, p2);
  o->s.noisy.lane[1].ph = p - floorf(p);
  /* the drive, 0.8 to 4 */
  const float dd = mod * o->s.noisy.depth;
  return noisy_shaper(o, y * fmaf(1.0f - dd, 0.800000012f, dd * 4.0f));
}

/* The resampler: a phase steps by 44100 / rate per host sample; each wrap
 * makes one core sample, written backwards into a ring of five, and the
 * output is the 4-point cubic between the newest two at 2 - phase. */
static float noisy_tick(le_meld_osc* o) {
  if (!o->s.noisy.ron) return noisy_core(o);
  float* ring = o->s.noisy.ring;
  const float p0 = o->s.noisy.rpos;
  const float n = p0 + o->s.noisy.rinc;
  o->s.noisy.rpos = n >= 1.0f ? n + -1.0f : n;
  if (p0 <= o->s.noisy.rprev) {
    const float y = noisy_core(o);
    if (o->s.noisy.rwi == 0) o->s.noisy.rwi = 5;
    ring[--o->s.noisy.rwi] = y;
  }
  o->s.noisy.rprev = p0;
  const double u = 2.0 - (double)p0;
  const uint64_t whole = (uint64_t)u;
  const int32_t k = o->s.noisy.rwi + (int32_t)whole;
  const float t = (float)(u - (double)whole);
  const float ym1 = ring[k - 1 < 5 ? k - 1 : k - 6];
  const float y0 = ring[k < 5 ? k : k - 5];
  const float y1 = ring[k + 1 < 5 ? k + 1 : k - 4];
  const float y2 = ring[k + 2 < 5 ? k + 2 : k - 3];
  const float c1 = (y1 - ym1) * 0.5f;
  const float c3 = fmaf(y2 - ym1, 0.5f, (y0 - y1) * 1.5f);
  const float c2 = (c1 + (ym1 - y0)) - c3;
  float y = fmaf(t, c3, c2);
  y = fmaf(t, y, c1);
  y = fmaf(t, y, y0);
  const float w = o->s.noisy.rdry;
  return fmaf(1.0f - w, y, y0 * w);
}

/* ---- Swarm and Chord's shared parts ---- */

/* basic_blep, basic_from, basic_blamp and mm_sin on four phases at once,
 * operation for operation. */
static inline le_f4 sc_blep4(le_f4 p, le_f4 dt) {
  const le_f4 edge = 1.0f - dt;
  const le_u4 near = (le_u4)(p < dt), far = (le_u4)(p > edge);
  if (!le_u4_any(near | far)) return le_f4_set1(0.0f);
  const le_f4 a = p / dt + -1.0f;
  const le_f4 b = (p - edge) / dt;
  return (le_f4_keep(b * b, far) + le_f4_keep(0.0f - a * a, near)) * 0.5f;
}

static inline le_f4 sc_from4(le_f4 p, float at) {
  const le_f4 q = p + -at;
  return le_f4_pick((le_u4)(q < 0.0f), q + 1.0f, q);
}

static inline le_f4 sc_blamp4(le_f4 p, le_f4 dt) {
  const le_u4 near = (le_u4)(p < dt), far = (le_u4)(p > 1.0f - dt);
  if (!le_u4_any(near | far)) return le_f4_set1(0.0f);
  const le_f4 a = p / dt + -1.0f;
  const le_f4 b = (p + -1.0f) / dt + 1.0f;
  return (le_f4_keep(b * b * b, far) + le_f4_keep(0.0f - a * a * a, near)) / 6.0f;
}

static inline le_f4 sc_sin4(le_f4 p) {
  const le_f4 up = le_f4_fma(p, le_f4_set1(4.0f), le_f4_set1(-3.0f));
  const le_f4 t = (1.0f - le_f4_abs(2.0f - le_f4_abs(up))) * 1.57079637f;
  const le_f4 t2 = t * t;
  le_f4 c = le_f4_fma(t2, le_f4_set1(-0.000182845673f), le_f4_set1(0.00830482505f));
  c = le_f4_fma(t2, c, le_f4_set1(-0.166649491f));
  c = le_f4_fma(t2, c, le_f4_set1(0.999998331f));
  return t * c;
}

/* The saw both play: 2p below half a cycle, 2(p - 1) above, with the
 * two-sample correction at the step (basic_blep halved, doubled back
 * without fusing). Swarm Saw and Chord use it. */
static inline le_f4 sc_saw4(le_f4 p, le_f4 dt) {
  const le_f4 a = le_f4_pick((le_u4)(0.5f > p), p, p + -1.0f);
  const le_f4 b = sc_blep4(sc_from4(p, 0.5f), dt);
  return (a + a) - (b + b);
}

/* A step of four phases: up by the increment, less a whole cycle past 1.
 * Returns the phases before it. */
static inline le_f4 sc_advance4(float* ph, le_f4 inc) {
  const le_f4 p = le_f4_load(ph);
  const le_f4 n = p + inc;
  le_f4_store(ph, le_f4_pick((le_u4)(n >= 1.0f), n + -1.0f, n));
  return p;
}

/* The odd polynomial of the quarter sine, sin(t) for t in [0, pi/2]. */
static float sc_qsin(float t) {
  const float t2 = t * t;
  float c = fmaf(t2, -0.000182845673f, 0.00830482505f);
  c = fmaf(t2, c, -0.166649491f);
  c = fmaf(t2, c, 0.999998331f);
  return t * c;
}

/* Conversions to an unsigned whole number: rounded half away from zero,
 * and floored, both 0 below zero. */
static uint64_t sc_round_u(float x) { return x > 0.0f ? (uint64_t)roundf(x) : 0u; }
static uint64_t sc_floor_u(float x) { return x > 0.0f ? (uint64_t)floorf(x) : 0u; }

/* A crossfade position in [0, 1]: |p| folded to a triangle of period 2. */
static float sc_fold(float p) {
  float x = fabsf(p);
  x = fmaf(floorf(x * 0.5f), -2.0f, x);
  return x < 1.0f ? x : 2.0f - x;
}

/* ---- Swarm ---- */

/* Swarm Sine, Triangle, Saw and Square are one design, identical but for
 * the wave.
 *
 * 24 oscillators in two sets of 12. Every 32 samples an update moves 12
 * drift lanes and sets each oscillator's frequency: set A's lane k plays
 * f r_A,k (1 + d x_k), set B's f r_B,k (1 - d x_k), with d = 0.13 M1^2 +
 * 0.002, both clamped to rate/2. Macro 2 (ramped over 5 ms) chooses the
 * two stacks of 12 ratios: set A holds an even stack, set B an odd one,
 * weighted linearly. The weighted sum is scaled by 1/sqrt(12).
 *
 * Randomness: a four-lane xorshift (shifts 10, 13, 10 on each lane's two
 * words) draws every phase and drift segment. Live's Meld seeds it
 * differently whenever the oscillator is built, so it differs between
 * instances and voices, and the renders of a preset in fresh instances
 * differ from their first sample (fit9 swarm-c6-*-r2/-r3). Segno seeds the
 * generator from the oscillator's own seed, so no Swarm render can null
 * against Live's.
 *
 * The scale-aware path (the ratios quantised to the scale the frequency
 * carries) is not here: Segno's engine passes no scale. */

/* The 9 voicing stacks of 12 frequency ratios each: the values Live's
 * Meld uses (it has no rule for them). Lane k of a stack is set A's or
 * set B's oscillator k. */
#define MO_STACKS 9
static const float kStacks[MO_STACKS][LE_MELD_SWARM_LANES] = {
    {1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1},
    {1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2},
    {0.5f, 0.5f, 1, 1, 2, 2, 4, 4, 0.5f, 1, 2, 4},
    {0.5f, 0.666666687f, 1, 1, 2, 2, 3, 4, 0.5f, 0.666666687f, 3, 4},
    {0.5f, 0.666666687f, 1, 1, 0.5f, 0.666666687f, 1.5f, 3, 1.5f, 2, 2, 3},
    {1.5f, 0.666666687f, 4, 1.33333337f, 0.5f, 0.666666687f, 1, 1.33333337f, 1.5f, 2, 3, 4},
    {0.5f, 1.5f, 0.666666687f, 1.33333337f, 2, 3, 4, 5, 1.5f, 3, 4, 5},
    {0.5f, 1.20000005f, 1, 5, 1.66666663f, 0.666666687f, 8, 1.33333337f, 1.5f, 3, 4, 6},
    {0.5f, 0.5f, 0.25f, 1, 3, 4, 9, 15, 8, 12, 16, 11},
};
#define MO_SWARM_UPDATE 32

/* One step of each of the generator's four lanes: the new second word,
 * its top 23 bits made a float in [2, 4). */
static void swarm_draw(le_meld_osc* o, float f[4]) {
  for (int l = 0; l < 4; ++l) {
    const uint32_t t = o->s.swarm.gx[l] ^ (o->s.swarm.gx[l] << 10);
    const uint32_t y = o->s.swarm.gy[l];
    o->s.swarm.gx[l] = y;
    const uint32_t n = y ^ (y >> 10) ^ t ^ (t >> 13);
    o->s.swarm.gy[l] = n;
    const uint32_t u = (n >> 9) | 0x40000000u;
    memcpy(&f[l], &u, sizeof(f[l]));
  }
}

/* The generator's eight words, in lane order, first words then second;
 * a lane whose words are both zero gets an all-ones first word. */
static void swarm_seed(le_meld_osc* o) {
  for (int l = 0; l < 4; ++l) o->s.swarm.gx[l] = mo_next(&o->rng);
  for (int l = 0; l < 4; ++l) o->s.swarm.gy[l] = mo_next(&o->rng);
  for (int l = 0; l < 4; ++l) {
    if ((o->s.swarm.gx[l] | o->s.swarm.gy[l]) == 0) o->s.swarm.gx[l] = 0xFFFFFFFFu;
  }
}

/* Six draws, one per group of four oscillators (set A's three groups,
 * then set B's), each a phase in [0, 1). */
static void swarm_phases(le_meld_osc* o) {
  for (int j = 0; j < 6; ++j) {
    float f[4];
    swarm_draw(o, f);
    for (int l = 0; l < 4; ++l) o->s.swarm.ph[4 * j + l] = (f[l] + -3.0f) * 0.5f + 0.5f;
  }
}

/* The stacks and weights at Macro 2 = m: p = 8 m, set A the even stack
 * 2 round(p/2), set B the odd one 2 floor(p/2) + 1, both at most 8, set
 * B's weight p folded into [0, 1]. */
static void swarm_stacks(le_meld_osc* o, float m) {
  const float p = m * 8.0f;
  const float h = p * 0.5f;
  uint64_t a = sc_round_u(h) * 2u;
  uint64_t b = sc_floor_u(h) * 2u + 1u;
  if (a > 8u) a = 8u;
  if (b > 8u) b = 8u;
  const float x = sc_fold(p);
  o->s.swarm.wa = 1.0f - x;
  o->s.swarm.wb = x;
  memcpy(o->s.swarm.ra, kStacks[a], sizeof(o->s.swarm.ra));
  memcpy(o->s.swarm.rb, kStacks[b], sizeof(o->s.swarm.rb));
}

/* The update: per group of four drift lanes, each value moves one step;
 * when any lane of the group has reached its target, the group draws a
 * segment length (a whole number of updates between the bounds) and a
 * new target in [-1, 1), and every lane that reached its target restarts
 * from it towards the new one (its step from where it overshot to). Then
 * the frequencies. */
static void swarm_update(le_meld_osc* o) {
  const float top = o->rate * 0.5f;
  const float hz = o->hz;
  const float depth = o->s.swarm.depth;
  for (int g = 0; g < 3; ++g) {
    float* pos = &o->s.swarm.pos[4 * g];
    float* to = &o->s.swarm.to[4 * g];
    float* step = &o->s.swarm.step[4 * g];
    float* dir = &o->s.swarm.dir[4 * g];
    int reached[4];
    int any = 0;
    for (int l = 0; l < 4; ++l) {
      pos[l] = pos[l] + step[l];
      reached[l] = pos[l] * dir[l] >= dir[l] * to[l];
      any |= reached[l];
    }
    if (any) {
      float f[4], len[4];
      swarm_draw(o, f);
      for (int l = 0; l < 4; ++l) {
        const float u = ((f[l] + -3.0f) + 1.0f) * 0.5f;
        len[l] = floorf(o->s.swarm.longest * u + (1.0f - u) * o->s.swarm.shortest);
      }
      swarm_draw(o, f);
      for (int l = 0; l < 4; ++l) {
        const float t = f[l] + -3.0f;
        const float s = (t - pos[l]) / len[l];
        if (reached[l]) {
          pos[l] = to[l];
          step[l] = s;
          to[l] = t;
        }
        dir[l] = step[l] >= 0.0f ? 1.0f : -1.0f;
      }
    }
    for (int l = 0; l < 4; ++l) {
      const int32_t k = 4 * g + l;
      const float xd = pos[l] * depth;
      const float fa = fminf(o->s.swarm.ra[k] * hz * (xd + 1.0f), top);
      const float fb = fminf(o->s.swarm.rb[k] * hz * (1.0f - xd), top);
      o->s.swarm.inc[k] = fa / o->rate;
      o->s.swarm.inc[LE_MELD_SWARM_LANES + k] = fb / o->rate;
    }
  }
}

/* The wave at four phases (read before their step) with increments inc. */
static inline le_f4 swarm_wave(int32_t type, le_f4 p, le_f4 inc) {
  const le_f4 dt = le_f4_abs(inc);
  switch (type) {
    case LE_MELD_OSC_SWARM_SINE:
      return sc_sin4(p);
    case LE_MELD_OSC_SWARM_TRIANGLE: {
      /* the triangle with a corner correction at a quarter and three
       * quarters of the cycle */
      const le_f4 d8 = dt * 8.0f;
      const le_f4 t = 1.0f - le_f4_abs(2.0f - le_f4_abs(p * 4.0f + -3.0f));
      const le_f4 b1 = d8 * sc_blamp4(sc_from4(p, 0.25f), dt);
      const le_f4 b2 = d8 * sc_blamp4(sc_from4(p, 0.75f), dt);
      return b2 + (t - b1);
    }
    case LE_MELD_OSC_SWARM_SAW:
      return sc_saw4(p, dt);
    default: {
      /* the square, +1 below half a cycle, corrected at both steps */
      const le_f4 one = le_f4_set1(1.0f);
      const le_f4 b0 = sc_blep4(p, dt);
      const le_f4 bh = sc_blep4(sc_from4(p, 0.5f), dt);
      return (le_f4_pick((le_u4)(0.5f > p), one, -one) + (b0 + b0)) - (bh + bh);
    }
  }
}

static float swarm_tick(le_meld_osc* o) {
  if (--o->s.swarm.left == 0) {
    swarm_update(o);
    o->s.swarm.left = MO_SWARM_UPDATE;
  }
  if (o->s.swarm.m2.left != 0) {
    mm_ramp_tick(&o->s.swarm.m2);
    swarm_stacks(o, o->s.swarm.m2.cur);
  }
  const float wa = o->s.swarm.wa, wb = o->s.swarm.wb;
  le_f4 acc = le_f4_set1(0.0f);
  for (int32_t ka = 0; ka < LE_MELD_SWARM_LANES; ka += 4) {
    const int32_t kb = LE_MELD_SWARM_LANES + ka;
    const le_f4 ia = le_f4_load(&o->s.swarm.inc[ka]), ib = le_f4_load(&o->s.swarm.inc[kb]);
    const le_f4 pa = sc_advance4(&o->s.swarm.ph[ka], ia);
    const le_f4 pb = sc_advance4(&o->s.swarm.ph[kb], ib);
    acc = acc + (wa * swarm_wave(o->type, pa, ia) + wb * swarm_wave(o->type, pb, ib));
  }
  return ((acc[0] + acc[1]) + (acc[2] + acc[3])) * 0.288675129f;
}

/* A new oscillator's state: a fresh seed, six phase draws, the drift at
 * rest (direction up), the segment bounds 0.3229 s and 0.6458 s in
 * updates (at least 1), Macro 2 at 0, an update on the next sample. */
static void swarm_init(le_meld_osc* o) {
  swarm_seed(o);
  swarm_phases(o);
  const float per = o->rate * 0.03125f;
  o->s.swarm.shortest = fmaxf(per * 0.322893113f, 1.0f);
  o->s.swarm.longest = fmaxf(per * 0.645786226f, 1.0f);
  for (int k = 0; k < LE_MELD_SWARM_LANES; ++k) o->s.swarm.dir[k] = 1.0f;
  o->s.swarm.left = 1;
  swarm_stacks(o, 0.0f);
}

/* Macro 1 sets the detune depth at once; Macro 2 ramps over 5 ms. */
static void swarm_set(le_meld_osc* o, float m1, float m2) {
  o->s.swarm.depth = fmaf(m1 * 0.13f, m1, 0.002f);
  if (o->c2) mm_ramp_set(&o->s.swarm.m2, m2, o->ramp_n);
}

/* The type set: Macro 2 jumps to its target and the stacks follow. */
static void swarm_snap(le_meld_osc* o) {
  mm_ramp_snap(&o->s.swarm.m2);
  swarm_stacks(o, o->s.swarm.m2.cur);
}

/* A note start ignores the phase it is given: six new phase draws, the
 * type set's snap and an update on the next sample. */
static void swarm_reset(le_meld_osc* o) {
  swarm_phases(o);
  o->s.swarm.left = 1;
  swarm_snap(o);
}

/* ---- Chord ---- */

/* Chord.
 *
 * Eight saws, two chords of four tones. The macros take effect at the
 * next update, every 32 samples, with no ramp. Macro 1 picks one of 13
 * chord types (floor(12 M1)), each three or four degrees of the scale
 * above the root; a three-tone chord's fourth tone is its first an
 * octave up. Macro 2 is the inversion: p = 7 M2, chord A the even
 * inversion 2 round(p/2), chord B the odd one 2 floor(p/2) + 1, both at
 * most 7, crossfaded with equal power by p folded into [0, 1]. Without a
 * scale from the engine (Segno passes none) the scale is Major on the
 * note's pitch class, the note maps to a fractional degree, each tone's
 * degree back to a note and the note to 440 2^((n - 69)/12) times the
 * engine's pitch ratio, clamped to rate/2. The sum is scaled by 0.3. */

/* The 13 chord types, as degrees above the note in its scale (3 or 4
 * tones; -1 ends a shorter chord): triad, seventh, added ninth, the sixth
 * voicings, the sus4 and sus2 families, added tenth. The values Live's
 * Meld uses (it has no rule for them). */
#define MO_CHORDS 13
static const int8_t kChords[MO_CHORDS][4] = {
    {0, 2, 4, -1}, {0, 2, 4, 6}, {0, 2, 4, 8}, {0, 2, 5, -1}, {0, 3, 5, -1},
    {0, 3, 4, -1}, {0, 3, 4, 6}, {0, 3, 4, 8}, {0, 1, 5, -1}, {0, 1, 4, -1},
    {0, 1, 4, 6},  {0, 1, 4, 8}, {0, 2, 4, 9},
};
/* The major scale's steps (Live's default scale). */
#define MO_SCALE 7
static const int8_t kMajor[MO_SCALE] = {0, 2, 4, 5, 7, 9, 11};
#define MO_CHORD_UPDATE 32

/* The note of whole degree k of the scale whose degree 0 is `base`. */
static int32_t chord_scale_note(int32_t k, int32_t base) {
  const int32_t q = (k + MO_SCALE * 1024) / MO_SCALE - 1024;
  return kMajor[k - q * MO_SCALE] + base + q * 12;
}

/* Note x as a degree of the scale on `root` (degree 0 two octaves above
 * the root's lowest note): the nearest scale step within x's octave
 * (wrapping to the octave above or below when that is nearer), then the
 * fraction of the way to the neighbouring step on x's side. */
static float chord_degree(float x, int32_t root) {
  const int32_t base = root + 24;
  const float d = x - (float)base;
  const int32_t oct = (int32_t)floorf(d / 12.0f);
  const float rem = d - (float)(oct * 12);
  float best = 12.0f;
  int32_t near = 0;
  for (int32_t j = MO_SCALE - 1; j >= 0; --j) {
    const float a = fabsf(rem - (float)kMajor[j]);
    if (a <= best) {
      near = j;
      best = a;
    }
  }
  int32_t adj = 0;
  if (near == MO_SCALE - 1) {
    if (fabsf(rem - (float)(kMajor[0] + 12)) < best) {
      near = 0;
      adj = 1;
    }
  } else if (near == 0) {
    if (fabsf(rem - (float)(kMajor[MO_SCALE - 1] - 12)) <= best) {
      near = MO_SCALE - 1;
      adj = -1;
    }
  }
  const int32_t k = near + (adj + oct) * MO_SCALE;
  const int32_t nk = chord_scale_note(k, base);
  if ((float)nk - x > 0.0f) {
    const int32_t lo = chord_scale_note(k - 1, base);
    return (x - (float)lo) / (float)(nk - lo) + (float)(k - 1);
  }
  const int32_t hi = chord_scale_note(k + 1, base);
  return (x - (float)nk) / (float)(hi - nk) + (float)k;
}

/* Degree s back to a note, between the notes of its floor and ceiling. */
static float chord_note(float s, int32_t root) {
  const int32_t base = root + 24;
  const float lo = floorf(s);
  const float nf = (float)chord_scale_note((int32_t)lo, base);
  const float nc = (float)chord_scale_note((int32_t)ceilf(s), base);
  const float f = s - lo;
  return fmaf(nc, f, (1.0f - f) * nf);
}

/* The four degrees of chord `type` at inversion `inv`: the chord rotated
 * upward, a missing fourth tone the first an octave up. */
static void chord_voicing(int32_t type, uint64_t inv, uint64_t deg[4]) {
  const uint64_t n = kChords[type][3] < 0 ? 3u : 4u;
  for (uint64_t k = 0; k < n; ++k) {
    const uint64_t i = inv + k;
    deg[k] = (uint64_t)kChords[type][i % n] + (i / n) * MO_SCALE;
  }
  for (uint64_t k = n; k < 4; ++k) deg[k] = deg[k - n] + MO_SCALE;
}

static void chord_update(le_meld_osc* o) {
  const float m1 = o->s.chord.m1, m2 = o->s.chord.m2;
  const float p = m2 * 7.0f;
  const float h = p * 0.5f;
  uint64_t ie = sc_round_u(h) * 2u;
  uint64_t io = sc_floor_u(h) * 2u + 1u;
  if (ie > 7u) ie = 7u;
  if (io > 7u) io = 7u;
  const float x = sc_fold(p);
  o->s.chord.wa = sc_qsin((1.0f - x) * 1.57079637f);
  o->s.chord.wb = sc_qsin(x * 1.57079637f);
  /* the root: the note's pitch class */
  const float note = o->note;
  int32_t r = (int32_t)note % 12 + 12;
  r = r - ((r & 0xff) / 12) * 12;
  const int32_t root = r & 0xff;
  const float base = chord_degree(note, root);
  uint64_t type = (uint64_t)fmaxf(fmaf(1.0f - m1, 0.0f, m1 * 12.0f), 0.0f);
  if (type > MO_CHORDS - 1) type = MO_CHORDS - 1;
  uint64_t da[4], db[4];
  chord_voicing((int32_t)type, ie, da);
  chord_voicing((int32_t)type, io, db);
  /* the pitch ratio the engine passes apart from the note (detune and
   * continuous Pitch): ((2^x 440) x ratio) */
  const float ratio = o->ratio;
  const float top = o->rate * 0.5f;
  for (int t = 0; t < 4; ++t) {
    const float na = chord_note(base + (float)da[t], root);
    const float nb = chord_note(base + (float)db[t], root);
    const float fa = fminf(mm_exp2((na + -69.0f) / 12.0f) * 440.0f * ratio, top);
    const float fb = fminf(mm_exp2((nb + -69.0f) / 12.0f) * 440.0f * ratio, top);
    o->s.chord.inc[t] = fa / o->rate;
    o->s.chord.inc[4 + t] = fb / o->rate;
  }
}

static float chord_tick(le_meld_osc* o) {
  if (--o->s.chord.left == 0) {
    chord_update(o);
    o->s.chord.left = MO_CHORD_UPDATE;
  }
  const float wa = o->s.chord.wa, wb = o->s.chord.wb;
  const le_f4 ia = le_f4_load(&o->s.chord.inc[0]), ib = le_f4_load(&o->s.chord.inc[4]);
  const le_f4 pa = sc_advance4(&o->s.chord.ph[0], ia);
  const le_f4 pb = sc_advance4(&o->s.chord.ph[4], ib);
  const le_f4 acc = wa * sc_saw4(pa, le_f4_abs(ia)) + wb * sc_saw4(pb, le_f4_abs(ib));
  return ((acc[0] + acc[1]) + (acc[2] + acc[3])) * 0.3f;
}

/* A note start: every saw at the given phase, an update on the next
 * sample. */
static void chord_reset(le_meld_osc* o, float phase) {
  for (int t = 0; t < LE_MELD_CHORD_TONES; ++t) o->s.chord.ph[t] = phase;
  o->s.chord.left = 1;
}

/* ---- the random generators (Tarp, Extratone, Filtered Noise, Bitgrunge,
 * Crackle, Rain, Bubble) ---- */

/* The two-word xorshift (10, 13, 10) every one of these types draws from
 * (rng-01 section 0). Live's Meld seeds each one differently when the
 * oscillator is built: the states measured from Live's renders differ
 * between instances and voices. So the noise differs between instances
 * and voices, and Segno seeds from the oscillator's own generator. */
static void mo_g_seed(uint32_t* x, uint32_t* y, uint32_t* rng) {
  *x = mo_next(rng);
  *y = mo_next(rng);
  if (*x == 0 && *y == 0) *x = 0xFFFFFFFFu;
}

static uint32_t mo_g_next(uint32_t* x, uint32_t* y) {
  const uint32_t t = *x ^ (*x << 10);
  *x = *y;
  *y = *y ^ (*y >> 10) ^ t ^ (t >> 13);
  return *y;
}

/* The draw as a float in [-1, 1): the top 23 bits as the mantissa of
 * [2, 4), minus 3. */
static float mo_g_bipolar(uint32_t y) {
  const uint32_t u = (y >> 9) | 0x40000000u;
  float f;
  memcpy(&f, &u, sizeof(f));
  return f + -3.0f;
}

/* The rational tan of x in [0, pi/2). */
static float mo_ltan(float x) {
  const float x2 = x * x;
  const float num = x * fmaf(x2, -0.0965246111f, 0.999999464f);
  return num / fmaf(x2, fmaf(x2, 0.0099818781f, -0.429867268f), 1.0f);
}

/* 2 tan(w / 2) for the frequency f at `rate`, w clamped below pi. */
static float mo_ltan2(float f, float rate) {
  const float w = fminf(f * 6.28318548f / rate, 3.13373876f);
  const float t = mo_ltan(w * 0.5f);
  return t + t;
}

/* One sample of the state-variable filter: g2 = 2 tan(w/2) halved, k
 * the damping; returns lp, *bp and *hp. */
static float mo_lsvf(float* s, float x, float g2, float k, float* bp, float* hp) {
  const float g = g2 * 0.5f;
  const float gk = g + k;
  const float a = g / fmaf(g, gk, 1.0f);
  const float v3 = x - s[1];
  const float d1 = a * fmaf(-gk, s[0], v3);
  const float d2 = a * fmaf(g, v3, s[0]);
  const float v1 = s[0] + d1;
  const float v2 = s[1] + d2;
  s[0] = fmaf(d1, 2.0f, s[0]);
  s[1] = fmaf(d2, 2.0f, s[1]);
  if (bp != 0) *bp = v1;
  if (hp != 0) *hp = fmaf(-k, v1, x) - v2;
  return v2;
}

/* A fast log2 of x > 0: the exponent bits plus a rational in the
 * mantissa (as Crackle's Macro 1 uses it). */
static float mo_flog2(float x) {
  uint32_t b;
  memcpy(&b, &x, sizeof(b));
  const uint32_t mb = (b & 0x007FFFFFu) | 0x3F800000u;
  float m;
  memcpy(&m, &mb, sizeof(m));
  m = m + -1.0f;
  const float e = (float)(((int32_t)b >> 23) - 127);
  float c = fmaf(m, -0.0384236239f, 0.388326496f);
  c = fmaf(m, c, 2.11962175f);
  return (m * c) / (m + 1.46952462f) + e;
}

/* b^k as the fast pow takes it: b clamped to 1e-6, its log2 times k
 * through mm_exp2. */
static float mo_fpow(float b, float k) { return mm_exp2(mo_flog2(fmaxf(b, 9.99999997e-07f)) * k); }

/* 1 - 2^x with x rounded half away for the whole part, x in [-127, 128]
 * (Crackle's burst decay). */
static float mo_one_minus_exp2(float x) {
  const float y = x < -127.0f ? -127.0f : fminf(x, 128.0f);
  const int32_t i = (int32_t)(y + copysignf(0.5f, y));
  const float f = y - (float)i;
  const uint32_t pb = 0x3F800000u + ((uint32_t)i << 23);
  float p;
  memcpy(&p, &pb, sizeof(p));
  float c = fmaf(f, 0.00960058719f, 0.0559529476f);
  c = fmaf(f, c, 0.240240544f);
  c = fmaf(f, c, 0.693118572f);
  return -((f * c) * p) - (p + -1.0f);
}

/* The upsampler (Bitgrunge's; on when the core rate is below the host
 * rate, a ring of 5). The phase steps by core rate / host rate; a sample
 * whose phase before the step is not above the last one's (a wrap) runs
 * the core once and writes the result backwards into the ring. The
 * output is a Hermite read at t = frac(2 - phase), in double, between
 * ring entries j - 1 .. j + 2 from the newest. */
static void mo_up_init(le_meld_up* u, float crate, float rate) {
  memset(u, 0, sizeof(*u));
  u->last = 1.0f;
  u->on = crate < rate;
  if (u->on) u->inc = crate / rate;
}

/* The note start: the phase and the ring, not the ring position. */
static void mo_up_reset(le_meld_up* u) {
  u->last = 1.0f;
  u->ph = 0.0f;
  memset(u->ring, 0, sizeof(u->ring));
}

static float mo_up_tick(le_meld_up* u, le_meld_osc* o, float (*core)(le_meld_osc*)) {
  if (!u->on) return core(o);
  const float ph = u->ph;
  const float n = ph + u->inc;
  u->ph = n >= 1.0f ? n + -1.0f : n;
  if (!(ph > u->last)) {
    const float y = core(o);
    const int32_t i = u->idx == 0 ? 5 : u->idx;
    u->idx = i - 1;
    u->ring[i - 1] = y;
  }
  u->last = ph;
  const double d = 2.0 - (double)ph;
  const uint64_t whole = (uint64_t)d;
  const int64_t j = (int64_t)u->idx + (int64_t)whole;
  const float* r = u->ring;
  const float ym = r[(j - 1) - ((j - 1) < 5 ? 0 : 5)];
  const float y0 = r[j - (j < 5 ? 0 : 5)];
  const float y1 = r[(j + 1) - ((j + 1) < 5 ? 0 : 5)];
  const float y2 = r[(j + 2) - ((j + 2) < 5 ? 0 : 5)];
  const float t = (float)(d - (double)whole);
  const float c1 = (y1 - ym) * 0.5f;
  const float c3 = fmaf(y2 - ym, 0.5f, (y0 - y1) * 1.5f);
  const float c2 = (c1 + (ym - y0)) - c3;
  float v = fmaf(t, c3, c2);
  v = fmaf(t, v, c1);
  v = fmaf(t, v, y0);
  return fmaf(1.0f - 0.0f, v, y0 * 0.0f);
}

/* ---- Filtered Noise ---- */

/* Filtered Noise: the note start clears both filters. White noise from
 * the generator times the gain, a low-pass then a high-pass. */
static void fnoise_coefs(le_meld_osc* o) {
  const float rate = o->rate, m2 = o->s.fnoise.m2;
  const float b = (fminf(fmaxf(m2, 0.75f), 1.0f) + -0.75f) * 4.0f;
  const float a = fminf(fmaxf(m2, 0.0f), 0.75f) / 0.75f;
  float g = fmaf(1.0f - a, 0.300000012f, a);
  g = g * g;
  if (m2 > 0.75f) g = (1.0f - b) + b * -0.25f;
  /* the level: 28 g - 12 dB through 2^(dB / 20 log2 10) */
  o->s.fnoise.gain =
      (1.5f * sqrtf(rate / 44100.0f)) * mm_exp2(fmaf(g, 28.0f, -12.0f) * 0.0500000007f * 3.32192802f);
  float bb = fmaf(1.0f - b, 0.0f, b);
  bb = bb * bb;
  const float k = 1.0f / fmaf(1.0f - bb, 0.5f, bb * 12.0f);
  const float half = rate * 0.5f;
  float fc = o->s.fnoise.hz * o->s.fnoise.m1f;
  {
    const float lim = half < fc ? half : fc;
    fc = fc < 20.0f ? 20.0f : lim;
  }
  /* the width: 2^(6 (1 - a)) either side */
  const float w = mm_exp2(fmaf(1.0f - a, 12.0f, a * 0.0f) * 0.5f);
  float flp = w * fc;
  flp = half < flp ? half : flp;
  o->s.fnoise.g1 = mo_ltan2(flp, rate);
  o->s.fnoise.k1 = k;
  o->s.fnoise.g2 = mo_ltan2(fmaxf(fc / w, 20.0f), rate);
  o->s.fnoise.k2 = k;
}

static void fnoise_init(le_meld_osc* o) {
  mo_g_seed(&o->s.fnoise.gx, &o->s.fnoise.gy, &o->rng);
  o->s.fnoise.m1f = 1.0f;
  fnoise_coefs(o);
}

static void fnoise_set(le_meld_osc* o, float hz, float m1, float m2) {
  o->s.fnoise.hz = hz;
  o->s.fnoise.m1f = mm_exp2(m1 * 4.0f) * 0.25f;
  o->s.fnoise.m2 = m2;
  fnoise_coefs(o);
}

static float fnoise_tick(le_meld_osc* o) {
  const float x =
      o->s.fnoise.gain * mo_g_bipolar(mo_g_next(&o->s.fnoise.gx, &o->s.fnoise.gy));
  const float lp = mo_lsvf(o->s.fnoise.s1, x, o->s.fnoise.g1, o->s.fnoise.k1, 0, 0);
  float hp = 0.0f;
  (void)mo_lsvf(o->s.fnoise.s2, lp, o->s.fnoise.g2, o->s.fnoise.k2, 0, &hp);
  return hp;
}

/* ---- Sub ---- */

/* Sub. Two coupled-form sines at the host rate, the main one at f/2 and
 * the Macro 2 one at f/4, each rescaled to unit length at every frequency
 * call (every control tick). Macro 1 drives a saturator on the biased f/2
 * sine and mixes it in through a 5 Hz DC blocker; Macro 2 adds the f/4
 * sine after both. */

/* e = 2 sin(pi inc), clamped to [-2, 2]; the polynomial sine at inc/2. */
static float sub_coef(float inc) {
  const float s = mm_sin(inc * 0.5f);
  return s < -1.0f ? -2.0f : fminf(s, 1.0f) + fminf(s, 1.0f);
}

/* (x, y) times 1 / |(x, y)|. */
static void sub_unit(float* x, float* y) {
  const float k = 1.0f / sqrtf(*x * *x + *y * *y);
  *x = *x * k;
  *y = *y * k;
}

/* The drive 1 + (8 m)^2 and the mix clamp(3 m, 0, 1) from Macro 1 / 3. */
static void sub_drive(le_meld_osc* o, float m) {
  const float d = m * 8.0f;
  o->s.sub.k = d * d + 1.0f;
  const float w = m * 3.0f;
  o->s.sub.w = w < 0.0f ? 0.0f : fminf(w, 1.0f);
}

static void sub_init(le_meld_osc* o) {
  o->s.sub.x2 = 1.0f;
  o->s.sub.x4 = 1.0f;
  /* the DC blocker: kappa = 2 tan(pi 5 / rate) through the rational tan,
   * b0 = 2 / (kappa + 2), a1 = (kappa - 2) / (kappa + 2) */
  const float x = fminf(31.4159279f / o->rate, 3.13373876f) * 0.5f;
  const float x2 = x * x;
  float kap = x * fmaf(x2, -0.0965246111f, 0.999999464f);
  kap = kap / fmaf(x2, fmaf(x2, 0.0099818781f, -0.429867268f), 1.0f);
  kap = kap + kap;
  o->s.sub.b0 = (kap * 0.0f + 2.0f) / (kap + 2.0f);
  o->s.sub.a1 = (kap + -2.0f) / (kap + 2.0f);
  o->s.sub.k = 1.0f;
  o->s.sub.w = 1.0f;
  o->s.sub.fresh = 1;
}

/* The snap: both ramps jump to their targets and the drive takes
 * Macro 1's. */
static void sub_snap(le_meld_osc* o) {
  mm_ramp_snap(&o->s.sub.level);
  mm_ramp_snap(&o->s.sub.m);
  sub_drive(o, o->s.sub.m.cur);
}

/* Macro 2: the f/4 level 2 M2^2.5 through the fast log2 and exp2. */
static float sub_level(float m2) {
  float x = fmaf(1.0f - m2, 0.0f, m2);
  x = fmaxf(x, 9.99999997e-07f);
  uint32_t u;
  memcpy(&u, &x, sizeof(u));
  const uint32_t mu = (u & 0x7FFFFFu) | 0x3F800000u;
  float mant;
  memcpy(&mant, &mu, sizeof(mant));
  const float e = (float)(((int32_t)u >> 23) - 127);
  const float m = mant + -1.0f;
  const float n = m * fmaf(m, fmaf(m, -0.0384236239f, 0.388326496f), 2.11962175f);
  const float lg = n / (m + 1.46952462f) + e;
  const float p = x == 0.0f ? 0.0f : mm_exp2(lg * 2.5f);
  return fmaf(p, 2.0f, 0.0f);
}

static void sub_set(le_meld_osc* o, float hz, float m1, float m2) {
  if (o->s.sub.fresh || m1 != o->s.sub.m1_in) mm_ramp_set(&o->s.sub.m, m1 / 3.0f, o->ramp_n);
  if (o->s.sub.fresh || m2 != o->s.sub.m2_in) mm_ramp_set(&o->s.sub.level, sub_level(m2), o->ramp_n);
  o->s.sub.m1_in = m1;
  o->s.sub.m2_in = m2;
  /* the frequency, at most rate - 1: both coefficients, both states back
   * to unit length */
  const float r1 = o->rate + -1.0f;
  const float f = r1 < hz ? r1 : hz;
  o->s.sub.d2 = f * 0.5f / o->rate;
  o->s.sub.e2 = sub_coef(o->s.sub.d2);
  sub_unit(&o->s.sub.x2, &o->s.sub.y2);
  o->s.sub.d4 = f * 0.25f / o->rate;
  o->s.sub.e4 = sub_coef(o->s.sub.d4);
  sub_unit(&o->s.sub.x4, &o->s.sub.y4);
  /* a type change ends with a snap; a note start does not snap the
   * drive */
  if (o->s.sub.fresh) {
    sub_snap(o);
    o->s.sub.fresh = 0;
  }
}

/* The note start: both sines start at (cos, sin) of the phase, the
 * cosine sqrt(1 - sin^2) negated from 0.25 to 0.75; the ramps snap, the
 * drive and the DC blocker keep their state. */
static void sub_reset(le_meld_osc* o, float phase) {
  const float s0 = mm_sin(phase);
  const float s = s0 < -1.0f ? -1.0f : fminf(s0, 1.0f);
  const float c = sqrtf(1.0f - s * s);
  const float x = (phase > 0.75f || !(phase >= 0.25f)) ? c : -c;
  o->s.sub.x2 = o->s.sub.x4 = x;
  o->s.sub.y2 = o->s.sub.y4 = s;
  mm_ramp_snap(&o->s.sub.level);
  mm_ramp_snap(&o->s.sub.m);
}

static float sub_tick(le_meld_osc* o) {
  /* Macro 1's ramp: the drive takes the value from before the step */
  if (o->s.sub.m.left != 0) {
    const float m = o->s.sub.m.cur;
    mm_ramp_tick(&o->s.sub.m);
    sub_drive(o, m);
  }
  /* the f/2 sine: the output is y from before the update */
  const float y = o->s.sub.y2;
  o->s.sub.x2 = fmaf(-o->s.sub.e2, y, o->s.sub.x2);
  o->s.sub.y2 = fmaf(o->s.sub.e2, o->s.sub.x2, y);
  /* the saturator on K (y + 0.3): 0.9217 (u + 0.75 - u^2) for
   * u = clamp(0.625 |v| - 0.5, -0.5, 0.5), with v's sign */
  const float v = (y + 0.300000012f) * o->s.sub.k;
  float u = fabsf(v * 0.625f) + -0.5f;
  u = u < -0.5f ? -0.5f : fminf(u, 0.5f);
  const float s = copysignf((u + fmaf(-u, u, 0.75f)) * 0.92166853f, v);
  /* the DC blocker */
  const float h = fmaf(o->s.sub.b0, s - o->s.sub.hs, o->s.sub.hh * -o->s.sub.a1);
  o->s.sub.hs = s;
  o->s.sub.hh = h;
  const float main = fmaf(1.0f - o->s.sub.w, y, o->s.sub.w * h);
  /* the f/4 sine at the level from before this sample's step */
  const float lv = o->s.sub.level.cur;
  mm_ramp_tick(&o->s.sub.level);
  const float y4 = o->s.sub.y4;
  o->s.sub.x4 = fmaf(-o->s.sub.e4, y4, o->s.sub.x4);
  o->s.sub.y4 = fmaf(o->s.sub.e4, o->s.sub.x4, y4);
  return fmaf(lv, y4, main);
}

/* ---- the sweep kernel: Tarp and Extratone ---- */

/* The sweep kernel Tarp and Extratone share. The sweep restarts with
 * N = T rate samples (at least 1), a = A0 (-c) with A0 = 7.5: each sample
 * of the sweep d *= e^(-a/N), s = (d - 1) / (e^-a - 1), and the weight is
 * 1 - the s before the step; after N samples it is 0. The sine (read
 * before its step) runs at w min(R f0, Fmax) + (1 - w) f0, the noise's
 * low-pass at w Fmax + (1 - w) f0 with g = pi fc / rate (no tan), and the
 * output is (sine + oscale (tanh(D (sine + lp) + 0.3) - tanh 0.3)) / 2,
 * the tanh from the polynomial exp2. */
static void kick_sweep(le_meld_kick* k) {
  uint64_t n = (uint64_t)(k->t * k->rate);
  if (n == 0) n = 1;
  k->count = n;
  const float nc = -k->c;
  const float a = k->a0 * nc;
  k->na = -(k->a0 * nc);
  k->scale = 1.0f / (mm_exp2(-(a * 1.44269502f)) + -1.0f);
  k->n = n;
  k->factor = mm_exp2(-((a / (float)n) * 1.44269502f));
  k->d = 1.0f;
  k->s = 0.0f;
}

static void kick_init(le_meld_kick* k, float rate, float ngain, uint32_t* rng) {
  memset(k, 0, sizeof(*k));
  k->a0 = 7.5f;
  k->rate = rate;
  k->fmax = fminf(rate * 0.5f, 22000.0f);
  mo_g_seed(&k->gx, &k->gy, rng);
  k->ngain = ngain;
  k->drive = k->oscale = k->t = k->c = 1.0f;
  k->r = 1.0f;
  kick_sweep(k);
}

static float kick_tick(le_meld_kick* k) {
  float w = 0.0f;
  if (k->count != 0) {
    k->count--;
    const float s0 = k->s;
    k->d = k->factor * k->d;
    k->s = (k->d + -1.0f) * k->scale;
    w = 1.0f - s0;
  }
  const float f0 = k->f0;
  float top = f0 * k->r;
  top = top < k->fmax ? top : k->fmax;
  const float iw = 1.0f - w;
  const float inc = fmaf(iw, f0, w * top) / k->rate;
  const float p = k->ph;
  const float n = p + inc;
  k->ph = n >= 1.0f ? n + -1.0f : n;
  k->inc = inc;
  const float sine = mm_sin(p);
  const float x = k->ngain * mo_g_bipolar(mo_g_next(&k->gx, &k->gy));
  const float fc = fmaf(iw, f0, w * k->fmax);
  const float lp = mo_lsvf(k->ic, x, (6.28318548f / k->rate) * fc, k->kd, 0, 0);
  const float z = fmaf(sine + lp, k->drive, 0.300000012f);
  const float e = mm_exp2(fabsf(z) * -2.88539004f);
  const float t = copysignf((1.0f - e) / (e + 1.0f), z);
  return (sine + k->oscale * (t + -0.291312575f)) * 0.5f;
}

/* Tarp: the kernel at the host rate, times 1.4. One sweep per note, from
 * R f/2 down to f/2. */
/* The setters only store what they compute; the note start takes the
 * sweep time and curve the oscillator holds. In Live the setters reach
 * every oscillator when the device loads, before any note; Segno's first
 * ones arrive with the note's first control tick, after the note start,
 * so a note that started before any setter takes its sweep from the first
 * one. Later setters, repeated or new, start nothing. */
static void kick_held(le_meld_osc* o) {
  if (o->s.tarp.pending) kick_sweep(&o->s.tarp.k);
  o->s.tarp.pending = 0;
  o->s.tarp.held = 1;
}

static void tarp_set(le_meld_osc* o, float hz, float m1, float m2) {
  le_meld_kick* k = &o->s.tarp.k;
  const float half = o->rate * 0.5f, h = hz * 0.5f;
  k->f0 = half < h ? half : h;
  /* the sweep time */
  const float x = (m1 + -0.5f) + (m1 + -0.5f);
  const float x3 = x * (x * x);
  const float y = m1 + m1;
  k->t = m1 >= 0.5f || m1 != m1 ? fmaf(1.0f - x3, 0.100000001f, x3 * 0.75f)
                                 : fmaf(1.0f - y, 0.0f, y * 0.100000001f);
  /* the damping, drive, start ratio, curvature and noise */
  const float im = 1.0f - m2;
  k->kd = 1.0f / fmaf(fmaf(im, 0.5f, m2 * 0.800000012f), 3.0f, 0.5f);
  k->drive = im + m2 * 4.69999981f;
  k->oscale = 1.0f / k->drive;
  float q = m2 * m2;
  q = q * q;
  k->r = fmaf(1.0f - q, 2.0f, q * 30.0f);
  k->c = im * -0.5f - (1.0f - im);
  k->ngain = fmaxf(fmaf(im, -0.100000001f, m2 * 0.100000001f), 0.0f) * sqrtf(o->rate / 44100.0f);
  kick_held(o);
}

static void tarp_init(le_meld_osc* o) {
  kick_init(&o->s.tarp.k, o->rate, 0.5f * sqrtf(o->rate / 44100.0f), &o->rng);
  o->s.tarp.k.f0 = 0.0f;
}

static void tarp_reset(le_meld_osc* o, float phase) {
  kick_sweep(&o->s.tarp.k);
  o->s.tarp.k.ph = phase;
  o->s.tarp.k.ic[0] = o->s.tarp.k.ic[1] = 0.0f;
  o->s.tarp.pending = !o->s.tarp.held;
}

static float tarp_tick(le_meld_osc* o) {
  return kick_tick(&o->s.tarp.k) * 1.39999998f;
}

/* Extratone: a linear upsampler at (r44 - 1) / rate over a restart phase
 * at min(f/8, r44/2) / r44 (each wrap restarts the sweep) over the kernel
 * at r44 = min(rate, 44.1 kHz). */
static void extratone_set(le_meld_osc* o, float hz, float m1, float m2) {
  le_meld_kick* k = &o->s.tarp.k;
  const float r44 = k->rate, h = hz * 0.125f, half = r44 * 0.5f;
  o->s.tarp.rinc = (half < h ? half : h) / r44;
  k->f0 = fmaf(1.0f - m1, 20.0f, m1 * 100.0f);
  const float sq = m2 * m2;
  const float a2 = 1.0f - sq, a1 = 1.0f - m2;
  k->kd = 1.0f / fmaf(fmaf(0.5f, a1, m2 * 0.949999988f), 3.0f, 0.5f);
  k->t = fmaf(0.0199999996f, 1.0f - a2, a2 * 0.100000001f);
  k->c = fmaf(-1.0f, 1.0f - a1, a1 * -0.5f);
  k->r = fmaf(100.0f, a1, m2 * 240.0f);
  kick_held(o);
}

static void extratone_init(le_meld_osc* o) {
  const float r44 = fminf(o->rate, 44100.0f);
  kick_init(&o->s.tarp.k, r44, sqrtf(r44 / 44100.0f) * 0.25f, &o->rng);
  o->s.tarp.winc = (r44 + -1.0f) / o->rate;
}

static void extratone_reset(le_meld_osc* o, float phase) {
  kick_sweep(&o->s.tarp.k);
  o->s.tarp.k.ph = phase;
  o->s.tarp.k.ic[0] = o->s.tarp.k.ic[1] = 0.0f;
  o->s.tarp.rph = 0.0f;
  o->s.tarp.wph = 0.0f;
  o->s.tarp.pending = !o->s.tarp.held;
}

static float extratone_core(le_meld_osc* o) {
  const float p = o->s.tarp.rph;
  const float n = p + o->s.tarp.rinc;
  o->s.tarp.rph = n >= 1.0f ? n + -1.0f : n;
  if (o->s.tarp.rph < p) kick_sweep(&o->s.tarp.k);
  return kick_tick(&o->s.tarp.k);
}

static float extratone_tick(le_meld_osc* o) {
  const float p = o->s.tarp.wph;
  const float n = p + o->s.tarp.winc;
  const float ph = n >= 1.0f ? n + -1.0f : n;
  o->s.tarp.wph = ph;
  if (!(ph > p)) {
    o->s.tarp.old = o->s.tarp.cur;
    o->s.tarp.cur = extratone_core(o);
  }
  return fmaf(1.0f - ph, o->s.tarp.old, o->s.tarp.cur * ph);
}

/* ---- the resampler ---- */

/* The resampler Simple FM, Harmonic FM, Fold FM, Squelch and Chip share.
 * The read phase wraps by subtracting 1; a new internal sample is made
 * when the phase read this sample is not above the last one (it wrapped),
 * and written one slot below the newest. The read position 2 - phase (in
 * double) counts back from the newest sample: its whole part picks the
 * four samples, its fraction t the point between the second and the
 * third. Live's Meld also blends toward the second sample by a hold
 * weight that stays at 0, so the blend is left out. */
static void herm_init(le_meld_hermite* h, float irate, float rate) {
  memset(h, 0, sizeof(*h));
  h->prev = 1.0f;
  h->on = rate > irate;
  if (h->on) h->inc = irate / rate;
}

/* A note start: the phase and the ring clear; the write slot runs on. */
static void herm_clear(le_meld_hermite* h) {
  h->ph = 0.0f;
  h->prev = 1.0f;
  memset(h->ring, 0, sizeof(h->ring));
}

static float herm_tick(le_meld_osc* o, le_meld_hermite* h, float (*gen)(le_meld_osc*)) {
  if (!h->on) return gen(o);
  const float p = h->ph;
  const float n = p + h->inc;
  h->ph = n >= 1.0f ? n + -1.0f : n;
  if (p <= h->prev) {
    const float y = gen(o);
    if (h->w == 0) h->w = LE_MELD_HERMITE_N;
    h->w--;
    h->ring[h->w] = y;
  }
  h->prev = p;
  const double d = 2.0 - (double)p;
  const uint64_t k = (uint64_t)d;
  const float t = (float)(d - (double)k);
  const int32_t j = h->w + (int32_t)k;
  const float x0 = h->ring[(j - 1) % LE_MELD_HERMITE_N];
  const float x1 = h->ring[j % LE_MELD_HERMITE_N];
  const float x2 = h->ring[(j + 1) % LE_MELD_HERMITE_N];
  const float x3 = h->ring[(j + 2) % LE_MELD_HERMITE_N];
  const float c1 = (x2 - x0) * 0.5f;
  const float c3 = fmaf(x3 - x0, 0.5f, (x1 - x2) * 1.5f);
  const float c2 = (c1 + (x0 - x1)) - c3;
  return fmaf(t, fmaf(t, fmaf(t, c3, c2), c1), x1);
}

/* ---- the FM types ---- */

/* A phase plus its increment, wrapped by subtracting 1. */
static float fm_wrap(float n) { return n >= 1.0f ? n + -1.0f : n; }

/* mm_sin clamped to [-1, 1], as Simple FM reads it. */
static float fm_sin1(float p) {
  const float s = mm_sin(p);
  const float c = fminf(s, 1.0f);
  return s < -1.0f ? -1.0f : c;
}

/* The two-operator index of Simple FM and Squelch from Macro 1:
 * 4 M1^3 + 0.01 (1 - M1^3) cycles. */
static float fm_index(float m1) {
  const float m3 = m1 * m1 * m1;
  return fmaf(1.0f - m3, 0.01f, m3 * 4.0f);
}

/* Simple FM (13), at min(rate, 44.1 kHz). A sine at the note
 * phase-modulates a sine at 8 M2^2 times the note (its increment capped
 * at 0.5); the index ramps; both sines are clamped to [-1, 1] and the
 * carrier's phase wraps through fmodf. */
static void sfm_init(le_meld_osc* o) {
  o->s.sfm.irate = o->rate > 44100.0f ? 44100.0f : o->rate;
  herm_init(&o->s.sfm.rs, o->s.sfm.irate, o->rate);
}

static void sfm_set(le_meld_osc* o, float hz, float m1, float m2) {
  o->s.sfm.inc = fminf(hz / o->s.sfm.irate, 0.5f);
  if (o->c1) mm_ramp_set(&o->s.sfm.index, fm_index(m1), o->ramp_n);
  const float q = m2 * m2;
  o->s.sfm.ratio = fmaf(1.0f - q, 0.0f, q * 8.0f);
}

static void sfm_reset(le_meld_osc* o, float phase) {
  o->s.sfm.pc = phase;
  o->s.sfm.pm = 0.0f;
  herm_clear(&o->s.sfm.rs);
  mm_ramp_snap(&o->s.sfm.index);
}

static float sfm_gen(le_meld_osc* o) {
  const float mi = fminf(o->s.sfm.inc * o->s.sfm.ratio, 0.5f);
  const float pm = o->s.sfm.pm;
  o->s.sfm.pm = fm_wrap(pm + mi);
  const float index = o->s.sfm.index.cur;
  mm_ramp_tick(&o->s.sfm.index);
  const float m = fm_sin1(pm);
  const float pc = o->s.sfm.pc;
  o->s.sfm.pc = fm_wrap(pc + o->s.sfm.inc);
  float x = fmodf(index * m + pc, 1.0f);
  if (x < 0.0f) x = x + 1.0f;
  return fm_sin1(x);
}

/* Squelch (12), at min(rate, 44.1 kHz). A sine two octaves down,
 * phase-modulated by a triangle at its frequency that feeds back on
 * itself (0.2 M2) and by a triangle 32 times faster that the first one's
 * last value modulates (0.9 M2). */
static void squelch_init(le_meld_osc* o) {
  o->s.squelch.irate = o->rate > 44100.0f ? 44100.0f : o->rate;
  herm_init(&o->s.squelch.rs, o->s.squelch.irate, o->rate);
}

static void squelch_set(le_meld_osc* o, float hz, float m1, float m2) {
  o->s.squelch.inc = fminf(hz * 0.25f / o->s.squelch.irate, 0.5f);
  /* Macro 1's setter restarts the ramp whenever Macro 1 changes, its
   * target the same or not (Macro 1 near 0 gives 0.01 either way)
   * [measured: v-don-t-laugh] */
  if (o->c1) mm_ramp_set(&o->s.squelch.index, fm_index(m1), o->ramp_n);
  o->s.squelch.fb = fmaf(1.0f - m2, 0.0f, m2 * 0.2f);
  o->s.squelch.m2 = m2;
}

static void squelch_reset(le_meld_osc* o, float phase) {
  o->s.squelch.pc = phase;
  o->s.squelch.pm = o->s.squelch.ph = o->s.squelch.t1 = 0.0f;
  herm_clear(&o->s.squelch.rs);
  mm_ramp_snap(&o->s.squelch.index);
}

/* The triangle mm_sin folds its phase to: 0 at 0, 1 at a quarter. */
static float fm_tri(float p) { return 1.0f - fabsf(2.0f - fabsf(fmaf(p, 4.0f, -3.0f))); }

static float squelch_gen(le_meld_osc* o) {
  mm_ramp_tick(&o->s.squelch.index);
  const float index = o->s.squelch.index.cur;
  const float inc = fminf(o->s.squelch.inc, 0.5f);
  const float hinc = fminf(o->s.squelch.inc * 32.0f, 0.5f);
  const float pm = o->s.squelch.pm;
  o->s.squelch.pm = fm_wrap(inc + pm);
  const float t1p = o->s.squelch.t1;
  float a = fmaf(o->s.squelch.fb, t1p, pm);
  a = a - floorf(a);
  const float t1 = fm_tri(a);
  const float ph = o->s.squelch.ph;
  o->s.squelch.ph = fm_wrap(hinc + ph);
  o->s.squelch.t1 = t1;
  float b = fmaf(t1p * -0.899999976f, o->s.squelch.m2, ph);
  b = b - floorf(b);
  const float mod = fmaf(t1, -0.899999976f, fm_tri(b) * -0.100000001f);
  const float d = index * mod;
  const float pc = o->s.squelch.pc;
  o->s.squelch.pc = fm_wrap(pc + o->s.squelch.inc);
  float c = pc + d;
  c = c - floorf(c);
  return mm_sin(c);
}

/* Harmonic FM's 18 modulator ratios, the values Live's Meld uses, bit
 * for bit: 1/4, 1/3, 1/2, 2/3, 3/4, 1, 6/5, 4/3, 3/2 and 2 to 10, the
 * thirds as 0.333333, 0.666666 and 1.333333. */
#define MO_HFM_RATIOS 18
static const float kHfmRatios[MO_HFM_RATIOS] = {
    0x1p-2f,          /* 0x3e800000 */
    0x1.55553ep-2f,   /* 0x3eaaaa9f */
    0x1p-1f,          /* 0x3f000000 */
    0x1.55553ep-1f,   /* 0x3f2aaa9f */
    0x1.8p-1f,        /* 0x3f400000 */
    0x1p+0f,          /* 0x3f800000 */
    0x1.333334p+0f,   /* 0x3f99999a */
    0x1.55555p+0f,    /* 0x3faaaaa8 */
    0x1.8p+0f,        /* 0x3fc00000 */
    2.0f, 3.0f, 4.0f, 5.0f, 6.0f, 7.0f, 8.0f, 9.0f, 10.0f,
};

/* Fold FM's 8 modulator ratios, the values Live's Meld uses (it has no
 * rule for them), bit for bit: near the equal-tempered 2, 3, 5, 7, 11,
 * 12, 15 and 19 semitones but not equal to them. */
#define MO_FOLD_RATIOS 8
static const float kFoldRatios[MO_FOLD_RATIOS] = {
    0x1.1f5996p+0f, /* 0x3f8faccb */
    0x1.30702p+0f,  /* 0x3f983810 */
    0x1.55b80ap+0f, /* 0x3faadc05 */
    0x1.7f90e6p+0f, /* 0x3fbfc873 */
    0x1.e343bap+0f, /* 0x3ff1a1dd */
    0x1p+1f,        /* 0x40000000 */
    0x1.30702p+1f,  /* 0x40183810 */
    0x1.7f9062p+1f, /* 0x403fc831 */
};

/* The FM core Harmonic and Fold FM share, with the ratio pick their
 * frequency setters, note starts and snaps repeat. The position (0..1)
 * times the last index picks two entries as Basic Shapes picks its
 * shapes: the even one twice the half position rounded, the odd one twice
 * it floored plus one, their weights the position folded into [0, 1].
 * Each pair is a sine at the carrier phase plus its index times a sine at
 * its modulator's phase; the index is the FM amount, capped at (0.4 - dc
 * - its modulator's increment) / dc. */
static void fmc_pick(le_meld_fmcore* c) {
  const float top = (float)(c->n - 1);
  const float p = c->pos.cur * top;
  float q = p > top ? top : p;
  if (p < 0.0f) q = 0.0f;
  const float h = q * 0.5f;
  uint64_t ia = (uint64_t)roundf(h) * 2u;
  uint64_t ib = (uint64_t)floorf(h) * 2u | 1u;
  if (ia > (uint64_t)(c->n - 1)) ia = (uint64_t)(c->n - 1);
  if (ib > (uint64_t)(c->n - 1)) ib = (uint64_t)(c->n - 1);
  const float a = fabsf(q);
  float f = fmaf(floorf(a * 0.5f), -2.0f, a);
  if (!(f < 1.0f)) f = 2.0f - f;
  c->ia = fminf(c->dc * c->ratios[ia], 0.5f);
  c->ib = fminf(c->dc * c->ratios[ib], 0.5f);
  c->wa = 1.0f - f;
  c->wb = f;
}

/* The ramps take 5 ms at the internal rate, min(rate, 44.1 kHz) x 0.005
 * truncated (220 samples at 48 kHz), not at the output rate. */
static void fmc_init(le_meld_fmcore* c, const float* ratios, int32_t n, float irate) {
  memset(c, 0, sizeof(*c));
  c->ratios = ratios;
  c->n = n;
  c->ramp_n = (int32_t)(irate * 0.005f);
  c->wa = 1.0f;
  mm_ramp_jump(&c->pos, 1.0f);
  c->pos.target = 0.0f;
}

/* The note start's and snap's part: the ramps reach their targets, the
 * pick redone if the position was moving. */
static void fmc_snap(le_meld_fmcore* c) {
  if (c->pos.left != 0) {
    mm_ramp_snap(&c->pos);
    fmc_pick(c);
  }
  mm_ramp_snap(&c->amt);
}

static float fmc_pair_index(const le_meld_fmcore* c, float inc) {
  const float k = fmaxf(((0.400000006f - c->dc) - inc) / c->dc, 0.0f);
  return k < c->amt.cur ? k : c->amt.cur;
}

static float fmc_tick(le_meld_fmcore* c) {
  mm_ramp_tick(&c->amt);
  if (c->pos.left != 0) {
    mm_ramp_tick(&c->pos);
    fmc_pick(c);
  }
  const float pc = c->pc;
  c->pc = fm_wrap(pc + c->dc);
  const float pa = c->pa;
  c->pa = fm_wrap(pa + c->ia);
  const float da = mm_sin(pa) * fmc_pair_index(c, c->ia);
  const float pb = c->pb;
  c->pb = fm_wrap(pb + c->ib);
  const float db = fmc_pair_index(c, c->ib) * mm_sin(pb);
  float xa = pc + da;
  xa = xa - floorf(xa);
  float xb = pc + db;
  xb = xb - floorf(xb);
  return fmaf(c->wa, mm_sin(xa), c->wb * mm_sin(xb));
}

/* Harmonic FM (10), at min(rate, 44.1 kHz). Macro 1 is the FM amount
 * (M1), Macro 2 the ratio position (M2); the note start gives the carrier
 * the phase, the modulators 0. The frequency is capped at half the
 * internal rate. */
static void hfm_init(le_meld_osc* o) {
  o->s.hfm.irate = fminf(o->rate, 44100.0f);
  fmc_init(&o->s.hfm.fm, kHfmRatios, MO_HFM_RATIOS, o->s.hfm.irate);
  herm_init(&o->s.hfm.rs, o->s.hfm.irate, o->rate);
}

static void hfm_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float half = o->s.hfm.irate * 0.5f;
  o->s.hfm.fm.dc = (half < hz ? half : hz) / o->s.hfm.irate;
  fmc_pick(&o->s.hfm.fm);
  if (o->c1) mm_ramp_set(&o->s.hfm.fm.amt, m1, o->s.hfm.fm.ramp_n);
  if (o->c2) mm_ramp_set(&o->s.hfm.fm.pos, m2, o->s.hfm.fm.ramp_n);
}

static void hfm_reset(le_meld_osc* o, float phase) {
  o->s.hfm.fm.pc = phase;
  o->s.hfm.fm.pa = o->s.hfm.fm.pb = 0.0f;
  fmc_snap(&o->s.hfm.fm);
  herm_clear(&o->s.hfm.rs);
}

static float hfm_gen(le_meld_osc* o) { return fmc_tick(&o->s.hfm.fm); }

/* Fold FM (11), at min(rate, 44.1 kHz). Macro 1 sets the FM amount
 * 4 M1, the ratio position M1^2 and a PM depth 0.08 M1; Macro 2 the drive
 * 1 + 7.7 M2 and the fold gain 1 + 2 M2; the note start gives the second
 * sine the phase, the FM core's phases 0; the output is x 1.4 after the
 * resampler. The FM core's output, driven and biased, goes through a tanh
 * (made from the fast exp2), its mean at rest removed, and phase-modulates
 * a parabolic sine at the note by the depth over the drive; the sine
 * times the fold gain is folded once about +-1. */
static void ffm_init(le_meld_osc* o) {
  o->s.ffm.irate = fminf(o->rate, 44100.0f);
  fmc_init(&o->s.ffm.fm, kFoldRatios, MO_FOLD_RATIOS, o->s.ffm.irate);
  herm_init(&o->s.ffm.rs, o->s.ffm.irate, o->rate);
}

static void ffm_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float half = o->s.ffm.irate * 0.5f;
  const float f = half < hz ? half : hz;
  o->s.ffm.psi_inc = f / o->s.ffm.irate;
  o->s.ffm.fm.dc = f / o->s.ffm.irate;
  fmc_pick(&o->s.ffm.fm);
  o->s.ffm.pm = m1 * 0.0799999982f;
  if (o->c1) {
    mm_ramp_set(&o->s.ffm.fm.amt, m1 * 4.0f, o->s.ffm.fm.ramp_n);
    mm_ramp_set(&o->s.ffm.fm.pos, m1 * m1, o->s.ffm.fm.ramp_n);
  }
  const float u = 1.0f - m2;
  o->s.ffm.drive = u + m2 * 8.69999981f;
  o->s.ffm.fold = u + m2 * 3.0f;
  o->s.ffm.depth = (1.0f / o->s.ffm.drive) * o->s.ffm.pm;
}

static void ffm_reset(le_meld_osc* o, float phase) {
  o->s.ffm.psi = phase;
  o->s.ffm.fm.pc = o->s.ffm.fm.pa = o->s.ffm.fm.pb = 0.0f;
  fmc_snap(&o->s.ffm.fm);
  herm_clear(&o->s.ffm.rs);
}

static float ffm_gen(le_meld_osc* o) {
  const float x = fmc_tick(&o->s.ffm.fm);
  const float z = fmaf(x, o->s.ffm.drive, 0.400000006f);
  const float e = mm_exp2(fabsf(z) * -2.88539004f);
  const float u = copysignf((1.0f - e) / (e + 1.0f), z) + -0.379948974f;
  const float d = o->s.ffm.depth * u;
  const float p = o->s.ffm.psi;
  o->s.ffm.psi = fm_wrap(p + o->s.ffm.psi_inc);
  const float a = p + d;
  const float t = (floorf(a) - a) + 0.5f;
  const float at = fabsf(t);
  const float v = o->s.ffm.fold * copysignf(at * (0.5f - at) * 16.0f, t);
  return fabsf(v) > 1.0f ? copysignf(2.0f, v) - v : v;
}

/* ---- Square 5th ---- */

/* Square 5th: the shape is recomputed on the first sample after any
 * setter. A pulse at the note times 1 (Macro 1 up to 0.5) or 3 (above),
 * at most rate / 2, with a negative notch in its high part and a positive
 * one in its low part, each of depth min(4 m, 2), m = 2 M1 or 2 M1 - 1.
 * Macro 2 sets the duty (strongest at Macro 1 = 0 and 1) and skews the
 * notches (strongest at 0.25 and 0.75). */

/* A pulse, +1 before `duty`, with its steps corrected and its mean taken
 * out. */
static float sq5_pulse(float p, float duty, float inc) {
  const float dt = fabsf(inc);
  float y = p < duty ? 1.0f : -1.0f;
  y = fmaf(basic_blep(p, dt), 2.0f, y);
  const float dc = fmaf(duty, -2.0f, 1.0f);
  y = fmaf(basic_blep(basic_from(p, duty), dt), -2.0f, y);
  return dc + y;
}

static void sq5_init(le_meld_osc* o) {
  o->s.sq5.rate2 = o->rate * 0.5f;
  o->s.sq5.mult = 1.0f;
  o->s.sq5.hz = 1.0f;
  o->s.sq5.duty = 0.5f;
  o->s.sq5.dirty = 1;
  o->s.sq5.fresh = 1;
}

/* Macro 1: crossing 0.5 scales the phase by 3 (or 1/3) with the
 * multiple. */
static void sq5_m1(le_meld_osc* o, float m1) {
  o->s.sq5.m1 = m1;
  const int32_t high = m1 > 0.5f;
  o->s.sq5.m = high ? fmaf(m1, 2.0f, -1.0f) : m1 + m1;
  const int32_t was = o->s.sq5.high;
  o->s.sq5.high = high;
  if (high && !was) {
    const float p = o->s.sq5.ph * 3.0f;
    o->s.sq5.ph = p - floorf(p);
    o->s.sq5.mult = 3.0f;
  } else if (was && !(m1 > 0.5f)) {
    o->s.sq5.ph = o->s.sq5.ph / 3.0f;
    o->s.sq5.mult = 1.0f;
  }
  o->s.sq5.dirty = 1;
}

/* The notches' position x in [0, 1] skewed by e (e2 = 32 e^2). */
static float sq5_skew(float x, float e, float e2) {
  if (e > 0.0f) return 1.0f - (1.0f - x) / (e2 * x + 1.0f);
  return x / ((e2 - e2 * x) + 1.0f);
}

static void sq5_shape(le_meld_osc* o) {
  float f = o->s.sq5.mult * o->s.sq5.hz;
  f = o->s.sq5.rate2 < f ? o->s.sq5.rate2 : f;
  o->s.sq5.inc = f / o->rate;
  const float m1 = o->s.sq5.m1, m2 = o->s.sq5.m2;
  /* the duty: 1 - 0.5 / (16 a^2 + 1), a = M2 |1 - 2 M1| folded */
  float x = fabsf(fmaf(m1, -2.0f, 1.0f));
  x = fmaf(floorf(x * 0.5f), -2.0f, x);
  x = x < 1.0f ? x : 2.0f - x;
  const float a = m2 * x;
  const float a2 = a * a * 32.0f;
  const float ah = a2 * 0.5f;
  const float duty = a > 0.0f ? -0.5f / (ah + 1.0f) + 1.0f : 0.5f / ((a2 - ah) + 1.0f);
  o->s.sq5.a = a;
  o->s.sq5.a2 = a2;
  o->s.sq5.duty = duty;
  /* the skew: e = -M2 tri(4 M1) */
  float y = fabsf(m1 * 4.0f);
  y = fmaf(floorf(y * 0.5f), -2.0f, y);
  y = y < 1.0f ? y : 2.0f - y;
  const float e = y * -m2;
  const float e2 = e * e * 32.0f;
  o->s.sq5.e = e;
  o->s.sq5.e2 = e2;
  /* each notch over [0.5 - m/6, 0.5 + m/6] of its part, skewed */
  const float m = o->s.sq5.m;
  const float m6 = m / 6.0f;
  const float lo = sq5_skew(0.5f - m6, e, e2), hi = sq5_skew(m6 + 0.5f, e, e2);
  const float w = hi - lo;
  const float r = 1.0f - duty;
  o->s.sq5.n1s = duty * lo;
  o->s.sq5.n1w = duty * w;
  o->s.sq5.n2s = fmaf(lo, r, duty);
  o->s.sq5.n2w = r * w;
  const float m4 = (m + m) + (m + m);
  o->s.sq5.depth = m < 0.5f ? m4 : 2.0f;
}

static void sq5_set(le_meld_osc* o, float hz, float m1, float m2) {
  /* a type change sets the macros before the note's start sets the
   * phase, so their phase scaling does not reach the note */
  const float ph = o->s.sq5.ph;
  if (o->s.sq5.fresh || m1 != o->s.sq5.m1_in) sq5_m1(o, m1);
  if (o->s.sq5.fresh || m2 != o->s.sq5.m2_in) {
    o->s.sq5.m2 = m2;
    o->s.sq5.dirty = 1;
  }
  if (o->s.sq5.fresh) o->s.sq5.ph = ph;
  o->s.sq5.fresh = 0;
  o->s.sq5.m1_in = m1;
  o->s.sq5.m2_in = m2;
  o->s.sq5.hz = hz;
  o->s.sq5.dirty = 1;
}

static float sq5_tick(le_meld_osc* o) {
  if (o->s.sq5.dirty) {
    sq5_shape(o);
    o->s.sq5.dirty = 0;
  }
  const float p = o->s.sq5.ph, inc = o->s.sq5.inc;
  const float n = p + inc;
  o->s.sq5.ph = n >= 1.0f ? n + -1.0f : n;
  float q1 = p - o->s.sq5.n1s;
  q1 = q1 - floorf(q1);
  float q2 = p - o->s.sq5.n2s;
  q2 = q2 - floorf(q2);
  const float base = sq5_pulse(p, o->s.sq5.duty, inc);
  const float u1 = (sq5_pulse(q1, o->s.sq5.n1w, inc) + 1.0f) * 0.5f;
  const float u2 = (sq5_pulse(q2, o->s.sq5.n2w, inc) + 1.0f) * 0.5f;
  const float L = o->s.sq5.depth;
  const float y = base + fmaf(1.0f - u1, 0.0f, u1 * -L);
  return y + fmaf(1.0f - u2, 0.0f, L * u2);
}

/* ---- Square Sync ---- */

/* Square Sync. A master phase at the note (at most 12543.85 Hz and
 * rate / 2) hard-syncs two 50 % squares, the first 2000 M1^2 Hz above the
 * note, the second 2000 M2^2 Hz above the first (both at most the
 * master's ceiling); each square's steps are corrected over the two
 * samples around them, at the sync point too, and the output is their
 * mean. */

static void sync_init(le_meld_osc* o) {
  o->s.sync.cap = fminf(12543.8496f / o->rate, 0.5f);
  o->s.sync.at[0] = o->s.sync.at[1] = 1.0f;
}

/* A macro's raise in cycles per sample. */
static float sync_raise(float m, float rate) {
  const float m2 = m * m;
  return fmaf(1.0f - m2, 0.0f, m2 * 2000.0f) / rate;
}

static void sync_set(le_meld_osc* o, float hz, float m1, float m2) {
  o->s.sync.minc = hz / o->rate;
  o->s.sync.d1 = sync_raise(m1, o->rate);
  o->s.sync.d2 = sync_raise(m2, o->rate);
}

/* The note start: the master starts at 0 whatever the phase. */
static void sync_reset(le_meld_osc* o, float phase) {
  o->s.sync.mph = 0.0f;
  o->s.sync.sph[0] = o->s.sync.sph[1] = phase;
  o->s.sync.last[0] = o->s.sync.last[1] = 0.0f;
  o->s.sync.at[0] = o->s.sync.at[1] = 1.0f;
}

static float sync_tick(le_meld_osc* o) {
  const float cap = o->s.sync.cap, minc = o->s.sync.minc;
  const float i1 = minc + o->s.sync.d1;
  const float inc[2] = {i1, i1 + o->s.sync.d2};
  const float dm = cap < minc ? cap : minc;
  const float m0 = o->s.sync.mph;
  const float mn = dm + m0;
  const float m = mn >= 1.0f ? mn + -1.0f : mn;
  o->s.sync.mph = m;
  /* samples to the master's wrap */
  const float tau = (1.0f - m0) / dm;
  float ds[2], p[2], q[2];
  for (int i = 0; i < 2; ++i) {
    ds[i] = inc[i] > cap ? cap : inc[i];
    p[i] = o->s.sync.sph[i];
    q[i] = ds[i] + p[i];
    o->s.sync.sph[i] = q[i] >= 1.0f ? q[i] + -1.0f : q[i];
  }
  /* the master wrapped: both slaves restart, advanced by the time since */
  if (m < m0) {
    const float t = m / dm;
    o->s.sync.sph[0] = ds[0] * t;
    o->s.sync.sph[1] = ds[1] * t;
  }
  float out[2];
  for (int i = 0; i < 2; ++i) {
    const float d = ds[i], pi = p[i], qi = q[i];
    const float lp = o->s.sync.last[i], la = o->s.sync.at[i];
    /* where the square stands at the sync point (1: it wraps first) */
    const float r = fminf(fmaf(d, tau, pi), 1.0f);
    const float sq = 0.5f > pi ? 1.0f : -1.0f;
    /* the step up at r: this sample's half, and the last sample's */
    float a = 0.0f;
    if (pi > r - d) {
      const float x = (qi - r) / d;
      a = x * x;
    }
    const float lq = d + lp;
    float b = 0.0f;
    if (lp >= la - d) {
      const float x = (lq - la) / d + -1.0f;
      b = x * -x;
    }
    /* the step down at the half, before the sync point */
    const float h = fminf(r, 0.5f);
    float c = 0.0f;
    if (h > pi && pi > h - d) {
      const float x = (qi - h) / d;
      c = x * -x;
    }
    const float hl = fminf(la, 0.5f);
    float e = 0.0f;
    if (hl > lp && lp >= hl - d) {
      const float x = (lq - hl) / d + -1.0f;
      e = x * x;
    }
    out[i] = sq + (a + (b + (c + e)));
    o->s.sync.last[i] = pi;
    o->s.sync.at[i] = r;
  }
  return (out[0] + out[1]) * 0.5f;
}

/* ---- Rain ---- */

/* Rain. Two groups of four lanes (four wide in Live's Meld, so their
 * filter arithmetic is not fused); every generator is seeded differently
 * per instance. A lane whose timer reached its interval drops an impulse
 * of 4 (1 - |rho|) + 12 |rho| into its band-pass and draws its next
 * interval -ln(q) / lambda; a group's four generators step together when
 * any of its lanes drops. Every frequency setting scatters the lanes'
 * coefficients by 0.05 u around 2 tan(pi f / rate). */
static float rain_ring(float q) {
  q = fmaxf(q, 0.0f);
  const float r = fmaxf(q + -1.0f, 0.0f);
  const float v = 1.0f - fmaf(r * 4.0f, r, (q * 4.0f) / fmaf(q, 3.0f, 1.0f));
  return v + v;
}

static float rain_interval(float rho, float lambda) {
  const float q = (rho + 1.0f) * 0.5f;
  return (mo_flog2(q * 0.999989986f + (1.0f - q) * 9.99999975e-06f) * -0.693147182f) / lambda;
}

static void rain_init(le_meld_osc* o) {
  const float rate = o->rate;
  for (int i = 0; i < LE_MELD_RAIN_LANES; ++i) {
    mo_g_seed(&o->s.rain.gx[i], &o->s.rain.gy[i], &o->rng);
    o->s.rain.lambda[i] = 1.0f;
    o->s.rain.g2[i] = 1.0f;
  }
  for (int i = 0; i < 4; ++i) mo_g_seed(&o->s.rain.px[i], &o->s.rain.py[i], &o->rng);
  mo_g_seed(&o->s.rain.bx, &o->s.rain.by, &o->rng);
  o->s.rain.k = 1.0f;
  o->s.rain.step = 1.0f / rate;
  o->s.rain.lo = mo_ltan(fminf(125.663712f / rate, 3.13373876f) * 0.5f) * 2.0f;
  o->s.rain.hi = mo_ltan(fminf(128679.641f / rate, 3.13373876f) * 0.5f) * 2.0f;
  o->s.rain.sx = 1.0f;
  const float sn = mm_sin((0.100000001f / rate) * 0.5f);
  o->s.rain.e = sn < -1.0f ? -2.0f : fminf(sn, 1.0f) + fminf(sn, 1.0f);
  o->s.rain.bk = 1.0f;
}

static void rain_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float rate = o->rate;
  /* the lanes' coefficients, two draws of the scatter generator */
  const float g = mo_ltan2(hz, rate);
  for (int grp = 0; grp < 2; ++grp) {
    for (int l = 0; l < 4; ++l) {
      const float u = mo_g_bipolar(mo_g_next(&o->s.rain.px[l], &o->s.rain.py[l]));
      const float c = g + u * 0.0500000007f;
      o->s.rain.g2[4 * grp + l] = fminf(fmaxf(c, o->s.rain.lo), o->s.rain.hi);
    }
  }
  o->s.rain.bg2 = mo_ltan2(hz * 0.5f, rate);
  /* Macro 1: the rings */
  o->s.rain.bk = rain_ring(fmaf(1.0f - m1, 0.5f, m1 * 0.949999988f));
  o->s.rain.k = rain_ring(fmaf(1.0f - m1, 0.75f, m1 * 0.980000019f));
  /* Macro 2: the density, and the intervals now running */
  const float sq = m2 * m2;
  const float lambda = fmaf(1.0f - sq, 0.100000001f, sq * 10.0f);
  for (int i = 0; i < LE_MELD_RAIN_LANES; ++i) {
    o->s.rain.lambda[i] = lambda;
    o->s.rain.interval[i] = rain_interval(o->s.rain.rho[i], lambda);
  }
}

static void rain_reset(le_meld_osc* o) {
  for (int i = 0; i < LE_MELD_RAIN_LANES; ++i) o->s.rain.s1[i] = o->s.rain.s2[i] = 0.0f;
  o->s.rain.bs[0] = o->s.rain.bs[1] = 0.0f;
  o->s.rain.sx = 1.0f;
  o->s.rain.sy = 0.0f;
}

/* The pink background through its band-pass at f/2. */
static float rain_background(le_meld_osc* o) {
  const uint16_t c = o->s.rain.counter;
  const uint16_t c1 = (uint16_t)(c + 1);
  uint32_t d = (uint32_t)(c1 ^ c);
  int32_t row = 0;
  if ((d & 0xFFFFu) >= 2u) {
    uint32_t w;
    do {
      w = d & 0xFFFFu;
      d = (d >> 1) & 0x7FFFu;
      row++;
    } while (w > 3u);
  }
  o->s.rain.counter = c1;
  float sum = o->s.rain.sum - o->s.rain.rows[row];
  const float fresh = mo_g_bipolar(mo_g_next(&o->s.rain.bx, &o->s.rain.by));
  o->s.rain.rows[row] = fresh;
  sum = sum + fresh;
  o->s.rain.sum = sum;
  const float pink = (sum + mo_g_bipolar(mo_g_next(&o->s.rain.bx, &o->s.rain.by))) / 17.0f;
  const float y = o->s.rain.sy;
  o->s.rain.sx = fmaf(-o->s.rain.e, y, o->s.rain.sx);
  o->s.rain.sy = fmaf(o->s.rain.e, o->s.rain.sx, y);
  float bp = 0.0f;
  (void)mo_lsvf(o->s.rain.bs, (y * 0.5f + 1.0f) * pink, o->s.rain.bg2, o->s.rain.bk, &bp, 0);
  return bp;
}

static float rain_tick(le_meld_osc* o) {
  float acc[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  for (int grp = 0; grp < 2; ++grp) {
    int fired[4], any = 0;
    for (int l = 0; l < 4; ++l) {
      const int i = 4 * grp + l;
      fired[l] = o->s.rain.elapsed[i] >= o->s.rain.interval[i];
      any |= fired[l];
    }
    float imp[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    if (any) {
      for (int l = 0; l < 4; ++l) {
        const int i = 4 * grp + l;
        const float u = mo_g_bipolar(mo_g_next(&o->s.rain.gx[i], &o->s.rain.gy[i]));
        if (!fired[l]) continue;
        o->s.rain.elapsed[i] = 0.0f;
        o->s.rain.rho[i] = u;
        o->s.rain.interval[i] = rain_interval(u, o->s.rain.lambda[i]);
        const float ar = fabsf(u);
        imp[l] = 4.0f * (1.0f - ar) + ar * 12.0f;
      }
    }
    for (int l = 0; l < 4; ++l) {
      const int i = 4 * grp + l;
      o->s.rain.elapsed[i] = o->s.rain.elapsed[i] + o->s.rain.step;
      const float g = o->s.rain.g2[i] * 0.5f;
      const float gk = g + o->s.rain.k;
      const float a = g / (g * gk + 1.0f);
      const float v3 = imp[l] - o->s.rain.s2[i];
      const float d1 = a * (v3 - gk * o->s.rain.s1[i]);
      const float d2 = a * (o->s.rain.s1[i] + g * v3);
      const float bp = o->s.rain.s1[i] + d1;
      o->s.rain.s1[i] = o->s.rain.s1[i] + (d1 + d1);
      o->s.rain.s2[i] = o->s.rain.s2[i] + (d2 + d2);
      acc[l] = acc[l] + bp;
    }
  }
  const float drops = (acc[0] + acc[1]) + (acc[2] + acc[3]);
  return (drops + rain_background(o)) * 1.70000005f;
}

/* ---- Noise Loop ---- */

/* Noise Loop (18). The high-pass coefficient updates every 32 samples.
 * A two-word xorshift (10, 13, 10) from a fixed seed fills three ring
 * buffers of a tenth of a second with raw noise, backwards, when the
 * oscillator is built; every sample it records one more 2.5 kHz
 * low-passed draw into the writer buffer, two refresh taps half a cycle
 * apart hand the writer's buffer to a reader when they wrap (with a new
 * random level), and each reader plays its buffer backwards from its
 * newest sample through two heads half a loop apart, then a high-pass at
 * half the note. The setters apply at once (no ramp). The noise is the
 * same in every voice and every instance. */
static uint32_t nl_step(le_meld_nloop* l) {
  const uint32_t t = l->gx ^ (l->gx << 10);
  l->gx = l->gy;
  l->gy = l->gy ^ (l->gy >> 10) ^ t ^ (t >> 13);
  return l->gy;
}

/* a draw's top 23 bits as the mantissa of [2, 4), less 3 */
static float nl_unit(uint32_t y) {
  const uint32_t u = 0x40000000u | (y >> 9);
  float f;
  memcpy(&f, &u, sizeof(f));
  return f + -3.0f;
}

/* 2 tan(x / 2) through the rational tangent. */
static float nl_tan2(float w) {
  const float x = fminf(w, 3.13373876f) * 0.5f;
  const float x2 = x * x;
  const float t = (x * fmaf(x2, -0.0965246111f, 0.999999464f)) /
                  fmaf(x2, fmaf(x2, 0.0099818781f, -0.429867268f), 1.0f);
  return t + t;
}

/* The construction fill is the same for every oscillator at a rate: the
 * oscillator's owner makes it once and an oscillator copies it into its
 * buffers the first time it plays Noise Loop. */
void le_meld_nl_fill_build(le_meld_nl_fill* f, float rate) {
  memset(f, 0, sizeof(*f));
  le_meld_nloop l;
  memset(&l, 0, sizeof(l));
  f->n = (int32_t)((rate + rate) / 20.0f);
  /* Segno: past 96 kHz the buffers are shorter than a tenth of a second */
  if (f->n > LE_MELD_LOOP_MAX) f->n = LE_MELD_LOOP_MAX;
  l.gx = 0xFFFFFFFFu;
  l.gy = 0x0103BC47u;
  for (int k = 0; k < 3; ++k) {
    int32_t w = 0;
    for (int32_t i = 0; i < f->n; ++i) {
      if (w == 0) w = f->n;
      w--;
      f->buf[k][w] = nl_unit(nl_step(&l));
    }
  }
  f->gx = l.gx;
  f->gy = l.gy;
}

/* Only the samples the rate uses are copied, so a buffer's pages past
 * them are never touched. */
static void nl_ensure(le_meld_nloop* l) {
  if (l->built) return;
  for (int k = 0; k < 3; ++k) {
    memcpy(l->buf[k], l->fill->buf[k], sizeof(float) * (size_t)l->fill->n);
  }
  l->gx = l->fill->gx;
  l->gy = l->fill->gy;
  l->w[0] = l->w[1] = l->w[2] = 0;
  l->built = 1;
}

/* A new oscillator's state. */
static void nl_build(le_meld_nloop* l, float rate) {
  l->rate = rate;
  l->n = l->fill->n;
  l->built = 0;
  l->ra = 1;
  l->rb = 0;
  l->wr = 2;
  l->z = 0.0f;
  const float k = nl_tan2(15707.9639f / rate); /* 2 pi 2500 / rate */
  l->c0 = (k + 0.0f) / (k + 2.0f);
  l->c1 = k / (k + 2.0f);
  l->c2 = (k + -2.0f) / (k + 2.0f);
  l->psi = l->dpsi = l->theta = l->dth = 0.0f;
  l->a_prev = l->b_prev = 0.0f;
  l->ga = l->gb = 1.0f;
  l->L = 1.0f;
  l->win = 0.0f;
  l->s = 1.0f;
  l->hz = 1.0f;
  l->m2 = 0.0f;
  l->gain = 2.0f;
  l->g0 = sqrtf(rate / 44100.0f) * 1.25f;
  l->ic1 = l->ic2 = l->g = 0.0f;
  l->countdown = 32;
}

/* The loop is at most n - 4 samples long, so a note below
 * 2 rate / (n - 4), about 20 Hz at every rate, plays at that floor. */
static void nl_set_freq(le_meld_nloop* l, float hz) {
  const float half = l->rate * 0.5f, h0 = hz * 0.5f;
  const float h = half < h0 ? half : h0;
  l->dth = h / l->rate;
  const float L = l->rate / h, top = (float)(uint64_t)(l->n - 4);
  l->L = L > top ? top : L;
  l->hz = hz;
}

/* The window and the level spread from the taps' increment and Macro 2. */
static void nl_shape(le_meld_nloop* l) {
  const float t = l->dpsi * 0.0199999996f;
  if (l->m2 < 0.5f) {
    const float a = fminf(fmaxf(l->m2, 0.0f), 0.5f);
    const float a2 = a + a;
    l->win = (1.0f - a2) + t * a2;
    l->s = 0.0f;
  } else {
    float b = fminf(l->m2, 1.0f) + -0.5f;
    b = b + b;
    l->win = t;
    l->s = fmaf(1.0f - b, 0.0f, b);
  }
}

/* Macro 1: the taps' rate, 119.76 M1^3 + 0.24 Hz over two, through the
 * fast log2 and exp2. */
static void nl_set_m1(le_meld_nloop* l, float m1) {
  const float m = fmaxf(m1, 9.99999997e-07f);
  float z = mm_log2(m) * 3.0f + 127.0f;
  z = z < 0.0f ? 0.0f : fminf(z, 255.0f);
  const int32_t e = (int32_t)z;
  const float c = m == 0.0f ? 0.0f : mm_exp2_poly(z - (float)(int32_t)z) * mm_pow2_bits(e);
  l->dpsi = (fmaf(c, 119.760002f, 0.239999995f) * 0.5f) / l->rate;
  nl_shape(l);
}

/* Macro 2: the window, the spread and the gain (2 - M2) x 1.25
 * sqrt(rate / 44.1 kHz). */
static void nl_set_m2(le_meld_nloop* l, float m2) {
  l->m2 = m2;
  nl_shape(l);
  l->gain = fmaf(1.0f - m2, 2.0f, m2) * l->g0;
}

static void nl_note(le_meld_nloop* l, float phase) {
  nl_ensure(l);
  l->a_prev = l->b_prev = 0.0f;
  l->psi = 0.0f;
  l->theta = phase;
  l->ic1 = l->ic2 = 0.0f;
  l->countdown = 1;
}

/* A tap's window: 4 x (1 - x) with x = min(tt / (w / 2), 1) / 2, tt the
 * phase folded about a half. */
static float nl_window(float t, float hw, float inv) {
  const float tt = 0.5f > t ? t : (hw + 0.5f) - t;
  float x = tt * inv;
  const int neg = x < 0.0f;
  x = fminf(x, 1.0f) * 0.5f;
  if (neg) x = 0.0f;
  return (x * -4.0f) * (x + -1.0f);
}

static void nl_refresh(le_meld_nloop* l, float* wa, float* wb) {
  const float p = l->psi;
  const float n = p + l->dpsi;
  l->psi = n >= 1.0f ? n + -1.0f : n;
  float tb = p + 0.5f;
  tb = tb - floorf(tb);
  if (l->a_prev > p) {
    const int32_t t = l->ra;
    l->ra = l->wr;
    l->wr = t;
    l->ga = fmaf(-l->s, nl_unit(nl_step(l)), 1.0f);
  }
  if (l->b_prev > tb) {
    const int32_t t = l->rb;
    l->rb = l->wr;
    l->wr = t;
    l->gb = fmaf(-l->s, nl_unit(nl_step(l)), 1.0f);
  }
  const float hw = l->win * 0.5f;
  const float inv = 1.0f / hw;
  *wa = nl_window(p, hw, inv);
  *wb = nl_window(tb, hw, inv);
  l->a_prev = p;
  l->b_prev = tb;
}

static float nl_read(const le_meld_nloop* l, int32_t k, uint64_t i, float f) {
  const float* x = l->buf[k];
  const uint64_t n = (uint64_t)l->n;
  const uint64_t idx = (uint64_t)l->w[k] + i;
  const uint64_t j0 = idx < n ? idx : idx - n;
  const uint64_t j1 = idx + 1 < n ? idx + 1 : idx + 1 - n;
  return fmaf(f, x[j1] - x[j0], x[j0]);
}

static void nl_readers(le_meld_nloop* l, float* la, float* lb) {
  const float t0 = l->theta;
  const float n = t0 + l->dth;
  l->theta = n >= 1.0f ? n + -1.0f : n;
  float t1 = t0 + 0.5f;
  t1 = t1 - floorf(t1);
  const float e0 = 1.0f - fabsf(fmaf(t0, 2.0f, -1.0f));
  const float e1 = 1.0f - fabsf(fmaf(t1, 2.0f, -1.0f));
  const float p0 = t0 * l->L, p1 = t1 * l->L;
  const uint64_t i0 = (uint64_t)p0, i1 = (uint64_t)p1;
  const float f0 = (float)((double)p0 - (double)i0);
  const float f1 = (float)((double)p1 - (double)i1);
  *la = fmaf(e0, nl_read(l, l->ra, i0, f0), e1 * nl_read(l, l->ra, i1, f1));
  *lb = fmaf(e0, nl_read(l, l->rb, i0, f0), e1 * nl_read(l, l->rb, i1, f1));
}

static float noise_loop_tick(le_meld_osc* o) {
  le_meld_nloop* l = &o->nloop;
  nl_ensure(l);
  if (--l->countdown == 0) {
    l->g = nl_tan2(((l->hz * 0.5f) * 6.28318548f) / l->rate);
    l->countdown = 32;
  }
  const float gain = l->gain;
  /* record one low-passed draw, backwards */
  const float u = nl_unit(nl_step(l));
  const float y = fmaf(l->c0, u, l->z);
  l->z = fmaf(l->c1, u, y * -l->c2);
  if (l->w[l->wr] == 0) l->w[l->wr] = l->n;
  l->buf[l->wr][--l->w[l->wr]] = y;
  float wa, wb, la, lb;
  nl_refresh(l, &wa, &wb);
  nl_readers(l, &la, &lb);
  const float x = fmaf(wa * l->ga, la, lb * (wb * l->gb));
  /* the output high-pass at half the note (k 1.4144272, the high-pass
   * output alone: weights 0, 0, 1) */
  const float k = 1.41442716f;
  const float G = l->g * 0.5f;
  const float gk = G + k;
  const float a = G / fmaf(G, gk, 1.0f);
  const float v3 = x - l->ic2;
  const float d1 = a * fmaf(-gk, l->ic1, v3);
  const float d2 = a * fmaf(G, v3, l->ic1);
  const float v1 = l->ic1 + d1, v2 = l->ic2 + d2;
  l->ic1 = fmaf(d1, 2.0f, l->ic1);
  l->ic2 = fmaf(d2, 2.0f, l->ic2);
  const float hp = fmaf(-k, v1, x) - v2;
  const float out = (v2 * 0.0f + v1 * 0.0f) + hp * 1.0f;
  return gain * out;
}

static void nl_set(le_meld_osc* o, float hz, float m1, float m2) {
  nl_set_freq(&o->nloop, hz);
  if (o->c1) nl_set_m1(&o->nloop, m1);
  if (o->c2) nl_set_m2(&o->nloop, m2);
}

/* ---- Chip ---- */

/* Chip (14), at min(rate, 10.05 kHz). A pulse of duty 0.5 - 0.375 M1
 * with a two-sample correction at both edges, at the note or (every other
 * trill step) at 2^(2 M1) times it; the trill runs at 50 M2^2 Hz (at 0,
 * 500 Hz until it leaves the upper note), each step's last fifth silent;
 * the level fades above 0.75 of the internal rate; the pulse is rounded
 * to 8 bits and a hiss of 0.01 added. Use Scale's second note (degrees
 * through the scale) is not written. */
static void chip_init(le_meld_osc* o) {
  o->s.chip.rate = fminf(o->rate, 10050.0f);
  herm_init(&o->s.chip.rs, o->s.chip.rate, o->rate);
  /* a fixed seed: the seed 0xd77c26's first two words */
  o->s.chip.gx = 0x21fec9a6u;
  o->s.chip.gy = 0x7ed9b810u;
}

static void chip_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float below_one = 0.99999994f; /* nextafterf(1, 0) */
  const float root = hz / o->s.chip.rate;
  o->s.chip.root = below_one <= root ? below_one : root;
  o->s.chip.m1 = m1;
  o->s.chip.duty = fmaf(1.0f - m1, 0.5f, m1 * 0.125f);
  const float q = m2 * m2;
  float t = fmaf(1.0f - q, 0.0f, q * 50.0f) / o->s.chip.rate;
  o->s.chip.tbase = t;
  if (t == 0.0f && o->s.chip.up == 1) t = 500.0f / o->s.chip.rate;
  o->s.chip.tinc = t;
}

static void chip_reset(le_meld_osc* o, float phase) {
  o->s.chip.ph = phase;
  o->s.chip.tph = 0.0f;
  herm_clear(&o->s.chip.rs);
}

/* The two-sample correction at a step of the pulse read at phase p. */
static float chip_edge(float p, float dt) {
  float after = p / dt + -1.0f;
  after = 0.0f - after * after;
  if (!(p < dt)) after = 0.0f;
  const float e = 1.0f - dt;
  float before = (p - e) / dt;
  before = before * before;
  if (!(p > e)) before = 0.0f;
  return (before + after) * 0.5f;
}

static float chip_gen(le_meld_osc* o) {
  const float m1 = o->s.chip.m1;
  float upper = mm_exp2(fmaf(1.0f - m1, 0.0f, m1 + m1)) * o->s.chip.root;
  if (upper > 1.0f) upper = o->s.chip.root;
  o->s.chip.upper = upper;
  const float tp = o->s.chip.tph;
  float t = fm_wrap(tp + o->s.chip.tinc);
  o->s.chip.tph = t;
  if (t < tp) {
    o->s.chip.tinc = o->s.chip.tbase;
    if (o->s.chip.tbase == 0.0f) o->s.chip.tph = t = 0.0f;
    o->s.chip.up = ~o->s.chip.up & 1;
  }
  const float inc = o->s.chip.up ? o->s.chip.upper : o->s.chip.root;
  const float gate = t > 0.800000012f ? 0.0f : 1.0f;
  const float k = (inc + -0.75f) / 0.100000001f;
  const float fade = (1.0f - k) + k * 0.0f;
  float level = fminf(fade, 1.0f);
  if (fade < 0.0f) level = 0.0f;
  const float amp = gate * level;
  const uint32_t x = o->s.chip.gx ^ (o->s.chip.gx << 10);
  const uint32_t y = (o->s.chip.gy >> 10) ^ (x >> 13) ^ o->s.chip.gy ^ x;
  o->s.chip.gx = o->s.chip.gy;
  o->s.chip.gy = y;
  const uint32_t nb = 0x40000000u | (y >> 9);
  float noise;
  memcpy(&noise, &nb, sizeof(noise));
  noise = (noise + -3.0f) * 0.00999999978f;
  const float p = o->s.chip.ph;
  o->s.chip.ph = fm_wrap(p + inc);
  const float dt = fabsf(inc);
  const float d = o->s.chip.duty;
  float v = p < d ? 1.0f : -1.0f;
  v = fmaf(chip_edge(p, dt), 2.0f, v);
  float q = p - d;
  if (q < 0.0f) q = q + 1.0f;
  v = fmaf(chip_edge(q, dt), -2.0f, v);
  /* 8 bits: 128 levels each way, no offset */
  v = 128.0f * (amp * v - 0.0f);
  float c = 127.0f < v ? 127.0f : v;
  if (v < -128.0f) c = -128.0f;
  return (noise + (0.0f + roundf(c) / 128.0f)) * 0.5f;
}


/* ---- Crackle ---- */

/* Crackle. Two generators, both seeded differently per instance: one
 * draws each event's interval and level probability, the other the
 * event's decay, centre and width and every sample's noise. The noise
 * times a decaying envelope runs through a low-pass and a high-pass
 * around the event's centre, then the drive, a clip to [-1, 1] and
 * sqrt(rate / 44100). */
static float crackle_q(float rho) {
  const float q = (rho + 1.0f) * 0.5f;
  return fmaf(1.0f - q, 9.99999975e-06f, q * 0.999989986f);
}

static void crackle_band(le_meld_osc* o) {
  const float rate = o->rate;
  const float r = mm_exp2(o->s.crackle.width * 0.5f);
  o->s.crackle.g1 = mo_ltan2(fminf(r * o->s.crackle.fc, 18000.0f), rate);
  o->s.crackle.g2 = mo_ltan2(fmaxf(o->s.crackle.fc / r, 50.0f), rate);
}

static void crackle_drive(le_meld_osc* o) {
  const float m1 = fminf(fmaxf(o->s.crackle.m1, 0.0f), 1.0f);
  const float m2 = fminf(fmaxf(o->s.crackle.m2, 0.0f), 1.0f);
  const float d = fmaf(10.0f, 1.0f - m1, m1 * 0.0f) + fmaf(20.0f, 1.0f - m2, m2 * 0.0f);
  o->s.crackle.drive = mm_exp2(d * 0.0500000007f * 3.32192802f);
}

static void crackle_seed(le_meld_osc* o) {
  mo_g_seed(&o->s.crackle.nx, &o->s.crackle.ny, &o->rng);
  mo_g_seed(&o->s.crackle.ex, &o->s.crackle.ey, &o->rng);
}

static void crackle_init(le_meld_osc* o) {
  crackle_seed(o);
  o->s.crackle.width = 1.0f;
  o->s.crackle.fc = 1000.0f;
  o->s.crackle.drive = 1.0f;
  o->s.crackle.level = sqrtf(o->rate / 44100.0f);
  o->s.crackle.lambda = 1.0f;
}

static void crackle_set(le_meld_osc* o, float hz, float m1, float m2) {
  o->s.crackle.hz = hz;
  const float lambda = fmaf(mo_fpow(m1, 3.0f), 1980.0f, 20.0f);
  o->s.crackle.lambda = lambda;
  o->s.crackle.interval =
      (mo_flog2(crackle_q(o->s.crackle.rho)) * -0.693147182f) / lambda;
  o->s.crackle.m1 = m1;
  o->s.crackle.m2 = m2;
  crackle_drive(o);
}

static float crackle_draw(le_meld_osc* o) {
  return mo_g_bipolar(mo_g_next(&o->s.crackle.nx, &o->s.crackle.ny));
}

/* An event with level probability p: the burst's decay and level, then its
 * centre and its width. */
static void crackle_event(le_meld_osc* o, float p) {
  const float m2 = o->s.crackle.m2;
  float v = m2 * fmaf(crackle_draw(o), 0.5f, 0.5f);
  v = fmaf(1.0f - v, 0.0f, v);
  const float tau = fmaf(mo_fpow(v, 3.0f), 0.0139999995f, 0.00100000005f);
  o->s.crackle.a = mo_one_minus_exp2((-6.90775537f / (o->rate * tau)) * 1.44269502f);
  /* the level: a Pareto quantile of scale and shape 1, 1 / (1 - p) (boost's
   * scale / pow(1 - p, 1 / shape)) */
  const float x = p == 0.0f ? 1.0f : 1.0f / (1.0f - p);
  const float pp = (fminf(fmaxf(x, 1.0f), 30.0f) + -1.0f) / 29.0f;
  const float db = fmaf(1.0f - pp, (1.0f - m2) * -40.0f, pp * 9.0f);
  o->s.crackle.env = mm_exp2(db * 0.0500000007f * 3.32192802f);
  const float f = (m2 * crackle_draw(o) + 1.0f) * 0.5f;
  o->s.crackle.fc = o->s.crackle.hz * mm_exp2(fmaf(1.0f - f, -6.0f, f * 6.0f));
  crackle_band(o);
  const float w = (fminf(fmaxf(crackle_draw(o), -1.0f), 1.0f) + 1.0f) * 0.5f;
  o->s.crackle.width = fmaf(1.0f - w, 8.0f, w * 0.100000001f);
  crackle_band(o);
}

static float crackle_tick(le_meld_osc* o) {
  o->s.crackle.fresh = 0;
  const float step = 1.0f / o->rate;
  if (o->s.crackle.elapsed >= o->s.crackle.interval) {
    const float rho = mo_g_bipolar(mo_g_next(&o->s.crackle.ex, &o->s.crackle.ey));
    o->s.crackle.rho = rho;
    const float iv = (mo_flog2(crackle_q(rho)) * -0.693147182f) / o->s.crackle.lambda;
    const float ar = fabsf(rho);
    const float p = fmaf(1.0f - ar, 0.0f, 0.99999994f * ar);
    o->s.crackle.elapsed = step + 0.0f;
    o->s.crackle.interval = iv;
    if (p != 0.0f) crackle_event(o, p);
  } else {
    o->s.crackle.elapsed = o->s.crackle.elapsed + step;
  }
  const float a = o->s.crackle.a;
  o->s.crackle.env = fmaf(1.0f - a, o->s.crackle.env, a * 0.0f);
  const float x = o->s.crackle.env * crackle_draw(o);
  const float lp = mo_lsvf(o->s.crackle.s1, x, o->s.crackle.g1, 1.4144272f, 0, 0);
  float hp = 0.0f;
  (void)mo_lsvf(o->s.crackle.s2, lp, o->s.crackle.g2, 2.857143f, 0, &hp);
  const float v = o->s.crackle.drive * hp;
  const float c = v < -1.0f ? -1.0f : fminf(v, 1.0f);
  return o->s.crackle.level * c;
}

/* ---- Shepard's Pi ---- */

/* Shepard's Pi (15), at the host rate. The rotation tables give rotation
 * r, partial k: octave (k - r) mod 8, multiplier 2^((k - r) mod 8). Eight
 * parabolic sines an octave apart from 20 Hz; a glide phase moving
 * (2 M1 - 1)^3 cycles a second, plus the fraction of the note's octave
 * above 20 Hz (the fast log2), turns them through the 8 octaves; each is
 * weighted by a window of 2 + 5.5 M2 octaves centred on the note, with
 * half-octave ramps, its low end at least 0.5 and its high end at most
 * 7. */
static void shepard_init(le_meld_osc* o) {
  o->s.shepard.w = 2.0f;
  o->s.shepard.lo = 0.5f;
  o->s.shepard.hi = 1.0f;
}

static void shepard_window(le_meld_osc* o) {
  const float h = o->s.shepard.w * 0.5f;
  o->s.shepard.lo = fmaxf(o->s.shepard.oct - h, 0.5f);
  o->s.shepard.hi = fminf(h + o->s.shepard.oct, 7.0f);
}

static void shepard_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float q = fmaxf(hz, 20.0f) / 20.0f;
  uint32_t b;
  memcpy(&b, &q, sizeof(b));
  const uint32_t mb = (b & 0x7fffffu) | 0x3f800000u;
  float m;
  memcpy(&m, &mb, sizeof(m));
  m = m + -1.0f;
  float c = fmaf(m, -0.0384236239f, 0.388326496f);
  c = fmaf(m, c, 2.11962175f);
  o->s.shepard.oct = (m * c) / (m + 1.46952462f) + (float)(((int32_t)b >> 23) - 127);
  const float s = m1 - (1.0f - m1);
  o->s.shepard.step = s * (s * s) / o->rate;
  o->s.shepard.w = fmaf(1.0f - m2, 2.0f, m2 * 7.5f);
  shepard_window(o);
}

static void shepard_reset(le_meld_osc* o, float phase) {
  o->s.shepard.p = 0.0f;
  for (int k = 0; k < 8; ++k) o->s.shepard.ph[k] = phase;
}

static float shepard_tick(le_meld_osc* o) {
  const float p0 = o->s.shepard.p;
  float p = fm_wrap(p0 + o->s.shepard.step);
  if (p < 0.0f) p = p + 1.0f;
  if (p == 1.0f) p = 0.99999988f;
  o->s.shepard.p = p;
  const float a = fm_wrap(p0 + (o->s.shepard.oct - floorf(o->s.shepard.oct)));
  const float a8 = a * 8.0f;
  const int32_t r = 7 - (int32_t)floorf(a8);
  const float x = a8 - floorf(a8);
  const float f = mm_exp2(x) * 20.0f;
  float y[8];
  for (int k = 0; k < 8; ++k) {
    const int32_t j = (k - r) & 7;
    const float at = (float)j + x;
    const float inc = fminf((float)(1u << j) * f / o->rate, 0.5f);
    const float ph = o->s.shepard.ph[k];
    o->s.shepard.ph[k] = fm_wrap(inc + ph);
    float wl = (at - o->s.shepard.lo) + (at - o->s.shepard.lo);
    wl = fmaxf(fminf(wl, 1.0f), 0.0f);
    float wh = (o->s.shepard.hi - at) + (o->s.shepard.hi - at);
    wh = fmaxf(fminf(wh, 1.0f), 0.0f);
    const float t = 0.5f - ph;
    const float u = fabsf(t);
    y[k] = fminf(wl, wh) * copysignf(u * (0.5f - u) * 16.0f, t);
  }
  /* four lanes, each the sum of partials k and k + 4, added pairwise */
  float l[4];
  for (int k = 0; k < 4; ++k) l[k] = (y[k] + 0.0f) + y[k + 4];
  return ((l[0] + l[1]) + (l[2] + l[3])) * 2.20000005f / o->s.shepard.w;
}

/* ---- Bitgrunge ---- */

/* Bitgrunge: its resampler is off, so the core runs at the host rate. A
 * counter advances 32 min(f, rate/2) / rate steps a sample; each step also
 * draws once and counts again when (u + 1) / 2 <= p. The output is +0.7
 * when the parity of the counter's bits a .. b - 1 is 1, -0.7 otherwise,
 * recomputed only when the counter moved. The note start reseeds the
 * generator with a constant, so the glitches repeat on every note. */
static void grunge_bits(le_meld_osc* o) {
  const float m1 = o->s.grunge.m1, m2 = o->s.grunge.m2;
  const uint32_t a = (uint32_t)fmaf(1.0f - m1, 9.0f, m1 * 0.0f);
  o->s.grunge.a = a;
  o->s.grunge.b = (uint32_t)fmaf(1.0f - m2, 16.0f, (float)(a + 1) * m2);
}

static void grunge_init(le_meld_osc* o) {
  o->s.grunge.gx = 0xFFFFFFFFu;
  o->s.grunge.gy = 0x00D643A7u;
  o->s.grunge.crate = fminf(o->rate, 44100.0f);
  mo_up_init(&o->s.grunge.up, o->s.grunge.crate, o->rate);
}

static void grunge_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float cr = o->s.grunge.crate;
  const float half = cr * 0.5f;
  o->s.grunge.inc = ((half < hz ? half : hz) * 32.0f) / cr;
  o->s.grunge.m1 = m1;
  o->s.grunge.m2 = m2;
  grunge_bits(o);
  const float g = fminf(fmaxf(m2, 0.5f), 1.0f) + -0.5f;
  const float gg = g + g;
  o->s.grunge.p = fmaf(1.0f - gg, 0.0f, gg * 0.00999999978f);
}

static void grunge_reset(le_meld_osc* o, float phase) {
  o->s.grunge.gx = 0xFFFFFFFFu;
  o->s.grunge.gy = 0x00D643A7u;
  o->s.grunge.frac = phase;
  o->s.grunge.count = 0;
  mo_up_reset(&o->s.grunge.up);
}

static float grunge_core(le_meld_osc* o) {
  const float t = o->s.grunge.inc + o->s.grunge.frac;
  uint32_t n = (uint32_t)t;
  o->s.grunge.frac = t - (float)(uint32_t)t;
  const uint32_t before = o->s.grunge.count;
  uint32_t c = before + n;
  for (; n != 0; --n) {
    const float u = mo_g_bipolar(mo_g_next(&o->s.grunge.gx, &o->s.grunge.gy));
    if (!(fmaf(u, 0.5f, 0.5f) > o->s.grunge.p)) c++;
  }
  o->s.grunge.count = c;
  if (c != before) {
    const uint32_t a = o->s.grunge.a, b = o->s.grunge.b;
    uint32_t par = 0;
    if (b > a) {
      for (uint32_t k = a; k < b; ++k) par ^= (c >> k) & 1u;
    }
    o->s.grunge.high = par == 1u;
  }
  return o->s.grunge.high ? 0.699999988f : -0.699999988f;
}

static float grunge_tick(le_meld_osc* o) { return mo_up_tick(&o->s.grunge.up, o, grunge_core); }

/* ---- Bubble ---- */

/* Bubble. Events as Crackle's (an interval generator), each drawing a
 * radius R = R0 (1 + sigma z) from the other generator (z a Box-Muller
 * value with a sine of a quarter turn, clamped to +-10); a radius in
 * (0.0003, 0.15) takes the next of 64 slots (16 groups of 4, a group
 * skipped while all four are quiet) if that one has rung down. Both
 * generators are seeded differently per instance. */
static void bubble_init(le_meld_osc* o) {
  mo_g_seed(&o->s.bubble.bx, &o->s.bubble.by, &o->rng);
  mo_g_seed(&o->s.bubble.ex, &o->s.bubble.ey, &o->rng);
  for (int i = 0; i < LE_MELD_BUBBLES; ++i) {
    o->s.bubble.decay[i] = 0.5f;
    o->s.bubble.freq[i] = 100.0f;
  }
  o->s.bubble.lambda = 1.0f;
  o->s.bubble.step = 1.0f / o->rate;
  o->s.bubble.r0 = 1.0f;
}

static void bubble_set(le_meld_osc* o, float hz, float m1, float m2) {
  const float half = o->rate * 0.5f;
  o->s.bubble.r0 = hz < 20.0f ? 0.150000006f : 3.0f / (half < hz ? half : hz);
  const float lambda = fmaf(mo_fpow(m1, 3.0f), 498.5f, 1.5f);
  o->s.bubble.lambda = lambda;
  o->s.bubble.interval = (mo_flog2(crackle_q(o->s.bubble.rho)) * -0.693147182f) / lambda;
  mm_ramp_to(&o->s.bubble.gain,
             mm_exp2(fmaf(1.0f - m1, 12.0f, m1 * 0.0f) * 0.0500000007f * 3.32192802f), o->ramp_n);
  o->s.bubble.sigma = fmaf(1.0f - m2, 0.150000006f, m2 + m2);
}

static void bubble_reset(le_meld_osc* o) {
  memset(o->s.bubble.amp, 0, sizeof(o->s.bubble.amp));
  o->s.bubble.elapsed = o->s.bubble.interval;
  mm_ramp_snap(&o->s.bubble.gain);
  o->s.bubble.fresh = 1;
}

/* A bubble of radius r in slot i: van den Doel's damping and its rising
 * pitch, xi the rise per damping. */
static void bubble_start(le_meld_osc* o, int32_t i, float r, float xi) {
  if (o->s.bubble.amp[i] > 0.00999999978f) return;
  const float sq = sqrtf(r);
  const float a = fminf(sq + sq, 0.400000006f);
  const float p15 = r == 0.0f ? 0.0f : mm_exp2(mo_flog2(r) * -1.5f);
  const float delta = fmaf(p15, 0.00719999988f, 0.129999995f / r);
  o->s.bubble.amp[i] = a;
  o->s.bubble.decay[i] = 1.0f - delta / o->rate;
  const float f0 = 3.0f / r;
  o->s.bubble.freq[i] = f0;
  o->s.bubble.rise[i] = ((f0 * xi) * delta) * o->s.bubble.step;
  o->s.bubble.ph[i] = 0.0f;
}

static void bubble_event(le_meld_osc* o, float p) {
  const float u1 = mo_g_bipolar(mo_g_next(&o->s.bubble.bx, &o->s.bubble.by));
  const float rad = sqrtf((1.0f - mo_flog2(1.0f - u1)) * 1.38629436f);
  const float u2 = mo_g_bipolar(mo_g_next(&o->s.bubble.bx, &o->s.bubble.by));
  const float t = u2 * 1.57079637f;
  const float t2 = t * t;
  float c = fmaf(t2, -0.000182845673f, 0.00830482505f);
  c = fmaf(t2, c, -0.166649491f);
  c = fmaf(t2, c, 0.999998331f);
  float z = (t * c) * rad;
  z = z < -10.0f ? -10.0f : fminf(z, 10.0f);
  const float r = o->s.bubble.r0 * fmaf(z, o->s.bubble.sigma, 1.0f);
  if (!(r > 0.000300000014f && r < 0.150000006f)) return;
  const float xi = p * 0.300000012f;
  o->s.bubble.slot = o->s.bubble.slot + 1 > 63 ? 0 : o->s.bubble.slot + 1;
  bubble_start(o, o->s.bubble.slot, r, xi);
}

static float bubble_tick(le_meld_osc* o) {
  o->s.bubble.fresh = 0;
  if (o->s.bubble.elapsed >= o->s.bubble.interval) {
    const float rho = mo_g_bipolar(mo_g_next(&o->s.bubble.ex, &o->s.bubble.ey));
    o->s.bubble.rho = rho;
    const float iv = (mo_flog2(crackle_q(rho)) * -0.693147182f) / o->s.bubble.lambda;
    const float ar = fabsf(rho);
    const float p = fmaf(1.0f - ar, 0.00999999978f, 1.0f * ar);
    o->s.bubble.elapsed = o->s.bubble.step + 0.0f;
    o->s.bubble.interval = iv;
    if (p != 0.0f) bubble_event(o, p);
  } else {
    o->s.bubble.elapsed = o->s.bubble.elapsed + o->s.bubble.step;
  }
  float acc[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  const float rate = o->rate, half = rate * 0.5f;
  for (int32_t grp = 0; grp < LE_MELD_BUBBLES / 4; ++grp) {
    const int32_t b = 4 * grp;
    if (!(o->s.bubble.amp[b] > 0.00100000005f || o->s.bubble.amp[b + 1] > 0.00100000005f ||
          o->s.bubble.amp[b + 2] > 0.00100000005f || o->s.bubble.amp[b + 3] > 0.00100000005f)) {
      continue;
    }
    for (int32_t l = 0; l < 4; ++l) {
      const int32_t i = b + l;
      const float inc = o->s.bubble.freq[i] / rate;
      const float p0 = o->s.bubble.ph[i];
      const float n = inc + p0;
      o->s.bubble.ph[i] = n >= 1.0f ? n + -1.0f : n;
      o->s.bubble.inc[i] = inc;
      const float a = o->s.bubble.amp[i] * o->s.bubble.decay[i];
      o->s.bubble.amp[i] = a;
      o->s.bubble.freq[i] = fminf(o->s.bubble.freq[i] + o->s.bubble.rise[i], half);
      /* the parabolic sine of the phase before its step */
      const float t = 0.5f - p0;
      const float at = fabsf(t);
      const float v = copysignf((at * (0.5f - at)) * 16.0f, t);
      acc[l] = acc[l] + a * v;
    }
  }
  const float g = o->s.bubble.gain.cur;
  mm_ramp_tick(&o->s.bubble.gain);
  return g * ((acc[0] + acc[1]) + (acc[2] + acc[3]));
}

/* ---- the interface ---- */

void le_meld_osc_init(le_meld_osc* o, float rate, uint32_t seed, float (*loop)[LE_MELD_LOOP_MAX],
                      const le_meld_nl_fill* fill) {
  memset(o, 0, sizeof(*o));
  o->nloop.buf = loop;
  o->nloop.fill = fill;
  le_meld_osc_tables();
  o->rate = rate;
  o->irate = fminf(rate, 44100.0f);
  o->rng = seed != 0 ? seed : 0x9e3779b9u;
  o->ramp_n = (int32_t)(rate * 0.005f);
  if (o->ramp_n < 1) o->ramp_n = 1;
  o->hz = 261.6256f;
  o->note = 60.0f;
  o->ratio = 1.0f;
  nl_build(&o->nloop, rate); /* Noise Loop's buffers, filled once */
  le_meld_osc_set_type(o, LE_MELD_OSC_BASIC);
}

void le_meld_osc_set_type(le_meld_osc* o, int32_t type) {
  if (type < 0 || type >= LE_MELD_OSC_TYPES) type = LE_MELD_OSC_BASIC;
  o->type = type;
  o->fresh_set = 1;
  memset(&o->s, 0, sizeof(o->s));
  memset(&o->rs, 0, sizeof(o->rs));
  le_meld_osc_snap(o);
  switch (type) {
    case LE_MELD_OSC_BASIC: basic_init(o); break;
    case LE_MELD_OSC_DUAL_BASIC: dual_init(o); break;
    case LE_MELD_OSC_NOISY_SHAPES: noisy_init(o); break;
    case LE_MELD_OSC_SQUARE_SYNC: sync_init(o); break;
    case LE_MELD_OSC_SQUARE_5TH: sq5_init(o); break;
    case LE_MELD_OSC_SUB: sub_init(o); break;
    case LE_MELD_OSC_SWARM_SINE:
    case LE_MELD_OSC_SWARM_TRIANGLE:
    case LE_MELD_OSC_SWARM_SAW:
    case LE_MELD_OSC_SWARM_SQUARE:
      swarm_init(o);
      break;
    case LE_MELD_OSC_CHORD: o->s.chord.left = 1; break;
    case LE_MELD_OSC_SIMPLE_FM: sfm_init(o); break;
    case LE_MELD_OSC_HARMONIC_FM: hfm_init(o); break;
    case LE_MELD_OSC_FOLD_FM: ffm_init(o); break;
    case LE_MELD_OSC_SQUELCH: squelch_init(o); break;
    case LE_MELD_OSC_CHIP: chip_init(o); break;
    case LE_MELD_OSC_SHEPARD: shepard_init(o); break;
    case LE_MELD_OSC_FILTERED_NOISE: fnoise_init(o); break;
    case LE_MELD_OSC_BITGRUNGE: grunge_init(o); break;
    case LE_MELD_OSC_CRACKLE: crackle_init(o); break;
    case LE_MELD_OSC_TARP: tarp_init(o); break;
    case LE_MELD_OSC_EXTRATONE: extratone_init(o); break;
    case LE_MELD_OSC_RAIN: rain_init(o); break;
    case LE_MELD_OSC_BUBBLE: bubble_init(o); break;
    default: break;
  }
}

void le_meld_osc_set(le_meld_osc* o, float hz, float note, float ratio, float m1, float m2) {
  o->hz = hz;
  o->note = note;
  o->ratio = ratio;
  m1 = mo_clamp(m1, 0.0f, 1.0f);
  m2 = mo_clamp(m2, 0.0f, 1.0f);
  /* the types that call their macro setters only when a macro changes, as
   * Live's Meld does, and keep their own ramps */
  switch (o->type) {
    case LE_MELD_OSC_DUAL_BASIC: dual_set(o, hz, m1, m2); return;
    case LE_MELD_OSC_NOISY_SHAPES: noisy_set(o, hz, m1, m2); return;
    case LE_MELD_OSC_SQUARE_SYNC: sync_set(o, hz, m1, m2); return;
    case LE_MELD_OSC_SQUARE_5TH: sq5_set(o, hz, m1, m2); return;
    case LE_MELD_OSC_SUB: sub_set(o, hz, m1, m2); return;
    default: break;
  }
  /* Live's Meld calls a macro's setter only when that macro changes, and
   * the setter restarts its ramps from where they are even toward the same
   * target; the frequency setter runs every control tick */
  o->c1 = o->fresh_set || m1 != o->m1_to;
  o->c2 = o->fresh_set || m2 != o->m2_to;
  o->fresh_set = 0;
  o->m1_to = m1;
  o->m2_to = m2;
  switch (o->type) {
    case LE_MELD_OSC_BASIC: basic_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_SWARM_SINE:
    case LE_MELD_OSC_SWARM_TRIANGLE:
    case LE_MELD_OSC_SWARM_SAW:
    case LE_MELD_OSC_SWARM_SQUARE:
      swarm_set(o, m1, m2);
      break;
    case LE_MELD_OSC_CHORD:
      o->s.chord.m1 = m1;
      o->s.chord.m2 = m2;
      break;
    case LE_MELD_OSC_SIMPLE_FM: sfm_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_HARMONIC_FM: hfm_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_FOLD_FM: ffm_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_SQUELCH: squelch_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_CHIP: chip_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_SHEPARD: shepard_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_FILTERED_NOISE: fnoise_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_BITGRUNGE: grunge_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_CRACKLE: crackle_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_TARP: tarp_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_EXTRATONE: extratone_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_RAIN: rain_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_BUBBLE: bubble_set(o, hz, m1, m2); break;
    case LE_MELD_OSC_NOISE_LOOP: nl_set(o, hz, m1, m2); break;
    default: break;
  }
}

void le_meld_osc_snap(le_meld_osc* o) {
  switch (o->type) {
    case LE_MELD_OSC_BASIC: basic_snap(o); break;
    case LE_MELD_OSC_SIMPLE_FM: mm_ramp_snap(&o->s.sfm.index); break;
    case LE_MELD_OSC_SQUELCH: mm_ramp_snap(&o->s.squelch.index); break;
    case LE_MELD_OSC_HARMONIC_FM: fmc_snap(&o->s.hfm.fm); break;
    case LE_MELD_OSC_FOLD_FM: fmc_snap(&o->s.ffm.fm); break;
    case LE_MELD_OSC_SWARM_SINE:
    case LE_MELD_OSC_SWARM_TRIANGLE:
    case LE_MELD_OSC_SWARM_SAW:
    case LE_MELD_OSC_SWARM_SQUARE:
      swarm_snap(o);
      break;
    case LE_MELD_OSC_CRACKLE:
      if (o->s.crackle.fresh) o->s.crackle.elapsed = o->s.crackle.interval;
      break;
    case LE_MELD_OSC_BUBBLE:
      if (o->s.bubble.fresh) {
        o->s.bubble.elapsed = o->s.bubble.interval;
        mm_ramp_snap(&o->s.bubble.gain);
      }
      break;
    default:
      break;
  }
}

void le_meld_osc_reset(le_meld_osc* o, float phase) {
  switch (o->type) {
    case LE_MELD_OSC_BASIC: basic_reset(o, phase); break;
    case LE_MELD_OSC_DUAL_BASIC: dual_reset(o, phase); break;
    case LE_MELD_OSC_NOISY_SHAPES: noisy_reset(o, phase); break;
    case LE_MELD_OSC_SQUARE_SYNC: sync_reset(o, phase); break;
    case LE_MELD_OSC_SQUARE_5TH:
      o->s.sq5.ph = phase;
      o->s.sq5.dirty = 1;
      break;
    case LE_MELD_OSC_SUB: sub_reset(o, phase); break;
    case LE_MELD_OSC_SWARM_SINE:
    case LE_MELD_OSC_SWARM_TRIANGLE:
    case LE_MELD_OSC_SWARM_SAW:
    case LE_MELD_OSC_SWARM_SQUARE:
      swarm_reset(o);
      break;
    case LE_MELD_OSC_CHORD: chord_reset(o, phase); break;
    case LE_MELD_OSC_FILTERED_NOISE:
      o->s.fnoise.s1[0] = o->s.fnoise.s1[1] = o->s.fnoise.s2[0] = o->s.fnoise.s2[1] = 0.0f;
      break;
    case LE_MELD_OSC_SIMPLE_FM: sfm_reset(o, phase); break;
    case LE_MELD_OSC_HARMONIC_FM: hfm_reset(o, phase); break;
    case LE_MELD_OSC_FOLD_FM: ffm_reset(o, phase); break;
    case LE_MELD_OSC_SQUELCH: squelch_reset(o, phase); break;
    case LE_MELD_OSC_TARP: tarp_reset(o, phase); break;
    case LE_MELD_OSC_EXTRATONE: extratone_reset(o, phase); break;
    case LE_MELD_OSC_RAIN: rain_reset(o); break;
    case LE_MELD_OSC_NOISE_LOOP: nl_note(&o->nloop, phase); break;
    case LE_MELD_OSC_CHIP: chip_reset(o, phase); break;
    case LE_MELD_OSC_CRACKLE:
      o->s.crackle.s1[0] = o->s.crackle.s1[1] = o->s.crackle.s2[0] = o->s.crackle.s2[1] = 0.0f;
      o->s.crackle.elapsed = o->s.crackle.interval;
      o->s.crackle.fresh = 1;
      break;
    case LE_MELD_OSC_SHEPARD: shepard_reset(o, phase); break;
    case LE_MELD_OSC_BITGRUNGE: grunge_reset(o, phase); break;
    case LE_MELD_OSC_BUBBLE: bubble_reset(o); break;
    default: break;
  }
}

/* The retriggers: Tarp and Extratone restart the sweep from the held
 * time and curve without touching the phase or the filter; Rain restarts
 * its 0.1 Hz sine at (1, 0); Chip clears the trill phase; Shepard's Pi
 * clears the glide phase. Filtered Noise, Bitgrunge, Crackle, Bubble,
 * Simple FM, Harmonic FM, Fold FM and Squelch do nothing. */
void le_meld_osc_retrigger(le_meld_osc* o) {
  switch (o->type) {
    case LE_MELD_OSC_TARP:
    case LE_MELD_OSC_EXTRATONE:
      kick_sweep(&o->s.tarp.k);
      break;
    case LE_MELD_OSC_RAIN:
      o->s.rain.sx = 1.0f;
      o->s.rain.sy = 0.0f;
      break;
    case LE_MELD_OSC_CHIP:
      o->s.chip.tph = 0.0f;
      break;
    case LE_MELD_OSC_SHEPARD:
      o->s.shepard.p = 0.0f;
      break;
    default:
      break;
  }
}

float le_meld_osc_tick(le_meld_osc* o) {
  switch (o->type) {
    case LE_MELD_OSC_BASIC: return basic_tick(o);
    case LE_MELD_OSC_DUAL_BASIC: return dual_tick(o);
    case LE_MELD_OSC_NOISY_SHAPES: return noisy_tick(o);
    case LE_MELD_OSC_SQUARE_SYNC: return sync_tick(o);
    case LE_MELD_OSC_SQUARE_5TH: return sq5_tick(o);
    case LE_MELD_OSC_SUB: return sub_tick(o);
    case LE_MELD_OSC_SWARM_SINE:
    case LE_MELD_OSC_SWARM_TRIANGLE:
    case LE_MELD_OSC_SWARM_SAW:
    case LE_MELD_OSC_SWARM_SQUARE:
      return swarm_tick(o);
    case LE_MELD_OSC_HARMONIC_FM: return herm_tick(o, &o->s.hfm.rs, hfm_gen);
    case LE_MELD_OSC_FOLD_FM: return herm_tick(o, &o->s.ffm.rs, ffm_gen) * 1.39999998f;
    case LE_MELD_OSC_SQUELCH: return herm_tick(o, &o->s.squelch.rs, squelch_gen);
    case LE_MELD_OSC_SIMPLE_FM: return herm_tick(o, &o->s.sfm.rs, sfm_gen);
    case LE_MELD_OSC_TARP: return tarp_tick(o);
    case LE_MELD_OSC_EXTRATONE: return extratone_tick(o);
    case LE_MELD_OSC_FILTERED_NOISE: return fnoise_tick(o);
    case LE_MELD_OSC_RAIN: return rain_tick(o);
    case LE_MELD_OSC_NOISE_LOOP: return noise_loop_tick(o);
    case LE_MELD_OSC_CHIP: return herm_tick(o, &o->s.chip.rs, chip_gen);
    case LE_MELD_OSC_CRACKLE: return crackle_tick(o);
    case LE_MELD_OSC_SHEPARD: return shepard_tick(o);
    case LE_MELD_OSC_BITGRUNGE: return grunge_tick(o);
    case LE_MELD_OSC_BUBBLE: return bubble_tick(o);
    case LE_MELD_OSC_CHORD: return chord_tick(o);
    default: return 0.0f;
  }
}
