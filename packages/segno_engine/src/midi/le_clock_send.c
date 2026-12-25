/*
 * le_clock_send.c - see le_clock_send.h.
 */
#include "le_clock_send.h"

#include <math.h>
#include <stddef.h>

/* The time of day of tick `k` at this output. */
static double le_cs_tick_ns(const le_clock_out* o, const le_clock_anchor* a,
                            int64_t k) {
  return a->t_ns + ((double)k - a->ticks) * a->ns_per_tick + o->offset_ns;
}

static int64_t le_cs_next_bar(int64_t k, int32_t bar) {
  if (bar <= 0) return k;
  return (k + bar - 1) / bar * bar;
}

/* Whether a message due at `due` may go out now: not before its time, nor
 * within the gap after the one before it. */
static int le_cs_ready(const le_clock_out* o, double due, double now,
                       uint64_t* wake_ns) {
  if (o->sent && due < o->last_ns + LE_CLOCK_SEND_GAP_NS) {
    due = o->last_ns + LE_CLOCK_SEND_GAP_NS;
  }
  /* The due times are fractions of a nanosecond; the clock is not. */
  const double at = round(due);
  if (now >= at) return 1;
  *wake_ns = (uint64_t)at;
  return 0;
}

static uint8_t le_cs_sent(le_clock_out* o, double now, uint8_t byte) {
  o->sent = 1;
  o->last_ns = now;
  return byte;
}

static uint8_t le_cs_tick(le_clock_out* o, const le_clock_out_config* c,
                          double due, double now) {
  if (now - due > LE_CLOCK_SEND_LATE_NS && due > o->joined_ns) o->late++;
  o->next_tick++;
  const double want = (double)c->offset_ms * 1e6;
  const double step = LE_CLOCK_SEND_SLEW_NS / LE_MIDI_CLOCK_PPQN;
  const double by = want - o->offset_ns;
  o->offset_ns = fabs(by) <= step ? want
                                  : o->offset_ns + (by > 0.0 ? step : -step);
  return le_cs_sent(o, now, LE_MIDI_CLOCK_TICK);
}

/* Takes its place on a clock that is running. */
static void le_cs_join(le_clock_out* o, const le_clock_out_config* c,
                       const le_clock_anchor* a, double now) {
  o->running = 1;
  o->epoch = a->epoch;
  o->offset_ns = (double)c->offset_ms * 1e6;
  o->joined_ns = now;
  o->next_tick = a->first_tick;
  o->start_tick = -1;
  if (now - le_cs_tick_ns(o, a, o->next_tick) > LE_CLOCK_SEND_JOIN_NS) {
    o->next_tick = (int64_t)ceil(
        a->ticks + (now - o->offset_ns - a->t_ns) / a->ns_per_tick);
  }
}

uint8_t le_clock_send_due(le_clock_out* o, const le_clock_out_config* c,
                          const le_clock_anchor* a, uint64_t now_ns,
                          uint64_t* wake_ns) {
  const double now = (double)now_ns;
  *wake_ns = UINT64_MAX;
  if (!c->play_stop) {
    if (c->clock) o->started = 0; /* else it is still owed its Stop */
    o->start_tick = -1;
  }
  const int live = c->clock && a->active && a->ns_per_tick > 0.0 &&
                   now - a->t_ns < LE_CLOCK_SEND_STALE_NS;

  if (o->running) {
    const int same = o->epoch == a->epoch;
    if (c->clock && same && !a->active) {
      /* The music stopped at a->ticks: the ticks before that still go out,
       * then Stop, each when its moment is heard. */
      const double due = le_cs_tick_ns(o, a, o->next_tick);
      if (o->start_tick < 0 && (double)o->next_tick < a->ticks - 1e-6 &&
          now - due < LE_CLOCK_SEND_JOIN_NS) {
        if (!le_cs_ready(o, due, now, wake_ns)) return 0;
        return le_cs_tick(o, c, due, now);
      }
      if (o->started &&
          !le_cs_ready(o, a->t_ns + o->offset_ns, now, wake_ns)) {
        return 0;
      }
      o->running = 0;
    } else if (!live || !same ||
               now - le_cs_tick_ns(o, a, o->next_tick) >
                   LE_CLOCK_SEND_BEHIND_TICKS * a->ns_per_tick) {
      o->running = 0; /* switched off, a new count, or far behind */
    }
    if (!o->running && o->started) {
      o->started = 0;
      return le_cs_sent(o, now, LE_MIDI_CLOCK_STOP);
    }
  }
  if (!live) return 0;

  if (!o->running) le_cs_join(o, c, a, now);
  if (c->play_stop && !o->started && o->start_tick < 0) {
    o->start_tick = le_cs_next_bar(o->next_tick, a->ticks_per_bar);
  }
  const double due = le_cs_tick_ns(o, a, o->next_tick);
  if (o->start_tick == o->next_tick) {
    if (!le_cs_ready(o, due - LE_CLOCK_SEND_GAP_NS, now, wake_ns)) return 0;
    o->start_tick = -1;
    o->started = 1;
    return le_cs_sent(o, now, LE_MIDI_CLOCK_START);
  }
  if (!le_cs_ready(o, due, now, wake_ns)) return 0;
  return le_cs_tick(o, c, due, now);
}
