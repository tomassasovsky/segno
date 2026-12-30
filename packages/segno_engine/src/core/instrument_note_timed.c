/*
 * instrument_note_timed.c — the note effects that keep time
 * (instrument_note_timed.h).
 */
#include "instrument_note_timed.h"

#include <math.h>
#include <string.h>

#include "le_math.h"

#define KEYS LE_NOTE_KEYS
#define SILENT (-1.0)

/* Two times this close are one, in quarter notes. */
#define SAME 1e-6

/* Where a key an effect is given stands. */
enum {
  AWAY = 0,
  HELD,
  LATCHED, /* let go, and plays on (Hold) */
  DROPPED, /* latched and struck again: held, but it plays no more */
};

float le_note_roll(uint32_t* dice) {
  *dice = *dice * 1664525u + 1013904223u;
  return (float)(*dice >> 8) * 0x1p-24f;
}

static int32_t whole(const le_note_timed* t, int32_t p) { return (int32_t)t->v[p]; }

void le_note_timed_init(le_note_timed* t, int32_t kind, const float* v, uint32_t dice) {
  memset(t, 0, sizeof(*t));
  t->kind = kind;
  t->v = v;
  t->dice = dice;
  le_note_timed_cut(t);
}

void le_note_timed_cut(le_note_timed* t) {
  memset(t->how, AWAY, sizeof(t->how));
  for (int32_t k = 0; k < KEYS; ++k) t->until[k] = SILENT;
  t->len = 0;
}

/* ---- the keys it plays ---- */

static void end_key(le_note_timed* t, int32_t key, le_note_fx_play play, void* to) {
  if (t->until[key] < 0.0) return;
  t->until[key] = SILENT;
  play(to, key, 0.0f);
}

static void end_keys(le_note_timed* t, le_note_fx_play play, void* to) {
  for (int32_t k = 0; k < KEYS; ++k) end_key(t, k, play, to);
}

static void play_key(le_note_timed* t, int32_t key, float velocity, double until,
                     le_note_fx_play play, void* to) {
  end_key(t, key, play, to);
  t->until[key] = until;
  play(to, key, velocity);
}

/* The key that ends next, or -1. */
static int32_t ends_next(const le_note_timed* t) {
  int32_t at = -1;
  for (int32_t k = 0; k < KEYS; ++k) {
    if (t->until[k] >= 0.0 && t->until[k] < INFINITY && (at < 0 || t->until[k] < t->until[at])) {
      at = k;
    }
  }
  return at;
}

/* Whether a finger is on any key. */
static int any_held(const le_note_timed* t) {
  for (int32_t k = 0; k < KEYS; ++k) {
    if (t->how[k] == HELD || t->how[k] == DROPPED) return 1;
  }
  return 0;
}

/* ---- Note Length ---- */

/* In quarter notes; 0: it plays nothing. */
static double length_of(const le_note_timed* t, const le_note_time* time) {
  static const double kLengths[] = {0.0,       1.0 / 16.0, 1.0 / 12.0, 1.0 / 8.0, 1.0 / 6.0,
                                    1.0 / 4.0, 1.0 / 3.0,  1.0 / 2.0,  2.0 / 3.0, 1.0};
  const int sync = whole(t, LE_NFX_LENGTH_SYNC);
  const double full = sync ? kLengths[whole(t, LE_NFX_LENGTH_BEATS)]
                           : (double)t->v[LE_NFX_LENGTH_TIME] * 0.001 * time->second;
  if (full == 0.0) return 0.0;
  const double length = full * (double)t->v[LE_NFX_LENGTH_GATE] * 0.01;
  return length < 0.01 ? 0.005 : length;
}

static void length_on(le_note_timed* t, const le_note_time* time, int32_t key, float velocity,
                      le_note_fx_play play, void* to) {
  const int first = !any_held(t);
  if (first) t->fresh = 1;
  t->how[key] = HELD;
  t->velocity[key] = velocity;
  t->since[key] = time->now;
  if (whole(t, LE_NFX_LENGTH_TRIGGER) == 1) return;
  const int latch = whole(t, LE_NFX_LENGTH_LATCH);
  if (first && latch) end_keys(t, play, to);
  const double length = length_of(t, time);
  if (length == 0.0) return;
  play_key(t, key, velocity, latch ? INFINITY : time->now + length, play, to);
}

/* The velocity a key let go plays at: less the longer it was held, and by
 * Balance the one it is let go at, which nothing here says: the middle. */
static float let_go_velocity(const le_note_timed* t, const le_note_time* time, int32_t key) {
  float v = t->velocity[key];
  const float decay = t->v[LE_NFX_LENGTH_DECAY];
  if (decay < 60000.0f) {
    const float held = (float)((time->now - t->since[key]) / time->second);
    const float sooner = 1.0f - t->v[LE_NFX_LENGTH_KEY_SCALE] * (float)(key - 64) / 64.0f;
    v *= le_expf(-9.6709f * held * sooner / (decay * 0.001f));
  }
  const float balance = t->v[LE_NFX_LENGTH_BALANCE] * 0.01f;
  return fminf(fmaxf(v * (1.0f - balance) + 64.0f * balance, 1.0f), 127.0f);
}

static void length_off(le_note_timed* t, const le_note_time* time, int32_t key,
                       le_note_fx_play play, void* to) {
  if (t->how[key] != HELD) return;
  t->how[key] = AWAY;
  if (whole(t, LE_NFX_LENGTH_TRIGGER) == 0) return;
  const int latch = whole(t, LE_NFX_LENGTH_LATCH);
  if (t->fresh && latch) end_keys(t, play, to);
  t->fresh = 0;
  const double length = length_of(t, time);
  if (length == 0.0) return;
  play_key(t, key, let_go_velocity(t, time, key), latch ? INFINITY : time->now + length, play, to);
}

/* ---- the Arpeggiator's order ---- */

/* The keys it plays, from the lowest up. */
static int32_t playing(const le_note_timed* t, uint8_t* up) {
  int32_t n = 0;
  for (int32_t k = 0; k < KEYS; ++k) {
    if (t->how[k] == HELD || t->how[k] == LATCHED) up[n++] = (uint8_t)k;
  }
  return n;
}

static void add_key(le_note_timed* t, uint8_t key) { t->pattern[t->len++] = key; }

/* The pattern so far, back again without the `ends` steps at either end, each
 * step `of` keys. */
static void mirror(le_note_timed* t, int32_t ends, int32_t of) {
  for (int32_t i = t->len / of - 1 - ends; i >= ends; --i) {
    for (int32_t j = 0; j < of; ++j) add_key(t, t->pattern[i * of + j]);
  }
}

static void shuffle(le_note_timed* t) {
  for (int32_t i = t->len - 1; i > 0; --i) {
    const int32_t j = (int32_t)(le_note_roll(&t->dice) * (float)(i + 1));
    const uint8_t was = t->pattern[i];
    t->pattern[i] = t->pattern[j];
    t->pattern[j] = was;
  }
}

/* The outer keys first, in turns from either end. */
static void inwards(le_note_timed* t, const uint8_t* up, int32_t n) {
  for (int32_t i = 0; i < n; ++i) add_key(t, up[i % 2 == 0 ? i / 2 : n - 1 - i / 2]);
}

static void in_order_struck(le_note_timed* t, const uint8_t* up, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    int32_t at = t->len++;
    for (; at > 0 && t->turn[t->pattern[at - 1]] > t->turn[up[i]]; --at) {
      t->pattern[at] = t->pattern[at - 1];
    }
    t->pattern[at] = up[i];
  }
}

static void build(le_note_timed* t) {
  uint8_t up[KEYS];
  const int32_t n = playing(t, up);
  const int32_t mode = whole(t, LE_NFX_ARP_MODE);
  t->len = 0;
  switch (mode) {
    case 1: /* Down, */
    case 3: /* and up without its ends, */
    case 5: /* or with them */
      for (int32_t i = n - 1; i >= 0; --i) add_key(t, up[i]);
      if (mode > 1) mirror(t, mode == 3, 1);
      break;
    case 6: /* Converge, and Diverge after it */
    case 8:
      inwards(t, up, n);
      if (mode == 8) mirror(t, 1, 1);
      break;
    case 7: { /* Diverge: from the middle out */
      const int32_t middle = n / 2;
      for (int32_t i = 0; i < n; ++i) {
        add_key(t, up[i % 2 == 0 ? middle + i / 2 : middle - 1 - i / 2]);
      }
      break;
    }
    case 9: /* each with the highest after it */
    case 10:
      for (int32_t i = 0; i < n - 1; ++i) {
        add_key(t, up[i]);
        add_key(t, up[n - 1]);
      }
      break;
    case 11: /* each with the lowest before it */
    case 12:
      for (int32_t i = 1; i < n; ++i) {
        add_key(t, up[0]);
        add_key(t, up[i]);
      }
      break;
    case 13: in_order_struck(t, up, n); break;
    default: /* Up, a chord, and what chance picks from */
      for (int32_t i = 0; i < n; ++i) add_key(t, up[i]);
      if (mode == 2 || mode == 4) mirror(t, mode == 2, 1);
      if (mode >= 16) shuffle(t);
      break;
  }
  if (mode == 10 || mode == 12) mirror(t, 1, 2);
  if (t->len == 0 && n == 1) add_key(t, up[0]);
}

/* ---- the Arpeggiator's time ---- */

static double step_of(const le_note_timed* t, const le_note_time* time) {
  static const double kSteps[] = {1.0 / 32.0, 1.0 / 24.0, 1.0 / 16.0, 1.0 / 12.0, 1.0 / 8.0,
                                  1.0 / 6.0,  1.0 / 4.0,  1.0 / 3.0,  1.0 / 2.0,  2.0 / 3.0,
                                  1.0,        4.0 / 3.0,  2.0,        4.0};
  if (whole(t, LE_NFX_ARP_SYNC)) return kSteps[whole(t, LE_NFX_ARP_RATE)];
  return (double)t->v[LE_NFX_ARP_TIME] * 0.001 * time->second;
}

/* How long the pattern goes on before it starts again. */
static double again_after(const le_note_timed* t, const le_note_time* time) {
  static const double kBeats[] = {0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 3.5, 0.0, 4.5, 5.0};
  static const double kBars[] = {1.5, 2.0, 3.0, 4.0};
  const int32_t i = whole(t, LE_NFX_ARP_RESTART_BEATS);
  return i == 8 ? time->bar : i < 11 ? kBeats[i] : kBars[i - 11] * time->bar;
}

/* The first multiple of `every` from `top` at or after `at`, or with `past`
 * the first after it. */
static double multiple(double top, double every, double at, int past) {
  const double n = (at - top) / every;
  return top + every * (past ? floor(n + SAME) + 1.0 : ceil(n - SAME));
}

/* `at` after the song's beats have moved by `by`: the multiple next to it. */
static double moved(double at, double every, double by, double now) {
  at += by - every * round(by / every);
  return at < now - SAME ? at + every : at;
}

static int synced(const le_note_timed* t) { return whole(t, LE_NFX_ARP_SYNC); }

void le_note_timed_follow(le_note_timed* t, const le_note_time* time) {
  if (t->len == 0) return;
  if (!time->grid) {
    t->alone = 1;
    return;
  }
  if (t->alone) {
    /* the song starts, and so do its beats: the first may be now */
    t->alone = 0;
    t->top = time->top;
    if (synced(t)) t->next = multiple(t->top, step_of(t, time), time->now, 0);
    t->again = multiple(t->top, again_after(t, time), time->now, 1);
    return;
  }
  if (fabs(time->top - t->top) < SAME) return;
  const double by = time->top - t->top;
  t->top = time->top;
  if (synced(t)) t->next = moved(t->next, step_of(t, time), by, time->now);
  t->again = moved(t->again, again_after(t, time), by, time->now);
}

/* Back to before the first step. */
static void restart(le_note_timed* t) {
  t->index = -1;
  t->octave = t->repeats = 0;
}

static void start(le_note_timed* t, const le_note_time* time) {
  restart(t);
  t->last = -1;
  t->ramp = time->now;
  t->alone = !time->grid;
  t->top = time->grid ? time->top : time->now;
  t->next = synced(t) ? multiple(t->top, step_of(t, time), time->now, 0) : time->now;
  t->again = multiple(t->top, again_after(t, time), time->now, 1);
}

/* ---- the Arpeggiator ---- */

/* Where in the pattern the step it is at plays. */
static int32_t place(const le_note_timed* t) {
  const int32_t at = (t->index + whole(t, LE_NFX_ARP_OFFSET)) % t->len;
  return at < 0 ? at + t->len : at;
}

static void arp_on(le_note_timed* t, const le_note_time* time, int32_t key, float velocity) {
  if (!any_held(t)) memset(t->how, AWAY, sizeof(t->how));
  const int was = t->how[key];
  if (was == DROPPED) return;
  t->how[key] = was == LATCHED ? DROPPED : HELD;
  t->velocity[key] = velocity;
  t->since[key] = time->now;
  t->turn[key] = ++t->strikes;
  build(t);
  if (was != AWAY) return;
  uint8_t up[KEYS];
  if (playing(t, up) == 1) {
    start(t, time);
  } else if (whole(t, LE_NFX_ARP_RESTART) == 1) {
    restart(t);
    if (whole(t, LE_NFX_ARP_VELOCITY_RESTART)) t->ramp = time->now;
  }
}

static void arp_off(le_note_timed* t, int32_t key) {
  const int was = t->how[key];
  if (was == AWAY || was == LATCHED) return;
  t->how[key] = AWAY;
  if (was == DROPPED) return;
  if (whole(t, LE_NFX_ARP_HOLD)) {
    t->how[key] = LATCHED;
    return;
  }
  /* the key it is at, Offset aside, goes: the one after it is next */
  if (t->index >= 0 && t->index < t->len && t->pattern[t->index] == key) {
    t->index = t->index > 0 ? t->index - 1 : t->len - 1;
  }
  build(t);
}

/* On to the next step. */
static void advance(le_note_timed* t, const le_note_time* time) {
  const int32_t mode = whole(t, LE_NFX_ARP_MODE), octaves = whole(t, LE_NFX_ARP_OCTAVES);
  if (whole(t, LE_NFX_ARP_RESTART) == 2 && time->now >= t->again - SAME) {
    restart(t);
    if (mode == 17) shuffle(t);
    if (whole(t, LE_NFX_ARP_VELOCITY_RESTART)) t->ramp = time->now;
    t->again = multiple(t->top, again_after(t, time), time->now, 1);
  }
  if (mode == 15) {
    const int32_t some = octaves + (whole(t, LE_NFX_ARP_FEWER_OCTAVES) ? 0 : 1);
    t->index = (int32_t)(le_note_roll(&t->dice) * (float)t->len);
    t->octave = (int32_t)(le_note_roll(&t->dice) * (float)some);
    return;
  }
  if (++t->index < (mode == 14 ? 1 : t->len)) return;
  t->index = 0;
  if (++t->octave > octaves) {
    t->octave = 0;
    t->repeats++;
  }
  if (mode == 16) {
    shuffle(t);
    /* no key twice in a row */
    if (t->len > 1 && t->pattern[0] == t->last) {
      const int32_t other = 1 + (int32_t)(le_note_roll(&t->dice) * (float)(t->len - 1));
      t->pattern[0] = t->pattern[other];
      t->pattern[other] = (uint8_t)t->last;
    }
  }
}

/* `key` moved by the octave it is in: by semitones, or by steps of a major or
 * minor scale. */
static int32_t transposed(const le_note_timed* t, int32_t key) {
  static const int32_t kSteps[7] = {2, 2, 1, 2, 2, 2, 1};
  static const int32_t kMajor[12] = {0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6};
  static const int32_t kMinor[12] = {0, 0, 1, 2, 2, 3, 3, 4, 5, 5, 6, 6};
  const int32_t scale = whole(t, LE_NFX_ARP_SCALE);
  int32_t by = whole(t, LE_NFX_ARP_DISTANCE) * t->octave;
  if (scale == 0) {
    key += by;
  } else {
    const int32_t tone = (key + 12 - whole(t, LE_NFX_ARP_KEY)) % 12;
    int32_t at = scale == 1 ? kMajor[tone] : 5 + kMinor[tone];
    for (; by > 0; --by) key += kSteps[at++ % 7];
    for (at += 700; by < 0; ++by) key -= kSteps[--at % 7];
  }
  while (key > 127) key -= 12;
  while (key < 0) key += 12;
  return key;
}

/* The velocity of a key at this step, on its way to the target. */
static float ramped(const le_note_timed* t, const le_note_time* time, int32_t key) {
  const float v = t->velocity[key];
  if (!whole(t, LE_NFX_ARP_VELOCITY)) return v;
  const float target = t->v[LE_NFX_ARP_TARGET];
  const double from = t->ramp > t->since[key] ? t->ramp : t->since[key];
  const double gone = (time->now - from) / time->second * 1000.0 / t->v[LE_NFX_ARP_DECAY];
  return gone >= 1.0 ? target : v - (float)gone * (v - target);
}

static void arp_step(le_note_timed* t, const le_note_time* time, double late, le_note_fx_play play,
                     void* to) {
  const double step = step_of(t, time);
  advance(t, time);
  /* off the beat, each step is measured from the frame the last one played at */
  t->next = time->now + step + (synced(t) ? 0.0 : late);
  const int32_t repeats = whole(t, LE_NFX_ARP_REPEATS);
  if (repeats > 0 && t->repeats >= repeats) return;
  /* a full gate ends just before the next step */
  double gate = fmin((double)t->v[LE_NFX_ARP_GATE], 199.99);
  if (gate == 100.0) gate = 99.99;
  const double until = time->now + fmax(step * gate * 0.01, 0.01);
  const int chord = whole(t, LE_NFX_ARP_MODE) == 14;
  const int32_t first = chord ? 0 : place(t), end = chord ? t->len : first + 1;
  for (int32_t i = first; i < end; ++i) {
    const int32_t key = t->pattern[i];
    const float velocity = ramped(t, time, key);
    t->last = key;
    if (velocity >= 1.0f) play_key(t, transposed(t, key), velocity, until, play, to);
  }
}

/* ---- either ---- */

void le_note_timed_on(le_note_timed* t, const le_note_time* time, int32_t key, float velocity,
                      le_note_fx_play play, void* to) {
  if (t->kind == LE_NOTE_FX_ARPEGGIATOR) arp_on(t, time, key, velocity);
  else length_on(t, time, key, velocity, play, to);
}

void le_note_timed_off(le_note_timed* t, const le_note_time* time, int32_t key,
                       le_note_fx_play play, void* to) {
  if (t->kind != LE_NOTE_FX_ARPEGGIATOR) {
    length_off(t, time, key, play, to);
    return;
  }
  /* let go at the instant it was struck, with a step due then: it is heard */
  const int tapped = t->how[key] == HELD && t->since[key] == time->now;
  if (tapped && t->next <= time->now + SAME) arp_step(t, time, 0.0, play, to);
  arp_off(t, key);
}

double le_note_timed_next(const le_note_timed* t) {
  const int32_t end = ends_next(t);
  const double step = t->len > 0 ? t->next : INFINITY;
  return end >= 0 && t->until[end] <= step ? t->until[end] : step;
}

void le_note_timed_fire(le_note_timed* t, const le_note_time* time, double late,
                        le_note_fx_play play, void* to) {
  const int32_t end = ends_next(t);
  if (end >= 0 && (t->len == 0 || t->until[end] <= t->next)) end_key(t, end, play, to);
  else if (t->len > 0) arp_step(t, time, late, play, to);
}
