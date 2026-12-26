/*
 * instrument_fx_chorus.c — LE_INST_FX_CHORUS (SEG-109): a delay line read by
 * voices whose times one slow oscillator moves. Chorus reads each side with
 * two voices, Ensemble a mono line with three a third of a turn apart, and
 * Vibrato one voice without the dry sound. The first voice feeds back
 * through a soft clipper, and Warmth mixes in a filtered, clipped copy.
 *
 * It sleeps once it has been silent for the length of its line. A sound that
 * wakes it finds the oscillator at its start.
 */
#include "instrument_fx_dsp.h"

#define CHO_SECONDS 0.05f
#define CHO_VOICES 3
/* The warm copy's clipper is off centre: what it gives for silence. */
#define CHO_WARM_REST 0.039108567f

enum { CHO_CHORUS = 0, CHO_ENSEMBLE, CHO_VIBRATO };

typedef struct chorus {
  fx_glide v;
  float fs;
  int32_t size; /* of the line */
  int32_t head; /* the newest frame written */
  int32_t mode, cut_on, warm_on;
  float phase, inc;
  /* how deep the times move, gliding frame by frame */
  float depth, depth_goal, depth_step;
  int32_t depth_left;
  float offset[CHO_VOICES][2]; /* of the oscillator, in turns */
  float shape, bend, blend;    /* the oscillator's shape */
  float feedback, width, warmth, dry, wet;
  float cut, cut_z[2];
  float back[2]; /* what the first voice last read */
  /* the warm copy */
  float w_g, w_h, w_gk, w_b, w_r;
  float w_low[2], w_band[2], w_in[2], w_out[2];
  float clip_rest; /* the feedback clipper's */
  int32_t awake, quiet;
  float* line; /* frames of left and right */
} chorus;

static int32_t cho_frames(int32_t rate) { return (int32_t)((float)rate * CHO_SECONDS); }

static size_t cho_size(int32_t rate) {
  return sizeof(chorus) + 2 * (size_t)cho_frames(rate) * sizeof(float);
}

static float cho_default(int32_t p) {
  switch (p) {
    case LE_IFX_CHO_ON:
    case LE_IFX_CHO_WIDTH:
    case LE_IFX_CHO_OUTPUT:
      return 1.0f;
    case LE_IFX_CHO_RATE:
      return 0.9f;
    case LE_IFX_CHO_AMOUNT:
    case LE_IFX_CHO_DRY_WET:
      return 0.5f;
    case LE_IFX_CHO_LOW_CUT_FREQ:
      return 50.0f;
    default:
      return 0.0f;
  }
}

static float cho_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_CHO_MODE:
      return fx_choice(v, 2.0f);
    case LE_IFX_CHO_RATE:
      return fx_clamp(v, 0.1f, 15.0f);
    case LE_IFX_CHO_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.99f);
    case LE_IFX_CHO_OFFSET:
      return fx_clamp(v, 0.0f, 180.0f);
    case LE_IFX_CHO_LOW_CUT_FREQ:
      return fx_clamp(v, 20.0f, 2000.0f);
    case LE_IFX_CHO_WIDTH:
    case LE_IFX_CHO_OUTPUT:
      return fx_clamp(v, 0.0f, 2.0f);
    case LE_IFX_CHO_SHAPE:
    case LE_IFX_CHO_AMOUNT:
    case LE_IFX_CHO_WARMTH:
    case LE_IFX_CHO_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static int cho_jumps(int32_t p) {
  return p == LE_IFX_CHO_ON || p == LE_IFX_CHO_MODE || p == LE_IFX_CHO_INVERT ||
         p == LE_IFX_CHO_LOW_CUT;
}

/* tanh, near enough. */
static inline float soft(float y) {
  const float e = fx_exp2(-2.88539f * fabsf(y));
  const float t = (1.0f - e) / (1.0f + e);
  return y < 0.0f ? -t : t;
}

/* The feedback's clipper: a little off centre, and never louder than what
 * comes in. */
static inline float feedback_clip(float x, float rest) {
  const float a = fabsf(x);
  return fx_clamp((soft(soft(0.5287f * x + 0.0025f)) - rest) * 1.8914318f, -a, a);
}

static void cho_coefficients(chorus* c) {
  const float* v = c->v.now;
  const int32_t mode = (int32_t)v[LE_IFX_CHO_MODE];
  if (mode != c->mode) c->phase = 0.0f;
  c->mode = mode;
  c->cut_on = v[LE_IFX_CHO_LOW_CUT] != 0.0f;
  c->inc = v[LE_IFX_CHO_RATE] / c->fs;
  c->depth_goal = v[LE_IFX_CHO_AMOUNT] * v[LE_IFX_CHO_AMOUNT];
  memset(c->offset, 0, sizeof(c->offset));
  c->shape = 0.0f;
  if (mode == CHO_CHORUS) {
    c->offset[0][1] = c->offset[1][0] = 0.25f;
  } else if (mode == CHO_ENSEMBLE) {
    c->offset[1][0] = c->offset[1][1] = 0.3333f;
    c->offset[2][0] = c->offset[2][1] = 0.6666f;
  } else {
    c->offset[0][1] = 0.5f * (v[LE_IFX_CHO_OFFSET] / 180.0f);
    c->shape = v[LE_IFX_CHO_SHAPE];
  }
  c->bend = fx_clamp(0.5f * c->shape, 0.0f, 0.25f);
  c->blend = fx_clamp(2.0f * (c->shape - 0.5f), 0.0f, 1.0f);
  const float fb = mode == CHO_VIBRATO ? 0.0f : v[LE_IFX_CHO_FEEDBACK];
  c->feedback = v[LE_IFX_CHO_INVERT] != 0.0f ? -fb : fb;
  c->width = v[LE_IFX_CHO_WIDTH];
  c->warmth = v[LE_IFX_CHO_WARMTH];
  c->warm_on = c->warmth > 0.0f;
  const float cut = 2.0f * fx_tan_half(6.2831855f * v[LE_IFX_CHO_LOW_CUT_FREQ] / c->fs);
  c->cut = cut / (cut + 2.0f);
  if (mode == CHO_VIBRATO) {
    c->dry = 0.0f;
    c->wet = v[LE_IFX_CHO_OUTPUT];
  } else {
    const float e = fx_clamp(
        0.5f + 0.5f * fx_sin((2.0f * v[LE_IFX_CHO_DRY_WET] - 1.0f) * 1.5707964f), 0.0f, 1.0f);
    c->dry = fx_clamp(fx_sin((1.0f - e) * 1.5707964f), 0.0f, 1.0f);
    c->wet = fx_clamp(fx_sin(e * 1.5707964f), 0.0f, 1.0f) * v[LE_IFX_CHO_OUTPUT];
  }
}

static int cho_reset(void* d) {
  chorus* c = (chorus*)d;
  memset(c->line, 0, 2 * (size_t)c->size * sizeof(float));
  memset(c->cut_z, 0, sizeof(c->cut_z));
  memset(c->back, 0, sizeof(c->back));
  memset(c->w_low, 0, sizeof(c->w_low));
  memset(c->w_band, 0, sizeof(c->w_band));
  memset(c->w_out, 0, sizeof(c->w_out));
  c->w_in[0] = c->w_in[1] = CHO_WARM_REST;
  c->phase = 0.0f;
  c->awake = 0;
  return 1;
}

static void cho_init(void* d, int32_t sample_rate, const float* v) {
  chorus* c = (chorus*)d;
  c->fs = (float)sample_rate;
  c->size = cho_frames(sample_rate);
  c->line = (float*)(c + 1);
  c->clip_rest = soft(soft(0.0025f));
  const float g = fx_tan_half(42455.484f / c->fs);
  c->w_g = g;
  c->w_gk = g + 1.4142135f;
  c->w_h = g / (1.0f + g * c->w_gk);
  const float dc = 2.0f * fx_tan_half(31.415928f / c->fs);
  c->w_b = 2.0f / (dc + 2.0f);
  c->w_r = (dc - 2.0f) / (dc + 2.0f);
  fx_glide_init(&c->v, sample_rate, v, LE_IFX_CHO_PARAMS);
  cho_coefficients(c);
  c->depth = c->depth_goal;
  cho_reset(c);
}

static void cho_set_values(void* d, const float* v) {
  chorus* c = (chorus*)d;
  fx_glide_to(&c->v, v, cho_jumps);
  cho_coefficients(c);
}

/* The oscillator at `at` turns, -1..1. */
static inline float cho_wave(const chorus* c, float at) {
  const float q = at - floorf(at);
  const float tri = 1.0f - fabsf(2.0f - fabsf(4.0f * q - 3.0f));
  if (c->shape >= 1.0f) return tri;
  const float sine = fx_sin(tri * 1.5707964f);
  if (c->shape <= 0.0f) return sine;
  const float s2 = sine * sine;
  const float bent = (1.0f - c->bend) * sine + c->bend * (sine < 0.0f ? -s2 * s2 : s2 * s2);
  return c->blend * tri + (1.0f - c->blend) * bent;
}

/* The line `seconds` ago on side `s`, between frames by a cubic. */
static inline float cho_read(const chorus* c, float seconds, int s) {
  const float x = fx_clamp(seconds * c->fs, 1.0f, (float)(c->size - 2));
  const int32_t i = (int32_t)x;
  const float f = x - (float)i;
  float y[4];
  int32_t at = c->head - i + 1;
  if (at < 0) at += c->size;
  if (at >= c->size) at -= c->size;
  for (int k = 0; k < 4; ++k) {
    y[k] = c->line[2 * at + s];
    at = at == 0 ? c->size - 1 : at - 1;
  }
  const float c1 = 0.5f * (y[2] - y[0]);
  const float c3 = 1.5f * (y[1] - y[2]) + 0.5f * (y[3] - y[0]);
  const float c2 = c1 + y[0] - y[1] - c3;
  return ((c3 * f + c2) * f + c1) * f + y[1];
}

static inline float cho_seconds(const chorus* c, int voice, float lfo) {
  switch (c->mode) {
    case CHO_ENSEMBLE:
      return 0.0136f + 0.00333f * c->depth * lfo;
    case CHO_VIBRATO:
      return c->depth * 0.04361f * ((lfo + 1.0f) * 0.5f);
    default: {
      const float u = (lfo + 1.0f) * 0.5f;
      return c->depth * (voice == 0 ? 0.01f * u : 0.005f * u + 0.005f);
    }
  }
}

static inline float cho_warm(chorus* c, int s, float x) {
  const float e = x - c->w_low[s];
  const float band = c->w_h * (e - c->w_gk * c->w_band[s]);
  const float low = c->w_h * (c->w_band[s] + c->w_g * e);
  const float filtered = c->w_low[s] + low;
  c->w_band[s] += 2.0f * band;
  c->w_low[s] += 2.0f * low;
  const float in = 0.25f * fx_sin(1.5707964f * fx_clamp(4.0f * filtered + 0.1f, -1.0f, 1.0f));
  const float out = c->w_b * (in - c->w_in[s]) - c->w_r * c->w_out[s];
  c->w_in[s] = in;
  c->w_out[s] = out;
  return c->warmth * out + (1.0f - c->warmth) * x;
}

static inline void cho_frame(chorus* c, float* left, float* right) {
  const float in[2] = {*left, *right};
  float h[2] = {in[0], in[1]};
  if (c->cut_on) {
    for (int s = 0; s < 2; ++s) {
      const float d = c->cut * (h[s] - c->cut_z[s]);
      const float low = c->cut_z[s] + d;
      c->cut_z[s] = low + d;
      h[s] -= low;
    }
  }
  if (c->mode == CHO_ENSEMBLE) h[0] = h[1] = (h[0] + h[1]) * 0.5f;
  c->head = c->head + 1 == c->size ? 0 : c->head + 1;
  for (int s = 0; s < 2; ++s) {
    const float back =
        c->feedback == 0.0f ? 0.0f : c->feedback * feedback_clip(c->back[s], c->clip_rest);
    c->line[2 * c->head + s] = h[s] + back;
  }
  float y[2];
  if (c->mode == CHO_ENSEMBLE) {
    float tap[3];
    for (int k = 0; k < 3; ++k) {
      tap[k] = cho_read(c, cho_seconds(c, k, cho_wave(c, c->phase + c->offset[k][0])), 0);
    }
    c->back[0] = c->back[1] = tap[0];
    y[0] = 0.5f * tap[0] + 0.5f * tap[2];
    y[1] = 0.5f * tap[1] + 0.5f * tap[2];
  } else {
    for (int s = 0; s < 2; ++s) {
      const float first = cho_read(c, cho_seconds(c, 0, cho_wave(c, c->phase + c->offset[0][s])), s);
      c->back[s] = first;
      y[s] = c->mode == CHO_VIBRATO
                 ? first
                 : 0.5f * first +
                       0.5f * cho_read(
                                  c, cho_seconds(c, 1, cho_wave(c, c->phase + c->offset[1][s])), s);
    }
  }
  c->phase += c->inc;
  if (c->phase >= 1.0f) c->phase -= 1.0f;
  if (c->mode != CHO_VIBRATO) {
    const float mid = (y[0] + y[1]) * 0.5f;
    const float side = (y[0] - y[1]) * 0.5f * c->width;
    y[0] = mid + side;
    y[1] = mid - side;
  }
  if (c->warm_on) {
    y[0] = cho_warm(c, 0, y[0]);
    y[1] = cho_warm(c, 1, y[1]);
  }
  *left = c->dry * in[0] + c->wet * y[0];
  *right = c->dry * in[1] + c->wet * y[1];
}

static inline int cho_silent(float l, float r) { return fabsf(l) <= 1e-6f && fabsf(r) <= 1e-6f; }

static void cho_process(void* d, float* left, float* right, int32_t frames) {
  chorus* c = (chorus*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&c->v, frames - at, &moved);
    if (moved) {
      cho_coefficients(c);
      c->depth_step = (c->depth_goal - c->depth) / (float)FX_GLIDE_FRAMES;
      c->depth_left = FX_GLIDE_FRAMES;
    }
    for (int32_t i = at; i < at + n; ++i) {
      if (c->depth_left > 0) {
        --c->depth_left;
        c->depth = c->depth_left == 0 ? c->depth_goal : c->depth + c->depth_step;
      }
      const int still = left[i] == 0.0f && right[i] == 0.0f;
      if (!c->awake) {
        if (still) continue;
        cho_reset(c);
        c->awake = 1;
        c->quiet = 0;
      }
      cho_frame(c, &left[i], &right[i]);
      c->quiet = still && cho_silent(left[i], right[i]) ? c->quiet + 1 : 0;
      if (c->quiet >= c->size) c->awake = 0;
    }
    at += n;
  }
}

const le_inst_fx le_ifx_chorus = {
    .id = LE_INST_FX_CHORUS,
    .params = LE_IFX_CHO_PARAMS,
    .size = cho_size,
    .def = cho_default,
    .clamp = cho_clamp,
    .init = cho_init,
    .set_values = cho_set_values,
    .reset = cho_reset,
    .process = cho_process,
};
