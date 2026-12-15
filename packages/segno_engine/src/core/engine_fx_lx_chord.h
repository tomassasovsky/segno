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

typedef struct le_lx_midi_chord {
  /* The notes held now, and the ones the last update saw. */
  uint16_t held, heldBefore; /* pitch classes, bit 0 is A */
  float doubled[12];         /* how many notes of each pitch class */
  int more;                  /* pitch classes with more than one */
  uint16_t accepted; /* the pitch classes the current chord was named from */
  uint64_t at, left[12]; /* updates so far, and the one before each pitch class
                            was let go */
  bool
      settled; /* another update with the same notes changes nothing but [at] */
  int type, root; /* the last chord named, root 0 is A */
  uint32_t word;
  uint8_t shapes[4096]; /* the type and root of every pitch class set */
  uint16_t
      best[4096]; /* what midi_chord_best makes of it when no note is doubled */
} le_lx_midi_chord;

void le_lx_midi_chord_init(le_lx_midi_chord* c);
/* A note 0 to 127 is pressed, or let go after it was pressed. */
void le_lx_midi_chord_hold(le_lx_midi_chord* c, int note, bool on);
/* Names the chord again. Call after every message about a note, also one that
 * changed nothing: the order the notes came in decides the chord. */
void le_lx_midi_chord_update(le_lx_midi_chord* c);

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
