/*
 * instrument_fx_auto_pan.c — Auto Pan after an instrument (SEG-109,
 * LE_INST_FX_AUTO_PAN in instrument_fx.h): each side turned up and down by a
 * slow wave of its own, half a cycle apart to pan and together to tremble.
 * The wave moves every 16 frames and the gain in a straight line between.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_lfo.h"

enum { APN_EVERY = 16, APN_WAVE = 512 };

enum { APN_SINE, APN_TRIANGLE, APN_SAW, APN_RANDOM };

/* What a side's wave says, smoothed, and the gain it is on its way to. */
typedef struct apn_side {
  float phase;
  float in, out;
  float gain, step;
} apn_side;

typedef struct auto_pan {
  fx_glide v;
  float ticks; /* a second */
  float b, a;  /* the smoothing's */
  float beats; /* a second */
  float by[2]; /* wave steps a tick */
  float bend, top; /* the shape's: how hard it bends, and what brings it back to 1 */
  float clock, held[2]; /* the random wave's */
  uint32_t seed;
  int32_t count;
  fx_song song;
  double cycle; /* of the song's, as fx_song_starts counts them */
  apn_side side[2];
  float wave[APN_WAVE + 1];
} auto_pan;

static size_t apn_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(auto_pan);
}

static float apn_default(int32_t p) {
  switch (p) {
    case LE_IFX_APN_ON:
    case LE_IFX_APN_RATE:
    case LE_IFX_APN_LFO_ON:
      return 1.0f;
    case LE_IFX_APN_BEATS:
      return 4.0f;
    case LE_IFX_APN_PHASE:
      return 180.0f;
    case LE_IFX_APN_WIDTH:
      return 0.5f;
    default:
      return 0.0f;
  }
}

static float apn_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_APN_WAVE:
      return fx_choice(v, 3.0f);
    case LE_IFX_APN_RATE:
      return fx_clamp(v, 0.05f, 90.0f);
    case LE_IFX_APN_BEATS:
      return fx_choice(v, 21.0f);
    case LE_IFX_APN_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case LE_IFX_APN_PHASE:
    case LE_IFX_APN_OFFSET:
      return fx_clamp(v, 0.0f, 360.0f);
    case LE_IFX_APN_WIDTH:
    case LE_IFX_APN_AMOUNT:
    case LE_IFX_APN_SHAPE:
      return fx_clamp(v, 0.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static int apn_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_APN_RATE:
    case LE_IFX_APN_SPIN:
    case LE_IFX_APN_WIDTH:
    case LE_IFX_APN_AMOUNT:
    case LE_IFX_APN_SHAPE:
      return 0;
    default:
      return 1;
  }
}

static int apn_is(const auto_pan* d, int32_t p) { return d->v.now[p] >= 0.5f; }

static float apn_wrap(float phase) {
  const int32_t i = (int32_t)phase;
  return (phase - (float)i) + (float)(i % APN_WAVE);
}

static float apn_degrees(float degrees) { return (float)((double)degrees * (512.0 / 360.0)); }

static void apn_coefficients(auto_pan* d) {
  const float* v = d->v.now;
  float left = v[LE_IFX_APN_RATE], right = left;
  if (apn_is(d, LE_IFX_APN_SYNC)) {
    left = right = d->beats / kFxLfoBeats[(int)v[LE_IFX_APN_BEATS]];
  } else if (apn_is(d, LE_IFX_APN_SPIN_ON)) {
    right = left + left * v[LE_IFX_APN_SPIN];
  }
  d->by[0] = left * ((float)APN_WAVE / d->ticks);
  d->by[1] = right * ((float)APN_WAVE / d->ticks);
  const float s = v[LE_IFX_APN_SHAPE];
  d->bend = s * s * s * 100.0f + 0.5f;
  d->top = 1.0f / le_atanf(d->bend);
}

static void apn_draw_wave(auto_pan* d) {
  const int kind = (int)d->v.now[LE_IFX_APN_WAVE];
  for (int n = 0; n <= APN_WAVE; ++n) {
    const float x = (float)(n % APN_WAVE);
    d->wave[n] = kind == APN_TRIANGLE ? (n < 256 ? -1.0f + x / 128.0f : 1.0f - (x - 256.0f) / 128.0f)
                 : kind == APN_SAW    ? (n < 511 ? x * -0.0039138943f + 1.0f : 1.0f)
                                      : le_sinf(x * 0.012271847f);
  }
  if (kind == APN_TRIANGLE) d->wave[APN_WAVE] = -1.0f;
}

/* The right side as far ahead of the left as its phase says. */
static void apn_place(auto_pan* d) {
  const float* v = d->v.now;
  const int together = !apn_is(d, LE_IFX_APN_SYNC) && apn_is(d, LE_IFX_APN_SPIN_ON);
  const float ahead = together ? 0.0f : apn_degrees(v[LE_IFX_APN_PHASE]);
  d->side[1].phase = apn_wrap(d->side[0].phase + ahead);
}

/* A cycle at the tempo starts at its top; `turn` into it. */
static void apn_start(auto_pan* d, double turn) {
  static const float tops[4] = {90.0f, 180.0f, 0.0f, 0.0f};
  const float* v = d->v.now;
  float at = 0.0f;
  if (apn_is(d, LE_IFX_APN_SYNC)) {
    at = v[LE_IFX_APN_OFFSET] + tops[(int)v[LE_IFX_APN_WAVE]];
    if (at >= 360.0f) at -= 360.0f;
  }
  d->clock = at / 360.0f + fx_lfo_drawn(turn);
  d->side[0].phase = apn_wrap(apn_degrees(at) + (float)(turn * (double)APN_WAVE));
  apn_place(d);
}

static int apn_reset(void* p) {
  auto_pan* d = (auto_pan*)p;
  d->count = 0;
  d->held[0] = d->held[1] = 0.0f;
  memset(d->side, 0, sizeof(d->side));
  d->cycle = NAN;
  apn_start(d, 0.0);
  return 1;
}

static void apn_init(void* p, int32_t sample_rate, const float* v) {
  auto_pan* d = (auto_pan*)p;
  d->ticks = (float)sample_rate / (float)APN_EVERY;
  d->beats = 2.0f;
  d->seed = 63870u;
  const float k = 1.0f / le_tanf(fminf(150.0f / d->ticks, 0.5f) * 3.1415927f);
  d->b = 1.0f / (k + 1.0f);
  d->a = (1.0f - k) / (k + 1.0f);
  fx_song_init(&d->song, sample_rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_APN_PARAMS);
  apn_coefficients(d);
  apn_draw_wave(d);
  (void)apn_reset(d);
}

static void apn_set_values(void* p, const float* v) {
  auto_pan* d = (auto_pan*)p;
  const float wave = d->v.now[LE_IFX_APN_WAVE], sync = d->v.now[LE_IFX_APN_SYNC];
  const float offset = d->v.now[LE_IFX_APN_OFFSET], beats = d->v.now[LE_IFX_APN_BEATS];
  const int moves = v[LE_IFX_APN_PHASE] != d->v.now[LE_IFX_APN_PHASE] ||
                    v[LE_IFX_APN_SPIN_ON] != d->v.now[LE_IFX_APN_SPIN_ON];
  fx_glide_to(&d->v, v, apn_jumps);
  apn_coefficients(d);
  const int starts = v[LE_IFX_APN_WAVE] != wave || v[LE_IFX_APN_SYNC] != sync ||
                     v[LE_IFX_APN_OFFSET] != offset || v[LE_IFX_APN_BEATS] != beats;
  if (v[LE_IFX_APN_WAVE] != wave) apn_draw_wave(d);
  if (starts && v[LE_IFX_APN_SYNC] >= 0.5f) {
    d->cycle = NAN;
  } else if (starts || moves) {
    apn_place(d);
  }
}

static void apn_set_tempo(void* p, float bpm) {
  auto_pan* d = (auto_pan*)p;
  const float beats = (bpm > 0.0f ? bpm : 120.0f) / 60.0f;
  if (beats == d->beats) return;
  d->beats = beats;
  apn_coefficients(d);
}

static void apn_set_beat(void* p, const le_inst_beat* beat) {
  auto_pan* d = (auto_pan*)p;
  fx_song_set(&d->song, beat);
  if (beat->jumped) d->cycle = NAN;
}

/* -1..1 */
static float apn_random(auto_pan* d) {
  d->seed = d->seed * 1664525u + 1013904223u;
  const union {
    uint32_t i;
    float f;
  } u = {0x3F800000u | (d->seed & 0x007FFFFFu)};
  return u.f * 2.0f - 3.0f;
}

/* The random wave draws four times a cycle, the sides as unlike as its width. */
static void apn_draw(auto_pan* d) {
  d->clock += d->by[0] * 4.0f / (float)APN_WAVE;
  if (d->clock <= 1.0f) return;
  d->clock -= (float)(int32_t)d->clock;
  const float shared = apn_random(d), own = apn_random(d);
  const float w = d->v.now[LE_IFX_APN_WIDTH] * d->v.now[LE_IFX_APN_WIDTH];
  d->held[0] = shared * (1.0f - w) + w * own;
  d->held[1] = shared * (1.0f - w) - w * own;
}

/* At frame `i` of the block. A wave at the tempo starts over with each of its
 * cycles in the song. */
static void apn_tick(auto_pan* d, int32_t i) {
  const int random = d->v.now[LE_IFX_APN_WAVE] == (float)APN_RANDOM;
  const double beats = (double)kFxLfoBeats[(int)d->v.now[LE_IFX_APN_BEATS]];
  double turn;
  if (apn_is(d, LE_IFX_APN_SYNC) && fx_song_starts(&d->song, i, beats, &d->cycle, &turn)) {
    apn_start(d, turn);
  }
  if (random) apn_draw(d);
  for (int k = 0; k < 2; ++k) {
    apn_side* s = &d->side[k];
    s->phase = apn_wrap(d->by[k] + s->phase);
    const int32_t at = (int32_t)s->phase;
    float x = random ? d->held[k]
                     : d->wave[at] + (s->phase - (float)at) * (d->wave[at + 1] - d->wave[at]);
    if (!apn_is(d, LE_IFX_APN_LFO_ON)) x = 0.0f;
    s->out = d->b * x + d->b * s->in - d->a * s->out;
    s->in = x;
    const float bent = le_atanf(s->out * d->bend) * d->top;
    const float target = (1.0f + (apn_is(d, LE_IFX_APN_INVERT) ? -bent : bent)) * 0.5f;
    s->step = (target - s->gain) * (1.0f / (float)APN_EVERY);
  }
}

static void apn_process(void* p, float* left, float* right, int32_t frames) {
  auto_pan* d = (auto_pan*)p;
  float* io[2] = {left, right};
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) apn_coefficients(d);
    const float amount = d->v.now[LE_IFX_APN_AMOUNT];
    for (int32_t i = at; i < at + n; ++i) {
      if (d->count == 0) apn_tick(d, i);
      d->count = d->count + 1 < APN_EVERY ? d->count + 1 : 0;
      for (int k = 0; k < 2; ++k) {
        apn_side* s = &d->side[k];
        io[k][i] = io[k][i] * (1.0f - amount) + io[k][i] * s->gain * amount;
        s->gain += s->step;
      }
    }
    at += n;
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_auto_pan = {
    .id = LE_INST_FX_AUTO_PAN,
    .params = LE_IFX_APN_PARAMS,
    .size = apn_size,
    .def = apn_default,
    .clamp = apn_clamp,
    .init = apn_init,
    .set_values = apn_set_values,
    .set_tempo = apn_set_tempo,
    .set_beat = apn_set_beat,
    .reset = apn_reset,
    .process = apn_process,
};
