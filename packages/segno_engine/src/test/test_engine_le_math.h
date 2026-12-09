/* SEG-109 P13: the devices' math functions (core/le_math.c). Each must
 * return what macOS's libm returns, bit for bit, on every platform: the
 * renders the devices were matched with depend on it. Every platform hashes
 * each function's results over the same arguments (a stride through all
 * float bit patterns, a pseudo-random set of doubles, and the devices'
 * argument ranges) and checks the hash against the one the Mac computes;
 * on the Mac the results are also compared with the system's own functions.
 * Included from test_engine_core.c. */

#include "le_math.h"

/* FNV-1a over 64-bit words */
static uint64_t lm_mix(uint64_t h, uint64_t v) { return (h ^ v) * 1099511628211ull; }

static uint64_t lm_bits_f(float x) {
  uint32_t u;
  memcpy(&u, &x, 4);
  return u;
}

static uint64_t lm_bits_d(double x) {
  uint64_t u;
  memcpy(&u, &x, 8);
  return u;
}

/* What a result adds to a hash: its bits, every NaN as one value. A NaN's
 * sign and payload depend on the processor's rules for propagating NaNs
 * through a fused multiply-add (the Mac and the pedal agree; x86 does not),
 * and no device result depends on them. */
static uint64_t lm_hash_bits_f(float x) { return x != x ? 0x7fc00000u : lm_bits_f(x); }
static uint64_t lm_hash_bits_d(double x) { return x != x ? 0x7ff8000000000000ull : lm_bits_d(x); }

static float lm_f(uint32_t u) {
  float x;
  memcpy(&x, &u, 4);
  return x;
}

static double lm_d(uint64_t u) {
  double x;
  memcpy(&x, &u, 8);
  return x;
}

/* xorshift64*: the same doubles on every platform */
static uint64_t lm_next(uint64_t* s) {
  *s ^= *s >> 12;
  *s ^= *s << 25;
  *s ^= *s >> 27;
  return *s * 2685821657736338717ull;
}

/* a double uniform in [lo, hi) from the stream, the same on every
 * platform (one fused multiply-add, which no compiler splits) */
static double lm_uniform(uint64_t* s, double lo, double hi) {
  return fma(hi - lo, (double)(lm_next(s) >> 11) * 0x1p-53, lo);
}

#define LM_STRIDE 65521u /* a prime: about 65 500 float bit patterns */
#define LM_RANDOM 65536

typedef float (*lm_f1)(float);
typedef double (*lm_d1)(double);

/* le_sincosf's and le_sincos's halves, for the one-argument loops */
static float lm_sincosf_s(float x) {
  float s, c;
  le_sincosf(x, &s, &c);
  return s;
}
static float lm_sincosf_c(float x) {
  float s, c;
  le_sincosf(x, &s, &c);
  return c;
}

/* f over the float stride plus [lo, hi) sampled `n` times */
static uint64_t lm_hash_f1(lm_f1 f, float lo, float hi, int n, lm_f1 ref, int* differ) {
  uint64_t h = 1469598103934665603ull, s = 0x9e3779b97f4a7c15ull;
  for (uint64_t u = 0; u < (1ull << 32); u += LM_STRIDE) {
    const float x = lm_f((uint32_t)u), y = f(x);
    h = lm_mix(h, lm_hash_bits_f(y));
    if (ref != NULL && lm_bits_f(ref(x)) != lm_bits_f(y) && !(y != y && ref(x) != ref(x))) ++*differ;
  }
  for (int i = 0; i < n; ++i) {
    const float x = (float)lm_uniform(&s, lo, hi), y = f(x);
    h = lm_mix(h, lm_hash_bits_f(y));
    if (ref != NULL && lm_bits_f(ref(x)) != lm_bits_f(y) && !(y != y && ref(x) != ref(x))) ++*differ;
  }
  return h;
}

/* f(x, y) over random float pairs: x and y from the stride's bit patterns,
 * then x in [xlo, xhi) and y in [ylo, yhi) */
static uint64_t lm_hash_f2(float (*f)(float, float), float xlo, float xhi, float ylo, float yhi,
                           float (*ref)(float, float), int* differ) {
  uint64_t h = 1469598103934665603ull, s = 0x2545f4914f6cdd1dull;
  for (int i = 0; i < 2 * LM_RANDOM; ++i) {
    float x, y;
    if (i < LM_RANDOM) {
      x = lm_f((uint32_t)lm_next(&s));
      y = lm_f((uint32_t)lm_next(&s));
    } else {
      x = (float)lm_uniform(&s, xlo, xhi);
      y = (float)lm_uniform(&s, ylo, yhi);
    }
    const float r = f(x, y);
    h = lm_mix(h, lm_hash_bits_f(r));
    if (ref != NULL && lm_bits_f(ref(x, y)) != lm_bits_f(r) && !(r != r && ref(x, y) != ref(x, y))) ++*differ;
  }
  return h;
}

static double lm_sincos_s(double x) {
  double s, c;
  le_sincos(x, &s, &c);
  return s;
}
static double lm_sincos_c(double x) {
  double s, c;
  le_sincos(x, &s, &c);
  return c;
}

/* f over random double bit patterns, then [lo, hi) sampled as often */
static uint64_t lm_hash_d1(lm_d1 f, double lo, double hi, lm_d1 ref, int* differ) {
  uint64_t h = 1469598103934665603ull, s = 0xbf58476d1ce4e5b9ull;
  for (int i = 0; i < 2 * LM_RANDOM; ++i) {
    const double x = i < LM_RANDOM ? lm_d(lm_next(&s)) : lm_uniform(&s, lo, hi), y = f(x);
    h = lm_mix(h, lm_hash_bits_d(y));
    if (ref != NULL && lm_bits_d(ref(x)) != lm_bits_d(y) && !(y != y && ref(x) != ref(x))) ++*differ;
  }
  return h;
}

static uint64_t lm_hash_d2(double (*f)(double, double), double xlo, double xhi, double ylo, double yhi,
                           double (*ref)(double, double), int* differ) {
  uint64_t h = 1469598103934665603ull, s = 0x94d049bb133111ebull;
  for (int i = 0; i < 2 * LM_RANDOM; ++i) {
    double x, y;
    if (i < LM_RANDOM) {
      x = lm_d(lm_next(&s));
      y = lm_d(lm_next(&s));
    } else {
      x = lm_uniform(&s, xlo, xhi);
      y = lm_uniform(&s, ylo, yhi);
    }
    const double r = f(x, y);
    h = lm_mix(h, lm_hash_bits_d(r));
    if (ref != NULL && lm_bits_d(ref(x, y)) != lm_bits_d(r) && !(r != r && ref(x, y) != ref(x, y))) ++*differ;
  }
  return h;
}

#if defined(__APPLE__)
static double lm_ref_sincos_s(double x) { return __sincos_stret(x).__sinval; }
static double lm_ref_sincos_c(double x) { return __sincos_stret(x).__cosval; }
static float lm_ref_sincosf_s(float x) { return __sincosf_stret(x).__sinval; }
static float lm_ref_sincosf_c(float x) { return __sincosf_stret(x).__cosval; }
#define LM_REF(f) f
#define LM_REF_EXP10F __exp10f
#define LM_REF_SINCOSF_S lm_ref_sincosf_s
#define LM_REF_SINCOSF_C lm_ref_sincosf_c
#define LM_REF_EXP10 __exp10
#define LM_REF_SINCOS_S lm_ref_sincos_s
#define LM_REF_SINCOS_C lm_ref_sincos_c
#else
#define LM_REF(f) NULL
#define LM_REF_EXP10F NULL
#define LM_REF_SINCOSF_S NULL
#define LM_REF_SINCOSF_C NULL
#define LM_REF_EXP10 NULL
#define LM_REF_SINCOS_S NULL
#define LM_REF_SINCOS_C NULL
#endif

static void test_le_math_float(void) {
  printf("test_le_math_float\n");
  static const struct {
    const char* name;
    lm_f1 f, ref;
    float lo, hi;
    uint64_t hash;
  } k[] = {
      {"le_expf", le_expf, LM_REF(expf), -10.3f, 10.3f, 0xb0e888502eedd2e8ull},
      {"le_exp2f", le_exp2f, LM_REF(exp2f), -5.3f, 5.3f, 0xebe48147d8725b2dull},
      {"le_exp10f", le_exp10f, LM_REF_EXP10F, -4.2f, 1.2f, 0xeec9e8c15e55aed0ull},
      {"le_expm1f", le_expm1f, LM_REF(expm1f), -2.0f, 2.0f, 0x9bcfe9b2b3ef4205ull},
      {"le_logf", le_logf, LM_REF(logf), 6e-5f, 1200.0f, 0x5c2e2dc57fff0355ull},
      {"le_log2f", le_log2f, LM_REF(log2f), 10.0f, 20480.0f, 0x24b6c7bc60ae09abull},
      {"le_log10f", le_log10f, LM_REF(log10f), 1e-4f, 10.0f, 0x671571d3a051d9d4ull},
      {"le_sinf", le_sinf, LM_REF(sinf), -14.1f, 14.1f, 0x068bc85d2ba201ccull},
      {"le_cosf", le_cosf, LM_REF(cosf), 0.001f, 3.0f, 0x2a76d1e5fb9bd669ull},
      {"le_sincosf sine", lm_sincosf_s, LM_REF_SINCOSF_S, 0.001f, 3.0f, 0xfa6923796482d6d7ull},
      {"le_sincosf cosine", lm_sincosf_c, LM_REF_SINCOSF_C, 0.001f, 3.0f, 0x8d1198db293e0d70ull},
      {"le_tanf", le_tanf, LM_REF(tanf), 0.00065f, 1.539f, 0xfc529ab20362075cull},
      {"le_tanhf", le_tanhf, LM_REF(tanhf), -10.0f, 10.0f, 0xa15251559a8265fdull},
      {"le_sinhf", le_sinhf, LM_REF(sinhf), 0.35f, 6.61f, 0xff011c8c9975942full},
      {"le_atanf", le_atanf, LM_REF(atanf), -40.0f, 40.0f, 0x13b6153c14ce20fdull},
  };
  const int print = getenv("SEGNO_LE_MATH_PRINT") != NULL;
  for (size_t i = 0; i < sizeof k / sizeof k[0]; ++i) {
    int differ = 0;
    const uint64_t h = lm_hash_f1(k[i].f, k[i].lo, k[i].hi, LM_RANDOM, k[i].ref, &differ);
    if (print) printf("  %s 0x%016llxull\n", k[i].name, (unsigned long long)h);
    if (differ || h != k[i].hash) printf("  %s: %d results differ from the system's, hash %016llx\n", k[i].name, differ, (unsigned long long)h);
    CHECK(differ == 0);
    CHECK(h == k[i].hash);
  }
  int differ = 0;
  uint64_t h = lm_hash_f2(le_powf, 0.0f, 1.0f, 0.14f, 7.0f, LM_REF(powf), &differ);
  if (print) printf("  le_powf 0x%016llxull\n", (unsigned long long)h);
  CHECK(differ == 0);
  CHECK(h == 0x72e71490ef5d6439ull);
  differ = 0;
  h = lm_hash_f2(le_atan2f, -2.0f, 2.0f, -2.0f, 2.0f, LM_REF(atan2f), &differ);
  if (print) printf("  le_atan2f 0x%016llxull\n", (unsigned long long)h);
  CHECK(differ == 0);
  CHECK(h == 0x721dd424b112e2a9ull);
}

static void test_le_math_double(void) {
  printf("test_le_math_double\n");
  static const struct {
    const char* name;
    lm_d1 f, ref;
    double lo, hi;
    uint64_t hash;
  } k[] = {
      {"le_exp", le_exp, LM_REF(exp), -5.6, 10.2, 0xb95c11c56c795576ull},
      {"le_exp10", le_exp10, LM_REF_EXP10, -1.0, 4.342, 0xbec5b61ff72d1d11ull},
      {"le_log", le_log, LM_REF(log), 1e-3, 1e3, 0x11e2969952ed4912ull},
      {"le_log2", le_log2, LM_REF(log2), 1e-3, 1e3, 0x26957336e2d20a45ull},
      {"le_log10", le_log10, LM_REF(log10), 1.0, 1000.0, 0x6ef5b20df3c3e06dull},
      {"le_cbrt", le_cbrt, LM_REF(cbrt), -10.0, 10.0, 0x31a967411a434234ull},
      {"le_sin", le_sin, LM_REF(sin), -15.0, 250.0, 0xd9ae2058d8356fb8ull},
      {"le_cos", le_cos, LM_REF(cos), -20.0, 25.0, 0x5d6c7c3f8f8cdea9ull},
      {"le_sincos sine", lm_sincos_s, LM_REF_SINCOS_S, -3.15, 11.0, 0xb39585da3bc40ee1ull},
      {"le_sincos cosine", lm_sincos_c, LM_REF_SINCOS_C, -3.15, 11.0, 0xaa1ffd6cf9dba5f9ull},
      {"le_tan", le_tan, LM_REF(tan), 0.0, 1.8, 0x897f4f100f6beed9ull},
      {"le_atan", le_atan, LM_REF(atan), -2.5, 1000.0, 0xa9690750424569bdull},
      {"le_acos", le_acos, LM_REF(acos), -1.0, 1.0, 0xe5e201090e1ce64aull},
      {"le_sinh", le_sinh, LM_REF(sinh), -25.0, 25.0, 0xf77aa842d39b35caull},
      {"le_cosh", le_cosh, LM_REF(cosh), -25.0, 25.0, 0x18f4e34aa86398d5ull},
      {"le_tanh", le_tanh, LM_REF(tanh), -20.0, 20.0, 0x4c45bfb4e7858a52ull},
  };
  const int print = getenv("SEGNO_LE_MATH_PRINT") != NULL;
  for (size_t i = 0; i < sizeof k / sizeof k[0]; ++i) {
    int differ = 0;
    const uint64_t h = lm_hash_d1(k[i].f, k[i].lo, k[i].hi, k[i].ref, &differ);
    if (print) printf("  %s 0x%016llxull\n", k[i].name, (unsigned long long)h);
    if (differ || h != k[i].hash) printf("  %s: %d results differ from the system's, hash %016llx\n", k[i].name, differ, (unsigned long long)h);
    CHECK(differ == 0);
    CHECK(h == k[i].hash);
  }
  int differ = 0;
  const uint64_t h = lm_hash_d2(le_pow, 0.0, 1.0, 0.0, 400.0, LM_REF(pow), &differ);
  if (print) printf("  le_pow 0x%016llxull\n", (unsigned long long)h);
  CHECK(differ == 0);
  CHECK(h == 0xd8b3007aa1181c06ull);
}

/* The hashes are of results in the processor's default mode. A test that
 * ran le_engine_process on this thread left flush-to-zero on (the engine
 * sets it for its callback), so the mode is cleared for these tests and put
 * back after. */
#if defined(__aarch64__)
static uint64_t lm_mode_default(void) {
  uint64_t fpcr;
  __asm__ __volatile__("mrs %0, fpcr" : "=r"(fpcr));
  const uint64_t cleared = fpcr & ~(1ull << 24);
  __asm__ __volatile__("msr fpcr, %0" : : "r"(cleared));
  return fpcr;
}
static void lm_mode_restore(uint64_t fpcr) { __asm__ __volatile__("msr fpcr, %0" : : "r"(fpcr)); }
#elif defined(__x86_64__) || defined(_M_X64) || defined(__i386__) || defined(_M_IX86)
static uint64_t lm_mode_default(void) {
  const unsigned int csr = _mm_getcsr();
  _mm_setcsr(csr & ~(0x8000u | 0x0040u)); /* FTZ, DAZ */
  return csr;
}
static void lm_mode_restore(uint64_t csr) { _mm_setcsr((unsigned int)csr); }
#else
static uint64_t lm_mode_default(void) { return 0; }
static void lm_mode_restore(uint64_t mode) { (void)mode; }
#endif

static void run_le_math_tests(void) {
  const uint64_t mode = lm_mode_default();
  test_le_math_float();
  test_le_math_double();
  lm_mode_restore(mode);
}
