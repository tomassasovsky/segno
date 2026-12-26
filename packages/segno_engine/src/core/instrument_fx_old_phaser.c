/*
 * instrument_fx_old_phaser.c — the older Phaser after an instrument (SEG-109,
 * LE_INST_FX_OLD_PHASER in instrument_fx.h): a row of all-passes for each
 * side, both fed by the left alone, whose sum with its own side has notches.
 * A wave and the level of the left move them, a step every 16 frames.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_lfo.h"

enum { OPH_STAGES = 16 };

typedef struct oph_side {
  float last;                /* what the row said a frame ago */
  float low_in, low_out;     /* the loop's low cut */
  fx_biquad pass;            /* every stage's; one pole has only `b0` */
  float state[OPH_STAGES][4];
} oph_side;

typedef struct old_phaser {
  fx_glide v;
  float rate;
  fx_follower follower;
  double level;
  fx_lfo lfo;
  float feedback, dry, wet;
  float low_b, low_a;
  int32_t stages, second; /* two poles each */
  int32_t count;          /* frames into this step */
  oph_side side[2];
} old_phaser;

static size_t oph_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(old_phaser);
}

static float oph_default(int32_t p) {
  if (p >= LE_IFX_OPH_LFO_WAVE) return fx_lfo_default(p - LE_IFX_OPH_LFO_WAVE);
  switch (p) {
    case LE_IFX_OPH_ON:
    case LE_IFX_OPH_SPACE:
    case LE_IFX_OPH_DRY_WET:
      return 1.0f;
    case LE_IFX_OPH_POLES:
      return 4.0f;
    case LE_IFX_OPH_FREQUENCY:
      return 1000.0f;
    case LE_IFX_OPH_COLOR:
      return 0.5f;
    case LE_IFX_OPH_ATTACK:
      return 6.0f;
    case LE_IFX_OPH_RELEASE:
      return 200.0f;
    default:
      return 0.0f;
  }
}

static float oph_clamp(int32_t p, float v) {
  if (p >= LE_IFX_OPH_LFO_WAVE) return fx_lfo_clamp(p - LE_IFX_OPH_LFO_WAVE, v);
  switch (p) {
    case LE_IFX_OPH_POLES:
      return fmaxf(fx_choice(v, 8.0f), 1.0f);
    case LE_IFX_OPH_FREQUENCY:
      return fx_clamp(v, 70.0f, 18500.0f);
    case LE_IFX_OPH_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.99f);
    case LE_IFX_OPH_COLOR:
    case LE_IFX_OPH_DRY_WET:
    case LE_IFX_OPH_LFO_AMOUNT:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_OPH_ENV_AMOUNT:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_OPH_ATTACK:
      return fx_clamp(v, 0.1f, 30.0f);
    case LE_IFX_OPH_RELEASE:
      return fx_clamp(v, 0.1f, 400.0f);
    default:
      return fx_switch(v);
  }
}

static int oph_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_OPH_FREQUENCY:
    case LE_IFX_OPH_COLOR:
    case LE_IFX_OPH_FEEDBACK:
    case LE_IFX_OPH_DRY_WET:
    case LE_IFX_OPH_LFO_AMOUNT:
    case LE_IFX_OPH_ENV_AMOUNT:
      return 0;
    default:
      return 1;
  }
}

static const float* oph_lfo(const old_phaser* d) { return &d->v.now[LE_IFX_OPH_LFO_WAVE]; }

static void oph_coefficients(old_phaser* d) {
  const float* v = d->v.now;
  const int32_t poles = (int32_t)v[LE_IFX_OPH_POLES];
  d->second = v[LE_IFX_OPH_SPACE] >= 0.5f;
  d->stages = d->second ? poles : 2 * poles;
  const float round = fx_bent_param(v[LE_IFX_OPH_FEEDBACK], 100.0f, 0.99f);
  d->feedback = d->second ? round * 0.7f : round;
  const float squared = d->feedback * d->feedback;
  const float wet = le_sinf(v[LE_IFX_OPH_DRY_WET] * 1.5707964f);
  d->wet = wet * 0.5f * sqrtf(1.0f - squared * squared);
  d->dry = sqrtf(fmaxf(1.0f - wet * wet, 0.0f));
  d->follower = fx_follower_at(v[LE_IFX_OPH_ATTACK], v[LE_IFX_OPH_RELEASE], d->rate * 0.001f);
  fx_lfo_rates(&d->lfo, oph_lfo(d));
}

static void oph_clear(old_phaser* d) {
  for (int k = 0; k < 2; ++k) {
    oph_side* s = &d->side[k];
    s->last = s->low_in = s->low_out = 0.0f;
    memset(s->state, 0, sizeof(s->state));
  }
}

static int oph_reset(void* p) {
  old_phaser* d = (old_phaser*)p;
  d->count = 0;
  d->level = 0.0;
  fx_lfo_reset(&d->lfo, oph_lfo(d));
  oph_clear(d);
  return 1;
}

static void oph_init(void* p, int32_t sample_rate, const float* v) {
  old_phaser* d = (old_phaser*)p;
  d->rate = (float)sample_rate;
  const float k = 1.0f / le_tanf(100.0f / d->rate * 3.1415927f);
  d->low_b = 0.3f / (k + 1.0f);
  d->low_a = (1.0f - k) / (k + 1.0f);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_OPH_PARAMS);
  fx_lfo_init(&d->lfo, sample_rate, oph_lfo(d));
  oph_coefficients(d);
}

static void oph_set_values(void* p, const float* v) {
  old_phaser* d = (old_phaser*)p;
  const int32_t stages = d->stages, second = d->second;
  fx_lfo_set(&d->lfo, oph_lfo(d), &v[LE_IFX_OPH_LFO_WAVE]);
  fx_glide_to(&d->v, v, oph_jumps);
  oph_coefficients(d);
  if (d->stages == stages && d->second == second) return;
  oph_clear(d);
  d->count = 0; /* other all-passes need their coefficients at once */
}

static void oph_set_tempo(void* p, float bpm) {
  old_phaser* d = (old_phaser*)p;
  fx_lfo_tempo(&d->lfo, bpm, oph_lfo(d));
}

static void oph_set_beat(void* p, const le_inst_beat* beat) {
  fx_lfo_beat(&((old_phaser*)p)->lfo, beat);
}

/* An all-pass that turns the phase around at `hz`: two poles, as sharp as the
 * colour says, or one. */
static fx_biquad oph_pass(const old_phaser* d, float hz) {
  if (!d->second) {
    const float t = le_tanf(hz * 3.1415927f / d->rate);
    return (fx_biquad){.b0 = (t - 1.0f) / (t + 1.0f)};
  }
  const float color = d->v.now[LE_IFX_OPH_COLOR];
  const float w = hz * 6.2831855f / d->rate, q = color * color * 3.0f + 0.4f;
  const float a = le_sinf(w) / (q + q), n = 1.0f / (a + 1.0f);
  const float ends = (1.0f - a) * n, turn = le_cosf(w) * -2.0f * n;
  return (fx_biquad){.b0 = ends, .b1 = turn, .b2 = (a + 1.0f) * n, .a1 = turn, .a2 = ends};
}

static void oph_step(old_phaser* d, int32_t i) {
  const float* v = d->v.now;
  const float swing = v[LE_IFX_OPH_LFO_AMOUNT] * v[LE_IFX_OPH_LFO_AMOUNT];
  fx_lfo_tick(&d->lfo, oph_lfo(d), i);
  for (int k = 0; k < 2; ++k) {
    const float octaves = fmaf(3.0f * d->lfo.out[k], swing,
                               (float)d->level * 4.0f * v[LE_IFX_OPH_ENV_AMOUNT]);
    const float hz = fx_exp2_line(octaves) * v[LE_IFX_OPH_FREQUENCY];
    const float top = fminf(18500.0f, 0.49f * d->rate);
    d->side[k].pass = oph_pass(d, fmaxf(fminf(hz, top), 70.0f));
  }
}

/* What goes round leaves most of its lows behind. */
static float oph_side_run(const old_phaser* d, oph_side* s, float x) {
  const float v = fmaf(d->feedback, s->last, x);
  const float low = fmaf(-d->low_a, s->low_out, fmaf(d->low_b, v, d->low_b * s->low_in));
  s->low_in = v;
  s->low_out = low;
  float w = v - low;
  if (d->second) {
    for (int32_t n = 0; n < d->stages; ++n) w = fx_biquad_fused(&s->pass, s->state[n], w);
  } else {
    const float a = s->pass.b0;
    for (int32_t n = 0; n < d->stages; ++n) {
      float* z = s->state[n];
      const float y = fmaf(-a, z[1], fmaf(a, w, z[0]));
      z[0] = w;
      z[1] = y;
      w = y;
    }
  }
  s->last = w;
  return w;
}

static void oph_process(void* p, float* left, float* right, int32_t frames) {
  old_phaser* d = (old_phaser*)p;
  float* io[2] = {left, right};
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) oph_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      const float x = left[i];
      if (d->count == 0) oph_step(d, i);
      d->count = (d->count + 1) % FX_LFO_EVERY;
      d->level = fx_follow(&d->follower, d->level, x);
      for (int k = 0; k < 2; ++k) {
        const float w = oph_side_run(d, &d->side[k], x);
        io[k][i] = fmaf(d->dry, io[k][i], (w + io[k][i]) * d->wet);
      }
    }
    at += n;
  }
  fx_song_pass(&d->lfo.song, frames);
}

const le_inst_fx le_ifx_old_phaser = {
    .id = LE_INST_FX_OLD_PHASER,
    .params = LE_IFX_OPH_PARAMS,
    .size = oph_size,
    .def = oph_default,
    .clamp = oph_clamp,
    .init = oph_init,
    .set_values = oph_set_values,
    .set_tempo = oph_set_tempo,
    .set_beat = oph_set_beat,
    .reset = oph_reset,
    .process = oph_process,
};
