/*
 * engine_own_rate.c — images kept at the rate they were recorded at
 * (SEG-288; the contract is in engine_own_rate.h).
 */
#include "engine_own_rate.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_hold.h"
#include "engine_own_ahead.h"
#include "engine_own_copy.h"
#include "rt_alloc.h"

/* One copy of the reads, so every caller gets the same samples. */
#if defined(_MSC_VER)
#define LE_OWN_NOINLINE __declspec(noinline)
#else
#define LE_OWN_NOINLINE __attribute__((noinline))
#endif

/* ---- the coefficients (control thread) ---- */

/* The table for audio recorded at [rate], made for the first image that needs
 * it. It stays until the engine goes: a layer staged for a performance
 * capture may still be read after a configure has dropped its track. */
static const struct le_rate_table* le_own_table(le_engine* e, int32_t rate) {
  const double device = e->sample_rate > 0 ? e->sample_rate : 48000;
  const double cutoff = (double)rate > device ? device / (double)rate : 1.0;
  for (struct le_rate_table* t = e->rate_tables; t != NULL; t = t->next) {
    if (t->cutoff == cutoff) return t;
  }
  int32_t half = (int32_t)ceil(LE_OWN_HALF / cutoff);
  half = (half + 3) / 4 * 4;
  if (half > LE_OWN_MAX_TAPS / 2) half = LE_OWN_MAX_TAPS / 2;
  struct le_rate_table* t = (struct le_rate_table*)calloc(1, sizeof(*t));
  if (t == NULL) return NULL;
  t->cutoff = cutoff;
  t->taps = 2 * half;
  t->row = (float*)le_rt_alloc((size_t)(LE_OWN_PHASES + 1) * (size_t)t->taps *
                               sizeof(float));
  if (t->row == NULL) {
    free(t);
    return NULL;
  }
  for (int32_t k = 0; k <= LE_OWN_PHASES; ++k) {
    le_resample_row(cutoff, half, (double)k / LE_OWN_PHASES,
                    t->row + (size_t)k * (size_t)t->taps);
  }
  t->next = e->rate_tables;
  e->rate_tables = t;
  return t;
}

/* ---- the reads (any thread) ---- */

/* The coefficients for device frame [p] of [img], in [r]. */
static const struct le_own_row* le_own_row_for(struct le_own_row* r,
                                               const struct le_own_image* img,
                                               int32_t p) {
  if (r->image == img->id && r->p == p) return r;
  const struct le_rate_table* t = img->table;
  /* p * frames / len in whole numbers: the same window and the same place in
   * it however long the loop is. */
  const int64_t num = (int64_t)p * img->frames;
  const int64_t i = num / img->len;
  const double at = (double)(num - i * img->len) * LE_OWN_PHASES /
                    (double)img->len; /* < LE_OWN_PHASES */
  const int32_t k = (int32_t)at;
  const float f = (float)(at - (double)k);
  const int32_t taps = t->taps;
  const float* a = t->row + (size_t)k * (size_t)taps;
  const float* b = a + taps;
  for (int32_t j = 0; j < taps; ++j) r->w[j] = a[j] + f * (b[j] - a[j]);
  int64_t first = i - taps / 2 + 1;
  if (first < 0) {
    first %= img->frames; /* a loop shorter than the window repeats in it */
    if (first < 0) first += img->frames;
  }
  r->image = img->id;
  r->p = p;
  r->first = (int32_t)first;
  r->taps = taps;
  return r;
}

/* The window [x] under the coefficients [w]. Sixteen running sums, so the
 * compiler can use the vector unit without being allowed to reorder the
 * additions, and a core that takes four cycles per multiply-add always has
 * one to start. [n] is a multiple of 8. */
static LE_OWN_NOINLINE float le_own_dot(const float* x, const float* w,
                                        int32_t n) {
  float s[16] = {0.0f};
  int32_t j = 0;
  for (; j + 16 <= n; j += 16) {
    for (int q = 0; q < 16; ++q) s[q] += x[j + q] * w[j + q];
  }
  for (; j < n; j += 8) {
    for (int q = 0; q < 8; ++q) s[q] += x[j + q] * w[j + q];
  }
  for (int q = 0; q < 8; ++q) s[q] += s[q + 8];
  for (int q = 0; q < 4; ++q) s[q] += s[q + 4];
  return (s[0] + s[2]) + (s[1] + s[3]);
}

static inline float le_own_at_row(struct le_own_row* r,
                                  const struct le_own_image* img,
                                  const float* pcm, int32_t p) {
  const struct le_own_row* c = le_own_row_for(r, img, p);
  return le_own_dot(pcm + c->first, c->w, c->taps);
}

/* The converted piece with device frame [p] of [img], NULL when it is not
 * there. */
static inline const float* le_own_ahead_at(struct le_own_row* r,
                                           const struct le_own_image* img,
                                           int32_t p) {
  struct le_ahead_track* const a = r->ahead;
  const int32_t piece = p >> LE_AHEAD_SHIFT;
  if (r->ahead_image != img->id || r->ahead_piece != piece ||
      r->ahead_changes != a->changes) {
    const le_ahead_entry* at = &a->at[piece % img->ahead_places];
    r->ahead_image = img->id;
    r->ahead_piece = piece;
    r->ahead_changes = a->changes;
    r->ahead_pcm = at->image == img->id && at->piece == piece ? at->pcm : NULL;
    atomic_store_explicit(&a->reads, (uint64_t)img->id << 32 | (uint32_t)piece,
                          memory_order_relaxed);
    if (a->counted_image != img->id || a->counted_piece != piece) {
      a->counted_image = img->id;
      a->counted_piece = piece;
      a->found += r->ahead_pcm != NULL;
      a->missed += r->ahead_pcm == NULL;
    }
  }
  return r->ahead_pcm;
}

/* Device frame [p] of [v], inside the image: what the slot's buffer holds of
 * it, or the filter's sample. */
static inline float le_own_get(struct le_own_row* r, const le_own_view* v,
                               int32_t p) {
  if (v->map != NULL &&
      ((atomic_load_explicit(
            &((_Atomic uint8_t*)v->map)[p >> LE_DUB_CHUNK_SHIFT],
            memory_order_acquire) >>
        ((p >> LE_OWN_PIECE_SHIFT) & 7)) &
       1u)) {
    return v->made[p];
  }
  if (v->pcm == NULL) return 0.0f;
  if (r->ahead != NULL) {
    const float* const x = le_own_ahead_at(r, v->img, p);
    if (x != NULL) {
      return x[(v->part << LE_AHEAD_SHIFT) + (p & (LE_AHEAD_FRAMES - 1))];
    }
  }
  return le_own_at_row(r, v->img, v->pcm, p);
}

float le_own_sample(struct le_own_row* rows, const le_own_view* view,
                    int32_t p) {
  if (p < 0 || p >= view->img->len) return 0.0f;
  return le_own_get(&rows[0], view, p);
}

/* A play head's read keeps a row per position: at half speed two frames in a
 * row read the same pair, and at twice the speed and up a frame reads
 * several. */
static inline float le_own_head_at(struct le_own_row* rows,
                                   const le_own_view* v, int64_t p) {
  return le_own_get(&rows[1 + (p & (LE_OWN_HEAD_ROWS - 1))], v, (int32_t)p);
}

float le_own_head_read(struct le_own_row* rows, const le_own_view* view,
                       int32_t len, const le_read_head* h, double index) {
  if (len <= 0 || len > view->img->len) return 0.0f;
  /* le_head_sample and le_head_sample_decimated, step for step, over
   * converted frames. */
  int64_t i = (int64_t)index;
  const float frac = (float)(index - (double)i);
  if (i >= len) i -= len;
  if (i < 0) i = 0;
  int32_t n = h->rate >= 2.0 ? (int32_t)h->rate : 1;
  if (n < 2) {
    const float a = le_own_head_at(rows, view, i);
    if (frac == 0.0f) return a;
    const float b = le_own_head_at(rows, view, i + 1 >= len ? 0 : i + 1);
    return a + frac * (b - a);
  }
  if (n > len) n = len;
  /* The box at i covers j .. j + n - 1 and the one at i + 1 the same shifted
   * by one frame, summed in the order le_head_box sums them. */
  int64_t j = h->reversed ? i - n + 1 : i;
  while (j < 0) j += len;
  float s0 = 0.0f;
  float s1 = 0.0f;
  for (int32_t k = 0; k < n; ++k) {
    const float x = le_own_head_at(rows, view, j);
    s0 += x;
    if (k > 0) s1 += x;
    if (++j >= len) j = 0;
  }
  const float b0 = s0 / (float)n;
  if (frac == 0.0f) return b0;
  s1 += le_own_head_at(rows, view, j);
  return b0 + frac * (s1 / (float)n - b0);
}

/* What a slot's buffer holds as the frame, else the line between the two
 * recorded frames around it. */
static inline float le_own_near(const le_own_view* v, double k, int64_t i) {
  if (v->map != NULL &&
      ((atomic_load_explicit(
            &((_Atomic uint8_t*)v->map)[i >> LE_DUB_CHUNK_SHIFT],
            memory_order_acquire) >>
        ((i >> LE_OWN_PIECE_SHIFT) & 7)) &
       1u)) {
    return v->made[i];
  }
  if (v->pcm == NULL) return 0.0f;
  const double x = (double)i * k;
  const int64_t a = (int64_t)x;
  return v->pcm[a] + (float)(x - (double)a) * (v->pcm[a + 1] - v->pcm[a]);
}

void le_own_gather(const le_own_view* view, int32_t len, int64_t i, int64_t by,
                   int32_t n, float* out) {
  const double k = (double)view->img->frames / (double)view->img->len;
  for (int32_t j = 0; j < n; ++j) {
    out[j] = le_own_near(view, k, i);
    i += by;
    if (i >= len) i -= len;
    if (i < 0) i += len;
  }
}

/* Lane [l]'s audio in slot [slot], which has [own] of the image [img]: its clean
 * take, or side [plane] of the heard image of a lane that has one. */
static le_own_view le_own_view_of(const le_engine* e, int32_t ch, int32_t l,
                                  int32_t slot, const struct le_own_slot* own,
                                  const struct le_own_image* img, int plane) {
  return le_own_look(own, img, l, plane,
                     own->map == NULL ? NULL
                     : plane < 0      ? e->tracks[ch].lanes[l].pool[slot]
                                 : le_heard_plane(&e->heard[ch][l], plane, slot));
}

int le_own_frame_at(const le_engine* e, int t, int32_t slot,
                    le_own_frame* at) {
  at->slot = slot;
  at->own = le_own_at(e, t, slot);
  at->img = le_own_needs(at->own);
  return at->img != NULL;
}

/* What a lane reads under a play head: the source render [ent] (Transpose, a
 * tempo stretch) the track chose for it, or [view]. [plane] is LE_SLOT_CLEAN or
 * a side of the heard image, which a render made before there was one has the
 * clean take for. */
static le_bridge_src le_own_source_of(const le_wet_entry* ent,
                                      const le_own_view* view, int plane,
                                      struct le_own_row* rows) {
  if (ent == NULL) {
    const le_bridge_src own = {NULL, view, rows};
    return own;
  }
  const int32_t part = ent->planes > 1 ? 1 + plane : 0;
  return le_bridge_buffer(ent->pcm + (size_t)part * (size_t)ent->out_len);
}

/* That source under head [h], over a take of [len] frames. */
static float le_own_source_read(const le_bridge_src* s,
                                const le_wet_entry* ent, int32_t len,
                                const le_read_head* h, double index) {
  return s->own != NULL
             ? le_own_head_read(s->rows, s->own, len, h, index)
             : le_head_read_scaled(s->buf, ent->out_len, len, h, index);
}

/* Where the grains of lane [l] stand in their hop at frame [at]. */
static inline int32_t le_own_phase(const le_engine* e, int t, int l,
                                   const le_own_frame* at) {
  const int32_t hop = e->bridge_hop;
  return hop > 0 ? (int32_t)((at->clock + le_bridge_offset(t, l, hop)) &
                             (uint32_t)(hop - 1))
                 : 0;
}

/* A frame of a sounding lane, clean or a side of its heard image: the reads
 * mix_tracks_frame and le_heard_lane_wet make of buffers, at the same
 * indexes. */
static float le_own_loop(const le_engine* e, int t, int l, int plane,
                         const le_own_frame* at) {
  /* As most loops play: at their own timing, from what was converted ahead,
   * with nothing written over. */
  if (at->head_i < 0.0 && at->turn_i < 0.0 && l < at->img->lanes &&
      (uint32_t)at->plain < (uint32_t)at->img->len &&
      atomic_load_explicit(&((struct le_own_slot*)at->own)->a_made,
                           memory_order_relaxed) == 0) {
    struct le_own_row* const r = &e->own_rows[t * LE_OWN_ROWS];
    const float* const x =
        r->ahead != NULL ? le_own_ahead_at(r, at->img, at->plain) : NULL;
    if (x != NULL) {
      return x[((l + LE_MAX_LANES * (1 + plane)) << LE_AHEAD_SHIFT) +
               (at->plain & (LE_AHEAD_FRAMES - 1))];
    }
  }
  const le_own_view v =
      le_own_view_of(e, t, l, at->slot, at->own, at->img, plane);
  struct le_own_row* rows = &e->own_rows[t * LE_OWN_ROWS];
  if (at->head_i < 0.0 && at->turn_i < 0.0) {
    return le_own_sample(rows, &v, at->plain);
  }
  const le_track* tr = &e->tracks[t];
  const le_wet_entry* se = tr->src_ent[l];
  const le_bridge* b = &e->bridges[t].lane[l];
  const int32_t hop = e->bridge_hop;
  const int32_t phase = le_own_phase(e, t, l, at);
  const le_bridge_src fresh = le_own_source_of(se, &v, plane, rows);
  float x;
  if (at->bridging & LE_BRIDGE_NEW) {
    x = le_bridge_read(b, &fresh, at->src_n, phase, hop);
  } else if (at->head_i >= 0.0) {
    x = le_own_source_read(&fresh, se, at->src_n, &tr->head, at->head_i);
  } else {
    x = le_own_sample(rows, &v, at->plain);
  }
  if (at->turn_i < 0.0) return x;
  const le_wet_entry* oe = tr->turn_ent[l];
  const le_bridge_src old = le_own_source_of(oe, &v, plane, rows);
  const float y =
      at->bridging & LE_BRIDGE_OLD
          ? le_bridge_read(b, &old, at->src_n, phase, hop)
          : le_own_source_read(&old, oe, at->src_n, &tr->prev_head,
                               at->turn_i);
  return x * at->turn_x + y * at->turn_y;
}

/* A frame of its Stop's fade-out: [grains] on the bridge's, where the lane has
 * some that read this frame. */
static float le_own_fade(const le_engine* e, int t, int l, int plane,
                         const le_own_frame* at, int grains) {
  const le_own_view v =
      le_own_view_of(e, t, l, at->slot, at->own, at->img, plane);
  struct le_own_row* rows = &e->own_rows[t * LE_OWN_ROWS];
  if (!grains && !at->tail_head) {
    return le_own_sample(rows, &v, (int32_t)at->tail_at);
  }
  if (at->tail_len > at->img->len) return 0.0f;
  const le_track* tr = &e->tracks[t];
  const le_wet_entry* se = tr->src_ent[l];
  const le_bridge_src src = le_own_source_of(se, &v, plane, rows);
  return grains ? le_bridge_read(&e->bridges[t].lane[l], &src, at->tail_len,
                                 le_own_phase(e, t, l, at), e->bridge_hop)
                : le_own_source_read(&src, se, at->tail_len, &tr->head,
                                     at->tail_at);
}

/* Steps the grains of lane [l] over the clean side they read, [len] frames of
 * it, as le_bridge_frame steps them. */
static void le_own_step(le_engine* e, int t, int l, const le_own_frame* at,
                        const le_wet_entry* ent, int32_t len, double index,
                        int64_t pos) {
  const le_own_view v =
      le_own_view_of(e, t, l, at->slot, at->own, at->img, LE_SLOT_CLEAN);
  const le_bridge_src src = le_own_source_of(
      ent, &v, LE_SLOT_CLEAN, &e->own_rows[t * LE_OWN_ROWS]);
  const int32_t hop = e->bridge_hop;
  le_bridge_step(&e->bridges[t].lane[l], &src, len, &e->tracks[t].head,
                 (double)e->speed_numer / (double)e->speed_denom, index, pos,
                 at->clock, le_bridge_offset(t, l, hop), hop,
                 e->sample_rate > 0 ? e->sample_rate : 48000);
}

float le_own_mix_clean(le_engine* e, int t, int l, const le_own_frame* at) {
  if (at->bridging != 0) {
    const le_track* tr = &e->tracks[t];
    le_own_step(e, t, l, at,
                at->bridging & LE_BRIDGE_NEW ? tr->src_ent[l] : tr->turn_ent[l],
                at->src_n, at->head_i, at->bridge_pos);
  }
  return le_own_loop(e, t, l, LE_SLOT_CLEAN, at);
}

float le_own_mix_tail(le_engine* e, int t, int l, const le_own_frame* at) {
  /* A Stop's fade-out goes on from the grains the lane stopped on. */
  const int grains = e->bridge_any && e->bridges[t].on && !at->sounding &&
                     at->tail_len <= at->img->len &&
                     le_bridge_continues(&e->bridges[t].lane[l], at->clock);
  if (grains) {
    le_own_step(e, t, l, at, e->tracks[t].src_ent[l], at->tail_len,
                at->tail_at, 0);
  }
  return le_own_fade(e, t, l, LE_SLOT_CLEAN, at, grains);
}

float le_own_heard_clean(const le_engine* e, int t, int l, int p,
                         const le_own_frame* at) {
  return le_own_loop(e, t, l, p, at);
}

float le_own_heard_tail(const le_engine* e, int t, int l, int p,
                        const le_own_frame* at) {
  const le_bridge* b = &e->bridges[t].lane[l];
  return le_own_fade(e, t, l, p, at,
                     e->bridge_any && e->bridges[t].on && !at->sounding &&
                         at->tail_len <= at->img->len && b->live &&
                         b->last_clock == at->clock);
}

void le_own_read(const le_own_view* view, int32_t count, int32_t from,
                 int32_t n, float* out, int32_t stride) {
  struct le_own_row row;
  row.ahead = NULL;
  row.image = 0;
  row.p = 0;
  for (int32_t j = 0; j < n; ++j) {
    float* at = out + (size_t)j * (size_t)stride;
    for (int32_t k = 0; k < count; ++k) {
      at[k] = le_own_sample(&row, &view[k], from + j);
    }
  }
}

int32_t le_slot_frames(const le_engine* e, int32_t ch, int32_t l,
                       int32_t slot) {
  if (slot < 0 || slot >= LE_POOL_SLOTS) return 0;
  const le_lane* ln = &e->tracks[ch].lanes[l];
  if (ln->pool[slot] != NULL) return ln->pool_cap[slot];
  return le_own_alone(e, ch, slot)
             ? le_own_image_of(le_own_at(e, ch, slot))->len
             : 0;
}

int le_slot_heard(const le_engine* e, int32_t ch, int32_t l, int32_t slot) {
  if (le_heard_has(e, ch, l, slot)) return 1;
  return le_own_alone(e, ch, slot) && le_own_heard(le_own_at(e, ch, slot), l);
}

int le_slot_read(const le_engine* e, int32_t ch, int32_t l, int32_t slot,
                 int plane, int32_t from, int32_t n, float* out,
                 int32_t stride) {
  if (from < 0 || n < 0 || n > le_slot_frames(e, ch, l, slot) - from) return 0;
  if (plane >= 0 && !le_slot_heard(e, ch, l, slot)) return 0;
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  const struct le_own_image* img = le_own_needs(own);
  if (img != NULL) {
    const le_own_view v = le_own_view_of(e, ch, l, slot, own, img, plane);
    le_own_read(&v, 1, from, n, out, stride);
    return 1;
  }
  const float* src = plane < 0
                         ? e->tracks[ch].lanes[l].pool[slot]
                         : le_heard_plane(&e->heard[ch][l], plane, slot);
  if (src == NULL) return 0;
  if (stride == 1) {
    memcpy(out, src + from, (size_t)n * sizeof(float));
    return 1;
  }
  for (int32_t j = 0; j < n; ++j) {
    out[(size_t)j * (size_t)stride] = src[from + j];
  }
  return 1;
}

/* ---- the writes (audio thread) ---- */

/* Makes piece [k] of slot [slot]'s buffers from [img], on [lanes] lanes. */
static void le_own_make_piece(le_engine* e, int32_t ch, int32_t slot,
                              int32_t lanes, const struct le_own_image* img,
                              int32_t k) {
  const int32_t from = k << LE_OWN_PIECE_SHIFT;
  const int32_t left = img->len - from;
  const int32_t n = left < LE_OWN_PIECE ? left : LE_OWN_PIECE;
  const float* pcm[LE_MAX_LANES * (1 + LE_HEARD_PLANES)];
  float* out[LE_MAX_LANES * (1 + LE_HEARD_PLANES)];
  int32_t count = 0;
  for (int32_t l = 0; l < lanes; ++l) {
    float* buf[1 + LE_HEARD_PLANES];
    const int have = le_lane_slot_buffers(e, ch, l, slot, buf);
    for (int b = 0; b < have; ++b) {
      pcm[count] = b == 0 ? img->pcm[l] : le_own_plane(img, b - 1, l);
      out[count++] = buf[b] + from;
    }
  }
  struct le_own_row row;
  row.ahead = NULL;
  row.image = 0;
  row.p = 0;
  for (int32_t j = 0; j < n; ++j) {
    float x = 0.0f;
    for (int32_t i = 0; i < count; ++i) {
      if (i == 0 || pcm[i] != pcm[i - 1]) {
        x = pcm[i] != NULL ? le_own_at_row(&row, img, pcm[i], from + j) : 0.0f;
      }
      out[i][j] = x;
    }
  }
}

int32_t le_own_fill(le_engine* e, int32_t ch, int32_t slot, int32_t lanes,
                    int32_t from, int32_t n) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  const struct le_own_image* img = own != NULL ? le_own_image_of(own) : NULL;
  if (img == NULL || own->map == NULL || n <= 0 || from >= img->len) return 0;
  _Atomic uint8_t* const clean =
      atomic_load_explicit(&own->clean, memory_order_acquire);
  const int32_t end = n < img->len - from ? from + n : img->len;
  int32_t made = 0;
  for (int32_t k = from >> LE_OWN_PIECE_SHIFT;
       (k << LE_OWN_PIECE_SHIFT) < end; ++k) {
    _Atomic uint8_t* const marks = &own->map[k >> 3];
    const uint8_t had = atomic_load_explicit(marks, memory_order_relaxed);
    const uint8_t bit = (uint8_t)(1u << (k & 7));
    if (had & bit) {
      if (clean != NULL) {
        const uint8_t was =
            atomic_load_explicit(&clean[k >> 3], memory_order_relaxed);
        if (was & bit) { /* no longer what the image holds */
          atomic_store_explicit(&clean[k >> 3], (uint8_t)(was & ~bit),
                                memory_order_release);
          atomic_fetch_sub_explicit(&own->a_clean, 1, memory_order_release);
        }
      }
      continue;
    }
    le_own_make_piece(e, ch, slot, lanes, img, k);
    atomic_store_explicit(marks, (uint8_t)(had | bit), memory_order_release);
    atomic_fetch_add_explicit(&own->a_made, 1, memory_order_release);
    ++made;
  }
  return made;
}

static inline int32_t le_own_bits(uint8_t marks) {
  int32_t n = 0;
  for (; marks != 0u; marks &= (uint8_t)(marks - 1u)) ++n;
  return n;
}

/* The marks of chunk [c] of an image of [len] frames, all of its pieces
 * made. */
static inline uint8_t le_own_all(int32_t len, int32_t c) {
  const int32_t left = le_own_pieces(len) - (c << 3);
  return left >= 8 ? 0xffu : (uint8_t)((1u << left) - 1u);
}

void le_own_before_copy(le_engine* e, int32_t ch, int32_t lanes, int32_t from,
                        int32_t to, int32_t at, int32_t n) {
  struct le_own_slot* const s = le_own_at(e, ch, from);
  struct le_own_slot* const d = le_own_at(e, ch, to);
  struct le_own_image* const need = s != NULL ? le_own_image_of(s) : NULL;
  struct le_own_image* has = d != NULL ? le_own_image_of(d) : NULL;
  if (need == NULL && has == NULL) return; /* two slots like any other */
  if (d == NULL || (s != NULL && s->map == NULL)) {
    /* Nowhere to mark what is missing, so nothing may be. Every layer posted
     * for a track with an image has the room (le_own_shadow). */
    (void)le_own_fill(e, ch, from, lanes, at, n);
    return;
  }
  const int32_t len = need != NULL ? need->len : has->len;
  _Atomic uint8_t* const s_clean =
      s != NULL ? atomic_load_explicit(&s->clean, memory_order_acquire) : NULL;
  _Atomic uint8_t* const d_clean =
      atomic_load_explicit(&d->clean, memory_order_acquire);
  for (int32_t c = at >> LE_DUB_CHUNK_SHIFT;
       c <= (at + n - 1) >> LE_DUB_CHUNK_SHIFT; ++c) {
    const uint8_t all = le_own_all(len, c);
    uint8_t have =
        need != NULL ? atomic_load_explicit(&s->map[c], memory_order_relaxed)
                     : all;
    if (need != NULL && s_clean != NULL) { /* the image has those */
      have &= (uint8_t)~atomic_load_explicit(&s_clean[c],
                                             memory_order_relaxed);
    }
    const uint8_t had = atomic_load_explicit(&d->map[c], memory_order_relaxed);
    if (have != all && has == NULL) {
      has = le_own_retain(need);
      atomic_store_explicit(&d->img, has, memory_order_release);
    }
    const uint8_t was =
        d_clean != NULL
            ? atomic_load_explicit(&d_clean[c], memory_order_relaxed)
            : 0u;
    if (was != 0u) {
      atomic_store_explicit(&d_clean[c], 0u, memory_order_release);
      atomic_fetch_sub_explicit(&d->a_clean, le_own_bits(was),
                                memory_order_release);
    }
    if (have != had) {
      atomic_store_explicit(&d->map[c], have, memory_order_release);
      atomic_fetch_add_explicit(&d->a_made,
                                le_own_bits(have) - le_own_bits(had),
                                memory_order_release);
    }
  }
}

void le_own_take_in(le_engine* e, int32_t ch, uint32_t id, int32_t from,
                    int32_t n, const float* parts) {
  le_track* t = &e->tracks[ch];
  const int32_t slot = le_live_slot(&t->lanes[0]);
  struct le_own_slot* own = le_own_at(e, ch, slot);
  const struct le_own_image* img = own != NULL ? le_own_image_of(own) : NULL;
  const int32_t lanes = le_lanes_active(t);
  if (img == NULL || img->id != id || own->map == NULL ||
      le_own_unfilled(own) != 0u || img->lanes > lanes) {
    return;
  }
  _Atomic uint8_t* const clean =
      atomic_load_explicit(&own->clean, memory_order_acquire);
  if (clean == NULL) return;
  const float* in[LE_MAX_LANES * (1 + LE_HEARD_PLANES)];
  float* out[LE_MAX_LANES * (1 + LE_HEARD_PLANES)];
  int32_t count = 0;
  for (int32_t l = 0; l < lanes; ++l) {
    const float* pcm = NULL;
    const float* plane[LE_HEARD_PLANES] = {NULL};
    if (img->pcm[l] != NULL) {
      pcm = parts;
      parts += n;
    }
    for (int p = 0; p < LE_HEARD_PLANES; ++p) {
      plane[p] = pcm; /* le_own_plane */
      if (img->plane[p][l] == NULL) continue;
      plane[p] = parts;
      parts += n;
    }
    float* buf[1 + LE_HEARD_PLANES];
    const int have = le_lane_slot_buffers(e, ch, l, slot, buf);
    for (int b = 0; b < have; ++b) {
      in[count] = b == 0 ? pcm : plane[b - 1];
      out[count++] = buf[b];
    }
  }
  const int32_t end = from + n < img->len ? from + n : img->len;
  for (int32_t at = from; at < end; at += LE_DUB_CHUNK) {
    const int32_t c = at >> LE_DUB_CHUNK_SHIFT;
    const uint8_t all = le_own_all(img->len, c);
    const uint8_t had = atomic_load_explicit(&own->map[c], memory_order_relaxed);
    const uint8_t miss = (uint8_t)(all & ~had);
    if (miss == 0u) continue;
    /* The whole chunk at once where nothing of it was made. */
    const int32_t step = had == 0u ? LE_DUB_CHUNK : LE_OWN_PIECE;
    for (int32_t k = 0; k * step < LE_DUB_CHUNK && at + k * step < end; ++k) {
      if (had != 0u && !((miss >> k) & 1u)) continue;
      const int32_t p = at + k * step;
      const size_t bytes =
          (size_t)(end - p < step ? end - p : step) * sizeof(float);
      for (int32_t i = 0; i < count; ++i) {
        if (in[i] != NULL) {
          memcpy(out[i] + p, in[i] + (p - from), bytes);
        } else {
          memset(out[i] + p, 0, bytes);
        }
      }
    }
    const int32_t more = le_own_bits(miss);
    atomic_store_explicit(
        &clean[c],
        (uint8_t)(atomic_load_explicit(&clean[c], memory_order_relaxed) | miss),
        memory_order_release);
    atomic_fetch_add_explicit(&own->a_clean, more, memory_order_release);
    atomic_store_explicit(&own->map[c], all, memory_order_release);
    atomic_fetch_add_explicit(&own->a_made, more, memory_order_release);
  }
}

/* Copies the pieces [marks] names of chunk [c] of lane [ln]'s buffer in slot
 * [slot] into both of [plane]. */
static void le_own_copy_pieces(const le_lane* ln, int32_t slot, int32_t c,
                               uint8_t marks,
                               float* const plane[LE_HEARD_PLANES]) {
  for (int32_t i = 0; marks >> i != 0; ++i) {
    if (!((marks >> i) & 1)) continue;
    const int32_t at = (c << LE_DUB_CHUNK_SHIFT) + (i << LE_OWN_PIECE_SHIFT);
    const int32_t left = ln->pool_cap[slot] - at;
    const int32_t n = left < LE_OWN_PIECE ? left : LE_OWN_PIECE;
    for (int p = 0; p < LE_HEARD_PLANES; ++p) {
      memcpy(plane[p] + at, ln->pool[slot] + at, (size_t)n * sizeof(float));
    }
  }
}

void le_own_attached(le_engine* e, int32_t ch, int32_t slot, int32_t l,
                     float* const plane[LE_HEARD_PLANES]) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL || own->copied[l] == NULL) return;
  for (int32_t c = 0; c < own->chunks; ++c) {
    const uint8_t made =
        atomic_load_explicit(&own->map[c], memory_order_relaxed);
    if (made != own->copied[l][c]) {
      le_own_copy_pieces(&e->tracks[ch].lanes[l], slot, c,
                         (uint8_t)(made & ~own->copied[l][c]), plane);
    }
  }
}

/* ---- the image (control thread, but for le_own_release) ---- */

struct le_own_image* le_own_begin(le_engine* e, int32_t frames, int32_t rate,
                                  int32_t len) {
  const struct le_rate_table* table = le_own_table(e, rate);
  if (table == NULL) return NULL;
  if (e->own_rows == NULL) {
    e->own_rows = (struct le_own_row*)le_rt_alloc_prefaulted(
        (size_t)LE_MAX_TRACKS * LE_OWN_ROWS * sizeof(struct le_own_row));
    if (e->own_rows == NULL) return NULL;
  }
  /* The callback counts references in it: not the heap's (rt_alloc.h). */
  struct le_own_image* img = (struct le_own_image*)le_rt_alloc_prefaulted(
      sizeof(struct le_own_image));
  if (img == NULL) return NULL;
  atomic_init(&img->refs, 1);
  img->id = ++e->own_next_id;
  img->frames = frames;
  img->len = len;
  img->rate = rate;
  img->ahead_places = le_own_ahead_places(len);
  img->table = table;
  return img;
}

int le_own_add(struct le_own_image* img, int32_t l, int heard) {
  const size_t bytes =
      ((size_t)img->frames + (size_t)img->table->taps) * sizeof(float);
  float* part[LE_HEARD_PLANES] = {NULL};
  for (int p = 0; p < (heard ? LE_HEARD_PLANES : 1); ++p) {
    part[p] = (float*)le_rt_alloc(bytes);
    if (part[p] == NULL) {
      while (--p >= 0) le_rt_free(part[p]);
      return 0;
    }
  }
  if (heard) {
    for (int p = 0; p < LE_HEARD_PLANES; ++p) img->plane[p][l] = part[p];
  } else {
    img->pcm[l] = part[0];
    if (l >= img->lanes) img->lanes = l + 1;
  }
  return 1;
}

void le_own_put(struct le_own_image* img, int32_t l, int heard, int32_t at,
                const float* pcm, int32_t n) {
  const int count = heard ? LE_HEARD_PLANES : 1;
  for (int p = 0; p < count; ++p) {
    float* const out = heard ? img->plane[p][l] : img->pcm[l];
    if (count == 1) {
      memcpy(out + at, pcm, (size_t)n * sizeof(float));
    } else {
      for (int32_t j = 0; j < n; ++j) out[at + j] = pcm[count * j + p];
    }
    if (at + n < img->frames) continue;
    /* The first frames again: a loop shorter than them repeats in them. */
    for (int32_t j = 0; j < img->table->taps; ++j) {
      out[(size_t)img->frames + j] = out[j];
    }
  }
}

struct le_own_image* le_own_make(le_engine* e, const le_own_source* src) {
  struct le_own_image* img = le_own_begin(e, src->frames, src->rate, src->len);
  if (img == NULL) return NULL;
  for (int32_t l = 0; l < src->lanes; ++l) {
    for (int heard = 0; heard < 2; ++heard) {
      const float* pcm = heard ? src->heard[l] : src->pcm[l];
      if (pcm == NULL) continue;
      if (!le_own_add(img, l, heard)) {
        le_own_release(img);
        return NULL;
      }
      le_own_put(img, l, heard, 0, pcm, src->frames);
    }
  }
  return img;
}

struct le_own_image* le_own_retain(struct le_own_image* img) {
  atomic_fetch_add_explicit(&img->refs, 1, memory_order_relaxed);
  return img;
}

void le_own_release(struct le_own_image* img) {
  if (img == NULL ||
      atomic_fetch_sub_explicit(&img->refs, 1, memory_order_acq_rel) != 1) {
    return;
  }
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_rt_free(img->pcm[l]);
    for (int p = 0; p < LE_HEARD_PLANES; ++p) le_rt_free(img->plane[p][l]);
  }
  le_rt_free(img);
}

int32_t le_own_parts(const struct le_own_image* img) {
  int32_t n = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    n += img->pcm[l] != NULL;
    for (int p = 0; p < LE_HEARD_PLANES; ++p) n += img->plane[p][l] != NULL;
  }
  return n;
}

void le_own_convert(const struct le_own_image* img, int32_t from, int32_t n,
                    float* out) {
  const float* part[LE_MAX_LANES * (1 + LE_HEARD_PLANES)];
  int32_t count = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (img->pcm[l] != NULL) part[count++] = img->pcm[l];
    for (int p = 0; p < LE_HEARD_PLANES; ++p) {
      if (img->plane[p][l] != NULL) part[count++] = img->plane[p][l];
    }
  }
  struct le_own_row row;
  row.ahead = NULL;
  row.image = 0;
  row.p = 0;
  for (int32_t j = 0; j < n; ++j) {
    const int in = from + j < img->len;
    for (int32_t k = 0; k < count; ++k) {
      out[(size_t)k * (size_t)n + (size_t)j] =
          in ? le_own_at_row(&row, img, part[k], from + j) : 0.0f;
    }
  }
}

void le_own_convert_piece(const struct le_own_image* img, int32_t piece,
                          float* out) {
  const int32_t from = piece << LE_AHEAD_SHIFT;
  struct le_own_row row;
  row.ahead = NULL;
  row.image = 0;
  row.p = 0;
  for (int32_t j = 0; j < LE_AHEAD_FRAMES && from + j < img->len; ++j) {
    for (int32_t l = 0; l < img->lanes; ++l) {
      float* const at = out + (l << LE_AHEAD_SHIFT) + j;
      const float x = img->pcm[l] != NULL
                          ? le_own_at_row(&row, img, img->pcm[l], from + j)
                          : 0.0f;
      *at = x;
      for (int p = 0; p < LE_HEARD_PLANES; ++p) {
        const float* const pcm = img->plane[p][l];
        at[(size_t)(LE_MAX_LANES * (1 + p)) << LE_AHEAD_SHIFT] =
            pcm != NULL ? le_own_at_row(&row, img, pcm, from + j) : x;
      }
    }
  }
}

/* ---- the slot (control thread) ---- */

/* An empty one, all zero. The callback writes in it too. */
static struct le_own_slot* le_own_slot_new(void) {
  return (struct le_own_slot*)le_rt_alloc_prefaulted(
      sizeof(struct le_own_slot));
}

/* Counts [own], with an image now, among the track's and the engine's. */
static void le_own_list(le_engine* e, int32_t ch, struct le_own_slot* own) {
  if (own->listed) return;
  own->listed = 1;
  ++e->own_count[ch];
  atomic_fetch_add_explicit(&e->a_own_images, 1, memory_order_relaxed);
}

/* The heard images of an image alone count with the lanes' planes (a_slots):
 * [d] 1 as a slot becomes one, -1 as it no longer is. */
static void le_own_count_heard(le_engine* e, int32_t ch,
                               const struct le_own_slot* own, int32_t d) {
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (le_own_heard(own, l)) le_heard_slots_add(e, &e->heard[ch][l], d);
  }
}

/* Takes what slot [slot] has of an image off it, for the caller to keep, to
 * retire or to free. */
static struct le_own_slot* le_own_unlink(le_engine* e, int32_t ch,
                                         int32_t slot) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL) return NULL;
  le_own_copy_lost(e, own);
  le_own_ahead_lost(e, ch, le_own_image_of(own));
  atomic_store_explicit(&e->own[ch][slot], NULL, memory_order_release);
  if (own->map == NULL) le_own_count_heard(e, ch, own, -1);
  if (own->listed) {
    --e->own_count[ch];
    atomic_fetch_sub_explicit(&e->a_own_images, 1, memory_order_relaxed);
  }
  return own;
}

int le_own_publish(le_engine* e, int32_t ch, int32_t slot,
                   struct le_own_image* img) {
  struct le_own_slot* own = le_own_slot_new();
  if (own == NULL) return 0;
  le_own_drop(e, ch, slot);
  atomic_init(&own->img, img);
  le_own_count_heard(e, ch, own, 1);
  le_own_list(e, ch, own);
  atomic_store_explicit(&e->own[ch][slot], own, memory_order_release);
  return 1;
}

int le_own_stage(le_engine* e, int32_t ch, int32_t slot, int32_t l, int heard) {
  if (!le_own_add(le_own_image_of(le_own_at(e, ch, slot)), l, heard)) return 0;
  if (heard) le_heard_slots_add(e, &e->heard[ch][l], 1);
  return 1;
}

/* Frees slot [slot]'s buffers on every lane, its heard images' with them. */
static void le_own_free_buffers(le_engine* e, int32_t ch, int32_t slot) {
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_lane* ln = &e->tracks[ch].lanes[l];
    (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
    le_free_audio_buffer(e, ln->pool[slot]);
    ln->pool[slot] = NULL;
    ln->pool_cap[slot] = 0;
  }
}

/* A map for buffers of [frames] frames, nothing marked. */
static _Atomic uint8_t* le_own_map(int32_t frames) {
  return (_Atomic uint8_t*)le_rt_alloc_prefaulted(
      (size_t)le_dub_chunks(frames));
}

int le_own_open(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL || own->map != NULL) return 1;
  const int32_t frames = le_layer_slot_frames(e, le_own_image_of(own)->len);
  _Atomic uint8_t* const map = le_own_map(frames);
  int ok = map != NULL;
  const int32_t lanes = le_lanes_to_prepare(e, ch);
  uint32_t unfilled = 0;
  for (int32_t l = 0; l < lanes && ok; ++l) {
    const int heard = le_own_heard(own, l);
    ok = le_lane_ensure_slot(e, &e->tracks[ch].lanes[l], slot, frames) !=
             LE_SLOT_FAILED &&
         (!heard || le_heard_match(e, ch, l, slot, 1, LE_HEARD_FREE));
    unfilled |= (heard ? 1u | 1u << LE_MAX_LANES : 1u) << l;
  }
  if (!ok) {
    le_own_free_buffers(e, ch, slot);
    le_rt_free((void*)map);
    return 0;
  }
  le_own_count_heard(e, ch, own, -1); /* the planes count now */
  own->dry_heard = 0;
  own->chunks = le_dub_chunks(frames);
  own->map = map;
  own->resident = 0; /* an earlier copy's buffers are gone */
  atomic_store_explicit(&own->a_unfilled, unfilled, memory_order_release);
  return 1;
}

int le_own_shadow(le_engine* e, int32_t ch, int32_t slot, int32_t frames) {
  if (e->own_count[ch] == 0 || le_own_at(e, ch, slot) != NULL) return 1;
  struct le_own_slot* own = le_own_slot_new();
  _Atomic uint8_t* const map = own != NULL ? le_own_map(frames) : NULL;
  if (map == NULL) {
    le_rt_free(own);
    return 0;
  }
  own->map = map;
  own->chunks = le_dub_chunks(frames);
  atomic_store_explicit(&e->own[ch][slot], own, memory_order_release);
  return 1;
}

void le_own_filed(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL) return;
  if (le_own_needs(own) == NULL && !le_own_untouched(own)) {
    le_own_retire(e, le_own_unlink(e, ch, slot));
    return;
  }
  le_own_list(e, ch, own);
  if (!le_own_untouched(own)) return;
  le_own_copy_lost(e, own);
  /* Nothing of it was written, so nothing is lost with the buffers. A heard image
   * the image does not have itself was the clean take. */
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (le_heard_has(e, ch, l, slot) &&
        le_own_image_of(own)->plane[0][l] == NULL) {
      own->dry_heard |= 1u << l;
    }
  }
  le_own_count_heard(e, ch, own, 1); /* before the planes' own go */
  le_own_free_buffers(e, ch, slot);
  le_rt_free((void*)own->map);
  own->map = NULL;
  own->chunks = 0;
  atomic_store_explicit(&own->a_made, 0, memory_order_relaxed);
  le_rt_free((void*)atomic_load_explicit(&own->clean, memory_order_relaxed));
  atomic_store_explicit(&own->clean, NULL, memory_order_relaxed);
  atomic_store_explicit(&own->a_clean, 0, memory_order_relaxed);
  le_own_filled(e, ch, slot); /* no buffer, so none without memory */
}

/* Whether a layer still to be filed needs an image. */
static int le_own_layer_waits(const le_engine* e, int32_t ch) {
  const le_track* t = &e->tracks[ch];
  for (int k = 0; k < t->outstanding_count; ++k) {
    const struct le_own_slot* own = le_own_at(e, ch, t->outstanding_slots[k]);
    if (own != NULL && le_own_image_of(own) != NULL) return 1;
  }
  return 0;
}

void le_own_settle(le_engine* e, int32_t ch) {
  if (e->own_count[ch] == 0) return;
  for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
    const struct le_own_slot* own = le_own_at(e, ch, s);
    /* A copy nothing was written over is still the original. */
    if (own == NULL || !own->listed || le_own_needs(own) != NULL ||
        le_own_untouched(own)) {
      continue;
    }
    /* In this order, for a pass may be running: a slot with all of its pieces
     * gives no layer an image any more, and one it gave before shows here. */
    if (le_own_layer_waits(e, ch)) return;
    le_own_retire(e, le_own_unlink(e, ch, s));
  }
}

/* Frees what le_own_unlink took off a slot, and gives its reference back. */
static void le_own_slot_free(struct le_own_slot* own) {
  if (own == NULL) return;
  le_own_release(le_own_image_of(own));
  le_rt_free((void*)own->map);
  le_rt_free((void*)atomic_load_explicit(&own->clean, memory_order_relaxed));
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) le_rt_free(own->copied[l]);
  le_rt_free(own);
}

void le_own_retire(le_engine* e, struct le_own_slot* own) {
  if (own == NULL) return;
  own->ticket = e->commands_posted + 1;
  own->next_retired = e->own_retired;
  e->own_retired = own;
}

void le_own_drop(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_slot* own = le_own_unlink(e, ch, slot);
  if (!le_hold_take_own(e, ch, slot, own)) le_own_retire(e, own);
}

void le_own_free(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_slot* own = le_own_unlink(e, ch, slot);
  if (!le_hold_take_own(e, ch, slot, own)) le_own_slot_free(own);
}

int64_t le_own_bytes(const struct le_own_image* img) {
  return (int64_t)le_own_parts(img) * ((int64_t)img->frames + img->table->taps) * (int64_t)sizeof(float);
}

uint32_t le_own_buffers(const le_engine* e, int32_t ch, int32_t slot) {
  uint32_t bufs = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (e->tracks[ch].lanes[l].pool[slot] == NULL) continue;
    bufs |= (le_heard_has(e, ch, l, slot) ? 1u | 1u << LE_MAX_LANES : 1u) << l;
  }
  return bufs;
}

int32_t le_own_fill_frames(const le_engine* e, int32_t ch, int32_t slot,
                           int32_t l) {
  const struct le_own_image* img = le_own_image_of(le_own_at(e, ch, slot));
  const int32_t cap = e->tracks[ch].lanes[l].pool_cap[slot];
  const int32_t len = img != NULL ? le_layer_slot_frames(e, img->len) : cap;
  return len < cap ? len : cap;
}

int64_t le_own_unfilled_bytes(const le_engine* e, int32_t ch, int32_t slot) {
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  int64_t frames = 0;
  for (int32_t l = 0; own != NULL && l < LE_MAX_LANES; ++l) {
    frames += (int64_t)le_own_owed_buffers(own, l) *
              le_own_fill_frames(e, ch, slot, l);
  }
  return frames * (int64_t)sizeof(float);
}

void le_own_filled(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL) return;
  own->lent = 0;
  own->giving = 0;
  atomic_store_explicit(&own->a_unfilled, 0u, memory_order_release);
}

void le_own_joined(le_engine* e, int32_t ch, int32_t slot, int32_t l) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL) return;
  own->resident = 0;
  atomic_fetch_or_explicit(&own->a_unfilled, 1u << l, memory_order_release);
}

int le_own_attaching(le_engine* e, int32_t ch, int32_t slot, int32_t l,
                     float* const plane[LE_HEARD_PLANES]) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own->copied[l] == NULL) {
    own->copied[l] = (uint8_t*)le_rt_alloc_prefaulted((size_t)own->chunks);
    if (own->copied[l] == NULL) return 0;
  }
  for (int32_t c = 0; c < own->chunks; ++c) {
    own->copied[l][c] =
        atomic_load_explicit(&own->map[c], memory_order_acquire);
    le_own_copy_pieces(&e->tracks[ch].lanes[l], slot, c, own->copied[l][c],
                       plane);
  }
  return 1;
}

void le_own_detach(le_engine* e, int32_t ch, int32_t slot, int32_t l) {
  struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own == NULL || !((own->dry_heard >> l) & 1u)) return;
  own->dry_heard &= ~(1u << l);
  le_heard_slots_add(e, &e->heard[ch][l], -1);
}

void le_own_collect(le_engine* e, int all) {
  const uint64_t published =
      atomic_load_explicit(&e->a_commands_published, memory_order_acquire);
  struct le_own_slot** at = &e->own_retired;
  while (*at != NULL) {
    struct le_own_slot* own = *at;
    if (!all && own->ticket > published) {
      at = &own->next_retired;
      continue;
    }
    *at = own->next_retired;
    le_own_slot_free(own);
  }
}

void le_own_free_all(le_engine* e) {
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) le_own_drop(e, ch, s);
  }
  le_own_collect(e, 1);
}

void le_own_shutdown(le_engine* e) {
  le_own_free_all(e);
  le_own_copy_shutdown(e); /* the workers may read an image until here */
  le_own_ahead_shutdown(e);
  while (e->rate_tables != NULL) {
    struct le_rate_table* t = e->rate_tables;
    e->rate_tables = t->next;
    le_rt_free(t->row);
    free(t);
  }
  le_rt_free(e->own_rows);
  e->own_rows = NULL;
}
