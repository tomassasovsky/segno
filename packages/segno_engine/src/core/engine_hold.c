/* engine_hold.c — see engine_hold.h. */
#include "engine_hold.h"

#include <stdlib.h>
#include <string.h>

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_own_rate.h"
#include "segno_engine_api.h"

#ifdef LE_NATIVE_TESTS
void (*le_test_hold_copied_hook)(le_engine* e) = NULL;
void (*le_test_hold_found_hook)(le_engine* e) = NULL;
#endif

/* The key of what [slot] holds now, or 0 when it is not known. */
static uint32_t le_hold_key_at(le_track* t, int32_t slot) {
  return slot == load_i32(&t->lanes[0].a_live)
             ? atomic_load_explicit(&t->a_src_key, memory_order_acquire)
             : atomic_load_explicit(&t->a_slot_key[slot],
                                    memory_order_relaxed);
}

static int le_hold_is_at(le_track* t, const struct le_hold* h, int32_t slot) {
  const uint32_t key = le_hold_key_at(t, slot);
  return key != 0u &&
         (key == h->key || le_track_unfinished_key(t, key) == h->key);
}

static void le_hold_place(le_engine* e, struct le_hold* h, int32_t slot) {
  le_track* t = &e->tracks[h->ch];
  if (h->slot >= 0) t->held[h->slot]--;
  h->slot = slot;
  if (slot < 0) return;
  t->held[slot]++;
  h->stamp = le_hold_key_at(t, slot);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (h->own[l]) continue;
    memset(h->buf[l], 0, sizeof(h->buf[l]));
    (void)le_lane_slot_buffers(e, h->ch, l, slot, h->buf[l]);
  }
}

/* Whether the image is still where it was last seen. Only le_hold_moved gives it
 * another place: a layer has its key before it is whole. */
static int le_hold_find(le_engine* e, struct le_hold* h) {
  if (h->slot < 0 || !le_hold_is_at(&e->tracks[h->ch], h, h->slot)) return 0;
  le_hold_place(e, h, h->slot);
  return 1;
}

static void le_hold_lose_one(le_engine* e, struct le_hold* h) {
  le_hold_place(e, h, -1);
  h->lost = 1;
  le_own_retire(e, h->marks);
  h->marks = NULL;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    const uint8_t own = h->own[l];
    h->own[l] = 0;
    for (int b = 0; b < LE_HOLD_BUFFERS; ++b) {
      float* buf = h->buf[l][b];
      h->buf[l][b] = NULL;
      /* Retired: the block that runs may still read what was live. */
      if (own & (1u << b)) le_retire_buffer(e, buf);
    }
  }
}

int le_hold_take(le_engine* e, float* buf) {
  if (e->hold_live == 0 || buf == NULL) return 0;
  for (int32_t i = 0; i < e->hold_cap; ++i) {
    struct le_hold* h = &e->holds[i];
    if (h->id == 0 || h->lost || h->slot < 0) continue;
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
      for (int b = 0; b < LE_HOLD_BUFFERS; ++b) {
        if (h->buf[l][b] != buf || (h->own[l] & (1u << b))) continue;
        if (!le_hold_is_at(&e->tracks[h->ch], h, h->slot)) return 0;
        h->own[l] |= (uint8_t)(1u << b);
        return 1;
      }
    }
  }
  return 0;
}

int le_hold_take_own(le_engine* e, int32_t ch, int32_t slot,
                     struct le_own_slot* own) {
  if (e->hold_live == 0 || own == NULL || e->tracks[ch].held[slot] == 0) {
    return 0;
  }
  for (int32_t i = 0; i < e->hold_cap; ++i) {
    struct le_hold* h = &e->holds[i];
    if (h->id == 0 || h->lost || h->ch != ch || h->slot != slot ||
        h->marks != NULL || !le_hold_is_at(&e->tracks[ch], h, slot)) {
      continue;
    }
    le_hold_place(e, h, slot); /* an Undo can have given it buffers since */
    h->marks = own;
    return 1;
  }
  return 0;
}

void le_hold_moved(le_engine* e, int32_t ch, int32_t slot) {
  if (e->hold_live == 0 || slot < 0) return;
  for (int32_t i = 0; i < e->hold_cap; ++i) {
    struct le_hold* h = &e->holds[i];
    if (h->id == 0 || h->lost || h->ch != ch) continue;
    if (le_hold_is_at(&e->tracks[ch], h, slot)) le_hold_place(e, h, slot);
  }
}

int le_hold_keeps(const le_engine* e, int32_t ch, int32_t slot) {
  if (e->hold_live == 0 || e->tracks[ch].held[slot] == 0) return 0;
  for (int32_t i = 0; i < e->hold_cap; ++i) {
    const struct le_hold* h = &e->holds[i];
    if (h->id != 0 && h->ch == ch && h->slot == slot && h->loop) return 1;
  }
  return 0;
}

void le_hold_lose(le_engine* e, int32_t ch, int32_t slot) {
  if (e->hold_live == 0 || e->tracks[ch].held[slot] == 0) return;
  for (int32_t i = 0; i < e->hold_cap; ++i) {
    struct le_hold* h = &e->holds[i];
    if (h->id != 0 && h->ch == ch && h->slot == slot && !h->loop) {
      le_hold_lose_one(e, h);
    }
  }
}

int le_hold_give_up(le_engine* e) {
  int any = 0;
  for (int32_t i = 0; e->hold_live > 0 && i < e->hold_cap; ++i) {
    struct le_hold* h = &e->holds[i];
    if (h->id == 0 || h->lost || h->loop) continue;
    int own = h->marks != NULL;
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) own |= h->own[l];
    if (!own) continue;
    le_hold_lose_one(e, h);
    any = 1;
  }
  return any;
}

void le_hold_drop_all(le_engine* e) {
  for (int32_t i = 0; i < e->hold_cap; ++i) {
    if (e->holds[i].id != 0 && !e->holds[i].lost) {
      le_hold_lose_one(e, &e->holds[i]);
    }
  }
}

static struct le_hold* le_hold_of(le_engine* e, int32_t id) {
  for (int32_t i = 0; id > 0 && i < e->hold_cap; ++i) {
    if (e->holds[i].id == id) return &e->holds[i];
  }
  return NULL;
}

/* The image asked for has another key by now, or none yet: an overdub starts or
 * ends at this moment. With the device stopped nothing does. */
static int32_t le_hold_changed(const le_engine* e) {
  return atomic_load_explicit(&e->a_running, memory_order_acquire)
             ? LE_ERR_NOT_READY
             : LE_ERR_INVALID;
}

int32_t le_engine_hold_image(le_engine* engine, int32_t channel,
                             int32_t ordinal) {
  if (engine == NULL || channel < 0 || channel >= engine->track_count ||
      ordinal < 0 || ordinal >= LE_POOL_SLOTS) {
    return LE_ERR_INVALID;
  }
  le_track* t = &engine->tracks[channel];
  uint32_t keys[LE_POOL_SLOTS];
  const int32_t n =
      le_engine_export_image_keys(engine, channel, keys, LE_POOL_SLOTS);
  if (n < 0) return n;
  if (ordinal >= n) return LE_ERR_INVALID;
  if (keys[ordinal] == 0u) return le_hold_changed(engine);
  const int32_t len =
      le_engine_export_layer(engine, channel, 0, ordinal, NULL, 0);
  if (len < 0) return len;
  for (int32_t i = 0; i < engine->hold_cap; ++i) {
    struct le_hold* h = &engine->holds[i];
    if (h->id == 0 || h->lost || h->ch != channel || h->key != keys[ordinal]) {
      continue;
    }
    if (h->slot >= 0 && h->slot == load_i32(&t->lanes[0].a_live)) h->loop = 1;
    h->refs++;
    return h->id;
  }
  int32_t at = 0;
  while (at < engine->hold_cap && engine->holds[at].id != 0) ++at;
  if (at == engine->hold_cap) {
    const int32_t cap = engine->hold_cap > 0 ? 2 * engine->hold_cap : 16;
    struct le_hold* more = (struct le_hold*)realloc(
        engine->holds, (size_t)cap * sizeof(struct le_hold));
    if (more == NULL) return LE_ERR_CAPACITY;
    memset(more + engine->hold_cap, 0,
           (size_t)(cap - engine->hold_cap) * sizeof(struct le_hold));
    engine->holds = more;
    engine->hold_cap = cap;
  }
  struct le_hold* h = &engine->holds[at];
  memset(h, 0, sizeof(*h));
  h->ch = channel;
  h->slot = -1;
  h->len = len;
  h->key = keys[ordinal];
  for (int32_t s = 0; s < LE_POOL_SLOTS && h->slot < 0; ++s) {
    /* Settled, no layer is on its way: the key is in one slot. */
    if (le_slot_frames(engine, channel, 0, s) > 0 && le_hold_is_at(t, h, s)) {
      le_hold_place(engine, h, s);
    }
  }
  if (h->slot < 0) return le_hold_changed(engine);
  h->loop = h->slot == load_i32(&t->lanes[0].a_live);
  h->id = ++engine->hold_next;
  h->refs = 1;
  engine->hold_live++;
  return h->id;
}

/* Whether the callback may still file the image a hold looks for: a pass that
 * overwrites it is under way, or its report waits. Never with the device
 * stopped: nothing would come. */
static int le_hold_in_motion(le_engine* e, int32_t ch) {
  if (!atomic_load_explicit(&e->a_running, memory_order_acquire)) return 0;
  le_track* t = &e->tracks[ch];
  return load_i32(&t->a_state) == LE_TRACK_OVERDUBBING ||
         load_i32(&t->a_layer_in_flight) ||
         e->commands_posted > atomic_load_explicit(&e->a_commands_published,
                                                   memory_order_acquire) ||
         atomic_load_explicit(&e->evt_ring.tail, memory_order_acquire) !=
             atomic_load_explicit(&e->evt_ring.head, memory_order_relaxed);
}

int32_t le_engine_hold_read(le_engine* engine, int32_t hold, int32_t lane,
                            int32_t heard, int32_t offset, int32_t frames,
                            float* out, uint32_t* stamp) {
  if (engine == NULL || (out == NULL && frames > 0) || stamp == NULL ||
      lane < 0 || lane >= LE_MAX_LANES || offset < 0 || frames < 0) {
    return LE_ERR_INVALID;
  }
  struct le_hold* h = le_hold_of(engine, hold);
  if (h == NULL) return LE_ERR_INVALID;
  if (h->lost) return LE_ERR_NOT_FOUND;
  le_track* t = &engine->tracks[h->ch];
  if (heard && (h->own[lane] & 1u) && h->buf[lane][1] == NULL) return 0;
  const uint8_t want = heard ? 6u : 1u;
  const int own = (h->own[lane] & want) == want ||
                  (h->marks != NULL && h->marks->map == NULL);
  const uint32_t rev = le_engine_track_audio_rev(engine, h->ch);
  if (!own && !le_hold_find(engine, h)) {
    if (le_hold_in_motion(engine, h->ch)) return LE_ERR_NOT_READY;
    le_hold_lose_one(engine, h);
    return LE_ERR_NOT_FOUND;
  }
  if (offset >= h->len) return 0;
  const int32_t n = frames < h->len - offset ? frames : h->len - offset;
  float* const* buf = h->buf[lane];
  const struct le_own_slot* marks =
      h->marks != NULL || own ? h->marks
                              : le_own_at(engine, h->ch, h->slot);
  const int alone = marks != NULL && marks->map == NULL;
  if (alone ? heard && !le_own_heard(marks, lane)
            : buf[heard ? 1 : 0] == NULL) {
    return 0;
  }
  if (!own && le_slot_frames(engine, h->ch, lane, h->slot) < h->len) {
    return LE_ERR_INVALID;
  }
  *stamp = h->stamp;
  if (frames == 0) return h->len; /* the size query */
  const struct le_own_image* img = le_own_needs(marks);
  if (img != NULL) { /* what the buffers lack of it comes from the image */
    const int32_t count = heard ? LE_HEARD_PLANES : 1;
    le_own_view v[LE_HEARD_PLANES];
    for (int p = 0; p < count; ++p) {
      v[p] = le_own_look(marks, img, lane, heard ? p : LE_SLOT_CLEAN,
                         alone ? NULL : buf[heard ? 1 + p : 0]);
    }
    le_own_read(v, count, offset, n, out, count);
  } else if (heard) {
    for (int32_t f = 0; f < n; ++f) {
      out[2 * f] = buf[1][offset + f];
      out[2 * f + 1] = buf[2][offset + f];
    }
  } else {
    memcpy(out, buf[0] + offset, (size_t)n * sizeof(float));
  }
#ifdef LE_NATIVE_TESTS
  if (le_test_hold_copied_hook != NULL) le_test_hold_copied_hook(engine);
#endif
  /* The live slot can have been written while it was copied: an overdub raises
   * the revision, and then changes the key, before its first write. Both are
   * asked: the revision read above can be the new one, with the key still to
   * change. */
  atomic_thread_fence(memory_order_acquire);
  if (!own && h->slot == load_i32(&t->lanes[0].a_live) &&
      (le_engine_track_audio_rev(engine, h->ch) != rev ||
       !le_hold_is_at(t, h, h->slot))) {
    return LE_ERR_NOT_READY;
  }
  return n;
}

/* The image at a rate of its own that [h] holds and nothing was written over, in
 * [img], and what the slot has of it in [marks]; NULL for any other. */
static int32_t le_hold_original(le_engine* e, struct le_hold* h,
                                const struct le_own_slot** marks,
                                const struct le_own_image** img) {
  *img = NULL;
  if (h->lost) return LE_ERR_NOT_FOUND;
  *marks = h->marks;
  if (h->marks == NULL) {
    if (h->own[0] != 0) return LE_OK; /* the slot let go of its image before */
    if (!le_hold_find(e, h)) {
      if (le_hold_in_motion(e, h->ch)) return LE_ERR_NOT_READY;
      le_hold_lose_one(e, h);
      return LE_ERR_NOT_FOUND;
    }
    *marks = le_own_at(e, h->ch, h->slot);
  }
#ifdef LE_NATIVE_TESTS
  if (le_test_hold_found_hook != NULL) le_test_hold_found_hook(e);
#endif
  if (le_own_untouched(*marks)) {
    *img = le_own_image_of(*marks);
    return LE_OK;
  }
  /* A pass that began just now changes the key before it writes: then what was
   * written is not the held image's, which is on its way to a layer. */
  atomic_thread_fence(memory_order_acquire);
  return h->marks != NULL || le_hold_is_at(&e->tracks[h->ch], h, h->slot)
             ? LE_OK
             : LE_ERR_NOT_READY;
}

int32_t le_engine_hold_recorded(le_engine* engine, int32_t hold,
                                int32_t* rate) {
  if (engine == NULL || rate == NULL) return LE_ERR_INVALID;
  struct le_hold* h = le_hold_of(engine, hold);
  if (h == NULL) return LE_ERR_INVALID;
  const struct le_own_slot* marks;
  const struct le_own_image* img;
  const int32_t rc = le_hold_original(engine, h, &marks, &img);
  if (rc != LE_OK || img == NULL) return rc;
  *rate = img->rate;
  return img->frames;
}

int32_t le_engine_hold_read_recorded(le_engine* engine, int32_t hold,
                                     int32_t lane, int32_t heard,
                                     int32_t offset, int32_t frames,
                                     float* out, uint32_t* stamp) {
  if (engine == NULL || (out == NULL && frames > 0) || stamp == NULL ||
      lane < 0 || lane >= LE_MAX_LANES || offset < 0 || frames < 0) {
    return LE_ERR_INVALID;
  }
  struct le_hold* h = le_hold_of(engine, hold);
  if (h == NULL) return LE_ERR_INVALID;
  const struct le_own_slot* marks;
  const struct le_own_image* img;
  const int32_t rc = le_hold_original(engine, h, &marks, &img);
  if (rc != LE_OK) return rc;
  if (img == NULL) return LE_ERR_NOT_FOUND;
  *stamp = h->stamp;
  /* The planes of a take recorded without any that got them since are in the
   * buffers alone (le_engine_heard_attach): the clean take on both sides. */
  const int has = !heard || le_own_heard(marks, lane) ||
                  (marks->map != NULL && h->buf[lane][1] != NULL);
  if (offset >= img->frames || !has) return 0;
  if (frames == 0) return img->frames;
  const int32_t n =
      frames < img->frames - offset ? frames : img->frames - offset;
  /* Nothing changes an image, so no block can be writing what is read. */
  const int count = heard ? LE_HEARD_PLANES : 1;
  for (int p = 0; p < count; ++p) {
    const float* pcm = heard ? le_own_plane(img, p, lane) : img->pcm[lane];
    for (int32_t f = 0; f < n; ++f) {
      out[count * f + p] = pcm != NULL ? pcm[offset + f] : 0.0f;
    }
  }
  return n;
}

int32_t le_engine_hold_release(le_engine* engine, int32_t hold) {
  if (engine == NULL) return LE_ERR_INVALID;
  struct le_hold* h = le_hold_of(engine, hold);
  if (h == NULL) return LE_ERR_INVALID;
  if (--h->refs > 0) return LE_OK;
  if (!h->lost) le_hold_lose_one(engine, h);
  h->id = 0;
  engine->hold_live--;
  return LE_OK;
}
