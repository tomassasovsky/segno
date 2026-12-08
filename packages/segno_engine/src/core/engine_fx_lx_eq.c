/* The Looper X's parametric EQ: see engine_fx_lx_eq.h. Every multiply and
 * add rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_eq.h"

#include <math.h>
#include <string.h>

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
  s->next[0] = 1.0f;
  s->pending[0] = 1.0f;
  s->rate = 89.3760071f / (fs < 32000.0f ? 32000.0f : fs);
}

/* Section [s]'s coefficients for [type] at [w] (the share of Nyquist),
 * [q] (1 / Q; for the cuts their own) and [gain] dB. A section that is off,
 * or a bell or shelf at 0 dB, keeps its poles and takes the same numerator:
 * it passes the input. Once the EQ is live (le_lx_eq_live), the design
 * waits for the next crossfade; before that it lands at once. */
static void le_lx_eq_design(le_lx_eq_section* s, int live, float w, float q,
                            float gain, int type, int on) {
  if (w < 9.99999975e-05f) w = 9.99999975e-05f;
  if (w > 0.999000013f) w = 0.999000013f;
  if (q < 0.00039999999f) q = 0.00039999999f;
  if (q > 5.0f) q = 5.0f;
  if (gain < -48.0f) gain = -48.0f;
  if (gain > 48.0f) gain = 48.0f;
  if (gain > -0.100000001f && gain < 0.100000001f) gain = 0.0f;
  float a2f;
  double b0, b1, b2;
  double a1 = 0.0, a2 = 0.0;
  switch (type) {
    case LE_LX_LP2:
    case LE_LX_HP2: { /* sin(w pi) q sets the damping */
      const float sn = sinf(w * 3.14159274f), cs = cosf(w * 3.14159274f);
      const float a = sn * q;
      const double dc = (double)cs, da = (double)a;
      a2 = (da - 2.0) / (da + 2.0);
      a2f = (float)a2;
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
      a2f = (float)a2;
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
      a2f = (float)a2;
      break;
    }
  }
  const float a1f = (float)a1;
  float c[5];
  if (!on) { /* the numerator equals the denominator: the input */
    c[0] = 1.0f;
    c[1] = (float)(-a1);
    c[2] = (float)(-a2);
  } else {
    c[0] = (float)b0;
    c[1] = (float)b1;
    c[2] = (float)b2;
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
  memcpy(s->next, c, sizeof(c));
  memset(s->diff, 0, sizeof(s->diff));
  memcpy(s->pending, c, sizeof(c));
  s->on = s->next_on = s->pending_on = (uint8_t)on;
}

void le_lx_eq_prepare(le_lx_eq* e, float fs, int nph) {
  memset(e, 0, sizeof(*e));
  e->nph = nph < 1 ? 1 : nph > LE_LX_EQ_PHASES ? LE_LX_EQ_PHASES : nph;
  const float isr = 1.0f / fs;
  e->w2 = isr + isr;
  for (int i = 0; i < LE_LX_EQ_SECTIONS; ++i) {
    le_lx_eq_section_init(&e->sec[i], fs);
  }
}

void le_lx_eq_live(le_lx_eq* e) { e->live = 1; }

float le_lx_eq_law(float v, float lo, float hi, int exponential) {
  if (exponential) return expf(v * logf(hi / lo)) * lo;
  return lo + (hi - lo) * v;
}

void le_lx_eq_cut(le_lx_eq* e, int s, float hz, int on) {
  le_lx_eq_design(&e->sec[s], e->live, e->w2 * hz, 1.41400003f, 0.0f,
                  s == LE_LX_EQ_LOW_CUT ? LE_LX_HP2 : LE_LX_LP2, on);
}

void le_lx_eq_band(le_lx_eq* e, int s, int shelf, float hz, float q,
                   float db) {
  int type = LE_LX_BELL;
  if (shelf && s == LE_LX_EQ_LOW) type = LE_LX_LOW_SHELF;
  if (shelf && s == LE_LX_EQ_HIGH) type = LE_LX_HIGH_SHELF;
  le_lx_eq_design(&e->sec[s], e->live, e->w2 * hz, 1.0f / q, db, type, 1);
}

/* The end of the last block, for each section: a crossfade that has
 * arrived ends there, and a design that arrived while none ran starts one.
 * States under 1e-15 are flushed. */
void le_lx_eq_begin(le_lx_eq* e) {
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
      /* A section that fades to off keeps its last state, which it resumes
       * from when it comes back: the Looper X's does the same. */
      s->fading = 0;
      memcpy(s->c, s->next, sizeof(s->c));
      s->on = s->next_on;
    }
    for (int ph = 0; ph < e->nph; ++ph) {
      for (int k = 0; k < 2; ++k) {
        for (int j = 0; j < 2; ++j) {
          if (fabs(s->s[ph][k][j]) < 1e-15) s->s[ph][k][j] = 0.0;
        }
      }
    }
  }
}

void le_lx_eq_tick(le_lx_eq* e, float* l, float* r) {
  float x[2] = {*l, *r};
  const int ph = e->ph;
  for (int i = 0; i < LE_LX_EQ_SECTIONS; ++i) {
    le_lx_eq_section* s = &e->sec[i];
    if (s->fading && ph == 0) { /* once per design-rate sample */
      float g = s->g + (-0.200000003f - s->g) * s->rate;
      if (g < 0.0f) g = 0.0f;
      s->g = g;
      for (int k = 0; k < 5; ++k) s->c[k] = s->next[k] + g * s->diff[k];
    } else if (!s->fading && !s->on) {
      continue;
    }
    const double b0 = (double)s->c[0], b1 = (double)s->c[1];
    const double b2 = (double)s->c[2], a1 = (double)s->c[3];
    const double a2 = (double)s->c[4];
    for (int ch = 0; ch < 2; ++ch) {
      double* z = s->s[ph][ch];
      const double xd = (double)x[ch];
      const double y = z[0] + b0 * xd;
      const double n1 = a2 * y + b2 * xd;
      z[0] = a1 * y + b1 * xd + z[1];
      z[1] = n1;
      x[ch] = (float)y;
    }
  }
  if (++e->ph >= e->nph) e->ph = 0;
  *l = x[0];
  *r = x[1];
}
