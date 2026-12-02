/*
 * engine_fx_lx_delay.c — Air::WZ::FinalDelay, the Looper X 1.0.2's delay,
 * ported from its firmware (SEG-121): prepare FUN_002d2fcc with the base's
 * FUN_002ccb9c, tempo update FUN_002cdc40, process FUN_002d20dc, setParam
 * FUN_002ce888, the peaking design FUN_0044d340. The arithmetic is the
 * firmware's, in float32 and in its order; the offline port it comes from
 * scores -114 dB mean against the Guitar Delay's captures.
 *
 * The class, per side: the tap, a one-pole low-pass (Damp), an RBJ peaking
 * section (Q 0.8, gain 1 + 3 Reso^2 at Reso Freq), then a limiter on both
 * sides at once (max(|L| + 0.01, |R|): attack 1 - exp(-2000/sr), release
 * 1 - exp(-10/sr) toward 0.69, gain 0.7/env above 0.7). The ring takes
 * 1e-8 + (in + echo x Feedback x gain^-0.75). The echoes then cross-mix by
 * (1 - Width) / 2 and pass a one-pole high-pass (LowCut). Mix: wet (2m)^2
 * and dry 1 up to 50 %; above it wet 1 and dry (1 + 2 (0.5 - m))^2.
 *
 * Time: synced, samples per beat x 0.5 x the note value in eighths, halved
 * while longer than the ring (1 s); free, sr x 0.0005 x (1 + 3999 v^2).
 * Ratio below 0.495 shortens the left side to (f + 0.5) T, above 0.505 the
 * right to (1.5 - f) T (f the ratio stretched by 1.0101 around 0.5). Then
 * the longer side's echo feeds both channels back, and the shorter side's
 * partner plays at 1 - (ratio - 1)(1 - Feedback) Width. With the sides
 * alike the taps cross: the left output reads the right channel T frames
 * back, the right the left T - 1 back. A new time crossfades from the old
 * over sr / 32 samples a block's step at a time.
 */
#include "engine_fx_lx_delay.h"

#include <math.h>
#include <string.h>

/* The firmware's float arithmetic as written: no fused multiply-adds (GCC
 * ignores the standard pragma). */
#pragma STDC FP_CONTRACT OFF
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC optimize("fp-contract=off")
#endif

#include "engine_fx_lx_delay_tables.inc"

#define LE_LX_DLY_NOTES 19    /* the last note value's index */
#define LE_LX_DLY_SNAP 9.99999997e-07f /* a glide lands below this step */

/* [v] held to 0..1, NaN to 0. */
static float le_lx_clamp01(float v) {
  return !(v > 0.0f) ? 0.0f : v > 1.0f ? 1.0f : v;
}

void le_lx_delay_strip(int mode, float time, float feedback, float mix,
                       float freq, float damp, float ratio, float reso,
                       float res_freq, float out[LE_LX_DLY_PARAMS]) {
  mode = mode < 0 ? 0 : mode > 13 ? 13 : mode;
  out[LE_LX_DLY_TIME] = le_lx_clamp01(time);
  out[LE_LX_DLY_SYNC] = 1.0f; /* every strip's prepare syncs it */
  out[LE_LX_DLY_FEEDBACK] = le_lx_clamp01(feedback);
  out[LE_LX_DLY_MIX] = le_lx_clamp01(mix);
  if (mode < 12) {
    /* Guitar (FUN_0023d23c, Del Mode FUN_00252268): LowCut 43.7 Hz,
     * Width 0.75. */
    out[LE_LX_DLY_RATIO] = LE_LX_DLY_MODE[mode][0];
    out[LE_LX_DLY_DAMP] = LE_LX_DLY_MODE[mode][1];
    out[LE_LX_DLY_RESO] = LE_LX_DLY_MODE[mode][2];
    out[LE_LX_DLY_RESO_FREQ] = LE_LX_DLY_MODE[mode][3];
    out[LE_LX_DLY_LOWCUT] = 0.2f;
    out[LE_LX_DLY_WIDTH] = 0.75f;
  } else if (mode == 12) {
    /* Drum (FUN_0020bec8): Freq is the Reso Freq; Damp 2.46 kHz, Reso 0.3,
     * LowCut 43.7 Hz, Width 1. */
    out[LE_LX_DLY_RATIO] = 0.5f;
    out[LE_LX_DLY_DAMP] = 0.3f;
    out[LE_LX_DLY_RESO] = 0.3f;
    out[LE_LX_DLY_RESO_FREQ] = le_lx_clamp01(freq);
    out[LE_LX_DLY_LOWCUT] = 0.2f;
    out[LE_LX_DLY_WIDTH] = 1.0f;
  } else {
    /* Dub (FUN_00220300): its L/R and Damp knobs map onto the class's
     * Ratio (0.5 + 0.5 v) and Damp (1 - v); LowCut 95 Hz, Width 0.75. The
     * strip holds Mix at 1 (echoes only); the rack passes that as [mix]. */
    out[LE_LX_DLY_RATIO] = 0.5f + 0.5f * le_lx_clamp01(ratio);
    out[LE_LX_DLY_DAMP] = 1.0f - le_lx_clamp01(damp);
    out[LE_LX_DLY_RESO] = le_lx_clamp01(reso);
    out[LE_LX_DLY_RESO_FREQ] = le_lx_clamp01(res_freq);
    out[LE_LX_DLY_LOWCUT] = 0.4f;
    out[LE_LX_DLY_WIDTH] = 0.75f;
  }
}

/* wzParameterTypeExp: lo x expf(v x logf(hi / lo)). */
static float le_lx_exp(float lo, float hi, float v) {
  return expf(v * logf(hi / lo)) * lo;
}

/* The one-pole coefficient used across AIR, (2 pi + (w - 1) w 17.7) w, in
 * its two operand orders (Damp's, LowCut's). */
static float le_lx_pole(float w) {
  return (6.28318548f + (w - 1.0f) * w * 17.7000008f) * w;
}
static float le_lx_pole_cut(float w) {
  return (6.28318548f + w * 17.7000008f * (w - 1.0f)) * w;
}

/* FUN_0044d340: a peak of gain [g] at [hz], Q 0.8 (alpha = 0.625 sin w),
 * A = sqrt(g); [clear] also zeroes its state. */
static void le_lx_peak_design(le_lx_peak* c, float hz, float g, float sr,
                              int clear) {
  const float w = (hz * 6.28318548f) / sr;
  const float s = sinf(w);
  const float co = cosf(w);
  const float al = s * 0.625f;
  const float m2c = co * -2.0f;
  const float a = sqrtf(g);
  const float ia = al / a;
  const float aa = a * al;
  const float inv = 1.0f / (ia + 1.0f);
  c->b0 = (aa + 1.0f) * inv;
  c->b1 = m2c * inv;
  c->b2 = (1.0f - aa) * inv;
  c->a1 = m2c * inv;
  c->a2 = (1.0f - ia) * inv;
  if (clear) c->z1 = c->z2 = 0.0f;
}

/* LAB_002cddc8: the shorter side's partner's level, sides apart. */
static void le_lx_spread_levels(le_lx_delay* d) {
  const float k = (1.0f - d->fb_to) * d->p[LE_LX_DLY_WIDTH];
  const float r = (float)d->tap_l / (float)d->tap_r;
  if (!(r < 1.0f)) {
    d->side_r = 1.0f;
    d->side_l = 1.0f - (r - 1.0f) * k;
  } else {
    const float ir = 1.0f / r;
    d->side_l = 1.0f;
    d->side_r = 1.0f - (ir - 1.0f) * k;
  }
}

static void le_lx_levels(le_lx_delay* d) {
  if (d->spread) {
    le_lx_spread_levels(d);
  } else {
    d->side_l = 1.0f;
    d->side_r = 1.0f;
  }
}

/* FUN_002cdc40: the taps' offsets from Time, Sync, Ratio and the tempo. */
static void le_lx_set_time(le_lx_delay* d) {
  float t = le_lx_clamp01(d->p[LE_LX_DLY_TIME]);
  if (!d->sync) {
    t = d->sr * 0.000500000024f * (1.0f + 3999.0f * (t * t));
  } else {
    int i = (int)((double)((float)LE_LX_DLY_NOTES * t) + 0.5);
    if (i > LE_LX_DLY_NOTES) i = LE_LX_DLY_NOTES;
    t = (float)d->spb * 0.5f * LE_LX_DLY_NOTE8[i];
  }
  /* Longer than the ring, it halves until it fits. The firmware does this
   * for a synced time only; a free one (up to 4 s, which no strip uses)
   * would read past its 1 s ring, so here it halves too. */
  if (d->wrap != 0) {
    while (d->wrap < (int)t * 2) t = t * 0.5f;
  }
  /* The ratio stretched around 0.5; between 0.495 and 0.505 it is 0.5. */
  const float v = d->p[LE_LX_DLY_RATIO];
  float f;
  if (v < 0.495000005f) {
    f = v * 1.01010096f;
  } else if (v < 0.504999995f) {
    f = 0.5f;
  } else {
    f = (v - 1.0f) * 1.01010096f + 1.0f;
  }
  if (f < 0.5f) { /* the left side shorter */
    d->tap_l = (int)((f + 0.5f) * t) << 1;
    d->tap_r = (int)t * 2 - 1;
  } else { /* the right side shorter, or the two alike */
    d->tap_l = (int)t << 1;
    d->tap_r = (int)((1.5f - f) * t) * 2 - 1;
  }
  ++d->moves;
  if (d->spread) {
    le_lx_spread_levels(d);
    return;
  }
  d->tap_l = d->tap_r;
  d->side_l = 1.0f;
  d->side_r = 1.0f;
}

void le_lx_delay_set(le_lx_delay* d, int k, float v) {
  if (k < 0 || k >= LE_LX_DLY_PARAMS) return;
  d->p[k] = v;
  switch (k) {
    case LE_LX_DLY_TIME:
      le_lx_set_time(d);
      break;
    case LE_LX_DLY_SYNC:
      d->sync = !(v < 0.5f);
      le_lx_set_time(d);
      break;
    case LE_LX_DLY_RATIO:
      d->spread = fabsf(v - 0.5f) > 0.00999999978f;
      le_lx_set_time(d);
      break;
    case LE_LX_DLY_FEEDBACK:
      d->fb_to = v;
      le_lx_levels(d);
      break;
    case LE_LX_DLY_DAMP:
      d->lp_k = le_lx_pole(le_lx_exp(1000.0f, 20000.0f, v) * d->inv_sr);
      break;
    case LE_LX_DLY_RESO: {
      const float g = v * v * 3.0f + 1.0f;
      d->reso_g = g;
      le_lx_peak_design(&d->pk[0], d->reso_hz, g, d->sr, 0);
      le_lx_peak_design(&d->pk[1], d->reso_hz, g, d->sr, 0);
      const float ig = 1.0f / g;
      d->fb_trim = sqrtf(ig) * sqrtf(sqrtf(ig));
      break;
    }
    case LE_LX_DLY_RESO_FREQ: {
      const float hz = le_lx_exp(100.0f, 10000.0f, v);
      d->reso_hz = hz;
      le_lx_peak_design(&d->pk[0], hz, d->reso_g, d->sr, 0);
      le_lx_peak_design(&d->pk[1], hz, d->reso_g, d->sr, 0);
      break;
    }
    case LE_LX_DLY_LOWCUT:
      d->hp_k = le_lx_pole_cut(le_lx_exp(20.0f, 1000.0f, v) * d->inv_sr);
      break;
    case LE_LX_DLY_WIDTH:
      d->cross_to = (1.0f - v) * 0.5f;
      le_lx_levels(d);
      break;
    case LE_LX_DLY_MIX:
      if (v <= 0.5f) {
        d->dry_to = 1.0f;
        d->wet_to = (v + v) * (v + v);
      } else {
        const float t = (0.5f - v) + (0.5f - v) + 1.0f;
        d->wet_to = 1.0f;
        d->dry_to = t * t;
      }
      break;
    default:
      break;
  }
}

static void le_lx_set_all(le_lx_delay* d) {
  for (int k = 0; k < LE_LX_DLY_PARAMS; ++k) le_lx_delay_set(d, k, d->p[k]);
}

void le_lx_delay_prepare(le_lx_delay* d, const float p[LE_LX_DLY_PARAMS],
                         float* ring, int32_t frames, float sr, double spb) {
  memset(d, 0, sizeof *d);
  memcpy(d->p, p, sizeof d->p);
  d->ring = ring;
  d->spb = spb;
  d->sr = sr;
  d->inv_sr = 1.0f / sr;
  d->rate = (1.0f / sr) * 32.0f;
  if (d->rate * (float)LE_LX_DELAY_BLOCK > 1.0f) {
    d->rate = 1.0f / (float)LE_LX_DELAY_BLOCK;
  }
  const int32_t n = (int32_t)sr < frames ? (int32_t)sr : frames;
  d->wrap = n << 1;
  /* The firmware sets everything twice, settling the glides on the first
   * pass's values in between. */
  le_lx_set_all(d);
  d->cur_l = d->to_l = d->tap_l;
  d->cur_r = d->to_r = d->tap_r;
  d->wet = d->wet_to;
  d->dry = d->dry_to;
  d->fb = d->fb_to * d->fb_trim;
  d->cross = d->cross_to;
  d->moves_seen = 0;
  d->moves = 0;
  d->xpos = 0.0f;
  d->in_gain = 0.0f;
  le_lx_set_all(d);
  d->cur_l = d->to_l;
  d->cur_r = d->to_r;
  d->att = 1.0f - expf(-1999.99988f / sr);
  d->rel = 1.0f - expf(-10.0f / sr);
  le_lx_peak_design(&d->pk[0], d->reso_hz, d->reso_g, sr, 1);
  le_lx_peak_design(&d->pk[1], d->reso_hz, d->reso_g, sr, 1);
}

void le_lx_delay_tempo(le_lx_delay* d, double spb) {
  d->spb = spb;
  le_lx_set_time(d);
}

/* The glide of [*cur] toward [to] this block: its step a frame, 0 once it
 * has landed. */
static float le_lx_glide(float* cur, float to, float rate) {
  float s = (to - *cur) * rate;
  if (fabsf(s) < LE_LX_DLY_SNAP) {
    *cur = to;
    s = 0.0f;
  }
  return s;
}

void le_lx_delay_begin(le_lx_delay* d) {
  d->xf = d->moves != d->moves_seen || d->xpos != 0.0f;
  const float rate = d->rate;
  d->s_cross = le_lx_glide(&d->cross, d->cross_to, rate);
  d->s_dry = le_lx_glide(&d->dry, d->dry_to, rate);
  d->s_wet = le_lx_glide(&d->wet, d->wet_to, rate);
  d->s_fb = le_lx_glide(&d->fb, d->fb_to * d->fb_trim, rate);
  d->s_in = (1.0f - d->in_gain) * rate;
  if (fabsf(d->s_in) < LE_LX_DLY_SNAP) {
    d->s_in = 0.0f;
    d->in_gain = 1.0f;
  }
  if (!d->xf) return;
  const float pos = d->xpos;
  float step = rate;
  if (pos + (float)LE_LX_DELAY_BLOCK * step > 1.0f) {
    step = (1.0f - pos) / (float)LE_LX_DELAY_BLOCK;
  }
  d->s_x = step;
  if (pos == 0.0f) { /* a crossfade starts toward the latest time */
    d->moves_seen = d->moves;
    d->to_l = d->tap_l;
    d->to_r = d->tap_r;
  }
}

void le_lx_delay_end(le_lx_delay* d) {
  if (d->xf && d->xpos >= 0.99000001f) {
    d->cur_l = d->to_l;
    d->cur_r = d->to_r;
    d->xpos = 0.0f;
  }
}

/* The ring at float [i] counted from the write head [back] floats ago, or
 * silence where nothing has been written since prepare. */
static inline float le_lx_tap(const le_lx_delay* d, int32_t back) {
  int32_t i = d->w - back;
  if (i < 0) i += d->wrap;
  return i < d->filled ? d->ring[i] : 0.0f;
}

void le_lx_delay_frame(le_lx_delay* d, float* l, float* r) {
  const int spread = d->spread;
  /* Sides alike, the right tap reads one float later: the left channel. */
  const int32_t odd = spread ? 0 : 1;
  float lpl, lpr, pos = 0.0f;
  if (d->xf) {
    pos = d->s_x + d->xpos;
    d->xpos = pos;
    const float t0 = le_lx_tap(d, d->cur_l), t1 = le_lx_tap(d, d->cur_r - odd);
    const float t2 = le_lx_tap(d, d->to_l), t3 = le_lx_tap(d, d->to_r - odd);
    lpl = d->lp_l + ((t0 - d->lp_l) + (t2 - t0) * pos) * d->lp_k;
    lpr = d->lp_r + ((t1 - d->lp_r) + (t3 - t1) * pos) * d->lp_k;
  } else {
    lpl = d->lp_l + (le_lx_tap(d, d->cur_l) - d->lp_l) * d->lp_k;
    lpr = d->lp_r + (le_lx_tap(d, d->cur_r - odd) - d->lp_r) * d->lp_k;
  }
  d->lp_l = lpl;
  d->lp_r = lpr;
  le_lx_peak* pl = &d->pk[0];
  le_lx_peak* pr = &d->pk[1];
  const float w1l = pl->z1, w2l = pl->z2, w1r = pr->z1, w2r = pr->z2;
  pl->z2 = w1l;
  pr->z2 = w1r;
  const float vl = lpl - (w1l * pl->a1 + w2l * pl->a2);
  float yl = w1l * pl->b1 + w2l * pl->b2 + vl * pl->b0;
  pl->z1 = vl;
  const float vr = lpr - (w1r * pr->a1 + w2r * pr->a2);
  float yr = w1r * pr->b1 + w2r * pr->b2 + vr * pr->b0;
  pr->z1 = vr;
  /* The limiter, on the louder side. */
  float a = fabsf(yl) + 0.00999999978f;
  const float b = fabsf(yr);
  if (a < b) a = b;
  float env = d->env;
  if (env < a) {
    env = env + (a - env) * d->att;
  } else {
    env = env + (0.689999998f - env) * d->rel;
  }
  d->env = env;
  if (env > 0.699999988f) {
    const float g = 0.699999988f / env;
    yl = yl * g;
    yr = yr * g;
  }
  const float xl = *l, xr = *r;
  const float gin = d->s_in + d->in_gain;
  d->in_gain = gin;
  const float kq = 9.99999994e-09f;
  float* ring = d->ring;
  const int32_t w = d->w;
  if (!spread) {
    ring[w] = kq + (xl + yl * d->fb) * gin;
    ring[w + 1] = kq + (xr + yr * d->fb) * gin;
  } else {
    /* The longer side's echo into both; mid-crossfade, the old taps'
     * longer side's toward the new one's. */
    const float fo = d->cur_r < d->cur_l ? yl : yr;
    float fv;
    if (d->xf) {
      const float fn = d->to_r < d->to_l ? yl : yr;
      fv = (fo + (fn - fo) * pos) * d->fb;
    } else {
      fv = fo * d->fb;
    }
    ring[w] = kq + (fv + xl) * gin;
    ring[w + 1] = kq + (fv + xr) * gin;
  }
  d->w = w + 2 == d->wrap ? 0 : w + 2;
  if (d->filled < d->wrap) d->filled += 2;
  const float c = d->s_cross + d->cross;
  const float dry = d->s_dry + d->dry;
  const float wet = d->s_wet + d->wet;
  const float m = (yl - yr) * c;
  d->cross = c;
  d->dry = dry;
  d->fb = d->fb + d->s_fb;
  d->wet = wet;
  const float zl = yl - m, zr = m + yr;
  const float hl = d->hp_l + (zl - d->hp_l) * d->hp_k;
  const float hr = d->hp_r + (zr - d->hp_r) * d->hp_k;
  d->hp_l = hl;
  d->hp_r = hr;
  *l = dry * xl + wet * d->side_l * (zl - hl);
  *r = xr * dry + wet * d->side_r * (zr - hr);
}
