/*
 * engine_fx_simd.h — four-lane float and integer vectors for the effect
 * kernels (#1755) and the instruments' (SEG-109).
 *
 * GCC and clang vector extensions, so one source runs as NEON on the
 * console and as SSE on an x86 host. A kernel uses them where it runs the
 * same arithmetic on several independent lines, lanes or taps at once: each
 * lane does what the scalar code did for its element, in the same order.
 * Where an expression has two products feeding one sum, the compilers
 * need not fuse the same one in vector code as in the scalar (GCC fuses the
 * other in b x - a y), so the product the scalar code rounds on its own is
 * spelled out with LE_ROUNDED. bench_fx_equiv checks every kind is
 * bit-identical.
 */
#ifndef SEGNO_ENGINE_FX_SIMD_H
#define SEGNO_ENGINE_FX_SIMD_H

#include <float.h>
#include <math.h>
#include <stdint.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#endif

typedef float le_f4 __attribute__((vector_size(16)));
typedef uint32_t le_u4 __attribute__((vector_size(16)));
typedef int32_t le_s4 __attribute__((vector_size(16)));
typedef double le_d2 __attribute__((vector_size(16)));
typedef double le_d4 __attribute__((vector_size(32))); /* two registers */
typedef int64_t le_l2 __attribute__((vector_size(16)));
/* The same, at any float's alignment: what the loads and stores go
 * through. A vector of floats aliases floats only, so a store through one
 * does not make the compiler reload a kernel's other fields. */
typedef float le_f4_at __attribute__((vector_size(16), aligned(4)));
typedef uint32_t le_u4_at __attribute__((vector_size(16), aligned(4)));

static inline le_f4 le_f4_load(const float* p) { return *(const le_f4_at*)p; }

static inline void le_f4_store(float* p, le_f4 v) { *(le_f4_at*)p = v; }

static inline le_u4 le_u4_load(const uint32_t* p) {
  return *(const le_u4_at*)p;
}

static inline void le_u4_store(uint32_t* p, le_u4 v) { *(le_u4_at*)p = v; }

static inline le_f4 le_f4_set1(float x) { return (le_f4){x, x, x, x}; }

static inline le_u4 le_u4_set1(uint32_t x) { return (le_u4){x, x, x, x}; }

static inline le_d2 le_d2_set1(double x) { return (le_d2){x, x}; }

static inline le_d4 le_d4_set1(double x) { return (le_d4){x, x, x, x}; }

static inline le_d4 le_d4_of(le_f4 v) { return __builtin_convertvector(v, le_d4); }

/* Each lane rounded to float, as a (float) cast rounds it. */
static inline le_f4 le_f4_of(le_d4 v) { return __builtin_convertvector(v, le_f4); }

/* [v] where [m] is all ones, 0 where it is 0. */
static inline le_f4 le_f4_keep(le_f4 v, le_u4 m) {
  return (le_f4)((le_u4)v & m);
}

/* [a] where [m] is all ones, [b] where it is 0. */
static inline le_f4 le_f4_pick(le_u4 m, le_f4 a, le_f4 b) {
  return (le_f4)(((le_u4)a & m) | ((le_u4)b & ~m));
}

static inline le_l2 le_l2_set1(int64_t x) { return (le_l2){x, x}; }

static inline le_d2 le_d2_pick(le_l2 m, le_d2 a, le_d2 b) {
  return (le_d2)(((le_l2)a & m) | ((le_l2)b & ~m));
}

static inline int le_u4_any(le_u4 m) {
#if defined(__aarch64__)
  return vmaxvq_u32((uint32x4_t)m) != 0;
#else
  return (m[0] | m[1] | m[2] | m[3]) != 0;
#endif
}

static inline le_f4 le_f4_abs(le_f4 x) { return (le_f4)((le_u4)x & le_u4_set1(0x7FFFFFFFu)); }

/* [m] with the sign of [s]. */
static inline le_f4 le_f4_copysign(le_f4 m, le_f4 s) {
  return le_f4_pick(le_u4_set1(0x7FFFFFFFu), m, s);
}

/* fminf, fmaxf, sqrtf and fmaf on each lane, bit for bit. */
static inline le_f4 le_f4_min(le_f4 a, le_f4 b) {
#if defined(__aarch64__)
  return (le_f4)vminnmq_f32((float32x4_t)a, (float32x4_t)b);
#else
  return (le_f4){fminf(a[0], b[0]), fminf(a[1], b[1]), fminf(a[2], b[2]), fminf(a[3], b[3])};
#endif
}

static inline le_f4 le_f4_max(le_f4 a, le_f4 b) {
#if defined(__aarch64__)
  return (le_f4)vmaxnmq_f32((float32x4_t)a, (float32x4_t)b);
#else
  return (le_f4){fmaxf(a[0], b[0]), fmaxf(a[1], b[1]), fmaxf(a[2], b[2]), fmaxf(a[3], b[3])};
#endif
}

static inline le_f4 le_f4_sqrt(le_f4 x) {
#if defined(__aarch64__)
  return (le_f4)vsqrtq_f32((float32x4_t)x);
#else
  return (le_f4){sqrtf(x[0]), sqrtf(x[1]), sqrtf(x[2]), sqrtf(x[3])};
#endif
}

/* a b + c, rounded once. */
static inline le_f4 le_f4_fma(le_f4 a, le_f4 b, le_f4 c) {
#if defined(__aarch64__)
  return (le_f4)vfmaq_f32((float32x4_t)c, (float32x4_t)a, (float32x4_t)b);
#else
  return (le_f4){fmaf(a[0], b[0], c[0]), fmaf(a[1], b[1], c[1]), fmaf(a[2], b[2], c[2]),
                 fmaf(a[3], b[3], c[3])};
#endif
}

/* Each lane truncated to an integer, and an integer as a float. */
static inline le_s4 le_s4_of(le_f4 v) { return __builtin_convertvector(v, le_s4); }

static inline le_f4 le_f4_from(le_s4 v) { return __builtin_convertvector(v, le_f4); }

/* The rows r[0..3] become the columns. */
static inline void le_f4_transpose(le_f4 r[4]) {
#if defined(__aarch64__)
  const float32x4_t a = vzip1q_f32((float32x4_t)r[0], (float32x4_t)r[2]);
  const float32x4_t b = vzip2q_f32((float32x4_t)r[0], (float32x4_t)r[2]);
  const float32x4_t c = vzip1q_f32((float32x4_t)r[1], (float32x4_t)r[3]);
  const float32x4_t d = vzip2q_f32((float32x4_t)r[1], (float32x4_t)r[3]);
  r[0] = (le_f4)vzip1q_f32(a, c);
  r[1] = (le_f4)vzip2q_f32(a, c);
  r[2] = (le_f4)vzip1q_f32(b, d);
  r[3] = (le_f4)vzip2q_f32(b, d);
#else
  const le_f4 a = r[0], b = r[1], c = r[2], d = r[3];
  for (int k = 0; k < 4; ++k) r[k] = (le_f4){a[k], b[k], c[k], d[k]};
#endif
}

/* {a0, a0, a2, a2}, {a1, a1, a3, a3} and {a0, b0, a2, b2}. */
static inline le_f4 le_f4_evens(le_f4 a) {
#if defined(__aarch64__)
  return (le_f4)vtrn1q_f32((float32x4_t)a, (float32x4_t)a);
#else
  return (le_f4){a[0], a[0], a[2], a[2]};
#endif
}

static inline le_f4 le_f4_odds(le_f4 a) {
#if defined(__aarch64__)
  return (le_f4)vtrn2q_f32((float32x4_t)a, (float32x4_t)a);
#else
  return (le_f4){a[1], a[1], a[3], a[3]};
#endif
}

static inline le_f4 le_f4_weave(le_f4 a, le_f4 b) {
#if defined(__aarch64__)
  return (le_f4)vtrn1q_f32((float32x4_t)a, (float32x4_t)b);
#else
  return (le_f4){a[0], b[0], a[2], b[2]};
#endif
}

/* {a0, a1, a0, a1}. */
static inline le_f4 le_f4_low_twice(le_f4 a) {
#if defined(__aarch64__)
  return (le_f4)vcombine_f32(vget_low_f32((float32x4_t)a), vget_low_f32((float32x4_t)a));
#else
  return (le_f4){a[0], a[1], a[0], a[1]};
#endif
}

/* fx_sanitize on each lane: NaN and infinity to 0, and anything under
 * 1e-30 in magnitude (denormals included) to 0. */
static inline le_f4 le_f4_sanitize(le_f4 x) {
  const le_f4 a = (le_f4)((le_u4)x & le_u4_set1(0x7FFFFFFFu));
  const le_u4 keep = (le_u4)(a >= le_f4_set1(1e-30f)) &
                     (le_u4)(a <= le_f4_set1(FLT_MAX));
  return le_f4_keep(x, keep);
}

/* Makes vector [v] opaque to the optimiser, so the multiply that made it is
 * rounded on its own and never fused into a later add. In b x - a y, GCC
 * fuses b x in the scalar code but a y in the vector code; the scalar's
 * choice is spelled out with this on a y (clang fuses b x in both). */
#if defined(__aarch64__)
#define LE_ROUNDED(v) __asm__("" : "+w"(v))
#elif defined(__x86_64__)
#define LE_ROUNDED(v) __asm__("" : "+x"(v))
#else
#define LE_ROUNDED(v) ((void)0)
#endif

#endif /* SEGNO_ENGINE_FX_SIMD_H */
