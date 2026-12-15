/* The Looper X Vocal Tuner Rack's Harmonizer (SEG-85): one or two voices
 * sung along with the input, each a diatonic interval away from the note
 * the singer holds (Scale) or on the notes of a chord (Auto).
 *
 * A detector finds the sung period: the input is levelled, band-limited
 * and low-passed, its autocorrelation is taken over 400 samples at lags
 * from 68 to 720, and the period is the median of the last three peaks.
 * The period gives the note, the note and the key (or the chord) give
 * each voice's target, and the target gives the spacing of the voice's
 * grains.
 *
 * A voice is a grain shifter: every target period it starts one of twelve
 * grains, a window two or more sung periods long read from the input. The
 * grain's own read speed moves the formants and not the pitch, which is
 * what Gender does. The voices pass their own filters and delay, then one
 * three-band equaliser, then a delay per side that wanders at random and
 * spreads them in stereo.
 *
 * The lead is the dry input, 17 ms late to line up with the voices.
 *
 * Every operation runs in float32 in a fixed order, as on the Looper X at
 * 48 kHz, with one departure: there the detector stops hearing new input
 * shortly after the effect loads, so its harmonies do not follow the
 * singer. Here the detector keeps listening, and a leap to the same note
 * in another octave moves the voices as any new note does. */
#ifndef ENGINE_FX_LX_HARMONIZER_H
#define ENGINE_FX_LX_HARMONIZER_H

#include <stdint.h>

#define LE_LX_HARM_MAX_RATE 192000
#define LE_LX_HARM_VOICES 2
#define LE_LX_HARM_GRAINS 12
/* Line lengths, in samples at the highest rate (48 kHz lengths x 4). */
#define LE_LX_HARM_INPUT_LEN (7502 * 4)
#define LE_LX_HARM_LEAD_LEN (832 * 4)
#define LE_LX_HARM_WANDER_LEN (1928 * 4)
#define LE_LX_HARM_DET_IN_LEN (440 * 4)
#define LE_LX_HARM_DET_LEN (72 * 4)
/* The detector's low-pass: 41 taps, 21 distinct. */
#define LE_LX_HARM_FIR 41
#define LE_LX_HARM_FIR_HALF 21
/* The autocorrelation's lags. */
#define LE_LX_HARM_LAGS 164

/* What picks a voice's note. */
enum { LE_LX_HARM_AUTO = 0, LE_LX_HARM_SCALE = 1 };
#define LE_LX_HARM_SCALES 9
#define LE_LX_HARM_AUTO_PITCHES 7
#define LE_LX_HARM_SCALE_PITCHES 14

typedef struct le_lx_harm_voice_params {
  int32_t on;
  /* The interval, highest first: Auto's +12 +7 +4 0 -4 -7 -12, or
   * Scale's +12 +10 +9 +7 +5 +4 +2 and the same down. */
  int32_t pitch;
  float volume; /* linear */
  float gender; /* 0..1, 0.5 neutral */
  float pan;    /* 0..1, 0.5 centre */
  float delay_ms;
} le_lx_harm_voice_params;

typedef struct le_lx_harm_params {
  int32_t mode;  /* LE_LX_HARM_AUTO or LE_LX_HARM_SCALE */
  int32_t key;   /* 0 = A .. 11 = G# */
  int32_t scale; /* 0 .. LE_LX_HARM_SCALES - 1 */
  /* Auto's chord: 3 x root (0 = A) + 0 major, 1 minor, 2 suspended. */
  int32_t chord;
  int32_t stereo;
  float lead, harmony;        /* linear */
  float low, mid, high;       /* linear gains */
  float low_hz, mid_hz, high_hz;
  le_lx_harm_voice_params voice[LE_LX_HARM_VOICES];
} le_lx_harm_params;

/* A second-order section: {a1, a2, b0, b1, b2}. */
typedef struct le_lx_harm_section {
  float a1, a2, b0, b1, b2;
} le_lx_harm_section;
typedef struct le_lx_harm_mem {
  float w1, w2;
} le_lx_harm_mem;

/* A value that moves to its target over an eighth of a second, one step
 * per control block. */
typedef struct le_lx_harm_glide {
  float target, value, last;
  int32_t left, moving;
} le_lx_harm_glide;

/* A read position that crossfades to a new delay over 0.2 s. */
typedef struct le_lx_harm_tap {
  int32_t delay, target;
  float mix;
  int32_t fading;
} le_lx_harm_tap;

typedef struct le_lx_harm_grain {
  float phase; /* -1 .. 1, where 1 is finished */
  float step, start, drift;
} le_lx_harm_grain;

typedef struct le_lx_harm_voice {
  /* Which rule picks the note, and the interval's own tables. */
  int32_t scale, unison, pitch;
  int32_t last_note;
  float formant, gender;
  float rate;   /* minus the target's period, in samples */
  float spacing; /* the same, smoothed */
  float since;  /* samples since the last grain */
  float pos;    /* the next grain's place in the sung period */
  int32_t next;
  le_lx_harm_grain grain[LE_LX_HARM_GRAINS];
  float sung; /* the filters' input */
  le_lx_harm_section highpass;
  le_lx_harm_mem hp[2], lp[4];
  int32_t delay;
  le_lx_harm_tap tap;
  float gain_l, gain_r;
} le_lx_harm_voice;

/* The delay that wanders: it draws a new length at random times and
 * crossfades to it. */
typedef struct le_lx_harm_wander {
  float line[LE_LX_HARM_WANDER_LEN];
  int32_t head, delay, target, wait, fade;
} le_lx_harm_wander;

typedef struct le_lx_harm_detector {
  int16_t in[LE_LX_HARM_DET_IN_LEN];
  int32_t in_head;
  le_lx_harm_tap tap;
  float level, low_level, high_level;
  /* Band limits: a 30 Hz high-pass, two 20 kHz low-passes and a 100 Hz
   * high-pass, whose coefficients are {pole, gain}. */
  float hp30, hp100;
  le_lx_harm_mem band[2], mid[2], high[2];
  float fir[LE_LX_HARM_FIR];
  int32_t fir_pos;
  float line[LE_LX_HARM_DET_LEN];
  int32_t head;
  /* The autocorrelation: two box-averaged streams, one [lag_min] behind,
   * and the sums per lag, a quarter of the lags per sample. */
  float sum, sum_late, avg, avg_late;
  float past[LE_LX_HARM_LAGS];
  float acc[LE_LX_HARM_LAGS];
  int32_t pos, part, wait, step;
  float tilt;
  int32_t started, heard, checks;
  float lag;
  float last[3];
  int32_t next;
  float median;
  float mid_power, low_power;
  float period, tracked;
  int32_t note;
} le_lx_harm_detector;

typedef struct le_lx_harm {
  le_lx_harm_params p;
  float fs, ratio; /* ratio: fs / 48 kHz */
  /* Lengths and coefficients at this rate. */
  int32_t input_len, lead_len, line_len, wander_len, det_in_len, det_len;
  int32_t lead_delay, grain_delay, det_delay;
  int32_t lag_min, lag_step, det_wait;
  int32_t block, wander_fade;
  float delay_max, wander_max, fade_step, period_min, lag_valid;
  float attack, release, spacing_keep, spacing_take;
  int32_t glide_steps;
  float glide_keep, glide_take;
  le_lx_harm_section lp20k, hp1500, hp150, split_lp, split_hp;
  float hp30[2], hp100[2];
  float taps[LE_LX_HARM_FIR_HALF];

  int32_t tick; /* samples into the control block */
  uint32_t rng;
  float input[LE_LX_HARM_INPUT_LEN];
  int32_t input_head;
  float lead[LE_LX_HARM_LEAD_LEN];
  int32_t lead_head, lead_want;
  le_lx_harm_tap lead_tap;
  le_lx_harm_detector det;
  int32_t line_head, line_filled; /* the voices' delay lines */
  float chord_rate; /* the last target's period, shared by the voices */
  int32_t note, chord, retune;
  int32_t in_scale[12];
  le_lx_harm_mem top[4]; /* the voices' shared top band */
  le_lx_harm_voice voice[LE_LX_HARM_VOICES];
  le_lx_harm_glide gain[2], eq_gain[3], eq_hz[3];
  le_lx_harm_glide volume[LE_LX_HARM_VOICES], pan[LE_LX_HARM_VOICES];
  le_lx_harm_section eq[3];
  le_lx_harm_mem eq_mem[2][3];
  le_lx_harm_wander wander[2];
} le_lx_harm;

/* Starts silent at [p], its random delays drawn from [seed]. [fs] is at
 * most LE_LX_HARM_MAX_RATE. */
void le_lx_harm_prepare(le_lx_harm* h, float fs, const le_lx_harm_params* p,
                        uint32_t seed);
/* Takes [p]; gains, pans and the equaliser glide there. */
void le_lx_harm_set(le_lx_harm* h, const le_lx_harm_params* p);
/* [n] frames of [l] and [r] in place. [line] is each voice's delay line,
 * le_lx_harm_line_len(fs) long. They need no clearing: what was there
 * before le_lx_harm_prepare reads as silence. */
void le_lx_harm_process(le_lx_harm* h, int16_t* const line[LE_LX_HARM_VOICES],
                        float* l, float* r, int n);
/* Two seconds: a Voice Delay stops there. */
int le_lx_harm_line_len(float fs);
/* The frames the lead is late at [fs] with no Voice Delay. */
int le_lx_harm_latency(float fs);

#endif
