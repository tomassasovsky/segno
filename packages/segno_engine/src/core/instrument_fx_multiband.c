/*
 * instrument_fx_multiband.c — Multiband Dynamics after an instrument
 * (SEG-109, LE_INST_FX_MULTIBAND in instrument_fx.h): the sound at twice the
 * rate, split into up to three bands, each with a gain that follows its own
 * level above one threshold and below another. Nothing is late, but the
 * filters turn the phase even when no band does anything.
 */
#include "instrument_fx_dsp.h"

enum { MBD_BANDS = 3, MBD_FILTERS = 4, MBD_HALF = 4 };

/* Decibels in octaves of level. */
#define MBD_OCTAVE 0.16611296f

typedef struct mbd_band {
  int32_t filters;
  fx_biquad f[MBD_FILTERS];
  float z[2][MBD_FILTERS][4];
  float share;         /* of the band before its gains */
  float in, out;       /* gains */
  float above, below;  /* thresholds, in octaves */
  float over, under;   /* what the gain does past them, octaves an octave */
  float attack, release;
  float level;         /* the follower's; its square unless it takes peaks */
  int32_t plays;       /* 0 not heard, 1 as it is, 2 with its dynamics */
} mbd_band;

/* All-pass sections in series. */
typedef struct mbd_half {
  float in[MBD_HALF], out[MBD_HALF];
} mbd_half;

typedef struct multiband {
  fx_glide v;
  float rate;
  float knee, bend;
  float output;
  int32_t peak;
  mbd_band band[MBD_BANDS];
  mbd_band before[MBD_BANDS];    /* fading out after a switch */
  float fade, fade_by;           /* how much of them is left; a step of it */
  mbd_half up[2][2], down[2][2]; /* [channel][even or odd] */
  float late[2];                 /* the odd sample waiting for the next pair */
  float last[2];                 /* what the bands were last made of */
} multiband;

static size_t mbd_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(multiband);
}

/* Which of the bands' parameters `p` is, and in `*band` whose. */
static int32_t mbd_of_band(int32_t p, int32_t* band) {
  *band = (p - LE_IFX_MBD_BANDS) / LE_IFX_MBD_BAND_PARAMS;
  return p < LE_IFX_MBD_BANDS ? -1 : (p - LE_IFX_MBD_BANDS) % LE_IFX_MBD_BAND_PARAMS;
}

static float mbd_default(int32_t p) {
  static const float attack[MBD_BANDS] = {50.0f, 10.0f, 5.0f};
  static const float release[MBD_BANDS] = {300.0f, 200.0f, 100.0f};
  int32_t band;
  switch (mbd_of_band(p, &band)) {
    case LE_IFX_MBD_BAND_ACTIVE:
      return 1.0f;
    case LE_IFX_MBD_BAND_ABOVE:
      return -20.0f;
    case LE_IFX_MBD_BAND_BELOW:
      return -60.0f;
    case LE_IFX_MBD_BAND_ATTACK:
      return attack[band];
    case LE_IFX_MBD_BAND_RELEASE:
      return release[band];
    default:
      break;
  }
  switch (p) {
    case LE_IFX_MBD_ON:
    case LE_IFX_MBD_LOW_ON:
    case LE_IFX_MBD_HIGH_ON:
    case LE_IFX_MBD_SOFT_KNEE:
    case LE_IFX_MBD_AMOUNT:
    case LE_IFX_MBD_TIME:
      return 1.0f;
    case LE_IFX_MBD_LOW_MID:
      return 120.0f;
    case LE_IFX_MBD_MID_HIGH:
      return 2500.0f;
    default:
      return 0.0f;
  }
}

static float mbd_clamp(int32_t p, float v) {
  int32_t band;
  switch (mbd_of_band(p, &band)) {
    case -1:
      break;
    case LE_IFX_MBD_BAND_GAIN:
    case LE_IFX_MBD_BAND_INPUT:
      return fx_clamp(v, -24.0f, 24.0f);
    case LE_IFX_MBD_BAND_ABOVE:
    case LE_IFX_MBD_BAND_BELOW:
      return fx_clamp(v, -80.0f, 0.0f);
    case LE_IFX_MBD_BAND_ABOVE_RATIO:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_MBD_BAND_BELOW_RATIO:
      return fx_clamp(v, -3.0f, 1.0f);
    case LE_IFX_MBD_BAND_ATTACK:
    case LE_IFX_MBD_BAND_RELEASE:
      return fx_clamp(v, 0.1f, 5000.0f);
    default:
      return fx_switch(v);
  }
  switch (p) {
    case LE_IFX_MBD_LOW_MID:
      return fx_clamp(v, 30.0f, 3000.0f);
    case LE_IFX_MBD_MID_HIGH:
      return fx_clamp(v, 300.0f, 15000.0f);
    case LE_IFX_MBD_OUTPUT:
      return fx_clamp(v, -24.0f, 24.0f);
    case LE_IFX_MBD_AMOUNT:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_MBD_TIME:
      return fx_clamp(v, 0.1f, 10.0f);
    default:
      return fx_switch(v);
  }
}

static int mbd_jumps(int32_t p) {
  int32_t band;
  const int32_t of = mbd_of_band(p, &band);
  if (of >= 0) return of == LE_IFX_MBD_BAND_SOLO || of == LE_IFX_MBD_BAND_ACTIVE;
  return p == LE_IFX_MBD_ON || p == LE_IFX_MBD_LOW_ON || p == LE_IFX_MBD_HIGH_ON ||
         p == LE_IFX_MBD_SOFT_KNEE || p == LE_IFX_MBD_PEAK;
}

static int mbd_is(const multiband* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* ---- the settings ---- */

/* The bands' filters: two of a kind at each side of a split, and what turns
 * the outer bands' phase as the other split turns the rest. */
static void mbd_splits(multiband* d) {
  const float* v = d->v.now;
  const int low = mbd_is(d, LE_IFX_MBD_LOW_ON), high = mbd_is(d, LE_IFX_MBD_HIGH_ON);
  const float twice = 2.0f * d->rate, top = v[LE_IFX_MBD_MID_HIGH];
  const float bottom = fminf(v[LE_IFX_MBD_LOW_MID], top);
  const fx_biquad under = fx_biquad_design(bottom, twice, 0);
  const fx_biquad over = fx_biquad_design(bottom, twice, 1);
  const fx_biquad under_top = fx_biquad_design(top, twice, 0);
  const fx_biquad over_top = fx_biquad_design(top, twice, 1);
  mbd_band *l = &d->band[0], *m = &d->band[1], *h = &d->band[2];
  l->f[0] = l->f[1] = under;
  l->f[2] = (fx_biquad){under_top.a2, under_top.a1, 1.0f, under_top.a1, under_top.a2};
  l->filters = high ? 3 : 2;
  m->f[0] = m->f[1] = low ? over : under_top;
  m->f[2] = m->f[3] = under_top;
  m->filters = low && high ? 4 : low || high ? 2 : 0;
  h->f[0] = h->f[1] = over_top;
  h->f[2] = (fx_biquad){under.a2, under.a1, 1.0f, under.a1, under.a2};
  h->filters = low ? 3 : 2;
  l->share = h->share = 1.0f;
  /* the closer the splits, the less there is between them */
  m->share = low && high ? 1.0f - le_exp10f(le_log2f(top / bottom) * -24.0f * 0.05f) : 1.0f;
}

/* 1 % of a step is left after half of `ms`: the follower runs twice a frame. */
static float mbd_ease(const multiband* d, float ms) {
  const double frames = (double)(d->rate * d->v.now[LE_IFX_MBD_TIME] * ms) * 0.001;
  return (float)le_exp(-4.605170249938965 / frames);
}

static void mbd_coefficients(multiband* d) {
  const float* v = d->v.now;
  const float amount = v[LE_IFX_MBD_AMOUNT];
  mbd_splits(d);
  d->peak = mbd_is(d, LE_IFX_MBD_PEAK);
  /* ten decibels either side of a threshold */
  d->knee = mbd_is(d, LE_IFX_MBD_SOFT_KNEE) ? 10.0f * MBD_OCTAVE : 0.0f;
  d->bend = d->knee > 0.0f ? 0.25f / d->knee : 1.0f;
  d->output = le_exp10f(v[LE_IFX_MBD_OUTPUT] * amount * 0.05f);
  int solo = 0;
  for (int n = 0; n < MBD_BANDS; ++n) {
    solo |= mbd_is(d, LE_IFX_MBD_BANDS + n * LE_IFX_MBD_BAND_PARAMS + LE_IFX_MBD_BAND_SOLO);
  }
  for (int n = 0; n < MBD_BANDS; ++n) {
    mbd_band* b = &d->band[n];
    const float* w = &v[LE_IFX_MBD_BANDS + n * LE_IFX_MBD_BAND_PARAMS];
    const int there = n == 1 || mbd_is(d, n == 0 ? LE_IFX_MBD_LOW_ON : LE_IFX_MBD_HIGH_ON);
    b->plays = !there || (solo && w[LE_IFX_MBD_BAND_SOLO] < 0.5f) ? 0
               : w[LE_IFX_MBD_BAND_ACTIVE] < 0.5f                 ? 1
                                                                  : 2;
    b->in = le_exp10f(amount * w[LE_IFX_MBD_BAND_INPUT] * 0.05f);
    b->out = le_exp10f(amount * w[LE_IFX_MBD_BAND_GAIN] * 0.05f);
    b->above = w[LE_IFX_MBD_BAND_ABOVE] * MBD_OCTAVE;
    b->below = w[LE_IFX_MBD_BAND_BELOW] * MBD_OCTAVE;
    b->over = w[LE_IFX_MBD_BAND_ABOVE_RATIO] * amount;
    b->under = w[LE_IFX_MBD_BAND_BELOW_RATIO] * amount;
    b->attack = mbd_ease(d, w[LE_IFX_MBD_BAND_ATTACK]);
    b->release = mbd_ease(d, w[LE_IFX_MBD_BAND_RELEASE]);
  }
}

static int mbd_reset(void* p) {
  multiband* d = (multiband*)p;
  for (int n = 0; n < MBD_BANDS; ++n) {
    memset(d->band[n].z, 0, sizeof(d->band[n].z));
    d->band[n].level = 0.01f;
  }
  memset(d->up, 0, sizeof(d->up));
  memset(d->down, 0, sizeof(d->down));
  d->fade = 0.0f;
  d->late[0] = d->late[1] = d->last[0] = d->last[1] = 0.0f;
  return 1;
}

static void mbd_init(void* p, int32_t sample_rate, const float* v) {
  multiband* d = (multiband*)p;
  d->rate = (float)sample_rate;
  d->fade_by = 100.0f / d->rate; /* in 5 ms, two steps a frame */
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_MBD_PARAMS);
  mbd_coefficients(d);
  (void)mbd_reset(d);
}

/* Starts a band's filters from its `k`-th on as if what reaches them now had
 * always been there. */
static void mbd_join(const multiband* d, mbd_band* b, int32_t k) {
  for (int c = 0; c < 2; ++c) {
    float x = k == 0 ? d->last[c] : b->z[c][k - 1][2];
    for (int32_t n = k; n < b->filters; ++n) {
      const fx_biquad* f = &b->f[n];
      float* z = b->z[c][n];
      z[0] = z[1] = x;
      x *= (f->b0 + f->b1 + f->b2) / (1.0f + f->a1 + f->a2);
      z[2] = z[3] = x;
    }
  }
}

static void mbd_set_values(void* p, const float* v) {
  multiband* d = (multiband*)p;
  const int32_t peak = d->peak;
  const int low = mbd_is(d, LE_IFX_MBD_LOW_ON);
  int32_t kept[MBD_BANDS];
  mbd_band before[MBD_BANDS];
  memcpy(before, d->band, sizeof(before));
  for (int n = 0; n < MBD_BANDS; ++n) kept[n] = before[n].plays ? before[n].filters : 0;
  fx_glide_to(&d->v, v, mbd_jumps);
  mbd_coefficients(d);
  /* the middle band's first filters are of another kind without a low band */
  if (mbd_is(d, LE_IFX_MBD_LOW_ON) != low) kept[1] = 0;
  int switched = 0;
  for (int n = 0; n < MBD_BANDS; ++n) {
    mbd_band* b = &d->band[n];
    mbd_join(d, b, kept[n]);
    if (d->peak != peak) b->level = d->peak ? sqrtf(b->level) : b->level * b->level;
    before[n].level = b->level;
    switched |= b->plays != before[n].plays || b->filters != before[n].filters;
  }
  if (switched) {
    memcpy(d->before, before, sizeof(before));
    d->fade = 1.0f;
  }
}

/* ---- audio ---- */

static const float kMbdEven[MBD_HALF] = {0.07711508f, 0.48207062f, 0.79682046f, 0.94125146f};
static const float kMbdOdd[MBD_HALF] = {0.26596853f, 0.66510415f, 0.8841015f, 0.9820054f};

static inline float mbd_half_run(mbd_half* h, const float* c, float x) {
  for (int k = 0; k < MBD_HALF; ++k) {
    const float y = h->in[k] + (x - h->out[k]) * c[k];
    h->in[k] = x;
    h->out[k] = y;
    x = y;
  }
  return x;
}

typedef union mbd_bits {
  float f;
  uint32_t i;
} mbd_bits;

/* log2(x) and 2^x to a thousandth, whose error is part of the gain. */
static inline float mbd_log2(float x) {
  const mbd_bits v = {.f = x}, m = {.i = (v.i & 0x007FFFFFu) | 0x3F800000u};
  const float f = m.f - 1.0f, s = f * f;
  return (float)((int32_t)(v.i >> 23) - 127) +
         (f * 1.4208646f + s * -0.5772506f + f * s * 0.15638992f);
}

static inline float mbd_exp2(float x) {
  const float y = fx_clamp(x + 127.0f, 0.0f, 254.0f);
  const int32_t e = (int32_t)y;
  const float f = y - (float)e, s = f * f;
  const mbd_bits power = {.i = (uint32_t)e << 23};
  return power.f * ((f * 0.69592845f + 1.0f) + s * 0.22494631f + f * s * 0.07912526f);
}

/* How far past a threshold, with the knee. */
static inline float mbd_past(const multiband* d, float over) {
  if (over > d->knee) return over;
  const float into = fmaxf(over + d->knee, 0.0f);
  return into * into * d->bend;
}

static float mbd_gain(const multiband* d, mbd_band* b, float l, float r) {
  const float now = 0.5f * (d->peak ? fabsf(l) + fabsf(r) : l * l + r * r);
  const float by = now > b->level ? b->attack : b->release;
  b->level = by * b->level + (1.0f - by) * now;
  const float level = d->peak ? b->level : sqrtf(b->level);
  const float at = mbd_log2(fmaxf(level, 1.1754944e-38f));
  const float g = mbd_past(d, at - b->above) * b->over + mbd_past(d, b->below - at) * b->under;
  return mbd_exp2(fx_clamp(g, -127.0f, 6.0f)) * b->out;
}

/* One sample of the doubled rate, both sides. */
static void mbd_run(const multiband* d, mbd_band* bands, float* x) {
  float sum[2] = {0.0f, 0.0f};
  for (int n = 0; n < MBD_BANDS; ++n) {
    mbd_band* b = &bands[n];
    if (b->plays == 0) continue;
    float y[2] = {x[0], x[1]};
    for (int k = 0; k < b->filters; ++k) {
      y[0] = fx_biquad_run(&b->f[k], b->z[0][k], y[0]);
      y[1] = fx_biquad_run(&b->f[k], b->z[1][k], y[1]);
    }
    y[0] *= b->share;
    y[1] *= b->share;
    if (b->plays == 2) {
      y[0] *= b->in;
      y[1] *= b->in;
      const float gain = mbd_gain(d, b, y[0], y[1]);
      y[0] *= gain;
      y[1] *= gain;
    }
    sum[0] += y[0];
    sum[1] += y[1];
  }
  x[0] = sum[0];
  x[1] = sum[1];
}

/* And across a switch. */
static void mbd_fade(multiband* d, float* x) {
  float from[2] = {x[0], x[1]};
  d->last[0] = x[0];
  d->last[1] = x[1];
  mbd_run(d, d->band, x);
  if (d->fade == 0.0f) return;
  mbd_run(d, d->before, from);
  d->fade = fmaxf(d->fade - d->fade_by, 0.0f);
  x[0] += (from[0] - x[0]) * d->fade;
  x[1] += (from[1] - x[1]) * d->fade;
}

static void mbd_process(void* p, float* left, float* right, int32_t frames) {
  multiband* d = (multiband*)p;
  float* io[2] = {left, right};
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) mbd_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      float even[2], odd[2];
      for (int k = 0; k < 2; ++k) {
        even[k] = mbd_half_run(&d->up[k][0], kMbdEven, io[k][i]);
        odd[k] = mbd_half_run(&d->up[k][1], kMbdOdd, io[k][i]);
      }
      mbd_fade(d, even);
      mbd_fade(d, odd);
      for (int k = 0; k < 2; ++k) {
        const float y = mbd_half_run(&d->down[k][0], kMbdEven, even[k]) +
                        mbd_half_run(&d->down[k][1], kMbdOdd, d->late[k]);
        d->late[k] = odd[k];
        io[k][i] = y * 0.5f * d->output;
      }
    }
    at += n;
  }
}

const le_inst_fx le_ifx_multiband = {
    .id = LE_INST_FX_MULTIBAND,
    .params = LE_IFX_MBD_PARAMS,
    .size = mbd_size,
    .def = mbd_default,
    .clamp = mbd_clamp,
    .init = mbd_init,
    .set_values = mbd_set_values,
    .reset = mbd_reset,
    .process = mbd_process,
};
