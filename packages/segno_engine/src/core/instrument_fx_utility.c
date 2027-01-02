/*
 * instrument_fx_utility.c — Utility after an instrument (SEG-109,
 * LE_INST_FX_UTILITY in instrument_fx.h): which channels play, how wide, how
 * loud and where, the low end in mono, and a filter for what does not move.
 */
#include "instrument_fx_dsp.h"

enum { UTL_LEFT = 0, UTL_STEREO, UTL_RIGHT, UTL_SWAP };

/* The third-order filter that takes the low end apart. */
typedef struct utl_split {
  float p, s1, s2;
} utl_split;

typedef struct utility {
  fx_glide v;
  float fs;
  float near, across; /* what each channel keeps of itself and takes of the other */
  float gain[2];
  float sign[2];
  float bass_g;
  utl_split split[2]; /* of the middle and the sides */
  float dc_g, dc_old;
  float dc[2][4];
} utility;

static size_t utl_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(utility);
}

static float utl_default(int32_t p) {
  switch (p) {
    case LE_IFX_UTL_ON:
    case LE_IFX_UTL_CHANNELS:
    case LE_IFX_UTL_WIDTH:
    case LE_IFX_UTL_MID_SIDE:
    case LE_IFX_UTL_GAIN:
      return 1.0f;
    case LE_IFX_UTL_BASS_FREQ:
      return 120.0f;
    default:
      return 0.0f;
  }
}

static float utl_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_UTL_CHANNELS:
      return fx_choice(v, 3.0f);
    case LE_IFX_UTL_WIDTH:
      return fx_clamp(v, 0.0f, 4.0f);
    case LE_IFX_UTL_MID_SIDE:
      return fx_clamp(v, 0.0f, 2.0f);
    case LE_IFX_UTL_BASS_FREQ:
      return fx_clamp(v, 50.0f, 500.0f);
    case LE_IFX_UTL_BALANCE:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_UTL_GAIN:
      return fx_clamp(v, 0.0f, 56.2341309f);
    case LE_IFX_UTL_OLD_GAIN:
      return fx_clamp(v, -35.0f, 35.0f);
    default:
      return fx_switch(v);
  }
}

static int utl_jumps(int32_t p) {
  return p != LE_IFX_UTL_WIDTH && p != LE_IFX_UTL_MID_SIDE && p != LE_IFX_UTL_BASS_FREQ &&
         p != LE_IFX_UTL_BALANCE && p != LE_IFX_UTL_GAIN && p != LE_IFX_UTL_OLD_GAIN;
}

static int utl_is(const utility* u, int32_t p) { return u->v.now[p] >= 0.5f; }

/* Older versions balance and widen by laws of their own, and invert what
 * comes out instead of what goes in. */
static void utl_old_gains(utility* u) {
  const float* v = u->v.now;
  const float wide = 0.5f - 0.5f * v[LE_IFX_UTL_MID_SIDE];
  const double turn = ((double)v[LE_IFX_UTL_BALANCE] + 1.0) * 0.78539816339744831;
  const float gain = le_exp10f(v[LE_IFX_UTL_OLD_GAIN] * 0.05f);
  u->near = 1.0f - fabsf(wide);
  u->across = wide;
  const float left = (float)(1.4142135623730951 * le_cos(turn));
  const float right = (float)(1.4142135623730951 * le_sin(turn));
  u->gain[0] = gain * (left > 1e-5f ? left : 1e-5f);
  u->gain[1] = gain * (right > 1e-5f ? right : 1e-5f);
}

static void utl_coefficients(utility* u) {
  const float* v = u->v.now;
  u->sign[0] = utl_is(u, LE_IFX_UTL_INVERT_LEFT) ? -1.0f : 1.0f;
  u->sign[1] = utl_is(u, LE_IFX_UTL_INVERT_RIGHT) ? -1.0f : 1.0f;
  if (utl_is(u, LE_IFX_UTL_OLD)) {
    utl_old_gains(u);
    return;
  }
  float mid = 1.0f, side = v[LE_IFX_UTL_WIDTH];
  if (utl_is(u, LE_IFX_UTL_MID_SIDE_ON)) {
    mid = fminf(2.0f - v[LE_IFX_UTL_MID_SIDE], 1.0f);
    side = fminf(v[LE_IFX_UTL_MID_SIDE], 1.0f);
  }
  if (utl_is(u, LE_IFX_UTL_MONO)) {
    mid = 1.0f;
    side = 0.0f;
  }
  u->near = (mid + side) * 0.5f;
  u->across = (mid - side) * 0.5f;
  const float turn = 0.7853981634f, unity = fx_sin(turn);
  const float balance = v[LE_IFX_UTL_BALANCE];
  u->gain[0] = v[LE_IFX_UTL_GAIN] * fx_sin((1.0f - balance) * turn) / unity;
  u->gain[1] = v[LE_IFX_UTL_GAIN] * fx_sin((1.0f + balance) * turn) / unity;
  u->bass_g = fx_tan_half(6.2831855f * v[LE_IFX_UTL_BASS_FREQ] / u->fs);
}

static void utl_init(void* d, int32_t sample_rate, const float* v) {
  utility* u = (utility*)d;
  u->fs = (float)sample_rate;
  u->dc_g = fx_tan_half(31.415926f / u->fs);
  u->dc_old = le_powf(0.999f, 44100.0f / u->fs);
  fx_glide_init(&u->v, sample_rate, v, LE_IFX_UTL_PARAMS);
  utl_coefficients(u);
}

static int utl_splits(const float* v) {
  return v[LE_IFX_UTL_BASS_MONO] >= 0.5f || v[LE_IFX_UTL_BASS_HEAR] >= 0.5f;
}

static void utl_set_values(void* d, const float* v) {
  utility* u = (utility*)d;
  const float* now = u->v.now;
  if ((utl_splits(v) && !utl_splits(now)) || now[LE_IFX_UTL_BASS_HEAR] != v[LE_IFX_UTL_BASS_HEAR]) {
    memset(u->split, 0, sizeof(u->split));
  }
  if (now[LE_IFX_UTL_DC] != v[LE_IFX_UTL_DC] || now[LE_IFX_UTL_OLD] != v[LE_IFX_UTL_OLD]) {
    memset(u->dc, 0, sizeof(u->dc));
  }
  fx_glide_to(&u->v, v, utl_jumps);
  utl_coefficients(u);
}

static int utl_reset(void* d) {
  utility* u = (utility*)d;
  memset(u->split, 0, sizeof(u->split));
  memset(u->dc, 0, sizeof(u->dc));
  return 1;
}

/* What of `x` is above the corner, or below it. */
static float utl_split_run(utl_split* z, float g, float x, int above) {
  const float v = (x - z->p) * g / (1.0f + g);
  const float lo = z->p + v;
  z->p += 2.0f * v;
  const float y = above ? x - lo : lo;
  const float c = 1.0f / (1.0f + g * (g + 1.0f));
  const float e = y - z->s2;
  const float d1 = g * c * (e - (g + 1.0f) * z->s1);
  const float d2 = g * c * (z->s1 + g * e);
  const float band = z->s1 + d1, low = z->s2 + d2;
  z->s1 += 2.0f * d1;
  z->s2 += 2.0f * d2;
  return above ? y - band - low : low;
}

static void utl_bass(utility* u, float* left, float* right, int32_t n) {
  const int mono = utl_is(u, LE_IFX_UTL_BASS_MONO), hear = utl_is(u, LE_IFX_UTL_BASS_HEAR);
  const float g = u->bass_g;
  for (int32_t i = 0; i < n; ++i) {
    float mid = (left[i] + right[i]) * 0.5f, side = (left[i] - right[i]) * 0.5f;
    if (hear) mid = utl_split_run(&u->split[0], g, mid, 0);
    side = hear && mono ? 0.0f : utl_split_run(&u->split[1], g, side, !hear);
    left[i] = mid + side;
    right[i] = mid - side;
  }
}

static void utl_dc(utility* u, int c, float* x, int32_t n) {
  float* z = u->dc[c];
  if (utl_is(u, LE_IFX_UTL_OLD)) {
    for (int32_t i = 0; i < n; ++i) {
      const float a = x[i] - z[0] + u->dc_old * z[1];
      z[0] = x[i];
      const float y = a - z[1] + u->dc_old * z[2];
      z[1] = a;
      z[2] = y;
      x[i] = y;
    }
    return;
  }
  const float g = u->dc_g, k = g / (1.0f + g * (g + 2.0f));
  for (int32_t i = 0; i < n; ++i) {
    const float e = x[i] - z[1];
    const float d1 = k * (e - (g + 2.0f) * z[0]);
    const float d2 = k * (z[0] + g * e);
    x[i] = x[i] - 2.0f * (z[0] + d1) - (z[1] + d2);
    z[0] += 2.0f * d1;
    z[1] += 2.0f * d2;
  }
}

static void utl_run(utility* u, float* left, float* right, int32_t n) {
  if (utl_is(u, LE_IFX_UTL_MUTE)) {
    memset(left, 0, sizeof(float) * (size_t)n);
    memset(right, 0, sizeof(float) * (size_t)n);
    return;
  }
  const int old = utl_is(u, LE_IFX_UTL_OLD);
  const int channels = (int)u->v.now[LE_IFX_UTL_CHANNELS];
  const float in_left = old ? 1.0f : u->sign[0], in_right = old ? 1.0f : u->sign[1];
  for (int32_t i = 0; i < n; ++i) {
    const float l = left[i] * in_left, r = right[i] * in_right;
    left[i] = channels == UTL_RIGHT || channels == UTL_SWAP ? r : l;
    right[i] = channels == UTL_LEFT || channels == UTL_SWAP ? l : r;
  }
  if (channels == UTL_STEREO || channels == UTL_SWAP) {
    for (int32_t i = 0; i < n; ++i) {
      const float l = left[i], r = right[i];
      left[i] = u->near * l + u->across * r;
      right[i] = u->near * r + u->across * l;
    }
    if (!old && utl_splits(u->v.now)) utl_bass(u, left, right, n);
  }
  const float out_left = u->gain[0] * (old ? u->sign[0] : 1.0f);
  const float out_right = u->gain[1] * (old ? u->sign[1] : 1.0f);
  for (int32_t i = 0; i < n; ++i) {
    left[i] *= out_left;
    right[i] *= out_right;
  }
  if (utl_is(u, LE_IFX_UTL_DC)) {
    utl_dc(u, 0, left, n);
    utl_dc(u, 1, right, n);
  }
}

static void utl_process(void* d, float* left, float* right, int32_t frames) {
  utility* u = (utility*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&u->v, frames - at, &moved);
    if (moved) utl_coefficients(u);
    utl_run(u, left + at, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_utility = {
    .id = LE_INST_FX_UTILITY,
    .params = LE_IFX_UTL_PARAMS,
    .size = utl_size,
    .def = utl_default,
    .clamp = utl_clamp,
    .init = utl_init,
    .set_values = utl_set_values,
    .reset = utl_reset,
    .rests = fx_rests_at_once,
    .process = utl_process,
};
