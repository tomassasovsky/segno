/* instrument_fx_hybrid_reverbs.c — see instrument_fx_hybrid.h. */
#include <math.h>
#include <string.h>

#include "instrument_fx_hybrid.h"

/* How much one call to clear clears. */
#define HY_CLEAR_FLOATS 16384

/* e^x. */
static inline float hy_exp(float x) { return fx_exp2(1.442695f * x); }

/* fx_exp2 in double precision: the same curve. */
static double exp2_double(double x) {
  double y = x + 127.0;
  y = y < 0.0 ? 0.0 : y > 254.0 ? 254.0 : y;
  const int32_t i = (int32_t)y;
  const double f = y - (double)i;
  return ldexp((((0.013487903 * f + 0.0521745) * f + 0.24128748) * f + 0.6930501) * f + 1.0,
               i - 127);
}

/* What a loop of `seconds` keeps, to be 60 dB down after the decay time. */
static float decay_gain(const hy_reverb* r, float seconds) {
  return r->v.frozen ? 1.0f : hy_exp(-6.9077554f * seconds / r->v.decay);
}

/* -1..1. */
static float draw(uint32_t* s) {
  *s ^= *s << 13;
  *s ^= *s >> 17;
  *s ^= *s << 5;
  return (float)(int32_t)*s * 4.656613e-10f;
}

/* The ramp's value now; a new target is `draw`n once the last is reached. */
static inline int ramp_ends(const hy_ramp* p) { return p->left == 0; }

static inline void ramp_to(hy_ramp* p, float target, int32_t frames) {
  p->target = target;
  p->left = frames > 1 ? frames - 1 : 1;
  p->step = (target - p->value) / (float)p->left;
}

static inline float ramp_next(hy_ramp* p) {
  const float now = p->value;
  --p->left;
  p->value = p->target - p->step * (float)p->left;
  return now;
}

/* A low-frequency oscillator's phase, moved on by `step`; as it was. */
static inline float phase_next(float* p, float step) {
  const float now = *p;
  *p += step;
  if (*p >= 1.0f) *p -= 1.0f;
  return now;
}

static inline float phase_plus(float p, float offset) {
  p += offset;
  return p >= 1.0f ? p - 1.0f : p;
}

/* Hands out the memory, a line at a time. */
typedef struct hy_share {
  float* at;
  int32_t used;
} hy_share;

static void take_line(hy_share* m, hy_line* l, float frames) {
  const int32_t len = (int32_t)frames + 8;
  if (l != NULL) *l = (hy_line){m->at + m->used, len, 0};
  m->used += len;
}

/* ---- Dark Hall ---- */

static const float kHallIn[2][4] = {{0.007304f, 0.001599f, 0.008696f, 0.008437f},
                                    {0.005804f, 0.00071f, 0.004905f, 0.007743f}};

/* line 0..7 the left group, 8..15 the right, 16..23 the input's all-passes */
static void hall_lines(hy_share* m, hy_line* l, float rate) {
  for (int side = 0; side < 2; ++side) {
    float s = (side ? 0.0045f : 0.005f) * rate * 2.0f;
    for (int i = 0; i < 8; ++i) {
      take_line(m, l ? &l[side * 8 + i] : NULL, s * (i < 4 ? 1.2f : 1.0f) + 1.0f);
      s *= 1.618034f;
    }
  }
  for (int i = 0; i < 8; ++i) {
    take_line(m, l ? &l[16 + i] : NULL, kHallIn[i >> 2][i & 3] * rate);
  }
}

static void hall_set(hy_reverb* r) {
  const hy_settings* v = &r->v;
  const float size = fx_exp2(2.0f * (v->size - 0.5f));
  const float ratio = 1.618034f * v->shape + HY_ROOT2 * (1.0f - v->shape);
  float sum = 0.0f;
  for (int side = 0; side < 2; ++side) {
    float power = 1.0f;
    for (int i = 0; i < 8; ++i) {
      const float s = (side ? 0.0045f : 0.005f) * size * power * r->rate;
      r->length[side * 8 + i] = s;
      sum += s;
      power *= ratio;
    }
  }
  r->gain = decay_gain(r, sum / 16.0f / r->rate);
  r->rate1 = (0.1f * v->modulation + 0.02f * (1.0f - v->modulation)) / r->rate;
  r->ramp_frames = (int32_t)(0.25f * r->rate);
  r->high_gain = v->frozen ? 1.0f : 0.85f * v->damping + 0.96f * (1.0f - v->damping);
  const float f = fx_exp2(10.55075f * v->damping + 14.13571f * (1.0f - v->damping));
  r->damp = hy_pole_set(hy_g(f, r->rate) * sqrtf(r->high_gain));
  float k = 1.0f;
  if (!v->frozen) {
    k = le_powf(r->gain, 1.0f / v->bass_multiplier - 1.0f);
    if (k < 1e-6f) k = 1e-6f;
  }
  r->low_gain = k;
  r->low_damp = hy_pole_set(hy_g(v->bass_crossover, r->rate) / sqrtf(k));
}

/* Eight lines through a Hadamard matrix. */
static inline void mix_eight(float* v) {
  for (int h = 1; h < 8; h <<= 1) {
    for (int i = 0; i < 8; i += 2 * h) {
      for (int j = i; j < i + h; ++j) {
        const float a = v[j], b = v[j + h];
        v[j] = a + b;
        v[j + h] = a - b;
      }
    }
  }
}

static void hall_tick(hy_reverb* r, float x[2]) {
  float in[2] = {x[0], x[1]};
  for (int side = 0; side < 2; ++side) {
    for (int i = 0; i < 4; ++i) {
      hy_line* l = &r->line[16 + side * 4 + i];
      in[side] = hy_allpass(l, 0.70710677f, hy_at(l, kHallIn[side][i] * r->rate), in[side]);
    }
  }
  float swing[4];
  for (int i = 0; i < 4; ++i) {
    hy_ramp* p = &r->s.ramp[i];
    if (ramp_ends(p)) ramp_to(p, draw(&r->random[i]), r->ramp_frames);
    swing[i] = 0.2f * r->v.modulation *
               (0.1f * ramp_next(p) + 0.9f * hy_triangle(phase_next(&r->s.slow[i], r->rate1)));
  }
  float y[16];
  for (int i = 0; i < 16; ++i) {
    const int k = i & 7;
    const float by = k < 4 ? (i < 8 ? 1.0f + swing[k] : 1.0f - swing[k]) : 1.0f;
    const float d = hy_at(&r->line[i], r->length[i] * by + 1.0f);
    const float low = hy_pole(r->damp, &r->s.pole[i], d);
    y[i] = low + r->high_gain * (d - low);
  }
  float out[2] = {0.0f, 0.0f};
  for (int i = 0; i < 16; ++i) out[i >> 3] += y[i];
  mix_eight(y);
  mix_eight(y + 8);
  const float g = 0.35355338f * r->gain;
  for (int i = 0; i < 16; ++i) {
    /* each group feeds the other */
    const float d = y[i ^ 8] * g;
    const float low = hy_pole(r->low_damp, &r->s.shelf[i], d);
    hy_push(&r->line[i], in[i >> 3] + r->low_gain * low + (d - low));
  }
  x[0] = 0.125f * out[0];
  x[1] = 0.125f * out[1];
}

/* ---- Quartz ---- */

static const float kQuartzPass[3] = {0.506f, 0.804f, 1.0f};
static const float kQuartzEarly[3] = {0.5f, 0.8f, 1.0f};

/* The frequency of a MIDI note. */
static double note_hz(double n) { return 440.0 * exp2_double((n - 69.0) / 12.0); }

/* line 0..2 the left's all-passes, 3..5 the right's, 6 and 7 the loops */
static void quartz_lines(hy_share* m, hy_line* l, float rate) {
  /* the longest any size and distance make: four periods of note 0 */
  const float longest = 4.0f / 8.17f * rate;
  for (int i = 0; i < 6; ++i) {
    take_line(m, l ? &l[i] : NULL, longest * 1.01f * kQuartzPass[i % 3]);
  }
  for (int i = 0; i < 2; ++i) {
    take_line(m, l ? &l[6 + i] : NULL, (1.49f * 4.0f + 1.0f) / 8.17f * rate);
  }
}

static void quartz_set(hy_reverb* r) {
  const hy_settings* v = &r->v;
  const double sr = r->rate, s = (double)v->size * v->size, d = v->distance;
  const double a = 47.0 * exp2_double(1.442695 * -1.25 * s);
  const double b = 46.0 * exp2_double(1.442695 * -1.5 * s);
  const double m = (1.0 - d) + d * (4.0 * s * s + 0.5 * (1.0 - s * s));
  double* t = r->dlength;
  t[0] = m * sr / note_hz(a * (1.0 - d));
  t[1] = m * sr / note_hz(b * (1.0 - d));
  t[2] = 1.49 * t[0] + sr / note_hz(b * (1.0 - d) - 1.0 + d);
  t[3] = 1.49 * t[1] + sr / note_hz(a * (1.0 - d) - 1.0 + d);
  r->gain = decay_gain(r, (float)((t[0] + t[1] + t[2] + t[3]) / (2.0 * sr)));
  r->swing[0] = 0.16 * sr / note_hz(47.0);
  r->swing[1] = 0.16 * sr / note_hz(46.0);
  r->allpass = 0.7f * sqrtf(v->diffusion);
  r->input_allpass = 0.8f * r->allpass;
  const float root = sqrtf(v->modulation);
  r->rate1 = hy_exp(1.5041f * root - 2.3026f * (1.0f - root)) / r->rate;
  r->ramp_frames = (int32_t)(0.125f * r->rate);
  const float d2 = v->damping * v->damping, k2 = v->low_damping * v->low_damping;
  r->high_gain = v->frozen ? 1.0f : 0.35f * d2 + 0.79f * (1.0f - d2);
  r->damp = hy_pole_set(hy_g(fx_exp2(11.03f * d2 + 12.3647f * (1.0f - d2)), r->rate) *
                        sqrtf(r->high_gain));
  r->low_gain = v->frozen ? 1.0f : 0.5f * k2 + (1.0f - k2);
  r->low_damp = hy_pole_set(hy_g(fx_exp2(10.1972f * k2 + 13.0314f * (1.0f - k2)), r->rate) /
                            sqrtf(r->low_gain));
  r->direct = 0.5f * (1.0f - v->distance);
}

static void quartz_tick(hy_reverb* r, float x[2]) {
  const double phase = r->s.dphase;
  r->s.dphase += (double)r->rate1;
  if (r->s.dphase >= 1.0) r->s.dphase -= 1.0;
  for (int side = 0; side < 2; ++side) {
    hy_ramp* p = &r->s.ramp[side];
    if (ramp_ends(p)) ramp_to(p, draw(&r->random[0]), r->ramp_frames);
  }
  const float noise[2] = {ramp_next(&r->s.ramp[0]), ramp_next(&r->s.ramp[1])};
  const float depth = r->v.modulation * r->v.modulation;
  float swing[3];
  for (int i = 0; i < 3; ++i) {
    double p = phase + (double)i / 3.0;
    if (p >= 1.0) p -= 1.0;
    swing[i] = 0.25f * hy_sine((float)p);
  }
  float back[2];
  for (int side = 0; side < 2; ++side) {
    const float d = hy_at_double(&r->line[6 + side], r->dlength[2 + side] + 1.0);
    const float in = x[side] + r->s.fb[side];
    const float y = r->gain * d + r->input_allpass * in;
    back[side] = y;
    const float v = in - r->input_allpass * y;
    float low = hy_pole(r->damp, &r->s.pole[side], v);
    const float high = low + r->high_gain * (v - low);
    low = hy_pole(r->low_damp, &r->s.shelf[side], high);
    const float dry = r->low_gain * low + (high - low);
    float s = dry, early = 0.0f;
    for (int i = 0; i < 3; ++i) {
      hy_line* l = &r->line[side * 3 + i];
      const float lfo = depth * (0.75f * noise[side] + (side ? -swing[i] : swing[i]));
      const double at =
          (r->dlength[side] + (double)lfo * r->swing[side]) * (double)kQuartzPass[i];
      s = hy_allpass(l, r->allpass, hy_at_double(l, at), s);
      early += kQuartzEarly[i] * s;
    }
    hy_push(&r->line[6 + side], s);
    x[side] = 0.713101f * (2.0f * r->direct * dry + (1.0f - r->direct) * early);
  }
  r->s.fb[0] = back[1];
  r->s.fb[1] = back[0];
}

/* ---- Shimmer ---- */

static const float kShimmerPass[2][8] = {
    {0.02265f, 0.049306f, 0.05419406f, 0.036189f, 0.128044f, 0.24643f, 0.22897f, 0.234217f},
    {0.038886f, 0.045748f, 0.115366f, 0.109973f, 0.101729f, 0.17932f, 0.204729f, 0.204249f}};

/* line 0..7 the left's all-passes, 8..15 the right's, 16..19 the shifter's */
static void shimmer_lines(hy_share* m, hy_line* l, float rate) {
  for (int i = 0; i < 16; ++i) {
    take_line(m, l ? &l[i] : NULL, kShimmerPass[i >> 3][i & 7] * rate * 2.004f);
  }
  for (int i = 0; i < 4; ++i) take_line(m, l ? &l[16 + i] : NULL, 0.1f * rate + 2.0f);
}

static void shimmer_set(hy_reverb* r) {
  const hy_settings* v = &r->v;
  const float size = fx_exp2(5.0f * v->size - 4.0f);
  r->ratio = (float)((exp2_double((double)v->pitch / 12.0) - 1.0) / -0.1);
  const float softer = v->pitch > 0.0f ? 1.0f - 0.4f * v->pitch / 12.0f : 1.0f;
  r->shift = v->frozen ? 0.0f : v->shimmer * softer;
  r->block2 = hy_svf_set(hy_g(0.5f, r->rate), HY_ROOT2);
  const float root = sqrtf(v->diffusion);
  r->allpass = 0.87f * root + 0.17f * (1.0f - root);
  for (int i = 0; i < 16; ++i) r->length[i] = kShimmerPass[i >> 3][i & 7] * r->rate * size;
  const float slow = sqrtf(v->modulation);
  r->rate1 = hy_exp(-2.3026f * slow + 0.6931f * (1.0f - slow)) / r->rate;
  r->direct = v->modulation * slow;
  r->damp2 = hy_svf_set(
      hy_g(fx_exp2(9.64385f * v->damping + 14.21371f * (1.0f - v->damping)), r->rate), HY_ROOT2);
  r->high_gain = v->frozen ? 1.0f : le_powf(0.55f, 16.0f * size);
  r->low_gain = sqrtf(r->high_gain) * HY_ROOT2;
  r->gain = decay_gain(r, size);
}

static void shimmer_tick(hy_reverb* r, float x[2]) {
  const double window = 0.1 * (double)r->rate;
  const double p = r->s.dphase;
  double q = p + 0.5;
  if (q >= 1.0) q -= 1.0;
  r->s.dphase += ((double)r->ratio + 0.04 * (double)hy_sine((float)r->s.dphase2)) / (double)r->rate;
  while (r->s.dphase >= 1.0) r->s.dphase -= 1.0;
  while (r->s.dphase < 0.0) r->s.dphase += 1.0;
  r->s.dphase2 += 1.0 / (double)r->rate;
  if (r->s.dphase2 >= 1.0) r->s.dphase2 -= 1.0;
  const float first = (float)(1.0 - fabs(2.0 * p - 1.0));
  const float phase = phase_next(&r->s.phase, r->rate1);
  float swing[8];
  for (int i = 0; i < 8; ++i) {
    swing[i] = hy_sine(phase_plus(phase, 0.125f * (float)i));
  }
  float back[2];
  for (int side = 0; side < 2; ++side) {
    const float in = x[side] + r->s.fb[side];
    hy_line* shifter = &r->line[16 + 2 * side];
    const float a = hy_allpass(&shifter[0], 0.23f, hy_at_double(&shifter[0], p * window + 2.0), in);
    const float b = hy_allpass(&shifter[1], 0.23f, hy_at_double(&shifter[1], q * window + 2.0), in);
    const float moved =
        hy_svf_run(&r->block2, &r->s.svf[side][0], first * a + (1.0f - first) * b).high;
    float y = r->shift * moved + (1.0f - r->shift) * in;
    for (int i = 0; i < 8; ++i) {
      hy_line* l = &r->line[side * 8 + i];
      float depth = 0.00375f * kShimmerPass[side][i] * r->rate - 1.0f;
      if (depth < 0.0f) depth = 0.0f;
      const float at = r->length[side * 8 + i] + (side ? -swing[i] : swing[i]) * r->direct * depth;
      y = hy_allpass(l, r->allpass, hy_at(l, at), y);
    }
    const hy_bands t = hy_svf_run(&r->damp2, &r->s.svf[side][1], y);
    y = t.low + r->low_gain * t.band + r->high_gain * t.high;
    x[side] = 1.3489629f * y;
    back[side] = r->gain * y;
  }
  r->s.fb[0] = back[1];
  r->s.fb[1] = back[0];
}

/* ---- Tides ---- */

static const float kTidesLine[8] = {0.052968074f, 0.090395875f, 0.12008361f, 0.13655245f,
                                    0.03219871f,  0.04460727f,  0.14113323f, 0.1820608f};
/* what each group of lines gives the other's */
static const float kTidesMix[2][4][4] = {
    {{-0.78004694f, 0.14985822f, 0.5212208f, 0.31208715f},
     {-0.5566752f, -0.42862472f, -0.71160746f, 0.0028993543f},
     {-0.2788781f, 0.2454435f, 0.06654858f, -0.9260431f},
     {-0.062183198f, 0.85649335f, -0.46638498f, 0.21222016f}},
    {{-0.5741674f, 0.5326874f, 0.32191572f, -0.53192693f},
     {-0.13111694f, -0.24876764f, 0.8648795f, 0.41582006f},
     {-0.46688846f, -0.7951608f, -0.12312198f, -0.36684534f},
     {-0.6596631f, 0.14858696f, -0.36495844f, 0.63997805f}}};
static const float kTidesSplit[7] = {110.00325f, 240.46333f, 525.6396f, 1149.029f,
                                     2511.7363f, 5490.536f,  12002.031f};

static void tides_lines(hy_share* m, hy_line* l, float rate) {
  for (int i = 0; i < 8; ++i) take_line(m, l ? &l[i] : NULL, kTidesLine[i] * rate * 1.1f + 1.0f);
}

static void tides_set(hy_reverb* r) {
  const hy_settings* v = &r->v;
  const float size = fx_exp2(4.0f * (v->size - 1.0f));
  float sum = 0.0f;
  for (int i = 0; i < 8; ++i) {
    r->length[i] = kTidesLine[i] * r->rate * size;
    sum += r->length[i];
  }
  r->gain = decay_gain(r, sum / 8.0f / r->rate);
  r->rate1 = 0.05f / r->rate;
  r->rate2 = v->tides_hz / r->rate;
  r->ramp_frames = (int32_t)(r->rate / (v->tides_hz > 0.001f ? v->tides_hz : 0.001f));
  r->high_gain = v->frozen ? 1.0f : 0.8f * v->damping + 0.95f * (1.0f - v->damping);
  const float f = fx_exp2(9.9658f * v->damping + 14.13571f * (1.0f - v->damping));
  r->damp = hy_pole_set(hy_g(f, r->rate) * sqrtf(r->high_gain));
  for (int i = 0; i < 7; ++i) r->split[i] = hy_svf_set(hy_g(kTidesSplit[i], r->rate), HY_ROOT2);
}

static inline float hy_tanh(float x) {
  const float e = hy_exp(-2.0f * fabsf(x));
  const float y = (1.0f - e) / (1.0f + e);
  return x < 0.0f ? -y : y;
}

/* `x` in eight bands, which add up to it but for their phase. */
static void tides_split(const hy_reverb* r, hy_svf* s, float x, float out[8]) {
  for (int i = 0; i < 7; ++i) {
    const hy_svf_c* c = &r->split[i];
    for (int b = 0; b < i; ++b) out[b] -= 2.8284271f * hy_svf_run(c, s++, out[b]).band;
    const hy_bands one = hy_svf_run(c, s++, x);
    out[i] = hy_svf_run(c, s++, one.low).low;
    x = (x - 2.8284271f * one.band) - out[i];
  }
  out[7] = x;
}

static void tides_tick(hy_reverb* r, float x[2]) {
  float swing[4], y[8];
  for (int i = 0; i < 4; ++i) {
    swing[i] = 0.1f * hy_triangle(phase_next(&r->s.slow[i], r->rate1));
  }
  for (int i = 0; i < 8; ++i) {
    const float by = i < 4 ? 1.0f + swing[i] : 1.0f - swing[i - 4];
    const float d = hy_at(&r->line[i], r->length[i] * by + 1.0f);
    const float low = hy_pole(r->damp, &r->s.pole[i], d);
    y[i] = low + r->high_gain * (d - low);
  }
  for (int i = 0; i < 8; ++i) {
    /* each group feeds the other */
    const int to = i >> 2;
    const float* from = to ? y : y + 4;
    const float* mix = kTidesMix[1 - to][i & 3];
    float sum = 0.0f;
    for (int k = 0; k < 4; ++k) sum += mix[k] * from[k];
    hy_push(&r->line[i], x[to] + r->gain * sum);
  }
  const float q = phase_next(&r->s.phase2, r->rate2);
  const float wave = r->v.tides_wave, offset = r->v.tides_offset / 360.0f;
  for (int side = 0; side < 2; ++side) {
    const float* g = y + 4 * side;
    float band[8];
    tides_split(r, r->s.svf[side], 0.25f * (g[0] + g[1] + g[2] + g[3]), band);
    float out = 0.0f;
    for (int i = 0; i < 8; ++i) {
      if (wave < 0.5f && side == 0 && ramp_ends(&r->s.ramp[2 * i])) {
        const float a = draw(&r->random[0]), b = draw(&r->random[0]);
        const float c = 4.0f * fabsf(offset - 0.25f);
        ramp_to(&r->s.ramp[2 * i], a, r->ramp_frames);
        ramp_to(&r->s.ramp[2 * i + 1], c * (offset > 0.25f ? -a : a) + (1.0f - c) * b,
                r->ramp_frames);
      }
      const float p = q + 0.25f * (float)i + (side ? offset : 0.0f);
      const float sine = hy_sine(p - (float)(int32_t)p);
      float m;
      if (wave < 0.5f) {
        m = 2.0f * wave * sine +
            (1.0f - 2.0f * wave) * hy_tanh(6.0f * ramp_next(&r->s.ramp[2 * i + side]));
      } else {
        const float k = 2.0f * wave - 1.0f;
        m = k * hy_tanh(20.0f * sine) + (1.0f - k) * sine;
      }
      out += band[i] * (1.0f + r->v.tides_amount * m);
    }
    x[side] = 0.6683437f * out;
  }
}

/* ---- Prism ---- */

#define PR_LEFT 0.9736569f
#define PR_CROSS 0.22801332f

static int32_t prism_cell(float rate) {
  const int32_t n = (int32_t)(rate * (135.0f / 44100.0f));
  return n < 1 ? 1 : n;
}

/* line 0, 1 the loop, 2, 3 it with the sides crossed, 4..7 the all-passes */
static void prism_lines(hy_share* m, hy_line* l, float rate) {
  for (int i = 0; i < 4; ++i) {
    take_line(m, l ? &l[i] : NULL, (float)(prism_cell(rate) * PR_TAPS + PR_BATCH));
  }
  for (int i = 0; i < 4; ++i) take_line(m, l ? &l[4 + i] : NULL, i < 2 ? 397.0f : 5700.0f);
}

/* One tap in each cell of a grid, anywhere in it and either way up. */
static void prism_draw(hy_reverb* r) {
  r->cell = prism_cell(r->host_rate);
  for (int set = 0; set < PR_SETS; ++set) {
    for (int side = 0; side < 2; ++side) {
      for (int32_t c = 0; c < PR_TAPS; ++c) {
        const float at = 0.5f + 0.5f * draw(&r->random[1]);
        int32_t in = (int32_t)(at * (float)r->cell);
        if (in >= r->cell) in = r->cell - 1;
        r->tap[set][side][c] = c * r->cell + in;
        r->sign[set][side][c] = draw(&r->random[2]) < 0.0f ? -1.0f : 1.0f;
      }
    }
  }
}

static void prism_set(hy_reverb* r) {
  const hy_settings* v = &r->v;
  r->span = (int32_t)((v->size + 0.13f * (1.0f - v->size)) * (float)(PR_TAPS * r->cell));
  const float seconds = (float)r->span / r->rate;
  r->split_low = decay_gain(r, seconds / v->low_multiplier);
  r->split_high = decay_gain(r, seconds / v->high_multiplier);
  r->block2 = hy_svf_set(hy_g(v->crossover, r->rate), HY_ROOT2);
  r->taps = r->span / r->cell;
  const float n = (float)r->taps, frames = n * (float)r->cell;
  const float heard = frames < 0.5f * r->rate ? frames : 0.5f * r->rate;
  r->prism_scale = 1.0f / sqrtf(n * heard / frames);
  r->rate1 = 0.7f / r->rate;
}

/* The taps a batch or more back, for the next frames: all they read is
 * written already. */
static void prism_batch(hy_reverb* r, int32_t set) {
  r->s.batch_at = 0;
  r->s.batch_set = set;
  r->s.batch_span = r->span;
  memset(r->s.batch, 0, sizeof(r->s.batch));
  for (int which = 0; which < 2; ++which) {
    const int32_t s = (set + which) & (PR_SETS - 1);
    for (int side = 0; side < 2; ++side) {
      const hy_line* l = &r->line[2 + side];
      float* restrict out = r->s.batch[which][side];
      for (int32_t c = 0; c < PR_TAPS; ++c) {
        const int32_t delay = r->tap[s][side][c];
        if (delay >= r->span) break;
        if (delay < PR_BATCH) continue;
        const float g = r->sign[s][side][c];
        int32_t from = l->at - delay;
        if (from < 0) from += l->len;
        const int32_t n = l->len - from < PR_BATCH ? l->len - from : PR_BATCH;
        for (int32_t i = 0; i < n; ++i) out[i] += g * l->x[from + i];
        for (int32_t i = n; i < PR_BATCH; ++i) out[i] += g * l->x[i - n];
      }
    }
  }
}

/* One set's taps, once this frame is written: tap 0 is this frame. */
static float prism_sum(const hy_reverb* r, int which, int side, int32_t at) {
  const int32_t s = (r->s.batch_set + which) & (PR_SETS - 1);
  float sum = r->s.batch[which][side][at];
  for (int32_t c = 0; c < PR_TAPS; ++c) {
    const int32_t delay = r->tap[s][side][c];
    if (delay >= PR_BATCH || delay >= r->s.batch_span) break;
    sum += r->sign[s][side][c] * hy_tap(&r->line[2 + side], delay + 1);
  }
  return sum;
}

static void prism_tick(hy_reverb* r, float x[2]) {
  const float set_at = 8.0f * r->s.set_phase;
  int32_t set = (int32_t)set_at;
  if (set > PR_SETS - 1) set = PR_SETS - 1;
  if (r->s.batch_at == PR_BATCH || set != r->s.batch_set || r->span != r->s.batch_span) {
    prism_batch(r, set);
  }
  const float u = hy_sine(phase_next(&r->s.phase, r->rate1)) + 1.0f;
  float in[2];
  for (int side = 0; side < 2; ++side) {
    float c = hy_tap(&r->line[side], r->span);
    if (!r->v.frozen) {
      hy_line* l = &r->line[4 + side];
      c = hy_allpass(l, -0.7f, hy_at(l, 337.0f + 30.0f * u), c);
      if (r->split_low == r->split_high) {
        c *= r->split_low;
      } else {
        const hy_bands one = hy_svf_run(&r->block2, &r->s.svf[side][0], c);
        const float low = hy_svf_run(&r->block2, &r->s.svf[side][1], one.low).low;
        c = r->split_low * low + r->split_high * ((c - 2.8284271f * one.band) - low);
      }
    }
    hy_line* l = &r->line[6 + side];
    c += 0.01f * hy_allpass(l, -0.25f, hy_at(l, 1700.0f + 2000.0f * u), r->s.fb[side]);
    in[side] = x[side] + c;
  }
  for (int side = 0; side < 2; ++side) {
    hy_push(&r->line[side], in[side]);
    hy_push(&r->line[2 + side], PR_LEFT * in[side] + PR_CROSS * in[side ^ 1]);
  }
  float first, second;
  hy_crossfade(set_at - (float)set, &first, &second);
  for (int side = 0; side < 2; ++side) {
    const float y = r->prism_scale * (first * prism_sum(r, 0, side, r->s.batch_at) +
                                      second * prism_sum(r, 1, side, r->s.batch_at));
    r->s.fb[side] = y;
    x[side] = 0.7328245f * y;
  }
  ++r->s.batch_at;
  phase_next(&r->s.set_phase, 0.125f / (float)r->span);
}

/* ---- the one playing ---- */

typedef void (*hy_lines)(hy_share* m, hy_line* l, float rate);
typedef void (*hy_set)(hy_reverb* r);
typedef void (*hy_tick)(hy_reverb* r, float x[2]);

static const struct {
  hy_lines lines;
  hy_set set;
  hy_tick tick;
} kReverbs[HY_TYPES] = {
    [HY_HALL] = {hall_lines, hall_set, hall_tick},
    [HY_QUARTZ] = {quartz_lines, quartz_set, quartz_tick},
    [HY_SHIMMER] = {shimmer_lines, shimmer_set, shimmer_tick},
    [HY_TIDES] = {tides_lines, tides_set, tides_tick},
    [HY_PRISM] = {prism_lines, prism_set, prism_tick},
};

int32_t le_hy_reverb_floats(int32_t rate) {
  int32_t most = 0;
  for (int t = 0; t < HY_TYPES; ++t) {
    hy_share m = {NULL, 0};
    kReverbs[t].lines(&m, NULL, (float)rate);
    if (m.used > most) most = m.used;
  }
  return most;
}

/* Lays out the lines of the reverb that is to play. */
static void lay_out(hy_reverb* r) {
  hy_share m = {r->memory, 0};
  kReverbs[r->v.type].lines(&m, r->line, r->host_rate);
  memset(&r->s, 0, sizeof(r->s));
  r->s.batch_at = PR_BATCH;
  for (int i = 0; i < 4; ++i) r->s.slow[i] = 0.125f * (float)i;
}

void le_hy_reverb_init(hy_reverb* r, float* memory, int32_t rate) {
  r->memory = memory;
  r->host_rate = r->rate = (float)rate;
  r->floats = le_hy_reverb_floats(rate);
  r->random[0] = 0x9e3779b9u;
  r->random[1] = 0x7f4a7c15u;
  r->random[2] = 0x2545f491u;
  r->random[3] = 0xbf58476du;
  prism_draw(r);
  lay_out(r);
}

void le_hy_reverb_forget(hy_reverb* r) {
  r->clearing = r->floats;
  lay_out(r);
}

int le_hy_reverb_clear(hy_reverb* r) {
  if (r->clearing == 0) return 1;
  const int32_t n = r->clearing < HY_CLEAR_FLOATS ? r->clearing : HY_CLEAR_FLOATS;
  r->clearing -= n;
  memset(r->memory + r->clearing, 0, sizeof(float) * (size_t)n);
  return r->clearing == 0;
}

void le_hy_reverb_set(hy_reverb* r, const hy_settings* v, float rate) {
  const int another = v->type != r->v.type;
  r->v = *v;
  r->rate = rate;
  if (another) le_hy_reverb_forget(r);
  kReverbs[v->type].set(r);
}

void le_hy_reverb_tick(hy_reverb* r, float x[2]) {
  if (r->clearing > 0) {
    x[0] = x[1] = 0.0f;
    return;
  }
  kReverbs[r->v.type].tick(r, x);
}
