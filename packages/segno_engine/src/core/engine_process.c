/*
 * engine_process.c — THE AUDIO-THREAD TU.
 *
 * Everything the device callback runs lives here and nowhere else: the real-time
 * contract holds for this whole file — no malloc/free, no locks, no syscalls, no
 * unbounded loops. le_engine_process is the block processor the miniaudio
 * data callback pumps; it drains the SPSC command ring (apply_command), advances
 * the transport state machine (the finalize_* / handle_* helpers), records /
 * overdubs / mixes, runs the per-lane effect chains (fx_apply_chain), resolves the
 * loopback latency harness, and publishes metering + visualization atomics.
 *
 * Split verbatim out of engine.c (S1) behind the unchanged ABI. The transport
 * handlers live here rather than in a separate engine_transport.c because they run
 * ON the audio thread (invoked only by apply_command and le_engine_process); the
 * control-thread record/undo entry points (le_engine_record etc.) are in
 * engine_commands.c. Shared low-level helpers (valid_channel, le_track_set_len,
 * comp_pos, le_lanes_active) come from engine_core.h; the chain runner from
 * engine_fx.h.
 */
/* #1718: this unit's audio-callback functions go to the hot section (engine_hot.h). */
#define LE_AUDIO_TU 1

#include <math.h>
#include <stdint.h>
#include <string.h>

#include "engine_analysis.h"
#include "engine_chords.h"   /* the chords Auto sings on (SEG-85) */
#include "audio_ring.h"      /* le_audio_ring_push_frame (performance capture) */
#include "engine_core.h"     /* valid_channel, le_track_set_len, le_mask_to_channel */
#include "engine_fx.h"       /* fx_apply_chain, le_fx_entry_reset */
#include "engine_heard.h"    /* the heard image (#1713) */
#include "engine_own_ahead.h" /* le_own_ahead_block */
#include "engine_own_copy.h" /* le_own_copy_block */
#include "engine_own_rate.h" /* images at a rate of their own (SEG-288) */
#include "engine_live.h"     /* the live input through a track (SEG-125) */
#include "engine_hot.h"      /* LE_AUDIO_HOT_AT (#1718) */
#include "engine_prof.h"     /* LE_PROF_MARK, measuring builds only (#1914) */
#include "engine_instruments.h" /* le_instruments_block / _cut (#1197) */
#include "engine_internal.h" /* le_engine_process prototype */
#include "engine_workers.h"  /* le_fx_jobs_run (#1515) */
#include "engine_private.h"   /* le_engine + the published atomics */
#include "engine_take.h"      /* le_take_cap (SEG-300) */
#include "engine_clock_send.h" /* le_clock_send_begin/_end (#1228 Part 6) */
#include "le_clock_follow.h" /* the MIDI clock follower (#1228 Part 2) */
#include "lockfree_ring.h"   /* le_command, le_ring_pop, le_ring_push */
#include "loop_clock.h"      /* le_loop_clock_* */
#include "segno_engine_api.h"
#include "perf_log_ring.h" /* le_perf_log_ring_push, le_perf_log_code (perf event log) */
#include "tempo_grid.h"    /* le_grid_* (pure tempo/bar/subdivision math) */

/* #1713: engine_mix_heard.c includes this file with LE_MIX_HEARD_TU defined
 * to compile the mixer a second time, as mix_tracks_frame_heard, with its
 * heard-image code (the #ifdef LE_MIX_HEARD_TU blocks). This translation
 * unit's own mixer, mix_tracks_frame, has none, and every helper it inlines
 * keeps its one caller here, so the plain mixer compiles as it did before
 * the heard image. That copy defines none of this file's external
 * functions. Nor do the ones of engine_mix_jobs.c (#1729), engine_mix_own.c
 * and engine_mix_own_jobs.c (LE_MIX_OWN_TU, SEG-288). */

/* #1718: LE_AUDIO_TU came before every include, so the pins took. */
#if defined(__ELF__) && (defined(__GNUC__) || defined(__clang__)) && \
    !defined(LE_AUDIO_HOT_PINNED)
#error "define LE_AUDIO_TU before the first include (engine_hot.h)"
#endif

/* The loopback-latency-harness and auto-record tuning constants (LE_LATENCY_* /
 * LE_AUTO_RECORD_THRESHOLD) live in engine_core.h — shared with le_engine_configure
 * (engine.c), which sizes the latency capture buffer from LE_LATENCY_CAPTURE_DIV. */

/* ---- command handlers (audio thread) ---- */

/* Defined with the per-pass capture machinery below; every path that moves a
 * track into OVERDUBBING calls it so the layer capture is armed. */
static void le_dub_session_start(le_engine* e, le_track* t);

/* Defined below; handle_record's count-in cancel-race grace window (code-
 * review fix) reuses this full "return a track to EMPTY, and if the whole
 * rig is now empty, reset the master/grid too" reset rather than hand-
 * rolling a partial one. */
static void handle_clear(le_engine* e, int32_t ch, int freeze, uint64_t frame);
static void le_primary_reconcile(le_engine* e);
static void sync_grid_to_loop(le_engine* e, int32_t len);
static void apply_undo_to_empty(le_engine* e, int32_t ch, uint64_t frame);
static void le_speed_reset_if_empty(le_engine* e, uint64_t frame);
static void le_restore_multiple_or_divisor(le_track* t, int32_t base,
                                           int32_t len);

/* Performance event log (part 3, docs/formats/performance-event-log-format.md):
 * pushes one entry into perf.log_ring, tagged with `frame` — the capture
 * frame it occurred at, same epoch as a_perf_frames/the PCM taps below. No-op
 * when not armed; a full ring drops the entry and bumps a dedicated overrun
 * atomic (tracked apart from a_perf_overruns, the PCM-tap counter — a dropped
 * log entry and a dropped audio sample are different failure modes). RT-safe:
 * no allocation, no blocking, mirrors the audio-tap discipline below. */
#ifndef LE_MIX_HEARD_TU
void le_plog_push(le_engine* e, uint64_t frame, le_command cmd) {
  if (!e->perf.armed) return;
  le_perf_log_entry entry = {.frame = frame};
  if (!le_log_extract(&cmd, &entry.cmd)) return;
  /* take and evt both start with the channel. */
  if (cmd.code == LE_PLOG_RECORD_END || cmd.code == LE_PLOG_LAYER_RETIRED) {
    atomic_fetch_add_explicit(&e->perf.a_results[cmd.take.channel], 1u,
                              memory_order_release);
  }
  if (!le_perf_log_ring_push(&e->perf.log_ring, entry)) {
    atomic_fetch_add_explicit(&e->a_perf_log_overruns, 1u,
                              memory_order_relaxed);
  }
}
#endif /* LE_MIX_HEARD_TU */

/* Start and stop waits (SEG-201, engine_track_wait.inc). */
static void le_wait_drop(le_engine* e, int32_t ch);
static void le_waits_drop_all(le_engine* e);
static void le_start_waits_drop(le_engine* e);
static void le_stop_all_drop(le_engine* e);

/* The level [t]'s own Fade rests at: while a stop fades the track out, the
 * one that comes back after it. */
static float le_fade_own(const le_engine* e, const le_track* t) {
  const le_track_wait* w = &e->wait[t - e->tracks];
  return w->fade_kept ? w->keep.target : (float)t->fade.amount;
}

/* Whether any track is capturing (a take or an overdub pass). */
static int le_any_capturing(le_engine* e) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    const int32_t st = load_i32(&e->tracks[c].a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) return 1;
  }
  return 0;
}

static void le_reset_track_playback(le_track* t) {
  t->head.origin = 0.0;
  t->turn_left = 0; /* a parked origin has no old head to mix (#1162) */
  t->once_ended = 0;
  t->once_current_pass = 0;
  t->once_lag = 0.0;
  t->sounding_frames = 0;
}

/* A track's UNBOUNDED song position (#1179, E1) and its own read length:
 * song frames since the track's start — every shared-clock lap since
 * start_iter plus the clock position, or the private Free/Song clock's laps
 * plus its position. The read head's modulo folds it into a multiple's
 * segment or a Sync division's slice, so at rate 1 it reads exactly what the
 * wrapped segment position did; at 1/2x a bounded position would span half
 * the take and snap back at every wrap. *len_out is 0 when the track has no
 * material; the position is 0 when no clock is established yet (imported
 * material before the commit). Recording and grid arms keep the musical
 * clock: only reads go through here. */
static int64_t le_track_song_position(le_engine* e, le_track* t,
                                      int32_t* len_out) {
  const int32_t len = load_i32(&t->lanes[0].a_len);
  *len_out = len;
  if (len <= 0) return 0;
  if (e->clock.length > 0) {
    const uint64_t laps = e->loop_iteration - t->start_iter;
    return (int64_t)(laps * (uint64_t)e->clock.length) + e->clock.position;
  }
  if (t->free_clock.length > 0) {
    return (int64_t)(t->free_iteration * (uint64_t)t->free_clock.length) +
           t->free_clock.position;
  }
  return 0;
}

/* The dry index this track reads at its current song position through its
 * head (engine_read_head.h): its direction, origin and rate. */
static double le_track_read_index(le_engine* e, le_track* t) {
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  return le_head_index(&t->head, pos, len);
}

/* Whether the head crossed its lap edge between the previous song frame and
 * this one: the index the next frame reads is the lap start in the head's
 * direction (Once's lap end, #1162; at any rate, #1179). */
static int le_track_lap_edge(le_engine* e, le_track* t) {
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  if (len <= 1) return len == 1; /* every frame of a one-frame loop */
  return le_head_wrapped(le_head_index(&t->head, pos - 1, len),
                         le_head_index(&t->head, pos, len), t->head.reversed);
}

/* LE_CMD_RENDER_FREEZE (#1202): records every selected source's complete read
 * law at this drain — its clock position at the top of the current iteration,
 * direction and origin (so render frame f reads exactly what
 * le_track_read_index reads f frames after that top, in frames of the span
 * the take plays over: SEG-212), plus its live slot, length, span, state,
 * Fade amount and content revision. Reads only; writes the engine-owned
 * record, then publishes it. A stale command for an older job (another id)
 * changes nothing. */
static void le_render_freeze_apply(le_engine* e, const le_command* cmd) {
  le_render_freeze* fz = cmd->render_freeze.record;
  const uint32_t id = cmd->render_freeze.id;
  if (fz == NULL ||
      atomic_load_explicit(&fz->a_id, memory_order_acquire) != id) {
    return;
  }
  fz->i_ref = e->loop_iteration;
  for (int32_t c = 0; c < e->track_count && c < LE_MAX_TRACKS; ++c) {
    if (!(cmd->render_freeze.mask & (1u << c))) continue;
    le_track* t = &e->tracks[c];
    le_render_freeze_src* f = &fz->src[c];
    int32_t len;
    const int64_t pos = le_track_song_position(e, t, &len);
    const int64_t top = e->clock.length > 0 ? e->clock.position
                        : t->free_clock.length > 0 ? t->free_clock.position
                                                   : 0;
    /* The read law with Speed removed (plan 4.6): the whole sample the head
     * reads now, carried on at rate 1 in the head's direction. At 1x from an
     * integral origin this is the head's own origin, bit for bit. A take
     * over another span is rendered laid out over it, in the order it is
     * heard, so its place is counted there: how far the head is into its
     * lap, in the span's frames. */
    const int32_t span = le_track_play_span(e, t);
    int32_t origin = 0;
    if (len > 0) {
      const le_read_head unit = {t->head.reversed, 0.0, 1.0};
      const double index = le_head_index(&t->head, pos, len);
      double now = (double)(int64_t)index;
      if (span != len) {
        const double into = t->head.reversed ? (double)(len - 1) - index
                                             : index;
        const int64_t at = llround(into * span / len);
        now = (double)(t->head.reversed ? span - 1 - at : at);
      }
      origin = (int32_t)le_head_origin(&unit, now, pos, span);
    }
    f->base0 = len > 0 ? (pos - top) % span : 0;
    f->reversed = t->head.reversed;
    f->offset = origin;
    f->len = len;
    f->span = span;
    f->slot = load_i32(&t->lanes[0].a_live);
    f->state = load_i32(&t->a_state);
    f->fade = le_fade_own(e, t);
    f->audio_rev = atomic_load_explicit(&t->a_audio_rev, memory_order_relaxed);
  }
  atomic_store_explicit(&fz->a_done, id, memory_order_release);
}

/* An explicit launch after an automatic end (le_restart_once) and an Aligned
 * Track start (SEG-201) restart the audio. History restoration and an
 * ordinary Play after a Stop keep their separate phase rules. The
 * relaunch starts at the read lap's start in the track's direction (0
 * forward, len - 1 reversed) by re-origining from the current clock position
 * — the same origin rule in every mode, so Free/Song no longer rewinds its
 * private clock (nothing else observed that rewind). The audio reads as if
 * it had started [late] frames ago. */
static void le_restart_top(le_engine* e, le_track* t, int32_t late) {
  le_reset_track_playback(t);
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  if (len <= 0) return;
  t->head.origin = le_head_origin(&t->head, t->head.reversed ? len - 1 : 0,
                                  pos - late, len);
}

static void le_restart_once(le_engine* e, le_track* t) {
  if (t->once_ended) le_restart_top(e, t, 0);
}

/* Stores lane [l]'s mute, and the gate the mixer reads with it: every
 * mute gates, except the Rec-mode Stop's spared one (le_apply_mute_cmd). */
static void le_lane_store_muted(le_track* t, int32_t l, int32_t muted) {
  t->stop_muted &= ~(1u << l); /* le_apply_mute_cmd marks a Stop's again */
  store_i32(&t->lanes[l].a_muted, muted);
  store_i32(&t->lanes[l].a_gate_muted, muted);
}

/* The track runs again (or is cleared): any tail its Rec-mode Stop spared
 * is gated from here, fading out as a mute does, and spare intents still
 * waiting for their mute are dropped (#1773). */
static void le_track_gate_mutes(le_track* t) {
  t->tail_spare_next = 0;
  if (!t->gate_spared) return;
  t->gate_spared = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    store_i32(&t->lanes[l].a_gate_muted, load_i32(&t->lanes[l].a_muted));
  }
}

/* The unpark rule: starting to record or play ANYTHING while the transport is
 * held resumes the parked loop — each manually stopped content track returns to
 * PLAYING with its mute preserved (mute silences, park freezes; unparking
 * un-freezes). Callers latch le_transport_held BEFORE mutating state and call
 * this after the start lands. Each resume logs a synthetic LE_CMD_PLAY so a
 * performance-log replay reproduces the resumes a live listener heard. */
static void le_unpark_stopped(le_engine* e, uint64_t frame) {
  le_stop_all_drop(e); /* a stop of the rig that was is over */
  /* Song plays one section at a time (#1077): a start from a held rig starts
   * only what it starts (a take, a punch-in, a redo, a launch), never every
   * stopped section with it. */
  if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG) return;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) != LE_TRACK_STOPPED) continue;
    /* Band keeps its rhythm tracks plus one section (#1323): they resume,
     * the sections stay stopped. */
    if (le_band_section(e, c)) continue;
    if (e->launch_committing && (e->launch_stopped_mask & (1u << c))) continue;
    if (t->once_ended) continue; /* an automatic end needs its own launch */
    if (e->wait[c].alone) continue; /* and so does a stop of this track */
    if (load_i32(&t->lanes[0].a_len) <= 0) continue;
    store_i32(&t->a_state, LE_TRACK_PLAYING);
    le_track_gate_mutes(t);
    le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = c});
  }
}

/* The auto-unmute rule, at the one point every capture start funnels through
 * (immediate presses, quantized fires, sound-activated triggers): a muted
 * track unmutes the moment it starts recording — a capture is never silent.
 * Clears any pending mute too (the capture start supersedes it). Lanes that
 * actually flip log a synthetic unmute so a perf-log replay matches. */
static void le_apply_capture_image(le_engine* e, le_track* t, uint64_t frame);

static void le_fade_log(le_engine* e, int ch, uint64_t frame) {
  const le_fade* fade = &e->tracks[ch].fade;
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_FADE,
      .fade_log = {ch, (float)fade->amount, fade->target, fade->seconds}});
}

/* The capture lost exact provenance for this track's live slot (#1143): a slot
 * became live without a staged image, or a take is recorded over an image.
 * Logs 323/0 so the derived stem fails instead of replaying PCM the
 * capture cannot name; musical state is unchanged. */
static void le_perf_source_lost(le_engine* e, le_track* t, uint64_t frame) {
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_SOURCE_TRANSPORT,
      .restore_log = {(int32_t)(t - e->tracks), 0, LE_TRACK_EMPTY, 0}});
  t->perf_source_id = 0;
}

/* The playback jumps, or another overdub starts, while an overdub pass on
 * [t] has written the live slot and its layer has not retired yet. Live reads
 * those writes at once, and no fact says where they end, so the derived stem
 * fails (SEG-50). */
static void le_perf_pass_unplaced(le_engine* e, le_track* t, uint64_t frame) {
  if (!e->perf.armed || t->fold_owns_flight ||
      !load_i32(&t->a_layer_in_flight)) {
    return;
  }
  /* The layer of a pass that completed in this block (le_dub_boundary) is
   * announced at its end, with the pass's own frame. */
  const int retiring =
      t->dub_retire_slot >= 0 &&
      !(e->heard_retire_mask & (1u << (t - e->tracks)));
  if (t->dub_slot >= 0 && !le_dub_written(t) && !retiring) return;
  le_perf_source_lost(e, t, frame);
}

/* A head that sounds jumped, or took another rate. A stopped one sounds until
 * its Stop's fade is over (#1400) and is next heard from its Play, which
 * checks for itself, and a clock slip moves it by a few frames and is no
 * jump. */
static void le_perf_head_jumped(le_engine* e, le_track* t, uint64_t frame) {
  const int ch = (int)(t - e->tracks);
  const int32_t st = load_i32(&t->a_state);
  const int fading = st == LE_TRACK_STOPPED && (e->trk_play_gain[ch] > 0.0f ||
                                                e->trk_tail_gain[ch] > 0.0f);
  if (st != LE_TRACK_PLAYING && !fading) return;
  le_perf_pass_unplaced(e, t, frame);
}

/* The direction fact (#1162, LE_PLOG_REVERSE): the exact dry index the
 * callback continues from at `frame` (-1 on a reset, which carries no
 * anchor) and the turn window still mixing the old head. */
static void le_reverse_log(le_engine* e, le_track* t, uint64_t frame,
                           int32_t read_index, int32_t turn_frames) {
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_REVERSE,
      .reverse_log = {(int32_t)(t - e->tracks), t->head.reversed, read_index,
                      turn_frames}});
}

/* The rate fact (#1179, LE_PLOG_SPEED): the head's rate as the Speed factor,
 * the exact index the callback reads at `frame` in Q32.32 and the turn
 * window still mixing the old head. */
static void le_speed_log(le_engine* e, le_track* t, uint64_t frame,
                         double index, int32_t turn_frames) {
  const uint64_t q = le_head_index_q32(index);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_SPEED,
      .speed_log = {(int32_t)(t - e->tracks), (uint8_t)e->speed_numer,
                    (uint8_t)e->speed_denom, (uint16_t)turn_frames,
                    (uint32_t)q, (uint32_t)(q >> 32)}});
}

/* A track's fades at the arm (LE_PLOG_TRACK_GATE, SEG-70): the play gain, and
 * a Stop's tail while one sounds, as the last mixed frame left them. */
static void le_gate_log(le_engine* e, int t, uint64_t frame) {
  /* A take that finalized into playback in this block starts at full gain. */
  const int32_t st = load_i32(&e->tracks[t].a_state);
  const float play =
      e->tracks[t].proc_prev_state == LE_TRACK_RECORDING &&
              (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING)
          ? 1.0f
          : e->trk_play_gain[t];
  const uint64_t head = le_head_index_q32(e->trk_head_index[t]);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_TRACK_GATE,
      .gate_log = {(uint8_t)t, 0, 0, play, (uint32_t)head,
                   (uint32_t)(head >> 32)}});
  if (e->trk_tail_gain[t] <= 0.0f) return;
  const uint64_t tail = le_head_index_q32(e->trk_tail_index[t]);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_TRACK_GATE,
      .gate_log = {(uint8_t)t, 1, 0, e->trk_tail_gain[t], (uint32_t)tail,
                   (uint32_t)(tail >> 32)}});
}

/* The source fact (#1143, #1170): 322 names the staged image that became
 * the live source (the first fact for a slot), 323 the source's new state or
 * discontinuous phase, its image id 0 for the snapshot source. Both carry
 * the integral phase; off whole samples the exact index follows (E3, M1),
 * so the stem re-anchors exactly. */
static void le_perf_source_transport(le_engine* e, le_track* t, uint64_t frame,
                                     int32_t state, int32_t phase) {
  le_plog_push(e, frame, (le_command){
      .code = t->perf_source_state < 0 ? LE_PLOG_SOURCE_APPLIED
                                       : LE_PLOG_SOURCE_TRANSPORT,
      .restore_log = {(int32_t)(t - e->tracks), t->perf_source_id, state,
                      phase}});
  if (state == LE_TRACK_PLAYING && !le_head_is_integral(&t->head)) {
    int32_t hl;
    const int64_t song = le_track_song_position(e, t, &hl);
    le_speed_log(e, t, frame, le_head_index(&t->head, song, hl), 0);
  }
}

/* A take finalizing into STOPPED (#1170): live never sounds it, so its Stop
 * is logged with its RECORD_END rather than on the mix's next frame, where
 * the renderer would already have started the take and faded it out. */
static void le_perf_take_stopped(le_engine* e, le_track* t, uint64_t frame) {
  le_perf_source_transport(e, t, frame, LE_TRACK_STOPPED, 0);
  t->perf_source_state = LE_TRACK_STOPPED;
}

/* The sounding-pitch fact (#1179 Part 3a, LE_PLOG_TRANSPOSE): stored and
 * effective pitch, the swap's turn window and the exact index in Q32.32. */
static void le_transpose_log(le_engine* e, le_track* t, uint64_t frame,
                             int32_t turn_frames) {
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  const uint64_t q = le_head_index_q32(le_head_index(&t->head, pos, len));
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_TRANSPOSE,
      .transpose_log = {(int32_t)(t - e->tracks), (int8_t)t->transpose_st,
                        (int8_t)t->transpose_eff, (uint16_t)turn_frames,
                        (uint32_t)q, (uint32_t)(q >> 32)}});
}

/* The sounding source's length (#1179 Part 4a-ii, LE_PLOG_SOURCE_LEN): 0
 * for the take itself, else the render's (a stretch keeps the pitch across a
 * retime), and whether it plays through the pitch bridge (#1675). Logged
 * just before the 328 of the same swap, so the renderer renders the same
 * length and bridges the same source. */
static void le_source_len_log(le_engine* e, le_track* t, uint64_t frame) {
  const int32_t len = load_i32(&t->lanes[0].a_len);
  const int32_t out = t->src_ent[0] != NULL ? t->src_ent[0]->out_len : 0;
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_SOURCE_LEN,
      .lanei = {(int32_t)(t - e->tracks), le_track_bridge_of(e, t)->on,
                out == len ? 0 : out}});
}

/* A printed Pre render never plays through a non-identity head (reversed or
 * at another rate): disengage every print so the live chains take over
 * through the settled-bypass re-enable path [B7]; a forward 1x track
 * re-engages at a later lap start, once the live chains' runs match the
 * prints again (le_run_matches_print: a turn back within a lap does, laps
 * played reversed or at another rate do not, #939). */
static void le_track_disengage_prints(le_track* t) {
  store_i32(&t->a_track_cache_active, 0);
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    store_i32(&t->lanes[l].a_cache_active, 0);
  }
}

/* The sources a turn window's old head reads (#1179 Part 3a): the ones in
 * force as the window starts, pinned for the cache's collector (E4).
 * `power` picks the law: equal-power for a swap between sources, equal-gain
 * for a rate or direction turn over the same source. */
static void le_turn_sources(le_track* t, int32_t power) {
  t->turn_power = power;
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    t->turn_ent[l] = t->src_ent[l];
    atomic_store_explicit(&t->a_turn_src[l], (le_wet_entry*)t->src_ent[l],
                          memory_order_release);
  }
}

/* ---- Audio & tempo follow (#1179 Part 4a) ---- */

static int le_track_follows(const le_engine* e, const le_track* t) {
  return t->follow_override >= 0 ? t->follow_override : e->follow_tempo;
}

/* The span a track's take plays over on the song clock: its own length,
 * unless it follows the tempo on a clock a retime moved since the take was
 * laid down — then that length scaled by the clock (k laps of a multiple, a
 * Sync division's slice, exactly: the retime keeps divisions whole). */
static int32_t le_track_play_len(le_engine* e, le_track* t) {
  return le_track_play_span(e, t); /* the published rule, shared */
}

/* The head rate the Speed and the track's span give: speed * len / span. */
static double le_track_rate(le_engine* e, le_track* t) {
  return le_head_rate(e->speed_numer, e->speed_denom,
                      load_i32(&t->lanes[0].a_len), le_track_play_len(e, t));
}

/* The span fact (LE_PLOG_HEAD_SPAN): the play length the renderer derives
 * the rate from (0 = the take's own), the turn window and the exact index. */
static void le_span_log(le_engine* e, le_track* t, uint64_t frame,
                        int32_t play_len, double index, int32_t turn) {
  const uint64_t q = le_head_index_q32(index);
  t->log_play_len = play_len;
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_HEAD_SPAN,
      .span_log = {(int16_t)(t - e->tracks), (uint16_t)turn, play_len,
                   (uint32_t)q, (uint32_t)(q >> 32)}});
}

static void le_span_set(le_track* t, int32_t span_clock) {
  t->span_clock = span_clock;
  store_i32(&t->a_span_clock, span_clock);
}

static void le_back_lap_move(_Atomic int32_t* a_lap, int32_t from,
                             int32_t to) {
  const int32_t lap = load_i32(a_lap);
  store_i32(a_lap, from > 0 && lap > 0 ? le_lap_move(lap, from, to) : to);
}

/* The shared loop goes from `from` to `to` frames at the same tempo: each
 * take an Undo or Redo may bring back keeps its share of it (SEG-211). 0 for
 * `from` is a new loop, which they have no ratio to: from here on their frames
 * count against it, and they follow its tempo. */
static void le_back_laps_move(le_engine* e, int32_t from, int32_t to) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_back_lap_move(&e->tracks[c].a_back_lap, from, to);
    le_back_lap_move(&e->a_bounce_lap[c], from, to);
  }
}

/* Puts the shared loop dormant, keeping its length for the takes an Undo or
 * Redo may bring back. */
static void le_shared_clock_reset(le_engine* e) {
  if (e->clock.length > 0) store_i32(&e->a_dormant_len, e->clock.length);
  le_loop_clock_reset(&e->clock);
}

/* Re-derives a track's rate from the Speed and its span when the span moved
 * under a parked or phase-locked head (a retime, a restored take): the origin
 * stays, so the index keeps its phase on the song clock. Published, prints
 * disengaged off the identity head, and logged when it changes what the
 * renderer holds. */
static void le_head_follow(le_engine* e, le_track* t, uint64_t frame,
                           int32_t turn) {
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  const int32_t play = le_track_play_len(e, t);
  const int32_t logged = play == len ? 0 : play;
  const double rate = le_track_rate(e, t);
  if (rate == t->head.rate && logged == t->log_play_len) return;
  t->head.rate = rate;
  store_i32(&t->a_head_rate_milli, (int32_t)(rate * 1000.0));
  if (!le_head_is_identity(&t->head)) le_track_disengage_prints(t);
  le_span_log(e, t, frame, logged, le_head_index(&t->head, pos, len), turn);
  le_perf_head_jumped(e, t, frame);
}

/* Parks a take's head for a restart at its anchor (#854). Its lap count
 * carries the anchor in song frames, which the head's rate would scale by
 * the Speed too; the origin takes the Speed back out, so at any Speed the
 * take restarts on the image frame it reads at 1x, where it sits against
 * the other takes. A span's ratio stays in: it converts song frames to the
 * take's own. A Once take is launched, not placed: it restarts at its lap
 * start, as le_restart_once relaunches it. Origin 0 at 1x for any take on
 * lap 0, as every restart parked it before. */
static void le_track_park_head(le_engine* e, le_track* t) {
  t->head.origin = 0.0;
  t->once_lag = 0.0;
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  if (len <= 0 || pos == 0) return;
  if (load_i32(&t->a_one_shot)) {
    t->head.origin = le_head_origin(&t->head, t->head.reversed ? len - 1 : 0,
                                    pos, len);
    return;
  }
  if (e->speed_numer == e->speed_denom) return;
  const double speed = (double)e->speed_numer / (double)e->speed_denom;
  const le_read_head unit = {t->head.reversed, 0.0, t->head.rate / speed};
  t->head.origin =
      le_head_origin(&t->head, le_head_index(&unit, pos, len), pos, len);
}

/* le_track_park_head where le_head_follow may already have logged the head
 * at origin 0: a parked origin is logged again at the same frame, so the
 * renderer re-anchors where the callback reads. */
static void le_track_park_head_logged(le_engine* e, le_track* t,
                                      uint64_t frame) {
  le_track_park_head(e, t);
  if (t->head.origin != 0.0) {
    le_span_log(e, t, frame, t->log_play_len, le_track_read_index(e, t), 0);
  }
}

/* Sets the recorded reference: a loop of [len] frames at [bpm], which the
 * running clock is a retime of when its length differs. */
static void le_tempo_refer(le_engine* e, float bpm, int32_t len) {
  e->rec_bpm = bpm;
  e->cleared_bpm = 0.0f; /* a new reference: no cleared tempo to restore */
  e->rec_master_len = len;
  store_i32(&e->a_rec_master_len, len);
  e->retime_len = len > 0 && len != e->clock.length ? e->clock.length : 0;
  store_f32(&e->a_recorded_tempo_bits, bpm);
}

/* Latches the tempo the shared clock's length measures as the recorded one
 * (a defined, committed or regridded master), or none without a grid. */
static void le_tempo_latch(le_engine* e) {
  const float bpm =
      e->clock.length > 0 &&
              load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_NONE
          ? load_f32(&e->a_tempo_bpm_bits)
          : 0.0f;
  le_tempo_refer(e, bpm, bpm > 0.0f ? e->clock.length : 0);
}

/* Every buffer of every track reads as recorded with a tempo set, or without
 * one, as the tempo in force says (SEG-278). A restored tempo does not say
 * which takes used it, so they all did; and nothing holds one that is gone. */
static void le_time_all(le_engine* e) {
  const int32_t timed =
      load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_NONE;
  for (int32_t c = 0; c < e->track_count; ++c) {
    for (int s = 0; s < LE_POOL_SLOTS; ++s) {
      store_i32(&e->tracks[c].a_slot_timed[s], timed);
    }
  }
}

/* SEG-117: a tempo derived from a loop goes with it. When every track is
 * empty, a DERIVED tempo returns to none, so the next free take derives its
 * own (and its beat is analysed, #1936). A manual or tapped tempo was set on
 * purpose and survives (D6). The value is kept for a Clear Undo, which puts
 * the takes back on the tempo they were laid down at
 * (le_restore_track_clock). Not perf-logged, like Clear tempo.
 * A count-in or a waiting Record on another track has committed to the
 * tempo (le_tempo_locked, le_transport_edit_blocked): a clear does not end
 * either, so the tempo stays for the take they start. */
static void le_forget_derived_tempo(le_engine* e) {
  if (load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_DERIVED) return;
  if (e->count_in_total > 0) return;
  for (int32_t t = 0; t < e->track_count; ++t) {
    if (e->tracks[t].pending_record) return;
  }
  e->cleared_bpm = load_f32(&e->a_tempo_bpm_bits);
  const int32_t mode = load_i32(&e->a_looper_mode);
  e->cleared_free = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  store_f32(&e->a_tempo_bpm_bits, 0.0f);
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_NONE);
  le_time_all(e);
}

/* Direction dies with the material (#1162): forward, origin parked, no turn
 * in flight, published and logged. The rate is the global Speed's, which
 * survives a track's Clear (#1179). Printed renders need no clearing here —
 * every caller is a content transition that re-keys them. */
static void le_head_reset(le_engine* e, le_track* t, uint64_t frame) {
  t->head.reversed = 0;
  t->head.origin = 0.0;
  t->once_lag = 0.0;
  t->turn_left = 0;
  t->transpose_st = 0; /* pitch dies with the material too (#1179) */
  store_i32(&t->a_transpose_st, 0);
  store_i32(&t->a_reversed, 0);
  le_reverse_log(e, t, frame, -1, 0);
  /* The span dies with the take (#1179 Part 4a): the head reads at the
   * Speed alone until a take of another span returns. */
  le_span_set(t, 0);
  t->head.rate = (double)e->speed_numer / (double)e->speed_denom;
  store_i32(&t->a_head_rate_milli, (int32_t)(t->head.rate * 1000.0));
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  /* The re-origined head's exact index at the reset (E3); the material's
   * return re-anchors from its own fact (the 322/323 site below). */
  if (t->head.rate != 1.0) {
    le_speed_log(e, t, frame, le_head_index(&t->head, pos, len), 0);
  }
  if (t->log_play_len != 0) {
    le_span_log(e, t, frame, 0, le_head_index(&t->head, pos, len), 0);
  }
}

/* Every material reset: Fade and direction (#1162) go forward together. Also
 * runs for LE_CMD_RESET_TRANSFORMS (82), which is safe for the provenance
 * fields only because 82 is pushed solely on EMPTY tracks (engine_session.c
 * import paths); a future non-EMPTY caller must not reset provenance here
 * (#1143 plan, E8). */
static void le_transform_reset(le_engine* e, le_track* t, uint64_t frame) {
  le_wait_drop(e, (int32_t)(t - e->tracks));
  e->wait[t - e->tracks].fade_kept = 0;
  t->perf_source_slot = -1; /* the next live slot is looked up afresh */
  t->perf_source_id = 0;
  t->fade = (le_fade){1, 1, 0};
  t->fade_sample = 1;
  if (t->fade_generation != UINT64_MAX) ++t->fade_generation;
  le_fade_log(e, (int)(t - e->tracks), frame);
  le_head_reset(e, t, frame);
}

static void le_fade_publish(le_engine* e, le_track* t) {
  atomic_fetch_add_explicit(&t->a_fade_revision, 1, memory_order_seq_cst);
#ifdef LE_NATIVE_TESTS
  if (t == &e->tracks[0] && le_test_fade_hook) le_test_fade_hook(e, 1);
#endif
  float amount = le_fade_own(e, t);
  uint32_t bits;
  memcpy(&bits, &amount, sizeof(bits));
  atomic_store_explicit(&t->a_fade_amount, bits, memory_order_seq_cst);
  const float target = e->wait[t - e->tracks].fade_kept ? amount
                                                        : t->fade.target;
  memcpy(&bits, &target, sizeof(bits));
  atomic_store_explicit(&t->a_fade_target, bits, memory_order_seq_cst);
  memcpy(&bits, &t->fade.seconds, sizeof(bits));
  atomic_store_explicit(&t->a_fade_seconds, bits, memory_order_seq_cst);
  atomic_store_explicit(&t->a_fade_generation, t->fade_generation, memory_order_seq_cst);
  atomic_fetch_add_explicit(&t->a_fade_revision, 1, memory_order_seq_cst);
}

static void le_capture_start_unmute(le_engine* e, le_track* t,
                                    uint64_t frame) {
  le_apply_capture_image(e, t, frame);
  const int32_t ch = (int32_t)(t - e->tracks);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    t->lanes[l].pending_mute = 0;
    if (load_i32(&t->lanes[l].a_muted) == 0) continue;
    le_lane_store_muted(t, l, 0);
    le_plog_push(e, frame,
                 (le_command){.code = LE_CMD_SET_LANE_MUTE,
                              .lanef = {ch, l, 0.0f}});
  }
  /* Unmuted first, so a spared tail keeps ringing into the take. */
  le_track_gate_mutes(t);
}

/* Lands the mutes deferred during a capture (LE_CMD_SET_LANE_MUTE's capturing
 * branch) now that the capture is ending. Returns the (possibly overridden)
 * end state: a pending mute forces OVERDUBBING down to PLAYING — the user
 * asked for silence mid-take, so the capture must not continue into a rec/dub
 * auto-overdub over it. `apply` = 0 drops the pendings without muting (the
 * nothing-captured -> EMPTY path: a mute on no content is meaningless, and an
 * empty track always comes back unmuted). Applied lanes log the mute at the
 * landing frame, keeping the perf-log replay faithful. */
static int32_t le_consume_pending_mutes(le_engine* e, le_track* t,
                                        int32_t end_state, int apply,
                                        uint64_t frame) {
  const int32_t ch = (int32_t)(t - e->tracks);
  int any = 0;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (!t->lanes[l].pending_mute) continue;
    const int stop = t->lanes[l].pending_mute == LE_LANE_MUTE_STOP;
    t->lanes[l].pending_mute = 0;
    any = 1;
    if (!apply) continue;
    /* A mute that waited for the Rec-mode Stop's park (#1782) lands on the
     * stopped track as le_apply_mute_cmd's spared mute does. */
    const uint32_t bit = 1u << l;
    if ((t->tail_spare_next & bit) && end_state == LE_TRACK_STOPPED &&
        !load_i32(&t->lanes[l].a_muted)) {
      store_i32(&t->lanes[l].a_muted, 1);
      t->gate_spared = 1;
    } else {
      le_lane_store_muted(t, l, 1);
    }
    if (stop) t->stop_muted |= bit;
    t->tail_spare_next &= ~bit;
    le_plog_push(e, frame,
                 (le_command){.code = LE_CMD_SET_LANE_MUTE,
                              .lanef = {ch, l, 1.0f}});
  }
  if (any && apply && end_state == LE_TRACK_OVERDUBBING) {
    return LE_TRACK_PLAYING;
  }
  return end_state;
}

/* ---- tempo grid + click + count-in (audio thread) ----
 *
 * Grid state + locks (A1) and the click voice + count-in built on them (A2);
 * the musical arm machinery is a later part. Everything here is dormant with
 * the grid-off/click-off defaults — the pure math lives in tempo_grid.c;
 * these helpers wire it to engine state. None of these commands is
 * perf-logged: the tempo commands change no audible output in this part, and
 * the click (slice 3b) is captured only as audio, as part of the output bus
 * it is routed to — a replay rebuilds the take from the capture, so logging
 * the click's configuration would be noise the renderer must ignore. */

/* Click voice constants (recovered 2f0513a values): a 30 ms linearly decaying
 * sine burst at 0.25 amplitude — 1000 Hz on beats, 1500 Hz on the bar
 * downbeat. */
#define LE_CLICK_AMP 0.25f
#define LE_CLICK_MS 30
#define LE_CLICK_FREQ_BEAT 1000.0f
#define LE_CLICK_FREQ_DOWNBEAT 1500.0f
#define LE_CLICK_TWO_PI 6.28318530717958647692f

/* (Re)starts the click burst for a beat that begins this frame. */
static void trigger_click(le_engine* e, int downbeat) {
  const int sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  e->click_len = sr * LE_CLICK_MS / 1000;
  if (e->click_len < 1) e->click_len = 1;
  e->click_remaining = e->click_len;
  e->click_phase = 0.0f;
  e->click_freq = downbeat ? LE_CLICK_FREQ_DOWNBEAT : LE_CLICK_FREQ_BEAT;
}

/* Drops an in-progress count-in back to idle (cancel and commit both funnel
 * through here). The current click burst, if any, decays out naturally — only
 * future beats stop. */
static void le_count_in_reset(le_engine* e) {
  for (int c = 0; c < e->track_count; ++c) {
    if (e->launch_action[c]) {
      e->tracks[c].pending_image.revision = 0;
      e->tracks[c].pending_fx = NULL;
      e->tracks[c].pending_capture_shadow = 0;
    }
    e->launch_action[c] = 0;
    /* A commit keeps each member's pending flag until its grace flag is
     * stored (le_count_in_commit), so a control thread never reads both as
     * clear while the launch is still cancellable; a cancellation clears it
     * here, since no grace follows. */
    if (!e->launch_committing) store_i32(&e->tracks[c].a_pending_launch, 0);
  }
  e->launch_count = 0;
  e->launch_stopped_mask = 0;
  e->count_in_total = 0;
  e->count_in_elapsed = 0;
  e->count_in_beats = 0;
  e->count_in_beat = 0;
  store_i32(&e->a_counting_in, 0);
  store_i32(&e->a_count_in_beats_left, 0);
}

/* Starts the common stopped-launch clock. Beat boundaries render from their index
 * against the frozen nominal frames-per-beat, so the recording starts exactly
 * bars * ts_num * fpb frames after the press — the bar-1 downbeat. Returns 1
 * when counting began, 0 on a degenerate grid (caller records immediately). */
static int le_count_in_begin(le_engine* e, int32_t bars) {
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den), sr};
  const double fpb = le_grid_frames_per_beat_unit(&g);
  if (fpb <= 0.0) return 0; /* degenerate: nothing to click against */
  const int32_t beats = bars * num;
  e->count_in_fpb = fpb;
  e->count_in_beats = beats;
  e->count_in_total = (int32_t)llround((double)beats * fpb);
  if (e->count_in_total < 1) e->count_in_total = 1;
  e->count_in_elapsed = 0;
  e->count_in_beat = 0;
  store_i32(&e->a_counting_in, 1);
  store_i32(&e->a_count_in_beats_left, beats);
  return 1;
}

/* Retire exactly one pending launch. Keep the shared phase while siblings
 * remain; cancel/requeue is a new insertion, never a reused array position. */
static int le_launch_remove(le_engine* e, int32_t ch) {
  if (!valid_channel(e, ch) || !e->launch_action[ch]) return 0;
  if (e->launch_action[ch] == 2 || e->launch_action[ch] == 3) e->launch_stopped_mask |= 1u << ch;
  e->launch_action[ch] = 0;
  store_i32(&e->tracks[ch].a_pending_launch, 0);
  e->tracks[ch].pending_image.revision = 0;
  e->tracks[ch].pending_fx = NULL;
  e->tracks[ch].pending_capture_shadow = 0;
  for (int i = 0; i < e->launch_count; ++i) {
    if (e->launch_order[i] != ch) continue;
    for (int j = i + 1; j < e->launch_count; ++j)
      e->launch_order[j - 1] = e->launch_order[j];
    --e->launch_count;
    break;
  }
  if (e->launch_count == 0) le_count_in_reset(e);
  return 1;
}

/* count_in_total of a launch table that counts nothing: it waits for an
 * external clock's downbeat. */
#define LE_CLOCK_HELD_TAKES INT32_MAX

static int le_launch_defer(le_engine* e, int32_t ch, int action) {
  if (e->launch_committing) return 0;
  if (le_launch_remove(e, ch)) return 1;
  if (e->count_in_total == 0 && e->clock_wait) {
    /* An external Start or Continue is a moment from its downbeat: this
     * begins there with the loops (le_clock_wait_end). */
    e->count_in_total = LE_CLOCK_HELD_TAKES;
  }
  if (e->count_in_total == 0) {
    /* Only a capture counts in. Playing back what is already recorded has
     * nothing to come in on time for, so a stopped Play starts at once; it
     * still joins a count-in some take already started, and lands with it. */
    if (action == 2) return 0;
    const int bars = load_i32(&e->a_record_start);
    if (!le_transport_held(e) || bars <= 0 || !le_count_in_begin(e, bars))
      return 0;
  }
  e->launch_action[ch] = action;
  e->launch_order[e->launch_count++] = ch;
  e->launch_stopped_mask &= ~(1u << ch);
  store_i32(&e->tracks[ch].a_pending_launch, action);
  return 1;
}

/* Publishes the master loop's musical grid (#1168): `beats` whole beats
 * (denominator notes) over the loop, 0 for none. The beat count is the grid's
 * own measure; the bar count is published only when the beats make whole bars
 * in the current signature (a Divide of a sole 1- or 3-bar loop keeps the
 * tempo with 2 or 6 beats) and reads 0 otherwise. Every grid write goes
 * through here, so the two counts and grid_total_beats never disagree. */
static void le_set_loop_grid(le_engine* e, int32_t beats) {
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  if (beats < 0) beats = 0;
  store_i32(&e->a_loop_beats, beats);
  store_i32(&e->a_loop_bars, beats % num == 0 ? beats / num : 0);
  e->grid_total_beats = beats;
}

/* The D6 tempo lock: manual tempo / signature changes (and taps) are ignored
 * while what is recorded holds the tempo (le_tempo_held): any track has
 * content AND a beat grid exists, or a tempo that the content used. A paused
 * or stopped track still holds the lock, and a derived tempo's source loop
 * being cleared does not release it (the surviving grid keeps the lock while
 * siblings play).
 * Deliberate: content recorded free-form (sync off) with a manually-set
 * tempo also locks — the tempo was audible context for the take, and
 * pre-stretch there is no way to honor a change (D6's safe reading; matches
 * the Sheeran, which locks tempo after any recording). Loops recorded with
 * no tempo at all do not lock (SEG-278): a tempo set over them stays editable
 * until a take, an overdub or an armed Record uses it.
 *
 * EXTENSION (code-review fix, A2): also locked while a count-in is running
 * (count_in_total > 0), even though the defining track is still EMPTY at
 * that point (it only becomes RECORDING at le_count_in_commit) — the content
 * test would otherwise miss this window entirely. The
 * count-in's click schedule (count_in_fpb/count_in_beats/count_in_total) is
 * already frozen from the CURRENT tempo the instant it begins
 * (le_count_in_begin); letting a tempo/signature change through mid-count
 * would leave the audible click counting the OLD rate while
 * sync_grid_to_loop later built the finalized loop's beat grid from the NEW
 * one — a silent mismatch between what was heard and what was recorded.
 * This is D6's same "tempo is locked once it's audibly committed to" spirit,
 * just extended one edge earlier: the count-in IS the commitment moment, not
 * the first captured sample. */
static int le_tempo_locked(le_engine* e) {
  return e->count_in_total > 0 || le_tempo_held(e);
}

/* The audio [t] plays was recorded (or is being overdubbed) with a tempo
 * set: it holds that tempo from now on (SEG-278). A new take answers afresh
 * for its slot; a pass over a loop only ever adds to the answer. One made
 * without a tempo ends the way back of one a clear took. */
static void le_track_time_take(le_engine* e, le_track* t) {
  const int32_t timed = load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_NONE;
  store_i32(&t->a_slot_timed[load_i32(&t->lanes[0].a_live)], timed);
  if (!timed) e->cleared_bpm = 0.0f;
}

static void le_track_time_pass(le_engine* e, le_track* t) {
  if (!le_track_timed(t)) le_track_time_take(e, t);
}

/* The frames of one beat at the tempo in force, 0 with none set: the
 * free-running click's own formula. */
static int32_t le_nominal_fpb(le_engine* e) {
  const int sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const float bpm = load_f32(&e->a_tempo_bpm_bits);
  return bpm > 0.0f ? (int32_t)llround(60.0 * (double)sr / (double)bpm) : 0;
}

/* A tempo was just set that nothing held (SET_TEMPO, a tap, the external
 * clock), over one of [was] frames a beat (0: none). An overdub it lands in
 * uses it from here. Over a loop with no grid the click counts beats from the
 * loop top at the new tempo, so the count moves to where the loop is now: the
 * next click is the next beat, not the change itself. A change that moves the
 * last beat by under an eighth of one (a clock's jitter, a small step) keeps
 * the count: that beat neither sounds twice nor is lost. */
static void le_tempo_moved(le_engine* e, int32_t was) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) == LE_TRACK_OVERDUBBING) le_track_time_pass(e, t);
  }
  if (e->clock.length <= 0 || e->grid_total_beats > 0) return;
  const int32_t fpb = le_nominal_fpb(e);
  const int32_t pos = e->clock.position;
  if (fpb <= 0) return;
  const int64_t shift = (int64_t)e->grid_prev_beat * (fpb - was);
  if (was > 0 && shift < fpb / 8 && shift > -(fpb / 8)) return;
  e->grid_prev_beat = pos % fpb == 0 ? -1 : pos / fpb;
}

/* Transport edits such as exact tempo restore require a stopped rig.
 * Mode switches additionally validate spans, then stop eligible playback
 * inside their own command so refusal cannot leave partially stopped tracks. */
static int le_transport_edit_blocked(le_engine* e) {
  if (e->count_in_total > 0 || le_wait_runs_loop(e)) return 1;
  for (int32_t t = 0; t < e->track_count; ++t) {
    le_track* tr = &e->tracks[t];
    const int32_t st = load_i32(&tr->a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) return 1;
    if (tr->pending_record) return 1;
    if (st == LE_TRACK_PLAYING && load_i32(&tr->lanes[0].a_len) > 0) return 1;
  }
  return 0;
}

/* Whether a count-in, a capture, an arm or a layer still in flight keeps the
 * shared loop from being set again. Playing takes do not: the commands that
 * re-clock stop them first. */
static int le_reclock_blocked(le_engine* e) {
  if (e->count_in_total > 0) return 1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t state = load_i32(&t->a_state);
    if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING ||
        t->pending_record || load_i32(&t->a_layer_in_flight)) return 1;
  }
  return 0;
}

static int le_looper_mode_switch_blocked(le_engine* e, int32_t mode) {
  if (le_reclock_blocked(e)) return 1;
  if (mode != LE_LOOPER_MODE_FREE && mode != LE_LOOPER_MODE_SONG) {
    const int32_t primary = le_mode_base_channel(e, mode);
    if (primary >= 0) {
      le_track* b = &e->tracks[primary];
      const int32_t base = load_i32(&b->lanes[0].a_len);
      for (int32_t c = 0; c < e->track_count; ++c) {
        le_track* t = &e->tracks[c];
        if (!le_mode_take_fits(mode, base, le_track_lap(e, b),
                               load_i32(&t->lanes[0].a_len),
                               le_track_lap(e, t))) {
          return 1;
        }
      }
    }
  }
  return 0;
}

/* Makes the take on [primary] the shared loop of a rig whose tempo has
 * changed since a take was recorded, at the tempo in force (SEG-209). Every
 * take keeps its ratio to the song. The clock already is the loop when the
 * take is one lap of it; a half or a multiple scales the clock, the recorded
 * length and each take's lap with it, which le_mode_take_fits checked stay
 * whole. */
static void le_retimed_loop_set(le_engine* e, le_track* primary) {
  const int64_t len = load_i32(&primary->lanes[0].a_len);
  const int64_t lap = le_track_lap(e, primary);
  if (len != lap) {
    for (int32_t c = 0; c < e->track_count; ++c) {
      le_track* t = &e->tracks[c];
      if (load_i32(&t->lanes[0].a_len) <= 0) continue;
      le_span_set(t, (int32_t)(le_track_lap(e, t) * len / lap));
    }
    const int32_t clock = (int32_t)(e->clock.length * len / lap);
    le_back_laps_move(e, e->clock.length, clock);
    le_loop_clock_set_length(&e->clock, clock);
    store_i32(&e->a_master_len, clock);
    e->rec_master_len = (int32_t)(e->rec_master_len * len / lap);
    store_i32(&e->a_rec_master_len, e->rec_master_len);
    e->retime_len = clock;
    sync_grid_to_loop(e, clock);
  }
  e->clock.position = 0;
  e->retime_frac = 0.0;
}

static void le_restore_musical_grid(le_engine* e, int32_t beats);
static void le_grid_beat_settle(le_engine* e);
static void le_rig_reclock(le_engine* e, int32_t m, int32_t beats,
                           uint64_t frame);

/* Lands a looper-mode switch (LE_CMD_SET_LOOPER_MODE) on a stopped rig,
 * re-clocking recorded takes for the target without touching their audio:
 *   - into SONG/FREE: every take runs its own clock at its unchanged length
 *     and the shared master goes dormant (those modes record and play on
 *     per-track clocks — finalize_master's free-mode branch);
 *   - into MULTI/SYNC/BAND: the shared master is (re)established from the
 *     base take's span (le_mode_base_channel: the shortest take for Multi,
 *     the primary for Sync/Band) and each take's multiple or division is
 *     re-derived from its length (le_restore_multiple_or_divisor), the
 *     per-track clocks going dormant. A rig with a take from another tempo
 *     keeps its tempo and each take's ratio to it (le_retimed_loop_set).
 * Every playhead restarts from the top — the rig is stopped, as the gate
 * guarantees. An empty rig only records the new mode. */
static void le_apply_mode_switch(le_engine* e, int32_t m, uint64_t frame) {
  const int32_t prev = load_i32(&e->a_looper_mode);
  if (prev == m) return;
  store_i32(&e->a_looper_mode, m);
  const int to_free = m == LE_LOOPER_MODE_FREE || m == LE_LOOPER_MODE_SONG;
  /* Free/Song put the shared master DORMANT, and that must happen whether or
   * not anything is recorded — before the "nothing to re-clock" return below.
   * An undo-to-empty deliberately keeps the master so redo can restore
   * through it, so an empty-looking rig can still be carrying a live clock;
   * leaving it running here let the next Free take be rounded to the erased
   * take's length and play on its clock rather than its own. Both halves of
   * this function then leave the master a pure function of the mode. */
  if (to_free) {
    le_shared_clock_reset(e);
    e->loop_iteration = 0;
    store_i32(&e->a_master_len, 0);
    store_i32(&e->a_master_pos, 0);
    /* The grid dies with the master it measured: a shared bar count means
     * nothing once every take runs its own clock. The TEMPO and its source
     * survive: any recorded takes were laid down at it. */
    le_set_loop_grid(e, 0);
    store_i32(&e->a_current_beat, 0);
    e->grid_prev_beat = -1;
    e->loop_viz_bucket = -1;
  }
  le_rig_reclock(e, m, -1, frame);
}

/* Sets the clocks of a stopped rig again for its takes under mode [m], from
 * le_mode_base_channel's take: the half of le_apply_mode_switch that a new
 * timing track shares. `beats` is the grid the new loop holds, or -1 to read
 * it from the tempo in force (sync_grid_to_loop). */
static void le_rig_reclock(le_engine* e, int32_t m, int32_t beats,
                           uint64_t frame) {
  const int to_free = m == LE_LOOPER_MODE_FREE || m == LE_LOOPER_MODE_SONG;
  const int32_t primary = le_mode_base_channel(e, m);
  if (primary < 0) return; /* nothing recorded: nothing to re-clock */
  if (to_free) {
    /* No shared loop to follow: every take reads at its own length. */
    for (int32_t t = 0; t < e->track_count; ++t) le_span_set(&e->tracks[t], 0);
  } else {
    int retimed = 0;
    for (int32_t t = 0; t < e->track_count; ++t) {
      retimed |= e->tracks[t].span_clock > 0;
    }
    if (retimed) {
      le_retimed_loop_set(e, &e->tracks[primary]);
      if (beats >= 0) le_restore_musical_grid(e, beats);
    } else {
      const int32_t base = load_i32(&e->tracks[primary].lanes[0].a_len);
      le_back_laps_move(e, e->clock.length, base); /* new out of Free, Song */
      le_loop_clock_set_length(&e->clock, base);
      store_i32(&e->a_master_len, base);
      /* The shared grid follows the master, as it does at a defining
       * finalize: an existing tempo rounds the bar count, none derives
       * one. */
      if (beats >= 0) {
        le_restore_musical_grid(e, beats);
      } else {
        sync_grid_to_loop(e, base);
      }
      le_tempo_latch(e);
    }
    e->loop_iteration = 0;
    store_i32(&e->a_master_pos, 0);
    e->loop_viz_bucket = -1;
  }
  for (int32_t t = 0; t < e->track_count; ++t) {
    le_track* tr = &e->tracks[t];
    const int32_t len = load_i32(&tr->lanes[0].a_len);
    /* A take keeps the lap it was played on (#854) on a shared clock; Free
     * and Song have none, so a take returning from them starts on lap 0. It
     * is a place within the take, so a new base counts it again in the
     * take's new multiple (a retime's undo keeps the multiple). */
    const int64_t anchor = le_track_anchor(tr);
    const int64_t old_k = load_i32(&tr->a_multiple);
    tr->start_iter = 0;
    tr->free_iteration = 0;
    tr->head.origin = 0.0;
    tr->once_lag = 0.0;
    tr->sounding_frames = 0;
    e->trk_play_pos[t] = 0;
    e->track_viz_bucket[t] = -1;
    if (len <= 0) {
      le_loop_clock_reset(&tr->free_clock);
      continue;
    }
    if (to_free) {
      le_loop_clock_set_length(&tr->free_clock, len);
      store_i32(&tr->a_multiple, 1);
      store_i32(&tr->a_sync_divisor, 0);
    } else {
      le_loop_clock_reset(&tr->free_clock);
      le_restore_multiple_or_divisor(tr, le_track_lap(e, tr), len);
    }
    const int64_t new_k = load_i32(&tr->a_multiple);
    le_track_anchor_set(tr, old_k > 1 && anchor * new_k % old_k == 0
                                ? (int32_t)(anchor * new_k / old_k)
                                : 0);
    le_head_follow(e, tr, frame, 0);
    le_track_park_head_logged(e, tr, frame);
  }
  le_primary_reconcile(e);
}

static void le_clock_sync_apply(le_engine* e, const le_command* cmd,
                                uint64_t frame);

/* Two-tap tempo (modernized from 2f0513a): the interval between this tap and
 * the previous one, in frames of e->frame_clock (block-granular — taps arrive
 * via the ring, which drains at block start, so finer resolution would be
 * fiction). Intervals outside the 30..300 BPM window are ignored, so a stale
 * first tap never produces an absurd tempo. The lock is checked by the caller
 * (a locked tap is ignored WHOLESALE — not even recorded, so unlocking does
 * not inherit half of a stale tap pair). */
/* Returns the tapped tempo, or 0 when this tap completes no valid pair;
 * the caller publishes it (or retimes to it, #1179 Part 4a). */
static float handle_tap(le_engine* e) {
  const uint64_t now = e->frame_clock;
  float tapped = 0.0f;
  if (e->has_tap) {
    const uint64_t interval = now - e->last_tap_frame;
    const int sr = e->sample_rate > 0 ? e->sample_rate : 48000;
    if (interval > 0) {
      const double bpm = 60.0 * (double)sr / (double)interval;
      if (bpm >= (double)LE_GRID_TEMPO_MIN &&
          bpm <= (double)LE_GRID_TEMPO_MAX) {
        tapped = (float)bpm;
      }
    }
  }
  e->last_tap_frame = now;
  e->has_tap = 1;
  return tapped;
}

/* Establishes the loop<->grid relationship for a freshly defined master loop
 * (modernized from 2f0513a's sync_tempo_to_loop, generic over signatures and
 * following D7's precedence — the loop's AUDIO length is never altered):
 *   - sync off: no grid (loop_bars 0, tempo untouched) — free-form.
 *   - sync on, tempo already set (manual/tapped/derived): round the loop to a
 *     whole-BEAT count of the existing grid, so its beats stay the ones the
 *     take was played to (SEG-318: whole bars made 6 beats click as 8); the
 *     tempo is NOT re-derived and NOT snapped (deliberate change from the old
 *     stack, which snapped the displayed tempo to the loop).
 *   - sync on, no tempo (source none): derive the tempo from the loop (whole
 *     bars in the current signature, BPM in 30..300 nearest 120) and mark the
 *     source derived.
 * The beat grid then divides the loop exactly (grid_total_beats over len),
 * whatever the nominal BPM says — the loop is the truth once it exists. */
static void sync_grid_to_loop(le_engine* e, int32_t len) {
  e->grid_prev_beat = -1; /* re-arm beat publication at the next frame */
  if (!load_i32(&e->a_sync_tempo) || len <= 0) {
    le_set_loop_grid(e, 0);
    return;
  }
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  int32_t bars = 0;
  if (load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE) {
    const float bpm = le_grid_derive_bpm(len, num, sr, &bars);
    if (bpm <= 0.0f || bars < 1) { /* degenerate input: stay grid-free */
      le_set_loop_grid(e, 0);
      return;
    }
    store_f32(&e->a_tempo_bpm_bits, bpm);
    store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_DERIVED);
  } else {
    const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                             load_i32(&e->a_ts_den), sr};
    le_set_loop_grid(e, le_grid_beats_for_loop(&g, len));
    return;
  }
  le_set_loop_grid(e, bars * num);
}

/* The tempo that makes [len] frames [bars] whole bars, or 0 outside the grid's
 * range. */
static float le_grid_bars_bpm(le_engine* e, int32_t len, int32_t bars) {
  if (len <= 0 || bars < 1) return 0.0f;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const double bpm = 60.0 * sr * (double)bars * num / (double)len;
  return bpm >= LE_GRID_TEMPO_MIN && bpm <= LE_GRID_TEMPO_MAX ? (float)bpm
                                                              : 0.0f;
}

/* Reads the master loop as [bars] whole bars (#1936): the same audio and
 * length, at the tempo that makes them [bars]. The tempo stays derived and
 * is latched as the recorded one, so nothing retimes. Returns 0, changing
 * nothing, when that tempo leaves the grid's range. */
static int le_grid_reinterpret_bars(le_engine* e, int32_t bars) {
  const float bpm = le_grid_bars_bpm(e, e->clock.length, bars);
  if (bpm <= 0.0f) return 0;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  store_f32(&e->a_tempo_bpm_bits, bpm);
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_DERIVED);
  const int shown = e->grid_prev_beat >= 0;
  e->grid_prev_beat = -1; /* re-arm beat publication at the next frame */
  le_set_loop_grid(e, bars * num);
  if (shown) le_grid_beat_settle(e); /* the loop's top has sounded */
  le_tempo_latch(e);
  return 1;
}

/* Whether a defining take on track [ch] has its bar count chosen by the
 * beat analysis (#1936): Multi mode, no tempo yet, loop/tempo sync on, no
 * length preset, and no external clock. */
static int le_analysis_wanted(le_engine* e, int32_t ch) {
  if (e->analysis == NULL || e->clock_source >= 0) return 0;
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 0;
  return load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE &&
         load_i32(&e->a_sync_tempo) &&
         load_i32(&e->tracks[ch].a_length_preset_bars) == 0;
}

/* Stops the analysis waiting for a closed take's answer. */
static void le_analysis_settle(le_engine* e) {
  e->ana_wait = 0;
  store_i32(&e->a_tempo_settling, 0);
}

/* The beat count is part of the recorded musical grid. It cannot be inferred
 * from a tempo that may have clamped, or from a future-capture preference. */
static void le_restore_musical_grid(le_engine* e, int32_t beats) {
  e->grid_prev_beat = -1;
  le_set_loop_grid(e, beats);
  store_i32(&e->a_current_beat, 0);
}

/* ---- track length presets (A6, D17; song-mode-spec.md §1) ----
 *
 * A per-track preset on the DEFINING (first/master) recording, orthogonal to
 * le_effective_multiple (which fixes a NON-defining track's length once a
 * master already exists — engine_private.h). Two hooks implement the full
 * preset x click-mode matrix with no change to the AUTO path:
 *   - le_arm_length_preset_target, called once when a defining recording
 *     actually begins (handle_record's EMPTY branch and le_count_in_commit),
 *     latches this take's auto-finalize target in frames, or 0 when none
 *     applies.
 *   - The target (if any) is consumed in advance_transport_frame (auto-
 *     finalizes into overdub at exactly N bars) or at finalize_master (an
 *     unarmed take with an N-bars preset derives tempo from length / N).
 * See le_engine_set_track_length_preset's header doc for the matrix itself. */

/* Arms (or clears) track [t]'s auto-finalize target for the CURRENT defining
 * take. Only armed — target_frames > 0 — when ALL of: an N-bars preset is set,
 * loop<->grid sync is on (a preset is dormant without a grid, matching a
 * plain grid-off recording), the click is audible during recording (any mode
 * but off), and a tempo is already established (source != none) — the auto-
 * finalize frame count requires a known frames-per-bar, which requires a
 * tempo. Reads click_mode / tempo ONCE here, at record-start commitment (like
 * le_count_in_begin's frozen schedule): a later mid-take change never moves
 * this take's target. Left at 0 (no auto-finalize) covers AUTO, N-bars with
 * click off, and N-bars with click on but no tempo yet — all three finalize
 * through the length-preset-derive-tempo path in finalize_master instead
 * (the A6 fallback for the no-tempo edge case, documented on the header). */
static void le_arm_length_preset_target(le_engine* e, le_track* t) {
  t->length_preset_target_frames = 0;
  t->bar_end_state = 0;
  const int32_t bars = load_i32(&t->a_length_preset_bars);
  if (bars <= 0) return; /* AUTO: no target, ever */
  if (!load_i32(&e->a_sync_tempo)) return; /* grid disabled: preset dormant */
  if (load_i32(&e->a_click_mode) == LE_CLICK_OFF) return;
  if (load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE) return;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den), sr};
  const double fpbar = le_grid_frames_per_bar(&g);
  if (!(fpbar > 0.0)) return;
  const double target = (double)bars * fpbar;
  if (!(target >= 1.0)) return;
  /* Re-validate against capacity with the LIVE grid (code-review fix): the
   * D17 allocation guard in le_engine_set_track_length_preset only checked
   * the signature at SET time, worst-case 30 BPM. Nothing stops a signature
   * (or tempo) change between setting the preset and actually recording — no
   * track has content yet, so D6's lock does not apply — and this take's
   * live grid can need far more frames than the guard ever saw. Using the
   * ACTUAL live-computed target here (not another worst-case estimate) is
   * the precise, correct check: this is exactly the frame count the auto-
   * finalize would need to reach. If it can't fit, leave the target unarmed
   * so the take degrades cleanly to the click-off derive-from-length path at
   * finalize (the same fallback already used for the no-tempo edge case)
   * instead of arming a target that can never fire — which would otherwise
   * leave a stale length_preset_target_frames for finalize_master to trip
   * over silently (the bug this guard fixes). */
  if (target > (double)e->max_loop_frames) return;
  t->length_preset_target_frames = (int32_t)llround(target);
}

/* The N-bars length-preset finalize override, used by finalize_master in
 * place of sync_grid_to_loop whenever a defining take with an N-bars preset
 * finalizes WITHOUT having reached its auto-finalize target (click was off,
 * so no target was ever armed; or click was on but no tempo existed yet at
 * record start — the A6 fallback). Per the manual's explicit rule for this
 * preset, tempo is derived from the ACTUAL recorded length divided by `bars`
 * UNCONDITIONALLY — even over an existing manual/tapped tempo, unlike AUTO's
 * D7 "never re-derive an existing tempo" precedence. The loop's AUDIO length
 * is never altered; only bars/tempo are set to describe it. Mirrors
 * sync_grid_to_loop's guard shape (sync off / degenerate input -> grid-free)
 * so the two stay easy to compare. */
static void le_apply_length_preset_tempo(le_engine* e, int32_t len,
                                         int32_t bars) {
  e->grid_prev_beat = -1; /* re-arm beat publication at the next frame */
  if (!load_i32(&e->a_sync_tempo) || len <= 0 || bars <= 0) {
    le_set_loop_grid(e, 0);
    return;
  }
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const float bpm = le_grid_bpm_for_length(len, bars, num, sr);
  if (bpm <= 0.0f) { /* degenerate input: stay grid-free, like sync_grid_to_loop */
    le_set_loop_grid(e, 0);
    return;
  }
  store_f32(&e->a_tempo_bpm_bits, bpm);
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_DERIVED);
  le_set_loop_grid(e, bars * num);
}

/* Per-frame beat publication, loop-driven: once a grid exists the beat index
 * derives from the master position so beats divide the loop exactly (the
 * 2f0513a loop-synced branch; the free-running branch lives in click_frame).
 * Dormant-grid cost is the single grid_total_beats compare. Note: with the
 * default sync-on, a grid derives at the first defining finalize, so the
 * per-frame divide runs from then on — the same cost profile as the old
 * stack's loop-synced metronome.
 *
 * A2: this is also the loop-locked click scheduler. `click_on` is the frame's
 * click audibility gate; a beat transition while it holds retriggers the
 * click voice (downbeat pitch on beat 0 of the bar). grid_prev_beat/
 * a_current_beat are tracked EVERY frame a grid+loop exist, regardless of
 * click_on — only the trigger_click call below is gated — so grid_prev_beat
 * always holds the TRUE current beat, click on or off.
 *
 * A RISE of the gate (click_on flips 0->1) re-arms grid_prev_beat to -1, but
 * ONLY when `pos == 0` — the loop top, which is the one case where a rising
 * gate should click immediately: the held-transport resume (le_transport_
 * held parks the clock at 0 the whole time it's held, so grid_prev_beat is
 * already sitting at 0 from the continuous tracking above and would
 * otherwise suppress the resume's downbeat — the -1 re-arm forces it back
 * out). Any OTHER gate rise — most notably a punch-in overdub starting
 * mid-loop under LE_CLICK_REC (handle_record's PLAYING/STOPPED branch begins
 * capturing at the CURRENT transport position, not a beat boundary) — must
 * NOT get this treatment: firing immediately there would click at whatever
 * arbitrary phase the punch landed on, not a real beat (confirmed bug:
 * 300 BPM, punch mid-beat fired a click ~112 ms after the true beat onset).
 * Leaving grid_prev_beat alone on those rises is exactly right, because it
 * is already the CURRENT beat (continuous tracking, above) — so `beat !=
 * grid_prev_beat` below stays false and no spurious click fires; the click
 * naturally picks up at the next REAL boundary once the beat actually
 * changes.
 *
 * #1050: a loop with NO grid (sync off: sync_grid_to_loop left
 * grid_total_beats at 0) takes the same path with the beat read off the loop
 * position at the nominal tempo instead — beat k at k * nominal_fpb, the
 * frames-per-beat the free-running scheduler clicked the defining take with
 * (llround(60 * sr / bpm), the caller's per-block value; 0 when no tempo is
 * set, which leaves this a no-op). Beat k of that take therefore lands where
 * it was played, on every cycle and for every later recording, instead of
 * the free-running scheduler re-anchoring at each record press. The loop top
 * starts the count again, so a loop that is not a whole number of beats has
 * a short last beat. */
/* Moves the chains' musical time (le_fx_tempo, #887 part 10) to the frame
 * whose FX clock is [clock] ([frame] on the performance log). The beat runs
 * in quarter notes at the song tempo (120 BPM while none is set), from 0 at
 * the loop top while a shared loop exists (at its grid's rate when it has
 * one), and on from wherever it was when none does. It is re-anchored only
 * when it leaves its line, so the beat is anchor + frames * qpf in every
 * frame, the very sum a render computes from the logged anchors. Returns 1
 * when it re-anchored, which the frame loop records for the chains that run
 * after it (le_fx_par), or when the block brought other chords. */
static inline LE_AUDIO_HOT_AT(0) int le_fx_tempo_tick(le_engine* e, uint32_t clock,
                                   uint64_t frame, int free_or_song) {
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  float bpm = load_f32(&e->a_tempo_bpm_bits);
  if (!(bpm > 0.0f)) bpm = 120.0f;
  int32_t num = load_i32(&e->a_ts_num);
  int32_t den = load_i32(&e->a_ts_den);
  if (num <= 0 || num > 255) num = 4;
  if (den <= 0 || den > 255) den = 4;
  /* A held transport (a loop, nothing playing) pins the position at 0, and
   * the latency harness stops it while it owns the frames: in both the beat
   * runs on its line instead of resetting every frame. (The latch clears at
   * the end of the first frame played after a hold, so the beat re-anchors
   * at the second.) */
  const int loop = !free_or_song && e->clock.length > 0 &&
                   !e->transport_held && !e->lat_active;
  const float qpf =
      loop && e->grid_total_beats > 0
          ? (float)((double)e->grid_total_beats * 4.0 / (double)den /
                    (double)e->clock.length)
          : (float)((double)bpm / 60.0 / (double)sr * 4.0 / (double)den);
  le_fx_tempo* t = &e->fx_tempo;
  int moved = 0;
  const double on_line =
      e->fx_tempo_set ? t->anchor_beat +
                            (double)(uint32_t)(clock - t->anchor_clock) *
                                (double)t->qpf
                      : 0.0;
  const double want =
      loop ? (double)e->clock.position * (double)qpf : on_line;
  /* An anchor half the FX clock's range old is renewed, so the frame count
   * from it never wraps. */
  if (!e->fx_tempo_set || qpf != t->qpf || num != t->num || den != t->den ||
      fabs(want - on_line) > 1e-6 ||
      (uint32_t)(clock - t->anchor_clock) >= 0x80000000u) {
    t->anchor_clock = clock;
    t->anchor_beat = want;
    t->qpf = qpf;
    t->num = num;
    t->den = den;
    e->fx_tempo_set = 1;
    e->fx_tempo_log = 1;
    moved = 1;
  }
  if (e->fx_chords != t->chords) {
    t->chords = e->fx_chords;
    moved = 1;
  }
  if (t->chords != e->fx_chords_logged) {
    le_plog_push(e, frame,
                 (le_command){.code = LE_PLOG_FX_CHORDS,
                              .arg_i = (int32_t)t->chords});
    e->fx_chords_logged = t->chords;
  }
  if (e->fx_tempo_log) {
    /* Re-expressed at this frame, so a render anchors where the log does. */
    const double beat = t->anchor_beat +
                        (double)(uint32_t)(clock - t->anchor_clock) *
                            (double)t->qpf;
    uint64_t bits;
    memcpy(&bits, &beat, sizeof(bits));
    le_plog_push(e, frame,
                 (le_command){.code = LE_PLOG_FX_TEMPO,
                              .fx_tempo_log = {(uint32_t)bits,
                                               (uint32_t)(bits >> 32), qpf,
                                               (uint8_t)num, (uint8_t)den,
                                               0}});
    e->fx_tempo_log = 0;
  }
  return moved;
}

/* The beat of the shared loop at [pos]: its grid's, else beats of
 * [nominal_fpb] frames counted from the loop top. */
static inline int32_t le_loop_beat_at(const le_engine* e, int32_t pos,
                                      int32_t nominal_fpb) {
  return e->grid_total_beats > 0
             ? le_grid_beat_at(pos, e->clock.length, e->grid_total_beats)
             : pos / nominal_fpb;
}

/* How far past a beat's first frame it still sounds: a clock slip
 * (LE_CLOCK_SLIP_MAX_MS), a retime's rounding, or the frame a finalize after
 * the mix ticks over. */
#define LE_GRID_BEAT_LATE_MS 2

/* Whether a beat the click shows for the first time at [pos] began there. A
 * grid set again mid-loop (the beat analysis answered, an Undo brought a loop
 * back) or a clock that was moved shows the beat under way without a sound:
 * a click there would be off the beat (SEG-318). */
static int le_loop_beat_begins(const le_engine* e, int32_t pos, int32_t beat,
                               int32_t nominal_fpb) {
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const int32_t back = pos - 1 - sr * LE_GRID_BEAT_LATE_MS / 1000;
  return back < 0 || le_loop_beat_at(e, back, nominal_fpb) != beat;
}

static inline void grid_beat_frame(le_engine* e, int32_t pos, int click_on,
                                   int32_t nominal_fpb) {
  if (e->clock.length <= 0) return;
  if (e->grid_total_beats <= 0 && nominal_fpb <= 0) return;
  if (click_on != e->click_grid_gate) {
    if (click_on && pos == 0) e->grid_prev_beat = -1;
    e->click_grid_gate = click_on;
  }
  const int32_t beat = le_loop_beat_at(e, pos, nominal_fpb);
  /* A slightly slower tempo put the beat that just sounded a little ahead
   * (le_tempo_moved): it does not sound again. The loop top is at pos 0. */
  if (e->grid_total_beats <= 0 && pos > 0 && beat == e->grid_prev_beat - 1) {
    return;
  }
  if (beat != e->grid_prev_beat) {
    const int now = e->grid_prev_beat == LE_GRID_BEAT_NOW;
    e->grid_prev_beat = beat;
    const int32_t num = load_i32(&e->a_ts_num);
    const int32_t bar_beat = num > 0 ? beat % num : 0;
    /* A grid-free loop publishes its beat only while the click sounds, as
     * the free-running scheduler it replaces did: with the click off it has
     * no beat to show (test_commit_session_resets_stale_grid). */
    if (e->grid_total_beats > 0 || click_on) {
      store_i32(&e->a_current_beat, bar_beat);
    }
    if (click_on && (now || le_loop_beat_begins(e, pos, beat, nominal_fpb))) {
      trigger_click(e, bar_beat == 0);
    }
  }
}

/* Loads the loop-locked subdivision ratio for the CURRENT quantize division
 * (A3), or returns 0 when subdivision arming is inactive — division off, no
 * loop-locked grid (grid_total_beats == 0: sync off / free-form loop), or no
 * loop. Inactive means the boolean loop-top machinery stands alone, exactly
 * the pre-A3 behavior. Reads the LIVE a_quantize_div on purpose: a granularity
 * change while an arm is pending re-evaluates on the very next check (D8), and
 * a change to OFF reverts the pending fire to the loop top with no extra
 * bookkeeping. */
static int le_live_subdiv_ratio(le_engine* e, int32_t ch, int64_t* num,
                                int64_t* den) {
  int32_t div = load_i32(&e->a_quantize_div);
  /* Per-track division (slice 2b): the track's own override, read live like
   * the global it replaces, so an armed track follows its own grid. */
  if (ch >= 0 && ch < e->track_count) {
    const int32_t ov = load_i32(&e->tracks[ch].a_quantize_div_override);
    if (ov >= 0) div = ov;
  }
  if (div == LE_GRID_DIV_OFF || e->grid_total_beats <= 0 ||
      e->clock.length <= 0) {
    return 0;
  }
  return le_grid_loop_subdiv_ratio(e->grid_total_beats,
                                   load_i32(&e->a_ts_num),
                                   load_i32(&e->a_ts_den), div, num, den);
}

/* An unlocked tempo/signature change can land over a SURVIVING grid (all
 * tracks empty but the master kept for redo — the undo-to-empty edge, or a
 * whole-rig clear that was undone). Recompute the beat grid
 * against the surviving master so the published grid stays coherent with the
 * new value. Deliberately bypasses sync_grid_to_loop: the sync toggle only
 * governs future finalizes and must never destroy a live grid. */
static void regrid_surviving_master(le_engine* e) {
  if (e->clock.length <= 0 || load_i32(&e->a_loop_beats) <= 0) return;
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den), sr};
  const int32_t beats = le_grid_beats_for_loop(&g, e->clock.length);
  le_set_loop_grid(e, beats > 0 ? beats : 1);
  e->grid_prev_beat = -1;
}

/* Primary-track reconcile (accepted design, slice 1; revises D18's
 * never-auto-assign reading). a_primary_track is THE FIRST COMPLETED
 * RECORDING until an explicit handoff (LE_CMD_CROWN_PRIMARY):
 *   - nothing crowned and some track holds a completed take -> crown the
 *     lowest such track. Called after every content change, so at a live
 *     finalize exactly one track can have just completed, and "lowest"
 *     only breaks the tie a session import (every track at once) creates;
 *   - every track empty (or still on its first, uncompleted take) -> no crown.
 *     An empty session has none, and a take in progress is not a recording
 *     yet;
 *   - otherwise the designation is left alone: clearing or undoing the
 *     primary while a sibling holds audio keeps it crowned (D18's re-record
 *     rule — its next take re-establishes it as exactly one base loop, see
 *     le_is_reestablishing_primary), and the app draws the crown on the
 *     lowest content-bearing track meanwhile.
 * A completed take is any state but EMPTY and RECORDING: OVERDUBBING implies
 * a finalized base. Audio thread only; eight relaxed loads, no allocation. */
static void le_primary_reconcile(le_engine* e) {
  int32_t first = -1;
  for (int32_t k = 0; k < e->track_count; ++k) {
    const int32_t st = load_i32(&e->tracks[k].a_state);
    if (st != LE_TRACK_EMPTY && st != LE_TRACK_RECORDING) {
      first = k;
      break;
    }
  }
  const int32_t primary = load_i32(&e->a_primary_track);
  if (first < 0) {
    if (primary >= 0) store_i32(&e->a_primary_track, -1);
  } else if (primary < 0) {
    store_i32(&e->a_primary_track, first);
  }
}

/* Audio-thread reset when a track loses its take. Other tracks keep both
 * their published waveform and their in-progress bucket. */
static void reset_track_viz(le_engine* e, int32_t ch) {
  e->track_viz_bucket[ch] = -1;
  e->track_viz_accum[ch] = 0.0f;
  e->cap_viz_on[ch] = 0;
  store_i32(&e->a_cap_viz_filled[ch], 0);
  for (int i = 0; i < LE_VIZ_POINTS; ++i) {
    store_f32(&e->a_track_viz[ch][i], 0.0f);
  }
}

/* The first bucket width of a take with no target (#1936): about 5 ms at
 * 48 kHz, so a short take still has a shape; it doubles as the take grows. */
#define LE_CAP_VIZ_WIDTH0 256.0

/* Where capture frame [f] of track [ch]'s take draws, in frames from the
 * first bucket: at its press for a defining take; over a master at its place
 * in the loop, which a target wraps (SEG-202). A take with no target does not
 * wrap, so what the record offset puts before the loop top draws at it. */
static inline int64_t le_cap_viz_at(const le_engine* e, int32_t ch,
                                    int64_t f) {
  const int64_t p = f + e->cap_viz_origin[ch];
  if (e->cap_viz_target[ch] > 0) return p % e->cap_viz_target[ch];
  return p > 0 ? p : 0;
}

/* Draws the take in flight into track [ch]'s waveform buckets (#1936), once
 * per block: [peak] is the block's loudest captured input, [captured] the
 * frames captured since the press, [target] where the take ends by itself
 * (0: only a press). [loop] is the master's length, 0 for a defining take,
 * and [phase] the loop frame the take's first frame plays at (the press less
 * the record offset). Every bucket the block's frames fall in keeps the
 * loudest peak it has seen. A take with no target merges neighbouring
 * buckets into the first half and doubles the width when it outgrows them: a
 * defining take's shape always spans what has been captured, one over a
 * master spans 1, 2, 4 or 8 loops. The merge is a 512-float pass once per
 * doubling. */
static void le_capture_viz_tap(le_engine* e, int32_t ch, int32_t captured,
                               int32_t target, int32_t loop, int32_t phase,
                               float peak) {
  _Atomic uint32_t* viz = e->a_track_viz[ch];
  /* A new take, or one that restarted before the last one was settled. */
  if (!e->cap_viz_on[ch] || captured < e->cap_viz_seen[ch]) {
    e->cap_viz_on[ch] = 1;
    e->cap_viz_seen[ch] = 0;
    e->cap_viz_target[ch] = target;
    e->cap_viz_width[ch] = target > 0 ? (double)target / LE_VIZ_POINTS
                           : loop > 0 ? (double)loop / LE_VIZ_POINTS
                                      : LE_CAP_VIZ_WIDTH0;
    int32_t origin = loop > 0 ? phase : 0;
    if (target > 0) {
      origin %= target;
      if (origin < 0) origin += target;
    }
    e->cap_viz_origin[ch] = origin;
    e->track_viz_bucket[ch] = -1;
    for (int i = 0; i < LE_VIZ_POINTS; ++i) store_f32(&viz[i], 0.0f);
  }
  const int32_t seen = e->cap_viz_seen[ch];
  if (captured <= seen) return;
  const int32_t span = e->cap_viz_target[ch];
  const int fixed = span > 0;
  double w = e->cap_viz_width[ch];
  e->cap_viz_seen[ch] = captured;
  /* The seam's crossfade captures a few frames past a target. */
  if (fixed && captured > span) captured = span;
  if (captured <= seen) return;
  const int64_t from = le_cap_viz_at(e, ch, seen);
  const int64_t to = le_cap_viz_at(e, ch, (int64_t)captured - 1);
  int32_t last = (int32_t)((double)to / w);
  while (!fixed && last >= LE_VIZ_POINTS) {
    for (int i = 0; i < LE_VIZ_POINTS / 2; ++i) {
      const float a = load_f32(&viz[2 * i]);
      const float b = load_f32(&viz[2 * i + 1]);
      store_f32(&viz[i], a > b ? a : b);
    }
    for (int i = LE_VIZ_POINTS / 2; i < LE_VIZ_POINTS; ++i) {
      store_f32(&viz[i], 0.0f);
    }
    w *= 2.0;
    last = (int32_t)((double)to / w);
  }
  e->cap_viz_width[ch] = w;
  if (last >= LE_VIZ_POINTS) last = LE_VIZ_POINTS - 1;
  int32_t first = (int32_t)((double)from / w);
  if (first >= LE_VIZ_POINTS) first = LE_VIZ_POINTS - 1;
  /* The block's frames are one run of buckets, or two where the take wraps at
   * the loop top: to the last bucket, then on from the first. */
  const int wraps = to < from;
  for (int32_t i = first; i <= (wraps ? LE_VIZ_POINTS - 1 : last); ++i) {
    if (peak > load_f32(&viz[i])) store_f32(&viz[i], peak);
  }
  for (int32_t i = 0; wraps && i <= last; ++i) {
    if (peak > load_f32(&viz[i])) store_f32(&viz[i], peak);
  }
  store_i32(&e->a_cap_viz_filled[ch], loop > 0 ? LE_VIZ_POINTS : last + 1);
}

/* Maps the closed take's buckets onto its loop of [len] frames (#1936), so
 * the first lap already has its shape: loop bucket j takes the loudest
 * capture bucket its frames came from. Capture frame f landed at loop frame
 * (f + [phase]) mod len: 0 for a defining take, the press's phase less the
 * record offset for a take over a master. The playback tap then rewrites
 * each bucket as the playhead leaves it, as before. No-op when no take was
 * drawn. */
static void le_capture_viz_settle(le_engine* e, int32_t ch, int32_t len,
                                  int32_t phase) {
  if (!e->cap_viz_on[ch]) return;
  e->cap_viz_on[ch] = 0;
  store_i32(&e->a_cap_viz_filled[ch], 0);
  e->track_viz_bucket[ch] = -1;
  e->track_viz_accum[ch] = 0.0f;
  _Atomic uint32_t* viz = e->a_track_viz[ch];
  float src[LE_VIZ_POINTS];
  for (int i = 0; i < LE_VIZ_POINTS; ++i) src[i] = load_f32(&viz[i]);
  const double w = e->cap_viz_width[ch];
  const int32_t span = e->cap_viz_target[ch];
  int64_t seen = e->cap_viz_seen[ch];
  if (span > 0 && seen > span) seen = span;
  int64_t shift = (int64_t)phase % len;
  if (shift < 0) shift += len;
  for (int j = 0; j < LE_VIZ_POINTS; ++j) {
    const int64_t l0 = (int64_t)j * len / LE_VIZ_POINTS;
    int64_t l1 = (int64_t)(j + 1) * len / LE_VIZ_POINTS;
    if (l1 <= l0) l1 = l0 + 1;
    float best = 0.0f;
    /* The loop bucket's frames, back in capture order: one run, or two
     * where the take's start falls inside the bucket. */
    for (int64_t lf = l0; lf < l1;) {
      int64_t f = lf - shift;
      if (f < 0) f += len;
      int64_t run = l1 - lf;
      if (f + run > len) run = len - f;
      const int64_t at = le_cap_viz_at(e, ch, f);
      if (span > 0 && at + run > span) run = span - at;
      const int64_t f_end = f + run < seen ? f + run : seen;
      if (f < seen) {
        int32_t k0 = (int32_t)((double)at / w);
        int32_t k1 = (int32_t)((double)le_cap_viz_at(e, ch, f_end - 1) / w);
        if (k1 >= LE_VIZ_POINTS) k1 = LE_VIZ_POINTS - 1;
        for (int32_t k = k0; k <= k1; ++k) {
          if (src[k] > best) best = src[k];
        }
      }
      lf += run;
    }
    store_f32(&viz[j], best);
  }
}

/* Forgets a snapped close (SEG-226, SEG-321), once it finalized or its take
 * ended. */
static inline void le_take_snap_reset(le_track* t) {
  t->snap_press = 0;
  t->snap_at = 0;
  t->snap_cut = 0;
  t->snap_end = 0;
  t->snap_end_state = 0;
}

static void le_take_fade_start(le_engine* e, le_track* t, int32_t len);

/* Marks the snapped close's Undo material as being written, until
 * le_take_snap_publish raises the sequence to the same number: control reads
 * none of it meanwhile. */
static inline void le_take_snap_rec_begin(le_engine* e) {
  atomic_store_explicit(
      &e->a_snap_rec_begin,
      atomic_load_explicit(&e->a_snap_rec_seq, memory_order_relaxed) + 1u,
      memory_order_relaxed);
  atomic_thread_fence(memory_order_release);
}

static void finalize_master(le_engine* e, le_track* t, int32_t end_state,
                            uint64_t frame) {
  /* A mute deferred during the take lands with the finalize (and blocks a
   * rec/dub continuation into OVERDUBBING — see le_consume_pending_mutes). */
  end_state = le_consume_pending_mutes(e, t, end_state, 1, frame);
  const int32_t len = t->record_pos > 0 ? t->record_pos : 1;
  le_take_fade_start(e, t, len);
  /* A close that snapped to the beat (SEG-226, SEG-321) plays on from the
   * frames a late press recorded past the line, however the close came
   * (deferred for the seam, or cut short by a hand-off or a freeze): always
   * less than the loop, which holds at least one beat and the press at most
   * half of one. One that had to close before its line (le_take_close_early)
   * plays on from where the take had got to. */
  int32_t phase = 0;
  if (len == t->snap_cut) {
    phase = t->snap_at > 0         ? t->snap_at
            : t->snap_press > len ? t->snap_press - len
                                   : 0;
  }
  if (phase >= len) phase = 0;
  if (t->snap_press > 0 && len == t->snap_cut && len != t->snap_press) {
    /* The count is of beats heard in the take: with a tempo set, closing on
     * the beat is how every loop closes, and nothing reports it. */
    if (load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE) {
      atomic_fetch_add_explicit(&t->a_take_snaps, 1u, memory_order_relaxed);
    }
    le_take_snap_rec_begin(e);
    /* What its Undo needs, published at the next block start (once the
     * heard post-pass has folded and saved this block's images). */
    const int32_t ch = (int32_t)(t - e->tracks);
    e->snap_rec_ch = ch;
    e->snap_rec_press = t->snap_press;
    e->snap_rec_len = len;
    e->snap_rec_n =
        e->snap_save_ch == ch && e->snap_save_len == len ? e->snap_save_n : 0;
    e->snap_rec_slot = load_i32(&t->lanes[0].a_live);
    e->snap_rec_ready = 1;
  } else {
    e->snap_save_ch = -1;
  }
  le_take_snap_reset(t);
  /* Free/Song mode (B2b + B4, index Architecture §4): this track's OWN
   * clock, not the shared master. Neither mode has a single shared loop
   * (song-mode-spec §1: Free is "four un-synced, independently playing"
   * tracks; Song is "four looper tracks that can vary in length and be
   * played back independently" — §2's engine-consequences note calls Song's
   * transport "structurally identical" to Free's) — up to 8 independent
   * lengths, each established by that track's own defining recording, so
   * e->clock / a_master_len / loop_iteration must stay untouched here
   * (dormant at whatever they already are — 0 in practice: a switch INTO
   * Free/Song resets the master on the way in (le_apply_mode_switch), and
   * le_engine_configure / handle_clear reset it alongside every track
   * whenever the rig goes fully empty, so no Multi-mode residue can reach a
   * Free/Song-mode finalize). sync_grid_to_loop / le_apply_length_preset_tempo are Multi
   * mode's "this ONE loop derives/rounds THE session tempo" logic (D7) —
   * with several independent lengths there is no single loop to derive a
   * session-wide tempo from, so neither runs for a Free/Song-mode finalize:
   * BPM/signature stay exactly what the session already has (D7: session-
   * wide, set manually/tapped, never derived from one of several independent
   * per-track lengths — song-mode-spec §2 Q6 confirms Song, like Free, has
   * no per-section tempo). This does NOT disable quantize/length presets in
   * Free/Song mode — le_arm_length_preset_target's auto-finalize target
   * (consumed above this function, in advance_transport_frame) is a pure
   * function of the GLOBAL tempo grid (tempo_grid.h takes bpm/signature/
   * sample_rate as parameters, never track-bound state) and already
   * composes per-track unmodified; only the POST-hoc "derive/round the
   * session tempo from THIS take's length" step below is Multi-mode-only. */
  const int32_t mode = load_i32(&e->a_looper_mode);
  const int free_mode = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  /* The master loop length is established (or re-established, on a hand-off
   * finalize) right here — this is the live-record-path call site for the
   * LE_PLOG_LOOP_LENGTH_LOCKED transport fact (the other is LE_CMD_COMMIT_
   * SESSION, for session import), with the position of this frame. After the
   * mix, the shared clock still ticks on this frame and the next one plays
   * position + 1; a track's own clock does not, and the next frame plays its
   * index [phase], so this frame's position is the one before (SEG-259). */
  le_plog_push(e, frame,
              (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED,
                           .lock_log = {len, free_mode && e->fire_after_mix
                                                 ? (phase + len - 1) % len
                                                 : phase}});
  if (free_mode) {
    le_loop_clock_set_length(&t->free_clock, len);
    t->free_clock.position = phase;
    t->free_iteration = 0; /* this track's own loop just (re)started */
    /* Re-arm this track's own viz bucket cursor (mirrors the loop_viz_bucket
     * re-arm master finalizes get for free by always being preceded by an
     * all-empty reset — see le_engine_configure / handle_clear doc). */
    e->track_viz_bucket[(int32_t)(t - e->tracks)] = -1;
  } else {
    le_back_laps_move(e, 0, len);
    le_loop_clock_set_length(&e->clock, len);
    e->clock.position = phase;
    e->loop_iteration = 0; /* the base loop just (re)started */
    store_i32(&e->a_master_len, len);
  }
  le_track_set_len(t, len);
  le_capture_viz_settle(e, (int32_t)(t - e->tracks), len, 0);
  store_i32(&t->a_multiple, 1); /* the defining track is one base loop */
  store_i32(&t->a_sync_divisor, 0); /* a defining track is never a division */
  le_audio_rev_bump(t); /* [R1] record finalize: fresh content */
  atomic_store_explicit(&t->a_state, end_state, memory_order_release);
  le_primary_reconcile(e); /* the first completed take takes the crown */
  t->start_iter = 0;
  /* the loop (re)starts here, or plays on in time after a snapped press */
  e->trk_play_pos[(int32_t)(t - e->tracks)] = phase;
  /* This track leaves RECORDING here regardless of end_state — even the
   * OVERDUBBING case is a record-to-overdub toggle, not a continuation of the
   * same recording. The take id (#819) both rides the RECORD_END payload and
   * publishes to a_settled_take_id, so the snapshot names this exact take as
   * the settled one. */
  {
    const int32_t fm_ch = (int32_t)(t - e->tracks);
    le_plog_push(e, frame,
                (le_command){.code = LE_PLOG_RECORD_END,
                             .take = {.channel = fm_ch,
                                      .take_id = t->take_seq}});
    store_i32(&t->a_settled_take_id, t->take_seq);
    if (end_state == LE_TRACK_STOPPED) le_perf_take_stopped(e, t, frame);
  }
  /* A6/D17: an N-bars length preset that finalizes WITHOUT its auto-finalize
   * target having been armed (click was off, or click was on but no tempo
   * existed at record start — le_arm_length_preset_target) derives tempo from
   * the actual length / N instead of the normal AUTO path. An armed target
   * (target reached on time, OR an early press that disarms it — D17) takes
   * the normal path unchanged: on-time, the existing tempo already makes len
   * round back to bars == N; early, the shorter take rounds to whatever bars
   * it actually spans, exactly the "early press disarms the preset" rule.
   * Free mode (see above): skipped outright — no session-tempo derivation
   * from a single independent length. */
  const int32_t preset_bars = load_i32(&t->a_length_preset_bars);
  const int32_t fm_track = (int32_t)(t - e->tracks);
  /* #1936: the take the beat analysis heard, when its tempo is about to be
   * derived from its length alone. */
  const int analyzed = e->ana_on && e->ana_track == fm_track &&
                       le_analysis_wanted(e, fm_track);
  if (!free_mode) {
    if (preset_bars > 0 && t->length_preset_target_frames == 0) {
      le_apply_length_preset_tempo(e, len, preset_bars);
    } else {
      sync_grid_to_loop(e, len);
    }
    le_tempo_latch(e); /* the tempo this master was recorded at (#1179) */
  }
  if (e->ana_on && e->ana_track == fm_track) {
    e->ana_on = 0;
    store_i32(&e->a_ana_track, -1);
    if (analyzed &&
        load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_DERIVED) {
      /* The bars just derived (nearest 120 BPM) stand until the analysis
       * answers, which may read the loop as another whole bar count. */
      int32_t num = load_i32(&e->a_ts_num);
      if (num <= 0) num = 4;
      le_analysis_end(e->analysis, len, num);
      e->ana_wait = 1;
      e->ana_wait_len = len;
      e->ana_wait_frames = 0;
      store_i32(&e->a_tempo_settling, 1);
    } else {
      le_analysis_abort(e->analysis);
    }
  }
  t->length_preset_target_frames = 0; /* consumed; the next take re-arms */
  le_track_time_take(e, t); /* a tempo derived from the take counts too */
  if (end_state == LE_TRACK_OVERDUBBING) le_dub_session_start(e, t);
}

/* Seam-crossfade overlap length (~10 ms): the frames captured past the loop
 * point and folded into the head. Also the minimum half-loop the master must
 * span to be eligible (it needs head + tail room plus steady audio between). */
static int32_t seam_xfade_frames(const le_engine* e) {
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  return sr / 100;
}

/* Whether the seam overlap [len, len + F) actually fits every active lane's
 * LIVE buffer, and the loop is long enough to host head + tail with steady
 * audio between (#728). Undo can swap a loop-length-quantized snapshot slot
 * into a_live, so the recording cap is NOT a safe bound — the slot's own
 * allocated capacity is. Returns F when the fold may run, 0 otherwise; every
 * seam path gates on this, so no path can read or write past a lane buffer. */
static int32_t seam_room(const le_engine* e, le_track* t, int32_t len) {
  const int32_t F = seam_xfade_frames(e);
  if (F <= 0 || len < 2 * F) return 0;
  const int32_t n = le_lanes_active(t);
  for (int32_t l = 0; l < n; ++l) {
    le_lane* ln = &t->lanes[l];
    const int32_t live = load_i32(&ln->a_live);
    if (ln->pool[live] == NULL) continue; /* lazily NULL: nothing to fold */
    if (ln->pool_cap[live] < len + F) return 0;
  }
  return F;
}

/* The equal-gain (linear) seam fold, the ONE crossfade every loop seam gets
 * (#728). Morphs each head sample [0, F) from the captured continuation
 * [len, len + F) — which follows len-1 naturally — into the original head, so
 * the wrap len-1 -> 0 is continuous. Equal-gain, not equal-power, because the
 * two signals are the performance and its own continuation, i.e. highly
 * correlated: linear weights sum to exactly 1.0 so correlated material passes
 * at unity, where equal-power (sin/cos) would bump it to sqrt(2)x (+3 dB) at
 * mid-fade (#256). Callers gate on seam_room; the per-lane capacity check
 * below repeats it against the live slot AS OF NOW, because the control thread
 * can swap a shorter loop-length-quantized undo slot into a_live in between. */
static void le_seam_fold(le_track* t, int32_t len, int32_t F) {
  const int32_t n = le_lanes_active(t);
  for (int32_t l = 0; l < n; ++l) {
    const int32_t live = load_i32(&t->lanes[l].a_live);
    float* b = t->lanes[l].pool[live];
    if (b == NULL || t->lanes[l].pool_cap[live] < len + F) continue;
    le_seam_fold_head(b, b + len, F);
  }
}

/* Applies the SAME fold to the undo layers in flight (#728). When a take
 * finalizes straight into OVERDUBBING (rec/dub — the common press) the dub's
 * layer starts saving the loop immediately, and a quantized rec/dub finalizes
 * ON the loop top, so during the F overlap frames the write head sweeps
 * 0..F-1 and the layer gets the head BEFORE the fold rewrites it. Without this
 * the first undo would swap in a layer whose head still splices — a silent
 * revert to the pre-#728 behaviour, undoable only by undoing again.
 *
 * The layer holds the pre-pass image, and the corrected pre-pass image is the
 * FOLDED head: the continuation belongs to the take that just finalized, i.e.
 * to exactly the content the layer is an image of. So this is the identical
 * arithmetic on the identical pre-value, just stored in the layer — the
 * continuation is read from the live slot because the shadow is loop-length
 * quantized and has no [len, len + F) region of its own.
 *
 * A chunk a layer does not hold yet is folded speculatively and that is
 * harmless: the layer gets it later as a whole copy of the live one, which by
 * then is folded. A layer whose pass ends inside the F frames waits for the
 * fold before it leaves (le_dub_try_retire). Gated on a_layer_in_flight so a
 * merely pre-armed spare is never touched. */
static void le_seam_fold_dub_shadow(le_track* t, int32_t len, int32_t F) {
  if (!load_i32(&t->a_layer_in_flight)) return;
  const int32_t layers[2] = {t->dub_slot, t->dub_retire_slot};
  const int32_t n = le_lanes_active(t);
  for (int i = 0; i < 2; ++i) {
    const int32_t slot = layers[i];
    for (int32_t l = 0; slot >= 0 && l < n; ++l) {
      le_lane* ln = &t->lanes[l];
      const int32_t live = load_i32(&ln->a_live);
      /* Structural, not currently reachable: track_acquire_slot excludes `live`
       * when it arms a shadow, so slot != live. If that ever stopped holding,
       * folding here would run le_seam_fold's arithmetic a SECOND time over the
       * same head — the one way this function could corrupt rather than merely
       * miss. Cheaper to rule out than to reason about. */
      if (slot == live) continue;
      const float* b = ln->pool[live];
      float* sb = ln->pool[slot];
      if (b == NULL || sb == NULL) continue;
      /* The second audio-thread read of the non-atomic pool_cap (#728) — see
       * the invariant stated at the `cap` snapshot in mix_tracks_frame. That
       * argument covers the LIVE slot; this one also reads a SHADOW slot's cap,
       * and the same "never resized under the audio thread" property holds for
       * it: track_acquire_slot excludes live, both history stacks and
       * outstanding_slots when it picks a shadow, so le_lane_ensure_slot can
       * never grow a slot that is armed or on its way out, and
       * le_lane_shrink_slot runs only from le_handle_retired — after the audio
       * thread has let go of the slot and pushed the retire event, i.e. after
       * it can no longer name the slot. So (pointer, cap) is immutable here
       * too. */
      if (ln->pool_cap[live] < len + F || ln->pool_cap[slot] < F) continue;
      le_seam_fold_head(sb, b + len, F);
    }
  }
}

/* A linear fade out over `f` frames that ends (weight 0) at position `last`,
 * modulo `len`, on every active lane of pool slot `slot` (-1 = each lane's
 * live slot). Lanes whose slot is missing or shorter than `len` are skipped,
 * the same capacity rule as le_seam_fold. */
static void le_lanes_fade_out_to(le_engine* e, le_track* t, int32_t slot,
                                 int32_t last, int32_t len, int32_t f) {
  if (len <= 0 || f <= 0 || f > len || last < 0 || last >= len) return;
  const int32_t n = le_lanes_active(t);
  for (int32_t l = 0; l < n; ++l) {
    le_lane* ln = &t->lanes[l];
    const int32_t s = slot >= 0 ? slot : load_i32(&ln->a_live);
    float* b = ln->pool[s];
    if (b == NULL || ln->pool_cap[s] < len) continue;
    le_plane_fade_out_to(b, last, len, f);
  }
  const int32_t s = slot >= 0 ? slot : load_i32(&t->lanes[0].a_live);
  le_heard_op(e, t, (le_heard_rec){.kind = LE_HEARD_REC_FADE_OUT,
                                   .slot = (int16_t)s, .slot2 = -1,
                                   .a = last, .b = len, .c = f});
}

/* Takes pool slot [slot] for the layer of the pass that writes next (the undo
 * layers of an overdub, below). It holds nothing yet. Cleared here and not by
 * control: after a Clear the callback marks chunks until it takes the command,
 * and control may have given the map to another shadow by then. */
static void le_dub_arm(le_track* t, int32_t slot) {
  t->dub_slot = slot;
  t->dub_held = 0;
  t->dub_ended = 0;
  t->dub_played = 0;
  t->dub_fold = 0;
  /* It may have served a pass over this loop before: then it would look as if
   * this one had saved something. */
  atomic_store_explicit(&le_dub_saved_of(t, slot)->from, NULL,
                        memory_order_release);
  for (int heard = 0; heard < 2; ++heard) {
    le_dub_map_fill(le_dub_saved_of(t, slot)->map[heard], t->dub_len, 0u);
  }
  t->dub_map = le_dub_saved_of(t, slot)->map[0];
}

/* ---- the Sync fold (SEG-200) ----
 *
 * A later take in Sync or Band, with a primary, waits for the primary's
 * loop top, except a sound start, which begins at the first sounding frame,
 * anywhere in the loop. Its head is phase-locked: take frame j lands at
 * index record_start + j - offset (modulo a fixed multiple's own wrap). Its length L is chosen from how long
 * it was played (le_sync_choose_ratio), so a take pressed late in the loop
 * can sit partly or wholly past L. The fold moves those frames to where a
 * write head wrapping at L would have put them, index modulo L, as a fixed
 * multiple's head does while it records: the take keeps its first L frames
 * in place on the loop. The destinations it fills held the silence before the
 * press.
 *
 * What was played past L (the round-down) is not dropped (SEG-276): the same
 * fold lays it over the take's start, where a dub going on from the take's end
 * would have written it, at full level over the take, whatever the overdub
 * feedback: the player was recording, not overdubbing. The take alone goes to
 * the armed shadow, so it retires as one undo layer through an ordinary dub
 * session (dub_fold). It is always shorter than one pass: le_sync_ratio_pow
 * keeps less than 7/8 of the next length, and a take ends by itself at the
 * longest one. With no shadow it is dropped and counted
 * (a_take_extra_dropped), and so is, uncounted, a part under
 * LE_TAKE_EXTRA_MIN_MS; the take is kept as before.
 *
 * Moving up to a loop of audio at once would break the callback's budget,
 * so le_fold_step moves bounded runs: a first one inside the finalize,
 * then one per block from le_dub_block_update, at the rate an undo layer is
 * filled. It visits the destinations in the order the dub's write head and
 * playback reach them, from the take's end on, and moves at least as many
 * positions per block as the block has frames, so neither ever meets a
 * destination it has not filled. A dub that starts somewhere else (a Stop and
 * another Record send the loop back to its top) has the chunk it is about to
 * write made for it first (le_fold_chunk). Until the fold is done the track
 * holds a_layer_in_flight, which every reader and editor of a live slot
 * already waits on. */

/* Where the write head put the take's logical index [i]. */
static inline int32_t le_fold_phys(const le_track* t, int64_t i) {
  return (int32_t)(t->fold.wrap > 0 ? i % t->fold.wrap : i);
}

/* Makes [run] destinations of fold [f] from [q] on, none past the length, on
 * [t]'s clean slots. */
static void le_fold_run(le_track* t, const le_fold* f, int32_t q,
                        int32_t run) {
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    float* b = ln->pool[f->slot];
    if (b == NULL || ln->pool_cap[f->slot] < f->len) continue;
    le_plane_fold(b, ln->pool_cap[f->slot],
                  f->shadow >= 0 ? ln->pool[f->shadow] : NULL, f, q, run);
  }
}

/* Takes the next run of destinations off fold [f]'s walk: up to [budget] of
 * them from *[q] on. The chunks [made] holds were made ahead of the walk
 * (le_fold_chunk), and it steps over them. Returns how many, 0 when none are
 * left. */
static int32_t le_fold_next(le_fold* f, const _Atomic uint32_t* made,
                            int32_t budget, int32_t* q) {
  while (f->left > 0) {
    const int32_t at = f->q;
    const int skip = le_dub_map_has(made, at >> LE_DUB_CHUNK_SHIFT);
    int32_t run = f->len - at;
    if (run > f->left) run = f->left;
    if (!skip && run > budget) run = budget;
    /* As far as the chunks are all made, or all still to make. */
    int32_t next = (at | (LE_DUB_CHUNK - 1)) + 1;
    while (next < at + run &&
           le_dub_map_has(made, next >> LE_DUB_CHUNK_SHIFT) == skip) {
      next += LE_DUB_CHUNK;
    }
    if (next < at + run) run = next - at;
    f->q = at + run == f->len ? 0 : at + run;
    f->left -= run;
    if (skip) continue;
    *q = at;
    return run;
  }
  return 0;
}

/* How many positions from [at] on lie on one side of the stretch of [n] that
 * begins at [from], modulo [len]; *[inside] says whether it is within. */
static inline int32_t le_loop_side(int32_t at, int32_t from, int32_t n,
                                   int32_t len, int* inside) {
  const int32_t in = at >= from ? at - from : at - from + len;
  *inside = in < n;
  return (in < n ? n : len) - in;
}

/* Makes chunk [c] of [t]'s running fold now, for a dub that is about to write
 * there. The walk steps over it when it comes to it. */
static void le_fold_chunk(le_engine* e, le_track* t, int32_t c) {
  const le_fold* f = &t->fold;
  int32_t at = c << LE_DUB_CHUNK_SHIFT;
  const int32_t end = f->len - at < LE_DUB_CHUNK ? f->len : at + LE_DUB_CHUNK;
  while (at < end) {
    int ahead; /* the walk has not been there yet */
    int32_t run = le_loop_side(at, f->q, f->left, f->len, &ahead);
    if (run > end - at) run = end - at;
    if (ahead) {
      le_fold_run(t, f, at, run);
      le_heard_op(e, t, (le_heard_rec){.kind = LE_HEARD_REC_FOLD,
                                       .slot = (int16_t)f->slot,
                                       .slot2 = (int16_t)f->shadow,
                                       .b = at, .c = run});
    }
    at += run;
  }
  le_dub_map_add(e->fold_map[t - e->tracks], c);
}

/* Moves up to [budget] frames of [t]'s fold. A slot or length that changed
 * under it (a clear, an undo, a reopen) ends it: the content it was moving
 * is gone. */
static void le_fold_step(le_engine* e, le_track* t, int32_t budget) {
  le_fold* f = &t->fold;
  if (f->left <= 0) return;
  const int32_t len = load_i32(&t->lanes[0].a_len);
  const int empty = load_i32(&t->a_state) == LE_TRACK_EMPTY;
  /* The control thread zeroes the length ahead of its CLEAR: the fold waits
   * for that command, which keeps what is left of it (le_fold_hold). */
  if (len == 0 && !empty) return;
  if (f->len <= 0 || load_i32(&t->lanes[0].a_live) != f->slot ||
      len != f->len || empty) {
    f->left = 0;
    if (t->dub_fold > 0) le_dub_arm(t, t->dub_slot); /* its layer with it */
    return;
  }
  const _Atomic uint32_t* const made = e->fold_map[t - e->tracks];
  int32_t q;
  int32_t run;
  while (budget > 0 && (run = le_fold_next(f, made, budget, &q)) > 0) {
    le_fold_run(t, f, q, run);
    le_heard_op(e, t, (le_heard_rec){.kind = LE_HEARD_REC_FOLD,
                                     .slot = (int16_t)f->slot,
                                     .slot2 = (int16_t)f->shadow,
                                     .b = q, .c = run});
    budget -= run;
  }
}

/* Keeps what is left of [t]'s fold for the control thread, as a Clear or an
 * Undo empties the track (SEG-267): the slots are its own from the command's
 * acknowledgement on, and it has no deadline there. */
static void le_fold_hold(le_engine* e, le_track* t) {
  const int32_t ch = (int32_t)(t - e->tracks);
  _Atomic uint32_t* const made = e->fold_map[ch];
  e->fold_map[ch] = e->held_fold_map[ch];
  e->held_fold_map[ch] = made;
  t->held_fold = t->fold;
  t->held_fold.shadow =
      t->dub_fold > 0 && t->dub_slot >= 0 ? t->dub_slot : -1;
  if (t->held_fold.shadow >= 0) {
    /* Control files that layer without le_file_pass_key (SEG-278). */
    store_i32(&t->a_slot_timed[t->held_fold.shadow], t->pass_timed);
  }
  t->fold.left = 0;
  t->dub_fold = 0;
}

#ifndef LE_MIX_HEARD_TU
int32_t le_fold_finish_held(le_engine* e, int32_t ch, int32_t slot) {
  le_track* t = &e->tracks[ch];
  le_fold* f = &t->held_fold;
  const int32_t shadow = f->shadow;
  if (f->len <= 0 || f->slot != slot) return -1;
  int32_t q;
  int32_t run;
  while ((run = le_fold_next(f, e->held_fold_map[ch], INT32_MAX, &q)) > 0) {
    le_fold_run(t, f, q, run);
    le_heard_fold_held(e, ch, f, q, run);
  }
  f->shadow = -1;
  f->len = 0;
  return shadow;
}
#endif /* LE_MIX_HEARD_TU */

/* The armed shadow a take's part past its length can keep the take alone in,
 * or -1: one every recorded lane has a buffer for, on a track with no earlier
 * session still winding down. */
static int32_t le_fold_shadow(le_track* t, int32_t len) {
  const int32_t s = t->dub_slot >= 0 ? t->dub_slot : t->dub_spare;
  if (s < 0 || load_i32(&t->a_layer_in_flight)) return -1;
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    const le_lane* ln = &t->lanes[l];
    if (ln->pool[load_i32(&t->lanes[l].a_live)] == NULL) continue;
    if (ln->pool[s] == NULL || ln->pool_cap[s] < len) return -1;
  }
  return s;
}

/* The shortest part past a take's length that becomes an overdub. */
#define LE_TAKE_EXTRA_MIN_MS 40

/* Plans [t]'s fold into [len] for a take the write head wrote with record
 * offset [off]; nothing to plan when all that was played already sits inside
 * [len]. [dub]: a dub goes on from the finalize. [cut]: how far the heads are
 * past the take's end then (capture_cut). Runs before the taper, which fades
 * the frames where they lie. */
static void le_fold_plan(le_engine* e, le_track* t, int32_t len, int32_t off,
                         int dub, int32_t cut) {
  t->fold = (le_fold){.shadow = -1};
  const int32_t k = le_effective_multiple(e);
  const int32_t wrap = k >= 1 && e->clock.length > 0 ? k * e->clock.length : 0;
  /* A head that wrapped at len already put the take there. One that wrapped
   * at less is not a layout this can reason about (Sync takes end at their
   * fixed multiple, so it does not arise). */
  if (len <= 0 || (wrap > 0 && wrap <= len)) return;
  const int64_t s = (int64_t)t->record_start - off;
  int64_t kept = (int64_t)t->record_pos - off - s;
  int64_t extra = kept - len;
  if (kept > len) kept = len;
  /* Never written past the buffer's end, and at most one pass. */
  if (s + len + extra > e->max_loop_frames) {
    extra = (int64_t)e->max_loop_frames - s - len;
  }
  if (extra > len) extra = len;
  const int32_t from = s < 0 ? (int32_t)-s : 0;
  const int32_t held = (int32_t)extra - from;
  int32_t fade = seam_xfade_frames(e);
  /* The loop wraps from the take's end on what was played there, also when
   * that is too short to be an overdub, or has no layer to be one on. */
  const int32_t seam = wrap == 0 && from == 0 && held >= fade ? fade : 0;
  int32_t shadow = -1;
  /* A press a little late is not an overdub the player made: its Undo would
   * seem to do nothing. With a dub going on ([dub]) it is part of that. */
  const int32_t least =
      dub ? 1 : (int32_t)((int64_t)e->sample_rate * LE_TAKE_EXTRA_MIN_MS / 1000);
  if (wrap > 0 || held < least) {
    extra = 0;
  } else {
    shadow = le_fold_shadow(t, len);
    if (shadow < 0) {
      extra = 0;
      atomic_fetch_add_explicit(&e->a_take_extra_dropped, 1u,
                                memory_order_relaxed);
    }
  }
  if (kept <= 0 || (s + kept <= len && extra == 0 && seam == 0)) return;
  if (fade > held / 2) fade = held / 2;
  /* From where the write head is now, so it stays behind the fold. A wrapped
   * take moves in order from its own end. */
  int64_t q = ((int64_t)t->record_pos + (wrap > 0 ? 0 : cut) - off) % len;
  if (q < 0) q += len;
  memset((void*)e->fold_map[t - e->tracks], 0,
         le_dub_map_words(len) * sizeof(uint32_t));
  t->fold = (le_fold){.left = len,
                      .q = (int32_t)q,
                      .len = len,
                      .src0 = (int32_t)s,
                      .kept = (int32_t)kept,
                      .wrap = wrap,
                      .slot = load_i32(&t->lanes[0].a_live),
                      .shadow = shadow,
                      .extra = (int32_t)extra,
                      .from = extra > 0 ? from : 0,
                      .fade = fade,
                      .on = dub && cut == 0,
                      .seam = seam};
}

/* Starts [t]'s planned fold at the end of its finalize: holds the track in
 * flight (unless a dub session already does) and moves the first chunk now,
 * enough to stay ahead of playback for the rest of this block and of the
 * record offset between the dub's write head and the read head. */
static void le_fold_start(le_engine* e, le_track* t) {
  if (t->fold.left <= 0) return;
  t->fold_owns_flight = !load_i32(&t->a_layer_in_flight);
  if (t->fold_owns_flight) {
    atomic_store_explicit(&t->a_layer_in_flight, 1, memory_order_release);
  }
  const int32_t lanes = le_lanes_active(t);
  const int32_t off = load_i32(&e->a_record_offset);
  le_fold_step(e, t,
               LE_DRAIN_CHUNK_MAX / (lanes > 0 ? lanes : 1) +
                   (off > 0 ? off : 0));
}

/* le_take_taper_ends for a take the fold is about to move: the same two
 * fades, at the indices the frames sit at before the move (the fold carries
 * them along), and the tail's end as a position in the loop. */
static int le_fold_taper_ends(const le_engine* e, le_track* t, int32_t len,
                              int fade_tail, int32_t* out_tail_end) {
  const int64_t start = t->fold.src0 > 0 ? t->fold.src0 : 0;
  /* What was played past the length goes on from the take's end, in the loop
   * as far as the latency left its start unwritten. */
  const int64_t end =
      (int64_t)t->fold.src0 + t->fold.kept + (t->fold.extra > 0 ? t->fold.from : 0);
  const int64_t span = end - start;
  if (span <= 0 || span >= len) return 0;
  const int32_t f = seam_xfade_frames(e);
  if (f <= 0 || span < 4 * f) return 1;
  /* The modulus the fades wrap at: the head's own, else none inside the
   * lane's capacity. */
  const int32_t m = t->fold.wrap > 0 ? t->fold.wrap : e->max_loop_frames;
  const int32_t first = le_fold_phys(t, start);
  const int32_t last = le_fold_phys(t, end - 1);
  *out_tail_end = (int32_t)((end - 1) % len) + 1;
  const int32_t n = le_lanes_active(t);
  for (int32_t l = 0; l < n; ++l) {
    le_lane* ln = &t->lanes[l];
    const int32_t live = load_i32(&ln->a_live);
    float* b = ln->pool[live];
    if (b == NULL || ln->pool_cap[live] < m) continue;
    le_plane_fade_in_at(b, first, m, f);
  }
  le_heard_op((le_engine*)e, t,
              (le_heard_rec){.kind = LE_HEARD_REC_FADE_IN,
                             .slot = (int16_t)load_i32(&t->lanes[0].a_live),
                             .slot2 = -1, .a = first, .b = m, .c = f});
  if (fade_tail) le_lanes_fade_out_to((le_engine*)e, t, -1, last, m, f);
  return 1;
}

/* #730: the two joins a take that STOPPED EARLY leaves behind.
 *
 * Auto rounds the length UP to whole base loops, and everything the take did
 * not reach stays the digital silence le_prepare_new_capture wrote. A take
 * that does not fill its loop therefore has TWO discontinuities, not one:
 * material -> silence where the playing stopped, and silence -> material
 * where it started. #730 measured the first. The second is as large or
 * larger, and #730's fixture hid it by starting its oscillator at phase 0,
 * which makes the first sample zero. A take begins wherever the performer
 * happens to be, so that sample is arbitrary: measured with the take starting
 * at the signal's peak, the cut is 142x and the join back into the material
 * 598x.
 *
 * So the take is treated as a one-shot with a start and an end, and gets a
 * short linear fade at both: seam_xfade_frames (~10 ms), the same length every
 * other seam in this engine uses.
 *
 * The other two options #730 lists were rejected. Rounding to NEAREST
 * truncates material whenever the performer stops just past the loop top, and
 * removes the step only in the cases where it truncates. Recording PAST the
 * press until the take fills records what the performer did after saying
 * stop, and delays the take by up to a lap. Padding with silence is the only
 * option that keeps exactly what was played, where it was played.
 *
 * WHERE THE MATERIAL IS. The write head maps input frame p to p - offset
 * (latency compensation; frames that map below 0 were never written), and a
 * fixed multiple wraps that modulo its known length. So the material runs from
 * record_start - offset to record_pos - offset in playback order, and it can
 * sit anywhere in the loop: a take pressed mid-loop, or delayed to a grid unit
 * (D8), has silence on BOTH sides, and a fixed-multiple take stopped before
 * its K laps can wrap past the loop end and stop short of its own start. The
 * fades follow the material, modulo the loop length, never position 0.
 *
 * A take that covers the whole loop has no silence to fade into, so it is
 * left alone: its join is take-end against take-start, which is #728's seam,
 * not this one.
 *
 * `fade_tail` is 0 when something else continues the take's end, and only the
 * start is faded then. finalize_new_track passes 0 in two cases:
 *   - #728's fold is armed on the tail (the take ended exactly at the loop
 *     end, with its continuation still being captured). The fold owns the
 *     wrap, and fading the tail out first would put a faded-out last sample
 *     next to the full-amplitude continuation the fold writes into the head.
 *   - The take finalizes into OVERDUBBING (rec/dub). The player keeps playing
 *     and the dub writes the continuation from the take's end on, so a fade
 *     out there would be a dip to zero once per lap. finalize_new_track starts
 *     that dub at full gain so the join is the continuous performance.
 *
 * Returns 1 when the take covers part of its loop but not all of it (whether
 * or not it was long enough to fade), 0 otherwise. *out_tail_end is one past
 * the tail's last sample when the take was long enough to fade (whether or
 * not the tail was faded here), 0 otherwise.
 *
 * FOUR fades of room. Below 4F (~40 ms) the take is left exactly as recorded:
 * with only 2F, a short stab could be entirely envelope (the grid fixtures
 * capture 23 ms, where two 10 ms fades leave 3 ms flat), which changes what
 * was played instead of removing a click. Pinned on both sides by
 * test_take_taper_threshold_leaves_short_takes_alone.
 *
 * Runs synchronously inside the finalize, before the state store and before
 * le_dub_session_start, so a pass the take continues into backs up an already
 * tapered live slot and needs no shadow twin (unlike #728's deferred fold).
 * Bounded: 2F multiplies per lane, once per take. */
static int le_take_taper_ends(const le_engine* e, le_track* t, int32_t len,
                              int32_t offset, int fade_tail,
                              int32_t* out_tail_end) {
  *out_tail_end = 0;
  if (len <= 0) return 0;
  if (t->fold.left > 0) {
    return le_fold_taper_ends(e, t, len, fade_tail, out_tail_end);
  }
  const int32_t ch = (int32_t)(t - e->tracks);
  /* The write head's wrap (mix_tracks_frame, le_truncate_capture_tail). A
   * wrap onto a length other than the loop's is not a layout this can reason
   * about, so it is left as recorded. */
  const int32_t k = le_effective_multiple(e);
  const int32_t wrap = (k >= 1 && e->clock.length > 0) ? k * e->clock.length : 0;
  if (wrap > 0 && wrap != len) return 0;
  int32_t start = t->record_start - offset;
  int32_t end = t->record_pos - offset;
  if (start < 0) start = 0;
  /* Linear writes past the rounded length are outside the loop. */
  if (wrap == 0 && end > len) end = len;
  const int32_t span = end - start;
  if (span <= 0 || span >= len) return 0;
  const int32_t f = seam_xfade_frames(e);
  if (f <= 0 || span < 4 * f) return 1;
  start %= len;
  const int32_t last = (end - 1) % len;
  *out_tail_end = last + 1;
  const int32_t n = le_lanes_active(t);
  for (int32_t l = 0; l < n; ++l) {
    le_lane* ln = &t->lanes[l];
    const int32_t live = load_i32(&ln->a_live);
    float* b = ln->pool[live];
    /* Same (pointer, cap) immutability argument as le_seam_fold: the live
     * slot cannot be resized under the audio thread. */
    if (b == NULL || ln->pool_cap[live] < len) continue;
    le_plane_fade_in_at(b, start, len, f); /* in, from the silence before it */
  }
  le_heard_op((le_engine*)e, t,
              (le_heard_rec){.kind = LE_HEARD_REC_FADE_IN,
                             .slot = (int16_t)load_i32(&t->lanes[0].a_live),
                             .slot2 = -1, .a = start, .b = len, .c = f});
  if (fade_tail) le_lanes_fade_out_to((le_engine*)e, t, -1, last, len, f);
  return 1;
}

/* A defining take an external Start began a moment after its downbeat has
 * silence before its first frame (le_clock_take_from_top): that join fades
 * in as any other take's does. Once per take. */
static void le_take_fade_start(le_engine* e, le_track* t, int32_t len) {
  if (t->record_start <= 0) return;
  int32_t tail_end;
  (void)le_take_taper_ends(e, t, len, 0, 0, &tail_end);
  t->record_start = 0;
}

/* Copies the [n] frames from [at] on, modulo the loop, from pool slot [from] to
 * the same places in [to] (-1: each lane's live slot) on every active lane that
 * has both, and in its heard images. */
static void le_dub_copy(le_engine* e, le_track* t, int32_t from, int32_t to,
                        int32_t at, int32_t n) {
  const int32_t len = t->dub_len;
  const int32_t lanes = le_lanes_active(t);
  const int32_t live0 = load_i32(&t->lanes[0].a_live);
  /* Of a loop at a rate of its own, what is not made here stays missing there
   * (SEG-288). */
  le_own_before_copy(e, (int32_t)(t - e->tracks), lanes,
                     from >= 0 ? from : live0, to >= 0 ? to : live0, at, n);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    const int32_t live = load_i32(&ln->a_live);
    const int32_t s = from >= 0 ? from : live;
    const int32_t d = to >= 0 ? to : live;
    if (ln->pool[s] == NULL || ln->pool[d] == NULL || ln->pool_cap[s] < len ||
        ln->pool_cap[d] < len) {
      continue;
    }
    le_plane_copy_wrapped(ln->pool[d], ln->pool[s], at, n, len);
  }
  le_heard_op(e, t, (le_heard_rec){.kind = LE_HEARD_REC_COPY,
                                   .slot = (int16_t)(from >= 0 ? from : live0),
                                   .slot2 = (int16_t)(to >= 0 ? to : live0),
                                   .a = at, .b = n, .c = len});
}

/* Copies chunk [c] of the loop from live to the layer in pool slot [slot],
 * whose map is [map]. */
static void le_dub_save(le_engine* e, le_track* t, int32_t slot,
                        _Atomic uint32_t* map, int32_t c) {
  const int32_t at = c << LE_DUB_CHUNK_SHIFT;
  const int32_t left = t->dub_len - at;
  le_dub_copy(e, t, -1, slot, at, left < LE_DUB_CHUNK ? left : LE_DUB_CHUNK);
  le_dub_map_saved(map, c, c + 1);
}

/* Chunk [c] of live is about to change: the fold makes it first, and the layer
 * on its way out gets it, where either has not come to it yet. */
static void le_dub_settle_chunk(le_engine* e, le_track* t, int32_t c) {
  if (t->fold.left > 0 && !le_dub_map_has(e->fold_map[t - e->tracks], c)) {
    le_fold_chunk(e, t, c);
  }
  if (t->dub_retire_slot >= 0 && !le_dub_map_has(t->dub_retire_map, c)) {
    le_dub_save(e, t, t->dub_retire_slot, t->dub_retire_map, c);
  }
}

/* The same for every chunk that holds one of the [n] frames ending at [last],
 * modulo the loop. */
static void le_dub_settle_tail(le_engine* e, le_track* t, int32_t last,
                               int32_t n) {
  const int32_t len = t->dub_len;
  if (n > len) n = len;
  int32_t p = last - n + 1;
  if (p < 0) p += len;
  while (n > 0) {
    int32_t next = (p | (LE_DUB_CHUNK - 1)) + 1;
    if (next > len) next = len;
    le_dub_settle_chunk(e, t, p >> LE_DUB_CHUNK_SHIFT);
    n -= next - p;
    p = next == len ? 0 : next;
  }
}

/* The take's undo image after a rec/dub continuation (#730): the first pass's
 * layer holds the take alone, followed by silence, so its tail gets the fade
 * the live slot skipped. Called as that layer starts on its way out. */
static void le_dub_fade_image_tail(le_engine* e, le_track* t) {
  if (t->dub_tail_end <= 0) return;
  const int32_t len = t->dub_len;
  const int32_t last = t->dub_tail_end - 1;
  const int32_t f = seam_xfade_frames(e);
  if (last < len) {
    le_dub_settle_tail(e, t, last, f);
    le_lanes_fade_out_to(e, t, t->dub_retire_slot, last, len, f);
  }
  t->dub_tail_end = 0;
}

/* A stop that ends a rec/dub continuation within F frames of the take's end
 * (#730): the dub wrote only `k` < F frames past it and stops dead there
 * (STOPPED has no punch-out tail), so without this the buffer cuts. Fades the
 * take plus those k frames out, ending at the last one written, in the live
 * slot, and copies all of the fade to the layer, whose image then is what live
 * holds: k frames are too few to be an overdub. A longer continuation is left
 * as the dub wrote it, and only its layer's tail is faded
 * (le_dub_fade_image_tail). */
static void le_dub_stop_tail(le_engine* e, le_track* t) {
  if (t->dub_tail_end <= 0) return;
  const int32_t len = t->dub_len;
  const int32_t f = seam_xfade_frames(e);
  if (t->dub_slot < 0 || len <= 0 || t->dub_tail_end > len || f <= 0) {
    t->dub_tail_end = 0; /* no image to keep in step: leave it as written */
    return;
  }
  const int32_t k = t->dub_phase;
  if (t->dub_ended || k >= f) return;
  const int32_t last = (t->dub_tail_end - 1 + k) % len;
  const int32_t n = f < len ? f : len;
  le_dub_settle_tail(e, t, last, n);
  le_lanes_fade_out_to(e, t, -1, last, len, f);
  le_dub_copy(e, t, -1, t->dub_slot, (last + 1 - n + len) % len, n);
  t->dub_tail_end = 0;
}

/* How far a take may write past its limit: to a line it was told to end on
 * just before, which is at most half a beat of the slowest tempo away, a second
 * (SEG-321), and for its seam. The memory for it is counted (engine_take.c). */
static int32_t le_take_reach(le_engine* e, le_track* t) {
  const int32_t rate = e->sample_rate > 0 ? e->sample_rate : 48000;
  const int64_t reach =
      (int64_t)le_take_cap(e, (int32_t)(t - e->tracks)) + rate + rate / 4;
  return reach < e->max_loop_frames ? (int32_t)reach : e->max_loop_frames;
}

/* Whether the defining take on [t] (channel [ch]) is as long as it can get. */
static int le_take_full(le_engine* e, le_track* t, int32_t ch) {
  if (t->record_pos < le_take_cap(e, ch)) return 0;
  if (t->record_pos >= e->max_loop_frames) return 1;
  const int32_t line =
      t->snap_end > 0 ? t->snap_end : t->length_preset_target_frames;
  return line <= t->record_pos || line > le_take_reach(e, t);
}

/* Under an external clock an Auto defining take ends on whole bars counted
 * from its own start at the master's tempo (#1228 Part 3a, plan D4): a loop
 * that is not a whole number of bars cannot stay in time with the master,
 * and a hand-timed take is typically far more off than slips correct. A
 * press queues the end to the next bar line through the auto-finalize
 * target, so nothing is cut: the take records up to it. A press on a bar
 * line, a fixed length (which stays local) and Free and Song end as they
 * would. Returns 1 when the end was queued. */
static int le_clock_bar_end(le_engine* e, le_track* t, int32_t end_state) {
  /* A take that the clock's loss ends counts them at its last tempo. */
  const int32_t state = e->clock_follow.state;
  if (e->clock_source < 0 ||
      (state != LE_CLOCK_FOLLOW_SYNCED &&
       !(e->take_whole && state == LE_CLOCK_FOLLOW_LOST)) ||
      load_i32(&t->a_length_preset_bars) > 0 ||
      load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE) {
    return 0;
  }
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 0;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den),
                           e->sample_rate > 0 ? e->sample_rate : 48000};
  const double fpbar = le_grid_frames_per_bar(&g);
  if (!(fpbar > 0.0)) return 0;
  const int32_t len = t->record_pos;
  /* Half a frame under, so a take ended on its rounded bar line is whole. */
  double bars = ceil(((double)len - 0.5) / fpbar);
  if (bars < 1.0) bars = 1.0;
  const double target = bars * fpbar;
  /* Within half a frame of the line is on it: the queued end itself lands
   * there, rounded, and must finalize rather than queue the next bar. */
  if (!(target > (double)len + 0.5) || target > (double)le_take_reach(e, t)) {
    return 0;
  }
  t->length_preset_target_frames = (int32_t)llround(target);
  t->bar_end_state = end_state + 1;
  return 1;
}

/* Requests finalize of the *defining master* at its current length. When the
 * loop is long enough and the buffer has room, this defers the finalize: the
 * track keeps RECORDING F more frames so the seam can be crossfaded (see
 * finalize_master_xfade), preserving the recorded length exactly. Otherwise
 * (short loop, no room, or a finalize already in flight) it finalizes now. */
static void request_master_finalize(le_engine* e, le_track* t,
                                    int32_t end_state, uint64_t frame) {
  if (t->xfade_capture > 0) return; /* already deferring — ignore re-entry */
  /* A take that snapped (SEG-226, SEG-321) closes on its beat, not the clock's
   * bar; a late press closes at its line, which the take recorded past. */
  if (t->snap_cut <= 0 && le_clock_bar_end(e, t, end_state)) return;
  const int32_t len = t->snap_cut > 0 && t->snap_cut < t->record_pos
                          ? t->snap_cut
                          : t->record_pos;
  const int32_t F = seam_room(e, t, len);
  if (F > 0 && t->record_pos + F <= e->max_loop_frames) {
    t->xfade_len = len;
    t->xfade_end_state = end_state;
    t->xfade_capture = F; /* stay RECORDING; the per-frame advance counts down */
  } else {
    t->record_pos = len;
    if (e->take_whole && end_state == LE_TRACK_PLAYING) {
      /* The external clock's Start or Continue ends it before this frame is
       * mixed, as a Record press would, so the log says the same. Before the
       * RECORD_END: after it, it would read as a punch-in. */
      le_plog_push(e, frame,
                   (le_command){.code = LE_CMD_RECORD,
                                .arg_i = (int32_t)(t - e->tracks)});
    }
    finalize_master(e, t, end_state, frame);
  }
}

/* SEG-321: the beat line nearest to [t]'s record head at the set tempo,
 * counted from the take's start (the later one from half way, never the
 * start itself), or 0 when nothing sets one: no tempo, loops not on the
 * tempo, an external clock (which ends takes on its own bars), a set length,
 * or no room in the loop memory for the line and the seam after it. */
static int32_t le_take_tempo_line(const le_engine* e, le_track* t) {
  if (load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE ||
      !load_i32(&e->a_sync_tempo) || e->clock_source >= 0 ||
      load_i32(&t->a_length_preset_bars) > 0 ||
      t->length_preset_target_frames > 0) {
    return 0;
  }
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den),
                           e->sample_rate > 0 ? e->sample_rate : 48000};
  const double beat = le_grid_frames_per_beat_unit(&g);
  if (!(beat > 0.0)) return 0;
  const int32_t press = t->record_pos > 0 ? t->record_pos : 1;
  const int64_t line = llround(le_grid_beats_for_loop(&g, press) * beat);
  if (line <= 0 || line + seam_xfade_frames(e) > e->max_loop_frames) return 0;
  return (int32_t)line;
}

/* The length a first take's close at [t]'s record head snaps to, or 0 when it
 * stands as pressed. With a tempo set, the nearest beat (SEG-321). With none
 * (SEG-226), the take is one the beat analysis is
 * hearing, the worker has a clear grid for it, and the press lands within a
 * third of a beat and 300 ms of a whole beat count of at least two, which
 * has room for the seam after it. */
static int32_t le_take_snap_len(le_engine* e, le_track* t, int32_t ch) {
  if (load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_NONE) {
    const int32_t line = le_take_tempo_line(e, t);
    return line == t->record_pos ? 0 : line;
  }
  if (!load_i32(&e->a_take_snap) || !e->ana_on || e->ana_track != ch ||
      !le_analysis_wanted(e, ch)) {
    return 0;
  }
  float period = 0.0f;
  if (!le_analysis_grid(e->analysis, &period) || !(period > 0.0f)) return 0;
  const int32_t press = t->record_pos;
  const int64_t beats = llround((double)press / period);
  if (beats < 2) return 0;
  const int64_t line = llround((double)beats * period);
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  double window = period / 3.0;
  if (window > 0.3 * sr) window = 0.3 * sr;
  const int64_t off = line - press;
  if (off == 0 || (double)(off < 0 ? -off : off) > window) return 0;
  if (line + seam_xfade_frames(e) > e->max_loop_frames) return 0;
  return (int32_t)line;
}

/* A close press on a first take (SEG-226, SEG-321). Returns 1 when the take
 * keeps recording, because it is already closing on the beat or the press
 * came early and now records up to its line; 0 when the caller closes it
 * now (at the line a late press passed, through snap_cut, or as pressed). */
static int le_take_snap_press(le_engine* e, le_track* t, int32_t ch,
                              int32_t end_state) {
  /* Waiting for the line: the close is decided, so another Record press does
   * nothing new. A Stop has set the end state (le_stop_now). */
  if (t->snap_end > 0) return 1;
  if (t->xfade_capture > 0) return 0;
  const int32_t line = le_take_snap_len(e, t, ch);
  if (line <= 0) return 0;
  t->snap_press = t->record_pos;
  t->snap_cut = line;
  if (line > t->record_pos) {
    t->snap_end = line;
    t->snap_end_state = end_state;
    return 1;
  }
  return 0;
}

/* Readies a first take to finalize on this frame, with no more of it to come:
 * another track takes the input over, or the take is frozen or cancelled. A
 * close in its seam keeps the length it was given. Any other lands on the
 * beat as a press does (SEG-321). A line still ahead is reached with silence,
 * and the loop plays on from where the take ended. Bounded: at most half a
 * beat is written. */
static void le_take_close_early(le_engine* e, le_track* t) {
  if (t->xfade_capture > 0) {
    t->record_pos = t->xfade_len;
    t->xfade_capture = 0;
    return;
  }
  const int32_t line = le_take_tempo_line(e, t);
  const int32_t at = t->record_pos;
  if (line <= 0 || line == at) return;
  if (t->snap_press <= 0) t->snap_press = at;
  t->snap_cut = line;
  t->snap_end = 0;
  if (line > at) {
    /* A first take is written as it comes, with no a_record_offset. */
    const size_t gap = (size_t)(line - at) * sizeof(float);
    const int32_t ch = (int32_t)(t - e->tracks);
    for (int32_t l = 0; l < le_lanes_active(t); ++l) {
      const int32_t live = load_i32(&t->lanes[l].a_live);
      float* b = t->lanes[l].pool[live];
      if (b == NULL || t->lanes[l].pool_cap[live] < line) continue;
      memset(b + at, 0, gap);
      const le_heard* h = &e->heard[ch][l];
      for (int k = 0; k < LE_HEARD_PLANES; ++k) {
        float* plane = le_heard_plane(h, k, live);
        if (plane != NULL && h->cap[live] >= line) {
          memset(plane + at, 0, gap);
        }
      }
    }
    int32_t tail_end;
    (void)le_take_taper_ends(e, t, line, 0, 1, &tail_end);
    t->snap_at = at;
  }
  t->record_pos = line;
}

/* Sync/Band quantize decision (B3, D16): the ratio of the primary's [base]
 * length a take of [len] captured frames keeps, as a power-of-two exponent p
 * in [-1,2] over the supported set {1/2, 1, 2, 4} (the Looper X's: half,
 * double or quadruple, SEG-200). p >= 0 is a multiple (k = 1<<p), p = -1
 * the half division.
 *
 * The take rounds DOWN to the largest ratio below it, and rounds up only
 * once it has reached 7/8 of the next one: 1x needs 0.875 of the primary, 2x
 * needs 1.75, 4x needs 3.5. A player who stops a little late keeps the
 * shorter length, with the extra tail laid over its start as an overdub
 * (SEG-276), instead of getting a doubled loop padded with silence; one who
 * stops a little early still gets the length they were aiming at. A take
 * shorter than 7/8 of the primary is 1/2: there is no shorter length. */
static int32_t le_sync_ratio_pow(int32_t len, int32_t base) {
  if (len <= 0 || base <= 0) return 0;
  for (int32_t p = 2; p >= 0; --p) {
    /* len >= 7/8 * base * 2^p, times 8 so the comparison stays whole. */
    if ((int64_t)len * 8 >= (int64_t)base * 7 * (1 << p)) return p;
  }
  return -1;
}

/* Sync/Band quantize decision (B3, D16), adversarial-review BUG 1 + BUG 2
 * fix: chooses BOTH the multiple/divisor AND validates it fits, so no
 * caller can apply an unsafe result. Writes *out_k (>= 1) and
 * *out_divisor (0 = ordinary multiple of *out_k base loops; 2 = the half
 * division, *out_k inertly 1) for a track that captured [len] frames
 * against the primary's [base]-frame length, with the buffer physically
 * capped at [max_loop_frames] (a lane's pool is allocated ONCE at that
 * size in le_engine_configure — le_track_set_len only ever publishes the
 * logical length, it never grows the buffer).
 *
 * BUG 1 (memory safety): the multiple leg (p >= 0, k = 1/2/4) used to call
 * le_track_set_len(t, k * base) with NO clamp against max_loop_frames,
 * unlike the ordinary (non-Sync) path a few lines below in
 * finalize_new_track, which already has `maxk = max_loop_frames / base;
 * if (k > maxk) k = maxk;`. Without it, a large primary (e.g. any base
 * over max_loop_frames/4) let a non-primary track's nearest-ratio match
 * publish a_len larger than the lane's actual allocated capacity —
 * mix_tracks_frame's `lbuf[seg_base[t] + trk_pos[t]]` then reads out of
 * bounds on the audio thread. Fixed here with the IDENTICAL clamp the
 * ordinary path already trusts.
 *
 * BUG 2 (audio correctness): the division leg used to accept ANY p < 0
 * candidate and compute div_len = llround(base / n) independently at
 * write time (here) and read time (sync_division_positions_frame) with
 * nothing forcing n * div_len == base. Whenever the primary's length isn't
 * evenly divisible by n — the ORDINARY case for a freely-recorded primary,
 * not a rare edge case (e.g. base=17, n=2 -> div_len=llround(8.5)=9, but
 * 2*9=18=/=17) — the fixed-length `pos % div_len` read repeats or skips
 * exactly one buffer index every single primary cycle: a permanent,
 * audible stutter for the life of the track. Fixed by only ever OFFERING a
 * division that tiles EXACTLY: if the primary's length is odd (a half
 * can never tile it exactly), fall all the way back to an ordinary 1x multiple instead of
 * publishing an inexact division. This is the "reject and fall back"
 * option (vs. a remainder-distributing read mapping in the spirit of
 * le_grid_beat_at/tempo_grid.c) — simpler, and every division this
 * function ever hands back is now PROVABLY exact (base % divisor == 0),
 * not just "close", so sync_division_positions_frame's read needs no
 * rounding at all (see its updated doc). */
/* The shortest Sync/Band length that holds a take of [len] frames, up to
 * four loops: a take its player did not end (the external clock did, or it
 * filled its room) keeps all of what was played, where one the player ended
 * rounds to the length it was closest to. */
static int32_t le_sync_round_up(int32_t len, int32_t base) {
  if (len <= base / 2) return base / 2;
  if (len <= base) return base;
  return (int64_t)len <= 2 * (int64_t)base ? 2 * base : 4 * base;
}

static void le_sync_choose_ratio(int32_t len, int32_t base,
                                 int32_t max_loop_frames, int32_t* out_k,
                                 int32_t* out_divisor) {
  const int32_t p = le_sync_ratio_pow(len, base);
  if (p >= 0) {
    /* 1, 2 or 4 base loops; BUG 1: clamped to the lane's capacity, down to
     * a length Sync allows. */
    *out_k = le_sync_multiple_at_most(1 << p, max_loop_frames, base);
    *out_divisor = 0;
    return;
  }
  if (base % 2 == 0) { /* BUG 2: only ever offer an EXACT division */
    *out_k = 1;
    *out_divisor = 2;
    return;
  }
  *out_k = 1; /* base doesn't divide evenly by 2: no valid
               * division exists — fall back to an ordinary 1x multiple,
               * always exact and always within capacity (base itself is
               * already <= max_loop_frames, the invariant every defining
               * take's own auto-finalize already enforces). */
  *out_divisor = 0;
}

/* Recomputes a_multiple / a_sync_divisor for a track whose length is being
 * REINSTATED directly (LE_CMD_REDO_FROM_EMPTY / LE_CMD_RESTORE_CLEAR)
 * rather than freshly finalized — these paths restore a previously-decided
 * length; they don't re-run finalize_new_track's decision.
 * k = len/base >= 1 is the ordinary multiple
 * path, byte-identical to before B3. len < base (k rounds to 0) means the
 * restored track was a B3 Sync/Band DIVISION: since le_sync_choose_ratio
 * (post-BUG-2-fix) only ever creates a division where base % divisor == 0
 * EXACTLY, the divisor is recovered exactly too: anything that got here
 * (len < base) can only be base/2, the one division the write side
 * produces (SEG-200 dropped the quarter). */
static void le_restore_multiple_or_divisor(le_track* t, int32_t base,
                                           int32_t len) {
  if (base <= 0) base = len > 0 ? len : 1;
  const int32_t k = len / base;
  if (k >= 1) {
    store_i32(&t->a_multiple, k);
    store_i32(&t->a_sync_divisor, 0);
    return;
  }
  store_i32(&t->a_sync_divisor, 2);
  store_i32(&t->a_multiple, 1); /* inert alongside a nonzero divisor */
}

/* The derived tempo a clear took away comes back with its takes (SEG-117),
 * unless a tempo has been set since. */
static void le_cleared_tempo_return(le_engine* e) {
  if (e->cleared_bpm > 0.0f &&
      load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE) {
    store_f32(&e->a_tempo_bpm_bits, e->cleared_bpm);
    store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_DERIVED);
    le_time_all(e);
  }
  e->cleared_bpm = 0.0f;
}

/* A take comes back to a rig without a shared loop and sets it again: one lap
 * of its own (`span`), at the tempo the rig had when it went dormant. `a_lap`
 * is the kept lap of that take (a_back_lap or a_bounce_lap). */
static void le_shared_clock_return(le_engine* e, _Atomic int32_t* a_lap,
                                   int32_t span, uint64_t frame) {
  const int32_t from = load_i32(&e->a_dormant_len);
  const int32_t base = le_returning_loop(span, load_i32(a_lap), from);
  le_back_laps_move(e, from, base);
  store_i32(a_lap, span); /* exact: no rounding */
  e->rec_master_len = le_lap_move(e->rec_master_len, from, base);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED,
                                     .arg_i = base});
  le_loop_clock_set_length(&e->clock, base);
  e->loop_iteration = 0;
  store_i32(&e->a_master_len, base);
  le_cleared_tempo_return(e);
  sync_grid_to_loop(e, base);
  if (span != base) {
    /* The retimed clock is back with a take from another tempo (4a H1): the
     * recorded tempo is still the reference, not the tempo in force, so
     * publish the kept one again. */
    store_i32(&e->a_rec_master_len, e->rec_master_len);
    store_f32(&e->a_recorded_tempo_bits, e->rec_bpm);
  } else {
    le_tempo_latch(e);
  }
}

/* Both clear undo and base-take redo can cross an empty-rig mode change.
 * Historical audio keeps its length and its ratio to the song; the current
 * mode owns the clock model. `span` is the take's lap when the track emptied
 * (0: its own len). */
static void le_restore_track_clock(le_engine* e, le_track* t, int32_t len,
                                    int32_t span, uint64_t frame) {
  le_reset_track_playback(t);
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) {
    le_loop_clock_set_length(&t->free_clock, len);
    t->free_iteration = 0;
    store_i32(&t->a_multiple, 1);
    store_i32(&t->a_sync_divisor, 0);
    /* An import's bars set a tempo here (SEG-225). One that went with a shared
     * loop stays gone: that loop does not come back. */
    if (e->cleared_free) le_cleared_tempo_return(e);
    return;
  }
  /* A surviving sibling keeps the grid. Otherwise the take sets it. */
  if (e->clock.length == 0) {
    le_shared_clock_return(e, &t->a_back_lap, span > 0 ? span : len, frame);
  }
  le_loop_clock_reset(&t->free_clock);
  t->free_iteration = 0;
  /* A take from another tempo (#1179 Part 4a) counts its laps against the
   * loop it was recorded on, not the current one, and reads at the ratio of
   * the two (the caller's le_head_follow). */
  const int32_t clock = e->clock.length;
  const int32_t lap = le_returning_lap(load_i32(&t->a_back_lap), clock, clock);
  le_span_set(t, lap == clock ? 0 : lap);
  le_restore_multiple_or_divisor(t, lap, len);
}

/* Whether an Auto take on [t] (channel [ch]) in Sync or Band has been played
 * for the longest length it can have: four base loops, or two or one where
 * four have no room in the buffer. A primary recorded again is one loop, unless
 * the crown came to a take already longer. Without a usable primary the take
 * stays where the phase-locked head wrote it, so it ends at the fourth loop's
 * end, however late it began. */
static int le_sync_auto_full(le_engine* e, le_track* t, int32_t ch,
                             int32_t base) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode != LE_LOOPER_MODE_SYNC && mode != LE_LOOPER_MODE_BAND) return 0;
  const int32_t played = t->record_pos - t->record_start;
  if (played == base && le_is_reestablishing_primary(e, ch)) return 1;
  if (t->record_pos >= (int64_t)4 * base && !le_sync_quantize_active(e, ch)) {
    return 1;
  }
  return played >= (int64_t)base *
                       le_sync_multiple_at_most(4, e->max_loop_frames, base);
}

/* Finalizes a non-defining track that recorded freely across one or more base
 * loops. A track that captured nothing (never reached the loop top) returns
 * to EMPTY. Four length policies, mutually exclusive:
 *   - Sync/Band with an established primary (le_sync_quantize_active, D16):
 *     snaps to whichever of 1/2, 1, 2 or 4 PRIMARY lengths its played
 *     duration rounds to
 *     (the 7/8 rule, SEG-200), chosen AND capacity/exactness-validated in
 *     one call; a take started mid-loop (a sound start) is then moved into
 *     that length by the fold (le_fold_plan, le_fold_step)
 *     (le_sync_choose_ratio — le_effective_multiple is bypassed entirely,
 *     "every later track is AUTO", song-mode-spec.md §1). A division
 *     publishes a_sync_divisor and sizes the track's OWN buffer to exactly
 *     that (exact, by construction) fraction — see
 *     sync_division_positions_frame for how it plays back phase-locked to
 *     the primary's top.
 *   - Sync/Band, but [t] IS the crowned primary re-recording into an
 *     e->clock a sibling keeps alive (le_is_reestablishing_primary, BUG 4):
 *     forced to exactly one base loop — see that predicate's doc.
 *   - Sync/Band with quantize off (no usable primary): 1, 2 or 4 base
 *     loops, Auto rounding up to the first that holds the take (SEG-200).
 *   - Otherwise, le_effective_multiple (engine_private.h — shared with the
 *     control thread's first-wrap pre-arm gate, which predicts this
 *     finalize): K >= 1 is exactly K base loops, 0 (Auto) rounds UP to whole
 *     base loops. In Multi it is always 1, so every track is one loop. */
static void finalize_new_track(le_engine* e, le_track* t, int32_t end_state,
                               uint64_t frame, int allow_fold) {
  const int32_t ch = (int32_t)(t - e->tracks);
  const int32_t base = e->clock.length > 0 ? e->clock.length : 1;
  if (t->record_pos <= 0) { /* nothing captured */
    /* Drop (not apply) any mute deferred during the void take: an EMPTY
     * track always comes back unmuted. */
    le_consume_pending_mutes(e, t, end_state, 0, frame);
    reset_track_viz(e, ch);
    le_audio_rev_bump(t); /* [R1] record finalize (void take -> EMPTY) */
    store_i32(&t->a_state, LE_TRACK_EMPTY);
    le_transform_reset(e, t, frame);
    le_track_set_len(t, 0);
    store_i32(&t->a_multiple, 1);
    store_i32(&t->a_sync_divisor, 0);
    t->record_pos = 0;
    /* RECORD_ABORT, not RECORD_END (#264): nothing was captured, so this take
     * has no content and no disarm image of its own. Why that distinction is
     * load-bearing lives with the rule it protects — perf_render.c's
     * RECORD_END scan, and LE_PLOG_RECORD_ABORT's own declaration. */
    le_plog_push(e, frame,
                (le_command){.code = LE_PLOG_RECORD_ABORT, .arg_i = ch});
    return;
  }
  /* A mute deferred during the take lands with the finalize (and blocks a
   * rec/dub continuation into OVERDUBBING — see le_consume_pending_mutes). */
  end_state = le_consume_pending_mutes(e, t, end_state, 1, frame);
  int sync_fold = 0;
  if (le_sync_quantize_active(e, ch)) {
    /* le_sync_quantize_active guarantees the primary's OWN recorded length
     * is exactly one base loop, so `base` (e->clock.length) IS the
     * primary's length here — no separate lookup needed. */
    /* By how long the take was played, not where in the loop it ended:
     * the head is phase-locked, so a take pressed late in the loop ends
     * late too. le_fold_plan below moves what lies past the length. */
    int32_t k, divisor;
    int32_t played = t->record_pos - t->record_start;
    if (e->take_whole) played = le_sync_round_up(played, base);
    le_sync_choose_ratio(played, base, le_take_cap(e, ch), &k, &divisor);
    sync_fold = 1;
    if (divisor > 0) {
      store_i32(&t->a_sync_divisor, divisor);
      store_i32(&t->a_multiple, 1); /* inert alongside a nonzero divisor */
      le_track_set_len(t, base / divisor); /* exact: base % divisor == 0 */
    } else {
      store_i32(&t->a_sync_divisor, 0);
      store_i32(&t->a_multiple, k);
      le_track_set_len(t, k * base);
    }
  } else if (le_is_reestablishing_primary(e, ch) &&
             t->record_pos - t->record_start <= base) {
    /* BUG 4: the primary re-recording over a master a sibling kept alive —
     * always exactly one base loop, e->clock.length untouched. It begins at
     * the press, so what it recorded past the loop's end is folded into the
     * start it left empty. */
    sync_fold = 1;
    store_i32(&t->a_sync_divisor, 0);
    store_i32(&t->a_multiple, 1);
    le_track_set_len(t, base);
  } else if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SYNC ||
             load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_BAND) {
    /* Sync/Band with quantize off (the primary cleared or undone, or the
     * crown on a track that is not one loop): the take still lands on a
     * length the mode allows, 1, 2 or 4 base loops (SEG-200), so the rig it
     * makes can be saved and opened again. It started at the press, not at
     * a loop top, and its head is phase-locked (record_pos counts from the
     * loop top), so Auto rounds UP to the first of 1, 2 or 4 loops that
     * holds what was written: rounding down would drop audio, and a half
     * would not line up. Where that is longer than a take can be, the fold
     * brings what lies past the length back in. le_effective_multiple already drops a fixed
     * multiple to 4, 2 or 1. */
    const int32_t forced = le_effective_multiple(e);
    int32_t want = forced;
    if (want <= 0) {
      want = 1;
      while (want < 4 && (int64_t)want * base < t->record_pos) want *= 2;
    }
    const int32_t k = le_sync_multiple_at_most(want, le_take_cap(e, ch), base);
    store_i32(&t->a_sync_divisor, 0);
    store_i32(&t->a_multiple, k);
    le_track_set_len(t, k * base);
    sync_fold = t->record_pos > k * base;
  } else {
    /* A forced multiple fixes the length to exactly K base loops; 0 (auto)
     * rounds up to whole base loops based on how much was recorded. */
    const int32_t forced = le_effective_multiple(e);
    int32_t k = forced > 0 ? forced : (t->record_pos + base - 1) / base;
    const int32_t maxk = e->max_loop_frames / base;
    if (k < 1) k = 1;
    if (maxk >= 1 && k > maxk) k = maxk;
    store_i32(&t->a_sync_divisor, 0);
    store_i32(&t->a_multiple, k);
    le_track_set_len(t, k * base);
  }
  /* The take's anchor, at once (#854): control may file it for an undo to
   * empty before the block's end publishes it. */
  store_i32(&t->a_anchor, le_track_anchor(t));
  /* #728: the seam. A non-defining take gets NO crossfade from this function —
   * its head holds the moment the take started and its tail the moment it
   * ended, a whole lap apart, so every playback wrap splices. Arm the trailing
   * overlap capture: the performance keeps being written into
   * [len, len + F) for F more frames and is then folded into the head, exactly
   * as the defining master's deferred finalize does. Unlike the master this
   * does NOT delay the state change — playback (or overdub) starts on this
   * press as before, and only the buffer is smoothed a few ms later.
   *
   * Armed only when the take actually FILLED its length: the compensated write
   * head must sit exactly at `len`, so the F frames that follow really are the
   * continuation of position len-1. Two cases are refused, both correctly,
   * because in neither does a continuation of position len-1 exist:
   *
   *   - The take STOPPED EARLY. Auto rounds the length UP, so [record_pos, len)
   *     stays the digital silence le_prepare_new_capture wrote, and folding a
   *     continuation of the wrong sample onto the head would only add a second
   *     artifact. le_take_taper_ends (#730, below) fades that take's ends
   *     instead.
   *
   *   - a_record_offset > 0 — i.e. EVERY latency-calibrated rig. Compensation
   *     writes input frame i at position i - offset, so a take that ran to
   *     `len` leaves its head at len - offset and the last `offset` frames of
   *     the buffer as those same prepared zeros. record_pos - offset == len
   *     therefore cannot hold on the auto path (auto rounds up, so len >=
   *     record_pos, and the equality needs offset <= 0), and on the fixed-
   *     multiple path only when record_start happens to equal offset. So the
   *     fold silently does not run there, and that is the honest outcome: the
   *     buffer's true last sample is at len - offset - 1 and what follows it is
   *     already IN the loop, not past it — there is nothing to capture and no
   *     seam of the assumed shape to smooth. There is still no fold there, but
   *     the take is no longer left raw: on the auto path the offset leaves
   *     trailing zeros, so le_take_taper_ends sees a take that does not fill
   *     its loop and turns the splice into a fade out into those zeros and a
   *     fade in at the head. That is an honest improvement, not the
   *     continuation fold, which would need material the compensation
   *     consumed. Pinned by test_loop_seam_not_armed_with_record_offset. */
  const int32_t new_len = load_i32(&t->lanes[0].a_len);
  const int32_t seam_f = seam_room(e, t, new_len);
  /* ONE read of the offset for the fold's arming and the taper's positions:
   * read twice, a calibration landing between them would arm on one value and
   * fade at positions computed from another. */
  const int32_t rec_off = load_i32(&e->a_record_offset);
  /* rec/dub: the dub continues the take from its end (#730). */
  const int dub_continues = end_state == LE_TRACK_OVERDUBBING;
  const int32_t cut = t->capture_cut;
  if (sync_fold) {
    le_fold_plan(e, t, new_len, rec_off, dub_continues, cut);
  } else {
    t->fold.left = 0;
    t->fold.extra = 0;
  }
  const int32_t extra = t->fold.extra;
  /* A Sync division folds the take into a shorter loop: its first laps draw
   * the shape from playback instead. */
  if (load_i32(&t->a_sync_divisor) > 0) {
    reset_track_viz(e, ch);
  } else {
    le_capture_viz_settle(e, ch, new_len, t->record_start - rec_off);
  }
  /* `allow_fold` is the caller's: a take that is frozen or cancelled right
   * after this (clear-freeze, CANCEL_TAKE) captures no continuation, so its
   * tail has to be faded here instead of being left for a fold that never
   * runs. */
  const int tail_folds =
      allow_fold && seam_f > 0 && t->record_pos - rec_off == new_len;
  if (tail_folds) {
    t->seam_len = new_len;
    t->seam_capture = seam_f;
  }
  int32_t tail_end = 0;
  const int partial =
      le_take_taper_ends(e, t, new_len, rec_off > 0 ? rec_off : 0,
                         !tail_folds && !dub_continues, &tail_end);
  le_audio_rev_bump(t); /* [R1] record finalize: fresh content */
  le_track_time_take(e, t);
  store_i32(&t->a_state, end_state);
  /* A non-defining take is a completed take too: if the crown went with a
   * cleared or undone sibling while this take was in progress, it lands
   * here (a defining take goes through finalize_master's own call). */
  le_primary_reconcile(e);
  int32_t lead = t->record_pos - t->record_start - e->frame_counted;
  if (cut > 0) {
    /* A take that ended before the capture began is logged at its start. */
    const uint64_t now =
        atomic_load_explicit(&e->a_perf_frames, memory_order_relaxed);
    if (now < (uint64_t)cut) lead += cut - (int32_t)now;
  }
  t->record_pos = 0;
  /* Take id (#819): logged in the RECORD_END payload and published as the
   * settled take so the disarm manifest can anchor by identity. Its lead is
   * counted to [frame], which a finish on the transport step has captured. */
  le_plog_push(e, frame,
               (le_command){.code = LE_PLOG_RECORD_END,
                            .take = {.channel = ch,
                                     .take_id = t->take_seq,
                                     .lead = lead,
                                     .start = t->record_start}});
  store_i32(&t->a_settled_take_id, t->take_seq);
  if (end_state == LE_TRACK_STOPPED) le_perf_take_stopped(e, t, frame);
  if (dub_continues || extra > 0) {
    const int fresh_session = !load_i32(&t->a_layer_in_flight);
    le_dub_session_start(e, t);
    /* A take that stopped short of its loop and continues into the dub: the
     * dub's first write lands on the position right after the take's last
     * sample (same write-head mapping, same offset), over silence. Writing
     * never stopped, so the dub starts at full gain rather than ramping in
     * from 0 the way a punch-in over existing content must; together with the
     * unfaded tail the buffer holds the performance as played. A take that
     * filled its loop keeps the ramp: its dub starts over the take's own head.
     *
     * The session's first undo layer is the take before the dub: the take
     * followed by silence. dub_tail_end makes that layer's tail fade as its
     * pass ends (le_dub_fade_image_tail), and a stop within F frames fades the
     * live tail too (le_dub_stop_tail). Set after le_dub_session_start, which
     * clears it for every new pass. */
    if (dub_continues && partial && !tail_folds) {
      t->od_gain = 1.0f;
      if (fresh_session) t->dub_tail_end = tail_end;
    }
    /* What was played past the length is the start of the session's first pass
     * (SEG-276): the dub, if one goes on, writes from its end, as part of the
     * same performance and so at full gain. Without one the pass ends here and
     * retires as soon as the fold is done. After a quantized finish that
     * rounded back the dub writes from the press, [cut] frames on, and fades
     * in there; the pass counts those frames as played. */
    if (extra > 0) {
      const int64_t at = (int64_t)extra + cut;
      t->dub_fold = at < new_len ? (int32_t)at : new_len;
      t->dub_phase = (int32_t)(at % new_len);
      if (at >= new_len) t->dub_ended = 1;
      if (dub_continues && cut == 0) t->od_gain = 1.0f;
    }
  }
  le_fold_start(e, t);
}
/* ---- the undo layers of an overdub (audio thread) ----
 *
 * An overdub writes the live slot in place. Each pass, one lap of the loop or
 * what a press ended before, leaves one undo layer: the whole loop as the pass
 * found it. The layer is a shadow slot (the same slot index on every lane,
 * lockstep) that is filled by chunks, and a map says which it holds:
 *
 *   - Before a pass writes a chunk for the first time, the chunk is copied
 *     live -> shadow (le_dub_guard, in the mixer). Live stays authoritative.
 *   - So a chunk the shadow does not hold is one nothing has written since the
 *     pass began, and live has it as the pass found it. le_dub_fill copies
 *     those when the pass is over, a few per block.
 *
 * Neither asks where the write head went, so a Stop, a Play or another Record
 * may move it anywhere at any time.
 *
 * A pass ends at its lap's end (le_dub_boundary), once a punch-out's fade has
 * run out, or with a Stop (le_dub_close). Its layer is on its way out from then
 * on: filled, then pushed through the evt_ring for the control thread to stack
 * as one undo step. The next pass takes the pre-posted spare at once, also
 * while that is going on; what it writes is saved for both layers first. A pass
 * that ends while an earlier layer is still on its way cannot leave yet, and
 * the one after it merges into its layer.
 *
 * A punch-out at the lap's end fades out at the start of the next one. That
 * fade is a pass too, since a recorded performance places what was heard by
 * the passes, but it is no undo step: control files only its audio, and the
 * lap's own step takes the fade away with the lap (SEG-344). */

/* Whether [t] writes its live slot: it overdubs, or a punch-out's fade is
 * still running. */
static int le_dub_writing(le_track* t) {
  const int32_t st = load_i32(&t->a_state);
  return st == LE_TRACK_OVERDUBBING ||
         (st == LE_TRACK_PLAYING && t->od_gain > 0.0f);
}

/* Notes for control what [t] plays after its last finished pass
 * (le_track.a_cut): the first pass since then saved all that was written over.
 * Not while a fold still puts the take in its place, nor after a pass without a
 * shadow. The first note stays until control has read it. [runs]: LE_CUT_RUNS
 * or 0. */
static void le_dub_cut(le_engine* e, le_track* t, uint32_t runs) {
  if (!e->perf.armed ||
      atomic_load_explicit(&t->a_cut, memory_order_relaxed) != 0u) {
    return;
  }
  const int32_t live = load_i32(&t->lanes[0].a_live);
  const int32_t slot = t->dub_retire_slot >= 0 ? t->dub_retire_slot : t->dub_slot;
  le_dub_saved* saved = NULL;
  uint32_t cut = LE_CUT_SEEN | runs |
                 atomic_load_explicit(&e->perf.a_results[t - e->tracks],
                                      memory_order_relaxed) << LE_CUT_SHIFT;
  if (load_i32(&t->a_layer_in_flight)) {
    cut |= LE_CUT_PASS;
    if (slot >= 0 && t->fold.left <= 0 && t->dub_fold <= 0 &&
        t->seam_capture <= 0) {
      saved = le_dub_saved_of(t, slot);
      cut |= LE_CUT_WHOLE;
      if (t->dub_retire_slot >= 0 || t->dub_held > 0) cut |= LE_CUT_SAVED;
    }
  }
  atomic_store_explicit(&t->a_cut_slot, live, memory_order_relaxed);
  /* Control has set a_len to 0 for a Clear by now. */
  atomic_store_explicit(&t->a_cut_len,
                        cut & LE_CUT_PASS ? t->dub_len
                                          : load_i32(&t->lanes[0].a_len),
                        memory_order_relaxed);
  atomic_store_explicit(&t->a_cut_rev,
                        atomic_load_explicit(&t->a_audio_rev,
                                             memory_order_relaxed),
                        memory_order_relaxed);
  atomic_store_explicit(&t->a_cut_saved, saved, memory_order_release);
  atomic_store_explicit(&t->a_cut, cut, memory_order_release);
}

#ifndef LE_MIX_HEARD_TU
void le_perf_cut_ended(le_engine* engine) {
  for (int32_t c = 0; c < engine->track_count; ++c) {
    le_dub_cut(engine, &engine->tracks[c], 0u);
  }
}
#endif

/* Takes the idle shadows into the callback's hands again, unless control has
 * them. */
static void le_dub_unpark(le_track* t) {
  if (atomic_load_explicit(&t->a_dub_idle, memory_order_relaxed) == 0) return;
  const uint32_t idle =
      atomic_exchange_explicit(&t->a_dub_idle, 0u, memory_order_acquire);
  if (idle == 0) return;
  const uint32_t one = (1u << LE_DUB_IDLE_BITS) - 1;
  t->dub_slot = (int32_t)(idle & one) - 1;
  t->dub_spare = (int32_t)((idle >> LE_DUB_IDLE_BITS) & one) - 1;
  t->dub_second_spare = (int32_t)(idle >> (2 * LE_DUB_IDLE_BITS)) - 1;
}

/* Takes shadow slot [slot] for the running pass, or for the next one when a
 * pass has begun without. */
static void le_dub_take_shadow(le_track* t, int32_t slot) {
  le_dub_unpark(t);
  const int mid_pass = le_dub_writing(t) && t->dub_phase > 0;
  if (t->dub_slot < 0 && !mid_pass) {
    le_dub_arm(t, slot);
  } else if (t->dub_spare < 0) {
    t->dub_spare = slot;
  } else if (t->dub_second_spare < 0) {
    t->dub_second_spare = slot;
  }
}

/* The spare is taken: the one after it is the next. */
static void le_dub_spare_taken(le_track* t) {
  t->dub_spare = t->dub_second_spare;
  t->dub_second_spare = -1;
}

/* At the end of a block: lets control have the shadows while no take and no
 * overdub runs, is on its way out or waits to start. Before a wait ends they are
 * back in the callback's hands, so an overdub that starts by itself has them
 * (SEG-343). */
static void le_dub_park(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  if (t->pending_record || load_i32(&t->a_pending) ||
      load_i32(&t->a_pending_launch) || e->launch_action[ch] != 0) {
    le_dub_unpark(t);
    return;
  }
  if ((t->dub_slot < 0 && t->dub_spare < 0) ||
      load_i32(&t->a_state) == LE_TRACK_RECORDING || le_dub_writing(t) ||
      load_i32(&t->a_layer_in_flight) || t->dub_retire_slot >= 0) {
    return;
  }
  const uint32_t idle =
      (uint32_t)(t->dub_slot + 1) |
      (uint32_t)(t->dub_spare + 1) << LE_DUB_IDLE_BITS |
      (uint32_t)(t->dub_second_spare + 1) << (2 * LE_DUB_IDLE_BITS);
  t->dub_slot = -1;
  t->dub_spare = -1;
  t->dub_second_spare = -1;
  atomic_store_explicit(&t->a_dub_idle, idle, memory_order_release);
}

/* The pass the armed layer belongs to is over: the layer starts on its way out,
 * and the armed slot is free for the next one. It stays, and what is written
 * next merges into it (dub_ended), while an earlier layer is still on its way
 * or the fold still fills it (SEG-276). A layer nothing was written for stays
 * as it is. Returns whether it left. */
static int le_dub_close(le_engine* e, le_track* t) {
  if (!le_dub_written(t)) return 0;
  if (t->dub_retire_slot >= 0 || (t->dub_fold > 0 && t->fold.left > 0)) {
    t->dub_ended = 1;
    return 0;
  }
  const int32_t chunks = le_dub_chunks(t->dub_len);
  if (t->dub_fold > 0) { /* the fold filled it */
    le_dub_map_fill(t->dub_map, t->dub_len, UINT32_MAX);
    t->dub_held = chunks;
  }
  t->dub_retire_map = t->dub_map;
  t->dub_retire_slot = t->dub_slot;
  t->dub_retire_fade = !t->dub_played && t->dub_fold <= 0;
  t->dub_retire_at = t->dub_held >= chunks ? chunks : 0;
  t->dub_slot = -1;
  t->dub_held = 0;
  t->dub_ended = 0;
  t->dub_fold = 0;
  le_dub_fade_image_tail(e, t); /* #730 */
  le_file_pass_key(t, t->dub_retire_slot);
  le_audio_rev_bump(t); /* [R1] an overdub pass ended */
  return 1;
}

/* Copies what the layer on its way out still misses, up to [*budget] frames of
 * it and never less than a chunk. Returns whether the layer is whole. */
static int le_dub_fill(le_engine* e, le_track* t, int32_t* budget) {
  const int32_t chunks = le_dub_chunks(t->dub_len);
  _Atomic uint32_t* const map = t->dub_retire_map;
  int32_t c = t->dub_retire_at;
  while (c < chunks) {
    if (atomic_load_explicit(&map[c >> 5], memory_order_relaxed) ==
        UINT32_MAX) {
      c = (c | 31) + 1;
    } else if (le_dub_map_has(map, c)) {
      ++c;
    } else if (*budget > 0) {
      /* As many chunks in a row as it misses and the budget has. */
      const int32_t first = c;
      do {
        ++c;
        *budget -= LE_DUB_CHUNK;
      } while (*budget > 0 && c < chunks && !le_dub_map_has(map, c));
      const int32_t at = first << LE_DUB_CHUNK_SHIFT;
      const int32_t end = c < chunks ? c << LE_DUB_CHUNK_SHIFT : t->dub_len;
      le_dub_copy(e, t, -1, t->dub_retire_slot, at, end - at);
      le_dub_map_saved(map, first, c);
    } else {
      t->dub_retire_at = c;
      return 0;
    }
  }
  t->dub_retire_at = chunks;
  return 1;
}

/* Gives the take its key back when the dub session it entered wrote nothing:
 * a shadow stood ready and no frame reached it, so live is the content
 * [pass_key] names. */
static void le_dub_unwritten(le_track* t) {
  if (t->pass_key == 0u || t->dub_slot < 0 || le_dub_written(t) ||
      t->dub_phase > 0) {
    return;
  }
  le_audio_rev_bump_keyed(t, t->pass_key);
  t->pass_key = 0;
}

/* Begins an overdub pass when a track enters OVERDUBBING. The first one of a
 * session, with no layer in flight, latches the pass length. Every one latches
 * the record offset and takes a layer of its own, the armed shadow or else the
 * spare, so no entry path (press, quantize fire, rec/dub or auto finalize)
 * needs position math here. Two cases go on in the layer that is there:
 *
 *  - A Record within the punch-out's fade (od_gain > 0): the writes never
 *    stopped, and the pass goes on as if the punch-out had not been.
 *  - A Record while the layer of the pass before cannot leave (le_dub_close):
 *    both passes are one undo step. */
static void le_dub_session_start(le_engine* e, le_track* t) {
  const int32_t len = load_i32(&t->lanes[0].a_len);
  if (len <= 0) return;
  /* A punch-in while only the Sync fold holds the track starts a fresh
   * session: the dub owns the flight from here, and the fold keeps running
   * ahead of its writes. */
  if (t->fold_owns_flight) {
    t->fold_owns_flight = 0;
    atomic_store_explicit(&t->a_layer_in_flight, 0, memory_order_relaxed);
  }
  const int in_flight = load_i32(&t->a_layer_in_flight);
  const int goes_on = in_flight && t->od_gain > 0.0f;
  if (in_flight) {
    le_perf_pass_unplaced(e, t, atomic_load_explicit(&e->a_perf_frames,
                                                     memory_order_relaxed));
    if (!goes_on) le_dub_close(e, t);
  }
  /* [R1] entry into OVERDUBBING (the single funnel: finalize-to-overdub and
   * punch-in both land here). Bumped in the same command drain that flips the
   * state — BEFORE this block's frame loop performs any in-place write — so
   * no overdub write ever happens under the old revision. A Record while a
   * layer is in flight bumps too: writes resume, so the content epoch moves
   * again. */
  const uint32_t pre_key =
      atomic_load_explicit(&t->a_src_key, memory_order_relaxed);
  le_audio_rev_bump(t);
  /* Who copies the loop meanwhile and sees a frame of the pass sees the new
   * revision too, and drops the copy (le_stage_layer). */
  atomic_thread_fence(memory_order_release);
  const int32_t pre_timed = le_track_timed(t);
  le_track_time_pass(e, t);
  if (goes_on) {
    /* A layer with nothing in it yet backs up what is here now. */
    if (!le_dub_written(t)) t->pass_timed = pre_timed;
    return;
  }
  if (!in_flight) t->dub_len = len;
  t->dub_offset = load_i32(&e->a_record_offset);
  t->dub_phase = 0;
  if (t->dub_ended) return; /* it merges into the layer that could not leave */
  t->dub_tail_end = 0;   /* finalize_new_track may set it */
  t->pass_key = pre_key; /* the pass backs up this content */
  t->pass_timed = pre_timed;
  le_dub_unpark(t);
  if (t->dub_slot < 0) {
    t->dub_slot = t->dub_spare;
    le_dub_spare_taken(t);
  }
  if (t->dub_slot >= 0) le_dub_arm(t, t->dub_slot);
  atomic_store_explicit(&t->a_layer_in_flight, 1, memory_order_release);
}

/* Tries to push the layer on its way out into the evt_ring (audio thread), if
 * it is whole and the take's seam fold, which corrects its head too, has run
 * (le_seam_fold_dub_shadow). Wait-free: on a full ring the slot simply stays
 * parked for the next block — never blocked, never dropped. */
static void le_dub_try_retire(le_engine* e, le_track* t, uint64_t frame) {
  if (!le_dub_whole(t) || t->seam_capture > 0) return;
  const le_command evt = {.code = t->dub_retire_fade ? LE_EVT_FADE_RETIRED
                                                     : LE_EVT_LAYER_RETIRED,
                          .evt = {(int32_t)(t - e->tracks), t->dub_retire_slot,
                                  t->dub_gen_audio, t->dub_len,
                                  e->perf.armed ? frame : LE_RETIRE_UNLOGGED}};
  if (le_ring_push(&e->evt_ring, evt)) {
    t->dub_retire_slot = -1;
    /* Same payload shape as the evt_ring push above (LE_EVT_LAYER_RETIRED's
     * `evt` arm), just tagged with the capture frame and a distinct code
     * (LE_PLOG_LAYER_RETIRED) for the perf log — the two rings serve
     * different consumers (control-thread undo stacking vs. the drain
     * thread's events.log) and must not be confused. */
    le_plog_push(e, frame,
                (le_command){.code = LE_PLOG_LAYER_RETIRED, .evt = evt.evt});
  }
}

/* Drops the track's armed shadow slots (audio thread) — a fresh capture or a
 * redo-from-empty may change the loop length, and a leftover slot could be
 * sized for the OLD length (undo layers are loop-length-quantized). The
 * control side reclaimed `outstanding` when it posted the triggering command,
 * so the slots return to the pool cleanly; correctly-sized replacements arrive
 * via the poll-driven replenish once a dub session runs. */
static void le_dub_drop_armed(le_track* t) {
  t->pending_capture_shadow = 0;
  atomic_store_explicit(&t->a_dub_idle, 0u, memory_order_relaxed);
  t->dub_slot = -1;
  t->dub_spare = -1;
  t->dub_second_spare = -1;
  t->dub_retire_slot = -1;
  t->dub_held = 0;
  t->dub_ended = 0;
  t->dub_phase = 0;
  t->dub_fold = 0;
  t->pass_key = 0;
  t->dub_tail_end = 0; /* #730: its image is gone with the slots */
  /* An in-flight seam overlap is indexed off the OLD length and lives in the
   * OLD live slot, so it is stale for exactly the same reasons (#728); the
   * next finalize arms a fresh one. */
  t->seam_capture = 0;
}

/* A deferred fresh start owns a cap-sized initial shadow before its trigger
 * can fire. Preserve only that explicitly prepared slot across dropping the
 * previous take's shadows; adoption performs no allocation or sample copy. */
static void le_start_capture_shadows(le_track* t) {
  const int pending = t->pending_image.revision != 0
      ? t->pending_capture_shadow : 0;
  le_dub_drop_armed(t);
  if (pending > 0) t->dub_slot = pending - 1;
}

/* Pass boundary (dub_phase wrapped): the pass is over, and the next one takes
 * the pre-posted spare. A lap wrote every chunk, so the layer is whole and
 * leaves at once. With no spare on hand the next pass runs without a layer, and
 * with an earlier layer still on its way (evt ring full) it goes on in this
 * one: either way the passes merge coherently into one undo step. */
static void le_dub_boundary(le_engine* e, le_track* t, uint64_t frame) {
  if (le_dub_close(e, t) && le_dub_whole(t)) {
#ifdef LE_MIX_HEARD_TU
    /* A layer with heard images (#1713) gets its last writes from this
     * block's post-pass, so it is announced after that (le_heard_block_end),
     * never before: control may read the layer once it is. */
    if (le_heard_track_has(e, (int32_t)(t - e->tracks), t->dub_retire_slot)) {
      e->heard_retire_frame[t - e->tracks] = frame;
      e->heard_retire_slot[t - e->tracks] = t->dub_retire_slot;
      e->heard_retire_gen[t - e->tracks] = t->dub_gen_audio;
      e->heard_retire_len[t - e->tracks] = t->dub_len;
      e->heard_retire_mask |= 1u << (t - e->tracks);
    } else
#endif
    le_dub_try_retire(e, t, frame);
  }
  if (t->dub_slot >= 0) return;
  /* A pass that ran with no shadow is in live now: the next pass's pre-image
   * is not the content before the session, nor is it the take alone (#730). */
  t->pass_key = 0;
  t->dub_tail_end = 0;
  /* A pass that starts here backs up what the live slot holds now, the
   * passes since the last retire included (SEG-278). */
  t->pass_timed = le_track_timed(t);
  if (t->dub_spare >= 0) {
    le_dub_arm(t, t->dub_spare);
    le_dub_spare_taken(t);
  }
}

/* Puts the chunks a layer holds (pool slot [slot], its map [map]) back into
 * live, but for the [keep] frames of the loop from [from] on (a reopen; device
 * closed). */
static void le_dub_revert(le_engine* e, le_track* t, int32_t slot,
                          const _Atomic uint32_t* map, int32_t from,
                          int32_t keep) {
  const int32_t len = t->dub_len;
  for (int32_t c = 0; c < le_dub_chunks(len); ++c) {
    if (!le_dub_map_has(map, c)) continue;
    int32_t at = c << LE_DUB_CHUNK_SHIFT;
    const int32_t end = len - at < LE_DUB_CHUNK ? len : at + LE_DUB_CHUNK;
    while (at < end) {
      int kept;
      int32_t run = le_loop_side(at, from, keep, len, &kept);
      if (run > end - at) run = end - at;
      if (!kept) le_dub_copy(e, t, slot, -1, at, run);
      at += run;
    }
  }
}

/* Once-per-block dub maintenance for every track (audio thread; also runs for
 * frames == 0 calls so the host tests' drain(e) pump advances it): ends a pass
 * that a Stop or the end of a punch-out's fade left behind, fills the layer on
 * its way out by what the block allows (LE_DRAIN_SAMPLES_PER_FRAME x
 * block_frames per track, at most LE_DRAIN_CHUNK_MAX), pushes it once it is
 * whole, and clears the flight flag when none is left. The retire event is
 * pushed BEFORE the flag clears (the release pairs with the control thread's
 * acquire), so a control thread that sees flag == 0 after draining the evt_ring
 * is guaranteed to hold every layer. */
static void le_dub_block_update(le_engine* e, uint64_t frame,
                                uint32_t block_frames) {
  /* Clamped before the multiply (engine_private.h). */
  const uint32_t most =
      (uint32_t)(LE_DRAIN_CHUNK_MAX / LE_DRAIN_SAMPLES_PER_FRAME);
  uint32_t bf =
      block_frames > 0 ? block_frames : (uint32_t)LE_DRAIN_PUMP_FRAMES;
  if (bf > most) bf = most;
  for (int32_t ti = 0; ti < e->track_count; ++ti) {
    le_track* t = &e->tracks[ti];
    if (!load_i32(&t->a_layer_in_flight)) continue;
    /* The copies run per lane, so the RT budget is frames x lanes: a
     * multi-lane track moves the same bytes per block as a mono one. */
    const int32_t lanes = le_lanes_active(t);
    int32_t budget = (int32_t)(bf * (uint32_t)LE_DRAIN_SAMPLES_PER_FRAME) /
                     (lanes > 0 ? lanes : 1);
    /* The Sync fold first: it moves ahead of this block's playback and dub
     * writes, at the same rate (SEG-200). No layer is filled or leaves while
     * it runs. */
    if (t->fold.left > 0) {
      le_fold_step(e, t, budget);
      if (t->fold.left > 0) continue;
    }
    if (t->fold_owns_flight) {
      /* The fold held the track alone: no dub session to wind down. */
      t->fold_owns_flight = 0;
      atomic_store_explicit(&t->a_layer_in_flight, 0, memory_order_release);
      continue;
    }
    const int writing = le_dub_writing(t);
    /* The layer on its way out, and once it has left, one whose pass ended
     * behind it. */
    for (;;) {
      if (!writing) le_dub_close(e, t);
      if (t->dub_retire_slot < 0 || !le_dub_fill(e, t, &budget)) break;
      le_dub_try_retire(e, t, frame);
      if (t->dub_retire_slot >= 0) break; /* parked */
    }
    /* Session fully wound down: every layer retired and collected-able. */
    if (!writing && t->dub_retire_slot < 0) {
      le_dub_unwritten(t);
      t->pass_key = 0; /* it names nothing outside a session */
      atomic_store_explicit(&t->a_layer_in_flight, 0, memory_order_release);
    }
  }
}

#ifndef LE_MIX_HEARD_TU
/* Fades out the end of what the fold laid over [t]'s take, for a dub that no
 * longer goes on from it: live over the take alone, which the shadow holds. */
static void le_fold_fade_end(le_engine* e, le_track* t) {
  const le_fold* f = &t->fold;
  const int32_t ch = (int32_t)(t - e->tracks);
  const int32_t lanes = le_lanes_active(t);
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &t->lanes[l];
    float* live[3] = {ln->pool[f->slot], NULL, NULL};
    float* take[3] = {ln->pool[t->dub_slot], NULL, NULL};
    if (live[0] == NULL || take[0] == NULL ||
        ln->pool_cap[f->slot] < f->len || ln->pool_cap[t->dub_slot] < f->len) {
      continue;
    }
    if (!le_heard_planes(e, ch, l, f->slot, &live[1], &live[2]) ||
        !le_heard_planes(e, ch, l, t->dub_slot, &take[1], &take[2])) {
      live[1] = NULL;
    }
    for (int32_t i = 0; i < f->fade; ++i) {
      const int32_t q =
          (int32_t)(((int64_t)f->src0 + f->extra - 1 - i + f->len) % f->len);
      const float w = (float)i / (float)f->fade;
      for (int p = 0; p < (live[1] != NULL ? 3 : 1); ++p) {
        live[p][q] = take[p][q] + (live[p][q] - take[p][q]) * w;
      }
    }
  }
}

int le_engine_reopen_layer(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  if (!load_i32(&t->a_layer_in_flight) || t->fold_owns_flight) return 0;
  le_fold_step(e, t, INT32_MAX);
  if (t->dub_retire_slot < 0) {
    if (t->dub_fold > 0 && !t->dub_ended) {
      /* The pass the fold began (SEG-276): the dub that went on from it is a
       * partial pass and goes, what was played past the take's length stays. */
      const le_fold* f = &t->fold;
      le_dub_revert(e, t, t->dub_slot, t->dub_map,
                    ((f->src0 % f->len) + f->len) % f->len, f->extra);
      if (f->on) le_fold_fade_end(e, t);
      t->dub_ended = 1;
    }
    /* Still going on, or not whole: the settle takes it back. */
    if (!t->dub_ended ||
        (t->dub_fold <= 0 && t->dub_held < le_dub_chunks(t->dub_len))) {
      return 0;
    }
    le_dub_close(e, t);
  }
  if (!le_dub_whole(t)) {
    /* Nothing was written after it: the settle takes it back. Under a newer
     * pass it is a layer of its own, and the newer one goes. */
    if (!le_dub_written(t)) return 0;
    int32_t all = INT32_MAX;
    (void)le_dub_fill(e, t, &all);
  }
  return 1;
}
#endif /* LE_MIX_HEARD_TU */

/* Drops a track whole at a reopen: the take it was capturing, or the
 * bookkeeping a state command the audio thread never applied had already
 * moved. EMPTY, nothing recoverable, fresh Fade; a defining take leaves the
 * clock unset. A fresh capture started on an empty history
 * (le_begin_empty_capture clears redo and drops a cleared history), and a
 * pending Clear/Undo/Redo has pre-mutated the stacks it was about to apply,
 * so neither history is worth keeping. */
static void le_reopen_drop_track(le_engine* e, le_track* t) {
  le_audio_rev_bump(t); /* [R1] reopen: the take is gone */
  store_i32(&t->a_state, LE_TRACK_EMPTY);
  le_track_set_len(t, 0);
  store_i32(&t->a_multiple, 1);
  store_i32(&t->a_sync_divisor, 0);
  t->undo_count = 0;
  t->redo_count = 0;
  t->empty_len = 0;
  t->clear_restore_slot = -1;
  store_i32(&t->a_undo_depth, 0);
  store_i32(&t->a_clear_restore, 0);
  store_i32(&t->a_redo_depth, 0);
  store_i32(&t->a_peel_depth, 0);
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    store_i32(&t->lanes[l].a_recoverable, 0);
    t->lanes[l].pending_mute = 0;
  }
  le_transform_reset(e, t, 0); /* nothing left to fade; new generation */
  /* Free/Song: a track reading EMPTY never carries an established clock of
   * its own (handle_clear's invariant). */
  le_loop_clock_reset(&t->free_clock);
  t->free_iteration = 0;
}

/* Retained reopen (#1140), audio-side half — see engine_core.h. Control
 * thread, device closed: the audio thread is gone, so its fields are owned
 * here and nothing below is RT-bounded. le_engine_reopen_file_retired has
 * already filed every complete pass, so a layer left in flight is a PARTIAL
 * pass's. Owner decisions (2026-10-05): loops come back STOPPED,
 * recording never resumes, a partial pass is discarded. Standing delivery
 * rules: keep recorded material, drop only the uncertain state — so a track
 * named in `drop_mask` goes, and only that track. */
#ifndef LE_MIX_HEARD_TU
void le_engine_reopen_settle(le_engine* e, uint32_t drop_mask) {
  if (e == NULL) return;
  const int32_t mode = load_i32(&e->a_looper_mode);
  const int free_mode =
      mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
  int dropped_any = 0;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    le_track* t = &e->tracks[ch];
    const int32_t st = load_i32(&t->a_state);
    /* A take still capturing is dropped whole: a first recording (defining
     * or not, including one parked in its deferred seam crossfade) and a
     * just-finalized take whose trailing seam fold (#728) has not landed
     * (`xfade_capture > 0` is RECORDING). So is a track whose state command
     * the audio thread never saw. Recording never resumes. */
    const int drop = st == LE_TRACK_RECORDING || t->seam_capture > 0 ||
                     (drop_mask & (1u << ch)) != 0;

    /* A Sync fold the closed device interrupted: no deadline now, so a kept
     * take finishes it before it is parked (SEG-200). */
    if (drop) {
      t->fold.left = 0;
    } else {
      le_fold_step(e, t, INT32_MAX);
    }
    /* A partial overdub pass goes: each chunk it wrote in was saved before, so
     * those chunks put back the loop as it found it, sample-exactly on every
     * lane. le_engine_reopen_layer left it either as the layer on its way out
     * or in the armed slot. A pass running without an armed shadow (spare
     * starvation) cannot be reverted and stays merged. */
    if (!drop && load_i32(&t->a_layer_in_flight) && !t->fold_owns_flight) {
      const int32_t live = load_i32(&t->lanes[0].a_live);
      const int32_t slot = t->dub_retire_slot;
      if (slot >= 0) {
        le_dub_revert(e, t, slot, t->dub_retire_map, 0, 0);
        /* [R1] reopen: live is again the content filed with that layer, and
         * used the tempo only if that did (SEG-278). */
        le_audio_rev_bump_keyed(
            t, atomic_load_explicit(&t->a_slot_key[slot],
                                    memory_order_relaxed));
        store_i32(&t->a_slot_timed[live], load_i32(&t->a_slot_timed[slot]));
      } else if (t->dub_slot >= 0) {
        if (le_dub_written(t)) {
          le_dub_revert(e, t, t->dub_slot, t->dub_map, 0, 0);
          le_audio_rev_bump_keyed(t, t->pass_key);
          t->pass_key = 0;
        }
        le_dub_unwritten(t);
        store_i32(&t->a_slot_timed[live], t->pass_timed);
      }
    }
    /* #730: a rec/dub continuation whose first pass never completed. Live is
     * the take before the dub again (reverted above, or never written), and
     * that take is followed by silence, so its tail gets the fade now. Only
     * with a shadow: without one the dub's writes were never backed up or
     * reverted, and they continue the tail in live. */
    if (!drop && t->dub_slot >= 0 && t->dub_tail_end > 0 &&
        t->dub_tail_end <= t->dub_len) {
      le_lanes_fade_out_to(e, t, -1, t->dub_tail_end - 1, t->dub_len,
                           seam_xfade_frames(e));
      le_audio_rev_bump(t);
    }

    t->fold_owns_flight = 0;
    if (drop) {
      le_reopen_drop_track(e, t);
      dropped_any = 1;
    } else if (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING ||
               st == LE_TRACK_STOPPED) {
      store_i32(&t->a_state, load_i32(&t->lanes[0].a_len) > 0
                                 ? LE_TRACK_STOPPED
                                 : LE_TRACK_EMPTY);
      /* Fade: frozen at whatever the last callback left. frames = 0 makes
       * le_fade_tick re-origin the ramp at that amount, so it resumes toward
       * the unchanged target at the unchanged full-travel seconds — no
       * wall-clock catch-up for the time the device was gone. */
      t->fade.frames = 0;
    }
    /* EMPTY stays as it is: a cleared history remains restorable. */

    /* Park at the loop head: a later Play starts every loop from frame 0
     * through the ordinary handle_play / unpark path, the same transport
     * fact LE_CMD_COMMIT_SESSION establishes for a recalled Session. */
    le_reset_track_playback(t);
    le_track_anchor_rebase(t); /* #854: from lap 0 */
    t->record_pos = 0;
    t->record_start = 0;
    t->od_gain = 0.0f;
    t->xfade_capture = 0;
    le_take_snap_reset(t);
    le_dub_drop_armed(t); /* also clears seam_capture + pending shadow */
    atomic_store_explicit(&t->a_layer_in_flight, 0, memory_order_release);
    store_i32(&t->a_play_pos, 0);
    store_i32(&t->a_capture_frames, 0);
    store_i32(&t->a_capture_target, 0);
    e->trk_play_pos[ch] = 0;
    le_fade_publish(e, t);
  }
  e->clock.position = 0;
  e->loop_iteration = 0;
  store_i32(&e->a_master_pos, 0);
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    e->tracks[ch].free_clock.position = 0;
    e->tracks[ch].free_iteration = 0;
    le_track_park_head(e, &e->tracks[ch]); /* on its anchor at any Speed */
  }
  /* A drop that leaves every track EMPTY resets the master so a new loop can
   * be defined — exactly handle_clear's rule (a rig that was already all
   * EMPTY, e.g. undone to empty with its redo pending, keeps its master: no
   * drop happened, nothing changed). The loop-derived grid dies with it, and
   * so does a derived tempo (SEG-117); a manual or tapped one survives (D6). */
  if (dropped_any) {
    int all_empty = 1;
    for (int32_t ch = 0; ch < e->track_count; ++ch) {
      if (load_i32(&e->tracks[ch].a_state) != LE_TRACK_EMPTY) all_empty = 0;
    }
    if (all_empty) {
      le_shared_clock_reset(e);
      store_i32(&e->a_master_len, 0);
      le_set_loop_grid(e, 0);
      le_forget_derived_tempo(e);
      le_speed_reset_if_empty(e, 0);
    }
  }
  /* A rig that kept content keeps (or, lacking one, gains) its crown; a
   * dropped take uncrowns nothing a clear would not have. */
  le_primary_reconcile(e);
}
#endif /* LE_MIX_HEARD_TU */

/* There is a single input stream, so only one track may capture at a time.
 * Closes any track (other than `except_ch`) that is currently RECORDING or
 * OVERDUBBING, finalizing the master loop if the closed track was the defining
 * recording. Called before starting a new capture. */
static void close_active_capture(le_engine* e, int32_t except_ch,
                                 uint64_t frame) {
  for (int32_t t = 0; t < e->track_count; ++t) {
    if (t == except_ch) continue;
    le_track* tr = &e->tracks[t];
    const int32_t st = load_i32(&tr->a_state);
    if (st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING) continue;
    /* The hand-off supersedes any armed (quantized) end on the closed track:
     * the finalize it was waiting for happens right here, so a stale pending
     * would re-fire at the next boundary on the now-PLAYING track and start a
     * spurious overdub — the same reasoning as le_apply_mute_cmd's punch-out
     * clear. */
    tr->pending_record = 0;
    tr->pending_trigger = 0;
    store_i32(&tr->a_pending, 0);
    if (st == LE_TRACK_RECORDING) {
      if (e->launch_committing && e->launch_grace[t] == 1) {
        apply_undo_to_empty(e, t, frame);
        e->launch_grace[t] = 0;
        store_i32(&tr->a_launch_grace, 0);
        continue;
      }
      if (e->clock.length == 0) {
        /* A Stop that waits for the beat, the bar or the seam still stops
         * it. */
        const int stops =
            tr->bar_end_state == LE_TRACK_STOPPED + 1 ||
            (tr->snap_end > 0 && tr->snap_end_state == LE_TRACK_STOPPED) ||
            (tr->xfade_capture > 0 && tr->xfade_end_state == LE_TRACK_STOPPED);
        /* Hand-off is immediate (one capturer): if this master was mid seam-
         * crossfade deferral, lock its intended length and finalize now without
         * the crossfade rather than keep it recording alongside the new track;
         * otherwise it still ends on the beat (SEG-321). */
        le_take_close_early(e, tr);
        /* Provably already 0 on this branch — a trailing seam overlap is armed
         * only by finalize_new_track, which is only reachable with a defining
         * loop, and this is the no-loop one (#728). Cleared anyway so the
         * per-take deferral reset here is exhaustive by CONSTRUCTION rather
         * than by that argument, which no assertion holds up. */
        tr->seam_capture = 0;
        finalize_master(e, tr, stops ? LE_TRACK_STOPPED : LE_TRACK_PLAYING,
                        frame); /* defines the master loop */
        if (stops) {
          le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = t});
        }
      } else {
        finalize_new_track(e, tr, LE_TRACK_PLAYING, frame, 1); /* round up to whole loops */
      }
    } else if (st == LE_TRACK_OVERDUBBING) {
      store_i32(&tr->a_state, LE_TRACK_PLAYING);
      /* Its end: land any mute deferred during the dub, the one a Rec-mode
       * Stop's park was waiting with included (#1782). */
      tr->park = 0;
      le_consume_pending_mutes(e, tr, LE_TRACK_PLAYING, 1, frame);
    }
  }
}

/* Acts on a record/overdub press: finalizes any other capture (one-capturer
 * hand-off), then advances this track's state machine. */
/* Whether a take or a punch-in starting on [ch] from [initial] would be
 * dropped. Overdub is unavailable while Reverse is on (#1162): the write
 * head, its latency compensation and the per-pass shadow are forward-only,
 * so a punch-in on a reversed track is dropped whatever queued it — a grid
 * or sound arm that fired after the toggle, a Count-in member, or a waiting
 * Song or Band Record (#1323). Control already refuses the press with
 * LE_ERR_REVERSED; this closes the window. Capture never writes through a
 * fractional head (#1179): a record or punch-in while Speed is not 1x is
 * dropped the same way (control: LE_ERR_TRANSFORMED); so is one into a
 * transposed track (#1179 Part 3a), and one into a take a retime moved off
 * its span (#1179 Part 4a): the write head lays the clock's frames, the
 * read head plays the take's. Nothing captures into an image at a rate of its
 * own whose slot cannot be written (SEG-288): a slot is given its buffers before
 * the track plays it, and their memory with the press, so that is one for which
 * the memory was not to be had (le_own_unwritable). */
static int le_capture_refused(le_engine* e, int32_t ch, int32_t initial) {
  le_track* t = &e->tracks[ch];
  if (le_own_unwritable(e, ch, le_live_slot(&t->lanes[0]))) return 1;
  const int punch_in =
      initial == LE_TRACK_STOPPED || initial == LE_TRACK_PLAYING;
  if (punch_in && t->head.reversed) return 1;
  if ((initial == LE_TRACK_EMPTY || punch_in) &&
      e->speed_numer != e->speed_denom) {
    return 1;
  }
  if (punch_in && t->transpose_st != 0 && !e->transpose_bypass) return 1;
  return punch_in && t->span_clock > 0 && t->span_clock != e->clock.length;
}

static void handle_record(le_engine* e, int32_t ch, uint64_t frame) {
  if (!valid_channel(e, ch)) return;
  if (!e->launch_committing && le_launch_remove(e, ch)) return;
  if (!e->launch_committing && e->launch_grace[ch]) {
    const int action = e->launch_grace[ch];
    e->launch_grace[ch] = 0;
    store_i32(&e->tracks[ch].a_launch_grace, 0);
    if (action == 1 && load_i32(&e->tracks[ch].a_state) == LE_TRACK_RECORDING) {
      apply_undo_to_empty(e, ch, frame);
    } else if (action == 2 || action == 3) {
      e->tracks[ch].od_gain = 0.0f; /* as handle_stop */
      store_i32(&e->tracks[ch].a_state, LE_TRACK_STOPPED);
    }
    return;
  }
  const int initial = load_i32(&e->tracks[ch].a_state);
  if (le_capture_refused(e, ch, initial)) return;
  if ((initial == LE_TRACK_EMPTY || initial == LE_TRACK_STOPPED ||
       initial == LE_TRACK_PLAYING) &&
      le_launch_defer(e, ch, initial == LE_TRACK_EMPTY ? 1 : 3)) return;
  /* Latched BEFORE any state mutation: a capture start from a held transport
   * unparks the whole loop (le_unpark_stopped) after it lands. */
  const int was_held = le_transport_held(e);
  close_active_capture(e, ch, frame);
  e->wait[ch].alone = 0;
  le_track* t = &e->tracks[ch];
  switch (load_i32(&t->a_state)) {
    case LE_TRACK_EMPTY:
      le_reset_track_playback(t);
      /* A fresh capture may define a new loop length: leftover armed shadow
       * slots (sized for the previous loop) are dropped; control reclaimed
       * them when it posted this command/arm. */
      le_start_capture_shadows(t);
      e->heard_pass[ch].fresh = 1; /* its image starts on its own source */
      /* First record overall (no master yet) defines the master loop; otherwise
       * the new track records freely from the loop top. Both are RECORDING,
       * distinguished by clock.length. */
      if (e->clock.length == 0) {
        t->record_pos = 0;
        t->record_start = 0;
        store_i32(&e->a_take_start[ch], 0);
        le_loop_clock_reset(&e->clock);
        le_transform_reset(e, t, frame);
        store_i32(&t->a_state, LE_TRACK_RECORDING);
        le_arm_length_preset_target(e, t); /* A6: may arm an N-bars target */
      } else {
        /* New track over an existing master: begin capturing immediately at the
         * current loop phase — no waiting for the loop top. record_pos seeds to
         * the master position and start_iter to the current iteration, so it
         * stays equal to (loop_iteration - start_iter)*base + position; buffer
         * writes are therefore phase-locked to the master. Spans one or more
         * base loops, rounded up on stop — or, in Sync/Band, to 1, 2 or 4
         * without a primary and to the length its played duration rounds to
         * with one (le_fold_step moves what lies past it), ending at four —
         * or exactly K with a fixed multiple (auto-finalized), where the write
         * head wraps into K*base so a mid-loop take keeps the audio played
         * past the loop top. The slice
         * before the press stays silent (zeroed on the control thread) until
         * a fixed-multiple take wraps around and fills it. */
        t->record_pos = e->clock.position;
        t->record_start = t->record_pos;
        store_i32(&e->a_take_start[ch], t->record_start);
        t->start_iter = e->loop_iteration;
        le_transform_reset(e, t, frame);
        store_i32(&t->a_state, LE_TRACK_RECORDING);
      }
      /* The transport fact: the first frame this take captures. An immediate
       * press (frame == the buffer-start tag from apply_command) and a
       * sound-triggered fire (frame == the sample it heard) capture [frame]
       * itself. A grid-armed fire and a count-in downbeat run after [frame]
       * was mixed (fire_after_mix), so their take captures from the next
       * frame, and the renderer anchors a multi-loop take's lap there. Its
       * take id is bumped here (#819): one new monotonic id per take begun on
       * this track. */
      t->take_seq++;
      le_plog_push(e, frame + (uint64_t)e->fire_after_mix,
                  (le_command){.code = LE_PLOG_RECORD_START, .arg_i = ch});
      /* Auto-unmute + unpark: a capture never starts silent, and starting one
       * from a held transport resumes the whole loop (except in Song, which
       * starts only this section: le_unpark_stopped). */
      le_capture_start_unmute(e, t, frame);
      if (was_held) le_unpark_stopped(e, frame);
      break;
    case LE_TRACK_RECORDING: {
      /* Second press finalizes. In rec/dub mode it continues into overdub
       * instead of playback (le_press_end_state); the shadow slot pre-armed
       * during RECORDING (see le_engine_record / le_engine_drain_events) lets
       * this first wrap's pass back up on write and retire as its own undo layer, unless the loop was
       * too short for that post to land (then it merges — see le_dub_boundary).
       * A stop press ends in playback/stopped (handle_stop), never overdub. */
      const int32_t end = le_press_end_state(e, ch);
      if (e->clock.length == 0) {
        if (le_take_snap_press(e, t, ch, end)) break; /* waits for the beat */
        request_master_finalize(e, t, end, frame); /* defers for the seam crossfade */
      } else {
        finalize_new_track(e, t, end, frame, 1);
      }
      break;
    }
    case LE_TRACK_PLAYING:
    case LE_TRACK_STOPPED:
      /* Punch-in: arm the per-pass layer capture (the shadow slots were posted
       * by le_engine_record before this command). Auto-unmute first — an
       * overdub over a Stop-muted (or parked-muted) track must be audible —
       * and unpark the loop when this start is what wakes a held transport. */
      le_restart_once(e, t);
      le_capture_start_unmute(e, t, frame);
      store_i32(&t->a_state, LE_TRACK_OVERDUBBING);
      le_dub_session_start(e, t);
      if (was_held) le_unpark_stopped(e, frame);
      break;
    case LE_TRACK_OVERDUBBING:
      store_i32(&t->a_state, LE_TRACK_PLAYING);
      /* Punch-out is a capture end: land any mute deferred during the dub. */
      le_consume_pending_mutes(e, t, LE_TRACK_PLAYING, 1, frame);
      break;
    default:
      break;
  }
}

/* Logical Stop's cancellation half. Unlike the FX handoff's DISARM sweep,
 * this leaves unrelated grid/Sound arms and older live captures alone. */
static int le_cancel_count_in(le_engine* e, uint64_t frame) {
  int canceled = e->count_in_total > 0;
  if (canceled) le_count_in_reset(e);
  for (int c = 0; c < e->track_count; ++c) {
    if (!e->launch_grace[c]) continue;
    canceled = 1;
    handle_record(e, c, frame);
  }
  return canceled;
}

/* The audio-thread body of an undo past the base take (LE_CMD_UNDO_TO_EMPTY,
 * and the cancelled take of LE_CMD_CANCEL_TAKE): the track reads content-less
 * while its live slot keeps the audio for redo, and the master grid survives
 * because redo needs it. The caller acks the state command. */
static void apply_undo_to_empty(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  const uint32_t key = le_track_settled_key(t); /* the slot keeps its audio */
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY) {
    store_i32(&t->a_back_lap, le_track_lap(e, t)); /* for its redo (SEG-211) */
  }
  le_reset_track_playback(t);
  le_audio_rev_bump_keyed(t, key); /* [R1] undo to empty: content-less from
                                    * here */
  t->record_pos = 0;
  t->start_iter = 0;
  t->pending_record = 0;
  t->od_gain = 0.0f;
  t->xfade_capture = 0;
  le_take_snap_reset(t);
  t->seam_capture = 0; /* #728 */
  t->length_preset_target_frames = 0; /* a stale armed target dies with it */
  t->bar_end_state = 0;
  /* The capture (if any) is gone: a mute deferred during it must not
   * ambush some future capture's end. */
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    t->lanes[l].pending_mute = 0;
  }
  store_i32(&t->a_pending, 0);
  store_i32(&t->a_state, LE_TRACK_EMPTY);
  le_transform_reset(e, t, frame);
  le_speed_reset_if_empty(e, frame);
  le_track_set_len(t, 0);
  store_i32(&t->a_multiple, 1);
  store_i32(&t->a_sync_divisor, 0); /* B3: division state dies too */
  /* Free mode (B2b): same invariant-preserving reset as handle_clear's —
   * a track reading EMPTY must never carry an established free_clock.
   * Cheap no-op outside Free mode (already dormant there). */
  le_loop_clock_reset(&t->free_clock);
  t->free_iteration = 0;
  reset_track_viz(e, ch);
  e->trk_play_pos[ch] = 0;
  /* The to-EMPTY edge case of undo (LE_PLOG_UNDO, not a raw copy of the
   * command — every undo path, common in-track swap or this one, logs the
   * same semantic code so a downstream consumer never needs to know which
   * internal path fired). */
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_UNDO, .arg_i = ch});
  /* And the raw command at its exact apply frame (events.log version 6,
   * #1143): emptying is exact silence from here, not lost provenance — the
   * offline renderer appends a silence segment, as it does for LE_CMD_CLEAR.
   * Also logged for a cancelled take, which empties through this same body. */
  le_plog_push(e, frame, (le_command){.code = LE_CMD_UNDO_TO_EMPTY, .arg_i = ch});
  le_primary_reconcile(e); /* undoing the last take uncrowns */
}

/* Applies LE_CMD_FINALIZE_TAKE (le_engine_finalize_take, #405): ends the
 * addressed track's live take NOW — or does nothing. The control side already
 * refused every wrong state; this re-check makes the guarantee hold across
 * the one-block window between that guard and this apply, where a
 * fixed-multiple auto-finalize, an arm firing, or a count-in commit could
 * have moved the state. Where LE_CMD_RECORD's meaning depends on the state it
 * lands on, every branch here either ends a capture or does nothing:
 * - RECORDING, non-defining (clock.length > 0): finalize_new_track, the exact
 *   quantize-off second-press finalize — round UP to whole base loops, the
 *   ends of a take that does not fill them faded into the silence around it
 *   (le_take_taper_ends, #730), RECORD_END logged there. Always to
 *   PLAYING, never rec/dub's continue-into-overdub: FX mode's transport is
 *   inert, so the punch-out would be unreachable.
 * - RECORDING, defining (clock.length == 0): refuse — a mode switch must
 *   never set the session's grid. This is the race backstop for a count-in
 *   commit landing in the same block: capture-survives, exactly the
 *   documented defining-take fallback.
 * - anything else: strict no-op. */
static void handle_finalize_take(le_engine* e, int32_t ch, uint64_t frame) {
  if (!valid_channel(e, ch)) return;
  le_track* t = &e->tracks[ch];
  if (load_i32(&t->a_state) != LE_TRACK_RECORDING) return;
  if (e->clock.length == 0) return; /* the defining take keeps running */
  finalize_new_track(e, t, LE_TRACK_PLAYING, frame, 1);
}

static void le_handoff_drop(le_engine* e);

/* Stops [ch], whatever it runs. */
static void le_stop_now(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  const int32_t st = load_i32(&t->a_state);
  if (st == LE_TRACK_RECORDING) {
    if (e->clock.length == 0) {
      /* A closed take that waits for its beat still ends there, stopped. */
      if (t->snap_end > 0) t->snap_end_state = LE_TRACK_STOPPED;
      if (le_take_snap_press(e, t, ch, LE_TRACK_STOPPED)) return; /* waits for the beat */
      request_master_finalize(e, t, LE_TRACK_STOPPED, frame); /* defers for crossfade */
    } else {
      finalize_new_track(e, t, LE_TRACK_STOPPED, frame, 1); /* round up to whole loops */
    }
  } else if (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING) {
    /* A stop right after a rec/dub continuation began (#730). */
    if (st == LE_TRACK_OVERDUBBING) le_dub_stop_tail(e, t);
    t->od_gain = 0.0f; /* nothing writes from here, a punch-out's fade neither */
    store_i32(&t->a_state, LE_TRACK_STOPPED);
    /* Stopping an overdub ends its capture: land any deferred mute. */
    le_consume_pending_mutes(e, t, LE_TRACK_STOPPED, 1, frame);
  }
}

static void handle_stop(le_engine* e, int32_t ch, uint64_t frame) {
  if (!valid_channel(e, ch)) return;
  if (ch == e->song_source || ch == e->song_target) le_handoff_drop(e);
  le_wait_drop(e, ch);
  /* A stop press during a count-in cancels it (D9). The stop then proceeds
   * normally — a no-op on the idle transport a count-in requires. */
  if (e->count_in_total > 0) le_count_in_reset(e);
  le_stop_now(e, ch, frame);
}

/* Stops every playing take, for a command that sets the clocks again. */
static void le_stop_playing(le_engine* e, uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (load_i32(&e->tracks[c].a_state) != LE_TRACK_PLAYING ||
        load_i32(&e->tracks[c].lanes[0].a_len) <= 0) continue;
    le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = c});
    handle_stop(e, c, frame);
  }
}

/* LE_CMD_CROWN_PRIMARY. In Sync and Band a recorded track becomes the shared
 * loop: every other take keeps its length and its place against it and is
 * counted again as 1/2, 1, 2 or 4 of it, and the grid keeps its beats. Playing takes stop first and stay
 * stopped. It changes nothing when le_timing_fits or le_reclock_blocked says
 * no, as le_engine_timing_track_gate told the caller. In the other modes, and
 * for a track with no take, only the designation moves. */
static void le_crown_apply(le_engine* e, int32_t ch, uint64_t frame) {
  if (!valid_channel(e, ch) || load_i32(&e->a_primary_track) == ch) return;
  const int32_t mode = load_i32(&e->a_looper_mode);
  const int32_t state = load_i32(&e->tracks[ch].a_state);
  if ((mode != LE_LOOPER_MODE_SYNC && mode != LE_LOOPER_MODE_BAND) ||
      state == LE_TRACK_EMPTY) {
    store_i32(&e->a_primary_track, ch);
    return;
  }
  le_timing_take takes[LE_MAX_TRACKS];
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    takes[c] = (le_timing_take){load_i32(&t->lanes[0].a_len),
                                le_track_lap(e, t), le_track_anchor(t)};
  }
  int32_t beats = 0;
  if (le_reclock_blocked(e) ||
      !le_timing_fits(mode, ch, takes, e->track_count,
                      load_i32(&e->a_loop_beats), load_i32(&e->a_ts_num),
                      &beats)) {
    return;
  }
  le_song_cancel(e);
  le_song_forget(e);
  le_waits_drop_all(e);
  le_stop_playing(e, frame);
  store_i32(&e->a_primary_track, ch);
  /* The new loop starts where its take does: every other take is counted
   * from there. */
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track_anchor_set(&e->tracks[c],
                        le_timing_offset(&takes[ch], &takes[c]));
  }
  le_rig_reclock(e, mode, beats, frame);
  /* A take recorded later in the same capture is phased on the new loop. */
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED,
                                      .arg_i = e->clock.length});
}

static void apply_command(le_engine* e, const le_command* cmd, uint64_t frame);

/* The Rec-mode Stop's park (#1782, le_engine_stop_record_park): every track
 * stops through a Stop command, so an overdub on [ch] ends here. The mutes
 * of [ch]'s lanes in [spare] spare its Post tail as they land: the ones that
 * waited for the park, or the ones posted after it (le_apply_mute_cmd). */
static void le_park(le_engine* e, int32_t ch, uint32_t spare, uint64_t frame) {
  e->tracks[ch].tail_spare_next = spare;
  e->tracks[ch].park = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_command stop = {.code = LE_CMD_STOP, .arg_i = c};
    apply_command(e, &stop, frame);
  }
}

/* Clears every effect tail on [fx] (slice 3b, Cut all sound): the DSP state
 * of every typed slot and its delay rings, at once. Settings and the enable
 * runtime stay, so an engaged effect carries on from silence. A hosted
 * plugin has no reset seam and keeps its own tail.
 *
 * RT note: this is the one place that clears rings WITHOUT the
 * LE_FX_ENABLE_CLEAR_SPACING stagger a chain stomp uses, and deliberately.
 * Deferring a slot's clear means passing it DRY until its turn, and dry is
 * the wrong output for a fully wet effect: a full-wet delay on a live
 * monitor would burst the raw input at full level for the deferral window,
 * at the instant the user asked for silence. The stagger exists for a stomp,
 * which repeats per chain and can be held down; Cut is one deliberate event,
 * and the work is bounded by the allocated rings. Worst-case callback
 * latency still requires device validation. */
static void le_fx_state_clear_tails(le_fx_state* fx, _Atomic int32_t* types,
                                    int fx_cap) {
  for (int s = 0; s < LE_FX_MAX; ++s) {
    const int32_t type = load_i32(&types[s]);
    if (type == LE_FX_NONE) continue;
    le_fx_entry_reset(fx, s, type);
    le_fx_entry_clear_rings(fx, s, fx_cap, type);
  }
}

/* Clears the tails of chain slots [first, last) on [fx] (slice 3e).
 *
 * The accepted design: "Printed Pre stops with its recording." A Pre entry
 * belongs to the take, so when the take stops sounding its delay/reverb tail
 * has to stop with it — unlike a Post entry, whose tail drains past a Stop.
 * While the print is engaged that happens for free (the tail is inside the
 * rendered audio and the lane simply stops reading it); this is the same
 * behaviour on the live fallback, where the Pre slots really are running.
 *
 * Same no-stagger reasoning as le_fx_state_clear_tails: a Stop is one
 * deliberate event, and deferring a full-wet slot's clear would pass its dry
 * input through at full level exactly when the player asked for silence. */
static void le_fx_state_clear_tails_range(le_fx_state* fx,
                                          _Atomic int32_t* types, int first,
                                          int last, int fx_cap) {
  if (first < 0) first = 0;
  if (last > LE_FX_MAX) last = LE_FX_MAX;
  for (int s = first; s < last; ++s) {
    const int32_t type = load_i32(&types[s]);
    if (type == LE_FX_NONE) continue;
    le_fx_entry_reset(fx, s, type);
    le_fx_entry_clear_rings(fx, s, fx_cap, type);
  }
}

/* Cut all sound (accepted design): every audible recorded track stops (a
 * take in progress finalizes as a Stop would), the count-in is cancelled,
 * and every chain's tail is cleared. Monitors keep their preferences. */

/* ---- backing player, audio thread (#1200; contract in segno_engine_api.h,
 * ownership in engine_backing.c) ----
 *
 * Two read heads over engine-owned stereo buffers: the loaded voice
 * (backing_cur, which owns its buffer) and an outgoing fade voice
 * (backing_fade) that declicks a Pause, Stop, seek, replace or Clear over
 * LE_BACKING_RAMP_MS. The fade voice owns its buffer only after the loaded
 * voice let go of it (replace, Clear, End = Next); after a Pause, Stop or
 * seek it shares the loaded buffer. A buffer the callback will never read
 * again goes back to the control thread through an a_backing_dead slot; the
 * callback never frees. Nothing here is perf-logged. */

static inline int32_t le_backing_ramp_frames(const le_engine* e) {
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const int32_t n = sr * LE_BACKING_RAMP_MS / 1000;
  return n > 0 ? n : 1;
}

/* Returns [b] to the control thread. Never full: every buffer in a slot is
 * engine-owned and distinct, and the engine owns at most
 * LE_BACKING_MAX_BUFFERS (engine_backing.c's registry), so a slot is free for
 * any buffer not already returned. le_backing_can_return lets the one path
 * that could otherwise have to drop a buffer (the End = Next advance) refuse
 * instead; the test hook fills the slots to prove it. */
static int le_backing_can_return(le_engine* e) {
  for (int i = 0; i < LE_BACKING_MAX_BUFFERS; ++i) {
    if (atomic_load_explicit(&e->a_backing_dead[i], memory_order_relaxed) ==
        NULL) {
      return 1;
    }
  }
  return 0;
}

static void le_backing_return(le_engine* e, le_backing_buffer* b) {
  if (b == NULL) return;
  for (int i = 0; i < LE_BACKING_MAX_BUFFERS; ++i) {
    le_backing_buffer* expected = NULL;
    if (atomic_compare_exchange_strong_explicit(
            &e->a_backing_dead[i], &expected, b, memory_order_release,
            memory_order_relaxed)) {
      return;
    }
  }
}

/* The loaded voice lets go of its buffer: the fade voice inherits it when it
 * is still reading it, otherwise it goes back. */
static void le_backing_drop_cur(le_engine* e) {
  le_backing_buffer* b = e->backing_cur.buf;
  e->backing_cur = (le_backing_voice){0};
  if (b == NULL) return;
  if (e->backing_fade.buf == b) {
    e->backing_fade.owns = 1;
    atomic_store_explicit(&e->a_backing_fade_owns, 1, memory_order_relaxed);
  } else {
    le_backing_return(e, b);
  }
}

/* Ends the fade voice at once. */
static void le_backing_end_fade(le_engine* e) {
  if (e->backing_fade.owns) {
    le_backing_return(e, e->backing_fade.buf);
    atomic_store_explicit(&e->a_backing_fade_owns, 0, memory_order_release);
  }
  e->backing_fade = (le_backing_voice){0};
}

/* Hands the loaded voice's current sound to the fade voice (it fades out from
 * whatever gain it has now). The loaded voice keeps the buffer. */
static void le_backing_fade_out_cur(le_engine* e) {
  le_backing_voice* c = &e->backing_cur;
  le_backing_end_fade(e);
  if (c->buf == NULL || e->backing_state != LE_BACKING_PLAYING) return;
  const float g = c->ramp_len > 0
                      ? (float)c->ramp_n / (float)c->ramp_len
                      : 1.0f;
  e->backing_fade = (le_backing_voice){.buf = c->buf,
                                       .pos = c->pos,
                                       .ramp_len = le_backing_ramp_frames(e),
                                       .ramp_from = g};
}

static void le_backing_publish(le_engine* e) {
  store_i32(&e->a_backing_item, e->backing_item);
  store_i32(&e->a_backing_next_item, e->backing_next_item);
  store_i32(&e->a_backing_transport, e->backing_state);
  store_i32(&e->a_backing_position, e->backing_cur.pos);
  store_i32(&e->a_backing_frames,
            e->backing_cur.buf != NULL ? e->backing_cur.buf->frames : 0);
  store_i32(&e->a_backing_last_end, e->backing_last_end);
  atomic_store_explicit(&e->a_backing_end_count, e->backing_end_count,
                        memory_order_relaxed);
}

static void le_backing_apply(le_engine* e, const le_command* cmd) {
  le_backing_voice* c = &e->backing_cur;
  switch (cmd->code) {
    case LE_CMD_BACKING_LOAD:
      le_backing_fade_out_cur(e);
      le_backing_drop_cur(e);
      e->backing_cur = (le_backing_voice){.buf = cmd->backing.buffer};
      e->backing_item = cmd->backing.item;
      e->backing_state =
          cmd->backing.play ? LE_BACKING_PLAYING : LE_BACKING_STOPPED;
      break;
    case LE_CMD_BACKING_STAGE_NEXT:
      le_backing_return(e, e->backing_next);
      e->backing_next = cmd->backing.buffer;
      e->backing_next_item = cmd->backing.buffer ? cmd->backing.item : -1;
      break;
    case LE_CMD_BACKING_CLEAR:
      le_backing_fade_out_cur(e);
      le_backing_drop_cur(e);
      le_backing_return(e, e->backing_next);
      e->backing_next = NULL;
      e->backing_item = -1;
      e->backing_next_item = -1;
      e->backing_state = LE_BACKING_STOPPED;
      break;
    case LE_CMD_BACKING_TRANSPORT:
      if (c->buf == NULL) break;
      if (cmd->arg_i == LE_BACKING_OP_PLAY) {
        if (e->backing_state == LE_BACKING_PLAYING) break;
        /* From the very start a file begins as written; anywhere else the
         * resumed sound fades in. */
        c->ramp_n = 0;
        c->ramp_len = (e->backing_state == LE_BACKING_STOPPED && c->pos == 0)
                          ? 0
                          : le_backing_ramp_frames(e);
        e->backing_state = LE_BACKING_PLAYING;
      } else if (cmd->arg_i == LE_BACKING_OP_PAUSE) {
        if (e->backing_state != LE_BACKING_PLAYING) break;
        le_backing_fade_out_cur(e);
        e->backing_state = LE_BACKING_PAUSED;
      } else if (cmd->arg_i == LE_BACKING_OP_STOP) {
        le_backing_fade_out_cur(e);
        e->backing_state = LE_BACKING_STOPPED;
        c->pos = 0;
      }
      break;
    case LE_CMD_BACKING_SEEK: {
      if (c->buf == NULL) break;
      int32_t to = cmd->arg_i;
      if (to < 0) to = 0;
      if (to > c->buf->frames - 1) to = c->buf->frames - 1;
      if (e->backing_state == LE_BACKING_PLAYING) {
        le_backing_fade_out_cur(e);
        c->ramp_n = 0;
        c->ramp_len = le_backing_ramp_frames(e);
      }
      c->pos = to;
      break;
    }
    default:
      break;
  }
  if ((cmd->code == LE_CMD_BACKING_LOAD ||
       cmd->code == LE_CMD_BACKING_STAGE_NEXT) &&
      cmd->backing.buffer != NULL) {
    atomic_fetch_add_explicit(&e->a_backing_applied, 1u, memory_order_release);
  }
  le_backing_publish(e);
}

/* Cut sound (#1200 D4): the backing stops and rewinds at once, no ramp. */
static void le_backing_cut(le_engine* e) {
  le_backing_end_fade(e);
  e->backing_cur.pos = 0;
  e->backing_cur.ramp_len = 0;
  e->backing_state = LE_BACKING_STOPPED;
  le_backing_publish(e);
}

/* ---- Library audition voice, audio thread (#1178; contract in
 * segno_engine_api.h, ownership in engine_audition.c) ----
 *
 * One read head over an engine-owned stereo buffer, summed into every
 * enabled output pair after the output buses and before the master bus
 * (#1305: Listen plays on all active outputs). A buffer the
 * callback will never read again goes back through an a_audition_dead slot;
 * the callback never frees. Nothing here is perf-logged. */

/* Hands [b] back to the control thread. Never full: the engine owns at most
 * LE_AUDITION_MAX_BUFFERS audition buffers in total. */
static void le_audition_return(le_engine* e, le_backing_buffer* b) {
  if (b == NULL) return;
  for (int i = 0; i < LE_AUDITION_MAX_BUFFERS; ++i) {
    le_backing_buffer* expected = NULL;
    if (atomic_compare_exchange_strong_explicit(
            &e->a_audition_dead[i], &expected, b, memory_order_release,
            memory_order_relaxed)) {
      return;
    }
  }
}

static void le_audition_publish(le_engine* e) {
  store_i32(&e->a_audition_frames,
            e->audition_buf != NULL ? e->audition_buf->frames : 0);
  store_i32(&e->a_audition_position, e->audition_pos);
  store_i32(&e->a_audition_outputs,
            e->audition_buf != NULL ? (int32_t)e->audition_outputs : 0);
}

/* The device's channels the output gate leaves on: what the voice sounds on. */
static uint32_t le_audition_outputs(uint32_t out_enabled, int ch_out) {
  const uint32_t device =
      ch_out >= 32 ? 0xFFFFFFFFu : ((1u << (uint32_t)ch_out) - 1u);
  return out_enabled & device;
}

/* Silences the voice and hands its buffer back. */
static void le_audition_clear(le_engine* e) {
  le_audition_return(e, e->audition_buf);
  e->audition_buf = NULL;
  e->audition_pos = 0;
  e->audition_outputs = 0;
  le_audition_publish(e);
}

static void le_audition_apply(le_engine* e, const le_command* cmd) {
  le_audition_clear(e);
  if (cmd->code != LE_CMD_AUDITION_START) return;
  /* A start posted after a performance arm but checked before the callback
   * applied it (the control side reads a_perf_armed, which the arm sets
   * here) must not sound over the take: hand the buffer back unplayed. */
  if (e->perf.armed) {
    le_audition_return(e, cmd->backing.buffer);
    return;
  }
  e->audition_buf = cmd->backing.buffer;
  e->audition_outputs = le_audition_outputs(
      atomic_load_explicit(&e->a_output_enabled_mask, memory_order_relaxed),
      e->out_channels > 0 ? e->out_channels : 1);
  le_audition_publish(e);
}

/* Cancels [t]'s pending gesture, an empty track's sound or grid arm or a
 * quantized punch-out. What was captured is kept. */
static void le_cancel_pending_gesture(le_track* t) {
  t->pending_record = 0;
  t->pending_trigger = 0;
  t->pending_image.revision = 0;
  t->pending_capture_shadow = 0;
  store_i32(&t->a_pending, 0);
}

static void handle_cut_sound(le_engine* e, uint64_t frame) {
  /* Every instrument voice fades out over 3 ms where it is (#1197). */
  le_instruments_cut(e);
  /* Retire the pulse already sounding. Future beats still follow the
   * existing scheduler and click preferences. */
  e->click_remaining = 0;
  e->click_phase = 0.0f;
  le_backing_cut(e);
  le_audition_clear(e); /* #1178: a preview is sound too */
  le_waits_drop_all(e);
  if (e->song_edge == 2) le_handoff_drop(e); /* its section has stopped */
  const int fx_cap = e->fx_delay_frames;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    le_track* t = &e->tracks[ch];
    le_cancel_pending_gesture(t);
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_PLAYING ||
        st == LE_TRACK_OVERDUBBING) {
      /* Synthetic per-track stop, the le_one_shot_stop precedent (#420): the
       * log is a record of what a listener heard, and a Cut stops these
       * tracks as surely as a stop press would. perf_render does not
       * reconstruct transport from it today (it reads RECORD_END and the
       * audibility commands), so this buys the log's faithfulness, not a
       * behaviour change. */
      le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = ch});
      handle_stop(e, ch, frame);
    }
    /* Cut silences at once rather than fading (#1400): a Stop's fade-out
     * would feed the chains whose tails this Cut clears below, and they
     * would ring with it. */
    e->trk_play_gain[ch] = 0.0f;
    e->trk_tail_gain[ch] = 0.0f;
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      le_lane* ln = &t->lanes[l];
      le_fx_state_clear_tails(&ln->fx, ln->a_fx_type, fx_cap);
    }
    le_fx_state_clear_tails(&t->bus.fx, t->bus.a_fx_type, fx_cap);
  }
  if (e->count_in_total > 0) le_count_in_reset(e);
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    le_fx_state_clear_tails(&e->monitors[c].fx, e->monitors[c].a_fx_type,
                            fx_cap);
  }
  const int bus_n = (e->out_channels + 1) / 2;
  for (int k = 0; k < bus_n && k < LE_MAX_OUTPUT_BUSES; ++k) {
    le_fx_state_clear_tails(&e->outputs[k].fx.fx, e->outputs[k].fx.a_fx_type,
                            fx_cap);
    /* The All tracks instance on the same destination (slice 3e): one config,
     * so every instance reads the same types. */
    le_fx_state_clear_tails(&e->all_tracks_fx[k], e->all_tracks.a_fx_type,
                            fx_cap);
  }
  atomic_fetch_add_explicit(&e->a_tail_reset_rev, 1u, memory_order_relaxed);
}

static void le_play_now(le_engine* e, int32_t ch, uint64_t frame);
static int32_t le_start_late(le_engine* e);

static void handle_play(le_engine* e, int32_t ch, uint64_t frame) {
  if (!valid_channel(e, ch)) return;
  if (!e->launch_committing && le_launch_remove(e, ch)) return;
  if (!e->launch_committing && e->launch_grace[ch]) {
    handle_record(e, ch, frame); /* the same cancellation-only grace */
    return;
  }
  if (load_i32(&e->tracks[ch].a_state) == LE_TRACK_STOPPED &&
      le_launch_defer(e, ch, 2)) return;
  le_play_now(e, ch, frame);
}

/* Starts stopped track [ch] in phase with the loop, or from its own beginning
 * when its last Play asked for that (SEG-201). */
static void le_play_now(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  if (load_i32(&t->a_state) != LE_TRACK_STOPPED) return;
  const int was_held = le_transport_held(e);
  const int top = e->wait[ch].from_top;
  e->wait[ch].alone = 0;
  if (top) {
    const int32_t late = le_start_late(e);
    le_restart_top(e, t, late > 0 ? late : 0);
    if (!le_head_is_identity(&t->head)) le_track_disengage_prints(t);
  } else {
    le_restart_once(e, t);
  }
  store_i32(&t->a_state, LE_TRACK_PLAYING);
  le_track_gate_mutes(t);
  if (!was_held) return;
  /* Playing anything from a held transport unparks the entire loop (except
   * in Song: le_unpark_stopped). */
  uint32_t stopped = 0u;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (load_i32(&e->tracks[c].a_state) == LE_TRACK_STOPPED) stopped |= 1u << c;
  }
  le_unpark_stopped(e, frame);
  for (int32_t c = 0; top && c < e->track_count; ++c) {
    le_track* o = &e->tracks[c];
    if (!(stopped & (1u << c)) || load_i32(&o->a_state) != LE_TRACK_PLAYING) {
      continue;
    }
    le_restart_top(e, o, 0);
    if (!le_head_is_identity(&o->head)) le_track_disengage_prints(o);
  }
}

/* ---- Song and Band section handoff (#1077, #1323) ------------------------
 * Song plays, records and overdubs one section at a time, as on the Looper
 * X; Band keeps its rhythm tracks (SEG-203) plus one section. A Play or a
 * Record on a stopped (or, for Record, empty) section while another section sounds does
 * not act: the request waits for the sounding section's next lap edge, where
 * one sample boundary stops it and starts the target — playing, recording
 * its first take, or overdubbing from its top. In Band the handoff lands on
 * the shared loop's next top at or after that edge, and the target starts
 * in phase with that loop, as Band starts any stopped track. One request
 * waits at a time: another replaces it, a Play on the waiting target (or on
 * a playing section) cancels it, and a second Record on a waiting Record
 * cancels it (its DISARM). Overdub on the sounding section stays immediate
 * and keeps the request. A capture on any other section drops it. With
 * nothing sounding a request acts at once: Song starts the section alone
 * and from its top. */

/* Whether a section in state [st] sounds for the handoff: playing,
 * overdubbing, or recording its first take (unlike le_song_sounding, which
 * tracks the last section heard and leaves a first take out). */
static int le_handoff_sounding_state(int32_t st) {
  return st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING ||
         st == LE_TRACK_RECORDING;
}

/* The section that sounds now, other than [except]: the lowest one playing,
 * overdubbing or recording; -1 for none. Should
 * several sound (a take and a Play that joined its Count-in), the lowest
 * times the handoff, and the commit stops every one that plays or
 * overdubs; while another records, le_handoff_capture_elsewhere refuses
 * the request instead. */
static int32_t le_handoff_source(le_engine* e, int32_t except) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c == except || !le_section(e, c)) continue;
    if (le_handoff_sounding_state(load_i32(&e->tracks[c].a_state))) return c;
  }
  return -1;
}

/* Whether a section other than [source] is capturing: the
 * rig already has the one section it may hold, so no request waits. Nor does
 * a Record ([record]) beside a rhythm track's first take, which it would cut
 * short when it lands: one track records at a time. A take whose finish is
 * armed on the grid is no such take: every grid arm fires by the loop's top,
 * before the handoff lands there (advance_transport_frame). */
static int le_handoff_capture_elsewhere(le_engine* e, int32_t source,
                                        int record) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c == source) continue;
    const le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (le_section(e, c)) {
      if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) return 1;
    } else if (record && st == LE_TRACK_RECORDING &&
               !(t->pending_record && t->pending_trigger == 0)) {
      return 1;
    }
  }
  return 0;
}

/* Whether [t] can be the target of a request of this kind: a stopped
 * section with a take, or for a Record also an empty one. */
static int le_handoff_target_ok(le_track* t, int record) {
  const int32_t st = load_i32(&t->a_state);
  if (st == LE_TRACK_STOPPED) return load_i32(&t->lanes[0].a_len) > 0;
  return record && st == LE_TRACK_EMPTY;
}

/* The state a history restore gives [ch] in place of PLAYING (#1323): a
 * Song or Band section comes back stopped while another section sounds, so
 * an undo or redo never makes two sections sound. */
static int32_t le_handoff_restore_state(le_engine* e, int32_t ch,
                                        int32_t state) {
  if (state != LE_TRACK_PLAYING || !le_section(e, ch) ||
      le_handoff_source(e, ch) < 0) {
    return state;
  }
  return LE_TRACK_STOPPED;
}

/* Drops the arm pending on [ch] with what it prepared: LE_CMD_DISARM, and a
 * waiting Record whose request was dropped. */
static void le_handoff_disarm(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  t->pending_image.revision = 0;
  t->pending_capture_shadow = 0;
  t->pending_record = 0;
  t->pending_trigger = 0;
  t->park = 0;
  store_i32(&t->a_pending, 0);
}

/* Song keeps a clock per section (free_clock), and a section whose clock
 * never got a length never reaches a lap edge: a request may neither wait
 * on such a source nor start such a target (a stopped one with a take).
 * Band sections share the loop's clock. */
static int le_song_clocks_ok(le_engine* e, int32_t source, int32_t target) {
  if (load_i32(&e->a_looper_mode) != LE_LOOPER_MODE_SONG) return 1;
  le_track* s = &e->tracks[source];
  le_track* t = &e->tracks[target];
  const int32_t sst = load_i32(&s->a_state);
  if ((sst == LE_TRACK_PLAYING || sst == LE_TRACK_OVERDUBBING) &&
      s->free_clock.length <= 0) {
    return 0;
  }
  return load_i32(&t->a_state) != LE_TRACK_STOPPED || t->free_clock.length > 0;
}

/* Drops the waiting request and, for a Record, its arm at once, so nothing
 * later in the block reads the dropped Record as a live arm. */
static void le_handoff_drop(le_engine* e) {
  if (e->song_record && valid_channel(e, e->song_target)) {
    le_handoff_disarm(e, e->song_target);
  }
  le_song_cancel(e);
}

/* The song frames [t] still sounds before its head next reads its lap start:
 * forward, the rest of the take; reversed, back to its start; both at the
 * head's rate (#1162, #1179). The commit itself is le_track_lap_edge's; this
 * only sizes the progress the pedal shows, and is read again every block so a
 * Speed, Reverse or length change during the wait moves the fill with it. */
static int64_t le_song_frames_to_lap_edge(le_engine* e, le_track* t) {
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  if (len <= 0) return 0;
  const double index = le_head_index(&t->head, pos, len);
  const double rate = t->head.rate > 0.0 ? t->head.rate : 1.0;
  const double left = t->head.reversed ? index + 1.0 : (double)len - index;
  return (int64_t)ceil(left / rate);
}

/* The frames until the waiting request lands, or -1 while the source has
 * no length yet (its first take still records). Band waits on for the
 * shared loop's next top at or after the source's lap edge. */
static int64_t le_handoff_frames_left(le_engine* e) {
  le_track* src = &e->tracks[e->song_source];
  if (load_i32(&src->lanes[0].a_len) <= 0) return -1;
  const int64_t edge = e->song_edge ? 0 : le_song_frames_to_lap_edge(e, src);
  const int32_t base = e->clock.length;
  if (load_i32(&e->a_looper_mode) != LE_LOOPER_MODE_BAND || base <= 0) {
    return edge;
  }
  const int64_t wrap = base - e->clock.position;
  if (edge <= wrap) return wrap;
  return wrap + (edge - wrap + base - 1) / base * base;
}

/* Starts stopped Song section [ch] from its beginning. */
static void le_song_start(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  le_reset_track_playback(t);
  t->free_clock.position = 0;
  t->free_iteration = 0;
  le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = ch});
  store_i32(&t->a_state, LE_TRACK_PLAYING);
  le_track_gate_mutes(t);
}

/* Starts stopped section [ch] now: alone and from its top in Song; in
 * Band in phase with the shared loop, as any start there. */
static void le_handoff_play_now(le_engine* e, int32_t ch, uint64_t frame) {
  if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG) {
    le_song_start(e, ch, frame);
    return;
  }
  le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = ch});
  handle_play(e, ch, frame);
}

/* Whether the waiting request can still land; drops it when it cannot. Run
 * at the commit and when the block publishes, because Clear, Undo, a
 * capture, a crown or a mode switch can each invalidate an end of it without
 * going through a handoff path. A Band source that Once stopped on its own
 * lap edge still hands off at the loop's top, while the rig still runs
 * to reach it; a held rig drops the request. */
static int le_song_queue_valid(le_engine* e) {
  if (e->song_target < 0) return 0;
  const int32_t source = e->song_source;
  const int32_t target = e->song_target;
  int ok = valid_channel(e, source) && valid_channel(e, target) &&
           le_section(e, source) && le_section(e, target);
  if (ok) {
    const int32_t st = load_i32(&e->tracks[source].a_state);
    le_track* t = &e->tracks[target];
    ok = (le_handoff_sounding_state(st) ||
          (e->song_edge && st == LE_TRACK_STOPPED && !le_transport_held(e))) &&
         le_handoff_target_ok(t, e->song_record) &&
         (!e->song_record || (t->pending_record && t->pending_trigger == 3)) &&
         (!e->song_record ||
          !le_capture_refused(e, target, load_i32(&t->a_state))) &&
         le_song_clocks_ok(e, source, target) &&
         !le_handoff_capture_elsewhere(e, source, e->song_record);
  }
  if (!ok) le_song_cancel(e);
  return ok;
}

/* Registers a request of [record]'s kind on [ch]; the caller has checked
 * the target. Returns 0 when nothing sounds, so the caller acts at once. */
static int le_handoff_wait(le_engine* e, int32_t ch, int record) {
  const int32_t source = le_handoff_source(e, ch);
  /* A request that replaces one on the same source keeps Band's latched
   * lap end: that source has ended its lap, and only the loop's top is
   * left. Its fill starts again from empty (#1077). */
  const int edge =
      e->song_target >= 0 && e->song_source == source ? e->song_edge : 0;
  le_song_cancel(e);
  if (source < 0) return 0;
  if (le_handoff_capture_elsewhere(e, source, record)) return 1; /* refused */
  e->song_source = source;
  e->song_target = ch;
  e->song_record = record;
  e->song_edge = edge;
  return 1;
}

static int le_start_wait(le_engine* e, int32_t ch, uint64_t frame);

/* LE_CMD_PLAY on a Song track or a Band section. A launch member, a take in
 * its grace and a running Count-in keep the shared launch rules
 * (handle_play). A track with no section to play (empty, or still
 * capturing) is no request at all, so it leaves a waiting one alone. */
static void handle_section_play(le_engine* e, int32_t ch, uint64_t frame) {
  if (!valid_channel(e, ch)) return;
  if (e->launch_action[ch] || e->launch_grace[ch] || e->count_in_total > 0) {
    le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = ch});
    handle_play(e, ch, frame);
    return;
  }
  /* A Play on the waiting target cancels its request, whatever its kind:
   * an empty section waiting to record too. */
  if (ch == e->song_target) {
    le_handoff_drop(e);
    return;
  }
  le_track* target = &e->tracks[ch];
  const int32_t state = load_i32(&target->a_state);
  if (load_i32(&target->lanes[0].a_len) <= 0 ||
      (state != LE_TRACK_STOPPED && state != LE_TRACK_PLAYING)) {
    return;
  }
  /* A Song section with no clock of its own could never end its lap. */
  if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG &&
      target->free_clock.length <= 0) {
    return;
  }
  if (state == LE_TRACK_PLAYING) {
    le_song_cancel(e);
    return;
  }
  if (le_handoff_wait(e, ch, 0) || le_start_wait(e, ch, frame)) return;
  le_handoff_play_now(e, ch, frame);
}

/* Arms [t]'s pending Record with [trigger]: the trigger first, then the
 * flag with release, so the snapshot (acquire on the flag) never pairs the
 * arm with an older trigger. */
static void le_handoff_set_arm(le_engine* e, le_track* t, int32_t trigger) {
  t->arm_seq = ++e->arm_seq;
  t->pending_record = 1;
  t->pending_trigger = trigger;
  t->park = 0;
  store_i32(&t->a_pending_trigger, trigger);
  atomic_store_explicit(&t->a_pending, 1, memory_order_release);
}

/* Whether a request other than one on [ch] already waits: an arm made
 * before it, turning into a section request now, does not replace it. */
static int le_handoff_newer_waits(le_engine* e, int32_t ch) {
  return e->song_target >= 0 && e->song_target != ch;
}

/* An arm on [ch] that would start a take beside a sounding section (a grid
 * or Sound-start arm set while none sounded): it becomes a Record waiting
 * for that section's end, unless a request pressed since already waits,
 * which wins over the older arm. Returns whether it was converted or
 * dropped; 0 leaves the arm to fire as usual. */
static int le_handoff_convert_arm(le_engine* e, int32_t ch, uint64_t frame);

/* Fires the Record waiting on [ch] now. Like a grid arm firing, it clears
 * only the arm: the capture image and shadow the press posted belong to the
 * take it starts. A stopped Song section overdubs from its top, so it is
 * started there first. */
static void le_handoff_record_now(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  /* A take the engine would refuse starts nothing, not a bare Play. */
  if (le_capture_refused(e, ch, load_i32(&t->a_state))) {
    le_handoff_disarm(e, ch);
    return;
  }
  t->pending_record = 0;
  t->pending_trigger = 0;
  store_i32(&t->a_pending, 0);
  if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG &&
      load_i32(&t->a_state) == LE_TRACK_STOPPED) {
    le_song_start(e, ch, frame);
  }
  le_plog_push(e, frame, (le_command){.code = LE_CMD_RECORD, .arg_i = ch});
  handle_record(e, ch, frame);
}

/* LE_CMD_ARM trigger 3: a Record waiting for the handoff (le_engine_record
 * prepared it). The target may have moved since the press; with nothing
 * sounding any more it records at once, as the handoff is its boundary and
 * quantize does not apply (a Band punch-in starts in phase). A Band
 * section's first take on a running rig is the exception: Band always
 * starts a first take on the loop's top, so it becomes a grid arm. */
static void le_handoff_record_request(le_engine* e, int32_t ch,
                                      uint64_t frame) {
  le_track* t = &e->tracks[ch];
  if (!le_section(e, ch) || !le_handoff_target_ok(t, 1)) {
    if (ch == e->song_target) le_song_cancel(e);
    le_handoff_disarm(e, ch);
    return;
  }
  if (!le_handoff_wait(e, ch, 1)) {
    if (load_i32(&t->a_state) == LE_TRACK_EMPTY && le_band_section(e, ch) &&
        e->clock.length > 0 &&
        !le_transport_held(e)) {
      le_handoff_set_arm(e, t, 0);
      return;
    }
    le_handoff_record_now(e, ch, frame);
    return;
  }
  if (e->song_target != ch) { /* refused: another track captures */
    le_handoff_disarm(e, ch);
    return;
  }
  le_handoff_set_arm(e, t, 3);
}

/* A Record on [ch] starts a take or an overdub, or waits to, and the last
 * press wins (SEG-258). A take waiting for sound, or for the external clock
 * (#1228 Part 5), may start on any frame, and starting one ends the other's
 * capture, so neither such a wait nor, with [sound], any other take's start
 * may stand beside it: two that heard the same frame left a loop one frame
 * long. An armed punch-in or take end belongs to a track with content and
 * stays. */
static void le_take_wait_move(le_engine* e, int32_t ch, int sound) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (c == ch || !t->pending_record ||
        load_i32(&t->a_state) != LE_TRACK_EMPTY ||
        (!sound && t->pending_trigger != 1 &&
         t->pending_trigger != LE_ARM_CLOCK)) {
      continue;
    }
    if (c == e->song_target) le_song_cancel(e);
    le_handoff_disarm(e, c);
  }
}

static int le_state_captures(int32_t state) {
  return state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING;
}

/* After a Record on [ch] that found it in state [was]: a take or an overdub
 * that started, or waits for its boundary or its count-in, ends another
 * track's wait for sound or for the clock. A press that ended a capture, or
 * was refused, leaves it. */
static void le_record_press_settle(le_engine* e, int32_t ch, int32_t was) {
  if (le_state_captures(was)) return;
  const int32_t st = load_i32(&e->tracks[ch].a_state);
  if (le_state_captures(st) || e->launch_action[ch] != 0 ||
      (e->tracks[ch].pending_record && !le_capture_refused(e, ch, st))) {
    le_take_wait_move(e, ch, 0);
  }
}

static int le_handoff_convert_arm(le_engine* e, int32_t ch, uint64_t frame) {
  if (!le_handoff_target_ok(&e->tracks[ch], 1) ||
      le_handoff_source(e, ch) < 0) {
    return 0;
  }
  if (le_handoff_newer_waits(e, ch)) {
    le_handoff_disarm(e, ch);
  } else {
    le_handoff_record_request(e, ch, frame);
  }
  return 1;
}

/* The handoff: stop every sounding section, start the
 * target. The caller passes the frame the target's first sample sounds on.
 *
 * The target starts before the sections stop, so the rig never reads held in
 * between: a held rig would count a Record in, or unpark a rhythm track the
 * user stopped. The log still reads the stops first, as a replay needs. */
static void le_song_commit(le_engine* e, uint64_t frame) {
  const int32_t target = e->song_target;
  const int record = e->song_record;
  uint32_t sounding = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const int32_t st = load_i32(&e->tracks[c].a_state);
    if (!le_section(e, c) || c == target ||
        (st != LE_TRACK_PLAYING && st != LE_TRACK_OVERDUBBING)) {
      continue;
    }
    sounding |= 1u << c;
    le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = c});
  }
  if (record) {
    le_handoff_record_now(e, target, frame);
  } else {
    le_handoff_play_now(e, target, frame);
  }
  le_song_cancel(e); /* it kept the rig from reading held until here */
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (!(sounding & (1u << c))) continue;
    handle_stop(e, c, frame);
    /* A quantized overdub queued on it would start it again. */
    if (e->tracks[c].pending_record) le_handoff_disarm(e, c);
  }
}

/* Band's per-frame half, run after the shared clock ticked and the grid
 * arms fired: count the source's sounding frames, latch its lap end, and
 * commit on the shared loop's top at or after it. */
static void le_band_handoff_tick(le_engine* e, int wrapped, uint64_t frame) {
  if (e->song_target < 0 ||
      load_i32(&e->a_looper_mode) != LE_LOOPER_MODE_BAND ||
      !valid_channel(e, e->song_source)) {
    return;
  }
  le_track* src = &e->tracks[e->song_source];
  const int32_t st = load_i32(&src->a_state);
  const int32_t len = load_i32(&src->lanes[0].a_len);
  if ((st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING) && len > 0) {
    e->song_elapsed++;
    /* Not on the frame the source starts sounding: a take that closes on a
     * loop top reads its lap edge on that same frame, and it plays a lap
     * before it hands off, as in Song. sounding_frames, counted after this
     * in le_shared_clock_one_shots, is still 0 on that frame. */
    if (le_track_lap_edge(e, src) && src->sounding_frames > 0) {
      e->song_edge = 1;
    }
  } else if (e->song_edge) {
    e->song_elapsed++; /* Once stopped it on its edge: the top is near */
  }
  if (wrapped && e->song_edge && le_song_queue_valid(e)) {
    le_song_commit(e, frame);
  }
}

static void le_one_shot_stop(le_engine* e, le_track* t, int32_t ch,
                             uint64_t frame);
static void le_transport_park(le_engine* e, uint64_t frame);

#include "engine_track_wait.inc"

static int le_song_sounding(le_engine* e, int32_t ch) {
  const int32_t st = load_i32(&e->tracks[ch].a_state);
  return st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING;
}

/* Keeps the Song or Band section that sounded most recently: the one
 * sounding now (the remembered one while it still sounds, else the lowest
 * that does), else the last one that did. A track that empties, or is
 * marked rhythm, is forgotten. */
static void le_song_note_last(le_engine* e) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode != LE_LOOPER_MODE_SONG && mode != LE_LOOPER_MODE_BAND) return;
  int32_t last = e->song_last;
  if (last >= e->track_count || (last >= 0 && !le_section(e, last)) ||
      (last >= 0 && load_i32(&e->tracks[last].a_state) == LE_TRACK_EMPTY)) {
    last = -1;
  }
  if (last < 0 || !le_song_sounding(e, last)) {
    for (int32_t c = 0; c < e->track_count; ++c) {
      if (le_section(e, c) && le_song_sounding(e, c)) {
        last = c;
        break;
      }
    }
  }
  if (last != e->song_last) {
    e->song_last = last;
    store_i32(&e->a_song_last, last);
  }
}

/* Publishes the waiting request, once per block: the share of the wait
 * already played, elapsed / (elapsed + what is left now). The fraction never
 * reaches one while the request waits: only the commit ends it, and the
 * commit clears the word. A Record arm left behind by a dropped request is
 * cleared here, so the arm and the request always go together. */
static void le_song_publish(le_engine* e) {
  le_song_note_last(e);
  const int valid = le_song_queue_valid(e);
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (t->pending_record && t->pending_trigger == 3 &&
        !(valid && e->song_record && c == e->song_target)) {
      le_handoff_disarm(e, c);
    }
  }
  if (!valid) return;
  const int64_t left = le_handoff_frames_left(e);
  uint64_t progress = 0;
  if (left >= 0) {
    const int64_t total = e->song_elapsed + (left > 0 ? left : 1);
    progress = (uint64_t)e->song_elapsed * 0xFFFFFFu / (uint64_t)total;
    if (progress >= 0xFFFFFFu) progress = 0xFFFFFEu;
  }
  atomic_store_explicit(&e->a_song_queue,
                        ((uint32_t)progress << 8) |
                            (e->song_record ? 0x80u : 0u) |
                            (uint32_t)(e->song_target + 1),
                        memory_order_relaxed);
}

/* Applies one lane-mute command, capture-aware. Muting a CAPTURING track
 * punches the capture out (mirroring rec-stop's finalize-then-mute — recording
 * into silence is never meaningful) and defers the mute itself to the capture
 * end via pending_mute, so a capturing track is never observed muted: the
 * mute lands exactly when the capture ends (le_consume_pending_mutes),
 * including across a deferred master-finalize crossfade. The punch-out is
 * logged as the RECORD it is; the deferred mute logs when it lands. Unmutes
 * (and mutes on non-capturing tracks) apply immediately and log verbatim.
 * [muting] is LE_LANE_MUTE_STOP for the Rec-mode Stop's mute, which is a mute
 * in every way (the log's 1 too) and also marks a lane it turns from unmuted
 * to muted (le_track::stop_muted). */
static void le_apply_mute_cmd(le_engine* e, int32_t ch, int32_t lane,
                              int muting, const le_command* cmd,
                              uint64_t frame) {
  le_track* t = &e->tracks[ch];
  le_lane* ln = &t->lanes[lane];
  const int32_t st = load_i32(&t->a_state);
  if (muting &&
      (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING)) {
    /* A mute of the player's own that waits already stays an ordinary one: a
     * Stop does not take one over (SEG-125). */
    if (ln->pending_mute != 1) ln->pending_mute = muting;
    t->tail_spare_next &= ~(1u << lane);
    /* The Rec-mode Stop's own mute while its park waits for the overdub's
     * grid end (#1782): the pass runs to that end, and the mute lands with
     * the park. Any later mute of the lane punches out as usual. */
    const uint32_t own = LE_PARK_ARMED | (1u << lane);
    if ((t->park & own) == own && t->pending_record &&
        t->pending_trigger == 0) {
      t->park &= ~(1u << lane);
      return;
    }
    t->park = 0;
    /* The punch-out supersedes any armed (quantized) action on this track —
     * exactly as apply_command's LE_CMD_RECORD case clears it for a real
     * press. A stale arm would re-fire at the next loop top on the now-
     * PLAYING track and start a spurious overdub (whose capture-start
     * auto-unmute would then override the very mute being applied here). */
    t->pending_record = 0;
    t->pending_trigger = 0;
    store_i32(&t->a_pending, 0);
    /* A master finalize already deferring (xfade_capture > 0) will consume
     * the pending at its completion — no second punch-out. */
    if (t->xfade_capture == 0) {
      le_plog_push(e, frame,
                   (le_command){.code = LE_CMD_RECORD, .arg_i = ch});
      handle_record(e, ch, frame);
    }
    return;
  }
  ln->pending_mute = 0;
  /* The Rec-mode Stop's mute (#1773, LE_CMD_SPARE_TAIL): on a stopped,
   * unmuted lane it leaves the gate open, so the tail its Stop set ringing
   * drains. A lane already muted keeps the gate it has. */
  const uint32_t bit = 1u << lane;
  const int spare = (t->tail_spare_next & bit) && muting &&
                    st == LE_TRACK_STOPPED && !load_i32(&ln->a_muted);
  t->tail_spare_next &= ~bit;
  const int stop = muting == LE_LANE_MUTE_STOP;
  if (muting && load_i32(&ln->a_muted)) {
    /* Already muted: nothing moves, but a mute of the player's own is an
     * ordinary one from here, and a Stop does not take one over. */
    if (!stop) t->stop_muted &= ~bit;
  } else {
    if (spare) {
      store_i32(&ln->a_muted, 1);
      t->gate_spared = 1;
    } else {
      le_lane_store_muted(t, lane, muting ? 1 : 0);
    }
    if (stop) t->stop_muted |= bit;
  }
  le_command logged = *cmd;
  if (stop) logged.lanef.value = 1.0f; /* only a lane command says Stop */
  le_plog_push(e, frame, logged);
}

static void handle_clear(le_engine* e, int32_t ch, int freeze, uint64_t frame) {
  if (!valid_channel(e, ch)) return;
  if (ch == e->song_source || ch == e->song_target) le_song_cancel(e);
  le_launch_remove(e, ch);
  e->launch_grace[ch] = 0;
  store_i32(&e->tracks[ch].a_launch_grace, 0);
  le_track* t = &e->tracks[ch];
  le_dub_cut(e, t, 0u);
  const float fade_amount = le_fade_own(e, t);
  const uint32_t key = le_track_settled_key(t); /* the slot keeps its audio */
  int32_t frozen_len = 0;
  le_reset_track_playback(t);
  /* A user clear on a capturing track (accepted design, slice 2): freeze the
   * take STOPPED at the clear boundary first — the same finalize a stop press
   * runs, so a defining take still sets the grid and a later take keeps its
   * whole-loop span with silence past what was captured — then report what
   * the restore point needs and erase as usual. The
   * capture is never resumed: undo brings the frozen take back STOPPED. */
  if (freeze) {
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_RECORDING && t->record_pos <= 0) {
      /* Nothing captured yet: nothing to freeze, and no one-frame master. */
    } else if (st == LE_TRACK_RECORDING) {
      if (e->clock.length == 0) {
        le_take_close_early(e, t);
        finalize_master(e, t, LE_TRACK_STOPPED, frame);
      } else {
        /* No fold: nothing is captured after a freeze, so the taper fades
         * the tail instead (allow_fold = 0). */
        finalize_new_track(e, t, LE_TRACK_STOPPED, frame, 0);
      }
    } else if (st == LE_TRACK_OVERDUBBING) {
      /* The pass ends here; its writes were in place, so the live slot holds
       * base + layers + the partial pass, which is what comes back. */
      store_i32(&t->a_state, LE_TRACK_STOPPED);
      le_consume_pending_mutes(e, t, LE_TRACK_STOPPED, 0, frame);
    }
    frozen_len = load_i32(&t->a_state) == LE_TRACK_STOPPED
                     ? load_i32(&t->lanes[0].a_len) : 0;
  }
  le_fold_hold(e, t); /* an undoable clear's way back finishes it (SEG-267) */
  const int32_t span = le_track_lap(e, t); /* for the restore (SEG-211) */
  if (load_i32(&t->a_state) != LE_TRACK_EMPTY) store_i32(&t->a_back_lap, span);
  le_audio_rev_bump_keyed(t, key); /* [R1] clear: the track's content is
                                    * gone */
  const int32_t anchor = le_track_anchor(t); /* for the restore (#854) */
  t->record_pos = 0;
  t->start_iter = 0;
  t->pending_record = 0;
  t->od_gain = 0.0f;
  t->xfade_capture = 0; /* cancel any in-flight seam-crossfade deferral */
  le_take_snap_reset(t); /* and a snapped close's (SEG-226) */
  t->seam_capture = 0;  /* and any trailing seam overlap capture (#728) */
  /* Same class of per-take audio-thread-local deferral state as xfade_capture
   * above (A6): a stale armed target from an aborted take must not survive
   * into whatever the track records next. Defensive — le_arm_length_preset_
   * target already unconditionally overwrites this at the START of every
   * defining take, so a clear between takes has no reachable window where a
   * stale value would be read, but it costs nothing to reset it here too. */
  t->length_preset_target_frames = 0;
  t->bar_end_state = 0;
  store_i32(&t->a_pending, 0);
  store_i32(&t->a_state, LE_TRACK_EMPTY);
  le_transform_reset(e, t, frame);
  le_speed_reset_if_empty(e, frame);
  le_track_set_len(t, 0);
  store_i32(&t->a_multiple, 1);
  /* B3, D18: the track's own division state dies with its content — a
   * re-record decides fresh. The PRIMARY DESIGNATION itself is session-level
   * state (a_primary_track), not per-track, and is deliberately untouched
   * here even when [t] is the primary being cleared (D18: persists through
   * clear; no auto-reassignment). */
  store_i32(&t->a_sync_divisor, 0);
  /* Free mode (B2b): this track's own clock (if it had one established)
   * dies with its content, exactly like the master dies with the last
   * track's content below — unconditional and cheap (a no-op reset when
   * already dormant, i.e. every mode but Free), so "a track reading EMPTY
   * has a dormant free_clock" is an invariant provable by construction
   * rather than by tracing every path that can reach EMPTY (this one, and
   * LE_CMD_UNDO_TO_EMPTY below). */
  le_loop_clock_reset(&t->free_clock);
  t->free_iteration = 0;
  reset_track_viz(e, ch);
  e->trk_play_pos[ch] = 0;
  /* Drop the per-pass capture wholesale: the control thread reclaimed every
   * posted shadow slot when it pushed this clear and bumped the generation (we
   * mirror the bump), so an already-pushed retire event from before the clear
   * reads as stale and is never re-stacked. */
  le_dub_drop_armed(t);
  t->dub_gen_audio++;
  t->fold_owns_flight = 0;
  atomic_store_explicit(&t->a_layer_in_flight, 0, memory_order_release);
  /* A cleared track comes back unmuted: the next recording is always audible
   * rather than silently muted by a leftover Stop (or a pending mid-capture
   * mute whose capture this clear just destroyed). */
  t->tail_spare_next = 0;
  t->gate_spared = 0;
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    le_lane_store_muted(t, l, 0);
    t->lanes[l].pending_mute = 0;
  }
  /* If every track is now empty, reset the master so a new loop can be defined.
   * Buffers are not zeroed here (RT-unsafe); a re-record overwrites a full loop
   * before the track is heard, so stale data never plays. This runs BEFORE the
   * ack bump below: the bump's release pairs with le_effective_state's acquire,
   * so a control thread that has seen this clear acked is guaranteed to also
   * see the master reset — e.g. the first-wrap pre-arm gate reading
   * a_master_len after an internal grid-redefine clear must read 0, never the
   * dead grid's length (a stale read there would pre-arm, and strand a
   * cap-sized slot on, the defining capture the gate exists to skip). */
  int all_empty = 1;
  for (int32_t k = 0; k < e->track_count; ++k) {
    if (load_i32(&e->tracks[k].a_state) != LE_TRACK_EMPTY) {
      all_empty = 0;
      break;
    }
  }
  if (all_empty) {
    le_shared_clock_reset(e);
    e->loop_iteration = 0;
    store_i32(&e->a_master_len, 0);
    store_i32(&e->a_master_pos, 0);
    /* The grid dies with its loop, and so does a tempo derived from it
     * (SEG-117): the next free take derives its own. A manual or tapped tempo
     * survives (D6), and the next defining loop rounds to it. This all-empty
     * reset is also exactly what releases the D6 tempo lock. */
    le_set_loop_grid(e, 0);
    le_forget_derived_tempo(e);
    store_i32(&e->a_current_beat, 0);
    e->grid_prev_beat = -1;
    /* The tap pair dies with the lock: a tap latched before the D6 lock
     * engaged must not pair with the first tap after this release (a
     * record+clear span inside the 0.2–2 s window would otherwise publish a
     * plausible-looking but meaningless TAPPED tempo). */
    e->has_tap = 0;
    e->last_tap_frame = 0;
    le_speed_reset_if_empty(e, frame); /* an empty loop has no speed (M2) */
    /* ...and no recorded tempo; the reference stays for a Clear Undo. */
    store_f32(&e->a_recorded_tempo_bits, 0.0f);
    /* Clear the loop waveform so a re-record starts from silence. */
    e->loop_viz_bucket = -1;
    for (int i = 0; i < LE_VIZ_POINTS; ++i) {
      store_f32(&e->a_loop_viz[i], 0.0f);
      for (int t = 0; t < e->track_count; ++t) {
        store_f32(&e->a_track_viz[t][i], 0.0f);
      }
    }
  }
  le_primary_reconcile(e); /* the last take's clear takes the crown with it */
  /* Publish before the acknowledgement. Unlike the event ring, this one-slot
   * mailbox remains available until control can attach the matching point. */
  uint32_t bits;
  memcpy(&bits, &fade_amount, sizeof(bits));
  atomic_fetch_add_explicit(&t->a_clear_revision, 1, memory_order_seq_cst);
  atomic_store_explicit(&t->a_clear_generation, t->dub_gen_audio, memory_order_seq_cst);
  atomic_store_explicit(&t->a_clear_fade_amount, bits, memory_order_seq_cst);
  atomic_store_explicit(&t->a_clear_len, frozen_len, memory_order_seq_cst);
  atomic_store_explicit(&t->a_clear_span, span, memory_order_seq_cst);
  atomic_store_explicit(&t->a_clear_anchor, anchor, memory_order_seq_cst);
  atomic_fetch_add_explicit(&t->a_clear_revision, 1, memory_order_seq_cst);
  atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
  /* Undo/redo stacks and each lane's a_live are reset by le_engine_clear on the
   * control thread; the audio thread only resets the state/transport here. */
}

/* Per-lane / per-monitor effects DSP (the effect kernels, the phase-vocoder /
 * PSOLA octaver, the Freeverb reverb, and the chain runner) moved to engine_fx.c
 * (S1). The cross-TU surface and the PV/PSOLA tuning constants live in
 * engine_fx.h. */

/* SEG-226: keeps every lane's clean head as it is before a snapped close's
 * seam fold rewrites it, for the close's Undo; the heard planes' heads are
 * kept as their fold runs (le_take_snap_save_heard). */
static void le_take_snap_save(le_engine* e, le_track* t, int32_t len) {
  const int32_t F = seam_xfade_frames(e);
  le_take_snap_rec_begin(e);
  e->snap_save_ch = (int32_t)(t - e->tracks);
  e->snap_save_len = len;
  if (e->snap_head == NULL || F > e->snap_head_cap) {
    e->snap_save_n = -1; /* the fold runs unsaved: no Undo entry */
    return;
  }
  const int32_t cap = e->snap_head_cap;
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    const int32_t live = load_i32(&t->lanes[l].a_live);
    const float* b = t->lanes[l].pool[live];
    float* d = e->snap_head + (size_t)(l * 3) * (size_t)cap;
    if (b != NULL && t->lanes[l].pool_cap[live] >= len + F) {
      memcpy(d, b, (size_t)F * sizeof(float));
    } else {
      memset(d, 0, (size_t)F * sizeof(float));
    }
  }
  e->snap_save_n = F;
  e->snap_save_heard = 0u;
}

/* SEG-226: publishes a snapped close's Undo material at the block start
 * after it, once the post-pass has folded its heard images. */
static void le_take_snap_publish(le_engine* e) {
  if (!e->snap_rec_ready) return;
  e->snap_rec_ready = 0;
  le_track* t = &e->tracks[e->snap_rec_ch];
  e->snap_rec_heard = e->snap_rec_n > 0 ? e->snap_save_heard : 0u;
  e->snap_rec_rev = atomic_load_explicit(&t->a_audio_rev,
                                         memory_order_relaxed);
  e->snap_save_ch = -1;
  atomic_fetch_add_explicit(&e->a_snap_rec_seq, 1u, memory_order_release);
}

/* Completes a deferred crossfade-finalize of the defining master (set up by
 * request_master_finalize once xfade_capture frames of overlap are captured):
 * folds that overlap into the head with the shared equal-gain seam fold, then
 * finalizes the loop at exactly `len` (length, and so tempo/quantize, are
 * preserved — the overlap is scratch, never part of the loop). */
static void finalize_master_xfade(le_engine* e, le_track* t, uint64_t frame) {
  const int32_t len = t->xfade_len;
  if (t->snap_press > 0 && t->snap_cut == len) le_take_snap_save(e, t, len);
  le_take_fade_start(e, t, len);
  le_seam_fold(t, len, seam_xfade_frames(e));
  le_heard_seam_fold(e, t, len, seam_xfade_frames(e), 0);
  t->record_pos = len; /* finalize at the intended length, not len+F */
  t->xfade_capture = 0;
  finalize_master(e, t, t->xfade_end_state, frame);
}

/* Keep the recorded source image independent of live faders. Only the
 * effective values enter meters, render caches and primitive performance logs. */
static void le_publish_lane_mix(le_engine* e, int ch, int l, uint64_t frame,
                                int gain_changed, int pan_changed) {
  le_lane* ln = &e->tracks[ch].lanes[l];
  const float gain = ln->live_level * ln->image_gain;
  const float pan = fmaxf(-1.0f, fminf(1.0f, ln->live_pan + ln->image_pan));
  float gl, gr;
  le_pan_gains(pan, &gl, &gr);
  store_f32(&ln->a_vol_bits, gain);
  store_f32(&ln->a_pan_bits, pan);
  store_f32(&ln->a_pan_gl_bits, gl);
  store_f32(&ln->a_pan_gr_bits, gr);
  if (gain_changed) le_plog_push(e, frame, (le_command){
      .code = LE_CMD_SET_LANE_VOLUME, .lanef = {ch, l, gain}});
  if (pan_changed) le_plog_push(e, frame, (le_command){
      .code = LE_CMD_SET_LANE_PAN, .lanef = {ch, l, pan}});
}

/* Generation survives a take that starts and ends between two polls. */
static void le_apply_capture_image(le_engine* e, le_track* t, uint64_t frame) {
  const le_record_image image = t->pending_image;
  if (image.revision == 0) return;
  t->pending_image.revision = 0;
  /* A track's job runs to here before its recipes change (#1729). */
  le_trk_jobs_flush(e, 1u << (t - e->tracks));
  le_fx_recipe_apply(e, t->pending_fx, frame);
  t->pending_fx = NULL;
  const int ch = (int)(t - e->tracks);
  e->capture_image_dirty |= 1u << ch;
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    if (!(image.lane_mask & (1u << l))) continue;
    t->lanes[l].image_gain = image.gain[l];
    t->lanes[l].image_pan = image.pan[l];
    le_publish_lane_mix(e, ch, l, frame, 1, 1);
  }
  atomic_store_explicit(&t->a_image_revision, image.revision, memory_order_release);
}

/* Stores a pan or balance [v] (NaN reads as centre; clamped to -1..1) with
 * its precomputed gains, for the lane, monitor and output bus handlers. */
static inline void le_store_pan(_Atomic uint32_t* pan_bits,
                                _Atomic uint32_t* gl_bits,
                                _Atomic uint32_t* gr_bits, float v) {
  if (!(v >= -1.0f)) v = v < -1.0f ? -1.0f : 0.0f;
  if (v > 1.0f) v = 1.0f;
  float gl;
  float gr;
  le_pan_gains(v, &gl, &gr);
  store_f32(gl_bits, gl);
  store_f32(gr_bits, gr);
  store_f32(pan_bits, v);
}

/* Sums a lane/monitor's processed (l, r) pair into the masked channels of ONE
 * frame's channel slice [o]: the left on the first masked channel and the
 * right on the second; any further masked channels — and the lone channel
 * when only one is masked — get the (l + r)/2 sum, so no routed output is
 * ever dropped. A mono source has l == r, so a single masked channel gets l,
 * two get (l, r) == (l, l), and extras get the mid == l: identical to plain
 * mono routing.
 *
 * Split out of le_fx_route (slice 3e) so the recorded tracks can be routed
 * into a scratch frame instead of the output buffer when the All tracks chain
 * has something on it — the stage runs on the recorded mix per destination,
 * which is exactly this array. */
static LE_AUDIO_HOT_AT(0) void le_fx_route_frame(float* o, int ch_out, uint32_t mask, float l,
                              float r) {
  const float mid = 0.5f * (l + r);
  int n = 0;
  for (int c = 0; c < ch_out; ++c) {
    if (mask & (1u << c)) n++;
  }
  if (n == 0) return;
  int idx = 0;
  for (int c = 0; c < ch_out; ++c) {
    if (!(mask & (1u << c))) continue;
    o[c] += (n == 1) ? mid : (idx == 0) ? l : (idx == 1) ? r : mid;
    idx++;
  }
}

static void le_fx_route(float* out, int f, int ch_out, uint32_t mask, float l,
                        float r) {
  le_fx_route_frame(out + (size_t)f * (size_t)ch_out, ch_out, mask, l, r);
}

/* Drops the last `drop` captured frames of a RECORDING non-defining track
 * (audio thread; A3's quantized record END, round-down case): zeroes them in
 * every lane's live buffer — mirroring the record write head's own mapping,
 * including the fixed-multiple wrap — and rewinds record_pos, so the finalize
 * that follows lands exactly on the rounded-down grid boundary. The zeroed
 * region was silence before the capture began (le_prepare_new_capture memsets
 * the take's buffers), so this restores the pre-capture state. Bounded: a
 * round-down drop is under half a subdivision unit (<= half a bar), a
 * one-shot cost on the press's apply, not a per-frame one. */
static void le_truncate_capture_tail(le_engine* e, le_track* t, int32_t drop) {
  if (drop <= 0 || drop > t->record_pos) return;
  const int32_t ch = (int32_t)(t - e->tracks);
  const int32_t offset = load_i32(&e->a_record_offset);
  const int32_t k = le_effective_multiple(e);
  const int32_t known_len =
      (k >= 1 && e->clock.length > 0) ? k * e->clock.length : 0;
  const int32_t lanes = le_lanes_active(t);
  /* A command's apply, at the block start: the images are up to date. */
  le_heard_truncate(e, t, (int64_t)t->record_pos - drop, t->record_pos, offset,
                    known_len);
  for (int32_t l = 0; l < lanes; ++l) {
    float* b = t->lanes[l].pool[load_i32(&t->lanes[l].a_live)];
    if (b == NULL) continue;
    for (int64_t p = (int64_t)t->record_pos - drop; p < t->record_pos; ++p) {
      int64_t w = p - offset; /* the same mapping the write head used */
      if (w < 0) continue;    /* latency-window frames were never written */
      if (known_len > 0 && w >= known_len) w %= known_len;
      if (w >= e->max_loop_frames) continue;
      b[(int32_t)w] = 0.0f;
    }
  }
  t->record_pos -= drop;
  t->capture_cut = drop;
}

static void le_apply_one_shot(le_track* t, int enabled) {
  const int32_t state = load_i32(&t->a_state);
  if (enabled && !load_i32(&t->a_one_shot) &&
      (state == LE_TRACK_PLAYING || state == LE_TRACK_OVERDUBBING)) {
    t->once_current_pass = 1;
  } else if (!enabled) {
    t->once_current_pass = 0;
  }
  store_i32(&t->a_one_shot, enabled);
}

/* Coupled recording-start edits cancel signal arms in the same command as
 * the setting; grid and handoff arms belong to other controls and stay pending. */
static void le_cancel_signal_arms(le_engine* e) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (t->pending_record && t->pending_trigger == 1) {
      t->pending_record = 0;
      t->pending_trigger = 0;
      store_i32(&t->a_pending, 0);
    }
  }
}


/* Performance event log emission (part 3): the audited subset of LE_CMD_* that
 * affects audibility gets logged verbatim (same code, same union arm) at
 * `frame` — the elapsed-frames-since-arm value at the START of the buffer
 * currently being processed (apply_command runs once per le_engine_process
 * call, before the per-frame loop, so this is as fine-grained as a
 * ring-applied command can be tagged; see docs/formats/performance-event-log-
 * format.md for why finer isn't meaningful here). Excluded, with the audit
 * rationale: LE_CMD_MEASURE_LATENCY_PATH (a device-calibration workflow, not a
 * performance action); LE_CMD_SET_RECORD_OFFSET (a calibration/config value,
 * not something changed mid-performance); LE_CMD_ARM/LE_CMD_DISARM (scheduling
 * intent only — the eventual fire is what's logged, as LE_PLOG_RECORD_START,
 * sample-accurately from inside the per-frame loop below); LE_CMD_DUB_SHADOW
 * (internal shadow-pool bookkeeping, not itself an audible change);
 * LE_CMD_PERF_ARM/LE_CMD_PERF_DISARM (meta — arming/disarming the capture
 * session isn't part of what the session captures);
 * LE_CMD_FINALIZE_TAKE (the ARM/DISARM rationale from the other side: the
 * command is finalize intent, and the transport fact it causes — RECORD_END,
 * or RECORD_ABORT for a cancelled count-in — is what is logged, from
 * finalize_new_track / handle_finalize_take). A command that changes
 * output but isn't logged here is a standing review-checklist item (the
 * umbrella plan). */

/* Validate every affected source before publishing any route or count. */
static int le_apply_routing(le_engine* e, const le_mix_settings* mix,
                            uint64_t frame) {
  if (!le_mix_valid(e, mix)) return 0;
  uint32_t sources = mix->source_track_mask | mix->lane_count_mask;
  for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES; ++i)
    if (mix->routing_input_mask & (UINT64_C(1) << i)) sources |= 1u << (i / LE_MAX_LANES);
  int blocked = 0;
  for (int ch = 0; ch < e->track_count; ++ch) {
    if (!(sources & (1u << ch))) continue;
    le_track* t = &e->tracks[ch];
    if (mix->lane_count_mask & (1u << ch)) {
      /* A take needs the whole cap. A track that holds one needs its length:
       * an Undo since the post may have made a history image live (SEG-96). */
      const int32_t need = load_i32(&t->a_state) != LE_TRACK_EMPTY
                               ? load_i32(&t->lanes[0].a_len)
                               : e->max_loop_frames;
      for (int l = le_lanes_active(t); l < mix->lane_count[ch]; ++l) {
        const int live = le_live_slot(&t->lanes[l]);
        /* An image at a rate of its own holds every lane where it is all the
         * slot has (SEG-288). */
        if (le_own_alone(e, ch, live)) continue;
        if (t->lanes[l].pool[live] == NULL ||
            t->lanes[l].pool_cap[live] < need) blocked = 1;
      }
    }
    const int st = load_i32(&t->a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        t->pending_record || load_i32(&t->a_layer_in_flight) ||
        (e->launch_action[ch] != 0)) blocked = 1;
  }
  if (blocked) return 0; /* refuse the whole batch before any observable write */
  for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES; ++i) {
    const uint64_t bit = UINT64_C(1) << i;
    const int ch = i / LE_MAX_LANES, l = i % LE_MAX_LANES;
    if (mix->routing_input_mask & bit) {
      store_i32(&e->tracks[ch].lanes[l].a_input_channel, mix->lane_input[i]);
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_INPUT,
        .lanei = {ch, l, mix->lane_input[i]}});
    }
    if (mix->routing_output_mask & bit) {
      atomic_store_explicit(&e->tracks[ch].lanes[l].a_output_mask,
                            mix->lane_output[i], memory_order_relaxed);
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_OUTPUT,
        .lanei = {ch, l, (int32_t)mix->lane_output[i]}});
    }
  }
  for (int ch = 0; ch < e->track_count; ++ch)
    if (mix->lane_count_mask & (1u << ch)) {
      le_track* t = &e->tracks[ch];
      /* A lane that joins a track holding a take takes the track's length,
       * as every lane of it does (le_track_set_len), so a pass that writes
       * it is exported (#1825). It holds nothing of its own (le_mix_valid
       * refuses to shrink past a recoverable lane), and le_prepare_routing
       * silenced its live slot. An empty track's lanes keep 0. */
      const int32_t len = load_i32(&t->a_state) != LE_TRACK_EMPTY
                              ? load_i32(&t->lanes[0].a_len) : 0;
      for (int l = le_lanes_active(t); l < mix->lane_count[ch]; ++l)
        store_i32(&t->lanes[l].a_len, len);
      atomic_store_explicit(&t->lane_count, mix->lane_count[ch], memory_order_release);
      /* The lanes the track mixes from here (#1824, events.log 17). */
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_COUNT,
        .lanei = {ch, 0, mix->lane_count[ch]}});
    }
  return 1;
}

/* A length edit's playhead map (#1168): index i of the old image reads
 * (i - start) mod len in the new one, so the kept material continues at the
 * same sample and an omitted region lands at the same phase of the kept one. */
static int32_t le_length_map(int64_t i, int32_t start, int32_t len) {
  int64_t m = (i - start) % len;
  if (m < 0) m += len;
  return (int32_t)m;
}

/* The track's bounded clock position (#1168): the shared clock plus its
 * multiple's segment (a Sync division folds into its slice), or the private
 * Free/Song clock — what the edit's map moves the clocks through. Reads go
 * through the unbounded song position and the read head instead (#1179). */
static int64_t le_length_base_position(le_engine* e, le_track* t,
                                       int32_t* len_out) {
  const int32_t len = load_i32(&t->lanes[0].a_len);
  *len_out = len;
  if (len <= 0) return 0;
  if (e->clock.length > 0) {
    int64_t position = e->clock.position;
    if (load_i32(&t->a_sync_divisor) < 2) {
      int32_t k = load_i32(&t->a_multiple);
      if (k < 1) k = 1;
      position += (int64_t)(((e->loop_iteration - t->start_iter) %
                             (uint64_t)k) *
                            (uint64_t)e->clock.length);
    }
    return position;
  }
  if (t->free_clock.length > 0) return t->free_clock.position;
  return 0;
}

/* LE_CMD_SET_LENGTH accepted (#1168): one drain, before any frame of this
 * block is mixed, swaps the image, the length, the multiple or division and,
 * when the track holds the rig's only content, the master. The clock position
 * goes through the edit's map too; the read head's origin is then re-derived
 * from the mapped read index, so a Once relaunch, a reversed track or one at
 * another Speed keeps reading on from it. A turn still mixing the old head
 * snaps, and a Transpose render of the old image is dropped (dry). */
static void le_length_apply(le_engine* e, le_track* t, const le_command* cmd,
                            const le_length_fit* fit, uint64_t frame) {
  const int32_t ch = (int32_t)(t - e->tracks);
  const int32_t len = cmd->length.len;
  const int32_t start = cmd->length.start;
  int32_t old_len;
  const int64_t old_pos = le_length_base_position(e, t, &old_len);
  /* The read index through the head (direction, origin and Speed rate,
   * #1179), carried through the edit's map with its fraction. */
  const double old_index = le_track_read_index(e, t);
  const double whole = (double)(int64_t)old_index;
  const double index =
      le_length_map((int64_t)whole, start, len) + (old_index - whole);
  const int32_t pos = le_length_map(old_pos, start, len);
  le_dub_drop_armed(t); /* idle shadows sized for the old length */
  /* Each image keeps its key, as at a publish (le_track_publish_live). */
  const int32_t old = load_i32(&t->lanes[0].a_live);
  if (old >= 0 && old < LE_POOL_SLOTS) {
    atomic_store_explicit(
        &t->a_slot_key[old],
        atomic_load_explicit(&t->a_src_key, memory_order_relaxed),
        memory_order_relaxed);
  }
  const uint32_t key = atomic_load_explicit(
      &t->a_slot_key[cmd->length.pool_slot], memory_order_relaxed);
  /* The same material at another length (SEG-278). */
  if (cmd->length.pool_slot >= 0 && cmd->length.pool_slot < LE_POOL_SLOTS) {
    store_i32(&t->a_slot_timed[cmd->length.pool_slot], le_track_timed(t));
  }
  le_lanes_point(t, cmd->length.pool_slot);
  le_track_set_len(t, len);
  store_i32(&t->a_multiple, cmd->length.multiple);
  store_i32(&t->a_sync_divisor, cmd->length.divisor);
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) {
    le_loop_clock_set_length(&t->free_clock, len);
    t->free_clock.position = pos;
  } else if (cmd->length.reclock > 0) {
    le_plog_push(e, frame, (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED,
                                       .lock_log = {len, pos}});
    le_back_laps_move(e, e->clock.length, len);
    le_loop_clock_set_length(&e->clock, len);
    e->clock.position = pos;
    e->loop_iteration = 0;
    t->start_iter = 0;
    store_i32(&e->a_master_len, len);
    le_restore_musical_grid(e, fit->beats); /* the verdict kept the tempo */
    /* A snapped close's entry (SEG-226) keeps the beat count instead, and
     * the tempo follows the length, as the take's own close derived it. */
    if (cmd->length.retempo && fit->beats > 0 &&
        load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_DERIVED) {
      const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
      const double bpm = 60.0 * sr * (double)fit->beats / (double)len;
      if (bpm >= LE_GRID_TEMPO_MIN && bpm <= LE_GRID_TEMPO_MAX) {
        store_f32(&e->a_tempo_bpm_bits, (float)bpm);
      }
    }
    /* The edited take is the loop now: its lap and the recorded length both
     * move with it (SEG-209). */
    le_span_set(t, 0);
    le_tempo_latch(e);
    e->loop_viz_bucket = -1;
  } else if (cmd->length.divisor == 0 && e->clock.length > 0) {
    /* The segment the mapped position sits in, counted from the current
     * iteration (unsigned arithmetic: only differences are ever read). */
    const int32_t base = e->clock.length;
    const int64_t d = (int64_t)pos - e->clock.position;
    int64_t seg = d / base;
    if (d < 0 && d % base != 0) seg -= 1; /* floor */
    seg %= cmd->length.multiple;
    if (seg < 0) seg += cmd->length.multiple;
    t->start_iter = e->loop_iteration - (uint64_t)seg;
  }
  store_i32(&t->a_anchor, le_track_anchor(t)); /* at once (#854) */
  t->turn_left = 0;
  /* A Transpose render (#1179) is of the old image and length: the track
   * plays its dry take at once, with no window over the old render (its
   * pins released), until the cache worker renders the new image and
   * le_transpose_select engages it. */
  const int was_transposed = t->transpose_eff != 0;
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    t->src_ent[l] = NULL;
    t->turn_ent[l] = NULL;
    atomic_store_explicit(&t->a_src_pin[l], NULL, memory_order_release);
    atomic_store_explicit(&t->a_turn_src[l], NULL, memory_order_release);
  }
  t->transpose_eff = 0;
  store_i32(&t->a_transpose_eff, 0);
  store_i32(&t->a_src_out, 0);
  /* ...and so does a pitch bridge (#1675): the next buffer's
   * le_transpose_select starts it again over the new take, logged. */
  const int was_bridged = le_track_bridge_of(e, t)->on;
  le_track_bridge_of(e, t)->on = 0;
  int32_t new_len;
  const int64_t new_pos = le_track_song_position(e, t, &new_len);
  t->head.origin = le_head_origin(&t->head, index, new_pos, len);
  t->once_lag = 0.0;
  e->trk_play_pos[ch] =
      le_length_map(e->trk_play_pos[ch] % old_len, start, len);
  reset_track_viz(e, ch);
  le_audio_rev_bump_keyed(t, key); /* [R1] length edit: other audio */
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_LENGTH,
      .length_log = {ch, cmd->length.pool_slot, len, cmd->length.image_id}});
  if (was_bridged) le_source_len_log(e, t, frame);
  if (was_transposed || was_bridged) le_transpose_log(e, t, frame, 0);
  /* Off whole samples the exact index rides a Speed fact (#1179, E3). */
  if (!le_head_is_integral(&t->head)) le_speed_log(e, t, frame, index, 0);
}

static void apply_command_image(le_engine* e, const le_command* cmd,
                                uint64_t frame, int preserve_image);

/* Starts a turn's window for a head change at this frame and returns the
 * window logged with the change (0: none). A track that is not PLAYING, or a
 * loop shorter than two windows, snaps. A change while a window is still
 * mixing (L1) keeps that window and the head it fades out: the new head is
 * value-continuous with the one it replaces, so the blend carries on from
 * the output it was producing instead of dropping the old head mid-fade. */
static int32_t le_turn_begin(le_engine* e, le_track* t, int32_t len) {
  if (t->turn_left > 0) return t->turn_frames;
  const int32_t F = seam_xfade_frames(e);
  const int32_t turn =
      load_i32(&t->a_state) == LE_TRACK_PLAYING && len >= 2 * F ? F : 0;
  t->prev_head = t->head;
  t->turn_frames = turn;
  t->turn_left = turn;
  le_turn_sources(t, 0); /* the old head reads the source in force */
  /* ...through the pitch bridge if it was (#1675) */
  le_track_bridge_of(e, t)->turn = le_track_bridge_of(e, t)->on;
  return turn;
}

/* Whether Speed may change now (#1179): no track is capturing, finishing a
 * punch-out tail or a seam deferral, armed, launching, or counting in. The
 * callback's recheck of control's admission, which refused the same states
 * as it saw them. */
static int le_change_safe(le_engine* e, int clock_arms) {
  if (load_i32(&e->a_counting_in)) return 0;
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        t->od_gain != 0.0f || t->xfade_capture != 0 ||
        load_i32(&t->a_pending_launch)) return 0;
    if ((t->pending_record || load_i32(&t->a_pending)) &&
        !(clock_arms && t->pending_trigger == LE_ARM_CLOCK)) return 0;
  }
  return 1;
}

static int le_speed_change_safe(le_engine* e) { return le_change_safe(e, 0); }

/* The same for a change that keeps the take allowed: a take that waits for
 * the external clock, on an empty track, does not hold the loops' tempo or
 * place off it (#1228 Part 5). */
static int le_tempo_change_safe(le_engine* e) { return le_change_safe(e, 1); }

/* Moves one track's head to `rate` at the current song position (#1179):
 * re-origined so the index is continuous, the old head mixed out over the
 * seam's equal-gain turn window while it sounds (a loop too short to host
 * the window snaps), prints disengaged, published and logged with the exact
 * index. An empty track only takes the rate. */
static void le_head_set_rate(le_engine* e, le_track* t, double rate,
                             uint64_t frame);

/* An empty loop has no speed (M2; the pen's "04 / Speed / Empty loop" shows
 * none): when no track holds material any more, Speed returns to 1x, every
 * track's head with it, published (the host sees the factor change) and
 * logged, so the first take of the next loop is not refused. */
static void le_speed_reset_if_empty(le_engine* e, uint64_t frame) {
  if (e->speed_numer == e->speed_denom) return;
  for (int c = 0; c < e->track_count; ++c) {
    if (load_i32(&e->tracks[c].a_state) != LE_TRACK_EMPTY) return;
  }
  e->speed_numer = 1;
  e->speed_denom = 1;
  for (int c = 0; c < e->track_count; ++c) {
    le_head_set_rate(e, &e->tracks[c], le_track_rate(e, &e->tracks[c]), frame);
  }
  store_i32(&e->a_speed_ratio, le_speed_pack(1, 1));
}

/* Moves the head to `rate` with the index continuous (the body of
 * le_head_set_rate); returns the turn window and the index it continues
 * from. */
static int32_t le_head_move(le_engine* e, le_track* t, double rate,
                            double* at_out) {
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  const double cur = le_head_index(&t->head, pos, len);
  /* An integral rate lands on a whole sample (H1): Normal after 1/2x on an
   * odd song frame would otherwise keep a half-sample origin for good, every
   * read a two-tap average and the print never re-engaging. The old head
   * keeps reading `cur`; the window absorbs the half sample. Inside a
   * window still mixing (L-D1) the new head continues from `cur` exactly,
   * so the carried blend stays continuous, and lands on the whole sample
   * once that window ends, through a window of its own (le_head_land). */
  const int integral = rate == (double)(int64_t)rate && len > 0;
  const int carried = t->turn_left > 0;
  t->land_whole = integral && carried;
  const double at = integral && !carried
                        ? le_head_wrap((double)(int64_t)(cur + 0.5), len)
                        : cur;
  const int32_t turn = le_turn_begin(e, t, len);
  t->head.rate = rate;
  t->head.origin = le_head_origin(&t->head, at, pos, len);
  le_track_disengage_prints(t);
  store_i32(&t->a_head_rate_milli, (int32_t)(rate * 1000.0));
  *at_out = at;
  return turn;
}

static void le_head_set_rate(le_engine* e, le_track* t, double rate,
                             uint64_t frame) {
  double at;
  const int32_t turn = le_head_move(e, t, rate, &at);
  le_speed_log(e, t, frame, at, turn);
  le_perf_head_jumped(e, t, frame);
}

/* The deferred whole-sample landing (L-D1): a track whose integral-rate
 * step landed inside a window lands once that window has ended, at the top
 * of a block, through le_head_set_rate's own equal-gain window. */
static void le_head_land(le_engine* e, uint64_t frame) {
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (!t->land_whole || t->turn_left > 0) continue;
    t->land_whole = 0;
    if (t->head.rate == (double)(int64_t)t->head.rate &&
        t->head.origin != (double)(int64_t)t->head.origin) {
      le_head_set_rate(e, t, t->head.rate, frame);
    }
  }
}

/* A Follow setting change (#1179 Part 4a): a track whose span changes reads
 * on from the index it was reading, mixed over the turn window like a Speed
 * step, and the span is logged. A track whose span did not move (no retime
 * since its take) only takes the setting. */
static void le_head_refollow(le_engine* e, le_track* t, uint64_t frame) {
  if (load_i32(&t->a_state) == LE_TRACK_EMPTY) return;
  const int32_t len = load_i32(&t->lanes[0].a_len);
  const int32_t play = le_track_play_len(e, t);
  const int32_t logged = play == len ? 0 : play;
  const double rate = le_track_rate(e, t);
  if (rate == t->head.rate && logged == t->log_play_len) return;
  t->once_lag = 0.0; /* at another rate it has no fixed distance */
  double at;
  const int32_t turn = le_head_move(e, t, rate, &at);
  le_span_log(e, t, frame, logged, at, turn);
  le_perf_head_jumped(e, t, frame);
}

/* Whether a song-tempo change retimes the recorded tracks now (#1179 Part
 * 4a): a shared clock with a beat grid, a track with content that follows,
 * and nothing capturing, armed, launching or counting in (Speed's rule). */
static int le_tempo_follow_open(le_engine* e) {
  if (e->clock.length <= 0 || load_i32(&e->a_loop_beats) <= 0) return 0;
  int follower = 0;
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) != LE_TRACK_EMPTY && le_track_follows(e, t)) {
      follower = 1;
    }
  }
  return follower && le_tempo_change_safe(e);
}

/* After the shared clock moved within its lap: the beat it is in has already
 * begun, so it is shown without a click; the next beat clicks on time. */
static void le_grid_beat_settle(le_engine* e) {
  const int32_t pos = e->clock.position;
  if (pos <= 0 || e->grid_total_beats <= 0) return;
  const int32_t beat =
      le_grid_beat_at(pos - 1, e->clock.length, e->grid_total_beats);
  const int32_t num = load_i32(&e->a_ts_num);
  e->grid_prev_beat = beat;
  store_i32(&e->a_current_beat, num > 0 ? beat % num : 0);
}

/* Retimes the shared clock to `bpm` (#1179 Part 4a, plan 4.2). The new
 * length is the recorded one scaled by recorded / new tempo — exactly the
 * recorded length again at the recorded tempo — rounded up to a whole number
 * of the largest active Sync division so every slice stays exact. The
 * position keeps its phase; laps, bars and beats keep their counts, so the
 * click lands on the new beats. A following track keeps its origin: its
 * index stays locked to the clock and reads at speed * len / span. A track
 * that keeps its recorded speed re-origins so it reads on continuously at
 * its own lap. A window still mixing keeps mixing, its old head re-origined
 * at the new position.
 * `at` is the lap fraction the clock goes on from: under 0 the phase it has,
 * else where an external clock says the loop is (#1228 Part 3b). A track on
 * the clock then moves there through its turn window (the caller waits for
 * open windows: a jump under one would sound); one that keeps its recorded
 * speed, or plays Once, reads on from where it was. Returns 0
 * (nothing changes) when the length would leave 1..max_loop_frames. */
static int le_tempo_retime(le_engine* e, float bpm, int32_t source, double at,
                           uint64_t frame) {
  const int32_t from = e->clock.length;
  const int32_t to =
      le_retime_length(e, &bpm, e->rec_bpm, e->rec_master_len, from);
  if (to == 0) return 0;
  store_f32(&e->a_tempo_bpm_bits, bpm);
  store_i32(&e->a_tempo_source, source);
  const int placed = at >= 0.0;
  /* Moved at the same length, a track on the clock goes with it whether or
   * not it follows the tempo: no tempo changed for it to keep. */
  uint32_t on_clock = 0;
  if (to == from && !placed) return 1;
  double idx[LE_MAX_TRACKS], prev[LE_MAX_TRACKS];
  double home[LE_MAX_TRACKS]; /* the origin of a take's place on the clock */
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    int32_t len;
    const int64_t pos = le_track_song_position(e, t, &len);
    idx[c] = le_head_index(&t->head, pos, len);
    home[c] = le_head_origin(&t->head, idx[c] + t->once_lag, pos, len);
    prev[c] = le_head_index(&t->prev_head, pos, len);
    if (len > 0 && t->span_clock == 0) le_span_set(t, from);
    if (le_track_follows(e, t) || (placed && to == from &&
                                   t->span_clock == from)) {
      on_clock |= 1u << c;
    }
  }
  /* The phase carries its fraction from one retime to the next (4a L1). */
  const double frac = e->retime_len == from ? e->retime_frac : 0.0;
  const double scaled = placed ? at * (double)to
                               : ((double)e->clock.position + frac) *
                                     (double)to / (double)from;
  e->clock.position = (int32_t)scaled;
  if (e->clock.position >= to) e->clock.position = to - 1;
  e->retime_frac = scaled - (double)e->clock.position;
  e->retime_len = to;
  e->clock.length = to;
  store_i32(&e->a_master_len, to);
  store_i32(&e->a_master_pos, e->clock.position);
  if (placed) le_grid_beat_settle(e);
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    int32_t len;
    const int64_t pos = le_track_song_position(e, t, &len);
    if (len <= 0 || load_i32(&t->a_state) == LE_TRACK_EMPTY) continue;
    const int moved = placed && load_i32(&t->a_state) == LE_TRACK_PLAYING;
    int32_t turn = 0;
    if (t->turn_left > 0) {
      t->prev_head.origin = le_head_origin(&t->prev_head, prev[c], pos, len);
      turn = t->turn_frames;
    }
    const int on = (on_clock >> c) & 1u;
    if (moved && load_i32(&t->a_one_shot) && on) {
      /* A Once take was launched, not placed: moving it could step over its
       * end, so only its rate changes. How far that leaves it from its
       * place is kept for when Once is turned off. */
      t->head.origin = le_head_origin(&t->head, idx[c], pos, len);
      le_head_refollow(e, t, frame);
      const le_read_head place = {t->head.reversed, home[c], t->head.rate};
      t->once_lag = le_head_wrap(le_head_index(&place, pos, len) -
                                     le_head_index(&t->head, pos, len),
                                 len);
      continue;
    }
    if (t->turn_left <= 0 && on &&
        (moved || le_track_rate(e, t) != t->head.rate)) {
      /* The new rate's locked index sits up to a sample from where the old
       * head was reading (the position is whole frames): the old head
       * reads on from its own index through the turn window (4a L1). */
      turn = le_turn_begin(e, t, len);
      if (turn > 0) {
        t->prev_head.origin = le_head_origin(&t->prev_head, idx[c], pos, len);
      }
    }
    if (on) {
      if (moved && le_track_rate(e, t) == t->head.rate) {
        /* The rate stands, but the index moved: logged all the same. */
        le_span_log(e, t, frame, t->log_play_len,
                    le_head_index(&t->head, pos, len), turn);
        le_perf_head_jumped(e, t, frame);
      }
      le_head_follow(e, t, frame, turn);
    } else {
      t->head.origin = le_head_origin(&t->head, idx[c], pos, len);
      if (!le_head_is_identity(&t->head)) le_track_disengage_prints(t);
    }
  }
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_RETIME,
      .retime_log = {bpm, to, e->clock.position,
                     load_i32(&e->a_loop_bars)}});
  return 1;
}

/* Follow Play/Stop (engine_clock_transport.inc). */
static int le_clock_press_releases(const le_engine* e, const le_command* cmd);
static void le_clock_arm(le_engine* e, int32_t ch, uint64_t frame);
static void le_clock_hold_release(le_engine* e, uint64_t frame);
static void le_clock_transport_reset(le_engine* e, uint64_t frame);

static void apply_command(le_engine* e, const le_command* cmd, uint64_t frame) {
  if (e->clock_resume != 0u && le_clock_press_releases(e, cmd)) {
    le_clock_hold_release(e, frame);
  }
  apply_command_image(e, cmd, frame, 0);
}

/* SET_MIX's effect without its revision publication: routing (refusing the
 * whole batch, as le_apply_routing does), then gains, lane and image mixes,
 * monitors, trims, solos and outputs. Shared with the Bounce install (#1202),
 * whose own receipt is the confirmation. Returns 0 when routing refused. */
static int le_apply_mix(le_engine* e, const le_mix_settings* mix,
                        uint64_t frame) {
  if (!le_apply_routing(e, mix, frame)) return 0;
  for (int ch = 0; ch < e->track_count; ++ch) {
    if (!(mix->track_gain_mask & (1u << ch))) continue;
    store_f32(&e->tracks[ch].a_gain_bits, mix->track_gain[ch]);
    le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_VOLUME,
        .arg_i = ch, .arg_f = mix->track_gain[ch]});
  }
  /* Emit only applied primitive facts; events.log's 16-byte payload must
   * never receive the much larger in-process batch arm. */
  for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES; ++i) {
    const uint64_t bit = UINT64_C(1) << i;
    if (!((mix->lane_mask | mix->image_mask) & bit)) continue;
    const int ch = i / LE_MAX_LANES, l = i % LE_MAX_LANES;
    le_lane* ln = &e->tracks[ch].lanes[l];
    if (mix->lane_mask & bit) {
      ln->live_level = mix->lane_gain[i];
      ln->live_pan = mix->lane_pan[i];
    }
    if (mix->image_mask & bit) {
      ln->image_gain = mix->image_gain[i];
      ln->image_pan = mix->image_pan[i];
    }
    le_publish_lane_mix(e, ch, l, frame, 1, 1);
  }
  for (int i = 0; i < LE_MAX_SOURCES; ++i) {
    if (mix->monitor_mask & (UINT64_C(1) << i)) {
      le_command c = {.code = LE_CMD_SET_MONITOR_INPUT_VOLUME,
                      .arg_i = i, .arg_f = mix->monitor_gain[i]};
      apply_command(e, &c, frame);
      c = (le_command){.code = LE_CMD_SET_MONITOR_INPUT_PAN,
                       .lanef = {i, 0, mix->monitor_pan[i]}};
      apply_command(e, &c, frame);
    }
    /* Trim is a device channel's (#1197: instrument sources have none). */
    if (i < LE_MAX_CHANNELS && (mix->trim_mask & (1u << i))) {
      store_f32(&e->a_in_trim_bits[i], mix->input_trim[i]);
    }
  }
  for (int i = 0; i < e->track_count; ++i) {
    if (!(mix->solo_mask & (1u << i))) continue;
    const le_command c = {.code = LE_CMD_SET_TRACK_SOLO, .arg_i = i,
                          .arg_f = (mix->solo_values & (1u << i)) ? 1.0f : 0.0f};
    apply_command(e, &c, frame);
  }
  for (int i = 0; i < LE_MAX_OUTPUT_BUSES; ++i) {
    if (!(mix->output_mask & (1u << i))) continue;
    le_command c = {.code = LE_CMD_SET_OUTPUT_LEVEL,
                     .lanef = {i, 0, mix->output_level[i]}};
    apply_command(e, &c, frame);
    c = (le_command){.code = LE_CMD_SET_OUTPUT_MUTE,
                      .lanef = {i, 0, (mix->output_muted & (1u << i)) != 0}};
    apply_command(e, &c, frame);
    c = (le_command){.code = LE_CMD_SET_OUTPUT_MONO,
                      .lanef = {i, 0, (mix->output_mono & (1u << i)) != 0}};
    apply_command(e, &c, frame);
    c = (le_command){.code = LE_CMD_SET_OUTPUT_BALANCE,
                      .lanef = {i, 0, mix->output_balance[i]}};
    apply_command(e, &c, frame);
  }
  return 1;
}
/* LE_CMD_BOUNCE / LE_CMD_BOUNCE_RECOVER (#1202): installs the bundle's target
 * on its track in this one drain. It first records the track as it is into
 * b->prev (the history entry control files), then applies the topology and
 * chains, the image, length and clock, state, mutes, Fade and direction —
 * and, for a bounce or its redo, the destination reset (unity gain and lane
 * levels, centred lane pans, image pans -1/+1 on the stereo pair). Either
 * side plays at its ratio to the song as it is now (SEG-212): a render made
 * before a tempo change and a take from another tempo stay in time. Refused
 * whole (LE_ERR_NOT_READY, nothing written) when the track is capturing or a
 * routing change would be blocked; control's admission makes that
 * unreachable, and the refusal is the fail-safe. */
/* Whether the callback must refuse a Bounce install on [t] right now. */
static int le_bounce_blocked(le_engine* e, le_track* t) {
  const int32_t st = load_i32(&t->a_state);
  return st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
         t->pending_record || t->seam_capture || t->xfade_capture ||
         t->od_gain != 0.0f || load_i32(&t->a_layer_in_flight) ||
         e->launch_action[t - e->tracks] != 0;
}

/* The rig's loop becomes `master` frames with [b]'s target; `reclocks` when
 * that replaces a running loop. */
static void le_bounce_set_loop(le_engine* e, const le_bounce_bundle* b,
                               int32_t master, int reclocks, uint64_t frame) {
  const le_hist_entry* g = &b->target;
  /* The rig keeps running at the same song position: only the master
   * length changes, and the iteration count carries on. */
  /* Frames since the top of the iteration the target's segment 0
   * starts at: the render's frame 0 for a bounce. */
  int64_t elapsed = 0;
  if (e->clock.length > 0 && b->op == LE_BOUNCE_APPLY) {
    elapsed = ((int64_t)e->loop_iteration - (int64_t)g->start_iter) *
                  e->clock.length +
              e->clock.position;
    if (elapsed < 0) elapsed = e->clock.position;
  } else if (e->clock.length > 0) {
    /* Undo or Redo across a re-clock: the iterations since the entry
     * was filed were counted at another master length, so they do not
     * convert. The position in the current loop does: the restored
     * master carries on from it (review L1 of Part 4a). */
    elapsed = e->clock.position;
  }
  le_plog_push(e, frame,
               (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED,
                            .lock_log = {master,
                                         (int32_t)(elapsed % master)}});
  le_back_laps_move(e, e->clock.length, master);
  le_loop_clock_set_length(&e->clock, master);
  e->clock.position = (int32_t)(elapsed % master);
  store_i32(&e->a_master_len, master);
  sync_grid_to_loop(e, master);
  /* The recorded reference moves with the loop: to the one the restored
   * side was filed under while the loop is a retime of it, else to this
   * loop at the tempo in force. */
  if (reclocks && g->rec_len > 0 && g->rec_len != master) {
    le_tempo_refer(e, g->rec_bpm, g->rec_len);
  } else {
    le_tempo_latch(e);
  }
}

/* Whether a listener hears [t]: playing, not silenced by another track's
 * solo, with a lane that is not muted. The pedal's Stop mutes the tracks and
 * leaves them playing, so the state alone would start a Bounce into a silent
 * rig. */
static int le_bounce_heard(le_engine* e, le_track* t) {
  if (load_i32(&t->a_state) != LE_TRACK_PLAYING) return 0;
  if (!load_i32(&t->a_solo)) {
    for (int32_t c = 0; c < e->track_count; ++c) {
      if (load_i32(&e->tracks[c].a_solo)) return 0;
    }
  }
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    if (!load_i32(&t->lanes[l].a_muted)) return 1;
  }
  return 0;
}

/* One take hands over to another in this drain. On the shared clock the
 * material carries on, so [t]'s gains stand at their gates instead of fading
 * and there is no dip. In Free and Song a take starts from its own top, so it
 * fades in from silence. */
static void le_bounce_gates_settle(le_engine* e, le_track* t) {
  const int32_t ch = (int32_t)(t - e->tracks);
  e->trk_play_gain[ch] =
      load_i32(&t->a_state) == LE_TRACK_PLAYING && e->clock.length > 0 ? 1.0f
                                                                       : 0.0f;
  e->trk_tail_gain[ch] = 0.0f; /* it would read the outgoing take's place */
  e->trk_gate_stale[ch] = 1;
}

/* Sets [t]'s mutes to `mask`, for the listener and the log. All of them are
 * ordinary from here, also one Stop made that stays (le_track::stop_muted). */
static void le_bounce_set_mutes(le_engine* e, le_track* t, uint32_t mask,
                                uint64_t frame) {
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    const int32_t muted = (mask >> l) & 1u;
    t->lanes[l].pending_mute = 0;
    t->stop_muted &= ~(1u << l);
    if (load_i32(&t->lanes[l].a_muted) == muted) continue;
    le_lane_store_muted(t, l, muted);
    le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_MUTE,
                                       .lanef = {(int32_t)(t - e->tracks), l,
                                                 (float)muted}});
  }
}

static void le_bounce_set_solo(le_engine* e, int32_t ch, int on,
                               uint64_t frame) {
  if (load_i32(&e->tracks[ch].a_solo) == (on != 0)) return;
  le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_TRACK_SOLO,
                                     .arg_i = ch, .arg_f = on ? 1.0f : 0.0f});
  store_i32(&e->tracks[ch].a_solo, on != 0);
}

/* The Fade amount, direction and place a filed side comes back with. */
static void le_bounce_set_transforms(le_engine* e, le_track* t,
                                     const le_hist_entry* g, uint64_t frame) {
  /* In Free and Song the take starts from its own top: origin 0, where a
   * reversed lap starts at len - 1 (engine_read_head.h). */
  if (e->clock.length > 0) t->head.origin = g->head_origin;
  if (g->transpose_st != 0) {
    /* As LE_CMD_TRANSPOSE: the sounding pitch follows with its render. */
    t->transpose_st = g->transpose_st;
    store_i32(&t->a_transpose_st, g->transpose_st);
  }
  if (g->reversed) {
    t->head.reversed = 1;
    le_track_disengage_prints(t);
    store_i32(&t->a_reversed, 1);
    le_reverse_log(e, t, frame, (int32_t)le_track_read_index(e, t), 0);
  }
  le_head_follow(e, t, frame, 0); /* its span's rate */
  if (t->head.origin != 0.0) {
    le_track_disengage_prints(t);
    le_span_log(e, t, frame, t->log_play_len, le_track_read_index(e, t), 0);
  }
  e->wait[t - e->tracks].fade_kept = e->wait[t - e->tracks].fading = 0;
  t->fade = (le_fade){g->fade_amount, g->fade_amount, 0};
  t->fade_sample = g->fade_amount;
  if (t->fade_generation != UINT64_MAX) ++t->fade_generation;
  le_fade_log(e, (int32_t)(t - e->tracks), frame);
}

/* Clear sources: what brings the source [t] back, read before anything moves
 * (le_build_restore_point's point, complete at once). */
static le_hist_entry le_bounce_source_entry(le_engine* e, le_track* t,
                                            uint32_t group_id) {
  le_hist_entry m = {LE_HIST_CLEAR, load_i32(&t->lanes[0].a_live)};
  m.len = load_i32(&t->lanes[0].a_len);
  m.span = le_track_lap(e, t);
  m.state = load_i32(&t->a_state);
  m.anchor = le_track_anchor(t);
  m.fade_amount = le_fade_own(e, t);
  m.fade_ready = 1;
  m.reversed = t->head.reversed;
  m.head_origin = t->head.origin;
  m.transpose_st = t->transpose_st;
  m.group_id = group_id;
  m.bounce_flags = LE_BOUNCE_SOURCE;
  if (load_i32(&t->a_solo)) m.bounce_flags |= LE_BOUNCE_SOLOED;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (load_i32(&t->lanes[l].a_muted)) m.muted_mask |= 1u << l;
  }
  return m;
}

/* Clears [b]'s sources, once the destination holds content: the Clear that
 * empties the rig would drop its loop. `from` is the loop before the install. */
static void le_bounce_clear_sources(le_engine* e, le_bounce_bundle* b,
                                    int32_t from, uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (!(b->target.members & (1u << c))) continue;
    le_track* t = &e->tracks[c];
    if (b->target.bounce_flags & LE_BOUNCE_WRAP) {
      /* The result's first lap carries these tails (plan 5.3, H3). */
      for (int32_t l = 0; l < le_lanes_active(t); ++l) {
        le_fx_state_clear_tails(&t->lanes[l].fx, t->lanes[l].a_fx_type,
                                e->fx_delay_frames);
      }
      le_fx_state_clear_tails(&t->bus.fx, t->bus.a_fx_type,
                              e->fx_delay_frames);
      le_plog_push(e, frame, (le_command){.code = LE_PLOG_TRACK_TAILS_CUT,
                                         .arg_i = c});
    }
    le_plog_push(e, frame, (le_command){.code = LE_CMD_CLEAR, .arg_i = c});
    handle_clear(e, c, 0, frame);
    /* An empty soloed track would silence the result. */
    le_bounce_set_solo(e, c, 0, frame);
    /* Its lap as it was before the install moved the loop, in the loop the
     * rig has now (a_back_lap). */
    store_i32(&t->a_back_lap,
              le_lap_move(b->member[c].span, from, e->clock.length));
  }
}

/* Brings [b]'s cleared sources back as LE_CMD_RESTORE_CLEAR does, each with
 * its mutes and direction. `held`: nothing played before this drain.
 * `exact_laps`: the rig is back on the very loop they were cleared on. */
static void le_bounce_restore_sources(le_engine* e, le_bounce_bundle* b,
                                      int held, int exact_laps,
                                      uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (!(b->target.members & (1u << c))) continue;
    const le_hist_entry* m = &b->member[c];
    le_track* t = &e->tracks[c];
    le_dub_drop_armed(t); /* control reclaims them when it files the result */
    if (exact_laps) store_i32(&t->a_back_lap, m->span);
    le_restore_track_clock(e, t, m->len, m->span, frame);
    le_track_publish_live(t, m->slot, 1);
    le_track_set_len(t, m->len);
    le_track_anchor_set(t, m->anchor);
    le_bounce_set_transforms(e, t, m, frame);
    if (held) le_track_park_head_logged(e, t, frame);
    le_bounce_set_mutes(e, t, m->muted_mask, frame);
    le_bounce_set_solo(e, c, m->bounce_flags & LE_BOUNCE_SOLOED, frame);
    store_i32(&t->a_state, le_handoff_restore_state(e, c, m->state));
    reset_track_viz(e, c);
    le_plog_push(e, frame, (le_command){.code = LE_PLOG_UNDO, .arg_i = c});
    atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
  }
}

/* Whether the callback must refuse [b] right now: the destination or one of
 * its sources is being written, or is not as admission found it. */
static int le_bounce_refused(le_engine* e, const le_bounce_bundle* b) {
  if (le_bounce_blocked(e, &e->tracks[b->channel])) return 1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (!(b->target.members & (1u << c))) {
      /* A take made while it waited keeps the loop it was made on. */
      if (b->reclock_to > 0 && c != b->channel &&
          load_i32(&e->tracks[c].a_state) != LE_TRACK_EMPTY) {
        return 1;
      }
      continue;
    }
    le_track* t = &e->tracks[c];
    const int empty = load_i32(&t->a_state) == LE_TRACK_EMPTY;
    if (le_bounce_blocked(e, t) || empty != (b->op == LE_BOUNCE_UNDO)) return 1;
  }
  return 0;
}

/* ---- an import's part of the install (SEG-225) ---- */

/* Whether every track but [ch] is empty and none is about to record. */
static int le_rig_idle_beside(le_engine* e, int32_t ch) {
  if (e->count_in_total > 0) return 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_track* t = &e->tracks[c];
    if (c != ch && (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
                    t->pending_record || e->launch_action[c] != 0)) {
      return 0;
    }
  }
  return 1;
}

/* Whether the callback must refuse the import [b]: its track or the loop is not
 * as admission found it. */
static int le_import_refused(le_engine* e, const le_bounce_bundle* b) {
  if (load_i32(&e->tracks[b->channel].a_state) != LE_TRACK_EMPTY) return 1;
  if (b->plan.defines || b->plan.bars > 0) {
    return !le_rig_idle_beside(e, b->channel);
  }
  return e->clock.length != b->plan.loop;
}

/* An import that defines the loop retires one that an Undo to empty kept, with
 * its derived tempo, as the Clear before a fresh first recording does. */
static void le_import_retire_loop(le_engine* e) {
  if (e->clock.length <= 0) return;
  le_shared_clock_reset(e);
  e->loop_iteration = 0;
  store_i32(&e->a_master_len, 0);
  store_i32(&e->a_master_pos, 0);
  le_set_loop_grid(e, 0);
  store_i32(&e->a_current_beat, 0);
  e->grid_prev_beat = -1;
  le_forget_derived_tempo(e);
}

/* The tempo that makes the import of [len] frames [bars] bars, derived like a
 * first recording's, so a Clear of the rig forgets it. An external clock's
 * tempo stays its own: it moves a little on every beat, and here it takes the
 * loop's exact length, so that whole laps are whole bars of the clock. */
static void le_import_set_tempo(le_engine* e, int32_t len, int32_t bars) {
  if (e->clock.length > 0) {
    if (le_grid_reinterpret_bars(e, bars)) le_analysis_settle(e);
    if (e->clock_source >= 0) {
      store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_EXTERNAL);
    }
    return;
  }
  if (e->clock_source >= 0) return;
  const float bpm = le_grid_bars_bpm(e, len, bars); /* Free, Song: no grid */
  if (bpm <= 0.0f) return;
  store_f32(&e->a_tempo_bpm_bits, bpm);
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_DERIVED);
}

/* The import [g] left the rig empty and took its tempo along: the one the
 * player had set is in force again. */
static void le_import_give_tempo(le_engine* e, const le_hist_entry* g) {
  if (g->set_bpm <= 0.0f ||
      load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_NONE) {
    return;
  }
  store_f32(&e->a_tempo_bpm_bits, g->set_bpm);
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_MANUAL);
}

/* The import [g] comes back to an empty rig: its own tempo replaces the one
 * le_import_give_tempo gave back, unless the player has set another since. */
static void le_import_take_tempo(le_engine* e, const le_hist_entry* g) {
  if (e->cleared_bpm > 0.0f && g->set_bpm > 0.0f &&
      load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_MANUAL &&
      load_f32(&e->a_tempo_bpm_bits) == g->set_bpm) {
    store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_NONE);
  }
}

/* The import [g] comes back to set a loop of [len] frames under an external
 * clock, whose tempo has moved since: the loop has its own again, and the
 * clock's lock retimes it from there. */
static void le_import_return_tempo(le_engine* e, const le_hist_entry* g,
                                   int32_t len) {
  if (e->clock_source < 0 || g->rec_bpm <= 0.0f || g->rec_len <= 0) return;
  store_f32(&e->a_tempo_bpm_bits,
            (float)((double)g->rec_bpm * g->rec_len / len));
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_EXTERNAL);
}

static int32_t le_bounce_install(le_engine* e, le_bounce_bundle* b,
                                 uint64_t frame) {
  const int32_t ch = b->channel;
  if (!valid_channel(e, ch)) return LE_ERR_INVALID;
  le_track* t = &e->tracks[ch];
  const int32_t st = load_i32(&t->a_state);
  if (le_bounce_refused(e, b)) return LE_ERR_NOT_READY;
  const int import = (b->target.bounce_flags & LE_BOUNCE_IMPORT) != 0;
  if (import && b->op == LE_BOUNCE_APPLY && le_import_refused(e, b)) {
    return LE_ERR_NOT_READY;
  }
  /* Where the target sits in the song, measured against the takes as they
   * are before anything moves. */
  const int32_t lap = b->plan.defines ? 0 : le_bounce_target_lap(e, b);
  const int32_t reclock = le_bounce_master(e, b);
  if (reclock > e->max_loop_frames ||
      le_bounce_return_loop(e, b) > e->max_loop_frames) {
    return LE_ERR_NOT_READY;
  }
  /* The other side, recorded before anything moves. */
  le_hist_entry prev = {LE_HIST_BOUNCE, load_i32(&t->lanes[0].a_live)};
  prev.len = st == LE_TRACK_EMPTY ? 0 : load_i32(&t->lanes[0].a_len);
  prev.state = b->parked ? b->parked_state : st;
  prev.divisor = load_i32(&t->a_sync_divisor);
  prev.reversed = t->head.reversed;
  prev.start_iter = t->start_iter;
  prev.fade_amount = le_fade_own(e, t);
  prev.master_len = b->reclock_to > 0 ? e->clock.length : 0;
  prev.group_id = b->target.group_id;
  prev.members = b->target.members;
  prev.bounce_flags = (uint16_t)(
      (b->target.bounce_flags & ~LE_BOUNCE_SOLOED) |
      (load_i32(&t->a_solo) ? LE_BOUNCE_SOLOED : 0u));
  prev.head_origin = t->head.origin;
  prev.transpose_st = t->transpose_st;
  prev.lap = le_track_lap(e, t);
  prev.rec_len = e->rec_master_len;
  prev.rec_bpm = e->rec_bpm;
  prev.set_bpm = b->target.set_bpm;
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    if (load_i32(&t->lanes[l].a_muted)) prev.muted_mask |= 1u << l;
  }
  if (b->has_mix && !le_apply_mix(e, &b->mix, frame)) return LE_ERR_NOT_READY;
  le_fx_recipe_apply(e, b->lane_fx, frame);
  le_fx_recipe_apply(e, b->track_fx, frame);
  if (import && b->op == LE_BOUNCE_APPLY) {
    if (b->plan.defines) le_import_retire_loop(e);
    const int32_t source = load_i32(&e->a_tempo_source);
    if (b->plan.bars > 0 && (source == LE_TEMPO_SOURCE_MANUAL ||
                               source == LE_TEMPO_SOURCE_TAPPED)) {
      prev.set_bpm = load_f32(&e->a_tempo_bpm_bits);
    }
  }
  b->prev = prev;

  const le_hist_entry* g = &b->target;
  /* Clear sources: the sources go with the result and come back without it.
   * `sounding`: what this drain takes away is heard, so what it puts in its
   * place carries on from it. */
  const int32_t loop_was = e->clock.length;
  const int clears = (g->bounce_flags & LE_BOUNCE_CLEARS) != 0;
  /* A Redo whose group has ended has no source to take over from: it comes
   * back in the state it was filed in. */
  const int takes =
      clears && b->op != LE_BOUNCE_UNDO &&
      (g->members != 0 || (g->bounce_flags & LE_BOUNCE_DEST_SOURCE));
  const int gives = clears && b->op == LE_BOUNCE_UNDO;
  const int held = le_transport_held(e);
  const int exact_laps = reclock > 0 && loop_was == g->over_clock &&
                         reclock == b->reclock_to;
  const int was_heard = le_bounce_heard(e, t);
  int sounding = gives && was_heard;
  int soloed = load_i32(&t->a_solo);
  if (takes) {
    sounding = (g->bounce_flags & LE_BOUNCE_DEST_SOURCE) && was_heard;
    for (int32_t c = 0; c < e->track_count; ++c) {
      if (!(g->members & (1u << c))) continue;
      b->member[c] = le_bounce_source_entry(e, &e->tracks[c], g->group_id);
      sounding |= le_bounce_heard(e, &e->tracks[c]);
      soloed |= load_i32(&e->tracks[c].a_solo);
    }
  } else if (clears) {
    soloed = (g->bounce_flags & LE_BOUNCE_SOLOED) != 0;
  }
  /* A soloed source passes its solo on, so the result is heard as it was. */
  if (clears) le_bounce_set_solo(e, ch, soloed, frame);
  if (g->state == LE_TRACK_EMPTY) {
    /* Back to an empty track: the Clear body (transport, Fade, direction,
     * clocks, mutes, and the master when the rig is now empty), then its own
     * live slot again. An Undo may now bring back the take cleared before the
     * Bounce, at its ratio to the Bounce's result (a Clear of that result has
     * overwritten a_back_lap since), and a Redo the result itself. Free and
     * Song have no lap for a live take, so a_bounce_lap stands in. */
    const int32_t now =
        prev.lap > 0 ? prev.lap : load_i32(&e->a_bounce_lap[ch]);
    const int32_t back = now > 0 && g->lap > 0 && g->over_lap > 0
                             ? le_scaled_frames(g->lap, now, g->over_lap)
                             : load_i32(&t->a_back_lap);
    if (gives) {
      /* The sources come back before the result goes, so the rig is never
       * empty and keeps its loop. The result no longer sounds: Song and Band
       * would hold a section back beside it. */
      store_i32(&t->a_state, LE_TRACK_STOPPED);
      if (reclock > 0) le_bounce_set_loop(e, b, reclock, 1, frame);
      le_bounce_restore_sources(e, b, held, exact_laps, frame);
    }
    const int32_t loop = e->clock.length;
    handle_clear(e, ch, 0, frame);
    le_import_give_tempo(e, g);
    store_i32(&t->a_back_lap, gives ? le_lap_move(back, loop_was, loop) : back);
    store_i32(&e->a_bounce_lap[ch],
              gives ? le_lap_move(now, loop_was, loop) : now);
    b->prev.lap = now;
    le_dub_drop_armed(t); /* control reclaims them when it files the result */
    if (g->slot >= 0) le_track_publish_live(t, g->slot, 1);
    for (int32_t c = 0; sounding && c < e->track_count; ++c) {
      if (g->members & (1u << c)) le_bounce_gates_settle(e, &e->tracks[c]);
    }
    return LE_OK;
  }
  /* The armed overdub shadows are sized for the old length: dropped here,
   * reclaimed by the control side when it files the result. */
  le_dub_drop_armed(t);
  le_transform_reset(e, t, frame); /* provenance first: the image is named
                                    * by the staged id at its first mix */
  le_reset_track_playback(t);
  le_track_publish_live(t, g->slot, 1);
  le_track_set_len(t, g->len);
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (import && b->op == LE_BOUNCE_REDO && e->clock.length == 0 &&
      le_rig_idle_beside(e, ch)) {
    le_import_take_tempo(e, g);
  }
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) {
    le_loop_clock_set_length(&t->free_clock, g->len);
    t->free_iteration = 0;
    store_i32(&t->a_multiple, 1);
    store_i32(&t->a_sync_divisor, 0);
    if (import && b->op == LE_BOUNCE_REDO && le_rig_idle_beside(e, ch)) {
      le_cleared_tempo_return(e);
    }
  } else {
    const int32_t back = le_bounce_return_loop(e, b);
    const int32_t master = back > 0      ? back
                           : reclock > 0 ? reclock
                           : e->clock.length > 0 ? 0 : g->len;
    if (back > 0) {
      if (import) le_import_return_tempo(e, g, back);
      /* Redo into an empty rig: the result sets the loop again, as a cleared
       * take does (SEG-211). */
      le_shared_clock_return(e, &e->a_bounce_lap[ch], lap, frame);
    } else if (master > 0) {
      le_bounce_set_loop(e, b, master, reclock > 0, frame);
    }
    const int32_t clock = e->clock.length;
    le_span_set(t, lap == clock ? 0 : lap);
    le_restore_multiple_or_divisor(t, lap > 0 ? lap : clock, g->len);
    t->start_iter = master > 0 ? e->loop_iteration : g->start_iter;
    /* On the same clock the side keeps its anchor, from lap 0 (#854): a
     * Stop-all since it was filed restarted the lap count below it. */
    if (master == 0) le_track_anchor_rebase(t);
  }
  if (b->plan.bars > 0) le_import_set_tempo(e, g->len, b->plan.bars);
  le_bounce_set_transforms(e, t, g, frame);
  /* From the top, like every take a held rig brings back. */
  if (held && b->op != LE_BOUNCE_APPLY) {
    le_track_park_head_logged(e, t, frame);
  }
  b->prev.over_lap = le_track_lap(e, t);
  if (st == LE_TRACK_EMPTY) {
    b->prev.lap = load_i32(&t->a_back_lap);
    if (b->prev.over_lap <= 0) b->prev.over_lap = load_i32(&e->a_dormant_len);
    store_i32(&e->a_bounce_lap[ch], b->prev.over_lap);
  }
  b->prev.over_clock = e->clock.length;
  le_bounce_set_mutes(e, t, g->muted_mask, frame);
  if (b->op != LE_BOUNCE_UNDO) {
    /* The destination reset: the result already carries its sources'
     * levels and pans, so nothing applies them twice. An import has none, and
     * plays at the track's own. */
    if (!import) {
      store_f32(&t->a_gain_bits, 1.0f);
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_VOLUME,
                                         .arg_i = ch, .arg_f = 1.0f});
    }
    const int32_t lanes = le_lanes_active(t);
    for (int32_t l = 0; l < lanes; ++l) {
      le_lane* ln = &t->lanes[l];
      if (!import) {
        ln->live_level = 1.0f;
        ln->live_pan = 0.0f;
      }
      ln->image_gain = 1.0f;
      if (l < 2) ln->image_pan = l == 0 ? -1.0f : 1.0f;
      le_publish_lane_mix(e, ch, l, frame, 1, 1);
    }
  }
  /* A new result is a take of its own, made under the tempo in force; the
   * image an Undo or Redo brings back keeps its own answer (SEG-278). */
  if (b->op == LE_BOUNCE_APPLY) le_track_time_take(e, t);
  store_i32(&t->a_state, takes ? LE_TRACK_STOPPED : g->state);
  reset_track_viz(e, ch);
  e->trk_play_pos[ch] = le_track_read_index(e, t);
  le_primary_reconcile(e);
  if (takes) {
    le_bounce_clear_sources(e, b, loop_was, frame);
    if (sounding) {
      store_i32(&t->a_state, le_handoff_restore_state(e, ch, LE_TRACK_PLAYING));
    }
  } else if (gives) {
    le_bounce_restore_sources(e, b, held, exact_laps, frame);
    le_primary_reconcile(e);
    for (int32_t c = 0; sounding && c < e->track_count; ++c) {
      if (g->members & (1u << c)) le_bounce_gates_settle(e, &e->tracks[c]);
    }
  }
  /* A track that stops here has nothing left to fade out: its tail would read
   * the image that replaced the one it was fading. */
  if (sounding || (load_i32(&t->a_state) != LE_TRACK_PLAYING &&
                   (clears || !was_heard))) {
    le_bounce_gates_settle(e, t);
  }
  return LE_OK;
}

/* Whether a track other than [ch] plays. */
static int le_bounce_plays_beside(le_engine* e, int32_t ch) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c != ch && load_i32(&e->tracks[c].a_state) == LE_TRACK_PLAYING) {
      return 1;
    }
  }
  return 0;
}

/* Installs [b], unless it was withdrawn, and publishes its outcome to receipt
 * [slot]. */
static void le_bounce_finish(le_engine* e, le_bounce_bundle* b, int32_t slot,
                             uint64_t frame) {
  const int32_t result =
      load_i32(&b->a_withdrawn) ? LE_ERR_TRACKS_CHANGED
                                : le_bounce_install(e, b, frame);
  if (result != LE_OK && b->parked) {
    /* It stopped the destination to wait: a refusal changes no track. When
     * the player stopped everything else meanwhile, it stays stopped too. */
    le_track* t = &e->tracks[b->channel];
    if (load_i32(&t->a_state) == LE_TRACK_STOPPED &&
        (!b->parked_beside || le_bounce_plays_beside(e, b->channel))) {
      le_plog_push(e, frame,
                   (le_command){.code = LE_CMD_PLAY, .arg_i = b->channel});
      store_i32(&t->a_state,
                le_handoff_restore_state(e, b->channel, b->parked_state));
    }
  }
  atomic_store_explicit(&e->receipts[slot].result, result,
                        memory_order_release);
  /* One ack per command: an install of the empty side has run the Clear body
   * (handle_clear), which acknowledged it. */
  const int cleared = result == LE_OK && b->target.state == LE_TRACK_EMPTY;
  if (!cleared && valid_channel(e, b->channel)) {
    atomic_fetch_add_explicit(&e->tracks[b->channel].a_state_acks, 1,
                              memory_order_release);
  }
  /* A source's own Clear or restore acknowledged it. */
  for (int32_t c = 0; result != LE_OK && c < e->track_count; ++c) {
    if (!(b->target.members & (1u << c))) continue;
    atomic_fetch_add_explicit(&e->tracks[c].a_state_acks, 1,
                              memory_order_release);
  }
  /* Last: control frees the bundle once it reads this. */
  atomic_store_explicit(&b->a_result, result, memory_order_release);
}

/* Whether any chain on [t] can still be sounding a tail. */
static int le_track_has_chain(le_track* t) {
  if (load_i32(&t->bus.a_fx_count) > 0) return 1;
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    if (load_i32(&t->lanes[l].a_fx_count) > 0) return 1;
  }
  return 0;
}

/* A Bounce over a sounding destination with chains (review M1 of Part 4a):
 * replacing the chains in the same block would cut their Post tails dead,
 * which a Stop of the same track does not do. The callback stops the track
 * the way a Stop does instead — the dry ends, the tails drain on the old
 * chains — and holds the bundle until le_bounce_park_tick installs it.
 * Clear sources goes in at once where the destination is what plays, as its
 * Undo does: waiting would leave a gap in the music. Over a destination that
 * is no source it waits, and the sources play on until the result takes over.
 * Returns 1 when [b] was parked. */
static int le_bounce_park(le_engine* e, le_bounce_bundle* b, int32_t slot,
                          uint64_t frame) {
  if (!valid_channel(e, b->channel)) return 0;
  le_track* t = &e->tracks[b->channel];
  const int32_t st = load_i32(&t->a_state);
  if ((b->target.bounce_flags & LE_BOUNCE_CLEARS) &&
      (b->op == LE_BOUNCE_UNDO ||
       (b->target.bounce_flags & LE_BOUNCE_DEST_SOURCE))) {
    return 0;
  }
  if (st != LE_TRACK_PLAYING || load_i32(&b->a_withdrawn) ||
      le_bounce_refused(e, b) ||
      t->bounce_parked != NULL || !le_track_has_chain(t)) {
    return 0;
  }
  b->parked = 1;
  b->parked_state = st;
  b->parked_beside = le_bounce_plays_beside(e, b->channel);
  le_plog_push(e, frame,
               (le_command){.code = LE_CMD_STOP, .arg_i = b->channel});
  handle_stop(e, b->channel, frame);
  t->bounce_parked = b;
  t->bounce_park_slot = slot;
  t->bounce_park_left = (int64_t)LE_BOUNCE_TAIL_MAX_SECONDS * e->sample_rate;
  t->bounce_park_quiet = 0;
  return 1;
}

/* Block end, for a track holding a parked Bounce: installs it once the
 * track's output (its chains' tails) has been below LE_BOUNCE_TAIL_QUIET for
 * a whole delay ring — nothing a ring holds can sound after that — or the
 * wait reaches its bound, or the track left STOPPED (a rig-wide Play). One
 * withdrawn ends here, at the next block's end. */
static void le_bounce_park_tick(le_engine* e, le_track* t, float peak_l,
                                float peak_r, uint32_t frames,
                                uint64_t frame) {
  t->bounce_park_left -= frames;
  if (peak_l < LE_BOUNCE_TAIL_QUIET && peak_r < LE_BOUNCE_TAIL_QUIET) {
    t->bounce_park_quiet += frames;
  } else {
    t->bounce_park_quiet = 0;
  }
  if (t->bounce_park_quiet < (int64_t)e->fx_delay_frames &&
      t->bounce_park_left > 0 && !load_i32(&t->bounce_parked->a_withdrawn) &&
      load_i32(&t->a_state) == LE_TRACK_STOPPED) {
    return;
  }
  le_bounce_bundle* b = t->bounce_parked;
  t->bounce_parked = NULL;
  le_bounce_finish(e, b, t->bounce_park_slot, frame);
}

static void apply_command_image(le_engine* e, const le_command* cmd,
                                uint64_t frame, int preserve_image) {
  switch (cmd->code) {
    case LE_CMD_SET_LANE_COUNT: {
      const int ch = cmd->lanei.channel;
      if (ch < 0 || ch >= e->track_count) break;
      le_mix_settings mix = {.revision = 1, .lane_count_mask = 1u << ch};
      mix.lane_count[ch] = cmd->lanei.value;
      (void)le_apply_routing(e, &mix, frame);
      break;
    }
    case LE_CMD_SET_MIX: {
      const le_mix_settings* mix = &cmd->mix;
      if (!le_apply_mix(e, mix, frame)) break;
      atomic_store_explicit(&e->a_mix_revision, mix->revision, memory_order_release);
      break;
    }
    case LE_CMD_SET_FX_RECIPE:
      le_fx_recipe_apply(e, cmd->recipe, frame);
      break;
    case LE_CMD_RECORD_IMAGE: {
      const int ch = cmd->record_image.channel;
      if (!le_image_valid(e, ch, &cmd->record_image.image)) break;
      e->tracks[ch].pending_image = cmd->record_image.image;
      e->tracks[ch].pending_fx = cmd->record_image.recipes;
      e->tracks[ch].pending_capture_shadow = 0;
      le_command action = {.code = cmd->record_image.action};
      if (action.code == LE_CMD_RECORD) {
        action.clock.value = ch;
        action.clock.sequence = cmd->record_image.sequence;
      } else if (action.code == LE_CMD_ARM) {
        action.arg_i = ch;
        action.arg_f = cmd->record_image.trigger;
      } else break;
      apply_command_image(e, &action, frame, 1);
      break;
    }
    case LE_CMD_MEASURE_LATENCY_PATH: {
      e->lat_request = cmd->latency.request;
      /* Never over a take: the burst would land in it and cut what is heard
       * (#1270 D3). Refused here as well as by the host, which cannot see a
       * capture that starts while the command waits in the ring. */
      if (le_any_capturing(e)) {
        e->lat_active = 0;
        le_latency_publish(e, LE_LATENCY_CANCELLED);
        break;
      }
      const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
      e->lat_out = cmd->latency.output;
      e->lat_in = cmd->latency.input;
      e->lat_amp = cmd->latency.amplitude;
      e->lat_losses =
          atomic_load_explicit(&e->a_device_losses, memory_order_relaxed);
      e->lat_active = 1;
      /* Silence first: what was playing is still on its way back, and is far
       * louder than a quiet burst (SEG-247). */
      e->lat_settle_remaining = sr / LE_LATENCY_SETTLE_DIV;
      /* Emit for ~10 ms so the pulse survives D/A → cable → A/D. */
      e->lat_emit_remaining = sr / LE_LATENCY_PULSE_DIV;
      e->lat_buf_pos = 0; /* start a fresh capture window */
      le_latency_publish(e, LE_LATENCY_MEASURING);
      /* A cable measurement forms a feedback loop with input monitoring
       * (out -> cable -> in -> monitor -> out). No explicit monitor
       * suppression is needed — and we must NOT touch m->a_enabled here:
       * while measuring, the pulse path takes over the output and returns
       * before the per-frame mix (see process_input_frame), so no monitored
       * input ever reaches the output during the pulse. Snapshotting +
       * zeroing a_enabled here (and restoring it at completion) used to
       * revert a saved-monitor enable that the launch restore applies
       * asynchronously mid-measurement, leaving that input silent until a
       * manual toggle. lat_active alone is the gate. */
      break;
    }
    case LE_CMD_CANCEL_LATENCY:
      /* Only the measurement this request started: a late cancel for an
       * earlier one must not end a newer one. The offset is untouched. */
      if (e->lat_active && cmd->latency.request == e->lat_request) {
        e->lat_active = 0;
        le_latency_publish(e, LE_LATENCY_CANCELLED);
      }
      break;
    case LE_CMD_RECORD:
      if (cmd->clock.cancel_count_in &&
          !e->launch_action[cmd->arg_i] && !e->launch_grace[cmd->arg_i]) {
        /* Its countdown was already canceled. The exact same press cannot
         * create a new countdown/capture under a newly applied pair. */
        if (cmd->clock.sequence != 0) atomic_store_explicit(
            &e->a_clock_commands_applied, cmd->clock.sequence, memory_order_release);
        break;
      }
      /* An Undo's punch-out for a pass that has ended since: another press
       * would begin a new one. */
      if (cmd->clock.undo && valid_channel(e, cmd->arg_i) &&
          load_i32(&e->tracks[cmd->arg_i].a_state) != LE_TRACK_OVERDUBBING) {
        break;
      }
      /* A take on the waiting section itself means its request is moot. */
      if (cmd->arg_i == e->song_target) le_song_cancel(e);
      if (!preserve_image && valid_channel(e, cmd->arg_i))
        e->tracks[cmd->arg_i].pending_image.revision = 0;
      {
        le_command logged = *cmd;
        logged.clock.undo = 0;
        le_plog_push(e, frame, logged);
      }
      if (valid_channel(e, cmd->arg_i)) {
        const int32_t was = load_i32(&e->tracks[cmd->arg_i].a_state);
        if (!cmd->clock.undo) le_wait_call_off(e, cmd->arg_i, frame);
        e->tracks[cmd->arg_i].pending_record = 0;
        store_i32(&e->tracks[cmd->arg_i].a_pending, 0);
        handle_record(e, cmd->arg_i, frame);
        le_record_press_settle(e, cmd->arg_i, was);
      }
      if (cmd->clock.sequence != 0) {
        atomic_store_explicit(&e->a_clock_commands_applied, cmd->clock.sequence,
                              memory_order_release);
      }
      break;
    case LE_CMD_CANCEL_COUNT_IN:
      le_cancel_count_in(e, frame);
      break;
    case LE_CMD_STOP_RECORD_CONTROL: {
      if (!valid_channel(e, cmd->arg_i)) break;
      /* arg_f: the finish (0 now, 1 at the grid end, 2 drop the armed end),
       * plus 4 for the park (#1782), which follows a Count-in cancel. */
      const int park = cmd->arg_f >= 4.0f;
      const float action = park ? cmd->arg_f - 4.0f : cmd->arg_f;
      if (park && action != 0.0f && action != 1.0f) break;
      const int cancelled = le_cancel_count_in(e, frame);
      if (cancelled && !park) break;
      le_track* t = &e->tracks[cmd->arg_i];
      if (e->wait[cmd->arg_i].w.kind == LE_WAIT_START) {
        le_wait_drop(e, cmd->arg_i);
      }
      const int state = load_i32(&t->a_state);
      /* The park: a playing loop, or an overdub that ends at once, parks
       * now. An overdub whose end waits for the grid keeps its arm (a second
       * Stop's included), and parks when it fires; the mute of each lane
       * that follows waits for it. */
      if (park && (state == LE_TRACK_PLAYING ||
                   (state == LE_TRACK_OVERDUBBING && action == 0.0f))) {
        if (state == LE_TRACK_OVERDUBBING) {
          /* As the finish it replaces (LE_CMD_RECORD) does. */
          t->pending_record = 0;
          store_i32(&t->a_pending, 0);
        }
        le_park(e, cmd->arg_i, ~0u, frame);
        break;
      }
      if (park && state == LE_TRACK_OVERDUBBING) {
        if (!t->pending_record || t->pending_trigger != 0) {
          const le_command arm = {.code = LE_CMD_ARM, .arg_i = cmd->arg_i};
          apply_command(e, &arm, frame);
        }
        if (t->pending_record && t->pending_trigger == 0)
          t->park = LE_PARK_ARMED | ((1u << LE_MAX_LANES) - 1u);
        break;
      }
      /* A Stop that cancelled a countdown never finishes a capture. */
      if (cancelled) break;
      if (state != LE_TRACK_RECORDING && state != LE_TRACK_OVERDUBBING) break;
      /* Reuse the existing grid-end rounding/arming body, not a new scheduler.
       * Refused/stale end intents cannot turn a completed capture into a start. */
      le_command finish = {.code = LE_CMD_RECORD, .arg_i = cmd->arg_i};
      if (action == 1.0f) finish.code = LE_CMD_ARM;
      else if (action == 2.0f) finish.code = LE_CMD_DISARM;
      else if (action != 0.0f) break;
      apply_command(e, &finish, frame);
      break;
    }
    case LE_CMD_FINALIZE_TAKE:
      /* Not logged verbatim (the ARM/DISARM rationale in the audited-subset
       * note above): the transport fact it causes — RECORD_END, or
       * RECORD_ABORT for a cancelled count-in — is logged where it lands.
       * Deliberately does NOT touch pending_record/a_pending: this command
       * can never consume anyone's arm (the control side refuses while one
       * is live). */
      handle_finalize_take(e, cmd->arg_i, frame);
      break;
    case LE_CMD_ARM:
      if (!preserve_image && valid_channel(e, cmd->arg_i))
        e->tracks[cmd->arg_i].pending_image.revision = 0;
      if (valid_channel(e, cmd->arg_i)) {
        le_track* t = &e->tracks[cmd->arg_i];
        le_wait_call_off(e, cmd->arg_i, frame);
        /* arg_f carries the trigger: 0 = grid (quantize), 1 = input level
         * (sound-activated auto-record), 2 = the external clock (#1228 Part
         * 5), 3 = the Song/Band handoff (#1323)
         * — see LE_CMD_ARM's doc, segno_engine_api.h. */
        const int trig = cmd->arg_f >= 2.5f ? 3
                         : cmd->arg_f == LE_ARM_CLOCK ? LE_ARM_CLOCK
                                                      : (cmd->arg_f != 0.0f);
        const int32_t was = load_i32(&t->a_state);
        if (trig == 3) {
          le_handoff_record_request(e, cmd->arg_i, frame);
          le_record_press_settle(e, cmd->arg_i, was);
          break;
        }
        if (trig == 1) le_take_wait_move(e, cmd->arg_i, 1);
        /* Another arm on the waiting target replaces its request. An arm on
         * the source (a quantized overdub or take finish) keeps it, as an
         * immediate overdub does (#1323); the handoff drops that arm if it
         * has not fired by then. */
        if (cmd->arg_i == e->song_target) le_song_cancel(e);
        if (trig == LE_ARM_CLOCK) {
          le_clock_arm(e, cmd->arg_i, frame);
          break;
        }
        int64_t sn, sd;
        if (trig == 0 && load_i32(&t->a_state) == LE_TRACK_RECORDING &&
            e->clock.length > 0 &&
            le_live_subdiv_ratio(e, cmd->arg_i, &sn, &sd)) {
          /* Quantized record END (D8): the capture must end on the NEAREST
           * loop-locked subdivision boundary. Strictly nearer behind ->
           * truncate right now (drop the tail past that boundary and finalize);
           * nearer ahead — or the exact midpoint, which rounds up — -> keep
           * capturing and let the per-frame boundary check fire the finalize.
           * A truncation must leave at least one whole subdivision unit of
           * capture (min 1 unit); anything shorter rounds up instead. Only the
           * non-defining path: the defining master (clock.length == 0 while it
           * records) never arms its end — its finalize keeps the seam-crossfade
           * machinery and A1's whole-bar rounding.
           *
           * DESIGN DECISION (code review, A3 follow-up) — min-1-unit's scope
           * under a live granularity change: this check runs ONCE, here, at
           * the press — using whichever division is live AT THE PRESS. When
           * it fails (round-down would leave < 1 unit) the arm falls through
           * to the plain pending_record wait below, which is STATELESS: no
           * target boundary or armed division is latched anywhere, so the
           * eventual fire re-reads le_live_subdiv_ratio's CURRENT value (via
           * advance_transport_frame's boundary check) at the moment it
           * actually fires — the same "live division, no latching" rule as
           * every other pending re-evaluation in A3 (the record-START and
           * granularity-change-while-armed tests rely on exactly this). A
           * granularity change during the wait (e.g. QUARTER -> SIXTEENTH)
           * is therefore honored immediately, on the SIXTEENTH's own next
           * boundary — which can be a shorter span, in SIXTEENTH units, than
           * the QUARTER unit the original press's min-1-unit check reasoned
           * about. This is chosen deliberately (option (a) of two): "min 1
           * unit" means "at least one unit of whichever division is live
           * when the boundary fires", not a length invariant carried from
           * the press — latching the press-time target length (option (b))
           * would need new per-track state (the target unit length, or an
           * armed-division snapshot) purely to serve a rare
           * disarm-mid-granularity-change edge case, contradicting A3's
           * minimal-ABI-growth, no-latched-arm-state design throughout.
           * Pinned by test_quantize_div_min_one_unit_reevaluates_on_
           * granularity_change. */
          const int32_t len = e->clock.length;
          const int32_t pos = e->clock.position;
          const int32_t idx = le_grid_loop_subdiv_at(pos, len, sn, sd);
          const int32_t pb = le_grid_loop_subdiv_start(idx, len, sn, sd);
          const int32_t nb = le_grid_loop_next_subdiv(pos, len, sn, sd);
          const int32_t behind = pos - pb;
          const int32_t ahead = nb > pos ? nb - pos : 0;
          /* record_pos is phase-locked to the master, so the boundary behind
           * sits exactly `behind` frames back on the capture timeline. The
           * span check is the rational min-1-unit test:
           * span >= len/subdivs  <=>  span * sub_num >= len * sub_den. */
          const int64_t span =
              (int64_t)(t->record_pos - behind) - (int64_t)t->record_start;
          if (behind >= 0 && behind < ahead &&
              span * sn >= (int64_t)len * sd) {
            le_truncate_capture_tail(e, t, behind);
            /* The truncated boundary is `behind` frames EARLIER than `frame`
             * (this ARM command's buffer-start perf-log tag): `frame` and
             * `pos` are read at the same instant (perf_frame_base is
             * snapshotted before the ring drains, clock.position is
             * unchanged since the previous buffer — see le_engine_process),
             * so the boundary's own perf-log frame is frame - behind, not
             * frame itself. Passing the raw (too-late) `frame` here would
             * inflate finalize_new_track's LE_PLOG_RECORD_END tag by `behind`
             * frames, and perf_render.c's le_pr_record_end_phase folds that
             * tag straight into (end_frame - start_frame) — an export render
             * of a round-down-truncated take would start its finalized
             * segment `behind` frames late, at the wrong loop phase. Live
             * playback is unaffected (it reads clock.position directly, not
             * this log tag) — export-render only. `frame` only grows while
             * perf recording is armed (0 otherwise) and `behind` is bounded
             * to under one subdivision unit, so underflow should not occur,
             * but the subtraction is clamped defensively rather than trusted
             * to never see it. */
            const uint64_t end_frame =
                frame > (uint64_t)behind ? frame - (uint64_t)behind : 0;
            handle_record(e, cmd->arg_i, end_frame); /* finalize at the boundary */
            t->capture_cut = 0;
            break;
          }
        }
        le_handoff_set_arm(e, t, trig);
        le_record_press_settle(e, cmd->arg_i, was);
      }
      break;
    case LE_CMD_DISARM:
      /* Cancelling the waiting Record drops its request. Cancelling an arm
       * on the source (a quantized overdub) keeps it, as that arm did. */
      if (cmd->arg_i == e->song_target) le_song_cancel(e);
      if (valid_channel(e, cmd->arg_i)) {
        if (e->launch_action[cmd->arg_i] == 1)
          le_plog_push(e, frame, (le_command){.code = LE_PLOG_RECORD_ABORT,
                                             .arg_i = cmd->arg_i});
        le_launch_remove(e, cmd->arg_i);
        if (e->launch_grace[cmd->arg_i]) handle_record(e, cmd->arg_i, frame);
        /* The player cancels the arm: the start that waits, or the stop that
         * waits for this end, goes with it. An Undo (arg_f 1) ends the
         * capture and keeps the stop. */
        if (cmd->arg_f == 0.0f &&
            (e->wait[cmd->arg_i].w.kind == LE_WAIT_START ||
             le_stop_awaits_capture(e, cmd->arg_i))) {
          le_wait_call_off(e, cmd->arg_i, frame);
        }
        le_handoff_disarm(e, cmd->arg_i);
      }
      break;
    case LE_CMD_SPARE_TAIL:
      if (valid_channel(e, cmd->arg_i)) {
        e->tracks[cmd->arg_i].tail_spare_next = ~0u;
      }
      break;
    case LE_CMD_STOP:
      le_plog_push(e, frame, *cmd);
      handle_stop(e, cmd->arg_i, frame);
      break;
    case LE_CMD_STOP_TRACK:
      le_stop_track(e, cmd, frame);
      break;
    case LE_CMD_PLAY: {
      const int32_t ch = cmd->arg_i;
      if (!valid_channel(e, ch)) break;
      /* A Play on a track whose start or stop waits calls that off, with the
       * section asked to follow the one that was stopping. */
      const int starting = e->wait[ch].w.kind == LE_WAIT_START;
      if (le_wait_call_off(e, ch, frame)) {
        if (!starting && ch == e->song_source) le_handoff_drop(e);
        break;
      }
      e->wait[ch].from_top = cmd->arg_f != 0.0f;
      if (le_section(e, ch)) {
        /* Logs what it starts, when it starts it (a waiting request has
         * not been heard yet). */
        handle_section_play(e, ch, frame);
      } else if (load_i32(&e->tracks[ch].a_state) != LE_TRACK_STOPPED ||
                 e->count_in_total > 0 || e->clock_wait ||
                 e->launch_action[ch] || e->launch_grace[ch] ||
                 !le_start_wait(e, ch, frame)) {
        le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = ch});
        handle_play(e, ch, frame);
      }
      break;
    }
    case LE_CMD_CLEAR:
      le_plog_push(e, frame, *cmd);
      /* arg_f = 1: a user clear on a capturing track freezes the take first
       * (le_clear_track); internal clears and session load pass 0. */
      handle_clear(e, cmd->arg_i, cmd->arg_f != 0.0f, frame);
      break;
    case LE_CMD_CANCEL_TAKE: {
      /* le_engine_undo while RECORDING (accepted design, slice 2): finalize
       * the take exactly as a press would — grid, tempo derivation and loop
       * span included — then empty the track around that content so redo
       * plays it immediately. Not logged verbatim: RECORD_END and UNDO land
       * where they happen. */
      const int32_t ch = cmd->arg_i;
      if (!valid_channel(e, ch)) break;
      le_track* t = &e->tracks[ch];
      if (load_i32(&t->a_state) != LE_TRACK_RECORDING) {
        /* A count-in still running, or a take that already ended: nothing to
         * cancel, but the control thread's state command wants its ack and
         * its report (a 0 length: nothing to redo, the flag clears). */
        if (e->launch_action[ch] != 0) {
          le_launch_remove(e, ch);
        }
        const le_command none = {.code = LE_EVT_TAKE_CANCELLED,
                                 .restore = {.channel = ch}};
        (void)le_ring_push(&e->evt_ring, none);
        atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
        break;
      }
      int32_t len = 0, anchor = 0;
      if (t->record_pos <= 0) {
        /* Nothing captured: the take never established anything, so the
         * track simply reads empty again. Not handle_clear: that bumps the
         * audio thread's layer generation, which only a control-side clear
         * matches, and a mismatch drops every later retired layer. */
        if (e->clock.length == 0) {
          apply_undo_to_empty(e, ch, frame);
        } else {
          finalize_new_track(e, t, LE_TRACK_PLAYING, frame, 1); /* void: EMPTY */
        }
      } else {
        if (e->clock.length == 0) {
          le_take_close_early(e, t);
          finalize_master(e, t, LE_TRACK_PLAYING, frame);
        } else {
          /* Nothing to fold into a held take, so the taper fades its tail
           * instead (allow_fold = 0). */
          finalize_new_track(e, t, LE_TRACK_PLAYING, frame, 0);
        }
        /* The Redo gets the take as it would play now, what was played past
         * its length included (SEG-267); control finishes it. */
        le_fold_hold(e, t);
        t->held_fold.shadow = -1;
        t->dub_held = 0;
        t->dub_ended = 0;
        len = load_i32(&t->lanes[0].a_len);
        anchor = le_track_anchor(t); /* its redo plays where it was (#854) */
        apply_undo_to_empty(e, ch, frame);
      }
      const le_command evt = {
          .code = LE_EVT_TAKE_CANCELLED,
          .restore = {.channel = ch, .len = len, .anchor = anchor}};
      (void)le_ring_push(&e->evt_ring, evt); /* a full ring: no redo */
      atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
      break;
    }
    case LE_CMD_HEARD_ATTACH: /* #1713: le_engine_heard_attach */
      le_heard_attach_apply(e, cmd->lanei.channel, cmd->lanei.lane);
      break;
    case LE_CMD_DUB_SHADOW: {
      /* A shadow slot for an undo layer (buffers already allocated by the
       * control thread; visible via the ring's release/acquire). Arm it
       * directly when no pass is mid-flight; otherwise park it as the spare the
       * next pass takes — a layer armed mid-pass would bring back a loop with
       * half of that pass in it. */
      const int32_t ch = cmd->lanei.channel;
      const int32_t slot = cmd->lanei.value;
      if (!valid_channel(e, ch) || slot < 0 || slot >= LE_POOL_SLOTS) break;
      le_track* t = &e->tracks[ch];
      if (load_i32(&t->a_state) == LE_TRACK_EMPTY &&
          t->pending_image.revision != 0 &&
          (t->pending_record ||
           (e->launch_action[ch] != 0))) {
        t->pending_capture_shadow = slot + 1;
        break;
      }
      le_dub_take_shadow(t, slot);
      break;
    }
    case LE_CMD_UNDO_TO_EMPTY: {
      /* Undo past the base layer: the track reads as content-less (the control
       * thread keeps its live slot on the redo stack for resurrection) while
       * the master grid deliberately survives — redo needs it; a full reset
       * stays Clear's job (handle_clear's all-empty check). */
      if (!valid_channel(e, cmd->arg_i)) break;
      le_track* t = &e->tracks[cmd->arg_i];
      apply_undo_to_empty(e, cmd->arg_i, frame);
      atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
      break;
    }
    case LE_CMD_REDO_FROM_EMPTY: {
      /* Reinstate an undone-to-empty track: the control thread already swapped
       * a_live back to the base content; restore length/multiple/state here,
       * and the anchor the undo took off (#854). */
      const int32_t ch = cmd->restore.channel;
      const int32_t len = cmd->restore.len;
      if (!valid_channel(e, ch)) break;
      le_track* t = &e->tracks[ch];
      if (load_i32(&t->a_state) == LE_TRACK_EMPTY && len > 0) {
        const int was_held = le_transport_held(e);
        /* The restored loop may differ in length from whatever the leftover
         * armed shadows were sized for — drop them (control reclaimed). */
        le_dub_drop_armed(t);
        le_restore_track_clock(e, t, len, 0, frame);
        le_track_set_len(t, len);
        le_track_anchor_set(t, cmd->restore.anchor);
        le_head_follow(e, t, frame, 0); /* its span's rate (#1179) */
        /* From a held rig the redo restarts the loop: placed like a hold. */
        if (was_held) le_track_park_head_logged(e, t, frame);
        store_i32(&t->a_state,
                  le_handoff_restore_state(e, ch, LE_TRACK_PLAYING));
        e->wait[ch].alone = 0;
        le_primary_reconcile(e); /* a redone first take is a first take */
        /* The from-EMPTY edge case of redo (LE_PLOG_REDO — see the UNDO_TO_
         * EMPTY case above for why every redo path logs the same code). */
        le_plog_push(e, frame, (le_command){.code = LE_PLOG_REDO, .arg_i = ch});
        /* A resurrect that starts playback from a held transport unparks the
         * whole loop, like any other start. */
        if (was_held) le_unpark_stopped(e, frame);
      }
      atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
      break;
    }
    case LE_CMD_RESTORE_CLEAR: {
      /* Undo of an undoable clear: the control thread already swapped a_live
       * back to the erased take and pushed the mute restore ahead of us; put the
       * transport back here. Distinct from REDO_FROM_EMPTY on two counts — the
       * state may be STOPPED rather than PLAYING, and the grid may need
       * re-establishing rather than merely reading. */
      const int32_t ch = cmd->restore.channel;
      if (!valid_channel(e, ch)) break;
      le_track* t = &e->tracks[ch];
      const int32_t len = cmd->restore.len;
      if (load_i32(&t->a_state) == LE_TRACK_EMPTY && len > 0) {
        /* The restored loop may differ in length from whatever the leftover
         * armed shadows were sized for — drop them (control reclaimed). */
        le_dub_drop_armed(t);
        le_restore_track_clock(e, t, len, cmd->restore.span, frame);
        le_track_set_len(t, len);
        le_track_anchor_set(t, cmd->restore.anchor); /* #854 */
        if (cmd->restore.transforms) {
          /* A source whose Bounce has ended (#1202): as its own Undo would
           * have brought it back (le_bounce_restore_sources). */
          const le_hist_entry g = {.fade_amount = cmd->restore.fade_amount,
                                   .reversed = cmd->restore.reversed,
                                   .head_origin = cmd->restore.head_origin,
                                   .transpose_st = cmd->restore.transpose_st};
          le_bounce_set_transforms(e, t, &g, frame);
        } else {
          le_head_follow(e, t, frame, 0); /* its span's rate (#1179) */
          e->wait[ch].fade_kept = e->wait[ch].fading = 0;
          t->fade = (le_fade){cmd->restore.fade_amount,
                              cmd->restore.fade_amount, 0};
          t->fade_sample = cmd->restore.fade_amount;
          if (t->fade_generation != UINT64_MAX) t->fade_generation++;
          le_fade_log(e, ch, frame);
        }
        /* Into a held rig the take waits at the top: placed like a hold. */
        if (le_transport_held(e)) le_track_park_head_logged(e, t, frame);
        /* Capture provenance needs nothing here (#1143): the restored slot's
         * staged image is in perf.slot_image, and mix_tracks_frame logs it at
         * the first frame it mixes the slot PLAYING or STOPPED. */
        store_i32(&t->a_state,
                  le_handoff_restore_state(e, ch, cmd->restore.state));
        le_primary_reconcile(e); /* a restored only take is crowned again */
        /* The clear-restore edge case of undo: same semantic code as every
         * other undo path (see LE_CMD_UNDO_TO_EMPTY), so a downstream consumer
         * never needs to know which internal path fired. */
        le_plog_push(e, frame, (le_command){.code = LE_PLOG_UNDO, .arg_i = ch});
      }
      atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
      break;
    }
    /* Undo/redo swaps are handled on the control thread (le_engine_undo/redo),
     * not via the command ring; only the state flips above ride it. */
    case LE_CMD_SET_VOLUME: {
      if (!valid_channel(e, cmd->arg_i)) break;
      float v = cmd->arg_f;
      if (v < 0.0f) v = 0.0f;
      if (v > LE_MAX_GAIN) v = LE_MAX_GAIN;
      store_f32(&e->tracks[cmd->arg_i].a_gain_bits, v);
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_VOLUME,
          .arg_i = cmd->arg_i,
          .arg_f = v});
      break;
    }
    case LE_CMD_SET_MUTE:
      if (valid_channel(e, cmd->arg_i)) {
        /* Track-addressed mute maps to lane 0 (backward compatibility),
         * capture-aware like the per-lane command below. */
        le_apply_mute_cmd(e, cmd->arg_i, 0, cmd->arg_f != 0.0f, cmd, frame);
      }
      break;
    /* ---- tempo grid (see the helper block above finalize_master). Not
     * perf-logged: in this part none of these changes audible output. */
    case LE_CMD_RESTORE_TEMPO: {
      if (!le_restored_tempo_valid(cmd->arg_f, cmd->arg_i) ||
          le_transport_edit_blocked(e)) break;
      /* An external clock owns the tempo (#1228): only clearing it to NONE
       * is accepted. */
      if (e->clock_source >= 0 && cmd->arg_i != LE_TEMPO_SOURCE_NONE) break;
      /* A device reopen puts back the tempo the engine still has: its loops
       * know whether they used it (SEG-278). */
      const int same = load_f32(&e->a_tempo_bpm_bits) == cmd->arg_f &&
                       load_i32(&e->a_tempo_source) == cmd->arg_i;
      store_f32(&e->a_tempo_bpm_bits, cmd->arg_f);
      store_i32(&e->a_tempo_source, cmd->arg_i);
      e->has_tap = 0;
      e->last_tap_frame = 0;
      if (cmd->arg_i == LE_TEMPO_SOURCE_NONE) {
        le_restore_musical_grid(e, 0);
      } else {
        regrid_surviving_master(e);
      }
      /* A restored tempo is the one the recorded clock measures (#1179 Part
       * 4a): recall restores before or after its commit, never a retime. */
      le_tempo_latch(e);
      if (!same) le_time_all(e);
      break;
    }
    case LE_CMD_SCALE_LOOP_BARS: {
      /* #1936, D4: read the loop as twice (arg_i > 0) or half (arg_i < 0)
       * the bars, the audio untouched. Only a derived tempo the loop has
       * not been retimed from, with no take in flight and no external
       * clock; halving needs an even bar count. Not logged, like Clear
       * tempo: no recorded material changes. */
      if (e->clock.length <= 0 || e->clock_source >= 0 ||
          e->count_in_total > 0 || e->retime_len != 0 ||
          load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_DERIVED) {
        break;
      }
      const int32_t mode = load_i32(&e->a_looper_mode);
      if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) break;
      int capturing_take = 0;
      for (int32_t c = 0; c < e->track_count; ++c) {
        if (load_i32(&e->tracks[c].a_state) == LE_TRACK_RECORDING) {
          capturing_take = 1;
        }
      }
      if (capturing_take) break;
      const int32_t bars = load_i32(&e->a_loop_bars);
      if (bars < 1) break;
      const int32_t next =
          cmd->arg_i > 0 ? bars * 2 : (bars % 2 == 0 ? bars / 2 : 0);
      if (next < 1) break;
      if (le_grid_reinterpret_bars(e, next)) le_analysis_settle(e);
      break;
    }
    case LE_CMD_CLEAR_TEMPO: {
      /* #1653: the D6 lock decides, with no retime: a tempo that holds
       * material, a take or a count-in stays, and so does one a record
       * waits on, over an empty rig too. Loops that never used the tempo
       * play on (SEG-278). An external clock owns it. */
      if (le_tempo_locked(e) || e->clock_source >= 0) break;
      int waiting = 0;
      for (int32_t c = 0; c < e->track_count; ++c) {
        waiting |= e->tracks[c].pending_record;
      }
      if (waiting) break;
      store_f32(&e->a_tempo_bpm_bits, 0.0f);
      store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_NONE);
      e->has_tap = 0;
      e->last_tap_frame = 0;
      le_restore_musical_grid(e, 0);
      le_tempo_latch(e);
      le_time_all(e);
      break;
    }
    case LE_CMD_SET_TEMPO: {
      /* D6: rejected (no-op) while locked, unless it retimes (below). */
      if (le_tempo_locked(e) && !le_tempo_follow_open(e)) break;
      if (e->clock_source >= 0) break; /* an external clock owns it (#1228) */
      float bpm = cmd->arg_f;
      /* NaN-rejecting clamp: !(x >= MIN) is true for NaN as well as for low
       * values, so a non-finite bpm can never reach the grid math (a NaN
       * interval would spin le_grid_next_boundary forever). */
      if (!(bpm >= LE_GRID_TEMPO_MIN)) {
        bpm = LE_GRID_TEMPO_MIN;
      } else if (bpm > LE_GRID_TEMPO_MAX) {
        bpm = LE_GRID_TEMPO_MAX;
      }
      /* With content and a follower the change retimes the recorded tracks
       * (#1179 Part 4a); a length that cannot fit leaves everything as it
       * was, as a locked change does. le_engine_set_tempo refuses it before
       * it gets here. */
      if (le_tempo_locked(e)) {
        (void)le_tempo_retime(e, bpm, LE_TEMPO_SOURCE_MANUAL, -1.0, frame);
        break;
      }
      const int32_t was = le_nominal_fpb(e);
      store_f32(&e->a_tempo_bpm_bits, bpm);
      store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_MANUAL);
      regrid_surviving_master(e);
      le_tempo_moved(e, was);
      break;
    }
    case LE_CMD_SET_TIME_SIGNATURE: {
      if (le_tempo_locked(e)) break; /* D6: rejected (no-op) while locked */
      const int32_t num = cmd->arg_i;
      const int32_t den = (int32_t)cmd->arg_f;
      /* Re-validated here (the exported wrapper already rejects) so a raw
       * le_engine_post_command can never publish an unsupported signature. */
      if (!le_grid_signature_valid(num, den)) break;
      store_i32(&e->a_ts_num, num);
      store_i32(&e->a_ts_den, den);
      /* Unlocked with a surviving grid (the undo-to-empty edge): recompute
       * bars AND beats against the surviving master — a new signature changes
       * the bar length, so keeping the old bar count would be as stale as
       * counting the old numerator. */
      regrid_surviving_master(e);
      break;
    }
    case LE_CMD_TAP_TEMPO: {
      /* D6: taps ignored wholesale while locked, unless a tapped pair
       * retimes (#1179 Part 4a), and while an external clock owns the
       * tempo (#1228). */
      if (e->clock_source >= 0) break;
      const int locked = le_tempo_locked(e);
      if (locked && !le_tempo_follow_open(e)) break;
      const float tapped = handle_tap(e);
      if (tapped <= 0.0f) break;
      if (locked) {
        /* A tapped tempo is known only here, so the host reads a refused one
         * from the count. */
        if (!le_tempo_retime(e, tapped, LE_TEMPO_SOURCE_TAPPED, -1.0, frame)) {
          atomic_fetch_add_explicit(&e->a_tap_tempo_refusals, 1u,
                                    memory_order_relaxed);
        }
      } else {
        const int32_t was = le_nominal_fpb(e);
        store_f32(&e->a_tempo_bpm_bits, tapped);
        store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_TAPPED);
        regrid_surviving_master(e);
        le_tempo_moved(e, was);
      }
      break;
    }
    case LE_CMD_SET_PITCH_MODE: {
      /* Pitch across a retime (#1179 Part 4a-ii): the default or one
       * track's override. The head is unchanged (the rate is the span's);
       * the next verdict picks the source the mode wants. */
      const int32_t ch = cmd->follow.channel, v = cmd->follow.value;
      if (ch < 0) {
        e->pitch_follows = v;
        store_i32(&e->a_pitch_follows, v);
      } else {
        e->tracks[ch].pitch_override = v;
        store_i32(&e->tracks[ch].a_pitch_override, v);
      }
      atomic_store_explicit(&e->receipts[cmd->follow.slot].result, LE_OK,
                             memory_order_relaxed);
      break;
    }
    case LE_CMD_SET_LOOP_QUANTIZE:
    case LE_CMD_LOOP_QUANTIZE_BYPASS: {
      /* Quantize (SEG-306): the next verdict picks the source it wants. */
      const int32_t ch = cmd->follow.channel;
      store_i32(cmd->code == LE_CMD_LOOP_QUANTIZE_BYPASS
                    ? &e->a_loop_quantize_bypass
                : ch < 0 ? &e->a_loop_quantize
                         : &e->tracks[ch].a_loop_quantize,
                cmd->follow.value);
      atomic_store_explicit(&e->receipts[cmd->follow.slot].result, LE_OK,
                             memory_order_relaxed);
      break;
    }
    case LE_CMD_SET_FOLLOW_TEMPO: {
      /* Follow tempo (#1179 Part 4a): the default or one track's override;
       * a track whose span moves reads on from where it was. */
      const int32_t ch = cmd->follow.channel, v = cmd->follow.value;
      if (ch < 0) {
        e->follow_tempo = v;
        store_i32(&e->a_follow_tempo, v);
      } else {
        e->tracks[ch].follow_override = v;
        store_i32(&e->tracks[ch].a_follow_override, v);
      }
      for (int c = 0; c < e->track_count; ++c) {
        if (ch < 0 || c == ch) le_head_refollow(e, &e->tracks[c], frame);
      }
      atomic_store_explicit(&e->receipts[cmd->follow.slot].result, LE_OK,
                             memory_order_relaxed);
      break;
    }
    case LE_CMD_SET_SYNC_TEMPO:
      /* A settings toggle, deliberately not locked: it only governs FUTURE
       * defining-loop finalizes (sync_grid_to_loop), never a live grid. */
      store_i32(&e->a_sync_tempo, cmd->arg_f != 0.0f ? 1 : 0);
      break;
    case LE_CMD_RESET_TRANSFORMS:
      if (valid_channel(e, cmd->arg_i)) le_transform_reset(e, &e->tracks[cmd->arg_i], frame);
      break;
    case LE_CMD_FADE: {
      le_track* t = &e->tracks[cmd->fade.channel];
      const le_fade_image* image = &cmd->fade.image;
      const int accepted = image->lifetime == e->fade_lifetime &&
          image->generation == t->fade_generation &&
          t->fade_generation != UINT64_MAX &&
          load_i32(&t->lanes[0].a_len) > 0 &&
          (cmd->fade.op == LE_FADE_INSTALL || load_i32(&t->a_state) != LE_TRACK_EMPTY);
      /* Already there, or on its way: it keeps the time it has. Not where a
       * stop drives the fade: the player's takes over from it. */
      const int same = cmd->fade.op == LE_FADE_TO &&
          !e->wait[cmd->fade.channel].fade_kept &&
          t->fade.target == image->target;
      if (accepted && !same) {
        le_stop_fade_take_over(e, cmd->fade.channel, frame);
        if (cmd->fade.op == LE_FADE_INSTALL) {
          t->fade.amount = image->amount;
          t->fade.target = image->target;
        } else if (cmd->fade.op == LE_FADE_TO) {
          t->fade.target = image->target;
        } else {
          t->fade.target = t->fade.target == 0 ? 1 : 0;
        }
        t->fade.seconds = image->full_travel_seconds;
        t->fade.frames = 0;
        le_fade_log(e, cmd->fade.channel, frame);
      }
      atomic_store_explicit(&e->receipts[cmd->fade.slot].result,
                             accepted ? LE_OK : LE_ERR_INVALID, memory_order_relaxed);
      break;
    }
    case LE_CMD_BOUNCE:
    case LE_CMD_BOUNCE_RECOVER: {
      le_bounce_bundle* b = cmd->bounce.bundle;
      if (le_bounce_park(e, b, cmd->bounce.slot, frame)) break;
      le_bounce_finish(e, b, cmd->bounce.slot, frame);
      break;
    }
    case LE_CMD_RENDER_FREEZE:
      le_render_freeze_apply(e, cmd);
      break;
    case LE_CMD_REVERSE: {
      /* Reverse (#1162): flip (or install) the read direction at the current
       * position. Accepted only on material that can be read backward
       * safely: a length, no punch tail still writing (od_gain, see the
       * overdub write in mix_tracks_frame), no deferred master finalize, and
       * a state that is not writing — install additionally accepts the
       * imported EMPTY track of a Session recall, before its commit. A seam
       * capture window is fine: the trailing fold writes at seam_w,
       * independent of the read pair. */
      le_track* t = &e->tracks[cmd->reverse.channel];
      const int32_t st = load_i32(&t->a_state);
      int32_t len;
      const int64_t pos = le_track_song_position(e, t, &len);
      const int writing = st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING;
      const int accepted = len > 0 && t->od_gain == 0.0f &&
          t->xfade_capture == 0 && !writing &&
          (cmd->reverse.install || st == LE_TRACK_PLAYING ||
           st == LE_TRACK_STOPPED);
      if (accepted) {
        const int target = cmd->reverse.install ? cmd->reverse.target != 0
                                                : !t->head.reversed;
        double cur = le_head_index(&t->head, pos, len);
        int32_t turn = 0;
        const int turned = target != t->head.reversed;
        if (turned && t->turn_left > 0 && target == t->prev_head.reversed &&
            t->prev_head.rate == t->head.rate) {
          /* Back to the pre-turn direction inside the turn window: cancel
           * the turn. The old head has kept reading all along, so it takes
           * over alone and the net-zero gesture plays the material it would
           * have played without either toggle. */
          t->head = t->prev_head;
          t->turn_left = 0;
          cur = le_head_index(&t->head, pos, len);
        } else if (turned) {
          /* The old head keeps reading for one turn window while the new one
           * takes over — the value is continuous at the turn (same sample)
           * but its slope flips, which clicks on low material. Equal-gain,
           * the seam length (~10 ms); a loop too short to host it snaps,
           * like the punch fade. Nothing sounds on a STOPPED track, so there
           * is no old head to mix and a later Play starts clean. */
          turn = le_turn_begin(e, t, len);
          t->head.reversed = target;
          t->head.origin = le_head_origin(&t->head, cur, pos, len);
        }
        if (turned) le_track_disengage_prints(t);
        store_i32(&t->a_reversed, t->head.reversed);
        /* the integral part: at rate 1 the index itself; at another rate
         * the renderer keeps its own exact fraction when the floors agree */
        le_reverse_log(e, t, frame, (int32_t)cur, turn);
        if (turned) le_perf_head_jumped(e, t, frame);
      }
      atomic_store_explicit(&e->receipts[cmd->reverse.slot].result,
                             accepted ? LE_OK : LE_ERR_INVALID,
                             memory_order_relaxed);
      /* Release after a_reversed: control's le_effective_reversed reads the
       * count first (acquire) and then trusts the published direction. */
      atomic_fetch_add_explicit(&t->a_reverse_applied, 1, memory_order_release);
      break;
    }
    case LE_CMD_TRANSPOSE: {
      /* Transpose (#1179 Part 3a): the stored pitch. The sounding one follows
       * when the track's render lands (le_transpose_select). Accepted on
       * material that is not being written, like Reverse; a step past +-12
       * changes nothing and answers LE_ERR_CAPACITY (the pitch limit). */
      le_track* t = &e->tracks[cmd->transpose.channel];
      const int32_t st = load_i32(&t->a_state);
      const int writing = st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING;
      int32_t result = load_i32(&t->lanes[0].a_len) > 0 && t->od_gain == 0.0f &&
                               t->xfade_capture == 0 && !writing &&
                               (cmd->transpose.install || st == LE_TRACK_PLAYING ||
                                st == LE_TRACK_STOPPED)
                           ? LE_OK
                           : LE_ERR_INVALID;
      const int32_t target = cmd->transpose.install
                                 ? cmd->transpose.semitones
                                 : t->transpose_st + cmd->transpose.semitones;
      if (result == LE_OK && (target < -12 || target > 12)) {
        result = LE_ERR_CAPACITY;
      }
      if (result == LE_OK) {
        t->transpose_st = target;
        store_i32(&t->a_transpose_st, target);
      }
      atomic_store_explicit(&e->receipts[cmd->transpose.slot].result, result,
                             memory_order_relaxed);
      atomic_fetch_add_explicit(&t->a_transpose_applied, 1, memory_order_release);
      break;
    }
    case LE_CMD_TRANSPOSE_BYPASS:
      e->transpose_bypass = cmd->transpose.semitones != 0;
      store_i32(&e->a_transpose_bypass, e->transpose_bypass);
      atomic_store_explicit(&e->receipts[cmd->transpose.slot].result, LE_OK,
                             memory_order_relaxed);
      atomic_fetch_add_explicit(&e->a_bypass_applied, 1, memory_order_release);
      break;
    case LE_CMD_SET_SPEED: {
      /* Speed (#1179): every track's head moves to the new factor at once.
       * A request equal to the factor in force is receipt-only (E6): no
       * re-origin, no turn window, no fact, nothing in the mix changes. */
      const int32_t numer = cmd->speed.numer, denom = cmd->speed.denom;
      int material = 0;
      for (int c = 0; c < e->track_count; ++c) {
        if (load_i32(&e->tracks[c].a_state) != LE_TRACK_EMPTY) material = 1;
      }
      const int accepted = material && le_speed_change_safe(e);
      if (accepted && (numer != e->speed_numer || denom != e->speed_denom)) {
        e->speed_numer = numer;
        e->speed_denom = denom;
        for (int c = 0; c < e->track_count; ++c) {
          le_head_set_rate(e, &e->tracks[c], le_track_rate(e, &e->tracks[c]),
                           frame);
        }
        store_i32(&e->a_speed_ratio, le_speed_pack(numer, denom));
      }
      atomic_store_explicit(&e->receipts[cmd->speed.slot].result,
                             accepted ? LE_OK
                                      : material ? LE_ERR_NOT_READY
                                                 : LE_ERR_INVALID,
                             memory_order_relaxed);
      /* Release after the factor: control's le_effective_speed_one reads
       * the count first (acquire) and then trusts the published factor. */
      atomic_fetch_add_explicit(&e->a_speed_applied, 1, memory_order_release);
      break;
    }
    case LE_CMD_SET_LENGTH: {
      /* A length edit or its Undo/Redo (#1168). Control admitted it against
       * its effective view; the rig may have moved since (a sibling started
       * capturing, a crown or mode landed, a fresh take's seam fold or a punch
       * tail still writes), so the verdict is recomputed here on the applied
       * rig and must match the payload. The verdict is published before the
       * state ack, which the control drain waits for before filing history. */
      const int32_t ch = cmd->length.channel;
      if (!valid_channel(e, ch)) break;
      le_track* t = &e->tracks[ch];
      const int32_t st = load_i32(&t->a_state);
      int32_t verdict = LE_ERR_NOT_READY;
      le_length_fit fit;
      if ((st == LE_TRACK_PLAYING || st == LE_TRACK_STOPPED) &&
          load_i32(&t->lanes[0].a_len) > 0 && t->od_gain == 0.0f &&
          t->seam_capture == 0 && t->xfade_capture == 0 &&
          !load_i32(&t->a_layer_in_flight) &&
          atomic_load_explicit(&t->a_audio_rev, memory_order_relaxed) ==
              cmd->length.audio_rev) {
        int others = 0;
        for (int32_t c = 0; c < e->track_count; ++c) {
          if (c != ch && load_i32(&e->tracks[c].a_state) != LE_TRACK_EMPTY) {
            others = 1;
          }
        }
        verdict = le_length_fit_check(load_i32(&e->a_looper_mode),
                                      e->clock.length, le_track_lap(e, t),
                                      load_i32(&e->a_loop_beats),
                                      cmd->length.retempo, others,
                                      load_i32(&e->a_primary_track) == ch,
                                      cmd->length.len, e->max_loop_frames,
                                      &fit);
        if (verdict == LE_OK && (fit.multiple != cmd->length.multiple ||
                                 fit.divisor != cmd->length.divisor ||
                                 fit.reclock != cmd->length.reclock)) {
          verdict = LE_ERR_NOT_READY;
        }
      }
      if (verdict == LE_OK) le_length_apply(e, t, cmd, &fit, frame);
      store_i32(&t->a_length_result, verdict);
      if (cmd->length.receipt >= 0) {
        atomic_store_explicit(&e->receipts[cmd->length.receipt].result,
                              verdict, memory_order_relaxed);
      }
      atomic_fetch_add_explicit(&t->a_state_acks, 1, memory_order_release);
      break;
    }
    case LE_CMD_SET_RECORD_TIMING: {
      const le_record_timing_settings* v = &cmd->timing.settings;
      int accepted = le_record_timing_valid(v);
      for (int c = 0; c < e->track_count && accepted; ++c) {
        const int state = load_i32(&e->tracks[c].a_state);
        if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) accepted = 0;
      }
      atomic_store_explicit(&e->a_record_timing_revision, cmd->timing.revision - 1u, memory_order_seq_cst);
#ifdef LE_NATIVE_TESTS
      if (le_test_record_timing_hook) le_test_record_timing_hook(e, 1);
#endif
      if (accepted) {
        atomic_store_explicit(&e->a_record_timing_default, v->default_timing, memory_order_seq_cst);
        atomic_store_explicit(&e->a_quantize_div, v->remembered_division, memory_order_seq_cst);
#ifdef LE_NATIVE_TESTS
        if (le_test_record_timing_hook) le_test_record_timing_hook(e, 2);
#endif
        for (int c = 0; c < LE_MAX_TRACKS; ++c) {
          const int code = v->track_timing[c];
          atomic_store_explicit(&e->a_record_timing_track[c], code, memory_order_seq_cst);
          atomic_store_explicit(&e->tracks[c].a_quantize_div_override,
                                code < 0 ? -1 : code > 0 ? code - 1 : 0,
                                memory_order_seq_cst);
          const int affected = (v->edit_mask & (2u << c)) ||
              ((v->edit_mask & 1u) && code < 0);
          const int effective = code < 0 ? v->default_timing : code;
          le_track* t = &e->tracks[c];
          if (affected && effective == 0 && t->pending_record && t->pending_trigger == 0) {
            t->pending_image.revision = 0;
            t->pending_capture_shadow = 0;
            t->pending_record = 0;
            t->pending_trigger = 0;
            store_i32(&t->a_pending, 0);
          }
        }
      }
      atomic_store_explicit(&e->a_record_timing_result, accepted ? LE_OK : LE_ERR_INVALID, memory_order_seq_cst);
      e->record_timing_publish_revision = cmd->timing.revision;
      e->record_timing_publish_pending = 1;
      break;
    }

    /* ---- looper mode (B2a, D4; see le_looper_mode_switch_blocked above).
     * Mode selection is not performance logged. */
    case LE_CMD_SET_LOOPER_MODE: {
      const int32_t m = cmd->presets.mode;
      const int32_t count = cmd->presets.count;
      const int changing = m != load_i32(&e->a_looper_mode);
      /* Validate EVERYTHING against preceding commands before the first
       * stop or setting write. A refused edit cannot strand stopped tracks. */
      if (m >= LE_LOOPER_MODE_MULTI && m <= LE_LOOPER_MODE_FREE &&
          (count == 0 ||
           le_length_presets_check(e, cmd->presets.bars, count) == LE_OK) &&
          (!changing || !le_looper_mode_switch_blocked(e, m))) {
        if (changing) {
          le_song_cancel(e);
          le_song_forget(e);
          le_waits_drop_all(e);
          le_stop_playing(e, frame);
          le_apply_mode_switch(e, m, frame);
        }
        for (int32_t c = 0; c < count; ++c) {
          store_i32(&e->tracks[c].a_length_preset_bars, cmd->presets.bars[c]);
        }
      }
      if (cmd->presets.sequence != 0) {
        atomic_store_explicit(&e->a_clock_commands_applied, cmd->presets.sequence,
                              memory_order_release);
      }
      break;
    }
    /* ---- primary track (B3, D18; see LE_CMD_CROWN_PRIMARY's doc,
     * segno_engine_api.h). Accepted in ANY mode; with a take in Sync/Band it
     * also moves the shared loop (le_crown_apply). Not perf-logged itself,
     * for the same reason as LE_CMD_SET_LOOPER_MODE above: the stops and the
     * new loop length are. */
    case LE_CMD_CROWN_PRIMARY: {
      le_crown_apply(e, cmd->arg_i, frame);
      if (cmd->clock.sequence != 0) {
        atomic_store_explicit(&e->a_clock_commands_applied, cmd->clock.sequence,
                              memory_order_release);
      }
      break;
    }
    /* Once is a setting in every mode. A change during existing playback
     * finishes that pass; it does not demand a fresh full playback lap. */
    case LE_CMD_SET_ONE_SHOT: {
      if (!valid_channel(e, cmd->arg_i)) break;
      le_apply_one_shot(&e->tracks[cmd->arg_i], cmd->arg_f != 0.0f);
      break;
    }
    case LE_CMD_SET_ONE_SHOT_MASK: {
      const uint32_t channels = (uint32_t)cmd->arg_i;
      const uint32_t valid = (1u << e->track_count) - 1u;
      if (channels == 0 || (channels & ~valid) != 0) break;
      for (int32_t c = 0; c < e->track_count; ++c) {
        if (channels & (1u << c)) {
          le_apply_one_shot(&e->tracks[c], cmd->arg_f != 0.0f);
        }
      }
      break;
    }
    /* ---- MIDI clock (Phase C, D15; #1228; see segno_engine_api.h). Not
     * perf-logged, for the same reason as LE_CMD_SET_LOOPER_MODE above. */
    case LE_CMD_SET_CLOCK_SYNC:
      le_clock_sync_apply(e, cmd, frame);
      break;
    /* ---- click + count-in (A2; see the helper block above finalize_master).
     * Not perf-logged: the click never reaches the performance capture (it
     * sums after the perf tap by design), so its configuration is invisible
     * to a replay of the captured performance. Click mode has an explicit
     * callback receipt; output and gain retain their existing validation. */
    case LE_CMD_SET_CLICK_MODE: {
      const int32_t m = cmd->click.mode;
      int accepted = m >= LE_CLICK_OFF && m <= LE_CLICK_PLAY_REC;
      for (int c = 0; c < e->track_count && accepted; ++c) {
        const int state = load_i32(&e->tracks[c].a_state);
        if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) accepted = 0;
      }
      if (accepted) store_i32(&e->a_click_mode, m);
      store_i32(&e->a_click_mode_result, accepted ? LE_OK : LE_ERR_INVALID);
      e->click_mode_publish_revision = cmd->click.revision;
      e->click_mode_publish_pending = 1;
#ifdef LE_NATIVE_TESTS
      if (le_test_click_mode_hook) le_test_click_mode_hook(e, 1);
#endif
      break;
    }
    case LE_CMD_SET_CLICK_OUTPUT:
      atomic_store_explicit(&e->a_click_mask, cmd->trackmask.mask,
                            memory_order_relaxed);
      break;
    case LE_CMD_SET_CLICK_VOLUME: {
      float v = cmd->arg_f;
      /* NaN-rejecting clamp (same rationale as LE_CMD_SET_TEMPO's). */
      if (!(v >= 0.0f)) {
        v = 0.0f;
      } else if (v > LE_MAX_GAIN) {
        v = LE_MAX_GAIN;
      }
      store_f32(&e->a_click_volume_bits, v);
      break;
    }
    case LE_CMD_SET_RECORD_START: {
      const int value = cmd->record_start.value;
      const int kind = cmd->record_start.edit_kind;
      int accepted = (value == -1 || value == 0 || value == 1 || value == 2 || value == 4) &&
          kind >= LE_RECORD_START_COUNT_IN && kind <= LE_RECORD_START_RESTORE;
      for (int c = 0; c < e->track_count && accepted; ++c) {
        const int state = load_i32(&e->tracks[c].a_state);
        if (state == LE_TRACK_RECORDING || state == LE_TRACK_OVERDUBBING) accepted = 0;
      }
      if (accepted) {
        store_i32(&e->a_record_start, value);
        if (kind == LE_RECORD_START_RESTORE ||
            (kind == LE_RECORD_START_COUNT_IN && value > 0) ||
            (kind == LE_RECORD_START_SOUND && value >= 0)) le_cancel_signal_arms(e);
        if (e->count_in_total > 0 && (kind != LE_RECORD_START_SOUND || value < 0))
          le_count_in_reset(e);
      }
      store_i32(&e->a_record_start_result, accepted ? LE_OK : LE_ERR_INVALID);
      e->record_start_publish_revision = cmd->record_start.revision;
      e->record_start_publish_pending = 1;
#ifdef LE_NATIVE_TESTS
      if (le_test_record_start_hook) le_test_record_start_hook(e, 1);
#endif
      break;
    }
    /* ---- track length presets (A6, D17; see the helper block above
     * finalize_master). Not perf-logged, like the tempo grid / click block
     * above — state only, no direct audible effect at the moment it's set. */
    case LE_CMD_SET_LENGTH_PRESETS:
      if (le_length_presets_check(e, cmd->presets.bars,
                                  cmd->presets.count) == LE_OK) {
        for (int32_t c = 0; c < cmd->presets.count; ++c) {
          store_i32(&e->tracks[c].a_length_preset_bars, cmd->presets.bars[c]);
        }
      }
      break;
    case LE_CMD_SET_LENGTH_PRESET: {
      if (!valid_channel(e, cmd->arg_i)) break;
      int32_t bars = (int32_t)cmd->arg_f;
      if (bars < 0) bars = 0;
      if (bars > LE_LENGTH_PRESET_MAX_BARS) bars = LE_LENGTH_PRESET_MAX_BARS;
      store_i32(&e->tracks[cmd->arg_i].a_length_preset_bars, bars);
      break;
    }
    case LE_CMD_SET_TUNER_INPUT: {
      /* Out-of-range disarms rather than clamping: clamping would silently
       * tune a channel the caller did not ask for. */
      int32_t in = cmd->arg_i;
      if (in < 0 || in >= e->in_channels) in = -1;
      store_i32(&e->a_tuner_input, in);
      /* Every arm, move or disarm drops the temporary mute: it belonged to
       * the tuning that just ended, and the caller re-sends it for the new
       * input (#1229). */
      atomic_store_explicit(&e->a_tuner_mute_mask, 0u, memory_order_relaxed);
      /* Reset the analysis state on every change, including a disarm: a
       * window half-full of the previous input would otherwise produce one
       * bogus reading on the new one. */
      e->tuner_fill = 0;
      e->tuner_acc = 0.0f;
      e->tuner_acc_n = 0;
      e->tuner_raw_fill = 0;
      e->tuner_raw_pos = 0;
      /* An in-flight sliced detection is abandoned for the same reason: it is
       * mid-way through a window of the PREVIOUS input. */
      e->tuner_pass.phase = LE_TUNER_PHASE_IDLE;
      store_f32(&e->a_tuner_hz_bits, 0.0f);
      store_f32(&e->a_tuner_conf_bits, 0.0f);
      break;
    }
    case LE_CMD_SET_TUNER_MUTE: {
      /* Owned by the tuner arm: nothing to silence while disarmed. */
      uint32_t mask = 0u;
      if (load_i32(&e->a_tuner_input) >= 0) {
        mask = (uint32_t)cmd->arg_i;
        if (e->in_channels < 32) mask &= (1u << e->in_channels) - 1u;
      }
      atomic_store_explicit(&e->a_tuner_mute_mask, mask, memory_order_relaxed);
      break;
    }
    case LE_CMD_SET_MASTER_GAIN: {
      le_plog_push(e, frame, *cmd);
      float g = cmd->arg_f;
      if (g < 0.0f) g = 0.0f;
      if (g > 1.0f) g = 1.0f;
      store_f32(&e->a_master_gain_bits, g);
      break;
    }
    case LE_CMD_SET_RECORD_OFFSET: {
      const int32_t frames = cmd->arg_i > 0 ? cmd->arg_i : 0;
      store_i32(&e->a_record_offset, frames);
      /* An explicitly set offset (a restored measurement, or a manual override)
       * is a known round-trip, so publish it as a completed measurement — the
       * UI then shows the loaded latency instead of "not measured". */
      /* Not while a measurement runs: DONE would carry that request with a
       * figure it did not measure. A restored figure belongs to no request,
       * so it is published under request 0. */
      if (frames > 0 && !e->lat_active) {
        e->lat_request = 0;
        const int32_t osr = e->sample_rate > 0 ? e->sample_rate : 48000;
        atomic_store_explicit(
            &e->a_latency_ms_bits,
            f64_to_bits((double)frames * 1000.0 / (double)osr),
            memory_order_relaxed);
        le_latency_publish(e, LE_LATENCY_DONE);
      }
      break;
    }
    /* Track + 32-bit mask, carried in the typed `trackmask` union arm. */
    case LE_CMD_SET_INPUT_MASK: {
      const int32_t ch = cmd->trackmask.channel;
      if (!valid_channel(e, ch)) break;
      le_plog_push(e, frame, *cmd);
      const uint32_t valid = e->in_channels >= 32
                                 ? 0xFFFFFFFFu
                                 : ((1u << e->in_channels) - 1u);
      /* A lane can never record from a loopback-excluded channel. The legacy
       * track input mask collapses to lane 0's single input channel: the lowest
       * valid, non-excluded bit (or -1 when none remain). */
      const uint32_t excluded = atomic_load_explicit(
          &e->a_excluded_input_mask, memory_order_relaxed);
      const uint32_t m = cmd->trackmask.mask & valid & ~excluded;
      store_i32(&e->tracks[ch].lanes[0].a_input_channel, le_mask_to_channel(m));
      break;
    }
    case LE_CMD_SET_OUTPUT_MASK: {
      const int32_t ch = cmd->trackmask.channel;
      if (!valid_channel(e, ch)) break;
      le_plog_push(e, frame, *cmd);
      const uint32_t valid = e->out_channels >= 32
                                 ? 0xFFFFFFFFu
                                 : ((1u << e->out_channels) - 1u);
      atomic_store_explicit(&e->tracks[ch].lanes[0].a_output_mask,
                            cmd->trackmask.mask & valid, memory_order_relaxed);
      break;
    }
    /* FX type / count, addressed by (channel, lane) in the typed `fx` / `fxcount`
     * union arms. */
    case LE_CMD_SET_LANE_FX: {
      const int32_t ch = cmd->fx.channel;
      const int32_t lane = cmd->fx.lane;
      const int32_t index = cmd->fx.index;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES ||
          index < 0 || index >= LE_FX_MAX) {
        break;
      }
      le_plog_push(e, frame, *cmd);
      le_lane* ln = &e->tracks[ch].lanes[lane];
      store_i32(&ln->a_fx_type[index], cmd->fx.type);
      le_fx_slot_forget(ln->fx_meta, index);
      /* Reset the entry's DSP state so a freshly engaged effect starts clean. */
      le_fx_entry_reset(&ln->fx, index, cmd->fx.type);
      /* Wet-cache fast path: the published type just moved, so the chain
       * identity did too. The control setter already bumped, but a raw
       * le_engine_post_command bypasses it — this bump covers that hatch. */
      le_lane_fx_gen_bump(ln);
      break;
    }
    case LE_CMD_SET_LANE_FX_COUNT: {
      const int32_t ch = cmd->fxcount.channel;
      const int32_t lane = cmd->fxcount.lane;
      int32_t count = cmd->fxcount.count;
      int32_t pre = cmd->fxcount.pre_count;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES) break;
      le_plog_push(e, frame, *cmd);
      if (count < 0) count = 0;
      if (count > LE_FX_MAX) count = LE_FX_MAX;
      if (pre < 0) pre = 0;
      if (pre > count) pre = count;
      /* The two stores cannot be made atomic together, and NEITHER order is
       * safe for a reader in both directions — count-first lies while the
       * chain shrinks, pre-first lies while it grows. So every reader clamps
       * pre to the count it read alongside it instead (snapshot_lane_fx,
       * le_lane_pre_fx_fingerprint), and a torn pair costs at most one
       * buffer of live fallback. The raw le_engine_post_command hatch reaches
       * this handler too, so the clamps live here as well as in the setter. */
      le_lane* ln = &e->tracks[ch].lanes[lane];
      store_i32(&ln->a_fx_pre_count, pre);
      store_i32(&ln->a_fx_count, count);
      /* Wet-cache fast path: covers the raw-post hatch (see SET_LANE_FX). */
      le_lane_fx_gen_bump(ln);
      break;
    }
    /* ---- multi-lane routing commands ----
     * Each addresses its lane by (channel, lane): SET_LANE_INPUT/OUTPUT carry an
     * int payload (input channel / 32-bit mask) in the `lanei` arm;
     * SET_LANE_VOLUME/MUTE carry a float in the `lanef` arm. */
    case LE_CMD_SET_LANE_INPUT: {
      const int32_t ch = cmd->lanei.channel;
      const int32_t lane = cmd->lanei.lane;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES) break;
      le_plog_push(e, frame, *cmd);
      int32_t in_ch = cmd->lanei.value;
      const uint32_t excluded = atomic_load_explicit(
          &e->a_excluded_input_mask, memory_order_relaxed);
      /* Reject an out-of-range or loopback-excluded channel by recording
       * nothing, so a lane never captures our own output. An instrument
       * source is accepted whatever its slot holds: an empty slot records
       * silence (#1197). */
      if (!le_source_is_instrument(in_ch) &&
          (in_ch < 0 || in_ch >= e->in_channels ||
           (excluded & (1u << in_ch)))) {
        in_ch = -1;
      }
      store_i32(&e->tracks[ch].lanes[lane].a_input_channel, in_ch);
      break;
    }
    case LE_CMD_SET_LANE_OUTPUT: {
      const int32_t ch = cmd->lanei.channel;
      const int32_t lane = cmd->lanei.lane;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES) break;
      le_plog_push(e, frame, *cmd);
      const uint32_t valid = e->out_channels >= 32
                                 ? 0xFFFFFFFFu
                                 : ((1u << e->out_channels) - 1u);
      atomic_store_explicit(&e->tracks[ch].lanes[lane].a_output_mask,
                            (uint32_t)cmd->lanei.value & valid,
                            memory_order_relaxed);
      break;
    }
    case LE_CMD_SET_LANE_VOLUME: {
      const int32_t ch = cmd->lanef.channel;
      const int32_t lane = cmd->lanef.lane;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES) break;
      float v = cmd->lanef.value;
      if (v < 0.0f) v = 0.0f;
      if (v > LE_MAX_GAIN) v = LE_MAX_GAIN;
      e->tracks[ch].lanes[lane].live_level = v;
      le_publish_lane_mix(e, ch, lane, frame, 1, 0);
      break;
    }
    case LE_CMD_SET_LANE_MUTE: {
      const int32_t ch = cmd->lanef.channel;
      const int32_t lane = cmd->lanef.lane;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES) break;
      le_apply_mute_cmd(e, ch, lane, (int)cmd->lanef.value, cmd, frame);
      break;
    }
    case LE_CMD_SET_LANE_PAN: {
      const int32_t ch = cmd->lanef.channel;
      const int32_t lane = cmd->lanef.lane;
      if (!valid_channel(e, ch) || lane < 0 || lane >= LE_MAX_LANES) break;
      float v = cmd->lanef.value;
      if (!(v >= -1.0f)) v = v < -1.0f ? -1.0f : 0.0f; /* NaN -> centre */
      if (v > 1.0f) v = 1.0f;
      e->tracks[ch].lanes[lane].live_pan = v;
      le_publish_lane_mix(e, ch, lane, frame, 0, 1);
      break;
    }
    case LE_CMD_SET_TRACK_SOLO: {
      const int32_t ch = cmd->arg_i;
      if (!valid_channel(e, ch)) break;
      le_plog_push(e, frame, *cmd);
      store_i32(&e->tracks[ch].a_solo, cmd->arg_f != 0.0f ? 1 : 0);
      break;
    }
    /* ---- per-input live monitor ----
     * SET_MONITOR_INPUT carries the input index + enabled bit in the generic
     * { arg_i, arg_f } arm (input-level gate only). The per-lane monitor commands
     * mirror the track lane commands and reuse the same typed arms (fx / fxcount /
     * lanei / lanef); their `channel` field holds the input index. */
    case LE_CMD_SET_MONITOR_INPUT: {
      const int32_t input = cmd->arg_i;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) break;
      le_plog_push(e, frame, *cmd);
      const uint32_t excluded = atomic_load_explicit(
          &e->a_excluded_input_mask, memory_order_relaxed);
      /* A loopback-excluded input is never monitored (it carries our output);
       * instrument sources (#1197) have no loopback bit. */
      const int on = (input < LE_MAX_CHANNELS && (excluded & (1u << input)))
                         ? 0
                         : (cmd->arg_f != 0.0f);
      store_i32(&e->monitors[input].a_enabled, on);
      break;
    }
    case LE_CMD_SET_MONITOR_INPUT_FX: {
      const int32_t input = cmd->fx.channel; /* `channel` holds the input index */
      const int32_t index = cmd->fx.index;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS || index < 0 ||
          index >= LE_FX_MAX) {
        break;
      }
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_FX,
          .fx = {input, LE_PLOG_LANE_INPUT, index, cmd->fx.type}});
      le_monitor_input* m = &e->monitors[input];
      store_i32(&m->a_fx_type[index], cmd->fx.type);
      le_fx_slot_forget(m->fx_meta, index);
      /* Reset the entry's DSP state so a freshly engaged effect starts clean. */
      le_fx_entry_reset(&m->fx, index, cmd->fx.type);
      break;
    }
    case LE_CMD_SET_MONITOR_INPUT_FX_COUNT: {
      const int32_t input = cmd->fxcount.channel;
      int32_t count = cmd->fxcount.count;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) break;
      if (count < 0) count = 0;
      if (count > LE_FX_MAX) count = LE_FX_MAX;
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_FX_COUNT,
          .fxcount = {input, LE_PLOG_LANE_INPUT, count, count}});
      store_i32(&e->monitors[input].a_fx_count, count);
      /* A chain set up entry by entry has no split: a take records all of
       * it (#1741); a recipe carries one. */
      store_i32(&e->heard_mon_pre[input], count);
      break;
    }
    /* ---- Track-stage + output bus chains ----
     * The bus twins of the lane/monitor FX cases above — same typed arms,
     * same lockstep DSP reset on a type change. A track's chain logs under
     * the lane codes with lane -1 (SEG-362); output chains log their edits
     * for selected-destination performance reconstruction. */
    case LE_CMD_SET_TRACK_FX: {
      const int32_t ch = cmd->fx.channel;
      const int32_t index = cmd->fx.index;
      if (!valid_channel(e, ch) || index < 0 || index >= LE_FX_MAX) break;
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_FX,
          .fx = {ch, LE_PLOG_LANE_TRACK, index, cmd->fx.type}});
      le_fx_bus* b = &e->tracks[ch].bus;
      store_i32(&b->a_fx_type[index], cmd->fx.type);
      le_fx_slot_forget(b->fx_meta, index);
      /* Reset the entry's DSP state so a freshly engaged effect starts clean. */
      le_fx_entry_reset(&b->fx, index, cmd->fx.type);
      break;
    }
    case LE_CMD_SET_TRACK_FX_COUNT: {
      const int32_t ch = cmd->fxcount.channel;
      int32_t count = cmd->fxcount.count;
      int32_t pre = cmd->fxcount.pre_count;
      if (!valid_channel(e, ch)) break;
      if (count < 0) count = 0;
      if (count > LE_FX_MAX) count = LE_FX_MAX;
      if (pre < 0) pre = 0;
      if (pre > count) pre = count;
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_FX_COUNT,
          .fxcount = {ch, LE_PLOG_LANE_TRACK, count, pre}});
      /* Every reader clamps pre to the count it read alongside it — see the
       * lane handler for why neither store order is tear-safe. */
      store_i32(&e->tracks[ch].bus.a_fx_pre_count, pre);
      store_i32(&e->tracks[ch].bus.a_fx_count, count);
      break;
    }
    case LE_CMD_SET_ALL_TRACKS_FX: {
      const int32_t index = cmd->fx.index;
      if (index < 0 || index >= LE_FX_MAX) break;
      store_i32(&e->all_tracks.a_fx_type[index], cmd->fx.type);
      le_fx_slot_forget(e->all_tracks.fx_meta, index);
      /* One config, one instance per bus: every instance's DSP state resets,
       * or a destination would keep the previous effect's filter memory. */
      for (int k = 0; k < LE_MAX_OUTPUT_BUSES; ++k) {
        le_fx_entry_reset(&e->all_tracks_fx[k], index, cmd->fx.type);
      }
      break;
    }
    case LE_CMD_SET_ALL_TRACKS_FX_COUNT: {
      int32_t count = cmd->fxcount.count;
      if (count < 0) count = 0;
      if (count > LE_FX_MAX) count = LE_FX_MAX;
      store_i32(&e->all_tracks.a_fx_count, count);
      break;
    }
    case LE_CMD_SET_OUTPUT_FX: {
      const int32_t bus = cmd->fx.channel;
      const int32_t index = cmd->fx.index;
      if (bus < 0 || bus >= LE_MAX_OUTPUT_BUSES) break;
      if (index < 0 || index >= LE_FX_MAX) break;
      le_plog_push(e, frame, *cmd);
      store_i32(&e->outputs[bus].fx.a_fx_type[index], cmd->fx.type);
      le_fx_slot_forget(e->outputs[bus].fx.fx_meta, index);
      /* As a recipe renews a slot (le_fx_entry_renew), so perf_render can
       * answer every logged output type the one way. */
      le_fx_entry_renew(&e->outputs[bus].fx.fx, index, cmd->fx.type,
                        index < load_i32(&e->outputs[bus].fx.a_fx_count));
      break;
    }
    case LE_CMD_SET_OUTPUT_FX_COUNT: {
      const int32_t bus = cmd->fxcount.channel;
      if (bus < 0 || bus >= LE_MAX_OUTPUT_BUSES) break;
      int32_t count = cmd->fxcount.count;
      if (count < 0) count = 0;
      if (count > LE_FX_MAX) count = LE_FX_MAX;
      le_plog_push(e, frame, *cmd);
      store_i32(&e->outputs[bus].fx.a_fx_count, count);
      break;
    }
    case LE_CMD_SET_OUTPUT_LEVEL: {
      const int32_t bus = cmd->lanef.channel;
      if (bus < 0 || bus >= LE_MAX_OUTPUT_BUSES) break;
      le_plog_push(e, frame, *cmd);
      float v = cmd->lanef.value;
      if (!(v >= 0.0f)) v = 0.0f;
      if (v > 1.0f) v = 1.0f;
      store_f32(&e->outputs[bus].a_level_bits, v);
      break;
    }
    case LE_CMD_SET_OUTPUT_MUTE: {
      const int32_t bus = cmd->lanef.channel;
      if (bus < 0 || bus >= LE_MAX_OUTPUT_BUSES) break;
      le_plog_push(e, frame, *cmd);
      store_i32(&e->outputs[bus].a_muted, cmd->lanef.value != 0.0f ? 1 : 0);
      break;
    }
    case LE_CMD_SET_OUTPUT_MONO: {
      const int32_t bus = cmd->lanef.channel;
      if (bus < 0 || bus >= LE_MAX_OUTPUT_BUSES) break;
      le_plog_push(e, frame, *cmd);
      store_i32(&e->outputs[bus].a_mono, cmd->lanef.value != 0.0f ? 1 : 0);
      break;
    }
    case LE_CMD_SET_OUTPUT_BALANCE: {
      const int32_t bus = cmd->lanef.channel;
      if (bus < 0 || bus >= LE_MAX_OUTPUT_BUSES) break;
      le_plog_push(e, frame, *cmd);
      le_store_pan(&e->outputs[bus].a_balance_bits,
                   &e->outputs[bus].a_bal_gl_bits,
                   &e->outputs[bus].a_bal_gr_bits, cmd->lanef.value);
      break;
    }
    case LE_CMD_CUT_SOUND:
      le_plog_push(e, frame, *cmd);
      handle_cut_sound(e, frame);
      break;
    /* Backing player (#1200): never perf-logged — the backing reaches the
     * capture only as audio on the captured bus, never stems. */
    case LE_CMD_BACKING_LOAD:
    case LE_CMD_BACKING_STAGE_NEXT:
    case LE_CMD_BACKING_CLEAR:
    case LE_CMD_BACKING_TRANSPORT:
    case LE_CMD_BACKING_SEEK:
      le_backing_apply(e, cmd);
      break;
    /* Audition (#1178): never perf-logged, never in any capture. */
    case LE_CMD_AUDITION_START:
    case LE_CMD_AUDITION_STOP:
      le_audition_apply(e, cmd);
      break;
    case LE_CMD_INSTRUMENT_RESET:
    case LE_CMD_SET_NOTES_ROOM:
      le_instruments_apply_command(e, cmd);
      break;
    case LE_CMD_SET_MONITOR_INPUT_OUTPUT: {
      const int32_t input = cmd->trackmask.channel;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) break;
      le_plog_push(e, frame, *cmd);
      const uint32_t valid = e->out_channels >= 32
                                 ? 0xFFFFFFFFu
                                 : ((1u << e->out_channels) - 1u);
      atomic_store_explicit(&e->monitors[input].a_output_mask,
                            cmd->trackmask.mask & valid, memory_order_relaxed);
      break;
    }
    case LE_CMD_SET_MONITOR_INPUT_VOLUME: {
      const int32_t input = cmd->arg_i;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) break;
      le_plog_push(e, frame, *cmd);
      float v = cmd->arg_f;
      if (v < 0.0f) v = 0.0f;
      if (v > LE_MAX_GAIN) v = LE_MAX_GAIN;
      store_f32(&e->monitors[input].a_vol_bits, v);
      break;
    }
    case LE_CMD_SET_MONITOR_INPUT_MUTE: {
      const int32_t input = cmd->arg_i;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) break;
      le_plog_push(e, frame, *cmd);
      store_i32(&e->monitors[input].a_muted, cmd->arg_f != 0.0f ? 1 : 0);
      break;
    }
    case LE_CMD_SET_MONITOR_INPUT_PAN: {
      const int32_t input = cmd->lanef.channel;
      if (input < 0 || input >= LE_MAX_MONITORED_INPUTS) break;
      le_plog_push(e, frame, *cmd);
      le_store_pan(&e->monitors[input].a_pan_bits,
                   &e->monitors[input].a_pan_gl_bits,
                   &e->monitors[input].a_pan_gr_bits, cmd->lanef.value);
      break;
    }
    case LE_CMD_SET_OUTPUT_ENABLED: {
      const int32_t output = cmd->arg_i;
      if (output < 0 || output >= LE_MAX_CHANNELS) break;
      le_plog_push(e, frame, *cmd);
      /* Structural gate: set/clear the output's bit. Stored masks are untouched
       * (D6), so re-enabling restores the routing. A bit for an output beyond the
       * device channel count is stored but never sounded (the mix iterates only
       * [0, ch_out)). */
      uint32_t mask = atomic_load_explicit(&e->a_output_enabled_mask,
                                           memory_order_relaxed);
      if (cmd->arg_f != 0.0f) {
        mask |= (1u << output);
      } else {
        mask &= ~(1u << output);
      }
      atomic_store_explicit(&e->a_output_enabled_mask, mask,
                            memory_order_relaxed);
      break;
    }
    /* Performance-recording capture: zero-payload — the control thread already
     * published the ring set + frozen config directly into e->perf (see
     * segno_engine_api.h's LE_CMD_PERF_ARM doc) before pushing this command,
     * so applying it is just flipping the audio-thread-local mirror plus the
     * atomic the snapshot reads. */
    case LE_CMD_PERF_ARM:
      /* Callback telemetry (#722): the armed window starts HERE, on the audio
       * thread, at the exact callback the taps go live on — not at whatever
       * later moment the control thread would have got to it. Cleared before
       * the flag flips so this callback's own span (recorded at the end of
       * le_engine_process, after this drain) already lands inside it. */
      le_cb_timing_reset_armed(&e->cb_timing);
      {
        const int bus = e->perf.master_out_ch[0] / 2;
        le_engine_get_output_fx_snapshot(e, bus, &e->perf.output_fx);
        e->perf.output_level = load_f32(&e->outputs[bus].a_level_bits);
        e->perf.output_muted = load_i32(&e->outputs[bus].a_muted);
        e->perf.output_enabled_mask = atomic_load_explicit(&e->a_output_enabled_mask, memory_order_relaxed);
      }
      /* Provenance at arm (#1143): whatever is live now is the arm snapshot's
       * (image 0); anything that becomes live later goes through
       * perf.slot_image. An EMPTY track has no source until a slot is mixed.
       * A slot whose table entry is already nonzero was swapped in between
       * le_perf_arm (which zeroed the table) and this apply: the arm snapshot
       * predates it, so it is left unresolved (-1) and rule 1 logs its 322 at
       * the first mixed frame. Acquire on a_live pairs with that publish so a
       * seen swap implies a seen entry. */
      for (int t = 0; t < e->track_count; ++t) {
        le_track* tr = &e->tracks[t];
        tr->perf_source_slot = -1;
        tr->perf_source_id = 0;
        if (load_i32(&tr->a_state) == LE_TRACK_EMPTY) continue;
        const int32_t live = atomic_load_explicit(&tr->lanes[0].a_live,
                                                  memory_order_acquire);
        if (atomic_load_explicit(&e->perf.slot_image[t][live],
                                 memory_order_relaxed) == 0) {
          tr->perf_source_slot = live;
          /* The renderer sounds the arm image, so a track stopped at arm
           * logs its Stop at capture frame 0 (#1170). */
          tr->perf_source_state = LE_TRACK_PLAYING;
        }
      }
      memset(e->perf.lane_fx_logged, 0, sizeof(e->perf.lane_fx_logged));
      e->perf.track_fx_logged = 0;
      e->perf.input_fx_logged = 0;
      memset(e->perf.input_gain, 0, sizeof(e->perf.input_gain));
      e->perf.input_open = e->perf.input_runs = 0;
      e->perf.gate_step = le_gate_step_size(e->sample_rate);
      e->perf.armed = 1;
      atomic_store_explicit(&e->a_perf_armed, 1, memory_order_release);
      le_heard_perf_armed(e); /* #1713: every lane's source is logged again */
      le_live_perf_armed(e);  /* SEG-125: and the live track */
      /* A performance arm ends a Library preview (#1178): the take starts
       * with the rig alone sounding. */
      le_audition_clear(e);
      /* Transport fact (#262): the master loop phase at THIS frame — capture
       * frame 0 (le_perf_arm reset a_perf_frames to 0 before posting this
       * command, so `frame` is 0 here). Logged AFTER e->perf.armed flips so
       * le_plog_push does not no-op. This is the exact anchor the offline
       * renderer's arm image needs; the control thread's armSnapshot.clockFrame
       * was sampled an unbounded I/O gap earlier and is race-stale. Carries the
       * loop iteration too, so a multi-loop arm image's sub-cycle is resolved
       * (#260). Free/Song or armed-from-silence: clock.length == 0, so all
       * three fields read 0 (no master phase to anchor). */
      le_plog_push(e, frame,
                   (le_command){.code = LE_PLOG_PERF_ARMED,
                                .perf_arm = {
                                    .position = e->clock.position,
                                    .master_len = e->clock.length,
                                    .iteration = (int32_t)e->loop_iteration,
                                    /* the FX clock at capture frame 0
                                     * (events.log version 13, #941) */
                                    .fx_clock = e->fx_clock_base,
                                }});
      /* The chains' musical time at capture frame 0 (version 14), logged
       * with the arm's own facts. */
      {
        const int32_t mode = load_i32(&e->a_looper_mode);
        e->fx_tempo_log = 1;
        e->fx_chords_logged = 0; /* what a render starts on */
        (void)le_fx_tempo_tick(e, e->fx_clock_base, frame,
                         mode == LE_LOOPER_MODE_FREE ||
                             mode == LE_LOOPER_MODE_SONG);
      }
      /* The level and the place of each captured input at capture frame 0
       * (version 31); every change logs again. */
      for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
        if (!(e->perf.input_mask & (UINT64_C(1) << c))) continue;
        const le_monitor_input* m = &e->monitors[c];
        le_plog_push(e, frame, (le_command){
            .code = LE_CMD_SET_MONITOR_INPUT_VOLUME,
            .arg_i = c, .arg_f = load_f32(&m->a_vol_bits)});
        le_plog_push(e, frame, (le_command){
            .code = LE_CMD_SET_MONITOR_INPUT_PAN,
            .lanef = {c, 0, load_f32(&m->a_pan_bits)}});
      }
      for (int t = 0; t < e->track_count; ++t) {
        le_fade_log(e, t, frame);
        /* The lanes the track mixes at capture frame 0 (#1824, events.log
         * 17); every change logs again (le_apply_routing). */
        le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_COUNT,
          .lanei = {t, 0, le_lanes_active(&e->tracks[t])}});
        le_track* tr = &e->tracks[t];
        if (load_i32(&tr->a_state) != LE_TRACK_EMPTY) le_gate_log(e, t, frame);
        /* A track already reversed at arm logs its direction and the index
         * capture frame 0 reads (#1162); forward is the renderer's default. */
        if (tr->head.reversed) {
          le_reverse_log(e, tr, frame, (int32_t)le_track_read_index(e, tr), 0);
        }
        /* ...and a track not at 1x its rate and exact index (#1179). */
        if (tr->head.rate != 1.0) {
          le_speed_log(e, tr, frame, le_track_read_index(e, tr), 0);
        }
        le_track_bridge* tb = le_track_bridge_of(e, tr);
        if (tr->src_ent[0] != NULL || tb->on) { /* a render; the bridge */
          le_source_len_log(e, tr, frame);
          le_transpose_log(e, tr, frame, 0);
          /* The renderer lays a bridge's grains on the head at capture
           * frame 0; the callback lays them again here so the two agree. */
          for (int l = 0; l < LE_MAX_LANES; ++l) tb->lane[l].live = 0;
        }
        /* ...and one playing its take over another span (#1179 Part 4a). */
        int32_t len;
        (void)le_track_song_position(e, tr, &len);
        const int32_t play = le_track_play_len(e, tr);
        tr->log_play_len = 0;
        if (play != len) {
          le_span_log(e, tr, frame, play, le_track_read_index(e, tr), 0);
        }
      }
      break;
    case LE_CMD_PERF_DISARM: {
      int32_t stop = cmd->arg_i;
      if (!atomic_compare_exchange_strong_explicit(
              &e->perf.a_stop, &stop, 0, memory_order_acq_rel,
              memory_order_relaxed)) {
        break; /* taken back: the take goes on */
      }
      for (int32_t c = 0; c < e->track_count; ++c) {
        le_dub_cut(e, &e->tracks[c], LE_CUT_RUNS);
      }
      /* Stop touching the rings for good before le_perf_disarm's quiescent
       * wait starts counting buffer boundaries. */
      e->perf.armed = 0;
      atomic_store_explicit(&e->a_perf_armed, 0, memory_order_release);
      break;
    }
    case LE_CMD_COMMIT_SESSION: {
      const int32_t base = cmd->session.base_frames;
      const int32_t beats = cmd->session.loop_beats;
      const int32_t mode = load_i32(&e->a_looper_mode);
      if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) {
        /* Free and Song (SEG-108): no shared loop. The master clock stays
         * dormant, the invariant every Free/Song path relies on, so a base
         * posted raw (le_engine_post_command) is refused here as the control
         * wrapper refuses it. Each imported take is parked STOPPED on its own
         * clock at its own length, as a mode switch into Free re-clocks a
         * recorded one (le_apply_mode_switch): one lap, no division, no
         * span, and on lap 0, since there is no shared lap to keep. */
        if (base != 0 || beats != 0) break;
        le_tempo_latch(e); /* no shared clock: nothing recorded against one */
        for (int32_t t = 0; t < e->track_count; ++t) {
          le_track* tr = &e->tracks[t];
          if (load_i32(&tr->a_state) != LE_TRACK_EMPTY) continue;
          const int32_t len = load_i32(&tr->lanes[0].a_len);
          if (len <= 0) continue;
          store_i32(&tr->a_import_span, 0);
          store_i32(&tr->a_import_anchor, 0);
          le_span_set(tr, 0);
          le_reset_track_playback(tr);
          le_loop_clock_set_length(&tr->free_clock, len);
          tr->free_iteration = 0;
          store_i32(&tr->a_multiple, 1);
          store_i32(&tr->a_sync_divisor, 0);
          le_track_anchor_set(tr, 0);
          le_head_follow(e, tr, frame, 0);
          le_track_park_head_logged(e, tr, frame);
          store_i32(&tr->a_state, LE_TRACK_STOPPED);
          e->wait[t].alone = 0;
        }
        le_time_all(e);
        le_primary_reconcile(e);
        break;
      }
      if (base <= 0 || beats < 0 || beats > INT32_MAX / 15) break;
      /* Establish the master loop and park every imported track (EMPTY with a
       * loaded length) at its whole-loop multiple. The PCM and per-track length
       * were written by le_engine_import_track before this command was posted,
       * so they are visible here (the ring publishes them release/acquire).
       * This IS the "loop length locked" transport fact for the import path
       * (the other call site is finalize_master, for the live-record path) —
       * logged as that semantic fact, not a redundant raw copy of this
       * command, so a downstream consumer never needs to know which path
       * established the length. */
      le_plog_push(
          e, frame,
          (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED, .arg_i = base});
      le_back_laps_move(e, 0, base);
      le_loop_clock_set_length(&e->clock, base);
      e->loop_iteration = 0;
      store_i32(&e->a_master_len, base);
      /* Restore the actual saved grid, including an explicitly grid-free
       * loop, a beat count whose derived BPM reached the tempo clamp, and a
       * sub-bar loop a Divide left (#1168). */
      le_restore_musical_grid(e, beats);
      le_tempo_latch(e); /* committed takes are at the tempo in force */
      for (int32_t t = 0; t < e->track_count; ++t) {
        le_track* tr = &e->tracks[t];
        if (load_i32(&tr->a_state) != LE_TRACK_EMPTY) continue;
        const int32_t len = load_i32(&tr->lanes[0].a_len);
        if (len <= 0) continue;
        /* A take a Session saved with a span (#1179 Part 4b) laps over that
         * span on the recorded clock and keeps it for the next retime. */
        const int32_t span = load_i32(&tr->a_import_span);
        store_i32(&tr->a_import_span, 0);
        if (span > 0 && span != base) {
          /* Read at its own rate over the span: whole laps of it, never a
           * Sync division (its head wraps at its own length). */
          le_span_set(tr, span);
          int32_t k = len / span;
          if (k < 1) k = 1;
          store_i32(&tr->a_multiple, k);
          store_i32(&tr->a_sync_divisor, 0);
        } else {
          /* The control wrapper refused any other length; a raw post that
           * slipped one through leaves the track unpublished (#1168). */
          if (!le_session_length_fits(base, len)) continue;
          le_span_set(tr, 0);
          /* A saved base/2 track is the Sync division it was
           * (#1168, closing the B5c gap a Divide would otherwise expose);
           * any other length is the whole multiple it always was. */
          le_restore_multiple_or_divisor(tr, base, len);
        }
        /* The lap it was played on, as the Session saved it (#854). */
        le_track_anchor_set(tr, load_i32(&tr->a_import_anchor));
        store_i32(&tr->a_import_anchor, 0);
        /* Parked at the loop head, so a Play in this same drain starts at
         * the lap start of an installed direction (#1162). */
        le_reset_track_playback(tr);
        le_head_follow(e, tr, frame, 0); /* its span's rate (#1179 4b) */
        le_track_park_head_logged(e, tr, frame); /* its anchor (#854) */
        store_i32(&tr->a_state, LE_TRACK_STOPPED);
        e->wait[t].alone = 0;
      }
      le_time_all(e);
      /* A session that saved no crown still gets one: its lowest recorded
       * track. A saved crown is pushed by the control thread before or
       * after this and wins either way (reconcile never moves a live crown). */
      le_primary_reconcile(e);
      break;
    }
    default:
      break;
  }
}

/* Resolves a captured latency measurement: cross-correlates the input-magnitude
 * envelope (lat_buf) with the emitted pulse — a length-M boxcar — via a sliding
 * sum, and publishes the peak lag as the round-trip record offset. Integrating
 * over the whole pulse locks onto the sustained echo and rejects the brief
 * crosstalk/noise a first-over-threshold test mis-locked onto. Audio-thread,
 * one-shot at end of capture; bounded (<= lat_buf_cap iterations). */
static void le_latency_resolve(le_engine* e, int sr) {
  const int32_t m = sr / LE_LATENCY_PULSE_DIV; /* pulse length in frames */
  const int32_t n = e->lat_buf_pos;            /* frames captured */
  if (e->lat_buf == NULL || n <= m) {
    le_latency_publish(e, LE_LATENCY_TIMEOUT);
    return;
  }
  double window = 0.0;
  for (int32_t i = 0; i < m; ++i) window += e->lat_buf[i];
  double best = window;
  double total = window;
  int32_t best_lag = 0;
  int32_t count = 1;
  for (int32_t lag = 1; lag + m <= n; ++lag) {
    window += e->lat_buf[lag + m - 1] - e->lat_buf[lag - 1];
    total += window;
    ++count;
    if (window > best) {
      best = window;
      best_lag = lag;
    }
  }
  const double avg = total / (double)count;
  /* The echo's correlation peak must stand clearly above the baseline — a
   * level-independent test that works for weak loopback levels; the floor,
   * a small fraction of the burst's own level, rejects pure silence. */
  if (best < (double)LE_LATENCY_PEAK_RATIO * avg ||
      best / (double)m < (double)LE_LATENCY_FLOOR_RATIO * (double)e->lat_amp) {
    le_latency_publish(e, LE_LATENCY_TIMEOUT);
    return;
  }
  store_i32(&e->a_record_offset, best_lag);
  atomic_store_explicit(&e->a_latency_ms_bits,
                        f64_to_bits((double)best_lag * 1000.0 / (double)sr),
                        memory_order_relaxed);
  le_latency_publish(e, LE_LATENCY_DONE);
}

/* ---- per-frame steps of le_engine_process ----
 *
 * Each is `static inline` so the compiler folds it back into the per-frame loop
 * with no call overhead — the decomposition is for readability and unit-testing
 * (engine_internal.h can expose thin wrappers), not a structural change to the
 * hot path. They run in the order called in le_engine_process: the additive mix
 * is already in `out[f*ch_out + c]` when master_bus_frame runs. */

/* The same push for the master capture from a bus's pair before its level
 * (slice 3b): the default tap, so the PA's level does not reach the take. */
/* A capture ring could not take this frame: count it, and keep the earliest
 * frame any ring dropped (#1198). Nothing is recorded once the take stopped. The take ends there, so nothing queued after
 * it may follow a hole. The audio thread is the only writer; the RELEASE add
 * of a_perf_frames at the end of the block publishes it to the drain. */
static inline void perf_note_drop(le_engine* e) {
  /* A take that already stopped (the reserve, a failed write) drains no
   * more: a full ring then is not a drop of the take, and recording one
   * would claim a slow-storage stop it never had. One relaxed load, on the
   * failure path only. */
  if (atomic_load_explicit(&e->a_perf_stop_reason, memory_order_relaxed) !=
      LE_PERF_STOP_NONE) {
    return;
  }
  atomic_fetch_add_explicit(&e->a_perf_overruns, 1u, memory_order_relaxed);
  if (e->perf.tap_frame < atomic_load_explicit(&e->a_perf_first_drop_frame,
                                               memory_order_relaxed)) {
    atomic_store_explicit(&e->a_perf_first_drop_frame, e->perf.tap_frame,
                          memory_order_relaxed);
  }
}

static inline void perf_push_master(le_engine* e, const float s[2]) {
  if (!e->perf.armed) return;
  if (!le_audio_ring_push_frame(&e->perf.master_ring, s,
                                (size_t)e->perf.master_channels)) {
    perf_note_drop(e);
  }
}

static inline void perf_tap_master_pair(le_engine* e, int bus, float l,
                                        float r) {
  /* master_out_ch is the enabled channel(s) of this pair, frozen at arm: a
   * mono capture may be the pair's right channel. */
  const float s[2] = {e->perf.master_out_ch[0] == 2 * bus ? l : r, r};
  perf_push_master(e, s);
}

static inline void snapshot_bus_fx(le_engine* e, le_fx_bus* b,
                                   int32_t* bus_fx_count,
                                   int32_t* bus_fx_pre_count,
                                   int32_t bus_fx_type[LE_FX_MAX],
                                   float bus_fx_params[LE_FX_MAX][LE_FX_PARAMS],
                                   int32_t bus_fx_enabled[LE_FX_MAX],
                                   int* bus_has_fx, int32_t log_code,
                                   int32_t log_owner, uint64_t log_frame);


static inline void snapshot_output_bus(le_engine* e, le_output_bus* ob,
                                       int bus, int ch_out,
                                       uint32_t out_enabled,
                                       le_obus_snap* sn, uint64_t log_frame) {
  int32_t unused_pre = 0; /* an output chain is wholly Post */
  snapshot_bus_fx(e, &ob->fx, &sn->fx_count, &unused_pre, sn->fx_type,
                  sn->fx_params, sn->fx_enabled, &sn->has_fx,
                  LE_PLOG_SET_OUTPUT_FX_PARAM, bus, log_frame);
  sn->level = load_f32(&ob->a_level_bits);
  sn->muted = load_i32(&ob->a_muted);
  sn->mono = load_i32(&ob->a_mono);
  sn->gl = load_f32(&ob->a_bal_gl_bits);
  sn->gr = load_f32(&ob->a_bal_gr_bits);
  const int c0 = 2 * bus;
  sn->en_l = (out_enabled & (1u << c0)) != 0;
  sn->en_r = c0 + 1 < ch_out && (out_enabled & (1u << (c0 + 1))) != 0;
  sn->active = sn->has_fx || sn->level != 1.0f || sn->muted || sn->mono ||
               sn->gl != 1.0f || sn->gr != 1.0f;
}

/* What stops a bad sample at an output (SEG-73): a NaN or an infinity plays
 * as silence and marks the output. */
static inline float obus_finite(float x, int bus, uint32_t* faults) {
  if (isfinite(x)) return x;
  *faults |= 1u << bus;
  return 0.0f;
}

/* The same for a bus at its defaults, whose samples are already in the output
 * buffer. Each channel is on its own: nothing links the two jacks here. */
static inline void output_bus_guard_plain(float* out, uint32_t f, int ch_out,
                                          int bus, uint32_t* faults) {
  float* o = out + (size_t)f * (size_t)ch_out + 2 * bus;
  o[0] = obus_finite(o[0], bus, faults);
  if (2 * bus + 1 < ch_out) o[1] = obus_finite(o[1], bus, faults);
}

static inline int32_t obus_wait_left(int32_t wait, uint32_t frames) {
  return wait > (int64_t)frames ? wait - (int32_t)frames : 0;
}

/* Ends the block for one bus (SEG-73). [faulted]: it had a bad sample, which
 * its chain was never handed. An effect that went bad by itself
 * (le_fx_state.broken) keeps the NaN for good, so that one starts again from
 * silence, as Cut all sound does to all of them. Clearing its delay memory is
 * expensive, so an effect that breaks again waits LE_BUS_FAULT_WAIT_MS and
 * plays silence until then; a lasting fault is counted at the same pace. */
#define LE_BUS_FAULT_WAIT_MS 100
static void output_bus_guard_end(le_output_bus* ob, int faulted, int sr,
                                 int fx_cap, uint32_t frames) {
  const int32_t wait = (int32_t)((int64_t)sr * LE_BUS_FAULT_WAIT_MS / 1000);
  ob->fault_wait = obus_wait_left(ob->fault_wait, frames);
  ob->reset_wait = obus_wait_left(ob->reset_wait, frames);
  const uint64_t broken = ob->fx.fx.broken;
  ob->fx.fx.broken = 0; /* one left waiting marks itself again */
  if (broken != 0 && ob->reset_wait == 0) {
    for (int s = 0; s < LE_FX_MAX; ++s) {
      if (broken >> s & 1u) {
        le_fx_state_clear_tails_range(&ob->fx.fx, ob->fx.a_fx_type, s, s + 1,
                                      fx_cap);
      }
    }
    ob->reset_wait = wait;
    atomic_fetch_add_explicit(&ob->a_fault_count, 1u, memory_order_relaxed);
  } else if (faulted && ob->fault_wait == 0) {
    ob->fault_wait = wait;
    atomic_fetch_add_explicit(&ob->a_fault_count, 1u, memory_order_relaxed);
  }
}

/* One output bus for one frame (slice 3b): the
 * non-finite check (SEG-73: a bad sample becomes silence), its chain over the
 * pair, the pre-level performance tap when it is the captured bus, then Mono or
 * balance, level and mute. Runs after every source summed onto the outputs,
 * before the global master gain and limiter. A disabled channel of the pair
 * is never written, and Mono averages the enabled channels only, so a pair
 * with one jack disabled keeps its level. The pair is read without that gate
 * because nothing sums into a disabled channel anyway (the frame starts
 * zeroed and every source masks by out_enabled), so the two are equivalent
 * and this is the shorter one.
 *
 * That upstream masking is also why the capture tap below and the jack gate
 * interact the way they do: disabling an output is the ROUTING GRAPH
 * (le_engine_set_output_enabled), so nothing reaches that channel and a take
 * capturing this bus loses it too; the bus MUTE is a gain applied after the
 * tap, so it never reaches the take. Two PA-side controls, deliberately
 * different, pinned by test_perf_capture_first_bus_with_enabled_channel. A
 * single-channel last bus processes its channel as l == r. */
static inline void output_bus_frame(le_engine* e, float* out, uint32_t f,
                                    int ch_out, int sr, int fx_cap, int bus,
                                    const le_obus_snap* sn, int tap_here,
                                    uint32_t* faults) {
  float* o = out + (size_t)f * (size_t)ch_out;
  const int c0 = 2 * bus;
  const int c1 = c0 + 1 < ch_out ? c0 + 1 : -1;
  float l = obus_finite(o[c0], bus, faults);
  float r = c1 >= 0 ? obus_finite(o[c1], bus, faults) : l;
  if (sn->has_fx) {
    fx_apply_chain(&e->outputs[bus].fx.fx, sr, fx_cap, &l, &r, sn->fx_count,
                   sn->fx_type, sn->fx_params, sn->fx_enabled);
    l = obus_finite(l, bus, faults);
    r = obus_finite(r, bus, faults);
  }
  if (tap_here) {
    const float gain = e->perf.follow_output ? (sn->muted ? 0.0f : sn->level) : 1.0f;
    perf_tap_master_pair(e, bus, l * gain, r * gain);
  }
  if (sn->mono) {
    const int n = (sn->en_l ? 1 : 0) + (sn->en_r ? 1 : 0);
    const float mid = n == 2 ? 0.5f * (l + r) : (sn->en_l ? l : r);
    l = mid;
    r = mid;
  } else {
    l *= sn->gl;
    r *= sn->gr;
  }
  if (sn->muted) {
    l = 0.0f;
    r = 0.0f;
  } else if (sn->level != 1.0f) {
    l *= sn->level;
    r *= sn->level;
  }
  if (sn->en_l) o[c0] = l;
  if (c1 >= 0 && sn->en_r) o[c1] = r;
}

/* One-pole coefficient for a `seconds` time constant at `sr`, as one
 * definition for the limiter's attack and release.
 *
 * It SATURATES: below 1/seconds samples per second the coefficient would
 * exceed 1.0 and is clamped there, which is a one-sample jump, i.e. no
 * smoothing at all. For the 2 ms attack that threshold is 500 Hz, so every
 * real rate is far clear of it, but several native fixtures configure the
 * engine at sr=4 or sr=1000, and a test written at the low end cannot observe
 * smoothing however the coefficient is spelled. */
static inline float le_one_pole_coeff(float seconds, float sr) {
  if (seconds <= 0.0f || sr <= 0.0f) return 1.0f;
  const float c = 1.0f / (seconds * sr);
  return c > 1.0f ? 1.0f : c;
}

/* Master bus for one output frame: global gain, then the feed-forward peak
 * limiter (peak hold, smoothed attack, smooth release, brickwall backstop;
 * bit-transparent below the ceiling), then output metering. Accumulates
 * *out_sumsq and tracks *frame_out_peak (both start at the caller's per-block /
 * per-frame seed). `lim_hold` is the hold window in frames (>= 1). */
static inline LE_AUDIO_HOT_AT(4) void master_bus_frame(le_engine* e, float* out, uint32_t f,
                                    int ch_out, float master_gain, int limiter_on,
                                    float limiter_ceiling, int32_t lim_hold,
                                    float lim_attack, float lim_release,
                                    float* out_sumsq, float* frame_out_peak,
                                    float* out_peak_ch) {
  /* Apply the global master gain post-mix, before metering and the loop-viz
   * tap, so meters and the waveform reflect what the listener actually hears.
   * The latency-calibration pulse path bypasses this (it `continue`s the frame),
   * keeping the measurement tone at its fixed amplitude. */
  if (master_gain != 1.0f) {
    for (int c = 0; c < ch_out; ++c) out[f * ch_out + c] *= master_gain;
  }

  /* Master peak limiter (feed-forward, no lookahead): find this frame's peak,
   * compute the gain that would pin it to the ceiling, and approach it.
   *
   * SMOOTHED ATTACK, not instant (#725). An instant attack set lim_gain to the
   * target in one sample: a one-sample gain step on EVERY channel of the whole
   * mix, at the moment a transient arrives. It also moved the content that
   * never crossed the ceiling, so a quiet pad under a loud snare took the same
   * step. A ~2 ms one-pole attack removes the step. Its cost is that the gain
   * is still falling for those few frames, so a sample there could exceed the
   * ceiling.
   *
   * The BRICKWALL BACKSTOP pays that cost. It changes only the samples that
   * actually exceed the ceiling, for the few frames the attack is still
   * moving, instead of scaling everything. Clipping the tip of a transient is
   * bounded distortion on the part of the signal that was already at the
   * limit; a gain step is broadband and audible on the part that was not. The
   * ceiling contract is unchanged: no sample leaves here above it.
   *
   * PEAK HOLD, which the smoothed attack depends on. A frame's own |x| is not
   * the signal's level: between a waveform's peaks it falls toward zero, so a
   * target taken from it rises in every trough, the release pulls the gain
   * back up, and at the next peak the 2 ms attack has to start again. On
   * steady loud material the attack then never catches up and the backstop
   * does the limiting: a sustained sine at twice the ceiling had 27-29% of
   * its samples clamped. So the gain follows the lowest target over the last
   * one to two hold windows (~50 ms each, one period of 20 Hz, so every window
   * of audible material contains a peak). Steady loud material is then
   * scaled, and the backstop only catches the onset. Two windows rather than
   * one running minimum, so a passage that gets quieter but stays over the
   * ceiling releases to its new level within ~100 ms instead of staying at
   * its loudest.
   *
   * NOT LOOKAHEAD, the other way to remove the step. Lookahead adds exactly its
   * own length to the output latency, and the performer hears themselves
   * through this bus while playing.
   *
   * Below the ceiling the gain rests at exactly 1.0 and the clamp does
   * nothing, so the path stays bit-transparent when nothing is limiting. */
  if (limiter_on) {
    float peak = 0.0f;
    for (int c = 0; c < ch_out; ++c) {
      const float a = fabsf(out[f * ch_out + c]);
      if (a > peak) peak = a;
    }
    float frame_target = 1.0f;
    if (peak > limiter_ceiling && peak > 0.0f) {
      frame_target = limiter_ceiling / peak;
    }
    if (frame_target < e->lim_hold_cur) e->lim_hold_cur = frame_target;
    const float target = e->lim_hold_cur < e->lim_hold_prev ? e->lim_hold_cur
                                                            : e->lim_hold_prev;
    if (++e->lim_hold_count >= lim_hold) {
      e->lim_hold_prev = e->lim_hold_cur;
      e->lim_hold_cur = 1.0f;
      e->lim_hold_count = 0;
    }
    if (target < e->lim_gain) {
      e->lim_gain += (target - e->lim_gain) * lim_attack;
      /* Rounding only: with lim_attack <= 1 the update cannot pass the target
       * in exact arithmetic. */
      if (e->lim_gain < target) e->lim_gain = target;
    } else {
      e->lim_gain += (target - e->lim_gain) * lim_release;
      /* Snap to exactly 1.0 so "rests at 1.0" holds. A one-pole approaches
       * unity and never arrives, so without this the first transient of a set
       * would leave every later sample scaled by 0.9999999 for the rest of the
       * session, ending the bit-transparency this path promises.
       *
       * 1e-3 sits above the point where the update stalls in float: progress
       * stops once (1 - gain) * release drops below half an ulp at 1.0
       * (~3e-8), i.e. at 1 - gain ~= 7e-5 at 48 kHz and ~3e-4 at 192 kHz, so a
       * tighter threshold would never fire. The snap is a gain move of at most
       * 0.001 (0.0087 dB) on material that is below the ceiling, measured in
       * test_master_limiter_settles_into_scaling_then_unity. */
      if (target >= 1.0f && e->lim_gain > 1.0f - 1e-3f) e->lim_gain = 1.0f;
    }
    /* One pass: scale, then hold at the ceiling. A multiply by exactly 1.0 is
     * bit-exact, so no branch is needed to stay transparent. */
    const float gain = e->lim_gain;
    for (int c = 0; c < ch_out; ++c) {
      float v = out[f * ch_out + c] * gain;
      if (v > limiter_ceiling) {
        v = limiter_ceiling;
      } else if (v < -limiter_ceiling) {
        v = -limiter_ceiling;
      }
      out[f * ch_out + c] = v;
    }
  }

  /* Output metering for this frame. */
  for (int c = 0; c < ch_out; ++c) {
    const float sample = out[f * ch_out + c];
    *out_sumsq += sample * sample;
    const float sa = fabsf(sample);
    if (sa > *frame_out_peak) *frame_out_peak = sa;
    if (sa > out_peak_ch[c]) out_peak_ch[c] = sa;
  }
}

/* Performance-recording capture taps (le_perf_arm/disarm, segno_engine_api.h):
 * copy the post-limiter master output, each captured monitor input's
 * post-FX signal and each captured input's raw sample into their
 * pre-published rings. All are no-ops when not armed (`e->perf.armed`, the
 * audio-thread-local mirror of a_perf_armed); none ever blocks or allocates
 * — a full ring just drops the frame and bumps the shared overrun atomic. */

/* Tap for the master bus: [master_out_ch] selects the first enabled output
 * pair frozen at arm (mono when only one channel was captured). */
static inline void perf_tap_monitor_frame(le_engine* e, int input, float l,
                                          float r) {
  const float s[2] = {l, r};
  if (!le_audio_ring_push_frame(&e->perf.monitor_ring[input], s, 2)) {
    perf_note_drop(e);
  }
}

/* Logs how input [c] is heard from [frame] on (LE_PLOG_INPUT_HEARD). Returns 0
 * when the ring is full: what the log says stays as it was, so the next frame
 * tries again. */
static int perf_log_input(le_engine* e, uint64_t frame, int c, int flags,
                          float gain) {
  const uint32_t drops =
      atomic_load_explicit(&e->a_perf_log_overruns, memory_order_relaxed);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_INPUT_HEARD,
      .input_log = {(uint8_t)c, (uint8_t)flags, 0, gain}});
  return atomic_load_explicit(&e->a_perf_log_overruns, memory_order_relaxed) ==
         drops;
}

/* The gain of input [c] on the next frame, as the log has it. */
static inline float perf_next_input_gain(const le_engine* e, int c) {
  return le_gate_step(e->perf.input_gain[c],
                      (e->perf.input_open >> c) & 1u ? 1.0f : 0.0f,
                      e->perf.gate_step);
}

/* Notes the [gain] a captured input is heard at on this frame, and logs it
 * where it leaves what the log says. */
static inline void perf_log_input_gain(le_engine* e, int c, float gain) {
  const uint64_t bit = UINT64_C(1) << c;
  const float was = e->perf.input_gain[c];
  if (gain != perf_next_input_gain(e, c)) {
    const int open = gain > was || (gain == was && gain > 0.0f);
    const int runs = (e->perf.input_runs & bit) != 0u;
    if (!perf_log_input(e, e->perf.tap_frame, c,
                        (runs ? LE_PLOG_INPUT_RUNS : 0) |
                            (open ? LE_PLOG_INPUT_OPEN : 0),
                        gain)) {
      return;
    }
    e->perf.input_open = open ? e->perf.input_open | bit
                              : e->perf.input_open & ~bit;
  }
  e->perf.input_gain[c] = gain;
}

/* Logs the captured inputs whose chain starts or stops running this block: a
 * monitored one, or one that a take records (le_heard_add_jobs). An input
 * without effects counts as well, for a render that gives it some. Once the
 * block's jobs are known, before one runs. */
static void perf_log_input_runs(le_engine* e, const int* mon_on,
                                const int* mon_mut, uint64_t frame) {
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    const uint64_t bit = UINT64_C(1) << c;
    if (!(e->perf.input_mask & bit)) continue;
    const int monitored = mon_on[c] && !mon_mut[c];
    const int runs = monitored || (e->heard_inputs & bit) != 0u;
    if (runs == ((e->perf.input_runs & bit) != 0u)) continue;
    int flags = (e->perf.input_open & bit) ? LE_PLOG_INPUT_OPEN : 0;
    if (runs) {
      flags |= LE_PLOG_INPUT_RUNS;
      /* These two put a chain that starts at bypass: le_heard_add_jobs, and
       * le_live_inputs for an input that the engine opens. */
      if (!monitored || (e->live.governed & e->live.open & bit)) {
        flags |= LE_PLOG_INPUT_RESTARTED;
      }
    }
    if (perf_log_input(e, frame, c, flags, perf_next_input_gain(e, c))) {
      e->perf.input_runs ^= bit;
    }
  }
}

/* Tap for each input's raw recording (#1805): every device input and active
 * instrument frozen in perf_raw_mask at arm, monitored or not. Its clean
 * mono sample (the device's, or an instrument source's), before the monitor's
 * gate, chain, volume and pan, for every frame of the block. Once per block
 * at its end, before the frames are counted, rather than in the frame loop:
 * out of line and cold, so the mixer's hot code is the same with or without
 * it (#1719), and nothing runs while not armed. Frames the latency harness
 * took are recorded too: the raw input is the input whatever played. A
 * block the device delivers no input buffer for records silence, which is
 * what came in; a frame is never left out, so the drain's zero-fill (a
 * glitch, #710) still means only a frame the ring could not take. */
#if defined(_MSC_VER)
__declspec(noinline)
#else
__attribute__((noinline, cold))
#endif
static void perf_tap_raw_block(le_engine* e, uint32_t frames) {
  /* The block's input as le_engine_process left it in fx_par, and its first
   * capture frame (the frames are counted after this), read here rather
   * than passed, so the caller keeps nothing live past its frame loops. */
  const float* in = e->fx_par.in;
  const int ch_in = e->fx_par.ch_in;
  const uint64_t perf_frame_base =
      atomic_load_explicit(&e->a_perf_frames, memory_order_relaxed);
  const uint64_t mask = e->perf_raw_mask;
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    if (!(mask & (UINT64_C(1) << c))) continue;
    const int instrument = c >= LE_INSTRUMENT_SOURCE_BASE;
    /* le_perf_capture_sets holds device inputs to the configured count. */
    const int device = !instrument && in != NULL && c < ch_in;
    le_audio_ring* ring = &e->perf_raw_ring[c];
    for (uint32_t f = 0; f < frames; ++f) {
      /* The raw tap is one channel per source: an instrument's mono sum. */
      const float x = instrument ? le_instrument_source_mono(e, c, f)
                      : device   ? in[(size_t)f * (size_t)ch_in + (size_t)c]
                                 : 0.0f;
      if (!le_audio_ring_push_frame(ring, &x, 1)) {
        e->perf.tap_frame = perf_frame_base + f;
        perf_note_drop(e);
      }
    }
  }
}

/* ---- click + count-in per-frame steps (A2) ----
 *
 * The click sums into its masked output channels BEFORE the output buses
 * (slice 3b), so a destination's chain, level and mute process it, the
 * master gain and limiter apply to it, output metering and the loop viz see
 * it, and a performance capture contains it when it is routed to the
 * captured bus (accepted design). */

/* The frame's click audibility gate (le_click_mode semantics). `st` is the
 * frame's per-track state snapshot from mix_tracks_frame. A count-in overrides
 * every mode but OFF: the whole point of counting is hearing it. */
static inline int le_click_gate(const le_engine* e, int32_t mode, int tc,
                                const int32_t* st) {
  if (e->count_in_total > 0) return 1;
  switch (mode) {
    case LE_CLICK_REC:
      for (int t = 0; t < tc; ++t) {
        if (st[t] == LE_TRACK_RECORDING || st[t] == LE_TRACK_OVERDUBBING) {
          return 1;
        }
      }
      return 0;
    case LE_CLICK_REC_FIRST:
      /* Only the DEFINING first-layer recording (no master yet). */
      if (e->clock.length != 0) return 0;
      {
        /* Free and Song have no master: there it is the take that records
         * while no track holds a loop (SEG-318). */
        int recording = 0;
        for (int t = 0; t < tc; ++t) {
          if (st[t] == LE_TRACK_RECORDING) {
            recording = 1;
          } else if (st[t] != LE_TRACK_EMPTY) {
            return 0;
          }
        }
        return recording;
      }
    case LE_CLICK_PLAY_REC:
      for (int t = 0; t < tc; ++t) {
        if (st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_RECORDING ||
            st[t] == LE_TRACK_OVERDUBBING) {
          return 1;
        }
      }
      return 0;
    default:
      return 0;
  }
}

/* Clear the table before invoking normal start bodies: no re-arm, one
 * sample boundary, insertion order independent of track index. Earlier fresh
 * captures are retired without finalization by close_active_capture. */
static void le_count_in_commit(le_engine* e, uint64_t frame) {
  int32_t order[LE_MAX_TRACKS], actions[LE_MAX_TRACKS];
  const int count = e->launch_count;
  const uint32_t stopped = e->launch_stopped_mask;
  for (int i = 0; i < count; ++i) {
    order[i] = e->launch_order[i];
    actions[i] = e->launch_action[order[i]];
    e->launch_action[order[i]] = 0; /* keep the member's prepared image */
  }
  /* Set before the reset so it leaves a_pending_launch to the member loop
   * below: a DISARM control posts while a member reads neither pending nor
   * in grace would drain against launch_grace and empty the take unticketed
   * (#1146). The start bodies below already run under this flag. */
  e->launch_committing = 1;
  le_count_in_reset(e);
  e->launch_stopped_mask = stopped;
  const int mode = load_i32(&e->a_looper_mode);
  int section = -1;
  if (mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_BAND) {
    for (int i = 0; i < count; ++i)
      if (le_section(e, order[i])) section = order[i];
    if (section >= 0) for (int c = 0; c < e->track_count; ++c)
      if (c != section && le_section(e, c)) e->launch_stopped_mask |= 1u << c;
  }
  for (int i = 0; i < count; ++i) {
    const int ch = order[i], action = actions[i];
    const int state = load_i32(&e->tracks[ch].a_state);
    if ((action == 1 && state != LE_TRACK_EMPTY) ||
        (action != 1 && state != LE_TRACK_STOPPED && state != LE_TRACK_PLAYING))
      continue;
    if (action == 2) handle_play(e, ch, frame);
    else handle_record(e, ch, frame);
    e->launch_grace[ch] = action;
    /* Grace before pending, both release: le_ticket_launch_cancel reads
     * pending first (acquire), so a clear it observes implies the grace store
     * is visible, and the member is cancellable-and-ticketed at every instant. */
    atomic_store_explicit(&e->tracks[ch].a_launch_grace, action,
                          memory_order_release);
    atomic_store_explicit(&e->tracks[ch].a_pending_launch, 0,
                          memory_order_release);
  }
  /* Members skipped above (no longer in a launchable state) get no grace:
   * their pending flag, kept by the reset, clears here. */
  for (int32_t c = 0; c < e->track_count; ++c) {
    atomic_store_explicit(&e->tracks[c].a_pending_launch, 0,
                          memory_order_release);
  }
  /* Section exclusion changes playback, not capture ownership. A later Play
   * must not finalize an earlier capture; only a subsequent capture does so. */
  if (section >= 0) for (int c = 0; c < e->track_count; ++c) {
    if (c != section && le_section(e, c) &&
        load_i32(&e->tracks[c].a_state) == LE_TRACK_PLAYING) {
      e->tracks[c].od_gain = 0.0f; /* as handle_stop */
      store_i32(&e->tracks[c].a_state, LE_TRACK_STOPPED);
      e->launch_grace[c] = 0;
      store_i32(&e->tracks[c].a_launch_grace, 0);
    }
  }
  e->launch_committing = 0;
  e->launch_stopped_mask = 0;
  e->click_free_running = 1;
  e->click_free_frame = 0;
  e->click_free_beat = 0;
}

/* The track whose loop the click counts from in Free and Song (SEG-318), or
 * -1 when none plays: the one it counts from already while that plays on, so
 * the beat does not move under a player, else the lowest that plays. A loop
 * recorded before the tempo was set says nothing about its beat (SEG-278), and
 * an external clock's beats are its own. */
static int32_t le_click_loop(le_engine* e, int tc, const int32_t* st) {
  if (e->clock_source >= 0) return -1;
  int32_t found = -1;
  for (int32_t t = 0; t < tc; ++t) {
    if ((st[t] != LE_TRACK_PLAYING && st[t] != LE_TRACK_OVERDUBBING) ||
        e->tracks[t].free_clock.length <= 0 || !le_track_timed(&e->tracks[t])) {
      continue;
    }
    if (t == e->click_loop) return t;
    if (found < 0) found = t;
  }
  return found;
}

/* How far the longest take under way has come, 0 when none records. */
static int32_t le_click_taken(const le_engine* e, int tc, const int32_t* st) {
  int32_t taken = 0;
  for (int32_t t = 0; t < tc; ++t) {
    if (st[t] == LE_TRACK_RECORDING && e->tracks[t].record_pos > taken) {
      taken = e->tracks[t].record_pos;
    }
  }
  return taken;
}

/* Puts the free-running count where track [ch]'s loop is: the loop divided
 * into its nearest whole beats at the tempo in force, as a shared loop is. */
static void le_click_follow(le_engine* e, int32_t ch) {
  const le_loop_clock* c = &e->tracks[ch].free_clock;
  int32_t num = load_i32(&e->a_ts_num);
  if (num <= 0) num = 4;
  const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num,
                           load_i32(&e->a_ts_den),
                           e->sample_rate > 0 ? e->sample_rate : 48000};
  const int64_t beats = le_grid_beats_for_loop(&g, c->length);
  if (beats <= 0) return;
  const int32_t beat = le_grid_beat_at(c->position, c->length, (int32_t)beats);
  const int64_t from = (beat * (int64_t)c->length + beats - 1) / beats;
  const int64_t to = ((beat + 1) * (int64_t)c->length + beats - 1) / beats;
  e->click_free_frame = (int32_t)(c->position - from);
  e->click_free_fpb = to > from ? (int32_t)(to - from) : 1;
  e->click_free_beat = beat % num;
}

/* Whether a first take has been closed and only its seam is still recorded,
 * with a click to come at its loop's top, within 10 ms: that is the beat that
 * sounds. No click comes there when the loop plays with the click on
 * Recording, nor in Free and Song under an external clock. */
static int le_click_top_is_near(le_engine* e, int free_or_song) {
  if (free_or_song && e->clock_source >= 0) return 0;
  const int32_t mode = load_i32(&e->a_click_mode);
  for (int32_t t = 0; t < e->track_count; ++t) {
    const le_track* tr = &e->tracks[t];
    if (tr->xfade_capture <= 0) continue;
    return (mode == LE_CLICK_PLAY_REC &&
            tr->xfade_end_state == LE_TRACK_PLAYING) ||
           ((mode == LE_CLICK_PLAY_REC || mode == LE_CLICK_REC) &&
            tr->xfade_end_state == LE_TRACK_OVERDUBBING);
  }
  return 0;
}

/* Advances the count-in / free-running click schedulers and synthesizes one
 * frame of the click voice, in the first frame loop: a count-in's downbeat
 * starts recordings, which the next frame's mix must see. The sample is kept
 * for block frame [i] of le_fx_par, and the second loop sums it into the
 * masked output channels where the click always summed in. `click_on` is the
 * frame's audibility gate (le_click_gate). Dormant cost with the defaults:
 * the single fused compare at the top (all three terms are audio-thread-local
 * ints that read 0). */
static inline void click_frame(le_engine* e, uint32_t i, int click_on, int tc,
                               const int32_t* st, int free_or_song,
                               int32_t nominal_fpb, float vol, float gl,
                               float gr, int sr, uint64_t frame) {
  /* No shared loop, a tempo, and a track that uses it runs: the beat runs
   * too, whether the click is heard or not. Over loops recorded before the
   * tempo was set, the first take at it starts on a downbeat. */
  int runs = 0;
  if (e->clock.length <= 0 && nominal_fpb > 0) {
    runs = click_on;
    for (int t = 0; t < tc && !runs; ++t) {
      runs = st[t] == LE_TRACK_RECORDING || st[t] == LE_TRACK_OVERDUBBING ||
             (st[t] == LE_TRACK_PLAYING && le_track_timed(&e->tracks[t]));
    }
  }
  /* click_free_running joins the fuse so a run that ended while no burst was
   * sounding still gets its one clean-up pass (the free-run reset below) —
   * after that the whole term reads 0 again and this stays one compare. */
  if ((click_on | runs | e->count_in_total | e->click_remaining |
       e->click_free_running) == 0) {
    return;
  }

  if (e->count_in_total > 0 && e->clock_wait) {
    /* The external clock's downbeat ends the count, not its own beats. */
  } else if (e->count_in_total > 0) {
    /* Counting in: beats render from their index against the frozen nominal
     * fpb (no accumulation drift), audible in every mode but OFF. */
    if (e->count_in_beat < e->count_in_beats &&
        e->count_in_elapsed >=
            (int32_t)llround((double)e->count_in_beat * e->count_in_fpb)) {
      const int32_t num = load_i32(&e->a_ts_num);
      const int32_t bar_beat = num > 0 ? e->count_in_beat % num : 0;
      if (click_on) trigger_click(e, bar_beat == 0);
      store_i32(&e->a_current_beat, bar_beat);
      store_i32(&e->a_count_in_beats_left,
                e->count_in_beats - e->count_in_beat);
      e->count_in_beat++;
    }
    e->count_in_elapsed++;
    if (e->count_in_elapsed >= e->count_in_total) {
      e->fire_after_mix = 1;
      le_count_in_commit(e, frame); /* the downbeat: recording starts */
      e->fire_after_mix = 0;
    }
  } else {
    /* Free-running scheduler, where there is no shared loop: the defining
     * recording, and Free and Song. The count starts at a downbeat when the
     * first track runs, and a loop that plays in Free or Song sets its place.
     * [click_on] only says whether a beat is heard: with the click on
     * Recording the count used to start again at every record press
     * (SEG-318). Once a shared loop exists, grid_beat_frame schedules the
     * click whether or not sync gave it a grid (#1050). */
    if (!runs) {
      e->click_free_running = 0;
      e->click_free_lead = 0;
      e->click_loop = -1;
    } else {
      const int32_t loop = free_or_song ? le_click_loop(e, tc, st) : -1;
      /* A Song section begins at its own downbeat, wherever the one before it
       * ended. In Free the beat goes on when its loop stops. */
      if (loop < 0 && e->click_loop >= 0 &&
          load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG) {
        e->click_free_running = 0;
      }
      e->click_loop = loop;
      if (!e->click_free_running) {
        e->click_free_running = 1;
        /* A tempo set or tapped while a take records counts from the take's
         * start, where its loop will count from. An external clock's beats
         * are its own (click_free_lead). */
        const int32_t taken =
            e->clock_source >= 0 ? 0 : le_click_taken(e, tc, st);
        const int32_t num = load_i32(&e->a_ts_num);
        e->click_free_fpb = nominal_fpb;
        e->click_free_frame = taken % nominal_fpb;
        e->click_free_beat = num > 0 ? taken / nominal_fpb % num : 0;
      }
      if (loop >= 0) {
        le_click_follow(e, loop);
        e->click_free_lead = 0;
      }
      if (e->click_free_frame == 0) {
        /* Beat boundary: take the tempo in force (a pre-content tempo change
         * retunes the next beat), click, publish the beat. */
        if (loop < 0) e->click_free_fpb = nominal_fpb;
        const int32_t num = load_i32(&e->a_ts_num);
        if (click_on) {
          if (loop >= 0 || !le_click_top_is_near(e, free_or_song)) {
            trigger_click(e, e->click_free_beat == 0);
          }
          store_i32(&e->a_current_beat,
                    num > 0 ? e->click_free_beat % num : 0);
        }
        /* After an external Start the beats are the clock's: the downbeat
         * was this long ago. */
        if (e->click_free_lead > 0) {
          e->click_free_frame = e->click_free_lead % e->click_free_fpb;
          if (num > 0) {
            e->click_free_beat = (e->click_free_beat +
                                  e->click_free_lead / e->click_free_fpb) % num;
          }
          e->click_free_lead = 0;
        }
      }
      if (++e->click_free_frame >= e->click_free_fpb) {
        e->click_free_frame = 0;
        const int32_t num = load_i32(&e->a_ts_num);
        e->click_free_beat = num > 0 ? (e->click_free_beat + 1) % num : 0;
      }
    }
  }

  /* Synthesis: one sample of the decaying sine burst, summed into the masked
   * channels only. Post-master-bus by design — see the block comment above. */
  if (e->click_remaining > 0) {
    const float env = (float)e->click_remaining / (float)e->click_len;
    const float s = LE_CLICK_AMP * env * sinf(e->click_phase) * vol;
    e->click_phase += LE_CLICK_TWO_PI * e->click_freq / (float)sr;
    if (e->click_phase > LE_CLICK_TWO_PI) e->click_phase -= LE_CLICK_TWO_PI;
    e->click_remaining--;
    /* Routed in the second loop through the fan-out every source uses: at
     * the centre (gl == gr == 1) each masked channel gets exactly s, the
     * unpanned click. */
    e->fx_par.click_l[i] = s * gl;
    e->fx_par.click_r[i] = s * gr;
    e->fx_par.click_sounds[i] = 1;
  }
}

/* One frame of the backing voices (#1200), summed into the masked channels
 * like the click: before the output buses. Handles End at the loaded
 * buffer's last frame. The caller skips it while both voices are idle. */
static inline void backing_frame(le_engine* e, float* out, uint32_t f,
                                 int ch_out, uint32_t mask, float level,
                                 float gl, float gr, int32_t end_mode) {
  float l = 0.0f, r = 0.0f;
  le_backing_voice* fv = &e->backing_fade;
  if (fv->buf != NULL) {
    if (fv->pos < fv->buf->frames && fv->ramp_n < fv->ramp_len) {
      const float g =
          fv->ramp_from * (1.0f - (float)(fv->ramp_n + 1) / (float)fv->ramp_len);
      l += fv->buf->pcm[2 * fv->pos] * g;
      r += fv->buf->pcm[2 * fv->pos + 1] * g;
      fv->pos++;
      fv->ramp_n++;
    }
    if (fv->pos >= fv->buf->frames || fv->ramp_n >= fv->ramp_len) {
      le_backing_end_fade(e);
    }
  }
  le_backing_voice* c = &e->backing_cur;
  if (c->buf != NULL && e->backing_state == LE_BACKING_PLAYING) {
    float g = 1.0f;
    if (c->ramp_len > 0) {
      g = (float)(c->ramp_n + 1) / (float)c->ramp_len;
      if (++c->ramp_n >= c->ramp_len) c->ramp_len = 0;
    }
    l += c->buf->pcm[2 * c->pos] * g;
    r += c->buf->pcm[2 * c->pos + 1] * g;
    if (++c->pos >= c->buf->frames) {
      e->backing_end_count++;
      if (end_mode == LE_BACKING_END_REPEAT) {
        c->pos = 0;
        e->backing_last_end = LE_BACKING_EV_REPEATED;
      } else if (end_mode == LE_BACKING_END_NEXT && e->backing_next != NULL &&
                 (e->backing_fade.buf == c->buf || le_backing_can_return(e))) {
        le_backing_drop_cur(e);
        e->backing_cur = (le_backing_voice){.buf = e->backing_next};
        e->backing_item = e->backing_next_item;
        e->backing_next = NULL;
        e->backing_next_item = -1;
        e->backing_last_end = LE_BACKING_EV_ADVANCED;
      } else {
        c->pos = 0;
        c->ramp_len = 0;
        e->backing_state = LE_BACKING_STOPPED;
        e->backing_last_end = end_mode == LE_BACKING_END_NEXT
                                  ? LE_BACKING_EV_NEXT_MISSING
                                  : LE_BACKING_EV_STOPPED;
      }
    }
  }
  if (mask != 0u) {
    l *= level;
    r *= level;
    le_fx_route_frame(out + (size_t)f * (size_t)ch_out, ch_out, mask, l * gl,
                      r * gr);
  }
}

/* One frame of the audition voice (#1178) into every output pair at once
 * (#1305), after the output buses and before the master bus, at unity on
 * each: left on the pair's first channel, right on its second. [outputs] is
 * the block's gated channel set (le_audition_outputs): a disabled channel
 * stays untouched. A single-channel last pair takes the mid, as a
 * single-channel output bus processes its channel as l == r. The preview
 * ends after its last frame and hands its buffer back. The caller skips it
 * while no preview plays. */
static inline void audition_frame(le_engine* e, float* out, uint32_t f,
                                  int ch_out, uint32_t outputs) {
  le_backing_buffer* b = e->audition_buf;
  const float l = b->pcm[2 * e->audition_pos];
  const float r = b->pcm[2 * e->audition_pos + 1];
  float* o = out + (size_t)f * (size_t)ch_out;
  for (int c0 = 0; c0 < ch_out; c0 += 2) {
    const int c1 = c0 + 1;
    if (c1 >= ch_out) {
      if (outputs & (1u << c0)) o[c0] += 0.5f * (l + r);
      break;
    }
    if (outputs & (1u << c0)) o[c0] += l;
    if (outputs & (1u << c1)) o[c1] += r;
  }
  if (++e->audition_pos >= b->frames) {
    le_audition_return(e, b);
    e->audition_buf = NULL;
    e->audition_outputs = 0;
  }
}

/* Mixed output follows the master clock. Track waveforms below use their
 * own full read coordinates, matching the playhead published in the
 * snapshot. Two halves: the cursor moves in the first frame loop, where the
 * loop length and the commands that reset the cursor live, and returns what
 * the second loop must do at this frame (le_fx_par.viz); the second loop
 * accumulates the frame's output peak, which only it knows. */
static inline int32_t viz_cursor_frame(le_engine* e, int32_t pos) {
  if (e->clock.length <= 0) return LE_FX_VIZ_NONE;
  int32_t bucket = (int32_t)((int64_t)pos * LE_VIZ_POINTS / e->clock.length);
  if (bucket >= LE_VIZ_POINTS) bucket = LE_VIZ_POINTS - 1;
  if (bucket == e->loop_viz_bucket) return LE_FX_VIZ_SAME;
  const int32_t prev = e->loop_viz_bucket;
  e->loop_viz_bucket = bucket;
  return prev;
}

static inline void viz_tap_frame(le_engine* e, int32_t viz,
                                 float frame_out_peak) {
  if (viz == LE_FX_VIZ_NONE) return;
  if (viz != LE_FX_VIZ_SAME) {
    if (viz >= 0 && viz < LE_VIZ_POINTS) {
      store_f32(&e->a_loop_viz[viz], e->loop_viz_accum);
    }
    e->loop_viz_accum = 0.0f;
  }
  if (frame_out_peak > e->loop_viz_accum) e->loop_viz_accum = frame_out_peak;
}

/* The mixer already resolves each track's multiple, division or private
 * clock. Bucket that same read index over its full finalized length. Only
 * sounding tracks sweep: a stopped track keeps its shape for later selection.
 * A first recording gets its shape on playback, once its length is stable.
 * Audio-thread local accumulation and bounded atomic publication only. */
static inline void track_viz_tap_frame(le_engine* e, int tc,
                                       const int32_t* st,
                                       const float* frame_trk_peak) {
  for (int t = 0; t < tc; ++t) {
    if (st[t] != LE_TRACK_PLAYING && st[t] != LE_TRACK_OVERDUBBING) continue;
    const int32_t len = load_i32(&e->tracks[t].lanes[0].a_len);
    if (len <= 0) continue;
    int32_t bucket = (int32_t)((int64_t)e->trk_play_pos[t] * LE_VIZ_POINTS / len);
    if (bucket >= LE_VIZ_POINTS) bucket = LE_VIZ_POINTS - 1;
    if (bucket != e->track_viz_bucket[t]) {
      const int32_t prev = e->track_viz_bucket[t];
      if (prev >= 0 && prev < LE_VIZ_POINTS) {
        store_f32(&e->a_track_viz[t][prev], e->track_viz_accum[t]);
      }
      e->track_viz_bucket[t] = bucket;
      e->track_viz_accum[t] = 0.0f;
    }
    if (frame_trk_peak[t] > e->track_viz_accum[t]) {
      e->track_viz_accum[t] = frame_trk_peak[t];
    }
  }
}

/* One Shot's stop (B4; every mode since slice 2b): the same audible
 * transition as a manual Stop press on a sounding track — handle_stop's
 * PLAYING/OVERDUBBING -> STOPPED branch, pending mutes landing the same way,
 * an overdub in flight ending its capture and draining/retiring through the
 * ordinary dub machinery.
 *
 * Synthetic LE_CMD_STOP (#420): apply_command logs a manual Stop before
 * handle_stop runs — without an entry here a perf-log replay hears the
 * track playing forever past the wrap. Same replays-match-what-a-listener-
 * heard rule as le_unpark_stopped's synthetic LE_CMD_PLAY and
 * le_capture_start_unmute's synthetic LE_CMD_SET_LANE_MUTE. Deliberately NO
 * LE_PLOG_RECORD_END for a wrap mid-overdub: a manual Stop on an OVERDUBBING
 * track pushes none either — RECORD_END means "left RECORDING"
 * (perf_log_ring.h), a state the callers never admit, and the dub pass's
 * end is already logged when its layer retires (LE_PLOG_LAYER_RETIRED) — so
 * emitting one would make the wrap's log DIFFER from a manual stop's and
 * hand perf_render's RECORD_START/END pairing an unpaired END. */
static void le_one_shot_stop(le_engine* e, le_track* t, int32_t ch,
                             uint64_t frame) {
  t->once_ended = 1;
  t->once_current_pass = 0;
  t->sounding_frames = 0;
  le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = ch});
  t->od_gain = 0.0f; /* as handle_stop */
  store_i32(&t->a_state, LE_TRACK_STOPPED);
  le_consume_pending_mutes(e, t, LE_TRACK_STOPPED, 1, frame);
}

/* Free/Song mode (B2b, broadened to SONG by B4): advances track [ch]'s own
 * clock by one frame, mirroring le_loop_clock_tick's per-master-clock shape
 * but scoped to a single track — ticks (and bumps the track's own wrap
 * counter) only while that track is actually sounding (PLAYING or
 * OVERDUBBING); a RECORDING, STOPPED, or EMPTY track's own clock holds its
 * position (no "hold the whole rig at the top" concept per-track in either
 * mode — a stopped Free/Song-mode track simply pauses and resumes where it
 * left off, same as playback silently skipping it in mix_tracks_frame while
 * stopped). No-op (by construction) when this track's clock isn't
 * established yet (length <= 0): a track still on its own first/defining
 * recording never reaches PLAYING/OVERDUBBING before finalize_master sets
 * free_clock, so this is a defensive belt more than a reachable guard.
 *
 * Free/Song Once stops at this track's own wrap. Shared modes use their
 * playback coordinate in le_shared_clock_one_shots. A track that wraps stops:
 * the transition mirrors handle_stop's own PLAYING/OVERDUBBING -> STOPPED
 * branch exactly (same pending-mute landing via le_consume_pending_mutes),
 * so an overdub in flight ends its capture and drains/retires through the
 * ordinary dub machinery — a manual Stop press produces byte-identical
 * downstream behavior. Checked AFTER free_iteration bumps: a one-shot track
 * still completed the lap (iteration count stays meaningful for viz/debug),
 * it simply never starts a second one. */
static inline void advance_track_clock_frame(le_engine* e, int32_t ch,
                                             int32_t state, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  if (t->free_clock.length <= 0) return;
  if (state != LE_TRACK_PLAYING && state != LE_TRACK_OVERDUBBING) return;
  if (le_loop_clock_tick(&t->free_clock)) t->free_iteration++;
  if (ch == e->song_source) {
    e->song_elapsed++;
    if (le_track_lap_edge(e, t) && le_song_queue_valid(e)) {
      /* This frame was the old section's last sample; the target's first
       * plays on the next. st[] still says STOPPED for the target, so the
       * rest of this frame's loop does not advance it, whatever the channel
       * order. */
      le_song_commit(e, frame + 1);
      return;
    }
  }
  le_stop_wait_edge(e, ch, frame);
  /* Once stops when the READ lap ends — the index the next frame would read
   * is the lap start in the track's direction (#1162). Identical to "the
   * private clock wrapped" for a forward track with a parked origin. A
   * handoff earlier in this frame may already have stopped this section:
   * its clock still took the frame it sounded, but it must not stop twice. */
  if (load_i32(&t->a_one_shot) && load_i32(&t->a_state) != LE_TRACK_STOPPED &&
      le_track_lap_edge(e, t)) {
    le_one_shot_stop(e, t, ch, frame);
  }
}

/* One Shot in the shared-clock modes (accepted design, slice 2b; the
 * Multi/Sync/Band half of le_engine_set_one_shot's doc). Called once per
 * ticking frame AFTER the grid arms and the Band handoff have fired, so they
 * see the states they were queued against (a punch-out lands as a punch-out,
 * and a held transport is measured before any Once stop could fake one). A one-shot track that is sounding stops when
 * its own read coordinate returns to zero. Ordinarily that follows the shared
 * segment/division rules; after an automatic-end relaunch it includes the
 * track's playback origin, leaving the musical capture grid untouched.
 * Two guards keep the stop from cutting a pass short:
 *   - sounding_frames counts the take's frames the track has read while
 *     sounding and is reset while it is not; a lap end only stops a track that has sounded
 *     for a whole lap (k * base, or the division's length), so a take
 *     finalized mid-lap (this frame included) plays its first full lap. When
 *     Once is enabled during playback, once_current_pass instead permits the
 *     current pass to finish without requiring another full lap;
 *   - a track whose grid arm fired this frame into OVERDUBBING (a punch-in,
 *     or a rec/dub finalize) is skipped: the queued pass wins, and Once ends
 *     the track at that pass's end.
 * No-op with no master (Free/Song keep e->clock dormant and tick their own
 * clocks through advance_track_clock_frame). */
static inline void le_shared_clock_one_shots(le_engine* e, int tc,
                                             const uint8_t* fired,
                                             uint64_t frame) {
  const int32_t base = e->clock.length;
  if (base <= 0) return;
  for (int t = 0; t < tc; ++t) {
    le_track* tr = &e->tracks[t];
    const int32_t st = load_i32(&tr->a_state);
    if (st != LE_TRACK_PLAYING && st != LE_TRACK_OVERDUBBING) {
      tr->sounding_frames = 0;
      continue;
    }
    tr->sounding_frames += tr->head.rate;
    if (!load_i32(&tr->a_one_shot)) continue;
    if (fired[t] && st == LE_TRACK_OVERDUBBING) continue;
    const int32_t len = load_i32(&tr->lanes[0].a_len);
    /* The read lap's edge in the track's own direction (#1162) at its own
     * rate (#1179) — "finishes the current pass" either way; a whole lap at
     * 1/2x is two lengths of song frames. */
    if (le_track_lap_edge(e, tr) &&
        (tr->once_current_pass ||
         tr->sounding_frames >= (double)len - 0.5)) { /* summed rates */
      le_one_shot_stop(e, tr, t, frame);
    }
  }
}

/* Nothing is playing or recording: hold the transport at the top so the
 * next play starts from the beginning rather than looping in silence.
 * Each multi-loop take keeps the lap it was played on (#854): its
 * start_iter moves to the same residue at or below lap 0, so the next
 * play starts it where it sat against the other takes. */
static void le_transport_park(le_engine* e, uint64_t frame) {
  /* Transport fact (#262), edge-triggered: log the hold once, at the frame
   * it begins, carrying the position the clock is pinned FROM (read BEFORE
   * the reset below). Subsequent held frames find the latch set and stay
   * silent. Lets the renderer see a clock the engine froze mid-capture
   * rather than silently running its phase math forward. */
  if (!e->transport_held) {
    le_plog_push(e, frame,
                 (le_command){.code = LE_PLOG_TRANSPORT_HELD,
                              .arg_i = e->clock.position});
    e->transport_held = 1;
    /* Once, at the edge: every later write while held (a record start,
     * a restore, a length edit) already leaves start_iter at or below
     * the held lap 0. */
    for (int t = 0; t < e->track_count; ++t) {
      le_track_anchor_rebase(&e->tracks[t]);
      /* The grid a Record waited for no longer comes. */
      if (e->tracks[t].pending_record && e->tracks[t].pending_trigger == 0) {
        le_handoff_disarm(e, t);
      }
    }
  }
  e->clock.position = 0;
  e->loop_iteration = 0;
  for (int t = 0; t < e->track_count; ++t) {
    le_track_park_head(e, &e->tracks[t]); /* on its anchor at any Speed */
    e->tracks[t].turn_left = 0; /* a parked origin has no old head */
    e->tracks[t].sounding_frames = 0; /* the next launch is a fresh lap */
  }
}

/* Advances the record heads and then the master transport for one frame. An
 * auto-multiple track grows freely (rounded up only on stop); a fixed-multiple
 * track auto-finalizes after exactly K base loops, and a track recorded over an
 * existing master continues into overdub when it auto-finalizes. When the loop
 * crosses its top, fires the loop-top (quantize) pending records on the grid;
 * with nothing active, holds the transport at the top. [st] is the frame's
 * per-track state snapshot. */
static inline LE_AUDIO_HOT_AT(1) void advance_transport_frame(le_engine* e, int tc,
                                           const int32_t* st, uint64_t frame,
                                           int free_or_song) {
  e->frame_counted = 1;
  for (int t = 0; t < tc; ++t) {
    if (st[t] != LE_TRACK_RECORDING) continue;
    le_track* tr = &e->tracks[t];
    e->fire_after_mix = 1; /* a take ended here sounds from the next frame */
    if (e->clock.length == 0) {
      tr->record_pos++;
      if (tr->xfade_capture > 0) {
        /* Deferred seam crossfade: keep capturing the overlap past the loop
         * point, then fold it into the head and finalize at the intended
         * length. The buffer room was checked when the deferral was armed. */
        if (--tr->xfade_capture == 0) finalize_master_xfade(e, tr, frame);
      } else if (tr->snap_end > 0 && tr->record_pos >= tr->snap_end) {
        /* An early press's take reached its beat line. */
        const int32_t end_state = tr->snap_end_state;
        tr->snap_end = 0;
        request_master_finalize(e, tr, end_state, frame);
      } else if (tr->length_preset_target_frames > 0 &&
                 tr->record_pos >= tr->length_preset_target_frames) {
        /* A6/D17: N-bars + click-on auto-finalize — exactly N bars' worth of
         * frames were captured (target armed at record start by
         * le_arm_length_preset_target). Finalizes into overdub UNCONDITIONALLY
         * — the manual's "auto-finishes... and starts overdubbing" is not
         * gated on rec_dub like a manual second press would be. Deferred via
         * request_master_finalize (not a direct finalize_master call) so the
         * seam gets the same click-free crossfade as a manual press. A
         * press queued to a bar line under an external clock (#1228 Part
         * 3a) ends in the state it asked for. */
        const int32_t end = tr->bar_end_state > 0 ? tr->bar_end_state - 1
                                                  : LE_TRACK_OVERDUBBING;
        tr->bar_end_state = 0;
        request_master_finalize(e, tr, end, frame);
      } else if (le_take_full(e, tr, t)) {
        tr->length_preset_target_frames = 0; /* it does not get that far */
        tr->bar_end_state = 0;
        /* With a tempo set it ends on the beat, as a press would end it. */
        if (tr->snap_end > 0 ||
            load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_NONE ||
            !le_take_snap_press(e, tr, t, LE_TRACK_PLAYING)) {
          request_master_finalize(e, tr, LE_TRACK_PLAYING, frame);
        }
      }
    } else {
      tr->record_pos++;
      const int32_t eff = le_effective_multiple(e);
      const int32_t base = e->clock.length;
      if (eff >= 1 && tr->record_pos - tr->record_start >= eff * base) {
        finalize_new_track(e, tr, LE_TRACK_OVERDUBBING, frame, 1);
      } else if (tr->record_pos >= e->max_loop_frames ||
                 tr->record_pos - tr->record_start >= le_take_cap(e, t) ||
                 (eff == 0 && tr->record_pos >= base &&
                  le_sync_auto_full(e, tr, t, base))) {
        /* The longest Sync or Band length that fits (SEG-200), the take's
         * limit (engine_take.h), or the buffer's end: an Auto take ends there
         * as a fixed one does, rather than record audio its finalize would
         * drop, and keeps all of it. */
        e->take_whole = 1;
        finalize_new_track(e, tr, LE_TRACK_OVERDUBBING, frame, 1);
        e->take_whole = 0;
      }
    }
    e->fire_after_mix = 0;
  }
  if (e->clock.length > 0) {
    int any_active = le_wait_runs_loop(e);
    for (int t = 0; !any_active && t < tc; ++t) {
      if (st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_RECORDING ||
          st[t] == LE_TRACK_OVERDUBBING) {
        any_active = 1;
        break;
      }
    }
    if (any_active) {
      /* The clock goes on from where it was held, however long the hold was:
       * a take recorded from here on is phased from this frame. The position
       * is the top, or the phase of a first take that closed late after the
       * rig was cleared during the hold. */
      if (e->transport_held) {
        le_plog_push(e, frame,
                     (le_command){.code = LE_PLOG_LOOP_LENGTH_LOCKED,
                                  .lock_log = {e->clock.length,
                                               e->clock.position}});
      }
      e->transport_held = 0; /* #262: transport is running; re-arm the hold edge */
      const int wrapped = le_loop_clock_tick(&e->clock);
      if (wrapped) {
        e->loop_iteration++;
        /* A loop of one beat, or a grid-free one shorter than that, leaves
         * its beat index at zero throughout. Re-arm on the actual wrap so
         * every loop top clicks even without a beat-index transition. */
        if (e->grid_total_beats <= 1) e->grid_prev_beat = -1;
      }
      /* Which tracks' grid arms fire on this tick: read by the Once check
       * below, which runs after the arms so it sees what they did. */
      uint8_t fired[LE_MAX_TRACKS] = {0};
      uint32_t parks = 0; /* #1782: tracks whose fired end parks */
      /* Grid-armed fire check. The loop top (wrap) is every division's
       * boundary AND the layer boundary, so it fires everything — the exact
       * pre-A3 behavior, and the whole behavior when the quantize division is
       * OFF. With a division set and a loop-locked grid live, a mid-loop
       * subdivision boundary — the first frame whose loop-locked subdivision
       * index differs from the previous frame's (le_grid_loop_subdiv_at over
       * the ACTUAL length, never nominal-BPM multiples) — also fires, except
       * an overdubbing track's punch-out, which stays at the layer boundary
       * (D8: overdub end unchanged). Reading the live division here is what
       * re-evaluates a pending arm on a granularity change: the next check
       * simply uses the new division, and OFF reverts to loop-top-only.
       * Stateless per-frame index compare, gated on an actual trigger-0
       * pending so the dormant cost is a few flag reads. */
      /* Per track since slice 2b: each armed track is checked against ITS
       * OWN effective division (le_live_subdiv_ratio's override), so two
       * armed tracks can fire on different grids in the same lap. The wrap
       * still fires every one of them. */
      for (int qt = 0; qt < tc; ++qt) {
        le_track* pt = &e->tracks[qt];
        if (!pt->pending_record || pt->pending_trigger != 0) continue;
        int boundary = wrapped;
        /* A Sync/Band force-arm begins a DEFINING take, and
         * finalize_new_track's division-playback formula reads a phase locked
         * to the primary's loop top — which only holds if the take began
         * there. A subdivision boundary would start it a quarter (or an
         * eighth) into the primary's cycle and the sub-loop would play
         * rotated by that much. Keyed on the ARM's nature, so it covers a
         * per-track division and a global one alike. */
        const int sync_defining_arm =
            load_i32(&pt->a_state) == LE_TRACK_EMPTY &&
            le_take_starts_at_top(e, qt);
        if (!boundary && !sync_defining_arm) {
          int64_t sn, sd;
          if (le_live_subdiv_ratio(e, qt, &sn, &sd)) {
            const int32_t p = e->clock.position; /* just ticked to p >= 1 */
            boundary =
                le_grid_loop_subdiv_at(p, e->clock.length, sn, sd) !=
                le_grid_loop_subdiv_at(p - 1, e->clock.length, sn, sd);
          }
        }
        /* Fire the grid-armed pending record so a deferred start/finalize/
         * overdub lands exactly on the grid. Signal-triggered arms fire in
         * process_input_frame, not here. handle_record enforces the
         * one-capturer hand-off. */
        if (boundary &&
            (wrapped || load_i32(&pt->a_state) != LE_TRACK_OVERDUBBING)) {
          /* Band keeps one section (#1323): a take or a punch-in armed on a
           * section while none sounded, and another section sounds by its
           * top, becomes a Record waiting for that section's end. */
          if (le_band_section(e, qt) && le_handoff_convert_arm(e, qt, frame)) {
            continue;
          }
          pt->pending_record = 0;
          store_i32(&pt->a_pending, 0);
          /* The Rec-mode Stop's park waited for this end (#1782): it lands
           * below, after every arm this boundary fires. */
          if (pt->park & LE_PARK_ARMED) {
            parks |= 1u << qt;
          } else if (!le_stop_awaits_capture(e, qt)) {
            /* A stop that waits here ends the capture itself. */
            e->fire_after_mix = 1;
            handle_record(e, qt, frame);
            e->fire_after_mix = 0;
          }
          fired[qt] = 1;
        }
      }
      /* Band's one-section handoff (#1323): on the primary's top after the
       * sounding section's lap end. */
      le_band_handoff_tick(e, wrapped, frame);
      if (wrapped && e->start_waits != 0u) le_start_waits_land(e, frame);
      /* The parks armed ends wait for (#1782), after the arms above, so none
       * of them restarts the parked transport. The mutes that waited spare
       * the tail. */
      for (int qt = 0; parks && qt < tc; ++qt) {
        if (!(parks & (1u << qt))) continue;
        le_track* pt = &e->tracks[qt];
        uint32_t waited = 0;
        for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
          if (pt->lanes[l].pending_mute) waited |= 1u << l;
        }
        le_park(e, qt, waited, frame);
      }
      /* Once (slice 2b): a one-shot track whose own lap ended on this tick
       * stops here, after the arms above have done what they were queued
       * for. */
      for (int32_t c = 0; e->waits != e->start_waits && c < tc; ++c) {
        le_stop_wait_edge(e, c, frame);
      }
      le_shared_clock_one_shots(e, tc, fired, frame);
    } else if (e->clock_resume != 0u) {
      /* Stopped by an external clock's Stop: the position is kept for its
       * Continue. The effects' beat runs on, as in any held rig. */
      e->transport_held = 1;
    } else {
      le_transport_park(e, frame);
    }
  }
  /* Free/Song mode (B2b, index Architecture §4; broadened to SONG by B4):
   * each track's own clock advances independently of the shared master
   * above, which stays permanently dormant (e->clock.length == 0) in either
   * mode — a single guarded call so this diff stays inspectable at a
   * glance, and provably UNREACHABLE (not merely untested) when
   * a_looper_mode is neither FREE nor SONG. [free_or_song] is that mode
   * test, read once per BLOCK by le_engine_process. */
  if (free_or_song) {
    for (int t = 0; t < tc; ++t) {
      advance_track_clock_frame(e, t, st[t], frame);
    }
  }
  if (e->waits != e->start_waits) le_stops_step(e, frame);
  if (e->stops_landed != 0u) le_stops_settle(e);
  e->frame_counted = 0;
}

/* ---- per-block setup snapshots ----
 *
 * The per-lane / per-monitor effect chains are snapshotted ONCE per buffer: the
 * control thread applies fx edits at buffer granularity, so the audio thread
 * reads each lane's published type/count/params once here and works off the
 * stack copy until a deferred capture publishes a new image; that boundary
 * refreshes only the affected track. has_fx gates the
 * chain so a lane with no effects skips it. `static inline` so these fold into
 * le_engine_process; out-params are the caller's stack arrays. */

/* Whether lane [ln]'s chain sleeps this buffer (#1870). An EMPTY track's
 * lane feeds its chain silence, so once the chain's output has stayed under
 * LE_FX_DRAIN_FLOOR for its whole tail (le_fx_chain_quiet_frames, counted
 * from [clock], the FX clock frame of the snapshot) nothing it holds can
 * sound, and running it every frame for the run-on-silence rule buys
 * nothing anyone hears. So it stops, as a DAW suspends a device whose input
 * and output have fallen silent (Ableton's device sleep, REAPER's
 * auto-bypass on silence, a VST3 host's silence flags). It runs again from
 * its own state, everything in it below the floor, when the track leaves
 * EMPTY (a recording starts with its chain running) or the chain is edited
 * (a_fx_gen), which could make what it holds sound. A chain with a hosted
 * plugin never sleeps. The quiet is counted only while the track is EMPTY,
 * so a Clear's Post tail drains first. [out_loud] covers every frame the
 * chain ran since the last snapshot: the block's jobs have joined. */
static inline int le_lane_chain_sleeps(le_lane* ln, int empty, int32_t n,
                                       const int32_t* types,
                                       const int32_t* enabled, int sr, int cap,
                                       uint32_t clock) {
  const uint32_t gen =
      atomic_load_explicit(&ln->a_fx_gen, memory_order_relaxed);
  if (empty && gen == ln->fx_quiet_gen && !ln->fx.out_loud) {
    if (ln->fx_asleep) return 1;
    const int32_t quiet = (int32_t)(clock - ln->fx_quiet_since);
    if (quiet >= 0) {
      /* Once per generation: the horizon moves only with an edit. */
      if (ln->fx_quiet_need == 0) {
        ln->fx_quiet_need = le_fx_chain_quiet_frames(&ln->fx, n, types, enabled, sr,
                                                     cap);
      }
      const int32_t need = ln->fx_quiet_need;
      if (need >= 0 && quiet >= need) ln->fx_asleep = 1;
      return ln->fx_asleep;
    }
  }
  ln->fx.out_loud = 0;
  if (gen != ln->fx_quiet_gen) ln->fx_quiet_need = 0;
  ln->fx_quiet_gen = gen;
  ln->fx_quiet_since = clock;
  ln->fx_asleep = 0;
  return 0;
}

/* Snapshots every active track LANE's effect chain into the caller's arrays.
 * fx_enabled carries the per-slot EFFECTIVE enable bit (D-EFFBITS:
 * chain-enabled && slot-enabled) — the only enable view the audio thread ever
 * consumes; fx_apply_chain never distinguishes chain from slot. has_fx gating
 * is UNCHANGED by the enable flags: a lane with a disabled chain still enters
 * fx_apply_chain so in-flight enable ramps can settle — only settled slots
 * are skipped, inside the chain (D-BITEXACT). */
static inline LE_AUDIO_HOT_AT(0) void snapshot_lane_fx(
    le_engine* e, int tc, uint32_t track_mask, const int32_t* lane_n,
    int32_t fx_count[][LE_MAX_LANES], int32_t fx_pre_count[][LE_MAX_LANES],
    int32_t fx_type[][LE_MAX_LANES][LE_FX_MAX],
    float fx_params[][LE_MAX_LANES][LE_FX_MAX][LE_FX_PARAMS],
    int32_t fx_enabled[][LE_MAX_LANES][LE_FX_MAX], int has_fx[][LE_MAX_LANES],
    uint64_t log_frame, uint32_t clock) {
  /* While a performance is armed, a parameter that differs from the one
   * this slot held at the last snapshot is logged here, at the frame the
   * callback first applies it (#887 part 4): the setters' own stamp could
   * be a block early or late. */
  const int log = e->perf.armed;
  const int sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  for (int t = 0; t < tc; ++t) {
    if (!(track_mask & (1u << t))) continue;
    const int empty = load_i32(&e->tracks[t].a_state) == LE_TRACK_EMPTY;
    for (int l = 0; l < lane_n[t]; ++l) {
      le_lane* ln = &e->tracks[t].lanes[l];
      has_fx[t][l] = 0;
      int32_t n = load_i32(&ln->a_fx_count);
      if (n < 0) n = 0;
      if (n > LE_FX_MAX) n = LE_FX_MAX;
      fx_count[t][l] = n;
      /* The Pre/Post split (slice 3e). Clamped against the count read in this
       * same snapshot, because the two atomics are published by separate
       * stores and either order can be read torn: an over-long Pre run would
       * have the frame treat Post entries as printed and skip them. */
      int32_t pre = load_i32(&ln->a_fx_pre_count);
      if (pre < 0) pre = 0;
      if (pre > n) pre = n;
      fx_pre_count[t][l] = pre;
      const int32_t chain_on = load_i32(&ln->a_fx_chain_enabled);
      for (int s = 0; s < n; ++s) {
        const int32_t ty = load_i32(&ln->a_fx_type[s]);
        const int same_type = fx_type[t][l][s] == ty;
        fx_type[t][l][s] = ty;
        if (ty != LE_FX_NONE) has_fx[t][l] = 1;
        fx_enabled[t][l][s] = chain_on && load_i32(&ln->a_fx_enabled[s]);
        /* Only what the type reads: the rest of the row is never looked
         * at, so the width costs nothing here. */
        const int32_t w = le_fx_param_width(ty);
        /* A slot retyped by a granular command: the log carries that type
         * (apply_command), which perf_render answers with its defaults, so
         * what differs from them is what moved. A lane recipe logs its own
         * values and writes them into this view first (lane_recipe_log), so
         * it never reaches here retyped. */
        float base[LE_FX_PARAMS];
        if (log && !same_type) le_fx_defaults(ty, base);
        for (int p = 0; p < w; ++p) {
          const float v = load_f32(&ln->a_fx_param[s][p]);
          if (log && (same_type ? fx_params[t][l][s][p] : base[p]) != v) {
            le_plog_push(e, log_frame,
                         (le_command){.code = LE_PLOG_SET_LANE_FX_PARAM,
                                      .fx = {t, l, LE_PLOG_FX_PARAM_PACK(s, p),
                                             (int32_t)f32_to_bits(v)}});
          }
          fx_params[t][l][s][p] = v;
        }
      }
      /* A rack runs even when every entry is LE_FX_NONE: its output side
       * still applies, and its crossfade must keep following its pedals
       * (le_fx_chan_snapshot). */
      if (le_fx_chan_snapshot(ln->fx.chan, &ln->fx.chan_any, n,
                              ln->a_fx_chan_in, ln->a_fx_chan_out,
                              ln->a_fx_chan_gl_bits, ln->a_fx_chan_gr_bits,
                              ln->a_fx_chan_level_bits, ln->a_fx_chan_rack)) {
        has_fx[t][l] = 1;
      }
      /* A chain that has rung out on an EMPTY track sleeps (#1870): not
       * processed, so the track can take the idle skip and needs no job. */
      if (has_fx[t][l] &&
          le_lane_chain_sleeps(ln, empty, n, fx_type[t][l], fx_enabled[t][l],
                               sr, e->fx_delay_frames, clock)) {
        has_fx[t][l] = 0;
      }
      /* A slot the chain will NOT process this buffer (chain skipped, beyond
       * the active count, or LE_FX_NONE) cannot advance its enable ramp; if
       * its effective bit is 0, settle it to bypass now so a processing gap
       * never strands a ramp mid-fade — resumption then always re-enters
       * through fx_apply_chain's clean settled-edge reset [B7]. Enabled
       * slots keep their state across gaps, except that an octaver whose
       * hop counter fell off the engine clock restarts on its own schedule
       * when it is next ticked (fx_octaver, #941). Audio-thread write to
       * audio-owned DSP state. */
      for (int s = 0; s < LE_FX_MAX; ++s) {
        if (le_fx_enable_settled_bypassed(&ln->fx, s)) continue;
        const int unprocessed =
            !has_fx[t][l] || s >= n || fx_type[t][l][s] == LE_FX_NONE;
        if (unprocessed && !(chain_on && load_i32(&ln->a_fx_enabled[s]))) {
          le_fx_enable_force_bypass(&ln->fx, s);
        }
      }
    }
  }
}

/* Snapshots each hardware input's single live-monitor chain: the input-level
 * enable (gated by loopback exclusion) plus the chain's output mask / volume /
 * mute / effects — the monitor mirror of snapshot_lane_fx, one chain per input,
 * including the per-slot effective enable bits (D-EFFBITS). */
static inline LE_AUDIO_HOT_AT(12) void snapshot_monitor_fx(
    le_engine* e, int ch_in, uint32_t excluded, int* mon_on, uint32_t* mon_out,
    float* mon_vol, int* mon_mut, int32_t* mon_fx_count,
    int32_t mon_fx_type[][LE_FX_MAX],
    float mon_fx_params[][LE_FX_MAX][LE_FX_PARAMS],
    int32_t mon_fx_enabled[][LE_FX_MAX], int* mon_has_fx, float* mon_gl,
    float* mon_gr, uint64_t log_frame) {
  const int log = e->perf.armed;
  /* The tuner's temporary mute ORs into the player's persistent one, so the
   * whole monitor path below treats it as a mute without either flag
   * changing the other (#1229). */
  const uint32_t tuner_mute =
      atomic_load_explicit(&e->a_tuner_mute_mask, memory_order_relaxed);
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    /* the device's channels, then every instrument source (#1197) */
    if (c < LE_MAX_CHANNELS && c >= ch_in) continue;
    le_monitor_input* m = &e->monitors[c];
    mon_on[c] = le_live_monitor_on(e, c, load_i32(&m->a_enabled)) &&
                !(c < LE_MAX_CHANNELS && (excluded & (1u << c)));
    mon_out[c] = atomic_load_explicit(&m->a_output_mask, memory_order_relaxed);
    mon_vol[c] = load_f32(&m->a_vol_bits);
    mon_gl[c] = load_f32(&m->a_pan_gl_bits);
    mon_gr[c] = load_f32(&m->a_pan_gr_bits);
    mon_mut[c] = load_i32(&m->a_muted) ||
                 (c < LE_MAX_CHANNELS && (tuner_mute & (1u << c)) != 0u);
    mon_has_fx[c] = 0;
    int32_t n = load_i32(&m->a_fx_count);
    if (n < 0) n = 0;
    if (n > LE_FX_MAX) n = LE_FX_MAX;
    mon_fx_count[c] = n;
    const int32_t chain_on = load_i32(&m->a_fx_chain_enabled);
    for (int s = 0; s < n; ++s) {
      const int32_t ty = load_i32(&m->a_fx_type[s]);
      const int same_type = mon_fx_type[c][s] == ty;
      mon_fx_type[c][s] = ty;
      if (ty != LE_FX_NONE) mon_has_fx[c] = 1;
      mon_fx_enabled[c][s] = chain_on && load_i32(&m->a_fx_enabled[s]);
      const int32_t w = le_fx_param_width(ty); /* see snapshot_lane_fx */
      float base[LE_FX_PARAMS];
      if (log && !same_type) le_fx_defaults(ty, base);
      for (int p = 0; p < w; ++p) {
        const float v = load_f32(&m->a_fx_param[s][p]);
        if (log && (same_type ? mon_fx_params[c][s][p] : base[p]) != v) {
          le_plog_push(e, log_frame,
                       (le_command){.code = LE_PLOG_SET_LANE_FX_PARAM,
                                    .fx = {c, LE_PLOG_LANE_INPUT,
                                           LE_PLOG_FX_PARAM_PACK(s, p),
                                           (int32_t)f32_to_bits(v)}});
        }
        mon_fx_params[c][s][p] = v;
      }
    }
    /* A rack runs even when every entry is LE_FX_NONE (snapshot_lane_fx). */
    if (le_fx_chan_snapshot(m->fx.chan, &m->fx.chan_any, n, m->a_fx_chan_in,
                            m->a_fx_chan_out, m->a_fx_chan_gl_bits,
                            m->a_fx_chan_gr_bits, m->a_fx_chan_level_bits,
                            m->a_fx_chan_rack)) {
      mon_has_fx[c] = 1;
    }
    /* Settle unprocessed disabled slots (see snapshot_lane_fx). The monitor
     * chain additionally stops running while the input is off or muted
     * (mix_monitors_frame), so those gaps are covered here too. */
    for (int s = 0; s < LE_FX_MAX; ++s) {
      if (le_fx_enable_settled_bypassed(&m->fx, s)) continue;
      const int unprocessed = !mon_on[c] || mon_mut[c] || !mon_has_fx[c] ||
                              s >= n || mon_fx_type[c][s] == LE_FX_NONE;
      if (unprocessed && !(chain_on && load_i32(&m->a_fx_enabled[s]))) {
        le_fx_enable_force_bypass(&m->fx, s);
      }
    }
  }
}

/* Snapshots one bus-stage chain owner (a track's Track-stage chain or the
 * Master insert, le_fx_bus) into the caller's arrays — the exact chain block
 * of snapshot_lane_fx / snapshot_monitor_fx for the new owners, including the
 * effective enable bits (D-EFFBITS) and the settle-unprocessed-disabled-slots
 * pass. *has_fx is the topology gate: FALSE when the chain is empty
 * (a_fx_count == 0, or every active entry is LE_FX_NONE), and D-TRACKROUTE
 * keys routing off exactly this bit — an empty chain must leave the
 * legacy path untouched (bit-identical), while enabled-ness only ever toggles
 * DSP inside fx_apply_chain, never topology. */
static inline LE_AUDIO_HOT_AT(1) void snapshot_bus_fx(le_engine* e, le_fx_bus* b,
                                   int32_t* bus_fx_count,
                                   int32_t* bus_fx_pre_count,
                                   int32_t bus_fx_type[LE_FX_MAX],
                                   float bus_fx_params[LE_FX_MAX][LE_FX_PARAMS],
                                   int32_t bus_fx_enabled[LE_FX_MAX],
                                   int* bus_has_fx, int32_t log_code,
                                   int32_t log_owner, uint64_t log_frame) {
  /* Owner [log_owner] logs its parameter changes as [log_code] (0: not at
   * all) at the frame they are applied, as the lanes do (snapshot_lane_fx):
   * an output bus, or a track (as its lane LE_PLOG_LANE_TRACK). A slot whose
   * type changed logs each parameter that differs from the type's defaults:
   * whatever retyped it logged the type, which perf_render answers with
   * those defaults. */
  const int log = log_code != 0 && e->perf.armed;
  const int32_t log_lane =
      log_code == LE_PLOG_SET_LANE_FX_PARAM ? LE_PLOG_LANE_TRACK : 0;
  *bus_has_fx = 0;
  int32_t n = load_i32(&b->a_fx_count);
  if (n < 0) n = 0;
  if (n > LE_FX_MAX) n = LE_FX_MAX;
  *bus_fx_count = n;
  /* The Pre/Post split, clamped against the count read beside it — the lane
   * rule (slice 3e). Only the TRACK instance ever carries a non-zero one. */
  int32_t pre = load_i32(&b->a_fx_pre_count);
  if (pre < 0) pre = 0;
  if (pre > n) pre = n;
  *bus_fx_pre_count = pre;
  const int32_t chain_on = load_i32(&b->a_fx_chain_enabled);
  for (int s = 0; s < n; ++s) {
    const int32_t ty = load_i32(&b->a_fx_type[s]);
    const int same_type = bus_fx_type[s] == ty;
    bus_fx_type[s] = ty;
    if (ty != LE_FX_NONE) *bus_has_fx = 1;
    bus_fx_enabled[s] = chain_on && load_i32(&b->a_fx_enabled[s]);
    const int32_t w = le_fx_param_width(ty); /* see snapshot_lane_fx */
    /* A retyped slot: perf_render seeded the type's defaults when it read
     * the type, so what differs from them is what moved. */
    float base[LE_FX_PARAMS];
    if (log && !same_type) le_fx_defaults(ty, base);
    for (int p = 0; p < w; ++p) {
      const float v = load_f32(&b->a_fx_param[s][p]);
      if (log && (same_type ? bus_fx_params[s][p] : base[p]) != v) {
        le_plog_push(e, log_frame,
                     (le_command){.code = log_code,
                                  .fx = {log_owner, log_lane,
                                         LE_PLOG_FX_PARAM_PACK(s, p),
                                         (int32_t)f32_to_bits(v)}});
      }
      bus_fx_params[s][p] = v;
    }
  }
  /* A rack runs even when every entry is LE_FX_NONE (snapshot_lane_fx). */
  if (le_fx_chan_snapshot(b->fx.chan, &b->fx.chan_any, n, b->a_fx_chan_in,
                          b->a_fx_chan_out, b->a_fx_chan_gl_bits,
                          b->a_fx_chan_gr_bits, b->a_fx_chan_level_bits,
                          b->a_fx_chan_rack)) {
    *bus_has_fx = 1;
  }
  /* Settle unprocessed disabled slots (see snapshot_lane_fx): an empty bus
   * chain runs nothing at all, so every disabled slot's ramp settles here. */
  for (int s = 0; s < LE_FX_MAX; ++s) {
    if (le_fx_enable_settled_bypassed(&b->fx, s)) continue;
    const int unprocessed =
        !*bus_has_fx || s >= n || bus_fx_type[s] == LE_FX_NONE;
    if (unprocessed && !(chain_on && load_i32(&b->a_fx_enabled[s]))) {
      le_fx_enable_force_bypass(&b->fx, s);
    }
  }
}

/* The All tracks chain's DSP state is NOT its config block's `fx` — one
 * config drives one instance per output bus (slice 3e) — so its per-buffer
 * cache and its settled bypasses are applied to every instance here, after
 * snapshot_bus_fx has read the shared config. */
static inline void snapshot_all_tracks_instances(le_engine* e, int ch_out,
                                                 int32_t count, int has_fx,
                                                 const int32_t* fx_type) {
  le_fx_bus* b = &e->all_tracks;
  const int32_t chain_on = load_i32(&b->a_fx_chain_enabled);
  int bus_n = (ch_out + 1) / 2;
  if (bus_n > LE_MAX_OUTPUT_BUSES) bus_n = LE_MAX_OUTPUT_BUSES;
  for (int k = 0; k < bus_n; ++k) {
    le_fx_chan_snapshot(e->all_tracks_fx[k].chan, &e->all_tracks_fx[k].chan_any,
                        count, b->a_fx_chan_in, b->a_fx_chan_out,
                        b->a_fx_chan_gl_bits, b->a_fx_chan_gr_bits,
                        b->a_fx_chan_level_bits, b->a_fx_chan_rack);
    for (int s = 0; s < LE_FX_MAX; ++s) {
      const int unprocessed =
          !has_fx || s >= count || fx_type[s] == LE_FX_NONE;
      if (unprocessed && !(chain_on && load_i32(&b->a_fx_enabled[s]))) {
        le_fx_enable_force_bypass(&e->all_tracks_fx[k], s);
      }
    }
  }
}

/* Snapshots every track's Track-stage chain (le_track.bus) — the per-track
 * fan-out of snapshot_bus_fx. trk_has_fx[t] false (the empty chain, the
 * default and the migration state) keeps mix_tracks_frame's per-lane routing
 * path bit-identical to today: the bus accumulator must not engage at all. */
static inline void snapshot_track_fx(
    le_engine* e, int tc, int32_t* trk_fx_count, int32_t* trk_fx_pre_count,
    int32_t trk_fx_type[][LE_FX_MAX],
    float trk_fx_params[][LE_FX_MAX][LE_FX_PARAMS],
    int32_t trk_fx_enabled[][LE_FX_MAX], int* trk_has_fx,
    uint64_t log_frame) {
  for (int t = 0; t < tc; ++t) {
    snapshot_bus_fx(e, &e->tracks[t].bus, &trk_fx_count[t],
                    &trk_fx_pre_count[t], trk_fx_type[t], trk_fx_params[t],
                    trk_fx_enabled[t], &trk_has_fx[t],
                    LE_PLOG_SET_LANE_FX_PARAM, t, log_frame);
  }
}

/* Fills pick[0 .. lanes) with each lane's render for the key {rev, take,
 * semitones, quant, out_len}; 0 (pick partly filled) unless every lane holds
 * one. */
static int le_src_pick(le_engine* e, int t, int32_t lanes, uint32_t rev,
                       int32_t take, int32_t semitones,
                       const le_loop_quant* quant, int32_t out_len,
                       const le_wet_entry** pick) {
  le_track* tr = &e->tracks[t];
  for (int l = 0; l < lanes; ++l) {
    pick[l] = NULL;
    /* A lane playing its heard image (#1713) takes a render that carries
     * the image first. Until one lands it takes the clean take's render,
     * and the lane plays its clean take at the track's pitch
     * (le_heard_lane_wet), never the image at its own. */
    for (int need = le_heard_lane_plays(e, t, l);
         need >= 0 && pick[l] == NULL; --need) {
      for (int i = 0; i < LE_SRC_CANDIDATES && pick[l] == NULL; ++i) {
        const le_wet_entry* c = atomic_load_explicit(&tr->lanes[l].a_src[i],
                                                     memory_order_acquire);
        if (c != NULL &&
            le_src_entry_fits(c, rev, take, semitones, quant, out_len, need)) {
          pick[l] = c;
        }
      }
    }
    if (pick[l] == NULL) return 0;
  }
  return 1;
}

/* Fills pick[0 .. lanes) with the renders [tr] sounds now, 0 unless they are
 * the wanted ones but for how Quantize moves the notes (SEG-306): after a
 * change of that setting the track plays on as it was until the new render
 * lands. They are pinned, so they last. None is coming with the cache off. */
static int le_src_keep(le_engine* e, const le_track* tr, int32_t lanes,
                       uint32_t rev, int32_t take, int32_t semitones,
                       const le_loop_quant* quant, int32_t out_len,
                       const le_wet_entry** pick) {
  if (tr->src_ent[0] == NULL ||
      le_loop_quant_same(&tr->src_ent[0]->quant, quant) ||
      atomic_load_explicit(&e->a_fx_cache_cap, memory_order_relaxed) <= 0) {
    return 0;
  }
  for (int l = 0; l < lanes; ++l) {
    pick[l] = tr->src_ent[l];
    if (pick[l] == NULL || !le_src_entry_fits(pick[l], rev, take, semitones,
                                              &pick[l]->quant, out_len, 0)) {
      return 0;
    }
  }
  return 1;
}

/* Selects each track's source for this buffer (#1179 Part 3a): its lanes'
 * renders when the track wants one — transposed and not bypassed, playing
 * over another span with Pitch Unchanged (Part 4a-ii: a stretch to the span,
 * within the 0.5 % tolerance), or with its notes moved (SEG-306) — and EVERY
 * active lane holds a
 * render for its current key (content, pitch, length), else the dry takes
 * through the varispeed head, so a track never plays two lanes at two
 * pitches and its timing is exact either way. A track that wants a stretch
 * it does not hold yet plays through the pitch bridge instead (#1675): its
 * dry takes, or its plain Transpose renders, at their own pitch. A change of
 * source, or of the bridge, starts the turn window with the equal-power law
 * at the same index — the old source keeps reading, its render pinned (E4),
 * through the bridge if it was bridged — and logs what now sounds. A window
 * that has ended releases its pins. */
static void le_transpose_select(le_engine* e, int tc, const int32_t* lane_n,
                                uint64_t frame) {
  e->bridge_hop = le_bridge_hop(e->sample_rate);
  for (int t = 0; t < tc; ++t) {
    le_track* tr = &e->tracks[t];
    for (int l = 0; l < LE_MAX_LANES && tr->turn_left == 0; ++l) {
      if (tr->turn_ent[l] == NULL) continue;
      tr->turn_ent[l] = NULL;
      atomic_store_explicit(&tr->a_turn_src[l], NULL, memory_order_release);
    }
    const int32_t want = e->transpose_bypass ? 0 : tr->transpose_st;
    const int32_t take = load_i32(&tr->lanes[0].a_len);
    const int32_t want_out = le_track_want_out(e, tr);
    const le_wet_entry* pick[LE_MAX_LANES] = {NULL};
    const uint32_t rev =
        atomic_load_explicit(&tr->a_src_key, memory_order_acquire);
    const le_loop_quant quant = le_track_want_quant(e, tr);
    /* A print is of the take as played: none plays while the track wants a
     * pitch or moved notes. */
    const int altered = want != 0 || quant.set != 0;
    if (altered && !tr->take_altered) le_track_disengage_prints(tr);
    if (!altered && tr->take_altered) {
      /* The live chains hold the altered take: a print waits for a complete
       * lap of the take as played (#939, SEG-314). */
      tr->bus_run.restart = 1;
      for (int l = 0; l < LE_MAX_LANES; ++l) tr->lanes[l].run.restart = 1;
    }
    tr->take_altered = altered;
    int engaged = (want != 0 || want_out != take || quant.set != 0) &&
                  lane_n[t] > 0 &&
                  (le_src_pick(e, t, lane_n[t], rev, take, want, &quant,
                               want_out, pick) ||
                   le_src_keep(e, tr, lane_n[t], rev, take, want, &quant,
                               want_out, pick));
    /* Off its span with no stretch render yet (Pitch Unchanged pending, or
     * refused by the cache cap): the pitch bridge plays the take at its own
     * pitch (#1675), from the track's plain Transpose render when every
     * lane holds one, so a transposed track keeps its pitch too, and one
     * with Quantize its corrected notes (or the ones it sounds now). */
    const int bridge = !engaged && want_out != take && lane_n[t] > 0;
    if (bridge && (want != 0 || quant.set != 0)) {
      engaged =
          le_src_pick(e, t, lane_n[t], rev, take, want, &quant, take, pick) ||
          le_src_keep(e, tr, lane_n[t], rev, take, want, &quant, take, pick);
    }
    le_track_bridge* tb = &e->bridges[t];
    int changed = bridge != tb->on;
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      if (!engaged) pick[l] = NULL;
      changed |= pick[l] != tr->src_ent[l];
    }
    /* A bridge sounds the span in force: a later retime while it bridges
     * moves the span, not the source. */
    if (!changed && bridge) store_i32(&tr->a_src_out, want_out);
    if (!changed) continue;
    int32_t len;
    (void)le_track_song_position(e, tr, &len);
    const int32_t F = seam_xfade_frames(e);
    /* An overdub on a quantized track drops the corrected copy as it starts
     * (SEG-306), so it fades too. */
    const int32_t state = load_i32(&tr->a_state);
    const int32_t turn =
        (state == LE_TRACK_PLAYING || state == LE_TRACK_OVERDUBBING) &&
                len >= 2 * F
            ? F
            : 0;
    tr->prev_head = tr->head;
    tr->turn_frames = turn;
    tr->turn_left = turn;
    le_turn_sources(tr, 1);
    tb->turn = tb->on;
    /* A bridge that starts lays its grains on the head at its first frame. */
    if (bridge && !tb->on) {
      for (int l = 0; l < LE_MAX_LANES; ++l) tb->lane[l].live = 0;
    }
    tb->on = bridge;
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      tr->src_ent[l] = pick[l];
      atomic_store_explicit(&tr->a_src_pin[l], (le_wet_entry*)pick[l],
                            memory_order_release);
    }
    tr->transpose_eff = engaged ? want : 0;
    store_i32(&tr->a_transpose_eff, tr->transpose_eff);
    /* The bridge sounds the pitch the span's render will: the snapshot's
     * pitch_effective_cents reads 0 from the first frame. */
    store_i32(&tr->a_src_out, bridge                ? want_out
                              : pick[0] != NULL ? pick[0]->out_len
                                                : 0);
    le_source_len_log(e, tr, frame);
    le_transpose_log(e, tr, frame, turn);
  }
  /* on is set only above, so this is the whole buffer's answer; a turn's
   * old head counts while its window mixes. */
  int any = 0;
  for (int t = 0; t < tc; ++t) {
    any |= e->bridges[t].on |
           (e->tracks[t].turn_left > 0 && e->bridges[t].turn);
  }
  e->bridge_any = any;
}

/* Whether a Pre slot [0, pre) of the chain [fx] runs ([a_type], [a_pre],
 * [a_count]) holds a clock LFO still sliding back onto the clock after a rate
 * move (le_fx_lfo_relocking, #1620). Audio thread. */
static inline int le_pre_lfo_relocking(const le_fx_state* fx,
                                       _Atomic int32_t* a_type,
                                       _Atomic int32_t* a_enabled,
                                       _Atomic int32_t* a_chain_enabled,
                                       _Atomic int32_t* a_pre,
                                       _Atomic int32_t* a_count) {
  /* Only a slot that plays: a bypassed one, or a chain switched off, is not
   * ticked, so its offset waits where it was and the print (of the chain
   * without it) does not depend on it. */
  if (!load_i32(a_chain_enabled)) return 0;
  int32_t pre = load_i32(a_pre);
  const int32_t count = load_i32(a_count);
  if (pre > count) pre = count;
  if (pre > LE_FX_MAX) pre = LE_FX_MAX;
  for (int32_t s = 0; s < pre; ++s) {
    if (load_i32(&a_enabled[s]) &&
        le_fx_lfo_relocking(fx, s, load_i32(&a_type[s]))) {
      return 1;
    }
  }
  return 0;
}

static inline int le_lane_lfo_relocking(le_lane* ln) {
  return le_pre_lfo_relocking(&ln->fx, ln->a_fx_type, ln->a_fx_enabled,
                              &ln->a_fx_chain_enabled, &ln->a_fx_pre_count,
                              &ln->a_fx_count);
}

/* Per-buffer wet-cache snapshot (FX v3 part 2): loads each lane's published
 * entry ONCE (acquire) and re-derives the lane's current cache key —
 * {a_audio_rev [R1], chain fingerprint (params + enabled), a_vol_bits (D-VOL),
 * a_len} — accepting the entry only when EVERY field matches. cache_ent[t][l]
 * is the buffer-stable verdict the mix step consumes (NULL = play live). Any
 * mismatch clears the lane's audio-local cache_active flag right here, so an
 * edit falls back to live processing within the same buffer [B4] — the chain
 * re-enters through the enable machinery's clean settled-bypass re-enable
 * edge (reset + staggered ring clear + warmup + ramp [B7]), which is what
 * makes the fallback click-free while the documented tail-drop happens.
 *
 * The same pass follows the live chain's RUN (#939): the key fields above
 * are compared against the ones the run began under, and a change marks the
 * run restarted (le_lane::run), so the engage step knows how many laps
 * the live chain has played with the material and chain a print reproduces.
 * Cost: a handful of loads per lane, plus the fingerprint refold
 * (le_lane_pre_fx_fingerprint — pure atomic loads + FNV math, RT-safe) only
 * when the lane's chain-edit generation (a_fx_gen) or loop top moved (once a
 * lap). */
static inline void snapshot_lane_cache(
    le_engine* e, int tc, const int32_t* lane_n,
    const le_wet_entry* cache_ent[][LE_MAX_LANES]) {
  for (int t = 0; t < tc; ++t) {
    le_track* tr = &e->tracks[t];
    const uint32_t rev =
        atomic_load_explicit(&tr->a_audio_rev, memory_order_acquire);
    /* The loop top the key folds (its place on the lap grid, for a clock
     * LFO, #1620). */
    const uint32_t top =
        atomic_load_explicit(&tr->a_top_clock, memory_order_relaxed);
    for (int l = 0; l < lane_n[t]; ++l) {
      le_lane* ln = &tr->lanes[l];
      cache_ent[t][l] = NULL;
      const uint32_t vol =
          atomic_load_explicit(&ln->a_vol_bits, memory_order_relaxed);
      const int32_t len = load_i32(&ln->a_len);
      /* Acquire: pairs with le_lane_fx_gen_bump's release, so the refold
       * below reads the edit the generation names. */
      const uint32_t gen =
          atomic_load_explicit(&ln->a_fx_gen, memory_order_acquire);
      /* The run (#939). The fingerprint is refolded only when its cheap
       * proxies moved: a generation bump (every chain edit, Post ones
       * included, so the refold decides) or the loop top it folds. */
      const int len_moved = len != ln->run_len;
      if (rev != ln->run_rev || vol != ln->run_vol || len_moved) {
        ln->run_rev = rev;
        ln->run_vol = vol;
        ln->run_len = len;
        ln->run.restart = 1;
      }
      /* The length too: a clock LFO's key folds the top's place on the
       * lap grid (#1620). */
      if (gen != ln->run_gen || top != ln->run_top || len_moved) {
        const uint64_t fp = le_lane_pre_fx_fingerprint(e, t, l);
        ln->run_gen = gen;
        ln->run_top = top;
        if (fp != ln->run_fp) {
          ln->run_fp = fp;
          ln->run.restart = 1;
        }
      }
      /* A clock LFO sliding back onto the clock after a rate move (#1620)
       * is not yet the chain a print reproduces: its run begins once it is
       * back on. */
      if (le_lane_lfo_relocking(ln)) ln->run.restart = 1;
      /* The full key check via the ONE shared predicate, against the key
       * the run just took. */
      const le_wet_entry* w =
          atomic_load_explicit(&ln->a_wet, memory_order_acquire);
      const int ok =
          w != NULL && le_wet_entry_key_matches(w, rev, ln->run_fp, vol, len);
      if (ok) {
        cache_ent[t][l] = w;
      } else if (load_i32(&ln->a_cache_active)) {
        store_i32(&ln->a_cache_active, 0); /* same-buffer live fallback [B4] */
      }
    }
  }
}

/* Each TRACK's whole-track print, checked once per buffer (slice 3e) — the
 * lane check's twin, with one deliberate difference: there is no verdict
 * memo. A track's key spans every part's chain, level, pan and mute as well
 * as its own Pre run, so a memo would need a generation bump on some fifteen
 * setters and a single missed one would play a render that no longer
 * describes the track. The refold is gated on the track having a Pre run it
 * could print instead (le_track_pre_printable), so any other track — every
 * track until something is put on its Pre run — costs a few relaxed loads.
 *
 * The refold also follows the track chain's RUN (#939), as the lane pass
 * does: a key change marks it restarted (le_track::bus_run). It runs
 * while that Pre run exists, published print or not, because the run has to
 * be known from its start: a print published several laps after the key
 * last changed must find that out at its loop top. */
static inline void snapshot_track_cache(le_engine* e, int tc,
                                        const le_wet_entry* track_ent[]) {
  const int cache_on =
      atomic_load_explicit(&e->a_fx_cache_cap, memory_order_relaxed) > 0;
  for (int t = 0; t < tc; ++t) {
    le_track* tr = &e->tracks[t];
    track_ent[t] = NULL;
    const le_wet_entry* w =
        atomic_load_explicit(&tr->a_track_wet, memory_order_acquire);
    if (!cache_on || load_i32(&tr->bus.a_fx_pre_count) <= 0 ||
        !le_track_pre_printable(e, t)) {
      /* Nothing it could print (the cache off, no Pre run, or a part with a
       * Post entry or a plugin): no refold, and any print still published
       * no longer describes the track. The key a printable run later has
       * differs from this zero, so that run begins then. */
      tr->bus_run_fp = 0;
      if (load_i32(&tr->a_track_cache_active)) {
        store_i32(&tr->a_track_cache_active, 0);
      }
      continue;
    }
    const uint32_t rev =
        atomic_load_explicit(&tr->a_audio_rev, memory_order_acquire);
    const int32_t len = load_i32(&tr->lanes[0].a_len);
    const uint64_t fp = le_track_pre_fingerprint(e, t);
    if (fp != tr->bus_run_fp || rev != tr->bus_run_rev ||
        len != tr->bus_run_len) {
      tr->bus_run_fp = fp;
      tr->bus_run_rev = rev;
      tr->bus_run_len = len;
      tr->bus_run.restart = 1;
    }
    if (le_pre_lfo_relocking(&tr->bus.fx, tr->bus.a_fx_type,
                             tr->bus.a_fx_enabled, &tr->bus.a_fx_chain_enabled,
                             &tr->bus.a_fx_pre_count, &tr->bus.a_fx_count)) {
      tr->bus_run.restart = 1; /* back on the clock first (#1620) */
    }
    if (w == NULL) {
      if (load_i32(&tr->a_track_cache_active)) {
        store_i32(&tr->a_track_cache_active, 0);
      }
      continue;
    }
    /* Unity stands in for the volume term: every part's level is inside the
     * rendered combination, so there is no separate one to key on. */
    const int ok =
        le_wet_entry_key_matches(w, rev, fp, f32_to_bits(1.0f), len);
    if (ok) {
      track_ent[t] = w;
    } else if (load_i32(&tr->a_track_cache_active)) {
      store_i32(&tr->a_track_cache_active, 0); /* same-buffer live fallback */
    }
  }
}

/* ---- per-frame core steps ----
 *
 * The fused heart of the per-frame loop, lifted into named steps. Each is
 * `static inline` and takes the per-block snapshot arrays (filled by the setup
 * steps above) plus the per-frame index, so the moved code is byte-identical to
 * the pre-S2 inline body — only the surrounding declarations became parameters. */

/* Per-frame input stage: input metering, sound-activated (input-level) record
 * firing, and the loopback latency harness. Returns 1 when the latency harness
 * owns this frame (it has written `out`; the caller must skip the rest of the
 * frame), else 0. */
/* ---- Chromatic tuner (LE_CMD_SET_TUNER_INPUT) ------------------------------
 *
 * Boxcar-decimate the armed input, run YIN over the decimated window, then
 * refine the coarse lag against a device-rate ring. Two structural rules keep
 * the whole thing off the callback's critical path, because the Tuner face
 * being open is an ordinary thing for a performer to do and a missed deadline
 * is an audible click:
 *
 * 1. NOTHING here is O(window) per frame. The device-rate ring is circular
 *    (see tuner_raw in engine_private.h); the decimated window still slides by
 *    a whole hop, but only once per hop.
 * 2. NO analysis runs to completion inside one callback. Both difference
 *    functions are resumable and are advanced by a per-frame budget
 *    (tuner_slice), so the ~184k serial double accumulates one detection costs
 *    at 96 kHz are spread over the ~30 blocks of its own hop instead of
 *    landing in one 333 us period.
 *
 * The needle sees the same numbers, roughly half a hop later — a pass is
 * 36-47% of its hop's budget, so ~10 ms at 96 kHz and ~16 ms at 48 kHz — on
 * top of the ~128 ms window the estimate already averages over. Against a
 * result consumed at a ~43 ms cadence that is invisible. */

/* Copies the tuner's device-rate ring into `out` (LE_TUNER_RAW floats), oldest
 * sample first — the contiguous chronological window the shifting FIFO used to
 * hand out directly. Returns 0, leaving `out` untouched, until the ring has
 * filled once. Audio thread; also the seam the ring's wrap is tested through. */
#ifndef LE_MIX_HEARD_TU
int le_tuner_raw_window(const le_engine* e, float* out) {
  if (e->tuner_raw_fill < LE_TUNER_RAW) return 0;
  /* Full, so the next write index is also the oldest sample. */
  const size_t head = (size_t)(LE_TUNER_RAW - e->tuner_raw_pos);
  memcpy(out, e->tuner_raw + e->tuner_raw_pos, sizeof(float) * head);
  if (e->tuner_raw_pos > 0) {
    memcpy(out + head, e->tuner_raw, sizeof(float) * (size_t)e->tuner_raw_pos);
  }
  return 1;
}
#endif /* LE_MIX_HEARD_TU */

static inline void tuner_publish(le_engine* e, float hz, float conf) {
  store_f32(&e->a_tuner_hz_bits, hz);
  store_f32(&e->a_tuner_conf_bits, conf);
}

_Static_assert(LE_TUNER_DECIM <= LE_REFINE_SPAN_MAX,
               "the tuner's refinement span fits le_lag_refine");

/* Starts a detection at a hop boundary: freezes both analysis windows (the
 * live ones keep moving under a pass that outlives this block) and opens the
 * coarse YIN pass. A window the detector declines — silence, or a band the
 * window is too short for — is settled here and now: "no pitch this frame" is
 * published as 0 Hz rather than held, because the UI decides how long to keep
 * showing the last good note and it cannot make that call if the engine hides
 * the gaps. */
static void tuner_begin(le_engine* e, int sr, int sr_d) {
  le_tuner_pass* p = &e->tuner_pass;
  p->sr = sr;
  memcpy(p->win, e->tuner_win, sizeof(p->win));
  if (!le_yin_begin(&p->yin, p->win, LE_TUNER_WIN, sr_d, LE_TUNER_MIN_HZ,
                    LE_TUNER_MAX_HZ, p->dp,
                    (int)(sizeof(p->dp) / sizeof(p->dp[0])))) {
    tuner_publish(e, 0.0f, 0.0f);
    return; /* stays IDLE: the next hop starts a fresh pass */
  }
  /* After le_yin_begin, not before: an armed tuner pointed at a silent input
   * takes the silence-floor early-out above, and freezing the device-rate ring
   * for it would be 8 KB of memcpy per hop that nothing ever reads. The freeze
   * instant is still this frame, so the refinement sees the same audio it
   * would have. le_yin_begin reads p->win only. */
  p->raw_valid = le_tuner_raw_window(e, p->raw);
  p->phase = LE_TUNER_PHASE_COARSE;
}

/* Peak-picks the finished coarse pass and either hands over to the refinement
 * or publishes the coarse estimate as it stands. */
static void tuner_coarse_done(le_engine* e) {
  le_tuner_pass* p = &e->tuner_pass;
  float period = 0.0f;
  le_yin_finish(&p->yin, &period, &p->conf);
  if (period <= 0.0f) {
    /* (0 Hz, 0 conf) is what "no pitch" looks like everywhere else in this
     * pipeline — tuner_begin's rejection publishes exactly that. Carrying
     * p->conf through here would emit a (0 Hz, conf > 0) pair nothing else
     * produces and no reader expects. Very nearly unreachable, since
     * tau >= minlag >= 2; le_yin_finish's parabolic step only guards
     * fabsf(denom) > 1e-9f, so a near-flat dp triple could still take it. */
    tuner_publish(e, 0.0f, 0.0f);
    p->phase = LE_TUNER_PHASE_IDLE;
    return;
  }
  /* The coarse period is in decimated samples; the refinement works at the
   * device rate, so scale before handing it over and divide by the device rate
   * on the way out. */
  p->coarse = period * (float)LE_TUNER_DECIM;
  /* The refinement declines the low end, where the lag is too long for the
   * ring to hold two of it and the coarse estimate is already sub-cent. */
  if (!p->raw_valid ||
      !le_refine_begin(&p->ref, p->coarse, LE_TUNER_DECIM, LE_TUNER_RAW)) {
    tuner_publish(e, (float)p->sr / p->coarse, p->conf);
    p->phase = LE_TUNER_PHASE_IDLE;
    return;
  }
  p->phase = LE_TUNER_PHASE_REFINE;
}

/* One block's worth of detection work: LE_TUNER_WORK_PER_FRAME inner
 * iterations per device frame, spent on whichever phase the in-flight pass is
 * in and carried across the coarse -> refine handover so a block is never left
 * half idle. Returns with the pass suspended mid-lag-loop; the next block
 * resumes it. */
static void tuner_slice(le_engine* e, uint32_t frames) {
  le_tuner_pass* p = &e->tuner_pass;
  long budget = (long)frames * LE_TUNER_WORK_PER_FRAME;
  while (budget > 0 && p->phase != LE_TUNER_PHASE_IDLE) {
    if (p->phase == LE_TUNER_PHASE_COARSE) {
      const int32_t was = p->yin.tau;
      const int done = le_yin_step(&p->yin, budget);
      budget -= (long)(p->yin.tau - was) * p->yin.integ;
      if (!done) return;
      tuner_coarse_done(e);
    } else {
      const int32_t was = p->ref.tau;
      const int done = le_refine_step(&p->ref, p->raw, budget);
      budget -= (long)(p->ref.tau - was) * p->ref.integ;
      if (!done) return;
      tuner_publish(e, (float)p->sr / le_refine_finish(&p->ref, p->coarse),
                    p->conf);
      p->phase = LE_TUNER_PHASE_IDLE;
    }
  }
}

/* Called once per block, and the first line is the whole cost when nothing is
 * armed.
 *
 * A boxcar of exactly LE_TUNER_DECIM is both the decimator and its own
 * anti-alias filter: its frequency response nulls at multiples of the
 * decimated rate, which is precisely where aliasing would fold in from. */
static void tuner_tap_block(le_engine* e, const float* in, uint32_t frames,
                            int ch_in, int sr) {
  const int32_t input = load_i32(&e->a_tuner_input);
  const int sr_d = sr / LE_TUNER_DECIM;
  /* Any block this function declines to tap is a gap in the analysis window.
   * A pass frozen across one would resume and publish a pitch derived entirely
   * from audio captured before the gap — arithmetically valid, silently
   * stale. Cheaper to abandon it and let the next hop start a fresh one: the
   * point of the slicing is that a pass costs one hop, not that any particular
   * pass has to survive. */
  if (input < 0 || input >= ch_in || in == NULL || sr_d <= LE_TUNER_MIN_HZ) {
    e->tuner_pass.phase = LE_TUNER_PHASE_IDLE;
    return;
  }
  /* Belt-and-braces: a device-rate change invalidates a frozen pass, since its
   * window was captured at the old rate and both the lag geometry and the
   * published Hz derive from it. Unreachable today — le_engine_configure
   * stores a_tuner_input = -1 and le_engine_start always calls it, so any
   * device (re)open disarms the tuner, and re-arming resets phase to IDLE —
   * but the check costs one comparison and what it prevents is a wrong
   * published pitch. */
  if (e->tuner_pass.phase != LE_TUNER_PHASE_IDLE && e->tuner_pass.sr != sr) {
    e->tuner_pass.phase = LE_TUNER_PHASE_IDLE;
  }

  for (uint32_t f = 0; f < frames; ++f) {
    const float raw = in[f * (uint32_t)ch_in + (uint32_t)input];

    /* Device-rate ring, kept in step with the decimated one so a detection
     * always has the same audio available at both rates. One store, no shift:
     * le_tuner_raw_window untangles the wrap for the reader. */
    e->tuner_raw[e->tuner_raw_pos] = raw;
    if (++e->tuner_raw_pos >= LE_TUNER_RAW) e->tuner_raw_pos = 0;
    if (e->tuner_raw_fill < LE_TUNER_RAW) ++e->tuner_raw_fill;

    e->tuner_acc += raw;
    if (++e->tuner_acc_n < LE_TUNER_DECIM) continue;
    const float s = e->tuner_acc / (float)LE_TUNER_DECIM;
    e->tuner_acc = 0.0f;
    e->tuner_acc_n = 0;

    if (e->tuner_fill < LE_TUNER_WIN) e->tuner_win[e->tuner_fill++] = s;
    if (e->tuner_fill < LE_TUNER_WIN) continue;

    /* Hop boundary. A pass still in flight keeps the window it froze and this
     * hop simply does not start one; it would cost nothing but one skipped
     * refresh, and no supported period reaches it. Two independent things
     * have to hold for that, and only the first is about the budget:
     *
     *   - a pass must finish within the hop it started in. tuner_slice gets
     *     LE_TUNER_WORK_PER_FRAME per device frame and a hop is
     *     LE_TUNER_HOP * LE_TUNER_DECIM = 2048 frames, so a hop is worth ~393k
     *     iterations against a worst-case pass of ~184k — the ~2x headroom
     *     LE_TUNER_WORK_PER_FRAME is chosen for. This holds at any block size,
     *     since the budget is per frame.
     *   - a block must not span two hop boundaries. tuner_slice runs ONCE per
     *     block, after this loop, but hops are counted per frame inside it: a
     *     block longer than 2048 frames would cross two boundaries with no
     *     slice in between — so the second would find the first's pass still
     *     in flight and skip it however large the budget is. Raising the
     *     budget would NOT buy headroom here; only a hop longer than the
     *     block does. No shipped path negotiates a period that large: the
     *     chooser offers [32, 64, 128, 256, 512] (bufferSizes in
     *     audio_setup_state.dart), and none of them lands above a hop. If one
     *     ever did, the single consequence is that the needle refreshes every
     *     second hop instead of every hop — ~86 ms rather than ~43 ms, still
     *     far finer than a needle needs to look continuous. Nothing is wrong,
     *     only coarser. */
    if (e->tuner_pass.phase == LE_TUNER_PHASE_IDLE) tuner_begin(e, sr, sr_d);

    /* Slide by one hop, so the next detect costs one memmove rather than one
     * per decimated sample. */
    memmove(e->tuner_win, e->tuner_win + LE_TUNER_HOP,
            sizeof(float) * (size_t)(LE_TUNER_WIN - LE_TUNER_HOP));
    e->tuner_fill = LE_TUNER_WIN - LE_TUNER_HOP;
  }

  tuner_slice(e, frames);
}

/* Input [c]'s sample [x] through the sound trigger's detector high-pass
 * (#1623): both sections, transposed direct form II. Returns the filtered
 * sample. Audio thread. */
static inline float le_trigger_hp(le_engine* e, int c, float x) {
  for (int k = 0; k < 2; ++k) {
    const float* b = e->trig_hp_c[k];
    float* z = e->trig_hp_z[c][k];
    const float y = b[0] * x + z[0];
    z[0] = b[1] * x - b[3] * y + z[1];
    z[1] = b[2] * x - b[4] * y;
    x = y;
  }
  if (!isfinite(x)) {
    /* A non-finite sample (a driver glitch) would stay in the states for
     * good and keep the trigger from ever firing: drop it and start clean. */
    memset(e->trig_hp_z[c], 0, sizeof(e->trig_hp_z[c]));
    return 0.0f;
  }
  return x;
}

static inline int process_input_frame(le_engine* e, const float* in,
                                      float* out, uint32_t f,
                                      int ch_in, int ch_out, int tc,
                                      int sr, uint32_t excluded, float* in_sumsq,
                                      float* in_peak, float* in_peak_ch,
                                      uint64_t perf_frame_base) {
  float frame_mag = 0.0f; /* max |input| over real (non-loopback) channels */
  float loop_mag = 0.0f;  /* max |input| over loopback channels (latency tap) */
  float trig[LE_MAX_CHANNELS]; /* each real input through the trigger's HP */
  for (int c = 0; c < ch_in; ++c) {
    const float s = in ? in[f * ch_in + c] : 0.0f;
    const float a = fabsf(s);
    if (excluded & (1u << c)) {
      /* Loopback channels carry our own output back; not recorded/monitored/
       * metered, but they are the round-trip path the latency harness times. */
      if (a > loop_mag) loop_mag = a;
      continue;
    }
    if (a > frame_mag) frame_mag = a;
    if (a > in_peak_ch[c]) in_peak_ch[c] = a;
    *in_sumsq += s * s;
    /* The trigger's detection path (#1623), on every real input so an arm
     * finds it settled. */
    if (c < LE_MAX_CHANNELS) trig[c] = le_trigger_hp(e, c, s);
  }
  if (frame_mag > *in_peak) *in_peak = frame_mag;

  /* Signal arms listen only to their selected, real recording sources,
   * through the detector's high-pass (le_trigger_hp, #1623). Never
   * substitute input zero when a route disappears. Cancellation remains a
   * control action even when no selected source is currently usable. While a
   * latency measurement runs the arms wait: its burst and echo are not the
   * player (#1270 D3). */
  for (int qt = 0; qt < tc && !e->lat_active; ++qt) {
    le_track* t = &e->tracks[qt];
    if (!t->pending_record || t->pending_trigger != 1) continue;
    float magnitude = 0.0f;
    for (int l = 0; l < le_lanes_active(t); ++l) {
      const int source = load_i32(&t->lanes[l].a_input_channel);
      float value;
      if (le_source_is_instrument(source)) {
        /* An instrument arms the take like a jack (#1197), on its louder
         * channel. */
        float il, ir;
        le_instrument_source_frame(e, source, f, &il, &ir);
        value = fabsf(il) > fabsf(ir) ? fabsf(il) : fabsf(ir);
      } else {
        if (source < 0 || source >= ch_in || source >= LE_MAX_CHANNELS ||
            (excluded & (1u << source))) continue;
        /* Through the detector's high-pass: hum and rumble do not arm it
         * (#1623); the take records the raw input. */
        value = in ? fabsf(trig[source]) : 0.0f;
      }
      if (value > magnitude) magnitude = value;
    }
    if (magnitude > LE_AUTO_RECORD_THRESHOLD) {
      /* Song and Band keep one section (#1323): a Sound start armed while
       * no other section sounded, with one sounding now, waits for its end
       * instead of recording beside it. */
      if (le_section(e, qt) &&
          le_handoff_convert_arm(e, qt, perf_frame_base + f)) {
        continue;
      }
      t->pending_record = 0;
      t->pending_trigger = 0;
      store_i32(&t->a_pending, 0);
      handle_record(e, qt, perf_frame_base + f);
    }
  }

  /* Latency harness takes over the output entirely while measuring
   * (#1270 Part 2): a quiet ~10 ms burst on the ONE chosen output (every
   * other output reads 0.0), the magnitude of the ONE chosen input (or of
   * the interface's loopback channels) recorded across a fixed capture
   * window, then cross-correlated with the pulse to find the round trip by
   * its peak (le_latency_resolve). The peak — integrated over the whole
   * pulse — locks onto the real echo and ignores the brief direct/crosstalk
   * bleed a first-over-threshold test mis-reported. */
  if (e->lat_active &&
      atomic_load_explicit(&e->a_device_losses, memory_order_relaxed) !=
          e->lat_losses) {
    /* The device left mid-measurement: what returns is not this path. */
    e->lat_active = 0;
    le_latency_publish(e, LE_LATENCY_CANCELLED);
  }
  if (e->lat_active && e->lat_settle_remaining > 0) {
    e->lat_settle_remaining--;
    for (int c = 0; c < ch_out; ++c) out[f * ch_out + c] = 0.0f;
    return 1;
  }
  if (e->lat_active) {
    float burst = 0.0f;
    if (e->lat_emit_remaining > 0) {
      /* A tone burst (not a DC level): AC-coupled interface inputs high-pass a
       * constant pulse down to edge transients, leaving nothing to correlate.
       * A 1 kHz burst returns as a sustained AC signal. */
      const int32_t emitted =
          (sr / LE_LATENCY_PULSE_DIV) - e->lat_emit_remaining;
      const float phase = 2.0f * 3.14159265f * LE_LATENCY_TONE_HZ *
                          (float)emitted / (float)sr;
      burst = e->lat_amp * sinf(phase);
      e->lat_emit_remaining--;
    }
    const float lat_mag =
        e->lat_in == LE_LATENCY_LOOPBACK_INPUT
            ? loop_mag
            : (in != NULL && e->lat_in < ch_in ? fabsf(in[f * ch_in + e->lat_in])
                                               : 0.0f);
    if (e->lat_buf != NULL && e->lat_buf_pos < e->lat_buf_cap) {
      e->lat_buf[e->lat_buf_pos++] = lat_mag;
    }
    /* Resolve on the same frame the window fills (not the next): the two
     * conditions overlap on the fill frame, so this is intentionally not an
     * `else`. */
    if (e->lat_buf == NULL || e->lat_buf_pos >= e->lat_buf_cap) {
      le_latency_resolve(e, sr);
      e->lat_active = 0;
      /* No monitor enable state to restore: the measurement never touched
       * a_enabled (see the LE_CMD_MEASURE_LATENCY_PATH comment). Monitoring
       * resumes on its own now that lat_active is clear and the per-frame mix
       * — which the pulse path bypassed — runs again. */
    }
    /* The output meter takes these in the second frame loop, in frame
     * order with the others (le_engine_process). */
    for (int c = 0; c < ch_out; ++c) {
      out[f * ch_out + c] = c == e->lat_out ? burst : 0.0f;
    }
    return 1;
  }
  return 0;
}

/* Per-frame live monitoring, in the second frame loop: each enabled input's
 * live sample through its single (stageless) effect chain, at its volume,
 * summed into the outputs its mask selects — an empty chain routes the clean
 * sample (the dry path), an FX chain its processed signal (stereo-aware: a
 * reverb spreads across the first two masked outputs). The chains ran over
 * the block before this loop, as jobs (le_fx_monitor_job), so a chain's
 * output for block frame [i] is read from le_fx_par. [out_enabled] is the
 * structural output gate, intersected with the mask so a disabled output is
 * never a target. Live and independent of every track, and never recorded
 * into a loop. A performance capture taps each captured input here as
 * heard, after its volume and pan; its raw recording (#1805) is taken once
 * per block (perf_tap_raw_block). */
static inline void mix_monitors_frame(
    le_engine* e, const float* in, float* out, uint32_t f, uint32_t i,
    int ch_in, int ch_out, uint32_t out_enabled, const int* mon_on,
    const int* mon_mut, const int* mon_has_fx, const float* mon_vol,
    const uint32_t* mon_out, const float* mon_gl, const float* mon_gr,
    float* mon_peak) {
  const le_fx_par* par = &e->fx_par;
  /* The device's channels (when there is input), then every instrument
   * source (#1197), whose bus stands in for the input. */
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    const int instrument = c >= LE_INSTRUMENT_SOURCE_BASE;
    if (!instrument && (in == NULL || c >= ch_in)) continue;
    const int captured =
        e->perf.armed && (e->perf.input_mask & (UINT64_C(1) << c)) != 0;
    if (!mon_on[c] || mon_mut[c]) {
      if (captured) {
        perf_log_input_gain(e, c, 0.0f);
        perf_tap_monitor_frame(e, c, 0.0f, 0.0f);
      }
      continue;
    }
    float ml, mr;
    if (mon_has_fx[c]) {
      ml = par->mon_l[c][i];
      mr = par->mon_r[c][i];
    } else if (instrument) {
      le_instrument_source_frame(e, c, f, &ml, &mr);
    } else {
      ml = in[f * ch_in + c];
      mr = ml;
    }
    ml *= mon_vol[c] * mon_gl[c];
    mr *= mon_vol[c] * mon_gr[c];
    /* An input a track with "monitor through track" on may take (SEG-125):
     * its own gate, which the capture and the meter follow, and below what
     * the track leaves on this path. */
    const int shared = ((e->live.inputs >> c) & 1u) != 0u;
    if (shared) {
      ml *= e->live.gate[c][i];
      mr *= e->live.gate[c][i];
    }
    if (captured) {
      perf_log_input_gain(e, c, shared ? e->live.gate[c][i] : 1.0f);
      perf_tap_monitor_frame(e, c, ml, mr);
    }
    const uint32_t routed = mon_out[c] & out_enabled;
    if (routed) {
      const float ma = fabsf(ml) > fabsf(mr) ? fabsf(ml) : fabsf(mr);
      if (ma > mon_peak[c]) mon_peak[c] = ma;
    }
    if (shared) {
      ml *= e->live.ord[c][i];
      mr *= e->live.ord[c][i];
    }
    le_fx_route(out, f, ch_out, routed, ml, mr);
  }
}

/* Free/Song mode (B2b, broadened to SONG by B4): fills the per-track
 * effective read position / clock length for one frame. Every entry
 * defaults to the shared master's own (pos, e->clock.length) — Multi/Sync/
 * Band's exact values — so a caller that never invokes this (every mode but
 * Free/Song) stays byte-for-byte on the master path; within Free/Song mode,
 * a track whose own clock isn't established yet (still on its first/
 * defining recording) also keeps the default, which is moot —
 * mix_tracks_frame never reads trk_pos/trk_len for a RECORDING track (see
 * rec_w, below). Single guarded call from mix_tracks_frame, mirroring
 * advance_track_clock_frame's per-track scoping above but for the READ side
 * (this does not advance anything; le_engine_process calls it before
 * advance_transport_frame ticks free_clock, so it reads this frame's
 * pre-advance position — exactly like `pos` itself). */
static inline void free_track_positions_frame(le_engine* e, int tc,
                                              int32_t* trk_pos,
                                              int32_t* trk_len) {
  for (int t = 0; t < tc; ++t) {
    const le_loop_clock* c = &e->tracks[t].free_clock;
    if (c->length <= 0) continue; /* not yet established: keep the default */
    trk_pos[t] = c->position;
    trk_len[t] = c->length;
  }
}

/* Sync/Band division read (B3, D16): overrides trk_pos[t]/trk_len[t] for
 * every track [t] with an active division (a_sync_divisor > 0) — the
 * "generalized phase within primary" the seg_base/multiple math (in
 * mix_tracks_frame, below) cannot express, since a division's OWN buffer is
 * SHORTER than the base loop, not a multiple of it. trk_len[t] is
 * e->clock.length / divisor (le_sync_quantize_active guarantees the primary
 * is exactly one base loop whenever a division was created, so no separate
 * lookup is needed); trk_pos[t] is `pos % trk_len[t]`, folding the
 * primary's CURRENT phase into the division's own shorter cycle.
 *
 * base / divisor is an EXACT integer division with NO remainder here —
 * adversarial-review BUG 2 fix: le_sync_choose_ratio (finalize_new_track)
 * now only ever publishes a divisor that tiles the primary's length
 * exactly (base % divisor == 0), falling back to an ordinary multiple
 * otherwise, rather than this function's old
 * `llround(base / n)` — which, whenever the primary's length wasn't evenly
 * divisible by n (the ORDINARY case for a freely-recorded primary, not a
 * rare edge case), silently repeated or skipped one buffer index every
 * single cycle: an audible, permanent stutter. With base % divisor == 0
 * guaranteed on write, `pos % trk_len[t]` now tiles PROVABLY exactly:
 * over one full primary cycle (pos sweeping 0..base-1), it visits every
 * one of the divisor's own trk_len[t] indices exactly `divisor` times,
 * with no repeats and no skips, for any pos — not just at pos == 0.
 *
 * Deliberately anchored to `pos` (the primary's live phase), not a running
 * iteration/segment count like the multiple path's seg_base: whenever pos
 * == 0 (the primary's loop top), pos % trk_len[t] == 0 too, for ANY
 * trk_len[t] > 0 — so a division track's own loop-top ALWAYS coincides
 * with the primary's, on every primary cycle, regardless of how many times
 * either has wrapped. A half-length division therefore completes exactly 2
 * of its own loops per 1 primary loop, phase-aligned at the start — the
 * behavior a musician expects from a half-length loop layered under a
 * full-length one. (seg_base itself already reads 0 for these tracks with
 * no changes needed: finalize_new_track sets a_multiple to 1 for a
 * division, so the existing `seg = (iter - start_iter) % 1` collapses to 0
 * unconditionally.)
 *
 * Per-track, not mode-gated (mirrors free_track_positions_frame's shape but
 * checks per-track state instead of a single outer mode flag): a_sync_
 * divisor is only ever set nonzero by finalize_new_track under le_sync_
 * quantize_active, which requires SYNC/BAND, so this is mutually exclusive
 * with Free mode's own per-track free_clock by construction — cheap
 * (a single comparison) on every track that isn't a division. */
static inline void sync_division_positions_frame(le_engine* e, int tc,
                                                  int32_t pos,
                                                  int32_t* trk_pos,
                                                  int32_t* trk_len) {
  const int32_t base = e->clock.length;
  if (base <= 0) return;
  for (int t = 0; t < tc; ++t) {
    const int32_t n = load_i32(&e->tracks[t].a_sync_divisor);
    if (n < 2) continue;
    const int32_t len = base / n; /* exact: le_sync_choose_ratio guarantees
                                    * base % n == 0 for every divisor it
                                    * ever publishes */
    if (len < 1) continue; /* defensive; unreachable given the guarantee */
    trk_len[t] = len;
    trk_pos[t] = pos % len;
  }
}

/* Whether a live chain's [run] lets a print engage at this loop top of its
 * track [tr] (#939, #1620).
 *
 * A print reproduces a chain that began, fresh, one lap before the loop top
 * it swaps in at: its render plays the loop twice and keeps the second pass,
 * so it carries exactly one lap of history. The live chain it displaces began
 * wherever its key last changed, and matches the print when it has played at
 * least one complete lap since then, so whatever it holds that is shorter
 * than a lap (a delay line, a reverb's early field, a clock LFO's phase) is
 * what the print holds, and less than two, so it carries no lap the print
 * does not:
 *
 * - begun on a loop top: this is the next one (one top crossed);
 * - begun part way through a lap: this is the second top after it (two
 *   crossed), the first being less than a lap on.
 *
 * Any other run keeps playing live. A loop shorter than the settle window
 * plus the render never prints: the print is only ready laps after the edit.
 * What still differs is state older than a lap, the part of a tail longer
 * than the loop. */
static inline int le_run_matches_print(const le_track* tr,
                                       const le_chain_run* run) {
  if (run->restart) return 0; /* not begun: a key change, or silent */
  const uint32_t laps = tr->laps - run->lap0; /* wrap-safe, like the count */
  return run->at_top ? laps == 1u : laps == 2u;
}

/* Begins [run] at this frame of track [tr]: [sounding] and [rp] are the
 * track's state and read index this frame. A run cannot begin while the
 * track is silent: it stays pending and begins on the first frame the track
 * sounds, at whatever index the launch put it. */
static inline void le_chain_run_begin(le_chain_run* run, const le_track* tr,
                                      int sounding, int32_t rp) {
  if (!sounding) {
    run->restart = 1;
    return;
  }
  run->lap0 = tr->laps;
  run->at_top = rp == 0;
  run->restart = 0;
}

/* Follows [run] past this frame's engage step (#939): begins it when the
 * chain returns to live play from a print ([live]). A block-start key change
 * begins it before the engage step instead (le_chain_run_begin on
 * [restart]), so a print never engages in the frame its key changed. */
static inline void le_chain_run_step(le_chain_run* run, const le_track* tr,
                                     int sounding, int32_t rp, int live) {
  if (live && !run->live) le_chain_run_begin(run, tr, sounding, rp);
  run->live = live;
}

/* The whole-track print's twin of le_run_matches_print (#939). It displaces
 * the track chain and every part's chain, so each must match it; a part
 * already playing its own print, or whose chain does nothing, plays what the
 * print was rendered from. */
static inline int le_track_print_run_matches(
    le_track* tr, int32_t lanes, const le_wet_entry** lane_ent,
    const int* lane_has_fx
#ifdef LE_MIX_HEARD_TU
    , const le_heard* heard
#endif
    ) {
  if (!le_run_matches_print(tr, &tr->bus_run)) return 0;
  for (int32_t l = 0; l < lanes; ++l) {
    le_lane* ln = &tr->lanes[l];
    if (!lane_has_fx[l]) continue;
#ifdef LE_MIX_HEARD_TU
    /* A part playing its heard image runs no Pre run (#1713, #1741). */
    if (heard[l].mix >= 1.0f) continue;
#endif
    if (lane_ent[l] != NULL && load_i32(&ln->a_cache_active)) continue;
    if (!le_run_matches_print(tr, &ln->run)) return 0;
  }
  return 1;
}

/* Out of line and cold: GCC inlines a static function called once, which
 * would pull the bridge's search (and its stack buffers) into the mixer's
 * frame loop, and `cold` places the bridge's code away from the loop's
 * (#1675; the arm64 bench gate on the 8 x 8 lane rig is sensitive to it).
 * The bridged path is compiled for size, which costs it a few percent. */
#if defined(_MSC_VER)
#define LE_BRIDGE_NOINLINE __declspec(noinline)
#else
#define LE_BRIDGE_NOINLINE __attribute__((noinline, cold))
#endif

/* The pass writes its first chunk: says which loop its shadow holds, and that
 * it does, if it is the first (le_track.a_first_saved). */
static void le_dub_first_save(le_track* t) {
  le_dub_saved* const saved = le_dub_saved_of(t, t->dub_slot);
  le_lane* ln = &t->lanes[0];
  atomic_store_explicit(&saved->from, ln->pool[load_i32(&ln->a_live)],
                        memory_order_release);
  if (atomic_load_explicit(&t->a_first_saved, memory_order_relaxed) == NULL) {
    atomic_store_explicit(&t->a_first_saved, saved, memory_order_release);
  }
}

/* An overdub is about to write chunk [c] of [t]'s loop, and a layer in flight
 * does not hold it yet, or the fold has not made it. */
static LE_BRIDGE_NOINLINE void le_dub_keep_chunk(le_engine* e, le_track* t,
                                                 int32_t c) {
  le_dub_settle_chunk(e, t, c);
  if (t->dub_slot < 0 || le_dub_map_has(t->dub_map, c)) return;
  if (t->dub_held == 0) le_dub_first_save(t);
  if (t->dub_fold > 0) {
    le_dub_map_add(t->dub_map, c); /* the fold puts the take there itself */
  } else {
    le_dub_save(e, t, t->dub_slot, t->dub_map, c);
  }
  ++t->dub_held;
}

/* Called before an overdub writes position [w] of [t]'s live slot: the chunk
 * around it goes into every layer in flight first, once. */
static inline void le_dub_guard(le_engine* e, le_track* t, int32_t w) {
  if (w >= t->dub_len) return;
  const int32_t c = w >> LE_DUB_CHUNK_SHIFT;
  if ((t->dub_slot >= 0 && !le_dub_map_has(t->dub_map, c)) ||
      (t->dub_retire_slot >= 0 && !le_dub_map_has(t->dub_retire_map, c)) ||
      (t->fold.left > 0 && !le_dub_map_has(e->fold_map[t - e->tracks], c))) {
    le_dub_keep_chunk(e, t, c);
  }
}

/* The pitch bridge's read for lane l of track t this frame (#1675): the
 * grains step once over the bridged side's source and are read from each
 * side that is bridged (`bridging`: LE_BRIDGE_NEW for the new head,
 * LE_BRIDGE_OLD for a turn window's old one), the other side through its
 * head, mixed by the window's weights. Kept out of mix_tracks_frame so a lane
 * that does not bridge runs the plain read alone. */
static LE_BRIDGE_NOINLINE float le_mix_bridge_lane(
    le_engine* e, int t, int l, const float* lbuf, int32_t len, double index,
    int64_t pos, int bridging, double turn_index, float turn_x, float turn_y,
    uint32_t f, int sr) {
  le_track* tr = &e->tracks[t];
  const le_wet_entry* se = tr->src_ent[l];
  const le_wet_entry* oe = tr->turn_ent[l];
  const le_bridge_src sb = le_bridge_buffer(se ? se->pcm : lbuf);
  const le_bridge_src ob = le_bridge_buffer(oe ? oe->pcm : lbuf);
  const int on = (bridging & LE_BRIDGE_NEW) != 0;
  const int old_on = (bridging & LE_BRIDGE_OLD) != 0;
  const int32_t hop = e->bridge_hop;
  float x = 0.0f, y = 0.0f;
  le_bridge_frame(&e->bridges[t].lane[l], on, old_on, &sb, &ob, len, &tr->head,
                  (double)e->speed_numer / (double)e->speed_denom, index, pos,
                  e->fx_clock_base + f, le_bridge_offset(t, l, hop), hop, sr,
                  &x, &y);
  if (!on) {
    x = le_head_read_scaled(sb.buf, se ? se->out_len : len, len, &tr->head,
                            index);
  }
  if (turn_index < 0.0) return x;
  if (!old_on) {
    y = le_head_read_scaled(ob.buf, oe ? oe->out_len : len, len,
                            &tr->prev_head, turn_index);
  }
  return x * turn_x + y * turn_y;
}

/* A bridged track's Stop fade for lane l (#1675): its grains read on from
 * where the track stopped, at the tail's index. */
static LE_BRIDGE_NOINLINE float le_mix_bridge_tail(le_engine* e, int t, int l,
                                               const float* lbuf, int32_t len,
                                               double tail_at, uint32_t f,
                                               int sr) {
  le_track* tr = &e->tracks[t];
  const le_wet_entry* se = tr->src_ent[l];
  const le_bridge_src sb = le_bridge_buffer(se ? se->pcm : lbuf);
  const int32_t hop = e->bridge_hop;
  float x = 0.0f, y = 0.0f;
  le_bridge_frame(&e->bridges[t].lane[l], 1, 0, &sb, NULL, len,
                  &tr->head, (double)e->speed_numer / (double)e->speed_denom,
                  tail_at, 0, e->fx_clock_base + f, le_bridge_offset(t, l, hop),
                  hop, sr, &x, &y);
  return x;
}

#ifdef LE_MIX_HEARD_TU
#ifdef LE_MIX_JOBS_TU
/* #1729: whether any of [n] effective bits is still set: a print masking
 * them changes what its track's job reads only the first time. */
static inline int le_trk_bits_set(const int32_t* bits, int32_t n) {
  for (int32_t s = 0; s < n; ++s) {
    if (bits[s]) return 1;
  }
  return 0;
}

/* The same over a whole-track print's view: every part's chain and the
 * track chain's Pre slots. */
static inline int le_trk_view_set(int32_t lanes, const int32_t* lane_count,
                                  int32_t (*lane_bits)[LE_FX_MAX],
                                  int32_t trk_pre, const int32_t* trk_bits) {
  for (int32_t l = 0; l < lanes; ++l) {
    if (le_trk_bits_set(lane_bits[l], lane_count[l])) return 1;
  }
  return le_trk_bits_set(trk_bits, trk_pre);
}
#endif /* LE_MIX_JOBS_TU */

/* What le_heard_lane_wet hands the mixer: the lane's pair before its pan,
 * when it made it (done), else nothing (the plain path runs). Returned by
 * value, so nothing on the plain path has its address taken. */
typedef struct le_heard_pair {
  float l, r;
  int done;
  /* The lane's Post entries are still to run over the pair (#1741): its
   * track's job runs them (LE_MIX_JOBS_TU); 0 where they ran here. */
  int chain;
} le_heard_pair;

/* One frame of a lane that holds a heard image (#1713), off the plain
 * mixer path (cold and noinline like the bridge, so the 64-lane mixer is
 * compiled as it was).
 *
 * Steps the lane's source crossfade toward its target (playing the image:
 * its source is HEARD and its live slot holds one) by [od_step]: 1 plays the
 * image alone, 0 the clean take through the chain, anything between both.
 * The image stands for the chain's Pre run (#1741): leaving the image alone
 * settles that run to bypass, so it comes back through its re-enable ramp
 * (as a print's live fallback does) rather than resuming state from
 * whenever it last ran, and the Post entries run live over whatever plays,
 * the image alone included. A live slot with no image snaps
 * to the clean take at once: there is nothing to fade from. Settled on the
 * clean take it returns not done, and the mixer's own path plays the lane
 * (its print, its run, its chain) exactly as for a lane with no image.
 *
 * Otherwise it makes the lane's pair: the image read the way the clean take
 * is (mix_tracks_frame): the same index, the same head (Speed, Reverse, a
 * relaunch origin), the turn window's old head, then the Stop's fade-out
 * reading on from where the track stopped, at the same gains, at level.
 * Played alone it stands in for the print and the Pre run, which do not
 * run. During a crossfade the clean side is the lane's engaged print or its
 * live Pre run over [loopsample], mixed at equal gain (the same performance
 * either way) ahead of the Post entries. [chain_live] is the mixer's
 * has_fx && !track_printed. */
static LE_BRIDGE_NOINLINE le_heard_pair le_heard_lane_wet(
    le_engine* e, le_track* tr, int t, int l, int32_t live, int sounding,
    int32_t plain, double head_i, int32_t src_n, double turn_i, float turn_x,
    float turn_y, float pg, int tail, int tail_head, int32_t tail_len,
    double tail_at, float tg, float od_step, int audible, float vol,
    float loopsample, const le_wet_entry* wce, int chain_live,
    int track_printed, int32_t fx_n, int32_t fx_pre,
    const int32_t* fx_type, const float (*fx_params)[LE_FX_PARAMS],
    int32_t* fx_enabled, int sr, int fx_cap, int bridging, uint32_t f) {
  le_heard_pair out = {0.0f, 0.0f, 0, 0};
  le_heard* h = &e->heard[t][l];
  le_lane* ln = &tr->lanes[l];
  const float* pl = le_heard_plane(h, 0, live);
  const float* pr = le_heard_plane(h, 1, live);
  int heard = pl != NULL;
#ifdef LE_MIX_OWN_TU
  /* A slot that still needs its image at a rate of its own (SEG-288) has the
   * planes there, all of them or what its own miss. */
  le_own_frame own_at;
  const int own = le_own_frame_at(e, t, live, &own_at);
  if (own) heard = le_slot_heard(e, t, l, live);
#endif
  /* The source renders each head reads (#1713 part 2b). One made before the
   * image was (le_src_pick's fallback) cannot play it at the track's pitch,
   * so the lane fades to its clean take there, for the block
   * (le_heard_block_begin, so the performance log can name it), until a
   * render with the image lands; the fade reads the clean render on that
   * head's image side. */
  const le_wet_entry* se = tr->src_ent[l];
  const le_wet_entry* oe = turn_i >= 0.0 ? tr->turn_ent[l] : NULL;
  const int pitched = h->img_blk;
  /* The image is the take's Pre run (#1741): the lane's Post entries run
   * live over it, as over a print, so they ring out past a Stop. Only the
   * Pre run idles while the image plays, and only it comes back through its
   * re-enable ramp when the lane leaves the image. */
  const int32_t post_from = chain_live && fx_pre < fx_n ? fx_pre : fx_n;
  float m = h->mix;
  int target = 0;
  if (!heard) {
    /* Nothing to fade from: the clean take at once, its chain back through
     * its re-enable ramp if the image was playing. */
    if (m > 0.0f) {
#ifdef LE_MIX_JOBS_TU
      le_trk_lane_flush(e, t, l); /* the job runs to here first (#1729) */
#endif
      for (int32_t s = 0; s < post_from; ++s) {
        le_fx_enable_force_bypass(&ln->fx, s);
        le_fx_rack_reset(&ln->fx, s);
      }
    }
    m = 0.0f;
  } else {
    target = pitched && h->src_blk; /* as the block started */
    if (!target && m >= 1.0f) {
#ifdef LE_MIX_JOBS_TU
      le_trk_lane_flush(e, t, l);
#endif
      for (int32_t s = 0; s < post_from; ++s) {
        le_fx_enable_force_bypass(&ln->fx, s);
        le_fx_rack_reset(&ln->fx, s);
      }
    }
    if (!audible) {
      /* Nothing of the lane is heard (a recording track plays nothing, a
       * stopped one has rung out, a muted one is gated): a fade would only
       * run the lane's chain here, on the callback, frame by frame, for its
       * 10 ms. A take whose source render lands a few blocks after it
       * starts (a tempo stretch) moved its target twice so (#1914). */
      m = target ? 1.0f : 0.0f;
    } else if (target) {
      m += od_step;
      if (m > 1.0f) m = 1.0f;
    } else {
      m -= od_step;
      if (m < 0.0f) m = 0.0f;
    }
  }
  h->mix = m;
  if (m <= 0.0f) return out; /* settled on the clean take */
  const int32_t cap = ln->pool_cap[live];
  /* The planes each head reads (#1713 part 2b): its source render's when it
   * has one (Transpose, a tempo stretch), else the live slot's own; through
   * the pitch bridge, read by the grains the clean take stepped this frame
   * (le_mix_bridge_lane), so both keep its timing. */
  const float* nl = pl;
  const float* nr = pr;
  int32_t nlen = src_n;
  if (se != NULL) {
    nl = se->planes > 1 ? se->pcm + se->out_len : se->pcm;
    nr = se->planes > 1 ? se->pcm + 2 * (size_t)se->out_len : se->pcm;
    nlen = se->out_len;
  }
  const float* ol = pl;
  const float* orr = pr;
  int32_t olen = src_n;
  if (oe != NULL) {
    ol = oe->planes > 1 ? oe->pcm + oe->out_len : oe->pcm;
    orr = oe->planes > 1 ? oe->pcm + 2 * (size_t)oe->out_len : oe->pcm;
    olen = oe->out_len;
  }
  const int32_t hop = e->bridge_hop;
  const uint32_t clock = e->fx_clock_base + f;
  const int32_t phase =
      hop > 0 ? (int32_t)((clock + le_bridge_offset(t, l, hop)) &
                          (uint32_t)(hop - 1))
              : 0;
  const le_bridge* b = &e->bridges[t].lane[l];
  const le_bridge_src bl = le_bridge_buffer(nl);
  const le_bridge_src br = le_bridge_buffer(nr);
  float a = 0.0f;
  float c = 0.0f;
#ifdef LE_MIX_OWN_TU
  if (own) {
    own_at.plain = plain;
    own_at.head_i = head_i;
    own_at.src_n = src_n;
    own_at.turn_i = turn_i;
    own_at.turn_x = turn_x;
    own_at.turn_y = turn_y;
    own_at.sounding = sounding;
    own_at.tail_head = tail_head;
    own_at.tail_len = tail_len;
    own_at.tail_at = tail_at;
    own_at.bridging = bridging;
    own_at.bridge_pos = 0; /* the clean take stepped the grains */
    own_at.clock = clock;
    if (sounding) {
      a = le_own_heard_clean(e, t, l, 0, &own_at) * pg;
      c = le_own_heard_clean(e, t, l, 1, &own_at) * pg;
    }
    if (tail && tail_len > 0) {
      a += le_own_heard_tail(e, t, l, 0, &own_at) * tg;
      c += le_own_heard_tail(e, t, l, 1, &own_at) * tg;
    }
    goto pair_read;
  }
#endif
  if (sounding) {
    if (bridging & LE_BRIDGE_NEW) {
      a = le_bridge_read(b, &bl, src_n, phase, hop);
      c = le_bridge_read(b, &br, src_n, phase, hop);
    } else if (head_i >= 0.0) {
      a = le_head_read_scaled(nl, nlen, src_n, &tr->head, head_i);
      c = le_head_read_scaled(nr, nlen, src_n, &tr->head, head_i);
    } else if (plain >= 0 && plain < cap) {
      a = pl[plain];
      c = pr[plain];
    }
    if (turn_i >= 0.0) {
      float y0;
      float y1;
      if (bridging & LE_BRIDGE_OLD) {
        const le_bridge_src b0 = le_bridge_buffer(ol);
        const le_bridge_src b1 = le_bridge_buffer(orr);
        y0 = le_bridge_read(b, &b0, src_n, phase, hop);
        y1 = le_bridge_read(b, &b1, src_n, phase, hop);
      } else {
        y0 = le_head_read_scaled(ol, olen, src_n, &tr->prev_head, turn_i);
        y1 = le_head_read_scaled(orr, olen, src_n, &tr->prev_head, turn_i);
      }
      a = a * turn_x + y0 * turn_y;
      c = c * turn_x + y1 * turn_y;
    }
  }
  a *= pg;
  c *= pg;
  if (tail && tail_len > 0) {
    if (e->bridge_any && e->bridges[t].on && !sounding && tail_len <= cap &&
        b->live && b->last_clock == clock) {
      /* The clean take's tail stepped the grains this frame. */
      a += le_bridge_read(b, &bl, tail_len, phase, hop) * tg;
      c += le_bridge_read(b, &br, tail_len, phase, hop) * tg;
    } else if (tail_head) {
      if (tail_len <= cap) {
        const int32_t n = se != NULL ? se->out_len : tail_len;
        a += le_head_read_scaled(nl, n, tail_len, &tr->head, tail_at) * tg;
        c += le_head_read_scaled(nr, n, tail_len, &tr->head, tail_at) * tg;
      }
    } else {
      const int32_t i = (int32_t)tail_at;
      if (i < cap) {
        a += pl[i] * tg;
        c += pr[i] * tg;
      }
    }
  }
#ifdef LE_MIX_OWN_TU
pair_read:;
#endif
  const float hv = audible ? vol : 0.0f;
  out.l = a * hv;
  out.r = c * hv;
  out.done = 1;
  const int32_t rp = plain;
  if (ln->run.restart) le_chain_run_begin(&ln->run, tr, sounding, rp);
  if (m >= 1.0f) {
    /* The image alone: the print and the Pre run are idle; the Post entries
     * play over it. */
    if (load_i32(&ln->a_cache_active)) store_i32(&ln->a_cache_active, 0);
    le_chain_run_step(&ln->run, tr, sounding, rp, 0);
    if (post_from < fx_n) {
#ifdef LE_MIX_JOBS_TU
      /* The track's job runs the chain over the pair, its Pre run settled
       * to bypass and masked off, as under a print (a bit-exact skip). */
      int flushed = 0;
      for (int32_t s = 0; s < post_from; ++s) {
        if (le_fx_enable_settled_bypassed(&ln->fx, s)) continue;
        if (!flushed) {
          le_trk_lane_flush(e, t, l);
          flushed = 1;
        }
        le_fx_enable_force_bypass(&ln->fx, s);
        le_fx_rack_reset(&ln->fx, s);
      }
      if (!flushed && le_trk_bits_set(fx_enabled, post_from)) {
        le_trk_lane_flush(e, t, l);
      }
      for (int32_t s = 0; s < post_from; ++s) fx_enabled[s] = 0;
      out.chain = 1;
#else
      fx_apply_chain_from(&ln->fx, sr, fx_cap, &out.l, &out.r, post_from,
                          fx_n, fx_type, fx_params, fx_enabled, 0);
#endif
    }
    return out;
  }
  /* A crossfade: the clean side, its engaged print or its live chain. The
   * lane twin of the mixer's lap-top grid check (#1620) first: a print whose
   * lap no longer matches is not read. */
  if (rp == 0 && wce != NULL &&
      !le_wet_entry_lap_matches(wce, e->fx_clock_base + f)) {
    wce = NULL;
    if (load_i32(&ln->a_cache_active)) store_i32(&ln->a_cache_active, 0);
  }
  const int printed = wce != NULL && load_i32(&ln->a_cache_active);
  le_chain_run_step(&ln->run, tr, sounding, rp, !printed && !track_printed);
  float cl = 0.0f;
  float cr = 0.0f;
#ifdef LE_MIX_JOBS_TU
  /* The clean side's chain runs here, on the callback: its frames the job
   * has not run go first, and the rest of the track stays the job's. */
  le_trk_lane_flush(e, t, l);
#endif
  if (printed) {
    /* The print's Pre slots stay bypassed, as on the mixer's printed path. */
    for (int32_t s = 0; s < fx_pre; ++s) fx_enabled[s] = 0;
    if (audible && sounding && rp >= 0 && rp < wce->len) {
      cl = wce->pcm[2 * rp] * pg;
      cr = wce->pcm[2 * rp + 1] * pg;
    }
    const int32_t trp = (int32_t)tail_at;
    if (audible && tail && trp >= 0 && trp < wce->len) {
      cl += wce->pcm[2 * trp] * tg;
      cr += wce->pcm[2 * trp + 1] * tg;
    }
  } else {
    cl = audible ? loopsample * vol : 0.0f;
    cr = cl;
  }
  if (post_from < fx_n) {
    /* The clean side's Pre run, the two sides blended where the image
     * stands for it, and the Post entries once over the blend. */
    fx_apply_chain(&ln->fx, sr, fx_cap, &cl, &cr, post_from, fx_type,
                   fx_params, fx_enabled);
    out.l = m * out.l + (1.0f - m) * cl;
    out.r = m * out.r + (1.0f - m) * cr;
    fx_apply_chain_from(&ln->fx, sr, fx_cap, &out.l, &out.r, post_from, fx_n,
                        fx_type, fx_params, fx_enabled, 1);
    return out;
  }
  if (chain_live) {
    fx_apply_chain(&ln->fx, sr, fx_cap, &cl, &cr, fx_n, fx_type, fx_params,
                   fx_enabled);
  }
  out.l = m * out.l + (1.0f - m) * cl;
  out.r = m * out.r + (1.0f - m) * cr;
  return out;
}
#endif /* LE_MIX_HEARD_TU */


/* The mixer's type, and its copies in the other translation units (the
 * engine_mix_*.c files), one of which le_engine_process takes for a block that
 * needs its code. Declared in every unit, so each copy's definition below is
 * checked against it. */
typedef void le_mix_fn(
    le_engine* e, const float* in, float* out, uint32_t f, int ch_in,
    int ch_out, int tc, int sr, int fx_cap, uint32_t excluded,
    uint32_t out_enabled, float overdub_fb, int free_or_song,
    float od_step, int32_t od_fade_frames, int32_t pos, const int32_t* lane_n,
    const int* lane_fx_any,
    int has_fx[][LE_MAX_LANES], int32_t fx_count[][LE_MAX_LANES],
    int32_t fx_pre_count[][LE_MAX_LANES],
    int32_t fx_type[][LE_MAX_LANES][LE_FX_MAX],
    float fx_params[][LE_MAX_LANES][LE_FX_MAX][LE_FX_PARAMS],
    int32_t fx_enabled[][LE_MAX_LANES][LE_FX_MAX], const int* trk_has_fx,
    const int32_t* trk_fx_count, int32_t trk_fx_type[][LE_FX_MAX],
    float trk_fx_params[][LE_FX_MAX][LE_FX_PARAMS],
    int32_t trk_fx_enabled[][LE_FX_MAX], const int32_t* trk_fx_pre_count,
    const le_wet_entry* track_cache_ent[], int at_has_fx, int32_t at_fx_count,
    const int32_t* at_fx_type,
    const float at_fx_params[LE_FX_MAX][LE_FX_PARAMS],
    const int32_t* at_fx_enabled,
    const le_wet_entry* cache_ent[][LE_MAX_LANES],
    float lane_sumsq[][LE_MAX_LANES], float lane_peak[][LE_MAX_LANES],
    int32_t* st, float* frame_trk_peak, float* trk_sumsq, float* trk_peak,
    float* trk_lpeak, float* trk_rpeak, const float* in_trim, const int* solo,
    int any_solo, uint64_t perf_frame_base);
le_mix_fn mix_tracks_frame_heard;
le_mix_fn mix_tracks_frame_jobs;
le_mix_fn mix_tracks_frame_own;
le_mix_fn mix_tracks_frame_own_jobs;

/* Per-frame capture + additive playback mix: snapshots each track's per-lane
 * playback state, records / overdubs the live input into the lane buffers at the
 * latency-compensated write head, and sums every audible lane (through its
 * effect chain) into `out`. Fills [st] (the per-track state snapshot the
 * transport advance reads) and accumulates [frame_trk_peak] (per-track) and the
 * [lane_sumsq] / [lane_peak] metering. [pos] is the playhead (read by the caller
 * before the transport advances). */
#if defined(LE_MIX_OWN_TU) && defined(LE_MIX_JOBS_TU)
/* The next one with the reads of images at a rate of their own (SEG-288,
 * engine_mix_own_jobs.c). */
LE_AUDIO_HOT_AT(4) void mix_tracks_frame_own_jobs(
#elif defined(LE_MIX_OWN_TU)
/* The mixer with its heard-image code and the reads of images at a rate of
 * their own (SEG-288, engine_mix_own.c), which le_engine_process calls while
 * a track holds one. */
LE_AUDIO_HOT_AT(4) void mix_tracks_frame_own(
#elif defined(LE_MIX_JOBS_TU)
/* The mixer with its heard-image code and its track chains as jobs (#1729,
 * engine_mix_jobs.c), which le_engine_process calls for a block whose track
 * chains run on the effects workers: it records what each track's frame
 * needs after its lanes' chains (le_trk_job) instead of running them. */
LE_AUDIO_HOT_AT(4) void mix_tracks_frame_jobs(
#elif !defined(LE_MIX_HEARD_TU)
static inline LE_AUDIO_HOT_AT(4) void mix_tracks_frame(
#else
/* The mixer with its heard-image code (#1713), which le_engine_process calls
 * for a block where a lane holds a heard image (engine_mix_heard.c), pinned
 * as the plain one is (#1718). */
LE_AUDIO_HOT_AT(4) void mix_tracks_frame_heard(
#endif
    le_engine* e, const float* in, float* out, uint32_t f, int ch_in,
    int ch_out, int tc, int sr, int fx_cap, uint32_t excluded,
    uint32_t out_enabled, float overdub_fb, int free_or_song,
    float od_step, int32_t od_fade_frames, int32_t pos, const int32_t* lane_n,
    const int* lane_fx_any,
    int has_fx[][LE_MAX_LANES], int32_t fx_count[][LE_MAX_LANES],
    int32_t fx_pre_count[][LE_MAX_LANES],
    int32_t fx_type[][LE_MAX_LANES][LE_FX_MAX],
    float fx_params[][LE_MAX_LANES][LE_FX_MAX][LE_FX_PARAMS],
    int32_t fx_enabled[][LE_MAX_LANES][LE_FX_MAX], const int* trk_has_fx,
    const int32_t* trk_fx_count, int32_t trk_fx_type[][LE_FX_MAX],
    float trk_fx_params[][LE_FX_MAX][LE_FX_PARAMS],
    int32_t trk_fx_enabled[][LE_FX_MAX], const int32_t* trk_fx_pre_count,
    const le_wet_entry* track_cache_ent[], int at_has_fx, int32_t at_fx_count,
    const int32_t* at_fx_type,
    const float at_fx_params[LE_FX_MAX][LE_FX_PARAMS],
    const int32_t* at_fx_enabled,
    const le_wet_entry* cache_ent[][LE_MAX_LANES],
    float lane_sumsq[][LE_MAX_LANES], float lane_peak[][LE_MAX_LANES],
    int32_t* st, float* frame_trk_peak, float* trk_sumsq, float* trk_peak,
    float* trk_lpeak, float* trk_rpeak, const float* in_trim, const int* solo,
    int any_solo, uint64_t perf_frame_base) {
#ifdef LE_MIX_HEARD_TU
  e->heard_i = (int32_t)f; /* le_heard_op logs from here on (#1713) */
#endif
#ifdef LE_MIX_JOBS_TU
  /* The block frame the records go to (#1729). */
  const uint32_t ji = f - e->fx_par.f0;
#endif
  /* The All tracks recorded-mix stage (slice 3e). While the chain has
   * something on it the tracks route HERE instead of straight to `out`, and
   * the loop after the track loop runs the chain once per output bus over
   * that bus's recorded contribution before adding it in. An empty chain
   * skips all of it and the routing path stays bit-identical to the
   * pre-slice-3e engine (topology keys off emptiness, like the track bus).
   *
   * The scratch is per FRAME, not per block: the stage runs inside this
   * frame, so nothing needs to outlive it. */
  float rec[LE_MAX_CHANNELS];
#ifndef LE_MIX_JOBS_TU /* the jobs copy routes after the join (#1729) */
  if (at_has_fx) {
    for (int c = 0; c < ch_out && c < LE_MAX_CHANNELS; ++c) rec[c] = 0.0f;
  }
#endif

  /* Capture the callback-owned live selection for this frame. Record/arm
   * and transport transitions can occur within a block; Undo publishes its
   * source-image selection through the same callback owner. */
  float* buf[LE_MAX_TRACKS][LE_MAX_LANES];
  /* The pointer and allocated capacity describe the same live pool slot.
   * Control preparation never replaces a slot the callback may still read:
   * active/inactive lane changes wait for the structural command's final
   * end-of-block acknowledgment, capture preparation excludes active writers,
   * and retired slots return through the event handoff. A revision detects
   * changed content; it does not provide this buffer-lifetime guarantee. */
  int32_t cap[LE_MAX_TRACKS][LE_MAX_LANES];
  float vol[LE_MAX_TRACKS][LE_MAX_LANES];
  float pan_gl[LE_MAX_TRACKS][LE_MAX_LANES];
  float pan_gr[LE_MAX_TRACKS][LE_MAX_LANES];
  int mut[LE_MAX_TRACKS][LE_MAX_LANES];
  int32_t lane_in[LE_MAX_TRACKS][LE_MAX_LANES];
  uint32_t out_mask[LE_MAX_TRACKS][LE_MAX_LANES];

  /* IDLE TRACK SKIP. An EMPTY or STOPPED track's lane body is provably a
   * no-op: it never enters the RECORDING / OVERDUBBING / PLAYING write
   * branches, so `loopsample` is 0; `audible` is false, so nothing is routed
   * and nothing lands on the track bus; and the meters it feeds (lane_peak,
   * lane_sumsq, frame_trk_peak, trk_mix) all fold that same 0. Running it
   * anyway cost six relaxed atomic loads plus the whole body PER LANE PER
   * FRAME — 7.4 ns a lane, so 49 empty lanes burned ~7 us of a 333 us
   * callback. Both the snapshot loop below and the lane loop skip together
   * (they are the only readers of buf/cap/vol/mut/lane_in/out_mask, so a
   * skipped track's entries are simply never read).
   *
   * THE THREE THINGS THAT STILL HAVE TO RUN, and why each is excluded here:
   *  - The #728 seam capture (`lbuf[seam_w] = insample`) writes on a track
   *    whose state has ALREADY returned to PLAYING/STOPPED, so state alone is
   *    not enough: seam_capture > 0 keeps the track out of the skip.
   *  - An effect chain must keep ticking on silence (delay tails, LFO phase),
   *    which is the documented run-on-silence rule; lane_fx_any keeps any
   *    track holding one out of the skip. A lane chain that has rung out on
   *    an EMPTY track sleeps instead (le_lane_chain_sleeps, #1870): its
   *    has_fx is 0, so it does not hold the track out. (The TRACK-stage chain and its
   *    a_recoverable / meter publishing all live OUTSIDE the lane loop and
   *    are untouched by this.)
   *  - od_gain is the punch-out tail. It can only drive a write from inside
   *    the OVERDUBBING/PLAYING branch, which an EMPTY/STOPPED track cannot
   *    reach — but it is checked anyway so the skip stays provable from the
   *    guard alone. It is read one frame stale (this loop runs before the
   *    envelope advances below), which is safe in the only direction that
   *    matters: od_gain rises only while OVERDUBBING, a state that is not
   *    skippable, so a stale read can hold a track OUT of the skip but never
   *    let a writing one in. */
  int idle[LE_MAX_TRACKS];
  int32_t live_idx[LE_MAX_TRACKS];
#ifdef LE_MIX_JOBS_TU
  uint32_t clear_pre = 0u; /* tracks whose job clears its Pre tails here */
#endif
  /* Whether this track's take is long enough to host the audibility fades
   * (#1400): two fades, as the overdub punch requires. */
  int gate_on[LE_MAX_TRACKS];
  for (int t = 0; t < tc; ++t) {
    st[t] = load_i32(&e->tracks[t].a_state);
    gate_on[t] = load_i32(&e->tracks[t].lanes[0].a_len) >= 2 * od_fade_frames;
    /* The play and tail gains (#1400). A Play fades the playing read in; a
     * Stop hands its gain to the tail, which reads on from where the track
     * stopped (the track loop below) and fades out, so neither switches the
     * output in one frame. A Play inside a Stop's fade fades in over the
     * fading tail. Two edges snap instead:
     *  - RECORDING to PLAYING or OVERDUBBING, a finalize. The performer's
     *    take continues into its own playback there (the seam fold, the
     *    rec/dub continuation, the take's own end fades from #730), so a
     *    fade-in would dip the join.
     *  - a track with nothing to fade: RECORDING, EMPTY after a Clear (its
     *    slot is no longer the callback's to read), or a loop under two
     *    fades, where the overdub punch snaps too.
     * One compare per gain per frame while both sit at their gates. */
    const int sounding_now =
        st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_OVERDUBBING;
    const float pg_was = e->trk_play_gain[t];
    const float tg_was = e->trk_tail_gain[t];
    float pg = pg_was;
    float tg = tg_was;
    if (sounding_now ? pg != 1.0f || tg != 0.0f : pg != 0.0f || tg != 0.0f) {
      const int snap = st[t] == LE_TRACK_RECORDING || !gate_on[t];
      if (snap) {
        pg = sounding_now ? 1.0f : 0.0f;
        tg = 0.0f;
      } else if (sounding_now) {
        pg = e->tracks[t].proc_prev_state == LE_TRACK_RECORDING
                 ? 1.0f
                 : le_gate_step(pg, 1.0f, od_step);
        tg = le_gate_step(tg, 0.0f, od_step);
      } else {
        if (pg > 0.0f) {
          /* The Stop: the tail takes over from the playing read's last index.
           * A Stop inside an earlier tail's fade keeps the louder of the two
           * and drops the other, so at most the quieter one steps. */
          if (pg >= tg) {
            tg = pg;
            e->trk_tail_index[t] = e->trk_head_index[t];
          }
          pg = 0.0f;
        }
        tg = le_gate_step(tg, 0.0f, od_step);
      }
      e->trk_play_gain[t] = pg;
      e->trk_tail_gain[t] = tg;
    }
    /* The edge out of sounding, wherever it came from — a stop press, a
     * finalize, a clear, a Cut. "Printed Pre stops with its recording", so
     * each lane's Pre slots lose their tails here while its Post slots keep
     * theirs and drain. One compare per track per frame; the clear itself
     * only runs on the edge, and only over slots that carry a tail. The edge
     * is where the Stop's fade-out ends (#1400), so the Pre slots keep
     * running through it rather than losing their tails under it. */
    if ((st[t] == LE_TRACK_STOPPED || st[t] == LE_TRACK_EMPTY) &&
        tg == 0.0f &&
        (tg_was > 0.0f || pg_was > 0.0f ||
         e->tracks[t].proc_prev_state != st[t])) {
#ifdef LE_MIX_JOBS_TU
      le_trk_jobs_flush(e, 1u << t); /* the job runs to here first */
#endif
      for (int l = 0; l < lane_n[t]; ++l) {
        if (fx_pre_count[t][l] <= 0) continue;
        le_lane* pl = &e->tracks[t].lanes[l];
        le_fx_state_clear_tails_range(&pl->fx, pl->a_fx_type, 0,
                                      fx_pre_count[t][l], fx_cap);
      }
      /* The track's own Pre run is part of the take in the same way, so its
       * tails stop with the recording too — printed or live. Its Post run is
       * untouched and drains.
       *
       * A live input in the track's chain (SEG-125) still sounds through
       * that Pre run. If it is leaving, the clear waits for its fade; if it
       * stays, its own echoes are in there too, so nothing is cleared. */
#ifdef LE_MIX_JOBS_TU
      if (e->live.tracks & (1u << t)) {
        if (!(e->live.want & (1u << t))) e->live.clear |= 1u << t;
      } else
#endif
      if (trk_fx_pre_count[t] > 0) {
        e->live.hold &= ~(1u << t); /* nothing of a live input is left */
        le_fx_state_clear_tails_range(&e->tracks[t].bus.fx,
                                      e->tracks[t].bus.a_fx_type, 0,
                                      trk_fx_pre_count[t], fx_cap);
      }
    }
#ifdef LE_MIX_JOBS_TU
    if (e->live.clear & (1u << t)) {
      const int stopped = st[t] == LE_TRACK_STOPPED || st[t] == LE_TRACK_EMPTY;
      if (!stopped || (e->live.want & (1u << t))) {
        e->live.clear &= ~(1u << t);
      } else if (!(e->live.sounding & (1u << t))) {
        e->live.clear &= ~(1u << t);
        e->live.hold &= ~(1u << t);
        clear_pre |= 1u << t;
      }
    }
#endif
    e->tracks[t].proc_prev_state = st[t];
    /* trk_has_fx keeps a track with a TRACK-stage chain out of the skip. The
     * chain itself runs outside this loop either way, but bus_mask is built
     * INSIDE it — so a skipped track routes its own tail to nothing, and a
     * Stop would silence a Post reverb that the accepted tail contract says
     * drains. The lane-chain clause below covers a track whose PARTS carry
     * chains; this covers the canonical whole-track case, where the parts are
     * plain and every effect sits on the track. */
    idle[t] = (st[t] == LE_TRACK_EMPTY || st[t] == LE_TRACK_STOPPED) &&
              !lane_fx_any[t] && !trk_has_fx[t] &&
              e->tracks[t].seam_capture == 0 && e->tracks[t].od_gain == 0.0f &&
              tg == 0.0f;
    /* Lane 0's live slot, loaded ONCE for this frame and shared by the mixer
     * below and the capture-provenance tracker further down (#1143): the fact
     * must name the slot this very frame mixes, never a swap published between
     * two loads. Acquire pairs with le_track_publish_live's release so the
     * perf.slot_image entry stored before the publish is visible. Loaded for
     * idle (STOPPED) tracks too: a swap under STOPPED is logged as a silent
     * source change, then followed through Play by 323. */
    live_idx[t] = atomic_load_explicit(&e->tracks[t].lanes[0].a_live,
                                       memory_order_acquire);
    if (idle[t]) {
      e->trk_gate_stale[t] = 1;
      continue;
    }
    for (int l = 0; l < lane_n[t]; ++l) {
      le_lane* ln = &e->tracks[t].lanes[l];
#ifdef LE_MIX_OWN_TU
      const int32_t live = l == 0 ? live_idx[t] : le_live_slot(ln);
#else
      const int32_t live = l == 0 ? live_idx[t] : load_i32(&ln->a_live);
#endif
      buf[t][l] = ln->pool[live];
      cap[t][l] = ln->pool_cap[live];
      vol[t][l] = load_f32(&ln->a_vol_bits);
      pan_gl[t][l] = load_f32(&ln->a_pan_gl_bits);
      pan_gr[t][l] = load_f32(&ln->a_pan_gr_bits);
      mut[t][l] = load_i32(&ln->a_gate_muted);
      lane_in[t][l] = load_i32(&ln->a_input_channel);
      out_mask[t][l] =
          atomic_load_explicit(&ln->a_output_mask, memory_order_relaxed);
    }
    /* A track the mixer skipped as idle sounded nothing, so its mute and
     * solo gains start from their gates (#1400): a lane muted while its
     * track was stopped must not fade out after the next Play. */
    if (e->trk_gate_stale[t]) {
      e->trk_gate_stale[t] = 0;
      for (int l = 0; l < lane_n[t]; ++l) {
        e->lane_mute_gain[t][l] = mut[t][l] ? 0.0f : 1.0f;
      }
      e->trk_solo_gain[t] = !any_solo || solo[t] ? 1.0f : 0.0f;
    } else if (lane_n[t] > e->trk_lane_n[t]) {
      /* A lane added since the last frame starts at its gate too. */
      for (int l = e->trk_lane_n[t]; l < lane_n[t]; ++l) {
        e->lane_mute_gain[t][l] = mut[t][l] ? 0.0f : 1.0f;
      }
    }
    e->trk_lane_n[t] = (uint8_t)lane_n[t];
  }
#ifdef LE_NATIVE_TESTS
  if (le_test_fade_hook) le_test_fade_hook(e, 5);
#endif
  /* Latency compensation: captured input is recorded this many frames earlier so
   * it aligns with what the player heard. Monitoring stays live (it is no longer
   * folded into the loop buffer at the playhead). */
  const int32_t offset = load_i32(&e->a_record_offset);

  /* Per-track read base for this frame: a track of multiple k plays its k-th
   * base-loop segment, cycling relative to where its recording began. k <= 1
   * (the common case) collapses to the master position, and is skipped rather
   * than left to the modulo: with a runtime k the compiler cannot fold
   * `x % k` away, and this runs per track per frame (8 tracks x 32 frames is
   * 256 64-bit divides a block) for a value that only changes on a wrap. */
  int32_t seg_base[LE_MAX_TRACKS];
  for (int t = 0; t < tc; ++t) {
    seg_base[t] = 0;
    if (e->clock.length <= 0) continue;
    const int32_t k = load_i32(&e->tracks[t].a_multiple);
    if (k <= 1) continue;
    const uint64_t seg =
        (e->loop_iteration - e->tracks[t].start_iter) % (uint64_t)k;
    seg_base[t] = (int32_t)seg * e->clock.length;
  }

  /* Free/Song mode (B2b, broadened to SONG by B4): each track with its own
   * established clock reads/writes at ITS OWN position and against ITS OWN
   * length below, not the shared master's — single guarded call
   * (free_track_positions_frame) so this is the only place mix_tracks_frame
   * diverges from the Multi/Sync/Band path; every trk_pos[t]/trk_len[t]
   * entry equals pos/e->clock.length verbatim whenever the call is skipped
   * (mode is neither FREE nor SONG) or a specific track's own clock isn't
   * established yet, so the per-track loop below is byte-for-byte the
   * master path in every case but an active Free/Song-mode track. */
  int32_t trk_pos[LE_MAX_TRACKS];
  int32_t trk_len[LE_MAX_TRACKS];
  for (int t = 0; t < tc; ++t) {
    trk_pos[t] = pos;
    trk_len[t] = e->clock.length;
  }
  /* [free_or_song] is the mode test, read once per BLOCK by the caller. */
  if (free_or_song) free_track_positions_frame(e, tc, trk_pos, trk_len);
  /* Sync/Band divisions (B3): per-track, so this always runs (mutually
   * exclusive with Free mode's per-track override above by construction —
   * see sync_division_positions_frame's doc). */
  sync_division_positions_frame(e, tc, pos, trk_pos, trk_len);
  /* A track reading through a non-identity head — its own origin (an
   * automatic-end relaunch), direction (Reverse, #1162) or rate (Speed,
   * #1179) — rewrites the pair from the integral part of its read index.
   * Keeping the (seg_base, trk_pos) representation means metering, the
   * print engage edges and trk_play_pos all follow without further edits.
   * The identity head keeps the master path byte-identical. Fresh recording
   * never uses it.
   *
   * head_idx[t] is the exact index (>= 0 when the dry read goes through the
   * head: off whole samples it is interpolated, at 2x and up decimated),
   * turn_idx[t] the pre-turn head's index while a turn is still mixing (-1
   * otherwise) and turn_x[t] the new head's equal-gain weight. */
  double head_idx[LE_MAX_TRACKS];
  double turn_idx[LE_MAX_TRACKS];
  int32_t src_len[LE_MAX_TRACKS];
  float turn_x[LE_MAX_TRACKS], turn_y[LE_MAX_TRACKS];
  /* The pitch bridge (#1675), all behind bridge_block (le_engine.bridge_any,
   * set once a buffer), which is 0 unless a track bridges this buffer.
   * bridging[t] is LE_BRIDGE_NEW when the new head reads through the grains,
   * | LE_BRIDGE_OLD when a turn window's old head does, 0 for the plain read
   * below; bridge_pos[t] is the song position the grains step at. Both are
   * written only while bridge_block is set, so every reader tests it
   * first. */
  int bridging[LE_MAX_TRACKS];
  int64_t bridge_pos[LE_MAX_TRACKS];
  const int bridge_block = e->bridge_any;
  for (int t = 0; t < tc; ++t) {
    le_track* tr = &e->tracks[t];
    head_idx[t] = -1.0;
    turn_idx[t] = -1.0;
    turn_x[t] = 1.0f;
    int track_bridged = 0;
    if (bridge_block) {
      const le_track_bridge* tb = &e->bridges[t];
      bridging[t] = 0;
      track_bridged = tb->on || (tr->turn_left > 0 && tb->turn);
    }
    /* A stretch render (#1179 Part 4a-ii) is not the take's length, so its
     * read always goes through the head, mapped (le_head_read_scaled); a
     * bridged track's too. */
    const int stretched =
        tr->src_ent[0] != NULL || tr->turn_ent[0] != NULL || track_bridged;
    if (trk_len[t] <= 0 ||
        (le_head_is_identity(&tr->head) && tr->turn_left == 0 && !stretched)) {
      continue;
    }
    if (st[t] != LE_TRACK_PLAYING && st[t] != LE_TRACK_OVERDUBBING) continue;
    int32_t len;
    const int64_t song = le_track_song_position(e, tr, &len);
    if (len <= 0) continue;
    const double index = le_head_index(&tr->head, song, len);
    const int32_t whole = (int32_t)index;
    seg_base[t] = whole - whole % trk_len[t];
    trk_pos[t] = whole % trk_len[t];
    src_len[t] = len;
    if (!le_head_is_integral(&tr->head) || stretched) head_idx[t] = index;
    if (track_bridged) {
      const le_track_bridge* tb = &e->bridges[t];
      bridge_pos[t] = song;
      bridging[t] = (tb->on ? LE_BRIDGE_NEW : 0) |
                    (tr->turn_left > 0 && tb->turn ? LE_BRIDGE_OLD : 0);
    }
    if (tr->turn_left > 0) {
      turn_idx[t] = le_head_index(&tr->prev_head, song, len);
      turn_x[t] = le_head_turn_mix(tr->turn_frames - tr->turn_left,
                                   tr->turn_frames, tr->turn_power);
      turn_y[t] = tr->turn_power
                      ? le_head_turn_mix(tr->turn_left, tr->turn_frames, 1)
                      : 1.0f - turn_x[t];
    }
  }
  /* Each track's read index for THIS frame, kept for the block-end publish of
   * a_play_pos (le_track_snapshot.position_frames): the one place the mode's
   * position rule is already resolved, so the app never re-derives it. */
  /* The coordinates every track would write an overdub at, playing or
   * stopped (a stopped one restarts at its clock-derived position), taken
   * once a block for the block-end publish of a_clock_at / a_clock_seg. */
  if (f == 0) {
    for (int t = 0; t < tc; ++t) {
      e->trk_clock_base[t] = seg_base[t];
      e->trk_clock_pos[t] = trk_pos[t];
      e->trk_clock_len[t] = trk_len[t];
    }
  }
  for (int t = 0; t < tc; ++t) {
    if (st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_OVERDUBBING) {
      e->trk_play_pos[t] = seg_base[t] + trk_pos[t];
    } /* a stopped track HOLDS its last read index; an empty one publishes 0 */
    /* Capture provenance (#1143): which PCM this frame's mix of track [t]
     * comes from, as a callback-applied fact. The mixer's own live slot for
     * this frame (live_idx) is the application boundary. */
    le_track* tr = &e->tracks[t];
    if (!e->perf.armed) continue;
    const int32_t live0 = live_idx[t];
    const uint64_t frame = perf_frame_base + f;
    if (st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_STOPPED) {
      const int32_t len = load_i32(&tr->lanes[0].a_len);
      const int32_t phase = len > 0 ? e->trk_play_pos[t] % len : 0;
      if (live0 != tr->perf_source_slot) {
        /* A slot became live: its staged image is the source from this frame
         * (322 below). No image means provenance is lost whether the previous
         * source was an image or the arm snapshot: 323/0, unconditionally. */
        tr->perf_source_slot = live0;
        tr->perf_source_id = atomic_load_explicit(
            &e->perf.slot_image[t][live0], memory_order_relaxed);
        if (tr->perf_source_id == 0) le_perf_source_lost(e, tr, frame);
        tr->perf_source_state = -1;
      }
      /* An image source logs its state and every phase jump. The snapshot
       * source (image 0: the arm snapshot, or a take or layer recorded in
       * the capture) logs only its Stop and Play edges (#1170): its phase is
       * the arm, record and retire facts' to carry, so a state the renderer
       * has not seen (-1) logs nothing. */
      if (tr->perf_source_id != 0
              ? tr->perf_source_state != st[t] ||
                    (st[t] == LE_TRACK_PLAYING &&
                     tr->perf_source_next_pos != phase)
              : tr->perf_source_state >= 0 &&
                    tr->perf_source_state != st[t]) {
        le_perf_source_transport(e, tr, frame, st[t], phase);
        if (st[t] == LE_TRACK_PLAYING) le_perf_pass_unplaced(e, tr, frame);
      }
      tr->perf_source_state = st[t];
      /* The phase steps in the track's direction (#1162) at its rate
       * (#1179): the integral index the next song frame reads, so continuous
       * reversed or 1/2x playback logs no transport facts. */
      if (len <= 0) {
        tr->perf_source_next_pos = 0;
      } else if (tr->head.rate == 1.0) {
        tr->perf_source_next_pos = tr->head.reversed ? (phase + len - 1) % len
                                                     : (phase + 1) % len;
      } else {
        int32_t hl;
        const int64_t song = le_track_song_position(e, tr, &hl);
        tr->perf_source_next_pos =
            (int32_t)le_head_index(&tr->head, song + 1, hl) % len;
      }
    } else if (st[t] == LE_TRACK_RECORDING || st[t] == LE_TRACK_OVERDUBBING) {
      /* The written slot is uncaptured material: it becomes the
       * snapshot-provenance source, so RECORD_END and the retired-layer facts
       * take over with no table lookup. */
      uint32_t id = tr->perf_source_id;
      if (live0 != tr->perf_source_slot) {
        id = atomic_load_explicit(&e->perf.slot_image[t][live0],
                                  memory_order_relaxed);
        tr->perf_source_state = -1;
        /* An overdub on a slot no image names (its staging was refused). */
        if (id == 0 && st[t] == LE_TRACK_OVERDUBBING) {
          le_perf_source_lost(e, tr, frame);
        }
      }
      if (id != 0) {
        if (st[t] == LE_TRACK_RECORDING) {
          le_perf_source_lost(e, tr, frame);
        } else {
          /* The overdub plays on from the image (SEG-50), which is logged as
           * if it were only playing here: its first fact when it is
           * overdubbed in the block it came live in, a Play from a Stop, or
           * a jump. */
          const int32_t len = load_i32(&tr->lanes[0].a_len);
          const int32_t phase = len > 0 ? e->trk_play_pos[t] % len : 0;
          tr->perf_source_id = id;
          if (tr->perf_source_state != LE_TRACK_PLAYING ||
              tr->perf_source_next_pos != phase) {
            le_perf_source_transport(e, tr, frame, LE_TRACK_PLAYING, phase);
          }
          tr->perf_source_state = LE_TRACK_PLAYING;
          tr->perf_source_id = 0;
        }
        /* The slot no longer holds the image: what replaces the overdub
         * must stage it afresh (le_stage_played_image). */
        atomic_store_explicit(&e->perf.slot_image[t][live0], 0u,
                              memory_order_release);
      }
      tr->perf_source_slot = live0;
      /* The written material sounds from here, as the renderer plays a
       * take or retired layer: an overdub on a stopped track is its Play,
       * and a finalize into STOPPED logs its Stop with its RECORD_END
       * (le_perf_take_stopped). */
      if (st[t] == LE_TRACK_OVERDUBBING &&
          tr->perf_source_state == LE_TRACK_STOPPED) {
        const int32_t len = load_i32(&tr->lanes[0].a_len);
        le_perf_source_transport(e, tr, frame, LE_TRACK_PLAYING,
                                 len > 0 ? e->trk_play_pos[t] % len : 0);
      }
      tr->perf_source_state = LE_TRACK_PLAYING;
    } /* EMPTY: no fact; le_transform_reset already dropped the source */
  }

  /* The looper mix is additive: clear this output frame, then sum every active
   * lane's mono contribution into the output channels its mask selects. */
  for (int c = 0; c < ch_out; ++c) out[f * ch_out + c] = 0.0f;

  for (int t = 0; t < tc; ++t) {
    /* The punch fade only engages once the loop is long enough to host a full
     * fade-in plus fade-out tail with steady audio between them; shorter loops
     * (sub-20 ms — not musically a loop) snap straight to the target,
     * preserving the exact unfaded write the deterministic tests rely on.
     * Per-track (trk_len[t]) so a Free-mode track's own length governs its
     * own punch fade instead of the (always-0) master's — identical to
     * `e->clock.length >= 2 * od_fade_frames` in every other mode, since
     * trk_len[t] == e->clock.length there. */
    const int od_fade_on = trk_len[t] >= 2 * od_fade_frames;
    /* Advance this track's overdub punch envelope once per frame (shared by
     * every lane): ramp toward 1 while OVERDUBBING, toward 0 otherwise. When a
     * punch-out flips the state to PLAYING the envelope is still > 0, so the
     * write below keeps layering a tapering tail until it reaches 0 — a
     * click-free punch-out (the player's still-live input fades out, rather than
     * the loop cutting at the punch point). A track that no longer plays writes
     * no tail, so none is left to it: above 0 means it is still writing. */
    const float od_target = (st[t] == LE_TRACK_OVERDUBBING) ? 1.0f : 0.0f;
    float od_gain = e->tracks[t].od_gain;
    if (!od_fade_on) {
      od_gain = od_target;
    } else if (od_gain < od_target) {
      od_gain += od_step;
      if (od_gain > od_target) od_gain = od_target;
    } else if (od_gain > od_target) {
      od_gain -= od_step;
      if (od_gain < od_target || st[t] != LE_TRACK_PLAYING) od_gain = od_target;
    }
    e->tracks[t].od_gain = od_gain;
    /* Overdub decay (slice 2b): this track's own feedback override, or the
     * global coefficient, reached through the same ramp as the punch
     * envelope so a live change never steps the retained layer at the write
     * head. Snaps like od_gain on a loop too short to host the ramp. */
    float trk_fb = e->tracks[t].fb_cur;
    {
      const float ov = load_f32(&e->tracks[t].a_overdub_fb_bits);
      const float fb_target = ov >= 0.0f ? ov : overdub_fb;
      if (!od_fade_on) {
        trk_fb = fb_target;
      } else if (trk_fb < fb_target) {
        trk_fb += od_step;
        if (trk_fb > fb_target) trk_fb = fb_target;
      } else if (trk_fb > fb_target) {
        trk_fb -= od_step;
        if (trk_fb < fb_target) trk_fb = fb_target;
      }
      e->tracks[t].fb_cur = trk_fb;
    }

    le_track* tr = &e->tracks[t];
#ifdef LE_MIX_JOBS_TU
    le_trk_job* const tj = &e->trk_job[t];
    for (int l = 0; l < lane_n[t]; ++l) tj->lane[l].flags[ji] = 0;
#endif

    /* Recording write head for this frame, shared by every lane (or -1 when
     * nothing may be written). The defining track writes linearly. A new
     * track over the master is phase-locked (record_pos == segment*base +
     * position) and latency-compensated by dropping the first `offset`
     * frames so it aligns with what the player heard. With a fixed multiple
     * the final length (K*base) is already known, so the head wraps into it:
     * audio captured past the loop top lands at its heard phase instead of
     * beyond the final length, where finalize would silently orphan it (a
     * mid-loop take used to lose everything recorded after the top). Auto
     * (K == 0) stays linear — finalize rounds the length up instead, so
     * nothing is dropped. A negative head (capture inside the latency window
     * of a press near the top) stays dropped: the pre-press slice is silent
     * by design. */
    int32_t rec_w = -1;
    if (st[t] == LE_TRACK_RECORDING) {
      if (e->clock.length == 0) {
        rec_w = tr->record_pos;
      } else {
        rec_w = tr->record_pos - offset;
        const int32_t k = le_effective_multiple(e);
        const int32_t known_len = k >= 1 ? k * e->clock.length : 0;
        if (known_len > 0 && rec_w >= known_len) rec_w %= known_len;
      }
      if (rec_w >= e->max_loop_frames) rec_w = -1;
    }

    const int dub_writes =
        (st[t] == LE_TRACK_OVERDUBBING || st[t] == LE_TRACK_PLAYING) &&
        od_gain > 0.0f && trk_len[t] > 0;
    /* Where the overdub writes this frame, shared by every lane, with the
     * record offset the pass began with. The layers in flight get what is
     * there first. */
    int32_t wdub = 0;
    if (dub_writes) {
      wdub = le_dub_write_index(seg_base[t], trk_pos[t], tr->dub_offset,
                                trk_len[t]);
      if (st[t] == LE_TRACK_OVERDUBBING) tr->dub_played = 1;
      le_dub_guard(e, tr, wdub);
#ifdef LE_MIX_OWN_TU
      /* Then what is written over is made of its image, where the loop is at a
       * rate of its own (SEG-288). */
      (void)le_own_fill(e, t, live_idx[t], lane_n[t], wdub, 1);
#endif
    }

    /* #728 trailing seam overlap: a just-finalized non-defining take is still
     * capturing its own continuation into [seam_len, seam_len + F) — the
     * region seam_room already proved fits every live lane buffer. The
     * countdown and the fold run after the lane loop below. */
    const int32_t seam_f = seam_xfade_frames(e);
    const int32_t seam_w =
        tr->seam_capture > 0 ? tr->seam_len + (seam_f - tr->seam_capture) : -1;

#ifdef LE_MIX_HEARD_TU
    /* The heard image (#1713): where this frame writes the clean take, so
     * the post-pass writes the input chain's output at the same places.
     * hlanes is the block's lanes holding an image, 0 on every track
     * recorded without one. */
    const uint32_t hlanes = e->heard_lanes[t];
    if (hlanes != 0u && (rec_w >= 0 || dub_writes || seam_w >= 0)) {
      le_heard_log_write(e, t, live_idx[t], rec_w, dub_writes ? wdub : -1,
                         od_gain, trk_fb, seam_w);
    }
#endif

    /* Audibility (#1400). `sounding` is the transport's own verdict, `pg`
     * the playing read's gain and `tg` the tail's, as the snapshot loop
     * stepped them. The playing read remembers the index it reads this
     * frame; a tail reads on from where the track stopped, in its head's
     * direction and at its rate. The shared clock may already be held when
     * the tail runs, so it keeps its own index rather than the clock's. It
     * reads the source the track sounded (a Transpose or stretch render
     * through the head), never past a lane's allocated slot. */
    const int sounding =
        st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_OVERDUBBING;
    const float pg = e->trk_play_gain[t];
    const float tg = e->trk_tail_gain[t];
    const int tail = tg > 0.0f;
    double tail_at = 0.0;
    int32_t tail_len = 0;
    const int tail_head =
        tail && (!le_head_is_integral(&tr->head) || tr->src_ent[0] != NULL);
    if (sounding) {
      e->trk_head_index[t] = head_idx[t] >= 0.0
                                 ? head_idx[t]
                                 : (double)(seg_base[t] + trk_pos[t]);
    }
    if (tail) {
      tail_len = load_i32(&tr->lanes[0].a_len);
      if (tail_len > 0) {
        const double rate = tr->head.reversed ? -tr->head.rate : tr->head.rate;
        tail_at = le_head_wrap(e->trk_tail_index[t] + rate, tail_len);
        e->trk_tail_index[t] = tail_at;
      }
    }
    /* The solo gate fades as the mute gate does: one gain per track. */
    float sg = e->trk_solo_gain[t];
    {
      const float target = !any_solo || solo[t] ? 1.0f : 0.0f;
      if (sg != target) {
        sg = gate_on[t] ? le_gate_step(sg, target, od_step) : target;
        e->trk_solo_gain[t] = sg;
      }
    }
    /* The loudest part gate on this track, for the track-stage chain's
     * output: a track whose parts are all muted fades its chain (tail
     * included) with them. */
    float bus_mg = 0.0f;

    /* Track-stage stereo bus (FX v3 part 1b, D-TRACKROUTE): live only while
     * the track's chain is non-empty. Audible lanes then sum their post-
     * lane-chain (wl, wr) pairs here instead of routing individually, and OR
     * their enabled masks into the union the wet result routes through. */
    float bus_l = 0.0f;
    float bus_r = 0.0f;
    uint32_t bus_mask = 0u;

    /* The whole-track Pre print (slice 3e). It ENGAGES at the track's own
     * loop top — every part shares that index — so the swap is click-free by
     * construction and no transport state is touched: the loop does not
     * restart. The edge settles every part's chain slots and the track's own
     * Pre slots to bypass, so a later fallback re-enters through the enable
     * machinery's clean path rather than resuming a stale tail.
     *
     * While engaged the parts contribute NOTHING to the bus: their audio is
     * inside the render, and a bypassed slot is unity passthrough rather than
     * silence, so leaving them summing would play the track's material twice.
     * They keep being read for metering. */
    const le_wet_entry* tce = track_cache_ent[t];
    const int32_t trk_rp = seg_base[t] + trk_pos[t];
    /* The laps this track has played (#939): one per wrap from a frame that
     * was sounding too, so a launch from a stop starts a lap rather than
     * finishing one. A run of a live chain counts its laps
     * against this, and runs restarted by the block-start key checks take
     * their start here, after this frame's wrap. */
    if (sounding) {
      /* Forward at 1x from a whole-sample origin: the head a print plays
       * through (the engage step's own test). */
      const int identity =
          !tr->head.reversed && le_head_is_integral(&tr->head);
      int jump = 0;
      if (tr->lap_rp >= 0 && trk_rp != tr->lap_rp) {
        /* A wrap is the read index moving back against its direction: it
         * need not land on 0 (2x on an odd length steps past it). */
        if (tr->head.reversed ? trk_rp > tr->lap_rp : trk_rp < tr->lap_rp) {
          ++tr->laps;
        }
        /* At forward 1x the index steps by one, wrapping at the length; any
         * other move there is a jump. */
        const int32_t tlen = load_i32(&tr->lanes[0].a_len);
        jump = identity && tr->lap_identity && tlen > 0 &&
               trk_rp != (tr->lap_rp + 1 >= tlen ? 0 : tr->lap_rp + 1);
      }
      /* What a chain holds after a jump, or after laps played reversed or at
       * another rate, is not a lap of the loop, so every run on the track
       * begins again: at the jump, or where the head is back at forward 1x
       * (#1620). A print then waits for a complete lap from there. */
      if (jump || (identity && tr->lap_rp >= 0 && !tr->lap_identity)) {
        tr->bus_run.restart = 1;
        for (int l = 0; l < LE_MAX_LANES; ++l) tr->lanes[l].run.restart = 1;
      }
      tr->lap_identity = identity;
      tr->lap_rp = trk_rp;
    } else {
      tr->lap_rp = -1;
    }
    if (tr->bus_run.restart) {
      le_chain_run_begin(&tr->bus_run, tr, sounding, trk_rp);
    }
    /* The engine frame the current lap began at (#941), the clock a print
     * is rendered and keyed against: this frame less the read index, on a
     * forward lap at an integral rate. It moves only at a lap top (a wrap, a
     * launch, a relaunch) or between blocks (a rate or direction change), so
     * it is taken there and stored only when it changed. */
    if ((trk_rp == 0 || f == 0) &&
        (st[t] == LE_TRACK_PLAYING || st[t] == LE_TRACK_OVERDUBBING) &&
        !tr->head.reversed && le_head_is_integral(&tr->head)) {
      const uint32_t top = e->fx_clock_base + f - (uint32_t)trk_rp;
      if (top != tr->top_clock) {
        tr->top_clock = top;
        atomic_store_explicit(&tr->a_top_clock, top, memory_order_relaxed);
      }
    }
    /* A print keyed to the lap grid (a clock LFO in it, #1620) that does not
     * match this lap's start is stale: the block-start check ran before a
     * launch in this block moved the lap. Drop it at the lap top, as that
     * check will from the next block. */
    if (trk_rp == 0 && tce != NULL &&
        !le_wet_entry_lap_matches(tce, e->fx_clock_base + f)) {
      tce = NULL;
      track_cache_ent[t] = NULL;
      if (load_i32(&tr->a_track_cache_active)) {
        store_i32(&tr->a_track_cache_active, 0);
      }
    }
    /* A print engages only at the FORWARD lap start (index 0, with or without
     * a relaunch origin) and never on a reversed track (#1162): reversing a
     * loop reverses the recording, not its effects, so the live chains run
     * forward over the backward read. */
    if (tce != NULL && st[t] == LE_TRACK_PLAYING && !tr->head.reversed &&
        le_head_is_integral(&tr->head) &&
        !tr->take_altered &&
        !load_i32(&tr->a_track_cache_active) && trk_rp == 0 &&
#ifdef LE_MIX_HEARD_TU
        le_track_print_run_matches(tr, lane_n[t], cache_ent[t], has_fx[t],
                                   e->heard[t])) {
#else
        le_track_print_run_matches(tr, lane_n[t], cache_ent[t], has_fx[t])) {
#endif
#ifdef LE_MIX_JOBS_TU
      le_trk_jobs_flush(e, 1u << t); /* before the chains settle */
#endif
      store_i32(&tr->a_track_cache_active, 1);
      for (int l = 0; l < lane_n[t]; ++l) {
        le_lane* el = &e->tracks[t].lanes[l];
        for (int sfx = 0; sfx < fx_count[t][l]; ++sfx) {
          le_fx_enable_force_bypass(&el->fx, sfx);
          /* The print carries the rack output sides: stop applying them at
           * once rather than fading them out over audio that has them. */
          le_fx_rack_reset(&el->fx, sfx);
        }
      }
      for (int sfx = 0; sfx < trk_fx_pre_count[t]; ++sfx) {
        le_fx_enable_force_bypass(&tr->bus.fx, sfx);
        le_fx_rack_reset(&tr->bus.fx, sfx);
      }
    }
    const int track_printed =
        tce != NULL && load_i32(&tr->a_track_cache_active);
    /* Dropping the print hands the track chain back to live play through the
     * re-enable edge: its run starts here (#939). */
    le_chain_run_step(&tr->bus_run, tr, sounding, trk_rp, !track_printed);
    if (track_printed) {
      /* The engage edge can land mid-buffer, so mask the printed slots'
       * effective bits for the rest of it too — a force-bypassed slot whose
       * bit is still 1 would ramp itself back in on the next sample. */
#ifdef LE_MIX_JOBS_TU
      if (le_trk_view_set(lane_n[t], fx_count[t], fx_enabled[t],
                          trk_fx_pre_count[t], trk_fx_enabled[t])) {
        le_trk_jobs_flush(e, 1u << t); /* frames before see the bits set */
      }
#endif
      for (int l = 0; l < lane_n[t]; ++l) {
        for (int sfx = 0; sfx < fx_count[t][l]; ++sfx) {
          fx_enabled[t][l][sfx] = 0;
        }
      }
      for (int sfx = 0; sfx < trk_fx_pre_count[t]; ++sfx) {
        trk_fx_enabled[t][sfx] = 0;
      }
    }
    /* This track's lanes summed for THIS frame -- folded into the block
     * accumulators after the lane loop (#655). */
    float trk_mix = 0.0f;
    /* What the track sends per side this frame (post-fader, post-pan; the
     * bus after its chain when the track has one) — the Mixer's meter. */
    float trk_l = 0.0f;
    float trk_r = 0.0f;

#ifdef LE_MIX_OWN_TU
    /* A track whose live slot still needs its image at a rate of its own
     * (SEG-288): the lane loop's two reads of its buffers go through
     * engine_own_rate.c instead, at the same places. */
    le_own_frame own_at;
    const int own_read =
        !idle[t] && le_own_frame_at(e, t, live_idx[t], &own_at);
    if (own_read) {
      own_at.plain = trk_rp;
      own_at.head_i = head_idx[t];
      own_at.src_n = src_len[t];
      own_at.turn_i = turn_idx[t];
      own_at.turn_x = turn_x[t];
      own_at.turn_y = turn_y[t];
      own_at.sounding = sounding;
      own_at.tail_head = tail_head;
      own_at.tail_len = tail_len;
      own_at.tail_at = tail_at;
      own_at.bridging = bridge_block ? bridging[t] : 0;
      own_at.bridge_pos = own_at.bridging ? bridge_pos[t] : 0;
      own_at.clock = e->fx_clock_base + f;
    }
#endif

    /* Idle track (see the idle[] derivation at the snapshot loop above): the
     * whole lane body folds to zero, and its snapshot was skipped with it.
     * Everything AFTER this loop still runs — the track-stage chain on its
     * seeded (0, 0) bus, the punch envelope, the seam countdown. */
    for (int l = 0; !idle[t] && l < lane_n[t]; ++l) {
      /* Clean single-input capture: a lane records exactly its assigned hardware
       * input — never an average of several — or silence when it has no input,
       * an out-of-range/loopback-excluded channel, or no allocated buffer.
       * Sibling lanes are never merged. */
      const int32_t ic = lane_in[t][l];
      float insample = 0.0f;
      if (in && ic >= 0 && ic < ch_in && !(excluded & (1u << ic))) {
        /* The capture trim (slice 3) scales only what records: the monitor
         * path, the meters and the trigger read the untrimmed input. */
        insample = in[f * ch_in + ic] * in_trim[ic];
      } else if (le_source_is_instrument(ic)) {
        /* An instrument source (#1197): its bus's mono sum, no trim. The
         * heard image keeps its stereo (le_heard_input). */
        insample = le_instrument_source_mono(e, ic, f);
      }

      /* Real-time null-guard: a lane whose buffer is not yet allocated (the
       * lazy-alloc window, or a count/alloc mismatch) records and plays nothing
       * rather than dereferencing a NULL pool. */
      float* lbuf = buf[t][l];
#ifdef LE_MIX_OWN_TU
      if (lbuf == NULL && !own_read) continue;
#else
      if (lbuf == NULL) continue;
#endif

      float loopsample = 0.0f;
      /* The overdub's written sample, for the waveform (#1955); < 0 while
       * nothing is written. */
      float dub_peak = -1.0f;
      if (st[t] == LE_TRACK_RECORDING) {
        if (rec_w >= 0 && lbuf != NULL) lbuf[rec_w] = insample;
      } else if (st[t] == LE_TRACK_OVERDUBBING || st[t] == LE_TRACK_PLAYING) {
        /* Mix the existing loop (read before write). Layer the live input at the
         * compensated position, scaled by the punch envelope so it ramps in on
         * punch-in and out on punch-out (od_gain keeps the write alive for the
         * fade-out tail after the state has already returned to PLAYING).
         * od_gain == 0 in steady playback, so this is a plain read.
         * trk_pos[t] (Free mode, B2b): this track's own clock position;
         * equals pos otherwise. */
        /* The source this buffer selected: the lane's Transpose render, or
         * its dry take (le_transpose_select). Writes stay on lbuf. */
        const le_wet_entry* se = tr->src_ent[l];
#ifdef LE_MIX_OWN_TU
        if (own_read) {
          loopsample = le_own_mix_clean(e, t, l, &own_at);
        } else
#endif
        if (bridge_block && bridging[t]) {
          /* The pitch bridge (#1675), off the plain path below. */
          loopsample = le_mix_bridge_lane(e, t, l, lbuf, src_len[t],
                                          head_idx[t], bridge_pos[t],
                                          bridging[t], turn_idx[t], turn_x[t],
                                          turn_y[t], f, sr);
        } else {
          loopsample =
              head_idx[t] >= 0.0
                  ? le_head_read_scaled(se ? se->pcm : lbuf,
                                        se ? se->out_len : src_len[t],
                                        src_len[t], &tr->head, head_idx[t])
                  : lbuf[seg_base[t] + trk_pos[t]];
          /* A turn (Reverse #1162, a Speed step or a source swap #1179):
           * the pre-turn head fades out over the window as the new head
           * fades in, over the source it read when the window started. */
          if (turn_idx[t] >= 0.0) {
            const le_wet_entry* oe = tr->turn_ent[l];
            loopsample = loopsample * turn_x[t] +
                         le_head_read_scaled(oe ? oe->pcm : lbuf,
                                             oe ? oe->out_len : src_len[t],
                                             src_len[t], &tr->prev_head,
                                             turn_idx[t]) * turn_y[t];
          }
        }
        if (od_gain > 0.0f && lbuf != NULL) {
          /* Feedback scales the existing content at the write head before the new
           * layer is summed in, bounding runaway buildup. fb == 1.0 (the default)
           * is the classic additive `+= insample`. trk_fb is this track's own
           * (ramped) coefficient, the global one when it inherits. */
          lbuf[wdub] = lbuf[wdub] * trk_fb + insample * od_gain;
          dub_peak = fabsf(lbuf[wdub]);
        }
      }
      /* Unity while the track plays, so steady playback is bit-identical. */
      loopsample *= pg;
      if (tail && tail_len > 0) {
        /* The Stop's fade-out (#1400): read on past the stop, never past
         * this lane's allocated slot. */
        float x = 0.0f;
#ifdef LE_MIX_OWN_TU
        if (own_read) {
          x = le_own_mix_tail(e, t, l, &own_at);
        } else
#endif
        /* bridge_block covers `on`: le_transpose_select sets both. */
        if (bridge_block && e->bridges[t].on && !sounding &&
            tail_len <= cap[t][l] &&
            le_bridge_continues(&e->bridges[t].lane[l],
                                e->fx_clock_base + f)) {
          /* A bridged track's Stop fades its grains out (#1675), so the
           * fade keeps the pitch and the waveform it stopped on. */
          x = le_mix_bridge_tail(e, t, l, lbuf, tail_len, tail_at, f, sr);
        } else if (tail_head) {
          const le_wet_entry* se = tr->src_ent[l];
          if (tail_len <= cap[t][l]) {
            x = le_head_read_scaled(se ? se->pcm : lbuf,
                                    se ? se->out_len : tail_len, tail_len,
                                    &tr->head, tail_at);
          }
        } else {
          const int32_t i = (int32_t)tail_at;
          if (i < cap[t][l]) x = lbuf[i];
        }
        loopsample += x * tg;
      }
      /* #728 trailing overlap capture: a just-finalized non-defining take keeps
       * writing its continuation past the loop point for F frames, exactly as
       * the defining master's deferred finalize does. Folded (and stopped)
       * after the lane loop. */
      if (seam_w >= 0 && seam_w < cap[t][l]) lbuf[seam_w] = insample;

      /* The lane's mono output: its dry loop content at the lane's playback
       * volume while it sounds, silence otherwise, run through the lane's whole
       * (stageless) effects chain on its `fx` state. Effects run every frame the
       * lane has them (even on silence) so delay tails and LFO phase stay
       * continuous, until a chain on an EMPTY track has rung out and sleeps
       * (le_lane_chain_sleeps, #1870). Two gates (slice 3b; accepted tail distinctions): `fed`
       * — the lane is playing and not gated — feeds the chain; `gate_ok` —
       * not muted, not soloed away — lets the chain's output through. So a
       * Stop or Clear cuts the feed and the lane's Post tail drains through
       * the same route, while a Mute (or another track's solo) gates the
       * lane entirely, tail included, and its player continues underneath.
       * The Rec-mode Stop's mute gates only once the track runs again, so
       * the tail its Stop set ringing drains (`mut` reads a_gate_muted,
       * #1773).
       * EXCEPTION (part 2): while cached playback is engaged below, the live
       * chain is skipped entirely — its state was settled to bypass at the
       * engage edge, and a fallback re-enters through the clean re-enable
       * path instead of resuming a stale tail.
       *
       * Both gates fade (#1400): `gate` is the lane's mute gain times the
       * track's solo gain, and the gate counts as open until it reaches 0,
       * so a Mute fades the lane out, tail included, and an unmute fades it
       * back in. A stopped track keeps feeding its chain through the Stop's
       * fade-out (`tail`, already in `loopsample`). */
      float mg = e->lane_mute_gain[t][l];
      {
        const float target = mut[t][l] ? 0.0f : 1.0f;
        if (mg != target) {
          mg = gate_on[t] ? le_gate_step(mg, target, od_step) : target;
          e->lane_mute_gain[t][l] = mg;
        }
      }
      const float gate = mg * sg;
      const int gate_ok = gate > 0.0f;
      const int audible = (sounding || tail) && gate_ok;
      /* The lane's wet pair reaches its route while fed, or while a chain
       * may still hold a tail and the gate is open. */
      const int routes = audible || (has_fx[t][l] && gate_ok);
      le_lane* ln = &e->tracks[t].lanes[l];

      /* The printed Pre stage (slice 3e), rendered by the loop-stage cache
       * (part 2). The per-buffer snapshot already verified the published
       * entry's full key against the lane's current one (snapshot_lane_cache
       * — a mismatch cleared cache_active there, the same-buffer live
       * fallback [B4]). The print ENGAGES only at the lane's own loop
       * boundary (read position 0), never mid-cycle, so the swap is
       * click-free by construction and IS the accepted "switch at an
       * audio-safe boundary"; the engage edge settles the PRE slots to
       * bypass so a later fallback re-enters through the enable machinery's
       * clean re-enable path (reset + ring clear + warmup + ramp [B7])
       * rather than resuming a stale tail.
       *
       * What is printed is exactly entries [0, fx_pre_count): the take's own
       * processing, rendered from the dry pool at pre-chain volume (D-VOL).
       * The Post entries keep running LIVE over it, because a Post tail has
       * to be able to drain past a Stop and a baked one cannot — that is why
       * this is a prefix render and not the whole chain. Mute routes nothing
       * but stays engaged; unmute resumes printed (Pre tails are part of the
       * periodic render — the small documented difference from live [R5]).
       * Meters above keep reading the dry loopsample either way.
       *
       * PERIODIC-RENDER SEMANTICS (the general form of that [R5] note, part
       * of the [B4] listen check): cached playback replays ONE baked lap, so
       * anything in the chain that free-runs across laps diverges from an
       * uncached engine over time — an LFO whose rate is not loop-locked
       * repeats the baked sweep each lap instead of evolving, and a tail
       * longer than the loop carries exactly one lap of accumulation instead
       * of building wash. Inherent to caching a loop (not a bug); the parity
       * tests pin the first cached lap, and the listen check owns the rest.
       *
       * Engagement additionally requires the track to be PLAYING: engaging a
       * STOPPED lane would force-bypass its silently-ticking chain (wiping
       * tail/LFO continuity) for playback nobody hears. */
#ifdef LE_MIX_HEARD_TU
      /* The heard image (#1713): a lane holding one, unless settled on its
       * clean take, makes its pair in le_heard_lane_wet. */
      le_heard_pair hp = {0.0f, 0.0f, 0};
      if ((hlanes >> l) & 1u) {
        hp = le_heard_lane_wet(
            e, tr, t, l, live_idx[t], sounding, seg_base[t] + trk_pos[t],
            head_idx[t], src_len[t], turn_idx[t], turn_x[t], turn_y[t], pg,
            tail, tail_head, tail_len, tail_at, tg, od_step, audible,
            vol[t][l], loopsample, cache_ent[t][l],
            has_fx[t][l] && !track_printed, track_printed, fx_count[t][l],
            fx_pre_count[t][l], fx_type[t][l],
            (const float (*)[LE_FX_PARAMS])fx_params[t][l], fx_enabled[t][l],
            sr, fx_cap, bridge_block ? bridging[t] : 0, f);
        if (hp.done) goto lane_heard;
      }
#endif
      const le_wet_entry* wce = cache_ent[t][l];
      const int32_t rp = seg_base[t] + trk_pos[t];
      if (ln->run.restart) { /* a block-start key change (#939) */
        le_chain_run_begin(&ln->run, tr, sounding, rp);
      }
      /* The lane twin of the track's lap-top grid check above (#1620). */
      if (rp == 0 && wce != NULL &&
          !le_wet_entry_lap_matches(wce, e->fx_clock_base + f)) {
        wce = NULL;
        cache_ent[t][l] = NULL;
        if (load_i32(&ln->a_cache_active)) store_i32(&ln->a_cache_active, 0);
      }
      if (wce != NULL && st[t] == LE_TRACK_PLAYING && !tr->head.reversed &&
          le_head_is_integral(&tr->head) &&
          !tr->take_altered &&
          !load_i32(&ln->a_cache_active) && rp == 0 &&
          le_run_matches_print(tr, &ln->run)) {
#ifdef LE_MIX_JOBS_TU
        le_trk_lane_flush(e, t, l); /* before the chain settles */
#endif
        store_i32(&ln->a_cache_active, 1);
        for (int s = 0; s < fx_pre_count[t][l]; ++s) {
          le_fx_enable_force_bypass(&ln->fx, s);
          /* The print carries the Pre racks' output sides (see the track
           * engage above). */
          le_fx_rack_reset(&ln->fx, s);
        }
      }
      const int printed = wce != NULL && load_i32(&ln->a_cache_active);
      /* The lane chain plays live unless its own print or the track's has
       * it bypassed; a return to live play begins its run (#939). */
      le_chain_run_step(&ln->run, tr, sounding, rp, !printed && !track_printed);
      float wl;
      float wr;
      if (printed) {
        /* The engage edge can land mid-buffer, so zero the printed slots'
         * effective bits for the REST of this buffer too: a force-bypassed
         * slot whose bit is still 1 would see want != target on the very
         * next sample and ramp itself back in, printing its Pre entry a
         * second time over audio that already carries it. */
#ifdef LE_MIX_JOBS_TU
        if (le_trk_bits_set(fx_enabled[t][l], fx_pre_count[t][l])) {
          le_trk_lane_flush(e, t, l);
        }
#endif
        for (int s = 0; s < fx_pre_count[t][l]; ++s) {
          fx_enabled[t][l][s] = 0;
        }
        wl = 0.0f;
        wr = 0.0f;
        if (audible && sounding && rp >= 0 && rp < wce->len) {
          wl = wce->pcm[2 * rp] * pg;
          wr = wce->pcm[2 * rp + 1] * pg;
        }
        /* A Stop's fade-out reads the print on from where it stopped. */
        const int32_t trp = (int32_t)tail_at;
        if (audible && tail && trp >= 0 && trp < wce->len) {
          wl += wce->pcm[2 * trp] * tg;
          wr += wce->pcm[2 * trp + 1] * tg;
        }
      } else {
        wl = audible ? loopsample * vol[t][l] : 0.0f;
        wr = wl;
      }
      /* One pass over the whole chain either way. The printed Pre slots are
       * settled bypasses by now, so they cost a bit-exact skip (D-BITEXACT)
       * and the Post entries downstream of them process normally.
       *
       * A whole-track print covers this part's chain entirely, so it is
       * skipped rather than walked: its state was settled to bypass at that
       * engage edge and a fallback re-enters through the clean path. */
#ifndef LE_MIX_JOBS_TU
      if (has_fx[t][l] && !track_printed) {
        fx_apply_chain(&ln->fx, sr, fx_cap, &wl, &wr, fx_count[t][l],
                       fx_type[t][l], fx_params[t][l], fx_enabled[t][l]);
      }
#endif
#ifdef LE_MIX_HEARD_TU
    lane_heard:
      if (hp.done) {
        wl = hp.l;
        wr = hp.r;
      }
#endif
      /* What the chain made (#1870); with the track's chains as jobs, what
       * the job will feed it, or the heard crossfade's output. */
      if (has_fx[t][l]) le_fx_note_output(&ln->fx, wl, wr);
#ifdef LE_MIX_JOBS_TU
      /* The rest of the lane's frame is its track's job's (le_trk_job_run). */
      {
        le_trk_job_lane* const jl = &tj->lane[l];
        jl->l[ji] = wl;
        jl->r[ji] = wr;
        jl->pan_l[ji] = pan_gl[t][l];
        jl->pan_r[ji] = pan_gr[t][l];
        jl->gain[ji] = load_f32(&tr->a_gain_bits) * tr->fade_sample * gate;
        jl->mg[ji] = mg;
        jl->mask[ji] = out_mask[t][l] & out_enabled;
        jl->flags[ji] =
            (uint8_t)(LE_TJ_PRESENT |
                      (has_fx[t][l] && !track_printed &&
                               (!hp.done || hp.chain)
                           ? LE_TJ_CHAIN
                           : 0u) |
                      (routes ? LE_TJ_ROUTES : 0u) |
                      (gate_ok ? LE_TJ_GATE_OK : 0u));
        goto lane_meters;
      }
#endif
      /* Pan (slice 3): placement of the lane's pair, after the chain and
       * after the cache (the cache holds the unpanned render). The gains
       * were computed when the pan was set; centre is exact unity, so an
       * unpanned lane stays bit-identical. */
      wl *= pan_gl[t][l];
      wr *= pan_gr[t][l];
      if (!trk_has_fx[t]) {
        const float gain = load_f32(&tr->a_gain_bits) * tr->fade_sample * gate;
        wl *= gain;
        wr *= gain;
        /* Empty Track chain (the default and the migration state): the legacy
         * per-lane routing runs untouched — bit-identical to the pre-part-1b
         * engine (D-TRACKROUTE's fingerprint invariant). */
        if (routes) {
          const uint32_t routed = out_mask[t][l] & out_enabled;
          if (at_has_fx) {
            le_fx_route_frame(rec, ch_out, routed, wl, wr);
          } else {
            le_fx_route(out, f, ch_out, routed, wl, wr);
          }
          /* The meter reads what reaches an output: a lane routed to
           * nothing (or only to disabled outputs) sends nothing. */
          if (routed) {
            trk_l += wl;
            trk_r += wr;
          }
        }
      } else {
        /* Non-empty Track chain: accumulate onto the stereo bus instead.
         * Topology keys off EMPTINESS, not enabled — a chain-disabled but
         * non-empty chain stays on this bus path (part 1a's bypass makes it
         * dry), so a stomp toggles DSP, never routing. The bus routes via
         * the union of the gate-open lanes' destinations, playing or not:
         * a Stop leaves the union intact so the chain's tail drains, a Mute
         * takes the lane's route out of it (the track's own chain is gated
         * with the track; only the shared output chains drain under Mute,
         * see the accepted tail distinctions). */
        if (routes && !track_printed) {
          bus_l += wl * mg;
          bus_r += wr * mg;
        }
        /* The routing union is built from the parts either way: the printed
         * pair reaches exactly the destinations the parts would have. The
         * solo gain and the loudest part gain scale the chain's output
         * below (#1400). */
        if (gate_ok) {
          bus_mask |= out_mask[t][l] & out_enabled;
          if (mg > bus_mg) bus_mg = mg;
        }
      }

#ifdef LE_MIX_JOBS_TU
    lane_meters:
#endif
      {
      const float la = fabsf(loopsample);
      if (la > lane_peak[t][l]) lane_peak[t][l] = la;
      /* An overdub draws the loop as it now holds it (#1955): the sample just
       * written, the old content after feedback plus the new layer, so the
       * layer shows as it lands rather than a pass later, and a feedback below
       * 1 shows the old content faded. The bucket follows the read head, which
       * the write head trails by the record offset: on a short loop the layer
       * draws that many frames late until the next pass plays it in place. */
      const float viz = dub_peak >= 0.0f ? dub_peak : la;
      if (viz > frame_trk_peak[t]) frame_trk_peak[t] = viz;
      lane_sumsq[t][l] += loopsample * loopsample;
      /* The track's own level is the SUM of its lanes, not lane 0's (#655).
       * frame_trk_peak above is a max, which the visualizer wants; a meter
       * wants what the lanes add up to, because that is what a listener
       * hears when several layers play together.
       *
       * Sums the same dry `loopsample` the per-lane meters read, rather than
       * the audible/routed value: that keeps this a pure "all lanes instead
       * of lane 0" fix and does not quietly introduce a new mute semantic
       * that nobody asked for. */
      trk_mix += loopsample;
      }
    }
    {
      const float ma = fabsf(trk_mix);
      if (ma > trk_peak[t]) trk_peak[t] = ma;
      trk_sumsq[t] += trk_mix * trk_mix;
    }

    /* Track-stage chain (D-TRACKROUTE): runs ONCE per track per frame,
     * every frame the chain is non-empty — even when no lane is audible (the
     * bus stays at its seeded 0, 0) — so delay tails and LFO phase stay
     * continuous, mirroring the lane chains' run-on-silence rule above. The
     * wet pair routes via the union of the gate-open lanes' destinations,
     * so the chain's tail keeps reaching the outputs after a Stop and is
     * gated by a Mute (slice 3b tail distinctions). Meters
     * (lane_peak / lane_sumsq / frame_trk_peak above) keep reading the dry
     * loopsample, untouched by this stage. */
    if (track_printed) {
      /* The rendered combination replaces the parts' sum. Gated the way a
       * part's print is: a stopped or soloed-away track feeds its chain
       * silence, so the Post run drains exactly as it does live. Each part's
       * own mute is already inside the render. */
      bus_l = 0.0f;
      bus_r = 0.0f;
      if (sg > 0.0f && sounding && trk_rp >= 0 && trk_rp < tce->len) {
        bus_l = tce->pcm[2 * trk_rp] * pg;
        bus_r = tce->pcm[2 * trk_rp + 1] * pg;
      }
      /* A Stop's fade-out reads the print on from where it stopped. */
      const int32_t trp = (int32_t)tail_at;
      if (sg > 0.0f && tail && trp >= 0 && trp < tce->len) {
        bus_l += tce->pcm[2 * trp] * tg;
        bus_r += tce->pcm[2 * trp + 1] * tg;
      }
    }
#ifdef LE_MIX_JOBS_TU
    /* The track chain, its gates and the routing are the job's and the
     * join's (le_trk_job_run, le_trk_jobs_end). */
    tj->flags[ji] = (uint8_t)((trk_has_fx[t] ? LE_TJ_TRK_FX : 0u) |
                              (track_printed ? LE_TJ_TRK_PRINTED : 0u) |
                              ((clear_pre >> t) & 1u ? LE_TJ_TRK_CLEAR : 0u));
    tj->print_l[ji] = bus_l;
    tj->print_r[ji] = bus_r;
    tj->bus_gain[ji] = load_f32(&tr->a_gain_bits) * tr->fade_sample;
    tj->sg[ji] = sg;
    (void)bus_mask;
    (void)bus_mg;
    (void)trk_l;
    (void)trk_r;
    goto track_done;
#endif
    if (trk_has_fx[t]) {
      fx_apply_chain_with_gain(&tr->bus.fx, sr, fx_cap, &bus_l, &bus_r,
                     trk_fx_count[t], trk_fx_type[t], trk_fx_params[t],
                     trk_fx_enabled[t], trk_fx_pre_count[t],
                     load_f32(&tr->a_gain_bits) * tr->fade_sample);
      /* The track's gates (#1400): unity while any part is open and the
       * track is not soloed away, so a steady bus is bit-identical. */
      const float bus_gate = bus_mg * sg;
      bus_l *= bus_gate;
      bus_r *= bus_gate;
      if (at_has_fx) {
        le_fx_route_frame(rec, ch_out, bus_mask, bus_l, bus_r);
      } else {
        le_fx_route(out, f, ch_out, bus_mask, bus_l, bus_r);
      }
      if (bus_mask) {
        trk_l = bus_l;
        trk_r = bus_r;
      }
    }
    {
      const float al = fabsf(trk_l);
      const float ar = fabsf(trk_r);
      if (al > trk_lpeak[t]) trk_lpeak[t] = al;
      if (ar > trk_rpeak[t]) trk_rpeak[t] = ar;
    }
#ifdef LE_MIX_JOBS_TU
  track_done:
#endif

    /* Advance the overdub pass once per written frame (all lanes share the one
     * write head), to its boundary, where the next pass begins. */
    if (dub_writes && tr->dub_len > 0) {
      tr->dub_phase++;
      if (tr->dub_phase >= tr->dub_len) {
        tr->dub_phase = 0;
        le_dub_boundary(e, tr, perf_frame_base + f);
      }
    }

    /* #728: the trailing overlap capture completes here (once per frame per
     * track, all lanes having just written this frame's sample) and folds the
     * captured continuation into the head. The two folds touch disjoint
     * regions of the live slot (the shadow one only READS [len, len + F)),
     * so their order is immaterial. */
    /* The Reverse turn window counts down once per frame per track (#1162),
     * sounding or not: a toggle on a muted or soon-stopped track must not
     * leave a stale old head for a later Play to mix. */
    if (tr->turn_left > 0) --tr->turn_left;
    if (seam_w >= 0 && --tr->seam_capture == 0) {
#ifdef LE_MIX_HEARD_TU
      le_heard_seam_fold(e, tr, tr->seam_len, seam_f, 1);
#endif
      le_seam_fold_dub_shadow(tr, tr->seam_len, seam_f);
      le_seam_fold(tr, tr->seam_len, seam_f);
      /* [R1] seam fold: an in-place content write, and the only one in the
       * new-track path that does NOT already ride a finalize bump. The master
       * path folds and then calls finalize_master, which bumps; here the
       * finalize bumped F frames ago, so without this the wet cache would key
       * the un-crossfaded head as current — a copy spanning the fold would
       * publish torn content, and one completing just before it would replay
       * exactly the click this fold removes. */
      le_audio_rev_bump_finished(tr);
    }
  }

  /* The All tracks stage: one chain, one instance per destination. The
   * accepted design's "single shared chain applied after the loop tracks are
   * combined" — and only them: live monitoring, the click and the output
   * chains all join after this, which is what makes this stage different from
   * an output chain.
   *
   * Per bus because slice 3b made output selection per source: a track on
   * Main and a track on Monitor are two different recorded mixes, and one
   * shared instance would have to send each track's audio to the other's
   * jacks. Every bus of the device runs, fed or not, so a tail that started
   * on one keeps draining while nothing new arrives — the same run-on-silence
   * rule the lane and track chains follow.
   *
   * A single-channel last bus processes its channel as l == r and writes only
   * that channel, exactly as output_bus_frame does. */
#ifdef LE_MIX_JOBS_TU
  /* After the join, with the tracks (le_trk_jobs_end). */
  (void)rec;
  e->trk_job_rec = ji + 1u;
  return;
#endif
  if (at_has_fx) {
    float* o = out + (size_t)f * (size_t)ch_out;
    const int bus_n = (ch_out + 1) / 2;
    for (int k = 0; k < bus_n && k < LE_MAX_OUTPUT_BUSES; ++k) {
      const int c0 = 2 * k;
      const int c1 = c0 + 1 < ch_out ? c0 + 1 : -1;
      float l = rec[c0];
      float r = c1 >= 0 ? rec[c1] : l;
      fx_apply_chain(&e->all_tracks_fx[k], sr, fx_cap, &l, &r, at_fx_count,
                     at_fx_type, at_fx_params, at_fx_enabled);
      /* The chain keeps ticking on silence so tails can finish, but a
       * disabled physical jack must not receive stored or crossfed sound. */
      if (out_enabled & (1u << c0)) o[c0] += l;
      if (c1 >= 0 && (out_enabled & (1u << c1))) o[c1] += r;
    }
  }
}



#if defined(LE_MIX_JOBS_TU) && !defined(LE_MIX_OWN_TU)
/* ---- Track chains as jobs (#1729, le_trk_job in engine_private.h) ---- */

/* Sets [time] to block frame [i]: its clock, and the tempo of the anchors
 * the first loop set up to it, replayed from [*tev] on into [*tempo] (the
 * cursor's own, so a caller running ahead of another leaves its tempo be). */
static inline void le_trk_time_at(const le_fx_par* p, le_fx_time* time,
                                  le_fx_tempo* tempo, int32_t* tev,
                                  uint32_t i) {
  while (*tev < p->tev_n && p->tev_at[*tev] <= (int32_t)i) {
    *tempo = p->tev[(*tev)++];
  }
  time->tempo = *tempo;
  atomic_store_explicit(&time->a_frame, p->clock + i, memory_order_relaxed);
}

/* Input [c]'s live signal at block frame [i]: what its chain made of it, or
 * the input itself without one (mix_monitors_frame's choice). */
static inline void le_trk_live_frame(const le_engine* e, int32_t c, uint32_t i,
                                     float* l, float* r) {
  const le_fx_par* p = &e->fx_par;
  if (e->fx_snap.mon_has[c]) {
    *l = p->mon_l[c][i];
    *r = p->mon_r[c][i];
  } else if (c >= LE_INSTRUMENT_SOURCE_BASE) {
    le_instrument_source_frame(e, c, p->f0 + i, l, r);
  } else {
    *l = p->in[(p->f0 + i) * (uint32_t)p->ch_in + (uint32_t)c];
    *r = *l;
  }
}

void le_trk_job_run(le_engine* e, int t, uint32_t upto) {
  const le_fx_par* p = &e->fx_par;
  le_trk_job* j = &e->trk_job[t];
  le_track* tr = &e->tracks[t];
  const le_fx_snapshot* sn = &e->fx_snap;
  for (uint32_t i = j->done; i < upto; ++i) {
    if (p->owned[i]) continue; /* the latency harness's frame: no mixer */
    le_trk_time_at(p, &j->time, &j->tempo, &j->tev, i);
    const uint8_t tf = j->flags[i];
    const int trk_fx = (tf & LE_TJ_TRK_FX) != 0u;
    const int printed = (tf & LE_TJ_TRK_PRINTED) != 0u;
    float bus_l = 0.0f;
    float bus_r = 0.0f;
    uint32_t bus_mask = 0u;
    float bus_mg = 0.0f;
    /* The mixer's lane tail, from the chain on (mix_tracks_frame). */
    for (int32_t l = 0; l < j->lane_n; ++l) {
      le_trk_job_lane* jl = &j->lane[l];
      const uint8_t lf = jl->flags[i];
      if (!(lf & LE_TJ_PRESENT)) continue;
      float wl = jl->l[i];
      float wr = jl->r[i];
      if (lf & LE_TJ_CHAIN) {
        fx_apply_chain(&tr->lanes[l].fx, p->sr, p->fx_cap, &wl, &wr,
                       sn->lane_count[t][l], sn->lane_type[t][l],
                       sn->lane_params[t][l], sn->lane_enabled[t][l]);
        le_fx_note_output(&tr->lanes[l].fx, wl, wr);
      }
      wl *= jl->pan_l[i];
      wr *= jl->pan_r[i];
      if (!trk_fx) {
        const float gain = jl->gain[i];
        wl *= gain;
        wr *= gain;
      } else {
        const float mg = jl->mg[i];
        if ((lf & LE_TJ_ROUTES) && !printed) {
          bus_l += wl * mg;
          bus_r += wr * mg;
        }
        if (lf & LE_TJ_GATE_OK) {
          bus_mask |= jl->mask[i];
          if (mg > bus_mg) bus_mg = mg;
        }
      }
      jl->l[i] = wl;
      jl->r[i] = wr;
    }
    if (printed) {
      bus_l = j->print_l[i];
      bus_r = j->print_r[i];
    }
    if (trk_fx) {
      if (tf & LE_TJ_TRK_CLEAR) {
        le_fx_state_clear_tails_range(&tr->bus.fx, tr->bus.a_fx_type, 0,
                                      sn->trk_pre_count[t], p->fx_cap);
      }
      /* The live input joins the lanes' sum (SEG-125), and holds the track's
       * output open over a mute it is heard through. */
      const uint8_t live = j->live_in != 0u ? j->live_on[i] : 0u;
      if (live != 0u) {
        for (int l = 0; l < LE_MAX_LANES; ++l) {
          if (!((live >> l) & 1u)) continue;
          const le_trk_job_lane* jl = &j->lane[l];
          float ll, lr;
          le_trk_live_frame(e, jl->live_src[i], i, &ll, &lr);
          bus_l += ll * jl->live_l[i];
          bus_r += lr * jl->live_r[i];
        }
        bus_mask |= j->live_mask[i];
        if (j->live_mg[i] > bus_mg) bus_mg = j->live_mg[i];
      }
      fx_apply_chain_with_gain(&tr->bus.fx, p->sr, p->fx_cap, &bus_l, &bus_r,
                               sn->trk_count[t], sn->trk_type[t],
                               sn->trk_params[t], sn->trk_enabled[t],
                               sn->trk_pre_count[t], j->bus_gain[i]);
      const float bus_gate = bus_mg * j->sg[i];
      bus_l *= bus_gate;
      bus_r *= bus_gate;
    }
    j->bus_l[i] = bus_l;
    j->bus_r[i] = bus_r;
    j->bus_mask[i] = bus_mask;
  }
  if (upto > j->done) j->done = upto;
}

/* Runs lane [l]'s chain alone, for the frames of the block before [upto] its
 * track's job has not run. */
static void le_trk_lane_run(le_engine* e, int t, int l, uint32_t upto) {
  const le_fx_par* p = &e->fx_par;
  le_trk_job* j = &e->trk_job[t];
  le_trk_job_lane* jl = &j->lane[l];
  const le_fx_snapshot* sn = &e->fx_snap;
  le_fx_state* fx = &e->tracks[t].lanes[l].fx;
  uint32_t i = j->done > jl->chain_done ? j->done : jl->chain_done;
  le_fx_tempo tempo = p->tempo0;
  int32_t tev = 0;
  for (; i < upto; ++i) {
    if (p->owned[i]) continue;
    if (!(jl->flags[i] & LE_TJ_PRESENT) || !(jl->flags[i] & LE_TJ_CHAIN)) {
      continue;
    }
    le_trk_time_at(p, &j->time, &tempo, &tev, i);
    fx_apply_chain(fx, p->sr, p->fx_cap, &jl->l[i], &jl->r[i],
                   sn->lane_count[t][l], sn->lane_type[t][l],
                   sn->lane_params[t][l], sn->lane_enabled[t][l]);
    le_fx_note_output(fx, jl->l[i], jl->r[i]);
    jl->flags[i] = (uint8_t)(jl->flags[i] & ~LE_TJ_CHAIN);
  }
  if (upto > jl->chain_done) jl->chain_done = upto;
}

/* The same up to the frame the mixer is at, before the callback runs the
 * chain or settles it there itself (a heard lane's crossfade, a lane print):
 * the track's other lanes and its own chain stay the job's. */
void le_trk_lane_flush(le_engine* e, int t, int l) {
  if (!(e->trk_jobs_live & (1u << t))) return;
  le_trk_job* j = &e->trk_job[t];
  le_trk_lane_run(e, t, l, e->trk_job_rec);
  atomic_store_explicit(
      &j->time.a_frame,
      atomic_load_explicit(&e->a_fx_frame, memory_order_relaxed),
      memory_order_relaxed);
  j->time.tempo = e->fx_tempo;
}

void le_trk_job_lanes(le_engine* e, int t) {
  const int32_t n = e->trk_job[t].lane_n;
  for (int32_t l = 0; l < n; ++l) le_trk_lane_run(e, t, l, e->fx_par.n);
}

void le_trk_jobs_flush(le_engine* e, uint32_t tracks) {
  tracks &= e->trk_jobs_live;
  for (int t = 0; tracks != 0u; ++t, tracks >>= 1) {
    if (!(tracks & 1u)) continue;
    le_trk_job* j = &e->trk_job[t];
    if (e->live.tracks & (1u << t)) { /* its own chain waits (SEG-125) */
      for (int32_t l = 0; l < j->lane_n; ++l) le_trk_lane_flush(e, t, l);
      continue;
    }
    le_trk_job_run(e, t, e->trk_job_rec);
    /* What runs next on the callback reads the frame and tempo the engine is
     * at, as it would have without the job; the job sets its own again. */
    atomic_store_explicit(
        &j->time.a_frame,
        atomic_load_explicit(&e->a_fx_frame, memory_order_relaxed),
        memory_order_relaxed);
    j->time.tempo = e->fx_tempo;
  }
}

/* Points a chain's clock and tempo at [time], or back at the engine's. */
static inline void le_trk_time_bind(le_fx_state* fx, le_engine* e,
                                    le_fx_time* time) {
  fx->clock_src = time != NULL ? &time->a_frame : &e->a_fx_frame;
  fx->tempo = time != NULL ? &time->tempo : &e->fx_tempo;
}

uint32_t le_trk_jobs_begin(le_engine* e, int tc, const int32_t* lane_n,
                           const int* lane_fx_any) {
  le_fx_par* p = &e->fx_par;
  const le_fx_snapshot* sn = &e->fx_snap;
  e->trk_job_mon_n = p->jobs; /* every job queued so far is a monitor's */
  int force = 0;
#ifdef LE_NATIVE_TESTS
  force = le_test_trk_jobs_force;
#endif
  /* Only this path carries a live input (SEG-125). */
  const uint32_t live = e->live.tracks;
  if (live != 0u) force = 1;
  if (!force &&
      atomic_load_explicit(&p->a_workers, memory_order_relaxed) <= 0) {
    return 0u;
  }
  uint32_t chained = 0u;
  int n = 0;
  for (int t = 0; t < tc; ++t) {
    if (lane_fx_any[t] || sn->trk_has[t]) {
      chained |= 1u << t;
      ++n;
    }
  }
  /* One job alone gains nothing: the callback would wait for it. */
  if (n == 0 || (!force && p->jobs + n < 2)) return 0u;
  /* The tracks that may wait for an input's chain go last. */
  for (int last = 0; last < 2; ++last) {
    for (int t = 0; t < tc; ++t) {
      if (!((chained >> t) & 1u) || (int)((live >> t) & 1u) != last) continue;
      e->trk_job_t[p->jobs++ - e->trk_job_mon_n] = t;
    }
  }
  e->trk_job_mon_mask = 0u;
  for (int k = 0; live != 0u && k < e->trk_job_mon_n; ++k) {
    e->trk_job_mon_mask |= UINT64_C(1) << p->job_mon[k];
    atomic_store_explicit(&e->a_mon_done[p->job_mon[k]], 0u,
                          memory_order_relaxed);
  }
  for (int t = 0; t < tc; ++t) {
    le_trk_job* j = &e->trk_job[t];
    j->live_in = 0u;
    j->lane_n = lane_n[t];
    j->done = 0u;
    j->tev = 0;
    j->tempo = p->tempo0;
    j->time.tempo = p->tempo0;
    for (int l = 0; l < LE_MAX_LANES; ++l) j->lane[l].chain_done = 0u;
    atomic_store_explicit(&j->time.a_frame, p->clock, memory_order_relaxed);
    le_track* tr = &e->tracks[t];
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      le_trk_time_bind(&tr->lanes[l].fx, e, &j->time);
    }
    le_trk_time_bind(&tr->bus.fx, e, &j->time);
  }
  e->at_time.tempo = p->tempo0;
  atomic_store_explicit(&e->at_time.a_frame, p->clock, memory_order_relaxed);
  e->trk_job_at_tev = 0;
  for (int k = 0; k < LE_MAX_OUTPUT_BUSES; ++k) {
    le_trk_time_bind(&e->all_tracks_fx[k], e, &e->at_time);
  }
  e->trk_job_rec = 0u;
  e->trk_job_tc = tc;
  e->trk_jobs_live = (uint32_t)((1u << tc) - 1u);
#ifdef LE_NATIVE_TESTS
  ++e->trk_job_blocks;
#endif
  return chained;
}

void le_trk_jobs_end(le_engine* e, float* out, int ch_out,
                     uint32_t out_enabled, float* trk_lpeak,
                     float* trk_rpeak) {
  const le_fx_par* p = &e->fx_par;
  const le_fx_snapshot* sn = &e->fx_snap;
  const int tc = e->trk_job_tc;
  /* The tracks with no chain, and anything a job left: on the callback. */
  for (int t = 0; t < tc; ++t) le_trk_job_run(e, t, p->n);
  const int at_has = sn->at_has;
  const int bus_n = (ch_out + 1) / 2;
  le_fx_tempo at_tempo = p->tempo0;
  /* Every track onto the outputs, frame by frame, in the mixer's order; then
   * the All tracks stage, as at the end of mix_tracks_frame. */
  for (uint32_t i = 0; i < p->n; ++i) {
    if (p->owned[i]) continue;
    float* o = out + (size_t)(p->f0 + i) * (size_t)ch_out;
    float rec[LE_MAX_CHANNELS];
    if (at_has) {
      for (int c = 0; c < ch_out && c < LE_MAX_CHANNELS; ++c) rec[c] = 0.0f;
    }
    float* const dst = at_has ? rec : o;
    for (int t = 0; t < tc; ++t) {
      const le_trk_job* j = &e->trk_job[t];
      float trk_l = 0.0f;
      float trk_r = 0.0f;
      if (!(j->flags[i] & LE_TJ_TRK_FX)) {
        for (int32_t l = 0; l < j->lane_n; ++l) {
          const le_trk_job_lane* jl = &j->lane[l];
          const uint8_t lf = jl->flags[i];
          if (!(lf & LE_TJ_PRESENT) || !(lf & LE_TJ_ROUTES)) continue;
          const uint32_t routed = jl->mask[i];
          le_fx_route_frame(dst, ch_out, routed, jl->l[i], jl->r[i]);
          if (routed) {
            trk_l += jl->l[i];
            trk_r += jl->r[i];
          }
        }
      } else {
        le_fx_route_frame(dst, ch_out, j->bus_mask[i], j->bus_l[i],
                          j->bus_r[i]);
        if (j->bus_mask[i]) {
          trk_l = j->bus_l[i];
          trk_r = j->bus_r[i];
        }
      }
      const float al = fabsf(trk_l);
      const float ar = fabsf(trk_r);
      if (al > trk_lpeak[t]) trk_lpeak[t] = al;
      if (ar > trk_rpeak[t]) trk_rpeak[t] = ar;
    }
    if (at_has) {
      le_trk_time_at(p, &e->at_time, &at_tempo, &e->trk_job_at_tev, i);
      for (int k = 0; k < bus_n && k < LE_MAX_OUTPUT_BUSES; ++k) {
        const int c0 = 2 * k;
        const int c1 = c0 + 1 < ch_out ? c0 + 1 : -1;
        float l = rec[c0];
        float r = c1 >= 0 ? rec[c1] : l;
        fx_apply_chain(&e->all_tracks_fx[k], p->sr, p->fx_cap, &l, &r,
                       sn->at_count, sn->at_type, sn->at_params,
                       sn->at_enabled);
        if (out_enabled & (1u << c0)) o[c0] += l;
        if (c1 >= 0 && (out_enabled & (1u << c1))) o[c1] += r;
      }
    }
  }
  /* The chains read the engine's clock and tempo again. */
  for (int t = 0; t < tc; ++t) {
    le_track* tr = &e->tracks[t];
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      le_trk_time_bind(&tr->lanes[l].fx, e, NULL);
    }
    le_trk_time_bind(&tr->bus.fx, e, NULL);
  }
  for (int k = 0; k < LE_MAX_OUTPUT_BUSES; ++k) {
    le_trk_time_bind(&e->all_tracks_fx[k], e, NULL);
  }
  e->trk_jobs_live = 0u;
}
#endif /* LE_MIX_JOBS_TU && !LE_MIX_OWN_TU */

/* Test seam: drive one output frame through master_bus_frame (master gain ->
 * feed-forward limiter -> metering) with explicit params, so the limiter dynamics
 * (transparent below the ceiling, peak hold, smoothed attack with a brickwall
 * backstop above it, smooth release) can be exercised in isolation. Mirrors
 * what le_engine_process calls per frame. Not part of the FFI surface. */
#ifndef LE_MIX_HEARD_TU
void le_engine_master_bus_frame_for_test(le_engine* e, float* out, uint32_t f,
                                         int ch_out, float master_gain,
                                         int limiter_on, float limiter_ceiling,
                                         int32_t lim_hold, float lim_attack,
                                         float lim_release, float* out_sumsq,
                                         float* frame_out_peak) {
  float out_peak_ch[LE_MAX_CHANNELS] = {0};
  master_bus_frame(e, out, f, ch_out, master_gain, limiter_on, limiter_ceiling,
                   lim_hold > 0 ? lim_hold : 1, lim_attack, lim_release,
                   out_sumsq, frame_out_peak, out_peak_ch);
  atomic_fetch_add_explicit(&e->a_fx_frame, 1u, memory_order_relaxed);
}
#endif /* LE_MIX_HEARD_TU */

/* ---- the real-time DSP core ---- */

/* ---- MIDI clock sync (#1228 Part 2) ----------------------------------- */

/* The follower's time base: le_now_ns, or the test clock. */
static uint64_t le_clock_now(le_engine* e) {
  return e->now_fn != NULL ? e->now_fn(e->now_ctx) : le_now_ns();
}

/* A take is in progress, armed or counting in: the source cannot change. */
static int le_clock_sync_capture_blocked(le_engine* e) {
  if (e->count_in_total > 0) return 1;
  for (int32_t t = 0; t < e->track_count; ++t) {
    le_track* tr = &e->tracks[t];
    const int32_t st = load_i32(&tr->a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        tr->pending_record) {
      return 1;
    }
  }
  return 0;
}

static void le_clock_publish(le_engine* e) {
  const le_clock_follow* f = &e->clock_follow;
  store_i32(&e->a_clock_state, e->clock_source < 0 ? LE_CLOCK_STATE_INTERNAL
                                                   : f->state);
  store_f32(&e->a_clock_bpm_bits, e->clock_source < 0 ? 0.0f : f->display_bpm);
  store_i32(&e->a_clock_out_of_range,
            e->clock_source >= 0 && f->state != LE_CLOCK_FOLLOW_SYNCED &&
                f->out_of_range);
  store_i32(&e->a_clock_tempo_held, e->clock_tempo_held);
  atomic_store_explicit(&e->a_clock_pulses,
                        e->clock_source < 0 ? 0u : (uint32_t)f->pulses,
                        memory_order_relaxed);
}

/* Applies one complete sync vector, or refuses a source change under a
 * take, and publishes the receipt either way. */
static void le_clock_sync_apply(le_engine* e, const le_command* cmd,
                                uint64_t frame) {
  const int32_t port = cmd->clock_sync.port;
  const int32_t follow = cmd->clock_sync.follow_transport;
  const int32_t loss = cmd->clock_sync.loss_policy;
  int32_t result = LE_OK;
  if (port < -1 || port >= LE_MAX_MIDI_PORTS || (follow != 0 && follow != 1) ||
      (loss != LE_CLOCK_LOSS_KEEP_PLAYING && loss != LE_CLOCK_LOSS_STOP_LOOPS)) {
    result = LE_ERR_INVALID;
  } else if (port != e->clock_source && le_clock_sync_capture_blocked(e)) {
    result = LE_ERR_SYNC_LOCKED;
  } else {
    if (port != e->clock_source || !follow) {
      le_clock_transport_reset(e, frame);
    }
    if (port != e->clock_source) {
      if (port < 0) {
        /* Use internal tempo: the last external tempo stays, as MANUAL. */
        if (load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_EXTERNAL) {
          store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_MANUAL);
        }
      } else {
        le_clock_follow_reset(&e->clock_follow, load_i32(&e->a_ts_den));
        e->clock_tempo_pulses = 0;
        e->clock_tempo_due = 0;
      }
      le_clock_lock_reset(e);
      e->clock_source = port;
    }
    e->clock_follow_transport = follow;
    e->clock_loss_policy = loss;
    store_i32(&e->a_clock_source, e->clock_source);
    le_clock_send_source(e);
    store_i32(&e->a_clock_follow_transport, follow);
    store_i32(&e->a_clock_loss_policy, loss);
    le_clock_publish(e);
  }
  store_i32(&e->a_clock_result, result);
  atomic_store_explicit(&e->a_clock_receipt, cmd->clock_sync.sequence,
                        memory_order_release);
}

static float le_clock_clamp_bpm(double bpm) {
  if (bpm < (double)LE_GRID_TEMPO_MIN) return LE_GRID_TEMPO_MIN;
  if (bpm > (double)LE_GRID_TEMPO_MAX) return LE_GRID_TEMPO_MAX;
  return (float)bpm;
}

/* The rig's only take, when it is a defining one still recording and nothing
 * has set its end yet; NULL else. */
static le_track* le_clock_first_take(le_engine* e) {
  le_track* take = NULL;
  if (e->clock.length > 0 || e->count_in_total > 0) return NULL;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_EMPTY) continue;
    if (st != LE_TRACK_RECORDING || take != NULL || t->bar_end_state > 0 ||
        t->snap_end > 0 || t->xfade_capture > 0) {
      return NULL;
    }
    take = t;
  }
  return take;
}

/* Writes the follower's tempo as the session tempo while it is free to change
 * (no content locks it, D6). Once per beat, from a beat after an acquisition
 * or re-fit (le_clock_follow_tempo_ready): the seed itself is never written,
 * so a rig never runs a beat at a tempo the next beat corrects (PR #1259
 * review M1).
 *
 * The first tempo after an acquisition also reaches a first take that began
 * before it (one that waited for the clock begins as it is Synced): its bars
 * are the master's, not those of the tempo the session had. */
static void le_clock_write_tempo(le_engine* e) {
  const le_clock_follow* f = &e->clock_follow;
  if (f->state != LE_CLOCK_FOLLOW_SYNCED) return;
  le_track* take = e->clock_tempo_due ? le_clock_first_take(e) : NULL;
  if (take == NULL && le_tempo_locked(e)) return;
  e->clock_tempo_due = 0;
  const int32_t fpb = le_nominal_fpb(e);
  store_f32(&e->a_tempo_bpm_bits,
            le_clock_clamp_bpm(le_clock_follow_engine_bpm(f)));
  store_i32(&e->a_tempo_source, LE_TEMPO_SOURCE_EXTERNAL);
  regrid_surviving_master(e);
  /* Not le_time_all (SEG-278): loops recorded before any tempo was set have
   * not used this one, and the clock may correct it until a take does. The
   * take in progress answers for itself as it ends. */
  le_tempo_moved(e, fpb);
  if (take != NULL && take->length_preset_target_frames > 0) {
    const int32_t was = take->length_preset_target_frames;
    le_arm_length_preset_target(e, take);
    if (take->length_preset_target_frames <= take->record_pos) {
      take->length_preset_target_frames = was; /* past it already */
    }
  }
  e->clock_tempo_pulses = f->pulses;
}

/* How old a queued clock message may be and still be fed to the follower:
 * its loss floor. While the device is stopped nothing drains the rings, so
 * the first block after a start can hold old pulses, and old Start, Continue
 * and Stop bytes, which must not set the transport state now either (PR #1246
 * review note; PR #1259 review L4). */
#define LE_CLOCK_BACKLOG_NS 250000000ull

#include "engine_clock_transport.inc"

/* A loss acts where the stream has it, before the bytes behind it: a Start
 * right after it is the returned clock's. */
static uint32_t le_clock_losing(le_engine* e, uint32_t events,
                                uint64_t frame) {
  if (events & LE_CLOCK_EVENT_LOST) {
    le_clock_lost(e, frame);
    atomic_fetch_add_explicit(&e->a_clock_losses, 1u, memory_order_relaxed);
  }
  if (events & LE_CLOCK_EVENT_WAITING) {
    e->clock_follow.mark = 0u;
    le_clock_lock_drop(e);
  }
  return events;
}

/* Feeds one current event of the source port to the follower. */
static uint32_t le_clock_dispatch(le_engine* e, const le_midi_port_event* ev,
                                  uint64_t now_ns, uint64_t frame) {
  const int old =
      now_ns > LE_CLOCK_BACKLOG_NS && ev->t_ns < now_ns - LE_CLOCK_BACKLOG_NS;
  uint32_t events = 0u;
  switch (ev->status) {
    case 0xF8u:
      if (old) return 0u;
      return le_clock_losing(e, le_clock_pulse(e, ev->t_ns), frame);
    case 0xF2u:
      if (!old && e->clock_follow_transport) {
        le_clock_song_position(e, ev->data1 | (ev->data2 << 7));
      }
      return 0u;
    case 0xFAu:
    case 0xFBu:
    case 0xFCu:
      if (old) return 0u;
      /* The silence before it is judged first: that loss is not this one's. */
      events = le_clock_losing(
          e, le_clock_follow_check(&e->clock_follow, ev->t_ns), frame);
      events |= le_clock_losing(
          e, le_clock_follow_transport(&e->clock_follow, ev->status, ev->t_ns),
          frame);
      if (e->clock_follow_transport) {
        le_clock_transport_byte(e, ev->status, now_ns, frame);
      }
      return events;
    default:
      return 0u;
  }
}

/* After the drain: loss by silence, the per-beat tempo write, publication. */
static void le_clock_step(le_engine* e, uint32_t events, uint64_t now_ns,
                          uint64_t frame) {
  if (e->clock_source < 0) return;
  e->clock_now_ns = now_ns;
  le_clock_follow* f = &e->clock_follow;
  le_clock_follow_set_den(f, load_i32(&e->a_ts_den));
  const uint32_t silent = le_clock_follow_check(f, now_ns);
  le_clock_losing(e, silent, frame);
  events |= silent;
  if (events & (LE_CLOCK_EVENT_SYNCED | LE_CLOCK_EVENT_LOST |
                LE_CLOCK_EVENT_WAITING)) {
    /* No phase is carried across a gap (D4). A Start is no gap: its pulses
     * are counted from the downbeat while the follower still acquires. */
    if (e->clock_follow.mark == 0u) le_clock_lock_drop(e);
  }
  if (events & LE_CLOCK_EVENT_SYNCED) e->clock_tempo_due = 1;
  if (events & (LE_CLOCK_EVENT_SYNCED | LE_CLOCK_EVENT_REACQUIRED)) {
    e->clock_tempo_pulses = f->pulses; /* the first write is a beat on */
  }
  if (le_clock_follow_tempo_ready(f) &&
      f->pulses - e->clock_tempo_pulses >= (uint64_t)LE_CLOCK_FOLLOW_PPQN) {
    le_clock_write_tempo(e);
  }
  le_clock_publish(e);
}

/* Running totals of one drain (published once, after every port), and the
 * clock follower's events and time for this drain. */
typedef struct le_midi_drain_counts {
  uint32_t events, stale, gaps, lost, rebinds;
  uint32_t clock;
  uint64_t now_ns;
  uint64_t frame; /* this block's perf-log frame */
} le_midi_drain_counts;

/* The one place the drain hands something to its consumers, in the order
 * this is called. Instrument routing (#1197 Part 2c) plays an event and ends
 * the port's notes, sustain and expression on a GAP, LOST or REBOUND; MIDI
 * clock (#1228 Part 2) acts here too. */
static void le_midi_port_dispatch(le_engine* e, int port, int kind,
                                  const le_midi_port_event* ev,
                                  le_midi_drain_counts* n) {
  /* The MIDI clock follower (#1228 Part 2) reads the selected source port. */
  const int source = port == e->clock_source;
  switch (kind) {
    case LE_MIDI_DISPATCH_EVENT:
      n->events++;
      le_instruments_midi_event(e, port, ev);
      le_chords_midi(e->chords, port, ev->status, ev->data1, ev->data2);
      if (source) n->clock |= le_clock_dispatch(e, ev, n->now_ns, n->frame);
      break;
    case LE_MIDI_DISPATCH_GAP:
      n->gaps++;
      le_instruments_midi_gone(e, port);
      le_chords_midi_gone(e->chords, port);
      if (source) le_clock_follow_gap(&e->clock_follow);
      break;
    case LE_MIDI_DISPATCH_LOST:
      n->lost++;
      le_instruments_midi_gone(e, port);
      le_chords_midi_gone(e->chords, port);
      if (source) {
        e->clock_action = 0; /* a Start whose downbeat never came */
        n->clock |= le_clock_losing(e, le_clock_follow_lost(&e->clock_follow),
                                    n->frame);
      }
      break;
    case LE_MIDI_DISPATCH_REBOUND:
      n->rebinds++;
      le_instruments_midi_gone(e, port);
      le_chords_midi_gone(e->chords, port);
      /* The binding that fed the source port ended: a Synced follower has
       * lost its clock (counted, LOST, tempo and readout kept), a Lost one
       * stays Lost, and no acquisition line spans the two bindings (PR #1259
       * review M2). */
      if (source) {
        e->clock_action = 0; /* a Start whose downbeat never came */
        n->clock |= le_clock_losing(e, le_clock_follow_lost(&e->clock_follow),
                                    n->frame);
      }
      break;
    default: break;
  }
#ifdef LE_NATIVE_TESTS
  if (le_test_midi_dispatch_hook) le_test_midi_dispatch_hook(e, port, kind, ev);
#else
  (void)e;
  (void)port;
  (void)ev;
#endif
}

/* The native MIDI input sink (#1228 Part 1; le_midi_port.h): drains every
 * port ring once per block, right after the command drain, so a message is
 * at most one block old when it is applied. It is the only consumer of the
 * ports: it alone clears a port's gap and observes lost and binding edges,
 * and dispatches everything (le_midi_port_dispatch) in stream order:
 *   1. REBOUND when the port's generation moved since the last drain (a
 *      detach, a rebind, or a close followed at once by an attach): whatever
 *      the earlier binding started is over. Its queued events are dropped as
 *      stale and counted, never applied.
 *   2. The current binding's events in ring order. A gap (a full ring
 *      dropped messages) is dispatched at its exact position: after the
 *      last event queued before the loss. A binding that changes during the
 *      drain is dispatched as REBOUND at the first event of the new
 *      generation.
 *   3. LOST after the events: the lost flag is read (acquire) before the
 *      pops, and the producer marks it after pushing everything it read
 *      before the device went away, so those events come first. When the
 *      binding changes in the same drain, that loss belongs to the binding
 *      that ended and is dispatched just before its REBOUND, never after the
 *      new binding's events.
 * Instruments release a port's voices on GAP, LOST and REBOUND (review H3);
 * the clock follower counts pulses across a GAP and goes Lost on LOST and
 * on REBOUND.
 * Bounded: at most LE_MIDI_PORT_RING_CAP events per port per block, no
 * allocation, no lock. */
/* Dispatches a port's loss before the binding change that follows it, once
 * per drain: the lost flag read at the start of the drain belongs to the
 * binding that ended (PR #1246 review DL1). */
static void le_midi_port_lost_before_rebind(le_engine* e, int p,
                                            int32_t is_lost, int* lost_done,
                                            le_midi_drain_counts* n) {
  if (is_lost && !e->midi_port_lost_seen[p] && !*lost_done) {
    le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_LOST, NULL, n);
    *lost_done = 1;
  }
}

static void le_midi_ports_drain(le_engine* e, uint64_t frame) {
  le_midi_drain_counts n = {.frame = frame};
  if (e->clock_source >= 0) n.now_ns = le_clock_now(e);
  le_instruments_midi_begin(e); /* this block's route table (#1197 Part 2c) */
  for (int p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
    le_midi_port* port = &e->midi_ports[p];
    const int32_t is_lost =
        atomic_load_explicit(&port->a_lost, memory_order_acquire);
    uint32_t gen = atomic_load_explicit(&port->a_gen, memory_order_acquire);
    int lost_done = 0;
    if (gen != e->midi_port_gen_seen[p]) {
      e->midi_port_gen_seen[p] = gen;
      le_midi_port_lost_before_rebind(e, p, is_lost, &lost_done, &n);
      le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_REBOUND, NULL, &n);
    }
    /* Read before popping: every event queued below the gap index precedes
     * the loss, so the gap is dispatched when the pop reaches that index. */
    const size_t gap = le_midi_port_gap(port);
    int gap_reported = 0;
    le_midi_port_event ev;
    size_t index = 0;
    for (uint32_t k = 0;
         k < LE_MIDI_PORT_RING_CAP && le_midi_port_pop(port, &ev, &index); ++k) {
      if (gap != 0 && !gap_reported && index + 1u >= gap) {
        le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_GAP, NULL, &n);
        gap_reported = 1;
      }
      if (ev.gen != gen) {
        /* A binding made while this drain runs pushes a newer generation
         * (generations only increase): that is a rebind, not staleness. */
        const uint32_t now_gen =
            atomic_load_explicit(&port->a_gen, memory_order_acquire);
        if (ev.gen != now_gen) {
          n.stale++;
          continue;
        }
        gen = now_gen;
        e->midi_port_gen_seen[p] = gen;
        le_midi_port_lost_before_rebind(e, p, is_lost, &lost_done, &n);
        le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_REBOUND, NULL, &n);
      }
      le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_EVENT, &ev, &n);
    }
    if (gap != 0) {
      if (!gap_reported) {
        /* The loss follows every queued event. */
        le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_GAP, NULL, &n);
      }
      le_midi_port_clear_gap(port, gap);
    }
    if (is_lost && !e->midi_port_lost_seen[p] && !lost_done) {
      le_midi_port_dispatch(e, p, LE_MIDI_DISPATCH_LOST, NULL, &n);
    }
    e->midi_port_lost_seen[p] = is_lost;
  }
  le_clock_step(e, n.clock, n.now_ns, n.frame);
  if (n.events) {
    atomic_fetch_add_explicit(&e->a_midi_in_events, n.events, memory_order_relaxed);
  }
  if (n.stale) {
    atomic_fetch_add_explicit(&e->a_midi_in_stale, n.stale, memory_order_relaxed);
  }
  if (n.gaps) {
    atomic_fetch_add_explicit(&e->a_midi_in_overflows, n.gaps,
                              memory_order_relaxed);
  }
  if (n.lost) {
    atomic_fetch_add_explicit(&e->a_midi_in_lost, n.lost, memory_order_relaxed);
  }
  if (n.rebinds) {
    atomic_fetch_add_explicit(&e->a_midi_in_rebinds, n.rebinds,
                              memory_order_relaxed);
  }
}

/* ---- MIDI clock phase lock (#1228 Parts 3a and 3b, plan D4) ----
 *
 * Under an external source the session tempo is the master's, but two
 * crystals tens of ppm apart still drift a loop by milliseconds a minute.
 * Nothing is resampled for that: at each loop top the shared position moves
 * by the frames it has drifted from the master's pulses, at most 2 ms a lap,
 * under the turn window Reverse and Speed use, so every track on the shared
 * clock moves with it, nothing changes a take's length, and Overdub stays
 * available. The reference is the loop's own phase to the master's pulses
 * when the anchor was taken (a loop started mid-bar keeps its offset); only
 * drift is removed.
 *
 * A real tempo change on the master retimes the loops (le_tempo_retime) and
 * puts the shared clock where the anchor's pulse count says it belongs, so
 * the time the follower took to be sure of the new tempo is made up at once.
 * A change that goes on (a ramp) retimes once a bar.
 *
 * A take, an arm, a count-in or a launch defers both (a skipped or repeated
 * region would drop or double input): a slip to the first loop top after it,
 * a tempo change to its end. */

/* A master tempo this far from the session's for a beat is a real change,
 * not drift (about 400 ppm at 120 BPM, ten times any crystal's error). */
#define LE_CLOCK_REAL_CHANGE_BPM 0.05
/* An estimate younger than eight beats is only good to 0.15 BPM (D3's seed):
 * a loop already at the master's tempo must not be retimed to that error, so
 * until then a change is what the seed could not be wrong by. */
#define LE_CLOCK_YOUNG_CHANGE_BPM 0.2
#define LE_CLOCK_YOUNG_PULSES (8 * LE_CLOCK_FOLLOW_PPQN)
/* Drift under this many frames is left for the next lap. */
#define LE_CLOCK_SLIP_MIN_FRAMES 2
/* A retimed length is within this of its bars: half a frame of rounding, and
 * one more to keep a Sync half whole. */
#define LE_CLOCK_LAP_ROUNDING 2.0
/* The most one slip moves the shared clock. */
#define LE_CLOCK_SLIP_MAX_MS 2

/* The master's pulses per frame at the session tempo, in its unit. */
static double le_clock_pulses_per_frame(le_engine* e) {
  int32_t den = load_i32(&e->a_ts_den);
  if (den <= 0) den = 4;
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const double quarter_bpm =
      (double)load_f32(&e->a_tempo_bpm_bits) * 4.0 / (double)den;
  return quarter_bpm * LE_CLOCK_FOLLOW_PPQN / (60.0 * (double)sr);
}

/* The length of the master's bars the loop holds, in frames at the session
 * tempo. The clock's own length is that rounded to whole frames (and to
 * whole Sync slices); counting laps by the rounded length would drift from
 * the master by the rounding every lap. A loop that is not whole bars long
 * has only its own length. */
static double le_clock_lap_frames(le_engine* e) {
  const double len = (double)e->clock.length;
  const double ppf = le_clock_pulses_per_frame(e);
  int32_t den = load_i32(&e->a_ts_den);
  if (den <= 0) den = 4;
  if (!(ppf > 0.0) || e->grid_total_beats <= 0) return len;
  const double lap = (double)e->grid_total_beats * LE_CLOCK_FOLLOW_PPQN * 4.0 /
                     (double)den / ppf;
  return fabs(lap - len) <= LE_CLOCK_LAP_ROUNDING ? lap : len;
}

/* The shared clock's song frame since the anchor's lap. */
static int64_t le_clock_song_frame(le_engine* e) {
  return (int64_t)((e->loop_iteration - e->lock_iter0) *
                   (uint64_t)e->clock.length) +
         e->clock.position;
}

/* A track that keeps its recorded speed on a clock a tempo change moved. */
static int le_track_detached(le_engine* e, le_track* t) {
  return t->span_clock > 0 && t->span_clock != e->clock.length &&
         !le_track_follows(e, t);
}

/* Moves the shared clock `s` frames (the position stays within the lap) at
 * `frame`: every PLAYING track on it re-anchors through the turn window, the
 * old head reading on from where it was (a window still mixing is carried),
 * and the slip is logged for the renderer. A detached track reads on. */
static void le_clock_slip(le_engine* e, int32_t s, uint64_t frame) {
  double idx[LE_MAX_TRACKS], prev[LE_MAX_TRACKS];
  int64_t before[LE_MAX_TRACKS];
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    int32_t len;
    before[c] = le_track_song_position(e, t, &len);
    idx[c] = le_head_index(&t->head, before[c], len);
    prev[c] = le_head_index(&t->prev_head, before[c], len);
  }
  e->clock.position += s;
  store_i32(&e->a_master_pos, e->clock.position);
  uint32_t turned = 0;
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    int32_t len;
    const int64_t pos = le_track_song_position(e, t, &len);
    if (len <= 0 || pos == before[c] ||
        load_i32(&t->a_state) != LE_TRACK_PLAYING) {
      continue;
    }
    if (t->turn_left > 0) {
      t->prev_head.origin = le_head_origin(&t->prev_head, prev[c], pos, len);
    }
    if (le_track_detached(e, t)) {
      t->head.origin = le_head_origin(&t->head, idx[c], pos, len);
      continue; /* off the song's tempo, it has no phase to keep */
    }
    if (t->turn_left <= 0 && le_turn_begin(e, t, len) > 0) {
      t->prev_head.origin = le_head_origin(&t->prev_head, idx[c], pos, len);
    }
    turned |= 1u << c;
  }
  e->clock_slips++;
  e->clock_slip_total += s;
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_CLOCK_SLIP,
      .clock_slip_log = {(int16_t)s, (uint16_t)seam_xfade_frames(e),
                         e->clock.position, e->clock.length, turned}});
}

/* Takes the anchor here: the loop's place in its lap, `frac` of a frame past
 * the clock's position, beside the master's phase `k`. */
static void le_clock_lock_anchor(le_engine* e, double k, double frac) {
  const int32_t len = e->clock.length;
  e->lock_on = 1;
  e->lock_len = len;
  e->lock_lap = le_clock_lap_frames(e);
  e->lock_iter0 = e->loop_iteration;
  e->lock_s =
      ((double)e->clock.position + frac) * e->lock_lap / (double)len;
  e->lock_k = k;
  e->lock_wrap_iter = e->loop_iteration;
  e->lock_slip_due = 0;
  e->lock_rest = 0.0;
  e->lock_rest_iter = e->loop_iteration;
  e->lock_prev_s = e->clock.position;
  e->lock_prev_frame = e->frame_clock;
}

/* How far the master is ahead of the loop, in frames, at its phase `k`. */
static double le_clock_lock_error(le_engine* e, double k) {
  const double ppf = le_clock_pulses_per_frame(e);
  if (!(ppf > 0.0)) return 0.0;
  const double song =
      (double)(e->loop_iteration - e->lock_iter0) * e->lock_lap +
      (double)e->clock.position * e->lock_lap / (double)e->lock_len;
  return (k - e->lock_k) / ppf - (song - e->lock_s);
}

/* Whether a playing track is still mixing a turn window. The head it fades
 * in already sounds, so moving that head far would click. */
static int le_clock_turning(le_engine* e) {
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (t->turn_left > 0 && load_i32(&t->a_state) == LE_TRACK_PLAYING) return 1;
  }
  return 0;
}

/* Retimes the loops to `bpm` (#1228 Part 3b), the shared clock placed where
 * the anchor says the master is. The global Follow tempo Off does not lock
 * it as it locks a local change: the song follows the master, and a track
 * that does not follow the song keeps its recorded speed (owner, D4).
 * Returns 1 when done, 0 to try the next block, -1 when this loop cannot be
 * retimed (no beat grid, or no room for the new length). */
static int le_clock_retime(le_engine* e, float bpm, double k, uint64_t frame) {
  const int32_t len = e->clock.length;
  if (len <= 0 || load_i32(&e->a_loop_beats) <= 0) return -1;
  double at = -1.0;
  if (e->lock_on) {
    /* By whole laps the loop is where it was, so the nearest one. A move
     * across the loop top would skip or repeat what happens there: wait for
     * it, or to be clear of it, a time no longer than the move. */
    double by = le_clock_lock_error(e, k) / e->lock_lap;
    by -= floor(by + 0.5);
    /* The loop runs ahead of the master by the output's latency, a time, so
     * another part of a lap at another tempo. */
    const double ahead = (double)e->output_latency_frames *
                         ((double)bpm / load_f32(&e->a_tempo_bpm_bits) - 1.0);
    at = ((double)e->clock.position + ahead) / (double)len + by;
    if (at < 0.0 || at >= 1.0 || le_clock_turning(e)) return 0;
  }
  uint32_t attached = 0;
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) != LE_TRACK_EMPTY && !le_track_detached(e, t)) {
      attached |= 1u << c;
    }
  }
  if (!le_tempo_retime(e, bpm, LE_TEMPO_SOURCE_EXTERNAL, at, frame)) return -1;
  for (int c = 0; c < e->track_count; ++c) {
    if ((attached & (1u << c)) && le_track_detached(e, &e->tracks[c])) {
      atomic_fetch_add_explicit(&e->a_clock_detaches, 1u,
                                memory_order_relaxed);
    }
  }
  int32_t num = load_i32(&e->a_ts_num), den = load_i32(&e->a_ts_den);
  if (num <= 0) num = 4;
  if (den <= 0) den = 4;
  e->lock_next_retime =
      e->clock_follow.pulses +
      (uint64_t)(num * LE_CLOCK_FOLLOW_PPQN * 4 / den);
  return 1;
}

/* Once a block: a take whose Once was turned off before its lap ended loops
 * on, so it goes back to the place on the clock that external retimes took it
 * from, through a turn window. Like a slip it waits for a capture or an arm,
 * and for a window still mixing. */
static void le_once_rejoin(le_engine* e, uint64_t frame) {
  for (int c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (t->once_lag == 0.0 || load_i32(&t->a_one_shot) || t->turn_left > 0 ||
        load_i32(&t->a_state) == LE_TRACK_EMPTY || !le_tempo_change_safe(e)) {
      continue;
    }
    int32_t len;
    const int64_t pos = le_track_song_position(e, t, &len);
    double at = le_head_index(&t->head, pos, len) + t->once_lag;
    t->once_lag = 0.0;
    if (len <= 0) continue;
    if (t->head.rate == (double)(int64_t)t->head.rate) {
      at = (double)(int64_t)(at + 0.5); /* whole samples, as le_head_move */
    }
    at = le_head_wrap(at, len);
    const int32_t turn = le_turn_begin(e, t, len);
    t->head.origin = le_head_origin(&t->head, at, pos, len);
    if (!le_head_is_identity(&t->head)) le_track_disengage_prints(t);
    le_span_log(e, t, frame, t->log_play_len, at, turn);
    le_perf_head_jumped(e, t, frame);
  }
}

/* Once a block, after the drain: keeps the anchor, retimes the loops when
 * the master's tempo has changed, and at the first block after each loop top
 * slips the shared clock by its drift. */
static void le_clock_lock_step(le_engine* e, uint64_t frame) {
  if (e->clock_source < 0) return;
  const int32_t sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const double t_ns = le_clock_time_update(&e->clock_time, e->frame_clock,
                                           e->clock_now_ns, sr);
  const le_clock_follow* f = &e->clock_follow;
  le_clock_transport_step(e, t_ns, frame);
  if (f->state != LE_CLOCK_FOLLOW_SYNCED) {
    if (f->mark == 0u) le_clock_lock_drop(e);
    return;
  }
  const int32_t mode = load_i32(&e->a_looper_mode);
  const int32_t len = e->clock.length;
  /* No shared loop is running, or none that used the tempo (SEG-278): there
   * is nothing to keep in time with the master. */
  const int idle = len <= 0 || mode == LE_LOOPER_MODE_FREE ||
                   mode == LE_LOOPER_MODE_SONG || le_transport_held(e) ||
                   !le_tempo_locked(e);
  if (idle) e->lock_on = 0;
  if (e->lock_on) {
    /* Anything but this many frames of running clock since the last block (a
     * stop, a relaunch, a new length) ends the anchor. */
    const int64_t song = le_clock_song_frame(e);
    if (len != e->lock_len ||
        song - e->lock_prev_s !=
            (int64_t)(e->frame_clock - e->lock_prev_frame)) {
      e->lock_on = 0;
    } else {
      e->lock_prev_s = song;
      e->lock_prev_frame = e->frame_clock;
    }
  }
  double k = 0.0;
  if (!(t_ns > 0.0) || !le_clock_follow_phase_at(f, (uint64_t)t_ns, &k)) {
    /* A tempo step is being fitted. The pulses are still counted, so the
     * anchor holds, and the beat the new tempo must last to be believed is
     * the one the follower takes over it. A first estimate has no step behind
     * it: its beat starts when it is ready. */
    if (f->refit && !e->lock_off) {
      e->lock_off = 1;
      e->lock_off_pulses = f->pulses;
    }
    return;
  }

  const float session = load_f32(&e->a_tempo_bpm_bits);
  const float master = le_clock_clamp_bpm(le_clock_follow_engine_bpm(f));
  const int off = fabs((double)master - (double)session) >
                  (f->since < LE_CLOCK_YOUNG_PULSES ? LE_CLOCK_YOUNG_CHANGE_BPM
                                                    : LE_CLOCK_REAL_CHANGE_BPM);
  if (!off) {
    e->lock_off = 0;
  } else if (!e->lock_off) {
    e->lock_off = 1;
    e->lock_off_pulses = f->pulses;
  }
  if (off && (int64_t)(f->pulses - e->lock_off_pulses) >=
                 LE_CLOCK_FOLLOW_PPQN) {
    e->lock_retime = 1;
  }
  if (e->lock_retime && !le_tempo_locked(e)) {
    /* Nothing recorded holds the tempo: le_clock_write_tempo sets it. */
    e->lock_retime = 0;
    e->lock_on = 0;
  }
  if (e->lock_retime) {
    const int busy = !le_tempo_change_safe(e);
    e->clock_tempo_held = busy && off;
    if (busy || f->pulses < e->lock_next_retime) return;
    /* Back at the session tempo after the wait, the loops only move to where
     * the master is. */
    const int done = le_clock_retime(e, off ? master : session, k, frame);
    if (done == 0) return;
    e->lock_retime = 0;
    e->lock_off = 0;
    e->clock_tempo_held = done < 0 && off;
    if (done > 0 && e->lock_on) {
      le_clock_lock_anchor(e, k, e->retime_frac);
    } else {
      e->lock_on = 0;
    }
    return;
  }
  if (e->clock_tempo_held) {
    if (off) return; /* a loop that cannot follow this tempo */
    e->clock_tempo_held = 0;
  }

  if (idle) return;
  if (!e->lock_on) {
    le_clock_lock_anchor(e, k, 0.0);
    return;
  }
  if (e->loop_iteration != e->lock_wrap_iter) {
    e->lock_wrap_iter = e->loop_iteration;
    e->lock_slip_due = 1;
  }
  if (!e->lock_slip_due) return;
  if (!le_tempo_change_safe(e)) {
    e->lock_slip_due = 0; /* deferred to the first loop top after it */
    return;
  }
  const double phi = le_clock_lock_error(e, k);
  int64_t cap = (int64_t)sr * LE_CLOCK_SLIP_MAX_MS / 1000;
  /* On a long loop a tempo a few hundredths off drifts more in a lap than a
   * slip takes back. A lap measures the tempo better than the follower can,
   * so the loops are retimed to what it says. A larger error than the
   * follower would miss is jitter in the phase, not tempo. Within
   * LE_TEMPO_SNAP_BPM of the recorded tempo the loops stay at it, so that
   * Overdub stays available, and one slip takes the whole error back. */
  const uint64_t laps = e->loop_iteration - e->lock_rest_iter;
  if (laps > 0) {
    const double drift = (phi - e->lock_rest) / (double)laps;
    const double fix = (double)session * drift / e->lock_lap;
    if (fabs(drift) > (double)cap && le_tempo_locked(e) &&
        fabs(fix) <= 2.0 * LE_CLOCK_REAL_CHANGE_BPM) {
      const float to = le_clock_clamp_bpm((double)session + fix);
      const float recorded =
          e->rec_master_len > 0 && e->rec_bpm > 0.0f ? e->rec_bpm : session;
      if (session == recorded && fabsf(to - recorded) < LE_TEMPO_SNAP_BPM) {
        if (le_clock_turning(e)) return;
        cap = INT16_MAX; /* what the logged fact holds */
      } else {
        const int done = le_clock_retime(e, to, k, frame);
        if (done == 0) return;
        if (done > 0) {
          le_clock_lock_anchor(e, k, e->retime_frac);
          return;
        }
      }
    }
  }
  int64_t slip = 0;
  if (fabs(phi) >= (double)LE_CLOCK_SLIP_MIN_FRAMES) {
    slip = llround(phi);
    if (slip > cap) slip = cap;
    if (slip < -cap) slip = -cap;
    const int64_t to = (int64_t)e->clock.position + slip;
    if (to < 0 || to >= len) return; /* too near the top: the next block */
    le_clock_slip(e, (int32_t)slip, frame);
    e->lock_prev_s += slip;
  }
  e->lock_rest = phi - (double)slip;
  e->lock_rest_iter = e->loop_iteration;
  e->lock_slip_due = 0;
}


#ifndef LE_MIX_HEARD_TU
/* The end of a heard block's first loop (#1713): the post-pass writes the
 * logged clean-take writes' input chain output and replays the content
 * operations, then a layer that retired in the block, complete now
 * (le_dub_boundary), is announced. A full event ring parks it, as at the
 * boundary: the next block's start retries. */
static LE_BRIDGE_NOINLINE void le_heard_block_end(
    le_engine* e, const le_fx_par* par, uint32_t b0, const float* in,
    int ch_in, const float* in_trim, uint32_t excluded, int tc) {
  le_heard_post(e, par, b0, in, ch_in, in_trim, excluded);
  const uint32_t retired = e->heard_retire_mask;
  e->heard_retire_mask = 0u;
  for (int t = 0; retired != 0u && t < tc; ++t) {
    if (!(retired & (1u << t))) continue;
    le_track* tr = &e->tracks[t];
    if (tr->dub_retire_slot == e->heard_retire_slot[t]) {
      le_dub_try_retire(e, tr, e->heard_retire_frame[t]);
      continue;
    }
    /* Cleared from the track since (le_dub_drop_armed): announced as the
     * plain path would already have, at the boundary. */
    const le_command evt = {.code = LE_EVT_LAYER_RETIRED,
                            .evt = {t, e->heard_retire_slot[t],
                                    e->heard_retire_gen[t],
                                    e->heard_retire_len[t],
                                    e->perf.armed ? e->heard_retire_frame[t]
                                                  : LE_RETIRE_UNLOGGED}};
    if (le_ring_push(&e->evt_ring, evt)) {
      le_plog_push(e, e->heard_retire_frame[t],
                   (le_command){.code = LE_PLOG_LAYER_RETIRED,
                                .evt = evt.evt});
    }
  }
}
#endif

#ifndef LE_MIX_HEARD_TU
LE_AUDIO_HOT_AT(0) void le_engine_process(le_engine* e, float* output, const float* input,
                       uint32_t frames) {
  le_flush_denormals(); /* per-thread; cheap to reassert every callback */
  /* Before anything reads a pool slot (SEG-300, le_block_over). */
  const uint64_t block_ticket =
      atomic_load_explicit(&e->a_block_ticket, memory_order_acquire);

  const int ch_in = e->in_channels > 0 ? e->in_channels : 1;
  const int ch_out = e->out_channels > 0 ? e->out_channels : 1;
  const int tc = e->track_count;
  float* out = output;
  const float* in = input;

  /* Snapshot the perf-log frame base once, before this buffer's frame count
   * is added to a_perf_frames below (see the end of this function) — every
   * command drained this call applies at the top of THIS buffer, so they all
   * share this one frame tag. Reading a_perf_frames here is safe with no
   * ordering ceremony: only this thread ever writes it. */
  const uint64_t perf_frame_base =
      atomic_load_explicit(&e->a_perf_frames, memory_order_relaxed);

  /* The FX clock (#941): this callback's first frame, before any command
   * can reset a slot, so a reset seeds the octaver's hop against the engine
   * clock. The frame loop below advances it once per frame. */
  e->fx_clock_base = (uint32_t)atomic_load_explicit(&e->a_frames,
                                                    memory_order_relaxed);
  atomic_store_explicit(&e->a_fx_frame, e->fx_clock_base, memory_order_relaxed);
  /* The chains that run after the first frame loop keep clocks of their own
   * (le_fx_time, #1515), which read the same frame here. */
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    atomic_store_explicit(&e->monitors[c].fx_time.a_frame, e->fx_clock_base,
                          memory_order_relaxed);
  }
  atomic_store_explicit(&e->obus_time.a_frame, e->fx_clock_base,
                        memory_order_relaxed);

  le_take_snap_publish(e); /* SEG-226 */
  if (le_clock_send_wanted(e) && frames > 0) {
    le_clock_send_begin(e, le_clock_now(e));
  }
  le_command cmd;
#if LE_PROFILE_SECTIONS
  uint32_t prof_ncmd = 0;
#endif
  while (le_ring_pop(&e->ring, &cmd)) {
    apply_command(e, &cmd, perf_frame_base);
    e->commands_applied++; /* rejected and no-op commands settle too */
#if LE_PROFILE_SECTIONS
    ++prof_ncmd;
#endif
  }
#if LE_PROFILE_SECTIONS
  le_prof_state.acc[LE_PROF_NCMD] = prof_ncmd;
#endif
  LE_PROF_MARK(LE_PROF_RING);
  le_head_land(e, perf_frame_base);
  /* A track that runs again gates by its mutes (#1773). The starts the
   * commands make close a spared gate as they land; this closes it for a
   * start made any other way (a Bounce or Undo installing a playing take, a
   * Redo from empty, a quantized fire) before the frames below mix it. */
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (!t->gate_spared) continue;
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING) {
      le_track_gate_mutes(t);
    }
  }

  le_stop_all_refollow(e);
  le_stop_fades_settle(e, perf_frame_base);

  /* Instruments (#1197): parameter changes and the note rings in posting
   * order before the MIDI drain, so a MIDI note meets a patch posted ahead
   * of it (review L2); then the budget over all of the block's notes
   * and this block of every instrument's bus, ahead of the frame loop. */
  le_instruments_apply(e);
  /* Close the count-in cancel-race grace window (code-review fix) right
   * after this block's command drain: it is open for exactly one block's
   * worth of draining — the block immediately following the commit that set
   * it (engine_private.h / le_count_in_commit have the full rationale) —
   * whether or not a matching press showed up to consume it. Before the
   * MIDI drain, since an external Start commits launches of its own. */
  for (int c = 0; c < tc; ++c) {
    e->launch_grace[c] = 0;
    store_i32(&e->tracks[c].a_launch_grace, 0);
  }
  le_midi_ports_drain(e, perf_frame_base);
  le_once_rejoin(e, perf_frame_base);
  le_clock_lock_step(e, perf_frame_base);
  /* The Harmonizer's chords for this block (SEG-85): the ones heard so far,
   * and MIDI's with the notes just drained. */
  e->fx_chords = le_chords_now(e->chords);
  atomic_store_explicit(&e->a_fx_chords, e->fx_chords, memory_order_relaxed);
  le_instruments_render(e, frames);

  /* Per-pass undo layer maintenance: close a pass that is over, fill its
   * layer and hand it off. Runs every call — including frames == 0 pumps (the
   * host tests' drain helper) — so a completed layer always retires. */
  /* Looper mode, read once per block: Free/Song changes how every track's
   * position and clock advance, and it used to be two relaxed loads per
   * FRAME (mix_tracks_frame's position override and advance_transport_frame's
   * per-track clocks) plus one here. Its only writers are le_engine_create
   * and the mode-switch command, which the ring drain above has already
   * applied, so the value cannot move during the block and this read is
   * exactly equivalent. */
  const int32_t looper_mode = load_i32(&e->a_looper_mode);
  const int free_or_song = looper_mode == LE_LOOPER_MODE_FREE ||
                           looper_mode == LE_LOOPER_MODE_SONG;
  LE_PROF_MARK(LE_PROF_CMD);
  le_own_copy_block(e, frames); /* SEG-288 */
  le_own_ahead_block(e);
  le_dub_block_update(e, perf_frame_base, frames);
  LE_PROF_MARK(LE_PROF_DUB);

  /* Global master output gain, read once per block after draining the ring so a
   * mid-block change applies from the next block (no per-frame atomic load). */
  const float master_gain = load_f32(&e->a_master_gain_bits);

  /* Master limiter + overdub feedback, read once per block (same rationale). */
  const int limiter_on = load_i32(&e->a_limiter_enabled) != 0;
  const float limiter_ceiling = load_f32(&e->a_limiter_ceiling_bits);
  const float overdub_fb = load_f32(&e->a_overdub_fb_bits);
  /* An off limiter holds no state, so switching it on starts from unity with
   * an empty hold instead of a gain left over from the last time it ran. */
  if (!limiter_on) {
    e->lim_gain = 1.0f;
    e->lim_hold_cur = 1.0f;
    e->lim_hold_prev = 1.0f;
    e->lim_hold_count = 0;
  }

  /* Click bus settings, read once per block (same rationale; the click's
   * volume is its ONLY gain stage — deliberately outside the master bus). */
  const int32_t click_mode = load_i32(&e->a_click_mode);
  const uint32_t click_mask =
      atomic_load_explicit(&e->a_click_mask, memory_order_relaxed);
  const float click_vol = load_f32(&e->a_click_volume_bits);
  float click_gl, click_gr;
  le_pan_gains(load_f32(&e->a_click_pan_bits), &click_gl, &click_gr);
  /* The limiter's ~50 ms peak-hold window (one period of 20 Hz), ~2 ms attack
   * down toward the needed gain (#725) and ~50 ms release back toward unity,
   * per block so the RT path never divides per frame. 2 ms is the trade:
   * shorter and the gain move starts to look like the step it replaces,
   * longer and the brickwall backstop clips more of the transient. */
  const float lim_sr = (float)(e->sample_rate > 0 ? e->sample_rate : 48000);
  const int32_t lim_hold_sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const int32_t lim_hold = lim_hold_sr / 20 > 0 ? lim_hold_sr / 20 : 1;
  const float lim_attack = le_one_pole_coeff(0.002f, lim_sr);
  const float lim_release = le_one_pole_coeff(0.05f, lim_sr);

  const int sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  /* The nominal frames-per-beat grid_beat_frame counts a grid-free loop in
   * (#1050), read once per block: the free-running scheduler's own formula,
   * so the loop's beats sit where the defining take's clicks did. */
  const int32_t nominal_fpb = le_nominal_fpb(e);
  /* Overdub punch declick: ramp the layered input in/out over ~10 ms so a punch
   * (in or out, including the instant rec/dub auto-dub) never bakes a step into
   * the loop buffer. One linear step per frame, settling in od_fade_frames. */
  int32_t od_fade_frames = sr / 100;
  if (od_fade_frames < 1) od_fade_frames = 1;
  const float od_step = 1.0f / (float)od_fade_frames;
  /* Loopback-labelled input channels are never recorded, monitored, or
   * metered (they carry our own output and would otherwise inflate the meter). */
  const uint32_t excluded =
      atomic_load_explicit(&e->a_excluded_input_mask, memory_order_relaxed);
  int active_in = 0;
  for (int c = 0; c < ch_in; ++c) {
    if (!(excluded & (1u << c))) ++active_in;
  }

  /* ---- Input clip ("HOT") detector (input clip, S2) ----
   * Always on, no params, on the raw device buffer `in`, so HOT reflects the
   * ADC (see the LE_CLIP_* doc).
   * LE_CLIP_RUN consecutive samples at |s| >= LE_CLIP_LEVEL latch the input's
   * bit for LE_CLIP_HOLD_MS of engine time (the a_frames timeline), refreshed
   * while the rail persists; the run counter carries across blocks so a run
   * split by a block boundary still latches. Loopback-excluded channels never
   * flag (they carry our own output — a hot master would read as a hot
   * input). Holds decay with processed frames, so the mask is recomputed and
   * published once per non-empty block whether or not input flows. */
  if (frames > 0) {
    const uint64_t clip_now =
        atomic_load_explicit(&e->a_frames, memory_order_relaxed);
    const uint64_t clip_hold = (uint64_t)sr * LE_CLIP_HOLD_MS / 1000u;
    const int clip_ch = ch_in < LE_MAX_CHANNELS ? ch_in : LE_MAX_CHANNELS;
    uint32_t clip_mask = 0u;
    for (int c = 0; c < clip_ch; ++c) {
      if (excluded & (1u << c)) {
        e->clip_run[c] = 0;
        e->clip_hold_until[c] = 0;
        continue;
      }
      if (in != NULL) {
        int32_t run = e->clip_run[c];
        for (uint32_t f = 0; f < frames; ++f) {
          if (fabsf(in[f * (uint32_t)ch_in + (uint32_t)c]) >= LE_CLIP_LEVEL) {
            if (++run >= LE_CLIP_RUN) {
              /* Latched (or refreshed): hold from THIS sample. Cap the run so
               * a sustained rail cannot overflow the counter. */
              e->clip_hold_until[c] = clip_now + f + 1u + clip_hold;
              run = LE_CLIP_RUN;
            }
          } else {
            run = 0;
          }
        }
        e->clip_run[c] = run;
      }
      /* HOT while the hold outlives this block's end (clip_now is the frame
       * count BEFORE this block; a_frames is bumped below). */
      if (e->clip_hold_until[c] > clip_now + frames) clip_mask |= 1u << c;
    }
    atomic_store_explicit(&e->a_input_clip_mask, clip_mask,
                          memory_order_relaxed);
  }

  float in_sumsq = 0.0f;
  float in_peak = 0.0f;
  float out_sumsq = 0.0f;
  float out_peak = 0.0f;
  /* Per-lane metering accumulators (each track's snapshot mirrors lane 0). */
  float lane_sumsq[LE_MAX_TRACKS][LE_MAX_LANES] = {{0}};
  float lane_peak[LE_MAX_TRACKS][LE_MAX_LANES] = {{0}};
  /* The TRACK's own level: its lanes summed per frame, then accumulated over
   * the block the same way the per-lane figures are (#655). */
  float trk_sumsq[LE_MAX_TRACKS] = {0};
  float trk_peak[LE_MAX_TRACKS] = {0};
  /* Post-fader stereo peaks per track (slice 3), see le_track_snapshot. */
  float trk_lpeak[LE_MAX_TRACKS] = {0};
  float trk_rpeak[LE_MAX_TRACKS] = {0};

  /* Active lane count per track (control-thread plain int; clamped once). */
  int32_t lane_n[LE_MAX_TRACKS];
  for (int t = 0; t < tc; ++t) lane_n[t] = le_lanes_active(&e->tracks[t]);

  /* Per-lane effect chains, snapshotted once per buffer (see snapshot_lane_fx).
   * has_fx gates the playback pass so lanes with no effects skip the chain;
   * fx_enabled carries the per-slot effective enable bits (D-EFFBITS). */
  /* In the engine, not on this thread's stack — see [le_fx_snapshot]. The
   * aliases below keep every reader below reading the same names it did when
   * these were locals. */
  le_fx_snapshot* const snap = &e->fx_snap;
  int32_t(*const fx_count)[LE_MAX_LANES] = snap->lane_count;
  int32_t(*const fx_pre_count)[LE_MAX_LANES] = snap->lane_pre_count;
  int32_t(*const fx_type)[LE_MAX_LANES][LE_FX_MAX] = snap->lane_type;
  float(*const fx_params)[LE_MAX_LANES][LE_FX_MAX][LE_FX_PARAMS] =
      snap->lane_params;
  int32_t(*const fx_enabled)[LE_MAX_LANES][LE_FX_MAX] = snap->lane_enabled;
  int(*const has_fx)[LE_MAX_LANES] = snap->lane_has;
  snapshot_lane_fx(e, tc, (1u << tc) - 1u, lane_n, fx_count, fx_pre_count, fx_type, fx_params,
                   fx_enabled, has_fx, perf_frame_base, e->fx_clock_base);
  /* "Does ANY lane of this track carry a chain?", folded once per buffer.
   * mix_tracks_frame's per-frame idle-track skip needs it (a chain must keep
   * ticking on silence — tails and LFO phase — so a track with one runs its
   * lane body every frame however silent it is), and folding it there would
   * put an 8-iteration scan back on the very path the skip exists to avoid.
   * A chain that sleeps on an EMPTY track (#1870) does not count. */
  int lane_fx_any[LE_MAX_TRACKS];
  for (int t = 0; t < tc; ++t) {
    lane_fx_any[t] = 0;
    for (int l = 0; l < lane_n[t]; ++l) {
      if (has_fx[t][l]) {
        lane_fx_any[t] = 1;
        break;
      }
    }
  }

  /* Track-stage chains (part 1b), snapshotted once per buffer like the lane
   * chains above (see snapshot_track_fx). trk_has_fx is the D-TRACKROUTE
   * topology gate: false (empty chain) keeps the per-lane routing path
   * bit-identical; true engages the per-track stereo bus. */
  int32_t* const trk_fx_count = snap->trk_count;
  int32_t* const trk_fx_pre_count = snap->trk_pre_count;
  int32_t(*const trk_fx_type)[LE_FX_MAX] = snap->trk_type;
  float(*const trk_fx_params)[LE_FX_MAX][LE_FX_PARAMS] = snap->trk_params;
  int32_t(*const trk_fx_enabled)[LE_FX_MAX] = snap->trk_enabled;
  int* const trk_has_fx = snap->trk_has;
  snapshot_track_fx(e, tc, trk_fx_count, trk_fx_pre_count, trk_fx_type,
                    trk_fx_params, trk_fx_enabled, trk_has_fx,
                    perf_frame_base);

  /* The All tracks recorded-mix chain (slice 3e), one config for every
   * destination. at_has_fx is this stage's topology gate, the track bus's
   * rule exactly: false (empty chain) leaves the tracks routing straight to
   * the outputs as before. */
  int32_t* const at_fx_type = snap->at_type;
  float(*const at_fx_params)[LE_FX_PARAMS] = snap->at_params;
  int32_t* const at_fx_enabled = snap->at_enabled;
  snap->at_pre_count = 0; /* the recorded-mix chain is wholly Post */
  snapshot_bus_fx(e, &e->all_tracks, &snap->at_count, &snap->at_pre_count,
                  at_fx_type, at_fx_params, at_fx_enabled, &snap->at_has, 0,
                  0, 0);
  const int32_t at_fx_count = snap->at_count;
  const int at_has_fx = snap->at_has;
  snapshot_all_tracks_instances(e, ch_out, at_fx_count, at_has_fx, at_fx_type);

  /* Loop-stage wet cache (part 2), snapshotted once per buffer (see
   * snapshot_lane_cache): the per-lane published-entry pointer + full key
   * verdict, NULL everywhere until a render publishes, and each live chain's
   * run (#939): a few relaxed loads per lane, the fingerprint refolded only
   * after a chain edit. */
  const le_wet_entry* cache_ent[LE_MAX_TRACKS][LE_MAX_LANES];
  snapshot_lane_cache(e, tc, lane_n, cache_ent);

  /* Each track's whole-track print (slice 3e), same shape, one entry per
   * track, NULL everywhere until a render publishes. A track whose Pre run
   * could print has its key refolded every buffer to follow the track
   * chain's run (#939); any other track costs a few relaxed loads. */
  const le_wet_entry* track_cache_ent[LE_MAX_TRACKS];
  snapshot_track_cache(e, tc, track_cache_ent);
  le_transpose_select(e, tc, lane_n, perf_frame_base);
  /* The live input through a track's chain (SEG-125): nothing unless a track
   * is set to it. */
  le_live_begin(e, tc, lane_n, track_cache_ent, perf_frame_base);

  /* Per-input live monitor chain, snapshotted once per buffer (see
   * snapshot_monitor_fx). mon_on gates the whole input (loopback exclusion +
   * enable); mute/volume/output/chain drive the single chain. */
  int mon_on[LE_MAX_MONITORED_INPUTS] = {0};
  uint32_t mon_out[LE_MAX_MONITORED_INPUTS];
  float mon_vol[LE_MAX_MONITORED_INPUTS];
  float mon_gl[LE_MAX_MONITORED_INPUTS];
  float mon_gr[LE_MAX_MONITORED_INPUTS];
  float mon_peak[LE_MAX_MONITORED_INPUTS] = {0};
  float in_peak_ch[LE_MAX_CHANNELS] = {0};
  float out_peak_ch[LE_MAX_CHANNELS] = {0};
  int mon_mut[LE_MAX_MONITORED_INPUTS];
  int32_t* const mon_fx_count = snap->mon_count;
  int32_t(*const mon_fx_type)[LE_FX_MAX] = snap->mon_type;
  float(*const mon_fx_params)[LE_FX_MAX][LE_FX_PARAMS] = snap->mon_params;
  int32_t(*const mon_fx_enabled)[LE_FX_MAX] = snap->mon_enabled;
  int* const mon_has_fx = snap->mon_has;
  snapshot_monitor_fx(e, ch_in, excluded, mon_on, mon_out, mon_vol, mon_mut,
                      mon_fx_count, mon_fx_type, mon_fx_params, mon_fx_enabled,
                      mon_has_fx, mon_gl, mon_gr, perf_frame_base);

  /* Structural output gate, read once per block (a mid-block toggle applies from
   * the next block — RT-safe, no mid-buffer artifact). Intersected into every
   * routing mask so a disabled output is never summed into, while the stored
   * lane/monitor masks stay untouched (re-enabling restores them). */
  const uint32_t out_enabled =
      atomic_load_explicit(&e->a_output_enabled_mask, memory_order_relaxed);

  /* Audition voice (#1178): dormant cost one compare per frame. */
  int audition_live = e->audition_buf != NULL;
  const int audition_ran = audition_live;
  const uint32_t audition_outputs = le_audition_outputs(out_enabled, ch_out);
  if (audition_live) e->audition_outputs = audition_outputs;

  /* Backing player settings (#1200), read once per block like the click's. */
  int backing_live = e->backing_fade.buf != NULL ||
                     (e->backing_cur.buf != NULL &&
                      e->backing_state == LE_BACKING_PLAYING);
  const int backing_ran = backing_live;
  const uint32_t backing_mask =
      atomic_load_explicit(&e->a_backing_mask, memory_order_relaxed);
  const float backing_level = load_f32(&e->a_backing_level_bits);
  const int32_t backing_end = load_i32(&e->a_backing_end_mode);
  float backing_gl, backing_gr;
  le_pan_gains(load_f32(&e->a_backing_pan_bits), &backing_gl, &backing_gr);

  /* Output buses (slice 3b), snapshotted once per buffer: each bus's chain
   * (see snapshot_bus_fx; an empty chain skips the chain call, and a bus at
   * unity, stereo, centred and unmuted passes bit-exact) and its facts. */
  const int bus_n = (ch_out + 1) / 2;
  le_obus_snap* const obus = snap->obus;
  uint32_t bus_faults = 0u; /* buses with a bad sample this block (SEG-73) */
  for (int k = 0; k < bus_n && k < LE_MAX_OUTPUT_BUSES; ++k) {
    snapshot_output_bus(e, &e->outputs[k], k, ch_out, out_enabled, &obus[k],
                        perf_frame_base);
  }
  /* Both policies tap the selected bus after its chain. Follow additionally
   * applies the bus level/mute, leaving Mono/Balance and hardware master
   * controls outside the take. Not armed: no bus taps (perf_bus is -1). */

  /* master_out_ch[0] >= 0 whenever armed (le_perf_arm refuses with no
   * enabled pair), but -1 / 2 truncates to 0 in C, which would tap bus 0 as
   * if it were the capture bus — cheap to rule out, and it keeps this in
   * step with the snapshot's own guard. */
  const int perf_bus = e->perf.armed && e->perf.master_out_ch[0] >= 0
                           ? e->perf.master_out_ch[0] / 2
                           : -1;


  const int fx_cap = e->fx_delay_frames;

  /* Block-constant mix facts (slice 3), read once here like master_gain: the
   * capture trim per input (a direct store; a mid-block change applies from
   * the next block) and the solos of EVERY track, idle ones included, since
   * one soloed track gates every other track's routing. */
  float in_trim[LE_MAX_CHANNELS];
  for (int c = 0; c < ch_in && c < LE_MAX_CHANNELS; ++c) {
    in_trim[c] = load_f32(&e->a_in_trim_bits[c]);
  }
  /* The inputs a Harmonizer asked for while the last block ran go to the
   * worker that names their chords (SEG-85). */
  if (frames > 0) {
    const uint32_t asked = atomic_exchange_explicit(&e->a_chords_asked, 0u,
                                                    memory_order_relaxed);
    for (int c = 0; c < LE_CHORD_INPUTS && asked != 0u; ++c) {
      if (!((asked >> c) & 1u) || in == NULL || c >= ch_in) continue;
      if ((excluded >> c) & 1u) continue;
      le_chords_push(e->chords, c, in + c, ch_in, in_trim[c], (int32_t)frames);
    }
  }
  int solo[LE_MAX_TRACKS];
  int any_solo = 0;
  for (int t = 0; t < tc; ++t) {
    solo[t] = load_i32(&e->tracks[t].a_solo);
    if (solo[t]) any_solo = 1;
  }

  le_live_inputs(e, tc, lane_n, mon_on, mon_mut, in != NULL, ch_in, in_trim,
                 track_cache_ent);

  /* The block's jobs (#1515): every monitor input whose chain runs this
   * callback, in input order, which is the order the second loop mixes them
   * in, so the output is the same however the jobs are shared out. */
  le_fx_par* const par = &e->fx_par;
  par->jobs = 0;
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    const int instrument = c >= LE_INSTRUMENT_SOURCE_BASE;
    if (!instrument && (in == NULL || c >= ch_in)) continue;
    if (mon_on[c] && !mon_mut[c] && mon_has_fx[c]) par->job_mon[par->jobs++] = c;
  }
  /* The heard image (#1713): which lanes hold one, and the inputs a lane
   * that may capture this block records, whose chains run here whether or
   * not they are monitored (the take records their output). A block where
   * no lane holds one picks the plain mixer and skips every step below. */
  const int heard_block = le_heard_block_begin(
      e, tc, lane_n, par, in, ch_in, excluded, mon_has_fx, mon_fx_count,
      perf_frame_base, frames);
  if (e->perf.armed) perf_log_input_runs(e, mon_on, mon_mut, perf_frame_base);
  par->in = in;
  par->ch_in = ch_in;
  par->sr = sr;
  par->fx_cap = fx_cap;
  const uint32_t click_route = click_mask & out_enabled;
  /* The monitor jobs; each block adds its tracks' (#1729). */
  const int32_t mon_jobs = par->jobs;

  /* Command-drain publications are already included above. Deferred sound,
   * grid and count-in starts can publish another image inside this block. */
  e->capture_image_dirty = 0;
  /* The frame loop, a block of up to LE_FX_BLOCK frames at a time, in three
   * steps (le_fx_par): the first loop runs everything up to the tracks' mix
   * and the transport, the jobs run the monitor chains over the block, and
   * the second loop runs everything that sums onto the outputs after the
   * tracks, in the order the one loop ran it before, so every sum into `out`
   * happens in the same order. Nothing in the second loop changes what the
   * first reads: its sources (the monitors, the click's samples, the
   * backing, the audition) and its chains (the output buses) own their
   * state, and the click's schedule, the cursors and the transport stay in
   * the first. */
  LE_PROF_MARK(LE_PROF_SETUP);
  for (uint32_t b0 = 0; b0 < frames; b0 += LE_FX_BLOCK) {
    const uint32_t b1 =
        frames - b0 > LE_FX_BLOCK ? b0 + LE_FX_BLOCK : frames;
    par->f0 = b0;
    par->n = b1 - b0;
    par->clock = e->fx_clock_base + b0;
    par->tempo0 = e->fx_tempo;
    par->tev_n = 0;
    /* The tracks' chains as jobs (#1729): the block's mixer then records
     * each track's frame for its job, and the join sums the tracks. */
    par->jobs = mon_jobs;
    /* Whether a track may read an image at a rate of its own (SEG-288). */
    const int own = load_i32(&e->a_own_images) > 0;
    le_mix_fn* const mix_other =
        le_trk_jobs_begin(e, tc, lane_n, lane_fx_any) != 0u
            ? (own ? mix_tracks_frame_own_jobs : mix_tracks_frame_jobs)
        : own         ? mix_tracks_frame_own
        : heard_block ? mix_tracks_frame_heard
                      : NULL;
#if LE_PROFILE_SECTIONS
    uint64_t prof_f0 = le_now_ns();
#endif
    for (uint32_t f = b0; f < b1; ++f) {
#if LE_PROFILE_SECTIONS
      if (f > b0) {
        const uint64_t now = le_now_ns();
        if (now - prof_f0 > le_prof_state.acc[LE_PROF_L1_MAX]) {
          le_prof_state.acc[LE_PROF_L1_MAX] = (uint32_t)(now - prof_f0);
          le_prof_state.acc[LE_PROF_L1_AT] = f - 1u;
        }
        prof_f0 = now;
      }
#endif
      const uint32_t i = f - b0;
      e->perf.tap_frame = perf_frame_base + f;
      if (le_fx_tempo_tick(e, e->fx_clock_base + f, perf_frame_base + f,
                           free_or_song)) {
        par->tev_at[par->tev_n] = (int32_t)i;
        par->tev[par->tev_n++] = e->fx_tempo;
      }
      for (int t = 0; t < tc; ++t)
        e->tracks[t].fade_sample = le_fade_tick(&e->tracks[t].fade, sr);
      par->click_sounds[i] = 0;
      par->viz[i] = LE_FX_VIZ_NONE;
      /* Input metering + sound-activated record + latency harness. When the
       * harness owns the frame it has already written `out`, so skip the
       * rest (in both loops). */
      par->owned[i] = (uint8_t)process_input_frame(
          e, in, out, f, ch_in, ch_out, tc, sr, excluded, &in_sumsq,
          &in_peak, in_peak_ch, perf_frame_base);
      if (par->owned[i]) {
        /* The FX clock still moves on to the next frame (#941). */
        atomic_store_explicit(&e->a_fx_frame, e->fx_clock_base + f + 1u,
                              memory_order_relaxed);
        continue;
      }

      /* The playhead, read before the transport advances below; also feeds
       * the viz taps. Per-frame outputs of the mix step: st[] (states, for
       * the transport) and the per-track peaks (for the track viz tap). */
      const int32_t pos = e->clock.position;
      int32_t st[LE_MAX_TRACKS];
      float frame_trk_peak[LE_MAX_TRACKS] = {0};

      /* A deferred image becomes audible at its actual start frame,
       * independent of callback size. Refresh only the affected lane recipes
       * (including channel and enable views); old printed entries must not
       * survive that source/recipe change. Grid/count-in starts after mixing
       * are seen here on the following frame, sound starts above on this
       * same frame. */
      if (e->capture_image_dirty) {
        const uint32_t dirty = e->capture_image_dirty;
        e->capture_image_dirty = 0;
        le_trk_jobs_flush(e, dirty); /* before their chains' view changes */
        snapshot_lane_fx(e, tc, dirty, lane_n, fx_count, fx_pre_count, fx_type,
                         fx_params, fx_enabled, has_fx, perf_frame_base + f,
                         e->fx_clock_base + f);
        for (int t = 0; t < tc; ++t) {
          if (!(dirty & (1u << t))) continue;
          lane_fx_any[t] = 0;
          for (int l = 0; l < lane_n[t]; ++l) {
            lane_fx_any[t] |= has_fx[t][l];
            cache_ent[t][l] = NULL;
          }
          track_cache_ent[t] = NULL;
          /* A track that may carry a live input has no print to restore from,
           * and its chain still runs this block's earlier frames (SEG-125). */
          if (e->live.tracks & (1u << t)) continue;
          /* Printed playback masks the track Pre bits in this block's view.
           * Restore them too when the image makes that print ineligible, so
           * the live fallback enters the same enable ramp as a split block. */
          snapshot_bus_fx(e, &e->tracks[t].bus, &trk_fx_count[t],
                          &trk_fx_pre_count[t], trk_fx_type[t],
                          trk_fx_params[t], trk_fx_enabled[t], &trk_has_fx[t],
                          LE_PLOG_SET_LANE_FX_PARAM, t, perf_frame_base + f);
        }
      }

      if (e->live.on) {
        le_live_frame(e, i, tc, lane_n, solo, any_solo, out_enabled, od_step,
                      perf_frame_base + f);
      }

      /* Per-lane capture + additive playback mix (see mix_tracks_frame). A
       * block with a heard image (#1713) takes the copy with it compiled in,
       * one whose track chains run as jobs (#1729) the copy that records,
       * and while a track holds an image at a rate of its own (SEG-288) the
       * copy of either that reads it (mix_other, chosen for the block). */
      if (mix_other != NULL) {
        mix_other(
            e, in, out, f, ch_in, ch_out, tc, sr, fx_cap, excluded,
            out_enabled, overdub_fb, free_or_song, od_step, od_fade_frames,
            pos, lane_n, lane_fx_any, has_fx, fx_count, fx_pre_count, fx_type,
            fx_params, fx_enabled, trk_has_fx, trk_fx_count, trk_fx_type,
            trk_fx_params, trk_fx_enabled, trk_fx_pre_count, track_cache_ent,
            at_has_fx, at_fx_count, at_fx_type, at_fx_params, at_fx_enabled,
            cache_ent, lane_sumsq, lane_peak, st, frame_trk_peak, trk_sumsq,
            trk_peak, trk_lpeak, trk_rpeak, in_trim, solo, any_solo,
            perf_frame_base);
      } else {
      mix_tracks_frame(e, in, out, f, ch_in, ch_out, tc, sr, fx_cap, excluded,
                       out_enabled, overdub_fb, free_or_song, od_step,
                       od_fade_frames, pos,
                       lane_n, lane_fx_any, has_fx, fx_count, fx_pre_count,
                       fx_type, fx_params, fx_enabled,
                       trk_has_fx, trk_fx_count, trk_fx_type, trk_fx_params,
                       trk_fx_enabled, trk_fx_pre_count, track_cache_ent,
                       at_has_fx, at_fx_count, at_fx_type,
                       at_fx_params, at_fx_enabled, cache_ent, lane_sumsq,
                       lane_peak, st,
                       frame_trk_peak, trk_sumsq, trk_peak, trk_lpeak, trk_rpeak,
                       in_trim, solo, any_solo, perf_frame_base);
      }

      /* The click's schedule and voice (its sample sums in during the
       * second loop), the loop viz cursor, the track viz taps, then the
       * transport — see the static-inline step definitions above
       * le_engine_process. The latency-calibration pulse path bypassed all
       * of this via `continue` above. Dormant click cost: the click_on
       * ternary here plus click_frame's fused compare. */
      const int click_on =
          click_mode != LE_CLICK_OFF ? le_click_gate(e, click_mode, tc, st) : 0;
      grid_beat_frame(e, pos, click_on, nominal_fpb); /* dormant-grid cost: one int compare */
      click_frame(e, i, click_on, tc, st, free_or_song, nominal_fpb, click_vol,
                  click_gl, click_gr, sr, perf_frame_base + f);
      par->viz[i] = viz_cursor_frame(e, pos);
      track_viz_tap_frame(e, tc, st, frame_trk_peak);
      /* The FX clock's one store per frame (#941): the command drain set it
       * to the block's first frame, and from here on it reads the next one,
       * so the transport resets below (a quantized record start applying a
       * capture image), the next iteration's chains and a block-end install
       * (a bounce) all see the frame they first process. */
      atomic_store_explicit(&e->a_fx_frame, e->fx_clock_base + f + 1u,
                            memory_order_relaxed);
      advance_transport_frame(e, tc, st, perf_frame_base + f, free_or_song);
    }

    /* The monitor chains over the block: on the workers and the callback,
     * or on the callback alone (le_fx_jobs_run). */
    LE_PROF_MARK(LE_PROF_LOOP1);
    if (par->jobs > 0) le_fx_jobs_run(e);
    /* The tracks onto the outputs, now that their chains have run. */
    if (e->trk_jobs_live) {
      le_trk_jobs_end(e, out, ch_out, out_enabled, trk_lpeak, trk_rpeak);
    }

    e->heard_i = -1; /* the mixer's frame loop is over (le_heard_op) */

    /* The heard images (#1713), now that the chains' output exists. */
    if (heard_block) {
      le_heard_block_end(e, par, b0, in, ch_in, in_trim, excluded, tc);
    }

    /* The output buses' chains run here, at the frame each one processes:
     * their clock and tempo follow the block as a lane's did in the first
     * loop (le_fx_time). */
    LE_PROF_MARK(LE_PROF_POSTJOBS);
    le_fx_time* const ot = &e->obus_time;
    ot->tempo = par->tempo0;
    int32_t tev = 0;
    for (uint32_t f = b0; f < b1; ++f) {
      const uint32_t i = f - b0;
      while (tev < par->tev_n && par->tev_at[tev] <= (int32_t)i) {
        ot->tempo = par->tev[tev++];
      }
      if (par->owned[i]) {
        /* The harness's frame: only its output meter, in frame order. */
        for (int c = 0; c < ch_out; ++c) {
          const float sample = out[f * ch_out + c];
          out_sumsq += sample * sample;
        }
        continue;
      }
      e->perf.tap_frame = perf_frame_base + f;
      atomic_store_explicit(&ot->a_frame, par->clock + i, memory_order_relaxed);
      float frame_out_peak = 0.0f;

      /* Per-input live monitoring (see mix_monitors_frame). */
      mix_monitors_frame(e, in, out, f, i, ch_in, ch_out, out_enabled,
                         mon_on, mon_mut, mon_has_fx, mon_vol, mon_out, mon_gl,
                         mon_gr, mon_peak);

      /* The click, THEN the output buses, then the master bus (gain +
       * limiter + output metering), then the loop-viz tap.
       *
       * The click sums in BEFORE the buses (slice 3b): a destination's
       * chain, level and mute process every source routed there, the click
       * included (accepted design), and the master gain, the limiter, the
       * output metering and the loop viz all see it, where before slice 3b
       * none of them did. click_mask & out_enabled: a structurally disabled
       * output never carries click energy, like every other source's
       * fan-out. */
      if (par->click_sounds[i] && click_route != 0u) {
        le_fx_route_frame(out + (size_t)f * (size_t)ch_out, ch_out,
                          click_route, par->click_l[i], par->click_r[i]);
      }
      /* The backing (#1200) sums in at the same point, for the same reasons;
       * dormant cost while nothing sounds: this one compare. */
      if (backing_live) {
        backing_frame(e, out, f, ch_out, backing_mask & out_enabled,
                      backing_level, backing_gl, backing_gr, backing_end);
        backing_live = e->backing_fade.buf != NULL ||
                       (e->backing_cur.buf != NULL &&
                        e->backing_state == LE_BACKING_PLAYING);
      }
      /* Output buses (slice 3b): chain, the pre-level capture tap, level,
       * Mono, balance, mute, per pair, over everything summed above. */
      for (int k = 0; k < bus_n && k < LE_MAX_OUTPUT_BUSES; ++k) {
        const int tap_here = k == perf_bus;
        if (!obus[k].active && !tap_here) {
          output_bus_guard_plain(out, f, ch_out, k, &bus_faults);
          continue;
        }
        output_bus_frame(e, out, f, ch_out, sr, fx_cap, k, &obus[k], tap_here,
                         &bus_faults);
      }
      /* The audition (#1178) joins here, past every bus and its capture tap:
       * no destination level, mute or chain, no performance capture; the
       * master gain and the limiter below still shape it. */
      if (audition_live) {
        audition_frame(e, out, f, ch_out, audition_outputs);
        audition_live = e->audition_buf != NULL;
      }
      master_bus_frame(e, out, f, ch_out, master_gain, limiter_on,
                       limiter_ceiling, lim_hold, lim_attack, lim_release,
                       &out_sumsq, &frame_out_peak, out_peak_ch);
      if (frame_out_peak > out_peak) out_peak = frame_out_peak;
      viz_tap_frame(e, par->viz[i], frame_out_peak);
    }
    while (tev < par->tev_n) ot->tempo = par->tev[tev++];
    LE_PROF_MARK(LE_PROF_LOOP2);
    atomic_store_explicit(&ot->a_frame, par->clock + par->n,
                          memory_order_relaxed);
  }

  for (int k = 0; k < bus_n && k < LE_MAX_OUTPUT_BUSES; ++k) {
    output_bus_guard_end(&e->outputs[k], (bus_faults >> k) & 1u, sr,
                         fx_cap, frames);
  }

  if (backing_ran) {
    le_backing_publish(e);
    /* The DAW package says when the master holds backing audio the stems
     * cannot (#1200 L8): count the blocks it reached the captured pair. */
    if (perf_bus >= 0 &&
        (backing_mask & out_enabled & (3u << (2 * perf_bus))) != 0u) {
      atomic_fetch_add_explicit(&e->a_perf_backing_blocks, 1u,
                                memory_order_relaxed);
    }
  }
  if (audition_ran) le_audition_publish(e);

  /* Input RMS is normalised by the active (non-loopback) channel count only. */
  const uint32_t total_in = frames * (uint32_t)active_in;
  const uint32_t total_out = frames * (uint32_t)ch_out;
  store_f32(&e->a_in_rms_bits,
            total_in ? sqrtf(in_sumsq / (float)total_in) : 0.0f);
  /* The meters (SEG-114): each block peak held against the meter's fall, so
   * a poll between blocks sees the loudest recent peak and a falling level
   * moves smoothly (le_meter_publish). */
  const float meter_fall = le_meter_fall_gain(frames, sr);
  le_meter_publish(&e->a_in_peak_bits, in_peak, meter_fall);
  /* Per-channel meters (slice 3): the channels the device has; configure
   * zeroed every entry, so nothing stale survives a smaller device. */
  for (int c = 0; c < ch_in && c < LE_MAX_CHANNELS; ++c) {
    le_meter_publish(&e->a_in_peak_ch_bits[c], in_peak_ch[c], meter_fall);
    le_meter_publish(&e->monitors[c].a_peak_bits, mon_peak[c], meter_fall);
  }
  for (int c = LE_INSTRUMENT_SOURCE_BASE; c < LE_MAX_SOURCES; ++c) {
    le_meter_publish(&e->monitors[c].a_peak_bits, mon_peak[c], meter_fall);
  }
  for (int c = 0; c < ch_out && c < LE_MAX_CHANNELS; ++c) {
    le_meter_publish(&e->a_out_peak_ch_bits[c], out_peak_ch[c], meter_fall);
  }
  store_f32(&e->a_out_rms_bits,
            total_out ? sqrtf(out_sumsq / (float)total_out) : 0.0f);
  le_meter_publish(&e->a_out_peak_bits, out_peak, meter_fall);
  tuner_tap_block(e, in, frames, ch_in, sr);
  for (int t = 0; t < tc; ++t) {
    /* Lane buffers are mono: one loop sample accumulated per frame. The shared
     * write head publishes the same growing length onto every active lane. */
    const int32_t tstate = load_i32(&e->tracks[t].a_state);
    const int recording = tstate == LE_TRACK_RECORDING;
    /* #595: an overdub writes the lanes too (backup-on-write + layer sum). */
    const int capturing = recording || tstate == LE_TRACK_OVERDUBBING;
    const int32_t rp = e->tracks[t].record_pos;
    for (int l = 0; l < lane_n[t]; ++l) {
      le_lane* ln = &e->tracks[t].lanes[l];
      store_f32(&ln->a_rms_bits,
                frames ? sqrtf(lane_sumsq[t][l] / (float)frames) : 0.0f);
      store_f32(&ln->a_peak_bits, lane_peak[t][l]);
      if (recording) store_i32(&ln->a_len, rp > 0 ? rp : 0);
      /* #595: latch "this lane captured audio it could still give back" on
       * exactly the WRITING lanes — the in-range-source predicate mirrors the
       * per-frame capture in mix_tracks_frame (an out-of-range or unrouted
       * lane writes nothing and must not read recoverable: a_len alone can't
       * tell, the shared write head grows it on every active lane). Reads the
       * same a_input_channel that loop read this block — commands drain
       * before the frame loop, so the value cannot have moved. Once per
       * block, store-once (the load guard keeps the steady state read-only).
       * Cleared only on the control thread (history death / lane reset). */
      if (capturing && !load_i32(&ln->a_recoverable)) {
        const int32_t ic = load_i32(&ln->a_input_channel);
        if ((ic >= 0 && ic < ch_in) || le_source_is_instrument(ic)) {
          store_i32(&ln->a_recoverable, 1);
        }
      }
    }
    store_f32(&e->tracks[t].a_trk_rms_bits,
              frames ? sqrtf(trk_sumsq[t] / (float)frames) : 0.0f);
    le_meter_publish(&e->tracks[t].a_trk_peak_bits, trk_peak[t], meter_fall);
    if (!e->tracks[t].pending_record &&
        !(e->launch_action[t] != 0)) {
      e->tracks[t].pending_image.revision = 0;
      e->tracks[t].pending_capture_shadow = 0;
    }
    le_meter_publish(&e->tracks[t].a_trk_peak_l_bits, trk_lpeak[t],
                     meter_fall);
    le_meter_publish(&e->tracks[t].a_trk_peak_r_bits, trk_rpeak[t],
                     meter_fall);
    /* The track's own playhead: the write head while its take is still being
     * defined (no length to play against yet), the mixer's read index
     * otherwise — see le_track_snapshot.position_frames. */
    if (e->trk_clock_len[t] > 0) {
      store_i32(&e->a_clock_at[t], e->trk_clock_base[t] + e->trk_clock_pos[t]);
      store_i32(&e->a_clock_seg[t], e->trk_clock_len[t]);
    }
    store_i32(&e->tracks[t].a_play_pos,
              tstate == LE_TRACK_EMPTY ? 0
              : recording              ? rp
                                       : e->trk_play_pos[t]);
    /* The take in flight (#1936), by the rules advance_transport_frame ends
     * it by: a defining take counts from 0 toward its armed preset; a take
     * over a master counts from its own start toward a fixed multiple. */
    {
      int32_t captured = 0;
      int32_t target = 0;
      if (recording) {
        const le_track* tr = &e->tracks[t];
        if (e->clock.length == 0) {
          captured = rp;
          target = tr->length_preset_target_frames;
        } else {
          captured = rp - tr->record_start;
          const int32_t eff = le_effective_multiple(e);
          if (eff >= 1) {
            target = eff * e->clock.length;
          } else if (captured <= e->clock.length &&
                     le_is_reestablishing_primary(e, t)) {
            target = e->clock.length;
          }
        }
        if (captured < 0) captured = 0;
      }
      store_i32(&e->tracks[t].a_capture_frames, captured);
      store_i32(&e->tracks[t].a_capture_target, target);
      if (recording) {
        /* The block's loudest captured input: what the lanes wrote, each
         * input times its trim (the take's waveform, #1936). */
        float peak = 0.0f;
        for (int l = 0; l < lane_n[t]; ++l) {
          const int32_t ic = load_i32(&e->tracks[t].lanes[l].a_input_channel);
          if (ic < 0 || ic >= ch_in || ic >= LE_MAX_CHANNELS) continue;
          const float p = in_peak_ch[ic] * in_trim[ic];
          if (p > peak) peak = p;
        }
        le_capture_viz_tap(
            e, t, captured, target, e->clock.length,
            e->tracks[t].record_start - load_i32(&e->a_record_offset), peak);
      } else if (e->cap_viz_on[t]) {
        /* Left RECORDING by a path that neither settled nor reset the
         * shape: stop drawing it. */
        e->cap_viz_on[t] = 0;
        store_i32(&e->a_cap_viz_filled[t], 0);
      }
      /* #1936: a free first take's input, mono, for the beat analysis. */
      if (recording && e->clock.length == 0 && !e->ana_on &&
          le_analysis_wanted(e, t)) {
        le_analysis_begin(e->analysis);
        e->ana_on = 1;
        e->ana_track = t;
        store_i32(&e->a_ana_track, t);
      }
      if (e->ana_on && e->ana_track == t) {
        if (!recording) {
          le_analysis_abort(e->analysis); /* cleared or voided mid-take */
          e->ana_on = 0;
          store_i32(&e->a_ana_track, -1);
        } else if (in != NULL) {
          float mono[128];
          for (uint32_t f0 = 0; f0 < frames; f0 += 128) {
            const uint32_t n = frames - f0 < 128 ? frames - f0 : 128;
            for (uint32_t f = 0; f < n; ++f) {
              float sum = 0.0f;
              int used = 0;
              for (int l = 0; l < lane_n[t]; ++l) {
                const int32_t ic =
                    load_i32(&e->tracks[t].lanes[l].a_input_channel);
                if (ic < 0 || ic >= ch_in || ic >= LE_MAX_CHANNELS) continue;
                sum += in[(f0 + f) * ch_in + ic] * in_trim[ic];
                ++used;
              }
              mono[f] = used > 0 ? sum / (float)used : 0.0f;
            }
            le_analysis_push(e->analysis, mono, (int32_t)n);
          }
        }
      }
    }
    store_i32(&e->tracks[t].a_anchor,
              tstate == LE_TRACK_EMPTY ? 0 : le_track_anchor(&e->tracks[t]));
    if (e->tracks[t].bounce_parked != NULL) {
      le_bounce_park_tick(e, &e->tracks[t], trk_lpeak[t], trk_rpeak[t],
                          frames, perf_frame_base + frames);
    }
  }
  LE_PROF_MARK(LE_PROF_METERS);
  /* #1936: a closed free take's bar count, once the analysis answers. The
   * loop must still be that take's, at its derived tempo, never retimed;
   * past a second the derived bars stand. */
  if (e->ana_wait) {
    int32_t bars = 0;
    if (le_analysis_result(e->analysis, &bars)) {
      if (bars > 0 && e->clock.length == e->ana_wait_len &&
          load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_DERIVED &&
          e->retime_len == 0 && e->clock_source < 0 &&
          load_i32(&e->a_loop_bars) != bars) {
        (void)le_grid_reinterpret_bars(e, bars);
      }
      le_analysis_settle(e);
    } else {
      e->ana_wait_frames += (int32_t)frames;
      if (e->ana_wait_frames >= e->sample_rate) le_analysis_settle(e);
    }
  }
  store_i32(&e->a_master_pos, e->clock.position);
  le_song_publish(e);
  le_waits_publish(e, frames);
  atomic_fetch_add_explicit(&e->a_frames, (uint64_t)frames,
                            memory_order_relaxed);
  /* Tap-tempo frame clock, advanced once per block (taps arrive via the ring,
   * which drains before the frame loop, so block granularity IS the command's
   * real timing resolution — no per-frame work on the hot path). */
  e->frame_clock += (uint64_t)frames;
  /* Elapsed-frames-since-arm, batched once per block like a_frames above
   * (armed is fixed for the whole call — commands drain before the frame
   * loop starts) rather than a per-frame atomic add. Counts every frame this
   * call processed, including ones the latency harness diverted, so it reads
   * as wall-clock frames since arm, not samples the master tap actually
   * captured. */
  /* RELEASE, not relaxed (#710): this add is the drain thread's "the rings
   * already hold this many frames" signal, and the whole silence-fill
   * decision rests on it. Every capture tap earlier in this call published
   * its frames with a RELEASE store on the ring's tail — but release is
   * one-way. It orders the sample writes before that tail store; it does
   * NOT stop a later relaxed store from becoming visible first. A relaxed
   * fetch_add here could therefore be observed by the drain BEFORE the tail
   * stores it is meant to vouch for, on any weakly-ordered machine (the Pi 5
   * console, Apple Silicon) — the drain would read a frame count the rings
   * cannot yet show it and pad silence over audio that is genuinely there.
   * Releasing here makes the drain's ACQUIRE load of a_perf_frames
   * synchronize-with this add, so everything sequenced before it — every
   * tail store — is visible to the pops that follow. */
  if (e->perf.armed) {
    perf_tap_raw_block(e, frames);
    atomic_fetch_add_explicit(&e->a_perf_frames, (uint64_t)frames,
                              memory_order_release);
  }

  if (e->clock_send.armed && frames > 0) {
    le_clock_send_end(e, frames, !le_transport_held(e));
  }
  for (int t = 0; t < e->track_count; ++t) {
    le_track* tr = &e->tracks[t];
    const int state = load_i32(&tr->a_state);
    const int readable =
        (state == LE_TRACK_PLAYING || state == LE_TRACK_STOPPED) &&
        !tr->pending_record && !tr->seam_capture && !tr->xfade_capture &&
        tr->od_gain == 0.0f && !load_i32(&tr->a_layer_in_flight) &&
        !(e->launch_action[t] != 0);
    atomic_store_explicit(&tr->a_pending_image_revision, tr->pending_image.revision, memory_order_release);
    atomic_store_explicit(&tr->a_cache_source_readable, readable,
                           memory_order_release);
    atomic_store_explicit(&tr->a_image_writing,
                          tr->seam_capture || tr->xfade_capture ||
                              tr->od_gain != 0.0f,
                          memory_order_release);
    le_dub_park(e, t);
  }
  /* Session capture waits on publication, not a ring that becomes empty
   * before its last command is applied. Release covers every snapshot store
   * above; the control-side query acquires it before reading that snapshot. */
  if (e->record_timing_publish_pending) {
    atomic_store_explicit(&e->a_record_timing_revision,
                          e->record_timing_publish_revision, memory_order_seq_cst);
    e->record_timing_publish_pending = 0;
  }
  if (e->click_mode_publish_pending) {
    atomic_store_explicit(&e->a_click_mode_revision,
                          e->click_mode_publish_revision, memory_order_relaxed);
    e->click_mode_publish_pending = 0;
  }
  if (e->record_start_publish_pending) {
    atomic_store_explicit(&e->a_record_start_revision,
                          e->record_start_publish_revision, memory_order_relaxed);
    e->record_start_publish_pending = 0;
  }
  for (int t = 0; t < tc; ++t) le_fade_publish(e, &e->tracks[t]);
  atomic_store_explicit(&e->a_commands_published, e->commands_applied,
                         memory_order_release);
  /* No pool slot is read past here (SEG-300). */
  atomic_store_explicit(&e->a_block_ticket_done, block_ticket,
                        memory_order_release);
#ifdef LE_NATIVE_TESTS
  if (le_test_heard_check) le_test_heard_check(e);
#endif
}
#endif /* LE_MIX_HEARD_TU */
