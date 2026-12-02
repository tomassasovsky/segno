/* The Looper X's LPF (Air::WZ::VintageFilter), ported from its firmware:
 * prepare (FUN_002e79e8), setParam (FUN_002e7740) and process
 * (FUN_002e7e98), checked against a translation of its machine code made
 * instruction by instruction (the rig's lpf/lift.py). The float operations
 * are the firmware's, in its order (SEG-123). The frame's arithmetic below
 * keeps the firmware's temporaries (fVarNN, from the decompile) so it reads
 * against it line for line; LAD and PF index the ladder's and the
 * sections' states by the firmware's offsets. */
#include "engine_fx_lx_vf.h"

#include <math.h>
#include <string.h>

/* No fused multiply-adds: the firmware rounds every product (its build
 * does not contract), and a contracted port drifts off it by an ulp at a
 * time. */
#if defined(__clang__)
#pragma STDC FP_CONTRACT OFF
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#define LAD(o) (q->lad[((o) - 0xc4) / 4])
#define PF(o) (q->post[((o) - 0xfc) / 4])

/* The LFO's cycles a beat at each rate position (0x1595218). */
static const float LE_LX_VF_RATES[LE_LX_VF_RATE_N] = {
    0.125f, 0.16666667163372040f, 0.20000000298023224f, 0.25f,
    0.33333334326744080f, 0.375f, 0.5f, 0.66666668653488159f, 0.75f, 1.0f,
    1.33333337306976318f, 1.5f, 2.0f, 2.66666674613952637f, 3.0f, 4.0f};

/* The knobs' defaults (the descriptor table at 0x2423eb4). */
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
  /* prepare */
  q->sr = sr;
  q->inv_sr = 1.0f / sr;
  q->out_glide = (1.0f / sr) * 32.0f;
  PF(0x110) = 0.6092000007629395f;
  PF(0x100) = 0.1550000011920929f;
  PF(0x134) = 0.6092000007629395f;
  PF(0x124) = 0.1550000011920929f;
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

void le_lx_vf_block(le_lx_vf* q, double pos) {
  float incr = q->lfo_inc;
  /* The LFO's phase pulled toward the beat's. */
  const double d = fmod(1.0 + fabs(pos) * (double)q->lfo_rate2, 2.0);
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
  float fVar23 = 1.3333333730697632f;
  float fVar28 = q->res;
    float fVar38 = q->g_now, fVar26 = q->energy, fVar34, fVar16 = 0.0f;
    float fVar17, fVar20;
    int iv = q->count - 1;
    q->count = iv;
    if (iv == 0) {
      fVar34 = q->inv_n;
      fVar17 = q->env;
      fVar26 = fVar34 * fVar26;
      iv = q->n;
      q->count = iv;
      if (fVar26 > fVar17) fVar16 = q->att; else fVar16 = q->rel;
      fVar17 = fVar17 + (fVar26 - fVar17) * fVar16;
      q->env = fVar17;
      fVar16 = logf(fVar17);
      fVar16 = fVar16 + 9.210000038146973f;
      fVar17 = incr + q->phase;
      fVar26 = (float)iv * 9.999999747378752e-05f;
      q->energy = fVar26;
      if (fVar17 > 1.0f) fVar17 = fVar17 - 2.0f;
      q->phase = fVar17;
      fVar20 = q->g_glide + (q->g_set - q->g_glide) * 0.029999999329447746f;
      q->g_glide = fVar20;
      fVar16 = expf(fVar16 * q->env_depth +
                    fVar17 * q->lfo_depth * (1.0f - fabsf(fVar17)));
      fVar20 = fVar20 * fVar16;
      if (0.45350000262260437f < fVar20) fVar20 = 0.45350000262260437f;
      fVar34 = (fVar20 - fVar38) * fVar34;
      q->g_inc = fVar34;
    } else {
      fVar34 = q->g_inc;
    }
    float fVar19, fVar21, fVar24, fVar25, fVar27, fVar29, fVar30, fVar31;
    float fVar39, fVar22, fVar47;
    fVar20 = *l;
    fVar19 = *r;
    fVar34 = fVar34 + fVar38;
    fVar38 = LAD(0xc4);
    fVar17 = LAD(0xe0);
    fVar20 = dc + fVar20;
    fVar19 = dc + fVar19;
    fVar39 = 0.6000000238418579f - fVar34;
    q->g_now = fVar34;
    fVar29 = fVar38 - q->fat * fVar20;
    fVar21 = fVar17 - q->fat * fVar19;
    fVar24 = (fVar20 + fVar19) - q->sum_lp;
    fVar29 = fabsf(fVar29 + 0.25f) - fabsf(fVar29 - 0.25f);
    fVar21 = fabsf(fVar21 + 0.25f) - fabsf(fVar21 - 0.25f);
    q->sum_lp = q->sum_lp + fVar24 * q->sum_k;
    q->energy = fVar26 + fVar24 * fVar24;
    fVar29 = (1.0f - fVar29 * fVar29 * fVar23) * fVar29;
    fVar21 = (1.0f - fVar21 * fVar21 * fVar23) * fVar21;
    if (fVar34 < 0.20000000298023224f)
      fVar34 =
          fVar34 * ((fVar34 - 0.20000000298023224f) * (fVar29 + fVar21) + 1.0f);
    fVar39 = fVar39 * fVar39;
    fVar30 = LAD(0xf8);
    fVar24 = LAD(0xdc);
    fVar47 = LAD(0xf4);
    fVar16 = LAD(0xe8);
    fVar25 = LAD(0xcc); fVar26 = LAD(0xe4); fVar22 = LAD(0xc8);
    fVar34 = ((1.0f - fVar34) * 0.800000011920929f + 1.0f) * fVar34;
    fVar28 = (0.6800000071525574f +
              (3.0199999809265137f + fVar39 * 3.5f) * fVar39) *
             fVar28;
    fVar19 = fVar19 - fVar21 * fVar28;
    fVar20 = fVar20 - fVar29 * fVar28;
    LAD(0xf4) = fVar19;
    fVar31 = fVar30 + ((fVar47 - (fVar30 + fVar30)) + fVar19) * fVar34;
    fVar27 = fVar24 + ((LAD(0xd8) - (fVar24 + fVar24)) + fVar20) * fVar34;
    LAD(0xf8) = fVar31;
    fVar39 = fVar16 + ((fVar30 - (fVar16 + fVar16)) + fVar31) * fVar34;
    fVar47 = fVar25 + ((fVar24 - (fVar25 + fVar25)) + fVar27) * fVar34;
    fVar19 = fVar19 - (fVar31 + fVar31);
    fVar24 = fVar20 - (fVar27 + fVar27);
    fVar30 = fVar26 + ((fVar16 - (fVar26 + fVar26)) + fVar39) * fVar34;
    fVar25 = fVar22 + ((fVar25 - (fVar22 + fVar22)) + fVar47) * fVar34;
    fVar17 = fVar17 + ((fVar26 - (fVar17 + fVar17)) + fVar30) * fVar34;
    fVar38 = fVar38 + ((fVar22 - (fVar38 + fVar38)) + fVar25) * fVar34;
    fVar22 = fabsf(fVar17 + 0.25f) - fabsf(fVar17 - 0.25f);
    LAD(0xc4) = fVar38;
    LAD(0xc8) = fVar25;
    LAD(0xcc) = fVar47;
    LAD(0xd0) = fVar25 - fVar27;
    LAD(0xd4) = fVar47 + fVar24;
    LAD(0xd8) = fVar20;
    LAD(0xdc) = fVar27;
    LAD(0xe0) = fVar17;
    float fVar45 = fabsf(fVar38 + 0.25f) - fabsf(fVar38 - 0.25f);
    LAD(0xe4) = fVar30;
    LAD(0xe8) = fVar39;
    LAD(0xec) = fVar30 - fVar31;
    LAD(0xf0) = fVar39 + fVar19;
    float fVar41 = PF(0x110);
    fVar16 = LAD(0xc4);
    fVar21 = LAD(0xc8);
    fVar26 = PF(0x108);
    float fVar40 = PF(0x134), fVar37 = PF(0x100), fVar36 = PF(0x124);
    float fVar48 = PF(0x118) + fVar41 * PF(0x11c);
    float fVar33 = PF(0x138);
    fVar20 = PF(0x104);
    PF(0x118) = PF(0x114);
    fVar29 = PF(0x12c);
    PF(0x108) = fVar20;
    PF(0x10c) = fVar48;
    fVar16 = fVar16 + (fVar21 - fVar16) * q->xf;
    fVar21 = PF(0x128);
    float fVar35 = ((fabsf(fVar38 - 0.25f) - fabsf(fVar38 + 0.25f)) +
                    fVar45 * fVar45 * fVar23 * fVar45) *
                   fVar28;
    float fVar42 = q->xf + xinc;
    fVar26 = fVar26 + fVar16 * fVar37;
    float fVar44 = PF(0x13c) + fVar40 * PF(0x140);
    float fVar43 = PF(0x11c);
    PF(0x11c) = fVar16;
    fVar45 = fVar27 + (fVar24 + fVar35) * fVar34;
    PF(0xfc) = fVar26;
    fVar43 = fVar43 - fVar41 * fVar48;
    float fVar46 = PF(0x114) + fVar16 * fVar41;
    fVar28 = ((fabsf(fVar17 - 0.25f) - fabsf(fVar17 + 0.25f)) +
              fVar22 * fVar22 * fVar23 * fVar22) *
             fVar28;
    float fVar49 = fVar16 - fVar37 * fVar26;
    fVar26 = PF(0x140) - fVar40 * fVar44;
    PF(0x114) = fVar43;
    fVar48 = fVar31 + (fVar19 + fVar28) * fVar34;
    PF(0x104) = fVar49;
    fVar24 = LAD(0xe0);
    fVar19 = LAD(0xe4);
    PF(0x130) = fVar44;
    PF(0x13c) = fVar33;
    LAD(0xf4) = fVar28;
    PF(0x12c) = fVar21;
    PF(0x138) = fVar26;
    LAD(0xf8) = fVar48;
    fVar27 = fVar47 + ((fVar27 - (fVar47 + fVar47)) + fVar45) * fVar34;
    fVar22 = fVar39 + ((fVar31 - (fVar39 + fVar39)) + fVar48) * fVar34;
    fVar24 = fVar24 + (fVar19 - fVar24) * q->xf;
    LAD(0xe8) = fVar22;
    PF(0x140) = fVar24;
    fVar33 = fVar33 + fVar24 * fVar40;
    fVar29 = fVar29 + fVar24 * fVar36;
    fVar47 = fVar25 + ((fVar47 - (fVar25 + fVar25)) + fVar27) * fVar34;
    fVar39 = fVar30 + ((fVar39 - (fVar30 + fVar30)) + fVar22) * fVar34;
    PF(0x120) = fVar29;
    fVar19 = fVar24 - fVar36 * fVar29;
    PF(0x128) = fVar19;
    LAD(0xd8) = fVar35;
    LAD(0xdc) = fVar45;
    LAD(0xe0) = fVar17 + ((fVar30 - (fVar17 + fVar17)) + fVar39) * fVar34;
    LAD(0xe4) = fVar39;
    LAD(0xd4) = (fVar35 - (fVar45 + fVar45)) + fVar27;
    LAD(0xf0) = (fVar28 - (fVar48 + fVar48)) + fVar22;
    LAD(0xc4) = fVar38 + ((fVar25 - (fVar38 + fVar38)) + fVar47) * fVar34;
    LAD(0xc8) = fVar47;
    LAD(0xcc) = fVar27;
    LAD(0xd0) = fVar47 - fVar45;
    q->xf = fVar42;
    LAD(0xec) = fVar39 - fVar48;
    fVar38 = LAD(0xc4);
    fVar28 = LAD(0xc8);
    PF(0x108) = fVar49;
    PF(0x10c) = fVar46;
    PF(0x114) = fVar16 - fVar46 * fVar41;
    PF(0x118) = fVar43;
    fVar38 = fVar38 + (fVar28 - fVar38) * fVar42;
    fVar20 = fVar20 + fVar38 * fVar37;
    PF(0x11c) = fVar38;
    PF(0xfc) = fVar20;
    PF(0x104) = fVar38 - fVar20 * fVar37;
    fVar38 = LAD(0xe0);
    fVar16 = LAD(0xe4);
    PF(0x12c) = fVar19;
    PF(0x130) = fVar33;
    fVar28 = PF(0x144) + ((fVar20 + fVar46) - PF(0x144)) * q->dc_k;
    fVar38 = fVar38 + (fVar16 - fVar38) * fVar42;
    fVar21 = fVar21 + fVar38 * fVar36;
    PF(0x120) = fVar21;
    PF(0x128) = fVar38 - fVar21 * fVar36;
    PF(0x138) = fVar24 - fVar33 * fVar40;
    PF(0x13c) = fVar26;
    PF(0x140) = fVar38;
    PF(0x144) = fVar28;
    fVar16 = dg + q->drive;
    q->drive = fVar16;
    PF(0x148) = PF(0x148) + ((fVar21 + fVar33) - PF(0x148)) * q->dc_k;
    *l = ((fVar20 + fVar46) - fVar28) * fVar16;
    *r = ((fVar21 + fVar33) - PF(0x148)) * q->drive;
}

/* Rung by a click, the filter sustains from about 0.93 (at 1 kHz; a little
 * higher at the ends of the cutoff's range), and just below it takes
 * seconds to die away. */
int le_lx_vf_rings(float res) { return res > 0.9f; }
