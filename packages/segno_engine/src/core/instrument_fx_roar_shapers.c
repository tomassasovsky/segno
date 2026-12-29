/*
 * instrument_fx_roar_shapers.c — the twelve curves of Roar
 * (instrument_fx_roar.h, SEG-109). Each is driven and turned down by its
 * amount; what it adds below hearing is taken out after it.
 */
#include "instrument_fx_roar.h"

#define STILL_START (1 << 30)

static float ln(float x) { return 0.6931472f * fx_log2(x); }

/* ---- a diode clipper ---- */

/* Two diodes across a capacitor of 33 nF, behind 1 kOhm: `c` holds its charge
 * and the last voltages of both sides, solved together. */
static void diode(roar_shaper* s, float x[2]) {
  const float k = 3.3e-5f * s->rate * (float)s->times;
  const float leak = 1.0e-12f, volt = 0.025f;
  float was[2], v[2];
  for (int i = 0; i < 2; ++i) v[i] = s->circuit[i][1];
  for (int n = 0, moving = 1; n < 10 && moving; ++n) {
    moving = 0;
    for (int i = 0; i < 2; ++i) {
      was[i] = v[i];
      const float e = fx_exp2(1.442695f * v[i] / volt), back = 1.0f / e;
      const float f = s->circuit[i][0] + x[i] - (1.0f + 2.0f * k) * v[i] - leak * (e - back);
      const float slope = -(1.0f + 2.0f * k) - leak / volt * (e + back);
      v[i] = fx_clamp(v[i] - f / slope, -0.7625831f, 0.7625831f);
      moving |= fabsf(v[i] - was[i]) > 0.001f * fabsf(was[i]) + 1.0e-6f;
    }
  }
  for (int i = 0; i < 2; ++i) {
    s->circuit[i][0] = 4.0f * k * v[i] - s->circuit[i][0];
    s->circuit[i][1] = v[i];
    x[i] = v[i];
  }
}

/* ---- a tube stage ---- */

/* ln(1 + e^z) */
static float knee(float z) { return fmaxf(z, 0.0f) + ln(1.0f + fx_exp2(-1.442695f * fabsf(z))); }
static float knee_slope(float z) { return 1.0f / (1.0f + fx_exp2(-1.442695f * z)); }

/* What flows into the grid, and to the plate, at `v`: the grid's voltage and
 * the plate's, against the cathode. */
static void tube_currents(const float v[2], float i[2]) {
  i[0] = -4.3597123e-5f * knee(13.9f * v[0]);
  i[1] = -7.039474e-4f * knee(3.04f * (v[0] + v[1] / 100.8f)) - i[0];
}

/* One step of `v` towards where the tube and what is around it agree. Returns
 * how far it went. */
static float tube_step(const float p[2], float k11, float k12, float k22, float v[2]) {
  float i[2];
  tube_currents(v, i);
  const float f1 = p[0] + k11 * i[0] + k12 * i[1] - v[0];
  const float f2 = p[1] + k12 * i[0] + k22 * i[1] - v[1];
  const float grid = -0.000606f * knee_slope(13.9f * v[0]);
  const float whole = -0.00214f * knee_slope(3.04f * (v[0] + v[1] / 100.8f));
  const float a = k11 * grid + k12 * whole - 1.0f, b = k12 * whole / 100.8f;
  const float c = k12 * grid + k22 * whole, d = k22 * whole / 100.8f - 1.0f;
  const float by = 1.0f / (a * d - b * c);
  const float u = (d * f1 - b * f2) * by, w = (a * f2 - c * f1) * by;
  v[0] -= u;
  v[1] -= w;
  return fmaxf(fabsf(u), fabsf(w));
}

static void tube_init(roar_tube* t, float rate) {
  const double fs = (double)rate;
  const double a = 0.02538 * fs, b = 1.0 + 0.044 * fs, c = 4.4e-8 * fs, d = b + 0.0044 * fs;
  const double q = 2700.0 / (a + 1.0), k22 = q + b / c - b * b / (c * d);
  *t = (roar_tube){.a = (float)a, .b = (float)b, .c = (float)c, .d = (float)d,
                   .k11 = (float)(q + 63670.41), .k12 = (float)q, .k22 = (float)k22};
  /* at rest nothing flows through the capacitors */
  const double x = 2700.0 * a / (a + 1.0);
  const float p[2] = {0.0f, (float)(300.0 * (b / d + 100000.0 * c / d))};
  float v[2] = {p[0], p[1]}, i[2];
  for (int n = 0; n < 100; ++n) {
    if (tube_step(p, (float)(q + 63670.41 + x), (float)(q + x), (float)(k22 + x + 440.0 * fs / d),
                  v) <= 1.0e-6f) {
      break;
    }
  }
  tube_currents(v, i);
  t->rest[0] = (float)(-a * (double)(i[0] + i[1]));
  t->rest[1] = (float)(d * 0.5 * (600.0 * c / d + 0.0088 * fs / d * (double)i[1]));
  t->rest[2] = v[0];
  t->rest[3] = v[1];
}

/* `s->circuit`: the cathode's capacitor, the output's, and the last v. */
static void tube(roar_shaper* s, float x[2]) {
  const roar_tube* t = &s->tube;
  const float fs = s->rate, over = 1.0f / t->d;
  float p[2][2];
  for (int i = 0; i < 2; ++i) {
    const float u = x[i] - 50.0f, grid = u / (fmaxf(u, 0.0f) / 50.0f + 1.0f) + 50.0f;
    const float* c = s->circuit[i];
    p[i][0] = 0.9363296f * grid - t->k12 * c[0];
    p[i][1] = 1.0e5f * over * c[1] + 300.0f * t->b * over - t->k12 * c[0];
  }
  for (int n = 0; n < 11; ++n) {
    float went = 0.0f;
    for (int i = 0; i < 2; ++i) {
      went = fmaxf(went, tube_step(p[i], t->k11, t->k12, t->k22, &s->circuit[i][2]));
    }
    if (went <= 0.001f) break;
  }
  for (int i = 0; i < 2; ++i) {
    float* c = s->circuit[i];
    float flow[2];
    tube_currents(&c[2], flow);
    x[i] = -(1.0f / 55.0f) * (-1.0e6f * over * c[1] + 300.0f * 0.044f * fs * over +
                              4400.0f * fs * over * flow[1]);
    c[0] = (t->a - 1.0f) / (t->a + 1.0f) * c[0] -
           2.0f * t->a / (t->a + 1.0f) * (flow[0] + flow[1]);
    c[1] = (t->d - 2.0f) * over * c[1] + 600.0f * t->c * over + 0.0088f * fs * over * flow[1];
  }
}

/* ---- the plain ones ---- */

static float sine(float u) { return fx_sin(fx_clamp(u, -1.0f, 1.0f) * 1.5707964f); }

/* Steps that lie closer together near 0. */
static float bits(const float c[4], float u) {
  if (u >= 1.0f) return 1.0f;
  if (u <= -1.0f) return -1.0f;
  const float m = fabsf(u) * c[0];
  const float z = copysignf(fminf(m < 1.0f ? m / c[1] : (ln(m) + 1.0f) / c[1], 1.0f), u);
  if (fabsf(z) <= 0.0001f) return 0.0f;
  const float w = c[2] * (z - c[3]);
  return fx_clamp(c[3] + copysignf(floorf(fabsf(w) + 0.49999997f), w) / c[2], -1.0f, 1.0f);
}

static float polynomial(float u) {
  u = fx_clamp(u, -1000.0f, 1000.0f);
  const float a = fabsf(u), a3 = a * a * a;
  const float y =
      ((((((((u + 0.08f) * u - 72.292f) * u - 1.1192f) * u + 1545.7f) * u - 7.6385f) * u -
         9338.5f) * u + 21.941f) * u + 13984.0f) * u;
  return y / (a3 * a3 * a3 + 7000.0f);
}

static float zigzag(float w) {
  const float q = w * 0.25f;
  return 1.0f - fabsf(2.0f - fabsf(4.0f * (q - floorf(q)) - 3.0f));
}

/* A sine of itself, four times over, each finer. */
static float fractal(float by, float u) {
  float sum = 0.0f, level = 1.0f, fine = 1.0f;
  for (int n = 0; n < 4; ++n) {
    sum += level * fx_sin(1.5707964f * zigzag(fine * u));
    level *= by;
    fine *= 4.9f;
  }
  return sum;
}

static float fold(float u) {
  const float w = u * 0.25f + 0.25f;
  return 4.0f * fabsf(w - copysignf(floorf(fabsf(w) + 0.5f), w)) - 1.0f;
}

/* ---- the ones that use chance ---- */

/* A hiss as loud as what is above 120 Hz. */
static void noise(roar_shaper* s, float x[2]) {
  for (int i = 0; i < 2; ++i) {
    float* c = s->hiss[i];
    const float level = fabsf(roar_svf_run(&s->hiss_pass, c, x[i]).high);
    c[2] = level > c[2] ? level : c[2] + (level - c[2]) * s->hiss_ease;
    const float by = s->hiss_low * (roar_random(&s->seed) - c[3]), low = c[3] + by;
    c[3] = low + by;
    x[i] = (x[i] + c[2] * low * s->curve[0]) / (fabsf(x[i]) + 1.0f);
  }
}

/* Each piece of the curve goes off by its own amount, which now and then
 * changes. */
static void shards(roar_shaper* s, float x[2]) {
  if (--s->shard_next <= 0) {
    s->shard_next = s->shard_frames * s->times;
    for (int i = 0; i < 2; ++i) s->shards[s->shard_at][i] = roar_random(&s->seed);
    s->shard_at = (s->shard_at + 1) % ROAR_SHARD_COUNT;
  }
  for (int i = 0; i < 2; ++i) x[i] = roar_tanh(x[i]);
  const float most = fabsf(x[1]) > fabsf(x[0]) ? x[1] : x[0];
  const int32_t at = (int32_t)((most * 0.5f + 0.5f) * s->curve[0]);
  for (int i = 0; i < 2; ++i) {
    x[i] = fx_clamp((s->curve[1] + s->shards[at][i] * s->curve[2]) * x[i], -1.0f, 1.0f);
  }
}

/* ---- the curve ---- */

static void bend(roar_shaper* s, float x[2]) {
  switch (s->kind) {
    case ROAR_DIODE: diode(s, x); return;
    case ROAR_TUBE: tube(s, x); return;
    case ROAR_NOISE: noise(s, x); return;
    case ROAR_SHARDS: shards(s, x); return;
    default: break;
  }
  for (int i = 0; i < 2; ++i) {
    const float u = x[i];
    switch (s->kind) {
      case ROAR_SINE: x[i] = sine(u); break;
      case ROAR_CLIP: x[i] = fx_clamp(u, -1.0f, 1.0f); break;
      case ROAR_BITS: x[i] = bits(s->curve, u); break;
      case ROAR_HALF_WAVE: x[i] = roar_tanh(fmaxf(u, 0.0f)); break;
      case ROAR_FULL_WAVE: x[i] = roar_tanh(fabsf(u)); break;
      case ROAR_POLYNOMIAL: x[i] = polynomial(u); break;
      case ROAR_FRACTAL:
        x[i] = fractal(s->curve[0], fx_clamp(u, -1.0f, 1.0f)) * s->curve[1];
        break;
      default: x[i] = fold(u); break;
    }
  }
}

/* ---- more of them a frame ---- */

/* The two paths of a half-band filter: four all-passes, then three. */
static const float kHalf[7] = {0.025297819489408f, 0.208593501282756f, 0.505996957989482f,
                               0.8842750394162f,   0.097760856478587f, 0.34732425726671f,
                               0.682655861844922f};

static float half_path(float* s, int from, int to, float x) {
  for (int n = from; n < to; ++n) {
    const float y = kHalf[n] * x + s[n];
    s[n] = x - kHalf[n] * y;
    x = y;
  }
  return x;
}

static void split(roar_halves* h, float x, float* a, float* b) {
  *a = half_path(h->up, 0, 4, x);
  *b = half_path(h->up, 4, 7, x);
}

static float join(roar_halves* h, float a, float b) {
  const float y = 0.5f * (half_path(h->down, 0, 4, a) + h->last);
  h->last = half_path(h->down, 4, 7, b);
  return y;
}

static void bend_finely(roar_shaper* s, float x[2]) {
  float part[4][2];
  for (int i = 0; i < 2; ++i) {
    roar_halves *outer = &s->halves[0][i], *inner = &s->halves[1][i];
    if (s->times == 2) {
      split(outer, x[i], &part[0][i], &part[1][i]);
      continue;
    }
    float a, b;
    split(outer, x[i], &a, &b);
    split(inner, a, &part[0][i], &part[1][i]);
    split(inner, b, &part[2][i], &part[3][i]);
  }
  for (int n = 0; n < s->times; ++n) bend(s, part[n]);
  for (int i = 0; i < 2; ++i) {
    roar_halves *outer = &s->halves[0][i], *inner = &s->halves[1][i];
    if (s->times == 2) {
      x[i] = join(outer, part[0][i], part[1][i]);
      continue;
    }
    const float a = join(inner, part[0][i], part[1][i]);
    x[i] = join(outer, a, join(inner, part[2][i], part[3][i]));
  }
}

/* ---- the settings ---- */

void roar_shaper_init(roar_shaper* s, float rate, uint32_t seed) {
  s->rate = rate;
  s->seed = seed;
  s->dc = fx_tan_half(6.2831855f * 20.0f / rate);
  s->bias_up = roar_ease(0.05f * rate);
  s->bias_down = roar_ease(0.25f * rate);
  s->still_max = (int32_t)(0.001f * rate);
  s->shard_frames = (int32_t)(0.0005f * rate);
  tube_init(&s->tube, rate);
  for (int n = 0; n < ROAR_SHARD_COUNT; ++n) {
    for (int i = 0; i < 2; ++i) s->shards[n][i] = roar_random(&s->seed);
  }
  roar_shaper_set_kind(s, 0, 1);
  roar_shaper_set(s, 0.0f, 0.0f, 1.0f);
}

static void clear_curve(roar_shaper* s) {
  memset(s->circuit, 0, sizeof(s->circuit));
  if (s->kind == ROAR_TUBE) {
    for (int i = 0; i < 2; ++i) memcpy(s->circuit[i], s->tube.rest, sizeof(s->tube.rest));
  }
  memset(s->hiss, 0, sizeof(s->hiss));
  memset(s->halves, 0, sizeof(s->halves));
  s->fresh = 1;
}

void roar_shaper_reset(roar_shaper* s) {
  clear_curve(s);
  s->still = STILL_START;
  s->lean = 0.0f;
}

void roar_shaper_set_kind(roar_shaper* s, int32_t kind, int32_t times) {
  if (s->kind == kind && s->times == times) return;
  s->kind = kind;
  s->times = times;
  const float rate = s->rate * (float)times;
  s->hiss_pass = roar_svf_at(120.0f, ROAR_ROOT2, rate);
  s->hiss_ease = roar_ease(0.01f * rate);
  const float k = fx_tan_half(6.2831855f * 4000.0f / rate);
  s->hiss_low = k / (k + 1.0f);
  clear_curve(s);
}

void roar_shaper_set(roar_shaper* s, float amount, float bias, float trim) {
  /* decibels in and out, without any amount and with all of it */
  static const float kLevels[ROAR_SHAPERS][4] = {
      {-2.32f, 36.0f, 0.0f, -6.0f}, {0.0f, 36.0f, 0.0f, -6.0f},  {0.0f, 3.0f, 0.0f, -1.0f},
      {0.0f, 36.0f, 3.0f, -1.0f},   {0.0f, 42.0f, 0.0f, -12.0f}, {0.0f, 36.0f, 5.0f, -1.0f},
      {0.0f, 30.0f, 1.0f, 0.0f},    {-6.0f, 30.0f, 0.0f, -6.0f}, {0.0f, 1.0f, 0.0f, -1.0f},
      {0.0f, 32.0f, 0.0f, -5.0f},   {6.0f, 40.0f, 0.0f, -6.0f},  {0.0f, 9.0f, 0.0f, 3.0f}};
  const float* db = kLevels[s->kind];
  const float a = amount, by = s->kind == ROAR_TUBE ? 1.5f * a - 0.5f * a * a : a;
  s->drive = fx_db(db[0] + (db[1] - db[0]) * by);
  s->gain = trim * fx_db(db[2] + (db[3] - db[2]) * by);
  s->bias = copysignf(bias * bias, bias) * ((1.0f - a) + 0.3f * a);
  float* c = s->curve;
  switch (s->kind) {
    case ROAR_BITS: {
      s->gain *= 1.0f - 3.0f * fmaxf(a - 0.85f, 0.0f);
      const float root = sqrtf(a);
      c[0] = fx_exp2(1.442695f * 4.472784f * (0.8f * a + 0.2f * (1.0f - a)));
      c[1] = ln(c[0]) + 1.0f;
      c[2] = fx_exp2(root + 10.0f * (1.0f - root) - 1.0f) - 0.5f;
      c[3] = 0.5f / c[2];
      break;
    }
    case ROAR_FRACTAL:
      c[0] = 0.8f * a;
      c[1] = 1.0f / fractal(c[0], 1.0f);
      break;
    case ROAR_NOISE: c[0] = 0.1f * a + 0.04f * (1.0f - a); break;
    case ROAR_SHARDS:
      c[0] = fx_exp2(8.0f * a + 2.0f * (1.0f - a)) - 1.0f;
      c[1] = 1.0f + 2.0f * a;
      c[2] = 0.4f * sqrtf(a) + 0.1f;
      break;
    default: break;
  }
}

/* ---- a frame ---- */

void roar_shaper_run(roar_shaper* s, float x[2]) {
  if (fabsf(x[0]) > 1.0e-6f || fabsf(x[1]) > 1.0e-6f) s->still = 0;
  else if (s->still < STILL_START) ++s->still;
  if (s->fresh) {
    /* what the bias alone comes out as is where it starts */
    float at[2] = {s->bias * s->lean * s->drive, s->bias * s->lean * s->drive};
    bend(s, at);
    for (int i = 0; i < 2; ++i) {
      s->dc_in[i] = at[i] * s->gain;
      s->dc_out[i] = 0.0f;
    }
    s->fresh = 0;
  }
  /* there is no bias without sound: it would be heard to come and go */
  const int rests = s->still > s->still_max;
  s->lean += ((rests ? 0.0f : 1.0f) - s->lean) * (rests ? s->bias_down : s->bias_up);
  for (int i = 0; i < 2; ++i) x[i] = (x[i] + s->bias * s->lean) * s->drive;
  if (s->times > 1) bend_finely(s, x);
  else bend(s, x);
  const float in = 1.0f / (s->dc + 1.0f), back = (s->dc - 1.0f) * in;
  for (int i = 0; i < 2; ++i) {
    const float v = x[i] * s->gain;
    x[i] = s->dc_out[i] = in * (v - s->dc_in[i]) - back * s->dc_out[i];
    s->dc_in[i] = v;
  }
}
