/* The Looper X's LPF (SEG-123): its setup, its knobs and its frame. The
 * float operations run in a fixed order, and the output matches the
 * pedal's to the float floor. The frame's arithmetic keeps one temporary
 * (tNN) per intermediate value in that order; lad[] holds the ladder's
 * states and post[] the sections' and the DC blockers'. */
#include "engine_fx_lx_vf.h"

#include <math.h>
#include <string.h>

/* No fused multiply-adds: the kernel rounds every product, in a fixed
 * operation order, and a contracted build drifts off it an ulp at a
 * time. */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif


/* The LFO's cycles a beat at each rate position. */
static const float LE_LX_VF_RATES[LE_LX_VF_RATE_N] = {
    0.125f, 0.16666667163372040f, 0.20000000298023224f, 0.25f,
    0.33333334326744080f, 0.375f, 0.5f, 0.66666668653488159f, 0.75f, 1.0f,
    1.33333337306976318f, 1.5f, 2.0f, 2.66666674613952637f, 3.0f, 4.0f};

/* The knobs' defaults. */
static const float LE_LX_VF_DEFAULTS[LE_LX_VF_KNOBS] = {
    0.0f, 0.5f, 0.5f, 0.5f, 0.5f, 0.1f, 0.25f, 0.0f, 0.5f, 1.0f, 1.0f};

float le_lx_vf_default(int k) {
  return k >= 0 && k < LE_LX_VF_KNOBS ? LE_LX_VF_DEFAULTS[k] : 0.0f;
}

/* The cutoff knob in Hz: 20 Hz to 20 kHz on a log scale. */
static float le_lx_vf_hz(float v) {
  const float lr = logf(20000.0f / 20.0f);
  return expf(v * lr) * 20.0f;
}

/* The LFO's rate (synced: on the beat). */
static void le_lx_vf_rate(le_lx_vf* q, float v) {
  int idx = (int)((double)((float)(LE_LX_VF_RATE_N - 1) * v) + 0.5);
  if (idx > LE_LX_VF_RATE_N - 1) idx = LE_LX_VF_RATE_N - 1;
  if (idx < 0) idx = 0;
  float f = LE_LX_VF_RATES[idx];
  f = f + f;
  q->lfo_rate2 = f;
  f = q->bps * f;
  q->lfo_inc = (float)q->n * f;
}

void le_lx_vf_set(le_lx_vf* q, int k, float v) {
  if (k < 0 || k >= LE_LX_VF_KNOBS || k == LE_LX_VF_MODE ||
      k == LE_LX_VF_LFO_SYNC) {
    return;
  }
  q->knob[k] = v;
  switch (k) {
    case LE_LX_VF_CUTOFF: {
      const float f8 = q->inv_sr;
      const float hz = le_lx_vf_hz(v);
      const float f = f8 * 0.87270998954772949f * hz;
      q->g_set = f + f * f * 0.42599999904632568f;
      break;
    }
    case LE_LX_VF_RESONANCE:
      q->res = 0.05000000074505806f + v * 0.89999997615814209f;
      break;
    case LE_LX_VF_FAT:
      q->fat = v * v * 8.0f * v;
      break;
    case LE_LX_VF_ENV_DEPTH:
      q->env_depth = fabsf(v - 0.5f) * (v - 0.5f) * 8.0f;
      break;
    case LE_LX_VF_ATTACK: {
      float e = expf(4.0f - v * 6.0f);
      e = expf(e * -0.0010000000474974513f);
      q->att = 1.0f - e;
      break;
    }
    case LE_LX_VF_RELEASE: {
      float e = expf(4.0f - v * 6.0f);
      e = expf(e * -0.0010000000474974513f);
      q->rel = 1.0f - e;
      break;
    }
    case LE_LX_VF_LFO_DEPTH:
      q->lfo_depth = v * v * 16.0f;
      break;
    case LE_LX_VF_LFO_RATE:
      le_lx_vf_rate(q, v);
      break;
    case LE_LX_VF_DRIVE:
      q->drive_set = v * v;
      break;
    default:
      break;
  }
}

void le_lx_vf_tempo(le_lx_vf* q, double bps) {
  q->bps = (float)bps;
  le_lx_vf_rate(q, q->knob[LE_LX_VF_LFO_RATE]);
}

void le_lx_vf_init(le_lx_vf* q, float sr, double bps, const float* knob) {
  memset(q, 0, sizeof(*q));
  for (int k = 0; k < LE_LX_VF_KNOBS; ++k) {
    q->knob[k] = knob != NULL ? knob[k] : LE_LX_VF_DEFAULTS[k];
  }
  q->knob[LE_LX_VF_MODE] = LE_LX_VF_DEFAULTS[LE_LX_VF_MODE];
  q->knob[LE_LX_VF_LFO_SYNC] = LE_LX_VF_DEFAULTS[LE_LX_VF_LFO_SYNC];
  q->bps = (float)bps;
  /* The setup. */
  q->sr = sr;
  q->inv_sr = 1.0f / sr;
  q->out_glide = (1.0f / sr) * 32.0f;
  q->post[5] = 0.6092000007629395f;
  q->post[1] = 0.1550000011920929f;
  q->post[14] = 0.6092000007629395f;
  q->post[10] = 0.1550000011920929f;
  q->count = 1;
  q->phase = 0.0f;
  q->n = (int32_t)(sr * 0.0005000000237487257f + 0.5f);
  q->inv_n = 1.0f / (float)q->n;
  q->energy = 9.999999747378752e-05f;
  q->env = 9.999999747378752e-05f;
  q->sum_lp = 0.0f;
  q->sum_k = q->inv_sr * 3000.0f;
  q->dc_k = q->inv_sr * 150.0f;
  for (int k = 0; k < LE_LX_VF_KNOBS; ++k) le_lx_vf_set(q, k, q->knob[k]);
  q->g_glide = q->g_set;
  q->g_now = 0.44999998807907104f;
  q->drive = q->drive_set;
  q->xf = 0.0f;
}

/* Where the beat at [pos] puts the LFO, 0 to 2 (a phase of -1 to 1, plus
 * 1). Below beat 0 (a host's pre-roll) it carries on forward, the beat's
 * line continued, not mirrored. */
static double le_lx_vf_beat_phase(const le_lx_vf* q, double pos) {
  double d = fmod(1.0 + pos * (double)q->lfo_rate2, 2.0);
  if (d < 0.0) d += 2.0;
  return d;
}

void le_lx_vf_lock(le_lx_vf* q, double pos) {
  const double d = le_lx_vf_beat_phase(q, pos);
  q->phase = (float)d - 1.0f;
}

void le_lx_vf_block(le_lx_vf* q, double pos) {
  float incr = q->lfo_inc;
  /* The LFO's phase pulled toward the beat's. */
  const double d = le_lx_vf_beat_phase(q, pos);
  const float t0 = (float)d;
  float tgt = t0 - 1.0f;
  const float ph = q->phase;
  if (ph < 0.0f) {
    if (ph + 1.0f < tgt) tgt = t0 - 3.0f;
  } else {
    if (ph - 1.0f > tgt) tgt = t0 + 1.0f;
  }
  const float k = (float)q->n * (q->inv_sr * 4.0f);
  q->incr = incr + k * (tgt - ph);
  /* The drive's glide. */
  float dg = (q->drive_set - q->drive) * q->out_glide;
  if (fabsf(dg) < 9.999999974752427e-07f) {
    q->drive = q->drive_set;
    dg = 0.0f;
  }
  q->dg = dg;
  q->dc = 9.99999993922529e-09f;
  if (q->res > 0.8999999761581421f) {
    q->dc = 9.99999993922529e-09f + q->res * 9.999999747378752e-05f;
  }
}

void le_lx_vf_tick(le_lx_vf* q, float* l, float* r) {
  const float incr = q->incr;
  const float dg = q->dg;
  const float dc = q->dc;
  const float xinc = 0.0f;
  float t23 = 1.3333333730697632f;
  float t28 = q->res;
    float t38 = q->g_now, t26 = q->energy, t34, t16 = 0.0f;
    float t17, t20;
    int iv = q->count - 1;
    q->count = iv;
    if (iv == 0) {
      t34 = q->inv_n;
      t17 = q->env;
      t26 = t34 * t26;
      iv = q->n;
      q->count = iv;
      if (t26 > t17) t16 = q->att; else t16 = q->rel;
      t17 = t17 + (t26 - t17) * t16;
      q->env = t17;
      t16 = logf(t17);
      t16 = t16 + 9.210000038146973f;
      t17 = incr + q->phase;
      t26 = (float)iv * 9.999999747378752e-05f;
      q->energy = t26;
      if (t17 > 1.0f) t17 = t17 - 2.0f;
      q->phase = t17;
      t20 = q->g_glide + (q->g_set - q->g_glide) * 0.029999999329447746f;
      q->g_glide = t20;
      t16 = expf(t16 * q->env_depth +
                    t17 * q->lfo_depth * (1.0f - fabsf(t17)));
      t20 = t20 * t16;
      if (0.45350000262260437f < t20) t20 = 0.45350000262260437f;
      t34 = (t20 - t38) * t34;
      q->g_inc = t34;
    } else {
      t34 = q->g_inc;
    }
    float t19, t21, t24, t25, t27, t29, t30, t31;
    float t39, t22, t47;
    t20 = *l;
    t19 = *r;
    t34 = t34 + t38;
    t38 = q->lad[0];
    t17 = q->lad[7];
    t20 = dc + t20;
    t19 = dc + t19;
    t39 = 0.6000000238418579f - t34;
    q->g_now = t34;
    t29 = t38 - q->fat * t20;
    t21 = t17 - q->fat * t19;
    t24 = (t20 + t19) - q->sum_lp;
    t29 = fabsf(t29 + 0.25f) - fabsf(t29 - 0.25f);
    t21 = fabsf(t21 + 0.25f) - fabsf(t21 - 0.25f);
    q->sum_lp = q->sum_lp + t24 * q->sum_k;
    q->energy = t26 + t24 * t24;
    t29 = (1.0f - t29 * t29 * t23) * t29;
    t21 = (1.0f - t21 * t21 * t23) * t21;
    if (t34 < 0.20000000298023224f)
      t34 =
          t34 * ((t34 - 0.20000000298023224f) * (t29 + t21) + 1.0f);
    t39 = t39 * t39;
    t30 = q->lad[13];
    t24 = q->lad[6];
    t47 = q->lad[12];
    t16 = q->lad[9];
    t25 = q->lad[2]; t26 = q->lad[8]; t22 = q->lad[1];
    t34 = ((1.0f - t34) * 0.800000011920929f + 1.0f) * t34;
    t28 = (0.6800000071525574f +
              (3.0199999809265137f + t39 * 3.5f) * t39) *
             t28;
    t19 = t19 - t21 * t28;
    t20 = t20 - t29 * t28;
    q->lad[12] = t19;
    t31 = t30 + ((t47 - (t30 + t30)) + t19) * t34;
    t27 = t24 + ((q->lad[5] - (t24 + t24)) + t20) * t34;
    q->lad[13] = t31;
    t39 = t16 + ((t30 - (t16 + t16)) + t31) * t34;
    t47 = t25 + ((t24 - (t25 + t25)) + t27) * t34;
    t19 = t19 - (t31 + t31);
    t24 = t20 - (t27 + t27);
    t30 = t26 + ((t16 - (t26 + t26)) + t39) * t34;
    t25 = t22 + ((t25 - (t22 + t22)) + t47) * t34;
    t17 = t17 + ((t26 - (t17 + t17)) + t30) * t34;
    t38 = t38 + ((t22 - (t38 + t38)) + t25) * t34;
    t22 = fabsf(t17 + 0.25f) - fabsf(t17 - 0.25f);
    q->lad[0] = t38;
    q->lad[1] = t25;
    q->lad[2] = t47;
    q->lad[3] = t25 - t27;
    q->lad[4] = t47 + t24;
    q->lad[5] = t20;
    q->lad[6] = t27;
    q->lad[7] = t17;
    float t45 = fabsf(t38 + 0.25f) - fabsf(t38 - 0.25f);
    q->lad[8] = t30;
    q->lad[9] = t39;
    q->lad[10] = t30 - t31;
    q->lad[11] = t39 + t19;
    float t41 = q->post[5];
    t16 = q->lad[0];
    t21 = q->lad[1];
    t26 = q->post[3];
    float t40 = q->post[14], t37 = q->post[1], t36 = q->post[10];
    float t48 = q->post[7] + t41 * q->post[8];
    float t33 = q->post[15];
    t20 = q->post[2];
    q->post[7] = q->post[6];
    t29 = q->post[12];
    q->post[3] = t20;
    q->post[4] = t48;
    t16 = t16 + (t21 - t16) * q->xf;
    t21 = q->post[11];
    float t35 = ((fabsf(t38 - 0.25f) - fabsf(t38 + 0.25f)) +
                    t45 * t45 * t23 * t45) *
                   t28;
    float t42 = q->xf + xinc;
    t26 = t26 + t16 * t37;
    float t44 = q->post[16] + t40 * q->post[17];
    float t43 = q->post[8];
    q->post[8] = t16;
    t45 = t27 + (t24 + t35) * t34;
    q->post[0] = t26;
    t43 = t43 - t41 * t48;
    float t46 = q->post[6] + t16 * t41;
    t28 = ((fabsf(t17 - 0.25f) - fabsf(t17 + 0.25f)) +
              t22 * t22 * t23 * t22) *
             t28;
    float t49 = t16 - t37 * t26;
    t26 = q->post[17] - t40 * t44;
    q->post[6] = t43;
    t48 = t31 + (t19 + t28) * t34;
    q->post[2] = t49;
    t24 = q->lad[7];
    t19 = q->lad[8];
    q->post[13] = t44;
    q->post[16] = t33;
    q->lad[12] = t28;
    q->post[12] = t21;
    q->post[15] = t26;
    q->lad[13] = t48;
    t27 = t47 + ((t27 - (t47 + t47)) + t45) * t34;
    t22 = t39 + ((t31 - (t39 + t39)) + t48) * t34;
    t24 = t24 + (t19 - t24) * q->xf;
    q->lad[9] = t22;
    q->post[17] = t24;
    t33 = t33 + t24 * t40;
    t29 = t29 + t24 * t36;
    t47 = t25 + ((t47 - (t25 + t25)) + t27) * t34;
    t39 = t30 + ((t39 - (t30 + t30)) + t22) * t34;
    q->post[9] = t29;
    t19 = t24 - t36 * t29;
    q->post[11] = t19;
    q->lad[5] = t35;
    q->lad[6] = t45;
    q->lad[7] = t17 + ((t30 - (t17 + t17)) + t39) * t34;
    q->lad[8] = t39;
    q->lad[4] = (t35 - (t45 + t45)) + t27;
    q->lad[11] = (t28 - (t48 + t48)) + t22;
    q->lad[0] = t38 + ((t25 - (t38 + t38)) + t47) * t34;
    q->lad[1] = t47;
    q->lad[2] = t27;
    q->lad[3] = t47 - t45;
    q->xf = t42;
    q->lad[10] = t39 - t48;
    t38 = q->lad[0];
    t28 = q->lad[1];
    q->post[3] = t49;
    q->post[4] = t46;
    q->post[6] = t16 - t46 * t41;
    q->post[7] = t43;
    t38 = t38 + (t28 - t38) * t42;
    t20 = t20 + t38 * t37;
    q->post[8] = t38;
    q->post[0] = t20;
    q->post[2] = t38 - t20 * t37;
    t38 = q->lad[7];
    t16 = q->lad[8];
    q->post[12] = t19;
    q->post[13] = t33;
    t28 = q->post[18] + ((t20 + t46) - q->post[18]) * q->dc_k;
    t38 = t38 + (t16 - t38) * t42;
    t21 = t21 + t38 * t36;
    q->post[9] = t21;
    q->post[11] = t38 - t21 * t36;
    q->post[15] = t24 - t33 * t40;
    q->post[16] = t26;
    q->post[17] = t38;
    q->post[18] = t28;
    t16 = dg + q->drive;
    q->drive = t16;
    q->post[19] = q->post[19] + ((t21 + t33) - q->post[19]) * q->dc_k;
    *l = ((t20 + t46) - t28) * t16;
    *r = ((t21 + t33) - q->post[19]) * q->drive;
}

/* Above 90 % resonance the filter counts as ringing on in silence. Rung by
 * a click it sustains from about 93 % (at 1 kHz; a little higher at the
 * ends of the cutoff's range), and from 90 % to there it takes seconds to
 * die away. */
int le_lx_vf_rings(float res) { return res > 0.9f; }
