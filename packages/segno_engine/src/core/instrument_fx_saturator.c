/*
 * instrument_fx_saturator.c — LE_INST_FX_SATURATOR (SEG-109): a curve with
 * a gain before and after it. Around the curve sit two bells and, after it,
 * their inverses, so the curve bites harder where they lift; an optional DC
 * filter and clip; and an optional 4x oversampler for the curve alone.
 *
 * The oversampler holds the sound back by 3 frames, and the dry signal
 * waits as long.
 */
#include "instrument_fx_dsp.h"

#define SAT_CHUNK 256 /* the most frames the strip hands over */

typedef struct sat_bell { float h, g, gk, k, b; } sat_bell; /* coefficients */
typedef struct sat_svf { float s1, s2; } sat_svf;
typedef struct sat_dc { float x1, y1, x2, y2; } sat_dc;
/* An all-pass pair in series: one branch of a half-band filter. */
typedef struct sat_branch { float a, b; } sat_branch;

typedef struct sat_channel {
  sat_svf pre_low, pre_high, post_low, post_high;
  sat_dc dc_in, dc_out;
  sat_branch up1[2], up2[2], down1[2], down2[2]; /* even and odd */
  float held1, held2;
  float dry[3]; /* the last inputs, the oldest first */
} sat_channel;

typedef struct saturator {
  fx_glide v;
  float fs;
  float in, out, wet;
  int32_t type, clip, color, dc, over;
  sat_bell pre_low, pre_high, post_low, post_high;
  float r_in1, r_in2, r_out; /* the DC filters' poles */
  float threshold;
  float ws_drive, ws_lin, ws_curve, ws_damp, ws_period, ws_depth;
  sat_channel ch[2];
} saturator;

static size_t sat_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(saturator);
}

static float sat_default(int32_t p) {
  switch (p) {
    case LE_IFX_SAT_ON:
    case LE_IFX_SAT_DRY_WET:
    case LE_IFX_SAT_WS_DRIVE:
    case LE_IFX_SAT_OVERSAMPLING:
      return 1.0f;
    case LE_IFX_SAT_COLOR_FREQ:
      return 1000.0f;
    case LE_IFX_SAT_COLOR_WIDTH:
      return 0.3f;
    case LE_IFX_SAT_THRESHOLD:
      return -50.0f;
    case LE_IFX_SAT_WS_LIN:
      return 0.5f;
    default:
      return 0.0f;
  }
}

static float sat_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_SAT_PRE_DRIVE:
    case LE_IFX_SAT_BASE_DRIVE:
      return fx_clamp(v, -36.0f, 36.0f);
    case LE_IFX_SAT_TYPE:
      return fx_choice(v, 7.0f);
    case LE_IFX_SAT_COLOR_FREQ:
      return fx_clamp(v, 30.0f, 18500.0f);
    case LE_IFX_SAT_COLOR_DEPTH:
      return fx_clamp(v, -24.0f, 24.0f);
    case LE_IFX_SAT_POST_CLIP:
      return fx_choice(v, 2.0f);
    case LE_IFX_SAT_POST_DRIVE:
      return fx_clamp(v, -36.0f, 0.0f);
    case LE_IFX_SAT_THRESHOLD:
      return fx_clamp(v, -50.0f, 0.0f);
    case LE_IFX_SAT_ON:
    case LE_IFX_SAT_PRE_DC:
    case LE_IFX_SAT_COLOR_ON:
    case LE_IFX_SAT_OVERSAMPLING:
      return fx_switch(v);
    default: /* the width, the mix and the waveshaper's own */
      return fx_clamp(v, 0.0f, 1.0f);
  }
}

/* The switches and choices. */
static int sat_jumps(int32_t p) {
  return p == LE_IFX_SAT_ON || p == LE_IFX_SAT_PRE_DC || p == LE_IFX_SAT_TYPE ||
         p == LE_IFX_SAT_COLOR_ON || p == LE_IFX_SAT_POST_CLIP || p == LE_IFX_SAT_OVERSAMPLING;
}

/* A bell at `g` that lifts by `gain`, `width` its 1/Q at a gain of 1. */
static sat_bell bell(float g, float width, float gain) {
  sat_bell c;
  c.g = g;
  c.k = width / sqrtf(gain);
  c.b = gain * c.k;
  c.gk = g + c.k;
  c.h = g / (1.0f + g * c.gk);
  return c;
}

static void sat_coefficients(saturator* s) {
  const float* v = s->v.now;
  s->in = fx_db(v[LE_IFX_SAT_PRE_DRIVE]);
  s->out = fx_db(v[LE_IFX_SAT_POST_DRIVE]);
  s->wet = v[LE_IFX_SAT_DRY_WET];
  s->type = (int32_t)v[LE_IFX_SAT_TYPE];
  s->clip = (int32_t)v[LE_IFX_SAT_POST_CLIP];
  s->color = v[LE_IFX_SAT_COLOR_ON] != 0.0f;
  s->dc = v[LE_IFX_SAT_PRE_DC] != 0.0f;
  s->over = v[LE_IFX_SAT_OVERSAMPLING] != 0.0f;
  if (s->color) {
    const float low = fx_db(v[LE_IFX_SAT_BASE_DRIVE]);
    const float g_low = fx_tan_half(251.32742f / s->fs); /* 40 Hz */
    s->pre_low = bell(g_low, 10.0f, low);
    s->post_low = bell(g_low, 10.0f, 1.0f / low);
    const float high = fx_db(v[LE_IFX_SAT_COLOR_DEPTH]);
    const float freq = fx_log_param(v[LE_IFX_SAT_COLOR_FREQ], 30.0f, 18500.0f);
    const float g_high = fx_tan_half(6.2831855f * freq / s->fs);
    const float width = 1.0f / (2.0f - 1.7f * v[LE_IFX_SAT_COLOR_WIDTH]);
    s->pre_high = bell(g_high, width, high);
    s->post_high = bell(g_high, width, 1.0f / high);
  }
  s->threshold = 0.999f * fx_db(v[LE_IFX_SAT_THRESHOLD]);
  s->ws_drive = v[LE_IFX_SAT_WS_DRIVE];
  s->ws_lin = v[LE_IFX_SAT_WS_LIN];
  s->ws_curve = v[LE_IFX_SAT_WS_CURVE];
  s->ws_damp = v[LE_IFX_SAT_WS_DAMP];
  s->ws_period = v[LE_IFX_SAT_WS_PERIOD] * v[LE_IFX_SAT_WS_PERIOD];
  s->ws_depth = v[LE_IFX_SAT_WS_DEPTH] * v[LE_IFX_SAT_WS_DEPTH];
}

static void sat_init(void* d, int32_t sample_rate, const float* v) {
  saturator* s = (saturator*)d;
  s->fs = (float)sample_rate;
  const float ratio = 44100.0f / s->fs;
  s->r_in1 = le_powf(0.9950000047683716f, ratio);
  s->r_in2 = le_powf(0.996999979019165f, ratio);
  s->r_out = le_powf(0.9990000128746033f, ratio);
  fx_glide_init(&s->v, sample_rate, v, LE_IFX_SAT_PARAMS);
  sat_coefficients(s);
}

static void sat_set_values(void* d, const float* v) {
  saturator* s = (saturator*)d;
  fx_glide_to(&s->v, v, sat_jumps);
  sat_coefficients(s);
}

static int sat_reset(void* d) {
  saturator* s = (saturator*)d;
  memset(s->ch, 0, sizeof(s->ch));
  return 1;
}

/* ---- the curves ---- */

static inline float signed_like(float y, float x) { return x < 0.0f ? -y : y; }

static inline float analog_clip(float x) {
  const float a = fabsf(x);
  if (a < 0.7079f) return x;
  const float b = a < 2.0f ? a : 2.0f;
  return signed_like((((-0.2274f * b + 1.5589f) * b - 4.0289f) * b + 4.6832f) * b - 1.0843f, x);
}

/* sin(t) for any t. */
static inline float sin_any(float t) {
  const float u = t + 1.5707964f;
  const float n = floorf((u + 3.1415927f) * 0.15915494f);
  return fx_sin(fx_clamp(fabsf(u - 6.2831855f * n) - 1.5707964f, -1.5707964f, 1.5707964f));
}

/* atan(t) for t in 0..1. */
static inline float atan_unit(float t) {
  const float s = t * t;
  const float a = ((-0.013583749f * s + 0.05795067f) * s - 0.121899635f) * s + 0.19600403f;
  return t * (1.0f + (a * s - 0.33307317f) * s);
}

/* The waveshaper: a line and a sine bent by the curve, with ripples of
 * `period` and `depth`, damped near zero. */
static inline float ws_shape(const saturator* s, float z) {
  const float z2 = z * z;
  const float damp = 1.0f / (1.0f + 64.0f * s->ws_damp / (1.0f + 10000.0f * z2 * z2));
  const float wave = s->ws_lin * z +
                     0.5f * s->ws_depth * sin_any(3.1415927f * (60.0f * s->ws_period + 1.0f) * z) +
                     sin_any(6.2831f * s->ws_curve * z2);
  return (1.0f - s->ws_drive) * z + s->ws_drive * damp * wave;
}

/* It is read off a grid of 4096 steps over -10..10, whose straight lines
 * are part of the sound. */
static inline float waveshaper(const saturator* s, float x) {
  const float p = (fx_clamp(x, -10.0f, 10.0f) + 10.0f) * 204.8f;
  const float i = floorf(p);
  const float k = p - i;
  return (1.0f - k) * ws_shape(s, 0.0048828125f * i - 10.0f) +
         k * ws_shape(s, 0.0048828125f * (i + 1.0f) - 10.0f);
}

static void run_curve(const saturator* s, float* x, int32_t n) {
  switch (s->type) {
    case 0: /* Analog Clip */
      for (int32_t i = 0; i < n; ++i) x[i] = analog_clip(x[i]);
      break;
    case 1: /* Soft Sine */
      for (int32_t i = 0; i < n; ++i) x[i] = fx_sin(fx_clamp(x[i], -1.0f, 1.0f) * 1.5707964f);
      break;
    case 2: { /* Bass Shaper */
      const float t = s->threshold;
      const float room = 1.0f - t;
      for (int32_t i = 0; i < n; ++i) {
        const float a = fabsf(x[i]);
        if (a > t) x[i] = signed_like(1.0f - room * fx_exp2(1.442695f * (t - a) / room), x[i]);
      }
      break;
    }
    case 3: /* Medium Curve */
      for (int32_t i = 0; i < n; ++i) {
        const float a = fabsf(x[i]);
        const float b = 2.0f - 3.0f * a;
        const float bent = a < 0.666f ? (3.0f - b * b) / 3.0f : 1.0f;
        x[i] = a < 0.333f ? 2.0f * x[i] : signed_like(bent, x[i]);
      }
      break;
    case 4: /* Hard Curve */
      for (int32_t i = 0; i < n; ++i) {
        const float m = 10.0f * fabsf(fx_clamp(x[i], -4.0f, 4.0f));
        const float r = m <= 1.0f ? atan_unit(m) : 1.5707964f - atan_unit(1.0f / m);
        x[i] = signed_like(0.67975074f * r, x[i]);
      }
      break;
    case 5: /* Sinoid Fold */
      for (int32_t i = 0; i < n; ++i) {
        x[i] = x[i] > 9.0f ? 1.0f : x[i] < -9.0f ? -1.0f : sin_any(x[i] * 1.5707964f);
      }
      break;
    case 6: /* Digital Clip */
      for (int32_t i = 0; i < n; ++i) x[i] = fx_clamp(x[i], -1.0f, 1.0f);
      break;
    default: /* Waveshaper */
      for (int32_t i = 0; i < n; ++i) x[i] = waveshaper(s, x[i]);
      break;
  }
}

/* ---- the filters ---- */

static void run_bell(const sat_bell* c, sat_svf* z, float* x, int32_t n) {
  float s1 = z->s1, s2 = z->s2;
  for (int32_t i = 0; i < n; ++i) {
    const float e = x[i] - s2;
    const float i1 = c->h * (e - c->gk * s1);
    const float i2 = c->h * (s1 + c->g * e);
    const float bp = s1 + i1;
    const float lp = s2 + i2;
    s1 += 2.0f * i1;
    s2 += 2.0f * i2;
    const float hp = x[i] - c->k * bp - lp;
    x[i] = lp + c->b * bp + hp;
  }
  z->s1 = s1;
  z->s2 = s2;
}

static void run_dc(float r1, float r2, sat_dc* z, float* x, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    const float y1 = x[i] - z->x1 + r1 * z->y1;
    z->x1 = x[i];
    const float y2 = y1 - z->y1 + r2 * z->y2;
    z->y1 = y1;
    z->y2 = y2;
    x[i] = y2;
  }
}

/* A half-band filter's two branches, even and odd, of two all-passes each. */
static inline float even(sat_branch* z, float x) {
  const float a = 0.12073211751675449f * x + z->a;
  z->a = x - 0.12073211751675449f * a;
  const float b = 0.6632020224193995f * a + z->b;
  z->b = a - 0.6632020224193995f * b;
  return b;
}

static inline float odd(sat_branch* z, float x) {
  const float a = 0.3903621872345006f * x + z->a;
  z->a = x - 0.3903621872345006f * a;
  const float b = 0.890786832653497f * a + z->b;
  z->b = a - 0.890786832653497f * b;
  return b;
}

static void run_oversampled(const saturator* s, sat_channel* c, float* x, int32_t n) {
  float q[4 * SAT_CHUNK];
  for (int32_t i = 0; i < n; ++i) {
    const float p0 = even(&c->up1[0], x[i]);
    const float p1 = odd(&c->up1[1], x[i]);
    q[4 * i] = even(&c->up2[0], p0);
    q[4 * i + 1] = odd(&c->up2[1], p0);
    q[4 * i + 2] = even(&c->up2[0], p1);
    q[4 * i + 3] = odd(&c->up2[1], p1);
  }
  run_curve(s, q, 4 * n);
  for (int32_t i = 0; i < n; ++i) {
    const float r0 = 0.5f * (even(&c->down2[0], q[4 * i]) + c->held2);
    c->held2 = odd(&c->down2[1], q[4 * i + 1]);
    const float r1 = 0.5f * (even(&c->down2[0], q[4 * i + 2]) + c->held2);
    c->held2 = odd(&c->down2[1], q[4 * i + 3]);
    x[i] = 0.5f * (even(&c->down1[0], r0) + c->held1);
    c->held1 = odd(&c->down1[1], r1);
  }
}

static void run_channel(const saturator* s, sat_channel* c, float* io, int32_t n) {
  float v[SAT_CHUNK];
  for (int32_t i = 0; i < n; ++i) v[i] = io[i] * s->in;
  if (s->color) {
    run_bell(&s->pre_low, &c->pre_low, v, n);
    run_bell(&s->pre_high, &c->pre_high, v, n);
  }
  if (s->dc) run_dc(s->r_in1, s->r_in2, &c->dc_in, v, n);
  if (s->over) {
    run_oversampled(s, c, v, n);
  } else {
    run_curve(s, v, n);
  }
  if (s->type == 7) run_dc(s->r_out, s->r_out, &c->dc_out, v, n);
  if (s->color) {
    run_bell(&s->post_low, &c->post_low, v, n);
    run_bell(&s->post_high, &c->post_high, v, n);
  }
  if (s->clip == 1) {
    for (int32_t i = 0; i < n; ++i) v[i] = analog_clip(v[i]);
  } else if (s->clip == 2) {
    for (int32_t i = 0; i < n; ++i) v[i] = fx_clamp(v[i], -1.0f, 1.0f);
  }
  const float gain = s->wet * s->out;
  const float dry_gain = 1.0f - s->wet;
  for (int32_t i = 0; i < n; ++i) {
    const float now = io[i];
    const float dry = s->over ? c->dry[0] : now;
    c->dry[0] = c->dry[1];
    c->dry[1] = c->dry[2];
    c->dry[2] = now;
    io[i] = dry * dry_gain + gain * v[i];
  }
}

static void sat_process(void* d, float* left, float* right, int32_t frames) {
  saturator* s = (saturator*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    int32_t n = fx_glide_run(&s->v, frames - at, &moved);
    if (n > SAT_CHUNK) n = SAT_CHUNK;
    if (moved) sat_coefficients(s);
    run_channel(s, &s->ch[0], left + at, n);
    run_channel(s, &s->ch[1], right + at, n);
    at += n;
  }
}

static int32_t sat_latency(int32_t sample_rate, const float* v) {
  (void)sample_rate;
  /* the curve's own is nearer 3: its wet sound is a frame behind its dry */
  return v[LE_IFX_SAT_OVERSAMPLING] != 0.0f ? 2 : 0;
}

const le_inst_fx le_ifx_saturator = {
    .id = LE_INST_FX_SATURATOR,
    .params = LE_IFX_SAT_PARAMS,
    .size = sat_size,
    .def = sat_default,
    .clamp = sat_clamp,
    .init = sat_init,
    .set_values = sat_set_values,
    .reset = sat_reset,
    .rests = fx_rests_at_once,
    .process = sat_process,
    .latency = sat_latency,
};
