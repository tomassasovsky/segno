/*
 * le_math.h — the math functions the instrument devices call (SEG-109).
 *
 * The devices reproduce Live's instruments sample for sample, and Live runs
 * on macOS, so a device's result depends on the exact value each math
 * function returns, last bit included. These are Segno's own, written to
 * return what macOS's libm returns on every input tested, so a device
 * renders the same samples on every platform (the pedal's glibc differs
 * from it by one unit in the last place on some inputs of every one).
 *
 * The devices call them by name, so that every compiler calls the same
 * function: Apple clang turns pow(10, x) into exp10 and fuses a sine and a
 * cosine of one argument into one sincos call, and other compilers keep
 * the calls as written. A device writes le_exp10 where it computes 10^x
 * and le_sincos where it takes the sine and cosine of one argument.
 * Pure functions: no state, no allocation, real-time safe.
 */
#ifndef SEGNO_LE_MATH_H
#define SEGNO_LE_MATH_H

#ifdef __cplusplus
extern "C" {
#endif

/* ---- float ---- */
float le_expf(float x);
float le_exp2f(float x);
float le_exp10f(float x); /* 10^x */
float le_expm1f(float x); /* e^x - 1 */
float le_logf(float x);
float le_log2f(float x);
float le_log10f(float x);
float le_sinf(float x);
float le_cosf(float x);
/* the sine and the cosine of x from one call (its values can differ from
 * le_sinf's and le_cosf's in the last place) */
void le_sincosf(float x, float* s, float* c);
float le_tanf(float x);
float le_tanhf(float x);
float le_sinhf(float x);
float le_atanf(float x);
float le_atan2f(float y, float x);
float le_powf(float x, float y);

/* ---- double ---- */
double le_exp(double x);
double le_exp10(double x); /* 10^x */
double le_log(double x);
double le_log2(double x);
double le_log10(double x);
double le_cbrt(double x);
double le_sin(double x);
double le_cos(double x);
/* the sine and the cosine of x from one call */
void le_sincos(double x, double* s, double* c);
double le_tan(double x);
double le_atan(double x);
double le_acos(double x);
double le_sinh(double x);
double le_cosh(double x);
double le_tanh(double x);
double le_pow(double x, double y);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_LE_MATH_H */
