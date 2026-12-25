/*
 * instrument_fx_delay.c — LE_INST_FX_DELAY (SEG-109): two delay lines with
 * feedback through a band filter, tempo-synced or not, that can cross into
 * each other (ping pong), hold what they play (freeze), and be modulated.
 *
 * How a new time is reached is the Smoothing choice. Repitch moves the read
 * point as a tape's speed would: it sums the speeds of the last frames and
 * reads where they add up to one tape length, in 32.32 integers so nothing
 * drifts. With Eco, or the time ranges of the older delays, it smooths the
 * read position instead. Fade crossfades between two read points, and Jump
 * just moves.
 */
#include "instrument_fx_dsp.h"

#define DELAY_SECONDS 5.32f

typedef struct dly_svf { float band, low; } dly_svf;

typedef struct dly_line {
  float* buf;
  int64_t* speed; /* Repitch's history, the newest at `speed_at` */
  float frames;   /* the delay asked for */
  float target;   /* and the read position that gives it */
  /* Repitch as a tape */
  float glide;
  int64_t sum;    /* of the newest `window` speeds */
  int32_t window;
  /* Repitch by position */
  float s1, s2;
  dly_svf lp, hp;
} dly_line;

typedef struct delay {
  fx_glide v;
  float fs, bpm;
  int32_t size;      /* of each line */
  int32_t speeds;    /* of each history */
  int32_t head;      /* the newest sample written */
  int32_t count;     /* samples written, up to `size` */
  int32_t fresh;     /* nothing has played: a new time needs no glide */
  int32_t speed_at, speed_count;
  dly_line ch[2];
  /* the choices */
  int32_t mode, tape, eco, ping_pong, filter_on, frozen;
  float glide_a;     /* Repitch's one-pole */
  /* Fade */
  float tap[2][2];   /* [tap][channel] */
  float fade, fade_goal, fade_step;
  int32_t fade_tap, fade_left, fade_frames;
  /* Freeze: 0 plays, 1 holds */
  float freeze, freeze_goal, freeze_step;
  int32_t freeze_left;
  /* the filter */
  float g_low, g_high, f_low, f_high;
  /* the oscillator */
  float phase, rate, amount_time, amount_filter;
  float feedback, dry, wet;
} delay;

static int32_t dly_line_frames(int32_t rate) { return (int32_t)((float)rate * DELAY_SECONDS) + 4; }

static size_t dly_size(int32_t rate) {
  const size_t frames = (size_t)dly_line_frames(rate);
  return sizeof(delay) + sizeof(int64_t) + 2 * frames * (sizeof(float) + sizeof(int64_t));
}

static float dly_default(int32_t p) {
  switch (p) {
    case LE_IFX_DELAY_ON:
    case LE_IFX_DELAY_LINK:
    case LE_IFX_DELAY_SYNC_L:
    case LE_IFX_DELAY_SYNC_R:
    case LE_IFX_DELAY_PING_PONG_TIME_L:
    case LE_IFX_DELAY_PING_PONG_TIME_R:
    case LE_IFX_DELAY_FILTER_ON:
      return 1.0f;
    case LE_IFX_DELAY_TIME_L:
    case LE_IFX_DELAY_TIME_R:
      return 0.375f;
    case LE_IFX_DELAY_SIMPLE_TIME_L:
    case LE_IFX_DELAY_SIMPLE_TIME_R:
      return 100.0f;
    case LE_IFX_DELAY_SIXTEENTH_L:
      return 2.0f;
    case LE_IFX_DELAY_SIXTEENTH_R:
      return 3.0f;
    case LE_IFX_DELAY_FEEDBACK:
    case LE_IFX_DELAY_MOD_FREQ:
    case LE_IFX_DELAY_DRY_WET:
      return 0.5f;
    case LE_IFX_DELAY_FILTER_FREQ:
      return 1000.0f;
    case LE_IFX_DELAY_FILTER_WIDTH:
      return 8.0f;
    default:
      return 0.0f;
  }
}

static float dly_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_DELAY_MODE:
    case LE_IFX_DELAY_COMPATIBILITY:
      return fx_choice(v, 2.0f);
    case LE_IFX_DELAY_TIME_L:
    case LE_IFX_DELAY_TIME_R:
      return fx_clamp(v, 0.001f, 5.0f);
    case LE_IFX_DELAY_SIMPLE_TIME_L:
    case LE_IFX_DELAY_SIMPLE_TIME_R:
      return fx_clamp(v, 1.0f, 300.0f);
    case LE_IFX_DELAY_PING_PONG_TIME_L:
    case LE_IFX_DELAY_PING_PONG_TIME_R:
      return fx_clamp(v, 1.0f, 999.0f);
    case LE_IFX_DELAY_SIXTEENTH_L:
    case LE_IFX_DELAY_SIXTEENTH_R:
      return fx_choice(v, 7.0f);
    case LE_IFX_DELAY_OFFSET_L:
    case LE_IFX_DELAY_OFFSET_R:
      return fx_clamp(v, -0.333f, 0.333f);
    case LE_IFX_DELAY_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.95f);
    case LE_IFX_DELAY_FILTER_FREQ:
      return fx_clamp(v, 50.0f, 18000.0f);
    case LE_IFX_DELAY_FILTER_WIDTH:
      return fx_clamp(v, 0.5f, 9.0f);
    case LE_IFX_DELAY_MOD_FREQ:
      return fx_clamp(v, 0.01f, 40.0f);
    case LE_IFX_DELAY_MOD_TIME:
    case LE_IFX_DELAY_MOD_FILTER:
    case LE_IFX_DELAY_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

/* All but the levels and the filter: a time has the Smoothing's own glide. */
static int dly_jumps(int32_t p) {
  return p != LE_IFX_DELAY_FEEDBACK && p != LE_IFX_DELAY_FILTER_FREQ &&
         p != LE_IFX_DELAY_FILTER_WIDTH && p != LE_IFX_DELAY_MOD_FREQ &&
         p != LE_IFX_DELAY_MOD_TIME && p != LE_IFX_DELAY_MOD_FILTER && p != LE_IFX_DELAY_DRY_WET;
}

/* ---- the times ---- */

/* A free time, through its place in a range bent by the fifth power. */
static float free_time(float v) {
  const float n = le_powf((v - 0.001f) / 4.999f, 0.2f);
  return 0.001f + 4.999f * le_powf(n, 5.0f);
}

static float base_time(const delay* d, int32_t c, int synced) {
  static const float kSixteenths[8] = {1.0f, 2.0f, 3.0f, 4.0f, 5.0f, 6.0f, 8.0f, 16.0f};
  const float* v = d->v.now;
  if (synced) {
    return kSixteenths[(int32_t)v[LE_IFX_DELAY_SIXTEENTH_L + c]] * 0.0625f / d->bpm * 240.0f;
  }
  switch ((int32_t)v[LE_IFX_DELAY_COMPATIBILITY]) {
    case 0:
      return free_time(v[LE_IFX_DELAY_TIME_L + c]);
    case 1:
      return v[LE_IFX_DELAY_SIMPLE_TIME_L + c] / 1000.0f;
    default:
      return v[LE_IFX_DELAY_PING_PONG_TIME_L + c] / 1000.0f;
  }
}

static void set_targets(delay* d) {
  const float* v = d->v.now;
  const int link = v[LE_IFX_DELAY_LINK] != 0.0f;
  const int sync_l = v[LE_IFX_DELAY_SYNC_L] != 0.0f;
  const int sync_r = link ? sync_l : v[LE_IFX_DELAY_SYNC_R] != 0.0f;
  const int older = v[LE_IFX_DELAY_COMPATIBILITY] != 0.0f;
  const float offset_l = sync_l ? v[LE_IFX_DELAY_OFFSET_L] : 0.0f;
  const float offset_r = !sync_r          ? 0.0f
                         : older && link ? v[LE_IFX_DELAY_OFFSET_L]
                                         : v[LE_IFX_DELAY_OFFSET_R];
  const float left = base_time(d, 0, sync_l);
  const float right = link ? left : base_time(d, 1, sync_r);
  const float last = (float)(d->size - 3);
  d->ch[0].frames = left * (1.0f + offset_l) * d->fs;
  d->ch[1].frames = right * (1.0f + offset_r) * d->fs;
  for (int32_t c = 0; c < 2; ++c) {
    d->ch[c].target = fx_clamp(d->ch[c].frames - 1.0f, 1.0f, last);
  }
}

/* The read points at their targets, as if they had always been there. */
static void settle(delay* d) {
  d->speed_at = 1;
  d->speed_count = 2;
  for (int32_t c = 0; c < 2; ++c) {
    dly_line* l = &d->ch[c];
    l->glide = l->s1 = l->s2 = l->target;
    l->speed[0] = l->speed[1] = (int64_t)(1.0f / l->target * 4294967296.0f);
    l->sum = l->speed[1];
    l->window = 1;
    d->tap[0][c] = d->tap[1][c] = l->target;
  }
  d->fade = 0.0f;
  d->fade_left = 0;
}

/* ---- the rest of the parameters ---- */

static void set_filter(delay* d, float by) {
  const float low = d->f_low * by;
  const float high = d->f_high * by;
  const float turn = 6.2831855f / d->fs;
  d->g_low = fx_tan_half((low < 18000.0f ? low : 18000.0f) * turn);
  d->g_high = fx_tan_half((high > 50.0f ? high : 50.0f) * turn);
}

static void dly_coefficients(delay* d) {
  const float* v = d->v.now;
  d->feedback = v[LE_IFX_DELAY_FEEDBACK];
  const float freq = fx_log_param(v[LE_IFX_DELAY_FILTER_FREQ], 50.0f, 18000.0f);
  const float half = fx_exp2(v[LE_IFX_DELAY_FILTER_WIDTH] * 0.5f);
  d->f_low = freq * half;
  d->f_high = freq / half;
  set_filter(d, 1.0f);
  d->rate = fx_log_param(v[LE_IFX_DELAY_MOD_FREQ], 0.01f, 40.0f) / d->fs;
  const float amount = v[LE_IFX_DELAY_MOD_TIME];
  d->amount_time = amount * amount * amount;
  d->amount_filter = 2.0f * v[LE_IFX_DELAY_MOD_FILTER];
  const float x = v[LE_IFX_DELAY_DRY_WET];
  if (v[LE_IFX_DELAY_DRY_WET_MODE] == 0.0f) {
    d->dry = fx_clamp(0.5f - 0.5f * fx_sin(3.1415927f * (x - 0.5f)), 0.0f, 1.0f);
    d->wet = 1.0f - d->dry;
  } else {
    const float e = fx_clamp(0.5f + 0.5f * fx_sin(1.5707964f * (2.0f * x - 1.0f)), 0.0f, 1.0f);
    d->dry = fx_clamp(fx_sin(1.5707964f * (1.0f - e)), 0.0f, 1.0f);
    d->wet = fx_clamp(fx_sin(1.5707964f * e), 0.0f, 1.0f);
  }
}

static void dly_choices(delay* d) {
  const float* v = d->v.now;
  const int32_t mode = (int32_t)v[LE_IFX_DELAY_MODE];
  const int32_t eco = v[LE_IFX_DELAY_ECO] != 0.0f;
  const int32_t tape = mode == 0 && !eco && v[LE_IFX_DELAY_COMPATIBILITY] == 0.0f;
  const int32_t filter_on = v[LE_IFX_DELAY_FILTER_ON] != 0.0f;
  if (filter_on && !d->filter_on) {
    for (int32_t c = 0; c < 2; ++c) {
      memset(&d->ch[c].lp, 0, sizeof(dly_svf));
      memset(&d->ch[c].hp, 0, sizeof(dly_svf));
    }
  }
  const int changed = mode != d->mode || tape != d->tape;
  d->mode = mode;
  d->tape = tape;
  d->eco = eco;
  d->ping_pong = v[LE_IFX_DELAY_PING_PONG] != 0.0f;
  d->filter_on = filter_on;
  set_targets(d);
  if (changed || d->fresh) settle(d);
}

static void dly_init(void* p, int32_t rate, const float* v) {
  delay* d = (delay*)p;
  d->fs = (float)rate;
  d->bpm = 120.0f;
  d->size = dly_line_frames(rate);
  d->speeds = d->size - 2;
  const uintptr_t align = sizeof(int64_t) - 1;
  const uintptr_t at = ((uintptr_t)(d + 1) + align) & ~align;
  int64_t* speeds = (int64_t*)at;
  float* bufs = (float*)(speeds + 2 * d->size);
  for (int32_t c = 0; c < 2; ++c) {
    d->ch[c].speed = speeds + c * d->size;
    d->ch[c].buf = bufs + c * d->size;
  }
  d->head = 4;
  d->count = 5;
  d->fresh = 1;
  /* 2 % of a step is left after 0.4 s */
  d->glide_a = (float)(1.0 - le_exp(-3.912023005428146 / ((double)rate * 0.4)));
  d->fade_frames = (int32_t)(d->fs * 0.025f);
  fx_glide_init(&d->v, rate, v, LE_IFX_DELAY_PARAMS);
  d->mode = -1;
  dly_choices(d);
  dly_coefficients(d);
  d->frozen = v[LE_IFX_DELAY_FREEZE] != 0.0f;
  d->freeze = d->freeze_goal = (float)d->frozen;
}

static void dly_set_values(void* p, const float* v) {
  delay* d = (delay*)p;
  fx_glide_to(&d->v, v, dly_jumps);
  dly_choices(d);
  dly_coefficients(d);
  const int32_t frozen = v[LE_IFX_DELAY_FREEZE] != 0.0f;
  if (frozen != d->frozen) {
    d->frozen = frozen;
    d->freeze_goal = (float)frozen;
    d->freeze_left = d->fade_frames - 1;
    d->freeze_step = (d->freeze_goal - d->freeze) / (float)d->freeze_left;
  }
}

static void dly_set_tempo(void* p, float bpm) {
  delay* d = (delay*)p;
  if (bpm == d->bpm) return;
  d->bpm = bpm;
  set_targets(d);
  if (d->fresh) settle(d);
}

/* A line reads as silence past the samples `count` names, but for the two
 * after them a cubic reaches, so the older ones can stay where they are. */
static int dly_reset(void* p) {
  delay* d = (delay*)p;
  d->count = 5;
  d->fresh = 1;
  for (int32_t c = 0; c < 2; ++c) {
    memset(&d->ch[c].lp, 0, sizeof(dly_svf));
    memset(&d->ch[c].hp, 0, sizeof(dly_svf));
    for (int32_t i = 0; i < 8; ++i) {
      const int32_t at = d->head - i;
      d->ch[c].buf[at < 0 ? at + d->size : at] = 0.0f;
    }
  }
  settle(d);
  return 1;
}

/* ---- audio ---- */

/* `back` samples before the newest. */
static inline float past(const delay* d, const float* buf, int32_t back) {
  int32_t i = d->head - back;
  if (i < 0) i += d->size;
  return buf[i];
}

static inline float read_line(const delay* d, const float* buf, double x, int cubic) {
  if (x >= (double)d->count) return 0.0f;
  const int32_t i = (int32_t)x;
  const float f = (float)(x - (double)i);
  const float y0 = past(d, buf, i);
  const float y1 = past(d, buf, i + 1);
  if (!cubic) return y0 + f * (y1 - y0);
  const float ym = past(d, buf, i - 1);
  const float y2 = past(d, buf, i + 2);
  const float c1 = 0.5f * (y1 - ym);
  const float c3 = 1.5f * (y0 - y1) + 0.5f * (y2 - ym);
  const float c2 = c1 + ym - y0 - c3;
  return ((c3 * f + c2) * f + c1) * f + y0;
}

static inline int64_t speed_back(const delay* d, const dly_line* l, int32_t back) {
  int32_t i = d->speed_at - back;
  if (i < 0) i += d->speeds;
  return l->speed[i];
}

/* The tape's read position; `speed_at` already names this frame's entry. */
static float tape_position(delay* d, dly_line* l, float m) {
  const float next = d->glide_a * l->target + (1.0f - d->glide_a) * l->glide;
  l->glide = next == l->glide ? l->target : next;
  const int64_t newest = (int64_t)(m / l->glide * 4294967296.0f);
  l->speed[d->speed_at] = newest;
  l->sum += newest - speed_back(d, l, l->window);
  const int64_t length = 4294967296LL + newest / 2;
  while (l->window >= 2 && l->sum > length) {
    l->sum -= speed_back(d, l, --l->window);
  }
  while (l->window < d->speed_count - 1) {
    const int64_t older = speed_back(d, l, l->window);
    if (l->sum + older > length) break;
    l->sum += older;
    ++l->window;
  }
  const float rest = (float)(length - l->sum) / (float)speed_back(d, l, l->window);
  const float q = ((float)l->window - 0.5f) + rest - 1.0f;
  return fx_clamp(q, 1.0f, (float)(d->count - 4)) + 1.0f;
}

static inline float run_band(const delay* d, dly_line* l, float x) {
  const float k = 1.4142135f;
  float v = x - l->lp.low;
  float gd = d->g_low / (1.0f + d->g_low * (d->g_low + k));
  float h = gd * (v - (d->g_low + k) * l->lp.band);
  float b = gd * (l->lp.band + d->g_low * v);
  const float u = l->lp.low + b;
  l->lp.band += 2.0f * h;
  l->lp.low += 2.0f * b;
  v = u - l->hp.low;
  gd = d->g_high / (1.0f + d->g_high * (d->g_high + k));
  h = gd * (v - (d->g_high + k) * l->hp.band);
  b = gd * (l->hp.band + d->g_high * v);
  const float out = u - k * (l->hp.band + h) - (l->hp.low + b);
  l->hp.band += 2.0f * h;
  l->hp.low += 2.0f * b;
  return out;
}

/* What both lines play this frame. */
static void read_lines(delay* d, float m, float* wl, float* wr) {
  float* const out[2] = {wl, wr};
  const float last = (float)(d->size - 3);
  if (d->mode == 0 && d->tape) {
    d->speed_at = d->speed_at + 1 == d->speeds ? 0 : d->speed_at + 1;
    if (d->speed_count < d->speeds) ++d->speed_count;
    for (int32_t c = 0; c < 2; ++c) {
      *out[c] = read_line(d, d->ch[c].buf, (double)tape_position(d, &d->ch[c], m), 1);
    }
  } else if (d->mode == 0) {
    for (int32_t c = 0; c < 2; ++c) {
      dly_line* l = &d->ch[c];
      /* fused: so slow a smoother settles where its rounding takes it */
      l->s1 = fmaf(1.0f - d->glide_a, l->s1, d->glide_a * (l->target * m));
      l->s2 = fmaf(1.0f - d->glide_a, l->s2, d->glide_a * l->s1);
      *out[c] = read_line(d, l->buf, (double)fx_clamp(l->s2, 1.0f, last), !d->eco);
    }
  } else if (d->mode == 1) {
    if (d->fade_left == 0) {
      d->fade_tap = 1 - d->fade_tap;
      for (int32_t c = 0; c < 2; ++c) {
        d->tap[d->fade_tap][c] = fx_clamp(d->ch[c].frames * m - 1.0f, 1.0f, last);
      }
      d->fade_goal = (float)d->fade_tap;
      d->fade_left = d->fade_frames - 1;
      d->fade_step = (d->fade_goal - d->fade) / (float)d->fade_left;
    }
    const float g = d->fade;
    --d->fade_left;
    d->fade = d->fade_goal - (float)d->fade_left * d->fade_step;
    for (int32_t c = 0; c < 2; ++c) {
      const float a = d->tap[0][c], b = d->tap[1][c];
      *out[c] = (a > b ? a : b) >= (float)d->count
                    ? 0.0f
                    : (1.0f - g) * read_line(d, d->ch[c].buf, (double)a, !d->eco) +
                          g * read_line(d, d->ch[c].buf, (double)b, !d->eco);
    }
  } else {
    for (int32_t c = 0; c < 2; ++c) {
      const float x = fx_clamp(d->ch[c].frames * m - 1.0f, 1.0f, last);
      *out[c] = read_line(d, d->ch[c].buf, (double)x, 0);
    }
  }
}

static void run_frames(delay* d, float* left, float* right, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    float m = 1.0f;
    if (d->amount_time != 0.0f || d->amount_filter != 0.0f) {
      const float triangle = 1.0f - fabsf(2.0f - fabsf(4.0f * d->phase - 3.0f));
      const float wave = d->mode != 2 ? triangle : d->phase < 0.5f ? 1.0f : -1.0f;
      m = fx_exp2(d->amount_time * wave);
      if (d->amount_filter != 0.0f) set_filter(d, fx_exp2(d->amount_filter * triangle));
    }
    d->phase += d->rate;
    if (d->phase >= 1.0f) d->phase -= 1.0f;

    float wl, wr;
    read_lines(d, m, &wl, &wr);

    const float freeze = d->freeze;
    if (d->freeze_left > 0) {
      --d->freeze_left;
      d->freeze = d->freeze_goal - (float)d->freeze_left * d->freeze_step;
    }
    float write_l, write_r;
    if (d->ping_pong) {
      const float u = (left[i] + right[i]) * 0.70710677f + d->feedback * wr;
      const float v = d->filter_on ? run_band(d, &d->ch[0], u) : u;
      write_l = freeze * wr + (1.0f - freeze) * v;
      write_r = wl;
    } else {
      const float ul = left[i] + d->feedback * wl;
      const float ur = right[i] + d->feedback * wr;
      const float vl = d->filter_on ? run_band(d, &d->ch[0], ul) : ul;
      const float vr = d->filter_on ? run_band(d, &d->ch[1], ur) : ur;
      write_l = freeze * wl + (1.0f - freeze) * vl;
      write_r = freeze * wr + (1.0f - freeze) * vr;
    }
    d->head = d->head + 1 == d->size ? 0 : d->head + 1;
    if (d->count < d->size) ++d->count;
    d->ch[0].buf[d->head] = write_l;
    d->ch[1].buf[d->head] = write_r;
    left[i] = d->dry * left[i] + d->wet * wl;
    right[i] = d->dry * right[i] + d->wet * wr;
  }
}

static void dly_process(void* p, float* left, float* right, int32_t frames) {
  delay* d = (delay*)p;
  d->fresh = 0;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) dly_coefficients(d);
    run_frames(d, left + at, right + at, n);
    at += n;
  }
}

const le_inst_fx le_ifx_delay = {
    .id = LE_INST_FX_DELAY,
    .params = LE_IFX_DELAY_PARAMS,
    .size = dly_size,
    .def = dly_default,
    .clamp = dly_clamp,
    .init = dly_init,
    .set_values = dly_set_values,
    .set_tempo = dly_set_tempo,
    .reset = dly_reset,
    .process = dly_process,
};
