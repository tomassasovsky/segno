/*
 * engine_mix_own_jobs.c — the mixer that reads images at a rate of their own,
 * its track chains as jobs (SEG-288, engine_own_rate.h).
 *
 * engine_mix_jobs.c's copy (#1729) with the reads of engine_mix_own.c, named
 * mix_tracks_frame_own_jobs: what le_engine_process calls for a block while a
 * track holds such an image and the track chains run on the effects workers.
 * The jobs themselves are engine_mix_jobs.c's, and this copy defines none of
 * engine_process.c's external functions either.
 */
#define LE_MIX_HEARD_TU 1
#define LE_MIX_JOBS_TU 1
#define LE_MIX_OWN_TU 1

#if defined(__clang__)
#pragma clang diagnostic ignored "-Wunused-function"
#elif defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wunused-function"
#endif

#include "engine_process.c"
