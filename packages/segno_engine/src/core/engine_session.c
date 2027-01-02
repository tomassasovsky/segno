/*
 * engine_session.c — session persistence (export / import / commit).
 *
 * THREAD OWNERSHIP: control thread. Export reads, and import fills, a lane's loop
 * buffer directly — safe because both target a track the audio thread is not
 * recording (export when not capturing; import only into an EMPTY track, whose
 * buffers the audio thread does not touch). Commit is the one ring-posted step
 * (le_push), so the audio thread establishes the master and starts the imported
 * tracks in lockstep. Split out of engine.c (S1).
 *
 * Lane buffers are mono (one sample per frame), so a stem is just the loop
 * samples; routing to channels is a playback concern, not stored. Export/import
 * address any lane: le_engine_export_track / le_engine_import_track are the
 * lane-0 conveniences over the _lane variants. Per-overdub-layer export/import
 * (undo/redo persistence) is a later revision.
 */
#include <stdint.h>
#include <string.h>

#include "engine_core.h"     /* le_push */
#include "engine_heard.h"    /* the heard image (#1713) */
#include "engine_image.h"
#include "engine_own_rate.h" /* images at a rate of their own (SEG-288) */
#include "engine_private.h"  /* le_engine, le_track, le_lane, load/store_i32 */
#include "rt_alloc.h"        /* le_rt_alloc: the imported live slot */
#include "segno_engine_api.h"

/* Sole control producer reserves room before changing imported material.
 * The consumer can only free slots between this check and the final push. */
static int le_import_fade_room(le_engine* e) {
  const size_t tail = atomic_load_explicit(&e->ring.tail, memory_order_relaxed);
  const size_t head = atomic_load_explicit(&e->ring.head, memory_order_acquire);
  return tail - head < e->ring.capacity - 1;
}

int32_t le_engine_export_track(le_engine* engine, int32_t channel, float* out,
                               int32_t max_frames) {
  if (engine == NULL || out == NULL) return 0;
  if (channel < 0 || channel >= engine->track_count) return 0;
  if (max_frames <= 0) return 0;
  le_lane* ln = &engine->tracks[channel].lanes[0];
  int32_t n = load_i32(&ln->a_len);
  if (n > max_frames) n = max_frames;
  if (n <= 0) return 0;
  const int live = load_i32(&ln->a_live);
  return le_slot_read(engine, channel, 0, live, LE_SLOT_CLEAN, 0, n, out, 1)
             ? n
             : 0;
}

int32_t le_engine_export_track_lane(le_engine* engine, int32_t channel,
                                    int32_t lane, float* out,
                                    int32_t max_frames) {
  if (engine == NULL || out == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (max_frames <= 0) return LE_ERR_INVALID;
  le_lane* ln = &engine->tracks[channel].lanes[lane];
  int32_t n = load_i32(&ln->a_len);
  if (n > max_frames) n = max_frames;
  if (n <= 0) return 0;
  const int live = load_i32(&ln->a_live);
  if (!le_slot_read(engine, channel, lane, live, LE_SLOT_CLEAN, 0, n, out, 1)) {
    return 0;
  }
  return n;
}

static void le_import_mark(le_heard* h, int32_t ordinal, int whole) {
  const uint32_t bit = 1u << (ordinal % 32);
  if (whole) {
    h->import_whole[ordinal / 32] |= bit;
  } else {
    h->import_whole[ordinal / 32] &= ~bit;
  }
}

static int le_import_has(const le_heard* h, int32_t ordinal) {
  return (h->import_whole[ordinal / 32] >> (ordinal % 32)) & 1u;
}

/* [lane] takes no more audio of the image that was staged last. */
static void le_import_close(le_heard* h) {
  h->import_ordinal = -1;
  h->import_left[0] = 0;
  h->import_left[1] = 0;
}

/* Whether the image before [ordinal] still waits for audio. At ordinal 0 the
 * lane starts over, so nothing does. */
static int le_import_waits(const le_heard* h, int32_t ordinal) {
  return ordinal > 0 && h->import_ordinal != ordinal &&
         (h->import_left[0] != 0 || h->import_left[1] != 0);
}

void le_import_end(le_engine* engine, int32_t channel) {
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_heard* h = &engine->heard[channel][l];
    le_import_close(h);
    memset(h->import_whole, 0, sizeof(h->import_whole));
  }
}

int32_t le_engine_import_track_lane(le_engine* engine, int32_t channel,
                                    int32_t lane, const float* pcm,
                                    int32_t frames) {
  if (engine == NULL || pcm == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (frames <= 0) return LE_ERR_INVALID;
  /* A queued shrink still owns its old buffers until the callback finishes
   * the complete block. EMPTY alone cannot release that lifetime. */
  if (engine->lane_growth_command > atomic_load_explicit(
        &engine->a_commands_published, memory_order_acquire)) return LE_ERR_INVALID;
  le_track* t = &engine->tracks[channel];
  /* An attach in flight may still install into this lane's live slot. */
  if (le_heard_attach_pending(engine, channel)) return LE_ERR_NOT_READY;
  /* Importing targets an empty track: its buffers are not read by the audio
   * thread, so the control thread can fill any lane directly. An undone-to-empty
   * track qualifies, but its redo stack must go first — the live buffer being
   * overwritten IS the redo-top snapshot, so advertising canRedo afterwards
   * would resurrect the imported content, not the undone take. */
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY) return LE_ERR_INVALID;
  /* A posted-but-unapplied state flip (undo-to-empty / redo-from-empty /
   * clear) makes the raw EMPTY reading unreliable — reject rather than race
   * the command; session loads retry trivially. */
  if (t->state_cmds_posted >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
    return LE_ERR_INVALID;
  }
  /* A Bounce in flight (#1202) names this track's slots until the drain
   * files it (see le_bounce_busy); session loads retry. */
  if (t->bounce_inflight) return LE_ERR_INVALID;
  /* Reject (rather than silently truncate) a stem that exceeds the buffer cap,
   * so a corrupted/foreign loop fails loudly instead of loading clipped. */
  if (frames > engine->max_loop_frames) return LE_ERR_INVALID;
  if (lane == 0 && !le_import_fade_room(engine)) return LE_ERR_NOT_READY;
  /* Lane 0 is the primary import: it resets the track's redo/empty accounting
   * (a fresh session take has no undo history). Additional lanes only fill
   * their own buffer — they share the track's one undo span, so they must not
   * touch its stacks. Growing lane_count activates the imported lane for
   * playback after commit; a newly activated lane defaults to its standard
   * record route (input == lane index) but is NEVER reset for lane 0, whose
   * buffer/config we are filling here. */
  if (lane == 0) {
    store_i32(&t->a_import_span, 0); /* a new take: no span until told */
    store_i32(&t->a_import_anchor, 0); /* nor an anchor (#854) */
    t->redo_count = 0;
    t->empty_len = 0;
    store_i32(&t->a_redo_depth, 0);
    t->start_iter = 0;
  }
  if (lane >= le_lanes_active(t)) {
    for (int32_t l = le_lanes_active(t); l <= lane; ++l) {
      le_lane_reset(&t->lanes[l], l);
    }
    atomic_store_explicit(&t->lane_count, lane + 1, memory_order_release);
    /* The lanes the track mixes from here (#1824, events.log 17). */
    le_plog_push_ctrl(engine, (le_command){.code = LE_CMD_SET_LANE_COUNT,
                                           .lanei = {channel, 0, lane + 1}});
  }
  le_lane* ln = &t->lanes[lane];
  const int live = load_i32(&ln->a_live);
  /* The import target must hold the full cap (a later capture over it can
   * grow to max_loop_frames) with zeros past the take; undo may have left a
   * quantized snapshot slot live. A fresh mapping gives both: its tail is the
   * kernel's zero pages, never touched, where a memset of [span, cap)
   * faulted in and locked the whole cap (#900). The old buffer is retired,
   * not unmapped (le_retire_buffer). Track is EMPTY. */
  const size_t span = (size_t)frames;
  float* fresh = (float*)le_rt_alloc((size_t)engine->max_loop_frames *
                                     sizeof(float));
  if (fresh == NULL) return LE_ERR_INVALID;
  /* #1143: the live slot's PCM changes under a possibly staged identity. */
  le_forget_slot_images(engine, channel);
  le_own_drop(engine, channel, live);
  memcpy(fresh, pcm, span * sizeof(float));
  le_retire_buffer(engine, ln->pool[live]);
  ln->pool[live] = fresh;
  ln->pool_cap[live] = engine->max_loop_frames;
  /* An imported take has no heard image (#1713): it plays clean. */
  (void)le_heard_match(engine, channel, lane, live, 0, LE_HEARD_RETIRE);
  le_import_close(&engine->heard[channel][lane]);
  le_import_mark(&engine->heard[channel][lane], live, 1);
  store_i32(&ln->a_len, frames);
  /* #595: imported content IS captured audio — the recoverable flag rides the
   * session round-trip (export only ever covers lanes that recorded, so this
   * is the load half of that round-trip). Keeps the trailing trim off the
   * lane if it is later un-routed. */
  store_i32(&ln->a_recoverable, 1);
  le_audio_rev_bump(t); /* [R1] session load: imported content replaces all */
  le_track_forget_slot_keys(t);
  if (lane == 0) (void)le_push(engine, LE_CMD_RESET_TRANSFORMS, channel, 0);
  return LE_OK;
}

int32_t le_engine_import_track(le_engine* engine, int32_t channel,
                               const float* pcm, int32_t frames) {
  return le_engine_import_track_lane(engine, channel, 0, pcm, frames);
}

/* The span is published only: the callback adopts it at the commit, which
 * is the one place an EMPTY track's span becomes the one it plays over. */
int32_t le_engine_import_span(le_engine* engine, int32_t channel,
                              int32_t span_frames) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (span_frames < 0 || span_frames > engine->max_loop_frames) {
    return LE_ERR_INVALID;
  }
  le_track* t = &engine->tracks[channel];
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
      load_i32(&t->lanes[0].a_len) <= 0) {
    return LE_ERR_INVALID;
  }
  store_i32(&t->a_import_span, span_frames);
  return LE_OK;
}

/* Published only, like the span: the commit reduces it by the multiple it
 * parks the take at and places the take there. */
int32_t le_engine_import_anchor(le_engine* engine, int32_t channel,
                                int32_t anchor_lap) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (anchor_lap < 0) return LE_ERR_INVALID;
  le_track* t = &engine->tracks[channel];
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
      load_i32(&t->lanes[0].a_len) <= 0) {
    return LE_ERR_INVALID;
  }
  store_i32(&t->a_import_anchor, anchor_lap);
  return LE_OK;
}

/* Maps an export ordinal (0 = oldest undo layer ... undo_count = live ...
 * then the redo images) to the pool slot that holds it. The linear timeline
 * is undo_stack[0..undo_count) then a_live then the redo stack read
 * newest-adjacent-first (redo_stack[redo_count-1] is the layer immediately
 * above live — see le_undo_swap in engine_commands.c). Image-bearing entries
 * only: a redo-side PEEL marker (slot -1, #1164) holds no image and is skipped,
 * so an ordinal never tears on one. Returns -1 for an ordinal past the end.
 *
 * *len is that image's own length (#1168): a LENGTH entry names the length of
 * its image, and every image on the same stack between it and live (through
 * the next LENGTH entry) was made at that length, so the nearest LENGTH entry
 * at or nearer live than the image decides; none means the live length. */
static int32_t le_hist_len_at(const le_hist_entry* stack, int32_t count,
                              int32_t i, int32_t live_len) {
  for (int32_t j = i; j < count; ++j) {
    if (stack[j].kind == LE_HIST_LENGTH) return stack[j].len;
  }
  return live_len;
}

/* Whether a Session leaves [entry] out (le_export_window). */
static int le_hist_unsaved(const le_hist_entry* entry) {
  return entry->kind == LE_HIST_BOUNCE ||
         (entry->kind == LE_HIST_LENGTH && entry->retempo);
}

/* The part of a track's history a Session can carry (#1202). A Bounce is
 * never saved: on the Undo side the export starts above the newest BOUNCE
 * entry (the bounced take is the saved base), and on the Redo side it stops
 * at the first BOUNCE or grouped entry (a group must not come back as a lone
 * Redo). A snapped close's entry (SEG-226, SEG-321) ends both sides the same
 * way: loaded, it would be refused, as its length is off the beat, and bar
 * the way to every entry beneath it. *undo_from is the first exported undo index; *redo_floor the lowest
 * exported redo index (the redo stack exports from redo_count - 1 down). */
static void le_export_window(const le_track* t, int32_t* undo_from,
                             int32_t* redo_floor) {
  *undo_from = 0;
  for (int32_t i = t->undo_count - 1; i >= 0; --i) {
    if (le_hist_unsaved(&t->undo_stack[i])) {
      *undo_from = i + 1;
      break;
    }
  }
  *redo_floor = 0;
  for (int32_t k = t->redo_count - 1; k >= 0; --k) {
    if (le_hist_unsaved(&t->redo_stack[k]) ||
        t->redo_stack[k].group_id != 0) {
      *redo_floor = k + 1;
      break;
    }
  }
}

static int32_t le_layer_slot_for_ordinal(const le_track* t, int32_t ordinal,
                                          int32_t live, int32_t live_len,
                                          int32_t* len) {
  int32_t undo_from, redo_floor;
  le_export_window(t, &undo_from, &redo_floor);
  const int32_t undo_c = t->undo_count - undo_from;
  *len = live_len;
  if (ordinal < undo_c) {
    *len = le_hist_len_at(t->undo_stack, t->undo_count, undo_from + ordinal,
                          live_len);
    return t->undo_stack[undo_from + ordinal].slot;
  }
  if (ordinal == undo_c) return live;
  int32_t j = ordinal - undo_c - 1; /* 0-based into the post-live images */
  for (int32_t k = t->redo_count - 1; k >= redo_floor; --k) {
    if (t->redo_stack[k].slot < 0) continue;
    if (j-- == 0) {
      *len = le_hist_len_at(t->redo_stack, t->redo_count, k, live_len);
      return t->redo_stack[k].slot;
    }
  }
  return -1;
}

int32_t le_engine_export_history(le_engine* engine, int32_t channel,
                                 int32_t* kinds, int32_t* skipped,
                                 int32_t* starts, int32_t max,
                                 int32_t* undo_count) {
  if (engine == NULL || kinds == NULL || skipped == NULL || starts == NULL ||
      undo_count == NULL || max < 0) {
    return LE_ERR_INVALID;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  const le_track* t = &engine->tracks[channel];
  /* The raw stack split, read with the entries: the published a_undo_depth is
   * gated (0 while a content-giving command is in flight, until the next
   * drain republishes it), so a caller that split these entries by it could
   * misread the live image's ordinal (#1164 review finding 1). */
  int32_t undo_from, redo_floor;
  le_export_window(t, &undo_from, &redo_floor);
  *undo_count = t->undo_count - undo_from;
  int32_t n = 0;
  for (int32_t i = undo_from; i < t->undo_count; ++i, ++n) {
    if (n >= max) continue;
    kinds[n] = t->undo_stack[i].kind;
    skipped[n] = t->undo_stack[i].skipped;
    starts[n] = t->undo_stack[i].start;
  }
  for (int32_t k = t->redo_count - 1; k >= redo_floor; --k, ++n) {
    if (n >= max) continue;
    kinds[n] = t->redo_stack[k].kind;
    skipped[n] = t->redo_stack[k].skipped;
    starts[n] = t->redo_stack[k].start;
  }
  return n;
}

int32_t le_engine_export_image_keys(le_engine* engine, int32_t channel,
                                    uint32_t* keys, int32_t max) {
  if (engine == NULL || (keys == NULL && max > 0) || max < 0) {
    return LE_ERR_INVALID;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  le_track* t = &engine->tracks[channel];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  int32_t n = 0;
  for (;; ++n) {
    int32_t len;
    const int32_t slot = le_layer_slot_for_ordinal(t, n, live, 0, &len);
    if (slot < 0) return n;
    if (n >= max) continue;
    if (slot == live) {
      keys[n] = le_track_unfinished_key(
          t, atomic_load_explicit(&t->a_src_key, memory_order_acquire));
      continue;
    }
    uint32_t key =
        atomic_load_explicit(&t->a_slot_key[slot], memory_order_relaxed);
    if (key == 0u) {
      /* An image that never sounded settled (a later pass's pre-image, an
       * imported layer): named here, on the thread that owns the stacks. */
      key = 0x80000000u | ++t->made_keys;
      atomic_store_explicit(&t->a_slot_key[slot], key, memory_order_relaxed);
    }
    keys[n] = le_track_unfinished_key(t, key);
  }
}

int32_t le_engine_export_layer(le_engine* engine, int32_t channel, int32_t lane,
                               int32_t ordinal, float* out, int32_t max_frames) {
  if (engine == NULL || (out == NULL && max_frames > 0)) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (ordinal < 0 || max_frames < 0) return LE_ERR_INVALID;
  le_track* t = &engine->tracks[channel];
  le_lane* ln = &t->lanes[lane];
  /* a_live is written in lockstep across lanes, so any lane's copy names the
   * shared live slot; the undo/redo stacks are track-owned slot indices. An
   * ordinal past the image-bearing entries maps to -1. */
  int32_t n;
  const int32_t slot = le_layer_slot_for_ordinal(
      t, ordinal, load_i32(&ln->a_live), load_i32(&ln->a_len), &n);
  if (slot < 0) return LE_ERR_INVALID;
  if (n <= 0) return 0;
  const int32_t held = le_slot_frames(engine, channel, lane, slot);
  if (held == 0) return 0;
  /* Never read past the slot: an image shorter than its entry names is torn. */
  if (held < n) return LE_ERR_INVALID;
  if (max_frames == 0) return n; /* the size query (#1168) */
  if (n > max_frames) n = max_frames;
  return le_slot_read(engine, channel, lane, slot, LE_SLOT_CLEAN, 0, n, out, 1)
             ? n
             : 0;
}

/* The first [n] frames of a slot's heard image as (L, R) pairs. */
static int le_export_pairs(const le_engine* engine, int32_t channel,
                           int32_t lane, int32_t slot, int32_t n, float* out) {
  return le_slot_read(engine, channel, lane, slot, LE_SLOT_HEARD_L, 0, n, out,
                      2) &&
         le_slot_read(engine, channel, lane, slot, LE_SLOT_HEARD_R, 0, n,
                      out + 1, 2);
}

int32_t le_engine_export_layer_heard(le_engine* engine, int32_t channel,
                                     int32_t lane, int32_t ordinal, float* out,
                                     int32_t max_frames) {
  if (engine == NULL || (out == NULL && max_frames > 0)) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (ordinal < 0 || max_frames < 0) return LE_ERR_INVALID;
  le_track* t = &engine->tracks[channel];
  le_lane* ln = &t->lanes[lane];
  int32_t n;
  const int32_t slot = le_layer_slot_for_ordinal(
      t, ordinal, load_i32(&ln->a_live), load_i32(&ln->a_len), &n);
  if (slot < 0) return LE_ERR_INVALID;
  const int32_t held = le_slot_frames(engine, channel, lane, slot);
  if (n <= 0 || held == 0 || !le_slot_heard(engine, channel, lane, slot)) {
    return 0;
  }
  if (held < n) return LE_ERR_INVALID;
  if (max_frames == 0) return n;
  if (n > max_frames) n = max_frames;
  return le_export_pairs(engine, channel, lane, slot, n, out) ? n : 0;
}

int32_t le_engine_export_track_lane_heard(le_engine* engine, int32_t channel,
                                          int32_t lane, float* out,
                                          int32_t max_frames) {
  if (engine == NULL || out == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (max_frames <= 0) return LE_ERR_INVALID;
  le_lane* ln = &engine->tracks[channel].lanes[lane];
  int32_t n = load_i32(&ln->a_len);
  if (n > max_frames) n = max_frames;
  if (n <= 0) return 0;
  const int live = load_i32(&ln->a_live);
  return le_export_pairs(engine, channel, lane, live, n, out) ? n : 0;
}

/* What an import into image [ordinal] of [t] waits for: no callback may be
 * reading the track's buffers, and nothing in flight may name its slots. */
static int32_t le_import_ready(le_engine* engine, le_track* t) {
  /* A queued shrink still owns its old buffers until the callback finishes
   * the complete block. EMPTY alone cannot release that lifetime. */
  if (engine->lane_growth_command > atomic_load_explicit(
        &engine->a_commands_published, memory_order_acquire)) return LE_ERR_INVALID;
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY) return LE_ERR_INVALID;
  if (t->state_cmds_posted >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
    return LE_ERR_INVALID;
  }
  /* A Bounce in flight (#1202) names this track's slots until the drain
   * files it (see le_bounce_busy); session loads retry. */
  if (t->bounce_inflight) return LE_ERR_INVALID;
  return LE_OK;
}

/* Activates the lanes below [count] that are not yet: a grown lane takes its
 * standard record route (input == lane index). Never resets a lane already
 * being filled. */
static void le_import_grow_lanes(le_engine* engine, int32_t channel,
                                 int32_t count) {
  le_track* t = &engine->tracks[channel];
  if (count <= le_lanes_active(t)) return;
  for (int32_t l = le_lanes_active(t); l < count; ++l) {
    le_lane_reset(&t->lanes[l], l);
  }
  atomic_store_explicit(&t->lane_count, count, memory_order_release);
  /* The lanes the track mixes from here (#1824, events.log 17). */
  le_plog_push_ctrl(engine, (le_command){.code = LE_CMD_SET_LANE_COUNT,
                                         .lanei = {channel, 0, count}});
}

/* The checks every call of an import makes: a track that may be staged, a lane,
 * and an image of [frames] frames at [ordinal]. The slot index IS the ordinal
 * (le_engine_finalize_history rebuilds the stacks on the same numbering), so it
 * must fit the pool (R1 cap). */
static int32_t le_import_args(le_engine* engine, int32_t channel, int32_t lane,
                              int32_t ordinal, int32_t frames) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count || lane < 0 ||
      lane >= LE_MAX_LANES || ordinal < 0 || ordinal >= LE_POOL_SLOTS ||
      frames <= 0 || frames > engine->max_loop_frames) {
    return LE_ERR_INVALID;
  }
  return le_import_ready(engine, &engine->tracks[channel]);
}

/* The heard image (#1713) of the clean image staged last on the lane: planes of
 * its own beside it. */
static int32_t le_import_begin_heard(le_engine* engine, int32_t channel,
                                     int32_t lane, int32_t ordinal,
                                     int32_t frames) {
  le_track* t = &engine->tracks[channel];
  if (le_heard_attach_pending(engine, channel)) return LE_ERR_NOT_READY;
  if (lane >= le_lanes_active(t)) return LE_ERR_INVALID; /* not staged */
  le_lane* ln = &t->lanes[lane];
  le_heard* h = &engine->heard[channel][lane];
  if (h->import_ordinal != ordinal || h->import_left[0] != 0 ||
      ln->pool[ordinal] == NULL || ln->pool_cap[ordinal] < frames ||
      load_i32(&ln->a_len) != frames || !load_i32(&ln->a_recoverable)) {
    return LE_ERR_INVALID;
  }
  /* Retired, not freed: an EMPTY track's former live slot may still be held
   * by a block that emptied it. Fresh planes read zeros past `frames`
   * without a page touched. */
  (void)le_heard_match(engine, channel, lane, ordinal, 0, LE_HEARD_RETIRE);
  if (!le_heard_match(engine, channel, lane, ordinal, 1, LE_HEARD_RETIRE)) {
    return LE_ERR_INVALID;
  }
  h->import_left[1] = frames;
  le_import_mark(h, ordinal, 0);
  return LE_OK;
}

/* How long the buffer of an imported image of [frames] is. */
static int32_t le_import_cap(const le_engine* engine, int32_t frames) {
  const int32_t cap =
      ((frames + LE_LAYER_QUANTUM - 1) / LE_LAYER_QUANTUM) * LE_LAYER_QUANTUM;
  return cap < engine->max_loop_frames ? cap : engine->max_loop_frames;
}

/* Whether an image is one the device could have recorded: le_engine_import_begin
 * takes it, and not le_engine_import_begin_own. */
static int le_import_plain(const le_engine* engine, int32_t frames,
                           int32_t rate, int32_t len) {
  return rate == engine->sample_rate && frames == len;
}

int64_t le_engine_import_bytes(le_engine* engine, int32_t frames, int32_t rate,
                               int32_t len, int32_t heard) {
  const int32_t stands = rate == 0 ? frames : len;
  if (engine == NULL || frames <= 0 || rate < 0 || stands <= 0 ||
      stands > engine->max_loop_frames) {
    return 0;
  }
  const int64_t held =
      rate == 0 || le_import_plain(engine, frames, rate, len)
          ? le_import_cap(engine, frames)
          : (int64_t)frames + LE_OWN_MAX_TAPS;
  return held * (heard ? LE_HEARD_PLANES : 1) * (int64_t)sizeof(float);
}

int32_t le_engine_import_begin(le_engine* engine, int32_t channel, int32_t lane,
                               int32_t ordinal, int32_t heard, int32_t frames) {
  const int32_t rc = le_import_args(engine, channel, lane, ordinal, frames);
  if (rc != LE_OK) return rc;
  if (heard) {
    return le_import_begin_heard(engine, channel, lane, ordinal, frames);
  }
  le_track* t = &engine->tracks[channel];
  le_heard* h = &engine->heard[channel][lane];
  /* A length on lane 0 is what marks the track staged (le_mem_opening): without
   * it the other lanes' buffers could be taken for memory. */
  if (lane > 0 && load_i32(&t->lanes[0].a_len) <= 0) return LE_ERR_INVALID;
  if (le_import_waits(h, ordinal)) return LE_ERR_INVALID;
  /* The first layer landing on a lane activates it. */
  le_import_grow_lanes(engine, channel, lane + 1);
  /* A new take's first image: no span until le_engine_import_span (#1179). */
  if (lane == 0 && ordinal == 0) {
    store_i32(&t->a_import_span, 0);
    store_i32(&t->a_import_anchor, 0); /* #854 */
  }
  le_lane* ln = &t->lanes[lane];
  /* Undo/redo layers are quantized to the loop length (as the live rig sizes
   * them); no path record-grows an imported slot, so full max_loop_frames is
   * unnecessary. The final size must be allocated BEFORE the first write — a
   * later ensure_slot to a larger size frees and re-zeroes the buffer. */
  const int32_t want = le_import_cap(engine, frames);
  le_own_drop(engine, channel, ordinal);
  if (le_image_keeps(engine, channel, ordinal) > 0) {
    /* A file is still written from it: that keeps the buffer, this gets another
     * one. Nothing is copied, for which there may be no memory. */
    le_retire_buffer(engine, ln->pool[ordinal]);
    ln->pool[ordinal] = NULL;
    ln->pool_cap[ordinal] = 0;
  }
  const int got = le_lane_ensure_slot(engine, ln, ordinal, want);
  if (got == LE_SLOT_FAILED) return LE_ERR_INVALID;
  /* An imported image has no heard image (#1713) until one is begun: it plays
   * clean. */
  (void)le_heard_match(engine, channel, lane, ordinal, 0, LE_HEARD_RETIRE);
  le_forget_slot_images(engine, channel); /* #1143: slot content redefined */
  /* A fresh slot's tail is already zero, and untouched; only a reused one
   * can hold an older image there. */
  if (frames < want && got == LE_SLOT_REUSED) {
    memset(ln->pool[ordinal] + frames, 0,
           (size_t)(want - frames) * sizeof(float));
  }
  /* Images may differ in length (#1168), so this is not the loop length:
   * le_engine_finalize_history publishes the live one. */
  store_i32(&ln->a_len, frames);
  store_i32(&ln->a_recoverable, 1); /* #595: see le_engine_import_track_lane */
  h->import_ordinal = ordinal; /* #1713 */
  h->import_left[0] = frames;
  h->import_left[1] = 0;
  /* A lane starts over at 0: what it had is of another session. */
  if (ordinal == 0) memset(h->import_whole, 0, sizeof(h->import_whole));
  le_import_mark(h, ordinal, 0);
  return LE_OK;
}

/* Makes [img] all the audio of image [ordinal] on every lane, in place of the
 * slot's buffers, and takes the caller's reference. Returns 0, with nothing
 * changed, when the memory cannot be had. */
static int le_import_take_own(le_engine* engine, int32_t channel,
                              int32_t ordinal, struct le_own_image* img) {
  if (!le_own_publish(engine, channel, ordinal, img)) return 0;
  /* Retired, not freed: a block that emptied the track may still hold its live
   * slot. */
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_lane* ln = &engine->tracks[channel].lanes[l];
    (void)le_heard_match(engine, channel, l, ordinal, 0, LE_HEARD_RETIRE);
    le_retire_buffer(engine, ln->pool[ordinal]);
    ln->pool[ordinal] = NULL;
    ln->pool_cap[ordinal] = 0;
    /* What another lane had of it went with the image before. */
    le_import_mark(&engine->heard[channel][l], ordinal, 0);
  }
  le_forget_slot_images(engine, channel); /* #1143: slot content redefined */
  return 1;
}

int32_t le_engine_import_begin_own(le_engine* engine, int32_t channel,
                                   int32_t lane, int32_t ordinal, int32_t heard,
                                   int32_t frames, int32_t rate, int32_t len) {
  const int32_t rc = le_import_args(engine, channel, lane, ordinal, len);
  if (rc != LE_OK) return rc;
  if (rate <= 0 || frames <= 0 || frames > INT32_MAX - LE_OWN_MAX_TAPS ||
      le_import_plain(engine, frames, rate, len)) {
    return LE_ERR_INVALID;
  }
  /* An attach in flight may still install into the live slot. */
  if (le_heard_attach_pending(engine, channel)) return LE_ERR_NOT_READY;
  le_track* t = &engine->tracks[channel];
  le_heard* h = &engine->heard[channel][lane];
  const struct le_own_slot* own = le_own_at(engine, channel, ordinal);
  struct le_own_image* img = own != NULL ? le_own_image_of(own) : NULL;
  const int first = lane == 0 && !heard;
  if (!first) {
    /* The image lane 0 began, as it came: one that stands there from another
     * session is not whole on lane 0. */
    if (img == NULL || img->frames != frames || img->rate != rate ||
        img->len != len ||
        (lane > 0 && !le_import_has(&engine->heard[channel][0], ordinal))) {
      return LE_ERR_INVALID;
    }
  }
  if (heard) {
    if (h->import_ordinal != ordinal || h->import_left[0] != 0 ||
        img->pcm[lane] == NULL || img->plane[0][lane] != NULL ||
        !load_i32(&t->lanes[lane].a_recoverable)) {
      return LE_ERR_INVALID;
    }
    if (!le_own_stage(engine, channel, ordinal, lane, 1)) {
      return LE_ERR_CAPACITY;
    }
    h->import_left[1] = frames;
    le_import_mark(h, ordinal, 0);
    return LE_OK;
  }
  if (le_import_waits(h, ordinal)) return LE_ERR_INVALID;
  if (!first && img->pcm[lane] != NULL) return LE_ERR_INVALID;
  if (first) {
    img = le_own_begin(engine, frames, rate, len);
    if (img == NULL || !le_own_add(img, 0, 0) ||
        !le_import_take_own(engine, channel, ordinal, img)) {
      le_own_release(img);
      return LE_ERR_CAPACITY;
    }
  } else if (!le_own_stage(engine, channel, ordinal, lane, 0)) {
    return LE_ERR_CAPACITY;
  }
  le_import_grow_lanes(engine, channel, lane + 1);
  if (first && ordinal == 0) { /* a new take, as in le_engine_import_begin */
    store_i32(&t->a_import_span, 0);
    store_i32(&t->a_import_anchor, 0);
  }
  store_i32(&t->lanes[lane].a_len, len); /* staged */
  store_i32(&t->lanes[lane].a_recoverable, 1);
  h->import_ordinal = ordinal;
  h->import_left[0] = frames;
  h->import_left[1] = 0;
  if (ordinal == 0) memset(h->import_whole, 0, sizeof(h->import_whole));
  le_import_mark(h, ordinal, 0);
  return LE_OK;
}

int32_t le_engine_import_write(le_engine* engine, int32_t channel, int32_t lane,
                               int32_t ordinal, int32_t heard, const float* pcm,
                               int32_t frames) {
  if (pcm == NULL) return LE_ERR_INVALID;
  /* A block is never longer than what the image still waits for. */
  const int32_t rc = le_import_args(engine, channel, lane, ordinal, 1);
  if (rc != LE_OK) return rc;
  le_lane* ln = &engine->tracks[channel].lanes[lane];
  le_heard* h = &engine->heard[channel][lane];
  int32_t* left = &h->import_left[heard ? 1 : 0];
  /* A Clear meanwhile took the mark off the lane. */
  if (h->import_ordinal != ordinal || frames <= 0 || frames > *left ||
      !load_i32(&ln->a_recoverable)) {
    return LE_ERR_INVALID;
  }
  const struct le_own_slot* own = le_own_at(engine, channel, ordinal);
  struct le_own_image* img = own != NULL ? le_own_image_of(own) : NULL;
  const int32_t at =
      (img != NULL ? img->frames : load_i32(&ln->a_len)) - *left;
  /* Nor is there room where another lane has since begun this image anew. */
  if (img != NULL ? (heard ? img->plane[0][lane] : img->pcm[lane]) == NULL
                  : ln->pool[ordinal] == NULL) {
    return LE_ERR_INVALID;
  }
  if (img != NULL) {
    le_own_put(img, lane, heard, at, pcm, frames);
  } else if (heard) {
    float* pl;
    float* pr;
    if (!le_heard_planes(engine, channel, lane, ordinal, &pl, &pr)) {
      return LE_ERR_INVALID;
    }
    for (int32_t f = 0; f < frames; ++f) {
      pl[at + f] = pcm[2 * f];
      pr[at + f] = pcm[2 * f + 1];
    }
  } else {
    memcpy(ln->pool[ordinal] + at, pcm, (size_t)frames * sizeof(float));
  }
  *left -= frames;
  if (*left == 0) le_import_mark(h, ordinal, 1);
  return LE_OK;
}

int32_t le_engine_import_layer_heard(le_engine* engine, int32_t channel,
                                     int32_t lane, int32_t ordinal,
                                     const float* pcm, int32_t frames) {
  if (pcm == NULL) return LE_ERR_INVALID;
  const int32_t rc =
      le_engine_import_begin(engine, channel, lane, ordinal, 1, frames);
  return rc != LE_OK ? rc
                     : le_engine_import_write(engine, channel, lane, ordinal, 1,
                                              pcm, frames);
}

int32_t le_engine_import_layer(le_engine* engine, int32_t channel, int32_t lane,
                               int32_t ordinal, const float* pcm,
                               int32_t frames) {
  if (pcm == NULL) return LE_ERR_INVALID;
  const int32_t rc =
      le_engine_import_begin(engine, channel, lane, ordinal, 0, frames);
  return rc != LE_OK ? rc
                     : le_engine_import_write(engine, channel, lane, ordinal, 0,
                                              pcm, frames);
}

int32_t le_engine_import_own(le_engine* engine, int32_t channel,
                             int32_t ordinal, const le_own_source* src) {
  if (engine == NULL || src == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (ordinal < 0 || ordinal >= LE_POOL_SLOTS) return LE_ERR_INVALID;
  if (src->lanes <= 0 || src->lanes > LE_MAX_LANES || src->rate <= 0 ||
      src->frames <= 0 || src->frames > INT32_MAX - LE_OWN_MAX_TAPS ||
      src->len <= 0 || src->len > engine->max_loop_frames ||
      (src->rate == engine->sample_rate && src->frames == src->len)) {
    return LE_ERR_INVALID;
  }
  for (int32_t l = 0; l < src->lanes; ++l) {
    if (src->heard[l] != NULL && src->pcm[l] == NULL) return LE_ERR_INVALID;
  }
  le_track* t = &engine->tracks[channel];
  const int32_t ready = le_import_ready(engine, t);
  if (ready != LE_OK) return ready;
  /* An attach in flight may still install into the live slot. */
  if (le_heard_attach_pending(engine, channel)) return LE_ERR_NOT_READY;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (le_import_waits(&engine->heard[channel][l], ordinal)) {
      return LE_ERR_INVALID; /* its audio first, as for any next image */
    }
  }
  struct le_own_image* img = le_own_make(engine, src);
  if (img == NULL || !le_import_take_own(engine, channel, ordinal, img)) {
    le_own_release(img);
    return LE_ERR_CAPACITY;
  }
  le_import_grow_lanes(engine, channel, src->lanes);
  if (ordinal == 0) { /* a new take, as in le_engine_import_layer */
    store_i32(&t->a_import_span, 0);
    store_i32(&t->a_import_anchor, 0);
  }
  for (int32_t l = 0; l < src->lanes; ++l) {
    store_i32(&t->lanes[l].a_len, src->len); /* staged */
    if (src->pcm[l] != NULL) store_i32(&t->lanes[l].a_recoverable, 1);
  }
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) { /* it is whole on every lane */
    le_heard* h = &engine->heard[channel][l];
    le_import_close(h);
    if (ordinal == 0) memset(h->import_whole, 0, sizeof(h->import_whole));
    le_import_mark(h, ordinal, 1);
  }
  return LE_OK;
}

int32_t le_engine_finalize_history(le_engine* engine, int32_t channel,
                                   const int32_t* kinds,
                                   const int32_t* skipped,
                                   const int32_t* starts, int32_t count,
                                   int32_t undo_count, const int32_t* lens,
                                   int32_t images_in) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (count < 0 || undo_count < 0 || undo_count > count) return LE_ERR_INVALID;
  if (count > 0 && (kinds == NULL || skipped == NULL || starts == NULL)) {
    return LE_ERR_INVALID;
  }
  if (lens == NULL) return LE_ERR_INVALID;
  const int32_t redo_count = count - undo_count;
  if (undo_count >= LE_POOL_SLOTS || redo_count > LE_POOL_SLOTS) {
    return LE_ERR_INVALID; /* the stacks' capacity */
  }
  /* Strict (#1164): every entry must be one the live engine can hold where it
   * sits. A PEEL on the redo side is a marker without an image; everywhere
   * else every entry names one image. Mirrored by Dart's
   * TrackHistory.malformation, which refuses the same Sessions at decode. */
  int32_t images = undo_count + 1;
  for (int32_t i = 0; i < count; ++i) {
    const int32_t kind = kinds[i];
    const int redo = i >= undo_count;
    /* LE_HIST_BOUNCE (#1202) is refused like any unknown kind: export cuts
     * it, so a Session that carries one was not written by this engine. */
    if (kind != LE_HIST_LAYER && kind != LE_HIST_CLEAR &&
        kind != LE_HIST_PEEL && kind != LE_HIST_LENGTH) {
      return LE_ERR_INVALID;
    }
    /* Only a length edit carries a playhead map, inside the loop cap. */
    if (kind != LE_HIST_LENGTH ? starts[i] != 0
        : starts[i] < -engine->max_loop_frames ||
          starts[i] > engine->max_loop_frames) return LE_ERR_INVALID;
    /* No stack holds LE_POOL_SLOTS entries above a layer. */
    if (skipped[i] < 0 || skipped[i] >= LE_POOL_SLOTS) return LE_ERR_INVALID;
    if (kind != LE_HIST_PEEL && skipped[i] != 0) return LE_ERR_INVALID;
    /* A CLEAR restore point is only ever the deepest redo entry: on the undo
     * side it empties the track (never captured), and le_restore_clear moves
     * it to an empty redo stack while le_clear_track drops the redo branch.
     * Its redo needs no payload: it re-clears from the live state. */
    if (kind == LE_HIST_CLEAR && (!redo || i != count - 1)) {
      return LE_ERR_INVALID;
    }
    /* An undo-side PEEL skipped at most the PEEL run directly beneath it —
     * those entries sat above the layer it consumed — unless the run reaches
     * the bottom: a Session written before SEG-300 can still count the ones
     * pool eviction removed (le_undo_settle_peels puts that right). */
    if (kind == LE_HIST_PEEL && !redo) {
      int32_t run = 0;
      while (run < i && kinds[i - 1 - run] == LE_HIST_PEEL) ++run;
      if (skipped[i] > run && run < i) return LE_ERR_INVALID;
    }
    if (redo && kind != LE_HIST_PEEL) ++images;
  }
  if (images > LE_POOL_SLOTS || images != images_in) return LE_ERR_INVALID;
  /* Every image has its own length (#1168), and the lineage decides it: an
   * image is as long as the nearest length edit at or nearer live on its
   * stack names (its own, for a LENGTH entry), else as long as the live one.
   * Only the LENGTH entries' and the live image's lengths are free. */
  const int32_t live_len = lens[undo_count];
  if (live_len <= 0 || live_len > engine->max_loop_frames) return LE_ERR_INVALID;
  {
    int32_t ruling = live_len; /* undo side, walked from live down */
    for (int32_t i = undo_count - 1; i >= 0; --i) {
      if (kinds[i] == LE_HIST_LENGTH) ruling = lens[i];
      if (lens[i] != ruling || ruling <= 0 ||
          ruling > engine->max_loop_frames) return LE_ERR_INVALID;
    }
    ruling = live_len; /* redo side, walked from live up */
    int32_t ordinal = undo_count + 1;
    for (int32_t i = undo_count; i < count; ++i) {
      if (kinds[i] == LE_HIST_PEEL) continue; /* a marker holds no image */
      if (kinds[i] == LE_HIST_LENGTH) ruling = lens[ordinal];
      if (lens[ordinal] != ruling || ruling <= 0 ||
          ruling > engine->max_loop_frames) return LE_ERR_INVALID;
      ++ordinal;
    }
  }
  /* Walk the redo side as Redo would: a PEEL marker re-peels, so a layer must
   * be reachable through PEEL entries when Redo reaches it — otherwise Redo
   * refuses forever and strands every image beneath the marker. */
  {
    int32_t sim[2 * LE_POOL_SLOTS];
    int32_t depth = 0;
    for (int32_t i = 0; i < undo_count; ++i) sim[depth++] = kinds[i];
    for (int32_t i = undo_count; i < count; ++i) {
      if (kinds[i] != LE_HIST_PEEL) {
        sim[depth++] = kinds[i];
        continue;
      }
      int32_t target = depth - 1;
      while (target >= 0 && sim[target] == LE_HIST_PEEL) --target;
      if (target < 0 || sim[target] != LE_HIST_LAYER) return LE_ERR_INVALID;
      for (int32_t k = target + 1; k < depth; ++k) sim[k - 1] = sim[k];
      sim[depth - 1] = LE_HIST_PEEL;
    }
  }
  le_track* t = &engine->tracks[channel];
  const int32_t ready = le_import_ready(engine, t);
  if (ready != LE_OK) return ready;
  const int32_t lanes = le_lanes_active(t);
  if (load_i32(&t->lanes[0].a_len) <= 0) return LE_ERR_INVALID; /* unstaged */
  /* Every active lane must hold every image ordinal, with all of its audio, at
   * that image's length (the stacks are shared in lockstep) — reject a torn/partial
   * reconstruction rather than publish it: a slot shorter than its image
   * would be read past by playback or export. An image at a rate of its own
   * stands for exactly its length, on every lane. */
  for (int32_t s = 0; s < images; ++s) {
    const struct le_own_slot* own = le_own_at(engine, channel, s);
    if (own != NULL && le_own_image_of(own)->len != lens[s]) {
      return LE_ERR_INVALID;
    }
    for (int32_t l = 0; l < lanes; ++l) {
      if (!le_import_has(&engine->heard[channel][l], s) ||
          le_slot_frames(engine, channel, l, s) < lens[s]) {
        return LE_ERR_INVALID;
      }
    }
  }
  if (!le_import_fade_room(engine)) return LE_ERR_NOT_READY;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    le_import_close(&engine->heard[channel][l]); /* no late block changes it */
  }
  /* Slot index == image ordinal: the undo entries occupy [0, undo_count), the
   * live buffer sits at undo_count, and the redo images follow top-down
   * (mirror of le_layer_slot_for_ordinal); a redo marker names slot -1. */
  int32_t image = 0;
  for (int32_t i = 0; i < undo_count; ++i) {
    t->undo_stack[i] = le_hist_kind_entry(kinds[i], image, skipped[i]);
    t->undo_stack[i].len = kinds[i] == LE_HIST_LENGTH ? lens[image] : 0;
    t->undo_stack[i].start = starts[i];
    ++image;
  }
  t->undo_count = undo_count;
  le_undo_settle_peels(t);
  const int32_t live = image++;
  for (int32_t j = 0; j < redo_count; ++j) {
    const int32_t i = undo_count + j;
    const int32_t slot = kinds[i] == LE_HIST_PEEL ? -1 : image++;
    le_hist_entry entry = le_hist_kind_entry(kinds[i], slot, skipped[i]);
    entry.len = kinds[i] == LE_HIST_LENGTH ? lens[slot] : 0;
    entry.start = starts[i];
    t->redo_stack[redo_count - 1 - j] = entry;
  }
  le_track_set_len(t, live_len); /* every active lane, the live image */
  t->redo_count = redo_count;
  t->empty_len = 0;
  t->start_iter = 0;
  /* [R1] session load (layered): the reconstructed stack's live slot is
   * published here — the layers imported while EMPTY (le_engine_import_layer)
   * become playable content at this swap, so this is the one bump for the
   * whole layered reconstruction (structural via le_track_publish_live).
   * Image 0 (#1143): imported PCM has no staged copy in a running capture, so
   * a stem that reaches it fails truthfully (323/0) rather than guessing. */
  le_forget_slot_images(engine, channel);
  /* The history names no slot past its images: what an earlier session kept
   * there at its own rate goes. */
  for (int32_t s = images; s < LE_POOL_SLOTS; ++s) {
    le_own_drop(engine, channel, s);
  }
  /* The live image gets the buffers a pass writes (SEG-288). The track is
   * still EMPTY, so nothing reads the slot. */
  (void)le_own_open(engine, channel, live);
  le_publish_live_image(engine, t, live, 0, 0);
  le_track_forget_slot_keys(t); /* every slot was refilled */
  store_i32(&t->a_undo_depth, undo_count);
  store_i32(&t->a_peel_depth, le_peel_depth(t));
  le_stamp_history(t);
  if (undo_count > 0) engine->opened_seq = t->undo_stack[undo_count - 1].seq;
  store_i32(&t->a_redo_depth, redo_count);
  (void)le_push(engine, LE_CMD_RESET_TRANSFORMS, channel, 0);
  return LE_OK;
}

/* Whether [channel] is staged with an image that lacks audio. */
static int le_import_torn(le_engine* engine, int32_t channel) {
  le_track* t = &engine->tracks[channel];
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
      load_i32(&t->lanes[0].a_len) <= 0) return 0;
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    const le_heard* h = &engine->heard[channel][l];
    if (h->import_left[0] != 0 || h->import_left[1] != 0) return 1;
  }
  return 0;
}

int32_t le_engine_commit_session(le_engine* engine, int32_t base_frames,
                                  int32_t loop_beats) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (base_frames < 0 || loop_beats < 0 || loop_beats > INT32_MAX / 15) {
    return LE_ERR_INVALID;
  }
  /* Free and Song (SEG-108) have no shared loop: the master clock stays
   * dormant in both modes, and every take runs on its own clock at its own
   * length (song-mode-spec section 2). Their commit takes no base and no grid;
   * the handler parks each staged take on its own clock. A base, or a grid,
   * would be a loop these modes do not have. */
  for (int32_t t = 0; t < engine->track_count; ++t) {
    if (le_import_torn(engine, t)) return LE_ERR_INVALID;
  }
  const int32_t mode = load_i32(&engine->a_looper_mode);
  const int free_mode =
      mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  if (free_mode) {
    if (base_frames != 0 || loop_beats != 0) return LE_ERR_INVALID;
    return le_push_cmd(engine,
                       (le_command){.code = LE_CMD_COMMIT_SESSION,
                                    .session = {.base_frames = 0,
                                                .loop_beats = 0}});
  }
  if (base_frames == 0) return LE_ERR_INVALID;
  /* Every staged track is a whole multiple of the base or exactly base/2 (a
   * Sync division, #1168): any other length would be recalled as a division
   * and the mixer would read past its slot. A take imported with
   * its own span (#1179 Part 4b) reads at its own rate over it instead, so
   * any length laps it. */
  for (int32_t t = 0; t < engine->track_count; ++t) {
    le_track* tr = &engine->tracks[t];
    if (load_i32(&tr->a_state) != LE_TRACK_EMPTY) continue;
    const int32_t len = load_i32(&tr->lanes[0].a_len);
    const int32_t span = load_i32(&tr->a_import_span);
    if (span > 0 && span != base_frames) {
      /* A take with its own span laps over that span: the mode's rule
       * applies to its laps of it (a Multi take is one span long). */
      if (len > 0 && !le_mode_span_fits(mode, span, len)) {
        return LE_ERR_MODE_MISMATCH;
      }
      continue;
    }
    if (len > 0 && !le_session_length_fits(base_frames, len)) {
      return LE_ERR_INVALID;
    }
    /* A rig the mode does not allow is refused, never trimmed or repeated
     * to fit (SEG-200): a Multi track longer than one loop, a Sync/Band
     * track that is not 1/2, 1, 2 or 4 loops. */
    if (len > 0 && !le_mode_span_fits(mode, base_frames, len)) {
      return LE_ERR_MODE_MISMATCH;
    }
  }
  return le_push_cmd(engine,
                     (le_command){.code = LE_CMD_COMMIT_SESSION,
                                  .session = {.base_frames = base_frames,
                                              .loop_beats = loop_beats}});
}
