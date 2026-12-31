/*
 * perf_render.h — the offline performance-recording renderer (parts 7-8 of
 * the DAW-export stack): reconstructs, from a FINALIZED capture directory
 * (part 6), full-length per-lane dry stems (`stems/dry/track<channel>-
 * lane<lane>.wav`, part 7, #1824), per-lane wet stems with the logged FX
 * chain and mix applied (`stems/wet/track<channel>-lane<lane>.wav`, part 8),
 * their index (`stems/stems.json`), and a reconstructed master bus
 * (`stems/wet/master.wav`, part 8: the lanes' routed sum + the captured
 * output's stages) that is this feature's golden-parity guardrail against
 * the live-captured master. A take armed before capture destinations
 * (#1853) gets no master (#1855): it was captured after the master gain
 * and limiter, with lane routes it did not record.
 *
 * Reads exclusively from the capture directory — `performance.json`
 * (sample rate, channel layout, arm/disarm snapshots including the master
 * gain/limiter and per-lane FX chain state, retired-layer manifest),
 * `events.log` (docs/formats/performance-event-log-format.md), `loops/
 * track<t>-lane<l>.wav` (settled lane exports, part 6), and `layer-<channel>-
 * <frame>-<slot>.pcm` (retired overdub layers, part 5) — never the live
 * engine. This is what lets a render run concurrently with live looping and
 * makes a crash-salvage render free (umbrella D-RENDER).
 *
 * Lifecycle sibling of `perf_drain.c` (a dedicated background thread, plain
 * C, no SDK dependency) and of the plugin-scan thread's begin/poll/cancel
 * shape (`host/plugin_scan.cpp`) — mirrored here as scalar out-params rather
 * than a struct pointer, matching `le_plugin_scan_poll`/`_get`'s own
 * convention, so the Dart FFI surface stays consistent across both features.
 *
 * ONE render at a time, per engine (matches D-RENDER's "no render queue" —
 * arm is refused while rendering, a policy enforced by the Dart-side
 * repository, not by this module, since this module has no live-engine
 * dependency to check against).
 */
#ifndef SEGNO_PERF_RENDER_H
#define SEGNO_PERF_RENDER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct le_engine le_engine; /* opaque; full definition in engine_private.h */

/* Opaque render-session handle, one per active render. Owned by
 * `engine->perf_render` (engine_private.h), the same per-engine ownership
 * model as `engine->perf.drain`. */
typedef struct le_perf_render le_perf_render;

/* Stops the remake in hand (le_perf_remake_begin, engine->perf_remake) and
 * waits for its thread. For le_engine_destroy. */
void le_perf_remake_shutdown(le_engine* engine);

/* le_perf_render_begin/poll/track_status/cancel are the public API for this
 * module (declared with LE_EXPORT in segno_engine_api.h, the single source
 * of truth for the FFI surface — redeclaring them here without LE_EXPORT
 * causes an MSVC linkage-mismatch error, C2375, in any TU that includes both
 * headers). Callers of this module should include segno_engine_api.h. */

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_PERF_RENDER_H */
