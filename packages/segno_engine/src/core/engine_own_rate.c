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

float le_own_sample(struct le_own_row* rows, const struct le_own_image* img,
                    const float* pcm, int32_t p) {
  if (pcm == NULL || p < 0 || p >= img->len) return 0.0f;
  return le_own_at_row(&rows[0], img, pcm, p);
}

/* A play head's read keeps a row per position: at half speed two frames in a
 * row read the same pair, and at twice the speed and up a frame reads
 * several. */
static inline float le_own_head_at(struct le_own_row* rows,
                                   const struct le_own_image* img,
                                   const float* pcm, int64_t p) {
  return le_own_at_row(&rows[1 + (p & (LE_OWN_HEAD_ROWS - 1))], img, pcm,
                       (int32_t)p);
}

float le_own_head_read(struct le_own_row* rows, const struct le_own_image* img,
                       const float* pcm, int32_t len, const le_read_head* h,
                       double index) {
  if (pcm == NULL || len <= 0 || len > img->len) return 0.0f;
  /* le_head_sample and le_head_sample_decimated, step for step, over
   * converted frames. */
  int64_t i = (int64_t)index;
  const float frac = (float)(index - (double)i);
  if (i >= len) i -= len;
  if (i < 0) i = 0;
  int32_t n = h->rate >= 2.0 ? (int32_t)h->rate : 1;
  if (n < 2) {
    const float a = le_own_head_at(rows, img, pcm, i);
    if (frac == 0.0f) return a;
    const float b =
        le_own_head_at(rows, img, pcm, i + 1 >= len ? 0 : i + 1);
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
    const float x = le_own_head_at(rows, img, pcm, j);
    s0 += x;
    if (k > 0) s1 += x;
    if (++j >= len) j = 0;
  }
  const float b0 = s0 / (float)n;
  if (frac == 0.0f) return b0;
  s1 += le_own_head_at(rows, img, pcm, j);
  return b0 + frac * (s1 / (float)n - b0);
}

void le_own_gather(const struct le_own_image* img, const float* pcm,
                   int32_t len, int64_t i, int64_t by, int32_t n, float* out) {
  if (pcm == NULL) {
    memset(out, 0, (size_t)n * sizeof(float));
    return;
  }
  const double k = (double)img->frames / (double)img->len;
  for (int32_t j = 0; j < n; ++j) {
    const double x = (double)i * k;
    const int64_t a = (int64_t)x;
    out[j] = pcm[a] + (float)(x - (double)a) * (pcm[a + 1] - pcm[a]);
    i += by;
    if (i >= len) i -= len;
    if (i < 0) i += len;
  }
}

/* What a lane reads under a play head: the source render [ent] (Transpose, a
 * tempo stretch) the track chose for it, or the image's [pcm]. [plane] is
 * LE_SLOT_CLEAN or a side of the heard image, which a render made before
 * there was one has the clean take for. */
static le_bridge_src le_own_source_of(const le_wet_entry* ent,
                                      const struct le_own_image* img,
                                      const float* pcm, int plane,
                                      struct le_own_row* rows) {
  if (ent == NULL) {
    const le_bridge_src own = {pcm, img, rows};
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
             ? le_own_head_read(s->rows, s->own, s->buf, len, h, index)
             : le_head_read_scaled(s->buf, ent->out_len, len, h, index);
}

/* A frame of one lane or plane: the reads mix_tracks_frame and
 * le_heard_lane_wet make of buffers, at the same indexes and gains. */
static float le_own_mix(le_engine* e, int t, int l,
                        const struct le_own_image* img, int plane,
                        const le_own_frame* at) {
  const le_track* tr = &e->tracks[t];
  struct le_own_row* rows = &e->own_rows[t * LE_OWN_ROWS];
  const float* pcm =
      plane < 0 ? img->pcm[l] : le_own_plane(img, plane, l);
  if (at->sounding && at->head_i < 0.0 && at->turn_i < 0.0 && !at->tail) {
    return le_own_sample(rows, img, pcm, at->plain) * at->pg;
  }
  const le_wet_entry* se = tr->src_ent[l];
  const le_wet_entry* oe = at->turn_i >= 0.0 ? tr->turn_ent[l] : NULL;
  const le_bridge_src fresh = le_own_source_of(se, img, pcm, plane, rows);
  const le_bridge_src old = le_own_source_of(oe, img, pcm, plane, rows);
  const le_bridge* b = &e->bridges[t].lane[l];
  const int32_t hop = e->bridge_hop;
  const int32_t phase =
      hop > 0 ? (int32_t)((at->clock + le_bridge_offset(t, l, hop)) &
                          (uint32_t)(hop - 1))
              : 0;
  float x = 0.0f;
  if (at->sounding) {
    if (at->bridging & LE_BRIDGE_NEW) {
      x = le_bridge_read(b, &fresh, at->src_n, phase, hop);
    } else if (at->head_i >= 0.0) {
      x = le_own_source_read(&fresh, se, at->src_n, &tr->head, at->head_i);
    } else {
      x = le_own_sample(rows, img, pcm, at->plain);
    }
    if (at->turn_i >= 0.0) {
      const float y =
          at->bridging & LE_BRIDGE_OLD
              ? le_bridge_read(b, &old, at->src_n, phase, hop)
              : le_own_source_read(&old, oe, at->src_n, &tr->prev_head,
                                   at->turn_i);
      x = x * at->turn_x + y * at->turn_y;
    }
  }
  x *= at->pg;
  if (at->tail && at->tail_len > 0) {
    float y = 0.0f;
    if (!at->sounding && at->tail_len <= img->len && e->bridges[t].on &&
        b->live && b->last_clock == at->clock) {
      y = le_bridge_read(b, &fresh, at->tail_len, phase, hop);
    } else if (!at->tail_head) {
      y = le_own_sample(rows, img, pcm, (int32_t)at->tail_at);
    } else if (at->tail_len <= img->len) {
      y = le_own_source_read(&fresh, se, at->tail_len, &tr->head, at->tail_at);
    }
    x += y * at->tg;
  }
  return x;
}

float le_own_mix_clean(le_engine* e, int t, int l,
                       const struct le_own_image* img, const le_own_frame* at) {
  /* The bridge's grains step over the side it reads, as le_bridge_frame
   * steps them; a Stop's fade-out goes on from the grains it stopped on. */
  le_bridge* b = &e->bridges[t].lane[l];
  const int on_tail = e->bridge_any && e->bridges[t].on && !at->sounding &&
                      at->tail && at->tail_len > 0 &&
                      at->tail_len <= img->len &&
                      le_bridge_continues(b, at->clock);
  if (at->bridging != 0 || on_tail) {
    const le_track* tr = &e->tracks[t];
    const int turned = !on_tail && !(at->bridging & LE_BRIDGE_NEW);
    const le_bridge_src src = le_own_source_of(
        turned ? tr->turn_ent[l] : tr->src_ent[l], img, img->pcm[l],
        LE_SLOT_CLEAN, &e->own_rows[t * LE_OWN_ROWS]);
    const int32_t hop = e->bridge_hop;
    le_bridge_step(b, &src, on_tail ? at->tail_len : at->src_n, &tr->head,
                   (double)e->speed_numer / (double)e->speed_denom,
                   on_tail ? at->tail_at : at->head_i,
                   on_tail ? 0 : at->bridge_pos, at->clock,
                   le_bridge_offset(t, l, hop), hop,
                   e->sample_rate > 0 ? e->sample_rate : 48000);
  }
  return le_own_mix(e, t, l, img, LE_SLOT_CLEAN, at);
}

float le_own_mix_heard(le_engine* e, int t, int l,
                       const struct le_own_image* img, int p,
                       const le_own_frame* at) {
  return le_own_mix(e, t, l, img, p, at);
}

void le_own_read(const struct le_own_image* img, const float* const* pcm,
                 int32_t count, int32_t from, int32_t n, float* out,
                 int32_t stride) {
  struct le_own_row row;
  row.image = 0;
  row.p = 0;
  for (int32_t j = 0; j < n; ++j) {
    float* at = out + (size_t)j * (size_t)stride;
    for (int32_t k = 0; k < count; ++k) {
      at[k] = le_own_sample(&row, img, pcm[k], from + j);
    }
  }
}

int32_t le_slot_frames(const le_engine* e, int32_t ch, int32_t l,
                       int32_t slot) {
  if (slot < 0 || slot >= LE_POOL_SLOTS) return 0;
  const le_lane* ln = &e->tracks[ch].lanes[l];
  if (ln->pool[slot] != NULL) return ln->pool_cap[slot];
  const struct le_own_image* img = le_own_at(e, ch, slot);
  return img != NULL ? img->len : 0;
}

int le_slot_heard(const le_engine* e, int32_t ch, int32_t l, int32_t slot) {
  if (le_heard_has(e, ch, l, slot)) return 1;
  const struct le_own_image* img = le_own_at(e, ch, slot);
  return img != NULL && le_own_heard(img, l);
}

int le_slot_read(const le_engine* e, int32_t ch, int32_t l, int32_t slot,
                 int plane, int32_t from, int32_t n, float* out,
                 int32_t stride) {
  if (from < 0 || n < 0 || n > le_slot_frames(e, ch, l, slot) - from) return 0;
  const float* src = e->tracks[ch].lanes[l].pool[slot];
  if (src != NULL) {
    if (plane >= 0) src = le_heard_plane(&e->heard[ch][l], plane, slot);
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
  const struct le_own_image* img = le_own_at(e, ch, slot);
  if (img == NULL || (plane >= 0 && !le_own_heard(img, l))) return 0;
  const float* pcm =
      plane < 0 ? img->pcm[l] : le_own_plane(img, plane, l);
  le_own_read(img, &pcm, 1, from, n, out, stride);
  return 1;
}

/* ---- the object (control thread, but for le_own_release) ---- */

/* [frames] samples of [in], every [stride]th, and the first [tail] of them
 * again: a loop shorter than the tail repeats in it. */
static float* le_own_copy(const float* in, int32_t frames, int32_t stride,
                          int32_t tail) {
  float* out = (float*)le_rt_alloc(((size_t)frames + (size_t)tail) *
                                   sizeof(float));
  if (out == NULL) return NULL;
  if (stride == 1) {
    memcpy(out, in, (size_t)frames * sizeof(float));
  } else {
    for (int32_t j = 0; j < frames; ++j) {
      out[j] = in[(size_t)j * (size_t)stride];
    }
  }
  for (int32_t j = 0; j < tail; ++j) out[(size_t)frames + j] = out[j];
  return out;
}

struct le_own_image* le_own_make(le_engine* e, const le_own_source* src) {
  const struct le_rate_table* table = le_own_table(e, src->rate);
  if (table == NULL) return NULL;
  if (e->own_rows == NULL) {
    e->own_rows = (struct le_own_row*)le_rt_alloc_prefaulted(
        (size_t)LE_MAX_TRACKS * LE_OWN_ROWS * sizeof(struct le_own_row));
    if (e->own_rows == NULL) return NULL;
  }
  struct le_own_image* img =
      (struct le_own_image*)calloc(1, sizeof(struct le_own_image));
  if (img == NULL) return NULL;
  atomic_init(&img->refs, 1);
  img->id = ++e->own_next_id;
  img->frames = src->frames;
  img->len = src->len;
  img->rate = src->rate;
  img->table = table;
  int ok = 1;
  for (int32_t l = 0; l < src->lanes && ok; ++l) {
    if (src->pcm[l] != NULL) {
      img->pcm[l] = le_own_copy(src->pcm[l], src->frames, 1, table->taps);
      ok = img->pcm[l] != NULL;
    }
    for (int p = 0; p < LE_HEARD_PLANES && ok && src->heard[l] != NULL; ++p) {
      img->plane[p][l] = le_own_copy(src->heard[l] + p, src->frames,
                                     LE_HEARD_PLANES, table->taps);
      ok = img->plane[p][l] != NULL;
    }
  }
  if (!ok) {
    le_own_release(img);
    return NULL;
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
  free(img);
}

void le_own_publish(le_engine* e, int32_t ch, int32_t slot,
                    struct le_own_image* img) {
  le_own_drop(e, ch, slot);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (le_own_heard(img, l)) le_heard_slots_add(e, &e->heard[ch][l], 1);
  }
  ++e->own_count[ch];
  atomic_fetch_add_explicit(&e->a_own_images, 1, memory_order_relaxed);
  atomic_store_explicit(&e->own_image[ch][slot], img, memory_order_release);
}

/* Takes the image off its slot, for the caller to retire or release. */
static struct le_own_image* le_own_take(le_engine* e, int32_t ch,
                                        int32_t slot) {
  if (e->own_count[ch] == 0) return NULL;
  struct le_own_image* img = le_own_at(e, ch, slot);
  if (img == NULL) return NULL;
  atomic_store_explicit(&e->own_image[ch][slot], NULL, memory_order_release);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (le_own_heard(img, l)) le_heard_slots_add(e, &e->heard[ch][l], -1);
  }
  --e->own_count[ch];
  atomic_fetch_sub_explicit(&e->a_own_images, 1, memory_order_relaxed);
  return img;
}

void le_own_free(le_engine* e, int32_t ch, int32_t slot) {
  le_own_release(le_own_take(e, ch, slot));
}

int64_t le_own_bytes(const le_engine* e, int32_t ch, int32_t slot) {
  const struct le_own_image* img = le_own_at(e, ch, slot);
  if (img == NULL) return 0;
  int64_t n = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    n += img->pcm[l] != NULL;
    for (int p = 0; p < LE_HEARD_PLANES; ++p) n += img->plane[p][l] != NULL;
  }
  return n * ((int64_t)img->frames + img->table->taps) * (int64_t)sizeof(float);
}

void le_own_drop(le_engine* e, int32_t ch, int32_t slot) {
  struct le_own_image* img = le_own_take(e, ch, slot);
  if (img == NULL) return;
  img->ticket = e->commands_posted + 1;
  img->next_retired = e->own_retired;
  e->own_retired = img;
}

void le_own_detach(le_engine* e, int32_t ch, int32_t slot, int32_t l) {
  struct le_own_image* img = le_own_at(e, ch, slot);
  if (img == NULL || !le_own_dry_heard(img, l)) return;
  atomic_fetch_and_explicit(&img->a_dry_heard, ~(1u << l),
                            memory_order_relaxed);
  le_heard_slots_add(e, &e->heard[ch][l], -1);
}

int le_own_attach(le_engine* e, int32_t ch, int32_t slot, int32_t l) {
  struct le_own_image* img = le_own_at(e, ch, slot);
  if (img == NULL || le_own_heard(img, l)) return 0;
  atomic_fetch_or_explicit(&img->a_dry_heard, 1u << l, memory_order_relaxed);
  le_heard_slots_add(e, &e->heard[ch][l], 1);
  return 1;
}

void le_own_collect(le_engine* e, int all) {
  const uint64_t published =
      atomic_load_explicit(&e->a_commands_published, memory_order_acquire);
  struct le_own_image** at = &e->own_retired;
  while (*at != NULL) {
    struct le_own_image* img = *at;
    if (!all && img->ticket > published) {
      at = &img->next_retired;
      continue;
    }
    *at = img->next_retired;
    le_own_release(img);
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
  while (e->rate_tables != NULL) {
    struct le_rate_table* t = e->rate_tables;
    e->rate_tables = t->next;
    le_rt_free(t->row);
    free(t);
  }
  le_rt_free(e->own_rows);
  e->own_rows = NULL;
}
