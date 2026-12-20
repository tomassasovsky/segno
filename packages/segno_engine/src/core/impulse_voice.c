/*
 * impulse_voice.c — the drum sampler (impulse_voice.h, SEG-109).
 *
 * Impulse in a fixed arithmetic, precision and operation order. Per voice:
 * a player that reads the pad's sample in segments (Mode A: the sample's
 * slices, Mode B: grains of 15 to 45 ms) and crossfades from one segment to
 * the next, then the saturator, the filter (a biquad or a four-pole
 * ladder), an exponential decay to -84 dB, and the volume and pan gains,
 * all fixed at the note's start. Where Impulse's behavior is not settled
 * yet the choice made is marked TODO.
 */
/* Multiply-adds are fused only where this file says fmaf (or `fma` for a
 * double): no other may be fused. GCC ignores this pragma, so
 * CMakeLists.txt and test/engine_build.sh also pass -ffp-contract=off. */
#pragma STDC FP_CONTRACT OFF
#include "impulse_voice.h"

#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include "ableton_env.h" /* le_env_tables, le_exp2_linear */
#include "le_math.h"

_Static_assert(LE_IMP_PAD_FIELDS == 25 && LE_IMP_PADS_BASE == 4 &&
                   LE_IMPULSE_PARAMS == LE_IMP_PADS_BASE + LE_IMP_PADS * LE_IMP_PAD_FIELDS &&
                   LE_IMPULSE_ZONE_SETTINGS == 3,
               "the drum sampler's parameters keep the presets' order");

/* The keys that play the pads. */
static const int32_t kPadKeys[LE_IMP_PADS] = {60, 62, 64, 65, 67, 69, 71, 72};

/* The voice table: a voice held, let go, or free (stolen or never used). */
enum { ENTRY_HELD = 0, ENTRY_RELEASED = 1, ENTRY_FREE = 2 };
/* Two free voices stay in reserve so the last two steals can fade. */
#define FREE_RESERVE 2
/* A pad keeps at most this many sounding voices before the next note. */
#define PAD_VOICES 2

/* The player's stage: idle, fading in alone, fading out (the end), the
 * crossfade from the last segment, or playing the segment to its end. */
enum { SEG_IDLE = 0, SEG_FADE_IN = 1, SEG_FADE_OUT = 2, SEG_CROSS = 3, SEG_PLAY = 5 };

#define FRAC_ONE 4294967296.0

/* ---- parameters ---- */

typedef struct imp_def {
  float def, lo, hi;
  int whole;
} imp_def;

static imp_def pad_def(int32_t f) {
  switch (f) {
    case LE_IMP_START: return (imp_def){0.0f, 0.0f, 100.0f, 0};
    case LE_IMP_SOFT: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_IMP_TUNE: return (imp_def){0.0f, -48.0f, 48.0f, 0};
    case LE_IMP_TUNE_VEL: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_TUNE_RANDOM: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_STRETCH_MODE: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_IMP_STRETCH: return (imp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_IMP_STRETCH_VEL: return (imp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_IMP_SAT_ON: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_IMP_DRIVE: return (imp_def){0.0f, 0.0f, 36.0f, 0};
    case LE_IMP_FILTER_ON: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_IMP_FILTER_TYPE: return (imp_def){0.0f, 0.0f, 6.0f, 1};
    case LE_IMP_FILTER_FREQ: return (imp_def){18500.0f, 30.0f, 18500.0f, 0};
    case LE_IMP_FILTER_RES: return (imp_def){0.3f, 0.3f, 10.0f, 0};
    case LE_IMP_FILTER_VEL: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_FILTER_RANDOM: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_DECAY_MODE: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_IMP_DECAY: return (imp_def){1000.0f, 5.0f, 10000.0f, 0};
    case LE_IMP_PAN: return (imp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_IMP_PAN_VEL: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_PAN_RANDOM: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_VOLUME: return (imp_def){0.0f, -36.0f, 36.0f, 0};
    case LE_IMP_VOLUME_VEL: return (imp_def){0.0f, 0.0f, 1.0f, 0};
    case LE_IMP_SOLO: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    case LE_IMP_MUTE: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    default: return (imp_def){0.0f, 0.0f, 0.0f, 0};
  }
}

static imp_def param_def(int32_t p) {
  switch (p) {
    case LE_IMP_GLOBAL_VOLUME: return (imp_def){0.0f, -36.0f, 36.0f, 0};
    case LE_IMP_GLOBAL_TIME: return (imp_def){0.0f, -1.0f, 1.0f, 0};
    case LE_IMP_GLOBAL_PITCH: return (imp_def){0.0f, -48.0f, 48.0f, 0};
    case LE_IMP_LINK_7_8: return (imp_def){0.0f, 0.0f, 1.0f, 1};
    default: return pad_def((p - LE_IMP_PADS_BASE) % LE_IMP_PAD_FIELDS);
  }
}

float le_impulse_default(int32_t param) {
  return param >= 0 && param < LE_IMPULSE_PARAMS ? param_def(param).def : 0.0f;
}

float le_impulse_clamp(int32_t param, float value) {
  if (param < 0 || param >= LE_IMPULSE_PARAMS) return 0.0f;
  const imp_def p = param_def(param);
  if (value != value) return p.def;
  float v = value < p.lo ? p.lo : value > p.hi ? p.hi : value;
  if (p.whole) v = floorf(v + 0.5f);
  return v;
}

static float pv(const le_impulse* d, int32_t pad, int32_t field) {
  return d->values[LE_IMP_PAD_INDEX(pad, field)];
}

/* 0..1, never 1. TODO: Live's own random values are not reproduced; cases
 * that use them are compared by their shape. */
static float rand01(le_impulse* d) {
  uint32_t x = d->rng;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  d->rng = x;
  return (float)(x >> 8) * 5.9604645e-08f;
}

/* ---- tables ---- */

/* sin(x) for x in 0..2pi, 32768 points over a turn and guard points. */
#define SINE_N (32768 + 3)
#define SINE_SCALE 0x1.45f306p+12f /* 32768 / 2pi */
/* 10^x for x in -7..3.5, 32768 points over the span and guard points. */
#define EXP10_N (32768 + 3)
/* tanh(x) for x in -3..3.1, a point every 0.1 */
#define TANH_N 62

static float g_sine[SINE_N];
static float g_exp10[EXP10_N];
static float g_tanh[TANH_N];
static pthread_once_t g_once = PTHREAD_ONCE_INIT;

/* The ladder's tuning: its pole's coefficient at every tenth of Nyquist
 * (11 values). */
static const uint32_t kLadderTune[11] = {
    0x3ac49ba6u, 0x3e8a3d71u, 0x3ef5dcc6u, 0x3f2645a2u, 0x3f4a64c3u, 0x3f66dc5du,
    0x3f7f7660u, 0x3f89cac1u, 0x3f8ecbfbu, 0x3f91a36eu, 0x3f947ae1u,
};
static float g_ladder[11];

static void tables_build(void) {
  le_env_tables();
  for (int32_t i = 0; i < SINE_N; ++i) {
    g_sine[i] = le_sinf((float)i * 3.0517578125e-05f * 6.2831855f);
  }
  for (int32_t i = 0; i < EXP10_N; ++i) {
    g_exp10[i] = le_exp10f(fmaf((float)i * 3.0517578125e-05f, 10.5f, -7.0f));
  }
  for (int32_t i = 0; i < TANH_N; ++i) g_tanh[i] = le_tanhf((float)(i - 30) / 10.0f);
  for (int32_t i = 0; i < 11; ++i) {
    union { uint32_t u; float f; } m = {kLadderTune[i]};
    g_ladder[i] = m.f;
  }
}
static void tables_ensure(void) { (void)pthread_once(&g_once, tables_build); }

/* The sine table read linearly at x (0..pi + pi/2). */
static float sine_at(float x) {
  const float u = SINE_SCALE * (x - 0.0f);
  const int32_t i = (int32_t)u;
  const float* t = g_sine + (i & 0x7fff);
  return fmaf(u - (float)i, t[1] - t[0], t[0]);
}

/* 10^x through the table, read linearly. */
static float exp10_at(float x) {
  const float u = (x - -7.0f) * (float)(32768.0 / 10.5);
  const int32_t i = (int32_t)u;
  const float* t = g_exp10 + i;
  return fmaf(u - (float)i, t[1] - t[0], t[0]);
}

/* ---- the samples' handover ---- */

static void free_set(le_imp_set* s) {
  if (s == NULL) return;
  for (int32_t i = 0; i < s->count; ++i) free(s->samples[i].mem);
  free(s);
}

/* The setter frees a set the audio thread let go. */
static void collect(le_impulse* d) {
  free_set(atomic_exchange_explicit(&d->retired, NULL, memory_order_acq_rel));
}

int32_t le_impulse_begin_samples(le_impulse* d) {
  if (d == NULL) return -1;
  tables_ensure();
  collect(d);
  free_set(d->building);
  d->building = (le_imp_set*)calloc(1, sizeof(le_imp_set));
  return d->building != NULL ? 0 : -2;
}

int32_t le_impulse_add_sample(le_impulse* d, const double* zone, const int16_t* int16,
                              const float* float32, int32_t frames, int32_t channels,
                              int32_t sample_rate, const int32_t* markers,
                              int32_t marker_count) {
  if (d == NULL || d->building == NULL || zone == NULL || (int16 == NULL) == (float32 == NULL) ||
      frames < 1 || frames > LE_SAMPLER_FRAMES_MAX || channels < 1 || channels > 2 ||
      sample_rate < 1 || sample_rate > 10000000 || marker_count < 0 ||
      marker_count > LE_SAMPLER_MARKERS_MAX || (marker_count > 0 && markers == NULL)) {
    return -1;
  }
  for (int32_t i = 0; i < LE_IMPULSE_ZONE_SETTINGS; ++i) {
    if (!isfinite(zone[i])) return -1;
  }
  const double padf = zone[LE_IMP_ZONE_PAD];
  if (padf < 0.0 || padf > (double)(LE_IMP_PADS - 1) || padf != floor(padf)) return -1;
  for (int32_t i = 0; i < marker_count; ++i) {
    if (markers[i] < 0 || (i > 0 && markers[i] < markers[i - 1])) return -1;
  }
  const int32_t pad = (int32_t)padf;
  le_imp_set* s = d->building;
  le_imp_sample* z = NULL;
  for (int32_t i = 0; i < s->count && z == NULL; ++i) {
    if (s->samples[i].pad == pad) z = &s->samples[i];
  }
  if (z == NULL) z = &s->samples[s->count];
  const size_t span = (size_t)frames + LE_IMP_PAD_FRAMES;
  const size_t elem = int16 != NULL ? sizeof(int16_t) : sizeof(float);
  const size_t data = span * (size_t)channels * elem;
  const size_t at = (data + 7u) & ~(size_t)7u;
  void* mem = calloc(1, at + (size_t)marker_count * sizeof(int32_t) + 1u);
  if (mem == NULL) return -2;
  if (z == &s->samples[s->count]) s->count++;
  else free(z->mem);
  memset(z, 0, sizeof(*z));
  z->pad = pad;
  z->start = zone[LE_IMP_ZONE_START];
  z->end = zone[LE_IMP_ZONE_END];
  z->frames = frames;
  z->channels = channels;
  z->rate = sample_rate;
  z->mem = mem;
  z->is16 = int16 != NULL;
  for (int32_t c = 0; c < 2; ++c) {
    const int32_t from = c < channels ? c : 0;
    if (z->is16) {
      int16_t* ch = (int16_t*)mem + span * (size_t)from;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = int16[(size_t)f * (size_t)channels + (size_t)c];
      }
      z->i16[c] = ch;
    } else {
      float* ch = (float*)mem + span * (size_t)from;
      if (c == from) {
        for (int32_t f = 0; f < frames; ++f) ch[f] = float32[(size_t)f * (size_t)channels + (size_t)c];
      }
      z->f32[c] = ch;
    }
  }
  int32_t* m = (int32_t*)((char*)mem + at);
  if (marker_count > 0) memcpy(m, markers, (size_t)marker_count * sizeof(int32_t));
  z->markers = m;
  z->marker_count = marker_count;
  return 0;
}

int32_t le_impulse_commit_samples(le_impulse* d) {
  if (d == NULL || d->building == NULL) return -1;
  collect(d);
  le_imp_set* s = d->building;
  d->building = NULL;
  /* a set committed before and not taken was never read: freed here */
  free_set(atomic_exchange_explicit(&d->pending, s, memory_order_acq_rel));
  return 0;
}

void le_impulse_free_samples(le_impulse* d) {
  if (d == NULL) return;
  collect(d);
  free_set(atomic_exchange_explicit(&d->pending, NULL, memory_order_acq_rel));
  free_set(d->building);
  free_set(d->live);
  free_set(d->old);
  d->building = d->live = d->old = NULL;
}

static int uses_set(const le_impulse* d, const le_imp_set* s) {
  if (s == NULL) return 0;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    const le_imp_voice* v = &d->voices[i];
    if (v->sounding && v->sample >= s->samples && v->sample < s->samples + LE_IMP_PADS) return 1;
  }
  return 0;
}

static void steal(le_impulse* d, le_imp_voice* v);

/* The audio thread's half: a set no voice reads any more goes back to the
 * setter; a committed set is taken once the one before it has gone, and
 * the voices of the set it replaces fade. */
static void take_samples(le_impulse* d) {
  if (d->old != NULL && !uses_set(d, d->old) &&
      atomic_load_explicit(&d->retired, memory_order_acquire) == NULL) {
    atomic_store_explicit(&d->retired, d->old, memory_order_release);
    d->old = NULL;
  }
  if (d->old != NULL) return;
  le_imp_set* p = atomic_exchange_explicit(&d->pending, NULL, memory_order_acq_rel);
  if (p == NULL) return;
  d->old = d->live;
  d->live = p;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    le_imp_voice* v = &d->voices[i];
    if (v->table != ENTRY_FREE) {
      v->table = ENTRY_FREE;
      v->stamp = d->clock;
    }
    steal(d, v);
  }
}

static const le_imp_sample* pad_sample(const le_impulse* d, int32_t pad) {
  const le_imp_set* s = d->live;
  for (int32_t i = 0; s != NULL && i < s->count; ++i) {
    if (s->samples[i].pad == pad) return &s->samples[i];
  }
  return NULL;
}

/* ---- the sample's markers ---- */

/* A marker list of fewer than two frames plays slices of 22.5 ms. */
static int32_t grid_len(const le_imp_sample* z) {
  return (int32_t)((22.5 * (double)z->rate) / 1000.0);
}

/* The slices less one: the last marker is the sample's end. */
static int32_t slice_top(const le_imp_sample* z) { return z->marker_count - 1; }

/* The slice frame `frame` falls in. */
static int32_t slice_at(const le_imp_sample* z, int64_t frame) {
  if (frame > (int64_t)z->frames) frame = z->frames;
  if (frame < 0) frame = 0;
  const int32_t n = z->marker_count;
  if (n < 2) {
    const int32_t g = grid_len(z);
    int64_t s = g != 0 ? frame / g : 0;
    if (s > 0x7ffffffe) s = 0x7fffffff;
    return (int32_t)s;
  }
  int32_t lo = 0, hi = n - 2;
  for (;;) {
    const int32_t mid = (lo + hi) / 2;
    if ((int64_t)z->markers[mid] > frame) {
      hi = mid - 1;
      if (hi < lo) return 0;
      continue;
    }
    if (mid >= n - 2 || frame < (int64_t)z->markers[mid + 1]) return mid;
    lo = mid + 1;
    if (hi < lo) return 0;
  }
}

/* Where slice `i` starts. */
static int32_t slice_pos(const le_imp_sample* z, int32_t i) {
  if (z->marker_count < 2) return grid_len(z) * i;
  const int32_t top = z->marker_count - 2;
  if (i > top) i = top;
  if (i < 0) i = 0;
  return z->markers[i];
}

/* Slice `i`'s length. */
static int32_t slice_len(const le_imp_sample* z, int32_t i) {
  if (z->marker_count < 2) return grid_len(z);
  return z->markers[i + 1] - z->markers[i];
}

/* ---- the player ---- */

static void reader_start(le_imp_reader* r, double at, double rate) {
  const int32_t whole = (int32_t)at;
  double frac = (at - (double)whole) * FRAC_ONE;
  if (frac > 4294967295.0) frac = 4294967295.0;
  r->pos = (int64_t)((uint64_t)(uint32_t)whole << 32 | (uint32_t)(int64_t)frac);
  r->inc = (int64_t)(rate * FRAC_ONE);
  r->on = 1;
}

static double reader_at(const le_imp_reader* r) {
  return (double)(int32_t)(r->pos >> 32) + (double)(uint32_t)r->pos * (1.0 / FRAC_ONE);
}

static float sample_at(const le_imp_sample* z, int32_t c, int32_t i) {
  if (i < 0 || i >= z->frames) return 0.0f;
  return z->is16 ? (float)z->i16[c][i] : z->f32[c][i];
}

/* One sample of each channel from reader r, then its step. */
static void reader_read(const le_imp_sample* z, le_imp_reader* r, float* l, float* rr) {
  const float f = (float)((double)(uint32_t)r->pos * (1.0 / FRAC_ONE));
  const int32_t i = (int32_t)(r->pos >> 32);
  const float g = r->gain * 1.0f;
  *l = g * fmaf(sample_at(z, 0, i), 1.0f - f, sample_at(z, 0, i + 1) * f);
  if (z->channels > 1) {
    *rr = g * fmaf(sample_at(z, 1, i), 1.0f - f, sample_at(z, 1, i + 1) * f);
  }
  r->pos += r->inc;
  r->gain += r->step;
}

/* A voice falls silent. Its table entry is freed only if its note was let
 * go: a voice that ends while its key is held keeps the entry until the
 * note-off, and then until a later note takes it. */
static void voice_end(le_impulse* d, le_imp_voice* v) {
  v->sounding = 0;
  v->a.on = v->b.on = 0;
  v->xstate = SEG_IDLE;
  if (v->table == ENTRY_RELEASED) {
    v->table = ENTRY_FREE;
    v->stamp = d->clock;
    v->key = -1;
  }
}

/* Samples until the segment playing reaches its end. */
static int32_t to_end(const le_imp_voice* v) {
  double n = v->rate != 0.0 ? fabs(v->seg_end - reader_at(&v->a)) / v->rate : 0.0;
  n = fabs(n);
  if (n <= 1.0) n = 1.0;
  return (int32_t)n;
}

/* Plays the segment `from`..`to` (exclusive), crossfading over `fade`
 * source frames from the segment before. */
static void segment(le_imp_voice* v, double from, double to, double fade) {
  v->seg_end = to;
  if (fade >= 1.0) v->b = v->a;
  reader_start(&v->a, from, v->rate);
  const double nf = v->rate != 0.0 ? (double)(int32_t)fade / v->rate : 0.0;
  int32_t n = (int32_t)nf;
  if (n < 0) n = -n;
  if (n == 0) {
    v->a.gain = v->level;
    v->a.step = 0.0f;
    v->b.on = 0;
    v->xstate = SEG_PLAY;
    v->timer = to_end(v);
    return;
  }
  v->a.gain = 0.0f;
  v->a.step = v->level / (float)n;
  if (!v->b.on) {
    v->xstate = SEG_FADE_IN;
  } else {
    v->b.gain = v->level;
    v->b.step = -v->b.gain / (float)n;
    v->xstate = SEG_CROSS;
  }
  v->timer = n;
}

/* The next slice or grain, from pos + accum / stretch. */
static void next_segment(le_impulse* d, le_imp_voice* v) {
  const le_imp_sample* z = v->sample;
  double from, len;
  if (v->mode == 0) {
    const int32_t s = slice_at(z, (int64_t)(int32_t)(v->pos + v->accum / v->stretch));
    from = (double)slice_pos(z, s);
    len = (double)slice_len(z, s);
  } else {
    const float r = rand01(d);
    const float ms = (r + -0.5f + r + -0.5f) * 15.0f + 30.0f;
    len = ((double)d->sample_rate * (double)ms) / 1000.0;
    from = v->pos + v->accum / v->stretch;
  }
  double clip = v->end - from;
  if (len + from <= v->end) clip = len;
  if (clip <= 10.0) {
    voice_end(d, v);
    return;
  }
  const double fade = v->pos == from ? v->fade : clip * 0.33;
  segment(v, from, clip + from, fade);
  v->accum = clip + v->accum;
}

/* Mode A's first segment: from the start to the slice after the one 40 ms
 * in, unstretched; the stretch then spreads over what is left. */
static void slices_start(le_imp_voice* v) {
  const le_imp_sample* z = v->sample;
  int32_t top = slice_top(z);
  if (top < 2) top = 1;
  top = top - 1;
  int32_t k = slice_at(z, (int64_t)(int32_t)v->ahead) + 1;
  if (k > top) k = top;
  const int32_t to = slice_pos(z, k);
  const double len = (double)(to - (int32_t)v->pos);
  segment(v, v->pos, v->pos + len, v->fade);
  const double rem = v->end - v->pos;
  const double stretched = rem * v->stretch;
  double s = 0.0002;
  if (len <= stretched) {
    s = (stretched - len) / (rem - len);
    if (s <= 0.0002) s = 0.0002;
  }
  v->stretch = s;
  v->pos = (double)to;
  v->accum = 0.0;
  v->fade = (double)slice_len(z, k) * 0.33;
}

/* The stage's end. */
static void player_event(le_impulse* d, le_imp_voice* v) {
  switch (v->xstate) {
    case SEG_FADE_IN:
    case SEG_CROSS:
      v->a.gain = v->level;
      v->a.step = 0.0f;
      v->b.on = 0;
      v->xstate = SEG_PLAY;
      v->timer = to_end(v);
      return;
    case SEG_PLAY:
      if (v->pos + v->accum / v->stretch < v->end) {
        next_segment(d, v);
      } else if (v->fade > 5.0) {
        const int32_t n = (int32_t)v->fade;
        v->a.gain = v->level;
        v->a.step = -v->a.gain / (float)n;
        v->b.on = 0;
        v->xstate = SEG_FADE_OUT;
        v->timer = n;
      } else {
        voice_end(d, v);
      }
      return;
    default:
      voice_end(d, v);
      return;
  }
}

/* ---- the filter ---- */

/* Biquad coefficients b0, b1, b2, 1/a0, a1, a2 for cutoff f and `q`, by
 * kind: 0 low-pass, 1 band-pass (q: the bandwidth), 2 high-pass, 3 a -24 dB
 * peak. */
static void biquad_coefs(float* c, int32_t kind, float f, float q, float inv_rate) {
  float w = f * 6.2831855f * inv_rate;
  const float top = kind == 1 ? 2.984513f : 3.1101768f;
  if (top < w) w = top;
  const float s = sine_at(w);
  const float co = sine_at(w + 1.5707964f);
  if (kind == 1) {
    const float sh = le_sinhf((q * 0.3465736f * w) / s);
    const float alpha = s * sh;
    const float inv = 1.0f / (alpha + 1.0f);
    c[0] = alpha * inv * 1.0f;
    c[1] = 1.0f * 0.0f;
    c[2] = -(alpha * inv) * 1.0f;
    c[3] = inv;
    c[4] = co * -2.0f * inv;
    c[5] = (1.0f - alpha) * inv;
    return;
  }
  const float alpha = s / (q + q);
  if (kind == 3) {
    const float a = exp10_at(-24.0f / 40.0f);
    const float inv = 1.0f / (alpha / a + 1.0f);
    c[0] = (a * alpha + 1.0f) * inv;
    c[1] = co * -2.0f * inv;
    c[2] = (1.0f - a * alpha) * inv;
    c[3] = inv;
    c[4] = c[1];
    c[5] = (1.0f - alpha / a) * inv;
    return;
  }
  const float inv = 1.0f / (alpha + 1.0f);
  c[3] = inv;
  c[4] = co * -2.0f * inv;
  c[5] = (1.0f - alpha) * inv;
  if (kind == 0) {
    c[1] = (1.0f - co) * inv;
    c[0] = c[2] = c[1] * 0.5f;
  } else {
    c[0] = c[2] = inv * ((co + 1.0f) * 0.5f);
    c[1] = inv * -(co + 1.0f);
  }
}

static float biquad(const float* c, le_imp_filter* s, float x) {
  const float y = fmaf(-c[5], s->y2, fmaf(-c[4], s->y1, fmaf(c[2], s->x2, fmaf(c[0], x, c[1] * s->x1))));
  s->x2 = s->x1;
  s->x1 = x;
  s->y2 = s->y1;
  s->y1 = y;
  return y;
}

/* The ladder's coefficients, in mg: 0 the pole's feedback, 1 the
 * resonance, 2 the input gain, 3 the low-pass gain, 4 the high-pass
 * chain's feedback, 5 its input scale, 6 its q, 7 the output gain. `kind`
 * is 3 low-pass, 4 high-pass, 5 band-pass; `q` is the ladder's resonance
 * (its reciprocal for the band-pass). */
static void ladder_coefs(float* mg, int32_t kind, float f, float q, float inv_half) {
  const float fn = inv_half * f;
  const float u = fn * 10.0f;
  int32_t i = (int32_t)u;
  if (i > 9) i = 9; /* TODO: Nyquist and above, never reached at 44.1 kHz and up */
  if (i < 0) i = 0;
  const float fr = fmaf((float)(int32_t)u, -0.1f, fn) * 10.0f;
  const float t = fmaf(g_ladder[i + 1] - g_ladder[i], fr, g_ladder[i]);
  mg[0] = 1.0f - t;
  mg[1] = (q * 0.25f) * fmaf(t * (t * (t * -0.4f)), t, 3.26f);
  mg[2] = t * (t * (t * (t * 0.350127f)));
  mg[3] = (q + 1.0f) * 4.0f * 0.5f;
  if (kind == 4) {
    double h = fn <= 0.2f ? fma((double)(fn * -5.0f) + 1.0, (double)0.08f, (double)1.92f)
                          : fma(1.0 - (double)fn, (double)-0.1f, 2.0);
    const float hf = (float)(h - (double)(fn + fn));
    mg[4] = 1.0f - hf;
    mg[5] = hf * hf * hf * hf * 0.0625f;
    mg[6] = q;
    mg[7] = 20.0f;
  } else if (kind == 5) {
    const float hb = 1.0f - fmaf(fn * 0.75f, 2.0f, -1.0f);
    mg[4] = 1.0f - hb;
    mg[5] = hb * (hb * (hb * hb)) * 0.0625f;
    mg[6] = q;
    mg[7] = 1.0f * 20.0f;
  }
}

/* tanh of the ladder's last output, through the table. */
static float ladder_tanh(float s4) {
  const float t = s4 * 1.25f;
  const float u = t * 10.0f;
  const int32_t i = (int32_t)u;
  int32_t at = i > 30 ? 60 : i + 30;
  if (i < -30) at = 0;
  const float fr = fmaf(-(float)i, 0.1f, t) * 10.0f;
  return fmaf(g_tanh[at + 1] - g_tanh[at], fr, g_tanh[at]);
}

static void ladder_step(const float* mg, le_imp_filter* s, float in) {
  const float th = ladder_tanh(s->ls[3]);
  float x = fmaf(-th, mg[1], in) * mg[2];
  for (int32_t k = 0; k < 4; ++k) {
    const float y = fmaf(s->ls[k], mg[0], fmaf(s->lx[k], 0.3f, x));
    s->lx[k] = x;
    s->ls[k] = y;
    x = y;
  }
}

/* The high-pass chain: four one-pole high-passes from `u`. */
static float hp_chain(const float* mg, le_imp_filter* s, float u) {
  for (int32_t k = 0; k < 4; ++k) {
    const float y = fmaf(-s->hy[k], mg[4], u - s->hx[k]);
    s->hx[k] = u;
    s->hy[k] = y;
    u = y;
  }
  return u;
}

static float filter(const le_imp_voice* v, le_imp_filter* s, float x) {
  switch (v->kind) {
    case 1: return biquad(v->bq, s, x);
    case 2: return biquad(v->bq, s, x) * (v->q + 0.7f);
    case 3: {
      ladder_step(v->mg, s, x);
      return s->ls[3] * v->mg[3];
    }
    case 4: {
      const float y = hp_chain(v->mg, s, v->mg[5] * fmaf(-s->ls[3], v->mg[6], x * 0.1f));
      ladder_step(v->mg, s, x);
      return y * v->mg[7];
    }
    case 5: {
      const float y = hp_chain(v->mg, s, s->ls[3] * 1.0f * v->mg[5]);
      ladder_step(v->mg, s, x);
      return y * v->mg[7];
    }
    default: return x;
  }
}

/* sin(pi/2 x) by its polynomial, held at +-1 from |x| = 1. */
static float saturate(float x) {
  if (x >= 0.0f) {
    if (x >= 1.0f) return 1.0f;
    const float y = x * 1.5707964f;
    const float y2 = y * y;
    return y * (y2 * (y2 * 0.00761f + -0.16605f) + 1.0f);
  }
  if (x <= -1.0f) return -1.0f;
  const float y = x * -1.5707964f;
  const float y2 = y * y;
  return y * -(y2 * (y2 * 0.00761f + -0.16605f) + 1.0f);
}

/* ---- voices ---- */

static float rate_ms(const le_impulse* d) { return (float)d->sample_rate / 1000.0f; }

/* The decay from where the level is: to -84 dB over the pad's decay. */
static void decay_start(le_impulse* d, le_imp_voice* v) {
  v->env = 1.0f;
  v->env_target = 0.0f;
  const float n = v->decay_ms * rate_ms(d);
  float c = 9.721166f / n;
  if (0.95f < c) c = 0.95f;
  v->env_c = c;
  v->env_left = (int32_t)n;
  v->decaying = 1;
}

/* A steal: the level falls to -84 dB over 10 ms, then the voice ends. A
 * voice whose decay has not started (Gate, held) is cut at full level. */
static void steal(le_impulse* d, le_imp_voice* v) {
  if (!v->sounding) return;
  v->stolen = 1;
  v->env_target = 0.0f;
  const float n10 = rate_ms(d) * 10.0f;
  const float n = n10 <= 10.0f ? 10.0f : n10;
  const float level = fabsf(v->env) <= 0.00012f ? 0.00012f : fabsf(v->env);
  float c = -le_logf(6e-05f / level) / n;
  if (0.95f < c) c = 0.95f;
  v->env_c = c;
  v->env_left = (int32_t)n10;
}

/* The output gains: pan and volume, then Global Volume, which is the one
 * setting a playing voice follows, then the Moog make-up. */
static void voice_gains(const le_impulse* d, le_imp_voice* v) {
  const float gv = le_exp10f(d->values[LE_IMP_GLOBAL_VOLUME] * 0.05f);
  v->gl = v->pl * gv;
  v->gr = v->pr * gv;
  if (v->comp != 1.0f) {
    v->gl = v->gl * v->comp;
    v->gr = v->gr * v->comp;
  }
}

static void voice_start(le_impulse* d, le_imp_voice* v, const le_imp_sample* z, int32_t pad,
                        uint32_t origin, int32_t note, float vel) {
  memset(&v->sample, 0, sizeof(*v) - offsetof(le_imp_voice, sample));
  v->sample = z;
  v->velocity = vel;
  v->origin = origin;
  v->sounding = 1;
  v->stolen = 0;
  v->serial = d->start_clock != NULL ? ++*d->start_clock : ++d->serial;
  (void)note;
  /* the player's settings */
  const float tune = le_exp2_linear(pv(d, pad, LE_IMP_TUNE) / 12.0f);
  const float tvel =
      le_exp2_linear((pv(d, pad, LE_IMP_TUNE_VEL) * ((vel + -64.0f) / 5.0f)) / 12.0f);
  const float trnd =
      le_exp2_linear((pv(d, pad, LE_IMP_TUNE_RANDOM) * rand01(d) * 12.0f) / 12.0f);
  const float glob = le_exp2_linear(d->values[LE_IMP_GLOBAL_PITCH] / 12.0f);
  float ratio = tune * tvel * trnd * glob;
  double start = z->start + ((double)z->rate / 1000.0) * (double)pv(d, pad, LE_IMP_START);
  if (!(start < z->end)) start = z->end;
  if (!(start > 0.0)) start = 0.0;
  float s = d->values[LE_IMP_GLOBAL_TIME] +
            (pv(d, pad, LE_IMP_STRETCH) +
             pv(d, pad, LE_IMP_STRETCH_VEL) * ((vel + -64.0f) * 0.015625f));
  if (s <= -1.0f) s = -1.0f;
  if (1.0f < s) s = 1.0f;
  const float stretch = le_exp2_linear(s * 3.0f);
  double fade = 0.0;
  if (pv(d, pad, LE_IMP_SOFT) != 0.0f) {
    fade = ((double)z->rate / 1000.0) * 20.0;
    if (z->end - start <= fade) fade = z->end - start;
  }
  /* the player starts */
  v->level = z->is16 ? 3.0517578125e-05f : 1.0f;
  if (ratio < 0.03125f) ratio = 0.03125f;
  v->rate = ((double)ratio * (double)z->rate) / (double)d->sample_rate;
  v->stretch = (double)stretch;
  v->pos = start;
  v->end = z->end;
  v->ahead = start + (double)z->rate * 0.04;
  v->accum = 0.0;
  v->fade = fade;
  v->mode = (int32_t)pv(d, pad, LE_IMP_STRETCH_MODE);
  v->timer = -1;
  if (v->mode == 0) slices_start(v);
  else next_segment(d, v);
  if (!v->sounding) return;
  /* the filter */
  v->sat = pv(d, pad, LE_IMP_SAT_ON) != 0.0f;
  v->gate = pv(d, pad, LE_IMP_DECAY_MODE) != 0.0f;
  v->q = pv(d, pad, LE_IMP_FILTER_RES);
  const int filter_on = pv(d, pad, LE_IMP_FILTER_ON) != 0.0f;
  const int32_t type = (int32_t)pv(d, pad, LE_IMP_FILTER_TYPE);
  float comp = 1.0f;
  if (filter_on) {
    const float freq = pv(d, pad, LE_IMP_FILTER_FREQ);
    const float m = ((fmaf(rand01(d), 2.0f, -1.0f) * 48.0f * pv(d, pad, LE_IMP_FILTER_RANDOM) +
                      (vel + -70.0f) * pv(d, pad, LE_IMP_FILTER_VEL)) /
                     12.0f);
    float f = fmaf(freq, le_exp2_linear(m), freq);
    if (18500.0f < f) f = 18500.0f;
    if (f < 30.0f) f = 30.0f;
    const float inv_rate = 1.0f / (float)d->sample_rate;
    const float inv_half = 1.0f / ((float)d->sample_rate * 0.5f);
    const float qm = v->q * 0.28f + 0.216f;
    switch (type) {
      case 0: v->kind = 1; biquad_coefs(v->bq, 0, f, v->q, inv_rate); break;
      case 1: v->kind = 3; ladder_coefs(v->mg, 3, f, qm, inv_half); break;
      case 2: v->kind = 2; biquad_coefs(v->bq, 1, f, 1.0f / v->q, inv_rate); break;
      case 3: v->kind = 5; ladder_coefs(v->mg, 5, f, 1.0f / qm, inv_half); break;
      case 4: v->kind = 1; biquad_coefs(v->bq, 2, f, v->q, inv_rate); break;
      case 5: v->kind = 4; ladder_coefs(v->mg, 4, f, qm, inv_half); break;
      default: v->kind = 1; biquad_coefs(v->bq, 3, f, v->q, inv_rate); break;
    }
    if (type == 1 || type == 3 || type == 5) comp = 0.5011872f;
  }
  /* the gains */
  const float vvel = pv(d, pad, LE_IMP_VOLUME_VEL);
  const float vel_db = 0.0f < vvel ? vvel * ((vel + -70.0f) * 0.4f) : 0.0f;
  float p = fmaf((vel + -63.0f) / 126.0f + (vel + -63.0f) / 126.0f, pv(d, pad, LE_IMP_PAN_VEL),
                 pv(d, pad, LE_IMP_PAN));
  if (0.0f < pv(d, pad, LE_IMP_PAN_RANDOM)) {
    p = fmaf(fmaf(rand01(d), 2.0f, -1.0f), pv(d, pad, LE_IMP_PAN_RANDOM), p);
  }
  p = p < -1.0f ? -1.0f : fminf(p, 1.0f);
  const float th = (float)fma((double)p, 0.78539816339744828, 0.78539816339744828);
  const float gl = le_cosf(th);
  const float gr = le_cosf((float)(1.5707963267948966 - (double)th));
  const float db = v->sat ? pv(d, pad, LE_IMP_VOLUME) : vel_db + pv(d, pad, LE_IMP_VOLUME);
  const float vol = le_exp10f(db * 0.05f);
  v->pl = gl * vol;
  v->pr = gr * vol;
  v->comp = filter_on ? comp : 1.0f;
  voice_gains(d, v);
  v->decay_ms = le_exp2_linear(d->values[LE_IMP_GLOBAL_TIME]) * pv(d, pad, LE_IMP_DECAY);
  v->drive = le_exp10f((vel_db + pv(d, pad, LE_IMP_DRIVE) + -3.0f) * 0.05f);
  v->env = 1.0f;
  v->env_left = -1;
  if (!v->gate) decay_start(d, v);
}

/* The table's next voice for `key`, stealing as it goes; -1 when the key
 * is held already, or no voice is free. */
static int32_t allocate(le_impulse* d, int32_t key) {
  int32_t held[LE_IMP_PADS] = {0}, rel[LE_IMP_PADS] = {0};
  int32_t old_held[LE_IMP_PADS], old_rel[LE_IMP_PADS];
  uint64_t held_at[LE_IMP_PADS] = {0}, rel_at[LE_IMP_PADS] = {0};
  for (int32_t p = 0; p < LE_IMP_PADS; ++p) old_held[p] = old_rel[p] = -1;
  int32_t free_n = 0, free_old = -1;
  uint64_t free_at = 0;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    const le_imp_voice* v = &d->voices[i];
    if (v->key == key && v->table == ENTRY_HELD) return -1;
    if (v->table == ENTRY_FREE) {
      if (free_old == -1 || v->stamp < free_at) {
        free_old = i;
        free_at = v->stamp;
      }
      free_n++;
    } else if (v->table == ENTRY_RELEASED) {
      if (old_rel[v->pad] == -1 || v->stamp < rel_at[v->pad]) {
        old_rel[v->pad] = i;
        rel_at[v->pad] = v->stamp;
      }
      rel[v->pad]++;
    } else {
      if (old_held[v->pad] == -1 || v->stamp < held_at[v->pad]) {
        old_held[v->pad] = i;
        held_at[v->pad] = v->stamp;
      }
      held[v->pad]++;
    }
  }
  /* a pad over its share gives up its oldest voice, let go ones first */
  for (int32_t p = 0; p < LE_IMP_PADS; ++p) {
    if (held[p] + rel[p] <= PAD_VOICES) continue;
    le_imp_voice* v = &d->voices[rel[p] >= 1 ? old_rel[p] : old_held[p]];
    v->table = ENTRY_FREE;
    v->stamp = d->clock;
    steal(d, v);
  }
  if (FREE_RESERVE < free_n) return free_old;
  /* else a voice is stolen ahead: from the pads with two or more, the one
   * whose oldest is the newest, a voice let go before a held one */
  int32_t by_rel = -1, by_held = -1;
  uint64_t at_rel = 0, at_held = 0;
  for (int32_t p = 0; p < LE_IMP_PADS; ++p) {
    if (rel[p] > 0 && held[p] + rel[p] >= 2 && (by_rel == -1 || at_rel < rel_at[p])) {
      by_rel = old_rel[p];
      at_rel = rel_at[p];
    }
    if (held[p] > 0 && held[p] + rel[p] >= 2 && (by_held == -1 || at_held < held_at[p])) {
      by_held = old_held[p];
      at_held = held_at[p];
    }
  }
  const int32_t victim = by_rel != -1 ? by_rel : by_held;
  if (victim != -1) {
    le_imp_voice* v = &d->voices[victim];
    v->table = ENTRY_FREE;
    v->stamp = d->clock;
    steal(d, v);
  }
  return free_old;
}

static void release(le_impulse* d, le_imp_voice* v) {
  v->table = ENTRY_RELEASED;
  if (v->sounding && v->gate && !v->decaying && !v->stolen) decay_start(d, v);
}

int32_t le_impulse_note_on(le_impulse* d, uint32_t origin, int32_t note, int32_t velocity,
                           int chord) {
  if (d == NULL || note < 0 || note > 127 || velocity < 1 || velocity > 127) return -1;
  take_samples(d);
  /* a key already held is not struck again, whichever origin holds it */
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    if (d->voices[i].table == ENTRY_HELD && d->voices[i].key == note) return 0;
  }
  if (!chord) {
    for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
      le_imp_voice* v = &d->voices[i];
      if (v->table == ENTRY_HELD && v->origin == origin) release(d, v);
    }
  }
  int32_t pad = -1;
  for (int32_t p = 0; p < LE_IMP_PADS; ++p) {
    if (kPadKeys[p] == note) pad = p;
  }
  if (pad < 0) return 0;
  int32_t solo = -1;
  for (int32_t p = 0; p < LE_IMP_PADS; ++p) {
    if (pv(d, p, LE_IMP_SOLO) != 0.0f) solo = p;
  }
  if (solo >= 0 && solo != pad) return 0;
  if (pv(d, pad, LE_IMP_MUTE) != 0.0f && pv(d, pad, LE_IMP_SOLO) == 0.0f) return 0;
  const le_imp_sample* z = pad_sample(d, pad);
  if (z == NULL) return 0;
  const int32_t i = allocate(d, note);
  if (i < 0) return 0;
  le_imp_voice* v = &d->voices[i];
  v->table = ENTRY_HELD;
  v->key = note;
  v->pad = pad;
  v->stamp = d->clock;
  if (d->values[LE_IMP_LINK_7_8] > 0.5f && (note == 71 || note == 72)) {
    const int32_t other = note == 71 ? 72 : 71;
    for (int32_t k = 0; k < LE_IMP_VOICES; ++k) {
      le_imp_voice* o = &d->voices[k];
      if (k == i || o->key != other || o->table == ENTRY_FREE) continue;
      o->table = ENTRY_FREE;
      o->stamp = d->clock;
      steal(d, o);
    }
  }
  /* a voice still fading is cut */
  v->sounding = 0;
  voice_start(d, v, z, pad, origin, note, (float)velocity);
  while (le_impulse_active(d) > d->voice_limit) {
    if (!le_impulse_fade_oldest(d, 0)) break;
  }
  return 0;
}

void le_impulse_note_off(le_impulse* d, uint32_t origin) {
  if (d == NULL) return;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    le_imp_voice* v = &d->voices[i];
    if (v->table == ENTRY_HELD && v->origin == origin) release(d, v);
  }
}

/* The drum sampler has no sustain: a note-off lets its voice go whatever
 * the pedal does, and the pedal holds nothing. */
int32_t le_impulse_sustain(le_impulse* d, uint32_t origin, int on) {
  (void)origin;
  (void)on;
  return d == NULL ? -1 : 0;
}

/* Impulse takes no pitch bend, modulation or pressure. */
void le_impulse_expression(le_impulse* d, int32_t kind, float value) {
  (void)d;
  (void)kind;
  (void)value;
}

void le_impulse_release_matching(le_impulse* d, uint32_t mask, uint32_t value) {
  if (d == NULL) return;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    le_imp_voice* v = &d->voices[i];
    if (v->table == ENTRY_HELD && (v->origin & mask) == value) release(d, v);
  }
}

int32_t le_impulse_held(const le_impulse* d, uint32_t origin) {
  if (d == NULL) return 0;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    if (d->voices[i].table == ENTRY_HELD && d->voices[i].origin == origin) return 1;
  }
  return 0;
}

void le_impulse_cut(le_impulse* d) {
  if (d == NULL) return;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    le_imp_voice* v = &d->voices[i];
    if (v->table != ENTRY_FREE) {
      v->table = ENTRY_FREE;
      v->stamp = d->clock;
    }
    steal(d, v);
  }
  d->sustain_n = 0;
}

void le_impulse_share_clock(le_impulse* d, uint64_t* clock) {
  if (d != NULL) d->start_clock = clock;
}

static int live_voice(const le_imp_voice* v) { return v->sounding && !v->stolen; }

uint64_t le_impulse_oldest(const le_impulse* d, int released) {
  uint64_t old = UINT64_MAX;
  if (d == NULL) return old;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    const le_imp_voice* v = &d->voices[i];
    if (!live_voice(v) || (released && v->table == ENTRY_HELD)) continue;
    if (v->serial < old) old = v->serial;
  }
  return old;
}

int32_t le_impulse_active(const le_impulse* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) n += live_voice(&d->voices[i]);
  return n;
}

int32_t le_impulse_fading(const le_impulse* d) {
  if (d == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    n += d->voices[i].sounding && d->voices[i].stolen;
  }
  return n;
}

int32_t le_impulse_fade_oldest(le_impulse* d, int released) {
  const uint64_t old = le_impulse_oldest(d, released);
  if (old == UINT64_MAX) return 0;
  const int32_t before = le_impulse_active(d);
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
    le_imp_voice* v = &d->voices[i];
    if (!live_voice(v) || v->serial != old) continue;
    v->table = ENTRY_FREE;
    v->stamp = d->clock;
    steal(d, v);
  }
  d->stolen++;
  return before - le_impulse_active(d);
}

void le_impulse_set_voice_limit(le_impulse* d, int32_t limit) {
  if (d == NULL || limit < 1) return;
  d->voice_limit = limit > LE_IMP_VOICES ? LE_IMP_VOICES : limit;
  while (le_impulse_active(d) > d->voice_limit) {
    if (!le_impulse_fade_oldest(d, 0)) break;
  }
}

void le_impulse_set_tempo(le_impulse* d, float bpm) {
  (void)d;
  (void)bpm;
}

int32_t le_impulse_init(le_impulse* d, int32_t sample_rate) {
  if (d == NULL || sample_rate <= 0) return -1;
  tables_ensure();
  memset(d, 0, offsetof(le_impulse, live));
  d->sample_rate = sample_rate;
  d->voice_limit = LE_IMP_VOICES;
  d->rng = 0x2545f491u;
  for (int32_t i = 0; i < LE_IMP_VOICES; ++i) d->voices[i].table = ENTRY_FREE;
  for (int32_t p = 0; p < LE_IMPULSE_PARAMS; ++p) d->values[p] = param_def(p).def;
  return 0;
}

void le_impulse_set_values(le_impulse* d, const float* values) {
  if (d == NULL || values == NULL) return;
  const float before = d->values[LE_IMP_GLOBAL_VOLUME];
  for (int32_t p = 0; p < LE_IMPULSE_PARAMS; ++p) d->values[p] = le_impulse_clamp(p, values[p]);
  /* every other setting is read when a note starts */
  if (d->values[LE_IMP_GLOBAL_VOLUME] != before) {
    for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
      if (d->voices[i].sounding) voice_gains(d, &d->voices[i]);
    }
  }
}

/* ---- rendering ---- */

static void render_voice(le_impulse* d, le_imp_voice* v, double* accl, double* accr,
                         int32_t n) {
  const le_imp_sample* z = v->sample;
  const int mono = z->channels == 1;
  for (int32_t s = 0; s < n; ++s) {
    if (v->env_left == 0) {
      voice_end(d, v);
      return;
    }
    while (v->sounding && v->timer == 0) player_event(d, v);
    if (!v->sounding) return;
    float l = 0.0f, r = 0.0f;
    if (v->a.on) reader_read(z, &v->a, &l, &r);
    if (v->b.on) {
      float bl = 0.0f, br = 0.0f;
      reader_read(z, &v->b, &bl, &br);
      l = l + bl;
      r = r + br;
    }
    if (v->sat) {
      l = saturate(l * v->drive);
      if (!mono) r = saturate(r * v->drive);
    }
    l = filter(v, &v->flt[0], l);
    if (!mono) r = filter(v, &v->flt[1], r);
    else r = l;
    if (v->decaying) {
      v->env = fmaf(v->env_target - v->env, v->env_c, v->env);
      l = l * v->env;
      r = r * v->env;
    }
    accl[s] += (double)(l * v->gl);
    accr[s] += (double)(r * v->gr);
    if (v->timer > 0) v->timer--;
    if (v->env_left > 0 && --v->env_left == 0) {
      voice_end(d, v); /* its last sample played */
      return;
    }
  }
}

void le_impulse_render(le_impulse* d, float* left, float* right, int32_t frames) {
  if (d == NULL || left == NULL || right == NULL || frames <= 0) return;
  take_samples(d);
  double accl[256], accr[256];
  int32_t done = 0;
  while (done < frames) {
    int32_t n = frames - done;
    if (n > 256) n = 256;
    memset(accl, 0, sizeof(double) * (size_t)n);
    memset(accr, 0, sizeof(double) * (size_t)n);
    for (int32_t i = 0; i < LE_IMP_VOICES; ++i) {
      le_imp_voice* v = &d->voices[i];
      if (v->sounding) render_voice(d, v, accl, accr, n);
    }
    for (int32_t i = 0; i < n; ++i) {
      left[done + i] = (float)accl[i];
      right[done + i] = (float)accr[i];
    }
    d->clock += (uint64_t)n;
    done += n;
  }
}
