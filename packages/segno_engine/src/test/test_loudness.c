/*
 * test_loudness.c — one loudness for every recording (SEG-350): the meter and
 * the limiter of loudness.c.
 *
 * What comes out is judged by a meter and a peak reader of this file's own
 * (`listen`), which share nothing with loudness.c: the filters are the 48 kHz
 * table of ITU-R BS.1770-4 and the peaks are read at 8 points between two
 * samples. That meter is itself checked against the tone of EBU Tech 3341.
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "loudness.h"

static int g_failures = 0;
#define CHECK(c)                                                   \
  do {                                                             \
    if (!(c)) {                                                    \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); \
      ++g_failures;                                                \
    }                                                              \
  } while (0)
#define CHECK_NEAR(value, want, within)                                   \
  do {                                                                    \
    const double v_ = (value), w_ = (want);                               \
    if (!(fabs(v_ - w_) <= (within))) {                                   \
      fprintf(stderr, "FAIL %s:%d: %s is %.3f, not %.3f\n", __FILE__,     \
              __LINE__, #value, v_, w_);                                  \
      ++g_failures;                                                       \
    }                                                                     \
  } while (0)

#define PI 3.14159265358979323846
enum { SR = 48000 };

static double db(double gain) { return 20.0 * log10(gain); }
static double from_db(double level) { return pow(10.0, level / 20.0); }

/* ---- signals ---- */

/* Interleaved samples. */
typedef struct sound {
  float* x;
  int64_t frames;
  int channels, rate;
} sound;

static sound sound_new(double seconds, int channels, int rate) {
  sound s = {NULL, llround(seconds * rate), channels, rate};
  s.x = (float*)calloc((size_t)(s.frames * channels) + 1, sizeof(float));
  if (s.x == NULL) abort();
  return s;
}

static uint32_t g_seed = 1;
static double noise(void) {
  g_seed = g_seed * 1664525u + 1013904223u;
  return (int32_t)g_seed / 2147483648.0;
}

static void add_tone(sound* s, double hz, double level_db) {
  for (int64_t i = 0; i < s->frames; ++i) {
    const double x = from_db(level_db) * sin(2.0 * PI * hz * (double)i / s->rate);
    for (int c = 0; c < s->channels; ++c) s->x[i * s->channels + c] += (float)x;
  }
}

static void add_noise(sound* s, double level_db) {
  for (int64_t i = 0; i < s->frames * s->channels; ++i) {
    s->x[i] += (float)(from_db(level_db) * noise());
  }
}

/* Music like the takes it is for: loops with a decaying hit every half
 * second, quiet verses, a pause, and hits whose peaks go to about +4 dBFS. */
static sound mix_over_zero(double seconds, int channels, int rate) {
  sound s = sound_new(seconds, channels, rate);
  for (int64_t i = 0; i < s.frames; ++i) {
    const double t = (double)i / rate;
    const double beat = fmod(t, 0.5);
    const int bar = (int)(t / 2.0) % 8;
    const double verse = bar == 7 ? 0.0 : bar < 3 ? 0.15 : 1.0;
    const double hit =
        1.25 * exp(-beat * 18.0) * sin(2.0 * PI * 62.0 * beat) +
        0.5 * exp(-beat * 60.0) * noise();
    const double pad = 0.09 * sin(2.0 * PI * 220.0 * t) +
                       0.07 * sin(2.0 * PI * 331.0 * t);
    for (int c = 0; c < channels; ++c) {
      const double side = c == 0 ? 1.0 : 0.9;
      s.x[i * channels + c] = (float)(verse * (hit * side + pad));
    }
  }
  return s;
}

/* ---- a meter and a peak reader of the test's own ---- */

typedef struct heard {
  double lufs;
  double peak_db; /* the true peak */
} heard;

static double block_lufs(double power) { return -0.691 + 10.0 * log10(power); }

static heard listen(const sound* s) {
  heard h = {-INFINITY, -INFINITY};
  /* BS.1770-4, tables 1 and 2: 48 kHz. */
  static const double b1[3] = {1.53512485958697, -2.69169618940638,
                               1.19839281085285};
  static const double a1[2] = {-1.69065929318241, 0.73248077421585};
  static const double a2[2] = {-1.99004745483398, 0.99007225036621};
  if (s->rate == 48000) {
    const int64_t hop = s->rate / 10;
    const int64_t hops = s->frames / hop;
    double* energy = (double*)calloc((size_t)hops + 1, sizeof(double));
    for (int c = 0; c < s->channels; ++c) {
      double x1 = 0, x2 = 0, y1 = 0, y2 = 0, z1 = 0, z2 = 0;
      for (int64_t i = 0; i < hops * hop; ++i) {
        const double x = s->x[i * s->channels + c];
        const double y = b1[0] * x + b1[1] * x1 + b1[2] * x2 - a1[0] * y1 -
                         a1[1] * y2;
        const double z = y - 2.0 * y1 + y2 - a2[0] * z1 - a2[1] * z2;
        x2 = x1, x1 = x, y2 = y1, y1 = y, z2 = z1, z1 = z;
        energy[i / hop] += z * z * (s->channels == 1 ? 2.0 : 1.0);
      }
    }
    double gate = -70.0;
    for (int round = 0; round < 2; ++round) {
      double sum = 0.0;
      int64_t blocks = 0;
      for (int64_t b = 0; b + 4 <= hops; ++b) {
        const double power = (energy[b] + energy[b + 1] + energy[b + 2] +
                              energy[b + 3]) / (4.0 * (double)hop);
        if (power > 0.0 && block_lufs(power) > gate) sum += power, ++blocks;
      }
      if (blocks == 0) break;
      h.lufs = block_lufs(sum / (double)blocks);
      gate = h.lufs - 10.0;
    }
    free(energy);
  }
  /* A Hann-windowed sinc, 24 samples to either side, read at 8 points. It is
   * only worked out near the loud samples. */
  double top = 0.0;
  for (int64_t i = 0; i < s->frames * s->channels; ++i) {
    top = fmax(top, fabs(s->x[i]));
  }
  static double sinc[8][48];
  for (int p = 0; p < 8; ++p) {
    for (int k = 0; k < 48; ++k) {
      const double t = k - 23 - p / 8.0;
      sinc[p][k] = (fabs(t) < 1e-9 ? 1.0 : sin(PI * t) / (PI * t)) *
                   (0.5 + 0.5 * cos(PI * t / 25.0));
    }
  }
  double peak = top;
  for (int c = 0; c < s->channels; ++c) {
    for (int64_t i = 24; i + 25 < s->frames; ++i) {
      const float* x = s->x + (i - 23) * s->channels + c;
      if (fabs(x[23 * s->channels]) < 0.6 * top) continue;
      for (int p = 1; p < 8; ++p) {
        double y = 0.0;
        for (int k = 0; k < 48; ++k) y += sinc[p][k] * x[k * s->channels];
        peak = fmax(peak, fabs(y));
      }
    }
  }
  h.peak_db = db(peak);
  return h;
}

/* What loudness.c makes of a sound, pushed in pieces of `piece` frames. */
static sound copy_in(const sound* s, int32_t piece) {
  le_loud_meter* m = le_loud_meter_new(s->rate, s->channels);
  CHECK(m != NULL);
  for (int64_t at = 0; at < s->frames; at += piece) {
    const int64_t left = s->frames - at;
    le_loud_meter_push(m, s->x + at * s->channels,
                       (int32_t)(left < piece ? left : piece));
  }
  const double gain = le_loud_meter_gain(m);
  le_loud_meter_free(m);
  le_loud_limiter* l = le_loud_limiter_new(s->rate, s->channels, gain);
  CHECK(l != NULL);
  sound copy = sound_new((double)s->frames / s->rate, s->channels, s->rate);
  float* out = (float*)malloc((size_t)(piece * s->channels) * sizeof(float));
  int64_t got = 0;
  for (int64_t at = 0; got < s->frames; at += piece) {
    float in[2 * 4096] = {0};
    const int64_t left = s->frames - at;
    const int64_t n = left < 0 ? 0 : left < piece ? left : piece;
    memcpy(in, s->x + (n > 0 ? at : 0) * s->channels,
           (size_t)(n * s->channels) * sizeof(float));
    int64_t ready = le_loud_limiter_push(l, n > 0 ? in : NULL, piece, out);
    if (ready > s->frames - got) ready = s->frames - got;
    memcpy(copy.x + got * s->channels, out,
           (size_t)(ready * s->channels) * sizeof(float));
    got += ready;
  }
  free(out);
  le_loud_limiter_free(l);
  return copy;
}
static sound copy_of(const sound* s) { return copy_in(s, 4096); }

/* ---- the loudness ---- */

/* The copy of a sound is at -12 LUFS with no peak over -1 dBTP. */
static void check_copy(const char* name, sound s, double within) {
  sound copy = copy_of(&s);
  const heard before = listen(&s), after = listen(&copy);
  printf("  %-14s %6.2f LUFS %6.2f dBTP  ->  %6.2f LUFS %6.2f dBTP\n", name,
         before.lufs, before.peak_db, after.lufs, after.peak_db);
  CHECK_NEAR(after.lufs, -12.0, within);
  CHECK(after.peak_db <= -1.0);
  free(s.x);
  free(copy.x);
}

static void test_reaches_the_loudness(void) {
  /* EBU Tech 3341, case 1: a stereo 1 kHz tone at -23 dBFS is -23 LUFS. */
  sound tone = sound_new(20.0, 2, SR);
  add_tone(&tone, 1000.0, -23.0);
  CHECK_NEAR(listen(&tone).lufs, -23.0, 0.1);
  check_copy("tone", tone, 0.1);

  sound hiss = sound_new(20.0, 2, SR);
  add_noise(&hiss, 0.0);
  const double level = -23.0 - listen(&hiss).lufs;
  for (int64_t i = 0; i < hiss.frames * 2; ++i) {
    hiss.x[i] *= (float)from_db(level);
  }
  CHECK_NEAR(listen(&hiss).lufs, -23.0, 0.01);
  check_copy("noise", hiss, 0.1);

  sound mix = mix_over_zero(48.0, 2, SR);
  CHECK(listen(&mix).peak_db > 3.0);
  check_copy("mix", mix, 0.2);

  /* So dense and loud that the limiter is what sets the level. */
  sound loud = sound_new(20.0, 2, SR);
  add_noise(&loud, 6.0);
  add_tone(&loud, 80.0, 6.0);
  CHECK(listen(&loud).lufs > 0.0);
  check_copy("too loud", loud, 0.2);

  /* Hits so far over the rest that they are limited all the time. */
  sound hits = sound_new(30.0, 2, SR);
  add_noise(&hits, -24.0);
  for (int64_t i = 0; i < hits.frames; ++i) {
    const double t = fmod((double)i / SR, 0.25);
    const float x = (float)(exp(-t * 300.0) * sin(2.0 * PI * 180.0 * t));
    hits.x[2 * i] += x, hits.x[2 * i + 1] += x;
  }
  check_copy("hits", hits, 0.5);
}

/* At other rates the test has no meter of its own; the module's must hear the
 * tone the same. */
static void test_other_rates(void) {
  static const int rates[] = {44100, 88200, 96000};
  for (int r = 0; r < 3; ++r) {
    sound tone = sound_new(5.0, 2, rates[r]);
    add_tone(&tone, 1000.0, -23.0);
    le_loud_meter* m = le_loud_meter_new(rates[r], 2);
    le_loud_meter_push(m, tone.x, (int32_t)tone.frames);
    CHECK_NEAR(db(le_loud_meter_gain(m)), 11.0, 0.1);
    CHECK_NEAR(le_loud_meter_result(m, 0), -23.0, 0.1);
    le_loud_meter_free(m);
    free(tone.x);
  }
  CHECK(le_loud_meter_new(48000, 3) == NULL);
  CHECK(le_loud_limiter_new(4000, 2, 1.0) == NULL);
}

static void test_mono_and_one_side(void) {
  /* One channel plays from both speakers: the tone is -23 LUFS there too. */
  sound mono = sound_new(10.0, 1, SR);
  add_tone(&mono, 1000.0, -23.0);
  sound copy = copy_of(&mono);
  CHECK_NEAR(listen(&copy).lufs, -12.0, 0.1);
  CHECK_NEAR(listen(&copy).peak_db, -12.0, 0.1);
  free(copy.x);
  free(mono.x);

  sound left = sound_new(10.0, 2, SR);
  add_tone(&left, 1000.0, -23.0);
  for (int64_t i = 0; i < left.frames; ++i) left.x[2 * i + 1] = 0.0f;
  copy = copy_of(&left);
  CHECK_NEAR(listen(&copy).lufs, -12.0, 0.1);
  double right = 0.0;
  for (int64_t i = 0; i < copy.frames; ++i) {
    right = fmax(right, fabs(copy.x[2 * i + 1]));
  }
  CHECK(right == 0.0);
  free(copy.x);
  free(left.x);
}

/* ---- the limiter ---- */

/* The gain between a copy and its recording never jumps, a peak keeps its
 * shape, and before and after the peak the gain is the same. */
static void test_gain_moves_smoothly(void) {
  sound s = sound_new(12.0, 2, SR);
  add_tone(&s, 300.0, -14.0);
  for (int c = 0; c < 2; ++c) { /* one loud cycle, at 6 s and at the start */
    for (int64_t i = 0; i < SR / 300; ++i) {
      s.x[2 * (6 * SR + i) + c] *= 8.0f;
      s.x[2 * i + c] *= 8.0f;
    }
  }
  sound copy = copy_of(&s);
  CHECK(listen(&copy).peak_db <= -1.0);
  double last = 0.0, lowest = 1e9, step = 0.0;
  int64_t last_at = 0;
  for (int64_t i = 0; i < s.frames; ++i) {
    if (fabs(s.x[2 * i]) < 0.02) continue;
    const double gain = copy.x[2 * i] / s.x[2 * i];
    if (last > 0.0) {
      step = fmax(step, fabs(gain - last) / (double)(i - last_at));
    }
    last = gain, last_at = i;
    lowest = fmin(lowest, gain);
  }
  const double rest = copy.x[2 * (3 * SR + 40)] / s.x[2 * (3 * SR + 40)];
  CHECK(lowest < 0.7 * rest); /* it had something to do */
  /* The whole way down takes the 144 frames of the lookahead. */
  CHECK(step <= 1.02 * (rest - lowest) / 144.0 + 1e-5);
  CHECK_NEAR(copy.x[2 * (6 * SR - 200)] / s.x[2 * (6 * SR - 200)], rest, 1e-4);
  CHECK_NEAR(copy.x[2 * (7 * SR + 40)] / s.x[2 * (7 * SR + 40)], rest, 1e-4);
  /* A clipped tip would be flat: a run of samples at one level. */
  int flat = 0, longest = 0;
  for (int64_t i = 6 * SR; i < 6 * SR + SR / 300; ++i) {
    const double at = fabs(copy.x[2 * i]), next = fabs(copy.x[2 * i + 2]);
    flat = at > 0.7 && fabs(at - next) < 1e-5 ? flat + 1 : 0;
    longest = flat > longest ? flat : longest;
  }
  CHECK(longest <= 2);
  free(copy.x);
  free(s.x);
}

/* However far a single peak is over the rest, it is brought to the ceiling and
 * no closer: the gain waits for it at the bottom. */
static void test_one_high_peak(void) {
  sound s = sound_new(1.0, 2, SR);
  s.x[2 * 20000] = 30.0f;
  le_loud_limiter* l = le_loud_limiter_new(SR, 2, 1.0);
  float* out = (float*)calloc((size_t)s.frames * 2, sizeof(float));
  const int32_t frames = le_loud_limiter_push(l, s.x, SR, out);
  double top = 0.0;
  for (int32_t i = 0; i < 2 * frames; ++i) top = fmax(top, fabs(out[i]));
  CHECK_NEAR(db(top), LE_LOUD_CEILING_DB, 0.001);
  le_loud_limiter_free(l);
  free(out);
  free(s.x);
}

/* A peak that lies between two samples, which both stay low. */
static void test_peak_between_samples(void) {
  sound s = sound_new(10.0, 2, SR);
  for (int64_t i = 0; i < s.frames; ++i) {
    const float x = (float)(1.4 * sin(PI / 2.0 * (double)i + PI / 4.0));
    s.x[2 * i] = s.x[2 * i + 1] = x; /* 0.99 at each sample, 1.4 between */
  }
  sound copy = copy_of(&s);
  CHECK(listen(&copy).peak_db <= -1.0);
  free(copy.x);
  /* The same where nothing but the peaks asks for less gain. */
  le_loud_limiter* l = le_loud_limiter_new(SR, 2, 1.0);
  float* out = (float*)calloc((size_t)s.frames * 2, sizeof(float));
  sound limited = {out, le_loud_limiter_push(l, s.x, SR, out), 2, SR};
  CHECK_NEAR(listen(&limited).peak_db, LE_LOUD_CEILING_DB, 0.15);
  le_loud_limiter_free(l);
  free(out);
  free(s.x);
}

/* The frames come in pieces of any size, and the result is the same. */
static void test_pieces_do_not_matter(void) {
  sound s = mix_over_zero(10.0, 2, SR);
  sound whole = copy_of(&s);
  sound pieces = copy_in(&s, 777);
  CHECK(memcmp(whole.x, pieces.x, (size_t)s.frames * 2 * sizeof(float)) == 0);
  free(whole.x);
  free(pieces.x);
  free(s.x);
}

/* ---- recordings with little in them, or damage ---- */

static void test_quiet_recordings(void) {
  /* Noise far down is raised by 20 dB and no more. */
  sound s = sound_new(5.0, 2, SR);
  add_noise(&s, -50.0);
  sound copy = copy_of(&s);
  CHECK_NEAR(copy.x[SR] / s.x[SR], 10.0, 0.01);
  free(copy.x);
  free(s.x);

  /* Under the absolute gate it counts as silence, and keeps its level. */
  s = sound_new(2.0, 2, SR);
  add_noise(&s, -80.0);
  copy = copy_of(&s);
  CHECK_NEAR(copy.x[SR] / s.x[SR], 1.0, 0.001);
  free(copy.x);
  free(s.x);

  /* Silence stays silence. */
  s = sound_new(2.0, 2, SR);
  copy = copy_of(&s);
  CHECK(listen(&copy).peak_db == -INFINITY);
  free(copy.x);
  free(s.x);

  /* Under 0.4 s there is no loudness to measure: the level stays, the peaks
   * are still held. */
  s = sound_new(0.3, 2, SR);
  add_tone(&s, 1000.0, -30.0);
  copy = copy_of(&s);
  CHECK_NEAR(listen(&copy).peak_db, -30.0, 0.1);
  free(copy.x);
  add_tone(&s, 1000.0, 6.0);
  copy = copy_of(&s);
  CHECK(listen(&copy).peak_db <= -1.0);
  free(copy.x);
  free(s.x);

  /* No frames at all. */
  le_loud_meter* m = le_loud_meter_new(SR, 2);
  CHECK(le_loud_meter_gain(m) == 1.0);
  le_loud_meter_free(m);
}

/* Samples that are no number, or far past any level, become silence, and the
 * rest is as if they had been silent. */
static void test_damaged_samples(void) {
  sound s = mix_over_zero(10.0, 2, SR);
  static const int64_t at[] = {0, 9000, 9001, 100000, 959999};
  const float bad[] = {NAN, INFINITY, -INFINITY, 1e30f, -NAN};
  for (int i = 0; i < 5; ++i) s.x[at[i]] = 0.0f;
  sound clean = copy_of(&s);
  for (int i = 0; i < 5; ++i) s.x[at[i]] = bad[i];
  sound copy = copy_of(&s);
  CHECK(memcmp(clean.x, copy.x, (size_t)s.frames * 2 * sizeof(float)) == 0);
  CHECK_NEAR(listen(&copy).lufs, -12.0, 0.5);
  free(clean.x);
  free(copy.x);
  free(s.x);
}

int main(void) {
  test_reaches_the_loudness();
  test_other_rates();
  test_mono_and_one_side();
  test_gain_moves_smoothly();
  test_one_high_peak();
  test_peak_between_samples();
  test_pieces_do_not_matter();
  test_quiet_recordings();
  test_damaged_samples();
  printf(g_failures ? "%d FAILED\n" : "all passed\n", g_failures);
  return g_failures ? 1 : 0;
}
