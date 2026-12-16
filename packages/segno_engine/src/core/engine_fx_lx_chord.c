/* The chord the Harmonizer's Auto mode sings on: see engine_fx_lx_chord.h. */
#include "engine_fx_lx_chord.h"

#include <limits.h>
#include <math.h>
#include <stddef.h>
#include <string.h>

/* GCC ignores this one; the builds pass it -ffp-contract=off. */
#pragma STDC FP_CONTRACT OFF

enum {
  LE_LX_CHORD_NONE,
  LE_LX_CHORD_NOTE,
  LE_LX_CHORD_FIFTH,
  LE_LX_CHORD_MAJ3,
  LE_LX_CHORD_MIN3,
  LE_LX_CHORD_MAJ,
  LE_LX_CHORD_MIN,
  LE_LX_CHORD_SUS,
  LE_LX_CHORD_MIN7,
  LE_LX_CHORD_DOM7,
  LE_LX_CHORD_MAJ7
};

/* Pitch class sets that have a name, as bits above their lowest note. */
static const struct {
  uint16_t notes;
  uint8_t type, root;
} kChordShapes[] = {
    {0x001, LE_LX_CHORD_NOTE, 0},  {0x021, LE_LX_CHORD_FIFTH, 5},
    {0x081, LE_LX_CHORD_FIFTH, 0}, {0x011, LE_LX_CHORD_MAJ3, 0},
    {0x101, LE_LX_CHORD_MAJ3, 8},  {0x009, LE_LX_CHORD_MIN3, 0},
    {0x201, LE_LX_CHORD_MIN3, 9},  {0x091, LE_LX_CHORD_MAJ, 0},
    {0x109, LE_LX_CHORD_MAJ, 8},   {0x221, LE_LX_CHORD_MAJ, 5},
    {0x089, LE_LX_CHORD_MIN, 0},   {0x121, LE_LX_CHORD_MIN, 5},
    {0x211, LE_LX_CHORD_MIN, 9},   {0x0a1, LE_LX_CHORD_SUS, 0},
    {0x085, LE_LX_CHORD_SUS, 7},   {0x421, LE_LX_CHORD_SUS, 5}, /* audio only */
    {0x489, LE_LX_CHORD_MIN7, 0},  {0x225, LE_LX_CHORD_MIN7, 2},
    {0x129, LE_LX_CHORD_MIN7, 5},  {0x291, LE_LX_CHORD_MIN7, 9},
    {0x491, LE_LX_CHORD_DOM7, 0},  {0x245, LE_LX_CHORD_DOM7, 2},
    {0x229, LE_LX_CHORD_DOM7, 5},  {0x149, LE_LX_CHORD_DOM7, 8},
    {0x891, LE_LX_CHORD_MAJ7, 0},  {0x123, LE_LX_CHORD_MAJ7, 1},
    {0x231, LE_LX_CHORD_MAJ7, 5},  {0x189, LE_LX_CHORD_MAJ7, 8},
};

/* How much a chord says, by type. A new name on the same root has to say
 * something else. */
static const int8_t kChordRank[11] = {0, 0, 0, 1, 2, 1, 2, 3, 4, 5, -1};

static int chord_shape(const bool used[12], int* root) {
  int low = 0, shape = 0;
  *root = 0;
  while (low < 12 && !used[low]) low++;
  for (int i = low; i < 12; i++) shape |= used[i] << (i - low);
  for (size_t i = 0; i < sizeof kChordShapes / sizeof *kChordShapes; i++)
    if (kChordShapes[i].notes == shape) {
      *root = (low + kChordShapes[i].root) % 12;
      return kChordShapes[i].type;
    }
  return LE_LX_CHORD_NONE;
}

static uint32_t chord_word(int type, int root, bool minor) {
  switch (type) {
    case LE_LX_CHORD_MAJ3:
    case LE_LX_CHORD_MAJ:
    case LE_LX_CHORD_DOM7:
    case LE_LX_CHORD_MAJ7:
      return root * 3;
    case LE_LX_CHORD_MIN3:
    case LE_LX_CHORD_MIN:
    case LE_LX_CHORD_MIN7:
      return root * 3 + 1;
    case LE_LX_CHORD_SUS:
      return root * 3 + 2;
    /* No third in the chord: [minor] says which was heard last. */
    default:
      return root * 3 + minor;
  }
}

/* A pitch class fades by 1 % with every update after it is let go, and is gone
 * after this many. */
enum { LE_LX_CHORD_FADED = 8690 };

/* How much two pitch classes clash, by distance in semitones. The sums are in
 * float, as the choice depends on how they round when two are equal. */
static const float kClash[7] = {0, 5, 4, 1.5f, 1.5f, 0.1f, 8};

static int midi_chord_apart(int a, int b) {
  const int d = a > b ? a - b : b - a;
  return d > 6 ? 12 - d : d;
}

/* The notes of [held], five or six pitch classes, without the ones that clash
 * most: three are left. Of two that clash the same the lower one goes first. */
static unsigned midi_chord_best(unsigned held, uint64_t doubled) {
  float clash[6] = {0};
  int pcs[6], n = 0;
  for (unsigned s = held; s != 0; s &= s - 1) pcs[n++] = __builtin_ctz(s);
  for (int i = 0; i < n; i++)
    for (int k = 0; k < n; k++)
      clash[i] += (float)(doubled >> 4 * pcs[k] & 15) *
                  kClash[midi_chord_apart(pcs[i], pcs[k])];
  for (int left = n; left > 3; left--) {
    int worst = -1;
    for (int i = 0; i < n; i++)
      if ((held >> pcs[i] & 1) && (worst < 0 || clash[i] > clash[worst]))
        worst = i;
    held &= ~(1u << pcs[worst]);
  }
  return held;
}

static inline void midi_chord_sort(unsigned* a, unsigned* b) {
  const unsigned low = *a < *b ? *a : *b, high = *a < *b ? *b : *a;
  *a = low;
  *b = high;
}

/* The same from the sums kept in tenths. They rank the notes as the float ones
 * do, for any number of notes, unless the last one kept and the first one gone
 * clash the same. */
static inline unsigned midi_chord_best_kept(const le_lx_midi_notes* c) {
  const uint64_t clash[3] = {c->clash[0], c->clash[1], c->clash[2]};
  unsigned s = c->held, v[6];
  for (int i = 0; i < 6; i++) {
    const int pc = __builtin_ctz(s | 1u << 11);
    v[i] = (unsigned)(clash[pc >> 2] >> 16 * (pc & 3)) & 0xFFFFu;
    if (i == 5 && s == 0) v[i] = 0xFFFFu;
    s &= s - 1;
  }
  /* Sort each half; then the three lowest are the lower of each pair, one half
   * read backwards. */
  midi_chord_sort(&v[0], &v[1]);
  midi_chord_sort(&v[1], &v[2]);
  midi_chord_sort(&v[0], &v[1]);
  midi_chord_sort(&v[3], &v[4]);
  midi_chord_sort(&v[4], &v[5]);
  midi_chord_sort(&v[3], &v[4]);
  midi_chord_sort(&v[0], &v[5]);
  midi_chord_sort(&v[1], &v[4]);
  midi_chord_sort(&v[2], &v[3]);
  unsigned last = v[0] > v[1] ? v[0] : v[1], gone = v[3] < v[4] ? v[3] : v[4];
  last = last > v[2] ? last : v[2];
  gone = gone < v[5] ? gone : v[5];
  if (last >> 4 == gone >> 4) return midi_chord_best(c->held, c->doubled);
  return 1u << (15 - (v[0] & 15)) | 1u << (15 - (v[1] & 15)) |
         1u << (15 - (v[2] & 15));
}

void le_lx_midi_chord_init(le_lx_midi_chord* c) {
  memset(c, 0, sizeof *c);
  c->now.at = LE_LX_CHORD_FADED;
  const uint64_t once = 0x111111111111u;
  for (int i = 0; i < 12; i++) {
    c->now.clash[i >> 2] |= (uint64_t)(15 - i) << 16 * (i & 3);
    for (int k = 0; k < 12; k++) {
      const int tenths = (int)(kClash[midi_chord_apart(i, k)] * 10 + 0.5f);
      c->from[i][k >> 2] |= (uint64_t)(16 * tenths) << 16 * (k & 3);
    }
  }
  for (int i = 0; i < 128; i++) c->pitch[i] = (uint8_t)((i + 3) % 12);
  for (int set = 1; set < 4096; set++) {
    bool used[12];
    for (int i = 0; i < 12; i++) used[i] = set >> i & 1;
    int root, type = chord_shape(used, &root);
    if (type == LE_LX_CHORD_SUS) type = LE_LX_CHORD_NONE, root = 0;
    c->shapes[set] = (uint8_t)(type | root << 4);
    const int n = __builtin_popcount((unsigned)set);
    c->best[set] =
        (uint16_t)(n > 4 && n < 7 ? midi_chord_best((unsigned)set, once)
                                  : (unsigned)set);
    for (int i = 0; i < 12; i++) {
      const int major = 1 << i | 1 << (i + 4) % 12 | 1 << (i + 7) % 12,
                minor = 1 << i | 1 << (i + 3) % 12 | 1 << (i + 7) % 12;
      if ((set & major) == major || (set & minor) == minor)
        c->triads[set] |= (uint16_t)(1 << i);
    }
  }
}

static inline void midi_chord_hold(le_lx_midi_notes* c,
                                   const le_lx_midi_chord* t, int note,
                                   int on) {
  const int pc = t->pitch[note], step = on ? 1 : -1;
  const uint64_t *from = t->from[pc], all = on ? 0 : ~(uint64_t)0;
  /* [all] makes these subtract. */
  c->clash[0] += (from[0] ^ all) - all;
  c->clash[1] += (from[1] ^ all) - all;
  c->clash[2] += (from[2] ^ all) - all;
  c->doubled += (((uint64_t)1 << 4 * pc) ^ all) - all;
  const int now = (int)(c->doubled >> 4 * pc & 15);
  c->count += now == on ? step : 0;
  c->more += now == on + 1 ? step : 0;
  c->held = (c->held & ~(1u << pc)) | (uint32_t)(now != 0) << pc;
  c->settled = false;
}

static uint64_t midi_chord_age(const le_lx_midi_notes* c,
                               const uint64_t left[12], int pc) {
  if (c->held >> pc & 1) return 0;
  const uint64_t age = c->at - left[pc];
  return age < LE_LX_CHORD_FADED ? age : LE_LX_CHORD_FADED;
}

/* A chord with no third takes the one heard last, the major one if neither was.
 */
static bool midi_chord_minor(const le_lx_midi_notes* c, const uint64_t left[12],
                             int root) {
  return midi_chord_age(c, left, (root + 3) % 12) <
         midi_chord_age(c, left, (root + 4) % 12);
}

static inline void midi_chord_update(le_lx_midi_notes* c, le_lx_midi_chord* t) {
  if (c->settled) {
    c->at++;
    return;
  }
  const unsigned held = c->held;
  const int n = c->count;
  if (n > 6) {
    c->type = LE_LX_CHORD_NONE;
    c->root = 0;
    return;
  }
  /* Three of five or six notes have a name only when they are a major or minor
   * chord. */
  const unsigned used = n <= 4 || c->more == 0 ? t->best[held]
                        : t->triads[held] == 0 ? 0
                                               : midi_chord_best_kept(c);
  const int type = t->shapes[used] & 15, root = t->shapes[used] >> 4;
  for (unsigned s = c->heldBefore & ~held; s != 0; s &= s - 1)
    t->left[__builtin_ctz(s)] = c->at;
  c->heldBefore = held;
  c->at++;

  const bool sameRoot = root == c->root,
             richer = kChordRank[type] != kChordRank[c->type] &&
                      kChordRank[type] > 0;
  if (sameRoot && n >= 3) {
    const bool named = type != c->type && richer;
    c->settled =
        !named && (c->accepted == held ||
                   (type == LE_LX_CHORD_NONE && c->type != LE_LX_CHORD_NONE));
    if (type == LE_LX_CHORD_NONE && c->type != LE_LX_CHORD_NONE) return;
    if (named) {
      c->type = type;
      c->word = chord_word(type, root, midi_chord_minor(c, t->left, root));
    }
    c->accepted = held;
    return;
  }
  /* Letting go of a note does not name a new chord. */
  const bool added = (used & ~c->accepted) != 0;
  c->settled = !added || type == LE_LX_CHORD_NONE ||
               (sameRoot && (type == c->type || !richer));
  if (c->settled) return;
  c->type = type;
  c->root = root;
  c->word = chord_word(type, root, midi_chord_minor(c, t->left, root));
  c->accepted = sameRoot ? held : used;
}

/* Takes [count] messages (LE_LX_CHORD_MSG_*) in order. */
void le_lx_midi_chord_run(le_lx_midi_chord* c, const uint16_t* msgs,
                          int count) {
  le_lx_midi_notes now = c->now;
  for (int i = 0; i < count; i++) {
    if (msgs[i] & LE_LX_CHORD_MSG_HOLD)
      midi_chord_hold(&now, c, msgs[i] & 127,
                      (msgs[i] & LE_LX_CHORD_MSG_ON) != 0);
    if (msgs[i] & LE_LX_CHORD_MSG_NAME) midi_chord_update(&now, c);
  }
  c->now = now;
  c->word = now.word;
}

void le_lx_chord_tables_init(le_lx_chord_tables* t) {
  const double k2Pi = 6.283185307179586;
  for (int i = 0; i < LE_LX_CD_LONG; i++)
    t->longWindow[i] =
        (float)((0.5 - 0.5 * cos(k2Pi * i / LE_LX_CD_LONG)) * 0.7071f / 32);
  for (int i = 0; i < LE_LX_CD_SHORT; i++)
    t->shortWindow[i] =
        (float)((0.5 - 0.5 * cos(k2Pi * i / LE_LX_CD_SHORT)) * 0.7071f / 16);
  for (int s = 0; s < 12; s++) {
    double a = -6.28318548f / (float)(2 << s);
    t->longTurn[s][0] = (float)sin(a);
    t->longTurn[s][1] = (float)cos(a);
    if (s < 10) {
      t->shortTurn[s][0] = (float)sin(a);
      t->shortTurn[s][1] = (float)cos(a);
    }
  }
}

void le_lx_chord_init(le_lx_chord_detector* d) {
  memset(d, 0, sizeof *d);
  d->noise = 0.002f;
  d->period = -1;
  d->loudBefore = 0.03f;
  d->highest = 2000;
  d->nextId = 1;
  d->softAge = d->cooldown = d->risingId = -1;
  d->ceiling = 2000;
  d->loudest = 1;
  for (int i = 0; i < LE_LX_CD_CEILINGS; i++) d->ceilings[i] = 2000;
}

static void cd_fft(float (*z)[2], int n, const float (*turn)[2]) {
  for (int i = 0, j = 0; i < n; i++) {
    if (j > i) {
      float re = z[i][0], im = z[i][1];
      z[i][0] = z[j][0];
      z[i][1] = z[j][1];
      z[j][0] = re;
      z[j][1] = im;
    }
    int bit = n >> 1;
    while (bit >= 1 && j >= bit) {
      j -= bit;
      bit >>= 1;
    }
    j += bit;
  }
  for (int half = 1, s = 0; half < n; half *= 2, s++) {
    float wr = 1, wi = 0, sn = turn[s][0], cs = turn[s][1];
    for (int k = 0; k < half; k++) {
      for (int i = k; i < n; i += 2 * half) {
        float *a = z[i], *b = z[i + half], ar = a[0], ai = a[1], br = b[0],
              bi = b[1];
        float turned = br * wi + bi * wr;
        a[0] = ar + br * wr - bi * wi;
        a[1] = ai + turned;
        b[0] = ar + bi * wi - br * wr;
        b[1] = ai - turned;
      }
      float next = sn * wr + wi * cs;
      wr = -(wi * sn) + cs * wr;
      wi = next;
    }
  }
}

/* Level on a scale where 0 is -60 dB and 1 is full scale. */
static float cd_db(float level) {
  float v = (60 + 20 * log10f(level)) * 0.0166666675f;
  return v < 0 ? 0 : v;
}

static void cd_input(le_lx_chord_detector* d, const float* x) {
  const float kHigh = 0.0032676938f, kLow = 0.469018549f;
  float gate = d->heldCount >= 2 ? 0.1f : 0.3f;
  for (int i = 0; i < LE_LX_CD_BLOCK; i++) {
    float y = x[i] * 4.96592379f;
    d->high1 += (y - d->high1) * kHigh;
    y -= d->high1;
    d->high2 += (y - d->high2) * kHigh;
    y -= d->high2;

    float size = fabsf(y);
    if (d->noise < gate * size) d->noise = gate * size;
    if (d->noise > 0.002f) d->noise += (0.002f - d->noise) * 0.0005f;
    d->quiet = size < d->noise ? d->quiet + (d->quiet < INT_MAX) : 0;

    d->at = d->at < 1 ? LE_LX_CD_RECENT - 1 : d->at - 1;
    d->recent[d->at] = y;
    d->four[i & 3] = y;
    if ((i & 3) == 3) {
      float mean = (d->four[0] + d->four[2]) + (d->four[1] + d->four[3]);
      mean = fabsf(mean) < 1e-8f ? 0 : mean * 0.25f;
      float low = d->low1 + (mean - d->low1) * kLow;
      float out = d->low2 + (low - d->low2) * kLow;
      d->low1 = fabsf(low) < 1e-8f ? 0 : low;
      d->low2 = fabsf(out) < 1e-8f ? 0 : out;
      d->atLow = d->atLow < 1 ? LE_LX_CD_RECENT_LOW - 1 : d->atLow - 1;
      d->recentLow[d->atLow] = d->low2;
    }

    float step = fabsf(x[i]) - d->follow, was = d->follow;
    d->follow += step * (step >= 0 ? 0.00415802002f : 0.000260353088f);
    d->rises[d->riseAt] = d->follow - was;
    float added = d->rises[d->riseAt];
    d->riseAt = (d->riseAt + 1) % LE_LX_CD_HOP;
    d->rise += added - d->rises[d->riseAt];

    d->signal[d->signalAt] = x[i];
    d->signalAt = (d->signalAt + 1) % LE_LX_CD_LONG;
  }
}

static void cd_drop(le_lx_chord_detector* d, int i) {
  d->heldCount--;
  memmove(&d->held[i], &d->held[i + 1], (d->heldCount - i) * sizeof d->held[0]);
}

static void cd_short_spectrum(le_lx_chord_detector* d,
                              const le_lx_chord_tables* t, float (*z)[2]) {
  for (int i = 0; i < LE_LX_CD_SHORT; i++) {
    z[i][0] = t->shortWindow[i] *
              d->signal[(d->signalAt + LE_LX_CD_LONG - LE_LX_CD_SHORT + i) %
                        LE_LX_CD_LONG];
    z[i][1] = 0;
  }
  cd_fft(z, LE_LX_CD_SHORT, t->shortTurn);
  float size[LE_LX_CD_SHORT_BINS], sum[4] = {0};
  for (int i = 0; i < LE_LX_CD_SHORT_BINS; i++) {
    const float* v = z[i + LE_LX_CD_SHORT_BIN];
    size[i] = (float)sqrt((double)v[0] * v[0] + (double)v[1] * v[1]);
    d->shortDb[i] = cd_db(size[i]);
  }
  for (int i = 8; i < 100; i++) sum[i & 3] += size[i];
  float band = 4.96592379f * 0.215053767f *
               ((sum[0] + sum[2]) + (sum[1] + sum[3]) + size[100]);
  d->bandRise = band - d->band;
  d->band = band;
}

/* How alike the signal is to itself `lag` samples earlier, 1 for a perfect
 * repeat, at 12 kHz. */
static float cd_match(const le_lx_chord_detector* d, int lag) {
  int step = lag > 99   ? 12
             : lag > 75 ? 9
             : lag > 49 ? 6
             : lag > 24 ? 3
             : lag > 15 ? 2
                        : 1;
  float off = 0, all = 0, above = 0, below = 0;
  for (int i = 0; i < lag; i += step) {
    float a = d->recentLow[(d->atLow + i) % LE_LX_CD_RECENT_LOW],
          b = d->recentLow[(d->atLow + i + lag) % LE_LX_CD_RECENT_LOW];
    off += fabsf(a - b);
    all += fabsf(a);
    if (a > 0)
      above += fabsf(a);
    else
      below += fabsf(a);
  }
  /* Less sure when the signal leans to one side. */
  float even = above > 0 && below > 0
                   ? (below < above ? below / above : above / below) + 0.1f
                   : 0.1f;
  if (even > 1) even = 1;
  float ratio = off / all;
  return even * even * (1 - ratio * ratio);
}

typedef struct {
  float mean, sum, peak;
} cd_lag;

static cd_lag cd_fine_match(const le_lx_chord_detector* d, int lag) {
  float off[4] = {0}, all[4] = {0}, peak = 0;
  int i = 0;
  for (; i < (lag & ~3); i++) {
    float a = d->recent[(d->at + i) % LE_LX_CD_RECENT],
          b = d->recent[(d->at + i + lag) % LE_LX_CD_RECENT];
    off[i & 3] += fabsf(a - b);
    all[i & 3] += fabsf(a);
    if (peak < fabsf(a)) peak = fabsf(a);
  }
  float offs = (off[0] + off[2]) + (off[1] + off[3]),
        sum = (all[0] + all[2]) + (all[1] + all[3]);
  for (; i < lag; i++) {
    float a = d->recent[(d->at + i) % LE_LX_CD_RECENT],
          b = d->recent[(d->at + i + lag) % LE_LX_CD_RECENT];
    offs += fabsf(a - b);
    sum += fabsf(a);
    if (peak < fabsf(a)) peak = fabsf(a);
  }
  return (cd_lag){offs / (float)lag, sum, peak};
}

/* Sum of the peaks of every half cycle in one period over the tallest: large
 * when the period holds several cycles. */
static float cd_cycles(const le_lx_chord_detector* d, int period) {
  bool positive = d->recent[d->at] > 0, started = false;
  int start = 0;
  float half = 0, tallest = 0, sum = 0;
  for (int i = 1; i < period + start; i++) {
    float v = d->recent[(d->at + i) % LE_LX_CD_RECENT];
    bool up = v > 0, crossed = positive ? v < 0 : up;
    if (!started) {
      if (crossed) {
        started = true;
        positive = up;
        start = i;
      }
      continue;
    }
    if (half < fabsf(v)) half = fabsf(v);
    if (tallest < fabsf(v)) tallest = fabsf(v);
    if (crossed) {
      positive = up;
      sum += half;
      half = 0;
    }
  }
  return tallest > 0 ? (sum + half) / tallest : sum + half;
}

static bool cd_same(float freq, float other) {
  float r = 1 / freq * other;
  return r > 0.949999988f && r < 1.04999995f;
}

/* Follows a single note. True when it added a note to the found list. */
static bool cd_track_pitch(le_lx_chord_detector* d) {
  enum { LONGEST = 160, SHORTEST = 9, STEP = 5 }; /* 75 Hz to 1220 Hz */
  const float kShortest = 9.83606529f;
  d->loudBefore += (0.03f - d->loudBefore) * 0.002f;
  bool notes = d->foundCount != 0 || d->heldCount != 0;

  /* A coarse search, then every lag around each local best. */
  float coarse[LONGEST / STEP + 3];
  int n = 0, lag = -1;
  for (int l = SHORTEST - STEP; l < LONGEST + STEP; l += STEP)
    coarse[n++] = cd_match(d, l);
  float match = 0;
  for (int k = 1; SHORTEST + (k - 1) * STEP < LONGEST && k + 1 < n; k++) {
    if (!(coarse[k - 1] < coarse[k] && coarse[k + 1] < coarse[k] &&
          coarse[k] > 0.12f))
      continue;
    int middle = SHORTEST + (k - 1) * STEP;
    for (int l = middle - STEP + 1; l < middle + STEP; l++) {
      float v = cd_match(d, l);
      if (v > match) {
        match = v;
        lag = l;
      }
    }
  }
  /* A shorter period that also repeats well is the real one. */
  for (int part = 4; part >= 2; part--) {
    int near = lag / part, best = -1;
    float high = 0;
    if (!((float)near > kShortest)) continue;
    for (int l = near - 1; l <= near + 1; l++) {
      float v = cd_match(d, l);
      if (v > high) {
        high = v;
        best = l;
      }
    }
    if (high > 0.8f) {
      lag = best;
      match = high;
      break;
    }
  }

  float period = (float)lag * 4;
  d->period = -1;
  d->pitch = 12000 / (float)lag;
  d->pitchMatch = match;
  if (!(period > 0 && match >= 0.9f) || period >= 160 * 3.5999999f)
    return false;

  /* The same at 48 kHz, with the minimum placed between samples. */
  int middle = (int)period, bestLag = -1;
  float least = 1000, best = 10, before = 10, after = 10, last = 10, level = 0,
        peak = 0;
  bool pending = false;
  for (int l = middle - 4; l <= middle + 4; l++) {
    cd_lag m = cd_fine_match(d, l);
    if (pending) after = m.mean;
    pending = least > m.mean && l <= middle + 3;
    if (pending) {
      bestLag = l;
      least = best = m.mean;
      before = last;
      after = 0;
      level = m.sum / (float)l;
      peak = m.peak;
    }
    last = m.mean;
  }
  if (cd_cycles(d, bestLag) > (notes ? 3 : 4)) {
    d->pitch = -48000;
    return false;
  }
  float shift = 0, hereScore = 10 - best, beforeScore = 10 - before,
        afterScore = 10 - after;
  if (hereScore > afterScore && beforeScore > afterScore)
    shift = (after - before) * -0.5f / (after - best);
  else if (beforeScore < hereScore && beforeScore < afterScore)
    shift = (before - after) * 0.5f / (before - best);
  shift = shift < -1 ? -1 : shift > 1 ? 1 : shift;
  period = (float)bestLag + shift;
  float freq = 48000 / period;
  d->pitch = freq;
  if (level < 0.03f) return false;
  d->period = (int)period;

  /* A note of its own, unless the notes already followed cover it. */
  if (d->heldCount > 1 || d->foundCount >= LE_LX_CD_FOUND || !(period > 0))
    return false;
  float seconds = period * 2.08333331e-05f;
  for (int i = 0; i < d->heldCount + d->foundCount; i++) {
    const le_lx_chord_note* o =
        i < d->heldCount ? &d->held[i] : &d->found[i - d->heldCount];
    float r = seconds * o->freq;
    if (o->tracked > 0 || (r < 1.04999995f && r > 0.949999988f)) return false;
  }
  if (0.03f + 0.03f < level) match += (level * 0.5f / 0.03f - 1) * 0.1f;
  float needed = freq > 500 ? 0.98f : 0.96f;
  if (notes) {
    if (d->rise < 0.01f) return false;
    needed = 0.99f;
  }
  if (!(needed < match) || d->loudBefore >= level ||
      d->highest * 1.04999995f < freq)
    return false;
  if (!(d->loudBefore + d->loudBefore >= level)) d->loudBefore = level * 0.5f;

  float top = 0.195927128f * 3.5f * peak, ratio = freq / d->lastPitch;
  le_lx_chord_note* f = &d->found[d->foundCount++];
  f->bin = (int)(freq / 11.71875f - LE_LX_CD_FIRST_BIN);
  f->tracked = 1;
  f->before = f->freq = f->smooth = freq;
  f->level = f->onset = cd_db(top > 0.5f ? 0.5f : top);
  f->slope = -0.04f;
  f->levelFit = f->slopeFit = f->attack = f->lateAttack = 1;
  f->jumped = d->lastPitch > 0 && (ratio > 2 || ratio < 0.5f);
  f->id = d->nextId++;
  f->age = 0;
  f->sinceOnset = -1;
  f->patience = 0;
  f->drifts = f->drifting = 0;
  f->rate = 1;
  f->drift = 0;
  return true;
}

static float cd_median(float* v, int n) {
  for (int i = 1; i < n; i++) {
    float x = v[i];
    int k = i;
    for (; k > 0 && x < v[k - 1]; k--) v[k] = v[k - 1];
    v[k] = x;
  }
  return n & 1 ? v[n / 2] : (v[n / 2] + v[n / 2 - 1]) * 0.5f;
}

/* The peak nearest to `freq` on the path of a binary search, or -1 when none is
 * within `tolerance`. */
static int cd_nearest(const le_lx_chord_detector* d, float freq,
                      float tolerance) {
  if (d->peakCount <= 0) return -1;
  float count = (float)d->peakCount, at = count * 0.5f, step = count * 0.25f,
        inverse = 1 / freq, best = 100;
  int found = -1;
  for (int i = (int)at;;) {
    float off = fabsf(-1 + inverse * d->peaks[i].freq);
    if (off < best && tolerance > off) {
      best = off;
      found = i;
    }
    at = freq < d->peaks[i].freq ? at - step : at + step;
    step *= 0.5f;
    if ((int)at == i) return found;
    i = (int)at;
  }
}

static void cd_add_held(le_lx_chord_detector* d, const le_lx_chord_note* f,
                        int sinceOnset) {
  le_lx_chord_note* n = &d->held[d->heldCount++];
  *n = *f;
  n->seen = n->matched = true;
  n->mean = (f->level + 0.8f) * 0.5f;
  n->loudest = f->level;
  n->age = 0;
  n->sinceOnset = sinceOnset;
  n->sounding = 1;
  if (f->tracked == 0) d->lastPitch = f->freq;
}

/* A found note that was not held yet. */
static void cd_start_note(le_lx_chord_detector* d, const le_lx_chord_note* f) {
  int n = d->heldCount;
  bool settled = false;
  float sum = 0;
  for (int i = 0; i < n; i++) {
    settled |= d->held[i].age > 8;
    sum += d->held[i].mean;
  }
  d->softAge = -1;
  d->cooldown = -48;
  cd_add_held(d, f, -1);
  /* Beside notes that already sound, a new one needs a clear attack to count as
   * played. */
  bool played = !settled || !(f->attack <= 0.3f);
  if (!played && n > 2)
    played =
        d->rise > (f->freq < 150 ? 100 + (150 - f->freq) * 2.49999976f : 100);
  else if (!played) {
    float needed = 0.01f * 1.5f;
    if (f->freq < 150) needed += needed * 0.0249999985f * (150 - f->freq);
    played = needed < d->rise || f->attack > 0.3f * 0.75f;
  }
  if (played) {
    d->window = -1;
    return;
  }
  d->held[n].sounding = 0;
  d->held[n].mean = sum / (float)n;
}

/* A found note close to held note `i`: the same note going on, or played again.
 */
static void cd_continue_note(le_lx_chord_detector* d, const le_lx_chord_note* f,
                             int i) {
  le_lx_chord_note* h = &d->held[i];
  bool single = d->heldCount == 1, old = h->age > 48, again = false;
  float needed = single ? 0.01f : 100;
  if (f->freq < 150) needed += (150 - f->freq) * 0.0249999985f * needed;
  if (f->lateAttack > (single ? 0.3f : 0.45f) && f->slope > h->slope)
    again = true;
  else if (old) {
    again = f->lateAttack > 0.15f && needed < d->rise;
    if (d->softAge < 0 && !again && !(needed >= d->rise)) {
      d->softFreq = f->freq;
      d->softAge = 0;
      goto same;
    }
  }
  if (d->softAge > 7 && fabsf(f->freq / d->softFreq - 1) < 0.05f) {
    d->softAge = -1;
    again = true;
  }
  if (old && again) {
    le_lx_chord_note copy = *f;
    d->softAge = d->window = -1;
    d->cooldown = -48;
    cd_drop(d, i);
    cd_add_held(d, &copy, 0);
    d->held[d->heldCount - 1].onset = f->level;
    return;
  }
same:
  h->level = f->level;
  h->tracked = f->tracked;
  h->slope = f->slope;
  h->seen = h->matched = true;
  h->sounding = 0;
  if (f->tracked == 0) d->lastPitch = f->freq;
}

/* Joins the notes just found with the notes held. */
static void cd_merge(le_lx_chord_detector* d) {
  for (int i = 0; i < d->heldCount; i++)
    d->held[i].matched = d->held[i].seen = false;
  if (d->softAge >= 0) d->softAge++;
  if (d->cooldown > 0 && d->window < 0 &&
      (d->rise > 0.005f || d->bandRise > 0)) {
    d->window = 0;
    d->loudRise = d->rise > 0.02f;
    d->rising = d->risingScore = 0;
    d->risingId = -1;
  }
  for (int k = 0; k < d->foundCount; k++) {
    const le_lx_chord_note* f = &d->found[k];
    if (f->freq > d->highest * 1.04999995f || f->freq > d->ceiling) continue;
    if (f->tracked == 0 && d->sinceDrop != 0) continue;
    if (f->tracked == 1 && f->freq > d->ceiling * 0.5f) continue;
    float tolerance = f->freq < 120   ? 0.1f
                      : f->freq < 200 ? 0.05f
                                      : 0.03f,
          inverse = 1 / f->freq;
    int i = 0;
    while (i < d->heldCount &&
           !(fabsf(-1 + inverse * d->held[i].freq) < tolerance))
      i++;
    if (i < d->heldCount)
      cd_continue_note(d, f, i);
    else if (d->heldCount < LE_LX_CD_HELD)
      cd_start_note(d, f);
  }
  /* Two held notes that drifted together are one: the older goes. */
  for (int i = 0; i < d->heldCount; i++)
    for (int at = i, k = i + 1; k < d->heldCount;) {
      if (at < 0 ||
          !(fabsf(d->held[at].smooth / d->held[k].smooth - 1) < 0.03f)) {
        k++;
        continue;
      }
      bool first = d->held[at].age > d->held[k].age;
      cd_drop(d, first ? at : k);
      if (first) i = --at;
    }
  d->cooldown++;
  if (d->window < 0) return;
  /* For eight frames after a rise, see which held note gains the most: it was
   * played again. */
  for (int i = 0; i < d->heldCount; i++) {
    const le_lx_chord_note* h = &d->held[i];
    float score = h->matched ? h->lateAttack + h->lateAttack : h->lateAttack;
    if (h->age > 48 && d->risingScore < score) {
      d->rising = h->lateAttack;
      d->risingScore = score;
      d->risingId = h->id;
    }
  }
  if (++d->window < 8) return;
  d->window = -1;
  if (!(d->rising > (d->loudRise ? 0.3f * 0.5f : 0.3f)) || d->risingId < 0)
    return;
  for (int i = 0; i < d->heldCount; i++) {
    le_lx_chord_note* h = &d->held[i];
    if (h->id != d->risingId) continue;
    h->id = d->nextId++;
    h->onset = h->level;
    h->sounding = 1;
    h->age = h->sinceOnset = 0;
    h->mean = (h->level + 0.8f) * 0.5f;
    h->loudest = d->found[i].level;
    d->cooldown = -47;
    return;
  }
}

/* Fits the note's partials again: their level falls along a line from the first
 * one up. */
static bool cd_refit(const le_lx_chord_detector* d, le_lx_chord_note* note,
                     float* level, float* strength) {
  const float freq = note->freq;
  float size[10] = {0}, tolerance = note->age <= 31 ? 0.045f : 0.03f;
  int at[11];
  bool there[11] = {0};
  for (int n = 1; n <= 20; n++) {
    float f = (float)n * freq;
    int p = f > 4000 ? -1 : cd_nearest(d, f, tolerance);
    note->partials[n] = p;
    if (n < 10 && p >= 0 && d->peaks[p].level > 0) {
      there[n] = true;
      at[n] = p;
      size[n] = d->peaks[p].level;
    }
  }
  note->partials[0] = -1;

  float sum = 0;
  int count = 0;
  for (int n = 1; n < 10; n += 2) {
    if (!there[n] || !((float)n * freq > 400)) continue;
    count++;
    if (!there[n + 1]) continue;
    float next = d->peaks[at[n + 1]].lateAttack * 1.04999995f,
          here = d->peaks[at[n]].lateAttack;
    sum += next > here ? here : next;
  }
  *strength = count ? powf((float)count, -0.4f) * sum : 0;

  /* Slope: the median over pairs of partials. A few may be missing. */
  static const float kPer[9] = {0,     0,    0.5f,         0.333333343f,
                                0.25f, 0.2f, 0.166666672f, 0.142857149f,
                                0.125f};
  float v[64];
  int k = 0, spare = 4;
  for (int n = 1; n < 9; n++) {
    if (!there[n]) {
      if (spare-- == 0) break;
      continue;
    }
    int gaps = there[n + 1] + 1;
    for (int m = n + 2; m < 10; m++) {
      if (!there[m] && gaps-- == 0) break;
      v[k++] =
          there[m] ? (size[m] - size[n]) * kPer[m - n] : size[n] * -kPer[m - n];
    }
  }
  if (k == 0) return false;
  float slope = cd_median(v, k);
  v[0] = size[1];
  k = 1;
  spare = 1;
  for (int n = 2; n < 10; n++) {
    float drop = (float)(n - 1) * slope;
    if (there[n])
      v[k++] = size[n] - drop;
    else if (spare-- > 0)
      v[k++] = -drop;
    else
      break;
  }
  float first = cd_median(v, k), top = first;
  for (int n = 1; n < 4; n++) {
    float inverse = 1 / ((float)n * freq);
    bool shared = false;
    for (int i = 0; i < d->heldCount; i++) {
      const le_lx_chord_note* o = &d->held[i];
      shared |=
          o != note && (fabsf(-1 + o->freq * inverse) < 0.03f ||
                        fabsf(-1 + (inverse + inverse) * o->freq) < 0.03f);
    }
    if (shared || !there[n] || size[n] <= top || size[n] <= top * 0.7f ||
        !there[n + 1] || size[n + 1] <= top * 0.6f)
      continue;
    slope *= size[n] / top;
    top = size[n];
  }
  count = 1;
  for (int n = 1; n < 4; n++)
    if (there[n]) {
      first += size[n];
      count++;
    }
  *level = first / (float)count;

  /* A steeper slope counts at once, a flatter one slowly. */
  if (note->slope > slope) {
    note->slopeFit = note->slope < 0 ? slope / note->slope : 1;
    note->slope = slope;
  } else {
    float held = note->slope * note->slopeFit;
    if (held > -0.16f) note->slope = held;
    if (note->slope < -1) note->slope = -1;
    note->slopeFit += (1 - note->slopeFit) * 0.1f;
  }
  note->levelFit = note->level > 0 ? top / note->level : 1;
  if (note->levelFit > 1) note->levelFit = 1;
  note->level = top;
  return true;
}

/* Levels a note must have are lower by this when its octave below was found
 * too. */
static float cd_octave_help(const le_lx_chord_detector* d, float freq) {
  for (int i = 0; i < d->rootCount; i++) {
    if (!(fabsf(-1 + 2 / freq * d->roots[i]) < 0.04f)) continue;
    if (freq < 340) return 0.1f;
    if (freq < 670) return 0.1f + (340 - freq) * 0.0030303029f * 0.1f;
    return ((freq - 670) * 0.00142857141f - 1) * 0.2f;
  }
  return 0;
}

static const float kNeededLevel = 0.566666722f;

/* Follows the held notes into this frame and drops the ones that ended. */
static void cd_follow_held(le_lx_chord_detector* d) {
  for (int i = 0; i < d->heldCount;) {
    le_lx_chord_note* n = &d->held[i];
    if (n->tracked == 1 && n->patience <= 15) {
      if (n->patience != 1)
        n->patience++;
      else if (!(fabsf(d->pitch / n->freq - 1) > 0.03f))
        n->patience = 2;
      else {
        cd_drop(d, i);
        continue;
      }
      i++;
      continue;
    }
    if (n->level > n->loudest) n->loudest = n->level;
    float level = 0, strength = 0;
    if (!cd_refit(d, n, &level, &strength)) {
      cd_drop(d, i);
      continue;
    }
    float change = n->freq / n->before, high = (n->freq - 200) * 0.00666666683f,
          limit = 10.9f;
    n->before = n->freq;
    high = high < 0 ? 0 : n->freq > 350 ? 1 : high;
    int patience = 50;
    if (d->heldCount <= 1) {
      patience = 5;
      limit *= 1 - high * 0.8f;
    }

    /* A note that slides is not smoothed until it settles. */
    bool still = fabsf(change - 1) < 0.0005, settle = true;
    if (n->drifting || (still && ++n->drifts > 40 && n->age > 20)) {
      if (!n->drifting) {
        n->drifting = 1;
        n->drift = 1;
      }
      double off = (double)fabsf(n->drift - 1) * 1000;
      n->drifts = (double)(limit * 0.5f) < off ? n->drifts - 1 : patience;
      settle = (double)limit < off && n->drifts <= 0;
      if (settle) {
        n->drifting = n->drifts = 0;
        n->rate = d->heldCount <= 1 ? 1 : 0.05f;
        n->drift = 1;
      } else
        n->drift = change * n->drift;
    }
    if (settle) n->smooth += (n->freq - n->smooth) * n->rate;
    n->lateAttack = strength;
    if (n->rate < 1) n->rate += 0.02f;
    if (n->rate > 1) n->rate = 1;

    if (kNeededLevel - cd_octave_help(d, n->freq) - 0.3f > n->level &&
        n->sinceOnset > 32) {
      cd_drop(d, i);
      continue;
    }
    n->tracked = 0;
    n->level = level;
    n->age++;
    float weight = 1 / ((float)n->age + 1);
    n->mean = level * weight + (1 - weight) * n->mean;
    if (n->sinceOnset >= 0) n->sinceOnset++;
    i++;
  }
}

/* What is left of a peak after taking a partial of level `part` out of it, 0 or
 * less for nothing. Not in dB. */
static float cd_rest(float level, float partBelowFull) {
  const double kLn10 = 2.302585092994046;
  return (float)exp((double)((level - 1) * 3) * kLn10) -
         (float)exp((double)(partBelowFull * 3) * kLn10);
}

/* Takes the held notes out of the spectrum from the lowest up, and drops those
 * with nothing of their own left. */
static void cd_separate(le_lx_chord_detector* d) {
  float left[LE_LX_CD_PEAKS];
  for (int i = 0; i < d->peakCount; i++) left[i] = d->peaks[i].level;
  for (int i = 0; i < d->heldCount; i++) d->held[i].removed = false;
  for (;;) {
    int low = -1;
    float lowest = 10000;
    for (int i = 0; i < d->heldCount; i++)
      if (!d->held[i].removed && d->held[i].tracked != 1 &&
          d->held[i].freq < lowest) {
        lowest = d->held[i].freq;
        low = i;
      }
    if (low < 0) return;
    le_lx_chord_note* n = &d->held[low];
    /* Levels count more after a gap, so the first partial of a run carries it.
     */
    float sum = 0, top = 0;
    int last = 0, gap = 0;
    for (int k = 1; k < 10; k++) {
      int p = n->partials[k];
      if (p < 0 || !(left[p] > 0.1f)) {
        gap++;
        continue;
      }
      sum += (float)gap * left[p];
      top = top < left[p] ? left[p] : top;
      gap = 0;
      last = k;
    }
    float score = last ? top * sum / (float)last : 0;
    if (d->heldCount <= 3 && score > 0.25f) {
      cd_drop(d, low);
      continue;
    }
    for (int k = 1; k < LE_LX_CD_PARTIALS; k++) {
      float part = (1 + (float)(k - 1) * n->slope) * n->level;
      int p = n->partials[k];
      if (p < 0 || !(part > 0)) continue;
      float rest = cd_rest(left[p], part - 1);
      left[p] = rest > 0 ? cd_db(rest) : 0;
    }
    n->removed = true;
  }
}

static void cd_long_spectrum(le_lx_chord_detector* d,
                             const le_lx_chord_tables* t, float (*z)[2]) {
  for (int i = 0; i < LE_LX_CD_LONG; i++) {
    z[i][0] = t->longWindow[i] * d->signal[(d->signalAt + i) % LE_LX_CD_LONG];
    z[i][1] = 0;
  }
  cd_fft(z, LE_LX_CD_LONG, t->longTurn);
  memcpy(d->before, d->now, sizeof d->now);
  memcpy(d->now, z + LE_LX_CD_FIRST_BIN, sizeof d->now);
}

/* Levels of the spectrum. A bin under the gate in the short spectrum counts as
 * silent. */
static void cd_levels(le_lx_chord_detector* d) {
  float top = 0;
  for (int i = 0; i < LE_LX_CD_BINS; i++) {
    int s = (int)(0.5f + (float)(2 * (i + LE_LX_CD_FIRST_BIN)) * 0.125f) -
            LE_LX_CD_SHORT_BIN;
    float gate = 0.0302058607f +
                 (0.00201372406f - 0.0302058607f) * 0.00247524749f * (float)i;
    bool silent = s >= 0 && d->shortDb[s] < gate;
    d->size[i] = silent ? 0 : hypotf(d->now[i][0], d->now[i][1]) * 0.972959101f;
    if (top < d->size[i]) top = d->size[i];
    d->binFreq[i] = 0;
  }
  if (top > 0.5f && top + top > d->loudest) d->loudest = top + top;
  float scale = 1 / d->loudest;
  for (int i = 0; i < LE_LX_CD_BINS; i++) {
    d->size[i] *= scale;
    d->db[i] = cd_db(d->size[i]);
  }
  memcpy(d->history[d->historyAt], d->size, sizeof d->size);
  d->historyAt = (d->historyAt + 1) % LE_LX_CD_HISTORY;
  if (d->loudest > 1) d->loudest += (1 - d->loudest) * 0.002f;
}

static float cd_angle(const float v[2]) {
  const float kPi = 3.14159274f;
  float x = v[0], y = v[1];
  if (x > 0) return atanf(y / x);
  if (x < 0) return y < 0 ? atanf(y / x) - kPi : atanf(y / x) + kPi;
  return y > 0 ? 1.57079637f : y < 0 ? -1.57079637f : 0;
}

/* The frequency in bin `i`, from how far its phase moved since the last frame.
 */
static float cd_bin_freq(le_lx_chord_detector* d, int i) {
  if (d->binFreq[i] > 0) return d->binFreq[i];
  const float kTurn = 6.28318548f;
  float k = (float)(i + LE_LX_CD_FIRST_BIN),
        step = 11.71875f * 0.00533333328f * kTurn;
  float expected =
      (float)fmod((double)(cd_angle(d->before[i]) + step * k), (double)kTurn);
  float off = cd_angle(d->now[i]) - expected, turns = off * 0.159154937f, was;
  if (off > 3.14159274f) do {
      was = turns;
      turns -= 1;
    } while (was > 1.5f);
  if (turns < -0.5f) do {
      was = turns;
      turns += 1;
    } while (was < -1.5f);
  return d->binFreq[i] = (k + turns * 16) * 11.71875f;
}

static void cd_remove_peak(le_lx_chord_detector* d, int i) {
  d->peakCount--;
  memmove(&d->peaks[i], &d->peaks[i + 1],
          (d->peakCount - i) * sizeof d->peaks[0]);
}

/* Local maxima whose own frequency agrees with the bin they are in. */
static void cd_find_peaks(le_lx_chord_detector* d) {
  const float* db = d->db;
  d->peakCount = 0;
  for (int i = 1; i < LE_LX_CD_BINS - 1; i++) {
    float x = (float)i * 0.00247524749f,
          floor = 0.35f + (1 + (1 - x) * (x - 1)) * -0.3f, v = db[i];
    float freq = cd_bin_freq(d, i);
    bool top = v > floor && v > db[i - 1] && v >= db[i + 1];
    if (!(11.71875f * 0.7f >
          fabsf(freq - (float)(i + LE_LX_CD_FIRST_BIN) * 11.71875f)))
      continue;
    if (i <= 8) {
      if (v <= 0.3f) continue;
      if (!top) { /* a low partial may only be a shoulder of its neighbour */
        float left = (i == 1                  ? db[0]
                      : db[i - 1] > db[i - 2] ? db[i - 2]
                                              : db[i - 1]) /
                     v;
        float right = (db[i + 1] > db[i + 2] ? db[i + 2] : db[i + 1]) / v,
              score = v;
        if (!(left < 0.8f)) score += ((0.8f - left) + (0.8f - left)) * v;
        if (!(right < 0.8f)) score += ((0.8f - right) + (0.8f - right)) * score;
        if (!(score > 0.3f)) continue;
      }
    } else if (!top || !(v > 0))
      continue;
    d->peaks[d->peakCount++] =
        (le_lx_chord_peak){.bin = i, .level = v, .freq = freq};
  }
}

static void cd_thin_peaks(le_lx_chord_detector* d) {
  le_lx_chord_peak* p = d->peaks;
  /* Two peaks at one frequency: keep the stronger. */
  for (int i = 0; i + 1 < d->peakCount;) {
    if (!(fabsf(p[i + 1].freq / p[i].freq - 1) < 0.02f)) {
      i++;
      continue;
    }
    if (p[i + 1].level > p[i].level)
      cd_remove_peak(d, i);
    else
      cd_remove_peak(d, ++i);
  }
  /* Weak peaks close to a strong one are leakage. */
  if (d->peakCount > 2)
    for (int i = 1; i + 1 < d->peakCount;) {
      if (p[i].bin <= 8) {
        i++;
        continue;
      }
      const float kNear = 0.25f * 0.1f;
      float low = (1 - kNear) * p[i].freq, high = p[i].freq + kNear * p[i].freq,
            near = 0;
      for (int k = i - 1; k >= 0 && low < p[k].freq; k--)
        if (near < p[k].level) near = p[k].level;
      for (int k = i + 1; k < d->peakCount && high > p[k].freq; k++)
        if (near < p[k].level) near = p[k].level;
      float ratio = near / p[i].level;
      if (p[i].level < (ratio > 1 ? 0.7f : ratio * 0.7f))
        cd_remove_peak(d, i);
      else
        i++;
    }
  if (d->peakCount > 100) d->peakCount = 0;
  /* Peaks must stand above the spectrum around them, more so when there are
   * many. */
  for (float keep = 0.74f; d->peakCount > 0; keep -= 0.1f) {
    for (int i = 0; i < d->peakCount;) {
      int bin = p[i].bin, width = (int)((float)bin * 0.037128713f);
      if (width <= 0 || bin <= width || LE_LX_CD_BINS - width <= bin) {
        i++;
        continue;
      }
      float part[4] = {0};
      int n = width - 1, k = 0;
      for (; n > 3 && k < (n & ~3); k++)
        part[k & 3] += d->db[bin + 1 + k] + d->db[bin - 1 - k];
      float sum = (part[0] + part[2]) + (part[1] + part[3]);
      for (; k < n; k++) sum += d->db[bin - 1 - k] + d->db[bin + 1 + k];
      if (keep * d->db[bin] >= sum * 0.5f / (float)width)
        i++;
      else
        cd_remove_peak(d, i);
    }
    if (d->peakCount < 60) break;
  }
}

/* How much the peaks resemble the last frame's, averaged over 16 frames. */
static void cd_compare_peaks(le_lx_chord_detector* d) {
  float off = 0, alike = 0;
  int n = 0;
  for (int i = 0; i < d->peakCountBefore; i++) {
    const le_lx_chord_peak* was = &d->peaksBefore[i];
    int k = cd_nearest(d, was->freq, 1000);
    if (k < 0) continue;
    float freq = fabsf(was->freq / d->peaks[k].freq - 1),
          level = fabsf(was->level - d->peaks[k].level);
    off = (level > 0.05f ? 1 : level * 20) +
          ((freq > 0.02f ? 1 : freq * 50) + off);
    n += 2;
  }
  if (n) {
    float same = 1 - off / (float)n;
    alike = same * same * same;
  }
  d->alike[d->alikeAt] = alike;
  d->alikeAt = (d->alikeAt + 1) % LE_LX_CD_ALIKE;
  float part[4];
  for (int i = 0; i < 4; i++)
    part[i] =
        d->alike[12 + i] + (d->alike[8 + i] + (d->alike[i] + d->alike[4 + i]));
  d->steady = ((part[0] + part[2]) + (part[1] + part[3])) * 0.0625f;
  memcpy(d->peaksBefore, d->peaks, d->peakCount * sizeof d->peaks[0]);
  d->peakCountBefore = d->peakCount;
}

static float cd_around(const float* size, int bin) {
  float left = size[bin - 1] <= 0 ? 0 : size[bin - 1],
        v = size[bin] < size[bin + 1] ? size[bin + 1] : size[bin];
  return v < left ? left : v;
}

static void cd_attacks(le_lx_chord_detector* d) {
  for (int i = 0; i < d->peakCount; i++) {
    le_lx_chord_peak* p = &d->peaks[i];
    float was[LE_LX_CD_HISTORY], rise = 0, late = 0,
                                 top = cd_around(d->size, p->bin);
    for (int k = 0; k < LE_LX_CD_HISTORY; k++)
      was[k] =
          cd_around(d->history[(d->historyAt + k) % LE_LX_CD_HISTORY], p->bin);
    for (int k = 0; k < LE_LX_CD_HISTORY; k++)
      for (int m = k + 1; m < LE_LX_CD_HISTORY; m++) {
        float up = was[m] - was[k];
        if (rise < up) rise = up;
        if (k >= 4 && late < up) late = up;
      }
    p->attack = rise / top;
    p->lateAttack = late / top;
  }
}

/* Low peaks count with the partials above them, the rest alone. */
static void cd_score_peaks(le_lx_chord_detector* d) {
  for (int i = 0; i < d->peakCount; i++) {
    le_lx_chord_peak* p = &d->peaks[i];
    p->series = p->alone = 0;
    if (p->freq >= 150) {
      p->alone = (1 + p->freq * 0.000833333354f) * p->level;
      continue;
    }
    float sum = 0;
    for (int n = 2; n < 40; n++) {
      float freq = (float)n * p->freq;
      int k = freq > 4000 ? -1 : cd_nearest(d, freq, 0.03f);
      if (k >= 0) sum += d->peaks[k].level;
    }
    p->series = p->level * sum;
  }
}

static float cd_sum(const float* v, int n) {
  float part[4] = {0};
  int i = 0;
  for (; n > 4 && i < (n & ~3); i++) part[i & 3] += v[i];
  float sum = (part[0] + part[2]) + (part[1] + part[3]);
  for (; i < n; i++) sum += v[i];
  return sum;
}

/* The partials of a possible note, counted from 1. */
enum { LE_LX_CD_TRIED = 60 };
typedef struct {
  bool there[LE_LX_CD_TRIED];
  int at[LE_LX_CD_TRIED]; /* peak */
  float level[LE_LX_CD_TRIED];
} cd_partials;

/* The level of the first partial on a line of `slope` through them. A clearly
 * stronger low partial moves the line. */
static float cd_first_level(const cd_partials* p, float* slope, bool* moved) {
  float v[19];
  int count = 0, spare = 1;
  v[count++] = p->level[1];
  for (int n = 2; n < 20; n++) {
    float drop = (float)(n - 1) * *slope;
    if (p->there[n])
      v[count++] = p->level[n] - drop;
    else if (spare-- > 0)
      v[count++] = -drop;
    else
      break;
  }
  float first = cd_median(v, count);
  *moved = false;
  for (int n = 1; n < 4; n++) {
    float level = p->level[n];
    if (!p->there[n] || !(first < level) || !(first * 0.7f < level) ||
        !p->there[n + 1] || !(first * 0.6f < p->level[n + 1]))
      continue;
    *slope *= level / first;
    first = level;
    *moved = true;
  }
  return first;
}

/* How much of the expected spectrum is there. */
static float cd_cover(const cd_partials* p, const float* level, float first,
                      float slope) {
  float have = 0, want = 0, expected = first;
  for (int n = 1; n < 20 && expected >= 0; n++) {
    want += expected;
    if (p->there[n]) have += level[n];
    expected = first + (float)n * slope;
  }
  return have / want;
}

/* Mean distance between the partials and the next peaks, in fundamentals. */
static float cd_spacing(const le_lx_chord_peak* work, int count,
                        const cd_partials* p, float freq) {
  float sum = 0;
  int n = 0;
  for (int i = 1; i < 20; i++) {
    if (!p->there[i] || p->at[i] + 1 >= count) continue;
    sum += work[p->at[i] + 1].freq - work[p->at[i]].freq;
    n++;
  }
  return sum / ((float)n * freq);
}

static bool cd_already_found(const le_lx_chord_detector* d, float freq) {
  for (int i = 0; i < d->foundCount; i++)
    if (cd_same(freq, d->found[i].freq)) return true;
  return false;
}

static void cd_take_peak(le_lx_chord_peak* peak, float partBelowFull) {
  float rest = cd_rest(peak->level, partBelowFull);
  peak->used = true;
  if (!(rest > 0)) peak->taken = true;
  peak->level = rest > 0 ? cd_db(rest) : 0;
}

static le_lx_chord_note* cd_add_found(le_lx_chord_detector* d, int bin,
                                      float freq, float level, float slope,
                                      float attack, float lateAttack) {
  if (d->foundCount >= LE_LX_CD_FOUND) return 0;
  le_lx_chord_note* f = &d->found[d->foundCount++];
  f->bin = bin;
  f->before = f->freq = f->smooth = freq;
  f->level = f->onset = level;
  f->slope = slope;
  f->slopeFit = f->levelFit = 1;
  f->attack = attack;
  f->lateAttack = lateAttack;
  f->id = d->nextId++;
  f->age = 0;
  f->sinceOnset = -1;
  f->drifts = f->drifting = 0;
  f->rate = 1;
  f->drift = 0;
  return f;
}

/* A low note: peak `low` is its first partial, and the others must follow it
 * closely. */
static void cd_find_low_note(le_lx_chord_detector* d, le_lx_chord_peak* work,
                             int low) {
  cd_partials p = {.there = {0, true}};
  float whole[LE_LX_CD_PARTIALS] = {0}, ratio[LE_LX_CD_PARTIALS],
        top = work[low].level, freq = work[low].freq, before = 0;
  int count = 0, misses = 0, holes = 0;
  bool last = true;
  p.at[1] = low;
  p.level[1] = top;
  whole[1] = d->peaks[low].level;
  for (int n = 2; n < LE_LX_CD_PARTIALS; n++) {
    float f = (float)n * freq;
    p.at[n] = -1;
    if (f > 4000) continue;
    int k = cd_nearest(d, f, 0.03f);
    if (k < 0 || !(work[k].level > 0)) {
      if (last) {
        misses++;
        holes += n != 2 && n <= 9 && before > 0.7f;
      }
      last = false;
      continue;
    }
    p.there[n] = true;
    p.at[n] = k;
    p.level[n] = work[k].level;
    whole[n] = d->peaks[k].level;
    freq = (d->peaks[k].freq / (float)n + freq) * 0.5f;
    if (n > 14) continue;
    ratio[count++] = d->peaks[k].freq / (float)n;
    before = p.level[n];
    last = true;
  }
  if (count == 0) return;
  float least = 100000, most = 0;
  for (int i = 0; i < count; i++) {
    if (most < ratio[i]) most = ratio[i];
    if (least > ratio[i]) least = ratio[i];
  }
  if (most / least > 1.035f) return;
  freq = cd_sum(ratio, count) / (float)count;

  float wanted = (float)count * 0.6f,
        score = (wanted - (misses ? (float)(misses - 1) : 0)) / wanted;
  if (score < 0) score = 0;
  if (count < (top > 0.7f ? 4 : 5)) return;
  if (d->rootCount != 0) {
    if (!(score >= (top > 0.7f ? 0.35f : 0.4f))) return;
  } else if (score < (top > 0.7f ? 0.45f : 0.5f) || holes)
    return;

  /* The slope is the median over pairs of partials. A few may be missing. */
  float v[200], attack = 0, late = 0, slope = 0;
  int slopes = 0, odd = 0;
  bool spare = true;
  for (int n = 1; n < 20; n++) {
    if (!p.there[n]) {
      if (!spare) break;
      spare = false;
      continue;
    }
    attack += work[p.at[n]].attack;
    if (n & 1) {
      float both = -0.2f;
      if (p.there[n + 1]) {
        both = work[p.at[n + 1]].lateAttack;
        if (both > work[p.at[n]].lateAttack) both = work[p.at[n]].lateAttack;
        if (both <= 0.2f) both = -0.2f;
      }
      late += both;
      odd++;
    }
    if (n == 19) break;
    int gaps = 2;
    for (int m = n + 1; m < 20; m++) {
      if (!p.there[m] && gaps-- == 0) break;
      float step = (float)(m - n);
      if (p.there[m] && slope == 0) slope = (p.level[m] - p.level[n]) / step;
      if (m > n + 1)
        v[slopes++] =
            (p.there[m] ? p.level[m] - p.level[n] : -p.level[n]) / step;
    }
  }
  if (slopes) slope = cd_median(v, slopes);
  if (odd) {
    late /= (float)odd;
    attack /= (float)odd;
  }
  if (slope < -0.14f) return;
  bool moved;
  float first = cd_first_level(&p, &slope, &moved);

  /* Close low notes are hard to tell apart, so a new one beside another must be
   * stronger. */
  float near = 10, inverse = 1 / freq, more;
  for (int i = 0; i < d->rootCount + d->heldCount; i++) {
    float off = fabsf(-1 + inverse * (i < d->rootCount
                                          ? d->roots[i]
                                          : d->held[i - d->rootCount].freq));
    if (near > off) near = off;
  }
  if (d->rootCount == 0 && d->heldCount == 0)
    more = score >= 0.8f ? 0.2f : 0.25f;
  else
    more = freq < 150 && near < 0.15f  ? 0.2f
           : freq < 250 && near < 0.1f ? 0.1f
                                       : 0;
  if ((kNeededLevel + more) - cd_octave_help(d, freq) > first) return;
  float cover = cd_cover(&p, whole, first, slope), needed = 0.4f;
  if (d->rootCount == 0) {
    float spacing = cd_spacing(work, d->peakCount, &p, freq);
    needed = spacing > 0.8f ? 0.55f : spacing <= 0.7f ? 0.75f : 0.65f;
  }
  if (needed > cover || cd_already_found(d, freq)) return;

  for (int n = 1; n < LE_LX_CD_PARTIALS; n++) {
    float part = 0.05f + (1 + (float)(n - 1) * slope) * first;
    if (p.at[n] >= 0 && part > 0) cd_take_peak(&work[p.at[n]], part - 1);
  }
  d->roots[d->rootCount++] = freq;
  le_lx_chord_note* f =
      cd_add_found(d, work[low].bin, freq, first, slope, attack, late);
  if (f) f->tracked = 0;
}

/* The partials a peak would have as partial `divisor` of a lower note. */
typedef struct {
  cd_partials p;
  float
      ratio[LE_LX_CD_TRIED]; /* frequency each partial gives the fundamental */
  int hits,
      tried; /* partials there, and those plus the ones too weak to count */
  int uneven, unevenEven; /* partials that tower over the next, and the even
                             ones of those */
  int thirds; /* every third partial stands out: the note is really three times
                 as high */
  float total, penalty;
  float evidence, freq,
      score; /* level and frequency of the strongest bin at the fundamental */
  bool skip;
} cd_divisor;

static void cd_try_divisor(le_lx_chord_detector* d,
                           const le_lx_chord_peak* work, cd_divisor* c,
                           int divisor, float peakFreq, float peakLevel) {
  static const int kEnough[6] = {8, 7, 7, 6, 5, 4};
  const float kWidth = 11.71875f, kWide = 0.034975f;
  float f = peakFreq / (float)divisor, step = peakFreq * (1 / (float)divisor),
        before = 0.5f, weak = peakLevel * 0.3f;
  int partials = (int)(4000 / f);
  if (partials > 58) partials = 58;
  bool hit = false;
  for (int n = partials; n > 0; n--) {
    float freq = step * (float)n, tolerance = kWidth * 1.5f / freq;
    c->p.at[n] = -1;
    if (50 > freq) continue;
    int k = cd_nearest(d, freq, tolerance > kWide ? kWide : tolerance);
    float level = k < 0 ? 0 : work[k].level;
    bool there =
        k >= 0 &&
        level >
            (n < divisor ? weak + (float)(divisor - n) * 0.006f * weak : 0.01f);
    if (!there) {
      c->tried += k >= 0;
      if (hit) { /* a partial missing under one that is there */
        c->penalty += before;
        c->uneven++;
        if (n > 2 && (n & 1)) c->unevenEven++;
      }
      hit = false;
      continue;
    }
    if (hit) c->penalty -= 0.5f * 0.15f * before * (float)(n - 1);
    c->p.there[n] = true;
    c->p.at[n] = k;
    c->p.level[n] = before = level;
    c->ratio[n] = work[k].freq / (float)n;
    c->hits++;
    c->tried++;
    c->total += level;
    bool next = c->p.there[n + 1],
         towers = next && level / c->p.level[n + 1] > 1.7f;
    if (n % 3 == 0 && (!next || towers)) c->thirds++;
    if (towers) {
      c->uneven++;
      if (!(n & 1)) c->unevenEven++;
    }
    hit = true;
  }
  float expected = c->total * 0.75f,
        quality = (expected - c->penalty) / expected;
  quality = quality < 0 ? 0 : quality > 1 ? 1 : quality;
  quality = 1 + (d->heldCount >= 3 ? 1 : 0.7f) * (quality - 1);

  /* Is there anything at the fundamental itself? */
  int bin = (int)(f / kWidth - LE_LX_CD_FIRST_BIN),
      from = bin - 2 < 0 ? 0 : bin - 2, to = bin + 2 > 403 ? 403 : bin + 2;
  float tolerance = kWidth / f, inverse = 1 / f;
  if (tolerance > kWide * 1.5f) tolerance = kWide * 1.5f;
  c->evidence = 0;
  c->freq = f;
  for (int i = from; i <= to; i++) {
    float freq = cd_bin_freq(d, i);
    if (tolerance > fabsf(-1 + freq * inverse) && d->db[i] > c->evidence) {
      c->evidence = d->db[i];
      c->freq = freq;
    }
  }
  int range = (int)(f * 0.005f);
  float lowest = 10000;
  for (int i = 0; i < d->rootCount; i++)
    if (lowest > d->roots[i]) lowest = d->roots[i];
  float above = f / lowest, high = above > 4.5f   ? 0.5f
                                   : above > 1.5f ? 1 + (1.5f - above) * 0.15f
                                                  : 1;
  c->score = (float)c->tried * quality *
             (c->hits > kEnough[range > 5 ? 5 : range] ? 1 : 0.8f) * high *
             (divisor > 2 ? 1 : 0.6f);
  c->score *= c->thirds > 3 ? 1 / (float)c->thirds : 1;
}

/* How many of the first 19 partials are there, and the fundamental they give.
 */
static int cd_mean_freq(const cd_divisor* c, float* freq) {
  float sum = 0;
  int count = 0;
  for (int n = 1; n < 20; n++)
    if (c->p.there[n]) {
      sum += c->ratio[n];
      count++;
    }
  *freq = sum / (float)count;
  return count;
}

static void cd_keep_maybe(le_lx_chord_detector* d,
                          const le_lx_chord_maybe* seen, float sure) {
  for (int i = 0; i < LE_LX_CD_MAYBE; i++) {
    le_lx_chord_maybe* m = &d->maybe[i];
    if (m->state == 0 || !(fabsf(seen->freq / m->freq - 1) < 0.03f)) continue;
    if (m->state != 1) return;
    le_lx_chord_maybe kept = *m;
    *m = *seen;
    memcpy(m->sure, kept.sure, sizeof m->sure);
    m->sure[kept.count] = sure;
    m->count = kept.count + (kept.count <= 18);
    m->state = 2;
    return;
  }
  le_lx_chord_maybe* m = &d->maybe[d->nextMaybe];
  d->nextMaybe = (d->nextMaybe + 1) % LE_LX_CD_MAYBE;
  *m = *seen;
  m->sure[0] = sure;
  m->count = 1;
  m->state = 2;
}

/* The note that peak `top` belongs to, as any of its first 25 partials. */
static void cd_find_note(le_lx_chord_detector* d, le_lx_chord_peak* work,
                         int top) {
  static const float kSlope[6] = {-0.12f, -0.13f, -0.16f, -0.18f,
                                  -0.19f, -0.19f}; /* by how high the note is */
  static const float kCover[6] = {0.6f, 0.65f, 0.7f, 0.7f, 0.7f, 0.7f};
  enum { DIVISORS = 25 };
  cd_divisor all[DIVISORS + 1];
  memset(all, 0, sizeof all);
  float peakFreq = cd_bin_freq(d, work[top].bin), peakLevel = work[top].level,
        best = 0;
  int divisor = -1;
  for (int i = 1; i <= DIVISORS && !(peakFreq / (float)i < 50); i++) {
    if (all[i].skip || peakFreq / (float)i > 1210) continue;
    cd_try_divisor(d, work, &all[i], i, peakFreq, peakLevel);
    if (all[i].score == 0 && all[i].tried <= i / 2)
      for (int m = 2 * i; m <= DIVISORS; m += i) all[m].skip = true;
    if (all[i].score > best) {
      best = all[i].score;
      divisor = i;
    }
  }
  float freq;
  int there = divisor < 0 ? 0 : cd_mean_freq(&all[divisor], &freq);
  if (!there) return;
  if (freq < 150) { /* too low: try the octave above */
    if ((divisor & 1) || d->steady <= 0.6f) return;
    divisor /= 2;
    float half = all[divisor].score;
    if (half <= 8 || half / best <= 0.6f) return;
    there = cd_mean_freq(&all[divisor], &freq);
    if (!there || freq < 150) return;
  }
  if (cd_already_found(d, freq)) return;
  const cd_divisor* c = &all[divisor];
  const cd_partials* p = &c->p;

  /* Each weakness makes the note less sure. One that is not sure has to come
   * back in the next frames. */
  bool alone = d->rootCount == 0, sureNow = alone || c->evidence >= 0.5f;
  if (!sureNow && c->evidence <= 0.4f) return;
  float sure = sureNow ? 1 : 0.9f, shared = 0;
  int range = freq < 200   ? 0
              : freq < 300 ? 1
              : freq < 400 ? 2
              : freq < 600 ? 3
              : freq < 800 ? 4
                           : 5,
      peaks = 0;
  /* A partial above 4 kHz was never looked for, and counts as the lowest peak
   * here and when the note is taken out. */
  for (int n = 1; n < 20; n++)
    if (p->at[n] >= 0) {
      peaks++;
      shared += work[p->at[n]].used;
    }
  shared /= (float)peaks;
  int enough = (range == 0   ? 6
                : range == 5 ? 4
                             : 5) -
               (alone ? 2 : shared > 0.7f);
  if (enough > c->hits) {
    if (enough - 1 != there) return;
    sure = sureNow ? 0.8f : 0.7f;
    sureNow = false;
  }

  float v[200], attack = 0, late = 0;
  int slopes = 0, odd = 0, spare = 4;
  for (int n = 1; n < 20; n++) {
    if (!p->there[n]) {
      if (spare-- == 0) break;
      continue;
    }
    const le_lx_chord_peak* here = &work[p->at[n]];
    attack += here->attack;
    if (n & 1) {
      float both = -0.1f;
      if (p->there[n + 1]) {
        both = work[p->at[n + 1]].lateAttack;
        if (both > here->lateAttack) both = here->lateAttack;
        if (both <= 0.1f) both = -0.1f;
      }
      late += both;
      odd++;
    }
    spare = slopes <= 2 ? 2 : 1;
    bool last = true;
    for (int m = n + 1; m < 20; m++) {
      if (!p->there[m] && !last) break;
      last = p->there[m];
      float slope =
          (last ? p->level[m] - p->level[n] : -p->level[n]) / (float)(m - n);
      if (m > n + 1 && (!last || slope < 0)) v[slopes++] = slope;
    }
  }
  if (slopes == 0) return;
  attack /= (float)odd;
  late /= (float)odd;
  float slope = cd_median(v, slopes), spacing = 1;
  if (alone) {
    spacing = cd_spacing(work, d->peakCount, p, freq);
    if (!(spacing >= 0.5f)) return;
  } else {
    float steepest = kSlope[range] - shared * 0.4f;
    if (!(slope >= steepest)) {
      if (slope <= steepest - 0.03f) return;
      sure -= 0.1f;
      sureNow = false;
    }
  }
  bool moved;
  float first = cd_first_level(p, &slope, &moved);

  if (freq > d->ceiling) return;
  float needed = kNeededLevel - cd_octave_help(d, freq);
  if (!(needed <= first)) {
    if (needed * 0.8f >= first) return;
    sure -= 0.1f;
    sureNow = false;
  }
  float cover = cd_cover(p, p->level, first, slope), most = kCover[range];
  if (alone) most += 0.15f;
  if (spacing > 0.8f)
    most -= 0.2f;
  else if (spacing > 0.7f)
    most -= 0.1f;
  if (cover < most && !moved) {
    if (cover <= most - 0.1f) return;
    sure -= 0.1f;
    sureNow = false;
  }
  if (divisor <= 1) return;
  float even = (float)c->unevenEven / (float)c->uneven;
  if (c->unevenEven > 2 && even > 0.6f) {
    if (c->unevenEven != 3 || !(even < 0.7f)) return;
    sure -= 0.1f;
    sureNow = false;
  }
  if (alone && ((c->evidence < 0.5f && c->score < 2) || p->level[3] < 0.3f))
    return;
  if (c->evidence < 0.35f) {
    if (c->evidence <= 0.27f) return;
    sure -= 0.1f;
    sureNow = false;
  }
  /* Odd and even partials must agree on the frequency. */
  float sum[2] = {0}, off = 0;
  int count[2] = {0}, offs = 0;
  for (int n = 1; n < 20; n++) {
    if (n == 1) {
      sum[1] += p->there[1] ? c->ratio[1] : c->freq;
      count[1]++;
      off += fabsf(c->freq - freq);
      offs++;
    } else if (p->there[n]) {
      sum[n & 1] += c->ratio[n];
      count[n & 1]++;
      if (n <= 5) {
        off += fabsf(c->ratio[n] - freq);
        offs++;
      }
    }
  }
  if (count[0] && (fabsf(sum[1] / (sum[0] / (float)count[0] * (float)count[1]) -
                         1) > 0.01f ||
                   off / ((float)offs * freq) > 0.004f))
    return;

  int low = 1;
  while (!p->there[low]) low++;
  le_lx_chord_maybe seen = {.bin = d->peaks[p->at[low]].bin / low,
                            .freq = freq,
                            .level = first,
                            .slope = slope,
                            .attack = attack,
                            .lateAttack = late};
  if (!sureNow) {
    cd_keep_maybe(d, &seen, sure);
    return;
  }
  for (int n = 1; n < LE_LX_CD_PARTIALS; n++) {
    float part = (1 + (float)(n - 1) * slope) * first;
    if (p->at[n] >= 0 && part > 0)
      cd_take_peak(&work[p->at[n]], (0.05f - 1) + part);
  }
  d->roots[d->rootCount++] = freq;
  le_lx_chord_note* f =
      cd_add_found(d, seen.bin, freq, first, slope, attack, late);
  if (f) f->tracked = 0;
}

/* Explains the peaks as notes, the strongest first. */
static void cd_find_notes(le_lx_chord_detector* d) {
  le_lx_chord_peak work[LE_LX_CD_PEAKS];
  memcpy(work, d->peaks, d->peakCount * sizeof work[0]);
  d->rootCount = d->foundCount = 0;
  for (int i = 0; i < LE_LX_CD_MAYBE; i++)
    if (d->maybe[i].state == 2) d->maybe[i].state = 1;
  for (int low = 0, tries = 0; d->peakCount > 0;) {
    int at = -1;
    float best = 0;
    if (low < 4) {
      for (int i = 0; i < d->peakCount; i++)
        if (!work[i].taken && work[i].series > best) {
          best = work[i].series;
          at = i;
        }
      if (at >= 0) {
        work[at].taken = true;
        if (work[at].level > 0.5f) cd_find_low_note(d, work, at);
        if (++low < 4) continue;
      }
    }
    if (tries++ >= 8) break;
    at = -1;
    best = 0;
    for (int i = 0; i < d->peakCount; i++)
      if (work[i].freq <= 3000 && !work[i].taken && work[i].alone > best) {
        best = work[i].alone;
        at = i;
      }
    if (at < 0) break;
    work[at].taken = true;
    cd_find_note(d, work, at);
  }
  for (int i = 0; i < LE_LX_CD_MAYBE; i++) {
    le_lx_chord_maybe* m = &d->maybe[i];
    if (m->state < 2) {
      m->state = 0;
      continue;
    }
    float part[4] = {0};
    int k = 0;
    for (; k < (m->count & ~3); k++) part[k & 3] += m->sure[k];
    float sum = (part[0] + part[2]) + (part[1] + part[3]);
    for (; k < m->count; k++) sum += m->sure[k];
    if (2 >= sum) continue;
    m->state = 0;
    cd_add_found(d, m->bin, m->freq, m->level, m->slope, m->attack,
                 m->lateAttack);
  }
}

/* New notes must be below the lowest limit of the last 56 frames. */
static void cd_set_ceiling(le_lx_chord_detector* d) {
  d->ceiling = 2000;
  for (int i = 1; i <= 56; i++) {
    float limit =
        d->ceilings[(d->ceilingAt + LE_LX_CD_CEILINGS - i) % LE_LX_CD_CEILINGS];
    if (d->ceiling > limit) d->ceiling = limit;
  }
}

/* Corrects the pitch of held notes from their first six partials. */
static void cd_tune_held(le_lx_chord_detector* d) {
  for (int i = 0; i < d->heldCount; i++) {
    le_lx_chord_note* h = &d->held[i];
    if ((h->tracked == 1 && h->patience <= 15) || h->freq >= 1500) continue;
    float sum = 0;
    int weight = 0;
    for (int n = 1; n <= 6 && (n == 1 || (float)n * h->freq < 1500); n++) {
      float f = (float)n * h->freq,
            tolerance = f < 120   ? 0.1f
                        : f < 200 ? 0.05f
                                  : 0.03f,
            inverse = 1 / f;
      float freq = -1, nearest = 100, best = -1;
      for (int k = 0; k < d->peakCount; k++) {
        const le_lx_chord_peak* p = &d->peaks[k];
        if (p->level <= 0.15f) continue;
        float off = fabsf(-1 + inverse * p->freq);
        if (tolerance > off && (p->level > best || off < nearest)) {
          freq = p->freq;
          nearest = off;
          best = p->level;
        }
      }
      if (freq <= 0) continue;
      float first = freq / (float)n;
      sum += n <= 2 ? first : first + first;
      weight += n <= 2 ? 1 : 2;
    }
    if (sum / (float)weight > 0) h->freq = sum / (float)weight;
  }
}

/* How high a new note may be, from the notes held now. */
static void cd_next_ceiling(le_lx_chord_detector* d) {
  float low = 1e9f, second = 1e9f, limit = 2000;
  for (int i = 0; i < d->heldCount; i++) {
    float f = d->held[i].freq;
    if (f < low) {
      second = low;
      low = f;
    } else if (f < second)
      second = f;
  }
  if (d->heldCount == 1) limit = low * 8.05000019f;
  if (d->heldCount > 1) {
    limit = second * 4.05000019f;
    if (limit > low * 5.4f) limit = low * 5.4f;
  }
  d->ceilings[d->ceilingAt] = limit;
  d->ceilingAt = (d->ceilingAt + 1) % LE_LX_CD_CEILINGS;
}

/* Leaves at most three pitch classes: neighbours first, then the ones that
 * clash most. */
static int cd_reduce(float level[12], bool used[12], int n) {
  static const float kClash[7] = {0,    5,    4, 1.5f,
                                  1.5f, 0.1f, 8}; /* by distance in semitones */
  for (int i = 0; i < 12; i++) {
    int below = (i + 11) % 12, above = (i + 1) % 12;
    if (!used[above]) continue;
    if (used[below] && level[below] < level[i] && level[i] > level[above]) {
      used[below] = used[above] = false;
      level[below] = level[above] = 0;
      n -= 2;
    } else if (level[i] * 0.5f > level[above]) {
      used[above] = false;
      level[above] = 0;
      n--;
    }
  }
  float clash[12] = {0};
  for (int i = 0; i < 12; i++)
    for (int k = 0; used[i] && k < 12; k++)
      if (k != i && used[k]) {
        int far = i > k ? i - k : k - i;
        clash[i] += level[k] * kClash[far > 6 ? 12 - far : far];
      }
  for (; n > 3; n--) {
    int worst = 0;
    float most = used[0] ? clash[0] : 0;
    for (int i = 1; i < 12; i++)
      if (used[i] && clash[i] > most) {
        most = clash[i];
        worst = i;
      }
    used[worst] = false;
    level[worst] = 0;
  }
  return n;
}

/* Names the chord of the held notes. It changes when three frames ask for
 * another one. */
static void cd_name_chord(le_lx_chord_detector* d) {
  static const uint16_t kNotes[11] = {
      0,    0, 0x81,  0x11,  0x09, 0x91,
      0x89, 0, 0x489, 0x491, 0x891}; /* above the root, by type */
  bool used[12];
  int n = 0, root = 0, type = LE_LX_CHORD_NONE;
  memset(d->level, 0, sizeof d->level);
  for (int i = 0; i < d->heldCount; i++)
    d->level[(int)(0.5 + logf(d->held[i].smooth * (1 / 27.5f)) * 17.3123398f) %
             12] += d->held[i].level;
  for (int i = 0; i < 12; i++) {
    used[i] = d->level[i] >= 0.1f;
    if (!used[i]) d->level[i] = 0;
    n += used[i];
  }
  if (n == 4) type = chord_shape(used, &root);
  if (n > 3 && type == LE_LX_CHORD_NONE) n = cd_reduce(d->level, used, n);
  if (n <= 3) type = chord_shape(used, &root);

  int nowRoot = d->word / 3, nowType = LE_LX_CHORD_MAJ + d->word % 3;
  bool added = root == nowRoot && n > 2;
  for (int i = 0; i < 12; i++) added |= used[i] && !d->named[i];
  if (added && type > LE_LX_CHORD_NOTE &&
      !(root == nowRoot && type == nowType)) {
    int other = 0;
    for (int i = 0; i < 12; i++)
      other += (kNotes[type] >> (i + 12 - root) % 12 & 1) &&
               !(kNotes[nowType] >> (i + 12 - nowRoot) % 12 & 1);
    if (other <= 1)
      d->near++;
    else
      d->far++;
  }
  bool same = memcmp(used, d->named, sizeof used) == 0;
  d->steadyFrames = same ? d->steadyFrames + 1 : 0;
  for (int i = 0; i < 12; i++) {
    d->heard[i] = used[i] && d->steadyFrames > 4 ? 1 : d->heard[i] * 0.99f;
    if (d->steadyFrames <= 4 && d->heard[i] < 1.17549435e-38f) d->heard[i] = 0;
  }
  if (d->near > 2 || d->far > 2) {
    if (root != nowRoot ||
        (type != nowType && kChordRank[type] != kChordRank[nowType] &&
         kChordRank[type] > 0)) {
      d->word = chord_word(
          type, root, d->heard[(root + 3) % 12] > d->heard[(root + 4) % 12]);
      memcpy(d->named, used, sizeof used);
    }
    d->near = d->far = d->steadyFrames = 0;
  }
}

static void cd_update_notes(le_lx_chord_detector* d) {
  cd_merge(d);
  cd_follow_held(d);
  cd_separate(d);
}

static void cd_frame(le_lx_chord_detector* d, const le_lx_chord_tables* t,
                     float (*z)[2]) {
  cd_short_spectrum(d, t, z);
  cd_long_spectrum(d, t, z);
  cd_levels(d);
  cd_find_peaks(d);
  cd_thin_peaks(d);
  cd_compare_peaks(d);
  cd_attacks(d);
  cd_score_peaks(d);
  cd_set_ceiling(d);
  cd_find_notes(d);
  cd_tune_held(d);
  cd_update_notes(d);
  cd_next_ceiling(d);
  cd_name_chord(d);
  if (d->sinceDrop) d->sinceDrop--;
}

/* Hears 64 more samples. `z` is room for LE_LX_CD_LONG pairs. */
void le_lx_chord_block(le_lx_chord_detector* d, const le_lx_chord_tables* t,
                       const float* x, float (*z)[2]) {
  cd_input(d, x);
  if (d->quiet > 24000) d->lastPitch = 0;
  d->highest = d->quiet > 0 ? 48000 / (float)d->quiet : 2000;
  for (int i = 0; i < d->heldCount;) {
    if (d->held[i].smooth <= d->highest * 1.04999995f) {
      i++;
      continue;
    }
    cd_drop(d, i);
    d->sinceDrop = 12;
  }
  if (++d->hop == LE_LX_CD_HOP / LE_LX_CD_BLOCK) {
    d->hop = 0;
    cd_frame(d, t, z);
  }
  if (cd_track_pitch(d)) cd_update_notes(d);
}
