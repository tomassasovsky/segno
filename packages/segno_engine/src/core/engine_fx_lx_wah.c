/* The Looper X's wah: see engine_fx_lx_wah.h. Every multiply and add
 * rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_wah.h"

#include <math.h>

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_wah_tables.inc"

#define LE_LX_TWO_PI 6.28318548f
/* The glide's tolerance: a target this close counts as reached. */
#define LE_LX_WAH_EPS 1.1920929e-07f

/* A taper at [x]: the points' values, linear between them, held past the
 * ends. */
static float le_lx_wah_taper(float x, const float (*p)[2], int n) {
  int lo = 0;
  int len = n;
  while (len > 0) {
    const int h = len >> 1;
    if (p[lo + h][0] < x) {
      lo += h + 1;
      len -= h + 1;
    } else {
      len = h;
    }
  }
  if (lo == n) return p[n - 1][1];
  float y = p[lo][1];
  if (lo != 0) {
    const float t = (p[lo][0] - x) / (p[lo][0] - p[lo - 1][0]);
    y = (1.0f - t) * y + t * p[lo - 1][1];
  }
  return y;
}
#define LE_LX_WAH_TAPER(x, t) \
  le_lx_wah_taper((x), (t), (int)(sizeof(t) / sizeof((t)[0])))

/* The curve [c] at [x], linear between its points. */
static float le_lx_wah_curve(const float* c, float x) {
  const float f = (x - LE_LX_WAH_CURVE_OFF) * LE_LX_WAH_CURVE_SCALE;
  float w0;
  float w1;
  unsigned i;
  unsigned j;
  if (f < 0.0f) {
    w0 = 1.0f;
    w1 = 0.0f;
    i = 0u;
    j = 1u;
  } else {
    float k = LE_LX_WAH_CURVE_MAX;
    if (f < LE_LX_WAH_CURVE_MAX) k = f;
    i = (0.0f < k) ? (unsigned)(int)k : 0u;
    j = i + 1u;
    w0 = (1.0f - k) + (float)i;
    w1 = k - (float)i;
  }
  return w1 * c[j] + w0 * c[i];
}

/* The coefficients at the pedal's current position. */
static void le_lx_wah_design(le_lx_wah* w) {
  const float p = w->pedal;
  w->level = 1.0f * LE_LX_WAH_TAPER(p, LE_LX_WAH_LEVEL);
  w->f = (LE_LX_WAH_TAPER(p, LE_LX_WAH_HZ) * LE_LX_TWO_PI) / w->fs;
  w->damp = LE_LX_WAH_TAPER(p, LE_LX_WAH_DAMP);
  const float lp = LE_LX_WAH_TAPER(p, LE_LX_WAH_LP);
  w->lp = lp;
  w->bp = 1.0f - lp;
  w->hp = LE_LX_WAH_TAPER(p, LE_LX_WAH_HP);
}

/* One step of the pedal's glide. A new target starts a glide of glide_n
 * samples; one within the tolerance of the pedal lands at once. */
static void le_lx_wah_glide(le_lx_wah* w) {
  int32_t n = w->left;
  const float t = w->target;
  if (!(n != 0 && fabsf(t - w->last) <= LE_LX_WAH_EPS)) {
    if (fabsf(t - w->pedal) < LE_LX_WAH_EPS) {
      w->last = t;
      w->left = 0;
      w->pedal = t;
      w->moving = 0;
      return;
    }
    n = w->glide_n;
    w->last = t;
  }
  n = n - 1;
  w->left = n;
  if (n == 0) {
    w->pedal = t;
    w->moving = 0;
    return;
  }
  w->pedal = t * w->glide_b + w->glide_a * w->pedal;
}

void le_lx_wah_prepare(le_lx_wah* w, float fs, float pedal) {
  w->fs = fs;
  w->target = pedal;
  w->pedal = pedal;
  w->last = 0.0f;
  w->left = 0;
  w->moving = 1;
  const float r = roundf(fs * 0.125f);
  const unsigned n = (0.0f < r) ? (unsigned)(int)r : 0u;
  const float a = expf(-LE_LX_TWO_PI / (float)n);
  w->glide_n = (int32_t)n;
  w->glide_a = a;
  w->glide_b = 1.0f - a;
  for (int ch = 0; ch < 2; ++ch) {
    w->s_lp[ch] = 0.0f;
    w->s_bp[ch] = 0.0f;
  }
  /* The curve's points, then shifted so that the curve passes through 0. */
  for (int i = 0; i < LE_LX_WAH_CURVE_N - 1; ++i) {
    w->curve[i] = LE_LX_WAH_CURVE[i];
  }
  w->curve[LE_LX_WAH_CURVE_N - 1] = LE_LX_WAH_CURVE_LAST;
  const float z = le_lx_wah_curve(w->curve, 0.0f);
  for (int i = 0; i < LE_LX_WAH_CURVE_N; ++i) w->curve[i] = w->curve[i] - z;
  le_lx_wah_glide(w);
  le_lx_wah_design(w);
}

void le_lx_wah_set(le_lx_wah* w, float pedal) {
  w->target = pedal;
  w->moving = 1;
}

static float le_lx_wah_side(le_lx_wah* w, int ch, float x) {
  const float lp0 = w->s_lp[ch];
  const float bp0 = w->s_bp[ch];
  const float fb = lp0 + bp0 * w->damp;
  const float hp = x * 1.0f - fb;
  const float bp = bp0 + hp * w->f;
  float mix = hp * w->hp;
  const float lp = lp0 + w->f * bp;
  w->s_bp[ch] = bp;
  w->s_lp[ch] = lp;
  mix = mix + bp * w->bp;
  mix = mix + lp * w->lp;
  mix = mix * 1.09000003f;
  /* The 2x stage: each phase's gain up, the curve, its gain down. */
  float acc = 0.0f;
  for (int p = 0; p < 2; ++p) {
    float s = 0.0f;
    for (int j = 0; j < 8; ++j) s = s + mix * LE_LX_WAH_UP[p][j];
    const float v = le_lx_wah_curve(w->curve, s);
    float d[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    for (int j = 0; j < 8; ++j) d[j & 3] = d[j & 3] + LE_LX_WAH_DOWN[p][j] * v;
    acc = acc + ((d[0] + d[2]) + (d[1] + d[3]));
  }
  const float g = 0.949999988f * w->level;
  return g * acc;
}

void le_lx_wah_tick(le_lx_wah* w, float* l, float* r) {
  if (w->moving) {
    le_lx_wah_glide(w);
    le_lx_wah_design(w);
  }
  *l = le_lx_wah_side(w, 0, *l);
  *r = le_lx_wah_side(w, 1, *r);
}
