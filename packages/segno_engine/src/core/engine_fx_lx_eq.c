/* The Looper X's parametric EQ: see engine_fx_lx_eq.h. Every multiply and
 * add rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_eq.h"
#include "engine_fx_sanitize.h"

#include <math.h>
#include <string.h>

/* A tick's body, inlined into both its exported tick and the engine's entry
 * (the compilers otherwise keep a large one out of line and pass the pair
 * through memory on every sample). */
#define LE_LX_INLINE static inline __attribute__((always_inline))
#if defined(__aarch64__)
#include <arm_neon.h> /* the fused products in le_lx_eq_tick */
#endif

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* The designs: second-order low- and high-pass, the bell, the low and
 * high shelves. */
enum { LE_LX_LP2, LE_LX_HP2, LE_LX_BELL, LE_LX_LOW_SHELF, LE_LX_HIGH_SHELF };

static void le_lx_eq_section_init(le_lx_eq_section* s, float fs) {
  memset(s, 0, sizeof(*s));
  s->c[0] = 1.0f;
  s->cd[0] = 1.0;
  s->next[0] = 1.0f;
  s->pending[0] = 1.0f;
  s->rate = 89.3760071f / (fs < 32000.0f ? 32000.0f : fs);
}

/* The coefficients for [type] at [w] (the share of Nyquist), [q] (1 / Q;
 * for the cuts their own) and [gain] dB, in double as designed: o = {b0,
 * b1, b2, a1, a2}. Returns whether the section runs: a bell or shelf at
 * 0 dB does not, nor a cut switched off ([on] 0). */
static int le_lx_eq_coefs(float w, float q, float gain, int type, int on,
                          double o[5]) {
  if (w < 9.99999975e-05f) w = 9.99999975e-05f;
  if (w > 0.999000013f) w = 0.999000013f;
  if (q < 0.00039999999f) q = 0.00039999999f;
  if (q > 5.0f) q = 5.0f;
  if (gain < -48.0f) gain = -48.0f;
  if (gain > 48.0f) gain = 48.0f;
  if (gain > -0.100000001f && gain < 0.100000001f) gain = 0.0f;
  double b0, b1, b2;
  double a1 = 0.0, a2 = 0.0;
  switch (type) {
    case LE_LX_LP2:
    case LE_LX_HP2: { /* sin(w pi) q sets the damping */
      const float sn = sinf(w * 3.14159274f), cs = cosf(w * 3.14159274f);
      const float a = sn * q;
      const double dc = (double)cs, da = (double)a;
      a2 = (da - 2.0) / (da + 2.0);
      const double t = 1.0 - a2;
      a1 = dc * t;
      if (type == LE_LX_LP2) {
        b0 = (t - a1) * 0.25;
        b1 = b0 + b0;
      } else {
        b0 = (t + a1) * 0.25;
        b1 = b0 * -2.0;
      }
      b2 = b0;
      break;
    }
    case LE_LX_BELL: { /* an allpass, k = q sin(w pi / 2), mixed by G - 1 */
      const float sh = sinf(w * 1.57079637f);
      const double G = exp((double)gain * 0.115129255);
      const float k = q * sh;
      const double gm1 = G - 1.0;
      const double dk = (double)k;
      if (gain == 0.0f) on = 0;
      if (gain != 0.0f && G > 1.0) {
        a2 = (dk - 1.0) / (dk + 1.0);
      } else {
        a2 = (dk - G) / (G + dk);
      }
      const float cs = cosf(w * 3.14159274f);
      const double dc = (double)cs;
      double h = gm1 * 0.5;
      a1 = (1.0 - a2) * dc;
      h = h + a2 * h;
      b1 = -a1;
      b2 = -(a2 + h);
      b0 = h + 1.0;
      break;
    }
    default: { /* the shelves, A = 10^(gain / 40) */
      const double g40 = (double)gain * 0.025;
      if (gain == 0.0f) on = 0;
      const double A = exp(g40 * 2.30258509);
      const float sn = sinf(w * 3.14159274f), cs = cosf(w * 3.14159274f);
      const double sA = exp(g40 * 0.5 * 2.30258509);
      const double c = (double)cs, sd = (double)sn;
      if (type == LE_LX_HIGH_SHELF) {
        const double B = (double)q * sA * sd;
        const double ap1 = A + 1.0;
        const double omc = (1.0 - A) * c;
        double am1 = A - 1.0;
        const double m2a = A * -2.0;
        double t8 = c * ap1;
        double t10 = -1.0 - A;
        double t16 = B + 1.0;
        const double t19 = A - omc;
        double t18 = am1 - t8;
        t8 = t8 + am1;
        am1 = omc + B;
        t10 = t10 + B;
        t16 = t16 + t19;
        const double t17 = t19 - B;
        t18 = t18 * -2.0;
        am1 = am1 + ap1; /* a0 */
        t10 = t10 - omc;
        t8 = t8 * m2a;
        t16 = t16 * A;
        const double r = 1.0 / am1;
        b2 = r;
        a2 = t10 * r;
        a1 = t18 * r;
        b0 = t16 * r;
        b2 = b2 + t17 * r;
        b1 = t8 * r;
        b2 = b2 * A;
      } else {
        double B = (double)q * sA;
        const double a2x = A + A;
        double am1 = A - 1.0;
        double ap1 = A + 1.0;
        double omc = 1.0 - A;
        B = B * sd;
        double t17 = c * ap1;
        omc = omc * c;
        double t10 = -1.0 - A;
        double t24 = B;
        double t16 = B + 1.0;
        const double t19 = am1 + t17;
        t24 = t24 + am1 * c;
        t17 = am1 - t17;
        const double t26 = omc + A;
        t10 = t10 + B;
        am1 = t19 + t19;
        t17 = t17 * a2x;
        const double t18 = t26 - B;
        t10 = t10 + omc;
        ap1 = t24 + ap1; /* a0 */
        t16 = t16 + t26;
        const double r = 1.0 / ap1;
        t16 = t16 * A;
        b2 = r;
        a2 = t10 * r;
        b0 = t16 * r;
        b1 = t17 * r;
        b2 = b2 + t18 * r;
        a1 = am1 * r;
        b2 = b2 * A;
      }
      break;
    }
  }
  o[0] = b0;
  o[1] = b1;
  o[2] = b2;
  o[3] = a1;
  o[4] = a2;
  return on;
}

/* The fit's most refinement steps (le_lx_eq_fit_run), and the work it
 * does in one block, in units of about the same cost: a pass over its
 * frequencies for an error, the Jacobian over LE_LX_EQ_FIT_SPAN of them,
 * and setting it up over LE_LX_EQ_FIT_CHUNK. A step that lowers the error
 * by less than LE_LX_EQ_FIT_DONE of it ends the fit. */
#define LE_LX_EQ_FIT_TOP 0.952
#define LE_LX_EQ_FIT_STEPS 25
#define LE_LX_EQ_FIT_CHUNK 16
#define LE_LX_EQ_FIT_SPAN 40
#define LE_LX_EQ_FIT_UNITS 1
#define LE_LX_EQ_FIT_DONE 1e-2

enum {
  LE_LX_EQ_FIT_IDLE,
  LE_LX_EQ_FIT_SETUP,
  LE_LX_EQ_FIT_SCORE,
  LE_LX_EQ_FIT_JACOBIAN,
  LE_LX_EQ_FIT_TRY
};

/* Whether z^2 - a1 z - a2 has both roots inside the unit circle, with a
 * margin. */
static int le_lx_eq_stable(double a1, double a2) {
  return a2 > -0.99998 && a2 < 0.99998 && fabs(a1) < (1.0 - a2) * 0.999999;
}

/* 10 log10(u), through log2: libm's log2 is the faster of the two on
 * both the console's C library and the desktop's. */
static inline double le_lx_eq_db(double u) {
  return log2(u) * 3.0102999566398120; /* 10 log10(2) */
}

/* [f] at [x] = {b0, b1, b2, a1, a2} over its frequencies [from] to [to]:
 * the sum of squares of the weighted dB error against f->want there. With
 * [jacobian] set it also adds their share of the step's normal equations
 * to f->h and f->g. */
static double le_lx_eq_fit_pass(le_lx_eq_fitter* f, const double x[5],
                                int jacobian, int from, int to) {
  const double k = 20.0 / 2.302585092994046; /* d(10 log10 |u|^2) / d ln u */
  double cost = 0.0;
  for (int i = from; i < to; ++i) {
    /* z^-1 and z^-2 (re, im, re, im) */
    const double c1 = f->c[i], s1 = f->s[i];
    const double z[4] = {c1, -s1, c1 * c1 - s1 * s1, -2.0 * c1 * s1};
    const double nr = x[0] + x[1] * z[0] + x[2] * z[2];
    const double ni = x[1] * z[1] + x[2] * z[3];
    const double ar = 1.0 - x[3] * z[0] - x[4] * z[2];
    const double ai = -(x[3] * z[1]) - x[4] * z[3];
    const double nn = nr * nr + ni * ni;
    const double aa = ar * ar + ai * ai;
    const double ia = 1.0 / aa;
    const double wt = f->tenth[i] ? 0.1 : 1.0;
    const double r = (le_lx_eq_db(nn * ia + 1e-300) - f->want[i]) * wt;
    cost += r * r;
    if (!jacobian) continue;
    /* Re(u / N) for u = 1, z^-1, z^-2 and Re(u / A) for z^-1, z^-2 */
    const double in = 1.0 / nn;
    double j[5];
    j[0] = nr * in;
    j[1] = (z[0] * nr + z[1] * ni) * in;
    j[2] = (z[2] * nr + z[3] * ni) * in;
    j[3] = (z[0] * ar + z[1] * ai) * ia;
    j[4] = (z[2] * ar + z[3] * ai) * ia;
    for (int a = 0; a < 5; ++a) {
      j[a] *= k * wt;
      f->g[a] += j[a] * r;
      for (int b = 0; b <= a; ++b) f->h[a][b] += j[a] * j[b];
    }
  }
  return cost;
}

/* Solves the 5 x 5 system [m] u = [v] in place (partial pivoting); returns
 * 0 when it is singular. */
static int le_lx_eq_solve5(double m[5][5], double v[5]) {
  for (int c = 0; c < 5; ++c) {
    int p = c;
    for (int r = c + 1; r < 5; ++r) {
      if (fabs(m[r][c]) > fabs(m[p][c])) p = r;
    }
    if (!(fabs(m[p][c]) > 1e-300)) return 0;
    for (int k = 0; k < 5; ++k) {
      const double t = m[c][k];
      m[c][k] = m[p][k];
      m[p][k] = t;
    }
    const double t = v[c];
    v[c] = v[p];
    v[p] = t;
    for (int r = c + 1; r < 5; ++r) {
      const double f = m[r][c] / m[c][c];
      for (int k = c; k < 5; ++k) m[r][k] -= f * m[c][k];
      v[r] -= f * v[c];
    }
  }
  for (int c = 4; c >= 0; --c) {
    double s = v[c];
    for (int k = c + 1; k < 5; ++k) s -= m[c][k] * v[k];
    v[c] = s / m[c][c];
  }
  return 1;
}

/* Starts [f] on section [s] (index [sec]), whose latest request
 * (le_lx_eq_design) it matches: its plain design, designed at the running
 * rate, is refined so that its magnitude response follows the same
 * section designed at 48 kHz. The running rate is [ratio] times 48 kHz
 * (below 1). A design at a lower rate squeezes the 48 kHz response toward
 * its own Nyquist, by up to 9 dB in the top octave at 44.1 kHz; refined,
 * the two stay within 0.5 dB to 16 kHz (test_eq_response_at_every_rate).
 *
 * The refinement is damped Gauss-Newton (Levenberg-Marquardt) on the dB
 * error at the fit's frequencies (LE_LX_EQ_FIT_LOG log-spaced from 20 Hz
 * to LE_LX_EQ_FIT_TOP of Nyquist, 21 kHz at 44.1 kHz, and
 * LE_LX_EQ_FIT_MID across the section's centre), on all five
 * coefficients. A frequency where the 48 kHz response is more than 40 dB
 * below its loudest counts a tenth. A step is kept only when it lowers the
 * error and keeps the poles inside the unit circle, so its summed squared
 * error at those frequencies never exceeds the plain design's. Above
 * LE_LX_EQ_FIT_TOP of Nyquist the response is left free: the 48 kHz one
 * still rises or falls there toward its own Nyquist. */
static void le_lx_eq_fit_start(le_lx_eq_fitter* f, const le_lx_eq_section* s,
                               int sec, double ratio) {
  le_lx_eq_coefs(s->fit_w, s->fit_q, s->fit_gain, s->fit_type, 1, f->x);
  le_lx_eq_coefs((float)((double)s->fit_w * ratio), s->fit_q, s->fit_gain,
                 s->fit_type, 1, f->ref);
  f->thc = (double)s->fit_w * 3.14159265358979323846;
  f->ratio = ratio;
  f->i = 0;
  f->n = 0;
  f->at = 0;
  f->loud = -1e300;
  f->sec = sec;
  f->req = s->req;
  f->stage = LE_LX_EQ_FIT_SETUP;
}

/* Setup's next LE_LX_EQ_FIT_CHUNK frequencies: each one's z^-1 and the
 * 48 kHz design's dB there. After the last, the score (the weights and the
 * plain design's error) is the next unit. */
static void le_lx_eq_fit_setup(le_lx_eq_fitter* f) {
  const double pi = 3.14159265358979323846;
  const double ratio = f->ratio, thc = f->thc;
  const double lo = 2.0 * pi * 20.0 / (48000.0 * ratio);
  const double hi = pi * LE_LX_EQ_FIT_TOP;
  const double* ref = f->ref;
  const int end = f->i + LE_LX_EQ_FIT_CHUNK < LE_LX_EQ_FIT_N
                      ? f->i + LE_LX_EQ_FIT_CHUNK
                      : LE_LX_EQ_FIT_N;
  for (; f->i < end; ++f->i) {
    const int i = f->i;
    double th;
    if (i < LE_LX_EQ_FIT_LOG) {
      th = lo * pow(hi / lo, (double)i / (LE_LX_EQ_FIT_LOG - 1));
    } else { /* half the distance to the nearer of DC and the top, around */
      const double side = 0.5 * (thc < hi - thc ? thc : hi - thc);
      th = thc + side * (2.0 * (i - LE_LX_EQ_FIT_LOG) /
                             (double)(LE_LX_EQ_FIT_MID - 1) -
                         1.0);
      if (!(th > 0.0 && th <= hi)) continue;
    }
    const int n = f->n++;
    f->c[n] = cos(th);
    f->s[n] = sin(th);
    const double tr = th * ratio, c2 = cos(tr), s2 = sin(tr);
    const double c3 = c2 * c2 - s2 * s2, s3 = 2.0 * c2 * s2;
    const double pr = ref[0] + ref[1] * c2 + ref[2] * c3;
    const double pq = -(ref[1] * s2) - ref[2] * s3;
    const double qr = 1.0 - ref[3] * c2 - ref[4] * c3;
    const double qq = ref[3] * s2 + ref[4] * s3;
    f->want[n] =
        le_lx_eq_db((pr * pr + pq * pq) / (qr * qr + qq * qq) + 1e-300);
    if (f->want[n] > f->loud) f->loud = f->want[n];
  }
  if (f->i < LE_LX_EQ_FIT_N) return;
  f->stage = LE_LX_EQ_FIT_SCORE;
}

/* The weights, and the plain design's error the steps have to lower. */
static void le_lx_eq_fit_score(le_lx_eq_fitter* f) {
  for (int i = 0; i < f->n; ++i) f->tenth[i] = !(f->want[i] > f->loud - 40.0);
  f->cost = le_lx_eq_fit_pass(f, f->x, 0, 0, f->n);
  f->lambda = 1e-3;
  f->step = 0;
  f->stage = LE_LX_EQ_FIT_JACOBIAN;
}

/* Runs [f] on for at most [units] of work (LE_LX_EQ_FIT_UNITS); returns 1
 * once its design is final, in f->x. */
static int le_lx_eq_fit_run(le_lx_eq_fitter* f, int units) {
  while (units > 0) {
    if (f->stage == LE_LX_EQ_FIT_SETUP) {
      le_lx_eq_fit_setup(f);
      --units;
      continue;
    }
    if (f->stage == LE_LX_EQ_FIT_SCORE) {
      le_lx_eq_fit_score(f);
      --units;
      continue;
    }
    if (f->stage == LE_LX_EQ_FIT_JACOBIAN) {
      if (f->at == 0) {
        if (f->step >= LE_LX_EQ_FIT_STEPS) return 1;
        memset(f->h, 0, sizeof(f->h));
        memset(f->g, 0, sizeof(f->g));
      }
      const int to =
          f->at + LE_LX_EQ_FIT_SPAN < f->n ? f->at + LE_LX_EQ_FIT_SPAN : f->n;
      le_lx_eq_fit_pass(f, f->x, 1, f->at, to);
      f->at = to;
      if (to == f->n) {
        f->at = 0;
        f->stage = LE_LX_EQ_FIT_TRY;
      }
      --units;
      continue;
    }
    /* LE_LX_EQ_FIT_TRY: one damped step, a unit whether or not it is kept;
     * with no damping left that lowers the error, the design is final. */
    if (!(f->lambda < 1e8)) return 1;
    --units;
    double m[5][5], v[5], xn[5];
    for (int a = 0; a < 5; ++a) {
      for (int b = 0; b < 5; ++b) m[a][b] = a >= b ? f->h[a][b] : f->h[b][a];
      m[a][a] += f->lambda * (f->h[a][a] + 1e-15);
      v[a] = -f->g[a];
    }
    if (le_lx_eq_solve5(m, v)) {
      for (int a = 0; a < 5; ++a) xn[a] = f->x[a] + v[a];
      if (le_lx_eq_stable(xn[3], xn[4])) {
        const double cn = le_lx_eq_fit_pass(f, xn, 0, 0, f->n);
        if (cn < f->cost) {
          const int done = cn > f->cost * (1.0 - LE_LX_EQ_FIT_DONE);
          memcpy(f->x, xn, sizeof(xn));
          f->cost = cn;
          f->lambda = f->lambda * 0.25 > 1e-9 ? f->lambda * 0.25 : 1e-9;
          if (done) return 1;
          f->step += 1;
          f->stage = LE_LX_EQ_FIT_JACOBIAN;
          continue;
        }
      }
    }
    f->lambda *= 4.0;
  }
  return 0;
}

/* A lane mask for le_lx_eq_d2: all ones where a comparison holds. */
typedef int64_t le_lx_eq_m2 __attribute__((vector_size(16)));

/* The samples' copy of [s]'s running coefficients. */
static inline void le_lx_eq_widen(le_lx_eq_section* s) {
  for (int k = 0; k < 5; ++k) s->cd[k] = (double)s->c[k];
}

/* Section [s]'s coefficients from design [o]: a section that is off, or a
 * bell or shelf at 0 dB, keeps its poles and takes the same numerator, so
 * it passes the input. Once the EQ is live (le_lx_eq_live) they wait for
 * the next crossfade; before that they land at once. */
static void le_lx_eq_put(le_lx_eq_section* s, int live, const double o[5],
                         int on) {
  const double a1 = o[3], a2 = o[4];
  const float a1f = (float)a1;
  const float a2f = (float)a2;
  float c[5];
  if (!on) { /* the numerator equals the denominator: the input */
    c[0] = 1.0f;
    c[1] = (float)(-a1);
    c[2] = (float)(-a2);
  } else {
    c[0] = (float)o[0];
    c[1] = (float)o[1];
    c[2] = (float)o[2];
  }
  c[3] = a1f;
  c[4] = a2f;
  if (live) { /* the next crossfade goes to it */
    memcpy(s->pending, c, sizeof(c));
    s->pending_on = (uint8_t)on;
    s->designs += 1;
    return;
  }
  memcpy(s->c, c, sizeof(c));
  le_lx_eq_widen(s);
  memcpy(s->next, c, sizeof(c));
  memset(s->diff, 0, sizeof(s->diff));
  memcpy(s->pending, c, sizeof(c));
  s->on = s->next_on = s->pending_on = (uint8_t)on;
}

/* Section [s]'s design (le_lx_eq_coefs). Below 48 kHz ([ratio] set) a
 * section that runs is matched to its 48 kHz design (le_lx_eq_fit_start),
 * which takes far longer than the design: the request waits in the
 * section, and le_lx_eq_begin matches it over the next blocks, a bounded
 * share of the work each block, starting once the section can start a
 * crossfade. Before the EQ is live the plain design lands at once
 * meanwhile, and the matched one crossfades in after it. */
static void le_lx_eq_design(le_lx_eq_section* s, int live, float w, float q,
                            float gain, int type, int on, double ratio) {
  double o[5];
  on = le_lx_eq_coefs(w, q, gain, type, on, o);
  s->req += 1;
  if (on && ratio > 0.0) {
    s->fit = 1;
    s->fit_w = w;
    s->fit_q = q;
    s->fit_gain = gain;
    s->fit_type = (uint8_t)type;
    /* A design made earlier that no crossfade has started is replaced. */
    s->designs = s->faded;
    if (live) return;
  } else {
    s->fit = 0;
  }
  le_lx_eq_put(s, live, o, on);
}

void le_lx_eq_prepare(le_lx_eq* e, float fs, int nph) {
  memset(e, 0, sizeof(*e));
  e->nph = nph < 1 ? 1 : nph > LE_LX_EQ_PHASES ? LE_LX_EQ_PHASES : nph;
  /* Below 48 kHz each design follows its 48 kHz response (le_lx_eq_begin);
   * at 48 kHz, and at 96 kHz on alternate samples, it is the 48 kHz one. */
  e->ratio = fs < 48000.0f ? (double)fs / 48000.0 : 0.0;
  const float isr = 1.0f / fs;
  e->w2 = isr + isr;
  for (int i = 0; i < LE_LX_EQ_SECTIONS; ++i) {
    le_lx_eq_section_init(&e->sec[i], fs);
  }
  e->fit.sec = LE_LX_EQ_SECTIONS - 1; /* the first match looks from 0 */
}

void le_lx_eq_live(le_lx_eq* e) { e->live = 1; }

float le_lx_eq_law(float v, float lo, float hi, int exponential) {
  if (exponential) return expf(v * logf(hi / lo)) * lo;
  return lo + (hi - lo) * v;
}

void le_lx_eq_cut(le_lx_eq* e, int s, float hz, int on) {
  le_lx_eq_design(&e->sec[s], e->live, e->w2 * hz, 1.41400003f, 0.0f,
                  s == LE_LX_EQ_LOW_CUT ? LE_LX_HP2 : LE_LX_LP2, on, e->ratio);
}

void le_lx_eq_band(le_lx_eq* e, int s, int shelf, float hz, float q,
                   float db) {
  int type = LE_LX_BELL;
  if (shelf && s == LE_LX_EQ_LOW) type = LE_LX_LOW_SHELF;
  if (shelf && s == LE_LX_EQ_HIGH) type = LE_LX_HIGH_SHELF;
  le_lx_eq_design(&e->sec[s], e->live, e->w2 * hz, 1.0f / q, db, type, 1,
                  e->ratio);
}

/* Below 48 kHz, the block's share of the match (le_lx_eq_fit_run): the
 * fit under way runs on, or one starts on the next section after the last
 * one matched whose request waits and that is not crossfading. A finished
 * design goes to its section's next crossfade unless a design made at once
 * replaced its request meanwhile; a newer request waits for the next
 * match. */
static void le_lx_eq_fit_block(le_lx_eq* e) {
  le_lx_eq_fitter* f = &e->fit;
  int units = LE_LX_EQ_FIT_UNITS;
  if (f->stage == LE_LX_EQ_FIT_IDLE) {
    for (int i = 1; i <= LE_LX_EQ_SECTIONS; ++i) {
      const int sec = (f->sec + i) % LE_LX_EQ_SECTIONS;
      const le_lx_eq_section* s = &e->sec[sec];
      if (s->fit && !s->fading) {
        le_lx_eq_fit_start(f, s, sec, e->ratio);
        break;
      }
    }
    if (f->stage == LE_LX_EQ_FIT_IDLE) return;
  }
  if (!le_lx_eq_fit_run(f, units)) return;
  f->stage = LE_LX_EQ_FIT_IDLE;
  le_lx_eq_section* s = &e->sec[f->sec];
  if (s->req == f->req) {
    s->fit = 0;
  } else if (!s->fit) {
    return; /* a design made at once replaced it */
  }
  le_lx_eq_put(s, 1, f->x, 1);
}

/* The end of the last block, for each section: a crossfade that has
 * arrived ends there, and a design that arrived while none ran starts one.
 * Below 48 kHz the match runs its share first. States under 1e-15 are
 * flushed. */
void le_lx_eq_begin(le_lx_eq* e) {
  if (e->ratio > 0.0) le_lx_eq_fit_block(e);
  for (int i = 0; i < LE_LX_EQ_SECTIONS; ++i) {
    le_lx_eq_section* s = &e->sec[i];
    if (!s->fading) {
      if (s->designs != s->faded) {
        s->g = 1.0f;
        s->faded = s->designs;
        s->fading = 1;
        for (int k = 0; k < 5; ++k) s->diff[k] = s->c[k] - s->pending[k];
        memcpy(s->next, s->pending, sizeof(s->next));
        s->next_on = s->pending_on;
      }
    } else if (s->g == 0.0f) {
      /* A section that has faded to off clears its state, so it comes back
       * from silence. The Looper X's keeps its last state and resumes from
       * it, which thumps when a band is switched back on. */
      s->fading = 0;
      memcpy(s->c, s->next, sizeof(s->c));
      le_lx_eq_widen(s);
      s->on = s->next_on;
      if (!s->on) memset(s->s, 0, sizeof(s->s));
    }
    /* Each lane as fabs(v) < 1e-15 tests it: -1e-15 < v < 1e-15. */
    const le_lx_eq_d2 lo = {-1e-15, -1e-15}, hi = {1e-15, 1e-15};
    for (int ph = 0; ph < e->nph; ++ph) {
      for (int j = 0; j < 2; ++j) {
        const le_lx_eq_d2 v = s->s[ph][j];
        const le_lx_eq_m2 tiny = (v > lo) & (v < hi);
        s->s[ph][j] = (le_lx_eq_d2)((le_lx_eq_m2)v & ~tiny);
      }
    }
  }
}

typedef float le_lx_eq_f2 __attribute__((vector_size(8)));

/* Both sides at once: each lane runs the side's own arithmetic, in the
 * scalar order, and rounds to float between sections as it does. The
 * pair is carried as floats between sections and widened where a section
 * takes it, so the last section's rounding is the output's. */
LE_LX_INLINE void le_lx_eq_run(le_lx_eq* e, float* l, float* r) {
  le_lx_eq_f2 xf = {*l, *r};
  const int ph = e->ph;
  for (int i = 0; i < LE_LX_EQ_SECTIONS; ++i) {
    le_lx_eq_section* s = &e->sec[i];
    if (s->fading && ph == 0) { /* once per design-rate sample */
      float g = s->g + (-0.200000003f - s->g) * s->rate;
      if (g < 0.0f) g = 0.0f;
      s->g = g;
      for (int k = 0; k < 5; ++k) s->c[k] = s->next[k] + g * s->diff[k];
      le_lx_eq_widen(s);
    } else if (!s->fading && !s->on) {
      continue;
    }
    const le_lx_eq_d2 b0 = {s->cd[0], s->cd[0]}, b1 = {s->cd[1], s->cd[1]};
    const le_lx_eq_d2 b2 = {s->cd[2], s->cd[2]}, a1 = {s->cd[3], s->cd[3]};
    const le_lx_eq_d2 a2 = {s->cd[4], s->cd[4]};
    le_lx_eq_d2* z = s->s[ph];
    const le_lx_eq_d2 x = __builtin_convertvector(xf, le_lx_eq_d2);
#if defined(__aarch64__)
    /* A coefficient times an input is a float times a float, which a
     * double holds exactly: a fused multiply-add of it rounds once, as the
     * add after it does, so the sums come out the same in fewer steps. */
    const le_lx_eq_d2 y = vfmaq_f64(z[0], b0, x);
    const le_lx_eq_d2 n1 = vfmaq_f64(a2 * y, b2, x);
    z[0] = vfmaq_f64(a1 * y, b1, x) + z[1];
#else
    const le_lx_eq_d2 y = z[0] + b0 * x;
    const le_lx_eq_d2 n1 = a2 * y + b2 * x;
    z[0] = a1 * y + b1 * x + z[1];
#endif
    z[1] = n1;
    xf = __builtin_convertvector(y, le_lx_eq_f2);
  }
  if (++e->ph >= e->nph) e->ph = 0;
  *l = xf[0];
  *r = xf[1];
}

void le_lx_eq_tick(le_lx_eq* e, float* l, float* r) { le_lx_eq_run(e, l, r); }

void le_lx_eq_kprocess(void* ks, float* l, float* r) {
  float x0 = fx_sanitize(*l), x1 = fx_sanitize(*r);
  le_lx_eq_run((le_lx_eq*)ks, &x0, &x1);
  *l = x0;
  *r = x1;
}
