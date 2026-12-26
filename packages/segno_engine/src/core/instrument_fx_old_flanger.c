/*
 * instrument_fx_old_flanger.c — the older Flanger after an instrument
 * (SEG-109, LE_INST_FX_OLD_FLANGER in instrument_fx.h): each side less a copy
 * of itself a few milliseconds late, which goes round through a high-pass. A
 * wave shortens the time by up to four octaves and the level of the sound
 * moves it either way, a step every 16 frames and in a straight line between.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_lfo.h"

#define OFL_LONGEST_MS 14.0f

typedef struct ofl_side {
  float high[4]; /* the high-pass's */
  double level;
  int64_t late, step; /* frames, of 2^32 parts */
  float* line;
} ofl_side;

typedef struct old_flanger {
  fx_glide v;
  float per_ms; /* frames */
  fx_biquad high;
  float feedback;
  fx_follower follower;
  fx_lfo lfo;
  int32_t count;   /* frames into this step */
  int32_t fresh;   /* the first step arrives at once */
  int32_t waiting; /* frames until the copy is heard */
  int32_t mask, at; /* the lines' length less 1, and where they are written */
  ofl_side side[2];
} old_flanger;

/* The next power of two over the longest delay. */
static int32_t ofl_frames(int32_t rate) {
  int32_t n = 64;
  while (n < (int32_t)((float)rate * 0.001f * OFL_LONGEST_MS) + 3) n *= 2;
  return n;
}

static size_t ofl_size(int32_t rate) {
  return sizeof(old_flanger) + 2 * (size_t)ofl_frames(rate) * sizeof(float);
}

static float ofl_default(int32_t p) {
  if (p >= LE_IFX_OFL_LFO_WAVE) return fx_lfo_default(p - LE_IFX_OFL_LFO_WAVE);
  switch (p) {
    case LE_IFX_OFL_ON:
    case LE_IFX_OFL_POSITIVE:
    case LE_IFX_OFL_DRY_WET:
    case LE_IFX_OFL_LFO_AMOUNT:
      return 1.0f;
    case LE_IFX_OFL_TIME:
      return 2.5f;
    case LE_IFX_OFL_FEEDBACK:
      return 0.9f;
    case LE_IFX_OFL_HIGH_PASS:
      return 100.0f;
    case LE_IFX_OFL_ATTACK:
      return 6.0f;
    case LE_IFX_OFL_RELEASE:
      return 200.0f;
    default:
      return 0.0f;
  }
}

static float ofl_clamp(int32_t p, float v) {
  if (p >= LE_IFX_OFL_LFO_WAVE) return fx_lfo_clamp(p - LE_IFX_OFL_LFO_WAVE, v);
  switch (p) {
    case LE_IFX_OFL_TIME:
      return fx_clamp(v, 0.1f, 7.0f);
    case LE_IFX_OFL_FEEDBACK:
      return fx_clamp(v, 0.0f, 0.99f);
    case LE_IFX_OFL_DRY_WET:
    case LE_IFX_OFL_LFO_AMOUNT:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_OFL_HIGH_PASS:
      return fx_clamp(v, 20.0f, 5000.0f);
    case LE_IFX_OFL_ENV_AMOUNT:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_OFL_ATTACK:
      return fx_clamp(v, 0.1f, 30.0f);
    case LE_IFX_OFL_RELEASE:
      return fx_clamp(v, 0.1f, 400.0f);
    default:
      return fx_switch(v);
  }
}

static int ofl_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_OFL_TIME:
    case LE_IFX_OFL_FEEDBACK:
    case LE_IFX_OFL_DRY_WET:
    case LE_IFX_OFL_HIGH_PASS:
    case LE_IFX_OFL_ENV_AMOUNT:
    case LE_IFX_OFL_LFO_AMOUNT:
      return 0;
    default:
      return 1;
  }
}

static const float* ofl_lfo(const old_flanger* d) { return &d->v.now[LE_IFX_OFL_LFO_WAVE]; }

static void ofl_coefficients(old_flanger* d) {
  const float* v = d->v.now;
  const float round = fx_bent_param(v[LE_IFX_OFL_FEEDBACK], 2.0f, 0.99f);
  d->feedback = v[LE_IFX_OFL_POSITIVE] >= 0.5f ? round : -round;
  d->high = fx_biquad_design(v[LE_IFX_OFL_HIGH_PASS], d->per_ms * 1000.0f, 1);
  d->follower = fx_follower_at(v[LE_IFX_OFL_ATTACK], v[LE_IFX_OFL_RELEASE], d->per_ms);
  fx_lfo_rates(&d->lfo, ofl_lfo(d));
}

/* The copy waits for the longest delay before it is heard. */
static int ofl_reset(void* p) {
  old_flanger* d = (old_flanger*)p;
  d->count = 0;
  d->fresh = 1;
  d->waiting = (int32_t)(OFL_LONGEST_MS * d->per_ms);
  fx_lfo_reset(&d->lfo, ofl_lfo(d));
  for (int k = 0; k < 2; ++k) {
    d->side[k].level = 0.0;
    memset(d->side[k].high, 0, sizeof(d->side[k].high));
    memset(d->side[k].line, 0, sizeof(float) * (size_t)(d->mask + 1));
  }
  return 1;
}

static void ofl_init(void* p, int32_t sample_rate, const float* v) {
  old_flanger* d = (old_flanger*)p;
  const int32_t frames = ofl_frames(sample_rate);
  d->per_ms = (float)sample_rate * 0.001f;
  d->mask = frames - 1;
  d->side[0].line = (float*)(d + 1);
  d->side[1].line = d->side[0].line + frames;
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_OFL_PARAMS);
  fx_lfo_init(&d->lfo, sample_rate, ofl_lfo(d));
  ofl_coefficients(d);
  (void)ofl_reset(d);
}

static void ofl_set_values(void* p, const float* v) {
  old_flanger* d = (old_flanger*)p;
  fx_lfo_set(&d->lfo, ofl_lfo(d), &v[LE_IFX_OFL_LFO_WAVE]);
  fx_glide_to(&d->v, v, ofl_jumps);
  ofl_coefficients(d);
}

static void ofl_set_tempo(void* p, float bpm) {
  old_flanger* d = (old_flanger*)p;
  fx_lfo_tempo(&d->lfo, bpm, ofl_lfo(d));
}

static void ofl_set_beat(void* p, const le_inst_beat* beat) {
  fx_lfo_beat(&((old_flanger*)p)->lfo, beat);
}

/* Where each side's delay goes in the next 16 frames, from frame `i` on. */
static void ofl_step(old_flanger* d, int32_t i) {
  const float* v = d->v.now;
  const float swing = v[LE_IFX_OFL_LFO_AMOUNT] * v[LE_IFX_OFL_LFO_AMOUNT];
  const float shortest = v[LE_IFX_OFL_HIGH_QUALITY] >= 0.5f ? 8.0f : 1.0f;
  fx_lfo_tick(&d->lfo, ofl_lfo(d), i);
  for (int k = 0; k < 2; ++k) {
    ofl_side* s = &d->side[k];
    const float octaves = fmaf((d->lfo.out[k] + 1.0f) * -2.0f, swing,
                               (float)s->level * 4.0f * v[LE_IFX_OFL_ENV_AMOUNT]);
    const float frames = fx_exp2_line(octaves) * v[LE_IFX_OFL_TIME] * d->per_ms;
    const float kept = fx_clamp(frames, 0.01f * d->per_ms, OFL_LONGEST_MS * d->per_ms);
    const int64_t to = (int64_t)((double)fmaxf(kept, shortest) * 4294967296.0);
    if (d->fresh) s->late = to;
    s->step = (to - s->late) / FX_LFO_EVERY;
  }
  d->fresh = 0;
}

static float ofl_side_run(old_flanger* d, ofl_side* s, float x) {
  const int64_t from = ((int64_t)(d->at + d->mask + 1) << 32) - s->late;
  const int32_t i = (int32_t)(from >> 32);
  const float f = (float)(uint32_t)from * 2.3283064e-10f;
  const float copy =
      fmaf(s->line[i & d->mask], 1.0f - f, s->line[(i + 1) & d->mask] * f);
  s->late += s->step;
  s->line[d->at] = fmaf(s->high[2], d->feedback, x);
  const float wet = fx_biquad_fused(&d->high, s->high, d->waiting > 0 ? 0.0f : copy);
  return fmaf(wet, -d->v.now[LE_IFX_OFL_DRY_WET], x);
}

static void ofl_process(void* p, float* left, float* right, int32_t frames) {
  old_flanger* d = (old_flanger*)p;
  float* io[2] = {left, right};
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) ofl_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      if (d->count == 0) ofl_step(d, i);
      d->count = (d->count + 1) % FX_LFO_EVERY;
      for (int k = 0; k < 2; ++k) {
        ofl_side* s = &d->side[k];
        s->level = fx_follow(&d->follower, s->level, io[k][i]);
        io[k][i] = ofl_side_run(d, s, io[k][i]);
      }
      d->at = (d->at + 1) & d->mask;
      if (d->waiting > 0) --d->waiting;
    }
    at += n;
  }
  fx_song_pass(&d->lfo.song, frames);
}

const le_inst_fx le_ifx_old_flanger = {
    .id = LE_INST_FX_OLD_FLANGER,
    .params = LE_IFX_OFL_PARAMS,
    .size = ofl_size,
    .def = ofl_default,
    .clamp = ofl_clamp,
    .init = ofl_init,
    .set_values = ofl_set_values,
    .set_tempo = ofl_set_tempo,
    .set_beat = ofl_set_beat,
    .reset = ofl_reset,
    .process = ofl_process,
};
