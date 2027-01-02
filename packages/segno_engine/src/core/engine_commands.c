#include <math.h>
/*
 * engine_commands.c — control-thread command producers + record/undo machinery.
 *
 * THREAD OWNERSHIP: control thread (the Dart-facing FFI setters). Almost every
 * function here validates its arguments and posts a command into the SPSC ring
 * (le_push) for the audio thread to apply; the exceptions do control-thread work
 * the audio thread is guaranteed not to race — the O(1) undo/redo buffer-index
 * swaps, the shadow-slot supply + retired-layer collection (le_engine_drain_events),
 * the quantize/auto-record arm bookkeeping, and the lazy effect-buffer / lane
 * allocation in le_fx_prepare_entry / le_engine_set_lane_count.
 *
 * Undo layers are captured PER OVERDUB PASS on the audio thread (backup-on-write
 * into a pre-posted shadow slot — see engine_process.c); completed layers come
 * back through the evt_ring and are pushed onto the control-side stacks here.
 * Control mutations follow push-then-mutate: state is only changed after the
 * matching ring command was accepted, so a full ring never desyncs the two sides.
 *
 * Split verbatim out of engine.c (S1) behind the unchanged ABI. Shared helpers
 * (le_push, valid_channel, le_lanes_active, le_lane_reset)
 * come from engine_core.h; the octaver Hann init + PV sizes from engine_fx.h. The
 * matching audio-thread consumers (apply_command + handlers) are in
 * engine_process.c.
 */
#include <stdint.h>
#include <stdio.h> /* fprintf — the disarm callback-telemetry summary (#722) */
#include <stdlib.h>
#include <string.h>

#include "audio_ring.h"  /* le_audio_ring_alloc/release (capture rings) */
#include "engine_cache.h" /* le_cache_tick (wet-cache scheduler heartbeat) */
#include "engine_render.h" /* le_render_take (Bounce, #1202) */
#include "engine_clock_send.h" /* le_clock_send_input_device (#1228) */
#include "engine_core.h" /* le_push, valid_channel, le_lanes_active, le_*_reset */
#include "engine_fx.h"   /* LE_PV_N / LE_PV_BINS */
#include "engine_heard.h" /* the heard image (#1713) */
#include "engine_own_ahead.h" /* le_own_ahead_tick */
#include "engine_own_copy.h" /* le_own_copy_tick */
#include "engine_own_rate.h" /* images at a rate of their own (SEG-288) */
#include "engine_instruments.h" /* le_instrument_requested (SEG-109) */
#include "engine_private.h"
#include "engine_internal.h"
#include "engine_hold.h"     /* le_hold_moved: what a save reads (SEG-300) */
#include "engine_image.h"    /* what a performance writes (SEG-327) */
#include "engine_memory.h"   /* le_mem_make_room, le_mem_look (SEG-300) */
#include "engine_prefault.h" /* the background prefaulter (#900) */
#include "engine_take.h"     /* how long a take can get (SEG-300) */
#include "layer_staging_ring.h" /* le_layer_staging_ring_push (retired-layer persistence) */
#include "segno_engine_api.h"
#include "perf_drain.h"     /* le_perf_drain_start/stop (capture-to-disk thread) */
#include "perf_log_ring.h"  /* le_perf_log_ring_push (control-side event log) */
#include "rt_alloc.h"       /* le_rt_*: pool slots, bounce bundles (callback-written) */
#include "tempo_grid.h"     /* le_grid_signature_valid, le_grid_div bounds */

/* Whether the track's history is entirely erased-take material — i.e. its top
 * entry is a clear restore point, so everything on the stack belongs to a take
 * the user cleared. Such history yields to a fresh recording (it never outranks
 * one), which is what le_grid_still_needed and le_drop_clear_history rely on. */
static int le_history_is_cleared(const le_track* t) {
  return t->undo_count > 0 &&
         t->undo_stack[t->undo_count - 1].kind == LE_HIST_CLEAR;
}

/* Whether a plain Undo brings the cleared take back: not when a Bounce cleared
 * it, which le_engine_bounce_recover undoes with its other tracks (#1202). */
static int le_undo_restores_clear(const le_track* t) {
  return le_history_is_cleared(t) &&
         t->undo_stack[t->undo_count - 1].group_id == 0;
}

/* Republishes what the host may read off a snapshot: how many overdub layers
 * undo can peel RIGHT NOW, and whether the next undo restores a cleared take.
 *
 * a_undo_depth is not the raw entry count. Its published contract is "available
 * undo steps (overdub layers)" (segno_engine_api.h), and a cleared track's
 * layers are not steps yet — they sit under a restore point and only become
 * peelable once it is undone. Publishing the raw count there would report peel
 * depth on an EMPTY track, breaking both that contract and the host's
 * EMPTY => undoDepth == 0 invariant. The restore point gets its own flag
 * instead, so "undo does something" stays answerable without conflating the two.
 *
 * The pair is stored non-atomically with respect to each other; a host reading
 * between them sees at worst a stale flag on the next poll, the same tolerance
 * every other published depth already carries. */
/* The undo-stack index of the LAYER the next Peel consumes (#1164): the
 * topmost LAYER reachable from the top through PEEL entries only, with
 * *skipped = how many PEEL entries sit above it. -1 when none is reachable —
 * the stack is empty (the live buffer is the original take), or a kind that is
 * not an overdub (CLEAR, LENGTH, BOUNCE) lies above the topmost LAYER.
 * Stopping at the deepest LAYER is what keeps the original take out of Peel's
 * reach: that entry IS the pre-first-overdub image, so swapping it in leaves
 * the original audible with nothing deeper to consume. */
static int le_peel_target(const le_track* t, int32_t* skipped) {
  int n = 0;
  for (int i = t->undo_count - 1; i >= 0; --i) {
    const int32_t kind = t->undo_stack[i].kind;
    if (kind == LE_HIST_LAYER) {
      *skipped = n;
      return i;
    }
    if (kind != LE_HIST_PEEL) break;
    ++n;
  }
  *skipped = 0;
  return -1;
}

/* The history order every engine shares (#1707): only increasing order
 * matters, so one counter serves every engine in the process. */
static _Atomic int32_t le_history_clock = 0;

void le_stamp_history(le_track* t) {
  for (int i = 0; i < t->undo_count; ++i) {
    if (t->undo_stack[i].seq != 0) continue;
    t->undo_stack[i].seq =
        atomic_fetch_add_explicit(&le_history_clock, 1, memory_order_relaxed) +
        1;
  }
}

void le_publish_undo_depth(le_track* t) {
  le_stamp_history(t);
  /* A frozen take's restore point is still to be filed: the layers kept
   * beneath it are not peelable yet (the track reads EMPTY), and the restore
   * is not offered until the point lands — so both read 0 for now. */
  if (t->clear_restore_pending) {
    store_i32(&t->a_undo_depth, 0);
    store_i32(&t->a_clear_restore, 0);
    store_i32(&t->a_peel_depth, 0);
    return;
  }
  /* A command that gives the track content is in flight (a clear restore,
   * a resurrect) while the wire still reads EMPTY: hold both at 0 — an EMPTY
   * track never shows peelable layers — and republish once the audio thread
   * has applied it (le_engine_drain_events). */
  if (t->state_cmds_posted >
          atomic_load_explicit(&t->a_state_acks, memory_order_acquire) &&
      t->pending_target != LE_TRACK_EMPTY &&
      load_i32(&t->a_state) == LE_TRACK_EMPTY) {
    store_i32(&t->a_undo_depth, 0);
    store_i32(&t->a_clear_restore, 0);
    store_i32(&t->a_peel_depth, 0);
    t->depth_republish = 1;
    return;
  }
  const int cleared = le_history_is_cleared(t);
  store_i32(&t->a_undo_depth, cleared ? 0 : t->undo_count);
  store_i32(&t->a_clear_restore, le_undo_restores_clear(t));
  /* A CLEAR on top already reads 0 (nothing LAYER or PEEL above it). */
  store_i32(&t->a_peel_depth, le_peel_depth(t));
}

void le_undo_settle_peels(le_track* t) {
  int32_t run = 0; /* the Peels directly beneath */
  for (int32_t i = 0; i < t->undo_count; ++i) {
    le_hist_entry* h = &t->undo_stack[i];
    if (h->kind != LE_HIST_PEEL) {
      run = 0;
      continue;
    }
    if (h->skipped > run) h->skipped = run;
    ++run;
  }
}

void le_undo_remove(le_track* t, int32_t at, int32_t n) {
  t->undo_count -= n;
  memmove(&t->undo_stack[at], &t->undo_stack[at + n],
          (size_t)(t->undo_count - at) * sizeof(t->undo_stack[0]));
  le_undo_settle_peels(t);
}

/* The pool slot INDEX the next shadow acquisition on [ch] selects, given the
 * history it will see: the first index that is neither the (shared) live index
 * nor named by the first `undo_count` / `redo_count` / `outstanding_count`
 * entries of the respective stacks. The same index names the snapshot in every
 * lane — the undo span is lockstep across lanes — so this works on the
 * track-level stacks plus lane 0's live index (all lanes share it). When every
 * index is in use, it names the slot of the oldest evictable undo entry and
 * stores that entry's stack position in *evict (else -1); -1 when nothing can
 * be freed. It evicts nothing and allocates nothing, so the capture admission
 * check in le_record_impl can preview the slot the real acquisition below will
 * take, from the retained-history view that action leaves behind, without a
 * second selection policy.
 *
 * A slot that control has just taken from the callback is not free yet: the
 * block that is running may still play it, and whoever gets it writes it, or
 * gives it other buffers, at once (SEG-300, le_block_over). It is skipped until
 * that block is over. A block can end between two calls, so a caller that has
 * prepared for the slot takes that one (track_take_slot) and does not choose
 * again.
 *
 * The LE_HIST_CLEAR skip is belt-and-braces, NOT a live path: a restore point
 * only sits on the undo stack while its track is EMPTY, and an EMPTY track
 * posts no dub shadows, so nothing acquires against a stack holding one. (Once
 * undone it moves to the redo stack, where the `used` scan pins its slot — and
 * a punch-in discards it via le_clear_redo before acquiring anyway.) The
 * invariant is subtle and lives in three places, so this stays: if it ever
 * breaks, degrading peel depth is survivable and recycling the erased take's
 * buffer into a live recording is not. Deliberately untested — the mutation
 * that removes it cannot be caught, because the path cannot be reached.
 *
 * PEEL entries (#1164) are evictable like LAYERs: losing one
 * costs a recovery step, never audio the track plays. A redo-side PEEL marker
 * names slot -1, which the `used` scan never matches, so it pins nothing.
 *
 * What a save reads (engine_hold.h) is spared while another index is free.
 * With none, the save loses a step before the player does: first one only the
 * save still has, then the oldest of all. Whoever takes the slot says so with
 * le_hold_lose. The image that was the loop is never taken from it. What a
 * performance still writes is spared the same way, and then keeps the buffers
 * while the slot gets others (le_image_part). */
static int track_select_slot(le_engine* engine, int32_t ch, int undo_count,
                             int redo_count, int outstanding_count,
                             int* evict) {
  int only_held = -1;
  *evict = -1;
  le_track* t = &engine->tracks[ch];
  const uint64_t* ticket = engine->slot_ticket[ch];
  const int live = load_i32(&t->lanes[0].a_live);
  /* A Bounce in flight (#1202) names two slots no stack holds yet: the image
   * it installs and the live slot it files as history. */
  const le_bounce_bundle* b = t->bounce_inflight;
  for (int i = 0; i < LE_POOL_SLOTS; ++i) {
    if (i == live) continue;
    if (b != NULL && (i == b->target.slot || i == b->out_slot)) continue;
    int used = 0;
    for (int k = 0; k < undo_count && !used; ++k) {
      if (t->undo_stack[k].slot == i) used = 1;
    }
    for (int k = 0; k < redo_count && !used; ++k) {
      if (t->redo_stack[k].slot == i) used = 1;
    }
    for (int k = 0; k < outstanding_count && !used; ++k) {
      if (t->outstanding_slots[k] == i) used = 1;
    }
    if (le_image_pinned(t, i)) used = 1;
    if (used || !le_block_over(engine, ticket[i])) continue;
    if (t->held[i] == 0) return i;
    if (only_held < 0 && !le_hold_keeps(engine, ch, i)) only_held = i;
  }
  if (only_held >= 0) return only_held;
  for (int e = 0; e < undo_count; ++e) {
    const le_hist_entry* h = &t->undo_stack[e];
    if (h->kind == LE_HIST_CLEAR || !le_block_over(engine, ticket[h->slot]) ||
        le_hold_keeps(engine, ch, h->slot)) {
      continue;
    }
    *evict = e;
    return h->slot;
  }
  return -1;
}

/* Whether lane [l]'s buffer in the slot track_select_slot chose does for [frames]
 * frames of new PCM: it is there, long enough, and no image that is still
 * written keeps it (le_image_part). */
static int le_slot_reusable(const le_engine* e, int32_t ch, int32_t l,
                            int32_t slot, int32_t frames) {
  const le_lane* ln = &e->tracks[ch].lanes[l];
  return ln->pool[slot] != NULL && ln->pool_cap[slot] >= frames &&
         le_image_keeps(e, ch, slot) == 0;
}

/* Takes the slot track_select_slot chose, with the entry to [evict]: when the
 * pool is full the oldest undo entry goes and its slot is used again (never an
 * audio-held one). Layers are fair game: losing the deepest one costs peel
 * depth and nothing else. An image the slot held at a rate of its own is let go
 * (SEG-288). */
static void track_take_slot(le_engine* e, int32_t ch, int slot, int evict) {
  le_track* t = &e->tracks[ch];
  if (evict >= 0) {
    le_undo_remove(t, evict, 1);
    le_publish_undo_depth(t);
  }
  le_hold_lose(e, ch, slot);
  /* Handed out for new PCM: no key names it any more (a_src_key). */
  atomic_store_explicit(&t->a_slot_key[slot], 0u, memory_order_relaxed);
  le_own_drop(e, ch, slot);
  le_image_part(e, ch, slot);
}

/* Chooses a slot for the track's current stacks and takes it. Returns -1 only
 * if nothing can be freed. Allocation of the slot's buffers happens per lane in
 * le_post_dub_shadows. */
static int track_acquire_slot(le_engine* e, int32_t ch) {
  const le_track* t = &e->tracks[ch];
  int evict;
  const int slot = track_select_slot(e, ch, t->undo_count, t->redo_count,
                                     t->outstanding_count, &evict);
  if (slot >= 0) track_take_slot(e, ch, slot, evict);
  return slot;
}

/* How many shadow slots control keeps posted to the audio thread per capturing
 * track: the armed one plus one spare, so a pass boundary can rotate without
 * waiting a control round-trip. */
#define LE_DUB_SHADOWS 2

/* The track's SETTLED loop length, or 0 when it has none yet. A track still
 * RECORDING publishes a_len as its GROWING record position (the per-block
 * publish in engine_process.c), not the final loop length — so a_len must never
 * be used to size an undo-layer slot mid-capture. The pass that fills such a
 * slot covers the FINAL length (le_dub_session_start latches dub_len at
 * finalize), so a slot sized to a partial length would be written past its end
 * by the audio thread's backup-on-write. Callers read 0 as "not settled": size
 * at the cap, and don't resize. */
static int32_t le_track_settled_len(le_track* t) {
  if (load_i32(&t->a_state) == LE_TRACK_RECORDING) return 0;
  return load_i32(&t->lanes[0].a_len);
}

/* Counts every shadow as returned to the pool: the callback drops them. */
static void le_dub_reclaim(le_engine* e, le_track* t) {
  le_image_shadows_back(e, (int32_t)(t - e->tracks));
  t->outstanding_count = 0;
  t->ahead_slot = 0;
}

/* Counts shadow slot [slot] as the callback's. [ahead]: for a take, before it
 * is known whether it needs one. */
static void le_dub_posted(le_track* t, int32_t slot, int ahead) {
  t->outstanding_slots[t->outstanding_count++] = slot;
  if (ahead) {
    t->ahead_slot = slot + 1;
  } else if (t->ahead_slot == slot + 1) {
    t->ahead_slot = 0;
  }
}

/* Whether the callback still holds the lap that the take was given ahead. Its
 * memory was asked for with the take's, so that the first overdub starts however
 * little is free. */
static int le_dub_holds_ahead(const le_track* t) {
  for (int k = 0; k < t->outstanding_count; ++k) {
    if (t->outstanding_slots[k] + 1 == t->ahead_slot) return 1;
  }
  return 0;
}

/* Takes back the shadows that the callback holds for no overdub (SEG-343): they
 * are buffers that no step uses then, which go before any Undo step
 * (le_mem_sweep). One that a command still brings stays posted. */
static void le_dub_collect(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  if (t->outstanding_count == 0 || !le_mem_settled(e, ch) ||
      (le_effective_state(t) != LE_TRACK_EMPTY && le_dub_holds_ahead(t))) {
    return;
  }
  uint32_t idle =
      atomic_exchange_explicit(&t->a_dub_idle, 0u, memory_order_acquire);
  for (; idle != 0; idle >>= LE_DUB_IDLE_BITS) {
    const int32_t slot = (int32_t)(idle & ((1u << LE_DUB_IDLE_BITS) - 1)) - 1;
    for (int k = 0; k < t->outstanding_count; ++k) {
      if (t->outstanding_slots[k] != slot) continue;
      t->outstanding_slots[k] = t->outstanding_slots[--t->outstanding_count];
      break;
    }
  }
}

/* ---- prefaulting what the audio thread writes (#900, rt_alloc.h) ----
 *
 * Pool slots are allocated without touching a page (#906), so each buffer is
 * faulted in on this thread before the command that lets the audio thread
 * write it, by the cheapest means that is still in time:
 *
 *   - a fresh take's live slot: the second of it the take writes first, now
 *     (the head, in since the slot was created, for a take from the loop top;
 *     the second at the playhead for a take over an existing loop), and the
 *     background prefaulter follows the write head from there
 *     (engine_prefault.h);
 *   - a punch-in's live slot: nothing. The take that made the loop wrote all
 *     of [0, loop length), and the callback has been reading it since;
 *   - the shadow a punch-in arms at once: the lane's standby, faulted in in
 *     the background while the track played; on a track without one, the
 *     second where the overdub writes first now and the rest of the loop in
 *     the background (le_prefault_shadow); the spare after it: in the
 *     background too, since it is first written a loop later;
 *   - the cap-sized shadow pre-armed during a take: like the take itself;
 *   - a shadow replenished during a running dub session: synchronously, on
 *     the drain (usually a recycled slot, already resident). */

static int32_t le_head_frames(const le_engine* e) {
  return (e->sample_rate > 0 ? e->sample_rate : 48000) * LE_PREFAULT_HEAD_SECONDS;
}

/* Prefaults [0, frames) of lane [ln]'s slot [slot] now (bounded by its cap). */
static void le_lane_prefault_slot(le_lane* ln, int slot, int32_t frames) {
  if (slot < 0 || ln->pool[slot] == NULL) return;
  if (frames > ln->pool_cap[slot]) frames = ln->pool_cap[slot];
  if (frames > 0) le_rt_prefault(ln->pool[slot], (size_t)frames * sizeof(float));
}

/* How far before the published playhead a write may land: a block of lag in
 * the published position, plus the latency compensation that writes a
 * capture where the player heard it (comp_pos). */
static int32_t le_write_margin(le_engine* e) {
  const int32_t offset = load_i32(&e->a_record_offset);
  return 4096 + (offset > 0 ? offset : 0);
}

/* Faults in now, on this thread, the stretch of [buf] a write head about to
 * start near [at] reaches within a second, [at - margin, at + head), wrapped
 * into [0, wrap). Returns the window's start in [0, wrap), or -1 when the
 * window was the whole of it. */
static int32_t le_prefault_window(le_engine* e, float* buf, int32_t wrap,
                                  int32_t at) {
  const int64_t n = (int64_t)le_head_frames(e) + le_write_margin(e);
  if (n >= wrap) { /* the window is the whole loop */
    le_rt_prefault(buf, (size_t)wrap * sizeof(float));
    return -1;
  }
  int64_t lo = ((int64_t)at - le_write_margin(e)) % wrap;
  if (lo < 0) lo += wrap;
  const int64_t hi = lo + n; /* may pass wrap: the part past it is [0, hi - wrap) */
  le_rt_prefault(buf + lo,
                 (size_t)((hi < wrap ? hi : wrap) - lo) * sizeof(float));
  if (hi > wrap) le_rt_prefault(buf, (size_t)(hi - wrap) * sizeof(float));
  return (int32_t)lo;
}

/* The window around [at] now (le_prefault_window), and the rest of
 * [0, wrap) in the background, on from the window's end and round to its
 * start: the order a forward write head reaches it. Overdub and capture
 * only ever run forward at 1x (le_engine_record refuses a punch-in on a
 * reversed track, and any capture off 1x Speed). */
static void le_prefault_around(le_engine* e, float* buf, int32_t wrap,
                               int32_t at) {
  if (buf == NULL || wrap <= 0) return;
  const int32_t lo = le_prefault_window(e, buf, wrap, at);
  if (lo < 0) return;
  const int64_t n = (int64_t)le_head_frames(e) + le_write_margin(e);
  const int32_t end = (int32_t)((lo + n) % wrap); /* the first frame past it */
  const int64_t head = le_head_frames(e); /* until the write head is there */
  if (end <= lo) {
    le_prefault_range_ahead(e, buf, end, lo, head);
  } else {
    le_prefault_range_ahead(e, buf, end, wrap, head);
    le_prefault_range_ahead(e, buf, 0, lo, head + (wrap - end));
  }
}

/* Prefaults what a fresh take about to start on [channel] writes. Called by
 * le_post_record_image before any RECORD or ARM it publishes on an EMPTY
 * track, which covers every take start: an immediate one, and a quantized,
 * sound-triggered or clock-launched one that the callback fires later.
 * [loop_top]: a quantized arm or a Song/Band handoff, which starts at
 * frame 0.
 *
 * Over an existing loop the take starts at the playhead (a sound-triggered
 * one may fire there at once, and anywhere else only after the prefaulter
 * has covered it). With a fixed multiple K its write head wraps at K loops
 * (engine_process.c, rec_w), so a press near that point writes [0, ...)
 * within the second: the window wraps with it, and the rest of the K loops
 * is filled in the order the head reaches it. In Auto it runs on linearly
 * toward the cap, and the background follows it; what lies before the
 * playhead is only read (silence) once the take is a loop, so it is a
 * separate fill job, never something the follow job walks first. */
static void le_track_prefault_take(le_engine* e, int32_t channel,
                                   int loop_top) {
  le_track* t = &e->tracks[channel];
  const int32_t lanes = le_lanes_active(t);
  const int32_t head = le_head_frames(e);
  const int32_t master = load_i32(&e->a_master_len);
  const int over = master > 0 && !loop_top;
  const int32_t at = over ? load_i32(&e->a_master_pos) : 0;
  const int32_t k = le_effective_multiple(e);
  const int64_t wrap64 = over && k >= 1 ? (int64_t)k * master : 0;
  int32_t from = over ? at - le_write_margin(e) : 0;
  if (from < 0) from = 0;
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    const int live = load_i32(&ln->a_live);
    /* The clean buffer, and the heard image's planes (#1713): the take
     * writes all of them at the same places. */
    float* bufs[1 + LE_HEARD_PLANES];
    const int nb = le_lane_slot_buffers(e, channel, l, live, bufs);
    const int32_t cap = ln->pool_cap[live];
    for (int b = 0; b < nb; ++b) {
      float* buf = bufs[b];
      if (wrap64 > 0 && wrap64 <= cap) {
        le_prefault_around(e, buf, (int32_t)wrap64, at);
        continue;
      }
      if (from >= cap) continue;
      int32_t frames = head;
      if (frames > cap - from) frames = cap - from;
      le_rt_prefault(buf + from, (size_t)frames * sizeof(float));
      le_prefault_follow(e, channel, buf, cap, from + frames);
      if (from > 0) le_prefault_range(e, buf, 0, from);
    }
  }
}

/* Moves lane [ln]'s standby into pool slot [slot] when it is fully faulted in
 * and big enough, freeing what the slot held. Returns whether it did. */
static int le_lane_take_standby(le_engine* e, le_lane* ln, int slot,
                                int32_t want) {
  le_lane_spares* sp = le_lane_spares_of(e, ln);
  if (sp->standby == NULL || sp->standby_cap < want ||
      !atomic_load_explicit(&sp->a_standby_ready, memory_order_acquire)) {
    return 0;
  }
  le_free_audio_buffer(e, ln->pool[slot]);
  ln->pool[slot] = sp->standby;
  ln->pool_cap[slot] = sp->standby_cap;
  sp->standby = NULL;
  sp->standby_cap = 0;
  store_i32(&sp->a_standby_ready, 0);
  return 1;
}

/* Faults in now what an overdub on [channel] writes into [buf] (its loop of
 * [len] frames) while its play position runs over the second from [at] (a
 * block of lag back, for the published position's age): each stretch of
 * play positions is mapped to its write position by the mixer's own
 * le_dub_write_index, so a stretch compensated across a segment boundary
 * lands at the end of that segment, as the callback writes it, and rounded out
 * to the whole chunks an undo layer is filled by. The stretches break where
 * le_dub_write_index's segment or wrap changes: every segment start, and
 * [offset] past it. */
static void le_prefault_dub_second(le_engine* e, int32_t channel, float* buf,
                                   int32_t len, int32_t at) {
  int32_t seg = load_i32(&e->a_clock_seg[channel]);
  if (seg <= 0 || seg > len) seg = len;
  int32_t offset = load_i32(&e->a_record_offset);
  if (offset < 0) offset = 0;
  if (offset >= seg) offset %= seg;
  int64_t p = (int64_t)at - 4096;
  const int64_t end = (int64_t)at + le_head_frames(e);
  if (end - p >= len) { /* the second is the whole loop */
    le_rt_prefault(buf, (size_t)len * sizeof(float));
    return;
  }
  while (p < end) {
    int64_t q = p % len;
    if (q < 0) q += len;
    const int32_t pos = (int32_t)(q % seg);
    const int32_t base = (int32_t)q - pos;
    /* this stretch runs to the next break in its segment */
    int64_t run = (pos < offset ? offset : seg) - pos;
    if (run > end - p) run = end - p;
    if (base + seg > len && run > len - q) run = len - q; /* a short last segment */
    const int32_t w = le_dub_write_index(base, pos, offset, seg);
    const int32_t from = w & ~(LE_DUB_CHUNK - 1);
    int32_t to = (int32_t)((w + run + LE_DUB_CHUNK - 1) & ~(LE_DUB_CHUNK - 1));
    if (to > len) to = len;
    le_rt_prefault(buf + from, (size_t)(to - from) * sizeof(float));
    p += run;
  }
}

/* Prefaults a shadow slot about to be posted. [immediate]: armed for a
 * punch-in now; [urgent]: replenished for a dub session already writing that
 * has no shadow posted, so the next pass boundary arms this one; any other
 * shadow is a spare, first written a whole pass from now, and is faulted in
 * in the background. [standby_mask]: lanes whose buffer is a standby,
 * already faulted in.
 *
 * A punch-in's shadow is written where the overdub writes. The callback
 * publishes, for every track at each block end, where it plays or restarts
 * from when stopped (a_clock_at) and its segment length; what the overdub
 * writes in the second from there is faulted in now
 * (le_prefault_dub_second, through the mixer's le_dub_write_index), and so
 * is the second from the loop top on a stopped track (one that ended by
 * itself restarts there). The rest of the loop is filled in the background,
 * on from the playhead (le_prefault_around). This comes first, whatever the
 * slot's size: a
 * reused cap-sized slot (an earlier pre-arm) is written there too. Faulting
 * all of a shadow in here cost a punch-in on a long multi-lane loop tens of
 * milliseconds before RECORD was posted, and the press is applied when
 * RECORD is, not back-dated. */
static void le_prefault_shadow_buffer(le_engine* e, int32_t channel,
                                      float* buf, int32_t cap, int punch,
                                      int32_t len, int32_t st, int32_t at,
                                      int fast) {
  if (punch && len <= cap) {
    le_prefault_dub_second(e, channel, buf, len, at);
    if (st == LE_TRACK_STOPPED) le_prefault_dub_second(e, channel, buf, len, 0);
    le_prefault_around(e, buf, len, at);
  } else if (cap >= e->max_loop_frames) {
    /* a pre-arm: the head now, the rest ahead of the take */
    const int32_t head = le_head_frames(e);
    le_rt_prefault(buf, (size_t)(head < cap ? head : cap) * sizeof(float));
    le_prefault_follow(e, channel, buf, cap, head);
  } else if (fast || cap <= le_head_frames(e)) {
    le_rt_prefault(buf, (size_t)cap * sizeof(float));
  } else {
    le_prefault_buffer(e, buf, cap, NULL); /* a loop away */
  }
}

/* [heard_standby_mask]: lanes whose heard planes (#1713) for the slot came
 * from their heard standby, already faulted in. */
static void le_prefault_shadow(le_engine* e, int32_t channel, int slot,
                               int immediate, int urgent,
                               uint32_t standby_mask,
                               uint32_t heard_standby_mask) {
  le_track* t = &e->tracks[channel];
  const int32_t lanes = le_lanes_active(t);
  const int32_t len = le_track_settled_len(t);
  const int32_t st = le_effective_state(t);
  const int punch = immediate && len > 0 &&
                    (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING ||
                     st == LE_TRACK_STOPPED);
  const int32_t at = load_i32(&e->a_clock_at[channel]);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    if (ln->pool[slot] == NULL) continue;
    const int32_t cap = ln->pool_cap[slot];
    if (!(standby_mask & (1u << l))) {
      le_prefault_shadow_buffer(e, channel, ln->pool[slot], cap, punch, len,
                                st, at, immediate || urgent);
    }
    float* pl;
    float* pr;
    if ((heard_standby_mask & (1u << l)) ||
        !le_heard_planes(e, channel, l, slot, &pl, &pr)) {
      continue;
    }
    le_prefault_shadow_buffer(e, channel, pl, cap, punch, len, st, at,
                              immediate || urgent);
    le_prefault_shadow_buffer(e, channel, pr, cap, punch, len, st, at,
                              immediate || urgent);
  }
}

/* Faults the buffers of image [slot] of [ch] in for a pass; the memory was asked
 * for. Not where a converted copy brought it all: the callback may be reading
 * that. */
static void le_fill_own(le_engine* e, int32_t ch, int32_t slot) {
  if (!le_own_at(e, ch, slot)->resident) {
    le_prefault_shadow(e, ch, slot, 1, 0, 0, 0);
  }
  le_own_filled(e, ch, slot);
}

/* Readies image [slot] of [ch] for the track to play it next, where it is one
 * at a rate of its own (SEG-288): gives it the buffers a pass writes. The loop
 * plays without them, so the press that starts a pass asks for the memory and
 * faults them in (le_prefault_punch_in). One that was admitted on another image
 * and has not started yet has that done here, in the middle of an edit of [ch]:
 * without the memory the callback drops it (le_own_unwritable). Returns 0 for
 * any other image. */
static int le_ready_own(le_engine* e, int32_t ch, int32_t slot) {
  le_track* t = &e->tracks[ch];
  if (le_own_needs(le_own_at(e, ch, slot)) == NULL) return 0;
  /* Not the one the callback may be reading: it had them first. */
  if (slot != load_i32(&t->lanes[0].a_live)) (void)le_own_open(e, ch, slot);
  if (e->armed[ch] || load_i32(&t->a_pending) ||
      load_i32(&t->a_pending_launch) || !le_commands_applied(e)) {
    const int64_t bytes = le_own_unfilled_bytes(e, ch, slot);
    if (bytes == 0 || le_mem_ask_copy(e, ch, bytes) == LE_OK) {
      le_fill_own(e, ch, slot);
    }
  }
  return 1;
}

/* Faults in image `slot` of every active lane before Undo, Redo or Peel makes
 * it live, where the next pass writes it. A lane that joined after the image
 * was made has no page there yet (SEG-96); the others are already in, and
 * cost next to nothing. A lane may be joining right now, so while a lane count
 * is on its way every lane that holds the image is covered. */
static void le_prefault_image(le_engine* e, le_track* t, int32_t slot,
                              int32_t len) {
  const int32_t ch = (int32_t)(t - e->tracks);
  if (le_ready_own(e, ch, slot)) return;
  const struct le_own_slot* own = le_own_at(e, ch, slot);
  if (own != NULL && own->resident) { /* a copy, which may still play */
    le_own_filled(e, ch, slot);
    return;
  }
  const int32_t lanes = le_lanes_to_prepare(e, ch);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane_prefault_slot(&t->lanes[l], slot, len);
  }
  le_own_filled(e, ch, slot); /* one whose pieces are all made (SEG-288) */
}

/* Whether lane [l] of [ch] has all of its standbys for [want] frames already. */
static int le_standby_kept(le_engine* e, int32_t ch, int32_t l, int32_t want) {
  const le_lane_spares* sp = &e->spares[ch][l];
  const le_heard* h = &e->heard[ch][l];
  const int heard =
      le_heard_has(e, ch, l, load_i32(&e->tracks[ch].lanes[l].a_live));
  return sp->standby != NULL && sp->standby_cap == want &&
         (!heard || (h->standby[0] != NULL && h->standby_cap == want));
}

/* Standby shadows, within LE_STANDBY_BUDGET_BYTES. A standby is the shadow
 * the next punch-in on its track arms at once, faulted in and locked while
 * the track plays. Locked memory nobody may use is the cost, so a standby is
 * kept only where a punch-in is likely: tracks are taken most recently
 * captured first, and each gets its standbys if they fit in what the budget
 * has left; one that does not fit is skipped and the next one tried. Each
 * standby counts at the size it is kept at, which is its loop's layer size:
 * one left over from a longer loop (Divide, an undone Multiply) is released
 * and made again at the new size. A punch-in on any other track takes the
 * fresh-buffer path (le_prefault_shadow). Imported sessions have no captures
 * and keep none.
 *
 * A standby only saves a press some work, so it takes what is free and no
 * step goes for it (SEG-300). */
static void le_keep_standbys(le_engine* e) {
  int order[LE_MAX_TRACKS];
  int n = 0;
  for (int32_t ch = 0; ch < e->track_count; ++ch) order[n++] = ch;
  for (int i = 1; i < n; ++i) { /* most recent capture first */
    const int c = order[i];
    int j = i;
    while (j > 0 && e->capture_seq[order[j - 1]] < e->capture_seq[c]) {
      order[j] = order[j - 1];
      --j;
    }
    order[j] = c;
  }
  size_t used = 0;
  int64_t left = 0; /* le_mem_free, read once a standby is to be made */
  int left_known = 0;
  for (int i = 0; i < n; ++i) {
    const int32_t ch = order[i];
    le_track* t = &e->tracks[ch];
    const int32_t st = le_effective_state(t);
    const int32_t len = le_track_settled_len(t);
    const int has_take = e->capture_seq[ch] > 0 && len > 0 &&
                         (st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED ||
                          st == LE_TRACK_OVERDUBBING);
    const int32_t want = has_take ? le_layer_slot_frames(e, len) : 0;
    const int32_t lanes = le_lanes_active(t);
    /* A lane whose take has a heard image (#1713) keeps its planes'
     * standbys too, at three times the bytes. */
    size_t need = 0;
    int64_t fresh = 0;
    for (int32_t l = 0; l < lanes; ++l) {
      const size_t bytes = le_heard_standby_bytes(e, ch, l, want);
      need += bytes;
      if (!le_standby_kept(e, ch, l, want)) fresh += (int64_t)bytes;
    }
    int keep = has_take && used + need <= LE_STANDBY_BUDGET_BYTES;
    if (keep && fresh > 0) {
      if (!left_known) left = le_mem_free(e);
      left_known = 1;
      keep = left >= fresh;
      if (keep) left -= fresh;
    }
    if (keep) used += need;
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
      le_lane_spares* sp = &e->spares[ch][l];
      le_heard_keep_standby(e, ch, l, keep && l < lanes, want);
      if (!keep || l >= lanes ||
          (sp->standby != NULL && sp->standby_cap != want)) {
        if (sp->standby != NULL) le_lane_release_standby(e, sp);
        if (!keep || l >= lanes) continue;
      }
      if (sp->standby == NULL) {
        sp->standby = (float*)le_rt_alloc((size_t)want * sizeof(float));
        if (sp->standby == NULL) continue;
        sp->standby_cap = want;
        store_i32(&sp->a_standby_ready, 0);
      }
      if (!atomic_load_explicit(&sp->a_standby_ready, memory_order_acquire)) {
        le_prefault_buffer(e, sp->standby, sp->standby_cap, &sp->a_standby_ready);
      }
    }
  }
}

/* Zero spares: an untouched cap-sized mapping on each active lane of an EMPTY
 * track, so a take that needs a zeroed live slot swaps one in on the press
 * (le_prepare_new_capture) instead of mapping it there. No page is touched
 * beyond the header's, so they cost address space, not memory. */
static void le_keep_zero_spares(le_engine* e) {
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    le_track* t = &e->tracks[ch];
    const int empty = le_effective_state(t) == LE_TRACK_EMPTY;
    const int32_t lanes = le_lanes_active(t);
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
      le_lane_spares* sp = &e->spares[ch][l];
      const int want = empty && l < lanes;
      le_heard_keep_zero_spare(e, ch, l, want); /* #1713 */
      if (sp->zero_spare != NULL &&
          (!want || sp->zero_spare_cap != e->max_loop_frames)) {
        le_lane_release_zero_spare(e, sp);
      }
      if (want && sp->zero_spare == NULL) {
        sp->zero_spare = (float*)le_rt_alloc((size_t)e->max_loop_frames *
                                             sizeof(float));
        sp->zero_spare_cap = sp->zero_spare != NULL ? e->max_loop_frames : 0;
      }
    }
  }
}

float* le_lane_take_zeroed_cap(le_engine* e, le_lane* ln) {
  le_lane_spares* sp = le_lane_spares_of(e, ln);
  if (sp->zero_spare != NULL && sp->zero_spare_cap == e->max_loop_frames) {
    float* p = sp->zero_spare;
    sp->zero_spare = NULL;
    sp->zero_spare_cap = 0;
    return p;
  }
  return (float*)le_rt_alloc((size_t)e->max_loop_frames * sizeof(float));
}

/* Frees the pool of every lane past the active count once the lane-count
 * command that removed it has published (the callback no longer reads it)
 * and nothing on it can come back (#595's a_recoverable), so memory a
 * removed lane faulted in and locked does not stay locked (#900). */
static void le_release_removed_lanes(le_engine* e) {
  /* Once per lane-count command: the scan below is every slot of every
   * inactive lane, too much for every drain. A lane skipped because it was
   * still recoverable is freed by a later lane change or configure. */
  if (e->lanes_released_at == e->lane_growth_command ||
      e->lane_growth_command >
          atomic_load_explicit(&e->a_commands_published, memory_order_acquire)) {
    return;
  }
  e->lanes_released_at = e->lane_growth_command;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    le_track* t = &e->tracks[ch];
    /* History can name an inactive lane's slots: an undo or redo restores a
     * topology (Bounce, Peel) together with the slots it played. Only a
     * track with no history, nothing in flight and nothing posted can have
     * its removed lanes freed. */
    if (t->undo_count > 0 || t->redo_count > 0 || t->outstanding_count > 0 ||
        t->clear_restore_pending || t->bounce_inflight != NULL ||
        t->bounce_parked != NULL || t->length_pending ||
        load_i32(&t->a_layer_in_flight)) {
      continue;
    }
    /* Nothing brings an EMPTY track's audio back from here either: images it
     * still holds at a rate of their own (SEG-288) go with the lanes, unless
     * a session being opened has just put them there (its lanes have a length
     * by then, and a cleared track's have none). On any other track the lanes
     * freed below are silent in the one it plays, and the rest wait for their
     * slots to be handed out. */
    if (e->own_count[ch] > 0 && le_effective_state(t) == LE_TRACK_EMPTY &&
        load_i32(&t->lanes[0].a_len) == 0) {
      for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) le_own_drop(e, ch, s);
    }
    for (int32_t l = le_lanes_active(t); l < LE_MAX_LANES; ++l) {
      le_lane* ln = &t->lanes[l];
      if (load_i32(&ln->a_recoverable)) continue;
      /* An attach the callback has not handled may still install into
       * this lane: leave it for a later pass (#1713). */
      if (e->heard[ch][l].attach_slot >= 0) continue;
      for (int i = 0; i < LE_POOL_SLOTS; ++i) {
        if (ln->pool[i] == NULL) continue;
        le_free_audio_buffer(e, ln->pool[i]);
        ln->pool[i] = NULL;
        ln->pool_cap[i] = 0;
      }
      le_heard_free_lane(e, ch, l); /* #1713: the slots' images with them */
    }
  }
}

/* The bytes a new undo layer of [frames] frames takes on [ch], less what pool
 * slot [slot] holds already (-1: count it all) and, with [standby], what the
 * track's standbys do (le_lane_take_standby). */
static int64_t le_shadow_bytes(le_engine* e, int32_t ch, int32_t slot,
                               int32_t frames, int standby) {
  const le_track* t = &e->tracks[ch];
  /* Buffers it was given for an image at a rate of its own (SEG-288) that no
   * pass has written: no memory is in them yet. */
  const uint32_t unfilled = le_own_owed(le_own_at(e, ch, slot));
  int64_t bytes = 0;
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    const le_lane* ln = &t->lanes[l];
    const le_lane_spares* sp = &e->spares[ch][l];
    const le_heard* h = &e->heard[ch][l];
    const int64_t clean = (int64_t)frames * (int64_t)sizeof(float);
    const int64_t heard = (int64_t)le_heard_standby_bytes(e, ch, l, frames) -
                          clean; /* 0 for a take without effects */
    const int there = slot >= 0 && le_slot_reusable(e, ch, l, slot, frames);
    if (there ? (unfilled >> l) & 1u
              : !(standby && sp->standby != NULL && sp->standby_cap >= frames &&
                  atomic_load_explicit(&sp->a_standby_ready,
                                       memory_order_acquire))) {
      bytes += clean;
    }
    if (there && le_heard_has(e, ch, l, slot)
            ? (unfilled >> (LE_MAX_LANES + l)) & 1u
            : !(standby && h->standby[0] != NULL && h->standby_cap == frames &&
                atomic_load_explicit(&h->a_standby_ready[0],
                                     memory_order_acquire) &&
                atomic_load_explicit(&h->a_standby_ready[1],
                                     memory_order_acquire))) {
      bytes += heard;
    }
  }
  return bytes;
}

/* Whether [n] new undo layers of [frames] frames fit on [ch], making room for
 * them if they do not (SEG-300). [redo_count] is how much of the Redo stack
 * still holds its slots. With [immediate] the first of them is the one a new
 * overdub starts on: it takes the standbys, and alone it may cost the newest
 * step. Any other is a spare: it may use the room for sounds, since the track
 * gives it back once the overdub is over (le_dub_collect). The first overdub
 * over an image at a rate of its own (SEG-288) also fills the loop's own
 * buffers, which counts with them; [n] is 0 where that is all. Call it before a
 * slot is chosen: making room may free the very buffer the next slot holds, so
 * then it asks for all of it. */
static int le_shadow_room(le_engine* e, int32_t ch, int32_t frames, int n,
                          int redo_count, int immediate) {
  le_track* t = &e->tracks[ch];
  const int64_t loop =
      le_own_unfilled_bytes(e, ch, load_i32(&t->lanes[0].a_live));
  int evict;
  const int slot = n > 0 ? track_select_slot(e, ch, t->undo_count, redo_count,
                                             t->outstanding_count, &evict)
                         : -1;
  if (slot < 0) n = 0; /* no slot to be had: the caller finds that out */
  const int64_t whole = n > 0 ? le_shadow_bytes(e, ch, -1, frames, 0) : 0;
  const int64_t first =
      n > 0 ? le_shadow_bytes(e, ch, slot, frames, immediate) : 0;
  const int64_t need = loop + first + (n > 1 ? (n - 1) * whole : 0);
  if (immediate && n <= 1) {
    return need == 0 || le_mem_free(e) >= need ||
           le_mem_make_room(e, ch, loop + whole, LE_MEM_OVERDUB);
  }
  return le_mem_free(e) >= need ||
         le_mem_ask(e, ch, loop + n * whole, 0, 0, LE_MEM_LAP) == LE_OK;
}

/* Tops the track's posted shadow slots up to `target` (control thread):
 * acquires a free pool slot, lazily allocates its buffer on every active lane,
 * and posts it via LE_CMD_DUB_SHADOW. Push-then-mutate: the slot only becomes
 * `outstanding` once the ring accepted the command (a lazily allocated buffer
 * stays in the pool either way). The audio thread arms the slot as its next
 * shadow; the ring's release/acquire publishes the fresh buffers, exactly like
 * the fx delay-line pattern.
 *
 * `target` is LE_DUB_SHADOWS (armed + spare) for a running dub session, but 1
 * for a pre-arm during RECORDING: the length is not settled there, so each slot
 * costs the full recording cap, and only the first wrap's pass needs one — its
 * spare arrives from the running session's replenish right after finalize, when
 * the length is settled and the slot is loop-length-quantized. Capped at
 * LE_DUB_SHADOWS. */
static void le_post_dub_shadows(le_engine* engine, int32_t channel,
                                int32_t target) {
  le_track* t = &engine->tracks[channel];
  /* Old callback shadows remain owned until the pending Clear completes, and
   * no slot is taken while a Bounce is in flight (see le_bounce_busy). */
  if (t->clear_restore_pending || t->bounce_inflight) return;
  const int32_t lanes = le_lanes_active(t);
  const int32_t want = le_layer_slot_frames(engine, le_track_settled_len(t));
  const int running =
      atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) != 0;
  const int recording = le_effective_state(t) == LE_TRACK_RECORDING;
  if (target > LE_DUB_SHADOWS) target = LE_DUB_SHADOWS;
  while (t->outstanding_count < target) {
    /* The shadow a punch-in arms at once comes from the standby. */
    const int immediate = !running && !recording && t->outstanding_count == 0;
    /* No memory for it: this lap joins the step before it. A pre-arm of a take
     * whose length is not known yet does not ask. */
    if (le_track_settled_len(t) > 0 &&
        !le_shadow_room(engine, channel, want, 1, t->redo_count, immediate)) {
      return;
    }
    const int slot = track_acquire_slot(engine, channel);
    if (slot < 0) return; /* pool exhausted beyond eviction: skip boundaries */
    int ok = 1;
    uint32_t standby_mask = 0;
    for (int32_t l = 0; l < lanes; ++l) {
      le_lane* ln = &t->lanes[l];
      if (immediate && (ln->pool[slot] == NULL || ln->pool_cap[slot] < want) &&
          le_lane_take_standby(engine, ln, slot, want)) {
        standby_mask |= 1u << l;
      }
      if (!le_lane_ensure_slot(engine, ln, slot, want)) {
        ok = 0; /* OOM: do not post a torn slot */
      }
    }
    if (!ok || !le_own_shadow(engine, channel, slot, want)) return;
    /* The layer's heard image (#1713), where the take has one. */
    const uint32_t heard_standby =
        le_heard_match_shadow(engine, channel, slot, standby_mask);
    le_prefault_shadow(engine, channel, slot, immediate,
                       running && t->outstanding_count == 0, standby_mask,
                       heard_standby);
    le_image_shadow(engine, channel, slot);
    if (le_push_cmd(engine, (le_command){.code = LE_CMD_DUB_SHADOW,
                                         .lanei = {channel, 0, slot}}) !=
        LE_OK) {
      return; /* ring full: try again on the next drain/press */
    }
    le_dub_posted(t, slot, recording || le_track_settled_len(t) == 0);
  }
}

/* Whether a fresh capture on [channel] may need an undo layer as it ends, so
 * its shadow slot is worth pre-arming during RECORDING. Two cases:
 *
 *   - It continues straight into overdub, whose first pass then backs up on
 *     write and retires as its own undo layer instead of merging into the
 *     base: any capture with rec/dub on, and one over a master with a fixed
 *     loop multiple, which ends itself.
 *   - It is a Sync or Band take over a master: what was played past the length
 *     it keeps becomes an overdub (SEG-276), and one that fills the longest
 *     length that fits goes on as an overdub too.
 *
 * A defining capture without rec/dub finalizes to playback and is skipped. A
 * pre-arm is cap-sized, since the length is unknown until finalize, but only
 * the part the take reaches is faulted in (le_prefault_follow): it costs as
 * much memory as the take itself, until the layer is filed or the next overdub
 * uses it.
 *
 * `has_master` comes from the CALLER, never re-read from a_master_len here: a
 * caller that just pushed the internal grid-redefine CLEAR (le_engine_record's
 * fresh-take branch) already knows the capture will be defining, while the
 * atomic stays stale until the audio thread applies that CLEAR — re-reading it
 * would pre-arm exactly the defining capture this gate exists to skip. */
static int le_capture_may_overdub(le_engine* engine, int32_t channel,
                                  int has_master) {
  if (engine->rec_dub) return 1;
  if (!has_master) return 0;
  if (le_effective_multiple(engine) > 0) return 1;
  const int32_t mode = load_i32(&engine->a_looper_mode);
  return mode == LE_LOOPER_MODE_SYNC || mode == LE_LOOPER_MODE_BAND;
}

/* Pushes onto the redo stack, refusing rather than running off the end.
 *
 * Most entries name a distinct pool slot, so live + undo + redo + outstanding <=
 * LE_POOL_SLOTS bounds the stacks implicitly. Two pushes escape that bound by
 * naming the ALREADY-live slot and consuming no new one: undo-to-empty's, and
 * the clear restore point's (#219). Today the totals still fit — LE_DUB_SHADOWS
 * keeps 2 slots outstanding while dubbing, so undo tops out at LE_POOL_SLOTS - 3
 * and redo peaks one index short of the end — but that is a one-slot margin
 * resting on a constant that has nothing to do with undo. Bound it explicitly
 * instead of leaving the arrays safe by coincidence. */
static int le_redo_push(le_track* t, le_hist_entry e) {
  if (t->redo_count >= LE_POOL_SLOTS) return 0;
  e.seq = 0; /* a redo files it again as a new edit (#1707) */
  t->redo_stack[t->redo_count++] = e;
  return 1;
}

/* One undo step on a track that has stacked layers (control thread): swap the
 * live pool index back to the top undo snapshot and push the previous live onto
 * the redo stack — every active lane in lockstep (the one undo span). The
 * caller has verified the track is not capturing and no layer is in flight.
 *
 * The redo push cannot fail here: it moves one entry off the undo stack for the
 * one it adds, so the total is unchanged. Losing the redo step would still beat
 * corrupting the struct, hence the guard rather than an assert.
 *
 * Capture provenance (#1143): the target slot is staged as an immutable image
 * BEFORE it is published, so the callback can name exactly the PCM that became
 * audible at the frame it first mixes it. Staging refusal never refuses the
 * swap (D5); the stem then fails truthfully (323/0).
 *
 * Returns 0, with nothing changed, when a Record that the callback had still to
 * take began its pass meanwhile: a swap under it would leave half of each loop in
 * its layer. */
static int le_pass_runs(le_track* t);
static void le_stage_played_image(le_engine* engine, int32_t channel);
static uint32_t le_stage_source_image(le_engine* engine, int32_t channel,
                                      int32_t slot, int32_t len);
static int32_t le_effective_len(le_track* t);

static int le_undo_swap(le_engine* engine, le_track* t) {
  const le_hist_entry top = t->undo_stack[t->undo_count - 1];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  /* Behind a restore still in the ring the published length is 0. */
  const int32_t len = le_effective_len(t);
  const uint32_t id = le_stage_source_image(
      engine, (int32_t)(t - engine->tracks), top.slot, len);
  if (le_pass_runs(t)) return 0;
  t->undo_count--;
  if (top.kind == LE_HIST_PEEL) {
    /* Undo of a Peel (#1164): the image Peel removed comes back live, and the
     * LAYER it consumed is re-inserted `skipped` entries below the PEEL's
     * position — beneath the PEEL entries that sat above it at peel time — so
     * the stack is exactly what it was before that peel and history stays
     * chronological across repeated peels and later overdubs. PEEL entries
     * that were given up since do not count any more (le_undo_remove). The
     * redo marker (slot -1) re-peels. */
    const int p = t->undo_count;
    const int insert = p - top.skipped;
    for (int k = p; k > insert; --k) t->undo_stack[k] = t->undo_stack[k - 1];
    t->undo_stack[insert] = le_hist_layer(live);
    t->undo_stack[insert].seq = top.layer_seq; /* its own place (#1707) */
    t->undo_count++;
    (void)le_redo_push(t, le_hist_kind_entry(LE_HIST_PEEL, -1, top.skipped));
  } else {
    /* LAYER: the redo entry keeps the kind. */
    (void)le_redo_push(t, le_hist_kind_entry(top.kind, live, 0));
  }
  le_prefault_image(engine, t, top.slot, len);
  le_publish_live_image(engine, t, top.slot, id, 1); /* [R1] undo swap */
  le_publish_undo_depth(t);
  store_i32(&t->a_redo_depth, t->redo_count);
  return 1;
}

/* The Peel motion (#1164), shared by le_engine_peel and the redo of a PEEL
 * marker: removes the LAYER at `idx` (the `skipped` PEEL entries above it
 * shift down one), pushes PEEL{former live, skipped} on top, and publishes
 * the LAYER's slot live on every lane. The stack count is unchanged and every
 * slot stays referenced exactly once (track_select_slot's uniqueness scan).
 * Never allocates or writes PCM: Peel only moves between images that already
 * exist. The target is staged before it is published (#1143) so a running
 * capture replays the swap exactly. Depths and the redo branch are the
 * callers' to settle. Returns 0 where le_undo_swap does. */
static int le_peel_apply(le_engine* engine, le_track* t, int idx,
                          int32_t skipped) {
  const int32_t target = t->undo_stack[idx].slot;
  const int32_t layer_seq = t->undo_stack[idx].seq;
  const int32_t live = load_i32(&t->lanes[0].a_live);
  const uint32_t id = le_stage_source_image(
      engine, (int32_t)(t - engine->tracks), target,
      load_i32(&t->lanes[0].a_len));
  if (le_pass_runs(t)) return 0;
  for (int k = idx + 1; k < t->undo_count; ++k) {
    t->undo_stack[k - 1] = t->undo_stack[k];
  }
  t->undo_stack[t->undo_count - 1] =
      le_hist_kind_entry(LE_HIST_PEEL, live, skipped);
  t->undo_stack[t->undo_count - 1].layer_seq = layer_seq;
  le_prefault_image(engine, t, target, load_i32(&t->lanes[0].a_len));
  le_publish_live_image(engine, t, target, id, 1); /* [R1] peel swap */
  return 1;
}

/* #595: drops every lane's recoverable flag once NOTHING on this track can
 * come back — no live take (len 0), no undo history (which includes a clear
 * restore point: the shadow that keeps a wiped-looking take one undo away),
 * and no redo. Anything short of all three keeps the flags: a stale 1 only
 * declines a lane trim, a wrong 0 lets the trim eat a restorable take (the
 * #594 failure), so every guard errs toward keeping. Called after the history
 * mutations that can only shrink the ways back (redo invalidation, restore-
 * point drops, the plain clear); per-lane granularity comes from the SET side
 * (only writing lanes ever latch), not from here. */
void le_track_drop_recoverable_if_dead(le_track* t) {
  if (load_i32(&t->lanes[0].a_len) > 0) return;
  if (t->undo_count > 0 || t->redo_count > 0) return;
  /* A frozen take's restore point is still to be filed (LE_EVT_CLEAR_FROZEN):
   * the live slot it will name must stay allocated. */
  if (t->clear_restore_pending) return;
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    store_i32(&t->lanes[l].a_recoverable, 0);
  }
}

/* Clears a track's redo history (control thread) — a fresh action (punch-in,
 * new recording, session import) invalidates the resurrect path, including the
 * undone-to-empty length. */
static void le_clear_redo(le_track* t) {
  t->redo_count = 0;
  t->empty_len = 0;
  store_i32(&t->a_redo_depth, 0);
  le_track_drop_recoverable_if_dead(t); /* #595: the resurrect path died */
}


/* Drops a track's clear restore point(s) and the erased take beneath them
 * (control thread). A fresh capture on this track is about to record into the
 * live slot a restore point names (le_begin_empty_capture regrows and the audio
 * thread writes pool[live] in place), so the way back is gone whether or not the
 * bookkeeping admits it — and the layers under the mark belong to the erased
 * take, which the new recording replaces wholesale. Dropping both restores the
 * pre-#219 semantic exactly: after clear-then-record, undo depth is 0. */
static void le_drop_clear_history(le_track* t) {
  /* A frozen take still waiting for its Clear completion
   * is about to be recorded over too: the point can never be filed, and the
   * layers kept beneath it belong to the erased take — they go with it. */
  if (t->clear_restore_pending) {
    t->clear_restore_pending = 0;
    t->undo_count = 0;
    le_publish_undo_depth(t);
    le_track_drop_recoverable_if_dead(t);
    return;
  }
  if (!le_history_is_cleared(t)) return;
  t->undo_count = 0;
  le_publish_undo_depth(t);
  le_track_drop_recoverable_if_dead(t); /* #595: the way back is gone */
}

/* le_effective_state — the track's effective state for control-side decisions
 * — moved to engine_core.h (static inline): the wet-cache scheduler's enqueue
 * gate (engine_cache.c) decides from the same predicate and the two must
 * never diverge. */

/* Marks a successfully posted state-flip command (control thread). */
static void le_mark_state_cmd(le_track* t, int32_t target) {
  t->state_cmds_posted++;
  t->pending_target = target;
  t->pending_len = 0; /* the posters that restore a length set it after */
  t->pending_master_len = 0;
  t->pending_lap = 0;
}

/* Notes the lap a just-marked restore places the take on (#854). */
static void le_mark_restore_anchor(le_track* t, int32_t anchor) {
  t->pending_anchor = anchor;
  t->pending_anchor_cmd = t->state_cmds_posted;
}

/* Marks a successfully posted command that EMPTIES the track: the state flip
 * plus the publication ticket a later fresh capture needs before it may free,
 * regrow or zero this track's PCM (#1146, le_track.empty_command). Called
 * after the push, so commands_posted already counts that command. */
static void le_mark_empty_cmd(le_engine* engine, le_track* t) {
  le_mark_state_cmd(t, LE_TRACK_EMPTY);
  t->empty_command = engine->commands_posted;
}

/* Tickets a successfully posted command that can empty [channel] on the audio
 * thread WITHOUT a state command of its own: a cancellation that reaches a
 * take inside its launch grace (DISARM, STOP_RECORD_CONTROL, CANCEL_COUNT_IN
 * -> handle_record -> apply_undo_to_empty), or a stop/finish that finalizes a
 * RECORDING take which captured nothing (finalize_new_track's void take ->
 * EMPTY). Unconditional on purpose: the control view cannot tell a void take
 * from a kept one (a RECORD posted in the same block still reads EMPTY here),
 * and a ticket on a track that keeps its content is never consulted — the
 * guard reads it only while the track is EMPTY, and the next emptying
 * re-tickets. Called after the push, so commands_posted counts the command. */
static void le_ticket_emptying(le_engine* engine, int32_t channel) {
  if (channel < 0 || channel >= engine->track_count) return;
  engine->tracks[channel].empty_command = engine->commands_posted;
}

/* DISARM empties a track only through its launch: a take inside its grace
 * (handle_record -> apply_undo_to_empty), or a pending launch the count-in may
 * commit before the DISARM applies. An ordinary arm cancellation empties
 * nothing, and must stay re-armable within the same block. */
/* Whether [t] has a launch a press may only cancel: a Count-in deferral
 * pending, or a committed take inside its cancellation grace. Pending first,
 * then grace, both acquire: le_count_in_commit stores the grace (release)
 * before it clears the pending flag (release), so a clear read here implies
 * the grace store is visible — no instant exists where a cancellable launch
 * reads as neither. Every control-side reader of the pair goes through this
 * one helper so none of them re-introduces the relaxed, unordered read. */
static int le_launch_cancellable(le_track* t) {
  return atomic_load_explicit(&t->a_pending_launch, memory_order_acquire) ||
         atomic_load_explicit(&t->a_launch_grace, memory_order_acquire);
}

static void le_ticket_launch_cancel(le_engine* engine, int32_t channel) {
  if (channel < 0 || channel >= engine->track_count) return;
  if (le_launch_cancellable(&engine->tracks[channel])) {
    le_ticket_emptying(engine, channel);
  }
}

/* The master grid a Bounce on [t] is measured against: what an in-flight
 * restore on this track is about to re-establish, else the wire's — the grid
 * twin of le_effective_len. */
static int32_t le_effective_master_len(le_engine* engine, le_track* t) {
  if (t->state_cmds_posted >
          atomic_load_explicit(&t->a_state_acks, memory_order_acquire) &&
      t->pending_master_len > 0) {
    return t->pending_master_len;
  }
  return load_i32(&engine->a_master_len);
}

/* The master grid the rig runs once every posted restore has landed: the
 * wire's, or the master a clear point being restored on any track is about to
 * re-establish while the wire still reads none — the rig-wide twin of
 * le_effective_master_len, for a press that must know whether it defines the
 * grid or records over one (a record behind a queued restore of the only
 * take). */
static int32_t le_rig_effective_master_len(le_engine* engine) {
  /* A posted re-clock (#1168) moves a nonzero master too: measure behind it. */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* o = &engine->tracks[c];
    if (o->length_pending && o->pending_master_len > 0 &&
        o->state_cmds_posted >
            atomic_load_explicit(&o->a_state_acks, memory_order_acquire)) {
      return o->pending_master_len;
    }
  }
  const int32_t wire = load_i32(&engine->a_master_len);
  if (wire > 0) return wire;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* o = &engine->tracks[c];
    if (o->state_cmds_posted >
            atomic_load_explicit(&o->a_state_acks, memory_order_acquire) &&
        o->pending_master_len > 0) {
      return o->pending_master_len;
    }
  }
  return 0;
}

/* The control thread's view of a track's length: what a posted-but-unapplied
 * state command will publish (a restore's take length, an emptying's 0), or
 * the published length once everything posted has been acked — the length
 * twin of le_effective_state, so a decision made in the gap (a clear right
 * behind a restore) measures the take it will find. */
static int32_t le_effective_len(le_track* t) {
  if (t->state_cmds_posted >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
    return t->pending_len;
  }
  return load_i32(&t->lanes[0].a_len);
}

/* The loop length the take behind le_effective_len counts its laps against
 * (le_track_lap): for a restore still in flight, what the callback will give
 * it. */
static int32_t le_effective_lap(le_engine* engine, le_track* t) {
  if (t->state_cmds_posted >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
    /* The Bounce this track receives; a source it clears or brings back
     * reads its own pending lap. */
    if (t->bounce_inflight &&
        t->bounce_inflight->channel == (int32_t)(t - engine->tracks)) {
      return le_bounce_target_lap(engine, t->bounce_inflight);
    }
    return t->pending_lap > 0 ? t->pending_lap
                              : le_rig_effective_master_len(engine);
  }
  return le_track_lap(engine, t);
}

/* What bringing a take of `len` frames back to the EMPTY track [t] makes of
 * the rig's shared loop and of the take's lap, when the rig runs `loop` (0:
 * none): le_restore_track_clock's rule, for the gate and for the posters'
 * view of a restore in flight. `kept` is the take's lap as its history entry
 * holds it, read while the callback has not emptied the track yet; `span` is
 * what the restore command carries. Read before the restore is marked. */
static void le_return_predict(le_engine* engine, le_track* t, int32_t kept,
                              int32_t len, int32_t span, int32_t* loop,
                              int32_t* lap) {
  const int acked = t->state_cmds_posted <=
                    atomic_load_explicit(&t->a_state_acks, memory_order_acquire);
  const int32_t back = acked ? load_i32(&t->a_back_lap) : kept;
  const int32_t wire = load_i32(&engine->a_master_len);
  const int32_t from = wire > 0 ? wire : load_i32(&engine->a_dormant_len);
  if (*loop > 0) {
    *lap = le_returning_lap(back, from, *loop);
    return;
  }
  *lap = span > 0 ? span : len;
  *loop = le_returning_loop(*lap, back, from);
}

/* Defined below with the quantize machinery; needed by the undo-to-empty
 * paths so a pending arm can't fire a surprise recording on an emptied track.
 * Returns the DISARM push result (LE_OK when there was no arm to cancel) —
 * the internal callers discard it, le_engine_cancel_arm reports it. */
static int32_t le_undo_arm(le_engine* engine, int32_t channel);
static int32_t le_post_clock_command(le_engine* engine, int32_t code,
                                       int32_t value);

/* #595: trailing-lane reclaim, defined below but called from the event drain
 * (le_engine_drain_events) as well as the un-route itself. */
static int le_trim_trailing_lanes(le_engine* engine, int32_t channel,
                                   int32_t unrouted_lane);

static int32_t le_restore_clear(le_engine* engine, int32_t channel);
static void le_handle_event(le_engine* engine, const le_command* evt,
                            int replenish);

/* Whether an Undo waits for the Clear it takes back (SEG-311). Until then the
 * track reads EMPTY though its take is about to return: what would start on
 * the empty track, or drop the take's way back, answers LE_ERR_NOT_READY. */
static int le_clear_undo_held(const le_track* t) {
  return t->queued_undo > 0 && le_undo_restores_clear(t);
}

/* Any track's: a start or stop of the whole rig would miss the take that
 * returns, and a press elsewhere would judge the rig without it. */
static int le_any_clear_undo_held(const le_engine* engine) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (le_clear_undo_held(&engine->tracks[c])) return 1;
  }
  return 0;
}

/* A held Undo was accepted and is no command yet: a caller that waits for its
 * presses to land before it saves would save without the take. */
int32_t le_engine_commands_settled(le_engine* engine) {
  return le_commands_applied(engine) && !le_any_clear_undo_held(engine);
}

/* Before a command that would reach the callback ahead of that take: LE_OK once
 * the restore is posted, which this may do. A bad channel is the post's to
 * refuse. */
static int32_t le_clear_undo_settle(le_engine* engine, int32_t channel) {
  if (engine == NULL || channel < 0 || channel >= engine->track_count ||
      !le_clear_undo_held(&engine->tracks[channel])) return LE_OK;
  le_engine_drain_events(engine);
  return le_clear_undo_held(&engine->tracks[channel]) ? LE_ERR_NOT_READY
                                                      : LE_OK;
}

/* The same for a command that acts on, or is judged by, the whole rig. */
static int32_t le_any_clear_undo_settle(le_engine* engine) {
  if (engine == NULL || !le_any_clear_undo_held(engine)) return LE_OK;
  le_engine_drain_events(engine);
  return le_any_clear_undo_held(engine) ? LE_ERR_NOT_READY : LE_OK;
}

/* No stacked layers left: undoing the base recording itself empties the
 * track (pedal/UI see no content) while the redo stack keeps the live slot,
 * so redo can reinstate it layer by layer. The master grid is deliberately
 * kept — redo needs it, and a full reset stays Clear's job. */
static int32_t le_undo_to_empty(le_engine* engine, int32_t channel) {
  le_track* t = &engine->tracks[channel];
  const int32_t st = le_effective_state(t);
  const int32_t len = le_effective_len(t);
  if ((st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) || len <= 0) {
    return LE_ERR_INVALID;
  }
  /* Checked BEFORE the command is posted: an undo-to-empty whose resurrect slot
   * did not make it onto the redo stack would empty the track with no way back —
   * worse than declining the tap. */
  if (t->redo_count >= LE_POOL_SLOTS) return LE_ERR_INVALID;
  /* The lap the take plays from (#854), read before the push: the callback
   * publishes 0 for the track once it is empty. A restore still in the ring
   * has not published its lap yet; the one it was posted with is the take's. */
  le_hist_entry base = le_hist_layer(load_i32(&t->lanes[0].a_live));
  const int restoring =
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire) <
      t->pending_anchor_cmd;
  base.anchor = restoring ? t->pending_anchor : load_i32(&t->a_anchor);
  base.span = le_effective_lap(engine, t); /* SEG-211 */
  le_stage_played_image(engine, channel);
  if (le_push(engine, LE_CMD_UNDO_TO_EMPTY, channel, 0.0f) != LE_OK) {
    return LE_ERR_INVALID;
  }
  /* An emptied track must not have a quantized/auto-record arm still pending —
   * it would fire a surprise fresh recording at the next loop top. */
  le_undo_arm(engine, channel);
  (void)le_redo_push(t, base);
  t->empty_len = len;
  le_mark_empty_cmd(engine, t);
  le_track_set_len(t, 0); /* coherent snapshot before the audio thread applies —
                           * a poll must never see EMPTY with a stale nonzero
                           * length */
  store_i32(&t->a_multiple, 1);
  store_i32(&t->a_sync_divisor, 0); /* B3: coherent-snapshot mirror */
  store_i32(&t->a_redo_depth, t->redo_count);
  return LE_OK;
}

/* Applies undo taps that were queued while a layer was in flight, or behind a
 * Clear the callback had not applied (control thread, called from the event
 * drain once the flight flag cleared). Each queued tap does what a live tap
 * would: it peels one layer, brings a cleared take back, or empties the track
 * past the last stacked layer. */
static void le_apply_queued_undo(le_engine* engine, int32_t channel) {
  le_track* t = &engine->tracks[channel];
  while (t->queued_undo > 0) {
    t->queued_undo--;
    /* A Bounce is undone whole, by le_engine_bounce_recover only (#1202). */
    if (t->undo_count > 0 &&
        t->undo_stack[t->undo_count - 1].group_id != 0) {
      break;
    }
    if (t->undo_count > 0) {
      /* A length edit is undone by a command, never from the drain: the
       * next explicit tap undoes it (#1168). This tap and the rest did
       * nothing, which the host reports. */
      if (t->undo_stack[t->undo_count - 1].kind == LE_HIST_LENGTH) {
        atomic_fetch_add_explicit(&t->a_length_history_refusals, 1u,
                                  memory_order_relaxed);
        break;
      }
      if (le_history_is_cleared(t)) {
        /* Asked before the restore: the callback may apply the rest between
         * the two, and that must not cost the tap. Once it has, what it
         * reported (a sibling's cancelled take) is in the ring: file it. */
#ifdef LE_NATIVE_TESTS
        if (le_test_fade_hook) le_test_fade_hook(engine, 6);
#endif
        const int settled = le_commands_applied(engine);
        /* The tap counts until then: a layer that ends may ask for memory, and
         * a track with an Undo to come gives no step up (le_mem_track_busy). */
        t->queued_undo++;
        le_command evt;
        while (le_ring_pop(&engine->evt_ring, &evt)) {
          le_handle_event(engine, &evt, 1);
        }
        t->queued_undo--;
        if (le_restore_clear(engine, channel) == LE_OK) continue;
        /* Its Clear, or a command posted beside it, is still on its way: the
         * tap waits for the next drain. Refused with everything applied, it is
         * spent as a live tap would be, and the take stays one Undo away. */
        if (!settled) {
          t->queued_undo++;
          return;
        }
        break;
      }
      if (!le_undo_swap(engine, t)) {
        t->queued_undo++; /* for the layer of the pass that runs now */
        return;
      }
      continue;
    }
    (void)le_undo_to_empty(engine, channel);
    break; /* empty now — further queued taps are no-ops */
  }
  t->queued_undo = 0;
}

static int le_live_image_settled(le_track* t);

/* Whether an overdub goes over [t]'s loop, or its layer is not back yet. */
static int le_pass_runs(le_track* t) {
  return le_effective_state(t) == LE_TRACK_OVERDUBBING ||
         atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire);
}

/* Whether nothing writes [ch]'s loop, or begins to without another press: no
 * pass, none that started and ended in presses the callback has still to take,
 * no take about to start, and no tail of the effects to be added. A Record that
 * waits is not looked at. */
static int le_stage_calm_but_armed(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  /* First: what the callback did by then shows in the rest. */
  if (t->record_command > atomic_load_explicit(&e->a_commands_published,
                                               memory_order_acquire)) {
    return 0;
  }
  const int32_t st = le_effective_state(t);
  return st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING &&
         !load_i32(&t->a_pending) && !load_i32(&t->a_pending_launch) &&
         !atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) &&
         !atomic_load_explicit(&t->a_image_writing, memory_order_acquire) &&
         atomic_load_explicit(&e->heard_tail[ch], memory_order_acquire) == NULL;
}

static int le_stage_calm(le_engine* e, int32_t ch) {
  return !e->armed[ch] && le_stage_calm_but_armed(e, ch);
}

static void le_cut_collect(le_engine* engine);

/* Retired-layer persistence (part 5, D-LAYER): has an image written to the
 * performance's folder. From here on the slot's audio stays readable until its
 * file is complete, whatever is done to the slot (engine_image.h). No-op when no
 * capture owns a drain. `kind` is le_staged_layer's.
 *
 * Called from le_handle_retired UNCONDITIONALLY, before its generation check:
 * a generation mismatch there means "this event predates a clear," but the
 * audio genuinely played and was captured into the pool slot right up until
 * that clear — skipping it would silently destroy it, which is exactly the
 * hazard this part exists to close. An image that is dropped (out of memory,
 * or the staging ring itself full — see LE_LAYER_STAGING_RING_CAPACITY)
 * increments a dedicated overrun atomic rather than corrupting state.
 *
 * A layer is written by its own pass alone, which is over. An image the track
 * plays, or is about to, can be written by the callback with no press in
 * between: then what was staged of its slot is copied now, and not at the press
 * (le_post_record_image).
 *
 * Returns 1 once the image is in the staging ring, 0 when nothing was staged
 * (no capture, nothing recorded, or a refusal — which is also counted). */
static int le_stage_layer(le_engine* engine, int32_t channel, int32_t kind,
                          int32_t slot, uint32_t generation,
                          int32_t frame_count, uint32_t restore_id,
                          uint64_t frame) {
  /* A capture owns its worker and ring from before the callback acknowledges
   * the ARM until the DISARM has joined the worker, so a pass that retires in
   * the last armed block is still staged. */
  if (engine->perf.drain == NULL || le_perf_drain_closed(engine->perf.drain)) {
    return 0;
  }
  if (channel < 0 || channel >= engine->track_count) return 0;
  le_track* t = &engine->tracks[channel];
  if (frame_count <= 0) return 0; /* nothing recorded into this slot */

  const uint32_t rev =
      atomic_load_explicit(&t->a_audio_rev, memory_order_acquire);
  const int calm = kind == 0 || le_stage_calm(engine, channel);
  if (calm && kind != 0) {
    le_cut_collect(engine); /* a Clear applied since the last poll */
    le_image_settle(engine, channel);
  }
  le_staged_layer* y = le_image_new(engine, channel, slot, frame_count);
  if (y == NULL) {
    atomic_fetch_add_explicit(&engine->a_perf_layer_overruns, 1u,
                              memory_order_relaxed);
    return 0;
  }
  y->kind = kind;
  y->restore_id = restore_id;
  y->generation = generation;
  y->frame = frame;
  if (!calm) le_image_before_write(engine, channel, slot);

  /* A played image is in the slot the callback may write to: a pass that began
   * meanwhile (a waiting Record that fired) tears the copy. */
  int whole = !y->lost;
  if (kind == 2) {
    atomic_thread_fence(memory_order_acquire);
    whole = whole && le_live_image_settled(t) &&
            atomic_load_explicit(&t->a_audio_rev, memory_order_acquire) == rev;
  }
  if (!whole) {
    le_image_drop(engine, y);
    return 0;
  }

  if (!le_layer_staging_ring_push(&engine->perf.layer_staging_ring, y)) {
    le_image_drop(engine, y);
    atomic_fetch_add_explicit(&engine->a_perf_layer_overruns, 1u,
                              memory_order_relaxed);
    return 0;
  }
  return 1;
}

/* The capture frame the control thread is at, within one buffer. */
static uint64_t le_perf_now(const le_engine* engine) {
  return atomic_load_explicit(&engine->a_perf_frames, memory_order_relaxed);
}

/* Whether [t]'s live slot holds a finished image that nothing is writing: no
 * capture, no pass or punch-out tail in flight, no seam fold to come. */
static int le_live_image_settled(le_track* t) {
  const int32_t st = le_effective_state(t);
  return (st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED) &&
         !atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) &&
         !atomic_load_explicit(&t->a_image_writing, memory_order_acquire);
}

/* Whether the bundle has what [channel] plays already: the live slot is a staged
 * one, or its content is the arm snapshot's or the last one staged here. */
static int le_played_has_file(const le_engine* engine, int32_t channel,
                              int32_t live, uint32_t rev) {
  return atomic_load_explicit(&engine->perf.slot_image[channel][live],
                              memory_order_acquire) != 0 ||
         (engine->perf.played_slot[channel] == live &&
          engine->perf.played_rev[channel] == rev);
}

/* A Record that may overdub [channel] is about to be posted. The undo layer of
 * that pass brings what the track plays to the bundle. Not if the track is
 * replaced before the layer is back: from the press on, the callback may write
 * the loop at any moment, so the image to stage then is started here. It costs
 * no copy, as the writer would read it with what the layer has (engine_image.h).
 * [calm] is le_stage_calm's. */
static void le_keep_played(le_engine* engine, int32_t channel, int calm) {
  if (engine->perf.kept[channel] != NULL) {
    le_image_drop(engine, engine->perf.kept[channel]);
  }
  if (!calm || engine->perf.drain == NULL) return;
  le_track* t = &engine->tracks[channel];
  const uint32_t rev =
      atomic_load_explicit(&t->a_audio_rev, memory_order_acquire);
  const int32_t live = load_i32(&t->lanes[0].a_live);
  const int32_t len = load_i32(&t->lanes[0].a_len);
  const uint32_t results = atomic_load_explicit(
      &engine->perf.a_results[channel], memory_order_acquire);
  if (len <= 0) return;
  if (le_played_has_file(engine, channel, live, rev)) {
    engine->perf.played_results[channel] = results + 1;
    return;
  }
  le_staged_layer* y = le_image_new(engine, channel, live, len);
  if (y == NULL) return;
  y->kind = 2;
  y->generation = results;
  engine->perf.kept[channel] = y;
  engine->perf.kept_rev[channel] = rev;
}

/* Stages the image that le_keep_played started. Returns 0 when there is none of
 * what the track played last. */
static int le_stage_kept(le_engine* engine, int32_t channel, int32_t live) {
  le_staged_layer* y = engine->perf.kept[channel];
  if (y == NULL || y->slot != live || y->lost ||
      y->generation != atomic_load_explicit(&engine->perf.a_results[channel],
                                            memory_order_acquire)) {
    return 0;
  }
  y->frame = le_perf_now(engine);
  engine->perf.kept[channel] = NULL;
  if (!le_layer_staging_ring_push(&engine->perf.layer_staging_ring, y)) {
    le_image_drop(engine, y);
    atomic_fetch_add_explicit(&engine->a_perf_layer_overruns, 1u,
                              memory_order_relaxed);
    return 1;
  }
  engine->perf.played_slot[channel] = live;
  engine->perf.played_rev[channel] = engine->perf.kept_rev[channel];
  engine->perf.played_results[channel] = y->generation + 1;
  return 1;
}

/* Stages what [channel] plays before an operation replaces it (SEG-50): the
 * last pass's result, or a take never overdubbed, is otherwise only in the
 * disarm snapshot, which no longer holds it by then. Nothing to do while the
 * bundle has the image already. While a first pass goes over it, it is the image
 * from before that pass (le_keep_played). Any other track still being written has
 * no finished image to copy; the renderer fails the stem if it needs one. */
static void le_stage_played_image(le_engine* engine, int32_t channel) {
  if (engine->perf.drain == NULL || le_perf_drain_ended(engine->perf.drain)) {
    return;
  }
  le_track* t = &engine->tracks[channel];
  const uint32_t rev =
      atomic_load_explicit(&t->a_audio_rev, memory_order_acquire);
  const int32_t live = load_i32(&t->lanes[0].a_live);
  if (le_played_has_file(engine, channel, live, rev) ||
      le_stage_kept(engine, channel, live) || !le_live_image_settled(t)) {
    return;
  }
  const uint32_t results = atomic_load_explicit(
      &engine->perf.a_results[channel], memory_order_acquire);
  if (le_stage_layer(engine, channel, 2, live, results,
                     load_i32(&t->lanes[0].a_len), 0,
                     le_perf_now(engine))) {
    engine->perf.played_slot[channel] = live;
    engine->perf.played_rev[channel] = rev;
    engine->perf.played_results[channel] = results + 1;
  }
}

static void le_cut_stage(le_engine* engine, le_staged_layer* y,
                         uint32_t results) {
  const int32_t c = y->channel;
  y->generation = results;
  y->frame = le_perf_now(engine);
  engine->perf.played_results[c] = results + 1;
  if (le_layer_staging_ring_push(&engine->perf.layer_staging_ring, y)) return;
  le_image_drop(engine, y);
  atomic_fetch_add_explicit(&engine->a_perf_layer_overruns, 1u,
                            memory_order_relaxed);
}

/* A Clear of [channel], or the performance's Stop, is about to be posted, and an
 * overdub may write the loop until the callback applies it. The layers so far
 * have what the track played before each pass; what it played after the last one
 * is in the loop and in the shadow of the pass that is cut short. Both are kept
 * from here on, at the cost of no copy (le_cut_collect). Returns whether it
 * started an image: a command that is not posted takes it back. */
static int le_cut_expect(le_engine* engine, int32_t channel) {
  le_track* t = &engine->tracks[channel];
  const int32_t len = load_i32(&t->lanes[0].a_len);
  if (engine->perf.drain == NULL || le_perf_drain_closed(engine->perf.drain) ||
      engine->perf.cut[channel] != NULL || len <= 0 ||
      le_effective_state(t) == LE_TRACK_RECORDING ||
      le_stage_calm(engine, channel)) {
    return 0;
  }
  le_staged_layer* y =
      le_image_new(engine, channel, load_i32(&t->lanes[0].a_live), len);
  if (y == NULL) return 0; /* the renderer finds it missing */
  y->kind = 2;
  y->generation = atomic_load_explicit(&engine->perf.a_results[channel],
                                       memory_order_acquire);
  atomic_store_explicit(&t->a_cut, 0u, memory_order_relaxed);
  atomic_store_explicit(&t->a_cut_saved, NULL, memory_order_relaxed);
  le_image_expect_cut(engine, y);
  engine->perf.cut[channel] = y;
  engine->perf.cut_command[channel] = engine->commands_posted + 1;
  return 1;
}

/* The loop of [y] had no pass over it as the performance stopped. Whether it is
 * still that one, and stays so for [y]: a waiting Record may begin by now. */
static int le_cut_untouched(le_engine* engine, le_staged_layer* y) {
  le_track* t = &engine->tracks[y->channel];
  if (!le_stage_calm(engine, y->channel)) {
    le_image_before_write(engine, y->channel, y->slot);
  }
  atomic_thread_fence(memory_order_acquire);
  return !atomic_load_explicit(&y->lost, memory_order_relaxed) &&
         le_live_image_settled(t) &&
         atomic_load_explicit(&t->a_audio_rev, memory_order_acquire) ==
             atomic_load_explicit(&t->a_cut_rev, memory_order_relaxed);
}

/* Hands the images that le_cut_expect started to the writer, once the callback
 * has applied the command. */
static void le_cut_collect(le_engine* engine) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_staged_layer* y = engine->perf.cut[c];
    if (y == NULL) continue;
    const int applied =
        atomic_load_explicit(&engine->a_commands_published,
                             memory_order_acquire) >=
        engine->perf.cut_command[c];
    const uint32_t cut =
        atomic_load_explicit(&engine->tracks[c].a_cut, memory_order_acquire);
    if (cut == 0u && !applied) continue;
    const uint32_t results = cut >> LE_CUT_SHIFT;
    const int pass = (cut & LE_CUT_PASS) != 0u;
    /* Without a pass, and with no result since, the bundle has it. */
    if (cut == 0u || engine->perf.played_results[c] == results + 1 ||
        (!pass && results == y->generation)) {
      engine->perf.cut[c] = NULL;
      le_image_drop(engine, y);
      continue;
    }
    /* What a loop at a rate of its own missed (SEG-288) was noted before the
     * result. */
    int whole = (!pass || (cut & LE_CUT_WHOLE)) &&
                (y->own == NULL || results == y->generation) &&
                le_image_take_cut(engine, y, cut);
    engine->perf.cut[c] = NULL;
    if (whole && !pass && (cut & LE_CUT_RUNS)) {
      whole = le_cut_untouched(engine, y);
    }
    if (whole) {
      le_cut_stage(engine, y, results);
      continue;
    }
    le_image_drop(engine, y);
    atomic_fetch_add_explicit(&engine->a_perf_layer_overruns, 1u,
                              memory_order_relaxed);
  }
}

/* Stages pool slot [slot] of [channel] as a callback-applied source image
 * (#1143, plan section 2.4) and records its id in perf.slot_image. Returns the
 * id, or 0 when nothing was staged: no capture owns a drain (the same gate
 * le_restore_clear used, which includes an ARM still awaiting its callback),
 * the id space is exhausted, or le_stage_layer refused. A 0 entry is
 * what the callback logs as 323/0 when it mixes the slot, so a stem never
 * replays PCM that has no file. The musical operation itself is
 * never refused here (D5). */
static uint32_t le_stage_source_image(le_engine* engine, int32_t channel,
                                      int32_t slot, int32_t len) {
  if (engine->perf.drain == NULL) return 0;
  le_stage_played_image(engine, channel);
  uint32_t id = 0;
  if (engine->perf.next_image_id == UINT32_MAX) {
    atomic_fetch_add_explicit(&engine->a_perf_layer_overruns, 1u,
                              memory_order_relaxed);
  } else {
    id = ++engine->perf.next_image_id;
    if (!le_stage_layer(engine, channel, 1, slot, 0, len, id,
                        le_perf_now(engine))) {
      id = 0;
    }
  }
  atomic_store_explicit(&engine->perf.slot_image[channel][slot], id,
                        memory_order_relaxed);
  return id;
}

/* Shrinks the layer in pool slot [slot] of [ch] to what [len] frames need. */
static void le_shrink_layer(le_engine* engine, int32_t ch, int32_t slot,
                            int32_t len) {
  le_track* t = &engine->tracks[ch];
  int32_t want = le_layer_slot_frames(engine, len);
  const int32_t kept = le_image_keeps(engine, ch, slot);
  if (kept > want) want = kept;
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane_shrink_slot(engine, &t->lanes[l], slot, want);
    le_heard_shrink(engine, ch, l, slot, want);
  }
}

/* Handles one retired-layer event (control thread): returns the slot from the
 * audio thread's hands (`outstanding`) onto the undo stack, right-sizes it, and
 * replenishes the spare while the dub session keeps running. */
static void le_handle_retired(le_engine* engine, const le_command* evt,
                              int replenish) {
  const int32_t ch = evt->evt.channel;
  if (ch < 0 || ch >= engine->track_count) return;
  le_track* t = &engine->tracks[ch];
  le_image_layer_whole(engine, ch, evt->evt.slot);
  const int frozen_predecessor = t->clear_restore_pending &&
      t->dub_generation == t->clear_restore_generation &&
      evt->evt.generation + 1u == t->clear_restore_generation;
  const int current =
      evt->evt.generation == t->dub_generation || frozen_predecessor;
  if (current) le_heard_filed(engine, ch, evt->evt.slot);
  /* A pass that retired outside the capture is no part of it: its slot and
   * generation could match a later retire's. */
  if (evt->evt.frame != LE_RETIRE_UNLOGGED) {
    le_stage_layer(engine, ch, 0, evt->evt.slot, evt->evt.generation,
                   evt->evt.frames, 0, evt->evt.frame);
  }
  le_slot_released(engine, ch, evt->evt.slot); /* SEG-300 */
  if (current) le_own_filed(engine, ch, evt->evt.slot); /* SEG-288 */
  le_hold_moved(engine, ch, evt->evt.slot);
  if (!current) return; /* no current Clear owns this retired era */
  for (int k = 0; k < t->outstanding_count; ++k) {
    if (t->outstanding_slots[k] == evt->evt.slot) {
      t->outstanding_slots[k] = t->outstanding_slots[--t->outstanding_count];
      break;
    }
  }
  /* Right-size a slot that was pre-armed at the recording cap because the loop
   * length was not settled while it was still being recorded (the first wrap's
   * layer, and its spare). The length is settled now and the audio thread has
   * handed the slot back — the retire event IS that hand-off, and the slot is
   * never the live one — so the control thread can shrink it to the same
   * loop-length-quantized size every other layer gets. Without this the cap
   * (30 s by default, up to minutes if the user raised it) would stay pinned
   * per lane for the rest of the session. The retired PCM is preserved: the
   * shrink keeps the leading frames, those a staged image reads among them.
   * An unsettled length (a fresh capture already re-armed this track) skips the
   * resize rather than risk truncating the layer — leaving it oversized is
   * always safe. */
  const int32_t len = le_track_settled_len(t);
  if (len > 0) le_shrink_layer(engine, ch, evt->evt.slot, len);
  /* A fade alone is no step: the one below it is the loop from before the lap
   * it ends, so that step takes it away too (SEG-344). Its slot is free. */
  if (evt->code != LE_EVT_FADE_RETIRED && t->undo_count < LE_POOL_SLOTS) {
    t->undo_stack[t->undo_count++] = le_hist_layer(evt->evt.slot);
    le_publish_undo_depth(t);
  }
  if (replenish && load_i32(&t->a_layer_in_flight)) {
    /* the dub continues: keep armed + spare posted */
    le_post_dub_shadows(engine, ch, LE_DUB_SHADOWS);
  }
}

/* LE_CMD_CANCEL_TAKE landed (le_engine_undo while RECORDING): the audio
 * thread finalized the take at [value] frames and emptied the track, keeping
 * the content in the live slot. File that slot as the redo candidate, exactly
 * as the undo-to-empty path does for a completed take — a redo then plays it
 * immediately (LE_CMD_REDO_FROM_EMPTY). A cancelled take that captured
 * nothing (value 0) leaves nothing to redo. */
static void le_handle_take_cancelled(le_engine* engine, const le_command* evt) {
  const int32_t ch = evt->restore.channel;
  const int32_t len = evt->restore.len;
  if (ch < 0 || ch >= engine->track_count) return;
  le_track* t = &engine->tracks[ch];
  /* A clear or a fresh capture since the cancel was posted owns the slot
   * now; the late event files nothing. */
  if (!t->cancel_pending) return;
  t->cancel_pending = 0;
  if (len <= 0) return;
  /* What the audio thread had still to move into the take (SEG-267). */
  (void)le_fold_finish_held(engine, ch, load_i32(&t->lanes[0].a_live));
  /* The cancel already cleared the redo branch (a fresh take does, at
   * capture start), so the slot goes on an empty stack. */
  le_hist_entry base = le_hist_layer(load_i32(&t->lanes[0].a_live));
  base.anchor = evt->restore.anchor; /* #854 */
  if (!le_redo_push(t, base)) return;
  t->empty_len = len;
  store_i32(&t->a_redo_depth, t->redo_count);
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    store_i32(&t->lanes[l].a_recoverable, 1);
  }
}

static void le_handle_event(le_engine* engine, const le_command* evt,
                            int replenish) {
  switch (evt->code) {
    case LE_EVT_LAYER_RETIRED:
    case LE_EVT_FADE_RETIRED:
      le_handle_retired(engine, evt, replenish);
      break;
    case LE_EVT_TAKE_CANCELLED:
      le_handle_take_cancelled(engine, evt);
      break;
    case LE_EVT_HEARD_TAIL: /* #1713 part 3 */
      le_heard_tail_event(engine, evt);
      break;
    default:
      break;
  }
}

/* Finishes the fold a Clear stopped (SEG-267) on the erased take in [slot],
 * [len] frames long, and files its layer (SEG-276) on the undo stack, which has
 * room left for the Clear's own entry above it. */
static void le_file_held_layer(le_engine* engine, le_track* t, int32_t slot,
                               int32_t len) {
  const int32_t ch = (int32_t)(t - engine->tracks);
  const int32_t layer = le_fold_finish_held(engine, ch, slot);
  if (layer < 0 || t->undo_count >= LE_POOL_SLOTS - 1) return;
  le_shrink_layer(engine, ch, layer, len);
  t->undo_stack[t->undo_count++] = le_hist_layer(layer);
}

/* A latched report is not consumed until the matching control-owned point
 * exists. This includes callback completion between post and finish_clear. */
static void le_collect_clear(le_engine* engine, le_track* t) {
  if (!t->clear_cmd_ack || t->clear_cmd_ack >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) return;
  const uint32_t first = atomic_load_explicit(&t->a_clear_revision, memory_order_seq_cst);
  if (first & 1u) return;
  const uint32_t generation = atomic_load_explicit(&t->a_clear_generation, memory_order_seq_cst);
  const uint32_t bits = atomic_load_explicit(&t->a_clear_fade_amount, memory_order_seq_cst);
  const int32_t len = atomic_load_explicit(&t->a_clear_len, memory_order_seq_cst);
  const int32_t span = atomic_load_explicit(&t->a_clear_span, memory_order_seq_cst);
  const int32_t anchor = atomic_load_explicit(&t->a_clear_anchor, memory_order_seq_cst);
#ifdef LE_NATIVE_TESTS
  if (le_test_fade_hook) le_test_fade_hook(engine, 3);
#endif
  const uint32_t last = atomic_load_explicit(&t->a_clear_revision, memory_order_seq_cst);
  if (first != last || generation != t->clear_restore_generation) return;
  float amount;
  memcpy(&amount, &bits, sizeof(amount));
  if (t->clear_restore_pending) {
    /* Readiness follows every preceding layer retirement. A drain before the
     * acquire could miss one, so collect those layers before placing CLEAR. */
    le_command evt;
    while (le_ring_pop(&engine->evt_ring, &evt)) le_handle_event(engine, &evt, 1);
    if (!t->clear_restore_pending || generation != t->clear_restore_generation) return;
    t->clear_restore_pending = 0;
    if (len <= 0) {
      t->undo_count = 0;
      le_publish_undo_depth(t);
      le_track_drop_recoverable_if_dead(t);
      return;
    }
    /* Each layer owns a distinct pool slot, while the live slot is pinned.
     * Thus even the final in-flight retirement leaves one entry for CLEAR. */
    le_hist_entry e = {0};
    e.kind = LE_HIST_CLEAR;
    e.slot = t->clear_restore_slot;
    e.len = len;
    e.span = span;
    e.anchor = anchor;
    e.state = LE_TRACK_STOPPED;
    e.clear_generation = generation;
    e.fade_amount = amount;
    e.fade_ready = 1;
    le_file_held_layer(engine, t, e.slot, len);
    t->undo_stack[t->undo_count++] = e;
    le_publish_undo_depth(t);
  } else if (le_history_is_cleared(t)) {
    le_hist_entry* e = &t->undo_stack[t->undo_count - 1];
    if (e->clear_generation == generation && !e->fade_ready) {
      /* A Clear while the fold still ran: its layer goes beneath the point. */
      const le_hist_entry point = *e;
      t->undo_count--;
      le_file_held_layer(engine, t, point.slot, point.len);
      e = &t->undo_stack[t->undo_count++];
      *e = point;
      le_publish_undo_depth(t);
      e->fade_amount = amount;
      e->anchor = anchor; /* audio-owned, like the amount (#854) */
      e->span = span;     /* and the lap it was played on (SEG-211) */
      e->fade_ready = 1;
    }
  }
}

/* Length edits (#1168), defined with their admission below. */
static void le_length_collect(le_engine* e, le_track* t);
static int32_t le_length_history(le_engine* e, int32_t ch, int redo);
static int32_t le_length_fit_ctl(le_engine* e, int32_t ch, int32_t len,
                                 int retempo, le_length_fit* fit);
static void le_take_snap_collect(le_engine* e);
static void le_take_snap_prune(le_engine* e);

/* Forgets the arms the callback has fired or dropped: with every command
 * applied, `armed` without a published pending is one of those. A newer wait
 * (le_take_wait_move, SEG-258), an external Stop or a loss (#1228 Part 5) drops
 * one with no press on its track, and until then Speed, Reverse and the clock's
 * source would wait for it. From the snapshot poll, never inside a press, which
 * marks its arm before it posts it. */
void le_arms_collect(le_engine* e) {
  if (!le_commands_applied(e)) return;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (load_i32(&e->tracks[c].a_pending) == 0) e->armed[c] = 0;
  }
}

void le_engine_drain_events(le_engine* engine) {
  le_fx_recipe_collect(engine, 0);
  if (engine == NULL) return;
  le_heard_settle_attaches(engine); /* #1713 */
  le_command evt;
  while (le_ring_pop(&engine->evt_ring, &evt)) {
    le_handle_event(engine, &evt, 1);
  }
  le_heard_tail_poll(engine); /* #1713 part 3 */
  le_take_snap_collect(engine); /* SEG-226 */
  le_take_snap_prune(engine);
  le_bounce_collect(engine);
  le_bounce_groups_settle(engine);
  le_release_removed_lanes(engine);
  if (engine->perf.saving && le_perf_drain_finished(engine->perf.drain)) {
    le_perf_finish(engine);
  }
  le_cut_collect(engine);
  le_image_collect(engine, le_perf_drain_ended(engine->perf.drain));
  le_collect_retired(engine, 0);
  /* Before anything asks for memory. */
  for (int32_t ch = 0; ch < engine->track_count; ++ch) {
    le_dub_collect(engine, ch);
  }
  le_mem_look(engine); /* SEG-300 */
  le_take_follow(engine);
  le_mem_publish(engine);
  le_keep_standbys(engine);
  le_keep_zero_spares(engine);
  /* Queued undo taps apply once their track's flight flag clears. The audio
   * thread pushes the final retire event BEFORE clearing the flag (the push is
   * the release), so after an acquire-load reads 0 one more pop pass is
   * guaranteed to see that event — then the stack is complete and the queued
   * taps peel the layers the user asked for.
   *
   * The same sweep replenishes shadow slots for any in-flight session (armed +
   * spare), and pre-arms ONE for a track that is still RECORDING but bound to
   * run straight into overdub (rec/dub, or a non-defining fixed multiple). The
   * length is not settled mid-capture, so a pre-armed slot is cap-sized
   * (le_post_dub_shadows) — one is all the first wrap needs, and its spare
   * comes from this same sweep's in-flight branch right after finalize, when
   * the slot is loop-length-quantized. Arming BEFORE the finalize->overdub
   * transition is what lets the first wrap's pass back up on write and retire
   * as its own undo layer — instead of running un-backed and merging into the
   * base. A base loop so short it finalizes before this post lands falls back
   * to the merge, the same coherent behaviour as spare starvation. */
  for (int32_t ch = 0; ch < engine->track_count; ++ch) {
    le_track* t = &engine->tracks[ch];
    le_length_collect(engine, t);
    le_collect_clear(engine, t);
    /* A depth held back while a restore was in flight: publish it now that
     * the audio thread has applied the state (see le_publish_undo_depth). */
    if (t->depth_republish &&
        t->state_cmds_posted <=
            atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
      t->depth_republish = 0;
      le_publish_undo_depth(t);
    }
    /* The punch-out latch lives only for the unapplied window: once the
     * track has actually left OVERDUBBING, a later tap must be free to post
     * its own punch-out again. */
    if (t->dub_punch_out_posted &&
        load_i32(&t->a_state) != LE_TRACK_OVERDUBBING) {
      t->dub_punch_out_posted = 0;
    }
    if (!le_heard_attach_pending(engine, ch)) {
      le_own_settle(engine, ch); /* SEG-288 */
    }
    const int in_flight =
        atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire);
    /* Effective state, not raw a_state: a CLEAR / undo-to-empty pushed but not
     * yet applied means this track is about to be EMPTY — arming it would post
     * a slot straight into the clear's path (the same unacked window every
     * control-side decision in this file guards with le_effective_state). An
     * overdub it ends still reads as in flight. */
    const int32_t state = le_effective_state(t);
    const int recording = state == LE_TRACK_RECORDING;
    if (in_flight && state != LE_TRACK_EMPTY) {
      le_post_dub_shadows(engine, ch, LE_DUB_SHADOWS);
    } else if (recording &&
               le_capture_may_overdub(engine, ch,
                                      load_i32(&engine->a_master_len) > 0)) {
      /* The a_master_len read is safe here BECAUSE effective state said
       * RECORDING: that required acquiring the ack of every pending state
       * command, and handle_clear stores its master reset before its ack's
       * release — so a defining capture behind an internal grid-redefine
       * clear always reads 0, never the dead grid's stale length. */
      le_post_dub_shadows(engine, ch, 1);
    }
    if (t->queued_undo <= 0) continue;
    if (in_flight) continue; /* still capturing/draining: keep waiting */
    while (le_ring_pop(&engine->evt_ring, &evt)) {
      le_handle_event(engine, &evt, 1);
    }
    le_apply_queued_undo(engine, ch);
  }
  /* #595: post-drain trailing-lane reclaim. An un-route latched
   * pending_lane_trim; once the audio thread has published the last posted
   * routing command, every un-routed lane's routing is visible, so one
   * trim pass (unrouted_lane == -1, judging purely by published routing) frees
   * the whole trailing run a burst of un-routes left stranded — the immediate
   * trim in le_engine_set_lane_input could only reclaim the last of the burst.
   * A drain before that (the snapshot poll) leaves it pending (SEG-27), and so
   * does a refused structural admission. */
  if (engine->input_routing_command <=
      atomic_load_explicit(&engine->a_commands_published,
                           memory_order_acquire)) {
    for (int32_t ch = 0; ch < engine->track_count; ++ch) {
      if (!engine->tracks[ch].pending_lane_trim) continue;
      engine->tracks[ch].pending_lane_trim =
          !le_trim_trailing_lanes(engine, ch, -1);
    }
  }
  /* Loop-stage wet cache (FX v3 part 2): one scheduler pass per drain —
   * collect finished renders, publish [B5], chunked enqueue copies,
   * debounce + enqueue [B2][B3], enforce the memory cap. No-op until
   * le_cache_init has run.
   *
   * CADENCE CONTRACT: this hook is the cache's ONLY control-thread
   * heartbeat, so cache liveness (renders publishing, cap bytes releasing)
   * requires SOME periodic control-side call into le_engine_drain_events —
   * the app's snapshot poll today, or le_engine_get_lane_cache polling in a
   * headless/test harness. A client that stops calling entirely leaves the
   * cache frozen mid-flight (lanes report RENDERING, bytes stay pinned) —
   * audio is unaffected (live playback continues), but any such client must
   * either keep polling or grow a dedicated pump seam here first. Per-call
   * cost is bounded: the copy step is chunked and every scan is fixed-size
   * with an under-budget early-out. */
  le_own_copy_tick(engine); /* SEG-288 */
  le_own_ahead_tick(engine);
  le_cache_tick(engine);
}

/* Retained reopen (#1140), control-side half — see engine_core.h. The device
 * is closed and the workers are joined, so every field below is owned here;
 * le_engine_reopen_outcome has already ruled out a pending state command, a
 * pending cancel and a pending Clear mailbox. */
void le_perf_stage_ending(le_engine* engine) {
  if (engine->perf.drain == NULL) return;
  le_perf_stage_queued(engine, 0);
  le_cut_collect(engine);
  /* The take ends where the callback did, and a Clear that waited for it never
   * applies: an overdub is cut short here. */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    (void)le_cut_expect(engine, c);
  }
  le_perf_cut_ended(engine);
  le_cut_collect(engine);
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_stage_played_image(engine, c);
  }
}

void le_perf_stage_queued(le_engine* engine, int replenish) {
  le_command evt;
  while (le_ring_pop(&engine->evt_ring, &evt)) {
    le_handle_event(engine, &evt, replenish);
  }
}

void le_engine_reopen_file_retired(le_engine* engine, uint32_t drop_mask) {
  if (engine == NULL) return;
  le_command evt;
  /* Events the audio thread pushed before the loss: file them as usual, but
   * replenish nothing — a shadow posted now would go into a ring the runtime
   * reset is about to re-initialise. */
  while (le_ring_pop(&engine->evt_ring, &evt)) le_handle_event(engine, &evt, 0);
  for (int32_t ch = 0; ch < engine->track_count; ++ch) {
    le_track* t = &engine->tracks[ch];
    if (drop_mask & (1u << ch)) continue; /* dropped whole by the settle */
    le_length_collect(engine, t); /* an applied edit's entry (#1168) */
    /* A Clear that applied in its last block but whose report was never
     * collected: complete its restore point now, while the mailbox and
     * clear_cmd_ack are intact (the runtime reset zeroes both). */
    le_collect_clear(engine, t);
    /* Layers the audio thread could not hand off yet are filed exactly as
     * their retire events would have been, oldest first, so the undo order
     * matches the order the passes were played. There can be TWO: one on its
     * way out and one whose pass ended behind it (le_dub_close). The live slot
     * keeps whatever was written after the second (the same merge spare
     * starvation produces). */
    while (le_engine_reopen_layer(engine, ch)) {
      const le_command synth = {.code = t->dub_retire_fade
                                            ? LE_EVT_FADE_RETIRED
                                            : LE_EVT_LAYER_RETIRED,
                                .evt = {ch, t->dub_retire_slot,
                                        t->dub_gen_audio, t->dub_len,
                                        LE_RETIRE_UNLOGGED}};
      le_handle_retired(engine, &synth, 0);
      t->dub_retire_slot = -1;
    }
    /* The dub session ends with the device: posted-but-unarmed shadows return
     * to the pool, an undo tap queued behind the in-flight layer is dropped
     * with the pass it waited on, and the punch-out latch has nothing left
     * to guard. */
    le_dub_reclaim(engine, t);
    t->queued_undo = 0;
    t->dub_punch_out_posted = 0;
    t->depth_republish = 0;
    t->pending_lane_trim = 0;
    le_publish_undo_depth(t);
  }
}

/* Zeroes every active lane's live buffer (control thread) before a fresh capture
 * over another track's loop, recorded or still recording, so any unrecorded tail
 * of a rounded-up multi-loop length plays as silence. The track is EMPTY, so the
 * audio thread is not reading it. (Defining recordings use record_pos bounds and
 * need none.) */
static void le_prepare_new_capture(le_engine* engine, le_track* t,
                                   uint32_t zeroed) {
  const size_t n = (size_t)engine->max_loop_frames; /* mono */
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    const int live = load_i32(&ln->a_live);
    /* A recording target must hold the full cap: undo may have swapped a
     * loop-length-quantized snapshot slot into a_live. Grow-only-if-allocated:
     * a never-used lane stays lazily NULL (the audio thread's null guard
     * plays/records it as silence, unchanged). The track is EMPTY, so the
     * audio thread never dereferences the slot while it is replaced.
     *
     * Zeroed by replacing it with an untouched mapping (the lane's zero
     * spare, made on an earlier drain) rather than by memset: the kernel's
     * zero pages cost nothing until written, where a memset of the cap
     * faulted in all of it (23 MB at 96 kHz / 60 s) on the press. The old
     * buffer is retired, not unmapped: a callback block that emptied the
     * track on its own may still hold it (le_retire_buffer). What the take
     * writes is prefaulted from the playhead on (le_track_prefault_take and
     * the background prefaulter). memset only if no mapping can be had. */
    if (ln->pool[live] == NULL) continue;
    if (zeroed & (1u << l)) continue; /* this press already swapped one in */
    float* fresh = le_lane_take_zeroed_cap(engine, ln);
    if (fresh != NULL) {
      float* old = ln->pool[live];
      ln->pool[live] = fresh;
      ln->pool_cap[live] = engine->max_loop_frames;
      le_retire_buffer(engine, old); /* freed once the callback lets go */
      continue;
    }
    le_image_before_write(engine, (int32_t)(t - engine->tracks), live);
    if (!le_lane_ensure_slot(engine, ln, live, engine->max_loop_frames)) continue;
    memset(ln->pool[live], 0, n * sizeof(float));
  }
}

/* The effective quantize state for [channel]: its per-track override, or the
 * global default when the track inherits (override < 0). */
static int le_effective_quantize(le_engine* engine, int32_t channel) {
  const le_record_timing_readback timing = le_record_timing_read(engine, 0);
  const int code = timing.track_timing[channel];
  return (code < 0 ? timing.default_timing : code) != 0;
}

/* Cancels a pending quantized arm (control thread): disarms and tells the
 * audio thread to clear the pending flag. Arming creates no undo layer (layers
 * are captured per pass once the overdub actually runs), so there is nothing
 * to reverse. No-op when the track is not armed. */
static int32_t le_drop_arm(le_engine* engine, int32_t channel, int undo) {
  if (!engine->armed[channel]) return LE_OK; /* nothing to cancel */
  engine->armed[channel] = 0;
  /* The push can fail — a full ring (stalled audio callbacks on a lost
   * device) or an unconfigured engine — which leaves a_pending set on the
   * audio thread even though control now reads unarmed. The internal callers
   * are void and have always discarded this; returning it is what lets the
   * public le_engine_cancel_arm tell its caller the arm may still fire. */
  const int32_t rc =
      le_push(engine, LE_CMD_DISARM, channel, undo ? 1.0f : 0.0f);
  if (rc == LE_OK) le_ticket_launch_cancel(engine, channel);
  return rc;
}

/* The player's own cancel: a stop that waited for that arm goes with it. */
static int32_t le_cancel_arm(le_engine* engine, int32_t channel) {
  return le_drop_arm(engine, channel, 0);
}

/* An Undo's: the pass or the take goes, and a stop that waited stays. */
static int32_t le_undo_arm(le_engine* engine, int32_t channel) {
  return le_drop_arm(engine, channel, 1);
}

/* What [t] sounds as while a Bounce is on its way: what it published, since a
 * Bounce waiting for the destination's tail leaves its sources playing
 * (le_bounce_park). Else its effective state. */
static int32_t le_sounding_state(le_track* t) {
  return t->bounce_inflight ? load_i32(&t->a_state) : le_effective_state(t);
}

/* Whether any track is driving the loop clock (playing or capturing). A
 * quantized action can only fire at a loop top if the transport is actually
 * ticking — with everything parked or empty the clock is HELD at the top
 * (advance_transport_frame's idle branch), so a deferred action would wait
 * forever. Callers act immediately instead: the held position IS the top. */
static int le_transport_active(le_engine* engine, int32_t except) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    const int32_t st = le_sounding_state(&engine->tracks[c]);
    if (st == LE_TRACK_PLAYING || st == LE_TRACK_RECORDING ||
        st == LE_TRACK_OVERDUBBING) {
      return 1;
    }
    /* A Play waiting for the loop's top keeps the clock running (SEG-201). */
    const uint64_t wait = atomic_load_explicit(&engine->wait[c].a_wait,
                                               memory_order_relaxed);
    if (c != except && (wait & 0xFFu) == LE_TRACK_WAIT_START) return 1;
  }
  /* So does a section waiting for the one before it, which may have stopped
   * already. */
  const int32_t target =
      (int32_t)(atomic_load_explicit(&engine->a_song_queue,
                                     memory_order_relaxed) & 0x7Fu) - 1;
  return target >= 0 && target != except;
}

/* Whether rhythm track [c] records a first take that no posted press ends: a
 * finish is a grid arm still pending, or a command the callback has not
 * applied yet (le_ticket_emptying). */
static int le_rhythm_take_open(le_engine* engine, int32_t c) {
  le_track* t = &engine->tracks[c];
  if (le_section(engine, c) || le_sounding_state(t) != LE_TRACK_RECORDING) {
    return 0;
  }
  if (engine->armed[c] && engine->armed_trigger[c] == 0 &&
      load_i32(&t->a_pending)) {
    return 0;
  }
  return t->empty_command <=
         atomic_load_explicit(&engine->a_commands_published,
                              memory_order_acquire);
}

/* Whether a Record on [channel] waits for the sounding section's end
 * (#1323): a Song section, or a Band section, that is empty or stopped with
 * a take while another section plays, overdubs or records. A Band rhythm
 * track is never the section it waits for. -1 when it would wait but another
 * section than the one it waits for is capturing, or a rhythm track records
 * its first take: the callback refuses that request
 * (le_handoff_capture_elsewhere), so the press is refused here. */
static int le_handoff_waits(le_engine* engine, int32_t channel) {
  if (!le_section(engine, channel)) return 0;
  le_track* t = &engine->tracks[channel];
  const int32_t st = le_effective_state(t);
  if (st != LE_TRACK_EMPTY &&
      !(st == LE_TRACK_STOPPED && le_effective_len(t) > 0)) {
    return 0;
  }
  int waits = 0;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (c == channel || !le_section(engine, c)) continue;
    const int32_t other = le_sounding_state(&engine->tracks[c]);
    const int capturing =
        other == LE_TRACK_OVERDUBBING || other == LE_TRACK_RECORDING;
    if (waits && capturing) return -1; /* the lowest sounding is the source */
    if (capturing || other == LE_TRACK_PLAYING) waits = 1;
  }
  for (int32_t c = 0; waits && c < engine->track_count; ++c) {
    if (le_rhythm_take_open(engine, c)) return -1;
  }
  return waits;
}

/* Whether [channel]'s pending arm is a waiting handoff Record: armed as one,
 * or a grid arm the callback turned into one because a section sounded by
 * its top (pending_trigger 3, engine_process.c). */
static int le_handoff_arm(le_engine* engine, int32_t channel) {
  return engine->armed_trigger[channel] == 3 ||
         load_i32(&engine->tracks[channel].a_pending_trigger) == 3;
}

/* Whether a Record on [channel] takes the handoff path: its own handoff arm
 * is pending (a second press cancels it), or no other trigger's arm is and
 * it would wait (le_handoff_waits; -1 when that request is refused). Another
 * trigger's pending arm keeps its own rules, so a second press still cancels
 * a grid or Sound arm. */
static int le_handoff_record(le_engine* engine, int32_t channel) {
  if (engine->armed[channel] && load_i32(&engine->tracks[channel].a_pending)) {
    return le_handoff_arm(engine, channel);
  }
  return le_handoff_waits(engine, channel);
}

/* Whether the kept master grid is still needed by any track OTHER than
 * [channel]: content (or a pending length), an undo history, or an
 * undone-to-empty redo history that would resurrect onto that grid. When
 * nothing needs it, a fresh recording is free to redefine the tempo. */
static int le_grid_still_needed(le_engine* engine, int32_t channel) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* o = &engine->tracks[c];
    if (c == channel) continue;
    if (le_effective_state(o) != LE_TRACK_EMPTY) return 1;
    if (load_i32(&o->lanes[0].a_len) > 0) return 1;
    /* A cleared sibling's history does NOT hold the grid: its restore point
     * yields to this fresh recording (le_drop_clear_history runs when the take
     * starts), exactly as the pre-#219 clear — which reset the stack outright —
     * left nothing here to find. Counting it would lock the new loop to the
     * dead tempo, the very ghost-grid bug this function exists to prevent. */
    if (le_history_is_cleared(o)) continue;
    if (o->undo_count > 0 || o->redo_count > 0 || o->empty_len > 0) return 1;
  }
  return 0;
}

/* One-time bookkeeping for a capture starting (or arming) on an EMPTY track
 * (control thread): a fresh take invalidates redo history (including the
 * undone-to-empty resurrect length), cancels queued undo taps, and unmutes
 * every active lane so the new recording is always audible — a Stop-muted or
 * cleared track never records into silence. The mute commands ride the ring so
 * they order before the record/arm command that follows.
 *
 * NO shadow slots are posted here: the loop length is unknown until finalize,
 * so a slot allocated now would have to be recording-cap-sized — defeating the
 * loop-length quantization. Instead the capture start DROPS any leftover armed
 * slots audio-side (handle_record's EMPTY case; they may be sized for a
 * previous, shorter loop) and `outstanding` is reclaimed here — safe because
 * an EMPTY track can have no layer in flight, hence no retire events to
 * mis-attribute, and nothing re-posts this track's slots until content exists.
 * A capture that runs straight into overdub (rec/dub, fixed multiple) instead
 * gets cap-sized slots pre-armed after the RECORD command (le_engine_record) or
 * by the RECORDING branch of le_engine_drain_events, so they are in hand at the
 * finalize->overdub transition and the first wrap's pass backs up on write as
 * its own undo layer. Only if the loop finalizes before that post lands does
 * the first pass go un-backed and merge into the next boundary — coherent,
 * never torn, the spare-starvation fallback. */
static void le_begin_empty_capture(le_engine* engine, int32_t channel,
                                   int defer_mix, int zeroing_follows) {
  le_track* t = &engine->tracks[channel];
  le_clear_redo(t);
  /* Same invalidation, one level up: a fresh take also kills any way back to a
   * cleared one, because the loop below regrows pool[live] and the audio thread
   * then records into that very slot — the one a restore point names. */
  le_drop_clear_history(t);
  t->queued_undo = 0;
  t->cancel_pending = 0; /* a new take supersedes a cancelled one's redo */
  /* #1143: the regrow below, le_prepare_new_capture's zero and the recording
   * itself rewrite pool slots whose content an earlier admission may have
   * staged; the next slot this track makes live is a fresh take. */
  le_forget_slot_images(engine, channel);
  engine->empty_ticket[channel] = 0; /* SEG-300: the buffer is in use again */
  engine->empty_clean[channel] = 0;
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    /* A fresh capture can grow to the recording cap, but undo may have left a
     * loop-length-quantized snapshot slot live — regrow it first
     * (grow-only-if-allocated: never-used lanes stay lazily NULL). Safe here:
     * the track is (effectively) EMPTY, so the audio thread reads the pointer
     * but never dereferences it, and the RECORD/ARM command that changes that
     * is only pushed after this returns (ring FIFO). Same pattern as
     * le_engine_set_lane_count's live-lane allocation. */
    le_lane* ln = &t->lanes[l];
    const int live = load_i32(&ln->a_live);
    /* [zeroing_follows]: le_prepare_new_capture replaces the slot with a
     * zeroed cap-sized one right after this, so regrowing it here would map
     * a second buffer on the press only to retire it. */
    if (!zeroing_follows && ln->pool[live] != NULL &&
        (ln->pool_cap[live] < engine->max_loop_frames ||
         t->held[live] != 0)) { /* a save still reads the old take */
      float* fresh = le_lane_take_zeroed_cap(engine, ln);
      if (fresh != NULL) { /* the old one is retired: see le_retire_buffer */
        float* old = ln->pool[live];
        ln->pool[live] = fresh;
        ln->pool_cap[live] = engine->max_loop_frames;
        le_retire_buffer(engine, old);
      }
    }
    if (!defer_mix) le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_MUTE,
                                     .lanef = {channel, l, 0.0f}});
  }
  le_dub_reclaim(engine, t); /* reclaim; audio drops its armed slots at start */
}

/* How many shadows a punch-in on [t] posts on the press: the armed one, and
 * the spare after it only when the loop is short. On a loop longer than a
 * second the spare is first written a loop from now, so it is left to the
 * next drain, whose dub-session top-up (le_engine_drain_events) maps and
 * posts it once the pass has started: mapping 8 lanes of it on the press
 * cost milliseconds while the prefaulter held mmap_lock. While the layer of
 * the pass before is still on its way out, that one is outstanding too and
 * the new pass needs the other. */
static int32_t le_punch_in_shadows(le_engine* e, le_track* t) {
  return le_track_settled_len(t) > le_head_frames(e) &&
                 !atomic_load_explicit(&t->a_layer_in_flight,
                                       memory_order_acquire)
             ? 1
             : LE_DUB_SHADOWS;
}

/* Faults in, for a punch-in now, what it writes that is there already. The
 * shadows it finds posted: one posted for a Sync or Band take that needed none
 * (le_capture_may_overdub), of which only the part that take reached is, or the
 * spare of a dub session whose last layer is still on its way out, which was
 * meant for a loop from then. And the live slot of a take at a rate of its own
 * (SEG-288), which was played from its image so far (le_fill_own): the memory
 * for it was asked for (le_admit_punch_in). */
static void le_prefault_punch_in(le_engine* e, int32_t channel) {
  le_track* t = &e->tracks[channel];
  if (t->clear_restore_pending) return;
  const int32_t live = load_i32(&t->lanes[0].a_live);
  const struct le_own_slot* own = le_own_at(e, channel, live);
  if (le_own_needs(own) != NULL || le_own_owed(own) != 0u) {
    le_fill_own(e, channel, live);
  }
  for (int k = 0; k < t->outstanding_count; ++k) {
    le_prefault_shadow(e, channel, t->outstanding_slots[k], 1, 0, 0, 0);
  }
}

/* One-time bookkeeping for an overdub punch-in (or arm) over existing content
 * (control thread): invalidates redo, cancels queued undo taps, and supplies
 * the audio thread's shadow slots for per-pass layer capture. No snapshot is
 * copied here — the first pass's backup-on-write captures the pre-dub content
 * incrementally on the audio thread. */
static void le_begin_punch_in(le_engine* engine, int32_t channel, int defer_shadows) {
  le_track* t = &engine->tracks[channel];
  /* Part 5 (D-LAYER): le_clear_redo below discards redo_stack's slot
   * references — the redo-invalidation hazard (undo, then a fresh punch-in)
   * the plan calls out by name. The caller (le_engine_record) already drained
   * once at its own top, but a previous dub session's tail can still be
   * draining/retiring asynchronously (a_layer_in_flight can outlive the
   * state's return to PLAYING/STOPPED, which is this function's own
   * precondition) — so a fresh retire event could have landed in evt_ring in
   * the interim. Draining again here, immediately before the discard,
   * shrinks that window from "however long since the last poll" to the
   * handful of instructions in between (it can't be fully closed without
   * blocking on the audio thread, which this control-thread-only fix
   * deliberately does not do — see le_stage_layer, which persists
   * the event's PCM regardless of by the time it IS drained). */
  if (!defer_shadows) le_engine_drain_events(engine);
  le_clear_redo(t);
  t->queued_undo = 0;
  if (!defer_shadows) {
    le_prefault_punch_in(engine, channel);
    le_post_dub_shadows(engine, channel, le_punch_in_shadows(engine, t));
  }
}

/* Sole producer: the consumer can only increase available capacity. Checking
 * before preparation reserves this bounded sequence without a lock or a
 * callback-side allocation. Ring indices are monotonic, not masked offsets. */
static int le_record_capacity(le_engine* e, size_t required) {
  const size_t tail = atomic_load_explicit(&e->ring.tail, memory_order_relaxed);
  const size_t head = atomic_load_explicit(&e->ring.head, memory_order_acquire);
  return required <= e->ring.capacity - 1 - (tail - head);
}

/* Prepare the first shadow of a fresh capture, including a deferred arm. Both the live
 * recording buffer and this shadow must fit the unknown final loop length.
 * Allocate detached replacements first: refusal cannot destroy a redo/clear
 * restore point, or leave one lane of a stereo capture prepared alone. */
static int le_prepare_image_capture(le_engine* e, int32_t channel,
                                    uint32_t* zeroed) {
  le_track* t = &e->tracks[channel];
  const int live = load_i32(&t->lanes[0].a_live);
  /* Live and outstanding slots are excluded; history is not — the same
   * selection le_record_impl previewed before admitting this preparation. When
   * a block has ended since, it may be a slot that waited for that block: the
   * callback has let go of it, and nothing else had it meanwhile. */
  int evict;
  const int shadow =
      track_select_slot(e, channel, 0, 0, t->outstanding_count, &evict);
  if (shadow < 0) return -1;
  const int slots[2] = {live, shadow};
  const int lanes = le_lanes_active(t);
  float* allocated[2][LE_MAX_LANES] = {{0}};
  for (int n = 0; n < 2; ++n) {
    for (int l = 0; l < lanes; ++l) {
      const le_lane* ln = &t->lanes[l];
      const int slot = slots[n];
      if (le_slot_reusable(e, channel, l, slot, e->max_loop_frames) &&
          !(n == 0 && t->held[slot] != 0)) /* a save still reads it */
        continue;
      /* The live slot gets the lane's zero spare (an untouched mapping
       * made on an earlier drain), so the press maps nothing for it. It may
       * have no buffer at all: see le_prepare_live_buffers. */
      allocated[n][l] =
          n == 0 ? le_lane_take_zeroed_cap(e, &t->lanes[l])
                 : (float*)le_rt_alloc((size_t)e->max_loop_frames * sizeof(float));
      if (!allocated[n][l]) goto refused;
    }
  }
  le_hold_lose(e, channel, shadow);
  for (int n = 0; n < 2; ++n) {
    le_own_drop(e, channel, slots[n]);
    if (n == 1) le_image_part(e, channel, shadow);
    for (int l = 0; l < lanes; ++l) {
      if (!allocated[n][l]) continue;
      le_lane* ln = &t->lanes[l];
      if (n == 0) { /* the live slot: the callback may still hold it */
        le_retire_buffer(e, ln->pool[slots[n]]);
        *zeroed |= 1u << l; /* zeros: le_prepare_new_capture keeps it */
      } else {
        le_free_audio_buffer(e, ln->pool[slots[n]]);
      }
      ln->pool[slots[n]] = allocated[n][l];
      ln->pool_cap[slots[n]] = e->max_loop_frames;
    }
  }
  return shadow;

refused:
  for (int n = 0; n < 2; ++n)
    for (int l = 0; l < lanes; ++l) le_rt_free(allocated[n][l]);
  return -1;
}

/* Before a fresh capture on EMPTY [channel]: a zeroed buffer of the whole cap
 * for every active lane whose live slot has none, marked in *zeroed, so that
 * no lane's take is lost. That is a slot that is, or was, an image at a rate of
 * its own alone (SEG-288): an import into the track was never finished, or the
 * memory for the slot's buffers could not be had (le_own_open). The image goes.
 * All or nothing: 0 when the memory cannot be had, with the take still in place
 * for its Redo. */
static int le_prepare_live_buffers(le_engine* e, int32_t channel,
                                   uint32_t* zeroed) {
  le_track* t = &e->tracks[channel];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  const int32_t lanes = le_lanes_active(t);
  float* fresh[LE_MAX_LANES] = {0};
  for (int32_t l = 0; l < lanes; ++l) {
    if (t->lanes[l].pool[live] != NULL) continue;
    fresh[l] = le_lane_take_zeroed_cap(e, &t->lanes[l]);
    if (fresh[l] == NULL) {
      while (l-- > 0) le_rt_free(fresh[l]);
      return 0;
    }
  }
  le_own_drop(e, channel, live);
  for (int32_t l = 0; l < lanes; ++l) {
    if (fresh[l] == NULL) continue;
    t->lanes[l].pool[live] = fresh[l];
    t->lanes[l].pool_cap[live] = e->max_loop_frames;
    *zeroed |= 1u << l;
  }
  return 1;
}

/* Prepare every initial punch-in shadow before publishing RECORD/ARM. No
 * history is discarded and no pool buffer is replaced until both the complete
 * command sequence and every required allocation can succeed. After this
 * returns success the caller must post exactly its reserved record command;
 * it must not drain events or enqueue unrelated commands in between.
 * LE_ERR_CAPACITY without the memory for its first step. */
static int32_t le_prepare_image_punch_in(le_engine* e, int32_t channel) {
  le_track* t = &e->tracks[channel];
  const int posted = le_punch_in_shadows(e, t); /* the spare: see there */
  int missing =
      t->outstanding_count < posted ? posted - t->outstanding_count : 0;
  if (!le_record_capacity(e, (size_t)missing + 1)) return LE_ERR_INVALID;
  const int lanes = le_lanes_active(t);
  const int want = le_layer_slot_frames(e, le_track_settled_len(t));
  /* A layer of its own it has to have, besides the one of the pass before that
   * is still [going] out. Without memory for the spare it starts without one,
   * and the next drain asks again. Its Redo steps count as gone: the overdub
   * ends them (SEG-300). */
  const int going = t->outstanding_count > 0 &&
                    atomic_load_explicit(&t->a_layer_in_flight,
                                         memory_order_acquire);
  /* The loop itself must be writable too, whatever steps it has already. */
  const int fills =
      le_own_unwritable(e, channel, load_i32(&t->lanes[0].a_live));
  while ((missing > 0 || fills) &&
         !le_shadow_room(e, channel, want, missing, 0,
                         missing == 0 || t->outstanding_count == going)) {
    if (missing == 0 || --missing + t->outstanding_count <= going) {
      return LE_ERR_CAPACITY;
    }
  }
  /* 1: a step has it, 2: it cannot be had, 3: only a save still reads it
   * (track_select_slot has the order). */
  unsigned char used[LE_POOL_SLOTS] = {0};
  for (int i = 0; i < LE_POOL_SLOTS; ++i) {
    if (t->held[i] != 0) used[i] = le_hold_keeps(e, channel, i) ? 2 : 3;
    if (le_image_pinned(t, i)) used[i] = 2;
    /* This block may still play it: not free yet, as in track_select_slot. */
    if (!le_block_over(e, e->slot_ticket[channel][i])) used[i] = 2;
  }
  used[load_i32(&t->lanes[0].a_live)] = 2;
  for (int i = 0; i < t->outstanding_count; ++i)
    used[t->outstanding_slots[i]] = 2;
  for (int i = 0; i < t->undo_count; ++i)
    if (used[t->undo_stack[i].slot] != 2) used[t->undo_stack[i].slot] = 1;
  /* Redo slots are available at successful punch-in, but their original
   * contents remain untouched if preparation fails. Prefer these/free slots
   * to evicting undo. Select an oldest layer only when the pool is full. */
  int slots[LE_DUB_SHADOWS];
  float* allocated[LE_DUB_SHADOWS][LE_MAX_LANES] = {{0}};
  for (int n = 0; n < missing; ++n) {
    int slot = -1;
    for (int i = 0; i < LE_POOL_SLOTS; ++i)
      if (!used[i]) { slot = i; break; }
    for (int i = 0; i < LE_POOL_SLOTS && slot < 0; ++i)
      if (used[i] == 3) slot = i;
    if (slot < 0) {
      for (int i = 0; i < t->undo_count; ++i) {
        const le_hist_entry entry = t->undo_stack[i];
        if (used[entry.slot] == 1 && entry.kind != LE_HIST_CLEAR) {
          slot = entry.slot;
          break;
        }
      }
    }
    if (slot < 0) goto refused;
    slots[n] = slot;
    used[slot] = 2;
    for (int l = 0; l < lanes; ++l) {
      const le_lane* ln = &t->lanes[l];
      if (le_slot_reusable(e, channel, l, slot, want)) continue;
      allocated[n][l] = (float*)le_rt_alloc((size_t)want * sizeof(float));
      if (!allocated[n][l]) goto refused;
    }
  }
  le_clear_redo(t);
  t->queued_undo = 0;
  le_prefault_punch_in(e, channel);
  for (int n = 0; n < missing; ++n) {
    const int slot = slots[n];
    for (int i = 0; i < t->undo_count; ++i) {
      if (t->undo_stack[i].slot != slot) continue;
      le_undo_remove(t, i, 1);
      break;
    }
    le_hold_lose(e, channel, slot);
    /* What the pass writes at once: the first, or the one after the layer
     * that is still on its way out. */
    const int immediate =
        t->outstanding_count == 0 || load_i32(&t->a_layer_in_flight);
    uint32_t standby_mask = 0;
    le_own_drop(e, channel, slot);
    le_image_part(e, channel, slot);
    for (int l = 0; l < lanes; ++l) {
      if (!allocated[n][l]) continue;
      le_lane* ln = &t->lanes[l];
      if (immediate && le_lane_take_standby(e, ln, slot, want)) {
        le_rt_free(allocated[n][l]); /* the standby serves instead */
        standby_mask |= 1u << l;
        continue;
      }
      le_free_audio_buffer(e, ln->pool[slot]);
      ln->pool[slot] = allocated[n][l];
      ln->pool_cap[slot] = want;
    }
    /* Without the few bytes this takes the slot is not posted, and the pass
     * runs without it, as in le_post_dub_shadows. */
    if (!le_own_shadow(e, channel, slot, want)) continue;
    /* The layer's heard image (#1713), where the take has one. */
    const uint32_t heard_standby =
        le_heard_match_shadow(e, channel, slot, standby_mask);
    /* Capacity for ALL shadows plus the final action was proven before any
     * mutation. Shadows precede capture, even if the callback drains now. */
    le_prefault_shadow(e, channel, slot, immediate, 0, standby_mask,
                       heard_standby);
    le_image_shadow(e, channel, slot);
    le_dub_posted(t, slot, 0);
    /* Handed out for new PCM: no key names it any more (a_src_key). */
    atomic_store_explicit(&t->a_slot_key[slot], 0u, memory_order_relaxed);
    (void)le_push_cmd(e, (le_command){.code = LE_CMD_DUB_SHADOW,
                                    .lanei = {channel, 0, slot}});
  }
  le_publish_undo_depth(t);
  return LE_OK;

refused:
  for (int n = 0; n < LE_DUB_SHADOWS; ++n)
    for (int l = 0; l < lanes; ++l) le_rt_free(allocated[n][l]);
  return LE_ERR_CAPACITY;
}

/* Whether an overdub of [channel]'s loop has the memory it cannot do without,
 * before anything is changed: a press with [image] its first step, any press the
 * buffers of a loop that has been played from an image at a rate of its own so
 * far (SEG-288). LE_ERR_CAPACITY when it does not. */
static int32_t le_admit_punch_in(le_engine* e, int32_t channel,
                                 const le_record_image* image) {
  if (image) return le_prepare_image_punch_in(e, channel);
  const int32_t live = load_i32(&e->tracks[channel].lanes[0].a_live);
  return !(le_own_unwritable(e, channel, live) ||
           le_own_owed(le_own_at(e, channel, live)) != 0u) ||
                 le_shadow_room(e, channel, 0, 0, 0, 1)
             ? LE_OK
             : LE_ERR_CAPACITY;
}

static int le_mix_float(float value, float min, float max) {
  return isfinite(value) && value >= min && value <= max;
}

int le_mix_valid(const le_engine* e, const le_mix_settings* mix) {
  if (!e || !mix || mix->revision == 0) return 0;
  const uint32_t outputs = (1u << LE_MAX_OUTPUT_BUSES) - 1u;
  if ((mix->output_mask & ~outputs) ||
      ((mix->output_muted | mix->output_mono) & ~mix->output_mask)) return 0;
  for (int i = 0; i < LE_MAX_OUTPUT_BUSES; ++i) {
    if ((mix->output_mask & (1u << i)) &&
        (!le_mix_float(mix->output_level[i], 0, 1) ||
         !le_mix_float(mix->output_balance[i], -1, 1))) return 0;
  }
  const uint32_t tracks = (1u << e->track_count) - 1u;
  if (mix->track_gain_mask & ~tracks) return 0;
  for (int ch = 0; ch < e->track_count; ++ch)
    if ((mix->track_gain_mask & (1u << ch)) &&
        !le_mix_float(mix->track_gain[ch], 0, LE_MAX_GAIN)) return 0;
  if ((mix->lane_count_mask | mix->source_track_mask) & ~tracks) return 0;
  for (int ch = 0; ch < e->track_count; ++ch) {
    if (!(mix->lane_count_mask & (1u << ch))) continue;
    const int count = mix->lane_count[ch];
    if (count < 1 || count > LE_MAX_LANES) return 0;
    for (int l = count; l < le_lanes_active(&e->tracks[ch]); ++l)
      if (atomic_load_explicit(&e->tracks[ch].lanes[l].a_recoverable,
                               memory_order_acquire)) return 0;
  }
  if ((mix->solo_mask & ~tracks) || (mix->solo_values & ~mix->solo_mask)) return 0;
  for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES; ++i) {
    const uint64_t bit = UINT64_C(1) << i;
    /* Any source is accepted, an empty instrument slot included (it renders
     * silence): one entry never refuses the batch (#1197, review H4). */
    if ((mix->routing_input_mask & bit) &&
        (mix->lane_input[i] < -1 || mix->lane_input[i] >= LE_MAX_SOURCES)) return 0;
    if (((mix->lane_mask | mix->image_mask | mix->routing_input_mask |
          mix->routing_output_mask) & bit) &&
        i / LE_MAX_LANES >= e->track_count) return 0;
    if ((mix->lane_mask & bit) &&
        (!le_mix_float(mix->lane_gain[i], 0, LE_MAX_GAIN) ||
         !le_mix_float(mix->lane_pan[i], -1, 1))) return 0;
    if ((mix->image_mask & bit) &&
        (!le_mix_float(mix->image_gain[i], 0, 1) ||
         !le_mix_float(mix->image_pan[i], -1, 1))) return 0;
  }
  if (mix->monitor_mask >> LE_MAX_SOURCES) return 0;
  for (int i = 0; i < LE_MAX_SOURCES; ++i) {
    if ((mix->monitor_mask & (UINT64_C(1) << i)) &&
        (!le_mix_float(mix->monitor_gain[i], 0, LE_MAX_GAIN) ||
         !le_mix_float(mix->monitor_pan[i], -1, 1))) return 0;
  }
  for (int i = 0; i < LE_MAX_CHANNELS; ++i) {
    if ((mix->trim_mask & (1u << i)) &&
        !le_mix_float(mix->input_trim[i], 0, LE_MAX_INPUT_TRIM)) return 0;
  }
  return 1;
}

int le_image_valid(const le_engine* e, int32_t channel,
                   const le_record_image* image) {
  if (!e || !image || (image->fx_lane_mask >> LE_MAX_LANES) ||
      (image->fx_lane_mask && !image->lane_fx) || image->revision == 0 || channel < 0 ||
      channel >= e->track_count || (image->lane_mask >> LE_MAX_LANES)) return 0;
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    if ((image->lane_mask & (1u << l)) &&
        (!le_mix_float(image->gain[l], 0, 1) ||
         !le_mix_float(image->pan[l], -1, 1))) return 0;
  }
  return 1;
}

/* Gives lane [l], which is about to join [t], silence in pool slot [slot], an
 * image of the track's history or a posted shadow that lane 0 holds and is not
 * its live one. A slot that already holds material of the lane's is kept (a
 * Bounce regrows such a lane); without any (a_recoverable 0) what a reused
 * slot reads is a leftover, and a fresh mapping replaces it: it reads zeros and
 * costs no memory until le_prefault_image faults it in. Returns 0 when memory
 * ran out. */
static int le_lane_join_slot(le_engine* e, int32_t ch, int32_t l,
                             int32_t slot) {
  le_track* t = &e->tracks[ch];
  le_lane* ln = &t->lanes[l];
  if (slot < 0 || slot == load_i32(&ln->a_live)) return 1;
  if (!load_i32(&ln->a_recoverable)) le_own_detach(e, ch, slot, l);
  const int32_t frames = t->lanes[0].pool_cap[slot];
  if (t->lanes[0].pool[slot] == NULL || frames <= 0) return 1;
  if (ln->pool[slot] != NULL) {
    if (load_i32(&ln->a_recoverable)) return 1;
    le_free_audio_buffer(e, ln->pool[slot]);
    ln->pool[slot] = NULL;
    ln->pool_cap[slot] = 0;
  }
  (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
  if (le_lane_ensure_slot(e, ln, slot, frames) == LE_SLOT_FAILED) return 0;
  le_own_joined(e, ch, slot, l); /* SEG-288 */
  return 1;
}

/* A lane that joins a track partway through its history was silent in every
 * image made before it, so it holds silence there (SEG-96): lanes share slot
 * indices in lockstep, and a slot without this lane's buffer is one a session
 * save cannot export, an undo cannot bring back and a pass cannot write. The
 * same goes for the shadows already posted for the next pass. */
static int le_lane_join_history(le_engine* e, int32_t ch, int32_t l) {
  const le_track* t = &e->tracks[ch];
  for (int32_t i = 0; i < t->undo_count; ++i)
    if (!le_lane_join_slot(e, ch, l, t->undo_stack[i].slot)) return 0;
  for (int32_t i = 0; i < t->redo_count; ++i)
    if (!le_lane_join_slot(e, ch, l, t->redo_stack[i].slot)) return 0;
  for (int32_t i = 0; i < t->outstanding_count; ++i) {
    const int32_t slot = t->outstanding_slots[i];
    if (!le_lane_join_slot(e, ch, l, slot)) return 0;
    /* The next pass writes it, on a press that posts no other. */
    le_lane_prefault_slot(&e->tracks[ch].lanes[l], slot,
                          load_i32(&t->lanes[0].a_len));
    le_own_filled(e, ch, slot);
  }
  return 1;
}

/* Frames of each added lane of [t] that le_prepare_routing faults in. */
static int32_t le_lane_join_frames(const le_engine* e, le_track* t) {
  int32_t len = le_track_settled_len(t);
  const int32_t len0 = load_i32(&t->lanes[0].a_len);
  if (len0 > len) len = len0;
  return len < le_head_frames(e) ? le_head_frames(e) : len;
}

/* Makes room for the lanes [mix] adds to tracks that have a loop: silence as
 * long as the loop, and as much for each layer posted for the next pass. */
static int32_t le_routing_room(le_engine* e, const le_mix_settings* mix) {
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    if (!(mix->lane_count_mask & (1u << ch))) continue;
    le_track* t = &e->tracks[ch];
    const int32_t added = mix->lane_count[ch] - le_lanes_active(t);
    const int32_t len = load_i32(&t->lanes[0].a_len);
    if (added <= 0 || len <= 0) continue;
    int32_t buffers = added;
    const int32_t live = load_i32(&t->lanes[0].a_live);
    for (int32_t l = 0; l < le_lanes_active(t); ++l) {
      buffers += le_slot_heard(e, ch, l, live) ? 1 + LE_HEARD_PLANES : 1;
    }
    const int32_t rc = le_take_room_edit(
        e, ch,
        (int64_t)le_lane_join_frames(e, t) * added *
            (1 + t->outstanding_count) * (int64_t)sizeof(float),
        len, buffers, 0);
    if (rc != LE_OK) return rc;
  }
  return LE_OK;
}

static int le_prepare_routing(le_engine* e, const le_mix_settings* mix) {
  if (mix->lane_count_mask) {
    /* The prior callback must finish every buffer access before preparation
     * can touch an inactive lane again. Reuse the existing publication ack;
     * unrelated startup commands do not block this allocation. */
    if (e->lane_growth_command > atomic_load_explicit(
          &e->a_commands_published, memory_order_acquire)) return LE_ERR_INVALID;
    const int32_t room = le_routing_room(e, mix);
    if (room != LE_OK) return room;
    for (int ch = 0; ch < e->track_count; ++ch) {
      if (!(mix->lane_count_mask & (1u << ch))) continue;
      le_track* t = &e->tracks[ch];
      const int st = le_effective_state(t);
      if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
          load_i32(&t->a_pending) || load_i32(&t->a_pending_launch) ||
          load_i32(&t->a_layer_in_flight)) return LE_ERR_INVALID;
      /* A Bounce still to land activates lanes itself, and holds an image and
       * chains for the count it was posted with. The ticket above does not
       * cover one that waits for a tail (SEG-213). */
      if (le_bounce_pending(t->bounce_inflight)) return LE_ERR_INVALID;
      const int old_count = le_lanes_active(t);
      if (mix->lane_count[ch] > old_count)
        le_cache_evict_lanes(e, ch, old_count, mix->lane_count[ch]);
      for (int l = old_count; l < mix->lane_count[ch]; ++l) {
        le_lane* ln = &t->lanes[l];
        /* A lane without material joins on the image the track plays
         * (SEG-96); le_track_publish_live keeps it there until it does. */
        if (!load_i32(&ln->a_recoverable))
          store_i32(&ln->a_live, load_i32(&t->lanes[0].a_live));
        const int live = load_i32(&ln->a_live);
        if (!le_lane_join_history(e, ch, l)) return LE_ERR_INVALID;
        /* An image at a rate of its own with no buffers (SEG-288) holds what
         * every lane had in it, silence for this one; a take over it makes the
         * lanes' buffers itself. */
        if (le_own_alone(e, ch, live)) continue;
        const int got = le_lane_ensure_slot(e, ln, live, e->max_loop_frames);
        if (got == LE_SLOT_FAILED) return LE_ERR_INVALID;
        /* Only a REUSED slot can hold an old take; a FRESH one reads zeros
         * and has no page touched, and clearing it would make the whole
         * cap-sized buffer resident (#906: 623 MB for 8 tracks x 8 lanes
         * with nothing recorded). A take on the lane prefaults it when it
         * starts (le_track_prefault_capture). */
        if (got == LE_SLOT_REUSED && !load_i32(&ln->a_recoverable)) {
          le_image_before_write(e, ch, live);
          memset(ln->pool[live], 0, (size_t)e->max_loop_frames * sizeof(float));
        }
        /* An image from the lane's earlier life no longer belongs to what
         * the slot holds (#1713). The lane is inactive: free at once. */
        if (got == LE_SLOT_FRESH || !load_i32(&ln->a_recoverable))
          (void)le_heard_match(e, ch, l, live, 0, LE_HEARD_FREE);
        /* A take can start on the lane at once: fault its head in. And on a
         * track that already plays, the callback reads the new lane over the
         * whole loop from its next block, where the first read of an
         * untouched page would fault in the zero page: fault in the loop's
         * length of it too. The rest of the cap waits for a take. */
        le_lane_prefault_slot(ln, live, le_lane_join_frames(e, t));
      }
    }
  }
  return LE_OK;
}

int32_t le_engine_set_mix(le_engine* e, const le_mix_settings* mix) {
  if (!le_mix_valid(e, mix)) return LE_ERR_INVALID;
  const int prepared = le_prepare_routing(e, mix);
  if (prepared != LE_OK) return prepared;
  const int32_t rc = le_push_cmd(e, (le_command){.code = LE_CMD_SET_MIX, .mix = *mix});
  if (rc == LE_OK && mix->lane_count_mask) e->lane_growth_command = e->commands_posted;
  return rc;
}

static void le_prepare_clear(le_track* t, int freeze) {
  /* Arm the report before any drain can consume it. The callback may already
   * have applied CLEAR after the push, but only this control thread drains
   * its report. Every accepted clear supersedes an older pending recovery. */
  t->clear_restore_pending = freeze;
  t->clear_restore_slot = freeze ? load_i32(&t->lanes[0].a_live) : -1;
  t->clear_restore_generation = t->dub_generation + 1;
  t->clear_cmd_ack = t->state_cmds_posted + 1;
  t->dub_punch_out_posted = 0;
  t->depth_republish = 0;
  t->queued_undo = 0;
  t->cancel_pending = 0;
}

static void le_finish_clear(le_engine* engine, int32_t channel, int freeze,
                            const le_hist_entry* restore) {
  le_track* t = &engine->tracks[channel];
  /* An undoable clear keeps the stack and pushes the restore point ON TOP of it:
   * the erased take's layers stay put beneath, which is what makes them peelable
   * again once the restore point is undone. A plain clear drops the lot.
   *
   * Either way the redo branch dies (le_clear_redo): a clear is a fresh action,
   * and standard undo semantics discard the redo path at one. That also keeps
   * the two stacks unambiguous — the restore point owns the redo slot from here,
   * so it cannot collide with a pre-clear redo layer. */
  if (restore) {
    t->undo_stack[t->undo_count++] = *restore;
  } else if (!freeze) {
    t->undo_count = 0;
  }
  /* A frozen point was armed before the drain. Keep its completed layers
   * and any point that already arrived; do not mark it pending again. */
  le_clear_redo(t);
  le_publish_undo_depth(t);
  /* Reclaim every shadow slot the audio thread holds: it drops them when the
   * CLEAR applies, and any later re-post travels the command ring behind that
   * CLEAR, so a reclaimed slot can never be armed twice. The generation bump
   * makes any still-in-ring retire event from before the clear stale. */
  le_dub_reclaim(engine, t);
  t->dub_generation++;
  le_mark_empty_cmd(engine, t);
  t->clear_cmd_ack = t->state_cmds_posted;
  /* Coherent snapshot before the audio thread applies — except for a frozen
   * capture, whose published length is what handle_clear reports back for
   * the restore point (the state it publishes is still the capture's until
   * the clear lands, so a poll never sees EMPTY with a length). */
  if (!freeze) le_track_set_len(t, 0);
  /* #595: after the length publish, not before — a plain clear (no restore
   * point kept) leaves len 0 / undo 0 / redo 0, and only then may the lanes'
   * recoverable flags drop. An undoable clear keeps its restore point on the
   * undo stack, so the helper keeps the flags — the erased take is still one
   * undo away. */
  le_track_drop_recoverable_if_dead(t);
  engine->armed[channel] = 0;
}

static int32_t le_post_record_image(le_engine* e, int32_t channel,
                                     int32_t action, float trigger,
                                     int clocked, const le_record_image* image,
                                     int fresh_shadow, int clear_first) {
  /* A capture start (not the press that finishes one): fault in what it will
   * write before the command can reach the audio thread. */
  le_track* const t = &e->tracks[channel];
  const int32_t st = le_effective_state(t);
  if (st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING) {
    e->capture_seq[channel] = ++e->capture_seq_next; /* le_keep_standbys */
    /* An ARM is marked before it is posted: that mark is this press. */
    const int calm = st != LE_TRACK_EMPTY &&
                     (action == LE_CMD_ARM ? le_stage_calm_but_armed(e, channel)
                                           : le_stage_calm(e, channel));
    le_keep_played(e, channel, calm);
    if (st != LE_TRACK_EMPTY) le_image_before_pass(e, channel, calm);
  }
  if (st == LE_TRACK_EMPTY) {
    /* The take's heard image (#1713): zeroed planes beside every clean live
     * slot the image asks for (none elsewhere), and the pre-armed shadow's
     * to match, before anything is faulted in or posted. */
    (void)le_heard_prepare_capture(e, channel, image ? image->heard_mask : 0u,
                                   e->heard_zero);
    /* An image that read this slot has its buffers now; what the slot could
     * not get others for is copied. */
    le_image_before_write(e, channel, load_i32(&t->lanes[0].a_live));
    if (fresh_shadow >= 0) (void)le_heard_match_shadow(e, channel, fresh_shadow, 0u);
    /* A Band section's Sound start becomes a handoff from its loop top if a
     * section sounds by the time the signal arrives: fault in that start
     * too, before the window at the playhead the signal may start it at. The
     * external clock may start a take at either. */
    if (action == LE_CMD_ARM &&
        (trigger == LE_ARM_CLOCK ||
         (trigger == 1.0f && le_band_section(e, channel)))) {
      le_track_prefault_take(e, channel, 1);
    }
    /* A grid arm and a Song or Band handoff (#1323) both start the take at
     * its loop top. */
    le_track_prefault_take(e, channel, action == LE_CMD_ARM &&
                                           (trigger == 0.0f || trigger == 3.0f));
    if (fresh_shadow >= 0) le_prefault_shadow(e, channel, fresh_shadow, 0, 0, 0, 0);
  }
  if (!image) {
    const int32_t rc = clocked ? le_post_clock_command(e, action, channel)
                               : le_push(e, action, channel, trigger);
    t->record_command = e->commands_posted;
    return rc;
  }
  uint32_t sequence = clocked ? e->clock_commands_posted + 1 : 0;
  if (clocked && sequence == 0) sequence = 1;
  const le_command command = {
      .code = LE_CMD_RECORD_IMAGE,
      .record_image = {channel, sequence, action, trigger, *image, e->record_fx_prepared}};
  le_command owned_command = command;
  owned_command.record_image.image.lane_fx = NULL;
  owned_command.record_image.image.fx_lane_mask = 0;
  int32_t result;
  if (fresh_shadow >= 0 || clear_first) {
    /* The entire bounded sequence was admitted before preparation, and no
     * intervening helper may enqueue. Publish optional CLEAR, RECORD/ARM and
     * its optional fresh shadow with one tail release: the callback cannot
     * start a capture while only RECORD is visible. The shadow follows RECORD
     * because a fresh start drops the previous take's armed slots. Match
     * le_push_cmd's settlement accounting for every consumed command. */
    const size_t tail = atomic_load_explicit(&e->ring.tail, memory_order_relaxed);
    size_t count = 0;
    if (clear_first) {
      e->ring.buffer[(tail + count++) & e->ring.mask] = (le_command){
          .code = LE_CMD_CLEAR, .arg_i = channel};
    }
    e->ring.buffer[(tail + count++) & e->ring.mask] = owned_command;
#ifdef LE_NATIVE_TESTS
    extern void le_test_record_image_staged(le_engine* engine);
    le_test_record_image_staged(e);
#endif
    if (fresh_shadow >= 0) {
      e->ring.buffer[(tail + count++) & e->ring.mask] = (le_command){
          .code = LE_CMD_DUB_SHADOW, .lanei = {channel, 0, fresh_shadow}};
      le_image_shadow(e, channel, fresh_shadow);
      le_dub_posted(t, fresh_shadow, 1);
      atomic_store_explicit(&t->a_slot_key[fresh_shadow], 0u,
                            memory_order_relaxed);
    }
    e->commands_posted += (uint32_t)count;
    /* The batched CLEAR was marked before it was counted: ticket the batch. */
    if (clear_first) e->tracks[channel].empty_command = e->commands_posted;
    atomic_store_explicit(&e->ring.tail, tail + count, memory_order_release);
    result = LE_OK;
  } else {
    result = le_push_cmd(e, owned_command);
  }
  t->record_command = e->commands_posted;
  if (result == LE_OK && clocked) e->clock_commands_posted = sequence;
  return result;
}

typedef enum le_record_admission {
  LE_RECORD_ACQUIRE, LE_RECORD_FINISH, LE_RECORD_CANCEL, LE_RECORD_REFUSE
} le_record_admission;

static int32_t le_clock_source_effective(le_engine* engine);

/* Whether a Record on an empty track waits for the external clock (#1228 Part
 * 5): one is selected and not Synced. The callback decides again as the arm
 * lands. */
static int le_clock_record_waits(le_engine* e, int32_t channel) {
  const int32_t state = load_i32(&e->a_clock_state);
  if (e->armed[channel] && load_i32(&e->tracks[channel].a_pending)) {
    return 0; /* it waits already: a press on that arm is the arm's */
  }
  return le_clock_source_effective(e) >= 0 &&
         (state == LE_CLOCK_STATE_WAITING || state == LE_CLOCK_STATE_LOST);
}

/* A take armed on this channel for the external clock. The callback may have
 * handed it to the loop's top or a section's end since: it is still this
 * press's arm, and the next press takes it back. */
static int le_clock_armed(le_engine* e, int32_t channel) {
  return e->armed[channel] && e->armed_trigger[channel] == LE_ARM_CLOCK &&
         load_i32(&e->tracks[channel].a_pending);
}

/* Pure classification before either entrypoint may prepare capture resources. */
static le_record_admission le_classify_record(le_engine* e, int channel) {
  le_track* t = &e->tracks[channel];
  const int state = le_effective_state(t);
  if (le_launch_cancellable(t)) return LE_RECORD_CANCEL;
  if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) return LE_RECORD_FINISH;
  if (le_clock_armed(e, channel)) return LE_RECORD_CANCEL;
  if (state == LE_TRACK_EMPTY && le_clock_record_waits(e, channel)) {
    return LE_RECORD_ACQUIRE;
  }
  /* A second Record on a section waiting for the handoff cancels it. */
  if (e->armed[channel] && load_i32(&t->a_pending) &&
      le_handoff_arm(e, channel)) {
    return LE_RECORD_CANCEL;
  }
  if (e->armed[channel] && load_i32(&t->a_pending) &&
      e->record_timing_command > atomic_load_explicit(&e->a_commands_published, memory_order_acquire)) {
    const int trigger = e->armed_trigger[channel];
    if (trigger == 0 || (trigger == 1 && (load_i32(&e->a_record_start) < 0))) return LE_RECORD_CANCEL;
    return LE_RECORD_REFUSE;
  }
  const int handoff = le_handoff_record(e, channel);
  if (handoff < 0) return LE_RECORD_REFUSE;
  const int has_master = le_rig_effective_master_len(e) > 0 &&
      !(state == LE_TRACK_EMPTY && !le_grid_still_needed(e, channel));
  const int sound = !handoff && (load_i32(&e->a_record_start) < 0) &&
      state == LE_TRACK_EMPTY &&
      !(load_i32(&e->a_record_start) > 0 && !has_master);
  const int quantized = !handoff && (le_effective_quantize(e, channel) ||
      (state == LE_TRACK_EMPTY && le_take_starts_at_top(e, channel))) &&
      has_master && le_transport_active(e, channel);
  if (e->armed[channel] && load_i32(&t->a_pending)) {
    const int trigger = e->armed_trigger[channel];
    if ((sound && trigger == 1) || (!sound && quantized && trigger == 0)) return LE_RECORD_CANCEL;
    if (sound || quantized) return LE_RECORD_REFUSE;
  }
  return LE_RECORD_ACQUIRE;
}

static int32_t le_record_preflight(le_engine* e, int channel,
                                    const le_record_image* image) {
  if (!e) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (channel < 0 || channel >= e->track_count ||
      (image && !le_image_valid(e, channel, image))) return LE_ERR_INVALID;
  le_engine_drain_events(e);
  if (e->tracks[channel].bounce_inflight) return LE_ERR_NOT_READY; /* #1202 */
  const le_record_admission kind = le_classify_record(e, channel);
  if (kind == LE_RECORD_REFUSE) return LE_ERR_INVALID;
  if (kind == LE_RECORD_ACQUIRE && e->record_start_command >
      atomic_load_explicit(&e->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
  if (kind == LE_RECORD_ACQUIRE && load_i32(&e->a_record_start) < 0 &&
      le_effective_state(&e->tracks[channel]) == LE_TRACK_EMPTY) {
    if (e->input_routing_command > atomic_load_explicit(
        &e->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
    const uint32_t excluded = atomic_load_explicit(&e->a_excluded_input_mask, memory_order_relaxed);
    int source = 0;
    for (int l = 0; l < le_lanes_active(&e->tracks[channel]); ++l) {
      const int input = load_i32(&e->tracks[channel].lanes[l].a_input_channel);
      if (input >= 0 && input < e->in_channels && input < LE_MAX_CHANNELS &&
          !(excluded & (1u << input))) source = 1;
      /* An instrument slot with a patch or a device is a usable source
       * (#1197, SEG-109). */
      if (input >= LE_INSTRUMENT_SOURCE_BASE && input < LE_MAX_SOURCES &&
          le_instrument_requested(e, input - LE_INSTRUMENT_SOURCE_BASE)) source = 1;
    }
    if (!source) return LE_ERR_INVALID;
  }
  if (kind == LE_RECORD_ACQUIRE && e->record_timing_command != 0 &&
      e->record_timing_command > atomic_load_explicit(
          &e->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
  return LE_OK;
}

/* Whether preparing a fresh capture on effectively-EMPTY [t] would free, regrow
 * or zero PCM that already exists in its pool: an allocated live buffer below
 * the recording cap on any active lane (le_begin_empty_capture and
 * le_prepare_image_capture replace it), any allocated live buffer when the
 * capture `zero`es it (le_prepare_new_capture), or an allocated `shadow`
 * candidate below the `shadow_frames` this action will supply it at. A NULL
 * buffer is left lazy and a sufficient one is kept, so neither counts. */
static int le_capture_prep_touches_pcm(const le_engine* e, le_track* t, int zero,
                                       int shadow, int32_t shadow_frames,
                                       uint32_t heard_mask) {
  /* The take's heard image (#1713) changes planes the same way. */
  if (le_heard_capture_changes((le_engine*)e, (int32_t)(t - e->tracks),
                               heard_mask, zero)) {
    return 1;
  }
  /* So is an image at a rate of its own (le_prepare_live_buffers). */
  if (le_own_at(e, (int32_t)(t - e->tracks), load_i32(&t->lanes[0].a_live)) !=
      NULL) {
    return 1;
  }
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    const le_lane* ln = &t->lanes[l];
    const int live = load_i32(&t->lanes[l].a_live);
    if (ln->pool[live] != NULL &&
        (zero || ln->pool_cap[live] < e->max_loop_frames ||
         t->held[live] != 0)) return 1;

    if (shadow >= 0 && ln->pool[shadow] != NULL &&
        ln->pool_cap[shadow] < shadow_frames) return 1;
  }
  return 0;
}

int32_t le_overdub_refused(le_engine* engine, int32_t channel) {
  le_track* t = &engine->tracks[channel];
  /* Reverse (#1162, the RC-300/RC-505 rule): the track reads, or will read
   * once its posted toggles land, reversed. */
  if (le_effective_reversed(t)) return LE_ERR_REVERSED;
  /* Speed (#1179), or the posted Speed requests. */
  if (!le_effective_speed_one(engine)) return LE_ERR_TRANSFORMED;
  /* Transpose (#1179 Part 3a): the new layer would be heard at true pitch,
   * then transposed. */
  if (le_effective_transposed(engine, t)) return LE_ERR_TRANSFORMED;
  /* A take a retime moved off its span (#1179 Part 4a): what it would lay down
   * is not what it plays. The callback drops a press that a retime still in
   * flight overtakes. */
  const int32_t span_clock = load_i32(&t->a_span_clock);
  if (span_clock > 0 && span_clock != load_i32(&engine->a_master_len)) {
    return LE_ERR_TRANSFORMED;
  }
  /* An image at a rate of its own that got no buffers to write (SEG-288): they
   * could not be had as it became the live one (le_ready_own). */
  if (le_own_alone(engine, channel, load_i32(&t->lanes[0].a_live))) {
    return LE_ERR_CAPACITY;
  }
  return LE_OK;
}

static int32_t le_record_impl(le_engine* engine, int32_t channel,
                                const le_record_image* image) {
  const int32_t admission = le_record_preflight(engine, channel, image);
  if (admission != LE_OK) return admission;
  /* Shadows sized now would serve the old length (#1168). */
  if (engine->tracks[channel].length_pending) return LE_ERR_NOT_READY;
  /* A fresh take replaces the live slot's heard image, which an attach in
   * flight may still be installing (#1713). */
  if (le_effective_state(&engine->tracks[channel]) == LE_TRACK_EMPTY &&
      le_heard_attach_pending(engine, channel)) {
    return LE_ERR_NOT_READY;
  }
  if (le_launch_cancellable(&engine->tracks[channel])) {
    /* Keep cancellation intent even if an earlier pair command removes the
     * countdown before this command drains. Never reinterpret it as acquire. */
    uint32_t sequence = engine->clock_commands_posted + 1u;
    if (sequence == 0) sequence = 1;
    const int result = le_push_cmd(engine, (le_command){.code = LE_CMD_RECORD,
        .clock = {channel, sequence, 1}});
    if (result == LE_OK) {
      engine->clock_commands_posted = sequence;
      /* Within its grace a launched take is emptied by this press
       * (handle_record), with no state command to ticket it: ticket it here. */
      engine->tracks[channel].empty_command = engine->commands_posted;
    }
    return result;
  }
  if (engine->armed[channel] && load_i32(&engine->tracks[channel].a_pending) &&
      engine->record_timing_command > atomic_load_explicit(&engine->a_commands_published, memory_order_acquire) &&
      le_classify_record(engine, channel) == LE_RECORD_CANCEL) {
    return le_cancel_arm(engine, channel);
  }
  if (le_clock_armed(engine, channel)) return le_cancel_arm(engine, channel);
  /* Sole producer: the callback can only free space. Refuse before capture
   * preparation if the action cannot fit. Internal grid-clear may need a
   * second slot; its exact need is checked below before any history edits. */
  if (image && !le_record_capacity(engine, 1)) return LE_ERR_INVALID;
  le_track* t = &engine->tracks[channel];
  const int32_t st = le_effective_state(t);
  /* A capture that would start now, or once the posted commands land, is
   * refused before any preparation where the track takes none. Presses that
   * finish a capture or cancel an arm or launch are not starts and pass. */
  if (!(engine->armed[channel] && load_i32(&t->a_pending)) &&
      !load_i32(&t->a_pending_launch)) {
    /* A fresh take too is unavailable while Speed is not 1x (#1179). */
    const int32_t refused =
        st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED
            ? le_overdub_refused(engine, channel)
        : st == LE_TRACK_EMPTY && !le_effective_speed_one(engine)
            ? LE_ERR_TRANSFORMED
            : LE_OK;
    if (refused != LE_OK) return refused;
  }
  /* The track's length (k * base) — all lanes share it, so lane 0 is canonical.
   * Kept coherent with the effective state: the undo-to-empty / redo-from-empty
   * paths store it control-side when they post. */
  const int32_t len = load_i32(&t->lanes[0].a_len);
  /* All but a cleared take on its way back (le_restore_clear): until the
   * callback has it, a punch-in could not be prepared, nor quantized. */
  if ((st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED) && len <= 0) {
    return LE_ERR_NOT_READY;
  }
  /* Measured behind any queued restore: a press that lands while the only
   * take is on its way back records over that take's grid, not a fresh one. */
  int has_master = le_rig_effective_master_len(engine) > 0;
  const int redefine_grid = st == LE_TRACK_EMPTY &&
      !le_grid_still_needed(engine, channel);
  /* A take an Undo is about to bring back would be recorded over, lose its way
   * back to a new grid, or be missed by a capture that starts the rig or waits
   * for it. A press that ends a capture or cancels an arm passes. */
  const int starts = st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING &&
      !(engine->armed[channel] && load_i32(&t->a_pending));
  if ((starts || redefine_grid) && le_any_clear_undo_held(engine)) {
    return LE_ERR_NOT_READY;
  }
  const int capture_has_master = has_master && !redefine_grid;
  /* Song and Band (#1323): an empty or stopped section waits for the
   * sounding section's end, ahead of Sound start and quantize — the
   * handoff is its boundary. A second press cancels its own arm. */
  /* No clock yet (#1228 Part 5): the take waits for it, ahead of all these.
   * It is prepared and cancelled as a Sound start is. */
  const int clock_arm = st == LE_TRACK_EMPTY && le_clock_record_waits(engine, channel);
  const int handoff_arm = clock_arm ? 0 : le_handoff_record(engine, channel);
  if (handoff_arm < 0) return LE_ERR_INVALID;
  const int sound_arm = clock_arm || (!handoff_arm &&
      (load_i32(&engine->a_record_start) < 0) && st == LE_TRACK_EMPTY &&
      !(load_i32(&engine->a_record_start) > 0 && !capture_has_master));
  const int signal_trigger = clock_arm ? LE_ARM_CLOCK : 1;
  const int sync_force_arm =
      st == LE_TRACK_EMPTY && le_take_starts_at_top(engine, channel);
  const int quantized_arm = !handoff_arm &&
      (le_effective_quantize(engine, channel) || sync_force_arm) &&
      capture_has_master && le_transport_active(engine, channel);
  /* Whether a fresh take zeroes its live slots (le_prepare_new_capture
   * below): its heard image is zeroed with them, and the #1146 guard weighs
   * the same verdict (#1713). Only a take that defines the loop needs none.
   * One that starts while another track still records the first loop does not
   * define it, though there is no length yet: its press ends that loop, and
   * the take is played out to whole loops past what it recorded (SEG-307). */
  const int zero_live = sound_arm || quantized_arm || !redefine_grid;
  engine->heard_zero = zero_live;
  /* Whether a fresh take starts with the next block: nothing to wait for, no
   * count-in either. */
  const int at_once = !sound_arm && !quantized_arm && !handoff_arm &&
      (capture_has_master || load_i32(&engine->a_record_start) <= 0);
  /* Preparing a new capture while a structural command is unpublished
   * would allocate shadows for the old lane count. The callback could then
   * activate more lanes before RECORD, making their first Undo lose audio.
   * Existing captures can still finish/punch out. Published owned arms and
   * addressed stopped launches can still cancel, without preparing any new image,
   * buffer, shadow or history mutation. */
  if (engine->lane_growth_command > atomic_load_explicit(
          &engine->a_commands_published, memory_order_acquire) &&
      st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING) {
    const int cancelling_arm = engine->armed[channel] &&
        load_i32(&t->a_pending) &&
        ((sound_arm && engine->armed_trigger[channel] == signal_trigger) ||
         (quantized_arm && engine->armed_trigger[channel] == 0) ||
         (handoff_arm && le_handoff_arm(engine, channel)));
    if (cancelling_arm) return le_cancel_arm(engine, channel);
    return LE_ERR_INVALID;
  }
  if (st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING &&
      !load_i32(&t->a_pending_launch) &&
      !(engine->armed[channel] && load_i32(&t->a_pending))) {
    for (int lane = 0; lane < le_lanes_active(t); ++lane)
      if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane))
        return LE_ERR_INVALID;
  }
  /* #1146: a fresh capture on a track that only READS as EMPTY here. An
   * Undo-to-empty, Clear or cancelled take makes the control view EMPTY the
   * moment it is posted, but the callback block that applies it may still be
   * mid-frame on the previous content: mix_tracks_frame caches pool[live]
   * before it dereferences it, and a_state only changes when the command is
   * applied. The preparation below then frees (regrow), zeroes or replaces
   * exactly such buffers on this thread. Decide from what THIS action will
   * concretely do to existing PCM — the live buffers, and the one shadow slot
   * it will supply — and only when it touches some, require the track to be
   * actually EMPTY with the command that emptied it published
   * (a_commands_published, stored after the last frame of the block, at or
   * past empty_command): the block that applied it has completed, so no
   * pointer it or an earlier block captured is in use, and every later block
   * reads the track as EMPTY and captures none until this sole producer posts
   * a new start. A state ack alone is not that proof (it lands before the
   * block's frames finish); commands posted since — other tracks, settings —
   * need not have published. Refusal is LE_ERR_NOT_READY before any mutation,
   * so history, arm flags, mutes and the ring are untouched and a retry after
   * publication takes the ordinary path. Preparation that leaves existing PCM
   * alone (a cap-sized live buffer, a lazy or sufficient candidate) is admitted
   * exactly as before, so an accepted CANCEL/Undo-to-empty followed by a
   * defining capture still rides one batch
   * (test_record_image_grid_clear_is_in_capture_batch). Cancellations (a
   * second press on a pending arm) prepare nothing and are exempt.
   *
   * The same goes for the shadow slots that are posted (SEG-300). The
   * preparation takes them all back (le_begin_empty_capture), which is right
   * when this press starts a take, since the callback drops its slots then. But
   * behind another start it is applied as the end of that take, and the
   * callback would keep a slot that nothing here counts any more: it would be
   * handed out again, or freed under the callback. A press with an internal
   * CLEAR ahead of it is safe, because the CLEAR drops them.
   *
   * Residual: emptyings the audio thread decides on its own have no command
   * of their own to ticket; the ticket then dates from the command that
   * scheduled them, so the firing block itself is not fenced. One is a
   * quantized finish arm firing on a take that captured nothing. The other, a
   * launch commit closing another channel's grace take
   * (close_active_capture), needs no fence: the take starts and empties
   * between two frames, so that block holds none of its PCM (SEG-52,
   * test_record_after_launch_empties_sibling_leaves_block_alone).
   *
   * Behaviour note: starts are ticketed too (see the RECORD post), so with a
   * master present a second Record press inside the block that starts the
   * take is refused as switch bounce — the take keeps recording and the host
   * drops its retry silently — where it used to become a void finish. Within
   * one block only bounce produces two presses (the pedal debounce is longer).
   * Without a master, and with no shadow slot posted, nothing is touched, so
   * it is still admitted. */
  const int clear = redefine_grid && (has_master || t->cancel_pending);
  if (st == LE_TRACK_EMPTY &&
      !(engine->armed[channel] && load_i32(&t->a_pending) &&
        (sound_arm || quantized_arm || handoff_arm))) {
    int shadow = -1;
    int32_t shadow_frames = engine->max_loop_frames;
    if (le_capture_may_overdub(engine, channel, capture_has_master)) {
      int evict;
      if (image) {
        /* le_prepare_image_capture: live + outstanding excluded, history not. */
        shadow = track_select_slot(engine, channel, 0, 0, t->outstanding_count,
                                   &evict);
      } else if (!sound_arm && !quantized_arm && !handoff_arm) {
        /* le_post_dub_shadows after RECORD: redo and outstanding are gone by
         * then (le_begin_empty_capture); the undo stack survives unless the
         * grid-redefining clear resets it or it is erased-take history that
         * le_drop_clear_history drops. Deferred primitive arms allocate their
         * shadow later, through the drain, so they prepare none now. */
        const int history = clear || t->clear_restore_pending ||
                                    le_history_is_cleared(t)
                                ? 0
                                : t->undo_count;
        shadow = track_select_slot(engine, channel, history, 0, 0, &evict);
        shadow_frames = le_layer_slot_frames(engine, le_track_settled_len(t));
      }
    }
    if (((t->outstanding_count > 0 && !clear) ||
         le_capture_prep_touches_pcm(engine, t, zero_live, shadow, shadow_frames,
                                     image ? image->heard_mask : 0u)) &&
        !(load_i32(&t->a_state) == LE_TRACK_EMPTY &&
          t->empty_command <= atomic_load_explicit(&engine->a_commands_published,
                                                   memory_order_acquire))) {
      return LE_ERR_NOT_READY;
    }
    const int32_t room = le_take_admit(
        engine, channel, capture_has_master,
        le_capture_may_overdub(engine, channel, capture_has_master),
        image ? image->heard_mask : 0u, at_once);
    if (room != LE_OK) return room;
  }
  int fresh_shadow = -1;
  uint32_t zeroed_live = 0; /* lanes whose live slot this press zeroed */
  int clear_first = 0;
  if (st == LE_TRACK_EMPTY) {
    const int cancelling_arm = (sound_arm || quantized_arm || handoff_arm) &&
        engine->armed[channel] && load_i32(&t->a_pending);
    const int prearm = image && !cancelling_arm &&
        le_capture_may_overdub(engine, channel, capture_has_master);
    /* A primitive start also posts one unmute a lane
     * (le_begin_empty_capture); its shadow is optional. Checked before any
     * history edit, so a press the ring cannot take changes nothing. */
    const int unmutes = image || cancelling_arm ? 0 : le_lanes_active(t);
    if (!le_record_capacity(engine, 1u + clear + prearm + unmutes)) {
      return LE_ERR_INVALID;
    }
    if (prearm) {
      fresh_shadow = le_prepare_image_capture(engine, channel, &zeroed_live);
      /* A Sync or Band take needs its shadow only for what is played past
       * its length (SEG-276): without the memory for it, record all the
       * same. */
      if (fresh_shadow < 0 &&
          (engine->rec_dub || !capture_has_master ||
           le_effective_multiple(engine) > 0)) {
        return LE_ERR_INVALID;
      }
    }
    /* Any press le_prepare_image_capture did not prepare. */
    if (!cancelling_arm &&
        !le_prepare_live_buffers(engine, channel, &zeroed_live)) {
      return LE_ERR_INVALID;
    }
  }

  /* A fresh take on an otherwise-empty looper redefines the grid. Undo-to-
   * empty deliberately keeps the master (redo needs it), but once the user
   * records fresh — invalidating this track's redo — a ghost grid would lock
   * the new loop to the dead tempo (and a quantized press would arm for a
   * loop top the held clock never reaches). An internal clear resets the
   * master through handle_clear's all-empty path, making this the defining
   * recording — unless a sibling still needs the grid (content, undo, or an
   * undone-to-empty redo that resurrects onto it). */
  if (redefine_grid) {
    /* Nothing else holds the grid, so this take defines it — which is the rule
     * that retires every cleared track's restore point (#219), not just this
     * track's. A restore point records the master length it was cleared under;
     * once a new take redefines that base, putting the old take back would drop
     * it onto a grid it was never cut to. The way back dies with the old tempo.
     *
     * This runs whether or not there is a master to reset (a whole-rig clear
     * already zeroed it), so it must sit outside the has_master check below —
     * that one only decides whether an internal CLEAR is needed to reset a grid
     * that is still standing. */
    for (int32_t c = 0; c < engine->track_count; ++c) {
      le_drop_clear_history(&engine->tracks[c]);
    }
    /* A cancelled take still in flight (cancel_pending) will establish the
     * grid it would have set before this press lands; the internal clear
     * behind it resets that grid too, so this take defines its own. */
    if (has_master || t->cancel_pending) {
      /* Preserve retirement staging before reclaiming history, but do not
       * run the general drain's shadow/queued-undo producers: the complete
       * CLEAR + capture sequence already owns the checked ring capacity. An
       * image publishes the CLEAR with the final record/arm below. */
      if (image) {
        clear_first = 1;
      } else {
        const int32_t cleared = le_push(engine, LE_CMD_CLEAR, channel, 0.0f);
        if (cleared != LE_OK) return cleared;
      }
      le_command evt;
      while (le_ring_pop(&engine->evt_ring, &evt))
        le_handle_event(engine, &evt, 0);
      le_prepare_clear(t, 0);
      le_finish_clear(engine, channel, 0, NULL);
      has_master = 0;
    }
  }

  /* No engine self-snapshot on record: the host (LooperRepository) is the sole
   * record-time snapshot authority and pushes each take's lane FX through the
   * command ring like any other lane edit. The engine is a pure sink — it holds
   * only what the host pushes, so there is no second, ring-deferred computation
   * to race or diverge (the dry-take-when-FX-monitored bug). The internal CLEAR
   * that may ride ahead of us (grid redefinition, above) resets only the master
   * grid / buffers via handle_clear — it does NOT touch lane FX — so the host's
   * pushed chain, queued before this record command, is never clobbered. */

  /* The Song/Band handoff (#1323): the same one-time prep a quantized arm
   * does, deferred to the sounding section's end (LE_CMD_ARM trigger 3),
   * where the callback starts the take, or an overdub (from the section's
   * top in Song, in phase in Band). With nothing sounding by then it starts
   * at once. */
  if (handoff_arm) {
    if (engine->armed[channel] && load_i32(&t->a_pending) == 0) {
      engine->armed[channel] = 0; /* spent: the handoff fired or dropped it */
    }
    if (engine->armed[channel]) {
      /* Our own pending handoff arm (le_handoff_record): a second press
       * cancels it, ticketed like every other arm cancel. */
      return le_cancel_arm(engine, channel);
    }
    if (st == LE_TRACK_STOPPED && len > 0) {
      const int32_t prepared = le_admit_punch_in(engine, channel, image);
      if (prepared != LE_OK) return prepared;
    }
    engine->armed[channel] = 1;
    engine->armed_trigger[channel] = 3;
    if (st == LE_TRACK_EMPTY) {
      le_begin_empty_capture(engine, channel, image != NULL, zero_live);
      if (zero_live) le_prepare_new_capture(engine, t, zeroed_live);
    } else if (!image && st == LE_TRACK_STOPPED && len > 0) {
      le_begin_punch_in(engine, channel, 0);
    }
    const int32_t rc = le_post_record_image(engine, channel, LE_CMD_ARM, 3.0f,
                                           0, image, fresh_shadow, clear_first);
    if (rc == LE_OK && st == LE_TRACK_EMPTY) {
      le_ticket_emptying(engine, channel);
      le_take_posted(engine, channel, 0);
    }
    return rc;
  }

  /* Sound-activated: a record press on an empty track arms a signal-triggered
   * start (LE_CMD_ARM with trigger 1); the audio thread begins recording the
   * first frame the input crosses the threshold. A second press cancels. Takes
   * precedence over quantize for the start — finalize/overdub presses (the
   * track is no longer EMPTY) fall through to the quantize/immediate paths.
   * A DEFINING press with count-in enabled skips this arm entirely (D9:
   * count-in wins when both are somehow set at once) and falls through to the
   * immediate path, where the audio thread starts the count-in. */
  if (sound_arm) {
    if (engine->armed[channel] && load_i32(&t->a_pending) == 0) {
      engine->armed[channel] = 0; /* spent: the signal already fired it */
    }
    if (engine->armed[channel]) {
      /* B3b BUG 2 (adversarial review): armed[]/armed_trigger[] is shared
       * across every arm-capable command on this channel (auto-record here,
       * the quantize arm below, and the Song/Band handoff's trigger 3).
       * A pending arm belonging to a DIFFERENT trigger must be rejected,
       * not silently cancelled — treating "someone else's live arm" as
       * "my own second press" would swallow their pending action with no
       * error to either caller. */
      if (engine->armed_trigger[channel] != signal_trigger) return LE_ERR_INVALID;
      engine->armed[channel] = 0;
      return le_push(engine, LE_CMD_DISARM, channel, 0.0f);
    }
    engine->armed[channel] = 1;
    engine->armed_trigger[channel] = signal_trigger; /* input level, or clock */
    le_begin_empty_capture(engine, channel, image != NULL, 1);
    le_prepare_new_capture(engine, t, zeroed_live);
    const int32_t rc = le_post_record_image(engine, channel, LE_CMD_ARM,
                                           (float)signal_trigger,
                                           0, image, fresh_shadow, clear_first);
    if (rc == LE_OK) {
      le_ticket_emptying(engine, channel); /* see the RECORD post */
      le_take_posted(engine, channel, 0);
    }
    return rc;
  }

  /* Quantized: defer the action to the next base-loop top instead of acting on
   * the press, so captures align to the grid. The defining recording (no master
   * yet) always acts immediately — it sets the grid. So does a press while the
   * transport is held (everything parked/empty): the clock never ticks then, a
   * deferred arm would deadlock, and the held position IS the loop top, so
   * immediate is on-grid by definition. Per-track overrides win over the
   * global default.
   *
   * B3, D16: a Sync/Band non-primary EMPTY track's DEFINING recording is
   * ALSO force-armed here, regardless of the ordinary quantize setting —
   * the manual's "automatically quantized to keep them in sync with the
   * primary track" (song-mode-spec.md §1). Scoped to st == EMPTY only:
   * this is what makes the take START at the loop top (record_pos seeds to
   * e->clock.position, which the fire lands on exactly 0), the
   * precondition finalize_new_track's division-playback formula depends on
   * (mix_tracks_frame reads a division phase-locked to the primary's top,
   * which only holds if the take BEGAN there). Finalize / punch-in
   * quantization is unaffected — governed only by the ordinary setting,
   * unchanged. */
  if (quantized_arm) {
    /* If we armed this track but the boundary already fired it, the arm is
     * spent (published a_pending cleared); fall through to a fresh decision on
     * the now-current state. */
    if (engine->armed[channel] && load_i32(&t->a_pending) == 0) {
      engine->armed[channel] = 0;
    }
    if (engine->armed[channel]) {
      /* B3b BUG 2 (adversarial review, see the auto-record branch above for
       * the full rationale): reject rather than cancel a DIFFERENT
       * trigger's pending arm. */
      if (engine->armed_trigger[channel] != 0) return LE_ERR_INVALID;
      /* Second press before the boundary cancels the pending action. */
      engine->armed[channel] = 0;
      return le_push(engine, LE_CMD_DISARM, channel, 0.0f);
    }
    if ((st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED) && len > 0) {
      const int32_t prepared = le_admit_punch_in(engine, channel, image);
      if (prepared != LE_OK) return prepared;
    }
    /* Arm: do the one-time prep an immediate record would, then defer. */
    engine->armed[channel] = 1;
    engine->armed_trigger[channel] = 0; /* loop-top trigger */
    if (st == LE_TRACK_EMPTY) {
      le_begin_empty_capture(engine, channel, image != NULL, 1);
      le_prepare_new_capture(engine, t, zeroed_live);
    } else if (!image && (st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED) && len > 0) {
      le_begin_punch_in(engine, channel, 0);
    }
    const int32_t rc = le_post_record_image(engine, channel, LE_CMD_ARM, 0.0f,
                                           0, image, fresh_shadow, clear_first);
    /* A quantized finish of a take that has captured nothing empties it when
     * the arm fires; the ticket covers the ARM's own block (the firing block
     * is autonomous — see the guard's residual note). A start is ticketed for
     * the same reason as the immediate RECORD post below. */
    if (rc == LE_OK && (st == LE_TRACK_EMPTY || st == LE_TRACK_RECORDING)) {
      le_ticket_emptying(engine, channel);
      if (st == LE_TRACK_EMPTY) le_take_posted(engine, channel, 0);
    }
    return rc;
  }

  /* Immediate (quantize off, or the defining recording). A spent arm
   * (already fired: a_pending reads 0) decays here. A stale trigger-0/1 arm
   * (e.g. quantize toggled off mid-arm) falls through to an immediate
   * record. */
  if (engine->armed[channel] && load_i32(&t->a_pending) == 0) {
    engine->armed[channel] = 0;
  }
  if (st == LE_TRACK_EMPTY) {
    le_begin_empty_capture(engine, channel, image != NULL, zero_live);
    if (zero_live) le_prepare_new_capture(engine, t, zeroed_live);
  }
  if ((st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED) && len > 0) {
    const int32_t prepared = le_admit_punch_in(engine, channel, image);
    if (prepared != LE_OK) return prepared;
    if (!image) le_begin_punch_in(engine, channel, 0);
  }
  /* A deliberate press re-opens the punch-out latch: whatever an undo posted
   * before it, THIS command is the one the user means, and the next undo on
   * the pass it starts must be free to punch out again. */
  t->dub_punch_out_posted = 0;
  const int32_t rc = le_post_record_image(engine, channel, LE_CMD_RECORD, 0.0f,
      st == LE_TRACK_EMPTY && !has_master, image, fresh_shadow, clear_first);
  /* Finishing a take that has captured nothing empties the track (#1146).
   * The second press of such a pair lands inside the block that starts the
   * take, so this thread still reads it as EMPTY and classifies it as another
   * start — the audio thread applies it as the void finish. Ticket starts as
   * well as finishes, then: the ticket is consulted only while the track
   * reads EMPTY with that block unpublished, which is exactly this window.
   * Punch-ins on PLAYING/STOPPED content never empty and are left alone. */
  if (rc == LE_OK && (st == LE_TRACK_EMPTY || st == LE_TRACK_RECORDING)) {
    le_ticket_emptying(engine, channel);
    if (st == LE_TRACK_EMPTY) le_take_posted(engine, channel, at_once);
  }
  /* Pre-arm ONE shadow slot for a fresh capture that is bound to run straight
   * into overdub (rec/dub, or a non-defining fixed multiple). Posted AFTER the
   * RECORD command so it orders behind handle_record's EMPTY-case drop of any
   * stale armed slots — the audio thread then arms this one during RECORDING,
   * and the finalize->overdub transition finds it already in hand, so the first
   * wrap's pass backs up on write and becomes its own undo layer. One slot, not
   * LE_DUB_SHADOWS: it is cap-sized (the length is not settled until finalize),
   * and the running session's replenish supplies the quantized spare right
   * after finalize. Image-aware starts already published their prepared slot
   * with the action above; deferred image arms retain it until actual start.
   * Primitive deferred arms still use the RECORDING poll pre-arm path. */
  if (rc == LE_OK && fresh_shadow < 0 && st == LE_TRACK_EMPTY &&
      le_capture_may_overdub(engine, channel, has_master)) {
    le_post_dub_shadows(engine, channel, 1);
  }
  return rc;
}

int32_t le_engine_record(le_engine* engine, int32_t channel) {
  return le_record_impl(engine, channel, NULL);
}

int32_t le_engine_record_with_image(le_engine* engine, int32_t channel,
                                     const le_record_image* image) {
  if (!image) return LE_ERR_INVALID;
  const int32_t admission = le_record_preflight(engine, channel, image);
  if (admission != LE_OK) return admission;
  if (le_classify_record(engine, channel) != LE_RECORD_ACQUIRE)
    return le_record_impl(engine, channel, NULL);
#ifdef LE_NATIVE_TESTS
  if (le_test_record_timing_hook) le_test_record_timing_hook(engine, 4);
#endif
  struct le_prepared_fx* recipes = le_fx_prepare_capture(engine, channel, image);
  if (image->fx_lane_mask && !recipes) return LE_ERR_INVALID;
  engine->record_fx_prepared = recipes;
  const int32_t rc = le_record_impl(engine, channel, image);
  engine->record_fx_prepared = NULL;
  if (rc == LE_OK) le_fx_recipe_admitted(engine, recipes, image->revision);
  else le_fx_recipe_abandon(recipes);
  return rc;
}

int32_t le_engine_stop_track(le_engine* engine, int32_t channel) {
  const int32_t held = le_clear_undo_settle(engine, channel);
  if (held != LE_OK) return held;
  const int32_t rc = le_push(engine, LE_CMD_STOP, channel, 0.0f);
  if (rc == LE_OK) le_ticket_emptying(engine, channel); /* void take -> EMPTY */
  return rc;
}
int32_t le_engine_spare_tail(le_engine* engine, int32_t channel,
                             int32_t following) {
  if (!engine || channel < 0 || channel >= engine->track_count ||
      following < 0) {
    return LE_ERR_INVALID;
  }
  if (!le_record_capacity(engine, 1 + (size_t)following)) {
    return LE_ERR_NOT_READY;
  }
  return le_push(engine, LE_CMD_SPARE_TAIL, channel, 0.0f);
}
static int32_t le_play(le_engine* engine, int32_t channel, int aligned) {
  if (!engine || channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (le_launch_cancellable(&engine->tracks[channel]))
    return le_engine_cancel_arm(engine, channel);
  /* A Play from a stopped rig starts every track. */
  const int32_t held = le_any_clear_undo_settle(engine);
  if (held != LE_OK) return held;
  if (engine && engine->record_start_command > atomic_load_explicit(
      &engine->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
  const int32_t rc =
      le_push(engine, LE_CMD_PLAY, channel, aligned ? 1.0f : 0.0f);
  /* handle_play routes a track still in its launch grace to handle_record,
   * which empties the take: ticket a PLAY that drains against one (#1146). */
  if (rc == LE_OK) le_ticket_launch_cancel(engine, channel);
  return rc;
}
int32_t le_engine_play(le_engine* engine, int32_t channel) {
  return le_play(engine, channel, 0);
}
int32_t le_engine_play_aligned(le_engine* engine, int32_t channel) {
  return le_play(engine, channel, 1);
}
/* Builds the restore point for a clear about to be posted on `t` (control
 * thread), or returns 0 when there is nothing worth restoring — an already-empty
 * or zero-length track, or a history with no room left. Every field is read
 * BEFORE the caller mutates any of them.
 *
 * The mutes are snapshotted from the published atomics, so a mute command posted
 * but not yet applied is not seen here. That is the same snapshot tolerance the
 * rest of the control-side bookkeeping already accepts (le_track_set_len and
 * friends), and the failure mode is cosmetic: a restore may miss a mute the user
 * flipped in the same instant as the clear. */
static int le_build_restore_point(le_engine* engine, le_track* t,
                                  le_hist_entry* out) {
  if (t->undo_count >= LE_POOL_SLOTS) return 0; /* no room to push it */
  const int32_t st = le_effective_state(t);
  if (st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) return 0;
  const int32_t len = le_effective_len(t);
  if (len <= 0) return 0;

  le_hist_entry e = {0};
  e.kind = LE_HIST_CLEAR;
  e.clear_generation = t->dub_generation + 1;
  e.slot = load_i32(&t->lanes[0].a_live);
  e.len = len;
  e.state = st;
  /* The span comes with the Clear's report (le_collect_clear): the callback
   * knows the loop the take is on once every queued command has applied. */
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    if (load_i32(&t->lanes[l].a_muted)) e.muted_mask |= 1u << l;
  }
  *out = e;
  return 1;
}

/* The shared body of both clears. `push_restore` decides which one this is:
 * le_engine_clear_undoable keeps the track's history and pushes a LE_HIST_CLEAR
 * on top of it; le_engine_clear resets the history outright. Everything else —
 * the posted command, the generation bump, the reclaim — is identical, because
 * the audio thread's view of a clear does not depend on whether control kept a
 * way back. */
static int32_t le_clear_track(le_engine* engine, int32_t channel,
                              int push_restore) {
  if (engine == NULL || channel < 0 || channel >= engine->track_count) {
    return le_push(engine, LE_CMD_CLEAR, channel, 0.0f);
  }
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[channel];
  /* Its entry would file above the Clear point (#1168). */
  if (t->length_pending) return LE_ERR_NOT_READY;
  if (t->bounce_inflight) return LE_ERR_NOT_READY; /* #1202 */
  if (push_restore && le_clear_undo_held(t)) return LE_ERR_NOT_READY;
  /* An undoable nonempty Clear must never silently become destructive when
   * history cannot hold its point. Layer slots plus the pinned live slot bound
   * ordinary reachable history below this limit, including pending retirements. */
  if (push_restore && le_effective_state(t) != LE_TRACK_EMPTY &&
      t->undo_count >= LE_POOL_SLOTS) return LE_ERR_NOT_READY;
  le_hist_entry restore = {0};
  const int keep = push_restore && le_build_restore_point(engine, t, &restore);
  /* A user clear on a CAPTURING track (accepted design, slice 2): the take
   * is frozen STOPPED at the clear and kept restorable. Its length is not
   * known until the audio thread finalizes it, so the restore point is
   * completed by the Clear mailbox; arg_f = 1 asks handle_clear to
   * finalize first and report. */
  const int32_t est = le_effective_state(t);
  const int freeze = push_restore && !keep &&
                     (est == LE_TRACK_RECORDING || est == LE_TRACK_OVERDUBBING) &&
                     t->undo_count < LE_POOL_SLOTS;
  /* Push-then-mutate: only a clear the audio thread will actually apply may
   * reset the control-side bookkeeping (and bump the generation the audio
   * thread mirrors in handle_clear — one bump per applied CLEAR keeps the two
   * counters equal without sharing a variable). */
  le_stage_played_image(engine, channel);
  const int cut = le_cut_expect(engine, channel);
  const int32_t rc = le_push(engine, LE_CMD_CLEAR, channel, freeze ? 1.0f : 0.0f);
  if (rc != LE_OK) {
    if (cut) le_image_drop(engine, engine->perf.cut[channel]);
    return rc;
  }
  le_prepare_clear(t, freeze);
#ifdef LE_NATIVE_TESTS
  /* Deterministically schedule the audio consumer in the native regression.
   * No hook or call is compiled into the shipped engine. */
  extern void le_test_after_clear_posted(le_engine* engine);
  le_test_after_clear_posted(engine);
#endif
  /* Part 5 (D-LAYER): drain again, immediately before the reclaim below —
   * the initial drain at the top of this function catches whatever was
   * already in evt_ring, but the audio thread runs concurrently and could
   * push a fresh retire event for this track in the interim (a dub session's
   * tail can still be draining/retiring after punch-out, independent of
   * whatever triggered this clear). Every layer that reaches le_handle_retired
   * gets staged (le_stage_layer) regardless of the generation check
   * that follows it, so this call's only job is to make sure any such event
   * is popped and staged BEFORE the generation bump below would otherwise
   * leave it sitting undrained while its slot becomes reclaimable — the same
   * race this part's own docs describe as narrowed, not eliminated, by a
   * control-thread-only fix. */
  le_engine_drain_events(engine);
  le_finish_clear(engine, channel, freeze, keep ? &restore : NULL);
  le_import_end(engine, channel);
  return LE_OK;
}

int32_t le_engine_clear(le_engine* engine, int32_t channel) {
  return le_clear_track(engine, channel, 0);
}

int32_t le_engine_clear_undoable(le_engine* engine, int32_t channel) {
  return le_clear_track(engine, channel, 1);
}

/* The master and the lap control expects of a restore it is about to post
 * (le_return_predict). A history entry can survive an empty-rig mode change:
 * Free and Song have no shared loop, and answer 0 for both. */
static void le_restore_predict(le_engine* engine, le_track* t, int32_t kept,
                               int32_t len, int32_t span, int32_t* loop,
                               int32_t* lap) {
  *loop = *lap = 0;
  const int32_t mode = load_i32(&engine->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return;
  *loop = le_rig_effective_master_len(engine);
  le_return_predict(engine, t, kept, len, span, loop, lap);
}

/* A read-only projection: completing a report belongs to the normal event
 * drain, never to this query. In particular, querying a group must not execute
 * one of its queued taps before the remaining members have been checked. */
int32_t le_engine_history_mode_gate(le_engine* engine, uint32_t channels,
                                     int32_t redo) {
  if (engine == NULL || (redo != 0 && redo != 1)) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  const uint32_t valid = (1u << engine->track_count) - 1u;
  if (channels & ~valid) return LE_ERR_INVALID;
  if (channels == 0) return LE_OK;
  int restores_content = 0;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (!(channels & (1u << c))) continue;
    le_track* t = &engine->tracks[c];
    if (t->clear_restore_pending || t->cancel_pending || t->length_pending) {
      return LE_ERR_NOT_READY;
    }
    /* A LENGTH entry (#1168) is judged by the length edits' own verdict,
     * which also knows when the track re-clocks the rig. */
    const le_hist_entry* top =
        redo ? (t->redo_count > 0 ? &t->redo_stack[t->redo_count - 1] : NULL)
             : (t->undo_count > 0 ? &t->undo_stack[t->undo_count - 1] : NULL);
    if (top != NULL && top->kind == LE_HIST_LENGTH) {
      le_length_fit fit;
      const int32_t rc =
          le_length_fit_ctl(engine, c, top->len, top->retempo, &fit);
      if (rc != LE_OK) return rc;
      continue;
    }
    if ((!redo && le_history_is_cleared(t)) ||
        (redo && t->redo_count > 0 &&
         t->redo_stack[t->redo_count - 1].kind != LE_HIST_CLEAR &&
         le_effective_state(t) == LE_TRACK_EMPTY && t->empty_len > 0)) {
      restores_content = 1;
    }
  }
  /* Re-clears and same-span layer edits add no incompatible content. In
   * particular a grouped redo must not fence its own preceding re-clear.
   * PEEL entries and redo-side PEEL markers (#1164) are
   * same-span swaps too: every kind test in this projection asks only
   * "is it CLEAR", so they fall with LAYER by construction. */
  if (!restores_content) return LE_OK;
  if (engine->clock_commands_posted !=
      atomic_load_explicit(&engine->a_clock_commands_applied,
                           memory_order_acquire)) return LE_ERR_NOT_READY;

  const int32_t mode = load_i32(&engine->a_looper_mode);
  const int independent = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  int32_t lengths[LE_MAX_TRACKS];
  int32_t laps[LE_MAX_TRACKS];
  int32_t states[LE_MAX_TRACKS];
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    /* CANCEL presents EMPTY before its callback finalizes the captured span.
     * Even an unselected sibling can therefore establish the shared clock. */
    if (!independent && t->cancel_pending) return LE_ERR_NOT_READY;
    if (t->clear_cmd_ack >
        atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
      return LE_ERR_NOT_READY; /* an earlier clear may reset the shared clock */
    }
    /* Acquire finalized state before its length/master. A defining capture
     * publishes its clock before leaving RECORDING with release semantics. */
    states[c] = le_effective_state(t);
    lengths[c] = le_effective_len(t);
    laps[c] = le_effective_lap(engine, t);
  }
  int32_t base = independent ? 0 : le_rig_effective_master_len(engine);
  if (!independent && base <= 0) {
    if (load_i32(&engine->a_counting_in)) return LE_ERR_NOT_READY;
    for (int32_t c = 0; c < engine->track_count; ++c) {
      if (states[c] == LE_TRACK_RECORDING ||
          (states[c] == LE_TRACK_EMPTY &&
           (engine->armed[c] || load_i32(&engine->tracks[c].a_pending)))) {
        return LE_ERR_NOT_READY; /* the defining take has no final span yet */
      }
    }
  }
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (!(channels & (1u << c))) continue;
    le_track* t = &engine->tracks[c];
    const int32_t state = states[c];
    int32_t restored = 0;
    int32_t kept = 0, span = 0;
    if (!redo) {
      if (le_history_is_cleared(t)) {
        const le_hist_entry* entry = &t->undo_stack[t->undo_count - 1];
        restored = entry->len;
        kept = span = entry->fade_ready ? entry->span /* else uncollected */
                                        : load_i32(&t->a_clear_span);
      } else if (t->undo_count == 0 &&
                 (state == LE_TRACK_PLAYING || state == LE_TRACK_STOPPED)) {
        lengths[c] = 0; /* undoing a base take preserves the shared clock */
      }
    } else if (t->redo_count > 0) {
      const le_hist_entry* entry = &t->redo_stack[t->redo_count - 1];
      if (entry->kind == LE_HIST_CLEAR) {
        lengths[c] = 0;
        int any_content = 0;
        for (int32_t other = 0; other < engine->track_count; ++other) {
          if (lengths[other] > 0 ||
              states[other] == LE_TRACK_RECORDING) {
            any_content = 1;
          }
        }
        if (!any_content) base = 0; /* the last clear drops the grid */
      } else if (state == LE_TRACK_EMPTY) {
        restored = t->empty_len;
        kept = entry->span;
      }
    }
    if (restored <= 0) continue; /* same-span layer edits need no new clock */
    lengths[c] = restored;
    if (independent) continue;
    le_return_predict(engine, t, kept, restored, span, &base, &laps[c]);
    if (base > engine->max_loop_frames) return LE_ERR_MODE_MISMATCH;
    for (int32_t other = 0; other < engine->track_count; ++other) {
      /* Each take is measured in laps of its own loop (SEG-209, SEG-211):
       * any of them may come from another tempo. */
      const int32_t lap = laps[other] > 0 ? laps[other] : base;
      if (!le_mode_span_fits(mode, lap, lengths[other])) {
        return LE_ERR_MODE_MISMATCH;
      }
    }
  }
  return LE_OK;
}

/* Performance event log, control-thread side (part 3, docs/formats/
 * performance-event-log-format.md): the direct-atomic setters below (FX/
 * monitor params, the limiter, overdub feedback) and the common in-track
 * undo/redo swap bypass the command ring entirely, so they push into
 * perf.log_ctrl_ring instead of relying on apply_command's emission. Reads
 * a_perf_frames as a snapshot — accurate within one buffer, which is the
 * documented tolerance for these control-side events. No-op when not armed,
 * checked via the published atomic (this runs on the control thread, not the
 * audio thread, so e->perf.armed — the audio-thread-local mirror — must not
 * be read here). */
void le_plog_push_ctrl(le_engine* engine, le_command cmd) {
  if (!atomic_load_explicit(&engine->a_perf_armed, memory_order_acquire)) {
    return;
  }
  const uint64_t frame =
      atomic_load_explicit(&engine->a_perf_frames, memory_order_relaxed);
  le_perf_log_entry entry = {.frame = frame};
  if (!le_log_extract(&cmd, &entry.cmd)) return;
  if (!le_perf_log_ring_push(&engine->perf.log_ctrl_ring, entry)) {
    atomic_fetch_add_explicit(&engine->a_perf_log_ctrl_overruns, 1u,
                              memory_order_relaxed);
  }
}

/* Undo/redo run on the control thread: they swap the live pool index (atomic;
 * the audio thread's only window into the buffers) on EVERY active lane in
 * lockstep, so the one undo span moves all lanes together. Allowed only when
 * the track is not capturing AND no layer is in flight (tail/drain still
 * writing), so the audio thread sees a stable a_live — an undo tapped during
 * that window is queued and applied when the layer retires, never lost. */
/* Applies a clear restore point (control thread): the track comes back exactly
 * as the clear found it — content, length, multiple, state, mutes, and the
 * master grid if that clear reset it — with the erased take's layers still
 * stacked beneath, so undo keeps peeling from where it left off.
 *
 * Mirrors the redo-from-empty path's shape: control owns a_live and the
 * control-side length snapshot, the audio thread owns the state flip. The mutes
 * ride the ring AHEAD of the state flip, exactly as the resurrect path does, so
 * the track is never briefly audible with the wrong mute. */
static int32_t le_restore_clear(le_engine* engine, int32_t channel) {
  const int32_t gate = le_engine_history_mode_gate(engine, 1u << channel, 0);
  if (gate != LE_OK) return gate;
  le_track* t = &engine->tracks[channel];
  /* The gate acquired the Clear acknowledgement after the caller's drain.
   * Collect again before copying history or posting any restoration mutes. */
  le_collect_clear(engine, t);
  if (!le_history_is_cleared(t) ||
      !t->undo_stack[t->undo_count - 1].fade_ready) return LE_ERR_NOT_READY;
  const le_hist_entry e = t->undo_stack[t->undo_count - 1];
  const int32_t lanes = le_lanes_active(t);

  for (int32_t l = 0; l < lanes; ++l) {
    const float muted = (e.muted_mask & (1u << l)) ? 1.0f : 0.0f;
    le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_MUTE,
                                     .lanef = {channel, l, muted}});
  }
  le_command cmd = {.code = LE_CMD_RESTORE_CLEAR};
  cmd.restore.channel = channel;
  cmd.restore.len = e.len;
  cmd.restore.state = e.state;
  cmd.restore.span = e.span;
  cmd.restore.fade_amount = e.fade_amount;
  cmd.restore.anchor = e.anchor;
  cmd.restore.transforms = (e.bounce_flags & LE_BOUNCE_SOURCE) != 0;
  if (cmd.restore.transforms) {
    cmd.restore.reversed = e.reversed;
    cmd.restore.transpose_st = e.transpose_st;
    cmd.restore.head_origin = e.head_origin;
  }
  /* Staged before the push: the callback may apply this restore before the
   * publish below and looks the slot up at that frame (#1143). */
  const uint32_t image_id = le_stage_source_image(engine, channel, e.slot, e.len);
  int32_t loop, lap; /* before the push: the callback moves what they read */
  le_restore_predict(engine, t, e.span, e.len, e.span, &loop, &lap);
  if (le_push_cmd(engine, cmd) != LE_OK) return LE_ERR_INVALID;
#ifdef LE_NATIVE_TESTS
  if (le_test_fade_hook) le_test_fade_hook(engine, 4);
#endif

  /* A Bounce that has ended took this source's solo (#1202); an ordinary
   * Clear leaves it on the track. */
  if (e.bounce_flags & LE_BOUNCE_SOLOED) {
    (void)le_push(engine, LE_CMD_SET_TRACK_SOLO, channel, 1.0f);
  }

  t->undo_count--;
  /* Cannot fail: one entry off the undo stack for the one added here. */
  (void)le_redo_push(t, e);
  le_publish_live_image(engine, t, e.slot, image_id, 1); /* [R1] clear-restore */
  /* Leftover armed shadows may be sized for a different loop; the audio thread
   * drops them when the command applies (same reclaim rule as redo-from-empty:
   * an EMPTY track has no layer in flight, so no retire event can be
   * mis-attributed). */
  le_dub_reclaim(engine, t);
  le_mark_state_cmd(t, e.state);
  t->pending_len = e.len; /* what the restore will publish */
  le_mark_restore_anchor(t, e.anchor);
  t->pending_master_len = loop;
  t->pending_lap = lap;
  /* Length and multiple are DELIBERATELY not stored control-side here, unlike
   * the paths that empty a track. Those publish len 0 up front so a poll can
   * never catch EMPTY next to a stale nonzero length; this one runs the other
   * way, so doing the same would publish the restored length while a_state is
   * still EMPTY — manufacturing the very pair (EMPTY, len > 0) that the host's
   * 'depths-sane' invariant rejects. handle_restore_clear sets both, in that
   * order, so the track is only ever seen empty-and-lengthless or
   * restored-and-sized. Control-side decisions in the gap are safe without it:
   * le_mark_state_cmd below already makes le_effective_state report the
   * restored state. */
  le_publish_undo_depth(t);
  store_i32(&t->a_redo_depth, t->redo_count);
  le_plog_push_ctrl(engine,
                    (le_command){.code = LE_PLOG_UNDO, .arg_i = channel});
  return LE_OK;
}

int32_t le_engine_undo_restores_clear(le_engine* engine, int32_t channel) {
  if (engine == NULL) return 0;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return 0;
  }
  if (channel < 0 || channel >= engine->track_count) return 0;
  /* Drain first, for the same reason le_engine_undo does: a retire event still
   * in the ring would push a layer on top of the restore point, making the next
   * tap a peel rather than a restore. Answering from the undrained stack would
   * hand the caller a stale verdict it is about to act on. */
  le_engine_drain_events(engine);
  const le_track* t = &engine->tracks[channel];
  return le_undo_restores_clear(t) && !le_clear_undo_held(t);
}

int32_t le_engine_undo(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[channel];
  if (load_i32(&t->a_pending_launch)) return le_engine_cancel_arm(engine, channel);
  if (t->clear_restore_pending || t->cancel_pending || t->length_pending ||
      t->bounce_inflight) {
    return LE_ERR_NOT_READY;
  }
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_OVERDUBBING) {
    /* Accepted design (slice 2): undo mid-pass removes the pass. Punch out
     * NOW — a quantized punch-out arm would wait for the grid and keep
     * writing — and queue the peel: the pass retires as a layer once the
     * audio thread drains it, the queued tap swaps it out, and the swap
     * leaves it on the redo stack. A pass that wrote nothing still retires
     * (the pre-pass image) and the tap then peels the previous layer. */
    (void)le_undo_arm(engine, channel);
    /* Once per punch-out. A second tap before the audio thread drains the
     * first would post a second RECORD, and the audio thread applies the
     * pair as punch-out then punch-IN: asking to remove two passes would
     * leave the track recording input again. The peel still queues, because
     * that is what the tap asked for. */
    if (!t->dub_punch_out_posted) {
      const int32_t rc = le_push_cmd(
          engine, (le_command){.code = LE_CMD_RECORD,
                               .clock = {.value = channel, .undo = 1}});
      if (rc != LE_OK) return rc;
      t->dub_punch_out_posted = 1;
    }
    t->queued_undo++;
    return LE_OK;
  }
  if (st == LE_TRACK_RECORDING) {
    /* Accepted design (slice 2): undo during a take cancels it, keeping the
     * captured audio for an immediate-playback redo. The finalized length is
     * the audio thread's to decide, so the redo entry is filed when
     * LE_EVT_TAKE_CANCELLED comes back; checked here that it will fit. */
    if (t->redo_count >= LE_POOL_SLOTS) return LE_ERR_INVALID;
    (void)le_undo_arm(engine, channel);
    const int32_t rc = le_push(engine, LE_CMD_CANCEL_TAKE, channel, 0.0f);
    if (rc != LE_OK) return rc;
    t->queued_undo = 0;
    t->cancel_pending = 1;
    le_mark_empty_cmd(engine, t);
    /* The published length is NOT zeroed here, unlike the undo-to-empty
     * path: the audio thread may decline the cancel (the take finalized in
     * the same block), and a take that keeps playing needs its length. The
     * audio thread zeroes it with the state when it applies the cancel; the
     * published state stays the capture's until then, so a poll never sees
     * EMPTY with a length. */
    return LE_OK;
  }
  /* Same-span layers apply on retire, and a Clear is taken back once the
   * callback has applied it (SEG-311) — see le_apply_queued_undo. */
  if (atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) ||
      (le_undo_restores_clear(t) &&
       t->clear_cmd_ack >
           atomic_load_explicit(&t->a_state_acks, memory_order_acquire))) {
    t->queued_undo++;
    return LE_OK;
  }
  /* The flight flag cleared: its final retire event was pushed before the
   * clear, so one more drain is guaranteed to have it on the stack. */
  le_engine_drain_events(engine);
  /* A clear restore point on top means the last thing that happened to this
   * track was a clear, so undoing it puts the take back rather than peeling a
   * layer. Checked before the layer path: the layers beneath the mark are the
   * erased take's, and they only become peelable again once it is restored. */
  /* A Bounce, and the Clear of a source it cleared, is undone whole, by
   * le_engine_bounce_recover only (#1202). */
  if (t->undo_count > 0 &&
      t->undo_stack[t->undo_count - 1].group_id != 0) {
    return LE_ERR_INVALID;
  }
  if (le_history_is_cleared(t)) return le_restore_clear(engine, channel);
  if (t->undo_count > 0 &&
      t->undo_stack[t->undo_count - 1].kind == LE_HIST_LENGTH) {
    return le_length_history(engine, channel, 0);
  }
  if (t->undo_count > 0) {
    /* The tap is for the pass that has begun. */
    if (!le_undo_swap(engine, t)) return le_engine_undo(engine, channel);
    le_plog_push_ctrl(engine,
                      (le_command){.code = LE_PLOG_UNDO, .arg_i = channel});
    return LE_OK;
  }
  return le_undo_to_empty(engine, channel);
}

int32_t le_engine_clear_restore_pending(le_engine* engine, int32_t channel) {
  if (engine == NULL) return 0;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return 0;
  }
  if (channel < 0 || channel >= engine->track_count) return 0;
  le_engine_drain_events(engine);
  return engine->tracks[channel].clear_restore_pending ? 1 : 0;
}

int32_t le_engine_empty_pending(le_engine* engine, int32_t channel) {
  if (engine == NULL) return 0;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return 0;
  }
  if (channel < 0 || channel >= engine->track_count) return 0;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[channel];
  /* An Undo held for the Clear's landing brings the take back. */
  return !le_clear_undo_held(t) &&
         t->state_cmds_posted >
             atomic_load_explicit(&t->a_state_acks, memory_order_acquire) &&
         t->pending_target == LE_TRACK_EMPTY;
}

int32_t le_engine_redo_reclears(le_engine* engine, int32_t channel) {
  if (engine == NULL) return 0;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return 0;
  }
  if (channel < 0 || channel >= engine->track_count) return 0;
  le_engine_drain_events(engine);
  const le_track* t = &engine->tracks[channel];
  return t->redo_count > 0 &&
                 t->redo_stack[t->redo_count - 1].kind == LE_HIST_CLEAR &&
                 t->redo_stack[t->redo_count - 1].group_id == 0
             ? 1
             : 0;
}

int32_t le_engine_redo(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[channel];
  if (t->clear_restore_pending || t->cancel_pending || t->length_pending ||
      t->bounce_inflight || le_clear_undo_held(t)) {
    return LE_ERR_NOT_READY;
  }
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) {
    return LE_ERR_INVALID;
  }
  if (atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire)) {
    return LE_ERR_INVALID; /* a fresh dub is in flight: nothing to redo */
  }
  if (t->redo_count == 0) return LE_ERR_INVALID;
  /* A Bounce, and the Clear of a source it cleared, is redone whole, by
   * le_engine_bounce_recover only (#1202). */
  if (t->redo_stack[t->redo_count - 1].group_id != 0) return LE_ERR_INVALID;
  /* Redo of a restored clear: re-apply the clear the undo took back. It rides
   * the same undoable path, so the restore point returns to the undo stack and
   * the pair stays symmetric under repeated undo/redo. */
  if (t->redo_stack[t->redo_count - 1].kind == LE_HIST_CLEAR) {
    /* le_clear_track discards the whole redo branch on success (le_clear_redo),
     * so this entry goes either way — but only pop it once the clear is actually
     * posted. Popping first would drop the restore point on a failed push (ring
     * full), leaving the user with neither the redo nor the undo they had. */
    const le_hist_entry was = t->redo_stack[t->redo_count - 1];
    const int32_t reversed = load_i32(&t->a_reversed);
    const int32_t transpose_st = load_i32(&t->a_transpose_st);
    const int32_t rc = le_clear_track(engine, channel, 1);
    if (rc != LE_OK) return rc;
    if (was.bounce_flags & LE_BOUNCE_SOURCE) {
      /* A Bounce's source keeps what an ordinary Clear drops (#1202), so the
       * next Undo brings it back as this one found it. */
      le_hist_entry* h = &t->undo_stack[t->undo_count - 1];
      h->bounce_flags = LE_BOUNCE_SOURCE;
      h->reversed = reversed;
      h->transpose_st = transpose_st;
      h->head_origin = reversed == was.reversed ? was.head_origin : 0.0;
    }
    le_plog_push_ctrl(engine,
                      (le_command){.code = LE_PLOG_REDO, .arg_i = channel});
    return LE_OK;
  }
  if (st == LE_TRACK_EMPTY) {
    /* Reinstate an undone-to-empty track: the redo-top slot is its base
     * content. The audio thread restores state/len/multiple on apply; the
     * length is stored control-side too so snapshots (and a racing record
     * press) are coherent immediately. */
    const int32_t len = t->empty_len;
    if (len <= 0) return LE_ERR_INVALID;
    const int32_t gate = le_engine_history_mode_gate(engine, 1u << channel, 1);
    if (gate != LE_OK) return gate;
    /* Resurrection is always audible: a leftover Stop-mute would otherwise
     * bring the track back playing-but-silent (dark LED, no sound). Mirrors
     * the record-from-empty rule; the unmutes ride the ring ahead of the
     * state flip. */
    const int32_t lanes = le_lanes_active(t);
    for (int32_t l = 0; l < lanes; ++l) {
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_MUTE,
                                       .lanef = {channel, l, 0.0f}});
    }
    /* Staged before the push (#1143): the handler flips PLAYING and the
     * callback looks the slot up at that frame. */
    const int32_t next = t->redo_stack[t->redo_count - 1].slot;
    const uint32_t image_id = le_stage_source_image(engine, channel, next, len);
    const int32_t anchor = t->redo_stack[t->redo_count - 1].anchor;
    const le_command redo = {
        .code = LE_CMD_REDO_FROM_EMPTY,
        .restore = {.channel = channel, .len = len, .anchor = anchor}};
    int32_t loop, lap; /* before the push, as in le_restore_clear */
    le_restore_predict(engine, t, t->redo_stack[t->redo_count - 1].span, len, 0,
                       &loop, &lap);
    if (le_push_cmd(engine, redo) != LE_OK) {
      return LE_ERR_INVALID;
    }
    t->redo_count--;
    le_publish_live_image(engine, t, next, image_id, 1); /* [R1] redo-from-empty */
    t->empty_len = 0;
    /* Leftover armed shadows may be sized for a different loop; the audio
     * thread drops them when the command applies. Same no-in-flight argument
     * as the record-from-empty reclaim. */
    le_dub_reclaim(engine, t);
    le_mark_state_cmd(t, LE_TRACK_PLAYING);
    t->pending_len = len;
    t->pending_master_len = loop;
    t->pending_lap = lap;
    le_mark_restore_anchor(t, anchor);
    le_track_set_len(t, len);
    store_i32(&t->a_redo_depth, t->redo_count);
    return LE_OK;
  }
  const le_hist_entry top = t->redo_stack[t->redo_count - 1];
  if (top.kind == LE_HIST_LENGTH) return le_length_history(engine, channel, 1);
  if (top.kind == LE_HIST_PEEL) {
    /* Redo of an undone Peel (#1164): run the Peel motion again, keeping the
     * rest of the redo branch. By construction the LAYER it re-consumes is the
     * one the undo re-inserted, under the same PEEL entries. */
    int32_t skipped;
    const int idx = le_peel_target(t, &skipped);
    if (idx < 0) return LE_ERR_INVALID;
    if (!le_peel_apply(engine, t, idx, skipped)) return LE_ERR_INVALID;
    t->redo_count--;
    le_publish_undo_depth(t);
    store_i32(&t->a_redo_depth, t->redo_count);
    le_plog_push_ctrl(engine,
                      (le_command){.code = LE_PLOG_REDO, .arg_i = channel});
    return LE_OK;
  }
  t->redo_count--;
  const uint32_t image_id = le_stage_source_image(engine, channel, top.slot,
                                                  load_i32(&t->lanes[0].a_len));
  /* The kind rides along: an entry undone and redone keeps its kind. */
  t->undo_stack[t->undo_count++] =
      le_hist_kind_entry(top.kind, load_i32(&t->lanes[0].a_live), 0);
  le_prefault_image(engine, t, top.slot, load_i32(&t->lanes[0].a_len));
  le_publish_live_image(engine, t, top.slot, image_id, 1); /* [R1] redo swap */
  le_publish_undo_depth(t);
  store_i32(&t->a_redo_depth, t->redo_count);
  le_plog_push_ctrl(engine,
                    (le_command){.code = LE_PLOG_REDO, .arg_i = channel});
  return LE_OK;
}

int32_t le_engine_peel(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
#ifdef LE_NATIVE_TESTS
  if (le_test_peel_hook) le_test_peel_hook(engine, 1);
#endif
  le_track* t = &engine->tracks[channel];
  /* Never queued (accepted design §2.10: the in-progress layer is Undo's): a
   * Peel that meets a capture, a layer still draining, a Count-in launch or
   * any pending state command, cancel or Clear report is refused untouched,
   * and the host shows the refusal as an unlit LED. */
  if (load_i32(&t->a_pending_launch) || t->clear_restore_pending ||
      t->cancel_pending || t->bounce_inflight) {
    return LE_ERR_NOT_READY;
  }
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) {
    return LE_ERR_NOT_READY;
  }
  if (atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire)) {
    return LE_ERR_NOT_READY;
  }
  /* The flight flag cleared: the audio thread pushes the final retire event
   * BEFORE clearing it, so a retire that landed between the drain above and
   * this load is still in the ring. One more drain is guaranteed to have it on
   * the stack (le_engine_undo does the same); without it a Peel tapped right
   * after a punch-out would consume the layer beneath the one just retired
   * and the late retire would then file on top of the PEEL, out of order. */
  le_engine_drain_events(engine);
  if (t->state_cmds_posted >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
    return LE_ERR_NOT_READY;
  }
  int32_t skipped;
  const int idx = le_peel_target(t, &skipped);
  if (idx < 0) return LE_ERR_INVALID; /* none remain, or not an overdub */
  le_command fact = {.code = LE_PLOG_PEEL};
  fact.peel_log.channel = channel;
  fact.peel_log.slot = t->undo_stack[idx].slot;
  fact.peel_log.previous = load_i32(&t->lanes[0].a_live);
  fact.peel_log.generation = t->dub_generation;
  if (!le_peel_apply(engine, t, idx, skipped)) return LE_ERR_NOT_READY;
  le_clear_redo(t); /* Peel is an edit: the redo branch dies (§2.10) */
  le_publish_undo_depth(t);
  le_plog_push_ctrl(engine, fact);
  return LE_OK;
}
int32_t le_engine_set_track_volume(le_engine* engine, int32_t channel,
                                   float volume) {
  return le_push(engine, LE_CMD_SET_VOLUME, channel, volume);
}
int32_t le_engine_set_track_mute(le_engine* engine, int32_t channel,
                                 int32_t muted) {
  const int32_t held = le_clear_undo_settle(engine, channel);
  if (held != LE_OK) return held;
  return le_push(engine, LE_CMD_SET_MUTE, channel, muted ? 1.0f : 0.0f);
}

int32_t le_engine_set_input_mask(le_engine* engine, int32_t channel,
                                 int32_t mask) {
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_INPUT_MASK,
                                          .trackmask = {channel,
                                                        (uint32_t)mask}});
}
int32_t le_engine_set_output_mask(le_engine* engine, int32_t channel,
                                  int32_t mask) {
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_MASK,
                                          .trackmask = {channel,
                                                        (uint32_t)mask}});
}

static int le_fade_image_valid(const le_fade_image* v) {
  return v && isfinite(v->amount) && v->amount >= 0 && v->amount <= 1 &&
      isfinite(v->target) && v->target >= 0 && v->target <= 1 &&
      isfinite(v->full_travel_seconds) &&
      ((v->full_travel_seconds == 0 && v->amount == v->target) ||
       v->full_travel_seconds >= LE_FADE_MIN_SECONDS);
}

/* Reserves a receipt slot, writes it into the command through `slot_in_cmd`,
 * posts, and hands back the request id. Shared by every checked per-track
 * request with a callback verdict (Fade, Reverse); the caller has already
 * validated the payload. NOT_READY when every slot is owned. */
static int32_t le_request_admit(le_engine* e, le_command* cmd,
                                int32_t* slot_in_cmd, uint64_t* request) {
  if (e->next_request == UINT64_MAX) return LE_ERR_INVALID;
  int slot = 0;
  while (slot < LE_RING_CAPACITY && e->receipts[slot].request) ++slot;
  if (slot == LE_RING_CAPACITY) return LE_ERR_NOT_READY;
  const uint64_t id = ++e->next_request;
  e->receipts[slot].request = id;
  atomic_store_explicit(&e->receipts[slot].result, LE_ERR_NOT_READY,
                         memory_order_relaxed);
  *slot_in_cmd = slot;
  const int32_t result = le_push_cmd(e, *cmd);
  if (result != LE_OK) {
    e->receipts[slot].request = 0;
    return result;
  }
  e->receipts[slot].command = e->commands_posted;
  *request = id;
  return LE_OK;
}

static int32_t le_fade_admit(le_engine* e, int32_t channel,
                             le_fade_image image, le_fade_op op,
                             uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request || channel < 0 || channel >= e->track_count ||
      !le_fade_image_valid(&image)) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (image.lifetime != e->fade_lifetime) return LE_ERR_INVALID;
  le_command cmd = {.code = LE_CMD_FADE, .fade = {channel, 0, op, image}};
  return le_request_admit(e, &cmd, &cmd.fade.slot, request);
}

/* Reverse admission (#1162): see le_engine_toggle_reverse's contract. The
 * state read is the effective one (a posted Clear or Undo to empty already
 * counts); a pending arm or Count-in launch may fire into OVERDUBBING before
 * the toggle lands, so the request waits rather than racing it. */
static int32_t le_reverse_admit(le_engine* e, int32_t channel, int install,
                                int32_t target, uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (channel < 0 || channel >= e->track_count) return LE_ERR_INVALID;
  le_track* t = &e->tracks[channel];
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
      (!install && st == LE_TRACK_EMPTY)) return LE_ERR_INVALID;
  if (load_i32(&t->a_pending) || e->armed[channel] ||
      load_i32(&t->a_pending_launch)) return LE_ERR_NOT_READY;
  const int predicted = install ? target != 0 : !le_effective_reversed(t);
  le_command cmd = {.code = LE_CMD_REVERSE,
                    .reverse = {channel, 0, install, target != 0}};
  const int32_t result = le_request_admit(e, &cmd, &cmd.reverse.slot, request);
  if (result != LE_OK) return result;
  t->reverse_pending = predicted;
  t->reverse_posted++;
  return LE_OK;
}

int32_t le_engine_toggle_reverse(le_engine* e, int32_t channel,
                                 uint64_t* request) {
  return le_reverse_admit(e, channel, 0, 0, request);
}

int32_t le_engine_install_reverse(le_engine* e, int32_t channel,
                                  int32_t reversed, uint64_t* request) {
  return le_reverse_admit(e, channel, 1, reversed, request);
}

/* Speed admission (#1179): see le_engine_set_speed's contract. Refused while
 * any track captures, is armed or launching, or a count-in runs, by the
 * effective state, so a request never races a capture into existence; the
 * callback rechecks (le_speed_change_safe). */
int32_t le_engine_set_speed(le_engine* e, int32_t numer, int32_t denom,
                            uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request) return LE_ERR_INVALID;
  const int valid = (numer == 1 && denom == 2) ||
      (denom == 1 && (numer == 1 || numer == 2 || numer == 4 || numer == 8));
  if (!valid) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (load_i32(&e->a_counting_in)) return LE_ERR_NOT_READY;
  int material = 0;
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = le_effective_state(t);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        load_i32(&t->a_pending) || e->armed[c] ||
        load_i32(&t->a_pending_launch)) return LE_ERR_NOT_READY;
    if (st != LE_TRACK_EMPTY) material = 1;
  }
  /* An empty loop has no speed (plan decision 26): nothing to play at a
   * factor, as Reverse and Transpose refuse an empty track. */
  if (!material) return LE_ERR_INVALID;
  le_command cmd = {.code = LE_CMD_SET_SPEED, .speed = {0, numer, denom}};
  const int32_t result = le_request_admit(e, &cmd, &cmd.speed.slot, request);
  if (result != LE_OK) return result;
  e->speed_pending_one = numer == denom;
  e->speed_posted++;
  return LE_OK;
}

/* Transpose admission (#1179 Part 3a): Reverse's per-track rules, and the
 * predicted pitch kept for the Record guard (a step clamps like the
 * callback, whose receipt reports the limit). */
static int32_t le_transpose_admit(le_engine* e, int32_t channel, int install,
                                  int32_t semitones, uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (channel < 0 || channel >= e->track_count) return LE_ERR_INVALID;
  if (install ? semitones < -12 || semitones > 12
              : semitones != 1 && semitones != -1) return LE_ERR_INVALID;
  le_track* t = &e->tracks[channel];
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
      (!install && st == LE_TRACK_EMPTY)) return LE_ERR_INVALID;
  if (load_i32(&t->a_pending) || e->armed[channel] ||
      load_i32(&t->a_pending_launch)) return LE_ERR_NOT_READY;
  const int32_t from =
      t->transpose_posted >
              atomic_load_explicit(&t->a_transpose_applied, memory_order_acquire)
          ? t->transpose_pending
          : load_i32(&t->a_transpose_st);
  int32_t predicted = install ? semitones : from + semitones;
  if (predicted < -12 || predicted > 12) predicted = from;
  le_command cmd = {.code = LE_CMD_TRANSPOSE,
                    .transpose = {channel, 0, install, semitones}};
  const int32_t result =
      le_request_admit(e, &cmd, &cmd.transpose.slot, request);
  if (result != LE_OK) return result;
  t->transpose_pending = predicted;
  t->transpose_posted++;
  return LE_OK;
}

int32_t le_engine_transpose_step(le_engine* e, int32_t channel, int32_t delta,
                                 uint64_t* request) {
  return le_transpose_admit(e, channel, 0, delta, request);
}

int32_t le_engine_install_transpose(le_engine* e, int32_t channel,
                                    int32_t semitones, uint64_t* request) {
  return le_transpose_admit(e, channel, 1, semitones, request);
}

/* Follow tempo (#1179 Part 4a): see le_engine_set_follow_tempo's contract.
 * A setting, admitted whenever configured; the callback re-derives every
 * affected head. */
int32_t le_engine_set_follow_tempo(le_engine* e, int32_t channel,
                                   int32_t value, uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request || channel < -1 || channel >= e->track_count ||
      value < (channel < 0 ? 0 : -1) || value > 1) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  le_command cmd = {.code = LE_CMD_SET_FOLLOW_TEMPO,
                    .follow = {channel, 0, value}};
  return le_request_admit(e, &cmd, &cmd.follow.slot, request);
}

/* Pitch across a retime (#1179 Part 4a-ii): see le_engine_set_pitch_mode's
 * contract. A setting, admitted whenever configured, like Follow tempo. */
int32_t le_engine_set_pitch_mode(le_engine* e, int32_t channel, int32_t value,
                                 uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request || channel < -1 || channel >= e->track_count ||
      value < (channel < 0 ? 0 : -1) || value > 1) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  le_command cmd = {.code = LE_CMD_SET_PITCH_MODE,
                    .follow = {channel, 0, value}};
  return le_request_admit(e, &cmd, &cmd.follow.slot, request);
}

/* Quantize (SEG-306): see le_engine_set_loop_quantize's contract. Settings,
 * admitted whenever configured, like Follow tempo. */
int32_t le_engine_set_loop_quantize(le_engine* e, int32_t channel,
                                    int32_t note, int32_t amount,
                                    uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request || channel < -1 || channel >= e->track_count ||
      note < (channel < 0 ? LE_QUANTIZE_OFF : -1) ||
      note > LE_QUANTIZE_SIXTEENTH_TRIPLET || amount < 0 || amount > 100) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  le_command cmd = {.code = LE_CMD_SET_LOOP_QUANTIZE,
                    .follow = {channel, 0,
                               note < 0 ? -1
                                        : le_loop_quant_pack(note, amount)}};
  return le_request_admit(e, &cmd, &cmd.follow.slot, request);
}

int32_t le_engine_set_loop_quantize_bypass(le_engine* e, int32_t on,
                                           uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  le_command cmd = {.code = LE_CMD_LOOP_QUANTIZE_BYPASS,
                    .follow = {-1, 0, on != 0}};
  return le_request_admit(e, &cmd, &cmd.follow.slot, request);
}

int32_t le_engine_set_transpose_bypass(le_engine* e, int32_t on,
                                       uint64_t* request) {
  if (request) *request = 0;
  if (!e || !request) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  le_command cmd = {.code = LE_CMD_TRANSPOSE_BYPASS,
                    .transpose = {-1, 0, 1, on != 0}};
  const int32_t result =
      le_request_admit(e, &cmd, &cmd.transpose.slot, request);
  if (result != LE_OK) return result;
  e->bypass_pending = on != 0;
  e->bypass_posted++;
  return LE_OK;
}

/* ---- length edits (#1168) ----
 * Double, First half and Last half build the new image here, on the control
 * thread, from the live image of a track that is not writing;
 * LE_CMD_SET_LENGTH then swaps image,
 * length and clock in one callback drain, and the drain files the history
 * entry once the callback acknowledges (le_length_collect). Undo and Redo of a
 * LENGTH entry ride the same command, so every length change of a playing
 * track lands at a block boundary. */

/* Why a length motion on [ch] must wait (NOT_READY): something writes or is
 * about to (an arm or launch would fire into shadows sized for the old
 * length), or a posted command could still change the verdict. */
static int le_length_busy(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  /* bounce_inflight (#1202): see le_bounce_busy. The ack check alone is not
   * enough, since the callback acknowledges a Bounce before the drain files
   * its outcome. */
  return t->length_pending || t->bounce_inflight ||
         t->state_cmds_posted >
             atomic_load_explicit(&t->a_state_acks, memory_order_acquire) ||
         atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) ||
         t->clear_restore_pending || t->cancel_pending || t->queued_undo > 0 ||
         t->dub_punch_out_posted || e->armed[ch] || load_i32(&t->a_pending) ||
         le_launch_cancellable(t) ||
         e->clock_commands_posted !=
             atomic_load_explicit(&e->a_clock_commands_applied,
                                  memory_order_acquire) ||
         le_lane_growth_pending(e);
}

/* The verdict for a new length `len` on [ch] from control's effective view
 * (le_length_fit_check). A re-clock also moves the grid every sibling arm,
 * launch or Count-in waits on, and the one a held Undo brings its take back to
 * (SEG-311), so it waits for them. */
static int32_t le_length_fit_ctl(le_engine* e, int32_t ch, int32_t len,
                                 int retempo, le_length_fit* fit) {
  int others = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c != ch && le_effective_state(&e->tracks[c]) != LE_TRACK_EMPTY) {
      others = 1;
    }
  }
  const int32_t rc = le_length_fit_check(
      load_i32(&e->a_looper_mode), le_rig_effective_master_len(e),
      le_effective_lap(e, &e->tracks[ch]), load_i32(&e->a_loop_beats), retempo,
      others, load_i32(&e->a_primary_track) == ch,
      len, e->max_loop_frames, fit);
  if (rc != LE_OK || fit->reclock == 0) return rc;
  if (load_i32(&e->a_counting_in)) return LE_ERR_NOT_READY;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c != ch && (e->armed[c] || load_i32(&e->tracks[c].a_pending) ||
                    le_clear_undo_held(&e->tracks[c]) ||
                    le_launch_cancellable(&e->tracks[c]))) {
      return LE_ERR_NOT_READY;
    }
  }
  return LE_OK;
}

/* Posts LE_CMD_SET_LENGTH publishing `slot` at `len` through the playhead map
 * `start`, staging the image first (#1143: the callback names it at the frame
 * it first mixes it). Push-then-mutate: only an accepted post marks the state
 * command whose ack le_length_collect waits for, and `file` is what it then
 * files for `op`. */
static int32_t le_length_post(le_engine* e, int32_t ch, int32_t slot,
                              int32_t len, int32_t start,
                              const le_length_fit* fit, int32_t op,
                              le_hist_entry file, uint32_t audio_rev,
                              uint64_t* request) {
  le_track* t = &e->tracks[ch];
  const int32_t st = le_effective_state(t);
  const uint32_t image_id = le_stage_source_image(e, ch, slot, len);
  le_command cmd = {.code = LE_CMD_SET_LENGTH,
                    .length = {ch, -1, slot, len, fit->multiple, fit->divisor,
                               fit->reclock, start, image_id, audio_rev,
                               file.retempo}};
  const int32_t rc = request
      ? le_request_admit(e, &cmd, &cmd.length.receipt, request)
      : le_push_cmd(e, cmd);
  if (rc != LE_OK) return rc;
  le_mark_state_cmd(t, st);
  t->pending_len = len;
  t->pending_master_len = fit->reclock;
  t->length_pending = slot + 1;
  t->length_op = op;
  t->length_ack = t->state_cmds_posted;
  t->length_file = file;
  return LE_OK;
}

/* One buffer's share of le_length_build: [dst] from what [plane] of the live
 * slot holds, silence where it holds nothing. */
static void le_length_build_buffer(le_engine* e, int32_t ch, int32_t l,
                                   int32_t live, int plane, float* dst,
                                   int32_t edit, int32_t old_len, int32_t len,
                                   int32_t F) {
  const int32_t from = edit == LE_LENGTH_LAST_HALF ? old_len - len : 0;
  const int32_t n = edit == LE_LENGTH_DOUBLE ? old_len : len;
  if (!le_slot_read(e, ch, l, live, plane, from, n, dst, 1)) {
    memset(dst, 0, (size_t)len * sizeof(float));
    return;
  }
  if (edit == LE_LENGTH_DOUBLE) {
    memcpy(dst + old_len, dst, (size_t)old_len * sizeof(float));
    return;
  }
  if (F <= 0 || len < 2 * F) return;
  /* What followed the last kept frame, folded into the new head. */
  const int32_t next = edit == LE_LENGTH_LAST_HALF ? 0 : len;
  float at[256];
  for (int32_t i = 0; i < F; i += 256) {
    const int32_t k = F - i < 256 ? F - i : 256;
    (void)le_slot_read(e, ch, l, live, plane, next + i, k, at, 1);
    le_seam_fold_part(dst + i, at, i, k, F);
  }
}

/* Writes the edited image of [t]'s live slot into `slot` on every active lane
 * (its buffers already hold `len` frames), and of its heard image (#1713).
 * Double repeats the image; a half copies its region in place and folds its
 * new wrap with the material it omits — the continuation of the last kept
 * frame, which is the next region for First half and the already folded head
 * for Last half — under the seam's threshold (len >= 2F). */
static void le_length_build(le_engine* e, le_track* t, int32_t slot,
                            int32_t edit, int32_t old_len, int32_t len) {
  const int32_t live = load_i32(&t->lanes[0].a_live);
  const int32_t F = (e->sample_rate > 0 ? e->sample_rate : 48000) / 100;
  const int32_t ch = (int32_t)(t - e->tracks);
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    le_length_build_buffer(e, ch, l, live, LE_SLOT_CLEAN,
                           t->lanes[l].pool[slot], edit, old_len, len, F);
    /* The heard image's planes get the same edit (#1713). */
    float* dl;
    float* dr;
    if (le_heard_planes(e, ch, l, slot, &dl, &dr) &&
        le_slot_heard(e, ch, l, live)) {
      le_length_build_buffer(e, ch, l, live, LE_SLOT_HEARD_L, dl, edit,
                             old_len, len, F);
      le_length_build_buffer(e, ch, l, live, LE_SLOT_HEARD_R, dr, edit,
                             old_len, len, F);
    }
  }
}

int32_t le_engine_edit_length(le_engine* e, int32_t channel, int32_t edit,
                              uint64_t* request) {
  if (request) *request = 0;
  if (e == NULL || request == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= e->track_count || edit < LE_LENGTH_DOUBLE ||
      edit > LE_LENGTH_LAST_HALF) return LE_ERR_INVALID;
  le_engine_drain_events(e);
  le_track* t = &e->tracks[channel];
  const int32_t st = le_effective_state(t);
  const int32_t old_len = load_i32(&t->lanes[0].a_len);
  if ((st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) || old_len <= 0 ||
      (edit != LE_LENGTH_DOUBLE && old_len < 2)) return LE_ERR_INVALID;
  if (le_length_busy(e, channel)) return LE_ERR_NOT_READY;
  /* An attach in flight would land on the image this edit replaces. */
  if (le_heard_attach_pending(e, channel)) return LE_ERR_NOT_READY;
  /* The image is read from the live slot: not while the callback may still
   * write it (a seam fold, a punch tail; its end-of-block view). The payload
   * names the revision read, so a write that slips in before the callback
   * applies the edit refuses it there. */
  if (!atomic_load_explicit(&t->a_cache_source_readable,
                            memory_order_acquire)) return LE_ERR_NOT_READY;
  const uint32_t audio_rev =
      atomic_load_explicit(&t->a_audio_rev, memory_order_acquire);
  const int32_t half = (old_len + 1) / 2;
  const int32_t len = edit != LE_LENGTH_DOUBLE ? half
      : old_len > INT32_MAX / 2 ? INT32_MAX : 2 * old_len;
  const int32_t start = edit == LE_LENGTH_LAST_HALF ? old_len - half : 0;
  le_length_fit fit;
  const int32_t rc = le_length_fit_ctl(e, channel, len, 0, &fit);
  if (rc != LE_OK) return rc;
  /* Everything that can refuse the post is checked before the first change:
   * a free receipt, room in the ring (control is its only producer) and a
   * pin for the new slot. */
  int free_receipt = 0;
  for (int i = 0; i < LE_RING_CAPACITY && !free_receipt; ++i) {
    if (!e->receipts[i].request) free_receipt = 1;
  }
  const size_t tail = atomic_load_explicit(&e->ring.tail, memory_order_relaxed);
  const size_t head = atomic_load_explicit(&e->ring.head, memory_order_acquire);
  if (!free_receipt || tail - head >= e->ring.capacity - 1 ||
      t->outstanding_count >= 4 || e->next_request == UINT64_MAX) {
    return LE_ERR_NOT_READY;
  }
  const int32_t want = le_layer_slot_frames(e, len);
  const int32_t lanes = le_lanes_active(t);
  int32_t buffers = 0;
  for (int32_t l = 0; l < lanes; ++l) {
    buffers += le_slot_heard(e, channel, l, load_i32(&t->lanes[l].a_live))
                   ? 1 + LE_HEARD_PLANES
                   : 1;
  }
  const int32_t room = le_take_room_edit(
      e, channel, (int64_t)want * buffers * (int64_t)sizeof(float), len,
      buffers, 1);
  if (room != LE_OK) return room;
  /* Allocate every lane's buffer before the selection may evict the oldest
   * evictable entry, so an out-of-memory refusal changes nothing. */
  int evict;
  const int32_t slot =
      track_select_slot(e, channel, t->undo_count, t->redo_count,
                        t->outstanding_count, &evict);
  if (slot < 0) return LE_ERR_CAPACITY;
  float* fresh[LE_MAX_LANES] = {0};
  /* The edited image's heard image (#1713), where the take has one: its
   * planes, the size the clean slot will have, mapped here too, so a
   * refusal leaves nothing changed and an edit never drops an image. */
  float* hfresh[LE_MAX_LANES][LE_HEARD_PLANES] = {{0}};
  int failed = 0;
  for (int32_t l = 0; l < lanes && !failed; ++l) {
    const int reuse = le_slot_reusable(e, channel, l, slot, want);
    if (!reuse) {
      fresh[l] = (float*)le_rt_alloc((size_t)want * sizeof(float));
      failed = fresh[l] == NULL;
    }
    if (!failed &&
        le_slot_heard(e, channel, l, load_i32(&t->lanes[l].a_live))) {
      failed = !le_heard_alloc_planes(reuse ? t->lanes[l].pool_cap[slot] : want,
                                      &hfresh[l][0], &hfresh[l][1]);
    }
  }
  if (failed) { /* out of memory */
    for (int32_t l = 0; l < lanes; ++l) {
      le_rt_free(fresh[l]);
      le_rt_free(hfresh[l][0]);
      le_rt_free(hfresh[l][1]);
    }
    return LE_ERR_INVALID;
  }
  track_take_slot(e, channel, slot, evict);
  for (int32_t l = 0; l < lanes; ++l) {
    if (fresh[l] != NULL) {
      le_free_audio_buffer(e, t->lanes[l].pool[slot]);
      t->lanes[l].pool[slot] = fresh[l];
      t->lanes[l].pool_cap[slot] = want;
    }
    /* The slot is not live yet: what it held is freed at once. */
    if (hfresh[l][0] != NULL) {
      le_heard_adopt(e, channel, l, slot, hfresh[l][0], hfresh[l][1],
                     t->lanes[l].pool_cap[slot]);
    } else {
      (void)le_heard_match(e, channel, l, slot, 0, LE_HEARD_FREE);
    }
  }
  le_length_build(e, t, slot, edit, old_len, len);
  le_hist_entry file =
      le_hist_kind_entry(LE_HIST_LENGTH, load_i32(&t->lanes[0].a_live), 0);
  file.len = old_len;
  file.start = -start; /* the inverse map, for its Undo */
  const int32_t posted = le_length_post(e, channel, slot, len, start, &fit, 0,
                                        file, audio_rev, request);
  if (posted != LE_OK) return posted;
  le_dub_posted(t, slot, 0); /* pinned until filed */
  return LE_OK;
}

/* Undo (redo == 0) or Redo of the LENGTH entry on top of that stack: the same
 * command, re-applying the entry's image, length and playhead map. The
 * synchronous result is the post (as Undo to empty and Clear restore), and
 * the caller reports it: a refusal here is never counted in
 * length_history_refusals (#1168 review M1). A full command ring is refused
 * up front as LE_ERR_NOT_READY, as the edit itself is, so the tap is reported
 * as "wait" rather than as the push's LE_ERR_INVALID, which no caller
 * reports. */
static int32_t le_length_history(le_engine* e, int32_t ch, int redo) {
  le_track* t = &e->tracks[ch];
  if (le_length_busy(e, ch)) return LE_ERR_NOT_READY;
  const size_t tail = atomic_load_explicit(&e->ring.tail, memory_order_relaxed);
  const size_t head = atomic_load_explicit(&e->ring.head, memory_order_acquire);
  if (tail - head >= e->ring.capacity - 1) return LE_ERR_NOT_READY;
  const le_hist_entry top = redo ? t->redo_stack[t->redo_count - 1]
                                 : t->undo_stack[t->undo_count - 1];
  le_length_fit fit;
  const int32_t rc = le_length_fit_ctl(e, ch, top.len, top.retempo, &fit);
  if (rc != LE_OK) return rc;
  le_hist_entry file =
      le_hist_kind_entry(LE_HIST_LENGTH, load_i32(&t->lanes[0].a_live), 0);
  file.len = load_i32(&t->lanes[0].a_len);
  file.start = -top.start;
  file.retempo = top.retempo; /* its Redo derives the tempo again too */
  le_prefault_image(e, t, top.slot, top.len);
  return le_length_post(
      e, ch, top.slot, top.len, top.start, &fit, redo ? 2 : 1, file,
      atomic_load_explicit(&t->a_audio_rev, memory_order_acquire), NULL);
}

/* One buffer of a snapped close's as-pressed image (SEG-226): the frames
 * [0, P) of the recorded image [src], with the head [head] it had before
 * the close's seam fold put back, and the seam [P, P + n) folded into it, as
 * a close at P would have made it. */
static void le_take_snap_build(float* dst, const float* src, const float* head,
                               int32_t P, int32_t n) {
  memcpy(dst, src, (size_t)P * sizeof(float));
  if (n <= 0) return;
  memcpy(dst, head, (size_t)n * sizeof(float));
  if (P >= 2 * n) le_seam_fold_head(dst, src + P, n);
}

/* Whether what was read of the snapped close published as [seq] is whole: no
 * later close has begun to write over it. */
static int le_take_snap_rec_stands(le_engine* e, uint32_t seq) {
  atomic_thread_fence(memory_order_acquire);
  return atomic_load_explicit(&e->a_snap_rec_begin, memory_order_relaxed) ==
         seq;
}

/* SEG-226: files the Undo entry of a snapped close (control thread, from the
 * event drain). The callback published the close at the block start after
 * it: the press's length P, the snapped length G, the live slot and the
 * take's audio revision. While the take still holds that image untouched,
 * the as-pressed image is built in a free slot and filed as a LENGTH entry
 * that derives the tempo again from its length, so the first Undo returns
 * the take as pressed. A take that changed first (an overdub, a rec/dub
 * close, a Clear), or no free slot, leaves the snap without its entry. */
static void le_take_snap_collect(le_engine* e) {
  const uint32_t seq =
      atomic_load_explicit(&e->a_snap_rec_seq, memory_order_acquire);
  if (seq == e->snap_rec_seen) return;
  const int32_t ch = e->snap_rec_ch;
  const int32_t P = e->snap_rec_press;
  const int32_t n = e->snap_rec_n;
  const int32_t live = e->snap_rec_slot;
  const uint32_t heard = e->snap_rec_heard;
  const uint32_t rev = e->snap_rec_rev;
  if (!le_take_snap_rec_stands(e, seq)) return; /* a newer close replaces it */
  if (ch < 0 || ch >= e->track_count) {
    e->snap_rec_seen = seq;
    return;
  }
  le_track* t = &e->tracks[ch];
  const int32_t st = le_effective_state(t);
  if ((st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) ||
      load_i32(&t->lanes[0].a_live) != live ||
      atomic_load_explicit(&t->a_audio_rev, memory_order_acquire) != rev ||
      P <= 0 || n < 0 || n > e->snap_head_cap ||
      t->undo_count >= LE_POOL_SLOTS) {
    e->snap_rec_seen = seq; /* the take moved on: the snap stands alone */
    return;
  }
  /* Not while something is about to write or a tempo answer is pending:
   * the entry waits for the next drain. */
  if (le_length_busy(e, ch) || load_i32(&e->a_tempo_settling) ||
      !atomic_load_explicit(&t->a_cache_source_readable,
                            memory_order_acquire)) {
    return;
  }
  const int32_t lanes = le_lanes_active(t);
  const int32_t want = le_layer_slot_frames(e, P);
  int32_t buffers = 0;
  for (int32_t l = 0; l < lanes; ++l) {
    buffers += le_heard_has(e, ch, l, live) ? 1 + LE_HEARD_PLANES : 1;
  }
  const int32_t room = le_take_room_edit(
      e, ch, (int64_t)want * buffers * (int64_t)sizeof(float), P, buffers, 0);
  if (room == LE_ERR_NOT_READY) return;
  e->snap_rec_seen = seq;
  if (room != LE_OK) return;
  for (int32_t l = 0; l < lanes; ++l) {
    const le_lane* ln = &t->lanes[l];
    if (ln->pool[live] != NULL && ln->pool_cap[live] < P + n) return;
    /* A heard image whose head was not kept cannot be put back. */
    if (n > 0 && le_heard_has(e, ch, l, live) && !(heard & (1u << l))) return;
  }
  int evict;
  const int32_t slot = track_select_slot(e, ch, t->undo_count, t->redo_count,
                                         t->outstanding_count, &evict);
  if (slot < 0) return;
  float* fresh[LE_MAX_LANES] = {0};
  float* hfresh[LE_MAX_LANES][LE_HEARD_PLANES] = {{0}};
  int failed = 0;
  for (int32_t l = 0; l < lanes && !failed; ++l) {
    const int reuse = le_slot_reusable(e, ch, l, slot, want);
    if (!reuse) {
      fresh[l] = (float*)le_rt_alloc((size_t)want * sizeof(float));
      failed = fresh[l] == NULL;
    }
    if (!failed && le_heard_has(e, ch, l, live)) {
      failed = !le_heard_alloc_planes(reuse ? t->lanes[l].pool_cap[slot] : want,
                                      &hfresh[l][0], &hfresh[l][1]);
    }
  }
  if (failed) {
    for (int32_t l = 0; l < lanes; ++l) {
      le_rt_free(fresh[l]);
      le_rt_free(hfresh[l][0]);
      le_rt_free(hfresh[l][1]);
    }
    return;
  }
  track_take_slot(e, ch, slot, evict);
  for (int32_t l = 0; l < lanes; ++l) {
    if (fresh[l] != NULL) {
      le_free_audio_buffer(e, t->lanes[l].pool[slot]);
      t->lanes[l].pool[slot] = fresh[l];
      t->lanes[l].pool_cap[slot] = want;
    }
    if (hfresh[l][0] != NULL) {
      le_heard_adopt(e, ch, l, slot, hfresh[l][0], hfresh[l][1],
                     t->lanes[l].pool_cap[slot]);
    } else {
      (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
    }
  }
  const int32_t cap = e->snap_head_cap;
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    const float* head = e->snap_head + (size_t)(l * 3) * (size_t)cap;
    if (ln->pool[live] == NULL) {
      memset(ln->pool[slot], 0, (size_t)P * sizeof(float));
    } else {
      le_take_snap_build(ln->pool[slot], ln->pool[live], head, P, n);
    }
    float* dl;
    float* dr;
    float* sl;
    float* sr;
    if (le_heard_planes(e, ch, l, slot, &dl, &dr) &&
        le_heard_planes(e, ch, l, live, &sl, &sr)) {
      le_take_snap_build(dl, sl, head + cap, P, n);
      le_take_snap_build(dr, sr, head + 2 * cap, P, n);
    }
  }
  /* The callback may have written the take while it was read: then the
   * image is not the take's, and the slot (on no stack) is free again. */
  if (atomic_load_explicit(&t->a_audio_rev, memory_order_acquire) != rev ||
      load_i32(&t->lanes[0].a_live) != live ||
      !le_take_snap_rec_stands(e, seq)) {
    for (int32_t l = 0; l < lanes; ++l) {
      (void)le_heard_match(e, ch, l, slot, 0, LE_HEARD_FREE);
    }
    return;
  }
  le_hist_entry entry = le_hist_kind_entry(LE_HIST_LENGTH, slot, 0);
  entry.len = P;
  entry.start = 0; /* the playhead keeps its index, wrapped into P */
  entry.retempo = 1;
  t->undo_stack[t->undo_count++] = entry;
  le_publish_undo_depth(t);
}

/* SEG-226: a snapped take's Undo entry re-clocks the rig to the press, which
 * only a track alone in the rig can do. Once another track has content it is
 * dropped from the top of the Undo stack (its slot, on no stack, is free
 * again), so Undo goes on beneath it as if the snap had none. */
static void le_take_snap_prune(le_engine* e) {
  /* Each track's length is its own there, whatever the others hold. */
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return;
  int busy = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (le_effective_state(&e->tracks[c]) != LE_TRACK_EMPTY) ++busy;
  }
  if (busy < 2) return;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (t->length_pending || t->undo_count <= 0) continue;
    const le_hist_entry* top = &t->undo_stack[t->undo_count - 1];
    if (top->kind != LE_HIST_LENGTH || !top->retempo) continue;
    for (int32_t l = 0; l < le_lanes_active(t); ++l) {
      (void)le_heard_match(e, c, l, top->slot, 0, LE_HEARD_FREE);
    }
    t->undo_count--;
    le_publish_undo_depth(t);
  }
}

/* Counts an Undo or Redo tap on a length edit that did nothing where its
 * caller could not see it, for the host to report
 * (le_track_snapshot.length_history_refusals): a tap posted as LE_OK that the
 * callback then refused, or queued taps that stopped at the edit. A refusal
 * returned to the tap itself is NOT counted: the caller already reports that
 * result, and one tap must raise one notice (#1168 review M1). */
static void le_length_history_refused(le_track* t) {
  atomic_fetch_add_explicit(&t->a_length_history_refusals, 1u,
                            memory_order_relaxed);
}

/* Files a length motion once the callback acknowledged it (control thread,
 * from the event drain). Accepted: the callback dropped the old-length armed
 * shadows, so nothing outstanding is held any more; the replaced image moves
 * to the other stack (an edit retires Redo, §2.10) and is shrunk to its own
 * length. Refused: only the edit's pinned slot is released. */
static void le_length_collect(le_engine* e, le_track* t) {
  if (!t->length_pending ||
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire) <
          t->length_ack) return;
  const int32_t slot = t->length_pending - 1;
  t->length_pending = 0;
  if (load_i32(&t->a_length_result) != LE_OK) {
    /* An Undo or Redo the rig no longer fits: posted as OK, so say so now. */
    if (t->length_op != 0) le_length_history_refused(t);
    for (int k = 0; t->length_op == 0 && k < t->outstanding_count; ++k) {
      if (t->outstanding_slots[k] != slot) continue;
      t->outstanding_slots[k] = t->outstanding_slots[--t->outstanding_count];
      break;
    }
    return;
  }
  le_dub_reclaim(e, t);
  const le_hist_entry f = t->length_file;
  le_slot_released(e, (int32_t)(t - e->tracks), f.slot); /* SEG-300 */
  le_shrink_layer(e, (int32_t)(t - e->tracks), f.slot, f.len);
  const int32_t ch = (int32_t)(t - e->tracks);
  if (t->length_op == 1) {
    t->undo_count--;
    (void)le_redo_push(t, f);
    le_plog_push_ctrl(e, (le_command){.code = LE_PLOG_UNDO, .arg_i = ch});
  } else {
    if (t->length_op == 2) {
      t->redo_count--;
      le_plog_push_ctrl(e, (le_command){.code = LE_PLOG_REDO, .arg_i = ch});
    } else {
      le_clear_redo(t);
    }
    if (t->undo_count < LE_POOL_SLOTS) {
      t->undo_stack[t->undo_count] = f;
      t->undo_stack[t->undo_count++].seq = 0; /* a new edit (#1707) */
    }
  }
  le_publish_undo_depth(t);
  store_i32(&t->a_redo_depth, t->redo_count);
}

/* A fade of the track's current material to [target] (a toggle ignores it). */
static int32_t le_fade_start(le_engine* e, int32_t channel, float target,
                             float seconds, le_fade_op op, uint64_t* request) {
  if (request) *request = 0;
  if (!e || channel < 0 || channel >= e->track_count ||
      !isfinite(seconds) || seconds < LE_FADE_MIN_SECONDS) return LE_ERR_INVALID;
  const le_fade_image image = {1, target, seconds, e->fade_lifetime,
      atomic_load_explicit(&e->tracks[channel].a_fade_generation, memory_order_seq_cst)};
  return le_fade_admit(e, channel, image, op, request);
}

int32_t le_engine_toggle_fade(le_engine* e, int32_t channel, float seconds,
                              uint64_t* request) {
  return le_fade_start(e, channel, 1, seconds, LE_FADE_TOGGLE, request);
}

int32_t le_engine_fade_to(le_engine* e, int32_t channel, int32_t in,
                          float seconds, uint64_t* request) {
  return le_fade_start(e, channel, in ? 1 : 0, seconds, LE_FADE_TO, request);
}

int32_t le_engine_install_fade(le_engine* e, int32_t channel,
                               const le_fade_image* image, uint64_t* request) {
  if (!image) { if (request) *request = 0; return LE_ERR_INVALID; }
  return le_fade_admit(e, channel, *image, LE_FADE_INSTALL, request);
}

int32_t le_engine_read_request_result(le_engine* e, uint64_t request,
                                      int32_t* result) {
  if (!e || !request || !result) return LE_ERR_INVALID;
  for (int i = 0; i < LE_RING_CAPACITY; ++i) {
    if (e->receipts[i].request != request) continue;
    if (e->receipts[i].command > atomic_load_explicit(
          &e->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
    /* A Bounce that waits for a tail has published its command, not its
     * result: the callback still owes this receipt a write (SEG-213). */
    for (int ch = 0; ch < e->track_count; ++ch) {
      le_bounce_bundle* b = e->tracks[ch].bounce_inflight;
      if (le_bounce_pending(b) && b->receipt == i) return LE_ERR_NOT_READY;
    }
    *result = atomic_load_explicit(&e->receipts[i].result, memory_order_relaxed);
    e->receipts[i].request = 0;
    return LE_OK;
  }
  return LE_ERR_INVALID;
}

int32_t le_engine_set_record_offset(le_engine* engine, int32_t frames) {
  return le_push(engine, LE_CMD_SET_RECORD_OFFSET, frames, 0.0f);
}

int le_record_timing_valid(const le_record_timing_settings* v) {
  if (!v || v->default_timing < 0 || v->default_timing > 6 ||
      v->remembered_division < 0 || v->remembered_division > 5 ||
      (v->edit_mask & ~0x1ffu) ||
      (v->default_timing > 0 && v->remembered_division != v->default_timing - 1)) return 0;
  for (int c = 0; c < LE_MAX_TRACKS; ++c)
    if (v->track_timing[c] < -1 || v->track_timing[c] > 6) return 0;
  return 1;
}

int32_t le_engine_set_record_timing_settings(
    le_engine* e, const le_record_timing_settings* v) {
  if (!e || !le_record_timing_valid(v)) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&e->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (e->record_timing_command != 0 && e->record_timing_command >
      atomic_load_explicit(&e->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
  const le_record_timing_readback prior = le_record_timing_read(e, 0);
  if (!(v->edit_mask & 1u) &&
      (prior.default_timing != v->default_timing ||
       prior.remembered_division != v->remembered_division)) return LE_ERR_INVALID;
  for (int c = 0; c < LE_MAX_TRACKS; ++c) {
    if (!(v->edit_mask & (2u << c)) && prior.track_timing[c] != v->track_timing[c]) return LE_ERR_INVALID;
    if (c < e->track_count) {
      const int state = le_effective_state(&e->tracks[c]);
      if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) return LE_ERR_INVALID;
    }
  }
  const uint32_t revision = e->record_timing_posted_revision + 2u;
  const le_command command = {.code = LE_CMD_SET_RECORD_TIMING,
    .timing = {.settings = *v, .revision = revision}};
  const int32_t result = le_push_cmd(e, command);
  if (result == LE_OK) {
    e->record_timing_posted_revision = revision;
    e->record_timing_command = e->commands_posted;
  }
  return result;
}


int32_t le_engine_cancel_arm(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  /* Always publish: a launch may be queued ahead of us but not yet visible
   * in the polled snapshot. DISARM is cancellation-only, so it cannot stop old
   * playback/capture or erase audio, and cannot consume a later FIFO request. */
  const int result = le_push(engine, LE_CMD_DISARM, channel, 0.0f);
  if (result == LE_OK) {
    engine->armed[channel] = 0;
    le_ticket_launch_cancel(engine, channel);
  }
  return result;
}

/* Every track a count-in cancellation can reach: each one in its launch grace
 * is emptied by handle_record when the cancellation applies. */
static void le_ticket_grace_cohort(le_engine* engine) {
  for (int32_t c = 0; c < engine->track_count; ++c) le_ticket_launch_cancel(engine, c);
}

int32_t le_engine_cancel_count_in(le_engine* engine) {
  const int32_t rc = le_push(engine, LE_CMD_CANCEL_COUNT_IN, 0, 0.0f);
  if (rc == LE_OK) le_ticket_grace_cohort(engine);
  return rc;
}

/* Rec Stop (le_engine_stop_record_control), and with [park] the Rec-mode
 * Stop of the only audible loop (le_engine_stop_record_park, #1782). */
static int32_t le_stop_record(le_engine* engine, int32_t channel, int park,
                              int32_t following) {
  if (!engine || channel < 0 || channel >= engine->track_count || following < 0)
    return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire))
    return LE_ERR_NOT_RUNNING;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[channel];
  const int state = le_effective_state(t);
  int action = 0; /* immediate capture finish; callback never acquires */
  int cohort = load_i32(&engine->a_counting_in);
  for (int c = 0; c < engine->track_count; ++c)
    cohort |= load_i32(&engine->tracks[c].a_launch_grace);
#ifdef LE_NATIVE_TESTS
  if (le_test_stop_record_hook) le_test_stop_record_hook(engine, 1);
#endif
  /* A Stop that saw a countdown (or its launch grace) means "cancel the
   * cohort", never "finish a capture": post the cancel itself, so one that
   * lands after the commit and grace is a no-op instead of finalizing the
   * just-started defining take into a tiny master. The park still parks
   * after that cancel, and finishes no capture there either. */
  if (cohort && !park) return le_engine_cancel_count_in(engine);
  /* A park stops every track, one an Undo is bringing back included. */
  if (park && le_any_clear_undo_held(engine)) return LE_ERR_NOT_READY;
  if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) {
    const int quantized = le_effective_quantize(engine, channel) &&
        le_rig_effective_master_len(engine) > 0 &&
      le_transport_active(engine, channel);
    const int pending = engine->armed[channel] && load_i32(&t->a_pending);
    if (pending && quantized && engine->armed_trigger[channel] != 0)
      return LE_ERR_INVALID;
    /* A second Stop drops the armed end, unless it parks an overdub: then
     * it keeps the arm, so the pass still ends, and parks, on the grid. */
    const int keep = park && state == LE_TRACK_OVERDUBBING;
    if (quantized) action = pending && !keep ? 2 : 1;
  }
  if (park && !le_record_capacity(engine, 1 + (size_t)following))
    return LE_ERR_NOT_READY;
  const int result = le_push(engine, LE_CMD_STOP_RECORD_CONTROL, channel,
                             (float)(action + (park ? 4 : 0)));
  if (result == LE_OK && action) {
    engine->armed[channel] = action == 1;
    engine->armed_trigger[channel] = 0;
  }
  if (result == LE_OK) {
    /* Either half can empty a track: the count-in cancellation sweeps every
     * grace take, the finish may close a void take on this channel, and a
     * park stops every track, as le_engine_stop_track does. */
    le_ticket_grace_cohort(engine);
    if (park) {
      for (int32_t c = 0; c < engine->track_count; ++c)
        le_ticket_emptying(engine, c);
    } else {
      le_ticket_emptying(engine, channel);
    }
  }
  return result;
}

int32_t le_engine_stop_record_control(le_engine* engine, int32_t channel) {
  return le_stop_record(engine, channel, 0, 0);
}

int32_t le_engine_stop_record_park(le_engine* engine, int32_t channel,
                                   int32_t following) {
  return le_stop_record(engine, channel, 1, following);
}

int32_t le_engine_stop_track_when(le_engine* engine, int32_t channel,
                                  int32_t when, float seconds, int32_t last) {
  if (!engine || channel < 0 || channel >= engine->track_count ||
      when < LE_STOP_NOW || when > LE_STOP_FADE ||
      (when == LE_STOP_FADE && (!isfinite(seconds) || seconds < 0.0f))) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire))
    return LE_ERR_NOT_RUNNING;
  le_engine_drain_events(engine);
  int cohort = load_i32(&engine->a_counting_in);
  for (int32_t c = 0; c < engine->track_count; ++c)
    cohort |= load_i32(&engine->tracks[c].a_launch_grace);
  /* As le_stop_record: a stop that saw a countdown cancels it, and never
   * finishes the take that begins meanwhile. */
  if (cohort) return le_engine_cancel_count_in(engine);
  /* Whether it stops the whole rig is the callback's to say, whatever [last]
   * is: Sync's primary does, and a second press on a stop that waits. */
  if (le_any_clear_undo_held(engine)) return LE_ERR_NOT_READY;
  const int state = le_effective_state(&engine->tracks[channel]);
  const int grid =
      (state == LE_TRACK_RECORDING ||
       (state == LE_TRACK_OVERDUBBING && when != LE_STOP_END)) &&
      le_effective_quantize(engine, channel) &&
      le_rig_effective_master_len(engine) > 0 &&
      le_transport_active(engine, channel);
  const int32_t rc = le_push_cmd(
      engine, (le_command){.code = LE_CMD_STOP_TRACK,
                           .stop_track = {.channel = channel,
                                          .when = (uint8_t)when,
                                          .last = last != 0,
                                          .grid = (uint8_t)grid,
                                          .seconds = seconds}});
  if (rc != LE_OK) return rc;
  engine->armed[channel] = grid;
  engine->armed_trigger[channel] = 0;
  /* Any capture it ends may be a void take, on the tracks it takes along
   * too. */
  for (int32_t c = 0; c < engine->track_count; ++c)
    le_ticket_emptying(engine, c);
  return rc;
}

int32_t le_engine_finalize_take(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[channel];
  if (le_effective_state(t) != LE_TRACK_RECORDING) return LE_ERR_INVALID;
  /* The DEFINING take (nothing else holds the grid) is refused: finalizing it
   * here would let this call — in the app, a mode switch — set the session's
   * bar length to wherever the player happened to be mid-gesture. Same
   * question le_engine_record answers when it decides whether a fresh take
   * redefines the grid, asked from the other side; the master-length check is
   * the belt for the internal-CLEAR window where the published master has not
   * caught up with a grid redefinition already riding the ring. */
  if (load_i32(&engine->a_master_len) <= 0 ||
      !le_grid_still_needed(engine, channel)) {
    return LE_ERR_INVALID;
  }
  /* A LIVE pending arm on this channel — any trigger — belongs to another
   * command (B3b: armed[]/armed_trigger[] is shared across every arm-capable
   * command) and is refused, not consumed: the caller must retire it first
   * (le_engine_cancel_arm, which the app's FX entry already runs before this).
   * Finalizing under it would leave the arm to fire onto the settled loop as
   * a punch-in the user never asked for. A spent arm (already fired; the
   * published pending flag reads 0) is no obstacle — and armed[] is left
   * untouched either way, so this command provably cannot cancel anyone's
   * arm. */
  if (engine->armed[channel] && load_i32(&t->a_pending) != 0) {
    return LE_ERR_INVALID;
  }
  const int32_t rc = le_push(engine, LE_CMD_FINALIZE_TAKE, channel, 0.0f);
  if (rc == LE_OK) le_ticket_emptying(engine, channel); /* void take -> EMPTY */
  return rc;
}



/* ---- tempo grid (state + locks; see segno_engine_api.h's tempo section) ----
 * Plain le_push producers: validation that needs no engine state runs here on
 * the control thread; the D6 tempo lock is enforced on the AUDIO thread
 * (apply_command), the only side that owns track states — a locked command is
 * accepted by these wrappers and dropped there. */

/* The clock source as the control thread must assume it (#1228): the one the
 * latest accepted le_engine_set_clock_sync asked for while that call is still
 * queued, else the one the audio thread applied (a refused call leaves the
 * applied source in force). The callback rechecks the applied source, so a
 * tempo setter queued before the source changed cannot slip in either way. */
static int32_t le_clock_source_effective(le_engine* engine) {
  if (engine->clock_sync_posted !=
      atomic_load_explicit(&engine->a_clock_receipt, memory_order_acquire)) {
    return engine->clock_source_requested;
  }
  return load_i32(&engine->a_clock_source);
}

static int le_clock_external_requested(le_engine* engine) {
  return engine != NULL && le_clock_source_effective(engine) >= 0;
}

int32_t le_engine_set_tempo(le_engine* engine, float bpm) {
  /* Clamped to 30..300 by the audio thread on apply (matching the old stack's
   * observable clamp-on-read behaviour). */
  if (le_clock_external_requested(engine)) return LE_ERR_EXTERNAL_CLOCK;
  const int32_t held = le_any_clear_undo_settle(engine);
  if (held != LE_OK) return held;
  /* A tempo that would stretch the loops past the longest loop is refused
   * here, where the caller hears of it before it stores the tempo. */
  if (engine != NULL &&
      le_tempo_follow_now(engine) == LE_TEMPO_FOLLOW_RETIMES) {
    float to = !(bpm >= LE_GRID_TEMPO_MIN) ? LE_GRID_TEMPO_MIN
               : bpm > LE_GRID_TEMPO_MAX   ? LE_GRID_TEMPO_MAX
                                           : bpm;
    if (le_retime_length(engine, &to,
                         load_f32(&engine->a_recorded_tempo_bits),
                         load_i32(&engine->a_rec_master_len),
                         load_i32(&engine->a_master_len)) == 0) {
      return LE_ERR_CAPACITY;
    }
  }
  return le_push(engine, LE_CMD_SET_TEMPO, 0, bpm);
}

int32_t le_engine_restore_tempo(le_engine* engine, float bpm, int32_t source) {
  if (engine == NULL || !le_restored_tempo_valid(bpm, source)) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (source != LE_TEMPO_SOURCE_NONE && le_clock_external_requested(engine)) {
    return LE_ERR_EXTERNAL_CLOCK;
  }
  if (load_i32(&engine->a_counting_in) ||
      engine->clock_commands_posted !=
          atomic_load_explicit(&engine->a_clock_commands_applied,
                               memory_order_acquire)) return LE_ERR_NOT_READY;
  if (le_transport_active(engine, -1)) return LE_ERR_NOT_READY;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    const int32_t state = le_effective_state(t);
    if (state == LE_TRACK_PLAYING || state == LE_TRACK_RECORDING ||
        state == LE_TRACK_OVERDUBBING || engine->armed[c] ||
        load_i32(&t->a_pending) || t->cancel_pending ||
        t->clear_restore_pending ||
        t->state_cmds_posted !=
            atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
      return LE_ERR_NOT_READY;
    }
  }
  return le_push(engine, LE_CMD_RESTORE_TEMPO, source, bpm);
}

/* The control-thread reading of le_tempo_locked (engine_process.c), from the
 * published and posted state, plus anything about to start a take: a count-in,
 * a pending or launching record, a record or arm posted and not yet applied
 * (the clocked commands), or a state change not yet applied. The callback
 * rechecks the lock and a pending record itself. */
static int le_clear_tempo_blocked(le_engine* engine) {
  if (load_i32(&engine->a_counting_in) ||
      engine->clock_commands_posted !=
          atomic_load_explicit(&engine->a_clock_commands_applied,
                               memory_order_acquire)) return 1;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    if (load_i32(&t->a_pending) ||
        load_i32(&t->a_pending_launch) || t->cancel_pending ||
        t->clear_restore_pending ||
        t->state_cmds_posted !=
            atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
      return 1;
    }
  }
  return le_tempo_held(engine);
}

int32_t le_engine_clear_tempo(le_engine* engine) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (le_clock_external_requested(engine)) return LE_ERR_EXTERNAL_CLOCK;
  if (le_clear_tempo_blocked(engine)) return LE_ERR_NOT_READY;
  return le_push(engine, LE_CMD_CLEAR_TEMPO, 0, 0.0f);
}

int32_t le_engine_scale_loop_bars(le_engine* engine, int32_t direction) {
  if (engine == NULL || direction == 0) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (le_clock_external_requested(engine)) return LE_ERR_EXTERNAL_CLOCK;
  const int32_t held = le_any_clear_undo_settle(engine);
  if (held != LE_OK) return held;
  return le_push(engine, LE_CMD_SCALE_LOOP_BARS, direction > 0 ? 1 : -1, 0.0f);
}

int32_t le_engine_set_time_signature(le_engine* engine, int32_t num,
                                     int32_t den) {
  /* Reject unsupported signatures outright (the audio thread re-validates so
   * a raw post_command cannot sneak one through either). */
  if (!le_grid_signature_valid(num, den)) return LE_ERR_INVALID;
  const int32_t held = le_any_clear_undo_settle(engine);
  if (held != LE_OK) return held;
  return le_push(engine, LE_CMD_SET_TIME_SIGNATURE, num, (float)den);
}

int32_t le_engine_tap_tempo(le_engine* engine) {
  if (le_clock_external_requested(engine)) return LE_ERR_EXTERNAL_CLOCK;
  const int32_t held = le_any_clear_undo_settle(engine);
  if (held != LE_OK) return held;
  return le_push(engine, LE_CMD_TAP_TEMPO, 0, 0.0f);
}

int32_t le_engine_set_sync_tempo(le_engine* engine, int32_t on) {
  /* Off, a take on its way back would return with no beats. */
  const int32_t held = le_any_clear_undo_settle(engine);
  if (held != LE_OK) return held;
  return le_push(engine, LE_CMD_SET_SYNC_TEMPO, 0, on ? 1.0f : 0.0f);
}


/* ---- looper mode (B2a, D4; see segno_engine_api.h's looper-mode section) ----
 * Control validates effective transport and spans before posting. The audio
 * thread rechecks the actual state and spans before applying, because earlier
 * queued commands can change the rig after this gate accepts the request. */

/* Whether the recorded spans fit [mode] as they are (accepted design, slice
 * 2), measured against le_mode_base_channel's base: MULTI needs every take
 * to have the shortest one's span; SYNC/BAND need 1/2, 1, 2 or 4 times the
 * primary; SONG/FREE take anything. Takes from different tempos compare in
 * laps (le_mode_take_fits, SEG-209). */
/* The control thread's base pick, and the span it picked, from ONE read each.
 *
 * Two things separate it from [le_mode_base_channel], which the audio thread
 * shares. It measures [le_effective_len], so a restore or an emptying that is
 * posted but not yet applied is measured as the audio thread will find it —
 * the gate and the switch then agree instead of one accepting spans the other
 * re-clocks. And it hands back the length it chose, so the caller cannot
 * re-read a field the audio thread may have zeroed in between: that second
 * read is what made `len % base` a division by zero during the two writes
 * handle_clear's freeze path does in one block.
 *
 * Returns the channel, or -1 when nothing is recorded; *out_len carries its
 * length and is 0 in that case. */
static int32_t le_ctl_mode_base_excluding(le_engine* engine, int32_t mode,
                                          uint32_t exclude, int32_t* out_len);
static int32_t le_ctl_mode_base(le_engine* engine, int32_t mode,
                                int32_t* out_len) {
  return le_ctl_mode_base_excluding(engine, mode, 0, out_len);
}

/* The same pick over every track but those in `exclude` (#1202: a Bounce
 * destination is measured against the rig it joins, not the take it
 * replaces). */
static int32_t le_ctl_mode_base_excluding(le_engine* engine, int32_t mode,
                                          uint32_t exclude, int32_t* out_len) {
  *out_len = 0;
  if (mode == LE_LOOPER_MODE_MULTI) {
    int32_t best = -1;
    int32_t best_len = 0;
    for (int32_t c = 0; c < engine->track_count; ++c) {
      if (exclude & (1u << c)) continue;
      const int32_t len = le_effective_len(&engine->tracks[c]);
      if (len <= 0) continue;
      if (best < 0 || len < best_len) {
        best = c;
        best_len = len;
      }
    }
    *out_len = best_len;
    return best;
  }
  const int32_t crowned = load_i32(&engine->a_primary_track);
  if (crowned >= 0 && crowned < engine->track_count &&
      !(exclude & (1u << crowned))) {
    const int32_t len = le_effective_len(&engine->tracks[crowned]);
    if (len > 0) {
      *out_len = len;
      return crowned;
    }
  }
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (exclude & (1u << c)) continue;
    const int32_t len = le_effective_len(&engine->tracks[c]);
    if (len > 0) {
      *out_len = len;
      return c;
    }
  }
  return -1;
}

static int le_spans_fit_mode(le_engine* engine, int32_t mode) {
  if (mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_FREE) return 1;
  int32_t base = 0;
  const int32_t base_ch = le_ctl_mode_base(engine, mode, &base);
  if (base_ch < 0 || base <= 0) return 1; /* an empty rig fits every mode */
  const int32_t base_lap = le_effective_lap(engine, &engine->tracks[base_ch]);
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    if (!le_mode_take_fits(mode, base, base_lap, le_effective_len(t),
                           le_effective_lap(engine, t))) {
      return 0;
    }
  }
  return 1;
}

/* Which of two clearings of the same size le_engine_looper_mode_unfit
 * offers. Sync and Band keep the timing track when only one of them does
 * (`timing` is its bit, 0 for Multi); otherwise the lowest-numbered track the
 * two disagree on is kept. */
static int le_unfit_preferred(uint32_t clear, uint32_t best, uint32_t timing) {
  if ((clear & timing) != (best & timing)) return (clear & timing) == 0;
  const uint32_t differ = clear ^ best;
  const uint32_t lowest = differ & (~differ + 1u);
  return (clear & lowest) == 0;
}

int32_t le_engine_looper_mode_unfit(le_engine* engine, int32_t mode) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (mode < LE_LOOPER_MODE_MULTI || mode > LE_LOOPER_MODE_FREE) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_FREE) return 0;
  /* One read of each length, as le_ctl_mode_base takes it: the candidates
   * below are measured against spans that cannot change under them. */
  int32_t lens[LE_MAX_TRACKS] = {0};
  int32_t laps[LE_MAX_TRACKS] = {0};
  uint32_t recorded = 0;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    lens[c] = le_effective_len(&engine->tracks[c]);
    laps[c] = le_effective_lap(engine, &engine->tracks[c]);
    if (lens[c] > 0) recorded |= 1u << c;
  }
  if (recorded == 0) return 0;
  /* The track Sync and Band measure against today: the crowned one when it
   * holds a take, else the lowest recorded. Multi has none: its base is the
   * shortest take that stays. */
  int32_t timing = -1;
  if (mode != LE_LOOPER_MODE_MULTI) {
    const int32_t crowned = load_i32(&engine->a_primary_track);
    if (crowned >= 0 && crowned < engine->track_count && lens[crowned] > 0) {
      timing = crowned;
    } else {
      for (int32_t c = 0; c < engine->track_count && timing < 0; ++c) {
        if (lens[c] > 0) timing = c;
      }
    }
  }
  const uint32_t timing_bit = timing < 0 ? 0u : 1u << timing;
  uint32_t best = 0;
  int32_t best_count = -1;
  /* Each recorded track in turn is the base the others are measured
   * against. What must go for it to be the base: every take that does not
   * fit it and, for another track than today's timing track, that track and
   * every recorded track below the candidate (le_ctl_mode_base then picks
   * it). In Multi a shorter take never fits, so the candidate is the
   * shortest that stays. */
  for (int32_t p = 0; p < engine->track_count; ++p) {
    if (lens[p] <= 0) continue;
    uint32_t clear = 0;
    for (int32_t c = 0; c < engine->track_count; ++c) {
      if (!le_mode_take_fits(mode, lens[p], laps[p], lens[c], laps[c])) {
        clear |= 1u << c;
      }
    }
    if (timing >= 0 && p != timing) {
      clear |= timing_bit | (recorded & ((1u << p) - 1u));
    }
    int32_t count = 0;
    for (uint32_t bits = clear; bits != 0; bits &= bits - 1u) ++count;
    if (best_count < 0 || count < best_count ||
        (count == best_count && le_unfit_preferred(clear, best, timing_bit))) {
      best = clear;
      best_count = count;
    }
  }
  return (int32_t)best;
}

/* What a take, a count-in or an armed action says to a command that sets the
 * shared loop again: CAPTURING, QUEUED, or OPEN when none stands in the way. */
static int32_t le_reclock_gate(le_engine* engine) {
  le_engine_drain_events(engine);
  if (load_i32(&engine->a_counting_in)) return LE_MODE_GATE_CAPTURING;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    const int32_t st = le_effective_state(t);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire)) {
      return LE_MODE_GATE_CAPTURING;
    }
  }
  /* A Bounce still to clear or bring back its sources (#1202), or an Undo still
   * to bring a cleared take back (SEG-311): the takes the mode would hold are
   * not known until it lands. */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    const le_bounce_bundle* b = engine->tracks[c].bounce_inflight;
    if ((b != NULL && b->target.members != 0) ||
        le_clear_undo_held(&engine->tracks[c])) return LE_MODE_GATE_QUEUED;
  }
  /* Read before a_pending: with nothing in flight, every arm posted so far
   * has been applied and what it published is visible below. */
  const int in_flight =
      engine->commands_posted > atomic_load_explicit(&engine->a_commands_published,
                                                     memory_order_acquire);
  for (int32_t c = 0; c < engine->track_count; ++c) {
    /* EITHER, not both, while a command is in flight. The audio thread blocks
     * the switch on pending_record alone, so an arm posted but not yet
     * applied — armed here, not yet published there — would pass a both-sides
     * test and then be dropped on the audio thread with the caller already
     * told LE_OK. The reverse pair (a disarm posted but not applied) reports
     * QUEUED for the length of one block; a refusal the next poll clears
     * beats a switch that vanishes. Once every command has been applied,
     * `armed` without a published pending is an arm that fired (the control
     * flag is only reset by the next arm on that track): nothing is queued. */
    if (load_i32(&engine->tracks[c].a_pending) ||
        (engine->armed[c] && in_flight)) {
      return LE_MODE_GATE_QUEUED;
    }
  }
  return LE_MODE_GATE_OPEN;
}

/* PLAYING when a take plays, which that command stops first; else OPEN. */
static int32_t le_playing_gate(le_engine* engine) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    /* Effective on BOTH halves: le_restore_clear does not publish the length
     * it restores, so a raw read here reports a restored-but-unapplied track
     * as empty and the switch lands on spans this gate never measured. */
    if (le_effective_state(t) == LE_TRACK_PLAYING && le_effective_len(t) > 0) {
      return LE_MODE_GATE_PLAYING;
    }
  }
  return LE_MODE_GATE_OPEN;
}

int32_t le_engine_looper_mode_gate(le_engine* engine, int32_t mode) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (mode < LE_LOOPER_MODE_MULTI || mode > LE_LOOPER_MODE_FREE) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (mode == load_i32(&engine->a_looper_mode)) return LE_MODE_GATE_OPEN;
  const int32_t busy = le_reclock_gate(engine);
  if (busy != LE_MODE_GATE_OPEN) return busy;
  if (!le_spans_fit_mode(engine, mode)) return LE_MODE_GATE_SPANS;
  return le_playing_gate(engine);
}

static int32_t le_post_clock_command(le_engine* engine, int32_t code,
                                       int32_t value) {
  uint32_t sequence = engine->clock_commands_posted + 1;
  if (sequence == 0) sequence = 1; /* zero belongs to raw, untracked commands */
  const int32_t rc = le_push_cmd(engine, (le_command){.code = code,
                                                     .clock = {value, sequence}});
  if (rc == LE_OK) engine->clock_commands_posted = sequence;
  return rc;
}

static int32_t le_post_mode_with_presets(le_engine* engine, int32_t mode,
                                          const int32_t* bars, int32_t count) {
  const int32_t gate = le_engine_looper_mode_gate(engine, mode);
  if (gate < 0) return gate;
  if (gate == LE_MODE_GATE_CAPTURING || gate == LE_MODE_GATE_QUEUED ||
      gate == LE_MODE_GATE_SPANS) return LE_ERR_INVALID;
  if (count == 0 && mode == load_i32(&engine->a_looper_mode)) return LE_OK;
  uint32_t sequence = engine->clock_commands_posted + 1;
  if (sequence == 0) sequence = 1;
  le_command cmd = {.code = LE_CMD_SET_LOOPER_MODE,
                    .presets = {.mode = mode, .sequence = sequence,
                                .count = count}};
  if (count > 0) memcpy(cmd.presets.bars, bars, (size_t)count * sizeof(*bars));
  const int32_t result = le_push_cmd(engine, cmd);
  if (result == LE_OK) engine->clock_commands_posted = sequence;
  return result;
}

int32_t le_engine_set_looper_mode(le_engine* engine, int32_t mode) {
  return le_post_mode_with_presets(engine, mode, NULL, 0);
}

int32_t le_engine_set_looper_mode_with_presets(
    le_engine* engine, int32_t mode, const int32_t* bars, int32_t count) {
  const int32_t result = le_length_presets_check(engine, bars, count);
  if (result != LE_OK) return result;
  return le_post_mode_with_presets(engine, mode, bars, count);
}

/* ---- primary track / Sync + Band (B3/B3b, D16/D18) ---- */

int32_t le_engine_timing_track_gate(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  const int32_t mode = load_i32(&engine->a_looper_mode);
  if ((mode != LE_LOOPER_MODE_SYNC && mode != LE_LOOPER_MODE_BAND) ||
      load_i32(&engine->a_primary_track) == channel) {
    return LE_MODE_GATE_OPEN;
  }
  /* First, because it applies what the callback finished (a queued Undo can
   * empty a track), and the lengths are read after that. */
  const int32_t busy = le_reclock_gate(engine);
  le_timing_take takes[LE_MAX_TRACKS];
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    takes[c] = (le_timing_take){le_effective_len(t),
                                le_effective_lap(engine, t),
                                load_i32(&t->a_anchor)};
  }
  if (le_clear_undo_held(&engine->tracks[channel])) return busy; /* SEG-311 */
  /* Only the designation moves. */
  if (takes[channel].len <= 0) return LE_MODE_GATE_OPEN;
  if (busy != LE_MODE_GATE_OPEN) return busy;
  int32_t beats = 0;
  if (!le_timing_fits(mode, channel, takes, engine->track_count,
                      load_i32(&engine->a_loop_beats),
                      load_i32(&engine->a_ts_num), &beats)) {
    return LE_MODE_GATE_SPANS;
  }
  return le_playing_gate(engine);
}

int32_t le_engine_set_rhythm_tracks(le_engine* engine, uint32_t mask) {
  if (engine == NULL) return LE_ERR_INVALID;
  atomic_store_explicit(&engine->a_rhythm_mask, mask, memory_order_relaxed);
  return LE_OK;
}

int32_t le_engine_crown_primary(le_engine* engine, int32_t channel) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  const int32_t gate = le_engine_timing_track_gate(engine, channel);
  if (gate == LE_MODE_GATE_CAPTURING || gate == LE_MODE_GATE_QUEUED ||
      gate == LE_MODE_GATE_SPANS) return LE_ERR_INVALID;
  return le_post_clock_command(engine, LE_CMD_CROWN_PRIMARY, channel);
}

/* One Shot is a live setting in every mode; the callback owns its pass edge. */

int32_t le_engine_set_one_shot(le_engine* engine, int32_t channel,
                               int32_t enabled) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_ONE_SHOT, channel, enabled ? 1.0f : 0.0f);
}

int32_t le_engine_set_one_shot_mask(le_engine* engine, uint32_t channels,
                                    int32_t enabled) {
  if (engine == NULL) return LE_ERR_INVALID;
  const uint32_t valid = (1u << engine->track_count) - 1u;
  if (channels == 0 || (channels & ~valid) != 0) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_ONE_SHOT_MASK, (int32_t)channels,
                 enabled ? 1.0f : 0.0f);
}

/* ---- the native MIDI input sink (#1228 Part 1; segno_engine_api.h) ----
 * The capture handle begins with its le_midi_sink (pinned by a static
 * assertion in midi.c), so the engine binds it without linking midi.c. */

int32_t le_engine_attach_midi_input(le_engine* engine, le_midi* m,
                                    int32_t port) {
  if (engine == NULL || m == NULL || port < 0 || port >= LE_MAX_MIDI_PORTS) {
    return LE_ERR_INVALID;
  }
  le_midi_sink* sink = (le_midi_sink*)(void*)m;
  /* The port has a new device between the two bindings, so that no device is
   * ever sent a clock it is the source of. */
  le_midi_port_unbind(&engine->midi_ports[port]);
  le_clock_send_input_device(engine, port, sink->device);
  le_midi_sink_bind(sink, &engine->midi_ports[port]);
  return LE_OK;
}

int32_t le_engine_detach_midi_input(le_engine* engine, int32_t port) {
  if (engine == NULL || port < 0 || port >= LE_MAX_MIDI_PORTS) {
    return LE_ERR_INVALID;
  }
  le_midi_port_unbind(&engine->midi_ports[port]);
  return LE_OK;
}

/* ---- MIDI clock (Phase C/E, D15; see segno_engine_api.h's MIDI-clock
 * section) ---- */

/* Whether the rig is in the middle of a take, as far as the control thread
 * can see: a count-in, a capture, an arm or a queued start (#1228: the clock
 * source cannot change under a take). */
static int le_clock_sync_blocked(le_engine* engine) {
  if (load_i32(&engine->a_counting_in)) return 1;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    const int32_t state = le_effective_state(t);
    if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING ||
        engine->armed[c] || load_i32(&t->a_pending)) {
      return 1;
    }
  }
  return 0;
}

int32_t le_engine_set_clock_sync(le_engine* engine, int32_t source_port,
                                 int32_t follow_transport,
                                 int32_t loss_policy) {
  if (engine == NULL || source_port < -1 || source_port >= LE_MAX_MIDI_PORTS ||
      (follow_transport != 0 && follow_transport != 1) ||
      (loss_policy != LE_CLOCK_LOSS_KEEP_PLAYING &&
       loss_policy != LE_CLOCK_LOSS_STOP_LOOPS)) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (source_port != le_clock_source_effective(engine) &&
      le_clock_sync_blocked(engine)) {
    return LE_ERR_SYNC_LOCKED;
  }
  le_command cmd = {.code = LE_CMD_SET_CLOCK_SYNC};
  cmd.clock_sync.port = source_port;
  cmd.clock_sync.follow_transport = follow_transport;
  cmd.clock_sync.loss_policy = loss_policy;
  cmd.clock_sync.sequence = engine->clock_sync_posted + 1u;
  const int32_t rc = le_push_cmd(engine, cmd);
  if (rc != LE_OK) return rc;
  engine->clock_sync_posted++;
  engine->clock_source_requested = source_port;
  return LE_OK;
}

/* ---- click + count-in (A2; see segno_engine_api.h's click section) ---- */

int32_t le_engine_set_click_mode(le_engine* engine, int32_t mode) {
  if (!engine || mode < LE_CLICK_OFF || mode > LE_CLICK_PLAY_REC) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (engine->click_mode_command != 0 && engine->click_mode_command >
      atomic_load_explicit(&engine->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
  for (int c = 0; c < engine->track_count; ++c) {
    const int state = load_i32(&engine->tracks[c].a_state);
    if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) return LE_ERR_INVALID;
  }
  const uint32_t revision = engine->click_mode_posted_revision + 1u;
  const int32_t result = le_push_cmd(engine, (le_command){
      .code = LE_CMD_SET_CLICK_MODE, .click = {.mode = mode, .revision = revision}});
  if (result == LE_OK) {
    engine->click_mode_posted_revision = revision;
    engine->click_mode_command = engine->commands_posted;
  }
  return result;
}

int32_t le_engine_set_click_output(le_engine* engine, int32_t mask) {
  /* trackmask arm (channel unused) so all 32 mask bits round-trip exactly,
   * like the other mask commands. Bits beyond the negotiated output range are
   * simply never summed into. */
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_CLICK_OUTPUT,
                                          .trackmask = {0, (uint32_t)mask}});
}

int32_t le_engine_set_click_volume(le_engine* engine, float volume) {
  /* Clamped to 0..LE_MAX_GAIN by the audio thread on apply (the SET_VOLUME
   * pattern). */
  return le_push(engine, LE_CMD_SET_CLICK_VOLUME, 0, volume);
}

int32_t le_engine_set_record_start(le_engine* engine, int32_t bars,
                                    int32_t sound_start, int32_t edit_kind) {
  if (!engine || (bars != 0 && bars != 1 && bars != 2 && bars != 4) ||
      (sound_start != 0 && sound_start != 1) || (bars > 0 && sound_start) ||
      edit_kind < LE_RECORD_START_COUNT_IN || edit_kind > LE_RECORD_START_RESTORE)
    return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) return LE_ERR_NOT_RUNNING;
  if (engine->record_start_command > atomic_load_explicit(
          &engine->a_commands_published, memory_order_acquire)) return LE_ERR_NOT_READY;
  for (int c = 0; c < engine->track_count; ++c) {
    const int state = load_i32(&engine->tracks[c].a_state);
    if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) return LE_ERR_INVALID;
  }
  const uint32_t revision = engine->record_start_posted_revision + 1u;
  const int32_t result = le_push_cmd(engine, (le_command){
      .code = LE_CMD_SET_RECORD_START,
      .record_start = {sound_start ? -1 : bars, edit_kind, revision}});
  if (result == LE_OK) {
    engine->record_start_posted_revision = revision;
    engine->record_start_command = engine->commands_posted;
  }
  return result;
}

/* ---- track length presets (A6, D17; see segno_engine_api.h's section doc for
 * the full preset x click-mode matrix) ---- */

static int32_t le_length_preset_check(le_engine* engine, int32_t bars) {
  if (bars < 0 || bars > LE_LENGTH_PRESET_MAX_BARS) return LE_ERR_INVALID;
  if (bars > 0) {
    /* D17 allocation guard: `bars` bars of the CURRENT time signature at the
     * slowest possible tempo (30 BPM, LE_GRID_TEMPO_MIN) must fit within
     * max_loop_frames — checked here, before recording starts, rather than
     * discovered mid-take. Any signature is possible pre-lock, so this reads
     * the signature live rather than assuming 4/4. A tempo at or above 30 BPM
     * (the engine's floor) only ever needs FEWER frames per bar, so passing
     * this check at 30 BPM guarantees every reachable actual tempo fits too. */
    int32_t num = load_i32(&engine->a_ts_num);
    if (num <= 0) num = 4;
    const int32_t sr = engine->sample_rate > 0 ? engine->sample_rate : 48000;
    const le_tempo_grid worst = {LE_GRID_TEMPO_MIN, num,
                                 load_i32(&engine->a_ts_den), sr};
    const double fpbar = le_grid_frames_per_bar(&worst);
    if (fpbar > 0.0 && (double)bars * fpbar > (double)engine->max_loop_frames) {
      return LE_ERR_CAPACITY;
    }
  }
  return LE_OK;
}

int32_t le_length_presets_check(le_engine* engine, const int32_t* bars,
                               int32_t count) {
  if (engine == NULL || bars == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (count != engine->track_count || count <= 0 || count > LE_MAX_TRACKS) {
    return LE_ERR_INVALID;
  }
  /* Recheck at callback consumption too: capture can begin after enqueue.
   * A vector controls future recordings and must not change during capture. */
  for (int32_t c = 0; c < count; ++c) {
    const int32_t state = atomic_load_explicit(
        &engine->tracks[c].a_state, memory_order_acquire);
    if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) {
      return LE_ERR_INVALID;
    }
  }
  for (int32_t c = 0; c < count; ++c) {
    const int32_t result = le_length_preset_check(engine, bars[c]);
    if (result != LE_OK) return result;
  }
  return LE_OK;
}

int32_t le_engine_set_track_length_preset(le_engine* engine, int32_t channel,
                                         int32_t bars) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  const int32_t result = le_length_preset_check(engine, bars);
  if (result != LE_OK) return result;
  return le_push(engine, LE_CMD_SET_LENGTH_PRESET, channel, (float)bars);
}

int32_t le_engine_set_track_length_presets(
    le_engine* engine, const int32_t* bars, int32_t count) {
  const int32_t result = le_length_presets_check(engine, bars, count);
  if (result != LE_OK) return result;
  le_command cmd = {.code = LE_CMD_SET_LENGTH_PRESETS,
                    .presets = {.count = count}};
  memcpy(cmd.presets.bars, bars, (size_t)count * sizeof(*bars));
  return le_push_cmd(engine, cmd);
}

int32_t le_engine_set_rec_dub(le_engine* engine, int32_t enabled) {
  if (engine == NULL) return LE_ERR_INVALID;
  engine->rec_dub = enabled ? 1 : 0;
  return LE_OK;
}

int32_t le_engine_set_take_snap(le_engine* engine, int32_t enabled) {
  if (engine == NULL) return LE_ERR_INVALID;
  store_i32(&engine->a_take_snap, enabled ? 1 : 0);
  return LE_OK;
}

int32_t le_engine_set_master_gain(le_engine* engine, float gain) {
  /* Posted through the ring (drained on the audio thread, which clamps to 0..1
   * and publishes to a_master_gain_bits) so it orders with the rest of the
   * command stream, exactly like le_engine_set_track_volume. */
  return le_push(engine, LE_CMD_SET_MASTER_GAIN, 0, gain);
}

int32_t le_engine_set_tuner_input(le_engine* engine, int32_t input) {
  if (engine == NULL) return LE_ERR_INVALID;
  /* Posted through the ring so arming orders with the rest of the command
   * stream; the audio thread validates the channel against what the device
   * actually negotiated and resets the analysis state on every change. */
  return le_push(engine, LE_CMD_SET_TUNER_INPUT, input, 0.0f);
}

int32_t le_engine_set_tuner_mute(le_engine* engine, uint32_t input_mask) {
  if (engine == NULL) return LE_ERR_INVALID;
  /* Through the ring, after any arm already posted, so "arm, then mute"
   * orders the way the caller wrote it; the audio thread refuses a mask
   * while disarmed and drops bits for inputs the device lacks. */
  return le_push(engine, LE_CMD_SET_TUNER_MUTE, (int32_t)input_mask, 0.0f);
}

int32_t le_engine_set_limiter(le_engine* engine, int32_t enabled,
                              float ceiling) {
  if (engine == NULL) return LE_ERR_INVALID;
  /* Independent published atomics (no ordering vs. the command stream), so the
   * control thread stores them directly. Clamp the ceiling to a sane (0,1]. */
  if (ceiling <= 0.0f) ceiling = 0.99f;
  if (ceiling > 1.0f) ceiling = 1.0f;
  store_f32(&engine->a_limiter_ceiling_bits, ceiling);
  store_i32(&engine->a_limiter_enabled, enabled ? 1 : 0);
  le_plog_push_ctrl(engine, (le_command){.code = LE_PLOG_SET_LIMITER,
                                        .arg_i = enabled ? 1 : 0,
                                        .arg_f = ceiling});
  return LE_OK;
}

int32_t le_engine_set_overdub_feedback(le_engine* engine, float feedback) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (feedback < 0.0f) feedback = 0.0f;
  if (feedback > 1.0f) feedback = 1.0f;
  store_f32(&engine->a_overdub_fb_bits, feedback);
  le_plog_push_ctrl(engine, (le_command){.code = LE_PLOG_SET_OVERDUB_FEEDBACK,
                                        .arg_f = feedback});
  return LE_OK;
}

int32_t le_engine_set_track_overdub_feedback(le_engine* engine,
                                             int32_t channel, float feedback) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (feedback < 0.0f) {
    feedback = -1.0f; /* inherit */
  } else if (feedback > 1.0f) {
    feedback = 1.0f;
  }
  store_f32(&engine->tracks[channel].a_overdub_fb_bits, feedback);
  le_plog_push_ctrl(engine,
                    (le_command){.code = LE_PLOG_SET_TRACK_OVERDUB_FEEDBACK,
                                 .arg_i = channel,
                                 .arg_f = feedback});
  return LE_OK;
}

/* Writes [type]'s defaults into slot [index]'s published row (control
 * thread, before its type command). The app changes types through recipes,
 * which land type and row together in the callback; this granular path is
 * for the engine's own tests and tools, where the old kernel may run on the
 * new defaults for the buffer before the command lands. */
static void le_fx_seed_params(_Atomic uint32_t a_param[][LE_FX_PARAMS],
                              int32_t index, int32_t type) {
  float defaults[LE_FX_PARAMS];
  le_fx_defaults(type, defaults);
  for (int p = 0; p < LE_FX_PARAMS; ++p) {
    store_f32(&a_param[index][p], defaults[p]);
  }
}

/* Prepares a chain entry for [type]: lazily allocates its heap buffers and,
 * only when the type ACTUALLY changes (so a reorder does not wipe the user's
 * tweaks), seeds the type's default params. "Actually changes" is judged
 * against [type_pushed] — the control thread's shadow of the last
 * successfully pushed type — NOT the audio-published a_fx_type, which is
 * stale whenever the ring has not drained (device stopped, or two pushes in
 * one buffer) and would make a same-type re-push read as a change. The
 * change verdict is returned via [out_changed] so the caller can apply the
 * D-ENSEED enabled re-seed AFTER its ring push succeeds (a freshly placed
 * effect starts enabled — a stale disabled flag must never silently mute a
 * recycled slot; the same-type remove-then-re-add path is covered by
 * le_fx_seed_entering_slots in the count setters below). The per-type
 * allocation and defaults live behind the effect vtable (engine_fx.c:
 * le_fx_prepare / le_fx_defaults), so this stays generic — adding an effect
 * needs no edit here. Returns LE_OK, or LE_ERR_INVALID on allocation failure
 * (buffers left as they were). */
static int32_t le_fx_prepare_entry(le_fx_state* fx, const int32_t* type_pushed,
                                   _Atomic uint32_t a_param[][LE_FX_PARAMS],
                                   int32_t index, int32_t type,
                                   int32_t delay_cap, int32_t* out_changed) {
  const int32_t cap = delay_cap > 0 ? delay_cap : 48000;
  if (le_fx_prepare(fx, index, type, cap) != LE_OK) return LE_ERR_INVALID;
  *out_changed = type_pushed[index] != type;
  if (*out_changed) le_fx_seed_params(a_param, index, type);
  return LE_OK;
}

int32_t le_engine_set_lane_fx(le_engine* engine, int32_t channel, int32_t lane,
                              int32_t index, int32_t type) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (!le_fx_settable_type(type)) return LE_ERR_INVALID;
  le_lane* ln = &engine->tracks[channel].lanes[lane];
  int32_t changed = 0;
  if (le_fx_prepare_entry(&ln->fx, ln->fx_type_pushed, ln->a_fx_param, index,
                          type, engine->fx_delay_frames, &changed) != LE_OK) {
    return LE_ERR_INVALID;
  }
  /* Publish the type via the ring so the audio thread resets the entry's DSP
   * state in lockstep. The delay pointer written above is made visible to the
   * audio thread by the ring's release/acquire pairing. The pushed-type
   * shadow and the D-ENSEED enabled re-seed apply only on a SUCCESSFUL push
   * — a rejected command must not leave a durable flag mutation behind. */
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_FX,
                                       .fx = {channel, lane, index, type}});
  if (rc == LE_OK) {
    ln->fx_type_pushed[index] = type;
    if (changed) store_i32(&ln->a_fx_enabled[index], 1);
    le_lane_fx_gen_bump(ln); /* chain identity moved (wet-cache fast path) */
  }
  return rc;
}

/* D-ENSEED's second half: a slot ENTERING the active window starts enabled.
 * The type-change re-seed (le_fx_prepare_entry) alone would leave a trap: a
 * remove-then-re-add of the SAME type only shrinks and regrows the count, so
 * a disabled flag left on the recycled slot would silently mute it. The
 * entering range comes from [count_pushed] — the control thread's shadow of
 * the last successfully pushed count — NOT the audio-published a_fx_count,
 * which is stale on an undrained ring and would make the seed clobber user
 * disables or miss recycled slots. Called only AFTER the count command was
 * accepted by the ring, so a rejected push mutates nothing; the offline
 * replay mirrors this on its strictly ordered replayed count
 * (perf_render.c). */
static void le_fx_seed_entering_slots(int32_t* count_pushed,
                                      _Atomic int32_t* a_enabled,
                                      int32_t new_count) {
  int32_t cur = *count_pushed;
  if (cur < 0) cur = 0;
  if (cur > LE_FX_MAX) cur = LE_FX_MAX;
  for (int32_t s = cur; s < new_count; ++s) store_i32(a_enabled + s, 1);
  *count_pushed = new_count;
}

int32_t le_engine_set_lane_fx_count(le_engine* engine, int32_t channel,
                                    int32_t lane, int32_t count,
                                    int32_t pre_count) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (count < 0) count = 0;
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  /* Clamped against the count it travels with, never against the published
   * one: a Pre run longer than its chain would have the audio thread render
   * entries that are not there and the wet cache key a prefix that cannot be
   * rebuilt. */
  if (pre_count < 0) pre_count = 0;
  if (pre_count > count) pre_count = count;
  le_lane* ln = &engine->tracks[channel].lanes[lane];
  const int32_t rc = le_push_cmd(
      engine, (le_command){.code = LE_CMD_SET_LANE_FX_COUNT,
                           .fxcount = {channel, lane, count, pre_count}});
  if (rc == LE_OK) {
    le_fx_seed_entering_slots(&ln->fx_count_pushed, ln->a_fx_enabled, count);
    le_lane_fx_gen_bump(ln); /* chain identity moved (wet-cache fast path) */
  }
  return rc;
}

int32_t le_engine_set_lane_fx_param(le_engine* engine, int32_t channel,
                                    int32_t lane, int32_t index, int32_t param,
                                    float value) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  /* Only a cell the entry's type reads (le_fx_param_width): any other
   * write would never be heard. */
  if (param < 0 ||
      param >= le_fx_param_width(engine->tracks[channel].lanes[lane].fx_type_pushed[index])) {
    return LE_ERR_INVALID;
  }
  if (isnan(value)) return LE_ERR_INVALID; /* never published, never logged */
  if (value < 0.0f) value = 0.0f;
  if (value > 1.0f) value = 1.0f;
  /* Params are plain published atomics read once per buffer; a direct store is
   * race-free and needs no ring command (unlike the type, which also resets
   * audio-thread DSP state). Works whether or not the device is running. */
  store_f32(&engine->tracks[channel].lanes[lane].a_fx_param[index][param],
            value);
  le_lane_fx_gen_bump(&engine->tracks[channel].lanes[lane]);
  /* Logged by the callback at the frame it applies it (snapshot_lane_fx),
   * not here: this store lands in whichever block happens to read it. */
  return LE_OK;
}

/* The enabled flips follow the params pattern exactly: plain published atomics
 * read once per buffer, so a direct store is race-free and needs no ring
 * command — they work whether or not the device is running. The click-free
 * crossfade happens on the audio thread when the per-buffer snapshot observes
 * the new effective bit (fx_apply_chain). */
int32_t le_engine_set_lane_fx_enabled(le_engine* engine, int32_t channel,
                                      int32_t lane, int32_t index,
                                      int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  const int32_t on = enabled ? 1 : 0;
  store_i32(&engine->tracks[channel].lanes[lane].a_fx_enabled[index], on);
  le_lane_fx_gen_bump(&engine->tracks[channel].lanes[lane]);
  le_plog_push_ctrl(engine, (le_command){.code = LE_PLOG_SET_LANE_FX_ENABLED,
                                        .fx = {channel, lane, index, on}});
  return LE_OK;
}

int32_t le_engine_set_lane_fx_chain_enabled(le_engine* engine, int32_t channel,
                                            int32_t lane, int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  const int32_t on = enabled ? 1 : 0;
  store_i32(&engine->tracks[channel].lanes[lane].a_fx_chain_enabled, on);
  le_lane_fx_gen_bump(&engine->tracks[channel].lanes[lane]);
  le_plog_push_ctrl(
      engine, (le_command){.code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED,
                           .lanef = {channel, lane, on ? 1.0f : 0.0f}});
  return LE_OK;
}

int32_t le_engine_set_monitor_input(le_engine* engine, int32_t input,
                                    int32_t enabled) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_MONITOR_INPUT, input,
                 enabled ? 1.0f : 0.0f);
}

/* The single-chain monitor setters address the input only. Output rides the
 * typed `trackmask` arm (channel = input); volume/mute the generic
 * { arg_i = input, arg_f = value } arm; FX type/count the `fx` / `fxcount` arms
 * (channel = input, lane field unused). */
int32_t le_engine_set_monitor_input_output(le_engine* engine, int32_t input,
                                           int32_t mask) {
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  return le_push_cmd(engine,
                     (le_command){.code = LE_CMD_SET_MONITOR_INPUT_OUTPUT,
                                  .trackmask = {input, (uint32_t)mask}});
}

int32_t le_engine_set_monitor_input_volume(le_engine* engine, int32_t input,
                                           float volume) {
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_MONITOR_INPUT_VOLUME, input, volume);
}

int32_t le_engine_set_monitor_input_pan(le_engine* engine, int32_t input,
                                        float pan) {
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_MONITOR_INPUT_PAN,
                                          .lanef = {input, 0, pan}});
}

int32_t le_engine_set_monitor_input_mute(le_engine* engine, int32_t input,
                                         int32_t muted) {
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_MONITOR_INPUT_MUTE, input,
                 muted ? 1.0f : 0.0f);
}

int32_t le_engine_set_monitor_input_fx(le_engine* engine, int32_t input,
                                       int32_t index, int32_t type) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_MONITOR, input, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (!le_fx_settable_type(type)) return LE_ERR_INVALID;
  le_monitor_input* m = &engine->monitors[input];
  int32_t changed = 0;
  if (le_fx_prepare_entry(&m->fx, m->fx_type_pushed, m->a_fx_param, index,
                          type, engine->fx_delay_frames, &changed) != LE_OK) {
    return LE_ERR_INVALID;
  }
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_MONITOR_INPUT_FX,
                                       .fx = {input, 0, index, type}});
  if (rc == LE_OK) {
    m->fx_type_pushed[index] = type;
    if (changed) store_i32(&m->a_fx_enabled[index], 1);
  }
  return rc;
}

int32_t le_engine_set_monitor_input_fx_count(le_engine* engine, int32_t input,
                                             int32_t count) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_MONITOR, input, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  if (count < 0) count = 0;
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  le_monitor_input* m = &engine->monitors[input];
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_MONITOR_INPUT_FX_COUNT,
                                       .fxcount = {input, 0, count, 0}});
  if (rc == LE_OK) {
    le_fx_seed_entering_slots(&m->fx_count_pushed, m->a_fx_enabled, count);
  }
  return rc;
}

int32_t le_engine_set_monitor_input_fx_param(le_engine* engine, int32_t input,
                                             int32_t index, int32_t param,
                                             float value) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_MONITOR, input, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  /* A cell the entry's type reads (see the lane setter). */
  if (param < 0 ||
      param >= le_fx_param_width(engine->monitors[input].fx_type_pushed[index])) {
    return LE_ERR_INVALID;
  }
  if (isnan(value)) return LE_ERR_INVALID; /* never published, never logged */
  if (value < 0.0f) value = 0.0f;
  if (value > 1.0f) value = 1.0f;
  /* A take logs it where the callback first applies it
   * (snapshot_monitor_fx). */
  store_f32(&engine->monitors[input].a_fx_param[index][param], value);
  return LE_OK;
}

/* Monitor twins of the lane enabled setters (same direct-atomic pattern, and
 * the same events with the input's lane, LE_PLOG_LANE_INPUT). */
int32_t le_engine_set_monitor_input_fx_enabled(le_engine* engine, int32_t input,
                                               int32_t index, int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_MONITOR, input, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  const int32_t on = enabled ? 1 : 0;
  store_i32(&engine->monitors[input].a_fx_enabled[index], on);
  le_plog_push_ctrl(engine, (le_command){.code = LE_PLOG_SET_LANE_FX_ENABLED,
      .fx = {input, LE_PLOG_LANE_INPUT, index, on}});
  return LE_OK;
}

int32_t le_engine_set_monitor_input_fx_chain_enabled(le_engine* engine,
                                                     int32_t input,
                                                     int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_MONITOR, input, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  const int32_t on = enabled ? 1 : 0;
  store_i32(&engine->monitors[input].a_fx_chain_enabled, on);
  le_plog_push_ctrl(
      engine, (le_command){.code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED,
                           .lanef = {input, LE_PLOG_LANE_INPUT,
                                     on ? 1.0f : 0.0f}});
  return LE_OK;
}

/* ---- Track-stage + output bus chains ----
 * The bus twins of the lane/monitor setter families above, on the two
 * le_fx_bus owners (le_track.bus / le_engine.outputs[k].fx, the Master
 * insert being bus 0's chain since slice 3b): type/count via the
 * ring (lockstep DSP reset on the audio thread), params + enable flags as
 * direct atomic stores (work while stopped), le_fx_prepare_entry's
 * control-thread allocation contract, and the same D-ENSEED pushed-shadow
 * discipline. A capture logs a track's chain as its lane LE_PLOG_LANE_TRACK
 * (SEG-362), so that its heard stem follows what was pressed. */

int32_t le_engine_set_track_fx(le_engine* engine, int32_t channel,
                               int32_t index, int32_t type) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_TRACK, channel, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (!le_fx_settable_type(type)) return LE_ERR_INVALID;
  le_fx_bus* b = &engine->tracks[channel].bus;
  int32_t changed = 0;
  if (le_fx_prepare_entry(&b->fx, b->fx_type_pushed, b->a_fx_param, index,
                          type, engine->fx_delay_frames, &changed) != LE_OK) {
    return LE_ERR_INVALID;
  }
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_TRACK_FX,
                                       .fx = {channel, 0, index, type}});
  if (rc == LE_OK) {
    b->fx_type_pushed[index] = type;
    if (changed) store_i32(&b->a_fx_enabled[index], 1);
  }
  return rc;
}

int32_t le_engine_set_track_fx_count(le_engine* engine, int32_t channel,
                                     int32_t count, int32_t pre_count) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_TRACK, channel, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (count < 0) count = 0;
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  /* Clamped against the count it travels with, for the reason the lane's is:
   * a Pre run longer than its chain would have the render cover entries that
   * are not there. */
  if (pre_count < 0) pre_count = 0;
  if (pre_count > count) pre_count = count;
  le_fx_bus* b = &engine->tracks[channel].bus;
  const int32_t rc = le_push_cmd(
      engine, (le_command){.code = LE_CMD_SET_TRACK_FX_COUNT,
                           .fxcount = {channel, 0, count, pre_count}});
  if (rc == LE_OK) {
    le_fx_seed_entering_slots(&b->fx_count_pushed, b->a_fx_enabled, count);
  }
  return rc;
}

int32_t le_engine_set_track_fx_param(le_engine* engine, int32_t channel,
                                     int32_t index, int32_t param,
                                     float value) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_TRACK, channel, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  /* A cell the entry's type reads (see the lane setter). */
  if (param < 0 ||
      param >= le_fx_param_width(engine->tracks[channel].bus.fx_type_pushed[index])) {
    return LE_ERR_INVALID;
  }
  if (isnan(value)) return LE_ERR_INVALID; /* never published, never logged */
  if (value < 0.0f) value = 0.0f;
  if (value > 1.0f) value = 1.0f;
  store_f32(&engine->tracks[channel].bus.a_fx_param[index][param], value);
  /* Logged by the callback when it applies it (snapshot_bus_fx). */
  return LE_OK;
}

int32_t le_engine_set_track_fx_enabled(le_engine* engine, int32_t channel,
                                       int32_t index, int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_TRACK, channel, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  const int32_t on = enabled ? 1 : 0;
  store_i32(&engine->tracks[channel].bus.a_fx_enabled[index], on);
  le_plog_push_ctrl(engine,
                    (le_command){.code = LE_PLOG_SET_LANE_FX_ENABLED,
                                 .fx = {channel, LE_PLOG_LANE_TRACK, index, on}});
  return LE_OK;
}

int32_t le_engine_set_track_fx_chain_enabled(le_engine* engine,
                                             int32_t channel,
                                             int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_TRACK, channel, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  store_i32(&engine->tracks[channel].bus.a_fx_chain_enabled, enabled ? 1 : 0);
  le_plog_push_ctrl(engine,
                    (le_command){.code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED,
                                 .lanef = {channel, LE_PLOG_LANE_TRACK,
                                           enabled ? 1.0f : 0.0f}});
  return LE_OK;
}

static int32_t le_output_bus_valid(int32_t bus) {
  return bus >= 0 && bus < LE_MAX_OUTPUT_BUSES;
}

int32_t le_engine_get_output_fx_snapshot(le_engine* engine, int32_t bus,
                                           le_output_fx_snapshot* out) {
  if (!engine || !out || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  if (atomic_load_explicit(&engine->a_perf_armed, memory_order_acquire) &&
      engine->perf.master_out_ch[0] / 2 == bus) {
    *out = engine->perf.output_fx;
    return LE_OK;
  }
  le_fx_bus* b = &engine->outputs[bus].fx;
  out->count = load_i32(&b->a_fx_count);
  out->chain_enabled = load_i32(&b->a_fx_chain_enabled);
  for (int i = 0; i < LE_FX_MAX; ++i) {
    out->type[i] = load_i32(&b->a_fx_type[i]);
    out->enabled[i] = load_i32(&b->a_fx_enabled[i]);
    /* What the type reads, and 0 past it: LE_CMD_PERF_ARM calls this in
     * the callback, and a published row past the width may still hold an
     * earlier type's cells. */
    const int32_t width = le_fx_param_width(out->type[i]);
    for (int p = 0; p < width; ++p)
      out->params[i][p] = load_f32(&b->a_fx_param[i][p]);
    memset(&out->params[i][width], 0,
           (size_t)(LE_FX_PARAMS - width) * sizeof(float));
  }
  return LE_OK;
}

int32_t le_engine_set_output_fx(le_engine* engine, int32_t bus, int32_t index,
                                int32_t type) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_OUTPUT, bus, 0)) return LE_ERR_INVALID;
  if (engine == NULL || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (!le_fx_settable_type(type)) return LE_ERR_INVALID;
  le_fx_bus* b = &engine->outputs[bus].fx;
  int32_t changed = 0;
  if (le_fx_prepare_entry(&b->fx, b->fx_type_pushed, b->a_fx_param, index,
                          type, engine->fx_delay_frames, &changed) != LE_OK) {
    return LE_ERR_INVALID;
  }
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_FX,
                                       .fx = {bus, 0, index, type}});
  if (rc == LE_OK) {
    b->fx_type_pushed[index] = type;
    if (changed) store_i32(&b->a_fx_enabled[index], 1);
  }
  return rc;
}

int32_t le_engine_set_output_fx_count(le_engine* engine, int32_t bus,
                                      int32_t count) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_OUTPUT, bus, 0)) return LE_ERR_INVALID;
  if (engine == NULL || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  if (count < 0) count = 0;
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  le_fx_bus* b = &engine->outputs[bus].fx;
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_FX_COUNT,
                                       .fxcount = {bus, 0, count, 0}});
  if (rc == LE_OK) {
    le_fx_seed_entering_slots(&b->fx_count_pushed, b->a_fx_enabled, count);
  }
  return rc;
}

int32_t le_engine_set_output_fx_param(le_engine* engine, int32_t bus,
                                      int32_t index, int32_t param,
                                      float value) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_OUTPUT, bus, 0)) return LE_ERR_INVALID;
  if (engine == NULL || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  /* A cell the entry's type reads (see the lane setter). */
  if (param < 0 ||
      param >= le_fx_param_width(engine->outputs[bus].fx.fx_type_pushed[index])) {
    return LE_ERR_INVALID;
  }
  if (isnan(value)) return LE_ERR_INVALID; /* never published, never logged */
  if (value < 0.0f) value = 0.0f;
  if (value > 1.0f) value = 1.0f;
  store_f32(&engine->outputs[bus].fx.a_fx_param[index][param], value);
  /* Logged by the callback when it applies it (snapshot_bus_fx). */
  return LE_OK;
}

int32_t le_engine_set_output_fx_enabled(le_engine* engine, int32_t bus,
                                        int32_t index, int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_OUTPUT, bus, 0)) return LE_ERR_INVALID;
  if (engine == NULL || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  store_i32(&engine->outputs[bus].fx.a_fx_enabled[index], enabled ? 1 : 0);
  le_plog_push_ctrl(engine, (le_command){.code = LE_PLOG_SET_OUTPUT_FX_ENABLED,
    .fx = {bus, 0, index, enabled != 0}});
  return LE_OK;
}

int32_t le_engine_set_output_fx_chain_enabled(le_engine* engine, int32_t bus,
                                              int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_OUTPUT, bus, 0)) return LE_ERR_INVALID;
  if (engine == NULL || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  store_i32(&engine->outputs[bus].fx.a_fx_chain_enabled, enabled ? 1 : 0);
  le_plog_push_ctrl(engine, (le_command){.code = LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED,
    .arg_i = bus, .arg_f = enabled != 0});
  return LE_OK;
}

/* ---- the All tracks recorded-mix chain (slice 3e) ----
 *
 * The output-bus setters' twin with one config and no bus argument. The only
 * real difference is the prepare: one shared chain drives one DSP instance
 * per output bus, so a type set has to allocate for every bus the configured
 * device has, and a failure on any of them leaves the type unpushed. */

/* Buses the configured device actually has. A type set prepares exactly
 * these, so a stereo interface allocates one instance's rings rather than
 * sixteen. A configure resets the chain (le_fx_bus_reset), and the repository
 * re-pushes it on the next start, so the instances are always prepared
 * against the device that is actually open. */
static int32_t le_all_tracks_bus_count(le_engine* engine) {
  int32_t n = (engine->out_channels + 1) / 2;
  if (n < 1) n = 1; /* an unconfigured engine still owns bus 0's instance */
  if (n > LE_MAX_OUTPUT_BUSES) n = LE_MAX_OUTPUT_BUSES;
  return n;
}

int32_t le_engine_set_all_tracks_fx(le_engine* engine, int32_t index,
                                    int32_t type) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_ALL_TRACKS, 0, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (!le_fx_settable_type(type)) return LE_ERR_INVALID;
  if (!le_record_capacity(engine, 1)) return LE_ERR_INVALID;
  le_fx_bus* b = &engine->all_tracks;
  const int32_t cap =
      engine->fx_delay_frames > 0 ? engine->fx_delay_frames : 48000;
  const int32_t buses = le_all_tracks_bus_count(engine);
  /* Every instance first: a half-prepared type would have one destination
   * play the effect and another play dry. */
  for (int32_t k = 0; k < buses; ++k) {
    if (le_fx_prepare(&engine->all_tracks_fx[k], index, type, cap) != LE_OK) {
      return LE_ERR_INVALID;
    }
  }
  const int32_t changed = b->fx_type_pushed[index] != type;
  if (changed) le_fx_seed_params(b->a_fx_param, index, type);
  const int32_t rc =
      le_push_cmd(engine, (le_command){.code = LE_CMD_SET_ALL_TRACKS_FX,
                                       .fx = {0, 0, index, type}});
  if (rc == LE_OK) {
    b->fx_type_pushed[index] = type;
    if (changed) store_i32(&b->a_fx_enabled[index], 1);
  }
  return rc;
}

int32_t le_engine_set_all_tracks_fx_count(le_engine* engine, int32_t count) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_ALL_TRACKS, 0, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (count < 0) count = 0;
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  const int32_t rc = le_push_cmd(
      engine, (le_command){.code = LE_CMD_SET_ALL_TRACKS_FX_COUNT,
                           .fxcount = {0, 0, count, 0}});
  if (rc == LE_OK) {
    le_fx_seed_entering_slots(&engine->all_tracks.fx_count_pushed,
                              engine->all_tracks.a_fx_enabled, count);
  }
  return rc;
}

int32_t le_engine_set_all_tracks_fx_param(le_engine* engine, int32_t index,
                                          int32_t param, float value) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_ALL_TRACKS, 0, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  /* A cell the entry's type reads (see the lane setter). */
  if (param < 0 ||
      param >= le_fx_param_width(engine->all_tracks.fx_type_pushed[index])) {
    return LE_ERR_INVALID;
  }
  if (isnan(value)) return LE_ERR_INVALID; /* never published, never logged */
  if (value < 0.0f) value = 0.0f;
  if (value > 1.0f) value = 1.0f;
  store_f32(&engine->all_tracks.a_fx_param[index][param], value);
  return LE_OK;
}

int32_t le_engine_set_all_tracks_fx_enabled(le_engine* engine, int32_t index,
                                            int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_ALL_TRACKS, 0, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  store_i32(&engine->all_tracks.a_fx_enabled[index], enabled ? 1 : 0);
  return LE_OK;
}

int32_t le_engine_set_all_tracks_fx_chain_enabled(le_engine* engine,
                                                  int32_t enabled) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_ALL_TRACKS, 0, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  store_i32(&engine->all_tracks.a_fx_chain_enabled, enabled ? 1 : 0);
  return LE_OK;
}

/* ---- per-entry channel handling and level (slice 3e) ----
 *
 * The accepted design's rack input/output choices and rack level, on every
 * chain owner. Direct atomic publishes like the params: they change gain and
 * routing WITHIN an entry, never its DSP state, so there is nothing for the
 * audio thread to reset and no ring command to order against.
 *
 * The pan gains are precomputed here, exactly as a lane's are, so the
 * per-sample path is two multiplies. Centre is exact unity, so an entry left
 * alone is bit-identical to one with no channel handling at all.
 *
 * The five owners share one implementation, addressed by the published block;
 * the public wrappers below only resolve which block. */

/* Validate the complete tuple before any field is published. In particular,
 * a valid input choice cannot leak through a refused output choice. */
static int le_fx_channels_valid(int32_t index, int32_t in_mode, int32_t out_mode) {
  return index >= 0 && index < LE_FX_MAX &&
      in_mode >= LE_FX_CHAN_IN_STEREO && in_mode <= LE_FX_CHAN_IN_MONO &&
      out_mode >= LE_FX_CHAN_OUT_STEREO && out_mode <= LE_FX_CHAN_OUT_MONO;
}

static int32_t le_fx_chan_set_in(_Atomic int32_t* a_in, int32_t index,
                                 int32_t mode) {
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (mode < LE_FX_CHAN_IN_STEREO || mode > LE_FX_CHAN_IN_MONO) {
    return LE_ERR_INVALID;
  }
  store_i32(&a_in[index], mode);
  return LE_OK;
}

static int32_t le_fx_chan_set_out(_Atomic int32_t* a_out,
                                  _Atomic uint32_t* a_pan,
                                  _Atomic uint32_t* a_gl,
                                  _Atomic uint32_t* a_gr, int32_t index,
                                  int32_t mode, float placement) {
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (mode < LE_FX_CHAN_OUT_STEREO || mode > LE_FX_CHAN_OUT_MONO) {
    return LE_ERR_INVALID;
  }
  /* NaN reads as centre, the le_store_pan rule. */
  if (!(placement >= -1.0f)) placement = placement < -1.0f ? -1.0f : 0.0f;
  if (placement > 1.0f) placement = 1.0f;
  float gl;
  float gr;
  le_pan_gains(placement, &gl, &gr);
  store_f32(&a_gl[index], gl);
  store_f32(&a_gr[index], gr);
  store_f32(&a_pan[index], placement);
  store_i32(&a_out[index], mode);
  return LE_OK;
}

static int32_t le_fx_chan_set_level(_Atomic uint32_t* a_level, int32_t index,
                                    float level) {
  if (index < 0 || index >= LE_FX_MAX) return LE_ERR_INVALID;
  if (!(level >= 0.0f)) level = 0.0f; /* NaN reads as silence */
  if (level > LE_FX_LEVEL_MAX) level = LE_FX_LEVEL_MAX;
  store_f32(&a_level[index], level);
  return LE_OK;
}

int32_t le_engine_set_lane_fx_channels(le_engine* engine, int32_t channel,
                                       int32_t lane, int32_t index,
                                       int32_t in_mode, int32_t out_mode,
                                       float placement, float level) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_LANE, channel, lane)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  if (!le_fx_channels_valid(index, in_mode, out_mode)) return LE_ERR_INVALID;
  le_lane* ln = &engine->tracks[channel].lanes[lane];
  const int32_t rc = le_fx_chan_set_in(ln->a_fx_chan_in, index, in_mode);
  if (rc != LE_OK) return rc;
  const int32_t rc2 =
      le_fx_chan_set_out(ln->a_fx_chan_out, ln->a_fx_chan_pan_bits,
                         ln->a_fx_chan_gl_bits, ln->a_fx_chan_gr_bits, index,
                         out_mode, placement);
  if (rc2 != LE_OK) return rc2;
  const int32_t rc3 =
      le_fx_chan_set_level(ln->a_fx_chan_level_bits, index, level);
  /* The channel handling is part of what the wet cache renders, so a change
   * moves the lane's chain identity like a param does. */
  if (rc3 == LE_OK) le_lane_fx_gen_bump(ln);
  return rc3;
}

int32_t le_engine_set_monitor_input_fx_channels(le_engine* engine,
                                                int32_t input, int32_t index,
                                                int32_t in_mode,
                                                int32_t out_mode,
                                                float placement, float level) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_MONITOR, input, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return LE_ERR_INVALID;
  if (!le_fx_channels_valid(index, in_mode, out_mode)) return LE_ERR_INVALID;
  le_monitor_input* m = &engine->monitors[input];
  const int32_t rc = le_fx_chan_set_in(m->a_fx_chan_in, index, in_mode);
  if (rc != LE_OK) return rc;
  const int32_t rc2 = le_fx_chan_set_out(
      m->a_fx_chan_out, m->a_fx_chan_pan_bits, m->a_fx_chan_gl_bits,
      m->a_fx_chan_gr_bits, index, out_mode, placement);
  if (rc2 != LE_OK) return rc2;
  return le_fx_chan_set_level(m->a_fx_chan_level_bits, index, level);
}

/* The three bus owners share one body; only the block differs. */
static int32_t le_fx_bus_set_channels(le_fx_bus* b, int32_t index,
                                      int32_t in_mode, int32_t out_mode,
                                      float placement, float level) {
  if (!le_fx_channels_valid(index, in_mode, out_mode)) return LE_ERR_INVALID;
  const int32_t rc = le_fx_chan_set_in(b->a_fx_chan_in, index, in_mode);
  if (rc != LE_OK) return rc;
  const int32_t rc2 = le_fx_chan_set_out(
      b->a_fx_chan_out, b->a_fx_chan_pan_bits, b->a_fx_chan_gl_bits,
      b->a_fx_chan_gr_bits, index, out_mode, placement);
  if (rc2 != LE_OK) return rc2;
  return le_fx_chan_set_level(b->a_fx_chan_level_bits, index, level);
}

int32_t le_engine_set_track_fx_channels(le_engine* engine, int32_t channel,
                                        int32_t index, int32_t in_mode,
                                        int32_t out_mode, float placement,
                                        float level) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_TRACK, channel, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  return le_fx_bus_set_channels(&engine->tracks[channel].bus, index, in_mode,
                                out_mode, placement, level);
}

int32_t le_engine_set_output_fx_channels(le_engine* engine, int32_t bus,
                                         int32_t index, int32_t in_mode,
                                         int32_t out_mode, float placement,
                                         float level) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_OUTPUT, bus, 0)) return LE_ERR_INVALID;
  if (engine == NULL || !le_output_bus_valid(bus)) return LE_ERR_INVALID;
  return le_fx_bus_set_channels(&engine->outputs[bus].fx, index, in_mode,
                                out_mode, placement, level);
}

int32_t le_engine_set_all_tracks_fx_channels(le_engine* engine, int32_t index,
                                             int32_t in_mode, int32_t out_mode,
                                             float placement, float level) {
  if (le_fx_edit_pending(engine, LE_FX_OWNER_ALL_TRACKS, 0, 0)) return LE_ERR_INVALID;
  if (engine == NULL) return LE_ERR_INVALID;
  return le_fx_bus_set_channels(&engine->all_tracks, index, in_mode, out_mode,
                                placement, level);
}

int32_t le_engine_set_output_level(le_engine* engine, int32_t bus,
                                   float level) {
  if (!le_output_bus_valid(bus)) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_LEVEL,
                                          .lanef = {bus, 0, level}});
}

int32_t le_engine_set_output_mute(le_engine* engine, int32_t bus,
                                  int32_t muted) {
  if (!le_output_bus_valid(bus)) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_MUTE,
                                          .lanef = {bus, 0,
                                                    muted ? 1.0f : 0.0f}});
}

int32_t le_engine_set_output_mono(le_engine* engine, int32_t bus,
                                  int32_t mono) {
  if (!le_output_bus_valid(bus)) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_MONO,
                                          .lanef = {bus, 0,
                                                    mono ? 1.0f : 0.0f}});
}

int32_t le_engine_set_output_balance(le_engine* engine, int32_t bus,
                                     float balance) {
  if (!le_output_bus_valid(bus)) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_OUTPUT_BALANCE,
                                          .lanef = {bus, 0, balance}});
}

int32_t le_engine_cut_sound(le_engine* engine) {
  const int32_t rc = le_push(engine, LE_CMD_CUT_SOUND, 0, 0.0f);
  if (rc != LE_OK) return rc;
  /* Never refused. A take an Undo is still to bring back (SEG-311) misses the
   * cut, so it comes back as the cut would leave it. */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    if (le_clear_undo_held(t)) {
      t->undo_stack[t->undo_count - 1].state = LE_TRACK_STOPPED;
    }
  }
  return LE_OK;
}

int32_t le_perf_set_follow_output(le_engine* engine, int32_t follow) {
  if (engine == NULL) return LE_ERR_INVALID;
  store_i32(&engine->a_perf_follow_output, follow ? 1 : 0);
  return LE_OK;
}

/* ---- structural output gate ---- */

int32_t le_engine_set_output_enabled(le_engine* engine, int32_t output,
                                     int32_t enabled) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (output < 0 || output >= LE_MAX_CHANNELS) return LE_ERR_INVALID;
  /* Posted through the ring so the gate edit orders with the rest of the command
   * stream and applies between buffers (RT-safe, no mid-buffer artifact). A gate
   * for an output beyond the device channel count is stored but never sounded. */
  return le_push(engine, LE_CMD_SET_OUTPUT_ENABLED, output,
                 enabled ? 1.0f : 0.0f);
}

/* Session persistence (le_engine_export_track / import_track / commit_session)
 * moved to engine_session.c (S1). */

/* ---- multi-lane control ---- */

int32_t le_engine_set_lane_count(le_engine* engine, int32_t channel,
                                 int32_t count) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire))
    return LE_ERR_NOT_RUNNING;
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  if (count < 1) count = 1;
  if (count > LE_MAX_LANES) count = LE_MAX_LANES;
  le_mix_settings mix = {.revision = 1, .lane_count_mask = 1u << channel};
  mix.lane_count[channel] = count;
  if (!le_mix_valid(engine, &mix)) return LE_ERR_INVALID;
  const int prepared = le_prepare_routing(engine, &mix);
  if (prepared != LE_OK) return prepared;
  /* Internal reclaim/import callers get queue acceptance, not publication.
   * The callback shares the same admission and activation path as SET_MIX;
   * its final block acknowledgement fences the next allocation. */
  const int rc = le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_COUNT,
    .lanei = {channel, 0, count}});
  if (rc == LE_OK) engine->lane_growth_command = engine->commands_posted;
  return rc;
}

/* #595: automatic trailing-lane reclaim, run when an un-route lands. Shrinks
 * the lane count past the longest TRAILING run of lanes that are both
 * un-routed and non-recoverable — holes in the middle stay exactly where they
 * are (compacting would move a recorded take onto another source, the rule
 * #594 exists to protect), and a lane whose audio is still live or restorable
 * (undo shadow / redo — the engine-owned a_recoverable, NOT the track-shared
 * length) is never dropped, so the shrink-then-regrow reset in
 * le_engine_set_lane_count can no longer eat a take undo could have brought
 * back. Called two ways: from the un-route itself with unrouted_lane set to
 * the just-freed index — whose command may still be in the ring, so it is
 * forced to -1 here while sibling lanes are judged by their published routing;
 * and from the event drain with unrouted_lane == -1, once every queued command
 * has applied and all routing is published, so a whole trailing run of a burst
 * of un-routes reclaims together (no index reads -1 spuriously, since valid
 * lane indices are >= 0). Declines silently while the track captures or a layer
 * is in flight (the same guard le_engine_set_lane_count enforces) — the next
 * un-route simply retries. */
static int le_trim_trailing_lanes(le_engine* engine, int32_t channel,
                                   int32_t unrouted_lane) {
  le_track* t = &engine->tracks[channel];
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
      atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire)) {
    return 0;
  }
  const int32_t old = le_lanes_active(t);
  int32_t keep = old;
  while (keep > 1) {
    le_lane* ln = &t->lanes[keep - 1];
    /* An out-of-range default (le_lane_reset routes lane l to hardware input
     * l, which a smaller device does not have) reads >= 0 and counts as
     * routed — a declined trim, the safe direction. */
    const int32_t in = keep - 1 == unrouted_lane
                           ? -1
                           : load_i32(&ln->a_input_channel);
    if (in >= 0 || load_i32(&ln->a_recoverable)) break;
    keep--;
  }
  if (keep < old) return le_engine_set_lane_count(engine, channel, keep) == LE_OK;
  return 1;
}

/* The four lane setters address the lane by (channel, lane), carried as named
 * fields in the typed union. The handlers validate channel/lane, so the setters
 * only range-check lane here. */
int32_t le_engine_set_lane_input(le_engine* engine, int32_t channel,
                                 int32_t lane, int32_t input_channel) {
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  const int32_t rc = le_push_cmd(engine, (le_command){.code =
                                                          LE_CMD_SET_LANE_INPUT,
                                                      .lanei = {channel, lane,
                                                                input_channel}});
  /* #595: an accepted un-route may free trailing lane slots — reclaim them so
   * a track routed and un-routed repeatedly never strands at LE_MAX_LANES.
   * Only an explicit -1 triggers (a rejected/excluded channel the handler
   * maps to -1 is not the user freeing the lane).
   *
   * Two trim moments, one predicate. This immediate pass reclaims the
   * just-un-routed slot right away (its command may still be in the ring, so
   * it is treated as -1 by index). But sibling un-routes pushed earlier in the
   * SAME audio block are also still in the ring and read as routed, so a burst
   * would strand every trailing slot but the last. The pending flag re-runs
   * the trim from the event drain (le_engine_drain_events), after the block's
   * commands apply and routing publishes, so the whole trailing run frees once
   * the drain settles. Setting it is gated on the same explicit-un-route
   * predicate, so an out-of-range / excluded route that the handler maps to -1
   * is never swept by the drain pass either. */
  if (rc == LE_OK && input_channel < 0 &&
      atomic_load_explicit(&engine->a_configured, memory_order_acquire) &&
      channel >= 0 && channel < engine->track_count) {
    le_trim_trailing_lanes(engine, channel, lane);
    engine->tracks[channel].pending_lane_trim = 1;
  }
  return rc;
}

int32_t le_engine_set_lane_output(le_engine* engine, int32_t channel,
                                  int32_t lane, int32_t mask) {
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_OUTPUT,
                                          .lanei = {channel, lane, mask}});
}

int32_t le_engine_set_lane_volume(le_engine* engine, int32_t channel,
                                  int32_t lane, float volume) {
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_VOLUME,
                                          .lanef = {channel, lane, volume}});
}

int32_t le_engine_set_lane_pan(le_engine* engine, int32_t channel,
                               int32_t lane, float pan) {
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  return le_push_cmd(engine, (le_command){.code = LE_CMD_SET_LANE_PAN,
                                          .lanef = {channel, lane, pan}});
}

int32_t le_engine_set_track_solo(le_engine* engine, int32_t channel,
                                 int32_t solo) {
  if (!engine || channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_TRACK_SOLO, channel, solo ? 1.0f : 0.0f);
}

int32_t le_engine_set_input_trim(le_engine* engine, int32_t input,
                                 float gain) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (input < 0 || input >= LE_MAX_CHANNELS) return LE_ERR_INVALID;
  if (!(gain >= 0.0f)) gain = 0.0f; /* NaN lands on silence, not on unity */
  if (gain > LE_MAX_INPUT_TRIM) gain = LE_MAX_INPUT_TRIM;
  /* A direct store, like the enable flags: the capture reads it once per
   * block (relaxed), and it must hold while the engine is stopped so a
   * restart's re-apply lands before the first block. */
  store_f32(&engine->a_in_trim_bits[input], gain);
  return LE_OK;
}

int32_t le_engine_set_lane_mute(le_engine* engine, int32_t channel, int32_t lane,
                                int32_t muted) {
  if (lane < 0 || lane >= LE_MAX_LANES) return LE_ERR_INVALID;
  const int32_t held = le_clear_undo_settle(engine, channel);
  if (held != LE_OK) return held;
  return le_push_cmd(engine,
                     (le_command){.code = LE_CMD_SET_LANE_MUTE,
                                  .lanef = {channel, lane,
                                            muted == LE_LANE_MUTE_STOP
                                                ? (float)LE_LANE_MUTE_STOP
                                            : muted ? 1.0f
                                                    : 0.0f}});
}

/* ---- the live input through a track's chain (SEG-125) ----
 * Direct stores, like the enable flags: the callback reads each once, at its
 * start, and they hold while the engine is stopped. */
int32_t le_engine_set_track_monitor_through(le_engine* engine, int32_t channel,
                                            int32_t mode) {
  if (engine == NULL || channel < 0 || channel >= engine->track_count ||
      mode < LE_MONITOR_THROUGH_OFF || mode > LE_MONITOR_THROUGH_RECORDING) {
    return LE_ERR_INVALID;
  }
  store_i32(&engine->live.a_mode[channel], mode);
  return LE_OK;
}

int32_t le_engine_set_armed_track(le_engine* engine, int32_t channel) {
  if (engine == NULL || channel < -1 || channel >= engine->track_count) {
    return LE_ERR_INVALID;
  }
  store_i32(&engine->live.a_armed, channel + 1);
  return LE_OK;
}

int32_t le_engine_set_monitor_while_recording(le_engine* engine, int32_t input,
                                              int32_t on) {
  if (engine == NULL || input < 0 || input >= LE_MAX_MONITORED_INPUTS) {
    return LE_ERR_INVALID;
  }
  store_i32(&engine->live.a_auto[input], on ? 1 : 0);
  return LE_OK;
}

/* ---- performance recording (arm/disarm the RT capture taps) ----
 * Control-thread lifecycle for le_perf_arm/disarm (segno_engine_api.h): ring
 * allocation/free lives here, following the control-allocates/publish pattern
 * le_post_dub_shadows and the FX delay lines use for RT-owned buffers, and
 * (for the free side) the plugin-slot quiescent-teardown handshake
 * (engine_plugin.c's clear_slot). */

#if defined(_WIN32)
#include <windows.h>
static void le_perf_sleep_ms(int ms) { Sleep((DWORD)ms); }
#else
#include <time.h>
static void le_perf_sleep_ms(int ms) {
  struct timespec t = {ms / 1000, (long)(ms % 1000) * 1000000L};
  nanosleep(&t, NULL);
}
#endif

/* The handshake budget: two processed-buffer boundaries prove the audio thread
 * has drained LE_CMD_PERF_DISARM (cleared its local `armed` flag) and made its
 * last ring push, so the frees below can never race it; the 1 ms-per-spin cap
 * bounds teardown so it can never hang on a stalled device (mirrors
 * engine_plugin.c's clear_slot). */
#define LE_PERF_QUIESCE_BOUNDARIES 2
#define LE_PERF_QUIESCE_MAX_SPINS 200

static size_t le_perf_next_pow2(size_t n) {
  size_t p = 1;
  while (p < n) p <<= 1;
  return p;
}

/* Ring capacity in SAMPLES for `channels` at `sample_rate`: at least
 * `seconds` of audio, rounded up to the power of two le_audio_ring requires. */
static size_t le_perf_ring_capacity(int32_t channels, int32_t sample_rate,
                                    int32_t seconds) {
  const size_t want = (size_t)channels * (size_t)sample_rate * (size_t)seconds;
  return le_perf_next_pow2(want < 2 ? 2 : want);
}

/* The ring seconds an arm grants (#1198): the requested seconds (at most
 * LE_PERF_RING_SECONDS_MAX, checked by the caller), lowered one at a time —
 * never below LE_PERF_RING_SECONDS_DEFAULT — until every ring of
 * the take together (the master, each monitored input's stereo ring as
 * heard and each input's mono raw ring) fits LE_PERF_RING_BYTES_MAX. A take on a removable volume
 * asks for more than the default to ride out flash stalls; with many captured
 * inputs at a high rate the cap keeps arm from allocating (and prefaulting)
 * hundreds of megabytes. */
static int32_t le_perf_ring_seconds_granted(int32_t requested,
                                            int32_t master_channels,
                                            int32_t heard_inputs,
                                            int32_t raw_inputs,
                                            int32_t sample_rate) {
  int32_t seconds = requested;
  while (seconds > LE_PERF_RING_SECONDS_DEFAULT) {
    const size_t samples =
        le_perf_ring_capacity(master_channels, sample_rate, seconds) +
        (size_t)heard_inputs * le_perf_ring_capacity(2, sample_rate, seconds) +
        (size_t)raw_inputs * le_perf_ring_capacity(1, sample_rate, seconds);
    if (samples * sizeof(float) <= (size_t)LE_PERF_RING_BYTES_MAX) break;
    seconds--;
  }
  return seconds;
}

/* The first one or two ENABLED output channels, in ascending index order — the
 * master capture pair (mono when only one is enabled). Returns the count found
 * (0, 1, or 2); out_ch[1] is left at -1 when only one is found. */
int le_perf_first_enabled_pair(le_engine* e, int32_t out_ch[2]) {
  out_ch[0] = -1;
  out_ch[1] = -1;
  const uint32_t mask =
      atomic_load_explicit(&e->a_output_enabled_mask, memory_order_relaxed);
  /* The first output BUS (slice 3b) with an enabled channel: the capture
   * is that bus's pair, so its pre-level tap has one bus to read. A single
   * enabled channel of the pair makes the capture mono. */
  /* The published mirror, not the plain configuration field: this runs from
   * le_engine_get_snapshot too, which reads every other channel count that
   * way. */
  const int32_t ch_out = load_i32(&e->a_out_channels);
  for (int32_t c = 0; c < ch_out && c < LE_MAX_CHANNELS; c += 2) {
    const int left = (mask & (1u << c)) != 0;
    const int right =
        c + 1 < ch_out && (mask & (1u << (c + 1))) != 0;
    if (!left && !right) continue;
    out_ch[0] = left ? c : c + 1;
    if (left && right) {
      out_ch[1] = c + 1;
      return 2;
    }
    return 1;
  }
  return 0;
}

/* Frees every ring allocated by an arm attempt that never reached the audio
 * thread (the command was never pushed, or push failed) — plain control-thread
 * cleanup, not a quiescent teardown, since nothing was published. */
static void le_perf_free_unpublished(le_engine* e) {
  le_audio_ring_release(&e->perf.master_ring);
  for (int32_t c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    le_audio_ring_release(&e->perf.monitor_ring[c]);
    le_audio_ring_release(&e->perf_raw_ring[c]);
  }
  e->perf.input_mask = 0;
  e->perf_raw_mask = 0;
}

/* Clamped to the DEVICE's input count, not just LE_MAX_MONITORED_INPUTS
 * (#710). le_engine_set_monitor_input validates only against the array
 * bound, so a session saved on an 8-in interface and reloaded on a 2-in one
 * leaves monitors 2..7 enabled. Capturing them would open a stem the audio
 * thread can never fill (it taps only c < ch_in), so the drain would
 * silence-fill that file for the entire take and light the capture's glitch
 * flag. An input that does not exist is not a captured input.
 *
 * A loopback channel (#1805 review) carries the device's own output, not a
 * player: it is never monitored (so as heard it was only ever silence), and
 * recording it raw would put the playback in the take as an input. A
 * monitor enabled before a reopen onto a device that marks the channel
 * loopback still reads enabled, so it is skipped here.
 *
 * Instrument sources (#1197) whose slot has a patch are filled by the audio
 * thread every block, so they are captured like inputs. */
void le_perf_capture_sets(le_engine* e, uint64_t* heard, uint64_t* raw) {
  const uint32_t excluded =
      atomic_load_explicit(&e->a_excluded_input_mask, memory_order_relaxed);
  const int32_t in_ch = load_i32(&e->a_in_channels);
  const int32_t limit =
      in_ch > 0 && in_ch < LE_MAX_CHANNELS ? in_ch : LE_MAX_CHANNELS;
  *heard = 0;
  *raw = 0;
  for (int32_t c = 0; c < LE_MAX_SOURCES; ++c) {
    if (c < LE_INSTRUMENT_SOURCE_BASE
            ? c >= limit || (excluded & (1u << c)) != 0
            : !le_instrument_requested(e, c - LE_INSTRUMENT_SOURCE_BASE)) {
      continue;
    }
    *raw |= UINT64_C(1) << c;
    if (load_i32(&e->monitors[c].a_enabled)) *heard |= UINT64_C(1) << c;
  }
}

static int32_t le_perf_mask_count(uint64_t mask) {
  int32_t n = 0;
  for (; mask != 0; mask &= mask - 1) n++;
  return n;
}

int32_t le_perf_arm(le_engine* engine, const le_perf_target* target) {
  if (engine == NULL || target == NULL || target->capture_dir == NULL ||
      target->capture_dir[0] == '\0' || target->ring_seconds < 0 ||
      target->ring_seconds > LE_PERF_RING_SECONDS_MAX ||
      target->checkpoint_ms < 0 || target->idle_stop_seconds < 0 ||
      target->max_seconds < 0) {
    return LE_ERR_INVALID;
  }
  /* A part must hold at least one stereo frame after its header, and its
   * RIFF size (file size - 8) must fit 32 bits. */
  if (target->part_bytes != 0 &&
      (target->part_bytes <
           (uint64_t)LE_PERF_PART_HEADER_BYTES + 2u * sizeof(float) ||
       target->part_bytes > 0xFFFFFFFFull + 8u)) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (atomic_load_explicit(&engine->a_perf_armed, memory_order_acquire)) {
    return LE_OK; /* already armed: idempotent */
  }
  if (engine->perf.drain != NULL) {
    /* A queued arm or incomplete disarm still owns these rings and worker.
     * Reallocating them would race that worker. Require successful disarm
     * before a new arm can take ownership; the take that is still being saved
     * ends by itself. */
    return engine->perf.saving ? LE_ERR_NOT_READY : LE_ERR_DEVICE;
  }

  int32_t out_ch[2];
  const int found = le_perf_first_enabled_pair(engine, out_ch);
  if (found == 0) return LE_ERR_INVALID; /* nothing enabled to capture */

  const int32_t sr = engine->sample_rate > 0 ? engine->sample_rate : 48000;

  /* The capture sets are frozen at arm (le_perf_capture_sets): an input
   * enabled later is logged, not tapped (umbrella scope for this part).
   * Each monitored input is recorded as heard, in a stereo ring (the
   * monitor's own chain, e.g. a reverb, may decorrelate l/r); every device
   * input and active instrument, monitored or not, is recorded raw in a
   * mono ring (#1805, engine->perf_raw_ring). */
  uint64_t heard_inputs = 0;
  uint64_t raw_inputs = 0;
  le_perf_capture_sets(engine, &heard_inputs, &raw_inputs);
  const int32_t ring_seconds = le_perf_ring_seconds_granted(
      target->ring_seconds > 0 ? target->ring_seconds
                               : LE_PERF_RING_SECONDS_DEFAULT,
      found, le_perf_mask_count(heard_inputs), le_perf_mask_count(raw_inputs),
      sr);
  atomic_store_explicit(&engine->a_perf_ring_seconds, ring_seconds,
                        memory_order_relaxed);

  const size_t master_cap = le_perf_ring_capacity(found, sr, ring_seconds);
  if (!le_audio_ring_alloc(&engine->perf.master_ring, master_cap)) {
    return LE_ERR_INVALID;
  }
  engine->perf.master_channels = found;
  engine->perf.master_out_ch[0] = out_ch[0];
  engine->perf.master_out_ch[1] = out_ch[1];
  /* The capture policy is frozen per take (accepted design): the flag as it
   * stands at arm, read by the audio thread through this plain field. */
  engine->perf.follow_output = load_i32(&engine->a_perf_follow_output);

  const size_t monitor_cap = le_perf_ring_capacity(2, sr, ring_seconds);
  const size_t raw_cap = le_perf_ring_capacity(1, sr, ring_seconds);
  for (int32_t c = 0; c < LE_MAX_SOURCES; ++c) {
    const uint64_t bit = UINT64_C(1) << c;
    if (((heard_inputs & bit) &&
         !le_audio_ring_alloc(&engine->perf.monitor_ring[c], monitor_cap)) ||
        ((raw_inputs & bit) &&
         !le_audio_ring_alloc(&engine->perf_raw_ring[c], raw_cap))) {
      le_perf_free_unpublished(engine);
      return LE_ERR_INVALID;
    }
  }
  engine->perf.input_mask = heard_inputs;
  engine->perf_raw_mask = raw_inputs;

  atomic_store_explicit(&engine->a_perf_frames, 0, memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_overruns, 0u, memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_zero_filled_frames, 0u,
                        memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_log_overruns, 0u, memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_log_ctrl_overruns, 0u,
                        memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_layer_overruns, 0u,
                        memory_order_relaxed);
  /* Take accounting (#1198). Safe before LE_CMD_PERF_ARM is pushed: the
   * audio thread writes the first-drop frame only while armed, and the drain
   * thread is not started yet. */
  atomic_store_explicit(&engine->a_perf_stop_reason, LE_PERF_STOP_NONE,
                        memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_bytes_written, 0u,
                        memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_overs, 0u, memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_first_drop_frame, UINT64_MAX,
                        memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_checkpoint_failures, 0u,
                        memory_order_relaxed);
  atomic_store_explicit(&engine->a_perf_backing_blocks, 0u,
                        memory_order_relaxed);
  /* Reset both perf-log rings so a fresh session never sees a stale entry
   * left over from a previous one — safe here (before LE_CMD_PERF_ARM is
   * pushed below) the same way publishing the audio rings above is: the
   * audio thread has not yet been told to start producing into log_ring, and
   * this control thread is the only producer for log_ctrl_ring. */
  le_perf_log_ring_init(&engine->perf.log_ring, engine->perf.log_storage,
                        LE_PERF_LOG_RING_CAPACITY);
  le_perf_log_ring_init(&engine->perf.log_ctrl_ring,
                        engine->perf.log_ctrl_storage,
                        LE_PERF_LOG_CTRL_RING_CAPACITY);
  le_layer_staging_ring_init(&engine->perf.layer_staging_ring,
                             engine->perf.layer_staging_storage,
                             LE_LAYER_STAGING_RING_CAPACITY);

  engine->perf.next_image_id = 0;
  /* A fresh image namespace (#1143): no entry from a previous capture may be
   * logged under this one's ids. Safe before LE_CMD_PERF_ARM is pushed for the
   * same reason the ring resets above are. */
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    le_forget_slot_images(engine, c);
    /* The arm snapshot holds what was exported for it. A track it deferred,
     * still being written then, has its image staged when it is replaced
     * (le_stage_played_image). */
    engine->perf.played_slot[c] = engine->perf.exported_slot[c];
    engine->perf.played_rev[c] = engine->perf.exported_rev[c];
    engine->perf.played_results[c] = 0u;
    atomic_store_explicit(&engine->perf.a_results[c], 0u,
                          memory_order_relaxed);
  }
  /* Spawn the drain thread before publishing to the audio thread: it only
   * ever reads through le_audio_ring_pop (never allocates/frees the ring
   * buffers themselves), so starting it slightly early is harmless — it just
   * finds empty rings until the audio thread begins producing. Arming without
   * a working drain thread would silently drop every captured frame, so a
   * failure here aborts the whole arm. */
  engine->perf.drain = le_perf_drain_start(engine, target, ring_seconds);
  if (engine->perf.drain == NULL) {
    le_perf_free_unpublished(engine);
    return LE_ERR_DEVICE;
  }

  /* Push-then-mutate would be backwards here: the ring set must be fully
   * published (visible via the command ring's release/acquire pairing) BEFORE
   * the audio thread may touch it, so every field above is written first and
   * this push is what makes them visible. */
  const int32_t rc = le_push(engine, LE_CMD_PERF_ARM, 0, 0.0f);
  if (rc != LE_OK) {
    le_perf_drain_stop(engine->perf.drain, LE_PERF_STOP_DISARM);
    engine->perf.drain = NULL;
    le_image_collect(engine, 1);
    le_perf_free_unpublished(engine);
    return rc;
  }
  return LE_OK;
}

/* One window, formatted as `{calls=… late=… …}` into `buf`. Split out so the
 * summary below prints both windows through one definition instead of a
 * forty-argument fprintf whose two halves could drift apart. */
static void le_cbtel_format_window(const le_cb_window_snapshot* w, char* buf,
                                   size_t cap) {
  snprintf(buf, cap,
           "{calls=%llu periods=%llu late=%llu gaps=%llu max=%uus mean=%uus"
           " maxgap=%uus xrun=%llu/%llu/%llu/%llu"
           " hist=%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu}",
           (unsigned long long)w->calls, (unsigned long long)w->periods,
           (unsigned long long)w->late_periods,
           (unsigned long long)w->gap_events, w->max_us, w->mean_us,
           w->max_gap_us,
           (unsigned long long)w->xruns[LE_XRUN_PLAYBACK_UNDERRUN],
           (unsigned long long)w->xruns[LE_XRUN_CAPTURE_OVERRUN],
           (unsigned long long)w->xruns[LE_XRUN_PLAYBACK_RESYNC],
           (unsigned long long)w->xruns[LE_XRUN_BACKEND_OVERLOAD],
           (unsigned long long)w->buckets[0], (unsigned long long)w->buckets[1],
           (unsigned long long)w->buckets[2], (unsigned long long)w->buckets[3],
           (unsigned long long)w->buckets[4], (unsigned long long)w->buckets[5],
           (unsigned long long)w->buckets[6], (unsigned long long)w->buckets[7]);
}

/* One-line callback-telemetry summary, written to stderr when a capture
 * disarms (#722). The appliance runs under systemd, so stderr IS the journal
 * (`journalctl -u segno.service`) — the place a bench operator is already
 * looking. Emitted from the CONTROL thread: no formatting, no I/O, and no
 * allocation ever happens on the audio thread, which only bumps relaxed
 * atomics.
 *
 * Emitted on BOTH disarm outcomes. `stalled=1` marks the path where the
 * quiescent handshake timed out and the Stop is taken back (LE_ERR_DEVICE) —
 * i.e. the device callback has stopped coming back, which is precisely when
 * these numbers matter most and precisely when a summary printed only on the
 * happy path would be missing.
 *
 * Silent unless a real device drove callbacks in the armed window, so the
 * device-free native test pump (and any never-started engine) prints nothing.
 * Both windows go on one line: the armed window is the suspect, the session
 * window is the control it has to be read against — "unarmed" is their
 * difference. */
static void le_perf_log_callback_telemetry(le_engine* engine, int stalled) {
  le_callback_telemetry tel;
  /* Sized for the pathological case — every 64-bit counter at 20 digits — so
   * the line is never silently truncated on a long-lived appliance. */
  char armed_buf[704];
  char session_buf[704];
  /* Read through the same projection le_engine_get_callback_telemetry uses, so
   * the journal line and the FFI pull can never disagree. */
  le_cb_timing_read(&engine->cb_timing, &tel);
  if (tel.armed.calls == 0) return;
  le_cbtel_format_window(&tel.armed, armed_buf, sizeof(armed_buf));
  le_cbtel_format_window(&tel.session, session_buf, sizeof(session_buf));
  fprintf(stderr,
          "segno/cbtel perf-disarm stalled=%d budget=%uus armed%s session%s\n",
          stalled ? 1 : 0, tel.budget_us, armed_buf, session_buf);
}

int32_t le_perf_note_loop(le_engine* engine, int32_t channel, uint32_t rev) {
  if (engine == NULL || channel < 0 || channel >= engine->track_count) {
    return LE_ERR_INVALID;
  }
  engine->perf.exported_slot[channel] =
      load_i32(&engine->tracks[channel].lanes[0].a_live);
  engine->perf.exported_rev[channel] = rev;
  return LE_OK;
}

int32_t le_perf_disarm(le_engine* engine) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (engine->perf.saving ||
      (!atomic_load_explicit(&engine->a_perf_armed, memory_order_acquire) &&
       engine->perf.drain == NULL)) {
    return LE_OK; /* already disarmed: idempotent */
  }
  /* A track whose last pass settled after the disarm snapshot deferred it was
   * not exported: its image is staged instead (SEG-50). */
  uint32_t cut = 0u;
  if (atomic_load_explicit(&engine->a_perf_armed, memory_order_acquire) &&
      engine->perf.drain != NULL) {
    le_engine_drain_events(engine);
    for (int32_t c = 0; c < engine->track_count; ++c) {
      le_track* t = &engine->tracks[c];
      if (engine->perf.exported_slot[c] != load_i32(&t->lanes[0].a_live) ||
          engine->perf.exported_rev[c] !=
              atomic_load_explicit(&t->a_audio_rev, memory_order_acquire)) {
        le_stage_played_image(engine, c);
      }
      if (le_cut_expect(engine, c)) cut |= 1u << c;
    }
  }
  const int32_t stop = ++engine->perf.stops;
  atomic_store_explicit(&engine->perf.a_stop, stop, memory_order_release);
  const int32_t rc = le_push(engine, LE_CMD_PERF_DISARM, stop, 0.0f);

  /* Quiescent handshake (mirrors engine_plugin.c's clear_slot): wait for the
   * audio thread to cycle past two buffer boundaries after it pops the disarm
   * command, so no in-flight ring push can race the frees below. Only
   * meaningful while a device is actually driving the callback; a stopped or
   * never-started engine (the native test pump) has no concurrent writer, so
   * the queued commands are consumed synchronously before teardown. */
  if (rc == LE_OK && load_i32(&engine->a_running)) {
    uint64_t last =
        atomic_load_explicit(&engine->a_frames, memory_order_acquire);
    int boundaries = 0;
    for (int spins = 0; spins < LE_PERF_QUIESCE_MAX_SPINS &&
                        boundaries < LE_PERF_QUIESCE_BOUNDARIES;
         ++spins) {
      le_perf_sleep_ms(1);
      const uint64_t now =
          atomic_load_explicit(&engine->a_frames, memory_order_acquire);
      if (now != last) {
        ++boundaries;
        last = now;
      }
    }
  } else if (rc == LE_OK) {
    /* Consume a queued ARM then DISARM before releasing their resources. */
    le_engine_process(engine, NULL, NULL, 0);
  }
  /* A STOP HAPPENS OR IT DOES NOT. The take ends in the block that applies the
   * command, and then this call ends it. A command that the callback has not come
   * to by now is taken back: it will do nothing, the take goes on as if Stop had
   * not been pressed, and another Stop is a new one. So the loops that the caller
   * exported for this call are the take's last ones or belong to no end, and a
   * Clear, a Record or a device change after a failed Stop is one inside the take
   * like any other. */
  int32_t waiting = stop;
  if (rc != LE_OK || /* ring full */
      atomic_compare_exchange_strong_explicit(&engine->perf.a_stop, &waiting, 0,
                                              memory_order_acq_rel,
                                              memory_order_acquire)) {
    atomic_store_explicit(&engine->perf.a_stop, 0, memory_order_relaxed);
    for (int32_t c = 0; c < engine->track_count; ++c) {
      if ((cut >> c) & 1u) le_image_drop(engine, engine->perf.cut[c]);
      engine->perf.exported_slot[c] = -1; /* the next Stop says it again */
    }
    if (rc != LE_OK) return rc;
    /* A stalled callback is what this instrument is for (#722). */
    le_perf_log_callback_telemetry(engine, /*stalled=*/1);
    return LE_ERR_DEVICE;
  }
  /* The callback is in the command or past it, and pushes nothing once it has
   * published the end, a few instructions on. Should it die between the two, the
   * next Stop finishes: nothing is freed before. */
  for (int spins = 0;
       atomic_load_explicit(&engine->a_perf_armed, memory_order_acquire);
       ++spins) {
    if (spins == LE_PERF_QUIESCE_MAX_SPINS) return LE_ERR_DEVICE;
    le_perf_sleep_ms(1);
  }

  /* The audio thread has confirmed quiescent (or there is no concurrent
   * writer at all — the device-free test pump). The passes that retired since
   * the last poll are staged first, so that the drain's final pass takes them
   * too. The images it has still to write keep nobody waiting: the poll ends
   * the capture once they are on the drive. */
  le_cut_collect(engine);
  le_perf_stage_queued(engine, 1);
  le_perf_drain_close(engine->perf.drain);
  engine->perf.saving = 1;
  le_perf_log_callback_telemetry(engine, /*stalled=*/0);
  return LE_OK;
}

void le_perf_finish(le_engine* engine) {
  if (!engine->perf.saving) return;
  le_perf_drain_stop(engine->perf.drain, LE_PERF_STOP_DISARM);
  engine->perf.drain = NULL;
  engine->perf.saving = 0;
  le_image_collect(engine, 1); /* every file is written, or never will be */
  le_audio_ring_release(&engine->perf.master_ring);
  for (int32_t c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    le_audio_ring_release(&engine->perf.monitor_ring[c]);
    le_audio_ring_release(&engine->perf_raw_ring[c]);
  }
  engine->perf.input_mask = 0;
  engine->perf_raw_mask = 0;
}

/* ---- performance-recording capture test seams (engine_internal.h) ---- *
 * Part 1 has no drain thread; these drain the rings directly for native-test
 * bit-parity assertions only. Single-threaded in tests (le_engine_process is
 * called synchronously, never concurrently with these), so no ring-pop race
 * against the audio-thread push side. */

int32_t le_engine_perf_master_pop_for_test(le_engine* engine, float* out,
                                           int32_t max_frames) {
  if (engine == NULL || out == NULL || max_frames <= 0) return 0;
  const int32_t ch = engine->perf.master_channels;
  if (ch <= 0) return 0;
  const size_t popped = le_audio_ring_pop(&engine->perf.master_ring, out,
                                          (size_t)max_frames * (size_t)ch);
  return (int32_t)(popped / (size_t)ch);
}

int32_t le_engine_perf_master_channels_for_test(le_engine* engine) {
  return engine == NULL ? 0 : engine->perf.master_channels;
}

int32_t le_engine_perf_monitor_pop_for_test(le_engine* engine, int32_t input,
                                            float* out, int32_t max_frames) {
  if (engine == NULL || out == NULL || max_frames <= 0) return 0;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return 0;
  if (!(engine->perf.input_mask & (UINT64_C(1) << input))) return 0;
  const size_t popped = le_audio_ring_pop(&engine->perf.monitor_ring[input],
                                          out, (size_t)max_frames * 2);
  return (int32_t)(popped / 2);
}

int32_t le_engine_perf_raw_pop_for_test(le_engine* engine, int32_t input,
                                        float* out, int32_t max_frames) {
  if (engine == NULL || out == NULL || max_frames <= 0) return 0;
  if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) return 0;
  if (!(engine->perf_raw_mask & (UINT64_C(1) << input))) return 0;
  return (int32_t)le_audio_ring_pop(&engine->perf_raw_ring[input], out,
                                    (size_t)max_frames);
}

/* ---- Bounce (#1202, Part 4a) ---- */

/* The busy rule every Bounce admission shares: nothing may be capturing,
 * armed, launching, draining a layer, or waiting on another state command,
 * clear report or bounce on [t]. Spare overdub shadows do not refuse it: the
 * install drops them on the callback and le_bounce_collect reclaims them,
 * as a Clear does. A content track must also be
 * readable by the callback's own end-of-block verdict (no seam or punch
 * tail), so the install can never meet a writer.
 *
 * While a Bounce is in flight its bundle names two slots no stack holds yet:
 * the incoming image (target.slot) and the outgoing live slot (out_slot).
 * track_select_slot skips both, so no acquirer can hand them out. On top of
 * that, every history motion, capture and import on the track refuses while
 * bounce_inflight is set, which lasts until le_bounce_collect files the
 * outcome: the length edit (le_length_busy), record and its image capture
 * (le_record_preflight), Undo, Redo, Peel, the shadow posts
 * (le_post_dub_shadows), another Bounce (this rule), and the session
 * imports (le_engine_import_track_lane, le_engine_import_layer,
 * le_engine_finalize_history), which write pool slots and stacks directly.
 * The callback's state acknowledgement is not enough on its own: it lands
 * before the drain collects the Bounce. */
static int le_bounce_busy(le_engine* engine, int32_t channel) {
  le_track* t = &engine->tracks[channel];
  const int32_t st = le_effective_state(t);
  if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) return 1;
  if (t->bounce_inflight || t->clear_restore_pending || t->cancel_pending ||
      t->queued_undo || engine->armed[channel] ||
      load_i32(&t->a_pending) || load_i32(&t->a_pending_launch) ||
      atomic_load_explicit(&t->a_layer_in_flight, memory_order_acquire) ||
      t->state_cmds_posted >
          atomic_load_explicit(&t->a_state_acks, memory_order_acquire) ||
      engine->lane_growth_command >
          atomic_load_explicit(&engine->a_commands_published,
                               memory_order_acquire)) {
    return 1;
  }
  return st != LE_TRACK_EMPTY && !le_cache_source_ready(engine, channel);
}

/* The lane count after `topology` applies. */
static int32_t le_bounce_lanes_after(le_engine* engine, int32_t channel,
                                     const le_mix_settings* topology) {
  if (topology != NULL && (topology->lane_count_mask & (1u << channel))) {
    return topology->lane_count[channel];
  }
  return le_lanes_active(&engine->tracks[channel]);
}

/* Validates and prepares the optional topology and the two chain bundles
 * into [b]; LE_OK or the refusal, with nothing left prepared on failure. */
static int32_t le_bounce_prepare(le_engine* engine, le_bounce_bundle* b,
                                 const le_mix_settings* topology,
                                 const le_fx_recipe* lane_fx,
                                 int32_t lane_fx_count,
                                 const le_fx_recipe* track_fx,
                                 int32_t lanes_after) {
  if (topology != NULL) {
    if (!le_mix_valid(engine, topology)) return LE_ERR_INVALID;
    const int32_t prepared = le_prepare_routing(engine, topology);
    if (prepared != LE_OK) return prepared;
    b->mix = *topology;
    b->has_mix = 1;
  }
  b->lane_fx = le_fx_prepare_chains(engine, LE_FX_OWNER_LANE, b->channel,
                                    lanes_after, lane_fx, lane_fx_count);
  b->track_fx = le_fx_prepare_chains(engine, LE_FX_OWNER_TRACK, b->channel, 1,
                                     track_fx, track_fx != NULL ? 1 : 0);
  if (b->lane_fx == NULL || b->track_fx == NULL) {
    le_fx_recipe_abandon(b->lane_fx);
    le_fx_recipe_abandon(b->track_fx);
    b->lane_fx = b->track_fx = NULL;
    return LE_ERR_INVALID;
  }
  return LE_OK;
}

/* The lap the cleared source [t] comes back on when [b] undoes its group: the
 * one it kept, in the loop the rig has once [b] is in. 0 without a shared
 * loop. */
static int32_t le_bounce_source_lap(le_engine* engine,
                                    const le_bounce_bundle* b, le_track* t) {
  const int32_t mode = load_i32(&engine->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 0;
  const int32_t clock = load_i32(&engine->a_master_len);
  const int32_t loop =
      b->reclock_to > 0 ? le_bounce_master(engine, b) : clock;
  return le_returning_lap(load_i32(&t->a_back_lap), clock, loop);
}

/* Whether the tracks [b] brings back fit the loop mode as it is now, once the
 * destination has been checked against the rest of the rig: a mode switch
 * since the Bounce may have left them no place. */
static int le_bounce_sources_fit(le_engine* engine, const le_bounce_bundle* b,
                                 int alone) {
  const int32_t mode = load_i32(&engine->a_looper_mode);
  const le_hist_entry* g = &b->target;
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 1;
  if (alone && g->state != LE_TRACK_EMPTY && b->reclock_to == 0 &&
      !le_mode_span_fits(
          mode, le_bounce_side_lap(engine, &engine->tracks[b->channel], g),
          g->len)) {
    return 0;
  }
  for (int32_t c = 0; b->op == LE_BOUNCE_UNDO && c < engine->track_count;
       ++c) {
    if (!(g->members & (1u << c))) continue;
    if (!le_mode_span_fits(
            mode, le_bounce_source_lap(engine, b, &engine->tracks[c]),
            b->member[c].len)) {
      return 0;
    }
  }
  return 1;
}

/* The busy rule for the sources in `members`, which must hold a take when the
 * motion clears them (`filled`) and none when it brings them back. */
static int le_bounce_sources_busy(le_engine* engine, uint32_t members,
                                  int filled) {
  if (members != 0 &&
      engine->clock_commands_posted !=
          atomic_load_explicit(&engine->a_clock_commands_applied,
                               memory_order_acquire)) {
    return 1; /* a mode switch or a retime still to land */
  }
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (!(members & (1u << c))) continue;
    le_track* t = &engine->tracks[c];
    if (le_bounce_busy(engine, c) ||
        (filled ? t->undo_count : t->redo_count) >= LE_POOL_SLOTS ||
        (le_effective_state(t) != LE_TRACK_EMPTY) != filled) {
      return 1;
    }
  }
  return 0;
}

/* Posts [b] through the receipt table and, on acceptance, takes the track
 * and the sources it moves into its in-flight window. */
static int32_t le_bounce_post(le_engine* engine, le_bounce_bundle* b,
                              int32_t code, uint64_t* receipt) {
  le_track* t = &engine->tracks[b->channel];
  b->out_slot = load_i32(&t->lanes[0].a_live);
  le_command cmd = {.code = code};
  cmd.bounce.bundle = b;
  const int32_t rc = le_request_admit(engine, &cmd, &cmd.bounce.slot, receipt);
  if (rc != LE_OK) {
    le_fx_recipe_abandon(b->lane_fx);
    le_fx_recipe_abandon(b->track_fx);
    le_rt_free(b);
    return rc;
  }
  b->receipt = cmd.bounce.slot;
  le_fx_recipe_admitted(engine, b->lane_fx, 0);
  le_fx_recipe_admitted(engine, b->track_fx, 0);
  if (b->has_mix && b->mix.lane_count_mask) {
    engine->lane_growth_command = engine->commands_posted;
  }
  t->bounce_inflight = b;
  /* The bounced lanes hold material one Undo or Redo away from now on (plan
   * 5.4, review H1 of Part 4a): a shrink below them (le_mix_valid) or the
   * trailing-lane trim would otherwise drop a lane that a Redo regrows
   * zeroed, losing the right channel. The latch is sticky until the track's
   * whole history dies (le_track_drop_recoverable_if_dead). */
  const int32_t lanes =
      b->has_mix && (b->mix.lane_count_mask & (1u << b->channel))
          ? b->mix.lane_count[b->channel]
          : le_lanes_active(t);
  for (int32_t l = 0; l < lanes && l < LE_MAX_LANES; ++l) {
    store_i32(&t->lanes[l].a_recoverable, 1);
  }
  if (b->target.state == LE_TRACK_EMPTY) {
    le_mark_empty_cmd(engine, t);
  } else {
    le_mark_state_cmd(t, b->target.state);
    t->pending_len = b->target.len;
    const int32_t master = le_effective_master_len(engine, t);
    t->pending_master_len = b->reclock_to > 0 ? le_bounce_master(engine, b)
                            : master > 0 ? master
                                         : le_bounce_return_loop(engine, b);
  }
  /* Its sources wait with it: every guard on bounce_inflight holds for them
   * until the outcome is filed. */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (!(b->target.members & (1u << c))) continue;
    le_track* s = &engine->tracks[c];
    s->bounce_inflight = b;
    if (b->op != LE_BOUNCE_UNDO) {
      le_mark_empty_cmd(engine, s);
      continue;
    }
    const le_hist_entry* m = &b->member[c];
    const int32_t lap = le_bounce_source_lap(engine, b, s);
    le_mark_state_cmd(s, m->state);
    s->pending_len = m->len;
    s->pending_lap = lap;
    le_mark_restore_anchor(s, m->anchor);
  }
  return LE_OK;
}

/* Pushes [e] as a new edit on [t]'s undo stack. */
static void le_bounce_file_undo(le_track* t, le_hist_entry e) {
  if (t->undo_count >= LE_POOL_SLOTS) {
    /* Admission checked room, and every slot on the stack is a pool slot, so
     * this cannot fill; if it ever did, the oldest step goes rather than a
     * write past the stack. */
    le_undo_remove(t, 0, 1);
  }
  e.seq = 0; /* a new edit, or a redo of one (#1707) */
  t->undo_stack[t->undo_count++] = e;
}

/* Moves one track's history across a Bounce that has landed: [e] is the side
 * the motion left. `emptied`: it ran the Clear body on the track. */
static void le_bounce_file(le_engine* engine, le_track* t, int32_t op,
                           le_hist_entry e, int emptied) {
  if (op == LE_BOUNCE_UNDO) {
    t->undo_count--;
    (void)le_redo_push(t, e);
  } else {
    if (op == LE_BOUNCE_REDO) {
      t->redo_count--;
    } else {
      le_clear_redo(t); /* a new audio edit retires the Redo branch */
    }
    le_bounce_file_undo(t, e);
  }
  /* Mirrors the callback's bump, so a retire event from before the Clear
   * reads as stale. None can be queued: no layer was in flight at admission. */
  if (emptied) t->dub_generation++;
  /* The callback dropped the armed shadows with the install (sized for the
   * old length); their slots return to the pool, and correctly sized spares
   * arrive with the next dub session's replenish. Until the result is filed
   * they stay outstanding, so nothing reuses a slot the callback may still
   * hold. */
  le_dub_reclaim(engine, t);
  le_publish_undo_depth(t);
  store_i32(&t->a_redo_depth, t->redo_count);
}

/* Ends [b]'s in-flight window on all its tracks and frees it. */
static void le_bounce_release(le_engine* engine, le_bounce_bundle* b) {
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    if (engine->tracks[c].bounce_inflight == b) {
      engine->tracks[c].bounce_inflight = NULL;
    }
  }
  le_rt_free(b);
}

/* Files every collected Bounce outcome (control thread, each drain): the
 * callback's `prev` becomes the history entry on the side the motion leaves,
 * and each cleared source's Clear moves with it. A refused install files
 * nothing. */
void le_bounce_collect(le_engine* engine) {
  if (engine == NULL) return;
  for (int32_t ch = 0; ch < engine->track_count; ++ch) {
    le_bounce_bundle* b = engine->tracks[ch].bounce_inflight;
    if (b == NULL || b->channel != ch) continue; /* a source: its owner files */
    const int32_t result =
        atomic_load_explicit(&b->a_result, memory_order_acquire);
    if (result == 1) continue;
    if (result == LE_OK) {
      le_hist_entry prev = b->prev;
      prev.kind = LE_HIST_BOUNCE;
      prev.group_id = b->target.group_id;
      le_slot_released(engine, ch, prev.slot); /* SEG-300 */
      /* A take cleared under another loop would come back at the wrong tempo
       * on the one an import set: its way back goes, as when a recording
       * defines the loop. */
      for (int32_t c = 0; b->plan.defines && c < engine->track_count; ++c) {
        le_drop_clear_history(&engine->tracks[c]);
      }
      le_bounce_file(engine, &engine->tracks[ch], b->op, prev,
                     b->target.state == LE_TRACK_EMPTY);
      for (int32_t c = 0; c < engine->track_count; ++c) {
        if (!(b->target.members & (1u << c))) continue;
        le_bounce_file(engine, &engine->tracks[c], b->op, b->member[c],
                       b->op != LE_BOUNCE_UNDO);
      }
    }
    le_bounce_release(engine, b);
  }
}

/* Called with the audio thread stopped: a bundle still pending never applied
 * and never will (the ring is reset or quiesced), so it counts as refused.
 * Acknowledging its state commands as the callback's refusal does is what
 * lets a retained reopen keep the tracks: nothing on them changed. */
void le_bounce_abandon_all(le_engine* engine) {
  if (engine == NULL) return;
  le_bounce_collect(engine);
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    le_track* t = &engine->tracks[ch];
    /* A bundle the callback parked while a tail drained goes with it. */
    t->bounce_parked = NULL;
    if (t->bounce_inflight == NULL) continue;
    atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
  }
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    le_bounce_bundle* b = engine->tracks[ch].bounce_inflight;
    if (b != NULL) le_bounce_release(engine, b);
  }
}

/* ---- the group a Bounce with Clear sources makes (#1202, Part 4b) ---- */

/* The index of the entry of `kind` that belongs to `group`, or -1. */
static int le_group_find(const le_hist_entry* stack, int count, int32_t kind,
                         uint32_t group) {
  for (int i = count - 1; i >= 0; --i) {
    if (stack[i].kind == kind && stack[i].group_id == group) return i;
  }
  return -1;
}

static const le_hist_entry* le_history_side(const le_track* t, int redo,
                                            int* count) {
  *count = redo ? t->redo_count : t->undo_count;
  return redo ? t->redo_stack : t->undo_stack;
}

/* The track whose stack holds `group`'s BOUNCE on that side, or -1. */
static int32_t le_group_destination(le_engine* engine, int redo,
                                    uint32_t group) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    int count;
    const le_hist_entry* s = le_history_side(&engine->tracks[c], redo, &count);
    if (le_group_find(s, count, LE_HIST_BOUNCE, group) >= 0) return c;
  }
  return -1;
}

/* Whether every cleared source of the BOUNCE [g] still holds its Clear on
 * that side: anywhere, or with `on_top` as its newest step. */
static int le_group_whole(le_engine* engine, const le_hist_entry* g, int redo,
                          int on_top) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    if (!(g->members & (1u << c))) continue;
    int count;
    const le_hist_entry* s = le_history_side(&engine->tracks[c], redo, &count);
    const int i = le_group_find(s, count, LE_HIST_CLEAR, g->group_id);
    if (i < 0 || (on_top && i != count - 1)) return 0;
  }
  return 1;
}

/* Whether the grouped entry [h] still belongs to a group that can move. */
static int le_group_entry_lives(le_engine* engine, const le_hist_entry* h,
                                int redo) {
  const int32_t dest = le_group_destination(engine, redo, h->group_id);
  if (dest < 0) return 0;
  int count;
  const le_hist_entry* s =
      le_history_side(&engine->tracks[dest], redo, &count);
  return le_group_whole(
      engine, &s[le_group_find(s, count, LE_HIST_BOUNCE, h->group_id)], redo,
      0);
}

/* Ends every group that can no longer move whole (control thread, each
 * drain), so none leaves a take behind a step nothing can take.
 *
 * On the undo side the group comes apart into steps of their own: each source
 * keeps its take behind an ordinary Clear, and the destination's Bounce undoes
 * by itself. A new take over a cleared source does this (it records over that
 * source's take, as over any cleared one), and so does a destination whose
 * history is dropped or whose oldest step the full pool takes back.
 *
 * On the redo side it is retired on every track (plan 5.4, M8), with whatever
 * could only be reached through it: a new edit on one member drops that
 * member's Redo, and a Redo of the rest would repeat half a Bounce. */
void le_bounce_groups_settle(le_engine* engine) {
  if (engine->bounce_next_group == 0) return; /* no Bounce was ever made */
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    for (int i = 0; i < t->undo_count; ++i) {
      le_hist_entry* h = &t->undo_stack[i];
      if (h->kind == LE_HIST_CLEAR && h->group_id != 0 &&
          !le_group_entry_lives(engine, h, 0)) {
        h->group_id = 0;
        le_publish_undo_depth(t); /* a plain Undo restores it now */
      }
    }
  }
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    for (int i = 0; i < t->undo_count; ++i) {
      le_hist_entry* h = &t->undo_stack[i];
      if (h->kind == LE_HIST_BOUNCE && !le_group_whole(engine, h, 0, 0)) {
        h->members = 0;
        /* The old loop went with the sources: an Undo to empty has no take
         * to bring back on it. */
        if (h->state == LE_TRACK_EMPTY) h->master_len = 0;
      }
    }
  }
  for (int again = 1; again;) {
    again = 0;
    for (int32_t c = 0; c < engine->track_count; ++c) {
      le_track* t = &engine->tracks[c];
      int k = t->redo_count - 1;
      while (k >= 0 && (t->redo_stack[k].group_id == 0 ||
                        le_group_entry_lives(engine, &t->redo_stack[k], 1))) {
        --k;
      }
      if (k < 0) continue;
      again = 1;
      const int left = t->redo_count - (k + 1);
      if (left == 0) {
        le_clear_redo(t);
        continue;
      }
      memmove(&t->redo_stack[0], &t->redo_stack[k + 1],
              (size_t)left * sizeof(t->redo_stack[0]));
      t->redo_count = left;
      store_i32(&t->a_redo_depth, left);
    }
  }
}

int32_t le_engine_bounce_group(le_engine* engine, int32_t channel,
                               int32_t redo, le_bounce_group* out) {
  if (engine == NULL || out == NULL) return LE_ERR_INVALID;
  *out = (le_bounce_group){-1, 0, 0};
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  if (channel < 0 || channel >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
  const int side = redo != 0;
  int count;
  const le_hist_entry* s =
      le_history_side(&engine->tracks[channel], side, &count);
  if (count == 0 || s[count - 1].group_id == 0) return LE_ERR_INVALID;
  const uint32_t group = s[count - 1].group_id;
  const int32_t dest = le_group_destination(engine, side, group);
  if (dest < 0) return LE_ERR_INVALID;
  s = le_history_side(&engine->tracks[dest], side, &count);
  const int at = le_group_find(s, count, LE_HIST_BOUNCE, group);
  *out = (le_bounce_group){
      dest, s[at].members,
      at == count - 1 && le_group_whole(engine, &s[at], side, 1)};
  return LE_OK;
}

/* An import's own admission (SEG-225): what it does to the loop, into [plan].
 * It defines the shared loop where a recording on [ch] would
 * (le_grid_still_needed); elsewhere the caller measures it against the loop. */
static int32_t le_import_admit(le_engine* engine, int32_t ch, int32_t len,
                               int32_t bars, le_import_plan* plan) {
  if (le_effective_state(&engine->tracks[ch]) != LE_TRACK_EMPTY ||
      le_any_clear_undo_held(engine) ||
      engine->clock_commands_posted !=
          atomic_load_explicit(&engine->a_clock_commands_applied,
                               memory_order_acquire)) {
    return LE_ERR_NOT_READY;
  }
  const int32_t loop = le_rig_effective_master_len(engine);
  /* An undone import or Bounce took the loop along: its Redo needs none. A
   * session being opened has lengths on tracks that still read EMPTY. */
  int empty = loop <= 0;
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_track* t = &engine->tracks[c];
    empty &= le_effective_state(t) == LE_TRACK_EMPTY &&
             load_i32(&t->lanes[0].a_len) == 0;
  }
  const int alone = empty || !le_grid_still_needed(engine, ch);
  if (bars > 0) {
    int32_t num = load_i32(&engine->a_ts_num);
    if (num <= 0) num = 4;
    const double bpm = 60.0 * engine->sample_rate * bars * num / len;
    /* An external clock takes a file already at its own tempo: within what its
     * lock counts as the same one, so that it never retimes the file. */
    if (le_clock_external_requested(engine) &&
        (load_i32(&engine->a_clock_state) != LE_CLOCK_STATE_SYNCED ||
         load_i32(&engine->a_tempo_source) != LE_TEMPO_SOURCE_EXTERNAL ||
         fabs(bpm - load_f32(&engine->a_tempo_bpm_bits)) >
             (double)LE_TEMPO_SNAP_BPM)) {
      return LE_ERR_EXTERNAL_CLOCK;
    }
    if (!alone) return LE_ERR_TRACKS_CHANGED;
    if (bpm < LE_GRID_TEMPO_MIN || bpm > LE_GRID_TEMPO_MAX) {
      return LE_ERR_INVALID;
    }
  }
  const int32_t mode = load_i32(&engine->a_looper_mode);
  const int shared =
      mode != LE_LOOPER_MODE_FREE && mode != LE_LOOPER_MODE_SONG;
  plan->bars = bars;
  plan->defines = shared && alone;
  if (plan->defines || bars > 0) {
    /* A Record that waits on another track defines the loop itself. */
    if (load_i32(&engine->a_counting_in)) return LE_ERR_NOT_READY;
    for (int32_t c = 0; c < engine->track_count; ++c) {
      le_track* t = &engine->tracks[c];
      if (c != ch && (engine->armed[c] || load_i32(&t->a_pending) ||
                      load_i32(&t->a_pending_launch) || t->cancel_pending)) {
        return LE_ERR_NOT_READY;
      }
    }
  } else if (shared) {
    /* The take that defines the loop is still recording. */
    if (loop <= 0) return LE_ERR_NOT_READY;
    plan->loop = loop;
  }
  return LE_OK;
}

/* Writes lane [l] of an image of [len] frames from the interleaved stereo
 * [pcm]: the pair on lanes 0 and 1, silence on the others and after [frames].
 * Audio that ends inside the take fades out, as a short recording does. */
static void le_bounce_write_lane(float* dst, int32_t l, const float* pcm,
                                 int32_t frames, int32_t len, int32_t fade) {
  if (l >= 2) frames = 0;
  for (int32_t f = 0; f < frames; ++f) dst[f] = pcm[2 * f + l];
  if (frames == len) return;
  memset(dst + frames, 0, (size_t)(len - frames) * sizeof(float));
  if (fade > frames) fade = frames;
  le_plane_fade_out_to(dst, frames - 1, len, fade);
}

int32_t le_engine_bounce(le_engine* engine, const le_bounce_request* request,
                         uint64_t* receipt) {
  if (receipt) *receipt = 0;
  if (engine == NULL || request == NULL || receipt == NULL) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  const int32_t ch = request->destination;
  if (ch < 0 || ch >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[ch];
  const float* pcm = NULL;
  int32_t len = 0;
  int32_t frames = 0; /* of audio; silence fills the rest of len */
  uint64_t i_ref = 0;
  le_render_ref render = {0};
  const le_backing_buffer* file = request->buffer;
  if (file != NULL) {
    if (request->job != 0 || request->length_frames < 0 || request->bars < 0 ||
        file->frames <= 0 || file->sample_rate != engine->sample_rate) {
      return LE_ERR_INVALID;
    }
    pcm = file->pcm;
    frames = file->frames;
    len = request->length_frames > 0 ? request->length_frames : frames;
    if (frames > len) return LE_ERR_TOO_LONG;
  } else {
    if (request->length_frames != 0 || request->bars != 0) {
      return LE_ERR_INVALID;
    }
    const int32_t taken =
        le_render_take(engine, request->job, &pcm, &len, &i_ref, &render);
    if (taken != LE_OK) return taken;
    frames = len;
  }
  if (len <= 0 || len > engine->max_loop_frames) return LE_ERR_CAPACITY;
  if (le_bounce_busy(engine, ch)) return LE_ERR_NOT_READY;
  if (t->undo_count >= LE_POOL_SLOTS) return LE_ERR_NOT_READY;
  uint32_t sources = 0;
  int32_t tails = 0;
  if (file == NULL) le_render_asked(engine, &sources, &tails);
  const int clears = file == NULL && !request->keep_sources;
  const uint32_t members = clears ? sources & ~(1u << ch) : 0;
  if (le_bounce_sources_busy(engine, members, 1)) return LE_ERR_NOT_READY;

  /* Mode fit against the rig the destination joins, in laps: a tempo change
   * since the render leaves its frames on the loop it was made on. */
  const int32_t lap = le_render_ref_lap(engine, &render);
  render.lap = lap == load_i32(&engine->a_master_len) ? 0 : lap;
  const int32_t mode = load_i32(&engine->a_looper_mode);
  int32_t reclock_to = 0;
  le_import_plan import = {0};
  if (file != NULL) {
    const int32_t admitted =
        le_import_admit(engine, ch, len, request->bars, &import);
    if (admitted != LE_OK) return admitted;
  }
  if (!import.defines && mode != LE_LOOPER_MODE_FREE &&
      mode != LE_LOOPER_MODE_SONG) {
    int32_t base = 0;
    const int32_t base_ch = le_ctl_mode_base_excluding(
        engine, mode, members | (1u << ch), &base);
    if (base_ch >= 0) {
      if (!le_mode_laps_fit(mode, base,
                            le_effective_lap(engine, &engine->tracks[base_ch]),
                            len, lap)) {
        return LE_ERR_MODE_MISMATCH;
      }
    } else {
      const int32_t master = le_effective_master_len(engine, t);
      if (master > 0 && !le_mode_span_fits(mode, lap > 0 ? lap : master, len)) {
        /* Another track's Redo needs that loop. */
        if (file != NULL) return LE_ERR_MODE_MISMATCH;
        reclock_to = len; /* the sole content takes the master with it */
      }
    }
  }

  const int32_t lanes_after =
      le_bounce_lanes_after(engine, ch, request->topology);
  if (lanes_after < 2 || lanes_after > LE_MAX_LANES) return LE_ERR_INVALID;
  const int32_t want = le_layer_slot_frames(engine, len);
  const int32_t prev_len = le_effective_state(t) == LE_TRACK_EMPTY
                               ? 0
                               : load_i32(&t->lanes[0].a_len);
  {
    int64_t frames = (int64_t)want * lanes_after;
    const int32_t added = lanes_after - le_lanes_active(t);
    if (prev_len > 0 && added > 0) {
      frames += (int64_t)le_layer_slot_frames(engine, prev_len) * added;
    }
    const int32_t room =
        le_take_room_edit(engine, ch, frames * (int64_t)sizeof(float), len,
                          lanes_after, prev_len > 0);
    if (room != LE_OK) return room;
  }
  le_bounce_bundle* b =
      (le_bounce_bundle*)le_rt_alloc_prefaulted(sizeof(*b)); /* callback-written */
  if (b == NULL) return LE_ERR_CAPACITY;
  b->channel = ch;
  b->op = LE_BOUNCE_APPLY;
  b->plan = import;
  atomic_store_explicit(&b->a_result, 1, memory_order_relaxed);
  int32_t rc = le_bounce_prepare(engine, b, request->topology,
                                 request->lane_fx, request->lane_fx_count,
                                 request->track_fx, lanes_after);
  if (rc != LE_OK) {
    le_rt_free(b);
    return rc;
  }
  /* The incoming image: one slot, the pair on lanes 0 and 1, silence on the
   * others (lanes share slot indices in lockstep). */
  const int32_t slot = track_acquire_slot(engine, ch);
  rc = slot < 0 ? LE_ERR_CAPACITY : LE_OK;
  for (int32_t l = 0; rc == LE_OK && l < lanes_after; ++l) {
    le_lane* ln = &t->lanes[l];
    if (!le_lane_ensure_slot(engine, ln, slot, want)) {
      rc = LE_ERR_CAPACITY;
      break;
    }
    le_bounce_write_lane(ln->pool[slot], l, pcm, frames, len,
                         engine->sample_rate / 100);
    /* A bounce is the track's sound already: no heard image (#1713). */
    (void)le_heard_match(engine, ch, l, slot, 0, LE_HEARD_FREE);
  }
  /* A lane the bounce adds plays and records nothing while Redo holds the
   * bounce: after Undo it reads the replaced take's slot, which on a lane
   * that did not exist then holds silence (plan 5.4). The lane is inactive
   * until the callback applies the topology, so control writes it. */
  const int32_t live0 = load_i32(&t->lanes[0].a_live);
  for (int32_t l = le_lanes_active(t); rc == LE_OK && prev_len > 0 &&
                                       l < lanes_after; ++l) {
    le_lane* ln = &t->lanes[l];
    const int32_t frames = le_layer_slot_frames(engine, prev_len);
    if (!le_lane_ensure_slot(engine, ln, live0, frames)) {
      rc = LE_ERR_CAPACITY;
      break;
    }
    le_image_before_write(engine, ch, live0);
    memset(ln->pool[live0], 0, (size_t)ln->pool_cap[live0] * sizeof(float));
    (void)le_heard_match(engine, ch, l, live0, 0, LE_HEARD_FREE);
  }
  if (rc != LE_OK) {
    le_fx_recipe_abandon(b->lane_fx);
    le_fx_recipe_abandon(b->track_fx);
    le_rt_free(b);
    return rc;
  }
  if (engine->bounce_next_group == UINT32_MAX) engine->bounce_next_group = 0;
  le_hist_entry g = {LE_HIST_BOUNCE, slot};
  g.len = len;
  /* Keep sources: the destination waits. With Clear sources the callback
   * starts it where a source was heard. */
  g.state = LE_TRACK_STOPPED;
  g.fade_amount = 1.0f;
  g.start_iter = i_ref;
  g.group_id = ++engine->bounce_next_group;
  g.members = (uint16_t)members;
  if (clears) {
    g.bounce_flags = LE_BOUNCE_CLEARS;
    if (tails == LE_RENDER_WRAP) g.bounce_flags |= LE_BOUNCE_WRAP;
    if (sources & (1u << ch)) g.bounce_flags |= LE_BOUNCE_DEST_SOURCE;
  }
  if (file != NULL) g.bounce_flags = LE_BOUNCE_IMPORT;
  b->target = g;
  b->reclock_to = reclock_to;
  b->render = render;
  /* Staged before the push (#1143): the callback names this image at the
   * first frame it mixes it. */
  (void)le_stage_source_image(engine, ch, slot, len);
  const int32_t posted = le_bounce_post(engine, b, LE_CMD_BOUNCE, receipt);
  if (posted == LE_OK && import.defines) t->pending_master_len = len;
  return posted;
}

int32_t le_engine_bounce_withdraw(le_engine* engine, int32_t channel) {
  if (engine == NULL || channel < 0 || channel >= engine->track_count) {
    return LE_ERR_INVALID;
  }
  le_bounce_bundle* b = engine->tracks[channel].bounce_inflight;
  if (!le_bounce_pending(b)) return LE_ERR_INVALID;
  store_i32(&b->a_withdrawn, 1);
  return LE_OK;
}

int32_t le_engine_bounce_recover(le_engine* engine,
                                 const le_bounce_recover_request* request,
                                 uint64_t* receipt) {
  if (receipt) *receipt = 0;
  if (engine == NULL || request == NULL || receipt == NULL) {
    return LE_ERR_INVALID;
  }
  if (!atomic_load_explicit(&engine->a_configured, memory_order_acquire)) {
    return LE_ERR_NOT_RUNNING;
  }
  const int32_t ch = request->destination;
  if (ch < 0 || ch >= engine->track_count) return LE_ERR_INVALID;
  le_engine_drain_events(engine);
  le_track* t = &engine->tracks[ch];
  const int redo = request->redo != 0;
  const int32_t count = redo ? t->redo_count : t->undo_count;
  const le_hist_entry* stack = redo ? t->redo_stack : t->undo_stack;
  if (count == 0 || stack[count - 1].kind != LE_HIST_BOUNCE) {
    /* A Bounce further down: a newer edit sits on top of it (plain Undo or
     * Redo takes that first), so the Bounce the caller remembers is no
     * longer the track's newest step. */
    for (int32_t i = 0; i < count; ++i) {
      if (stack[i].kind == LE_HIST_BOUNCE) return LE_ERR_TRACKS_CHANGED;
    }
    return LE_ERR_INVALID;
  }
  if (le_bounce_busy(engine, ch)) return LE_ERR_NOT_READY;
  if (!redo && t->redo_count >= LE_POOL_SLOTS) return LE_ERR_NOT_READY;
  const le_hist_entry g = stack[count - 1];
  if (!le_group_whole(engine, &g, redo, 1)) return LE_ERR_TRACKS_CHANGED;
  if (le_bounce_sources_busy(engine, g.members, redo)) return LE_ERR_NOT_READY;
  /* The restored side must fit the rig as it is now. */
  const int32_t mode = load_i32(&engine->a_looper_mode);
  int alone = 1; /* no take outside the group */
  if (mode != LE_LOOPER_MODE_FREE && mode != LE_LOOPER_MODE_SONG) {
    int32_t base = 0;
    const int32_t base_ch = le_ctl_mode_base_excluding(
        engine, mode, g.members | (1u << ch), &base);
    alone = base_ch < 0;
    /* A side that brings its own loop would take it from under a take made
     * since: that take is undone first. */
    if (!alone && g.master_len > 0) return LE_ERR_MODE_MISMATCH;
    if (!alone && g.state != LE_TRACK_EMPTY &&
        !le_mode_laps_fit(mode, base,
                          le_effective_lap(engine, &engine->tracks[base_ch]),
                          g.len, le_bounce_side_lap(engine, t, &g))) {
      return LE_ERR_MODE_MISMATCH;
    }
  }
  const int32_t lanes_after =
      le_bounce_lanes_after(engine, ch, request->topology);
  if (lanes_after < 1 || lanes_after > LE_MAX_LANES) return LE_ERR_INVALID;
  le_bounce_bundle* b =
      (le_bounce_bundle*)le_rt_alloc_prefaulted(sizeof(*b)); /* callback-written */
  if (b == NULL) return LE_ERR_CAPACITY;
  b->channel = ch;
  b->op = redo ? LE_BOUNCE_REDO : LE_BOUNCE_UNDO;
  b->target = g;
  /* Free and Song have no shared loop to give back. */
  b->reclock_to = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG
                      ? 0
                      : g.master_len;
  for (int32_t c = 0; !redo && c < engine->track_count; ++c) {
    const le_track* s = &engine->tracks[c];
    if (g.members & (1u << c)) b->member[c] = s->undo_stack[s->undo_count - 1];
  }
  if (le_bounce_return_loop(engine, b) > engine->max_loop_frames ||
      (g.members != 0 && !le_bounce_sources_fit(engine, b, alone))) {
    le_rt_free(b);
    return LE_ERR_MODE_MISMATCH;
  }
  atomic_store_explicit(&b->a_result, 1, memory_order_relaxed);
  const int32_t rc = le_bounce_prepare(engine, b, request->topology,
                                       request->lane_fx, request->lane_fx_count,
                                       request->track_fx, lanes_after);
  if (rc != LE_OK) {
    le_rt_free(b);
    return rc;
  }
  if (g.state != LE_TRACK_EMPTY && g.slot >= 0) {
    (void)le_stage_source_image(engine, ch, g.slot, g.len);
    le_prefault_image(engine, t, g.slot, g.len);
  }
  for (int32_t c = 0; !redo && c < engine->track_count; ++c) {
    if (!(g.members & (1u << c))) continue;
    const le_hist_entry* m = &b->member[c];
    (void)le_stage_source_image(engine, c, m->slot, m->len);
    le_prefault_image(engine, &engine->tracks[c], m->slot, m->len);
  }
  return le_bounce_post(engine, b, LE_CMD_BOUNCE_RECOVER, receipt);
}
