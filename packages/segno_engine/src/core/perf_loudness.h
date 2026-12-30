/*
 * perf_loudness.h — writes the listening copy of a recording: the main
 * recording at the loudness of released music (SEG-350, loudness.h).
 *
 * A performance records its main output as it is played, far quieter than
 * other music and now and then over full scale. The copy is what a person
 * hears and passes on; the recording itself is never changed.
 *
 * Everything runs on one worker thread of its own, from the files of a
 * finished recording: it takes no lock, and touches nothing of the engine or
 * the audio callback. Memory is a few blocks, whatever the length.
 *
 * le_perf_loudness_begin/poll/cancel are the public API, declared in
 * segno_engine_api.h.
 */
#ifndef SEGNO_PERF_LOUDNESS_H
#define SEGNO_PERF_LOUDNESS_H

typedef struct le_engine le_engine;

/* The work in hand, owned by engine->perf_loudness (engine_private.h). */
typedef struct le_perf_loudness le_perf_loudness;

/* Stops the work and waits for its thread. For le_engine_destroy. */
void le_perf_loudness_shutdown(le_engine* engine);

#endif /* SEGNO_PERF_LOUDNESS_H */
