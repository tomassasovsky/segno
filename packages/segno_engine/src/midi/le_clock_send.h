/*
 * le_clock_send.h - when each MIDI output gets its clock (#1228 Part 6, D7).
 *
 * Pure value logic, no atomics, no allocation, no I/O: the MIDI-out scheduler
 * (core/engine_clock_send.c) and the unit tests drive the same function with
 * the same inputs.
 *
 * The audio thread publishes one line per block (le_clock_anchor): which
 * clock tick the music is on, when that is heard, and how long a tick lasts.
 * Every output has its own place on that line (le_clock_out): its offset and
 * the next tick it has not sent. Nothing is queued ahead, so a tempo change
 * moves every tick that has not gone out yet.
 *
 * Tick 0 is the downbeat (MIDI 1.0: the first Timing Clock after Start), so a
 * Segno that follows a Segno lands on the same musical frame. Start goes out
 * 1 ms before the tick it belongs to.
 *
 * There are 24 ticks to the QUARTER note whatever the signature. Segno's tempo
 * counts denominator notes, so a tick in 7/8 is a twelfth of its beat.
 */
#ifndef SEGNO_ENGINE_CLOCK_SEND_H
#define SEGNO_ENGINE_CLOCK_SEND_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The MIDI System Real-Time bytes that are sent. */
#define LE_MIDI_CLOCK_TICK 0xF8
#define LE_MIDI_CLOCK_START 0xFA
#define LE_MIDI_CLOCK_CONTINUE 0xFB
#define LE_MIDI_CLOCK_STOP 0xFC
#define LE_MIDI_CLOCK_SONG_POSITION 0xF2

#define LE_MIDI_CLOCK_PPQN 24

/* Start goes out this long before its tick, and no two messages to one
 * output are closer together than this. */
#define LE_CLOCK_SEND_GAP_NS 1000000.0
/* A line this old means that the audio has stopped: 4096 frames at 44.1 kHz,
 * the longest block, is 93 ms. */
#define LE_CLOCK_SEND_STALE_NS 250000000.0
/* An output that joins a clock already running sends from its first tick when
 * that is at most this long ago, else from the next tick. */
#define LE_CLOCK_SEND_JOIN_NS 100000000.0
/* An output this many ticks behind joins again rather than sending them all. */
#define LE_CLOCK_SEND_BEHIND_TICKS 24.0
/* A tick later than this counts as late. */
#define LE_CLOCK_SEND_LATE_NS 1000000.0
/* The most a changed offset moves the ticks, per beat, while they run. */
#define LE_CLOCK_SEND_SLEW_NS 1000000.0

/* The clock as of the audio thread's last block. */
typedef struct le_clock_anchor {
  int32_t active;        /* the clock runs; else it stopped at `ticks` */
  uint32_t epoch;        /* changes at each new count of ticks */
  int64_t first_tick;    /* the first tick of this count to send: 0 when it
                          * began with the music */
  double ticks;          /* the tick, with its fraction, ... */
  double t_ns;           /* ...heard at this time (CLOCK_MONOTONIC) */
  double ns_per_tick;
  int32_t ticks_per_bar; /* tick numbers divisible by this are bar lines */
} le_clock_anchor;

/* What one output is to get. */
typedef struct le_clock_out_config {
  int32_t clock;
  int32_t play_stop; /* only with clock */
  int32_t offset_ms; /* positive is later */
} le_clock_out_config;

/* One output's place. Zero-initialised has sent nothing. */
typedef struct le_clock_out {
  int32_t running;    /* sending the ticks of `epoch` */
  uint32_t epoch;
  int64_t next_tick;
  int64_t start_tick; /* Start goes out before this tick, -1 for none */
  int32_t started;    /* it was sent a Start and no Stop */
  double offset_ns;   /* the offset in use, on its way to the configured one */
  double joined_ns;   /* when `running` began */
  double last_ns;     /* when the last message went out */
  int32_t sent;       /* last_ns is set */
  uint32_t late;      /* ticks sent over 1 ms late */
} le_clock_out;

/* The byte to send to this output now, or 0 with *wake_ns set to when to ask
 * again (UINT64_MAX: when something changes). Call again after each byte. */
uint8_t le_clock_send_due(le_clock_out* o, const le_clock_out_config* c,
                          const le_clock_anchor* a, uint64_t now_ns,
                          uint64_t* wake_ns);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_CLOCK_SEND_H */
