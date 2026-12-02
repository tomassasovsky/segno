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

static float lm_f(uint32_t u) {
  float x;
  memcpy(&x, &u, 4);
  return x;
}

/* xorshift64*: the same doubles on every platform */
static uint64_t lm_next(uint64_t* s) {
  *s ^= *s >> 12;
  *s ^= *s << 25;
  *s ^= *s >> 27;
  return *s * 2685821657736338717ull;
}

/* a double uniform in [lo, hi) from the stream (exact on every platform:
 * one product and one sum of doubles) */
static double lm_uniform(uint64_t* s, double lo, double hi) {
  return lo + (hi - lo) * ((double)(lm_next(s) >> 11) * 0x1p-53);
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
    h = lm_mix(h, lm_bits_f(y));
    if (ref != NULL && lm_bits_f(ref(x)) != lm_bits_f(y) && !(y != y && ref(x) != ref(x))) ++*differ;
  }
  for (int i = 0; i < n; ++i) {
    const float x = (float)lm_uniform(&s, lo, hi), y = f(x);
    h = lm_mix(h, lm_bits_f(y));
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
    h = lm_mix(h, lm_bits_f(r));
    if (ref != NULL && lm_bits_f(ref(x, y)) != lm_bits_f(r) && !(r != r && ref(x, y) != ref(x, y))) ++*differ;
  }
  return h;
}

#if defined(__APPLE__)
static float lm_ref_sincosf_s(float x) { return __sincosf_stret(x).__sinval; }
static float lm_ref_sincosf_c(float x) { return __sincosf_stret(x).__cosval; }
#define LM_REF(f) f
#define LM_REF_EXP10F __exp10f
#define LM_REF_SINCOSF_S lm_ref_sincosf_s
#define LM_REF_SINCOSF_C lm_ref_sincosf_c
#else
#define LM_REF(f) NULL
#define LM_REF_EXP10F NULL
#define LM_REF_SINCOSF_S NULL
#define LM_REF_SINCOSF_C NULL
#endif

static void test_le_math_float(void) {
  printf("test_le_math_float\n");
  static const struct {
    const char* name;
    lm_f1 f, ref;
    float lo, hi;
    uint64_t hash;
  } k[] = {
      {"le_expf", le_expf, LM_REF(expf), -10.3f, 10.3f, 0xd50c5e1e02163d91ull},
      {"le_exp2f", le_exp2f, LM_REF(exp2f), -5.3f, 5.3f, 0xa1e59589d42ce0e0ull},
      {"le_exp10f", le_exp10f, LM_REF_EXP10F, -4.2f, 1.2f, 0xbc3aec5f29fcfce5ull},
      {"le_expm1f", le_expm1f, LM_REF(expm1f), -2.0f, 2.0f, 0x1a517eb7f22e93f0ull},
      {"le_logf", le_logf, LM_REF(logf), 6e-5f, 1200.0f, 0xe549a0830fb86d88ull},
      {"le_log2f", le_log2f, LM_REF(log2f), 10.0f, 20480.0f, 0x87e65fa157005c46ull},
      {"le_log10f", le_log10f, LM_REF(log10f), 1e-4f, 10.0f, 0x8ebeebc47bc98139ull},
      {"le_sinf", le_sinf, LM_REF(sinf), -14.1f, 14.1f, 0x77126582a7df2039ull},
      {"le_cosf", le_cosf, LM_REF(cosf), 0.001f, 3.0f, 0x73693f54cff04618ull},
      {"le_sincosf sine", lm_sincosf_s, LM_REF_SINCOSF_S, 0.001f, 3.0f, 0x7e766869a3b5be2eull},
      {"le_sincosf cosine", lm_sincosf_c, LM_REF_SINCOSF_C, 0.001f, 3.0f, 0xe30869d420314a59ull},
      {"le_tanf", le_tanf, LM_REF(tanf), 0.00065f, 1.539f, 0x2681c4d48ff16089ull},
      {"le_tanhf", le_tanhf, LM_REF(tanhf), -10.0f, 10.0f, 0x7557c631eab35fa0ull},
      {"le_sinhf", le_sinhf, LM_REF(sinhf), 0.35f, 6.61f, 0x1f79d929e55529b6ull},
      {"le_atanf", le_atanf, LM_REF(atanf), -40.0f, 40.0f, 0x78dd1d75aca8e038ull},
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
  CHECK(h == 0x13afbc22cf4f443eull);
  differ = 0;
  h = lm_hash_f2(le_atan2f, -2.0f, 2.0f, -2.0f, 2.0f, LM_REF(atan2f), &differ);
  if (print) printf("  le_atan2f 0x%016llxull\n", (unsigned long long)h);
  CHECK(differ == 0);
  CHECK(h == 0xf0b8670715987ca1ull);
}

static void run_le_math_tests(void) { test_le_math_float(); }
