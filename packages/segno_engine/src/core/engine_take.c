/* engine_take.c — how long a take can get (engine_take.h). */
#include "engine_take.h"

#include <math.h>

#include "engine_core.h"
#include "engine_heard.h"
#include "engine_memory.h"
#include "engine_own_rate.h"
#include "engine_prefault.h"
#include "tempo_grid.h"

/* How far the limit is ahead of the recording, and how much of that may be used
 * up before it moves again. */
#define LE_TAKE_AHEAD_SECONDS 60
#define LE_TAKE_STEP_SECONDS 5
/* A take without another loop needs room for this much, or it does not start. */
#define LE_TAKE_LEAST_SECONDS 5

static int32_t le_take_rate(const le_engine* e) {
  return e->sample_rate > 0 ? e->sample_rate : 48000;
}

/* The frames of a bar when a take must be whole bars, else 0. [preset]: the
 * bars a fixed length asks for. The callback decides the same way
 * (le_arm_length_preset_target, le_clock_bar_end). */
static double le_take_bar(le_engine* e, int32_t ch, int32_t* preset) {
  *preset = 0;
  if (load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE) return 0.0;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den), le_take_rate(e)};
  const double bar = le_grid_frames_per_bar(&g);
  if (!(bar >= 1.0)) return 0.0;
  const int32_t bars = load_i32(&e->tracks[ch].a_length_preset_bars);
  if (bars > 0) {
    if (load_i32(&e->a_sync_tempo) &&
        load_i32(&e->a_click_mode) != LE_CLICK_OFF &&
        (double)bars * bar <= (double)e->max_loop_frames) {
      *preset = bars;
      return bar;
    }
    return 0.0;
  }
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (load_i32(&e->a_clock_source) < 0 || mode == LE_LOOPER_MODE_FREE ||
      mode == LE_LOOPER_MODE_SONG) {
    return 0.0;
  }
  return bar;
}

/* The limit after [cap] a take on [ch] can have, 0 when there is none: over
 * another loop the shortest length that holds [want] frames, or else the longest
 * one; without one [want] frames, or the bars that hold them. The limit is a
 * little before the end of the bar: the callback ends the take at the line that
 * follows (le_clock_bar_end), also when the tempo has moved a little since. */
static int32_t le_take_next(le_engine* e, int32_t ch, int over_loop,
                            int32_t cap, int64_t want) {
  const int32_t most = e->max_loop_frames;
  if (cap >= most) return 0;
  if (over_loop) {
    const int32_t base = load_i32(&e->a_master_len);
    if (base <= 0 || base > most) return most;
    if (le_effective_multiple(e) > 0 || le_is_reestablishing_primary(e, ch)) {
      return cap < base ? base : 0;
    }
    int32_t next = 0;
    if (cap < base / 2 && base % 2 == 0 && le_sync_quantize_active(e, ch)) {
      next = base / 2;
    }
    for (int32_t k = 1; k <= 4 && next < want; k *= 2) {
      if ((int64_t)k * base > most) break;
      if (cap < k * base) next = k * base;
    }
    return next;
  }
  int32_t preset;
  const double bar = le_take_bar(e, ch, &preset);
  if (preset > 0) {
    want = llround((double)preset * bar);
  } else if (bar > 0.0) {
    const double before = fmin(le_take_rate(e) / 4.0, bar / 2.0);
    const double bars = ceil(((double)want + before) / bar);
    want = llround((bars > 1.0 ? bars : 1.0) * bar - before);
  }
  if (want > most) want = most;
  return want > cap ? (int32_t)want : 0;
}

/* How far a take of [cap] frames goes in its buffers. Over another loop it
 * begins where that one plays, which for a take that waits is not known yet. The
 * prefaulter is LE_PREFAULT_AHEAD_SECONDS ahead of it to the end. */
static int64_t le_take_end(le_engine* e, int32_t ch, int32_t cap) {
  int64_t from = 0;
  if (load_i32(&e->tracks[ch].a_state) == LE_TRACK_RECORDING) {
    from = load_i32(&e->a_take_start[ch]);
  } else if (e->takes[ch].over_loop) {
    from = load_i32(&e->a_master_len);
  }
  const int64_t n =
      from + cap + (int64_t)LE_PREFAULT_AHEAD_SECONDS * le_take_rate(e);
  return n < e->max_loop_frames ? n : e->max_loop_frames;
}

/* The bytes a take of [cap] frames needs, with its first overdub step when it
 * may go on as one. */
static int64_t le_take_bytes(le_engine* e, int32_t ch, int32_t cap) {
  const le_take_claim* c = &e->takes[ch];
  const int64_t end = le_take_end(e, ch, cap);
  return ((c->wraps ? cap : end) + (c->dub ? end : 0)) * c->buffers *
         (int64_t)sizeof(float);
}

/* Whether a take runs on [ch], or its press waits: for the callback, for the
 * loop's top, for the input, for the count-in. */
static int le_take_live(le_engine* e, int32_t ch) {
  const le_take_claim* c = &e->takes[ch];
  if (c->ticket == 0) return 0;
  le_track* t = &e->tracks[ch];
  const int32_t st = atomic_load_explicit(&t->a_state, memory_order_acquire);
  if (st == LE_TRACK_RECORDING) return 1;
  return st == LE_TRACK_EMPTY &&
         (c->ticket > atomic_load_explicit(&e->a_commands_published,
                                           memory_order_acquire) ||
          load_i32(&t->a_pending) || load_i32(&t->a_pending_launch) ||
          load_i32(&e->a_counting_in));
}

static int32_t le_take_loop_buffers(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  int32_t buffers = 0;
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    buffers += le_slot_heard(e, ch, l, live) ? 1 + LE_HEARD_PLANES : 1;
  }
  return buffers;
}

static int64_t le_take_slot_bytes(le_engine* e, int32_t len, int32_t buffers) {
  return (int64_t)le_layer_slot_frames(e, len) * buffers *
         (int64_t)sizeof(float);
}

int32_t le_take_room(le_engine* e, int64_t bytes) {
  return le_mem_ask(e, -1, bytes, le_take_step_bytes(e), 0, LE_MEM_LAP);
}

int32_t le_take_room_edit(le_engine* e, int32_t ch, int64_t bytes, int32_t len,
                          int32_t buffers, int replaces) {
  int64_t keep = le_take_step_bytes(e);
  const int64_t own = le_take_slot_bytes(e, len, buffers);
  if (own > keep) keep = own;
  const int32_t old = load_i32(&e->tracks[ch].lanes[0].a_len);
  if (replaces && old > 0) {
    keep -= le_take_slot_bytes(e, old, le_take_loop_buffers(e, ch));
    if (keep < 0) keep = 0;
  }
  return le_mem_ask(e, ch, bytes, keep, LE_MEM_FOR_SOUNDS, LE_MEM_OVERDUB);
}

int64_t le_take_step_bytes(le_engine* e) {
  int64_t most = 0;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    le_track* t = &e->tracks[ch];
    int32_t len = load_i32(&t->lanes[0].a_len);
    int64_t bytes = 0;
    if (le_take_live(e, ch)) {
      if (e->takes[ch].dub) continue; /* its step is claimed with it */
      len = le_take_cap(e, ch);
      bytes = le_take_slot_bytes(e, len, e->takes[ch].buffers);
    } else if (len > 0) {
      /* A pass over it writes the loop too, which a cleared one never needs. */
      bytes = le_take_slot_bytes(e, len, le_take_loop_buffers(e, ch)) +
              le_own_unfilled_bytes(e, ch, load_i32(&t->lanes[0].a_live));
    }
    if (bytes > most) most = bytes;
  }
  return most;
}

/* Whether the memory has what [ch]'s take needs to get from the limit [cap] to
 * [next], making room for it if not. One step of the largest loop must still
 * fit after it, and that may be this one. */
static int32_t le_take_fits(le_engine* e, int32_t ch, int32_t cap, int32_t next,
                            le_mem_who who) {
  const le_take_claim* c = &e->takes[ch];
  int64_t keep = le_take_step_bytes(e);
  const int64_t own = le_take_slot_bytes(e, next, c->buffers);
  if (!c->dub && own > keep) keep = own;
  const int64_t had = cap > 0 ? le_take_bytes(e, ch, cap) : 0;
  return le_mem_ask(e, ch, le_take_bytes(e, ch, next) - had, keep,
                    LE_MEM_FOR_SOUNDS, who);
}

/* The takes on the other tracks end as this one starts: what they had left is
 * free again. A press that still waits there (an arm, or a launch) is not one of
 * them: its take starts later, and ends this one. */
static void le_take_end_others(le_engine* e, int32_t ch) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int waits = load_i32(&t->a_state) == LE_TRACK_EMPTY &&
                      (e->armed[c] || load_i32(&t->a_pending_launch));
    if (c != ch && !waits) e->takes[c].ticket = 0;
  }
}

static int32_t le_take_admit_now(le_engine* e, int32_t ch, int over_loop,
                                 int may_dub, uint32_t heard_mask) {
  le_track* t = &e->tracks[ch];
  le_take_claim* c = &e->takes[ch];
  c->ticket = 0;
  c->over_loop = over_loop;
  c->wraps = over_loop && le_effective_multiple(e) > 0;
  c->dub = may_dub;
  c->buffers = 0;
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    c->buffers += heard_mask & (1u << l) ? 1 + LE_HEARD_PLANES : 1;
  }
  int32_t cap = e->max_loop_frames;
  if (le_mem_free(e) != INT64_MAX) {
    const int32_t rate = le_take_rate(e);
    int32_t rc = LE_ERR_CAPACITY;
    int32_t tried = 0;
    for (int64_t want = (int64_t)LE_TAKE_AHEAD_SECONDS * rate;
         rc != LE_OK && want >= (int64_t)LE_TAKE_LEAST_SECONDS * rate;
         want /= 2) {
      cap = le_take_next(e, ch, over_loop, 0, want);
      if (cap != tried) rc = le_take_fits(e, ch, 0, cap, LE_MEM_OVERDUB);
      tried = cap;
    }
    if (rc != LE_OK) return rc;
  }
  /* A take that is still ending here must not meet a lower limit. */
  if (cap < le_take_cap(e, ch) &&
      (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
       t->empty_command > atomic_load_explicit(&e->a_commands_published,
                                               memory_order_acquire))) {
    return LE_ERR_NOT_READY;
  }
  store_i32(&e->a_take_cap[ch], cap);
  return LE_OK;
}

int32_t le_take_admit(le_engine* e, int32_t ch, int over_loop, int may_dub,
                      uint32_t heard_mask, int at_once) {
  uint64_t tickets[LE_MAX_TRACKS];
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) tickets[c] = e->takes[c].ticket;
  if (at_once) le_take_end_others(e, ch);
  const int32_t rc = le_take_admit_now(e, ch, over_loop, may_dub, heard_mask);
  /* Not before the press is posted (le_take_posted). */
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    if (c != ch) e->takes[c].ticket = tickets[c];
  }
  return rc;
}

void le_take_posted(le_engine* e, int32_t ch, int at_once) {
  if (at_once) le_take_end_others(e, ch);
  e->takes[ch].ticket = e->commands_posted;
  e->takes[ch].tried_at = 0;
}

/* Moves the limit of [ch]'s take, whose record head is at [at], up to a minute
 * ahead. Over another loop, one length after the other. Returns 0 when the
 * memory did not have all of it. */
static int le_take_extend(le_engine* e, int32_t ch, int32_t at) {
  const int over_loop = e->takes[ch].over_loop;
  const int32_t rate = le_take_rate(e);
  const int32_t ahead = LE_TAKE_AHEAD_SECONDS * rate;
  int32_t cap = le_take_cap(e, ch);
  while (over_loop && cap - at < ahead) {
    const int32_t next = le_take_next(e, ch, 1, cap, (int64_t)cap + 1);
    if (next == 0) return 1;
    if (le_take_fits(e, ch, cap, next, LE_MEM_LAP) != LE_OK) return 0;
    store_i32(&e->a_take_cap[ch], next);
    cap = next;
  }
  if (over_loop || cap - at > ahead - LE_TAKE_STEP_SECONDS * rate) return 1;
  int32_t tried = 0;
  for (int64_t more = (int64_t)at + ahead - cap; more >= rate; more /= 2) {
    const int32_t next = le_take_next(e, ch, 0, cap, cap + more);
    if (next == 0) return 1;
    if (next != tried && le_take_fits(e, ch, cap, next, LE_MEM_LAP) == LE_OK) {
      store_i32(&e->a_take_cap[ch], next);
      return tried == 0;
    }
    tried = next;
  }
  return 0;
}

void le_take_follow(le_engine* e) {
  const uint64_t now = atomic_load_explicit(&e->a_frames, memory_order_relaxed);
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    le_track* t = &e->tracks[ch];
    le_take_claim* c = &e->takes[ch];
    const int32_t st = load_i32(&t->a_state);
    if (st != LE_TRACK_RECORDING && st != LE_TRACK_EMPTY) c->ticket = 0;
    if (st != LE_TRACK_RECORDING || c->ticket == 0 ||
        le_take_cap(e, ch) >= e->max_loop_frames ||
        (c->tried_at != 0 &&
         now - c->tried_at < (uint64_t)le_take_rate(e) / 4)) {
      continue;
    }
    /* The other loop may have been cleared since the press, or recorded. */
    c->over_loop = load_i32(&e->a_master_len) > 0;
    c->wraps = c->over_loop && le_effective_multiple(e) > 0;
    const int32_t at = load_i32(&t->lanes[0].a_len);
    c->tried_at = le_take_extend(e, ch, at) ? 0 : now + 1;
  }
}

/* The prefaulter's own count has what each buffer needs up to
 * LE_PREFAULT_AHEAD_SECONDS past the record head or the other loop's end, and
 * all of a buffer that wraps with the loop (le_follow_target,
 * le_track_prefault_take). This is the rest. */
int64_t le_take_claimed(le_engine* e) {
  int64_t bytes = 0;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    if (!le_take_live(e, ch)) continue;
    const le_take_claim* c = &e->takes[ch];
    const int64_t end = le_take_end(e, ch, le_take_cap(e, ch));
    int64_t at = load_i32(&e->tracks[ch].lanes[0].a_len);
    const int32_t master = load_i32(&e->a_master_len);
    if (at < master) at = master;
    at += (int64_t)LE_PREFAULT_AHEAD_SECONDS * le_take_rate(e);
    const int64_t left = end > at ? end - at : 0;
    int64_t frames = c->wraps ? 0 : left;
    if (c->dub) frames += e->tracks[ch].outstanding_count > 0 ? left : end;
    bytes += frames * c->buffers * (int64_t)sizeof(float);
  }
  return bytes;
}

void le_take_reset(le_engine* e) {
  for (int32_t ch = 0; ch < LE_MAX_TRACKS; ++ch) {
    e->takes[ch] = (le_take_claim){0};
    store_i32(&e->a_take_cap[ch], e->max_loop_frames);
    store_i32(&e->a_take_start[ch], 0);
  }
}
