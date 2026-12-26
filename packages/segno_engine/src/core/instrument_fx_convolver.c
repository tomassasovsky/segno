/* instrument_fx_convolver.c — see instrument_fx_convolver.h. */
#include "instrument_fx_convolver.h"

#include <pthread.h>
#include <stddef.h>
#include <string.h>

#include "fft.h"
#include "rt_alloc.h"

/* A short block, which is also how much of the response is applied directly,
 * and a long one. A long block's part of the response starts two of them in,
 * which leaves a whole one to work it out over. */
#define CV_SHORT 128
#define CV_LONG 2048
#define CV_STEPS (CV_LONG / CV_SHORT)
#define CV_LONG_FROM (2 * CV_LONG)
#define CV_SHORT_BINS (CV_SHORT + 1)
#define CV_LONG_BINS (CV_LONG + 1)
/* The steps of a long block that multiply; the others transform. */
#define CV_MULTIPLY_FROM 2
#define CV_MULTIPLY_STEPS (CV_STEPS - 4)
/* How much one call to reset clears. */
#define CV_CLEAR_FLOATS 16384

/* A response channel, and the sides it goes between. */
typedef struct cv_path {
  int32_t in, out, channel;
} cv_path;

struct le_fx_convolver {
  int32_t paths, channels;
  cv_path path[4];
  int32_t at;       /* frames into this short block */
  int32_t step;     /* short blocks into this long one */
  int32_t shorts;   /* partitions of a short block */
  int32_t longs;    /* and of a long one */
  int32_t short_at; /* the newest spectrum of each ring */
  int32_t long_at;
  int64_t cleared; /* floats of the memory after `state` cleared so far */
  int64_t state_floats;
  float* head; /* channels x CV_SHORT */
  float *short_re, *short_im; /* channels x shorts x CV_SHORT_BINS */
  float *long_re, *long_im;   /* channels x longs x CV_LONG_BINS */
  /* what the input changes, from `state` on */
  float* state;
  float* recent[2];                     /* the last two short blocks */
  float* past[2];                       /* the last three long ones, a ring */
  float *in_re[2], *in_im[2];           /* rings of short spectra */
  float *long_in_re[2], *long_in_im[2]; /* and of long ones */
  float *sum_re[2], *sum_im[2];         /* the long block being worked out */
  float *now[2], *next[2];              /* what long blocks give this one and the next */
  int32_t past_at;                      /* the block of the ring being filled */
  float tail[2][CV_SHORT];              /* what short blocks give this one */
  float scratch[2 * CV_LONG];
};

static le_rfft_plan g_short, g_long;
static pthread_once_t g_plans = PTHREAD_ONCE_INIT;

static void make_plans(void) {
  le_rfft_plan_init(&g_short, 2 * CV_SHORT);
  le_rfft_plan_init(&g_long, 2 * CV_LONG);
}

static int32_t min_i(int32_t a, int32_t b) { return a < b ? a : b; }

/* How many blocks of `block` cover the response from `from` to `to`. */
static int32_t partitions(int32_t from, int32_t to, int32_t block) {
  return to <= from ? 0 : (to - from + block - 1) / block;
}

le_fx_convolver* le_fx_convolver_new(const float* h, int32_t frames, int32_t channels) {
  if (h == NULL || frames < 1 || (channels != 1 && channels != 2 && channels != 4)) return NULL;
  pthread_once(&g_plans, make_plans);
  const int32_t shorts = partitions(CV_SHORT, min_i(frames, CV_LONG_FROM), CV_SHORT);
  const int32_t longs = partitions(CV_LONG_FROM, frames, CV_LONG);
  const size_t ch = (size_t)channels;
  const size_t s = (size_t)shorts * CV_SHORT_BINS;
  const size_t l = (size_t)longs * CV_LONG_BINS;
  const size_t fixed = ch * (CV_SHORT + 2 * s + 2 * l);
  size_t moving = 2 * (2 * CV_SHORT + 2 * s);
  if (longs > 0) moving += 2 * (3 * CV_LONG + 2 * l + 2 * CV_LONG_BINS + 2 * CV_LONG);
  const size_t head = (sizeof(le_fx_convolver) + 63u) & ~(size_t)63u;
  le_fx_convolver* c =
      (le_fx_convolver*)le_rt_alloc_prefaulted(head + (fixed + moving) * sizeof(float));
  if (c == NULL) return NULL;
  c->channels = channels;
  c->shorts = shorts;
  c->longs = longs;
  if (channels == 4) {
    const cv_path four[4] = {{0, 0, 0}, {0, 1, 1}, {1, 0, 2}, {1, 1, 3}};
    memcpy(c->path, four, sizeof(four));
    c->paths = 4;
  } else {
    c->path[1] = (cv_path){1, 1, channels - 1};
    c->paths = 2;
  }
  float* at = (float*)((char*)c + head);
#define CV_TAKE(n) (at += (n), at - (n))
  c->head = CV_TAKE(ch * CV_SHORT);
  c->short_re = CV_TAKE(ch * s);
  c->short_im = CV_TAKE(ch * s);
  c->long_re = CV_TAKE(ch * l);
  c->long_im = CV_TAKE(ch * l);
  c->state = at;
  c->state_floats = (int64_t)moving;
  for (int side = 0; side < 2; ++side) {
    c->recent[side] = CV_TAKE(2 * CV_SHORT);
    c->in_re[side] = CV_TAKE(s);
    c->in_im[side] = CV_TAKE(s);
    if (longs == 0) continue;
    c->past[side] = CV_TAKE(3 * CV_LONG);
    c->long_in_re[side] = CV_TAKE(l);
    c->long_in_im[side] = CV_TAKE(l);
    c->sum_re[side] = CV_TAKE(CV_LONG_BINS);
    c->sum_im[side] = CV_TAKE(CV_LONG_BINS);
    c->now[side] = CV_TAKE(CV_LONG);
    c->next[side] = CV_TAKE(CV_LONG);
  }
#undef CV_TAKE
  for (int32_t k = 0; k < channels; ++k) {
    const float* r = h + (size_t)k * (size_t)frames;
    memcpy(c->head + k * CV_SHORT, r, sizeof(float) * (size_t)min_i(frames, CV_SHORT));
    for (int32_t p = 0; p < shorts + longs; ++p) {
      const int is_long = p >= shorts;
      const int32_t block = is_long ? CV_LONG : CV_SHORT;
      const int32_t from =
          is_long ? CV_LONG_FROM + (p - shorts) * CV_LONG : CV_SHORT + p * CV_SHORT;
      memset(c->scratch, 0, sizeof(c->scratch));
      memcpy(c->scratch, r + from, sizeof(float) * (size_t)min_i(frames - from, block));
      const size_t slot =
          is_long ? (size_t)k * l + (size_t)(p - shorts) * CV_LONG_BINS
                  : (size_t)k * s + (size_t)p * CV_SHORT_BINS;
      le_rfft_fwd(is_long ? &g_long : &g_short, c->scratch,
                  (is_long ? c->long_re : c->short_re) + slot,
                  (is_long ? c->long_im : c->short_im) + slot);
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

/* One of the CV_STEPS pieces of the work on the long block before this one. */
static void long_step(le_fx_convolver* c) {
  const int32_t step = c->step;
  if (step < CV_MULTIPLY_FROM) {
    if (step == 0) c->long_at = (c->long_at + 1) % c->longs;
    /* the two blocks before the one being filled, the older first */
    const float* ring = c->past[step];
    const int32_t older = (c->past_at + 1) % 3, newer = (c->past_at + 2) % 3;
    memcpy(c->scratch, ring + older * CV_LONG, sizeof(float) * CV_LONG);
    memcpy(c->scratch + CV_LONG, ring + newer * CV_LONG, sizeof(float) * CV_LONG);
    const size_t newest = (size_t)c->long_at * CV_LONG_BINS;
    le_rfft_fwd(&g_long, c->scratch, c->long_in_re[step] + newest, c->long_in_im[step] + newest);
    memset(c->sum_re[step], 0, sizeof(float) * CV_LONG_BINS);
    memset(c->sum_im[step], 0, sizeof(float) * CV_LONG_BINS);
    return;
  }
  const int32_t part = step - CV_MULTIPLY_FROM;
  if (part < CV_MULTIPLY_STEPS) {
    const size_t size = (size_t)c->longs * CV_LONG_BINS;
    const int32_t work = c->longs * c->paths;
    const int32_t to = work * (part + 1) / CV_MULTIPLY_STEPS;
    for (int32_t i = work * part / CV_MULTIPLY_STEPS; i < to; ++i) {
      const cv_path* p = &c->path[i / c->longs];
      const int32_t k = i % c->longs;
      const int32_t from = c->long_at - k + (c->long_at < k ? c->longs : 0);
      const size_t x = (size_t)from * CV_LONG_BINS;
      const size_t h = (size_t)p->channel * size + (size_t)k * CV_LONG_BINS;
      multiply_add(c->sum_re[p->out], c->sum_im[p->out], c->long_in_re[p->in] + x,
                   c->long_in_im[p->in] + x, c->long_re + h, c->long_im + h, CV_LONG_BINS);
    }
    return;
  }
  const int side = part - CV_MULTIPLY_STEPS;
  le_rfft_inv(&g_long, c->sum_re[side], c->sum_im[side], c->scratch);
  memcpy(c->next[side], c->scratch + CV_LONG, sizeof(float) * CV_LONG);
}

/* The end of a short block. */
static void next_block(le_fx_convolver* c) {
  if (c->shorts > 0) short_block(c);
  if (c->longs > 0) {
    for (int side = 0; side < 2; ++side) {
      memcpy(c->past[side] + c->past_at * CV_LONG + c->step * CV_SHORT, c->recent[side] + CV_SHORT,
             sizeof(float) * CV_SHORT);
    }
    if (++c->step == CV_STEPS) {
      c->step = 0;
      c->past_at = (c->past_at + 1) % 3;
      for (int side = 0; side < 2; ++side) {
        float* done = c->next[side];
        c->next[side] = c->now[side];
        c->now[side] = done;
      }
    }
    long_step(c);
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
      if (c->longs == 0) continue;
      const float* late = c->now[side] + c->step * CV_SHORT + c->at;
      for (int32_t i = 0; i < n; ++i) y[i] += late[i];
    }
    for (int32_t i = 0; i < c->paths; ++i) {
      const cv_path* p = &c->path[i];
      const float* h = c->head + p->channel * CV_SHORT;
      const float* x = c->recent[p->in] + CV_SHORT + c->at;
      float* restrict y = out[p->out] + done;
      for (int32_t k = 0; k < CV_SHORT; ++k) {
        const float g = h[k];
        const float* from = x - k;
        for (int32_t f = 0; f < n; ++f) y[f] += g * from[f];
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
  c->at = c->step = c->past_at = 0;
  memset(c->tail, 0, sizeof(c->tail));
  return 1;
}
