/*
 * engine_fx_lx_amp.c — the amp simulator that matches the Looper X's
 * (engine_fx_lx_amp.h, SEG-120).
 *
 * float32 throughout, in a fixed operation order: the bias glide's stall
 * and the stale makeup gain are float effects the Looper X has too, and
 * part of the sound. Contracting a multiply and an add into one FMA would
 * move them, so this unit keeps them apart.
 */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_amp.h"

#include <math.h>
#include <string.h>

/* The cabinet rows (the Looper X's Cab Model list, row (int)(v * 10 + 0.5)):
 * parameters 12 to 23 for each. Row 0 is the D.I. Row 11 is the list's
 * last item, which v never reaches. */
static const float LE_LX_AMP_CAB[12][12] = {
    {0.0000f, 0.5000f, 1.0000f, 0.0000f, 0.4770f, 0.7580f, 1.0000f, 1.0000f,
     0.5000f, 0.6970f, 0.6360f, 0.3860f},
    {0.1520f, 0.4700f, 0.4550f, 0.1060f, 0.4920f, 0.5150f, 0.3030f, 0.8860f,
     0.6210f, 0.3940f, 0.4000f, 0.5000f},
    {0.2350f, 0.8860f, 0.3180f, 0.4090f, 0.0000f, 0.4770f, 0.7350f, 0.7050f,
     0.6970f, 0.4770f, 0.6970f, 0.5500f},
    {0.2120f, 0.8180f, 0.4770f, 0.3480f, 0.0760f, 0.5300f, 0.6140f, 0.2580f,
     0.3330f, 0.4020f, 0.6520f, 0.5000f},
    {0.2420f, 0.8860f, 0.5910f, 0.8940f, 0.4390f, 0.5000f, 0.8480f, 0.8180f,
     0.8330f, 0.5000f, 0.3030f, 0.5000f},
    {0.2050f, 0.6890f, 0.4550f, 0.0000f, 0.3790f, 0.5610f, 0.6970f, 0.5980f,
     0.6970f, 0.5000f, 0.3030f, 0.5000f},
    {0.1670f, 0.8860f, 0.2270f, 0.5450f, 0.5150f, 0.4700f, 0.6290f, 0.8260f,
     0.3790f, 0.5000f, 0.8790f, 0.5000f},
    {0.3330f, 0.8860f, 0.4770f, 0.4550f, 0.3710f, 0.5150f, 0.7350f, 0.7500f,
     0.7350f, 0.4020f, 0.7800f, 0.5000f},
    {0.2120f, 0.6000f, 0.0450f, 0.5230f, 0.5300f, 0.3860f, 0.6590f, 0.3260f,
     0.5300f, 0.4170f, 0.1820f, 1.0000f},
    {0.2880f, 0.3860f, 0.0450f, 0.5230f, 0.5300f, 0.3860f, 0.6440f, 0.2420f,
     0.5450f, 0.0000f, 0.0000f, 1.0000f},
    {0.9470f, 0.5450f, 0.3180f, 0.4090f, 0.4850f, 0.4770f, 0.6820f, 0.6520f,
     0.4020f, 0.5000f, 0.5530f, 0.5000f},
    {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}};

/* The parameters' defaults (the amp's descriptors). */
static const float LE_LX_AMP_DEF[LE_LX_AMP_PARAMS] = {
    0, 0, 0, 0, 0, 0.5f, 0.5f, 0.5f, 0.5f, 0.5f, 0.1f, 0,
    0.25f, 0.5f, 0.5f, 0.5f, 0.5f, 0.5f, 1, 1, 0.5f, 0.5f, 0.5f, 0.5f};

/* Mid Freq's display value. The amp designs the mid band at it
 * whatever the setting; Mid at 50 % (both racks) leaves the band out. */
#define LE_LX_AMP_MID_FREQ_HZ 1000.0f

/* The one-pole coefficient (2 pi + (w - 1) w 17.7) w, w = f / sr. */
static float le_lx_amp_coef(float w) {
  return (6.28318548f + (w - 1.0f) * w * 17.7000008f) * w;
}

/* A state-variable section's coefficient at [fc] with damping [damp]. */
static float le_lx_amp_coef_cos(float fc, float isr, float damp) {
  const float c = 1.0f - cosf(fc * isr * 6.28318548f);
  const float e = damp * 0.5f * c;
  return sqrtf(c + c + e * e) - e;
}

void le_lx_amp_set(le_lx_amp* a, int k, float v) {
  if (k < 0 || k >= LE_LX_AMP_PARAMS) return;
  a->p[k] = v;
  const float isr = a->isr;
  switch (k) {
    case LE_LX_AMP_DRIVE:
    case LE_LX_AMP_SOFT_CLIP: {
      const float sc = a->p[LE_LX_AMP_SOFT_CLIP];
      const float f9 = (2.0f - sc) * a->p[LE_LX_AMP_DRIVE] * sc;
      const float f10 = a->p[LE_LX_AMP_DRIVE] * (1.0f - sc * 0.5f);
      float fc = 4000.0f + (1.0f - f9) * (1.0f - f9) * 18000.0f;
      a->soft3_tgt = f10 * 0.0833330005f;
      a->drive_tgt = f9 * f9 * 16.0f + 0.25f;
      a->clip3 = f10 > 0.00999999978f ? 0x40000000u : 0u;
      fc = fc * isr;
      a->gain3_tgt = f10 * f10 * 8.0f + 0.5f;
      a->lp_k = (6.28318548f + (fc - 1.0f) * fc * 17.7000008f) * fc;
      break;
    }
    case LE_LX_AMP_MID_BOOST:
      a->boost_tgt = v * v * 8.0f;
      break;
    case LE_LX_AMP_BIAS:
      a->bias_tgt = 0.100000001f + v * 0.899999976f;
      break;
    case LE_LX_AMP_BASS: {
      float g, fc;
      if (v <= 0.5f) {
        g = -1.0f;
        fc = (0.5f - v) * (0.5f - v) * 1000.0f + 20.0f;
      } else {
        g = v * v * 4.0f - 1.0f;
        fc = 150.0f;
      }
      a->bass_g = g;
      fc = fc * isr;
      a->bass_k = (6.28318548f + (fc - 1.0f) * fc * 17.7000008f) * fc;
      break;
    }
    case LE_LX_AMP_MID:
      a->mid_g = v * v * 4.0f - 1.0f;
      break;
    case LE_LX_AMP_MID_FREQ:
      a->mid_k = le_lx_amp_coef_cos(LE_LX_AMP_MID_FREQ_HZ, isr, 1.0f);
      break;
    case LE_LX_AMP_TREBLE:
      a->treble_k = le_lx_amp_coef_cos(2000.0f + v * v * 5000.0f, isr, 1.0f);
      break;
    case LE_LX_AMP_LEVEL:
    case 23: /* the cabinet's level */
      a->out_tgt = a->p[23] * 0.0869999975f *
                   expf((a->p[LE_LX_AMP_LEVEL] - 0.5f) * 2.77259994f);
      break;
    case LE_LX_AMP_CAB_MODEL: {
      int row = (int)(v * 10.0f + 0.5f);
      if (row < 0) row = 0;
      if (row > 11) row = 11;
      /* The cabinet changes at once, its coefficients, comb taps and level
       * together, as on the Looper X: its racks send the Cab knob straight
       * to the amp, with no fade. */
      for (int j = 0; j < 12; ++j) {
        le_lx_amp_set(a, 12 + j, LE_LX_AMP_CAB[row][j]);
      }
      a->out = a->out_tgt; /* the level lands with the cabinet */
      break;
    }
    case 12: { /* the cabinet's second resonance, 20 Hz to 1.02 kHz */
      const float w = (v * v * 1000.0f + 20.0f) * isr;
      a->res2_k = (6.28318548f + w * 17.7000008f * (w - 1.0f)) * w;
      break;
    }
    case 13:
      a->res2_damp = 2.0f - v * 1.79999995f;
      break;
    case 14: { /* its first resonance, 100 Hz to 6.1 kHz */
      const float w = (100.0f + v * v * 6000.0f) * isr;
      a->res1_k = (6.28318548f + (w - 1.0f) * w * 17.7000008f) * w;
      break;
    }
    case 15:
      a->res1_damp = 2.0f - v * 1.79999995f;
      break;
    case 16:
      a->res1_band_mix = v * v * 8.0f - 2.0f;
      break;
    case 17:
      a->res1_high_mix = v * v * 8.0f - 2.0f;
      break;
    case 18:
    case 19: { /* the comb taps */
      const float f7 = (1.0f - a->p[18]) * (1.0f - a->p[18]) * a->sr;
      float f12 = f7 * 0.00999999978f;
      a->tap1 = f7 <= 150.0f ? 1 : (int32_t)(f12 + 0.5f);
      f12 = (1.0f - a->p[19]) * f12;
      a->tap2 = f12 <= 1.5f ? 1 : (int32_t)(f12 + 0.5f);
      /* past 192 kHz the line is shorter than the taps would reach */
      if (a->tap1 > a->comb_last) a->tap1 = a->comb_last;
      if (a->tap2 > a->comb_last) a->tap2 = a->comb_last;
      break;
    }
    case 20:
      a->comb_mix = v - 0.5f;
      break;
    case 21:
    case 22: { /* the mid filter, 2 to 20 kHz */
      float d = 1.0f - a->p[22] * 0.800000012f;
      const float c =
          1.0f - cosf((2000.0f + a->p[21] * a->p[21] * 18000.0f) * isr *
                      6.28318548f);
      a->midf_damp = d;
      d = d * 0.5f * c;
      a->midf_k = sqrtf(c + c + d * d) - d;
      break;
    }
    default: /* Feedback, Stereo: the left chain does not read them */
      break;
  }
  a->dirty = 1;
}

void le_lx_amp_prepare(le_lx_amp* a, int sr) {
  memset(a, 0, sizeof(*a));
  const float fsr = (float)(sr > 0 ? sr : 48000);
  a->sr = fsr;
  a->isr = 1.0f / fsr;
  a->glide_rate = (1.0f / fsr) * 32.0f;
  for (int k = 0; k < LE_LX_AMP_PARAMS; ++k) a->p[k] = LE_LX_AMP_DEF[k];
  a->int1 = -0.97013998f; /* the integrators' power-on values */
  a->int2 = -0.48958000f;
  a->hp60_k = le_lx_amp_coef(60.0f / fsr);
  a->svf_k = le_lx_amp_coef(5500.0f / fsr);
  a->comb_last = (int32_t)(fsr * 0.00999999978f);
  if (a->comb_last > LE_LX_AMP_COMB - 2) a->comb_last = LE_LX_AMP_COMB - 2;
  for (int k = 0; k < LE_LX_AMP_PARAMS; ++k) le_lx_amp_set(a, k, a->p[k]);
  a->bias = 0.100000001f;
}

void le_lx_amp_guitar(le_lx_amp* a, float drive, float bass, float treble,
                      float modern, float cab) {
  le_lx_amp_set(a, LE_LX_AMP_FEEDBACK, 0.0f);
  le_lx_amp_set(a, LE_LX_AMP_MID_FREQ, 0.5f);
  le_lx_amp_set(a, LE_LX_AMP_STEREO, 1.0f);
  le_lx_amp_set(a, LE_LX_AMP_SOFT_CLIP, modern);
  le_lx_amp_set(a, LE_LX_AMP_MID_BOOST, modern * 0.75f);
  le_lx_amp_set(a, LE_LX_AMP_BIAS, (1.0f - modern) * 0.600000024f);
  le_lx_amp_set(a, LE_LX_AMP_DRIVE, (modern * 0.25f + 0.75f) * drive);
  le_lx_amp_set(a, LE_LX_AMP_BASS, bass);
  le_lx_amp_set(a, LE_LX_AMP_TREBLE, treble);
  le_lx_amp_set(a, LE_LX_AMP_CAB_MODEL, cab);
}

void le_lx_amp_studio(le_lx_amp* a, float drive, float bass, float treble,
                      float cab) {
  le_lx_amp_set(a, LE_LX_AMP_STEREO, 1.0f);
  le_lx_amp_set(a, LE_LX_AMP_MID_BOOST, 0.0f);
  le_lx_amp_set(a, LE_LX_AMP_BIAS, 0.300000012f);
  le_lx_amp_set(a, LE_LX_AMP_DRIVE, drive);
  le_lx_amp_set(a, LE_LX_AMP_SOFT_CLIP, drive);
  le_lx_amp_set(a, LE_LX_AMP_BASS, bass);
  le_lx_amp_set(a, LE_LX_AMP_TREBLE, treble);
  le_lx_amp_set(a, LE_LX_AMP_CAB_MODEL, cab);
}

void le_lx_amp_settle(le_lx_amp* a) {
  a->drive = a->drive_tgt;
  a->boost = a->boost_tgt;
  a->gain3 = a->gain3_tgt;
  a->soft3 = a->soft3_tgt;
  a->out = a->out_tgt;
  a->makeup = a->drive <= 4.0f ? 16.0f / (a->drive * a->drive) : 1.0f;
  a->drive_step = a->boost_step = a->gain3_step = a->soft3_step = 0.0f;
  a->out_step = 0.0f;
  a->dirty = 0;
  a->glide = 0;
}

void le_lx_amp_stall_bias(le_lx_amp* a) {
  const float rate = a->glide_rate * 0.100000001f;
  for (long n = 0; n < 50000000L; ++n) {
    const float o = a->bias;
    a->bias = o + (a->bias_tgt - o) * rate;
    if (a->bias == o) break;
  }
}

/* One glide's step for the block: snapped when under 1e-6, which ends
 * its glide; returns whether it still moves. */
static int le_lx_amp_glide(float* cur, float tgt, float* step, float rate) {
  const float d = (tgt - *cur) * rate;
  if (fabsf(d) < 9.99999997e-07f) {
    *cur = tgt;
    *step = 0.0f;
    return 0;
  }
  *step = d;
  return 1;
}

void le_lx_amp_block(le_lx_amp* a) {
  if (!a->dirty) {
    a->glide = 0;
    return;
  }
  const float rate = a->glide_rate;
  int moving = le_lx_amp_glide(&a->drive, a->drive_tgt, &a->drive_step, rate);
  moving |= le_lx_amp_glide(&a->boost, a->boost_tgt, &a->boost_step, rate);
  moving |= le_lx_amp_glide(&a->gain3, a->gain3_tgt, &a->gain3_step, rate);
  moving |= le_lx_amp_glide(&a->soft3, a->soft3_tgt, &a->soft3_step, rate);
  moving |= le_lx_amp_glide(&a->out, a->out_tgt, &a->out_step, rate);
  a->dirty = moving;
  a->glide = moving;
}

/* The hard clip: a value whose exponent has bit 30 set (|v| at
 * 2 or more) keeps only its sign and that bit, +-2. */
static inline float le_lx_amp_clip(float v, uint32_t mask) {
  uint32_t u;
  memcpy(&u, &v, sizeof(u));
  if (u & mask) u &= 0xc0000000u;
  memcpy(&v, &u, sizeof(v));
  return v;
}

float le_lx_amp_tick(le_lx_amp* a, float x) {
  const float k12 = 0.0833330005f, den = 9.99999994e-09f;
  if (a->glide) {
    a->drive = a->drive + a->drive_step;
    a->boost = a->boost + a->boost_step;
    a->gain3 = a->gain3 + a->gain3_step;
    a->soft3 = a->soft3 + a->soft3_step;
    a->makeup = a->drive <= 4.0f ? 16.0f / (a->drive * a->drive) : 1.0f;
    a->out = a->out + a->out_step;
  }
  a->bias = a->bias + (a->bias_tgt - a->bias) * (a->glide_rate * 0.100000001f);
  const float bias = a->bias, drive = a->drive, hp = a->hp60_k;
  /* the first curve */
  float v = (a->int1 - (a->int1 + 2.0f) * bias) + (x + x) * drive;
  v = le_lx_amp_clip(v, 0x40000000u);
  v = (1.0f - v * v * k12) * v - a->int1;
  const float c1 = a->lp1 + (v - a->lp1) * a->lp_k;
  a->int1 = a->int1 + v * hp;
  a->lp1 = c1;
  /* the 5.5 kHz band and the mid boost, into the second curve */
  const float s1 = a->svf_a + (c1 - (a->svf_a + a->svf_b)) * a->svf_k;
  a->svf_a = s1;
  float w = (c1 + s1 * a->boost) * drive - 0.5f;
  a->svf_b = a->svf_b + a->svf_k * s1;
  w = le_lx_amp_clip(w, 0x40000000u);
  w = (1.0f - w * w * k12) * w - a->int2;
  const float c2 = a->lp2 + (w - a->lp2) * a->lp_k;
  a->int2 = a->int2 + hp * w;
  /* the third curve, and its 60 Hz coupling */
  float u = a->makeup * a->gain3 * c2;
  a->lp2 = c2;
  u = le_lx_amp_clip(u, a->clip3);
  u = (1.0f - u * u * a->soft3) * u;
  const float e = a->hp_out + (u - a->hp_out) * hp;
  const float t = (u + den) - e;
  a->hp_out = e;
  /* the tone: the bass low-pass, the mid band, the treble */
  const float lo = a->bass_s + (t - a->bass_s) * a->bass_k;
  const float md = a->mid_a + (t - (a->mid_a + a->mid_b)) * a->mid_k;
  a->mid_a = md;
  a->bass_s = lo;
  a->mid_b = a->mid_b + a->mid_k * md;
  const float tr =
      a->tre_a +
      ((t - (a->tre_a + a->tre_b)) + lo * a->bass_g + md * a->mid_g) *
          a->treble_k;
  const float g = a->tre_b + a->treble_k * tr;
  a->tre_a = tr;
  /* the cabinet: the first resonance, the comb taps and the mid filter,
   * the second resonance */
  const float h = g - (a->res1_b + a->res1_a * a->res1_damp);
  a->tre_b = g;
  const float r1 = a->res1_a + a->res1_k * h;
  a->res1_a = r1;
  a->res1_b = a->res1_b + a->res1_k * r1;
  int32_t wi = a->comb_w - 1;
  if (wi < 0) wi = a->comb_last;
  a->comb_w = wi;
  int32_t t1 = wi + a->tap1;
  if (t1 > a->comb_last) t1 -= a->comb_last + 1;
  int32_t t2 = wi + a->tap2;
  if (t2 > a->comb_last) t2 -= a->comb_last + 1;
  a->comb[wi] = h;
  const float prev = a->midf_in;
  const float m = g + a->res1_band_mix * a->res1_a + h * a->res1_high_mix +
                  (a->comb[t1] + a->comb[t2]) * a->comb_mix;
  a->midf_in = m;
  const float n =
      a->midf_a +
      (((prev - a->midf_b) - a->midf_a * a->midf_damp) + m) * a->midf_k;
  const float o = a->midf_b + a->midf_k * n;
  a->midf_a = n;
  const float y = o - (a->res2_b + a->res2_a * a->res2_damp);
  a->midf_b = o;
  const float r2 = a->res2_a + a->res2_k * y;
  a->res2_a = r2;
  a->res2_b = a->res2_b + a->res2_k * r2;
  return y * a->out;
}
