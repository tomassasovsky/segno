/*
 * sampler_warp.h: a sample stretched to the song's tempo (SEG-109). A zone's
 * warp map (le_smp_warp) ties the sample's frames to beats; a note's player
 * (le_smp_stretch) keeps its place in beats and reads the sample there.
 *
 * Beats plays the sample in segments, from one transient to the next or over
 * a grid of beats, each at the note's own pitch and from its own start: a
 * segment that ends before the next is due is silent, or repeats its second
 * half (forward, or back and forth), and two players crossfade at each
 * change. An envelope starts over with each segment. Re-Pitch reads the
 * sample at the speed the tempo asks for, whatever the note.
 *
 * Real-time safe: no allocation, no locks.
 */
#ifndef SEGNO_SAMPLER_WARP_H
#define SEGNO_SAMPLER_WARP_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A zone's warping. Its arrays belong to the zone. */
typedef struct le_smp_warp {
  int32_t mode;        /* le_sampler_warp_mode, or -1: not warped */
  int32_t repeat;      /* le_sampler_warp_repeat */
  double grid;         /* a segment's beats; 0: from transient to transient */
  float envelope;      /* 0..1; 1: each segment holds its level */
  const double* frame; /* the warp markers, ascending: a frame */
  const double* beat;  /* and the beat it falls on */
  int32_t n;
  const int32_t* onsets; /* the transients, frames, ascending */
  int32_t onset_n;
  const int32_t* marks; /* the sample's markers, the last its end */
  int32_t mark_n;
  int32_t frames; /* the sample's length */
  double rate;    /* and its rate, Hz */
} le_smp_warp;

/* What a player needs to know of the note and the song. */
typedef struct le_smp_warp_clock {
  double beats;  /* a sample's length in beats */
  double ratio;  /* the frames a sample moves on at the note's pitch */
  double output; /* the engine's rate, Hz */
} le_smp_warp_clock;

/* One of the player's two places in the sample. */
typedef struct le_smp_warp_reader {
  int64_t pos, inc; /* frames, 32.32 */
  float gain;
} le_smp_warp_reader;

typedef struct le_smp_stretch {
  double now;    /* the note's place, in beats */
  double stop;   /* where its region ends */
  double ratio;  /* the note's pitch, taken as each segment starts */
  /* the segment: its first and last place */
  double from_frame, from_beat, to_frame, to_beat;
  int32_t loop_from, loop_to; /* what a repeat plays of it */
  double last_to;             /* the end of the segment being read, or -1 */
  int32_t backward;           /* the reader is on a repeat's way back */
  int32_t repeating;          /* the segment has begun to repeat */
  int32_t ended;              /* nothing more starts before the region ends */
  int32_t opening;            /* the reader is the note's first */
  double opened;              /* where it began */
  /* the readers: the one playing, and the one it took over from */
  le_smp_warp_reader rd, tail;
  int64_t end; /* where the playing reader is done */
  int32_t fade_left;
  float fade, fade_step;
  /* the segment's envelope */
  float env, env_step;
  int32_t env_state, env_left;
  int32_t line_left;      /* samples before the line up to the segment, or -1 */
  double line_from, line_to; /* its segment's first and last beat */
  double hold;            /* samples it holds its level */
} le_smp_stretch;

/* The beat frame `x` falls on, and the frame beat `b` falls on. Before the
 * first marker and past the last the map goes on as it last ran. */
double le_smp_warp_beat(const le_smp_warp* w, double x);
double le_smp_warp_frame(const le_smp_warp* w, double b);

/* The note's region begins: from frame `from` until beat `stop`. */
void le_smp_stretch_start(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                          double from, double stop);

/* One sample on. */
void le_smp_stretch_step(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_SAMPLER_WARP_H */
