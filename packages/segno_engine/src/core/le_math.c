/*
 * le_math.c — the math functions the instrument devices call (le_math.h).
 *
 * Each function computes the same value as macOS's libm, bit for bit, on
 * every input tested (all 2^32 for the one-argument float functions, 10^9
 * and more for each of the others), so a device renders the same samples
 * on the Mac and on the pedal. The
 * algorithms are the usual table-driven ones: an argument reduced against a
 * table entry, a short polynomial, and the entry's scale put back, each
 * step rounded where the code rounds it. Every fused multiply-add is
 * written as fma() or fmaf(), and the file is compiled without contraction
 * (the pragma below, and -ffp-contract=off in CMakeLists.txt), so every
 * compiler performs the same operations in the same order. The tables, and
 * the rule each follows, are in le_math_tables.inc.
 */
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

/* ======== single precision ======== */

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
  if (a == 0x7f800000u) return u2f(LE_NANF);
  if (a > 0x7f800000u) return x - x;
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
  if (a == 0x7f800000u) return u2f(LE_NANF);
  if (a > 0x7f800000u) return ax - ax;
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
    *s = *c = a == 0x7f800000u ? u2f(LE_NANF) : x - x;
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
  if (a == 0x7f800000u) return u2f(LE_NANF);
  if (a > 0x7f800000u) return x - x;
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

/* ======== double precision ======== */

/* v >> n with the sign carried in (floor of v / 2^n). */
static inline int64_t shr_floor(int64_t v, int n) { return v >= 0 ? v >> n : ~(~v >> n); }

/* ---- e^x and 10^x ----
 *
 * The argument in 128ths of a doubling: x times c (128/ln 2, or 128 log2 10),
 * carried with c's rounding error and the product's: t = c x
 * rounded, k = floor t, f = t - k, and the low-order rest
 * (c_lo x - (t - c x)). The result is 2^(k/128) (1 + p(F)) with F = f plus
 * that rest plus the table's own correction, and p a degree-5 polynomial
 * in factored form: a4 F ((f + a0) F + a2) ((f + a1) F + a3). Below the
 * normal range the scaled sum is rounded at the subnormal quantum, by
 * adding and then removing 1 before the final scaling by 2^-1022. */
static double exp_core(double x, double c, double c_lo) {
  const double t = c * x;
  const int64_t k = (int64_t)floor(t);
  const double f = t - (double)k;
  const double err = fma(-x, c, t); /* t - c x, exact */
  const double rest = fma(x, c_lo, -err);
  const struct lm_hilo* s = &kExpTab[k & 127];
  const double F = f + (s->lo + rest);
  const double q1 = fma(F, f + 0x1.ef1584af17ecdp+9, 0x1.4ffde7cc02cf4p+18);
  const double q2 = fma(F, f + -0x1.13b4d4879e55ep+6, 0x1.8b31b87eb8904p+18);
  const double p = F * 0x1.5e52272e0eaecp-45 * q1 * q2;
  const int64_t e = (k - (k & 127)) / 128;
  if (e + 1022 >= 0) {
    const double r = fma(p, s->hi, s->hi);
    return u2d(d2u(r) + ((uint64_t)e << 52));
  }
  /* subnormal: hi 2^(e + 1022), then (1 + h + h p) - 1, scaled by 2^-1022 */
  const double h = u2d(d2u(s->hi) + ((uint64_t)(e + 1022) << 52));
  const double one_h = h + 1.0;
  const double lost = fma(h, p, h - (one_h - 1.0));
  return ((one_h + lost) - 1.0) * 0x1p-1022;
}

double le_exp(double x) {
  if (x < 0x1.62e42fefa39f0p+9 && x > -0x1.74ap+9)
    return exp_core(x, 0x1.71547652b82fep+7, 0x1.777d0ffda0d24p-49);
  if (x < 0.0) return 0.0;
  return x * 0x1.fffffffffffffp+1023; /* inf, or the NaN */
}

double le_exp10(double x) {
  if (x < 0x1.34413509f79ffp+8 && x > -0x1.439b746e36b53p+8)
    return exp_core(x, 0x1.a934f0979a372p+8, -0x1.406db502402cap-45);
  if (x < 0.0) return 0.0;
  return x * 0x1.fffffffffffffp+1023;
}

/* ---- logarithms ----
 *
 * x = 2^k z with z in [1, 2) (k one higher, and z read against r_i halved,
 * from z = 1.49609375 on), i the nearest of z's 128ths, and
 * t = z r_i - 1 (fused). The polynomial is t^2 times a product of three
 * factors, (c1 t + c0)((t + c3) t + c2)((t + c5) t + c4), the leading
 * term t (scaled for the base) added last. Where k = 0 the result can be
 * small, so z r_i - 1 is carried in two parts (its rounding error kept)
 * and the leading term is summed in pieces. */
static inline double default_nan(void) { return u2d(0x7ff8000000000000ull); }

/* The special arguments: NaN and +inf return as they are, 0 gives -inf, a
 * negative argument the default NaN. A subnormal one is normalised (its
 * bits, exponent field wrapped) and 0 returned to go on. */
static int log_special(double x, uint64_t* u, double* out) {
  if (x != x) { *out = x; return 1; }
  if (x == 0.0) { *out = -INFINITY; return 1; }
  if (x < 0.0) { *out = default_nan(); return 1; }
  if (x == INFINITY) { *out = x; return 1; }
  *u = d2u(u2d(*u | 0x3ff0000000000000ull) - 1.0) - 0x3fe0000000000000ull;
  return 0;
}

static inline int log_normal(uint64_t u) { return u - 0x0010000000000000ull < 0x7fe0000000000000ull; }

static inline void log_split(uint64_t u, int64_t* k, double* z, int* i) {
  *k = shr_floor((int64_t)(u - 0x3fe7f00000000000ull), 52);
  const uint64_t m = u & 0x000fffffffffffffull;
  *i = (int)((m + 0x0000100000000000ull) >> 45);
  *z = u2d(m | 0x3ff0000000000000ull);
}

static inline double log_poly(double t, const double c[6]) {
  const double a = fma(t, c[1], c[0]);
  const double b = fma(t, t + c[3], c[2]);
  const double d = fma(t, t + c[5], c[4]);
  return t * t * a * b * d;
}

static inline double hi25(double v) { return u2d(d2u(v) & 0xfffffffff8000000ull); }

static const double kLogC[6] = {-0x1.7b47c30037039p-3, 0x1.249449239443dp-3, 0x1.9de61616cdf2bp+0,
                                0x1.609d14c7ee9bep+0,  0x1.ab7d4f0547db7p+0, -0x1.3f6ab6ec10818p+0};
static const double kLog2C[6] = {-0x1.1197c976768fap-2, 0x1.a61a454f2c198p-3, 0x1.9de61616cdf2bp+0,
                                 0x1.609d14c7ee9bep+0,  0x1.ab7d4f0547db7p+0, -0x1.3f6ab6ec10818p+0};
static const double kLog10C[6] = {-0x1.49704e9bc168ep-4, 0x1.fc431f82b9b9dp-5, 0x1.9de61616cdf2bp+0,
                                  0x1.609d14c7ee9bep+0,  0x1.ab7d4f0547db7p+0, -0x1.3f6ab6ec10818p+0};

double le_log(double x) {
  uint64_t u = d2u(x);
  double out;
  if (!log_normal(u) && log_special(x, &u, &out)) return out;
  int64_t k; double z; int i;
  log_split(u, &k, &z, &i);
  const struct lm_log_ent* e = &kLogdTab[i];
  const double t = fma(z, e->r, -1.0);
  const double p = log_poly(t, kLogC);
  if (k != 0) {
    const double kd = (double)k;
    const double lo = fma(kd, 0x1.df473de6af279p-26, e->lo) + p;
    return fma(kd, 0x1.62e42fp-1, e->hi) + (t + lo);
  }
  const double rz = e->r * z;
  const double t1 = rz - 1.0;
  const double th = hi25(t1);
  const double tl = fma(e->r, z, -rz) + (t1 - th);
  return (th + e->hi) + (((tl + e->lo) + p));
}

/* log2 and log10 share one shape: r_i and L_i = -log_b r_i from the
 * table, inv the base's 1/ln b, and for k = 0 inv split into a 25-bit
 * head and its rest. */
static double logb_k0(double z, const struct lm_hilo* e, double t, double p, double inv_hi, double inv_lo) {
  const double rz = e->hi * z;
  const double t1 = rz - 1.0;
  const double th = hi25(t);
  const double tl = fma(e->hi, z, -rz) + (t1 - th);
  const double head = th * inv_hi;
  const double s = e->lo + head;
  const double lost = head - (s - e->lo);
  return ((fma(tl, inv_hi, t * inv_lo) + lost) + p) + s;
}

double le_log2(double x) {
  uint64_t u = d2u(x);
  double out;
  if (!log_normal(u) && log_special(x, &u, &out)) return out;
  int64_t k; double z; int i;
  log_split(u, &k, &z, &i);
  const struct lm_hilo* e = &kLog2dTab[i]; /* hi: r_i, lo: L_i */
  const double t = fma(z, e->hi, -1.0);
  const double p = log_poly(t, kLog2C);
  if (k == 0) return logb_k0(z, e, t, p, 0x1.715476p+0, 0x1.4ae0bf85ddf44p-26);
  const double lh = hi25(e->lo);
  const double rest = fma(t, 0x1.71547652b82fep+0, (e->lo - lh) + p);
  return ((double)k + lh) + rest;
}

double le_log10(double x) {
  uint64_t u = d2u(x);
  double out;
  if (!log_normal(u) && log_special(x, &u, &out)) return out;
  int64_t k; double z; int i;
  log_split(u, &k, &z, &i);
  const struct lm_hilo* e = &kLog10dTab[i];
  const double t = fma(z, e->hi, -1.0);
  const double p = log_poly(t, kLog10C);
  if (k == 0) return logb_k0(z, e, t, p, 0x1.bcb7b18p-2, -0x1.6c8d78e6acaa4p-29);
  const double kd = (double)k;
  const double lh = hi25(e->lo);
  const double rest = (e->lo - lh) + p;
  const double head = fma(kd, 0x1.344135p-2, lh);
  return ((kd * 0x1.3ef3fde623e25p-31 + t * 0x1.bcb7b1526e50ep-2) + rest) + head;
}

/* ---- the cube root ----
 *
 * x = 2^(3q + r) z with r in {0, 1, 2} and z in [1, 2): cbrt x =
 * 2^q cbrt(2^r z). The table, at r and z's leading 7 bits, holds a point
 * c near cbrt(2^r z), its cube a and 1/a: with u = (2^r z - a)/a,
 * cbrt = c (1 + u p(u)), p a degree-4 polynomial (1/3 - u/9 + ...). A
 * subnormal x is scaled by 2^1023 first (cbrt then by 2^-341). */
double le_cbrt(double x) {
  const uint64_t u = d2u(x);
  const uint32_t be = (uint32_t)(u >> 52) & 0x7ff;
  const uint64_t m = u & 0x000fffffffffffffull;
  const uint64_t sign = u & 0x8000000000000000ull;
  if (be == 0x7ff) return x;
  if (be == 0) {
    if (m == 0) return x;
    const double y = u2d(m | 0x4000000000000000ull) - 2.0; /* m 2^-51 */
    return u2d(sign | 0x2aa0000000000000ull) * le_cbrt(y);
  }
  const uint32_t q = be / 3, r = be % 3;
  const double z = u2d(m | ((uint64_t)(r + 0x3ff) << 52));
  const double scale = u2d(sign | ((uint64_t)(q + 0x2aa) << 52));
  const struct lm_cbrt_ent* e = &kCbrtTab[r * 128 + (uint32_t)(m >> 45)];
  const double v = (z - e->a) * e->inv_a;
  double p = fma(v, 0x1.e4de2867daf6fp-6, -0x1.5113acf1a9a61p-5);
  p = fma(v, p, 0x1.f9adc9c26062dp-5);
  p = fma(v, p, -0x1.c71c71c5d0cf7p-4);
  p = fma(v, p, 0x1.555555555566fp-2);
  return scale * fma(e->c * v, p, e->c);
}

/* ---- sine, cosine and tangent ---- */

/* The quiet NaN a sine or cosine of an infinity returns. */
#define TRIG_NAN 0x7ff8000000000000u

/* pi/4, below which no reduction is needed, and the bound past which the
 * argument is reduced with the bits of 1/pi instead of three parts of pi/2. */
#define TRIG_PI_4 0x1.921fb54442d18p-1
#define TRIG_MID_MAX 0x1.000013be57a40p+19
/* 2/pi, and pi/2 as three parts: the first two short enough that n times
 * them is exact for every n the mid range produces. */
#define TRIG_2_PI 0x1.45f306dc9c883p-1
#define TRIG_PIO2_1 0x1.921fb54440000p+0
#define TRIG_PIO2_2 0x1.68c234c4c0000p-39
#define TRIG_PIO2_3 0x1.98a2e03707345p-77
/* pi/2 times 2^63, rounded to an integer. */
#define TRIG_PIO2_FIX 0xc90fdaa22168c235u

/* sin r = r + r z S(z) and cos r = 1 + z C(z), z = r^2, on |r| <= pi/4. */
static const double kSinC[6] = {
    0x1.5d8fd1fd19ccdp-33, -0x1.ae5e5a9291f5dp-26, 0x1.71de3567d48a1p-19,
    -0x1.a01a019bfdf03p-13, 0x1.111111110f7d0p-7,  -0x1.5555555555548p-3,
};
static const double kCosC[7] = {
    -0x1.8fa49a0861a9bp-37, 0x1.1ee9d7b4e3f05p-29, -0x1.27e4f7eac4bc6p-22, 0x1.a01a019c844f5p-16,
    -0x1.6c16c16c14f91p-10, 0x1.555555555554bp-5,  -0.5,
};

/* z S(z) */
static inline double sin_tail(double z) {
  double p = fma(z, kSinC[0], kSinC[1]);
  for (int i = 2; i < 6; ++i) p = fma(z, p, kSinC[i]);
  return z * p;
}
/* 1 + z C(z) */
static inline double cos_poly(double z) {
  double p = fma(z, kCosC[0], kCosC[1]);
  for (int i = 2; i < 7; ++i) p = fma(z, p, kCosC[i]);
  return fma(z, p, 1.0);
}

static inline double flip(double v, uint64_t sign) { return u2d(d2u(v) ^ sign); }

/* A NaN argument comes back quiet, its payload kept (and its sign, which
 * the cosine clears). */
static inline double trig_quiet(double x) { return u2d(d2u(x) | 0x0008000000000000u); }

/* sin(hi + lo) for a reduced argument held as two doubles, and cos. */
static inline double sin_kernel(double hi, double lo) {
  const double r = hi + lo;
  return fma(r, sin_tail(r * r), lo) + hi;
}
static inline double cos_kernel(double hi, double lo) {
  const double t = hi * lo;
  return cos_poly(fma(hi, hi, t + t));
}

/* x = n pi/2 + (hi + lo) for pi/4 < |x| < TRIG_MID_MAX: n = x 2/pi rounded
 * to the nearest integer (ties to even), then x less n times each part of
 * pi/2, the second subtraction's rounding error carried into lo. */
static inline int64_t reduce_mid(double x, double* hi, double* lo) {
  const double n = (x * TRIG_2_PI + 0x1.8p52) - 0x1.8p52;
  const double a = x - n * TRIG_PIO2_1;
  const double m = n * TRIG_PIO2_2;
  const double h = a - m;
  *lo = ((a - h) - m) - n * TRIG_PIO2_3;
  *hi = h;
  return (int64_t)n;
}

/* The high 64 bits of a 64 by 64 bit product. */
static inline uint64_t mul_hi(uint64_t a, uint64_t b) {
  const uint64_t a0 = a & 0xffffffffu, a1 = a >> 32, b0 = b & 0xffffffffu, b1 = b >> 32;
  const uint64_t p00 = a0 * b0, p01 = a0 * b1, p10 = a1 * b0, p11 = a1 * b1;
  const uint64_t mid = (p00 >> 32) + (p01 & 0xffffffffu) + (p10 & 0xffffffffu);
  return p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
}

static inline int clz64(uint64_t v) {
#if defined(__GNUC__) || defined(__clang__)
  return v ? __builtin_clzll(v) : 64;
#else
  int n = 0;
  if (!v) return 64;
  while (!(v >> 63)) { v <<= 1; ++n; }
  return n;
#endif
}

/* |x| / (pi/2) as a 128-bit fixed-point number with 2 integer bits (the
 * quadrant mod 4) for TRIG_MID_MAX <= |x| < inf: the significand of x times
 * the 192 bits of 1/pi that start at x's exponent, keeping bits 64..191 of
 * the product. */
static inline void reduce_big(double x, uint64_t* hi, uint64_t* lo) {
  const uint64_t u = d2u(x);
  const int e = (int)((u >> 52) & 0x7ff) - 1023;
  const uint64_t m = (u << 11) | 0x8000000000000000u;
  const int q = e >> 6, s = e & 63;
  const uint64_t w0 = kInvPiWords[q], w1 = kInvPiWords[q + 1], w2 = kInvPiWords[q + 2],
                 w3 = kInvPiWords[q + 3];
  uint64_t a = w0, b = w1, c = w2;
  if (s) {
    a = (w0 << s) | (w1 >> (64 - s));
    b = (w1 << s) | (w2 >> (64 - s));
    c = (w2 << s) | (w3 >> (64 - s));
  }
  const uint64_t l = mul_hi(c, m) + b * m;
  *hi = mul_hi(b, m) + a * m + (l < b * m);
  *lo = l;
}

/* The distance to the nearest multiple of pi/2 from the fixed-point
 * quotient: the fraction past the quadrant bits, taken as 1 - f (its bits
 * complemented) when f >= 1/2, normalised so its leading bit is bit 63
 * (*shift is how far it moved), then times pi/2. */
static inline uint64_t big_magnitude(uint64_t hi, uint64_t lo, int* shift) {
  const uint64_t neg = (uint64_t)0 - ((hi >> 61) & 1);
  hi = (hi ^ neg) & 0x1fffffffffffffffu;
  lo ^= neg;
  const int k = clz64(hi) & 63;
  const uint64_t f = (hi << k) | (k ? lo >> (64 - k) : lo);
  *shift = k;
  return mul_hi(TRIG_PIO2_FIX, f);
}

/* v 2^-(scale + k) for an unsigned fixed-point v, the 2^-k applied to the
 * double's exponent field. */
static inline double fix_to_double(uint64_t v, double scale, int k) {
  return u2d(d2u((double)v * scale) - ((uint64_t)k << 52));
}

/* sin of the distance (as the fixed-point P from big_magnitude): its double
 * value, split exactly into its top 16 bits and the rest. The rest is
 * scaled by the same rule even when it is zero (P's low 48 bits all zero,
 * about one large argument in 2^48): the zero's bits less k << 52 wrap to
 * -2^(1025 - k) and that is added in, as macOS's libm does. P itself is at
 * least 2^62, so the whole value, the top part and the cosine's square are
 * never zero. */
static inline double big_sin(uint64_t p, int k) {
  const double r = fix_to_double(p, 0x1p-61, k);
  const double hi = fix_to_double(p & 0xffff000000000000u, 0x1p-61, k);
  const double lo = fix_to_double(p & 0x0000ffffffffffffu, 0x1p-61, k);
  return fma(r, sin_tail(r * r), lo) + hi;
}
/* cos of the distance: its square taken in fixed point. */
static inline double big_cos(uint64_t p, int k) {
  return cos_poly(fix_to_double(mul_hi(p, p), 0x1p-58, 2 * k));
}

double le_sin(double x) {
  if (x == 0.0) return x;
  if (x != x) return trig_quiet(x);
  const double ax = fabs(x);
  if (!(ax > TRIG_PI_4)) return sin_kernel(0.0, x);
  if (ax < TRIG_MID_MAX) {
    double hi, lo;
    const int64_t n = reduce_mid(x, &hi, &lo);
    const uint64_t sign = (uint64_t)(n & 2) << 62;
    return flip(n & 1 ? cos_kernel(hi, lo) : sin_kernel(hi, lo), sign);
  }
  if (ax == INFINITY) return u2d(TRIG_NAN);
  uint64_t yh, yl;
  int k;
  reduce_big(x, &yh, &yl);
  const uint64_t p = big_magnitude(yh, yl, &k);
  const uint64_t sign = (d2u(x) ^ yh) & 0x8000000000000000u;
  const int odd = (int)(((yh >> 62) ^ (yh >> 61)) & 1);
  return flip(odd ? big_cos(p, k) : big_sin(p, k), sign);
}

double le_cos(double x) {
  if (x != x) return u2d(d2u(trig_quiet(x)) & 0x7fffffffffffffffu);
  const double ax = fabs(x);
  if (!(ax > TRIG_PI_4)) return cos_kernel(ax, 0.0);
  if (ax < TRIG_MID_MAX) {
    double hi, lo;
    const int64_t n = reduce_mid(ax, &hi, &lo);
    const uint64_t sign = (uint64_t)((n ^ (n >> 1)) & 1) << 63;
    return flip(n & 1 ? sin_kernel(hi, lo) : cos_kernel(hi, lo), sign);
  }
  if (ax == INFINITY) return u2d(TRIG_NAN);
  uint64_t yh, yl;
  int k;
  reduce_big(ax, &yh, &yl);
  const uint64_t p = big_magnitude(yh, yl, &k);
  const uint64_t sign = (yh ^ (yh << 1)) & 0x8000000000000000u;
  const int odd = (int)(((yh >> 62) ^ (yh >> 61)) & 1);
  return flip(odd ? big_sin(p, k) : big_cos(p, k), sign);
}

void le_sincos(double x, double* s, double* c) {
  if (x == 0.0) {
    *s = x;
    *c = 1.0;
    return;
  }
  if (x != x) {
    *s = *c = trig_quiet(x);
    return;
  }
  const double ax = fabs(x);
  if (!(ax > TRIG_PI_4)) {
    *c = cos_kernel(x, 0.0);
    *s = sin_kernel(x, 0.0);
    return;
  }
  if (ax < TRIG_MID_MAX) {
    double hi, lo;
    const int64_t n = reduce_mid(x, &hi, &lo);
    if (n & 1) {
      const uint64_t sign = (uint64_t)((n ^ (n >> 1)) & 1) << 63;
      *c = flip(sin_kernel(hi, lo), sign);
      *s = flip(cos_kernel(hi, lo), sign ^ 0x8000000000000000u);
    } else {
      const uint64_t sign = (uint64_t)(n & 2) << 62;
      *c = flip(cos_kernel(hi, lo), sign);
      *s = flip(sin_kernel(hi, lo), sign);
    }
    return;
  }
  if (ax == INFINITY) {
    *s = *c = u2d(TRIG_NAN);
    return;
  }
  uint64_t yh, yl;
  int k;
  reduce_big(x, &yh, &yl);
  const uint64_t p = big_magnitude(yh, yl, &k);
  const uint64_t ssign = (d2u(x) ^ yh) & 0x8000000000000000u;
  const uint64_t csign = (yh ^ (yh << 1)) & 0x8000000000000000u;
  if (((yh >> 62) ^ (yh >> 61)) & 1) {
    *c = flip(big_sin(p, k), csign);
    *s = flip(big_cos(p, k), ssign);
  } else {
    *c = flip(big_cos(p, k), csign);
    *s = flip(big_sin(p, k), ssign);
  }
}

/* tan r = sin r / cos r, or -cos r / sin r a quadrant on, with both from
 * their polynomials on the reduced argument rounded to one double. */
static inline double tan_ratio(double r, int odd, uint64_t sign) {
  const double z = r * r;
  const double sn = flip(fma(r, sin_tail(z), r), sign);
  const double cs = cos_poly(z);
  return odd ? cs / sn : sn / cs;
}

double le_tan(double x) {
  if (x == 0.0) return x;
  if (x != x) return trig_quiet(x);
  const double ax = fabs(x);
  if (TRIG_PI_4 > ax) return tan_ratio(x, 0, 0);
  if (ax < TRIG_MID_MAX) {
    double hi, lo;
    const int64_t n = reduce_mid(x, &hi, &lo);
    return tan_ratio(hi + lo, (int)(n & 1), (uint64_t)(n & 1) << 63);
  }
  if (ax == INFINITY) return u2d(TRIG_NAN);
  uint64_t yh, yl;
  int k;
  reduce_big(x, &yh, &yl);
  const uint64_t p = big_magnitude(yh, yl, &k);
  const uint64_t sign = (d2u(x) ^ (yh << 1)) & 0x8000000000000000u;
  return tan_ratio(fix_to_double(p, 0x1p-61, k), (int)(((yh >> 62) ^ (yh >> 61)) & 1), sign);
}

/* ---- arctangent, arccosine and the hyperbolic functions ---- */

#define PI_HI 0x1.921fb54442d18p+1
#define PI_LO 0x1.1a62633145c07p-53

/* p[0] x^(n-1) + .. + p[n-1], by Horner's rule with fused steps */
static inline double horner(const double* p, int n, double x) {
  double s = fma(x, p[0], p[1]);
  for (int i = 2; i < n; ++i) s = fma(s, x, p[i]);
  return s;
}

/* ---- atan ---- */

/* atan x for x >= 0 (not NaN). Near 0 an odd polynomial; on (1/2, 2] one
 * polynomial per interval around its center; past 2, pi/2 - atan(1/x). */
static double atan_pos(double x) {
  if (x <= 0.5) {
    if (x <= 0x1.d12ed0af1a27fp-27) return x; /* atan x rounds to x */
    const double z = x * x;
    return fma(z * horner(kAtanSmall, 12, z), x, x);
  }
  const double* s;
  int n; /* the segment's length: minus its center, P, atan of the center */
  if (x <= 1.0) {
    if (x <= 0.75) s = kAtanSeg0, n = (int)(sizeof kAtanSeg0 / sizeof *s);
    else s = kAtanSeg1, n = (int)(sizeof kAtanSeg1 / sizeof *s);
  } else if (x <= 0x1.aaaaaaaaaaaabp+0) {
    if (x <= 0x1.5555555555555p+0) s = kAtanSeg2, n = (int)(sizeof kAtanSeg2 / sizeof *s);
    else s = kAtanSeg3, n = (int)(sizeof kAtanSeg3 / sizeof *s);
  } else if (x <= 2.0) {
    s = kAtanSeg4, n = (int)(sizeof kAtanSeg4 / sizeof *s);
  } else {
    if (x >= 0x1p53) return PIO2_HI; /* atan x rounds to pi/2 */
    const double r = 1.0 / x, z = r * r;
    const double a = fma(z * horner(kAtanLarge, 11, z), r, r);
    return (PIO2_LO - a) + PIO2_HI;
  }
  const double t = x + s[0];
  return fma(horner(s + 1, n - 2, t), t, s[n - 1]);
}

/* atan is odd, and each step above rounds the same for x and -x. */
double le_atan(double x) {
  if (x != x) return x + x;
  return x < 0.0 ? -atan_pos(-x) : atan_pos(x);
}

/* ---- acos ---- */

/* pi/2 - (x + x z P(z)), with the subtraction carried in two parts */
static double acos_mid(double x) {
  const double z = x * x;
  const double p = x * (z * horner(kAcosMid, 12, z));
  const double s = x + p;
  const double ds = (s - x) - p; /* s - (x + p) */
  const double t = PIO2_HI - s;
  const double dt = (PIO2_HI - t) - s;
  return t + ((ds + dt) + PIO2_LO);
}

/* sqrt(1 - x) as hi + lo: one Newton step on the rounded square root. */
static double acos_near_one(double x) {
  const double q = x * horner(kAcosPos, 11, x);
  const double t = 1.0 - x;
  const double r = 1.0 / sqrt(t);
  const double y = t * r;
  const double e = fma(r, t, -y);              /* t r - y, exactly */
  const double w = fma(r, e, fma(r, y, -1.0)); /* r r t - 1 */
  const double h = y * -0.5;
  const double c = h * w;
  const double hi = y + c;
  const double lo = e + (c + (y - hi));
  /* C + q as qh + ql */
  const double qh = q + 0x1.921fa926d2f24p+0;
  const double ql = (q + (0x1.921fa926d2f24p+0 - qh)) + 0x1.b4a23d0ecbb40p-59;
  return fma(hi, qh, fma(hi, ql, lo * qh));
}

double le_acos(double x) {
  if (x < -0.4) {
    if (x >= -0.6) return acos_mid(x);
    if (x <= -1.0) return x == -1.0 ? 0x1p-1022 + PI_HI : default_nan();
    const double h = sqrt(x + 1.0) * horner(kAcosNeg, 12, x);
    const double t = PI_HI - h;
    return t + (((PI_HI - t) - h) + PI_LO);
  }
  if (x <= 0.4) {
    if (fabs(x) <= 0x1.8d313198a2e03p-53) return 0x1p-1022 + PIO2_HI;
    const double z = x * x;
    return PIO2_HI - fma(z * horner(kAcosSmall, 10, z), x, x);
  }
  if (x <= 0.6) return acos_mid(x);
  if (x >= 1.0) return x == 1.0 ? 0.0 : default_nan();
  return acos_near_one(x); /* a NaN goes this way too and comes back quiet */
}

/* ---- sinh, cosh, tanh: e^a from 2^(k/128) 2^r ---- */

#define INV_LN2 0x1.71547652b82fep+0
#define INV_LN2_LO 0x1.777d0ffda0d24p-56

/* a / ln 2 = k / 128 + r + lo: k an integer (a / ln 2 rounded once, then
 * cut toward zero at 1/128), r what is left of the rounded quotient, lo the
 * quotient's rounding error and the tail of 1/ln 2. */
typedef struct { int64_t k; double r, lo; } exp_split;
static inline exp_split exp_split_of(double a) {
  exp_split s;
  const double y = a * INV_LN2;
  s.k = (int64_t)(y * 128.0);
  s.r = y - (double)s.k * 0x1p-7;
  s.lo = fma(a, INV_LN2_LO, -fma(-a, INV_LN2, y));
  return s;
}

/* 2^(r + d) - 1 for small r, d the table tail and the split's low part:
 * the factored polynomial takes r + d outside and r inside its factors. */
static inline double exp_poly(double r, double rd) {
  const double* c = kExpPoly;
  const double q1 = fma(rd, r + c[0], c[2]);
  const double q2 = fma(rd, r + c[1], c[3]);
  return ((rd * c[4]) * q1) * q2;
}

/* b scaled by 2^n, on its bits (no overflow or underflow here) */
static inline double scale_bits(double b, int64_t n) { return u2d(d2u(b) + ((uint64_t)n << 52)); }

/* e^a / 2 and e^-a / 2 for ln(2)/2 <= a < 21, each as E (1 + p) */
typedef struct { double e, p, f, q; } exp_pair;
static inline exp_pair exp_both(double a) {
  const exp_split s = exp_split_of(a);
  const int64_t j = s.k & 127, n = s.k >> 7;
  const double rn = 0x1p-7 - s.r; /* -a / ln 2 = -(n + 1) + (127 - j) / 128 + rn - lo */
  exp_pair o;
  o.p = exp_poly(s.r, s.r + (kExp2HiLo[j][1] + s.lo));
  o.q = exp_poly(rn, rn + (kExp2HiLo[127 - j][1] - s.lo));
  o.e = scale_bits(kExp2HiLo[j][0], n - 1);
  o.f = scale_bits(kExp2HiLo[127 - j][0], -(n + 2));
  return o;
}

/* e^a / 2 for 21 <= a < 710.48 */
static inline double exp_half(double a) {
  const exp_split s = exp_split_of(a);
  const int64_t j = s.k & 127;
  const double hi = kExp2HiLo[j][0];
  const double p = exp_poly(s.r, s.r + (kExp2HiLo[j][1] + s.lo));
  return fma(p, hi, hi) * u2d(0x3fe0000000000000ull + ((uint64_t)(s.k >> 7) << 52));
}

double le_sinh(double x) {
  const double a = fabs(x);
  if (a >= 21.0) {
    if (a >= 0x1.633ce8fb9f87ep+9) return x * 0x1.fffffffffffffp+1023;
    return copysign(exp_half(a), x);
  }
  if (x != x) return x * 0x1.fffffffffffffp+1023;
  if (a < 0x1.62e42p-2) {
    if (a < 0x1p-27) return fma(x, 0x1p55, x) * 0x1p-55;
    const double z = x * x;
    return fma(x * z, horner(kSinhSmall, 6, z), x);
  }
  const exp_pair o = exp_both(a);
  /* E (1 + p) - F (1 + q) */
  const double d = o.e - o.f;
  const double err = fma(-o.e, o.p, fma(o.f, o.q, (d - o.e) + o.f));
  return copysign(d - err, x);
}

double le_cosh(double x) {
  const double a = fabs(x);
  if (a >= 21.0) {
    if (a >= 0x1.633ce8fb9f87ep+9) return a * 0x1.fffffffffffffp+1023;
    return exp_half(a);
  }
  if (a != a) return a * 0x1.fffffffffffffp+1023;
  if (a < 0x1.62e42p-2) {
    if (a < 0x1p-30) return fma(a, a, 2.0) * 0.5;
    const double z = a * a;
    const double* c = kCoshSmall;
    double s = fma(z, c[0], c[1]);
    s = fma(z, s, c[2]);
    s = fma(z, s, c[3]);
    s = fma(z, s, c[4]);
    return fma(a, fma(a, z * s, a * c[5]), 1.0);
  }
  const exp_pair o = exp_both(a);
  /* E (1 + p) + F (1 + q) */
  const double d = o.e + o.f;
  const double err = fma(o.e, o.p, fma(o.f, o.q, -((d - o.e) - o.f)));
  return d + err;
}

double le_tanh(double x) {
  const double a = fabs(x);
  if (a >= 0x1.30fc1931f09cap+4) {
    if (a == (double)INFINITY) return copysign(1.0, x);
    return copysign(1.0, x) - copysign(0x1p-55, x); /* 1, rounded from below */
  }
  if (a != a) return x + x;
  if (a >= 2.0) {
    /* u = 2 e^(-2a), then tanh a = 1 - u / (1 + u / 2) as a polynomial in u */
    const double t = -(a + a);
    const exp_split s = exp_split_of(t);
    const int64_t j = s.k & 127;
    const double hi = kExp2HiLo[j][0];
    const double p = exp_poly(s.r, s.r + (kExp2HiLo[j][1] + s.lo));
    const double u = scale_bits(fma(p, hi, hi), (s.k >> 7) + 1);
    const double* c = kTanhExp;
    double v = fma(u, c[0], c[1]);
    for (int i = 2; i < 8; ++i) v = fma(u, v, c[i]);
    return copysign(v, x);
  }
  if (a >= 0.125) {
    const int64_t k = (int64_t)(a * 4.0);
    const double r = a - ((double)k * 0.25 + 0.125);
    const double* c = kTanhMid[k];
    const double f0 = fma(r, r + c[0], c[6]), f1 = fma(r, r + c[1], c[7]);
    const double f2 = fma(r, r + c[2], c[8]), f3 = fma(r, r + c[3], c[9]);
    const double f4 = fma(r, r + c[4], c[10]), f5 = fma(r, r + c[5], c[11]);
    const double f6 = fma(r, c[12], c[13]);
    const double prod = ((f0 * f1) * (f2 * f3)) * ((f4 * f5) * f6);
    /* the linear term c15 + c14 a, with a split in two so c14 a is exact */
    const double ah = u2d(d2u(a) & 0xffffffff00000000ull), al = a - ah;
    return copysign(fma(al, c[14], prod) + fma(ah, c[14], c[15]), x);
  }
  if (a >= 0x1p-27) {
    const double z = x * x;
    const double* c = kTanhSmall;
    const double f0 = fma(z, z + c[0], c[4]), f1 = fma(z, z + c[1], c[5]);
    const double f2 = fma(z, z + c[2], c[6]), f3 = fma(z, z + c[3], c[7]);
    const double prod = (f0 * f1) * (f2 * f3);
    return fma((x * z) * c[8], prod, x);
  }
  return fma(x, 0x1p55, x) * 0x1p-55;
}

/* ---- x^y ---- */

/* x itself, a NaN quieted (as quietf) */
static inline double pow_quiet(double x) { return x != x ? x + x : x; }

/* Whether |y| (finite) is an integer, and whether it is odd. Every double
 * of magnitude 2^53 or more is an even integer. */
static int pow_int_kind(double y, int* odd) {
  double a = fabs(y);
  if (a < 1.0) return 0;
  if (a > 0x1p53) a = 0x1p53;
  if (trunc(a) != a) return 0;
  *odd = (int)((int64_t)a & 1);
  return 1;
}

/* One step of a Horner sum in double-double: (a_hi + a_lo)(z + zl) + (c_hi
 * + c_lo), the result's high part returned and its low part in *lo. */
static inline double dd_step(double a_hi, double a_lo, double z, double zl, double c_hi, double c_lo,
                             double* lo) {
  const double s = fma(a_hi, z, c_hi);
  const double l = fma(a_lo, z, c_lo);
  const double err = fma(a_hi, z, -(s - c_hi));
  *lo = err + fma(a_hi, zl, l);
  return s;
}

/* log2 x as hi + lo for x > 0 given as bits ix (a normal double's, or a
 * subnormal's scaled bits with the exponent taken back in the integer),
 * ix's mantissa not zero. x = 2^k m with m near 1/R_i, z + zl = R_i m - 1
 * exactly, and log2(1 + z) = z (c1 + z (c2 + z c3)) in double-double plus
 * z^4 times a degree-4 polynomial in double. */
static double pow_log2(uint64_t ix, double* lo) {
  const double k = (double)((int64_t)(ix + 0xc018100000000000ull) >> 52);
  const uint64_t mant = ix & 0xfffffffffffffull;
  const int i = (int)((mant + (1ull << 44)) >> 45);
  const double R = u2d((uint64_t)kPowRcp[i] << 32);
  const double m = u2d(mant | 0x3ff0000000000000ull);
  const double mh = u2d(d2u(m) & 0xffffffffffe00000ull);
  const double p = R * m;
  const double z = p - 1.0;
  const double zl = fma(R, m - mh, fma(R, mh, -p));
  double q = fma(z, -0x1.714b312ffc98ep-3, 0x1.a619f928980a6p-3);
  q = fma(z, q, -0x1.ec709dd391af8p-3);
  q = fma(z, q, 0x1.2776c50e28d61p-2);
  q = fma(z, q, -0x1.71547652b82c7p-2);
  const double z2 = z * z;
  q = (z2 * z2) * q;
  double l2, l1, l0;
  const double s2 = dd_step(0x1.ec709dc3a0400p-2, 0x1.746f307c00c8ep-58, z, zl, -0x1.71547652b82fep-1,
                            -0x1.77aa5cbc36d0fp-57, &l2);
  const double s1 = dd_step(s2, l2, z, zl, 0x1.71547652b82fep+0, 0x1.777cbae0ed1aap-56, &l1);
  const double s0 = s1 * z;
  l0 = fma(s1, z, -s0) + fma(s1, zl, l1 * z);
  const double th = u2d(kPowLog[2 * i]);
  /* the sum's high part with its last bit cleared, and what it leaves */
  const double hi = u2d(d2u(((k + th) + s0) + q) & ~1ull);
  const double rest = (((k - hi) + th) + s0) + q;
  *lo = (u2d(kPowLog[2 * i + 1]) + rest) + l0;
  return hi;
}

/* 2^(t/128) for t = th + tl (|th| within the range below), times the sign
 * bit `sign`: t = n + r with n = floor(th), 2^(n/128) from the table's h_j
 * (2^((j + c_j)/128) exactly) and 2^(n >> 7), and 2^((r + tl - c_j)/128) - 1
 * a degree-5 polynomial. The power of two is applied in two halves so a
 * subnormal result is rounded once. */
static double pow_exp2_128(double th, double tl, uint64_t sign) {
  if (th > 131200.0) return u2d(sign | 0x7ff0000000000000ull);
  if (th < -137600.0) return u2d(sign);
  const double f = floor(th);
  const int64_t n = (int64_t)f;
  const double r = th - f;
  const int j = (int)(n & 127);
  const double rc = (tl - u2d(kPowExp[2 * j + 1])) + r;
  double q = fma(r, 0x1.5e52272171bcdp-45, 0x1.3b2a8abdac87bp-35);
  q = fma(r, q, 0x1.c6b08d783107ap-26);
  q = fma(rc, q, 0x1.ebfbdff82bda7p-17);
  q = fma(rc, q, 0x1.62e42fefa39efp-8);
  q = rc * q;
  const uint64_t e1 = ((uint64_t)n << 44) & 0xfff0000000000000ull;
  const uint64_t e2 = ((((uint64_t)n << 45) & 0xfff0000000000000ull) - e1) + 0x3ff0000000000000ull;
  double a = u2d(kPowExp[2 * j] + (e1 ^ sign));
  a = fma(a, q, a);
  return a * u2d(e2);
}

/* x^y for x > 0 given as bits ix (see pow_log2), y finite and not zero */
static double pow_core(uint64_t ix, double y, uint64_t sign) {
  if ((ix & 0xfffffffffffffull) == 0) {
    /* a power of two: 128 log2 x is an integer */
    if (ix == 0x3ff0000000000000ull) return u2d(sign | 0x3ff0000000000000ull);
    const double v = (double)(int64_t)(ix - 0x3ff0000000000000ull) * 0x1p-45;
    const double th = v * y;
    return pow_exp2_128(th, fma(v, y, -th), sign);
  }
  double lo;
  const double hi = pow_log2(ix, &lo);
  const double y128 = y * 128.0;
  const double th = y128 * hi;
  return pow_exp2_128(th, fma(y128, lo, fma(y128, hi, -th)), sign);
}

double le_pow(double x, double y) {
  const uint64_t ux = d2u(x), uy = d2u(y);
  if (ux - 0x0010000000000000ull < 0x7fe0000000000000ull &&
      uy - 0x3be0000000000000ull <= 0x0810000000000000ull)
    return pow_core(ux, y, 0); /* x positive normal, y in [2^-65, 2^64] */
  const uint64_t ax = ux & 0x7fffffffffffffffull, ay = uy & 0x7fffffffffffffffull;
  if (ux == 0x3ff0000000000000ull) return x;
  if (uy == 0x3ff0000000000000ull) return pow_quiet(x);
  if (ay == 0) return 1.0;
  if (ay > 0x7ff0000000000000ull) return y + y;
  if (ay == 0x7ff0000000000000ull) {
    /* y = +-inf */
    if (ax == 0) return (uy >> 63) ? INFINITY : 0.0;
    if (ax > 0x7ff0000000000000ull) return x + x;
    if (ax == 0x3ff0000000000000ull) return 1.0;
    return ((ax < 0x3ff0000000000000ull) != (uy >> 63)) ? 0.0 : INFINITY;
  }
  if (ax > 0x7ff0000000000000ull) return x + x;
  int odd = 0;
  if (ax == 0 || ax == 0x7ff0000000000000ull) {
    const double a = pow_int_kind(y, &odd) && odd ? x : fabs(x);
    return (uy >> 63) ? 1.0 / a : a;
  }
  uint64_t sign = 0;
  if (ux >> 63) {
    if (!pow_int_kind(y, &odd)) return u2d(0x7ff8000000000000ull);
    if (odd) sign = 0x8000000000000000ull;
  }
  const double ay_d = fabs(y), ax_d = fabs(x);
  if (ay_d > 0x1p64) {
    if (ax_d == 1.0) return u2d(sign | 0x3ff0000000000000ull);
    /* overflow when |x| > 1 and y > 0 or |x| < 1 and y < 0 */
    return ((ax_d > 1.0) != (y < 0.0)) ? u2d(sign | 0x7ff0000000000000ull) : u2d(sign);
  }
  if (ay_d < 0x1p-65) return u2d(sign | 0x3ff0000000000000ull);
  uint64_t bits = ax;
  if (ax < 0x0010000000000000ull) /* subnormal: 1 + x 2^1022 - 1 scales it exactly */
    bits = d2u(u2d(ax | 0x3ff0000000000000ull) - 1.0) - (1022ull << 52);
  return pow_core(bits, y, sign);
}
