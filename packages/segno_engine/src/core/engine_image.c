/* engine_image.c — see engine_image.h. */
#include "engine_image.h"

#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <time.h>
#endif

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_memory.h"
#include "engine_own_rate.h"
#include "rt_alloc.h"

_Static_assert(LE_IMAGE_BUFFERS == 1 + LE_HEARD_PLANES,
               "an entry has every buffer of a lane");

/* Held for the copy of a chunk, so it is nearly always free. The writer runs at
 * a low priority and can lose its turn while it has it: waiting sleeps, or it
 * might never get that turn. */
static void le_image_lock(le_staged_layer* y) {
  while (atomic_exchange_explicit(&y->lock, 1, memory_order_acquire) != 0) {
#if defined(_WIN32)
    Sleep(0);
#else
    const struct timespec ts = {0, 20000};
    nanosleep(&ts, NULL);
#endif
  }
}

static void le_image_unlock(le_staged_layer* y) {
  atomic_store_explicit(&y->lock, 0, memory_order_release);
}

/* ---- control thread ---- */

static void le_image_leave_slot(le_engine* e, le_staged_layer* y) {
  if (!y->in_slot) return;
  y->in_slot = 0;
  e->tracks[y->channel].held[y->slot]--;
}

static void le_image_free(le_engine* e, le_staged_layer* y) {
  le_image_leave_slot(e, y);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
      float* buf = (float*)y->buf[l][b];
      const int ours = (y->ours[l] >> b) & 1;
      y->buf[l][b] = NULL;
      /* Retired: the block that runs may still read what was live. */
      if (ours) le_retire_buffer(e, buf);
    }
  }
  if (y->own != NULL) le_own_release(y->own);
  free((void*)y->own_map);
  free(y);
}

/* Points [y] at the audio of its slot. */
static int le_image_look(le_engine* e, le_staged_layer* y) {
  const int32_t ch = y->channel;
  const struct le_own_slot* own = le_own_at(e, ch, y->slot);
  const int untouched = le_own_untouched(own);
  if (untouched || le_own_needs(own) != NULL) {
    struct le_own_image* img = le_own_image_of(own);
    if (img->len < y->frame_count) return 0;
    y->own = le_own_retain(img);
    for (int32_t l = 0; l < y->lane_count; ++l) {
      if (le_slot_heard(e, ch, l, y->slot)) y->heard_mask |= 1u << l;
    }
    if (untouched) return 1; /* nothing changes an image */
    const int32_t chunks = le_dub_chunks(y->frame_count);
    y->own_map = (_Atomic uint8_t*)malloc((size_t)chunks);
    if (y->own_map == NULL) return 0;
    /* The marks first: what they name was there before them. */
    for (int32_t c = 0; c < chunks; ++c) {
      atomic_init(&y->own_map[c],
                  atomic_load_explicit(&own->map[c], memory_order_acquire));
    }
  }
  for (int32_t l = 0; l < y->lane_count; ++l) {
    float* buf[LE_IMAGE_BUFFERS];
    const int have = le_lane_slot_buffers(e, ch, l, y->slot, buf);
    if (y->own == NULL && have > 1) y->heard_mask |= 1u << l;
    const int want = (y->heard_mask >> l) & 1u ? LE_IMAGE_BUFFERS : 1;
    if (have != want ||
        e->tracks[ch].lanes[l].pool_cap[y->slot] < y->frame_count ||
        (have > 1 && e->heard[ch][l].cap[y->slot] < y->frame_count)) {
      return 0;
    }
    for (int b = 0; b < have; ++b) y->buf[l][b] = buf[b];
  }
  y->in_slot = 1;
  e->tracks[ch].held[y->slot]++;
  return 1;
}

le_staged_layer* le_image_new(le_engine* e, int32_t ch, int32_t slot,
                              int32_t frames) {
  le_staged_layer* y = (le_staged_layer*)calloc(1, sizeof(*y));
  if (y == NULL) return NULL;
  y->channel = ch;
  y->slot = slot;
  y->frame_count = frames;
  y->lane_count = le_lanes_active(&e->tracks[ch]);
  y->next = e->perf.images;
  e->perf.images = y;
  if (le_image_look(e, y)) return y;
  le_image_drop(e, y);
  return NULL;
}

void le_image_drop(le_engine* e, le_staged_layer* y) {
  le_staged_layer** at = &e->perf.images;
  while (*at != y) at = &(*at)->next;
  *at = y->next;
  le_image_free(e, y);
}

/* Whether buffer [b] of lane [l] is still the slot's. */
static int le_image_shares(const le_staged_layer* y, int32_t l, int b) {
  return y->buf[l][b] != NULL && !((y->apart[l] >> b) & 1);
}

/* Copies what [y] has still to read of its slot. Returns 0 when the memory
 * cannot be had. The writer goes on meanwhile, in the slot's buffers. */
static int le_image_copy(le_engine* e, le_staged_layer* y) {
  le_image_lock(y);
  const int heard = y->reading_heard;
  const int32_t at = y->at;
  le_image_unlock(y);
  int64_t frames = 0;
  for (int32_t l = 0; l < y->lane_count; ++l) {
    for (int b = heard; b < LE_IMAGE_BUFFERS; ++b) {
      if (le_image_shares(y, l, b)) {
        frames += y->frame_count - ((b > 0) == heard ? at : 0);
      }
    }
  }
  int ok = frames == 0 ||
           le_mem_ask_copy(e, y->channel,
                           frames * (int64_t)sizeof(float)) == LE_OK;
  float* copy[LE_MAX_LANES][LE_IMAGE_BUFFERS] = {{NULL}};
  for (int32_t l = 0; l < y->lane_count; ++l) {
    for (int b = heard; ok && b < LE_IMAGE_BUFFERS; ++b) {
      if (!le_image_shares(y, l, b)) continue;
      const int32_t from = (b > 0) == heard ? at : 0;
      /* A mapping: the part before [from] is never touched, and costs nothing. */
      copy[l][b] = (float*)le_rt_alloc((size_t)y->frame_count * sizeof(float));
      ok = copy[l][b] != NULL;
      if (ok) {
        memcpy(copy[l][b] + from, y->buf[l][b] + from,
               (size_t)(y->frame_count - from) * sizeof(float));
      }
    }
  }
  if (!ok) {
    for (int32_t l = 0; l < y->lane_count; ++l) {
      for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) le_rt_free(copy[l][b]);
    }
    return 0;
  }
  le_image_lock(y);
  for (int32_t l = 0; l < y->lane_count; ++l) {
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
      if (!le_image_shares(y, l, b)) continue;
      y->buf[l][b] = copy[l][b]; /* NULL: the writer is past it */
      if (copy[l][b] != NULL) y->ours[l] |= (uint8_t)(1u << b);
      y->apart[l] |= (uint8_t)(1u << b);
    }
  }
  le_image_unlock(y);
  le_image_leave_slot(e, y);
  return 1;
}

/* The same, and without the memory the image is lost. */
static void le_image_keep(le_engine* e, le_staged_layer* y) {
  if (le_image_copy(e, y)) return;
  le_image_lock(y);
  y->lost = 1;
  le_image_unlock(y);
  le_image_leave_slot(e, y);
  atomic_fetch_add_explicit(&e->a_perf_layer_overruns, 1u,
                            memory_order_relaxed);
}

void le_image_copy_played(le_engine* e, le_staged_layer* y) {
  le_image_keep(e, y);
}

void le_image_before_write(le_engine* e, int32_t ch, int32_t slot) {
  le_track* t = &e->tracks[ch];
  /* With a command on its way another slot may be the live one by then. */
  const int any = slot < 0 && !le_commands_applied(e);
  if (slot < 0) slot = load_i32(&t->lanes[0].a_live);
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (y->in_slot && y->channel == ch && (any || y->slot == slot) &&
        !atomic_load_explicit(&y->done, memory_order_acquire)) {
      le_image_keep(e, y);
    }
  }
}

int le_image_take(le_engine* e, float* buf) {
  int taken = 0;
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    int shares = 0;
    for (int32_t l = 0; l < y->lane_count; ++l) {
      for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
        if (y->buf[l][b] == buf && !((y->ours[l] >> b) & 1)) {
          /* One entry has it, and offers it to the next as it goes. */
          if (!taken) y->ours[l] |= (uint8_t)(1u << b);
          y->apart[l] |= (uint8_t)(1u << b);
          taken = 1;
        }
        shares |= le_image_shares(y, l, b);
      }
    }
    if (!shares) le_image_leave_slot(e, y);
  }
  return taken;
}

int32_t le_image_keeps(const le_engine* e, int32_t ch, int32_t slot) {
  if (slot < 0 || e->tracks[ch].held[slot] == 0) return 0;
  int32_t frames = 0;
  for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (y->in_slot && y->channel == ch && y->slot == slot &&
        y->frame_count > frames) {
      frames = y->frame_count;
    }
  }
  return frames;
}

void le_image_part(le_engine* e, int32_t ch, int32_t slot) {
  if (le_image_keeps(e, ch, slot) == 0) return;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_lane* ln = &e->tracks[ch].lanes[l];
    (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
    le_free_audio_buffer(e, ln->pool[slot]);
    ln->pool[slot] = NULL;
    ln->pool_cap[slot] = 0;
  }
}

int64_t le_image_gives_back(const le_engine* e) {
  int64_t frames = 0;
  for (const le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    for (int32_t l = 0; l < y->lane_count; ++l) {
      for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) {
        if ((y->ours[l] >> b) & 1) frames += y->frame_count;
      }
    }
  }
  return frames * (int64_t)sizeof(float);
}

void le_image_collect(le_engine* e, int all) {
  le_staged_layer** at = &e->perf.images;
  while (*at != NULL) {
    le_staged_layer* y = *at;
    if (!all && !atomic_load_explicit(&y->done, memory_order_acquire)) {
      at = &y->next;
      continue;
    }
    *at = y->next;
    le_image_free(e, y);
  }
}

/* ---- the writer's thread ---- */

int32_t le_image_read(le_staged_layer* y, float* chunk, int32_t* width) {
  le_image_lock(y);
  if (y->at == y->frame_count && !y->reading_heard && y->heard_mask != 0u) {
    y->reading_heard = 1;
    y->at = 0;
  }
  const int heard = y->reading_heard;
  le_own_view view[LE_HEARD_PLANES * LE_MAX_LANES];
  int32_t per = 0;
  for (int32_t l = 0; l < y->lane_count; ++l) {
    if (heard && !((y->heard_mask >> l) & 1u)) continue;
    for (int b = heard; b < (heard ? LE_IMAGE_BUFFERS : 1); ++b) {
      const float* made = y->buf[l][b];
      const float* pcm = NULL;
      if (y->own != NULL) {
        pcm = b == 0 ? y->own->pcm[l] : le_own_plane(y->own, b - 1, l);
      }
      view[per++] = (le_own_view){y->own, pcm, made,
                                  made != NULL ? y->own_map : NULL};
    }
  }
  *width = per;
  int32_t n = y->lost ? -1 : LE_IMAGE_CHUNK_SAMPLES / per;
  if (n > y->frame_count - y->at) n = y->frame_count - y->at;
  if (n > 0 && y->own != NULL) {
    le_own_read(view, per, y->at, n, chunk, per);
  } else if (n > 0) {
    int32_t k = 0;
    for (int32_t i = y->at; i < y->at + n; ++i) {
      for (int32_t v = 0; v < per; ++v) chunk[k++] = view[v].made[i];
    }
  }
  if (n > 0) y->at += n;
  le_image_unlock(y);
  return n;
}
