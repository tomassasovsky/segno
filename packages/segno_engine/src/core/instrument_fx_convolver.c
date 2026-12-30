/* instrument_fx_convolver.c — see instrument_fx_convolver.h. */
#include "instrument_fx_convolver.h"

#include <pthread.h>
#include <stddef.h>
#include <string.h>

#define LE_FFT_MAX_N 16384 /* twice the longest block */
#include "fft.h"
#include "rt_alloc.h"

/* A short block, which is also how much of the response is applied directly.
 * Later parts of the response are applied in long blocks, and then in longer
 * ones: a part starts two of its blocks in, which leaves a whole one to work
 * it out over, a step at the end of each short block. */
#define CV_SHORT 128
#define CV_SHORT_BINS (CV_SHORT + 1)
#define CV_STAGES 2
#define CV_MOST 8192 /* the longest block */
/* How much one call to reset clears. */
#define CV_CLEAR_FLOATS 16384

/* A stage of long blocks: which steps of a block transform the two sides,
 * multiply, and transform back. No two stages transform at the same step. */
typedef struct cv_plan {
  int32_t block, forward, multiply, back;
} cv_plan;

static const cv_plan kStage[CV_STAGES] = {{2048, 0, 2, 14}, {CV_MOST, 2, 4, 60}};

/* A response channel, and the sides it goes between. */
typedef struct cv_path {
  int32_t in, out, channel;
} cv_path;

typedef struct cv_stage {
  int32_t count;   /* partitions of a block; 0: the response ends before it */
  int32_t step;    /* short blocks into this one */
  int32_t at;      /* the newest spectrum of the ring */
  int32_t past_at; /* the block of the ring being filled */
  float *re, *im;  /* channels x count x bins */
  /* what the input changes */
  float* past[2];               /* the last three blocks, a ring */
  float *in_re[2], *in_im[2];   /* rings of spectra */
  float *sum_re[2], *sum_im[2]; /* the block being worked out */
  float *now[2], *next[2];      /* what the stage gives this block and the next */
} cv_stage;

struct le_fx_convolver {
  int32_t paths, channels;
  cv_path path[4];
  int32_t at;       /* frames into this short block */
  int32_t shorts;   /* partitions of a short block */
  int32_t short_at; /* the newest spectrum of each ring */
  cv_stage stage[CV_STAGES];
  int64_t cleared; /* floats of the memory after `state` cleared so far */
  int64_t state_floats;
  float* head; /* channels x CV_SHORT */
  float *short_re, *short_im; /* channels x shorts x CV_SHORT_BINS */
  /* what the input changes, from `state` on */
  float* state;
  float* recent[2];           /* the last two short blocks */
  float *in_re[2], *in_im[2]; /* rings of short spectra */
  float tail[2][CV_SHORT];    /* what short blocks give this one */
  float scratch[2 * CV_MOST];
};

static le_rfft_plan g_short, g_stage[CV_STAGES];
static pthread_once_t g_plans = PTHREAD_ONCE_INIT;

static void make_plans(void) {
  le_rfft_plan_init(&g_short, 2 * CV_SHORT);
  for (int k = 0; k < CV_STAGES; ++k) le_rfft_plan_init(&g_stage[k], 2 * kStage[k].block);
}

static int32_t min_i(int32_t a, int32_t b) { return a < b ? a : b; }

/* How many blocks of `block` cover the response from `from` to `to`. */
static int32_t partitions(int32_t from, int32_t to, int32_t block) {
  return to <= from ? 0 : (to - from + block - 1) / block;
}

/* The spectra of `count` blocks of the response `r` from `from` on. */
static void take_spectra(le_fx_convolver* c, const le_rfft_plan* plan, const float* r,
                         int32_t frames, int32_t from, int32_t block, int32_t count, float* re,
                         float* im) {
  for (int32_t p = 0; p < count; ++p, from += block) {
    memset(c->scratch, 0, sizeof(float) * (size_t)(2 * block));
    memcpy(c->scratch, r + from, sizeof(float) * (size_t)min_i(frames - from, block));
    const size_t slot = (size_t)p * (size_t)(block + 1);
    le_rfft_fwd(plan, c->scratch, re + slot, im + slot);
  }
}

/* What a response takes. */
typedef struct cv_layout {
  int32_t shorts;           /* partitions of a short block */
  int32_t count[CV_STAGES]; /* and of each stage's */
  size_t head;              /* the bytes before its floats */
  size_t moving;            /* the floats the input changes */
  size_t bytes;             /* all of it */
} cv_layout;

/* 0 for a shape that is none. */
static int lay_out(int32_t frames, int32_t channels, cv_layout* y) {
  if (frames < 1 || (channels != 1 && channels != 2 && channels != 4)) return 0;
  const size_t ch = (size_t)channels;
  y->shorts = partitions(CV_SHORT, min_i(frames, 2 * kStage[0].block), CV_SHORT);
  const size_t s = (size_t)y->shorts * CV_SHORT_BINS;
  size_t fixed = ch * (CV_SHORT + 2 * s);
  y->moving = 2 * (2 * CV_SHORT + 2 * s);
  for (int k = 0; k < CV_STAGES; ++k) {
    const int32_t block = kStage[k].block;
    const int32_t to = k + 1 < CV_STAGES ? min_i(frames, 2 * kStage[k + 1].block) : frames;
    y->count[k] = partitions(2 * block, to, block);
    if (y->count[k] == 0) continue;
    const size_t bins = (size_t)block + 1, l = (size_t)y->count[k] * bins;
    fixed += ch * 2 * l;
    y->moving += 2 * (3 * (size_t)block + 2 * l + 2 * bins + 2 * (size_t)block);
  }
  y->head = (sizeof(le_fx_convolver) + 63u) & ~(size_t)63u;
  y->bytes = y->head + (fixed + y->moving) * sizeof(float);
  return 1;
}

size_t le_fx_convolver_bytes(int32_t frames, int32_t channels) {
  cv_layout y;
  return lay_out(frames, channels, &y) ? y.bytes : 0;
}

le_fx_convolver* le_fx_convolver_new(const float* h, int32_t frames, int32_t channels) {
  cv_layout y;
  if (h == NULL || !lay_out(frames, channels, &y)) return NULL;
  pthread_once(&g_plans, make_plans);
  le_fx_convolver* c = (le_fx_convolver*)le_rt_alloc_prefaulted(y.bytes);
  if (c == NULL) return NULL;
  const int32_t shorts = y.shorts;
  const size_t ch = (size_t)channels, s = (size_t)shorts * CV_SHORT_BINS;
  c->channels = channels;
  c->shorts = shorts;
  if (channels == 4) {
    const cv_path four[4] = {{0, 0, 0}, {0, 1, 1}, {1, 0, 2}, {1, 1, 3}};
    memcpy(c->path, four, sizeof(four));
    c->paths = 4;
  } else {
    c->path[1] = (cv_path){1, 1, channels - 1};
    c->paths = 2;
  }
  float* at = (float*)((char*)c + y.head);
#define CV_TAKE(n) (at += (n), at - (n))
  c->head = CV_TAKE(ch * CV_SHORT);
  c->short_re = CV_TAKE(ch * s);
  c->short_im = CV_TAKE(ch * s);
  for (int k = 0; k < CV_STAGES; ++k) {
    const size_t l = (size_t)y.count[k] * (size_t)(kStage[k].block + 1);
    c->stage[k].count = y.count[k];
    c->stage[k].re = CV_TAKE(ch * l);
    c->stage[k].im = CV_TAKE(ch * l);
  }
  c->state = at;
  c->state_floats = (int64_t)y.moving;
  for (int side = 0; side < 2; ++side) {
    c->recent[side] = CV_TAKE(2 * CV_SHORT);
    c->in_re[side] = CV_TAKE(s);
    c->in_im[side] = CV_TAKE(s);
    for (int k = 0; k < CV_STAGES; ++k) {
      cv_stage* t = &c->stage[k];
      if (t->count == 0) continue;
      const size_t block = (size_t)kStage[k].block, l = (size_t)t->count * (block + 1);
      t->past[side] = CV_TAKE(3 * block);
      t->in_re[side] = CV_TAKE(l);
      t->in_im[side] = CV_TAKE(l);
      t->sum_re[side] = CV_TAKE(block + 1);
      t->sum_im[side] = CV_TAKE(block + 1);
      t->now[side] = CV_TAKE(block);
      t->next[side] = CV_TAKE(block);
    }
  }
#undef CV_TAKE
  for (size_t i = 0; i < ch; ++i) {
    const float* r = h + i * (size_t)frames;
    memcpy(c->head + i * CV_SHORT, r, sizeof(float) * (size_t)min_i(frames, CV_SHORT));
    take_spectra(c, &g_short, r, frames, CV_SHORT, CV_SHORT, shorts, c->short_re + i * s,
                 c->short_im + i * s);
    for (int k = 0; k < CV_STAGES; ++k) {
      const cv_stage* t = &c->stage[k];
      const int32_t block = kStage[k].block;
      const size_t l = i * (size_t)t->count * (size_t)(block + 1);
      take_spectra(c, &g_stage[k], r, frames, 2 * block, block, t->count, t->re + l, t->im + l);
    }
  }
  return c;
}

/* sum += a * b, bin by bin. */
static void multiply_add(float* restrict sum_re, float* restrict sum_im, const float* restrict ar,
                         const float* restrict ai, const float* restrict br,
                         const float* restrict bi, int32_t bins) {
  for (int32_t k = 0; k < bins; ++k) {
    sum_re[k] += ar[k] * br[k] - ai[k] * bi[k];
    sum_im[k] += ar[k] * bi[k] + ai[k] * br[k];
  }
}

/* The short block just filled goes through its part of the response, which is
 * heard from the next frame on. */
static void short_block(le_fx_convolver* c) {
  const size_t size = (size_t)c->shorts * CV_SHORT_BINS;
  c->short_at = (c->short_at + 1) % c->shorts;
  const size_t newest = (size_t)c->short_at * CV_SHORT_BINS;
  for (int side = 0; side < 2; ++side) {
    le_rfft_fwd(&g_short, c->recent[side], c->in_re[side] + newest, c->in_im[side] + newest);
  }
  float re[2][CV_SHORT_BINS] = {{0}}, im[2][CV_SHORT_BINS] = {{0}};
  for (int32_t i = 0; i < c->paths; ++i) {
    const cv_path* p = &c->path[i];
    const float* hr = c->short_re + (size_t)p->channel * size;
    const float* hi = c->short_im + (size_t)p->channel * size;
    for (int32_t k = 0; k < c->shorts; ++k) {
      const int32_t from = c->short_at - k + (c->short_at < k ? c->shorts : 0);
      multiply_add(re[p->out], im[p->out], c->in_re[p->in] + (size_t)from * CV_SHORT_BINS,
                   c->in_im[p->in] + (size_t)from * CV_SHORT_BINS, hr + (size_t)k * CV_SHORT_BINS,
                   hi + (size_t)k * CV_SHORT_BINS, CV_SHORT_BINS);
    }
  }
  float y[2 * CV_SHORT];
  for (int side = 0; side < 2; ++side) {
    le_rfft_inv(&g_short, re[side], im[side], y);
    memcpy(c->tail[side], y + CV_SHORT, sizeof(c->tail[side]));
  }
}

/* A step of a stage's work on the block before this one. */
static void stage_step(le_fx_convolver* c, int k) {
  const cv_plan* plan = &kStage[k];
  cv_stage* t = &c->stage[k];
  const int32_t block = plan->block, bins = block + 1;
  const int32_t forward = t->step - plan->forward, back = t->step - plan->back;
  if (forward == 0 || forward == 1) {
    if (forward == 0) t->at = (t->at + 1) % t->count;
    /* the two blocks before the one being filled, the older first */
    const float* ring = t->past[forward];
    const int32_t older = (t->past_at + 1) % 3, newer = (t->past_at + 2) % 3;
    memcpy(c->scratch, ring + older * block, sizeof(float) * (size_t)block);
    memcpy(c->scratch + block, ring + newer * block, sizeof(float) * (size_t)block);
    const size_t newest = (size_t)t->at * (size_t)bins;
    le_rfft_fwd(&g_stage[k], c->scratch, t->in_re[forward] + newest, t->in_im[forward] + newest);
    memset(t->sum_re[forward], 0, sizeof(float) * (size_t)bins);
    memset(t->sum_im[forward], 0, sizeof(float) * (size_t)bins);
  } else if (t->step >= plan->multiply && back < 0) {
    const size_t size = (size_t)t->count * (size_t)bins;
    const int32_t work = t->count * c->paths;
    const int32_t part = t->step - plan->multiply, parts = plan->back - plan->multiply;
    /* by the bin, so that every step does as much; a path's own bins only */
    const int64_t all = (int64_t)work * bins, to = all * (part + 1) / parts;
    for (int64_t from = all * part / parts; from < to;) {
      const int32_t i = (int32_t)(from / bins), bin = (int32_t)(from % bins);
      const int32_t n = to - from < bins - bin ? (int32_t)(to - from) : bins - bin;
      const cv_path* p = &c->path[i / t->count];
      const int32_t q = i % t->count;
      const size_t x = (size_t)(t->at - q + (t->at < q ? t->count : 0)) * (size_t)bins + (size_t)bin;
      const size_t h = (size_t)p->channel * size + (size_t)q * (size_t)bins + (size_t)bin;
      multiply_add(t->sum_re[p->out] + bin, t->sum_im[p->out] + bin, t->in_re[p->in] + x,
                   t->in_im[p->in] + x, t->re + h, t->im + h, n);
      from += n;
    }
  } else if (back == 0 || back == 1) {
    le_rfft_inv(&g_stage[k], t->sum_re[back], t->sum_im[back], c->scratch);
    memcpy(t->next[back], c->scratch + block, sizeof(float) * (size_t)block);
  }
}

/* The end of a short block. */
static void next_block(le_fx_convolver* c) {
  if (c->shorts > 0) short_block(c);
  for (int k = 0; k < CV_STAGES; ++k) {
    cv_stage* t = &c->stage[k];
    if (t->count == 0) continue;
    const int32_t block = kStage[k].block;
    for (int side = 0; side < 2; ++side) {
      memcpy(t->past[side] + t->past_at * block + t->step * CV_SHORT, c->recent[side] + CV_SHORT,
             sizeof(float) * CV_SHORT);
    }
    if (++t->step == block / CV_SHORT) {
      t->step = 0;
      t->past_at = (t->past_at + 1) % 3;
      for (int side = 0; side < 2; ++side) {
        float* done = t->next[side];
        t->next[side] = t->now[side];
        t->now[side] = done;
      }
    }
    stage_step(c, k);
  }
  for (int side = 0; side < 2; ++side) {
    memcpy(c->recent[side], c->recent[side] + CV_SHORT, sizeof(float) * CV_SHORT);
  }
  c->at = 0;
}

void le_fx_convolver_process(le_fx_convolver* c, const float* in_l, const float* in_r,
                             float* out_l, float* out_r, int32_t frames) {
  const float* in[2] = {in_l, in_r};
  float* out[2] = {out_l, out_r};
  for (int32_t done = 0; done < frames;) {
    const int32_t n = min_i(frames - done, CV_SHORT - c->at);
    for (int side = 0; side < 2; ++side) {
      memcpy(c->recent[side] + CV_SHORT + c->at, in[side] + done, sizeof(float) * (size_t)n);
      float* restrict y = out[side] + done;
      memcpy(y, c->tail[side] + c->at, sizeof(float) * (size_t)n);
      for (int k = 0; k < CV_STAGES; ++k) {
        const cv_stage* t = &c->stage[k];
        if (t->count == 0) continue;
        const float* late = t->now[side] + t->step * CV_SHORT + c->at;
        for (int32_t i = 0; i < n; ++i) y[i] += late[i];
      }
    }
    for (int32_t i = 0; i < c->paths; ++i) {
      const cv_path* p = &c->path[i];
      const float* h = c->head + p->channel * CV_SHORT;
      const float* x = c->recent[p->in] + CV_SHORT + c->at;
      float* restrict y = out[p->out] + done;
      for (int32_t k = 0; k < CV_SHORT; k += 4) {
        const float g0 = h[k], g1 = h[k + 1], g2 = h[k + 2], g3 = h[k + 3];
        const float* from = x - k;
        for (int32_t f = 0; f < n; ++f) {
          float v = y[f];
          v += g0 * from[f];
          v += g1 * from[f - 1];
          v += g2 * from[f - 2];
          v += g3 * from[f - 3];
          y[f] = v;
        }
      }
    }
    done += n;
    c->at += n;
    if (c->at == CV_SHORT) next_block(c);
  }
}

int le_fx_convolver_reset(le_fx_convolver* c) {
  const int64_t left = c->state_floats - c->cleared;
  const int64_t n = left < CV_CLEAR_FLOATS ? left : CV_CLEAR_FLOATS;
  memset(c->state + c->cleared, 0, sizeof(float) * (size_t)n);
  c->cleared += n;
  if (c->cleared < c->state_floats) return 0;
  c->cleared = 0;
  c->at = 0;
  for (int k = 0; k < CV_STAGES; ++k) c->stage[k].step = c->stage[k].past_at = 0;
  memset(c->tail, 0, sizeof(c->tail));
  return 1;
}
