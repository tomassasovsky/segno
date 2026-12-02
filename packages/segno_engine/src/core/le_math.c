/*
 * le_math.c — the math functions the instrument devices call (le_math.h).
 */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE /* exp10, exp10f, sincos, sincosf in glibc */
#endif

#include "le_math.h"

#include <math.h>

float le_exp10f(float x) {
#if defined(__APPLE__)
  return __exp10f(x);
#elif defined(__GLIBC__)
  return exp10f(x);
#else
  return powf(10.0f, x);
#endif
}

double le_exp10(double x) {
#if defined(__APPLE__)
  return __exp10(x);
#elif defined(__GLIBC__)
  return exp10(x);
#else
  return pow(10.0, x);
#endif
}

void le_sincosf(float x, float* s, float* c) {
#if defined(__APPLE__)
  const struct __float2 r = __sincosf_stret(x);
  *s = r.__sinval;
  *c = r.__cosval;
#elif defined(__GLIBC__)
  sincosf(x, s, c);
#else
  *s = sinf(x);
  *c = cosf(x);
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
