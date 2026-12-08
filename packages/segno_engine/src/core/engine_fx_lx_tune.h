/* The Looper X Vocal Tuner's Smart Tune (SEG-132): a pitch corrector that
 * matches the Looper X sample for sample.
 *
 * It sums the two input sides, takes out DC, and keeps the last 0.1 s.
 * Every four samples it also keeps a low-passed, decimated copy, which the
 * pitch search reads. At each grain it finds the period (a coarse search
 * over the Audio Type's range, a fine one around its peaks, a check of the
 * period's halves, thirds and quarters, then a sample-accurate AMDF and a
 * parabola), decides whether the voice is voiced (Tracking), and works out
 * how far the pitch is from the nearest note of the scale (Scale Root,
 * Scale Type, Reference). The correction glides there at the Speed. A
 * grain is one period cut from the history and replayed at the corrected
 * rate; the next grain crossfades in. An 8 kHz low-pass smooths the
 * output, which goes to both sides.
 *
 * Every operation runs in float32 in a fixed order, and the exponential,
 * the logarithm and the sine and cosine round as on the Looper X
 * (engine_fx_lx_math.c): that is what holds the match to the bit.
 *
 * Switching the Smart Tune off and on again keeps some state:
 * `le_lx_tune_reset` clears what the Looper X clears at that switch and
 * nothing else. The buffers hold what it needs at LE_LX_TUNE_MAX_RATE. */
#ifndef ENGINE_FX_LX_TUNE_H
#define ENGINE_FX_LX_TUNE_H

#include <stdint.h>

#define LE_LX_TUNE_MAX_RATE 192000
/* 0.1 s of history, plus two guard samples. */
#define LE_LX_TUNE_LINE (LE_LX_TUNE_MAX_RATE / 10 + 2)
/* The same at a quarter of the rate. */
#define LE_LX_TUNE_DEC (LE_LX_TUNE_MAX_RATE / 40 + 2)
/* A grain is at most one period of the lowest Audio Type (under
 * 0.0164 s) plus its 1 ms crossfade. */
#define LE_LX_TUNE_GRAIN (LE_LX_TUNE_MAX_RATE / 50 + 2)
/* One search score per decimated lag up to the longest period (fs / 220)
 * and the search's stride past it. */
#define LE_LX_TUNE_LAGS (LE_LX_TUNE_MAX_RATE / 200 + 20)

/* The controls, each 0..1 as the Looper X takes them. */
enum {
  LE_LX_TUNE_SPEED,     /* 1..1000 ms, exponential */
  LE_LX_TUNE_TRACKING,  /* Unworried, Default, Selective, Picky, Blind */
  LE_LX_TUNE_RANGE,     /* the Audio Type: Very Low .. Very High */
  LE_LX_TUNE_KEY,       /* the Scale Root, C .. B */
  LE_LX_TUNE_SCALE,     /* the Scale Type, Major .. Root */
  LE_LX_TUNE_REFERENCE, /* 420..460 Hz */
  LE_LX_TUNE_PARAMS
};

/* A grain: one stretch of the history, read at a rate and looped, its
 * start crossfaded with what follows its end. */
typedef struct le_lx_tune_grain {
  int32_t len;    /* samples in the loop; 0 = nothing to play */
  int32_t fade;   /* the loop's crossfade, samples */
  float pos;      /* where it reads */
  float step;     /* how fast it reads */
  float freq;     /* the pitch it was cut at, Hz */
  int32_t voiced; /* whether it was cut from a voiced stretch */
  int32_t looped; /* it has gone round once */
  float buf[LE_LX_TUNE_GRAIN];
} le_lx_tune_grain;

/* One lag of the pitch search: its score, and whether it is a peak. */
typedef struct le_lx_tune_lag {
  float score;
  int32_t peak;
} le_lx_tune_lag;

typedef struct le_lx_tune {
  float p[LE_LX_TUNE_PARAMS];
  float fs;
  /* The settings, as the controls set them. */
  float retune_ms;       /* the Speed */
  float retune_ms_start; /* the Speed while a note starts */
  float voiced_on;       /* the score a pitch needs to count as voiced */
  float voiced_hold;     /* and to count as voiced at once */
  int32_t voiced_need;   /* voiced grains before the correction starts */
  int32_t range;
  int32_t range_changed;
  int32_t key; /* (Scale Root + 3) mod 12: semitones above A */
  int32_t scale;
  float ref_hz;
  /* The period bounds in decimated samples: the Audio Type's (longest,
   * shortest), and the bounds the search uses now, which close in around
   * a voiced pitch and glide back out. */
  float per_max_tgt, per_min_tgt;
  float per_max, per_min;
  /* The input: two one-pole DC blocks, then the history, written
   * backwards. */
  float hp_coef, hp[2];
  float line[LE_LX_TUNE_LINE];
  int32_t line_len, line_pos;
  /* The decimated copy: four samples summed, two one-pole low-passes, its
   * own history. */
  float quad[4];
  int32_t nquad;
  float lp_coef, lp[2];
  float dec[LE_LX_TUNE_DEC];
  int32_t dec_len, dec_pos;
  /* The pitch search: the lag widths that pick its stride, its scores. */
  int32_t stride_lag[5];
  le_lx_tune_lag lags[LE_LX_TUNE_LAGS];
  /* How far back in the history the next grain is cut, its usual value,
   * and the margin it keeps from the newest sample (1 ms). */
  float mark, mark_max;
  int32_t margin;
  int32_t voiced_count;
  /* The two grains: the one playing and the one fading out. */
  le_lx_tune_grain grain[2];
  int32_t cur, prev;
  float fade_pos, fade_step;
  int32_t hop_left, hop; /* samples to the next grain, and between two */
  float hop_scale;       /* the last period's fractional part, as a ratio */
  /* The correction: the shift (semitones) now, how long the note has
   * been held (ms), the note offset last aimed for. */
  float shift;
  float held_ms;
  float last_aim;
  /* The output's 8 kHz low-pass. */
  float b0, b1, b2, a1, a2;
  float w1, w2;
} le_lx_tune;

/* Sets the rate and the controls ([p], LE_LX_TUNE_PARAMS of them) and
 * clears everything. */
void le_lx_tune_prepare(le_lx_tune* t, float fs, const float* p);
/* What the Looper X clears when the Smart Tune is switched back on. */
void le_lx_tune_reset(le_lx_tune* t);
void le_lx_tune_set(le_lx_tune* t, int param, float v);
/* The frames the output lags the input at [fs] for Audio Type
 * [audio_type] (0..1): how far back in the history a grain is cut
 * (mark_max). */
int le_lx_tune_latency(float fs, float audio_type);

/* [n] frames of [l] and [r] in place. */
void le_lx_tune_process(le_lx_tune* t, float* l, float* r, int n);

#endif
