/*
 * engine_fx_lx_od.c — the overdrive that matches the Looper X's
 * (engine_fx_lx_od.h, SEG-120).
 *
 * float32 in a fixed operation order. Each multiply and add rounds on its
 * own, as on the Looper X, so this unit does not contract them into
 * FMAs.
 */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_od.h"

#include <math.h>
#include <stddef.h>

#include "engine_fx_lx_od_tables.inc"

/* The lookup: linear between the table's points, the first
 * point below its range and the last above. */
static float le_lx_od_lookup(const le_lx_od_table* t, float x) {
  const float f = (x - t->off) * t->scale;
  float w0, w1;
  unsigned i;
  int j;
  if (f < 0.0f) {
    w0 = 1.0f;
    j = 1;
    i = 0;
    w1 = 0.0f;
  } else {
    const float c = f < t->max ? f : t->max;
    i = 0.0f < c ? (unsigned)(int)c : 0u;
    j = (int)i + 1;
    w0 = (1.0f - c) + (float)i;
    w1 = c - (float)i;
  }
  return w1 * t->t[j] + w0 * t->t[i];
}

/* A knob taper: [n] points sorted by x, linear between. */
static float le_lx_od_taper(float x, const float (*p)[2], int n) {
  int lo = 0, len = n;
  while (len > 0) {
    const int h = len >> 1;
    if (p[lo + h][0] < x) {
      lo += h + 1;
      len -= h + 1;
    } else {
      len = h;
    }
  }
  if (lo == n) return p[n - 1][1];
  float y = p[lo][1];
  if (lo != 0) {
    const float t = (p[lo][0] - x) / (p[lo][0] - p[lo - 1][0]);
    y = (1.0f - t) * y + t * p[lo - 1][1];
  }
  return y;
}

#define LE_LX_OD_TAPER(x, tab) \
  le_lx_od_taper((x), (tab), (int)(sizeof(tab) / sizeof((tab)[0])))

/* The first-order designers: a high-pass, a shelving section and the
 * feedback low-pass. */
static le_lx_od_fo le_lx_od_highpass(float f, float sr, float g) {
  const float w = (f * 3.14159274f) / sr;
  const float s0 = sinf(0.785398185f - w), s1 = sinf(w + 0.785398185f);
  le_lx_od_fo o;
  o.a1 = -s0 / s1;
  const float b = g * 0.5f * (1.0f - -s0 / s1);
  o.b0 = b;
  o.b1 = -b;
  return o;
}

static le_lx_od_fo le_lx_od_shelf(float f, float sr, float g, float k) {
  const float w = (f * 3.14159274f) / sr;
  const float s0 = sinf(0.785398185f - w), s1 = sinf(w + 0.785398185f);
  const float a = -s0 / s1;
  le_lx_od_fo o;
  o.a1 = a;
  o.b0 = (k + 1.0f + (k - 1.0f) * a) * g * 0.5f;
  o.b1 = (a + k * a + (k - 1.0f)) * g * 0.5f;
  return o;
}

/* {1, 2 / d, 2 a / d} with d = g (1 + a) */
static void le_lx_od_fb_lowpass(float out[3], float f, float sr, float g) {
  const float w = (f * 3.14159274f) / sr;
  const float s0 = sinf(0.785398185f - w), s1 = sinf(w + 0.785398185f);
  const float a = -s0 / s1;
  const float d = g + a * g;
  out[0] = 1.0f;
  out[2] = (a + a) / d;
  out[1] = 2.0f / d;
}

/* The oversampled rate: twice the rate, the rate itself from 176.4 kHz. */
static float le_lx_od_osr(int sr) {
  return sr >= 176400 ? (float)sr : (float)sr * 2.0f;
}

void le_lx_od_rate(le_lx_od_coefs* c, int sr) {
  if (sr <= 0) sr = 48000;
  const float fsr = (float)sr, osr = le_lx_od_osr(sr);
  c->in_hp = le_lx_od_highpass(18.0f, fsr, 1.0f);
  c->os_hp = le_lx_od_highpass(10.0f, osr, 1.0f);
  c->clean = le_lx_od_shelf(820.0f, osr, 1.0f, 0.595662117f);
  c->out_hp = le_lx_od_highpass(8.0f, fsr, 1.0f);
  if (sr >= 176400) {
    c->phases = 1;
    c->taps = 1;
    c->up = NULL;
    c->dn = NULL;
  } else if (sr >= 88200) {
    /* 88.2 and 96 kHz: the Looper X keeps one up and one down table for
     * both (the 88.2 <-> 176.4 kHz pair is the 96 <-> 192 kHz one) */
    c->phases = 2;
    c->taps = 6;
    c->up = &LE_LX_OD_UP96[0][0];
    c->dn = &LE_LX_OD_DN96[0][0];
  } else {
    c->phases = 2;
    c->taps = 8;
    /* 44.1 kHz has its own up taps; its down taps are 48 kHz's, the one
     * table the Looper X keeps for both */
    c->up = sr == 44100 ? &LE_LX_OD_UP441[0][0] : &LE_LX_OD_UP48[0][0];
    c->dn = &LE_LX_OD_DN48[0][0];
  }
}

void le_lx_od_settings(le_lx_od_coefs* c, int sr, float drive, float tone,
                       float level) {
  if (sr <= 0) sr = 48000;
  const float osr = le_lx_od_osr(sr);
  /* the tone */
  {
    const float t = LE_LX_OD_TAPER(tone, LE_LX_OD_TAPER_TONE);
    const float R = 20300.0f, Kc = 4.92610852e-05f;
    const float f23 = (1.0f - t) * R;
    const float f25 = 220.0f + t * R * Kc * f23;
    const float f29 = 4545454.5f / f25;
    const float f25b = f25 * R;
    const float f22 = f25b + t * R * 950.0f;
    const float f21 = f29 * 5000.0f;
    const float f31 = (f22 * 4545.45459f) / f25b;
    const float K = osr + osr;
    const float f27 = f21 + K * K;
    const float f21m = f21 - K * K;
    const float f24 = (f29 + 5000.0f + f23 * Kc * f29) * K;
    const float f20 = f31 * K;
    const float f31b = (f25b / f22) * f29 * f31;
    const float inv = 1.0f / (f24 + f27);
    c->tone[0] = (f21m + f21m) * inv; /* a1 */
    c->tone[1] = (f27 - f24) * inv;   /* a2 */
    c->tone[2] = (f31b + f20) * inv;  /* b0 */
    c->tone[3] = (f31b + f31b) * inv; /* b1 */
    c->tone[4] = (f31b - f20) * inv;  /* b2 */
  }
  /* the drive: the feedback low-pass's corner (designed at 192 kHz
   * whatever the rate) and the drive side's gain */
  {
    float fb[3];
    le_lx_od_fb_lowpass(fb, LE_LX_OD_TAPER(drive, LE_LX_OD_TAPER_DRIVE_HZ),
                   192000.0f, 1.0f);
    c->fb_one = fb[0];
    c->fb_k = fb[2] / fb[1] - fb[0];
    const float a = LE_LX_OD_TAPER(drive, LE_LX_OD_TAPER_DRIVE_GAIN);
    const float b = LE_LX_OD_TAPER(drive, LE_LX_OD_TAPER_DRIVE_DIV);
    const float k = 1.0f / (a * b);
    c->drive = le_lx_od_shelf(820.0f, osr, a / fb[1], k);
  }
  c->level = level;
}

float le_lx_od_tick(const le_lx_od_coefs* c, le_lx_od_ch* s, float x) {
  const float m0o = s->in_hp;
  const float m0n = x - m0o * c->in_hp.a1;
  s->in_hp = m0n;
  float acc = 0.0f;
  for (int p = 0; p < c->phases; ++p) {
    float u;
    if (c->up == NULL) {
      u = m0o * c->in_hp.b1 + m0n * c->in_hp.b0;
    } else {
      const float* up = c->up + p * c->taps;
      u = 0.0f;
      for (int j = 0; j < c->taps; ++j) {
        u = u + (m0o * c->in_hp.b1 + m0n * c->in_hp.b0) * up[j];
      }
    }
    const float v1 = le_lx_od_lookup(&LE_LX_OD_T1, u);
    const float a = v1 - s->os_hp * c->os_hp.a1;
    const float b = s->os_hp * c->os_hp.b1 + a * c->os_hp.b0;
    s->os_hp = a;
    const float drive_o = s->drive, clean_o = s->clean;
    const float cd = b - drive_o * c->drive.a1;
    const float cc = b - clean_o * c->clean.a1;
    s->drive = cd;
    s->clean = cc;
    const float w3 =
        le_lx_od_lookup(&LE_LX_OD_T3, clean_o * c->clean.b1 + cc * c->clean.b0);
    const float g = le_lx_od_lookup(
        &LE_LX_OD_T2, (drive_o * c->drive.b1 - s->fb) + cd * c->drive.b0);
    const float t1 = s->tone1, t2 = s->tone2;
    s->tone2 = t1;
    const float h = g * c->fb_k - c->fb_one * s->fb;
    const float k = (w3 - (t2 * c->tone[1] + t1 * c->tone[0])) + g;
    const float out = t2 * c->tone[4] + t1 * c->tone[3] + k * c->tone[2];
    s->fb = h;
    s->tone1 = k;
    if (c->dn == NULL) {
      acc = out;
      continue;
    }
    /* Down: the taps four at a time in four sums, then the last ones one
     * by one, the order the Looper X sums them in. */
    const float* dn = c->dn + p * c->taps;
    const int vec = c->taps & ~3;
    float l[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    for (int j = 0; j < vec; ++j) l[j & 3] = l[j & 3] + out * dn[j];
    acc = acc + ((l[0] + l[2]) + (l[1] + l[3]));
    for (int j = vec; j < c->taps; ++j) acc = acc + out * dn[j];
  }
  const float o8 = s->out_hp;
  acc = acc - o8 * c->out_hp.a1;
  s->out_hp = acc;
  return c->level * (o8 * c->out_hp.b1 + acc * c->out_hp.b0);
}
