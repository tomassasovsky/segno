/*
 * instrument_fx_vocoder.c — the Vocoder after an instrument (SEG-109,
 * LE_INST_FX_VOCODER in instrument_fx.h): 4 to 40 bands follow the level of
 * the sound, and each lets the same band of a carrier through, which is noise
 * or the sound itself. Hisses, which the bands would lose, can come back as
 * noise. The bands run four at a time.
 */
#include "instrument_fx_dsp.h"

enum { VOC_NOISE = 0, VOC_SOUND = 2 };
enum { VOC_MONO = 0, VOC_STEREO, VOC_APART };

#define VOC_BANDS 40
#define VOC_NO_HISS 0.00031623f

/* Two band-passes in a row for each band. */
typedef struct voc_bank {
  float b0[2][VOC_BANDS], a1[2][VOC_BANDS], a2[2][VOC_BANDS];
} voc_bank;

/* The last two frames into the first, between them, and out. */
typedef struct voc_ring {
  float now[3][VOC_BANDS], before[3][VOC_BANDS];
} voc_ring;

typedef struct voc_follower {
  float rise[VOC_BANDS], held[VOC_BANDS], out[VOC_BANDS];
} voc_follower;

/* How loud each band of the carrier is by itself. */
typedef struct voc_evener {
  voc_ring ring;
  float last[VOC_BANDS], rise[VOC_BANDS], held[VOC_BANDS];
} voc_evener;

typedef struct voc_noise {
  uint32_t seed;
  float phase, rate, rest, gain; /* `rest`: how rarely it sounds, -1 always */
  float held[2];
} voc_noise;

/* Tells a hiss from a tone, one side. */
typedef struct voc_hiss {
  float low[4], high[4];
  float lows, highs, amount;
} voc_hiss;

typedef struct vocoder {
  fx_glide v;
  float rate;
  int32_t bands;
  voc_bank follow, carry;
  float level[VOC_BANDS];
  float attack, release, gate;
  float even_rise, even_fall;
  fx_biquad low, high;
  float low_weight, high_weight, hiss_fast, hiss_slow, hiss_level;
  float gain, goal, gain_keep;
  voc_ring followed[2], carried[2];
  voc_follower levels[2];
  voc_evener evener[2];
  voc_hiss hiss[2];
  voc_noise noise, breath;
} vocoder;

static size_t voc_size(int32_t rate) {
  (void)rate;
  return sizeof(vocoder);
}

static float voc_default(int32_t p) {
  switch (p) {
    case LE_IFX_VOC_BANDS:
      return 4.0f;
    case LE_IFX_VOC_LOW:
      return 80.0f;
    case LE_IFX_VOC_HIGH:
      return 12000.0f;
    case LE_IFX_VOC_FORMANT:
    case LE_IFX_VOC_RETRO:
    case LE_IFX_VOC_OUTPUT:
    case LE_IFX_VOC_UNVOICED_SLOW:
    case LE_IFX_VOC_CARRIER:
    case LE_IFX_VOC_ENHANCE:
      return 0.0f;
    case LE_IFX_VOC_GATE:
      return -60.0f;
    case LE_IFX_VOC_RELEASE:
      return 150.0f;
    case LE_IFX_VOC_UNVOICED_SENSITIVITY:
      return 0.5f;
    case LE_IFX_VOC_UNVOICED:
      return 0.000316228f;
    case LE_IFX_VOC_NOISE_RATE:
      return 20000.0f;
    default:
      return 1.0f;
  }
}

static float voc_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_VOC_BANDS:
      return fx_choice(v, 9.0f);
    case LE_IFX_VOC_LOW:
      return fx_clamp(v, 20.0f, 2000.0f);
    case LE_IFX_VOC_HIGH:
      return fx_clamp(v, 200.0f, 18000.0f);
    case LE_IFX_VOC_FORMANT:
      return fx_clamp(v, -36.0f, 36.0f);
    case LE_IFX_VOC_WIDTH:
      return fx_clamp(v, 0.1f, 2.0f);
    case LE_IFX_VOC_GATE:
      return fx_clamp(v, -60.0f, 12.0f);
    case LE_IFX_VOC_OUTPUT:
      return fx_clamp(v, -24.0f, 24.0f);
    case LE_IFX_VOC_ATTACK:
      return fx_clamp(v, 1.0f, 1000.0f);
    case LE_IFX_VOC_RELEASE:
      return fx_clamp(v, 10.0f, 30000.0f);
    case LE_IFX_VOC_UNVOICED:
      return fx_clamp(v, 0.000316228f, 1.0f);
    case LE_IFX_VOC_CARRIER:
      return v >= 1.0f ? (float)VOC_SOUND : (float)VOC_NOISE;
    case LE_IFX_VOC_NOISE_RATE:
      return fx_clamp(v, 100.0f, 20000.0f);
    case LE_IFX_VOC_DEPTH:
      return fx_clamp(v, 0.0f, 2.0f);
    case LE_IFX_VOC_STEREO:
      return fx_choice(v, 2.0f);
    case LE_IFX_VOC_ON:
    case LE_IFX_VOC_RETRO:
    case LE_IFX_VOC_UNVOICED_SLOW:
    case LE_IFX_VOC_ENHANCE:
      return fx_switch(v);
    default:
      return fx_clamp(v, 0.0f, 1.0f);
  }
}

static int voc_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_VOC_ON:
    case LE_IFX_VOC_BANDS:
    case LE_IFX_VOC_RETRO:
    case LE_IFX_VOC_UNVOICED_SLOW:
    case LE_IFX_VOC_CARRIER:
    case LE_IFX_VOC_ENHANCE:
    case LE_IFX_VOC_STEREO:
      return 1;
    default:
      return 0;
  }
}

/* What is left of a difference after a frame, when `ln` of it is gone in `ms`. */
static float voc_keep(double ln, float rate, float ms) {
  return (float)le_exp(-ln / ((double)(rate * ms) * 0.001));
}

static void voc_band(voc_bank* b, int pass, int32_t k, float rate, float hz, float octaves,
                     float gain) {
  const double w = (double)fminf(hz * 6.2831855f * (1.0f / rate), 2.984513f);
  const double s = le_sin(w);
  const double a = le_sinh((double)octaves * 0.34657359027997264 * w / s) * s;
  const double n = 1.0 / (a + 1.0);
  b->b0[pass][k] = (float)(a * n * (double)gain);
  b->a1[pass][k] = (float)(le_cos(w) * -2.0 * n);
  b->a2[pass][k] = (float)((1.0 - a) * n);
}

static void voc_banks(vocoder* d) {
  const float* v = d->v.now;
  const int32_t n = (int32_t)v[LE_IFX_VOC_BANDS] * 4 + 4;
  const float lo = le_logf(v[LE_IFX_VOC_LOW]);
  const float step = (le_logf(v[LE_IFX_VOC_HIGH]) - lo) * (1.0f / (float)(n - 1));
  const float shift = le_exp2f(v[LE_IFX_VOC_FORMANT] * 0.083333336f);
  const float width = fmaxf(v[LE_IFX_VOC_WIDTH] * 0.6666667f * fabsf(step) * 1.442695f, 0.005f);
  const float root = le_powf(width, 0.25f);
  for (int32_t k = 0; k < n; ++k) {
    const float at = fmaf(step, (float)k, lo), hz = le_expf(at);
    float wide = width;
    if (v[LE_IFX_VOC_RETRO] != 0.0f) wide *= le_expf((6.9077554f - at) * 0.4f);
    /* neighbours add up the other way round */
    const float g = (root + root) / sqrtf(wide), h = k & 1 ? -g : g;
    const float below = hz * le_expf(-(wide * 0.346f)), above = hz * le_expf(wide * 0.346f);
    voc_band(&d->follow, 0, k, d->rate, below, wide, g);
    voc_band(&d->follow, 1, k, d->rate, above, wide, h);
    voc_band(&d->carry, 0, k, d->rate, fmaxf(shift * below, 2.5f), wide, g);
    voc_band(&d->carry, 1, k, d->rate, fmaxf(shift * above, 2.5f), wide, h);
  }
}

/* Whether the glide's last step moved any of what the bands are made of. */
static int voc_banks_move(const vocoder* d) {
  static const int32_t of[] = {LE_IFX_VOC_LOW, LE_IFX_VOC_HIGH, LE_IFX_VOC_FORMANT,
                               LE_IFX_VOC_WIDTH};
  for (size_t i = 0; i < sizeof(of) / sizeof(of[0]); ++i) {
    if (d->v.step[of[i]] != 0.0f) return 1;
  }
  return 0;
}

static void voc_coefficients(vocoder* d) {
  const float* v = d->v.now;
  for (int32_t k = 0; k < VOC_BANDS; ++k) {
    const float l = v[LE_IFX_VOC_LEVEL + k];
    d->level[k] = l * l * l;
  }
  d->attack = voc_keep(9.21034049987793, d->rate, v[LE_IFX_VOC_ATTACK]);
  d->release = voc_keep(4.605170249938965, d->rate, v[LE_IFX_VOC_RELEASE]);
  d->gate = le_exp10f(v[LE_IFX_VOC_GATE] * 0.05f);
  const int slow = v[LE_IFX_VOC_UNVOICED_SLOW] != 0.0f;
  const float t = v[LE_IFX_VOC_UNVOICED_SENSITIVITY];
  d->low_weight = (2.0f - 2.0f * t) * (2.0f - 2.0f * t);
  d->high_weight = (2.0f * t) * (2.0f * t);
  d->hiss_fast = slow ? 0.0f : voc_keep(4.605170249938965, d->rate, 5.0f);
  d->hiss_slow = voc_keep(4.605170249938965, d->rate, slow ? 50.0f : 30.0f);
  d->hiss_level =
      v[LE_IFX_VOC_UNVOICED] > VOC_NO_HISS ? v[LE_IFX_VOC_UNVOICED] * 8.0f : 0.0f;
  const float sparse = 1.0f - v[LE_IFX_VOC_NOISE_DENSITY];
  d->noise.rest = (1.0f - le_expf(sparse * -6.0f * sparse)) * 2.0f - 1.0f;
  d->noise.gain = le_expf(sparse * 2.4f * sparse);
  d->noise.rate = fminf(v[LE_IFX_VOC_NOISE_RATE] / d->rate, 1.0f);
  const float depth = v[LE_IFX_VOC_DEPTH];
  d->goal = le_exp10f((depth - 1.0f) * (depth <= 1.0f ? 21.0f : 9.0f) * 0.05f) *
            le_exp10f(v[LE_IFX_VOC_OUTPUT] * 0.05f) * 8.0f / sqrtf((float)d->bands);
  if (v[LE_IFX_VOC_ENHANCE] != 0.0f) d->goal *= 3.5481339f; /* 11 dB */
}

static fx_biquad voc_detector(float w, int high) {
  const double c = le_cos((double)w), s = le_sin((double)w) / 1.4140000343322754;
  const double n = 1.0 / (s + 1.0);
  const double b = high ? (1.0 + c) * 0.5 * n : (1.0 - c) * 0.5 * n;
  return (fx_biquad){.b0 = (float)b,
                     .b1 = (float)(high ? -(1.0 + c) * n : (1.0 - c) * n),
                     .b2 = (float)b,
                     .a1 = (float)(c * -2.0 * n),
                     .a2 = (float)((1.0 - s) * n)};
}

static int voc_reset(void* p) {
  vocoder* d = (vocoder*)p;
  memset(d->followed, 0, sizeof(d->followed));
  memset(d->carried, 0, sizeof(d->carried));
  memset(d->levels, 0, sizeof(d->levels));
  memset(d->evener, 0, sizeof(d->evener));
  memset(d->hiss, 0, sizeof(d->hiss));
  d->gain = d->goal;
  return 1;
}

static void voc_init(void* p, int32_t sample_rate, const float* v) {
  vocoder* d = (vocoder*)p;
  d->rate = (float)sample_rate;
  const float turn = 1.0f / d->rate;
  d->low = voc_detector(fminf(turn * 9424.778f, 3.1101768f), 0);
  d->high = voc_detector(fminf(turn * 21991.148f, 3.1101768f), 1);
  d->even_rise = voc_keep(4.605170249938965, d->rate, 20.0f);
  d->even_fall = voc_keep(4.605170249938965, d->rate, 5.0f);
  d->gain_keep = le_expf(-4.6052f / (d->rate * 0.001f * 100.0f));
  d->noise.seed = 1u;
  d->breath.seed = 2u;
  d->noise.phase = d->breath.phase = 1.0f;
  d->breath.rate = d->breath.gain = 1.0f;
  d->breath.rest = -1.0f;
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_VOC_PARAMS);
  d->bands = (int32_t)v[LE_IFX_VOC_BANDS] * 4 + 4;
  voc_banks(d);
  voc_coefficients(d);
  d->gain = d->goal;
}

/* Bands `from` on have not run: they start from silence. */
static void voc_clear(vocoder* d, int32_t from) {
  for (int c = 0; c < 2; ++c) {
    voc_ring* rings[] = {&d->followed[c], &d->carried[c], &d->evener[c].ring};
    for (int32_t k = from; k < VOC_BANDS; ++k) {
      for (int r = 0; r < 3; ++r) {
        for (int s = 0; s < 3; ++s) rings[r]->now[s][k] = rings[r]->before[s][k] = 0.0f;
      }
      d->levels[c].rise[k] = d->levels[c].held[k] = d->levels[c].out[k] = 0.0f;
      d->evener[c].last[k] = d->evener[c].rise[k] = d->evener[c].held[k] = 0.0f;
    }
  }
}

static void voc_set_values(void* p, const float* v) {
  vocoder* d = (vocoder*)p;
  const float* now = d->v.now;
  const int32_t bands = (int32_t)v[LE_IFX_VOC_BANDS] * 4 + 4;
  const int other = bands != d->bands || v[LE_IFX_VOC_RETRO] != now[LE_IFX_VOC_RETRO];
  const int jump = v[LE_IFX_VOC_STEREO] != now[LE_IFX_VOC_STEREO] ||
                   v[LE_IFX_VOC_ENHANCE] != now[LE_IFX_VOC_ENHANCE];
  if (bands > d->bands) voc_clear(d, d->bands);
  d->bands = bands;
  if (v[LE_IFX_VOC_STEREO] != now[LE_IFX_VOC_STEREO]) {
    /* the right goes on where the left is */
    d->followed[1] = d->followed[0];
    d->carried[1] = d->carried[0];
    d->levels[1] = d->levels[0];
    d->evener[1] = d->evener[0];
  }
  if (v[LE_IFX_VOC_ENHANCE] != now[LE_IFX_VOC_ENHANCE]) memset(d->evener, 0, sizeof(d->evener));
  fx_glide_to(&d->v, v, voc_jumps);
  if (other) voc_banks(d);
  voc_coefficients(d);
  if (jump) d->gain = d->goal;
}

static float voc_random(voc_noise* n) {
  n->seed = n->seed * 0x19660Du + 0x3C6EF35Fu;
  return (float)(n->seed & 0x7FFFFFu) * 2.3841858e-7f - 1.0f;
}

/* Each value is held for a frame of its own clock, which is a tenth unsteady. */
static void voc_noise_run(voc_noise* n, float* out) {
  if (n->phase > 1.0f) {
    n->held[0] = voc_random(n) * n->gain;
    n->held[1] = voc_random(n) * n->gain;
    n->phase -= fmaf(voc_random(n), -0.1f, 1.0f);
  }
  n->phase += n->rate;
  out[0] = voc_random(n) > n->rest ? n->held[0] : 0.0f;
  out[1] = voc_random(n) > n->rest ? n->held[1] : 0.0f;
}

/* How much of a hiss `x` is, 0 to 1. */
static float voc_hiss_run(const vocoder* d, voc_hiss* h, float x) {
  /* the offset takes silence for a tone */
  const float low = fabsf(fx_biquad_run(&d->low, h->low, x + 0.01f) * d->low_weight);
  const float high = fabsf(fx_biquad_run(&d->high, h->high, x) * d->high_weight);
  h->lows = low + d->hiss_fast * (h->lows - low);
  h->highs = high + d->hiss_fast * (h->highs - high);
  const float is = h->lows > h->highs ? 0.0f : 1.0f;
  h->amount = is + d->hiss_slow * (h->amount - is);
  return h->amount;
}

/* `x` through bands `at` to `at` + 3, in place. */
static inline void voc_pass(const voc_bank* b, voc_ring* r, int32_t at, float* x) {
  for (int s = 0; s < 2; ++s) {
    const float *b0 = b->b0[s] + at, *a1 = b->a1[s] + at, *a2 = b->a2[s] + at;
    float *in1 = r->now[s] + at, *in2 = r->before[s] + at;
    const float *out1 = r->now[s + 1] + at, *out2 = r->before[s + 1] + at;
    float y[4];
    for (int i = 0; i < 4; ++i) {
      y[i] = b0[i] * x[i] - b0[i] * in2[i] - a1[i] * out1[i] - a2[i] * out2[i];
    }
    for (int i = 0; i < 4; ++i) {
      in2[i] = in1[i];
      in1[i] = x[i];
      x[i] = y[i];
    }
  }
  float *in1 = r->now[2] + at, *in2 = r->before[2] + at;
  for (int i = 0; i < 4; ++i) {
    in2[i] = in1[i];
    in1[i] = x[i];
  }
}

/* The level of bands `at` to `at` + 3 of `x`. */
static inline void voc_follow(vocoder* d, int c, int32_t at, float x, float depth, float* out) {
  float y[4] = {x, x, x, x};
  voc_pass(&d->follow, &d->followed[c], at, y);
  voc_follower* f = &d->levels[c];
  float *rise = f->rise + at, *held = f->held + at, *last = f->out + at;
  const float *level = d->level + at, attack = d->attack, release = d->release, gate = d->gate;
  const float flat = 1.0f - depth;
  for (int i = 0; i < 4; ++i) {
    const float a = fabsf(y[i]);
    float m = a < 1.0f ? a : 1.0f;
    if (depth != 1.0f) {
      m = flat + depth * sqrtf(sqrtf(m));
      m = m > 0.0f ? m : 0.0f;
      m = m * m;
      m = m * m;
    }
    m = a >= gate ? m * level[i] : 0.0f;
    const float e = m + attack * (rise[i] - m);
    const float fall = release * held[i];
    const float top = e > fall ? e : fall;
    rise[i] = e;
    held[i] = top;
    last[i] = top + attack * (last[i] - top);
    out[i] = last[i];
  }
}

/* What brings bands `at` to `at` + 3 of the carrier to one level. */
static inline void voc_even(vocoder* d, int c, int32_t at, float x, float* z) {
  float y[4] = {x, x, x, x};
  voc_evener* e = &d->evener[c];
  voc_pass(&d->carry, &e->ring, at, y);
  float *last = e->last + at, *rise = e->rise + at, *held = e->held + at;
  const float up = d->even_rise, down = d->even_fall;
  for (int i = 0; i < 4; ++i) {
    const float a = fabsf(last[i]);
    const float r = a + (rise[i] - a) * up;
    const float fall = held[i] * down;
    const float top = r > fall ? r : fall;
    const float k = 1.0f / (top > 1.0f ? top : 1.0f);
    rise[i] = r;
    held[i] = top;
    last[i] = 251.18864f * y[i] * k; /* 48 dB */
    z[i] *= k;
  }
}

static void voc_run(vocoder* d, float* left, float* right, int32_t frames) {
  const float* v = d->v.now;
  const int stereo = (int)v[LE_IFX_VOC_STEREO], own = v[LE_IFX_VOC_CARRIER] == VOC_SOUND;
  const int even = v[LE_IFX_VOC_ENHANCE] != 0.0f;
  const int sides = stereo == VOC_MONO ? 1 : 2, apart = stereo == VOC_APART;
  const float wet = v[LE_IFX_VOC_DRY_WET], depth = v[LE_IFX_VOC_DEPTH];
  for (int32_t i = 0; i < frames; ++i) {
    const float x[2] = {left[i], right[i]}, mid = (x[0] + x[1]) * 0.5f;
    const float hiss[2] = {voc_hiss_run(d, &d->hiss[0], x[0]), voc_hiss_run(d, &d->hiss[1], x[1])};
    float carrier[2], breath[2], sum[2][4] = {{0}};
    if (own) {
      carrier[0] = sides == 1 ? mid * 0.25f : x[0] * 0.25f;
      carrier[1] = x[1] * 0.25f;
    } else {
      voc_noise_run(&d->noise, carrier);
      carrier[0] *= 0.125f;
      carrier[1] *= 0.125f;
    }
    voc_noise_run(&d->breath, breath);
    for (int c = 0; c < 2; ++c) {
      carrier[c] = fmaf(breath[c] * 0.125f * hiss[c], d->hiss_level, carrier[c]);
    }
    for (int32_t at = 0; at < d->bands; at += 4) {
      float level[2][4];
      voc_follow(d, 0, at, apart ? x[0] : mid, depth, level[0]);
      if (apart) voc_follow(d, 1, at, x[1], depth, level[1]);
      for (int c = 0; c < sides; ++c) {
        const float* by = level[apart ? c : 0];
        float z[4];
        for (int k = 0; k < 4; ++k) z[k] = by[k] * carrier[c];
        voc_pass(&d->carry, &d->carried[c], at, z);
        if (even) voc_even(d, c, at, carrier[c], z);
        for (int k = 0; k < 4; ++k) sum[c][k] += z[k];
      }
    }
    d->gain = fmaf(d->gain, d->gain_keep, d->goal * (1.0f - d->gain_keep));
    float w[2];
    for (int c = 0; c < sides; ++c) {
      w[c] = ((sum[c][0] + sum[c][1]) + (sum[c][2] + sum[c][3])) * d->gain;
    }
    left[i] = fmaf(w[0], wet, (1.0f - wet) * x[0]);
    right[i] = fmaf(w[sides - 1], wet, (1.0f - wet) * x[1]);
  }
}

static void voc_process(void* p, float* left, float* right, int32_t frames) {
  vocoder* d = (vocoder*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) {
      if (voc_banks_move(d)) voc_banks(d);
      voc_coefficients(d);
    }
    voc_run(d, left + at, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_vocoder = {
    .id = LE_INST_FX_VOCODER,
    .params = LE_IFX_VOC_PARAMS,
    .size = voc_size,
    .def = voc_default,
    .clamp = voc_clamp,
    .init = voc_init,
    .set_values = voc_set_values,
    .reset = voc_reset,
    .process = voc_process,
};
