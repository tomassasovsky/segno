/*
 * instrument_note_fx.c — the note effects of a rack's chain
 * (instrument_note_fx.h).
 */
#include "instrument_note_fx.h"

#include <math.h>
#include <stdatomic.h>
#include <stddef.h>

#include "le_math.h"
#include "rt_alloc.h"

#define MAX_PARAMS LE_NOTE_FX_MAX_PARAMS

typedef struct note_fx {
  int32_t kind;
  float v[MAX_PARAMS];
  /* Random: the last note it was given, and where Alternate stands */
  int32_t last, step, sign;
} note_fx;

/* The most keys the effects hold at once; one struck past them does not
 * play. */
#define HELD_MAX 128

/* The most times a note is given to an effect, or past the last one, before the
 * rest of it is dropped: Chords in series multiply. */
#define PASSES_MAX 1024

/* The most things those that keep time do at once; the rest waits for the next
 * frame. */
#define DUE_MAX 256

typedef struct held_key {
  uint32_t origin;
  int32_t key;
} held_key;

/* The effects up to one that keeps time, which plays into the next stage, or
 * up to the instrument. */
typedef struct stage {
  int32_t first, end;
  int alone; /* whether a key that comes out has one holder, the last */
  int32_t held_n;
  held_key held[HELD_MAX];
  le_note_timed* timed; /* what comes out goes to it; NULL: to the instrument */
} stage;

struct le_note_fx {
  int32_t count;
  uint32_t dice;
  note_fx fx[LE_NOTE_FX_MAX];
  int32_t stages;
  stage stage[LE_NOTE_FX_MAX + 1];
  le_note_timed timed[]; /* stages - 1 of them */
};

/* ---- the parameters ---- */

typedef struct span {
  float lo, hi;
  int whole;
} span;

int32_t le_note_fx_params(int32_t kind) {
  switch (kind) {
    case LE_NOTE_FX_VELOCITY: return LE_NFX_VEL_PARAMS;
    case LE_NOTE_FX_CHORD: return LE_NFX_CHORD_PARAMS;
    case LE_NOTE_FX_PITCH: return LE_NFX_PITCH_PARAMS;
    case LE_NOTE_FX_SCALE: return LE_NFX_SCALE_PARAMS;
    case LE_NOTE_FX_RANDOM: return LE_NFX_RANDOM_PARAMS;
    case LE_NOTE_FX_ARPEGGIATOR: return LE_NFX_ARP_PARAMS;
    case LE_NOTE_FX_LENGTH: return LE_NFX_LENGTH_PARAMS;
    default: return -1;
  }
}

static int keeps_time(int32_t kind) {
  return kind == LE_NOTE_FX_ARPEGGIATOR || kind == LE_NOTE_FX_LENGTH;
}

static span arp_span(int32_t p) {
  switch (p) {
    case LE_NFX_ARP_MODE: return (span){0.0f, 17.0f, 1};
    case LE_NFX_ARP_OFFSET: return (span){-8.0f, 8.0f, 1};
    case LE_NFX_ARP_REPEATS: return (span){0.0f, 16.0f, 1};
    case LE_NFX_ARP_RATE: return (span){0.0f, 13.0f, 1};
    case LE_NFX_ARP_TIME: return (span){10.0f, 1000.0f, 0};
    case LE_NFX_ARP_GATE: return (span){1.0f, 200.0f, 0};
    case LE_NFX_ARP_RESTART:
    case LE_NFX_ARP_SCALE: return (span){0.0f, 2.0f, 1};
    case LE_NFX_ARP_RESTART_BEATS: return (span){0.0f, 14.0f, 1};
    case LE_NFX_ARP_KEY: return (span){0.0f, 11.0f, 1};
    case LE_NFX_ARP_OCTAVES: return (span){0.0f, 8.0f, 1};
    case LE_NFX_ARP_DISTANCE: return (span){-24.0f, 24.0f, 1};
    case LE_NFX_ARP_DECAY: return (span){10.0f, 60000.0f, 0};
    case LE_NFX_ARP_TARGET: return (span){0.0f, 127.0f, 0};
    default: return (span){0.0f, 1.0f, 1};
  }
}

static span length_span(int32_t p) {
  switch (p) {
    case LE_NFX_LENGTH_BEATS: return (span){0.0f, 9.0f, 1};
    case LE_NFX_LENGTH_TIME:
    case LE_NFX_LENGTH_DECAY: return (span){10.0f, 60000.0f, 0};
    case LE_NFX_LENGTH_GATE: return (span){1.0f, 200.0f, 0};
    case LE_NFX_LENGTH_BALANCE: return (span){0.0f, 100.0f, 0};
    case LE_NFX_LENGTH_KEY_SCALE: return (span){-1.0f, 1.0f, 0};
    default: return (span){0.0f, 1.0f, 1};
  }
}

static span span_of(int32_t kind, int32_t p) {
  const span key = {0.0f, 127.0f, 1}, one = {0.0f, 1.0f, 0}, each_way = {-1.0f, 1.0f, 0};
  switch (kind) {
    case LE_NOTE_FX_VELOCITY:
      if (p <= LE_NFX_VEL_COMPAND) return each_way;
      if (p == LE_NFX_VEL_MODE) return (span){0.0f, 2.0f, 1};
      return (span){0.0f, 127.0f, 0};
    case LE_NOTE_FX_CHORD:
      if (p < LE_NFX_CHORD_VELOCITY_1) return (span){-36.0f, 36.0f, 1};
      if (p < LE_NFX_CHORD_CHANCE_1) return (span){0.01f, 2.0f, 0};
      return one;
    case LE_NOTE_FX_PITCH:
      if (p == LE_NFX_PITCH_PITCH) return (span){-128.0f, 128.0f, 1};
      if (p == LE_NFX_PITCH_MODE) return (span){0.0f, 2.0f, 1};
      return key;
    case LE_NOTE_FX_SCALE:
      if (p == LE_NFX_SCALE_BASE) return (span){0.0f, 11.0f, 1};
      if (p == LE_NFX_SCALE_TRANSPOSE) return (span){-36.0f, 36.0f, 1};
      if (p == LE_NFX_SCALE_FOLD) return (span){0.0f, 1.0f, 1};
      if (p == LE_NFX_SCALE_RANGE) return (span){0.0f, 128.0f, 1};
      if (p >= LE_NFX_SCALE_NOTE_0) return (span){-1.0f, 12.0f, 1};
      return key;
    case LE_NOTE_FX_ARPEGGIATOR: return arp_span(p);
    case LE_NOTE_FX_LENGTH: return length_span(p);
    default:
      if (p == LE_NFX_RANDOM_CHANCE) return one;
      if (p == LE_NFX_RANDOM_SIGN) return (span){0.0f, 2.0f, 1};
      if (p == LE_NFX_RANDOM_ALTERNATE) return (span){0.0f, 1.0f, 1};
      return (span){1.0f, 24.0f, 1};
  }
}

/* A start for the next chain's random choices, unlike every other's. */
static uint32_t next_dice(void) {
  static _Atomic uint32_t built;
  uint32_t x = (atomic_fetch_add(&built, 1u) + 1u) * 0x9e3779b9u;
  x = (x ^ (x >> 16)) * 0x85ebca6bu;
  x = (x ^ (x >> 13)) * 0xc2b2ae35u;
  return x ^ (x >> 16);
}

int32_t le_note_fx_new(const int32_t* effects, int32_t count, const float* values,
                       le_note_fx** out) {
  *out = NULL;
  if (count < 0 || count > LE_NOTE_FX_MAX) return LE_ERR_INVALID;
  if (count == 0) return LE_OK;
  if (effects == NULL || values == NULL) return LE_ERR_INVALID;
  int32_t timed = 0;
  for (int32_t i = 0; i < count; ++i) timed += keeps_time(effects[i]);
  le_note_fx* fx = (le_note_fx*)le_rt_alloc_prefaulted(sizeof(le_note_fx) +
                                                       (size_t)timed * sizeof(le_note_timed));
  if (fx == NULL) return LE_ERR_CAPACITY;
  fx->count = count;
  fx->stages = 1;
  fx->dice = next_dice();
  for (int32_t i = 0; i < count; ++i) {
    note_fx* f = &fx->fx[i];
    f->kind = effects[i];
    f->last = -1;
    const int32_t params = le_note_fx_params(f->kind);
    int bad = params < 0;
    for (int32_t p = 0; p < params; ++p) {
      const span s = span_of(f->kind, p);
      const float v = *values++;
      bad |= v != v;
      f->v[p] = fminf(fmaxf(v, s.lo), s.hi);
      if (s.whole) f->v[p] = floorf(f->v[p] + 0.5f);
    }
    if (bad) {
      le_note_fx_free(fx);
      return LE_ERR_INVALID;
    }
    stage* s = &fx->stage[fx->stages - 1];
    if (keeps_time(f->kind)) {
      s->timed = &fx->timed[fx->stages - 1];
      le_note_timed_init(s->timed, f->kind, f->v, next_dice());
      s = &fx->stage[fx->stages++];
      s->first = i + 1;
    }
    s->end = i + 1;
    s->alone |= f->kind == LE_NOTE_FX_SCALE ||
                (f->kind == LE_NOTE_FX_PITCH && f->v[LE_NFX_PITCH_MODE] > 0.0f);
  }
  *out = fx;
  return LE_OK;
}

void le_note_fx_free(le_note_fx* fx) { le_rt_free(fx); }

/* ---- the notes ---- */

/* One note played, or one thing done in time, and all that comes of it. */
typedef struct event {
  le_note_fx* fx;
  const le_note_out* out;
  int32_t left; /* of PASSES_MAX */
} event;

/* A note on its way through stage `at`. */
typedef struct passage {
  event* e;
  le_note_fx* fx;
  int32_t at;
  uint32_t origin;
} passage;

/* Where what comes out of an effect that keeps time goes: stage `at`. */
typedef struct onward {
  event* e;
  int32_t at;
} onward;

static void pass(passage* p, int32_t at, int32_t note, float velocity);

static float roll(le_note_fx* fx) { return le_note_roll(&fx->dice); }

static int32_t whole(const note_fx* f, int32_t p) { return (int32_t)f->v[p]; }

/* What a curve setting, -1..1, raises a level to. */
static float bent(float setting) {
  return setting >= 0.0f ? 1.0f + 3.0f * setting : 1.0f / (1.0f - 3.0f * setting);
}

/* The velocity that comes out of a Velocity, 0 for no note. */
static float velocity_through(le_note_fx* fx, const note_fx* f, float velocity) {
  const float least = f->v[LE_NFX_VEL_MIN_OUT], most = f->v[LE_NFX_VEL_MAX_OUT];
  const float lowest = f->v[LE_NFX_VEL_LOWEST];
  const float highest = fminf(lowest + f->v[LE_NFX_VEL_RANGE], 127.0f);
  float x;
  if (highest - lowest > 0.1f) x = (velocity - lowest) * 127.0f / (highest - lowest);
  else x = velocity > highest + 0.05f ? 128.0f : velocity < highest - 0.05f ? -1.0f : 63.0f;
  float y = most;
  if (whole(f, LE_NFX_VEL_MODE) != 2) {
    if (whole(f, LE_NFX_VEL_MODE) == 1 && (x < 1.0f || x > 127.0f)) return 0.0f;
    y = 128.0f * le_powf(fmaxf(x, 0.0f) / 128.0f, bent(-f->v[LE_NFX_VEL_DRIVE]));
    const float away = le_powf(fabsf(y - 64.0f) / 64.0f, bent(-f->v[LE_NFX_VEL_COMPAND]));
    y = fminf(fmaxf(y >= 64.0f ? 64.0f + 64.0f * away : 64.0f - 64.0f * away, 1.0f), 127.0f);
    y = least + y * (most - least) / 127.0f;
  }
  const float random = f->v[LE_NFX_VEL_RANDOM];
  if (random > 0.1f) y = fminf(fmaxf(y + (2.0f * roll(fx) - 1.0f) * random, 1.0f), 127.0f);
  return y < 1.0f ? 0.0f : y;
}

/* The note, then each of its others that it does not have yet. */
static void chord_through(passage* p, int32_t at, int32_t note, float velocity) {
  const note_fx* f = &p->fx->fx[at];
  pass(p, at + 1, note, velocity);
  for (int32_t i = 0; i < 6; ++i) {
    const int32_t shift = whole(f, LE_NFX_CHORD_SHIFT_1 + i);
    int has = shift == 0;
    for (int32_t j = 0; j < i; ++j) has |= whole(f, LE_NFX_CHORD_SHIFT_1 + j) == shift;
    const float chance = f->v[LE_NFX_CHORD_CHANCE_1 + i];
    if (has || note + shift < 0 || note + shift > 127) continue;
    if (chance < 1.0f && roll(p->fx) >= chance) continue;
    const float v = velocity * f->v[LE_NFX_CHORD_VELOCITY_1 + i];
    pass(p, at + 1, note + shift, fminf(fmaxf(v, 1.0f), 127.0f));
  }
}

/* The key that comes out of a Pitch, -1 for none. */
static int32_t pitch_through(const note_fx* f, int32_t note) {
  const int32_t lowest = whole(f, LE_NFX_PITCH_LOWEST), range = whole(f, LE_NFX_PITCH_RANGE);
  const int32_t mode = whole(f, LE_NFX_PITCH_MODE);
  if (mode == 0 && (note < lowest || note > lowest + range)) return -1;
  int32_t to = note + whole(f, LE_NFX_PITCH_PITCH);
  if (mode == 1) {
    to = (to - lowest) % (range + 1);
    to += lowest + (to < 0 ? range + 1 : 0);
  } else if (mode == 2) {
    to = to < lowest ? lowest : to > lowest + range ? lowest + range : to;
  }
  return to < 0 ? 0 : to > 127 ? 127 : to;
}

/* The key that comes out of a Scale, -1 for none. */
static int32_t scale_through(const note_fx* f, int32_t note) {
  const int32_t lowest = whole(f, LE_NFX_SCALE_LOWEST), base = whole(f, LE_NFX_SCALE_BASE);
  if (note < lowest || note > lowest + whole(f, LE_NFX_SCALE_RANGE)) return note;
  const int32_t degree = (note - base + 12) % 12;
  const int32_t map = whole(f, LE_NFX_SCALE_NOTE_0 + degree);
  if (map < 0) return -1;
  int32_t to = note - degree + map;
  if (whole(f, LE_NFX_SCALE_FOLD)) to += to - note > 6 ? -12 : to - note < -6 ? 12 : 0;
  to += whole(f, LE_NFX_SCALE_TRANSPOSE);
  return to < 0 || to > 127 ? -1 : to;
}

/* The key that comes out of a Random. */
static int32_t random_through(le_note_fx* fx, note_fx* f, int32_t note) {
  const float chance = f->v[LE_NFX_RANDOM_CHANCE];
  if (chance <= 0.0f || roll(fx) > chance) return note;
  const int32_t choices = whole(f, LE_NFX_RANDOM_CHOICES), way = whole(f, LE_NFX_RANDOM_SIGN);
  if (whole(f, LE_NFX_RANDOM_ALTERNATE)) {
    if (f->last != note) {
      f->step = 0;
      f->sign = 0;
    } else if (++f->step >= choices) {
      f->step = 0;
      f->sign ^= 1;
    }
    f->last = note;
  } else {
    f->step = (int32_t)(roll(fx) * (float)choices) + 1;
    f->sign = roll(fx) >= 0.5f;
  }
  const int32_t by = whole(f, LE_NFX_RANDOM_SCALE) * f->step;
  const int32_t to = way == 1 || (way == 2 && f->sign) ? note - by : note + by;
  return to < 0 ? 0 : to > 127 ? 127 : to;
}

/* What comes out of an effect that keeps time: there a key is its own
 * origin. */
static void play_on(void* to, int32_t key, float velocity);

/* A key out of a stage, struck or let go. */
static void leave(event* e, int32_t at, int32_t key, float velocity) {
  le_note_timed* t = e->fx->stage[at].timed;
  if (t == NULL) {
    e->out->play(e->out->to, key, velocity);
    return;
  }
  onward to = {e, at + 1};
  if (velocity > 0.0f) le_note_timed_on(t, e->out->time, key, velocity, play_on, &to);
  else le_note_timed_off(t, e->out->time, key, play_on, &to);
}

/* A key past a stage's last effect: its holder is written down, and it
 * plays. */
static void come_out(passage* p, int32_t key, float velocity) {
  stage* s = &p->fx->stage[p->at];
  if (s->alone) {
    int32_t kept = 0;
    for (int32_t i = 0; i < s->held_n; ++i) {
      if (s->held[i].key == key) leave(p->e, p->at, key, 0.0f);
      else s->held[kept++] = s->held[i];
    }
    s->held_n = kept;
  }
  if (s->held_n == HELD_MAX) return;
  s->held[s->held_n++] = (held_key){p->origin, key};
  leave(p->e, p->at, key, velocity);
}

/* Gives a note to effect `at`, and past the stage's last one to what follows
 * it. */
static void pass(passage* p, int32_t at, int32_t note, float velocity) {
  if (p->e->left == 0) return;
  p->e->left--;
  if (at == p->fx->stage[p->at].end) {
    come_out(p, note, velocity);
    return;
  }
  note_fx* f = &p->fx->fx[at];
  switch (f->kind) {
    case LE_NOTE_FX_VELOCITY: velocity = velocity_through(p->fx, f, velocity); break;
    case LE_NOTE_FX_CHORD: chord_through(p, at, note, velocity); return;
    case LE_NOTE_FX_PITCH: note = pitch_through(f, note); break;
    case LE_NOTE_FX_SCALE: note = scale_through(f, note); break;
    default: note = random_through(p->fx, f, note); break;
  }
  if (note >= 0 && velocity > 0.0f) pass(p, at + 1, note, velocity);
}

/* Lets go of the keys of stage `at` whose holder's `mask` bits are `value`. */
static void release(event* e, int32_t at, uint32_t mask, uint32_t value) {
  stage* s = &e->fx->stage[at];
  int32_t kept = 0;
  for (int32_t i = 0; i < s->held_n; ++i) {
    if ((s->held[i].origin & mask) == value) leave(e, at, s->held[i].key, 0.0f);
    else s->held[kept++] = s->held[i];
  }
  s->held_n = kept;
}

static void strike(event* e, int32_t at, uint32_t origin, int32_t note, float velocity) {
  passage p = {e, e->fx, at, origin};
  pass(&p, e->fx->stage[at].first, note, velocity);
}

static void play_on(void* to, int32_t key, float velocity) {
  const onward* o = (const onward*)to;
  if (velocity > 0.0f) strike(o->e, o->at, (uint32_t)key, key, velocity);
  else release(o->e, o->at, UINT32_MAX, (uint32_t)key);
}

void le_note_fx_off_matching(le_note_fx* fx, uint32_t mask, uint32_t value,
                             const le_note_out* out) {
  event e = {fx, out, PASSES_MAX};
  release(&e, 0, mask, value);
}

void le_note_fx_off(le_note_fx* fx, uint32_t origin, const le_note_out* out) {
  le_note_fx_off_matching(fx, UINT32_MAX, origin, out);
}

int le_note_fx_held(const le_note_fx* fx, uint32_t origin) {
  const stage* s = &fx->stage[0];
  for (int32_t i = 0; i < s->held_n; ++i) {
    if (s->held[i].origin == origin) return 1;
  }
  return 0;
}

void le_note_fx_cut(le_note_fx* fx) {
  for (int32_t i = 0; i < fx->stages; ++i) {
    fx->stage[i].held_n = 0;
    if (fx->stage[i].timed != NULL) le_note_timed_cut(fx->stage[i].timed);
  }
}

void le_note_fx_note(le_note_fx* fx, uint32_t origin, int32_t note, float velocity, int chord,
                     const le_note_out* out) {
  if (!chord) le_note_fx_off(fx, origin, out);
  event e = {fx, out, PASSES_MAX};
  strike(&e, 0, origin, note, velocity);
}

/* ---- in time ---- */

int le_note_fx_keeps_time(const le_note_fx* fx) { return fx->stages > 1; }

/* The stage whose effect that keeps time does something next, and when. */
static int32_t next_due(const le_note_fx* fx, double* when) {
  int32_t at = -1;
  *when = INFINITY;
  for (int32_t i = 0; i < fx->stages - 1; ++i) {
    const double next = le_note_timed_next(fx->stage[i].timed);
    if (next < *when) {
      *when = next;
      at = i;
    }
  }
  return at;
}

int le_note_fx_waits(const le_note_fx* fx) {
  double when;
  return next_due(fx, &when) >= 0;
}

int32_t le_note_fx_run(le_note_fx* fx, int32_t frames, const le_note_out* out) {
  for (int32_t i = 0; i < fx->stages - 1; ++i) {
    le_note_timed_follow(fx->stage[i].timed, out->time);
  }
  for (int32_t n = 0; n < DUE_MAX; ++n) {
    double when;
    const int32_t at = next_due(fx, &when);
    if (at < 0) return frames;
    /* at the first frame that is not before it */
    const double after = ceil((when - out->time->now) / out->time->frame - 1e-3);
    if (after > 0.0) return after < (double)frames ? (int32_t)after : frames;
    le_note_time time = *out->time;
    time.now = when;
    const le_note_out then = {&time, out->play, out->to};
    event e = {fx, &then, PASSES_MAX};
    onward to = {&e, at + 1};
    const double late = fmax(out->time->now - when, 0.0);
    le_note_timed_fire(fx->stage[at].timed, &time, late, play_on, &to);
  }
  return 1;
}
