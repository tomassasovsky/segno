/*
 * instrument_fx_old_auto_filter.c — the older Auto Filter after an instrument
 * (SEG-109, LE_INST_FX_OLD_AUTO_FILTER in instrument_fx.h): a filter that a
 * wave and the level of the sound move in semitones. The wave takes a step
 * every 100 frames and the filter one every 10, in straight lines between.
 */
#include "instrument_fx_circuits.h"
#include "instrument_fx_dsp.h"
#include "instrument_fx_lfo.h"

enum { OAF_FILTER_EVERY = 10, OAF_WAVE_EVERY = 100, OAF_WAVE = 512 };
enum { OAF_CLEAN, OAF_OSR, OAF_MS2, OAF_SMP, OAF_PRD };
enum { OAF_RANDOM = 5, OAF_RANDOM_TOGETHER };

/* A setting on its way to where the last step put it. */
typedef struct oaf_line {
  float now, by;
} oaf_line;

typedef struct oaf_channel {
  double fast, slow; /* the level, smoothed twice */
  float phase, clock, drawn; /* the wave's */
  uint32_t seed;
  double wave, wave_by; /* as the filter has it */
  float held;
  oaf_line hz, g;
  float state[2][3]; /* the clean sections' low, band and last input */
  fx_circuit circuit;
} oaf_channel;

typedef struct old_auto_filter {
  fx_glide v;
  float rate, beats; /* a second, both */
  double attack, release, slow;
  float by[2]; /* wave steps a step */
  fx_song song;
  double cycle, take; /* of the song's: the wave's, and between its takes when it is held */
  int32_t type, circuit, steep;
  int32_t count;
  int32_t fresh; /* the next step of the filter arrives at once */
  oaf_line k[2], level, resonance;
  float weights[3];
  fx_circuit_shape shape;
  oaf_channel ch[2];
} old_auto_filter;

static size_t oaf_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(old_auto_filter);
}

static float oaf_default(int32_t p) {
  switch (p) {
    case LE_IFX_OAF_ON:
    case LE_IFX_OAF_STEEP:
    case LE_IFX_OAF_LFO_ON:
      return 1.0f;
    case LE_IFX_OAF_CUTOFF:
      return 127.0f;
    case LE_IFX_OAF_LIMIT:
      return 135.0f;
    case LE_IFX_OAF_ATTACK:
      return 6.0f;
    case LE_IFX_OAF_RELEASE:
      return 200.0f;
    case LE_IFX_OAF_LFO_RATE:
      return 0.11f;
    case LE_IFX_OAF_LFO_BEATS:
      return 4.0f;
    case LE_IFX_OAF_LFO_PHASE:
      return 180.0f;
    case LE_IFX_OAF_LFO_GRID:
      return 2.0f;
    default:
      return 0.0f;
  }
}

static float oaf_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_OAF_TYPE:
    case LE_IFX_OAF_CIRCUIT:
      return fx_choice(v, 4.0f);
    case LE_IFX_OAF_CUTOFF:
      return fx_clamp(v, 20.0f, 135.0f);
    case LE_IFX_OAF_LIMIT:
      return fx_clamp(v, 127.0f, 135.0f);
    case LE_IFX_OAF_RESONANCE:
      return fx_clamp(v, 0.0f, 1.25f);
    case LE_IFX_OAF_MORPH:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_OAF_DRIVE:
      return fx_clamp(v, 0.0f, 24.0f);
    case LE_IFX_OAF_ENV_AMOUNT:
      return fx_clamp(v, -127.0f, 127.0f);
    case LE_IFX_OAF_ATTACK:
      return fx_clamp(v, 0.1f, 30.0f);
    case LE_IFX_OAF_RELEASE:
      return fx_clamp(v, 0.1f, 400.0f);
    case LE_IFX_OAF_LFO_AMOUNT:
      return fx_clamp(v, 0.0f, 30.0f);
    case LE_IFX_OAF_LFO_WAVE:
      return fx_choice(v, 6.0f);
    case LE_IFX_OAF_LFO_RATE:
      return fx_clamp(v, 0.01f, 10.0f);
    case LE_IFX_OAF_LFO_BEATS:
      return fx_choice(v, 21.0f);
    case LE_IFX_OAF_LFO_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case LE_IFX_OAF_LFO_PHASE:
    case LE_IFX_OAF_LFO_OFFSET:
      return fx_clamp(v, 0.0f, 360.0f);
    case LE_IFX_OAF_LFO_GRID:
      return fx_choice(v, 9.0f);
    default:
      return fx_switch(v);
  }
}

static int oaf_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_OAF_CUTOFF:
    case LE_IFX_OAF_LIMIT:
    case LE_IFX_OAF_RESONANCE:
    case LE_IFX_OAF_MORPH:
    case LE_IFX_OAF_DRIVE:
    case LE_IFX_OAF_ENV_AMOUNT:
    case LE_IFX_OAF_LFO_AMOUNT:
    case LE_IFX_OAF_LFO_RATE:
      return 0;
    default:
      return 1;
  }
}

static int oaf_is(const old_auto_filter* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* ---- the settings ---- */

/* Beats between the takes of the held wave. */
static const float kOafGrid[10] = {0.125f, 0.25f, 0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f, 3.0f, 4.0f};

static int oaf_quantizes(const old_auto_filter* d) {
  return oaf_is(d, LE_IFX_OAF_LFO_QUANTIZE) && oaf_is(d, LE_IFX_OAF_LFO_ON);
}

static void oaf_rates(old_auto_filter* d) {
  const float* v = d->v.now;
  const int sync = oaf_is(d, LE_IFX_OAF_LFO_SYNC);
  const float hz =
      sync ? d->beats / kFxLfoBeats[(int)v[LE_IFX_OAF_LFO_BEATS]] : v[LE_IFX_OAF_LFO_RATE];
  const float steps = d->rate / (float)OAF_WAVE_EVERY;
  const float spin = !sync && oaf_is(d, LE_IFX_OAF_LFO_SPIN_ON) ? v[LE_IFX_OAF_LFO_SPIN] : 0.0f;
  d->by[0] = (float)OAF_WAVE * hz / steps;
  d->by[1] = (float)OAF_WAVE * (hz * (1.0f + spin)) / steps;
}

/* What does not move with the filter's steps. */
static void oaf_settings(old_auto_filter* d) {
  const float* v = d->v.now;
  const double rate = (double)d->rate, attack = (double)v[LE_IFX_OAF_ATTACK];
  d->attack = le_exp(-1.0 / (0.001 * attack * rate));
  d->release = le_exp(-1.0 / (0.001 * (double)v[LE_IFX_OAF_RELEASE] * rate));
  d->slow = le_exp(-1.0 / (0.001 * 6.0 * attack * rate));
  d->type = (int32_t)v[LE_IFX_OAF_TYPE];
  d->steep = oaf_is(d, LE_IFX_OAF_STEEP);
  d->circuit = d->type <= FX_PASS_HIGH            ? (int32_t)v[LE_IFX_OAF_CIRCUIT]
               : oaf_is(d, LE_IFX_OAF_OSR_CIRCUIT) ? OAF_OSR
                                                   : OAF_CLEAN;
  oaf_rates(d);
}

/* ---- the filter's steps ---- */

static void oaf_line_to(oaf_line* l, float to, int at_once) {
  if (at_once) l->now = to;
  l->by = (to - l->now) / (float)OAF_FILTER_EVERY;
}

/* A note number as a frequency, by a straight line between fifths of a
 * semitone. */
static float oaf_hz(const old_auto_filter* d, float note) {
  const float u = fx_clamp(5.0f * note + 1381.8816f, 0.0f, 2400.0f);
  const int32_t i = (int32_t)u;
  const float low = le_exp2f((float)(i - 1200) / 60.0f);
  const float hz = low + (u - (float)i) * (le_exp2f((float)(i - 1199) / 60.0f) - low);
  return fminf(hz / (d->rate * 0.5f), 0.98f) * (d->rate * 0.5f);
}

static void oaf_step(old_auto_filter* d) {
  const float* v = d->v.now;
  const int at_once = d->fresh;
  const float r = v[LE_IFX_OAF_RESONANCE], x = 4.0f * v[LE_IFX_OAF_MORPH];
  d->fresh = 0;
  if (d->circuit == OAF_CLEAN) {
    const float q = fx_ringing(fminf(r, 0.9f));
    oaf_line_to(&d->k[0], 2.0f * (1.0f - q), at_once);
    oaf_line_to(&d->k[1], 2.0f * (1.0f - q * 0.5f), at_once);
    fx_pass_weights(d->type, x, d->weights);
  } else {
    static const fx_circuit_kind kinds[5] = {0, FX_CIRCUIT_OSR, FX_CIRCUIT_MS2, FX_CIRCUIT_SMP,
                                             FX_CIRCUIT_PRD};
    fx_circuit_shape_set(&d->shape, kinds[d->circuit], d->type, d->steep, x, (double)d->rate);
    /* the morph takes no drive */
    const float drive = d->type == FX_PASS_MORPH ? 0.0f : v[LE_IFX_OAF_DRIVE];
    oaf_line_to(&d->level, (d->circuit == OAF_PRD ? 0.275f : 1.0f) * le_exp10f(drive * 0.05f),
                at_once);
    oaf_line_to(&d->resonance, r, at_once);
  }
  for (int k = 0; k < 2; ++k) {
    oaf_channel* c = &d->ch[k];
    const float note = v[LE_IFX_OAF_CUTOFF] + v[LE_IFX_OAF_ENV_AMOUNT] * (float)c->slow +
                       v[LE_IFX_OAF_LFO_AMOUNT] * (float)c->wave;
    const float hz = oaf_hz(d, fminf(note, v[LE_IFX_OAF_LIMIT]));
    c->wave += c->wave_by;
    if (d->circuit == OAF_CLEAN) {
      const double turn = fmin((double)hz, 0.48 * (double)d->rate) / (double)d->rate;
      oaf_line_to(&c->g, (float)le_tan(3.141592653589793 * turn), at_once);
    } else {
      oaf_line_to(&c->hz, hz, at_once);
    }
  }
}

/* ---- the wave ---- */

/* What side `k`'s wave says. */
static float oaf_wave(const old_auto_filter* d, int k) {
  const int kind = (int)d->v.now[LE_IFX_OAF_LFO_WAVE];
  const oaf_channel* c = &d->ch[k];
  if (kind == OAF_RANDOM_TOGETHER) return d->ch[0].drawn;
  if (kind == OAF_RANDOM) return c->drawn;
  int32_t i = (int32_t)c->phase;
  if (i > OAF_WAVE - 1) i = OAF_WAVE - 1;
  const float a = fx_lfo_point(kind, i);
  return a + (c->phase - (float)i) * (fx_lfo_point(kind, i + 1) - a);
}

/* The next value of side `k`'s wave. */
static float oaf_wave_next(old_auto_filter* d, int k) {
  oaf_channel* c = &d->ch[k];
  c->phase += d->by[k];
  c->phase -= (float)OAF_WAVE * floorf(c->phase / (float)OAF_WAVE);
  /* the random ones draw four times a cycle */
  c->clock += 4.0f * d->by[k] / (float)OAF_WAVE;
  if (c->clock > 1.0f) {
    c->clock -= floorf(c->clock);
    c->drawn = fx_white(&c->seed);
  }
  return oaf_wave(d, k);
}

static void oaf_wave_step(old_auto_filter* d) {
  const int on = oaf_is(d, LE_IFX_OAF_LFO_ON), quantizes = oaf_quantizes(d);
  for (int k = 0; k < 2; ++k) {
    oaf_channel* c = &d->ch[k];
    const float x = oaf_wave_next(d, k);
    if (quantizes) {
      c->wave = (double)c->held;
      c->wave_by = 0.0;
      continue;
    }
    c->wave_by = ((double)(on ? x : 0.0f) - c->wave) / 10.0;
  }
}

/* Where the wave stands before its next step, `turn` into its cycle. */
static void oaf_wave_start(old_auto_filter* d, double turn) {
  const float* v = d->v.now;
  const int sync = oaf_is(d, LE_IFX_OAF_LFO_SYNC);
  const float from = sync ? v[LE_IFX_OAF_LFO_OFFSET] : 0.0f;
  float ahead = v[LE_IFX_OAF_LFO_PHASE];
  if (!sync && oaf_is(d, LE_IFX_OAF_LFO_SPIN_ON)) ahead = 0.0f;
  for (int k = 0; k < 2; ++k) {
    float at = from + (k == 0 ? 0.0f : ahead);
    if (at >= 360.0f) at -= 360.0f;
    /* at the tempo a cycle starts with its first step, which the first frame
     * of all does not take */
    const float phase = at * ((float)OAF_WAVE / 360.0f) + (float)(turn * (double)OAF_WAVE) +
                        (sync && d->count == 0 ? d->by[k] : 0.0f);
    d->ch[k].phase = phase - (float)OAF_WAVE * floorf(phase / (float)OAF_WAVE);
    d->ch[k].clock = from / 360.0f + fx_lfo_drawn(turn);
  }
}

/* A wave at the tempo starts over with each of its cycles in the song. */
static void oaf_wave_follow(old_auto_filter* d, int32_t i) {
  const double beats = (double)kFxLfoBeats[(int)d->v.now[LE_IFX_OAF_LFO_BEATS]];
  double turn;
  if (oaf_is(d, LE_IFX_OAF_LFO_SYNC) && fx_song_starts(&d->song, i, beats, &d->cycle, &turn)) {
    oaf_wave_start(d, turn);
  }
}

/* ---- starting over ---- */

static void oaf_clear_filter(old_auto_filter* d) {
  d->fresh = 1;
  for (int k = 0; k < 2; ++k) {
    memset(d->ch[k].state, 0, sizeof(d->ch[k].state));
    memset(&d->ch[k].circuit, 0, sizeof(d->ch[k].circuit));
  }
}

static int oaf_reset(void* p) {
  old_auto_filter* d = (old_auto_filter*)p;
  d->count = 0;
  d->cycle = d->take = NAN;
  oaf_clear_filter(d);
  oaf_wave_start(d, 0.0);
  for (int k = 0; k < 2; ++k) {
    oaf_channel* c = &d->ch[k];
    c->fast = c->slow = c->wave = c->wave_by = 0.0;
    c->drawn = c->held = 0.0f;
  }
  return 1;
}

static void oaf_init(void* p, int32_t sample_rate, const float* v) {
  old_auto_filter* d = (old_auto_filter*)p;
  d->rate = (float)sample_rate;
  d->beats = 2.0f;
  d->ch[0].seed = 0x1F123BB5u;
  d->ch[1].seed = 0x5A3C91E7u;
  fx_song_init(&d->song, sample_rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_OAF_PARAMS);
  oaf_settings(d);
  (void)oaf_reset(d);
}

static void oaf_set_values(void* p, const float* v) {
  old_auto_filter* d = (old_auto_filter*)p;
  static const int32_t starts[5] = {LE_IFX_OAF_LFO_SYNC, LE_IFX_OAF_LFO_BEATS,
                                    LE_IFX_OAF_LFO_SPIN_ON, LE_IFX_OAF_LFO_PHASE,
                                    LE_IFX_OAF_LFO_OFFSET};
  const int32_t type = d->type, circuit = d->circuit, steep = d->steep;
  const int quantized = oaf_quantizes(d);
  int again = 0;
  for (int i = 0; i < 5; ++i) again |= d->v.now[starts[i]] != v[starts[i]];
  fx_glide_to(&d->v, v, oaf_jumps);
  oaf_settings(d);
  if (d->type != type || d->circuit != circuit || d->steep != steep) {
    oaf_clear_filter(d);
  }
  /* the first take is at once: what the last step set going must not run on */
  if (oaf_quantizes(d) && !quantized) d->take = NAN;
  if (again && oaf_is(d, LE_IFX_OAF_LFO_SYNC)) {
    d->cycle = NAN;
  } else if (again) {
    oaf_wave_start(d, 0.0);
  }
}

static void oaf_set_tempo(void* p, float bpm) {
  old_auto_filter* d = (old_auto_filter*)p;
  const float beats = (bpm > 0.0f ? bpm : 120.0f) / 60.0f;
  if (beats == d->beats) return;
  d->beats = beats;
  oaf_rates(d);
}

static void oaf_set_beat(void* p, const le_inst_beat* beat) {
  old_auto_filter* d = (old_auto_filter*)p;
  fx_song_set(&d->song, beat);
  if (beat->jumped) d->cycle = d->take = NAN;
}

/* ---- the effect ---- */

/* What is due before the audio of frame `i` of the block. */
static void oaf_events(old_auto_filter* d, int32_t i) {
  const int quantizes = oaf_quantizes(d);
  const double beats = (double)kOafGrid[(int)d->v.now[LE_IFX_OAF_LFO_GRID]];
  double turn;
  int first = d->count == 0;
  if (first) oaf_wave_follow(d, i);
  if (quantizes && fx_song_starts(&d->song, i, beats, &d->take, &turn)) {
    /* the filter goes by what was held; the wave then holds what it says */
    d->fresh = 1;
    oaf_step(d);
    first = 0;
    for (int k = 0; k < 2; ++k) d->ch[k].held = oaf_wave(d, k);
  }
  if (d->count > 0 && d->count % OAF_WAVE_EVERY == 0) {
    oaf_wave_follow(d, i);
    oaf_wave_step(d);
  }
  if (first || (d->count % OAF_FILTER_EVERY == 0 && !quantizes) || d->fresh) oaf_step(d);
  d->count = d->count + 1 < 1000000 ? d->count + 1 : OAF_WAVE_EVERY;
}

static float oaf_clean_run(const old_auto_filter* d, oaf_channel* c, float x) {
  const float g = c->g.now;
  for (int n = 0; n < (d->steep ? 2 : 1); ++n) {
    float* s = c->state[n];
    const float k = d->k[n].now, a = g + k, h = g / (g * a + 1.0f);
    const float e = x + s[2] - 2.0f * s[0];
    const float low = s[0] + g * h * e + 2.0f * h * s[1];
    const float band = s[1] + h * e - 2.0f * h * a * s[1];
    s[2] = x;
    s[0] = low;
    s[1] = band;
    x = d->weights[0] * low + d->weights[1] * band + d->weights[2] * (x - k * band - low);
  }
  return x;
}

static void oaf_process(void* p, float* left, float* right, int32_t frames) {
  old_auto_filter* d = (old_auto_filter*)p;
  float* io[2] = {left, right};
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) oaf_settings(d);
    const double out = d->circuit == OAF_PRD ? 1.0 / 0.275 : 1.0;
    for (int32_t i = at; i < at + n; ++i) {
      oaf_events(d, i);
      d->k[0].now += d->k[0].by;
      d->k[1].now += d->k[1].by;
      d->level.now += d->level.by;
      d->resonance.now += d->resonance.by;
      for (int k = 0; k < 2; ++k) {
        oaf_channel* c = &d->ch[k];
        const float x = io[k][i];
        const double a = (double)fabsf(x);
        c->g.now += c->g.by;
        c->hz.now += c->hz.by;
        io[k][i] = d->circuit == OAF_CLEAN
                       ? oaf_clean_run(d, c, x)
                       : (float)(out * fx_circuit_run(&d->shape, &c->circuit,
                                                      (double)(x * d->level.now), c->hz.now,
                                                      d->resonance.now));
        c->fast = a + (c->fast <= a ? d->attack : d->release) * (c->fast - a);
        c->slow = c->fast + d->slow * (c->slow - c->fast);
      }
    }
    at += n;
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_old_auto_filter = {
    .id = LE_INST_FX_OLD_AUTO_FILTER,
    .params = LE_IFX_OAF_PARAMS,
    .size = oaf_size,
    .def = oaf_default,
    .clamp = oaf_clamp,
    .init = oaf_init,
    .set_values = oaf_set_values,
    .set_tempo = oaf_set_tempo,
    .set_beat = oaf_set_beat,
    .reset = oaf_reset,
    .process = oaf_process,
};
