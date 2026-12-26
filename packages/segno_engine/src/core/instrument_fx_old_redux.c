/*
 * instrument_fx_old_redux.c — the older Redux after an instrument (SEG-109,
 * LE_INST_FX_OLD_REDUX in instrument_fx.h): holds one frame out of several
 * and rounds it down to fewer bits. Both sides hold at the same frames, and
 * how many is counted at the engine's rate.
 */
#include "instrument_fx_dsp.h"

typedef struct old_redux {
  float v[LE_IFX_ORX_PARAMS];
  int32_t left; /* frames until the next is taken */
  float past;   /* and, softly, since the last was due */
  float before[2], held[2];
  int32_t kept; /* the bits a sample keeps, of 16 */
  float step;
} old_redux;

static size_t orx_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(old_redux);
}

static float orx_default(int32_t p) {
  switch (p) {
    case LE_IFX_ORX_BITS_ON:
      return 0.0f;
    case LE_IFX_ORX_BITS:
      return 16.0f;
    default:
      return 1.0f;
  }
}

static float orx_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_ORX_BITS:
      return fmaxf(fx_choice(v, 16.0f), 1.0f);
    case LE_IFX_ORX_HARD:
      return fmaxf(fx_choice(v, 200.0f), 1.0f);
    case LE_IFX_ORX_SOFT:
      return fx_clamp(v, 1.0f, 20.0f);
    default:
      return fx_switch(v);
  }
}

static void orx_count(old_redux* d) {
  d->left = (int32_t)d->v[LE_IFX_ORX_HARD];
  d->past = 0.0f;
  d->before[0] = d->before[1] = 0.0f;
}

static int orx_reset(void* p) {
  old_redux* d = (old_redux*)p;
  orx_count(d);
  d->held[0] = d->held[1] = 0.0f;
  return 1;
}

static void orx_set_values(void* p, const float* v) {
  old_redux* d = (old_redux*)p;
  const int counts = v[LE_IFX_ORX_HARD] != d->v[LE_IFX_ORX_HARD] ||
                     v[LE_IFX_ORX_SOFT] != d->v[LE_IFX_ORX_SOFT];
  memcpy(d->v, v, sizeof(d->v));
  d->kept = 65536 - (1 << (16 - (int32_t)v[LE_IFX_ORX_BITS]));
  d->step = 1.0f / (float)(d->kept / 2);
  if (counts) orx_count(d);
}

static void orx_init(void* p, int32_t sample_rate, const float* v) {
  (void)sample_rate;
  orx_set_values(p, v);
}

/* `x` with the bits it keeps. Under full scale it is silent, and so is all
 * but silence; quieter sounds than a step sit just under 0. */
static float orx_round(const old_redux* d, float x) {
  if (d->v[LE_IFX_ORX_BITS_ON] < 0.5f) return x;
  const float y = x + 1.0f;
  if ((double)(x * x) < 1e-11 || y < 0.0f) return 0.0f;
  if (y > 2.0f) return 1.0f;
  return d->step * (float)((int32_t)(y * 32767.0f) & d->kept) - 1.0f;
}

/* Whether a frame is due, and how far between it and the one before. */
static int orx_due(old_redux* d, float* back) {
  *back = 0.0f;
  if (d->v[LE_IFX_ORX_HARD_ON] >= 0.5f) {
    if (--d->left > 0) return 0;
    d->left = (int32_t)d->v[LE_IFX_ORX_HARD];
    return 1;
  }
  d->past += 1.0f;
  if (d->past < d->v[LE_IFX_ORX_SOFT]) return 0;
  d->past -= d->v[LE_IFX_ORX_SOFT];
  *back = d->past;
  return 1;
}

static void orx_process(void* p, float* left, float* right, int32_t frames) {
  old_redux* d = (old_redux*)p;
  float* io[2] = {left, right};
  for (int32_t i = 0; i < frames; ++i) {
    float back;
    const int due = orx_due(d, &back);
    for (int k = 0; k < 2; ++k) {
      const float x = io[k][i];
      if (due) d->held[k] = orx_round(d, fmaf(back, d->before[k], (1.0f - back) * x));
      d->before[k] = x;
      io[k][i] = d->held[k];
    }
  }
}

const le_inst_fx le_ifx_old_redux = {
    .id = LE_INST_FX_OLD_REDUX,
    .params = LE_IFX_ORX_PARAMS,
    .size = orx_size,
    .def = orx_default,
    .clamp = orx_clamp,
    .init = orx_init,
    .set_values = orx_set_values,
    .reset = orx_reset,
    .process = orx_process,
};
