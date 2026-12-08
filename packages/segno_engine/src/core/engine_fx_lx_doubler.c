/* The Looper X's doubler: see engine_fx_lx_doubler.h. Every multiply and
 * add rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_doubler.h"

#include <math.h>
#include <string.h>

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#define LE_LX_HALF_PI 1.57079637f
#define LE_LX_DBL_EPS 1.1920929e-07f
/* The racks' mix, through the equal-power law. */
#define LE_LX_DBL_MIX 0.800000012f

/* One step of the minimal-standard generator, 16807 x mod 2^31 - 1, in
 * Schrage's form. */
static uint32_t le_lx_minstd(uint32_t x) {
  const uint32_t q = x / 127773u;
  uint32_t r = (x % 127773u) * 16807u;
  const uint32_t s = q * 2836u;
  if (r < s) r += 0x7fffffffu;
  return r - s;
}

uint32_t le_lx_doubler_seed(uint32_t seed) {
  const uint32_t s = seed % 0x7fffffffu;
  return s == 0u ? 1u : s;
}

/* One step of the delay control's glide. A new target starts a glide of
 * glide_n samples; one within the tolerance lands at once. */
static void le_lx_doubler_glide(le_lx_doubler* d) {
  int32_t n = d->ms_left;
  const float t = d->ms_target;
  if (!(n != 0 && fabsf(t - d->ms_last) <= LE_LX_DBL_EPS)) {
    d->ms_last = t;
    if (fabsf(t - d->ms) < LE_LX_DBL_EPS) {
      d->ms_left = 0;
      d->ms = t;
      d->ms_moving = 0;
      return;
    }
    n = d->glide_n;
  }
  n = n - 1;
  d->ms_left = n;
  if (n == 0) {
    d->ms = t;
    d->ms_moving = 0;
    return;
  }
  d->ms = t * d->glide_b + d->glide_a * d->ms;
}

/* The longest delay at the glide's current value, held inside the line. */
static void le_lx_doubler_longest(le_lx_doubler* d) {
  float v = d->ms;
  if (v < 1.0f) v = 1.0f;
  float longest = d->ms_to_n * v;
  if (longest > (float)(LE_LX_DOUBLER_RING - 1u)) {
    longest = (float)(LE_LX_DOUBLER_RING - 1u);
  }
  d->longest = longest;
}

void le_lx_doubler_set_spread(le_lx_doubler* d, float spread) {
  const float e = spread - 1.0f;
  float t = e * e;
  t = t * t;
  t = t * e;
  t = t * t;
  d->ex = 1.0f + t * 999.0f;
}

void le_lx_doubler_set_ms(le_lx_doubler* d, float ms) {
  d->ms_target = ms;
  d->ms_moving = 1;
}

void le_lx_doubler_prepare(le_lx_doubler* d, float fs, float ms, float spread,
                           uint32_t rng) {
  d->fs = fs;
  const float n8 = fs * 0.125f;
  d->n = (0.0f < n8) ? (uint32_t)n8 : 0u;
  d->rng = rng;
  d->w = 0u;
  const float m = LE_LX_DBL_MIX * LE_LX_HALF_PI;
  d->dry = cosf(m);
  d->wet = sinf(m);
  d->ms_to_n = fs * 0.00100000005f;
  const float r = roundf(fs * 0.125f);
  const uint32_t g = (0.0f < r) ? (uint32_t)r : 0u;
  const float a = expf(-6.28318548f / (float)g);
  d->glide_n = (int32_t)g;
  d->glide_a = a;
  d->glide_b = 1.0f - a;
  d->ms_target = ms;
  d->ms = ms;
  d->ms_last = 0.0f;
  d->ms_left = 0;
  le_lx_doubler_glide(d);
  le_lx_doubler_longest(d);
  le_lx_doubler_set_spread(d, spread);
  memset(d->side, 0, sizeof(d->side));
}

void le_lx_doubler_clear(le_lx_doubler* d) {
  memset(d->ring, 0, sizeof(d->ring));
}

static float le_lx_doubler_side_tick(le_lx_doubler* d, int ch, float x) {
  le_lx_doubler_side* s = &d->side[ch];
  float* ring = d->ring[ch];
  const uint32_t mask = LE_LX_DOUBLER_RING - 1u;
  const uint32_t w = d->w;
  ring[w] = x;
  int32_t hold = s->hold;
  if (hold < 1) {
    /* A new period and a new delay, and the crossfade to it starts. */
    const float longest = d->longest;
    const uint32_t n = d->n;
    const uint32_t x1 = le_lx_minstd(d->rng);
    hold = (int32_t)(n + (uint32_t)(((uint64_t)x1 * (uint64_t)(n + 1u)) >> 32));
    const uint32_t x2 = le_lx_minstd(x1);
    d->rng = x2;
    const float u0 = (float)(uint32_t)(x2 - 1u);
    float u = u0 * 4.65661287e-10f;
    if (!(u0 < 2147483648.0f)) u = 0.99999994f;
    const float p = powf((longest * u) / longest, d->ex);
    s->fade = (int32_t)n;
    const float t = longest * p;
    s->next = (0.0f < t) ? (uint32_t)t : 0u;
  }
  s->hold = hold - 1;
  float v = ring[(w - s->tap) & mask];
  const int32_t xf = s->fade;
  if (xf >= 1) {
    const float ang = (1.0f - (float)xf / (float)d->n) * LE_LX_HALF_PI;
    const float sn = sinf(ang);
    const float cs = cosf(ang);
    const float v2 = ring[(w - s->next) & mask];
    s->fade = xf - 1;
    if (xf - 1 == 0) s->tap = s->next;
    v = v2 * sn + v * cs;
  }
  float y = v * d->wet;
  y = y + x * d->dry;
  return y;
}

void le_lx_doubler_tick(le_lx_doubler* d, float* l, float* r) {
  if (d->ms_moving) {
    le_lx_doubler_glide(d);
    le_lx_doubler_longest(d);
  }
  *l = le_lx_doubler_side_tick(d, 0, *l);
  *r = le_lx_doubler_side_tick(d, 1, *r);
  d->w = (d->w + 1u) & (LE_LX_DOUBLER_RING - 1u);
}
