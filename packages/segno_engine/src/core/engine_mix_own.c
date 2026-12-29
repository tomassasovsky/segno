/*
 * engine_mix_own.c — the mixer that reads images at a rate of their own
 * (SEG-288, engine_own_rate.h).
 *
 * engine_process.c holds one mixer body. This translation unit compiles it a
 * fourth time, with LE_MIX_HEARD_TU and LE_MIX_OWN_TU defined: the heard
 * image's code (#1713) and the reads through the filter, named
 * mix_tracks_frame_own, the copy le_engine_process calls for a block while a
 * track holds such an image. The plain, heard and jobs copies have none of
 * those reads, so a session recorded at the device's rate is mixed by the code
 * that mixed it before. This copy defines none of engine_process.c's external
 * functions.
 */
#define LE_MIX_HEARD_TU 1
#define LE_MIX_OWN_TU 1

#if defined(__clang__)
#pragma clang diagnostic ignored "-Wunused-function"
#elif defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wunused-function"
#endif

#include "engine_process.c"
