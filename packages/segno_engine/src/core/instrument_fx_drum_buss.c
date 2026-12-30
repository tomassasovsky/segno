/*
 * instrument_fx_drum_buss.c — Drum Buss after an instrument (SEG-109,
 * LE_INST_FX_DRUM_BUSS in instrument_fx.h): a compressor and a drive, then
 * the low end through a resonator and the rest through a second distortion, a
 * damping filter and a shaper of its transients, and a clipper over it all.
 *
 * It sleeps through silence with its detectors as they stood, so what comes
 * after a pause meets them there.
 */
#include "instrument_fx_dsp.h"

#define DB_ROOT2 1.4142135623730951
#define DB_HALF_PI 1.5707963267948966
#define DB_TRIM 0.818898

enum { DB_SOFT = 0, DB_MEDIUM, DB_HARD };

/* A trapezoidal state-variable section's two integrators. */
typedef struct db_section {
  double s1, s2;
} db_section;

typedef struct db_bands {
  db_section low_a, low_b, low_turn, rest_a, rest_b;
} db_bands;

/* What follows a level's rises and falls, for the transients. */
typedef struct db_shaper {
  double pass[2]; /* the high-pass before it, of each channel */
  double fast, slow, attack, hold, tail;
} db_shaper;

typedef struct db_ring {
  double s1, s2, x;
} db_ring;

typedef struct db_channel {
  double squeeze;  /* the compressor's gain, dB */
  double limit;    /* Medium's */
  db_bands bands;
  db_section dry_a, dry_b;
  db_ring boom, high_pass;
  double damp;
  double peak[2];
} db_channel;

typedef struct drum_buss {
  fx_glide v;
  double fs;
  /* the fixed ones */
  double g_low, g_high; /* the split's */
  double squeeze_attack, squeeze_release, limit_attack;
  double shaper_pass, shaper_back;
  double rise_fast, rise_slow, fall_fast, rise_tail, fall_tail, bend;
  double peak_b0, peak_b1, peak_b2, peak_a2;
  /* the settings' */
  double squeeze_in, drive, drive_gain, soft, hard, hard_mix, low_gain;
  double boom_w, boom_damp, boom_fall;
  double crunch;
  double damp_g, damp_high;
  double attack, sustain;
  db_channel channel[2];
  db_shaper low, high;
  int32_t awake, quiet_in, quiet_out;
} drum_buss;

static size_t db_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(drum_buss);
}

static float db_default(int32_t p) {
  switch (p) {
    case LE_IFX_DB_ON:
    case LE_IFX_DB_BOOM_DECAY:
    case LE_IFX_DB_TRIM:
    case LE_IFX_DB_OUTPUT:
    case LE_IFX_DB_DRY_WET:
      return 1.0f;
    case LE_IFX_DB_DRIVE:
      return 0.2f;
    case LE_IFX_DB_DAMP:
      return 9200.0f;
    case LE_IFX_DB_BOOM_FREQ:
      return 50.0f;
    default:
      return 0.0f;
  }
}

static float db_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_DB_DRIVE:
    case LE_IFX_DB_CRUNCH:
    case LE_IFX_DB_BOOM:
    case LE_IFX_DB_BOOM_DECAY:
    case LE_IFX_DB_DRY_WET:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_DB_TYPE:
      return fx_choice(v, 2.0f);
    case LE_IFX_DB_DAMP:
      return fx_clamp(v, 500.0f, 20000.0f);
    case LE_IFX_DB_TRANSIENTS:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_DB_BOOM_FREQ:
      return fx_clamp(v, 30.0f, 90.0f);
    case LE_IFX_DB_TRIM:
      return fx_clamp(v, 0.000316227766f, 1.0f);
    case LE_IFX_DB_OUTPUT:
      return fx_clamp(v, 0.01f, 1.41253754f);
    default:
      return fx_switch(v);
  }
}

static int db_jumps(int32_t p) {
  return p == LE_IFX_DB_ON || p == LE_IFX_DB_COMPRESS || p == LE_IFX_DB_TYPE ||
         p == LE_IFX_DB_BOOM_HEAR;
}

static double db_limit(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }

/* log2 to a few parts in 10^5. */
static double db_log2(double x) {
  int e;
  const double u = 2.0 * frexp(x, &e) - 1.0;
  return (double)(e - 1) +
         u * (2.1196217578 + u * (0.3883264985 - 0.0384236249 * u)) / (u + 1.4695246313);
}

static double db_gain(double db) { return (double)fx_db((float)db); }

/* The wave shaper of the middle band and of the output. */
static double db_shape(double x) {
  return (double)fx_sin((float)(DB_HALF_PI * db_limit(x, -1.0, 1.0)));
}

/* How far a one-pole that takes `seconds` goes in a frame. */
static double db_step(const drum_buss* b, double seconds) {
  return 1.0 - le_exp(-1.0 / (seconds * b->fs));
}

static void db_coefficients(drum_buss* b) {
  const float* v = b->v.now;
  const int type = (int)v[LE_IFX_DB_TYPE];
  const double amount = (double)v[LE_IFX_DB_DRIVE];
  const int feeds = v[LE_IFX_DB_COMPRESS] >= 0.5f && type != DB_SOFT;
  b->squeeze_in = feeds ? db_gain(18.0 * amount) : 1.0;
  /* the drive then drives the compressor instead */
  b->drive = feeds ? 0.0 : amount;
  b->soft = db_gain(10.0 * (0.5 - fabs(0.5 - b->drive)));
  b->drive_gain = db_gain(15.0 * b->drive);
  const double a = 0.15555 * le_exp(1.5040755 * b->drive);
  b->hard = le_exp10(0.875 * a);
  b->hard_mix = db_limit((b->hard - 1.0) / (DB_HALF_PI - 1.0), 0.0, 1.0);
  b->low_gain = type == DB_HARD ? le_exp10(1.125 * a) : 1.0;

  double turn = (double)v[LE_IFX_DB_BOOM_FREQ] / b->fs;
  if (turn > 0.25) turn = 0.25;
  b->boom_w = 2.0 * le_sin(3.141592653589793 * turn);
  double less = 1.0 - (double)v[LE_IFX_DB_BOOM];
  less *= less;
  b->boom_damp = 2.0 * (1.0 - 0.9925 * (1.0 - less * less));
  b->boom_fall = -2.0 * (1.0 - (double)v[LE_IFX_DB_BOOM_DECAY]);

  const double c = 1.0 + 0.92 * (double)v[LE_IFX_DB_CRUNCH];
  b->crunch = DB_TRIM * c * c;

  double w = 6.283185307179586 * (double)v[LE_IFX_DB_DAMP] / b->fs;
  w *= w;
  const double share = w / (w + 2.4674011);
  const double p = share * 2.4674011;
  const double g2 = 4.0 * p / (4.0 - p);
  const double g = sqrt(g2);
  b->damp_g = g / (g + 2.0);
  const double high = share + (share - 1.0) * g2 * 0.25;
  b->damp_high = sqrt(high > 0.0 ? high : 0.0);

  const double t = (double)v[LE_IFX_DB_TRANSIENTS];
  b->attack = db_limit(fabs(t > -0.7 ? t : -0.7), 0.0, 1.0);
  b->sustain = t > 0.0 ? 0.7 * t : db_limit(1.2 * t + 0.1, -1.0, 0.0);
}

static void db_init(void* d, int32_t sample_rate, const float* v) {
  drum_buss* b = (drum_buss*)d;
  b->fs = (double)sample_rate;
  b->g_low = le_tan(3.141592653589793 * 116.0 / b->fs);
  b->g_high = le_tan(3.141592653589793 * fmin(8140.0 / b->fs, 0.49));
  b->squeeze_attack = db_step(b, 0.001);
  b->squeeze_release = db_step(b, 0.4);
  b->limit_attack = db_step(b, 0.00143);
  const double u = 2.0 * le_tan(3.141592653589793 * 2.1 / b->fs);
  b->shaper_pass = 2.0 / (2.0 + u);
  b->shaper_back = (u - 2.0) / (u + 2.0);
  b->rise_fast = db_step(b, 1.1e-5);
  b->rise_slow = db_step(b, 0.00955);
  b->fall_fast = db_step(b, 0.0956);
  b->rise_tail = db_step(b, 0.00061);
  b->fall_tail = db_step(b, 0.088);
  b->bend = 3141.592653589793 / b->fs;
  /* a dip of 4.76 dB at 696 Hz */
  const double w = 2.0 * le_tan(3.141592653589793 * 696.0 / b->fs);
  const double a = 0.57811004;
  const double r = 1.0 / (0.51 * sqrt(a));
  const double n = w * w + 2.0 * w * r + 4.0;
  b->peak_b0 = (w * w + 2.0 * w * r * a + 4.0) / n;
  b->peak_b1 = 2.0 * (w * w - 4.0) / n;
  b->peak_b2 = (w * w - 2.0 * w * r * a + 4.0) / n;
  b->peak_a2 = (w * w - 2.0 * w * r + 4.0) / n;
  b->channel[0].limit = b->channel[1].limit = 1.0;
  fx_glide_init(&b->v, sample_rate, v, LE_IFX_DB_PARAMS);
  db_coefficients(b);
}

static void db_set_values(void* d, const float* v) {
  drum_buss* b = (drum_buss*)d;
  fx_glide_to(&b->v, v, db_jumps);
  db_coefficients(b);
}

static int db_reset(void* d) {
  drum_buss* b = (drum_buss*)d;
  memset(b->channel, 0, sizeof(b->channel));
  memset(&b->low, 0, sizeof(b->low));
  memset(&b->high, 0, sizeof(b->high));
  b->channel[0].limit = b->channel[1].limit = 1.0;
  b->awake = b->quiet_in = b->quiet_out = 0;
  return 1;
}

/* A second-order section at `g`: what is low, and the input less twice the
 * band, which is all of it with its phase turned. */
static double db_section_run(db_section* z, double g, double x, double* turned) {
  const double e = (x - (g + DB_ROOT2) * z->s1 - z->s2) / (1.0 + g * (g + DB_ROOT2));
  const double band = z->s1 + g * e;
  const double low = z->s2 + g * band;
  z->s1 = band + g * e;
  z->s2 = low + g * band;
  *turned = x - 2.0 * DB_ROOT2 * band;
  return low;
}

static double db_compress(drum_buss* b, db_channel* c, double x) {
  const double u = fabs(x * b->squeeze_in);
  double over = 6.020599913 * db_log2(u > 1.0e-6 ? u : 1.0e-6) + 20.0;
  if (over < 0.0) over = 0.0;
  const double goal = over * (-2.0 / 3.0);
  c->squeeze += (goal < c->squeeze ? b->squeeze_attack : b->squeeze_release) * (goal - c->squeeze);
  return x * b->squeeze_in * db_gain(c->squeeze) * 3.6;
}

static double db_drive(drum_buss* b, db_channel* c, int type, double y) {
  if (type == DB_SOFT) {
    const double s = db_limit(y, -1.0, 1.0);
    return b->soft * ((1.0 - b->drive) * y + b->drive * b->drive * (3.0 * s - 4.0 * s * s * s));
  }
  if (type == DB_MEDIUM) {
    const double z = y * b->drive_gain;
    const double sign = z > 0.0 ? 1.0 : -1.0;
    const double size = z * sign;
    const double goal = size > 0.42 ? 0.29 / (size - 0.42) : 1.0;
    const double s = c->limit + b->limit_attack * (goal - c->limit);
    const double held = 0.42 + (size - 0.42) * s;
    c->limit = held < size ? s : 1.0;
    return db_limit(held < size ? sign * held : z, -1.0, 1.0);
  }
  const double z = y * b->hard;
  const double k = db_limit(z, -DB_HALF_PI, DB_HALF_PI), k2 = k * k;
  const double bent = k + k * k2 * (-0.166656828 + k2 * (0.008309316 - 0.000183646 * k2));
  return (1.0 - b->hard_mix) * z + b->hard_mix * bent;
}

/* A second-order high-pass that rings as its damping falls. */
static double db_ring_run(db_ring* z, double w, double damp, double x) {
  const double y = db_limit(z->s2 + (x - z->x) + w * z->s1, -1.0, 1.0);
  z->s1 += w * (-damp * z->s1 - y);
  z->s2 = y;
  z->x = x;
  return y;
}

/* A one-pole that rises fast and falls very slowly, by where it stands. */
static double db_bent(const drum_buss* b, double* z, double x, double up, double down) {
  const double d = x - *z;
  const double g = b->bend / (d < 0.0 ? down * (1.0 - 0.9 * *z) + 10.0
                                      : up * (1.0 - 0.999 * *z) + 1.0);
  const double h = d * g / (1.0 + g);
  const double y = *z + h;
  *z = y + h;
  return y;
}

/* The gain for what comes in: by its attacks and by what follows them. */
static double db_shaper_run(const drum_buss* b, db_shaper* s, double left, double right,
                            double attack, double sustain) {
  const double in[2] = {left, right};
  double level = 2.2250738585072014e-308;
  for (int c = 0; c < 2; ++c) {
    const double y = s->pass[c] + b->shaper_pass * in[c];
    s->pass[c] = -b->shaper_pass * in[c] - y * b->shaper_back;
    level = fmax(level, fabs(y));
  }
  const double m = 0.51814 * (double)fx_exp2((float)(0.1717 * db_log2(level)));
  s->fast += (m > s->fast ? b->rise_fast : b->fall_fast) * (m - s->fast);
  s->slow += (m > s->slow ? b->rise_slow : b->fall_fast) * (m - s->slow);
  const double hit =
      db_bent(b, &s->attack, db_limit(s->fast - s->slow - 0.0594, 0.0, 0.124), 0.192, 78.0);
  const double hold = db_bent(b, &s->hold, m, 0.121, 81034.0);
  s->tail += (m > s->tail ? b->rise_tail : b->fall_tail) * (m - s->tail);
  const double after = fmax(1.182 * (hold - s->tail - 0.001612), 0.0);
  return db_gain(db_limit(124.0 * hit * attack + 92.0 * after * sustain, -200.0, 60.0));
}

/* One channel up to the two shapers: its low end, the rest, and the dry. */
static void db_channel_run(drum_buss* b, db_channel* c, float in, double* low, double* boom,
                           double* high, double* dry) {
  const float* v = b->v.now;
  const int type = (int)v[LE_IFX_DB_TYPE];
  double turned, unused;
  double y = (double)in * (double)v[LE_IFX_DB_TRIM];
  if (v[LE_IFX_DB_COMPRESS] >= 0.5f) y = db_compress(b, c, y);
  y = db_drive(b, c, type, y);

  db_bands* z = &c->bands;
  const double once = db_section_run(&z->low_a, b->g_low, y, &turned);
  const double lows = db_section_run(&z->low_b, b->g_low, once, &unused);
  const double rest = turned - lows;
  db_section_run(&z->low_turn, b->g_high, lows, low);
  const double mids_once = db_section_run(&z->rest_a, b->g_high, rest, &turned);
  const double mids = db_section_run(&z->rest_b, b->g_high, mids_once, &unused);
  const double highs = turned - mids;
  *boom = db_ring_run(&c->boom, b->boom_w, b->boom_damp, *low * b->low_gain) * DB_TRIM;

  y = db_ring_run(&c->high_pass, b->boom_w, 2.0, highs + db_shape(mids * b->crunch));
  const double t = b->damp_g * (y - c->damp);
  const double damped = c->damp + t;
  c->damp = damped + t;
  *high = damped + b->damp_high * (y - damped);

  db_section_run(&c->dry_a, b->g_low, (double)in, &turned);
  db_section_run(&c->dry_b, b->g_high, turned, dry);
}

static double db_output(const drum_buss* b, db_channel* c, double x) {
  const double y = c->peak[0] + b->peak_b0 * x;
  c->peak[0] = c->peak[1] + b->peak_b1 * (x - y);
  c->peak[1] = b->peak_b2 * x - b->peak_a2 * y;
  return db_shape(y) * (double)b->v.now[LE_IFX_DB_OUTPUT];
}

static void db_frame(drum_buss* b, float* left, float* right) {
  const float* v = b->v.now;
  const int hear = v[LE_IFX_DB_BOOM_HEAR] >= 0.5f;
  const double mix = hear ? 1.0 : (double)v[LE_IFX_DB_DRY_WET];
  float* const io[2] = {left, right};
  double low[2], boom[2], high[2], dry[2];
  for (int c = 0; c < 2; ++c) {
    db_channel_run(b, &b->channel[c], *io[c], &low[c], &boom[c], &high[c], &dry[c]);
  }
  const double under = db_shaper_run(b, &b->low, low[0], low[1], 0.0, b->boom_fall);
  const double over = db_shaper_run(b, &b->high, high[0], high[1], b->attack, b->sustain);
  for (int c = 0; c < 2; ++c) {
    const double wet =
        db_output(b, &b->channel[c], boom[c] * under + (hear ? 0.0 : high[c] * over));
    *io[c] = (float)(wet * mix + dry[c] * (1.0 - mix));
  }
}

static void db_process(void* d, float* left, float* right, int32_t frames) {
  drum_buss* b = (drum_buss*)d;
  const int32_t rest_in = (int32_t)(0.17 * b->fs), rest_out = (int32_t)(0.05 * b->fs);
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t end = at + fx_glide_run(&b->v, frames - at, &moved);
    if (moved) db_coefficients(b);
    for (; at < end; ++at) {
      const int still = left[at] == 0.0f && right[at] == 0.0f;
      if (!still) {
        b->awake = 1;
        b->quiet_in = b->quiet_out = 0;
      } else if (!b->awake) {
        continue;
      }
      db_frame(b, left + at, right + at);
      if (!still) continue;
      if (b->quiet_in < rest_in) {
        b->quiet_in++;
        continue;
      }
      b->quiet_out =
          fabsf(left[at]) < 1.0e-4f && fabsf(right[at]) < 1.0e-4f ? b->quiet_out + 1 : 0;
      if (b->quiet_out >= rest_out) b->awake = 0;
    }
  }
}

const le_inst_fx le_ifx_drum_buss = {
    .id = LE_INST_FX_DRUM_BUSS,
    .params = LE_IFX_DB_PARAMS,
    .size = db_size,
    .def = db_default,
    .clamp = db_clamp,
    .init = db_init,
    .set_values = db_set_values,
    .reset = db_reset,
    .process = db_process,
};
