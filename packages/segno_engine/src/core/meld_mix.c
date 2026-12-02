/*
 * meld_mix.c — a Meld voice copy's output stage (meld_mix.h).
 */
#include "meld_mix.h"

#include <math.h>
#include <string.h>

#include "meld_dsp.h"

/* The tone filter's corner frequencies in radians per second: 2 pi 20 Hz
 * times 2^(10 x), x the tone's distance into its half: log2(2 pi 20) =
 * 6.9734244 and 10 octaves */
#define MX_LOG2_W20 6.97342443f
#define MX_OCTAVES 10.0f
#define MX_W20 125.663712f
#define MX_W20480 128679.641f

/* 2 tan(w / (2 rate)) through the rational tangent, w / rate at most
 * 3.13373876. */
static float mx_coef(float w, float rate) {
  const float x = fminf(w / rate, 3.13373876f) * 0.5f;
  const float x2 = x * x;
  const float n = x * fmaf(x2, -0.0965246111f, 0.999999464f);
  const float d = fmaf(fmaf(x2, 0.0099818781f, -0.429867268f), x2, 1.0f);
  const float t = n / d;
  return t + t;
}

/* A new target for every lane: len - 1 steps unless every lane is
 * already there. */
static void mx_ramp_to(le_meld_mix_ramp* r, const float* target, int32_t len) {
  int same = 1;
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) {
    r->target[k] = target[k];
    if (target[k] != r->cur[k]) same = 0;
  }
  if (len < 2 || same) {
    memcpy(r->cur, r->target, sizeof(r->cur));
    r->left = 0;
    return;
  }
  r->left = len - 1;
  const float n = (float)(len - 1);
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) r->step[k] = (target[k] - r->cur[k]) / n;
}

/* The step after a sample has read the values (not fused). */
static void mx_ramp_tick(le_meld_mix_ramp* r) {
  if (r->left == 0) return;
  r->left--;
  const float n = (float)r->left;
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) r->cur[k] = r->target[k] - r->step[k] * n;
}

static void mx_ramp_snap_engine(le_meld_mix_ramp* r, int32_t e) {
  for (int k = e; k < LE_MELD_MIX_LANES; k += 2) {
    r->cur[k] = r->target[k];
    r->step[k] = 0.0f;
  }
}

/* The drive's soft clip: tanh twice, each tanh(|u|) as (1 - e) / (1 + e)
 * with e = 2^(-|u| 2 / ln 2) from the polynomial power of two, the sign
 * put back from u. */
static float mx_tanh(float u) {
  const float e = mm_exp2(-(fabsf(u) * 2.88539004f));
  return copysignf((1.0f - e) / (e + 1.0f), u);
}

static float mx_clip(float u) { return mx_tanh(mx_tanh(u)); }

/* The drive's bias, 0.0025 before the clip, and what the clip makes of it
 * alone (drive_bias). */
#define MX_DRIVE_BIAS 0.00249999994f

/* The limiter's settings: threshold 0 dB, ratio 1e-6 (a limiter), attack
 * 5 ms, release 250 ms, makeup x1. Live's Meld starts from -6 dB, 0.25,
 * 10 ms and 100 ms but sets these before the copy runs. */
#define MX_LIM_THRESHOLD 0.0f
#define MX_LIM_RATIO 9.99999997e-07f
#define MX_LIM_ATTACK 0.00499999989f
#define MX_LIM_RELEASE 0.25f
#define MX_LIM_MAKEUP 1.0f

/* A one-pole coefficient for a time of t seconds: 1 - 2^(-1 / (t rate)
 * log2 e), through the rounded power of two */
static float mx_pole(float t, float rate) {
  return -mm_exp2m1_near((-1.0f / fmaxf(t * rate, 9.99999997e-07f)) * 1.44269502f);
}

static void mx_tone(le_meld_mix* m) {
  float lp[LE_MELD_MIX_LANES], hp[LE_MELD_MIX_LANES];
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) {
    const float t = m->tone[k & 1];
    const float wl = t >= 0.0f ? MX_W20480 : mm_exp2(MX_LOG2_W20 + MX_OCTAVES * (t + 1.0f));
    const float wh = t <= 0.0f ? MX_W20 : mm_exp2(MX_LOG2_W20 + MX_OCTAVES * t);
    lp[k] = mx_coef(wl, m->rate);
    hp[k] = mx_coef(wh, m->rate);
  }
  mx_ramp_to(&m->lp, lp, m->len);
  mx_ramp_to(&m->hp, hp, m->len);
}

/* The gains: (volume x pan) x the Volume target. */
static void mx_gains(le_meld_mix* m) {
  float g[LE_MELD_MIX_LANES];
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) {
    const int e = k & 1, ch = k >> 1;
    g[k] = m->volume[e] * m->pan[e][ch] * m->vmod[e];
  }
  mx_ramp_to(&m->gain, g, m->len);
}

void le_meld_mix_init(le_meld_mix* m, float rate) {
  memset(m, 0, sizeof(*m));
  m->rate = rate;
  m->len = (int32_t)(rate * 0.005f);
  for (int e = 0; e < 2; ++e) {
    m->volume[e] = 1.0f;
    m->vmod[e] = 1.0f;
    m->pan[e][0] = m->pan[e][1] = 0.70710677f;
  }
  /* a new copy's coefficients ramp from 0; a copy renders only after an
   * engine start has snapped them, so they start at their values */
  mx_tone(m);
  memcpy(m->lp.cur, m->lp.target, sizeof(m->lp.cur));
  memcpy(m->hp.cur, m->hp.target, sizeof(m->hp.cur));
  m->lp.left = m->hp.left = 0;
  mx_gains(m);
  /* the drive's initial state: both gains 1, dry; the first amount set
   * (any) applies */
  mm_ramp_jump(&m->drive_in, 1.0f);
  mm_ramp_jump(&m->drive_out, 1.0f);
  mm_ramp_jump(&m->drive_wet, 0.0f);
  m->drive = NAN;
  m->drive_bias = mx_clip(MX_DRIVE_BIAS);
  m->lim_attack = mx_pole(MX_LIM_ATTACK, rate);
  m->lim_release = mx_pole(MX_LIM_RELEASE, rate);
}

/* Input gain 18 x amount dB, output gain 1.31303 x -8 x amount dB, wet
 * 4 x amount up to 1 (full from a quarter). */
void le_meld_mix_set_drive(le_meld_mix* m, float amount) {
  if (amount == m->drive) return;
  m->drive = amount;
  mm_ramp_to(&m->drive_in, mm_db_gain(amount * 18.0f), m->len);
  mm_ramp_to(&m->drive_out, mm_db_gain(amount * -8.0f) * 1.31303f, m->len);
  mm_ramp_to(&m->drive_wet, fminf(fmaxf(amount, 0.0f), 0.25f) * 4.0f, m->len);
}

void le_meld_mix_set_limiter(le_meld_mix* m, int32_t on) { m->limiter = on; }

void le_meld_mix_note(le_meld_mix* m) { m->lim_gain[0] = m->lim_gain[1] = 0.0f; }

void le_meld_mix_set_tone(le_meld_mix* m, int32_t e, float tone) {
  m->tone[e & 1] = tone;
  mx_tone(m);
}

/* dB to gain as 2^(dB / 20 log2 10). */
void le_meld_mix_set_volume(le_meld_mix* m, int32_t e, float db) {
  m->volume[e & 1] = mm_exp2(db * 0.0500000007f * 3.32192802f);
  mx_gains(m);
}

/* The pan's sine law: sin((1 -+ pan) pi / 4) through the polynomial of
 * Meld's sine (mm_sin). */
static float mx_sin_poly(float t) {
  const float t2 = t * t;
  float c = fmaf(t2, -0.000182845673f, 0.00830482505f);
  c = fmaf(t2, c, -0.166649491f);
  c = fmaf(t2, c, 0.999998331f);
  return t * c;
}

void le_meld_mix_set_pan(le_meld_mix* m, int32_t e, float pan) {
  m->pan[e & 1][0] = mx_sin_poly((1.0f - pan) * 0.785398185f);
  m->pan[e & 1][1] = mx_sin_poly((pan + 1.0f) * 0.785398185f);
  mx_gains(m);
}

void le_meld_mix_set_vmod(le_meld_mix* m, int32_t e, float gain) {
  m->vmod[e & 1] = gain;
  mx_gains(m);
}

void le_meld_mix_start(le_meld_mix* m, int32_t e) {
  mx_ramp_snap_engine(&m->gain, e);
  mx_ramp_snap_engine(&m->lp, e);
  mx_ramp_snap_engine(&m->hp, e);
  for (int k = e; k < LE_MELD_MIX_LANES; k += 2) m->lp_s[k] = m->hp_s[k] = 0.0f;
  if (e == 0) {
    /* engine A's start */
    mm_ramp_snap(&m->drive_in);
    mm_ramp_snap(&m->drive_out);
    mm_ramp_snap(&m->drive_wet);
  }
}

/* The drive on both channels: the wet share steps every sample; while it
 * is 0 the signal passes and the gains hold. Otherwise the input times its
 * gain plus the bias, soft clipped, less the clipped bias, times the
 * output gain, mixed with the dry signal by the wet share. Each value is
 * the one before its step. */
static void mx_drive(le_meld_mix* m, float* ch) {
  const float w = m->drive_wet.cur;
  mm_ramp_tick(&m->drive_wet);
  if (!(w > 0.0f)) return;
  const float gin = m->drive_in.cur;
  mm_ramp_tick(&m->drive_in);
  const float gout = m->drive_out.cur;
  mm_ramp_tick(&m->drive_out);
  for (int c = 0; c < 2; ++c) {
    const float y = mx_clip(ch[c] * gin + MX_DRIVE_BIAS);
    ch[c] = (1.0f - w) * ch[c] + ((y - m->drive_bias) * gout) * w;
  }
}

/* The limiter on both channels, from the sample's own level: its dB
 * (mm_log2, the level at least 1e-6) over the threshold sets a target
 * gain of over x (ratio - 1) dB; the gain moves toward it by the attack
 * coefficient while above it, by the release's otherwise, and the sample
 * is scaled by the makeup times 2^(gain / 20 log2 10). */
static void mx_limit(le_meld_mix* m, float* ch) {
  for (int c = 0; c < 2; ++c) {
    const float db = mm_log2(fmaxf(fabsf(ch[c]), 9.99999997e-07f)) * 0.30103001f * 20.0f;
    const float target = fmaxf(db - MX_LIM_THRESHOLD, 0.0f) * (MX_LIM_RATIO + -1.0f);
    const float g = m->lim_gain[c];
    const float k = g > target ? m->lim_attack : m->lim_release;
    m->lim_gain[c] = target * k + g * (1.0f - k);
    ch[c] = ch[c] * (MX_LIM_MAKEUP * mm_db_gain(m->lim_gain[c]));
  }
}

/* One sample of the stage. The tone filter, per lane: v = G (x - s) with
 * G = g / (g + 2), the output s + v, the state (s + v) + v; the high-pass
 * is the low-pass's output minus a second low-pass of it. The coefficients and gains a
 * sample reads are the ones before that sample's ramp step. */
void le_meld_mix_tick(le_meld_mix* m, float a, float b, float* left, float* right) {
  const float in[LE_MELD_MIX_LANES] = {a, b, a, b};
  float out[LE_MELD_MIX_LANES];
  float y1[LE_MELD_MIX_LANES];
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) {
    const float g = m->lp.cur[k];
    const float v = g / (g + 2.0f) * (in[k] - m->lp_s[k]);
    y1[k] = m->lp_s[k] + v;
    m->lp_s[k] = m->lp_s[k] + (v + v);
  }
  mx_ramp_tick(&m->lp);
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) {
    const float g = m->hp.cur[k];
    const float v = g / (g + 2.0f) * (y1[k] - m->hp_s[k]);
    const float y2 = m->hp_s[k] + v;
    m->hp_s[k] = m->hp_s[k] + (v + v);
    out[k] = y1[k] - y2;
  }
  mx_ramp_tick(&m->hp);
  for (int k = 0; k < LE_MELD_MIX_LANES; ++k) out[k] = m->gain.cur[k] * out[k];
  mx_ramp_tick(&m->gain);
  /* the sum: lanes 0 and 1 both carry the left, 2 and 3 the right */
  float ch[2] = {out[0] + out[1], out[2] + out[3]};
  mx_drive(m, ch);
  if (m->limiter) mx_limit(m, ch);
  *left = ch[0];
  *right = ch[1];
}
