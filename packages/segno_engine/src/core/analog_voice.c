/*
 * analog_voice.c — the Analog device (analog_voice.h).
 *
 * Written from "Analog: behavior" in docs/brainstorm/2026-11-24-ableton-
 * devices-brainstorm-doc.md, which records how Live 12.2.7's Analog
 * behaves, part by part, with the constants and the order of operations
 * that make the result match Live's sample for sample. Every product of
 * this file is rounded to float where the engine rounds it: fmaf() marks a
 * fused multiply-add, everything else is a plain float operation, and the
 * file is compiled without contraction (-ffp-contract=off, and the pragma
 * below) so the compiler adds no fused operations of its own.
 */
#include "analog_voice.h"

#include <math.h>
#include <stddef.h>
#include <string.h>

#include "le_math.h"
#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#else
#pragma STDC FP_CONTRACT OFF
#endif

/* ---- numbers ---- */

#define C127 0x1.020408p-7f   /* 1/127 */
#define TWELFTH 0x1.555556p-4f /* 1/12 */
#define TINY 0x1.e39202p-74f  /* 1e-22, the mixers' offset */

/* The engine's 2^x: the fraction's e^(f ln 2) by a cubic, ln 2 applied in
 * double. Every pitch, cutoff and level exponent goes through it. */
static float av_exp2(float x) {
  float ip;
  float f = modff(x, &ip);
  if (f < 0.0f) {
    ip = ip - 1.0f;
    f = f + 1.0f;
  }
  const float y = (float)((double)f * 0.6931471805599453);
  return ldexpf(fmaf(y * y, fmaf(y, 0x1.99bb28p-3f, 0.5f), y + 1.0f), (int)ip);
}

/* The engine's sine of a phase in [0, 1): a quintic. */
static float av_sin(float x) {
  const float a = x * 0x1.860868p+2f;
  const float x2 = x * x;
  float t = x2 * 0x1.e78a82p+6f;
  t = fmaf(fmaf(x2, -0x1.860868p+5f, -0x1.55475cp+6f), x, t);
  return fmaf(t, x2, fmaf(a, x, a));
}

/* ---- ramps ---- */

static void ramp_init(le_analog_ramp* r, float v, int32_t len) {
  r->cur = r->tgt = v;
  r->step = 0.0f;
  r->cnt = 0;
  r->len = len;
}

static void ramp_to(le_analog_ramp* r, float v) {
  if (r->cur == v) {
    r->cnt = 0;
    r->tgt = v;
    return;
  }
  r->tgt = v;
  r->step = (v - r->cur) / (float)r->len;
  r->cnt = r->len;
  if (r->len == 0) r->cur = v;
}

static void ramp_tick(le_analog_ramp* r) {
  if (r->cnt == 0) return;
  r->cnt -= 1;
  r->cur = r->cnt == 0 ? r->tgt : r->cur + r->step;
}

static void ramp_snap(le_analog_ramp* r) {
  r->cur = r->tgt;
  r->cnt = 0;
}

/* ---- the knob curves (a knob's 0..127 position m to its value) ---- */

typedef struct av_curve {
  float lo, range, r, lnr;
} av_curve;

static av_curve curve(float lo, float hi) {
  av_curve c;
  c.lo = lo;
  c.range = hi - lo;
  c.r = hi / lo;
  c.lnr = le_logf(c.r);
  return c;
}

/* lo (hi/lo)^(m/127), as the engine evaluates it */
static float c_exp(av_curve c, float m) {
  const float t = (le_expf((m * C127) * c.lnr) - 1.0f) / (c.r - 1.0f);
  return fmaf(c.range, t, c.lo);
}

/* the same, exactly 0 at m = 0 */
static float c_expz(av_curve c, float m) {
  const float t = (le_expf((m * C127) * c.lnr) - 1.0f) / (c.r - 1.0f);
  return t == 0.0f ? 0.0f : fmaf(c.range, t, c.lo);
}

/* the same at a whole step m, as the engine's integer set computes it */
static float c_exp_step(av_curve c, int32_t m) {
  const float t = (le_expf((float)m * (C127 * c.lnr)) - 1.0f) / (c.r - 1.0f);
  return fmaf(c.range, t, c.lo);
}

static float c_lin(float lo, float hi, float m) {
  const float u = m >= 0x1.ffffccp+5f && m < 0x1.00001ap+6f ? 0.5f : m * C127;
  return fmaf(hi - lo, u, lo);
}

static float c_sq(float lo, float hi, float m) {
  const float t = m * C127;
  return fmaf(hi - lo, (int32_t)m == 64 ? 0.25f : t * t, lo);
}

static float c_quad(float lo, float hi, float m) {
  const float t = m * C127;
  const float t2 = t * t;
  return fmaf(hi - lo, (int32_t)m == 64 ? 0.0625f : t2 * t2, lo);
}

/* A stored knob value v (0..1) as the engine's position m: 0.5 is 64. */
static float knob_m(float v) {
  v = fmaxf(fminf(v, 1.0f), 0.0f);
  return v <= 0.5f ? v * 128.0f : fmaf(v, 126.0f, 1.0f);
}

/* ---- the saved state ---- */

/* x written with six significant digits and read back, as the engine's
 * saved state keeps a value: the decimal nearest x (an exact tie to the
 * even digit), read back to the double nearest it, then to float. */
static float av_text(float x) {
  static const double kTen[23] = {1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
                                  1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22};
  if (!(x == x) || x == 0.0f || isinf(x)) return x;
  const double a = fabs((double)x);
  int32_t e = 0; /* 10^e <= a < 10^(e+1) */
  if (a >= 1.0) {
    while (e < 22 && kTen[e + 1] <= a) e++;
  } else {
    e = -1;
    while (e > -22 && a * kTen[-e] < 1.0) e--;
  }
  const int32_t p = 5 - e; /* the digits: a 10^p rounded to a whole number */
  if (p > 22 || p < -22) return x;
  /* q: a scaled, err: what rounding q lost (true value q + err) */
  double q, err;
  if (p >= 0) {
    q = a * kTen[p];
    err = fma(a, kTen[p], -q);
  } else {
    q = a / kTen[-p];
    err = -fma(q, kTen[-p], -a);
  }
  double r = floor(q);
  const double frac = q - r;
  if (frac > 0.5 || (frac == 0.5 && (err > 0.0 || (err == 0.0 && fmod(r, 2.0) != 0.0)))) r += 1.0;
  const double v = p >= 0 ? r / kTen[p] : r * kTen[-p];
  return (float)(x < 0.0f ? -v : v);
}

/* The knob curves whose values the saved state restores. */
enum { KV_EXP, KV_EXPZ, KV_LIN, KV_SQ };

/* The whole position a knob's value x gives when it is set as a value
 * (the engine truncates its own inverse of the curve). */
static float kv_pos(int32_t kind, av_curve c, float lo, float hi, float x) {
  switch (kind) {
    case KV_EXP:
    case KV_EXPZ: {
      const float t = x == 0.0f && kind == KV_EXPZ ? 0.0f : (x - lo) / c.range;
      return truncf((le_logf(fmaf(c.r, t, -t) + 1.0f) * 127.0f) / c.lnr + 0x1.99999ap-2f);
    }
    case KV_LIN: {
      const float u = (x - lo) / (hi - lo);
      return u > 0x1.fffd6p-2f && u < 0x1.00015p-1f ? 64.0f : truncf(fmaf(u, 127.0f, 0x1.99999ap-2f));
    }
    default: {
      const float q = (x - lo) / (hi - lo);
      return q > 0x1.fffac2p-3f && q < 0x1.0002ap-2f ? 64.0f : truncf(fmaf(sqrtf(q), 127.0f, 0x1.99999ap-2f));
    }
  }
}

/* A knob's value at position m; after a load when `reload`, with P its
 * value in the engine's patch. A knob keeps its value while a position
 * equal to its own arrives: the patch's value survives a load's first
 * pass when m is the position P gives. The engine then saves every value
 * as text when it rebuilds itself for the output's sample rate, reads the
 * text back (the position too, from the text), and takes the load's
 * positions again, so a whole position keeps the text's value. */
static float kv(int32_t reload, int32_t kind, float lo, float hi, float m, float P) {
  const av_curve c = kind <= KV_EXPZ ? curve(lo, hi) : (av_curve){lo, hi - lo, 0.0f, 0.0f};
  float x;
  switch (kind) {
    case KV_EXP: x = c_exp(c, m); break;
    case KV_EXPZ: x = c_expz(c, m); break;
    case KV_LIN: x = c_lin(lo, hi, m); break;
    default: x = c_sq(lo, hi, m); break;
  }
  if (!reload) return x;
  const float s = av_text(kv_pos(kind, c, lo, hi, P) == m ? P : x);
  return kv_pos(kind, c, lo, hi, s) == m ? s : x;
}

/* ---- parameters ---- */

typedef struct av_param_def {
  float def, lo, hi;
  int step;
} av_param_def;

static av_param_def env_field(int32_t f) {
  switch (f) {
    case LE_ANALOG_ENV_EXP: return (av_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_ANALOG_ENV_LOOP: return (av_param_def){0.0f, 0.0f, 3.0f, 1};
    case LE_ANALOG_ENV_FREE_RUN:
    case LE_ANALOG_ENV_LEGATO:
      return (av_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_ANALOG_ENV_SUSTAIN: return (av_param_def){0.7f, 0.0f, 1.0f, 0};
    case LE_ANALOG_ENV_SUSTAIN_TIME: return (av_param_def){1.0f, 0.0f, 1.0f, 0};
    case LE_ANALOG_ENV_ATTACK_VEL:
    case LE_ANALOG_ENV_VEL:
      return (av_param_def){0.0f, 0.0f, 1.0f, 0};
    default: return (av_param_def){0.3f, 0.0f, 1.0f, 0}; /* the times */
  }
}

static av_param_def chain_field(int32_t c, int32_t f) {
  if (f >= LE_ANALOG_FILTER_ENV && f < LE_ANALOG_AMP_ENV) return env_field(f - LE_ANALOG_FILTER_ENV);
  if (f >= LE_ANALOG_AMP_ENV && f < LE_ANALOG_CHAIN_LINK) return env_field(f - LE_ANALOG_AMP_ENV);
  switch (f) {
    case LE_ANALOG_OSC_ON:
    case LE_ANALOG_FILTER_ON:
    case LE_ANALOG_AMP_ON:
      return (av_param_def){c == 0 ? 1.0f : 0.0f, 0.0f, 1.0f, 1};
    case LE_ANALOG_OSC_SHAPE: return (av_param_def){1.0f, 0.0f, 3.0f, 1};
    case LE_ANALOG_OSC_OCT: return (av_param_def){0.0f, -3.0f, 3.0f, 1};
    case LE_ANALOG_OSC_SEMI: return (av_param_def){0.0f, -12.0f, 12.0f, 1};
    case LE_ANALOG_OSC_MODE:
    case LE_ANALOG_LFO_ON:
    case LE_ANALOG_LFO_SYNC_ON:
      return (av_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_ANALOG_LFO_GATE_RESET: return (av_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_ANALOG_FILTER_TYPE: return (av_param_def){0.0f, 0.0f, 9.0f, 1};
    case LE_ANALOG_FILTER_DRIVE: return (av_param_def){0.0f, 0.0f, 6.0f, 1};
    case LE_ANALOG_LFO_WAVE: return (av_param_def){0.0f, 0.0f, 4.0f, 1};
    case LE_ANALOG_LFO_SYNC: return (av_param_def){0.0f, 0.0f, 23.0f, 1};
    case LE_ANALOG_OSC_ENV_AMOUNT:
    case LE_ANALOG_OSC_LFO_PITCH:
    case LE_ANALOG_OSC_LFO_PW:
    case LE_ANALOG_FILTER_KEY_CUTOFF:
    case LE_ANALOG_FILTER_KEY_Q:
    case LE_ANALOG_FILTER_LFO_CUTOFF:
    case LE_ANALOG_FILTER_ENV_CUTOFF:
    case LE_ANALOG_FILTER_LFO_Q:
    case LE_ANALOG_FILTER_ENV_Q:
    case LE_ANALOG_AMP_KEY_VOL:
    case LE_ANALOG_AMP_KEY_PAN:
    case LE_ANALOG_AMP_LFO_VOL:
    case LE_ANALOG_AMP_LFO_PAN:
    case LE_ANALOG_AMP_ENV_PAN:
      return (av_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_ANALOG_OSC_PW:
    case LE_ANALOG_LFO_PW:
      return (av_param_def){1.0f, 0.0f, 1.0f, 0};
    case LE_ANALOG_OSC_SUB:
    case LE_ANALOG_LFO_PHASE:
    case LE_ANALOG_LFO_DELAY:
    case LE_ANALOG_LFO_FADE:
    case LE_ANALOG_CHAIN_LINK:
      return (av_param_def){0.0f, 0.0f, 1.0f, 0};
    /* oscillator 1 into filter 1, oscillator 2 into filter 2 (1 is
     * filter 1) */
    case LE_ANALOG_OSC_BALANCE: return (av_param_def){c == 0 ? 1.0f : 0.0f, 0.0f, 1.0f, 0};
    case LE_ANALOG_FILTER_CUTOFF: return (av_param_def){0.75f, 0.0f, 1.0f, 0};
    case LE_ANALOG_FILTER_Q: return (av_param_def){0.3f, 0.0f, 1.0f, 0};
    default: return (av_param_def){0.5f, 0.0f, 1.0f, 0}; /* the centred knobs */
  }
}

static av_param_def param_def(int32_t p) {
  if (p >= LE_ANALOG_CHAINS) {
    const int32_t i = p - LE_ANALOG_CHAINS;
    return chain_field(i / LE_ANALOG_CHAIN_FIELDS, i % LE_ANALOG_CHAIN_FIELDS);
  }
  switch (p) {
    case LE_ANALOG_POLYPHONY: return (av_param_def){5.0f, 0.0f, 9.0f, 1};
    case LE_ANALOG_BEND_RANGE: return (av_param_def){1.0f / 6.0f, 0.0f, 1.0f, 0};
    case LE_ANALOG_VOLUME: return (av_param_def){0.7048f, 0.0f, 1.0f, 0};
    case LE_ANALOG_NOTE_BEND_RANGE: return (av_param_def){48.0f, 0.0f, 48.0f, 1};
    case LE_ANALOG_PRESSURE_TARGET1:
    case LE_ANALOG_PRESSURE_TARGET2:
    case LE_ANALOG_SLIDE_TARGET1:
    case LE_ANALOG_SLIDE_TARGET2:
      return (av_param_def){0.0f, 0.0f, 46.0f, 1};
    case LE_ANALOG_PRESSURE_AMOUNT1:
    case LE_ANALOG_PRESSURE_AMOUNT2:
    case LE_ANALOG_SLIDE_AMOUNT1:
    case LE_ANALOG_SLIDE_AMOUNT2:
      return (av_param_def){0.0f, -1.0f, 1.0f, 0};
    case LE_ANALOG_OCTAVE: return (av_param_def){0.0f, -3.0f, 3.0f, 1};
    case LE_ANALOG_TRANSPOSE: return (av_param_def){0.0f, -12.0f, 12.0f, 1};
    case LE_ANALOG_UNISON_ON:
    case LE_ANALOG_UNISON:
    case LE_ANALOG_VIBRATO_ON:
    case LE_ANALOG_GLIDE_ON:
    case LE_ANALOG_GLIDE_MODE:
    case LE_ANALOG_GLIDE_LEGATO:
    case LE_ANALOG_NOISE_ON:
      return (av_param_def){0.0f, 0.0f, 1.0f, 1};
    case LE_ANALOG_PRIORITY: return (av_param_def){2.0f, 0.0f, 2.0f, 1};
    case LE_ANALOG_FINE_TUNE:
    case LE_ANALOG_STRETCH:
    case LE_ANALOG_NOISE_BALANCE:
      return (av_param_def){0.5f, 0.0f, 1.0f, 0};
    case LE_ANALOG_NOISE_COLOR: return (av_param_def){1.0f, 0.0f, 1.0f, 0};
    default: return (av_param_def){0.0f, 0.0f, 1.0f, 0};
  }
}

float le_analog_default(int32_t param) {
  if (param < 0 || param >= LE_ANALOG_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_analog_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_ANALOG_PARAMS) return 0.0f;
  const av_param_def p = param_def(param);
  if (value != value) return p.def;
  if (value < p.lo) value = p.lo;
  if (value > p.hi) value = p.hi;
  return p.step ? floorf(value + 0.5f) : value;
}

static float le_analog_clampf(float x, float lo, float hi) { return x > hi ? hi : x < lo ? lo : x; }

/* ---- a random source (Analog's draws come from the C library;
 * Segno keeps one per device, so a render repeats itself) ---- */

static int32_t av_rand(uint32_t* s) {
  /* Park and Miller's minimal standard generator, 0 .. 2^31 - 2 */
  uint64_t x = (uint64_t)(*s == 0u ? 123459876u : *s) * 16807u % 2147483647u;
  *s = (uint32_t)x;
  return (int32_t)x;
}

/* ---- the oscillator ---- */

#define OSC_TICK 40 /* its pitch counter's reload: ticks 41 samples apart */
#define SAW_LEAK 0x1.ffbe76p-1f /* 0.9995 */
#define LEAK 0x1.ffff58p-1f     /* 0.999995: the rectangles and the sync saw */

static void blit_init(float* tab) {
  for (int32_t i = 0; i < LE_ANALOG_BLIT; ++i) {
    const float x = fmaf((float)i, 0.03125f, -13.0f);
    if (x == 0.0f) {
      tab[i] = 1.0f;
      continue;
    }
    const double xd = (double)x, a = xd * 3.141592653589793;
    const double w = fma(le_cos(xd * 0.23271056693257725), 0.5, 0.5);
    tab[i] = (float)((w * le_sin(a)) / a);
  }
}

static float osc_l(float sr) { return (float)((double)le_logf(sr) * 1.4426950408889634); }

/* The oscillator's own period: C4 at its octave, semitone and detune. */
static float osc_p0(const le_analog_osc* o, float sr) {
  const float x = fmaf((float)o->semi, -TWELFTH, (osc_l(sr) + -0x1.0100e6p+3f) - o->det) - (float)o->oct;
  return av_exp2(x);
}

static void ring_link(le_analog_osc* o) { o->cur = 0; }

static void ring_saw(le_analog_osc* o) {
  for (int32_t k = 0; k < LE_ANALOG_RING; ++k) {
    le_analog_imp* e = &o->ring[k];
    e->a = 1.0f;
    e->b = (k & 1) ? -1.0f : 1.0f;
    e->elapsed = -100.0f;
    e->frac = -0.0f;
    e->idx = -3200;
    e->active = 0;
    e->type = 0;
  }
  ring_link(o);
}

static void ring_rect(le_analog_osc* o) {
  for (int32_t k = 0; k < LE_ANALOG_RING; ++k) {
    le_analog_imp* e = &o->ring[k];
    e->a = (k & 1) ? -1.0f : 1.0f;
    e->b = (k & 1) ? 0.0f : ((k & 2) ? -1.0f : 1.0f);
    e->elapsed = 0.0f;
    e->frac = 0.0f;
    e->idx = 0;
    e->active = 0;
    e->type = k & 1;
  }
  ring_link(o);
}

/* The sub's alternating heights (a square an octave down). */
static void osc_sub(le_analog_osc* o, float s) {
  if (s == o->last_sub) return;
  o->last_sub = s;
  for (int32_t k = 0; k < LE_ANALOG_RING; ++k) {
    le_analog_imp* e = &o->ring[k];
    e->amp = s > 0x1.47ae14p-7f ? fmaf(e->b, s, e->a) : e->a;
  }
}

/* A Waveform or Sync change: where the waveform starts. */
static void osc_select(le_analog_osc* o) {
  o->last_sub = -1.0f;
  if (o->wave == 0) {
    o->phase = 0.0f;
    if (o->sync) o->phase2 = 0.0f;
    o->integ = 0.0f;
  } else if (o->wave == 1) {
    if (o->sync) {
      ring_rect(o);
      o->m_time = 0.0f;
    } else {
      ring_saw(o);
    }
    o->slope = -1.0f / o->per.cur;
    o->p = 0.5f;
    if (!o->sync) osc_sub(o, o->sub);
    o->integ = 0.0f;
  } else if (o->wave == 2) {
    ring_rect(o);
    if (o->sync) o->m_time = 0.0f;
    else osc_sub(o, o->sub);
    o->integ = fmaf(o->sub, 0.5f, o->pw.tgt);
  }
}

static void osc_init(le_analog_osc* o, float sr) {
  memset(o, 0, sizeof(*o));
  o->on = 1;
  o->wave = 2;
  const float p0 = av_exp2(osc_l(sr) + -0x1.0100e6p+3f);
  ramp_init(&o->p0, p0, 100);
  ramp_init(&o->per, p0, 40);
  ramp_init(&o->pw, 0.2f, 100);
  ramp_init(&o->width, p0 * 0x1.99999ap-3f, 40);
  ramp_init(&o->pm, sr * 0x1.f50060p-9f, 40);
  ramp_init(&o->rr, 1.0f, 100);
  ring_rect(o);
  o->tick = OSC_TICK;
  o->sub = 0.01f;
  o->ratio_m = 0.0f;
  o->env_depth = 0.01f;
  o->env_time = 0.3f;
  o->k2 = 1.0f; /* hidden, from the engine's patch */
  o->kpw = 1.0f;
  o->sign_lfo = o->sign_pw = o->sign_env = 1.0f;
  osc_sub(o, o->sub);
}

static void osc_reset(le_analog_osc* o, float sr) {
  const float p0 = osc_p0(o, sr);
  o->per.cur = o->per.tgt = p0;
  o->per.cnt = 0;
  o->p0.cur = o->p0.tgt = p0;
  o->p0.cnt = 0;
  ramp_snap(&o->width);
  ramp_snap(&o->pw);
  ramp_snap(&o->pm);
  ramp_snap(&o->rr);
  o->env = 0.0f;
  o->env_n = 0;
}

/* An impulse placed t samples after its due time. */
static void place(le_analog_osc* o, float t) {
  o->cur = (o->cur + 1) & (LE_ANALOG_RING - 1);
  le_analog_imp* e = &o->ring[o->cur];
  e->elapsed = t;
  double ip;
  const double fr = modf((double)(t * 32.0f), &ip);
  e->frac = (float)fr;
  e->idx = (int32_t)ip;
  if (e->frac < 0.0f) {
    e->idx -= 1;
    e->frac = e->frac + 1.0f;
  }
  e->active = 1;
}

static float limit99(float t) { return t >= 1.0f ? 0x1.fae148p-1f : t; }

static float imp_value(const float* tab, le_analog_imp* e, float amp) {
  float v = 0.0f;
  if (e->idx >= 832) e->active = 0;
  else if (e->idx >= 0) v = fmaf(tab[e->idx + 1] - tab[e->idx], e->frac, tab[e->idx]) * amp;
  e->idx += 32;
  e->elapsed = e->elapsed + 1.0f;
  return v;
}

/* The ring's sum this sample, newest first, then back while active. */
static float ring_sum(le_analog_osc* o, const float* tab, int use_a, float acc0, int with) {
  le_analog_imp* c = &o->ring[o->cur];
  float v = 0.0f;
  if (c->active) {
    v = imp_value(tab, c, use_a ? c->a : c->amp);
  } else {
    c->idx += 32;
    c->elapsed = c->elapsed + 1.0f;
  }
  float acc = with ? v + acc0 : v;
  for (int32_t k = 1; k < LE_ANALOG_RING; ++k) {
    le_analog_imp* q = &o->ring[(o->cur - k) & (LE_ANALOG_RING - 1)];
    if (!q->active) break;
    acc = imp_value(tab, q, use_a ? q->a : q->amp) + acc;
  }
  return acc;
}

/* The matrix inputs an oscillator reads once a block. */
typedef struct av_osc_mod {
  float pitch, pw, env, sub, sync;
} av_osc_mod;

/* One block of an oscillator: trig, pitch (octaves from C4), lfo and pwm
 * per sample. */
static void osc_run(le_analog_osc* o, const float* tab, float sr, int32_t n, float trig, const float* pitch,
                    const float* lfo, const float* pwm, av_osc_mod mm, uint32_t* rng, float* out) {
  if (o->wave == 3) {
    /* the noise wave: no pitch, no state */
    for (int32_t j = 0; j < n; ++j) out[j] = o->on ? fmaf((float)av_rand(rng), -0x1.ccccccp-31f, 0x1.ccccccp-1f) : 0.0f;
    return;
  }
  const int sync = o->sync && o->wave != 0;
  /* the sync ratio, knob plus its modulation, ramped over 100 ticks */
  {
    const float v = le_analog_clampf(fmaf(mm.sync, 127.0f, o->ratio_m), 0.0f, 127.0f);
    const float vr = c_exp(curve(1.0f, 20.0f), v);
    if (o->rr.tgt != vr) ramp_to(&o->rr, vr);
  }
  float s = o->sub;
  if (!o->sync) {
    s = fmaxf(s + mm.sub, 0.0f);
    osc_sub(o, s);
  }
  if (!o->on) {
    for (int32_t j = 0; j < n; ++j) out[j] = 0.0f;
    return;
  }
  const float x7 = mm.env;
  float A = le_analog_clampf((x7 < 0.0f ? -(x7 * x7) : x7 * x7) * 6.0f, -6.0f, 6.0f);
  if (o->depth_on) A = fmaf(o->sign_env, o->env_depth, A);
  const int sine_sub = o->wave == 0 && !o->sync && s > 0x1.47ae14p-7f;
  const float mm6 = mm.pw * 0x1.daa0b4p-2f;
  for (int32_t j = 0; j < n; ++j) {
    const float p = le_analog_clampf(pitch[j] + mm.pitch, -8.0f, 8.0f);
    if (trig > 0.1f) {
      if (!o->latch) {
        o->latch = 1;
        const int32_t N = (int32_t)((o->env_time * 0x1.99999ap-6f) * sr);
        o->env_n = N;
        o->env = 1.0f;
        if (N == 0) o->env = 0.0f;
        else o->env_inc = -1.0f / (float)N;
      }
    } else {
      o->latch = 0;
    }
    ramp_tick(&o->per);
    if (o->wave == 2) ramp_tick(&o->width);
    if (sync) ramp_tick(&o->pm);
    const int32_t old = o->tick;
    o->tick = old - 1;
    if (old <= 0) {
      o->tick = OSC_TICK;
      ramp_tick(&o->p0);
      if (o->wave == 2) ramp_tick(&o->pw);
      if (sync) ramp_tick(&o->rr);
      if (o->env_n != 0) {
        o->env = o->env + o->env_inc;
        o->env_n -= 1;
      }
      if (!sync) {
        float X;
        if (sine_sub) {
          X = fmaf(o->k1, p, o->env * A);
          X = fmaf(o->k2 * lfo[j], o->sign_lfo, X);
        } else {
          X = o->k1 * p;
          X = fmaf(o->k2 * lfo[j], o->sign_lfo, X);
          X = fmaf(o->env, A, X);
        }
        float pt = o->p0.cur / av_exp2(X);
        if (o->wave != 0) pt = fmaxf(pt, 4.0f);
        ramp_to(&o->per, pt);
        if (o->wave == 2) {
          float w = o->pw.cur + mm6;
          while (!(w >= 0x1.2afa64p-5f && w <= 0.5f)) {
            const float w1 = w > 0.5f ? 1.0f - w : w;
            w = w1 < 0x1.2afa64p-5f ? 0x1.2afa64p-4f - w1 : w1;
          }
          const float g = (o->kpw * 0x1.99999ap-1f) * (o->sign_pw * pwm[j]);
          const float wb = pt * w;
          float wt = fmaf(g, wb, wb);
          if (wt > pt - 2.0f) wt = pt - 2.0f;
          else if (wt < 2.0f) wt = 2.0f;
          ramp_to(&o->width, wt);
        }
      } else {
        const float pm_raw = o->p0.cur / av_exp2(o->k1 * p);
        const float Y = fmaf(o->sign_lfo * o->k2, lfo[j], o->env * A);
        const float ps_raw = pm_raw / (av_exp2(Y) * o->rr.cur);
        float wt = 0.0f;
        const float ps = fminf(fmaxf(ps_raw, 4.0f), fmaxf(pm_raw, 5.0f));
        if (o->wave == 2) {
          float w = o->pw.cur + mm6;
          while (!(w >= 0x1.2afa64p-5f && w <= 0.5f)) {
            const float w1 = w > 0.5f ? 1.0f - w : w;
            w = w1 < 0x1.2afa64p-5f ? 0x1.2afa64p-4f - w1 : w1;
          }
          const float g = (o->kpw * 0x1.99999ap-1f) * (o->sign_pw * pwm[j]);
          const float wb = ps_raw * w;
          wt = fmaf(g, wb, wb);
          if (wt > ps - 2.0f) wt = ps - 2.0f;
          else if (wt < 2.0f) wt = 2.0f;
        }
        ramp_to(&o->per, ps);
        if (o->wave == 2) ramp_to(&o->width, wt);
        ramp_to(&o->pm, fmaxf(pm_raw, 5.0f));
      }
    }
    float y;
    if (o->wave == 0) {
      if (sine_sub) {
        const float i1 = 1.0f / o->per.cur, i2 = 0.5f / o->per.cur;
        o->phase = o->phase + i1;
        o->phase = o->phase - floorf(o->phase);
        o->phase2 = o->phase2 + i2;
        o->phase2 = o->phase2 - floorf(o->phase2);
        y = fmaf(av_sin(o->phase2), s, av_sin(o->phase)) * 0x1.666666p-1f;
      } else {
        o->phase = o->phase + 1.0f / o->per.cur;
        o->phase = o->phase - floorf(o->phase);
        y = av_sin(o->phase) * 0x1.666666p-1f;
      }
    } else if (o->wave == 1 && !sync) {
      const float t = o->p / o->slope + 13.0f;
      if (t >= 1.0f) {
        place(o, 0x1.fae148p-1f);
        o->p = o->p + 1.0f;
      } else if (t >= 0.0f) {
        place(o, t);
        o->p = o->p + 1.0f;
      }
      o->slope = -1.0f / o->per.cur;
      const float acc = ring_sum(o, tab, 0, o->slope, 1);
      o->p = o->slope + o->p;
      o->integ = fmaf(o->integ, SAW_LEAK, acc);
      y = -o->integ;
    } else if (o->wave == 1) {
      const float dm = o->m_time - o->pm.cur;
      const float t = o->p / o->slope + 13.0f;
      if (dm < 0.0f) {
        if (t >= 0.0f) {
          place(o, limit99(t));
          o->ring[o->cur].a = 1.0f;
          o->p = o->p + 1.0f;
        }
      } else {
        if (t > dm && t >= 0.0f) {
          place(o, limit99(t));
          o->ring[o->cur].a = 1.0f;
          o->p = o->p + 1.0f;
        }
        o->m_time = dm < 1.0f ? dm : 0x1.fae148p-1f;
        const float q = fmaf(o->m_time + -13.0f, o->slope, 1.0f);
        place(o, o->m_time);
        o->ring[o->cur].a = q - o->p;
        o->p = q;
      }
      o->slope = -1.0f / o->per.cur;
      const float acc = ring_sum(o, tab, 1, o->slope, 1);
      o->m_time = o->m_time + 1.0f;
      o->p = o->slope + o->p;
      o->integ = fmaf(o->integ, LEAK, acc);
      y = -o->integ;
    } else if (!sync) {
      const le_analog_imp* c = &o->ring[o->cur];
      const float L = c->type == 1 ? o->width.cur : o->per.cur - o->width.cur;
      const float d = c->elapsed - L;
      if (d >= 1.0f) place(o, 0x1.fae148p-1f);
      else if (d >= 0.0f) place(o, d);
      const float acc = ring_sum(o, tab, 0, 0.0f, 0);
      o->integ = fmaf(o->integ, LEAK, acc);
      y = -o->integ;
    } else {
      le_analog_imp* c = &o->ring[o->cur];
      const float L = c->type == 1 ? o->width.cur : o->per.cur - o->width.cur;
      const float dm = o->m_time - o->pm.cur;
      const float d = c->elapsed - L;
      if (dm < 0.0f) {
        if (d >= 0.0f) place(o, limit99(d));
      } else {
        if (d >= 0.0f && d > dm) place(o, limit99(d));
        o->m_time = dm < 1.0f ? dm : 0x1.fae148p-1f;
        c = &o->ring[o->cur];
        const le_analog_imp* nx = &o->ring[(o->cur + 1) & (LE_ANALOG_RING - 1)];
        if (nx->a > 0.0f) {
          place(o, o->m_time);
        } else {
          const float L2 = c->type == 1 ? o->width.cur : o->per.cur - o->width.cur;
          place(o, o->m_time - L2);
        }
      }
      const float acc = ring_sum(o, tab, 1, 0.0f, 0);
      o->m_time = o->m_time + 1.0f;
      o->integ = fmaf(o->integ, LEAK, acc);
      y = -o->integ;
    }
    out[j] = y;
  }
  if (o->wave == 0 && !sine_sub) o->phase2 = o->phase;
}

/* ---- a source's level and its split between the filters ---- */

static void route_init(le_analog_route* r, float level, float balance) {
  ramp_init(&r->level, level, 40);
  ramp_init(&r->balance, balance, 40);
  ramp_init(&r->ga, 0.0f, 100);
  ramp_init(&r->gb, 0.0f, 100);
  r->tick = 0;
}

static void route_targets(const le_analog_route* r, float L, float b, float* ta, float* tb) {
  if (b == 1.0f) {
    *tb = L, *ta = 0.0f;
  } else if (b == 0.0f) {
    *tb = 0.0f, *ta = L;
  } else {
    float x = b * 0.25f;
    x = x - floorf(x);
    *tb = av_sin(x) * L;
    float y = 0.25f - x;
    y = y - floorf(y);
    *ta = av_sin(y) * L;
  }
  (void)r;
}

static void route_reset(le_analog_route* r) {
  ramp_snap(&r->level);
  ramp_snap(&r->balance);
  r->tick = 0;
  float ta, tb;
  route_targets(r, r->level.cur, r->balance.cur, &ta, &tb);
  ramp_init(&r->ga, ta, 100);
  ramp_init(&r->gb, tb, 100);
}

/* la, ls, ba: the matrix's level add, level amounts and balance add. */
static void route_run(le_analog_route* r, int32_t n, const float* in, float la, float ls, float ba, float* o1,
                      float* o2) {
  float att = 1.0f;
  if (ls > 0.0f) {
    att = 1.0f - ls;
    if (!(att >= 0.0f)) att = 0.0f;
  }
  const float mult = att + la;
  for (int32_t j = 0; j < n; ++j) {
    r->tick -= 1;
    if (r->tick < 0) {
      ramp_tick(&r->level);
      ramp_tick(&r->balance);
      const float L = fmaxf(r->level.cur * mult, 0.0f);
      float b = r->balance.cur + ba;
      if (b > 1.0f) b = 1.0f;
      if (b < 0.0f) b = 0.0f;
      float ta, tb;
      route_targets(r, L, b, &ta, &tb);
      ramp_to(&r->gb, tb);
      ramp_to(&r->ga, ta);
      r->tick = 100;
    }
    o1[j] = r->ga.cur * in[j];
    o2[j] = r->gb.cur * in[j];
    ramp_tick(&r->ga);
    ramp_tick(&r->gb);
  }
}

/* ---- the noise source ---- */

static void noise_coef(le_analog_voice* v, float e, float sr) {
  v->noise_a = fminf((((e * 0x1.921fb6p+2f) * v->noise_cut.cur) * 1.0f) / sr, 1.0f);
  v->noise_b = v->noise_a - 1.0f;
}

static void noise_reset(le_analog_voice* v, float sr) {
  ramp_snap(&v->noise_cut);
  v->noise_tick = 0;
  v->noise_a = fminf((v->noise_cut.cur * 0x1.921fb6p+2f) / sr, 1.0f);
  v->noise_b = v->noise_a - 1.0f;
  v->noise_y = 0.0f;
}

static void noise_run(le_analog_voice* v, int on, float colour, float sr, int32_t n, float* out) {
  const float kc = le_logf(22000.0f / 20.0f) * 1.442695f;
  const float e = av_exp2(kc * colour);
  if (!on) {
    for (int32_t j = 0; j < n; ++j) out[j] = 0.0f;
    return;
  }
  for (int32_t j = 0; j < n; ++j) {
    if (v->noise_tick > 0) {
      v->noise_tick -= 1;
    } else {
      ramp_tick(&v->noise_cut);
      noise_coef(v, e, sr);
      v->noise_tick = 100;
    }
    const float u = fmaf((float)av_rand(&v->rng), -0x1.ccccccp-31f, 0x1.ccccccp-1f);
    v->noise_y = fmaf(u, v->noise_a, -(v->noise_b * v->noise_y));
    out[j] = v->noise_y;
  }
}

/* ---- the filter ---- */

#define KC 0x1.3095eap+3f /* log2(22000 / 30) */
#define KQ 0x1.4753f8p+3f /* log2(1200) */

/* The section's coefficients: kind 0 low, 1 band, 2 notch, 3 high. */
static void pole_set(le_analog_pole* s, int32_t kind, float fc, float Qd, float sr) {
  const float w = fc < 10.0f ? 0x1.f6a7a4p+4f : fminf(sr * 0x1.f5c290p-2f, fc) * 0x1.921fb6p+1f;
  const float g = le_tanf(w / sr);
  const float k = 1.0f / fminf(Qd, 100.0f);
  const float g2 = g * g, gk = g * k, t = gk + 1.0f;
  const float D = 1.0f / (t + g2);
  s->a00 = D * (t - g2);
  const float p = D * g;
  s->a01 = p + p;
  s->a10 = -s->a01;
  s->a11 = D * ((1.0f - g2) - gk);
  s->b0 = D * g2;
  s->b1 = p;
  switch (kind) {
    case 0: s->c0 = s->a00 + 1.0f, s->c1 = s->a01, s->d = s->b0; break;
    case 1: s->c0 = s->a10, s->c1 = s->a11 + 1.0f, s->d = p; break;
    case 2: s->c0 = s->a01 * k, s->c1 = -fmaf(s->a11, k, k), s->d = fmaf(-p, k, 1.0f); break;
    default: s->c0 = D * -2.0f, s->c1 = s->a10 - fmaf(s->a11, k, k), s->d = D; break;
  }
}

/* One sample through a section; `form` the rounding of the state update
 * (the engine's eight-sample groups: A for their first six, B for the
 * seventh, C for the eighth and for samples outside a group). */
static float pole_tick(le_analog_pole* s, float u, int form) {
  const float x0 = s->x0, x1 = s->x1;
  const float y = fmaf(s->d, u, fmaf(s->c1, x1, s->c0 * x0));
  if (form == 0) {
    s->x0 = fmaf(s->b0, u, fmaf(s->a01, x1, s->a00 * x0));
    s->x1 = fmaf(s->b1, u, fmaf(s->a11, x1, s->a10 * x0));
  } else if (form == 1) {
    s->x0 = (s->a00 * x0 + s->a01 * x1) + s->b0 * u;
    s->x1 = (s->a10 * x0 + s->a11 * x1) + s->b1 * u;
  } else {
    s->x0 = fmaf(s->b0, u, fmaf(s->a01, x1, s->a00 * x0));
    s->x1 = fmaf(s->b1, u, fmaf(s->a10, x0, s->a11 * x1));
  }
  return y;
}

static int pole_form(int32_t i, int32_t len) {
  if (i >= len / 8 * 8) return 2;
  const int32_t r = i & 7;
  return r < 6 ? 0 : r == 6 ? 1 : 2;
}

/* The formant filter's ten vowels: each band's frequency as a ratio to the
 * reference frequency, and its linear level: data with no rule behind it,
 * the values that reproduce Analog's formant filter. */
static const float kVowelRatio[3][10] = {
    {0x1p+0f, 0x1.71c714p+0f, 0x1.f684bep+0f, 0x1.3425eap+1f, 0x1.38e38ap+1f,
     0x1.0e38e2p+1f, 0x1.a12f6ep+0f, 0x1.1c71c6p+0f, 0x1.2f6848p+1f, 0x1.d73acep+0f},
    {0x1.0f684ap+3f, 0x1.d7b424p+2f, 0x1.b425eep+2f, 0x1.97b424p+2f, 0x1.025edp+2f,
     0x1.8e38e2p+1f, 0x1.e38e3ap+1f, 0x1.9c71c6p+1f, 0x1.1a12f4p+2f, 0x1.3bf86ap+2f},
    {0x1.64bdap+3f, 0x1.2e38e2p+3f, 0x1.25ed0ap+3f, 0x1.1da13p+3f, 0x1.212f68p+3f,
     0x1.1da13p+3f, 0x1.097b42p+3f, 0x1.097b42p+3f, 0x1.1b426p+3f, 0x1.83cae6p+2f},
};
static const float kVowelLevel[3][10] = {
    {0x1.428f5cp-1f, 0x1.6b851ep-1f, 0x1.947ae2p-1f, 0x1.c7ae14p-1f, 0x1.c7ae14p-1f,
     0x1p+0f, 0x1.c7ae14p-1f, 0x1.6b851ep-1f, 0x1.c7ae14p-1f, 0x1.2ac9d2p-1f},
    {0x1.020c4ap-4f, 0x1.22d0e6p-4f, 0x1.1eb852p-3f, 0x1p-2f, 0x1.1eb852p-1f,
     0x1.ccccccp-2f, 0x1p-2f, 0x1.c28f5cp-4f, 0x1.c7ae14p-1f, 0x1.d88094p-3f},
    {0x1.99999ap-5f, 0x1.70a3d8p-5f, 0x1.020c4ap-4f, 0x1.6c8b44p-4f, 0x1.47ae14p-5f,
     0x1.47ae14p-6f, 0x1.47ae14p-6f, 0x1.d14e3cp-8f, 0x1.70a3d8p-5f, 0x1.8981bep-4f},
};

/* A frequency back to its 0..127 position on an Exp(lo, hi) knob. */
static int32_t knob_index(float x, float lo, float hi) {
  const av_curve c = curve(lo, hi);
  const float t = (x - lo) / c.range;
  return (int32_t)truncf((le_logf(fmaf(c.r, t, -t) + 1.0f) * 127.0f) / c.lnr + 0x1.99999ap-2f);
}

static void formant_set(le_analog_filter* f, float F, float Q, float v, int32_t R, float sr) {
  int32_t i = (int32_t)floorf(v);
  if (i < 0) i = 0;
  if (i > 9) i = 9;
  const float tf = v - (float)i;
  const float G = sqrtf(Q) * 8.0f;
  const float rR = R > 0 ? 1.0f / (float)R : 0.0f;
  const float s49 = sr * 0x1.f5c290p-2f, rsr = 1.0f / sr;
  const float k = 1.0f / fminf(Q, 100.0f);
  for (int32_t b = 0; b < 3; ++b) {
    const int32_t i1 = i < 9 ? i + 1 : 9;
    const float r0 = kVowelRatio[b][i], r1 = kVowelRatio[b][i1];
    const float l0 = kVowelLevel[b][i], l1 = kVowelLevel[b][i1];
    float ratio = r0, lev = l0;
    if (tf != 0.0f) {
      const float om = 1.0f - tf;
      ratio = fmaf(r1, tf, r0 * om);
      lev = fmaf(l1, tf, l0 * om);
    }
    const float Fb = ratio * F;
    const float gain = b == 1 ? lev * -G : G * lev;
    if (R == 0) {
      f->gain[b] = gain;
      f->gain_step[b] = 0.0f;
    } else {
      f->gain_step[b] = (gain - f->gain[b]) * rR;
    }
    const float w = Fb < 10.0f ? 0x1.f6a7a4p+4f : fminf(s49, Fb) * 0x1.921fb6p+1f;
    const float g = le_tanf(w * rsr);
    le_analog_pole* s = &f->st[b];
    const float g2 = g * g, gk = g * k, t = gk + 1.0f;
    const float D = 1.0f / (t + g2);
    s->a00 = D * (t - g2);
    const float p = D * g;
    s->a01 = p + p;
    s->a10 = -s->a01;
    s->a11 = D * ((1.0f - g2) - gk);
    s->b0 = D * g2;
    s->b1 = p;
    s->c0 = k * s->a10;
    s->c1 = fmaf(s->a11, k, k);
    s->d = p * k;
  }
}

static void filter_init(le_analog_filter* f, int on, float sr) {
  memset(f, 0, sizeof(*f));
  f->on = on;
  ramp_init(&f->cutoff, 22000.0f, 50);
  ramp_init(&f->res, 1.0f, 50);
  ramp_init(&f->kbd_cut, 0.0f, 50);
  ramp_init(&f->env_cut, 0.0f, 50);
  ramp_init(&f->kbd_q, 0.0f, 50);
  ramp_init(&f->env_q, 0.0f, 50);
  ramp_init(&f->lfo_cut, 1.0f, 50);
  ramp_init(&f->lfo_q, 1.0f, 50);
  f->resp = 1;
  f->g = f->g_tgt = 1.0f;
  f->fade_len = (int32_t)truncf((float)sr * 0x1.99999ap-5f);
  f->is_on = 1;
  f->formant_first = 1;
}

static void filter_reset(le_analog_filter* f) {
  ramp_snap(&f->cutoff);
  ramp_snap(&f->res);
  ramp_snap(&f->kbd_cut);
  ramp_snap(&f->env_cut);
  ramp_snap(&f->kbd_q);
  ramp_snap(&f->env_q);
  ramp_snap(&f->lfo_cut);
  ramp_snap(&f->lfo_q);
  f->reset_state = 1;
  f->reset_fade = 1;
}

static float drive(float x, int32_t mode) {
  static const float kA[7][2] = {{0, 0},
                                 {0x1.861862p-5f, 0x1.861862p-5f},
                                 {0x1.41cfeap-3f, 0x1.41cfeap-3f},
                                 {0x1.555556p-1f, 0x1.555556p-1f},
                                 {0x1.c71c72p-4f, 0x1.861862p-5f},
                                 {0x1.e2b7dep-2f, 0x1.13d6c8p-4f},
                                 {0x1.1c71c8p+1f, 0x1.861862p-4f}};
  static const float kB[7][2] = {{0, 0},
                                 {0x1.e79e7ap-1f, -0x1.e79e7ap-1f},
                                 {0x1.c71c72p-1f, -0x1.c71c72p-1f},
                                 {0x1.555554p-1f, -0x1.555554p-1f},
                                 {0x1.c71c72p-1f, -0x1.e79e7ap-1f},
                                 {0x1.555554p-1f, -0x1.e79e7ap-1f},
                                 {-0x1.c71c80p-4f, -0x1.e79e7ap-1f}};
  static const float kC[7][2] = {{0, 0}, {-7, -7}, {-3, -3}, {-1, -1}, {-3, -7}, {-1, -7}, {-0x1.333334p-2f, -7}};
  static const float kL[7][2] = {{0, 0}, {8, -8}, {4, -4}, {2, -2}, {4, -8}, {2, -8}, {0x1.4ccccc0p+0f, -8}};
  if (mode < 1 || mode > 6) return x;
  const float u = mode == 2 || mode == 5 ? x * 0x1.6a09e6p+0f : mode == 3 || mode == 6 ? x + x : x;
  int32_t side;
  if (u < -1.0f) side = 1;
  else if (u > 1.0f) side = 0;
  else return u;
  const float f = fmaf(x, kA[mode][side], kB[mode][side]);
  return kC[mode][side] / ((f * f) * f) + kL[mode][side];
}

/* The filter's control inputs, sampled at each sub-block's first frame. */
typedef struct av_filter_in {
  const float *audio, *pitch, *lfo_c, *env_c, *lfo_q, *env_q;
  float m8, m9, m10, m11, m12, m13; /* the matrix's, once a block */
} av_filter_in;

static void filter_run(le_analog_filter* f, const le_analog_filter* leader, av_filter_in in, float sr, int32_t n,
                       float* out) {
  if (f->reset_state) {
    for (int32_t b = 0; b < 3; ++b) f->st[b].x0 = f->st[b].x1 = 0.0f;
    f->hp_s = 0.0f;
    f->formant_first = 1;
    ramp_snap(&f->cutoff);
    ramp_snap(&f->res);
    ramp_snap(&f->kbd_cut);
    ramp_snap(&f->env_cut);
    ramp_snap(&f->kbd_q);
    ramp_snap(&f->env_q);
    ramp_snap(&f->lfo_cut);
    ramp_snap(&f->lfo_q);
    f->reset_state = 0;
  }
  const int want = f->on >= 1;
  if (want && !f->is_on) {
    f->g_tgt = 1.0f;
    if (f->g == 1.0f) {
      f->g_cnt = 0;
    } else {
      f->g_step = (1.0f - f->g) / (float)f->fade_len;
      f->g_cnt = f->fade_len;
    }
    f->is_on = 1;
    f->fading = 1;
  }
  if (!want && f->is_on) {
    f->g_tgt = 0.0f;
    if (f->g == 0.0f) {
      f->g_cnt = 0;
    } else {
      f->g_step = -f->g / (float)f->fade_len;
      f->g_cnt = f->fade_len;
    }
    f->is_on = 0;
    f->fading = 1;
  }
  if (f->reset_fade && f->fading) {
    f->g = f->g_tgt = f->is_on ? 1.0f : 0.0f;
    f->g_cnt = 0;
    f->fading = 0;
  }
  f->reset_fade = 0;
  if (!f->is_on && !f->fading) {
    for (int32_t j = 0; j < n; ++j) out[j] = in.audio[j];
    return;
  }
  const int32_t len = (int32_t)truncf((float)sr * 0x1.0624dep-10f);
  const int32_t nsub = n / len + (n % len != 0);
  const int32_t sublen = (n + nsub) / nsub + ((n + nsub) % nsub != 0);
  const int formant = f->type == 4 || f->type == 5;
  const int32_t kind = f->type >= 0 && f->type <= 3 ? f->type : 0;
  int32_t at = 0;
  for (int32_t sj = 0; sj < nsub; ++sj) {
    const int32_t L = n - at < sublen ? n - at : sublen;
    const float A6 = fmaf(4.0f * in.m9, fabsf(in.m9), 0.0f + f->lfo_cut.cur);
    const float A8 = fmaf(4.0f * in.m10, fabsf(in.m10), 0.0f + f->env_cut.cur);
    const float A12 = fmaf(4.0f * in.m12, fabsf(in.m12), 0.0f + f->lfo_q.cur);
    const float A14 = fmaf(4.0f * in.m13, fabsf(in.m13), 0.0f + f->env_q.cur);
    float Ec = f->kbd_cut.cur * in.pitch[at];
    Ec = fmaf(in.lfo_c[at], A6, Ec);
    Ec = fmaf(in.env_c[at], A8, Ec);
    Ec = fmaf(KC, in.m8, Ec);
    float Eq = f->kbd_q.cur * in.pitch[at];
    Eq = fmaf(in.lfo_q[at], A12, Eq);
    float base, E;
    if (formant) {
      Eq = fmaf(in.env_q[at], A14, Eq);
      base = av_exp2(0.0f) * f->cutoff.cur;
      f->base[sj] = base;
      f->e[sj] = Ec;
      const int32_t mc = knob_index(base, 30.0f, 22000.0f);
      const float Qb = av_exp2(0.0f) * f->res.cur;
      Eq = fmaf(KQ, in.m11, Eq);
      const int32_t mq = knob_index(Qb, 0.1f, 120.0f);
      const float fref = fmaxf(270.0f * av_exp2(fmaf((float)mc, 0x1.020408p-6f, Ec - 1.0f)), 20.0f);
      const float tq = fmaxf(fminf(fmaf(Eq, 64.0f, (float)mq), 126.0f), 1.0f);
      const float v = fmaf(tq, 0x1.26e97ap-4f, -0x1.26e97ap-4f);
      const float Qf = f->resp != 0 ? 45.0f : 20.0f;
      formant_set(f, le_analog_clampf(fref, 0.01f, sr * 0.5f), Qf, le_analog_clampf(v, 0.0f, 9.0f),
                  f->formant_first ? 0 : L, sr);
      f->formant_first = 0;
      for (int32_t i = 0; i < L; ++i) {
        const int form = pole_form(i, L);
        const float u = in.audio[at + i];
        const float y1 = pole_tick(&f->st[0], u, form);
        const float y2 = pole_tick(&f->st[1], u, form);
        const float y3 = pole_tick(&f->st[2], u, form);
        float y = fmaf(y3, f->gain[2], fmaf(y2, f->gain[1], y1 * f->gain[0]));
        for (int32_t b = 0; b < 3; ++b) f->gain[b] = f->gain[b] + f->gain_step[b];
        if (f->type == 5) {
          const float gh = le_tanf(0x1.26863ap+13f / sr);
          const float ih = 1.0f / (gh + 1.0f);
          const float h0 = fmaf(gh, ih, -ih), h1 = ih * 0x1.066666p+2f, h2 = ih * -0x1.066666p+2f;
          float w = fmaf(-f->hp_s, h0, y);
          w = w + TINY;
          y = fmaf(w, h1, h2 * f->hp_s);
          f->hp_s = w;
        }
        out[at + i] = y;
      }
    } else {
      if (f->slave && leader != NULL) {
        base = leader->base[sj];
        E = (leader->e[sj] + Ec) + (f->slave_ratio + 0.0f);
      } else {
        base = av_exp2(0.0f) * f->cutoff.cur;
        E = Ec;
      }
      Eq = fmaf(in.env_q[at], A14, Eq);
      f->base[sj] = base;
      f->e[sj] = E;
      const float fc = fmaxf(av_exp2(E) * base, 20.0f);
      Eq = fmaf(KQ, in.m11, Eq);
      const float Qb = av_exp2(0.0f) * f->res.cur;
      const float Q = fminf(Qb * av_exp2(Eq), 240.0f);
      const float kfc = le_analog_clampf(fc, 0x1.47ae14p-7f, sr * 0.5f);
      const float kq = le_analog_clampf(Q, 0x1.4f8b58p-17f, 3.40282347e38f);
      const int four = f->resp != 0;
      const float qd = four && (kind == 0 || kind == 3) ? sqrtf(kq) : kq;
      pole_set(&f->st[0], kind, kfc, qd, sr);
      if (four) {
        const float x0 = f->st[1].x0, x1 = f->st[1].x1;
        f->st[1] = f->st[0];
        f->st[1].x0 = x0, f->st[1].x1 = x1;
      }
      for (int32_t i = 0; i < L; ++i) {
        const int form = pole_form(i, L);
        float y = pole_tick(&f->st[0], in.audio[at + i], form);
        if (four) y = pole_tick(&f->st[1], y, form);
        out[at + i] = y;
      }
    }
    ramp_tick(&f->cutoff);
    ramp_tick(&f->res);
    ramp_tick(&f->kbd_cut);
    ramp_tick(&f->lfo_cut);
    ramp_tick(&f->env_cut);
    ramp_tick(&f->kbd_q);
    ramp_tick(&f->lfo_q);
    ramp_tick(&f->env_q);
    at += L;
  }
  for (int32_t j = 0; j < n; ++j) out[j] = drive(out[j], f->drive);
  if (!f->fading) return;
  for (int32_t j = 0; j < n; ++j) {
    out[j] = fmaf(out[j] - in.audio[j], f->g, in.audio[j]);
    if (f->g_cnt) {
      f->g_cnt -= 1;
      f->g = f->g_cnt == 0 ? f->g_tgt : f->g + f->g_step;
    }
  }
  if (f->g == f->g_tgt) f->fading = 0;
}

/* ---- the envelope ---- */

#define ENV_C 0x1.becde8p+1f   /* 3.490659: the exponential segments' rate */
#define ENV_OVR 0x1.080968p+0f /* 1.0313935: their overshoot */
#define ENV_SUSTAIN 2          /* the segment the gate holds */

static void env_restart(le_analog_env* e, float target, float rem, float sr) {
  const int32_t N = (int32_t)(rem * sr);
  e->count = N;
  if (e->linear) {
    if (N < 1) {
      e->t = 0.0f;
      e->count = 0;
      e->y = e->target;
    } else {
      e->inc = (target - e->y) / (float)N;
    }
  } else {
    if (N < 1) {
      e->count = 0;
      e->y = e->target;
    } else {
      e->c = ENV_C / (rem * sr);
      e->cm1 = e->c - 1.0f;
      e->ovr = fmaf(target - e->y, ENV_OVR, e->y);
    }
  }
}

static void env_set_time(le_analog_env* e, int32_t i, float t, float sr) {
  e->seg[i].time = t;
  if (e->cur != i) return;
  float t2 = t * av_exp2(e->seg[i].vel_time * -e->vel_t);
  t2 = fmaxf(t2, 0.0f);
  const float rem = (float)e->count / sr + (t2 - e->t);
  if (rem <= 0.0f) {
    e->count = 0;
    e->y = e->target;
  } else {
    env_restart(e, e->target, rem, sr);
  }
  e->t = t2;
}

static void env_set_level(le_analog_env* e, int32_t i, float L, float sr) {
  e->seg[i].level = L;
  if (e->cur != i) return;
  const float L2 = L * av_exp2(e->seg[i].vel_level * e->vel_l);
  const float rem = (float)e->count / sr;
  e->target = L2;
  env_restart(e, L2, rem, sr);
}

static void env_set_loop(le_analog_env* e, int32_t s, int32_t en) {
  if (s >= 0 && en <= 5) e->loop_start = s, e->loop_end = en;
  else e->loop_start = e->loop_end = -1;
}

static float env_st(const le_analog_env* e) {
  float st = e->sustain_time;
  if (st <= 0.1f) st = 0.1f;
  return fminf(st, 1000.0f);
}

/* What a changed knob does to the segments (the engine's handler, by its
 * parameter id: 1 attack .. 15 loop). */
static void env_changed(le_analog_env* e, int32_t id, float sr) {
  const float R = e->lin[3] != 0 ? 1.0f : 0.0f;
  switch (id) {
    case 1:
      env_set_time(e, 0, e->attack, sr);
      if (e->loop == 3) env_set_time(e, 3, e->attack, sr);
      break;
    case 2: env_set_time(e, 1, e->decay, sr); break;
    case 3: env_set_level(e, 1, e->sustain <= 0.0f ? 0.0f : e->sustain, sr); break;
    case 4:
      if ((e->loop == 0 || e->loop == 3) && e->free_run == 0) env_set_time(e, 2, env_st(e), sr);
      break;
    case 5:
      if (e->loop == 3) {
        env_set_time(e, 4, e->release, sr);
        env_set_time(e, 3, e->release, sr);
      } else if (e->loop == 2) {
        env_set_time(e, 3, e->release, sr);
        env_set_time(e, 4, e->release, sr);
      } else {
        env_set_time(e, 3, e->release, sr);
      }
      break;
    case 6: e->seg[0].vel_level = e->seg[1].vel_level = e->seg[3].vel_level = e->amp_mod; break;
    case 7:
      e->seg[0].vel_time = e->attack_mod;
      if (e->loop == 3) e->seg[3].vel_time = e->attack_mod;
      break;
    case 8:
      e->seg[0].curve = e->lin[0] != 0;
      if (e->loop == 3) e->seg[3].curve = e->lin[0] != 0;
      break;
    case 9: e->seg[1].curve = e->lin[1] != 0; break;
    case 10: e->seg[2].curve = e->lin[2] != 0; break;
    case 11: e->seg[e->loop == 3 ? 4 : 3].curve = e->lin[3] != 0; break;
    case 13: e->declick = e->legato < 1; break;
    case 14:
      e->free_flag = e->free_run == 1;
      env_set_time(e, 2, e->free_run == 0 && (e->loop == 0 || e->loop == 3) ? env_st(e) : 0.0f, sr);
      break;
    case 15: {
      const float x = e->free_run == 0 ? env_st(e) : 0.0f;
      if (e->loop == 2) {
        env_set_loop(e, 0, 4);
        env_set_time(e, 2, 0.0f, sr);
        env_set_level(e, 3, 0.0f, sr);
        e->seg[3].curve = (int32_t)R;
        env_set_time(e, 3, e->release, sr);
        e->seg[3].vel_time = 0.0f;
        e->seg[4].curve = (int32_t)R;
        env_set_time(e, 4, e->release, sr);
        break;
      }
      if (e->loop == 3) {
        env_set_loop(e, -1, -1);
        env_set_time(e, 2, x, sr);
        env_set_level(e, 3, 1.0f, sr);
        e->seg[3].curve = e->lin[0] != 0;
        env_set_time(e, 3, e->attack, sr);
        e->seg[3].vel_time = e->attack_mod;
        e->seg[4].curve = (int32_t)R;
        env_set_time(e, 4, e->release, sr);
        break;
      }
      env_set_loop(e, e->loop == 1 ? 0 : -1, e->loop == 1 ? 2 : -1);
      env_set_time(e, 2, e->loop == 1 ? 0.0f : x, sr);
      env_set_level(e, 3, 0.0f, sr);
      e->seg[3].curve = (int32_t)R;
      env_set_time(e, 3, e->release, sr);
      e->seg[3].vel_time = 0.0f;
      env_set_time(e, 4, 0.0f, sr);
      break;
    }
    default: break;
  }
}

/* A knob set: the engine's handler runs only when the value changes. */
static void env_knob(le_analog_env* e, int32_t id, float* field, float v, float sr) {
  if (*field == v) return;
  *field = v;
  env_changed(e, id, sr);
}

static void env_iknob(le_analog_env* e, int32_t id, int32_t* field, int32_t v, float sr) {
  if (*field == v) return;
  *field = v;
  env_changed(e, id, sr);
}

static void env_init(le_analog_env* e, int on, float sr) {
  memset(e, 0, sizeof(*e));
  for (int32_t i = 0; i < 5; ++i) e->seg[i].time = 1.0f;
  e->seg[0].level = 1.0f;
  e->cur = -1;
  e->linear = 1;
  e->inc = 1.0f;
  e->loop_start = e->loop_end = -1;
  e->attack = 0.1f, e->decay = 1.0f, e->sustain = 1.0f, e->sustain_time = 1000.0f, e->release = 0.1f;
  for (int32_t i = 0; i < 4; ++i) e->lin[i] = 1;
  e->on = 1;
  /* the setup registers each knob, which runs its handler */
  static const int32_t kOrder[] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 15};
  for (size_t i = 0; i < sizeof(kOrder) / sizeof(kOrder[0]); ++i) env_changed(e, kOrder[i], sr);
  for (int32_t i = 0; i < 5; ++i) e->seg[i].curve = 1; /* lin_exp_not_saved, last */
  /* the engine's patch */
  env_knob(e, 1, &e->attack, 0.001f, sr);
  env_knob(e, 2, &e->decay, 0.001f, sr);
  env_knob(e, 5, &e->release, 0.001f, sr);
  e->on = on;
}

/* The rebuild at the output's sample rate: a fresh envelope loads the
 * values saved from the old one, knob by knob in a fixed order, each
 * taking effect as a change does. With Loop set to Once this leaves the
 * rise after the gate at the attack time (Loop is set after Release). */
static void env_rebuild(le_analog_env* e, float sr) {
  const le_analog_env old = *e;
  env_init(e, 1, sr);
  env_knob(e, 1, &e->attack, old.attack, sr);
  env_knob(e, 2, &e->decay, old.decay, sr);
  env_knob(e, 3, &e->sustain, old.sustain, sr);
  env_knob(e, 4, &e->sustain_time, old.sustain_time, sr);
  env_knob(e, 5, &e->release, old.release, sr);
  env_knob(e, 6, &e->amp_mod, old.amp_mod, sr);
  env_knob(e, 7, &e->attack_mod, old.attack_mod, sr);
  for (int32_t i = 0; i < 4; ++i) env_iknob(e, 8 + i, &e->lin[i], old.lin[i], sr);
  env_iknob(e, 13, &e->legato, old.legato, sr);
  env_iknob(e, 14, &e->free_run, old.free_run, sr);
  env_iknob(e, 15, &e->loop, old.loop, sr);
  e->on = old.on;
}

static void env_reset(le_analog_env* e) {
  e->cur = -1;
  e->linear = 1;
  e->target = 0.0f;
  e->count = 0;
  e->y = 0.0f;
  e->t = 0.0f;
  e->prev_gate = 0;
  e->was_active = 0;
}

static void env_start(le_analog_env* e, const le_analog_seg* s, float vl, float vt, float sr) {
  const float L = av_exp2(s->vel_level * vl) * s->level;
  const float t = av_exp2(s->vel_time * -vt) * s->time;
  e->target = L;
  const float P = sr * t;
  const int32_t N = (int32_t)P;
  e->count = N;
  if (s->curve == 1) {
    e->linear = 0;
    if (N < 1) {
      e->count = 0;
      e->y = L;
      e->t = 0.0f;
    } else {
      e->c = ENV_C / P;
      e->cm1 = e->c - 1.0f;
      e->ovr = fmaf(L - e->y, ENV_OVR, e->y);
      e->t = t;
    }
  } else {
    e->linear = 1;
    if (N < 1) {
      e->t = 0.0f;
      e->count = 0;
      e->y = L;
    } else {
      e->t = t;
      e->inc = (L - e->y) / (float)N;
    }
  }
}

static int env_long(const le_analog_env* e, int32_t i, float sr) { return sr * e->seg[i].time >= 1.0f; }

static void env_advance(le_analog_env* e, int gate, float vl, float vt, float sr) {
  const int32_t prev = e->cur;
  int32_t i = prev + 1, j;
  e->cur = i;
  if (i < 5) {
    if (gate) {
      for (;;) {
        if (env_long(e, i, sr)) break;
        if (i == e->loop_end && (e->loop_start | i) >= 0) break;
        if (i == ENV_SUSTAIN && (e->loop_start | e->loop_end) < 0 && !e->free_flag) break;
        if (e->seg[i].skip) e->y = e->seg[i].level;
        i = i + 1;
        e->cur = i;
        if (i >= 5) break;
      }
      j = i;
    } else if (env_long(e, i, sr)) {
      j = i;
    } else {
      for (;;) {
        if (e->seg[i].skip) e->y = e->seg[i].level;
        if (i + 1 >= 5) {
          e->cur = j = i + 1;
          break;
        }
        i = i + 1;
        if (env_long(e, i, sr)) {
          e->cur = j = i;
          break;
        }
      }
    }
  } else {
    j = i;
  }
  if (prev < e->loop_end && j >= e->loop_end) {
    if ((gate || e->free_flag) && e->loop_start >= 0 && e->loop_end >= 0) e->cur = j = e->loop_start;
  }
  if (j < 5) {
    env_start(e, &e->seg[j], vl, vt, sr);
    e->vel_l = vl;
    e->vel_t = vt;
  } else {
    e->cur = -1;
    e->linear = 1;
    e->y = e->target;
    e->t = 0.0f;
    e->count = 0;
  }
  e->pending = 0;
}

static float env_tick(le_analog_env* e, int gate, float vl, float vt, float sr) {
  int run = 0;
  if (e->force || (gate && !e->prev_gate)) {
    e->force = 0;
    if (e->declick && (double)e->y > 0.0001) {
      /* a retrigger: down to 0 over 1 ms first, then the attack */
      e->cur = -1;
      const int32_t N = (int32_t)(sr * 0x1.0624dep-10f);
      e->count = N;
      e->target = 0.0f;
      if (e->linear) {
        if (N < 1) e->t = 0.0f, e->count = 0, e->y = 0.0f;
        else e->t = 0x1.0624dep-10f, e->inc = (0.0f - e->y) / (float)N;
      } else {
        if (N < 1) {
          e->count = 0, e->y = 0.0f, e->t = 0.0f;
        } else {
          e->c = ENV_C / (sr * 0x1.0624dep-10f);
          e->cm1 = e->c - 1.0f;
          e->ovr = fmaf(0.0f - e->y, ENV_OVR, e->y);
          e->t = 0x1.0624dep-10f;
        }
      }
      e->pending = 1;
    } else {
      if (e->declick || e->cur == -1) {
        e->linear = 1;
        e->t = 0.0f;
        e->target = 0.0f;
        e->y = 0.0f;
        e->count = 0;
      }
      e->pending = 0;
      e->cur = 0;
      int32_t i = 0;
      for (; i < 5; ++i) {
        if (env_long(e, i, sr)) break;
        e->y = e->seg[i].level;
        e->cur = i + 1;
      }
      if (i == 5) i = 0, e->cur = 0;
      env_start(e, &e->seg[i], vl, vt, sr);
    }
    run = 1;
  } else if (gate || !e->was_active || e->free_flag) {
    run = 1;
  }
  if (!run) {
    /* the gate's end: the release, or the stage after the loop */
    int32_t k;
    if (e->loop_start < 0 || e->loop_end < 0) k = ENV_SUSTAIN + 1;
    else k = e->loop_end >= 5 ? 4 : e->loop_end;
    int32_t j = -1;
    if (env_long(e, k, sr)) j = k;
    for (int32_t i = k + 1; j < 0 && i < 5; ++i) {
      if (env_long(e, i, sr)) j = i;
    }
    for (int32_t i = k - 1; j < 0 && i > ENV_SUSTAIN; --i) {
      if (env_long(e, i, sr)) j = i;
    }
    if (j < 0) j = k;
    if (j != e->cur) {
      e->cur = j;
      env_start(e, &e->seg[j], vl, vt, sr);
    }
  }
  const float out = e->y;
  if (e->count <= 0) {
    e->y = e->target;
    if (e->cur >= 0 || e->pending) {
      if (!gate || (e->loop_start >= 0 && e->loop_end >= 0) || e->free_flag || e->cur != ENV_SUSTAIN) {
        env_advance(e, gate, vl, vt, sr);
      }
    }
  } else {
    if (e->linear) e->y = e->y + e->inc;
    else e->y = fmaf(e->ovr, e->c, -(e->y * e->cm1));
    e->count -= 1;
  }
  e->prev_gate = (uint8_t)gate;
  e->was_active = gate ? 1 : e->free_flag;
  return out;
}

static int env_idle(const le_analog_env* e) { return e->cur < 0 && !e->pending; }

/* One block of an envelope: out1 to the filter (0 when off), out2 to the
 * amp (the gate when off). */
static void env_run(le_analog_env* e, int32_t n, float gate, float vel, float trig, float sr, float* out1,
                    float* out2) {
  e->seg[ENV_SUSTAIN].skip = (e->loop != 1 && e->loop != 2) && e->free_run == 0;
  if (e->on <= 0) {
    for (int32_t j = 0; j < n; ++j) {
      if (out1) out1[j] = 0.0f;
      if (out2) out2[j] = gate > 0.1f ? 1.0f : 0.0f;
    }
    return;
  }
  if (e->legato <= 0 && trig > 0.5f) e->force = 1;
  const float x = vel + -0.5f;
  for (int32_t j = 0; j < n; ++j) {
    const float v = env_tick(e, gate > 0.1f, x, x, sr);
    if (out1) out1[j] = v;
    if (out2) out2[j] = v;
  }
}

/* ---- the LFO ---- */

/* The tempo divisions in pulses of a 240-a-beat clock, divided by 60:
 * entry 0 the free LFO's 4, then 64 beats' worth down by halves, each
 * dotted, straight and triplet. */
static float lfo_beats(int32_t k) {
  if (k <= 0) return 4.0f;
  const int32_t g = (k - 1) / 3, j = (k - 1) % 3;
  const double base = 64.0 / (double)(1 << g);
  return (float)(j == 0 ? base * 1.5 : j == 1 ? base : base * 2.0 / 3.0);
}

static float lfo_random(le_analog_lfo* l) {
  l->lcg = (uint32_t)((uint64_t)l->lcg * 279470273u % 4294967291u);
  return fmaf((float)(l->lcg & 0xffffffu), 0x1.0p-23f, -1.0f);
}

/* The pulse width's breakpoint and the triangle's slopes. */
static void lfo_shape(le_analog_lfo* l) {
  const float a = (float)l->pw_m * 0x1.d06da8p-8f;
  l->u = (float)l->pw_m * C127;
  l->w = a + 0x1.99999ap-5f;
  l->kr = 2.0f / (0x1.e66666p-1f - a);
  l->kf = -2.0f / l->w;
  l->c = fmaf(-l->kr, l->w, -1.0f);
}

/* A new Phase: with retrigger the offset is the phase, without it a random
 * fraction of it. */
static void lfo_phase(le_analog_lfo* l, uint32_t* rng) {
  const float p = l->phase_knob;
  if (p == l->phase_last) return;
  if (!l->reset_on_gate) {
    const float r = (p * 0x1.0p-31f) * (float)av_rand(rng);
    l->phase = (l->phase - l->offset) + r;
    l->offset = r;
  } else {
    l->phase = (l->phase + p) - l->offset;
    l->offset = p;
  }
  l->phase_last = p;
}

static void lfo_delay_len(le_analog_lfo* l, float sr) {
  l->df_dlen = l->delay > 0.2f ? (int32_t)(sr * l->delay) : 0;
}

static void lfo_init(le_analog_lfo* l, uint32_t seed, float sr) {
  memset(l, 0, sizeof(*l));
  l->on = 1;
  l->pw_m = 64;
  l->rate = 120.0f;
  l->delay = l->fade = 0.2f;
  l->lcg = seed;
  l->df_val = l->df_tgt = 1.0f;
  l->df_fade_old = l->fade;
  lfo_shape(l);
  lfo_delay_len(l, sr);
}

static void lfo_reset(le_analog_lfo* l, float sr) {
  l->spp = l->npulse = 0;
  l->gl_cur = l->gl_tgt;
  l->gl_cnt = 0;
  l->gate_hi = 0;
  l->clk_lvl = 0.0f;
  l->clk_edge = 0;
  l->iclk = 0.0f;
  l->df_state = 0;
  l->df_val = l->df_tgt = 1.0f;
  l->df_fcnt = l->df_dcnt = 0;
  l->df_prev = 0;
  lfo_delay_len(l, sr);
}

static void lfo_begin_fade(le_analog_lfo* l, float sr) {
  if (l->fade <= 0.2f) {
    l->df_state = 0;
    return;
  }
  l->df_state = 2;
  l->df_fcnt = (int32_t)(sr * l->fade);
  l->df_val = 0.0f;
  l->df_tgt = 1.0f;
  if (l->df_fcnt == 0) l->df_val = 1.0f;
  else l->df_step = 1.0f / (float)l->df_fcnt;
}

static float lfo_start_df(le_analog_lfo* l, float sr) {
  if (l->df_dlen >= 1) {
    l->df_dcnt = l->df_dlen;
    l->df_state = 1;
    return 0.0f;
  }
  if (l->fade <= 0.2f) {
    l->df_state = 0;
    l->df_val = l->df_tgt = 1.0f;
    l->df_fcnt = 0;
    return 1.0f;
  }
  lfo_begin_fade(l, sr);
  return 0.0f;
}

/* The delay and fade-in, a sample: g the trigger. */
static float lfo_df(le_analog_lfo* l, float g, float sr) {
  const int edge = !l->df_prev && g > 0.1f;
  float r;
  if (l->df_state == 0) {
    r = edge ? lfo_start_df(l, sr) : 1.0f;
  } else if (l->df_state == 1) {
    if (edge) l->df_dcnt = l->df_dlen;
    l->df_dcnt -= 1;
    if (l->df_dcnt <= 0) lfo_begin_fade(l, sr);
    r = 0.0f;
  } else if (edge) {
    r = lfo_start_df(l, sr);
  } else if (l->df_fcnt == 0) {
    l->df_state = 0;
    r = 1.0f;
  } else {
    l->df_val = l->df_val + l->df_step;
    l->df_fcnt -= 1;
    r = l->df_val;
  }
  l->df_prev = g > 0.1f;
  return r;
}

static void lfo_copy(le_analog_lfo* l, const le_analog_lfo* m, int glide) {
  l->npulse = m->snap_npulse;
  l->clk_lvl = m->snap_clk_lvl;
  l->clk_edge = m->snap_clk_edge;
  l->iclk = m->snap_iclk;
  l->spp = m->snap_spp;
  float ph = m->snap_phase;
  while (ph >= 1.0f) ph -= 1.0f;
  while (ph < 0.0f) ph += 1.0f;
  l->phase = ph;
  l->rnd = m->rnd;
  l->lcg = m->lcg;
  if (glide) {
    l->gl_cur = m->gl_cur;
    l->gl_tgt = m->gl_tgt;
    l->gl_step = m->gl_step;
    l->gl_cnt = m->gl_cnt;
  }
}

/* One block of an LFO. `master`: voice 0's, for the free-running copies
 * of the others (NULL for voice 0); trig the note's trigger, clock the
 * transport's pulses, rate_mod the matrix's rate input. */
static void lfo_run(le_analog_lfo* l, const le_analog_lfo* master, int32_t n, float trig, const float* clock,
                    float rate_mod, float sr, float* out) {
  if (!l->on) {
    for (int32_t j = 0; j < n; ++j) out[j] = 0.0f;
    return;
  }
  const float x = (le_logf(1000.0f / 3.0f) * 0x1.715476p+0f) * rate_mod;
  float rate = av_exp2(x) * l->rate;
  if (rate > 1000.0f) rate = 1000.0f;
  if (rate < 3.0f) rate = 3.0f;
  float beats;
  int synced;
  if (l->steps >= 1) {
    float s = fmaf(23.0f, rate_mod, (float)l->steps);
    if (s > 24.0f) s = 24.0f;
    if (s < 1.0f) s = 1.0f;
    beats = lfo_beats((int32_t)s);
    synced = 1;
  } else {
    beats = lfo_beats(0);
    synced = 0;
    l->inc = (rate * 0x1.111112p-6f) / sr;
  }
  const float H = (sr * 30.0f) / (rate * 240.0f);
  const int32_t P = (int32_t)(beats * 60.0f);
  const float Pf = (float)P;
  const float off = l->offset;
  for (int32_t j = 0; j < n; ++j) {
    if (l->resync == 1) {
      if (l->copy_pending && master != NULL) {
        lfo_copy(l, master, 0);
        l->copy_pending = 0;
      } else {
        l->npulse = 0;
        l->phase = l->offset;
      }
      l->resync = 0;
    } else if (l->gate_hi != 0 || trig < 0.1f) {
      if (!(trig >= 0.1f)) l->gate_hi = 0;
    } else if (l->reset_on_gate) {
      const float rv = lfo_random(l);
      l->gl_cnt = (int32_t)((float)l->spp * Pf);
      l->gl_tgt = rv;
      l->rnd = rv;
      l->npulse = 0;
      if (l->gl_cnt == 0) l->gl_cur = rv;
      else l->gl_step = (rv - l->gl_cur) / (float)l->gl_cnt;
      l->gate_hi = 1;
      l->phase = l->offset;
    } else if (master != NULL) {
      lfo_copy(l, master, 1);
      l->gate_hi = 1;
    }
    if (j == 0) {
      l->snap_npulse = l->npulse;
      l->snap_clk_lvl = l->clk_lvl;
      l->snap_clk_edge = l->clk_edge;
      l->snap_iclk = l->iclk;
      l->snap_spp = l->spp;
      l->snap_phase = l->phase;
    }
    if (synced) {
      l->clk_lvl = clock[j];
    } else {
      l->iclk = l->iclk + 1.0f;
      if (l->iclk > H) {
        l->iclk = l->iclk - H;
        l->clk_lvl = l->clk_lvl > 0.5f ? 0.0f : 1.0f;
      }
    }
    if (l->clk_edge == 1 && l->clk_lvl < 0.1f) {
      l->clk_edge = 0;
    } else if (l->clk_edge == 0 && l->clk_lvl >= 0.1f) {
      float s0;
      if (l->npulse < P) {
        s0 = l->phase;
      } else {
        s0 = l->offset;
        if (!synced) {
          while (l->phase >= 1.0f) l->phase = l->phase - 1.0f;
          s0 = l->phase;
        }
        const float rv = lfo_random(l);
        l->gl_cnt = (int32_t)((float)l->spp * Pf);
        l->gl_tgt = rv;
        l->npulse = 0;
        if (l->gl_cnt == 0) l->gl_cur = rv;
        else l->gl_step = (rv - l->gl_cur) / (float)l->gl_cnt;
        l->rnd = rv;
      }
      if (!synced) {
        while (s0 >= 1.0f) s0 = s0 - 1.0f;
      } else if (l->spp == 0) {
        l->inc = 0.0f;
      } else {
        float num = 1.0f - s0;
        if (l->offset > 0.0f) num = num + l->offset;
        l->inc = num / ((Pf - (float)l->npulse) * (float)l->spp);
      }
      l->spp = 0;
      l->phase = l->inc < 0.0f ? l->offset + 1.0f : s0;
      l->inc = fmaxf(l->inc, 0.0f);
      l->npulse += 1;
      l->clk_edge = 1;
    }
    l->spp += 1;
    const float env = lfo_df(l, trig, sr);
    const float ph = l->phase;
    float y;
    int adv = 1;
    switch (l->wave) {
      case 0:
        y = av_sin(ph - floorf(ph)) * env;
        adv = !(ph >= off + 1.0f);
        break;
      case 2:
        if (ph <= l->u) y = env;
        else if (ph < 1.0f) y = env * -1.0f;
        else if (ph <= l->u + 1.0f && ph - 1.0f < off) y = env;
        else y = env * -1.0f, adv = off > 0.0f && ph < off + 1.0f;
        break;
      case 3:
        y = l->rnd * env;
        adv = !(ph >= off + 1.0f);
        break;
      case 4:
        y = l->gl_cur * env;
        if (l->gl_cnt != 0) {
          l->gl_cur = l->gl_cur + l->gl_step;
          l->gl_cnt -= 1;
        }
        adv = !(ph >= off + 1.0f);
        break;
      default: {
        float t;
        if (ph < l->u) t = fmaf(ph, l->kf, 1.0f);
        else if (ph < 1.0f) t = fmaf(ph, l->kr, l->c);
        else if (ph < l->u + 1.0f && ph - 1.0f < off) t = fmaf(ph - 1.0f, l->kf, 1.0f);
        else if (off <= 0.0f || ph >= off + 1.0f) t = fmaf(off, l->kf, 1.0f), adv = 0;
        else t = fmaf(ph, l->kr, -l->kr) + l->c;
        y = (1.0f * t) * env;
        break;
      }
    }
    if (adv) l->phase = fmaf(1.0f, l->inc, l->phase);
    out[j] = y;
  }
}

/* ---- the amplifier ---- */

static void amp_init(le_analog_amp* a, int on, float sr) {
  memset(a, 0, sizeof(*a));
  a->on = on;
  a->level = 0.648387f; /* the engine's patch */
  a->pan = 0.5f;
  a->kbd_inv = 1;
  a->n = (int32_t)(sr * 0x1.293726p-9f);
  ramp_init(&a->lvl, a->level, 40);
  ramp_init(&a->pn, a->pan, 40);
  ramp_init(&a->gl, 0.0f, a->n);
  ramp_init(&a->gr, 0.0f, a->n);
  a->last_g = a->level;
  a->last_p = a->pan;
}

static void amp_reset(le_analog_amp* a) {
  a->tick = 0;
  a->lvl.cur = a->lvl.tgt = a->level;
  a->lvl.cnt = 0;
  a->pn.cur = a->pn.tgt = a->pan;
  a->pn.cnt = 0;
  ramp_init(&a->gl, 0.0f, a->n);
  ramp_init(&a->gr, 0.0f, a->n);
  a->last_g = a->level;
  a->last_p = a->pan;
}

/* One block: x the filter's output, key the glided keyboard pitch, env the
 * amp envelope, lfo and lfo_pan the router's; the matrix's level (in8,
 * in9) and pan (in10) inputs once a block. */
static void amp_run(le_analog_amp* a, int32_t n, const float* x, const float* key, const float* env, const float* lfo,
                    const float* lfo_pan, float in8, float in9, float in10, float* l, float* r) {
  if (!a->on) {
    for (int32_t j = 0; j < n; ++j) l[j] = r[j] = 0.0f;
    return;
  }
  const float g = fmaxf(av_exp2(0.0f) * a->level, 0.0f);
  if (g != a->last_g) {
    ramp_to(&a->lvl, g <= 0.0f ? 0.0f : g);
    a->last_g = g;
  }
  const float p = fminf(fmaxf(0.0f + a->pan, 0.0f), 1.0f);
  if (p != a->last_p) {
    ramp_to(&a->pn, p);
    a->last_p = p;
  }
  const float k = a->kbd_inv ? -a->kbd : a->kbd;
  const float pk = a->kbd_pan_inv ? -a->kbd_pan : a->kbd_pan;
  const float pe = a->env_pan_inv ? -a->env_pan : a->env_pan;
  const float f31 = in9 > 0.0f ? fmaxf(1.0f - in9, 0.0f) : 1.0f;
  const float G0 = in8 + f31;
  for (int32_t j = 0; j < n; ++j) {
    if (a->tick <= 0) {
      a->tick = a->n;
      ramp_tick(&a->lvl);
      ramp_tick(&a->pn);
      float v = fmaxf(a->lvl.cur * G0, 0.0f);
      v = fmaf(lfo[j] * 1.0f, v, v);
      const float kx = (float)le_exp((double)(key[j] * k));
      const float G = v * kx;
      float pp = in10 + a->pn.cur;
      pp = pp < 0.0f ? 0.0f : pp > 1.0f ? 1.0f : pp;
      const float mk = fminf(fmaxf(key[j] * pk, -1.0f), 1.0f);
      const float m = fmaf(lfo_pan[j], 1.0f, env[j] * pe) + mk;
      const float q = pp >= 0.5f ? fmaf(-pp, m, m) + pp : fmaf(m, pp, pp);
      float xq = q * 0.25f;
      xq = xq - floorf(xq);
      ramp_to(&a->gr, av_sin(xq) * G);
      float yq = 0.25f - xq;
      yq = yq - floorf(yq);
      ramp_to(&a->gl, av_sin(yq) * G);
    } else {
      a->tick -= 1;
    }
    const float e = fmaf(env[j], 1.0f, 1.0f - 1.0f) * x[j];
    l[j] = e * a->gl.cur;
    r[j] = e * a->gr.cur;
    ramp_tick(&a->gl);
    ramp_tick(&a->gr);
  }
}

/* ---- the device's controls (as the 32 voices' copies of each module all
 * hold them) ---- */



/* ---- midi to cv: a voice's note, gate and pitch, once a block ---- */

enum { EV_ON = 1, EV_OFF, EV_BEND, EV_PRESSURE, EV_SUSTAIN, EV_MOD };

typedef struct av_cv {
  float gate, trig, pitch_nb, pitch_b, vel, pressure;
} av_cv;

static av_cv voice_cv(le_analog_voice* v, int32_t n, float bend_range) {
  int note_on = 0;
  for (int32_t i = 0; i < v->q.n; ++i) {
    const le_analog_ev* e = &v->q.ev[i];
    if (e->at >= n) break;
    if (e->kind == EV_OFF) {
      if (e->note == v->note) v->held = 0;
    } else if (e->kind == EV_ON) {
      v->note = e->note;
      v->vel_cv = fmaf((float)e->value, 0x1.041042p-6f, -0x1.041042p+0f);
      v->held = 1;
      note_on = 1;
    } else if (e->kind == EV_BEND) {
      v->bend = e->x;
    } else if (e->kind == EV_PRESSURE) {
      v->pressure = e->x;
    }
  }
  const int trig = note_on && v->prev_trig == 0;
  av_cv cv;
  cv.gate = (float)(trig | v->held);
  cv.trig = (float)trig;
  cv.vel = fmaf(v->vel_cv, 0.5f, 0.5f);
  cv.pressure = v->pressure;
  const float n12 = (float)(v->note - 60) * TWELFTH;
  cv.pitch_nb = (0.0f + 0.0f) + n12;
  cv.pitch_b = fmaf(bend_range, v->bend, n12 + (0.0f + 0.0f));
  v->prev_trig = trig;
  return cv;
}

/* The queue moves on by a block: events now behind drop, later ones (a
 * delayed unison copy's) come nearer. */
static void queue_advance(le_analog_queue* q, int32_t n) {
  int32_t k = 0;
  for (int32_t i = 0; i < q->n; ++i) {
    if (q->ev[i].at < n) continue;
    q->ev[k] = q->ev[i];
    q->ev[k].at -= n;
    k++;
  }
  q->n = k;
}

static int is_expression(uint8_t kind) { return kind == EV_BEND || kind == EV_PRESSURE || kind == EV_MOD; }

/* Segno: room in a full queue for an event of `kind`. Live loses no
 * event; these queues hold a fixed count, and a key or pedal event must
 * never be lost.
 * The oldest bend, pressure or mod wheel value that a later one of its
 * kind replaces (the new event included) gives up its place; failing
 * that, a key or pedal event takes the oldest expression value's place.
 * Returns 0 when the event must be dropped: an expression event with only
 * keys queued. */
static int make_room(le_analog_ev* ev, int32_t* n, int32_t cap, uint8_t kind) {
  if (*n < cap) return 1;
  int32_t drop = -1, first = -1;
  for (int32_t i = 0; i < *n && drop < 0; ++i) {
    if (!is_expression(ev[i].kind)) continue;
    if (first < 0) first = i;
    if (ev[i].kind == kind) drop = i;
    for (int32_t j = i + 1; j < *n && drop < 0; ++j) {
      if (ev[j].kind == ev[i].kind) drop = i;
    }
  }
  if (drop < 0 && !is_expression(kind)) drop = first;
  if (drop < 0) return 0;
  memmove(ev + drop, ev + drop + 1, sizeof(*ev) * (size_t)(*n - drop - 1));
  *n -= 1;
  return 1;
}

static void queue_push(le_analog_queue* q, le_analog_ev e) {
  if (!make_room(q->ev, &q->n, LE_ANALOG_EVENTS, e.kind)) return;
  int32_t i = q->n;
  while (i > 0 && q->ev[i - 1].at > e.at) {
    q->ev[i] = q->ev[i - 1];
    --i;
  }
  q->ev[i] = e;
  q->n++;
}

/* ---- the keyboard: octave, semitone, fine tune, stretch, error ---- */

static float keyboard(le_analog_voice* v, const le_analog_ctl* p, av_cv cv) {
  const int trig = cv.trig > 0.5f;
  if (trig && !v->kprev) v->kerr = (float)av_rand(&v->rng) * 0x1.0p-31f;
  v->kprev = (uint8_t)trig;
  float t = 0.75f + p->fine;
  t = (float)p->oct + t;
  t = fmaf((float)p->semi, TWELFTH, t);
  t = fmaf(cv.pitch_nb - 0.75f, p->stretch, t);
  const float o1 = fmaf(v->kerr, p->error, t);
  return (o1 - cv.pitch_nb) + cv.pitch_b;
}

/* ---- glide ---- */

static void glide_coef(le_analog_voice* v, const le_analog_ctl* p, float sr) {
  const float t = p->glide_prop_cst ? p->glide_t : p->glide_t * sqrtf(v->pg_d);
  v->pg_a = fminf(0x1.921fb6p+2f / (sr * t), 1.0f);
  v->pg_am1 = v->pg_a - 1.0f;
}

static void glide_run(le_analog_voice* v, const le_analog_ctl* p, float sr, int32_t n, float x, float gate, float* out) {
  if (p->glide_on == 0 || p->glide_t <= 0x1.a36e2ep-14f) {
    for (int32_t j = 0; j < n; ++j) out[j] = x;
    return;
  }
  const int32_t N = p->glide_prop_cst ? 150 : 100;
  for (int32_t j = 0; j < n; ++j) {
    const int32_t cnt = gate >= 0.1f ? 0 : v->pg_cnt + 1;
    if (!p->glide_prop_cst) {
      const float d = fabsf(v->pg_x - x);
      v->pg_x = x;
      if (d > 0.0001f) {
        v->pg_d = d;
        v->pg_a = fminf(0x1.921fb6p+2f / ((p->glide_t * sqrtf(d)) * sr), 1.0f);
        v->pg_am1 = v->pg_a - 1.0f;
      }
    }
    const float yg = fmaf(v->pg_a, x, -(v->pg_am1 * v->pg_y));
    if (p->glide_legato) v->pg_y = cnt < N && v->pg_cnt < N ? yg : x;
    else v->pg_y = yg;
    out[j] = v->pg_y;
    v->pg_cnt = cnt;
  }
  v->pg_x = x;
}

/* ---- vibrato ---- */

static float vib_inc(const le_analog_voice* v, const le_analog_ctl* p, float speed, float sr) {
  const float isr = 1.0f / sr;
  float inc = fmaf(v->vib_rf, p->vib_rate, speed * 10.0f) * isr;
  if (inc > 15.0f * isr) inc = 15.0f * isr;
  if (inc < 0.1f * isr) inc = 0.1f * isr;
  return inc;
}

static void vib_advance(le_analog_voice* v, float inc) {
  v->vib_ph = v->vib_ph + inc;
  if (v->vib_ph > 1.0f) v->vib_ph = v->vib_ph - 1.0f;
  v->vib_ph = v->vib_ph - floorf(v->vib_ph);
}

static void vibrato_run(le_analog_voice* v, const le_analog_ctl* p, float sr, float cc1, int32_t n, float gate,
                        const float* in, float amount_mod, float speed_mod, float* out) {
  float inc = vib_inc(v, p, speed_mod, sr);
  const float w0 = (int32_t)p->vib_wheel_m != 0 ? (p->vib_wheel * C127) * cc1 : 0.0f;
  float A = (int32_t)p->vib_amount_m != 0 ? (2.0f - v->vib_rf) * p->vib_amount : 0.0f;
  if (p->vib_on == 0) {
    for (int32_t j = 0; j < n; ++j) out[j] = in[j];
    return;
  }
  const float W = fmaxf(fmaf(amount_mod, 0x1.555556p-3f, w0), 0.0f);
  for (int32_t j = 0; j < n; ++j) {
    const int edge = v->vib_prev < 0.1f && gate >= 0.1f;
    float vib;
    if (edge || (v->vib_stage == 0)) {
      int delay_tick = 0, delay_end = 0;
      if (edge) {
        v->vib_e = 0.0f;
        v->vib_tgt = 0.0f;
        v->vib_cnt = (int32_t)(sr * p->vib_delay);
        if (v->vib_cnt == 0) {
          v->vib_e = 0.0f;
          delay_end = 1;
        } else {
          v->vib_step = -v->vib_e / (float)v->vib_cnt;
          delay_tick = 1;
        }
      } else if (v->vib_cnt != 0) {
        delay_tick = 1;
      } else {
        delay_end = 1;
      }
      if (delay_tick) {
        v->vib_stage = 0;
        v->vib_e = v->vib_e + v->vib_step;
        v->vib_cnt -= 1;
      } else if (delay_end) {
        v->vib_rf = 1.0f + fmaf((float)av_rand(&v->rng) * -0x1.0p-30f, p->vib_error, p->vib_error);
        v->vib_tgt = 1.0f;
        if ((int32_t)p->vib_fade_m >= 1) {
          v->vib_cnt = (int32_t)(sr * p->vib_fade);
          if (v->vib_cnt == 0) v->vib_e = 1.0f;
          else v->vib_step = (1.0f - v->vib_e) / (float)v->vib_cnt;
          v->vib_stage = 1;
        } else {
          v->vib_e = 1.0f;
          v->vib_cnt = 0;
          v->vib_stage = 2;
        }
        inc = vib_inc(v, p, speed_mod, sr);
      }
      vib_advance(v, inc);
      vib = av_sin(v->vib_ph) * W;
    } else {
      vib_advance(v, inc);
      vib = av_sin(v->vib_ph) * fmaf(v->vib_e, A, W);
      if (v->vib_stage == 1) {
        if (v->vib_cnt == 0) {
          v->vib_stage = 2;
        } else {
          v->vib_e = v->vib_e + v->vib_step;
          v->vib_cnt -= 1;
        }
      }
    }
    out[j] = in[j] + vib;
    v->vib_prev = gate >= 0.1f ? 1.0f : 0.0f;
  }
}

/* ---- the device ---- */

/* A stored value in the form the engine takes it: parameter `i` of 203
 * (bipolar amounts as a magnitude and a sign, the voices as a count and a
 * mono flag). */
static float live_value(const float* v, int32_t i) {
  if (i < 28) {
    switch (i) {
      case 0: return fmaxf(v[LE_ANALOG_POLYPHONY] - 1.0f, 0.0f);
      case 1: return v[LE_ANALOG_BEND_RANGE];
      case 2: return v[LE_ANALOG_VOLUME];
      case 3: return v[LE_ANALOG_OCTAVE] + 3.0f;
      case 4: return v[LE_ANALOG_TRANSPOSE] + 12.0f;
      case 5: return v[LE_ANALOG_FINE_TUNE];
      case 6: return v[LE_ANALOG_UNISON_ON] != 0.0f ? v[LE_ANALOG_UNISON] + 1.0f : 0.0f;
      case 7: return v[LE_ANALOG_POLYPHONY] != 0.0f ? 1.0f : 0.0f;
      /* the stored balance runs from filter 2 (0) to filter 1 (1), the
       * engine's the other way */
      case 26: return 1.0f - v[LE_ANALOG_NOISE_BALANCE];
      case 8: return v[LE_ANALOG_PRIORITY];
      case 9: return v[LE_ANALOG_UNISON_DETUNE];
      case 10: return v[LE_ANALOG_UNISON_DELAY];
      case 11: return v[LE_ANALOG_STRETCH];
      case 12: return v[LE_ANALOG_ERROR];
      default: return v[LE_ANALOG_VIBRATO_ON + (i - 13)]; /* 13 .. 27 follow the stored order */
    }
  }
  if (i >= 194) {
    if (i == 194) return v[LE_ANALOG_NOTE_BEND_RANGE];
    return v[LE_ANALOG_PRESSURE_TARGET1 + (i - 195)];
  }
  const int32_t c = (i - 28) / 83, r = (i - 28) % 83;
  const float* k = &v[LE_ANALOG_CHAIN(c, 0)];
  /* the chain's indices: (field, kind) with kind 0 the value, 1 its
   * magnitude, 2 its sign, 3 +3 (octave), 4 +12 (semitone), 5 the filter
   * type's family, 6 its slope, 7 the LFO's division (0 free), 8 always 1 */
  static const int8_t kMap[83][2] = {
      {LE_ANALOG_OSC_ON, 0},          {LE_ANALOG_OSC_SHAPE, 0},       {LE_ANALOG_OSC_OCT, 3},
      {LE_ANALOG_OSC_SEMI, 4},        {LE_ANALOG_OSC_MODE, 0},        {LE_ANALOG_OSC_ENV_TIME, 0},
      {LE_ANALOG_OSC_DETUNE, 0},      {LE_ANALOG_OSC_MOD1, 0},        {LE_ANALOG_OSC_PW, 0},
      {LE_ANALOG_OSC_SUB, 0},         {LE_ANALOG_OSC_BALANCE, 9},     {LE_ANALOG_OSC_ENV_AMOUNT, 1},
      {LE_ANALOG_OSC_ENV_AMOUNT, 2},  {LE_ANALOG_OSC_LFO_PITCH, 1},   {LE_ANALOG_OSC_LFO_PITCH, 2},
      {LE_ANALOG_OSC_LFO_PW, 1},      {LE_ANALOG_OSC_LFO_PW, 2},      {LE_ANALOG_OSC_LEVEL, 0},
      {LE_ANALOG_FILTER_ON, 0},       {LE_ANALOG_FILTER_TYPE, 5},     {LE_ANALOG_FILTER_TYPE, 6},
      {LE_ANALOG_FILTER_DRIVE, 0},    {LE_ANALOG_FILTER_KEY_CUTOFF, 1}, {LE_ANALOG_FILTER_KEY_CUTOFF, 2},
      {LE_ANALOG_FILTER_CUTOFF, 0},   {LE_ANALOG_FILTER_KEY_Q, 1},    {LE_ANALOG_FILTER_KEY_Q, 2},
      {LE_ANALOG_FILTER_Q, 0},        {LE_ANALOG_CHAIN_LINK, 0},      {LE_ANALOG_FILTER_LFO_CUTOFF, 1},
      {LE_ANALOG_FILTER_LFO_CUTOFF, 2}, {LE_ANALOG_FILTER_ENV_CUTOFF, 1}, {LE_ANALOG_FILTER_ENV_CUTOFF, 2},
      {LE_ANALOG_FILTER_LFO_Q, 1},    {LE_ANALOG_FILTER_LFO_Q, 2},    {LE_ANALOG_FILTER_ENV_Q, 1},
      {LE_ANALOG_FILTER_ENV_Q, 2},    {LE_ANALOG_AMP_ON, 0},          {LE_ANALOG_AMP_KEY_VOL, 1},
      {LE_ANALOG_AMP_KEY_VOL, 2},     {LE_ANALOG_AMP_LEVEL, 0},       {LE_ANALOG_AMP_KEY_PAN, 1},
      {LE_ANALOG_AMP_KEY_PAN, 2},     {LE_ANALOG_AMP_PAN, 0},         {LE_ANALOG_AMP_LFO_VOL, 1},
      {LE_ANALOG_AMP_LFO_VOL, 2},     {LE_ANALOG_AMP_LFO_PAN, 1},     {LE_ANALOG_AMP_LFO_PAN, 2},
      {LE_ANALOG_AMP_ENV_PAN, 1},     {LE_ANALOG_AMP_ENV_PAN, 2},     {LE_ANALOG_LFO_ON, 0},
      {LE_ANALOG_LFO_WAVE, 0},        {LE_ANALOG_LFO_SYNC, 7},        {LE_ANALOG_LFO_GATE_RESET, 0},
      {LE_ANALOG_LFO_PW, 0},          {LE_ANALOG_LFO_SPEED, 0},       {LE_ANALOG_LFO_PHASE, 0},
      {LE_ANALOG_LFO_DELAY, 0},       {LE_ANALOG_LFO_FADE, 0},        {0, 8},
      {LE_ANALOG_FILTER_ENV + 0, 0},  {LE_ANALOG_FILTER_ENV + 1, 0},  {LE_ANALOG_FILTER_ENV + 2, 0},
      {LE_ANALOG_FILTER_ENV + 3, 0},  {LE_ANALOG_FILTER_ENV + 4, 0},  {LE_ANALOG_FILTER_ENV + 5, 0},
      {LE_ANALOG_FILTER_ENV + 6, 0},  {LE_ANALOG_FILTER_ENV + 7, 0},  {LE_ANALOG_FILTER_ENV + 8, 0},
      {LE_ANALOG_FILTER_ENV + 9, 0},  {LE_ANALOG_FILTER_ENV + 10, 0}, {0, 8},
      {LE_ANALOG_AMP_ENV + 0, 0},     {LE_ANALOG_AMP_ENV + 1, 0},     {LE_ANALOG_AMP_ENV + 2, 0},
      {LE_ANALOG_AMP_ENV + 3, 0},     {LE_ANALOG_AMP_ENV + 4, 0},     {LE_ANALOG_AMP_ENV + 5, 0},
      {LE_ANALOG_AMP_ENV + 6, 0},     {LE_ANALOG_AMP_ENV + 7, 0},     {LE_ANALOG_AMP_ENV + 8, 0},
      {LE_ANALOG_AMP_ENV + 9, 0},     {LE_ANALOG_AMP_ENV + 10, 0}};
  const float x = k[kMap[r][0]];
  switch (kMap[r][1]) {
    case 1: return fabsf(x);
    case 2: return x < 0.0f ? 1.0f : 0.0f;
    case 3: return x + 3.0f;
    case 4: return x + 12.0f;
    case 5: return x >= 8.0f ? 4.0f : floorf(x * 0.5f);
    case 6: return x - 2.0f * floorf(x * 0.5f);
    case 7: return k[LE_ANALOG_LFO_SYNC_ON] != 0.0f ? x + 1.0f : 0.0f;
    case 8: return 1.0f;
    case 9: return 1.0f - x;
    default: return x;
  }
}


static int32_t clampi(float v, int32_t hi) {
  if (v < 0.0f) v = 0.0f;
  v = fminf((float)hi, v);
  return (int32_t)v;
}

/* An envelope's knob k (0 on/off, 1 Exp, 2 Loop .. 11 Release). */
static void env_param(le_analog_env* e, int32_t k, float v, float m, int32_t rl, float sr) {
  switch (k) {
    case 0: e->on = clampi(v, 1); break;
    case 1: {
      const int32_t n = clampi(v, 1);
      for (int32_t s = 0; s < 4; ++s) env_iknob(e, 8 + s, &e->lin[s], n, sr);
      break;
    }
    case 2: env_iknob(e, 15, &e->loop, clampi(v, 3), sr); break;
    case 3: env_iknob(e, 14, &e->free_run, clampi(v, 1), sr); break;
    case 4: env_iknob(e, 13, &e->legato, clampi(v, 1), sr); break;
    case 5: env_knob(e, 7, &e->attack_mod, kv(rl, KV_LIN, 0.0f, 8.0f, m, 0.0f), sr); break;
    case 6: env_knob(e, 1, &e->attack, kv(rl, KV_EXP, 0.005f, 15.0f, m, 0.001f), sr); break;
    case 7: env_knob(e, 2, &e->decay, kv(rl, KV_EXP, 0.005f, 15.0f, m, 0.001f), sr); break;
    case 8: env_knob(e, 6, &e->amp_mod, kv(rl, KV_LIN, 0.0f, 8.0f, m, 0.0f), sr); break;
    case 9: env_knob(e, 3, &e->sustain, kv(rl, KV_LIN, 0.0f, 1.0f, m, 1.0f), sr); break;
    case 10: env_knob(e, 4, &e->sustain_time, kv(rl, KV_EXP, 0.1f, 1000.0f, m, 1000.0f), sr); break;
    default: env_knob(e, 5, &e->release, kv(rl, KV_EXP, 0.005f, 15.0f, m, 0.001f), sr); break;
  }
}

static void pending_all(le_analog* d) {
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
    if (d->voices[v].pending < 2048) d->voices[v].pending = 2048;
  }
}

/* A filter's smoothed amount, as its 50-tick parameters take a value. */
static void smooth_to(le_analog_ramp* r, float v) {
  if (r->tgt == v) return;
  ramp_to(r, v);
}


static void send_chain(le_analog* d, int32_t c, int32_t r, float v) {
  const float sr = (float)d->sample_rate;
  const float m = knob_m(v);
  const int32_t rl = d->reload;
  le_analog_ctl* p = &d->ctl;
  for (int32_t vi = 0; vi < LE_ANALOG_VOICES; ++vi) {
    le_analog_voice* V = &d->voices[vi];
    le_analog_osc* o = &V->osc[c];
    le_analog_filter* f = &V->filt[c];
    le_analog_amp* a = &V->amp[c];
    le_analog_lfo* l = &V->lfo[c];
    switch (r) {
      case 0: o->on = clampi(v, 1) != 0; break;
      case 1:
        o->wave = clampi(v, 3);
        o->tick = 0;
        osc_select(o);
        break;
      case 2:
        o->oct = clampi(v, 6) - 3;
        ramp_to(&o->p0, av_exp2(fmaf((float)o->semi, -TWELFTH, ((osc_l(sr) + -0x1.0100e6p+3f) - (float)o->oct) - o->det)));
        break;
      case 3:
        o->semi = clampi(v, 24) - 12;
        ramp_to(&o->p0, av_exp2(((fmaf((float)o->semi, -TWELFTH, -0x1.0100e6p+3f) + osc_l(sr)) - o->det) - (float)o->oct));
        break;
      case 4:
        o->sync = clampi(v, 1) != 0;
        osc_select(o);
        break;
      case 5: o->env_time = kv(rl, KV_EXP, 0.01f, 10.0f, m, 0.109489f); break;
      case 6: {
        float t;
        if (m < 64.0f) t = fmaf(m, -0.015625f, 1.0f), o->det = (t * t) * -0.25f;
        else t = fmaf(m, 0.015625f, -1.0f), o->det = (t * t) * 0.25f;
        ramp_to(&o->p0, osc_p0(o, sr));
        break;
      }
      case 7: o->k1 = (m * 0.015625f) * (m * 0.015625f); break;
      case 8: ramp_to(&o->pw, fmaf(m, 0x1.de5d6ep-9f, 0x1.2afa64p-5f)); break;
      case 9:
        o->sub = kv(rl, KV_EXP, 0.01f, 1.0f, m, 0.01f);
        osc_sub(o, o->sub);
        o->ratio_m = m;
        break;
      case 10: smooth_to(&V->route[c].balance, kv(rl, KV_LIN, 0.0f, 1.0f, m, (float)c)); break;
      case 11:
        o->env_depth = kv(rl, KV_EXP, 0.01f, 6.0f, m, 0.01f);
        o->depth_on = (int32_t)m != 0;
        break;
      case 12: o->sign_env = clampi(v, 1) ? -1.0f : 1.0f; break;
      case 17: smooth_to(&V->route[c].level, kv(rl, KV_EXP, 0.01f, 3.0f, m, 0.648387f)); break;
      case 18: f->on = clampi(v, 1); break;
      case 19:
      case 20: {
        const int32_t t = r == 19 ? clampi(v, 5) : (c == 1 ? (int32_t)m : clampi(v, 1));
        int32_t* field = r == 19 ? &f->type : &f->resp;
        if (*field != t) {
          *field = t;
          f->reset_state = 1;
        }
        break;
      }
      case 21: f->drive = clampi(v, 6); break;
      case 24: smooth_to(&f->cutoff, c_exp(curve(30.0f, 22000.0f), m)); f->slave_ratio = m >= 127.0f ? 2.0f : fmaf(m, 0.03125f, -2.0f); break;
      case 27: smooth_to(&f->res, c_exp(curve(0.1f, 120.0f), m)); break;
      case 28:
        if (c == 0) smooth_to(&V->link, (m * m) * 0x1.040c20p-13f);
        else f->slave = clampi(v, 1);
        break;
      case 37: a->on = clampi(v, 1) != 0; break;
      case 38: a->kbd = kv(rl, KV_LIN, 0.0f, 1.0f, m, 0.0f); break;
      case 39: a->kbd_inv = clampi(v, 1); break;
      case 40: a->level = kv(rl, KV_EXP, 0.01f, 2.0f, m, 0.648387f); break;
      case 41: a->kbd_pan = kv(rl, KV_LIN, 0.0f, 1.0f, m, 0.0f); break;
      case 42: a->kbd_pan_inv = clampi(v, 1); break;
      case 43: a->pan = kv(rl, KV_LIN, 0.0f, 1.0f, m, 0.5f); break;
      case 48: a->env_pan = kv(rl, KV_LIN, 0.0f, 1.0f, m, 0.0f); break;
      case 49: a->env_pan_inv = clampi(v, 1); break;
      case 50: l->on = clampi(v, 1) != 0; break;
      case 51: l->wave = clampi(v, 4); break;
      case 52: l->steps = clampi(v, 24); break;
      case 53:
        l->reset_on_gate = clampi(v, 1) > 0;
        if (!l->reset_on_gate && vi == 0) d->lfo_resync_all[c] = 1;
        break;
      case 54:
        l->pw_m = (int32_t)m;
        lfo_shape(l);
        break;
      case 55: l->rate = kv(rl, KV_EXP, 3.0f, 1000.0f, m, 120.0f); break;
      case 56:
        l->phase_knob = kv(rl, KV_LIN, 0.0f, 1.0f, m, 0.0f);
        lfo_phase(l, &d->rng);
        break;
      case 57: {
        const float dl = kv(rl, KV_EXP, 0.2f, 5.0f, m, 0.2f);
        if (l->df_state == 1 && l->df_dlen > 0) {
          const float q = (float)l->df_dcnt / (float)l->df_dlen;
          if (q > 0.0f) l->df_dcnt = (int32_t)((q * dl) * sr);
        }
        l->delay = dl;
        lfo_delay_len(l, sr);
        break;
      }
      case 58: {
        const float fd = kv(rl, KV_EXP, 0.2f, 5.0f, m, 0.2f);
        if (l->df_state == 2) {
          const float q = (float)l->df_fcnt / truncf(sr * l->df_fade_old);
          if (q > 0.0f) {
            l->df_fcnt = (int32_t)((sr * fd) * q);
            if (l->df_fcnt == 0) l->df_val = l->df_tgt;
            else l->df_step = (l->df_tgt - l->df_val) / (float)l->df_fcnt;
          }
        }
        l->fade = fd;
        l->df_fade_old = fd;
        break;
      }
      default: {
        if (r < 59) break;
        env_param(r < 71 ? &V->fenv[c] : &V->aenv[c], (r - 59) % 12, v, m, rl, sr);
        if (vi == 0 && r < 71) env_param(&d->shared[c], (r - 59) % 12, v, m, rl, sr);
        break;
      }
    }
  }
  /* the filters' amounts, signed by their sign indices (the adapter keeps
   * the magnitude and the sign) and the router's */
  switch (r) {
    case 13: case 14: case 15: case 16: case 29: case 30: case 33: case 34: case 44: case 45: case 46: case 47: {
      static const int8_t kDest[48] = {[13] = 0, [14] = 0, [15] = 1, [16] = 1, [29] = 2, [30] = 2,
                                       [33] = 3, [34] = 3, [44] = 4, [45] = 4, [46] = 5, [47] = 5};
      const int32_t dst = kDest[r];
      const int mag = r == 13 || r == 15 || r == 29 || r == 33 || r == 44 || r == 46;
      if (mag) {
        d->lfo_mag[c][dst] = dst == 1 ? kv(rl, KV_SQ, 0.0f, 1.0f, m, 0.0f)
                             : dst >= 4 ? kv(rl, KV_LIN, 0.0f, 1.0f, m, 0.0f)
                                        : kv(rl, KV_SQ, 0.0f, 4.0f, m, 0.0f);
      }
      else d->lfo_inv[c][dst] = clampi(v, 1);
      p->lfo_amt[c][dst] = d->lfo_inv[c][dst] ? -d->lfo_mag[c][dst] : d->lfo_mag[c][dst];
      break;
    }
    case 22: case 23: case 25: case 26: case 31: case 32: case 35: case 36: {
      const int32_t slot = r < 25 ? 0 : r < 27 ? 1 : r < 33 ? 2 : 3;
      const int mag = r == 22 || r == 25 || r == 31 || r == 35;
      if (mag) d->f_mag[c][slot] = slot == 2 ? c_quad(0.0f, 16.0f, m) : c_sq(0.0f, 4.0f, m);
      else d->f_sign[c][slot] = v <= 0.5f ? 1.0f : -1.0f;
      const float x = d->f_mag[c][slot] * d->f_sign[c][slot];
      for (int32_t vi = 0; vi < LE_ANALOG_VOICES; ++vi) {
        le_analog_filter* f = &d->voices[vi].filt[c];
        le_analog_ramp* t = slot == 0 ? &f->kbd_cut : slot == 1 ? &f->kbd_q : slot == 2 ? &f->env_cut : &f->env_q;
        smooth_to(t, x);
      }
      break;
    }
    default: break;
  }
}

static const float kPolyList[9] = {2, 4, 8, 12, 16, 20, 24, 28, 32};

static void glide_all(le_analog* d) {
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) glide_coef(&d->voices[v], &d->ctl, (float)d->sample_rate);
}

/* The engine's parameter `i` (0..202) taking the value `v`. */
static void send(le_analog* d, int32_t i, float v) {
  le_analog_ctl* p = &d->ctl;
  const float sr = (float)d->sample_rate;
  const float m = knob_m(v);
  int pend = 1;
  switch (i) {
    case 0:
    case 7: {
      d->live[i] = v;
      const float P = d->live[7] == 0.0f ? 1.0f
                                         : ((int32_t)d->live[0] <= 8 ? kPolyList[(int32_t)d->live[0]] : 32.0f);
      if (P != d->o_poly) {
        d->o_poly = P;
        d->o_dirty = 1;
        d->u_flush = 1;
      }
      pend = 0;
      break;
    }
    case 1: d->bend_range = v, pend = 0; break;
    case 2: {
      const float t = kv(d->reload, KV_SQ, 0.0f, 2.0f, m, 0.5f);
      if (d->vol[0].tgt != t) ramp_to(&d->vol[0], t), ramp_to(&d->vol[1], t);
      break;
    }
    case 3: p->oct = clampi(v, 6) - 3; break;
    case 4: p->semi = clampi(v, 24) - 12; break;
    case 5: p->fine = kv(d->reload, KV_LIN, -0.04166667f, 0.04166667f, m, 0.0f); break;
    case 6: {
      const int32_t n = clampi(v, 2);
      const float U = n < 1 ? 1.0f : n < 2 ? 2.0f : 4.0f;
      if (U != d->o_unison) {
        d->o_unison = U;
        d->o_dirty = 1;
        d->u_flush = 1;
      }
      break;
    }
    case 8: {
      const int32_t n = clampi(v, 2);
      if (n != d->m_priority) {
        d->m_priority = n;
        d->notes_off = 1;
      }
      break;
    }
    case 9:
    case 10: {
      /* Unison Detune and Delay: Exp(lo, hi) on 127 times the value, 0 at
       * 0 */
      const float mm = v * 127.0f;
      if (i == 9) d->o_detune = c_expz(curve(0.001f, 1.0f), mm);
      else d->o_delay = c_expz(curve(0.002f, 0.1f), mm);
      pend = 0;
      break;
    }
    case 11: p->stretch = kv(d->reload, KV_LIN, 0.992f, 1.008f, m, 1.0f); break;
    case 12: p->error = kv(d->reload, KV_LIN, 0.0f, 0.02f, m, 0.0f); break;
    case 13: p->vib_on = clampi(v, 1); break;
    case 14: p->vib_rate = kv(d->reload, KV_LIN, 0.25f, 10.0f, m, 5.00984f); break;
    case 15: p->vib_fade = kv(d->reload, KV_EXPZ, 0.05f, 5.0f, m, 0.2f), p->vib_fade_m = m; break;
    case 16: p->vib_amount = kv(d->reload, KV_EXPZ, 0.0002f, 0x1.555556p-3f, m, 0.01f), p->vib_amount_m = m; break;
    case 17: p->vib_error = kv(d->reload, KV_LIN, 0.0f, 0.2f, m, 0.0f); break;
    case 18: p->vib_delay = kv(d->reload, KV_EXPZ, 0.05f, 5.0f, m, 0.2f); break;
    case 19: p->vib_wheel = kv(d->reload, KV_EXP, 0.0002f, 0x1.555556p-3f, m, 0.01f), p->vib_wheel_m = m; break;
    case 20: p->glide_on = clampi(v, 1); break;
    case 21:
      p->glide_t = (float)(le_exp((double)m * 0.08) * 0.001);
      glide_all(d);
      break;
    case 22: {
      const int32_t f = clampi(v, 1) != 0;
      if (f != p->glide_prop_cst) {
        p->glide_prop_cst = f;
        for (int32_t k = 0; k < LE_ANALOG_VOICES; ++k) {
          le_analog_voice* V = &d->voices[k];
          V->pg_d = 1.0f;
          V->pg_a = fminf(0x1.921fb6p+2f / (sr * p->glide_t), 1.0f);
          V->pg_am1 = V->pg_a - 1.0f;
        }
      }
      break;
    }
    case 23:
      p->glide_legato = clampi(v, 1) != 0;
      for (int32_t k = 0; k < LE_ANALOG_VOICES; ++k) d->voices[k].pg_cnt = 1000;
      break;
    case 24: p->noise_on = clampi(v, 1); break;
    case 25:
      for (int32_t k = 0; k < LE_ANALOG_VOICES; ++k) smooth_to(&d->voices[k].noise_cut, kv(d->reload, KV_EXP, 20.0f, 22000.0f, m, 22000.0f));
      break;
    case 26:
      for (int32_t k = 0; k < LE_ANALOG_VOICES; ++k) smooth_to(&d->voices[k].noise_route.balance, kv(d->reload, KV_LIN, 0.0f, 1.0f, m, 0.5f));
      break;
    case 27:
      for (int32_t k = 0; k < LE_ANALOG_VOICES; ++k) smooth_to(&d->voices[k].noise_route.level, kv(d->reload, KV_EXP, 0.01f, 3.0f, m, 0.108083f));
      break;
    case 194: d->note_bend = v * 0x1.555556p-4f, pend = 0; break;
    case 195: case 196: case 197: case 198: case 199: case 200: case 201: case 202: {
      d->live[i] = v;
      for (int32_t s = 0; s < 2; ++s) {
        const int32_t i1 = (int32_t)d->live[195 + 4 * s] - 1, i2 = (int32_t)d->live[197 + 4 * s] - 1;
        for (int32_t k = 0; k < 46; ++k) {
          float a = k == i1 ? d->live[196 + 4 * s] : 0.0f;
          if (k == i2) a = a + d->live[198 + 4 * s];
          p->mm_amt[s][k] = a;
        }
      }
      pend = 0;
      break;
    }
    default:
      if (i >= 28 && i < 194) send_chain(d, (i - 28) / 83, (i - 28) % 83, v);
      break;
  }
  if (pend) pending_all(d);
}

/* ---- the keys: the note cleaner, voice allocator and unison ---- */

static void input_push(le_analog* d, uint8_t kind, int32_t note, int32_t value, float x) {
  if (!make_room(d->input, &d->input_n, LE_ANALOG_INPUT, kind)) return;
  d->input[d->input_n++] = (le_analog_ev){d->event_at, kind, (uint8_t)note, (uint8_t)value, 0, x};
}

/* The allocator's output for slot `s` this block. */
static void slot_push(le_analog* d, int32_t s, uint8_t kind, int32_t note, int32_t value, uint8_t flags) {
  if (s < 0 || s >= LE_ANALOG_VOICES) return;
  le_analog_queue* q = &d->slot_q[s];
  if (!make_room(q->ev, &q->n, LE_ANALOG_EVENTS, kind)) return;
  q->ev[q->n++] = (le_analog_ev){d->ev_at, kind, (uint8_t)note, (uint8_t)value, flags, 0.0f};
}

static uint64_t next_start(le_analog* d) {
  return d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
}

static void activate(le_analog* d, int32_t v) {
  if (v < 0 || v >= LE_ANALOG_VOICES) return;
  le_analog_voice* V = &d->voices[v];
  if (V->active) return;
  V->active = 1;
  d->restart = 0; /* the instance plays on */
  d->v_start[v] = next_start(d);
  if (d->count < LE_ANALOG_VOICES) d->count += 1;
}

/* A note struck on slot v: its voice starts, or one playing takes a new
 * start number with its unison copies, so the voice budget sees the note's
 * age (Segno's). */
static void strike(le_analog* d, int32_t v) {
  if (v < 0 || v >= LE_ANALOG_VOICES) return;
  if (d->voices[v].active && d->copies > 0) {
    const int32_t S = LE_ANALOG_VOICES / d->copies;
    for (int32_t w = v % S; w < LE_ANALOG_VOICES; w += S) {
      if (d->voices[w].active) d->v_start[w] = next_start(d);
    }
  }
  activate(d, v);
}

static void slot_release(le_analog* d, int32_t s, int32_t vel) {
  /* velocity 64 goes out as a note-on of velocity 0 (an off of 64) */
  slot_push(d, s, EV_OFF, d->s_note[s], vel, d->s_sus[s]);
  if (d->s_on[s] || d->s_sus[s]) d->busy -= 1;
  d->s_on[s] = d->s_sus[s] = 0;
  d->s_stamp[s] = d->stamp++;
}

static int32_t slot_find(le_analog* d, int32_t note) {
  /* Segno: the voice limit caps the notes (each takes `copies` voices) */
  int32_t P = d->a_poly < 128 ? d->a_poly : 128;
  const int32_t L = d->copies > 0 ? d->voice_limit / d->copies : P;
  if (L < P) P = L < 1 ? 1 : L;
  for (int32_t i = 0; i < P; ++i) {
    if (d->s_note[i] == note) return i;
  }
  int32_t best = 0;
  if (d->busy < P) {
    for (int32_t i = 0; i < P; ++i) {
      if (!d->s_on[i] && !d->s_sus[i]) {
        best = i;
        break;
      }
    }
    for (int32_t j = best + 1; j < P; ++j) {
      if (!d->s_on[j] && !d->s_sus[j] && d->s_stamp[j] < d->s_stamp[best]) best = j;
    }
  } else {
    for (int32_t j = 1; j < P; ++j) {
      if (d->s_stamp[j] < d->s_stamp[best]) best = j;
    }
  }
  return best;
}

/* The mono note stack: 0 high, 1 low (sorted), 2 last (a ring of 16). */
static int32_t mono_top(const le_analog* d) {
  if (d->m_count == 0) return -1;
  return d->m_priority == 0 ? d->m_count - 1 : 0;
}

static void mono_insert(le_analog* d, int32_t note) {
  if (d->m_count < 16) {
    int32_t i = d->m_count++;
    /* sorted ascending; the new note goes toward the priority end */
    while (i > 0 && (d->m_note[i - 1] > note || (d->m_priority == 1 && d->m_note[i - 1] == note))) {
      d->m_note[i] = d->m_note[i - 1];
      --i;
    }
    d->m_note[i] = note;
    return;
  }
  for (int32_t i = 0; i < 16; ++i) {
    if (d->m_note[i] == note) return;
  }
  if (d->m_priority == 0 && note > d->m_note[0]) d->m_note[0] = note;
  else if (d->m_priority == 1 && note < d->m_note[15]) d->m_note[15] = note;
  for (int32_t i = 1; i < 16; ++i) {
    for (int32_t j = i; j > 0 && d->m_note[j - 1] > d->m_note[j]; --j) {
      const int32_t t = d->m_note[j];
      d->m_note[j] = d->m_note[j - 1];
      d->m_note[j - 1] = t;
    }
  }
}

/* Voice 0's note from the stack starts or ends; m_sound keeps the note
 * sounding, whichever priority built the stack. */
static void mono_start(le_analog* d, int32_t note, int32_t vel, uint8_t flags) {
  slot_push(d, 0, EV_ON, note, vel, flags);
  d->m_sound = note;
}

static void mono_stop(le_analog* d, int32_t note, int32_t vel) {
  slot_push(d, 0, EV_OFF, note, vel, 0);
  if (d->m_sound == note) d->m_sound = -1;
}

static void mono_on(le_analog* d, int32_t note, int32_t vel, uint8_t flags) {
  if (d->m_priority == 2) {
    if (d->m_active[d->m_cur]) mono_stop(d, d->m_note[d->m_cur], 64);
    d->m_cur = (d->m_cur + 1) & 15;
    d->m_active[d->m_cur] = 1;
    d->m_note[d->m_cur] = note;
    mono_start(d, note, vel, flags & 1);
    d->m_vel = vel;
    strike(d, 0);
    return;
  }
  const int32_t old = d->m_count > 0 ? d->m_note[mono_top(d)] : -1;
  const int32_t was = d->m_count;
  mono_insert(d, note);
  const int32_t top = d->m_note[mono_top(d)];
  if (was == 0) {
    mono_start(d, top, vel, flags & 1);
    strike(d, 0);
  } else if (top != old) {
    mono_stop(d, old, 64);
    mono_start(d, top, vel, flags & 1);
    strike(d, 0);
  }
  d->m_vel = vel;
}

static void mono_off(le_analog* d, int32_t note, int32_t vel) {
  if (d->m_priority == 2) {
    if (d->m_active[d->m_cur] && d->m_note[d->m_cur] == note) {
      mono_stop(d, note, vel);
      d->m_active[d->m_cur] = 0;
      for (int32_t k = 1; k < 16; ++k) {
        const int32_t i = (d->m_cur - k) & 15;
        if (d->m_active[i]) {
          mono_start(d, d->m_note[i], d->m_vel, 0);
          d->m_cur = i;
          strike(d, 0);
          break;
        }
      }
    } else {
      for (int32_t i = 0; i < 16; ++i) {
        if (d->m_active[i] && d->m_note[i] == note) d->m_active[i] = 0;
      }
    }
    return;
  }
  if (d->m_count == 0) return;
  const int32_t top = d->m_note[mono_top(d)];
  if (top == note) mono_stop(d, note, 64);
  int32_t k = 0;
  for (int32_t i = 0; i < d->m_count; ++i) {
    if (d->m_note[i] != note) d->m_note[k++] = d->m_note[i];
  }
  d->m_count = k;
  if (top == note && k > 0) {
    mono_start(d, d->m_note[mono_top(d)], d->m_vel, 0);
    strike(d, 0);
  }
}

/* The allocator, an event at a time (the cleaner's output). */
static void alloc_event(le_analog* d, const le_analog_ev* e) {
  const int32_t P = d->a_poly < 128 ? d->a_poly : 128;
  if (e->kind == EV_ON) {
    if (P == 1) {
      mono_on(d, e->note, e->value, e->flags);
      return;
    }
    const int32_t s = slot_find(d, e->note);
    if (d->s_on[s] || d->s_sus[s]) slot_release(d, s, 0);
    slot_push(d, s, EV_ON, e->note, e->value, e->flags & 1);
    d->s_on[s] = 1;
    d->s_sus[s] = 0;
    d->s_note[s] = e->note;
    d->s_stamp[s] = d->stamp++;
    d->busy += 1;
    strike(d, s);
  } else if (e->kind == EV_OFF) {
    if (P == 1) {
      mono_off(d, e->note, e->value);
      return;
    }
    for (int32_t s = 0; s < P; ++s) {
      if (d->s_note[s] != e->note || !(d->s_on[s] || d->s_sus[s])) continue;
      if (!(e->flags & 1)) {
        slot_release(d, s, e->value);
      } else if (d->s_on[s]) {
        d->s_on[s] = 0;
        d->s_sus[s] = 1;
        d->s_stamp[s] = d->stamp++;
      }
    }
  } else {
    for (int32_t s = 0; s < P && s < LE_ANALOG_VOICES; ++s) {
      le_analog_queue* q = &d->slot_q[s];
      if (make_room(q->ev, &q->n, LE_ANALOG_EVENTS, e->kind)) q->ev[q->n++] = *e;
    }
  }
}

/* The cleaner: a key struck again sends its off first, and the sustain
 * pedal holds released keys. */
static void clean_event(le_analog* d, const le_analog_ev* e) {
  if (e->kind == EV_OFF) {
    const int32_t k = e->note;
    if (!d->c_sustain && d->c_held[k]) {
      d->c_held[k] = d->c_sounding[k] = 0;
      alloc_event(d, e);
    } else if (d->c_sustain) {
      d->c_held[k] = 0;
    }
  } else if (e->kind == EV_ON) {
    const int32_t k = e->note;
    if (d->c_held[k] || d->c_sounding[k]) {
      const le_analog_ev off = {e->at, EV_OFF, e->note, 64, 1, 0.0f};
      alloc_event(d, &off);
    }
    le_analog_ev on = *e;
    if (d->c_sustain) on.flags |= 1;
    alloc_event(d, &on);
    d->c_held[k] = d->c_sounding[k] = 1;
  } else if (e->kind == EV_SUSTAIN) {
    const int on = e->value >= 64;
    if (!on && d->c_sustain) {
      for (int32_t k = 0; k < 128; ++k) {
        if (!d->c_sounding[k] || d->c_held[k]) continue;
        const le_analog_ev off = {e->at, EV_OFF, (uint8_t)k, 64, 0, 0.0f};
        d->c_sounding[k] = 0;
        alloc_event(d, &off);
      }
    }
    d->c_sustain = (uint8_t)on;
  } else {
    alloc_event(d, e);
  }
}

/* ---- the unison orchestration ---- */

static void orchestrate(le_analog* d) {
  const int32_t N = LE_ANALOG_VOICES;
  if (d->o_dirty) {
    const int32_t P = d->o_poly >= 1.0f ? (int32_t)fminf(d->o_poly, (float)N) : 1;
    const int32_t U = d->o_unison >= 1.0f ? (int32_t)fminf(d->o_unison, (float)N) : 1;
    if (P == 1) d->groups = 1, d->copies = U < N ? U : N;
    else if (U < P) d->groups = P / U, d->copies = U;
    else d->groups = 1, d->copies = P;
    /* Segno: no more unison copies than the voice limit, a count that
     * divides the voices (1, 2 or 4) */
    while (d->copies > d->voice_limit) d->copies /= 2;
    d->o_dirty = 0;
  }
  if (d->groups != d->a_poly) {
    d->a_poly = d->groups;
    d->notes_off = 1;
  }
  if (d->copies != d->u_copies) {
    d->u_copies = d->copies;
    d->u_flush = 1;
  }
  const int32_t C = d->copies, S = N / C;
  static const float kFactor[8] = {0.0f, 1.0f, -1.0f, 2.0f, -2.0f, 4.0f, -4.0f, 8.0f};
  for (int32_t j = 0; j < C; ++j) {
    for (int32_t i = 0; i < S; ++i) d->voices[j * S + i].det_factor = j < 8 ? kFactor[j] : 0.0f;
  }
}

/* The allocator's all-notes-off (a new voice count or priority). */
static void notes_off(le_analog* d) {
  for (int32_t s = 0; s < 128; ++s) {
    if (!d->s_on[s] && !d->s_sus[s]) continue;
    slot_push(d, s, EV_OFF, d->s_note[s], 64, d->s_sus[s]);
    d->s_on[s] = d->s_sus[s] = 0;
    d->s_stamp[s] = d->stamp++;
    d->busy -= 1;
  }
  /* Segno: the note sounding gets its off, whatever the priority that
   * built the stack (a Priority change takes effect before this runs);
   * Live sends the off for the stack's current entry, which a High or Low
   * stack leaves stale once a lower key is let go, and the note then
   * sounds until the next key */
  if (d->m_sound >= 0) mono_stop(d, d->m_sound, 64);
  memset(d->m_active, 0, sizeof(d->m_active));
  d->m_cur = d->m_count = 0;
  if (d->busy < 0) d->busy = 0;
}

/* The unison: slot i's events to its copies i + j (32 / C), copy j
 * delayed by j times the unison delay. */
static void unison_route(le_analog* d) {
  const int32_t C = d->copies, S = LE_ANALOG_VOICES / C;
  if (d->u_flush) {
    for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
      le_analog_queue* q = &d->voices[v].q;
      int32_t k = 0;
      for (int32_t i = 0; i < q->n; ++i) {
        if (q->ev[i].kind == EV_ON) continue;
        q->ev[k] = q->ev[i];
        q->ev[k].at = 0;
        k++;
      }
      q->n = k;
      if (d->u_active[v]) {
        queue_push(q, (le_analog_ev){0, EV_OFF, (uint8_t)d->u_note[v], 64, 0, 0.0f});
        d->u_active[v] = 0;
      }
    }
    d->u_flush = 0;
  }
  const int32_t step = (int32_t)fmaxf((float)d->sample_rate * d->o_delay, 0.0f);
  for (int32_t i = 0; i < S; ++i) {
    const le_analog_queue* in = &d->slot_q[i];
    for (int32_t e = 0; e < in->n; ++e) {
      for (int32_t j = 0; j < C; ++j) {
        const int32_t v = i + j * S;
        le_analog_ev ev = in->ev[e];
        ev.at += j * step;
        queue_push(&d->voices[v].q, ev);
        if (ev.kind == EV_ON) {
          d->u_active[v] = 1;
          d->u_note[v] = ev.note;
        } else if (ev.kind == EV_OFF && d->u_note[v] == ev.note) {
          d->u_active[v] = 0;
        }
      }
    }
  }
  for (int32_t i = 0; i < S; ++i) {
    if (!d->voices[i].active || C <= 1) continue;
    for (int32_t j = 1; j < C; ++j) activate(d, i + j * S);
  }
}

/* ---- one block ---- */


static void router_run(const le_analog_ctl* p, int32_t n, const float* l1, const float* l2, const float* mm,
                       float out[12][LE_ANALOG_BLOCK_MAX]) {
  /* outputs 1..12: osc 1, 2 pitch; pw; cutoff; Q; volume; pan (chain 1 then
   * 2 for each); chain 1 hears LFO 1, chain 2 LFO 2; mm: the matrix's
   * amount inputs per output */
  static const float kMax[6] = {4.0f, 1.0f, 4.0f, 4.0f, 1.0f, 1.0f};
  for (int32_t dst = 0; dst < 6; ++dst) {
    for (int32_t c = 0; c < 2; ++c) {
      const float A = c == 0 ? fmaf(kMax[dst], mm[dst * 2], p->lfo_amt[0][dst]) : fmaf(kMax[dst], 0.0f, 0.0f);
      const float B = c == 1 ? fmaf(kMax[dst], mm[dst * 2 + 1], p->lfo_amt[1][dst]) : fmaf(kMax[dst], 0.0f, 0.0f);
      float* o = out[dst * 2 + c];
      for (int32_t j = 0; j < n; ++j) o[j] = fmaf(l2[j], B, l1[j] * A);
    }
  }
}

static void voice_reset(le_analog* d, le_analog_voice* V) {
  const float sr = (float)d->sample_rate;
  osc_reset(&V->osc[0], sr);
  osc_reset(&V->osc[1], sr);
  route_reset(&V->route[0]);
  route_reset(&V->route[1]);
  env_reset(&V->fenv[0]);
  filter_reset(&V->filt[0]);
  ramp_snap(&V->link);
  env_reset(&V->fenv[1]);
  filter_reset(&V->filt[1]);
  amp_reset(&V->amp[0]);
  amp_reset(&V->amp[1]);
}

static void voice_run(le_analog* d, int32_t vi, av_cv cv, const float* clock, le_analog_bufs* b, float* L, float* R) {
  le_analog_voice* V = &d->voices[vi];
  const le_analog_ctl* p = &d->ctl;
  const float sr = (float)d->sample_rate;
  const int32_t n = d->block;
  /* the modulation matrix: each destination's pressure (and slide)
   * amount times its source, and their sum */
  float mm[93];
  mm[0] = 0.0f;
  for (int32_t k = 0; k < 46; ++k) {
    mm[1 + k] = fmaf(p->mm_amt[1][k], d->slide, p->mm_amt[0][k] * cv.pressure);
    mm[47 + k] = p->mm_amt[0][k] + p->mm_amt[1][k];
  }
  /* keyboard, unison detune, glide, vibrato */
  const float k2 = keyboard(V, p, cv);
  {
    /* the matrix's unison detune, on its own Exp(0.001, 1) */
    const float m3 = mm[3] * 127.0f;
    if (m3 != V->dmod_m) {
      V->dmod_m = m3;
      V->dmod = c_expz(curve(0.001f, 1.0f), m3);
    }
  }
  const float amount = d->o_detune + V->dmod;
  const float u = fmaf(V->det_factor, amount, k2);
  glide_run(V, p, sr, n, u, cv.gate, b->key);
  vibrato_run(V, p, sr, d->cc1, n, cv.gate, b->key, mm[1], mm[2], b->pitch);
  /* the LFOs and their router */
  for (int32_t c = 0; c < 2; ++c) {
    le_analog_lfo* l = &V->lfo[c];
    if (vi != 0) l->master_set = 1;
    lfo_run(l, vi != 0 ? &d->voices[0].lfo[c] : NULL, n, cv.trig, clock, mm[c == 0 ? 26 : 46], sr, b->lfo[c]);
  }
  {
    const float rm[12] = {mm[8], mm[28], mm[11], mm[31], mm[17], mm[37], mm[20], mm[40], mm[23], mm[43], mm[25], mm[45]};
    router_run(p, n, b->lfo[0], b->lfo[1], rm, b->rt);
  }
  /* noise and the oscillators, into the two filters' mixes */
  noise_run(V, p->noise_on, mm[6], sr, n, b->noise);
  route_run(&V->noise_route, n, b->noise, mm[4], mm[50], mm[5], b->nr[0], b->nr[1]);
  for (int32_t c = 0; c < 2; ++c) {
    const int32_t o = c * 20;
    const av_osc_mod om = {mm[7 + o], mm[10 + o], mm[9 + o], mm[12 + o], mm[13 + o]};
    osc_run(&V->osc[c], d->blit, sr, n, cv.trig, b->pitch, b->rt[c], b->rt[2 + c], om, &V->rng, b->osc);
    route_run(&V->route[c], n, b->osc, mm[14 + o], mm[60 + o], mm[15 + o], b->route[c][0], b->route[c][1]);
  }
  for (int32_t c = 0; c < 2; ++c) {
    for (int32_t j = 0; j < n; ++j) {
      float x = b->route[0][c][j] + TINY;
      x = x + b->route[1][c][j];
      x = x + b->nr[c][j];
      if (c == 1) x = x + b->link[j];
      b->pre[j] = x;
    }
    env_run(&V->fenv[c], n, cv.gate, cv.vel, cv.trig, sr, b->fenv, NULL);
    const int32_t o = c * 20;
    const float* env_c = d->shared_on[c] ? d->shared_env[c] : b->fenv;
    const av_filter_in in = {b->pre, b->pitch, b->rt[4 + c], env_c, b->rt[6 + c], b->fenv,
                             mm[16 + o], 0.0f, mm[18 + o], mm[19 + o], 0.0f, mm[21 + o]};
    filter_run(&V->filt[c], c == 1 ? &V->filt[0] : NULL, in, sr, n, b->filt[c]);
    if (c == 0) {
      for (int32_t j = 0; j < n; ++j) {
        ramp_tick(&V->link);
        b->link[j] = fmaf(V->link.cur, b->filt[0][j], TINY);
      }
    }
  }
  /* Segno's voice budget: a voice fading out (or back in) is heard
   * through its fade's gain */
  const int fading = V->fade_dir != 0;
  float fg[LE_ANALOG_BLOCK_MAX];
  if (fading) {
    const int32_t len = LE_ANALOG_FADE_BLOCKS * n;
    for (int32_t j = 0; j < n; ++j) {
      V->fade_left += V->fade_dir;
      if (V->fade_left < 0) V->fade_left = 0;
      if (V->fade_left > len) V->fade_left = len;
      fg[j] = (float)V->fade_left / (float)len;
    }
    if (V->fade_dir > 0 && V->fade_left == len) V->fade_dir = 0;
  }
  for (int32_t c = 0; c < 2; ++c) {
    const int32_t o = c * 20;
    env_run(&V->aenv[c], n, cv.gate, cv.vel, cv.trig, sr, NULL, b->aenv);
    amp_run(&V->amp[c], n, b->filt[c], b->key, b->aenv, b->rt[8 + c], b->rt[10 + c], mm[22 + o], mm[68 + o],
            mm[24 + o], b->l, b->r);
    if (fading) {
      for (int32_t j = 0; j < n; ++j) L[j] = L[j] + b->l[j] * fg[j];
      for (int32_t j = 0; j < n; ++j) R[j] = R[j] + b->r[j] * fg[j];
      continue;
    }
    for (int32_t j = 0; j < n; ++j) L[j] = L[j] + b->l[j];
    for (int32_t j = 0; j < n; ++j) R[j] = R[j] + b->r[j];
  }
}

/* ---- Segno's voice budget: a note faded with its unison copies ---- */

/* Slot v's note fades out, with its unison copies: their queued events
 * (a delayed copy's) go, the allocator frees the slot, a mono stack
 * empties. Returns the voices it fades. */
static int32_t fade_group(le_analog* d, int32_t v) {
  const int32_t C = d->copies > 0 ? d->copies : 1, S = LE_ANALOG_VOICES / C, s = v % S;
  int32_t n = 0;
  for (int32_t w = s; w < LE_ANALOG_VOICES; w += S) {
    le_analog_voice* V = &d->voices[w];
    V->q.n = 0;
    d->u_active[w] = 0;
    if (!V->active || V->fade_dir < 0) continue;
    if (V->fade_dir == 0) V->fade_left = LE_ANALOG_FADE_BLOCKS * d->block;
    V->fade_dir = -1;
    n++;
  }
  if (d->a_poly <= 1) {
    memset(d->m_active, 0, sizeof(d->m_active));
    d->m_cur = d->m_count = 0;
    d->m_sound = -1;
  } else if (d->s_on[s] || d->s_sus[s]) {
    d->s_on[s] = d->s_sus[s] = 0;
    d->s_stamp[s] = d->stamp++;
    d->busy -= 1;
  }
  return n;
}

/* A fading voice given a new note fades back in, as a new start. */
static void fade_restrike(le_analog* d, int32_t v) {
  le_analog_voice* V = &d->voices[v];
  for (int32_t i = 0; i < V->q.n && V->q.ev[i].at < d->block; ++i) {
    if (V->q.ev[i].kind != EV_ON) continue;
    V->fade_dir = 1;
    d->v_start[v] = next_start(d);
    return;
  }
}

/* A voice whose fade has ended stops, silent and reset; its queue keeps
 * what a new note sent it. */
static void fade_end(le_analog* d, le_analog_voice* V) {
  V->active = 0;
  if (d->count > 0) d->count -= 1;
  V->idle = 0;
  V->held = 0;
  V->fade_dir = 0;
  for (int32_t c = 0; c < 2; ++c) {
    env_reset(&V->aenv[c]);
    env_reset(&V->fenv[c]);
  }
  voice_reset(d, V);
}

/* The voices fading out. */
static int32_t faded(const le_analog* d) {
  int32_t n = 0;
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) n += d->voices[v].active && d->voices[v].fade_dir < 0;
  return n;
}

static float soft_clip(float x) {
  float y = x;
  if ((double)x < -0.7) {
    const float t = x * 0x1.1c71c8p+0f + -0x1.c71c70p-3f;
    y = -1.0f - 0x1.333334p-2f / ((t * t) * t);
  } else if ((double)x > 0.7) {
    const float t = x * 0x1.1c71c8p+0f + 0x1.c71c70p-3f;
    y = 1.0f - 0x1.333334p-2f / ((t * t) * t);
  }
  return fabs((double)y) > 1e-9 ? y : 0.0f;
}

static void block(le_analog* d) {
  const int32_t n = d->block;
  const float sr = (float)d->sample_rate;
  le_analog_bufs* b = &d->bufs;
  const int busy_before = d->count != 0 || d->voices[d->rr].pending > 0;
  /* the shared filter envelopes (poly, legato): every voice's filter
   * follows one envelope driven by all the gates */
  for (int32_t c = 0; c < 2; ++c) d->shared_on[c] = d->o_poly > 1.0f && d->voices[0].fenv[c].legato >= 1;
  /* the transport's 240-a-beat clock */
  float clock[LE_ANALOG_BLOCK_MAX];
  {
    const float H = (sr * 30.0f) / (d->bpm * 240.0f);
    for (int32_t j = 0; j < n; ++j) {
      const float c = d->clk_cnt + 1.0f;
      if (c <= H) {
        d->clk_cnt = c;
      } else {
        d->clk_cnt = c - H;
        d->clk_lvl = d->clk_lvl != 1.0f ? 1.0f : 0.0f;
      }
      clock[j] = d->clk_lvl;
    }
  }
  orchestrate(d);
  for (int32_t s = 0; s < LE_ANALOG_VOICES; ++s) d->slot_q[s].n = 0;
  if (d->notes_off) {
    d->notes_off = 0;
    notes_off(d);
  }
  for (int32_t i = 0; i < d->input_n; ++i) {
    if (d->input[i].kind == EV_MOD) {
      d->cc1 = (float)d->input[i].value;
      continue;
    }
    d->ev_at = d->input[i].at; /* the allocator's events keep the key's time */
    clean_event(d, &d->input[i]);
  }
  d->input_n = 0;
  unison_route(d);
  av_cv cv[LE_ANALOG_VOICES];
  float gates = 0.0f;
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
    if (d->voices[v].fade_dir < 0) fade_restrike(d, v);
    cv[v] = voice_cv(&d->voices[v], n, d->bend_range);
    gates = v == 0 ? cv[v].gate + TINY : gates + cv[v].gate;
  }
  if (d->count != 0) {
    for (int32_t c = 0; c < 2; ++c) {
      le_analog_env* e = &d->shared[c];
      /* driven by the sum of the gates, at velocity 0.5, its own legato
       * smoothing of the gate */
      e->seg[ENV_SUSTAIN].skip = (e->loop != 1 && e->loop != 2) && e->free_run == 0;
      if (e->on > 0) {
        for (int32_t j = 0; j < n; ++j) {
          float g = gates;
          if (e->legato >= 1) {
            g = fminf(d->shared_acc[c] + gates, 1.0f);
            const float a = g * 0x1.e66666p-1f;
            d->shared_acc[c] = a < 0.1f ? 0.0f : a;
          }
          d->shared_env[c][j] = env_tick(e, g > 0.1f, 0.5f + -0.5f, 0.5f + -0.5f, sr);
        }
      } else {
        for (int32_t j = 0; j < n; ++j) d->shared_env[c][j] = 0.0f;
      }
    }
  }
  float L[LE_ANALOG_BLOCK_MAX], R[LE_ANALOG_BLOCK_MAX];
  for (int32_t j = 0; j < n; ++j) L[j] = R[j] = 0.0f;
  const int32_t idle_max = (int32_t)(sr * 0x1.99999ap-4f);
  for (int32_t c = 0; c < 2; ++c) {
    if (!d->lfo_resync_all[c]) continue;
    d->lfo_resync_all[c] = 0;
    for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) d->voices[v].lfo[c].resync = 1;
  }
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
    le_analog_voice* V = &d->voices[v];
    if (!V->active) {
      if (v == d->rr && V->pending > 0) {
        voice_reset(d, V);
        V->pending = 0;
      }
      V->was_active = 0;
      if (v == 0) {
        for (int32_t c = 0; c < 2; ++c) {
          lfo_run(&V->lfo[c], NULL, n, cv[0].trig, clock, 0.0f, sr, b->lfo[c]);
        }
      }
      continue;
    }
    if (v != 0 && !V->was_active) {
      for (int32_t c = 0; c < 2; ++c) {
        le_analog_lfo* l = &V->lfo[c];
        if (l->reset_on_gate < 1 && l->master_set) l->copy_pending = 1, l->resync = 1;
      }
    }
    V->was_active = 1;
    voice_run(d, v, cv[v], clock, b, L, R);
    if (V->fade_dir < 0 && V->fade_left == 0) {
      fade_end(d, V);
    } else if (env_idle(&V->aenv[0]) && env_idle(&V->aenv[1]) && !(v == d->rr && V->pending > 0)) {
      V->idle += n;
      if (V->idle > idle_max) {
        V->active = 0;
        if (d->count > 0) d->count -= 1;
        V->idle = 0;
        V->fade_dir = 0;
      }
    }
    if (V->pending > 0) V->pending = V->pending - n > 0 ? V->pending - n : 0;
  }
  d->rr = (d->rr + 1) & (LE_ANALOG_VOICES - 1);
  /* the output: Volume, then a quarter, the stereo out's clip, times 4 */
  if (d->count != 0) {
    d->tail_active = 1;
    d->tail_count = d->sample_rate;
  }
  if (d->tail_active) {
    for (int32_t c = 0; c < 2; ++c) {
      const float* in = c == 0 ? L : R;
      float* o = c == 0 ? d->out_l : d->out_r;
      for (int32_t j = 0; j < n; ++j) {
        ramp_tick(&d->vol[c]);
        o[j] = fmaf(d->vol[c].cur, in[j], TINY) * 0.25f;
      }
    }
    if (d->count == 0) {
      /* the level detector, over the left block and then the right */
      for (int32_t c = 0; c < 2; ++c) {
        const float* o = c == 0 ? d->out_l : d->out_r;
        for (int32_t j = 0; j < n; ++j) {
          d->tail_env = fmaf(d->tail_env, 0x1.e66666p-1f, o[j] * 0x1.99999ap-5f);
          if (fabsf(d->tail_env) >= 0x1.4f8b58p-17f) {
            d->tail_active = 1;
            d->tail_count = d->sample_rate;
            break;
          }
          if (d->tail_count < 1) d->tail_active = 0;
          else d->tail_count -= 1;
        }
      }
    }
  }
  for (int32_t j = 0; j < n; ++j) {
    d->blk_l[j] = soft_clip(d->out_l[j]) * 4.0f;
    d->blk_r[j] = soft_clip(d->out_r[j]) * 4.0f;
  }
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) queue_advance(&d->voices[v].q, n);
  const int busy_after = d->count != 0 || d->voices[d->rr].pending > 0;
  d->can_stop = !(busy_before || busy_after);
}

/* ---- set up ---- */

static void voice_init(le_analog_voice* V, int32_t v, float sr) {
  memset(V, 0, sizeof(*V));
  V->note = 60;
  V->rng = 0x2545f491u ^ (uint32_t)(v + 1) * 2654435761u;
  for (int32_t c = 0; c < 2; ++c) {
    lfo_init(&V->lfo[c], 0x9e3779b9u * (uint32_t)(2 * v + c + 1), sr);
    V->lfo[c].on = c == 0;
    osc_init(&V->osc[c], sr);
    V->osc[c].on = c == 0;
    V->osc[c].wave = 1;
    V->osc[c].k1 = 1.0f;
    osc_select(&V->osc[c]);
    route_init(&V->route[c], 0.648387f, c == 0 ? 0.0f : 1.0f);
    filter_init(&V->filt[c], c == 0, sr);
    env_init(&V->fenv[c], c == 0, sr);
    env_init(&V->aenv[c], c == 0, sr);
    amp_init(&V->amp[c], c == 0, sr);
  }
  route_init(&V->noise_route, 0.108083f, 0.5f);
  ramp_init(&V->noise_cut, 22000.0f, 40);
  ramp_init(&V->link, 0.0f, 250);
  V->vib_stage = 2;
  V->vib_rf = 1.0f;
  V->pg_d = 1.0f;
  V->pg_cnt = 1000;
  V->pending = 2048;
}

/* A new instance's state, on a zeroed record. */
static void setup(le_analog* d, int32_t sample_rate) {
  const float sr = (float)sample_rate;
  d->sample_rate = sample_rate;
  d->block = (int32_t)fmaf(sr, 0x1.0624dep-10f, 0.5f);
  if (d->block < 1) d->block = 1;
  if (d->block > LE_ANALOG_BLOCK_MAX) d->block = LE_ANALOG_BLOCK_MAX;
  d->bpm = 120.0f;
  d->voice_limit = LE_ANALOG_VOICES;
  d->rng = 0x2545f491u;
  blit_init(d->blit);
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) voice_init(&d->voices[v], v, sr);
  for (int32_t c = 0; c < 2; ++c) env_init(&d->shared[c], c == 0, sr);
  for (int32_t p = 0; p < LE_ANALOG_PARAMS; ++p) d->values[p] = param_def(p).def;
  le_analog_ctl* p = &d->ctl;
  p->stretch = 1.0f;
  p->glide_prop_cst = 1;
  p->glide_t = 0.19637f;
  p->vib_rate = 5.00984f;
  p->vib_amount = 0.01f;
  p->vib_wheel = 0.01f;
  p->vib_delay = p->vib_fade = 0.2f;
  d->o_poly = 16.0f;
  d->o_unison = 1.0f;
  d->o_dirty = 1;
  d->a_poly = 8;
  d->m_priority = 2;
  d->m_sound = -1;
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
    le_analog_voice* V = &d->voices[v];
    V->dmod = 0.0f;
    V->dmod_m = -1.0f;
    glide_coef(V, p, sr);
  }
  /* the output stage starts awake, for a second */
  d->tail_active = 1;
  d->tail_count = sample_rate;
  ramp_init(&d->vol[0], 0.5f, 250);
  ramp_init(&d->vol[1], 0.5f, 250);
  for (int32_t c = 0; c < 2; ++c) {
    for (int32_t k = 0; k < 4; ++k) d->f_sign[c][k] = 1.0f;
  }
  /* the engine resets every module after loading its patch */
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
    le_analog_voice* V = &d->voices[v];
    voice_reset(d, V);
    for (int32_t c = 0; c < 2; ++c) lfo_reset(&V->lfo[c], sr);
    noise_reset(V, sr);
  }
  for (int32_t c = 0; c < 2; ++c) d->lfo_resync_all[c] = 1;
}

int32_t le_analog_init(le_analog* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  memset(d, 0, sizeof(*d));
  setup(d, sample_rate);
  return 0;
}

/* A preset load after a cut: a new instance, as a load makes one. The
 * engine's start counter, the voice limit, the voices stolen, a cut's fade
 * still playing, and the keys, pedal and events that came since the cut
 * carry over (Segno's). */
static void restart(le_analog* d) {
  uint64_t* clock = d->start_clock;
  const int32_t rate = d->sample_rate, limit = d->voice_limit;
  const uint32_t stolen = d->stolen;
  const int32_t keys_n = d->keys_n, sustain_n = d->sustain_n, input_n = d->input_n;
  le_analog_key keys[LE_ANALOG_HELD_MAX];
  uint32_t sustain[LE_ANALOG_SUSTAIN_MAX];
  le_analog_ev input[LE_ANALOG_INPUT];
  memcpy(keys, d->keys, sizeof(keys));
  memcpy(sustain, d->sustain, sizeof(sustain));
  memcpy(input, d->input, sizeof(input));
  memset(d, 0, offsetof(le_analog, cut_l));
  setup(d, rate);
  d->start_clock = clock;
  d->voice_limit = limit;
  d->stolen = stolen;
  memcpy(d->keys, keys, sizeof(keys));
  memcpy(d->sustain, sustain, sizeof(sustain));
  memcpy(d->input, input, sizeof(input));
  d->keys_n = keys_n;
  d->sustain_n = sustain_n;
  d->input_n = input_n;
}

void le_analog_set_values(le_analog* d, const float* values) {
  if (d == NULL || values == NULL) return;
  if (d->restart) restart(d);
  float old[LE_ANALOG_PARAMS];
  memcpy(old, d->values, sizeof(old));
  for (int32_t p = 0; p < LE_ANALOG_PARAMS; ++p) d->values[p] = le_analog_clamp(p, values[p]);
  /* The parameters go to the engine in their order: each one that
   * changes, and all of them at a load, twice: the engine rebuilds itself
   * for the output's sample rate and takes its stored values again, so a
   * Waveform set the second time finds the preset's pulse width */
  for (int32_t pass = 0; pass < (d->loaded ? 1 : 2); ++pass) {
    if (pass == 1) {
      /* the rebuilt oscillators load their saved Sub/Sync value first (as
       * text), which sets the sync ratio's ramp toward its whole knob step */
      for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
        for (int32_t c = 0; c < 2; ++c) {
          le_analog_osc* o = &d->voices[v].osc[c];
          ramp_init(&o->rr, 1.0f, 100);
          ramp_to(&o->rr, c_exp_step(curve(1.0f, 20.0f), knob_index(av_text(o->sub), 0.01f, 1.0f)));
          env_rebuild(&d->voices[v].fenv[c], (float)d->sample_rate);
          env_rebuild(&d->voices[v].aenv[c], (float)d->sample_rate);
        }
      }
      for (int32_t c = 0; c < 2; ++c) env_rebuild(&d->shared[c], (float)d->sample_rate);
    }
    d->reload = pass == 1;
    for (int32_t i = 0; i < 203; ++i) {
      const float v = live_value(d->values, i);
      if (d->loaded && v == live_value(old, i)) continue;
      send(d, i, v);
    }
    d->reload = 0;
  }
  if (!d->loaded) {
    /* Live resets every idle voice (one a block, as the round robin
     * reaches it) before a note can follow a load; Segno resets them all
     * at once */
    for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) voice_reset(d, &d->voices[v]);
  }
  d->loaded = 1;
}

void le_analog_set_tempo(le_analog* d, float bpm) {
  if (d != NULL && bpm > 0.0f && bpm == bpm) d->bpm = bpm;
}

/* ---- the keys ---- */

/* An origin's keys, in the order they were struck: a chord's notes share
 * one origin. A note-on that is not a chord's later note releases the
 * keys its origin holds first. Segno: with every key tracked, a new key
 * is refused, since its note-off could not find it. */
int32_t le_analog_note_on(le_analog* d, uint32_t origin, int32_t note, float velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  if (!chord) le_analog_note_off(d, origin);
  if (d->keys_n >= LE_ANALOG_HELD_MAX) return -1;
  d->keys[d->keys_n++] = (le_analog_key){origin, note};
  input_push(d, EV_ON, note, (int32_t)velocity, 0.0f);
  return 0;
}

/* Every key of the origin lets go. Segno: a chord's keys go in the order
 * that leaves the mono note sounding for last (High: lowest first, Low:
 * highest first, Last: as struck), so no other note of the chord strikes
 * on the way out. */
void le_analog_note_off(le_analog* d, uint32_t origin) {
  if (d == NULL) return;
  int32_t notes[LE_ANALOG_HELD_MAX], n = 0, k = 0;
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->keys[i].origin == origin) notes[n++] = d->keys[i].note;
    else d->keys[k++] = d->keys[i];
  }
  d->keys_n = k;
  if (d->m_priority < 2) {
    const int32_t sign = d->m_priority == 0 ? 1 : -1;
    for (int32_t i = 1; i < n; ++i) {
      for (int32_t j = i; j > 0 && sign * notes[j - 1] > sign * notes[j]; --j) {
        const int32_t t = notes[j];
        notes[j] = notes[j - 1];
        notes[j - 1] = t;
      }
    }
  }
  for (int32_t i = 0; i < n; ++i) input_push(d, EV_OFF, notes[i], 64, 0.0f);
}

int32_t le_analog_sustain(le_analog* d, uint32_t origin, int on) {
  if (d == NULL) return -1;
  int32_t at = -1;
  for (int32_t i = 0; i < d->sustain_n; ++i) {
    if (d->sustain[i] == origin) at = i;
  }
  if (!on) {
    if (at < 0) return 0;
    d->sustain[at] = d->sustain[--d->sustain_n];
    if (d->sustain_n == 0) input_push(d, EV_SUSTAIN, 0, 0, 0.0f);
    return 0;
  }
  if (at >= 0) return 0;
  if (d->sustain_n >= LE_ANALOG_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  if (d->sustain_n == 1) input_push(d, EV_SUSTAIN, 0, 127, 0.0f);
  return 0;
}

void le_analog_expression(le_analog* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  if (kind == LE_SYNTH_SLIDE) {
    d->slide = le_analog_clampf(value, 0.0f, 1.0f);
  } else if (kind == LE_SYNTH_BEND) {
    /* a 14-bit bend, as the engine scales it */
    int32_t i = (int32_t)lrintf(le_analog_clampf(value, -1.0f, 1.0f) * 8192.0f);
    if (i > 8191) i = 8191;
    input_push(d, EV_BEND, 0, 0, (i >= 0 ? 0x1.0008p-13f : 0x1.0p-13f) * (float)i);
  } else if (kind == LE_SYNTH_MOD) {
    input_push(d, EV_MOD, 0, (int32_t)lrintf(le_analog_clampf(value, 0.0f, 1.0f) * 127.0f), 0.0f);
  } else if (kind == LE_SYNTH_PRESSURE) {
    input_push(d, EV_PRESSURE, 0, 0, (float)lrintf(le_analog_clampf(value, 0.0f, 1.0f) * 127.0f) * C127);
  }
}

void le_analog_release_matching(le_analog* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) le_analog_sustain(d, d->sustain[i], 0);
  }
  for (int32_t i = d->keys_n - 1; i >= 0; --i) {
    if (i < d->keys_n && (d->keys[i].origin & mask) == value) le_analog_note_off(d, d->keys[i].origin);
  }
}

int32_t le_analog_held(const le_analog* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->keys[i].origin == origin) return 1;
  }
  return 0;
}

void le_analog_set_voice_limit(le_analog* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_ANALOG_VOICES ? LE_ANALOG_VOICES : limit;
  d->o_dirty = 1; /* the unison copies it allows, at the next block */
  while (le_analog_active(d) > d->voice_limit) {
    if (!le_analog_fade_oldest(d, 0)) break;
  }
}

void le_analog_share_clock(le_analog* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

/* Whether voice v's note is let go: released, or held on by the sustain
 * pedal (no key holds it). A note's unison copies share its slot; in Mono
 * the note is let go once no key is down or the stack has no note
 * sounding (a Priority change released it). */
static int voice_let_go(const le_analog* d, int32_t v) {
  if (d->a_poly <= 1) return d->m_sound < 0 || d->keys_n == 0;
  const int32_t C = d->copies > 0 ? d->copies : 1, s = v % (LE_ANALOG_VOICES / C);
  if (!d->s_on[s]) return 1;
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->keys[i].note == d->s_note[s]) return 0;
  }
  return 1;
}

/* The voice playing and not fading that started first (only one whose
 * note is let go with `released`), or -1. */
static int32_t oldest_voice(const le_analog* d, int released) {
  int32_t v = -1;
  for (int32_t i = 0; i < LE_ANALOG_VOICES; ++i) {
    if (!d->voices[i].active || d->voices[i].fade_dir < 0) continue;
    if (released && !voice_let_go(d, i)) continue;
    if (v < 0 || d->v_start[i] < d->v_start[v]) v = i;
  }
  return v;
}

uint64_t le_analog_oldest(const le_analog* d, int released) {
  if (d == NULL) return UINT64_MAX;
  const int32_t v = oldest_voice(d, released);
  return v < 0 ? UINT64_MAX : d->v_start[v];
}

int32_t le_analog_fade_oldest(le_analog* d, int released) {
  if (d == NULL || d->count == 0) return 0;
  /* Segno's voice budget: the oldest note fades out with its unison
   * copies */
  const int32_t v = oldest_voice(d, released);
  if (v < 0) return 0;
  const int32_t n = fade_group(d, v);
  d->stolen++;
  return n;
}

/* The voices playing. With none, any event waiting for the next block (a
 * key, the pedal, a bend, pressure or the mod wheel) counts as one, so the
 * engine renders the block that takes it, as Live wakes an idle device
 * for any event: an idle device's queue never fills. */
int32_t le_analog_active(const le_analog* d) {
  if (d == NULL) return 0;
  const int32_t n = d->count - faded(d);
  if (n > 0) return n;
  return d->input_n > 0 ? 1 : 0;
}
int32_t le_analog_fading(const le_analog* d) {
  if (d == NULL) return 0;
  return faded(d) + (d->cut_rd < d->cut_n ? d->cut_voices : 0);
}

int32_t le_analog_voices_added(const le_analog* d, int32_t more, int32_t note, float velocity) {
  (void)note;
  (void)velocity;
  const int32_t each = d->copies > 0 ? d->copies : 1;
  int32_t notes = d->a_poly < d->voice_limit / each ? d->a_poly : d->voice_limit / each;
  if (notes < 1) notes = 1;
  return le_voices_added(le_analog_voices_kept(d) + more, each, notes * each);
}

int32_t le_analog_voices_kept(const le_analog* d) {
  int32_t n = d->count - faded(d);
  for (int32_t i = 0; i < d->input_n; ++i) {
    if (d->input[i].kind == EV_ON) n += d->copies > 0 ? d->copies : 1;
  }
  if (n > LE_ANALOG_VOICES) n = LE_ANALOG_VOICES;
  return n > 0 || le_analog_fading(d) > 0 ? n : le_analog_active(d);
}
int32_t le_analog_buffered(const le_analog* d) { return d == NULL ? 0 : d->avail; }

void le_analog_set_event_offset(le_analog* d, int32_t offset) {
  if (d == NULL) return;
  d->event_at = offset < 0 ? 0 : offset >= d->block ? d->block - 1 : offset;
}
int32_t le_analog_can_stop(const le_analog* d) { return d == NULL ? 1 : d->can_stop; }

/* A cut ends the pitch bend, pressure and mod wheel: the next note plays
 * from their rest. */
static void cut_expression(le_analog* d) {
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) d->voices[v].bend = d->voices[v].pressure = 0.0f;
  d->cc1 = d->slide = 0.0f;
}

/* A cut's end: every voice silent and idle, as after a reset. */
static void cut_end(le_analog* d) {
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
    le_analog_voice* V = &d->voices[v];
    V->active = 0;
    V->idle = 0;
    V->q.n = 0;
    V->held = 0;
    V->fade_dir = 0;
    for (int32_t c = 0; c < 2; ++c) {
      env_reset(&V->aenv[c]);
      env_reset(&V->fenv[c]);
    }
    voice_reset(d, V);
  }
  memset(d->c_held, 0, sizeof(d->c_held));
  memset(d->c_sounding, 0, sizeof(d->c_sounding));
  d->c_sustain = 0;
  memset(d->s_on, 0, sizeof(d->s_on));
  memset(d->s_sus, 0, sizeof(d->s_sus));
  d->busy = 0;
  memset(d->m_active, 0, sizeof(d->m_active));
  d->m_count = 0;
  d->m_sound = -1;
  memset(d->u_active, 0, sizeof(d->u_active));
  d->count = 0;
  cut_expression(d);
}

/* Every voice out (Segno's: Live has no cut). The samples rendered ahead
 * and LE_ANALOG_FADE_BLOCKS more blocks, with no key held, fade to 0 and
 * play over the next render calls (le_analog_fading counts them), on top
 * of an earlier cut's fade still playing; the voices stop at once, so the
 * next note starts on a clean block. A device with nothing sounding
 * renders as it did. Either way the bend, pressure and mod wheel go back
 * to rest (as Drift's and Operator's do), and once the device has had
 * values, the next values load into a new instance unless a voice has
 * started since (le_analog_set_values); a device never given values keeps
 * the rest of its state. */
void le_analog_cut(le_analog* d) {
  if (d == NULL) return;
  d->restart = d->loaded;
  if (d->count == 0 && d->keys_n == 0 && d->sustain_n == 0 && d->input_n == 0) {
    cut_expression(d);
    return;
  }
  d->keys_n = 0;
  d->sustain_n = 0;
  d->input_n = 0;
  const int32_t left = d->cut_n - d->cut_rd;
  memmove(d->cut_l, d->cut_l + d->cut_rd, sizeof(float) * (size_t)left);
  memmove(d->cut_r, d->cut_r + d->cut_rd, sizeof(float) * (size_t)left);
  const int32_t blocks = d->count > 0 ? LE_ANALOG_FADE_BLOCKS : 0;
  const int32_t len = d->avail + blocks * d->block;
  for (int32_t j = left; j < len; ++j) d->cut_l[j] = d->cut_r[j] = 0.0f;
  int32_t pos = 0;
  for (int32_t k = 0; k <= blocks; ++k) {
    if (k > 0) {
      block(d);
      d->avail = d->block;
      d->rd = 0;
    }
    for (int32_t j = 0; j < d->avail; ++j, ++pos) {
      const float g = (float)(len - 1 - pos) / (float)len;
      d->cut_l[pos] += d->blk_l[d->rd + j] * g;
      d->cut_r[pos] += d->blk_r[d->rd + j] * g;
    }
  }
  d->cut_n = len > left ? len : left;
  d->cut_rd = 0;
  d->cut_voices = d->count > 0 ? d->count : 1;
  d->avail = 0;
  d->rd = 0;
  cut_end(d);
}

void le_analog_render(le_analog* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  int32_t pos = 0;
  while (pos < frames) {
    if (d->avail == 0) {
      block(d);
      d->avail = d->block;
      d->rd = 0;
    }
    int32_t k = d->avail < frames - pos ? d->avail : frames - pos;
    memcpy(left + pos, d->blk_l + d->rd, sizeof(float) * (size_t)k);
    memcpy(right + pos, d->blk_r + d->rd, sizeof(float) * (size_t)k);
    if (d->cut_rd < d->cut_n) {
      const int32_t c = d->cut_n - d->cut_rd < k ? d->cut_n - d->cut_rd : k;
      for (int32_t j = 0; j < c; ++j) {
        left[pos + j] += d->cut_l[d->cut_rd + j];
        right[pos + j] += d->cut_r[d->cut_rd + j];
      }
      d->cut_rd += c;
    }
    d->avail -= k;
    d->rd += k;
    pos += k;
  }
}
