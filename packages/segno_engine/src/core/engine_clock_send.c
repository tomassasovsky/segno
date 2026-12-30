/*
 * engine_clock_send.c - see engine_clock_send.h.
 *
 * Threads:
 *   - audio: le_clock_send_begin/_end, only while an output has Clock on. It
 *     writes the anchor under a seqlock and takes no lock. It makes one
 *     system call, the wake, and only when the clock starts, stops or changes
 *     course; between those the scheduler reads on along the line it has.
 *   - MIDI input: le_midi_port_relay puts the source's messages into that
 *     port's relay ring and wakes the scheduler.
 *     le_midi_sink_thru does the same with a serial port's bytes.
 *   - scheduler: le_clock_send_pass, under `lock`.
 *   - control: the output table, under `lock`. The mutex passes its
 *     priority on, so a control thread that holds it cannot be held up by
 *     ordinary work while the scheduler waits. Once a detach returns, the
 *     scheduler no longer touches that output.
 */
#include "engine_clock_send.h"

#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <string.h>

#include "engine_platform.h"  /* le_platform_wait_until, _fx_wake */
#include "engine_telemetry.h" /* le_now_ns */
#include "tempo_grid.h"

#define LE_NS_PER_S 1e9

static void le_cs_wake(void* ctx) {
  le_clock_send* s = &((le_engine*)ctx)->clock_send;
  atomic_fetch_add_explicit(&s->a_wake, 1u, memory_order_release);
  le_platform_fx_wake(&s->a_wake, 1);
}

static uint64_t le_cs_bits(double v) {
  uint64_t b;
  memcpy(&b, &v, sizeof(b));
  return b;
}

static double le_cs_load_f64(_Atomic uint64_t* a) {
  const uint64_t b = atomic_load_explicit(a, memory_order_relaxed);
  double v;
  memcpy(&v, &b, sizeof(v));
  return v;
}

/* ---- the anchor ---------------------------------------------------------- */

static void le_cs_publish(le_clock_send* s, const le_clock_anchor* a) {
  const uint32_t seq = atomic_load_explicit(&s->a_seq, memory_order_relaxed);
  atomic_store_explicit(&s->a_seq, seq + 1u, memory_order_relaxed);
  atomic_thread_fence(memory_order_release);
  atomic_store_explicit(&s->a_active, (uint32_t)a->active,
                        memory_order_relaxed);
  atomic_store_explicit(&s->a_epoch, a->epoch, memory_order_relaxed);
  atomic_store_explicit(&s->a_ticks_per_bar, a->ticks_per_bar,
                        memory_order_relaxed);
  atomic_store_explicit(&s->a_first_tick, a->first_tick, memory_order_relaxed);
  atomic_store_explicit(&s->a_ticks_bits, le_cs_bits(a->ticks),
                        memory_order_relaxed);
  atomic_store_explicit(&s->a_t_ns_bits, le_cs_bits(a->t_ns),
                        memory_order_relaxed);
  atomic_store_explicit(&s->a_ns_per_tick_bits, le_cs_bits(a->ns_per_tick),
                        memory_order_relaxed);
  atomic_store_explicit(&s->a_seq, seq + 2u, memory_order_release);
}

static le_clock_anchor le_cs_read(le_clock_send* s) {
  le_clock_anchor a;
  for (;;) {
    const uint32_t seq = atomic_load_explicit(&s->a_seq, memory_order_acquire);
    a.active = (int32_t)atomic_load_explicit(&s->a_active,
                                             memory_order_relaxed);
    a.epoch = atomic_load_explicit(&s->a_epoch, memory_order_relaxed);
    a.ticks_per_bar =
        atomic_load_explicit(&s->a_ticks_per_bar, memory_order_relaxed);
    a.first_tick = atomic_load_explicit(&s->a_first_tick, memory_order_relaxed);
    a.ticks = le_cs_load_f64(&s->a_ticks_bits);
    a.t_ns = le_cs_load_f64(&s->a_t_ns_bits);
    a.ns_per_tick = le_cs_load_f64(&s->a_ns_per_tick_bits);
    atomic_thread_fence(memory_order_acquire);
    if ((seq & 1u) == 0u &&
        seq == atomic_load_explicit(&s->a_seq, memory_order_relaxed)) {
      return a;
    }
  }
}

/* ---- audio thread -------------------------------------------------------- */

static int32_t le_cs_rate(const le_engine* e) {
  return e->sample_rate > 0 ? e->sample_rate : 48000;
}

/* When the frame at `ns` of the callback is heard. */
static double le_cs_heard(const le_engine* e, double ns) {
  return ns + (double)e->output_latency_frames * LE_NS_PER_S /
                  (double)le_cs_rate(e);
}

/* The clock stops at the tick the last block ended on, heard at `t_ns`. */
static void le_cs_stop(le_engine* e, double t_ns) {
  le_clock_send* s = &e->clock_send;
  s->active = 0;
  const le_clock_anchor a = {
      .active = 0,
      .epoch = s->epoch,
      .first_tick = s->first_tick,
      .ticks = s->ticks,
      .t_ns = t_ns,
      .ns_per_tick = s->tick_frames * LE_NS_PER_S / (double)le_cs_rate(e),
      .ticks_per_bar = 0};
  le_cs_publish(s, &a);
  le_cs_wake(e);
}

void le_clock_send_begin(le_engine* e, uint64_t now_ns) {
  le_clock_send* s = &e->clock_send;
  if (!load_i32(&s->a_on)) { /* the last output was switched off */
    s->armed = 0;
    if (s->active) le_cs_stop(e, le_cs_heard(e, (double)now_ns));
    return;
  }
  if (!s->armed) le_clock_time_reset(&s->time);
  s->armed = 1;
  s->frame = e->frame_clock;
  s->block_ns =
      le_clock_time_update(&s->time, s->frame, now_ns, le_cs_rate(e));
}

/* Where the shared clock is, in frames since its top, or since the start of
 * the take that will define it; -1 with neither. */
static int64_t le_cs_position(le_engine* e) {
  if (e->clock.length > 0) return e->clock.position;
  for (int32_t t = 0; t < e->track_count; ++t) {
    if (load_i32(&e->tracks[t].a_state) == LE_TRACK_RECORDING) {
      return e->tracks[t].record_pos;
    }
  }
  return -1;
}

void le_clock_send_end(le_engine* e, uint32_t frames, int running) {
  le_clock_send* s = &e->clock_send;
  const int32_t sr = le_cs_rate(e);
  const int32_t mode = load_i32(&e->a_looper_mode);
  int32_t num = load_i32(&e->a_ts_num), den = load_i32(&e->a_ts_den);
  if (num <= 0) num = 4;
  if (den <= 0) den = 4;
  const int64_t pos = le_cs_position(e);

  /* A loop's ticks divide the loop: they stay on its beats although it is a
   * little longer or shorter than its bars at the tempo. */
  double lap = 0.0, tick_frames = 0.0;
  if (e->clock.length > 0 && e->grid_total_beats > 0) {
    lap = (double)e->grid_total_beats * LE_MIDI_CLOCK_PPQN * 4.0 / (double)den;
    tick_frames = (double)e->clock.length / lap;
  } else {
    const le_tempo_grid g = {load_f32(&e->a_tempo_bpm_bits), num, den, sr};
    tick_frames =
        le_grid_div_frames(&g, LE_GRID_DIV_QUARTER) / LE_MIDI_CLOCK_PPQN;
  }

  /* A closed take whose tempo the beat analysis may still correct has none to
   * start a clock at. */
  const int settling = !s->active && e->ana_wait;
  /* Multi, Sync and Band send while the transport runs; Song and Free never
   * do. A received clock is passed on, not made again from Segno's own. */
  if (!running || settling || e->clock_source >= 0 || pos < 0 ||
      !(tick_frames > 0.0) ||
      (mode != LE_LOOPER_MODE_MULTI && mode != LE_LOOPER_MODE_SYNC &&
       mode != LE_LOOPER_MODE_BAND)) {
    if (s->active) le_cs_stop(e, le_cs_heard(e, s->block_ns));
    return;
  }

  const double phase = (double)pos / tick_frames;
  const int32_t bar = num * LE_MIDI_CLOCK_PPQN * 4 / den;
  int news = tick_frames != s->tick_frames;
  int fresh = !s->active;
  if (!fresh) {
    /* The count goes on by the frames of the block; a loop with a grid then
     * says exactly where its beats are. */
    const double on = s->ticks + (double)frames / s->tick_frames;
    double at = on, off;
    if (lap > 0.0) {
      if (lap != s->lap) {
        /* The loop has another length: its beats are where they were, and so
         * is the count. */
        double unit = s->lap > 0.0 && s->lap < lap ? s->lap : lap;
        if (bar > 0 && fmod(lap, bar) == 0.0 && fmod(s->lap, bar) == 0.0) {
          unit = bar;
        }
        s->origin = unit * round((on - phase) / unit);
      }
      at = phase + s->origin;
      at += lap * round((on - at) / lap);
      off = at - on;
    } else {
      /* No beats to say so: only a jump of the music shows. */
      off = (double)(pos - s->pos - (int64_t)frames);
      if (e->clock.length > 0) {
        off -= e->clock.length * round(off / e->clock.length);
      }
      off /= tick_frames;
    }
    fresh = fabs(off) > LE_CLOCK_SEND_JUMP_TICKS;
    s->ticks = at;
  }
  if (fresh) {
    s->active = 1;
    s->epoch++;
    s->ticks = phase;
    s->origin = 0.0;
    /* Begun within this block: from the downbeat. */
    s->first_tick = pos <= (int64_t)frames ? 0 : (int64_t)ceil(phase);
    news = 1;
  }
  s->tick_frames = tick_frames;
  s->lap = lap;
  s->pos = pos;
  const double heard = le_cs_heard(
      e, s->block_ns + (double)frames * LE_NS_PER_S / (double)sr);
  /* After a line this old the scheduler has stopped the outputs and sleeps. */
  if (heard - le_cs_load_f64(&s->a_t_ns_bits) >= LE_CLOCK_SEND_STALE_NS) {
    news = 1;
  }
  const le_clock_anchor a = {
      .active = 1,
      .epoch = s->epoch,
      .first_tick = s->first_tick,
      .ticks = s->ticks,
      .t_ns = heard,
      .ns_per_tick = tick_frames * LE_NS_PER_S / (double)sr,
      .ticks_per_bar = bar};
  le_cs_publish(s, &a);
  if (news) le_cs_wake(e);
}

void le_clock_send_source(le_engine* e) {
  for (int32_t p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
    /* After a_clock_source: who sees a message of the new source sees that it
     * is the source. */
    atomic_store_explicit(&e->midi_ports[p].a_source, p == e->clock_source,
                          memory_order_release);
  }
  if (load_i32(&e->clock_send.a_on)) le_cs_wake(e);
}

/* ---- the scheduler ------------------------------------------------------- */

static uint64_t le_cs_now(le_engine* e) {
  return e->now_fn != NULL ? e->now_fn(e->now_ctx) : le_now_ns();
}

static void le_cs_write(le_clock_send_slot* sl, const uint8_t* b, int32_t n) {
  /* A device that went away refuses; its owner closes it. */
  (void)sl->out->send(sl->out, b, n);
}

static void le_cs_byte(le_clock_send_slot* sl, uint8_t b) {
  le_cs_write(sl, &b, 1);
}

/* Whether the output is the device the clock comes from. */
static int le_cs_is_source(le_clock_send* s, const le_clock_send_slot* sl,
                           int32_t source) {
  return source >= 0 && strcmp(sl->out->device, s->input_device[source]) == 0;
}

/* Whether the output repeats its own device's input, a serial port's. It
 * then gets nothing else: the two streams would mix. That does not depend on
 * the input being there, or the clock would begin whenever it closed. */
static int le_cs_thru(const le_clock_send_slot* sl) {
  return sl->thru && sl->out != NULL && le_midi_is_din(sl->out->device);
}

/* What the output is sent of Segno's own. */
static le_clock_out_config le_cs_config(const le_clock_send_slot* sl) {
  return le_cs_thru(sl) ? (le_clock_out_config){0, 0, 0} : sl->config;
}

/* Passes one of the source's messages on, as it came. */
static void le_cs_relay(le_clock_send* s, int32_t source,
                        const le_midi_port_event* ev) {
  /* A source of unknown identity could be any of the outputs. */
  if (s->input_device[source][0] == '\0') return;
  const uint8_t b[3] = {ev->status, ev->data1, ev->data2};
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    le_clock_send_slot* sl = &s->slots[i];
    if (sl->out == NULL || !le_cs_config(sl).clock ||
        le_cs_is_source(s, sl, source)) {
      continue;
    }
    if (ev->status != LE_MIDI_CLOCK_TICK) {
      if (!sl->config.play_stop) continue;
      if (ev->status == LE_MIDI_CLOCK_STOP) {
        sl->relay_started = 0;
      } else if (ev->status != LE_MIDI_CLOCK_SONG_POSITION) {
        sl->relay_started = source + 1;
      }
    }
    le_cs_write(sl, b, ev->status == LE_MIDI_CLOCK_SONG_POSITION ? 3 : 1);
  }
}

/* Thru ends: the Note Offs of what is still held will not come. Pedal up and
 * All Notes Off, on every channel that played. */
static void le_cs_thru_end(le_clock_send_slot* sl) {
  for (int ch = 0; ch < 16; ++ch) {
    if (!(sl->thru_notes >> ch & 1)) continue;
    const uint8_t cc = (uint8_t)(0xB0 | ch);
    const uint8_t b[6] = {cc, 64, 0, cc, 123, 0};
    le_cs_write(sl, b, sizeof(b));
  }
  sl->thru_notes = 0;
}

static void le_cs_thru_end_port(le_clock_send* s, int32_t p) {
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    if (s->slots[i].thru_port == p) le_cs_thru_end(&s->slots[i]);
  }
}

static void le_cs_thru_forget(le_midi_port* port) {
  uint8_t b;
  while (le_midi_port_thru_pop(port, &b, 1) > 0) {
  }
}

/* Repeats what came in on the port; with no output for it, forgets it. */
static void le_cs_pass_thru(le_clock_send* s, int32_t p, le_midi_port* port) {
  uint8_t b[256];
  size_t n;
  /* Looked at first: with no owner nothing more comes in after this. */
  const int gone =
      atomic_load_explicit(&port->a_owner, memory_order_acquire) == NULL;
  while ((n = le_midi_port_thru_pop(port, b, sizeof(b))) > 0) {
    for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
      le_clock_send_slot* sl = &s->slots[i];
      if (le_cs_thru(sl) &&
          strcmp(sl->out->device, s->input_device[p]) == 0) {
        le_cs_write(sl, b, (int32_t)n);
        sl->thru_port = p;
        for (size_t k = 0; k < n; ++k) {
          const uint8_t kind = b[k] & 0xF0; /* 0xB0: it may be the pedal */
          if (kind == 0x90 || kind == 0xB0) {
            sl->thru_notes |= (uint16_t)(1u << (b[k] & 0x0F));
          }
        }
      }
    }
  }
  if (gone) le_cs_thru_end_port(s, p);
}

uint64_t le_clock_send_pass(le_engine* e) {
  le_clock_send* s = &e->clock_send;
  uint64_t wake = UINT64_MAX;
  pthread_mutex_lock(&s->lock);
  const int32_t source = load_i32(&e->a_clock_source);
  const le_clock_anchor a = le_cs_read(s);
  uint32_t late = 0;
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    le_clock_send_slot* sl = &s->slots[i];
    if (sl->out == NULL) continue;
    if (le_cs_is_source(s, sl, source)) {
      /* Nothing goes to the source, not even a Stop it is owed: that could
       * stop the player's own start of it. */
      memset(&sl->place, 0, sizeof(sl->place));
      sl->relay_started = 0;
      continue;
    }
    le_clock_out_config c = le_cs_config(sl);
    if (!c.clock || !c.play_stop) {
      if (sl->relay_started && !c.clock) {
        le_cs_byte(sl, LE_MIDI_CLOCK_STOP);
      }
      sl->relay_started = 0;
    } else if (sl->relay_started && sl->relay_started != source + 1) {
      sl->relay_started = 0; /* nothing passes that source's Stop on now */
      le_cs_byte(sl, LE_MIDI_CLOCK_STOP);
    }
    if (source >= 0) c.clock = 0;
    const uint32_t before = sl->place.late;
    uint64_t at = UINT64_MAX;
    uint8_t b;
    while ((b = le_clock_send_due(&sl->place, &c, &a, le_cs_now(e), &at))) {
      le_cs_byte(sl, b);
    }
    late += sl->place.late - before;
    if (at < wake) wake = at;
  }
  for (int32_t p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
    le_midi_port* port = &e->midi_ports[p];
    le_midi_port_event ev;
    while (le_midi_port_relay_waits(port)) {
      if (load_i32(&e->a_clock_source) != source) {
        wake = 0; /* it changed since: again, for the new one */
        break;
      }
      (void)le_midi_port_relay_pop(port, &ev);
      /* input_device names the present binding only. */
      if (p == source && ev.gen == atomic_load_explicit(
                                       &port->a_gen, memory_order_acquire)) {
        le_cs_relay(s, p, &ev);
      }
    }
    le_cs_pass_thru(s, p, port);
    if (atomic_load_explicit(&port->a_relay_lost, memory_order_relaxed)) {
      late += atomic_exchange_explicit(&port->a_relay_lost, 0u,
                                       memory_order_relaxed);
    }
  }
  if (late) {
    atomic_fetch_add_explicit(&s->a_late_ticks, late, memory_order_relaxed);
  }
  pthread_mutex_unlock(&s->lock);
  return wake;
}

static void* le_cs_main(void* arg) {
  le_engine* e = (le_engine*)arg;
  le_clock_send* s = &e->clock_send;
  le_platform_name_thread("segno-midi-out");
  /* Only below a callback that runs so itself: above an ordinary one it could
   * wait for an anchor that callback has no turn to finish. */
  if (s->rt) {
    struct sched_param sp;
    memset(&sp, 0, sizeof(sp));
    sp.sched_priority = LE_CLOCK_SEND_PRIO;
    (void)pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp);
  }
  for (;;) {
    const uint32_t seen = atomic_load_explicit(&s->a_wake,
                                               memory_order_acquire);
    if (load_i32(&s->a_quit)) return NULL;
    le_platform_wait_until(&s->a_wake, seen, le_clock_send_pass(e));
  }
}

/* ---- control thread ------------------------------------------------------ */

void le_clock_send_create(le_engine* e) {
  le_clock_send* s = &e->clock_send;
  pthread_mutexattr_t attr;
  pthread_mutexattr_init(&attr);
  (void)pthread_mutexattr_setprotocol(&attr, PTHREAD_PRIO_INHERIT);
  pthread_mutex_init(&s->lock, &attr);
  pthread_mutexattr_destroy(&attr);
  for (int32_t p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
    e->midi_ports[p].relay_on = &s->a_on;
    e->midi_ports[p].relay_wake = le_cs_wake;
    e->midi_ports[p].relay_ctx = e;
  }
}

void le_clock_send_reset(le_engine* e) {
  le_clock_send* s = &e->clock_send;
  /* Under the lock: a reader never waits for this thread to finish writing,
   * as it may for the audio thread, which runs above it. */
  pthread_mutex_lock(&s->lock);
  if (s->active) le_cs_stop(e, le_cs_load_f64(&s->a_t_ns_bits));
  pthread_mutex_unlock(&s->lock);
  s->armed = 0;
}

void le_clock_send_destroy(le_engine* e) {
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    (void)le_engine_detach_midi_out(e, i);
  }
  pthread_mutex_destroy(&e->clock_send.lock);
}

/* Under the lock: whether anything sends clock, and which inputs an output
 * repeats, for the other threads. */
static void le_cs_refresh(le_engine* e) {
  le_clock_send* s = &e->clock_send;
  int32_t on = 0;
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    on |= s->slots[i].out != NULL && le_cs_config(&s->slots[i]).clock;
  }
  store_i32(&s->a_on, on);
  for (int32_t p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
    _Atomic uint32_t* a = &e->midi_ports[p].a_thru;
    uint32_t thru = 0;
    for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
      thru |= le_cs_thru(&s->slots[i]) &&
              strcmp(s->slots[i].out->device, s->input_device[p]) == 0;
    }
    if (thru) {
      thru = atomic_load_explicit(a, memory_order_relaxed);
      if (thru == 0u) thru = ++s->thru_begun;
    }
    atomic_store_explicit(a, thru, memory_order_relaxed);
  }
}

void le_clock_send_input_device(le_engine* e, int32_t port,
                                const char* device) {
  le_clock_send* s = &e->clock_send;
  pthread_mutex_lock(&s->lock);
  strncpy(s->input_device[port], device, LE_MIDI_DEVICE_CHARS - 1);
  s->input_device[port][LE_MIDI_DEVICE_CHARS - 1] = '\0';
  /* The port is unbound: what is left in it came from the device before. */
  le_cs_thru_forget(&e->midi_ports[port]);
  le_cs_thru_end_port(s, port);
  atomic_store_explicit(&e->midi_ports[port].a_thru, 0u, memory_order_relaxed);
  le_cs_refresh(e);
  pthread_mutex_unlock(&s->lock);
}

static void le_cs_detach_port(le_midi_out_port* p) {
  (void)le_engine_detach_midi_out((le_engine*)p->engine, p->slot);
}

int32_t le_engine_attach_midi_out(le_engine* engine, int32_t slot,
                                  le_midi_out* out) {
  if (engine == NULL || out == NULL || slot < 0 || slot >= LE_MAX_MIDI_OUTS) {
    return LE_ERR_INVALID;
  }
  le_midi_out_port* p = (le_midi_out_port*)(void*)out;
  if (p->device[0] == '\0') return LE_ERR_DEVICE; /* not open */
  if (p->detach != NULL) p->detach(p);
  (void)le_engine_detach_midi_out(engine, slot);
  le_clock_send* s = &engine->clock_send;
  int attached = 0;
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    attached |= s->slots[i].out != NULL; /* only this thread writes it */
  }
  if (!attached) {
    /* What came in as the last output went is not for this one. The rings
     * have no other reader: no thread runs. */
    le_midi_port_event ev;
    for (int32_t i = 0; i < LE_MAX_MIDI_PORTS; ++i) {
      while (le_midi_port_relay_pop(&engine->midi_ports[i], &ev)) {
      }
      le_cs_thru_forget(&engine->midi_ports[i]);
    }
  }
  if (!s->running && engine->now_fn == NULL) {
    store_i32(&s->a_quit, 0);
    s->rt = le_platform_rt_audio();
    if (pthread_create(&s->thread, NULL, le_cs_main, engine) != 0) {
      return LE_ERR_DEVICE;
    }
    s->running = 1;
  }
  p->engine = engine;
  p->slot = slot;
  p->detach = le_cs_detach_port;
  pthread_mutex_lock(&s->lock);
  le_clock_send_slot* sl = &s->slots[slot];
  memset(&sl->place, 0, sizeof(sl->place));
  sl->relay_started = 0;
  sl->out = p;
  le_cs_refresh(engine);
  pthread_mutex_unlock(&s->lock);
  le_cs_wake(engine);
  return LE_OK;
}

int32_t le_engine_detach_midi_out(le_engine* engine, int32_t slot) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_MIDI_OUTS) {
    return LE_ERR_INVALID;
  }
  le_clock_send* s = &engine->clock_send;
  int attached = 0;
  pthread_mutex_lock(&s->lock);
  le_clock_send_slot* sl = &s->slots[slot];
  if (sl->out != NULL) {
    /* What it was started with ends with it. */
    if (sl->place.started || sl->relay_started) {
      le_cs_byte(sl, LE_MIDI_CLOCK_STOP);
    }
    le_cs_thru_end(sl);
    sl->out->detach = NULL;
    sl->out->engine = NULL;
    sl->out = NULL;
  }
  le_cs_refresh(engine);
  for (int32_t i = 0; i < LE_MAX_MIDI_OUTS; ++i) {
    attached |= s->slots[i].out != NULL;
  }
  pthread_mutex_unlock(&s->lock);
  if (!attached && s->running) {
    store_i32(&s->a_quit, 1);
    le_cs_wake(engine);
    pthread_join(s->thread, NULL);
    s->running = 0;
  }
  return LE_OK;
}

int32_t le_engine_set_clock_output(le_engine* engine, int32_t slot,
                                   int32_t clock, int32_t play_stop,
                                   int32_t offset_ms) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_MIDI_OUTS ||
      (clock != 0 && clock != 1) || (play_stop != 0 && play_stop != 1) ||
      offset_ms < -LE_CLOCK_OFFSET_MAX_MS ||
      offset_ms > LE_CLOCK_OFFSET_MAX_MS) {
    return LE_ERR_INVALID;
  }
  le_clock_send* s = &engine->clock_send;
  pthread_mutex_lock(&s->lock);
  s->slots[slot].config = (le_clock_out_config){clock, play_stop, offset_ms};
  le_cs_refresh(engine);
  pthread_mutex_unlock(&s->lock);
  le_cs_wake(engine);
  return LE_OK;
}

int32_t le_engine_set_midi_thru(le_engine* engine, int32_t slot,
                                int32_t enabled) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_MIDI_OUTS ||
      (enabled != 0 && enabled != 1)) {
    return LE_ERR_INVALID;
  }
  le_clock_send* s = &engine->clock_send;
  pthread_mutex_lock(&s->lock);
  le_clock_send_slot* sl = &s->slots[slot];
  if (!enabled && le_cs_thru(sl)) {
    for (int32_t p = 0; p < LE_MAX_MIDI_PORTS; ++p) {
      le_cs_thru_forget(&engine->midi_ports[p]);
    }
    le_cs_thru_end(sl);
  }
  sl->thru = enabled;
  le_cs_refresh(engine);
  pthread_mutex_unlock(&s->lock);
  le_cs_wake(engine);
  return LE_OK;
}
