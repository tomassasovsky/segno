/* Air::WZ::StereoReverb from the Looper X firmware (SEG-122), ported from
 * the offline port that scores -112.3 dB mean against 104 captures of the
 * pedal (looperx-rig fxwave/reverb/reverb.c, FINDINGS section 15). The
 * float32 operations run in that port's order; the firmware's functions
 * (Ghidra VAs) are ctor FUN_004b22d4, prepare FUN_002ddc08, setParameter
 * FUN_002e5da8 and process FUN_002e45c8.
 *
 * The chain: an input low cut (a state-variable filter whose coefficient
 * glides 1 % a millisecond) and input width; the early reflections (eight
 * taps a side from one of 15 rooms) or a plain pre-delay; four tanks of six
 * series all-passes in a 4x4 feedback matrix with low and high decay bands;
 * the ER and tail gains; an output one-pole high cut, output width, dry and
 * wet. A change to Pre-Delay, Reverb Delay or the room fades the ER section
 * out, applies it and fades back in; a change to Room Size or Density does
 * the same to the tanks.
 *
 * Where this differs from the firmware:
 * - It runs one sample at a time, the firmware a block of LX_REV_BLOCK.
 *   Each block's decisions are taken where the firmware takes them (its
 *   first sample, or its last), so the output is the same sample for
 *   sample. The one decision the firmware takes after part of a block has
 *   run, the ER mode the gains stage uses after a swap, is worked out at
 *   the block's start from the fade's own arithmetic.
 * - The firmware stops processing once its input has been silent and its
 *   output under 1e-6 for 0.2 s (a CPU saving). This runs on, so a tail
 *   decays below -120 dBFS instead of stopping there.
 * - The lines are the slot's rings, and each all-pass has its own line
 *   instead of sharing its tank's write position (the same samples). */
#include "engine_fx_lx_reverb.h"

#include <math.h>
#include <string.h>

#include "engine_fx_lx_reverb_tables.inc"

/* The float32 order is the offline port's; a fused multiply-add rounds
 * differently. GCC reads the attribute, clang the pragma. */
#pragma STDC FP_CONTRACT OFF
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC optimize("fp-contract=off")
#endif

static const float LX_REV_DEFAULTS[LX_REV_PARAMS] = {
    0, 0, 0.5f, 1, 0.5f, 0.5f, 0.5f, 0.75f, 0.5f,
    0.5f, 0, 1, 0, 1, 0, 0.5f, 0.5f, 0.5f};
/* The order a change is set in: the Rev Mode table's, then the knobs'. */
static const int LX_REV_SET_ORDER[LX_REV_PARAMS] = {
    1, 3, 10, 11, 9, 17, 12, 14, 13, 5, 6, 15, 16, 2, 0, 4, 7, 8};

void lx_reverb_defaults(float p[LX_REV_PARAMS]) {
  memcpy(p, LX_REV_DEFAULTS, sizeof(LX_REV_DEFAULTS));
}

void lx_reverb_mode(int mode, float p[LX_REV_PARAMS]) {
  if (mode < 0) mode = 0;
  if (mode > 3) mode = 3;
  for (int i = 0; i < 14; ++i) p[LX_REV_MODE_PARAMS[i]] = LX_REV_MODES[mode][i];
}

/* The Drums strip's parameter 13 (FUN_002117cc case 0xd). */
void lx_reverb_lo_hi(float v, float p[LX_REV_PARAMS]) {
  const float half = 0.5f;
  float f6, f7, f8, f9, f10, f11;
  if (v <= half) {
    f7 = 1.0f;
    f9 = 1.0f;
    f10 = 0.0f;
    f6 = 0.5f;
  } else {
    const float x = (v - half) + (v - half);
    f9 = x + 1.0f;
    f10 = x * 0.600000024f;
    f7 = 1.0f - x;
    f6 = f9 * half;
  }
  f11 = 0.100000001f;
  f8 = f6;
  if (v < half) {
    const float y = (half - v) + (half - v);
    f6 = f6 - y * 0.400000006f;
    f7 = f7 + y;
    f11 = (1.0f - y) * 0.100000001f;
    f8 = (f9 - y) * half;
  }
  p[LX_REV_HIGH_CUT] = f6;
  p[LX_REV_LOW_CUT] = f10 + f11;
  p[LX_REV_FREQ_HIGH] = f8;
  p[LX_REV_FREQ_LOW] = f7 * half;
}

/* ---- lines ---- */

static inline float* lx_line_base(const lx_rev_line* ln, float* r0, float* r1) {
  return (ln->ring ? r1 : r0) + ln->at;
}

/* [i] steps from the write position, wrapped. */
static inline uint32_t lx_line_at(const lx_rev_line* ln, uint32_t i) {
  const uint32_t k = ln->w + i;
  return k >= ln->len ? k - ln->len : k;
}

static inline void lx_line_step(lx_rev_line* ln) {
  ln->w = ln->w == 0u ? ln->len - 1u : ln->w - 1u;
}

/* What the line wrote [d] samples ago, or silence before it had: the ring
 * holds what ran there before this was prepared. */
static inline float lx_line_read(const lx_reverb* s, const float* b,
                                 const lx_rev_line* ln, int32_t d) {
  return (uint32_t)d <= s->run ? b[lx_line_at(ln, (uint32_t)d)] : 0.0f;
}

/* ---- parameter types (static objects at 0xe01c8 / 0xe1700) ---- */

/* Exp(min, max): expf(v * logf(max / min)) * min. */
static float lx_exp_plain(float v, float mn, float mx) {
  const float l = logf(mx / mn);
  return expf(v * l) * mn;
}

/* ERType's 16-item list (Off, then the 15 rooms). */
static int lx_er_type_int(float v) {
  const int r = (int)((double)(15.0f * v) + 0.5);
  return r > 15 ? 15 : r < 0 ? 0 : r;
}

/* The equal-power curves, in the asm's order: k * (x * x) + 1. */
static float lx_eqp(float p) { return 1.0f + (p * 0.35f - 1.35f) * (p * p); }

/* ---- early reflections ---- */

/* FUN_002ee348: the designed taps and gains become the applied ones. A tap
 * past the line reads its end, as the firmware's clamp (never reached:
 * the line holds half a second, the longest read under 0.5 s). */
static void lx_er_apply(lx_rev_er* e) {
  const int32_t len = (int32_t)e->line.len;
  for (int k = 0; k <= LX_REV_ER_TAPS; ++k) {
    int32_t t = e->pre + (k == 0 ? e->rev_delay : e->tap[k - 1]);
    if (len <= t) t = len - 1;
    e->at[k] = t;
  }
  e->on = e->designed_on;
  for (int k = 0; k < LX_REV_ER_TAPS; ++k) e->g[k] = e->gain[k];
  e->out = 0.0f;
}

/* FUN_002ece30: the room's taps at the ER Length (spread). */
static void lx_er_design(lx_reverb* s) {
  float lt[LX_REV_ER_TAPS] = {0}, rt[LX_REV_ER_TAPS] = {0};
  float lg[LX_REV_ER_TAPS] = {0}, rg[LX_REV_ER_TAPS] = {0};
  int on = 0;
  if (s->er_type >= 1 && s->er_type <= 15) {
    memcpy(lt, LX_REV_ER_TIMES[s->er_type - 1], sizeof(lt));
    memcpy(rt, LX_REV_ER_TIMES[s->er_type - 1] + LX_REV_ER_TAPS, sizeof(rt));
    memcpy(lg, LX_REV_ER_GAIN_L[s->er_type - 1], sizeof(lg));
    memcpy(rg, LX_REV_ER_GAIN_R[s->er_type - 1], sizeof(rg));
    on = 1;
  }
  const float sc = (0.01f + s->er_spread * 0.99f) * s->er_sr;
  for (int k = 0; k < LX_REV_ER_TAPS; ++k) {
    s->er[0].tap[k] = (int32_t)(sc * lt[k]);
    s->er[1].tap[k] = (int32_t)(sc * rt[k]);
    s->er[0].gain[k] = lg[k];
    s->er[1].gain[k] = rg[k];
  }
  s->er[0].designed_on = on;
  s->er[1].designed_on = on;
}

/* FUN_002ecc8c: one sample into the ER line; returns the tail's read and
 * leaves the taps' sum in e->out. */
static inline float lx_er_tick(const lx_reverb* s, lx_rev_er* e, float* b,
                               float x) {
  lx_rev_line* ln = &e->line;
  b[ln->w] = x;
  const float r0 = lx_line_read(s, b, ln, e->at[0]);
  float q0 = lx_line_read(s, b, ln, e->at[1]) * e->g[0];
  float q1 = lx_line_read(s, b, ln, e->at[2]) * e->g[1];
  float q2 = lx_line_read(s, b, ln, e->at[3]) * e->g[2];
  float q3 = lx_line_read(s, b, ln, e->at[4]) * e->g[3];
  q0 = q0 + lx_line_read(s, b, ln, e->at[5]) * e->g[4];
  q1 = q1 + lx_line_read(s, b, ln, e->at[6]) * e->g[5];
  q2 = q2 + lx_line_read(s, b, ln, e->at[7]) * e->g[6];
  q3 = q3 + lx_line_read(s, b, ln, e->at[8]) * e->g[7];
  lx_line_step(ln);
  const float d0 = q0 + q2, d1 = q1 + q3;
  e->out = d0 + d1;
  return r0;
}

/* The plain pre-delay: the ER line's tail read alone. */
static inline float lx_er_delay(const lx_reverb* s, lx_rev_er* e, float* b,
                                float x) {
  lx_rev_line* ln = &e->line;
  b[ln->w] = x;
  const float y = lx_line_read(s, b, ln, e->at[0]);
  lx_line_step(ln);
  return y;
}

/* ---- tanks ---- */

/* FUN_002ec394, and FUN_002ec4f8 with the crossfade's read gain [g]. */
static inline float lx_tank_tick(const lx_reverb* s, lx_rev_tank* t,
                                 float* r0, float* r1, float x, float g,
                                 int fade) {
  float y, v;
  {
    lx_rev_line* ln = &t->ap[0];
    float* b = lx_line_base(ln, r0, r1);
    const float rd = lx_line_read(s, b, ln, t->n[0]);
    if (!fade) {
      v = x + t->bias;
      y = rd - t->coef[0] * v;
    } else {
      v = t->bias + g * x;
      y = g * rd - t->coef[0] * v;
    }
    b[ln->w] = v + t->coef[0] * y;
    lx_line_step(ln);
  }
  for (int k = 1; k < LX_REV_STAGES; ++k) {
    lx_rev_line* ln = &t->ap[k];
    float* b = lx_line_base(ln, r0, r1);
    const float raw = lx_line_read(s, b, ln, t->n[k]);
    const float rd = fade ? g * raw : raw;
    const float yk = rd - t->coef[k] * y;
    b[ln->w] = y + t->coef[k] * yk;
    lx_line_step(ln);
    if (k == 2) t->tap = yk;
    y = yk;
  }
  return y;
}

/* FUN_002ec718: the all-passes' delays at Room Size. */
static void lx_tank_lengths(lx_reverb* s) {
  const float sc =
      (0.01f + s->room_cur * 0.99f) * (s->tank_sr * 2.08333331e-05f);
  for (int i = 0; i < LX_REV_TANKS; ++i) {
    for (int k = 0; k < LX_REV_STAGES; ++k) {
      int32_t n = (int32_t)(sc * LX_REV_TANK_DELAYS[i][k]) + 1;
      const int32_t mx = (int32_t)s->tank[i].ap[k].len - 1;
      if (n < 1) n = 1;
      if (n > mx) n = mx;
      s->tank[i].n[k] = n;
    }
  }
}

static void lx_tank_coefs(lx_reverb* s, float p) {
  static const float c[LX_REV_STAGES] = {0.7f, 0.6f, 0.5f, 0.4f, 0.3f, 0.2f};
  for (int i = 0; i < LX_REV_TANKS; ++i) {
    for (int k = 0; k < LX_REV_STAGES; ++k) s->tank[i].coef[k] = p * c[k];
  }
}

/* LAB_002e6048: the feedback's mid gain and its low and high bands. */
static void lx_decay_gains(lx_reverb* s) {
  const float lo = s->rt_lo, m = s->rt, hi = s->rt_hi;
  s->g_mid = m * 0.7f;
  s->g_lo = lo <= 0.5f ? m * 1.39999998f * (lo - 0.5f)
                       : (1.0f - m) * (lo - 0.5f) * 1.39999998f;
  s->g_hi = hi <= 0.5f ? m * 1.39999998f * (hi - 0.5f)
                       : (1.0f - m) * (hi - 0.5f) * 1.39999998f;
}

/* ---- setParameter (FUN_002e5da8) ---- */

/* Input and Output Width (cases 9 and 0x11). */
static void lx_width(float w[4], float p) {
  const float pp = p + (p * p - 1.0f) * (p * 0.49558f);
  const float c1 = 1.0f - pp * 0.404402018f;
  const float t = (0.539888024f + pp * 1.46011198f) * 0.5f, u = 1.0f - t;
  const float ft = 1.0f + (t * 0.35f - 1.35f) * (t * t);
  const float fu = 1.0f + (u * 0.35f - 1.35f) * (u * u);
  const float d = ft - fu, e = (fu - ft) + 1.0f;
  w[0] = c1 * e;
  w[1] = c1 * d;
  w[2] = c1 * d;
  w[3] = c1 * e;
}

/* The one-poles at [hz] (cases 6, 7 and 0x10): a and b. */
static void lx_onepole(const lx_reverb* s, float* a_out, float* b_out,
                       float hz, int hp) {
  const float w = (s->inv_sr + s->inv_sr) * hz;
  const double dw = (double)w;
  float a, b;
  if (dw < 0.0004) {
    a = 0.99874419f;
    b = hp ? 0.999372125f : 0.00062790513f;
  } else if (dw <= 0.999) {
    const float sn = sinf(w * 1.57079637f), cs = cosf(w * 1.57079637f);
    a = (cs - sn) / (cs + sn);
    b = hp ? 0.5f + a * 0.5f : (1.0f - a) * 0.5f;
  } else {
    a = -0.996863425f;
    b = hp ? 0.00156828761f : 0.998431683f;
  }
  *a_out = a;
  *b_out = b;
}

/* Pre-Delay and Reverb Delay in samples: up to a quarter second each. */
static int32_t lx_delay_samples(const lx_reverb* s, float p, const lx_rev_er* e) {
  int32_t u = (int32_t)(uint32_t)(int32_t)(p * p * 0.248999998f * s->er_sr);
  if ((int32_t)e->line.len <= u) u = (int32_t)e->line.len - 1;
  return u & ~(u >> 31);
}

static void lx_set(lx_reverb* s, int idx, float p) {
  s->p[idx] = p;
  switch (idx) {
    case LX_REV_LOW_CUT:
      s->lc_tgt = p < 0.001f ? 0.0f : lx_exp_plain(p, 1.0f, 1000.0f) / s->sr;
      break;
    case LX_REV_PRE_DELAY:
    case LX_REV_DELAY:
      for (int c = 0; c < 2; ++c) {
        const int32_t d = lx_delay_samples(s, p, &s->er[c]);
        if (idx == LX_REV_PRE_DELAY) {
          s->er[c].pre = d;
        } else {
          s->er[c].rev_delay = d;
        }
      }
      if (s->running) {
        s->er_req++;
      } else {
        lx_er_apply(&s->er[0]);
        lx_er_apply(&s->er[1]);
      }
      break;
    case LX_REV_ER_TAIL_MIX:
      s->er_tgt = lx_eqp(p);
      s->tail_tgt = lx_eqp(1.0f - p);
      break;
    case LX_REV_ROOM_SIZE:
      if (!s->running) {
        s->room_cur = p;
        s->room_tgt = p;
        lx_tank_lengths(s);
      } else {
        s->room_tgt = p;
        s->tank_req++;
      }
      break;
    case LX_REV_TIME:
      s->rt = p;
      lx_decay_gains(s);
      break;
    case LX_REV_TIME_HIGH:
      s->rt_hi = p;
      lx_decay_gains(s);
      break;
    case LX_REV_TIME_LOW:
      s->rt_lo = p;
      lx_decay_gains(s);
      break;
    case LX_REV_FREQ_HIGH:
      lx_onepole(s, &s->hp_a, &s->hp_b, lx_exp_plain(p, 2000.0f, 20000.0f), 1);
      break;
    case LX_REV_HIGH_CUT:
      lx_onepole(s, &s->hc_a, &s->hc_b, lx_exp_plain(p, 1000.0f, 20000.0f), 0);
      break;
    case LX_REV_FREQ_LOW:
      lx_onepole(s, &s->lp_a, &s->lp_b, lx_exp_plain(p, 20.0f, 2000.0f), 0);
      break;
    case LX_REV_MIX:
      s->dry_tgt = lx_eqp(p);
      s->wet_tgt = lx_eqp(1.0f - p);
      break;
    case LX_REV_AMBIENCE:
      s->tap_g = lx_eqp(p);
      s->amb_g = lx_eqp(1.0f - p);
      break;
    case LX_REV_IN_WIDTH:
      lx_width(s->in_w, p);
      break;
    case LX_REV_OUT_WIDTH:
      lx_width(s->out_w, p);
      break;
    case LX_REV_ER_TYPE:
    case LX_REV_ER_LENGTH:
      if (idx == LX_REV_ER_TYPE) {
        s->er_type = lx_er_type_int(p);
      } else {
        s->er_spread = p;
      }
      lx_er_design(s);
      if (!s->running) {
        lx_er_apply(&s->er[0]);
        lx_er_apply(&s->er[1]);
      } else {
        s->er_req++;
      }
      break;
    case LX_REV_DENSITY:
      if (!s->running) {
        s->dens_cur = p;
        s->dens_tgt = p;
        lx_tank_coefs(s, p);
      } else {
        s->dens_tgt = p;
        s->tank_req++;
      }
      break;
    default:
      break;
  }
}

/* ---- the lines in the rings ---- */

/* Each ER line holds half a second (the firmware's), each all-pass its
 * longest delay and two; the all-passes go longest first to the ring with
 * more room, so the two fill evenly. */
static void lx_reverb_layout(lx_reverb* s, int cap) {
  uint32_t used[2];
  for (int c = 0; c < 2; ++c) {
    lx_rev_line* ln = &s->er[c].line;
    ln->ring = (uint32_t)c;
    ln->at = 0;
    ln->len = (uint32_t)(int32_t)(s->er_sr * 0.5f) + 2u;
    ln->w = 0;
    used[c] = ln->len;
  }
  const float kf = s->tank_sr * 2.08333331e-05f;
  int done[LX_REV_TANKS][LX_REV_STAGES] = {{0}};
  for (int n = 0; n < LX_REV_TANKS * LX_REV_STAGES; ++n) {
    int bi = 0, bk = 0;
    float best = -1.0f;
    for (int i = 0; i < LX_REV_TANKS; ++i) {
      for (int k = 0; k < LX_REV_STAGES; ++k) {
        if (!done[i][k] && LX_REV_TANK_DELAYS[i][k] > best) {
          best = LX_REV_TANK_DELAYS[i][k];
          bi = i;
          bk = k;
        }
      }
    }
    done[bi][bk] = 1;
    lx_rev_line* ln = &s->tank[bi].ap[bk];
    const uint32_t c = used[1] < used[0] ? 1u : 0u;
    ln->ring = c;
    ln->at = used[c];
    ln->len = (uint32_t)(int32_t)(kf * LX_REV_TANK_DELAYS[bi][bk]) + 2u;
    ln->w = 0;
    used[c] += ln->len;
  }
  s->cap = cap;
  s->fits = cap > 0 && used[0] <= (uint32_t)cap && used[1] <= (uint32_t)cap;
}

/* ---- prepare (ctor FUN_004b22d4, prepare FUN_002ddc08) ---- */

void lx_reverb_prepare(lx_reverb* s, float sr, int cap,
                       const float p[LX_REV_PARAMS]) {
  memset(s, 0, sizeof(*s));
  memcpy(s->p, p, sizeof(s->p));
  memcpy(s->want, p, sizeof(s->want));
  for (int i = 0; i < LX_REV_TANKS; ++i) s->tank[i].bias = 1.000000045813705e-18f;
  /* The effect context (FUN_002ccb9c). */
  s->sr = sr;
  s->inv_sr = 1.0f / sr;
  {
    const float k = (1.0f / sr) * 32.0f, kb = k * (float)LX_REV_BLOCK;
    s->ramp_k = k;
    if (kb != 1.0f && !(kb < 1.0f)) s->ramp_k = 1.0f / (float)LX_REV_BLOCK;
  }
  const float f = sr < 32000.0f ? 32000.0f : sr;
  s->er_sr = f;
  s->tank_sr = f;
  lx_reverb_layout(s, cap);
  /* ER (FUN_002ee458). */
  s->er_spread = 1.0f;
  s->er_type = 0;
  s->er_fade_k = 89.3760071f / f;
  s->er_fade_floor = -0.2f;
  s->er_mode = 1;
  lx_er_design(s);
  lx_er_apply(&s->er[0]);
  lx_er_apply(&s->er[1]);
  /* Tanks (FUN_002ec9b8). */
  s->dens_cur = s->dens_tgt = s->room_cur = s->room_tgt = 1.0f;
  s->rt = s->rt_lo = s->rt_hi = 0.5f;
  s->tank_fade_floor = -0.2f;
  s->tank_fade_k = 89.3760071f / f;
  lx_tank_coefs(s, 1.0f);
  lx_tank_lengths(s);
  s->g_mid = 0.35f;
  s->tap_g = 0.70625f;
  s->amb_g = 0.70625f;
  s->lp_a = 0.969067395f;
  s->lp_b = 0.0154663026f;
  s->hp_a = -0.726542532f;
  s->hp_b = 0.136728734f;
  /* Every parameter applied at once. */
  s->running = 0;
  for (int i = 0; i < LX_REV_PARAMS; ++i) lx_set(s, i, s->p[i]);
  s->running = 1;
  s->dry_cur = s->dry_tgt;
  s->wet_cur = s->wet_tgt;
  s->er_cur = s->er_tgt;
  s->tail_cur = s->tail_tgt;
  s->lc_cur = s->lc_tgt;
  s->lc_glide = 0.00999999978f;
  s->lc_count = 1;
  s->lc_period = (int32_t)(sr * 0.00100000005f + 0.5f);
  s->prepared = 1;
}

void lx_reverb_request(lx_reverb* s, const float p[LX_REV_PARAMS]) {
  if (memcmp(s->want, p, sizeof(s->want)) == 0) return;
  memcpy(s->want, p, sizeof(s->want));
  s->pending = 1;
}

/* ---- process (FUN_002e45c8), a sample at a time ---- */

/* The block's first sample: the changes asked for, then what the block
 * decides up front. */
static void lx_block_begin(lx_reverb* s) {
  if (s->pending) {
    for (int n = 0; n < LX_REV_PARAMS; ++n) {
      const int i = LX_REV_SET_ORDER[n];
      if (s->want[i] != s->p[i]) lx_set(s, i, s->want[i]);
    }
    s->pending = 0;
  }
  /* The gains stage reads the ER mode after the block's swap, if the fade
   * reaches zero within it. */
  s->er_mode_out = s->er_mode;
  if (s->er_fading && s->er_swap) {
    float f = s->er_fade;
    for (int i = 0; i < LX_REV_BLOCK; ++i) {
      f = f + (s->er_fade_floor - f) * s->er_fade_k;
      if (f < 0.0f) f = 0.0f;
    }
    if (f == 0.0f) s->er_mode_out = s->er[0].designed_on;
  }
  /* ER and tail gains. */
  {
    const float te = s->er_tgt;
    s->er_step = (te - s->er_cur) * s->ramp_k;
    if (fabsf(s->er_step) < 9.99999997e-07f) {
      s->er_cur = te;
      s->er_step = 0.0f;
    }
    const float tt = s->tail_tgt;
    s->tail_step = (tt - s->tail_cur) * s->ramp_k;
    if (fabsf(s->tail_step) < 9.99999997e-07f) {
      s->tail_cur = tt;
      s->tail_step = 0.0f;
    }
    if (s->er_mode_out == 0) s->er_cur = te;
  }
  /* Dry and wet. */
  {
    const float td = s->dry_tgt;
    s->dry_step = (td - s->dry_cur) * s->ramp_k;
    if (fabsf(s->dry_step) < 9.99999997e-07f) {
      s->dry_cur = td;
      s->dry_step = 0.0f;
    }
    const float tw = s->wet_tgt;
    s->wet_step = (tw - s->wet_cur) * s->ramp_k;
    if (fabsf(s->wet_step) < 9.99999997e-07f) {
      s->wet_cur = tw;
      s->wet_step = 0.0f;
    }
  }
}

/* The block's last sample done: the crossfades' turns and the decay
 * filters' denormal flush. */
static void lx_block_end(lx_reverb* s) {
  if (!s->er_fading) {
    if (s->er_done != s->er_req) {
      s->er_fade = 1.0f;
      s->er_fading = 1;
      s->er_swap = 1;
      s->er_xf_base = 0.0f;
      s->er_xf_dir = 1.0f;
    }
  } else if (s->er_fade == 0.0f) {
    if (!s->er_swap) {
      s->er_fading = 0;
    } else {
      s->er_done = s->er_req;
      lx_er_apply(&s->er[0]);
      lx_er_apply(&s->er[1]);
      s->er_mode = s->er[0].on;
      s->er_fade = 1.0f;
      s->er_xf_base = 1.0f;
      s->er_xf_dir = -1.0f;
      s->er_swap = 0;
    }
  }
  if (s->tank_fading) { /* LAB_002e5a90 */
    if (s->tank_fade == 0.0f) {
      if (!s->tank_swap) {
        s->tank_fading = 0;
      } else {
        s->dens_cur = s->dens_tgt;
        lx_tank_coefs(s, s->dens_cur);
        s->tank_done = s->tank_req;
        s->room_cur = s->room_tgt;
        lx_tank_lengths(s);
        s->tank_fade = 1.0f;
        s->tank_xf_base = 1.0f;
        s->tank_xf_dir = -0.99998999f;
        s->tank_swap = 0;
      }
    }
  } else if (s->tank_done != s->tank_req) { /* LAB_002e50c4 */
    s->tank_fade = 1.0f;
    s->tank_fading = 1;
    s->tank_swap = 1;
    s->tank_xf_base = 9.99999975e-06f;
    s->tank_xf_dir = 0.99998999f;
  }
  for (int i = 0; i < LX_REV_TANKS; ++i) {
    if (fabsf(s->lp_z[i][1]) < 1e-15f) s->lp_z[i][1] = 0.0f;
  }
  for (int i = 0; i < LX_REV_TANKS; ++i) {
    if (fabsf(s->hp_z[i][1]) < 1e-15f) s->hp_z[i][1] = 0.0f;
  }
}

/* The input low cut's coefficients, stepped every lc_period samples (the
 * firmware's filter type 6). */
static inline void lx_low_cut_step(lx_reverb* s) {
  const float k0416 = 0.0416000001f, klim = 0.795774698f, kpi = 3.14159274f;
  const float cur = s->lc_cur + (s->lc_tgt - s->lc_cur) * s->lc_glide;
  s->lc_cur = cur;
  float w = cur * kpi, t = 0.649999976f, r = 1.5f;
  if (cur < klim) t = w * w * k0416 * w;
  w = w - t;
  if (w > 0.75f) {
    t = w - 0.75f;
    if (1.0f < t) t = 1.0f;
    r = t * -1.25f + 1.5f;
    t = 1.95000005f - r * 0.800000012f;
    if (w > t) w = t;
  }
  s->lc_g = w;
  s->lc_r = r;
  s->lc_g3 = 1.0f < w ? 1.0f : w;
}

static inline float lx_low_cut(lx_reverb* s, float* z, float x) {
  const float g = s->lc_g, r = s->lc_r;
  const float v = ((z[0] - z[1]) + x) - z[2] * r;
  const float bb = z[2] + v * g;
  const float h2 = z[1] + bb * g;
  const float o = z[3] + (v - z[3]) * (1.89999998f - s->lc_g3);
  z[0] = x + 9.99999994e-09f;
  z[1] = h2;
  z[2] = bb;
  z[3] = o;
  return o;
}

void lx_reverb_tick(lx_reverb* s, float* r0, float* r1, float* l, float* r) {
  const int i = s->pos;
  if (i == 0) lx_block_begin(s);
  const float inl = *l, inr = *r;
  /* Input: low cut and width. */
  if (--s->lc_count == 0) {
    s->lc_count = s->lc_period;
    lx_low_cut_step(s);
  }
  float a, b;
  {
    const float l5 = lx_low_cut(s, s->lc_z[0], inl) * 0.5f;
    const float r5 = lx_low_cut(s, s->lc_z[1], inr) * 0.5f;
    a = r5 * s->in_w[2] + l5 * s->in_w[0];
    b = r5 * s->in_w[3] + l5 * s->in_w[1];
  }
  /* Early reflections or the plain pre-delay, crossfading on a change. */
  {
    float* bl = lx_line_base(&s->er[0].line, r0, r1);
    float* br = lx_line_base(&s->er[1].line, r0, r1);
    if (!s->er_fading) {
      if (s->er_mode == 0) {
        a = lx_er_delay(s, &s->er[0], bl, a);
        b = lx_er_delay(s, &s->er[1], br, b);
      } else {
        a = lx_er_tick(s, &s->er[0], bl, a);
        b = lx_er_tick(s, &s->er[1], br, b);
        s->er_c[i] = s->er[0].out;
        s->er_d[i] = s->er[1].out;
      }
    } else {
      float f = s->er_fade + (s->er_fade_floor - s->er_fade) * s->er_fade_k;
      if (f < 0.0f) f = 0.0f;
      s->er_fade = f;
      s->er_xf = s->er_xf_base + f * s->er_xf_dir;
      if (s->er_mode == 0) {
        a = s->er_xf * lx_er_delay(s, &s->er[0], bl, a);
        b = s->er_xf * lx_er_delay(s, &s->er[1], br, b);
      } else {
        a = s->er_xf * lx_er_tick(s, &s->er[0], bl, a);
        b = s->er_xf * lx_er_tick(s, &s->er[1], br, b);
        s->er_c[i] = s->er[0].out * s->er_xf;
        s->er_d[i] = s->er[1].out * s->er_xf;
      }
    }
  }
  /* Tail: four tanks, LP/HP decay shaping, the feedback matrix. */
  {
    const int fade = s->tank_fading;
    const float y0 = s->y[0], y1 = s->y[1], y2 = s->y[2], y3 = s->y[3];
    const float al = s->lp_a, bl = s->lp_b, ah = s->hp_a, bh = s->hp_b;
    const float gm = s->g_mid, gl = s->g_lo, gh = s->g_hi;
    float g = 0.0f;
    if (fade) {
      float f = s->tank_fade + (s->tank_fade_floor - s->tank_fade) * s->tank_fade_k;
      if (f < 0.0f) f = 0.0f;
      s->tank_fade = f;
      s->tank_xf = s->tank_xf_base + f * s->tank_xf_dir;
      g = s->tank_xf;
    }
    const float m0 = y0 - y1, m1 = y2 - y3, s23 = y2 + y3, m3 = y0 + y1,
                m2 = -s23;
    const float lp0 = al * s->lp_z[0][1] + (m0 + s->lp_z[0][0]) * bl;
    const float lp1 = al * s->lp_z[1][1] + (m1 + s->lp_z[1][0]) * bl;
    const float hp0 = ah * s->hp_z[0][1] + (m0 - s->hp_z[0][0]) * bh;
    s->lp_z[0][0] = m0;
    s->lp_z[0][1] = lp0;
    s->lp_z[1][0] = m1;
    s->lp_z[1][1] = lp1;
    const float hp1 = ah * s->hp_z[1][1] + (m1 - s->hp_z[1][0]) * bh;
    s->hp_z[0][0] = m0;
    s->hp_z[0][1] = hp0;
    s->hp_z[1][0] = m1;
    s->hp_z[1][1] = hp1;
    const float lp2 = al * s->lp_z[2][1] + (s->lp_z[2][0] - s23) * bl;
    const float lp3 = al * s->lp_z[3][1] + (m3 + s->lp_z[3][0]) * bl;
    const float hp2 = ah * s->hp_z[2][1] + (m2 - s->hp_z[2][0]) * bh;
    s->lp_z[2][0] = m2;
    s->lp_z[2][1] = lp2;
    s->lp_z[3][0] = m3;
    s->lp_z[3][1] = lp3;
    const float hp3 = ah * s->hp_z[3][1] + (m3 - s->hp_z[3][0]) * bh;
    s->hp_z[2][0] = m2;
    s->hp_z[2][1] = hp2;
    s->hp_z[3][0] = m3;
    s->hp_z[3][1] = hp3;
    float t0 = gh * hp0;
    t0 = t0 + gl * lp0;
    t0 = t0 + m0 * gm;
    float t1 = gh * hp1;
    t1 = t1 + gl * lp1;
    t1 = t1 + m1 * gm;
    float t2 = gh * hp2;
    t2 = t2 + gl * lp2;
    t2 = t2 - s23 * gm;
    float t3 = gh * hp3;
    t3 = t3 + gl * lp3;
    t3 = t3 + m3 * gm;
    const float n0 = lx_tank_tick(s, &s->tank[0], r0, r1, a + t0, g, fade);
    const float n1 = lx_tank_tick(s, &s->tank[1], r0, r1, b + t1, g, fade);
    const float n2 = lx_tank_tick(s, &s->tank[2], r0, r1, a + t2, g, fade);
    const float n3 = lx_tank_tick(s, &s->tank[3], r0, r1, b + t3, g, fade);
    float oa = (y0 + y2) * s->amb_g;
    oa = oa + (s->tank[0].tap + s->tank[2].tap) * s->tap_g;
    float ob = (y1 + y3) * s->amb_g;
    ob = ob + (s->tank[1].tap + s->tank[3].tap) * s->tap_g;
    s->y[0] = n0;
    s->y[1] = n1;
    s->y[2] = n2;
    s->y[3] = n3;
    a = oa;
    b = ob;
  }
  /* ER and tail gains. */
  if (s->er_mode_out == 0) {
    const float gg = s->tail_step + s->tail_cur;
    s->tail_cur = gg;
    a = a * gg;
    b = b * gg;
  } else {
    const float ge = s->er_cur + s->er_step;
    s->er_cur = ge;
    const float gg = s->tail_step + s->tail_cur;
    s->tail_cur = gg;
    a = gg * a + ge * s->er_c[i];
    b = b * gg + s->er_d[i] * ge;
  }
  /* Output: high cut, width, dry and wet. */
  {
    float yl = s->hc_a * s->hc_z[0][1];
    yl = yl + (a + s->hc_z[0][0]) * s->hc_b;
    float yr = s->hc_a * s->hc_z[1][1];
    yr = yr + (b + s->hc_z[1][0]) * s->hc_b;
    s->hc_z[0][0] = a;
    s->hc_z[0][1] = yl;
    s->hc_z[1][0] = b;
    s->hc_z[1][1] = yr;
    float wl = yr * s->out_w[2];
    wl = wl + yl * s->out_w[0];
    float wr = yr * s->out_w[3];
    wr = wr + wl * s->out_w[1];
    const float gd = s->dry_cur, gw = s->wet_cur;
    *l = inl * gd + wl * gw;
    *r = inr * gd + wr * gw;
    s->wet_cur = s->wet_step + gw;
    s->dry_cur = s->dry_step + gd;
  }
  if (s->run != UINT32_MAX) s->run++;
  if (++s->pos == LX_REV_BLOCK) {
    s->pos = 0;
    lx_block_end(s);
  }
}
