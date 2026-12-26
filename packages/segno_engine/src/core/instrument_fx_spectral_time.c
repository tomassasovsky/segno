/*
 * instrument_fx_spectral_time.c — Spectral Time after an instrument
 * (SEG-109, LE_INST_FX_SPECTRAL_TIME in instrument_fx.h): the sound is taken
 * apart into frames of narrow bands, four over any moment. One half freezes
 * them, the other plays each band late by a time of its own; then they are
 * put together again.
 *
 * A frame's bands are worked out two for each frame of sound while the next
 * one comes in, so no block has more to do than another but for the
 * transforms.
 *
 * Once all it holds has gone quiet it waits, and starts over with the next
 * sound: a freezer that is on holds the start of that, not the quiet before.
 */
#include <pthread.h>

#include "instrument_fx_dsp.h"

/* the same twiddles on every machine */
#define LE_FFT_SINCOS(a, s, c) le_sincos(a, &(s), &(c))
#define LE_FFT_MAX_N 8192
#include "fft.h"

#define VOICES 8
#define KEPT 1024 /* the frames the delay keeps, a power of two */
#define STRIKE_BANDS 192
#define FLUXES 80
#define NOTES 22
#define TINY 1.0e-6f /* quiet */
#define CELL 32 /* frames; one that starts over does so at a multiple */

enum { V_OFF, V_IN, V_FULL, V_IN_OUT, V_OUT };

typedef struct spt_bin {
  float re, im;
} spt_bin;

/* A frozen frame's loudness, a step for each frame. */
typedef struct spt_fade {
  float value, goal, step;
  int32_t left, state;
  int32_t out; /* V_IN_OUT: how long it then takes to go */
} spt_fade;

/* A frozen band, and how far it turns in a frame. */
typedef struct spt_voice {
  spt_bin at[2], turn[2];
} spt_voice;

typedef struct spectral_time {
  fx_glide v;
  float rate, tempo;
  int32_t n, hop, bins; /* the transform's length */
  float pace;           /* frames of bands a second */
  /* the sound */
  int32_t at, dry_at; /* in the rings */
  int32_t into;       /* this hop */
  int32_t bin;        /* the next band to work out */
  int32_t started;
  int32_t asleep, cell; /* waits for a sound, and the frames into a cell */
  int32_t still;        /* frames both sounds have been quiet for */
  float input, dry, wet, delay_dry, delay_wet, feedback;
  float squash[2], squash_down, squash_up;
  /* the freezer */
  spt_fade fade[VOICES];
  int32_t voice; /* the one that follows the sound */
  int32_t frozen, asked;
  int32_t freezes; /* its switch as it was */
  int32_t follows; /* the voice has followed the frame before */
  uint32_t queue, empty; /* a bit a frame, and one a voice */
  double phase, beats;
  float phase_before;
  fx_song song;
  int32_t first;
  /* the strikes */
  int32_t bands, fluxes, since;
  int32_t edge[STRIKE_BANDS + 2];
  float level[STRIKE_BANDS], flux[FLUXES];
  /* the delay */
  int32_t write, written, delays, smooth;
  float set[8]; /* what its times were worked out from */
  float shift;
  spt_bin turn, turned;
  uint8_t struck[KEPT];
  /* the memory after it */
  float *in[2], *out[2]; /* rings of n */
  float (*late)[2];      /* the dry sound, a ring of 2n */
  float *window, *scratch, *re, *im;
  float *log, *spray;   /* of each band */
  int16_t (*by)[2];     /* the frames it is late by */
  spt_bin (*now)[2];    /* the frame being worked out */
  spt_bin (*last)[2];   /* what the delay gave the frame before */
  spt_voice (*voices)[VOICES];
  spt_bin (*ring)[KEPT][2];
} spectral_time;

static le_rfft_plan g_plans[5]; /* 512 to 8192 */
static pthread_once_t g_once = PTHREAD_ONCE_INIT;

static void make_plans(void) {
  for (int i = 0; i < 5; ++i) le_rfft_plan_init(&g_plans[i], 512 << i);
}

static const le_rfft_plan* plan(int32_t n) {
  int i = 0;
  while (512 << i < n) ++i;
  return &g_plans[i];
}

/* ---- the parameters ---- */

typedef struct spt_param {
  float lo, hi, def;
  int32_t whole;
  float curve; /* the power its place in the range is raised to; 0 is none */
} spt_param;

static const spt_param kParams[LE_IFX_SPT_PARAMS] = {
    [LE_IFX_SPT_ON] = {0.0f, 1.0f, 1.0f, 1, 0.0f},
    [LE_IFX_SPT_FREEZER] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_FREEZE] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_AVOID_ONSETS] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_RETRIGGER] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_RETRIGGER_SYNC] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_INTERVAL_SYNC] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_INTERVAL] = {0.02f, 10.0f, 0.5f, 0, 3.0f},
    [LE_IFX_SPT_INTERVAL_NOTE] = {0.0f, 21.0f, 6.0f, 1, 0.0f},
    [LE_IFX_SPT_FADE] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_FADE_IN] = {0.002f, 10.0f, 0.002f, 0, 3.0f},
    [LE_IFX_SPT_CROSSFADE] = {0.0f, 1.0f, 0.0f, 0, 0.0f},
    [LE_IFX_SPT_FADE_OUT] = {0.02f, 10.0f, 0.04f, 0, 3.0f},
    [LE_IFX_SPT_SENSITIVITY] = {0.0f, 1.0f, 0.5f, 0, 0.0f},
    [LE_IFX_SPT_DELAY] = {0.0f, 1.0f, 1.0f, 1, 0.0f},
    [LE_IFX_SPT_TIME_UNIT] = {0.0f, 4.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_TIME] = {0.01f, 3.0f, 0.25f, 0, 3.33f},
    [LE_IFX_SPT_TIME_NOTE] = {0.0f, 21.0f, 15.0f, 1, 0.0f},
    [LE_IFX_SPT_SIXTEENTHS] = {1.0f, 16.0f, 3.0f, 1, 0.0f},
    [LE_IFX_SPT_FEEDBACK] = {0.0f, 1.0f, 0.0f, 0, 0.0f},
    [LE_IFX_SPT_TILT] = {-2.0f, 2.0f, 0.0f, 0, 2.5f},
    [LE_IFX_SPT_SPRAY] = {0.0f, 0.4f, 0.0f, 0, 2.0f},
    [LE_IFX_SPT_MASK] = {-1.0f, 1.0f, 0.0f, 0, 0.0f},
    [LE_IFX_SPT_SPREAD] = {0.0f, 1.0f, 0.0f, 0, 0.0f},
    [LE_IFX_SPT_SHIFT] = {-400.0f, 400.0f, 0.0f, 0, 3.33f},
    [LE_IFX_SPT_DELAY_DRY_WET] = {0.0f, 1.0f, 0.5f, 0, 0.0f},
    [LE_IFX_SPT_INPUT] = {0.0f, 1.0f, 1.0f, 0, 0.0f},
    [LE_IFX_SPT_RESOLUTION] = {0.0f, 3.0f, 1.0f, 1, 0.0f},
    [LE_IFX_SPT_DRY_WET] = {0.0f, 1.0f, 0.5f, 0, 0.0f},
    [LE_IFX_SPT_DRY_AT_ONCE] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
    [LE_IFX_SPT_DELAY_FIRST] = {0.0f, 1.0f, 0.0f, 1, 0.0f},
};

static float spt_default(int32_t p) { return kParams[p].def; }

static float spt_clamp(int32_t p, float v) {
  const spt_param* is = &kParams[p];
  if (is->whole) return is->lo + fx_choice(v - is->lo, is->hi - is->lo);
  return fx_clamp(v, is->lo, is->hi);
}

/* The levels glide; the rest is taken at the next frame of bands. */
static int spt_jumps(int32_t p) {
  return p != LE_IFX_SPT_FEEDBACK && p != LE_IFX_SPT_DELAY_DRY_WET && p != LE_IFX_SPT_INPUT &&
         p != LE_IFX_SPT_DRY_WET;
}

static int spt_is(const spectral_time* d, int32_t p) { return d->v.now[p] != 0.0f; }

/* A parameter through its place in its range and back: a few parts in ten
 * million off, which decides the frame an interval ends in. */
static float spt_kept(const spectral_time* d, int32_t p) {
  const spt_param* is = &kParams[p];
  const float v = d->v.now[p], e = is->curve;
  if (is->lo < 0.0f) {
    const float half = le_powf(fabsf(v) / is->hi, 1.0f / e) * 0.5f;
    const float place = v >= 0.0f ? 0.5f + half : 0.5f - half;
    const float w = place >= 0.5f ? (place - 0.5f) * 2.0f : place * -2.0f + 1.0f;
    return copysignf(le_powf(w, e) * is->hi, place - 0.5f);
  }
  const float range = is->hi - is->lo;
  return is->lo + range * le_powf(le_powf((v - is->lo) / range, 1.0f / e), e);
}

/* Whole notes. */
static float spt_note(float v) {
  static const float kNotes[NOTES] = {
      1.0f / 64.0f, 1.0f / 48.0f, 1.0f / 32.0f, 1.0f / 24.0f, 1.0f / 16.0f, 1.0f / 12.0f,
      1.0f / 8.0f,  1.0f / 6.0f,  3.0f / 16.0f, 1.0f / 4.0f,  5.0f / 16.0f, 1.0f / 3.0f,
      3.0f / 8.0f,  1.0f / 2.0f,  3.0f / 4.0f,  1.0f,         3.0f / 2.0f,  2.0f,
      3.0f,         4.0f,         6.0f,         8.0f};
  return kNotes[(int32_t)v];
}

static int32_t spt_length(int32_t rate, float resolution) {
  return (rate > 48000 ? 1024 : 512) << (int32_t)resolution;
}

/* The frames after which nothing it holds is still to come. */
static int32_t spt_quiet(int32_t n) { return KEPT * (n / 4) + n; }

/* A little longer, so that whoever stops running it once it has been quiet
 * leaves it waiting for the next sound. */
static int32_t spt_holds(int32_t rate, const float* v) {
  const int32_t n = spt_length(rate, v[LE_IFX_SPT_RESOLUTION]);
  return spt_quiet(n) + n;
}

static int32_t spt_latency(int32_t rate, const float* v) {
  if (v[LE_IFX_SPT_DRY_AT_ONCE] != 0.0f) return 0;
  const int32_t n = spt_length(rate, v[LE_IFX_SPT_RESOLUTION]);
  return n + n / 4;
}

/* Half way both sound at -3 dB. */
static void spt_mix(float mix, float* dry, float* wet) {
  const float s = fx_clamp(0.5f + 0.5f * fx_sin((2.0f * mix - 1.0f) * 1.5707964f), 0.0f, 1.0f);
  *dry = fx_clamp(fx_sin((1.0f - s) * 1.5707964f), 0.0f, 1.0f);
  *wet = fx_clamp(fx_sin(s * 1.5707964f), 0.0f, 1.0f);
}

static void spt_levels(spectral_time* d) {
  const float* v = d->v.now;
  d->input = v[LE_IFX_SPT_INPUT];
  d->feedback = v[LE_IFX_SPT_FEEDBACK];
  spt_mix(v[LE_IFX_SPT_DRY_WET], &d->dry, &d->wet);
  spt_mix(v[LE_IFX_SPT_DELAY_DRY_WET], &d->delay_dry, &d->delay_wet);
}

/* ---- numbers with two parts ---- */

static inline spt_bin times(spt_bin a, spt_bin b) {
  return (spt_bin){a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re};
}

static inline float size_of(spt_bin a) { return sqrtf(a.re * a.re + a.im * a.im); }

/* ---- the freezer ---- */

static void fade_to(spt_fade* f, float goal, float frames, int32_t state) {
  const int32_t n = (int32_t)frames;
  f->goal = goal;
  f->state = state;
  f->left = 0;
  if (n < 2 || f->value == goal) {
    f->value = goal;
    return;
  }
  f->left = n - 1;
  f->step = (goal - f->value) / (float)(n - 1);
}

static void fade_run(spt_fade* f) {
  if (f->left > 0) {
    --f->left;
    f->value = f->goal - f->step * (float)f->left;
  }
  if (f->value >= 1.0f) {
    if (f->state == V_IN) f->state = V_FULL;
    else if (f->state == V_IN_OUT) fade_to(f, 0.0f, (float)f->out, V_OUT);
  }
  if (f->state == V_OUT && f->value <= 0.0f) f->state = V_OFF;
}

static void freezer_reset(spectral_time* d) {
  memset(d->fade, 0, sizeof(d->fade));
  d->voice = 1;
  d->fade[1].value = 1.0f;
  d->fade[1].state = V_FULL;
  d->empty = (1u << VOICES) - 1u;
  d->queue = 0;
  d->frozen = d->follows = 0;
  d->asked = spt_is(d, LE_IFX_SPT_FREEZE) && !spt_is(d, LE_IFX_SPT_RETRIGGER);
}

/* Seconds. */
static float spt_interval(const spectral_time* d) {
  if (!spt_is(d, LE_IFX_SPT_INTERVAL_SYNC)) return spt_kept(d, LE_IFX_SPT_INTERVAL);
  return spt_note(d->v.now[LE_IFX_SPT_INTERVAL_NOTE]) * 240.0f / d->tempo;
}

/* The frames one frozen sound takes to become the next. */
static float spt_fade_in(const spectral_time* d) {
  if (spt_is(d, LE_IFX_SPT_RETRIGGER) && spt_is(d, LE_IFX_SPT_RETRIGGER_SYNC) &&
      !spt_is(d, LE_IFX_SPT_FADE)) {
    return spt_interval(d) * d->v.now[LE_IFX_SPT_CROSSFADE] * d->pace;
  }
  return spt_kept(d, LE_IFX_SPT_FADE_IN) * d->pace;
}

/* The voice that follows the sound stays as it is and is heard; the next one
 * follows it from here on. */
static void freeze(spectral_time* d) {
  d->frozen = 1;
  spt_fade* was = &d->fade[d->voice];
  spt_fade* before = &d->fade[(d->voice + VOICES - 1) % VOICES];
  spt_fade* oldest = &d->fade[(d->voice + VOICES - 2) % VOICES];
  d->voice = (d->voice + 1) % VOICES;
  spt_fade* next = &d->fade[d->voice];
  const float in = spt_fade_in(d);
  const float value = was->value;
  was->value = 0.0f;
  if (!spt_is(d, LE_IFX_SPT_RETRIGGER)) {
    next->value = value;
    fade_to(next, 0.0f, in, V_OUT);
    fade_to(was, 1.0f, in, V_IN);
  } else if (spt_is(d, LE_IFX_SPT_FADE)) {
    fade_to(was, 1.0f, in, V_IN_OUT);
    was->out = (int32_t)(spt_kept(d, LE_IFX_SPT_FADE_OUT) * d->pace);
    *next = (spt_fade){0};
  } else {
    *oldest = (spt_fade){0};
    if (before->state != V_OUT) fade_to(before, 0.0f, in, V_OUT);
    fade_to(was, 1.0f, in, V_IN);
  }
}

static void unfreeze(spectral_time* d) {
  d->frozen = 0;
  const float in = spt_fade_in(d);
  if (spt_is(d, LE_IFX_SPT_RETRIGGER) && spt_is(d, LE_IFX_SPT_FADE)) {
    fade_to(&d->fade[d->voice], 1.0f, in, V_IN);
    return;
  }
  const float frames =
      spt_is(d, LE_IFX_SPT_RETRIGGER) ? in : spt_kept(d, LE_IFX_SPT_FADE_OUT) * d->pace;
  for (int32_t k = 0; k < VOICES; ++k) {
    if (k == d->voice) fade_to(&d->fade[k], 1.0f, frames, V_IN);
    else if (d->fade[k].state != V_OFF) fade_to(&d->fade[k], 0.0f, frames, V_OUT);
  }
}

/* Sounds that go in and out end by themselves; one that was held in another
 * way would stay for good, so it goes out now. */
static void end_held(spectral_time* d) {
  const float frames = spt_kept(d, LE_IFX_SPT_FADE_OUT) * d->pace;
  for (int32_t k = 0; k < VOICES; ++k) {
    spt_fade* f = &d->fade[k];
    if (k != d->voice && (f->state == V_FULL || f->state == V_IN)) fade_to(f, 0.0f, frames, V_OUT);
  }
}

/* Whether an interval ends with this frame. */
static int spt_turn(spectral_time* d) {
  const float now = (float)d->phase;
  const int ends = d->first || d->phase_before > now;
  d->first = 0;
  d->phase_before = now;
  if (spt_is(d, LE_IFX_SPT_INTERVAL_SYNC)) {
    d->beats += (double)d->tempo / ((double)d->pace * 60.0);
    if (d->beats >= 960.0) d->beats -= 960.0;
    const double turns =
        d->beats / ((double)spt_note(d->v.now[LE_IFX_SPT_INTERVAL_NOTE]) * 4.0);
    d->phase = turns - floor(turns);
  } else {
    d->phase += 1.0 / ((double)d->pace * (double)spt_interval(d));
    if (d->phase >= 1.0) d->phase -= floor(d->phase);
  }
  return ends;
}

/* Before a frame's bands are worked out. */
static void freezer_frame(spectral_time* d, int struck) {
  const int on = spt_is(d, LE_IFX_SPT_FREEZE), sync = spt_is(d, LE_IFX_SPT_RETRIGGER_SYNC);
  /* what followed the sound through the frame before has it now */
  if (d->follows) d->empty &= ~(1u << d->voice);
  d->follows = 1;
  if (spt_is(d, LE_IFX_SPT_RETRIGGER) && spt_is(d, LE_IFX_SPT_FADE)) end_held(d);
  const int turn = spt_turn(d);
  if (!on && d->frozen) unfreeze(d);
  if (on) {
    if (spt_is(d, LE_IFX_SPT_RETRIGGER) && (sync ? turn : struck)) d->asked = 1;
    if (!d->frozen) freeze(d);
  }
  d->queue = d->queue << 1 | (uint32_t)d->asked;
  d->asked = 0;
  const int32_t late = spt_is(d, LE_IFX_SPT_AVOID_ONSETS) ? (int32_t)(0.02f * d->pace) + 4
                       : sync                             ? 1
                                                          : 2;
  if (on && (d->queue >> late & 1u)) freeze(d);
  for (int k = 0; k < VOICES; ++k) fade_run(&d->fade[k]);
}

/* A band through the freezer, in place. */
static void freezer_run(spectral_time* d, int32_t b, spt_bin x[2]) {
  spt_voice* voices = d->voices[b];
  spt_voice* follows = &voices[d->voice];
  const int empty = (int)(d->empty >> d->voice & 1u);
  for (int k = 0; k < 2; ++k) {
    spt_bin turn = {1.0f, 0.0f};
    const spt_bin z = follows->at[k];
    if (!empty) {
      const float over = 1.0f / fmaxf(z.re * z.re + z.im * z.im, 1.1754944e-38f);
      const spt_bin u = {(x[k].re * z.re + x[k].im * z.im) * over,
                         (x[k].im * z.re - x[k].re * z.im) * over};
      const float size = size_of(u);
      if (size > 0.0f && size < 3.0e38f) turn = (spt_bin){u.re / size, u.im / size};
    }
    follows->turn[k] = turn;
    follows->at[k] = x[k];
    x[k] = (spt_bin){0.0f, 0.0f};
  }
  for (int32_t i = 0; i < VOICES; ++i) {
    if (d->fade[i].state == V_OFF) continue;
    if (i != d->voice && (d->empty >> i & 1u)) continue;
    const float value = d->fade[i].value;
    for (int k = 0; k < 2; ++k) {
      if (i != d->voice) voices[i].at[k] = times(voices[i].turn[k], voices[i].at[k]);
      x[k].re += voices[i].at[k].re * value;
      x[k].im += voices[i].at[k].im * value;
    }
  }
}

/* ---- the strikes ---- */

/* Bands a quarter tone apart, where the transform tells them apart. */
static void strikes_choose(spectral_time* d) {
  const float rate = d->rate, n = (float)d->n, step = 1.0293022f;
  const float top = fminf(fminf(0.5f * rate, 15400.0f) * n / rate, n * 0.5f + 1.0f);
  int32_t edges = 0;
  for (float q = 27.5f * n / rate; q <= top && edges < STRIKE_BANDS + 2; q *= step) {
    if (edges == 0 || d->edge[edges - 1] != (int32_t)q) d->edge[edges++] = (int32_t)q;
  }
  d->bands = edges - 2;
  d->fluxes = (int32_t)(rate * 0.1f / (float)d->hop);
  if (d->fluxes < 5) d->fluxes = 5;
  if (d->fluxes > FLUXES) d->fluxes = FLUXES;
}

static void strikes_reset(spectral_time* d) {
  memset(d->level, 0, sizeof(d->level));
  memset(d->flux, 0, sizeof(d->flux));
  d->since = 100;
}

/* Whether the frame of bands is a strike, for the freezer; `*sharp` for the
 * delay. */
static int strikes_run(spectral_time* d, int* sharp) {
  float now[STRIKE_BANDS], flux = 0.0f;
  int32_t sized = 0; /* the bands of `scratch` that have their size */
  float* size = d->scratch;
  for (int32_t j = 0; j < d->bands; ++j) {
    const int32_t lo = d->edge[j], mid = d->edge[j + 1], hi = d->edge[j + 2];
    if (sized < lo) sized = lo;
    for (; sized < hi; ++sized) {
      size[sized] = sized < d->bins
                        ? 0.5f * (size_of(d->now[sized][0]) + size_of(d->now[sized][1]))
                        : 0.0f;
    }
    const float up = 1.0f / (float)(mid - lo), down = 1.0f / (float)(hi - mid);
    float sum = 1.0f;
    for (int32_t b = lo + 1; b < mid; ++b) sum += (1.0f - (float)(mid - b) * up) * size[b];
    for (int32_t b = mid; b < hi; ++b) sum += (1.0f - (float)(b - mid) * down) * size[b];
    now[j] = 0.30103f * fx_log2(sum);
    float was = d->level[j];
    if (j > 0) was = fmaxf(was, d->level[j - 1]);
    if (j + 1 < d->bands) was = fmaxf(was, d->level[j + 1]);
    flux += fmaxf(now[j] - was, 0.0f);
  }
  memcpy(d->level, now, sizeof(float) * (size_t)d->bands);
  float sum = flux, peak = 0.0f;
  for (int32_t i = 0; i + 1 < d->fluxes; ++i) {
    d->flux[i] = d->flux[i + 1];
    sum += d->flux[i];
    peak = fmaxf(peak, d->flux[i]);
  }
  d->flux[d->fluxes - 1] = flux;
  const float mean = sum / (float)d->fluxes;
  const float bottom = fx_exp2(-3.0f * 1.442695f) - 1.0f;
  const float g =
      (fx_exp2(-3.0f * d->v.now[LE_IFX_SPT_SENSITIVITY] * 1.442695f) - 1.0f) / bottom;
  const float over = 0.001f * g + 60.0f * (1.0f - g);
  *sharp = flux > peak && flux >= mean + 20.0f;
  const int strikes = flux > peak && flux >= mean + over &&
                      d->since > (int32_t)(d->rate * 0.03f / (float)d->hop);
  if (strikes) d->since = 0;
  else if (d->since < 1000000) ++d->since;
  return strikes;
}

/* ---- the delay ---- */

/* Seconds. */
static float spt_time(const spectral_time* d) {
  const float* v = d->v.now;
  const float bar = 240.0f / d->tempo, n = v[LE_IFX_SPT_SIXTEENTHS];
  switch ((int32_t)v[LE_IFX_SPT_TIME_UNIT]) {
    case 0: return spt_kept(d, LE_IFX_SPT_TIME);
    case 1: return spt_note(v[LE_IFX_SPT_TIME_NOTE]) * bar;
    case 2: return n / 16.0f * bar;
    case 3: return n / 24.0f * bar;
    default: return 1.5f * n / 16.0f * bar;
  }
}

/* How much of the tilt and the spray a band takes; `l` is its place among
 * them, 0..1. */
static float spt_mask(float m, float l) {
  float k = 1.0f;
  if (m <= -0.5f) k = 1.0f - l / (2.0f * m + 2.0f);
  else if (m < 0.0f) k = (l - 1.0f) / (2.0f * m);
  else if (m > 0.5f) k = 1.0f + (l - 1.0f) / (2.0f - 2.0f * m);
  else if (m > 0.0f) k = l / (2.0f * m);
  return fx_clamp(k, 0.0f, 1.0f);
}

/* Each band's time, once one of the settings it comes from has moved. */
static void delay_times(spectral_time* d) {
  const float* v = d->v.now;
  const float set[8] = {spt_time(d),           v[LE_IFX_SPT_TILT],   v[LE_IFX_SPT_SPRAY],
                        v[LE_IFX_SPT_MASK],    v[LE_IFX_SPT_SPREAD], v[LE_IFX_SPT_SHIFT],
                        v[LE_IFX_SPT_FEEDBACK], v[LE_IFX_SPT_DELAY_DRY_WET]};
  if (d->smooth > 0) --d->smooth;
  if (memcmp(set, d->set, sizeof(set)) == 0) return;
  /* the bands jump to their new times; for a while each goes on turning
   * from where it was, so that the jump is not heard */
  d->smooth = (int32_t)(d->pace * 0.2f) + 1;
  const int moved = memcmp(set, d->set, 6 * sizeof(float)) != 0;
  memcpy(d->set, set, sizeof(set));
  if (!moved) return;
  const float time = set[0] * d->pace, spray = spt_kept(d, LE_IFX_SPT_SPRAY) * d->pace;
  const float tilt = spt_kept(d, LE_IFX_SPT_TILT) * d->pace, m = 0.9f * v[LE_IFX_SPT_MASK];
  const float over = 1.0f / (0.6931472f * le_log2f((float)(d->bins + 1)));
  for (int k = 0; k < 2; ++k) {
    const float s = k == 0 ? 0.0f : v[LE_IFX_SPT_SPREAD], t = tilt * (1.0f - 2.0f * s);
    const float up = fmaxf(t, 0.0f), down = fmaxf(-t, 0.0f);
    for (int32_t b = 0; b < d->bins; ++b) {
      const float l = d->log[b] * over, r = d->spray[b];
      const float q = s * (1.0f - r) + (1.0f - s) * r;
      const float by = time + spt_mask(m, l) * (spray * q + down + l * (up - down));
      d->by[b][k] = (int16_t)(0.5f + fx_clamp(by, 1.0f, (float)(KEPT - 2)));
    }
  }
  d->shift = spt_kept(d, LE_IFX_SPT_SHIFT) * (float)d->n / d->rate;
  d->turn.re = le_cosf(d->shift * 1.5707964f);
  d->turn.im = le_sinf(d->shift * 1.5707964f);
}

static void delay_reset(spectral_time* d) {
  d->written = 0;
  memset(d->set, 0, sizeof(d->set)); /* no time is 0: they are all worked out */
}

/* Before a frame's bands are worked out. */
static void delay_frame(spectral_time* d, int sharp) {
  if (!spt_is(d, LE_IFX_SPT_DELAY)) {
    if (d->delays) delay_reset(d);
    d->delays = 0;
    return;
  }
  d->delays = 1;
  delay_times(d);
  d->write = (d->write + 1) & (KEPT - 1);
  if (d->written < KEPT) ++d->written;
  d->struck[d->write] = (uint8_t)sharp;
  d->turned = times(d->turn, d->turned);
  const float size = size_of(d->turned); /* 1, but for the rounding */
  d->turned = (spt_bin){d->turned.re / size, d->turned.im / size};
}

/* What came out of band `b` its time ago, and the frame before that. Returns
 * whether that was a strike. */
static int delay_read(const spectral_time* d, int32_t b, int k, spt_bin* x, spt_bin* before) {
  *x = *before = (spt_bin){0.0f, 0.0f};
  if (b >= d->bins) return 0;
  const int32_t by = d->by[b][k];
  if (by + 1 < d->written) *before = d->ring[b][(d->write - by - 1) & (KEPT - 1)][k];
  if (by >= d->written) return 0;
  *x = d->ring[b][(d->write - by) & (KEPT - 1)][k];
  return d->struck[(d->write - by) & (KEPT - 1)];
}

/* A band through the delay, in place. */
static void delay_run(spectral_time* d, int32_t b, spt_bin x[2]) {
  for (int k = 0; k < 2; ++k) {
    spt_bin y = {0.0f, 0.0f}, before = {0.0f, 0.0f};
    int struck = 0, there = 1;
    if (d->shift == 0.0f) {
      struck = delay_read(d, b, k, &y, &before);
    } else {
      const float z = (float)b - d->shift;
      there = z >= 1.0f && z <= (float)(d->bins - 1);
      if (there) {
        const int32_t i = (int32_t)z;
        const float f = z - (float)i, g = 1.0f - f;
        spt_bin over, over_before;
        struck = delay_read(d, i, k, &y, &before);
        struck |= delay_read(d, i + 1, k, &over, &over_before);
        y = (spt_bin){g * y.re + f * over.re, g * y.im + f * over.im};
        before = (spt_bin){g * before.re + f * over_before.re, g * before.im + f * over_before.im};
      }
    }
    spt_bin* last = &d->last[b][k];
    if (d->written == 1) *last = (spt_bin){0.0f, 0.0f};
    if (there) {
      if (d->smooth > 0 && !struck) {
        const float e = size_of(before), o = size_of(*last);
        if (e >= TINY && o >= TINY) {
          before.im = -before.im;
          const spt_bin on = times(before, *last);
          const float over = 1.0f / (e * o);
          y = times(y, (spt_bin){on.re * over, on.im * over});
        }
      }
      *last = y;
    }
    if (d->shift != 0.0f) y = times(y, d->turned);
    spt_bin* to = &d->ring[b][d->write][k];
    to->re = x[k].re + d->feedback * y.re;
    to->im = x[k].im + d->feedback * y.im;
    x[k].re = x[k].re * d->delay_dry + y.re * d->delay_wet;
    x[k].im = x[k].im * d->delay_dry + y.im * d->delay_wet;
  }
}

/* ---- the frames ---- */

/* The frame that has been worked out, into the sound to come. */
static void spt_join(spectral_time* d) {
  const int32_t n = d->n, half = n / 2, step = LE_FFT_MAX_N / n;
  for (int k = 0; k < 2; ++k) {
    for (int32_t b = 0; b < half; ++b) {
      d->re[b] = d->now[b][k].re;
      d->im[b] = d->now[b][k].im;
    }
    d->re[half] = d->im[half] = d->im[0] = 0.0f;
    le_rfft_inv(plan(n), d->re, d->im, d->scratch);
    for (int32_t i = 0; i < n; ++i) {
      d->out[k][(d->at + i) & (n - 1)] += d->scratch[(i + half) & (n - 1)] * d->window[i * step];
    }
  }
}

/* The last n frames of sound, into bands turned about their middle. */
static void spt_split(spectral_time* d) {
  const int32_t n = d->n, half = n / 2, step = LE_FFT_MAX_N / n;
  for (int k = 0; k < 2; ++k) {
    for (int32_t i = 0; i < n; ++i) {
      d->scratch[(i + half) & (n - 1)] = d->in[k][(d->at + i) & (n - 1)] * d->window[i * step];
    }
    le_rfft_fwd(plan(n), d->scratch, d->re, d->im);
    for (int32_t b = 0; b < half; ++b) d->now[b][k] = (spt_bin){d->re[b], d->im[b]};
  }
}

static void spt_hop(spectral_time* d) {
  if (d->still >= spt_quiet(d->n)) {
    d->asleep = 1;
    return;
  }
  if (d->started) spt_join(d);
  spt_split(d);
  int sharp = 0, struck = 0;
  const int by_strikes =
      spt_is(d, LE_IFX_SPT_RETRIGGER) && !spt_is(d, LE_IFX_SPT_RETRIGGER_SYNC);
  if (spt_is(d, LE_IFX_SPT_DELAY) || by_strikes) struck = strikes_run(d, &sharp);
  const int freezes = spt_is(d, LE_IFX_SPT_FREEZER);
  if (freezes && !d->freezes) freezer_reset(d);
  d->freezes = freezes;
  if (freezes) freezer_frame(d, struck);
  delay_frame(d, sharp);
  d->bin = d->into = 0;
  d->started = 1;
}

/* The bands up to `to`. */
static void spt_bands(spectral_time* d, int32_t to) {
  const int freezes = d->freezes, delays = d->delays;
  const int delay_first = spt_is(d, LE_IFX_SPT_DELAY_FIRST);
  for (; d->bin < to; ++d->bin) {
    spt_bin* x = d->now[d->bin];
    if (delays && delay_first) delay_run(d, d->bin, x);
    if (freezes) freezer_run(d, d->bin, x);
    if (delays && !delay_first) delay_run(d, d->bin, x);
  }
}

/* At most the rest of a hop. */
static void spt_run(spectral_time* d, float* left, float* right, int32_t frames) {
  const int32_t ring = d->n - 1, dry_ring = 2 * d->n - 1;
  const int32_t late = spt_is(d, LE_IFX_SPT_DRY_AT_ONCE) ? 0 : d->n + d->hop;
  for (int32_t i = 0; i < frames; ++i) {
    float* x[2] = {&left[i], &right[i]};
    float peak = fmaxf(fabsf(left[i]), fabsf(right[i]));
    const int32_t at = (d->at + i) & ring, dry_at = (d->dry_at + i) & dry_ring;
    for (int k = 0; k < 2; ++k) {
      d->late[dry_at][k] = *x[k];
      d->in[k][at] = *x[k] * d->input;
      const float wet = d->out[k][at];
      d->out[k][at] = 0.0f;
      const float db = 6.0206f * fx_log2(fmaxf(fabsf(wet), 1.0e-6f));
      const float to = -0.999999f * fmaxf(db, 0.0f);
      d->squash[k] += (to < d->squash[k] ? d->squash_down : d->squash_up) * (to - d->squash[k]);
      *x[k] = d->dry * d->late[(dry_at - late) & dry_ring][k] + d->wet * wet * fx_db(d->squash[k]);
      peak = fmaxf(peak, fabsf(*x[k]));
    }
    d->still = peak < TINY ? d->still + 1 : 0;
  }
  d->at = (d->at + frames) & ring;
  d->dry_at = (d->dry_at + frames) & dry_ring;
  d->into += frames;
  if (d->started) spt_bands(d, 2 * d->into);
  if (d->into == d->hop) spt_hop(d);
}

/* ---- the effect ---- */

/* The longest transform at `rate`. */
static int32_t spt_longest(int32_t rate) { return spt_length(rate, 3.0f); }

/* Where the memory after the struct goes; NULL for how much there is. */
static size_t spt_place(spectral_time* d, int32_t rate) {
  const size_t n = (size_t)spt_longest(rate), bins = n / 2;
  size_t at = (sizeof(spectral_time) + 63u) & ~(size_t)63u;
#define SPT_TAKE(to, count)                                       \
  do {                                                            \
    if (d != NULL) (to) = (void*)((char*)d + at);                 \
    at = (at + sizeof(*(to)) * (count) + 63u) & ~(size_t)63u;     \
  } while (0)
  SPT_TAKE(d->in[0], n);
  SPT_TAKE(d->in[1], n);
  SPT_TAKE(d->out[0], n);
  SPT_TAKE(d->out[1], n);
  SPT_TAKE(d->late, 2 * n);
  SPT_TAKE(d->window, LE_FFT_MAX_N);
  SPT_TAKE(d->scratch, n);
  SPT_TAKE(d->re, bins + 1);
  SPT_TAKE(d->im, bins + 1);
  SPT_TAKE(d->log, bins);
  SPT_TAKE(d->spray, bins);
  SPT_TAKE(d->by, bins);
  SPT_TAKE(d->now, bins);
  SPT_TAKE(d->last, bins);
  SPT_TAKE(d->voices, bins);
  SPT_TAKE(d->ring, bins);
#undef SPT_TAKE
  return at;
}

static size_t spt_size(int32_t sample_rate) { return spt_place(NULL, sample_rate); }

/* The beats go on from where the song is, `i` frames on. */
static void spt_to_song(spectral_time* d, int32_t i) {
  d->beats = 960.0 * fx_song_turn(&d->song, i, 960.0);
}

/* Over with a sound, from the start of its cell. */
static void spt_wake(spectral_time* d) {
  for (int k = 0; k < 2; ++k) {
    memset(d->in[k], 0, sizeof(float) * (size_t)d->n);
    memset(d->out[k], 0, sizeof(float) * (size_t)d->n);
  }
  memset(d->late, 0, sizeof(d->late[0]) * 2 * (size_t)d->n);
  d->at = d->dry_at = d->into = d->cell;
  d->bin = d->started = d->still = d->asleep = 0;
  d->squash[0] = d->squash[1] = 0.0f;
  d->phase = 0.0;
  d->phase_before = 0.0f;
  d->first = 1;
  d->turned = (spt_bin){1.0f, 0.0f};
  d->freezes = spt_is(d, LE_IFX_SPT_FREEZER);
  freezer_reset(d);
  strikes_reset(d);
  delay_reset(d);
}

static int spt_reset(void* p) {
  spectral_time* d = (spectral_time*)p;
  d->asleep = 1;
  d->cell = 0;
  return 1;
}

/* The transform's length, which starts everything over. */
static void spt_choose(spectral_time* d) {
  const int32_t n = spt_length((int32_t)d->rate, d->v.now[LE_IFX_SPT_RESOLUTION]);
  if (n == d->n) return;
  d->n = n;
  d->hop = n / 4;
  d->bins = n / 2;
  d->pace = d->rate / (float)d->hop;
  strikes_choose(d);
  (void)spt_reset(d);
}

static void spt_init(void* p, int32_t sample_rate, const float* v) {
  spectral_time* d = (spectral_time*)p;
  pthread_once(&g_once, make_plans);
  (void)spt_place(d, sample_rate);
  d->rate = (float)sample_rate;
  d->tempo = 120.0f;
  d->squash_down = -le_expm1f(-1.0f / (d->rate * 0.001f));
  d->squash_up = -le_expm1f(-1.0f / (d->rate * 0.25f));
  /* four of them over any moment add up to 1, once going in and once out */
  for (int32_t i = 0; i < LE_FFT_MAX_N; ++i) {
    const double turn = 6.283185307179586 * (double)i / (double)LE_FFT_MAX_N;
    d->window[i] = (float)((0.5 - 0.5 * le_cos(turn)) * 0.816496580927726);
  }
  /* the same for every instance, each time */
  uint32_t a = 259574157u, b = 206162559u;
  const int32_t bins = spt_longest(sample_rate) / 2;
  for (int32_t i = 0; i < bins; ++i) {
    const uint32_t t = a ^ a << 10;
    a = b;
    b = t >> 13 ^ b >> 10 ^ b ^ t;
    d->spray[i] = (float)(b >> 9) * 0x1p-23f;
    d->log[i] = 0.6931472f * fx_log2((float)(i + 1));
  }
  fx_song_init(&d->song, sample_rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_SPT_PARAMS);
  spt_choose(d);
  spt_levels(d);
}

static void spt_set_values(void* p, const float* v) {
  spectral_time* d = (spectral_time*)p;
  /* its beats stand still without */
  d->song.moved |= d->v.now[LE_IFX_SPT_INTERVAL_SYNC] != v[LE_IFX_SPT_INTERVAL_SYNC];
  fx_glide_to(&d->v, v, spt_jumps);
  spt_choose(d);
}

static void spt_set_tempo(void* p, float bpm) {
  ((spectral_time*)p)->tempo = bpm > 0.0f ? bpm : 120.0f;
}

static void spt_set_beat(void* p, const le_inst_beat* beat) {
  fx_song_set(&((spectral_time*)p)->song, beat);
}

static void spt_process(void* p, float* left, float* right, int32_t frames) {
  spectral_time* d = (spectral_time*)p;
  if (d->song.moved) spt_to_song(d, 0);
  d->song.moved = 0;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = at + fx_glide_run(&d->v, frames - at, &moved);
    if (moved) spt_levels(d);
    while (at < n) {
      if (d->asleep) {
        const int32_t from = at;
        while (at < n && fmaxf(fabsf(left[at]), fabsf(right[at])) < TINY) {
          left[at] = right[at] = 0.0f;
          ++at;
        }
        d->cell = (d->cell + at - from) % CELL;
        if (at == n) break;
        spt_wake(d);
        spt_to_song(d, at);
      }
      const int32_t rest = d->hop - d->into, m = n - at < rest ? n - at : rest;
      spt_run(d, &left[at], &right[at], m);
      d->cell = (d->cell + m) % CELL;
      at += m;
    }
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_spectral_time = {
    .id = LE_INST_FX_SPECTRAL_TIME,
    .params = LE_IFX_SPT_PARAMS,
    .size = spt_size,
    .def = spt_default,
    .clamp = spt_clamp,
    .init = spt_init,
    .set_values = spt_set_values,
    .set_tempo = spt_set_tempo,
    .set_beat = spt_set_beat,
    .reset = spt_reset,
    .process = spt_process,
    .latency = spt_latency,
    .holds = spt_holds,
};
