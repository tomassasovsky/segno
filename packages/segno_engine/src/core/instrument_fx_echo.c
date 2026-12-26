/*
 * instrument_fx_echo.c — LE_INST_FX_ECHO (SEG-109): two tape delays. What a
 * line gives back passes a saturator, or a high-pass and a low-pass that
 * saturate as their circuits do, on every repeat; a plate reverb sits before
 * the lines, after them or in their loop.
 *
 * A line is read where the tape written so far reaches back one delay: each
 * frame adds the tape's speed to a history, and the read point is where the
 * history's sum, from the newest frame back, comes to the delay. Modulation
 * and wobble change the speed, so they bend the pitch as a tape's motor does.
 *
 * The hiss, the hum and the wobble are generated here, to levels per octave.
 * The effect sleeps through silence, and wakes from its start, unless its
 * own hiss sounds.
 */
#include "engine_fx_simd.h"
#include "instrument_fx_dsp.h"

#define EC_FUSED(a, b, c) fmaf(a, b, c)
#define EC_VT 0.025839793281653746 /* 1 / 38.7 V */
#define EC_G 1.0e-4                /* 10 kohm */
/* Frames a read point may move through the history in one frame: a far new
 * time is reached within the first silent steps of its fade in. */
#define EC_WINDOW_STEPS 1024
enum { EC_BANDS = 10, EC_WOBBLE_BANDS = 8, EC_PLATE_LINES = 13 };

/* ---- the approximations its sound includes ---- */

/* 2^x, each step rounded once. */
static inline float ec_exp2(float x) {
  const float y = fx_clamp(x + 127.0f, 0.0f, 254.0f);
  const int32_t e = (int32_t)y;
  const float f = y - (float)e;
  const union {
    uint32_t i;
    float f;
  } power = {(uint32_t)e << 23};
  float p = EC_FUSED(0.013487903f, f, 0.0521745f);
  p = EC_FUSED(p, f, 0.24128748f);
  p = EC_FUSED(p, f, 0.6930501f);
  return power.f * EC_FUSED(p, f, 1.0f);
}

static inline float ec_db(float db) { return ec_exp2(db * 0.05f * 3.321928f); }

static inline float ec_sin(float v) {
  const float s = v * v;
  float p = EC_FUSED(-0.00018284567f, s, 0.008304825f);
  p = EC_FUSED(p, s, -0.16664949f);
  return v * EC_FUSED(p, s, 0.99999833f);
}

/* A one-pole's coefficient for a time constant of `t` frames. */
static float ec_pole(float t) {
  const float u = fx_clamp(-1.442695f / (t > 1.0e-6f ? t : 1.0e-6f), -127.0f, 0.0f);
  const int32_t i = (int32_t)(u - 0.5f);
  const float r = u - (float)i;
  const float p = le_exp2f((float)i);
  const float s = r * (0.6931186f + r * (0.24024054f + r * (0.055952948f + 0.009600587f * r)));
  return -(s * p) - (p - 1.0f);
}

static inline float ec_follow(float s, float c, float x) { return EC_FUSED(s, 1.0f - c, c * x); }

static inline float ec_tanh(float y) {
  const float e = ec_exp2(-2.88539f * fabsf(y));
  const float t = (1.0f - e) / (1.0f + e);
  return y < 0.0f ? -t : t;
}

static inline float ec_saturate(float x, float rest) {
  const float most = fabsf(x);
  const float y = (ec_tanh(ec_tanh(0.5287f * x + 0.0025f)) - rest) * 1.8914318f;
  return fx_clamp(y, -most, most);
}

/* The curve through y0 and y1, `f` of the way from one to the other. */
static inline float ec_curve(float ym, float y0, float y1, float y2, float f) {
  const float c1 = 0.5f * (y1 - ym);
  const float c3 = 1.5f * (y0 - y1) + 0.5f * (y2 - ym);
  const float c2 = c1 + ym - y0 - c3;
  return ((c3 * f + c2) * f + c1) * f + y0;
}

/* 1 at 0 and -1 at half a turn's sine: a triangle, from 0 up. */
static inline float ec_triangle(float p) { return 1.0f - fabsf(2.0f - fabsf(4.0f * p - 3.0f)); }

/* A parameter over lo..hi, through its place in the range and back. */
static float ec_linear(float v, float lo, float hi) {
  return lo + (hi - lo) * ((v - lo) / (hi - lo));
}

static float ec_power(float v, float lo, float hi, float k) {
  const float n = (float)le_pow((double)((v - lo) / (hi - lo)), (double)(1.0f / k));
  return lo + (hi - lo) * (float)le_pow((double)n, (double)k);
}

static float ec_log(float v, float lo, float hi) {
  const float a = (float)le_log2((double)lo);
  const float range = (float)le_log2((double)hi) - a;
  return ec_exp2(a + range * (((float)le_log2((double)v) - a) / range));
}

/* ---- its state ---- */

typedef struct ec_svf { float s1, s2; } ec_svf;

/* Where a tap reads: the newest `window` speeds and their sum, 32.32. */
typedef struct ec_tap { int64_t sum; int32_t window; } ec_tap;

/* The left's and the right's of a value, at a double's alignment. */
typedef double ec_two __attribute__((vector_size(16), aligned(8)));

/* The high-pass's and the low-pass's circuits, voltages and capacitors. */
typedef struct ec_high {
  ec_two a[5], s[6];
  ec_two d; /* the amplifier's input */
  ec_two block;
} ec_high;

typedef struct ec_low {
  ec_two a[5], s[6];
  ec_two diff; /* across the first stage's inputs */
  ec_two block;
} ec_low;

typedef struct ec_channel {
  float* buf;
  float* speed;
  ec_tap tap[2];
  float frames; /* the delay asked for */
  float glide;  /* and where a repitching one is */
  float to[2];  /* the two taps' delays */
  float env, mod;
} ec_channel;

typedef struct ec_line { float* b; int32_t n, at; } ec_line;

typedef struct ec_shelf { float a, h; } ec_shelf;

/* One copy of the plate. */
typedef struct ec_plate {
  ec_line line[EC_PLATE_LINES];
  float shelf[3], was[2], phase[2];
} ec_plate;

typedef struct echo {
  fx_glide v;
  float fs, bpm;
  int32_t size, speeds; /* frames of a line, and of its speeds */
  int32_t head, count, speed_at, speed_count;
  ec_channel ch[2];
  ec_high high; /* both channels' filters */
  ec_low low;
  float glide_c;
  int32_t repitch;
  int32_t tap, fade_frames, fade_left;
  float fade, fade_goal, fade_step;
  /* the loop */
  float feedback, cross; /* to its own line, and across for ping pong */
  int32_t mode;
  float input, output;
  float rest; /* the saturator's offset */
  /* the filters */
  int32_t filter_on;
  double cutoff[2], tune[2][2], loop[2]; /* per channel; resonance */
  float swing;                           /* octaves of modulation */
  double gc, g[5], blocker;
  /* the modulation */
  float phase, rate, offset, envelope, depth;
  float attack, release, smooth;
  int32_t wave;
  float before; /* the phase a frame ago */
  float lean;   /* added to each step at the tempo, to stay with the song */
  fx_song song;
  uint32_t random;
  float step[2];
  /* the gate and the ducking */
  float gate_env, gate, gate_at, gate_hold, gate_open_c, gate_close_c;
  int32_t gate_on, gate_open;
  float duck, duck_at, duck_c[2];
  int32_t duck_on;
  /* the reverb */
  ec_plate plate[2];
  ec_shelf shelf[2];
  float plate_scale, plate_rate[2];
  int32_t place;
  float level, decay;
  float* plate_mem;
  int32_t plate_frames;
  /* the hiss, the hum and the wobble */
  float hiss_gain, wobble_gain;
  float band_g[EC_BANDS], band_level[EC_BANDS];
  ec_svf band[EC_BANDS];
  float hum[2], hum_phase[2];
  float slow_g[EC_WOBBLE_BANDS], slow_level[EC_WOBBLE_BANDS];
  ec_svf slow[EC_WOBBLE_BANDS];
  float slow_at[4], slow_phase;
  uint32_t seed;
  /* the output */
  float width, dry, wet;
  int32_t clip_dry;
  /* sleep */
  int32_t awake, quiet_in, quiet_out, rest_out;
  int32_t cleared;
} echo;

static float ec_default(int32_t p) {
  switch (p) {
    case LE_IFX_ECHO_TIME_L:
    case LE_IFX_ECHO_TIME_R:
      return 0.375f;
    case LE_IFX_ECHO_DIVISION_L:
    case LE_IFX_ECHO_DIVISION_R:
      return -3.0f;
    case LE_IFX_ECHO_SIXTEENTHS_L:
    case LE_IFX_ECHO_SIXTEENTHS_R:
      return 3.0f;
    case LE_IFX_ECHO_GLIDE:
      return 0.4f;
    case LE_IFX_ECHO_FEEDBACK:
    case LE_IFX_ECHO_REVERB_DECAY:
      return 0.5f;
    case LE_IFX_ECHO_GATE_RELEASE:
      return 0.05f;
    case LE_IFX_ECHO_DUCK_RELEASE:
      return 0.1f;
    case LE_IFX_ECHO_HIGH_PASS:
      return 50.0f;
    case LE_IFX_ECHO_LOW_PASS:
      return 5000.0f;
    case LE_IFX_ECHO_MOD_FREQ:
      return 2.0f;
    case LE_IFX_ECHO_MOD_RATE:
      return 12.0f;
    case LE_IFX_ECHO_MOD_PHASE:
      return 90.0f;
    case LE_IFX_ECHO_DRY_WET:
      return 0.7f;
    case LE_IFX_ECHO_ON:
    case LE_IFX_ECHO_SYNC_L:
    case LE_IFX_ECHO_SYNC_R:
    case LE_IFX_ECHO_LINK:
    case LE_IFX_ECHO_REPITCH:
    case LE_IFX_ECHO_OUTPUT:
    case LE_IFX_ECHO_FILTER_ON:
    case LE_IFX_ECHO_MOD_SYNC:
    case LE_IFX_ECHO_WIDTH:
      return 1.0f;
    default:
      return 0.0f;
  }
}

static float ec_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_ECHO_TIME_L:
    case LE_IFX_ECHO_TIME_R:
      return fx_clamp(v, 0.001f, 2.5f);
    case LE_IFX_ECHO_DIVISION_L:
    case LE_IFX_ECHO_DIVISION_R:
      return -fx_choice(-v, 6.0f);
    case LE_IFX_ECHO_SIXTEENTHS_L:
    case LE_IFX_ECHO_SIXTEENTHS_R:
      return 1.0f + fx_choice(v - 1.0f, 15.0f);
    case LE_IFX_ECHO_NOTE_L:
    case LE_IFX_ECHO_NOTE_R:
      return fx_choice(v, 3.0f);
    case LE_IFX_ECHO_OFFSET_L:
    case LE_IFX_ECHO_OFFSET_R:
      return fx_clamp(v, -0.33f, 0.33f);
    case LE_IFX_ECHO_GLIDE:
      return fx_clamp(v, 0.01f, 1.0f);
    case LE_IFX_ECHO_FEEDBACK:
      return fx_clamp(v, 0.0f, 1.5f);
    case LE_IFX_ECHO_CHANNELS:
    case LE_IFX_ECHO_REVERB_PLACE:
      return fx_choice(v, 2.0f);
    case LE_IFX_ECHO_INPUT:
      return fx_clamp(v, -40.0f, 40.0f);
    case LE_IFX_ECHO_OUTPUT:
      return fx_clamp(v, 0.0f, 4.0f);
    case LE_IFX_ECHO_GATE_THRESHOLD:
    case LE_IFX_ECHO_DUCK_THRESHOLD:
      return fx_clamp(v, -60.0f, 0.0f);
    case LE_IFX_ECHO_GATE_RELEASE:
      return fx_clamp(v, 0.0001f, 3.0f);
    case LE_IFX_ECHO_DUCK_RELEASE:
      return fx_clamp(v, 0.02f, 1.5f);
    case LE_IFX_ECHO_HIGH_PASS:
    case LE_IFX_ECHO_LOW_PASS:
      return fx_clamp(v, 20.0f, 20000.0f);
    case LE_IFX_ECHO_HIGH_PASS_RES:
    case LE_IFX_ECHO_LOW_PASS_RES:
      return fx_clamp(v, 0.0f, 0.3f);
    case LE_IFX_ECHO_MOD_WAVE:
      return fx_choice(v, 5.0f);
    case LE_IFX_ECHO_MOD_FREQ:
      return fx_clamp(v, 0.01f, 40.0f);
    case LE_IFX_ECHO_MOD_RATE:
      return fx_choice(v, 21.0f);
    case LE_IFX_ECHO_MOD_PHASE:
      return fx_clamp(v, 0.0f, 180.0f);
    case LE_IFX_ECHO_WIDTH:
      return fx_clamp(v, 0.0f, 2.0f);
    case LE_IFX_ECHO_MOD_ENVELOPE:
    case LE_IFX_ECHO_MOD_TIME:
    case LE_IFX_ECHO_MOD_FILTER:
    case LE_IFX_ECHO_REVERB:
    case LE_IFX_ECHO_REVERB_DECAY:
    case LE_IFX_ECHO_NOISE:
    case LE_IFX_ECHO_NOISE_TYPE:
    case LE_IFX_ECHO_WOBBLE:
    case LE_IFX_ECHO_WOBBLE_TYPE:
    case LE_IFX_ECHO_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

/* All but the levels, the filter's and the modulation's; a new delay time
 * has a glide or a fade of its own. */
static int ec_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_ECHO_FEEDBACK:
    case LE_IFX_ECHO_INPUT:
    case LE_IFX_ECHO_OUTPUT:
    case LE_IFX_ECHO_GATE_THRESHOLD:
    case LE_IFX_ECHO_DUCK_THRESHOLD:
    case LE_IFX_ECHO_HIGH_PASS:
    case LE_IFX_ECHO_LOW_PASS:
    case LE_IFX_ECHO_HIGH_PASS_RES:
    case LE_IFX_ECHO_LOW_PASS_RES:
    case LE_IFX_ECHO_MOD_FREQ:
    case LE_IFX_ECHO_MOD_PHASE:
    case LE_IFX_ECHO_MOD_ENVELOPE:
    case LE_IFX_ECHO_MOD_TIME:
    case LE_IFX_ECHO_MOD_FILTER:
    case LE_IFX_ECHO_REVERB:
    case LE_IFX_ECHO_REVERB_DECAY:
    case LE_IFX_ECHO_NOISE:
    case LE_IFX_ECHO_NOISE_TYPE:
    case LE_IFX_ECHO_WOBBLE:
    case LE_IFX_ECHO_WOBBLE_TYPE:
    case LE_IFX_ECHO_WIDTH:
    case LE_IFX_ECHO_DRY_WET:
      return 0;
    default:
      return 1;
  }
}

/* ---- the tape ---- */

/* Frames of delay a channel's own settings ask for, but its offset. */
static float ec_seconds(const echo* d, int32_t c) {
  const float* v = d->v.goal;
  if (v[LE_IFX_ECHO_SYNC_L + c] == 0.0f) {
    return ec_power(v[LE_IFX_ECHO_TIME_L + c], 0.001f, 2.5f, 3.33f);
  }
  const float division = le_exp2f(v[LE_IFX_ECHO_DIVISION_L + c]);
  float note;
  switch ((int32_t)v[LE_IFX_ECHO_NOTE_L + c]) {
    case 0:
      note = division;
      break;
    case 1:
      note = division * (2.0f / 3.0f);
      break;
    case 2:
      note = division * 1.5f;
      break;
    default:
      note = v[LE_IFX_ECHO_SIXTEENTHS_L + c] / 16.0f;
      break;
  }
  return note / d->bpm * 240.0f;
}

static void ec_times(echo* d) {
  const float* v = d->v.goal;
  float seconds = 0.0f;
  for (int32_t c = 0; c < 2; ++c) {
    if (c == 0 || v[LE_IFX_ECHO_LINK] == 0.0f) seconds = ec_seconds(d, c);
    const float offset = ec_linear(v[LE_IFX_ECHO_OFFSET_L + c], -0.33f, 0.33f);
    d->ch[c].frames = fx_clamp(seconds * (1.0f + offset) * d->fs, 1.0f, (float)(d->size - 4));
  }
}

static inline int64_t ec_fixed(float x) { return (int64_t)(x * 4294967296.0f); }

/* The lines read at their delays, as if they always had. */
static void ec_settle(echo* d) {
  d->speed_at = 1;
  d->speed_count = 2;
  d->fade = (float)d->tap;
  d->fade_left = 0;
  for (int32_t c = 0; c < 2; ++c) {
    ec_channel* h = &d->ch[c];
    h->glide = h->to[0] = h->to[1] = h->frames;
    h->speed[0] = h->speed[1] = d->repitch ? 1.0f / h->frames : 1.0f;
    for (int32_t t = 0; t < 2; ++t) h->tap[t] = (ec_tap){ec_fixed(h->speed[0]), 1};
  }
}

static inline int64_t speed_back(const echo* d, const float* speed, int32_t n) {
  const int32_t i = d->speed_at - n;
  return ec_fixed(speed[i < 0 ? i + d->speeds : i]);
}

static inline float line_back(const echo* d, const float* buf, int32_t n) {
  const int32_t i = d->head - n;
  return buf[i < 0 ? i + d->size : i];
}

/* What tap `t` reads `length` of tape back, the newest speed being in. */
static inline float read_tape(const echo* d, const ec_channel* h, ec_tap* t, float length) {
  const int64_t newest = speed_back(d, h->speed, 0);
  int64_t sum = t->sum + newest - speed_back(d, h->speed, t->window);
  int32_t n = t->window;
  const int64_t target = ec_fixed(length) + newest / 2;
  int32_t steps = EC_WINDOW_STEPS;
  for (; n >= 2 && sum > target && steps > 0; --steps) sum -= speed_back(d, h->speed, --n);
  int64_t next = speed_back(d, h->speed, n);
  for (; n < d->speed_count - 1 && sum + next <= target && steps > 0; --steps) {
    sum += next;
    next = speed_back(d, h->speed, ++n);
  }
  t->sum = sum;
  t->window = n;
  float at = ((float)n - 0.5f) + (float)(target - sum) / (float)next;
  at = fx_clamp(at - 1.0f, 1.0f, (float)(d->count - 3));
  const int32_t i = (int32_t)at;
  return ec_curve(line_back(d, h->buf, i - 1), line_back(d, h->buf, i),
                  line_back(d, h->buf, i + 1), line_back(d, h->buf, i + 2), at - (float)i);
}

/* Both lines, their tape faster by `bend` octaves. */
static void read_tapes(echo* d, const float bend[2], float out[2]) {
  d->speed_at = d->speed_at + 1 == d->speeds ? 0 : d->speed_at + 1;
  if (d->speed_count < d->speeds) ++d->speed_count;
  if (!d->repitch && d->fade_left == 0) {
    /* the other tap takes over, at the delay asked for by now */
    d->tap = 1 - d->tap;
    for (int32_t c = 0; c < 2; ++c) {
      d->ch[c].tap[d->tap] = d->ch[c].tap[1 - d->tap];
      d->ch[c].to[d->tap] = d->ch[c].frames;
    }
    d->fade_goal = (float)d->tap;
    d->fade_left = d->fade_frames - 1;
    d->fade_step = (d->fade_goal - d->fade) / (float)d->fade_left;
  }
  const float fade = d->fade;
  if (!d->repitch) {
    --d->fade_left;
    d->fade = d->fade_goal - d->fade_step * (float)d->fade_left;
  }
  for (int32_t c = 0; c < 2; ++c) {
    ec_channel* h = &d->ch[c];
    float speed = ec_exp2(fx_clamp(bend[c], -10.0f, 20.0f));
    if (d->repitch) {
      const float next = EC_FUSED(h->glide, 1.0f - d->glide_c, d->glide_c * h->frames);
      h->glide = next == h->glide ? h->frames : next;
      speed /= h->glide;
    }
    h->speed[d->speed_at] = speed;
    if (d->repitch) {
      out[c] = read_tape(d, h, &h->tap[0], 1.0f);
    } else {
      const float a = read_tape(d, h, &h->tap[0], h->to[0]);
      const float b = read_tape(d, h, &h->tap[1], h->to[1]);
      out[c] = a * (1.0f - fade) + b * fade;
    }
  }
}

/* ---- the filters' circuits ---- */

static inline ec_two ec_both(double x) { return (ec_two){x, x}; }

static inline ec_two ec_abs(ec_two x) {
  return (ec_two)((le_l2)x & le_l2_set1(INT64_MAX));
}

static inline ec_two ec_limit(ec_two v, double most) {
  const ec_two lo = ec_both(-most), hi = ec_both(most);
  return le_d2_pick((le_l2)(v < lo), lo, le_d2_pick((le_l2)(v > hi), hi, v));
}

/* A stage's soft limit: z times ec_slope(z), 1 at 2. */
static inline ec_two ec_slope(ec_two z) { return 1.0 - z * z * 0.25 + z * z * ec_abs(z) * 0.0625; }

/* The tangent of half the cutoff's turn, for `f` Hz. */
static double ec_tangent(const echo* d, double f) {
  double w = (f > 1.0 ? f : 1.0) * 3.14159 / (double)d->fs;
  if (w > 1.54) w = 1.54;
  return w * (1.00111 - 0.075021 * w * w) / (1.0 - 0.405097 * w * w);
}

/* The last capacitor, which keeps what is constant out. */
static inline ec_two ec_block(const echo* d, ec_two* s, ec_two in) {
  const ec_two out = (d->blocker * in - *s) / (d->blocker + EC_G);
  *s = 2.0 * d->blocker * (in - out) - *s;
  return out;
}

#define EC_BUFFER_REST (-1.0150551795959473)
#define EC_HIGH_SCALE 0.0900785
#define EC_LOW_SCALE 0.407463

static void ec_high_rest(const echo* d, ec_high* f) {
  memset(f, 0, sizeof(*f));
  f->s[2] = ec_both(-d->g[2] * EC_BUFFER_REST);
  f->s[3] = ec_both(-d->g[3] * EC_BUFFER_REST);
  f->s[4] = ec_both(-d->g[4] * EC_BUFFER_REST);
  f->s[5] = ec_both(d->gc * EC_BUFFER_REST);
  f->block = ec_both(d->blocker * EC_BUFFER_REST / EC_HIGH_SCALE);
}

/* Four high-pass stages round an amplifier; two passes solve a frame. Each
 * voltage is a line in the amplifier's output until that is known. */
static ec_two run_high(const echo* d, ec_high* f, ec_two in, ec_two tangent, double res) {
  static const double kBias[5] = {0.0, 0.003, 0.001, -0.004, 0.002};
  const double vs = 0.99098 * 2.0 * EC_VT;
  const double r = 4.0 * res;
  const ec_two open = 0.99098 * d->g[1] * tangent;
  ec_two x = ec_limit(in / (10.0 * vs), 6.0);
  const ec_two x2 = x * x;
  x *= (1.0 + x2 * (0.09713866643739003 + 0.0005187561102793681 * x2)) /
       (1.0 + x2 * (0.4298347838464428 + 0.0112204839857536 * x2));
  const ec_two u = (1.0 + r) * EC_HIGH_SCALE * 10.0 * vs * x;
  const ec_two x0 = (d->gc * u - f->s[0]) / (d->gc + EC_G);
  const double couple = d->gc / (d->gc + EC_G);
  const ec_two held = f->s[5] / (d->gc + EC_G);
  const double back = 1.03 * r;
  ec_two w[5], y = ec_both(0.0);
  for (int32_t pass = 0; pass < 2; ++pass) {
    ec_two by[5], plus[5], tilt[5], rest[5];
    ec_two p = ec_both(1.0), q = ec_both(0.0); /* w = p w0 + q */
    for (int32_t i = 1; i < 5; ++i) {
      const ec_two z = kBias[i] - f->a[i] / (2.0 * EC_VT);
      const ec_two gi = open * (1.0 + z * z * (0.10447673499584198 + 0.0494404099881649 * ec_abs(z)));
      const ec_two over = 1.0 / (d->g[i] + gi);
      by[i] = d->g[i] * over;
      plus[i] = f->s[i] * over;
      tilt[i] = 0.9962407350540161 + 2.0 * 0.00013347165076993406 * f->a[i];
      rest[i] = EC_BUFFER_REST - 0.00013347165076993406 * f->a[i] * f->a[i];
      q = tilt[i] * (by[i] * q + plus[i]) + rest[i];
      p *= tilt[i] * by[i];
    }
    const ec_two z = ec_limit(f->d / (4.0 * EC_VT), 2.0);
    const ec_two slope = ec_slope(z);
    const ec_two w0 = (4.0 * EC_VT * z * slope +
                       slope * (x0 - back * (couple * q - held) - f->d)) /
                      (1.0 + slope * back * couple * p);
    w[0] = ec_limit(w0, 4.0 * EC_VT);
    for (int32_t i = 1; i < 5; ++i) {
      f->a[i] = ec_limit(by[i] * w[i - 1] + plus[i], 20.0 * vs);
      w[i] = tilt[i] * f->a[i] + rest[i];
    }
    y = couple * w[4] - held;
    f->d = x0 - back * y;
  }
  f->s[0] = 2.0 * d->gc * (u - x0) - f->s[0];
  for (int32_t i = 1; i < 5; ++i) f->s[i] = 2.0 * d->g[i] * (f->a[i] - w[i - 1]) - f->s[i];
  f->s[5] = 2.0 * d->gc * (w[4] - y) - f->s[5];
  return ec_block(d, &f->block, w[2] / EC_HIGH_SCALE);
}

static const double kLowOffset[7] = {0.0,       0.0210892, -0.00312967, 0.0299215,
                                     0.0217053, -0.0135,   0.0145125};
#define EC_LOW_REST 2.5
#define EC_LOW_MOST 0.17403260041486178 /* VT 0.225 ln(1 + 0.1 / 1e-14) */

static inline ec_two low_output(const ec_low* f, double r) {
  const ec_two z = ec_limit(kLowOffset[6] - f->a[2] / (4.0 * EC_VT), 2.0);
  return (1.0 + 0.309 * r) * 8.0 * EC_VT / EC_LOW_SCALE * z * ec_slope(z);
}

static void ec_low_rest(const echo* d, ec_low* f, double res) {
  memset(f, 0, sizeof(*f));
  const double r = 4.04 * res;
  for (int32_t j = 1; j < 5; ++j) {
    f->a[j] = ec_both(2.0 * EC_VT * (-kLowOffset[1] - kLowOffset[j + 1]));
    f->s[j] = d->g[j] * f->a[j];
  }
  const ec_two z = ec_limit(kLowOffset[6] - f->a[4] / (4.0 * EC_VT), 2.0);
  f->s[0] = ec_both(d->gc * -EC_LOW_REST);
  f->s[5] = d->gc * (r * 8.0 * EC_VT * z * ec_slope(z) - EC_LOW_REST);
  f->block = d->blocker * low_output(f, r);
}

/* Four low-pass stages, each a current into a capacitor, in the loop of an
 * amplifier; solved as the high-pass is, for the amplifier's output. */
static ec_two run_low(const echo* d, ec_low* f, ec_two in, ec_two tangent, double res) {
  const double r = 4.04 * res;
  const ec_two current = 1.0005 * 2.0 * EC_VT * d->g[1] * tangent;
  const ec_two steep = current / (2.0 * EC_VT);
  const ec_two zi = ec_limit(0.16129 * in, 2.0);
  const ec_two u = (1.0 + r) / (1.0 + 0.309 * r) * (EC_LOW_SCALE / 0.16129) * zi * ec_slope(zi);
  const double over = 1.0 / (EC_G + 2.0 * d->gc);
  const ec_two n2 = (d->gc * (u + EC_LOW_REST) - f->s[0] + EC_G * EC_LOW_REST) * over;
  const ec_two n1 = u + EC_LOW_REST - n2;
  const double by_v = d->gc * r * over; /* m2 = by_v v + m0 */
  const ec_two m0 = (d->gc * EC_LOW_REST - f->s[5] + EC_G * EC_LOW_REST) * over;
  ec_two v = ec_both(0.0), m2 = ec_both(0.0);
  for (int32_t pass = 0; pass < 2; ++pass) {
    /* each current is slope a + rest */
    ec_two slope[5], rest[5], denom[5];
    for (int32_t j = 0; j < 5; ++j) {
      const ec_two old = j == 0 ? f->diff : f->a[j];
      const ec_two z = ec_limit(old / (2.0 * EC_VT) + kLowOffset[j + 1], 2.0);
      const ec_two q = ec_slope(z);
      slope[j] = steep * q;
      rest[j] = current * z * q - slope[j] * old;
      if (j > 0) denom[j] = 1.0 / (d->g[j] + slope[j]);
    }
    const ec_two z = ec_limit(kLowOffset[6] - f->a[4] / (4.0 * EC_VT), 2.0);
    const ec_two q = ec_slope(z);
    /* a = p v + s */
    ec_two p = slope[0] * by_v * denom[1];
    ec_two s = (f->s[1] - rest[0] - slope[0] * (n2 - m0) - rest[1]) * denom[1];
    for (int32_t j = 2; j < 5; ++j) {
      p = slope[j - 1] * p * denom[j];
      s = (f->s[j] + rest[j - 1] + slope[j - 1] * s - rest[j]) * denom[j];
    }
    v = (8.0 * EC_VT * z * q - 2.0 * q * (s - f->a[4])) / (1.0 + 2.0 * q * p);
    v = ec_limit(v, 8.0 * EC_VT);
    m2 = by_v * v + m0;
    f->diff = n2 - m2;
    ec_two from = -(rest[0] + slope[0] * f->diff);
    for (int32_t j = 1; j < 5; ++j) {
      f->a[j] = ec_limit((f->s[j] + from - rest[j]) * denom[j], EC_LOW_MOST);
      from = rest[j] + slope[j] * f->a[j];
    }
  }
  const ec_two m1 = r * v + EC_LOW_REST - m2;
  f->s[0] = 2.0 * d->gc * (n1 - n2) - f->s[0];
  f->s[5] = 2.0 * d->gc * (m1 - m2) - f->s[5];
  for (int32_t j = 1; j < 5; ++j) f->s[j] = 2.0 * d->g[j] * f->a[j] - f->s[j];
  return ec_block(d, &f->block, low_output(f, r));
}

/* The amount a resonance of up to 0.3 feeds back. */
static double ec_resonance(double res) { return 4.0 * res / (7.0 - 3.0 * res); }

static void run_filters(echo* d, float x[2]) {
  ec_two y = {(double)x[0], (double)x[1]};
  const ec_two high = {d->tune[0][0], d->tune[1][0]}, low = {d->tune[0][1], d->tune[1][1]};
  y = 3.6363636363636362 * run_high(d, &d->high, 0.275 * y, high, d->loop[0]);
  y = 3.6363636363636362 * run_low(d, &d->low, 0.275 * y, low, d->loop[1]);
  x[0] = (float)y[0];
  x[1] = (float)y[1];
}

static void rest_filters(echo* d) {
  ec_high_rest(d, &d->high);
  ec_low_rest(d, &d->low, d->loop[1]);
}

/* ---- the plate ---- */

/* Its lines, in the order the sound passes them, at 29761 Hz: the time before
 * it, four all-passes, then each half's modulated all-pass, delay, all-pass
 * and delay. */
enum {
  EC_PRE, EC_AP, EC_MOD1 = 5, EC_D1, EC_AP1, EC_D3, EC_MOD2, EC_D2, EC_AP2, EC_D4,
};
static const float kPlate[EC_PLATE_LINES] = {0.0f,    142.0f,  107.0f, 379.0f,  277.0f,
                                             688.0f,  4453.0f, 1800.0f, 3720.0f, 924.0f,
                                             4217.0f, 2656.0f, 3163.0f};

static int32_t plate_length(int32_t rate, int32_t i) {
  const float scale = (float)rate / 29761.0f;
  if (i == EC_PRE) return (int32_t)(0.01f * (float)rate + 0.5f);
  const int32_t n = (int32_t)(scale * kPlate[i] + 0.5f);
  return i == EC_MOD1 || i == EC_MOD2 ? n + 2 : n;
}

static inline float line_push(ec_line* l, float x) {
  const float old = l->b[l->at];
  l->b[l->at] = x;
  l->at = l->at + 1 == l->n ? 0 : l->at + 1;
  return old;
}

/* `n` frames before the newest. */
static inline float line_tap(const ec_line* l, int32_t n) {
  const int32_t i = l->at - 1 - n;
  return l->b[i < 0 ? i + l->n : i];
}

static inline float line_allpass(ec_line* l, float g, float x) {
  const float old = l->b[l->at];
  const float w = x - g * old;
  line_push(l, w);
  return old + g * w;
}

static inline float run_shelf(ec_shelf k, float* s, float x) {
  const float e = k.a * (x - *s);
  const float v = *s + e;
  *s += 2.0f * e;
  return v + k.h * (x - v);
}

static ec_shelf plate_shelf(float fs, double corner) {
  const double w = 6.283185307179586 * corner / (double)fs;
  const double f = w * w;
  const double q = f * 2.467401 / (f + 2.467401);
  const double g2 = 4.0 * q / (4.0 - q);
  const double h = f / (f + 2.467401);
  const double g = sqrt(g2);
  return (ec_shelf){(float)(g / (2.0 + g)), (float)sqrt(h + g2 * 0.25 * (h - 1.0))};
}

/* Half `k` of the plate, from what enters it to what its last delay takes. */
static inline float run_half(const echo* d, ec_plate* p, int32_t k, float x) {
  ec_line* l = &p->line[k == 0 ? EC_MOD1 : EC_MOD2];
  const float swing = 8.0f * (1.0f + ec_sin(ec_triangle(p->phase[k]) * 1.5707964f));
  p->phase[k] += d->plate_rate[k];
  if (p->phase[k] >= 1.0f) p->phase[k] -= 1.0f;
  const float at = fx_clamp(d->plate_scale * ((k == 0 ? 672.0f : 908.0f) + swing) - 1.0f, 0.0f,
                            (float)(l->n - 2));
  const int32_t i = (int32_t)at;
  const float f = at - (float)i;
  const float y = line_tap(l, i + 1) + (1.0f - f) / (1.0f + f) * (line_tap(l, i) - p->was[k]);
  p->was[k] = y;
  const float w = x + 0.7f * y;
  line_push(l, w);
  float z = line_push(l + 1, y - 0.7f * w);
  z = run_shelf(d->shelf[1], &p->shelf[1 + k], z) * d->decay;
  return line_allpass(l + 2, 0.5f, z);
}

static float run_plate(const echo* d, ec_plate* p, int32_t side, float x) {
  x = run_shelf(d->shelf[0], &p->shelf[0], line_push(&p->line[EC_PRE], x));
  for (int32_t i = 0; i < 4; ++i) x = line_allpass(&p->line[EC_AP + i], i < 2 ? 0.75f : 0.625f, x);
  ec_line* const l = p->line;
  const float h1 = x + d->decay * l[EC_D4].b[l[EC_D4].at];
  const float h2 = x + d->decay * l[EC_D3].b[l[EC_D3].at];
  line_push(&l[EC_D3], run_half(d, p, 0, h1));
  line_push(&l[EC_D4], run_half(d, p, 1, h2));
  static const int32_t kLine[2][7] = {{EC_D2, EC_D2, EC_D4, EC_AP2, EC_D1, EC_AP1, EC_D3},
                                      {EC_D1, EC_D1, EC_D3, EC_AP1, EC_D2, EC_AP2, EC_D4}};
  static const float kTap[2][7] = {{266, 2974, 1996, 1913, 1990, 187, 1066},
                                   {353, 3627, 2673, 1228, 2111, 335, 121}};
  float sum = 0.0f;
  for (int32_t i = 0; i < 7; ++i) {
    const float t = line_tap(&l[kLine[side][i]], (int32_t)(d->plate_scale * kTap[side][i] + 0.5f));
    sum += i < 3 ? t : -t;
  }
  return 0.6f * sum;
}

/* The reverb of `x`, at its level. */
static void run_reverb(echo* d, const float x[2], float out[2]) {
  const float mid = (x[0] + x[1]) * 0.5f;
  const float side = (x[0] - x[1]) * 0.35355338f;
  out[0] = d->level * run_plate(d, &d->plate[0], 0, mid + side);
  out[1] = d->level * run_plate(d, &d->plate[1], 1, mid - side);
}

static void lay_plate(echo* d, int32_t rate) {
  float* at = d->plate_mem;
  for (int32_t k = 0; k < 2; ++k) {
    for (int32_t i = 0; i < EC_PLATE_LINES; ++i) {
      d->plate[k].line[i] = (ec_line){at, plate_length(rate, i), 0};
      at += d->plate[k].line[i].n;
    }
  }
}

static void rest_plate(echo* d) {
  for (int32_t k = 0; k < 2; ++k) {
    memset(d->plate[k].shelf, 0, sizeof(d->plate[k].shelf));
    memset(d->plate[k].was, 0, sizeof(d->plate[k].was));
    memset(d->plate[k].phase, 0, sizeof(d->plate[k].phase));
  }
}

/* ---- the hiss, the hum and the wobble ---- */

/* Levels in dB per octave from 31 Hz, then the hum's at 50 and 150 Hz, for
 * five kinds of noise. */
static const int8_t kNoise[5][EC_BANDS + 2] = {
    {-51, -41, -36, -39, -37, -33, -36, -35, -35, -38, -29, -27},
    {-39, -36, -36, -40, -47, -48, -42, -36, -33, -35, -32, -32},
    {-45, -30, -36, -29, -40, -41, -44, -46, -46, -30, -6, -29},
    {-52, -34, -20, -24, -36, -43, -46, -46, -45, -45, -21, -21},
    {-41, -30, -36, -35, -37, -37, -36, -39, -46, -50, -10, -35},
};

/* Four kinds of wobble, around the frequencies beside them. */
static const int8_t kWobble[4][EC_WOBBLE_BANDS] = {
    {-17, -14, -17, -26, -28, -29, -35, -37},
    {-16, -14, -13, -22, -23, -26, -29, -32},
    {-20, -26, -21, -13, -13, -15, -18, -20},
    {-38, -34, -32, -27, -24, -17, -12, -15},
};
static const float kWobbleFreq[EC_WOBBLE_BANDS] = {0.32f, 0.71f, 1.41f, 2.83f,
                                                   5.66f, 11.3f, 22.6f, 40.0f};
#define EC_WOBBLE_RATE 100.0f
#define EC_BAND_K 0.70710677f

/* xorshift32, -1..1. */
static inline float ec_random(uint32_t* s) {
  *s ^= *s << 13;
  *s ^= *s >> 17;
  *s ^= *s << 5;
  return (float)(int32_t)*s * 4.656613e-10f;
}

/* The kinds beside `kind`, 0..1 over `count` of them, and their gains. */
static int32_t ec_kinds(float kind, int32_t count, float gain[2]) {
  const float x = kind * (float)(count - 1);
  const int32_t i = (int32_t)x < count - 2 ? (int32_t)x : count - 2;
  const float f = x - (float)i;
  gain[0] = ec_sin((1.0f - f) * 1.5707964f);
  gain[1] = ec_sin(f * 1.5707964f);
  return i;
}

/* An octave of white noise at `w` radians a frame comes out at `a` dB and
 * `b` dB together, each at its gain. */
static float band_level(const float gain[2], int32_t a, int32_t b, float w) {
  const float la = gain[0] * ec_db((float)a), lb = gain[1] * ec_db((float)b);
  const float alpha = le_sinf(w) * 0.5f * EC_BAND_K;
  return sqrtf((la * la + lb * lb) * 3.0f * (1.0f + alpha) / alpha);
}

static float run_bands(ec_svf* z, const float* g, const float* level, int32_t n, float x) {
  float sum = 0.0f;
  for (int32_t i = 0; i < n; ++i) {
    const float h = 1.0f / (1.0f + g[i] * (g[i] + EC_BAND_K));
    const float a = g[i] * h * (x - z[i].s2 - (g[i] + EC_BAND_K) * z[i].s1);
    const float band = z[i].s1 + a;
    const float low = z[i].s2 + g[i] * band;
    z[i].s1 = band + a;
    z[i].s2 = low + g[i] * band;
    sum += level[i] * EC_BAND_K * band;
  }
  return sum;
}

static void noise_levels(echo* d) {
  const float* v = d->v.now;
  float gain[2];
  const float noise = v[LE_IFX_ECHO_NOISE_ON] != 0.0f ? v[LE_IFX_ECHO_NOISE] : 0.0f;
  d->hiss_gain = noise > 0.0f ? ec_db(-60.0f * (1.0f - noise)) : 0.0f;
  if (d->hiss_gain > 0.0f) {
    const int32_t k = ec_kinds(v[LE_IFX_ECHO_NOISE_TYPE], 5, gain);
    for (int32_t i = 0; i < EC_BANDS; ++i) {
      const float w = 6.2831855f * 31.25f * (float)(1 << i) / d->fs;
      const int past = w > 2.6f;
      d->band_g[i] = past ? 0.0f : fx_tan_half(w);
      d->band_level[i] = past ? 0.0f : band_level(gain, kNoise[k][i], kNoise[k + 1][i], w);
    }
    for (int32_t i = 0; i < 2; ++i) {
      d->hum[i] = gain[0] * ec_db(kNoise[k][EC_BANDS + i]) +
                  gain[1] * ec_db(kNoise[k + 1][EC_BANDS + i]);
    }
  }
  const float wobble = v[LE_IFX_ECHO_WOBBLE_ON] != 0.0f ? v[LE_IFX_ECHO_WOBBLE] : 0.0f;
  d->wobble_gain = wobble * wobble * wobble;
  if (d->wobble_gain > 0.0f) {
    const int32_t k = ec_kinds(v[LE_IFX_ECHO_WOBBLE_TYPE], 4, gain);
    for (int32_t i = 0; i < EC_WOBBLE_BANDS; ++i) {
      const float w = 6.2831855f * kWobbleFreq[i] / EC_WOBBLE_RATE;
      d->slow_g[i] = fx_tan_half(w);
      d->slow_level[i] = band_level(gain, kWobble[k][i], kWobble[k + 1][i], w);
    }
  }
}

static float run_hiss(echo* d) {
  float x = run_bands(d->band, d->band_g, d->band_level, EC_BANDS, ec_random(&d->seed));
  for (int32_t i = 0; i < 2; ++i) {
    x += d->hum[i] * ec_sin(ec_triangle(d->hum_phase[i]) * 1.5707964f);
    d->hum_phase[i] += (i == 0 ? 50.0f : 150.0f) / d->fs;
    if (d->hum_phase[i] >= 1.0f) d->hum_phase[i] -= 1.0f;
  }
  return x * d->hiss_gain;
}

static float run_wobble(echo* d) {
  const float* y = d->slow_at;
  const float x = ec_curve(y[0], y[1], y[2], y[3], d->slow_phase);
  d->slow_phase += EC_WOBBLE_RATE / d->fs;
  if (d->slow_phase >= 1.0f) {
    d->slow_phase -= 1.0f;
    memmove(d->slow_at, d->slow_at + 1, 3 * sizeof(float));
    const float next =
        run_bands(d->slow, d->slow_g, d->slow_level, EC_WOBBLE_BANDS, ec_random(&d->seed));
    d->slow_at[3] = fx_clamp(next, -0.95f, 0.95f);
  }
  return x * d->wobble_gain;
}

/* ---- the modulation ---- */

/* The modulation's cycle, in bars. */
static const float kBars[22] = {8.0f,         6.0f,          4.0f,         3.0f,        2.0f,
                                1.5f,         1.0f,          0.75f,        0.5f,        0.375f,
                                1.0f / 3.0f,  0.3125f,       0.25f,        0.1875f,     1.0f / 6.0f,
                                0.125f,       1.0f / 12.0f,  0.0625f,      1.0f / 24.0f, 0.03125f,
                                1.0f / 48.0f, 0.015625f};

static void ec_rate(echo* d) {
  const float* v = d->v.now;
  const float f = v[LE_IFX_ECHO_MOD_SYNC] != 0.0f
                      ? d->bpm / (kBars[(int32_t)v[LE_IFX_ECHO_MOD_RATE]] * 240.0f)
                      : ec_log(v[LE_IFX_ECHO_MOD_FREQ], 0.01f, 40.0f);
  d->rate = fx_clamp(f, 0.0f, d->fs * 0.5f) / d->fs;
}

/* The beats of a cycle of the modulation at the tempo. */
static double ec_beats(const echo* d) {
  return 4.0 * (double)kBars[(int32_t)d->v.now[LE_IFX_ECHO_MOD_RATE]];
}

/* The modulation at the tempo goes where the song is, `i` frames on. */
static void ec_to_song(echo* d, int32_t i) {
  if (d->v.now[LE_IFX_ECHO_MOD_SYNC] == 0.0f) return;
  d->phase = (float)fx_song_turn(&d->song, i, ec_beats(d));
  d->before = d->phase > 0.0f ? d->phase - d->rate : 1.0f;
}

static inline float ec_wave(int32_t wave, float p) {
  switch (wave) {
    case 0:
      return ec_sin(ec_triangle(p) * 1.5707964f);
    case 1:
      return ec_triangle(p);
    case 2:
      return p < 0.5f ? 2.0f * p : 2.0f * p - 2.0f;
    case 3:
      return p < 0.5f ? -2.0f * p : 2.0f - 2.0f * p;
    default:
      return p < 0.5f ? 1.0f : -1.0f;
  }
}

/* `x`: what its envelope hears. */
static void run_modulation(echo* d, const float x[2], float out[2]) {
  float w[2];
  if (d->wave == 5) {
    if (d->phase < d->before) {
      d->step[0] = ec_random(&d->random);
      d->step[1] = ec_random(&d->random);
    }
    const float t = 4.0f * fabsf(d->offset - 0.25f);
    w[0] = d->step[0];
    w[1] = t * (d->offset <= 0.25f ? d->step[0] : -d->step[0]) + (1.0f - t) * d->step[1];
  } else {
    float p = d->phase + d->offset;
    if (p >= 1.0f) p -= 1.0f;
    w[0] = ec_wave(d->wave, d->phase);
    w[1] = ec_wave(d->wave, p);
  }
  d->before = d->phase;
  d->phase += d->rate + d->lean;
  if (d->phase >= 1.0f) d->phase -= 1.0f;
  for (int32_t c = 0; c < 2; ++c) {
    ec_channel* h = &d->ch[c];
    const float a = fabsf(x[c]);
    h->env = ec_follow(h->env, a > h->env ? d->attack : d->release, a);
    const float raw = 10.0f * h->env * d->envelope + w[c] * (1.0f - d->envelope);
    h->mod = ec_follow(h->mod, d->smooth, raw);
    out[c] = h->mod;
  }
}

/* ---- the gate and the ducking ---- */

static float run_gate(echo* d, float peak) {
  const float held = d->gate_env * d->gate_hold;
  d->gate_env = peak > held ? peak : held;
  d->gate_open = d->gate_env > (d->gate_open ? 0.5f * d->gate_at : d->gate_at);
  d->gate = d->gate_open ? ec_follow(d->gate, d->gate_open_c, 1.0f)
                         : ec_follow(d->gate, d->gate_close_c, 0.0f);
  return d->gate;
}

static float run_ducking(echo* d, float peak) {
  union {
    float f;
    uint32_t i;
  } x = {peak > 1.0e-6f ? peak : 1.0e-6f};
  const float e = (float)((int32_t)(x.i >> 23) - 127);
  x.i = (x.i & 0x7fffffu) | 0x3f800000u;
  const float t = x.f - 1.0f;
  const float octaves =
      e + t * (2.11962f + t * (0.38833f - 0.038424f * t)) / (t + 1.46953f);
  const float over = octaves * 0.30103f * 20.0f - d->duck_at;
  const float goal = over > 0.0f ? -0.8f * over : 0.0f;
  d->duck = ec_follow(d->duck, d->duck_c[d->duck > goal ? 0 : 1], goal);
  return ec_db(d->duck);
}

/* ---- the parameters ---- */

static void ec_tune(echo* d, int32_t c, float by) {
  for (int32_t i = 0; i < 2; ++i) {
    d->tune[c][i] = ec_tangent(d, (double)((float)d->cutoff[i] * by));
  }
}

static void ec_coefficients(echo* d) {
  const float* v = d->v.now;
  const float fs = d->fs;
  d->input = ec_db(v[LE_IFX_ECHO_INPUT]);
  d->output = ec_power(v[LE_IFX_ECHO_OUTPUT], 0.0f, 4.0f, 2.0f);
  const float turned = v[LE_IFX_ECHO_INVERT] != 0.0f ? -1.0f : 1.0f;
  const float feedback = v[LE_IFX_ECHO_FEEDBACK];
  d->feedback = turned * (d->mode == 1 ? feedback * feedback : feedback);
  d->cross = turned;

  d->cutoff[0] = (double)ec_log(v[LE_IFX_ECHO_HIGH_PASS], 20.0f, 20000.0f);
  d->cutoff[1] = (double)ec_log(v[LE_IFX_ECHO_LOW_PASS], 20.0f, 20000.0f);
  d->loop[0] = ec_resonance((double)v[LE_IFX_ECHO_HIGH_PASS_RES]);
  d->loop[1] = ec_resonance((double)v[LE_IFX_ECHO_LOW_PASS_RES]);
  const float swing = v[LE_IFX_ECHO_MOD_FILTER];
  d->swing = 4.0f * swing * swing * swing;
  for (int32_t c = 0; c < 2; ++c) ec_tune(d, c, 1.0f);

  ec_rate(d);
  d->offset = v[LE_IFX_ECHO_MOD_PHASE] / 360.0f;
  d->envelope = v[LE_IFX_ECHO_MOD_ENVELOPE];
  const float bend = v[LE_IFX_ECHO_MOD_TIME];
  d->depth = bend * bend * bend * (v[LE_IFX_ECHO_MOD_TIMES_FOUR] != 0.0f ? 3.0f : 1.0f);

  d->gate_at = ec_db(v[LE_IFX_ECHO_GATE_THRESHOLD]);
  d->gate_close_c = ec_pole(ec_log(v[LE_IFX_ECHO_GATE_RELEASE], 0.0001f, 3.0f) * fs);
  d->duck_at = v[LE_IFX_ECHO_DUCK_THRESHOLD];
  d->duck_c[1] = ec_pole(ec_log(v[LE_IFX_ECHO_DUCK_RELEASE], 0.02f, 1.5f) * fs);

  d->level = v[LE_IFX_ECHO_REVERB];
  d->decay = v[LE_IFX_ECHO_REVERB_DECAY];
  noise_levels(d);

  d->width = v[LE_IFX_ECHO_WIDTH];
  const float x = v[LE_IFX_ECHO_DRY_WET];
  if (v[LE_IFX_ECHO_DRY_WET_MODE] == 0.0f) {
    d->dry = 1.0f - x;
    d->wet = x;
  } else {
    const float t = fx_clamp(0.5f + 0.5f * ec_sin((2.0f * x - 1.0f) * 1.5707964f), 0.0f, 1.0f);
    d->dry = fx_clamp(ec_sin((1.0f - t) * 1.5707964f), 0.0f, 1.0f);
    d->wet = fx_clamp(ec_sin(t * 1.5707964f), 0.0f, 1.0f);
  }
}

/* The switches and choices, once the coefficients are worked out. */
static void ec_choices(echo* d) {
  const float* v = d->v.goal;
  const int32_t gate = v[LE_IFX_ECHO_GATE_ON] != 0.0f;
  if (gate && !d->gate_on) d->gate_env = d->gate = 0.0f, d->gate_open = 0;
  d->gate_on = gate;
  const int32_t duck = v[LE_IFX_ECHO_DUCK_ON] != 0.0f;
  if (duck && !d->duck_on) d->duck = 0.0f;
  d->duck_on = duck;
  const int32_t filter = v[LE_IFX_ECHO_FILTER_ON] != 0.0f;
  if (filter && !d->filter_on) rest_filters(d);
  d->filter_on = filter;
  d->wave = (int32_t)v[LE_IFX_ECHO_MOD_WAVE];
  d->clip_dry = v[LE_IFX_ECHO_CLIP_DRY] != 0.0f;
  d->glide_c = ec_pole(d->fs * ec_power(v[LE_IFX_ECHO_GLIDE], 0.01f, 1.0f, 3.33f));
  d->place = (int32_t)v[LE_IFX_ECHO_REVERB_PLACE];
  ec_times(d);
  const int32_t repitch = v[LE_IFX_ECHO_REPITCH] != 0.0f;
  if (repitch != d->repitch) {
    d->repitch = repitch;
    ec_settle(d);
  }
}

/* As it starts, but for the plate's lines, which hold silence by then. */
static void ec_start(echo* d) {
  d->head = 3;
  d->count = 4;
  d->tap = 0;
  ec_settle(d);
  d->phase = 0.0f;
  d->before = 1.0f;
  d->gate_env = d->gate = d->duck = 0.0f;
  d->gate_open = 0;
  for (int32_t c = 0; c < 2; ++c) {
    memset(d->ch[c].buf, 0, 4 * sizeof(float));
    d->ch[c].env = d->ch[c].mod = 0.0f;
  }
  rest_filters(d);
  rest_plate(d);
  d->quiet_in = d->quiet_out = 0;
}

/* ---- the table's functions ---- */

static size_t ec_size(int32_t rate) {
  size_t frames = 2 * ((size_t)(8 * rate + 4) + (size_t)(8 * rate + 2));
  for (int32_t i = 0; i < EC_PLATE_LINES; ++i) frames += 2 * (size_t)plate_length(rate, i);
  return sizeof(echo) + sizeof(float) * frames;
}

static void ec_init(void* p, int32_t rate, const float* v) {
  echo* d = (echo*)p;
  const float fs = (float)rate;
  d->fs = fs;
  d->bpm = 120.0f;
  d->size = 8 * rate + 4;
  d->speeds = 8 * rate + 2;
  float* at = (float*)(d + 1);
  for (int32_t c = 0; c < 2; ++c) {
    d->ch[c].buf = at;
    d->ch[c].speed = at + d->size;
    at += d->size + d->speeds;
  }
  d->plate_mem = at;
  lay_plate(d, rate);
  for (int32_t i = 0; i < EC_PLATE_LINES; ++i) d->plate_frames += 2 * plate_length(rate, i);
  d->plate_scale = fs / 29761.0f;
  d->plate_rate[0] = 0.07f / fs;
  d->plate_rate[1] = 0.1f / fs;
  d->shelf[0] = plate_shelf(fs, 16000.0);
  d->shelf[1] = plate_shelf(fs, 12000.0);
  d->rest_out = plate_length(rate, EC_PRE) + plate_length(rate, EC_D1) + plate_length(rate, EC_D3);
  d->fade_frames = (int32_t)(0.025f * fs);
  d->rest = ec_tanh(ec_tanh(0.0025f));
  d->gc = d->blocker = 2.0e-5 * (double)fs;
  static const double kStage[5] = {0.0, 2.7e-8, 2.6e-8, 2.8e-8, 2.7e-8};
  for (int32_t i = 1; i < 5; ++i) d->g[i] = 2.0 * (double)fs * kStage[i];
  d->attack = ec_pole(0.008f * fs);
  d->release = ec_pole(0.222f * fs);
  d->smooth = ec_pole(0.005305165f * fs);
  d->gate_hold = 1.0f - ec_pole(0.03f * fs);
  d->gate_open_c = ec_pole(0.001f * fs);
  d->duck_c[0] = ec_pole(0.01f * fs);
  d->random = 0x2545f491u;
  d->seed = 0x9e3779b9u;
  d->repitch = -1;
  fx_song_init(&d->song, rate);
  fx_glide_init(&d->v, rate, v, LE_IFX_ECHO_PARAMS);
  memcpy(d->v.goal, v, sizeof(float) * LE_IFX_ECHO_PARAMS);
  d->mode = (int32_t)v[LE_IFX_ECHO_CHANNELS];
  ec_coefficients(d);
  ec_choices(d);
  if (d->wobble_gain > 0.0f) {
    for (int32_t i = 0; i < 512; ++i) {
      run_bands(d->slow, d->slow_g, d->slow_level, EC_WOBBLE_BANDS, ec_random(&d->seed));
    }
  }
  ec_start(d);
}

static void ec_set_values(void* p, const float* v) {
  echo* d = (echo*)p;
  d->song.moved |= d->v.now[LE_IFX_ECHO_MOD_SYNC] != v[LE_IFX_ECHO_MOD_SYNC] ||
                   d->v.now[LE_IFX_ECHO_MOD_RATE] != v[LE_IFX_ECHO_MOD_RATE];
  fx_glide_to(&d->v, v, ec_jumps);
  d->mode = (int32_t)v[LE_IFX_ECHO_CHANNELS];
  ec_coefficients(d);
  ec_choices(d);
}

static void ec_set_tempo(void* p, float bpm) {
  echo* d = (echo*)p;
  if (bpm == d->bpm) return;
  d->bpm = bpm;
  ec_times(d);
  ec_rate(d);
  if (!d->awake) ec_settle(d);
}

static void ec_set_beat(void* p, const le_inst_beat* beat) {
  fx_song_set(&((echo*)p)->song, beat);
}

/* The plate's lines a piece a call; the rest at once, at the end. */
static int ec_reset(void* p) {
  echo* d = (echo*)p;
  enum { PIECE = 16384 };
  const int32_t rest = d->plate_frames - d->cleared;
  const int32_t n = rest < PIECE ? rest : PIECE;
  memset(d->plate_mem + d->cleared, 0, sizeof(float) * (size_t)n);
  d->cleared += n;
  if (d->cleared < d->plate_frames) return 0;
  d->cleared = 0;
  d->awake = 0;
  ec_start(d);
  return 1;
}

static void run_frame(echo* d, float* left, float* right) {
  const float in[2] = {*left, *right};
  float heard[2] = {in[0], in[1]};
  if (d->mode == 2) {
    heard[0] = (in[0] + in[1]) * 0.5f;
    heard[1] = (in[0] - in[1]) * 0.5f;
  }
  float mod[2], bend[2], s[2];
  run_modulation(d, heard, mod);
  const float wobble = d->wobble_gain > 0.0f ? run_wobble(d) : 0.0f;
  for (int32_t c = 0; c < 2; ++c) bend[c] = wobble + mod[c] * d->depth;
  read_tapes(d, bend, s);
  if (d->mode == 2) {
    const float m = s[0];
    s[0] = m + s[1];
    s[1] = m - s[1];
  }
  for (int32_t c = 0; c < 2; ++c) {
    if (!d->filter_on) {
      s[c] = ec_saturate(s[c], d->rest);
    } else if (d->swing > 0.0f) {
      ec_tune(d, c, ec_exp2(d->swing * mod[c]));
    }
  }
  if (d->filter_on) run_filters(d, s);
  const int32_t place = d->level > 0.0f ? d->place : -1;
  float verb[2] = {0.0f, 0.0f};
  if (place == 2) run_reverb(d, s, verb);

  /* what enters the lines */
  const float hiss = d->hiss_gain > 0.0f ? run_hiss(d) : 0.0f;
  float x[2] = {in[0] * d->input + hiss, in[1] * d->input + hiss};
  const float peak = fmaxf(fabsf(in[0]), fabsf(in[1]));
  if (d->gate_on) {
    const float g = run_gate(d, peak);
    x[0] *= g;
    x[1] *= g;
  }
  if (place == 0) {
    float r[2];
    run_reverb(d, x, r);
    x[0] += r[0];
    x[1] += r[1];
  }
  const float back[2] = {s[0] + d->level * verb[0], s[1] + d->level * verb[1]};
  float w[2];
  if (d->mode == 1) {
    w[0] = (x[0] + x[1]) * 0.70710677f + back[1] * d->feedback;
    w[1] = back[0] * d->cross;
  } else {
    w[0] = x[0] + back[0] * d->feedback;
    w[1] = x[1] + back[1] * d->feedback;
  }
  const int32_t written = fabsf(w[0]) > 1.0e-6f || fabsf(w[1]) > 1.0e-6f;
  d->quiet_in = written ? 0 : d->quiet_in < d->size ? d->quiet_in + 1 : d->size;
  if (d->mode == 2) {
    const float l = w[0];
    w[0] = (l + w[1]) * 0.5f;
    w[1] = (l - w[1]) * 0.5f;
  }
  d->head = d->head + 1 == d->size ? 0 : d->head + 1;
  if (d->count < d->size) ++d->count;
  d->ch[0].buf[d->head] = w[0];
  d->ch[1].buf[d->head] = w[1];

  /* what comes out */
  float wet[2] = {s[0] + verb[0], s[1] + verb[1]};
  if (place == 1) {
    float r[2];
    run_reverb(d, wet, r);
    wet[0] += r[0];
    wet[1] += r[1];
  }
  const float mid = (wet[0] + wet[1]) * 0.5f;
  const float side = d->width * (wet[0] - wet[1]) * 0.5f;
  wet[0] = mid + side;
  wet[1] = mid - side;
  const int32_t sounds = fabsf(wet[0]) > 1.0e-6f || fabsf(wet[1]) > 1.0e-6f;
  d->quiet_out = sounds ? 0 : d->quiet_out < d->rest_out ? d->quiet_out + 1 : d->rest_out;
  const float gain = (d->duck_on ? run_ducking(d, peak) : 1.0f) * d->output * d->wet;
  float dry[2] = {in[0], in[1]};
  if (d->clip_dry) {
    for (int32_t c = 0; c < 2; ++c) dry[c] = ec_saturate(in[c] * d->input, d->rest) * d->output;
  }
  *left = dry[0] * d->dry + wet[0] * gain;
  *right = dry[1] * d->dry + wet[1] * gain;
}

static void ec_process(void* p, float* left, float* right, int32_t frames) {
  echo* d = (echo*)p;
  if (d->awake && d->song.moved) ec_to_song(d, 0);
  d->song.moved = 0; /* asleep, it goes there as it wakes */
  d->lean = d->awake && d->v.now[LE_IFX_ECHO_MOD_SYNC] != 0.0f
                ? (float)fx_song_lean(&d->song, 0, ec_beats(d), (double)d->phase, frames)
                : 0.0f;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t end = at + fx_glide_run(&d->v, frames - at, &moved);
    if (moved) ec_coefficients(d);
    const int hisses = d->hiss_gain > 0.0f && !d->gate_on;
    for (; at < end; ++at) {
      if (!d->awake) {
        if (!hisses && left[at] == 0.0f && right[at] == 0.0f) continue;
        ec_start(d);
        ec_to_song(d, at);
        d->awake = 1;
      }
      run_frame(d, &left[at], &right[at]);
      if (!hisses && d->quiet_in == d->size && d->quiet_out == d->rest_out) d->awake = 0;
    }
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_echo = {
    .id = LE_INST_FX_ECHO,
    .params = LE_IFX_ECHO_PARAMS,
    .size = ec_size,
    .def = ec_default,
    .clamp = ec_clamp,
    .init = ec_init,
    .set_values = ec_set_values,
    .set_tempo = ec_set_tempo,
    .set_beat = ec_set_beat,
    .reset = ec_reset,
    .process = ec_process,
};
