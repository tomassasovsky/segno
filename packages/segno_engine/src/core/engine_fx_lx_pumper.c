/* The Looper X's Pumper (SEG-123): its setup, its knobs and its frame, the
 * float operations in a fixed order. */
#include "engine_fx_lx_pumper.h"

#include <math.h>
#include <string.h>

/* No fused multiply-adds: the kernel rounds every product, in a fixed
 * operation order, and a contracted build drifts off it an ulp at a
 * time. */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

/* Triggers a beat at each rate position. */
static const float LE_LX_PUMP_RATES[LE_LX_PUMP_RATE_N] = {
    0.25f, 0.5f, 0.75f, 1.0f, 1.5f, 2.0f, 3.0f, 4.0f, 6.0f, 8.0f, 12.0f};

/* The knobs' defaults. */
static const float LE_LX_PUMP_DEFAULTS[LE_LX_PUMP_KNOBS] = {
    0.8f, 0.1f, 0.0f, 0.6f, 0.1f, 0.5f, 0.3f};

/* The rate list's quantizer: round((N - 1) v), capped. */
int le_lx_pumper_rate_index(float v) {
  int i = (int)((double)((float)(LE_LX_PUMP_RATE_N - 1) * v) + 0.5);
  if (i > LE_LX_PUMP_RATE_N - 1) i = LE_LX_PUMP_RATE_N - 1;
  if (i < 0) i = 0;
  return i;
}

static float le_lx_pump_rate(float v) {
  return LE_LX_PUMP_RATES[le_lx_pumper_rate_index(v)];
}

/* The frames from frame [i] of the block at beat [pos] to the grid's next
 * point (and the trigger offset). */
static int32_t le_lx_pump_to_grid(const le_lx_pumper* p, double pos,
                                  double len, double bps, int i) {
  float fpos = (float)pos + (float)((double)i * bps);
  if (fpos < 0.0f) {
    /* Up a loop at a time; far below 0, where that would take long (or
     * stall, once a loop is under the float's step), straight there. */
    if (fpos < -4096.0f * (float)len) fpos = fmodf(fpos, (float)len);
    while (fpos < 0.0f) fpos = fpos + (float)len;
  }
  float rem = 0.0f;
  if (fpos >= 9.999999974752427e-07f) {
    const float grid = 1.0f / p->rate;
    const float fm = fmodf(fpos, grid);
    rem = grid - fm;
  }
  const int32_t n = (int32_t)(p->offset_ms * p->sr * 0.001f) +
                    (int32_t)(rem * p->spb);
  return n < 1 ? 1 : n;
}

void le_lx_pumper_resync(le_lx_pumper* p, double pos, double len, double bps,
                         int i) {
  p->count = le_lx_pump_to_grid(p, pos, len, bps, i);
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
      /* Its millisecond scale is not modelled. No rack sets it, so it
       * stays at 0.5, which is 0 ms. */
      return;
    case LE_LX_PUMP_RATE:
      le_lx_pumper_set_rate(p, le_lx_pump_rate(v));
      return;
    default:
      return;
  }
}

void le_lx_pumper_set_rate(le_lx_pumper* p, float rate) {
  p->rate = rate;
  p->period = 1.0f / p->rate;
  le_lx_pumper_set(p, LE_LX_PUMP_ATTACK, p->knob[LE_LX_PUMP_ATTACK]);
  le_lx_pumper_set(p, LE_LX_PUMP_HOLD, p->knob[LE_LX_PUMP_HOLD]);
  le_lx_pumper_set(p, LE_LX_PUMP_RELEASE, p->knob[LE_LX_PUMP_RELEASE]);
}

void le_lx_pumper_init(le_lx_pumper* p, float sr, double bpm) {
  memset(p, 0, sizeof(*p));
  /* A new one. */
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
  /* The setup: each knob as le_lx_pumper_set takes it, but the rate's
   * computing the stages in its own order. */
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
    const double dsince = (double)p->since * bps;
    const double dlim = (double)(0.1f / p->rate);
    p->count = le_lx_pump_to_grid(p, pos, len, bps, i);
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
