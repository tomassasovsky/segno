/*
 * instrument_fx_hybrid.c — Hybrid Reverb (instrument_fx.h, SEG-109): an
 * impulse response and one of five reverbs (instrument_fx_hybrid.h), one
 * after the other, side by side or alone, with a pre-delay, an EQ and the
 * sound of old converters.
 */
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "instrument_fx_convolver.h"
#include "instrument_fx_dsp.h"
#include "instrument_fx_hybrid.h"
#include "rt_alloc.h"

/* The most frames it works on at once. */
#define HY_BLOCK 64
#define HY_CLEAR_FLOATS 16384

enum { HY_SERIAL, HY_PARALLEL, HY_REVERB_ONLY, HY_RESPONSE_ONLY };

/* ---- a delay that fades between its times ---- */

typedef struct hy_delay {
  hy_line line[2];
  float at[2]; /* where its two taps are */
  float target;
  float mix, goal, step; /* how much of the second is heard */
  int32_t left, frames;
} hy_delay;

static void delay_time(hy_delay* d, float seconds, float rate) {
  d->target = fx_clamp(seconds * rate - 1.0f, 1.0f, (float)(d->line[0].len - 3)) + 1.0f;
}

static void delay_settle(hy_delay* d, float rate) {
  d->at[0] = d->at[1] = d->target;
  d->frames = (int32_t)(0.025f * rate);
  if (d->frames < 2) d->frames = 2;
  d->mix = d->goal = d->step = 0.0f;
  d->left = 0;
}

static inline void delay_run(hy_delay* d, float feedback, float x[2]) {
  if (d->left == 0) {
    d->goal = 1.0f - d->goal;
    d->at[d->goal == 1.0f] = d->target;
    d->left = d->frames - 1;
    d->step = (d->goal - d->mix) / (float)d->left;
  }
  for (int side = 0; side < 2; ++side) {
    hy_line* l = &d->line[side];
    const float a = hy_at(l, d->at[0]);
    const float y = d->at[0] == d->at[1] ? a : a + d->mix * (hy_at(l, d->at[1]) - a);
    hy_push(l, x[side] + feedback * y);
    x[side] = y;
  }
  --d->left;
  d->mix = d->goal - d->step * (float)d->left;
}

/* ---- the old converters ---- */

/* The points a kernel has a frame, half its length in frames, its centre. */
#define VT_POINTS 16
#define VT_HALF 31
#define VT_CENTRE (VT_POINTS * VT_HALF)
#define VT_LENGTH (2 * VT_CENTRE + 1)
#define VT_TAPS (2 * VT_HALF + 1)
#define VT_STEP 65
#define VT_RING 128
#define VT_LATE 32

typedef struct vt_state {
  float in[2][2 * VT_RING]; /* written twice, so a kernel reads on */
  float out[2][VT_RING];    /* what steps so far add to the frames to come */
  float held[2][VT_RING];
  float now[2];
  hy_svf low[2][8];
} vt_state;

typedef struct vt_clock {
  float rate, share; /* the reduced rate, and a host frame's part of it */
  float phase, before;
  int32_t at; /* the frame, in the rings */
  int32_t tick;
  float levels;
  hy_svf_c low[8];
  float input[VT_TAPS]; /* the kernels at this tick's place */
  float step[VT_STEP];
  float sinc[VT_LENGTH + 3 * VT_POINTS]; /* with a frame of margin before */
  float edge[VT_LENGTH + 5 * VT_POINTS];
} vt_clock;

static const float kVintageRate[5] = {0.0f, 32000.0f, 24000.0f, 16000.0f, 8000.0f};
static const float kVintageLevels[5] = {0.0f, 2048.0f, 512.0f, 256.0f, 128.0f};
static const float kVintageLow[8] = {0.19603428f, 0.5805693f, 0.942794f,  1.2687873f,
                                     1.5454101f,  1.7638577f, 1.9138806f, 1.9903694f};

/* A windowed sinc, scaled in each of its places to pass a steady level, and
 * the step it makes of an edge. */
static void vintage_kernels(vt_clock* c) {
  const double pi = 3.14159265358979323846, beta = 9.5331528;
  double h[VT_LENGTH];
  for (int i = 0; i < VT_LENGTH; ++i) {
    const double x = (double)(i - VT_CENTRE) / VT_POINTS;
    const double w = (double)(i - VT_CENTRE) / VT_CENTRE;
    h[i] = (i == VT_CENTRE ? 1.0 : le_sin(pi * x) / (pi * x)) * fx_bessel(beta * sqrt(1.0 - w * w)) /
           fx_bessel(beta);
  }
  for (int p = 0; p < VT_POINTS; ++p) {
    double sum = 0.0;
    for (int i = p; i < VT_LENGTH - 1; i += VT_POINTS) sum += h[i];
    for (int i = p; i < VT_LENGTH - 1; i += VT_POINTS) {
      c->sinc[VT_POINTS + i] = (float)(h[i] / sum);
    }
  }
  /* before the kernel nothing, after it the whole step */
  const int before = 2 * VT_POINTS;
  for (int i = before + VT_LENGTH; i < before + VT_LENGTH + 3 * VT_POINTS; ++i) c->edge[i] = 1.0f;
  double level = 0.5;
  c->edge[before + VT_CENTRE] = 0.5f;
  for (int i = VT_CENTRE + 1; i < VT_LENGTH; ++i) {
    level += 0.5 * (h[i - 1] + h[i]) / VT_POINTS;
    c->edge[before + i] = (float)level;
    c->edge[before + 2 * VT_CENTRE - i] = (float)(1.0 - level);
  }
}

static void vintage_set(vt_clock* c, int32_t setting, float host) {
  if (setting == 0) return;
  c->rate = kVintageRate[setting] < 0.99f * host ? kVintageRate[setting] : 0.99f * host;
  c->share = c->rate / host;
  c->levels = kVintageLevels[setting];
  const float g = hy_g(c->rate < 0.48f * host ? c->rate : 0.48f * host, host);
  for (int i = 0; i < 8; ++i) c->low[i] = hy_svf_set(g, kVintageLow[i]);
}

/* The next host frame, and the kernels when a reduced one falls in it. */
static void vintage_next(vt_clock* c) {
  float before = c->before;
  const float now = c->phase;
  c->before = now;
  c->phase = now + c->share;
  if (c->phase >= 1.0f) c->phase -= 1.0f;
  c->at = (c->at + 1) & (VT_RING - 1);
  if (now <= before) before -= 1.0f;
  c->tick = before < 0.0f && now >= 0.0f;
  if (!c->tick) return;
  const float f = now / (now - before);
  const float q = (float)VT_POINTS * f;
  const int32_t p = (int32_t)q;
  const float r = q - (float)p;
  /* the cubic of hy_read, as weights */
  const float w0 = 0.5f * r * (r * (2.0f - r) - 1.0f);
  const float w1 = 1.0f + 0.5f * r * r * (3.0f * r - 5.0f);
  const float w2 = 0.5f * r * (r * (4.0f - 3.0f * r) + 1.0f);
  const float w3 = 0.5f * r * r * (r - 1.0f);
  for (int j = 0; j < VT_TAPS; ++j) {
    const float* h = c->sinc + VT_POINTS + 2 * VT_CENTRE - j * VT_POINTS + p;
    c->input[j] = w0 * h[-1] + w1 * h[0] + w2 * h[1] + w3 * h[2];
  }
  for (int j = 0; j < VT_STEP; ++j) {
    const float* b = c->edge + 2 * VT_POINTS + VT_CENTRE + (j - VT_LATE) * VT_POINTS + p;
    c->step[j] = w0 * b[-1] + w1 * b[0] + w2 * b[1] + w3 * b[2] - (j >= VT_LATE ? 1.0f : 0.0f);
  }
}

/* A frame through the converters, and through `reverb` between them. */
static void vintage_run(const vt_clock* c, vt_state* s, hy_reverb* reverb, float x[2]) {
  for (int side = 0; side < 2; ++side) {
    s->in[side][c->at] = s->in[side][c->at + VT_RING] = x[side];
  }
  if (c->tick) {
    float y[2];
    for (int side = 0; side < 2; ++side) {
      const float* newest = s->in[side] + c->at + VT_RING;
      float z = 0.0f;
      for (int j = 0; j < VT_TAPS; ++j) z += newest[-j] * c->input[j];
      z = fx_clamp(z * c->levels, -c->levels, c->levels - 1.0f);
      y[side] = (float)(int32_t)(z < 0.0f ? z - 0.5f : z + 0.5f) / c->levels;
    }
    if (reverb != NULL) le_hy_reverb_tick(reverb, y);
    for (int side = 0; side < 2; ++side) {
      const float by = y[side] - s->now[side];
      s->now[side] = y[side];
      for (int j = 0; j < VT_STEP; ++j) {
        s->out[side][(c->at + j) & (VT_RING - 1)] += by * c->step[j];
      }
    }
  }
  for (int side = 0; side < 2; ++side) {
    s->held[side][c->at] = s->now[side];
    float y = s->held[side][(c->at - VT_LATE) & (VT_RING - 1)] + s->out[side][c->at];
    s->out[side][c->at] = 0.0f;
    for (int i = 0; i < 8; ++i) y = hy_svf_run(&c->low[i], &s->low[side][i], y).low;
    x[side] = y;
  }
}

/* ---- the EQ ---- */

/* A cut of up to 16 poles, or a shelf. */
typedef struct eq_end {
  int32_t shelf, pairs, single;
  hy_svf_c c[8];
  float pole;
  float low, band, high; /* what a shelf takes of each */
} eq_end;

typedef struct eq_state {
  hy_svf s[8];
  float pole;
} eq_state;

static const int32_t kSlopes[10] = {1, 2, 3, 4, 6, 8, 10, 12, 14, 16};

static void end_set(eq_end* e, int is_high, float type, float hz, float gain, float slope,
                    float rate) {
  const float g = hy_g(hz, rate);
  e->shelf = type != 0.0f;
  if (e->shelf) {
    const float quarter = sqrtf(sqrtf(gain));
    e->pairs = 1;
    e->single = 0;
    e->c[0] = hy_svf_set(is_high ? g * quarter : g / quarter, HY_ROOT2);
    e->low = is_high ? 1.0f : gain;
    e->band = sqrtf(gain) * HY_ROOT2;
    e->high = is_high ? gain : 1.0f;
    return;
  }
  const int32_t order = kSlopes[(int32_t)slope];
  e->pairs = order / 2;
  e->single = order & 1;
  for (int32_t j = 0; j < e->pairs; ++j) {
    const float turn = 3.1415927f * (float)(order + 1 + 2 * j) / (float)(2 * order);
    e->c[j] = hy_svf_set(g, -2.0f * le_cosf(turn));
  }
  e->pole = hy_pole_set(g);
}

static inline float end_run(const eq_end* e, eq_state* s, int is_high, float x) {
  if (e->shelf) {
    const hy_bands b = hy_svf_run(&e->c[0], &s->s[0], x);
    return e->low * b.low + e->band * b.band + e->high * b.high;
  }
  for (int32_t i = 0; i < e->pairs; ++i) {
    const hy_bands b = hy_svf_run(&e->c[i], &s->s[i], x);
    x = is_high ? b.low : b.high;
  }
  if (e->single) {
    const float low = hy_pole(e->pole, &s->pole, x);
    x = is_high ? low : x - low;
  }
  return x;
}

typedef struct eq_peak {
  hy_svf_c c;
  float band; /* what it takes of the band */
} eq_peak;

static void peak_set(eq_peak* p, float hz, float gain, float q, float rate) {
  const float k = 1.0f / (q * sqrtf(gain));
  p->c = hy_svf_set(hy_g(hz, rate), k);
  p->band = gain * k;
}

/* ---- the device ---- */

typedef struct fx_hybrid {
  fx_glide glide;
  float rate, bpm;
  le_fx_convolver* response; /* NULL: none, which is silent */
  float* memory;             /* the two delays', then the reverb's */
  int32_t delay_floats;
  int32_t cleared; /* how much of the delays' a reset has cleared so far */
  int32_t wiping;  /* a reset under way: the parts still to clear */
  /* what the settings make */
  int32_t routing, vintage, eq_on, eq_first, mono_bass;
  float send, feedback, blend, width, dry, wet;
  eq_end low, high;
  eq_peak peak[2];
  hy_svf_c bass;
  /* its sound */
  hy_delay before, after; /* the pre-delay, and the reverb's own */
  hy_reverb reverb;
  vt_clock clock;
  vt_state around, beside; /* the converters of the reverb and the response */
  eq_state low_s[2], high_s[2];
  hy_svf peak_s[2][2];
  hy_svf bass_s;
} fx_hybrid;

static int32_t delay_frames(int32_t rate, int32_t seconds) { return seconds * rate + 4; }

static int32_t delays_floats(int32_t rate) {
  return 2 * delay_frames(rate, 4) + 2 * delay_frames(rate, 1);
}

static size_t hybrid_size(int32_t sample_rate) {
  return sizeof(fx_hybrid) +
         sizeof(float) *
             ((size_t)delays_floats(sample_rate) + (size_t)le_hy_reverb_floats(sample_rate));
}

static float hybrid_default(int32_t p) {
  switch (p) {
    case LE_IFX_HYBRID_ON:
    case LE_IFX_HYBRID_IR_SHAPED:
    case LE_IFX_HYBRID_IR_SIZE:
    case LE_IFX_HYBRID_DIFFUSION:
    case LE_IFX_HYBRID_BASS_MULTIPLIER:
    case LE_IFX_HYBRID_HIGH_MULTIPLIER:
    case LE_IFX_HYBRID_LOW_MULTIPLIER:
    case LE_IFX_HYBRID_EQ_ON:
    case LE_IFX_HYBRID_LOW_GAIN:
    case LE_IFX_HYBRID_LOW_SLOPE:
    case LE_IFX_HYBRID_PEAK1_GAIN:
    case LE_IFX_HYBRID_PEAK2_GAIN:
    case LE_IFX_HYBRID_HIGH_TYPE:
    case LE_IFX_HYBRID_HIGH_GAIN:
    case LE_IFX_HYBRID_SEND:
    case LE_IFX_HYBRID_ROUTING:
    case LE_IFX_HYBRID_STEREO_WIDTH:
      return 1.0f;
    case LE_IFX_HYBRID_PRE_DELAY:
      return 0.01f;
    case LE_IFX_HYBRID_PRE_DELAY_SIXTEENTHS:
      return 2.0f;
    case LE_IFX_HYBRID_IR_DECAY:
      return 20.0f;
    case LE_IFX_HYBRID_DECAY:
      return 3.5f;
    case LE_IFX_HYBRID_SIZE:
    case LE_IFX_HYBRID_DAMPING:
    case LE_IFX_HYBRID_MODULATION:
    case LE_IFX_HYBRID_SHAPE:
    case LE_IFX_HYBRID_SHIMMER:
    case LE_IFX_HYBRID_TIDES_AMOUNT:
    case LE_IFX_HYBRID_TIDES_WAVEFORM:
    case LE_IFX_HYBRID_LOW_DAMPING:
    case LE_IFX_HYBRID_DISTANCE:
    case LE_IFX_HYBRID_BLEND:
    case LE_IFX_HYBRID_DRY_WET:
      return 0.5f;
    case LE_IFX_HYBRID_BASS_CROSSOVER:
      return 440.0f;
    case LE_IFX_HYBRID_PITCH_SHIFT:
      return 12.0f;
    case LE_IFX_HYBRID_TIDES_RATE:
      return 22.0f;
    case LE_IFX_HYBRID_TIDES_PHASE_OFFSET:
      return 90.0f;
    case LE_IFX_HYBRID_CROSSOVER:
      return 800.0f;
    case LE_IFX_HYBRID_LOW_FREQUENCY:
      return 80.0f;
    case LE_IFX_HYBRID_PEAK1_FREQUENCY:
      return 700.0f;
    case LE_IFX_HYBRID_PEAK2_FREQUENCY:
      return 1500.0f;
    case LE_IFX_HYBRID_PEAK1_Q:
    case LE_IFX_HYBRID_PEAK2_Q:
      return 0.70710677f;
    case LE_IFX_HYBRID_HIGH_FREQUENCY:
      return 5000.0f;
    case LE_IFX_HYBRID_HIGH_SLOPE:
      return 4.0f;
    default:
      return 0.0f;
  }
}

static float hybrid_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_HYBRID_ON:
    case LE_IFX_HYBRID_PRE_DELAY_SYNC:
    case LE_IFX_HYBRID_IR_SHAPED:
    case LE_IFX_HYBRID_FREEZE:
    case LE_IFX_HYBRID_FREEZE_IN:
    case LE_IFX_HYBRID_EQ_ON:
    case LE_IFX_HYBRID_EQ_PRE:
    case LE_IFX_HYBRID_LOW_TYPE:
    case LE_IFX_HYBRID_HIGH_TYPE:
    case LE_IFX_HYBRID_BASS_MONO:
      return fx_switch(v);
    case LE_IFX_HYBRID_PRE_DELAY:
      return fx_clamp(v, 0.0f, 4.0f);
    case LE_IFX_HYBRID_PRE_DELAY_SIXTEENTHS:
      return fx_choice(v, 16.0f);
    case LE_IFX_HYBRID_FEEDBACK:
    case LE_IFX_HYBRID_FEEDBACK_SYNCED:
      return fx_clamp(v, 0.0f, 0.95f);
    case LE_IFX_HYBRID_IR_ATTACK:
      return fx_clamp(v, 0.0f, 3.0f);
    case LE_IFX_HYBRID_IR_DECAY:
      return fx_clamp(v, 0.02f, 20.0f);
    case LE_IFX_HYBRID_IR_SIZE:
      return fx_clamp(v, 0.2f, 5.0f);
    case LE_IFX_HYBRID_TYPE:
    case LE_IFX_HYBRID_VINTAGE:
      return fx_choice(v, 4.0f);
    case LE_IFX_HYBRID_ROUTING:
      return fx_choice(v, 3.0f);
    case LE_IFX_HYBRID_DECAY:
      return fx_clamp(v, 0.1f, 60.0f);
    case LE_IFX_HYBRID_BASS_MULTIPLIER:
    case LE_IFX_HYBRID_LOW_GAIN:
    case LE_IFX_HYBRID_PEAK1_GAIN:
    case LE_IFX_HYBRID_PEAK2_GAIN:
    case LE_IFX_HYBRID_HIGH_GAIN:
      return fx_clamp(v, 0.25f, 4.0f);
    case LE_IFX_HYBRID_BASS_CROSSOVER:
      return fx_clamp(v, 80.0f, 1000.0f);
    case LE_IFX_HYBRID_PITCH_SHIFT:
      return fx_clamp(v, -12.0f, 12.0f);
    case LE_IFX_HYBRID_TIDES_RATE:
      return fx_choice(v, 29.0f);
    case LE_IFX_HYBRID_TIDES_PHASE_OFFSET:
      return fx_clamp(v, 0.0f, 180.0f);
    case LE_IFX_HYBRID_HIGH_MULTIPLIER:
    case LE_IFX_HYBRID_LOW_MULTIPLIER:
      return fx_clamp(v, 0.1f, 5.0f);
    case LE_IFX_HYBRID_CROSSOVER:
      return fx_clamp(v, 400.0f, 5500.0f);
    case LE_IFX_HYBRID_LOW_FREQUENCY:
    case LE_IFX_HYBRID_PEAK1_FREQUENCY:
    case LE_IFX_HYBRID_PEAK2_FREQUENCY:
    case LE_IFX_HYBRID_HIGH_FREQUENCY:
      return fx_clamp(v, 20.0f, 20000.0f);
    case LE_IFX_HYBRID_PEAK1_Q:
    case LE_IFX_HYBRID_PEAK2_Q:
      return fx_clamp(v, 0.1f, 4.0f);
    case LE_IFX_HYBRID_LOW_SLOPE:
    case LE_IFX_HYBRID_HIGH_SLOPE:
      return fx_choice(v, 9.0f);
    case LE_IFX_HYBRID_STEREO_WIDTH:
      return fx_clamp(v, 0.0f, 2.0f);
    default:
      return fx_clamp(v, 0.0f, 1.0f);
  }
}

static int hybrid_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_HYBRID_ON:
    case LE_IFX_HYBRID_PRE_DELAY_SYNC:
    case LE_IFX_HYBRID_PRE_DELAY_SIXTEENTHS:
    case LE_IFX_HYBRID_IR_SHAPED:
    case LE_IFX_HYBRID_TYPE:
    case LE_IFX_HYBRID_FREEZE:
    case LE_IFX_HYBRID_FREEZE_IN:
    case LE_IFX_HYBRID_TIDES_RATE:
    case LE_IFX_HYBRID_EQ_ON:
    case LE_IFX_HYBRID_EQ_PRE:
    case LE_IFX_HYBRID_LOW_TYPE:
    case LE_IFX_HYBRID_LOW_SLOPE:
    case LE_IFX_HYBRID_HIGH_TYPE:
    case LE_IFX_HYBRID_HIGH_SLOPE:
    case LE_IFX_HYBRID_ROUTING:
    case LE_IFX_HYBRID_VINTAGE:
    case LE_IFX_HYBRID_BASS_MONO:
      return 1;
    default:
      return 0;
  }
}

/* Tides' rate 0..29, in the order of its length: from eight bars down, each
 * with its dotted and triplet beside it. */
static float tides_hz(int32_t rate, float bpm) {
  static const float kBeats[3] = {2.0f / 3.0f, 1.0f, 1.5f};
  int32_t j = rate;
  if (rate % 3 == 2 && rate < 29) ++j;
  if (rate % 3 == 0 && rate > 0) --j;
  return bpm / (240.0f * kBeats[j % 3] * fx_exp2((float)(j / 3 - 7)));
}

static void hybrid_apply(fx_hybrid* h) {
  const float* v = h->glide.now;
  h->routing = (int32_t)v[LE_IFX_HYBRID_ROUTING];
  h->vintage = (int32_t)v[LE_IFX_HYBRID_VINTAGE];
  h->eq_on = v[LE_IFX_HYBRID_EQ_ON] != 0.0f;
  h->eq_first = v[LE_IFX_HYBRID_EQ_PRE] != 0.0f && h->routing != HY_RESPONSE_ONLY;
  h->mono_bass = v[LE_IFX_HYBRID_BASS_MONO] != 0.0f;
  h->send = v[LE_IFX_HYBRID_SEND];
  h->blend = v[LE_IFX_HYBRID_BLEND];
  h->width = v[LE_IFX_HYBRID_STEREO_WIDTH];
  hy_crossfade(v[LE_IFX_HYBRID_DRY_WET], &h->dry, &h->wet);
  const int synced = v[LE_IFX_HYBRID_PRE_DELAY_SYNC] != 0.0f;
  h->feedback = v[synced ? LE_IFX_HYBRID_FEEDBACK_SYNCED : LE_IFX_HYBRID_FEEDBACK];
  delay_time(&h->before,
             synced ? 240.0f / h->bpm * v[LE_IFX_HYBRID_PRE_DELAY_SIXTEENTHS] / 16.0f
                    : v[LE_IFX_HYBRID_PRE_DELAY],
             h->rate);
  delay_time(&h->after, v[LE_IFX_HYBRID_DELAY], h->rate);
  vintage_set(&h->clock, h->vintage, h->rate);
  end_set(&h->low, 0, v[LE_IFX_HYBRID_LOW_TYPE], v[LE_IFX_HYBRID_LOW_FREQUENCY],
          v[LE_IFX_HYBRID_LOW_GAIN], v[LE_IFX_HYBRID_LOW_SLOPE], h->rate);
  end_set(&h->high, 1, v[LE_IFX_HYBRID_HIGH_TYPE], v[LE_IFX_HYBRID_HIGH_FREQUENCY],
          v[LE_IFX_HYBRID_HIGH_GAIN], v[LE_IFX_HYBRID_HIGH_SLOPE], h->rate);
  peak_set(&h->peak[0], v[LE_IFX_HYBRID_PEAK1_FREQUENCY], v[LE_IFX_HYBRID_PEAK1_GAIN],
           v[LE_IFX_HYBRID_PEAK1_Q], h->rate);
  peak_set(&h->peak[1], v[LE_IFX_HYBRID_PEAK2_FREQUENCY], v[LE_IFX_HYBRID_PEAK2_GAIN],
           v[LE_IFX_HYBRID_PEAK2_Q], h->rate);
  const hy_settings s = {
      .type = (int32_t)v[LE_IFX_HYBRID_TYPE],
      .frozen = v[LE_IFX_HYBRID_FREEZE] != 0.0f,
      .decay = v[LE_IFX_HYBRID_DECAY],
      .size = v[LE_IFX_HYBRID_SIZE],
      .damping = v[LE_IFX_HYBRID_DAMPING],
      .diffusion = v[LE_IFX_HYBRID_DIFFUSION],
      .modulation = v[LE_IFX_HYBRID_MODULATION],
      .shape = v[LE_IFX_HYBRID_SHAPE],
      .bass_multiplier = v[LE_IFX_HYBRID_BASS_MULTIPLIER],
      .bass_crossover = v[LE_IFX_HYBRID_BASS_CROSSOVER],
      .shimmer = v[LE_IFX_HYBRID_SHIMMER],
      .pitch = v[LE_IFX_HYBRID_PITCH_SHIFT],
      .tides_amount = v[LE_IFX_HYBRID_TIDES_AMOUNT],
      .tides_hz = tides_hz((int32_t)v[LE_IFX_HYBRID_TIDES_RATE], h->bpm),
      .tides_wave = v[LE_IFX_HYBRID_TIDES_WAVEFORM],
      .tides_offset = v[LE_IFX_HYBRID_TIDES_PHASE_OFFSET],
      .low_damping = v[LE_IFX_HYBRID_LOW_DAMPING],
      .distance = v[LE_IFX_HYBRID_DISTANCE],
      .high_multiplier = v[LE_IFX_HYBRID_HIGH_MULTIPLIER],
      .low_multiplier = v[LE_IFX_HYBRID_LOW_MULTIPLIER],
      .crossover = v[LE_IFX_HYBRID_CROSSOVER],
  };
  le_hy_reverb_set(&h->reverb, &s, h->vintage != 0 ? h->clock.rate : h->rate);
}

static void hybrid_init(void* d, int32_t sample_rate, const float* v) {
  fx_hybrid* h = (fx_hybrid*)d;
  h->rate = (float)sample_rate;
  h->bpm = 120.0f;
  h->memory = (float*)(h + 1);
  h->delay_floats = delays_floats(sample_rate);
  float* at = h->memory;
  for (int i = 0; i < 4; ++i) {
    const int32_t len = delay_frames(sample_rate, i < 2 ? 4 : 1);
    (i < 2 ? &h->before : &h->after)->line[i & 1] = (hy_line){at, len, 0};
    at += len;
  }
  vintage_kernels(&h->clock);
  h->bass = hy_svf_set(hy_g(180.0f, h->rate), HY_ROOT2);
  le_hy_reverb_init(&h->reverb, at, sample_rate);
  fx_glide_init(&h->glide, sample_rate, v, LE_IFX_HYBRID_PARAMS);
  hybrid_apply(h);
  h->reverb.clearing = 0; /* its memory is zeroed */
  delay_settle(&h->before, h->rate);
  delay_settle(&h->after, h->rate);
}

static void hybrid_set_values(void* d, const float* v) {
  fx_glide_to(&((fx_hybrid*)d)->glide, v, hybrid_jumps);
}

static void hybrid_set_tempo(void* d, float bpm) {
  fx_hybrid* h = (fx_hybrid*)d;
  if (bpm == h->bpm) return;
  h->bpm = bpm;
  hybrid_apply(h);
}

/* ---- the response ---- */

/* e^x - 1, small at a small x, so that a long decay keeps its length. */
static float decay_less_one(float x) {
  x *= 1.442695f;
  const float whole = floorf(x + 0.5f), f = x - whole;
  const float power = fx_exp2(whole);
  return power - 1.0f +
         power * f * (((0.009600587f * f + 0.055952948f) * f + 0.24024054f) * f + 0.6931186f);
}

/* What the settings make of a sound, before it is made. */
typedef struct hy_shape {
  int shaped;
  float size, by;
  int32_t attack, decay, frames;
} hy_shape;

static hy_shape shape_of(int32_t sample_rate, const float* v, const le_inst_fx_sound* sound) {
  hy_shape p = {.shaped = v[LE_IFX_HYBRID_IR_SHAPED] != 0.0f};
  p.size = p.shaped ? v[LE_IFX_HYBRID_IR_SIZE] : 1.0f;
  p.by = (float)sample_rate / (float)sound->sample_rate * p.size;
  float length = truncf((float)sound->frames * p.by);
  if (length < 1.0f) length = 1.0f;
  p.attack = (int32_t)((float)sample_rate * v[LE_IFX_HYBRID_IR_ATTACK] + 0.5f);
  p.decay = (int32_t)((float)sample_rate * v[LE_IFX_HYBRID_IR_DECAY] + 0.5f);
  const float most = p.shaped ? (float)(p.attack + p.decay) : 30.0f * (float)sample_rate;
  if (length > most) length = most;
  p.frames = (int32_t)length;
  return p;
}

/* `sound` as the settings shape it, at the engine's rate: one channel after
 * another, for the caller to free. */
static float* shape_response(int32_t sample_rate, const float* v, const le_inst_fx_sound* sound,
                             int32_t* frames) {
  const hy_shape p = shape_of(sample_rate, v, sound);
  const int shaped = p.shaped;
  const float size = p.size, by = p.by;
  const int32_t attack = p.attack, decay = p.decay, n = p.frames, channels = sound->channels;
  float* out = (float*)malloc(sizeof(float) * (size_t)n * (size_t)channels);
  if (out == NULL) return NULL;
  float loudest = 0.0f;
  for (int32_t c = 0; c < channels; ++c) {
    const float* in = sound->samples + (size_t)c * (size_t)sound->frames;
    float* y = out + (size_t)c * (size_t)n;
    if (size == 1.0f && by != 1.0f) {
      for (int32_t i = 0; i < n; ++i) {
        const float at = (float)i / by;
        const int32_t k = (int32_t)at;
        const float f = at - (float)k;
#define HY_IN(j) ((j) >= 0 && (j) < sound->frames ? in[j] : 0.0f)
        const float a = HY_IN(k - 1), b = HY_IN(k), e = HY_IN(k + 1), g = HY_IN(k + 2);
#undef HY_IN
        y[i] = b + f * 0.5f *
                       ((e - a) + f * (2.0f * a - 5.0f * b + 4.0f * e - g +
                                       f * (3.0f * (b - e) + g - a)));
      }
    } else {
      for (int32_t i = 0; i < n; ++i) {
        const int32_t k = (int32_t)((float)i / by);
        y[i] = in[k < sound->frames ? k : sound->frames - 1];
      }
    }
    /* a damaged file's */
    for (int32_t i = 0; i < n; ++i) {
      if (!isfinite(y[i])) y[i] = 0.0f;
    }
    if (shaped) {
      const float rise = 1.0f / (float)((attack > 2 ? attack : 2) - 1);
      float g = 0.0f;
      for (int32_t i = 0; i < n && i < attack; ++i) {
        y[i] *= g;
        g += rise;
      }
      const float keep = 1.0f + decay_less_one(-1.0f / (0.2f * (float)decay));
      g = keep;
      for (int32_t i = attack; i < n; ++i) {
        y[i] *= g;
        g *= keep;
      }
    }
    float energy = 0.0f;
    for (int32_t i = 0; i < n; ++i) energy += y[i] * y[i];
    if (energy > loudest) loudest = energy;
  }
  const float norm = sqrtf(loudest) > 1e-6f ? sqrtf(loudest) : 1e-6f;
  const float gain = 1.0f / (sqrtf(2.0f * (float)((channels + 1) / 2)) * norm);
  for (size_t i = 0; i < (size_t)n * (size_t)channels; ++i) out[i] *= gain;
  *frames = n;
  return out;
}

static size_t hybrid_load_bytes(int32_t sample_rate, const float* v,
                                const le_inst_fx_sound* sound) {
  const int32_t frames = shape_of(sample_rate, v, sound).frames;
  return le_fx_convolver_bytes(frames, sound->channels) +
         (size_t)frames * (size_t)sound->channels * sizeof(float);
}

static void* hybrid_load(int32_t sample_rate, const float* v, const le_inst_fx_sound* sound) {
  int32_t frames = 0;
  float* h = shape_response(sample_rate, v, sound, &frames);
  if (h == NULL) return NULL;
  le_fx_convolver* c = le_fx_convolver_new(h, frames, sound->channels);
  free(h);
  return c;
}

static void hybrid_give(void* d, void* loaded) {
  ((fx_hybrid*)d)->response = (le_fx_convolver*)loaded;
}

/* ---- the sound ---- */

static int hybrid_reset(void* d) {
  fx_hybrid* h = (fx_hybrid*)d;
  if (h->wiping == 0) {
    h->wiping = 4;
    h->cleared = 0;
    le_hy_reverb_forget(&h->reverb);
    h->clock.at = 0;
    h->clock.phase = h->clock.before = 0.0f;
    memset(&h->around, 0, sizeof(h->around));
    memset(&h->beside, 0, sizeof(h->beside));
    memset(h->low_s, 0, sizeof(h->low_s));
    memset(h->high_s, 0, sizeof(h->high_s));
    memset(h->peak_s, 0, sizeof(h->peak_s));
    memset(&h->bass_s, 0, sizeof(h->bass_s));
  }
  switch (h->wiping) {
    case 4: {
      const int32_t left = h->delay_floats - h->cleared;
      const int32_t n = left < HY_CLEAR_FLOATS ? left : HY_CLEAR_FLOATS;
      memset(h->memory + h->cleared, 0, sizeof(float) * (size_t)n);
      h->cleared += n;
      if (h->cleared == h->delay_floats) --h->wiping;
      break;
    }
    case 3:
      if (le_hy_reverb_clear(&h->reverb)) --h->wiping;
      break;
    case 2:
      if (h->response == NULL || le_fx_convolver_reset(h->response)) --h->wiping;
      break;
    default:
      delay_settle(&h->before, h->rate);
      delay_settle(&h->after, h->rate);
      h->wiping = 0;
      return 1;
  }
  return 0;
}

static void eq_run(fx_hybrid* h, float x[2]) {
  for (int side = 0; side < 2; ++side) {
    float y = end_run(&h->low, &h->low_s[side], 0, x[side]);
    for (int i = 0; i < 2; ++i) {
      const hy_bands b = hy_svf_run(&h->peak[i].c, &h->peak_s[side][i], y);
      y = b.low + h->peak[i].band * b.band + b.high;
    }
    x[side] = end_run(&h->high, &h->high_s[side], 1, y);
  }
}

/* The reverb with its delay, and the converters around it. */
static inline void reverb_run(fx_hybrid* h, float in, float x[2]) {
  delay_run(&h->after, 0.0f, x);
  x[0] *= in;
  x[1] *= in;
  if (h->vintage != 0) {
    vintage_run(&h->clock, &h->around, &h->reverb, x);
  } else {
    le_hy_reverb_tick(&h->reverb, x);
  }
}

static void hybrid_block(fx_hybrid* h, float* left, float* right, int32_t frames) {
  float xl[HY_BLOCK], xr[HY_BLOCK], hl[HY_BLOCK], hr[HY_BLOCK];
  for (int32_t i = 0; i < frames; ++i) {
    float x[2] = {left[i] * h->send, right[i] * h->send};
    delay_run(&h->before, h->feedback, x);
    xl[i] = x[0];
    xr[i] = x[1];
  }
  if (h->routing != HY_REVERB_ONLY) {
    if (h->response != NULL) {
      le_fx_convolver_process(h->response, xl, xr, hl, hr, frames);
    } else {
      memset(hl, 0, sizeof(hl));
      memset(hr, 0, sizeof(hr));
    }
  }
  const float* now = h->glide.now;
  const float in = h->reverb.v.frozen && now[LE_IFX_HYBRID_FREEZE_IN] == 0.0f ? 0.0f : 1.0f;
  const int eq_first = h->eq_on && h->eq_first, eq_last = h->eq_on && !h->eq_first;
  for (int32_t i = 0; i < frames; ++i) {
    if (h->vintage != 0) vintage_next(&h->clock);
    float y[2] = {0.0f, 0.0f}, c[2] = {0.0f, 0.0f};
    if (h->routing != HY_REVERB_ONLY) {
      c[0] = hl[i];
      c[1] = hr[i];
    }
    if (h->routing != HY_RESPONSE_ONLY) {
      y[0] = h->routing == HY_SERIAL ? c[0] : xl[i];
      y[1] = h->routing == HY_SERIAL ? c[1] : xr[i];
      if (eq_first) eq_run(h, y);
      reverb_run(h, in, y);
    }
    if (h->routing != HY_REVERB_ONLY && h->vintage != 0) {
      vintage_run(&h->clock, &h->beside, NULL, c);
    }
    if (h->routing == HY_RESPONSE_ONLY) {
      y[0] = c[0];
      y[1] = c[1];
    } else if (h->routing != HY_REVERB_ONLY) {
      y[0] = h->blend * y[0] + (1.0f - h->blend) * c[0];
      y[1] = h->blend * y[1] + (1.0f - h->blend) * c[1];
    }
    if (eq_last) eq_run(h, y);
    const float mid = 0.5f * (y[0] + y[1]);
    float side = 0.5f * h->width * (y[0] - y[1]);
    if (h->mono_bass) side = hy_svf_run(&h->bass, &h->bass_s, side).high;
    left[i] = h->dry * left[i] + h->wet * (mid + side);
    right[i] = h->dry * right[i] + h->wet * (mid - side);
  }
}

static void hybrid_process(void* d, float* left, float* right, int32_t frames) {
  fx_hybrid* h = (fx_hybrid*)d;
  /* another reverb's memory, a piece a block */
  le_hy_reverb_clear(&h->reverb);
  for (int32_t at = 0; at < frames;) {
    int moved = 0;
    int32_t n = frames - at < HY_BLOCK ? frames - at : HY_BLOCK;
    n = fx_glide_run(&h->glide, n, &moved);
    if (moved) hybrid_apply(h);
    hybrid_block(h, left + at, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_hybrid = {
    .id = LE_INST_FX_HYBRID,
    .params = LE_IFX_HYBRID_PARAMS,
    .size = hybrid_size,
    .def = hybrid_default,
    .clamp = hybrid_clamp,
    .init = hybrid_init,
    .load = hybrid_load,
    .load_bytes = hybrid_load_bytes,
    .give = hybrid_give,
    .set_values = hybrid_set_values,
    .set_tempo = hybrid_set_tempo,
    .reset = hybrid_reset,
    .process = hybrid_process,
};
