/*
 * instrument_fx_redux.c — Redux after an instrument (SEG-109,
 * LE_INST_FX_REDUX in instrument_fx.h): the sound read at a slower clock and
 * rounded to fewer bits. Each reading is held until the next, and the steps
 * between them are band-limited, so what aliases is the slower clock's and
 * not the engine's; in Eco they are bare. Low-passes before and after follow
 * the clock.
 */
#include "instrument_fx_dsp.h"

#define RDX_PI 3.14159265358979323846

/* The interpolator and the step: 16 phases a frame, read between phases. */
enum { RDX_PHASES = 16, RDX_ROWS = 20, RDX_TAPS = 63, RDX_STEP = 65, RDX_HALF = 496 };
enum { RDX_LINE = 64, RDX_RING = 128, RDX_LATE = 64, RDX_CENTRE = 32, RDX_SECTIONS = 8 };

/* How long after the last sound the clock stops, once nothing plays. */
enum { RDX_SILENT = 6400, RDX_QUIET = 64 };

typedef struct rdx_filter {
  float g, h[RDX_SECTIONS]; /* 1 / (1 + g (g + r)), times g */
} rdx_filter;

typedef struct rdx_channel {
  float line[2 * RDX_LINE]; /* what came in, twice over */
  float dry[RDX_LATE];
  float ring[RDX_RING];     /* the steps' corrections to come */
  float past[RDX_CENTRE];   /* what was held, for the steps to centre on */
  float before[RDX_SECTIONS][2], after[RDX_SECTIONS][2];
  float phase, jitter, held;
  float dc_in, dc_out;
  uint32_t seed;
} rdx_channel;

typedef struct redux {
  fx_glide v;
  float rate;
  float tick;  /* clock cycles a frame */
  float clock;
  float levels, gain, offset; /* the quantiser's */
  float law, law_top;         /* its curve's: A, and 1 + ln A */
  float dc_a, dc_b;
  rdx_filter before, after;
  rdx_channel ch[2];
  uint32_t at;
  int32_t silent, quiet; /* frames without sound in and out */
  /* a row per phase, one before and three past the frame, tap by tap */
  float read[RDX_ROWS][RDX_TAPS];
  float step[RDX_ROWS][RDX_STEP]; /* less the bare step */
} redux;

static size_t rdx_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(redux);
}

static float rdx_default(int32_t p) {
  switch (p) {
    case LE_IFX_RDX_ON:
    case LE_IFX_RDX_DRY_WET:
      return 1.0f;
    case LE_IFX_RDX_RATE:
      return 40000.0f;
    case LE_IFX_RDX_BITS:
      return 16.0f;
    default:
      return 0.0f;
  }
}

static float rdx_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_RDX_RATE:
      return fx_clamp(v, 20.0f, 40000.0f);
    case LE_IFX_RDX_BITS:
      return 1.0f + fx_choice(v - 1.0f, 15.0f);
    case LE_IFX_RDX_POST_OCTAVES:
      return fx_clamp(v, -4.0f, 4.0f);
    case LE_IFX_RDX_JITTER:
    case LE_IFX_RDX_SHAPE:
    case LE_IFX_RDX_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static int rdx_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_RDX_RATE:
    case LE_IFX_RDX_JITTER:
    case LE_IFX_RDX_SHAPE:
    case LE_IFX_RDX_POST_OCTAVES:
    case LE_IFX_RDX_DRY_WET:
      return 0;
    default:
      return 1;
  }
}

static int rdx_is(const redux* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* ---- the quantiser ---- */

/* ln(v), to a few parts in ten thousand. */
static float rdx_ln(float v) {
  union {
    float f;
    uint32_t i;
  } b = {v};
  const int32_t e = (int32_t)(b.i >> 23) - 127;
  b.i = (b.i & 0x007FFFFFu) | 0x3F800000u;
  const float u = b.f - 1.0f;
  return 0.6931472f *
         ((float)e + u * ((-0.038423624f * u + 0.3883265f) * u + 2.1196218f) / (u + 1.4695246f));
}

static float rdx_round(const redux* d, float v) {
  const float x = fx_clamp((v - d->offset) * d->levels, -d->levels, d->levels - 1.0f);
  return d->offset + roundf(x) / d->levels;
}

/* Evenly spaced levels, or with a shape levels that crowd round silence. */
static float rdx_quantise(const redux* d, float v) {
  if (d->v.now[LE_IFX_RDX_SHAPE] <= 0.0f) return d->gain * rdx_round(d, v);
  const float a = d->law, x = a * fabsf(v);
  const float bent = (x < 1.0f ? x : 1.0f + rdx_ln(x)) / d->law_top;
  const float q = rdx_round(d, copysignf(fminf(bent, 1.0f), v));
  const float y = d->law_top * fabsf(q);
  const float back = (y < 1.0f ? y : fx_exp2((y - 1.0f) * 1.442695f)) / a;
  return d->gain * copysignf(fminf(back, 1.0f), q);
}

/* ---- the low-passes ---- */

/* sixteenth order, the sharpest section first */
static const float kRdxWidth[RDX_SECTIONS] = {0.19603428f, 0.5805693f,  0.9427935f, 1.2687865f,
                                              1.5460207f,  1.7638425f, 1.9138807f, 1.9903694f};

static rdx_filter rdx_low_pass(const redux* d, float octaves) {
  float hz = d->v.now[LE_IFX_RDX_RATE] * 0.5f * fx_exp2(octaves);
  if (hz > 0.48f * d->rate) hz = 0.48f * d->rate;
  rdx_filter f = {.g = fx_tan_half(6.2831855f * hz / d->rate)};
  for (int k = 0; k < RDX_SECTIONS; ++k) {
    f.h[k] = f.g / (1.0f + f.g * (f.g + kRdxWidth[k]));
  }
  return f;
}

static float rdx_filter_run(const rdx_filter* f, float (*z)[2], float x) {
  for (int k = 0; k < RDX_SECTIONS; ++k) {
    const float e = x - z[k][1];
    const float band = f->h[k] * (e - (f->g + kRdxWidth[k]) * z[k][0]);
    const float low = f->h[k] * (f->g * e + z[k][0]);
    x = z[k][1] + low;
    z[k][0] += 2.0f * band;
    z[k][1] += 2.0f * low;
  }
  return x;
}

/* ---- the clock ---- */

static double rdx_bessel(double x) {
  double sum = 1.0, term = 1.0;
  for (int k = 1; k < 64 && term > 1e-17 * sum; ++k) {
    term *= (x * 0.5 / k) * (x * 0.5 / k);
    sum += term;
  }
  return sum;
}

/* A windowed sinc 62 frames long, as the interpolator takes it: every phase
 * adds up to 1; and its running sum, which is the band-limited step. */
static void rdx_tables(redux* d) {
  enum { POINTS = 2 * RDX_HALF + 1 };
  double s[POINTS], sum[RDX_PHASES] = {0.0}, step[POINTS];
  const double beta = 9.53315284, top = rdx_bessel(beta);
  for (int m = 0; m < POINTS; ++m) {
    const double at = (double)(m - RDX_HALF) / RDX_HALF;
    const double z = RDX_PI * (double)(m - RDX_HALF) / RDX_PHASES;
    s[m] = rdx_bessel(beta * sqrt(1.0 - at * at)) / top * (m == RDX_HALF ? 1.0 : le_sin(z) / z);
    if (m < POINTS - 1) sum[m % RDX_PHASES] += s[m];
  }
  step[RDX_HALF] = 0.5;
  for (int m = RDX_HALF + 1; m < POINTS; ++m) {
    step[m] = step[m - 1] + (s[m - 1] + s[m]) / (2 * RDX_PHASES);
    step[POINTS - 1 - m] = 1.0 - step[m];
  }
  for (int row = 0; row < RDX_ROWS; ++row) {
    for (int k = 0; k < RDX_STEP; ++k) {
      const int m = RDX_PHASES * (k - 1) + row - 1;
      if (k < RDX_TAPS) {
        d->read[row][k] =
            m < 0 || m >= POINTS - 1 ? 0.0f : (float)(s[m] / sum[m % RDX_PHASES]);
      }
      d->step[row][k] = (float)((m < 0          ? 0.0
                                 : m >= POINTS ? 1.0
                                               : step[m]) -
                                (k >= RDX_CENTRE ? 1.0 : 0.0));
    }
  }
}

/* The weights of four neighbouring rows, `u` past the second. */
static void rdx_weights(float u, float* c) {
  const float u2 = u * u, u3 = u2 * u;
  c[0] = -0.5f * u + u2 - 0.5f * u3;
  c[1] = 1.0f - 2.5f * u2 + 1.5f * u3;
  c[2] = 0.5f * u + 2.0f * u2 - 1.5f * u3;
  c[3] = -0.5f * u2 + 0.5f * u3;
}

/* -1..1 */
static float rdx_random(rdx_channel* c) {
  c->seed ^= c->seed << 13;
  c->seed ^= c->seed >> 17;
  c->seed ^= c->seed << 5;
  return (float)(c->seed >> 9) * 2.3841858e-7f - 1.0f;
}

/* Whether the clock ticks in the frame that ends at `phase`, and in `*ago`
 * how much of the frame has passed since. */
static int rdx_ticks(rdx_channel* c, float phase, float jitter, float* ago) {
  float from = c->phase;
  c->phase = phase;
  if (phase <= from) {
    from -= 1.0f;
    c->jitter = 0.0f;
    if (jitter > 0.0f) {
      const float a = rdx_random(c);
      c->jitter = jitter * 0.25f * (a + rdx_random(c));
    }
  }
  float at = c->jitter;
  if (phase < at) {
    at -= 1.0f;
  } else if (from >= at) {
    at += 1.0f;
  }
  if (!(from < at && at <= phase)) return 0;
  *ago = (phase - at) / (phase - from);
  return 1;
}

static float rdx_hold(redux* d, rdx_channel* c, float x, float phase) {
  const uint32_t at = d->at % RDX_LINE;
  float ago;
  const int ticks = rdx_ticks(c, phase, d->v.now[LE_IFX_RDX_JITTER], &ago);
  if (rdx_is(d, LE_IFX_RDX_ECO)) {
    if (ticks) {
      const float last = c->line[at + RDX_LINE - 1];
      c->held = rdx_quantise(d, ago * last + (1.0f - ago) * x);
    }
    c->line[at] = c->line[at + RDX_LINE] = x;
    return c->held;
  }
  float* ring = c->ring;
  if (ticks) {
    const float p = ago * (float)RDX_PHASES;
    const int row = (int)p;
    float w[4];
    rdx_weights(p - (float)row, w);
    const float(*r)[RDX_TAPS] = &d->read[row];
    const float* line = c->line + at + 1; /* 63 frames, up to the last one */
    float v = 0.0f;
    for (int k = 0; k < RDX_TAPS; ++k) {
      v += (w[0] * r[0][k] + w[1] * r[1][k] + w[2] * r[2][k] + w[3] * r[3][k]) * line[k];
    }
    const float next = rdx_quantise(d, v), by = next - c->held;
    c->held = next;
    if (by != 0.0f) {
      const float(*s)[RDX_STEP] = &d->step[row];
      for (int k = 0; k < RDX_STEP; ++k) {
        ring[(d->at + (uint32_t)k) % RDX_RING] +=
            by * (w[0] * s[0][k] + w[1] * s[1][k] + w[2] * s[2][k] + w[3] * s[3][k]);
      }
    }
  }
  c->line[at] = c->line[at + RDX_LINE] = x;
  const float y = ring[d->at % RDX_RING] + c->past[d->at % RDX_CENTRE];
  ring[d->at % RDX_RING] = 0.0f;
  c->past[d->at % RDX_CENTRE] = c->held;
  return y;
}

/* ---- the effect ---- */

static void rdx_coefficients(redux* d) {
  const float* v = d->v.now;
  /* through the setting's place in its range and back, as presets keep it */
  const float place = le_powf((v[LE_IFX_RDX_RATE] - 20.0f) / 39980.0f, 1.0f / 3.3333f);
  const float hz = 20.0f + 39980.0f * le_powf(place, 3.3333f);
  d->tick = fminf(hz, d->rate - 1.0f) / d->rate;
  d->levels = fx_exp2(v[LE_IFX_RDX_BITS] - 1.0f);
  d->offset = rdx_is(d, LE_IFX_RDX_DC_SHIFT) ? 0.5f / d->levels : 0.0f;
  d->gain = v[LE_IFX_RDX_BITS] < 2.0f   ? 0.50118583f
            : v[LE_IFX_RDX_BITS] < 3.0f ? 0.7079439f
                                        : 1.0f;
  d->law = fx_exp2(4.472784f * v[LE_IFX_RDX_SHAPE] * 1.442695f);
  d->law_top = rdx_ln(d->law) + 1.0f;
  d->before = rdx_low_pass(d, -0.06f);
  d->after = rdx_low_pass(d, v[LE_IFX_RDX_POST_OCTAVES]);
}

/* The clock starts with the next sound. */
static void rdx_stop(redux* d) {
  d->clock = 1.0f - d->tick;
  d->silent = d->quiet = 0;
  for (int k = 0; k < 2; ++k) {
    rdx_channel* c = &d->ch[k];
    memset(c->line, 0, sizeof(c->line));
    memset(c->ring, 0, sizeof(c->ring));
    memset(c->past, 0, sizeof(c->past));
    memset(c->before, 0, sizeof(c->before));
    memset(c->after, 0, sizeof(c->after));
    c->phase = c->jitter = c->held = 0.0f;
  }
}

static void rdx_init(void* p, int32_t sample_rate, const float* v) {
  redux* d = (redux*)p;
  d->rate = (float)sample_rate;
  const float g = fx_tan_half(6.2831855f * 5.0f / d->rate);
  d->dc_a = 1.0f / (1.0f + g);
  d->dc_b = (1.0f - g) / (1.0f + g);
  d->ch[0].seed = 0x2F6E2B1u;
  d->ch[1].seed = 0x9D2C5680u;
  rdx_tables(d);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_RDX_PARAMS);
  rdx_coefficients(d);
  rdx_stop(d);
}

static void rdx_set_values(void* p, const float* v) {
  redux* d = (redux*)p;
  const int before = rdx_is(d, LE_IFX_RDX_PRE), after = rdx_is(d, LE_IFX_RDX_POST);
  fx_glide_to(&d->v, v, rdx_jumps);
  rdx_coefficients(d);
  /* a filter switched on starts from silence */
  for (int k = 0; k < 2; ++k) {
    if (!before) memset(d->ch[k].before, 0, sizeof(d->ch[k].before));
    if (!after) memset(d->ch[k].after, 0, sizeof(d->ch[k].after));
  }
}

static int rdx_reset(void* p) {
  redux* d = (redux*)p;
  rdx_stop(d);
  for (int k = 0; k < 2; ++k) {
    d->ch[k].dc_in = d->ch[k].dc_out = 0.0f;
    memset(d->ch[k].dry, 0, sizeof(d->ch[k].dry));
  }
  return 1;
}

static float rdx_channel_run(redux* d, rdx_channel* c, float x, float phase) {
  const int eco = rdx_is(d, LE_IFX_RDX_ECO);
  float y = rdx_is(d, LE_IFX_RDX_PRE) ? rdx_filter_run(&d->before, c->before, x) : x;
  y = rdx_hold(d, c, y, phase);
  if (rdx_is(d, LE_IFX_RDX_POST)) y = rdx_filter_run(&d->after, c->after, y);
  const float out = (y - c->dc_in) * d->dc_a + c->dc_out * d->dc_b;
  c->dc_in = y;
  c->dc_out = out;
  const float late = c->dry[d->at % RDX_LATE];
  c->dry[d->at % RDX_LATE] = x;
  const float wet = d->v.now[LE_IFX_RDX_DRY_WET];
  return out * wet + (eco ? x : late) * (1.0f - wet);
}

static void rdx_process(void* p, float* left, float* right, int32_t frames) {
  redux* d = (redux*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) rdx_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      const int sounds = left[i] != 0.0f || right[i] != 0.0f;
      if (sounds && d->silent >= RDX_SILENT && d->quiet >= RDX_QUIET) rdx_stop(d);
      const float phase = d->clock;
      d->clock += d->tick;
      if (d->clock >= 1.0f) d->clock -= 1.0f;
      left[i] = rdx_channel_run(d, &d->ch[0], left[i], phase);
      right[i] = rdx_channel_run(d, &d->ch[1], right[i], phase);
      ++d->at;
      const int plays = fabsf(left[i]) > 1.0e-7f || fabsf(right[i]) > 1.0e-7f;
      d->silent = sounds ? 0 : d->silent < RDX_SILENT ? d->silent + 1 : RDX_SILENT;
      d->quiet = plays ? 0 : d->quiet < RDX_QUIET ? d->quiet + 1 : RDX_QUIET;
    }
    at += n;
  }
}

const le_inst_fx le_ifx_redux = {
    .id = LE_INST_FX_REDUX,
    .params = LE_IFX_RDX_PARAMS,
    .size = rdx_size,
    .def = rdx_default,
    .clamp = rdx_clamp,
    .init = rdx_init,
    .set_values = rdx_set_values,
    .reset = rdx_reset,
    .process = rdx_process,
};
