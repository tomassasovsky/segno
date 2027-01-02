/*
 * engine_core.h — low-level engine helpers shared across the split core TUs.
 *
 * These are the small primitives the per-concern TUs (engine_transport.c,
 * engine_process.c, engine_snapshot.c, engine_session.c, engine_commands.c,
 * engine_lifecycle.c) all reach for. The tiny, hot ones are `static inline`
 * here; the rest are declared here and defined in engine.c (the residual shared
 * core). NOT the FFI surface (segno_engine_api.h) and NOT the test surface
 * (engine_internal.h) — the private contract between the engine's own TUs, like
 * engine_private.h but for behaviour rather than the struct layout.
 */
#ifndef SEGNO_ENGINE_CORE_H
#define SEGNO_ENGINE_CORE_H

#include <stdint.h>

#include "engine_private.h" /* le_engine, le_track, store_i32, LE_MAX_LANES */

#ifdef __cplusplus
extern "C" {
#endif

/* Pure bounded validation shared by control producers and callback consumers.
 * A batch rechecks the live signature before applying any future preset. */
int32_t le_length_presets_check(le_engine* engine, const int32_t* bars,
                               int32_t count);

/* Loopback latency harness tuning. The tone's amplitude is the caller's
 * (le_engine_measure_latency_path). Shared by the audio thread
 * (engine_process.c emits + correlates) and the control thread (engine.c's
 * le_engine_configure sizes lat_buf from CAPTURE_DIV). */
#define LE_LATENCY_TONE_HZ 1000.0f /* tone-burst freq (AC: survives AC-coupling) */
#define LE_LATENCY_PEAK_RATIO 2.5f /* correlation peak must exceed this x baseline */
/* The return must also carry a mean magnitude of at least this times the
 * burst's amplitude, which rejects pure silence. Relative to the amplitude so a
 * bit-exact loopback detects a very quiet burst (#1541); at the cable test's
 * 0.25 it is the fixed 1e-4 it replaced. */
#define LE_LATENCY_FLOOR_RATIO 4e-4f
/* Silence before the pulse = sample_rate / this (~100ms): what was playing when
 * the measurement began returns in it, and is not captured (SEG-247). */
#define LE_LATENCY_SETTLE_DIV 10
#define LE_LATENCY_PULSE_DIV 100   /* pulse length = sample_rate / this (~10ms) */
#define LE_LATENCY_CAPTURE_DIV 10  /* capture window = sample_rate / this (~100ms) */

/* Input level (0..1) that triggers sound-activated recording (~-34 dBFS),
 * read after the detector's high-pass (le_trigger_hp, #1623). */
#define LE_AUTO_RECORD_THRESHOLD 0.02f

/* The sound-activated trigger's detector high-pass (#1623): a fourth-order
 * Butterworth at LE_TRIGGER_HP_HZ on each input's detection path only, so
 * mains hum (50/60 Hz, 18 to 24 dB down) and rumble cannot start a take while
 * a pick's attack, broadband, still does. What records stays raw. The
 * Looper X's and RC-600's input triggers ignore rumble the same way. */
#define LE_TRIGGER_HP_HZ 100.0

/* Drops any Song or Band handoff (#1077). A waiting Record's arm is left
 * for le_song_publish to clear at the end of the block. Audio thread, or
 * lifecycle code while the callback is stopped. */
static inline void le_song_cancel(le_engine* e) {
  e->song_source = -1;
  e->song_target = -1;
  e->song_record = 0;
  e->song_edge = 0;
  e->song_elapsed = 0;
  atomic_store_explicit(&e->a_song_queue, 0u, memory_order_relaxed);
}

/* Forgets every waiting start and stop (SEG-201); a track that was fading
 * out for one has its own Fade back. Lifecycle code, while the callback is
 * stopped. */
static inline void le_waits_reset(le_engine* e) {
  e->waits = 0u;
  e->start_waits = 0u;
  e->stops_landed = 0u;
  e->stop_all.w.kind = LE_WAIT_NONE;
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    le_track_wait* w = &e->wait[c];
    if (w->fade_kept) e->tracks[c].fade = w->keep;
    w->w.kind = LE_WAIT_NONE;
    w->fade_kept = 0;
    w->fading = 0;
    w->alone = 0;
    atomic_store_explicit(&w->a_wait, UINT64_C(0), memory_order_relaxed);
  }
}

/* Forgets the Song section that sounded last (#1077). Audio thread, or
 * lifecycle code while the callback is stopped. */
static inline void le_song_forget(le_engine* e) {
  e->song_last = -1;
  atomic_store_explicit(&e->a_song_last, -1, memory_order_relaxed);
}

/* Wraps `pos - offset` into [0, len). Used to write captured input at the
 * latency-compensated loop position so overdubs align with what was heard. */
static inline int32_t comp_pos(int32_t pos, int32_t offset, int32_t len) {
  if (len <= 0) return pos;
  int32_t p = (pos - offset) % len;
  if (p < 0) p += len;
  return p;
}

/* Where an overdub on a track writes this frame: its segment base plus the
 * latency-compensated position inside the segment (comp_pos wraps within the
 * segment, not the whole multiple). The mixer writes there (wdub), and the
 * control thread's prefault of a punch-in shadow maps the coming second of
 * play positions through the same function (le_prefault_dub_second), so the
 * two cannot drift apart. */
static inline int32_t le_dub_write_index(int32_t seg_base, int32_t pos,
                                         int32_t offset, int32_t len) {
  return seg_base + comp_pos(pos, offset, len);
}

/* A track's active lane count, clamped to a usable range (a track always has at
 * least one lane). */
/* What the writer of a performance's images knows of posted shadow [slot]. */
static inline le_dub_saved* le_dub_saved_of(le_track* t, int32_t slot) {
  return &t->dub_saves[atomic_load_explicit(&t->a_dub_save_of[slot],
                                            memory_order_relaxed)];
}

static inline int32_t le_lanes_active(const le_track* t) {
  int32_t n = atomic_load_explicit(&t->lane_count, memory_order_acquire);
  if (n < 1) n = 1;
  if (n > LE_MAX_LANES) n = LE_MAX_LANES;
  return n;
}

/* Whether a posted lane-count change has yet to land. Control thread. */
static inline int le_lane_growth_pending(const le_engine* e) {
  return e->lane_growth_command >
         atomic_load_explicit(&((le_engine*)e)->a_commands_published,
                              memory_order_acquire);
}

/* The lanes of track [ch] whose buffers a slot needs before the track plays
 * it: the active ones, or every one while a lane count is on its way, since one
 * may be joining right now. Control thread. */
static inline int32_t le_lanes_to_prepare(const le_engine* e, int32_t ch) {
  return le_lane_growth_pending(e) ? LE_MAX_LANES
                                   : le_lanes_active(&e->tracks[ch]);
}

/* The buffer an undo layer for a settled `len`-frame loop needs: the length
 * rounded up to LE_LAYER_QUANTUM, capped at the recording cap — a 2 s loop's
 * layer costs ~2 s of floats, not the cap. `len <= 0` (not settled — a pre-arm
 * posted while the loop is still being recorded) can only be served by the full
 * cap; le_handle_retired shrinks such a slot back to size once its pass retires
 * and the real length is known. Control thread. */
static inline int32_t le_layer_slot_frames(const le_engine* e, int32_t len) {
  if (len <= 0) return e->max_loop_frames;
  const int32_t want =
      ((len + LE_LAYER_QUANTUM - 1) / LE_LAYER_QUANTUM) * LE_LAYER_QUANTUM;
  return want > e->max_loop_frames ? e->max_loop_frames : want;
}

/* FNV-1a fold of one 32-bit value, byte by byte in little-endian order so the
 * hash is endianness-independent. The primitive under every chain-fingerprint
 * fold (engine_snapshot.c's canonical le_fx_chain_fingerprint, the wet cache's
 * enqueue-snapshot fold in engine_cache.c, and — mirrored — the Dart
 * trackChainFingerprint): ONE definition, so the folds can never drift at the
 * byte level. `static inline` like the other tiny hot helpers here. */
static inline uint64_t le_fx_fp_u32(uint64_t h, uint32_t v) {
  for (int b = 0; b < 4; ++b) {
    h ^= (uint8_t)(v >> (8 * b));
    h *= 0x100000001b3ULL;
  }
  return h;
}

/* Folds one entry's channel handling into a chain fingerprint (slice 3e).
 *
 * The PRINT key needs it: the wet cache renders the entries WITH their channel
 * handling, so a change to an input choice, a placement or a level makes the
 * published render stale exactly as a param change does. Kept out of
 * le_engine_lane_fx_fingerprint, which is the Dart-divergence hash over the
 * chain the repository mirrors. */
static inline uint64_t le_fx_chan_fold(uint64_t h, const le_fx_chan* c) {
  h = le_fx_fp_u32(h, (uint32_t)c->in_mode);
  h = le_fx_fp_u32(h, (uint32_t)c->out_mode);
  h = le_fx_fp_u32(h, f32_to_bits(c->gl));
  h = le_fx_fp_u32(h, f32_to_bits(c->gr));
  h = le_fx_fp_u32(h, f32_to_bits(c->level));
  /* Where the entry sits in its rack decides where its output side applies.
   * Folded only when set, so a chain without racks keeps its key. */
  return c->rack ? le_fx_fp_u32(h, (uint32_t)c->rack) : h;
}


/* The control thread's view of a track's state: the target of a
 * posted-but-unapplied state-flip command (UNDO_TO_EMPTY / REDO_FROM_EMPTY /
 * CLEAR), or the published a_state once everything posted has been acked.
 * Ring FIFO makes this deterministic — no observation race. Shared by the
 * command producers (engine_commands.c) and the wet-cache scheduler's enqueue
 * gate (engine_cache.c), which must never diverge on this predicate. The
 * acquire pairs with the audio thread's release on the ack bump, so once the
 * counters match, the a_state store that preceded the ack is visible. */
static inline int32_t le_effective_state(le_track* t) {
  if (t->state_cmds_posted >
      atomic_load_explicit(&t->a_state_acks, memory_order_acquire)) {
    return t->pending_target;
  }
  /* Record finalization does not post a state command; its release state
   * store independently publishes the settled length and master clock. */
  return atomic_load_explicit(&t->a_state, memory_order_acquire);
}

/* A history entry of `kind` naming `slot`; `skipped` is meaningful for PEEL
 * only and zero otherwise. Same zero-filling aggregate shape as le_hist_layer.
 * Shared by the history motions (engine_commands.c) and the Session rebuild
 * (engine_session.c). */
static inline le_hist_entry le_hist_kind_entry(int32_t kind, int32_t slot,
                                               int32_t skipped) {
  le_hist_entry e = le_hist_layer(slot);
  e.kind = kind;
  e.skipped = skipped;
  return e;
}

/* Stamps every undo entry that has no seq yet, oldest first, from one
 * process-wide counter (#1707). Control thread, after every change to the
 * undo stack; le_publish_undo_depth calls it. The snapshot reads the top
 * entry's seq straight off the stack (le_track_snapshot.history_seq). */
void le_stamp_history(le_track* t);

/* Takes the [n] entries from [at] on out of [t]'s undo stack, and puts right
 * how many Peels each Peel that is left has beneath it. Defined in
 * engine_commands.c, like the next one. */
void le_undo_remove(le_track* t, int32_t at, int32_t n);
/* That second half alone, for a stack that comes with a Session. */
void le_undo_settle_peels(le_track* t);

/* What follows a change to a track's history that control makes on its own
 * (engine_memory.c gives steps up). Defined in engine_commands.c. */

/* Republishes the depths the host may read (a_undo_depth, a_peel_depth and
 * a_clear_restore). */
void le_publish_undo_depth(le_track* t);

/* Lets go of the lanes of a track that holds no take and has none to come back
 * (#595). */
void le_track_drop_recoverable_if_dead(le_track* t);

/* Ends every Bounce group that can no longer move whole (#1202). */
void le_bounce_groups_settle(le_engine* engine);

/* Why a [channel] with a loop takes no overdub: LE_ERR_REVERSED,
 * LE_ERR_TRANSFORMED (Speed, Transpose, off its span), LE_ERR_CAPACITY (a loop
 * recorded at another rate that got no buffers, SEG-288), or LE_OK. */
int32_t le_overdub_refused(le_engine* engine, int32_t channel);

/* How many LAYER entries Peel can still consume (#1164): those above the
 * highest entry that is neither LAYER nor PEEL (the whole stack when there is
 * none). */
static inline int32_t le_peel_depth(const le_track* t) {
  int32_t depth = 0;
  for (int i = t->undo_count - 1; i >= 0; --i) {
    const int32_t kind = t->undo_stack[i].kind;
    if (kind == LE_HIST_LAYER) ++depth;
    else if (kind != LE_HIST_PEEL) break;
  }
  return depth;
}

/* The equal-gain head fold every seam gets (#728): morphs head[0, F) from the
 * continuation of the sample that wraps into it, so the wrap is continuous.
 * Linear weights sum to 1, so correlated material passes at unity. Shared by
 * the finalize fold, its dub-shadow twin and the length edits' halves, which
 * take it in parts: [n] frames of it from frame [from], over buffers that
 * start there. */
static inline void le_seam_fold_part(float* head, const float* continuation,
                                     int32_t from, int32_t n, int32_t F) {
  for (int32_t i = 0; i < n; ++i) {
    const float x = (float)(from + i) / (float)F; /* 0..1 across the fade */
    head[i] = continuation[i] * (1.0f - x) + head[i] * x;
  }
}

static inline void le_seam_fold_head(float* head, const float* continuation,
                                     int32_t F) {
  le_seam_fold_part(head, continuation, 0, F, F);
}

/* One buffer's share of the content operations a take's ends get, shared by
 * the clean slot's helpers (engine_process.c) and the heard image's replay
 * (engine_heard.c), so the two cannot drift. */

/* A linear fade out over `f` frames that ends (weight 0) at position `last`,
 * modulo `len` (le_lanes_fade_out_to). */
static inline void le_plane_fade_out_to(float* b, int32_t last, int32_t len,
                                        int32_t f) {
  if (len <= 0 || f <= 0 || f > len || last < 0 || last >= len) return;
  for (int32_t i = 0; i < f; ++i) {
    int32_t p = last - i;
    if (p < 0) p += len;
    b[p] *= (float)i / (float)f;
  }
}

/* A linear fade in over `f` frames from `start`, modulo `len`, out of the
 * silence before it (the #730 taper's start). */
static inline void le_plane_fade_in_at(float* b, int32_t start, int32_t len,
                                       int32_t f) {
  if (len <= 0 || f <= 0 || f > len || start < 0 || start >= len) return;
  for (int32_t i = 0; i < f; ++i) {
    const float x = (float)i / (float)f; /* 0 .. 1 across the fade */
    int32_t in = start + i;
    if (in >= len) in -= len;
    b[in] *= x;
  }
}

/* The Sync fold's run of [run] destinations from [q] on (q + run <= f->len) on
 * one buffer [b] of [cap] frames: each gets the take frame it holds, then
 * [shadow] (NULL: none) a copy of it, then the frame played one length later on
 * top (see le_fold). Every source past the length lies past it in [b] too, so
 * the order the destinations are visited in does not matter. */
static inline void le_plane_fold(float* b, int32_t cap, float* shadow,
                                 const le_fold* f, int32_t q, int32_t run) {
  const int32_t L = f->len;
  while (run > 0) {
    /* The take frame destination q holds. */
    int64_t j = ((int64_t)q - f->src0) % L;
    if (j < 0) j += L;
    int32_t n = run;
    if (L - j < n) n = (int32_t)(L - j);
    int32_t src = q; /* past the take's end: silence, already there */
    if (j < f->kept) {
      if (f->kept - j < n) n = (int32_t)(f->kept - j);
      const int64_t i = (int64_t)f->src0 + j;
      if (i < 0) {
        if (-i < n) n = (int32_t)-i; /* inside the latency: never written */
      } else {
        src = (int32_t)(f->wrap > 0 ? i % f->wrap : i);
        if (f->wrap > 0 && f->wrap - src < n) n = f->wrap - src;
      }
    }
    /* What was played one length later. */
    const float* over = NULL;
    if (j < f->from) {
      if (f->from - j < n) n = (int32_t)(f->from - j);
    } else if (j < f->extra || j < f->seam) {
      const int32_t end = f->extra > 0 ? f->extra : f->seam;
      if (end - j < n) n = (int32_t)(end - j);
      over = b + f->src0 + L + j;
    }
    if (src != q && cap - src >= n) {
      memmove(b + q, b + src, (size_t)n * sizeof(float));
    }
    if (over != NULL) {
      for (int32_t i = 0; i < n && j + i < f->seam; ++i) {
        const float x = (float)(j + i) / (float)f->seam;
        b[q + i] = over[i] * (1.0f - x) + b[q + i] * x;
      }
    }
    if (shadow != NULL) memcpy(shadow + q, b + q, (size_t)n * sizeof(float));
    if (over != NULL && f->extra > 0) {
      for (int32_t i = 0; i < n; ++i) {
        const int32_t in = (int32_t)j + i - f->from;
        const int32_t out = f->extra - 1 - ((int32_t)j + i);
        float g = in < f->fade ? (float)in / (float)f->fade : 1.0f;
        if (!f->on && out < f->fade) g *= (float)out / (float)f->fade;
        b[q + i] += over[i] * g;
      }
    }
    q = q + n == L ? 0 : q + n;
    run -= n;
  }
}

/* Copies `k` <= `len` frames from `from` on, modulo `len`, from `src` to the
 * same places in `dst` (le_dub_copy). */
static inline void le_plane_copy_wrapped(float* dst, const float* src,
                                         int32_t from, int32_t k,
                                         int32_t len) {
  if (len <= 0 || from < 0 || from >= len || k <= 0) return;
  if (k > len) k = len;
  const int32_t n = k < len - from ? k : len - from;
  memcpy(dst + from, src + from, (size_t)n * sizeof(float));
  memcpy(dst, src, (size_t)(k - n) * sizeof(float));
}

/* Whether a recalled track of `len` frames fits a Session's `base`: a whole
 * multiple, or exactly half of it (a Sync division, #1168; SEG-200 dropped
 * the quarter). The commit then checks the mode's own span rule. */
static inline int le_session_length_fits(int32_t base, int32_t len) {
  if (base <= 0 || len <= 0) return 0;
  return len % base == 0 || (int64_t)len * 2 == base;
}

/* What a length edit or its Undo/Redo (#1168) makes of one track: the new
 * length, its multiple or Sync division, `reclock` (the new master when the
 * rig re-clocks, else 0) and the beat count the re-clocked grid keeps. */
typedef struct {
  int32_t len, multiple, divisor, reclock, beats;
} le_length_fit;

/* The re-clock beat rule (#1212 review M2; owner decision 2026-10-06), the
 * only place it lives: a track that is the rig's only content re-clocks the
 * master to its new length `len` and keeps the tempo, so a grid of `beats`
 * beats over `base` frames must come out a whole beat count over `len`
 * (within a frame per beat, the odd length's half frame). Returns the kept
 * beat count, or 0 when a fraction of a beat would remain: that edit is
 * refused as incompatible. A 1-bar loop in 4/4 halves to 2 beats and a 3-bar
 * loop to 6 beats; a 1-beat loop cannot halve. */
static inline int32_t le_reclock_whole_beats(int32_t base, int32_t beats,
                                             int32_t len) {
  const int64_t span = (int64_t)beats * len; /* beats * base frames */
  const int64_t kept = (span + base / 2) / base;
  const int64_t off = kept * base - span;
  if (kept < 1 || kept > INT32_MAX / 15 || (off < 0 ? -off : off) > beats) {
    return 0;
  }
  return (int32_t)kept;
}

/* A track's take as le_timing_fits reads it: its length (0: no take), the
 * loop it was recorded on, and the lap of that loop its first lap plays on
 * (le_track_anchor). */
typedef struct {
  int32_t len, lap, anchor;
} le_timing_take;

/* The laps [t] starts after the timing take [p], within [t]'s own length.
 * They are what keeps the two lined up when [p] becomes the shared loop. */
static inline int32_t le_timing_offset(const le_timing_take* p,
                                       const le_timing_take* t) {
  const int32_t k = t->lap > 0 ? t->len / t->lap : 0;
  if (k <= 1) return 0;
  return ((t->anchor - p->anchor) % k + k) % k;
}

/* Whether the take on [ch] can be Sync's or Band's timing track as the rig
 * is:
 *   - every other take is 1/2, 1, 2 or 4 times it, and starts a whole number
 *     of its lengths after it, so they line up as they were played;
 *   - the shared loop's `beats` come out whole over it, so the tempo stays,
 *     and whole bars (of `bar` beats) stay whole, as following a tempo needs.
 * *out is the beats the new loop holds, 0 without a grid. Shared by the
 * control gate and the callback. */
static inline int le_timing_fits(int32_t mode, int32_t ch,
                                 const le_timing_take* takes, int32_t count,
                                 int32_t beats, int32_t bar, int32_t* out) {
  const le_timing_take* p = &takes[ch];
  *out = 0;
  if (p->len <= 0 || p->lap <= 0) return 0;
  const int32_t laps = p->len > p->lap ? p->len / p->lap : 1;
  for (int32_t c = 0; c < count; ++c) {
    const le_timing_take* t = &takes[c];
    if (!le_mode_take_fits(mode, p->len, p->lap, t->len, t->lap) ||
        le_timing_offset(p, t) % laps != 0) {
      return 0;
    }
  }
  if (beats <= 0) return 1;
  *out = le_reclock_whole_beats(p->lap, beats, p->len);
  if (bar > 0 && beats % bar == 0 && *out % bar != 0) return 0;
  return *out > 0;
}

/* The one verdict for a new length `len`, shared by control admission (its
 * effective view) and the callback recheck (the applied rig), so the two can
 * only disagree when the rig changed in between. `others`: another track holds
 * or is capturing content; `primary`: this track is the crowned primary.
 * Free/Song spans are independent. With no other content the master follows
 * the track, keeping the tempo, under le_reclock_whole_beats (`beats` is the
 * grid's beat count, 0 for none). A crowned Sync/Band primary with
 * dependents is refused (a Double would end Sync quantization, a half would
 * re-clock every dependent); any other track must fit the mode's span rule
 * against the unchanged base. `lap` is the loop length the take was recorded
 * on (le_track_lap): while the song plays at another tempo it is not `base`,
 * and the edit is refused until the tempo returns (SEG-209). [retempo]
 * (SEG-226): a snapped close's entry keeps the beat count and lets the
 * tempo follow `len`, so the whole-beat rule does not apply to it. */
static inline int32_t le_length_fit_check(int32_t mode, int32_t base,
                                          int32_t lap, int32_t beats,
                                          int retempo, int others,
                                          int primary, int32_t len,
                                          int32_t cap, le_length_fit* out) {
  out->len = len;
  out->multiple = 1;
  out->divisor = 0;
  out->reclock = 0;
  out->beats = 0;
  if (len <= 0) return LE_ERR_INVALID;
  if (len > cap) return LE_ERR_CAPACITY;
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return LE_OK;
  if (lap != base) return LE_ERR_MODE_MISMATCH;
  if (!others) {
    out->reclock = len;
    if (retempo) {
      out->beats = beats; /* the count stays; the tempo follows len */
    } else if (beats > 0 && base > 0) {
      out->beats = le_reclock_whole_beats(base, beats, len);
      if (out->beats == 0) return LE_ERR_MODE_MISMATCH;
    }
    return LE_OK;
  }
  if (base <= 0) return LE_ERR_NOT_READY;
  if (primary && (mode == LE_LOOPER_MODE_SYNC || mode == LE_LOOPER_MODE_BAND)) {
    return LE_ERR_MODE_MISMATCH;
  }
  if (!le_mode_span_fits(mode, base, len)) return LE_ERR_MODE_MISMATCH;
  if (len >= base) {
    out->multiple = len / base;
  } else {
    out->divisor = base / len;
  }
  return LE_OK;
}

/* The control thread's view of a track's read direction (#1162): the
 * direction the posted-but-unapplied REVERSE commands predict, or the
 * published a_reversed once the callback has processed every one of them.
 * Used by the Record guard (a punch-in on a reversed track is refused) and
 * by toggle admission; the callback remains the authority and a refused
 * toggle corrects the view the moment it is processed (posted == applied). */
static inline int le_effective_reversed(le_track* t) {
  if (t->reverse_posted >
      atomic_load_explicit(&t->a_reverse_applied, memory_order_acquire)) {
    return t->reverse_pending;
  }
  return atomic_load_explicit(&t->a_reversed, memory_order_acquire) != 0;
}

/* The control thread's view of whether track [t] plays transposed (#1179
 * Part 3a): the stored pitch and the global bypass the posted-but-unapplied
 * TRANSPOSE / BYPASS commands predict, or the published ones once all are
 * processed. The Record guard refuses a punch-in while it holds. */
static inline int le_effective_transposed(le_engine* e, le_track* t) {
  const int32_t st =
      t->transpose_posted >
              atomic_load_explicit(&t->a_transpose_applied, memory_order_acquire)
          ? t->transpose_pending
          : atomic_load_explicit(&t->a_transpose_st, memory_order_acquire);
  const int bypass =
      e->bypass_posted >
              atomic_load_explicit(&e->a_bypass_applied, memory_order_acquire)
          ? e->bypass_pending
          : atomic_load_explicit(&e->a_transpose_bypass, memory_order_acquire);
  return st != 0 && !bypass;
}

/* The control thread's view of the global Speed (#1179), as for direction
 * above: whether the factor the posted-but-unapplied SET_SPEED commands
 * predict, or the published one once all are processed, is 1x. The Record
 * guard refuses a capture while it is not. */
static inline int le_effective_speed_one(le_engine* e) {
  if (e->speed_posted >
      atomic_load_explicit(&e->a_speed_applied, memory_order_acquire)) {
    return e->speed_pending_one;
  }
  return atomic_load_explicit(&e->a_speed_ratio, memory_order_acquire) ==
         le_speed_pack(1, 1);
}

/* Points [t]'s lanes at pool slot [slot], lane 0 LAST, with release: a
 * callback that observes the new slot there (the acquire load of lane 0's
 * a_live in mix_tracks_frame, the capture's application boundary, #1143) also
 * observes the perf.slot_image entry the caller stored for it AND the lanes
 * 1..n stores above, so no lane can still mix the old slot in the frame lane
 * 0's fact names. A lane k may still mix the new slot up to one frame BEFORE
 * that fact (its own relaxed load runs after lane 0's in the same frame); the
 * fact is exact for lane 0, which is all today's lane-0 renderer consumes. */
static inline void le_lanes_point(le_track* t, int32_t slot) {
  const int32_t lanes = le_lanes_active(t);
  /* The inactive lanes that hold nothing follow too (SEG-96): one may be
   * joining, its lane count posted and not applied yet, and must land on this
   * image. The callback reads no inactive lane's a_live. */
  for (int32_t l = LE_MAX_LANES - 1; l >= 0; --l) {
    if (l >= lanes && atomic_load_explicit(&t->lanes[l].a_recoverable,
                                           memory_order_acquire)) {
      continue;
    }
    atomic_store_explicit(&t->lanes[l].a_live, slot, memory_order_release);
  }
}

/* Publishes pool slot [slot] as every active lane's live buffer AND bumps the
 * track's content revision in the same motion — the STRUCTURAL half of the
 * a_audio_rev bump-site table (engine_private.h): every control-side history
 * operation that re-points a_live (undo/redo swaps, redo-from-empty,
 * clear-restore, layered session finalize) MUST go through this helper, so
 * the [R1] bump can never be forgotten when the next history feature copies
 * the swap. Control thread only (a_live's sole writer). */
static inline void le_track_publish_live(le_track* t, int32_t slot,
                                         int reuse_key) {
  /* The outgoing content keeps its key on its slot (#1179, a_src_key). */
  const int32_t old = atomic_load_explicit(&t->lanes[0].a_live,
                                           memory_order_relaxed);
  if (old >= 0 && old < LE_POOL_SLOTS && old != slot) {
    atomic_store_explicit(
        &t->a_slot_key[old],
        atomic_load_explicit(&t->a_src_key, memory_order_acquire),
        memory_order_relaxed);
  }
  uint32_t key = 0u;
  if (reuse_key && slot >= 0 && slot < LE_POOL_SLOTS) {
    /* The same slot again (a cleared or undone take coming back) still holds
     * what a_src_key names. */
    key = old == slot
              ? atomic_load_explicit(&t->a_src_key, memory_order_acquire)
              : atomic_load_explicit(&t->a_slot_key[slot],
                                     memory_order_relaxed);
  }
  le_lanes_point(t, slot);
  le_audio_rev_bump_keyed(t, key); /* [R1] a_live now names other audio */
}

/* ---- when a pool slot may be freed (SEG-300, engine_memory.h) ----
 *
 * The callback reads a_live as it goes, so a slot that control has just taken
 * from it can still be in use until the block that runs now ends. Control draws
 * a ticket after it has taken the slot; le_block_over says whether a block that
 * began after that has ended. Control thread. */
static inline uint64_t le_block_ticket(le_engine* e) {
  return atomic_fetch_add_explicit(&e->a_block_ticket, 1u,
                                   memory_order_release) + 1u;
}

static inline int le_block_over(le_engine* e, uint64_t ticket) {
  return atomic_load_explicit(&e->a_block_ticket_done, memory_order_acquire) >=
         ticket;
}

/* Notes that the callback has just lost pool slot [slot] of [ch]: it played it
 * and plays another one now, or it handed the slot back filled. */
static inline void le_slot_released(le_engine* e, int32_t ch, int32_t slot) {
  if (slot < 0 || slot >= LE_POOL_SLOTS) return;
  e->slot_ticket[ch][slot] = le_block_ticket(e);
}

/* Publishes [slot] live with its staged image identity (#1143): `id` is the
 * perf.slot_image entry the callback will log when it first mixes the slot —
 * a nonzero staged id from le_stage_source_image, or 0 for a slot whose PCM
 * has no file in this capture (a session import), which the
 * callback logs as 323/0 so the stem fails truthfully.
 * Every control-side a_live publisher goes through here, so a stale entry
 * can never be read for a slot that was published without one. */
static inline void le_publish_live_image(le_engine* e, le_track* t, int32_t slot,
                                         uint32_t id, int reuse_key) {
  const int32_t old = load_i32(&t->lanes[0].a_live);
  atomic_store_explicit(&e->perf.slot_image[t - e->tracks][slot], id,
                        memory_order_relaxed);
  t->image_cover = 0;
  le_track_publish_live(t, slot, reuse_key);
  /* The block that runs now may still play the old one. */
  if (old != slot) le_slot_released(e, (int32_t)(t - e->tracks), old);
}

/* Drops every staged image identity of [channel] (#1143). Called by every
 * control path that writes PCM into a pool slot outside the overdub write
 * path (session import, the fresh-capture zero/regrow): the slot's content
 * no longer matches the image an earlier admission staged for it, and the
 * callback must not log that image when the slot next becomes live. */
static inline void le_forget_slot_images(le_engine* e, int32_t channel) {
  for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
    atomic_store_explicit(&e->perf.slot_image[channel][s], 0u,
                          memory_order_relaxed);
  }
}

/* Whether `ch` is a usable track index. Defined in engine.c. */
int valid_channel(le_engine* e, int32_t ch);

/* Publishes a recorded length onto every active lane of a track (all lanes share
 * the one transport, so they share the length). Defined in engine.c. */
void le_track_set_len(le_track* t, int32_t len);

/* Lowest set bit of `mask` as a channel index, or -1 when no bit is set.
 * Collapses a legacy track input bitmask into lane 0's single input channel.
 * Defined in engine.c. */
int32_t le_mask_to_channel(uint32_t mask);

/* The lane's PRE-PREFIX chain fingerprint (slice 3e): the canonical
 * le_fx_chain_fingerprint fold over entries [0, a_fx_pre_count) only.
 *
 * This is the wet cache's key term, because the cache renders exactly the Pre
 * prefix — the printed part of the take. Keying on the prefix rather than the
 * whole chain is what lets a Post edit leave the print standing: a Post entry
 * is downstream of the player and never enters the render, so changing one
 * cannot make the render stale. le_engine_lane_fx_fingerprint still folds the
 * WHOLE chain and stays the Dart-divergence hash. */
uint64_t le_lane_pre_fx_fingerprint(le_engine* engine, int32_t channel,
                                    int32_t lane);

/* Whether track [channel]'s Pre run can be rendered at all: every active part
 * must carry a wholly-Pre chain (slice 3e). See engine_snapshot.c. */
int le_track_pre_printable(le_engine* engine, int32_t channel);

/* The whole-track print's key: the track's Pre run plus every per-part fact
 * inside the combined material it is rendered over. See engine_snapshot.c. */
uint64_t le_track_pre_fingerprint(le_engine* engine, int32_t channel);

/* Posts a command into the engine's SPSC ring (control thread). Returns LE_OK,
 * LE_ERR_NOT_RUNNING (not configured), or LE_ERR_INVALID (null / ring full).
 * le_push builds a generic { arg_i, arg_f } command; le_push_cmd posts a
 * prebuilt typed command (the addressed/packed families fill a named union arm).
 * Both defined in engine.c. */
int32_t le_push(le_engine* engine, int32_t code, int32_t arg_i, float arg_f);
int le_mix_valid(const le_engine* engine, const le_mix_settings* settings);
int le_image_valid(const le_engine* engine, int32_t channel,
                   const le_record_image* image);
int32_t le_push_cmd(le_engine* engine, le_command cmd);

/* 1 when the callback has applied and published every command posted so far.
 * le_engine_commands_settled also counts an Undo still to be posted. */
int le_commands_applied(const le_engine* engine);

/* Logs [cmd] from the control thread at the current capture frame, onto
 * perf.log_ctrl_ring (engine_commands.c); a no-op when not armed. */
void le_plog_push_ctrl(le_engine* engine, le_command cmd);

/* Backing player (#1200, engine_backing.c): frees every engine-owned backing
 * buffer with the callback stopped, except, when [keep_loaded] is set, the
 * loaded and staged ones (a retained reopen). Resets the voices to Stopped at
 * 0 and republishes the state. Control thread, audio thread NOT running. */
void le_backing_release(le_engine* engine, int keep_loaded);

/* The decoder's offline converter (engine_decode.c, #1200 Part 2): one
 * channel, strided input and output; out_frames must be
 * le_resample_frames(in_frames, in_rate, out_rate) = floor(in_frames *
 * out_rate / in_rate); equal rates copy exactly; out_rate * 2 < in_rate is
 * refused (halve first). LE_OK, LE_ERR_INVALID (bad arguments, or more than
 * 8192 rational phases), LE_ERR_CAPACITY. Control or worker thread. */
int64_t le_resample_frames(int64_t in_frames, int32_t in_rate,
                           int32_t out_rate);
int32_t le_resample_offline(const float* in, int32_t in_stride,
                            int32_t in_frames, int32_t in_rate, float* out,
                            int32_t out_stride, int32_t out_frames,
                            int32_t out_rate);
/* One row of that converter: the weights of the 2 * [half] inputs around an
 * output that sits [frac] of the way from input half - 1 of them to the next
 * (0..1), band-limited to [r] (0..1] of the input rate and summing to 1. An
 * image kept at its own rate is read through the same ones
 * (engine_own_rate.c). */
void le_resample_row(double r, int32_t half, double frac, float* row);
#ifdef LE_NATIVE_TESTS
/* Overrides the MemAvailable reading (engine_memory.c; bytes, -1 = unknown). */
extern int64_t (*le_test_mem_available_hook)(void);
/* Called by le_engine_hold_read once a block is copied (SEG-300). */
extern void (*le_test_hold_copied_hook)(le_engine* e);
extern void (*le_test_hold_found_hook)(le_engine* e);
/* Overrides the decoder's I/O work budget (bytes read plus seeks) when
 * positive, so a test can prove the bound exists. */
extern int64_t le_test_decode_budget;
#endif

/* Library audition voice (#1178, engine_audition.c): frees every
 * engine-owned audition buffer with the callback stopped and silences the
 * voice. Control thread, audio thread NOT running (configure, reopen,
 * destroy). */
void le_audition_release(le_engine* engine);

void le_arms_collect(le_engine* engine);

/* One bounded timing read. refresh_cache is only true for full snapshots. */
le_record_timing_readback le_record_timing_read(le_engine* engine,
                                               int refresh_cache);
int le_record_timing_valid(const le_record_timing_settings* settings);
#ifdef LE_NATIVE_TESTS
/* Deterministic test instrumentation: 1 odd, 2 partial write, 3 copied read,
 * 4 image FX preparation. No hook exists in production builds. */
/* Fade: 1 odd publication, 2 snapshot copy, 3 Clear mailbox copy,
 * 4 Restore posted before control live-slot publication, 5 selected PCM. */
extern void (*le_test_fade_hook)(le_engine*, int);
/* 1: Stop intent read the cohort, before its command is posted. */
extern void (*le_test_stop_record_hook)(le_engine*, int);
extern void (*le_test_record_timing_hook)(le_engine*, int);
/* 1: Click mode/result applied, before command publication. */
extern void (*le_test_click_mode_hook)(le_engine*, int);
extern void (*le_test_record_start_hook)(le_engine*, int);
/* 1: le_engine_peel drained events, before it reads a_layer_in_flight (the
 * window a late retire can land in). */
extern void (*le_test_peel_hook)(le_engine*, int);
/* Every dispatch of le_midi_ports_drain, in order (#1228): `kind` is an
 * le_midi_dispatch_kind; `ev` is the event for LE_MIDI_DISPATCH_EVENT and
 * NULL otherwise. */
extern void (*le_test_midi_dispatch_hook)(le_engine*, int port, int kind,
                                          const le_midi_port_event* ev);
#endif


/* Resets a lane to defaults (routing / volume / mute / effects / metering),
 * clearing DSP state and freeing octaver buffers. Control-thread lifecycle helper
 * defined in engine.c, also called by le_engine_set_lane_count in
 * engine_commands.c. (The per-input monitor's single-chain reset lives in
 * engine.c as le_monitor_input_reset.) */
void le_lane_reset(le_lane* ln, int32_t input_channel);

/* The settings half of le_lane_reset: routing, live mix, mute, effects and
 * cache bookkeeping back to defaults, material (buffers, a_live/a_len/
 * a_recoverable, source image) untouched. Defined in engine.c. */
void le_lane_reset_settings(le_lane* ln, int32_t input_channel);

/* Retained reopen (#1140), control-side half — defined in engine_commands.c.
 * With the device closed and the workers joined, files every completed
 * overdub pass the audio thread handed off (events still in the ring, then the
 * layers in flight le_engine_reopen_layer names — oldest first) as committed
 * undo layers, completes an applied Clear's restore point, and drops the posted
 * shadows and queued undo taps. Tracks in `drop_mask` (bit t = track t) are
 * about to be dropped whole and are skipped. Runs BEFORE
 * le_engine_reopen_settle. */
void le_engine_reopen_file_retired(le_engine* engine, uint32_t drop_mask);

/* Finishes the fold a Clear or an Undo stopped on channel [ch] (SEG-267,
 * le_track.held_fold), on the control thread once that command is acknowledged
 * and while the track is EMPTY, if the take it moved lives in [slot]. Returns
 * the slot that now holds the take alone, the undo layer beneath what was
 * played past its length (SEG-276), or -1 when there is none. */
int32_t le_fold_finish_held(le_engine* e, int32_t ch, int32_t slot);

/* The part of le_engine_reopen_file_retired that needs the undo layers' maps
 * (defined in engine_process.c). Whether channel [ch] has a layer to file, the
 * oldest in flight: it is whole then, in dub_retire_slot. A pass that was still
 * going on is not a layer, nor is one that had ended with its layer still to
 * be filled, unless a newer pass had begun: le_engine_reopen_settle takes the
 * latest such pass back. Device closed. */
int le_engine_reopen_layer(le_engine* e, int32_t ch);

/* Handles every event the audio thread has queued (SEG-50), for a capture
 * about to stop its drain: a pass that retired since the last poll is copied
 * while the drain can still write it. `replenish` as le_handle_event takes
 * it: 0 when the command ring is about to be re-initialised. */
void le_perf_stage_queued(le_engine* engine, int replenish);

/* The same for a capture that a reconfigure ends, before the pools are freed:
 * the queued retires, then what each track plays, since the disarm snapshot
 * is taken only after the material is gone. Workers joined, device closed. */
void le_perf_stage_ending(le_engine* engine);

/* Notes what every track plays as the capture ends (le_track.a_cut), for a
 * callback that will not run again. Device closed (engine_process.c). */
void le_perf_cut_ended(le_engine* engine);

/* Waits for the files of the take that was disarmed, and frees what it was
 * captured with. Nothing to do without one. The poll calls it once they are
 * written (le_engine_drain_events). */
void le_perf_finish(le_engine* engine);

/* Retained reopen (#1140), audio-side half — defined in engine_process.c.
 * Reverts a partial overdub pass to its pre-pass image, drops a take still
 * capturing (first recording, seam crossfade or trailing fold) and every
 * track in `drop_mask` (a state command the audio thread never applied),
 * parks every other content track STOPPED at the loop head, freezes the Fade
 * envelopes and republishes the per-track atomics. A drop that empties the
 * whole rig resets the master, as a clear does. Runs after
 * le_engine_reopen_file_retired and before le_engine_reset_runtime
 * re-initialises the rings. */
void le_engine_reopen_settle(le_engine* engine, uint32_t drop_mask);

/* le_lane_ensure_slot outcomes. Both successes are non-zero, so the plain
 * `if (!le_lane_ensure_slot(...))` failure check reads as it always did. */
enum {
  LE_SLOT_FAILED = 0, /* allocation failed; the slot is left unallocated */
  LE_SLOT_REUSED = 1, /* the existing buffer was big enough; content is stale */
  LE_SLOT_FRESH = 2   /* a new buffer: all zeros, and no page touched yet */
};

/* Ensures lane [ln]'s pool slot [slot] holds a buffer of >= [frames] frames
 * (control thread only; the caller guarantees the audio thread is not reading
 * the slot's CONTENT — an EMPTY track's live slot, or a slot outside
 * live/stacks/outstanding). Growth replaces the buffer with a fresh, untouched
 * le_rt_alloc mapping; no content survives a regrow by design — snapshots are
 * always written whole before use. A caller that needs the slot cleared
 * clears only a REUSED one: a FRESH one already reads zeros, and clearing it
 * would make every page of a cap-sized buffer resident (#906). Nothing here
 * prefaults: the audio thread may write the slot only after
 * le_track_prefault_capture or a shadow post has. Defined in engine.c. */
int le_lane_ensure_slot(le_engine* e, le_lane* ln, int32_t slot,
                        int32_t frames);

/* Faults in the first LE_PREFAULT_HEAD_SECONDS of pool slot [slot]
 * (engine_prefault.h): what a take can write before the background
 * prefaulter takes over. Control thread; cheap when already present. */
void le_lane_prefault_head(le_lane* ln, int32_t slot, int32_t sample_rate);

/* Frees the lane's standby shadow (engine_private.h). The caller first drops
 * any prefaulter job on it (le_prefault_forget) unless the prefaulter is
 * already cleared or shut down. Control thread. */
void le_lane_release_standby(le_engine* e, le_lane_spares* sp);

/* Frees the lane's untouched zero spare (engine_private.h). Control thread. */
void le_lane_release_zero_spare(le_engine* e, le_lane_spares* sp);

/* The spares of lane [ln] of [e] (le_engine.spares). */
static inline le_lane_spares* le_lane_spares_of(le_engine* e, const le_lane* ln) {
  const size_t t = (size_t)((const char*)ln - (const char*)e->tracks) /
                   sizeof(le_track);
  const size_t l = (size_t)(ln - e->tracks[t].lanes);
  return &e->spares[t][l];
}

/* A zeroed buffer as long as the longest take for lane [ln]: its zero spare
 * when there is one, else a fresh mapping, of which no page is in memory yet.
 * NULL on failure. Control thread. Defined in engine_commands.c. */
float* le_lane_take_zeroed_cap(le_engine* e, le_lane* ln);

/* Frees [buf], a pool buffer the callback may still name (it can be inside a
 * block that loaded it), once a block that began after the next drain has ended
 * (le_block_over): by then every block that could have loaded [buf] has too. No
 * command has to follow. A take start replacing an EMPTY track's live
 * slot uses this, so the munmap neither runs on the press nor can unmap a
 * buffer an unfenced callback emptying is still reading (#1146's residual).
 * Control thread. */
void le_retire_buffer(le_engine* e, float* buf);

/* Frees the retired buffers that no block can name any more, or all of them with
 * [all] (the device closed). Drain cadence. */
void le_collect_retired(le_engine* e, int all);

/* Shrinks an over-allocated slot to `frames`, PRESERVING the leading `frames`
 * samples — the counterpart to le_lane_ensure_slot's grow-by-replace, for the
 * one case that must keep its content: a retired undo layer whose slot was
 * pre-armed at the recording cap because the loop length was not yet known.
 * Control thread only, and only for a slot the audio thread no longer holds
 * (never the live slot). No-op when the slot is unallocated or already at or
 * below `frames`; a failed allocation keeps the oversized buffer. Defined in
 * engine.c. */
void le_lane_shrink_slot(le_engine* e, le_lane* ln, int32_t slot,
                         int32_t frames);

/* Frees a lane audio buffer (a pool slot, a standby, a spare) that the
 * callback can no longer reach: drops its prefault jobs first, waiting out a
 * chunk in flight (le_prefault_forget), so the background prefaulter never
 * faults, and locks, whatever is mapped at that address next. Every such
 * free goes through here; a buffer the callback may still hold is retired
 * instead (le_retire_buffer). NULL-safe. */
void le_free_audio_buffer(le_engine* e, float* buf);

/* Drains the audio->control event ring (retired per-pass undo layers) into the
 * per-track undo stacks, replenishes shadow-slot spares, pre-arms the
 * first-wrap shadow for a RECORDING track bound to continue into overdub
 * (le_capture_may_overdub — deferred-arm captures get their slot ONLY from
 * this poll, so the per-block snapshot cadence during capture is load-bearing,
 * not an optimization target), and applies any undo taps that were queued
 * while a layer was in flight. Control thread only; called at the top of
 * le_engine_get_snapshot and of the transport entry points. Defined in
 * engine_commands.c. */
void le_engine_drain_events(le_engine* engine);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_CORE_H */
