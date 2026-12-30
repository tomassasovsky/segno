/*
 * instrument_fx_reverb.c — LE_INST_FX_REVERB (SEG-109): ten early reflections
 * of the filtered input, a diffuser of parallel lines, and a tail: a network
 * of 4 to 10 lines that feed each other through an orthogonal matrix, each
 * with shelves and all-passes in its loop. Even channels sum to the left,
 * odd ones to the right.
 *
 * Every line writes first and then reads: a delay of 0 is the sample just
 * written. The effect sleeps through silence and wakes on the first sample
 * that sounds, where its modulation starts.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_reverb_tables.h"

#define RV_DECAY 8.833317f /* a line loses e^-this in a decay's time */
#define RV_SHELF_K 1.4357498f

typedef struct rv_svf { float s1, s2; } rv_svf;

/* A bank of RV_LINES lines, a frame's samples side by side. */
typedef struct rv_bank {
  float* buf;
  int32_t size, head;
  int32_t at[RV_LINES]; /* each line's delay */
  float gain[RV_LINES];
} rv_bank;

typedef struct reverb {
  fx_glide v;
  float fs;
  int32_t lines, density;
  /* the size has a glide of its own */
  float size, size_goal, size_step;
  int32_t size_left, size_tick;
  /* the input's band */
  float g_low, g_high;
  rv_svf low, high;
  /* the early reflections */
  float* early;
  int32_t early_size, early_head;
  float tap_frames[RV_TAPS], tap_gain[RV_TAPS];
  float tap_now[RV_TAPS]; /* modulated */
  float tap_a[RV_TAPS], tap_b[RV_TAPS], tap_k[RV_TAPS];
  float spin;
  int32_t spin_tick;
  /* the diffuser and its low-pass */
  rv_bank diffuser;
  float b0, b1, a1, a2;
  float z1[RV_LINES], z2[RV_LINES];
  /* the tail */
  rv_bank main, first, second;
  float main_length[RV_LINES];
  float chorus, chorus_k[2], chorus_a[2], chorus_b[2];
  int32_t shelf_low, shelf_high, low_pass; /* which of the loop's filters run */
  float gl[RV_LINES], cl[RV_LINES], bl[RV_LINES]; /* the low shelf: g, gain, k√gain */
  float gh[RV_LINES], ch[RV_LINES], bh[RV_LINES];
  float alpha;
  rv_svf sl[RV_LINES], sh[RV_LINES];
  float lp[RV_LINES];
  float diffusion;
  float feedback[RV_LINES];
  int32_t cut;
  /* the output */
  float* tail_out;
  float* early_out; /* both stereo */
  int32_t tail_size, tail_head, tail_at;
  int32_t out_size, out_head, out_at;
  float early_gain, tail_gain, dry, same, cross;
  /* sleep */
  int32_t awake, quiet_in, quiet_out;
  size_t cleared; /* how far a reset has come */
} reverb;

/* ---- its size ---- */

/* A length rounded up to 8 frames. */
static float rv_snap(float frames) {
  return 8.0f * (float)(int32_t)((frames + 7.1f) * 0.125f) + 0.01f;
}

typedef struct rv_sizes { int32_t early, diffuser, main, first, second, tail, out; } rv_sizes;

static rv_sizes sizes_at(int32_t sample_rate) {
  const float fs = (float)sample_rate;
  const float c = 0.00825f * fs;
  return (rv_sizes){
      .early = (int32_t)(0.9841425f * fs),
      .diffuser = (int32_t)(0.29072675f * fs),
      .main = (int32_t)rv_snap(133.1f * c),
      .first = (int32_t)rv_snap(99.57751f * c) + 1,
      .second = (int32_t)rv_snap(49.5f * c) + 1,
      .tail = (int32_t)(0.0735f * fs) + 8,
      .out = (int32_t)(0.01155f * fs) + 8,
  };
}

static size_t rv_size(int32_t sample_rate) {
  const rv_sizes s = sizes_at(sample_rate);
  const size_t banks = (size_t)(s.diffuser + s.main + s.first + s.second);
  return sizeof(reverb) +
         sizeof(float) * ((size_t)s.early + RV_LINES * banks + 2 * (size_t)(s.tail + s.out));
}

static float rv_default(int32_t p) {
  switch (p) {
    case LE_IFX_REVERB_PREDELAY:
      return 2.5f;
    case LE_IFX_REVERB_BAND_FREQ:
      return 830.0f;
    case LE_IFX_REVERB_BAND_WIDTH:
      return 5.85f;
    case LE_IFX_REVERB_SPIN_RATE:
      return 0.2977f;
    case LE_IFX_REVERB_SPIN_AMOUNT:
      return 17.5f;
    case LE_IFX_REVERB_SHAPE:
      return 0.5f;
    case LE_IFX_REVERB_HIGH_FREQ:
      return 4500.0f;
    case LE_IFX_REVERB_HIGH_GAIN:
      return 0.7f;
    case LE_IFX_REVERB_LOW_FREQ:
      return 90.0f;
    case LE_IFX_REVERB_LOW_GAIN:
      return 0.75f;
    case LE_IFX_REVERB_CHORUS_RATE:
    case LE_IFX_REVERB_CHORUS_AMOUNT:
      return 0.02f;
    case LE_IFX_REVERB_DECAY:
      return 1200.0f;
    case LE_IFX_REVERB_DIFFUSION:
      return 0.6f;
    case LE_IFX_REVERB_SCALE:
      return 0.4f;
    case LE_IFX_REVERB_SIZE:
    case LE_IFX_REVERB_STEREO:
      return 100.0f;
    case LE_IFX_REVERB_SMOOTHING:
      return 2.0f;
    case LE_IFX_REVERB_DRY_WET:
      return 0.55f;
    case LE_IFX_REVERB_LOW_CUT_ON:
    case LE_IFX_REVERB_HIGH_TYPE:
    case LE_IFX_REVERB_LOW_ON:
    case LE_IFX_REVERB_FREEZE:
      return 0.0f;
    default: /* the other switches, the density and the two levels */
      return 1.0f;
  }
}

static float rv_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_REVERB_PREDELAY:
      return fx_clamp(v, 0.5f, 250.0f);
    case LE_IFX_REVERB_BAND_FREQ:
      return fx_clamp(v, 50.0f, 18000.0f);
    case LE_IFX_REVERB_BAND_WIDTH:
      return fx_clamp(v, 0.5f, 9.0f);
    case LE_IFX_REVERB_SPIN_RATE:
      return fx_clamp(v, 0.074f, 1.3f);
    case LE_IFX_REVERB_SPIN_AMOUNT:
      return fx_clamp(v, 2.0f, 55.0f);
    case LE_IFX_REVERB_HIGH_FREQ:
      return fx_clamp(v, 20.0f, 16000.0f);
    case LE_IFX_REVERB_LOW_FREQ:
      return fx_clamp(v, 20.0f, 15000.0f);
    case LE_IFX_REVERB_HIGH_GAIN:
    case LE_IFX_REVERB_LOW_GAIN:
      return fx_clamp(v, 0.2f, 1.0f);
    case LE_IFX_REVERB_CHORUS_RATE:
      return fx_clamp(v, 0.01f, 8.0f);
    case LE_IFX_REVERB_CHORUS_AMOUNT:
      return fx_clamp(v, 0.01f, 4.0f);
    case LE_IFX_REVERB_DECAY:
      return fx_clamp(v, 200.0f, 60000.0f);
    case LE_IFX_REVERB_DIFFUSION:
      return fx_clamp(v, 0.001f, 0.96f);
    case LE_IFX_REVERB_SCALE:
      return fx_clamp(v, 0.05f, 1.0f);
    case LE_IFX_REVERB_SIZE:
      return fx_clamp(v, 0.222f, 500.0f);
    case LE_IFX_REVERB_SMOOTHING:
      return fx_choice(v, 2.0f);
    case LE_IFX_REVERB_STEREO:
      return fx_clamp(v, 0.0f, 120.0f);
    case LE_IFX_REVERB_DENSITY:
      return fx_choice(v, 3.0f);
    case LE_IFX_REVERB_REFLECT:
    case LE_IFX_REVERB_DIFFUSE:
      return fx_clamp(v, 0.03f, 1.9953f);
    case LE_IFX_REVERB_SHAPE:
    case LE_IFX_REVERB_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

/* The switches and choices, and the size, which glides on its own. */
static int rv_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_REVERB_ON:
    case LE_IFX_REVERB_LOW_CUT_ON:
    case LE_IFX_REVERB_HIGH_CUT_ON:
    case LE_IFX_REVERB_SPIN_ON:
    case LE_IFX_REVERB_HIGH_ON:
    case LE_IFX_REVERB_HIGH_TYPE:
    case LE_IFX_REVERB_LOW_ON:
    case LE_IFX_REVERB_CHORUS_ON:
    case LE_IFX_REVERB_FREEZE:
    case LE_IFX_REVERB_FLAT:
    case LE_IFX_REVERB_CUT:
    case LE_IFX_REVERB_SIZE:
    case LE_IFX_REVERB_SMOOTHING:
    case LE_IFX_REVERB_DENSITY:
      return 1;
    default:
      return 0;
  }
}

/* ---- the coefficients ---- */

static float rv_exp(float x) { return fx_exp2(1.442695f * x); }

/* The gain over `frames`, at `slope`. */
static float decay_gain(const reverb* r, float slope, float frames) {
  return rv_exp(-RV_DECAY * slope * (frames / r->fs));
}

/* `frames` as a line's length. */
static void set_line(reverb* r, rv_bank* bank, int32_t i, float frames, float slope, int snap,
                     int32_t extra) {
  const float length = snap ? rv_snap(frames) : frames;
  const int32_t at = (int32_t)length + extra;
  bank->at[i] = at < bank->size ? at : bank->size - 1;
  bank->gain[i] = decay_gain(r, slope, length);
  if (bank == &r->main) r->main_length[i] = length;
}

static void place_taps(reverb* r) {
  for (int32_t i = 0; i < RV_TAPS; ++i) {
    const float t = r->tap_frames[i] * (1.0f + r->spin * r->tap_b[i]);
    r->tap_now[i] = fx_clamp(t, 1.0f, (float)(r->early_size - 2));
  }
}

static void rv_coefficients(reverb* r) {
  const float* v = r->v.now;
  const float fs = r->fs;
  const float turn = 6.2831855f / fs;
  const int32_t q = r->density;
  const int smooth = v[LE_IFX_REVERB_SMOOTHING] != 0.0f;
  const float cube = le_powf(r->size, 1.0f / 3.0f);
  const float c3 = cube > 0.0001f ? cube : 0.0001f;
  const float shape = v[LE_IFX_REVERB_SHAPE];
  const float seconds = fx_log_param(v[LE_IFX_REVERB_DECAY], 200.0f, 60000.0f) * 0.001f;
  const float base = 1.0f / (1.15f * seconds);
  const float before = base * (shape + 0.5f); /* the slope ahead of the tail */
  const int frozen = v[LE_IFX_REVERB_FREEZE] != 0.0f;
  const float slope = frozen ? 0.0f : base;

  /* the input's band; an edge that is off sits at its limit */
  const float freq = fx_log_param(v[LE_IFX_REVERB_BAND_FREQ], 50.0f, 18000.0f);
  const float half = fx_exp2(v[LE_IFX_REVERB_BAND_WIDTH] * 0.5f);
  const float top = v[LE_IFX_REVERB_HIGH_CUT_ON] != 0.0f ? freq * half : 18000.0f;
  const float bottom = v[LE_IFX_REVERB_LOW_CUT_ON] != 0.0f ? freq / half : 50.0f;
  r->g_low = fx_tan_half((top < 18000.0f ? top : 18000.0f) * turn);
  r->g_high = fx_tan_half((bottom > 50.0f ? bottom : 50.0f) * turn);

  /* the early reflections */
  const float pre = fx_log_param(v[LE_IFX_REVERB_PREDELAY], 0.5f, 250.0f) * 0.001f;
  const float span = c3 * 0.33f * 0.06241f;
  for (int32_t i = 0; i < RV_TAPS; ++i) {
    const float frames = floorf((pre + span * (kTapPlace[i] - 0.4179f)) * fs + 0.5f);
    r->tap_frames[i] = frames;
    r->tap_gain[i] = kTapSign[i] * rv_exp(-RV_DECAY * before * (frames / fs - 0.83f * pre));
  }
  r->spin = 0.0f;
  if (v[LE_IFX_REVERB_SPIN_ON] != 0.0f) {
    r->spin = 0.01f * fx_log_param(v[LE_IFX_REVERB_SPIN_AMOUNT], 2.0f, 55.0f);
    if (pre > 0.005f) r->spin /= 1.0f + 500.0f * (pre - 0.005f);
  }
  const float spin_rate = fx_log_param(v[LE_IFX_REVERB_SPIN_RATE], 0.074f, 1.3f);
  for (int32_t i = 0; i < RV_TAPS; ++i) {
    r->tap_k[i] = 2.0f * le_sinf(3.1415927f * spin_rate * kTapRate[i] / (fs * 0.125f));
  }

  /* the diffuser */
  const int32_t n = r->lines;
  for (int32_t i = 0; i < n; ++i) {
    set_line(r, &r->diffuser, i, kDiffuserLine[i] * c3 * 0.54f * 0.032036003f * fs, before,
             !smooth, 0);
  }
  const float w = 2.0f * fx_tan_half(12000.0f * r->diffuser.gain[n - 1] * turn);
  const float d = 1.0f / ((w + 2.0f) * (w + 2.0f));
  r->b0 = w * w * d;
  r->b1 = 2.0f * r->b0;
  r->a1 = (2.0f * w * w - 8.0f) * d;
  r->a2 = (w * w - 4.0f * w + 4.0f) * d;

  /* the tail's lines and the filters in its loop */
  const float s = c3 * 0.93f;
  const float scale = v[LE_IFX_REVERB_SCALE];
  const float ln_low = le_logf(v[LE_IFX_REVERB_LOW_GAIN]);
  const float ln_high = le_logf(v[LE_IFX_REVERB_HIGH_GAIN]);
  const float high_freq = fx_log_param(v[LE_IFX_REVERB_HIGH_FREQ], 20.0f, 16000.0f);
  const float g_low = fx_tan_half(fx_log_param(v[LE_IFX_REVERB_LOW_FREQ], 20.0f, 15000.0f) * turn);
  const float g_high = fx_tan_half(high_freq * turn);
  for (int32_t i = 0; i < n; ++i) {
    set_line(r, &r->main, i, kMainLine[q][i] * s * 0.5f * 0.001f * fs, slope, !smooth, 0);
    const float a = kFirstAllpass[q][i] * s * scale * 0.75f * 0.001f * fs;
    const float b = kSecondAllpass[q][i] * s * scale * 0.395f * 0.001f * fs;
    set_line(r, &r->first, i, a, slope, !smooth, 1);
    set_line(r, &r->second, i, b, slope, !smooth, 1);
    /* the first all-pass counts even where it does not run */
    const float loop = (r->main_length[i] + (q == 1 ? 0.0f : smooth ? a : rv_snap(a)) +
                        (smooth ? b : rv_snap(b))) /
                       fs;
    const float low = rv_exp(6.0f * ln_low * loop);
    r->cl[i] = low;
    r->bl[i] = RV_SHELF_K * sqrtf(low);
    r->gl[i] = g_low / sqrtf(sqrtf(low));
    const float high = rv_exp(6.0f * ln_high * loop);
    r->ch[i] = high;
    r->bh[i] = RV_SHELF_K * sqrtf(high);
    r->gh[i] = g_high * sqrtf(sqrtf(high));
  }
  r->alpha = 1.0f - le_expf(-high_freq * turn);
  const int flat = frozen && v[LE_IFX_REVERB_FLAT] != 0.0f;
  r->shelf_low = !flat && v[LE_IFX_REVERB_LOW_ON] != 0.0f;
  r->shelf_high = !flat && v[LE_IFX_REVERB_HIGH_ON] != 0.0f;
  r->low_pass = v[LE_IFX_REVERB_HIGH_TYPE] != 0.0f;
  r->cut = frozen && v[LE_IFX_REVERB_CUT] != 0.0f;
  r->diffusion = v[LE_IFX_REVERB_DIFFUSION];
  r->chorus = v[LE_IFX_REVERB_CHORUS_ON] != 0.0f ? 0.01f * v[LE_IFX_REVERB_CHORUS_AMOUNT] : 0.0f;
  const float rate = fx_log_param(v[LE_IFX_REVERB_CHORUS_RATE], 0.01f, 8.0f);
  r->chorus_k[0] = 2.0f * le_sinf(3.1415927f * 1.015f * rate / fs);
  r->chorus_k[1] = 2.0f * le_sinf(3.1415927f * 0.9917f * rate / fs);

  /* the output */
  const float stereo = v[LE_IFX_REVERB_STEREO];
  const float apart = (120.0f - stereo) / 120.0f * 0.99f * 0.00063f * fs;
  r->tail_at = (int32_t)rv_snap(shape * 0.035f * fs);
  r->out_at = (int32_t)rv_snap(apart);
  const float mix = v[LE_IFX_REVERB_DRY_WET] * 1.5707964f;
  const float wet = le_sinf(mix);
  const float z = r->size / 500.0f;
  const float late = seconds / 60000.0f;
  r->dry = le_cosf(mix);
  r->early_gain = wet * 0.45f * v[LE_IFX_REVERB_REFLECT] * (z + 2.5f) * 0.192f / (late + 2.5f) /
                  1.9953f;
  r->tail_gain = wet * v[LE_IFX_REVERB_DIFFUSE] * (z + 1.2f) * 0.387f / (late + 2.25f) / 1.9953f;
  const float angle = (0.375f * stereo + 45.0f) * 0.017453292f;
  r->same = le_sinf(angle);
  r->cross = le_cosf(angle);
}

/* The modulation from its start. */
static void start_modulation(reverb* r) {
  for (int32_t i = 0; i < RV_TAPS; ++i) {
    const float phase = (float)(10 * (i + 1)) * 0.017453292f;
    r->tap_a[i] = le_cosf(phase);
    r->tap_b[i] = le_sinf(phase);
    r->tap_now[i] = r->tap_frames[i];
  }
  r->spin_tick = 7; /* it moves on the first frame */
  r->chorus_a[0] = 1.0f;
  r->chorus_b[0] = 0.0f;
  r->chorus_a[1] = 0.0f;
  r->chorus_b[1] = 1.0f;
}

static void set_density(reverb* r) {
  r->density = (int32_t)r->v.now[LE_IFX_REVERB_DENSITY];
  r->lines = 4 + 2 * r->density;
}

static void rv_init(void* p, int32_t sample_rate, const float* v) {
  reverb* r = (reverb*)p;
  const rv_sizes s = sizes_at(sample_rate);
  r->fs = (float)sample_rate;
  float* at = (float*)(r + 1);
  r->early = at;
  r->early_size = s.early;
  at += s.early;
  rv_bank* const banks[4] = {&r->diffuser, &r->main, &r->first, &r->second};
  const int32_t lengths[4] = {s.diffuser, s.main, s.first, s.second};
  for (int32_t i = 0; i < 4; ++i) {
    banks[i]->buf = at;
    banks[i]->size = lengths[i];
    at += RV_LINES * lengths[i];
  }
  r->tail_out = at;
  r->tail_size = s.tail;
  at += 2 * s.tail;
  r->early_out = at;
  r->out_size = s.out;
  fx_glide_init(&r->v, sample_rate, v, LE_IFX_REVERB_PARAMS);
  r->size = r->size_goal = fx_log_param(v[LE_IFX_REVERB_SIZE], 0.222f, 500.0f);
  set_density(r);
  rv_coefficients(r);
  start_modulation(r);
}

static void rv_set_values(void* p, const float* v) {
  reverb* r = (reverb*)p;
  const int32_t was = r->density;
  const int32_t type = r->low_pass;
  fx_glide_to(&r->v, v, rv_jumps);
  const float goal = fx_log_param(v[LE_IFX_REVERB_SIZE], 0.222f, 500.0f);
  if (goal != r->size_goal) {
    const int32_t smoothing = (int32_t)v[LE_IFX_REVERB_SMOOTHING];
    r->size_goal = goal;
    r->size_left = !r->awake || smoothing == 0
                       ? 0
                       : (int32_t)(r->fs * (smoothing == 1 ? 0.1f : 0.02f)) / FX_GLIDE_FRAMES;
    r->size_tick = 0;
    if (r->size_left == 0) {
      r->size = goal;
    } else {
      r->size_step = (goal - r->size) / (float)r->size_left;
    }
  }
  set_density(r);
  rv_coefficients(r);
  if (was != r->density) {
    memset(r->feedback, 0, sizeof(r->feedback));
    start_modulation(r);
  }
  if (type != r->low_pass) {
    memset(r->sh, 0, sizeof(r->sh));
    memset(r->lp, 0, sizeof(r->lp));
  }
}

/* Clears this many samples of the lines a call. */
#define RV_CLEAR 16384

static int rv_reset(void* p) {
  reverb* r = (reverb*)p;
  const size_t all = (rv_size((int32_t)r->fs) - sizeof(reverb)) / sizeof(float);
  const size_t rest = all - r->cleared;
  const size_t n = rest < RV_CLEAR ? rest : RV_CLEAR;
  memset((float*)(r + 1) + r->cleared, 0, n * sizeof(float));
  r->cleared += n;
  if (r->cleared < all) return 0;
  r->cleared = 0;
  memset(&r->low, 0, sizeof(r->low));
  memset(&r->high, 0, sizeof(r->high));
  memset(r->z1, 0, sizeof(r->z1));
  memset(r->z2, 0, sizeof(r->z2));
  memset(r->sl, 0, sizeof(r->sl));
  memset(r->sh, 0, sizeof(r->sh));
  memset(r->lp, 0, sizeof(r->lp));
  memset(r->feedback, 0, sizeof(r->feedback));
  start_modulation(r);
  r->awake = 0;
  return 1;
}

/* ---- audio ---- */

static inline int32_t back(int32_t head, int32_t by, int32_t size) {
  const int32_t i = head - by;
  return i < 0 ? i + size : i;
}

/* A trapezoidal filter's band and low outputs for `x`. */
static inline void svf(rv_svf* z, float g, float k, float x, float* band, float* low) {
  const float d = g / ((g + k) * g + 1.0f);
  const float v = x - z->s2;
  const float a = d * (v - (g + k) * z->s1);
  const float b = d * (z->s1 + g * v);
  *band = z->s1 + a;
  *low = z->s2 + b;
  z->s1 += 2.0f * a;
  z->s2 += 2.0f * b;
}

/* Puts `in`, mixed and scaled, into the lines and reads them. */
static inline void run_bank(rv_bank* b, const float (*mix)[RV_LINES], const float* in, float* out,
                            int32_t n) {
  b->head = b->head + 1 == b->size ? 0 : b->head + 1;
  float sum[RV_LINES] = {0};
  for (int32_t j = 0; j < n; ++j) {
    for (int32_t i = 0; i < n; ++i) sum[i] += mix[j][i] * in[j];
  }
  float* to = b->buf + RV_LINES * b->head;
  for (int32_t i = 0; i < n; ++i) to[i] = b->gain[i] * sum[i];
  for (int32_t i = 0; i < n; ++i) {
    out[i] = b->buf[RV_LINES * back(b->head, b->at[i], b->size) + i];
  }
}

static inline void run_allpass(rv_bank* b, float g, float* x, int32_t n) {
  b->head = b->head + 1 == b->size ? 0 : b->head + 1;
  float* to = b->buf + RV_LINES * b->head;
  for (int32_t i = 0; i < n; ++i) {
    const float was = b->buf[RV_LINES * back(b->head, b->at[i], b->size) + i] * b->gain[i];
    const float y = x[i] + g * was;
    to[i] = y;
    x[i] = was - g * y;
  }
}

/* A modulated line, read between two samples. */
static inline float read_chorus(const reverb* r, int32_t line, float swing) {
  const float length = r->main_length[line] * (1.0f + r->chorus * swing);
  const int32_t whole = (int32_t)length;
  const float part = length - (float)whole;
  const rv_bank* b = &r->main;
  const float now = b->buf[RV_LINES * back(b->head, whole, b->size) + line];
  const float then = b->buf[RV_LINES * back(b->head, whole + 1, b->size) + line];
  return now + part * (then - now);
}

static void run_early(reverb* r, float x, float* e) {
  r->early_head = r->early_head + 1 == r->early_size ? 0 : r->early_head + 1;
  r->early[r->early_head] = x;
  if (++r->spin_tick == 8) {
    r->spin_tick = 0;
    for (int32_t i = 0; i < RV_TAPS; ++i) {
      r->tap_a[i] -= r->tap_k[i] * r->tap_b[i];
      r->tap_b[i] += r->tap_k[i] * r->tap_a[i];
    }
    place_taps(r);
  }
  float t[RV_TAPS];
  const int32_t taps = r->density == 0 ? 4 : RV_TAPS;
  for (int32_t i = 0; i < taps; ++i) {
    const int32_t whole = (int32_t)r->tap_now[i];
    const float part = r->tap_now[i] - (float)whole;
    const float now = r->early[back(r->early_head, whole - 1, r->early_size)];
    const float then = r->early[back(r->early_head, whole, r->early_size)];
    t[i] = r->tap_gain[i] * ((1.0f - part) * now + part * then);
  }
  switch (r->density) {
    case 0:
      for (int32_t i = 0; i < 4; ++i) e[i] = 1.5f * t[i];
      break;
    case 1:
      e[0] = t[0] + t[6];
      e[1] = t[1] - t[7];
      e[2] = t[2] + t[8];
      e[3] = t[3] - t[9];
      e[4] = t[4];
      e[5] = t[5];
      break;
    case 2:
      memcpy(e, t, 8 * sizeof(float));
      e[3] += t[8];
      e[5] += t[9];
      break;
    default:
      memcpy(e, t, 10 * sizeof(float));
      break;
  }
}

static void run_tail(reverb* r, const float* in, float* f) {
  const int32_t n = r->lines;
  run_bank(&r->main, kTailMix[r->density], in, f, n);
  for (int32_t i = 0; i < 2; ++i) {
    r->chorus_a[i] -= r->chorus_k[i] * r->chorus_b[i];
    r->chorus_b[i] += r->chorus_k[i] * r->chorus_a[i];
  }
  /* also with the chorus off: these two keep their fractions of a frame */
  f[0] = read_chorus(r, 0, r->chorus_b[0]);
  if (r->density > 0) f[5] = read_chorus(r, 5, r->chorus_b[1]);
  float band, low;
  if (r->shelf_low) {
    for (int32_t i = 0; i < n; ++i) {
      svf(&r->sl[i], r->gl[i], RV_SHELF_K, f[i], &band, &low);
      f[i] = r->cl[i] * low + r->bl[i] * band + (f[i] - RV_SHELF_K * band - low);
    }
  }
  if (r->shelf_high && r->low_pass) {
    for (int32_t i = 0; i < n; ++i) f[i] = r->lp[i] += r->alpha * (f[i] - r->lp[i]);
  } else if (r->shelf_high) {
    for (int32_t i = 0; i < n; ++i) {
      svf(&r->sh[i], r->gh[i], RV_SHELF_K, f[i], &band, &low);
      f[i] = low + r->bh[i] * band + r->ch[i] * (f[i] - RV_SHELF_K * band - low);
    }
  }
  if (r->density >= 2) run_allpass(&r->first, r->diffusion, f, n);
  run_allpass(&r->second, r->diffusion, f, n);
}

static void run_frame(reverb* r, float* left, float* right) {
  const int32_t n = r->lines;
  float x = r->cut ? 0.0f : *left + *right;
  float band, low;
  svf(&r->low, r->g_low, 1.4144272f, x, &band, &low);
  x = low;
  svf(&r->high, r->g_high, 2.857143f, x, &band, &low);
  x = x - 2.857143f * band - low;

  float e[RV_LINES], d[RV_LINES], u[RV_LINES], f[RV_LINES];
  run_early(r, x, e);
  run_bank(&r->diffuser, kDiffuserMix[r->density], e, d, n);
  for (int32_t i = 0; i < n; ++i) {
    const float y = r->b0 * d[i] + r->z1[i];
    r->z1[i] = r->b1 * d[i] - r->a1 * y + r->z2[i];
    r->z2[i] = r->b0 * d[i] - r->a2 * y;
    d[i] = y;
  }
  for (int32_t i = 0; i < n; ++i) u[i] = e[i] + d[i] + r->feedback[i];
  run_tail(r, u, f);
  memcpy(r->feedback, f, sizeof(float) * (size_t)n);

  float near[2] = {0.0f, 0.0f};
  float far[2] = {0.0f, 0.0f};
  for (int32_t i = 0; i < n; ++i) {
    near[i & 1] += e[i] + 1.39f * d[i];
    far[i & 1] += f[i];
  }
  r->tail_head = r->tail_head + 1 == r->tail_size ? 0 : r->tail_head + 1;
  r->out_head = r->out_head + 1 == r->out_size ? 0 : r->out_head + 1;
  float wet[2];
  const int32_t tail_at = back(r->tail_head, r->tail_at, r->tail_size);
  const int32_t out_at = back(r->out_head, r->out_at, r->out_size);
  for (int32_t c = 0; c < 2; ++c) {
    r->tail_out[2 * r->tail_head + c] = far[c];
    r->early_out[2 * r->out_head + c] = near[c];
    wet[c] = r->early_gain * r->early_out[2 * out_at + c] +
             r->tail_gain * r->tail_out[2 * tail_at + c];
  }
  *left = r->same * wet[0] + r->cross * wet[1] + r->dry * *left;
  *right = r->same * wet[1] + r->cross * wet[0] + r->dry * *right;
}

/* Moves a gliding size on by a frame. */
static inline void run_size(reverb* r) {
  if (r->size_left == 0) return;
  if (r->size_tick == 0) {
    --r->size_left;
    r->size = r->size_goal - (float)r->size_left * r->size_step;
    rv_coefficients(r);
    if (r->spin == 0.0f) memcpy(r->tap_now, r->tap_frames, sizeof(r->tap_now));
  }
  r->size_tick = (r->size_tick + 1) % FX_GLIDE_FRAMES;
}

static inline int silent(float l, float r) { return fabsf(l) < 1e-6f && fabsf(r) < 1e-6f; }

static void rv_process(void* p, float* left, float* right, int32_t frames) {
  reverb* r = (reverb*)p;
  const int32_t rest_in = (int32_t)(0.9841425f * r->fs);
  const int32_t rest_out = (int32_t)(0.005f * r->fs);
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t end = at + fx_glide_run(&r->v, frames - at, &moved);
    if (moved) rv_coefficients(r);
    for (; at < end; ++at) {
      run_size(r);
      const int quiet = silent(left[at], right[at]);
      r->quiet_in = !quiet ? 0 : r->quiet_in < rest_in ? r->quiet_in + 1 : rest_in;
      if (!r->awake) {
        if (quiet) {
          left[at] = right[at] = 0.0f;
          continue;
        }
        r->awake = 1;
        r->quiet_out = 0;
      }
      run_frame(r, &left[at], &right[at]);
      r->quiet_out = silent(left[at], right[at]) ? r->quiet_out + 1 : 0;
      if (r->quiet_in >= rest_in && r->quiet_out > rest_out) r->awake = 0;
    }
  }
}

const le_inst_fx le_ifx_reverb = {
    .id = LE_INST_FX_REVERB,
    .params = LE_IFX_REVERB_PARAMS,
    .size = rv_size,
    .def = rv_default,
    .clamp = rv_clamp,
    .init = rv_init,
    .set_values = rv_set_values,
    .reset = rv_reset,
    .process = rv_process,
};
