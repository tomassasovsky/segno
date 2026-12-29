/*
 * instrument_fx_gate.c — Gate after an instrument (SEG-109, LE_INST_FX_GATE in
 * instrument_fx.h): lets the sound through while the louder side is over the
 * threshold and for a while after, or, flipped, turns it down then. Its
 * detector may hear the sound through a filter, and ahead of what plays.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_side_eq.h"

/* silence after which it starts over, closed */
#define GAT_REST_SECONDS 0.1775f

typedef struct gate {
  fx_glide v;
  float per_ms;  /* frames */
  double rise, fall; /* what a frame keeps of a side's power */
  double attack, release; /* and of the gain */
  float open, close; /* the levels it opens over and closes under */
  float floor;   /* the gain while closed */
  int32_t hold;  /* frames */
  fx_side_eq filter;
  fx_side_state state[2];
  double power[2], gain;
  int32_t left;  /* frames it stays open for */
  int32_t quiet; /* without a sound, up to `rest` */
  int32_t rest;
  int32_t late;   /* frames the sound waits for its detector */
  int32_t length; /* of its line, which holds left and right in turn */
  int32_t at;
  float line[];
} gate;

static int32_t gat_length(int32_t sample_rate) { return sample_rate / 100 + 1; }

static size_t gat_size(int32_t sample_rate) {
  return sizeof(gate) + sizeof(float) * 2 * (size_t)gat_length(sample_rate);
}

static float gat_default(int32_t p) {
  switch (p) {
    case LE_IFX_GAT_ON:
    case LE_IFX_GAT_LOOKAHEAD:
      return 1.0f;
    case LE_IFX_GAT_THRESHOLD:
      return 0.25118864f;
    case LE_IFX_GAT_RETURN:
      return 3.0f;
    case LE_IFX_GAT_ATTACK:
      return 3.5f;
    case LE_IFX_GAT_HOLD:
      return 10.0f;
    case LE_IFX_GAT_RELEASE:
      return 15.0f;
    case LE_IFX_GAT_FLOOR:
      return -40.0f;
    case LE_IFX_GAT_EQ_MODE:
      return 5.0f;
    case LE_IFX_GAT_EQ_FREQ:
      return 80.0f;
    case LE_IFX_GAT_EQ_Q:
      return 0.70710677f;
    default:
      return 0.0f;
  }
}

static float gat_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_GAT_THRESHOLD:
      return fx_clamp(v, 0.0f, 1.9952623f);
    case LE_IFX_GAT_RETURN:
      return fx_clamp(v, 0.0f, 24.0f);
    case LE_IFX_GAT_ATTACK:
      return fx_clamp(v, 0.02f, 150.0f);
    case LE_IFX_GAT_HOLD:
      return fx_clamp(v, 1.0f, 1500.0f);
    case LE_IFX_GAT_RELEASE:
      return fx_clamp(v, 0.1f, 3000.0f);
    case LE_IFX_GAT_FLOOR:
      return fx_clamp(v, -75.0f, 0.0f);
    case LE_IFX_GAT_LOOKAHEAD:
      return fx_choice(v, 2.0f);
    case LE_IFX_GAT_EQ_MODE:
      return fx_choice(v, 5.0f);
    case LE_IFX_GAT_EQ_FREQ:
      return fx_clamp(v, 30.0f, 15000.0f);
    case LE_IFX_GAT_EQ_Q:
      return fx_clamp(v, 0.1f, 12.0f);
    case LE_IFX_GAT_EQ_GAIN:
      return fx_clamp(v, -15.0f, 15.0f);
    default:
      return fx_switch(v);
  }
}

/* The gain is what the attack and the release smooth. */
static int gat_jumps(int32_t p) {
  return p != LE_IFX_GAT_EQ_FREQ && p != LE_IFX_GAT_EQ_Q && p != LE_IFX_GAT_EQ_GAIN;
}

static int gat_is(const gate* g, int32_t p) { return g->v.now[p] >= 0.5f; }

static double gat_keep(const gate* g, float ms) {
  return le_exp(-1.0 / ((double)ms * (double)g->per_ms));
}

static int32_t gat_late(float per_ms, const float* v) {
  static const float kAhead[3] = {0.0f, 1.5f, 10.0f};
  return (int32_t)(per_ms * kAhead[(int)v[LE_IFX_GAT_LOOKAHEAD]]);
}

static void gat_coefficients(gate* g) {
  const float* v = g->v.now;
  g->rise = gat_keep(g, 3.0f);
  g->fall = gat_keep(g, 11.11111f);
  g->attack = gat_keep(g, v[LE_IFX_GAT_ATTACK]);
  g->release = gat_keep(g, v[LE_IFX_GAT_RELEASE]);
  g->open = fmaxf(v[LE_IFX_GAT_THRESHOLD], 0.00031622776f);
  g->close = g->open / le_exp10f(v[LE_IFX_GAT_RETURN] * 0.05f);
  /* all the way down is silence */
  g->floor = v[LE_IFX_GAT_FLOOR] <= -75.0f ? 0.0f : le_exp10f(v[LE_IFX_GAT_FLOOR] * 0.05f);
  g->hold = (int32_t)(v[LE_IFX_GAT_HOLD] * g->per_ms);
  if (g->left > g->hold) g->left = g->hold;
  g->filter = fx_side_eq_at(&v[LE_IFX_GAT_EQ_MODE], g->per_ms * 1000.0f);
  g->late = gat_late(g->per_ms, v);
}

static void gat_init(void* d, int32_t sample_rate, const float* v) {
  gate* g = (gate*)d;
  g->per_ms = (float)sample_rate * 0.001f;
  g->length = gat_length(sample_rate);
  g->rest = (int32_t)((float)sample_rate * GAT_REST_SECONDS);
  fx_glide_init(&g->v, sample_rate, v, LE_IFX_GAT_PARAMS);
  gat_coefficients(g);
  g->quiet = g->rest;
}

static void gat_set_values(void* d, const float* v) {
  gate* g = (gate*)d;
  fx_glide_to(&g->v, v, gat_jumps);
  gat_coefficients(g);
}

static void gat_forget(gate* g) {
  g->power[0] = g->power[1] = g->gain = 0.0;
  g->left = 0;
  g->quiet = g->rest;
  memset(g->state, 0, sizeof(g->state));
}

static int gat_reset(void* d) {
  gate* g = (gate*)d;
  gat_forget(g);
  memset(g->line, 0, sizeof(float) * 2 * (size_t)g->length);
  return 1;
}

static float gat_level(gate* g, int k, float x) {
  const double power = x * x;
  g->power[k] = power + (g->power[k] <= power ? g->rise : g->fall) * (g->power[k] - power);
  return sqrtf((float)g->power[k]);
}

/* The hold runs out only while the level is under the lower threshold. */
static int gat_opens(gate* g, float level) {
  if (level > g->open) g->left = g->hold;
  if (g->left > 0 && level < g->close) --g->left;
  return g->left > 0;
}

static float gat_gain(gate* g, float left, float right) {
  const float level = fmaxf(gat_level(g, 0, left), gat_level(g, 1, right));
  const double to = gat_opens(g, level) ? 1.0 : (double)g->floor;
  g->gain = to + (g->gain <= to ? g->attack : g->release) * (g->gain - to);
  const float gain = (float)g->gain;
  return gat_is(g, LE_IFX_GAT_FLIP) ? 1.0f - gain + g->floor : gain;
}

static void gat_run(gate* g, float* left, float* right, int32_t n) {
  const int filtered = gat_is(g, LE_IFX_GAT_EQ_ON), listen = gat_is(g, LE_IFX_GAT_LISTEN);
  for (int32_t i = 0; i < n; ++i) {
    float hl = left[i], hr = right[i];
    if (hl != 0.0f || hr != 0.0f) g->quiet = 0;
    else if (g->quiet < g->rest && ++g->quiet == g->rest) gat_forget(g);
    g->line[2 * g->at] = hl;
    g->line[2 * g->at + 1] = hr;
    if (filtered) {
      hl = fx_side_eq_run(&g->filter, &g->state[0], hl);
      hr = fx_side_eq_run(&g->filter, &g->state[1], hr);
    }
    if (listen) {
      g->line[2 * g->at] = hl;
      g->line[2 * g->at + 1] = hr;
    }
    int32_t from = g->at - g->late;
    if (from < 0) from += g->length;
    if (++g->at == g->length) g->at = 0;
    /* asleep, and closed, until something comes */
    const float gain = g->quiet < g->rest ? gat_gain(g, hl, hr) : 0.0f;
    left[i] = g->line[2 * from] * (listen ? 1.0f : gain);
    right[i] = g->line[2 * from + 1] * (listen ? 1.0f : gain);
  }
}

static void gat_process(void* d, float* left, float* right, int32_t frames) {
  gate* g = (gate*)d;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&g->v, frames - at, &moved);
    if (moved) gat_coefficients(g);
    gat_run(g, left + at, right + at, n);
    at += n;
  }
}

static int32_t gat_latency(int32_t sample_rate, const float* v) {
  return gat_late((float)sample_rate * 0.001f, v);
}

const le_inst_fx le_ifx_gate = {
    .id = LE_INST_FX_GATE,
    .params = LE_IFX_GAT_PARAMS,
    .size = gat_size,
    .def = gat_default,
    .clamp = gat_clamp,
    .init = gat_init,
    .set_values = gat_set_values,
    .reset = gat_reset,
    .process = gat_process,
    .latency = gat_latency,
};
