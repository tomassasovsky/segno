/* The Looper X's vinyl: see engine_fx_lx_vinyl.h. Every multiply and add
 * rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_vinyl.h"

#include <float.h>
#include <math.h>
#include <string.h>

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

void le_lx_vinyl_set(le_lx_vinyl* v, int param, float x) {
  v->p[param] = x;
  switch (param) {
    case 0:
    case 2: { /* Drive and Reso */
      float d = v->p[0];
      const float reso = v->p[2];
      float q = 1.0f;
      float g = 1.0f;
      d = d * d;
      q = q - reso * 0.699999988f;
      g = g - reso * 0.300000012f;
      d = d * 16.0f;
      v->q = q;
      v->drive = g * d;
      break;
    }
    case 1: { /* Freq: 50 .. 5000 Hz */
      float e = expf(x * logf(5000.0f / 50.0f));
      float k = 50.0f * 6.28318548f;
      k = k * v->inv_fs;
      e = k * e;
      if (!(e <= 1.0f)) e = 1.0f;
      v->f = e;
      break;
    }
    case 3: v->sat = 1.0f - x * x; break;
    case 4: v->wide = (x >= 0.5f) ? -1.0f : 1.0f; break;
    case 5: { /* Noise */
      float l;
      if (x < 0.5f) {
        l = x * x;
      } else {
        float t = x - 0.5f;
        t = t * t;
        l = 0.25f + t * 10.0f;
      }
      v->lvl_t = l;
      v->crk_reset = 1;
      break;
    }
    case 6: /* Density */
      v->dens_t = expf(1.69000006f - x * 4.69000006f);
      v->dens_g = 40.0f;
      v->dens_p = 0.00999999978f + x * 0.0700000003f;
      break;
    case 7: { /* Tone: 3500 .. 14000 Hz */
      v->ck_spread = 0.159999996f + x * 0.5f;
      v->ck_q = 0.349999994f + x * 0.349999994f;
      float e = expf(x * logf(14000.0f / 3500.0f));
      v->crk_reset = 1;
      const float k = v->inv_fs * 3500.0f;
      e = k * e;
      const float t = 6.69999981f - e * 8.0f;
      v->tone = t * e;
      break;
    }
    case 8: break; /* Pops: read where a pop fires */
    case 9: {      /* Hold: 0.01 .. 10 s */
      const float e = expf(x * logf(10.0f / 0.00999999978f));
      float k = v->fs * 0.00999999978f;
      k = k * e;
      v->hold = (int32_t)k;
      break;
    }
    case 10: { /* Release */
      float e = expf(5.44000006f - x * 6.90770006f);
      e = -(v->inv_fs * e);
      v->rel = expf(e);
      break;
    }
    default: break;
  }
}

void le_lx_vinyl_prepare(le_lx_vinyl* v, float fs, const float* p,
                         uint32_t seed) {
  memset(v, 0, sizeof(*v));
  le_lx_srand(&v->rng, seed);
  v->fs = fs;
  v->inv_fs = 1.0f / fs;
  v->ck_q = 0.5f;
  v->rb_f = v->inv_fs * 500.0f;
  for (int k = 0; k < LE_LX_VINYL_PARAMS; ++k) le_lx_vinyl_set(v, k, p[k]);
  v->lvl = 0.0f;
  v->hold_cnt = v->hold;
  v->rb_lvl = v->lvl_t * 0.25f;
  const int32_t r = le_lx_rand_next(&v->rng);
  const float to_s = v->fs * 4.65661287e-10f;
  v->pop_at = -1;
  v->pop = 0.0f;
  v->pop_gate = 0.0f;
  v->lim = 0.0f;
  v->pop_k = v->inv_fs * 32.0f;
  const float s0 = -10.0f / v->fs;
  const float s = (float)r * to_s;
  v->pop_cnt = (int32_t)s;
  v->lim_k = 1.0f - expf(s0);
}

void le_lx_vinyl_begin(le_lx_vinyl* v) {
  if (v->crk_reset) {
    v->crk_reset = 0;
    v->crk_cnt = 0;
  } else {
    const float c = (float)v->crk_cnt;
    const float lim = v->fs * v->dens_t;
    if (!(c <= lim)) v->crk_cnt = 0;
  }
  const float cap = v->lvl * 0.400000006f;
  if (v->rb_lvl > cap) v->rb_lvl = cap;
}

void le_lx_vinyl_tick(le_lx_vinyl* v, float* l, float* r) {
  const float xl = *l + 9.99999994e-09f;
  const float xr = *r + 9.99999994e-09f;
  /* the gate */
  const float a = fabsf(xl + xr);
  if (a <= 0.00300000003f) {
    if (v->hold_cnt < v->hold) {
      v->hold_cnt = v->hold_cnt + 1;
    } else {
      v->lvl = v->lvl * v->rel;
    }
  } else {
    const float t = v->lvl_t;
    v->hold_cnt = 0;
    const float low = t * 0.200000003f;
    v->lvl = t;
    if (v->rb_lvl < low) v->rb_lvl = t * 0.400000006f;
  }
  /* the filter, and the drive's rectifier and square law */
  float hl = xl - v->lp[0];
  float hr = xr - v->lp[1];
  const float g_r = v->drive * v->wide;
  hl = hl - v->q * v->bp[0];
  hr = hr - v->q * v->bp[1];
  const float bl = v->bp[0] + v->f * hl;
  const float sl = hl * hl;
  float al = fabsf(hl);
  float ar = fabsf(hr);
  const float br = v->bp[1] + v->f * hr;
  const float sr = hr * hr;
  const float ql = sl * 4.0f - al;
  v->bp[0] = bl;
  v->lp[0] = v->lp[0] + v->f * bl;
  const float qr = sr * 4.0f - ar;
  v->lp[1] = v->lp[1] + v->f * br;
  v->bp[1] = br;
  al = al + ql * v->sat;
  ar = ar + qr * v->sat;
  const float yl = xl + al * v->drive;
  const float yr = xr + g_r * ar;
  /* the noise: one draw a frame, more at a pop and at a crackle */
  const int32_t rn = le_lx_rand_next(&v->rng);
  float u = (float)rn * 0x1p-31f;
  const int32_t pc = v->pop_cnt - 1;
  v->pop_cnt = pc;
  int pop = 0;
  if (pc < 0) { /* the next pop */
    float k = v->p[8];
    const float um = u - 0.5f;
    k = k * k;
    float next = u + 0.800000012f;
    k = k * 4.0f;
    next = next * v->fs;
    k = k * v->lvl;
    v->pop_cnt = (int32_t)next;
    v->pop = v->pop + k * um;
    pop = 1;
  } else if (pc == v->pop_at) { /* the second pop inside the countdown */
    float k = v->p[8];
    const float um = u - 0.5f;
    k = k * k;
    k = k * 4.0f;
    k = k * v->lvl;
    v->pop = v->pop + k * um;
    pop = 1;
  }
  if (pop) { /* where the pop goes, and whether a second one comes */
    const int32_t r2 = le_lx_rand_next(&v->rng);
    const float rf = (float)r2;
    const float u2 = rf * 4.65661287e-10f;
    u = u2;
    if (rf > 1.61061274e+09f) {
      v->pop_at = -1;
      v->pop_gate = 1.0f;
    } else {
      const float span = v->fs * 0.0399999991f;
      const float when = 0.0199999996f + span * u2;
      const int32_t at = (int32_t)when;
      v->pop_at = at;
      v->pop_gate = (at & 1) ? 1.0f : 0.0f;
    }
  }
  /* the rumble */
  const float gate = v->pop_gate;
  float pp = v->pop;
  float n = u - 0.5f;
  const float back = 9.99999994e-09f - pp;
  float rb = v->rb_bp + v->rb_lp;
  pp = pp + back * v->pop_k;
  rb = 9.99999994e-09f - rb;
  n = n + pp * gate;
  v->pop = pp;
  rb = rb + n * v->rb_lvl;
  const float rbp = v->rb_bp + rb * v->rb_f;
  const float rlp = v->rb_lp + v->rb_f * rbp;
  v->rb_bp = rbp;
  const float zl = yl + rlp;
  v->rb_lp = rlp;
  const float zr = yr + rlp;
  /* the crackle filters' inputs */
  float cl = 9.99999994e-09f;
  float cr = 9.99999994e-09f;
  if (!(v->dens_p <= u)) {
    float k = u - v->dens_p;
    k = k * v->dens_g;
    const float a1 = rbp * k;
    const float a2 = rlp * k;
    cl = a2 + a1;
    cr = a2 - a1;
  }
  const int32_t cc = v->crk_cnt - 1;
  v->crk_cnt = cc;
  if (cc < 0) { /* a crackle */
    const float lv = v->lvl;
    const float lv4 = lv * 0.400000006f;
    const float u2 = u * u;
    const float um = u - 1.0f;
    float next = v->fs;
    float spread = 1.0f;
    const float size = lv * u2;
    next = next * v->dens_t;
    const float pull = lv4 * u - v->rb_lvl;
    spread = spread + um * v->ck_spread;
    next = next * u2;
    next = next * u2;
    v->ck_f = spread * v->tone;
    v->rb_lvl = v->rb_lvl + pull * 0.330000013f;
    v->crk_cnt = (int32_t)next;
    const int32_t ra = le_lx_rand_next(&v->rng);
    const int32_t rb2 = le_lx_rand_next(&v->rng);
    float fa = (float)ra;
    float fb = (float)rb2;
    fa = fa * 4.65661287e-10f;
    fb = fb * 4.65661287e-10f;
    fa = fa * fa;
    fb = fb * fb;
    cl = fa * size;
    cr = fb * size;
  }
  /* the crackle filters, with the pops the gate sends them */
  const float p1 = (1.0f - v->pop_gate) * v->pop;
  const float s3 = v->ck[0][1] + v->ck[0][0] * v->ck_q;
  const float s11 = v->ck[1][1] + v->ck_q * v->ck[1][0];
  cl = cl - s3;
  cr = cr - s11;
  cl = cl + p1;
  cr = cr + p1;
  const float k1 = v->ck[0][0] + cl * v->ck_f;
  const float k2 = v->ck[1][0] + cr * v->ck_f;
  const float o1 = v->ck[0][1] + v->ck_f * k1;
  v->ck[0][0] = k1;
  const float o2 = v->ck[1][1] + v->ck_f * k2;
  v->ck[1][0] = k2;
  float ol = zl + o1;
  v->ck[0][1] = o1;
  v->ck[1][1] = o2;
  float orr = zr + o2;
  if (!(fabsf(ol) + fabsf(orr) <= FLT_MAX)) {
    /* An input too large for the curve to square: the frame is silent, and
     * the limiter's envelope stays a number. */
    ol = 0.0f;
    orr = 0.0f;
  }
  /* the limiter */
  float m = fabsf(ol) + 0.00999999978f;
  const float mr = fabsf(orr);
  if (m < mr) m = mr;
  if (!(m > v->lim)) {
    const float t = 0.99000001f - v->lim;
    m = v->lim + t * v->lim_k;
  }
  v->lim = m;
  if (m > 1.0f) {
    const float gk = 1.0f / m;
    ol = ol * gk;
    orr = orr * gk;
  }
  *l = ol * 0.5f;
  *r = orr * 0.5f;
}
