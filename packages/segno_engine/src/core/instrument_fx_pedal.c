/*
 * instrument_fx_pedal.c — Pedal after an instrument (SEG-109,
 * LE_INST_FX_PEDAL in instrument_fx.h): one of three guitar pedals worked out
 * as the circuit it is, a frame at a time, then a tone stack of three
 * resonant branches and a low shelf. The overdrive has diodes round its
 * amplifier, the distortion two amplifiers that clip and diodes after them,
 * the fuzz two transistors. In double throughout.
 */
#include "instrument_fx_dsp.h"

#define PED_PI 3.14159265358979323846

enum { PED_OVERDRIVE, PED_DISTORTION, PED_FUZZ };

/* The oversampling: four phases of 86 taps, 43 frames each way. */
enum { PED_PHASES = 4, PED_TAPS = 86, PED_HALF = 43, PED_LATE = 86 };

/* Once this long without a sound in, and none left, the circuit rests. */
enum { PED_SILENT = 6400 };

/* A first-order filter: `a` at the bottom, `b` a quarter of the way up. */
typedef struct ped_filter {
  double k, a, b;
} ped_filter;

/* A capacitor or coil with its resistor: its current is j + g v. */
typedef struct ped_part {
  double g, b, a;
} ped_part;

/* A tone control: where it stands, and what it conducts. */
typedef struct ped_pot {
  double p, g;
} ped_pot;

typedef struct ped_channel {
  double rumble[2];      /* the high-passes' */
  double top[2];         /* the circuit's own filters' */
  double part[6];        /* the circuit's parts' */
  double v[4];           /* the voltages it was at last */
  double tone[5], sub;   /* the tone stack's parts' and the shelf's */
  double up[2 * PED_TAPS];
  double down[PED_PHASES][2 * PED_TAPS];
  double dry[PED_LATE];
} ped_channel;

typedef struct pedal {
  fx_glide v;
  double rate;
  int32_t times; /* how many times the rate the circuit runs at */
  int32_t type;
  ped_filter rumble, sub, top[2];
  ped_part part[6], tone[5];
  ped_pot pot[3];
  double ga, gb;          /* what the gain sets */
  double rest;            /* the fuzz's output at rest */
  double output;
  double taps[PED_PHASES][PED_TAPS];
  int32_t at, silent, asleep;
  ped_channel ch[2];
} pedal;

static size_t ped_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(pedal);
}

static float ped_default(int32_t p) {
  switch (p) {
    case LE_IFX_PED_ON:
    case LE_IFX_PED_MID_FREQUENCY:
    case LE_IFX_PED_DRY_WET:
      return 1.0f;
    default:
      return 0.0f;
  }
}

static float ped_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_PED_TYPE:
    case LE_IFX_PED_MID_FREQUENCY:
      return fx_choice(v, 2.0f);
    case LE_IFX_PED_GAIN:
    case LE_IFX_PED_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_PED_OUTPUT:
      return fx_clamp(v, -20.0f, 20.0f);
    case LE_IFX_PED_BASS:
    case LE_IFX_PED_MID:
    case LE_IFX_PED_TREBLE:
      return fx_clamp(v, -1.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

static int ped_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_PED_GAIN:
    case LE_IFX_PED_OUTPUT:
    case LE_IFX_PED_BASS:
    case LE_IFX_PED_MID:
    case LE_IFX_PED_TREBLE:
    case LE_IFX_PED_DRY_WET:
      return 0;
    default:
      return 1;
  }
}

static inline double ped_limit(double v, double lo, double hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

/* ---- the parts ---- */

/* The g and b of a first-order filter with its corner at `w` radians a
 * frame, a gain of `a` far below it and `h` far above, that has the analogue
 * one's gain at a quarter of the rate. */
static double ped_match(double w, double a, double h, double* b) {
  const double c = PED_PI * PED_PI * 0.25, w2 = w * w;
  const double p = w2 * c / (w2 + c);
  const double g = sqrt(4.0 * p / (4.0 - p));
  const double q = (w2 * a * a + c * h * h) / (w2 + c);
  *b = sqrt(q + (q - a * a) * g * g * 0.25);
  return g;
}

static ped_filter ped_design(double w, double a, double h) {
  ped_filter f = {.a = a};
  const double g = ped_match(w, a, h, &f.b);
  f.k = g / (g + 2.0);
  return f;
}

static inline double ped_filter_run(const ped_filter* f, double* s, double x) {
  const double v = f->k * (x - *s);
  const double low = *s + v;
  *s = low + v;
  return f->a * low + f->b * (x - low);
}

/* `farads` behind `ohms`, matched through an amplifier with `across`. */
static ped_part ped_series(double ohms, double farads, double across, double rate) {
  double b;
  const double g = ped_match(1.0 / (ohms * farads * rate), 1.0, across / ohms + 1.0, &b);
  ped_part e = {.g = 2.0 * (b - 1.0) / (across * (g + 2.0)), .a = (g - 2.0) / (g + 2.0)};
  e.b = -e.g;
  return e;
}

/* `farads` across the resistor `across` of that amplifier. */
static ped_part ped_bridge(double farads, double across, double ohms, double rate) {
  double b;
  const double ratio = across / ohms + 1.0;
  const double g = ped_match(1.0 / (across * farads * rate), ratio, 1.0, &b);
  const double p = ohms * ((ratio * g + 2.0 * b) - (g + 2.0));
  const double m = ohms * ((ratio * g - 2.0 * b) - (g - 2.0));
  return (ped_part){.g = (across * (g + 2.0) - p) / (across * p),
                    .b = (across * (g - 2.0) - m) / (across * p),
                    .a = m / p};
}

/* `farads` and `ohms` in series, into `total` ohms. */
static ped_part ped_coupling(double farads, double ohms, double total, double rate) {
  double b;
  const double g = ped_match(1.0 / (total * farads * rate), 0.0, 1.0, &b);
  const double n = 2.0 * b * ohms + total * (g + 2.0 - 2.0 * b);
  return (ped_part){.g = 2.0 * b / n,
                    .b = -2.0 * b / n,
                    .a = (-2.0 * b * ohms + total * (g - 2.0 + 2.0 * b)) / n};
}

/* `farads` across `ohms`, both. */
static ped_part ped_parallel(double farads, double ohms, double rate) {
  double b;
  const double g = ped_match(1.0 / (ohms * farads * rate), 1.0, 0.0, &b);
  const double n = g + 2.0 * b;
  return (ped_part){
      .g = (g + 2.0) / (ohms * n), .b = (g - 2.0) / (ohms * n), .a = (g - 2.0 * b) / n};
}

static inline void ped_step(const ped_part* e, double* j, double v) {
  *j = e->b * v - e->a * (*j + e->g * v);
}

/* ---- the diodes ---- */

/* e^y, to 3.6e-6. */
static double ped_exp(double y) {
  const double z = ped_limit(y * 1.4426950408889634 + 1023.0, 0.0, 2046.0);
  const int64_t k = (int64_t)z;
  const double f = z - (double)k;
  const union {
    uint64_t i;
    double d;
  } power = {(uint64_t)k << 52};
  return power.d *
         (1.0 + f * (0.6930501027777074 +
                     f * (0.24128749194409327 +
                          f * (0.05217450222326308 + 0.013487903054899966 * f))));
}

typedef struct ped_diode {
  double leak, volts, most;
  int steps;
} ped_diode;

static const ped_diode kPedSoft = {4.0e-9, 0.0494, 0.7895398554717389, 24};
static const ped_diode kPedHard = {3.0e-19, 0.052, 2.0460656310513343, 12};

static inline int ped_settled(double now, double before, double within) {
  return fabs(now - before) <= 0.001 * fabs(before) + within;
}

/* The voltage at which a pair of diodes takes what `c` and `g` leave over,
 * c + g v + D(v) = 0, in both channels, from the voltages of a frame ago. */
static void ped_diodes(const ped_diode* t, double g, const double c[2], double v[2]) {
  for (int step = 0; step < t->steps; ++step) {
    int done = 1;
    for (int k = 0; k < 2; ++k) {
      const double before = v[k];
      const double up = ped_exp(fabs(before) / t->volts), down = 1.0 / up;
      const double f = c[k] + g * before + copysign(t->leak * (up - down), before);
      const double slope = g + t->leak / t->volts * (up + down);
      v[k] = ped_limit(before - f / slope, -t->most, t->most);
      done &= ped_settled(v[k], before, 1.0e-6);
    }
    if (done) return;
  }
}

/* ---- the three circuits, both channels at once ---- */

static void ped_overdrive(pedal* d, double x[2]) {
  const ped_part *in = &d->part[0], *back = &d->part[1];
  double c[2], current[2];
  /* the amplifier reaches its supply at 4.5 volts either way */
  for (int end = 0; end < 2; ++end) {
    const double most = end == 0 ? -4.5 : 4.5;
    double v[2] = {d->ch[0].v[end], d->ch[1].v[end]};
    for (int k = 0; k < 2; ++k) {
      c[k] = d->ch[k].part[1] - d->ch[k].part[0] - in->g * most;
    }
    ped_diodes(&kPedSoft, in->g + d->ga, c, v);
    for (int k = 0; k < 2; ++k) {
      d->ch[k].v[end] = v[k];
      x[k] = end == 0 ? fmax(x[k], most - v[k]) : fmin(x[k], most - v[k]);
    }
  }
  double v[2] = {d->ch[0].v[2], d->ch[1].v[2]};
  for (int k = 0; k < 2; ++k) {
    current[k] = d->ch[k].part[0] + in->g * x[k];
    c[k] = d->ch[k].part[1] - current[k];
    ped_step(in, &d->ch[k].part[0], x[k]);
  }
  ped_diodes(&kPedSoft, d->ga, c, v);
  for (int k = 0; k < 2; ++k) {
    ped_step(back, &d->ch[k].part[1], v[k]);
    d->ch[k].v[2] = v[k];
    x[k] = ped_filter_run(&d->top[0], &d->ch[k].top[0], 0.5 * (x[k] + v[k]));
  }
}

static void ped_distortion(pedal* d, double x[2]) {
  const ped_part* e = d->part;
  double c[2], z[2], v[2];
  for (int k = 0; k < 2; ++k) {
    double* j = d->ch[k].part;
    const double y =
        ped_limit(x[k] + (j[0] + e[0].g * x[k] - j[1]) / d->ga, -4.5, 4.5);
    const double v1 = (j[1] + d->ga * y - j[0]) / (e[0].g + d->ga);
    ped_step(&e[0], &j[0], v1);
    ped_step(&e[1], &j[1], y - v1);
    /* the second amplifier turns the sound over */
    const double s = e[2].g + d->gb, p = e[2].g * d->gb / s, q = j[2] * d->gb / s;
    z[k] = ped_limit((-(q + p * y) - j[3]) / e[3].g, -4.5, 4.5);
    const double w = (j[3] + e[3].g * z[k] + q + p * y) / (e[3].g + p);
    ped_step(&e[3], &j[3], z[k] - w);
    ped_step(&e[2], &j[2], -((j[2] - e[2].g * w) - d->gb * y) / s - w);
    c[k] = j[5] + j[4] + e[4].g * z[k];
    v[k] = d->ch[k].v[0];
  }
  ped_diodes(&kPedHard, e[4].g + e[5].g, c, v);
  for (int k = 0; k < 2; ++k) {
    ped_step(&e[4], &d->ch[k].part[4], z[k] + v[k]);
    ped_step(&e[5], &d->ch[k].part[5], v[k]);
    d->ch[k].v[0] = v[k];
    x[k] = ped_filter_run(&d->top[0], &d->ch[k].top[0], 0.1 * v[k]);
  }
}

/* The fuzz's supply, and what its resistors conduct. */
#define PED_SUPPLY 9.0
#define PED_FIRST (1.0 / 33000.0)
#define PED_SECOND (1.0 / 8200.0)
#define PED_BACK 1.0e-5

/* m x = r for four unknowns, x left in r. */
static void ped_solve(double m[4][4], double r[4]) {
  for (int i = 0; i < 4; ++i) {
    int top = i;
    for (int k = i + 1; k < 4; ++k) {
      if (fabs(m[k][i]) > fabs(m[top][i])) top = k;
    }
    if (top != i) {
      for (int k = i; k < 4; ++k) {
        const double swap = m[i][k];
        m[i][k] = m[top][k];
        m[top][k] = swap;
      }
      const double swap = r[i];
      r[i] = r[top];
      r[top] = swap;
    }
    for (int k = i + 1; k < 4; ++k) {
      const double by = m[k][i] / m[i][i];
      for (int n = i + 1; n < 4; ++n) m[k][n] -= by * m[i][n];
      r[k] -= by * r[i];
    }
  }
  for (int i = 3; i >= 0; --i) {
    for (int n = i + 1; n < 4; ++n) r[i] -= m[i][n] * r[n];
    r[i] /= m[i][i];
  }
}

/* One step of Newton's method for the two transistors' four voltages: base to
 * emitter and base to collector of each. */
static int ped_transistors(const ped_channel* c, double x, double g1, double p, double q,
                           double v[4]) {
  static const double leak = 2.0e-14, volts = 0.026, most = 0.7162169959301229;
  static const double forward = 165.0 / 166.0, back = 0.6;
  double i[4], s[4];
  for (int n = 0; n < 4; ++n) {
    const double e = ped_exp(v[n] / volts);
    i[n] = leak * (e - 1.0);
    s[n] = leak * e / volts;
  }
  const double t = v[0] - v[1] - v[2];
  const double over = PED_BACK * (t - v[0]);
  const double i3 = q + p * t + over;
  const double i4 = PED_SECOND * (PED_SUPPLY - (v[0] - v[1] - v[3]));
  const double i2 = PED_FIRST * (PED_SUPPLY - (v[0] - v[1])) - (i3 - i4);
  double r[4] = {i[0] / forward - i[1] - (c->part[0] + g1 * (x - v[0]) + over + i2),
                 i[0] - i[1] / back - i2, i[2] / forward - i[3] - i3, i[2] - i[3] / back - i4};
  /* how those currents move with each voltage */
  const double over_v[4] = {0.0, -PED_BACK, -PED_BACK, 0.0};
  const double i3_v[4] = {p, -p - PED_BACK, -p - PED_BACK, 0.0};
  const double i4_v[4] = {-PED_SECOND, PED_SECOND, 0.0, PED_SECOND};
  const double i2_own[4] = {-PED_FIRST, PED_FIRST, 0.0, 0.0};
  double m[4][4];
  for (int n = 0; n < 4; ++n) {
    const double i2_v = i2_own[n] - (i3_v[n] - i4_v[n]);
    m[0][n] = -(over_v[n] + i2_v);
    m[1][n] = -i2_v;
    m[2][n] = -i3_v[n];
    m[3][n] = -i4_v[n];
  }
  m[0][0] += s[0] / forward + g1;
  m[0][1] -= s[1];
  m[1][0] += s[0];
  m[1][1] -= s[1] / back;
  m[2][2] += s[2] / forward;
  m[2][3] -= s[3];
  m[3][2] += s[2];
  m[3][3] -= s[3] / back;
  ped_solve(m, r);
  int done = 1;
  for (int n = 0; n < 4; ++n) {
    const double before = v[n];
    v[n] = fmin(before - r[n], most);
    done &= ped_settled(v[n], before, 0.001);
  }
  return done;
}

/* `e`: the fuzz's two capacitors. */
static void ped_fuzz(pedal* d, const ped_part e[2], double x[2]) {
  const double g2 = e[1].g + d->gb, s = d->ga + g2, p = d->ga * g2 / s;
  for (int step = 0; step < 24; ++step) {
    int done = 1;
    for (int k = 0; k < 2; ++k) {
      ped_channel* c = &d->ch[k];
      done &= ped_transistors(c, x[k], e[0].g, p, c->part[1] * d->ga / s, c->v);
    }
    if (done) break;
  }
  for (int k = 0; k < 2; ++k) {
    ped_channel* c = &d->ch[k];
    const double* v = c->v;
    const double emitter = (d->ga * (v[0] - v[1] - v[2]) - c->part[1]) / s;
    ped_step(&e[1], &c->part[1], emitter);
    ped_step(&e[0], &c->part[0], x[k] - v[0]);
    x[k] = v[0] - v[1] - v[3];
  }
}

static void ped_circuit(pedal* d, double x[2]) {
  if (d->type == PED_OVERDRIVE) {
    ped_overdrive(d, x);
  } else if (d->type == PED_DISTORTION) {
    ped_distortion(d, x);
  } else {
    ped_fuzz(d, d->part, x);
    for (int k = 0; k < 2; ++k) {
      double y = (x[k] - d->rest) / 16.0;
      y = ped_filter_run(&d->top[0], &d->ch[k].top[0], y);
      x[k] = ped_filter_run(&d->top[1], &d->ch[k].top[1], y);
    }
  }
}

/* ---- the settings ---- */

/* The circuit's parts, for its type and the rate it runs at. */
static void ped_build(pedal* d) {
  const double rate = d->rate * d->times;
  ped_part* e = d->part;
  switch (d->type) {
    case PED_OVERDRIVE:
      e[0] = ped_series(4700.0, 47.0e-9, 1033000.0, rate);
      e[1] = ped_bridge(51.0e-12, 1033000.0, 4700.0, rate);
      d->top[0] = ped_design(2.0 * PED_PI * 1000.0 / rate, 1.0, 0.0);
      break;
    case PED_DISTORTION: {
      e[0] = ped_series(1000.0, 180.0e-9, 102200.0, rate);
      e[1] = ped_bridge(1.0e-10, 102200.0, 1000.0, rate);
      e[2] = ped_coupling(1.0e-6, 0.0, 10000.0, rate);
      e[3] = ped_parallel(22.0e-12, 1.0e6, rate);
      e[4] = ped_coupling(330.0e-9, 1000.0, 101000.0, rate);
      /* 100 k across a capacitor and what is in series with it */
      double b;
      const double g = ped_match(45909.09090909092 / rate, 1.0, 0.0, &b);
      const double p = g + 2.0 * b, m = g - 2.0 * b, r = 990.0990099009902;
      e[5] = (ped_part){.g = (1.0e-5 * p + (g + 2.0 - p) / r) / p,
                        .b = (1.0e-5 * m + (g - 2.0 - m) / r) / p,
                        .a = m / p};
      d->top[0] = ped_design(2.0 * PED_PI * 6000.0 / rate, 1.0, 0.0);
      break;
    }
    default:
      e[0] = ped_coupling(330.0e-9, 10000.0, 110000.0, rate);
      e[1] = ped_coupling(15.0e-6, 0.0, 1000.0, rate);
      d->top[0] = ped_design(2.0 * PED_PI * 15000.0 / rate, 1.0, 0.0);
      d->top[1] = ped_design(2665.7297628950196 / rate, 0.5, 1.0);
      break;
  }
}

/* A coil and a capacitor that keep the frequency they ring at. */
static void ped_resonance(const pedal* d, double farads, double ohms, double henries,
                          ped_part* e) {
  const double tau = sqrt(henries * farads);
  const double h = fmin(1.0 / (tau * d->rate), 3.1337388) * 0.5, h2 = h * h;
  const double t = 2.0 * h * (0.999999492001 - 0.096524608111 * h2) /
                   (1.0 + h2 * (0.009981877999 * h2 - 0.429867256894));
  const double k = 1.0 / (tau * t), q = 2.0 * k * farads;
  e[0].g = 10000.0 * q / (1.0 + q * ohms);
  e[0].b = -e[0].g;
  e[0].a = (1.0 - q * ohms) / (1.0 + q * ohms);
  e[1].g = e[1].b = 10000.0 / (2.0 * k * henries);
  e[1].a = -1.0;
}

static void ped_coefficients(pedal* d) {
  static const double mids[3] = {3.3, 0.72, 0.22};
  const float* v = d->v.now;
  const float gain = v[LE_IFX_PED_GAIN];
  switch (d->type) {
    case PED_OVERDRIVE:
      d->ga = d->part[1].g + 1.0 / (33000.0 + 1.0e6 * (double)gain);
      break;
    case PED_DISTORTION:
      d->ga = d->part[1].g + 1.0 / (2200.0 + 100000.0 * (double)gain);
      d->gb = 1.0 / (100000.0 * (1.0 - (double)gain) + 10000.0);
      break;
    default: {
      const float k = 1.0f - (1.6f * fmaxf(1.0f - gain - 0.5f, 0.0f) + 0.2f * (1.0f - gain));
      const double part = (double)fx_clamp(k, 0.01f, 0.99f);
      d->ga = 1.0 / (1000.0 * (1.0 - part));
      d->gb = 1.0 / (1000.0 * part);
      break;
    }
  }
  d->output = (double)fx_db(v[LE_IFX_PED_OUTPUT]);
  for (int k = 0; k < 3; ++k) {
    const double q = 0.5 * (double)v[LE_IFX_PED_BASS + k];
    const double p = ped_limit(0.5 + 0.4 * q + 1.2 * ped_limit(q, -0.25, 0.25), 0.001, 0.999);
    d->pot[k] = (ped_pot){.p = p, .g = 0.4 / (p - p * p)};
  }
  ped_resonance(d, 27.0e-9, 5600.0, mids[(int)v[LE_IFX_PED_MID_FREQUENCY]], &d->tone[2]);
}

/* The type and the rate it runs at, and all that hangs on them. */
static void ped_choose(pedal* d) {
  const float* v = d->v.now;
  d->type = (int32_t)v[LE_IFX_PED_TYPE];
  d->times = v[LE_IFX_PED_OVERSAMPLE] < 0.5f ? 1 : d->rate < 50000.0 ? 4 : d->rate < 100000.0 ? 2 : 1;
  ped_build(d);
  ped_coefficients(d);
}

static int ped_reset(void* p) {
  pedal* d = (pedal*)p;
  memset(d->ch, 0, sizeof(d->ch));
  d->at = d->silent = d->asleep = 0;
  if (d->type == PED_FUZZ) {
    /* where it rests, its capacitors charged */
    double x[2] = {0.0, 0.0};
    ped_part still[2] = {d->part[0], d->part[1]};
    for (int k = 0; k < 2; ++k) still[k].g = (still[k].g + still[k].b) / (1.0 + still[k].a);
    ped_fuzz(d, still, x);
    d->rest = x[0];
  }
  return 1;
}

static void ped_init(void* p, int32_t sample_rate, const float* v) {
  pedal* d = (pedal*)p;
  d->rate = (double)sample_rate;
  d->rumble = ped_design(2.0 * PED_PI * 5.0 / d->rate, 0.0, 1.0);
  d->sub = ped_design(1271.6272980219007 / d->rate, 2.5, 1.0);
  ped_resonance(d, 330.0e-9, 2700.0, 8.2, &d->tone[0]);
  d->tone[4] = ped_series(2200.0, 22.0e-9, 10000.0, d->rate);
  d->tone[4].g *= 10000.0;
  d->tone[4].b *= 10000.0;
  const double beta = 0.1102 * (120.0 - 8.7), top = fx_bessel(beta);
  for (int r = 0; r < PED_PHASES; ++r) {
    double sum = 0.0;
    for (int k = 0; k < PED_TAPS; ++k) {
      const double i = (double)(r + PED_PHASES * k), u = i / 172.0 - 1.0;
      const double z = PED_PI * (i / PED_PHASES - PED_HALF);
      const double window = fx_bessel(beta * sqrt(fmax(1.0 - u * u, 0.0))) / top;
      /* newest first, so the tap for the frame k ago */
      d->taps[r][k] = (r == 0 ? (k == PED_HALF ? 1.0 : 0.0) : le_sin(z) / z) * window;
      sum += d->taps[r][k];
    }
    for (int k = 0; k < PED_TAPS; ++k) d->taps[r][k] /= sum;
  }
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_PED_PARAMS);
  ped_choose(d);
  (void)ped_reset(d);
}

static void ped_set_values(void* p, const float* v) {
  pedal* d = (pedal*)p;
  const float type = d->v.now[LE_IFX_PED_TYPE], times = d->v.now[LE_IFX_PED_OVERSAMPLE];
  fx_glide_to(&d->v, v, ped_jumps);
  ped_choose(d);
  if (type != v[LE_IFX_PED_TYPE] || times != v[LE_IFX_PED_OVERSAMPLE]) (void)ped_reset(d);
}

/* ---- the effect ---- */

/* `line` holds everything twice, so the last PED_TAPS frames are together,
 * the newest at `at`, older ones after it. */
static inline double ped_fir(const double* taps, const double* line) {
  double y = 0.0;
  for (int k = 0; k < PED_TAPS; ++k) y += taps[k] * line[k];
  return y;
}

static inline void ped_keep(double* line, int32_t at, double x) { line[at] = line[at + PED_TAPS] = x; }

static void ped_oversampled(pedal* d, double x[2]) {
  const int32_t at = d->at, every = PED_PHASES / d->times;
  for (int k = 0; k < 2; ++k) ped_keep(d->ch[k].up, at, x[k]);
  double y[PED_PHASES][2];
  for (int r = 0; r < PED_PHASES; r += every) {
    for (int k = 0; k < 2; ++k) {
      const double* line = d->ch[k].up + at;
      y[r][k] = r == 0 ? line[PED_HALF] : ped_fir(d->taps[r], line);
    }
    ped_circuit(d, y[r]);
  }
  for (int k = 0; k < 2; ++k) {
    ped_channel* c = &d->ch[k];
    double sum = 0.0;
    /* the later phases' before this frame's is kept: a frame older */
    const int32_t before = at + 1 < PED_TAPS ? at + 1 : 0;
    for (int r = every; r < PED_PHASES; r += every) {
      sum += ped_fir(d->taps[PED_PHASES - r], c->down[r] + before);
      ped_keep(c->down[r], at, y[r][k]);
    }
    ped_keep(c->down[0], at, y[0][k]);
    x[k] = (c->down[0][at + PED_HALF] + sum) / d->times;
  }
}

/* What the tone stack makes of `x`: three branches from its input to its
 * output, each with a control in the middle. */
static double ped_tone(const pedal* d, double* j, double x) {
  const ped_part* e = d->tone;
  double g[3], i[3], source = x, load = 1.0;
  for (int k = 0; k < 3; ++k) {
    double own = e[4].g, from = j[4];
    if (k < 2) {
      const ped_part* pair = &e[2 * k];
      const double s = pair[0].g + pair[1].g;
      own = pair[0].g * pair[1].g / s;
      from = (pair[0].g * j[2 * k + 1] + pair[1].g * j[2 * k]) / s;
    }
    const double part = d->pot[k].g / (own + d->pot[k].g);
    g[k] = own * part;
    i[k] = from * part;
    source -= i[k] * (1.0 - d->pot[k].p);
    load += g[k] * (1.0 - d->pot[k].p);
  }
  const double v = source / load;
  double y = v;
  for (int k = 0; k < 3; ++k) {
    const double current = i[k] + g[k] * v;
    y += d->pot[k].p * current;
    for (int n = 2 * k; n < (k < 2 ? 2 * k + 2 : 5); ++n) {
      ped_step(&e[n], &j[n], (current - j[n]) / e[n].g);
    }
  }
  return y;
}

static void ped_frame(pedal* d, float* left, float* right) {
  float* io[2] = {left, right};
  double x[2], dry[2];
  for (int k = 0; k < 2; ++k) {
    ped_channel* c = &d->ch[k];
    dry[k] = (double)*io[k];
    x[k] = ped_filter_run(&d->rumble, &c->rumble[0], dry[k]);
    if (d->times > 1) {
      const double late = c->dry[d->at];
      c->dry[d->at] = dry[k];
      dry[k] = late;
    }
  }
  if (d->times > 1) {
    ped_oversampled(d, x);
  } else {
    ped_circuit(d, x);
  }
  const double mix = (double)d->v.now[LE_IFX_PED_DRY_WET];
  for (int k = 0; k < 2; ++k) {
    ped_channel* c = &d->ch[k];
    double y = ped_filter_run(&d->rumble, &c->rumble[1], x[k]) * d->output;
    y = ped_tone(d, c->tone, y);
    const double deep = ped_filter_run(&d->sub, &c->sub, y);
    if (d->v.now[LE_IFX_PED_SUB] >= 0.5f) y = deep;
    *io[k] = (float)((1.0 - mix) * dry[k] + mix * y);
  }
  d->at = d->at > 0 ? d->at - 1 : PED_TAPS - 1;
}

static void ped_process(void* p, float* left, float* right, int32_t frames) {
  pedal* d = (pedal*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) ped_coefficients(d);
    for (int32_t i = at; i < at + n; ++i) {
      const int sounds = left[i] != 0.0f || right[i] != 0.0f;
      if (d->asleep) {
        if (!sounds) continue;
        (void)ped_reset(d);
      }
      ped_frame(d, &left[i], &right[i]);
      d->silent = sounds ? 0 : d->silent + 1;
      if (d->silent > PED_SILENT && fabsf(left[i]) < 1.0e-6f && fabsf(right[i]) < 1.0e-6f) {
        d->asleep = 1;
      }
    }
    at += n;
  }
}

static int32_t ped_latency(int32_t sample_rate, const float* v) {
  return v[LE_IFX_PED_OVERSAMPLE] != 0.0f && sample_rate < 100000 ? 86 : 0;
}

const le_inst_fx le_ifx_pedal = {
    .id = LE_INST_FX_PEDAL,
    .params = LE_IFX_PED_PARAMS,
    .size = ped_size,
    .def = ped_default,
    .clamp = ped_clamp,
    .init = ped_init,
    .set_values = ped_set_values,
    .reset = ped_reset,
    .process = ped_process,
    .latency = ped_latency,
};
