/*
 * instrument_budget.c — the notes of the instruments fit the time they have
 * (instrument_budget.h).
 */
#include "instrument_budget.h"

#include <math.h>
#include <string.h>
#include <time.h>

#include "engine_private.h"
#include "engine_telemetry.h" /* le_now_ns */
#include "instrument_rack.h"
#include "synth_voice.h"

/* ---- measuring ---- */

/* The audio thread's own processor time: what else runs on its core does not
 * count as a note's cost. */
static uint64_t thread_ns(void* ctx) {
  (void)ctx;
#if defined(_WIN32)
  return le_now_ns();
#else
  struct timespec t;
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
  return (uint64_t)t.tv_sec * 1000000000ull + (uint64_t)t.tv_nsec;
#endif
}

static void* device_at(le_engine* e, int32_t i, int32_t slot) {
  return (char*)e->dev[i] + (size_t)slot * le_inst_devices[i].size;
}

/* The load whose voices slot `slot`'s notes are. */
static int32_t load_of(const le_engine* e, int32_t slot) {
  return e->inst_device[slot] != LE_INST_DEVICE_NONE ? slot : LE_BUDGET_PATCHES;
}

/* The rack of load `load` when its chains play apart; else NULL: one thread
 * plays all of it. */
static le_rack* rack_apart(le_engine* e, int32_t load) {
  if (load == LE_BUDGET_PATCHES || e->inst_device[load] != LE_INST_DEVICE_RACK) return NULL;
  le_rack* r = device_at(e, LE_INST_DEVICE_RACK - LE_INST_DEVICE_DRIFT, load);
  return r->run != NULL ? r : NULL;
}

/* Until it is known, a guess, or what was seen if that is less: so one odd
 * block makes no sound dear, and a light one keeps its chord in long blocks,
 * where the wait ends before the third measurement. */
static float guess_ns(const le_budget_load* l) {
  return l->seen > 0.0f && l->seen < LE_BUDGET_UNMEASURED_NS ? l->seen : LE_BUDGET_UNMEASURED_NS;
}

static float voice_ns(const le_budget_load* l) {
  return l->voice.ns > 0.0f ? l->voice.ns : guess_ns(l);
}

static void recount(le_engine* e, int32_t load) {
  le_budget_load* l = &e->inst_budget->load[load];
  const le_synth* s = e->synth;
  if (load == LE_BUDGET_PATCHES) {
    l->kept = le_synth_active(s, -1);
    l->fading = le_synth_fading(s);
    l->own = l->kept + l->fading;
    l->clean = 1;
    return;
  }
  l->kept = l->fading = l->own = 0;
  int32_t sounds = 0;
  le_rack* apart = rack_apart(e, load);
  for (int32_t i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    if (!e->inst_dev_used[load][i]) continue;
    const le_inst_device* dv = &le_inst_devices[i];
    const void* d = device_at(e, i, load);
    const int32_t kept = dv->voices_kept(d), fading = dv->fading(d);
    if (d == apart) l->voice.ns = le_rack_count(apart, guess_ns(l)); /* its chains know */
    l->kept += kept;
    l->fading += fading;
    if (dv->id != e->inst_device[load]) continue;
    l->own = kept + fading;
    sounds = fading > 0 || dv->oldest(d, 0) != UINT64_MAX;
  }
  l->clean = sounds && l->own == l->kept + l->fading;
}

le_voice_timer* le_budget_open(le_engine* e, int32_t load) {
  le_budget* b = e->inst_budget;
  const le_budget_load* l = &b->load[load];
  if (b->room == 0) return NULL;
  /* only what has notes, or effects, which go on without them */
  if (l->kept + l->fading == 0 &&
      (load == LE_BUDGET_PATCHES || (e->inst_device[load] != LE_INST_DEVICE_RACK &&
                                     !le_fx_slot_live(&e->inst_fx[load])))) {
    return NULL;
  }
  b->timer.now = e->now_fn != NULL ? e->now_fn : thread_ns;
  b->timer.ctx = e->now_ctx;
  b->timer.ns = 0;
  b->timer.apart = 0;
  b->opened = le_timer_read(&b->timer, NULL, 0);
  return &b->timer;
}

void le_budget_close(le_engine* e, int32_t load, const void* timed, uint32_t frames) {
  le_budget* b = e->inst_budget;
  le_budget_load* l = &b->load[load];
  /* this reading is the last, so every other is inside what is measured */
  const int64_t here = (int64_t)(le_timer_read(&b->timer, timed, (int32_t)frames) - b->opened);
  const float total = (float)(here + b->timer.apart);
  const float voices = load == LE_BUDGET_PATCHES ? total : (float)b->timer.ns;
  const float n = (float)(l->kept + l->fading);
  if (load != LE_BUDGET_PATCHES) le_cost_put(&l->effects, (total - voices) / (float)frames);
  if (l->clean && n > 0.0f) {
    const float one = voices / n / (float)frames;
    if (l->seen <= 0.0f || one < l->seen) l->seen = one;
    const le_rack* r = rack_apart(e, load);
    const float known = r != NULL ? r->known : l->voice.ns * n;
    if (l->started > 0 && known > 0.0f) {
      le_cost_put(&l->start, (voices - known * (float)frames) / (float)l->started);
    } else if (l->started == 0 && r == NULL) {
      le_cost_put(&l->voice, one);
    }
  }
}

/* ---- predicting ---- */

/* A block as this file sees it: what each load costs over its frames. */
typedef struct block {
  float room;    /* ns in it */
  float frames;
  float effects; /* of every instrument, no voice playing */
  float start;   /* kept free for the dearest start */
  float idle[LE_BUDGET_LOADS]; /* of `effects`, a rack's chains that play apart */
  int8_t dear[LE_BUDGET_LOADS]; /* is_dear */
  int32_t line[LE_BUDGET_LOADS]; /* the voices of LE_RACK_LINE */
} block;

/* What `voices` of load `i` add to its effects; in a rack whose chains play
 * apart they are those `which` names. */
static float voices_ns(le_engine* e, const block* k, int32_t i, int which, int32_t voices) {
  const le_budget_load* l = &e->inst_budget->load[i];
  le_rack* r = rack_apart(e, i);
  if (r == NULL) return (float)voices * voice_ns(l) * k->frames;
  return le_rack_round_ns(r, which, (int32_t)k->frames) - k->idle[i];
}

/* Whether voices of load `l` that take `ns` do not fit even alone. */
static int too_dear(const block* k, const le_budget_load* l, float ns) {
  return ns + k->effects + l->start.ns > k->room;
}

/* A load whose last note does not fit even alone is `dear`. Fading every other
 * instrument would not make it fit, so it is counted apart from them: one such
 * note may play over the room, and only such notes give way to it. */
static int is_dear(le_engine* e, const block* k, int32_t i) {
  const le_budget_load* l = &e->inst_budget->load[i];
  return l->each > 0 && too_dear(k, l, voices_ns(e, k, i, LE_RACK_LAST, l->each));
}

/* What the voices of the dear loads, or of the others, take, and with them what
 * `more` names: LE_RACK_FADING, every voice that fades; LE_RACK_LINE, of the
 * racks that play apart, the notes that wait. */
static float playing_ns(le_engine* e, const block* k, int dear, int more) {
  const le_budget* b = e->inst_budget;
  float ns = dear ? 0.0f : k->effects;
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) {
    const le_budget_load* l = &b->load[i];
    const int kept = k->dear[i] == dear ? LE_RACK_KEPT : 0;
    const int line = more & LE_RACK_LINE && k->line[i] > 0 ? LE_RACK_LINE : 0;
    const int32_t voices = (kept ? l->kept : 0) + (more & LE_RACK_FADING ? l->fading : 0) +
                           (line ? k->line[i] : 0);
    if (voices > 0) ns += voices_ns(e, k, i, kept | (more & LE_RACK_FADING) | line, voices);
  }
  return ns;
}

static int32_t all_fading(const le_budget* b) {
  int32_t n = 0;
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) n += b->load[i].fading;
  return n;
}

/* The oldest note of the dear loads, or of the others, that started before
 * `end`: its load and its device, -1 for a patch; 0 when there is none. With
 * `which`, of a rack that plays apart only a note that the block with those
 * voices waits for. */
static int find_oldest(le_engine* e, const block* k, int dear, int released, int which,
                       uint64_t end, int32_t* load, int32_t* device) {
  const le_budget* b = e->inst_budget;
  uint64_t oldest = end;
  *load = *device = -1;
  if (k->dear[LE_BUDGET_PATCHES] == dear && le_synth_oldest(e->synth, released) < oldest) {
    oldest = le_synth_oldest(e->synth, released);
    *load = LE_BUDGET_PATCHES;
  }
  for (int32_t j = 0; j < LE_MAX_INSTRUMENTS; ++j) {
    if (b->load[j].kept == 0 || k->dear[j] != dear) continue;
    for (int32_t i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      if (!e->inst_dev_used[j][i]) continue;
      const void* d = device_at(e, i, j);
      const uint64_t start = d == rack_apart(e, j)
                                 ? le_rack_oldest_waited(d, released, which, (int32_t)k->frames)
                                 : le_inst_devices[i].oldest(d, released);
      if (start >= oldest) continue;
      oldest = start;
      *load = j;
      *device = i;
    }
  }
  return *load >= 0;
}

/* Fades the oldest note of the dear loads, or of the others: one let go or
 * held by the pedal, and only without one, one that is held. `spare` leaves
 * the newest note of all alone. Of the others, one that the block with the
 * voices `which` waits for goes first: one beside a longer chain might be lost
 * for nothing. Returns 0 when there is none. So whoever fades until the block
 * fits is done after as many as play. */
static int fade_oldest(le_engine* e, const block* k, int dear, int spare, int which) {
  const uint64_t end = spare ? e->inst_clock : UINT64_MAX;
  for (int32_t n = dear ? 2 : 0; n < 4; ++n) {
    const int released = n % 2 == 0, waited = n < 2 ? which : 0;
    int32_t load, device;
    if (!find_oldest(e, k, dear, released, waited, end, &load, &device)) continue;
    void* d = load == LE_BUDGET_PATCHES ? NULL : device_at(e, device, load);
    const int32_t faded = d == NULL ? le_synth_fade_oldest(e->synth, released)
                          : d == rack_apart(e, load)
                              ? le_rack_fade_waited(d, released, waited, (int32_t)k->frames)
                              : le_inst_devices[device].fade_oldest(d, released);
    if (faded <= 0) continue;
    recount(e, load);
    return 1;
  }
  return 0;
}

/* ---- the line ---- */

static le_budget_event* line_at(le_budget* b, int32_t i) {
  return &b->line[(b->head + i) % LE_BUDGET_LINE];
}

static int is_note(const le_budget_event* ev) {
  return ev->kind == LE_BUDGET_NOTE || ev->kind == LE_BUDGET_CHORD_NOTE;
}

static uint32_t key_of(uint32_t origin) { return (origin * 2654435761u) >> 22; }

/* An event comes into the line (`by` 1), or leaves it (-1). */
static void count_event(le_budget* b, const le_budget_event* ev, int by) {
  if (!is_note(ev) && ev->kind != LE_BUDGET_PEDAL) return;
  b->waiting[key_of(ev->origin)] = (uint16_t)(b->waiting[key_of(ev->origin)] + by);
  if (ev->kind == LE_BUDGET_PEDAL) b->pedals += by;
}

/* What waits will not happen. */
static void drop(le_budget* b, le_budget_event* ev) {
  count_event(b, ev, -1);
  ev->kind = LE_BUDGET_NONE;
}

/* The start of a note of load `l` must fit beside what plays, unless the note
 * is one that does not fit even alone. */
static void reserve_start(le_engine* e, block* k, int32_t i) {
  const le_budget_load* l = &e->inst_budget->load[i];
  if (l->start.ns <= k->start) return;
  const float ns = voices_ns(e, k, i, LE_RACK_LAST, l->each > 0 ? l->each : 1);
  if (!too_dear(k, l, ns)) k->start = l->start.ns;
}

/* The oldest event leaves the line, and happens unless it is a dropped note. */
static void take(le_engine* e) {
  le_budget* b = e->inst_budget;
  const le_budget_event ev = *line_at(b, 0);
  count_event(b, &ev, -1);
  b->head = (b->head + 1) % LE_BUDGET_LINE;
  b->count--;
  switch (ev.kind) {
    case LE_BUDGET_NOTE:
    case LE_BUDGET_CHORD_NOTE:
      le_inst_note_on(e, ev.slot, ev.origin, ev.note, ev.velocity, ev.kind == LE_BUDGET_CHORD_NOTE);
      break;
    case LE_BUDGET_NOTE_OFF: le_inst_note_off(e, ev.origin); break;
    case LE_BUDGET_PEDAL: le_inst_pedal(e, ev.slot, ev.origin, 1); break;
    case LE_BUDGET_PEDAL_OFF: le_inst_pedal(e, ev.slot, ev.origin, 0); break;
    default: break;
  }
}

static void line_put(le_engine* e, int kind, int32_t slot, uint32_t origin, int32_t note,
                     int32_t velocity) {
  le_budget* b = e->inst_budget;
  /* Full: the oldest note gives way, and what waited behind it happens in its
   * order up to the next note. So its release is never lost: it still ends
   * the notes its key plays. */
  if (b->count == LE_BUDGET_LINE) {
    if (is_note(line_at(b, 0))) drop(b, line_at(b, 0));
    while (b->count > 0 && !is_note(line_at(b, 0))) take(e);
  }
  *line_at(b, b->count++) = (le_budget_event){.origin = origin,
                                              .at = b->now,
                                              .kind = (uint8_t)kind,
                                              .note = (uint8_t)note,
                                              .velocity = (uint8_t)velocity,
                                              .slot = (int8_t)slot};
  count_event(b, line_at(b, b->count - 1), 1);
}

int le_budget_press(le_engine* e, int kind, int32_t slot, uint32_t origin, int32_t note,
                    int32_t velocity) {
  const le_budget* b = e->inst_budget;
  /* a pedal waits behind what waits, so it cannot overtake a release */
  if (kind == LE_BUDGET_PEDAL && b->count == 0) return 0;
  line_put(e, kind, slot, origin, note, velocity);
  return 1;
}

/* A release waits only when what it ends still waits, or when a pedal that was
 * pressed before it does and the key plays: every controller that goes low
 * releases, and one turn of a knob would fill the line. */
int le_budget_release(le_engine* e, int kind, int32_t slot, uint32_t origin) {
  le_budget* b = e->inst_budget;
  int waits = 0;
  /* from the newest, as a key is let go soon after it was pressed */
  for (int32_t i = b->waiting[key_of(origin)] > 0 ? b->count - 1 : -1; i >= 0 && !waits; --i) {
    const le_budget_event* ev = line_at(b, i);
    waits = ev->origin == origin &&
            (kind == LE_BUDGET_NOTE_OFF ? is_note(ev) : ev->kind == LE_BUDGET_PEDAL);
  }
  if (!waits && kind == LE_BUDGET_NOTE_OFF && b->pedals > 0) waits = le_inst_held(e, -1, origin);
  if (waits) line_put(e, kind, slot, origin, 0, 0);
  return waits;
}

int le_budget_held(const le_engine* e, int32_t slot, uint32_t origin) {
  le_budget* b = e->inst_budget;
  for (int32_t i = b->waiting[key_of(origin)] > 0 ? b->count - 1 : -1; i >= 0; --i) {
    const le_budget_event* ev = line_at(b, i);
    if (ev->origin != origin) continue;
    if (ev->kind == LE_BUDGET_NOTE_OFF) return 0;
    if (is_note(ev) && (slot < 0 || ev->slot == slot)) return 1;
  }
  return 0;
}

void le_budget_forget(le_engine* e, int32_t slot, uint32_t mask, uint32_t value) {
  le_budget* b = e->inst_budget;
  for (int32_t i = 0; i < b->count; ++i) {
    le_budget_event* ev = line_at(b, i);
    if (!is_note(ev) && ev->kind != LE_BUDGET_PEDAL) continue;
    if ((slot < 0 || ev->slot == slot) && (ev->origin & mask) == value) drop(b, ev);
  }
}

/* ---- a block ---- */

static int32_t added_by(le_engine* e, const le_budget_event* ev, int32_t more) {
  const le_inst_device* dv = le_inst_device_find(e->inst_device[ev->slot]);
  if (dv == NULL) return le_synth_voices_added(e->synth, ev->slot, ev->note);
  return dv->voices_added(device_at(e, (int32_t)(dv - le_inst_devices), ev->slot), more, ev->note,
                          (float)ev->velocity);
}

/* Drops from the line the notes that cannot sound together with those after
 * them: the newest win. Returns what the others will take; those of a rack
 * whose chains play apart are its LE_RACK_LINE instead. The notes of a
 * sound being measured are left alone: a guess would cost a light one most of
 * its first chord, and fade what plays for nothing. */
static float thin_line(le_engine* e, block* k) {
  le_budget* b = e->inst_budget;
  int32_t more[LE_BUDGET_LOADS] = {0};
  float ns = 0.0f, apart[LE_BUDGET_LOADS] = {0.0f}, all_apart = 0.0f;
  int dear = 0;
  for (int32_t i = b->count - 1; i >= 0; --i) {
    le_budget_event* ev = line_at(b, i);
    if (!is_note(ev)) continue;
    const int32_t load = load_of(e, ev->slot), n = added_by(e, ev, more[load]);
    if (n == 0 || b->load[load].voice.ns <= 0.0f) continue;
    le_rack* r = rack_apart(e, load);
    if (r != NULL) le_rack_count_note(r, ev->note, (float)ev->velocity);
    float cost = voices_ns(e, k, load, LE_RACK_NOTE, n);
    const int alone = too_dear(k, &b->load[load], cost);
    if (r != NULL && !alone) {
      cost = voices_ns(e, k, load, LE_RACK_LINE | LE_RACK_NOTE, k->line[load] + n) - apart[load];
    }
    const float others = ns + all_apart;
    if (alone ? dear > 0 : others > 0.0f && others + cost + k->effects + k->start > k->room) {
      drop(b, ev);
      continue;
    }
    more[load] += n;
    if (alone) {
      dear = 1;
    } else if (r != NULL) {
      le_rack_put(r, LE_RACK_LINE, LE_RACK_LINE | LE_RACK_NOTE);
      k->line[load] += n;
      apart[load] += cost;
      all_apart += cost;
    } else {
      ns += cost;
    }
  }
  return ns;
}

/* Whether the first note of the line starts now. When it does not fit, the
 * oldest notes begin to fade and it waits for them. */
static int may_start(le_engine* e, block* k, int32_t started) {
  le_budget* b = e->inst_budget;
  const le_budget_event* ev = line_at(b, 0);
  const int32_t n = added_by(e, ev, 0);
  if (n == 0) return 1; /* it takes over a voice that plays */
  const int32_t load = load_of(e, ev->slot);
  le_budget_load* l = &b->load[load];
  const int32_t waited = (int32_t)(b->now - ev->at);
  const int late = waited >= e->sample_rate * LE_BUDGET_WAIT_MS / 1000;
  /* Known three blocks after the first note. */
  if (l->voice.ns <= 0.0f && l->own > 0 &&
      (l->seen > 0.0f ? !late : waited < LE_BUDGET_UNSEEN_FRAMES)) {
    return 0;
  }
  l->each = n;
  le_rack* r = rack_apart(e, load);
  if (r != NULL) {
    le_rack_count_note(r, ev->note, (float)ev->velocity);
    le_rack_put(r, LE_RACK_LAST, LE_RACK_NOTE);
    le_rack_put(r, LE_RACK_LINE, LE_RACK_NOTE);
  }
  k->dear[load] = (int8_t)is_dear(e, k, load);
  if (k->dear[load]) {
    while (fade_oldest(e, k, 1, 0, LE_RACK_KEPT)) {
    }
    return 1;
  }
  /* in a rack that plays apart the note is counted among what plays, where it
   * lands; else it is added to it */
  memset(k->line, 0, sizeof(k->line));
  float cost = k->start * (float)(1 + started);
  if (r != NULL) k->line[load] = n;
  else cost += voices_ns(e, k, load, LE_RACK_NOTE, n);
  while (playing_ns(e, k, 0, LE_RACK_LINE) + cost > k->room &&
         fade_oldest(e, k, 0, 0, LE_RACK_KEPT | LE_RACK_LINE)) {
  }
  return late || all_fading(b) == 0 ||
         playing_ns(e, k, 0, LE_RACK_LINE | LE_RACK_FADING) + cost <= k->room;
}

void le_budget_begin(le_engine* e, uint32_t frames) {
  le_budget* b = e->inst_budget;
  if (b->room == 0 || frames == 0) return;
  block k = {.room = (float)b->room * (float)frames, .frames = (float)frames};
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) {
    le_budget_load* l = &b->load[i];
    recount(e, i);
    l->started = 0;
    if (i < LE_BUDGET_PATCHES &&
        (e->inst_device[i] != LE_INST_DEVICE_NONE || le_fx_slot_live(&e->inst_fx[i]))) {
      k.effects += l->effects.ns * k.frames;
    }
    le_rack* r = rack_apart(e, i);
    if (r == NULL) continue;
    le_rack_put(r, LE_RACK_LINE, 0);
    k.idle[i] = le_rack_round_ns(r, 0, (int32_t)frames);
    k.effects += k.idle[i];
  }
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) {
    if (b->load[i].kept > 0) reserve_start(e, &k, i);
  }
  for (int32_t i = 0; i < b->count; ++i) {
    const le_budget_event* ev = line_at(b, i);
    if (is_note(ev)) reserve_start(e, &k, load_of(e, ev->slot));
  }
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) k.dear[i] = (int8_t)is_dear(e, &k, i);
  /* What plays no longer fits: the room shrank, a sound got dearer, or a rack
   * made notes itself. Of the dear notes one stays. */
  while (playing_ns(e, &k, 0, 0) + k.start > k.room && fade_oldest(e, &k, 0, 1, LE_RACK_KEPT)) {
  }
  float one = 0.0f;
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) {
    const le_budget_load* l = &b->load[i];
    if (!k.dear[i] || l->kept == 0) continue;
    one = fmaxf(one, voices_ns(e, &k, i, LE_RACK_LAST, l->each));
  }
  while (playing_ns(e, &k, 1, 0) > one && fade_oldest(e, &k, 1, 1, LE_RACK_KEPT)) {
  }

  b->now += frames;
  const int32_t most = frames > LE_BUDGET_START_FRAMES ? (int32_t)frames : LE_BUDGET_START_FRAMES;
  b->turn = b->turn + (int32_t)frames < most ? b->turn + (int32_t)frames : most;
  if (b->count == 0) return;
  const float waiting = thin_line(e, &k);
  int waits = waiting > 0.0f;
  for (int32_t i = 0; i < LE_BUDGET_LOADS; ++i) waits |= k.line[i] > 0;
  while (waits && playing_ns(e, &k, 0, LE_RACK_LINE) + waiting + k.start > k.room &&
         fade_oldest(e, &k, 0, 0, LE_RACK_KEPT | LE_RACK_LINE)) {
  }
  for (int32_t started = 0; b->count > 0;) {
    const le_budget_event* ev = line_at(b, 0);
    if (!is_note(ev)) {
      take(e);
      continue;
    }
    if (b->turn < LE_BUDGET_START_FRAMES || !may_start(e, &k, started)) break;
    const int32_t load = load_of(e, ev->slot);
    take(e);
    recount(e, load);
    b->load[load].started++;
    b->turn -= LE_BUDGET_START_FRAMES;
    started++;
  }
}

/* ---- the rest ---- */

void le_budget_init(le_engine* e) {
  memset(e->inst_budget, 0, sizeof(*e->inst_budget));
  e->inst_notes_timed = 0;
}

void le_budget_set_room(le_engine* e, int32_t ns_per_frame) {
  e->inst_budget->room = ns_per_frame;
  e->inst_notes_timed = ns_per_frame > 0;
  while (ns_per_frame == 0 && e->inst_budget->count > 0) take(e);
}

void le_budget_new_sound(le_engine* e, int32_t slot) {
  le_budget_forget(e, slot, 0u, 0u);
  memset(&e->inst_budget->load[slot], 0, sizeof(le_budget_load));
}
