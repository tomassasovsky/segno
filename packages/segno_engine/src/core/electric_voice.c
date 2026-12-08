/*
 * electric_voice.c — the Electric device (electric_voice.h).
 *
 * Each part follows the engine's arithmetic as the behavior section gives
 * it: which products are fused, which steps run in double, the order of
 * every sum. The file keeps that order, so the compiler must not fuse on
 * its own.
 */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#endif

#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE /* exp10f */
#endif

#include "electric_voice.h"

#include <math.h>
#include <string.h>

#include "synth_voice.h" /* LE_SYNTH_BEND, LE_SYNTH_MOD, LE_SYNTH_PRESSURE */

#define EV_K127 0x1.020408p-7f /* the engine's 1/127 */
#define EV_TINY 0x1.e39202p-74f /* 1e-22, its anti-denormal offset */
#define EV_LN2 0.6931471805599453
#define EV_2PI 6.283185307179586

/* ---- parameters ---- */

typedef struct ev_param_def {
  float def, lo, hi;
  int integer;
} ev_param_def;

static ev_param_def param_def(int32_t p) {
  switch (p) {
    case LE_ELECTRIC_VOICES: return (ev_param_def){30.0f, 0.0f, 30.0f, 1};
    case LE_ELECTRIC_BEND_RANGE: return (ev_param_def){1.0f / 6.0f, 0.0f, 1.0f, 0};
    case LE_ELECTRIC_NOTE_BEND_RANGE: return (ev_param_def){48.0f, 0.0f, 48.0f, 0};
    case LE_ELECTRIC_VOLUME: return (ev_param_def){0.7048f, 0.0f, 1.0f, 0};
    case LE_ELECTRIC_SEMITONE: return (ev_param_def){12.0f, 0.0f, 24.0f, 1};
    case LE_ELECTRIC_PICKUP_MODEL: return (ev_param_def){0.0f, 0.0f, 1.0f, 1};
    default: return (ev_param_def){0.5f, 0.0f, 1.0f, 0};
  }
}

float le_electric_default(int32_t param) {
  if (param < 0 || param >= LE_ELECTRIC_PARAMS) return 0.0f;
  return param_def(param).def;
}

float le_electric_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_ELECTRIC_PARAMS) return 0.0f;
  const ev_param_def p = param_def(param);
  if (value != value) return p.def;
  if (p.integer) value = roundf(value);
  return value < p.lo ? p.lo : value > p.hi ? p.hi : value;
}

/* ---- the engine's arithmetic ---- */

/* 2^x as the engine computes it: the fraction's e^(f ln 2) by a cubic,
 * scaled by the integer part. */
static float ev_exp2(float x) {
  float ip;
  float f = modff(x, &ip);
  if (f < 0.0f) {
    ip += -1.0f;
    f += 1.0f;
  }
  const float y = (float)((double)f * EV_LN2);
  const float e = fmaf(y * y, fmaf(y, 0x1.99bb28p-3f, 0.5f), y + 1.0f);
  return ldexpf(e, (int)ip);
}

/* The engine takes sine and cosine together where it calls sincos and
 * apart where it calls sinf and cosf; the two can differ in the last bit. */
static void ev_sincos(float x, float* s, float* c) {
#if defined(__APPLE__)
  const struct __float2 r = __sincosf_stret(x);
  *s = r.__sinval;
  *c = r.__cosval;
#else
  *s = sinf(x);
  *c = cosf(x);
#endif
}
/* 10^x: the C library's, which the engine calls */
static float ev_exp10(float x) {
#if defined(__APPLE__)
  return __exp10f(x);
#elif defined(__GLIBC__)
  return exp10f(x);
#else
  return powf(10.0f, x);
#endif
}
#if defined(__GNUC__)
#define EV_NOINLINE __attribute__((noinline))
#else
#define EV_NOINLINE
#endif
EV_NOINLINE static float ev_sin(float x) { return sinf(x); }
EV_NOINLINE static float ev_cos(float x) { return cosf(x); }

/* The engine's random stream: the minimal standard generator (16807 a
 * step, modulo 2^31 - 1), the C library's rand() it calls. */
static int32_t ev_rand(le_electric* d) {
  /* the stream is the platform's rand(): a state of 0, reached only from a
   * seed that is a multiple of 2^31 - 1, restarts it at 123459876 */
  int64_t x = d->rng == 0 ? 123459876 : (int64_t)d->rng;
  const int64_t hi = x / 127773, lo = x % 127773;
  x = 16807 * lo - 2836 * hi;
  if (x < 0) x += 0x7fffffff;
  d->rng = (uint32_t)x;
  return (int32_t)x;
}

/* The engine seeds its stream as it is built and fills a table of 128
 * draws. */
void le_electric_seed(le_electric* d, uint32_t seed) {
  if (d == NULL) return;
  d->rng = seed;
  for (int32_t i = 0; i < 128; ++i) (void)ev_rand(d);
}

static float ev_text6(float x) {
  if (x == 0.0f || x != x || isinf(x)) return x;
  const double v = fabs((double)x);
  int e = 0;
  double p = 1.0;
  while (v >= p * 10.0) p *= 10.0, e++;
  while (v < p) p /= 10.0, e--;
  /* the six digits: v * 10^(5 - e), rounded half to even on the exact
   * product */
  const int k = 5 - e;
  double s = 1.0;
  for (int i = 0; i < (k < 0 ? -k : k); ++i) s *= 10.0;
  double q, err;
  if (k >= 0) {
    q = v * s;
    err = fma(v, s, -q);
  } else {
    q = v / s;
    err = -fma(q, s, -v) / s;
  }
  double n = floor(q);
  const double fr = (q - n) + err;
  if (fr > 0.5 || (fr == 0.5 && fmod(n, 2.0) != 0.0)) n += 1.0;
  const double r = k >= 0 ? n / s : n * s;
  return (float)(x < 0.0f ? -r : r);
}

/* A knob's position 0..1 as the engine's step 0..127 (64 at the middle). */
static float ev_step(float v) {
  v = fminf(v, 1.0f);
  if (!(v > 0.0f)) v = 0.0f;
  return v <= 0.5f ? v * 128.0f : fmaf(v, 126.0f, 1.0f);
}

/* The engine's curves on a whole step: linear, exponential, and the
 * exponential that is 0 at the bottom. */
static float ev_lin_i(float lo, float hi, int32_t m) {
  const float u = m == 64 ? 0.5f : (float)m * EV_K127;
  return fmaf(hi - lo, u, lo);
}
static float ev_exp_i(float lo, float hi, int32_t m, int zero) {
  const float r = hi / lo;
  const float l = logf(r);
  const float x = (expf((float)m * (EV_K127 * l)) + -1.0f) / (r + -1.0f);
  if (zero && x == 0.0f) return 0.0f;
  return fmaf(hi - lo, x, lo);
}
/* The linear curve on a fractional step. */
static float ev_lin_f(float lo, float hi, float m) {
  const float u = m < 0x1.00001ap+6f && m >= 0x1.ffffccp+5f ? 0.5f : m * EV_K127;
  return fmaf(hi - lo, u, lo);
}
/* The square curve on a fractional step. */
static float ev_sq_f(float lo, float hi, float m) {
  const float u = m * EV_K127;
  return fmaf(hi - lo, (int32_t)m == 64 ? 0.25f : u * u, lo);
}
/* The step a curve object takes back from a value it is given (the
 * patch's, or its text's): kind 0 linear, 1 exponential, 2 exponential
 * from 0, 3 square. */
static float ev_back(int kind, float lo, float hi, float v) {
  float u = (v - lo) / (hi - lo);
  if (kind == 0) return u > 0x1.fffd6p-2f && u < 0x1.000150p-1f ? 64.0f : truncf(fmaf(u, 127.0f, 0x1.99999ap-2f));
  if (kind == 3) return u < 0x1.0002ap-2f && u > 0x1.fffac2p-3f ? 64.0f : truncf(fmaf(sqrtf(u), 127.0f, 0x1.99999ap-2f));
  if (kind == 2 && v == 0.0f) u = 0.0f;
  const float r = hi / lo;
  return truncf((logf(fmaf(r, u, -u) + 1.0f) * 127.0f) / logf(r) + 0x1.99999ap-2f);
}

/* The value a curve object holds once Live has set it to `curve` on step
 * m: the patch's own value (`patch`, its step back `m_patch`) if the step
 * is the one the patch left (as a whole step when the object compares
 * whole steps), else the curve's; when the engine is rebuilt for the rate
 * that value passes through its text, and keeps the text's value unless
 * the text gives a different step back. */
static float ev_loaded(int kind, float lo, float hi, int whole, float m, float curve, float patch, int rebuilt) {
  const float m_patch = ev_back(kind, lo, hi, patch);
  const int same = whole ? (int32_t)m_patch == (int32_t)m : m_patch == m;
  const float v = same ? patch : curve;
  if (!rebuilt) return v;
  const float t = ev_text6(v);
  const float m_text = ev_back(kind, lo, hi, t);
  return (whole ? (int32_t)m_text == (int32_t)m : m_text == m) ? t : curve;
}

/* The key-scaling curve of the mallet's stiffness: (4^(m/64) - 1) / 3. */
static float ev_stiff_amount(float m) {
  return (float)fma(exp((double)m * 0x1.62e42feef3d1cp-6), 0x1.55555554c2bb5p-2, -0x1.55555554c2bb5p-2);
}
/* The decay curves: 1024 e^(x k) halvings a second, k = -1/14 for the tone
 * bar and the tines (x their offset step), 1/14 for the noise (x minus
 * half its step). */
static float ev_decay(float x, double k) { return (float)(exp((double)x * k) * 1024.0); }

/* A one-mode string's angular frequency over the rate: sqrt(T / rho) pi /
 * L, through the modal design's mass and stiffness. */
static float ev_mode(float len, float sr) {
  const double w = (double)sqrtf(100.0f / 0.01f) * 3.141592653589793 * 1.0 * (double)1.0f * (1.0 / (double)len);
  const double m = (double)0.01f;
  const double k = m * (double)(float)(w * w);
  return (float)sqrt(k / m) / sr;
}

static void ev_ramp_to(le_electric_ramp* r, float target) {
  if (r->cur == target) {
    r->left = 0;
    r->target = target;
    return;
  }
  r->target = target;
  r->step = (target - r->cur) / (float)r->len;
  r->left = r->len;
  if (r->len == 0) r->cur = target;
}

/* One step of a ramp; returns the value after it. */
static float ev_ramp_tick(le_electric_ramp* r) {
  if (r->left - 1 == 0) {
    r->cur = r->target;
    r->left = 0;
  } else if (r->left != 0) {
    r->cur = r->cur + r->step;
    r->left--;
  }
  return r->cur;
}

/* ---- the engine's values ---- */

static float vf(const le_electric* d, int32_t p) { return d->values[p]; }

/* The values the controls give, as the engine holds them. `load`: after
 * Live has set them on the engine it built with its own patch, then (at
 * any rate but the 44.1 kHz it is built at) rebuilt it for the rate; else
 * a later change, which a curve object on whole steps takes only when its
 * step changes. */
static void stage(le_electric* d, int load) {
  le_electric_params* p = &d->p;
  const float sr = (float)d->sample_rate;
  const int rebuilt = d->sample_rate != 44100;
#define M(i) ev_step(vf(d, i))
#define STEPPED(field, mfield, idx, kind, lo, hi, curve, patch)                        \
  do {                                                                                  \
    const float mf_ = M(idx);                                                           \
    const int32_t m_ = (int32_t)mf_;                                                    \
    if (load || m_ != p->mfield) {                                                      \
      const float v_ = (curve);                                                         \
      p->field = load ? ev_loaded(kind, lo, hi, 1, mf_, v_, patch, rebuilt) : v_;       \
      p->mfield = m_;                                                                   \
    }                                                                                   \
  } while (0)
  p->voices = (int32_t)(vf(d, LE_ELECTRIC_VOICES) + 2.0f);
  p->bend_range = vf(d, LE_ELECTRIC_BEND_RANGE);
  p->tuning = fmaf(vf(d, LE_ELECTRIC_SEMITONE) + vf(d, LE_ELECTRIC_DETUNE), 0x1.555556p-4f, -0x1.0aaaaap+0f);
  /* the stretch and the volume compare fractional steps */
  {
    const float m = M(LE_ELECTRIC_STRETCH);
    if (load || m != p->m_stretch) {
      const float v = ev_lin_f(0.992f, 1.008f, m);
      p->stretch = load ? ev_loaded(0, 0.992f, 1.008f, 0, m, v, 0x1.013ddap+0f, rebuilt) : v;
      p->m_stretch = m;
    }
  }
  {
    const float m = M(LE_ELECTRIC_VOLUME);
    if (load || m != p->m_volume) {
      const float v = ev_sq_f(0.0f, 2.0f, m);
      p->volume = load ? ev_loaded(3, 0.0f, 2.0f, 0, m, v, 0.523901f, rebuilt) : v;
      p->m_volume = m;
    }
  }
  p->key_gain = fmaf((0.9f - -0.5f) * EV_K127, M(LE_ELECTRIC_FORCE_KEY), -0.5f);
  p->vel_gain = fmaf((3.5f - 0.0f) * EV_K127, M(LE_ELECTRIC_FORCE_VEL), 0.0f);
  /* the mallet */
  p->stiff = ev_exp2(M(LE_ELECTRIC_MALLET_STIFFNESS) * 0x1.349a78p-4f) * 10.0f;
  p->strength = fmaf(M(LE_ELECTRIC_MALLET_FORCE), 0x1p-7f, 0x1p-6f);
  p->k_key = ev_stiff_amount(M(LE_ELECTRIC_STIFFNESS_KEY));
  p->k_vel = ev_stiff_amount(M(LE_ELECTRIC_STIFFNESS_VEL));
  p->force_exp = 2.0f; /* the patch's force multiplier, never sent */
  p->log2_sr = (float)((double)logf(sr) * 0x1.71547652b82fep+0);
  /* the damper */
  p->d_tone = (float)exp(fma((double)M(LE_ELECTRIC_DAMPER_TONE), 0x1.b4ca13b13b13cp-5, 0x1.62e43p+1)) * 0.25f;
  p->d_amount = ev_exp10(fmaf(M(LE_ELECTRIC_DAMPER_AMOUNT), 0x1.cccccep-7f, -1.5f));
  STEPPED(d_balance, m_balance, LE_ELECTRIC_DAMPER_BALANCE, 0, 0.0f, 1.0f, ev_lin_i(0.0f, 1.0f, m_), 0.795276f);
  /* the fork; Live's Tine < Key sets the tines' balance, Tine Color their
   * key exponent */
  p->tone_amp = ev_exp10(fmaf(M(LE_ELECTRIC_TONE_VOLUME), 0x1.666666p-7f, -0x1.19999ap+0f));
  p->tone_damp = ev_decay(fmaf(M(LE_ELECTRIC_TONE_DECAY), 0.5f, 64.0f), -0x1.2492492492492p-4) / sr;
  p->tine_amp = ev_exp10(fmaf(M(LE_ELECTRIC_TINE_VOLUME), 0x1.666666p-6f, -2.5f));
  p->tine_damp = ev_decay(fmaf(M(LE_ELECTRIC_TINE_DECAY), 0.5f, 32.0f), -0x1.2492492492492p-4) / sr;
  p->tine_exp = (float)fma((double)M(LE_ELECTRIC_TINE_COLOR), 0.03125, -1.0);
  STEPPED(tine_bal, m_tine_bal, LE_ELECTRIC_TINE_KEY, 0, 0.0f, 1.0f, ev_lin_i(0.0f, 1.0f, m_), 0.448819f);
  {
    float s, c;
    ev_sincos(p->tine_bal * 0x1.921fap+0f, &s, &c);
    p->tine_cos = c * p->tine_amp;
    p->tine_sin = s * p->tine_amp;
  }
  STEPPED(noise_pitch, m_noise_pitch, LE_ELECTRIC_NOISE_PITCH, 0, -4.5f, 5.5f, ev_lin_i(-4.5f, 5.5f, m_),
          1.56299f);
  p->noise_damp = ev_decay(M(LE_ELECTRIC_NOISE_DECAY) * -0.5f, 0x1.2492492492492p-4) / sr;
  p->noise_amp = ev_exp10(fmaf(M(LE_ELECTRIC_NOISE_AMOUNT), 0x1.666666p-6f, -2.5f));
  p->noise_exp = (float)fma((double)M(LE_ELECTRIC_NOISE_KEY), 0.03125, -1.0);
  {
    const float r = ev_exp10(fmaf(M(LE_ELECTRIC_RELEASE), 0x1.8p-7f, -1.0f));
    p->release = r + r;
  }
  p->om_tone = ev_mode(0x1.87684cp-3f, sr);
  p->om_tine = 0x1.798fc4p+13f / sr;
  p->om_noise = ev_mode(0x1.16c898p-3f, sr);
  /* the pickup */
  STEPPED(pk_a, m_sym, LE_ELECTRIC_PICKUP_SYMMETRY, 2, 0.02f, 2.0f, ev_exp_i(0.02f, 2.0f, m_, 1), 0.67389f);
  STEPPED(pk_b, m_dist, LE_ELECTRIC_PICKUP_DISTANCE, 1, 0.1f, 1.8f, ev_exp_i(0.1f, 1.8f, m_, 0), 0.278472f);
  p->pk_in = ev_exp10(fmaf(M(LE_ELECTRIC_PICKUP_IN), 0x1.333334p-7f, -1.5f));
  {
    const float m = M(LE_ELECTRIC_PICKUP_OUT);
    p->pk_out = m == 0.0f ? 0.0f : ev_exp10(fmaf(m, 0x1.8p-7f, -0x1.333334p-2f));
  }
  STEPPED(pk_kbd, m_kbd, LE_ELECTRIC_PICKUP_KEY, 0, -1.5f, 1.5f, ev_lin_i(-1.5f, 1.5f, m_), -0.295276f);
  p->pk_model = vf(d, LE_ELECTRIC_PICKUP_MODEL) >= 1.0f ? 1 : 0;
#undef STEPPED
#undef M
}

/* ---- the parts' resets ---- */

/* An activity record goes quiet: the voice's mallet, damper, fork and
 * pickup start over, their coefficients set from the current values. */
static void mallet_reset(const le_electric* d, le_electric_voice* v, float stiff) {
  const float g = (float)((double)stiff * EV_2PI / (double)d->sample_rate);
  const float g7 = g * 7.0f;
  v->m_a = g / (g + 1.0f);
  v->m_p = -1.0f / (g + 1.0f);
  v->m_b = g7 / (g7 + 1.0f);
  v->m_p2 = -1.0f / (g7 + 1.0f);
  memset(v->m_s, 0, sizeof(v->m_s));
  v->m_latch = 0;
  v->m_started = 1;
}

static void damper_reset(const le_electric* d, le_electric_voice* v, float tone) {
  const float g = (float)((double)tone * EV_2PI / (double)d->sample_rate);
  const float g22 = g * 22.0f;
  v->d_a = g / (g + 1.0f);
  v->d_p = -1.0f / (g + 1.0f);
  v->d_b = g22 / (g22 + 1.0f);
  v->d_p2 = -1.0f / (g22 + 1.0f);
  v->d_e[0] = v->d_e[1] = v->d_n[0] = v->d_n[1] = 0.0f;
  v->d_on = v->d_off = 0;
}

static void fork_reset(le_electric_voice* v) {
  v->x1 = v->x2 = 0.0f;
  for (int32_t k = 0; k < 4; ++k) v->r[k].y1 = v->r[k].y2 = 0.0f;
  v->gate_on = 0;
  v->prev_trig = 0.0f;
}

static void pickup_reset(le_electric_voice* v) {
  v->u1 = v->vv = v->w1 = 0.0f;
  v->armed = 1;
  v->pk_ramp.cur = v->pk_ramp.target = 1.0f;
  v->pk_ramp.left = 0;
  v->model = v->model_want;
}

static void voice_reset(le_electric* d, le_electric_voice* v) {
  mallet_reset(d, v, d->p.stiff);
  damper_reset(d, v, d->p.d_tone);
  fork_reset(v);
  pickup_reset(v);
  /* Segno: the trigger, the damper's trigger and the strike's fade from the
   * block the voice ends in. A voice that rings out ends with them clear; a
   * cut can end one in the block its note starts, and the next note must
   * not replay that trigger. The pitch delay keeps its value, as it does
   * when a voice rings out. */
  v->trig_s = v->damp_s = 0.0f;
  v->last_trig = v->fade_prev = 0;
}

/* ---- the activity records ---- */

static void record_wake(le_electric* d, le_electric_record* r, int voice) {
  r->countdown = r->init;
  if (r->active) return;
  r->active = 1;
  if (voice && d->active_n < LE_ELECTRIC_VOICE_SLOTS) d->active_n++;
}

/* The decay detector: a leaky level of the part's output; a block's first
 * sample over the threshold keeps it awake (the rest of the block is not
 * scanned), else each quiet sample counts down to its end. */
static void record_scan(le_electric* d, le_electric_record* r, const float* x, int32_t n, int voice) {
  float s = r->level;
  for (int32_t i = 0; i < n; ++i) {
    s = fmaf(s, 0x1.e66666p-1f, x[i] * 0x1.99999ap-5f);
    if (fabsf(s) >= 0x1.4f8b58p-17f) {
      r->level = s;
      record_wake(d, r, voice);
      return;
    }
    if (r->countdown - 1 >= 0) {
      r->countdown--;
    } else if (r->active) {
      r->active = 0;
      if (voice && d->active_n > 0) d->active_n--;
    }
  }
  r->level = s;
}

/* ---- the MIDI cleaner and the allocator ---- */

static int32_t voice_count(const le_electric* d) {
  int32_t n = d->p.voices;
  if (n > d->voice_limit) n = d->voice_limit;
  if (n > LE_ELECTRIC_VOICE_SLOTS) n = LE_ELECTRIC_VOICE_SLOTS;
  return n < 1 ? 1 : n;
}

/* MidiToCv takes an event from the allocator: a note on sets the key, the
 * tuning and the velocity and holds the voice; a note off of the voice's
 * note lets it go. Flagged events (the pedal's, a repeated key's old note)
 * move neither damper flag. Every event counts, however many come in a
 * block. */
static void voice_event(const le_electric* d, le_electric_voice* v, int on, int32_t note, int32_t vel,
                        int32_t flags) {
  if (on) {
    v->note = note;
    v->tuned = d->p.tuning;
    v->vel_cv = fmaf((float)vel, 0x1.041042p-6f, -0x1.041042p+0f);
    v->held = 1;
    if (!(flags & 1)) v->ev_on_flag = 1;
    v->ev_off_flag = 0;
    v->ev_on = 1;
  } else if (note == v->note) {
    v->held = 0;
    if (!(flags & 1)) v->ev_off_flag = 1;
    v->ev_on_flag = 0;
  }
}

/* A slot let go: its voice gets the note off (flagged when the slot only
 * held a repeated key's old note). */
static void slot_release(le_electric* d, int32_t i) {
  le_electric_slot* s = &d->slot[i];
  if (!s->held && !s->sustained) return;
  voice_event(d, &d->voices[i], 0, s->note, 0, s->held ? 0 : 1);
  s->held = s->sustained = 0;
  s->stamp = d->stamp++;
  if (d->busy > 0) d->busy--;
}

/* A note on: round robin, the next slot neither holding nor keeping a
 * note, else the next not holding one, else the next in turn. Segno: a
 * slot whose voice Segno's voice limit or Cut is fading out (cut_left) is
 * not free; when no slot is, the note takes such a voice before a sounding
 * one, and the strike's own fade replaces Segno's. */
static void alloc_on(le_electric* d, uint32_t origin, int32_t note, int32_t vel, int32_t flags,
                     uint64_t start) {
  const int32_t n = voice_count(d);
  if (d->rr >= n) d->rr = 0;
  int32_t pick = -1;
  for (int32_t k = 0; k < n && pick < 0; ++k) {
    const int32_t i = (d->rr + k) % n;
    if (!d->slot[i].held && !d->slot[i].sustained && d->voices[i].cut_left == 0) pick = i;
  }
  for (int32_t k = 0; k < n && pick < 0; ++k) {
    const int32_t i = (d->rr + k) % n;
    if (d->voices[i].cut_left > 0) pick = i;
  }
  for (int32_t k = 0; k < n && pick < 0; ++k) {
    const int32_t i = (d->rr + k) % n;
    if (!d->slot[i].held) pick = i;
  }
  if (pick < 0) pick = d->rr;
  d->rr = (pick + 1) % n;
  le_electric_slot* s = &d->slot[pick];
  if (s->held || s->sustained) {
    slot_release(d, pick);
    d->stolen++;
  }
  d->voices[pick].cut_left = 0;
  voice_event(d, &d->voices[pick], 1, note, vel, flags);
  s->held = 1;
  s->sustained = 0;
  s->stamp = d->stamp++;
  s->start = start;
  s->note = note;
  s->origin = origin;
  d->busy++;
  record_wake(d, &d->voices[pick].rec, 1);
}

/* A note off: `retrig` (the cleaner's off before a repeated key) keeps the
 * slots holding the note sounding; else they are let go. Every slot, as
 * the voice count may have dropped below a slot still holding a note. */
static void alloc_off(le_electric* d, int32_t note, int retrig) {
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    le_electric_slot* s = &d->slot[i];
    if (s->note != note) continue;
    if (retrig) {
      if (s->held) s->held = 0, s->sustained = 1;
    } else {
      slot_release(d, i);
    }
  }
}

/* The block's events through the engine's MIDI cleaner (a repeated key is
 * let go first; the pedal holds note offs) into the allocator. Segno: a
 * key belongs to the origin that pressed it last, and another origin's
 * note off leaves it down. */
static void run_events(le_electric* d) {
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const le_electric_event* e = &d->queue[q];
    const int32_t k = e->note;
    if (e->kind == 1) {
      if (d->down[k] || d->sounding[k]) alloc_off(d, k, 1);
      alloc_on(d, e->origin, k, e->vel, d->pedal ? 1 : 0, e->start);
      d->down[k] = d->sounding[k] = 1;
      d->down_origin[k] = e->origin;
    } else if (e->kind == 0) {
      if (d->down[k] && d->down_origin[k] == e->origin) {
        d->down[k] = 0;
        if (!d->pedal) {
          d->sounding[k] = 0;
          alloc_off(d, k, 0);
        }
      }
    } else if (e->kind == 2) {
      if (!e->vel && d->pedal) {
        for (int32_t j = 0; j < 128; ++j) {
          if (!d->down[j] && d->sounding[j]) {
            d->sounding[j] = 0;
            alloc_off(d, j, 0);
          }
        }
      }
      d->pedal = e->vel != 0;
    } else {
      /* the bend, 14 bits as MIDI carries it */
      d->bend_cv = (e->vel < 0 ? 0x1p-13f : 0x1.0008p-13f) * (float)e->vel;
    }
  }
  d->queue_n = 0;
}

/* MidiToCv once a block, after the block's events. The trigger fires on a
 * note on unless it fired the block before; the key holds the tuning its
 * note started with, the pitch follows the tuning and the bend. */
static void midi_to_cv(const le_electric* d, le_electric_voice* v) {
  const int on = v->ev_on;
  v->on_flag = (float)v->ev_on_flag;
  v->off_flag = (float)v->ev_off_flag;
  v->ev_on = v->ev_on_flag = v->ev_off_flag = 0;
  const int trig = on && !v->last_trig;
  v->trig = (float)trig;
  v->gate = (float)(trig || v->held);
  v->last_trig = trig;
  const float k = (float)(v->note - 60) * 0x1.555556p-4f;
  v->key = (v->tuned + 0.0f) + k;
  v->pitch = fmaf(d->p.bend_range, d->bend_cv, (k + 0.0f) + d->p.tuning);
  v->vel = fmaf(v->vel_cv, 0.5f, 0.5f);
}

/* ---- the mallet ---- */

/* On the trigger's rise the mallet sets its cutoff from the key and the
 * velocity and puts one impulse into four one-pole stages (two at the
 * cutoff, two 27 times higher); between strikes they decay. */
static void mallet_run(const le_electric* d, le_electric_voice* v, float* out, int32_t n) {
  const le_electric_params* p = &d->p;
  const float trig = v->trig_d;
  for (int32_t i = 0; i < n; ++i) {
    int strike;
    if (v->m_latch) {
      if (!(trig >= 0.1f)) v->m_latch = 0;
      strike = !v->m_started;
    } else if (trig > 0.1f) {
      v->m_latch = 1;
      strike = 1;
    } else {
      strike = !v->m_started;
    }
    float* s = v->m_s;
    if (strike) {
      const double w = (double)p->stiff * EV_2PI;
      const float x = fmaf(-v->vel, p->k_vel, fmaf(v->key, p->k_key, -p->log2_sr));
      const float g = (float)(w * (double)ev_exp2(x));
      v->m_a = sqrtf(g) / (g + 1.0f);
      v->m_p = -1.0f / (g + 1.0f);
      const float g27 = g * 27.0f;
      v->m_b = g27 / (g27 + 1.0f);
      v->m_p2 = -1.0f / (g27 + 1.0f);
      const float e = ev_exp2(p->force_exp * v->f_exp);
      s[0] = (p->strength * v->m_a) * e;
      s[1] = s[0] * v->m_a;
      s[2] = s[1] * v->m_b;
      s[3] = s[2] * v->m_b;
      v->m_started = 1;
    } else {
      s[0] = fmaf(-s[0], v->m_p, EV_TINY);
      s[1] = fmaf(s[0], v->m_a, -(s[1] * v->m_p));
      s[2] = fmaf(s[1], v->m_b, -(s[2] * v->m_p2));
      s[3] = fmaf(s[2], v->m_b, -(s[3] * v->m_p2));
    }
    out[i] = s[3];
  }
}

/* ---- the damper ---- */

/* At the delayed note-on and at the note off, a burst into a two-stage
 * envelope at the damper's tone (following the key); the envelope shapes
 * uniform noise through two one-pole stages 19 times higher. One rand() a
 * sample. */
static void damper_run(le_electric* d, le_electric_voice* v, float* out, int32_t n) {
  const le_electric_params* p = &d->p;
  const int on = v->damp_d > 0.1f, off = v->off_flag > 0.1f;
  const int off_edge = off && !v->d_off;
  const int on_edge = !off_edge && on && !v->d_on;
  float inj = EV_TINY;
  if (off_edge || on_edge) {
    const float e = ev_exp2(v->key);
    const float g = (float)((double)(e * p->d_tone) * EV_2PI / (double)(float)d->sample_rate);
    v->d_a = sqrtf(g) / (g + 1.0f);
    v->d_p = -1.0f / (g + 1.0f);
    const float g19 = g * 19.0f;
    v->d_b = g19 / (g19 + 1.0f);
    v->d_p2 = -1.0f / (g19 + 1.0f);
    const float share = off_edge ? v->d_a * p->d_balance : fmaf(-p->d_balance, v->d_a, v->d_a);
    inj = share * p->d_amount;
  }
  const float bn = v->d_b * 0x1p-31f;
  for (int32_t i = 0; i < n; ++i) {
    v->d_e[0] = fmaf(-v->d_e[0], v->d_p, i == 0 ? inj : EV_TINY);
    v->d_e[1] = fmaf(v->d_e[0], v->d_a, -(v->d_e[1] * v->d_p));
    const float r = (float)ev_rand(d);
    v->d_n[0] = fmaf(bn, r, -(v->d_n[0] * v->d_p2));
    v->d_n[1] = fmaf(v->d_n[0], v->d_b, -(v->d_n[1] * v->d_p2));
    out[i] = v->d_n[1] * v->d_e[1];
  }
  v->d_on = on;
  v->d_off = off;
}

/* ---- the fork ---- */

/* One resonator's coefficients at angular frequency w (radians a sample)
 * and decay `dl` (nepers a sample), with numerator scale `amp` (times the
 * key factor `kf`); off above `limit`. Each step as the engine orders it. */
static void res_set(le_electric_res* r, float w, float dl, float amp, float kf, int has_kf, double limit,
                    int joint, float sr) {
  if ((double)w > limit) {
    r->on = 0;
    return;
  }
  float s, c;
  if (joint) {
    ev_sincos(w, &s, &c);
  } else {
    s = ev_sin(w);
  }
  const float sn = s / w;
  const float al = sn * dl;
  const float a0 = al + 1.0f;
  if (has_kf) r->b = (((amp * 0x1.caea66p+12f) * sn) * kf) / (sr * a0);
  else r->b = ((amp * 0x1.caea66p+12f) * sn) / (sr * a0);
  if (!joint) c = ev_cos(w);
  r->a1 = (c * -2.0f) / a0;
  r->a2 = (1.0f - al) / a0;
  r->on = 1;
}

/* The fork's four resonators at the pitch, held or released (released,
 * the tone bar's and tines' decays switch to the release's, and their
 * frequencies rise to keep the damped ring at pitch). */
static void fork_tune(const le_electric* d, le_electric_voice* v, float pitch) {
  const le_electric_params* p = &d->p;
  const float sr = (float)d->sample_rate;
  const float e1 = ev_exp2(pitch);
  const float e2 = ev_exp2(p->noise_pitch);
  const double lim1 = 0x1.69e955b62f741p+1, lim2 = 0x1.7e04857d3922cp+1;
  const float rel = sr * p->release;
  /* the tone bar */
  float w = p->om_tone * e1, dl;
  if (v->gate_on) {
    dl = (e1 * 0x1.62e43p-1f) * p->tone_damp;
  } else {
    dl = (e1 * 0x1.a66d38p+5f) / rel;
    w = sqrtf(fmaf(dl, dl, w * w));
  }
  res_set(&v->r[0], w, dl, p->tone_amp, 0.0f, 0, lim1, 1, sr);
  /* the tine and its partial, scaled by the key */
  w = p->om_tine * e1;
  if (v->gate_on) {
    dl = (e1 * 0x1.62e43p-1f) * p->tine_damp;
  } else {
    dl = (e1 * 0x1.32b42ap+5f) / rel;
    w = sqrtf(fmaf(dl, dl, w * w));
  }
  res_set(&v->r[1], w, dl, p->tine_cos, ev_exp2(fmaf(p->tine_exp, pitch, -pitch)), 1, lim2, 0, sr);
  w = (e1 * 0x1.68902ep+1f) * p->om_tine;
  if (v->gate_on) {
    dl = (e1 * 0x1.f0d91p-2f) * p->tine_damp;
  } else {
    dl = (e1 * 0x1.ad62a2p+4f) / rel;
    w = sqrtf(fmaf(dl, dl, w * w));
  }
  res_set(&v->r[2], w, dl, p->tine_sin, ev_exp2(fmaf(p->tine_exp, pitch, -pitch)), 1, lim2, 0, sr);
  /* the mallet noise: a fixed pitch and decay, scaled by the key */
  w = p->om_noise * e2;
  if ((double)w > lim1) {
    v->r[3].on = 0;
  } else {
    float s, c;
    ev_sincos(w, &s, &c);
    const float sn = s / w;
    const float al = sn * (0x1.62e43p-1f * p->noise_damp);
    const float a0 = al + 1.0f;
    const float kf = powf(e1, p->noise_exp + -1.0f);
    v->r[3].b = (sn * ((0x1.caea66p+12f * p->noise_amp) * kf)) / (sr * a0);
    v->r[3].a1 = (c * -2.0f) / a0;
    v->r[3].a2 = (1.0f - al) / a0;
    v->r[3].on = 1;
  }
}

/* The resonators retune on the trigger, a pitch change and the gate's rise
 * and fall; the trigger also clears them. Each filters x[n] - x[n-2]. */
static void fork_run(const le_electric* d, le_electric_voice* v, const float* x, float* out, int32_t n) {
  const float trig = v->trig_d, pitch = v->pitch_d, gate = v->gate;
  const int edge = trig > 0.1f && !(v->prev_trig > 0.1f);
  if (edge) {
    v->x1 = v->x2 = 0.0f;
    for (int32_t k = 0; k < 4; ++k) v->r[k].y1 = v->r[k].y2 = 0.0f;
  }
  v->prev_trig = trig;
  const float old = v->prev_pitch;
  v->prev_pitch = pitch;
  int tune;
  if (!v->gate_on && gate > 0.1f) {
    v->gate_on = 1;
    tune = 1;
  } else {
    const int fell = v->gate_on && gate <= 0.1f;
    if (fell) v->gate_on = 0;
    tune = edge || pitch != old || fell;
  }
  if (tune) fork_tune(d, v, pitch);
  for (int32_t i = 0; i < n; ++i) {
    const float dx = x[i] - v->x2;
    float sum = 0.0f;
    for (int32_t k = 0; k < 4; ++k) {
      le_electric_res* r = &v->r[k];
      if (!r->on) continue;
      const float y = fmaf(-r->a2, r->y2, fmaf(dx, r->b, -(r->a1 * r->y1)));
      r->y2 = r->y1;
      r->y1 = y;
      sum = k == 0 ? y : y + sum;
    }
    v->x2 = v->x1;
    v->x1 = x[i];
    out[i] = sum;
  }
}

/* ---- the pickup ---- */

/* The pickup's settings latch at the trigger (which also clears it) and
 * whenever the model changes; between, the knobs wait for the next strike.
 * R: the fork's motion through a leaky integrator into an
 * electromagnetic flux profile, differentiated; W: the motion's
 * derivative times an electrostatic profile. */
static void pickup_latch(const le_electric* d, le_electric_voice* v, int fresh) {
  const le_electric_params* p = &d->p;
  const float e = ev_exp2(v->key * p->pk_kbd);
  if (v->model == 0) v->pk_g = (((float)d->sample_rate * 0x1.db8b7p-13f) * p->pk_out) * e;
  else v->pk_g = e * p->pk_out;
  v->pk_a = p->pk_a;
  v->pk_b = p->pk_b;
  v->pk_in = p->pk_in;
  v->latch_due = 0;
  if (fresh) v->u1 = v->vv = v->w1 = 0.0f;
}

static void pickup_run(const le_electric* d, le_electric_voice* v, const float* x, float* out, int32_t n) {
  const float sr = (float)d->sample_rate;
  const float t = v->trig_d;
  const float k = (1.0f / sr) * 0x1.12e39ep+12f;
  const float vb = ((1.0f / sr) * 0x1.e66666p-1f) / (k + 2.0f), va = (2.0f - k) / (k + 2.0f);
  const float w_scale = sr * 0x1.234568p-13f;
  for (int32_t i = 0; i < n; ++i) {
    if (t > 0.01f && v->armed) {
      v->armed = 0;
      v->latch_due = 1;
      pickup_latch(d, v, 1);
    } else {
      v->armed |= t < 0.01f;
      if (v->latch_due) pickup_latch(d, v, 0);
    }
    const float g = v->pk_ramp.cur;
    if (v->pk_ramp.left) {
      if (--v->pk_ramp.left == 0) v->pk_ramp.cur = v->pk_ramp.target;
      else v->pk_ramp.cur = v->pk_ramp.cur + v->pk_ramp.step;
    }
    if (v->model == 0) {
      const float u = (v->pk_in * 0x1.388p+12f) * x[i];
      v->vv = fmaf(u + v->u1, vb, v->vv * va);
      v->u1 = u;
      const float q = (v->vv + v->pk_a) / v->pk_b;
      const float q2 = q * q;
      const float w = (((u * 0x1.2b97d8p-14f) * q) * fmaf(q2, 0x1.892b8ep-7f, 0x1.a44728p-1f)) /
                      fmaf(q2, 0x1.83e4fcp-3f, 1.0f);
      out[i] = (g * v->pk_g) * (w - v->w1);
      v->w1 = w;
    } else {
      const float u = x[i] * v->pk_in;
      const float du = u - v->u1;
      v->u1 = u;
      const float q = (u + v->pk_a) / v->pk_b;
      const float q2 = q * q;
      const float num = fmaf(q2, 0x1.08d7d4p-5f, 0x1.0f1f94p+0f);
      const float den = fmaf(fmaf(q2, 0x1.420c5cp-2f, 0x1.cdaec8p+0f), q2, 1.0f);
      out[i] = (((((w_scale * v->pk_g) * g) * du) * q) * num) / den;
    }
    /* a new model, once the old one has faded out: it fades back in */
    if (v->model != v->model_want && v->pk_ramp.cur == 0.0f && v->pk_ramp.target == 0.0f) {
      v->model = v->model_want;
      v->pk_ramp.cur = 0.0f;
      v->pk_ramp.target = 1.0f;
      v->pk_ramp.len = d->sample_rate / 100;
      v->pk_ramp.step = 1.0f / (float)v->pk_ramp.len;
      v->pk_ramp.left = v->pk_ramp.len;
      if (v->pk_ramp.len == 0) v->pk_ramp.cur = 1.0f;
      v->latch_due = 1;
      v->u1 = v->vv = v->w1 = 0.0f;
    }
  }
}

/* A model change: the old model fades out over 10 ms, then the new one
 * fades in; back to the model it is leaving, it plays on at full level. */
static void pickup_model(const le_electric* d, le_electric_voice* v, int32_t model) {
  if (model == v->model_want) return;
  v->model_want = model;
  le_electric_ramp* r = &v->pk_ramp;
  if (v->model == model) {
    r->cur = r->target = 1.0f;
    r->left = 0;
    return;
  }
  const int32_t len = d->sample_rate / 100;
  r->cur = 1.0f;
  r->target = 0.0f;
  r->step = -1.0f / (float)len;
  r->left = len;
  if (len == 0) r->cur = 0.0f;
}

/* ---- the strike's fade ---- */

/* In the block a note starts, the voice's last note fades out over the
 * block, the steps laid out as the engine's vector loop lays them. */
static void fade_run(const le_electric_voice* v, const float* x, float* out, int32_t n) {
  const int fire = !v->fade_prev && v->trig > 0.1f;
  if (!fire) {
    memcpy(out, x, sizeof(float) * (size_t)n);
    return;
  }
  const float step = 1.0f / (float)(uint32_t)n;
  int32_t i = 0;
  float f = 1.0f;
  if (n >= 8) {
    const int32_t m8 = n & ~7;
    float b[4];
    for (int32_t l = 0; l < 4; ++l) b[l] = fmaf(-(float)l, step, 1.0f);
    const float d4 = step * 4.0f;
    for (; i < m8; i += 8) {
      float b5[4];
      for (int32_t l = 0; l < 4; ++l) {
        b5[l] = b[l] - d4;
        out[i + l] = x[i + l] * (b[l] - step);
        out[i + 4 + l] = x[i + 4 + l] * (b5[l] - step);
        b[l] = b5[l] - d4;
      }
    }
    f = fmaf(-step, (float)m8, 1.0f);
  }
  for (; i < n; ++i) {
    f = f - step;
    out[i] = x[i] * f;
  }
}

/* ---- voices and blocks ---- */

/* One voice's block, its parts in the engine's order. */
static void voice_block(le_electric* d, le_electric_voice* v, int32_t n) {
  const le_electric_params* p = &d->p;
  float mal[LE_ELECTRIC_BLOCK_MAX], dmp[LE_ELECTRIC_BLOCK_MAX], exc[LE_ELECTRIC_BLOCK_MAX];
  float frk[LE_ELECTRIC_BLOCK_MAX], pk[LE_ELECTRIC_BLOCK_MAX];
  /* the keyboard stretch's offset, then the one-block delays */
  const float stretched = (fmaf(-0.75f, p->stretch, 0.75f) - 0.0f) + v->pitch;
  v->trig_d = v->trig_s;
  v->damp_d = v->damp_s;
  v->pitch_d = v->pitch_s;
  v->trig_s = v->trig;
  v->damp_s = v->on_flag;
  v->pitch_s = stretched;
  /* the force exponent: the pitch and the velocity through their gains */
  v->f_exp = fmaf(d->key_gain.cur, stretched, EV_TINY) + fmaf(d->vel_gain.cur, v->vel, EV_TINY);
  mallet_run(d, v, mal, n);
  damper_run(d, v, dmp, n);
  for (int32_t i = 0; i < n; ++i) exc[i] = (dmp[i] + EV_TINY) + mal[i];
  fork_run(d, v, exc, frk, n);
  pickup_run(d, v, frk, pk, n);
  fade_run(v, pk, v->out, n);
  v->fade_prev = v->trig > 0.1f;
}

/* The output stage: the voices' sum times the master volume, a quarter of
 * it bent softly above 0.7 toward 1, values under 1e-9 dropped, times 4.
 * The engine's vector loop takes the block four samples at a time, the
 * bend's x a + b as a product and a sum; the samples left over go through
 * its scalar loop, fused. */
static float out_stage(float x, int fused) {
  float y = x;
  if ((double)x < -0.7) {
    const float u = fused ? fmaf(x, 0x1.1c71c8p+0f, -0x1.c71c7p-3f) : x * 0x1.1c71c8p+0f + -0x1.c71c7p-3f;
    y = -0x1.333334p-2f / ((u * u) * u) + -1.0f;
  } else if ((double)x > 0.7) {
    const float u = fused ? fmaf(x, 0x1.1c71c8p+0f, 0x1.c71c7p-3f) : x * 0x1.1c71c8p+0f + 0x1.c71c7p-3f;
    y = -0x1.333334p-2f / ((u * u) * u) + 1.0f;
  }
  return (double)fabsf(y) > 1e-9 ? y : 0.0f;
}

/* Segno: a voice the engine ends fades over 1 ms, then stops. */
static void apply_cut(le_electric* d, le_electric_voice* v, int32_t n) {
  if (v->cut_left <= 0) return;
  const float step = 1.0f / (float)n;
  for (int32_t s = 0; s < n; ++s) {
    const int32_t k = v->cut_left - s;
    v->out[s] *= (float)(k > 0 ? k : 0) * step;
  }
  v->cut_left -= n;
  if (v->cut_left <= 0) {
    v->cut_left = 0;
    if (v->rec.active) {
      v->rec.active = 0;
      if (d->active_n > 0) d->active_n--;
    }
    voice_reset(d, v);
    const int32_t i = (int32_t)(v - d->voices);
    if (d->slot[i].held || d->slot[i].sustained) {
      d->slot[i].held = d->slot[i].sustained = 0;
      if (d->busy > 0) d->busy--;
    }
  }
}

static void load(le_electric* d);

/* One block: the notes, the force gains, every voice, the master. */
static void run_block(le_electric* d) {
  const int32_t n = d->block;
  if (!d->loaded) load(d);
  const int start = d->master.active || d->hold > 0;
  run_events(d);
  (void)ev_ramp_tick(&d->key_gain);
  (void)ev_ramp_tick(&d->vel_gain);
  const int32_t woke = d->active_n;
  float mix[LE_ELECTRIC_BLOCK_MAX];
  memset(mix, 0, sizeof(float) * (size_t)n);
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    le_electric_voice* v = &d->voices[i];
    midi_to_cv(d, v);
    if (!v->rec.active) continue;
    voice_block(d, v, n);
    if (v->gate < 0.1f) {
      record_scan(d, &v->rec, v->out, n, 1);
      if (!v->rec.active) voice_reset(d, v);
    }
    apply_cut(d, v, n);
    for (int32_t s = 0; s < n; ++s) mix[s] = mix[s] + v->out[s];
  }
  if (woke != 0 || d->active_n != 0) record_wake(d, &d->master, 0);
  if (d->hold > 0) {
    record_wake(d, &d->master, 0);
    d->hold = d->hold - n > 0 ? d->hold - n : 0;
  }
  if (d->master.active) {
    float vol[LE_ELECTRIC_BLOCK_MAX];
    for (int32_t s = 0; s < n; ++s) vol[s] = fmaf(ev_ramp_tick(&d->volume), mix[s], EV_TINY);
    record_scan(d, &d->master, vol, n, 0);
    const int32_t vec = n >= 4 ? n & ~3 : 0;
    for (int32_t s = 0; s < n; ++s) d->fifo[s] = out_stage(vol[s] * 0.25f, s >= vec) * 4.0f;
  } else {
    memset(d->fifo, 0, sizeof(float) * (size_t)n);
  }
  /* Segno: once a cut has faded every voice, the master stops too */
  if (d->cut_pending && d->active_n == 0) {
    d->cut_pending = 0;
    d->master.active = 0;
    d->hold = 0;
  }
  const int end = d->master.active || d->hold > 0;
  d->can_stop = !start && !end;
  d->fifo_left = n;
}

/* ---- the device ---- */

static void voice_init(le_electric* d, le_electric_voice* v) {
  const int rebuilt = d->sample_rate != 44100;
  memset(v, 0, sizeof(*v));
  v->rec.init = 4000;
  v->prev_pitch = -10000.0f;
  /* the pickup's latch before its first strike */
  v->pk_a = v->pk_b = 1.0f;
  v->pk_ramp.len = d->sample_rate / 100;
  v->model = v->model_want = d->p.pk_model;
  /* the engine's text switched the model from its first, R: a latch waits */
  v->latch_due = rebuilt && v->model != 0;
  /* the fork's resonators start on, at rest */
  for (int32_t k = 0; k < 4; ++k) v->r[k].on = 1;
  /* the engine resets its parts as it takes the rate: rebuilt, while the
   * values are still those its text gave back */
  mallet_reset(d, v, rebuilt ? ev_text6(d->p.stiff) : d->p.stiff);
  damper_reset(d, v, rebuilt ? ev_text6(d->p.d_tone) : d->p.d_tone);
  fork_reset(v);
  pickup_reset(v);
}

/* The state Live leaves after it has set the values and the engine has
 * taken the rate: rebuilt (at any rate but 44.1 kHz), the force gains and
 * the volume ramp from their text to their values; every voice reset. */
static void load(le_electric* d) {
  stage(d, 1);
  le_electric_ramp* g[3] = {&d->key_gain, &d->vel_gain, &d->volume};
  const float t[3] = {d->p.key_gain, d->p.vel_gain, d->p.volume};
  for (int32_t k = 0; k < 3; ++k) {
    g[k]->cur = d->sample_rate != 44100 ? ev_text6(t[k]) : t[k];
    ev_ramp_to(g[k], t[k]);
  }
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) voice_init(d, &d->voices[i]);
  d->hold = 2048;
  d->loaded = 1;
}

int32_t le_electric_init(le_electric* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  memset(d, 0, sizeof(*d));
  d->sample_rate = sample_rate;
  d->block = (int32_t)(0.001f * (float)sample_rate + 0.5f);
  if (d->block < 1) d->block = 1;
  if (d->block > LE_ELECTRIC_BLOCK_MAX) d->block = LE_ELECTRIC_BLOCK_MAX;
  d->voice_limit = LE_ELECTRIC_VOICE_SLOTS;
  d->stamp = 1;
  d->can_stop = 1;
  d->key_gain.len = d->vel_gain.len = 100;
  d->volume.len = 4000;
  d->master.init = 3 * sample_rate;
  for (int32_t p = 0; p < LE_ELECTRIC_PARAMS; ++p) d->values[p] = le_electric_default(p);
  le_electric_seed(d, 1);
  return 0;
}

void le_electric_set_values(le_electric* d, const float* values) {
  if (d == NULL || values == NULL) return;
  for (int32_t p = 0; p < LE_ELECTRIC_PARAMS; ++p) d->values[p] = le_electric_clamp(p, values[p]);
  if (!d->loaded) {
    load(d);
    return;
  }
  const le_electric_params was = d->p;
  stage(d, 0);
  /* each value goes to the engine only when it changes */
  if (d->p.key_gain != was.key_gain) ev_ramp_to(&d->key_gain, d->p.key_gain);
  if (d->p.vel_gain != was.vel_gain) ev_ramp_to(&d->vel_gain, d->p.vel_gain);
  if (d->p.volume != was.volume) {
    ev_ramp_to(&d->volume, d->p.volume);
    d->hold = 2048;
  }
  const int pickup = d->p.pk_a != was.pk_a || d->p.pk_b != was.pk_b || d->p.pk_in != was.pk_in ||
                     d->p.pk_out != was.pk_out || d->p.pk_kbd != was.pk_kbd || d->p.pk_model != was.pk_model;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    le_electric_voice* v = &d->voices[i];
    pickup_model(d, v, d->p.pk_model);
    /* the pickup's settings start over in a voice that is quiet */
    if (pickup && !v->rec.active) pickup_reset(v);
  }
}

void le_electric_set_tempo(le_electric* d, float bpm) { (void)d, (void)bpm; }

int32_t le_electric_buffered(const le_electric* d) { return d == NULL ? 0 : d->fifo_left; }

/* Segno: a full queue hands its events to the allocator and the voices at
 * once rather than drop one. They still sound from the next block. */
static void queue(le_electric* d, int32_t kind, uint32_t origin, int32_t note, int32_t vel) {
  if (d->queue_n >= LE_ELECTRIC_QUEUE) {
    if (!d->loaded) load(d);
    run_events(d);
  }
  d->queue[d->queue_n++] = (le_electric_event){kind, origin, note, vel};
}

/* Which keys are down, and whose, once the waiting events have run (as
 * run_events takes them). */
static void key_holders(const le_electric* d, uint8_t* down, uint32_t* holder) {
  memcpy(down, d->down, 128);
  memcpy(holder, d->down_origin, sizeof(uint32_t) * 128);
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const le_electric_event* e = &d->queue[q];
    if (e->kind == 1) {
      down[e->note] = 1;
      holder[e->note] = e->origin;
    } else if (e->kind == 0 && down[e->note] && holder[e->note] == e->origin) {
      down[e->note] = 0;
    }
  }
}

/* Whether `origin` holds a key once the waiting events have run. */
static int origin_held(const le_electric* d, uint32_t origin) {
  uint8_t down[128];
  memset(down, 0, sizeof(down));
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    if (d->slot[i].held) down[d->slot[i].note] = 1;
  }
  for (int32_t k = 0; k < 128; ++k) down[k] = down[k] && d->down[k] && d->down_origin[k] == origin;
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const le_electric_event* e = &d->queue[q];
    if (e->kind == 1) down[e->note] = e->origin == origin;
    else if (e->kind == 0 && e->origin == origin) down[e->note] = 0;
  }
  for (int32_t k = 0; k < 128; ++k) {
    if (down[k]) return 1;
  }
  return 0;
}

int32_t le_electric_note_on(le_electric* d, uint32_t origin, int32_t note, int32_t velocity, int chord) {
  if (d == NULL || note < 0 || note > 127 || velocity < 1 || velocity > 127) return -1;
  if (!chord) le_electric_note_off(d, origin);
  queue(d, 1, origin, note, velocity);
  /* queue() always appends, after it hands a full queue on */
  d->queue[d->queue_n - 1].start = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  return 0;
}

/* One note off for each key `origin` still holds once the waiting events
 * have run: the keys down now first, then those its waiting note ons press,
 * in their order. */
void le_electric_note_off(le_electric* d, uint32_t origin) {
  if (d == NULL) return;
  uint8_t down[128];
  uint32_t holder[128];
  int32_t keys[128], n = 0;
  key_holders(d, down, holder);
  for (int32_t k = 0; k < 128; ++k) {
    if (d->down[k] && d->down_origin[k] == origin && down[k] && holder[k] == origin) {
      keys[n++] = k;
      down[k] = 0;
    }
  }
  for (int32_t q = 0; q < d->queue_n; ++q) {
    const int32_t k = d->queue[q].note;
    if (d->queue[q].kind == 1 && d->queue[q].origin == origin && down[k] && holder[k] == origin) {
      keys[n++] = k;
      down[k] = 0;
    }
  }
  for (int32_t i = 0; i < n; ++i) queue(d, 0, origin, keys[i], 0);
}

static void pedal(le_electric* d) { queue(d, 2, 0, 0, d->sustain_n > 0); }

int32_t le_electric_sustain(le_electric* d, uint32_t origin, int on) {
  if (d == NULL) return -1;
  int32_t at = -1;
  for (int32_t i = 0; i < d->sustain_n; ++i) {
    if (d->sustain[i] == origin) at = i;
  }
  if (!on) {
    if (at >= 0) {
      d->sustain[at] = d->sustain[--d->sustain_n];
      if (d->sustain_n == 0) pedal(d);
    }
    return 0;
  }
  if (at >= 0) return 0;
  if (d->sustain_n >= LE_ELECTRIC_SUSTAIN_MAX) {
    d->sustain_refused++;
    return -1;
  }
  d->sustain[d->sustain_n++] = origin;
  if (d->sustain_n == 1) pedal(d);
  return 0;
}

void le_electric_expression(le_electric* d, int32_t kind, float value) {
  if (d == NULL || value != value) return;
  const float lo = kind == LE_SYNTH_BEND ? -1.0f : 0.0f;
  value = value < lo ? lo : value > 1.0f ? 1.0f : value;
  if (kind == LE_SYNTH_BEND) {
    d->bend = value;
    int32_t b = (int32_t)lroundf(value * 8192.0f);
    b = b < -8192 ? -8192 : b > 8191 ? 8191 : b;
    queue(d, 3, 0, 0, b);
  } else if (kind == LE_SYNTH_MOD) {
    d->mod = value;
  } else if (kind == LE_SYNTH_PRESSURE) {
    d->pressure = value;
  }
}

void le_electric_release_matching(le_electric* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = d->sustain_n - 1; i >= 0; --i) {
    if ((d->sustain[i] & mask) == value) {
      d->sustain[i] = d->sustain[--d->sustain_n];
      if (d->sustain_n == 0) pedal(d);
    }
  }
  /* a note off for each key a matching origin holds once the waiting
   * events have run, note ons still waiting included */
  uint8_t down[128];
  uint32_t holder[128];
  key_holders(d, down, holder);
  for (int32_t k = 0; k < 128; ++k) {
    if (down[k] && (holder[k] & mask) == value) queue(d, 0, holder[k], k, 0);
  }
}

int32_t le_electric_held(const le_electric* d, uint32_t origin) { return d != NULL && origin_held(d, origin); }

static void voice_cut(le_electric* d, int32_t i) {
  le_electric_voice* v = &d->voices[i];
  if (v->rec.active && v->cut_left == 0) v->cut_left = d->block;
}

void le_electric_cut(le_electric* d) {
  if (d == NULL) return;
  d->queue_n = 0;
  d->sustain_n = 0;
  d->pedal = 0;
  memset(d->down, 0, sizeof(d->down));
  memset(d->sounding, 0, sizeof(d->sounding));
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    le_electric_voice* v = &d->voices[i];
    d->slot[i].held = d->slot[i].sustained = 0;
    /* the events a full queue handed the voice go too */
    v->held = v->ev_on = v->ev_on_flag = v->ev_off_flag = 0;
    voice_cut(d, i);
  }
  d->busy = 0;
  if (d->active_n > 0 || d->master.active || d->hold > 0) d->cut_pending = 1;
  d->bend = d->mod = d->pressure = 0.0f;
  d->bend_cv = 0.0f;
}

void le_electric_share_clock(le_electric* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

/* The oldest voice playing and not already fading, by start (only one whose
 * key was let go when `released`), or -1. */
static int32_t oldest_playing(const le_electric* d, int released) {
  int32_t old = -1;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    if (!d->voices[i].rec.active || d->voices[i].cut_left != 0) continue;
    if (released && d->slot[i].held) continue;
    if (old < 0 || d->slot[i].start < d->slot[old].start) old = i;
  }
  return old;
}

uint64_t le_electric_oldest(const le_electric* d, int released) {
  if (d == NULL) return UINT64_MAX;
  const int32_t i = oldest_playing(d, released);
  return i < 0 ? UINT64_MAX : d->slot[i].start;
}

int32_t le_electric_fade_oldest(le_electric* d, int released) {
  if (d == NULL) return 0;
  const int32_t old = oldest_playing(d, released);
  if (old < 0) return 0;
  if (d->slot[old].held || d->slot[old].sustained) {
    d->slot[old].held = d->slot[old].sustained = 0;
    if (d->busy > 0) d->busy--;
  }
  voice_cut(d, old);
  d->stolen++;
  return 1;
}

void le_electric_set_voice_limit(le_electric* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_ELECTRIC_VOICE_SLOTS ? LE_ELECTRIC_VOICE_SLOTS : limit;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) n += d->voices[i].rec.active && d->voices[i].cut_left == 0;
  while (n-- > d->voice_limit) {
    if (!le_electric_fade_oldest(d, 0)) break;
  }
}

void le_electric_render(le_electric* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  int32_t i = 0;
  while (i < frames) {
    if (d->fifo_left == 0) run_block(d);
    const int32_t at = d->block - d->fifo_left;
    const int32_t n = frames - i < d->fifo_left ? frames - i : d->fifo_left;
    memcpy(left + i, d->fifo + at, sizeof(float) * (size_t)n);
    memcpy(right + i, d->fifo + at, sizeof(float) * (size_t)n);
    d->fifo_left -= n;
    i += n;
  }
}

int32_t le_electric_active(const le_electric* d) {
  if (d == NULL) return 0;
  /* Segno: a voice already fading out counts in le_electric_fading only,
   * as the other devices count theirs */
  int32_t n = 0, sounding = 0;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) {
    const le_electric_voice* v = &d->voices[i];
    sounding += v->rec.active;
    n += v->rec.active && v->cut_left == 0;
  }
  if (sounding == 0 && (d->queue_n > 0 || !d->can_stop)) n = 1;
  return n;
}

int32_t le_electric_fading(const le_electric* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_ELECTRIC_VOICE_SLOTS; ++i) n += d->voices[i].rec.active && d->voices[i].cut_left > 0;
  return n;
}
