/* The chord that the Looper X Harmonizer's Auto mode sings on (SEG-85): heard
 * in an audio signal, or read from the MIDI notes that are held.
 *
 * A chord is one number, 3 x root (0 = A) + 0 major, 1 minor, 2 suspended. Both
 * start on 0, A major, and both keep the last chord through silence, a single
 * note and anything they cannot name.
 *
 * The detector runs at 48 kHz on LE_LX_CD_BLOCK samples at a time, away from
 * the audio thread (engine_chords.c). Three things listen at once: a pitch
 * tracker that follows a single note quickly, a short spectrum (1024 samples)
 * that marks where notes start, and a long one (4096 samples) whose peaks are
 * sorted into notes, strongest first. The notes found are followed from frame
 * to frame, reduced to three or four pitch classes, and named.
 *
 * Every operation runs in a fixed order, so the same signal names the same
 * chords in the same blocks. */
#ifndef ENGINE_FX_LX_CHORD_H
#define ENGINE_FX_LX_CHORD_H

#include <stdbool.h>
#include <stdint.h>

#define LE_LX_CHORD_RATE 48000

/* One message about a note: the note, and what it does. */
enum {
  LE_LX_CHORD_MSG_ON = 1 << 7,   /* pressed; else let go */
  LE_LX_CHORD_MSG_HOLD = 1 << 8, /* the note's state changes */
  LE_LX_CHORD_MSG_NAME = 1 << 9, /* the chord is named again after it */
};

/* What changes from note to note. A run of messages keeps it in registers. */
typedef struct le_lx_midi_notes {
  /* The notes held now, and the ones the last update saw. */
  uint32_t held, heldBefore; /* pitch classes, bit 0 is A */
  int count;                 /* pitch classes held */
  int more;                  /* the ones with more than one note */
  uint64_t doubled; /* how many notes of each pitch class, 4 bits each */
  /* How much each pitch class clashes with the held ones, in tenths, times 16,
   * plus what puts the lower of two equals above: 16 bits each, right while six
   * or fewer are held. */
  uint64_t clash[3];
  uint32_t accepted; /* the pitch classes the current chord was named from */
  uint64_t at;       /* updates so far */
  bool
      settled; /* another update with the same notes changes nothing but [at] */
  int type, root; /* the last chord named, root 0 is A */
  uint32_t word;
} le_lx_midi_notes;

typedef struct le_lx_midi_chord {
  le_lx_midi_notes now;
  uint64_t left[12]; /* the update before each pitch class was let go */
  uint32_t word;     /* the chord, from [now] */
  /* Tables. */
  uint64_t from[12][3]; /* what a note of each pitch class adds to [clash] */
  uint8_t pitch[128];   /* the pitch class of every note */
  uint8_t shapes[4096]; /* the type and root of every pitch class set */
  uint16_t
      best[4096]; /* what midi_chord_best makes of it when no note is doubled */
  uint16_t triads[4096]; /* the roots of the major and minor chords in it */
} le_lx_midi_chord;

void le_lx_midi_chord_init(le_lx_midi_chord* c);
/* Takes [count] messages about notes, LE_LX_CHORD_MSG_* and the note, in order.
 * A message that changes nothing still names the chord again: the order the
 * notes came in decides it. */
void le_lx_midi_chord_run(le_lx_midi_chord* c, const uint16_t* msgs, int count);

enum {
  LE_LX_CD_BLOCK = 64,
  LE_LX_CD_HOP = 256,
  LE_LX_CD_LONG = 4096,
  LE_LX_CD_SHORT = 1024,
  LE_LX_CD_FIRST_BIN = 5,
  LE_LX_CD_BINS = 404, /* long spectrum bins used: 5..408 */
  LE_LX_CD_SHORT_BIN = 2,
  LE_LX_CD_SHORT_BINS = 101, /* short spectrum bins used: 2..102 */
  LE_LX_CD_RECENT = 4800,
  LE_LX_CD_RECENT_LOW = 1200, /* 100 ms at 48 kHz and at 12 kHz */
  LE_LX_CD_HELD = 6,
  LE_LX_CD_FOUND = 12,
  LE_LX_CD_PEAKS = 208,
  LE_LX_CD_PARTIALS = 40,
  LE_LX_CD_HISTORY = 8,
  LE_LX_CD_ALIKE = 16,
  LE_LX_CD_CEILINGS = 90,
  LE_LX_CD_MAYBE = 10,
};

typedef struct le_lx_chord_note {
  int bin;
  int tracked; /* 1 while only the pitch tracker has seen the note */
  float before, freq, smooth, level;
  float loudest, slope, slopeFit, levelFit, attack, lateAttack;
  bool matched, jumped;
  int id, age, sinceOnset, patience, sounding;
  float mean, onset;
  bool seen;
  int drifts, drifting;
  float rate, drift;
  int partials[LE_LX_CD_PARTIALS]; /* peak of each partial, from 1; -1 for none
                                    */
  bool removed;
} le_lx_chord_note;

/* A peak of the long spectrum. */
typedef struct le_lx_chord_peak {
  int bin;
  float level;              /* 0 is -60 dB, 1 is full scale */
  float attack, lateAttack; /* how much of the level arrived in the last eight
                               frames, and in the last few */
  bool taken, used;         /* belongs to a note already found this frame */
  float series,
      alone; /* how well it would do as the lowest partial of a note */
  float freq;
} le_lx_chord_peak;

/* A note that is not certain yet. It counts once it has been seen in enough
 * frames in a row. */
typedef struct le_lx_chord_maybe {
  int state; /* 0 free, 1 seen in the last frame, 2 seen in this one */
  int count, bin;
  float sure[20]; /* how sure each frame was */
  float freq, level, slope, attack, lateAttack;
} le_lx_chord_maybe;

typedef struct le_lx_chord_detector {
  /* Input filters, newest sample first in both rings. */
  float high1, high2, low1, low2;
  float recent[LE_LX_CD_RECENT], recentLow[LE_LX_CD_RECENT_LOW], four[4];
  int at, atLow;
  float noise;
  int quiet; /* level that counts as silence, and samples spent below it */
  float follow, rises[LE_LX_CD_HOP], rise;
  int riseAt; /* level follower and how far it moved in 256 samples */
  float signal[LE_LX_CD_LONG];
  int signalAt, hop;
  /* Pitch tracker. */
  int period;
  float pitch, pitchMatch, loudBefore, lastPitch;
  /* Short spectrum. */
  float shortDb[LE_LX_CD_SHORT_BINS], band, bandRise;
  /* Long spectrum. */
  float now[LE_LX_CD_BINS][2],
      before[LE_LX_CD_BINS][2]; /* this frame and the last */
  float size[LE_LX_CD_BINS], db[LE_LX_CD_BINS], binFreq[LE_LX_CD_BINS],
      history[LE_LX_CD_HISTORY][LE_LX_CD_BINS];
  int historyAt;
  float loudest; /* the level the spectrum is scaled to, never below 1 */
  le_lx_chord_peak peaks[LE_LX_CD_PEAKS], peaksBefore[LE_LX_CD_PEAKS];
  int peakCount, peakCountBefore;
  float alike[LE_LX_CD_ALIKE], steady;
  int alikeAt; /* how much the last frames looked like the ones before */
  float ceilings[LE_LX_CD_CEILINGS];
  int ceilingAt;
  float roots[LE_LX_CD_FOUND];
  int rootCount; /* notes found in this frame */
  float ceiling; /* new notes must be below this */
  le_lx_chord_maybe maybe[LE_LX_CD_MAYBE];
  int nextMaybe;
  /* Notes. */
  int softAge;
  float
      softFreq; /* a rise that did not restart a note, and its age in frames */
  int window, cooldown, risingId;
  float rising, risingScore;
  bool loudRise; /* looks for the note behind a rise */
  le_lx_chord_note held[LE_LX_CD_HELD], found[LE_LX_CD_FOUND];
  int heldCount, foundCount, nextId, sinceDrop;
  float highest; /* no note can be above this */
  /* The chord. */
  float level[12]; /* by pitch class, 0 is A */
  bool named[12];  /* the pitch classes the chord was named from */
  float heard[12]; /* 1 while a pitch class is heard, fading after */
  int near, far, steadyFrames; /* frames that asked for another chord, and
                                  frames that kept the same notes */
  uint32_t word;
} le_lx_chord_detector;

typedef struct le_lx_chord_tables {
  float longWindow[LE_LX_CD_LONG], shortWindow[LE_LX_CD_SHORT];
  float longTurn[12][2],
      shortTurn[10][2]; /* sine and cosine step of each stage */
} le_lx_chord_tables;

void le_lx_chord_tables_init(le_lx_chord_tables* t);
void le_lx_chord_init(le_lx_chord_detector* d);
/* Hears LE_LX_CD_BLOCK more samples of [x], which are finite and within +-8.
 * [z] is scratch, LE_LX_CD_LONG pairs. The chord is [d]->word. */
void le_lx_chord_block(le_lx_chord_detector* d, const le_lx_chord_tables* t,
                       const float* x, float (*z)[2]);

#endif
