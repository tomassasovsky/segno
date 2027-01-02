/*
 * engine_workers.h — effects on more than one core (#1515).
 *
 * The worker pool that runs a block's monitor chains beside the audio
 * callback, and the jobs themselves. le_engine_process calls le_fx_jobs_run
 * once per block of its frame loop (le_fx_par in engine_private.h has the
 * block's shape); the control thread starts and stops the pool. Not part of
 * the FFI surface; the public calls are le_engine_set_fx_workers and
 * le_engine_get_fx_workers_telemetry (segno_engine_api.h).
 */
#ifndef SEGNO_ENGINE_WORKERS_H
#define SEGNO_ENGINE_WORKERS_H

#include "engine_private.h"

/* The workers' SCHED_FIFO priority where the callback runs real-time: one
 * below the callback (80), above the ALSA MIDI thread (70) and the threaded
 * IRQs (50), below the sound card's IRQ thread (90). */
#define LE_FX_WORKER_PRIO 79

/* Each worker's stack, faulted in and locked as the worker starts: the
 * chains' deepest frames (the octaver's FFT scratch) are a few tens of
 * kilobytes. */
#define LE_FX_WORKER_STACK_BYTES ((size_t)512 << 10)

/* One round: job(arg, k) for each k under `jobs`. With workers, releases
 * them, claims them in order alongside the workers and waits until every one
 * is done; without, or with one job, runs them in order. A callback may run
 * several rounds one after another. `tm` counts them. Audio thread only; no
 * allocation, no lock. */
void le_jobs_run(le_engine* e, le_job_fn job, void* arg, uint32_t jobs,
                 le_fx_round_tm* tm);

/* Runs the block's jobs (le_fx_par) as a round. */
void le_fx_jobs_run(le_engine* e);

/* ---- Track chains as jobs (#1729), engine_mix_jobs.c ----
 *
 * le_trk_jobs_begin decides at a block's start whether its track chains run
 * as jobs: only with workers running and two jobs at least, counting the
 * monitor jobs already queued, or with a track that may carry a live input
 * (SEG-125), whose job goes last. If so it queues a job per track with a chain
 * (le_engine.trk_job_t, after the le_engine.trk_job_mon_n monitor jobs of
 * le_fx_par), points every track chain's clock and
 * tempo at its job's (le_trk_job.time) and the All tracks chains' at
 * le_engine.at_time, and returns the tracks queued; le_engine.trk_jobs_live
 * is then nonzero until le_trk_jobs_end, and le_engine_process mixes the
 * block with mix_tracks_frame_jobs, or with mix_tracks_frame_own_jobs while a
 * track holds an image at a rate of its own (SEG-288). le_trk_job_run runs
 * track [t]'s job over the block's frames up to [upto] (on a worker or the
 * callback).
 * le_trk_jobs_flush runs the jobs of [tracks] up to the frame the mixer is
 * at, on the callback, before it changes what they read; a no-op outside
 * such a block. A track that may carry a live input (le_live.tracks) runs
 * only its lanes there: its own chain needs the inputs' chains, which have
 * not run, and nothing changes what that chain reads inside a block (it has
 * no print, and its tail clear is a flag of the frame). le_trk_jobs_end, after the join, runs whatever is left,
 * sums every track onto [out] in the mixer's order, runs the All tracks
 * stage and points the chains back at the engine's clock. Audio thread
 * only; no allocation, no lock. */
uint32_t le_trk_jobs_begin(le_engine* e, int tc, const int32_t* lane_n,
                           const int* lane_fx_any);
#ifdef LE_NATIVE_TESTS
/* Native tests only: every block with a track chain runs its track chains as
 * jobs, with no workers too (the callback runs them, in job order), so the
 * whole suite exercises the records, the jobs and the join against its own
 * expectations (a local tool: run with SEGNO_TRK_JOBS_FORCE=1). */
extern int le_test_trk_jobs_force;
#endif
void le_trk_job_run(le_engine* e, int t, uint32_t upto);
/* Runs track [t]'s lane chains over the whole block, ahead of
 * le_trk_job_run: what a live track's job can do before the chains of the
 * inputs it carries have run (SEG-125). */
void le_trk_job_lanes(le_engine* e, int t);
void le_trk_jobs_flush(le_engine* e, uint32_t tracks);
/* The same for lane [l] of track [t]'s chain alone, ahead of its job: what
 * a heard lane's crossfade or a lane print needs, frame after frame, while
 * the track's other chains stay on the job. */
void le_trk_lane_flush(le_engine* e, int t, int l);
void le_trk_jobs_end(le_engine* e, float* out, int ch_out,
                     uint32_t out_enabled, float* trk_lpeak,
                     float* trk_rpeak);

/* Starts the requested workers (le_engine_set_fx_workers) unless they run
 * already. Control thread, while no callback runs. */
void le_fx_pool_start(le_engine* e);

/* Stops and joins every worker. Control thread, while no callback runs. */
void le_fx_pool_stop(le_engine* e);

#endif /* SEGNO_ENGINE_WORKERS_H */
