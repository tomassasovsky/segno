/*
 * instrument_fx_roar.c — Roar after an instrument (SEG-109, LE_INST_FX_ROAR
 * in instrument_fx.h): up to three stages, each a curve and a filter, one
 * after another, side by side or each with its own part of the sound, with a
 * feedback line around them and a compressor after them. Two waves, the level
 * of the sound and a noise move 36 of its settings, every frame.
 */
#include "instrument_fx_roar.h"

#define STAGES 3
#define CHAIN 32 /* the all-passes of a Dispersion */
#define STILL_START (1 << 30)

enum { SINGLE, SERIAL, PARALLEL, MULTI_BAND, MID_SIDE, FEEDBACK };
enum { LOW_PASS, BAND_PASS, HIGH_PASS, NOTCH, PEAK, MORPH, COMB, RESAMPLING, DISPERSION };
enum { WAVE_1, WAVE_2, LEVEL, NOISE, SOURCES };

/* What can be moved, in the matrix's order; a stage's seven come three times
 * over. */
enum {
  TO_INPUT,
  TO_TONE,
  TO_TONE_HZ,
  TO_BLEND,
  TO_AMOUNT,
  TO_BIAS,
  TO_TRIM,
  TO_FREQUENCY,
  TO_RESONANCE,
  TO_MORPH,
  TO_PEAK,
  TO_FEEDBACK = TO_AMOUNT + 7 * STAGES,
  TO_TIME,
  TO_FEEDBACK_HZ,
  TO_FEEDBACK_WIDTH,
  TO_OUTPUT,
  TO_DRY_WET,
  TO_RATE_1,
  TO_MORPH_1,
  TO_RATE_2,
  TO_MORPH_2,
  TO_RATE_NOISE,
  TARGETS
};
_Static_assert(LE_IFX_ROA_PARAMS == LE_IFX_ROA_MATRIX + TARGETS * SOURCES, "the matrix");

/* What is worked out from the moved settings, a bit each. */
enum {
  FROM_TONE = 1,
  FROM_BAND = 2,
  FROM_TIME = 4,
  FROM_RATES = 8,
  FROM_SHAPER = 16,             /* of the first stage; the next bits are the others' */
  FROM_FILTER = 16 << STAGES,
  FROM_ALL = (16 << (2 * STAGES)) - 1
};

/* How a target is moved: by a power of two, a sum, a product, or as the time
 * of the feedback or the rate of a wave are. */
enum { BY_POWER, BY_SUM, BY_PRODUCT, BY_TIME, BY_RATE };

typedef struct roar_target {
  int32_t param; /* where the matrix finds it still */
  int32_t how;
  float by, lo, hi;
  int32_t from;
} roar_target;

#define STAGE_TARGETS(n)                                                                         \
  {LE_IFX_ROA_AMOUNT_##n, BY_PRODUCT, 0, 0, 1, FROM_SHAPER << (n - 1)},                          \
      {LE_IFX_ROA_BIAS_##n, BY_SUM, 2, -1, 1, FROM_SHAPER << (n - 1)},                           \
      {LE_IFX_ROA_TRIM_##n, BY_POWER, 8, 0.0630957f, 15.848932f, FROM_SHAPER << (n - 1)},        \
      {LE_IFX_ROA_FREQUENCY_##n, BY_POWER, 8, 20, 20000, FROM_FILTER << (n - 1)},                \
      {LE_IFX_ROA_RESONANCE_##n, BY_SUM, 1, 0, 1, FROM_FILTER << (n - 1)},                       \
      {LE_IFX_ROA_MORPH_##n, BY_SUM, 1, 0, 1, FROM_FILTER << (n - 1)}, {                         \
    LE_IFX_ROA_PEAK_##n, BY_POWER, 4, 0.25118858f, 3.9810717f, FROM_FILTER << (n - 1)            \
  }

static const roar_target kTargets[TARGETS] = {
    {LE_IFX_ROA_INPUT, BY_POWER, 8, 0.0630957f, 15.848932f, 0},
    {LE_IFX_ROA_TONE, BY_SUM, 2, -1, 1, FROM_TONE},
    {LE_IFX_ROA_TONE_HZ, BY_POWER, 4, 80, 2000, FROM_TONE},
    {LE_IFX_ROA_BLEND, BY_SUM, 1, 0, 1, 0},
    STAGE_TARGETS(1),
    STAGE_TARGETS(2),
    STAGE_TARGETS(3),
    {LE_IFX_ROA_FEEDBACK, BY_PRODUCT, 0, 0, 1, 0},
    {LE_IFX_ROA_FEEDBACK_TIME, BY_TIME, 0, 0.001f, 4, FROM_TIME},
    {LE_IFX_ROA_FEEDBACK_HZ, BY_POWER, 8, 10, 18000, FROM_BAND},
    {LE_IFX_ROA_FEEDBACK_WIDTH, BY_POWER, 3, 0.5f, 9, FROM_BAND},
    {LE_IFX_ROA_OUTPUT, BY_POWER, 10, 0.0039810687f, 3.9810717f, 0},
    {LE_IFX_ROA_DRY_WET, BY_PRODUCT, 0, 0, 1, 0},
    {LE_IFX_ROA_LFO1_HZ, BY_RATE, 0, 0, 0, FROM_RATES},
    {LE_IFX_ROA_LFO1_MORPH, BY_SUM, 2, -1, 1, 0},
    {LE_IFX_ROA_LFO2_HZ, BY_RATE, 0, 0, 0, FROM_RATES},
    {LE_IFX_ROA_LFO2_MORPH, BY_SUM, 2, -1, 1, 0},
    {LE_IFX_ROA_NOISE_HZ, BY_RATE, 0, 0, 0, FROM_RATES},
};

/* ---- its parts ---- */

/* The last frames of a sound. What was there before a reset is not read. */
typedef struct roar_line {
  float* mem;
  int32_t frames, at, written;
} roar_line;

/* A first-order split at a frequency: how much it passes of either side. */
typedef struct roar_split {
  float by, low, high;
} roar_split;

typedef struct roar_tilt {
  roar_split low, high;
} roar_tilt;

typedef struct roar_filter {
  int32_t kind;
  roar_svf svf;
  roar_pass mix;
  float ring, turn;
  double delay;
  float state[2][2];
  float chain[CHAIN][2][2];
  float phase, before, last[2], held[2];
  roar_line line;
} roar_filter;

typedef struct roar_wave {
  float turn, ease; /* a frame */
  float phase, out;
  float lean; /* added to each step at the tempo, to stay with the song */
} roar_wave;

/* What the sound and what is fed back go through after the stages, and
 * their compressor. */
typedef struct roar_tail {
  float tilt[2][2];
  float pass[2][2];
  float down[2]; /* decibels */
} roar_tail;

typedef struct roar {
  fx_glide v;
  float rate, tempo;
  /* the targets as they are set, and as they are now */
  float base[TARGETS], now[TARGETS];
  int32_t moving[TARGETS], movings; /* those the matrix moves */
  int32_t uses[SOURCES];
  /* as it is set */
  int32_t routing, times, color;
  float wet_late; /* frames */
  roar_split rumble;
  roar_tilt before, after;
  roar_svf band[2], heard[2], low, high, pass;
  float dc, gate_up, gate_down;
  float attack, release, hold;
  float squash_from, squash_by, squash_down, squash_up;
  double delay;
  /* where it is */
  roar_shaper shaper[STAGES];
  roar_filter filter[STAGES];
  roar_wave wave[2], noise;
  float noise_to, noise_from, noise_pace, noise_low;
  uint32_t seed;
  fx_song song;
  float tone[2][3], dc_in[2], dc_out[2];
  float band_state[2][2][2], heard_state[2][2][2];
  float cross[7][2][2], dry_cross[2][2][2];
  float held, held_for, level;
  float gate;
  int32_t still;
  roar_tail tail[2];
  float dry[16][2];
  int32_t dry_at;
  roar_line line;
  float mem[];
} roar;

/* ---- the parameters ---- */

static int32_t roa_comb_frames(int32_t rate) { return rate / 40 + 8; }
static int32_t roa_line_frames(int32_t rate) { return 4 * rate + 8; }

static size_t roa_size(int32_t rate) {
  const size_t frames = (size_t)roa_line_frames(rate) + STAGES * (size_t)roa_comb_frames(rate);
  return sizeof(roar) + 2 * frames * sizeof(float);
}

/* A stage's parameter as the first stage has it. */
static int32_t roa_first(int32_t p) {
  const int32_t each = LE_IFX_ROA_ON_2 - LE_IFX_ROA_ON_1;
  if (p < LE_IFX_ROA_ON_1 || p >= LE_IFX_ROA_ON_1 + STAGES * each) return p;
  return LE_IFX_ROA_ON_1 + (p - LE_IFX_ROA_ON_1) % each;
}

static float roa_default(int32_t p) {
  switch (roa_first(p)) {
    case LE_IFX_ROA_ON:
    case LE_IFX_ROA_INPUT:
    case LE_IFX_ROA_ON_1:
    case LE_IFX_ROA_SHAPER_ON_1:
    case LE_IFX_ROA_TRIM_1:
    case LE_IFX_ROA_FILTER_ON_1:
    case LE_IFX_ROA_PEAK_1:
    case LE_IFX_ROA_FEEDBACK_GATE:
    case LE_IFX_ROA_LFO1_TIME:
    case LE_IFX_ROA_LFO1_HZ:
    case LE_IFX_ROA_LFO1_WAVE:
    case LE_IFX_ROA_LFO2_TIME:
    case LE_IFX_ROA_LFO2_HZ:
    case LE_IFX_ROA_LFO2_WAVE:
    case LE_IFX_ROA_NOISE_TIME:
    case LE_IFX_ROA_NOISE_HZ:
    case LE_IFX_ROA_ENV_AMOUNT:
    case LE_IFX_ROA_ENV_HOLD:
    case LE_IFX_ROA_MODULATION:
    case LE_IFX_ROA_STEPPED:
    case LE_IFX_ROA_COMPRESSOR_PASS:
    case LE_IFX_ROA_OUTPUT:
    case LE_IFX_ROA_DRY_WET: return 1.0f;
    case LE_IFX_ROA_TONE_HZ: return 180.0f;
    case LE_IFX_ROA_ROUTING: return (float)MULTI_BAND;
    case LE_IFX_ROA_BLEND: return 0.5f;
    case LE_IFX_ROA_LOW_HZ: return 200.0f;
    case LE_IFX_ROA_HIGH_HZ: return 2000.0f;
    case LE_IFX_ROA_FREQUENCY_1: return 16000.0f;
    case LE_IFX_ROA_RESONANCE_1:
    case LE_IFX_ROA_ENV_RELEASE: return 0.1f;
    case LE_IFX_ROA_FEEDBACK_TIME: return 0.0181818f;
    case LE_IFX_ROA_FEEDBACK_SYNC: return -4.0f;
    case LE_IFX_ROA_FEEDBACK_NOTE: return 33.0f;
    case LE_IFX_ROA_FEEDBACK_HZ:
    case LE_IFX_ROA_ENV_HZ: return 1000.0f;
    case LE_IFX_ROA_FEEDBACK_WIDTH:
    case LE_IFX_ROA_LFO1_SIXTEENTHS:
    case LE_IFX_ROA_LFO2_SIXTEENTHS:
    case LE_IFX_ROA_ENV_WIDTH: return 8.0f;
    case LE_IFX_ROA_LFO1_SMOOTH:
    case LE_IFX_ROA_LFO2_SMOOTH:
    case LE_IFX_ROA_NOISE_SMOOTH: return 0.05f;
    case LE_IFX_ROA_NOISE_SYNC: return -2.0f;
    case LE_IFX_ROA_NOISE_SIXTEENTHS: return 4.0f;
    case LE_IFX_ROA_ENV_ATTACK: return 0.001f;
    case LE_IFX_ROA_COMPRESSION: return 0.25f;
    default: return 0.0f;
  }
}

static float roa_whole(float v, float lo, float hi) { return fx_choice(v - lo, hi - lo) + lo; }

static float roa_clamp(int32_t p, float v) {
  if (p >= LE_IFX_ROA_MATRIX) return fx_clamp(v, -1.0f, 1.0f);
  switch (roa_first(p)) {
    case LE_IFX_ROA_INPUT:
    case LE_IFX_ROA_TRIM_1: return fx_clamp(v, 0.0630957f, 15.8489f);
    case LE_IFX_ROA_TONE:
    case LE_IFX_ROA_BIAS_1:
    case LE_IFX_ROA_LFO1_MORPH:
    case LE_IFX_ROA_LFO2_MORPH: return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_ROA_TONE_HZ: return fx_clamp(v, 80.0f, 2000.0f);
    case LE_IFX_ROA_ROUTING: return fx_choice(v, 5.0f);
    case LE_IFX_ROA_LOW_HZ: return fx_clamp(v, 20.0f, 5000.0f);
    case LE_IFX_ROA_HIGH_HZ: return fx_clamp(v, 200.0f, 18000.0f);
    case LE_IFX_ROA_SHAPER_1: return fx_choice(v, 11.0f);
    case LE_IFX_ROA_FILTER_1: return fx_choice(v, 8.0f);
    case LE_IFX_ROA_BLEND:
    case LE_IFX_ROA_AMOUNT_1:
    case LE_IFX_ROA_RESONANCE_1:
    case LE_IFX_ROA_MORPH_1:
    case LE_IFX_ROA_FEEDBACK:
    case LE_IFX_ROA_LFO1_SMOOTH:
    case LE_IFX_ROA_LFO2_SMOOTH:
    case LE_IFX_ROA_NOISE_SMOOTH:
    case LE_IFX_ROA_ENV_THRESHOLD:
    case LE_IFX_ROA_COMPRESSION:
    case LE_IFX_ROA_DRY_WET: return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_ROA_FREQUENCY_1: return fx_clamp(v, 20.0f, 20000.0f);
    case LE_IFX_ROA_PEAK_1: return fx_clamp(v, 0.251189f, 3.98107f);
    case LE_IFX_ROA_FEEDBACK_MODE:
    case LE_IFX_ROA_LFO1_TIME:
    case LE_IFX_ROA_LFO1_WAVE:
    case LE_IFX_ROA_LFO2_TIME:
    case LE_IFX_ROA_LFO2_WAVE:
    case LE_IFX_ROA_NOISE_TIME: return fx_choice(v, 4.0f);
    case LE_IFX_ROA_FEEDBACK_TIME: return fx_clamp(v, 0.001f, 0.5f);
    case LE_IFX_ROA_FEEDBACK_SYNC: return roa_whole(v, -7.0f, 0.0f);
    case LE_IFX_ROA_FEEDBACK_NOTE: return roa_whole(v, 12.0f, 84.0f);
    case LE_IFX_ROA_FEEDBACK_HZ:
    case LE_IFX_ROA_ENV_HZ: return fx_clamp(v, 50.0f, 18000.0f);
    case LE_IFX_ROA_FEEDBACK_WIDTH:
    case LE_IFX_ROA_ENV_WIDTH: return fx_clamp(v, 0.5f, 9.0f);
    case LE_IFX_ROA_LFO1_HZ:
    case LE_IFX_ROA_LFO2_HZ:
    case LE_IFX_ROA_NOISE_HZ: return fx_clamp(v, 0.01f, 10.0f);
    case LE_IFX_ROA_LFO1_SYNC:
    case LE_IFX_ROA_LFO2_SYNC:
    case LE_IFX_ROA_NOISE_SYNC: return roa_whole(v, -6.0f, 3.0f);
    case LE_IFX_ROA_LFO1_SIXTEENTHS:
    case LE_IFX_ROA_LFO2_SIXTEENTHS:
    case LE_IFX_ROA_NOISE_SIXTEENTHS: return roa_whole(v, 1.0f, 64.0f);
    case LE_IFX_ROA_NOISE_TYPE: return fx_choice(v, 3.0f);
    case LE_IFX_ROA_ENV_AMOUNT: return fx_clamp(v, 1.0f, 63.0957f);
    case LE_IFX_ROA_ENV_ATTACK: return fx_clamp(v, 0.0f, 0.1f);
    case LE_IFX_ROA_ENV_RELEASE: return fx_clamp(v, 0.01f, 3.0f);
    case LE_IFX_ROA_MODULATION: return fx_clamp(v, 0.0f, 2.0f);
    case LE_IFX_ROA_OUTPUT: return fx_clamp(v, 0.00398107f, 3.98107f);
    default: return fx_switch(v);
  }
}

static int roa_jumps(int32_t p) {
  if (p >= LE_IFX_ROA_MATRIX) return 0;
  switch (roa_first(p)) {
    case LE_IFX_ROA_INPUT:
    case LE_IFX_ROA_TONE:
    case LE_IFX_ROA_TONE_HZ:
    case LE_IFX_ROA_BLEND:
    case LE_IFX_ROA_LOW_HZ:
    case LE_IFX_ROA_HIGH_HZ:
    case LE_IFX_ROA_AMOUNT_1:
    case LE_IFX_ROA_BIAS_1:
    case LE_IFX_ROA_TRIM_1:
    case LE_IFX_ROA_FREQUENCY_1:
    case LE_IFX_ROA_RESONANCE_1:
    case LE_IFX_ROA_MORPH_1:
    case LE_IFX_ROA_PEAK_1:
    case LE_IFX_ROA_FEEDBACK:
    case LE_IFX_ROA_FEEDBACK_TIME:
    case LE_IFX_ROA_FEEDBACK_HZ:
    case LE_IFX_ROA_FEEDBACK_WIDTH:
    case LE_IFX_ROA_MODULATION:
    case LE_IFX_ROA_COMPRESSION:
    case LE_IFX_ROA_OUTPUT:
    case LE_IFX_ROA_DRY_WET: return 0;
    default: return 1;
  }
}

static int roa_is(const roar* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* The parameter of stage `n` that is `p` of the first. */
static int32_t roa_of(int32_t n, int32_t p) {
  return p + n * (LE_IFX_ROA_ON_2 - LE_IFX_ROA_ON_1);
}

/* ---- the lines ---- */

static void line_write(roar_line* l, const float x[2]) {
  l->at = l->at + 1 < l->frames ? l->at + 1 : 0;
  l->mem[2 * l->at] = x[0];
  l->mem[2 * l->at + 1] = x[1];
  if (l->written < l->frames) ++l->written;
}

/* The sound `delay` frames before the last one written, at least 1, between
 * four frames. */
static void line_read(const roar_line* l, double delay, float out[2]) {
  const int32_t n = (int32_t)delay;
  const float f = (float)(delay - (double)n);
  float x[4][2];
  for (int32_t i = 0; i < 4; ++i) {
    const int32_t ago = n - 1 + i;
    int32_t at = l->at - ago;
    if (at < 0) at += l->frames;
    for (int k = 0; k < 2; ++k) x[i][k] = ago < l->written ? l->mem[2 * at + k] : 0.0f;
  }
  for (int k = 0; k < 2; ++k) {
    const float a = x[0][k], b = x[1][k], c = x[2][k], e = x[3][k];
    const float m = (c - a) * 0.5f, q = (e - a) * 0.5f + 1.5f * (b - c);
    out[k] = b + f * (m + f * ((m + a - b - q) + q * f));
  }
}

/* ---- the splits ---- */

/* `g` is twice the tangent of half the angle. */
static roar_split split_at(float g, float low, float high) {
  return (roar_split){g / (g + 2.0f), low, high};
}

static float split_run(const roar_split* f, float* s, float x) {
  const float by = f->by * (x - *s), low = *s + by;
  *s = low + by;
  return f->low * low + f->high * (x - low);
}

static float roa_g(const roar* d, float hz) {
  return 2.0f * fx_tan_half(6.2831855f * hz / d->rate);
}

static roar_tilt tilt_at(const roar* d, float amount, float hz) {
  const float low = fx_db(-12.0f * amount), high = fx_db(12.0f * amount);
  return (roar_tilt){split_at(roa_g(d, hz) / sqrtf(low), low, 1.0f),
                     split_at(roa_g(d, 2500.0f) * sqrtf(high), 1.0f, high)};
}

static float tilt_run(const roar_tilt* t, float* s, float x) {
  return split_run(&t->high, &s[1], split_run(&t->low, &s[0], x));
}

/* A band as a high pass and a low pass. */
static void band_at(const roar* d, float hz, float octaves, roar_svf f[2]) {
  const float half = fx_exp2(octaves * 0.5f);
  f[0] = roar_svf_at(fmaxf(hz / half, 10.0f), ROAR_ROOT2, d->rate);
  f[1] = roar_svf_at(fminf(hz * half, 18000.0f), ROAR_ROOT2, d->rate);
}

static float band_run(const roar_svf f[2], float s[2][2], float x) {
  return roar_svf_run(&f[1], s[1], roar_svf_run(&f[0], s[0], x).high).low;
}

/* ---- a stage's filter ---- */

static void filter_set(const roar* d, roar_filter* f, const float* now) {
  const float hz = now[TO_FREQUENCY - TO_AMOUNT], res = now[TO_RESONANCE - TO_AMOUNT];
  float r = 1.0f / (2.0f * res + 0.5f);
  switch (f->kind) {
    case LOW_PASS: f->mix = (roar_pass){1.0f, 0.0f, 0.0f}; break;
    case BAND_PASS: f->mix = (roar_pass){0.0f, 1.0f, 0.0f}; break;
    case HIGH_PASS: f->mix = (roar_pass){0.0f, 0.0f, 1.0f}; break;
    case NOTCH: f->mix = (roar_pass){1.0f, 0.0f, 1.0f}; break;
    case PEAK: {
      const float gain = now[TO_PEAK - TO_AMOUNT];
      r /= sqrtf(gain);
      f->mix = (roar_pass){1.0f, gain * r, 1.0f};
      break;
    }
    case MORPH: {
      const float m = 4.0f * now[TO_MORPH - TO_AMOUNT];
      const float low = fx_clamp(fabsf(m - 1.5f) - 0.5f, 0.0f, 1.0f);
      const float high = fx_clamp(1.5f - fabsf(m - 2.5f), 0.0f, 1.0f);
      const float both = low + high;
      f->mix = (roar_pass){low, sqrtf(fmaxf(1.0f - both * both, 0.0f)), high};
      break;
    }
    case COMB:
      f->delay = fmax((double)(d->rate * 0.5f) / (double)hz, 1.0);
      f->ring = 0.1f + 0.9f * res;
      return;
    case RESAMPLING: f->turn = fminf(hz, 0.99f * d->rate) / d->rate; return;
    default: break;
  }
  f->svf = roar_svf_at(hz, r, d->rate);
}

static void filter_clear(roar_filter* f) {
  memset(f->state, 0, sizeof(f->state));
  memset(f->chain, 0, sizeof(f->chain));
  f->phase = f->before = 0.0f;
  memset(f->last, 0, sizeof(f->last));
  memset(f->held, 0, sizeof(f->held));
  f->line.written = 0;
}

/* Holds the sound for a cycle at a time, from where between two frames the
 * cycle began. */
static void filter_resample(roar_filter* f, float x[2]) {
  const float p = f->phase;
  f->phase = p + f->turn;
  if (f->phase >= 1.0f) f->phase -= 1.0f;
  for (int k = 0; k < 2; ++k) {
    if (p < f->before) f->held[k] = (1.0f - p) * x[k] + p * f->last[k];
    f->last[k] = x[k];
    x[k] = f->held[k];
  }
  f->before = p;
}

static void filter_run(roar_filter* f, float x[2]) {
  if (f->kind == RESAMPLING) {
    filter_resample(f, x);
  } else if (f->kind == COMB) {
    float late[2];
    line_write(&f->line, x);
    line_read(&f->line, f->delay, late);
    for (int k = 0; k < 2; ++k) x[k] = (x[k] + f->ring * late[k]) / (1.0f + f->ring);
  } else if (f->kind == DISPERSION) {
    for (int k = 0; k < 2; ++k) {
      for (int n = 0; n < CHAIN; ++n) {
        x[k] -= 2.0f * f->svf.r * roar_svf_run(&f->svf, f->chain[n][k], x[k]).band;
      }
    }
  } else {
    for (int k = 0; k < 2; ++k) {
      const roar_pass p = roar_svf_run(&f->svf, f->state[k], x[k]);
      x[k] = f->mix.low * p.low + f->mix.band * p.band + f->mix.high * p.high;
    }
  }
}

/* ---- the settings ---- */

static float roa_note(float r) { return r == 2.0f ? 2.0f / 3.0f : r == 3.0f ? 1.5f : 1.0f; }

/* Hz of the source whose settings start at `p`: LFO1_TIME and those after it,
 * or another's. */
static float roa_hz(const roar* d, int32_t p) {
  const float* v = &d->v.now[p];
  if (v[0] == 0.0f) return v[1];
  if (v[0] == 4.0f) return d->tempo / (240.0f * v[3] * 0.0625f);
  return d->tempo / (240.0f * fx_exp2(v[2]) * roa_note(v[0]));
}

/* The beats of a cycle at the tempo; 0 for a free one. */
static double roa_beats(const roar* d, int32_t p) {
  const float* v = &d->v.now[p];
  if (v[0] == 0.0f) return 0.0;
  if (v[0] == 4.0f) return 0.25 * (double)v[3];
  return 4.0 * (double)fx_exp2(v[2]) * (double)roa_note(v[0]);
}

/* Seconds. */
static float roa_feedback_time(const roar* d) {
  const float* v = d->v.now;
  const float mode = v[LE_IFX_ROA_FEEDBACK_MODE];
  if (mode == 0.0f) return v[LE_IFX_ROA_FEEDBACK_TIME];
  if (mode == 4.0f) {
    return 1.0f / (440.0f * le_exp2f((v[LE_IFX_ROA_FEEDBACK_NOTE] - 69.0f) / 12.0f));
  }
  return le_exp2f(v[LE_IFX_ROA_FEEDBACK_SYNC]) * 240.0f / d->tempo * roa_note(mode);
}

static int32_t roa_latency(int32_t sample_rate, const float* v) {
  if (v[LE_IFX_ROA_HIGH_QUALITY] < 0.5f) return 0;
  const int32_t times = sample_rate < 50000 ? 4 : sample_rate < 100000 ? 2 : 1;
  return roar_shaper_latency(times) * (v[LE_IFX_ROA_ROUTING] == (float)SERIAL ? 2 : 1);
}

static void wave_set(const roar* d, roar_wave* w, float hz, float smooth, float most) {
  w->turn = fminf(hz, most * d->rate) / d->rate;
  w->ease = smooth > 0.0f ? -le_expm1f(-6.9077554f * hz / (d->rate * smooth)) : 1.0f;
}

/* Works out what comes from the targets that moved. */
static void roa_work_out(roar* d, int32_t from) {
  const float *v = d->v.now, *now = d->now;
  if (from & FROM_TONE) {
    const float tone = now[TO_TONE];
    d->rumble = split_at(roa_g(d, 200.0f * fmaxf(tone, 0.0f)), 0.0f, 1.0f);
    d->before = tilt_at(d, d->color ? -tone : tone, now[TO_TONE_HZ]);
    d->after = tilt_at(d, tone, now[TO_TONE_HZ]);
  }
  if (from & FROM_BAND) band_at(d, now[TO_FEEDBACK_HZ], now[TO_FEEDBACK_WIDTH], d->band);
  if (from & FROM_TIME) {
    const double late = d->wet_late > 0.0f ? (double)d->wet_late - 1.0 : 0.0;
    const double most = (double)(d->line.frames - 4);
    d->delay = fmin(fmax((double)d->rate * (double)now[TO_TIME] - 1.0 - late, 1.0), most);
  }
  if (from & FROM_RATES) {
    wave_set(d, &d->wave[0], now[TO_RATE_1], v[LE_IFX_ROA_LFO1_SMOOTH], 0.99f);
    wave_set(d, &d->wave[1], now[TO_RATE_2], v[LE_IFX_ROA_LFO2_SMOOTH], 0.99f);
    wave_set(d, &d->noise, now[TO_RATE_NOISE], v[LE_IFX_ROA_NOISE_SMOOTH], 1.0f);
  }
  for (int n = 0; n < STAGES; ++n) {
    const float* stage = &now[TO_AMOUNT + 7 * n];
    if (from & (FROM_SHAPER << n)) roar_shaper_set(&d->shaper[n], stage[0], stage[1], stage[2]);
    if (from & (FROM_FILTER << n)) filter_set(d, &d->filter[n], stage);
  }
}

/* Every setting anew, from the parameters as they are now. */
static void roa_settle(roar* d) {
  const float* v = d->v.now;
  memset(d->uses, 0, sizeof(d->uses));
  d->movings = 0;
  for (int32_t t = 0; t < TARGETS; ++t) {
    d->base[t] = v[kTargets[t].param];
    const float* amounts = &v[LE_IFX_ROA_MATRIX + SOURCES * t];
    int moves = 0;
    for (int s = 0; s < SOURCES; ++s) {
      if (amounts[s] == 0.0f) continue;
      d->uses[s] = moves = 1;
    }
    if (moves) d->moving[d->movings++] = t;
  }
  d->base[TO_TIME] = roa_feedback_time(d);
  d->base[TO_RATE_1] = roa_hz(d, LE_IFX_ROA_LFO1_TIME);
  d->base[TO_RATE_2] = roa_hz(d, LE_IFX_ROA_LFO2_TIME);
  d->base[TO_RATE_NOISE] = roa_hz(d, LE_IFX_ROA_NOISE_TIME);
  memcpy(d->now, d->base, sizeof(d->now));
  const float rate = d->rate, c = v[LE_IFX_ROA_COMPRESSION];
  d->low = roar_svf_at(v[LE_IFX_ROA_LOW_HZ], ROAR_ROOT2, rate);
  d->high = roar_svf_at(v[LE_IFX_ROA_HIGH_HZ], ROAR_ROOT2, rate);
  band_at(d, v[LE_IFX_ROA_ENV_HZ], v[LE_IFX_ROA_ENV_WIDTH], d->heard);
  d->attack = roar_ease(v[LE_IFX_ROA_ENV_ATTACK] * rate);
  d->release = roar_ease(v[LE_IFX_ROA_ENV_RELEASE] * rate);
  d->hold = v[LE_IFX_ROA_ENV_ATTACK] * rate;
  d->squash_from = 24.0f * c;
  d->squash_by = 1.0f / (10.0f - 6.0f * c * c) - 1.0f;
  roa_work_out(d, FROM_ALL);
}

/* The choices, which clear what no longer fits them. */
static void roa_choose(roar* d) {
  const float* v = d->v.now;
  const int32_t color = roa_is(d, LE_IFX_ROA_COLOR);
  if (color && !d->color) {
    for (int p = 0; p < 2; ++p) memset(d->tail[p].tilt, 0, sizeof(d->tail[p].tilt));
  }
  d->color = color;
  d->routing = (int32_t)v[LE_IFX_ROA_ROUTING];
  const int32_t rate = (int32_t)d->rate;
  d->times = !roa_is(d, LE_IFX_ROA_HIGH_QUALITY) || rate >= 100000 ? 1 : rate < 50000 ? 4 : 2;
  d->wet_late = (float)roa_latency(rate, v);
  for (int32_t n = 0; n < STAGES; ++n) {
    roar_shaper_set_kind(&d->shaper[n], (int32_t)v[roa_of(n, LE_IFX_ROA_SHAPER_1)], d->times);
    const int32_t kind = (int32_t)v[roa_of(n, LE_IFX_ROA_FILTER_1)];
    if (kind != d->filter[n].kind) filter_clear(&d->filter[n]);
    d->filter[n].kind = kind;
  }
}

/* ---- starting over ---- */

static const int32_t kTimes[3] = {LE_IFX_ROA_LFO1_TIME, LE_IFX_ROA_LFO2_TIME, LE_IFX_ROA_NOISE_TIME};

/* The waves at the tempo go where the song is when that has moved, and
 * otherwise the LFOs lean towards it for the next `frames`: unless the matrix
 * moves their rate. */
static void roa_to_song(roar* d, int32_t frames) {
  roar_wave* waves[3] = {&d->wave[0], &d->wave[1], &d->noise};
  int own[3] = {0, 0, 1};
  for (int32_t m = 0; m < d->movings; ++m) {
    own[0] |= d->moving[m] == TO_RATE_1;
    own[1] |= d->moving[m] == TO_RATE_2;
  }
  for (int n = 0; n < 3; ++n) {
    const double beats = roa_beats(d, kTimes[n]);
    roar_wave* w = waves[n];
    w->lean = 0.0f;
    if (beats == 0.0) continue;
    if (d->song.moved) {
      if (n < 2) w->out = 0.0f;
      w->phase = (float)fx_song_turn(&d->song, 0, beats);
    } else if (!own[n]) {
      w->lean = (float)fx_song_lean(&d->song, 0, beats, (double)w->phase, frames);
    }
  }
}

static int roa_reset(void* p) {
  roar* d = (roar*)p;
  for (int n = 0; n < STAGES; ++n) {
    roar_shaper_reset(&d->shaper[n]);
    filter_clear(&d->filter[n]);
  }
  d->song.moved = 1;
  memset(d->tone, 0, sizeof(d->tone));
  memset(d->dc_in, 0, sizeof(d->dc_in));
  memset(d->dc_out, 0, sizeof(d->dc_out));
  memset(d->band_state, 0, sizeof(d->band_state));
  memset(d->heard_state, 0, sizeof(d->heard_state));
  memset(d->cross, 0, sizeof(d->cross));
  memset(d->dry_cross, 0, sizeof(d->dry_cross));
  memset(d->tail, 0, sizeof(d->tail));
  memset(d->dry, 0, sizeof(d->dry));
  d->held = d->held_for = d->level = 0.0f;
  d->gate = roa_is(d, LE_IFX_ROA_FEEDBACK_GATE) ? 0.0f : 1.0f;
  d->still = STILL_START;
  d->line.written = 0;
  return 1;
}

static void roa_init(void* p, int32_t sample_rate, const float* v) {
  roar* d = (roar*)p;
  const float rate = (float)sample_rate;
  d->rate = rate;
  d->tempo = 120.0f;
  d->seed = 0x2545F491u;
  d->noise_pace = 1.0f;
  const float low = fx_tan_half(6.2831855f * 200.0f / rate);
  d->noise_low = low / (low + 1.0f);
  d->dc = fx_tan_half(6.2831855f * 5.0f / rate);
  d->pass = roar_svf_at(250.0f, 0.707f, rate);
  d->gate_up = 1.0f / (rate * 0.01f);
  d->gate_down = 1.0f / (rate * 5.0f);
  d->squash_down = roar_ease(0.01f * rate);
  d->squash_up = roar_ease(0.03f * rate);
  d->line = (roar_line){.mem = d->mem, .frames = roa_line_frames(sample_rate)};
  float* mem = d->mem + 2 * d->line.frames;
  for (int n = 0; n < STAGES; ++n) {
    d->filter[n].line = (roar_line){.mem = mem, .frames = roa_comb_frames(sample_rate)};
    mem += 2 * d->filter[n].line.frames;
    roar_shaper_init(&d->shaper[n], rate, 0x9E3779B9u * (uint32_t)(n + 1));
  }
  fx_song_init(&d->song, sample_rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_ROA_PARAMS);
  roa_choose(d);
  roa_settle(d);
  (void)roa_reset(d);
}

static void roa_set_values(void* p, const float* v) {
  roar* d = (roar*)p;
  for (int n = 0; n < 3; ++n) {
    /* its unit, note value and sixteenths, but for its rate in Hz */
    for (int32_t p = kTimes[n]; p < kTimes[n] + 4; ++p) {
      d->song.moved |= p != kTimes[n] + 1 && d->v.now[p] != v[p];
    }
  }
  fx_glide_to(&d->v, v, roa_jumps);
  roa_choose(d);
  roa_settle(d);
}

static void roa_set_tempo(void* p, float bpm) {
  roar* d = (roar*)p;
  if (bpm <= 0.0f) bpm = 120.0f;
  if (bpm == d->tempo) return;
  d->tempo = bpm;
  roa_settle(d);
}

static void roa_set_beat(void* p, const le_inst_beat* beat) {
  fx_song_set(&((roar*)p)->song, beat);
}

/* ---- what moves the settings ---- */

static float roa_triangle(float p) { return 1.0f - fabsf(2.0f - fabsf(4.0f * p - 3.0f)); }

/* A wave's value, before its phase goes on by a frame. */
static float roa_wave(roar_wave* w, int32_t kind, float morph) {
  const float p = w->phase;
  w->phase += w->turn + w->lean;
  if (w->phase >= 1.0f) w->phase -= 1.0f;
  float y;
  if (kind == 1) {
    /* how much of the cycle its slopes take, against its flat ends */
    const float side = morph * 0.5f + 0.5f;
    const float a = fminf(2.0f / side, 3.4028235e38f);
    const float b = fminf(2.0f / (1.0f - side), 3.4028235e38f);
    y = fminf(p * a, 1.0f) - fminf((1.0f - p) * a, 1.0f) + fx_clamp((0.5f - p) * b, -1.0f, 1.0f);
  } else {
    const float from = morph >= 0.0f ? 1.0f - p : p, by = fabsf(morph);
    float e = from * from;
    e *= e;
    if (morph >= 0.0f) e = 1.0f - e;
    const float q = fx_clamp(by * e + (1.0f - by) * p, 0.0f, 0.99999994f);
    switch (kind) {
      case 0: y = fx_sin(1.5707964f * roa_triangle(q)); break;
      case 2: y = q < 0.5f ? 1.0f : -1.0f; break;
      case 3: y = q; break;
      default: y = 1.0f - q; break;
    }
  }
  w->out = y * w->ease + w->out * (1.0f - w->ease);
  return w->out;
}

static float roa_level(roar* d, const float in[2]) {
  const float* v = d->v.now;
  float x = 0.0f;
  for (int k = 0; k < 2; ++k) x = fmaxf(x, fabsf(band_run(d->heard, d->heard_state[k], in[k])));
  if (x <= v[LE_IFX_ROA_ENV_THRESHOLD]) x = 0.0f;
  if (roa_is(d, LE_IFX_ROA_ENV_HOLD)) {
    if (x <= fabsf(d->held)) {
      d->held_for = fminf(d->held_for + 1.0f, d->hold);
      if (d->held_for < d->hold) x = d->held;
    } else {
      d->held_for = 0.0f;
    }
    d->held = x;
  }
  const float ease = x <= d->level ? d->release : d->attack;
  d->level = x * ease + d->level * (1.0f - ease);
  return fx_clamp(v[LE_IFX_ROA_ENV_AMOUNT] * d->level, 0.0f, 1.0f);
}

static float roa_noise(roar* d) {
  roar_wave* w = &d->noise;
  const int kind = (int)d->v.now[LE_IFX_ROA_NOISE_TYPE];
  if (kind == 3) {
    const float by = d->noise_low * (roar_random(&d->seed) - w->out), low = w->out + by;
    w->out = low + by;
    return roar_tanh(12.0f * low);
  }
  w->phase += w->turn * (kind == 0 ? d->noise_pace : 2.0f);
  if (w->phase >= 1.0f) {
    w->phase -= floorf(w->phase); /* it can go round more than once a frame */
    if (kind == 0) d->noise_pace = fx_exp2(0.25f * roar_random(&d->seed));
    d->noise_from = d->noise_to;
    d->noise_to = roar_random(&d->seed);
  }
  const float p = w->phase;
  if (kind == 2) {
    w->out = d->noise_to * w->ease + w->out * (1.0f - w->ease);
    return w->out;
  }
  float s = p * p * p * ((p * 6.0f - 15.0f) * p + 10.0f);
  if (kind == 1) {
    const float at = p * 0.5f - 0.25f, h = fabsf(at);
    s = 0.5f * (copysignf(16.0f * h * (0.5f - h), at) + 1.0f);
  }
  return d->noise_from + s * (d->noise_to - d->noise_from);
}

/* To whole steps, when they are asked for. */
static float roa_step(const roar* d, float x) {
  return roa_is(d, LE_IFX_ROA_STEPPED) ? copysignf(floorf(fabsf(x) + 0.5f), x) : x;
}

/* A target moved by the sources `s`, by its amounts `a`. */
static float roa_moved(const roar* d, int32_t t, const float s[SOURCES], const float* a) {
  const roar_target* is = &kTargets[t];
  const float* v = d->v.now;
  const float set = d->base[t];
  const float shape[2] = {v[LE_IFX_ROA_LFO1_WAVE], v[LE_IFX_ROA_LFO2_WAVE]};
  float sum = 0.0f, up = 0.0f; /* `up`: with each source from 0 on */
  for (int n = 0; n < SOURCES; ++n) {
    sum += s[n] * a[n];
    up += (n == LEVEL ? s[n] : s[n] * 0.5f + 0.5f) * a[n];
  }
  switch (is->how) {
    case BY_POWER: return fx_clamp(set * fx_exp2(is->by * sum), is->lo, is->hi);
    case BY_SUM: {
      const int bias = is->from >= FROM_SHAPER && is->from < FROM_FILTER;
      for (int n = 0; n < 2 && bias; ++n) {
        if (shape[n] == 2.0f) sum += (0.5f - s[n] * 0.5f) * a[n];
      }
      return fx_clamp(set + is->by * sum, is->lo, is->hi);
    }
    case BY_PRODUCT: {
      float by = 1.0f;
      for (int n = 0; n < SOURCES; ++n) {
        const int plain = n == LEVEL || (n < 2 && shape[n] >= 3.0f);
        const float w = plain ? s[n] : s[n] * 0.5f + 0.5f;
        by *= 1.0f - fabsf(a[n]) + fabsf(a[n]) * (a[n] > 0.0f ? w : 1.0f - w);
      }
      return fx_clamp(set * by, is->lo, is->hi);
    }
    case BY_TIME: {
      const float mode = v[LE_IFX_ROA_FEEDBACK_MODE];
      const float by = mode == 0.0f   ? 4.0f * sum
                       : mode == 4.0f ? roa_step(d, -24.0f * up) / 12.0f
                                      : roa_step(d, 6.0f * sum);
      return fx_clamp(set * fx_exp2(by), is->lo, is->hi);
    }
    default: {
      const float mode = v[is->param - LE_IFX_ROA_LFO1_HZ + LE_IFX_ROA_LFO1_TIME];
      if (mode == 0.0f) return fx_clamp(set * fx_exp2(3.321928f * sum), 0.01f, 10.0f);
      if (mode != 4.0f) return set * fx_exp2(roa_step(d, -6.0f * sum));
      const float beat = 16.0f * d->tempo / 240.0f;
      const float n = roa_step(d, roa_step(d, 63.0f * sum) + beat / set);
      return beat / fx_clamp(n, 1.0f, 64.0f);
    }
  }
}

static void roa_modulate(roar* d, const float in[2]) {
  const float* v = d->v.now;
  float s[SOURCES] = {0};
  if (d->uses[WAVE_1]) {
    s[WAVE_1] = roa_wave(&d->wave[0], (int32_t)v[LE_IFX_ROA_LFO1_WAVE], d->now[TO_MORPH_1]);
  }
  if (d->uses[WAVE_2]) {
    s[WAVE_2] = roa_wave(&d->wave[1], (int32_t)v[LE_IFX_ROA_LFO2_WAVE], d->now[TO_MORPH_2]);
  }
  if (d->uses[LEVEL]) s[LEVEL] = roa_level(d, in);
  if (d->uses[NOISE]) s[NOISE] = roa_noise(d);
  for (int n = 0; n < SOURCES; ++n) s[n] *= v[LE_IFX_ROA_MODULATION];
  int32_t from = 0;
  for (int32_t n = 0; n < d->movings; ++n) {
    const int32_t t = d->moving[n];
    const float to = roa_moved(d, t, s, &v[LE_IFX_ROA_MATRIX + SOURCES * t]);
    if (to == d->now[t]) continue;
    d->now[t] = to;
    from |= kTargets[t].from;
  }
  if (from != 0) roa_work_out(d, from);
}

/* ---- the sound ---- */

/* Stage `n`, in place. One that is off is silent. */
static void roa_stage(roar* d, int32_t n, float x[2]) {
  if (!roa_is(d, roa_of(n, LE_IFX_ROA_ON_1))) {
    x[0] = x[1] = 0.0f;
    return;
  }
  const int filters = roa_is(d, roa_of(n, LE_IFX_ROA_FILTER_ON_1));
  const int first = roa_is(d, roa_of(n, LE_IFX_ROA_FILTER_FIRST_1));
  if (filters && first) filter_run(&d->filter[n], x);
  if (roa_is(d, roa_of(n, LE_IFX_ROA_SHAPER_ON_1))) roar_shaper_run(&d->shaper[n], x);
  if (filters && !first) filter_run(&d->filter[n], x);
}

/* `x` past a crossover, as late as what comes out of its bands. */
static float roa_around(const roar_svf* f, float* s, float x) {
  return x - 2.0f * f->r * roar_svf_run(f, s, x).band;
}

/* `x` below, between and above the two crossovers; they add up to it. */
static void roa_bands(roar* d, int k, float x, float out[STAGES]) {
  const roar_pass a = roar_svf_run(&d->low, d->cross[0][k], x);
  const float low = roar_svf_run(&d->low, d->cross[1][k], a.low).low;
  const float rest = x - 2.0f * d->low.r * a.band - low;
  out[0] = roa_around(&d->high, d->cross[2][k], low);
  const roar_pass b = roar_svf_run(&d->high, d->cross[3][k], rest);
  out[1] = roar_svf_run(&d->high, d->cross[4][k], b.low).low;
  out[2] = rest - 2.0f * d->high.r * b.band - out[1];
}

/* The stages, in place; `back` is what is fed back and comes back as what
 * goes into the line where that is not the sound itself. */
static void roa_stages(roar* d, float x[2], float back[2]) {
  const float b = d->now[TO_BLEND];
  float part[STAGES][2];
  switch (d->routing) {
    case SINGLE: roa_stage(d, 0, x); return;
    case SERIAL:
      roa_stage(d, 0, x);
      memcpy(part[0], x, sizeof(part[0]));
      roa_stage(d, 1, part[0]);
      for (int k = 0; k < 2; ++k) x[k] = b * part[0][k] + (1.0f - b) * x[k];
      return;
    case PARALLEL:
      memcpy(part[0], x, sizeof(part[0]));
      roa_stage(d, 0, x);
      roa_stage(d, 1, part[0]);
      for (int k = 0; k < 2; ++k) x[k] = (1.0f - b) * x[k] + b * part[0][k];
      return;
    case MULTI_BAND:
      for (int k = 0; k < 2; ++k) {
        float bands[STAGES];
        roa_bands(d, k, x[k], bands);
        for (int n = 0; n < STAGES; ++n) part[n][k] = bands[n];
      }
      for (int n = 0; n < STAGES; ++n) roa_stage(d, n, part[n]);
      for (int k = 0; k < 2; ++k) x[k] = part[0][k] + part[1][k] + part[2][k];
      return;
    case MID_SIDE: {
      part[0][0] = part[0][1] = (x[0] + x[1]) * 0.5f;
      part[1][0] = part[1][1] = (x[0] - x[1]) * 0.5f;
      roa_stage(d, 0, part[0]);
      roa_stage(d, 1, part[1]);
      for (int k = 0; k < 2; ++k) part[2][k] = (1.0f - b) * part[0][k];
      x[0] = part[2][0] + b * part[1][0];
      x[1] = part[2][1] - b * part[1][1];
      return;
    }
    default:
      roa_stage(d, 0, x);
      roa_stage(d, 1, back);
      for (int k = 0; k < 2; ++k) {
        const float first = x[k], second = back[k];
        x[k] = fx_clamp(2.0f * (1.0f - b), 0.0f, 1.0f) * first +
               fx_clamp(2.0f * b, 0.0f, 1.0f) * second;
        back[k] = first + d->gate * second;
      }
      return;
  }
}

/* The tone after the stages and the compressor, in place. */
static void roa_finish(roar* d, roar_tail* t, float x[2]) {
  const int passes = roa_is(d, LE_IFX_ROA_COMPRESSOR_PASS);
  for (int k = 0; k < 2; ++k) {
    if (d->color) x[k] = tilt_run(&d->after, t->tilt[k], x[k]);
    const float heard = passes ? roar_svf_run(&d->pass, t->pass[k], x[k]).high : x[k];
    const float db = 20.0f * 0.30103f * fx_log2(fmaxf(fabsf(heard), 1.0e-6f));
    const float to = fmaxf(db + d->squash_from, 0.0f) * d->squash_by;
    const float ease = to < t->down[k] ? d->squash_down : d->squash_up;
    t->down[k] = to * ease + t->down[k] * (1.0f - ease);
    x[k] *= fx_db(t->down[k]);
  }
}

/* The gate of the feedback: shut slowly once the sound has stopped. */
static void roa_gate(roar* d, const float in[2]) {
  if (fabsf(in[0]) > 1.0e-6f || fabsf(in[1]) > 1.0e-6f) d->still = 0;
  else if (d->still < STILL_START) ++d->still;
  const int shuts = roa_is(d, LE_IFX_ROA_FEEDBACK_GATE) && d->still > (int32_t)(0.01f * d->rate);
  d->gate = fx_clamp(d->gate + (shuts ? -d->gate_down : d->gate_up), 0.0f, 1.0f);
}

/* The sound before the stages, but for its gain. */
static float roa_before(roar* d, int k, float x) {
  float* s = d->tone[k];
  if (!d->color) x = split_run(&d->rumble, &s[2], x);
  x = tilt_run(&d->before, s, x);
  const float in = 1.0f / (d->dc + 1.0f);
  d->dc_out[k] = in * (x - d->dc_in[k]) - (d->dc - 1.0f) * in * d->dc_out[k];
  d->dc_in[k] = x;
  return d->dc_out[k];
}

/* The untouched sound, as late as the other and turned as its bands are. */
static void roa_dry(roar* d, float x[2]) {
  if (d->routing == MULTI_BAND) {
    for (int k = 0; k < 2; ++k) {
      x[k] = roa_around(&d->low, d->dry_cross[0][k], x[k]);
      x[k] = roa_around(&d->high, d->dry_cross[1][k], x[k]);
    }
  }
  memcpy(d->dry[d->dry_at], x, sizeof(d->dry[0]));
  memcpy(x, d->dry[(d->dry_at - (int32_t)d->wet_late) & 15], sizeof(d->dry[0]));
  d->dry_at = (d->dry_at + 1) & 15;
}

static void roa_frame(roar* d, float* left, float* right) {
  float dry[2] = {*left, *right}, x[2], back[2];
  roa_gate(d, dry);
  if (d->movings > 0) roa_modulate(d, dry);
  const float* now = d->now;
  const float share = (roa_is(d, LE_IFX_ROA_FEEDBACK_INVERT) ? -0.5f : 0.5f) * now[TO_FEEDBACK];
  line_read(&d->line, d->delay, back);
  for (int k = 0; k < 2; ++k) {
    back[k] = band_run(d->band, d->band_state[k], back[k]) * share;
    x[k] = roa_before(d, k, dry[k]) * now[TO_INPUT];
    if (d->routing != FEEDBACK) x[k] += back[k] * d->gate;
  }
  roa_stages(d, x, back);
  roa_finish(d, &d->tail[0], x);
  if (d->routing == FEEDBACK) roa_finish(d, &d->tail[1], back);
  line_write(&d->line, d->routing == FEEDBACK ? back : x);
  roa_dry(d, dry);
  const float wet = now[TO_DRY_WET];
  *left = wet * fx_clamp(x[0] * now[TO_OUTPUT], -1.0f, 1.0f) + (1.0f - wet) * dry[0];
  *right = wet * fx_clamp(x[1] * now[TO_OUTPUT], -1.0f, 1.0f) + (1.0f - wet) * dry[1];
}

static void roa_process(void* p, float* left, float* right, int32_t frames) {
  roar* d = (roar*)p;
  roa_to_song(d, frames);
  d->song.moved = 0;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) roa_settle(d);
    for (int32_t i = at; i < at + n; ++i) roa_frame(d, &left[i], &right[i]);
    at += n;
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_roar = {
    .id = LE_INST_FX_ROAR,
    .params = LE_IFX_ROA_PARAMS,
    .size = roa_size,
    .def = roa_default,
    .clamp = roa_clamp,
    .init = roa_init,
    .set_values = roa_set_values,
    .set_tempo = roa_set_tempo,
    .set_beat = roa_set_beat,
    .reset = roa_reset,
    .process = roa_process,
    .latency = roa_latency,
};
