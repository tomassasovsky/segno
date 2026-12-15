/*
 * meld_mix.h — the output stage of one Meld voice copy (SEG-109): each
 * engine's tone filter, volume and pan, the sum of the two engines, then
 * the copy's drive and limiter.
 *
 * Like Live 12.2.7's Meld, the stage runs four lanes wide (A left, B left,
 * A right, B right) once per sample of the copy, with setters for each
 * engine's tone, volume, pan and the Volume target's gain. The drive comes
 * after the sum, and the limiter is a gain computer at the end of the
 * sample, switched and set up per copy. Pure and real-time safe.
 */
#ifndef SEGNO_MELD_MIX_H
#define SEGNO_MELD_MIX_H

#include <stdint.h>

#include "meld_dsp.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Four lanes: engine A left, engine B left, engine A right, engine B
 * right. A lane's engine is lane & 1. */
#define LE_MELD_MIX_LANES 4

/* Values that move linearly to their targets over the stage's 5 ms, all
 * lanes on one counter. */
typedef struct le_meld_mix_ramp {
  float cur[LE_MELD_MIX_LANES], target[LE_MELD_MIX_LANES], step[LE_MELD_MIX_LANES];
  int32_t left;
} le_meld_mix_ramp;

typedef struct le_meld_mix {
  float rate;
  int32_t len; /* the ramps' length: 5 ms in samples */
  /* the tone filter: a one-pole low-pass, then a one-pole high-pass made
   * from a second low-pass's remainder; their 2 tan(w / 2) coefficients */
  le_meld_mix_ramp lp, hp;
  float lp_s[LE_MELD_MIX_LANES], hp_s[LE_MELD_MIX_LANES];
  float tone[2];
  /* the gains: volume x pan x the Volume target, per lane */
  le_meld_mix_ramp gain;
  float volume[2], pan[2][2], vmod[2];
  /* the drive: its input gain, output gain and wet share, each ramping
   * over the 5 ms; the amount they were set from */
  mm_ramp drive_in, drive_out, drive_wet;
  float drive;
  float drive_bias; /* the soft clip of the bias alone */
  /* the limiter: on or off, its attack and release coefficients and its
   * gain (dB) per channel */
  int32_t limiter;
  float lim_attack, lim_release;
  float lim_gain[2];
} le_meld_mix;

void le_meld_mix_init(le_meld_mix* m, float rate);

/* Engine e's tone (-1..1: low-pass below 0, high-pass above), volume (dB),
 * pan (-1..1) and the Volume target's gain. Each ramps over 5 ms. */
void le_meld_mix_set_tone(le_meld_mix* m, int32_t e, float tone);
void le_meld_mix_set_volume(le_meld_mix* m, int32_t e, float db);
void le_meld_mix_set_pan(le_meld_mix* m, int32_t e, float pan);
void le_meld_mix_set_vmod(le_meld_mix* m, int32_t e, float gain);

/* The device's Drive (0..1): its three values ramp over 5 ms. A repeat of
 * the amount the stage already has does nothing. */
void le_meld_mix_set_drive(le_meld_mix* m, float amount);

/* The device's Limiter switch. */
void le_meld_mix_set_limiter(le_meld_mix* m, int32_t on);

/* A note starts on the copy: the limiter's gain returns to 0 dB. */
void le_meld_mix_note(le_meld_mix* m);

/* Engine e starts: its lanes jump to their targets and its filter states
 * clear; engine A's start also takes the drive to its targets. */
void le_meld_mix_start(le_meld_mix* m, int32_t e);

/* One sample: the engines' outputs in, the copy's left and right out,
 * after the drive and the limiter. */
void le_meld_mix_tick(le_meld_mix* m, float a, float b, float* left, float* right);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_MELD_MIX_H */
