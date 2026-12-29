/*
 * instrument_fx_spectral_resonator.c — Spectral Resonator after an instrument
 * (SEG-109, LE_INST_FX_SPECTRAL_RESONATOR in instrument_fx.h): up to 2048
 * sines a side, tuned as the harmonics of a note. The sound is taken apart
 * into bands twice in each 1024 frames, and each sine rings as loud as the
 * sound is where the sine is, then dies away.
 *
 * A sine is not added up frame by frame. It is written as a peak of eight
 * bands, and one transform puts all of them together. Four sines a side are
 * worked out for each frame of sound while the next bands come in, so no block
 * has more to do than another but for the transforms.
 *
 * Once all of it has gone quiet it waits for the next sound.
 */
#include <pthread.h>

#include "instrument_fx_dsp.h"

/* the same twiddles on every machine */
#define LE_FFT_SINCOS(a, s, c) le_sincos(a, &(s), &(c))
#define LE_FFT_MAX_N 1024
#include "fft.h"

#define N 1024
#define HOP 512
#define BANDS (N / 2 + 1)
#define MOST 2048 /* sines a side */
#define FOURS (MOST / 4)
#define LATE (N + HOP) /* frames it plays behind */
#define LATE_RING 2048
#define PEAK 8     /* bands wide */
#define QUIET 3584 /* frames, then it waits */
#define CELL 32    /* frames; it falls asleep and wakes at a multiple */
#define TINY 1.0e-6f
#define PI 3.1415927f
#define TAU 6.2831855f

enum { M_NONE, M_CHORUS, M_WANDER, M_GRAINS };

/* Four numbers at once, one for each sine of a group. */
typedef struct srs_random {
  uint32_t a[4], b[4];
} srs_random;

typedef struct srs_side {
  float in[N], out[N]; /* rings */
  float late[LATE_RING];
  float size[BANDS];         /* the sound's bands */
  float re[BANDS], im[BANDS]; /* the sines' */
  float turn[MOST];           /* of each sine in a hop, radians */
  float phase[MOST], level[MOST];
  /* M_CHORUS: the wave's place, 0..1. M_WANDER: where it is. M_GRAINS: the
   * hops until the next grain. */
  float at[MOST];
  /* M_WANDER: where it goes, and by how much a hop. M_GRAINS: the grain. */
  float goal[MOST], step[MOST];
  srs_random phases, moves;
} srs_side;

typedef struct spectral_resonator {
  fx_glide v;
  float rate, pace; /* hops a second */
  float input, dry, wet;
  fx_ceiling ceiling;
  int32_t in_at, late_at; /* in the rings */
  int32_t into;           /* this hop */
  int32_t group;          /* the next four to work out */
  int32_t still;          /* frames both sounds have been quiet for */
  int32_t asleep, cell;   /* waits for a sound, and the frames into a cell */
  /* worked out at a hop, once a value has moved */
  int32_t dirty;
  int32_t mode, copies; /* the ones it plays; -1 before the first */
  int32_t sines, sounding;
  float first; /* the turn of the lowest sine in a hop */
  float shift, bend, speed;
  float least, most; /* hops from one place, or grain, to the next */
  float fall[MOST];  /* what a hop leaves of each sine's level */
  srs_side side[2];
} spectral_resonator;

static le_rfft_plan g_plan;
static float g_window[N];
static float g_peak[4 * PEAK + 2]; /* four points a band, one past the last */
static pthread_once_t g_once = PTHREAD_ONCE_INIT;

/* A sine's peak `x` bands from its middle, for a burst of it as long as the
 * transform that swells and dies away as a cosine does. */
static double peak_shape(double x) {
  if (x == 0.0) return 1.0;
  if (x == 1.0) return 0.5;
  double sum = 0.0;
  for (int k = -1; k <= 1; ++k) {
    const double a = 3.141592653589793 * (x + (double)k) / 33.0;
    sum += (k == 0 ? 1.0 : 0.5) * le_sin(33.0 * a) / le_sin(a);
  }
  return sum / 33.0;
}

static void make_tables(void) {
  le_rfft_plan_init(&g_plan, N);
  for (int i = 0; i < N; ++i) {
    g_window[i] = (float)(0.5 - 0.5 * le_cos(6.283185307179586 * (double)i / (double)N));
  }
  for (int i = 0; i <= 4 * PEAK; ++i) {
    g_peak[i] = (float)peak_shape(fabs((double)(2 * PEAK - i)) / 4.0);
  }
}

/* ---- the parameters ---- */

typedef struct srs_param {
  float lo, hi, def;
  float curve; /* the power its place in the range is raised to; 0 for a choice */
} srs_param;

static const srs_param kParams[LE_IFX_SRS_PARAMS] = {
    [LE_IFX_SRS_ON] = {0.0f, 1.0f, 1.0f, 0.0f},
    [LE_IFX_SRS_NOTES] = {0.0f, 1.0f, 0.0f, 0.0f},
    [LE_IFX_SRS_POLY] = {0.0f, 1.0f, 0.0f, 0.0f},
    [LE_IFX_SRS_GATE] = {0.0f, 1.0f, 0.0f, 0.0f},
    [LE_IFX_SRS_VOICES] = {1.0f, 4.0f, 3.0f, 0.0f},
    [LE_IFX_SRS_BY_NOTE] = {0.0f, 1.0f, 0.0f, 0.0f},
    [LE_IFX_SRS_FREQUENCY] = {8.2f, 2000.0f, 110.0f, 1.0f},
    [LE_IFX_SRS_NOTE] = {0.0f, 96.0f, 45.0f, 0.0f},
    [LE_IFX_SRS_SHIFT] = {-48.0f, 48.0f, 0.0f, 1.0f},
    [LE_IFX_SRS_STRETCH] = {-1.0f, 1.0f, 0.0f, 1.0f},
    [LE_IFX_SRS_DECAY] = {0.001f, 20.0f, 0.222f, 3.0f},
    [LE_IFX_SRS_HIGH_DAMP] = {0.0f, 1.0f, 0.0f, 1.0f},
    [LE_IFX_SRS_LOW_DAMP] = {0.0f, 1.0f, 0.0f, 1.0f},
    [LE_IFX_SRS_MODE] = {0.0f, 3.0f, 0.0f, 0.0f},
    [LE_IFX_SRS_RATE] = {0.0f, 1.0f, 0.1f, 3.33f},
    [LE_IFX_SRS_PITCH] = {0.0f, 4.0f, 0.0f, 3.33f},
    [LE_IFX_SRS_HARMONICS] = {1.0f, 256.0f, 256.0f, 1.0f},
    [LE_IFX_SRS_UNISON] = {0.0f, 3.0f, 0.0f, 0.0f},
    [LE_IFX_SRS_UNISON_AMOUNT] = {0.0f, 1.0f, 0.1f, 4.0f},
    [LE_IFX_SRS_INPUT] = {-24.0f, 24.0f, 0.0f, 1.0f},
    [LE_IFX_SRS_DRY_WET] = {0.0f, 1.0f, 1.0f, 1.0f},
};

static float srs_default(int32_t p) { return kParams[p].def; }

static float srs_clamp(int32_t p, float v) {
  const srs_param* is = &kParams[p];
  if (is->curve == 0.0f) return is->lo + fx_choice(v - is->lo, is->hi - is->lo);
  return fx_clamp(v, is->lo, is->hi);
}

static int srs_jumps(int32_t p) { return kParams[p].curve == 0.0f; }

static int srs_is(const spectral_resonator* d, int32_t p) { return d->v.now[p] != 0.0f; }

/* A parameter through its place in its range and back: a few parts in ten
 * million off, which a sine that turns for minutes shows. */
static float srs_kept(const spectral_resonator* d, int32_t p) {
  const srs_param* is = &kParams[p];
  return fx_curve_param(d->v.now[p], is->lo, is->hi, is->curve);
}

static void srs_levels(spectral_resonator* d) {
  fx_even_mix(srs_kept(d, LE_IFX_SRS_DRY_WET), &d->dry, &d->wet);
  /* as loud wherever the sines are, and however many there are */
  d->input = fx_db(srs_kept(d, LE_IFX_SRS_INPUT)) *
             fx_exp2(-srs_kept(d, LE_IFX_SRS_SHIFT) / 24.0f) *
             sqrtf(srs_kept(d, LE_IFX_SRS_STRETCH) + 1.001f) *
             (1.0f / sqrtf(fx_exp2(d->v.now[LE_IFX_SRS_UNISON])));
}

/* ---- chance ---- */

static void random_start(srs_random* r, uint32_t seed, uint32_t between) {
  for (uint32_t l = 0; l < 4; ++l) {
    r->a[l] = 0xFFFFFFFFu;
    r->b[l] = seed + l * between;
  }
}

/* Four numbers of 0..1. */
static void random_four(srs_random* r, float* x) {
  for (int l = 0; l < 4; ++l) x[l] = fx_shifted_random(&r->a[l], &r->b[l]);
}

static void draw_phases(spectral_resonator* d) {
  for (int k = 0; k < 2; ++k) {
    srs_side* s = &d->side[k];
    for (int32_t i = 0; i < MOST; i += 4) {
      float r[4];
      random_four(&s->phases, r);
      for (int l = 0; l < 4; ++l) s->phase[i + l] = r[l] * PI - (1.0f - r[l]) * PI;
    }
  }
}

/* Plain sines start the same on both sides. With copies of them, or once they
 * move, no two do. */
static void seed_phases(spectral_resonator* d) {
  const int plain = d->mode == M_NONE && d->copies == 1;
  for (uint32_t k = 0; k < 2; ++k) {
    random_start(&d->side[k].phases, plain ? 5031937u : 1640531527u + k * 1013904223u,
                 plain ? 0u : 362437u);
  }
}

/* ---- what is worked out at a hop ---- */

/* e^x, to a few parts in ten million. */
static float decay_of(float x) {
  const float y = fmaxf(1.442695f * x, -127.0f);
  const float i = floorf(y + 0.5f), g = y - i;
  return fx_exp2(i) *
         (1.0f +
          g * (((0.009600587f * g + 0.055952948f) * g + 0.24024054f) * g + 0.6931186f));
}

/* What a hop leaves of a harmonic beside the decay itself; 0 is the lowest. */
static float damping(float n, float high, float low) {
  const float t = fminf(n / 255.0f, 1.0f), c = -10.0f * (1.0f - 2.0f * high);
  float h;
  if (high <= 0.5f) h = 1.0f - 2.0f * high * t;
  else if (fabsf(c) <= 0.001f) h = 1.0f - t;
  else h = (fx_exp2(1.442695f * c * (1.0f - t)) - 1.0f) / (fx_exp2(1.442695f * c) - 1.0f);
  return fx_clamp(h, 0.0f, 1.0f) * fx_clamp(1.0f + 0.02f * n - 0.2f * low, 0.0f, 1.0f);
}

/* The hops a line or the wait for a grain takes, at least and at most. */
static void mode_times(const spectral_resonator* d, float rate, float* least, float* most) {
  const float q = 1.0f - rate;
  const float middle = fmaxf(d->pace / (50.0f * rate + 0.05f * q), 1.0f);
  if (d->mode == M_WANDER) {
    *least = fmaxf(d->pace / (100.0f * rate + 0.1f * q), 1.0f);
    *most = middle;
  } else {
    *least = middle;
    *most = fmaxf(d->pace / (5.0f * rate + 0.005f * q), 1.0f);
  }
}

/* The modulation from its beginning. */
static void mode_start(spectral_resonator* d) {
  mode_times(d, 0.5f, &d->least, &d->most);
  for (uint32_t k = 0; k < 2; ++k) {
    srs_side* s = &d->side[k];
    random_start(&s->moves, 2654435769u + k * 1013904223u, 521288629u);
    const srs_random start = s->moves;
    float r[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    if (d->mode == M_GRAINS) random_four(&s->moves, r);
    s->moves = start;
    memset(s->goal, 0, sizeof(s->goal));
    memset(s->step, 0, sizeof(s->step));
    for (int32_t i = 0; i < MOST; ++i) {
      s->at[i] = d->mode == M_CHORUS   ? (k == 0 ? 0.25f : 0.0f)
                 : d->mode == M_GRAINS ? r[i & 3] * (d->most - d->least)
                                       : 0.0f;
    }
  }
}

/* Another rate: what is under way keeps its share of the time. */
static void mode_rate(spectral_resonator* d, float rate) {
  const float before = d->most;
  d->speed = rate;
  mode_times(d, rate, &d->least, &d->most);
  if (d->most == before || (d->mode != M_WANDER && d->mode != M_GRAINS)) return;
  const float by = d->mode == M_WANDER ? before / d->most : d->most / before;
  for (int k = 0; k < 2; ++k) {
    float* x = d->mode == M_WANDER ? d->side[k].step : d->side[k].at;
    for (int32_t i = 0; i < MOST; ++i) x[i] *= by;
  }
}

static void srs_choose(spectral_resonator* d) {
  const float* v = d->v.now;
  const int32_t mode = (int32_t)v[LE_IFX_SRS_MODE], copies = 1 << (int32_t)v[LE_IFX_SRS_UNISON];
  const int moves = mode != d->mode, more = copies != d->copies;
  d->mode = mode;
  d->copies = copies;
  if (moves) mode_start(d);
  if (moves || more) {
    seed_phases(d);
    if (!more || copies == 1) draw_phases(d);
  }
  const float rate = srs_kept(d, LE_IFX_SRS_RATE);
  if (moves || rate != d->speed) mode_rate(d, rate);

  const int32_t sines = copies * 256 << (int32_t)v[LE_IFX_SRS_VOICES];
  d->sines = sines < MOST ? sines : MOST;
  /* one that is gone is not to ring on when it comes back */
  for (int k = 0; k < 2; ++k) {
    memset(d->side[k].level + d->sines, 0, sizeof(float) * (size_t)(MOST - d->sines));
  }
  d->sounding = copies * (int32_t)fx_log_param(v[LE_IFX_SRS_HARMONICS], 1.0f, 256.0f);
  d->shift = fx_exp2(-srs_kept(d, LE_IFX_SRS_SHIFT) / 12.0f);
  const float b = srs_kept(d, LE_IFX_SRS_PITCH) / 12.0f;
  d->bend = (((0.013487903f * b + 0.0521745f) * b + 0.24128748f) * b + 0.6930501f) * b;

  if (!srs_is(d, LE_IFX_SRS_NOTES)) {
    const float hz = srs_is(d, LE_IFX_SRS_BY_NOTE)
                         ? 440.0f * fx_exp2((v[LE_IFX_SRS_NOTE] - 69.0f) / 12.0f)
                         : fx_log_param(v[LE_IFX_SRS_FREQUENCY], 8.2f, 2000.0f);
    d->first = (hz + hz) * PI / d->pace;
  }
  const float apart = 1.0f - fx_exp2(srs_kept(d, LE_IFX_SRS_UNISON_AMOUNT) / 12.0f);
  const float stretch = 1.0f + srs_kept(d, LE_IFX_SRS_STRETCH);
  const float high = srs_kept(d, LE_IFX_SRS_HIGH_DAMP), low = srs_kept(d, LE_IFX_SRS_LOW_DAMP);
  const float decay = decay_of(-6.9077554f / (srs_kept(d, LE_IFX_SRS_DECAY) * d->pace));
  for (int32_t i = 0; i < d->sines; i += copies) {
    const float n = (float)(i / copies);
    const float turn = (1.0f + n * stretch) * d->first, fall = damping(n, high, low) * decay;
    for (int32_t u = 0; u < copies; ++u) {
      d->fall[i + u] = fall;
      d->side[0].turn[i + u] = turn * (1.0f - (float)u * apart);
      d->side[1].turn[i + u] = turn * (1.0f + (float)u * apart);
    }
  }
}

/* ---- four sines ---- */

/* A triangle from -1 to 1 over 0..1. */
static inline float triangle(float x) { return 1.0f - fabsf(2.0f - fabsf(4.0f * x - 3.0f)); }

/* How loud each of the four is, and how far its pitch is moved, -1..1 or up
 * to 2 for a grain. */
static void move_four(const spectral_resonator* d, srs_side* s, int32_t i, float* loud,
                      float* pitch) {
  float *at = &s->at[i], *goal = &s->goal[i], *step = &s->step[i];
  if (d->mode == M_CHORUS) {
    for (int l = 0; l < 4; ++l) {
      const float later = at[l] + 0.25f;
      pitch[l] = triangle(at[l]);
      loud[l] = 1.4125376f * (0.5f + 0.5f * triangle(later >= 1.0f ? later - 1.0f : later));
      /* a higher sine moves faster */
      const float on = fminf(d->speed * s->turn[i + l] / (30.0f * TAU), 0.5f);
      at[l] += on > 0.0f ? on : 0.01f / d->pace;
      if (at[l] >= 1.0f) at[l] -= 1.0f;
    }
  } else if (d->mode == M_WANDER) {
    int there[4], any = 0;
    for (int l = 0; l < 4; ++l) {
      at[l] += step[l];
      there[l] = step[l] < 0.0f ? at[l] <= goal[l] : at[l] >= goal[l];
      any |= there[l];
    }
    if (any) {
      float r[4], to[4];
      random_four(&s->moves, r);
      random_four(&s->moves, to);
      for (int l = 0; l < 4; ++l) {
        if (!there[l]) continue;
        const float next = 2.0f * to[l] - 1.0f;
        step[l] = (next - at[l]) / floorf(r[l] * d->most + d->least * (1.0f - r[l]));
        at[l] = goal[l];
        goal[l] = next;
      }
    }
    for (int l = 0; l < 4; ++l) {
      pitch[l] = at[l];
      loud[l] = 1.4125376f * (0.5f + 0.5f * at[(l + 1) & 3]);
    }
  } else {
    int any = 0;
    for (int l = 0; l < 4; ++l) {
      at[l] -= 1.0f;
      any |= at[l] < 1.0f;
      goal[l] *= d->fall[i + l];
    }
    if (any) {
      float r[4];
      random_four(&s->moves, r);
      for (int l = 0; l < 4; ++l) {
        if (at[l] >= 1.0f) continue;
        at[l] = r[l] * d->most + d->least * (1.0f - r[l]);
        goal[l] = 2.0f;
      }
    }
    for (int l = 0; l < 4; ++l) loud[l] = pitch[l] = goal[l];
  }
}

/* A sine into the bands: `turn` a hop, at `phase`. */
static void write_sine(srs_side* s, float level, float phase, float turn) {
  const float quarter = PI * 0.5f;
  const float re = level * fx_sin(quarter - fabsf(phase));
  const float im = level * fx_sin(quarter - fabsf(PI - fabsf(phase + quarter)));
  const float band = turn * (float)N / ((float)HOP * TAU);
  const int32_t from = (int32_t)ceilf(band) - PEAK / 2;
  const float x = 2.0f * (float)PEAK - 4.0f * (band - (float)from);
  const int32_t i = (int32_t)x;
  const float f = x - (float)i;
  for (int32_t j = 0; j < PEAK; ++j) {
    const int32_t b = from + j;
    const float w = (1.0f - f) * g_peak[i + 4 * j] + f * g_peak[i + 4 * j + 1];
    if (b >= BANDS) break;
    if (b > 0) {
      s->re[b] += re * w;
      s->im[b] += im * w;
    } else if (b == 0) {
      s->re[0] += 2.0f * re * w;
    } else { /* below 0 it comes back the other way round */
      s->re[-b] += re * w;
      s->im[-b] -= im * w;
    }
  }
}

static void run_four(const spectral_resonator* d, srs_side* s, int32_t i, int hears) {
  float loud[4] = {1.0f, 1.0f, 1.0f, 1.0f}, pitch[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  if (d->mode != M_NONE) move_four(d, s, i, loud, pitch);
  const float lowest = 20.0f * TAU / d->pace, highest = 20000.0f * TAU / d->pace;
  const float *turn = &s->turn[i], *fall = &d->fall[i];
  float *level = &s->level[i], *phase = &s->phase[i];
  int sounds[4], any = 0;
  for (int l = 0; l < 4; ++l) {
    sounds[l] = i + l < d->sounding && turn[l] >= lowest && turn[l] <= highest;
    any |= sounds[l];
  }
  if (!any) {
    memset(level, 0, 4 * sizeof(float));
    return;
  }
  int heard = 0;
  for (int l = 0; l < 4; ++l) {
    if (!sounds[l]) {
      level[l] = 0.0f;
      continue;
    }
    const float z = turn[l] * ((float)N / ((float)HOP * TAU)) * d->shift;
    float now = 0.0f;
    if (hears && z <= (float)(BANDS - 2)) {
      const int32_t b = (int32_t)z;
      const float f = z - (float)b;
      now = f * s->size[b + 1] + s->size[b] * (1.0f - f);
    }
    level[l] = now >= level[l] ? now : level[l] * fall[l] + now * (1.0f - fall[l]);
    heard |= level[l] >= 0.001f;
  }
  if (!heard) return;
  for (int l = 0; l < 4; ++l) {
    const float on = turn[l] * (pitch[l] * d->bend + 1.0f);
    if (level[l] > 0.0f) write_sine(s, loud[l] * level[l], phase[l], on);
    const float z = (phase[l] + on) / TAU + 0.5f;
    phase[l] = (z - floorf(z) - 0.5f) * TAU;
  }
}

/* The groups up to `to`. */
static void srs_groups(spectral_resonator* d, int32_t to) {
  const int hears =
      !srs_is(d, LE_IFX_SRS_NOTES) || (!srs_is(d, LE_IFX_SRS_POLY) && !srs_is(d, LE_IFX_SRS_GATE));
  const int32_t groups = d->sines / 4;
  if (to > groups) to = groups;
  for (; d->group < to; ++d->group) {
    run_four(d, &d->side[0], 4 * d->group, hears);
    run_four(d, &d->side[1], 4 * d->group, hears);
  }
}

/* ---- the effect ---- */

/* The sines into the sound to come, and the last N frames into bands. */
static void srs_hop(spectral_resonator* d) {
  if (d->dirty) srs_choose(d);
  d->dirty = 0;
  float x[N], im[BANDS];
  for (int k = 0; k < 2; ++k) {
    srs_side* s = &d->side[k];
    s->im[0] = s->im[BANDS - 1] = 0.0f;
    le_rfft_inv(&g_plan, s->re, s->im, x);
    for (int32_t i = 0; i < N; ++i) s->out[(d->in_at + i) & (N - 1)] += x[(i + HOP) & (N - 1)];
    for (int32_t i = 0; i < N; ++i) {
      x[(i + HOP) & (N - 1)] = s->in[(d->in_at + i) & (N - 1)] * g_window[i];
    }
    le_rfft_fwd(&g_plan, x, s->size, im);
    for (int32_t b = 0; b < BANDS; ++b) s->size[b] = sqrtf(s->size[b] * s->size[b] + im[b] * im[b]);
    s->size[0] *= 0.5f;
    memset(s->re, 0, sizeof(s->re));
    memset(s->im, 0, sizeof(s->im));
  }
  d->group = d->into = 0;
}

/* At most the rest of a hop. */
static void srs_run(spectral_resonator* d, float* left, float* right, int32_t frames) {
  for (int32_t i = 0; i < frames; ++i) {
    float* x[2] = {&left[i], &right[i]};
    float peak = fmaxf(fabsf(left[i]), fabsf(right[i]));
    const int32_t at = (d->in_at + i) & (N - 1), late_at = (d->late_at + i) & (LATE_RING - 1);
    for (int k = 0; k < 2; ++k) {
      srs_side* s = &d->side[k];
      s->late[late_at] = *x[k];
      s->in[at] = *x[k] * d->input;
      const float wet = s->out[at] * d->wet;
      s->out[at] = 0.0f;
      *x[k] = fx_ceiling_run(&d->ceiling, k, wet) +
              s->late[(late_at - LATE) & (LATE_RING - 1)] * d->dry;
      peak = fmaxf(peak, fabsf(*x[k]));
    }
    d->still = peak < TINY ? d->still + 1 : 0;
  }
  d->in_at = (d->in_at + frames) & (N - 1);
  d->late_at = (d->late_at + frames) & (LATE_RING - 1);
  d->into += frames;
  srs_groups(d, d->into);
  if (d->into == HOP) srs_hop(d);
}

/* Over with a sound, `cell` frames into its cell; the modulation goes on from
 * where it was. */
static void srs_wake(spectral_resonator* d) {
  for (int k = 0; k < 2; ++k) {
    srs_side* s = &d->side[k];
    memset(s->in, 0, sizeof(s->in));
    memset(s->out, 0, sizeof(s->out));
    memset(s->late, 0, sizeof(s->late));
    memset(s->re, 0, sizeof(s->re));
    memset(s->im, 0, sizeof(s->im));
    memset(s->level, 0, sizeof(s->level));
  }
  if (d->dirty) srs_choose(d);
  d->dirty = 0;
  draw_phases(d);
  d->ceiling.db[0] = d->ceiling.db[1] = 0.0f;
  d->into += d->cell;
  d->group = FOURS;
  d->still = d->asleep = 0;
}

static int srs_reset(void* p) {
  spectral_resonator* d = (spectral_resonator*)p;
  d->asleep = d->dirty = 1;
  d->cell = d->into = 0;
  d->mode = d->copies = -1;
  return 1;
}

static size_t srs_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(spectral_resonator);
}

static int32_t srs_latency(int32_t rate, const float* v) {
  (void)rate;
  (void)v;
  return LATE;
}

static void srs_init(void* p, int32_t sample_rate, const float* v) {
  spectral_resonator* d = (spectral_resonator*)p;
  pthread_once(&g_once, make_tables);
  d->rate = (float)sample_rate;
  d->pace = d->rate / (float)HOP;
  d->first = 1.0f;
  fx_ceiling_init(&d->ceiling, d->rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_SRS_PARAMS);
  (void)srs_reset(d);
  srs_levels(d);
}

static void srs_set_values(void* p, const float* v) {
  spectral_resonator* d = (spectral_resonator*)p;
  fx_glide_to(&d->v, v, srs_jumps);
  srs_levels(d);
  d->dirty = 1;
}

static void srs_process(void* p, float* left, float* right, int32_t frames) {
  spectral_resonator* d = (spectral_resonator*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = at + fx_glide_run(&d->v, frames - at, &moved);
    if (moved) {
      srs_levels(d);
      d->dirty = 1;
    }
    while (at < n) {
      if (d->asleep) {
        const int32_t from = at;
        while (at < n && fmaxf(fabsf(left[at]), fabsf(right[at])) < TINY) {
          left[at] = right[at] = 0.0f;
          ++at;
        }
        d->cell = (d->cell + at - from) % CELL;
        if (at == n) break;
        srs_wake(d);
      }
      const int32_t rest = CELL - d->cell, m = n - at < rest ? n - at : rest;
      srs_run(d, &left[at], &right[at], m);
      d->cell = (d->cell + m) % CELL;
      at += m;
      if (d->cell == 0 && d->still >= QUIET) d->asleep = 1;
    }
  }
}

const le_inst_fx le_ifx_spectral_resonator = {
    .id = LE_INST_FX_SPECTRAL_RESONATOR,
    .params = LE_IFX_SRS_PARAMS,
    .size = srs_size,
    .def = srs_default,
    .clamp = srs_clamp,
    .init = srs_init,
    .set_values = srs_set_values,
    .reset = srs_reset,
    .process = srs_process,
    .latency = srs_latency,
};
