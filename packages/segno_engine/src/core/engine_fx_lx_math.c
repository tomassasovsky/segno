/* See engine_fx_lx_math.h. Every multiply-add below is written as fma()
 * where the routine fuses it and as a plain expression where it does not,
 * so the compiler must not contract the rest. */
#include "engine_fx_lx_math.h"

#include <math.h>
#include <stdint.h>
#include <string.h>

#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* The routines' tables as IEEE double bit patterns. */

/* Quadrant signs, the reduction constants (2^24 / (pi/2) and pi/2), then
 * two sets of cosine and sine coefficients: the second for the quadrants
 * where the signs flip. */
static const uint64_t k_sincos[28] = {
    UINT64_C(0x3ff0000000000000), UINT64_C(0xbff0000000000000), UINT64_C(0xbff0000000000000),
    UINT64_C(0x3ff0000000000000), UINT64_C(0x41645f306dc9c883), UINT64_C(0x3ff921fb54442d18),
    UINT64_C(0x3ff0000000000000), UINT64_C(0xbfdffffffd0c621c), UINT64_C(0x3fa55553e1068f19),
    UINT64_C(0xbf56c087e89a359d), UINT64_C(0x3ef99343027bf8c3), UINT64_C(0xbfc555545995a603),
    UINT64_C(0x3f81107605230bc4), UINT64_C(0xbf2994eb3774cf24), UINT64_C(0x3ff0000000000000),
    UINT64_C(0xbff0000000000000), UINT64_C(0xbff0000000000000), UINT64_C(0x3ff0000000000000),
    UINT64_C(0x41645f306dc9c883), UINT64_C(0x3ff921fb54442d18), UINT64_C(0xbff0000000000000),
    UINT64_C(0x3fdffffffd0c621c), UINT64_C(0xbfa55553e1068f19), UINT64_C(0x3f56c087e89a359d),
    UINT64_C(0xbef99343027bf8c3), UINT64_C(0xbfc555545995a603), UINT64_C(0x3f81107605230bc4),
    UINT64_C(0xbf2994eb3774cf24)
};

/* 2^(i/32) for i = 0..31, the rounding shift, 32 / ln 2, then the
 * polynomial. */
static const uint64_t k_exp[41] = {
    UINT64_C(0x3ff0000000000000), UINT64_C(0x3fefd9b0d3158574), UINT64_C(0x3fefb5586cf9890f),
    UINT64_C(0x3fef9301d0125b51), UINT64_C(0x3fef72b83c7d517b), UINT64_C(0x3fef54873168b9aa),
    UINT64_C(0x3fef387a6e756238), UINT64_C(0x3fef1e9df51fdee1), UINT64_C(0x3fef06fe0a31b715),
    UINT64_C(0x3feef1a7373aa9cb), UINT64_C(0x3feedea64c123422), UINT64_C(0x3feece086061892d),
    UINT64_C(0x3feebfdad5362a27), UINT64_C(0x3feeb42b569d4f82), UINT64_C(0x3feeab07dd485429),
    UINT64_C(0x3feea47eb03a5585), UINT64_C(0x3feea09e667f3bcd), UINT64_C(0x3fee9f75e8ec5f74),
    UINT64_C(0x3feea11473eb0187), UINT64_C(0x3feea589994cce13), UINT64_C(0x3feeace5422aa0db),
    UINT64_C(0x3feeb737b0cdc5e5), UINT64_C(0x3feec49182a3f090), UINT64_C(0x3feed503b23e255d),
    UINT64_C(0x3feee89f995ad3ad), UINT64_C(0x3feeff76f2fb5e47), UINT64_C(0x3fef199bdd85529c),
    UINT64_C(0x3fef3720dcef9069), UINT64_C(0x3fef5818dcfba487), UINT64_C(0x3fef7c97337b9b5f),
    UINT64_C(0x3fefa4afa2a490da), UINT64_C(0x3fefd0765b6e4540), UINT64_C(0x42e8000000000000),
    UINT64_C(0x3fac6af84b912394), UINT64_C(0x3fcebfce50fac4f3), UINT64_C(0x3fe62e42ff0c52d6),
    UINT64_C(0x4338000000000000), UINT64_C(0x40471547652b82fe), UINT64_C(0x3ebc6af84b912394),
    UINT64_C(0x3f2ebfce50fac4f3), UINT64_C(0x3f962e42ff0c52d6)
};

/* 16 pairs {1/c, log c} for the reduction, ln 2, then the polynomial. */
static const uint64_t k_log[36] = {
    UINT64_C(0x3ff661ec79f8f3be), UINT64_C(0xbfd57bf7808caade), UINT64_C(0x3ff571ed4aaf883d),
    UINT64_C(0xbfd2bef0a7c06ddb), UINT64_C(0x3ff49539f0f010b0), UINT64_C(0xbfd01eae7f513a67),
    UINT64_C(0x3ff3c995b0b80385), UINT64_C(0xbfcb31d8a68224e9), UINT64_C(0x3ff30d190c8864a5),
    UINT64_C(0xbfc6574f0ac07758), UINT64_C(0x3ff25e227b0b8ea0), UINT64_C(0xbfc1aa2bc79c8100),
    UINT64_C(0x3ff1bb4a4a1a343f), UINT64_C(0xbfba4e76ce8c0e5e), UINT64_C(0x3ff12358f08ae5ba),
    UINT64_C(0xbfb1973c5a611ccc), UINT64_C(0x3ff0953f419900a7), UINT64_C(0xbfa252f438e10c1e),
    UINT64_C(0x3ff0000000000000), UINT64_C(0x0000000000000000), UINT64_C(0x3fee608cfd9a47ac),
    UINT64_C(0x3faaa5aa5df25984), UINT64_C(0x3feca4b31f026aa0), UINT64_C(0x3fbc5e53aa362eb4),
    UINT64_C(0x3feb2036576afce6), UINT64_C(0x3fc526e57720db08), UINT64_C(0x3fe9c2d163a1aa2d),
    UINT64_C(0x3fcbc2860d224770), UINT64_C(0x3fe886e6037841ed), UINT64_C(0x3fd1058bc8a07ee1),
    UINT64_C(0x3fe767dcf5534862), UINT64_C(0x3fd4043057b6ee09), UINT64_C(0x3fe62e42fefa39ef),
    UINT64_C(0xbfd00ea348b88334), UINT64_C(0x3fd5575b0be00b6a), UINT64_C(0xbfdffffef20a4123)
};

static double entry(const uint64_t* t, int i) {
  double d;
  memcpy(&d, &t[i], sizeof d);
  return d;
}

static uint32_t float_bits(float x) {
  uint32_t u;
  memcpy(&u, &x, sizeof u);
  return u;
}

float le_lx_expf(float x) {
  /* |x| >= 2^5 * 4 (the routine's slow path) or NaN */
  if (((float_bits(x) >> 20) & 0x7ff) > 1066) return expf(x);
  const double shift = entry(k_exp, 36), inv_ln2 = entry(k_exp, 37);
  const double xd = (double)x;
  const double kd = fma(inv_ln2, xd, shift);
  uint64_t kb;
  memcpy(&kb, &kd, sizeof kb);
  const uint32_t ki = (uint32_t)kb;
  const double k = kd - shift;
  const double r = fma(inv_ln2, xd, -k);
  uint64_t sb = k_exp[ki & 31];
  sb += (uint64_t)(ki << 15) << 32;
  double s;
  memcpy(&s, &sb, sizeof s);
  const double z = fma(entry(k_exp, 38), r, entry(k_exp, 39));
  double y = fma(entry(k_exp, 40), r, 1.0);
  const double r2 = r * r;
  y = fma(z, r2, y);
  return (float)(y * s);
}

float le_lx_logf(float x) {
  uint32_t ix = float_bits(x);
  if (ix == 0x3f800000u) return 0.0f;
  if (ix - 0x00800000u >= 0x7f000000u) {
    /* zero, negative, infinite or NaN */
    if (ix == 0x7f800000u || (ix << 1) == 0 || (ix >> 31) || (ix << 1) >= 0xff000000u) return logf(x);
    /* subnormal: normalised, the exponent taken back by 23 */
    ix = float_bits(x * 8388608.0f) - (23u << 23);
  }
  const uint32_t tmp = ix - 0x3f330000u;
  const int i = (int)((tmp >> 19) & 15);
  const int k = (int32_t)tmp >> 23;
  const uint32_t iz = ix - ((tmp >> 23) << 23);
  float z;
  memcpy(&z, &iz, sizeof z);
  const double inv_c = entry(k_log, 2 * i), log_c = entry(k_log, 2 * i + 1);
  const double r = fma(inv_c, (double)z, -1.0);
  const double y0 = fma((double)k, entry(k_log, 32), log_c);
  double y = fma(entry(k_log, 34), r, entry(k_log, 35));
  const double r2 = r * r;
  double t = r + y0;
  y = fma(entry(k_log, 33), r2, y);
  t = fma(r2, y, t);
  return (float)t;
}

/* The argument reduced by pi/2, and its quadrant. |x| < 120. */
static int quadrant(double x, double* xr) {
  const double r = x * entry(k_sincos, 4);
  const int32_t ri = (int32_t)r;
  const int32_t n = (int32_t)((uint32_t)ri + 0x800000u) >> 24;
  *xr = fma(-(double)n, entry(k_sincos, 5), x);
  return n;
}

/* sin of the reduced argument for an even quadrant, cos for an odd one;
 * [p] picks the coefficient set. */
static float sin_or_cos(double x, double x2, int p, int n) {
  const uint64_t* P = k_sincos;
  if ((n & 1) == 0) {
    const double x3 = x2 * x;
    const double t = fma(entry(P, p + 13), x2, entry(P, p + 12));
    const double x5 = x2 * x3;
    double y = fma(entry(P, p + 11), x3, x);
    y = fma(t, x5, y);
    return (float)y;
  }
  const double x4 = x2 * x2;
  const double t = fma(x2, entry(P, p + 10), entry(P, p + 9));
  double y = fma(x2, entry(P, p + 7), entry(P, p + 6));
  const double x6 = x2 * x4;
  y = fma(x4, entry(P, p + 8), y);
  y = fma(t, x6, y);
  return (float)y;
}

/* Exponent field of |x| at or above 1070: 2^47 and up. */
static int trig_out_of_range(float x) {
  return ((float_bits(x) >> 20) & 0x7ff) > 1070;
}

float le_lx_sinf(float xf) {
  const uint32_t top = (float_bits(xf) >> 20) & 0x7ff;
  const double x = (double)xf;
  if (top < 1012) {
    if (top < 920) return xf;
    return sin_or_cos(x, x * x, 0, 0);
  }
  if (trig_out_of_range(xf) || fabsf(xf) >= 120.0f) return sinf(xf);
  double xr;
  const int n = quadrant(x, &xr);
  return sin_or_cos(entry(k_sincos, n & 3) * xr, xr * xr, (n & 2) ? 14 : 0,
                    n);
}

float le_lx_cosf(float xf) {
  const uint32_t top = (float_bits(xf) >> 20) & 0x7ff;
  const double x = (double)xf;
  if (top < 1012) {
    if (top < 920) return 1.0f;
    return sin_or_cos(x, x * x, 0, 1);
  }
  if (trig_out_of_range(xf) || fabsf(xf) >= 120.0f) return cosf(xf);
  double xr;
  const int n = quadrant(x, &xr);
  return sin_or_cos(entry(k_sincos, n & 3) * xr, xr * xr, (n & 2) ? 14 : 0,
                    n ^ 1);
}

void le_lx_sincosf(float xf, float* sp, float* cp) {
  const uint32_t top = (float_bits(xf) >> 20) & 0x7ff;
  double x = (double)xf, x2;
  int n = 0, p = 0;
  if (top < 1012) {
    if (top < 920) {
      *sp = xf;
      *cp = 1.0f;
      return;
    }
    x2 = x * x;
  } else {
    if (trig_out_of_range(xf) || fabsf(xf) >= 120.0f) {
      *sp = sinf(xf);
      *cp = cosf(xf);
      return;
    }
    double xr;
    n = quadrant(x, &xr);
    p = (n & 2) ? 14 : 0;
    x2 = xr * xr;
    x = entry(k_sincos, n & 3) * xr;
  }
  const uint64_t* P = k_sincos;
  const double x3 = x2 * x;
  const double x4 = x2 * x2;
  const double tc = fma(entry(P, p + 10), x2, entry(P, p + 9));
  double y = fma(entry(P, p + 11), x3, x);
  const double ts = fma(entry(P, p + 13), x2, entry(P, p + 12));
  double c = fma(entry(P, p + 7), x2, entry(P, p + 6));
  const double x5 = x2 * x3;
  const double x6 = x2 * x4;
  y = fma(ts, x5, y);
  c = fma(entry(P, p + 8), x4, c);
  const float s = (float)y;
  c = fma(tc, x6, c);
  const float cc = (float)c;
  if (n & 1) {
    *sp = cc;
    *cp = s;
  } else {
    *sp = s;
    *cp = cc;
  }
}
