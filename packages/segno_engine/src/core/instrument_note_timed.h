/*
 * instrument_note_timed.h — the note effects that keep time (SEG-109): the
 * Arpeggiator, which plays the keys held one after another, and Note Length,
 * which gives every key the same length. Each is told of keys and plays keys;
 * one it plays sounds once at a time.
 */
#ifndef SEGNO_INSTRUMENT_NOTE_TIMED_H
#define SEGNO_INSTRUMENT_NOTE_TIMED_H

#include <stdint.h>

#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Musical time, in quarter notes. */
typedef struct le_note_time {
  double now;    /* goes on with the tempo and never jumps */
  double top;    /* where on it the song's beats count from, with a `grid` */
  double frame;  /* what one frame is */
  double second; /* and one second */
  double bar;    /* and one bar */
  int grid;      /* whether the song has beats; without, a first key starts them */
} le_note_time;

/* Takes what comes out: a key, 0..127, and the velocity it is struck at, above
 * 0 to 127, or 0 when it is let go. */
typedef void (*le_note_fx_play)(void* to, int32_t note, float velocity);

#define LE_NOTE_KEYS 128

typedef struct le_note_timed {
  int32_t kind;   /* LE_NOTE_FX_ARPEGGIATOR or LE_NOTE_FX_LENGTH */
  const float* v; /* its parameters */
  uint32_t dice;
  uint8_t how[LE_NOTE_KEYS];     /* where each key it is given stands */
  float velocity[LE_NOTE_KEYS];  /* and what it was struck at, and when */
  double since[LE_NOTE_KEYS];
  uint32_t turn[LE_NOTE_KEYS]; /* which strike it was, of `strikes` */
  uint32_t strikes;
  double until[LE_NOTE_KEYS]; /* when a key it plays ends; below 0: silent */
  int fresh; /* Note Length: no key of those held has been let go */
  /* the Arpeggiator: the keys in the order it plays them, where in that it
   * is, and when it goes on */
  uint8_t pattern[4 * LE_NOTE_KEYS];
  int32_t len;
  int32_t index, octave, repeats, last;
  double next, again; /* the next step; the next start of the pattern */
  double ramp;        /* when the velocities were last started again */
  double top;
  int alone; /* its beats are its own: the song has none */
} le_note_timed;

/* 0 up to 1, never 1. */
float le_note_roll(uint32_t* dice);

void le_note_timed_init(le_note_timed* t, int32_t kind, const float* v, uint32_t dice);
/* Forgets every key, those it plays too. */
void le_note_timed_cut(le_note_timed* t);
/* A key struck, or let go; one let go twice, or never struck, is no matter. */
void le_note_timed_on(le_note_timed* t, const le_note_time* time, int32_t key, float velocity,
                      le_note_fx_play play, void* to);
void le_note_timed_off(le_note_timed* t, const le_note_time* time, int32_t key,
                       le_note_fx_play play, void* to);
/* Follows the song's beats to where they are now. */
void le_note_timed_follow(le_note_timed* t, const le_note_time* time);
/* When it does something next of itself, INFINITY for never... */
double le_note_timed_next(const le_note_timed* t);
/* ...and that one thing, at `time`, heard `late`: from the frame after it. */
void le_note_timed_fire(le_note_timed* t, const le_note_time* time, double late,
                        le_note_fx_play play, void* to);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_NOTE_TIMED_H */
