/*
 * engine_clock_send.h - MIDI clock out (#1228 Part 6; plan D6, D7).
 *
 * The audio thread publishes where the music is (le_clock_send_begin/_end);
 * one scheduler thread per engine works out from that when each output is due
 * its next byte and is the only writer of every attached output. Under an
 * external source it passes the source's own messages on instead. See
 * midi/le_clock_send.h for the timing rules.
 */
#ifndef SEGNO_ENGINE_CLOCK_SEND_GLUE_H
#define SEGNO_ENGINE_CLOCK_SEND_GLUE_H

#include <stdint.h>

#include "engine_core.h" /* le_engine, load_i32 */

/* The scheduler's SCHED_FIFO priority: the MIDI capture threads', below the
 * audio callback's 80. */
#define LE_CLOCK_SEND_PRIO 70

/* A correction of the tick count larger than this (a sixteenth note) starts a
 * new count, with a Stop and a Start, rather than sending or holding back
 * that many ticks. */
#define LE_CLOCK_SEND_JUMP_TICKS 6.0

/* ---- control thread ---- */

void le_clock_send_create(le_engine* e);
/* No callback runs: the clock stops, the next block starts it afresh. */
void le_clock_send_reset(le_engine* e);
/* Takes every output off and ends the thread. */
void le_clock_send_destroy(le_engine* e);
/* The device an input port is about to be bound to. */
void le_clock_send_input_device(le_engine* e, int32_t port,
                                const char* device);

/* ---- audio thread ---- */

/* Whether this block has anything to do for clock send. */
static inline int le_clock_send_wanted(le_engine* e) {
  return load_i32(&e->clock_send.a_on) | e->clock_send.armed;
}

/* The block's start, at `now_ns`. */
void le_clock_send_begin(le_engine* e, uint64_t now_ns);
/* Its end, once the transport has moved `frames`: publishes the clock.
 * `running`: a track records, overdubs or plays. */
void le_clock_send_end(le_engine* e, uint32_t frames, int running);
/* The clock source changed. */
void le_clock_send_source(le_engine* e);

/* ---- scheduler ---- */

/* Sends everything due and returns when to look again (UINT64_MAX: when woken).
 * The thread's whole body; a test with a clock of its own calls it instead. */
uint64_t le_clock_send_pass(le_engine* e);

#endif /* SEGNO_ENGINE_CLOCK_SEND_GLUE_H */
