/*
 * le_math.c — the math functions the instrument devices call (le_math.h).
 *
 * Each function computes the same value as macOS's libm, bit for bit, on
 * every input tested (all 2^32 for the one-argument float functions), so a
 * device renders the same samples on the Mac and on the pedal. The
 * algorithms are the usual table-driven ones: an argument reduced against a
 * table entry, a short polynomial, and the entry's scale put back, each
 * step rounded where the code rounds it. Every fused multiply-add is
 * written as fma() or fmaf(), and the file is compiled without contraction
 * (the pragma below, and -ffp-contract=off in CMakeLists.txt), so every
 * compiler performs the same operations in the same order. The tables, and
 * the rule each follows, are in le_math_tables.inc.
 */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE /* exp10, sincos in glibc */
#endif

#include "le_math.h"

#include <math.h>
#include <stdint.h>
#include <string.h>

#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#else
#pragma STDC FP_CONTRACT OFF
#endif

static inline uint32_t f2u(float x) {
  uint32_t u;
  memcpy(&u, &x, 4);
  return u;
}
static inline float u2f(uint32_t u) {
  float x;
  memcpy(&x, &u, 4);
  return x;
}
static inline uint64_t d2u(double x) {
  uint64_t u;
  memcpy(&u, &x, 8);
  return u;
}
static inline double u2d(uint64_t u) {
  double x;
  memcpy(&x, &u, 8);
  return x;
}

#include "le_math_tables.inc"

/* ---- e^x, 2^x and 10^x ---- */

/* 2^(k/128) for an integer k: the table's 2^(j/128), j = k mod 128, with
 * k / 128 added to its exponent. */
static inline double exp2_scale(int64_t k) {
  return u2d(kExp2Tab[k & 127] + ((uint64_t)k << 45));
}

/* The shared tail: s (1 + r (c1 + c0 r)), rounded to float. The table
 * scale s = 2^(k/128) and r is what is left of the argument, in the
 * polynomial's own unit. */
static inline float exp_tail(double s, double r, double c0, double c1) {
  const double p = fma(c0, r, c1) * r;
  return (float)fma(p, s, s);
}

/* Past the polynomial's range: 0 for a large negative argument, the
 * argument times FLT_MAX otherwise (inf for a large positive one, the
 * argument for a NaN). */
static inline float exp_edge(float x) {
  if (x < 0.0f) return 0.0f;
  return x * 0x1.fffffep127f;
}

/* 2^((y + shift)/128) in double for y = (an argument) times 128/ln 2 (or
 * 128 log2 10, or 128 log2 x): k = y rounded to the nearest integer (halves
 * away from zero), r = y - k, 2^((k + shift)/128) (1 + r (c1 + c0 r)). */
static inline double exp2_128(double y, int64_t shift) {
  const double k = round(y);
  const double r = y - k;
  const double s = exp2_scale((int64_t)k + shift);
  const double p = fma(0x1.ebfbdff30d656p-17, r, 0x1.62e4453e10daep-8) * r;
  return fma(p, s, s);
}

/* e^x: x 128/ln 2 split into an integer k and a remainder r with one
 * fused rounding, then 2^(k/128) (1 + r (c1 + c0 r)). */
float le_expf(float x) {
  if (!(fabsf(x) < 128.0f)) return exp_edge(x);
  const double z = fma(0x1.71547652b82fep+7, (double)x, 0x1.8p+52);
  const double k = z - 0x1.8p+52;
  const double r = fma(0x1.71547652b82fep+7, (double)x, -k);
  return exp_tail(exp2_scale((int64_t)d2u(z)), r, 0x1.ebfbdff30d656p-17, 0x1.62e4453e10daep-8);
}

/* 2^x: x rounded to a multiple of 1/128 (k/128) and the remainder r. */
float le_exp2f(float x) {
  if (!(fabsf(x) < 256.0f)) return exp_edge(x);
  const double z = (double)x + 0x1.8p+45;
  const double r = (double)x - (z - 0x1.8p+45);
  return exp_tail(exp2_scale((int64_t)d2u(z)), r, 0x1.ebfbdff30d656p-3, 0x1.62e4453e10daep-1);
}

/* 10^x: x 128 log2(10), rounded once, through exp2_128. */
float le_exp10f(float x) {
  if (!(fabsf(x) < 64.0f)) return exp_edge(x);
  return (float)exp2_128(0x1.a934f0979a371p+8 * (double)x, 0);
}

/* ---- logarithms ----
 *
 * x = 2^k m with m in [1, 2). m is matched to the table entry r_i nearest
 * 1/m (its leading mantissa bits, rounded), so z = m r_i - 1 is small and
 * log x = k log 2 - log r_i + log(1 + z), the last a short polynomial in z.
 * Past the table's middle the entry stands for m / 2 and k counts one more,
 * so the result has no cancellation near x = 1 from below. */

/* The quiet NaN an invalid argument gives (the same bits on every target). */
#define LE_NANF 0x7fc00000u

/* The cases outside the normal positive floats: NaN as it is, a zero to
 * -inf, a negative number to NaN, +inf as it is. A positive subnormal
 * is scaled into the normal range (m exactly, its exponent 126 less) and
 * *u holds those bits; the caller then goes on. Returns 1 when *out is the
 * result. */
static int log_edge(float x, uint32_t* u, float* out) {
  if (x != x) { *out = x; return 1; }
  if (x == 0.0f) { *out = -INFINITY; return 1; }
  if (x < 0.0f) { *out = u2f(LE_NANF); return 1; }
  if (*u >= 0x7f800000u) { *out = x; return 1; }
  /* 1 + x 2^126 (exact), less 1: x 2^149 normalised; then the 126 back */
  const float v = u2f(*u | 0x3f800000u) - 1.0f;
  *u = f2u(v) - 0x3f000000u;
  return 0;
}

static inline int is_normal_positive(uint32_t u) { return u - 0x00800000u < 0x7f000000u; }

float le_logf(float x) {
  uint32_t u = f2u(x);
  float out;
  if (!is_normal_positive(u) && log_edge(x, &u, &out)) return out;
  const uint32_t i = ((u & 0x7fffffu) + 0x8000u) >> 16; /* 7 bits, rounded */
  const double m = u2d(0x3ff0000000000000ull | ((uint64_t)(u & 0x7fffffu) << 29));
  const int32_t k = (int32_t)(u - 0x3f3f8000u) >> 23;
  const double z = fma(m, kLogfTab[i][0], -1.0);
  const double z2 = z * z;
  double y = fma((double)k, 0x1.62e42fefa39efp-1, kLogfTab[i][1]);
  const double c = fma(z, 0x1.55561555ccbadp-2, -0x1.00006000349d2p-1);
  y = fma(z, 0x1.fffffffff6666p-1, y);
  y = fma(z2, c, y);
  return (float)y;
}

/* log2f and log10f: 6 bits of m pick the entry; the polynomial is in Horner
 * form, its last step fused with the table's logarithm. */
static inline void log_split64(uint32_t u, double* m, uint32_t* i, int32_t* k) {
  *k = (int32_t)(u - 0x3f3f0000u) >> 23;
  *i = ((u & 0x7fffffu) + 0x10000u) >> 17;
  *m = (double)u2f((u & 0x7fffffu) | 0x3f800000u);
}

float le_log2f(float x) {
  uint32_t u = f2u(x);
  float out;
  if (!is_normal_positive(u) && log_edge(x, &u, &out)) return out;
  double m;
  uint32_t i;
  int32_t k;
  log_split64(u, &m, &i, &k);
  const double z = fma(m, kLog2fTab[i][0], -1.0);
  double p = fma(z, -0x1.715a3c1d1bbddp-2, 0x1.ec753bab7b7cep-2);
  p = fma(z, p, -0x1.7154764eded82p-1);
  p = fma(z, p, 0x1.7154765224725p+0);
  const double t = fma(z, p, kLog2fTab[i][1]);
  return (float)((double)k + t);
}

float le_log10f(float x) {
  uint32_t u = f2u(x);
  float out;
  if (!is_normal_positive(u) && log_edge(x, &u, &out)) return out;
  double m;
  uint32_t i;
  int32_t k;
  log_split64(u, &m, &i, &k);
  const double z = fma(m, kLog10fTab[i][0], -1.0);
  double p = fma(z, -0x1.bcbea4c258daap-4, 0x1.287d3dcaf476dp-3);
  p = fma(z, p, -0x1.bcb7b14dcbd85p-3);
  p = fma(z, p, 0x1.bcb7b151bc6b3p-2);
  const double t = fma((double)k, 0x1.34413509f79ffp-2, kLog10fTab[i][1]);
  return (float)fma(z, p, t);
}

/* ---- e^x - 1, in float ----
 *
 * x / log 2 = n/32 + f, n an integer (truncated), f its fraction; the low
 * part of the product (its rounding error and the low half of 1/log 2) and
 * the table's own remainder join f as r. With T = 2^(j/32) (j = n mod 32,
 * k = floor(n/32)) and q = 2^r - 1 by a polynomial, the result is
 * 2^k (T + T q - 2^-k), the 2^-k added where it loses nothing: before the
 * product for a moderate k, after it for a large one, and with the sum's
 * rounding error carried for a negative k. The final 2^k goes into the
 * exponent bits. */
float le_expm1f(float x) {
  const uint32_t u = f2u(x);
  if ((int32_t)u >= 0x42b17218 || u >= 0xc18aa123u) {
    /* x >= 88.72, x <= -17.33, infinities and NaN */
    if (!(x < 0.0f)) return x * 0x1.fffffep127f;
    return -1.0f + 0x1p-126f;
  }
  const uint32_t a = u & 0x7fffffffu;
  if (a < 0x3e000000u) { /* |x| < 1/8 */
    if (a < 0x33800000u) return x; /* |x| < 2^-24 */
    const float x2 = x * x;
    float p = fmaf(x, 0x1.113e3cp-7f, 0x1.558e3ep-5f);
    p = fmaf(x, p, 0x1.55555p-3f);
    p = fmaf(x, p, 0x1.fffff8p-2f);
    return fmaf(x2, p, x);
  }
  const float inv_ln2 = 0x1.715476p+0f, inv_ln2_lo = 0x1.4ae0cp-26f;
  const float y = x * inv_ln2;
  const int64_t n = (int64_t)(y * 32.0f);
  const float fr = y - (float)n * 0x1p-5f;
  const float err = fmaf(-x, inv_ln2, y);       /* y - x/log 2, high part */
  const float lo = fmaf(x, inv_ln2_lo, -err);   /* the rest of x/log 2 */
  const int j = (int)(n & 31);
  const int32_t k = (int32_t)(n >> 5);
  const float T = kExpm1Tab[j][0];
  const float r = fr + (kExpm1Tab[j][1] + lo);
  float p = fmaf(fr, 0x1.3b2cecp-7f, 0x1.c6b3f8p-5f);
  p = fmaf(fr, p, 0x1.ebfbep-3f);
  p = fmaf(r, p, -0x1.3c6388p-29f);
  const float q = fmaf(r, 0x1.62e43p-1f, r * p); /* 2^r - 1 */
  const uint32_t ek = (uint32_t)k << 23;
  const float minus = u2f(0xbf800000u - ek); /* -2^-k */
  float s;
  if (k < -1) {
    const float hi = T + minus;
    const float e = T - (hi - minus);
    s = fmaf(T, q, e) + hi;
  } else if (k > 23) {
    s = T + fmaf(T, q, minus);
  } else {
    s = fmaf(T, q, T + minus);
  }
  return u2f(f2u(s) + ek);
}

/* ---- tanh and sinh ---- */

static inline float with_sign(float v, uint32_t sign) { return u2f((f2u(v) & 0x7fffffffu) | sign); }

float le_tanhf(float x) {
  const float a = fabsf(x);
  const uint32_t sign = f2u(x) & 0x80000000u;
  if (a >= 0x1.205968p+3f) { /* |x| >= 9.0109: +-1 */
    if (a == INFINITY) return with_sign(1.0f, sign);
    return with_sign(1.0f, sign) - with_sign(0x1p-27f, sign);
  }
  if (a != a) return x + x;
  if (a >= 0.75f) {
    /* (1 - e^-2a) / (1 + e^-2a), in double */
    const float m2a = -(a + a);
    const double e = exp2_128(0x1.71547652b82fep+7 * (double)m2a, 0);
    return with_sign((float)((1.0 - e) / (1.0 + e)), sign);
  }
  if (a >= 0.125f) {
    /* x + x z p(z), z = x^2, on [1/8, 1/2) and [1/2, 3/4) */
    static const float c[2][5] = {
        {-0x1.ac43a4p-8f, 0x1.5ba568p-6f, -0x1.b960bp-5f, 0x1.110e02p-3f, -0x1.55554cp-2f},
        {-0x1.107d98p-8f, 0x1.322ce6p-6f, -0x1.b0bacp-5f, 0x1.10a3a4p-3f, -0x1.55515cp-2f}};
    const float* k = c[a >= 0.5f];
    const float z = x * x;
    float p = fmaf(z, k[0], k[1]);
    p = fmaf(z, p, k[2]);
    p = fmaf(z, p, k[3]);
    p = fmaf(z, p, k[4]);
    return fmaf(x, z * p, x);
  }
  if (a >= 0x1p-27f) {
    const float z = x * x;
    return fmaf(x, z * fmaf(z, 0x1.0eac08p-3f, -0x1.5553dap-2f), x);
  }
  return fmaf(x, 0x1p27f, x) * 0x1p-27f;
}

float le_sinhf(float x) {
  const float a = fabsf(x);
  if (a >= 0x1.347204p+3f) { /* |x| >= 9.6389: e^|x| / 2 */
    if (a >= 0x1.65a9fap+6f) return x * 0x1.fffffep127f;
    const double e = exp2_128(0x1.71547652b82fep+7 * (double)a, -128);
    return with_sign((float)e, f2u(x) & 0x80000000u);
  }
  if (a != a) return x * 0x1.fffffep127f;
  if (a >= 1.1875f) {
    /* (e^x - e^-x) / 2, both from one split of x 128/ln 2 */
    const double y = 0x1.71547652b82fep+7 * (double)x;
    const double k = round(y);
    const double r = y - k;
    const int64_t ki = (int64_t)k;
    const double sp = exp2_scale(ki), sn = exp2_scale(-ki);
    const double pp = fma(0x1.ebfbdff30d656p-17, r, 0x1.62e4453e10daep-8) * r;
    const double pn = fma(0x1.ebfbdff30d656p-17, -r, 0x1.62e4453e10daep-8) * -r;
    return (float)((fma(pp, sp, sp) - fma(pn, sn, sn)) * 0.5);
  }
  if (a >= 0x1p-27f) {
    /* x + x^3 p(x^2), in double */
    const double d = (double)x, z = d * d;
    double p = fma(z, 0x1.7a5f2981bf34p-19, 0x1.9fff52c4b25fcp-13);
    p = fma(z, p, 0x1.11112bd052503p-7);
    p = fma(z, p, 0x1.55555544953eep-3);
    return (float)fma(d * z, p, d);
  }
  return fmaf(x, 0x1p27f, x) * 0x1p-27f;
}

/* ---- sine, cosine, tangent and arctangent ---- */

#define TWO_OVER_PI 0x1.45f306dc9c883p-1
#define PIO2_HI 0x1.921fb54442d18p+0
#define PIO2_LO 0x1.1a62633145c07p-54
#define ROUND_SHIFT 0x1.8p+52

/* y rounded to the nearest integer, halves to even (|y| < 2^51). */
static inline double round_even(double y) { return (y + ROUND_SHIFT) - ROUND_SHIFT; }

/* A float below 2^-12 in magnitude: x itself, through a multiply-add that
 * raises the inexact (and, for a subnormal, the underflow) flag. */
static inline float tiny_odd(float x) { return fmaf(x, 0x1p26f, x) * 0x1p-26f; }

/* sin r and cos r for |r| <= pi/4, r in radians. */
static double sin_rad(double r) {
  const double z = r * r, r3 = r * z;
  const double q = fma(z, -0x1.9943e0fc4818fp-13, 0x1.11073afd145ebp-7);
  const double head = fma(r3, -0x1.555545268a02ap-3, r);
  return fma(z * r3, q, head);
}
static double cos_rad(double r) {
  const double z = r * r;
  const double hi = fma(z, 0x1.99169fc938f4ap-16, -0x1.6c07f16945df4p-10);
  const double lo = fma(z, 0x1.55553c7899699p-5, -0x1.ffffffcb82e97p-2);
  return fma(z, fma(z * z, hi, lo), 1.0);
}

/* sin(pi f) for |f| <= 1/2, as f times a product of two quadratics in f^2,
 * with the sign of the half-turn count n applied to f. */
static double sin_halfturns(double f, int64_t n) {
  const double z = f * f;
  const double sf = (n & 1) ? -f : f;
  const double a = fma(z, z + -0x1.0a8b9fc97b22cp+2, 0x1.ef88f0b1250c1p+3);
  const double b = fma(z, z + -0x1.d31f4a0a55230p+1, 0x1.537b6744fa779p+1);
  return (sf * a) * (0x1.39502de83d49cp-4 * b);
}

/* r = x - n pi/2 taken to sin or cos by the quarter-turn count q. */
static float quadrant(double r, int64_t q) {
  double v = (q & 1) ? cos_rad(r) : sin_rad(r);
  if (((uint64_t)q >> 1) & 1) v = -v;
  return (float)v;
}

/* the multiple of 2^(151 - 2b) taken off 1/pi for |x| with top byte b */
static inline const double* inv_pi_row(uint32_t a) { return kInvPiSplit[(a >> 24) - 0x40]; }

float le_sinf(float x) {
  const uint32_t a = f2u(x) & 0x7fffffffu;
  if (a < 0x3f490fdbu) { /* |x| < pi/4 */
    if (a < 0x39800000u) return tiny_odd(x);
    return (float)sin_rad((double)x);
  }
  if (a < 0x42f00000u) { /* |x| < 120 */
    const double xd = (double)x;
    const double n = round_even(xd * TWO_OVER_PI);
    return quadrant(fma(-n, PIO2_HI, xd), (int64_t)n);
  }
  if (a >= 0x7f800000u) return x - x;
  const double xd = (double)x;
  const double* c = inv_pi_row(a);
  const double t = xd * c[0];
  const double n = round_even(t);
  return (float)sin_halfturns((t - n) + xd * c[1], (int64_t)n);
}

float le_cosf(float x) {
  const float ax = fabsf(x);
  const uint32_t a = f2u(ax);
  if (a < 0x3f490fdbu) { /* |x| < pi/4 */
    if (a < 0x39800000u) return (0x1p26f - ax) * 0x1p-26f;
    return (float)cos_rad((double)ax);
  }
  const double xd = (double)ax;
  if (a < 0x4c800000u) { /* |x| < 2^26: cos x = sin(x + pi/2) */
    const double n = round_even(xd * TWO_OVER_PI);
    double r = fma(-n, PIO2_HI, xd);
    if (a >= 0x42f00000u) r = fma(-n, PIO2_LO, r);
    return quadrant(r, (int64_t)n + 1);
  }
  if (a >= 0x7f800000u) return ax - ax;
  const double* c = inv_pi_row(a);
  const double t = xd * c[0] + 0.5;
  const double n = round_even(t);
  return (float)sin_halfturns((t - n) + xd * c[1], (int64_t)n);
}

/* sin and cos together: f, x in quarter turns less the nearest whole
 * number n, gives sin(pi f / 2) and cos(pi f / 2), each as a product of
 * quadratics in f^2, then n turns them into sin x and cos x. */
void le_sincosf(float x, float* s, float* c) {
  const uint32_t a = f2u(x) & 0x7fffffffu;
  if (a < 0x39800000u) { /* |x| < 2^-12 */
    *c = (0x1p26f - fabsf(x)) * 0x1p-26f;
    *s = tiny_odd(x);
    return;
  }
  double f, n;
  if (a < 0x42f00000u) { /* |x| < 120 */
    const double y = (double)x * TWO_OVER_PI;
    n = round_even(y);
    f = y - n;
  } else if (a < 0x7f800000u) {
    const double x2 = (double)x + (double)x; /* 2x / pi in units of 1/pi */
    const double* k = inv_pi_row(a);
    const double t = x2 * k[0];
    n = round_even(t);
    f = (t - n) + x2 * k[1];
  } else {
    *s = *c = x - x;
    return;
  }
  const double z = f * f;
  const double sv = ((f * 0x1.4bc899499342cp-13) * fma(z, z + -0x1.c3d3ee4f8713fp+3, 0x1.44921a30f0d80p+5)) *
                    fma(z, z + -0x1.ef09ab49e3a5bp+3, 0x1.e97264e36bd93p+7);
  const double cv = (0x1.d9c364e9721d5p-11 * fma(z, z + -0x1.0bc0396540c13p+3, 0x1.d78212789bc11p+2)) *
                    fma(z, z + -0x1.d6f5ade6c8c37p+3, 0x1.2c6b9c7f88fa0p+7);
  float sf = (float)sv, cf = (float)cv;
  const int64_t q = (int64_t)n;
  if (q & 2) { sf = -sf; cf = -cf; }
  if (q & 1) { *s = cf; *c = -sf; }
  else { *s = sf; *c = cf; }
}

/* tan r for |r| <= pi/4, r in radians: r + r^3 P(r^2). */
static double tan_rad(double r) {
  const double z = r * r, z2 = z * z;
  const double p12 = fma(z, 0x1.1e9c887f6c8a1p-10, 0x1.487da95c9f173p-7);
  const double p34 = fma(z, 0x1.61eb51f86747cp-6, 0x1.ba586a7f44ae7p-5);
  const double p56 = fma(z, 0x1.1110746e09b07p-3, 0x1.555555d8d8930p-2);
  const double hi = fma(z2, 0x1.fe5da804efbdcp-9, p12);
  const double lo = fma(z2, p34, p56);
  return fma(r, z * fma(z2 * z2, hi, lo), r);
}

/* tan(pi f / 2) for |f| <= 1/2, f in quarter turns: f times a product of
 * a linear and three quadratic factors in f^2; past an odd quarter turn
 * count, -1 over it. */
static float tan_quarterturns(double f, int odd) {
  const double z = f * f;
  const double a = f * fma(z, 0x1.51d4a014005d8p+2, 0x1.e91f74c2eeaabp+1);
  const double b = fma(z, z + -0x1.609394a49adf1p-2, 0x1.81ba4203c502dp-1);
  const double c = fma(z, z + -0x1.88f856cde0b64p+0, 0x1.db0d5be6b368bp-1);
  const double d = fma(z, z + 0x1.d3764811481d2p-1, 0x1.2d17a5cc6b70bp-1);
  double v = (a * b) * (c * d);
  if (odd) v = -1.0 / v;
  return (float)v;
}

float le_tanf(float x) {
  const uint32_t a = f2u(x) & 0x7fffffffu;
  if (a < 0x3f490fdbu) { /* |x| < pi/4 */
    if (a < 0x39800000u) return tiny_odd(x);
    return (float)tan_rad((double)x);
  }
  const double xd = (double)x;
  if (a < 0x4c800000u) { /* |x| < 2^26 */
    const double y = xd * kTwoOverPiSplit[0][0]; /* exact */
    const double n = round_even(y);
    return tan_quarterturns(fma(xd, kTwoOverPiSplit[0][1], y - n), (int)((int64_t)n & 1));
  }
  if (a >= 0x7f800000u) return x - x;
  const int32_t j = (int32_t)(a >> 24) - 0x4b;
  const double* c = kTwoOverPiSplit[j < 0 ? 0 : j];
  const double t = xd * c[0];
  const double n = round_even(t);
  return tan_quarterturns((t - n) + xd * c[1], (int)(d2u(t + ROUND_SHIFT) & 1));
}

/* atan's polynomial on [-1, 1]: four quadratics in z = x^2 (each z^2 +
 * a z + b). */
#define ATAN_Q0(z) fma(z, z + 0x1.2609372076e2cp+1, 0x1.38f4c070b63c1p+1)
#define ATAN_Q1(z) fma(z, z + 0x1.53db49b9fcf6bp-6, 0x1.e4fa479729042p+1)
#define ATAN_Q2(z) fma(z, z + -0x1.792d5bf17c0bcp+1, 0x1.5e43168d7c2b6p+2)
#define ATAN_Q3(z) fma(z, z + -0x1.3e370146726b3p+2, 0x1.ae0fb08f2dc00p+2)
#define ATAN_C 0x1.80bc0fe23203dp-9

float le_atanf(float x) {
  const float ax = fabsf(x);
  if (ax >= 0x1.c3c4e6p+22f) return copysignf((float)0x1.921fb44p+0, x);
  if (ax != ax) return x - x;
  if (ax > 1.0f) {
    /* pi/2 - atan(1/|x|), the latter as a degree-17 polynomial in 1/|x|
     * written as t^17 times one in |x|^2 */
    const double ad = (double)ax, t = 1.0 / ad, z = ad * ad;
    double t16 = t * t;
    t16 = t16 * t16;
    const double p01 = fma(z, z + 0x1.d6b74d6295266p-1, 0x1.98dc25f02f8e9p-2) *
                       fma(z, z + -0x1.5505d3cf68fb0p-8, 0x1.022d8b8d718a9p-2);
    t16 = t16 * t16;
    const double p23 = fma(z, z + -0x1.0dfcb5ed76ca4p-1, 0x1.626645186b1cep-3) *
                       fma(z, z + -0x1.70baa17f25493p-1, 0x1.207f5efa5231dp-3);
    t16 = t16 * t16;
    const double r = fma(-(t * (p01 * p23)), t16, 0x1.921fb54442d18p+0);
    return copysignf((float)r, x);
  }
  if (ax < 0x1p-27f) return fmaf(x, 0x1p27f, x) * 0x1p-27f;
  const double xd = (double)x, z = xd * xd;
  const double p = (ATAN_Q0(z) * ATAN_Q1(z)) * (ATAN_Q2(z) * ATAN_Q3(z));
  return (float)((xd * ATAN_C) * p);
}

/* atan q for |q| <= 1, the products paired as atan2f pairs them. */
static double atan2_poly(double q) {
  const double z = q * q;
  const double l0 = (ATAN_Q0(z) * ATAN_Q1(z)) * ATAN_C;
  const double l1 = (ATAN_Q2(z) * ATAN_Q3(z)) * q;
  return l0 * l1;
}

#define PI_D 0x1.921fb54442d18p+1
#define PIO2_D 0x1.921fb54442d18p+0
#define PIO4_D 0x1.921fb54442d18p-1
#define PI3O4_D 0x1.2d97c7f3321d2p+1

/* atan2(y, x): the octant from comparing y with x and -x, atan of the
 * smaller over the larger, and the multiple of pi/2 the octant adds. */
float le_atan2f(float y, float x) {
  const double yd = (double)y, xd = (double)x;
  double r;
  if (y < x) {
    if (-x < y) r = atan2_poly(yd / xd); /* |y| < x */
    else if (-x == y) r = -PIO4_D;
    else r = -PIO2_D - atan2_poly(xd / yd); /* y < -|x| */
  } else if (y == x) {
    if (y < 0.0f) r = -PI3O4_D;
    else if (y > 0.0f) r = PIO4_D;
    else if (!(f2u(x) >> 31)) return y; /* both zero, x = +0 */
    else r = (f2u(y) >> 31) ? -0x1.921fb40080000p+1 : 0x1.921fb40080000p+1;
  } else if (y != y || x != x) {
    return y + x;
  } else if (-x < y) {
    r = PIO2_D - atan2_poly(xd / yd); /* y > |x| */
  } else if (-x == y) {
    r = PI3O4_D;
  } else { /* x < -|y| */
    const double q = yd / xd;
    const int neg = (int)(f2u(y) >> 31);
    if (fabs(q) < 0x1p-22) r = neg ? -0x1.921fb40080000p+1 : 0x1.921fb40080000p+1;
    else r = atan2_poly(q) + (neg ? -PI_D : PI_D);
  }
  return (float)r;
}

/* ---- x^y ---- */

/* x itself, a NaN quieted (x + x keeps a NaN's payload and sets its quiet
 * bit; a compiler may drop x * 1, so the sum is written out). */
static inline float quietf(float x) { return x != x ? x + x : x; }

/* Whether |y| (finite, at least 1 or not) is an integer, and whether it is
 * odd. Every float of magnitude 2^24 or more is an even integer. */
static int powf_int_kind(float y, int* odd) {
  float a = fabsf(y);
  if (a < 1.0f) return 0;
  if (a > 0x1p24f) a = 0x1p24f;
  if (truncf(a) != a) return 0;
  *odd = (int)a & 1;
  return 1;
}

/* x^y for x > 0 given as its bits ux (a normal float's bits, or a
 * subnormal's scaled bits with the exponent taken back in the integer):
 * 128 log2 x in double from a 128-cell table and a degree-4 polynomial,
 * times y, then 2^(t/128) (exp2_128). */
static float powf_core(uint32_t ux, float y) {
  const uint32_t off = ux - 0x3f338000u;
  const uint32_t ebits = off & 0xff800000u;
  const int i = (int)((off >> 16) & 127u);
  const double m = (double)u2f(ux - ebits); /* in [0.699, 1.398) */
  const double r = u2d(kPowfLogTab[2 * i]);
  const double l = u2d(kPowfLogTab[2 * i + 1]) + (double)((int32_t)ebits >> 16);
  const double z = fma(m, r, -1.0);
  const double z2 = z * z;
  const double hi = fma(z, -0x1.71559dca827ebp+5, 0x1.ec71c53b3b1e8p+5);
  const double lo = fma(z, -0x1.715476529654cp+6, 0x1.71547652aef42p+7);
  const double lg = fma(fma(hi, z2, lo), z, l); /* 128 log2 x */
  double t = (double)y * lg;
  if (t > 0x1p15) t = 0x1p15;
  if (t < -0x1p15) t = -0x1p15;
  return (float)exp2_128(t, 0);
}

float le_powf(float x, float y) {
  if (x == 1.0f) return x;
  if (y == 1.0f) return quietf(x);
  const uint32_t ux = f2u(x), uy = f2u(y);
  const uint32_t ay = uy & 0x7fffffffu, ax = ux & 0x7fffffffu;
  if (ay == 0) return 1.0f;
  if (ay > 0x7f800000u) return quietf(y);
  if (ay == 0x7f800000u) {
    /* y = +-inf */
    if (ax == 0) return (uy >> 31) ? INFINITY : 0.0f;
    if (ax > 0x7f800000u) return quietf(x);
    if (ax == 0x3f800000u) return 1.0f;
    /* inf when |x| > 1 and y > 0 or |x| < 1 and y < 0, 0 otherwise */
    return ((ax < 0x3f800000u) != (uy >> 31)) ? 0.0f : INFINITY;
  }
  if (ux - 0x800000u < 0x7f000000u) return powf_core(ux, y);
  /* x zero, subnormal, negative, infinite or NaN; y finite, not zero */
  if (ax > 0x7f800000u) return quietf(x);
  int odd = 0;
  if (ax == 0 || ax == 0x7f800000u) {
    const float a = powf_int_kind(y, &odd) && odd ? x : fabsf(x);
    return (uy >> 31) ? 1.0f / a : a;
  }
  uint32_t sign = 0;
  if (ux >> 31) {
    if (!powf_int_kind(y, &odd)) return u2f(0x7fc00000u);
    if (odd) sign = 0x80000000u;
  }
  uint32_t bits = ax;
  if (ax < 0x800000u) /* subnormal: 1 + x 2^126 - 1 scales it exactly */
    bits = f2u(u2f(ax | 0x3f800000u) - 1.0f) - (126u << 23);
  return u2f(f2u(powf_core(bits, y)) ^ sign);
}

/* ---- double precision: the C library's for now ---- */

double le_exp10(double x) {
#if defined(__APPLE__)
  return __exp10(x);
#elif defined(__GLIBC__)
  return exp10(x);
#else
  return pow(10.0, x);
#endif
}

void le_sincos(double x, double* s, double* c) {
#if defined(__APPLE__)
  const struct __double2 r = __sincos_stret(x);
  *s = r.__sinval;
  *c = r.__cosval;
#elif defined(__GLIBC__)
  sincos(x, s, c);
#else
  *s = sin(x);
  *c = cos(x);
#endif
}
