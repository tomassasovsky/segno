/*
 * instrument_fx_compressor.c — Compressor after an instrument (SEG-109,
 * LE_INST_FX_COMPRESSOR in instrument_fx.h): one gain for both channels from
 * the level of the two together, by its peak or its power, turned down over
 * the threshold or, expanding, up. Its detector may hear the sound through a
 * filter, and ahead of what plays.
 */
#include "instrument_fx_dsp.h"

enum { CMP_PEAK = 0, CMP_RMS, CMP_EXPAND };
enum { CMP_EQ_LOW_SHELF = 0, CMP_EQ_BELL, CMP_EQ_HIGH_SHELF, CMP_EQ_LOW, CMP_EQ_BAND };

#define CMP_TINY 1.0e-28f

/* The detector's filter, trapezoidal: how its integrators move, and what it
 * mixes of the input and of each. */
typedef struct cmp_filter {
  float g, h, r;
  float in, dry, band, low;
} cmp_filter;

typedef struct cmp_state {
  float up, s1, s2;
} cmp_state;

typedef struct compressor {
  fx_glide v;
  float per_ms;        /* frames */
  double attack, release, rms; /* what a frame keeps of the envelope */
  double fast, slow, cross, release_short, release_long; /* Auto's */
  float threshold, slope, knee; /* the curve's, in log2 */
  float dry, wet;
  cmp_filter filter;
  cmp_state state[2];
  double envelope, power;
  double level_fast, level_slow, blend;
  int32_t late;   /* frames the sound waits for its detector */
  int32_t length; /* of its line, which holds left and right in turn */
  int32_t at;
  float line[];
} compressor;

static int32_t cmp_length(int32_t sample_rate) { return sample_rate / 100 + 1; }

static size_t cmp_size(int32_t sample_rate) {
  return sizeof(compressor) + sizeof(float) * 2 * (size_t)cmp_length(sample_rate);
}

static float cmp_default(int32_t p) {
  switch (p) {
    case LE_IFX_CMP_ON:
    case LE_IFX_CMP_THRESHOLD:
    case LE_IFX_CMP_ATTACK:
    case LE_IFX_CMP_DRY_WET:
    case LE_IFX_CMP_LOG:
      return 1.0f;
    case LE_IFX_CMP_RATIO:
      return 4.0f;
    case LE_IFX_CMP_EXPANSION:
      return 1.15f;
    case LE_IFX_CMP_RELEASE:
      return 30.0f;
    case LE_IFX_CMP_KNEE:
      return 6.0f;
    case LE_IFX_CMP_EQ_MODE:
      return 5.0f;
    case LE_IFX_CMP_EQ_FREQ:
      return 80.0f;
    case LE_IFX_CMP_EQ_Q:
      return 0.70710677f;
    case LE_IFX_CMP_AUTO_FAST:
      return 8.0f;
    case LE_IFX_CMP_AUTO_SLOW:
      return 250.0f;
    case LE_IFX_CMP_AUTO_SHORT:
      return 15.0f;
    case LE_IFX_CMP_AUTO_LONG:
      return 1500.0f;
    case LE_IFX_CMP_AUTO_SMOOTH:
      return 10.0f;
    default:
      return 0.0f;
  }
}

static float cmp_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_CMP_THRESHOLD:
      return fx_clamp(v, 0.000316227766f, 1.99526231f);
    case LE_IFX_CMP_RATIO:
      return fx_clamp(v, 1.0f, 1.0e6f);
    case LE_IFX_CMP_EXPANSION:
      return fx_clamp(v, 1.0f, 2.0f);
    case LE_IFX_CMP_ATTACK:
      return fx_clamp(v, 0.01f, 1000.0f);
    case LE_IFX_CMP_RELEASE:
      return fx_clamp(v, 1.0f, 3000.0f);
    case LE_IFX_CMP_GAIN:
      return fx_clamp(v, -36.0f, 36.0f);
    case LE_IFX_CMP_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_CMP_MODEL:
    case LE_IFX_CMP_FEEDBACK:
    case LE_IFX_CMP_LOOKAHEAD:
      return fx_choice(v, 2.0f);
    case LE_IFX_CMP_KNEE:
      return fx_clamp(v, 0.0f, 18.0f);
    case LE_IFX_CMP_EQ_MODE:
      return fx_choice(v, 5.0f);
    case LE_IFX_CMP_EQ_FREQ:
      return fx_clamp(v, 30.0f, 15000.0f);
    case LE_IFX_CMP_EQ_Q:
      return fx_clamp(v, 0.1f, 12.0f);
    case LE_IFX_CMP_EQ_GAIN:
      return fx_clamp(v, -15.0f, 15.0f);
    case LE_IFX_CMP_AUTO_FAST:
    case LE_IFX_CMP_AUTO_SLOW:
    case LE_IFX_CMP_AUTO_SHORT:
    case LE_IFX_CMP_AUTO_LONG:
    case LE_IFX_CMP_AUTO_SMOOTH:
      return fx_clamp(v, 0.01f, 3000.0f);
    default:
      return fx_switch(v);
  }
}

static int cmp_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_CMP_THRESHOLD:
    case LE_IFX_CMP_EXPANSION:
    case LE_IFX_CMP_GAIN:
    case LE_IFX_CMP_DRY_WET:
    case LE_IFX_CMP_KNEE:
    case LE_IFX_CMP_EQ_FREQ:
    case LE_IFX_CMP_EQ_Q:
    case LE_IFX_CMP_EQ_GAIN:
      return 0;
    default:
      return 1; /* the times too: the envelope is what they smooth */
  }
}

static int cmp_is(const compressor* c, int32_t p) { return c->v.now[p] >= 0.5f; }

/* What a frame keeps of an envelope that takes `ms`. */
static double cmp_keep(const compressor* c, float ms) {
  return le_exp(-1.0 / ((double)ms * (double)c->per_ms));
}

static cmp_filter cmp_section(const compressor* c) {
  const float* v = c->v.now;
  const float a = le_exp10f(v[LE_IFX_CMP_EQ_GAIN] * 0.025f);
  float w = 3.1415927f * v[LE_IFX_CMP_EQ_FREQ] / (c->per_ms * 1000.0f);
  if (w > 1.5676547f) w = 1.5676547f;
  float g = le_tanf(w);
  float r = 1.0f / v[LE_IFX_CMP_EQ_Q];
  cmp_filter f = {.in = 1.0f};
  switch ((int)v[LE_IFX_CMP_EQ_MODE]) {
    case CMP_EQ_LOW_SHELF:
      r = 1.0f / 0.98f;
      g /= sqrtf(a);
      f.in = a - 1.0f;
      f.dry = 1.0f;
      f.band = r;
      f.low = a + 1.0f;
      break;
    case CMP_EQ_BELL:
      r = 0.5f / a;
      f.in = r * (a * a - 1.0f);
      f.dry = f.band = 1.0f;
      break;
    case CMP_EQ_HIGH_SHELF:
      r = 1.0f / 0.98f;
      g *= sqrtf(a);
      f.in = a - 1.0f;
      f.dry = a * a;
      f.band = -r * a;
      f.low = -(a + 1.0f);
      break;
    case CMP_EQ_LOW:
      f.low = 1.0f;
      break;
    case CMP_EQ_BAND:
      f.band = 1.0f;
      break;
    default:
      f.dry = 1.0f;
      f.band = -r;
      f.low = -1.0f;
      break;
  }
  f.g = g;
  f.r = r;
  f.h = g / (1.0f + g * (g + r));
  return f;
}

static void cmp_coefficients(compressor* c) {
  const float* v = c->v.now;
  const int model = (int)v[LE_IFX_CMP_MODEL];
  /* the power's envelope, where it is the envelope, has times of its own */
  const int by_power = model == CMP_RMS && !cmp_is(c, LE_IFX_CMP_LOG);
  c->attack = cmp_keep(c, v[LE_IFX_CMP_ATTACK] * (by_power ? 3.0f : 1.0f));
  c->release = cmp_keep(c, v[LE_IFX_CMP_RELEASE] * (by_power ? 0.5555556f : 1.0f));
  c->rms = cmp_keep(c, 24.0f);
  c->fast = cmp_keep(c, v[LE_IFX_CMP_AUTO_FAST]);
  c->slow = cmp_keep(c, v[LE_IFX_CMP_AUTO_SLOW]);
  c->release_short = cmp_keep(c, v[LE_IFX_CMP_AUTO_SHORT]);
  c->release_long = cmp_keep(c, v[LE_IFX_CMP_AUTO_LONG]);
  c->cross = cmp_keep(c, v[LE_IFX_CMP_AUTO_SMOOTH]);

  c->threshold = le_log2f(v[LE_IFX_CMP_THRESHOLD]);
  c->knee = v[LE_IFX_CMP_KNEE] * 0.16609640f;
  const float ratio = v[LE_IFX_CMP_RATIO];
  c->slope = model == CMP_EXPAND ? 1.0f - 1.0f / v[LE_IFX_CMP_EXPANSION]
             : ratio > 100.0f    ? -1.0f
                                 : 1.0f / ratio - 1.0f;
  const float makeup =
      cmp_is(c, LE_IFX_CMP_MAKEUP) ? le_exp2f(0.7f * c->slope * c->threshold) : 1.0f;
  c->wet = v[LE_IFX_CMP_DRY_WET] * makeup * le_exp10f(v[LE_IFX_CMP_GAIN] * 0.05f);
  c->dry = 1.0f - v[LE_IFX_CMP_DRY_WET];
  c->filter = cmp_section(c);

  static const float kAhead[3] = {0.0f, 1.0f, 10.0f};
  c->late = v[LE_IFX_CMP_FEEDBACK] == 2.0f
                ? 0
                : (int32_t)(c->per_ms * kAhead[(int)v[LE_IFX_CMP_LOOKAHEAD]]);
}

static void cmp_init(void* d, int32_t sample_rate, const float* v) {
  compressor* c = (compressor*)d;
  c->per_ms = (float)sample_rate * 0.001f;
  c->length = cmp_length(sample_rate);
  fx_glide_init(&c->v, sample_rate, v, LE_IFX_CMP_PARAMS);
  cmp_coefficients(c);
}

static void cmp_forget(compressor* c) {
  c->envelope = c->power = c->level_fast = c->level_slow = c->blend = 0.0;
}

/* The envelope is of another thing under another model: it starts over. */
static void cmp_set_values(void* d, const float* v) {
  compressor* c = (compressor*)d;
  if (c->v.now[LE_IFX_CMP_MODEL] != v[LE_IFX_CMP_MODEL] ||
      c->v.now[LE_IFX_CMP_LOG] != v[LE_IFX_CMP_LOG]) {
    cmp_forget(c);
  }
  fx_glide_to(&c->v, v, cmp_jumps);
  cmp_coefficients(c);
}

static int cmp_reset(void* d) {
  compressor* c = (compressor*)d;
  cmp_forget(c);
  memset(c->state, 0, sizeof(c->state));
  memset(c->line, 0, sizeof(float) * 2 * (size_t)c->length);
  return 1;
}

static float cmp_filter_run(const cmp_filter* f, cmp_state* z, float x) {
  const float u = f->in * x;
  const float e = u + z->up - 2.0f * z->s2;
  const float s1 = z->s1 - 2.0f * f->h * (f->g + f->r) * z->s1 + f->h * e;
  const float s2 = z->s2 + 2.0f * f->h * z->s1 + f->g * f->h * e;
  z->up = u;
  z->s1 = s1;
  z->s2 = s2;
  return f->dry * x + f->band * s1 + f->low * s2;
}

/* Auto's release: longer the longer the sound has lasted, short again after
 * a transient. */
static double cmp_auto_release(compressor* c, double level) {
  c->level_fast = level + c->fast * (c->level_fast - level);
  c->level_slow = level + c->slow * (c->level_slow - level);
  const double r =
      ((c->level_fast - 0.1 * c->level_slow + 1.0) / (c->level_slow + 1.0) - 0.5) * 0.5;
  c->blend = c->blend <= r ? r : r + c->cross * (c->blend - r);
  return c->release_long * (1.0 - c->blend) + c->release_short * c->blend;
}

static double cmp_follow(compressor* c, double x, double release) {
  c->envelope = x + (c->envelope <= x ? c->attack : release) * (c->envelope - x);
  return c->envelope;
}

/* The gain in log2 for a level in log2. */
static float cmp_curve(const compressor* c, float level) {
  const float over = level - c->threshold;
  if (over > c->knee) return c->slope * over;
  if (over <= -c->knee) return 0.0f;
  return c->slope * (over + c->knee) * (over + c->knee) / (4.0f * c->knee);
}

static float cmp_gain(compressor* c, float left, float right) {
  const int model = (int)c->v.now[LE_IFX_CMP_MODEL];
  const int log_envelope = cmp_is(c, LE_IFX_CMP_LOG);
  const double level = 0.5 * (fabs((double)left) + fabs((double)right));
  const double release =
      cmp_is(c, LE_IFX_CMP_AUTO) ? cmp_auto_release(c, level) : c->release;
  double x = level;
  if (model == CMP_RMS) {
    x = 0.5 * ((double)left * left + (double)right * right);
    if (log_envelope) x = c->power = x + c->rms * (c->power - x);
  }
  if (!log_envelope) x = cmp_follow(c, x, release);
  const float heard = le_log2f((float)x + CMP_TINY) * (model == CMP_RMS ? 0.5f : 1.0f);
  float gain = cmp_curve(c, heard);
  if (log_envelope) {
    const float sign = model == CMP_EXPAND ? 1.0f : -1.0f;
    gain = sign * (float)cmp_follow(c, (double)(sign * gain), release);
  }
  return fminf(le_exp2f(gain > -31.0f ? gain : -31.0f), 10.0f);
}

static void cmp_run(compressor* c, float* left, float* right, int32_t n) {
  const int filtered = cmp_is(c, LE_IFX_CMP_EQ_ON), listen = cmp_is(c, LE_IFX_CMP_LISTEN);
  for (int32_t i = 0; i < n; ++i) {
    float hl = left[i], hr = right[i];
    c->line[2 * c->at] = hl;
    c->line[2 * c->at + 1] = hr;
    int32_t from = c->at - c->late;
    if (from < 0) from += c->length;
    if (++c->at == c->length) c->at = 0;
    if (filtered) {
      hl = cmp_filter_run(&c->filter, &c->state[0], hl);
      hr = cmp_filter_run(&c->filter, &c->state[1], hr);
    }
    const float gain = c->dry + c->wet * cmp_gain(c, hl, hr);
    left[i] = listen ? hl : c->line[2 * from] * gain;
    right[i] = listen ? hr : c->line[2 * from + 1] * gain;
  }
}

static void cmp_process(void* d, float* left, float* right, int32_t frames) {
  compressor* c = (compressor*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&c->v, frames - at, &moved);
    if (moved) cmp_coefficients(c);
    cmp_run(c, left + at, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_compressor = {
    .id = LE_INST_FX_COMPRESSOR,
    .params = LE_IFX_CMP_PARAMS,
    .size = cmp_size,
    .def = cmp_default,
    .clamp = cmp_clamp,
    .init = cmp_init,
    .set_values = cmp_set_values,
    .reset = cmp_reset,
    .process = cmp_process,
};
