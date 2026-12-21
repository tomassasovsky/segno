/*
 * ableton_env.c — the envelope, tables and Clean filter section Operator
 * and the sample player share (SEG-109). See ableton_env.h.
 *
 * Moved out of operator_voice.c unchanged: the same arithmetic, precision
 * and operation order, which Operator's renders null against.
 */
/* Multiply-adds are fused only where this file says fmaf: no other may be
 * fused. GCC ignores this pragma, so CMakeLists.txt and test/engine_build.sh
 * also pass -ffp-contract=off. */
#pragma STDC FP_CONTRACT OFF
#include "ableton_env.h"

#include <math.h>
#include <pthread.h>

#include "le_math.h"

static float clampf(float x, float lo, float hi) {
  return x < lo ? lo : x > hi ? hi : x;
}

/* ---- shared tables ---- */

/* 2^x for x in -32..32, 512 points a unit, with guard points. */
#define EXP2_N 0x8003
static float g_exp2[EXP2_N];
/* the LFO's shapes, 512 points and a guard */
static float g_lfo_tables[5][513];
/* the curved envelope's two shapes, 4096 points in 2^-30 units, and their
 * slopes over 256 sub-steps */
static int32_t g_curve_t0[2][4096], g_curve_t1[2][4096];
static float g_env_eps;        /* 10^-4.2: the one-pole's reach */
static float g_env_eps_log;    /* -ln of it */
static float g_curve_k;        /* -ln 10^-3.95: the curve's span */

/* The cubic between table points a, b, c, e at fraction f, with its
 * fused multiply-adds. */
float le_cubic4(float a, float b, float c, float e, float f) {
  const float q3 = (e + fmaf(b - c, 3.0f, -a)) * 0.5f;
  const float q2 = fmaf(-fmaf(b, 5.0f, e), 0.5f, fmaf(c, 2.0f, a));
  const float q1 = (c - a) * 0.5f;
  return fmaf(fmaf(fmaf(q3, f, q2), f, q1), f, b);
}

/* Segno: x held to the table's span, so no read leaves it. Only the LFO's
 * rate gets past it, with several routes on it at once, and there its Hz
 * is clamped (lfo_set_hz) to what the whole 2^x would give anyway. */
static float exp2_span(float x) { return fmaxf(fminf(x, 32.0f), -32.0f + 1.0f / 512.0f); }

/* 2^x through the table, cubic between points */
float le_exp2_cubic(float x) {
  x = exp2_span(x);
  const float u = (x - -32.0f) * 512.0f;
  const int32_t i = (int32_t)u;
  const float f = u - (float)i;
  const float* t = g_exp2 + i;
  return le_cubic4(t[-1], t[0], t[1], t[2], f);
}
/* the same table read linearly */
float le_exp2_linear(float x) {
  x = exp2_span(x);
  const float u = 512.0f * (x - -32.0f);
  const int32_t i = (int32_t)u;
  const float* t = g_exp2 + i;
  return fmaf(u - (float)i, t[1] - t[0], t[0]);
}

/* ---- envelopes ---- */

/* RepeatTime's note values, in beats. */
static const double kRepeatBeats[15] = {1.0 / 12, 0.125, 1.0 / 6, 0.25, 1.0 / 3,
                                        0.5, 2.0 / 3, 1.0, 4.0 / 3, 2.0,
                                        4.0, 6.0, 8.0, 12.0, 16.0};

/* A step count as an int32, truncated toward zero; past int32 it holds at
 * INT32_MAX or INT32_MIN, and NaN gives 0. The longest segments, with every
 * time factor at its top, run past 2^31 steps (over six hours). */
int32_t le_env_steps(float n) {
  if (n >= 2147483648.0f) return INT32_MAX;
  if (n >= -2147483648.0f) return (int32_t)n;
  return n == n ? INT32_MIN : 0;
}

/* A state's length in steps (samples, or ticks for an event envelope):
 * its time x the rate / the step x the three time factors, rounded, at
 * least the step's size in samples; sustain's and the fast fade's glide 1
 * ms, at least 32. */
float le_env_length(const le_env* e, const le_env_par* p, int32_t state, float rate_ms) {
  const float r = e->res < 1.0f ? 1.0f : e->res;
  const float lo = 1.0f / (e->res < 1.0f ? e->res : 1.0f);
  float n;
  if (state == LE_ENV_SUSTAIN || state == LE_ENV_FADE) {
    n = (float)le_env_steps(roundf(rate_ms / r));
    if (r > n) n = r;
    if (n < lo) n = lo;
    const float m = r < 32.0f ? 32.0f : r;
    return n < m ? m : n;
  }
  const float t = state == LE_ENV_ATTACK ? p->at : state == LE_ENV_DECAY ? p->dt
                : state == LE_ENV_LOOP ? p->lt : state == LE_ENV_RELEASE ? p->rt : 1.0f;
  n = (t * rate_ms) / r * (e->fvel * e->fglob * e->fmod);
  n = (float)le_env_steps(roundf(n));
  if (r > n) n = r;
  return n < lo ? lo : n;
}

/* A state's target (before the scale), its slope, and the level it jumps
 * to when it starts afresh (< 0: it starts from the current value). */
static float env_target(const le_env_par* p, int32_t state) {
  switch (state) {
    case LE_ENV_ATTACK: return p->dl;
    case LE_ENV_DECAY:
    case LE_ENV_SUSTAIN: return p->sl;
    case LE_ENV_LOOP: return p->al;
    default: return p->rl;
  }
}
static float env_slope(const le_env_par* p, int32_t state) {
  switch (state) {
    case LE_ENV_ATTACK: return p->as;
    case LE_ENV_DECAY: return p->ds;
    case LE_ENV_LOOP:
    case LE_ENV_FADE: return 0.0f;
    case LE_ENV_RELEASE: return p->rs;
    default: return 1.0f;
  }
}

/* The one-pole's coefficient: within 10^-4.2 of the target as its time
 * runs out, for a span of at least twice that. */
static float env_onepole(float span, float n) {
  const float eps = fmaf(g_env_eps, 1.0f, 1e-12f);
  const float two = eps + eps;
  const float s = two <= fabsf(span) ? fabsf(span) : two;
  if (n <= 10.0f) n = 10.0f;
  return 1e-12f - le_logf(eps / s) / n;
}

/* The linear and one-pole generator aimed from the current value at
 * `target` over `n` samples: slope 0 steps linearly, slope 1 runs the
 * one-pole; any other slope keeps the coefficients it had. */
static void env_aim(le_env* e, float slope, float target, float n) {
  if (slope == 1.0f) {
    const float c = env_onepole(-(target - e->y), n);
    e->b = 1.0f - c;
    e->a = c * target;
  } else if (slope == 0.0f) {
    e->a = (target - e->y) / n;
    e->b = 1.0f;
  }
}

/* The curved generator from the current value to `target` over `n`
 * samples: a straight line weighted 1 - |s| and the shape weighted |s|,
 * the shape's position a 30-bit phase. */
void le_env_curve_aim(le_env* e, float slope, float target, float n) {
  const float span = e->y - target;
  e->cscale = (double)(fabsf(slope) * span) * 9.313225746154785e-10;
  e->cshape = slope <= 0.0f;
  const float lin = 1.0f - fabsf(slope);
  const int32_t steps = le_env_steps(n);
  int32_t inc = steps != 0 ? 0x40000000 / steps : 0;
  if (inc < 2) inc = 1;
  e->cphase = 0;
  e->cinc = inc;
  e->cbase = (double)(lin * span + target);
  e->cslope = (double)(-(lin * span) / n);
}

void le_env_hold(le_env* e) {
  if (e->curved) {
    e->cshape = 0;
    e->cscale = 0.0;
    e->cphase = 0;
    e->cinc = 0;
    e->cbase = (double)e->y;
    e->cslope = 0.0;
  } else {
    e->b = 1.0f;
    e->a = 0.0f;
  }
}

/* One sample of the curved generator. */
float le_env_curve_tick(le_env* e) {
  const uint32_t i = e->cphase >> 18;
  const int32_t f = (int32_t)((e->cphase >> 10) & 0xffu);
  e->y = (float)(e->cbase + (double)(int32_t)(g_curve_t0[e->cshape][i] +
                                              g_curve_t1[e->cshape][i] * f) * e->cscale);
  e->cphase += (uint32_t)e->cinc;
  e->cbase += e->cslope;
  return e->y;
}

/* Starts `state`, from the level it starts at or (`from_current`) from the
 * current value. */
void le_env_set(le_env* e, const le_env_par* p, int32_t state, int from_current,
                    float rate_ms) {
  e->state = state;
  float start = e->y;
  if (!from_current) {
    if (state == LE_ENV_ATTACK) start = p->al * e->scale;
    else if (state == LE_ENV_DECAY) start = p->dl * e->scale;
    else if (state == LE_ENV_SUSTAIN) start = p->sl * e->scale;
  }
  const float target = env_target(p, state) * e->scale;
  const float n = le_env_length(e, p, state, rate_ms);
  const float slope = env_slope(p, state);
  if (e->auto_curve) e->curved = !(slope == 0.0f || slope == 1.0f);
  e->y = start;
  if (e->curved) le_env_curve_aim(e, slope, target, n);
  else env_aim(e, slope, target, n);
  e->timer = le_env_steps(n);
  e->since = 0;
}

/* What follows a state that has run its time. Returns
 * 1 when the envelope has just ended. */
int le_env_end(le_env* e, const le_env_par* p, float rate_ms) {
  switch (e->state) {
    case LE_ENV_ATTACK: le_env_set(e, p, LE_ENV_DECAY, 0, rate_ms); break;
    case LE_ENV_DECAY:
      le_env_set(e, p, p->loop == LE_ENV_LOOP_TRIGGER ? LE_ENV_RELEASE : p->loop == LE_ENV_LOOP_LOOP ? LE_ENV_LOOP : LE_ENV_SUSTAIN,
              0, rate_ms);
      break;
    case LE_ENV_LOOP: le_env_set(e, p, LE_ENV_ATTACK, 0, rate_ms); break;
    case LE_ENV_SUSTAIN:
      le_env_hold(e);
      e->timer = -1;
      break;
    case LE_ENV_RELEASE:
      if (e->early) {
        le_env_set(e, p, LE_ENV_FADE, 0, rate_ms);
        e->repeat = -1.0;
        break;
      }
      /* fall through */
    case LE_ENV_FADE:
      e->state = LE_ENV_OFF;
      le_env_hold(e);
      e->timer = -1;
      e->since = 0;
      return 1;
    default: break;
  }
  e->since = 0;
  return 0;
}

/* A running segment aimed afresh at its scaled target over the steps it has
 * left: its length less `gone` steps, or its end when no more than one step
 * of `res` samples is left. The loop return and the fades run on. Returns 1
 * when the envelope has just ended. */
int le_env_reaim(le_env* e, const le_env_par* p, float res, float gone, float rate_ms) {
  if (e->state > LE_ENV_RELEASE || e->state == LE_ENV_LOOP) return 0;
  const float n = le_env_length(e, p, e->state, rate_ms);
  float left;
  if (e->state == LE_ENV_SUSTAIN) {
    if (n <= 1.0f) return le_env_end(e, p, rate_ms);
    left = n;
  } else {
    const float rest = n - gone;
    left = rest <= n ? rest : n;
    if (rest < 0.0f) left = 0.0f;
    if (res * left <= (res < 1.0f ? 1.0f : res)) return le_env_end(e, p, rate_ms);
  }
  const float target = env_target(p, e->state) * e->scale;
  if (e->curved) le_env_curve_aim(e, env_slope(p, e->state), target, left);
  else env_aim(e, env_slope(p, e->state), target, left);
  e->timer = le_env_steps(left);
  return 0;
}

/* A new scale: the running segment aimed afresh over the time it has left.
 * Returns 1 when the envelope has just ended. */
int le_env_rescale(le_env* e, const le_env_par* p, float scale, float rate_ms) {
  if (e->scale == scale) return 0;
  e->scale = scale;
  return le_env_reaim(e, p, e->res, (float)e->since, rate_ms);
}

/* Beat's and Sync's repeat, in samples from now: Beat counts its period
 * from the note, Sync moves it on to the song's sixteenth grid. */
static double env_repeat_start(const le_env_par* p, double clock, float bpm, int32_t rate) {
  const double spb = 60.0 / (double)bpm * (double)rate;
  const double period = kRepeatBeats[p->repeat] * spb;
  if (p->loop != LE_ENV_LOOP_SYNC) return period;
  const double grid = 0.25 * spb;
  const double at = clock + period;
  return ceil(at / grid - 1e-6) * grid - clock;
}

/* The note's start: the attack from its initial level, or the decay from
 * its peak when the attack is the minimal 0.1 ms. */
void le_env_note_on(le_env* e, const le_env_par* p, float rate_ms, double clock,
                        float bpm, int32_t rate) {
  const int attack = fabsf(p->at + -0.1f) > 0.01f;
  le_env_set(e, p, attack ? LE_ENV_ATTACK : LE_ENV_DECAY, 0, rate_ms);
  e->repeat = (p->loop == LE_ENV_LOOP_BEAT || p->loop == LE_ENV_LOOP_SYNC)
                  ? env_repeat_start(p, clock, bpm, rate) : -1.0;
}

/* The note's end: the release from the current value; Trigger ignores it.
 * A carrier's envelope already below -60 dB of its scale fades at once,
 * and its exponential release ends where it crosses that level. */
void le_env_note_off(le_env* e, const le_env_par* p, float rate_ms) {
  if (p->loop == LE_ENV_LOOP_TRIGGER) return;
  float db = e->scale <= 0.0f ? -200.0f : le_log10f(e->scale) * 20.0f + -60.0f;
  if (db < -84.0f) db = -84.0f;
  const float floor_level = le_exp10f(db * 0.05f);
  e->repeat = -1.0;
  if (e->early && e->y < floor_level) {
    le_env_set(e, p, LE_ENV_FADE, 1, rate_ms);
    return;
  }
  le_env_set(e, p, LE_ENV_RELEASE, 1, rate_ms);
  if (e->early && p->rs == 1.0f && !e->curved) {
    const float t = (le_logf(floor_level) - le_logf(e->y)) / (e->b + -1.0f);
    const float n = 1.0f <= t * 1.0f ? t * 1.0f : 1.0f;
    const int32_t at = le_env_steps(n);
    if (at <= e->timer) e->timer = at;
  }
}

/* Steal: every state fades to the end level over 1 ms. */
void le_env_steal(le_env* e, const le_env_par* p, float rate_ms) {
  le_env_set(e, p, LE_ENV_FADE, 1, rate_ms);
  e->repeat = -1.0;
}

/* Before a sample: a state whose time has run out moves on, and Beat and
 * Sync retrigger the attack from the current value when their period
 * comes round, unless the envelope is releasing or off.
 * Returns 1 when the envelope has just ended. */
int le_env_due(le_env* e, const le_env_par* p, float rate_ms, float bpm, int32_t rate) {
  int ended = 0;
  if (e->repeat >= 0.0) {
    e->repeat -= (double)e->res;
    if (e->repeat < 0.0) {
      e->repeat += kRepeatBeats[p->repeat] * 60.0 / (double)bpm * (double)rate;
      if (e->state != LE_ENV_RELEASE && e->state != LE_ENV_OFF) le_env_set(e, p, LE_ENV_ATTACK, 1, rate_ms);
    }
  }
  if (e->timer == 0) ended = le_env_end(e, p, rate_ms);
  return ended;
}

/* After a sample. */
void le_env_step(le_env* e) {
  if (e->timer > 0) e->timer--;
  e->since = (int32_t)((uint32_t)e->since + 1u); /* wraps after 2^31 steps */
}

/* An event envelope's tick: a state that
 * has run its time moves on, then it passes on the value it computed the
 * tick before and computes the next. */
float le_env_event(le_env* e, const le_env_par* p, float rate_ms, float bpm,
                       int32_t rate) {
  if (e->fresh) e->fresh = 0;
  else le_env_step(e);
  le_env_due(e, p, rate_ms, bpm, rate);
  const float out = e->y;
  if (e->state != LE_ENV_OFF) le_env_curve_tick(e);
  return out;
}

void le_morph_weights(float m, float* w) {
  m = m - floorf(m);
  const float u = 4.0f * m;
  const float cl = clampf(fabsf(u - 1.5f) - 0.5f, 0.0f, 1.0f);
  const float ch = clampf(1.5f - fabsf(u - 2.5f), 0.0f, 1.0f);
  const float s = cl + ch;
  w[0] = cl;
  w[1] = sqrtf(fmaxf(0.0f, 1.0f - s * s));
  w[2] = ch;
}

float le_clean_pick(int32_t type, const float* w, float l, float b, float h) {
  switch (type) {
    case 0: return l;
    case 1: return h;
    case 2: return b;
    case 3: return l + h;
    default: return fmaf(w[2], h, fmaf(w[0], l, w[1] * b));
  }
}

void le_clean_tick(float* st, float x, float g, float k, float* lo, float* bp, float* hp) {
  const float sum = g + k;
  const float h = g / fmaf(g, sum, 1.0f);
  const float h2 = h + h;
  const float gh = g * h;
  const float b = st[0], l = st[1];
  const float e = fmaf(l, -2.0f, x + st[2]);
  const float bn = fmaf(sum * -h2, b, fmaf(h, e, b));
  const float ln = fmaf(h2, b, fmaf(gh, e, l));
  st[0] = bn;
  st[1] = ln;
  st[2] = x;
  *lo = ln;
  *bp = bn;
  *hp = fmaf(-k, bn, x) - ln;
}

float le_env_fvel(float tvel_pct, float vel127) {
  const float s = tvel_pct * 0.01f;
  if (s == 0.0f) return 1.0f;
  return le_exp2_linear((vel127 + -70.0f) * s * 8.0f * -0.007874016f);
}

static void tables_build(void) {
  for (int32_t i = 0; i < EXP2_N; ++i) {
    g_exp2[i] = le_exp2f((float)i * 3.0517578e-05f * 64.0f + -32.0f);
  }
  /* the LFO: Sine, Square, Triangle, Saw Up, Saw Down */
  for (int32_t i = 0; i < 512; ++i) {
    g_lfo_tables[0][i] = le_sinf((float)i * 0.012271847f);
    g_lfo_tables[1][i] = i < 256 ? 1.0f : -1.0f;
    g_lfo_tables[2][i] = i < 256 ? -1.0f + (float)i * 0.0078125f
                                 : 1.0f + (float)(i - 256) * -0.0078125f;
    g_lfo_tables[3][i] = i < 511 ? -1.0f + (float)i * 0.0039138943f : -1.0f;
    g_lfo_tables[4][i] = i < 511 ? 1.0f + (float)i * -0.0039138943f : 1.0f;
  }
  g_lfo_tables[0][512] = le_sinf(512.0f * 0.012271847f);
  g_lfo_tables[1][512] = 1.0f;
  g_lfo_tables[2][512] = -1.0f;
  g_lfo_tables[3][512] = -1.0f;
  g_lfo_tables[4][512] = 1.0f;
  /* the envelopes' constants and curve shapes: e^-x and 1 - e^(x - k'),
   * each over 0..k, moved to end at 0 and scaled to start at 1 */
  g_env_eps = le_exp10f(-4.2f);
  g_env_eps_log = -le_logf(g_env_eps);
  g_curve_k = -le_logf(le_exp10f(-3.95f));
  static float v[4096 + 3];
  for (int32_t s = 0; s < 2; ++s) {
    for (int32_t i = 0; i < 4096 + 3; ++i) {
      const float x = g_curve_k * ((float)i * 0.000244140625f) + 0.0f;
      v[i] = s == 0 ? le_expf(-x) : 1.0f - le_expf(x - g_env_eps_log);
    }
    float lo = 3.4028233e+38f;
    for (int32_t i = 0; i < 4096; ++i) lo = v[i] <= lo ? v[i] : lo;
    for (int32_t i = 0; i < 4096 + 3; ++i) v[i] = v[i] - lo;
    float hi = 0.0f;
    for (int32_t i = 0; i < 4096; ++i) hi = hi <= fabsf(v[i]) ? fabsf(v[i]) : hi;
    if (hi != 0.0f) {
      const float r = 1.0f / hi;
      for (int32_t i = 0; i < 4096 + 3; ++i) v[i] = r * v[i];
    }
    for (int32_t i = 0; i < 4096; ++i) g_curve_t0[s][i] = (int32_t)(v[i] * 1073741824.0f);
    for (int32_t i = 0; i < 4095; ++i) {
      g_curve_t1[s][i] = (g_curve_t0[s][i + 1] - g_curve_t0[s][i]) / 256;
    }
    g_curve_t1[s][4095] = 0;
  }
}

static pthread_once_t g_once = PTHREAD_ONCE_INIT;
void le_env_tables(void) { (void)pthread_once(&g_once, tables_build); }

const float* le_lfo_shape(int32_t type) { return g_lfo_tables[type < 0 || type > 4 ? 0 : type]; }
