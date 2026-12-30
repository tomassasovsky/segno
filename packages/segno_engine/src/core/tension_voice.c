/*
 * tension_voice.c — the Tension device (tension_voice.h).
 *
 * Written from "Tension: behavior" in docs/brainstorm/2026-11-24-ableton-
 * devices-brainstorm-doc.md, which records what Live 12.2.7's Tension engine
 * computes, part by part, with the constants and the order of operations
 * that make the result match Live's sample for sample. Every product of
 * this file is rounded where the engine rounds it, in float or in double as
 * the engine computes it: fmaf() and fma() mark fused multiply-adds,
 * everything else is a plain operation, and the file is compiled without
 * contraction (-ffp-contract=off, and the pragma below) so the compiler
 * adds no fused operations of its own. The generic modules (the keys, the
 * keyboard, glide, vibrato, the LFO, the envelope, the filter, the amp) are
 * Analog's, written as analog_voice.c writes them.
 */
#include "tension_voice.h"

#include <math.h>
#include <pthread.h>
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

#define C127 0x1.020408p-7f    /* 1/127 */
#define TWELFTH 0x1.555556p-4f /* 1/12 */
#define TINY 0x1.e39202p-74f   /* 1e-22, the mixers' offset */
#define TINYD 0x1.e39202p-74   /* the same, widened */
#define G_D 9.8100004196167     /* gravity: 9.81 in float, widened */
#define C4X2 523.24f            /* twice the string's C4 */
#define HOLD 4000               /* samples a released voice may stay under its threshold */

/* The engine's 2^x: the fraction's e^(f ln 2) by a cubic, ln 2 applied in
 * double. Every pitch and every key and velocity scaling goes through it. */
static float tv_exp2(float x) {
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
static float tv_sin(float x) {
  const float a = x * 0x1.860868p+2f;
  const float x2 = x * x;
  float t = x2 * 0x1.e78a82p+6f;
  t = fmaf(fmaf(x2, -0x1.860868p+5f, -0x1.55475cp+6f), x, t);
  return fmaf(t, x2, fmaf(a, x, a));
}

/* The engine calls sinf and cosf each on its own (le_sinf, le_cosf), not
 * the sincos whose results can differ from theirs in the last bit. */

static float clampf(float x, float lo, float hi) { return x > hi ? hi : x < lo ? lo : x; }

/* A value as the engine's saved state brings it back: printed with six
 * significant figures and read again. */
static float round6(float x) {
  if (x == 0.0f || x != x || isinf(x)) return x;
  const double ax = fabs((double)x);
  int32_t k = (int32_t)floor(le_log10(ax));
  /* the decimal exponent, settled exactly */
  if (ax < le_exp10((double)k)) k -= 1;
  else if (ax >= le_exp10((double)(k + 1))) k += 1;
  const int32_t n = 5 - k;
  double r;
  if (n >= 0) {
    const double s = le_exp10((double)n);
    r = rint((double)x * s) / s;
  } else {
    const double s = le_exp10((double)-n);
    r = rint((double)x / s) * s;
  }
  return (float)r;
}

/* ---- the C library's random stream (Park and Miller's minimal standard,
 * the one rand() is on this platform): one per device ---- */

static int32_t tv_rand(uint32_t* s) {
  if (*s == 0) *s = 123459876u; /* a zero state starts over from here */
  const int64_t x = *s;
  const int64_t hi = x / 127773, lo = x % 127773;
  int64_t y = 16807 * lo - 2836 * hi;
  if (y < 0) y += 0x7fffffff;
  *s = (uint32_t)y;
  return (int32_t)y;
}

/* ---- ramps ---- */

static void ramp_init(le_tension_ramp* r, float v, int32_t len) {
  r->cur = r->tgt = v;
  r->step = 0.0f;
  r->cnt = 0;
  r->len = len;
}

static void ramp_to(le_tension_ramp* r, float v) {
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

static void ramp_tick(le_tension_ramp* r) {
  if (r->cnt == 0) return;
  r->cnt -= 1;
  r->cur = r->cnt == 0 ? r->tgt : r->cur + r->step;
}

static void ramp_snap(le_tension_ramp* r) {
  r->cur = r->tgt;
  r->cnt = 0;
}

/* A smoothed parameter taking a value: it ramps only to a new one. */
static void smooth_to(le_tension_ramp* r, float v) {
  if (r->tgt == v) return;
  ramp_to(r, v);
}

/* ---- the knob curves (a knob's 0..127 step m to its value) ---- */

typedef struct tv_curve {
  float lo, range, r, lnr;
} tv_curve;

static tv_curve curve(float lo, float hi) {
  tv_curve c;
  c.lo = lo;
  c.range = hi - lo;
  c.r = hi / lo;
  c.lnr = le_logf(c.r);
  return c;
}

/* lo (hi/lo)^(m/127), at a fractional step */
static float c_exp(tv_curve c, float m) {
  const float t = (le_expf((m * C127) * c.lnr) - 1.0f) / (c.r - 1.0f);
  return fmaf(c.range, t, c.lo);
}

/* the same, exactly 0 at m = 0 */
static float c_expz(tv_curve c, float m) {
  const float t = (le_expf((m * C127) * c.lnr) - 1.0f) / (c.r - 1.0f);
  return t == 0.0f ? 0.0f : fmaf(c.range, t, c.lo);
}

/* the same at a whole step, as the engine's integer set computes it */
static float c_exp_i(tv_curve c, int32_t m) {
  const float t = (le_expf((float)m * (C127 * c.lnr)) - 1.0f) / (c.r - 1.0f);
  return fmaf(c.range, t, c.lo);
}

static float c_expz_i(tv_curve c, int32_t m) {
  const float t = (le_expf((float)m * (C127 * c.lnr)) - 1.0f) / (c.r - 1.0f);
  return t == 0.0f ? 0.0f : fmaf(c.range, t, c.lo);
}

static float c_lin(float lo, float hi, float m) {
  const float u = m >= 0x1.ffffccp+5f && m < 0x1.00001ap+6f ? 0.5f : m * C127;
  return fmaf(hi - lo, u, lo);
}

static float c_lin_i(float lo, float hi, int32_t m) {
  const float u = m == 64 ? 0.5f : (float)m * C127;
  return fmaf(hi - lo, u, lo);
}

static float c_lin_step(float lo, float hi, float v) {
  const float u = (v - lo) / (hi - lo);
  return u > 0.49999f && u < 0.50001f ? 64.0f : (float)(int32_t)fmaf(u, 127.0f, 0x1.99999ap-2f);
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

/* A stored knob value v (0..1) as the engine's step m: 0.5 is 64. */
static float knob_m(float v) {
  v = fmaxf(fminf(v, 1.0f), 0.0f);
  return v <= 0.5f ? v * 128.0f : fmaf(v, 126.0f, 1.0f);
}

/* The integer an int link sends (truncated after its clamp). */
static int32_t clampi(float v, int32_t hi) {
  if (v < 0.0f) v = 0.0f;
  v = fminf((float)hi, v);
  return (int32_t)v;
}

/* ---- parameters (the values a preset holds) ---- */

typedef struct tv_param_def {
  float def, lo, hi;
  int integer;
} tv_param_def;

static tv_param_def param_def(int32_t p) {
  switch (p) {
    case LE_TENSION_POLYPHONY: return (tv_param_def){5.0f, 0.0f, 9.0f, 1};
    case LE_TENSION_BEND_RANGE: return (tv_param_def){2.0f, 0.0f, 12.0f, 1};
    case LE_TENSION_OCTAVE: return (tv_param_def){0.0f, -3.0f, 3.0f, 1};
    case LE_TENSION_TRANSPOSE: return (tv_param_def){0.0f, -12.0f, 12.0f, 1};
    case LE_TENSION_PRIORITY: return (tv_param_def){2.0f, 0.0f, 2.0f, 1};
    case LE_TENSION_EXC_TYPE: return (tv_param_def){1.0f, 0.0f, 3.0f, 1};
    case LE_TENSION_LFO_WAVE: return (tv_param_def){0.0f, 0.0f, 4.0f, 1};
    case LE_TENSION_LFO_SYNC: return (tv_param_def){0.0f, 0.0f, 23.0f, 1};
    case LE_TENSION_FILTER_TYPE: return (tv_param_def){0.0f, 0.0f, 9.0f, 1};
    case LE_TENSION_BODY_TYPE: return (tv_param_def){0.0f, 0.0f, 3.0f, 1};
    case LE_TENSION_BODY_SIZE: return (tv_param_def){2.0f, 0.0f, 4.0f, 1};
    case LE_TENSION_NOTE_BEND_RANGE: return (tv_param_def){48.0f, 0.0f, 48.0f, 1};
    case LE_TENSION_PRESSURE_TARGET1:
    case LE_TENSION_PRESSURE_TARGET2:
    case LE_TENSION_SLIDE_TARGET1:
    case LE_TENSION_SLIDE_TARGET2:
      return (tv_param_def){0.0f, 0.0f, 11.0f, 1};
    /* switches */
    case LE_TENSION_EXC_ON:
    case LE_TENSION_DAMPER_GATED:
    case LE_TENSION_BODY_ON:
      return (tv_param_def){1.0f, 0.0f, 1.0f, 1};
    case LE_TENSION_UNISON_ON:
    case LE_TENSION_UNISON:
    case LE_TENSION_VIBRATO_ON:
    case LE_TENSION_GLIDE_ON:
    case LE_TENSION_GLIDE_PROP:
    case LE_TENSION_GLIDE_LEGATO:
    case LE_TENSION_EXC_POS_ABS:
    case LE_TENSION_DAMPER_POS_ABS:
    case LE_TENSION_PICKUP_ON:
    case LE_TENSION_DAMPER_ON:
    case LE_TENSION_TERM_ON:
    case LE_TENSION_LFO_ON:
    case LE_TENSION_LFO_SYNC_ON:
    case LE_TENSION_FILTER_ON:
    case LE_TENSION_FENV_ON:
      return (tv_param_def){0.0f, 0.0f, 1.0f, 1};
    /* bipolar amounts */
    case LE_TENSION_EXC_POS_KEY:
    case LE_TENSION_EXC_POS_VEL:
    case LE_TENSION_DAMPER_POS_KEY:
    case LE_TENSION_DAMPER_POS_VEL:
    case LE_TENSION_EXC_X_KEY:
    case LE_TENSION_EXC_X_VEL:
    case LE_TENSION_EXC_STIFF_KEY:
    case LE_TENSION_EXC_STIFF_VEL:
    case LE_TENSION_EXC_VEL_KEY:
    case LE_TENSION_EXC_VEL_VEL:
    case LE_TENSION_DAMPER_MASS_KEY:
    case LE_TENSION_DAMPER_STIFF_KEY:
    case LE_TENSION_DAMPER_VEL_KEY:
    case LE_TENSION_STRING_DAMPING_KEY:
    case LE_TENSION_STRING_DECAY_KEY:
    case LE_TENSION_TERM_FINGER_FORCE_KEY:
    case LE_TENSION_TERM_FINGER_FORCE_VEL:
    case LE_TENSION_FILTER_KEY_CUTOFF:
    case LE_TENSION_FILTER_LFO_CUTOFF:
    case LE_TENSION_FILTER_ENV_CUTOFF:
    case LE_TENSION_FILTER_KEY_Q:
    case LE_TENSION_FILTER_LFO_Q:
    case LE_TENSION_FILTER_ENV_Q:
    case LE_TENSION_PRESSURE_AMOUNT1:
    case LE_TENSION_PRESSURE_AMOUNT2:
    case LE_TENSION_SLIDE_AMOUNT1:
    case LE_TENSION_SLIDE_AMOUNT2:
      return (tv_param_def){0.0f, -1.0f, 1.0f, 0};
    /* knobs whose centre is not the default */
    case LE_TENSION_UNISON_DETUNE:
    case LE_TENSION_UNISON_DELAY:
    case LE_TENSION_ERROR:
    case LE_TENSION_VIBRATO_AMOUNT:
    case LE_TENSION_VIBRATO_ERROR:
    case LE_TENSION_VIBRATO_DELAY:
    case LE_TENSION_VIBRATO_FADE:
    case LE_TENSION_LFO_DELAY:
    case LE_TENSION_LFO_FADE:
    case LE_TENSION_STRING_INHARM:
    case LE_TENSION_FENV_ATTACK:
    case LE_TENSION_FENV_ATTACK_VEL:
    case LE_TENSION_FENV_VEL:
      return (tv_param_def){0.0f, 0.0f, 1.0f, 0};
    case LE_TENSION_BODY_LEVEL: return (tv_param_def){0.7048f, 0.0f, 1.0f, 0};
    case LE_TENSION_STRETCH: return (tv_param_def){0.5f, 0.0f, 1.0f, 0}; /* no stretch */
    case LE_TENSION_FILTER_CUTOFF: return (tv_param_def){0.75f, 0.0f, 1.0f, 0};
    case LE_TENSION_FILTER_Q: return (tv_param_def){0.3f, 0.0f, 1.0f, 0};
    case LE_TENSION_FENV_SUSTAIN: return (tv_param_def){1.0f, 0.0f, 1.0f, 0};
    default: return (tv_param_def){0.5f, 0.0f, 1.0f, 0};
  }
}

float le_tension_default(int32_t param) {
  if (param < 0 || param >= LE_TENSION_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_tension_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_TENSION_PARAMS) return 0.0f;
  const tv_param_def p = param_def(param);
  if (value != value) return p.def;
  if (p.integer) value = roundf(value);
  return value < p.lo ? p.lo : value > p.hi ? p.hi : value;
}


/* ---- knobs: a parameter's step and value, as the engine holds them ---- */

enum { K_EXP, K_EXPZ, K_LIN };

typedef struct tv_kdef {
  uint8_t kind, int_m; /* int_m: the module takes the step truncated */
  float lo, hi;
} tv_kdef;

#define KEXP(lo, hi) ((tv_kdef){K_EXP, 1, (lo), (hi)})
#define KEXPZ(lo, hi) ((tv_kdef){K_EXPZ, 1, (lo), (hi)})
#define KLIN(lo, hi) ((tv_kdef){K_LIN, 1, (lo), (hi)})
#define FEXP(lo, hi) ((tv_kdef){K_EXP, 0, (lo), (hi)})
#define FEXPZ(lo, hi) ((tv_kdef){K_EXPZ, 0, (lo), (hi)})
#define FLIN(lo, hi) ((tv_kdef){K_LIN, 0, (lo), (hi)})

/* A float to int as the engine's conversion does it: NaN to 0, saturated. */
static int32_t f2i(float x) {
  if (x != x) return 0;
  if (x >= 2147483647.0f) return 2147483647;
  if (x <= -2147483648.0f) return (-2147483647 - 1);
  return (int32_t)x;
}

static float kdef_value(tv_kdef k, float m) {
  if (k.int_m) {
    const int32_t i = f2i(m);
    switch (k.kind) {
      case K_EXP: return c_exp_i(curve(k.lo, k.hi), i);
      case K_EXPZ: return c_expz_i(curve(k.lo, k.hi), i);
      default: return c_lin_i(k.lo, k.hi, i);
    }
  }
  switch (k.kind) {
    case K_EXP: return c_exp(curve(k.lo, k.hi), m);
    case K_EXPZ: return c_expz(curve(k.lo, k.hi), m);
    default: return c_lin(k.lo, k.hi, m);
  }
}

/* The step the engine's set of a value recomputes. */
static float kdef_step(tv_kdef k, float v) {
  const tv_curve c = curve(k.lo, k.hi);
  switch (k.kind) {
    case K_EXP: {
      const float t = (v - c.lo) / c.range;
      return (float)f2i((le_logf(fmaf(c.r, t, -t) + 1.0f) * 127.0f) / c.lnr + 0x1.99999ap-2f);
    }
    case K_EXPZ: {
      const float t = v == 0.0f ? 0.0f : (v - c.lo) / c.range;
      return (float)f2i((le_logf(fmaf(c.r, t, -t) + 1.0f) * 127.0f) / c.lnr + 0x1.99999ap-2f);
    }
    default: return c_lin_step(k.lo, k.hi, v);
  }
}

/* A step sent: a set with the step already stored changes nothing.
 * Returns 1 when the value changed. */
static int knob_set(le_tension_knob* k, tv_kdef def, float m) {
  if (def.int_m ? f2i(k->m) == f2i(m) : k->m == m) return 0;
  k->m = def.int_m ? (float)f2i(m) : m;
  k->v = kdef_value(def, m);
  return 1;
}

/* A value set (the patch's text, the saved state): the step follows. */
static void knob_text(le_tension_knob* k, tv_kdef def, float v) {
  k->v = v;
  k->m = kdef_step(def, v);
}

/* The saved state's round trip: six figures, then the value set. */
static void knob_reload(le_tension_knob* k, tv_kdef def) { knob_text(k, def, round6(k->v)); }

/* A sign link: -1 for an int 1, else +1. */
static float sign_of(float v) { return f2i(v) == 1 ? -1.0f : 1.0f; }

/* ---- the string's parameters ---- */

#include <stddef.h>

/* Each string knob: its curve and the value the engine's own patch sets. */
typedef struct tv_sknob {
  size_t off;
  tv_kdef def;
  float text;
} tv_sknob;

#define SK(f, d, t) {offsetof(le_tension_string_par, f), d, t}
#define AMT KEXPZ(0.1f, 16.0f)
static const tv_sknob kStringKnobs[] = {
    SK(decay, KEXP(0.1f, 100.0f), 100.0f),        SK(ratio, KEXPZ(1.0f, 1000.0f), 81.9192f),
    SK(decay_kbd, AMT, 0.1f),                     SK(cutoff, KEXP(200.0f, 200000.0f), 3034.82f),
    SK(cutoff_kbd, AMT, 0.1f),                    SK(inharm, KLIN(0.02f, 20.0f), 7.09953f),
    SK(h_mass, KEXP(1e-5f, 0.01f), 0.000904332f), SK(h_stiff, KEXP(1e3f, 1e11f), 243123.0f),
    SK(h_vel, KEXP(0.01f, 100.0f), 1.49014f),     SK(h_damp, KEXP(0.01f, 1000.0f), 1.60223f),
    SK(d_mass, KEXP(1e-4f, 0.5f), 0.0584717f),    SK(d_mass_kbd, AMT, 0.1f),
    SK(d_stiff, KEXP(1e4f, 1e12f), 9.13334e6f),   SK(d_stiff_kbd, AMT, 0.1f),
    SK(d_vel, KEXP(0.01f, 100.0f), 1.03693f),     SK(d_vel_kbd, AMT, 0.1f),
    SK(d_damp, KEXP(0.01f, 1000.0f), 22.2053f),   SK(p_vel, KEXP(0.01f, 5.0f), 0.1f),
    SK(p_prot, KEXP(1e-4f, 0.01f), 0.001f),       SK(p_stiff, KEXP(1e3f, 1e11f), 100000.0f),
    SK(p_damp, KEXP(0.001f, 1000.0f), 0.1f),      SK(b_force, KEXP(0.01f, 5.0f), 0.1f),
    SK(b_vel, KEXP(0.001f, 10.0f), 0.1f),         SK(b_vc, KEXP(0.001f, 0.1f), 0.01f),
    SK(f_mass, KEXP(0.01f, 100.0f), 6.35549f),    SK(f_mass_kbd, AMT, 0.1f),
    SK(f_mass_vel, AMT, 4.11188f),                SK(f_stiff, KEXP(1e3f, 1e12f), 30774.3f),
    SK(a_stiff, KEXP(1e3f, 1e12f), 4.75516e7f),   SK(e_pos, KEXP(0.05f, 0.5f), 0.1429f),
    SK(e_kbd, AMT, 0.1f),                         SK(e_vel, AMT, 0.1f),
    SK(dp_pos, KEXP(0.05f, 0.5f), 0.5f),          SK(dp_kbd, AMT, 0.1f),
    SK(dp_vel, AMT, 0.1f),                        SK(pk_pos, KEXP(0.05f, 0.5f), 0.1429f),
    SK(x_kbd, AMT, 0.680853f),                    SK(x_vel, AMT, 0.1f),
    SK(s_kbd, AMT, 0.1f),                         SK(s_vel, AMT, 5.22603f),
    SK(v_kbd, AMT, 0.1f),                         SK(v_vel, AMT, 3.23526f),
};
#define STRING_KNOBS ((int32_t)(sizeof(kStringKnobs) / sizeof(kStringKnobs[0])))

static le_tension_knob* sknob(le_tension_string_par* sp, int32_t i) {
  return (le_tension_knob*)((char*)sp + kStringKnobs[i].off);
}

static int32_t sknob_index(size_t off) {
  for (int32_t i = 0; i < STRING_KNOBS; ++i) {
    if (kStringKnobs[i].off == off) return i;
  }
  return 0;
}

/* The engine's patch for the string. */
static void string_par_init(le_tension_string_par* sp) {
  memset(sp, 0, sizeof(*sp));
  for (int32_t i = 0; i < STRING_KNOBS; ++i) knob_text(sknob(sp, i), kStringKnobs[i].def, kStringKnobs[i].text);
  sp->decay_kbd_sign = sp->cutoff_kbd_sign = 1.0f;
  sp->d_mass_sign = sp->d_stiff_sign = sp->d_vel_sign = 1.0f;
  sp->f_mass_kbd_sign = sp->f_mass_vel_sign = -1.0f;
  sp->e_kbd_sign = sp->e_vel_sign = sp->dp_kbd_sign = sp->dp_vel_sign = 1.0f;
  sp->x_kbd_sign = -1.0f;
  sp->x_vel_sign = sp->s_kbd_sign = sp->s_vel_sign = sp->v_kbd_sign = sp->v_vel_sign = 1.0f;
  sp->type = 2; /* the patch's 1: the hammer */
  sp->exc_on = 1;
  sp->damper_on = 1;
  sp->gated = 1;
  sp->term_on = 1;
}

/* Live's exciter types (bow, hammer, bouncing hammer, plectrum) as the
 * engine's. */
static int32_t exc_type(int32_t v) {
  static const int32_t kType[4] = {4, 2, 3, 1};
  return v >= 0 && v < 4 ? kType[v] : 0;
}

/* The step of an exciter's generic knob (0 X, 1 S, 2 V) as the active
 * exciter's own parameter holds it. */
static le_tension_knob* generic_knob(le_tension_string_par* sp, int32_t which) {
  switch (sp->type) {
    case 2:
    case 3: return which == 0 ? &sp->h_mass : which == 1 ? &sp->h_stiff : &sp->h_vel;
    case 1: return which == 0 ? &sp->p_prot : which == 1 ? &sp->p_stiff : &sp->p_vel;
    case 4: return which == 0 ? &sp->b_force : which == 1 ? &sp->b_vc : &sp->b_vel;
    default: return NULL;
  }
}

/* A step for a string knob; `dirty`: a damper or finger value, which the
 * next strike's rebuild picks up. */
static void string_knob(le_tension* d, le_tension_knob* k, float m, int dirty) {
  const int32_t i = sknob_index((size_t)((char*)k - (char*)&d->sp));
  if (knob_set(k, kStringKnobs[i].def, m) && dirty) {
    for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) d->voices[v].s.dirty = 1;
  }
}

static void string_flag(le_tension* d, int32_t* f, float v, int dirty) {
  const int32_t n = f2i(v) != 0;
  if (*f == n) return;
  *f = n;
  if (dirty) {
    for (int32_t i = 0; i < LE_TENSION_VOICE_SLOTS; ++i) d->voices[i].s.dirty = 1;
  }
}

/* A sign link for a damper or finger amount, which the next strike's
 * rebuild picks up. */
static void string_sign(le_tension* d, float* f, float v) {
  const float x = sign_of(v);
  if (*f == x) return;
  *f = x;
  for (int32_t i = 0; i < LE_TENSION_VOICE_SLOTS; ++i) d->voices[i].s.dirty = 1;
}

/* Link `i` (24..83) to the string. */
static void send_string(le_tension* d, int32_t i, float v, float m) {
  le_tension_string_par* sp = &d->sp;
  switch (i) {
    case 24: string_knob(d, &sp->e_pos, m, 0); break;
    case 25: string_flag(d, &sp->e_abs, v, 0); break;
    case 26: string_knob(d, &sp->e_kbd, m, 0); break;
    case 27: sp->e_kbd_sign = sign_of(v); break;
    case 28: string_knob(d, &sp->e_vel, m, 0); break;
    case 29: sp->e_vel_sign = sign_of(v); break;
    case 30: string_knob(d, &sp->dp_pos, m, 0); break;
    case 31: string_flag(d, &sp->dp_abs, v, 0); break;
    case 32: string_knob(d, &sp->dp_kbd, m, 0); break;
    case 33: sp->dp_kbd_sign = sign_of(v); break;
    case 34: string_knob(d, &sp->dp_vel, m, 0); break;
    case 35: sp->dp_vel_sign = sign_of(v); break;
    case 36: string_flag(d, &sp->exc_on, v, 0); break;
    case 38:
    case 43:
    case 48: {
      le_tension_knob* k = generic_knob(sp, i == 38 ? 0 : i == 43 ? 1 : 2);
      if (k != NULL) string_knob(d, k, m, 0);
      break;
    }
    case 39: string_knob(d, &sp->x_kbd, m, 0); break;
    case 40: sp->x_kbd_sign = sign_of(v); break;
    case 41: string_knob(d, &sp->x_vel, m, 0); break;
    case 42: sp->x_vel_sign = sign_of(v); break;
    case 44: string_knob(d, &sp->s_kbd, m, 0); break;
    case 45: sp->s_kbd_sign = sign_of(v); break;
    case 46: string_knob(d, &sp->s_vel, m, 0); break;
    case 47: sp->s_vel_sign = sign_of(v); break;
    case 49: string_knob(d, &sp->v_kbd, m, 0); break;
    case 50: sp->v_kbd_sign = sign_of(v); break;
    case 51: string_knob(d, &sp->v_vel, m, 0); break;
    case 52: sp->v_vel_sign = sign_of(v); break;
    case 53: /* the hammer's damping, and the plectrum's at the same step */
      string_knob(d, &sp->h_damp, m, 0);
      string_knob(d, &sp->p_damp, m, 0);
      break;
    case 54: string_flag(d, &sp->pickup_on, v, 0); break;
    case 55: string_knob(d, &sp->pk_pos, m, 0); break;
    case 56: string_flag(d, &sp->damper_on, v, 1); break;
    case 57: string_knob(d, &sp->d_mass, m, 1); break;
    case 58: string_knob(d, &sp->d_mass_kbd, m, 1); break;
    case 59: string_sign(d, &sp->d_mass_sign, v); break;
    case 60: string_knob(d, &sp->d_stiff, m, 1); break;
    case 61: string_knob(d, &sp->d_stiff_kbd, m, 1); break;
    case 62: string_sign(d, &sp->d_stiff_sign, v); break;
    case 63: string_knob(d, &sp->d_vel, m, 1); break;
    case 64: string_knob(d, &sp->d_vel_kbd, m, 1); break;
    case 65: string_sign(d, &sp->d_vel_sign, v); break;
    case 66: string_knob(d, &sp->d_damp, m, 1); break;
    case 67: string_flag(d, &sp->gated, v, 1); break;
    case 68: string_knob(d, &sp->cutoff, m, 0); break;
    case 69: string_knob(d, &sp->cutoff_kbd, m, 0); break;
    case 70: sp->cutoff_kbd_sign = sign_of(v); break;
    case 71: string_knob(d, &sp->decay, m, 0); break;
    case 72: string_knob(d, &sp->decay_kbd, m, 0); break;
    case 73: sp->decay_kbd_sign = sign_of(v); break;
    case 74: string_knob(d, &sp->ratio, m, 0); break;
    case 75: string_knob(d, &sp->inharm, m, 0); break;
    case 76: string_flag(d, &sp->term_on, v, 1); break;
    case 77: string_knob(d, &sp->f_stiff, m, 1); break;
    case 78: string_knob(d, &sp->f_mass, m, 1); break;
    case 79: string_knob(d, &sp->f_mass_kbd, m, 1); break;
    case 80: string_sign(d, &sp->f_mass_kbd_sign, v); break;
    case 81: string_knob(d, &sp->f_mass_vel, m, 1); break;
    case 82: string_sign(d, &sp->f_mass_vel_sign, v); break;
    case 83: string_knob(d, &sp->a_stiff, m, 1); break;
    default: break;
  }
}

/* ---- the string ---- */

#define RMASK (LE_TENSION_RAIL - 1)
#define K_PI2C4 1643.8055828763172 /* 2 pi 261.62 */
#define K_INV_C4X2 0x1.f5005fcd9651ep-10 /* 1/523.24: the C4 string's half length per hertz of rate */
#define K_PARK_P 9.999999747378752e-05  /* 1e-4 in float: the strike's start, 0.1 mm behind */
#define K_PARK_D 9.999999747378752e-06  /* 1e-5 in float: the damper's landing, 10 um above */
#define K_TOL 0.009999999776482582      /* 0.01 in float: the contact solves' tolerance */
#define K_REST 0.9999899864196777       /* 0.99999 in float */
/* Segno: the most rail a string may take, its length and rail B's read
 * point beyond it together, so the read and the rebuild's fill never reach
 * the sample being written. A longer string (a note below about 11.8 Hz at
 * 48 kHz, or a bend down far enough) would wrap around the rail and sound
 * at another pitch, or not at all. */
#define RSPAN (LE_TENSION_RAIL - 8)

/* Segno: a double to int32 as arm64's conversion gives it, saturated to
 * INT32_MIN..INT32_MAX and NaN as 0, so every CPU computes the offsets the
 * Mac does: a C cast of a value out of range is undefined, and x86 gives
 * INT32_MIN for it. */
static int32_t d2i(double x) {
  if (x != x) return 0;
  if (x >= 2147483647.0) return INT32_MAX;
  if (x <= -2147483648.0) return INT32_MIN;
  return (int32_t)x;
}

static void string_init(le_tension_string* s, double sr) {
  memset(s, 0, sizeof(*s));
  s->len = 178;
  s->eoff = 26;
  s->w = 178;
  s->ea = 152;
  s->eb = 26;
  s->c1 = 1.0;
  s->X = s->S = s->V = 1.0;
  const double w = 62.80000305175781 / sr; /* the output's 10 Hz high-pass */
  s->hp_k = 1.0 / (w + 1.0);
  s->hp_c = w - 1.0;
  s->g_f = (1.0 / sr) * G_D;
  s->c_12 = s->c_21 = 1.0 / sr;
  s->c_22 = -1.0 / sr;
  s->dirty = 1;
}

/* The module's reset: the read point back to the nut, the filters and the
 * contacts at rest, the newest part of the rails cleared. */
static void string_reset(le_tension_string* s) {
  s->rd = s->nut;
  s->c1 = 1.0;
  s->c2 = s->c3 = s->c4 = s->c5 = 0.0;
  s->ap_x = s->ap_y = s->lp = 0.0;
  s->hp_x = s->hp_y = 0.0;
  s->yp = 1.0;
  s->ysp = s->cfp = 0.0;
  s->yh = s->felth = (double)-0.001f;
  s->vh = s->ysh = 0.0;
  s->bow_f = 0.0;
  s->damp_act = 0;
  s->term_act = 0;
  s->retrig = 0;
  s->dirty = 1;
  for (uint32_t k = (s->nut + 2044u) & RMASK;; k = (k + 1u) & RMASK) {
    s->a[k] = s->b[k] = 0.0;
    if (k == s->w) break;
  }
}

/* Rail B's 5-tap Lagrange read at the fraction d. */
static void lagrange(le_tension_string* s, double d) {
  const double p15 = d + 1.5, p05 = d + 0.5, m05 = d - 0.5, m15 = d - 1.5, m25 = d - 2.5;
  const double q = m05 * m25;
  const double q6 = q * 0x1.5555555555555p-3;
  const double r = p15 * p05;
  s->c1 = (q * (0x1.5555555555555p-5 * m15)) * p05;
  s->c2 = q6 * (m15 * -p15);
  s->c3 = ((m25 * m15) * 0.25) * r;
  s->c4 = q6 * (-p15 * p05);
  s->c5 = ((m15 * m05) * 0x1.5555555555555p-5) * r;
}

/* A contact's force by Newton's method: K delta^2 for a compression delta,
 * delta = F slope + dl. */
static double contact(double dl, double slope, double K, double F) {
  int32_t it = 0;
  double conv;
  do {
    const double dt = fma(F, slope, dl);
    const double J = dt > 0.0 ? fma(dt * K, slope + slope, -1.0) : -1.0;
    const double f = dt > 0.0 ? fma(dt * dt, K, -F) : -F;
    const double st = f / J;
    F = F - st;
    conv = it > 99 ? 0.0 : fabs(st);
    it++;
  } while (conv > K_TOL);
  return F;
}

/* The hammer's solve: its Jacobian keeps the product slope 2K. */
static double contact_h(double dl, double slope, double K) {
  const double sk = slope * (K + K);
  double F = 0.0;
  int32_t it = 0;
  double conv;
  do {
    const double dt = fma(F, slope, dl);
    const double J = dt > 0.0 ? fma(sk, dt, -1.0) : -1.0;
    const double f = dt > 0.0 ? fma(dt * dt, K, -F) : -F;
    const double st = f / J;
    F = F - st;
    conv = it > 99 ? 0.0 : fabs(st);
    it++;
  } while (conv > K_TOL);
  return F;
}

/* A key or velocity scaling: 2^(sign2 amount2 x2 + sign1 amount1 x1),
 * the exponent rounded to float. */
static double scaling(float s2, float a2, float x2, float s1, float a1, float x1) {
  return (double)tv_exp2((float)fma((double)s2, (double)(a2 * x2), (double)s1 * (double)(a1 * x1)));
}

/* The string inputs of one block: the gate, velocity, key pitch,
 * retrigger and inharmonicity modulation once a block, the played pitch
 * (after glide and vibrato) per sample. */
typedef struct tv_string_in {
  float gate, vel, key, trig, inh;
  const float* pitch;
} tv_string_in;

static void string_run(le_tension_string* s, const le_tension_string_par* p, double sr, tv_string_in in, int32_t n,
                       float* out) {
  const float Fk = tv_exp2(in.key);
  int32_t retrig = 0;
  if (in.trig > 0.5f) retrig = s->retrig == 0;
  s->retrig = in.trig > 0.5f;
  if (n == 0) return;
  /* the dispersion all-pass, once a block */
  const float ie = fmaxf(fmaf(in.inh, 20.0f, 0.0f + p->inharm.v), 0.02f);
  const double dd = fmax((double)ie / (double)Fk + 1.0, 1.0);
  const double a = (1.0 - dd) / (dd + 1.0);
  /* the exciters' values from the last strike's scalings */
  double Kp = s->S * (double)p->p_stiff.v, vp = s->V * (double)p->p_vel.v;
  double hp = fmin(s->X * (double)p->p_prot.v, (double)0.01f);
  double Kh = s->S * (double)p->h_stiff.v, mh = s->X * (double)p->h_mass.v;
  const double vb = s->V * (double)p->b_vel.v;
  double vc = s->S * (double)p->b_vc.v;
  const double Z = 1.0, iZ = 1.0 / Z, Z2 = Z + Z;
  const double k78 = 1.0 / (sr * Z), sr2 = sr * sr, k92 = 1.0 / (Z2 * sr);
  const double sRh = sr * (double)p->h_damp.v, k82 = 1.0 / (sRh + 80.0);
  const double sRp = sr * (double)p->p_damp.v, k67 = 1.0 / (sRp + 80.0);
  const double isr = 1.0 / sr, isr2 = 1.0 / sr2;
  const double gsr2 = -G_D / sr2, gsr = -G_D / sr;
  const int type = p->type, pick = p->pickup_on;
  double* A = s->a;
  double* B = s->b;
  for (int32_t j = 0; j < n; ++j) {
    const float p3 = in.pitch[j];
    int ev;
    if (in.gate <= 0.1f) {
      if (s->gate == 0) ev = 1;
      else s->gate = 0, ev = 3;
    } else if (s->gate == 0) {
      s->gate = 1, ev = 2;
    } else {
      ev = 0;
    }
    if (retrig) ev = 2;
    retrig = 0;
    uint32_t base = s->rd;
    if (ev < 2) {
      /* held or released: rail B follows the played pitch */
      const float f = tv_exp2(p3);
      double e = fma(s->tune, -0.5, -(double)s->len);
      e = e + sr / (double)(f * C4X2);
      e = e + e;
      if (e <= (double)-s->eoff) e = (double)-s->eoff;
      if (e > (double)(RSPAN - s->len)) e = (double)(RSPAN - s->len); /* Segno: inside the rail */
      const double fl = floor(e);
      base = (s->nut - (uint32_t)(int32_t)fl) & RMASK;
      lagrange(s, e - fl);
    } else if (ev == 3) {
      /* the key's release: the loss ramps to the release's over 8 ms */
      const float fm = tv_exp2(0.0f);
      const double ex = fma((double)p->decay_kbd_sign * (double)p->decay_kbd.v, (double)p3, (double)p3);
      const float fk = tv_exp2((float)ex);
      const float gt = (float)le_exp10((double)((p->ratio.v * -0.03f) / ((p->decay.v * (fm + fm)) * fk)));
      const int32_t cnt = (int32_t)((float)sr * 0.008f);
      s->g_n = cnt;
      s->g_t = gt;
      if (cnt != 0) s->g_s = (gt - s->g) / (float)cnt;
      else s->g = gt;
    } else {
      /* a strike: the string's tuning, length, taps and loss */
      const double w0 = ((double)Fk * K_PI2C4) / sr;
      const float fc = p->cutoff.v * tv_exp2(0.0f);
      const float fkc = tv_exp2((float)((double)p->cutoff_kbd_sign * (double)(p->cutoff_kbd.v * in.key)));
      const double w = (((double)fc * 6.2832) * (double)fkc) / sr;
      const double at1 = le_atan(w0 / w);
      double sn, cs;
      le_sincos(w0, &sn, &cs);
      const double at2 = le_atan((sn * a) / fma(cs, a, 1.0));
      s->tune = at1 / w0 + (2.5 + (at2 * -2.0) / w0);
      const int damp_par = p->damper_on, term_par = p->term_on;
      const float pk = p3 > in.key ? p3 : in.key;
      const double pkd = (double)pk;
      const double hc = s->tune * 0.5;
      double H = sr / (double)(tv_exp2(pk) * C4X2) - hc;
      if (H <= 4.0) H = 4.0;
      if (H > (double)RSPAN) H = (double)RSPAN; /* Segno: the longest string the rail holds */
      s->len = (int32_t)H;
      const int32_t half = s->len / 2;
      const double c4 = fma(sr, K_INV_C4X2, -hc); /* the C4 string's half length */
      {
        const double ex = fma((double)p->e_vel_sign, (double)(p->e_vel.v * in.vel),
                              ((double)p->e_kbd.v * pkd) * (double)p->e_kbd_sign);
        const float fx = tv_exp2((float)ex);
        const double bl = (p->e_abs ? c4 : H) * (double)(tv_exp2(0.0f) * p->e_pos.v);
        int32_t eo = d2i(bl * (double)fx); /* Segno: saturated, as on arm64 */
        if (half <= eo) eo = half - 1;
        if (eo < 2) eo = 1;
        s->eoff = eo;
      }
      int32_t dof;
      {
        const double ex = fma((double)p->dp_vel_sign, (double)p->dp_vel.v, (double)p->dp_kbd_sign * (double)p->dp_kbd.v);
        const float fd = tv_exp2((float)(ex * pkd));
        const double dl = p->dp_abs ? c4 * (double)p->dp_pos.v : H * (double)p->dp_pos.v;
        dof = d2i(dl * (double)fd); /* Segno: saturated, as on arm64 */
        if (dof > half) dof = half;
        if (dof < 2) dof = 1;
      }
      int32_t po = (int32_t)(H * (double)(tv_exp2(0.0f) * p->pk_pos.v));
      {
        int32_t po2 = po + 1 != half ? po + 1 : po - 1;
        if (dof != po) po2 = po;
        if (po2 > half) po2 = half;
        if (po2 < 2) po2 = 1;
        po = po2;
      }
      const uint32_t W2 = s->w + 0x800u, U = W2 - (uint32_t)s->len;
      const uint32_t nda = ((uint32_t)dof + U) & RMASK, ndb = (W2 - (uint32_t)dof) & RMASK;
      s->nut = U & RMASK;
      s->ea = (W2 - (uint32_t)s->eoff) & RMASK;
      s->eb = ((uint32_t)s->eoff + U) & RMASK;
      s->pa = ((uint32_t)po + U) & RMASK;
      s->pb = (W2 - (uint32_t)po) & RMASK;
      const float f3 = tv_exp2(p3);
      double e = (sr / (double)(f3 * C4X2) - hc) - (double)s->len;
      if (e <= 0.0) e = 0.0;
      e = e + e;
      if (e > (double)(RSPAN - s->len)) e = (double)(RSPAN - s->len); /* Segno: inside the rail */
      const double fl = floor(e);
      base = (U - (uint32_t)(int32_t)fl) & RMASK;
      s->lp_b = w / (w + 2.0);
      s->lp_a = (w - 2.0) / (w + 2.0);
      lagrange(s, e - fl);
      const float fm = tv_exp2(0.0f);
      const float Td = p->decay.v * (fm + fm);
      const double ex = fma((double)p->decay_kbd_sign * (double)p->decay_kbd.v, (double)in.key, (double)in.key);
      const float fk2 = tv_exp2((float)ex);
      const double gg = le_exp10((double)(-0.03f / (fk2 * Td)));
      if (s->dirty || s->db != ndb || s->da != nda) {
        /* the string rebuilt at rest (bent under the damper's weight) */
        s->g = s->g_t = (float)gg;
        s->g_n = 0;
        double ra = 0.0, rb = 0.0;
        if (damp_par) {
          const float k1 = tv_exp2((float)((double)p->d_stiff_sign * (double)(p->d_stiff_kbd.v * in.key)));
          s->kd = (double)(k1 * p->d_stiff.v);
          const float k2 = tv_exp2((float)((double)p->d_mass_sign * (double)(p->d_mass_kbd.v * in.key)));
          s->md = (double)(k2 * p->d_mass.v);
          s->rdmp = (double)p->d_damp.v;
          const double t1 = 1.0 / (sr2 * s->md);
          const double t2 = 1.0 / fma(-sr, s->rdmp, -80.0);
          s->slope_d = t2 - (t1 + k92);
          double rr = gg >= 1.0 ? -K_REST : -gg;
          if (!(rr < 1.0)) rr = K_REST;
          const double Wt = (s->md * 4.90500020980835) * iZ;
          const double r2 = rr * rr, om = 1.0 - r2;
          rb = (Wt * (r2 + rr)) / om;
          ra = fma(rr, Wt, Wt) / om;
          const double w2 = Wt * Z2;
          s->feltd = sqrt(w2 / s->kd);
          s->yd = fma(w2, 0.0125, s->feltd);
          s->ysd = 0.0;
          s->vd = 0.0;
        }
        uint32_t k = s->nut;
        for (;;) {
          A[k] = ra;
          const uint32_t kk = k;
          k = (k + 1u) & RMASK;
          if (kk == nda) break;
        }
        for (;;) {
          A[k] = rb;
          if (k == s->w) break;
          k = (k + 1u) & RMASK;
        }
        k = (U - (uint32_t)(int32_t)fl + 0x7fcu) & RMASK;
        for (;;) {
          B[k] = ra;
          const uint32_t kk = k;
          k = (k + 1u) & RMASK;
          if (kk == ndb) break;
        }
        B[k] = rb;
        while (k != s->w) {
          k = (k + 1u) & RMASK;
          B[k] = rb;
        }
        s->hp_x = pick ? ra + rb : ra;
        s->damp_act = damp_par;
        if (term_par) {
          s->kf = (double)(tv_exp2(in.key) * p->f_stiff.v);
          const float km = (float)scaling(p->f_mass_vel_sign, p->f_mass_vel.v, in.vel, p->f_mass_kbd_sign,
                                          p->f_mass_kbd.v, in.key);
          s->mf = (double)fminf(km * p->f_mass.v, 100.0f);
          s->ka = (double)(tv_exp2(in.key) * p->a_stiff.v);
          s->c_11 = fma(-(Z / (sr * s->mf)), k78, -k78);
          s->t_q1 = sqrt((s->mf * G_D) / s->kf);
          s->t_q2 = sqrt(fma(Z2, ra, s->mf * G_D) / s->ka);
          s->t_fall = 0.0;
          s->c_21 = s->c_12 = k78;
          s->c_22 = -k78;
          s->term_act = 1;
        } else {
          s->term_act = 0;
        }
        s->hp_y = 0.0;
        s->ap_x = s->ap_y = s->lp = ra;
        s->da = nda;
        s->db = ndb;
        s->dirty = 0;
      } else {
        /* the string keeps vibrating: the loss ramps to the new note's over
         * 1 ms */
        const int32_t cnt = (int32_t)((float)sr * 0.001f);
        const float tg = (float)gg;
        s->g_n = cnt;
        s->g_t = tg;
        if (cnt != 0) s->g_s = (tg - s->g) / (float)cnt;
        else s->g = tg;
        if (term_par) {
          s->kf = (double)(tv_exp2(in.key) * p->f_stiff.v);
          const float km = (float)scaling(p->f_mass_vel_sign, p->f_mass_vel.v, in.vel, p->f_mass_kbd_sign,
                                          p->f_mass_kbd.v, in.key);
          s->mf = (double)fminf(km * p->f_mass.v, 100.0f);
          s->ka = (double)(tv_exp2(in.key) * p->a_stiff.v);
          s->c_11 = fma(-(Z / (sr * s->mf)), k78, -k78);
          s->c_21 = s->c_12 = k78;
          s->c_22 = -k78;
          s->term_act = 1;
        } else {
          s->term_act = 0;
        }
        s->dirty = 0;
      }
    }
    /* the loss's ramp */
    if (s->g_n != 0) {
      s->g = s->g + s->g_s;
      s->g_n -= 1;
    }
    const float g = s->g;
    s->rd = (base + 1u) & RMASK;
    s->ea = (s->ea + 1u) & RMASK;
    s->eb = (s->eb + 1u) & RMASK;
    s->pa = (s->pa + 1u) & RMASK;
    s->w = (s->w + 1u) & RMASK;
    /* rail B into the bridge: the fractional read, dispersion, damping */
    double x = fma(B[s->rd] + TINYD, s->c1, B[base] * s->c2);
    x = fma(B[(base - 1u) & RMASK], s->c3, x);
    x = fma(B[(base - 2u) & RMASK], s->c4, x);
    x = fma(B[(base - 3u) & RMASK], s->c5, x);
    const double y = fma(x, a, fma(-s->ap_y, a, s->ap_x));
    s->lp = fma(y + s->ap_y, s->lp_b, -(s->lp * s->lp_a));
    const double ng = -(double)g;
    A[s->w] = s->lp * ng;
    s->pb = (s->pb + 1u) & RMASK;
    const double pa = A[s->pa], pb = B[s->pb];
    if (ev == 2) {
      /* the strike's scalings by key and velocity */
      s->X = scaling(p->x_vel_sign, p->x_vel.v, in.vel, p->x_kbd_sign, p->x_kbd.v, p3);
      s->S = scaling(p->s_vel_sign, p->s_vel.v, in.vel, p->s_kbd_sign, p->s_kbd.v, p3);
      s->V = scaling(p->v_vel_sign, p->v_vel.v, in.vel, p->v_kbd_sign, p->v_kbd.v, p3);
      Kh = s->S * (double)p->h_stiff.v;
      mh = s->X * (double)p->h_mass.v;
      s->slope_h = -1.0 / (sr2 * mh) - (k92 + k82);
      Kp = s->S * (double)p->p_stiff.v;
      vp = (double)p->p_vel.v * s->V;
      hp = fmin(s->X * (double)p->p_prot.v, (double)0.01f);
      s->bow_f = s->X * (double)p->b_force.v;
      vc = s->S * (double)p->b_vc.v;
      s->slope_p = -(k92 + k67);
    }
    s->nut = (s->nut + 1u) & RMASK;
    s->da = (s->da + 1u) & RMASK;
    s->db = (s->db + 1u) & RMASK;
    if (p->exc_on) {
      double* ta = &A[s->ea];
      double* tb = &B[s->eb];
      const double av = *ta, bv = *tb;
      switch (type) {
        case 0: { /* an impulse */
          const double dv = ((double)in.vel * 0.5) * iZ;
          *tb = bv + dv;
          *ta = dv + av;
          break;
        }
        case 1: { /* the plectrum */
          if (s->yp > 1.0) {
            s->cfp = 0.0;
            s->ysp = 0.0;
            s->yp = 1.0;
          }
          const double cf = ev == 2 ? 0.0 : s->cfp;
          const double y0 = ev == 2 ? -K_PARK_P : s->yp;
          const double ys0 = ev == 2 ? 0.0 : s->ysp;
          s->yp = fma(vp, isr, y0);
          const double ys = fma(bv + av, isr, ys0);
          const double cf2 = fma(sRp * cf, k67, TINYD);
          const double dl = s->yp - ys;
          double F = 0.0;
          if (dl > 0.0 && dl < hp && dl - cf2 > 0.0) F = contact(dl - cf2, s->slope_p, Kp, 0.0);
          s->ysp = fma(F, k92, ys);
          s->cfp = fma(F, k67, cf2);
          const double dv = (F * 0.5) * iZ;
          *ta = dv + av;
          *tb = dv + bv;
          break;
        }
        case 2:
        case 3: { /* the hammer, the bouncing hammer */
          double G = 0.0;
          if (type == 2) {
            if (ev == 2) {
              s->vh = s->V * (double)p->h_vel.v;
              s->ysh = 0.0;
              s->felth = s->yh = -K_PARK_P;
            } else if (s->yh < -1.0) {
              s->ysh = s->vh = 0.0;
              s->felth = s->yh = -1.0;
            }
          } else if (ev == 2) {
            s->vh = s->V * (double)p->h_vel.v;
            s->ysh = 0.0;
            s->yh = s->felth = -K_PARK_P;
            G = -G_D;
          } else if (ev == 0) {
            G = -G_D;
          } else if (ev == 3) {
            G = G_D;
          } else {
            G = G_D;
            if (s->yh < -1.0) {
              s->ysh = s->vh = 0.0;
              s->felth = s->yh = -1.0;
            }
          }
          double vn, dy;
          if (type == 2) {
            vn = s->vh + gsr;
            dy = fma(s->vh, isr, gsr2);
          } else {
            vn = fma(-G, isr, s->vh);
            dy = fma(s->vh, isr, -(G * isr2));
          }
          double pr = fma(s->felth * sRh, k82, dy);
          pr = fma(s->yh * 80.0, k82, pr);
          const double ys = fma(bv + av, isr, s->ysh);
          const double dl = pr - ys;
          const double F = dl > 0.0 ? contact_h(dl, s->slope_h, Kh) : 0.0;
          const double msr = mh * sr;
          s->yh = (dy + s->yh) - F / (msr * sr);
          s->vh = vn - F / msr;
          s->felth = fma(-F, k82, pr);
          s->ysh = fma(F, k92, ys);
          const double dv = (F * 0.5) * iZ;
          *ta = dv + av;
          *tb = dv + bv;
          break;
        }
        case 4: { /* the bow */
          if (ev == 3) s->bow_f = 0.0;
          else if (ev == 2) s->bow_f = s->X * (double)p->b_force.v;
          if (s->bow_f != 0.0) {
            const double Fb = s->bow_f;
            double u = bv + av;
            const double f18 = (Fb * 0.5555555702727522) * iZ;
            const double lo = vb - vc;
            if (u >= lo - f18) {
              const double f2 = (Fb * 0.5) * iZ;
              if (u >= lo - f2) {
                const double hi = vc + vb;
                if (u >= hi + f2) {
                  if (u < hi + f18) u = (fma(hi, -0.8999999761581421, -f2) + u) * 9.999997615814777;
                } else {
                  const double k = vc * Z2;
                  u = ((u + (Fb * vb) / k) * k) / (Fb + k);
                }
              } else {
                u = (fma(lo, -0.8999999761581421, f2) + u) * 9.999997615814777;
              }
            }
            *ta = u - bv;
            *tb = u - av;
          }
          break;
        }
        default: break;
      }
    }
    if (s->damp_act) {
      /* the damper on its felt: pressed down, or thrown off while held */
      const double av = A[s->da], bv = B[s->db];
      double G, F0, vv;
      if (!p->gated) {
        F0 = s->md * G_D, G = -G_D, vv = s->vd;
      } else if (ev == 0) {
        F0 = 0.0, G = G_D, vv = s->vd;
        if (!(s->yd >= -1.0)) {
          s->ysd = 0.0;
          s->feltd = -1.0;
          vv = 0.0;
          s->yd = -1.0;
        }
      } else if (ev == 1) {
        F0 = s->md * G_D, G = -G_D, vv = s->vd;
      } else {
        const float k = tv_exp2((float)((double)p->d_vel_sign * (double)(p->d_vel_kbd.v * p3)));
        if (ev == 2) {
          vv = (double)(k * -p->d_vel.v), G = G_D, F0 = s->md * G_D;
        } else {
          vv = (double)(k * p->d_vel.v), G = -G_D, F0 = 0.0;
          s->ysd = 0.0;
          s->feltd = s->yd = -K_PARK_D;
        }
      }
      const double vs = vv * isr;
      const double gg2 = -G * isr2;
      const double yn = (s->yd + vs) + gg2;
      const double vn = fma(-G, isr, vv);
      const double sR = s->rdmp * sr, den = sR + 80.0;
      const double pr = ((s->feltd * sR) / den + vs) + ((s->yd * 80.0) / den + gg2);
      const double ys = fma(bv + av, isr, s->ysd);
      const double dl = pr - ys;
      const double F = dl > 0.0 ? contact(dl, s->slope_d, s->kd, F0) : 0.0;
      const double msr = s->md * sr;
      s->yd = yn - F / (msr * sr);
      s->vd = vn - F / msr;
      s->feltd = pr - F / den;
      s->ysd = fma(F, k92, ys);
      const double dv = (F * 0.5) * iZ;
      A[s->da] = dv + av;
      B[s->db] = dv + bv;
    }
    /* the nut: a fixed end, or the finger pressing the string on a fret */
    const double an = A[s->nut];
    double bw;
    if (s->term_act) {
      s->t_fall = s->t_fall + s->g_f;
      const double a2 = an + an;
      const double q1 = fma(s->t_fall - a2, isr, s->t_q1);
      const double q2 = fma(a2, isr, s->t_q2);
      double F1 = s->mf * G_D, F2 = fma(a2, Z, F1);
      int32_t it = 0;
      double conv;
      do {
        const double d1 = fma(F2, s->c_12, fma(F1, s->c_11, q1));
        const double d2 = fma(F2, s->c_22, fma(F1, s->c_21, q2));
        const double J1 = d1 > 0.0 ? d1 * s->kf + d1 * s->kf : 0.0;
        const double J2 = d2 > 0.0 ? d2 * s->ka + d2 * s->ka : 0.0;
        const double f1 = d1 > 0.0 ? fma(d1 * d1, s->kf, -F1) : -F1;
        const double f2 = d2 > 0.0 ? fma(d2 * d2, s->ka, -F2) : -F2;
        const double a11 = fma(J1, s->c_11, -1.0), a12 = J1 * s->c_12, a21 = J2 * s->c_21;
        const double a22 = fma(J2, s->c_22, -1.0);
        const double n1 = fma(a22, f1, -(f2 * a12));
        const double det = fma(a11, a22, -(a12 * a21));
        const double s1 = n1 / det;
        const double n2 = fma(a11, f2, -(f1 * a21));
        const double s2 = n2 / det;
        F1 = F1 - s1;
        F2 = F2 - s2;
        conv = it > 99 ? 0.0 : fabs(s1) + fabs(s2);
        it++;
      } while (conv > K_TOL);
      const double msr = s->mf * sr;
      const double t = fma(Z / msr, F1, F1);
      s->t_q1 = fma(F2 - t, k78, q1);
      s->t_q2 = fma(F1 - F2, k78, q2);
      s->t_fall = s->t_fall - F1 / msr;
      bw = fma(F1 - F2, iZ, an) * (double)g;
    } else {
      bw = an * ng;
    }
    B[s->w] = bw;
    /* the output: the pickup or the bridge, a 10 Hz high-pass, times 2 */
    const double hy = fma(-s->hp_y, s->hp_c, -s->hp_x);
    s->hp_x = pick ? pb + pa : s->lp;
    s->hp_y = (hy + s->hp_x) * s->hp_k;
    out[j] = (float)(s->hp_y + s->hp_y);
    s->ap_x = x;
    s->ap_y = y;
  }
}

/* ---- the pitch handler: the string held at the struck pitch, a rise
 * above it to the shifter ---- */

static void pitch_handler_init(le_tension_voice* v, float sr) {
  v->ph_w = v->ph_w_tgt = 1.0f;
  v->ph_cnt = 0;
  v->ph_len = (int32_t)(sr * 0.1f);
}

/* One block: trig the note's trigger, p the pitch; out the crossfade's
 * dry weight per sample. */
static void pitch_handler_run(le_tension_voice* v, int32_t n, float trig, float p, float* w) {
  if (v->ph_reset) {
    v->ph_reset = 0;
    v->ph_w = v->ph_w_tgt;
    v->ph_cnt = 0;
    v->ph_p0 = p;
  }
  if (v->ph_prev == 0 && trig > 0.2f) v->ph_p0 = p;
  v->ph_prev = trig > 0.2f;
  const float shift = p - v->ph_p0;
  if (shift <= 0.0f) {
    v->ph_out1 = p;
    v->ph_out2 = 0.0f;
    if (v->ph_w_tgt == 0.0f) {
      v->ph_w_tgt = 1.0f;
      if (v->ph_w == 1.0f) {
        v->ph_cnt = 0;
      } else {
        v->ph_step = (1.0f - v->ph_w) / (float)v->ph_len;
        v->ph_cnt = v->ph_len;
        if (v->ph_len == 0) v->ph_w = 1.0f;
      }
    }
  } else {
    v->ph_out1 = v->ph_p0;
    v->ph_out2 = shift;
    if (v->ph_w_tgt == 1.0f) {
      v->ph_w_tgt = 0.0f;
      if (v->ph_w == 0.0f) {
        v->ph_cnt = 0;
      } else {
        v->ph_step = -v->ph_w / (float)v->ph_len;
        v->ph_cnt = v->ph_len;
        if (v->ph_len == 0) v->ph_w = 0.0f;
      }
    }
  }
  for (int32_t j = 0; j < n; ++j) {
    w[j] = v->ph_w;
    if (v->ph_cnt != 0) {
      v->ph_cnt -= 1;
      v->ph_w = v->ph_cnt == 0 ? v->ph_w_tgt : v->ph_w + v->ph_step;
    }
  }
}

/* ---- the pitch shifter: two taps a period of the held pitch apart,
 * crossfaded as they rotate ---- */

#define SMASK (LE_TENSION_SHIFT - 1)

/* Its 3-point Lagrange weights at 64 sub-sample phases, x = 1/2 + j/64. */
static float kShiftT[3][64];

static void build_shifter_tables(void) {
  for (int32_t j = 0; j < 64; ++j) {
    const float x = 0.5f + (float)j / 64.0f;
    kShiftT[0][j] = ((x - 1.0f) * (x - 2.0f)) * 0.5f;
    kShiftT[1][j] = x * (2.0f - x);
    kShiftT[2][j] = (x * (x - 1.0f)) * 0.5f;
  }
}

/* Built once per process: engines initialize their devices on any thread
 * while others render, and pthread_once orders the table's stores before
 * every reader. */
static pthread_once_t g_shift_once = PTHREAD_ONCE_INIT;

static void shifter_tables(void) { (void)pthread_once(&g_shift_once, build_shifter_tables); }

static float shift_tap(const float* buf, uint32_t w, float t) {
  const int32_t i = (int32_t)t;
  const int32_t j = (int32_t)((t - truncf(t)) * 64.0f);
  return fmaf(buf[(w - (uint32_t)i) & SMASK], kShiftT[0][j],
              fmaf(buf[(w - 1u - (uint32_t)i) & SMASK], kShiftT[1][j], buf[(w - 2u - (uint32_t)i) & SMASK] * kShiftT[2][j]));
}

/* One block: x the string, p the held pitch, shift the rise above it. */
static void shifter_run(le_tension_voice* v, float sr, int32_t n, const float* x, float p, float shift, float* out) {
  const float r = tv_exp2(fmaf(0.0f, 0.0f, fmaf(shift, 1.0f, 0.0f)));
  float P = sr / tv_exp2(p + 8.03133f);
  /* Segno: the second tap, a period behind the first, stays inside the
   * history; a longer period (below about 11.7 Hz at 48 kHz) would wrap
   * around it and read the newest samples instead */
  if (P > (float)(LE_TENSION_SHIFT / 2 - 4)) P = (float)(LE_TENSION_SHIFT / 2 - 4);
  for (int32_t j = 0; j < n; ++j) {
    const uint32_t w = (uint32_t)(v->sh_w + j) & SMASK;
    v->sh_buf[w] = x[j];
    float d = (v->sh_d + 1.0f) - r;
    if (d < 0.0f) d = P + d;
    else if (d > P) d = d - P;
    if (d < 0.0f) {
      /* Segno: a rise of more than a period a sample (a top note bent or
       * glided far up) leaves d below 0 after one wrap; it then fell
       * without bound, the crossfade grew with it to full scale and the
       * taps read before the weight table. It wraps into the period. */
      d = fmodf(d, P);
      if (d < 0.0f) d = d + P;
    }
    v->sh_d = d;
    const float y1 = shift_tap(v->sh_buf, w, d);
    const float y2 = shift_tap(v->sh_buf, w, d + P);
    out[j] = ((y1 - y2) * d) / P + y2;
  }
  v->sh_w = (v->sh_w + n) & SMASK;
}
#define KC 0x1.3095eap+3f /* log2(22000 / 30) */
#define KQ 0x1.4753f8p+3f /* log2(1200) */

/* The section's coefficients: kind 0 low, 1 band, 2 notch, 3 high. */
static void pole_set(le_tension_pole* s, int32_t kind, float fc, float Qd, float sr) {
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
static float pole_tick(le_tension_pole* s, float u, int form) {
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

/* The formant filter's vowels: per band, its frequency as a ratio to the
 * reference and its level, for the ten vowels: data with no rule behind
 * it, the values that reproduce Live's filter. */
static const float kVowelRatio[3][10] = {
    {0x1.0p+0f, 0x1.71c714p+0f, 0x1.f684bep+0f, 0x1.3425eap+1f, 0x1.38e38ap+1f, 0x1.0e38e2p+1f, 0x1.a12f6ep+0f, 0x1.1c71c6p+0f, 0x1.2f6848p+1f, 0x1.d73acep+0f},
    {0x1.0f684ap+3f, 0x1.d7b424p+2f, 0x1.b425eep+2f, 0x1.97b424p+2f, 0x1.025edp+2f, 0x1.8e38e2p+1f, 0x1.e38e3ap+1f, 0x1.9c71c6p+1f, 0x1.1a12f4p+2f, 0x1.3bf86ap+2f},
    {0x1.64bdap+3f, 0x1.2e38e2p+3f, 0x1.25ed0ap+3f, 0x1.1da13p+3f, 0x1.212f68p+3f, 0x1.1da13p+3f, 0x1.097b42p+3f, 0x1.097b42p+3f, 0x1.1b426p+3f, 0x1.83cae6p+2f},
};
static const float kVowelLevel[3][10] = {
    {0x1.428f5cp-1f, 0x1.6b851ep-1f, 0x1.947ae2p-1f, 0x1.c7ae14p-1f, 0x1.c7ae14p-1f, 0x1.0p+0f, 0x1.c7ae14p-1f, 0x1.6b851ep-1f, 0x1.c7ae14p-1f, 0x1.2ac9d2p-1f},
    {0x1.020c4ap-4f, 0x1.22d0e6p-4f, 0x1.1eb852p-3f, 0x1.0p-2f, 0x1.1eb852p-1f, 0x1.ccccccp-2f, 0x1.0p-2f, 0x1.c28f5cp-4f, 0x1.c7ae14p-1f, 0x1.d88094p-3f},
    {0x1.99999ap-5f, 0x1.70a3d8p-5f, 0x1.020c4ap-4f, 0x1.6c8b44p-4f, 0x1.47ae14p-5f, 0x1.47ae14p-6f, 0x1.47ae14p-6f, 0x1.d14e3cp-8f, 0x1.70a3d8p-5f, 0x1.8981bep-4f},
};

/* A frequency back to its 0..127 position on an Exp(lo, hi) knob. */
static int32_t knob_index(float x, float lo, float hi) {
  const tv_curve c = curve(lo, hi);
  const float t = (x - lo) / c.range;
  return (int32_t)truncf((le_logf(fmaf(c.r, t, -t) + 1.0f) * 127.0f) / c.lnr + 0x1.99999ap-2f);
}

static void formant_set(le_tension_filter* f, float F, float Q, float v, int32_t R, float sr) {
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
    float ratio = kVowelRatio[b][i], lev = kVowelLevel[b][i];
    if (tf != 0.0f) {
      const float om = 1.0f - tf;
      ratio = fmaf(kVowelRatio[b][i1], tf, kVowelRatio[b][i] * om);
      lev = fmaf(kVowelLevel[b][i1], tf, kVowelLevel[b][i] * om);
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
    le_tension_pole* s = &f->st[b];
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

static void filter_init(le_tension_filter* f, int on, float sr) {
  memset(f, 0, sizeof(*f));
  f->on = on;
  ramp_init(&f->cutoff, 295.001f, 50); /* the engine's patch */
  ramp_init(&f->res, 0.361116f, 50);
  ramp_init(&f->kbd_cut, 0.0f, 50);
  ramp_init(&f->env_cut, 0.0f, 50);
  ramp_init(&f->kbd_q, 0.0f, 50);
  ramp_init(&f->env_q, 0.0f, 50);
  ramp_init(&f->lfo_cut, 0.0f, 50);
  ramp_init(&f->lfo_q, 0.0f, 50);
  f->type = 1;
  f->resp = 0;
  f->g = f->g_tgt = 1.0f;
  f->fade_len = (int32_t)truncf((float)sr * 0x1.99999ap-5f);
  f->is_on = 1;
  f->formant_first = 1;
}

static void filter_reset(le_tension_filter* f) {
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

/* The filter's control inputs, sampled at each sub-block's first frame. */
typedef struct tv_filter_in {
  const float *audio, *pitch, *lfo_c, *env_c, *lfo_q, *env_q;
  float m8, m9, m10, m11, m12, m13; /* the matrix's, once a block */
} tv_filter_in;

static void filter_run(le_tension_filter* f, tv_filter_in in, float sr, int32_t n, float* out) {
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
      base = tv_exp2(0.0f) * f->cutoff.cur;
      const int32_t mc = knob_index(base, 30.0f, 22000.0f);
      const float Qb = tv_exp2(0.0f) * f->res.cur;
      Eq = fmaf(KQ, in.m11, Eq);
      const int32_t mq = knob_index(Qb, 0.1f, 120.0f);
      const float fref = fmaxf(270.0f * tv_exp2(fmaf((float)mc, 0x1.020408p-6f, Ec - 1.0f)), 20.0f);
      const float tq = fmaxf(fminf(fmaf(Eq, 64.0f, (float)mq), 126.0f), 1.0f);
      const float v = fmaf(tq, 0x1.26e97ap-4f, -0x1.26e97ap-4f);
      const float Qf = f->resp != 0 ? 45.0f : 20.0f;
      formant_set(f, clampf(fref, 0.01f, sr * 0.5f), Qf, clampf(v, 0.0f, 9.0f),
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
      base = tv_exp2(0.0f) * f->cutoff.cur;
      E = Ec;
      Eq = fmaf(in.env_q[at], A14, Eq);
      const float fc = fmaxf(tv_exp2(E) * base, 20.0f);
      Eq = fmaf(KQ, in.m11, Eq);
      const float Qb = tv_exp2(0.0f) * f->res.cur;
      const float Q = fminf(Qb * tv_exp2(Eq), 240.0f);
      const float kfc = clampf(fc, 0x1.47ae14p-7f, sr * 0.5f);
      const float kq = clampf(Q, 0x1.4f8b58p-17f, 3.40282347e38f);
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

static void env_restart(le_tension_env* e, float target, float rem, float sr) {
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

static void env_set_time(le_tension_env* e, int32_t i, float t, float sr) {
  e->seg[i].time = t;
  if (e->cur != i) return;
  float t2 = t * tv_exp2(e->seg[i].vel_time * -e->vel_t);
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

static void env_set_level(le_tension_env* e, int32_t i, float L, float sr) {
  e->seg[i].level = L;
  if (e->cur != i) return;
  const float L2 = L * tv_exp2(e->seg[i].vel_level * e->vel_l);
  const float rem = (float)e->count / sr;
  e->target = L2;
  env_restart(e, L2, rem, sr);
}

static void env_set_loop(le_tension_env* e, int32_t s, int32_t en) {
  if (s >= 0 && en <= 5) e->loop_start = s, e->loop_end = en;
  else e->loop_start = e->loop_end = -1;
}

static float env_st(const le_tension_env* e) {
  float st = e->sustain_time;
  if (st <= 0.1f) st = 0.1f;
  return fminf(st, 1000.0f);
}

/* What a changed knob does to the segments (the engine's handler, by its
 * parameter id: 1 attack .. 15 loop). */
static void env_changed(le_tension_env* e, int32_t id, float sr) {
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
static void env_knob(le_tension_env* e, int32_t id, float* field, float v, float sr) {
  if (*field == v) return;
  *field = v;
  env_changed(e, id, sr);
}

static void env_iknob(le_tension_env* e, int32_t id, int32_t* field, int32_t v, float sr) {
  if (*field == v) return;
  *field = v;
  env_changed(e, id, sr);
}

static void env_init(le_tension_env* e, int on, float sr) {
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
  for (int32_t i = 0; i < 5; ++i) e->seg[i].curve = 1; /* every segment's curve, last */
  /* the engine's patch */
  env_knob(e, 1, &e->attack, 0.001f, sr);
  env_knob(e, 2, &e->decay, 0.001f, sr);
  env_knob(e, 5, &e->release, 0.001f, sr);
  e->on = on;
}

static void env_reset(le_tension_env* e) {
  e->cur = -1;
  e->linear = 1;
  e->target = 0.0f;
  e->count = 0;
  e->y = 0.0f;
  e->t = 0.0f;
  e->prev_gate = 0;
  e->was_active = 0;
}

static void env_start(le_tension_env* e, const le_tension_seg* s, float vl, float vt, float sr) {
  const float L = tv_exp2(s->vel_level * vl) * s->level;
  const float t = tv_exp2(s->vel_time * -vt) * s->time;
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

static int env_long(const le_tension_env* e, int32_t i, float sr) { return sr * e->seg[i].time >= 1.0f; }

static void env_advance(le_tension_env* e, int gate, float vl, float vt, float sr) {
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

static float env_tick(le_tension_env* e, int gate, float vl, float vt, float sr) {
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


/* One block of an envelope: out1 to the filter (0 when off), out2 to the
 * amp (the gate when off). */
static void env_run(le_tension_env* e, int32_t n, float gate, float vel, float trig, float sr, float* out1,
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

/* ---- midi to cv: a voice's note, gate and pitch, once a block ---- */

enum { EV_ON = 1, EV_OFF, EV_BEND, EV_PRESSURE, EV_SUSTAIN, EV_MOD };

typedef struct tv_cv {
  float gate, trig, pitch_nb, pitch_b, vel, pressure;
} tv_cv;

static tv_cv voice_cv(le_tension_voice* v, int32_t n, float bend_range) {
  int note_on = 0;
  for (int32_t i = 0; i < v->q.n; ++i) {
    const le_tension_ev* e = &v->q.ev[i];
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
  tv_cv cv;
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
static void queue_advance(le_tension_queue* q, int32_t n) {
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
 * never be lost (a delayed unison copy's queue holds every event of its
 * delay).
 * The oldest bend, pressure or mod wheel value that a later one of its
 * kind replaces (the new event included) gives up its place; failing
 * that, a key or pedal event takes the oldest expression value's place.
 * Returns 0 when the event must be dropped: an expression event with only
 * keys queued. */
static int make_room(le_tension_ev* ev, int32_t* n, int32_t cap, uint8_t kind) {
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

static void queue_push(le_tension_queue* q, le_tension_ev e) {
  if (!make_room(q->ev, &q->n, LE_TENSION_EVENTS, e.kind)) return;
  int32_t i = q->n;
  while (i > 0 && q->ev[i - 1].at > e.at) {
    q->ev[i] = q->ev[i - 1];
    --i;
  }
  q->ev[i] = e;
  q->n++;
}

/* ---- the keyboard: octave, semitone, fine tune, stretch, error ---- */

static float keyboard(le_tension_voice* v, const le_tension_ctl* p, uint32_t* rng) {
  const int trig = v->trig > 0.5f;
  if (trig && !v->kprev) v->kerr = (float)tv_rand(rng) * 0x1.0p-31f;
  v->kprev = (uint8_t)trig;
  float t = 0.75f + p->fine;
  t = (float)p->oct + t;
  t = fmaf((float)p->semi, TWELFTH, t);
  t = fmaf(v->pitch_nb - 0.75f, p->stretch, t);
  const float o1 = fmaf(v->kerr, p->error, t);
  return (o1 - v->pitch_nb) + v->pitch_b;
}

/* ---- glide and vibrato ---- */

static void glide_coef(le_tension_voice* v, const le_tension_ctl* p, float sr) {
  const float t = p->glide_prop_cst ? p->glide_t : p->glide_t * sqrtf(v->pg_d);
  v->pg_a = fminf(0x1.921fb6p+2f / (sr * t), 1.0f);
  v->pg_am1 = v->pg_a - 1.0f;
}

static void glide_run(le_tension_voice* v, const le_tension_ctl* p, float sr, int32_t n, float x, float gate, float* out) {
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

static float vib_inc(const le_tension_voice* v, const le_tension_ctl* p, float speed, float sr) {
  const float isr = 1.0f / sr;
  float inc = fmaf(v->vib_rf, p->vib_rate, speed * 10.0f) * isr;
  if (inc > 15.0f * isr) inc = 15.0f * isr;
  if (inc < 0.1f * isr) inc = 0.1f * isr;
  return inc;
}

static void vib_advance(le_tension_voice* v, float inc) {
  v->vib_ph = v->vib_ph + inc;
  if (v->vib_ph > 1.0f) v->vib_ph = v->vib_ph - 1.0f;
  v->vib_ph = v->vib_ph - floorf(v->vib_ph);
}

static void vibrato_run(le_tension_voice* v, const le_tension_ctl* p, uint32_t* rng, float sr, float cc1, int32_t n,
                        float gate, const float* in, float amount_mod, float speed_mod, float* out) {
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
        v->vib_rf = 1.0f + fmaf((float)tv_rand(rng) * -0x1.0p-30f, p->vib_error, p->vib_error);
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
      vib = tv_sin(v->vib_ph) * W;
    } else {
      vib_advance(v, inc);
      vib = tv_sin(v->vib_ph) * fmaf(v->vib_e, A, W);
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


/* ---- the LFO (Analog's, restarted at every note) ---- */

/* The tempo divisions in pulses of a 240-a-beat clock, divided by 60:
 * entry 0 the free LFO's 4, then 64 beats' worth down by halves, each
 * dotted, straight and triplet. */
static float lfo_beats(int32_t k) {
  if (k <= 0) return 4.0f;
  const int32_t g = (k - 1) / 3, j = (k - 1) % 3;
  const double base = 64.0 / (double)(1 << g);
  return (float)(j == 0 ? base * 1.5 : j == 1 ? base : base * 2.0 / 3.0);
}

static float lfo_random(le_tension_lfo* l) {
  l->lcg = (uint32_t)((uint64_t)l->lcg * 279470273u % 4294967291u);
  return fmaf((float)(l->lcg & 0xffffffu), 0x1.0p-23f, -1.0f);
}

/* The pulse width's breakpoint and the triangle's slopes. */
static void lfo_shape(le_tension_lfo* l) {
  const float a = (float)l->pw_m * 0x1.d06da8p-8f;
  l->u = (float)l->pw_m * C127;
  l->w = a + 0x1.99999ap-5f;
  l->kr = 2.0f / (0x1.e66666p-1f - a);
  l->kf = -2.0f / l->w;
  l->c = fmaf(-l->kr, l->w, -1.0f);
}

static void lfo_delay_len(le_tension_lfo* l, float sr) {
  l->df_dlen = l->delay > 0.2f ? (int32_t)(sr * l->delay) : 0;
}

static void lfo_init(le_tension_lfo* l, uint32_t seed, float sr) {
  memset(l, 0, sizeof(*l));
  l->pw_m = 64;
  l->rate = 120.0f;
  l->steps = 14; /* the engine's patch */
  l->lcg = seed;
  l->df_val = l->df_tgt = 1.0f;
  lfo_shape(l);
  lfo_delay_len(l, sr);
}

static void lfo_reset(le_tension_lfo* l, float sr) {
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

static void lfo_begin_fade(le_tension_lfo* l, float sr) {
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

static float lfo_start_df(le_tension_lfo* l, float sr) {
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
static float lfo_df(le_tension_lfo* l, float g, float sr) {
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

/* One block of the LFO: trig the note's trigger, clock the transport's
 * pulses, rate_mod the matrix's rate input. */
static void lfo_run(le_tension_lfo* l, int32_t n, float trig, const float* clock, float rate_mod, float sr, float* out) {
  if (!l->on) {
    for (int32_t j = 0; j < n; ++j) out[j] = 0.0f;
    return;
  }
  const float x = (le_logf(1000.0f / 3.0f) * 0x1.715476p+0f) * rate_mod;
  float rate = tv_exp2(x) * l->rate;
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
    if (l->gate_hi != 0 || trig < 0.1f) {
      if (!(trig >= 0.1f)) l->gate_hi = 0;
    } else {
      /* a note: the LFO restarts */
      const float rv = lfo_random(l);
      l->gl_cnt = (int32_t)((float)l->spp * Pf);
      l->gl_tgt = rv;
      l->rnd = rv;
      l->npulse = 0;
      if (l->gl_cnt == 0) l->gl_cur = rv;
      else l->gl_step = (rv - l->gl_cur) / (float)l->gl_cnt;
      l->gate_hi = 1;
      l->phase = l->offset;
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
        y = tv_sin(ph - floorf(ph)) * env;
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

/* ---- the amp: level 1, centered, with the matrix's level inputs; its
 * left output alone is heard ---- */

static void amp_init(le_tension_amp* a, float sr) {
  memset(a, 0, sizeof(*a));
  a->n = (int32_t)(sr * 0x1.293726p-9f);
  ramp_init(&a->lvl, 1.0f, 40);
  ramp_init(&a->gl, 0.0f, a->n);
}

static void amp_reset(le_tension_amp* a) {
  a->tick = 0;
  a->lvl.cur = a->lvl.tgt = 1.0f;
  a->lvl.cnt = 0;
  ramp_init(&a->gl, 0.0f, a->n);
}

/* One block: x the filter's output; in8, in9 the matrix's level inputs. */
static void amp_run(le_tension_amp* a, int32_t n, const float* x, float in8, float in9, float* l) {
  const float f31 = in9 > 0.0f ? fmaxf(1.0f - in9, 0.0f) : 1.0f;
  const float G0 = in8 + f31;
  for (int32_t j = 0; j < n; ++j) {
    if (a->tick <= 0) {
      a->tick = a->n;
      ramp_tick(&a->lvl);
      float v = fmaxf(a->lvl.cur * G0, 0.0f);
      v = fmaf(0.0f * 0.0f, v, v);
      const float kx = (float)le_exp((double)(0.0f * -0.0f));
      const float G = v * kx;
      const float pp = 0.5f;
      const float m = fmaf(0.0f, 0.0f, 0.0f * 0.0f) + fminf(fmaxf(0.0f * 0.0f, -1.0f), 1.0f);
      const float q = pp >= 0.5f ? fmaf(-pp, m, m) + pp : fmaf(m, pp, pp);
      float xq = q * 0.25f;
      xq = xq - floorf(xq);
      float yq = 0.25f - xq;
      yq = yq - floorf(yq);
      ramp_to(&a->gl, tv_sin(yq) * G);
    } else {
      a->tick -= 1;
    }
    const float e = fmaf(0.0f, 0.0f, 1.0f - 0.0f) * x[j];
    l[j] = e * a->gl.cur;
    ramp_tick(&a->gl);
  }
}

/* ---- the keys: note cleaning, voice allocation and unison ---- */

static void input_push(le_tension* d, uint8_t kind, int32_t note, int32_t value, float x) {
  if (d->input_n >= LE_TENSION_INPUT) return;
  d->input[d->input_n++] = (le_tension_ev){d->event_at, kind, (uint8_t)note, (uint8_t)value, 0, x};
}

/* Segno: whether `n` more events fit and still leave room for a release
 * of every key tracked and of a held sustain, so a release is never
 * dropped. */
static int input_room(const le_tension* d, int32_t n) {
  return d->input_n + n + d->keys_n + (d->sustain_n > 0) <= LE_TENSION_INPUT;
}

/* Segno: an expression change. Within a block only the last value of each
 * kind reaches the voices; past the voices' share of the queue (half a
 * voice's queue) the earliest change a later one of its kind replaces
 * makes way, so a flood keeps the latest values and leaves the queues to
 * the notes. */
static void input_expression(le_tension* d, uint8_t kind, int32_t value, float x) {
  int32_t n = 0, gone = -1;
  uint32_t seen = 1u << kind;
  for (int32_t i = d->input_n - 1; i >= 0; --i) {
    const uint8_t k = d->input[i].kind;
    if (!is_expression(k)) continue;
    n++;
    if (seen & (1u << k)) gone = i;
    seen |= 1u << k;
  }
  if (n >= LE_TENSION_EVENTS / 2 || !input_room(d, 1)) {
    if (gone < 0) return;
    memmove(&d->input[gone], &d->input[gone + 1], sizeof(d->input[0]) * (size_t)(d->input_n - gone - 1));
    d->input_n--;
  }
  input_push(d, kind, 0, value, x);
}

/* The allocator's output for slot `s` this block. */
static void slot_push(le_tension* d, int32_t s, uint8_t kind, int32_t note, int32_t value, uint8_t flags) {
  if (s < 0 || s >= LE_TENSION_VOICE_SLOTS) return;
  le_tension_queue* q = &d->slot_q[s];
  if (!make_room(q->ev, &q->n, LE_TENSION_EVENTS, kind)) return;
  q->ev[q->n++] = (le_tension_ev){d->ev_at, kind, (uint8_t)note, (uint8_t)value, flags, 0.0f};
}

/* A voice's record armed: its hold restarts, and an idle voice wakes. */
static void activate(le_tension* d, int32_t v) {
  if (v < 0 || v >= LE_TENSION_VOICE_SLOTS) return;
  le_tension_voice* V = &d->voices[v];
  V->countdown = HOLD;
  if (V->active) return;
  V->active = 1;
  d->v_start[v] = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  if (d->count < LE_TENSION_VOICE_SLOTS) d->count += 1;
}

/* A note struck on slot v: its voice wakes, or one playing takes a new
 * start number with its unison copies, so the voice budget sees the note's
 * age (Segno's). */
static void strike(le_tension* d, int32_t v) {
  if (v < 0 || v >= LE_TENSION_VOICE_SLOTS) return;
  if (d->voices[v].active && d->copies > 0) {
    const int32_t S = LE_TENSION_VOICE_SLOTS / d->copies;
    for (int32_t w = v % S; w < LE_TENSION_VOICE_SLOTS; w += S) {
      if (d->voices[w].active) d->v_start[w] = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
    }
  }
  activate(d, v);
}

static void slot_release(le_tension* d, int32_t s, int32_t vel) {
  /* velocity 64 goes out as a note-on of velocity 0 (an off of 64) */
  slot_push(d, s, EV_OFF, d->s_note[s], vel, d->s_sus[s]);
  if (d->s_on[s] || d->s_sus[s]) d->busy -= 1;
  d->s_on[s] = d->s_sus[s] = 0;
  d->s_stamp[s] = d->stamp++;
}

static int32_t slot_find(le_tension* d, int32_t note) {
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
static int32_t mono_top(const le_tension* d) {
  if (d->m_count == 0) return -1;
  return d->m_priority == 0 ? d->m_count - 1 : 0;
}

static void mono_insert(le_tension* d, int32_t note) {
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

static void mono_on(le_tension* d, int32_t note, int32_t vel, uint8_t flags) {
  if (d->m_priority == 2) {
    if (d->m_active[d->m_cur]) slot_push(d, 0, EV_OFF, d->m_note[d->m_cur], 64, 0);
    d->m_cur = (d->m_cur + 1) & 15;
    d->m_active[d->m_cur] = 1;
    d->m_note[d->m_cur] = note;
    slot_push(d, 0, EV_ON, note, vel, flags & 1);
    d->m_vel = vel;
    strike(d, 0);
    return;
  }
  const int32_t old = d->m_count > 0 ? d->m_note[mono_top(d)] : -1;
  const int32_t was = d->m_count;
  mono_insert(d, note);
  const int32_t top = d->m_note[mono_top(d)];
  if (was == 0) {
    slot_push(d, 0, EV_ON, top, vel, flags & 1);
    strike(d, 0);
  } else if (top != old) {
    slot_push(d, 0, EV_OFF, old, 64, 0);
    slot_push(d, 0, EV_ON, top, vel, flags & 1);
    strike(d, 0);
  }
  d->m_vel = vel;
}

static void mono_off(le_tension* d, int32_t note, int32_t vel) {
  if (d->m_priority == 2) {
    if (d->m_active[d->m_cur] && d->m_note[d->m_cur] == note) {
      slot_push(d, 0, EV_OFF, note, vel, 0);
      d->m_active[d->m_cur] = 0;
      for (int32_t k = 1; k < 16; ++k) {
        const int32_t i = (d->m_cur - k) & 15;
        if (d->m_active[i]) {
          slot_push(d, 0, EV_ON, d->m_note[i], d->m_vel, 0);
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
  if (top == note) slot_push(d, 0, EV_OFF, note, 64, 0);
  int32_t k = 0;
  for (int32_t i = 0; i < d->m_count; ++i) {
    if (d->m_note[i] != note) d->m_note[k++] = d->m_note[i];
  }
  d->m_count = k;
  if (top == note && k > 0) {
    slot_push(d, 0, EV_ON, d->m_note[mono_top(d)], d->m_vel, 0);
    strike(d, 0);
  }
}

/* The allocator, an event at a time (the cleaner's output). */
static void alloc_event(le_tension* d, const le_tension_ev* e) {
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
    for (int32_t s = 0; s < P && s < LE_TENSION_VOICE_SLOTS; ++s) {
      le_tension_queue* q = &d->slot_q[s];
      if (make_room(q->ev, &q->n, LE_TENSION_EVENTS, e->kind)) q->ev[q->n++] = *e;
    }
  }
}

/* The cleaner: a key struck again sends its off first, and the sustain
 * pedal holds released keys. */
static void clean_event(le_tension* d, const le_tension_ev* e) {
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
      const le_tension_ev off = {e->at, EV_OFF, e->note, 64, 1, 0.0f};
      alloc_event(d, &off);
    }
    le_tension_ev on = *e;
    if (d->c_sustain) on.flags |= 1;
    alloc_event(d, &on);
    d->c_held[k] = d->c_sounding[k] = 1;
  } else if (e->kind == EV_SUSTAIN) {
    const int on = e->value >= 64;
    if (!on && d->c_sustain) {
      for (int32_t k = 0; k < 128; ++k) {
        if (!d->c_sounding[k] || d->c_held[k]) continue;
        const le_tension_ev off = {e->at, EV_OFF, (uint8_t)k, 64, 0, 0.0f};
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

static void orchestrate(le_tension* d) {
  const int32_t N = LE_TENSION_VOICE_SLOTS;
  if (d->o_dirty) {
    const int32_t P = d->o_poly >= 1.0f ? (int32_t)fminf(d->o_poly, (float)N) : 1;
    const int32_t U = d->o_unison >= 1.0f ? (int32_t)fminf(d->o_unison, (float)N) : 1;
    if (P == 1) d->groups = 1, d->copies = U < N ? U : N;
    else if (U < P) d->groups = P / U, d->copies = U;
    else d->groups = 1, d->copies = P;
    /* Segno: the voice limit caps the unison copies */
    if (d->copies > d->voice_limit) d->copies = d->voice_limit;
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
static void notes_off(le_tension* d) {
  for (int32_t s = 0; s < 128; ++s) {
    if (!d->s_on[s] && !d->s_sus[s]) continue;
    slot_push(d, s, EV_OFF, d->s_note[s], 64, d->s_sus[s]);
    d->s_on[s] = d->s_sus[s] = 0;
    d->s_stamp[s] = d->stamp++;
    d->busy -= 1;
  }
  if (d->m_active[d->m_cur] || (d->m_priority != 2 && d->m_count > 0)) {
    slot_push(d, 0, EV_OFF, d->m_priority == 2 ? d->m_note[d->m_cur] : d->m_note[mono_top(d)], 64, 0);
  }
  memset(d->m_active, 0, sizeof(d->m_active));
  d->m_cur = d->m_count = 0;
  if (d->busy < 0) d->busy = 0;
}

/* Unison: slot i's events to its copies i + j (32 / C), copy j
 * delayed by j times the unison delay. */
static void unison_route(le_tension* d) {
  const int32_t C = d->copies, S = LE_TENSION_VOICE_SLOTS / C;
  if (d->u_flush) {
    for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
      le_tension_queue* q = &d->voices[v].q;
      int32_t k = 0;
      for (int32_t i = 0; i < q->n; ++i) {
        if (q->ev[i].kind == EV_ON) continue;
        q->ev[k] = q->ev[i];
        q->ev[k].at = 0;
        k++;
      }
      q->n = k;
      if (d->u_active[v]) {
        queue_push(q, (le_tension_ev){0, EV_OFF, (uint8_t)d->u_note[v], 64, 0, 0.0f});
        d->u_active[v] = 0;
      }
    }
    d->u_flush = 0;
  }
  const int32_t step = (int32_t)fmaxf((float)d->sample_rate * d->o_delay, 0.0f);
  for (int32_t i = 0; i < S; ++i) {
    const le_tension_queue* in = &d->slot_q[i];
    for (int32_t e = 0; e < in->n; ++e) {
      for (int32_t j = 0; j < C; ++j) {
        const int32_t v = i + j * S;
        le_tension_ev ev = in->ev[e];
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
    /* Segno: a note the voice budget fades wakes none of its copies */
    if (!d->voices[i].active || d->voices[i].fade_dir < 0 || C <= 1) continue;
    for (int32_t j = 1; j < C; ++j) activate(d, i + j * S);
  }
}

/* ---- the soundboard ---- */

#define BMASK (LE_TENSION_BOARD - 1)

/* Its lines' lengths in samples at 44.1 kHz and size 1, one set per type,
 * and the all-pass taps inside them, the same in every type: data with no
 * rule behind it, the values that reproduce Live's soundboard. */
static const int32_t kBoardLine[4][4] = {
    {239, 288, 334, 412}, {105, 126, 238, 441}, {55, 81, 107, 152}, {287, 345, 386, 507}};
static const int32_t kBoardTap[4] = {44, 48, 61, 71};

static int is_prime(int32_t n) {
  if (n < 2) return 0;
  for (int32_t k = 2; k * k <= n; ++k) {
    if (n % k == 0) return 0;
  }
  return 1;
}

/* A base length scaled by the size factor and the rate, then the largest
 * prime at or below it. */
static int32_t board_len(float F, float sr, int32_t base) {
  int32_t n = (int32_t)(((F * 2.267574e-05f) * sr) * (float)base);
  if ((int32_t)sqrt((double)n) < 2) return n;
  while (n > 2 && !is_prime(n)) n--;
  if (n >= LE_TENSION_BOARD - 1) n = LE_TENSION_BOARD - 2;
  return n;
}

/* The absorption filters from the decay and the high cut. */
static void board_absorb(le_tension_board* b, float sr) {
  const float c = b->high.v;
  const float e = (1.0f - c) / c;
  const float isr = 1.0f / sr;
  for (int32_t i = 0; i < 4; ++i) {
    const float p = le_powf(b->g[i], e);
    const float k = ((fmaf(p, 44100.0f, -44100.0f) / (p + 1.0f)) + 44100.0f) * isr;
    b->b[i] = k * b->g[i];
    b->a[i] = k + -1.0f;
  }
}

static void board_decay(le_tension_board* b, float inv) {
  for (int32_t i = 0; i < 4; ++i) b->g[i] = le_exp10f(((float)b->len[i] * -3.0f) * inv);
}

/* The lines rebuilt for the type and size, cleared. */
static void board_rebuild(le_tension_board* b, float sr) {
  memset(b->line, 0, sizeof(b->line));
  b->p = 0;
  const int32_t t = b->type >= 0 && b->type < 4 ? b->type : 0;
  for (int32_t i = 0; i < 4; ++i) {
    b->len[i] = board_len(b->F, sr, kBoardLine[t][i]);
    b->ap[i] = board_len(b->F, sr, kBoardTap[i]);
    b->w[i] = (uint32_t)b->len[i];
    b->r[i] = (uint32_t)(b->len[i] - b->ap[i]);
    b->h[i] = b->prev[i] = b->f[i] = 0.0f;
  }
  board_decay(b, 1.0f / (b->decay.v * sr));
  b->a_lc = 1.0f / fmaf(b->low.v * 6.2f, 1.0f / sr, 1.0f);
  board_absorb(b, sr);
}

static void board_mix(le_tension_board* b) {
  const float th = b->mix.v;
  ramp_to(&b->dry, le_cosf(th));
  ramp_to(&b->wet, le_sinf(th) * 0x1.666666p-2f);
}

/* The engine's patch. */
static void board_init(le_tension_board* b, float sr) {
  memset(b, 0, sizeof(*b));
  knob_text(&b->size, KLIN(0.0f, 1.0f), 0.629921f);
  knob_text(&b->decay, KEXP(0.04f, 0.6f), 0.2f);
  knob_text(&b->low, KEXP(20.0f, 700.0f), 172.662f);
  knob_text(&b->high, KEXP(0.05f, 0.7f), 0.05f);
  knob_text(&b->diff, KLIN(-0.01f, -0.95f), -0.29126f);
  knob_text(&b->mix, KLIN(0.0f, 0x1.921fb6p+0f), 0.785398f);
  b->F = 1.0f;
  b->type = 2;
  ramp_init(&b->dry, le_cosf(b->mix.v), 500);
  ramp_init(&b->wet, le_sinf(b->mix.v) * 0x1.666666p-2f, 500);
  board_rebuild(b, sr);
}

/* Size k picks the factor by the band its step falls in. */
static void board_size(le_tension_board* b, float k, float sr) {
  static const float kBand[5][3] = {{0.0f, 0.25f, 0.3f}, {0.25f, 0.5f, 0.7f}, {0.5f, 0.75f, 1.0f},
                                    {0.75f, 1.0f, 1.3f}, {1.0f, 1.25f, 2.0f}};
  const float u0 = b->size.v;
  if (!knob_set(&b->size, KLIN(0.0f, 1.0f), (float)f2i(fmaf(k, 32.0f, 16.0f)))) return;
  const float u1 = b->size.v;
  for (int32_t i = 0; i < 5; ++i) {
    const int in1 = u1 >= kBand[i][0] && u1 <= kBand[i][1], in0 = u0 >= kBand[i][0] && u0 <= kBand[i][1];
    if (in1 && !in0) {
      b->F = kBand[i][2];
      board_rebuild(b, sr);
      return;
    }
  }
}

/* The soundboard's links: 115 size, 116 decay, 117 high cut, 118 low
 * cut, 120 mix. */
static void board_send(le_tension_board* b, int32_t i, float v, float m, float sr) {
  const float tm = (float)f2i(m);
  switch (i) {
    case 115: board_size(b, (float)clampi(v, 4), sr); break;
    case 116:
      knob_set(&b->decay, KEXP(0.04f, 0.6f), tm);
      board_decay(b, 1.0f / (sr * b->decay.v));
      board_absorb(b, sr);
      break;
    case 117:
      knob_set(&b->high, KEXP(0.05f, 0.7f), 127.0f - tm);
      board_absorb(b, sr);
      break;
    case 118:
      knob_set(&b->low, KEXP(20.0f, 700.0f), tm);
      b->a_lc = 1.0f / ((b->low.v * 6.2f) / sr + 1.0f);
      break;
    case 120:
      knob_set(&b->mix, KLIN(0.0f, 0x1.921fb6p+0f), tm);
      board_mix(b);
      break;
    default: break;
  }
}

/* One block of the soundboard on `in`: two outputs, alike while its width
 * is 0. */
static void board_run(le_tension_board* b, int32_t n, const float* in, float* out) {
  const float dg = sqrtf(b->F) * b->diff.v;
  const float s = 0.0f; /* the stereo width, which no control sets */
  for (int32_t j = 0; j < n; ++j) {
    const float x = in[j] + TINY;
    for (int32_t i = 0; i < 4; ++i) {
      float* L = b->line[i];
      const float tap = L[b->r[i]];
      const float v = fmaf(tap, dg, x + b->f[i]);
      L[b->w[i]] = v;
      L[b->r[i]] = fmaf(-v, dg, tap);
    }
    for (int32_t i = 0; i < 4; ++i) {
      const float y = b->line[i][b->p];
      b->h[i] = ((b->h[i] - b->prev[i]) + y) * b->a_lc;
      b->prev[i] = y;
      b->f[i] = fmaf(b->h[i], b->b[i], -(b->f[i] * b->a[i]));
    }
    const float sum = (b->f[1] + b->f[0]) + (b->f[2] + b->f[3]);
    const float diff = (((b->f[0] - b->f[1]) + b->f[2]) - b->f[3]) * s;
    out[j] = fmaf(diff + sum, b->wet.cur, b->dry.cur * in[j]) * 1.0f;
    ramp_tick(&b->dry);
    for (int32_t i = 0; i < 4; ++i) {
      b->w[i] = (b->w[i] + 1u) & BMASK;
      b->r[i] = (b->r[i] + 1u) & BMASK;
    }
    b->p = (b->p + 1u) & BMASK;
    ramp_tick(&b->wet);
  }
}

/* ---- a voice's block ---- */

/* The filter on the voice's mix, with its key, LFO, envelope and matrix
 * inputs. */
static void voice_filter(le_tension_voice* V, float sr, int32_t n) {
  float key[LE_TENSION_BLOCK_MAX];
  for (int32_t j = 0; j < n; ++j) key[j] = V->key;
  const tv_filter_in in = {V->mix_out, key,       V->lfo_out, V->env_out, V->lfo_out, V->env_out,
                           V->mm[7],   V->mm[8],  V->mm[9],   V->mm[10],  V->mm[11],  V->mm[12]};
  filter_run(&V->filt, in, sr, n, V->filt_out);
}

static tv_string_in string_in(const le_tension_voice* V) {
  const tv_string_in in = {V->gate, V->vel, V->ph_out1, V->trig, V->mm[5], V->vib_out};
  return in;
}

/* An active voice: every module in the engine's order. */
static void voice_run(le_tension* d, le_tension_voice* V, const float* clock) {
  const le_tension_ctl* p = &d->ctl;
  const float sr = (float)d->sample_rate;
  const int32_t n = d->block;
  /* the modulation matrix: each destination's pressure (and slide)
   * amount times its source, and their sum */
  V->mm[0] = 0.0f;
  for (int32_t k = 0; k < 12; ++k) {
    V->mm[1 + k] = fmaf(p->mm_amt[1][k], d->slide, p->mm_amt[0][k] * V->pressure);
    V->mm[13 + k] = p->mm_amt[0][k] + p->mm_amt[1][k];
  }
  /* keyboard and unison detune */
  const float k2 = keyboard(V, p, &d->rng);
  {
    const float m4 = V->mm[4] * 127.0f;
    if (m4 != V->dmod_m) {
      V->dmod_m = m4;
      V->dmod = c_expz(curve(0.001f, 1.0f), m4);
    }
  }
  V->key = fmaf(V->det_factor, d->o_detune + V->dmod, k2);
  /* the pitch handler, glide and vibrato */
  float w[LE_TENSION_BLOCK_MAX];
  pitch_handler_run(V, n, V->trig, V->key, w);
  glide_run(V, p, sr, n, V->ph_out1, V->gate, V->glide_out);
  vibrato_run(V, p, &d->rng, sr, d->cc1, n, V->gate, V->glide_out, V->mm[2], V->mm[3], V->vib_out);
  /* the string, the shifter, their crossfade */
  string_run(&V->s, &d->sp, (double)d->sample_rate, string_in(V), n, V->str_out);
  float sh[LE_TENSION_BLOCK_MAX];
  shifter_run(V, sr, n, V->str_out, V->ph_out1, V->ph_out2, sh);
  for (int32_t j = 0; j < n; ++j) {
    const float a = fmaf(w[j], V->str_out[j], TINY);
    const float b = fmaf(1.0f - w[j], sh[j], TINY);
    V->mix_out[j] = (a + TINY) + b;
  }
  /* the filter with its LFO and envelope, the amp */
  lfo_run(&V->lfo, n, V->trig, clock, V->mm[6], sr, V->lfo_out);
  env_run(&V->fenv, n, V->gate, V->vel, V->trig, sr, V->env_out, NULL);
  voice_filter(V, sr, n);
  amp_run(&V->amp, n, V->filt_out, V->mm[1], V->mm[13], V->amp_out);
}

/* An idle voice's turn after a parameter change: its glide, vibrato,
 * string, envelope, filter and amp run a block on what their inputs hold,
 * unheard. */
static void voice_visit(le_tension* d, le_tension_voice* V) {
  const le_tension_ctl* p = &d->ctl;
  const float sr = (float)d->sample_rate;
  const int32_t n = d->block;
  glide_run(V, p, sr, n, V->ph_out1, V->gate, V->glide_out);
  vibrato_run(V, p, &d->rng, sr, d->cc1, n, V->gate, V->glide_out, V->mm[2], V->mm[3], V->vib_out);
  string_run(&V->s, &d->sp, (double)d->sample_rate, string_in(V), n, V->str_out);
  env_run(&V->fenv, n, V->gate, V->vel, V->trig, sr, V->env_out, NULL);
  voice_filter(V, sr, n);
  amp_run(&V->amp, n, V->filt_out, V->mm[1], V->mm[13], V->amp_out);
}

/* A released voice's level follower on its filter's output: it ends
 * after HOLD samples under the threshold. */
static void voice_follow(le_tension* d, le_tension_voice* V, float thr) {
  for (int32_t j = 0; j < d->block; ++j) {
    V->follow = fmaf(V->follow, 0x1.e66666p-1f, V->filt_out[j] * 0x1.99999ap-5f);
    if (fabsf(V->follow) >= thr) {
      V->countdown = HOLD;
      if (!V->active) {
        V->active = 1;
        if (d->count < LE_TENSION_VOICE_SLOTS) d->count += 1;
      }
      return;
    }
    if (V->countdown >= 1) {
      V->countdown -= 1;
    } else if (V->active) {
      V->active = 0;
      if (d->count > 0) d->count -= 1;
    }
  }
}

/* ---- Segno's voice budget: a note faded with its unison copies ---- */

/* Slot v's note fades out, with its unison copies: their queued events
 * (a delayed copy's) go, the allocator frees the slot, a mono stack
 * empties. Returns the voices it fades. */
static int32_t fade_group(le_tension* d, int32_t v) {
  const int32_t C = d->copies > 0 ? d->copies : 1, S = LE_TENSION_VOICE_SLOTS / C, s = v % S;
  int32_t n = 0;
  for (int32_t w = s; w < LE_TENSION_VOICE_SLOTS; w += S) {
    le_tension_voice* V = &d->voices[w];
    V->q.n = 0;
    d->u_active[w] = 0;
    if (!V->active || V->fade_dir < 0) continue;
    if (V->fade_dir == 0) V->fade_left = LE_TENSION_FADE_BLOCKS * d->block;
    V->fade_dir = -1;
    n++;
  }
  if (d->a_poly <= 1) {
    memset(d->m_active, 0, sizeof(d->m_active));
    d->m_cur = d->m_count = 0;
  } else if (d->s_on[s] || d->s_sus[s]) {
    d->s_on[s] = d->s_sus[s] = 0;
    d->s_stamp[s] = d->stamp++;
    d->busy -= 1;
  }
  return n;
}

/* A fading voice given a new note fades back in, as a new start. */
static void fade_restrike(le_tension* d, int32_t v) {
  le_tension_voice* V = &d->voices[v];
  for (int32_t i = 0; i < V->q.n && V->q.ev[i].at < d->block; ++i) {
    if (V->q.ev[i].kind != EV_ON) continue;
    V->fade_dir = 1;
    d->v_start[v] = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
    return;
  }
}

/* A fading voice is heard through its fade's gain. */
static void fade_run(le_tension* d, le_tension_voice* V) {
  const int32_t n = d->block, len = LE_TENSION_FADE_BLOCKS * n;
  for (int32_t j = 0; j < n; ++j) {
    V->fade_left += V->fade_dir;
    if (V->fade_left < 0) V->fade_left = 0;
    if (V->fade_left > len) V->fade_left = len;
    V->amp_out[j] *= (float)V->fade_left / (float)len;
  }
  if (V->fade_dir > 0 && V->fade_left == len) V->fade_dir = 0;
}

static void voice_reset(le_tension* d, le_tension_voice* V);

/* A voice stopped by Segno (a fade's end, a cut): idle, its modules reset
 * and its string, shifter and connections silent. Its output connection
 * is left to the caller. */
static void voice_silence(le_tension* d, le_tension_voice* V) {
  V->active = 0;
  V->held = 0;
  V->follow = 0.0f;
  V->fade_dir = 0;
  V->fade_left = 0;
  voice_reset(d, V);
  memset(V->s.a, 0, sizeof(V->s.a));
  memset(V->s.b, 0, sizeof(V->s.b));
  memset(V->sh_buf, 0, sizeof(V->sh_buf));
  memset(V->str_out, 0, sizeof(V->str_out));
  memset(V->mix_out, 0, sizeof(V->mix_out));
  memset(V->filt_out, 0, sizeof(V->filt_out));
}

/* A voice whose fade has ended stops; its queue keeps what a new note
 * sent it, and this block's faded output is still summed. */
static void fade_end(le_tension* d, le_tension_voice* V) {
  if (V->active && d->count > 0) d->count -= 1;
  voice_silence(d, V);
}

/* The voices fading out. */
static int32_t faded(const le_tension* d) {
  int32_t n = 0;
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) n += d->voices[v].active && d->voices[v].fade_dir < 0;
  return n;
}

/* ---- the device's block ---- */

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

static void block(le_tension* d) {
  const int32_t n = d->block;
  const float sr = (float)d->sample_rate;
  /* the transport's 240-a-beat clock: it counts samples from the
   * engine's build at the song's tempo, and the transport's position does
   * not move it */
  float clock[LE_TENSION_BLOCK_MAX];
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
  /* the keys */
  orchestrate(d);
  for (int32_t s = 0; s < LE_TENSION_VOICE_SLOTS; ++s) d->slot_q[s].n = 0;
  if (d->notes_off) {
    d->notes_off = 0;
    notes_off(d);
  }
  for (int32_t i = 0; i < d->input_n; ++i) {
    if (d->input[i].kind == EV_MOD) {
      d->cc1 = (float)d->input[i].value;
      continue;
    }
    d->ev_at = d->input[i].at;
    clean_event(d, &d->input[i]);
  }
  d->input_n = 0;
  unison_route(d);
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    le_tension_voice* V = &d->voices[v];
    if (V->fade_dir < 0) fade_restrike(d, v);
    const tv_cv cv = voice_cv(V, n, d->bend_range);
    V->gate = cv.gate;
    V->trig = cv.trig;
    V->vel = cv.vel;
    V->pitch_nb = cv.pitch_nb;
    V->pitch_b = cv.pitch_b;
  }
  /* the voices' end threshold, from the damper and the finger */
  const float thr = d->sp.damper_on ? 0x1.47ae14p-8f : d->sp.term_on ? 0x1.a36e2ep-14f : 0x1.4f8b58p-17f;
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    le_tension_voice* V = &d->voices[v];
    if (!V->active) {
      if (v == d->rr && V->pending > 0) {
        voice_visit(d, V);
        V->pending = V->pending - n > 0 ? V->pending - n : 0;
        V->was_active = 1;
      }
      if (V->was_active) {
        V->was_active = 0;
        memset(V->str_out, 0, sizeof(V->str_out));
        memset(V->amp_out, 0, sizeof(V->amp_out));
      }
      continue;
    }
    V->was_active = 1;
    voice_run(d, V, clock);
    if (V->fade_dir != 0) fade_run(d, V);
    if (V->gate < 0.1f) {
      voice_follow(d, V, thr);
      if (!V->active) env_reset(&V->fenv);
    }
    /* Segno: a faded voice that has ended (or gone quiet first) stops */
    if (V->fade_dir < 0 && (V->fade_left == 0 || !V->active)) fade_end(d, V);
    if (V->pending > 0) V->pending = V->pending - n > 0 ? V->pending - n : 0;
  }
  d->rr = (d->rr + 1) & (LE_TENSION_VOICE_SLOTS - 1);
  /* the voices' sum, the body, a quarter, the stereo out's clip, times 4 */
  float sum[LE_TENSION_BLOCK_MAX], out[LE_TENSION_BLOCK_MAX];
  for (int32_t j = 0; j < n; ++j) {
    float x = d->voices[0].amp_out[j] + TINY;
    for (int32_t v = 1; v < LE_TENSION_VOICE_SLOTS; ++v) x = x + d->voices[v].amp_out[j];
    sum[j] = x;
  }
  const float* body = sum;
  if (d->body_preset > 0) {
    board_run(&d->board, n, sum, out);
    body = out;
  }
  for (int32_t j = 0; j < n; ++j) {
    const float y = d->body_g.cur * body[j];
    ramp_tick(&d->body_g);
    const float q = y * 0.25f;
    d->blk_l[j] = d->blk_r[j] = soft_clip(q) * 4.0f;
    /* Segno: the output's follower, for when the device may stop */
    d->tail_env = fmaf(d->tail_env, 0x1.e66666p-1f, q * 0x1.99999ap-5f);
  }
  if (d->count != 0 || fabsf(d->tail_env) >= 0x1.4f8b58p-17f) {
    d->tail_active = 1;
    d->tail_count = d->sample_rate / 2;
  } else if (d->tail_count > 0) {
    d->tail_count = d->tail_count > n ? d->tail_count - n : 0;
  } else {
    d->tail_active = 0;
  }
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) queue_advance(&d->voices[v].q, n);
}

/* ---- the parameters to the engine ---- */

static float vfv(const float* v, int32_t p) { return v[p]; }

/* A preset's value as the engine takes it: link
 * `i` of 130 (bipolar amounts as a magnitude and a sign, the voices as a
 * count and a mono flag, the filter type as a family and a slope, the
 * LFO's division with its switch, the body as off or its type). */
static float live_value(const float* v, int32_t i) {
  /* the links in the parameters' order, by kind: 0 the value, 1 its
   * magnitude, 2 its sign */
  static const int16_t kPlain[][3] = {
      {5, LE_TENSION_FINE_TUNE, 0},           {8, LE_TENSION_PRIORITY, 0},
      {9, LE_TENSION_UNISON_DETUNE, 0},       {10, LE_TENSION_UNISON_DELAY, 0},
      {11, LE_TENSION_STRETCH, 0},            {12, LE_TENSION_ERROR, 0},
      {24, LE_TENSION_EXC_POS, 0},            {25, LE_TENSION_EXC_POS_ABS, 0},
      {26, LE_TENSION_EXC_POS_KEY, 1},        {27, LE_TENSION_EXC_POS_KEY, 2},
      {28, LE_TENSION_EXC_POS_VEL, 1},        {29, LE_TENSION_EXC_POS_VEL, 2},
      {30, LE_TENSION_DAMPER_POS, 0},         {31, LE_TENSION_DAMPER_POS_ABS, 0},
      {32, LE_TENSION_DAMPER_POS_KEY, 1},     {33, LE_TENSION_DAMPER_POS_KEY, 2},
      {34, LE_TENSION_DAMPER_POS_VEL, 1},     {35, LE_TENSION_DAMPER_POS_VEL, 2},
      {36, LE_TENSION_EXC_ON, 0},             {37, LE_TENSION_EXC_TYPE, 0},
      {38, LE_TENSION_EXC_X, 0},              {39, LE_TENSION_EXC_X_KEY, 1},
      {40, LE_TENSION_EXC_X_KEY, 2},          {41, LE_TENSION_EXC_X_VEL, 1},
      {42, LE_TENSION_EXC_X_VEL, 2},          {43, LE_TENSION_EXC_STIFF, 0},
      {44, LE_TENSION_EXC_STIFF_KEY, 1},      {45, LE_TENSION_EXC_STIFF_KEY, 2},
      {46, LE_TENSION_EXC_STIFF_VEL, 1},      {47, LE_TENSION_EXC_STIFF_VEL, 2},
      {48, LE_TENSION_EXC_VEL, 0},            {49, LE_TENSION_EXC_VEL_KEY, 1},
      {50, LE_TENSION_EXC_VEL_KEY, 2},        {51, LE_TENSION_EXC_VEL_VEL, 1},
      {52, LE_TENSION_EXC_VEL_VEL, 2},        {53, LE_TENSION_EXC_DAMPING, 0},
      {54, LE_TENSION_PICKUP_ON, 0},          {55, LE_TENSION_PICKUP_POS, 0},
      {56, LE_TENSION_DAMPER_ON, 0},          {57, LE_TENSION_DAMPER_MASS, 0},
      {58, LE_TENSION_DAMPER_MASS_KEY, 1},    {59, LE_TENSION_DAMPER_MASS_KEY, 2},
      {60, LE_TENSION_DAMPER_STIFF, 0},       {61, LE_TENSION_DAMPER_STIFF_KEY, 1},
      {62, LE_TENSION_DAMPER_STIFF_KEY, 2},   {63, LE_TENSION_DAMPER_VEL, 0},
      {64, LE_TENSION_DAMPER_VEL_KEY, 1},     {65, LE_TENSION_DAMPER_VEL_KEY, 2},
      {66, LE_TENSION_DAMPER_DAMPING, 0},     {67, LE_TENSION_DAMPER_GATED, 0},
      {68, LE_TENSION_STRING_DAMPING, 0},     {69, LE_TENSION_STRING_DAMPING_KEY, 1},
      {70, LE_TENSION_STRING_DAMPING_KEY, 2}, {71, LE_TENSION_STRING_DECAY, 0},
      {72, LE_TENSION_STRING_DECAY_KEY, 1},   {73, LE_TENSION_STRING_DECAY_KEY, 2},
      {74, LE_TENSION_STRING_RATIO, 0},       {75, LE_TENSION_STRING_INHARM, 0},
      {76, LE_TENSION_TERM_ON, 0},            {77, LE_TENSION_TERM_FINGER_STIFF, 0},
      {78, LE_TENSION_TERM_FINGER_FORCE, 0},  {79, LE_TENSION_TERM_FINGER_FORCE_KEY, 1},
      {80, LE_TENSION_TERM_FINGER_FORCE_KEY, 2}, {81, LE_TENSION_TERM_FINGER_FORCE_VEL, 1},
      {82, LE_TENSION_TERM_FINGER_FORCE_VEL, 2}, {83, LE_TENSION_TERM_FRET_STIFF, 0},
      {84, LE_TENSION_LFO_ON, 0},             {85, LE_TENSION_LFO_WAVE, 0},
      {87, LE_TENSION_LFO_DELAY, 0},          {88, LE_TENSION_LFO_SPEED, 0},
      {89, LE_TENSION_LFO_FADE, 0},           {90, LE_TENSION_FILTER_ON, 0},
      {93, LE_TENSION_FILTER_CUTOFF, 0},      {94, LE_TENSION_FILTER_KEY_CUTOFF, 1},
      {95, LE_TENSION_FILTER_KEY_CUTOFF, 2},  {96, LE_TENSION_FILTER_LFO_CUTOFF, 1},
      {97, LE_TENSION_FILTER_LFO_CUTOFF, 2},  {98, LE_TENSION_FILTER_ENV_CUTOFF, 1},
      {99, LE_TENSION_FILTER_ENV_CUTOFF, 2},  {100, LE_TENSION_FILTER_Q, 0},
      {101, LE_TENSION_FILTER_KEY_Q, 1},      {102, LE_TENSION_FILTER_KEY_Q, 2},
      {103, LE_TENSION_FILTER_LFO_Q, 1},      {104, LE_TENSION_FILTER_LFO_Q, 2},
      {105, LE_TENSION_FILTER_ENV_Q, 1},      {106, LE_TENSION_FILTER_ENV_Q, 2},
      {107, LE_TENSION_FENV_ON, 0},           {108, LE_TENSION_FENV_ATTACK, 0},
      {109, LE_TENSION_FENV_DECAY, 0},        {110, LE_TENSION_FENV_SUSTAIN, 0},
      {111, LE_TENSION_FENV_RELEASE, 0},      {112, LE_TENSION_FENV_ATTACK_VEL, 0},
      {113, LE_TENSION_FENV_VEL, 0},          {115, LE_TENSION_BODY_SIZE, 0},
      {116, LE_TENSION_BODY_DECAY, 0},        {117, LE_TENSION_BODY_HIGH_CUT, 0},
      {118, LE_TENSION_BODY_LOW_CUT, 0},      {119, LE_TENSION_BODY_LEVEL, 0},
      {120, LE_TENSION_BODY_MIX, 0},          {121, LE_TENSION_NOTE_BEND_RANGE, 0},
      {122, LE_TENSION_PRESSURE_TARGET1, 0},  {123, LE_TENSION_PRESSURE_AMOUNT1, 0},
      {124, LE_TENSION_PRESSURE_TARGET2, 0},  {125, LE_TENSION_PRESSURE_AMOUNT2, 0},
      {126, LE_TENSION_SLIDE_TARGET1, 0},     {127, LE_TENSION_SLIDE_AMOUNT1, 0},
      {128, LE_TENSION_SLIDE_TARGET2, 0},     {129, LE_TENSION_SLIDE_AMOUNT2, 0},
  };
  if (i >= 13 && i <= 23) return vfv(v, LE_TENSION_VIBRATO_ON + (i - 13)); /* in the stored order */
  switch (i) {
    case 0: return fmaxf(v[LE_TENSION_POLYPHONY] - 1.0f, 0.0f);
    case 1: return v[LE_TENSION_BEND_RANGE] / 12.0f;
    case 2: return 0.0f;
    case 3: return v[LE_TENSION_OCTAVE] + 3.0f;
    case 4: return v[LE_TENSION_TRANSPOSE] + 12.0f;
    case 6: return v[LE_TENSION_UNISON_ON] != 0.0f ? v[LE_TENSION_UNISON] + 1.0f : 0.0f;
    case 7: return v[LE_TENSION_POLYPHONY] != 0.0f ? 1.0f : 0.0f;
    case 86: return v[LE_TENSION_LFO_SYNC_ON] != 0.0f ? v[LE_TENSION_LFO_SYNC] + 1.0f : 0.0f;
    case 91: return floorf(v[LE_TENSION_FILTER_TYPE] * 0.5f);
    case 92: return v[LE_TENSION_FILTER_TYPE] - 2.0f * floorf(v[LE_TENSION_FILTER_TYPE] * 0.5f);
    case 114: return v[LE_TENSION_BODY_ON] != 0.0f ? v[LE_TENSION_BODY_TYPE] + 1.0f : 0.0f;
    default: break;
  }
  for (size_t k = 0; k < sizeof(kPlain) / sizeof(kPlain[0]); ++k) {
    if (kPlain[k][0] != i) continue;
    const float x = v[kPlain[k][1]];
    return kPlain[k][2] == 1 ? fabsf(x) : kPlain[k][2] == 2 ? (x < 0.0f ? 1.0f : 0.0f) : x;
  }
  return 0.0f;
}

static void pending_all(le_tension* d) {
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    if (d->voices[v].pending < 2048) d->voices[v].pending = 2048;
  }
}

static const float kPolyList[9] = {2, 4, 8, 12, 16, 20, 24, 28, 32};

static void glide_all(le_tension* d) {
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) glide_coef(&d->voices[v], &d->ctl, (float)d->sample_rate);
}

/* The knobs' values into the modules that hold them. */
static void apply_ctl(le_tension* d) {
  le_tension_ctl* p = &d->ctl;
  p->fine = p->k_fine.v;
  p->stretch = p->k_stretch.v;
  p->error = p->k_error.v;
  p->vib_rate = p->k_vib[0].v;
  p->vib_fade = p->k_vib[1].v, p->vib_fade_m = p->k_vib[1].m;
  p->vib_amount = p->k_vib[2].v, p->vib_amount_m = p->k_vib[2].m;
  p->vib_error = p->k_vib[3].v;
  p->vib_delay = p->k_vib[4].v;
  p->vib_wheel = p->k_vib[5].v, p->vib_wheel_m = p->k_vib[5].m;
}

static void apply_lfo(le_tension* d, int32_t k) {
  const float sr = (float)d->sample_rate;
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    le_tension_lfo* l = &d->voices[v].lfo;
    if (k == 0) {
      l->rate = d->ctl.k_lfo[0].v;
    } else if (k == 1) {
      const float dl = d->ctl.k_lfo[1].v;
      if (l->df_state == 1 && l->df_dlen > 0) {
        const float q = (float)l->df_dcnt / (float)l->df_dlen;
        if (q > 0.0f) l->df_dcnt = (int32_t)((q * dl) * sr);
      }
      l->delay = dl;
      lfo_delay_len(l, sr);
    } else {
      const float fd = d->ctl.k_lfo[2].v;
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
    }
  }
}

/* The filter envelope's knob k (0 attack, 1 decay, 2 sustain, 3 release,
 * 4 attack < velocity, 5 velocity) into every voice's. */
static void apply_env(le_tension* d, int32_t k) {
  static const int32_t kId[6] = {1, 2, 3, 5, 7, 6};
  const float sr = (float)d->sample_rate;
  const float x = d->ctl.k_env[k].v;
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    le_tension_env* e = &d->voices[v].fenv;
    float* f = k == 0 ? &e->attack : k == 1 ? &e->decay : k == 2 ? &e->sustain : k == 3 ? &e->release
             : k == 4 ? &e->attack_mod : &e->amp_mod;
    env_knob(e, kId[k], f, x, sr);
  }
}

static const tv_kdef kVibDef[6] = {FLIN(0.25f, 10.0f),           FEXPZ(0.05f, 5.0f), FEXPZ(0.0002f, 0x1.555556p-3f),
                                   FLIN(0.0f, 0.2f),             FEXPZ(0.05f, 5.0f), FEXP(0.0002f, 0x1.555556p-3f)};
static const tv_kdef kLfoDef[3] = {FEXP(3.0f, 1000.0f), FEXP(0.2f, 5.0f), FEXP(0.2f, 5.0f)};
static const tv_kdef kEnvDef[6] = {FEXP(0.005f, 15.0f), FEXP(0.005f, 15.0f), FLIN(0.0f, 1.0f),
                                   FEXP(0.005f, 15.0f), FLIN(0.0f, 8.0f),    FLIN(0.0f, 8.0f)};
#define KFINE FLIN(-0.04166667f, 0.04166667f)
#define KSTRETCH FLIN(0.992f, 1.008f)
#define KERROR FLIN(0.0f, 0.02f)

/* The filter's amount links through the engine's adapter: 94..106 to
 * key, LFO, envelope to cutoff, then to Q, as magnitude and sign. */
static void send_filter_amount(le_tension* d, int32_t i, float v, float m) {
  static const int8_t kSlot[13] = {0, 0, 1, 1, 2, 2, -1, 3, 3, 4, 4, 5, 5};
  const int32_t slot = kSlot[i - 94];
  const int mag = i < 100 ? ((i - 94) & 1) == 0 : ((i - 101) & 1) == 0;
  if (mag) d->f_mag[slot] = slot == 2 ? c_quad(0.0f, 16.0f, m) : c_sq(0.0f, 4.0f, m);
  else d->f_sign[slot] = v <= 0.5f ? 1.0f : -1.0f;
  const float x = d->f_mag[slot] * d->f_sign[slot];
  for (int32_t vi = 0; vi < LE_TENSION_VOICE_SLOTS; ++vi) {
    le_tension_filter* f = &d->voices[vi].filt;
    le_tension_ramp* t = slot == 0 ? &f->kbd_cut : slot == 1 ? &f->lfo_cut : slot == 2 ? &f->env_cut
                       : slot == 3 ? &f->kbd_q : slot == 4 ? &f->lfo_q : &f->env_q;
    smooth_to(t, x);
  }
}

/* The body's preset: 0 off, else the soundboard's type + 1. */
static void send_body(le_tension* d, float v) {
  const int32_t n = clampi(v, 4);
  if (n == d->body_preset) return;
  d->body_preset = n;
  if (n > 0) {
    d->board.type = n - 1;
    board_rebuild(&d->board, (float)d->sample_rate);
  }
}

/* Link `i` (0..129) taking the value `v`. */
static void send(le_tension* d, int32_t i, float v) {
  le_tension_ctl* p = &d->ctl;
  const float sr = (float)d->sample_rate;
  const float m = knob_m(v);
  int pend = 1;
  d->live[i] = v;
  switch (i) {
    case 0:
    case 7: {
      const float P = d->live[7] == 0.0f ? 1.0f : (f2i(d->live[0]) <= 8 && f2i(d->live[0]) >= 0 ? kPolyList[f2i(d->live[0])] : 32.0f);
      if (P != d->o_poly) {
        d->o_poly = P;
        d->o_dirty = 1;
        d->u_flush = 1;
      }
      pend = 0;
      break;
    }
    case 1: d->bend_range = clampf(v, 0.0f, 1.0f), pend = 0; break;
    case 2: pend = 0; break;
    case 3: p->oct = clampi(v, 6) - 3; break;
    case 4: p->semi = clampi(v, 24) - 12; break;
    case 5: knob_set(&p->k_fine, KFINE, m), apply_ctl(d); break;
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
      const float mm = clampf(v, 0.0f, 1.0f) * 127.0f;
      if (i == 9) d->o_detune = c_expz(curve(0.001f, 1.0f), mm);
      else d->o_delay = c_expz(curve(0.002f, 0.1f), mm);
      pend = 0;
      break;
    }
    case 11: knob_set(&p->k_stretch, KSTRETCH, m), apply_ctl(d); break;
    case 12: knob_set(&p->k_error, KERROR, m), apply_ctl(d); break;
    case 13: p->vib_on = clampi(v, 1); break;
    case 14: case 15: case 16: case 17: case 18: case 19: {
      /* speed, fade-in, amount, error, delay, mod wheel */
      const int32_t k = i - 14;
      knob_set(&p->k_vib[k], kVibDef[k], m);
      apply_ctl(d);
      break;
    }
    case 20: p->glide_on = clampi(v, 1); break;
    case 21:
      p->glide_t = (float)(le_exp((double)m * 0.08) * 0.001);
      glide_all(d);
      break;
    case 22: {
      const int32_t f = clampi(v, 1) != 0;
      if (f != p->glide_prop_cst) {
        p->glide_prop_cst = f;
        for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) {
          le_tension_voice* V = &d->voices[k];
          V->pg_d = 1.0f;
          V->pg_a = fminf(0x1.921fb6p+2f / (sr * p->glide_t), 1.0f);
          V->pg_am1 = V->pg_a - 1.0f;
        }
      }
      break;
    }
    case 23:
      p->glide_legato = clampi(v, 1) != 0;
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].pg_cnt = 1000;
      break;
    case 37: {
      /* the exciter's type, then its three knobs again from their last
       * values, to the new exciter's parameters */
      d->sp.type = exc_type(clampi(v, 3));
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].s.bow_f = 0.0;
      static const int8_t kAgain[3] = {38, 43, 48};
      for (int32_t k = 0; k < 3; ++k) send_string(d, kAgain[k], d->live[kAgain[k]], knob_m(d->live[kAgain[k]]));
      break;
    }
    case 84: {
      const int32_t on = clampi(v, 1);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].lfo.on = on;
      break;
    }
    case 85: {
      const int32_t w = clampi(v, 4);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].lfo.wave = w;
      break;
    }
    case 86: {
      const int32_t s = clampi(v, 24);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].lfo.steps = s;
      break;
    }
    case 87: if (knob_set(&p->k_lfo[1], kLfoDef[1], m)) apply_lfo(d, 1); break;
    case 88: if (knob_set(&p->k_lfo[0], kLfoDef[0], m)) apply_lfo(d, 0); break;
    case 89: if (knob_set(&p->k_lfo[2], kLfoDef[2], m)) apply_lfo(d, 2); break;
    case 90: {
      const int32_t on = clampi(v, 1);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].filt.on = on;
      break;
    }
    case 91:
    case 92: {
      const int32_t t = i == 91 ? clampi(v, 5) : clampi(v, 1);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) {
        le_tension_filter* f = &d->voices[k].filt;
        int32_t* field = i == 91 ? &f->type : &f->resp;
        if (*field != t) {
          *field = t;
          f->reset_state = 1;
        }
      }
      break;
    }
    case 93:
      /* the adapter's own knob takes the step (a step it holds already
       * leaves its value), and its value goes to the filter */
      knob_set(&d->a_cut, FEXP(30.0f, 22000.0f), m);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) smooth_to(&d->voices[k].filt.cutoff, d->a_cut.v);
      break;
    case 100:
      knob_set(&d->a_q, FEXP(0.1f, 120.0f), m);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) smooth_to(&d->voices[k].filt.res, d->a_q.v);
      break;
    case 107: {
      const int32_t on = clampi(v, 1);
      for (int32_t k = 0; k < LE_TENSION_VOICE_SLOTS; ++k) d->voices[k].fenv.on = on;
      break;
    }
    case 108: case 109: case 110: case 111: case 112: case 113: {
      /* attack, decay, sustain, release, attack < velocity, velocity */
      const int32_t k = i - 108;
      if (knob_set(&p->k_env[k], kEnvDef[k], m)) apply_env(d, k);
      break;
    }
    case 114: send_body(d, v); break;
    case 119: {
      const float t = c_sq(0.0f, 2.0f, m);
      if (m != d->body_level.m) {
        d->body_level.m = m;
        d->body_level.v = t;
        ramp_to(&d->body_g, t);
      }
      break;
    }
    case 121: d->note_bend = v * 0x1.555556p-4f, pend = 0; break;
    case 122: case 123: case 124: case 125: case 126: case 127: case 128: case 129: {
      for (int32_t s = 0; s < 2; ++s) {
        const int32_t d1 = f2i(d->live[122 + 4 * s]), d2 = f2i(d->live[124 + 4 * s]);
        for (int32_t k = 0; k < 12; ++k) {
          float a = d1 == k + 1 ? d->live[123 + 4 * s] : 0.0f;
          if (d2 == k + 1) a = a + d->live[125 + 4 * s];
          p->mm_amt[s][k] = a;
        }
      }
      pend = 0;
      break;
    }
    default:
      if (i >= 24 && i <= 83) send_string(d, i, v, m);
      else if (i >= 94 && i <= 106) send_filter_amount(d, i, v, m);
      else if (i >= 115 && i <= 120) board_send(&d->board, i, v, m, sr);
      break;
  }
  if (pend) pending_all(d);
}

/* The filter adapter's knobs as it builds them: 1000 Hz and Q 1. */
static void adapter_init(le_tension* d) {
  knob_text(&d->a_cut, FEXP(30.0f, 22000.0f), 1000.0f);
  knob_text(&d->a_q, FEXP(0.1f, 120.0f), 1.0f);
}

/* The engine's saved state, read back after its rebuild for the sample
 * rate: every value it saves, at six figures. */
static void reload(le_tension* d) {
  adapter_init(d);
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    le_tension_filter* f = &d->voices[v].filt;
    f->cutoff.cur = f->cutoff.tgt = round6(f->cutoff.tgt);
    f->res.cur = f->res.tgt = round6(f->res.tgt);
    f->cutoff.cnt = f->res.cnt = 0;
  }
  for (int32_t i = 0; i < STRING_KNOBS; ++i) knob_reload(sknob(&d->sp, i), kStringKnobs[i].def);
  le_tension_ctl* p = &d->ctl;
  knob_reload(&p->k_fine, KFINE);
  knob_reload(&p->k_stretch, KSTRETCH);
  knob_reload(&p->k_error, KERROR);
  for (int32_t k = 0; k < 6; ++k) knob_reload(&p->k_vib[k], kVibDef[k]);
  for (int32_t k = 0; k < 3; ++k) knob_reload(&p->k_lfo[k], kLfoDef[k]);
  for (int32_t k = 0; k < 6; ++k) knob_reload(&p->k_env[k], kEnvDef[k]);
  apply_ctl(d);
  for (int32_t k = 0; k < 3; ++k) apply_lfo(d, k);
  for (int32_t k = 0; k < 6; ++k) apply_env(d, k);
  le_tension_board* b = &d->board;
  knob_reload(&b->size, KLIN(0.0f, 1.0f));
  knob_reload(&b->decay, KEXP(0.04f, 0.6f));
  knob_reload(&b->low, KEXP(20.0f, 700.0f));
  knob_reload(&b->high, KEXP(0.05f, 0.7f));
  knob_reload(&b->diff, KLIN(-0.01f, -0.95f));
  knob_reload(&b->mix, KLIN(0.0f, 0x1.921fb6p+0f));
  b->F = round6(b->F);
  b->dry.cur = b->dry.tgt = le_cosf(b->mix.v), b->dry.cnt = 0;
  b->wet.cur = b->wet.tgt = le_sinf(b->mix.v) * 0x1.666666p-2f, b->wet.cnt = 0;
  board_rebuild(b, (float)d->sample_rate);
  /* the body's level snaps to its saved value; the level control, at a
   * step of its own, comes back as a ramp */
  d->body_level.v = round6(d->body_level.v);
  {
    /* the square curve's step from a value */
    const float q = d->body_level.v / 2.0f;
    d->body_level.m = q > 0.24999f && q < 0.25001f ? 64.0f : (float)f2i(fmaf(sqrtf(q), 127.0f, 0x1.99999ap-2f));
  }
  d->body_g.cur = d->body_g.tgt = d->body_level.v;
  d->body_g.cnt = 0;
}

/* ---- set up ---- */

/* The filter envelope as the engine's patch leaves it: every segment
 * straight, sustain held, no loop. */
static void env_patch(le_tension_env* e, float sr) {
  env_init(e, 1, sr);
  /* the engine's own settings, then its patch text */
  env_knob(e, 4, &e->sustain_time, 1000.0f, sr);
  for (int32_t s = 0; s < 4; ++s) env_iknob(e, 8 + s, &e->lin[s], 0, sr);
  env_iknob(e, 13, &e->legato, 0, sr);
  env_iknob(e, 14, &e->free_run, 0, sr);
  env_iknob(e, 15, &e->loop, 0, sr);
  env_knob(e, 1, &e->attack, 0.1f, sr);
  env_knob(e, 2, &e->decay, 0.1f, sr);
  env_knob(e, 3, &e->sustain, 1.0f, sr);
  env_knob(e, 5, &e->release, 0.1f, sr);
  env_knob(e, 6, &e->amp_mod, 0.0f, sr);
  env_knob(e, 7, &e->attack_mod, 0.0f, sr);
  e->on = 0;
}

static void voice_init(le_tension_voice* V, int32_t v, float sr) {
  memset(V, 0, sizeof(*V));
  V->note = 60;
  string_init(&V->s, (double)sr);
  pitch_handler_init(V, sr);
  V->ph_reset = 1;
  lfo_init(&V->lfo, 0x9e3779b9u * (uint32_t)(v + 1), sr);
  filter_init(&V->filt, 1, sr);
  env_patch(&V->fenv, sr);
  amp_init(&V->amp, sr);
  V->vib_stage = 2;
  V->vib_rf = 1.0f;
  V->pg_d = 1.0f;
  V->pg_cnt = 1000;
  V->pending = 2048;
  V->dmod = 0.0f;
  V->dmod_m = -1.0f;
}

/* The module resets the engine runs after loading its patch. */
static void voice_reset(le_tension* d, le_tension_voice* V) {
  const float sr = (float)d->sample_rate;
  string_reset(&V->s);
  V->ph_reset = 1;
  lfo_reset(&V->lfo, sr);
  env_reset(&V->fenv);
  filter_reset(&V->filt);
  amp_reset(&V->amp);
}

int32_t le_tension_init(le_tension* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  memset(d, 0, sizeof(*d));
  const float sr = (float)sample_rate;
  d->sample_rate = sample_rate;
  d->block = (int32_t)fma(0.001, (double)sample_rate, 0.5);
  if (d->block < 1) d->block = 1;
  if (d->block > LE_TENSION_BLOCK_MAX) d->block = LE_TENSION_BLOCK_MAX;
  d->bpm = 120.0f;
  d->voice_limit = LE_TENSION_VOICE_SLOTS;
  le_tension_seed(d, 1u);
  shifter_tables();
  string_par_init(&d->sp);
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) voice_init(&d->voices[v], v, sr);
  for (int32_t p = 0; p < LE_TENSION_PARAMS; ++p) d->values[p] = param_def(p).def;
  le_tension_ctl* p = &d->ctl;
  knob_text(&p->k_fine, KFINE, 0.0f);
  knob_text(&p->k_stretch, KSTRETCH, 1.0f);
  knob_text(&p->k_error, KERROR, 0.0f);
  static const float kVibText[6] = {5.00984f, 0.2f, 0.01f, 0.0f, 0.2f, 0.01f};
  for (int32_t k = 0; k < 6; ++k) knob_text(&p->k_vib[k], kVibDef[k], kVibText[k]);
  knob_text(&p->k_lfo[0], kLfoDef[0], 120.0f);
  knob_text(&p->k_lfo[1], kLfoDef[1], 0.0f);
  knob_text(&p->k_lfo[2], kLfoDef[2], 0.0f);
  static const float kEnvText[6] = {0.1f, 0.1f, 1.0f, 0.1f, 0.0f, 0.0f};
  for (int32_t k = 0; k < 6; ++k) knob_text(&p->k_env[k], kEnvDef[k], kEnvText[k]);
  apply_ctl(d);
  for (int32_t k = 0; k < 3; ++k) apply_lfo(d, k);
  p->glide_prop_cst = 1;
  p->glide_t = 0.19637f;
  d->o_poly = 16.0f;
  d->o_unison = 1.0f;
  d->o_detune = 0.005f;
  d->o_dirty = 1;
  d->a_poly = 8;
  d->m_priority = 2;
  d->bend_range = 1.0f / 6.0f;
  for (int32_t k = 0; k < 6; ++k) d->f_sign[k] = 1.0f;
  /* the filter adapter's knobs, read back from the filter's patch before
   * the first values arrive */
  knob_text(&d->a_cut, FEXP(30.0f, 22000.0f), 295.001f);
  knob_text(&d->a_q, FEXP(0.1f, 120.0f), 0.361116f);
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) glide_coef(&d->voices[v], p, sr);
  board_init(&d->board, sr);
  d->body_preset = 3;
  d->board.type = 2;
  knob_text(&d->body_level, FLIN(0.0f, 2.0f), 0.492157f);
  ramp_init(&d->body_g, 0.492157f, 4000);
  /* the engine resets every module after loading its patch */
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) voice_reset(d, &d->voices[v]);
  return 0;
}

/* The engine seeds the stream as it builds itself and draws 128 values
 * at once (for a table nothing reads). A seed that is a multiple of
 * 2^31 - 1 draws 0 once, then starts over as a zero seed does. */
void le_tension_seed(le_tension* d, uint32_t seed) {
  if (d == NULL) return;
  d->rng = seed;
  for (int32_t k = 0; k < 128; ++k) (void)tv_rand(&d->rng);
}

void le_tension_set_values(le_tension* d, const float* values) {
  if (d == NULL || values == NULL) return;
  float old[LE_TENSION_PARAMS];
  memcpy(old, d->values, sizeof(old));
  for (int32_t p = 0; p < LE_TENSION_PARAMS; ++p) d->values[p] = le_tension_clamp(p, values[p]);
  if (!d->loaded) {
    /* Every value arrives at load; the engine, built at 44.1 kHz, then
     * rebuilds itself for any other sample rate from its state saved as
     * text and takes them all again. A new exciter type takes the three
     * exciter knobs again from their last values, which at the first load
     * are none yet: step 0 (the read-back skips them; the hammer's mass
     * takes the preset's step, not the patch's value, where the two steps
     * are the same) */
    for (int32_t i = 0; i < LE_TENSION_LINKS; ++i) {
      if (i != 2) send(d, i, live_value(d->values, i));
    }
    if (d->sample_rate == 44100) {
      /* built at this rate already: the engine only resets */
      for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) voice_reset(d, &d->voices[v]);
      d->loaded = 1;
      return;
    }
    reload(d);
    for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) voice_reset(d, &d->voices[v]);
    for (int32_t i = 0; i < LE_TENSION_LINKS; ++i) {
      if (i != 2) send(d, i, d->live[i]);
    }
    d->loaded = 1;
    return;
  }
  for (int32_t i = 0; i < LE_TENSION_LINKS; ++i) {
    const float v = live_value(d->values, i);
    if (i == 2 || v == live_value(old, i)) continue;
    send(d, i, v);
  }
}

void le_tension_set_tempo(le_tension* d, float bpm) {
  if (d != NULL && bpm > 0.0f && bpm == bpm) d->bpm = bpm;
}

/* ---- the keys ---- */

/* The key `origin` holds on `note`, or -1. */
static int32_t key_find(const le_tension* d, uint32_t origin, int32_t note) {
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->keys[i].origin == origin && d->keys[i].note == note) return i;
  }
  return -1;
}

int32_t le_tension_note_on(le_tension* d, uint32_t origin, int32_t note, float velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || !(velocity >= 1.0f && velocity <= 127.0f)) return -1;
  if (!input_room(d, 2)) return -1; /* Segno: no room before the next block */
  /* Segno: a new key past the table could never be released: refused */
  const int frees = !chord && le_tension_held(d, origin);
  if (d->keys_n >= LE_TENSION_HELD_MAX && !frees && key_find(d, origin, note) < 0) return -1;
  /* a chord's notes share their origin, and each holds its key */
  if (!chord) le_tension_note_off(d, origin);
  if (key_find(d, origin, note) < 0) d->keys[d->keys_n++] = (le_tension_key){origin, note};
  input_push(d, EV_ON, note, (int32_t)velocity, 0.0f);
  return 0;
}

/* Every key `origin` holds is let go, in the order they were struck. */
void le_tension_note_off(le_tension* d, uint32_t origin) {
  if (d == NULL) return;
  int32_t k = 0;
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->keys[i].origin == origin) input_push(d, EV_OFF, d->keys[i].note, 64, 0.0f);
    else d->keys[k++] = d->keys[i];
  }
  d->keys_n = k;
}

int32_t le_tension_sustain(le_tension* d, uint32_t origin, int on) {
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
  if (d->sustain_n >= LE_TENSION_SUSTAIN_MAX || (d->sustain_n == 0 && !input_room(d, 2))) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  if (d->sustain_n == 1) input_push(d, EV_SUSTAIN, 0, 127, 0.0f);
  return 0;
}

void le_tension_expression(le_tension* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  if (kind == LE_SYNTH_SLIDE) {
    d->slide = clampf(value, 0.0f, 1.0f);
  } else if (kind == LE_SYNTH_BEND) {
    /* a 14-bit bend, as the engine scales it */
    int32_t i = (int32_t)lrintf(clampf(value, -1.0f, 1.0f) * 8192.0f);
    if (i > 8191) i = 8191;
    input_expression(d, EV_BEND, 0, (i >= 0 ? 0x1.0008p-13f : 0x1.0p-13f) * (float)i);
  } else if (kind == LE_SYNTH_MOD) {
    input_expression(d, EV_MOD, (int32_t)lrintf(clampf(value, 0.0f, 1.0f) * 127.0f), 0.0f);
  } else if (kind == LE_SYNTH_PRESSURE) {
    input_expression(d, EV_PRESSURE, 0, (float)lrintf(clampf(value, 0.0f, 1.0f) * 127.0f) * C127);
  }
}

void le_tension_release_matching(le_tension* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) le_tension_sustain(d, d->sustain[i], 0);
  }
  for (int32_t i = d->keys_n - 1; i >= 0; --i) {
    if (i < d->keys_n && (d->keys[i].origin & mask) == value) le_tension_note_off(d, d->keys[i].origin);
  }
}

int32_t le_tension_held(const le_tension* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->keys[i].origin == origin) return 1;
  }
  return 0;
}

void le_tension_set_voice_limit(le_tension* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_TENSION_VOICE_SLOTS ? LE_TENSION_VOICE_SLOTS : limit;
  d->o_dirty = 1; /* the unison copies it allows, at the next block */
  while (le_tension_active(d) > d->voice_limit) {
    if (!le_tension_fade_oldest(d, 0)) break;
  }
}

void le_tension_share_clock(le_tension* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

/* Whether voice v's note is let go: released, or held on by the sustain
 * pedal (no key holds it). A note's unison copies share its slot; in Mono
 * the note is let go once no key is down. */
static int voice_let_go(const le_tension* d, int32_t v) {
  const int32_t C = d->copies > 0 ? d->copies : 1, s = v % (LE_TENSION_VOICE_SLOTS / C);
  if (d->a_poly > 1 && !d->s_on[s]) return 1;
  for (int32_t i = 0; i < d->keys_n; ++i) {
    if (d->a_poly <= 1 || d->keys[i].note == d->s_note[s]) return 0;
  }
  return 1;
}

/* The voice playing and not fading that started first (only one whose
 * note is let go with `released`), or -1. */
static int32_t oldest_voice(const le_tension* d, int released) {
  int32_t v = -1;
  for (int32_t i = 0; i < LE_TENSION_VOICE_SLOTS; ++i) {
    if (!d->voices[i].active || d->voices[i].fade_dir < 0) continue;
    if (released && !voice_let_go(d, i)) continue;
    if (v < 0 || d->v_start[i] < d->v_start[v]) v = i;
  }
  return v;
}

uint64_t le_tension_oldest(const le_tension* d, int released) {
  if (d == NULL) return UINT64_MAX;
  const int32_t v = oldest_voice(d, released);
  return v < 0 ? UINT64_MAX : d->v_start[v];
}

int32_t le_tension_fade_oldest(le_tension* d, int released) {
  if (d == NULL || d->count == 0) return 0;
  /* Segno's voice budget: the oldest note fades out with its unison
   * copies */
  const int32_t v = oldest_voice(d, released);
  if (v < 0) return 0;
  const int32_t n = fade_group(d, v);
  d->stolen++;
  return n;
}

/* The voices playing and not fading; with none, any event waiting for the
 * next block, or the body still ringing, counts as one, so the engine
 * renders it and the events reach the device. */
int32_t le_tension_active(const le_tension* d) {
  if (d == NULL) return 0;
  const int32_t n = d->count - faded(d);
  if (n > 0) return n;
  return d->input_n > 0 || d->tail_active ? 1 : 0;
}

int32_t le_tension_fading(const le_tension* d) {
  if (d == NULL) return 0;
  return faded(d) + (d->cut_rd < d->cut_n ? d->cut_voices : 0);
}

int32_t le_tension_voices_added(const le_tension* d, int32_t more, int32_t note, float velocity) {
  (void)note;
  (void)velocity;
  const int32_t each = d->copies > 0 ? d->copies : 1;
  int32_t notes = d->a_poly < d->voice_limit / each ? d->a_poly : d->voice_limit / each;
  if (notes < 1) notes = 1;
  return le_voices_added(le_tension_voices_kept(d) + more, each, notes * each);
}

int32_t le_tension_voices_kept(const le_tension* d) {
  int32_t n = d->count - faded(d);
  for (int32_t i = 0; i < d->input_n; ++i) {
    if (d->input[i].kind == EV_ON) n += d->copies > 0 ? d->copies : 1;
  }
  if (n > LE_TENSION_VOICE_SLOTS) n = LE_TENSION_VOICE_SLOTS;
  return n > 0 || le_tension_fading(d) > 0 ? n : le_tension_active(d);
}

int32_t le_tension_buffered(const le_tension* d) { return d == NULL ? 0 : d->avail; }

void le_tension_set_event_offset(le_tension* d, int32_t offset) {
  if (d == NULL) return;
  d->event_at = offset < 0 ? 0 : offset >= d->block ? d->block - 1 : offset;
}

/* A cut's end: every voice and the body silent and idle. */
static void cut_end(le_tension* d) {
  for (int32_t v = 0; v < LE_TENSION_VOICE_SLOTS; ++v) {
    le_tension_voice* V = &d->voices[v];
    V->q.n = 0;
    voice_silence(d, V);
    memset(V->amp_out, 0, sizeof(V->amp_out));
  }
  memset(d->c_held, 0, sizeof(d->c_held));
  memset(d->c_sounding, 0, sizeof(d->c_sounding));
  d->c_sustain = 0;
  memset(d->s_on, 0, sizeof(d->s_on));
  memset(d->s_sus, 0, sizeof(d->s_sus));
  d->busy = 0;
  memset(d->m_active, 0, sizeof(d->m_active));
  d->m_count = 0;
  memset(d->u_active, 0, sizeof(d->u_active));
  d->count = 0;
  board_rebuild(&d->board, (float)d->sample_rate);
  d->tail_env = 0.0f;
  d->tail_active = 0;
  d->tail_count = 0;
}

/* Every voice out (Segno's: Live has no cut). The samples rendered ahead
 * and LE_TENSION_FADE_BLOCKS more blocks, with no new event, fade to 0 and
 * play over the next render calls (le_tension_fading counts them), on top
 * of an earlier cut's fade still playing; the voices and the body stop at
 * once, so the next note starts on a clean block. A device with nothing
 * sounding is left as it is. */
void le_tension_cut(le_tension* d) {
  if (d == NULL) return;
  if (d->count == 0 && d->keys_n == 0 && d->sustain_n == 0 && d->input_n == 0 && !d->tail_active) return;
  d->keys_n = 0;
  d->sustain_n = 0;
  d->input_n = 0;
  const int32_t left = d->cut_n - d->cut_rd;
  memmove(d->cut_l, d->cut_l + d->cut_rd, sizeof(float) * (size_t)left);
  memmove(d->cut_r, d->cut_r + d->cut_rd, sizeof(float) * (size_t)left);
  const int32_t blocks = d->count > 0 || d->tail_active ? LE_TENSION_FADE_BLOCKS : 0;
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

void le_tension_render(le_tension* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  int32_t pos = 0;
  while (pos < frames) {
    if (d->avail == 0) {
      block(d);
      d->avail = d->block;
      d->rd = 0;
    }
    const int32_t k = d->avail < frames - pos ? d->avail : frames - pos;
    memcpy(left + pos, d->blk_l + d->rd, sizeof(float) * (size_t)k);
    memcpy(right + pos, d->blk_r + d->rd, sizeof(float) * (size_t)k);
    if (d->cut_rd < d->cut_n) {
      /* Segno: a cut's fade plays over what comes after it */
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
