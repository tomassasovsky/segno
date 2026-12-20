/*
 * ableton_env.h — the parts Operator and the sample player share (SEG-109):
 * the ADSR envelope with its slopes and loop modes, the 2^x table, the
 * LFO's shapes, and the Clean state-variable filter section. See
 * ableton_env.c.
 */
#ifndef SEGNO_ABLETON_ENV_H
#define SEGNO_ABLETON_ENV_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
  LE_ENV_ATTACK = 0,
  LE_ENV_DECAY,
  LE_ENV_LOOP,
  LE_ENV_SUSTAIN,
  LE_ENV_RELEASE,
  LE_ENV_FADE,
  LE_ENV_OFF
};
enum { LE_ENV_LOOP_NONE = 0, LE_ENV_LOOP_LOOP, LE_ENV_LOOP_BEAT, LE_ENV_LOOP_SYNC, LE_ENV_LOOP_TRIGGER };

/* One envelope: the shared ADSR engine. The linear and one-pole segments
 * run as y <- a + b y each sample; the curved one reads a shape table. */
typedef struct le_env {
  int32_t state;   /* LE_ENV_* */
  int32_t timer;   /* samples until the state ends, -1: none */
  int32_t since;   /* steps since the state began */
  int32_t fresh;   /* an event envelope's state set at this tick's sample, before it */
  int32_t curved;  /* the curved generator */
  int32_t auto_curve; /* each state picks its generator: the recurrence for a
                       * slope of exactly 0 or 1, the curve for any other */
  int32_t early;   /* its release ends at -60 dB of its scale */
  float scale;     /* every level is multiplied by it */
  float y, a, b;   /* linear and one-pole */
  uint32_t cphase; /* curved: 30-bit position in the shape */
  int32_t cinc, cshape;
  double cbase, cslope, cscale;
  double repeat;   /* Beat and Sync: samples to the next retrigger, < 0 none */
  float fvel, fglob, fmod; /* the time factors: velocity, EnvTime and key, a modulation */
  float res;       /* samples a step: 1, or the modulation tick for an event envelope */
} le_env;

/* One envelope's stored fields. */
typedef struct le_env_par {
  float at, al, as, dt, dl, ds, sl, rt, rl, rs, lt, tvel;
  int32_t loop, repeat;
} le_env_par;

/* Builds the shared tables: once a process, from any device's init. */
void le_env_tables(void);

/* 2^x through the table (x within -32..32), read linearly or cubic. */
float le_exp2_linear(float x);
float le_exp2_cubic(float x);
/* The cubic between table points a, b, c, e at fraction f. */
float le_cubic4(float a, float b, float c, float e, float f);
/* The LFO's shapes (0 Sine, 1 Square, 2 Triangle, 3 Saw Up, 4 Saw Down):
 * 512 points and a guard. */
const float* le_lfo_shape(int32_t type);

/* A step count as an int32, truncated toward zero, held within int32. */
int32_t le_env_steps(float n);
float le_env_length(const le_env* e, const le_env_par* p, int32_t state, float rate_ms);
void le_env_curve_aim(le_env* e, float slope, float target, float n);
float le_env_curve_tick(le_env* e);
void le_env_hold(le_env* e);
void le_env_set(le_env* e, const le_env_par* p, int32_t state, int from_current, float rate_ms);
int le_env_end(le_env* e, const le_env_par* p, float rate_ms);
int le_env_reaim(le_env* e, const le_env_par* p, float res, float gone, float rate_ms);
int le_env_rescale(le_env* e, const le_env_par* p, float scale, float rate_ms);
void le_env_note_on(le_env* e, const le_env_par* p, float rate_ms, double clock, float bpm,
                    int32_t rate);
void le_env_note_off(le_env* e, const le_env_par* p, float rate_ms);
void le_env_steal(le_env* e, const le_env_par* p, float rate_ms);
int le_env_due(le_env* e, const le_env_par* p, float rate_ms, float bpm, int32_t rate);
void le_env_step(le_env* e);
float le_env_event(le_env* e, const le_env_par* p, float rate_ms, float bpm, int32_t rate);
/* The velocity time factor: 2^((vel - 70) TimeVelScale% 8 / -127). */
float le_env_fvel(float tvel_pct, float vel127);

/* The Clean filter: one 12 dB section (st = band, low, previous input),
 * the morph's three weights (low, band, high) and the output a type picks. */
void le_clean_tick(float* st, float x, float g, float k, float* lo, float* bp, float* hp);
void le_morph_weights(float m, float* w);
float le_clean_pick(int32_t type, const float* w, float l, float b, float h);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ABLETON_ENV_H */
