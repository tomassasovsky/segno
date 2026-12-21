/* engine_chords.h: the chords the Harmonizer's Auto mode sings on (SEG-85),
 * heard in the first four device inputs or read from the MIDI notes that are
 * held (engine_fx_lx_chord.h).
 *
 * A Harmonizer in Auto asks for its source on every frame it runs
 * (le_chords_ask). While an input is asked for, the audio thread copies it,
 * after its trim and before any effect, into a lock-free ring; a worker
 * brings it to 48 kHz and names its chord. MIDI's is named on the audio
 * thread from every message in order, once the block's are in
 * (le_chords_now), whether or not it is asked for, so notes held before a
 * Harmonizer turns to MIDI count.
 *
 * Every chain reads the chords of all the sources from its musical time
 * (le_fx_tempo::chords), packed LE_CHORD_BITS a source, and a capture logs
 * them (LE_PLOG_FX_CHORDS), so a render sings on the chords live did.
 *
 * Threads: create and destroy on the control thread; the rest on the audio
 * thread (wait-free, no allocation), except le_chords_ask, which any chain
 * may call from an effects worker. */
#ifndef SEGNO_ENGINE_CHORDS_H
#define SEGNO_ENGINE_CHORDS_H

#include <math.h>
#include <stdatomic.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The sources, in the Auto Source setting's order. */
#define LE_CHORD_INPUTS 4
#define LE_CHORD_MIDI LE_CHORD_INPUTS
#define LE_CHORD_SOURCES (LE_CHORD_INPUTS + 1)
/* A chord is below 36: 3 x root (0 = A) + 0 major, 1 minor, 2 suspended. */
#define LE_CHORD_BITS 6

static inline int32_t le_chord_of(uint32_t chords, int source) {
  return (int32_t)((chords >> (LE_CHORD_BITS * source)) &
                   ((1u << LE_CHORD_BITS) - 1u));
}

/* Asks for [source] until the next block starts. */
static inline void le_chords_ask(_Atomic uint32_t* asked, int source) {
  const uint32_t bit = 1u << source;
  if (!(atomic_load_explicit(asked, memory_order_relaxed) & bit)) {
    atomic_fetch_or_explicit(asked, bit, memory_order_relaxed);
  }
}

/* A sample the detector can take: silence for one that is no number, and
 * never past +-8. */
static inline float le_chords_sample(float x) {
  if (!isfinite(x)) return 0.0f;
  return x > 8.0f ? 8.0f : x < -8.0f ? -8.0f : x;
}

typedef struct le_chords le_chords;

/* On A major with no notes held, so a configure (a new sample rate or longest
 * loop) starts the chords over. NULL when it cannot be made: they then stay
 * there. */
le_chords* le_chords_create(int32_t sample_rate);
void le_chords_destroy(le_chords* c);

/* [n] more samples of input [source]: every [stride]th float from [in],
 * times [trim]. A full ring drops them. */
void le_chords_push(le_chords* c, int source, const float* in, int32_t stride,
                    float trim, int32_t n);

/* One message from MIDI port [port], on any channel: a Note On or Off, or
 * CC 123 (All Notes Off). Anything else changes nothing, the sustain pedal
 * included. Channels are not told apart: a note held on two channels of one
 * port is let go by either. */
void le_chords_midi(le_chords* c, int32_t port, uint8_t status, uint8_t data1,
                    uint8_t data2);
/* [port] went away or lost messages: the notes it held are over. The chord
 * stays, as when they are let go. */
void le_chords_midi_gone(le_chords* c, int32_t port);

/* The chords now, packed: MIDI's is named here, from every message since the
 * last call, in order. */
uint32_t le_chords_now(le_chords* c);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_CHORDS_H */
