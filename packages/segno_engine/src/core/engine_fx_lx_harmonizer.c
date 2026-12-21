/* The Looper X Harmonizer: see engine_fx_lx_harmonizer.h. Every multiply
 * and add rounds on its own, so this file never contracts a multiply-add. */
#include "engine_fx_lx_harmonizer.h"

#include <math.h>
#include <string.h>

#include "engine_fx_lx_math.h"

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#define TWO_PI 6.28318548f
#define Q14 16384.0f
#define Q14_INV 6.10351562e-05f
/* A change this small is no change. */
#define GLIDE_MIN 1.1920929e-07f
/* The parameters are read once per 256 samples at 48 kHz. */
#define BLOCK_48K 256
/* Weight of a candidate that repeats the last note. */
#define REPEAT_WEIGHT 2.0f
/* No chord tone or neighbour. */
#define NO_TONE 99
/* Scale candidates this far off are not candidates. */
#define NO_STEP 99

/* The equal-tempered notes' frequencies from 55 Hz up, in units of 440 Hz. */
static const float kNoteRatio[72] = {
    0.125f,       0.132432893f, 0.140307754f, 0.148650885f, 0.157490134f,
    0.166854978f, 0.176776692f, 0.187288389f, 0.198425129f, 0.210224107f,
    0.222724676f, 0.235968575f, 0.25f,        0.264865786f, 0.280615509f,
    0.297301769f, 0.314980268f, 0.333709955f, 0.353553385f, 0.374576777f,
    0.396850258f, 0.420448214f, 0.445449352f, 0.47193715f,  0.5f,
    0.529731572f, 0.561231017f, 0.594603539f, 0.629960537f, 0.66741991f,
    0.707106769f, 0.749153554f, 0.793700516f, 0.840896428f, 0.890898705f,
    0.9438743f,   1.0f,         1.05946314f,  1.12246203f,  1.18920708f,
    1.25992107f,  1.33483982f,  1.41421354f,  1.49830711f,  1.58740103f,
    1.68179286f,  1.78179741f,  1.8877486f,   2.0f,         2.11892629f,
    2.24492407f,  2.37841415f,  2.51984215f,  2.66967964f,  2.82842708f,
    2.99661422f,  3.17480206f,  3.36358571f,  3.56359482f,  3.7754972f,
    4.0f,         4.23785257f,  4.48984814f,  4.75682831f,  5.0396843f,
    5.33935928f,  5.65685415f,  5.99322844f,  6.34960413f,  6.72717142f,
    7.12718964f,  7.5509944f};

/* The scales' notes above the key. */
static const uint8_t kScales[LE_LX_HARM_SCALES][12] = {
    {1, 0, 1, 0, 1, 1, 0, 1, 0, 1, 0, 1}, /* major */
    {1, 0, 1, 1, 0, 1, 0, 1, 1, 0, 1, 0}, /* natural minor */
    {1, 0, 1, 1, 0, 1, 0, 1, 1, 0, 0, 1}, /* harmonic minor */
    {1, 0, 1, 1, 0, 1, 0, 1, 0, 1, 0, 1}, /* melodic minor */
    {1, 0, 1, 1, 0, 1, 0, 1, 0, 1, 1, 0}, /* dorian */
    {1, 1, 0, 1, 0, 1, 0, 1, 1, 0, 1, 0}, /* phrygian */
    {1, 0, 1, 0, 1, 0, 1, 1, 0, 1, 0, 1}, /* lydian */
    {1, 0, 1, 0, 1, 1, 0, 1, 0, 1, 1, 0}, /* mixolydian */
    {1, 1, 0, 1, 0, 1, 1, 0, 1, 0, 1, 0}, /* locrian */
};

/* An interval: the semitones it names, where its high-pass sits, and for
 * Scale the steps it may land on with their weights, best first. */
typedef struct interval {
  int32_t semitones;
  float highpass_hz;
  int32_t step[4];
  float weight[4];
} interval;

static const interval kScaleIntervals[LE_LX_HARM_SCALE_PITCHES] = {
    {12, 60.0000343f, {12, NO_STEP, NO_STEP, NO_STEP}, {1, 0, 0, 0}},
    {10, 53.4539490f, {10, 11, 9, 12}, {1, 1, 0.1f, 0.1f}},
    {9, 50.4538078f, {8, 9, 7, 10}, {1, 1, 0.1f, 0.1f}},
    {7, 44.9492264f, {7, 6, 8, NO_STEP}, {1, 0.1f, 0.1f, 0.9f}},
    {5, 40.0452042f, {5, 4, 6, NO_STEP}, {1, 0.1f, 0.1f, 0.9f}},
    {4, 37.7976379f, {3, 4, 5, 2}, {1, 1, 0.1f, 0.1f}},
    {2, 33.6738663f, {2, 1, 2, NO_STEP}, {1, 1, 0.1f, 0}},
    {-2, 30.0f, {-2, -1, -3, 0}, {1, 1, 0.1f, 0.1f}},
    {-4, 30.0f, {-3, -4, -5, -2}, {1, 1, 0.1f, 0.1f}},
    {-5, 30.0f, {-5, -4, -6, NO_STEP}, {1, 0.1f, 0.1f, 0.9f}},
    {-7, 30.0f, {-7, -6, -8, NO_STEP}, {1, 0.1f, 0.1f, 0.9f}},
    {-9, 30.0f, {-8, -9, -7, -10}, {1, 1, 0.1f, 0.1f}},
    {-10, 30.0f, {-10, -11, -9, -12}, {1, 1, 0.1f, 0.1f}},
    {-12, 30.0f, {-12, NO_STEP, NO_STEP, NO_STEP}, {1, 0, 0, 0}},
};

/* Auto's: the high-pass, and how many chord tones away the voice sings. */
static const struct {
  int32_t semitones;
  float highpass_hz;
  int32_t tones;
} kAutoIntervals[LE_LX_HARM_AUTO_PITCHES] = {
    {12, 60.0000343f, 3}, {7, 44.9492264f, 2}, {4, 37.7976379f, 1},
    {0, 30.0f, 0},        {-4, 30.0f, -1},     {-7, 30.0f, -2},
    {-12, 30.0f, -3}};

/* --- filters ----------------------------------------------------------- */

/* Below, [s] and [c] are the sine and cosine of the corner's angle. A
 * corner the rate cannot hold stops just under half of it. */
static void corner(float hz, float fs, float* s, float* c) {
  if (hz > 0.49f * fs) hz = 0.49f * fs;
  le_lx_sincosf((hz * TWO_PI) / fs, s, c);
}

static le_lx_harm_section lowpass(float hz, float fs, float q) {
  float s, c;
  corner(hz, fs, &s, &c);
  const float alpha = (s * 0.5f) / q;
  const float inv = 1.0f / (alpha + 1.0f);
  const float k = (1.0f - c) * inv;
  return (le_lx_harm_section){(c * -2.0f) * inv, (1.0f - alpha) * inv,
                              0.5f * k, k, 0.5f * k};
}

static le_lx_harm_section highpass(float hz, float fs, float q) {
  float s, c;
  corner(hz, fs, &s, &c);
  const float alpha = (s * 0.5f) / q;
  const float inv = 1.0f / (alpha + 1.0f);
  const float k = inv + c * inv;
  return (le_lx_harm_section){(c * -2.0f) * inv, (1.0f - alpha) * inv,
                              0.5f * k, -k, 0.5f * k};
}

/* Peak and shelves at linear [gain], quality 1. */
static le_lx_harm_section peak(float hz, float fs, float gain) {
  float s, c;
  corner(hz, fs, &s, &c);
  const float a = sqrtf(gain);
  const float alpha = s * 0.5f;
  const float d = alpha / a;
  const float m = a * alpha;
  const float inv = 1.0f / (d + 1.0f);
  const float k = c * inv;
  return (le_lx_harm_section){k * -2.0f, (1.0f - d) * inv, (1.0f + m) * inv,
                              -2.0f * k, (1.0f - m) * inv};
}

static le_lx_harm_section low_shelf(float hz, float fs, float gain) {
  float s, c;
  corner(hz, fs, &s, &c);
  const float a = sqrtf(gain);
  const float slope = s * sqrtf(a);
  const float sum = c + a * c;
  const float m = a - 1.0f;
  const float mc = m * c;
  const float up = mc + a, down = a - mc;
  const float inv = 1.0f / (up + (slope + 1.0f));
  return (le_lx_harm_section){
      ((m + sum) * -2.0f) * inv, ((up + 1.0f) - slope) * inv,
      (a * (down + (slope + 1.0f))) * inv, ((2.0f * a) * (m - sum)) * inv,
      (a * inv) * ((down + 1.0f) - slope)};
}

static le_lx_harm_section high_shelf(float hz, float fs, float gain) {
  float s, c;
  corner(hz, fs, &s, &c);
  const float a = sqrtf(gain);
  const float slope = s * sqrtf(a);
  const float sum = c + a * c;
  const float m = a - 1.0f;
  const float mc = (1.0f - a) * c;
  const float up = mc + a, down = a - mc;
  const float diff = m - sum;
  const float inv = 1.0f / (up + (slope + 1.0f));
  return (le_lx_harm_section){
      (diff + diff) * inv, (up + (1.0f - slope)) * inv,
      (a * (down + (slope + 1.0f))) * inv, ((-2.0f * a) * (sum + m)) * inv,
      (a * (down + (1.0f - slope))) * inv};
}

/* What a section's memory feeds forward and back. */
static float ahead(const le_lx_harm_section* k, const le_lx_harm_mem* m) {
  return m->w2 * k->b2 + m->w1 * k->b1;
}
static float behind(const le_lx_harm_section* k, const le_lx_harm_mem* m) {
  return m->w2 * k->a2 + m->w1 * k->a1;
}
static void push(le_lx_harm_mem* m, float w) {
  m->w2 = m->w1;
  m->w1 = w;
}

/* The [n] sections of a chain that follow another, after [y], what the
 * section before them fed forward, and [w] x [b0], its new input. */
static float chain_on(const le_lx_harm_section* k, le_lx_harm_mem* m, int n,
                      float y, float w, float b0) {
  for (int i = 0; i < n; i++) {
    const float next = ahead(k, &m[i]);
    w = ((y - m[i].w1 * k->a1) - m[i].w2 * k->a2) + w * b0;
    push(&m[i], w);
    y = next;
    b0 = k->b0;
  }
  return y + w * b0;
}

/* [x] through [n] copies of section [k]. */
static float chain(const le_lx_harm_section* k, le_lx_harm_mem* m, int n,
                   float x) {
  const float y = ahead(k, m);
  const float w = x - behind(k, m);
  push(m, w);
  return chain_on(k, m + 1, n - 1, y, w, k->b0);
}

/* A first-order high-pass's {pole, gain}. */
static void one_pole_highpass(float hz, float fs, float* k) {
  float s, c;
  corner(hz * 0.5f, fs, &s, &c);
  const float inv = 1.0f / (s + c);
  k[0] = (s - c) * inv;
  k[1] = c * inv;
}

/* The envelope [env] moved to [x]: [attack] when it rises. */
static float follow(const le_lx_harm* h, float env, float x) {
  return x + (env - x) * (x > env ? h->attack : h->release);
}

/* --- delay lines ------------------------------------------------------- */

static int32_t wrap(int32_t i, int32_t n) { return i < 0 ? i + n : i; }
static int32_t step_head(int32_t i, int32_t n) { return i + 1 == n ? 0 : i + 1; }

/* The short delay lines hold 16 bits, 2.0 full scale. Past that the value
 * wraps, as on the Looper X. */
static int16_t to_q14(float x) {
  const float v = x * Q14;
  if (!(fabsf(v) < 2147483648.0f)) return v > 0.0f ? -1 : 0;
  return (int16_t)(uint16_t)((uint32_t)(int32_t)v & 0xffffu);
}

/* One read of [t] with its delay wanted at [want]: the delays to read and
 * the new one's share, 0 for [a] alone. */
static float tap_step(le_lx_harm_tap* t, int32_t want, float step, int32_t* a,
                      int32_t* b) {
  if (t->fading) {
    t->mix += step;
    if (t->mix > 1.0f) {
      t->delay = t->target;
      t->fading = 0;
    }
  }
  if (!t->fading && t->delay != want) {
    t->target = want;
    t->mix = step;
    t->fading = 1;
  }
  *a = t->delay;
  *b = t->target;
  return t->fading ? t->mix : 0.0f;
}

static float read_tap(le_lx_harm_tap* t, int32_t want, float step,
                      const float* line, int32_t n, int32_t head) {
  int32_t a, b;
  const float mix = tap_step(t, want, step, &a, &b);
  const float old = line[wrap(head - a, n)];
  if (!t->fading) return old;
  return (1.0f - mix) * old + mix * line[wrap(head - b, n)];
}

/* [filled]: how much of [line] has been written; further back is silent. */
static float read_tap_q14(le_lx_harm_tap* t, int32_t want, float step,
                          const int16_t* line, int32_t n, int32_t head,
                          int32_t filled) {
  int32_t a, b;
  const float mix = tap_step(t, want, step, &a, &b);
  const float old = a <= filled ? (float)line[wrap(head - a, n)] : 0.0f;
  if (!t->fading) return old * Q14_INV;
  const float now = b <= filled ? (float)line[wrap(head - b, n)] : 0.0f;
  return ((1.0f - mix) * old + now * mix) * Q14_INV;
}

/* [line] [pos] samples back, interpolated. */
static float read_lerp(const float* line, int32_t n, int32_t head, float pos) {
  const int32_t whole = (int32_t)pos;
  const float frac = pos - (float)whole;
  const float y = (1.0f - frac) * line[wrap(head - whole, n)];
  return y + frac * line[wrap(head - (whole + 1), n)];
}

/* --- the detector ------------------------------------------------------ */

/* The sum of taps [from] .. [to] of the low-pass, four at a time: newest
 * input at [pos], and the filter is symmetric. */
static float fir_span(const le_lx_harm* h, int32_t pos, int from, int to,
                      float y) {
  const float* const x = h->det.fir;
  float lane[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  int k = from;
  if (to - from + 1 >= 4) {
    for (; k + 3 <= to; k += 4) {
      for (int i = 0; i < 4; i++) {
        const int t = k + i;
        lane[i] += (x[wrap(pos - t, LE_LX_HARM_FIR)] +
                    x[(pos + 1 + t) % LE_LX_HARM_FIR]) *
                   h->taps[t];
      }
    }
    y += (lane[0] + lane[2]) + (lane[1] + lane[3]);
  }
  for (; k <= to; k++) {
    y += (x[wrap(pos - k, LE_LX_HARM_FIR)] +
          x[(pos + 1 + k) % LE_LX_HARM_FIR]) *
         h->taps[k];
  }
  return y;
}

static float fir(const le_lx_harm* h, int32_t pos) {
  const float* const x = h->det.fir;
  const int last = LE_LX_HARM_FIR_HALF - 1;
  const int turn = pos < last ? pos : last;
  float y = (x[pos] + x[(pos + 1) % LE_LX_HARM_FIR]) * h->taps[0];
  if (turn >= 1) y = fir_span(h, pos, 1, turn, y);
  if (turn < last) y = fir_span(h, pos, turn + 1, last, y);
  return y;
}

/* Adds this sample's share of the autocorrelation. */
static void correlate(le_lx_harm* h) {
  le_lx_harm_detector* const d = &h->det;
  const float w = 1.0f / (float)h->lag_step;
  const float now = d->line[d->head];
  const float late = d->line[wrap(d->head - h->lag_min, h->det_len)];
  if (d->part > 0) {
    d->part--;
    d->sum += now * w;
    d->sum_late += late * w;
  } else {
    d->part = h->lag_step - 1;
    d->avg = d->sum;
    d->avg_late = d->sum_late;
    d->sum = w * now;
    d->sum_late = w * late;
    d->pos = d->pos > 0 ? d->pos - 1 : LE_LX_HARM_LAGS - 1;
  }
  d->past[d->pos] = d->avg_late;
  /* Four shares of 41 lags, whatever the step. */
  const int quarter = LE_LX_HARM_LAGS / 4;
  const int every = h->lag_step / 4;
  if (d->part % every != 0) return;
  const int first = quarter * (d->part / every);
  for (int i = first; i < first + quarter; i++) {
    const int at = d->pos + i;
    d->acc[i] += d->avg *
                 d->past[at >= LE_LX_HARM_LAGS ? at - (LE_LX_HARM_LAGS - 1) : at];
  }
}

/* The autocorrelation's highest peak, in samples. Long lags weigh less,
 * the more so the brighter the input. */
static void find_peak(le_lx_harm* h) {
  le_lx_harm_detector* const d = &h->det;
  const float slope = d->tilt * 0.00609756075f;
  int best = 0;
  float top = 0.0f;
  for (int i = 0; i < LE_LX_HARM_LAGS; i++) {
    if ((1.0f - (float)i * slope) * d->acc[i] > top) {
      best = i;
      top = d->acc[i];
    }
  }
  const float at = d->acc[best];
  const float before = best > 0 ? d->acc[best - 1] : 0.0f;
  const float after = best < LE_LX_HARM_LAGS - 1 ? d->acc[best + 1] : 0.0f;
  const float half = (after - before) * 0.5f;
  const float bend = half + (at - after);
  float den = bend + bend;
  if (den == 0.0f) den = 1.0f;
  float lag = ((float)(best * h->lag_step) + (float)h->lag_min) +
              (half * (float)h->lag_step) / den;
  if (lag < 0.0f) {
    lag = 0.0f;
  } else if (h->delay_max + 1.0f <= lag) {
    lag = h->delay_max + 1.0f;
  }
  d->lag = lag;
  d->heard = 1;
  d->wait = h->det_wait;
  memset(d->acc, 0, sizeof d->acc);
}

static int32_t pitch_class(int32_t n) { return ((n % 12) + 12) % 12; }

/* The period the last three peaks agree on. */
static float heard_period(const le_lx_harm* h) {
  const float p = h->det.median;
  return h->period_min > p ? p + p : p;
}

/* The sung note, counted from A 55 Hz: its name from the tracked period,
 * its octave from the heard one. The Looper X reads the octave only when
 * the name changes; read with every name, an octave leap is a new note. */
static int32_t sung_note(const le_lx_harm* h) {
  float period = h->det.tracked / h->ratio;
  float low = 755.37738f;
  while (period < low) period += period;
  low += low;
  while (period > low) period *= 0.5f;
  const float curve = (period * period) * 7.23082667e-06f -
                      period * 0.0320141017f;
  const int32_t name = pitch_class((int32_t)(curve + 31.8605404f) + 3);

  const float hz = h->fs / heard_period(h);
  float top = 53.4342995f;
  int32_t octave = -1;
  while (hz > top) {
    top += top;
    octave++;
  }
  /* Octaves part between G# and A, where the two readings can fall on
   * either side. */
  if (name == 11 && hz < 0.75f * top) octave--;
  if (name == 0 && hz > 0.75f * top) octave++;
  return name + octave * 12;
}

static void read_note(le_lx_harm* h, float level) {
  le_lx_harm_detector* const d = &h->det;
  d->note = sung_note(h);

  /* Not a note when little of it is low. */
  const float body = fabsf(level);
  const float low_body = fabsf(d->line[d->head]);
  d->mid_power = 0.999000013f * d->mid_power + body * 0.000999987125f;
  d->low_power = 0.999000013f * d->low_power + low_body * 0.000999987125f;
  if (d->checks <= 350) {
    d->checks++;
    return;
  }
  /* From then on every second analysis is tested. */
  d->checks = 350;
  if (d->mid_power / d->low_power > 1.5f || d->low_power < 0.002f) {
    d->heard = 0;
  }
}

static float median3(float a, float b, float c) {
  if (a < b) {
    const float t = a;
    a = b;
    b = t;
  }
  if (b >= c) return b;
  return c > a ? a : c;
}

/* Listens to one sample; [mono] is the input. */
static void detect(le_lx_harm* h, float mono) {
  le_lx_harm_detector* const d = &h->det;
  d->level = follow(h, d->level, fabsf(mono));
  const float level = 9.99999996e-12f + d->level * 2000.0f;
  d->in[d->in_head] = to_q14(mono);
  const float x = read_tap_q14(&d->tap, h->det_delay, h->fade_step, d->in,
                               h->det_in_len, d->in_head, h->det_in_len) /
                  level;
  d->in_head = step_head(d->in_head, h->det_in_len);

  /* 30 Hz high-pass, 20 kHz low-pass twice, 100 Hz high-pass. */
  const float first = x - d->hp30 * h->hp30[0];
  const float w0 = (d->hp30 * -h->hp30[1] - behind(&h->lp20k, &d->band[0])) +
                   first * h->hp30[1];
  d->hp30 = first;
  const float y0 = ahead(&h->lp20k, &d->band[0]);
  push(&d->band[0], w0);
  const float y1 = ahead(&h->lp20k, &d->band[1]);
  const float w1 = ((y0 - d->band[1].w1 * h->lp20k.a1) -
                    d->band[1].w2 * h->lp20k.a2) +
                   w0 * h->lp20k.b0;
  push(&d->band[1], w1);
  const float last = (y1 - d->hp100 * h->hp100[0]) + w1 * h->lp20k.b0;
  const float banded = d->hp100 * -h->hp100[1] + last * h->hp100[1];
  d->hp100 = last;
  d->fir[d->fir_pos] = banded;
  d->line[d->head] = fir(h, d->fir_pos);
  d->fir_pos = step_head(d->fir_pos, LE_LX_HARM_FIR);

  const float mid = chain(&h->hp1500, d->mid, 2, x);
  const float high = chain(&h->hp150, d->high, 2, x);
  d->low_level = follow(h, d->low_level, fabsf(banded));
  d->high_level = follow(h, d->high_level, fabsf(high));
  const float balance = d->low_level / d->high_level;
  if (balance > 1.14545453f) {
    d->tilt = 0.25f;
  } else {
    const float t = (1.0f - balance) * 2.75f;
    d->tilt = t > 0.0f ? 0.649999976f : t + 0.649999976f;
  }
  if (!d->started) {
    d->started = 1;
    d->heard = 1;
    d->step = 1;
  }

  /* 0: correlate until the count runs out, then take the peak. The next
   * three samples name the note, take the median, and start over. */
  switch (d->step) {
    case 1:
      d->wait--;
      read_note(h, mid);
      d->step = 2;
      break;
    case 2:
      d->wait--;
      if (!(d->lag < h->lag_valid) && d->heard) {
        d->next = d->next >= 2 ? 0 : d->next + 1;
        d->last[d->next] = d->lag;
        d->median = median3(d->last[0], d->last[1], d->last[2]);
      }
      d->heard = 0;
      d->step = 3;
      break;
    default:
      d->step = 0;
      if (--d->wait < 0) {
        find_peak(h);
        d->step = 1;
      } else {
        correlate(h);
      }
      break;
  }
}

/* The period the next grains use, and the one the note follows: it holds
 * within a sample and a half. */
static void track(le_lx_harm* h) {
  le_lx_harm_detector* const d = &h->det;
  const float p = heard_period(h);
  d->period = p;
  const float slack = 1.5f * h->ratio;
  if (p - d->tracked > slack) {
    d->tracked = p - slack;
  } else if (d->tracked - p > slack) {
    d->tracked = p + slack;
  }
}

/* --- notes ------------------------------------------------------------- */

static void aim(le_lx_harm* h, le_lx_harm_voice* v, int32_t note) {
  if (note < 0) {
    note = pitch_class(note);
  } else if (note > 71) {
    note = note % 12 + 60;
  }
  v->rate = (h->fs * -0.00227272720f) / kNoteRatio[note];
  h->chord_rate = -v->rate;
}

static void aim_scale(le_lx_harm* h, le_lx_harm_voice* v, int32_t base) {
  const interval* const k = &kScaleIntervals[v->pitch];
  int best = 0;
  float top = 0.0f;
  for (int i = 0; i < 4; i++) {
    float w = 0.0f;
    const int32_t n = base + k->step[i];
    if (k->step[i] != NO_STEP && h->in_scale[pitch_class(n)]) {
      w = v->last_note == n ? k->weight[i] * REPEAT_WEIGHT : k->weight[i];
    }
    if (w > top) {
      best = i;
      top = w;
    }
  }
  v->last_note = base + k->step[best];
  aim(h, v, v->last_note);
}

/* The chord's three tones and the neighbours a voice may take instead. */
typedef struct chord_notes {
  int32_t tone[3], near[2];
} chord_notes;

static chord_notes read_chord(int32_t chord) {
  const int32_t root = chord / 3, kind = chord % 3;
  chord_notes c = {{root, (root + 4) % 12, (root + 7) % 12},
                   {(root + 5) % 12, (root + 2) % 12}};
  if (kind == 1) {
    c.tone[1] = (root + 3) % 12;
    c.near[1] = NO_TONE;
  } else if (kind == 2) {
    c.tone[1] = (root + 5) % 12;
    c.near[0] = c.near[1] = NO_TONE;
  }
  return c;
}

/* [d] semitones from [base], or the first of its stand-ins that lands on
 * one of the chord's neighbours. */
static int32_t stand_in(const chord_notes* c, int32_t base, int32_t d) {
  static const struct {
    int32_t from, to[3], n;
  } kSwaps[] = {{1, {3, 4, 2}, 3},     {2, {3, 4, 0}, 2}, {-1, {-3, -4, -2}, 3},
                {-2, {-3, -4, 0}, 2},  {6, {7, 5, 0}, 2}, {-6, {-5, -7, 0}, 2}};
  for (size_t i = 0; i < sizeof kSwaps / sizeof kSwaps[0]; i++) {
    if (kSwaps[i].from != d) continue;
    for (int k = 0; k < kSwaps[i].n; k++) {
      const int32_t at = pitch_class(base + kSwaps[i].to[k]);
      if (at == c->near[0] || at == c->near[1]) return kSwaps[i].to[k];
    }
  }
  return d;
}

static void aim_auto(le_lx_harm* h, le_lx_harm_voice* v, int32_t base) {
  const int32_t tones = kAutoIntervals[v->pitch].tones;
  if (tones == 0) {
    aim(h, v, base);
    return;
  }
  const chord_notes c = read_chord(h->p.chord);
  const int32_t dir = tones > 0 ? 1 : -1;
  int32_t n = base + 1, left = tones * dir;
  for (;; n += dir) {
    const int32_t at = pitch_class(n);
    if (at == c.tone[0] || at == c.tone[1] || at == c.tone[2]) {
      if (--left == 0) break;
    }
  }
  aim(h, v, base + stand_in(&c, base, n - base));
}

static void aim_voices(le_lx_harm* h) {
  const int32_t moved = h->det.note != h->note;
  const int32_t chord = h->p.chord != h->chord;
  if (!moved && !chord && !h->retune) return;
  const int32_t base = h->det.note;
  if (moved || chord) {
    for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
      if (!h->voice[i].scale) aim_auto(h, &h->voice[i], base);
    }
  }
  if (moved || h->retune) {
    for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
      if (h->voice[i].scale) aim_scale(h, &h->voice[i], base);
    }
    h->retune = 0;
  }
  h->note = h->det.note;
  h->chord = h->p.chord;
}

/* --- the voices -------------------------------------------------------- */

/* Starts a grain when the last one is a target period old. */
static void schedule(le_lx_harm* h, le_lx_harm_voice* v, int32_t on,
                     float* every, float* periods) {
  if (on) {
    *periods = (float)((int32_t)(h->chord_rate / h->det.tracked) + 1);
    v->spacing = v->spacing * h->spacing_keep + h->spacing_take * v->rate;
    *every = -v->spacing;
  }
  v->since += 1.0f;
  if (!(v->since > *every)) return;
  v->next = v->next + 1 >= LE_LX_HARM_GRAINS ? 0 : v->next + 1;
  le_lx_harm_grain* const g = &v->grain[v->next];
  const float length = h->det.period * *periods;
  g->phase = -1.0f;
  g->step = 1.0f / h->det.period;
  g->drift = 0.0f;
  v->pos = *every + v->pos;
  if (v->pos > length * 7.0f) v->pos -= length * 7.0f;
  if (v->pos > length) v->pos -= length;
  g->start = (float)h->grain_delay + v->pos;
  v->since = 0.0f;
}

/* The sum of the voice's grains. */
static float sing(le_lx_harm* h, le_lx_harm_voice* v) {
  float y[LE_LX_HARM_GRAINS];
  for (int i = 0; i < LE_LX_HARM_GRAINS; i++) {
    le_lx_harm_grain* const g = &v->grain[i];
    if (!(g->phase < 1.0f)) {
      y[i] = 0.0f;
      continue;
    }
    g->drift = (v->gender + v->formant) + g->drift;
    float phase = g->phase + g->step;
    if (phase > 1.0f) phase = 1.0f;
    if (phase < -1.0f) phase = -1.0f;
    g->phase = phase;
    float a = 0.5f - fabsf(phase);
    a = a + a;
    const float window = (1.0f + (1.5f + (a * a) * -0.5f) * a) * 0.5f;
    float pos = g->drift + g->start;
    if (pos > h->delay_max) pos = h->delay_max;
    if (pos < 1.0f) pos = 1.0f;
    y[i] = window * read_lerp(h->input, h->input_len, h->input_head, pos);
  }
  float lane[4];
  for (int i = 0; i < 4; i++) lane[i] = (y[8 + i] + y[4 + i]) + y[i];
  return (lane[0] + lane[2]) + (lane[1] + lane[3]);
}

/* --- the wandering delay ------------------------------------------------ */

/* The minimal standard generator: 16807 x mod 2^31 - 1. */
static uint32_t draw(uint32_t* rng) {
  *rng = (uint32_t)((uint64_t)*rng * 16807u % 2147483647u);
  return *rng;
}

static float wander(le_lx_harm* h, le_lx_harm_wander* w, float x) {
  const int32_t n = h->wander_len, fade = h->wander_fade;
  w->line[w->head] = x;
  if (w->wait <= 0) {
    const uint32_t when = draw(&h->rng);
    const uint32_t where = draw(&h->rng) - 1u;
    w->wait = fade + (int32_t)(((uint64_t)when * (uint32_t)(fade + 1)) >> 32);
    float u = (float)where;
    u = u >= 2147483648.0f ? 0.99999994f : u * 4.65661287e-10f;
    w->target = (int32_t)(h->wander_max * ((h->wander_max * u) / h->wander_max));
    w->fade = fade;
  }
  w->wait--;
  float y = w->line[wrap(w->head - w->delay, n)];
  if (w->fade > 0) {
    float in, out;
    le_lx_sincosf((1.0f - (float)w->fade / (float)fade) * 1.57079637f, &in,
                  &out);
    y = w->line[wrap(w->head - w->target, n)] * in + y * out;
    if (--w->fade == 0) w->delay = w->target;
  }
  w->head = step_head(w->head, n);
  /* Off, the line keeps running and the dry side passes. */
  return h->p.stereo ? y + x * -4.37113883e-08f : x;
}

/* --- parameters -------------------------------------------------------- */

static void glide_to(le_lx_harm_glide* g, float target) {
  g->target = target;
  g->moving = 1;
}

static void glide_at(le_lx_harm_glide* g, float value) {
  g->target = g->value = g->last = value;
  g->left = g->moving = 0;
}

/* One control block of [g]; whether it moved. */
static int glide_step(const le_lx_harm* h, le_lx_harm_glide* g) {
  if (!g->moving) return 0;
  if (g->left == 0 || fabsf(g->target - g->last) > GLIDE_MIN) {
    if (fabsf(g->target - g->value) < GLIDE_MIN) {
      g->left = 1;
    } else {
      g->left = h->glide_steps;
    }
    g->last = g->target;
  }
  if (--g->left == 0) {
    g->value = g->target;
    g->moving = 0;
  } else {
    g->value = g->target * h->glide_take + h->glide_keep * g->value;
  }
  return 1;
}

static void design_eq(le_lx_harm* h) {
  h->eq[0] = low_shelf(h->eq_hz[0].value, h->fs, h->eq_gain[0].value);
  h->eq[1] = peak(h->eq_hz[1].value, h->fs, h->eq_gain[1].value);
  h->eq[2] = high_shelf(h->eq_hz[2].value, h->fs, h->eq_gain[2].value);
}

/* Voice [i]'s interval: its tables and filter, started clear. */
static void take_pitch(le_lx_harm* h, int i) {
  le_lx_harm_voice* const v = &h->voice[i];
  const le_lx_harm_voice_params* const p = &h->p.voice[i];
  v->scale = h->p.mode == LE_LX_HARM_SCALE;
  v->pitch = p->pitch;
  float hz;
  int32_t semitones;
  if (v->scale) {
    hz = kScaleIntervals[p->pitch].highpass_hz;
    semitones = kScaleIntervals[p->pitch].semitones;
    h->retune = 1;
  } else {
    hz = kAutoIntervals[p->pitch].highpass_hz;
    semitones = kAutoIntervals[p->pitch].semitones;
    h->chord = -1;
  }
  v->unison = semitones == 0;
  v->formant = (float)semitones * -0.00333300000f;
  v->highpass = highpass(hz, h->fs, 0.707106769f);
  memset(v->hp, 0, sizeof v->hp);
}

static void take_scale(le_lx_harm* h) {
  for (int i = 0; i < 12; i++) {
    h->in_scale[(h->p.key + i) % 12] = kScales[h->p.scale][i];
  }
  h->retune = 1;
}

static void take_gender(le_lx_harm* h, int i) {
  h->voice[i].gender = (0.5f - h->p.voice[i].gender) * 0.400000006f;
}

/* The voices' delays, in samples. With one past the lead's own lateness
 * the lead is on time and the voices count from it. */
static void take_delays(le_lx_harm* h) {
  int32_t late = 0;
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    const float ms = (float)(int32_t)h->p.voice[i].delay_ms;
    const int32_t n =
        (int32_t)((1.0f + ms * (h->fs * 0.00100000005f)) - (float)h->lead_delay);
    const int32_t most = h->line_len - 1;
    h->voice[i].delay = n < 1 ? 1 : n > most ? most : n;
    if (n > 1) late = 1;
  }
  h->lead_want = late ? 1 : h->lead_delay;
}

static void set_voice_gains(le_lx_harm* h) {
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    const float pan = h->pan[i].value, volume = h->volume[i].value;
    const float on = h->p.voice[i].on ? 1.0f : 0.0f;
    const float left = pan > 0.5f ? (0.5f - pan) + (0.5f - pan) + 1.0f : 1.0f;
    const float right = pan < 0.5f ? pan + pan : 1.0f;
    h->voice[i].gain_l = (volume * left) * on;
    h->voice[i].gain_r = (volume * right) * on;
  }
}

static void control_block(le_lx_harm* h) {
  for (int i = 0; i < 2; i++) glide_step(h, &h->gain[i]);
  int moved = 0;
  for (int i = 0; i < 3; i++) {
    moved |= glide_step(h, &h->eq_gain[i]);
    moved |= glide_step(h, &h->eq_hz[i]);
  }
  if (moved) design_eq(h);
  moved = 0;
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    moved |= glide_step(h, &h->volume[i]);
    moved |= glide_step(h, &h->pan[i]);
  }
  if (moved) set_voice_gains(h);
}

void le_lx_harm_set(le_lx_harm* h, const le_lx_harm_params* p) {
  const le_lx_harm_params was = h->p;
  h->p = *p;
  glide_to(&h->gain[0], p->lead);
  glide_to(&h->gain[1], p->harmony);
  const float gains[3] = {p->low, p->mid, p->high};
  const float hz[3] = {p->low_hz, p->mid_hz, p->high_hz};
  for (int i = 0; i < 3; i++) {
    glide_to(&h->eq_gain[i], gains[i]);
    glide_to(&h->eq_hz[i], hz[i]);
  }
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    const le_lx_harm_voice_params* const v = &p->voice[i];
    const le_lx_harm_voice_params* const old = &was.voice[i];
    if (p->mode != was.mode || p->scale != was.scale ||
        v->pitch != old->pitch || v->on != old->on) {
      take_pitch(h, i);
    }
    glide_to(&h->volume[i], v->volume);
    glide_to(&h->pan[i], v->pan);
    take_gender(h, i);
  }
  set_voice_gains(h);
  if (p->key != was.key || p->scale != was.scale) take_scale(h);
  take_delays(h);
}

static int32_t at_rate(const le_lx_harm* h, int32_t n) {
  return (int32_t)lroundf((float)n * h->ratio);
}

/* A smoothing coefficient given at 48 kHz. */
static float pole_at_rate(const le_lx_harm* h, float k) {
  return h->ratio == 1.0f ? k : le_lx_expf(le_lx_logf(k) / h->ratio);
}

int le_lx_harm_line_len(float fs) { return 2 * (int)fs; }

int le_lx_harm_latency(float fs) {
  return (int)(fs * 0.0170000009f) - 1;
}

void le_lx_harm_prepare(le_lx_harm* h, float fs, const le_lx_harm_params* p,
                        uint32_t seed) {
  memset(h, 0, sizeof *h);
  h->fs = fs;
  h->ratio = fs / 48000.0f;
  h->p = *p;
  seed %= 2147483647u;
  h->rng = seed == 0u ? 1u : seed;

  h->lag_step = 4 * (int32_t)lroundf(h->ratio);
  if (h->lag_step < 4) h->lag_step = 4;
  h->lag_min = 17 * h->lag_step;
  h->det_wait = 100 * h->lag_step - 1;
  h->det_len = h->lag_min + 1;
  h->lead_delay = (int32_t)(fs * 0.0170000009f);
  h->lead_len = h->lead_delay + 1;
  h->grain_delay = at_rate(h, 1161);
  h->det_delay = at_rate(h, 431);
  h->det_in_len = h->det_delay + 1;
  h->input_len = at_rate(h, 7500) + 1;
  h->delay_max = (float)(h->input_len - 2);
  h->line_len = le_lx_harm_line_len(fs);
  h->wander_max = 40.0f * (fs * 0.00100000005f);
  h->wander_len = (int32_t)h->wander_max + 2;
  h->wander_fade = at_rate(h, 6000);
  h->fade_step = 1.0f / (fs * 0.200000003f);
  h->period_min = 80.0f * h->ratio;
  h->lag_valid = 85.0f * h->ratio;
  h->attack = le_lx_expf(-230.258499f / fs);
  h->release = le_lx_expf(-46.0517006f / fs);
  h->spacing_keep = pole_at_rate(h, 0.99904263f);
  h->spacing_take = h->ratio == 1.0f ? 0.000957391574f : 1.0f - h->spacing_keep;
  h->block = at_rate(h, BLOCK_48K);
  h->glide_steps = (int32_t)lroundf((fs * 0.125f) / (float)h->block);
  h->glide_keep = le_lx_expf(-TWO_PI / (float)h->glide_steps);
  h->glide_take = 1.0f - h->glide_keep;

  h->lp20k = lowpass(20000.0f, fs, 0.707106769f);
  h->hp1500 = highpass(1500.0f, fs, 0.707106769f);
  h->hp150 = highpass(150.0f, fs, 0.707106769f);
  h->split_lp = lowpass(4284.0f, fs, 0.707106769f);
  h->split_hp = highpass(4284.0f, fs, 0.707106769f);
  one_pole_highpass(30.0f, fs, h->hp30);
  one_pole_highpass(100.0f, fs, h->hp100);
  const float wc = (6270.0f * TWO_PI) / fs;
  for (int i = 0; i < LE_LX_HARM_FIR_HALF; i++) {
    const float x = (float)i - 20.0f;
    h->taps[i] = x == 0.0f ? wc * 0.318309873f
                           : (le_lx_sinf(wc * x) * 0.318309873f) / x;
  }

  le_lx_harm_detector* const d = &h->det;
  d->pos = LE_LX_HARM_LAGS - 1;
  d->wait = h->det_wait;
  d->lag = h->delay_max + 1.0f;
  d->last[0] = d->last[1] = d->last[2] = d->median = 1.0f;
  d->tracked = d->period = 200.0f * h->ratio;
  d->note = h->note = 27; /* C4, until the first reading */
  d->tap.delay = h->det_delay;

  take_delays(h);
  h->lead_tap.delay = h->lead_want;
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    le_lx_harm_voice* const v = &h->voice[i];
    v->rate = v->spacing = -200.0f * h->ratio;
    v->tap.delay = v->delay;
    for (int k = 0; k < LE_LX_HARM_GRAINS; k++) v->grain[k].phase = 1.0f;
    take_pitch(h, i);
    take_gender(h, i);
    glide_at(&h->volume[i], p->voice[i].volume);
    glide_at(&h->pan[i], p->voice[i].pan);
  }
  set_voice_gains(h);
  take_scale(h);
  h->chord_rate = 1.0f;
  glide_at(&h->gain[0], p->lead);
  glide_at(&h->gain[1], p->harmony);
  glide_at(&h->eq_gain[0], p->low);
  glide_at(&h->eq_gain[1], p->mid);
  glide_at(&h->eq_gain[2], p->high);
  glide_at(&h->eq_hz[0], p->low_hz);
  glide_at(&h->eq_hz[1], p->mid_hz);
  glide_at(&h->eq_hz[2], p->high_hz);
  design_eq(h);
}

/* --- one sample -------------------------------------------------------- */

static float equalise(const le_lx_harm_section* k, le_lx_harm_mem* m,
                      float x) {
  float y = ahead(&k[0], &m[0]);
  float w = x - behind(&k[0], &m[0]);
  push(&m[0], w);
  for (int i = 1; i < 3; i++) {
    const float next = ahead(&k[i], &m[i]);
    w = ((y - m[i].w1 * k[i].a1) - m[i].w2 * k[i].a2) + w * k[i - 1].b0;
    push(&m[i], w);
    y = next;
  }
  return y + w * k[2].b0;
}

static void tick(le_lx_harm* h, int16_t* const line[LE_LX_HARM_VOICES], float* l,
                 float* r) {
  aim_voices(h);
  const float mono = (*l + *r) * 0.5f;
  h->lead[h->lead_head] = mono;
  h->lead_head = step_head(h->lead_head, h->lead_len);
  const float lead = read_tap(&h->lead_tap, h->lead_want, h->fade_step, h->lead,
                              h->lead_len, h->lead_head);
  h->input[h->input_head] = mono;

  /* The grains this sample starts use the last sample's period. */
  float every = 300.0f * h->ratio, periods = 2.0f;
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    schedule(h, &h->voice[i], h->p.voice[i].on, &every, &periods);
  }
  detect(h, mono);
  track(h);

  /* Above 4.3 kHz a voice is the input itself, below it the grains. */
  const float body = read_lerp(h->input, h->input_len, h->input_head,
                               (float)h->grain_delay);
  const float top = chain(&h->split_hp, h->top, 4, body);
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    le_lx_harm_voice* const v = &h->voice[i];
    /* Off, its gain is zero and its filters ring on their own output. */
    if (h->p.voice[i].on) v->sung = sing(h, v);
    const float y = v->unison ? body : v->sung;
    const float a = ahead(&v->highpass, &v->hp[0]);
    float w = y - behind(&v->highpass, &v->hp[0]);
    push(&v->hp[0], w);
    const float b = ahead(&v->highpass, &v->hp[1]);
    w = ((a - v->hp[1].w1 * v->highpass.a1) - v->hp[1].w2 * v->highpass.a2) +
        w * v->highpass.b0;
    push(&v->hp[1], w);
    const float low = chain_on(&h->split_lp, v->lp, 4, b, w, v->highpass.b0);
    v->sung = low;
    line[i][h->line_head] = to_q14(top + low);
  }
  h->line_head = step_head(h->line_head, h->line_len);
  if (h->line_filled < h->line_len) h->line_filled++;

  float side[2] = {0.0f, 0.0f};
  for (int i = 0; i < LE_LX_HARM_VOICES; i++) {
    le_lx_harm_voice* const v = &h->voice[i];
    const float at_l = read_tap_q14(&v->tap, v->delay, h->fade_step, line[i],
                                    h->line_len, h->line_head, h->line_filled);
    const float at_r = read_tap_q14(&v->tap, v->delay, h->fade_step, line[i],
                                    h->line_len, h->line_head, h->line_filled);
    side[0] = side[0] + v->gain_l * at_l;
    side[1] = side[1] + v->gain_r * at_r;
  }
  for (int i = 0; i < 2; i++) {
    side[i] = wander(h, &h->wander[i], equalise(h->eq, h->eq_mem[i], side[i]));
  }
  h->input_head = step_head(h->input_head, h->input_len);
  h->det.head = step_head(h->det.head, h->det_len);
  const float dry = lead * h->gain[0].value;
  *l = dry + h->gain[1].value * side[0];
  *r = dry + h->gain[1].value * side[1];
}

void le_lx_harm_process(le_lx_harm* h, int16_t* const line[LE_LX_HARM_VOICES],
                        float* l, float* r, int n) {
  for (int i = 0; i < n; i++) {
    if (h->tick == 0) control_block(h);
    h->tick = step_head(h->tick, h->block);
    tick(h, line, &l[i], &r[i]);
  }
}
