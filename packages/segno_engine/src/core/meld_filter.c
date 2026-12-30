/*
 * meld_filter.c — Meld's filters (SEG-109). See meld_filter.h.
 */
#include "meld_filter.h"

#include <math.h>
#include <pthread.h>
#include <string.h>

#include "engine_fx_simd.h"
#include "le_math.h"
#include "meld_dsp.h"
#include "meld_shapers.h"

#define MF_PI 3.14159265358979323846f

static float mf_clamp(float x, float lo, float hi) { return x < lo ? lo : x > hi ? hi : x; }

/* tan(pi f / rate), the argument clamped below pi/2. */
static float mf_tan(float hz, float rate) {
  return le_tanf(fminf(MF_PI * fmaxf(hz, 1.0f) / rate, 1.5668f));
}

/* The resonance map the SVF types share: r = m1 clamped to 0.9, q =
 * 4r/(3r + 1), the first section's damping 2(1 - q), the second's 2 - q. */
static void mf_q(float m1, float* k1, float* k2) {
  const float r = mf_clamp(m1, 0.0f, 0.9f);
  const float q = 4.0f * r / (3.0f * r + 1.0f);
  *k1 = 2.0f * (1.0f - q);
  *k2 = 2.0f - q;
}

/* ---- the morphing SVF ---- */

/* The tap weights for morph position p = 3 m2: low at 0, band at 1, high
 * at 2, low and high (a notch) at 3, near equal power between. */
static void svf_weights(float m2, float w[3]) {
  const float p = 3.0f * m2;
  const float a = mf_clamp(fabsf(p - 1.5f) - 0.5f, 0.0f, 1.0f);
  const float b = mf_clamp(1.5f - fabsf(p - 2.5f), 0.0f, 1.0f);
  const float ab = a + b;
  w[0] = a;
  w[1] = sqrtf(fmaxf(0.0f, 1.0f - ab * ab));
  w[2] = b;
}

/* ---- the arithmetic types 9 to 16 share ---- */

/* 2 tan(w / 2) for w (2 pi f / rate) clamped to 3.1337388, by the
 * rational tangent every Meld filter's frequency setter uses. */
static float lf_tan(float w) {
  const float w2 = w * w;
  return w * fmaf(w2, -0.0965246111f, 0.999999464f) /
         fmaf(w2, fmaf(w2, 0.0099818781f, -0.429867268f), 1.0f);
}

static float lf_warp_hz(float hz, float rate) { return mm_tan_warp(hz * 6.28318548f / rate); }

/* The coefficient of the 5 ms one-pole glides: 1 - 2^(-1 / (0.005 rate)),
 * the power by the quartic on the exponent rounded to the nearest whole. */
static float lf_glide(float rate) {
  return -mm_exp2m1_near((-1.0f / fmaxf(rate * 0.005f, 9.99999997e-07f)) * 1.44269502f);
}

/* One step of a one-pole glide toward `to`. */
static float lf_glide_step(float cur, float to, float c) { return fmaf(1.0f - c, cur, c * to); }

/* The resonance map: r = m1 within [0, 0.9], q = 4r/(3r + 1) +
 * 4 max(r - 1, 0)^2; k1 = 2 (1 - q), k2 = 2 - q. */
static void lf_resonance(float m1, float* k1, float* k2) {
  const float r = fmaxf(fminf(m1, 0.899999976f), 0.0f);
  const float e = fmaxf(r + -1.0f, 0.0f);
  const float q = fmaf(e * 4.0f, e, r * 4.0f / fmaf(r, 3.0f, 1.0f));
  const float a = 1.0f - q;
  *k1 = a + a;
  const float b = fmaf(q, -0.5f, 1.0f);
  *k2 = b + b;
}

/* One sample of the trapezoidal SVF (G = g/2): s[0] the band
 * integrator, s[1] the low. */
static void lf_svf(float* s, float x, float g, float k, float* lp, float* bp, float* hp) {
  const float G = g * 0.5f;
  const float gk = G + k;
  const float h = G / fmaf(G, gk, 1.0f);
  const float d = x - s[1];
  const float v1 = h * fmaf(-gk, s[0], d);
  const float v2 = h * fmaf(G, d, s[0]);
  const float b = s[0] + v1, l = s[1] + v2;
  s[0] = fmaf(v1, 2.0f, s[0]);
  s[1] = fmaf(v2, 2.0f, s[1]);
  *lp = l;
  *bp = b;
  *hp = fmaf(-k, b, x) - l;
}

/* The taps mixed in the order Live's Meld uses: (lp w0 + bp w1) + hp w2. */
static float lf_mix(float lp, float bp, float hp, const float* w) {
  return (lp * w[0] + bp * w[1]) + hp * w[2];
}

/* ---- types 0 and 1: the morphing SVF, one stage or two ----
 * SVF 12 runs one stage; SVF 24 is the same with a second stage. Macro 1
 * sets the resonance map, Macro 2 the morph. */

static void lsvf_init(le_meld_filter* f) {
  f->s.lsvf.c = lf_glide(f->rate);
  f->s.lsvf.last_hz = f->s.lsvf.last_m1 = f->s.lsvf.last_m2 = NAN;
}

/* Macro 2 x 3 is a position over low (0), band (1), high (2) and low plus
 * high (3); between them the weights cross near equal power. */
static void lsvf_set(le_meld_filter* f, float hz, float m1, float m2) {
  if (hz != f->s.lsvf.last_hz) {
    f->s.lsvf.last_hz = hz;
    f->s.lsvf.g = lf_warp_hz(hz, f->rate);
  }
  if (m1 != f->s.lsvf.last_m1) {
    f->s.lsvf.last_m1 = m1;
    lf_resonance(m1, &f->s.lsvf.k1, &f->s.lsvf.k2);
  }
  if (m2 != f->s.lsvf.last_m2) {
    f->s.lsvf.last_m2 = m2;
    const float p = m2 * 0.75f * 4.0f;
    const float a = fabsf(p + -1.5f) + -0.5f;
    const float b = 1.5f - fabsf(p + -2.5f);
    const float wa = a < 0.0f ? 0.0f : fminf(a, 1.0f);
    const float wb = b < 0.0f ? 0.0f : fminf(b, 1.0f);
    const float ab = wa + wb;
    f->s.lsvf.w_to[0] = wa;
    f->s.lsvf.w_to[1] = sqrtf(fmaxf(1.0f - ab * ab, 0.0f));
    f->s.lsvf.w_to[2] = wb;
  }
}

/* A note start clears the integrators and jumps the weights. */
static void lsvf_reset(le_meld_filter* f) {
  memset(f->s.lsvf.s, 0, sizeof(f->s.lsvf.s));
  for (int i = 0; i < 3; ++i) f->s.lsvf.w[i] = f->s.lsvf.w_to[i];
}

static float lsvf_tick(le_meld_filter* f, float x) {
  const float c = f->s.lsvf.c;
  float* w = f->s.lsvf.w;
  for (int i = 0; i < 3; ++i) w[i] = lf_glide_step(w[i], f->s.lsvf.w_to[i], c);
  float lp, bp, hp;
  lf_svf(&f->s.lsvf.s[0], x, f->s.lsvf.g, f->s.lsvf.k1, &lp, &bp, &hp);
  const float y = lf_mix(lp, bp, hp, w);
  if (f->type != LE_MELD_FILTER_SVF24) return y;
  lf_svf(&f->s.lsvf.s[2], y, f->s.lsvf.g, f->s.lsvf.k2, &lp, &bp, &hp);
  return lf_mix(lp, bp, hp, w);
}

/* ---- type 8: EQ Peak ----
 * Macro 1 is the boost, Macro 2 the Q. A bell: one SVF with damping
 * 1 / (Q min(A, 1)), out lp + A k bp + hp, times a trim that glides. */

static void peak_init(le_meld_filter* f) {
  f->s.peak.c = lf_glide(f->rate);
  /* a new filter's values, before the setters run */
  f->s.peak.hz = 1000.0f;
  f->s.peak.q = 0.100000001f;
  f->s.peak.a = 1.0f;
  f->s.peak.db = 1.0f;
  f->s.peak.db_scale = 1.0f;
  f->s.peak.last_hz = f->s.peak.last_m1 = f->s.peak.last_m2 = NAN;
}

/* What every setter recomputes from the stored frequency, Q, boost and
 * trim. */
static void peak_coefs(le_meld_filter* f) {
  f->s.peak.g = lf_warp_hz(f->s.peak.hz, f->rate);
  const float a = f->s.peak.a;
  const float k = (1.0f / f->s.peak.q) / fminf(a, 1.0f);
  f->s.peak.k = k;
  f->s.peak.w_bp = a * k;
  const float sc = f->s.peak.db_scale;
  f->s.peak.trim_to = mm_db_gain(fmaf(1.0f - sc, 0.0f, sc * f->s.peak.db));
}

static void peak_set(le_meld_filter* f, float hz, float m1, float m2) {
  int dirty = 0;
  if (hz != f->s.peak.last_hz) {
    f->s.peak.last_hz = f->s.peak.hz = hz;
    dirty = 1;
  }
  if (m1 != f->s.peak.last_m1) {
    f->s.peak.last_m1 = m1;
    /* the boost, 0 to 24 dB, and the trim's -12 dB at full boost */
    f->s.peak.a = mm_db_gain(fmaf(1.0f - m1, 0.0f, m1 * 24.0f));
    f->s.peak.db = fmaf(1.0f - m1, 0.0f, m1 * -12.0f);
    dirty = 1;
  }
  if (m2 != f->s.peak.last_m2) {
    f->s.peak.last_m2 = m2;
    /* Q = 0.4 + 17.6 m2^3, the cube by log and power; the trim scales by
     * 1 - 0.8 m2 */
    const float x = fmaxf(m2, 9.99999997e-07f);
    const float cube = x == 0.0f ? 0.0f : mm_exp2(mm_log2(x) * 3.0f);
    f->s.peak.q = fmaf(cube, 17.6000004f, 0.400000006f);
    f->s.peak.db_scale = fmaf(m2, -0.800000012f, 1.0f);
    dirty = 1;
  }
  if (dirty) peak_coefs(f);
}

static void peak_reset(le_meld_filter* f) {
  f->s.peak.s[0] = f->s.peak.s[1] = 0.0f;
  f->s.peak.trim = f->s.peak.trim_to;
}

static float peak_tick(le_meld_filter* f, float x) {
  f->s.peak.trim = lf_glide_step(f->s.peak.trim, f->s.peak.trim_to, f->s.peak.c);
  float lp, bp, hp;
  lf_svf(f->s.peak.s, x, f->s.peak.g, f->s.peak.k, &lp, &bp, &hp);
  const float w[3] = {1.0f, f->s.peak.w_bp, 1.0f};
  return f->s.peak.trim * lf_mix(lp, bp, hp, w);
}

/* ---- type 7: Filther ----
 * Macro 1 sets the resonance map, Macro 2 the drive. The input gain, a
 * diode clipper (an RC
 * low-pass, 1 kOhm and 33 nF, across an antiparallel diode pair), the SVF
 * low-pass, the input gain again, a fixed 2-pole low-pass at 6.76 kHz, a
 * sine saturator, a 5 Hz DC blocker and the output gain. */

#define FTH_IS 1e-15f
#define FTH_VT 0.025f
#define FTH_R 1000.0f
#define FTH_VMAX 0.762583077f

static void fth_init(le_meld_filter* f) {
  const float rate = f->rate;
  f->s.filther.c = lf_glide(rate);
  f->s.filther.dk = rate * 3.30000003e-05f; /* rate R C */
  f->s.filther.g_bw = mm_tan_warp(42455.4844f / rate);
  const float g = mm_tan_warp(31.4159279f / rate);
  f->s.filther.b0 = (g * 0.0f + 2.0f) / (g + 2.0f);
  f->s.filther.a1 = (g + -2.0f) / (g + 2.0f);
  f->s.filther.last_hz = f->s.filther.last_m1 = f->s.filther.last_m2 = NAN;
}

static void fth_set(le_meld_filter* f, float hz, float m1, float m2) {
  if (hz != f->s.filther.last_hz) {
    f->s.filther.last_hz = hz;
    f->s.filther.g = lf_warp_hz(hz, f->rate);
  }
  if (m1 != f->s.filther.last_m1) {
    f->s.filther.last_m1 = m1;
    float k2;
    lf_resonance(m1, &f->s.filther.k, &k2);
  }
  if (m2 != f->s.filther.last_m2) {
    f->s.filther.last_m2 = m2;
    /* in -15 to 3 dB, out 24 to 10 dB */
    const float gin = mm_db_gain(fmaf(1.0f - m2, -15.0f, m2 * 3.0f));
    f->s.filther.gin_to = f->s.filther.gin2_to = gin;
    f->s.filther.gout_to = mm_db_gain(fmaf(1.0f - m2, 24.0f, m2 * 10.0f));
  }
}

/* A note start clears the states; the DC blocker's input starts at the
 * saturator's output for silence, 0.25 sin(0.05 pi). */
static void fth_reset(le_meld_filter* f) {
  f->s.filther.ds = f->s.filther.dv = 0.0f;
  f->s.filther.s[0] = f->s.filther.s[1] = 0.0f;
  f->s.filther.bw[0] = f->s.filther.bw[1] = 0.0f;
  {
    const uint32_t u = 0x3d20304eu;
    memcpy(&f->s.filther.dc_x, &u, sizeof(float));
  }
  f->s.filther.dc_y = 0.0f;
  f->s.filther.gin = f->s.filther.gin_to;
  f->s.filther.gin2 = f->s.filther.gin2_to;
  f->s.filther.gout = f->s.filther.gout_to;
}

/* The diode clipper: Newton on the trapezoidal step of C dv/dt = (x - v)/R
 * - 2 Is sinh(v / Vt), up to 10 iterations, the voltage held within the
 * clip. */
static float fth_diode(le_meld_filter* f, float x) {
  const float k = f->s.filther.dk;
  const float a = -(k * 2.0f) - 1.0f;
  const float sx = f->s.filther.ds + x;
  const float isvt = FTH_IS / FTH_VT;
  float v = f->s.filther.dv;
  for (int it = 9;; --it) {
    const float v0 = v;
    const float e = mm_exp2(v0 / FTH_VT * 1.44269502f);
    const float ie = 1.0f / e;
    const float sh = FTH_IS * (e - ie);
    const float ch = isvt * (e + ie);
    const float num = fmaf(-FTH_R, sh, fmaf(a, v0, sx));
    const float den = fmaf(-FTH_R, ch, a);
    const float vn = v0 - num / den;
    v = FTH_VMAX < vn ? FTH_VMAX : vn;
    if (vn < -FTH_VMAX) v = -FTH_VMAX;
    const float tol = fmaf(fabsf(v0), 0.00100000005f, 9.99999997e-07f);
    if (!(fabsf(v - v0) > tol) || it == 0) break;
  }
  f->s.filther.dv = v;
  f->s.filther.ds = fmaf(k * 4.0f, v, -f->s.filther.ds);
  return v;
}

static float fth_tick(le_meld_filter* f, float x) {
  const float c = f->s.filther.c;
  f->s.filther.gin = lf_glide_step(f->s.filther.gin, f->s.filther.gin_to, c);
  f->s.filther.gin2 = lf_glide_step(f->s.filther.gin2, f->s.filther.gin2_to, c);
  f->s.filther.gout = lf_glide_step(f->s.filther.gout, f->s.filther.gout_to, c);
  const float v = fth_diode(f, f->s.filther.gin * x);
  float lp, bp, hp;
  lf_svf(f->s.filther.s, v, f->s.filther.g, f->s.filther.k, &lp, &bp, &hp);
  const float y = f->s.filther.gin2 * lp;
  /* the fixed low-pass, damping sqrt 2 */
  float* bw = f->s.filther.bw;
  const float G = f->s.filther.g_bw * 0.5f;
  const float gk = G + 1.41421354f;
  const float h = G / fmaf(G, gk, 1.0f);
  const float d = y - bw[1];
  const float v1 = fmaf(-gk, bw[0], d) * h;
  const float v2 = fmaf(G, d, bw[0]) * h;
  const float l = bw[1] + v2;
  bw[0] = fmaf(v1, 2.0f, bw[0]);
  bw[1] = fmaf(v2, 2.0f, bw[1]);
  /* the sine saturator */
  const float z = fmaf(l, 4.0f, 0.100000001f);
  const float t = z < -1.0f ? -1.57079637f : fminf(z, 1.0f) * 1.57079637f;
  const float t2 = t * t;
  float p = fmaf(t2, -0.000182845673f, 0.00830482505f);
  p = fmaf(t2, p, -0.166649491f);
  p = fmaf(t2, p, 0.999998331f);
  const float sat = t * p * 0.25f;
  /* the DC blocker */
  const float dc = fmaf(f->s.filther.b0, sat - f->s.filther.dc_x, f->s.filther.dc_y * -f->s.filther.a1);
  f->s.filther.dc_x = sat;
  f->s.filther.dc_y = dc;
  /* the output is the saturator's alone (its wet/dry at 1) */
  return f->s.filther.gout * dc;
}

/* ---- type 5: DFM ----
 * Macro 2 is the drive; a sample recomputes the coefficients when a setter
 * has run, then runs the core. Two one-pole stages whose
 * capacitors differ by 3.3, the output fed back through a cubic soft clip
 * v - v^3/3 into both (negative into the first, positive into the second);
 * the loop solved each sample as a cubic by Cardano, the cube root by
 * Meld's log and power of two with one Newton step. The block's noise and
 * low-to-band morph inputs are 0 in Meld, so the stages take the input only
 * at the first. */

static void dfm_init(le_meld_filter* f) {
  f->s.dfm.s1 = f->s.dfm.s2 = 9.99999975e-05f;
  f->s.dfm.dirty = 1;
  f->s.dfm.last_hz = f->s.dfm.last_m1 = f->s.dfm.last_m2 = NAN;
}

static void dfm_set(le_meld_filter* f, float hz, float m1, float m2) {
  if (hz != f->s.dfm.last_hz) {
    f->s.dfm.last_hz = f->s.dfm.hz = hz;
    f->s.dfm.dirty = 1;
  }
  if (m1 != f->s.dfm.last_m1) {
    f->s.dfm.last_m1 = m1;
    f->s.dfm.r = fmaf(1.0f - m1, 0.0f, m1 * 0.99000001f);
    f->s.dfm.dirty = 1;
  }
  if (m2 != f->s.dfm.last_m2) {
    f->s.dfm.last_m2 = m2;
    f->s.dfm.pre = mm_db_gain(fmaf(1.0f - m2, 0.0f, m2 * 24.0f)); /* 0 to 24 dB */
    f->s.dfm.dirty = 1;
  }
}

/* A note start sets both states to 1e-4. */
static void dfm_reset(le_meld_filter* f) {
  f->s.dfm.s1 = f->s.dfm.s2 = 9.99999975e-05f;
  f->s.dfm.dirty = 1;
}

static void dfm_coefs(le_meld_filter* f) {
  const float fr = f->s.dfm.hz / f->rate;
  const float t = lf_tan(fminf(fr * 6.28318548f, 3.13530946f) * 0.5f);
  const float sq = 1.81659019f; /* the square root of the capacitor ratio 3.3 */
  const float a1 = (1.0f / sq) * t, a2 = sq * t;
  const float g1 = a1 / (a1 + 1.0f), g2 = a2 / (a2 + 1.0f);
  f->s.dfm.g1 = g1 < 9.99999975e-06f ? 9.99999975e-06f : g1 > 0.998000026f ? 0.998000026f : g1;
  f->s.dfm.g2 = g2 < 9.99999975e-06f ? 9.99999975e-06f : g2 > 0.998000026f ? 0.998000026f : g2;
  /* the loop gain, raised above 0.075 rate for resonances above 1 (never in
   * Meld, whose resonance stops at 0.99) */
  const float r = f->s.dfm.r;
  const float up = fmaf(fmaxf(fr + -0.075000003f, 0.0f) * 1.5f, fmaxf(r + -1.0f, 0.0f) * 2.0f, 1.0f);
  const float k = fmaxf(r * (1.0f / up), 0.00100000005f) * 1.30303025f;
  f->s.dfm.k = k;
  const float c1a = fmaf((1.0f - f->s.dfm.g1) * -f->s.dfm.g2, k, 1.0f); /* 1 - a */
  const float a = 1.0f - c1a;
  f->s.dfm.c1a = c1a;
  f->s.dfm.c3a = 1.0f / ((a + a) * 0.166666672f); /* 3 / a */
  f->s.dfm.w_in = f->s.dfm.pre * 0.666666687f * 1.0f;
}

/* v - v^3/3 on v clipped to [-1, 1]. */
static float dfm_shape(float v) {
  v = v < -1.0f ? -1.0f : fminf(v, 1.0f);
  const float t = v * 0.550321221f;
  return fmaf(t * (t * t), -2.0f, v);
}

static float dfm_tick(le_meld_filter* f, float x) {
  if (f->s.dfm.dirty) {
    dfm_coefs(f);
    f->s.dfm.dirty = 0;
  }
  const float g1 = f->s.dfm.g1, g2 = f->s.dfm.g2, k = f->s.dfm.k;
  const float s1 = f->s.dfm.s1, s2 = f->s.dfm.s2;
  const float u = x * f->s.dfm.w_in;
  /* y (1 - a) + (a/3) y^3 = S as y^3 + p y + q = 0 */
  const float p = f->s.dfm.c1a * f->s.dfm.c3a;
  const float q = f->s.dfm.c3a * -fmaf(g2, fmaf(g1, u - s1, s1 - s2), s2);
  const float h = q * 0.5f;
  const float p3 = p * 0.333333343f;
  const float d = fmaf(sqrtf(p3 * (p3 * p3) + h * h), 2.0f, -q) * 4.0f;
  const float c0 = mm_exp2(mm_log2(d) * 0.333333343f);
  const float c = fmaf(c0, 2.0f, d / (c0 * c0)) * 0.333333343f;
  const float y = (c + p * 4.0f / (c * -3.0f)) * 0.5f;
  const float fb = k * dfm_shape(y);
  const float y1 = fmaf(u - fb - s1, g1, s1);
  f->s.dfm.s1 = fmaf(y1 - s1, 2.0f, s1);
  const float y2 = fmaf(fb + y1 - s2, g2, s2);
  f->s.dfm.s2 = fmaf(y2 - s2, 2.0f, s2);
  return dfm_shape(y2) * 1.5f;
}

/* ---- type 6: Switched Resistor LP ----
 * Macro 2 is Lofi. A fixed low-pass at 20.48 kHz, a polyphase half-band
 * up-sampler, two steps at twice the rate of an SVF low-pass whose
 * integrators conduct at a fixed 21.5 kHz gain while a clock is high (the
 * clock's duty cycle the cutoff's share of that gain, its edges smoothed
 * like a band-limited pulse), and the half-band down-sampler. */

/* The half-band all-passes' coefficients: the polyphase IIR design of
 * HIIR (Laurent de Soras) for 7 coefficients and a transition band of
 * 0.125 of the rate, from Jacobi's elliptic functions; the even ones form
 * the first branch, the odd ones the second. Computed once. */
#define SRF_COEFS 7
static float g_srf_coef[SRF_COEFS];

static void srf_build(void) {
  const double pi = 3.14159265358979323846;
  const double tw = 0.125;
  double k = le_tan((1.0 - tw * 2.0) * pi / 4.0);
  k *= k;
  const double kk = sqrt(sqrt(1.0 - k * k));
  const double e = 0.5 * (1.0 - kk) / (1.0 + kk);
  const double e4 = e * e * e * e;
  const double q = e * (1.0 + e4 * (2.0 + e4 * (15.0 + 150.0 * e4)));
  const int order = SRF_COEFS * 2 + 1;
  for (int n = 0; n < SRF_COEFS; ++n) {
    const double c = (double)(n + 1);
    double num = 0.0, den = 0.0, v;
    int i = 0;
    double sgn = 1.0;
    do {
      v = le_pow(q, (double)(i * (i + 1))) * le_sin((double)(i * 2 + 1) * c * pi / order) * sgn;
      num += v;
      sgn = -sgn;
      ++i;
    } while (fabs(v) > 1e-100);
    i = 1;
    sgn = -1.0;
    do {
      v = le_pow(q, (double)(i * i)) * le_cos((double)(i * 2) * c * pi / order) * sgn;
      den += v;
      sgn = -sgn;
      ++i;
    } while (fabs(v) > 1e-100);
    const double ww = num * le_pow(q, 0.25) / (den + 0.5);
    const double w2 = ww * ww;
    const double x = sqrt((1.0 - w2 * k) * (1.0 - w2 / k)) / (1.0 + w2);
    g_srf_coef[n] = (float)((1.0 - x) / (1.0 + x));
  }
}

/* One branch of first-order all-passes: y = s + a x, s = x - a y. */
static float srf_allpass(float* st, int32_t odd, float x) {
  const int32_t n = odd ? 3 : 4;
  for (int32_t i = 0; i < n; ++i) {
    const float a = g_srf_coef[2 * i + odd];
    const float y = fmaf(a, x, st[i]);
    st[i] = fmaf(-a, y, x);
    x = y;
  }
  return x;
}

static void srf_init(le_meld_filter* f) {
  const float rate = f->rate;
  f->s.srf.g_on = mm_tan_warp(135113.625f / (rate + rate));
  f->s.srf.g_bw = mm_tan_warp(128679.641f / rate);
  f->s.srf.last_hz = f->s.srf.last_m1 = f->s.srf.last_m2 = NAN;
}

static void srf_set(le_meld_filter* f, float hz, float m1, float m2) {
  const float rate = f->rate;
  if (hz != f->s.srf.last_hz) {
    f->s.srf.last_hz = hz;
    /* the duty cycle: the cutoff's gain at twice the rate over the on gain,
     * held below 1 */
    const float d = mm_tan_warp(hz * 6.28318548f / (rate + rate)) / f->s.srf.g_on;
    const float top = nextafterf(1.0f, 0.0f);
    f->s.srf.duty = d < 0.0f ? 0.0f : top < d ? top : d;
  }
  if (m1 != f->s.srf.last_m1) {
    f->s.srf.last_m1 = m1;
    float k2;
    lf_resonance(m1, &f->s.srf.k, &k2);
  }
  if (m2 != f->s.srf.last_m2) {
    f->s.srf.last_m2 = m2;
    /* the clock: 160 Hz x 2^(8 (1 - Lofi)), within 160 .. 40960 Hz */
    const float clk = mm_exp2((1.0f - m2) * 8.0f) * 160.0f;
    f->s.srf.dclk = (clk < 160.0f ? 160.0f : fminf(clk, 40960.0f)) / (rate + rate);
  }
}

/* A note start clears the SVF, the clock and the all-passes; the input
 * low-pass keeps its state. */
static void srf_reset(le_meld_filter* f) {
  f->s.srf.s[0] = f->s.srf.s[1] = 0.0f;
  f->s.srf.ph = 0.0f;
  memset(f->s.srf.up_a, 0, sizeof(f->s.srf.up_a));
  memset(f->s.srf.up_b, 0, sizeof(f->s.srf.up_b));
  memset(f->s.srf.dn_a, 0, sizeof(f->s.srf.dn_a));
  memset(f->s.srf.dn_b, 0, sizeof(f->s.srf.dn_b));
  f->s.srf.dn_last = 0.0f;
}

/* The correction around a step at phase 0 for a clock at phase p moving by
 * dt: -(p/dt - 1)^2 after it, ((p - (1 - dt))/dt)^2 before it. */
static float srf_blep(float p, float dt, float edge) {
  float after = p / dt + -1.0f;
  after = 0.0f - after * after;
  if (!(p < dt)) after = 0.0f;
  float before = (p - edge) / dt;
  before = before * before;
  if (!(p > edge)) before = 0.0f;
  return before + after;
}

/* One step at twice the rate: the clock's share of this step as a
 * band-limited pulse, its gain, one SVF step on x. Returns the low-pass. */
static float srf_step(le_meld_filter* f, float x, float ph, float dt) {
  const float edge = 1.0f - dt, duty = f->s.srf.duty;
  float pulse = ph < duty ? 1.0f : -1.0f;
  pulse = fmaf(srf_blep(ph, dt, edge) * 0.5f, 2.0f, pulse);
  float q = ph - duty;
  q = q < 0.0f ? q + 1.0f : q;
  pulse = fmaf(srf_blep(q, dt, edge) * 0.5f, -2.0f, pulse);
  const float G = f->s.srf.g_on * fmaf(pulse, 0.5f, 0.5f) * 0.5f;
  const float gk = f->s.srf.k + G;
  const float h = G / fmaf(G, gk, 1.0f);
  float* s = f->s.srf.s;
  const float d = x - s[1];
  const float v1 = fmaf(-gk, s[0], d) * h;
  const float v2 = fmaf(G, d, s[0]) * h;
  const float lp = s[1] + v2;
  s[0] = fmaf(v1, 2.0f, s[0]);
  s[1] = fmaf(v2, 2.0f, s[1]);
  return lp;
}

static float srf_tick(le_meld_filter* f, float x) {
  /* the input low-pass at 20.48 kHz, damping sqrt 2 */
  float* bw = f->s.srf.bw;
  const float G = f->s.srf.g_bw * 0.5f;
  const float gk = G + 1.41421354f;
  const float h = G / fmaf(G, gk, 1.0f);
  const float d = x - bw[1];
  const float v1 = h * fmaf(-gk, bw[0], d);
  const float v2 = h * fmaf(G, d, bw[0]);
  const float lp = bw[1] + v2;
  bw[0] = fmaf(v1, 2.0f, bw[0]);
  bw[1] = fmaf(v2, 2.0f, bw[1]);
  /* up: the two branches give the two samples at twice the rate */
  const float u0 = srf_allpass(f->s.srf.up_a, 0, lp);
  const float u1 = srf_allpass(f->s.srf.up_b, 1, lp);
  const float dclk = f->s.srf.dclk, dt = fabsf(dclk);
  const float ph0 = f->s.srf.ph;
  float ph1 = ph0 + dclk;
  ph1 = ph1 >= 1.0f ? ph1 + -1.0f : ph1;
  float ph2 = ph1 + dclk;
  ph2 = ph2 >= 1.0f ? ph2 + -1.0f : ph2;
  const float y0 = srf_step(f, u0, ph0, dt);
  const float y1 = srf_step(f, u1, ph1, dt);
  f->s.srf.ph = ph2;
  /* down: the first branch on the first sample, the second on the second,
   * delayed by one */
  const float a = srf_allpass(f->s.srf.dn_a, 0, y0);
  const float b = srf_allpass(f->s.srf.dn_b, 1, y1);
  const float out = (a + f->s.srf.dn_last) * 0.5f;
  f->s.srf.dn_last = b;
  return out;
}

/* ==== Types 9 to 16 ====
 *
 * Each type has its own state, made when the engine is made, and five
 * operations: the frequency, Macro 1 and Macro 2 setters, one sample, a
 * reset and a snap. As in Live 12.2.7's Meld, a type change calls the three
 * setters, then reset, then snap; a note's trigger calls reset; a setter
 * runs only when its value changes. Segno's engine calls set once per
 * control tick, snap at a note's start: set calls a setter only when its
 * value changed, and the first set after a type change runs the whole type
 * change. */

#define MF_TWO_PI 6.28318548f

/* The 60 dB decay of a loop that runs `loops` times a second for `decay`
 * seconds, as a gain per loop: 2^(-log2(1000) / (loops decay)). */
static float lf_decay_gain(float loops, float decay) {
  return mm_exp2m1_near((-6.90775537f / (loops * decay)) * 1.44269502f) + 1.0f;
}

/* ---- 9 EqNotch: a parametric bell in its cut mode ---- */

/* The bell's coefficients from the stored frequency, Q and cut, and the
 * output trim's target, as each setter ends. */
static void notch_coefs(le_meld_filter* f) {
  f->s.notch.g = mm_tan_warp((f->s.notch.hz * MF_TWO_PI) / f->rate);
  const float k = (1.0f / f->s.notch.q) / fminf(f->s.notch.cut, 1.0f);
  f->s.notch.k = k;
  f->s.notch.w_lp = 1.0f;
  f->s.notch.w_bp = f->s.notch.cut * k;
  f->s.notch.w_hp = 1.0f;
  const float s = f->s.notch.trim_scale;
  f->s.notch.trim_to = mm_db_gain(fmaf(1.0f - s, 0.0f, s * f->s.notch.trim_db));
}

static void notch_init(le_meld_filter* f) {
  /* a new filter's values */
  f->s.notch.glide = lf_glide(f->rate);
  f->s.notch.g = mm_tan_warp(6283.18555f / f->rate);
  f->s.notch.k = 10.0f;
  f->s.notch.w_lp = 1.0f;
  f->s.notch.w_bp = 10.0f;
  f->s.notch.w_hp = 1.0f;
  f->s.notch.hz = 1000.0f;
  f->s.notch.q = 0.1f;
  f->s.notch.cut = 1.0f;
  f->s.notch.trim_db = 1.0f;
  f->s.notch.trim_scale = 1.0f;
  f->s.notch.trim = f->s.notch.trim_to = mm_db_gain(1.0f);
}

static void notch_freq(le_meld_filter* f, float hz) {
  f->s.notch.hz = hz;
  notch_coefs(f);
}

/* Cut: 0 to 24 dB down, the trim 0 to 6 dB up. */
static void notch_m1(le_meld_filter* f, float m1) {
  f->s.notch.cut = mm_db_gain(fmaf(1.0f - m1, 0.0f, m1 * -24.0f));
  f->s.notch.trim_db = fmaf(1.0f - m1, 0.0f, m1 * 6.0f);
  notch_coefs(f);
}

/* Q 2 to 24; the trim scaled from 1 down to 0.5. */
static void notch_m2(le_meld_filter* f, float m2) {
  f->s.notch.q = fmaf(mm_pow(fmaxf(m2, 1e-6f), 1.0f), 22.0f, 2.0f);
  f->s.notch.trim_scale = fmaf(-m2, 0.5f, 1.0f);
  notch_coefs(f);
}

static float notch_tick(le_meld_filter* f, float x) {
  const float c = f->s.notch.glide;
  const float trim = fmaf(1.0f - c, f->s.notch.trim, c * f->s.notch.trim_to);
  f->s.notch.trim = trim;
  const float G = f->s.notch.g * 0.5f, k = f->s.notch.k;
  const float Gk = G + k;
  const float h = G / fmaf(G, Gk, 1.0f);
  const float s1 = f->s.notch.s1, s2 = f->s.notch.s2;
  const float d = x - s2;
  const float vb = h * fmaf(-Gk, s1, d);
  const float vl = h * fmaf(G, d, s1);
  const float bp = s1 + vb, lp = s2 + vl;
  f->s.notch.s1 = fmaf(vb, 2.0f, s1);
  f->s.notch.s2 = fmaf(vl, 2.0f, s2);
  const float hp = fmaf(-k, bp, x) - lp;
  return trim * ((lp * f->s.notch.w_lp + bp * f->s.notch.w_bp) + hp * f->s.notch.w_hp);
}

static void notch_reset(le_meld_filter* f) {
  f->s.notch.s1 = f->s.notch.s2 = 0.0f;
  f->s.notch.trim = f->s.notch.trim_to;
}

/* ---- 10 Phaser ---- */

static void phaser_init(le_meld_filter* f) {
  /* a new filter's values */
  f->s.phaser.glide = lf_glide(f->rate);
  f->s.phaser.g = 1000.0f;
  f->s.phaser.k = f->s.phaser.k_to = 0.5f;
}

static void phaser_freq(le_meld_filter* f, float hz) {
  f->s.phaser.g = mm_tan_warp((hz * MF_TWO_PI) / f->rate);
}

/* Feedback. */
static void phaser_m1(le_meld_filter* f, float m1) { f->s.phaser.fb = m1 * 0.980000019f; }

/* Spread: Q from 2 down to 0.5 over the first half, to 0.05 over the
 * second, the stages' damping its inverse. */
static void phaser_m2(le_meld_filter* f, float m2) {
  const float u = m2 + m2;
  const float lo = fmaf(1.0f - u, 2.0f, u * 0.5f);
  const float t = fmaf(m2, 2.0f, -1.0f);
  const float hi = fmaf(1.0f - t, 0.5f, t * 0.0500000007f);
  f->s.phaser.k_to = 1.0f / fmaxf(m2 < 0.5f ? lo : hi, 0.00999999978f);
}

/* Six TPT all-pass stages at one frequency in a zero-delay negative
 * feedback loop, solved in closed form: the chain's output is a^6 u + B
 * with a each stage's direct gain and B what the stages' states add.
 * Output: input of the chain less its output. */
static float phaser_tick(le_meld_filter* f, float x) {
  float* st = f->s.phaser.st;
  const float c = f->s.phaser.glide;
  const float k = fmaf(1.0f - c, f->s.phaser.k, c * f->s.phaser.k_to);
  f->s.phaser.k = k;
  const float G = f->s.phaser.g * 0.5f;
  const float Gk = k + G;
  const float h = G / fmaf(G, Gk, 1.0f);
  const float h2 = h + h;
  const float a = fmaf(-h2, k, 1.0f);
  const float c1 = (k + k) * fmaf(h, Gk, -1.0f); /* each stage's s1 term */
  const float c2 = k * h2;                       /* and its s2 term */
  float B = fmaf(c1, st[10], c2 * st[11]) + 0.0f;
  B = fmaf(a, fmaf(c1, st[8], c2 * st[9]), B);
  float an = a * a;
  B = fmaf(an, fmaf(c1, st[6], c2 * st[7]), B);
  an = a * an;
  B = fmaf(an, fmaf(c1, st[4], c2 * st[5]), B);
  an = a * an;
  B = fmaf(an, fmaf(c1, st[2], c2 * st[3]), B);
  an = a * an;
  B = fmaf(an, fmaf(c1, st[0], c2 * st[1]), B);
  const float a6 = a * an;
  const float fb = f->s.phaser.fb;
  const float u = fmaf(-fb, B, x) / fmaf(fb, a6, 1.0f);
  const float m2k = k * -2.0f;
  float y = u;
  for (int i = 0; i < 6; ++i) {
    const float s1 = st[2 * i], s2 = st[2 * i + 1];
    const float d = y - s2;
    const float vb = fmaf(-Gk, s1, d) * h;
    const float vl = fmaf(G, d, s1) * h;
    const float bp = s1 + vb;
    st[2 * i] = fmaf(vb, 2.0f, s1);
    st[2 * i + 1] = fmaf(vl, 2.0f, s2);
    y = fmaf(m2k, bp, y);
  }
  return u - y;
}

static void phaser_reset(le_meld_filter* f) {
  memset(f->s.phaser.st, 0, sizeof(f->s.phaser.st));
  f->s.phaser.k = f->s.phaser.k_to;
}

/* ---- 11 Redux ---- */

static void redux_init(le_meld_filter* f) {
  /* a new filter's values: a 5 Hz DC blocker, 15-bit levels, the hold
   * off until a frequency is set */
  f->s.redux.levels = 32768.0f;
  f->s.redux.last = 1.0f;
  const float g = mm_tan_warp(31.4159279f / f->rate);
  const float d = g + 2.0f;
  f->s.redux.b0 = fmaf(g, 0.0f, 2.0f) / d;
  f->s.redux.a1 = (g + -2.0f) / d;
}

/* The hold's rate: a new sample at the frequency, never at or past the
 * engine's rate. */
static void redux_freq(le_meld_filter* f, float hz) {
  const float top = f->rate + -1.0f;
  const float fr = top < hz ? top : hz;
  f->s.redux.hold = 1;
  if (f->rate > fr) f->s.redux.inc = fr / f->rate;
  else f->s.redux.hold = 0;
}

/* Crush: 8 bits down to 1. */
static void redux_m1(le_meld_filter* f, float m1) {
  const uint32_t bits = (uint32_t)fmaf(1.0f - m1, 8.0f, m1);
  f->s.redux.levels = (float)(int32_t)(1u << ((bits - 1u) & 31u));
  f->s.redux.off = 0.0f; /* the half-step offset is off in Meld */
}

/* Lofi: the share of the raw held sample. */
static void redux_m2(le_meld_filter* f, float m2) { f->s.redux.lofi = m2; }

static float redux_quant(const le_meld_filter* f, float x) {
  const float L = f->s.redux.levels, off = f->s.redux.off;
  const float v = (x - off) * L;
  const float top = L + -1.0f;
  float q = top < v ? top : v;
  if (v < -L) q = -L;
  return off + roundf(q) / L;
}

/* A phase steps at the hold's rate; each wrap pushes the quantised input
 * into a 5-sample ring, read back by a 4-point cubic one to two held
 * samples behind and crossfaded to the held sample by Lofi; then the DC
 * blocker. */
static float redux_tick(le_meld_filter* f, float x) {
  float y;
  if (!f->s.redux.hold) {
    y = redux_quant(f, x);
  } else {
    const float p = f->s.redux.ph;
    const float np = p + f->s.redux.inc;
    f->s.redux.ph = np >= 1.0f ? np + -1.0f : np;
    if (p <= f->s.redux.last) {
      int32_t i = f->s.redux.w;
      if (i == 0) i = 5;
      f->s.redux.w = i - 1;
      f->s.redux.hist[i - 1] = redux_quant(f, x);
    }
    f->s.redux.last = p;
    const double back = 2.0 - (double)p;
    const uint64_t n = (uint64_t)back;
    const float t = (float)(back - (double)n);
    const float* hs = f->s.redux.hist;
    const uint64_t i = (uint64_t)f->s.redux.w + n;
#define MF_RING(j) hs[(j) >= 5 ? (j) - 5 : (j)]
    const float h0 = MF_RING(i - 1), h1 = MF_RING(i), h2 = MF_RING(i + 1), h3 = MF_RING(i + 2);
#undef MF_RING
    const float c1 = (h2 - h0) * 0.5f;
    const float c3 = fmaf(h3 - h0, 0.5f, (h1 - h2) * 1.5f);
    const float c2 = (c1 + (h0 - h1)) - c3;
    const float cubic = fmaf(t, fmaf(t, fmaf(t, c3, c2), c1), h1);
    const float lofi = f->s.redux.lofi;
    y = fmaf(1.0f - lofi, cubic, h1 * lofi);
  }
  const float out = fmaf(f->s.redux.b0, y - f->s.redux.x1, f->s.redux.y1 * -f->s.redux.a1);
  f->s.redux.x1 = y;
  f->s.redux.y1 = out;
  return out;
}

/* Snap does nothing. */
static void redux_reset(le_meld_filter* f) {
  f->s.redux.last = 1.0f;
  f->s.redux.ph = 0.0f;
  memset(f->s.redux.hist, 0, sizeof(f->s.redux.hist));
  f->s.redux.x1 = f->s.redux.y1 = 0.0f;
}

/* ---- 12 Vowel ---- */

/* Five vowels A E I O U by four formants (Hz), and the levels (dB) of
 * formants 2 to 5 relative to the first. These are the alto voice of the
 * Csound manual's "Formant Values" appendix (its F5 is 4950 Hz for every
 * vowel), the values Live's Meld uses. */
static const float kVowelHz[4][5] = {
    {800, 400, 350, 450, 325},
    {1150, 1600, 1700, 800, 700},
    {2800, 2700, 2700, 2830, 2530},
    {3500, 3300, 3700, 3500, 3500},
};
static const float kVowelDb[4][5] = {
    {-4, -24, -20, -9, -12},
    {-20, -30, -30, -16, -30},
    {-36, -35, -36, -28, -40},
    {-60, -60, -60, -55, -64},
};

static void vowel_init(le_meld_filter* f) {
  /* a new filter's values: band 1 at a fixed -10 dB */
  f->s.vowel.glide = lf_glide(f->rate);
  f->s.vowel.scale = 1.0f;
  f->s.vowel.gain1 = mm_db_gain(-10.0f);
}

/* The bands' frequencies and gains for the morph: p = 4 m2 between vowel
 * pairs (an even and an odd index, a triangle fraction between them). */
static void vowel_morph(le_meld_filter* f) {
  float p = f->s.vowel.morph * 4.0f;
  p = p < 0.0f ? 0.0f : fminf(p, 4.0f);
  const float half = p * 0.5f;
  uint64_t ev = (uint64_t)roundf(half) << 1;
  uint64_t od = ((uint64_t)floorf(half) << 1) | 1u;
  if (ev > 4) ev = 4;
  if (od > 4) od = 4;
  const float a = fabsf(p);
  const float tri = fmaf(floorf(a * 0.5f), -2.0f, a);
  const float fr = tri < 1.0f ? tri : 2.0f - tri;
  const float fe = 1.0f - fr;
  const float sc = f->s.vowel.scale, rate = f->rate;
  for (int i = 0; i < 4; ++i) {
    const float hz = fmaf(fe, kVowelHz[i][ev], kVowelHz[i][od] * fr);
    f->s.vowel.g[i] = mm_tan_warp(((sc * hz) * MF_TWO_PI) / rate);
    const float db = fmaf(fe, kVowelDb[i][ev], fr * kVowelDb[i][od]);
    f->s.vowel.gain_to[i] = mm_db_gain(db + -10.0f);
  }
  f->s.vowel.g[4] = mm_tan_warp(((4950.0f * sc) * MF_TWO_PI) / rate);
}

/* The formants' shift: x4 at 20480 Hz, x1/4 at 20 Hz, 2^(4t - 2) at t =
 * log2(f / 20) / 10. */
static void vowel_freq(le_meld_filter* f, float hz) {
  const float x = hz < 20.0f ? 20.0f : fminf(hz, 20480.0f);
  const float t = (mm_log2(x) - mm_log2(20.0f)) * 0.1f;
  f->s.vowel.scale = mm_exp2(fmaf(1.0f - t, -2.0f, t + t));
  f->s.vowel.dirty = 1;
}

/* Q 5 to 20. */
static void vowel_m1(le_meld_filter* f, float m1) {
  f->s.vowel.k = 1.0f / fmaf(1.0f - m1, 5.0f, m1 * 20.0f);
}

static void vowel_m2(le_meld_filter* f, float m2) {
  f->s.vowel.morph = m2;
  f->s.vowel.dirty = 1;
}

static void vowel_clean(le_meld_filter* f) {
  if (f->s.vowel.dirty) {
    vowel_morph(f);
    f->s.vowel.dirty = 0;
  }
}

/* Five TPT band-passes in parallel, bands 2 to 5 gliding to their gains,
 * the sum times 1.7. */
static float vowel_tick(le_meld_filter* f, float x) {
  vowel_clean(f);
  const float c = f->s.vowel.glide, k = f->s.vowel.k;
  float gain[4];
  for (int i = 0; i < 4; ++i) {
    gain[i] = fmaf(1.0f - c, f->s.vowel.gain[i], c * f->s.vowel.gain_to[i]);
    f->s.vowel.gain[i] = gain[i];
  }
  float bp[5];
  for (int b = 0; b < 5; ++b) {
    float* st = &f->s.vowel.st[2 * b];
    const float G = f->s.vowel.g[b] * 0.5f;
    const float Gk = G + k;
    const float h = G / fmaf(G, Gk, 1.0f);
    const float s1 = st[0], s2 = st[1];
    const float d = x - s2;
    const float vb = h * fmaf(-Gk, s1, d);
    const float vl = h * fmaf(G, d, s1);
    bp[b] = s1 + vb;
    st[0] = fmaf(vb, 2.0f, s1);
    st[1] = fmaf(vl, 2.0f, s2);
  }
  float y = gain[0] * bp[1];
  y = fmaf(f->s.vowel.gain1, bp[0], y);
  y = fmaf(gain[1], bp[2], y);
  y = fmaf(gain[2], bp[3], y);
  y = fmaf(gain[3], bp[4], y);
  return y * 1.70000005f;
}

static void vowel_snap(le_meld_filter* f) {
  vowel_clean(f);
  for (int i = 0; i < 4; ++i) f->s.vowel.gain[i] = f->s.vowel.gain_to[i];
}

static void vowel_reset(le_meld_filter* f) {
  memset(f->s.vowel.st, 0, sizeof(f->s.vowel.st));
  vowel_snap(f);
}

/* ---- 13 Comb and 14 CombInverted ---- */

/* Pushes one sample into the delay line, which runs backwards (a sample's
 * write, and the reset's zeros). */
static void comb_push(le_meld_filter* f, float v) {
  int32_t i = f->s.comb.w;
  if (i == 0) i = f->s.comb.len;
  f->s.comb.w = i - 1;
  f->s.comb.buf[i - 1] = v;
}

/* The damping filter's coefficients: below 0.5 a crossfade to a low-pass
 * at 500 to 4000 Hz, above it a low-shelf cut at 100 to 1000 Hz. At 0.5
 * exactly the filter passes the loop and keeps its cutoff. */
static void comb_m2(le_meld_filter* f, float m2) {
  if (m2 < 0.5f) {
    const float u = m2 + m2;
    const float e = mm_pow(fmaxf(fmaf(1.0f - u, 0.0f, u), 1e-6f), 3.29999995f);
    f->s.comb.lp_g = mm_tan_warp((fmaf(e, 3500.0f, 500.0f) * MF_TWO_PI) / f->rate);
    const float v = m2 + m2;
    f->s.comb.lp_b = fmaf(1.0f - v, 0.5f, v * 0.0f);
    f->s.comb.lp_a = fmaf(1.0f - v, 0.5f, v);
  } else if (m2 > 0.5f) {
    const float u = (m2 + -0.5f) + (m2 + -0.5f);
    const float e = mm_pow(fmaxf(fmaf(1.0f - u, 0.0f, u), 1e-6f), 3.29999995f);
    f->s.comb.lp_g = mm_tan_warp((fmaf(e, 900.0f, 100.0f) * MF_TWO_PI) / f->rate);
    f->s.comb.lp_a = 1.0f;
    f->s.comb.lp_b = fmaf(1.0f - u, 0.0f, u * -0.300000012f);
  } else {
    f->s.comb.lp_b = 0.0f;
    f->s.comb.lp_a = 1.0f;
  }
}

static void comb_init(le_meld_filter* f, int inverted) {
  /* the delay line: rate / 20 + 4 samples, readable once as many have
   * been written since the reset as the delay is long */
  const float rate = f->rate;
  const float most = rate * 0.0500000007f;
  int32_t len = (int32_t)(uint32_t)most + 4;
  f->s.comb.delay_max = most;
  f->s.comb.count_max = (int32_t)ceilf(most);
  if (len > LE_MELD_COMB_LEN) { /* past 96 kHz: Segno's line is shorter */
    len = LE_MELD_COMB_LEN;
    f->s.comb.delay_max = (float)(len - 4);
    f->s.comb.count_max = len - 4;
  }
  f->s.comb.len = len;
  f->s.comb.w = 0;
  for (int i = 0; i < 4; ++i) comb_push(f, 0.0f);
  f->s.comb.count = 4;
  f->s.comb.delay = 1.0f;
  f->s.comb.loops = 1.0f;
  f->s.comb.decay = 1.0f;
  f->s.comb.lp = 0.0f;
  f->s.comb.lp_g = mm_tan_warp(3141.59277f / rate);
  f->s.comb.lp_a = 1.0f;
  f->s.comb.lp_b = 0.0f;
  f->s.comb.c = inverted ? 0.5f : 1.0f;
  f->s.comb.pol = inverted ? -1.0f : 1.0f;
  f->s.comb.fb = f->s.comb.pol * lf_decay_gain(1.0f, 1.0f);
}

/* The loop is c rate / f samples (c 1, or 0.5 for the inverted comb, whose
 * negative loop rings at odd multiples of f); the feedback decays it 60 dB
 * in the decay time. */
static void comb_freq(le_meld_filter* f, float hz) {
  const float len = (f->s.comb.c * f->rate) / hz;
  f->s.comb.delay = len + -1.0f;
  f->s.comb.loops = f->rate / len;
  f->s.comb.fb = f->s.comb.pol * lf_decay_gain(f->s.comb.loops, f->s.comb.decay);
}

/* Feedback as the decay time, 1 ms to 15 s. */
static void comb_m1(le_meld_filter* f, float m1) {
  f->s.comb.decay = fmaf(mm_pow(fmaxf(m1, 1e-6f), 4.0f), 14.9989996f, 0.00100000005f);
  f->s.comb.fb = f->s.comb.pol * lf_decay_gain(f->s.comb.decay, f->s.comb.loops);
}

/* The delayed sample by a 4-point cubic, the damping filter on it in the
 * loop, half of input plus (or less) the delayed sample out. */
static float comb_tick(le_meld_filter* f, float x) {
  float d = 0.0f;
  const float dl = f->s.comb.delay;
  if (dl < (float)f->s.comb.count) {
    float D = f->s.comb.delay_max < dl ? f->s.comb.delay_max : dl;
    if (dl < 1.0f) D = 1.0f;
    const uint64_t n = (uint64_t)D;
    const float t = (float)((double)D - (double)n);
    const uint64_t L = (uint64_t)f->s.comb.len, i = (uint64_t)f->s.comb.w + n;
    const float* b = f->s.comb.buf;
#define MF_LINE(j) b[(j) >= L ? (j) - L : (j)]
    const float h0 = MF_LINE(i - 1), h1 = MF_LINE(i), h2 = MF_LINE(i + 1), h3 = MF_LINE(i + 2);
#undef MF_LINE
    const float c1 = (h2 - h0) * 0.5f;
    const float c3 = fmaf(h3 - h0, 0.5f, (h1 - h2) * 1.5f);
    const float c2 = (c1 + (h0 - h1)) - c3;
    d = fmaf(t, fmaf(t, fmaf(t, c3, c2), c1), h1);
  }
  const float g = f->s.comb.lp_g, s = f->s.comb.lp;
  const float v = (g / (g + 2.0f)) * (d - s);
  const float lp = s + v;
  f->s.comb.lp = fmaf(v, 2.0f, s);
  const float damped = fmaf(f->s.comb.lp_b, lp, d * f->s.comb.lp_a);
  comb_push(f, fmaf(f->s.comb.fb, damped, x));
  const int32_t c = f->s.comb.count + 1;
  f->s.comb.count = f->s.comb.count_max < c ? f->s.comb.count_max : c;
  return fmaf(f->s.comb.pol, d, x) * 0.5f;
}

/* Four zeros into the line, the line unreadable until refilled, the
 * damping state cleared; snap does nothing. */
static void comb_reset(le_meld_filter* f) {
  for (int i = 0; i < 4; ++i) comb_push(f, 0.0f);
  f->s.comb.count = 4;
  f->s.comb.lp = 0.0f;
}

/* ---- 15 Plate and 16 Membrane: a 32-mode bank ---- */

/* The membrane's mode ratios: the zeros of the Bessel functions J_0 to J_8
 * in order, the lowest 32, over the first zero of J_0 (Live's Meld uses
 * them as doubles; these round to the same floats). J_m
 * by the midpoint rule on Bessel's integral, the zeros by bisection.
 * Computed once. */
static float g_membrane_ratio[LE_MELD_MODES];

static double lf_bessel_j(int m, double x) {
  enum { N = 96 };
  double s = 0.0;
  for (int i = 0; i < N; ++i) {
    const double t = 3.14159265358979323846 * ((double)i + 0.5) / N;
    s += le_cos((double)m * t - x * le_sin(t));
  }
  return s / N;
}

static void membrane_ratios(void) {
  double z[96];
  int n = 0;
  for (int m = 0; m <= 8; ++m) {
    double x = 0.5 + (double)m, prev = lf_bessel_j(m, x);
    while (x < 20.0 && n < 96) {
      const double y = lf_bessel_j(m, x + 0.05);
      if ((prev < 0.0) != (y < 0.0)) {
        double lo = x, hi = x + 0.05;
        for (int it = 0; it < 80; ++it) {
          const double mid = 0.5 * (lo + hi);
          if ((lf_bessel_j(m, lo) < 0.0) != (lf_bessel_j(m, mid) < 0.0)) hi = mid;
          else lo = mid;
        }
        z[n++] = 0.5 * (lo + hi);
      }
      x += 0.05;
      prev = y;
    }
  }
  for (int i = 1; i < n; ++i) {
    const double v = z[i];
    int j = i - 1;
    while (j >= 0 && z[j] > v) {
      z[j + 1] = z[j];
      --j;
    }
    z[j + 1] = v;
  }
  for (int i = 0; i < LE_MELD_MODES; ++i) g_membrane_ratio[i] = (float)(z[i] / z[0]);
}

/* The plate's mode n on a 6-wide grid of a plate of aspect a: i =
 * floor(n / 6) + 1, j = n - 6 (i - 1), sqrt(j^2 + (i / a)^2) / sqrt(1 +
 * 1 / a^2). */
static float plate_ratio(int n, float a) {
  const float nf = (float)n;
  const float i = floorf(nf / 6.0f) + 1.0f;
  const float j = floorf(fmaf(-(i + -1.0f), 6.0f, nf));
  const float inv = 1.0f / a;
  const float den = sqrtf(inv * inv + 1.0f);
  const float ia = i * inv;
  return sqrtf(j * j + ia * ia) / den;
}

static void modal_init(le_meld_filter* f) {
  /* a new filter's values: decay 0.45 s, damping 0.7, the control update
   * every 32 samples, due at the first */
  f->s.modal.hz = 1.0f;
  f->s.modal.prm = 1.0f;
  f->s.modal.decay = 0.45f;
  f->s.modal.damp = 0.7f;
  f->s.modal.countdown = 1;
  f->s.modal.coef_dirty = 1;
}

static void modal_freq(le_meld_filter* f, float hz) {
  f->s.modal.hz = hz;
  f->s.modal.freq_dirty = 1;
}

/* Decay 0.045 to 9 s, 0.45 (0.1 + 19.9 m1^3). */
static void modal_m1(le_meld_filter* f, float m1) {
  f->s.modal.decay = fmaf(mm_pow(fmaxf(m1, 1e-6f), 3.0f), 19.8999996f, 0.100000001f) * 0.449999988f;
  f->s.modal.coef_dirty = 1;
}

/* The membrane's Damp, or the plate's Ratio. */
static void modal_m2(le_meld_filter* f, float m2) {
  f->s.modal.prm = m2;
  if (f->type == LE_MELD_FILTER_MEMBRANE) {
    f->s.modal.damp = m2;
    f->s.modal.coef_dirty = 1;
  }
  f->s.modal.freq_dirty = 1;
}

/* The control update: the modes' frequencies (f times the ratios) when the
 * frequency or ratio changed, then each mode's coefficients: muted at or
 * past 0 Hz and half the rate, G half the tangent warp of its frequency, k
 * = 1 / (T ((1 - d) f + 100 d)). */
static void modal_control(le_meld_filter* f) {
  const float rate = f->rate;
  if (f->s.modal.freq_dirty) {
    const int plate = f->type == LE_MELD_FILTER_PLATE;
    const float r = f->s.modal.prm;
    const float a = (1.0f - r) + r * 0.100000001f;
    for (int n = 0; n < LE_MELD_MODES; ++n) {
      const float hz = f->s.modal.hz;
      f->s.modal.freq[n] = hz * (plate ? plate_ratio(n, a) : g_membrane_ratio[n]);
    }
    f->s.modal.coef_dirty = 1;
    f->s.modal.freq_dirty = 0;
  }
  if (f->s.modal.coef_dirty) {
    const float nyq = rate * 0.5f, T = f->s.modal.decay, d = f->s.modal.damp;
    const float d1 = 1.0f - d, d100 = d * 100.0f;
    for (int n = 0; n < LE_MELD_MODES; ++n) {
      const float F = f->s.modal.freq[n];
      const int on = F > 0.0f && nyq > F;
      const float Fv = on ? F : 1.0f;
      f->s.modal.amp[n] = on ? 0.0125f : 0.0f;
      const float k = 1.0f / (T * (d100 + d1 * Fv));
      const float G = mm_tan_warp((Fv * MF_TWO_PI) / rate) * 0.5f;
      const float Gk = G + k;
      f->s.modal.g[n] = G;
      f->s.modal.gk[n] = Gk;
      f->s.modal.h[n] = G / (G * Gk + 1.0f);
    }
    f->s.modal.coef_dirty = 0;
  }
}

/* 32 TPT band-passes in parallel, summed in four lanes of eight, the
 * order Live's Meld sums them in (it sets the rounding). */
static float modal_tick(le_meld_filter* f, float x) {
  if (--f->s.modal.countdown == 0) {
    modal_control(f);
    f->s.modal.countdown = 32;
  }
  le_f4 acc = le_f4_set1(0.0f);
  for (int n = 0; n < LE_MELD_MODES; n += 4) {
    const le_f4 G = le_f4_load(&f->s.modal.g[n]);
    const le_f4 Gk = le_f4_load(&f->s.modal.gk[n]);
    const le_f4 h = le_f4_load(&f->s.modal.h[n]);
    const le_f4 s1 = le_f4_load(&f->s.modal.s1[n]), s2 = le_f4_load(&f->s.modal.s2[n]);
    const le_f4 d = x - s2;
    const le_f4 vb = h * (d - Gk * s1);
    const le_f4 vl = h * (s1 + G * d);
    le_f4_store(&f->s.modal.s1[n], s1 + (vb + vb));
    le_f4_store(&f->s.modal.s2[n], s2 + (vl + vl));
    acc = acc + le_f4_load(&f->s.modal.amp[n]) * (s1 + vb);
  }
  return (acc[0] + acc[1]) + (acc[2] + acc[3]);
}

/* The modes' states cleared, the coefficients and the control update due
 * at the next sample; snap does nothing. */
static void modal_reset(le_meld_filter* f) {
  memset(f->s.modal.s1, 0, sizeof(f->s.modal.s1));
  memset(f->s.modal.s2, 0, sizeof(f->s.modal.s2));
  f->s.modal.coef_dirty = 1;
  f->s.modal.countdown = 1;
}

/* ---- dispatch for types 9 to 16 ---- */

static int lb_owns(int32_t type) { return type >= LE_MELD_FILTER_EQ_NOTCH; }

/* A fresh filter of the type, as a new engine has it. */
static void lb_init(le_meld_filter* f) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: notch_init(f); break;
    case LE_MELD_FILTER_PHASER: phaser_init(f); break;
    case LE_MELD_FILTER_REDUX: redux_init(f); break;
    case LE_MELD_FILTER_VOWEL: vowel_init(f); break;
    case LE_MELD_FILTER_COMB: comb_init(f, 0); break;
    case LE_MELD_FILTER_COMB_INVERTED: comb_init(f, 1); break;
    default: modal_init(f); break;
  }
}

static void lb_freq(le_meld_filter* f, float hz) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: notch_freq(f, hz); break;
    case LE_MELD_FILTER_PHASER: phaser_freq(f, hz); break;
    case LE_MELD_FILTER_REDUX: redux_freq(f, hz); break;
    case LE_MELD_FILTER_VOWEL: vowel_freq(f, hz); break;
    case LE_MELD_FILTER_COMB:
    case LE_MELD_FILTER_COMB_INVERTED: comb_freq(f, hz); break;
    default: modal_freq(f, hz); break;
  }
}

static void lb_m1(le_meld_filter* f, float m1) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: notch_m1(f, m1); break;
    case LE_MELD_FILTER_PHASER: phaser_m1(f, m1); break;
    case LE_MELD_FILTER_REDUX: redux_m1(f, m1); break;
    case LE_MELD_FILTER_VOWEL: vowel_m1(f, m1); break;
    case LE_MELD_FILTER_COMB:
    case LE_MELD_FILTER_COMB_INVERTED: comb_m1(f, m1); break;
    default: modal_m1(f, m1); break;
  }
}

static void lb_m2(le_meld_filter* f, float m2) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: notch_m2(f, m2); break;
    case LE_MELD_FILTER_PHASER: phaser_m2(f, m2); break;
    case LE_MELD_FILTER_REDUX: redux_m2(f, m2); break;
    case LE_MELD_FILTER_VOWEL: vowel_m2(f, m2); break;
    case LE_MELD_FILTER_COMB:
    case LE_MELD_FILTER_COMB_INVERTED: comb_m2(f, m2); break;
    default: modal_m2(f, m2); break;
  }
}

/* The reset: a note's start. */
static void lb_reset(le_meld_filter* f) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: notch_reset(f); break;
    case LE_MELD_FILTER_PHASER: phaser_reset(f); break;
    case LE_MELD_FILTER_REDUX: redux_reset(f); break;
    case LE_MELD_FILTER_VOWEL: vowel_reset(f); break;
    case LE_MELD_FILTER_COMB:
    case LE_MELD_FILTER_COMB_INVERTED: comb_reset(f); break;
    default: modal_reset(f); break;
  }
}

/* The snap, the end of a type change. */
static void lb_snap(le_meld_filter* f) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: f->s.notch.trim = f->s.notch.trim_to; break;
    case LE_MELD_FILTER_PHASER: f->s.phaser.k = f->s.phaser.k_to; break;
    case LE_MELD_FILTER_VOWEL: vowel_snap(f); break;
    default: break;
  }
}

static void lb_set(le_meld_filter* f, float hz, float m1, float m2) {
  if (f->fresh_type) {
    lb_freq(f, hz);
    lb_m1(f, m1);
    lb_m2(f, m2);
    lb_reset(f);
    lb_snap(f);
    f->fresh_type = 0;
  } else {
    if (hz != f->hz) lb_freq(f, hz);
    if (m1 != f->m1) lb_m1(f, m1);
    if (m2 != f->m2) lb_m2(f, m2);
  }
  f->hz = hz;
  f->m1 = m1;
  f->m2 = m2;
}

static float lb_tick(le_meld_filter* f, float x) {
  switch (f->type) {
    case LE_MELD_FILTER_EQ_NOTCH: return notch_tick(f, x);
    case LE_MELD_FILTER_PHASER: return phaser_tick(f, x);
    case LE_MELD_FILTER_REDUX: return redux_tick(f, x);
    case LE_MELD_FILTER_VOWEL: return vowel_tick(f, x);
    case LE_MELD_FILTER_COMB:
    case LE_MELD_FILTER_COMB_INVERTED: return comb_tick(f, x);
    default: return modal_tick(f, x);
  }
}


/* ---- the circuit filters' parts: shapers, OTAs and clamps ---- */

/* The op-amp input stage, odd in x: the shaper on |x| with x's sign. */
static double ms_opamp(const mf_shaper* s, double x) {
  const double ax = fabs(x);
  const double sg = copysign(1.0, x);
  const double over = fmax(ax - s->hi, 0.0);
  const double xc = fmin(ax, s->hi);
  const double u = xc * s->scale;
  const int32_t i = (int32_t)(float)fmin(fmax(u, 0.0), s->maxidx);
  const float t = (float)(u - (double)(float)i);
  const float* c = s->seg[i];
  const float p = (c[0] + t * c[1]) + (t * t) * (c[2] + c[3] * t);
  return (s->off + s->slope_hi * (over * sg)) + (xc * sg) * (double)p;
}

/* A shaper's value at x; *sec takes the segment's value, the ratio of the
 * curve to x within the range (the circuit's secant). */
static double ms_shape(const mf_shaper* s, double x, double* sec) {
  const double xc = fmin(fmax(x, s->lo), s->hi);
  const double u = (xc - s->lo) * s->scale;
  const int32_t i = (int32_t)(float)fmin(u, s->maxidx);
  const float t = (float)(u - (double)(float)i);
  const float* c = s->seg[i];
  const float p = (c[0] + t * c[1]) + (t * t) * (c[2] + c[3] * t);
  *sec = (double)p;
  return (s->off + (fmin(x - s->lo, 0.0) * s->slope_lo + fmax(x - s->hi, 0.0) * s->slope_hi)) +
         xc * (double)p;
}

/* An OTA's secant gain on its normalised input z within [-2, 2]:
 * 1 - z^2/4 + |z|^3/16. */
static double ms_ota(double z) {
  z = fmin(fmax(z, -2.0), 2.0);
  return fma((z * fabs(z)) * 0.0625, z, fma(z * z, -0.25, 1.0));
}

static double ms_clamp(double v, double lo, double hi) {
  v = v > lo ? v : lo;
  return v < hi ? v : hi;
}

/* ---- types 2 and 3: Lowpass and Highpass, an MS-20 style circuit ----
 * Macro 2 is the drive. One MS-20 section in double
 * precision: an op-amp input stage, a coupling capacitor, two OTA
 * integrators with buffers, a coupling capacitor on the output, which feeds
 * back through a diode to the first capacitor's lower plate. Each sample
 * linearises the OTAs, buffers and diode at the last estimate and solves
 * the loop in closed form, twice. */

#define MS_GI 2.69154 /* the signal into the circuit, volts per unit */
#define MS_X_LIM 5.1  /* the feedback node's clamp */

/* The circuit's constants at this rate: the capacitors' trapezoidal
 * conductances 2 C rate (10 uF couplings, 2.2 nF integrators), the
 * couplings' high-pass gains with 10 kOhm, the OTAs' input scale q/(kT) x
 * 0.0107632 at 26.85 C, the clamps' buffer values. */
static void ms2_consts(le_meld_filter* f) {
  const double rate = (double)f->rate;
  f->s.ms2.inv_rate = 1.0 / rate;
  f->s.ms2.lim = fmin(fma(f->s.ms2.inv_rate, 10000.0, 0.25), 0.5);
  const double lim = f->s.ms2.lim;
  f->s.ms2.lim3 = 1.0 / (lim * (lim * lim));
  f->s.ms2.c_in = rate * (1e-05 * 2.0);
  f->s.ms2.c1 = rate * (2.2e-09 * 2.0);
  f->s.ms2.c2 = rate * (2.2e-09 * 2.0);
  f->s.ms2.c3 = rate * (1e-05 * 2.0);
  const double r_in = 1.0 / 10000.0, r_out = 1.0 / 10000.0;
  f->s.ms2.kap = (1.60218e-19 * 0.0107632) / (((26.85 + 273.15) * 1.38e-23) * 1.0);
  /* the integrators' gain calibration: 1.02038 in the low-pass, 1.00923 in
   * the high-pass */
  f->s.ms2.g_scale = (f->type == LE_MELD_FILTER_HIGHPASS ? 1.00923 : 1.02038) / f->s.ms2.kap;
  f->s.ms2.g_out = 1.0 / (f->s.ms2.c3 + r_out);
  f->s.ms2.k_out = f->s.ms2.c3 * -f->s.ms2.g_out;
  f->s.ms2.g_in = 1.0 / (f->s.ms2.c_in + r_in);
  f->s.ms2.k_in = f->s.ms2.c_in * -f->s.ms2.g_in;
  double sec;
  f->s.ms2.b_hi = ms_shape(&mf_ms2_buffer, MS_X_LIM * 4.0, &sec);
  f->s.ms2.b_lo = ms_shape(&mf_ms2_buffer, MS_X_LIM * -4.0, &sec);
}

/* The per-sample coefficients: q = 4r/(3r + 1) + 4 max(r - 1, 0)^2 (r at
 * most 2), limited towards the top of the range; the integrators' gain from
 * the rational tangent of pi max(f, 1) / rate within +-1.54. */
static void ms2_coefs(le_meld_filter* f) {
  const double hz = (double)f->s.ms2.hz;
  double r = (double)f->s.ms2.r;
  r = 2.0 > r ? r : 2.0;
  const double e = fmax(r + -1.0, 0.0);
  double q = fma(e * 4.0, e, r * 4.0 / fma(r, 3.0, 1.0));
  const double lim = f->s.ms2.lim;
  double fr = f->s.ms2.inv_rate * hz;
  fr = lim < fr ? lim : fr;
  const double d = fr - lim;
  const double top = fma(d * (f->s.ms2.lim3 * (1.0 - fmax(q, 1.0))), d * d, 1.0);
  q = q < top ? q : top;
  double w = f->s.ms2.inv_rate * (fmax(hz, 1.0) * 3.14159);
  w = fmin(fmax(w, -1.54), 1.54);
  const double w2 = w * w;
  const double t = w * fma(w2, -0.075021, 1.00111) / fma(w2, -0.405097, 1.0);
  f->s.ms2.g = f->s.ms2.g_scale * (f->s.ms2.c1 * t);
  f->s.ms2.kfb = 0.91351 * q;
  f->s.ms2.gk = f->s.ms2.kap * f->s.ms2.g;
}

/* A note start's settling: the nodes cleared, then the DC operating point
 * for silence by 8 rounds of the linearised circuit, the capacitors set to
 * it. */
static void lp_settle(le_meld_filter* f) {
  const double kap = f->s.ms2.kap, g = f->s.ms2.g, gk = f->s.ms2.gk;
  const double u = ms_opamp(&mf_opamp_5v, MS_GI * 0.0);
  double pd;
  const double x = ms_clamp(ms_shape(&mf_ms2_diode, 0.009, &pd), -MS_X_LIM, MS_X_LIM);
  const double ylo = MS_X_LIM * -4.0, yhi = MS_X_LIM * 4.0;
  double y1 = 0.0, b1 = 0.0, y2 = 0.0, b2 = 0.0;
  for (int i = 0; i < 8; ++i) {
    const double z1 = fmin(fmax(fma(-kap, b1, 0.015), -2.0), 2.0);
    const double db = b1 - b2;
    const double z2 = fmin(fmax(fma(db, kap, 0.01), -2.0), 2.0);
    const double l1 = ms_ota(z1), l2 = ms_ota(z2);
    double p1, p2;
    const double bb1 = ms_shape(&mf_ms2_buffer, y1, &p1);
    const double bb2 = ms_shape(&mf_ms2_buffer, y2, &p2);
    const double i1 = fma(-y1, p1, bb1), i2 = fma(-y2, p2, bb2);
    const double gl1 = l1 * gk, gl2 = l2 * gk;
    const double e1 = fma(gl1, b1, z1 * l1 * g) / gl1;
    const double e2 = fma(-gl2, db, z2 * l2 * g) / gl2;
    y1 = ms_clamp((e1 - i1) / p1, ylo, yhi);
    const double b1r = fma(y1, p1, i1);
    y2 = ms_clamp((e2 + b1r - i2) / p2, ylo, yhi);
    b1 = ms_clamp(b1r, f->s.ms2.b_lo, f->s.ms2.b_hi);
    b2 = ms_clamp(fma(y2, p2, i2), f->s.ms2.b_lo, f->s.ms2.b_hi);
  }
  f->s.ms2.vin = f->s.ms2.w = 0.0;
  f->s.ms2.y1 = y1;
  f->s.ms2.b1 = b1;
  f->s.ms2.y2 = y2;
  f->s.ms2.b2 = b2;
  f->s.ms2.s[0] = u * f->s.ms2.c_in;
  f->s.ms2.s[1] = (y1 - x) * f->s.ms2.c1;
  f->s.ms2.s[2] = f->s.ms2.c2 * y2;
  f->s.ms2.s[3] = f->s.ms2.c3 * b2;
}

/* The high-pass section: the same parts with the two 2.2 nF capacitors in
 * series in the signal path, the first OTA from the first node to the
 * feedback node, the second from the second node to ground. Its outer
 * stage is the Lowpass's. The input scale is 2.37138, and the output
 * coupling is the only one. */
#define MS_GI_HP 2.37138

static void hp_settle(le_meld_filter* f) {
  const double kap = f->s.ms2.kap, g = f->s.ms2.g, gk = f->s.ms2.gk;
  const double u = ms_opamp(&mf_opamp_5v, MS_GI_HP * 0.0);
  const double ylo = MS_X_LIM * -4.0, yhi = MS_X_LIM * 4.0;
  double pd;
  const double dd = ms_shape(&mf_ms2_diode, 0.009, &pd);
  double v1 = 0.0, b1 = 0.0, v2 = 0.0, b2 = 0.0, x = 0.0;
  for (int i = 0; i < 8; ++i) {
    const double dx = x - b1;
    const double z1 = fmin(fmax(fma(dx, kap, 0.015), -2.0), 2.0);
    const double z2 = fmin(fmax(fma(-kap, b2, 0.01), -2.0), 2.0);
    const double l1 = ms_ota(z1), l2 = ms_ota(z2);
    double p1, p2;
    const double bb1 = ms_shape(&mf_ms2_buffer, v1, &p1);
    const double bb2 = ms_shape(&mf_ms2_buffer, v2, &p2);
    const double i1 = fma(-v1, p1, bb1), i2 = fma(-v2, p2, bb2);
    const double gl1 = l1 * gk, gl2 = l2 * gk;
    const double e1 = fma(-gl1, dx, z1 * l1 * g) / gl1;
    const double e2 = fma(gl2, b2, z2 * l2 * g) / gl2;
    const double v2r = (e2 - i2) / p2;
    x = ms_clamp(dd, -MS_X_LIM, MS_X_LIM);
    v1 = ms_clamp((e1 + x - i1) / p1, ylo, yhi);
    v2 = ms_clamp(v2r, ylo, yhi);
    b1 = ms_clamp(fma(v1, p1, i1), f->s.ms2.b_lo, f->s.ms2.b_hi);
    b2 = ms_clamp(fma(v2, p2, i2), f->s.ms2.b_lo, f->s.ms2.b_hi);
  }
  f->s.ms2.y1 = v1;
  f->s.ms2.b1 = b1;
  f->s.ms2.y2 = v2;
  f->s.ms2.b2 = b2;
  f->s.ms2.x = x;
  f->s.ms2.w = 0.0;
  f->s.ms2.s[0] = (v1 - u) * f->s.ms2.c1;
  f->s.ms2.s[1] = (v2 - b1) * f->s.ms2.c2;
  f->s.ms2.s[2] = b2 * f->s.ms2.c3;
}

static double hp_section(le_meld_filter* f, double xin) {
  double* s = f->s.ms2.s;
  const double kap = f->s.ms2.kap, g = f->s.ms2.g, gk = f->s.ms2.gk, kfb = f->s.ms2.kfb;
  const double c1 = f->s.ms2.c1, c2 = f->s.ms2.c2, k_out = f->s.ms2.k_out;
  const double ylo = MS_X_LIM * -4.0, yhi = MS_X_LIM * 4.0;
  const double blo = f->s.ms2.b_lo, bhi = f->s.ms2.b_hi;
  const double u = ms_opamp(&mf_opamp_5v, MS_GI_HP * xin);
  const double fo = s[2] * -f->s.ms2.g_out;
  double v1 = f->s.ms2.y1, b1 = f->s.ms2.b1, v2 = f->s.ms2.y2, b2 = f->s.ms2.b2;
  double w = f->s.ms2.w, x = f->s.ms2.x;
  for (int pass = 0; pass < 2; ++pass) {
    const double dx = x - b1;
    const double z1 = fmin(fmax(fma(dx, kap, 0.015), -2.0), 2.0);
    const double z2 = fmin(fmax(fma(-kap, b2, 0.01), -2.0), 2.0);
    const double l1 = ms_ota(z1), l2 = ms_ota(z2);
    double p1, p2, pd;
    const double bb1 = ms_shape(&mf_ms2_buffer, v1, &p1);
    const double bb2 = ms_shape(&mf_ms2_buffer, v2, &p2);
    const double dd = ms_shape(&mf_ms2_diode, fma(kfb, w, 0.009), &pd);
    const double i1 = fma(-v1, p1, bb1), i2 = fma(-v2, p2, bb2);
    /* v1 = a0 + a1 u + e x, v2 = c0 + c1 v1, x from the diode */
    const double gl1 = l1 * gk, gl2 = l2 * gk;
    const double t1 = fma(-gl1, dx, z1 * l1 * g);
    const double t2 = fma(gl2, b2, z2 * l2 * g);
    const double kd = kfb * pd;
    const double dc = fma(kd, fo, fma(-kd, w, dd));
    const double kdo = k_out * kd, kdp = kdo * p2;
    const double r2 = 1.0 / fma(gl2, p2, c2);
    const double cc0 = r2 * fma(-gl2, i2, fma(i1, c2, t2) + s[1]);
    const double cc1 = c2 * (r2 * p1);
    const double cb = cc1 * kdp;
    const double r1 = 1.0 / fma(gl1, p1, c1);
    const double a0 = r1 * fma(-gl1, i1, t1 + s[0]);
    const double a1 = c1 * -r1;
    double num = fma(fma(a1, u, -a0), cb, dc);
    num = fma(-i2, kdo, num);
    num = fma(-kdp, cc0, num);
    const double e = gl1 * r1;
    x = ms_clamp(num / fma(e, cb, 1.0), -MS_X_LIM, MS_X_LIM);
    v1 = ms_clamp(fma(e, x, fma(-a1, u, a0)), ylo, yhi);
    v2 = ms_clamp(fma(cc1, v1, cc0), ylo, yhi);
    b1 = ms_clamp(fma(v1, p1, i1), blo, bhi);
    b2 = ms_clamp(fma(v2, p2, i2), blo, bhi);
    w = fma(-k_out, b2, fo);
  }
  f->s.ms2.y1 = v1;
  f->s.ms2.b1 = b1;
  f->s.ms2.y2 = v2;
  f->s.ms2.b2 = b2;
  f->s.ms2.w = w;
  f->s.ms2.x = x;
  s[0] = fma(2.0, fma(v1 - u, c1, -s[0]), s[0]);
  s[1] = fma(2.0, fma(v2 - b1, c2, -s[1]), s[1]);
  s[2] = fma(2.0, fma(b2 - w, f->s.ms2.c3, -s[2]), s[2]);
  return w * (1.0 / MS_GI_HP);
}

/* One sample of the low-pass section. */
static double lp_section(le_meld_filter* f, double xin) {
  double* s = f->s.ms2.s;
  const double kap = f->s.ms2.kap, g = f->s.ms2.g, gk = f->s.ms2.gk, kfb = f->s.ms2.kfb;
  const double c1 = f->s.ms2.c1, c2 = f->s.ms2.c2, k_out = f->s.ms2.k_out;
  const double ylo = MS_X_LIM * -4.0, yhi = MS_X_LIM * 4.0;
  const double blo = f->s.ms2.b_lo, bhi = f->s.ms2.b_hi;
  const double u = ms_opamp(&mf_opamp_5v, MS_GI * xin);
  /* the input coupling's node, and the output coupling's part from its
   * state */
  const double vin = fma(-f->s.ms2.k_in, u, s[0] * -f->s.ms2.g_in);
  const double fo = s[3] * -f->s.ms2.g_out;
  double ve = f->s.ms2.vin, y1 = f->s.ms2.y1, b1 = f->s.ms2.b1, y2 = f->s.ms2.y2;
  double b2 = f->s.ms2.b2, w = f->s.ms2.w, x = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    /* the OTAs, buffers and diode as secants at the last estimate */
    const double dv = ve - b1, db = b1 - b2;
    const double z1 = fmin(fmax(fma(dv, kap, 0.015), -2.0), 2.0);
    const double z2 = fmin(fmax(fma(db, kap, 0.01), -2.0), 2.0);
    const double l1 = ms_ota(z1), l2 = ms_ota(z2);
    double p1, p2, pd;
    const double bb1 = ms_shape(&mf_ms2_buffer, y1, &p1);
    const double bb2 = ms_shape(&mf_ms2_buffer, y2, &p2);
    const double dd = ms_shape(&mf_ms2_diode, fma(kfb, w, 0.009), &pd);
    /* the buffers as b = i + p y */
    const double i1 = fma(-y1, p1, bb1), i2 = fma(-y2, p2, bb2);
    /* y1 = a0 + a1 vin + e x, y2 = c0 + c1 y1, x from the diode */
    const double gl1 = l1 * gk, gl2 = l2 * gk;
    double t1 = fma(-gl1, dv, z1 * l1 * g);
    const double t2 = fma(-gl2, db, z2 * l2 * g);
    const double kd = kfb * pd;
    double dc = fma(kd, fo, fma(-kd, w, dd));
    const double kdo = k_out * kd, kdp = kdo * p2;
    const double r2 = 1.0 / fma(gl2, p2, c2);
    const double cc0 = (fma(i1 - i2, gl2, t2) + s[2]) * r2;
    const double cc1 = gl2 * p1 * r2;
    const double cb = cc1 * kdp;
    const double r1 = 1.0 / fma(gl1, p1, c1);
    t1 = fma(-gl1, i1, t1 + s[1]);
    const double a0 = r1 * t1, a1 = r1 * -gl1;
    double num = fma(fma(a1, vin, -a0), cb, dc);
    num = fma(-i2, kdo, num);
    num = fma(-kdp, cc0, num);
    const double e = c1 * r1;
    x = ms_clamp(num / fma(e, cb, 1.0), -MS_X_LIM, MS_X_LIM);
    y1 = ms_clamp(fma(e, x, fma(-a1, vin, a0)), ylo, yhi);
    y2 = ms_clamp(fma(cc1, y1, cc0), ylo, yhi);
    b1 = ms_clamp(fma(y1, p1, i1), blo, bhi);
    b2 = ms_clamp(fma(y2, p2, i2), blo, bhi);
    w = fma(-k_out, b2, fo);
    ve = vin;
  }
  f->s.ms2.vin = vin;
  f->s.ms2.y1 = y1;
  f->s.ms2.b1 = b1;
  f->s.ms2.y2 = y2;
  f->s.ms2.b2 = b2;
  f->s.ms2.w = w;
  /* the capacitors, trapezoidal */
  s[0] = fma(2.0, fma(u - vin, f->s.ms2.c_in, -s[0]), s[0]);
  s[1] = fma(2.0, fma(y1 - x, c1, -s[1]), s[1]);
  s[2] = fma(2.0, fma(c2, y2, -s[2]), s[2]);
  s[3] = fma(2.0, fma(b2 - w, f->s.ms2.c3, -s[3]), s[3]);
  return w * (1.0 / MS_GI);
}

static void ms2_init(le_meld_filter* f) {
  f->s.ms2.c = lf_glide(f->rate);
  ms2_consts(f);
  f->s.ms2.gin = f->s.ms2.gout = f->s.ms2.gin_to = f->s.ms2.gout_to = 1.0f;
  f->s.ms2.settle = 1;
  f->s.ms2.last_hz = f->s.ms2.last_m1 = f->s.ms2.last_m2 = NAN;
}

static void ms2_set(le_meld_filter* f, float hz, float m1, float m2) {
  if (hz != f->s.ms2.last_hz) f->s.ms2.last_hz = f->s.ms2.hz = hz;
  if (m1 != f->s.ms2.last_m1) {
    f->s.ms2.last_m1 = m1;
    f->s.ms2.r = fmaf(1.0f - m1, 0.0f, m1 * 0.992999971f);
  }
  if (m2 != f->s.ms2.last_m2) {
    f->s.ms2.last_m2 = m2;
    /* drive: -18 to 24 dB in; 18 dB made up at 0, falling to 0 at 0.7 */
    const float k = fminf(fmaxf(m2, 0.0f), 0.699999988f) / 0.699999988f;
    f->s.ms2.gin_to = mm_db_gain(fmaf(1.0f - m2, -18.0f, m2 * 24.0f));
    f->s.ms2.gout_to = mm_db_gain(fmaf(1.0f - k, 18.0f, k * 0.0f));
  }
}

/* A note start jumps the gains and settles the circuit at the next
 * sample. */
static void ms2_reset(le_meld_filter* f) {
  f->s.ms2.settle = 1;
  f->s.ms2.gin = f->s.ms2.gin_to;
  f->s.ms2.gout = f->s.ms2.gout_to;
}

static float ms2_tick(le_meld_filter* f, float x) {
  const float c = f->s.ms2.c;
  f->s.ms2.gin = lf_glide_step(f->s.ms2.gin, f->s.ms2.gin_to, c);
  f->s.ms2.gout = lf_glide_step(f->s.ms2.gout, f->s.ms2.gout_to, c);
  ms2_coefs(f);
  const int lp = f->type == LE_MELD_FILTER_LOWPASS;
  if (f->s.ms2.settle) {
    if (lp) lp_settle(f);
    else hp_settle(f);
    f->s.ms2.settle = 0;
  }
  const double in = (double)(x * f->s.ms2.gin);
  const double y = lp ? lp_section(f, in) : hp_section(f, in);
  return f->s.ms2.gout * (float)y;
}

/* ---- type 4: Bandpass, a state-variable circuit ----
 * Macro 2 is the drive. An op-amp input stage and a coupling
 * capacitor into a two-integrator loop of OTAs (1 nF) with buffers, damped
 * by 2 (1 - q) - 0.01 and by a diode on the band node; the band node is the
 * output, through the circuit's output scale and a coupling high-pass
 * (10 uF, 10 kOhm). Linearised at the last estimate and solved in closed
 * form, twice per sample, in double precision. */

#define OSR_GI 2.59076 /* the signal into the circuit, volts per unit */
#define OSR_LIM 5.2    /* the nodes' clamp */

static void osr_consts(le_meld_filter* f) {
  const double rate = (double)f->rate;
  f->s.osr.inv_rate = 1.0 / rate;
  f->s.osr.lim = fmin(fma(f->s.osr.inv_rate, 10000.0, 0.25), 0.5);
  const double lim = f->s.osr.lim;
  f->s.osr.lim3 = 1.0 / (lim * (lim * lim));
  f->s.osr.c_in = rate * (1e-05 * 2.0);
  f->s.osr.c1 = rate * (1e-09 * 2.0);
  f->s.osr.c2 = rate * (1e-09 * 2.0);
  f->s.osr.ic1 = 1.0 / f->s.osr.c1;
  f->s.osr.ic2 = 1.0 / f->s.osr.c2;
  f->s.osr.kap = (1.60218e-19 * 0.0049505) / (((26.85 + 273.15) * 1.38e-23) * 1.0);
  f->s.osr.g_scale = 1.00934 / f->s.osr.kap;
  f->s.osr.g_in = 1.0 / (f->s.osr.c_in + 1.0 / 10000.0);
  f->s.osr.k_in = f->s.osr.c_in * -f->s.osr.g_in;
  double sec;
  f->s.osr.b_hi = ms_shape(&mf_osr_buffer, OSR_LIM * 4.0, &sec);
  f->s.osr.b_lo = ms_shape(&mf_osr_buffer, OSR_LIM * -4.0, &sec);
  /* the output coupling */
  f->s.osr.c_out = (rate + rate) * 1e-05;
  f->s.osr.g_out = 1.0 / (f->s.osr.c_out + 0.0001);
  f->s.osr.cg_out = f->s.osr.c_out * f->s.osr.g_out;
  f->s.osr.c_out2 = f->s.osr.c_out + f->s.osr.c_out;
}

/* q and the limit as the MS2 filters', r at most 2; the damping 2 (1 - q)
 * - 0.01. */
static void osr_coefs(le_meld_filter* f) {
  const double hz = (double)f->s.osr.hz;
  double r = (double)f->s.osr.r;
  r = 2.0 > r ? r : 2.0;
  const double e = fmax(r + -1.0, 0.0);
  double q = fma(e * 4.0, e, r * 4.0 / fma(r, 3.0, 1.0));
  const double lim = f->s.osr.lim;
  double fr = f->s.osr.inv_rate * hz;
  fr = lim < fr ? lim : fr;
  const double d = fr - lim;
  const double top = fma(d * (f->s.osr.lim3 * (1.0 - fmax(q, 1.0))), d * d, 1.0);
  q = q < top ? q : top;
  double w = fmax(hz, 1.0) * (3.14159 * f->s.osr.inv_rate);
  w = fmin(fmax(w, -1.54), 1.54);
  const double w2 = w * w;
  const double t = w * fma(w2, -0.075021, 1.00111) / fma(w2, -0.405097, 1.0);
  f->s.osr.g = f->s.osr.c1 * f->s.osr.g_scale * t;
  f->s.osr.k = fma(1.0 - q, 2.0, -0.01);
  f->s.osr.gk = f->s.osr.kap * f->s.osr.g;
}

static void osr_settle(le_meld_filter* f) {
  const double kap = f->s.osr.kap, g = f->s.osr.g, gk = f->s.osr.gk, k = f->s.osr.k;
  const double u = ms_opamp(&mf_opamp_5v, OSR_GI * 0.0);
  double vh = 0.0, v1 = 0.0, b1 = 0.0, v2 = 0.0, b2 = 0.0;
  for (int i = 0; i < 8; ++i) {
    const double z1 = fmin(fmax(kap * vh, -2.0), 2.0);
    const double z2 = fmin(fmax(kap * b1, -2.0), 2.0);
    const double l1 = ms_ota(z1), l2 = ms_ota(z2);
    double p1, p2, pd;
    const double bb1 = ms_shape(&mf_osr_buffer, v1, &p1);
    const double bb2 = ms_shape(&mf_osr_buffer, v2, &p2);
    const double dd = ms_shape(&mf_osr_diode, b1, &pd);
    const double q1 = -fma(-(l1 * gk), vh, z1 * l1 * g);
    const double ni1 = -fma(-p1, v1, bb1);
    const double i1 = fma(-v1, p1, bb1), i2 = fma(-v2, p2, bb2);
    const double gl2 = l2 * gk;
    const double e2 = fma(-gl2, b1, z2 * l2 * g) / gl2;
    const double id = fma(-b1, pd, dd);
    const double e1 = q1 / (l1 * gk);
    const double kk = k + pd;
    vh = ms_clamp(e1, -OSR_LIM, OSR_LIM);
    v1 = ms_clamp((ni1 - e2) / p1, -OSR_LIM, OSR_LIM);
    const double nb = fma(-v1, p1, ni1);
    v2 = ms_clamp((fma(nb, kk, -i2) - id - vh) / p2, -OSR_LIM, OSR_LIM);
    b1 = ms_clamp(fma(v1, p1, i1), f->s.osr.b_lo, f->s.osr.b_hi);
    b2 = ms_clamp(fma(v2, p2, i2), f->s.osr.b_lo, f->s.osr.b_hi);
  }
  f->s.osr.vh = vh;
  f->s.osr.v1 = v1;
  f->s.osr.b1 = b1;
  f->s.osr.v2 = v2;
  f->s.osr.s[0] = u * f->s.osr.c_in;
  f->s.osr.s[1] = v1 * f->s.osr.c1;
  f->s.osr.s[2] = f->s.osr.c2 * v2;
  /* the band tap (weights 1, 0, 0 for band, high, low) */
  const double mix = fma(0.0, b2, fma(1.0, b1, vh * 0.0));
  f->s.osr.so = f->s.osr.c_out * ((1.0 / OSR_GI) * mix);
}

static double osr_section(le_meld_filter* f, double xin) {
  double* s = f->s.osr.s;
  const double kap = f->s.osr.kap, g = f->s.osr.g, gk = f->s.osr.gk, k = f->s.osr.k;
  const double ic1 = f->s.osr.ic1, ic2 = f->s.osr.ic2;
  const double blo = f->s.osr.b_lo, bhi = f->s.osr.b_hi;
  const double u = ms_opamp(&mf_opamp_5v, OSR_GI * xin);
  const double vin = fma(-f->s.osr.k_in, u, s[0] * -f->s.osr.g_in);
  double vh = f->s.osr.vh, v1 = f->s.osr.v1, b1 = f->s.osr.b1, v2 = f->s.osr.v2, b2 = 0.0;
  for (int pass = 0; pass < 2; ++pass) {
    const double z1 = fmin(fmax(kap * vh, -2.0), 2.0);
    const double z2 = fmin(fmax(kap * b1, -2.0), 2.0);
    const double l1 = ms_ota(z1), l2 = ms_ota(z2);
    double p1, p2, pd;
    const double bb1 = ms_shape(&mf_osr_buffer, v1, &p1);
    const double bb2 = ms_shape(&mf_osr_buffer, v2, &p2);
    const double dd = ms_shape(&mf_osr_diode, b1, &pd);
    const double gl1 = l1 * gk, gl2 = l2 * gk;
    const double t1 = fma(-gl1, vh, z1 * l1 * g);
    const double i1 = fma(-v1, p1, bb1), i2 = fma(-v2, p2, bb2);
    const double t2 = fma(-gl2, b1, z2 * l2 * g);
    const double id = fma(-b1, pd, dd);
    const double kk = k + pd;
    /* v1 = e1 + a vh, v2 = e2 + c1 v1, vh from the input node's sum */
    const double e2 = ic2 * (s[2] + fma(i1, gl2, t2));
    const double cc1 = gl2 * p1 * ic2;
    const double m = fma(kk, p1, cc1 * p2);
    const double e1 = (t1 + s[1]) * ic1;
    double num = fma(-i1, kk, vin);
    num = fma(-m, e1, num);
    num = num - i2;
    num = fma(-e2, p2, num);
    num = num - id;
    const double a = gl1 * ic1;
    vh = ms_clamp(num / fma(a, m, 1.0), -OSR_LIM, OSR_LIM);
    v1 = ms_clamp(fma(a, vh, e1), -OSR_LIM, OSR_LIM);
    v2 = ms_clamp(fma(cc1, v1, e2), -OSR_LIM, OSR_LIM);
    b1 = ms_clamp(fma(v1, p1, i1), blo, bhi);
    b2 = ms_clamp(fma(v2, p2, i2), blo, bhi);
  }
  f->s.osr.vh = vh;
  f->s.osr.v1 = v1;
  f->s.osr.b1 = b1;
  f->s.osr.v2 = v2;
  s[0] = fma(2.0, fma(u - vin, f->s.osr.c_in, -s[0]), s[0]);
  s[1] = fma(2.0, fma(f->s.osr.c1, v1, -s[1]), s[1]);
  s[2] = fma(2.0, fma(f->s.osr.c2, v2, -s[2]), s[2]);
  const double mix = fma(0.0, b2, fma(1.0, b1, vh * 0.0));
  const double y = (1.0 / OSR_GI) * mix;
  /* the output coupling */
  const double out = fma(y, f->s.osr.cg_out, f->s.osr.g_out * -f->s.osr.so);
  f->s.osr.so = fma(f->s.osr.c_out2, y - out, -f->s.osr.so);
  return out;
}

static void osr_init(le_meld_filter* f) {
  f->s.osr.c = lf_glide(f->rate);
  osr_consts(f);
  f->s.osr.gin = f->s.osr.gin_to = 1.0f;
  f->s.osr.settle = 1;
  f->s.osr.last_hz = f->s.osr.last_m1 = f->s.osr.last_m2 = NAN;
}

static void osr_set(le_meld_filter* f, float hz, float m1, float m2) {
  if (hz != f->s.osr.last_hz) f->s.osr.last_hz = f->s.osr.hz = hz;
  if (m1 != f->s.osr.last_m1) {
    f->s.osr.last_m1 = m1;
    f->s.osr.r = fmaf(1.0f - m1, 0.0f, m1 * 0.99000001f);
  }
  if (m2 != f->s.osr.last_m2) {
    f->s.osr.last_m2 = m2;
    f->s.osr.gin_to = mm_db_gain(fmaf(1.0f - m2, 0.0f, m2 * 24.0f)); /* 0 to 24 dB */
  }
}

static void osr_reset(le_meld_filter* f) {
  f->s.osr.settle = 1;
  f->s.osr.gin = f->s.osr.gin_to;
}

static float osr_tick(le_meld_filter* f, float x) {
  osr_coefs(f);
  if (f->s.osr.settle) {
    osr_settle(f);
    f->s.osr.settle = 0;
  }
  f->s.osr.gin = lf_glide_step(f->s.osr.gin, f->s.osr.gin_to, f->s.osr.c);
  return (float)osr_section(f, (double)(x * f->s.osr.gin));
}

/* ---- dispatch by type ---- */

/* 1 when `type` is one of the types written above (all 17 are). */
static int lf_ported(int32_t type) {
  return type == LE_MELD_FILTER_SVF12 || type == LE_MELD_FILTER_SVF24 ||
         type == LE_MELD_FILTER_FILTHER || type == LE_MELD_FILTER_EQ_PEAK ||
         type == LE_MELD_FILTER_DFM || type == LE_MELD_FILTER_SRF ||
         type == LE_MELD_FILTER_LOWPASS || type == LE_MELD_FILTER_HIGHPASS ||
         type == LE_MELD_FILTER_BANDPASS || lb_owns(type);
}

static void lf_init(le_meld_filter* f) {
  switch (f->type) {
    case LE_MELD_FILTER_SVF12:
    case LE_MELD_FILTER_SVF24: lsvf_init(f); break;
    case LE_MELD_FILTER_FILTHER: fth_init(f); break;
    case LE_MELD_FILTER_EQ_PEAK: peak_init(f); break;
    case LE_MELD_FILTER_DFM: dfm_init(f); break;
    case LE_MELD_FILTER_SRF: srf_init(f); break;
    case LE_MELD_FILTER_LOWPASS:
    case LE_MELD_FILTER_HIGHPASS: ms2_init(f); break;
    case LE_MELD_FILTER_BANDPASS: osr_init(f); break;
    default: lb_init(f); break;
  }
}

static void lf_set(le_meld_filter* f, float hz, float m1, float m2) {
  switch (f->type) {
    case LE_MELD_FILTER_SVF12:
    case LE_MELD_FILTER_SVF24: lsvf_set(f, hz, m1, m2); break;
    case LE_MELD_FILTER_FILTHER: fth_set(f, hz, m1, m2); break;
    case LE_MELD_FILTER_EQ_PEAK: peak_set(f, hz, m1, m2); break;
    case LE_MELD_FILTER_DFM: dfm_set(f, hz, m1, m2); break;
    case LE_MELD_FILTER_SRF: srf_set(f, hz, m1, m2); break;
    case LE_MELD_FILTER_LOWPASS:
    case LE_MELD_FILTER_HIGHPASS: ms2_set(f, hz, m1, m2); break;
    case LE_MELD_FILTER_BANDPASS: osr_set(f, hz, m1, m2); break;
    default: lb_set(f, hz, m1, m2); break;
  }
}

static void lf_reset(le_meld_filter* f) {
  switch (f->type) {
    case LE_MELD_FILTER_SVF12:
    case LE_MELD_FILTER_SVF24: lsvf_reset(f); break;
    case LE_MELD_FILTER_FILTHER: fth_reset(f); break;
    case LE_MELD_FILTER_EQ_PEAK: peak_reset(f); break;
    case LE_MELD_FILTER_DFM: dfm_reset(f); break;
    case LE_MELD_FILTER_SRF: srf_reset(f); break;
    case LE_MELD_FILTER_LOWPASS:
    case LE_MELD_FILTER_HIGHPASS: ms2_reset(f); break;
    case LE_MELD_FILTER_BANDPASS: osr_reset(f); break;
    default: lb_reset(f); break;
  }
}

static float lf_tick(le_meld_filter* f, float x) {
  switch (f->type) {
    case LE_MELD_FILTER_SVF12:
    case LE_MELD_FILTER_SVF24: return lsvf_tick(f, x);
    case LE_MELD_FILTER_FILTHER: return fth_tick(f, x);
    case LE_MELD_FILTER_EQ_PEAK: return peak_tick(f, x);
    case LE_MELD_FILTER_DFM: return dfm_tick(f, x);
    case LE_MELD_FILTER_SRF: return srf_tick(f, x);
    case LE_MELD_FILTER_LOWPASS:
    case LE_MELD_FILTER_HIGHPASS: return ms2_tick(f, x);
    case LE_MELD_FILTER_BANDPASS: return osr_tick(f, x);
    default: return lb_tick(f, x);
  }
}

/* ---- the interface ---- */

static void mf_build_tables(void) {
  srf_build();
  membrane_ratios();
}

/* Built once per process: devices are initialised on any thread, and
 * pthread_once orders the tables' stores before every reader. */
static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

void le_meld_filter_tables(void) { (void)pthread_once(&g_tables_once, mf_build_tables); }

void le_meld_filter_init(le_meld_filter* f, float rate) {
  le_meld_filter_tables();
  memset(f, 0, sizeof(*f));
  f->rate = rate;
  f->glide = le_expf(-1.0f / (0.005f * rate));
  f->hz = 20000.0f;
  le_meld_filter_set_type(f, LE_MELD_FILTER_SVF12);
}

void le_meld_filter_reset(le_meld_filter* f) {
  memset(&f->s, 0, sizeof(f->s));
  f->gin = f->gin_to;
  f->gout = f->gout_to;
  for (int i = 0; i < 3; ++i) f->w[i] = f->w_to[i];
  le_meld_filter_set(f, f->hz, f->m1, f->m2);
  f->gin = f->gin_to;
  f->gout = f->gout_to;
  for (int i = 0; i < 3; ++i) f->w[i] = f->w_to[i];
}

void le_meld_filter_snap(le_meld_filter* f) {
  if (lf_ported(f->type)) {
    lf_reset(f);
    return;
  }
  f->gin = f->gin_to;
  f->gout = f->gout_to;
  for (int i = 0; i < 3; ++i) f->w[i] = f->w_to[i];
}

void le_meld_filter_set_type(le_meld_filter* f, int32_t type) {
  if (type < 0 || type >= LE_MELD_FILTER_TYPES) type = LE_MELD_FILTER_SVF12;
  f->type = type;
  if (lf_ported(type)) {
    memset(&f->s, 0, sizeof(f->s));
    lf_init(f);
    f->fresh_type = 1; /* types 9 to 16 run the type change at the next set */
    return;
  }
  le_meld_filter_reset(f);
}

void le_meld_filter_set(le_meld_filter* f, float hz, float m1, float m2) {
  const float rate = f->rate;
  m1 = mf_clamp(m1, 0.0f, 1.0f);
  m2 = mf_clamp(m2, 0.0f, 1.0f);
  /* types 9 to 16 compare against the last values before storing them */
  if (lb_owns(f->type)) {
    lb_set(f, hz, m1, m2);
    return;
  }
  f->hz = hz;
  f->m1 = m1;
  f->m2 = m2;
  if (lf_ported(f->type)) {
    lf_set(f, hz, m1, m2);
    return;
  }
  f->g = mf_tan(fminf(hz, 0.49f * rate), rate);
  mf_q(m1, &f->k1, &f->k2);
  f->gin_to = f->gout_to = 1.0f;
  svf_weights(0.0f, f->w_to);
  switch (f->type) {
    default:
      break;
  }
}

float le_meld_filter_tick(le_meld_filter* f, float x) {
  if (lf_ported(f->type)) return lf_tick(f, x);
  const float gl = f->glide;
  f->gin = f->gin_to + gl * (f->gin - f->gin_to);
  f->gout = f->gout_to + gl * (f->gout - f->gout_to);
  switch (f->type) {
    default:
      return x;
  }
}
