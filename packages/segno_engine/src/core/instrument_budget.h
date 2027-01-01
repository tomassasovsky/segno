/*
 * instrument_budget.h — holds the notes of the instruments to the time the
 * app gives them (SEG-341).
 *
 * The app sets the time all notes together may take, in nanoseconds a frame
 * (le_engine_set_notes_room). The engine measures what each instrument's
 * voices and effects take, on the audio thread's own processor clock, and
 * predicts what the next block will. A new note goes into a line; one leaves
 * it for each LE_BUDGET_START_FRAMES frames. If the note does not fit, the
 * oldest notes fade, and it starts once their fades are over. Without a room
 * nothing here runs: every note starts at once.
 *
 * All of it belongs to the audio thread, and none of it locks, waits or
 * allocates: a note "waits" by staying in the line until a later block.
 * The plan is docs/plan/2026-12-30-fix-instrument-notes-budget-plan.md.
 */
#ifndef SEGNO_INSTRUMENT_BUDGET_H
#define SEGNO_INSTRUMENT_BUDGET_H

#include <stdint.h>

#include "instrument_devices.h"
#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

#define LE_BUDGET_LINE 512
#define LE_BUDGET_KEYS 1024
#define LE_BUDGET_WINDOW 16
/* One note leaves the line for each this many frames... */
#define LE_BUDGET_START_FRAMES 32
/* ...and none waits longer than this and its turn. */
#define LE_BUDGET_WAIT_MS 10
/* Or this, while nothing of its sound was measured yet: three blocks of the
 * largest period the app offers. The first note starts in one, the devices that
 * work in blocks of 1 ms may do nothing in the next, and the third has the
 * figure. Past it the note starts at the guess below, so nothing that is never
 * measured can stop the line. */
#define LE_BUDGET_UNSEEN_FRAMES (3 * 512)
/* The most a voice not known yet is taken to cost: 20 us in 32 frames. */
#define LE_BUDGET_UNMEASURED_NS 625.0f

/* A cost, measured once a block. It counts as the third largest of the last
 * LE_BUDGET_WINDOW: two odd blocks change nothing, and a device that works in
 * steps of 1 ms and does nothing in some blocks counts as in the others. With
 * fewer than three it is not known, so one odd block at the start fades no
 * note either. */
typedef struct le_budget_cost {
  float last[LE_BUDGET_WINDOW];
  int32_t n, at;
  float ns; /* 0: not known yet */
} le_budget_cost;

/* One instrument slot, or all patch voices together: one synth renders them. */
typedef struct le_budget_load {
  le_budget_cost voice;   /* one voice, ns a frame */
  float seen;             /* the least one took in a block since the sound came */
  le_budget_cost effects; /* everything but the voices, ns a frame */
  le_budget_cost start;   /* what starting one note adds, ns */
  int32_t each;           /* the voices its last note added */
  int32_t started;        /* the notes that start in this block */
  int32_t kept, fading;   /* its voices now */
  int32_t ringing;        /* of `fading`: a rack's instruments without a note */
  int32_t own;            /* those of the sound it plays, not one that leaves */
  int32_t clean;          /* whether they are all, and sound */
} le_budget_load;

enum { LE_BUDGET_PATCHES = LE_MAX_INSTRUMENTS, LE_BUDGET_LOADS };

enum {
  LE_BUDGET_NONE = 0, /* a note that will not start */
  LE_BUDGET_NOTE,
  LE_BUDGET_CHORD_NOTE, /* a chord's later note: no repeated strike */
  LE_BUDGET_NOTE_OFF,
  LE_BUDGET_PEDAL,
  LE_BUDGET_PEDAL_OFF,
};

typedef struct le_budget_event {
  uint32_t origin;
  uint32_t at; /* le_budget.now when it came */
  uint8_t kind;
  uint8_t note, velocity;
  int8_t slot; /* -1: every one (a release) */
} le_budget_event;

typedef struct le_budget {
  int32_t room; /* ns a frame, 0: none */
  uint32_t now; /* frames since it was made; wraps */
  int32_t turn; /* the frames gone since the last note left the line */
  le_budget_load load[LE_BUDGET_LOADS];
  le_budget_event line[LE_BUDGET_LINE]; /* a ring */
  int32_t head, count;
  /* The presses in the line, by a hash of their origin, and the pedals
   * among them. Most messages end nothing that waits, and learn it here. */
  uint16_t waiting[LE_BUDGET_KEYS];
  int32_t pedals;
  le_voice_timer timer;
  uint64_t opened; /* when the instrument being timed began */
} le_budget;

/* No callback running: everything as new, no room. */
void le_budget_init(le_engine* e);

/* The rest is the audio thread's. */

/* Sets the room, LE_CMD_SET_NOTES_ROOM. With 0 the line empties at once. */
void le_budget_set_room(le_engine* e, int32_t ns_per_frame);

/* With a room: a note or pedal pressed on `slot`, or let go. Returns 1 when it went into
 * the line; 0 when the caller is to apply it at once. */
int le_budget_press(le_engine* e, int kind, int32_t slot, uint32_t origin, int32_t note,
                    int32_t velocity);
int le_budget_release(le_engine* e, int kind, int32_t slot, uint32_t origin);

/* Whether a key of `origin` waits in the line for `slot` (-1: any), down. */
int le_budget_held(const le_engine* e, int32_t slot, uint32_t origin);

/* Drops from the line what was pressed on `slot` (-1: any) by an origin that,
 * masked by `mask`, is `value`. */
void le_budget_forget(le_engine* e, int32_t slot, uint32_t mask, uint32_t value);
/* `slot` plays another sound: its line empties and its costs are unknown. */
void le_budget_new_sound(le_engine* e, int32_t slot);

/* Before a block of `frames` is rendered: fades what no longer fits and
 * starts the notes that do. */
void le_budget_begin(le_engine* e, uint32_t frames);
/* Around the rendering of one load. `open` returns the timer its devices take,
 * NULL when it is not timed; `close` goes only with a timer. For the patches
 * `close` takes the synth, for a slot its effects: what was rendered last. */
le_voice_timer* le_budget_open(le_engine* e, int32_t load);
void le_budget_close(le_engine* e, int32_t load, const void* timed, uint32_t frames);

/* ---- what engine_instruments.c gives it: applied at once, no line ---- */

void le_inst_note_on(le_engine* e, int32_t slot, uint32_t origin, int32_t note, int32_t velocity,
                     int chord);
void le_inst_note_off(le_engine* e, uint32_t origin);
void le_inst_pedal(le_engine* e, int32_t slot, uint32_t origin, int on);
int le_inst_held(le_engine* e, int32_t slot, uint32_t origin);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_INSTRUMENT_BUDGET_H */
