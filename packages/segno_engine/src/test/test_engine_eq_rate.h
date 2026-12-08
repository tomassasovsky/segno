/* The bells and high shelves the other kinds' voicings use, at 44.1, 48
 * and 96 kHz against their 48 kHz responses (#1436): fitted at 44.1 kHz; at
 * 96 kHz the 48 kHz designs themselves, run on alternate samples (#1547).
 * Included by test_engine_core.c after test_engine_eq.h. */

void le_eq_rate_design_for_test(int shelf, double hz, double db, double q,
                                int sr, double c[5]);

/* The stated tolerances, in dB, over 8000 random settings across each
 * shape's whole range, scored on 480 frequencies: the 95th percentile and
 * the worst case at 44.1 kHz (48 and 96 kHz are exact). The worst cases are
 * this sample's, with a margin; the grid is checked to be no worse than the
 * plain design, not bounded. */
#define EQR_BELL_P95_44 0.12
#define EQR_BELL_MAX_44 1.8
#define EQR_HS_P95_44 0.95
#define EQR_HS_MAX_44 10.5
/* The share of settings whose design is more than 0.1 dB worse than the
 * plain design's: the correction grid is checked to be no worse at 27
 * points inside every cell, not at every setting. */
#define EQR_WORSE_SHARE 0.5 /* percent */

/* |H| in dB of one design at f. */
static double eqr_db(const double c[5], double f, int sr) {
  const double w = 2.0 * M_PI * f / sr;
  const double nr = c[0] + c[1] * cos(w) + c[2] * cos(2 * w);
  const double ni = -c[1] * sin(w) - c[2] * sin(2 * w);
  const double dr = 1.0 + c[3] * cos(w) + c[4] * cos(2 * w);
  const double di = -c[3] * sin(w) - c[4] * sin(2 * w);
  return 10.0 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
}

/* The plain design (no correction): a bell, or a high shelf. */
static void eqr_plain(int shelf, double hz, double db, double q, int sr,
                      double c[5]) {
  if (shelf) {
    le_eq_design(LE_EQ_HIGH, hz, db, q, sr, c);
  } else {
    le_eq_bell_for_test(hz, db, q, sr, c);
  }
}

/* The largest dB difference between design [c] at [sr] and [ref] at 48 kHz,
 * on 480 frequencies from 20 Hz to 20 kHz (or 0.49 fs) where the 48 kHz
 * response is above -40 dB. */
static double eqr_error_of(const double c[5], const double ref[5], int sr) {
  const double top = sr * 0.49 < 20000.0 ? sr * 0.49 : 20000.0;
  double worst = 0.0;
  for (int i = 0; i < 480; ++i) {
    const double f = 20.0 * pow(top / 20.0, i / 479.0);
    const double want = eqr_db(ref, f, 48000);
    if (want < -40.0) continue;
    const double err = fabs(eqr_db(c, f, sr) - want);
    if (err > worst) worst = err;
  }
  return worst;
}

static int eqr_cmp(const void* a, const void* b) {
  const double x = *(const double*)a;
  const double y = *(const double*)b;
  return x < y ? -1 : x > y;
}

/* A fixed pseudo-random sequence in [0, 1). */
static double eqr_rand(uint32_t* s) {
  *s = *s * 1664525u + 1013904223u;
  return (double)(*s >> 8) / 16777216.0;
}

/* One shape: whether it is the high shelf, the ranges its settings take,
 * and the stated tolerance at each rate (dB: the 95th percentile and the
 * worst case). */
typedef struct eqr_shape {
  const char* name;
  int shelf;
  double f_lo, f_hi, q_lo, q_hi, g_lo, g_hi;
  double p95[3], worst[3]; /* at 44.1, 48 and 96 kHz */
} eqr_shape;

/* Each shape, at random settings across its whole range, reproduces its
 * 48 kHz magnitude response within the shape's stated tolerance at
 * 44.1 kHz, and is exactly the plain 48 kHz design at 48 and 96 kHz. Every
 * design is stable, and few are worse than the plain design. */
static void test_eq_rate_matches_48k(void) {
  printf("test_eq_rate_matches_48k\n");
  static const eqr_shape shapes[] = {
      {"bell", 0, 20.0, 20000.0, 0.4, 10.0, -18.0, 18.0,
       {EQR_BELL_P95_44, 0.0, 0.0},
       {EQR_BELL_MAX_44, 0.0, 0.0}},
      {"high shelf", 1, 1200.0, 20000.0, 0.4, 10.0, -18.0, 18.0,
       {EQR_HS_P95_44, 0.0, 0.0},
       {EQR_HS_MAX_44, 0.0, 0.0}},
  };
  const int rates[3] = {44100, 48000, 96000};
  enum { N = 8000 };
  static double errs[N];
  static double plain[N];
  for (size_t s = 0; s < sizeof(shapes) / sizeof(shapes[0]); ++s) {
    const eqr_shape* sh = &shapes[s];
    const int n = N;
    for (int r = 0; r < 3; ++r) {
      const int sr = rates[r];
      uint32_t seed = 1436u + (uint32_t)s;
      int unstable = 0;
      int worse = 0;
      for (int i = 0; i < n; ++i) {
        const double hz = sh->f_lo * pow(sh->f_hi / sh->f_lo, eqr_rand(&seed));
        const double q = sh->q_lo * pow(sh->q_hi / sh->q_lo, eqr_rand(&seed));
        const double db = sh->g_lo + (sh->g_hi - sh->g_lo) * eqr_rand(&seed);
        double c[5];
        double p[5];
        double ref[5];
        le_eq_rate_design_for_test(sh->shelf, hz, db, q, sr, c);
        eqr_plain(sh->shelf, hz, db, q, sr, p);
        eqr_plain(sh->shelf, hz, db, q, 48000, ref);
        if (!(fabs(c[4]) < 1.0 && fabs(c[3]) < 1.0 + c[4])) ++unstable;
        if (sr != 44100) {
          for (int k = 0; k < 5; ++k) CHECK(c[k] == ref[k]);
          errs[i] = plain[i] = 0.0;
          continue;
        }
        errs[i] = eqr_error_of(c, ref, sr);
        plain[i] = eqr_error_of(p, ref, sr);
        if (errs[i] > plain[i] + 0.1) ++worse;
      }
      qsort(errs, (size_t)n, sizeof(double), eqr_cmp);
      qsort(plain, (size_t)n, sizeof(double), eqr_cmp);
      const double p95 = errs[(int)(0.95 * (n - 1))];
      const double worst = errs[n - 1];
      printf("  %-10s at %5d Hz: worst %.3f dB, p95 %.3f dB, worse than plain %.1f%% of %d"
             " (plain design: worst %.3f, p95 %.3f)\n",
             sh->name, sr, worst, p95, 100.0 * worse / n, n, plain[n - 1],
             plain[(int)(0.95 * (n - 1))]);
      CHECK(unstable == 0);
      CHECK(p95 <= sh->p95[r] + 1e-12);
      CHECK(worst <= sh->worst[r] + 1e-12);
      CHECK(100.0 * worse / n <= EQR_WORSE_SHARE);
    }
  }
}

static void run_eq_rate_tests(void) { test_eq_rate_matches_48k(); }
