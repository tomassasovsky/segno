/* The Looper X's degrade: see engine_fx_lx_degrade.h. Every multiply and
 * add rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_degrade.h"

#include <math.h>
#include <string.h>

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_degrade_tables.inc"

/* A float to an int, toward zero, saturating, NaN to 0: the conversion
 * the quantiser runs. */
static inline float le_lx_trunc(float x) {
  if (x != x) return 0.0f;
  if (x >= 2147483648.0f) return 2147483648.0f;
  if (x <= -2147483648.0f) return -2147483648.0f;
  return (float)(int32_t)x;
}

/* A list control's choice: round(count v), at most count. */
static int le_lx_choice(float v, int count) {
  int i = (int)((float)count * v + 0.5f);
  if (i > count) i = count;
  return i;
}

/* One LFO step, once an envelope period. Returns the wave's value. */
static float le_lx_degrade_lfo_step(le_lx_degrade_lfo* o, le_lx_rand* g) {
  float p = o->ph + o->inc;
  if (p <= 1.0f) {
    o->ph = p;
  } else {
    p = p - 1.0f;
    o->rd = o->rv;
    o->ph = p;
    const int32_t r = le_lx_rand_next(g);
    const float u = (float)r * 0x1p-31f;
    o->rv = u;
    o->rd = o->rd - u;
  }
  switch (o->wave) {
    case 0: { /* Sine: two parabolas */
      const float x = o->ph;
      if (x >= 0.5f) {
        float t = x - 0.75f;
        t = t * t;
        return t * 8.0f;
      }
      const float a = x - 0.25f;
      const float b = 0.25f - x;
      const float s = a * 8.0f;
      return 1.0f + s * b;
    }
    case 1: { /* Tri */
      float x = o->ph;
      if (x >= 0.5f) x = 1.0f - x;
      return x + x;
    }
    case 2: return o->ph;                            /* Saw */
    case 3: return o->ph >= 0.5f ? 0.0f : 1.0f;      /* Square */
    case 4: return o->rv <= 0.5f ? 0.0f : 1.0f;      /* Morse */
    case 5: return o->rv;                            /* S&H */
    default: {                                       /* Random */
      const float t = 1.0f - o->ph;
      return o->rv + t * o->rd;
    }
  }
}

void le_lx_degrade_set(le_lx_degrade* d, int k, float v) {
  d->p[k] = v;
  switch (k) {
    case 0: { /* BitDepth */
      const float sq = v * v;
      const float e = expf(sq * 15.9420004f);
      d->levels = e;
      d->qstep = (e >= 4.0f) ? 1.0f / e : 0.25f;
      break;
    }
    case 1: d->drv_t = expf(v * 4.60500002f); break; /* Clip */
    case 2: {                                         /* Rectify */
      const float a = v - 1.0f;
      const float b = v * 0.666670024f;
      d->rect_t = v + a * b;
      break;
    }
    case 3: d->noise = v * v; break;
    case 4: { /* SampleRate: the period's log */
      const float l = logf(d->inv_fs * 500.0f);
      d->lper0 = -l - 4.60516977f * v;
      break;
    }
    case 5: d->aa = v >= 0.5f; break;
    case 6: {
      const float e = expf((v - 0.5f) * 2.77259994f);
      d->pre_k = e * 3.20000005f;
      break;
    }
    case 7: {
      const float e = expf((v - 0.5f) * 2.77259994f);
      d->post_k = e * 3.20000005f;
      break;
    }
    case 8: break; /* LfoSync: not modelled */
    case 9: {      /* LfoRate: 1 + (v - 0.5) (1.98 + 64.08 (v - 0.5)^2) Hz */
      float hz;
      const float c = v - 0.5f;
      if (v < 0.5f) {
        hz = 1.0f + c * 1.98000002f;
      } else {
        const float s = 1.98000002f + (c * c) * 64.0800018f;
        hz = 1.0f + s * c;
      }
      hz = hz * d->inv_fs;
      float s = (float)d->env_per * hz;
      if (d->lfo.wave > 3) s = s + s;
      d->lfo.inc = s;
      break;
    }
    case 10:
      d->lfo.wave = le_lx_choice(v, 6);
      le_lx_degrade_set(d, 9, d->p[9]);
      break;
    case 11: {
      float s = v + v;
      s = s - 1.0f;
      float t = s * s;
      t = t * 4.60516977f;
      d->lfo_depth = t * s;
      break;
    }
    case 12: {
      float e = expf(10.0f - v * 9.0f);
      e = expf(-(d->inv_fs * e));
      d->att = 1.0f - e;
      break;
    }
    case 13: {
      float e = expf(10.0f - v * 9.0f);
      e = expf(-(d->inv_fs * e));
      d->rel = 1.0f - e;
      break;
    }
    case 14: {
      const float s = v - 0.5f;
      const float t = s * 36.8413582f;
      d->env_depth = fabsf(s) * t;
      break;
    }
    case 15: d->mix_t = v; break;
    case 16: { /* DcBias: 0.001 .. 0.5 on a square law */
      const float lo = 0.00100000005f;
      const float hi = 0.5f;
      const float sq = v * v;
      d->qoff = (lo + (hi - lo) * sq) + 100.0f;
      break;
    }
    default: break;
  }
}

void le_lx_degrade_prepare(le_lx_degrade* d, float fs, const float* p,
                           uint32_t seed) {
  memset(d, 0, sizeof(*d));
  le_lx_srand(&d->rng, seed);
  d->fs = fs;
  d->inv_fs = 1.0f / fs;
  d->rate = d->inv_fs * 32.0f;
  d->env_cnt = 1;
  d->ph = LE_LX_DEGRADE_PHASE;
  d->per_max = d->fs * 0.0022727272f;
  d->env_per = (int)(d->fs * 0.000730000029f);
  d->dc_k = d->inv_fs * 100.0f;
  for (int k = 0; k < LE_LX_DEGRADE_PARAMS; ++k) le_lx_degrade_set(d, k, p[k]);
  const float c = d->drv_t;
  d->drv = c;
  d->mix = d->mix_t;
  d->rect = d->rect_t;
  d->drv_inv = (c <= 4.0f) ? 0.5f / c : 0.125f;
  /* The first hold period is the period's log, not the period, raised to
   * 1: the Looper X's starts so. The first tick (env_cnt 1) sets the real
   * period, so only the first block's anti-aliasing and post filter gains,
   * which le_lx_degrade_begin works out from it, see this one. Kept for
   * the match. */
  float l = d->lper0;
  if (!(l >= 1.0f)) l = 1.0f;
  d->per = l;
}

/* A take's step into a ring: slots idx..15 then 0..idx-1, the table read
 * at phase ip (fraction fr) of each tap. ip is 0 to 64: at 64 (a take
 * exactly on a sample, fr 0) the last tap reads [1024] and [1025]. */
static void le_lx_degrade_step(float* ring, int idx, int ip, float fr,
                               float step) {
  int t = ip;
  for (int j = idx; j < 16; ++j, t += 64) {
    float a = LE_LX_DEGRADE_STEP[t];
    float b = LE_LX_DEGRADE_STEP[t + 1];
    b = b - a;
    a = a + b * fr;
    ring[j] = ring[j] + a * step;
  }
  for (int j = 0; j < idx; ++j, t += 64) {
    float a = LE_LX_DEGRADE_STEP[t];
    float b = LE_LX_DEGRADE_STEP[t + 1];
    b = b - a;
    a = a + b * fr;
    ring[j] = ring[j] + a * step;
  }
}

/* Noise and Clip on a take. */
static void le_lx_degrade_noise_clip(le_lx_degrade* d, float* xl, float* xr) {
  const int32_t r = le_lx_rand_next(&d->rng);
  const float rf = (float)r;
  const float n1 = rf * 4.65661287e-10f;
  const float pl = d->noise * *xl;
  const float pr = d->noise * *xr;
  const float n2 = (rf > 1.07374182e+09f) ? n1 - 0.5f : n1 + 0.5f;
  const float a = n1 - 1.0f;
  const float b = n2 - 1.0f;
  float yl = *xl + a * pl;
  float yr = *xr + b * pr;
  yl = d->drv * yl;
  yr = d->drv * yr;
  const float l1 = fabsf(yl + 1.0f) - fabsf(yl - 1.0f);
  const float r1 = fabsf(yr + 1.0f) - fabsf(yr - 1.0f);
  *xl = d->drv_inv * l1;
  *xr = d->drv_inv * r1;
}

/* The quantiser and the rectifier on a take. */
static float le_lx_degrade_quantise(const le_lx_degrade* d, float q) {
  q = le_lx_trunc(q);
  q = q - d->qoff;
  q = d->qstep * q;
  float t = fabsf(q);
  t = t + t;
  t = t - q;
  return q + t * d->rect;
}

void le_lx_degrade_begin(le_lx_degrade* d) {
  /* The end of the block before. */
  if (d->started) {
    if (!d->block_aa) {
      /* the band-limited path's states cleared, its rings stepped once */
      d->qprev[0] = d->qprev[1] = 0.0f;
      d->prev[0] = d->prev[1] = 0.0f;
      memset(d->pre, 0, sizeof(d->pre));
      memset(d->post, 0, sizeof(d->post));
      for (int ch = 0; ch < 2; ++ch) {
        d->ring[ch][d->ri[ch]] = 0.0f;
        d->ri[ch] = d->ri[ch] == 15 ? 0 : d->ri[ch] + 1;
      }
    }
    if (fabsf(d->dc[0]) < 9.99999994e-09f) d->dc[0] = 0.0f;
    if (fabsf(d->dc[1]) < 9.99999994e-09f) d->dc[1] = 0.0f;
  }
  d->started = 1;
  d->block_aa = d->aa;
  /* The block's glide steps. */
  const float rate = d->rate;
  int g = 0;
  int nz = 0;
  d->s_mix = (d->mix_t - d->mix) * rate;
  if (fabsf(d->s_mix) < 9.99999997e-07f) {
    d->mix = d->mix_t;
    d->s_mix = 0.0f;
  } else {
    g = 1;
  }
  d->s_drv = (d->drv_t - d->drv) * rate;
  if (fabsf(d->s_drv) < 9.99999997e-07f) {
    d->s_drv = 0.0f;
    d->drv = d->drv_t;
  } else {
    g = 1;
    nz = d->s_drv != 0.0f;
  }
  const float c = d->drv_t;
  const float it = (c <= 4.0f) ? 0.5f / c : 0.125f;
  d->s_inv = (it - d->drv_inv) * rate;
  if (fabsf(d->s_inv) < 9.99999997e-07f) {
    d->drv_inv = it;
    d->s_inv = 0.0f;
  } else {
    g = 1;
  }
  d->s_rect = (d->rect_t - d->rect) * rate;
  if (fabsf(d->s_rect) < 9.99999997e-07f) {
    d->s_rect = 0.0f;
    d->rect = d->rect_t;
  } else {
    g = 1;
  }
  if (c > 1.00999999f) nz = 1;
  if (!nz) nz = d->noise > 0.00999999978f;
  d->gliding = g;
  d->noisy = nz;
  if (d->aa) {
    const float iper = 1.0f / d->per;
    float g1 = iper * d->pre_k;
    d->iper = iper;
    float gp = iper * d->post_k;
    if (!(g1 <= 1.0f)) g1 = 1.0f;
    d->g1 = g1;
    d->g2 = g1 * 1.70000005f;
    if (!(gp <= 1.0f)) gp = 1.0f;
    d->gp = gp;
    d->gp2 = gp * 1.70000005f;
  }
}

/* The envelope and the LFO move the period: once an envelope period. */
static float le_lx_degrade_period(le_lx_degrade* d, float peak) {
  const float e = d->env;
  const float np = 9.99999994e-09f + peak * 0.899999976f;
  d->env_cnt = d->env_per;
  const float df = peak - e;
  const float k = (e < peak) ? d->att : d->rel;
  d->peak = np;
  d->env = e + df * k;
  const float lfo = le_lx_degrade_lfo_step(&d->lfo, &d->rng);
  float s = d->lper0 - d->env_depth * d->env;
  s = s - d->lfo_depth * lfo;
  return expf(s);
}

static void le_lx_degrade_tick_aa(le_lx_degrade* d, float* l, float* r) {
  const float xl = *l;
  const float xr = *r;
  float* pL = d->pre[0];
  float* pR = d->pre[1];
  /* the pre filter: stage 1, then stage 2 on this and stage 1's last */
  float s9 = pL[0] + pL[1];
  float s11 = pR[0] + pR[1];
  float s6 = pL[4] - pL[3];
  float s7 = pR[4] - pR[3];
  s9 = 9.99999994e-09f - s9;
  const int cnt = d->env_cnt - 1;
  d->env_cnt = cnt;
  s11 = 9.99999994e-09f - s11;
  s6 = s6 - pL[2] * 0.319999993f;
  s7 = s7 - pR[2] * 0.319999993f;
  s9 = s9 + xl;
  s11 = s11 + xr;
  const float g1 = d->g1;
  const float g2 = d->g2;
  const float a1l = pL[0] + s9 * g1;
  const float a1r = pR[0] + s11 * g1;
  const float b1l = pL[1] + a1l * g1;
  pL[0] = a1l;
  const float b1r = pR[1] + a1r * g1;
  pR[0] = a1r;
  s6 = s6 + b1l;
  pL[1] = b1l;
  s7 = s7 + b1r;
  pL[4] = b1l;
  pR[1] = b1r;
  pR[4] = b1r;
  const float a2l = pL[2] + s6 * g2;
  const float a2r = pR[2] + s7 * g2;
  const float yl = pL[3] + a2l * g2;
  pL[2] = a2l;
  const float yr = pR[3] + a2r * g2;
  pR[2] = a2r;
  pL[3] = yl;
  pR[3] = yr;
  float peak = d->peak;
  const float a = fabsf(yl + yr);
  if (peak < a) {
    peak = a;
    d->peak = a;
  }
  if (cnt == 0) {
    const float p = le_lx_degrade_period(d, peak);
    float ip;
    d->per = p;
    /* A period that is not a number (an input too large for the envelope)
     * is taken as 1, so the phase stays a number. */
    if (!(p >= 1.0f)) {
      ip = 1.0f;
      d->per = 1.0f;
    } else if (d->per_max >= p || p != p || d->per_max != d->per_max) {
      ip = 1.0f / p;
    } else {
      d->per = d->per_max;
      ip = 1.0f / d->per_max;
    }
    d->iper = ip;
    float n1 = ip * d->pre_k;
    float np = ip * d->post_k;
    if (!(n1 <= 1.0f)) n1 = 1.0f;
    d->g1 = n1;
    d->g2 = n1 * 1.70000005f;
    if (!(np <= 1.0f)) np = 1.0f;
    d->gp = np;
    d->gp2 = np * 1.70000005f;
  }
  const float ph = d->ph;
  const float ph1 = ph - 1.0f;
  d->ph = ph1;
  if (!(ph >= 1.0f)) {
    /* a take, ph1 in [-1, 0] samples back */
    float hl = yl + (yl - d->prev[0]) * ph1;
    float hr = yr + (yr - d->prev[1]) * ph1;
    if (d->noisy) le_lx_degrade_noise_clip(d, &hl, &hr);
    const float half = d->levels * 0.5f;
    const float ql = le_lx_degrade_quantise(d, d->qoff + hl * half);
    const float qr = le_lx_degrade_quantise(d, d->qoff + hr * half);
    float s14 = ph1 * -64.0f;
    /* 0 to 64 for any phase in [-1, 0]; held there, so no input reads
     * outside the table. */
    if (!(s14 >= 0.0f)) s14 = 0.0f;
    if (s14 > 64.0f) s14 = 64.0f;
    const int ip = (int32_t)s14;
    const float fr = s14 - (float)ip;
    le_lx_degrade_step(d->ring[0], d->ri[0], ip, fr, ql - d->qprev[0]);
    d->qprev[0] = ql;
    le_lx_degrade_step(d->ring[1], d->ri[1], ip, fr, qr - d->qprev[1]);
    d->qprev[1] = qr;
    float next = d->per + ph1;
    /* Every sample a take (or so nearly that the rounding of the period's
     * exponential is the difference): the phase back to the start's. */
    if (d->per <= 1.000001f) {
      const float off = LE_LX_DEGRADE_PHASE - next;
      next = fabsf(off) <= LE_LX_DEGRADE_PHASE_STEP ? LE_LX_DEGRADE_PHASE
             : off > 0.0f ? next + LE_LX_DEGRADE_PHASE_STEP
                          : next - LE_LX_DEGRADE_PHASE_STEP;
    }
    d->ph = next;
  }
  /* the rings out, the leaky integrators, the post filter, the wet path's
   * DC, the mix */
  const int i0 = d->ri[0];
  const int i1 = d->ri[1];
  d->prev[0] = yl;
  const float v0 = d->ring[0][i0];
  d->ring[0][i0] = 0.0f;
  const float h0 = d->held[0];
  const float dk = d->dc_k;
  d->prev[1] = yr;
  d->ri[0] = i0 == 15 ? 0 : i0 + 1;
  d->ri[1] = i1 == 15 ? 0 : i1 + 1;
  float s12 = h0 + 9.99999994e-09f;
  s12 = s12 - dk * h0;
  s12 = s12 + v0;
  d->held[0] = s12;
  const float v1 = d->ring[1][i1];
  d->ring[1][i1] = 0.0f;
  const float h1 = d->held[1];
  float s8b = h1 + 9.99999994e-09f;
  float* qL = d->post[0];
  float* qR = d->post[1];
  float u22 = qL[0] + qL[1];
  float u21 = qR[0] + qR[1];
  float s11b = qR[4] - qR[3];
  float s3 = qL[4] - qL[3];
  s8b = s8b - dk * h1;
  u22 = s12 * 0.5f - u22;
  s11b = s11b - qR[2] * 0.319999993f;
  s3 = s3 - qL[2] * 0.319999993f;
  s8b = s8b + v1;
  const float gp = d->gp;
  const float gp2 = d->gp2;
  const float c1l = qL[0] + u22 * gp;
  u21 = s8b * 0.5f - u21;
  d->held[1] = s8b;
  const float d1l = qL[1] + c1l * gp;
  qL[0] = c1l;
  const float c1r = qR[0] + u21 * gp;
  const float s9b = s3 + d1l;
  qL[1] = d1l;
  const float d1r = qR[1] + c1r * gp;
  qR[0] = c1r;
  qL[4] = d1l;
  const float c2l = qL[2] + s9b * gp2;
  const float s11c = s11b + d1r;
  qR[1] = d1r;
  const float wl = qL[3] + c2l * gp2;
  qL[2] = c2l;
  const float c2r = qR[2] + s11c * gp2;
  qL[3] = wl;
  float s12b = wl - xl;
  const float wr = qR[3] + c2r * gp2;
  qR[2] = c2r;
  qR[3] = wr;
  qR[4] = d1r;
  float l0 = d->dc[0];
  float l1 = d->dc[1];
  const float m = d->mix;
  const float e0 = wl - l0;
  const float e1 = wr - l1;
  l0 = l0 + e0 * dk;
  l1 = l1 + e1 * dk;
  s12b = s12b - l0;
  d->dc[0] = l0;
  d->dc[1] = l1;
  *l = xl + s12b * m;
  const float t = xr + d->dc[1];
  const float s15 = wr - t;
  *r = xr + s15 * d->mix;
}

static void le_lx_degrade_tick_plain(le_lx_degrade* d, float* l, float* r) {
  const float xl = *l;
  const float xr = *r;
  float peak = d->peak;
  const int cnt = d->env_cnt - 1;
  d->env_cnt = cnt;
  const float a = fabsf(xl + xr);
  if (peak < a) {
    peak = a;
    d->peak = a;
  }
  if (cnt == 0) {
    const float p = le_lx_degrade_period(d, peak);
    d->per = p;
    if (!(p >= 1.0f)) { /* NaN too, as on the anti-aliased path */
      d->per = 1.0f;
    } else if (d->per_max < p) {
      d->per = d->per_max;
    }
  }
  const float ph = d->ph;
  const float ph1 = ph - 1.0f;
  d->ph = ph1;
  if (!(ph >= 1.0f)) {
    float hl = xl;
    float hr = xr;
    d->ph = d->per + ph1;
    if (d->noisy) le_lx_degrade_noise_clip(d, &hl, &hr);
    d->held[0] = le_lx_degrade_quantise(d, d->qoff + d->levels * hl);
    d->held[1] = le_lx_degrade_quantise(d, d->qoff + d->levels * hr);
  }
  const float hl = d->held[0];
  const float hr = d->held[1];
  float s13 = hl - xl;
  float l0 = d->dc[0];
  float l1 = d->dc[1];
  const float e0 = hl - l0;
  const float e1 = hr - l1;
  l0 = l0 + e0 * d->dc_k;
  l1 = l1 + e1 * d->dc_k;
  s13 = s13 - l0;
  d->dc[0] = l0;
  d->dc[1] = l1;
  *l = xl + s13 * d->mix;
  const float t = xr + d->dc[1];
  const float s14 = hr - t;
  *r = xr + s14 * d->mix;
}

void le_lx_degrade_tick(le_lx_degrade* d, float* l, float* r) {
  if (d->gliding) {
    d->mix = d->mix + d->s_mix;
    d->drv = d->drv + d->s_drv;
    d->drv_inv = d->drv_inv + d->s_inv;
    d->rect = d->rect + d->s_rect;
  }
  if (d->block_aa) {
    le_lx_degrade_tick_aa(d, l, r);
  } else {
    le_lx_degrade_tick_plain(d, l, r);
  }
}
