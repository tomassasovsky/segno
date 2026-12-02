/* The Looper X's Pumper (Air::WZ::Pumper), ported from its firmware: the
 * constructor (in RhythmicStripProcessor's, FUN_0025d408), prepare
 * (FUN_002e00d0), setParam (FUN_002dd10c) and process (FUN_002e0518). The
 * float operations are the firmware's, in its order (SEG-123). */
#include "engine_fx_lx_pumper.h"

#include <math.h>
#include <string.h>

/* No fused multiply-adds: the firmware rounds every product (its build
 * does not contract), and a contracted port drifts off it by an ulp at a
 * time. */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* Triggers a beat at each rate position (the table at 0x1594e80). */
static const float LE_LX_PUMP_RATES[LE_LX_PUMP_RATE_N] = {
    0.25f, 0.5f, 0.75f, 1.0f, 1.5f, 2.0f, 3.0f, 4.0f, 6.0f, 8.0f, 12.0f};

/* The knobs' defaults (the descriptor table at 0x242449c). */
static const float LE_LX_PUMP_DEFAULTS[LE_LX_PUMP_KNOBS] = {
    0.8f, 0.1f, 0.0f, 0.6f, 0.1f, 0.5f, 0.3f};

/* The rate list's quantizer: round((N - 1) v), capped. */
static float le_lx_pump_rate(float v) {
  int i = (int)((double)((float)(LE_LX_PUMP_RATE_N - 1) * v) + 0.5);
  if (i > LE_LX_PUMP_RATE_N - 1) i = LE_LX_PUMP_RATE_N - 1;
  if (i < 0) i = 0;
  return LE_LX_PUMP_RATES[i];
}

void le_lx_pumper_tempo(le_lx_pumper* p, double bpm) {
  p->spb = (float)(((double)p->sr * 60.0) / bpm);
}

void le_lx_pumper_set(le_lx_pumper* p, int k, float v) {
  if (k < 0 || k >= LE_LX_PUMP_KNOBS) return;
  p->knob[k] = v;
  switch (k) {
    case LE_LX_PUMP_DEPTH:
      p->floor_set = (1.0f - v) * (1.0f - v);
      return;
    case LE_LX_PUMP_ATTACK:
      p->step[0] = 10.0f / (p->period * p->sr * (v + 0.01f));
      return;
    case LE_LX_PUMP_HOLD:
      p->step[1] = 2.0f / (p->period * p->sr * (0.001f + v * v));
      return;
    case LE_LX_PUMP_RELEASE:
      p->step[2] = 1.0f / (p->period * p->sr * (0.01f + v * v));
      return;
    case LE_LX_PUMP_SHAPE:
      p->shape_pow = expf(v * 4.605170249938965f);
      return;
    case LE_LX_PUMP_OFFSET:
      /* Not ported: its millisecond converter (0x2cce78) was not traced.
       * No rack sets it, so it stays at 0.5, which is 0 ms. */
      return;
    case LE_LX_PUMP_RATE:
      p->rate = le_lx_pump_rate(v);
      p->period = 1.0f / p->rate;
      le_lx_pumper_set(p, LE_LX_PUMP_ATTACK, p->knob[LE_LX_PUMP_ATTACK]);
      le_lx_pumper_set(p, LE_LX_PUMP_HOLD, p->knob[LE_LX_PUMP_HOLD]);
      le_lx_pumper_set(p, LE_LX_PUMP_RELEASE, p->knob[LE_LX_PUMP_RELEASE]);
      return;
    default:
      return;
  }
}

void le_lx_pumper_init(le_lx_pumper* p, float sr, double bpm) {
  memset(p, 0, sizeof(*p));
  /* The constructor. */
  p->stage = 3;
  p->progress = 1.0f;
  p->gain = 1.0f;
  p->span = 1.0f;
  p->drop = 43.70869064f;
  p->hold_level = 0.01f;
  p->rel_start = 0.0099999f;
  p->level = 1.0f;
  p->attack_k = -0.10536052f;
  p->offset_ms = 0.0f;
  p->period = 1.0f;
  memcpy(p->knob, LE_LX_PUMP_DEFAULTS, sizeof(p->knob));
  /* First look at the grid now, with no trigger pending (see the header). */
  p->count = 0;
  p->since = 0;
  /* prepare: each knob through setParam's cases, the rate's computing the
   * stages in its own order. */
  p->sr = sr;
  le_lx_pumper_tempo(p, bpm);
  for (int k = 0; k < LE_LX_PUMP_KNOBS; ++k) {
    const float v = p->knob[k];
    switch (k) {
      case LE_LX_PUMP_ATTACK:
        p->step[0] = 10.0f / (p->period * p->sr * (v + 0.01f));
        break;
      case LE_LX_PUMP_HOLD:
        p->step[1] = 2.0f / (p->period * p->sr * (0.001f + v * v));
        break;
      case LE_LX_PUMP_RELEASE:
        p->step[2] = 1.0f / (p->period * p->sr * (0.01f + v * v));
        break;
      case LE_LX_PUMP_SHAPE:
        p->shape_pow = expf(v * 4.605170249938965f);
        break;
      case LE_LX_PUMP_OFFSET:
        break;
      case LE_LX_PUMP_RATE: {
        const float rate = le_lx_pump_rate(v);
        const float period = 1.0f / rate;
        float f = p->sr;
        p->rate = rate;
        p->period = period;
        p->step[0] =
            10.0f / ((p->knob[LE_LX_PUMP_ATTACK] + 0.01f) * f * period);
        f = f * period;
        p->step[1] = 2.0f / ((0.001f + p->knob[LE_LX_PUMP_HOLD] *
                                           p->knob[LE_LX_PUMP_HOLD]) *
                             f);
        p->step[2] = 1.0f / ((0.01f + p->knob[LE_LX_PUMP_RELEASE] *
                                          p->knob[LE_LX_PUMP_RELEASE]) *
                             f);
        break;
      }
      default:
        p->floor_set = (1.0f - v) * (1.0f - v);
    }
  }
  p->gain = 1.0f;
  p->floor_now = p->floor_set;
  p->span = 1.0f - p->floor_set;
}

float le_lx_pumper_gain(le_lx_pumper* p, double pos, double len, double bps,
                        int i) {
  int32_t st;
  float g0, prog, amt, m;
  int attack = 0;
  if (p->count == 0) {
    /* Look at the grid: the frames to its next point. */
    float fpos = (float)pos + (float)((double)i * bps);
    if (fpos < 0.0f) {
      do fpos = fpos + (float)len;
      while (fpos < 0.0f);
    }
    const float rate = p->rate;
    float rem = 0.0f;
    if (fpos >= 9.999999974752427e-07f) {
      const float grid = 1.0f / rate;
      const float fm = fmodf(fpos, grid);
      rem = grid - fm;
    }
    const double dsince = (double)p->since * bps;
    const double dlim = (double)(0.1f / rate);
    p->count = (int32_t)(p->offset_ms * p->sr * 0.001f) +
               (int32_t)(rem * p->spb);
    if (p->count < 1) p->count = 1;
    if (dsince > dlim) {
      /* A trigger: the duck starts from the gain now. */
      const float cur = p->gain;
      g0 = p->floor_set;
      p->since = 1;
      p->stage = 0;
      p->floor_now = g0;
      p->progress = 0.0f;
      amt = 0.0f;
      if (g0 <= cur) amt = cur - g0;
      p->span = amt;
      prog = 0.0f;
      attack = 1;
    }
  }
  if (!attack) {
    st = p->stage;
    g0 = p->floor_now;
    prog = p->progress;
    amt = p->span;
    p->since = p->since + 1;
    if (st == 2) {
      /* The release: a point of its curve every 20 frames, the frames
       * between straight from the one before. */
      float f15 = p->rel_frac;
      float f16 = p->rel_to;
      if (!(f15 < 1.0f)) {
        p->rel_from = f16;
        prog = prog + p->step[2] * 20.0f;
        f15 = 0.0f;
        if (prog <= 1.0f) f15 = 1.0f - prog;
        prog = powf(f15, p->shape_pow);
        p->rel_to = expf(prog * p->drop * -0.10536054521799088f);
        prog = 0.05f;
      } else {
        prog = f15 + 0.05f;
        f16 = f15 * f16 + (1.0f - f15) * p->rel_from;
      }
      m = f16;
      amt = amt * m;
      p->rel_frac = prog;
    } else {
      m = 1.0f;
      if (st == 0) {
        attack = 1;
      } else if (st == 1) {
        amt = amt * p->hold_level;
        m = p->hold_level;
      }
    }
  }
  if (attack) {
    st = 0;
    const float e = expf(p->attack_k * p->drop * prog);
    m = p->level;
    if (e < m) m = e;
    amt = amt * m;
  }
  p->level = m;
  const float gain = amt + g0;
  p->gain = gain;
  /* The stage's progress, and the next stage once it is through. */
  const float pr = p->progress;
  if (!(pr < 1.0f)) {
    switch (st) {
      case 0:
        p->stage = 1;
        p->progress = 0.0f;
        p->span = 1.0f - p->gain;
        break;
      case 1:
        p->rel_frac = 1.0f;
        p->rel_from = p->rel_start;
        p->rel_to = p->rel_start;
        p->progress = 0.0f;
        p->stage = 2;
        p->span = 1.0f - p->floor_now;
        break;
      case 2:
        p->stage = 3;
        p->progress = 0.0f;
        p->span = 1.0f - p->floor_now;
        break;
      default:
        p->span = 1.0f - p->floor_now;
        break;
    }
  } else {
    p->progress = p->step[st] + pr;
  }
  p->count = p->count - 1;
  return gain;
}
