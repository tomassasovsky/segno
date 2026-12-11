/* expf, logf, sinf, cosf and sincosf with the Looper X's own rounding
 * (glibc 2.36's single-precision routines, which evaluate in double with
 * fused multiply-adds). The platform's libm rounds some arguments the other
 * way, and the pitch effects (engine_fx_lx_tune.c, engine_fx_lx_whammy.c)
 * feed these results back into their state, so one ulp grows into an
 * audible difference. Each covers the argument range the effects use and
 * falls back to the platform's routine outside it. */
#ifndef ENGINE_FX_LX_MATH_H
#define ENGINE_FX_LX_MATH_H

float le_lx_expf(float x);
float le_lx_logf(float x);
float le_lx_sinf(float x);
float le_lx_cosf(float x);
void le_lx_sincosf(float x, float* s, float* c);

#endif
