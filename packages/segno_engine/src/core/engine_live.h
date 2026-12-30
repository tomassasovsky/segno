/*
 * engine_live.h — the live input through a track's chain (SEG-125).
 *
 * A track set to le_engine_set_track_monitor_through lets the player hear the
 * inputs it records through its own effects: the input's chain runs as it
 * always does, and its output joins the track's stereo pair ahead of the
 * track chain, at the levels the take plays back at (the capture trim, the
 * lane's level and pan). For that time the input leaves its ordinary path.
 * The state is le_live (engine_private.h); the mixer that records the track
 * chains as jobs (engine_mix_jobs.c, engine_mix_own_jobs.c) is the only one
 * that carries a live signal, so a block with one always takes it, with or
 * without workers.
 *
 * Audio thread only, except where noted; no allocation, no lock.
 */
#ifndef SEGNO_ENGINE_LIVE_H
#define SEGNO_ENGINE_LIVE_H

#include <stdatomic.h>
#include <stdint.h>

#include "engine_private.h"

/* Defaults, at (re)configure: every track Off, no armed track, no input on
 * While recording. Control thread, while no callback runs. */
void le_live_reset(le_engine* e);

/* A performance capture arms (audio thread): its log starts with no track
 * heard through, and the first frame logs one that is. */
void le_live_perf_armed(le_engine* e);

/* The callback's start, once the track chains and prints are snapshotted and
 * before the monitors are: which tracks may carry a live signal in this
 * callback, and which inputs on While recording the engine opens itself
 * (le_live_monitor_on). A track that lost its live signal while its Pre run
 * may still ring keeps off its print ([track_ent]). [frame] is the
 * callback's first capture frame, for the log. */
void le_live_begin(le_engine* e, int tc, const int32_t* lane_n,
                   const le_wet_entry* track_ent[], uint64_t frame);

/* Whether input [c] is monitored this callback: [enabled], the player's own
 * setting, unless the input is on While recording and a track set to be heard
 * through records it. The engine then opens it (le_live_begin). */
static inline int le_live_monitor_on(const le_engine* e, int c, int enabled) {
  const uint64_t bit = UINT64_C(1) << c;
  if (!(e->live.governed & bit)) return enabled;
  return (e->live.may_open & bit) != 0u;
}

/* After the monitors' snapshot: the inputs that sound this callback, and the
 * tracks whose print has to go because a live signal may join them. */
void le_live_inputs(le_engine* e, int tc, const int32_t* lane_n,
                    const int* mon_on, const int* mon_mut, int has_in,
                    int ch_in, const float* in_trim,
                    const le_wet_entry* track_ent[]);

/* One frame, before the mixer: picks the live track and moves every gain a
 * step. Logs a change of it at capture frame [frame] (LE_PLOG_LIVE_TRACK).
 * Called only while le_live.on. */
void le_live_frame(le_engine* e, uint32_t i, int tc, const int32_t* lane_n,
                   const int* solo, int any_solo, uint32_t out_enabled,
                   float step, uint64_t frame);

#endif /* SEGNO_ENGINE_LIVE_H */
