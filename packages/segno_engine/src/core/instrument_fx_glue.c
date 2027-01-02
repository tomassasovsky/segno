/*
 * instrument_fx_glue.c — Glue Compressor after an instrument (SEG-109,
 * LE_INST_FX_GLUE in instrument_fx.h): a bus compressor of the feedback
 * kind, as its circuit works. The detector hears the sound with the gain it
 * last had; a curve turns that into a voltage, two diodes pass the lower of
 * the channels' to a capacitor through the attack's resistor, and the
 * release's empties it. The circuit is solved for every frame.
 */
#include "instrument_fx_dsp.h"
#include "instrument_fx_glue_curves.h"
#include "instrument_fx_side_eq.h"

#define GLU_PI 3.14159265358979323846
#define GLU_DB_PER_VOLT 7.8
#define GLU_LN_PER_DB 0.11512925464970229

enum { GLU_AUTO = 6, GLU_TAPS = 32, GLU_CENTRE = 16, GLU_BLOCK = 128 };

/* The last frames of a rest, played as any others. */
enum { GLU_WAKE = 16 };

/* The circuit's parts. */
static const double kGluAttack[7] = {82.0, 820.0, 2700.0, 8200.0, 27000.0, 82000.0, 270000.0};
static const double kGluRelease[7] = {170689.66, 249579.84, 340760.88, 478756.47,
                                      643902.44, 880000.0,  91000.0};
#define GLU_FARAD 0.47e-6
#define GLU_AUTO_FARAD 6.8e-6
#define GLU_AUTO_OHM 750000.0
#define GLU_DIODE_AMP 6.8132402e-9
#define GLU_DIODE_SLOPE 19.230768

/* The half-band filter's taps, from the outermost to the middle's neighbour;
 * the other half mirrors them, and the rest are 0 but the middle's 0.5. */
static const float kGluHalf[GLU_CENTRE] = {
    -3.094204e-5f,  1.0953375e-4f,   -2.7898327e-4f, 5.9794995e-4f, -0.0011453723f, 0.0020230876f,
    -0.0033593453f, 0.005315499f,    -0.008100754f,  0.012005618f,  -0.017479416f,  0.025320953f,
    -0.037207145f,  0.057501193f,    -0.102299675f,  0.3170237f};

/* The last GLU_TAPS values, twice over, so they always lie in a row. */
typedef struct glu_line {
  float v[2 * GLU_TAPS];
} glu_line;

typedef struct glu_channel {
  fx_side_state side;
  double slow, slower; /* the detector's two high-passes */
  glu_line in, odd;
  float even[GLU_CENTRE];
} glu_channel;

typedef struct glue {
  fx_glide v;
  double base; /* the engine's rate */
  double rate; /* the circuit's */
  fx_side_eq side;
  double slow, slower;
  double limit;       /* how low a channel's voltage may go */
  double attack, release, charge, both, bleed, peak; /* conductances */
  double keep, now_part, last_part;                  /* the voltage's low-pass */
  double makeup;
  float wet;
  double cap, node, second, history; /* the circuit's state */
  double heard, volts;               /* the voltage low-passed, and before */
  double db, target;                 /* the gain, likewise */
  glu_channel ch[2];
  int32_t at;     /* in the oversampling's lines */
  int32_t silent; /* frames without sound, within a block */
} glue;

static size_t glu_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(glue);
}

static float glu_default(int32_t p) {
  switch (p) {
    case LE_IFX_GLU_ON:
    case LE_IFX_GLU_RATIO:
    case LE_IFX_GLU_DRY_WET:
      return 1.0f;
    case LE_IFX_GLU_RANGE:
      return 70.0f;
    case LE_IFX_GLU_ATTACK:
    case LE_IFX_GLU_RELEASE:
      return 3.0f;
    case LE_IFX_GLU_EQ_MODE:
      return 5.0f;
    case LE_IFX_GLU_EQ_FREQ:
      return 200.0f;
    case LE_IFX_GLU_EQ_Q:
      return 0.70710677f;
    default:
      return 0.0f;
  }
}

static float glu_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_GLU_THRESHOLD:
      return fx_clamp(v, -40.0f, 0.0f);
    case LE_IFX_GLU_RANGE:
      return fx_clamp(v, 0.0f, 70.0f);
    case LE_IFX_GLU_MAKEUP:
      return fx_clamp(v, 0.0f, 20.0f);
    case LE_IFX_GLU_ATTACK:
    case LE_IFX_GLU_RELEASE:
      return fx_choice(v, 6.0f);
    case LE_IFX_GLU_RATIO:
      return fx_choice(v, 2.0f);
    case LE_IFX_GLU_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_GLU_EQ_MODE:
      return fx_choice(v, 5.0f);
    case LE_IFX_GLU_EQ_FREQ:
      return fx_clamp(v, 30.0f, 15000.0f);
    case LE_IFX_GLU_EQ_Q:
      return fx_clamp(v, 0.1f, 12.0f);
    case LE_IFX_GLU_EQ_GAIN:
      return fx_clamp(v, -15.0f, 15.0f);
    default:
      return fx_switch(v);
  }
}

static int glu_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_GLU_THRESHOLD:
    case LE_IFX_GLU_RANGE:
    case LE_IFX_GLU_MAKEUP:
    case LE_IFX_GLU_DRY_WET:
    case LE_IFX_GLU_EQ_FREQ:
    case LE_IFX_GLU_EQ_Q:
    case LE_IFX_GLU_EQ_GAIN:
      return 0;
    default:
      return 1;
  }
}

static int glu_is(const glue* g, int32_t p) { return g->v.now[p] >= 0.5f; }

/* A one-pole one-zero low-pass at 15.9 kHz that keeps the analog one's level
 * at its corner and at half the rate. */
static void glu_smoother(glue* g) {
  const double w = 2.0 * GLU_PI * 15900.0 / g->rate;
  const double corner = fmin(w, GLU_PI * 0.5), c = le_cos(corner);
  const double a = 1.0 / (1.0 + corner * corner / (w * w));
  const double b = 1.0 / (1.0 + GLU_PI * GLU_PI / (w * w));
  double open = 2.0 * ((b - a) + c * (a - b) + sqrt((1.0 - c * c) * (a - b) * (1.0 - a))) /
                ((c + b - 2.0 * a + 1.0) - c * b);
  if (open > 1.0) open = 1.0;
  const double part = 0.5 * ((2.0 - open) * sqrt(b) / open + 1.0);
  g->now_part = open * part;
  g->last_part = open * (1.0 - part);
  g->keep = 1.0 - open;
}

static void glu_coefficients(glue* g) {
  const float* v = g->v.now;
  g->rate = g->base * (glu_is(g, LE_IFX_GLU_OVERSAMPLE) ? 2.0 : 1.0);
  g->side = fx_side_eq_at(&v[LE_IFX_GLU_EQ_MODE], (float)g->rate);
  g->slow = -le_exp(-2.0 * GLU_PI * 2.0 / g->rate) + 1.0;
  g->slower = -le_exp(-2.0 * GLU_PI * 1.1 / g->rate) + 1.0;
  g->limit = (double)v[LE_IFX_GLU_RANGE] * 1.2 * 0.12820512 + 0.01 - 1.0;

  const int attack = (int)v[LE_IFX_GLU_ATTACK], release = (int)v[LE_IFX_GLU_RELEASE];
  g->attack = 1.0 / kGluAttack[attack];
  g->peak = attack == 0 ? 0.4036189 : 0.38866684;
  g->release = 1.0 / kGluRelease[release];
  g->charge = 2.0 * GLU_FARAD * g->rate;
  g->both = g->charge + g->release;
  g->bleed = release == GLU_AUTO ? 1.0 / (g->rate * GLU_AUTO_FARAD) : 0.0;
  if (release != GLU_AUTO) g->second = 0.0;
  glu_smoother(g);

  g->makeup = v[LE_IFX_GLU_MAKEUP];
  const float mix = v[LE_IFX_GLU_DRY_WET];
  const float bend = 0.026197849f * (le_expf(6.0f * (mix <= 0.5f ? mix : 1.0f - mix)) - 1.0f);
  g->wet = mix <= 0.5f ? bend : 1.0f - bend;
}

/* The circuit without charge; the make-up comes with the first frames. */
static void glu_rest(glue* g) {
  g->cap = g->node = g->second = g->history = g->heard = g->volts = 0.0;
  g->db = g->target = 0.0;
  for (int k = 0; k < 2; ++k) g->ch[k].slow = g->ch[k].slower = 0.0;
}

static void glu_init(void* d, int32_t sample_rate, const float* v) {
  glue* g = (glue*)d;
  g->base = (double)sample_rate;
  fx_glide_init(&g->v, sample_rate, v, LE_IFX_GLU_PARAMS);
  glu_coefficients(g);
  glu_rest(g);
}

static int glu_reset(void* d) {
  glue* g = (glue*)d;
  memset(g->ch, 0, sizeof(g->ch));
  g->silent = 0;
  glu_rest(g);
  return 1;
}

static void glu_set_values(void* d, const float* v) {
  glue* g = (glue*)d;
  const int twice = glu_is(g, LE_IFX_GLU_OVERSAMPLE);
  fx_glide_to(&g->v, v, glu_jumps);
  glu_coefficients(g);
  if (twice != glu_is(g, LE_IFX_GLU_OVERSAMPLE)) glu_reset(g);
}

/* ---- the circuit ---- */

/* x bent to reach -1 and 1 level, at -2 and 2. */
static double glu_bend(double x) {
  x = x < -2.0 ? -2.0 : x > 2.0 ? 2.0 : x;
  const double cube = x * x * x;
  return x - 0.25 * cube + 0.0625 * fabs(x) * cube;
}

/* The voltage a channel's level asks for, through the ratio's curve; past
 * its ends the last segment goes on. */
static double glu_curve(const glue* g, double level) {
  const int32_t* curve = kGlueCurves[(int)g->v.now[LE_IFX_GLU_RATIO]];
  const double at = 510.99976 * level + 0.5;
  double from = floor(at);
  from = from < -255.0 ? -255.0 : from > 255.0 ? 255.0 : from;
  const double part = at - from;
  const int k = 255 + (int)from;
  const double v = 1.0e-4 * ((double)curve[k] * (1.0 - part) + (double)curve[k + 1] * part);
  return v < -g->limit ? glu_bend(v + g->limit) - g->limit : v;
}

/* What a diode from `volts` to the node passes, near the node's voltage:
 * its conductance, and its current less what that conductance would pass. */
static double glu_diode(const glue* g, double node, double volts, double* rest) {
  double over = node - volts;
  over = over < 0.0 ? 0.0 : over > g->peak ? g->peak : over;
  const double amps = GLU_DIODE_AMP * le_exp(GLU_DIODE_SLOPE * over);
  const double slope = GLU_DIODE_SLOPE * amps;
  *rest += amps - GLU_DIODE_AMP - over * slope - volts * slope;
  return slope;
}

/* One frame: the capacitor's voltage once both channels' have pulled. */
static double glu_solve(glue* g, double left, double right) {
  const double w = g->second;
  const double past = -g->charge * (g->cap - w) - g->history;
  double node = g->node, cap = g->cap;
  for (int pass = 0; pass < 12; ++pass) {
    double next_node, next_cap;
    if (node <= left && node <= right) {
      next_node = next_cap = w - past / g->both;
    } else {
      double rest = 0.0;
      const double a = glu_diode(g, node, left, &rest), b = glu_diode(g, node, right, &rest);
      next_node = (-g->attack * (past + rest) - g->both * rest + w * g->attack * g->both) /
                  ((a + b + g->attack) * g->charge + (a + b) * g->attack +
                   (a + b + g->attack) * g->release);
      next_cap = (-past + next_node * g->attack + w * g->both) / (g->both + g->attack);
    }
    const int settled = fabs(next_node - node) < 1.0e-5 * fabs(next_node) + 1.0e-7 &&
                        fabs(next_cap - cap) < 1.0e-5 * fabs(next_cap) + 1.0e-7;
    node = next_node;
    cap = next_cap;
    if (settled) break;
  }
  g->node = node;
  g->cap = cap;
  g->history = past + (cap - w) * g->charge;
  g->second = w + g->bleed * (past + cap * g->both - w * (g->both + 1.0 / GLU_AUTO_OHM));
  return cap;
}

/* How loud the detector hears: behind the gain, from the threshold. */
static double glu_scale(const glue* g) {
  return le_exp((GLU_DB_PER_VOLT * g->heard - (double)g->v.now[LE_IFX_GLU_THRESHOLD] - 18.0) *
                GLU_LN_PER_DB);
}

/* The gain for a frame of what the detector hears. */
static float glu_gain(glue* g, const float* side) {
  const double scale = glu_scale(g);
  double volts[2];
  for (int k = 0; k < 2; ++k) {
    glu_channel* c = &g->ch[k];
    const double x = (double)fx_clamp(side[k], -20.0f, 20.0f);
    c->slow += (x - c->slow) * g->slow;
    const double loud = (x - c->slow) * scale;
    c->slower += (loud - c->slower) * g->slower;
    volts[k] = glu_curve(g, loud - c->slower);
  }
  const double v = glu_solve(g, volts[0], volts[1]);
  g->heard = g->keep * g->heard + g->now_part * v + g->last_part * g->volts;
  g->volts = v;
  const double db = g->makeup + GLU_DB_PER_VOLT * v;
  g->db = g->keep * g->db + g->now_part * db + g->last_part * g->target;
  g->target = db;
  return (1.0f - g->wet) + (float)le_exp(g->db * GLU_LN_PER_DB) * g->wet;
}

/* Straight to -2 dB, and no louder than -0.5. */
static float glu_clip(float y) {
  y *= 1.0592537f;
  const float over = fabsf(y) - 0.84139514f;
  if (over > 0.0f) {
    y = copysignf(0.84139514f + 0.15860486f * (float)glu_bend((double)(over * 6.304977f)), y);
  }
  return y * 0.94406086f;
}

/* A frame at the circuit's rate, in place. */
static void glu_frame(glue* g, float* x) {
  float side[2] = {x[0], x[1]};
  if (glu_is(g, LE_IFX_GLU_EQ_ON)) {
    for (int k = 0; k < 2; ++k) side[k] = fx_side_eq_run(&g->side, &g->ch[k].side, side[k]);
  }
  const float gain = glu_gain(g, side);
  const int listen = glu_is(g, LE_IFX_GLU_LISTEN), clip = glu_is(g, LE_IFX_GLU_CLIP);
  for (int k = 0; k < 2; ++k) {
    const float y = fx_clamp(x[k], -20.0f, 20.0f) * gain;
    x[k] = listen ? side[k] : clip ? glu_clip(y) : y;
  }
}

/* ---- twice the rate ---- */

static void glu_push(glu_line* l, int32_t at, float x) {
  l->v[at % GLU_TAPS] = l->v[at % GLU_TAPS + GLU_TAPS] = x;
}

/* The half-band filter's outer taps over the values up to `at`. */
static float glu_half_band(const glu_line* l, int32_t at) {
  const float* x = l->v + at % GLU_TAPS + 1; /* the oldest */
  float sum = 0.0f;
  for (int i = 0; i < GLU_CENTRE; ++i) sum += kGluHalf[i] * (x[i] + x[GLU_TAPS - 1 - i]);
  return sum;
}

static void glu_frame_twice(glue* g, float* x) {
  const int32_t at = g->at, half = at % GLU_CENTRE;
  float even[2], odd[2];
  for (int k = 0; k < 2; ++k) {
    glu_channel* c = &g->ch[k];
    glu_push(&c->in, at, x[k]);
    even[k] = c->in.v[(at + GLU_TAPS - GLU_CENTRE) % GLU_TAPS];
    odd[k] = 2.0f * glu_half_band(&c->in, at);
  }
  glu_frame(g, even);
  for (int k = 0; k < 2; ++k) {
    glu_channel* c = &g->ch[k];
    x[k] = 0.5f * c->even[half] + glu_half_band(&c->odd, at + GLU_TAPS - 1);
    c->even[half] = even[k];
  }
  glu_frame(g, odd);
  for (int k = 0; k < 2; ++k) glu_push(&g->ch[k].odd, at, odd[k]);
  g->at = (at + 1) % GLU_TAPS;
}

static int glu_is_over(const glue* g) {
  return fabs(g->cap) < 1.0e-5 && fabs(g->db - g->makeup) < 1.0e-5;
}

static void glu_process(void* d, float* left, float* right, int32_t frames) {
  glue* g = (glue*)d;
  const int twice = glu_is(g, LE_IFX_GLU_OVERSAMPLE);
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&g->v, frames - at, &moved);
    if (moved) glu_coefficients(g);
    for (int32_t i = at; i < at + n; ++i) {
      float x[2] = {left[i], right[i]};
      g->silent = x[0] != 0.0f || x[1] != 0.0f ? 0 : g->silent + 1;
      if (twice) {
        glu_frame_twice(g, x);
      } else {
        glu_frame(g, x);
      }
      left[i] = x[0];
      right[i] = x[1];
      /* let go all the way, in silence, it starts over */
      if (g->silent == GLU_BLOCK) {
        g->silent = 0;
        if (glu_is_over(g)) glu_rest(g);
      }
    }
    at += n;
  }
}

/* ---- silence ---- */

/* Whether the curve turns silence itself down a little, as at 2:1: then the
 * capacitor does not empty, but settles. */
static int glu_settles(const glue* g) { return glu_curve(g, 0.0) < 0.0; }

/* Whether silence now only lets go. What the detector's high-passes still hold
 * gets louder as the gain comes back, and may pull it down again through the
 * diodes: `most` is the loudest it can get. A capacitor that settles has to
 * have done so. */
static int glu_rests(const void* d) {
  const glue* g = (const glue*)d;
  const double scale = le_exp(-((double)g->v.now[LE_IFX_GLU_THRESHOLD] + 18.0) * GLU_LN_PER_DB);
  const int settles = glu_settles(g);
  const double least = settles ? glu_curve(g, 0.0) - 1.0e-5 : 0.0;
  for (int k = 0; k < 2; ++k) {
    const glu_channel* c = &g->ch[k];
    if ((fabs(c->side.s1) + fabs(c->side.s2)) * scale > 1.0e-6) return 0;
    const double most = fabs(c->slow) * scale + fabs(c->slower);
    if (glu_curve(g, most) < least || glu_curve(g, -most) < least) return 0;
  }
  /* by the current still into the capacitor; Auto's second one takes longer */
  return !settles || (g->bleed == 0.0 && fabs(g->history) < 1.0e-5 * g->release);
}

/* `n` of the circuit's frames with nothing to hear, and so with its diodes
 * shut: what glu_solve does to the charge, `s`, and to Auto's second
 * capacitor is then a product a frame. */
static void glu_let_go(glue* g, double n) {
  const double w = g->second, s = g->charge * (g->cap - w) + g->history;
  const double a = 1.0 - g->bleed / GLU_AUTO_OHM, b = (g->charge - g->release) / g->both;
  const double an = le_pow(a, n - 1.0), bn = le_pow(b, n - 1.0);
  const double left = s * bn + g->charge * (1.0 - a) * w * (an - bn) / (a - b);
  g->cap = g->node = g->heard = g->volts = w * an + left / g->both;
  g->history = -left * g->release / g->both;
  g->second = w * an * a;
  g->db = g->target = g->makeup + GLU_DB_PER_VOLT * g->cap;
}

/* `n` frames of silence. The gain turns up the ringing of the detector's first
 * high-pass as it lets go, and the second takes that in: the sum of it over
 * the frames by Simpson's rule, with the ends' half a frame. */
static void glu_silence(glue* g, double n) {
  const int lets_go = !glu_settles(g);
  const double a = le_pow(1.0 - g->slow, 0.5 * n), b = le_pow(1.0 - g->slower, 0.5 * n);
  const double first = b * b * glu_scale(g);
  if (lets_go) glu_let_go(g, 0.5 * n);
  const double middle = a * b * glu_scale(g);
  if (lets_go) glu_let_go(g, 0.5 * n);
  const double last = a * a * glu_scale(g);
  const double sum = n * (first + 4.0 * middle + last) / 6.0 + 0.5 * (first - last);
  for (int k = 0; k < 2; ++k) {
    g->ch[k].slower = g->ch[k].slower * b * b - g->ch[k].slow * g->slower * sum;
    g->ch[k].slow *= a * a;
  }
}

/* In steps, each twice as long as the one before: less and less changes. */
static void glu_rested(void* d, int32_t frames) {
  glue* g = (glue*)d;
  const int32_t wake = frames < GLU_WAKE ? frames : GLU_WAKE;
  double left = (double)(frames - wake) * g->rate / g->base;
  for (double step = 0.02 * g->rate; left > 0.0; step *= 2.0) {
    glu_silence(g, fmin(step, left));
    left -= step;
  }
  g->silent = (g->silent + frames - wake) % GLU_BLOCK;
  if (glu_is_over(g)) glu_rest(g);
  float l[GLU_WAKE] = {0}, r[GLU_WAKE] = {0};
  glu_process(d, l, r, wake);
}

static int32_t glu_latency(int32_t sample_rate, const float* v) {
  (void)sample_rate;
  return v[LE_IFX_GLU_OVERSAMPLE] != 0.0f ? 32 : 0;
}

const le_inst_fx le_ifx_glue = {
    .id = LE_INST_FX_GLUE,
    .params = LE_IFX_GLU_PARAMS,
    .size = glu_size,
    .def = glu_default,
    .clamp = glu_clamp,
    .init = glu_init,
    .set_values = glu_set_values,
    .reset = glu_reset,
    .rests = glu_rests,
    .rest = glu_rested,
    .process = glu_process,
    .latency = glu_latency,
};
