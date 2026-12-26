/*
 * instrument_fx_auto_filter.c — Auto Filter after an instrument (SEG-109,
 * LE_INST_FX_AUTO_FILTER in instrument_fx.h): ten kinds of filter, moved by a
 * wave and by the level of the sound, worked out again every frame. Its plain
 * filters are here, with one that hisses and bends inside; the other two
 * circuits are instrument_fx_circuits.h's.
 */
#include "instrument_fx_circuits.h"
#include "instrument_fx_dsp.h"

/* The kinds after the five passes. */
enum { AFL_DJ = 5, AFL_COMB, AFL_RESAMPLE, AFL_NOTCH_LOW, AFL_VOWEL };
enum { AFL_SVF, AFL_DFM, AFL_MS2, AFL_PRD };
enum { AFL_WANDER = 6, AFL_RANDOM };
enum { AFL_FORMANTS = 5, AFL_SECTIONS = 5 };

/* A clock that says when to take a new value. */
typedef struct afl_clock {
  double phase, before;
} afl_clock;

/* A state-variable filter: how it is set, and its two states. */
typedef struct afl_svf {
  float g, k, h;
  float low, band, high; /* how much of each it passes */
} afl_svf;

typedef struct afl_dfm {
  float s[2];
} afl_dfm;

typedef struct afl_channel {
  double phase; /* the wave's */
  afl_clock grid, env_grid, sampler;
  float wave_held, env_held;
  float held, held_for; /* the level's peak, and for how many frames */
  float level;
  float key[2];
  float moved; /* what moves the filter, a frame ago */
  float turned; /* the DJ kind's control, a frame ago */
  float hz;
  afl_svf svf[AFL_SECTIONS];
  float state[AFL_SECTIONS][2];
  afl_dfm dfm[2];
  fx_circuit circuit;
  float sampled;
  double delay; /* the comb's */
  float* mem;
} afl_channel;

typedef struct auto_filter {
  fx_glide v;
  float rate, tempo;
  int32_t type, circuit;
  int32_t steep, sections;
  double wave_by[2], grid_by, env_by;
  double lean; /* added to each step of a wave at the tempo, to stay with the song */
  float offset, ahead;
  float random[2], random_from[2], sampled[2], smooth;
  double wave_before;
  uint32_t seed;
  float amount, env_amount, attack, release, hold;
  afl_svf key;
  float drive_in, drive_out, drive_mix;
  float dry, wet;
  float dfm_drive, dfm_q, dfm_second, dfm_mode;
  float hiss, hiss_up, hiss_down;
  fx_circuit_shape shape;
  float circuit_in, circuit_out;
  float comb_ease, comb_forward, comb_back, comb_level;
  float formant_hz[AFL_FORMANTS], formant_gain[AFL_FORMANTS];
  int32_t fresh; /* nothing has played since the filter was cleared */
  fx_song song;
  int32_t frames, at, count;
  afl_channel ch[2];
  float mem[];
} auto_filter;

static int32_t afl_frames(int32_t rate) { return rate / 40 + 8; }

static size_t afl_size(int32_t sample_rate) {
  return sizeof(auto_filter) + 2 * (size_t)afl_frames(sample_rate) * sizeof(float);
}

static float afl_default(int32_t p) {
  switch (p) {
    case LE_IFX_AFL_ON:
    case LE_IFX_AFL_STEEP:
    case LE_IFX_AFL_LFO_HZ:
    case LE_IFX_AFL_LFO_SECONDS:
    case LE_IFX_AFL_HOLD:
    case LE_IFX_AFL_KEY_MONO:
    case LE_IFX_AFL_OUTPUT:
    case LE_IFX_AFL_DRY_WET:
      return 1.0f;
    case LE_IFX_AFL_MORPH_SLOPE:
      return 2.0f;
    case LE_IFX_AFL_FREQUENCY:
      return 10000.0f;
    case LE_IFX_AFL_LFO_BEATS:
      return 4.0f;
    case LE_IFX_AFL_LFO_SIXTEENTHS:
      return 16.0f;
    case LE_IFX_AFL_LFO_STEPS:
      return 8.0f;
    case LE_IFX_AFL_LFO_GRID:
    case LE_IFX_AFL_ENV_GRID:
      return -4.0f;
    case LE_IFX_AFL_ATTACK:
      return 0.001f;
    case LE_IFX_AFL_RELEASE:
      return 0.25f;
    case LE_IFX_AFL_KEY_MODE:
      return 5.0f;
    case LE_IFX_AFL_KEY_FREQUENCY:
      return 200.0f;
    case LE_IFX_AFL_KEY_Q:
      return 0.7071068f;
    default:
      return 0.0f;
  }
}

static float afl_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_AFL_TYPE:
      return fx_choice(v, 9.0f);
    case LE_IFX_AFL_MORPH_SLOPE:
      return fx_choice(v, 3.0f);
    case LE_IFX_AFL_CIRCUIT:
      return fx_choice(v, 4.0f);
    case LE_IFX_AFL_FREQUENCY:
      return fx_clamp(v, 20.0f, 20000.0f);
    case LE_IFX_AFL_RESONANCE:
    case LE_IFX_AFL_MORPH:
    case LE_IFX_AFL_DRIVE:
    case LE_IFX_AFL_FORMANT:
    case LE_IFX_AFL_LFO_AMOUNT:
    case LE_IFX_AFL_LFO_SMOOTH:
    case LE_IFX_AFL_OUTPUT:
    case LE_IFX_AFL_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_AFL_DJ_CONTROL:
    case LE_IFX_AFL_LFO_BEND:
    case LE_IFX_AFL_ENV_AMOUNT:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_AFL_PITCH:
      return fx_choice(v + 36.0f, 72.0f) - 36.0f;
    case LE_IFX_AFL_LFO_WAVE:
      return fx_choice(v, 7.0f);
    case LE_IFX_AFL_LFO_TIME:
      return fx_choice(v, 5.0f);
    case LE_IFX_AFL_LFO_HZ:
      return fx_clamp(v, 0.1f, 60.0f);
    case LE_IFX_AFL_LFO_SECONDS:
      return fx_clamp(v, 0.1f, 200.0f);
    case LE_IFX_AFL_LFO_BEATS:
      return fx_choice(v, 21.0f);
    case LE_IFX_AFL_LFO_SIXTEENTHS:
      return fx_choice(v - 1.0f, 63.0f) + 1.0f;
    case LE_IFX_AFL_LFO_PHASE:
    case LE_IFX_AFL_LFO_OFFSET:
      return fx_clamp(v, 0.0f, 360.0f);
    case LE_IFX_AFL_LFO_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case LE_IFX_AFL_LFO_QUANTIZE:
      return fx_choice(v, 2.0f);
    case LE_IFX_AFL_LFO_STEPS:
      return fx_choice(v - 2.0f, 62.0f) + 2.0f;
    case LE_IFX_AFL_LFO_GRID:
    case LE_IFX_AFL_ENV_GRID:
      return fx_choice(v + 6.0f, 6.0f) - 6.0f;
    case LE_IFX_AFL_ATTACK:
      return fx_clamp(v, 0.0f, 0.1f);
    case LE_IFX_AFL_RELEASE:
      return fx_clamp(v, 0.0f, 3.0f);
    case LE_IFX_AFL_KEY_MODE:
      return fx_choice(v, 5.0f);
    case LE_IFX_AFL_KEY_FREQUENCY:
      return fx_clamp(v, 30.0f, 15000.0f);
    case LE_IFX_AFL_KEY_Q:
      return fx_clamp(v, 0.1f, 12.0f);
    case LE_IFX_AFL_KEY_GAIN:
      return fx_clamp(v, -15.0f, 15.0f);
    default:
      return fx_switch(v);
  }
}

static int afl_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_AFL_FREQUENCY:
    case LE_IFX_AFL_RESONANCE:
    case LE_IFX_AFL_MORPH:
    case LE_IFX_AFL_DRIVE:
    case LE_IFX_AFL_DJ_CONTROL:
    case LE_IFX_AFL_FORMANT:
    case LE_IFX_AFL_LFO_AMOUNT:
    case LE_IFX_AFL_LFO_HZ:
    case LE_IFX_AFL_LFO_BEND:
    case LE_IFX_AFL_ENV_AMOUNT:
    case LE_IFX_AFL_OUTPUT:
    case LE_IFX_AFL_DRY_WET:
      return 0;
    default:
      return 1;
  }
}

static int afl_is(const auto_filter* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* ---- the plain filter ---- */

static void afl_svf_tune(afl_svf* f, float g) {
  f->g = g;
  f->h = g / (g * (g + f->k) + 1.0f);
}

static float afl_svf_run(const afl_svf* f, float* s, float x) {
  const float e = x - s[1];
  const float by = f->h * (e - (f->g + f->k) * s[0]), up = f->h * (s[0] + f->g * e);
  const float band = s[0] + by, low = s[1] + up;
  const float high = x - f->k * band - low;
  s[0] += 2.0f * by;
  s[1] += 2.0f * up;
  return f->low * low + f->band * band + f->high * high;
}

/* A section that passes `weights`, ringing by `share` of `q`. */
static afl_svf afl_section(const float weights[3], float q, float share) {
  return (afl_svf){
      .k = 2.0f * (1.0f - share * q), .low = weights[0], .band = weights[1], .high = weights[2]};
}

/* A resonance as the plain filters take it: less of it at the very top. */
static float afl_resonance(float r) {
  return fx_ringing(fmaxf(r <= 0.9f ? r : 0.9f + 0.5f * (r - 0.9f), 0.0f));
}

/* ---- the settings ---- */

/* Whole notes a cycle. */
static const float kAflNotes[22] = {
    8.0f,         6.0f,         4.0f,         3.0f,         2.0f,        1.5f,
    1.0f,         0.75f,        0.5f,         0.375f,       1.0f / 3.0f, 0.3125f,
    0.25f,        0.1875f,      1.0f / 6.0f,  0.125f,       1.0f / 12.0f, 1.0f / 16.0f,
    1.0f / 24.0f, 1.0f / 32.0f, 1.0f / 48.0f, 1.0f / 64.0f};

/* How fast the wave and what holds it go. */
static void afl_rates(auto_filter* d) {
  const float* v = d->v.now;
  const int time = (int)v[LE_IFX_AFL_LFO_TIME];
  const float notes = kAflNotes[(int)v[LE_IFX_AFL_LFO_BEATS]];
  float hz;
  switch (time) {
    case 0:
      hz = fx_log_param(v[LE_IFX_AFL_LFO_HZ], 0.1f, 60.0f);
      break;
    case 1:
      hz = 1.0f / v[LE_IFX_AFL_LFO_SECONDS];
      break;
    case 2:
      hz = d->tempo / (240.0f * notes);
      break;
    case 3:
      hz = d->tempo / (240.0f * notes * 0.6666667f);
      break;
    case 4:
      hz = d->tempo / (240.0f * notes * 1.5f);
      break;
    default:
      hz = d->tempo / (240.0f * v[LE_IFX_AFL_LFO_SIXTEENTHS] * 0.0625f);
      break;
  }
  const double by = (double)hz / (double)d->rate;
  const float spin = afl_is(d, LE_IFX_AFL_LFO_SPIN_ON) ? v[LE_IFX_AFL_LFO_SPIN] : 0.0f;
  d->wave_by[0] = by / (1.0 + (double)spin);
  d->wave_by[1] = by * (1.0 + (double)spin);
  d->ahead = afl_is(d, LE_IFX_AFL_LFO_SPIN_ON) ? 0.0f : v[LE_IFX_AFL_LFO_PHASE] / 360.0f;
  d->offset = time >= 2 ? v[LE_IFX_AFL_LFO_OFFSET] / 360.0f : 0.0f;
  const float grid = d->tempo / (240.0f * fx_exp2(v[LE_IFX_AFL_LFO_GRID]) * d->rate);
  d->grid_by =
      v[LE_IFX_AFL_LFO_QUANTIZE] == 1.0f ? by * (double)v[LE_IFX_AFL_LFO_STEPS] : (double)grid;
  d->env_by = (double)(d->tempo / (240.0f * fx_exp2(v[LE_IFX_AFL_ENV_GRID]) * d->rate));
  const float smooth = v[LE_IFX_AFL_LFO_SMOOTH] * d->rate;
  d->smooth = smooth > 0.0f ? -le_expm1f(-6.9077554f * hz / smooth) : 1.0f;
}

/* The beats of a cycle of the wave at the tempo; 0 for a free one. */
static double afl_beats(const auto_filter* d) {
  const float* v = d->v.now;
  const double notes = (double)kAflNotes[(int)v[LE_IFX_AFL_LFO_BEATS]];
  switch ((int)v[LE_IFX_AFL_LFO_TIME]) {
    case 0:
    case 1:
      return 0.0;
    case 2:
      return 4.0 * notes;
    case 3:
      return 4.0 * notes * 2.0 / 3.0;
    case 4:
      return 6.0 * notes;
    default:
      return 0.25 * (double)v[LE_IFX_AFL_LFO_SIXTEENTHS];
  }
}

/* What is at the tempo goes where the song is. */
static void afl_to_song(auto_filter* d) {
  const float* v = d->v.now;
  const double beats = afl_beats(d);
  const double grid = 4.0 * (double)fx_exp2(v[LE_IFX_AFL_LFO_GRID]);
  const double env_grid = 4.0 * (double)fx_exp2(v[LE_IFX_AFL_ENV_GRID]);
  for (int k = 0; k < 2; ++k) {
    afl_channel* c = &d->ch[k];
    if (beats > 0.0) {
      c->phase = fx_song_turn(&d->song, 0, beats) + (k == 0 ? 0.0 : (double)d->ahead);
      if (c->phase >= 1.0) c->phase -= 1.0;
      if (v[LE_IFX_AFL_LFO_QUANTIZE] == 1.0f) {
        /* the steps are of each side's own cycle */
        const double at = c->phase * (double)v[LE_IFX_AFL_LFO_STEPS];
        c->grid.phase = at - floor(at);
      }
    }
    if (v[LE_IFX_AFL_LFO_QUANTIZE] == 2.0f) c->grid.phase = fx_song_turn(&d->song, 0, grid);
    c->env_grid.phase = fx_song_turn(&d->song, 0, env_grid);
  }
}

/* How far a one-pole goes in a frame that takes `frames` to arrive. */
static float afl_ease(float frames) { return -le_expm1f(-1.0f / fmaxf(frames, 1.0e-6f)); }

/* What listens to the level hears through this. */
static void afl_key_settings(auto_filter* d) {
  const float* v = d->v.now;
  const float level = fx_db(v[LE_IFX_AFL_KEY_GAIN]), root = sqrtf(level);
  float g = fx_tan_half(6.2831855f * v[LE_IFX_AFL_KEY_FREQUENCY] / d->rate);
  float k = 1.0f / v[LE_IFX_AFL_KEY_Q];
  afl_svf* f = &d->key;
  switch ((int)v[LE_IFX_AFL_KEY_MODE]) {
    case 0:
      g /= sqrtf(root);
      k = 1.0f / 0.98f;
      *f = (afl_svf){.k = k, .low = level, .band = k * root, .high = 1.0f};
      break;
    case 1:
      k /= root;
      *f = (afl_svf){.k = k, .low = 1.0f, .band = level * k, .high = 1.0f};
      break;
    case 2:
      g *= sqrtf(root);
      k = 1.0f / 0.98f;
      *f = (afl_svf){.k = k, .low = 1.0f, .band = k * root, .high = level};
      break;
    case 3:
      *f = (afl_svf){.k = k, .low = 1.0f};
      break;
    case 4:
      *f = (afl_svf){.k = k, .band = 1.0f};
      break;
    default:
      *f = (afl_svf){.k = k, .high = 1.0f};
      break;
  }
  afl_svf_tune(f, g);
}

/* The vowels: a, e, i, o and u. */
static const float kAflFormants[AFL_FORMANTS][5] = {{650.0f, 400.0f, 290.0f, 400.0f, 350.0f},
                                                    {1080.0f, 1700.0f, 1870.0f, 800.0f, 600.0f},
                                                    {2650.0f, 2600.0f, 2800.0f, 2600.0f, 2700.0f},
                                                    {2900.0f, 3200.0f, 3250.0f, 2800.0f, 2900.0f},
                                                    {3250.0f, 3580.0f, 3540.0f, 3000.0f, 3300.0f}};
static const float kAflLevels[AFL_FORMANTS][5] = {
    {1.0f, 1.0f, 1.0f, 1.0f, 1.0f},
    {0.501187f, 0.199526f, 0.177828f, 0.316228f, 0.1f},
    {0.446684f, 0.251189f, 0.125893f, 0.251189f, 0.141254f},
    {0.398107f, 0.199526f, 0.1f, 0.251189f, 0.199526f},
    {0.079433f, 0.1f, 0.031623f, 0.050119f, 0.050119f}};

static void afl_vowel_settings(auto_filter* d) {
  const float place = d->v.now[LE_IFX_AFL_FORMANT] * 4.0f, morph = d->v.now[LE_IFX_AFL_MORPH];
  const int i = place >= 4.0f ? 3 : (int)place;
  const float f = place - (float)i;
  for (int n = 0; n < AFL_FORMANTS; ++n) {
    const float* hz = &kAflFormants[n][i];
    const float* level = &kAflLevels[n][i];
    d->formant_hz[n] = hz[0] + f * (hz[1] - hz[0]);
    d->formant_gain[n] = morph + (level[0] + f * (level[1] - level[0])) * (1.0f - morph);
  }
}

/* The sections of the kind, all but their frequencies. */
static void afl_section_settings(auto_filter* d) {
  static const float notch[3] = {1.0f, 0.0f, 1.0f}, low[3] = {1.0f, 0.0f, 0.0f};
  const float* v = d->v.now;
  const float r = v[LE_IFX_AFL_RESONANCE];
  afl_svf all[AFL_SECTIONS] = {{0}};
  d->sections = d->steep ? 2 : 1;
  if (d->type == AFL_NOTCH_LOW) {
    const float a = afl_resonance(0.95f * r), b = afl_resonance(0.8f * r);
    all[0] = afl_section(notch, a, 0.999f);
    all[1] = afl_section(notch, a, 0.4995f);
    all[2] = afl_section(low, b, 0.999f);
    all[3] = afl_section(low, b, 0.4995f);
  } else if (d->type == AFL_VOWEL) {
    for (int n = 0; n < AFL_FORMANTS; ++n) {
      all[n] = (afl_svf){.k = 0.1f, .band = d->formant_gain[n] * 0.3f};
    }
  } else if (d->type == AFL_RESAMPLE) {
    all[0] = (afl_svf){.k = 1.4142135f, .low = 1.0f};
  } else if (d->type == AFL_DJ) {
    all[0].high = all[1].low = 1.0f;
  } else {
    float weights[3];
    const float q = afl_resonance(r);
    fx_pass_weights(d->type, 2.0f * v[LE_IFX_AFL_MORPH], weights);
    if (d->type == FX_PASS_MORPH) {
      const int slope = (int)v[LE_IFX_AFL_MORPH_SLOPE];
      d->sections = slope == 3 ? 4 : slope;
      if (slope == 3) weights[1] *= sqrtf((1.0f - r) * (1.0f - r) + 1.0f);
    }
    for (int n = 0; n < 4; ++n) all[n] = afl_section(weights, q, n == 0 ? 0.999f : 0.4995f);
  }
  for (int k = 0; k < 2; ++k) memcpy(d->ch[k].svf, all, sizeof(all));
}

static void afl_dfm_settings(auto_filter* d) {
  static const float modes[4] = {0.0f, 2.0f, 1.0f, 3.0f};
  const float* v = d->v.now;
  const float drive = 0.5f * fx_db(36.0f * v[LE_IFX_AFL_DRIVE]);
  const float q = fx_ringing(v[LE_IFX_AFL_RESONANCE]);
  d->dfm_mode = d->type == FX_PASS_MORPH ? 2.0f * v[LE_IFX_AFL_MORPH] : modes[d->type];
  d->dfm_drive = d->steep ? sqrtf(drive / 0.8f) : drive;
  d->dfm_q = q;
  if (!d->steep) return;
  d->dfm_q = 0.42f * q;
  float near = fx_clamp((1.25f - q) / 0.25f, 0.0f, 1.0f);
  const float near2 = near * near;
  near = near2 * near2 * near;
  const float bent = ((((((17.573586f * q - 60.724113f) * q + 78.849594f) * q - 45.145645f) * q +
                        8.612731f) * q + 1.8347381f) * q);
  d->dfm_second = near * bent + (1.0f - near) * q;
}

static void afl_comb_settings(auto_filter* d) {
  const float r = d->v.now[LE_IFX_AFL_RESONANCE];
  const float s = 0.9f * (1.0f - 2.0f * d->v.now[LE_IFX_AFL_MORPH]);
  d->comb_forward = (1.0f - r) * s;
  d->comb_back = -r * s;
  d->comb_level = (1.0f - fabsf(s) * r) / (fabsf(s) * (1.0f - r) + 1.0f);
}

static void afl_coefficients(auto_filter* d) {
  const float* v = d->v.now;
  d->type = (int32_t)v[LE_IFX_AFL_TYPE];
  d->circuit = d->type <= FX_PASS_MORPH ? (int32_t)v[LE_IFX_AFL_CIRCUIT] % 4 : AFL_SVF;
  d->steep = afl_is(d, LE_IFX_AFL_STEEP);
  afl_rates(d);
  afl_key_settings(d);
  afl_vowel_settings(d);
  afl_section_settings(d);
  const float amount = v[LE_IFX_AFL_LFO_AMOUNT];
  d->amount = amount;
  d->env_amount = v[LE_IFX_AFL_ENV_AMOUNT];
  d->attack = afl_ease(v[LE_IFX_AFL_ATTACK] * d->rate);
  d->release = afl_ease(v[LE_IFX_AFL_RELEASE] * d->rate);
  d->hold = v[LE_IFX_AFL_ATTACK] * d->rate;
  d->wet = v[LE_IFX_AFL_DRY_WET] * v[LE_IFX_AFL_OUTPUT];
  d->dry = 1.0f - v[LE_IFX_AFL_DRY_WET];
  const float drive = v[LE_IFX_AFL_DRIVE], gain = fx_db(36.0f * drive);
  const int whole = (d->type == FX_PASS_MORPH && v[LE_IFX_AFL_MORPH_SLOPE] == 0.0f) ||
                    (d->type >= AFL_DJ && d->type != AFL_NOTCH_LOW);
  d->drive_mix = fminf(5.0f * drive, 1.0f);
  d->drive_in = (whole ? 1.0f : 0.630957f) * gain;
  d->drive_out = whole ? 1.0f : 1.258925f;
  if (d->circuit == AFL_DFM) afl_dfm_settings(d);
  if (d->circuit >= AFL_MS2) {
    fx_circuit_shape_set(&d->shape, d->circuit == AFL_MS2 ? FX_CIRCUIT_MS2 : FX_CIRCUIT_PRD,
                         d->type, d->steep, 2.0f * v[LE_IFX_AFL_MORPH], (double)d->rate);
    d->circuit_in = (d->circuit == AFL_MS2 ? 0.794327974f : 0.275f) * gain;
    d->circuit_out = d->circuit == AFL_MS2 ? 1.2589258f : 3.63636351f;
  }
  if (d->type == AFL_COMB) afl_comb_settings(d);
  d->ch[0].moved = d->ch[1].moved = NAN; /* so the next frame tunes it */
}

/* ---- starting over ---- */

static void afl_clear_filter(auto_filter* d) {
  d->fresh = 1;
  d->hiss = 0.0f;
  d->count = 2;
  for (int k = 0; k < 2; ++k) {
    afl_channel* c = &d->ch[k];
    memset(c->state, 0, sizeof(c->state));
    memset(&c->circuit, 0, sizeof(c->circuit));
    for (int n = 0; n < 2; ++n) c->dfm[n].s[0] = c->dfm[n].s[1] = 1.0e-4f;
    c->sampler = (afl_clock){0.0, 1.0};
    c->sampled = 0.0f;
    for (int32_t n = 0; n < 2; ++n) c->mem[(d->at + d->frames - n) % d->frames] = 0.0f;
  }
}

static int afl_reset(void* p) {
  auto_filter* d = (auto_filter*)p;
  d->at = 0;
  afl_clear_filter(d);
  d->wave_before = 1.0;
  for (int n = 0; n < 2; ++n) d->random[n] = d->random_from[n] = d->sampled[n] = 0.0f;
  d->song.moved = 1;
  for (int k = 0; k < 2; ++k) {
    afl_channel* c = &d->ch[k];
    c->phase = k == 0 ? 0.0 : (double)d->ahead;
    if (c->phase >= 1.0) c->phase -= 1.0;
    c->grid = c->env_grid = (afl_clock){0.0, 1.0};
    c->wave_held = c->env_held = c->held = c->held_for = c->level = 0.0f;
    c->key[0] = c->key[1] = c->turned = 0.0f;
    c->moved = NAN;
  }
  return 1;
}

static void afl_init(void* p, int32_t sample_rate, const float* v) {
  auto_filter* d = (auto_filter*)p;
  d->rate = (float)sample_rate;
  d->tempo = 120.0f;
  d->seed = 0x2545F491u;
  d->frames = afl_frames(sample_rate);
  for (int k = 0; k < 2; ++k) d->ch[k].mem = d->mem + k * d->frames;
  d->hiss_up = afl_ease(0.002f * d->rate);
  d->hiss_down = afl_ease(0.01f * d->rate);
  d->comb_ease = afl_ease(0.005f * d->rate);
  fx_song_init(&d->song, sample_rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_AFL_PARAMS);
  afl_coefficients(d);
  (void)afl_reset(d);
}

static void afl_set_values(void* p, const float* v) {
  auto_filter* d = (auto_filter*)p;
  const int32_t type = d->type, circuit = d->circuit, steep = d->steep, sections = d->sections;
  const float ahead = d->ahead;
  static const int32_t times[7] = {
      LE_IFX_AFL_LFO_TIME,  LE_IFX_AFL_LFO_BEATS, LE_IFX_AFL_LFO_SIXTEENTHS, LE_IFX_AFL_LFO_QUANTIZE,
      LE_IFX_AFL_LFO_STEPS, LE_IFX_AFL_LFO_GRID,  LE_IFX_AFL_ENV_GRID};
  for (int i = 0; i < 7; ++i) d->song.moved |= d->v.now[times[i]] != v[times[i]];
  const int spun = afl_is(d, LE_IFX_AFL_LFO_SPIN_ON);
  fx_glide_to(&d->v, v, afl_jumps);
  afl_coefficients(d);
  if (d->type != type || d->circuit != circuit || d->steep != steep || d->sections != sections) {
    afl_clear_filter(d);
  }
  if (d->ahead != ahead || afl_is(d, LE_IFX_AFL_LFO_SPIN_ON) != spun) {
    d->ch[1].phase = d->ch[0].phase + (double)d->ahead;
    if (d->ch[1].phase >= 1.0) d->ch[1].phase -= 1.0;
  }
}

static void afl_set_tempo(void* p, float bpm) {
  auto_filter* d = (auto_filter*)p;
  if (bpm <= 0.0f) bpm = 120.0f;
  if (bpm == d->tempo) return;
  d->tempo = bpm;
  afl_rates(d);
}

static void afl_set_beat(void* p, const le_inst_beat* beat) {
  fx_song_set(&((auto_filter*)p)->song, beat);
}

/* ---- what moves it ---- */

/* -1..1 */
static float afl_random(auto_filter* d) {
  d->seed ^= d->seed << 13;
  d->seed ^= d->seed >> 17;
  d->seed ^= d->seed << 5;
  const union {
    uint32_t i;
    float f;
  } u = {0x40000000u | (d->seed >> 9)};
  return u.f - 3.0f;
}

static float afl_triangle(float p) { return 1.0f - fabsf(2.0f - fabsf(4.0f * p - 3.0f)); }

/* A phase that hurries through one end of its cycle. */
static float afl_bend(float bend, float p) {
  if (bend == 0.0f) return p;
  const float from = bend > 0.0f ? p - 1.0f : p;
  float e = from * from;
  e *= e;
  e *= e;
  if (bend > 0.0f) return 0.999f * (bend * (1.0f - e) + (1.0f - bend) * p);
  return -bend * e + (1.0f + bend) * p;
}

static float afl_shape(int kind, float p) {
  switch (kind) {
    case 0:
      return fx_sin(afl_triangle(p) * 1.5707964f);
    case 1:
      return afl_triangle(p);
    case 2:
      return p < 0.5f ? 2.0f * p : 2.0f * p - 2.0f;
    case 3:
      return p < 0.5f ? 1.0f : -1.0f;
    case 4:
      return p;
    default:
      return 1.0f - p;
  }
}

/* Whether the clock comes round at this frame. */
static inline int afl_tick(afl_clock* c, double by) {
  const int ticks = c->phase <= c->before;
  c->before = c->phase;
  c->phase += by;
  if (c->phase >= 1.0) c->phase -= 1.0;
  return ticks;
}

/* The wave of each side. */
static void afl_wave(auto_filter* d, float out[2]) {
  const int kind = (int)d->v.now[LE_IFX_AFL_LFO_WAVE];
  double at[2];
  for (int k = 0; k < 2; ++k) {
    at[k] = d->ch[k].phase + (double)d->offset;
    if (at[k] >= 1.0) at[k] -= 1.0;
    d->ch[k].phase += d->wave_by[k] + d->lean;
    if (d->ch[k].phase >= 1.0) d->ch[k].phase -= 1.0;
  }
  if (kind < AFL_WANDER) {
    for (int k = 0; k < 2; ++k) {
      out[k] = afl_shape(kind, afl_bend(d->v.now[LE_IFX_AFL_LFO_BEND], (float)at[k]));
    }
  } else {
    if (at[0] < d->wave_before) {
      for (int n = 0; n < 2; ++n) {
        d->random_from[n] = d->random[n];
        d->random[n] = afl_random(d);
      }
    }
    const float p = (float)at[0], u = fabsf(p * 0.5f - 0.25f);
    const float w = 0.5f * (1.0f + (p < 0.5f ? -16.0f : 16.0f) * u * (0.5f - u));
    float is[2];
    for (int n = 0; n < 2; ++n) {
      d->sampled[n] += (d->random[n] - d->sampled[n]) * d->smooth;
      is[n] = kind == AFL_RANDOM ? d->sampled[n]
                                 : d->random_from[n] + (d->random[n] - d->random_from[n]) * w;
    }
    out[0] = is[0];
    out[1] = is[0] * afl_triangle(d->ahead + 0.25f) + is[1] * afl_triangle(d->ahead);
  }
  d->wave_before = at[0];
}

/* The level of what a side listens to, `x`. */
static float afl_level(auto_filter* d, afl_channel* c, float x) {
  if (afl_is(d, LE_IFX_AFL_HOLD)) {
    const int louder = fabsf(x) > fabsf(c->held);
    c->held_for = fminf(c->held_for + 1.0f, d->hold);
    if (louder || c->held_for >= d->hold) c->held = x;
    if (louder) c->held_for = 0.0f;
    x = c->held;
  }
  const float a = fabsf(x), ease = a > c->level ? d->attack : d->release;
  c->level = c->level * (1.0f - ease) + a * ease;
  const int ticks = afl_tick(&c->env_grid, d->env_by);
  const float e = c->level * d->env_amount;
  if (!afl_is(d, LE_IFX_AFL_ENV_HELD)) return e;
  if (ticks) c->env_held = e;
  return c->env_held;
}

/* What moves each side's filter; `key` comes back as what was listened to. */
static void afl_modulation(auto_filter* d, float key[2], float out[2]) {
  float wave[2];
  /* the steps of a cycle of its own go with the wave */
  const double steps = d->v.now[LE_IFX_AFL_LFO_QUANTIZE] == 1.0f ? (double)d->v.now[LE_IFX_AFL_LFO_STEPS] : 0.0;
  afl_wave(d, wave);
  if (afl_is(d, LE_IFX_AFL_KEY_MONO)) key[0] = key[1] = (key[0] + key[1]) * 0.5f;
  for (int k = 0; k < 2; ++k) {
    afl_channel* c = &d->ch[k];
    float w = wave[k] * d->amount;
    if (d->v.now[LE_IFX_AFL_LFO_QUANTIZE] > 0.0f) {
      if (afl_tick(&c->grid, d->grid_by + steps * d->lean)) c->wave_held = w;
      w = c->wave_held;
    }
    if (afl_is(d, LE_IFX_AFL_KEY_EQ)) key[k] = afl_svf_run(&d->key, c->key, key[k]);
    out[k] = (float)((double)w + (double)afl_level(d, c, key[k]));
  }
}

/* ---- the circuit that hisses ---- */

/* A random number, most often near 0. */
static float afl_hiss(auto_filter* d) {
  const float a = afl_random(d), b = afl_random(d);
  const float far = sqrtf(fmaxf(1.3862944f * (1.0f - fx_log2(1.0f - a)), 0.0f));
  return fx_clamp(fx_sin(b * 1.5707964f) * far, -10.0f, 10.0f);
}

/* v less a third of its cube, but for the scale. */
static inline float afl_bent(float v) {
  const float x = 0.55032122f * v;
  return v - 2.0f * x * x * x;
}

/* The real root of y^3 + p y + z, within -1..1. */
static float afl_root(float p, float z) {
  const float a = z * 0.5f, b = p / 3.0f;
  const float w = sqrtf(fmaxf(a * a + b * b * b, 0.0f));
  const float A = 4.0f * ((w + w) - z);
  if (A <= 0.0f) return 0.0f;
  const float c0 = fx_exp2(fx_log2(A) / 3.0f);
  const float c1 = (2.0f * c0 + A / (c0 * c0)) / 3.0f;
  return fx_clamp((c1 - 4.0f * p / (3.0f * c1)) * 0.5f, -1.0f, 1.0f);
}

/* One section of it at `hz`. */
static float afl_dfm_run(auto_filter* d, afl_dfm* c, float x, float hz, float drive, float q) {
  const float turn = hz / d->rate;
  const float g = fx_tan_half(fminf(6.2831855f * turn, 3.1353095f));
  const float g1 = 0.55048192f * g, g2 = 1.8165902f * g;
  const float a = fx_clamp(g1 / (g1 + 1.0f), 1.0e-5f, 0.998f);
  const float b = fx_clamp(g2 / (g2 + 1.0f), 1.0e-5f, 0.998f);
  const float less = 1.5f * fmaxf(turn - 0.075f, 0.0f) * 2.0f * fmaxf(q - 1.0f, 0.0f) + 1.0f;
  const float k = 1.3030303f * fmaxf(q / less, 0.001f);
  /* how the input goes in at each stage makes the kind */
  const float m = d->dfm_mode, r = 1.3030303f, s = 2.3030303f, u = 0.30303031f;
  const float by = drive / 1.5f;
  const float in0 = fx_clamp(1.0f - 2.0f * m, -1.0f, 1.0f) + fx_clamp((m - 1.0f) * r, 0.0f, r) +
                    fx_clamp(m - 2.0f, 0.0f, 1.0f) - fx_clamp((m - 3.0f) * u, 0.0f, u);
  const float in1 = fx_clamp(m, 0.0f, 1.0f) - fx_clamp((m - 1.0f) * s, 0.0f, s) +
                    fx_clamp((m - 3.0f) * r, 0.0f, 2.0f);
  const float in2 = fx_clamp(m - 1.0f, 0.0f, 1.0f) - fx_clamp(m - 3.0f, 0.0f, 1.0f);
  float x0 = in0 * by * x, x1 = in1 * by * x, x2 = in2 * by * x;
  if (d->hiss > 0.0f) {
    const float n = d->hiss * 0.125f * 2.0e-4f;
    const float n0 = 30000.0f * n * hz / ((hz + 10.0f) * (hz + 10.0f));
    x0 += n0 * afl_hiss(d);
    x1 += 0.1f * n0 * afl_hiss(d);
    x2 += n * afl_hiss(d);
  }
  const float cube = 0.55032122f * 0.55032122f * 0.55032122f;
  const float open = 1.0f - k * b * (1.0f - a), c1 = 1.0f / (2.0f * cube * (1.0f - open));
  const float z = -c1 * ((c->s[1] + x2) + b * (x1 + c->s[0] - c->s[1] + a * (x0 - c->s[0])));
  const float back = k * afl_bent(afl_root(open * c1, z));
  const float n1 = c->s[0] + a * (x0 - back - c->s[0]);
  c->s[0] += 2.0f * (n1 - c->s[0]);
  const float n2 = c->s[1] + b * (back + x1 + n1 - c->s[1]);
  c->s[1] += 2.0f * (n2 - c->s[1]);
  return 1.5f * afl_bent(fx_clamp(x2 + n2, -1.0f, 1.0f));
}

/* ---- the kinds ---- */

static float afl_drive(const auto_filter* d, float x) {
  if (d->drive_mix <= 0.0f) return x;
  const float bent = fx_sin(1.5707964f * fx_clamp(d->drive_in * x, -1.0f, 1.0f));
  return x * (1.0f - d->drive_mix) + d->drive_mix * d->drive_out * bent;
}

static float afl_g(const auto_filter* d, float hz) {
  return fx_tan_half(6.2831855f * hz / d->rate);
}

/* 6 dB an octave from low over all to high: a first-order pair that crosses
 * from one to the other. */
static float afl_gentle_run(const auto_filter* d, afl_channel* c, float x) {
  const float turn = 6.2831855f * c->hz / d->rate, w = turn * turn, e = 2.467401f;
  const float a = e / (w + e), b = w / (w + e), u = 4.0f * w * a / (4.0f - w * a);
  const float g = sqrtf(u) / (sqrtf(u) + 2.0f), morph = d->v.now[LE_IFX_AFL_MORPH];
  float* s = c->state[0];
  float by = g * (x - s[0]);
  const float low = s[0] + by;
  s[0] = low + by;
  const float first = 2.0f * fminf(morph, 0.5f);
  const float y = x * (1.0f - first) + first * sqrtf(a + 0.25f * a * u) * (x - low);
  by = g * (y - s[1]);
  const float low2 = s[1] + by;
  s[1] = low2 + by;
  const float last = 1.0f - 2.0f * fmaxf(morph - 0.5f, 0.0f);
  const float edge = sqrtf(fmaxf(b + 0.25f * (b - 1.0f) * u, 0.0f));
  return y * (1.0f - last) + last * (low2 + edge * (y - low2));
}

/* A high-pass one way from the middle and a low-pass the other. */
static float afl_dj_run(const auto_filter* d, afl_channel* c, float x, float now, float before) {
  const float up = fmaxf(now - 0.05f, 0.0f) / 0.95f, down = fminf(now + 0.05f, 0.0f) / 0.95f + 1.0f;
  const float place[2] = {up / (up + 15.666668f * (1.0f - up)),
                          down / (down + 15.666668f * (1.0f - down))};
  const float hz[2] = {10000.0f * place[0] + 10.0f * (1.0f - place[0]),
                       20000.0f * place[1] + 60.0f * (1.0f - place[1])};
  const float mix[2] = {fx_clamp(now / 0.05f, 0.0f, 1.0f), fx_clamp(-now / 0.05f, 0.0f, 1.0f)};
  const float far[2] = {fmaxf(before, 0.0f), fmaxf(-before, 0.0f)};
  for (int n = 0; n < 2; ++n) {
    const float rises = fx_exp2(-0.2f * 1.442695f / (far[n] + 1.0e-6f)) * 1.2214072f;
    c->svf[n].k = 1.0f / (4.0f * d->v.now[LE_IFX_AFL_RESONANCE] * rises + 0.5f);
    afl_svf_tune(&c->svf[n], afl_g(d, hz[n]));
    x = x * (1.0f - mix[n]) + mix[n] * afl_svf_run(&c->svf[n], c->state[n], x);
  }
  return x;
}

static double afl_comb_delay(const auto_filter* d, float hz) {
  return fmax(fmax(0.5 * (double)d->rate / (double)hz, 1.0) - 1.0, 1.0);
}

static float afl_comb_run(const auto_filter* d, afl_channel* c, float x) {
  c->delay += (afl_comb_delay(d, c->hz) - c->delay) * (double)d->comb_ease;
  float back = 0.0f;
  if (c->delay + 1.0 < (double)d->count) {
    const int32_t i = (int32_t)c->delay;
    const float u = (float)(c->delay - (double)i);
    float y[4];
    for (int n = 0; n < 4; ++n) {
      const int32_t at = d->at - (i - 1 + n);
      y[n] = i - 1 + n < d->count ? c->mem[at < 0 ? at + d->frames : at] : 0.0f;
    }
    const float c1 = (y[2] - y[0]) * 0.5f;
    const float c3 = (y[3] - y[0]) * 0.5f + 1.5f * (y[1] - y[2]);
    const float c2 = c1 + y[0] - y[1] - c3;
    back = ((c3 * u + c2) * u + c1) * u + y[1];
  }
  const float w = x - d->comb_back * back;
  c->mem[d->at + 1 < d->frames ? d->at + 1 : 0] = w;
  return (back + d->comb_forward * w) * d->comb_level;
}

/* The frequency after what moves it, up to eight octaves either way. */
static float afl_moved(const auto_filter* d, float by) {
  const float hz = d->v.now[LE_IFX_AFL_FREQUENCY] * fx_exp2(8.0f * by);
  return fx_clamp(hz, 20.0f, fminf(20000.0f, d->rate * 0.5f));
}

/* Works a side's filter out again for what moves it now. */
static void afl_tune(const auto_filter* d, afl_channel* c, float by) {
  c->hz = afl_moved(d, by);
  switch (d->type) {
    case AFL_DJ:
    case AFL_COMB:
      return;
    case AFL_RESAMPLE:
      afl_svf_tune(&c->svf[0], fx_tan_half(12.566371f * c->hz / d->rate));
      return;
    case AFL_NOTCH_LOW: {
      const float g = afl_g(d, c->hz);
      const float notch = afl_g(d, c->hz * fx_exp2(4.0f * d->v.now[LE_IFX_AFL_MORPH] - 4.0f));
      for (int n = 0; n < 4; ++n) afl_svf_tune(&c->svf[n], n < 2 ? notch : g);
      return;
    }
    case AFL_VOWEL: {
      const float pitch = fx_clamp(d->v.now[LE_IFX_AFL_PITCH] + 24.0f * by, -48.0f, 48.0f);
      const float up = fx_exp2(pitch / 12.0f);
      for (int n = 0; n < AFL_FORMANTS; ++n) {
        afl_svf_tune(&c->svf[n], afl_g(d, d->formant_hz[n] * up));
      }
      return;
    }
    default:
      if (d->circuit != AFL_SVF) return;
      for (int n = 0; n < d->sections; ++n) afl_svf_tune(&c->svf[n], afl_g(d, c->hz));
      return;
  }
}

static float afl_filter(auto_filter* d, afl_channel* c, float x, float by) {
  if (by != c->moved) afl_tune(d, c, by);
  c->moved = by;
  if (d->circuit == AFL_DFM) {
    x = afl_dfm_run(d, &c->dfm[0], x, c->hz, d->dfm_drive, d->dfm_q);
    if (d->steep) x = afl_dfm_run(d, &c->dfm[1], x, c->hz, 0.8f * d->dfm_drive, d->dfm_second);
    return 2.0f * x;
  }
  if (d->circuit != AFL_SVF) {
    const float r = d->v.now[LE_IFX_AFL_RESONANCE];
    const double y = fx_circuit_run(&d->shape, &c->circuit, (double)(x * d->circuit_in), c->hz, r);
    return (float)y * d->circuit_out;
  }
  x = afl_drive(d, x);
  switch (d->type) {
    case AFL_DJ: {
      const float before = c->turned;
      c->turned = fx_clamp(d->v.now[LE_IFX_AFL_DJ_CONTROL] + by, -1.0f, 1.0f);
      return afl_dj_run(d, c, x, c->turned, before);
    }
    case AFL_COMB:
      return afl_comb_run(d, c, x);
    case AFL_RESAMPLE:
      if (afl_tick(&c->sampler, (double)(fminf(c->hz, 0.99f * d->rate) / d->rate))) c->sampled = x;
      return afl_svf_run(&c->svf[0], c->state[0], c->sampled);
    case AFL_NOTCH_LOW:
      for (int n = 0; n < 4; n += d->steep ? 1 : 2) x = afl_svf_run(&c->svf[n], c->state[n], x);
      return x;
    case AFL_VOWEL: {
      float y = 0.0f;
      for (int n = 0; n < AFL_FORMANTS; ++n) y += afl_svf_run(&c->svf[n], c->state[n], x);
      return y;
    }
    default:
      if (d->sections == 0) return afl_gentle_run(d, c, x);
      for (int n = 0; n < d->sections; ++n) x = afl_svf_run(&c->svf[n], c->state[n], x);
      return x;
  }
}

/* ---- the effect ---- */

static float afl_clip(float y) {
  if (fabsf(y) < 0.01f) return y;
  const float e = fx_exp2(-2.88539f * y * y);
  return copysignf(sqrtf((1.0f - e) / (1.0f + e)), y);
}

static void afl_process(void* p, float* left, float* right, int32_t frames) {
  auto_filter* d = (auto_filter*)p;
  float* io[2] = {left, right};
  const double beats = afl_beats(d);
  if (d->song.moved) afl_to_song(d);
  d->song.moved = 0;
  /* one that spins goes by itself */
  d->lean = beats > 0.0 && !afl_is(d, LE_IFX_AFL_LFO_SPIN_ON)
                ? fx_song_lean(&d->song, 0, beats, d->ch[0].phase, frames)
                : 0.0;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) afl_coefficients(d);
    const int clips = afl_is(d, LE_IFX_AFL_SOFT_CLIP), listens = afl_is(d, LE_IFX_AFL_KEY_LISTEN);
    for (int32_t i = at; i < at + n; ++i) {
      const float in[2] = {left[i], right[i]};
      float key[2] = {in[0], in[1]}, by[2];
      afl_modulation(d, key, by);
      if (d->circuit == AFL_DFM) {
        const float peak = fmaxf(fabsf(in[0]), fabsf(in[1]));
        const float to = 4.0f * peak / (4.0f * peak + 1.0f);
        d->hiss += (to - d->hiss) * (to > d->hiss ? d->hiss_up : d->hiss_down);
      }
      if (d->fresh) {
        d->fresh = 0;
        const double delay = afl_comb_delay(d, afl_moved(d, 0.0f));
        d->ch[0].delay = d->ch[1].delay = delay;
      }
      for (int k = 0; k < 2; ++k) {
        float y = afl_filter(d, &d->ch[k], in[k], by[k]);
        if (listens) y = key[k];
        if (clips) y = afl_clip(y);
        io[k][i] = d->wet * y + d->dry * in[k];
      }
      d->at = d->at + 1 < d->frames ? d->at + 1 : 0;
      if (d->count < d->frames) ++d->count;
    }
    at += n;
  }
  fx_song_pass(&d->song, frames);
}

const le_inst_fx le_ifx_auto_filter = {
    .id = LE_INST_FX_AUTO_FILTER,
    .params = LE_IFX_AFL_PARAMS,
    .size = afl_size,
    .def = afl_default,
    .clamp = afl_clamp,
    .init = afl_init,
    .set_values = afl_set_values,
    .set_tempo = afl_set_tempo,
    .set_beat = afl_set_beat,
    .reset = afl_reset,
    .process = afl_process,
};
