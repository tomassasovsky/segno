/* The Looper X Mod pedal's effects, ported from its firmware: see
 * engine_fx_lx_mod.h. The firmware's functions each part comes from are
 * named on it (Ghidra addresses in the Looper X binary). The arithmetic is
 * the firmware's, operation for operation, unfused: the device runs
 * non-fused vmla/vmls, so this file never contracts a multiply-add. */
#include "engine_fx_lx_mod.h"

#include <math.h>
#include <string.h>

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* The host block the engine runs the firmware with: its update cadence
 * (LE_FX_UPDATE_FRAMES). */
#define LE_LX_BLOCK 32

/* FUN_002ccb9c: the glide covers 32 / fs of the way a sample, or the whole
 * way in a block if that is shorter. */
static void le_lx_base_prepare(le_lx_base* b, float fs) {
  const float c = (1.0f / fs) * 32.0f;
  b->fs = fs;
  b->inv_fs = 1.0f / fs;
  b->glide = c * (float)LE_LX_BLOCK > 1.0f ? 1.0f / (float)LE_LX_BLOCK : c;
}

/* One block glide (the firmware's, per setting): the per-sample step
 * toward [tgt], or 0 with [*cur] landed once the step is under 1e-6.
 * Returns whether it still moves. */
static int le_lx_glide(float* cur, float tgt, float k, float* step) {
  *step = (tgt - *cur) * k;
  if (fabsf(*step) < 1e-6f) {
    *cur = tgt;
    *step = 0.0f;
    return 0;
  }
  return 1;
}

/* ---- VintageChorus: prepare FUN_002e3b50, setParam FUN_002dbd10, process
 * FUN_002e3e74 ---- */

void le_lx_chorus_set(le_lx_chorus* c, int param, float v) {
  c->p[param] = v;
  switch (param) {
    case 0: { /* rate: 0.4..3.2 Hz, a step on 0..2 */
      const float i = c->b.inv_fs, mn = 0.4f, mx = 3.2f;
      c->inc = (i + i) * (mn + (mx - mn) * v);
      return; /* moves no glide */
    }
    case 1: c->depth_tgt = c->p[1] * c->p[1] * 0.0098f * c->b.fs; break;
    case 2: {
      const float d = 1.0f - v * 0.29f;
      c->dry_tgt = d;
      c->wet_tgt = (1.0f - c->fb_tgt) * 0.2175f * v;
      break;
    }
    case 3:
      c->fb_tgt = (2.0f - v) * v * 0.44f;
      le_lx_chorus_set(c, 2, c->p[2]); /* the wet gain follows */
      break;
    default: return;
  }
  c->gliding = 1;
}

void le_lx_chorus_prepare(le_lx_chorus* c, float fs, const float* p) {
  memset(c, 0, sizeof(*c));
  le_lx_base_prepare(&c->b, fs);
  for (int i = 0; i < 4; ++i) le_lx_chorus_set(c, i, p[i]);
  const float inv = c->b.inv_fs;
  /* The line's four one-poles: their corner moves above 64 kHz. */
  c->filt_coef = fs <= 64000.0f ? 0.24f + inv * 19051.0f
                                : 0.029f + inv * 33290.0f;
  c->lfo_coef = inv * 200.0f;
  const float f = fs > (float)LE_LX_MAX_RATE ? (float)LE_LX_MAX_RATE : fs;
  c->len = (int32_t)(f * 0.012f);
  c->dry = c->dry_tgt;
  c->wet = c->wet_tgt;
  c->gliding = 0;
  c->base = fs * 0.00175f;
  c->fb = c->fb_tgt;
  c->depth = c->depth_tgt;
}

void le_lx_chorus_begin(le_lx_chorus* c) {
  if (c->gliding) {
    const float k = c->b.glide;
    c->gliding = 0;
    c->gliding |= le_lx_glide(&c->dry, c->dry_tgt, k, &c->step_dry);
    c->gliding |= le_lx_glide(&c->wet, c->wet_tgt, k, &c->step_wet);
    c->gliding |= le_lx_glide(&c->fb, c->fb_tgt, k, &c->step_fb);
    /* The depth lands under a step of 1e-6 too, but glides on only while
     * it is more than 0.1 samples (and a share of itself) away. */
    const float diff = c->depth_tgt - c->depth;
    c->step_depth = diff * k;
    if (fabsf(c->step_depth) < 1e-6f) {
      c->depth = c->depth_tgt;
      c->step_depth = 0.0f;
    }
    if (0.1f + c->depth * 0.001f < fabsf(diff)) c->gliding = 1;
    c->block_gliding = c->gliding;
  } else {
    c->block_gliding = 0;
  }
}

void le_lx_chorus_tick(le_lx_chorus* c, float* l, float* r) {
  float* buf = c->buf;
  float depth = c->depth;
  if (c->block_gliding) {
    depth = depth + c->step_depth;
    c->dry = c->step_dry + c->dry;
    c->wet = c->wet + c->step_wet;
    c->fb = c->step_fb + c->fb;
    c->depth = depth;
  }
  const float xl = *l, xr = *r;
  /* The LFO: a triangle on 0..2, bent by t + 0.1 t (t - 1), smoothed. */
  float ph = c->phase + c->inc;
  if (ph > 2.0f) ph = ph - 2.0f;
  c->phase = ph;
  if (ph > 1.0f) ph = 2.0f - ph;
  const float tm1 = ph - 1.0f, t01 = ph * 0.1f;
  float u = ph - c->lfo;
  u = u + tm1 * t01;
  const float lfo = c->lfo + u * c->lfo_coef;
  const float dl = c->base + lfo * depth;
  c->lfo = lfo;
  const float am = 0.455f + lfo * 0.045f;
  /* The tap: Catmull-Rom on four samples, as the asm orders it. */
  const int32_t di = (int32_t)dl;
  const float fr = dl - (float)di;
  int32_t widx = c->widx;
  int32_t k = di + widx;
  widx = widx - 1;
  /* One wrap is the firmware's. Above LE_LX_MAX_RATE the line stops
   * growing while the delay does not, so the wrap repeats there and the
   * tap stays on the line. */
  while (k >= c->len) k -= c->len;
  const float* q = buf + k + 1;
  const float d = q[2], cc = q[1], a = q[-1], b = q[0];
  const float a2 = a + a, bmc = b - cc;
  float dma = d - a;
  float s13 = cc * 4.0f - d;
  float cma = cc - a, b2 = b + b;
  dma = dma + bmc * 3.0f;
  s13 = s13 + a2;
  s13 = s13 - b * 5.0f;
  s13 = s13 + dma * fr;
  cma = cma + s13 * fr;
  b2 = b2 + cma * fr;
  const float wet = b2 * am;
  if (widx < 0) { /* wrap, and copy the line's start past its end */
    widx = c->len - 1;
    float* g = buf + c->len + 2;
    g[0] = buf[2];
    g[-1] = buf[1];
    g[-2] = buf[0];
  }
  c->widx = widx;
  /* The firmware also adds a tap at a fixed 5 ms whose gain is always 0;
   * it is left out. */
  float sum = xl + xr;
  float yl = wet * c->wet;
  sum = sum + 1e-8f;
  yl = yl + xl * c->dry;
  float yr = wet * c->wet;
  yr = yr + xr * c->dry;
  /* The line's input: the sum and the fed-back wet through four
   * one-poles. */
  float ec = c->filt[0], f0 = c->filt[1], f4 = c->filt[2], f8 = c->filt[3];
  const float cf = c->filt_coef;
  float t = sum - ec;
  float s17 = f4 + f8;
  t = t + wet * c->fb;
  s17 = f0 - s17;
  ec = ec + t * cf;
  t = ec - f0;
  f0 = f0 + t * cf;
  s17 = s17 + f0;
  f4 = f4 + s17 * cf;
  f8 = f8 + cf * f4;
  c->filt[0] = ec;
  c->filt[1] = f0;
  c->filt[2] = f4;
  c->filt[3] = f8;
  buf[widx] = f8;
  *l = yl;
  *r = yr;
}

/* ---- VintagePhaser: prepare FUN_002e9134, setParam FUN_002e92bc,
 * process FUN_002e95dc ---- */

#define LE_LX_PHASER_UPDATE 64

/* The model's index, round(3 v); Tron (3) is not ported. */
static int le_lx_phaser_model(float v) {
  const int n = 3;
  const int i = (int)((double)((float)n * v) + 0.5);
  return i > n ? n : i;
}

void le_lx_phaser_set(le_lx_phaser* c, int param, float v) {
  c->p[param] = v;
  switch (param) {
    case 0: { /* rate: 0.1..10 Hz log, a step per update on -1..1 */
      const float mn = 0.1f, mx = 10.0f;
      const float hz = expf(v * logf(mx / mn)) * mn;
      const float s16 = (float)LE_LX_PHASER_UPDATE;
      const float s17 = c->b.inv_fs + c->b.inv_fs;
      c->inc = s16 * s17 * hz;
      le_lx_phaser_set(c, 3, c->p[3]);
      return;
    }
    case 1: { /* the sweep's centre and width, log of the coefficient */
      float s16, s17;
      switch (c->model) {
        case 3: {
          float a = v * 0.14f;
          a = a * (2.0f - v);
          const float s18 = a + v * 0.56f;
          s16 = a + 0.77f;
          s16 = s16 * 4.605f;
          s17 = s18 * 4.605f;
          break;
        }
        case 2: {
          s16 = 0.5f + v * 0.42f;
          const float s18 = v * 0.82f;
          s17 = s18 * 4.605f;
          s16 = s16 * 4.605f;
          break;
        }
        case 1: {
          s16 = 0.34f + v * 0.58f;
          const float s18 = s16 - (1.0f - v) * 0.34f;
          s16 = s16 * 4.605f;
          s17 = s18 * 4.605f;
          break;
        }
        default: {
          const float a = v * 0.4f;
          s16 = v + (1.0f - v) * a;
          s16 = s16 * 0.287f;
          const float s18 = s16 + v * 0.44f;
          s16 = s16 + 0.69f;
          s16 = s16 * 4.605f;
          s17 = s18 * 4.605f;
          break;
        }
      }
      const float lg = logf(c->b.inv_fs * 6.28318548f);
      const float b = s16 + lg;
      c->sweep = s17;
      c->base = b + 4.605f;
      return;
    }
    case 2: {
      const float d = 2.0f - v, k = v * -0.9f;
      c->fb_raw = d * k;
      return;
    }
    case 3: c->offset_tgt = (v + v) + 1.0f; return;
    case 5:
      c->model = le_lx_phaser_model(v);
      le_lx_phaser_set(c, 1, c->p[1]);
      return;
    case 6: c->mix = v; return;
    default: return; /* 4: only the Phase offset type is ported */
  }
}

void le_lx_phaser_prepare(le_lx_phaser* c, float fs, const float* p) {
  memset(c, 0, sizeof(*c));
  le_lx_base_prepare(&c->b, fs);
  for (int i = 0; i < 7; ++i) le_lx_phaser_set(c, i, p[i]);
  c->left = 1;
  const float m = c->mix;
  c->dry = 1.0f - m * m;
  c->wet = (2.0f - m) * m;
  c->fb = c->fb_raw;
  c->offset = c->offset_tgt;
}

void le_lx_phaser_begin(le_lx_phaser* c) {
  const float k = c->b.glide, m = c->mix;
  le_lx_glide(&c->wet, (2.0f - m) * m, k, &c->step_wet);
  le_lx_glide(&c->dry, 1.0f - m * m, k, &c->step_dry);
  float fb = c->fb_raw;
  if (c->model != 1) fb = fb * 0.6f - 0.1f;
  le_lx_glide(&c->fb, fb, k, &c->step_fb);
}

/* One side's four stages on [x], its last output fed back into the
 * third. */
static float le_lx_phaser_side_tick(le_lx_phaser_side* s, float x, float fb,
                                    float wet, float dry) {
  const float A = s->a, B = s->b;
  const float t1 = s->s[0] + A * x;
  const float t2 = s->s[1] + B * t1;
  const float s1 = x - A * t1;
  const float s2 = t1 - B * t2;
  const float u = t2 + fb * s->last;
  const float t3 = s->s[2] + A * u;
  const float t4 = s->s[3] + B * t3;
  const float s3 = u - A * t3;
  const float y = t4 * wet;
  const float s4 = t3 - B * t4;
  s->s[3] = s4;
  s->last = t4;
  s->s[0] = s1;
  s->s[1] = s2;
  s->s[2] = s3;
  return y + x * dry;
}

/* A side's coefficient slopes toward exp(e) - 1 and k exp(e) - 1 over the
 * next update. */
static void le_lx_phaser_aim(le_lx_phaser_side* s, float e, float kk) {
  const float x = expf(e);
  float tb = -1.0f - s->b, ta = -1.0f - s->a;
  tb = tb + kk * x;
  ta = ta + x;
  s->a_slope = ta * (1.0f / (float)LE_LX_PHASER_UPDATE);
  s->b_slope = tb * (1.0f / (float)LE_LX_PHASER_UPDATE);
}

void le_lx_phaser_tick(le_lx_phaser* c, float* l, float* r) {
  if (c->model == 3) return; /* Tron is not ported: the input passes */
  if (--c->left == 0) {
    float pl = c->inc + c->phase;
    c->left = LE_LX_PHASER_UPDATE;
    if (pl > 1.0f) pl = pl - 2.0f;
    c->phase = pl;
    /* The right side runs the offset (gliding to its setting) on. */
    float o = c->offset;
    const float d = c->offset_tgt - o;
    o = o + d * c->inc;
    float pr = o + pl;
    c->offset = o;
    if (pr > 1.0f) {
      float t;
      do {
        t = pr;
        pr = pr - 2.0f;
      } while (t > 3.0f);
    }
    const float base = c->base, sw = c->sweep;
    float el, er, kk;
    if (c->model == 0) {
      kk = 0.03f;
      const float al = fabsf(pl), ar = fabsf(pr);
      const float s6 = 1.0f - al, s8 = 1.0f - ar, s7 = al * 0.3f,
                  s12 = ar * 0.3f;
      const float tl = s6 * s7 - al, tr = s8 * s12 - ar;
      el = base + tl * sw;
      er = base + tr * sw;
    } else {
      kk = c->model == 1 ? 1.0f : 0.39f;
      const float ql = pl * pl, qr = pr * pr;
      const float s8 = ql - 2.0f, s13 = ql * sw, s12 = qr - 2.0f,
                  s15 = qr * sw;
      el = base + s8 * s13;
      er = base + s12 * s15;
    }
    le_lx_phaser_aim(&c->side[0], el, kk);
    le_lx_phaser_aim(&c->side[1], er, kk);
  }
  for (int s = 0; s < 2; ++s) {
    le_lx_phaser_side* d = &c->side[s];
    d->a = d->a_slope + d->a;
    d->b = d->b_slope + d->b;
  }
  *l = le_lx_phaser_side_tick(&c->side[0], *l + 1e-8f, c->fb, c->wet, c->dry);
  *r = le_lx_phaser_side_tick(&c->side[1], *r + 1e-8f, c->fb, c->wet, c->dry);
  c->wet = c->step_wet + c->wet;
  c->fb = c->step_fb + c->fb;
  c->dry = c->step_dry + c->dry;
}

/* ---- VintageFlanger: prepare FUN_002ec064, setParam FUN_002e6760,
 * process FUN_002e8b80 ---- */

void le_lx_flanger_set(le_lx_flanger* c, int param, float v) {
  c->p[param] = v;
  switch (param) {
    case 0: { /* rate: 0.016..10 Hz log, a step on 0..1 */
      const float mn = 0.016f, mx = 10.0f;
      c->inc = c->b.inv_fs * (expf(v * logf(mx / mn)) * mn);
      break;
    }
    case 1: {
      const float q = (1.0f - v) * (1.0f - v);
      const float a = 0.0135f - q * 0.0134f;
      c->min_delay = (1e-4f + q * 7e-4f) * c->b.fs;
      c->sweep = a * c->b.fs;
      break;
    }
    case 2:
      c->fb_gain = v <= 0.91f ? v * 1.1f : (v - 0.91f) * 1.5f + 1.0f;
      c->gain_tgt =
          v >= 0.6f ? (v - 0.6f) * 3.125f * (0.6f - v) + 1.0f : 1.0f;
      break;
    case 3: c->floor = -expf(v * 2.5f - 4.15f); break;
    case 4: c->mix_tgt = v; break;
    default: break;
  }
}

void le_lx_flanger_prepare(le_lx_flanger* c, float fs, const float* p) {
  memset(c, 0, sizeof(*c));
  le_lx_base_prepare(&c->b, fs);
  for (int i = 0; i < 5; ++i) le_lx_flanger_set(c, i, p[i]);
  c->fb_coef = c->b.inv_fs * 16000.0f;
  const float f = fs > (float)LE_LX_MAX_RATE ? (float)LE_LX_MAX_RATE : fs;
  c->len = (int32_t)(f * 0.015f) * 2;
  c->widx = 1;
  c->delay = c->min_delay;
  c->gain = c->gain_tgt;
  c->mix = c->mix_tgt;
  c->smooth = c->b.inv_fs * 25.0f;
}

void le_lx_flanger_begin(le_lx_flanger* c) {
  const float k = c->b.glide;
  le_lx_glide(&c->mix, c->mix_tgt, k, &c->step_mix);
  le_lx_glide(&c->gain, c->gain_tgt, k, &c->step_gain);
}

void le_lx_flanger_tick(le_lx_flanger* c, float* l, float* r) {
  float* buf = c->buf;
  const float g = c->gain;
  const int32_t wi = c->widx;
  /* The feedback, its DC taken out, joins both sides' input. */
  float fb = c->fb_gain * c->fb_state;
  float* p = buf + wi;
  const int32_t w2 = wi - 2, w1 = wi - 1;
  float lp = c->dc;
  const float t = fb - lp;
  lp = lp + t * c->smooth;
  fb = fb - lp;
  c->dc = lp;
  const float xr = *r, xl = *l;
  p[0] = fb + xr * g;
  p[-1] = fb + xl * g;
  /* The delay follows a 0..0.5 triangle through a one-pole. */
  float ph = c->phase + c->inc;
  c->gain = c->gain + c->step_gain;
  float d = c->delay;
  float u = c->min_delay - d;
  if (ph > 1.0f) ph = ph - 1.0f;
  c->phase = ph;
  if (ph > 0.5f) ph = 1.0f - ph;
  u = u + ph * c->sweep;
  d = d + u * c->smooth;
  const int32_t di = (int32_t)d;
  c->delay = d;
  int32_t idx = w1 + di * 2;
  const float fr = d - (float)di;
  while (idx >= c->len) idx -= c->len; /* as the chorus's, above the cap */
  const float* q = buf + idx;
  float a0 = q[0], a1 = q[1], a2 = q[2], a3 = q[3];
  c->widx = w2;
  a2 = a2 - a0;
  a3 = a3 - a1;
  const float wl = a0 + a2 * fr, wr = a1 + a3 * fr;
  if (w2 < 0) { /* wrap, and copy the first pair past the end */
    float* gd = buf + c->len + 1;
    gd[0] = buf[1];
    c->widx = c->len - 1;
    gd[-1] = buf[0];
  }
  /* The taps' sum through the two poles, floored at the headroom. */
  float z = c->fb_lp, e = c->fb_state;
  const float fl = c->floor, cf = c->fb_coef;
  const float dl = wl - xl, mix = c->mix, dr = wr - xr;
  float s = 1e-8f - z;
  if (e < fl) e = fl;
  *l = xl + dl * mix;
  s = s + wl;
  s = s + wr;
  s = s - e;
  s = s - e;
  e = e + s * cf;
  z = z + cf * e;
  c->fb_state = e;
  c->fb_lp = z;
  *r = xr + dr * c->mix;
  c->mix = c->mix + c->step_mix;
}

/* ---- VintageTremolo: prepare FUN_002ea37c, setParam FUN_002ea094 (rate
 * FUN_002e68ec), process FUN_002ea408 ---- */

/* The rate (0.25..13 Hz log, the range built at 0xf0750) and the square's
 * rise and fall, which the stereo setting changes. */
static void le_lx_tremolo_rate(le_lx_tremolo* c) {
  const float v = c->p[2];
  const float e = expf(v * logf(13.0f / 0.25f));
  c->inc = c->b.inv_fs * 0.25f * e;
  const float nf = -c->b.inv_fs;
  if (c->r_offset == 0.0f) {
    const float a = expf(nf * 60.3f);
    c->threshold = 0.58f;
    c->rise = 1.0f - a;
    c->fall = 1.0f - expf(nf * 16.4f);
  } else {
    const float a = expf(3.6f + v * 1.6f);
    const float b = expf(a * nf);
    c->rise = 1.0f - b;
    c->threshold = 0.57f + v * v * 0.15f;
    const float k = expf(v + v + 2.8f);
    c->fall = 1.0f - expf(k * nf);
  }
}

void le_lx_tremolo_set(le_lx_tremolo* c, int param, float v) {
  c->p[param] = v;
  switch (param) {
    case 0: c->depth = v; break;
    case 2: le_lx_tremolo_rate(c); break;
    case 3: c->square = v >= 0.5f; break;
    case 5:
      c->r_offset = v >= 0.5f ? 0.5f : 0.0f;
      le_lx_tremolo_rate(c);
      break;
    default: break; /* 1, 4: sync is not ported */
  }
}

void le_lx_tremolo_prepare(le_lx_tremolo* c, float fs, const float* p) {
  memset(c, 0, sizeof(*c));
  le_lx_base_prepare(&c->b, fs);
  for (int i = 0; i < 6; ++i) le_lx_tremolo_set(c, i, p[i]);
  c->gain[1] = 1.0f;
  c->phase = 1.0f;
  c->gain[0] = 1.0f;
  c->depth_glide = c->depth * 1.3f;
}

void le_lx_tremolo_begin(le_lx_tremolo* c) {
  if (!c->square) {
    le_lx_glide(&c->depth_glide, c->depth * 1.3f, c->b.glide, &c->step_depth);
  } else {
    float lo = 1.0f - c->depth * c->depth;
    if (lo < 1e-8f) lo = 1e-8f;
    c->low = lo;
  }
}

void le_lx_tremolo_tick(le_lx_tremolo* c, float* l, float* r) {
  if (!c->square) {
    /* A cubic of the phase; the gain glides toward it at 0.003. */
    float ph = c->phase + c->inc;
    const float cur = c->depth_glide;
    c->depth_glide = c->step_depth + cur;
    if (ph > 1.0f) ph = ph - 1.0f;
    float ph2 = ph + c->r_offset;
    c->phase = ph;
    const float x = (ph + ph) - 1.0f;
    if (ph2 > 1.0f) ph2 = ph2 - 1.0f;
    const float x2 = (ph2 + ph2) - 1.0f;
    float a = x * x - 1.0f;
    a = a * x - 0.3849f;
    const float gl =
        c->gain[0] + ((1.0f - c->gain[0]) + a * cur) * 0.003f;
    c->gain[0] = gl;
    float b = x2 * x2 - 1.0f;
    b = b * x2 - 0.3849f;
    c->gain[1] = c->gain[1] + ((1.0f - c->gain[1]) + b * cur) * 0.003f;
    *l = *l * gl;
    *r = *r * c->gain[1];
    return;
  }
  /* The square: on below the threshold, a one-pole rise and fall, the
   * gain squared. */
  const float th = c->threshold;
  float gl = c->gain[0];
  float ph = c->inc + c->phase;
  if (ph > 1.0f) ph = ph - 1.0f;
  float ph2 = ph + c->r_offset;
  c->phase = ph;
  if (ph2 > 1.0f) ph2 = ph2 - 1.0f;
  float d, k;
  if (th > ph) {
    d = 1.0f - gl;
    k = c->rise;
  } else {
    d = c->low - gl;
    k = c->fall;
  }
  gl = d * k + gl;
  const float gr = c->gain[1];
  float d2, k2;
  if (th > ph2) {
    d2 = 1.0f - gr;
    k2 = c->rise;
  } else {
    d2 = c->low - gr;
    k2 = c->fall;
  }
  c->gain[0] = gl;
  c->gain[1] = d2 * k2 + gr;
  *l = gl * gl * *l;
  *r = c->gain[1] * c->gain[1] * *r;
}
