/*
 * instrument_fx_limiter.c — LE_INST_FX_LIMITER (SEG-109): a look-ahead
 * limiter. The loudest sample of the next few is held, the gain that keeps
 * it under the ceiling is let go by the release, and two running averages
 * draw it as a ramp that is complete when the sample arrives. Mid/side
 * limits the middle and the sides, then the sides together again at the
 * ceiling. Soft Clip rounds what is left over, True Peak also looks between
 * the samples, and Maximize makes up the gain.
 *
 * It plays its look-ahead late: 64 to 262 frames up to 80 kHz.
 */
#include "instrument_fx_dsp.h"

#define LIM_MAX_AHEAD 512
#define LIM_TAPS 12
#define LIM_LINE 1024 /* a power of two over the look-ahead and the taps */

enum { LIM_STANDARD = 0, LIM_SOFT_CLIP, LIM_TRUE_PEAK };

/* A running average of `count` values, summed so that no error builds up. */
typedef struct lim_average {
  float ring[LIM_MAX_AHEAD / 2 + 1];
  float sum, carry;
} lim_average;

/* The loudest of the last `window` values: those that can still be it, from
 * the loudest and oldest on. */
typedef struct lim_hold {
  float value[LIM_MAX_AHEAD + 1];
  uint32_t age[LIM_MAX_AHEAD + 1];
  int32_t first, count;
} lim_hold;

typedef struct lim_release {
  int32_t automatic, legacy;
  float set;
} lim_release;

typedef struct lim_stage {
  int32_t ahead, window, averaged;
  int32_t at, average_at;
  uint32_t now; /* counts frames, and may start over */
  float link;
  float line[2][LIM_LINE];
  lim_hold hold[2];
  float gain[2], slow[2];
  lim_average average[2][2];
} lim_stage;

typedef struct limiter {
  fx_glide v;
  float fs;
  int32_t scale; /* of the look-ahead, 1, 2 or 4 with the rate */
  int32_t routing, mode, maximize;
  float in, threshold, top, makeup;
  lim_release release;
  float a_down, a_up, a_quick, a_fast, a_slow;
  float taps[4][LIM_TAPS];
  int32_t awake, quiet;
  lim_stage stage[2];
} limiter;

static size_t lim_size(int32_t rate) {
  (void)rate;
  return sizeof(limiter);
}

static float lim_default(int32_t p) {
  switch (p) {
    case LE_IFX_LIM_ON:
    case LE_IFX_LIM_LINK:
      return 1.0f;
    case LE_IFX_LIM_CEILING:
    case LE_IFX_LIM_THRESHOLD:
      return -0.3f;
    case LE_IFX_LIM_RELEASE:
      return 100.0f;
    default:
      return 0.0f;
  }
}

static float lim_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_LIM_GAIN:
      return fx_clamp(v, -24.0f, 24.0f);
    case LE_IFX_LIM_CEILING:
    case LE_IFX_LIM_THRESHOLD:
    case LE_IFX_LIM_OUTPUT:
      return fx_clamp(v, -24.0f, 0.0f);
    case LE_IFX_LIM_RELEASE:
      return fx_clamp(v, 0.01f, 3000.0f);
    case LE_IFX_LIM_LINK:
    case LE_IFX_LIM_LINK_MID_SIDE:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_LIM_LOOKAHEAD:
    case LE_IFX_LIM_MODE:
      return fx_choice(v, 2.0f);
    default:
      return fx_switch(v);
  }
}

static int lim_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_LIM_GAIN:
    case LE_IFX_LIM_CEILING:
    case LE_IFX_LIM_RELEASE:
    case LE_IFX_LIM_LINK:
    case LE_IFX_LIM_LINK_MID_SIDE:
    case LE_IFX_LIM_THRESHOLD:
    case LE_IFX_LIM_OUTPUT:
      return 0;
    default:
      return 1;
  }
}

static float lim_pole(const limiter* l, float seconds) {
  const float t = l->fs * seconds;
  return -le_expm1f(-1.0f / (t < 1.0e-6f ? 1.0e-6f : t));
}

/* The stage's gain back at 1, its sound kept. */
static void lim_settle(lim_stage* s) {
  const float share = 1.0f / (float)s->averaged;
  s->average_at = 0;
  for (int c = 0; c < 2; ++c) {
    s->hold[c].first = s->hold[c].count = 0;
    s->gain[c] = s->slow[c] = 1.0f;
    for (int k = 0; k < 2; ++k) {
      lim_average* a = &s->average[c][k];
      for (int32_t i = 0; i < s->averaged; ++i) a->ring[i] = share;
      a->sum = 1.0f;
      a->carry = 0.0f;
    }
  }
}

static int lim_reset(void* d) {
  limiter* l = (limiter*)d;
  for (int k = 0; k < 2; ++k) {
    memset(l->stage[k].line, 0, sizeof(l->stage[k].line));
    lim_settle(&l->stage[k]);
  }
  l->awake = 0;
  return 1;
}

/* The look-ahead is in frames, more of them at the higher rates. */
static int32_t lim_scale(int32_t sample_rate) {
  return sample_rate <= 80000 ? 1 : sample_rate <= 160000 ? 2 : 4;
}

static void lim_stage_set(const limiter* l, lim_stage* s, int32_t lookahead, int32_t legacy) {
  int32_t ahead = (64 << lookahead) * l->scale;
  if (ahead > LIM_MAX_AHEAD) ahead = LIM_MAX_AHEAD;
  const int changed = ahead != s->ahead;
  s->ahead = ahead;
  s->window = legacy ? ahead : ahead + 1;
  s->averaged = ahead / 2 + 1;
  if (changed) lim_settle(s);
}

static void lim_coefficients(limiter* l) {
  const float* v = l->v.now;
  const int32_t maximize = v[LE_IFX_LIM_MAXIMIZE] != 0.0f;
  const int restart = maximize != l->maximize;
  l->routing = v[LE_IFX_LIM_ROUTING] != 0.0f;
  l->mode = (int32_t)v[LE_IFX_LIM_MODE];
  l->maximize = maximize;
  l->in = fx_db(v[LE_IFX_LIM_GAIN]);
  l->threshold = fx_db(v[maximize ? LE_IFX_LIM_THRESHOLD : LE_IFX_LIM_CEILING]);
  l->top = fx_db(v[maximize ? LE_IFX_LIM_OUTPUT : LE_IFX_LIM_CEILING]);
  l->makeup = maximize ? l->top / l->threshold : 1.0f;
  l->release.automatic = v[LE_IFX_LIM_AUTO_RELEASE] != 0.0f;
  l->release.legacy = v[LE_IFX_LIM_LEGACY] != 0.0f;
  l->release.set =
      lim_pole(l, fx_log_param(v[LE_IFX_LIM_RELEASE], 0.01f, 3000.0f) * 0.001f);
  lim_stage_set(l, &l->stage[0], (int32_t)v[LE_IFX_LIM_LOOKAHEAD], l->release.legacy);
  lim_stage_set(l, &l->stage[1], 0, 0);
  l->stage[0].link = v[l->routing ? LE_IFX_LIM_LINK_MID_SIDE : LE_IFX_LIM_LINK];
  l->stage[1].link = 1.0f;
  if (restart) lim_reset(l);
}

/* The modified Bessel function of the first kind, order 0. */
/* The three points between two samples, by a sinc of 49 points in a Kaiser
 * window for 60 dB. */
static void lim_make_taps(limiter* l) {
  const double beta = (60.0 - 8.7) * 0.1102;
  for (int p = 1; p < 4; ++p) {
    double h[LIM_TAPS], sum = 0.0;
    for (int j = 0; j < LIM_TAPS; ++j) {
      const int i = p + 4 * j;
      const double at = 2.0 * i / 48.0 - 1.0;
      const double z = 3.141592653589793 * (i / 4.0 - 6.0);
      h[j] = fx_bessel(beta * sqrt(1.0 - at * at)) * le_sin(z) / z;
      sum += h[j];
    }
    for (int j = 0; j < LIM_TAPS; ++j) l->taps[p][j] = (float)(h[j] / sum);
  }
}

static void lim_init(void* d, int32_t sample_rate, const float* v) {
  limiter* l = (limiter*)d;
  l->fs = (float)sample_rate;
  l->scale = lim_scale(sample_rate);
  l->a_down = lim_pole(l, 0.11f);
  l->a_up = lim_pole(l, 0.22f);
  l->a_quick = lim_pole(l, 0.0002f);
  l->a_fast = lim_pole(l, 0.005f);
  l->a_slow = lim_pole(l, 0.25f);
  lim_make_taps(l);
  fx_glide_init(&l->v, sample_rate, v, LE_IFX_LIM_PARAMS);
  lim_coefficients(l);
  lim_reset(l);
}

static void lim_set_values(void* d, const float* v) {
  limiter* l = (limiter*)d;
  fx_glide_to(&l->v, v, lim_jumps);
  lim_coefficients(l);
}

/* The loudest of the sample six before `at` in `line` and the three points
 * between it and the next. */
static float lim_true_peak(const limiter* l, const float* line, int32_t at) {
  float peak = fabsf(line[(at - 6) & (LIM_LINE - 1)]);
  for (int p = 1; p < 4; ++p) {
    float sum = 0.0f;
    for (int j = 0; j < LIM_TAPS; ++j) sum += l->taps[p][j] * line[(at - j) & (LIM_LINE - 1)];
    if (fabsf(sum) > peak) peak = fabsf(sum);
  }
  return peak;
}

static float lim_held(lim_hold* h, float x, uint32_t now, int32_t window) {
  const int32_t size = LIM_MAX_AHEAD + 1;
  while (h->count > 0 && now - h->age[h->first] >= (uint32_t)window) {
    h->first = h->first + 1 == size ? 0 : h->first + 1;
    --h->count;
  }
  while (h->count > 0) {
    int32_t last = h->first + h->count - 1;
    if (last >= size) last -= size;
    if (h->value[last] > x) break;
    --h->count;
  }
  int32_t to = h->first + h->count;
  if (to >= size) to -= size;
  h->value[to] = x;
  h->age[to] = now;
  ++h->count;
  return h->value[h->first];
}

static inline float lim_averaged(lim_average* a, float x, int32_t at) {
  const float d = (x - a->ring[at]) - a->carry;
  a->ring[at] = x;
  const float sum = a->sum + d;
  a->carry = (sum - a->sum) - d;
  a->sum = sum;
  return sum;
}

static float lim_let_go(const limiter* l, const lim_release* r, lim_stage* s, int c, float t) {
  const float e = s->gain[c];
  float next;
  if (r->legacy) {
    float k = r->set;
    if (r->automatic) {
      const float u = fx_clamp((e - 0.85f) / 0.06999999f, 0.0f, 1.0f);
      k = (1.0f - u) * l->a_fast + u * l->a_slow;
    }
    s->slow[c] = 1.0f;
    next = e + (1.0f - e) * k;
  } else if (r->automatic) {
    s->slow[c] += (t - s->slow[c]) * (t <= s->slow[c] ? l->a_down : l->a_up);
    next = e + (s->slow[c] - e) * l->a_quick;
  } else {
    s->slow[c] = t;
    next = e + (t - e) * r->set;
  }
  s->gain[c] = next < t ? next : t;
  return s->gain[c];
}

static void lim_run_stage(const limiter* l, lim_stage* s, const lim_release* release, int true_peak,
                          float threshold, float x[2]) {
  float peak[2];
  s->at = (s->at + 1) & (LIM_LINE - 1);
  for (int c = 0; c < 2; ++c) {
    s->line[c][s->at] = x[c];
    peak[c] = true_peak ? lim_true_peak(l, s->line[c], s->at) : fabsf(x[c]);
  }
  const float most = peak[0] > peak[1] ? peak[0] : peak[1];
  const int32_t late = (s->at - s->ahead - (true_peak ? 6 : 0)) & (LIM_LINE - 1);
  const float share = 1.0f / (float)s->averaged;
  ++s->now;
  for (int c = 0; c < 2; ++c) {
    const float heard = s->link * most + (1.0f - s->link) * peak[c];
    const float held = lim_held(&s->hold[c], heard, s->now, s->window);
    const float t = threshold / (held > threshold ? held : threshold);
    float g = lim_let_go(l, release, s, c, t);
    g = lim_averaged(&s->average[c][0], g * share, s->average_at);
    g = lim_averaged(&s->average[c][1], g * share, s->average_at);
    x[c] = s->line[c][late] * g;
  }
  s->average_at = s->average_at + 1 >= s->averaged ? 0 : s->average_at + 1;
}

static inline float lim_soft(float y, float top) {
  const float r = y / top;
  const float z = top * sqrtf(le_tanhf(r * r));
  return y < 0.0f ? -z : z;
}

static void lim_frame(limiter* l, float* left, float* right) {
  static const lim_release kAuto = {1, 0, 0.0f};
  float x[2] = {l->in * *left, l->in * *right};
  const int soft = l->mode == LIM_SOFT_CLIP, true_peak = l->mode == LIM_TRUE_PEAK;
  if (l->routing) {
    const float mid = (x[0] + x[1]) * 0.5f, side = (x[0] - x[1]) * 0.5f;
    x[0] = mid;
    x[1] = side;
    lim_run_stage(l, &l->stage[0], &l->release, 0, l->threshold, x);
    const float m = x[0], s = x[1];
    x[0] = (m + s) * l->makeup;
    x[1] = (m - s) * l->makeup;
    if (!soft) lim_run_stage(l, &l->stage[1], &kAuto, true_peak, l->top, x);
  } else {
    lim_run_stage(l, &l->stage[0], &l->release, true_peak,
                  soft ? 1.15f * l->threshold : l->threshold, x);
    for (int c = 0; c < 2; ++c) {
      x[c] *= l->makeup;
      if (!soft) x[c] = fx_clamp(x[c], -l->top, l->top);
    }
  }
  *left = soft ? lim_soft(x[0], l->top) : x[0];
  *right = soft ? lim_soft(x[1], l->top) : x[1];
}

static void lim_process(void* d, float* left, float* right, int32_t frames) {
  limiter* l = (limiter*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t end = at + fx_glide_run(&l->v, frames - at, &moved);
    if (moved) lim_coefficients(l);
    for (; at < end; ++at) {
      const int still = left[at] == 0.0f && right[at] == 0.0f;
      if (!l->awake) {
        if (still) continue;
        lim_reset(l);
        l->awake = 1;
        l->quiet = 0;
      }
      lim_frame(l, &left[at], &right[at]);
      l->quiet = still && fabsf(left[at]) <= 1.0e-6f && fabsf(right[at]) <= 1.0e-6f
                     ? l->quiet + 1
                     : 0;
      /* past all it still holds, so nothing is cut */
      if (l->quiet >= 2 * LIM_LINE) l->awake = 0;
    }
  }
}

static int32_t lim_latency(int32_t sample_rate, const float* v) {
  const int32_t scale = lim_scale(sample_rate);
  int32_t n = (64 << (int32_t)v[LE_IFX_LIM_LOOKAHEAD]) * scale;
  if (v[LE_IFX_LIM_ROUTING] == 1.0f && v[LE_IFX_LIM_MODE] != 1.0f) n += 64 * scale;
  return v[LE_IFX_LIM_MODE] == 2.0f ? n + 6 : n;
}

const le_inst_fx le_ifx_limiter = {
    .id = LE_INST_FX_LIMITER,
    .params = LE_IFX_LIM_PARAMS,
    .size = lim_size,
    .def = lim_default,
    .clamp = lim_clamp,
    .init = lim_init,
    .set_values = lim_set_values,
    .reset = lim_reset,
    .process = lim_process,
    .latency = lim_latency,
};
