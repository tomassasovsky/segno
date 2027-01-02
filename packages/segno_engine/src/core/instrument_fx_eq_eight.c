/*
 * instrument_fx_eq_eight.c — EQ Eight after an instrument (SEG-109,
 * LE_INST_FX_EQ_EIGHT in instrument_fx.h): eight bands in series, each a cut,
 * a shelf, a bell or a notch, on left and right together, on each of them or
 * on the middle and the sides, at the rate or at twice the rate.
 */
#include "engine_fx_simd.h"
#include "instrument_fx_dsp.h"

#define EQ8_BANDS 8
#define EQ8_STAGES 4 /* of the steepest band */
#define EQ8_CHUNK 64
#define EQ8_DELAY 32 /* frames the down filter looks back, a power of two */

enum {
  EQ8_CUT_LOW_48 = 0,
  EQ8_CUT_LOW,
  EQ8_LOW_SHELF,
  EQ8_BELL,
  EQ8_NOTCH,
  EQ8_HIGH_SHELF,
  EQ8_CUT_HIGH,
  EQ8_CUT_HIGH_48
};

/* The half-band filter that takes twice the rate down: its odd taps, from
 * the ends in. The middle one is a half and the other even ones are 0. */
static const float kDown[EQ8_DELAY / 2] = {
    -3.09420393e-05f, 0.00010953375f,  -0.000278983265f, 0.000597949955f,
    -0.00114537228f,  0.00202308758f,  -0.00335934525f,  0.00531549891f,
    -0.00810075365f,  0.0120056178f,   -0.017479416f,    0.0253209528f,
    -0.0372071452f,   0.0575011931f,   -0.102299675f,    0.317023695f,
};

/* The all-pass pairs older versions change the rate with. */
static const float kOldEven[2] = {0.12073212f, 0.66320205f};
static const float kOldOdd[2] = {0.39036217f, 0.8907868f};

/* A trapezoidal state-variable filter: how its two integrators move, and
 * what it mixes of the input and of each. */
typedef struct eq8_filter {
  float c1, c2, c3, c4;
  float in, dry, band, low;
} eq8_filter;

typedef struct eq8_state {
  float s1, s2, up;
} eq8_state;

typedef struct eq8_allpass {
  float x[2], y[2];
} eq8_allpass;

typedef struct eq8_band {
  int stages; /* 0: off */
  eq8_filter filter[EQ8_STAGES];
} eq8_band;

typedef struct eq_eight {
  fx_glide v;
  float fs;       /* the rate the filters run at */
  float rate;     /* the engine's */
  int doubled, old;
  float gain;
  eq8_band band[2][EQ8_BANDS]; /* of each channel */
  eq8_state state[2][EQ8_BANDS][EQ8_STAGES];
  float first[2][EQ8_DELAY], second[2][EQ8_DELAY]; /* what the filters gave */
  int32_t at;
  eq8_allpass up[2][2], down[2][2];
  float late[2];
} eq_eight;

static size_t eq8_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(eq_eight);
}

/* A band's setting: 0..4 of LE_IFX_EQ8_BAND_*, -1 for what is no band's. */
static int32_t eq8_band_setting(int32_t p) {
  return p < LE_IFX_EQ8_BANDS ? -1 : (p - LE_IFX_EQ8_BANDS) % LE_IFX_EQ8_BAND_PARAMS;
}

static float eq8_default(int32_t p) {
  static const float hz[EQ8_BANDS] = {30, 200, 1000, 5000, 100, 10000, 5000, 18000};
  static const float type[EQ8_BANDS] = {2, 3, 3, 5, 3, 3, 3, 6};
  const int32_t b = p < LE_IFX_EQ8_BANDS
                        ? 0
                        : (p - LE_IFX_EQ8_BANDS) / (2 * LE_IFX_EQ8_BAND_PARAMS);
  switch (eq8_band_setting(p)) {
    case LE_IFX_EQ8_BAND_ON:
      return b < 4 ? 1.0f : 0.0f;
    case LE_IFX_EQ8_BAND_TYPE:
      return type[b];
    case LE_IFX_EQ8_BAND_FREQ:
      return hz[b];
    case LE_IFX_EQ8_BAND_GAIN:
      return 0.0f;
    case LE_IFX_EQ8_BAND_Q:
      return 0.70710677f;
    default:
      break;
  }
  switch (p) {
    case LE_IFX_EQ8_ON:
    case LE_IFX_EQ8_SCALE:
    case LE_IFX_EQ8_ADAPTIVE:
      return 1.0f;
    case LE_IFX_EQ8_ADAPTIVE_FACTOR:
      return 1.12f;
    default:
      return 0.0f;
  }
}

static float eq8_clamp(int32_t p, float v) {
  switch (eq8_band_setting(p)) {
    case LE_IFX_EQ8_BAND_ON:
      return fx_switch(v);
    case LE_IFX_EQ8_BAND_TYPE:
      return fx_choice(v, 7.0f);
    case LE_IFX_EQ8_BAND_FREQ:
      return fx_clamp(v, 10.0f, 22000.0f);
    case LE_IFX_EQ8_BAND_GAIN:
      return fx_clamp(v, -15.0f, 15.0f);
    case LE_IFX_EQ8_BAND_Q:
      return fx_clamp(v, 0.1f, 18.0f);
    default:
      break;
  }
  switch (p) {
    case LE_IFX_EQ8_CHANNELS:
      return fx_choice(v, 2.0f);
    case LE_IFX_EQ8_GAIN:
      return fx_clamp(v, -12.0f, 12.0f);
    case LE_IFX_EQ8_SCALE:
      return fx_clamp(v, -2.0f, 2.0f);
    case LE_IFX_EQ8_ADAPTIVE_FACTOR:
      return fx_clamp(v, 0.5f, 2.0f);
    default:
      return fx_switch(v);
  }
}

static int eq8_jumps(int32_t p) {
  const int32_t s = eq8_band_setting(p);
  if (s >= 0) return s == LE_IFX_EQ8_BAND_ON || s == LE_IFX_EQ8_BAND_TYPE;
  return p != LE_IFX_EQ8_GAIN && p != LE_IFX_EQ8_SCALE && p != LE_IFX_EQ8_ADAPTIVE_FACTOR;
}

static eq8_filter eq8_section(int type, float w, float q, float db) {
  const float a = le_exp10f(db * 0.025f);
  float g = le_tanf(w);
  float k = 1.0f / q;
  eq8_filter f = {.in = 1.0f, .dry = 1.0f};
  switch (type) {
    case EQ8_CUT_HIGH:
    case EQ8_CUT_HIGH_48:
      f.dry = 0.0f;
      f.low = 1.0f;
      break;
    case EQ8_CUT_LOW:
    case EQ8_CUT_LOW_48:
      f.band = -k;
      f.low = -1.0f;
      break;
    case EQ8_NOTCH:
      f.band = -k;
      break;
    case EQ8_LOW_SHELF:
      g /= sqrtf(a);
      f.in = a - 1.0f;
      f.band = k;
      f.low = a + 1.0f;
      break;
    case EQ8_HIGH_SHELF:
      g *= sqrtf(a);
      f.in = a - 1.0f;
      f.dry = a * a;
      f.band = -a * k;
      f.low = -(a + 1.0f);
      break;
    default:
      k /= a;
      f.in = k * (a * a - 1.0f);
      f.band = 1.0f;
      break;
  }
  const float h = g / (1.0f + g * (g + k));
  f.c1 = -2.0f * h * (g + k);
  f.c2 = h;
  f.c3 = 2.0f * h;
  f.c4 = g * h;
  return f;
}

/* How far a band's gain narrows it: 1 at 6 dB. */
static float eq8_narrow(const float* v, float db, int adaptive) {
  return adaptive ? le_powf(v[LE_IFX_EQ8_ADAPTIVE_FACTOR], fabsf(db) - 6.0f) : 1.0f;
}

static void eq8_band_set(const eq_eight* e, eq8_band* band, const float* b) {
  static const float kCut[EQ8_STAGES] = {1.9615705f, 1.6629392f, 1.1111404f, 0.39018047f};
  const float* v = e->v.now;
  const int type = (int)b[LE_IFX_EQ8_BAND_TYPE];
  const float set_q = b[LE_IFX_EQ8_BAND_Q];
  band->stages = 0;
  if (b[LE_IFX_EQ8_BAND_ON] < 0.5f) return;
  float w = b[LE_IFX_EQ8_BAND_FREQ] * 3.1415927f * (1.0f / e->fs);
  if (w > 1.5676547f) w = 1.5676547f;
  if (type == EQ8_CUT_LOW_48 || type == EQ8_CUT_HIGH_48) {
    const float r =
        (le_log10f(set_q * 1.4142135f) / 2.3335f + 0.70710677f) * 1.4142135f;
    band->stages = EQ8_STAGES;
    for (int s = 0; s < EQ8_STAGES; ++s) band->filter[s] = eq8_section(type, w, r / kCut[s], 0.0f);
    return;
  }
  band->stages = 1;
  float q = set_q, db = 0.0f;
  const int adaptive = v[LE_IFX_EQ8_ADAPTIVE] >= 0.5f;
  if (type == EQ8_BELL) {
    db = b[LE_IFX_EQ8_BAND_GAIN] * v[LE_IFX_EQ8_SCALE];
    q = fminf(set_q * eq8_narrow(v, db, adaptive), 50.0f);
  } else if (type == EQ8_LOW_SHELF || type == EQ8_HIGH_SHELF) {
    const int narrows = adaptive && v[LE_IFX_EQ8_ADAPTIVE_SHELVES] >= 0.5f;
    if (e->old) {
      db = b[LE_IFX_EQ8_BAND_GAIN] * fx_clamp(v[LE_IFX_EQ8_SCALE], -1.0f, 1.0f);
      q = fminf(set_q * eq8_narrow(v, db, narrows), 12.0f) * 0.25f;
    } else {
      db = b[LE_IFX_EQ8_BAND_GAIN] * v[LE_IFX_EQ8_SCALE];
      q = le_log10f(set_q + 0.29289323f) + 1.0f - 0.29289323f;
      q = fminf(q * eq8_narrow(v, db, narrows), 2.5f);
    }
  }
  band->filter[0] = eq8_section(type, w, q, db);
}

static void eq8_coefficients(eq_eight* e) {
  const float* v = e->v.now;
  const int mid_side = v[LE_IFX_EQ8_CHANNELS] == 2.0f;
  e->old = v[LE_IFX_EQ8_OLD_SHELVES] >= 0.5f;
  e->doubled = v[LE_IFX_EQ8_OVERSAMPLE] >= 0.5f && e->rate < 88200.0f;
  e->fs = e->doubled ? 2.0f * e->rate : e->rate;
  e->gain = le_exp10f(v[LE_IFX_EQ8_GAIN] * 0.05f) * (mid_side ? 0.5f : 1.0f);
  for (int b = 0; b < EQ8_BANDS; ++b) {
    const float* set = v + LE_IFX_EQ8_BANDS + b * 2 * LE_IFX_EQ8_BAND_PARAMS;
    eq8_band_set(e, &e->band[0][b], set);
    if (v[LE_IFX_EQ8_CHANNELS] == 0.0f) {
      e->band[1][b] = e->band[0][b];
    } else {
      eq8_band_set(e, &e->band[1][b], set + LE_IFX_EQ8_BAND_PARAMS);
    }
  }
}

static void eq8_init(void* d, int32_t sample_rate, const float* v) {
  eq_eight* e = (eq_eight*)d;
  e->rate = (float)sample_rate;
  fx_glide_init(&e->v, sample_rate, v, LE_IFX_EQ8_PARAMS);
  eq8_coefficients(e);
}

static int eq8_reset(void* d) {
  eq_eight* e = (eq_eight*)d;
  memset(e->state, 0, sizeof(e->state));
  memset(e->first, 0, sizeof(e->first));
  memset(e->second, 0, sizeof(e->second));
  memset(e->up, 0, sizeof(e->up));
  memset(e->down, 0, sizeof(e->down));
  memset(e->late, 0, sizeof(e->late));
  return 1;
}

/* A band turned on or given another type starts from silence, and so does
 * all of it at another rate or on other channels. */
static void eq8_set_values(void* d, const float* v) {
  eq_eight* e = (eq_eight*)d;
  const int doubled = e->doubled, old = e->old;
  const float channels = e->v.now[LE_IFX_EQ8_CHANNELS];
  for (int p = LE_IFX_EQ8_BANDS; p < LE_IFX_EQ8_PARAMS; ++p) {
    if (!eq8_jumps(p) || e->v.now[p] == v[p]) continue;
    const int at = (p - LE_IFX_EQ8_BANDS) / LE_IFX_EQ8_BAND_PARAMS;
    memset(e->state[at & 1][at >> 1], 0, sizeof(e->state[0][0]));
    if ((at & 1) == 0) memset(e->state[1][at >> 1], 0, sizeof(e->state[0][0]));
  }
  fx_glide_to(&e->v, v, eq8_jumps);
  eq8_coefficients(e);
  if (doubled != e->doubled || old != e->old || channels != e->v.now[LE_IFX_EQ8_CHANNELS]) {
    eq8_reset(e);
  }
}

static void eq8_filter_run(const eq8_filter* f, eq8_state* z, float* x, int32_t n) {
  float s1 = z->s1, s2 = z->s2, up = z->up;
  for (int32_t i = 0; i < n; ++i) {
    const float u = f->in * x[i];
    const float e = u + (up - (s2 + s2));
    const float n2 = f->c4 * e + s2 + f->c3 * s1;
    const float n1 = f->c2 * e + s1 + f->c1 * s1;
    s1 = n1;
    s2 = n2;
    up = u;
    x[i] = f->dry * x[i] + f->band * n1 + f->low * n2;
  }
  z->s1 = s1;
  z->s2 = s2;
  z->up = up;
}

/* The filters a channel's sound goes through, in order. */
typedef struct eq8_chain {
  const eq8_filter* f[EQ8_BANDS * EQ8_STAGES];
  eq8_state* z[EQ8_BANDS * EQ8_STAGES];
  int32_t n;
} eq8_chain;

static eq8_chain eq8_chain_of(eq_eight* e, int c) {
  eq8_chain k;
  k.n = 0;
  for (int b = 0; b < EQ8_BANDS; ++b) {
    const eq8_band* band = &e->band[c][b];
    for (int s = 0; s < band->stages; ++s) {
      k.f[k.n] = &band->filter[s];
      k.z[k.n++] = &e->state[c][b][s];
    }
  }
  return k;
}

/* eq8_filter_run on two filters of each channel at once: the second of each
 * a frame behind the first, whose sound it takes. */
static void eq8_two_run(const eq8_filter* const f[4], eq8_state* const z[4], float* l, float* r,
                        int32_t n) {
  /* the first filters' first frame, then both, then the second's last */
  eq8_filter_run(f[0], z[0], l, 1);
  eq8_filter_run(f[1], z[1], r, 1);
  if (n > 1) {
#define EQ8_FOUR(name) {f[0]->name, f[1]->name, f[2]->name, f[3]->name}
    const le_f4 c1 = EQ8_FOUR(c1), c2 = EQ8_FOUR(c2), c3 = EQ8_FOUR(c3), c4 = EQ8_FOUR(c4);
    const le_f4 in = EQ8_FOUR(in), dry = EQ8_FOUR(dry), band = EQ8_FOUR(band), low = EQ8_FOUR(low);
#undef EQ8_FOUR
    le_f4 s1 = {z[0]->s1, z[1]->s1, z[2]->s1, z[3]->s1};
    le_f4 s2 = {z[0]->s2, z[1]->s2, z[2]->s2, z[3]->s2};
    le_f4 up = {z[0]->up, z[1]->up, z[2]->up, z[3]->up};
    le_f4 x = {0.0f, 0.0f, l[0], r[0]};
    for (int32_t i = 1; i < n; ++i) {
      x[0] = l[i];
      x[1] = r[i];
      const le_f4 u = in * x;
      const le_f4 e = u + (up - (s2 + s2));
      const le_f4 n2 = c4 * e + s2 + c3 * s1;
      const le_f4 n1 = c2 * e + s1 + c1 * s1;
      s1 = n1;
      s2 = n2;
      up = u;
      const le_f4 y = dry * x + band * n1 + low * n2;
      l[i - 1] = y[2];
      r[i - 1] = y[3];
      x = le_f4_low_twice(y);
    }
    for (int k = 0; k < 4; ++k) *z[k] = (eq8_state){.s1 = s1[k], .s2 = s2[k], .up = up[k]};
    l[n - 1] = x[2];
    r[n - 1] = x[3];
  }
  eq8_filter_run(f[2], z[2], l + n - 1, 1);
  eq8_filter_run(f[3], z[3], r + n - 1, 1);
}

static void eq8_bands(eq_eight* e, float* l, float* r, int32_t n) {
  const eq8_chain a = eq8_chain_of(e, 0), b = eq8_chain_of(e, 1);
  int32_t s = 0;
  for (; s + 2 <= a.n && s + 2 <= b.n; s += 2) {
    const eq8_filter* const f[4] = {a.f[s], b.f[s], a.f[s + 1], b.f[s + 1]};
    eq8_state* const z[4] = {a.z[s], b.z[s], a.z[s + 1], b.z[s + 1]};
    eq8_two_run(f, z, l, r, n);
  }
  for (int32_t k = s; k < a.n; ++k) eq8_filter_run(a.f[k], a.z[k], l, n);
  for (int32_t k = s; k < b.n; ++k) eq8_filter_run(b.f[k], b.z[k], r, n);
}

static float eq8_allpass_run(eq8_allpass* z, const float a[2], float x) {
  for (int s = 0; s < 2; ++s) {
    const float y = z->x[s] + a[s] * (x - z->y[s]);
    z->x[s] = x;
    z->y[s] = y;
    x = y;
  }
  return x;
}

/* One frame as two. */
static void eq8_double(eq_eight* e, int c, const float* x, float* v, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    v[2 * i] = e->old ? eq8_allpass_run(&e->up[c][0], kOldEven, x[i]) : 2.0f * x[i];
    v[2 * i + 1] = e->old ? eq8_allpass_run(&e->up[c][1], kOldOdd, x[i]) : 0.0f;
  }
}

/* And two as one, on up to EQ8_CHUNK frames from `at`. */
static void eq8_halve(eq_eight* e, int c, const float* v, float* x, int32_t n, int32_t at) {
  if (e->old) {
    for (int32_t i = 0; i < n; ++i) {
      x[i] = 0.5f * (eq8_allpass_run(&e->down[c][0], kOldEven, v[2 * i]) +
                     eq8_allpass_run(&e->down[c][1], kOldOdd, e->late[c]));
      e->late[c] = v[2 * i + 1];
    }
    return;
  }
  const int32_t mask = EQ8_DELAY - 1;
  for (int32_t i = 0; i < n; ++i, at = (at + 1) & mask) {
    const float* b = e->second[c];
    /* the second of each pair, EQ8_DELAY of them, before this frame's */
    float y = 0.0f;
    for (int32_t j = 0; j < EQ8_DELAY / 2; ++j) {
      y += kDown[j] * (b[(at - 1 - j) & mask] + b[(at + j) & mask]);
    }
    e->first[c][at] = v[2 * i];
    x[i] = 0.5f * e->first[c][(at - EQ8_DELAY / 2) & mask] + y;
    e->second[c][at] = v[2 * i + 1];
  }
}

static void eq8_run(eq_eight* e, float* left, float* right, int32_t n) {
  const int mid_side = e->v.now[LE_IFX_EQ8_CHANNELS] == 2.0f;
  if (mid_side) {
    for (int32_t i = 0; i < n; ++i) {
      const float mid = left[i] + right[i];
      right[i] = left[i] - right[i];
      left[i] = mid;
    }
  }
  if (e->doubled) {
    float l[2 * EQ8_CHUNK], r[2 * EQ8_CHUNK];
    eq8_double(e, 0, left, l, n);
    eq8_double(e, 1, right, r, n);
    eq8_bands(e, l, r, 2 * n);
    eq8_halve(e, 0, l, left, n, e->at);
    eq8_halve(e, 1, r, right, n, e->at);
    e->at = (e->at + n) & (EQ8_DELAY - 1);
  } else {
    eq8_bands(e, left, right, n);
  }
  for (int32_t i = 0; i < n; ++i) {
    const float l = left[i] * e->gain, r = right[i] * e->gain;
    left[i] = mid_side ? l + r : l;
    right[i] = mid_side ? l - r : r;
  }
}

static void eq8_process(void* d, float* left, float* right, int32_t frames) {
  eq_eight* e = (eq_eight*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t rest = frames - at < EQ8_CHUNK ? frames - at : EQ8_CHUNK;
    const int32_t n = fx_glide_run(&e->v, rest, &moved);
    if (moved) eq8_coefficients(e);
    eq8_run(e, left + at, right + at, n);
    at += n;
  }
}

static int32_t eq8_latency(int32_t sample_rate, const float* v) {
  return v[LE_IFX_EQ8_OVERSAMPLE] != 0.0f && sample_rate < 88200 ? EQ8_DELAY / 2 : 0;
}

const le_inst_fx le_ifx_eq_eight = {
    .id = LE_INST_FX_EQ_EIGHT,
    .params = LE_IFX_EQ8_PARAMS,
    .size = eq8_size,
    .def = eq8_default,
    .clamp = eq8_clamp,
    .init = eq8_init,
    .set_values = eq8_set_values,
    .reset = eq8_reset,
    .rests = fx_rests_at_once,
    .process = eq8_process,
    .latency = eq8_latency,
};
