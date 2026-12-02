/*
 * le_math.h — the math functions the instrument devices call (SEG-109).
 *
 * The devices reproduce Live's instruments sample for sample, and Live runs
 * on macOS, so a device's result depends on the exact value each math
 * function returns, last bit included. The devices call these functions
 * instead of the C library's, so that every compiler calls the same one:
 * Apple clang turns pow(10, x) into exp10 and fuses a sine and a cosine of
 * one argument into one sincos call, and other compilers keep the calls as
 * written. A device writes le_exp10 where it computes 10^x and le_sincos
 * where it takes the sine and cosine of one argument.
 */
#ifndef SEGNO_LE_MATH_H
#define SEGNO_LE_MATH_H

#ifdef __cplusplus
extern "C" {
#endif

/* 10^x */
float le_exp10f(float x);
double le_exp10(double x);
/* the sine and the cosine of x, from one call */
void le_sincosf(float x, float* s, float* c);
void le_sincos(double x, double* s, double* c);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_LE_MATH_H */
