/*
 * meld_osc.h — Meld's oscillators: one generator per engine, any of the 25
 * types, two macros each (SEG-109).
 *
 * The behavior is specified in docs/brainstorm/2026-11-24-ableton-devices-
 * brainstorm-doc.md ("Meld: behavior"), the behavior of Live 12.2.7's Meld
 * written in Segno's words; this code is written from that description.
 * Values it leaves open are fitted against Live renders and marked
 * "fit".
 *
 * The engine sets the frequency and both macros once per control tick
 * (LE_MELD_OSC_TICK samples) and ticks one sample at a time; the macros'
 * effect ramps over 5 ms. The FM types run at min(rate, 44.1 kHz) and are
 * interpolated up to the host rate. Pure and real-time safe: no allocation,
 * no locks, no syscalls.
 */
#ifndef SEGNO_MELD_OSC_H
#define SEGNO_MELD_OSC_H

#include <stdint.h>

#include "meld_dsp.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The oscillator types, in Live's order. */
enum {
  LE_MELD_OSC_BASIC = 0,
  LE_MELD_OSC_DUAL_BASIC,
  LE_MELD_OSC_NOISY_SHAPES,
  LE_MELD_OSC_SQUARE_SYNC,
  LE_MELD_OSC_SQUARE_5TH,
  LE_MELD_OSC_SUB,
  LE_MELD_OSC_SWARM_SINE,
  LE_MELD_OSC_SWARM_TRIANGLE,
  LE_MELD_OSC_SWARM_SAW,
  LE_MELD_OSC_SWARM_SQUARE,
  LE_MELD_OSC_HARMONIC_FM,
  LE_MELD_OSC_FOLD_FM,
  LE_MELD_OSC_SQUELCH,
  LE_MELD_OSC_SIMPLE_FM,
  LE_MELD_OSC_CHIP,
  LE_MELD_OSC_SHEPARD,
  LE_MELD_OSC_TARP,
  LE_MELD_OSC_EXTRATONE,
  LE_MELD_OSC_NOISE_LOOP,
  LE_MELD_OSC_FILTERED_NOISE,
  LE_MELD_OSC_BITGRUNGE,
  LE_MELD_OSC_CRACKLE,
  LE_MELD_OSC_RAIN,
  LE_MELD_OSC_BUBBLE,
  LE_MELD_OSC_CHORD,
  LE_MELD_OSC_TYPES
};

#define LE_MELD_OSC_TICK 16
#define LE_MELD_SWARM_LANES 12
#define LE_MELD_CHORD_TONES 8

/* A two-pole state-variable filter's states. */
typedef struct le_meld_svf_state {
  float s1, s2;
} le_meld_svf_state;

/* One sample of a trapezoidal state-variable filter: g = tan(pi f / rate),
 * k the damping (2 is Q 0.5). Returns the low-pass; *bp and *hp, when
 * given, take the band and high outputs. */
static inline float le_meld_svf(le_meld_svf_state* s, float x, float g, float k, float* bp,
                                float* hp) {
  const float h = 1.0f / (1.0f + g * (g + k));
  const float b = (g * (x - s->s2) + s->s1) * h;
  const float l = s->s2 + g * b;
  s->s1 = 2.0f * b - s->s1;
  s->s2 = 2.0f * l - s->s2;
  if (bp != 0) *bp = b;
  if (hp != 0) *hp = x - k * b - l;
  return l;
}

/* The 44.1 kHz types' resampler: the last four internal samples and the
 * position between the middle two. */
typedef struct le_meld_resampler {
  float h[4];
  double pos;
} le_meld_resampler;

/* One of Noisy Shapes' two lanes: a shape and a gated noise burst
 * through a high-pass. Its phase and increment, the high-pass's states,
 * coefficient and noise level, the two shapes mixed and their weights,
 * the noise generator. */
typedef struct le_meld_noisy_lane {
  float ph, inc, ic1, ic2, g, level;
  int32_t ia, ib;
  float wa, wb;
  uint32_t gx, gy;
} le_meld_noisy_lane;
/* The resampler for the types that run below the host rate (Simple,
 * Harmonic and Fold FM, Squelch, Chip): a read phase stepping by the
 * internal rate over the host rate, a ring of the last five internal
 * samples (newest at w) and a 4-point Hermite between the second and third
 * newest. Off when the host rate is at or below the internal rate. */
#define LE_MELD_HERMITE_N 5
typedef struct le_meld_hermite {
  float ph, inc, prev;
  float ring[LE_MELD_HERMITE_N];
  int32_t w;
  int32_t on;
} le_meld_hermite;

/* Harmonic and Fold FM's core: a carrier and two FM pairs at neighbouring
 * entries of a ratio table, crossfaded; the table position and the FM
 * amount ramp. */
typedef struct le_meld_fmcore {
  const float* ratios;
  int32_t n;
  float dc;     /* the carrier's increment */
  float wa, wb; /* the even and the odd pair's weights */
  float ia, ib; /* their modulators' increments */
  float pc, pa, pb;
  mm_ramp pos, amt;
  int32_t ramp_n; /* the ramps' length, at the internal rate */
} le_meld_fmcore;
/* The sweep kernel Tarp and Extratone share: a sine whose frequency and
 * a low-passed noise whose cutoff fall from a start to an end over N
 * samples along an exponential curve, then a biased tanh. */
typedef struct le_meld_kick {
  float a0, rate, fmax, ph, inc;
  uint32_t gx, gy; /* the noise generator */
  float ngain;
  float d, s, scale, factor; /* the sweep: e^(-a n / N), its weight, 1 / (e^-a - 1), e^(-a / N) */
  float na;                  /* -a */
  float ic[2], kd, drive, oscale;
  float t, c;                /* the sweep time and the curvature factor */
  float f0, r;               /* the end frequency and the start ratio */
  uint64_t n, count;
} le_meld_kick;

/* The upsampler for the types whose core runs below the host rate
 * (Bitgrunge at 44.1 kHz): a phase at core rate / host rate, a ring of the
 * last five core samples and a 4-point Hermite read between them. */
typedef struct le_meld_up {
  float ph, inc, last;
  float ring[5];
  int32_t idx; /* the newest sample; the ring is written backwards */
  int32_t on;  /* the core runs below the host rate */
} le_meld_up;

#define LE_MELD_RAIN_LANES 8
#define LE_MELD_BUBBLES 64
#define LE_MELD_VOSS_ROWS 16

/* Noise Loop's recorder, kept across notes and oscillator changes: three
 * ring buffers of a tenth of a second (room for the engine's rates up to
 * 96 kHz), their write positions, which buffer each reader and the writer
 * hold, the noise generator, the recording low-pass and the random
 * levels. */
#define LE_MELD_LOOP_MAX 9600
/* Noise Loop's construction fill at one rate (le_meld_nl_fill_build):
 * the three buffers' raw noise, the samples each holds and the generator
 * after the fill. The same for every oscillator at that rate. */
typedef struct le_meld_nl_fill {
  float buf[3][LE_MELD_LOOP_MAX];
  int32_t n;
  uint32_t gx, gy;
} le_meld_nl_fill;

typedef struct le_meld_nloop {
  /* the three buffers, kept by the oscillator's owner (le_meld_osc_init):
   * they hold nothing until the first use copies the fill in, so building
   * an oscillator does not touch them */
  float (*buf)[LE_MELD_LOOP_MAX];
  const le_meld_nl_fill* fill;
  int32_t w[3];
  int32_t n;
  int32_t ra, rb, wr;
  uint32_t gx, gy;
  float rate;
  float z, c0, c1, c2;            /* the recording one-pole */
  float psi, dpsi, theta, dth;    /* the refresh taps' and the readers' phases */
  float a_prev, b_prev, ga, gb;
  float win, s, L;                /* the window, the level spread, the loop length */
  float hz, m2, gain, g0;
  float ic1, ic2, g;              /* the output high-pass */
  int32_t countdown;
  int32_t built; /* the buffers hold the construction fill (copied on first use) */
} le_meld_nloop;

typedef struct le_meld_osc {
  int32_t type;
  float rate;  /* the host rate */
  float irate; /* the internal rate of the 44.1 kHz types */
  float hz;    /* the frequency the engine set */
  float note;  /* its note number */
  float ratio; /* the engine's pitch ratio apart from the note */
  /* the macros the last call gave; each type ramps its own macro values */
  float m1_to, m2_to;
  int32_t ramp_n; /* 5 ms in samples, every macro ramp's length */
  /* which macro this call changed (Live runs a macro's setter only then,
   * and the setter restarts its ramps even toward the same target); both
   * after a type change */
  int32_t c1, c2, fresh_set;
  uint32_t rng;
  le_meld_resampler rs; /* the 44.1 kHz types' resampler */
  le_meld_nloop nloop;  /* Noise Loop's state, outside the union */
  union {
    struct {
      float ph, inc;
      /* Macro 1 x 3 (the shape position), Macro 2, the fold depth 1 + 4 x
       * Macro 2 and the fold's mean, each ramping over 5 ms */
      mm_ramp shape, m2, fold, dc;
      float duty;
      /* the two shapes mixed and their weights, as the shape ramp last
       * left them */
      int32_t ia, ib;
      float wa, wb;
    } basic;
    struct {
      /* the two oscillators' phases and increments */
      float ph1, inc1, ph2, inc2;
      /* Macro 1 x 3, the shape position, ramping over 5 ms; the two
       * shapes mixed and their weights, as the ramp last left them */
      mm_ramp shape;
      int32_t ia, ib;
      float wa, wb;
      /* Macro 2, the unison pull, and each oscillator's level */
      float m2, lock, w1, w2;
      /* the macros last set, and whether the type was just set */
      float m1_in, m2_in;
      int32_t fresh;
    } dual;
    struct {
      float rate2; /* rate / 2, the frequency's ceiling */
      float m1, m2, m;
      /* the notches' depth, starts and widths */
      float depth, n1s, n1w, n2s, n2w;
      float mult, hz, duty, ph, inc, a, a2, e, e2;
      int32_t high; /* Macro 1 above 0.5 (the multiple 3) */
      int32_t dirty;
      float m1_in, m2_in;
      int32_t fresh;
    } sq5;
    struct {
      /* the four-lane generator (two words a lane) */
      uint32_t gx[4], gy[4];
      /* the 24 saws, sines, triangles or squares: set A in 0..11, set B
       * in 12..23, lane k of each set sharing drift lane k */
      float ph[2 * LE_MELD_SWARM_LANES], inc[2 * LE_MELD_SWARM_LANES];
      /* each drift lane's value, target, step per update and direction */
      float pos[LE_MELD_SWARM_LANES], to[LE_MELD_SWARM_LANES];
      float step[LE_MELD_SWARM_LANES], dir[LE_MELD_SWARM_LANES];
      float shortest, longest; /* a drift segment's bounds, in updates */
      /* the two stacks' ratios and weights, the detune depth, Macro 2 */
      float ra[LE_MELD_SWARM_LANES], rb[LE_MELD_SWARM_LANES];
      float wa, wb, depth;
      mm_ramp m2;
      int32_t left; /* samples to the next update */
    } swarm;
    struct {
      /* the eight saws: chord A in 0..3, chord B in 4..7 */
      float ph[LE_MELD_CHORD_TONES], inc[LE_MELD_CHORD_TONES];
      float wa, wb;
      float m1, m2;
      int32_t left; /* samples to the next update */
    } chord;
    struct {
      uint32_t gx, gy;       /* the noise generator */
      float s1[2], g1, k1;   /* the low-pass: states, 2 tan, damping */
      float s2[2], g2, k2;   /* the high-pass */
      float hz, m1f, m2, gain;
    } fnoise;
    struct {
      le_meld_hermite rs;
      float irate, inc, ratio, pc, pm;
      mm_ramp index;
    } sfm; /* Simple FM */
    struct {
      le_meld_hermite rs;
      float irate;
      le_meld_fmcore fm;
    } hfm; /* Harmonic FM */
    struct {
      le_meld_hermite rs;
      float irate;
      le_meld_fmcore fm;
      /* the second sine's phase and increment, Macro 1's PM depth, the
       * depth over the drive, the drive and the fold gain */
      float psi, psi_inc, pm, depth, drive, fold;
    } ffm; /* Fold FM */
    struct {
      le_meld_hermite rs;
      /* the carrier, the main and the high modulator's phases, the main
       * modulator's last value, the self-PM and Macro 2 */
      float irate, inc, pc, pm, ph, t1, fb, m2;
      mm_ramp index;
    } squelch;
    struct {
      le_meld_noisy_lane lane[2];
      float pull;      /* the second lane's pull per sample, 20 / 44100 */
      float hph, hinc; /* the f/2 phase and its increment */
      float sf, sx;    /* the sine shaper's last antiderivative and input */
      float m2, depth, spread, lock, hz;
      /* the 44.1 kHz resampler: its phase, step and last phase, the last
       * five internal samples (newest first from rwi), the dry weight */
      float rpos, rinc, rprev, ring[5], rdry;
      int32_t rwi, ron;
      float m1_in, m2_in;
      int32_t fresh;
    } noisy;
    struct {
      /* the f/2 recursion (x, y), its coefficient and increment */
      float x2, y2, e2, d2;
      /* the DC blocker's last input and output and its coefficients */
      float hs, hh, b0, a1;
      /* the saturator's drive and mix, as the last Macro 1 step left them */
      float k, w;
      /* the f/4 recursion */
      float x4, y4, e4, d4;
      /* the f/4 level and Macro 1 / 3, each ramping over 5 ms */
      mm_ramp level, m;
      float m1_in, m2_in;
      int32_t fresh;
    } sub;
    struct {
      le_meld_kick k;
      float rph, rinc;           /* Extratone: the restart phase */
      float wph, winc, old, cur; /* Extratone: the linear upsampler */
      int32_t held;    /* a setter has reached the oscillator */
      int32_t pending; /* a note started before any setter did */
    } tarp; /* Tarp and Extratone */
    struct {
      float cap; /* the master's ceiling, 12543.85 Hz / rate (at most 0.5) */
      float minc, d1, d2; /* the note's increment, each macro's raise */
      float mph, sph[2];  /* the master's and the two slaves' phases */
      /* each slave's phase a sample ago and where it stood at the sync
       * point the sample before */
      float last[2], at[2];
    } sync;
    struct {
      le_meld_hermite rs;
      float rate;        /* the internal rate */
      float ph, tph;     /* the pulse's and the trill's phase */
      float tinc, tbase; /* the trill's increment, and Macro 2's */
      float root, upper; /* the two notes' increments */
      float duty, m1;
      int32_t up; /* the trill is on the upper note */
      uint32_t gx, gy;
    } chip;
    struct {
      uint32_t nx, ny;         /* the noise and event generator */
      uint32_t ex, ey;         /* the interval generator */
      float width, fc;         /* the event's band: octaves, centre */
      float s1[2], g1, s2[2], g2; /* the low-pass and the high-pass */
      float hz, m1, m2, drive, level;
      float lambda, rho, elapsed, interval;
      float a, env;            /* the burst's decay and envelope */
      int32_t fresh;           /* a note start not yet ticked */
    } crackle;
    struct {
      /* the glide phase and step, log2(f / 20), the window's width and
       * ends, the partials' phases */
      float p, step, oct, w, lo, hi;
      float ph[8];
    } shepard;
    struct {
      uint32_t gx, gy;  /* the glitch generator */
      uint32_t count;   /* the counter */
      uint32_t a, b;    /* the bits a .. b - 1 whose parity is the output */
      float inc, frac;  /* counts per sample and the carried fraction */
      float m1, m2, p;  /* the macros and the glitch probability */
      int32_t high;     /* the output: +0.7 when set */
      float crate;      /* the core rate, min(rate, 44.1 kHz) */
      le_meld_up up;
    } grunge;
    struct {
      float ph[LE_MELD_BUBBLES], inc[LE_MELD_BUBBLES], amp[LE_MELD_BUBBLES];
      float decay[LE_MELD_BUBBLES], freq[LE_MELD_BUBBLES], rise[LE_MELD_BUBBLES];
      uint32_t bx, by; /* the bubbles' radius generator */
      uint32_t ex, ey; /* the interval generator */
      float rho, lambda, elapsed, interval, step;
      float r0, sigma;
      mm_ramp gain;
      int32_t slot;
      int32_t fresh; /* a note start not yet ticked */
    } bubble;
    struct {
      /* the drops: two groups of four lanes, each lane a generator, a
       * Poisson timer and a band-pass */
      uint32_t gx[LE_MELD_RAIN_LANES], gy[LE_MELD_RAIN_LANES];
      float rho[LE_MELD_RAIN_LANES], lambda[LE_MELD_RAIN_LANES];
      float elapsed[LE_MELD_RAIN_LANES], interval[LE_MELD_RAIN_LANES];
      float s1[LE_MELD_RAIN_LANES], s2[LE_MELD_RAIN_LANES], g2[LE_MELD_RAIN_LANES];
      float k, step, lo, hi;
      uint32_t px[4], py[4]; /* the lanes' pitch scatter */
      /* the background: a Voss-McCartney sum, its generator, the 0.1 Hz
       * sine and its band-pass */
      float rows[LE_MELD_VOSS_ROWS], sum;
      uint32_t bx, by;
      uint16_t counter;
      float sx, sy, e, bs[2], bk, bg2;
    } rain;
  } s;
} le_meld_osc;

/* Builds the shared tables, once per process (pthread_once: any thread,
 * but call it from a slow path first). */
void le_meld_osc_tables(void);

/* Fills `f` with Noise Loop's construction fill at `rate` (a slow call). */
void le_meld_nl_fill_build(le_meld_nl_fill* f, float rate);

/* Prepares `o` at the host `rate`, seeding its random generator. `loop`
 * is three LE_MELD_LOOP_MAX buffers for Noise Loop that the caller keeps
 * (uninitialised is fine: they are filled on first use), `fill` the fill
 * they take then, built at the same rate and kept by the caller too. */
void le_meld_osc_init(le_meld_osc* o, float rate, uint32_t seed, float (*loop)[LE_MELD_LOOP_MAX],
                      const le_meld_nl_fill* fill);

/* Selects `type` (LE_MELD_OSC_*). Its state starts afresh and its macros
 * jump to their targets. */
void le_meld_osc_set_type(le_meld_osc* o, int32_t type);

/* Sets the frequency (Hz, its note number and the pitch ratio the
 * engine applied apart from the note: detune and continuous Pitch, which
 * Chord applies to its own notes) and the macros (0..1). The macros ramp
 * to their new values over 5 ms. */
void le_meld_osc_set(le_meld_osc* o, float hz, float note, float ratio, float m1, float m2);

/* Jumps the macros to their targets (a note start). */
void le_meld_osc_snap(le_meld_osc* o);

/* Note start: resets the phase to `phase` (0..1), as each type does. */
void le_meld_osc_reset(le_meld_osc* o, float phase);

/* A restart in place (a new key on a playing voice, not legato): as in
 * Live's Meld, the engine calls the oscillator's retrigger and not its
 * note start, so the phase runs on. */
void le_meld_osc_retrigger(le_meld_osc* o);

/* One output sample at the host rate. */
float le_meld_osc_tick(le_meld_osc* o);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_MELD_OSC_H */
