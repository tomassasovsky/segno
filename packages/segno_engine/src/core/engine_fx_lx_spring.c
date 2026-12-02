/* Air::WZ::SpringReverb from the Looper X firmware (SEG-122), ported from
 * the offline port that scores -97.9 to -103.5 dB against 12 captures of
 * the pedal (looperx-rig fxwave/spring/spring.c, FINDINGS section 15). The
 * float32 and double operations run in that port's order; the firmware's
 * functions (Ghidra VAs) are prepare FUN_002e1938, setParameter
 * FUN_002dbb58, process FUN_002e201c and the all-pass designer
 * FUN_002ee6c8.
 *
 * The chain: left plus right into a 0.65 s line; the pre-delay tap and one
 * 38 ms later into a pair of second-order all-passes (double); a 266-tap
 * FIR (244 at 44.1 kHz) run every third sample at 48 kHz (every sixth at
 * 96) and held between; a second all-pass pair; a one-pole low cut with
 * feedback; four long all-passes in the same line; a four-line Householder
 * tank with damping on two lines; output taps into lines 0 and 1 with a
 * width term.
 *
 * Where this differs from the firmware:
 * - It runs one sample at a time, the firmware a block of LX_SPRING_BLOCK;
 *   each block's ramps and read positions are set on its first sample, as
 *   the firmware sets them, so the output is the same sample for sample.
 * - The firmware stops processing once its input has been silent and its
 *   output under 1e-6 for 0.2 s (a CPU saving). This runs on: a tail decays
 *   below -120 dBFS instead of stopping, and the FIR's every-third-sample
 *   phase keeps counting through the silence.
 * - The lines are the slot's rings. */
#include "engine_fx_lx_spring.h"

#include <math.h>
#include <string.h>

#include "engine_fx_lx_spring_tables.inc"

#pragma STDC FP_CONTRACT OFF
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC optimize("fp-contract=off")
#endif

static const float LX_SPRING_DEFAULTS[LX_SPRING_PARAMS] = {0.1f, 0.6f, 0.5f,
                                                           1.0f, 0.0f, 0.5f};

void lx_spring_defaults(float p[LX_SPRING_PARAMS]) {
  memcpy(p, LX_SPRING_DEFAULTS, sizeof(LX_SPRING_DEFAULTS));
}

/* Pre Delay's type: 250 v^2 ms. */
static float lx_spring_pre_ms(float v) { return 250.0f * v * v; }

/* FUN_002ee6c8: the pair's sections at [f] (a frequency over the rate). */
static void lx_spring_ap_design(lx_spring_ap* q, float f) {
  const double d0 = (double)f, d8 = 0.1489, d9 = 0.6017;
  double a, c17, c20, c16, c19;
  if (d0 < 0.0004) {
    c19 = -0.99937521127303208;
    c16 = 1.999373632629841;
    c20 = -0.99813990979349287;
    c17 = 1.9981383321256565;
    a = 0.99874415184274823;
  } else if (d0 <= 0.999) {
    const double x = d0 * 1.5707963705062866, sn = sin(x), cs = cos(x);
    a = (cs - sn) / (cs + sn);
    const double a2 = a * a, k17 = a * 2.2978000000000001,
                 k16 = a * 3.2034000000000002;
    const double e24 = 1.0 + a2 * d8, e23 = 1.0 + a2 * d9;
    const double p8 = a2 + d8, p9 = a2 + d9;
    const double r20 = 1.0 / e24, r19 = 1.0 / e23;
    c17 = k17 * r20;
    c20 = -(r20 * p8);
    c16 = k16 * r19;
    c19 = -(r19 * p9);
  } else {
    c19 = -0.99843882537861184;
    c16 = -1.9984289642886441;
    c20 = -0.99535644768046916;
    c17 = -1.9953466018001762;
    a = -0.99686345921538211;
  }
  q->a = a;
  q->b_c1 = c17;
  q->b_c2 = c20;
  q->a_c1 = c16;
  q->a_c2 = c19;
}

/* One sample through a pair: section B's output plus section A's through
 * its first-order all-pass. */
static inline double lx_spring_ap_tick(lx_spring_ap* q, double x) {
  const double x1 = q->x1, x2 = q->x2, a1 = q->a1, a2 = q->a2, b1 = q->b1,
               b2 = q->b2;
  q->x2 = x1;
  q->b2 = b1;
  q->a2 = a1;
  q->x1 = x;
  const double ya = x2 + (a1 - x1) * q->a_c1 + (a2 - x) * q->a_c2;
  q->a1 = ya;
  q->z = a1 + (q->z - ya) * q->a;
  q->b1 = x2 + (b1 - x1) * q->b_c1 + (b2 - x) * q->b_c2;
  return q->b1 + q->z;
}

static float lx_spring_onepole(float f) {
  return (6.28318548f + f * 17.7000008f * (f - 1.0f)) * f;
}

/* FUN_002dbb58. */
static void lx_spring_set(lx_spring* s, int idx, float p) {
  const float old = s->p[idx];
  s->p[idx] = p;
  switch (idx) {
    case LX_SPRING_PRE_DELAY:
      if (!(fabsf(p - old) <= 0.00100000005f)) {
        s->mute = 1;
        s->mute_count = (int32_t)(s->sr * 0.100000001f);
      }
      break;
    case LX_SPRING_TIME:
      s->fb_tgt = p * 0.400000006f + 0.5f;
      lx_spring_set(s, LX_SPRING_DIFFUSION, s->p[LX_SPRING_DIFFUSION]);
      break;
    case LX_SPRING_LOW_CUT: {
      const float f = (100.0f + p * p * 1000.0f) * s->inv_sr;
      s->lc_fb_tgt = (1.0f - p) * (1.0f - p) * 4.0f - 1.0f;
      s->lc_g_tgt = lx_spring_onepole(f);
      break;
    }
    case LX_SPRING_DIFFUSION: {
      const float f = s->p[LX_SPRING_TIME] * 0.150000006f + 0.25f;
      s->c1_tgt = p * 0.5f;
      s->c2_tgt = f + p * f;
      break;
    }
    case LX_SPRING_WIDTH:
      s->width_tgt = (1.0f - p) * 0.5f;
      lx_spring_set(s, LX_SPRING_MIX, s->p[LX_SPRING_MIX]);
      break;
    case LX_SPRING_MIX: {
      float q = p * p;
      s->dry_tgt = 1.0f - q;
      if (p > 0.5f) q = p * 0.5f;
      s->wet_tgt = (0.400000006f - s->p[LX_SPRING_WIDTH] * 0.0700000003f) * q;
      break;
    }
    default:
      break;
  }
}

void lx_spring_prepare(lx_spring* s, float sr, int cap,
                       const float p[LX_SPRING_PARAMS]) {
  memset(s, 0, sizeof(*s));
  memcpy(s->p, p, sizeof(s->p));
  memcpy(s->want, p, sizeof(s->want));
  /* The effect context (FUN_002ccb9c). */
  s->sr = sr;
  s->inv_sr = 1.0f / sr;
  {
    const float k = (1.0f / sr) * 32.0f, kb = k * (float)LX_SPRING_BLOCK;
    s->ramp_k = k;
    if (kb != 1.0f && !(kb < 1.0f)) s->ramp_k = 1.0f / (float)LX_SPRING_BLOCK;
  }
  /* FUN_002e1938. */
  s->in_len = (int32_t)(sr * 0.649999976f) + 1;
  s->tank_len = (int32_t)(sr * 0.200000003f) + 1;
  s->cap = cap;
  s->fits = cap > 0 && s->in_len <= cap && 4 * s->tank_len <= cap;
  {
    const uint64_t u = 0xbddb7cdfe0000000ull; /* -1e-10 */
    double d;
    memcpy(&d, &u, sizeof(d));
    s->ap_in.bias = d;
    s->ap_out.bias = d;
  }
  s->damp = lx_spring_onepole(s->inv_sr * 2500.0f);
  lx_spring_ap_design(&s->ap_out, s->inv_sr * 11000.0f);
  lx_spring_ap_design(&s->ap_in, s->inv_sr * 11000.0f);
  s->hist_at = 1;
  s->fir_count = 1;
  /* Above 64 kHz the FIR runs at the rate halved until it is 128 kHz or
   * under (96 kHz every sixth sample, 192 every twelfth), and the kernel is
   * the one for that halved rate: 88.2 kHz takes the 44.1 kHz one. */
  s->fir_period = 3;
  float fr = sr;
  if (sr > 64000.0f) {
    int k = 3;
    float f = sr, was;
    do {
      k <<= 1;
      was = f;
      f = f * 0.5f;
    } while (was > 128000.0f);
    s->fir_period = k;
    fr = f;
  }
  s->fir_taps = fr > 46000.0f ? 266 : 244;
  for (int i = 1; i < LX_SPRING_PARAMS; ++i) lx_spring_set(s, i, s->p[i]);
  s->dry = s->dry_tgt;
  s->lc_g = s->lc_g_tgt;
  s->lc_fb = s->lc_fb_tgt;
  s->wet = s->wet_tgt;
  s->width = s->width_tgt;
  s->fb = s->fb_tgt;
  s->c1 = s->c1_tgt;
  s->c2 = s->c2_tgt;
  s->mute = 0;
  s->tank_n = (float)(s->tank_len - 1);
  s->pre = (int32_t)(s->sr * 0.00100000005f *
                     lx_spring_pre_ms(s->p[LX_SPRING_PRE_DELAY]));
  s->mute_count = 0;
  s->prepared = 1;
}

void lx_spring_request(lx_spring* s, const float p[LX_SPRING_PARAMS]) {
  if (memcmp(s->want, p, sizeof(s->want)) == 0) return;
  memcpy(s->want, p, sizeof(s->want));
  s->pending = 1;
}

/* A block's ramp toward [tgt]: the step a sample, landing when tiny. */
static float lx_spring_glide(const lx_spring* s, float* cur, float tgt) {
  float st = (tgt - *cur) * s->ramp_k;
  if (fabsf(st) < 9.99999997e-07f) {
    *cur = tgt;
    st = 0.0f;
  }
  return st;
}

static inline int32_t lx_wrap(int32_t i, int32_t len) {
  return len <= i ? i - len : i;
}

/* The block's first sample: the changes asked for, the mute, the read
 * positions and the ramps. */
static void lx_spring_block_begin(lx_spring* s) {
  if (s->pending) {
    for (int i = 0; i < LX_SPRING_PARAMS; ++i) {
      if (s->want[i] != s->p[i]) lx_spring_set(s, i, s->want[i]);
    }
    s->pending = 0;
  }
  const float wetcur = s->wet;
  if (s->mute && !(9.99999975e-05f <= wetcur)) {
    s->mute = 0;
    s->tank_n = (float)(s->tank_len - 1);
    s->pre = (int32_t)(s->sr * 0.00100000005f *
                       lx_spring_pre_ms(s->p[LX_SPRING_PRE_DELAY]));
  }
  if (0 < s->mute_count) s->mute_count -= LX_SPRING_BLOCK;
  const float sr = s->sr, tl = s->tank_n;
  const int32_t len0 = s->in_len, w0 = s->in_w;
  /* The input line: the pre-delay's two taps, then the diffusers', each
   * the last's position plus its delay. */
  const int32_t d38 = (int32_t)(sr * 0.0379999988f);
  const int32_t d290 = (int32_t)(sr * 0.289999992f);
  float f52 = tl * 0.275000006f * 0.720000029f;
  const int32_t d1 = (int32_t)(tl * 0.275000006f);
  const int32_t d2 = (int32_t)f52;
  f52 = f52 * 0.720000029f;
  const int32_t d3 = (int32_t)f52;
  const int32_t d4 = (int32_t)(f52 * 0.720000029f);
  s->at_pre = lx_wrap(w0 + s->pre, len0);
  s->at_pre2 = lx_wrap(d38 + s->at_pre, len0);
  s->at_ap[0] = lx_wrap(d290 + w0, len0);
  s->at_ap[1] = lx_wrap(d1 + s->at_ap[0], len0);
  s->at_ap[2] = lx_wrap(d2 + s->at_ap[1], len0);
  s->at_ap[3] = lx_wrap(d3 + s->at_ap[2], len0);
  s->at_ap[4] = lx_wrap(d4 + s->at_ap[3], len0);
  s->age_pre = s->pre;
  s->age_pre2 = s->pre + d38;
  s->age_ap[0] = d1;
  s->age_ap[1] = d2;
  s->age_ap[2] = d3;
  s->age_ap[3] = d4;
  s->st_c1 = lx_spring_glide(s, &s->c1, s->c1_tgt);
  s->st_c2 = lx_spring_glide(s, &s->c2, s->c2_tgt);
  s->st_fb = lx_spring_glide(s, &s->fb, s->fb_tgt);
  s->st_lc_g = lx_spring_glide(s, &s->lc_g, s->lc_g_tgt);
  s->st_lc_fb = lx_spring_glide(s, &s->lc_fb, s->lc_fb_tgt);
  /* The tank's reads, behind its write position. */
  const int32_t len = s->tank_len, w = s->tank_w;
  const int32_t t0 = (int32_t)tl, t1 = (int32_t)(tl * 0.720000029f);
  float f56 = tl * 0.720000029f * 0.720000029f;
  const int32_t t2 = (int32_t)f56;
  f56 = f56 * 0.720000029f;
  const int32_t t3 = (int32_t)f56;
  const int32_t te = (int32_t)(f56 * 0.0500000007f);
  s->at_t0 = lx_wrap(t0 + w, len);
  s->at_t1 = lx_wrap(t1 + w, len);
  s->at_t2 = lx_wrap(t2 + w, len);
  s->at_t3 = lx_wrap(t3 + w, len);
  s->at_e0 = lx_wrap(te + w, len);
  s->at_e1 = s->at_e0;
  s->age_t0 = t0;
  s->age_t1 = t1;
  s->age_t2 = t2;
  s->age_t3 = t3;
  s->age_e = te;
  s->st_width = lx_spring_glide(s, &s->width, s->width_tgt);
  s->st_dry = lx_spring_glide(s, &s->dry, s->dry_tgt);
  const float wtarget = (!s->mute && s->mute_count < 1) ? s->wet_tgt : 0.0f;
  s->st_wet = (wtarget - wetcur) * s->ramp_k;
  if (fabsf(s->st_wet) < 9.99999997e-07f) {
    s->wet = wtarget;
    s->st_wet = 0.0f;
  }
}

/* The FIR over the history, newest first, in the firmware's four-lane
 * order. */
static float lx_spring_fir(lx_spring* s, float x) {
  const int k = s->fir_taps;
  const float* kern = k == 266 ? LX_SPRING_KERNEL_48K : LX_SPRING_KERNEL_44K;
  int idx = s->hist_at - 1, n1;
  if (idx < 0) {
    idx = LX_SPRING_HISTORY - 1;
    n1 = 1;
  } else {
    n1 = LX_SPRING_HISTORY - idx;
  }
  if (k < n1) n1 = k;
  s->hist_at = idx;
  float* h = s->hist;
  h[idx] = x;
  float acc = 0.0f;
  int j = 0;
  if (n1 >= 1) {
    if (n1 - 1 >= 3) {
      float q[4] = {0, 0, 0, 0};
      for (; j + 4 <= n1; j += 4) {
        for (int l = 0; l < 4; l++) q[l] = q[l] + kern[j + l] * h[idx + j + l];
      }
      acc = (q[0] + q[2]) + (q[1] + q[3]);
    }
    for (; j < n1; j++) acc = acc + kern[j] * h[idx + j];
  }
  if (n1 < k) {
    const int m = k - n1;
    int t = 0;
    if (m - 1 > 2) {
      float q[4] = {0, 0, 0, 0};
      for (; t + 4 <= m; t += 4) {
        for (int l = 0; l < 4; l++) q[l] = q[l] + kern[n1 + t + l] * h[t + l];
      }
      acc = acc + ((q[0] + q[2]) + (q[1] + q[3]));
    }
    for (; t < m; t++) acc = acc + kern[n1 + t] * h[t];
  }
  return acc;
}

/* A read [age] samples behind its writer, or silence before it had. */
static inline float lx_spring_read(const lx_spring* s, const float* b,
                                   int32_t at, int32_t age) {
  return (uint32_t)age <= s->run ? b[at] : 0.0f;
}

static inline void lx_dec(int32_t* i, int32_t mx) {
  *i = *i - 1;
  if (*i < 0) *i = mx;
}

void lx_spring_tick(lx_spring* s, float* r0, float* r1, float* l, float* r) {
  if (s->pos == 0) lx_spring_block_begin(s);
  float* b0 = r0;
  float* L0 = r1;
  float* L1 = r1 + s->tank_len;
  float* L2 = r1 + 2 * s->tank_len;
  float* L3 = r1 + 3 * s->tank_len;
  const int32_t mx0 = s->in_len - 1, mx = s->tank_len - 1;
  const float xl = *l, xr = *r;
  b0[s->in_w] = (xl + xr) + 9.99999994e-09f;
  lx_dec(&s->in_w, mx0);
  const float t1 = lx_spring_read(s, b0, s->at_pre, s->age_pre);
  lx_dec(&s->at_pre, mx0);
  const float t2 = lx_spring_read(s, b0, s->at_pre2, s->age_pre2);
  lx_dec(&s->at_pre2, mx0);
  /* The first all-pass pair, then the FIR on every fir_period-th sample. */
  const double fin =
      lx_spring_ap_tick(&s->ap_in, s->ap_in.bias + (double)(t1 + t2 * 0.5f) * 0.5);
  float fv;
  if (--s->fir_count == 0) {
    s->fir_count = s->fir_period;
    fv = lx_spring_fir(s, (float)fin);
    s->fir_held = fv;
  } else {
    fv = s->fir_held;
  }
  /* The second pair, then the low cut with its feedback. */
  const float yc =
      (float)lx_spring_ap_tick(&s->ap_out, s->ap_out.bias + (double)fv * 0.5);
  const float g_lc = s->lc_g, fb_lc = s->lc_fb;
  const float lp = s->lc_z + (yc - s->lc_z) * g_lc;
  const float v = (yc + 9.99999994e-09f) + fb_lc * lp;
  s->lc_z = lp;
  s->lc_g = g_lc + s->st_lc_g;
  s->lc_fb = fb_lc + s->st_lc_fb;
  /* Diffusion: four all-passes in the input line. */
  const float c1 = s->c1, c2 = s->c2;
  int32_t* at = s->at_ap;
  const float a1 = lx_spring_read(s, b0, at[1], s->age_ap[0]) - c1 * v;
  b0[at[0]] = v + c1 * a1;
  lx_dec(&at[0], mx0);
  const float a2 = lx_spring_read(s, b0, at[2], s->age_ap[1]) - c1 * a1;
  b0[at[1]] = a1 + c1 * a2;
  lx_dec(&at[1], mx0);
  const float a3 = lx_spring_read(s, b0, at[3], s->age_ap[2]) - c2 * a2;
  b0[at[2]] = a2 + c2 * a3;
  lx_dec(&at[2], mx0);
  const float a4 = lx_spring_read(s, b0, at[4], s->age_ap[3]) - c2 * a3;
  b0[at[3]] = a3 + c2 * a4;
  lx_dec(&at[3], mx0);
  lx_dec(&at[4], mx0);
  /* The tank: four lines, Householder feedback. */
  lx_dec(&s->tank_w, mx);
  const int32_t w = s->tank_w;
  const float g = s->fb + s->st_fb;
  s->fb = g;
  s->c1 = c1 + s->st_c1;
  s->c2 = c2 + s->st_c2;
  float* y = s->tank_y;
  const float sum = (y[0] + y[2]) + (y[1] + y[3]);
  const float u = (a4 + g * sum) * 0.5f;
  lx_dec(&s->at_t0, mx);
  L0[w] = u - y[0] * g;
  L1[w] = u - g * y[1];
  L2[w] = u - g * y[2];
  L3[w] = u - g * y[3];
  lx_dec(&s->at_e0, mx);
  y[0] = lx_spring_read(s, L0, s->at_t0, s->age_t0);
  lx_dec(&s->at_t1, mx);
  const float e0 = lx_spring_read(s, L0, s->at_e0, s->age_e);
  lx_dec(&s->at_e1, mx);
  y[1] = lx_spring_read(s, L1, s->at_t1, s->age_t1);
  const float e1 = lx_spring_read(s, L1, s->at_e1, s->age_e);
  lx_dec(&s->at_t2, mx);
  lx_dec(&s->at_t3, mx);
  y[2] = y[2] + (lx_spring_read(s, L2, s->at_t2, s->age_t2) - y[2]) * s->damp;
  y[3] = y[3] + (lx_spring_read(s, L3, s->at_t3, s->age_t3) - y[3]) * s->damp;
  /* Output: the taps with the width term, dry and wet. */
  const float gw = s->st_width + s->width;
  s->width = gw;
  const float sp = (e1 - e0) * gw;
  const float gd = s->st_dry + s->dry;
  s->dry = gd;
  const float gwet = s->st_wet + s->wet;
  s->wet = gwet;
  *l = gd * xl + ((sp + v) + e0) * gwet;
  *r = xr * gd + ((v + e1) - sp) * gwet;
  if (s->run != UINT32_MAX) s->run++;
  if (++s->pos == LX_SPRING_BLOCK) s->pos = 0;
}
