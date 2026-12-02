/*
 * engine_fx_lx_delay.h — the Looper X's delay, Air::WZ::FinalDelay, ported
 * from its firmware (SEG-121). The Guitar, Drum and Dub racks' delays are
 * this one class; only the strip's routing and fixed settings differ
 * (le_lx_delay_strip).
 *
 * The firmware processes blocks: a setting moves between blocks, and its
 * glides take one step per block, applied on every frame of it. Here a block
 * is LE_LX_DELAY_BLOCK frames, run a frame at a time: le_lx_delay_begin at
 * its first frame, le_lx_delay_frame on each, le_lx_delay_end after its last.
 *
 * Audio thread: nothing here allocates, locks or blocks. The owner hands
 * le_lx_delay_prepare the ring (2 x frames floats), whose old contents are
 * never read again (the frames written since are tracked instead).
 */
#ifndef LE_ENGINE_FX_LX_DELAY_H
#define LE_ENGINE_FX_LX_DELAY_H

#include <stdint.h>

/* The class's settings, each 0..1. */
enum {
  LE_LX_DLY_TIME,      /* a note value (synced) or 1-4000 ms */
  LE_LX_DLY_SYNC,      /* on at 0.5 and over */
  LE_LX_DLY_RATIO,     /* the sides' times: 0.5 alike */
  LE_LX_DLY_FEEDBACK,
  LE_LX_DLY_DAMP,      /* the loop's low-pass, 1-20 kHz */
  LE_LX_DLY_RESO,      /* the loop's peak, gain 1 + 3 v^2 */
  LE_LX_DLY_RESO_FREQ, /* its centre, 100 Hz-10 kHz */
  LE_LX_DLY_LOWCUT,    /* the echoes' high-pass, 20 Hz-1 kHz */
  LE_LX_DLY_WIDTH,
  LE_LX_DLY_MIX,
  LE_LX_DLY_PARAMS
};

/* The frames of one block: the engine's update cadence. */
#define LE_LX_DELAY_BLOCK 32

/* An RBJ peaking section, direct form II: coefficients, then its state. */
typedef struct le_lx_peak {
  float b0, b1, b2, a1, a2, z1, z2;
} le_lx_peak;

typedef struct le_lx_delay {
  float p[LE_LX_DLY_PARAMS]; /* the settings */
  float sr, inv_sr;
  float rate;                /* a glide's share of the way, a frame */
  double spb;                /* samples per beat */
  float* ring;               /* interleaved L R */
  int32_t wrap;              /* the ring's floats: 2 x frames */
  int32_t filled;            /* floats written since prepare */
  int32_t w;                 /* where the next frame is written */
  int32_t sync, spread;      /* synced time; the sides' times differ */
  /* Read offsets in floats behind w (2 a frame; the right side's odd):
   * what the time gives, what a crossfade goes to, what is read. */
  int32_t tap_l, tap_r, to_l, to_r, cur_l, cur_r;
  int32_t moves, moves_seen; /* time changes, and the last one faded to */
  float xpos;                /* the crossfade, 0..1 (0: none) */
  /* Targets and their gliding values. fb glides toward fb_to x fb_trim. */
  float wet_to, dry_to, fb_to, cross_to;
  float wet, dry, fb, cross;
  float in_gain;             /* fades in from 0 after prepare */
  float hp_l, hp_r, hp_k;    /* the echoes' high-pass (one-pole low-pass state) */
  float lp_l, lp_r, lp_k;    /* the loop's damping */
  float side_l, side_r;      /* the shorter side's level, sides apart */
  float fb_trim;             /* reso gain ^ -0.75 */
  float env, att, rel;       /* the loop's limiter */
  float reso_hz, reso_g;
  le_lx_peak pk[2];
  /* This block's: whether it crossfades, the glides' steps, the fade's. */
  int32_t xf;
  float s_cross, s_dry, s_wet, s_fb, s_in, s_x;
} le_lx_delay;

/* The settings a strip's delay runs at. [mode] is the engine's Mode delay
 * position: 0-11 the Guitar strip's Del Mode (the seven racks), 12 the Drum
 * strip's delay, 13 the Dub strip's. The controls, each 0..1: [time] (the
 * note value's position of 20), [feedback], [mix], and the Drum's [freq], the
 * Dub's [damp], [ratio], [reso] and [res_freq]. */
void le_lx_delay_strip(int mode, float time, float feedback, float mix,
                       float freq, float damp, float ratio, float reso,
                       float res_freq, float out[LE_LX_DLY_PARAMS]);

/* Starts [d] at [sr] with its settings [p], on [ring] of [frames] frames
 * (2 x frames floats; the delay reaches back at most min(sr, frames)), at
 * [spb] samples a beat. The state is cleared; nothing old is read. */
void le_lx_delay_prepare(le_lx_delay* d, const float p[LE_LX_DLY_PARAMS],
                         float* ring, int32_t frames, float sr, double spb);
/* Setting [k] to [v], between blocks. */
void le_lx_delay_set(le_lx_delay* d, int k, float v);
/* A new tempo, between blocks. */
void le_lx_delay_tempo(le_lx_delay* d, double spb);

void le_lx_delay_begin(le_lx_delay* d);
void le_lx_delay_frame(le_lx_delay* d, float* l, float* r);
void le_lx_delay_end(le_lx_delay* d);

#endif /* LE_ENGINE_FX_LX_DELAY_H */
