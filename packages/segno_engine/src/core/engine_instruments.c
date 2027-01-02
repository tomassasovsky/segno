/*
 * engine_instruments.c — instrument slots, buses and note rings, and the
 * synth inside the audio callback (#1197 Part 2a).
 *
 * Threads: the le_engine_* calls below run on the control thread (the single
 * producer of every command and of both note rings); le_instruments_block,
 * le_instruments_apply_command and le_instruments_cut run on the audio
 * thread; create, reset and destroy run with no callback (create/destroy, or
 * configure/reopen with the device closed).
 *
 * Ordering: the control thread stamps every event with one posting sequence
 * across the note-on ring and the release ring and publishes the highest
 * sequence after each push. The callback reads that high-water mark first
 * and merges the two rings by sequence up to it: every event at or below it
 * is visible in both rings, so the merge sees a consistent cut and a note-on
 * and its note-off are applied in posting order whenever they land. Patch changes ride the note-on ring too,
 * so a note posted after its instrument was set can never meet the previous
 * patch (the command ring is drained separately and gives no such order).
 * The release ring is a reserved lane: a full note-on ring refuses note-ons
 * (counted) but never a release. The note-on ring itself keeps room for one
 * patch change per slot: note-ons are refused while fewer than
 * LE_MAX_INSTRUMENTS slots would stay free, so an Apply or Cancel always
 * fits.
 *
 * Parameters are continuous controls: three float bits per slot stamped with
 * the patch they belong to and a revision. The callback applies a changed
 * revision once per block, only to the patch it was stamped for, and a patch
 * change applies the current stamped values at once. A read that overlaps
 * two publishes may mix them for one block; the next revision settles it
 * (eventually consistent, as every continuous control).
 */
#include "engine_instruments.h"

#include <math.h>
#include <stddef.h> /* offsetof */
#include <stdlib.h>
#include <string.h>

#include "engine_core.h"
#include "engine_memory.h" /* le_mem_ask_sound */
#include "engine_prof.h"
#include "engine_take.h"
#include "engine_workers.h" /* le_jobs_run */
#include "rt_alloc.h" /* le_rt_alloc(_prefaulted) / le_rt_prefault / le_rt_free */
#include "segno_engine_api.h"
#include "instrument_budget.h"
#include "instrument_devices.h"
#include "instrument_rack.h"  /* le_rack_begin & co. */
#include "sampler_voice.h"   /* le_sampler_begin_samples & co. */
#include "wavetable_voice.h" /* le_wavetable_prepare_table */
#include "synth_voice.h"

enum {
  LE_INST_NOTE_ON = 1,
  LE_INST_NOTE_OFF = 2,
  LE_INST_SET_PATCH = 3, /* note = patch index, or LE_INST_NO_PATCH */
  LE_INST_SUSTAIN_ON = 4,
  LE_INST_SUSTAIN_OFF = 5, /* release lane */
  LE_INST_CHORD_NOTE_ON = 6, /* a chord's later note: no repeated strike */
  LE_INST_SET_DEVICE = 7,    /* note = device (LE_INST_DEVICE_*), SEG-109 */
};

/* MIDI origins: tag bit clear, port (3 bits), channel (4), kind (1: note 0,
 * controller 1), number (7). Control origins set the tag bit. */
#define LE_INST_PORT_MASK (LE_INST_CONTROL_ORIGIN | (7u << 24))

static uint32_t midi_origin(int32_t port, int32_t ch, int32_t kind,
                            int32_t number) {
  return ((uint32_t)port << 24) | ((uint32_t)ch << 16) |
         ((uint32_t)kind << 8) | (uint32_t)number;
}

#define LE_INST_NO_PATCH 0xffu

/* The callback applies at most this many note events per block; the rest
 * wait one block, in order. */
#define LE_INST_EVENTS_PER_BLOCK 512
/* The voices each device has at most, and Segno's own patches together. */
#define LE_INST_VOICES 32

/* ---- the event rings ---- */

static void ring_init(le_inst_ring* r, le_inst_event* storage, uint32_t cap) {
  atomic_store_explicit(&r->head, 0u, memory_order_relaxed);
  atomic_store_explicit(&r->tail, 0u, memory_order_relaxed);
  r->mask = cap - 1u;
  r->slots = storage;
}

/* Free slots (producer side; one slot is always kept empty). */
static uint32_t ring_free(le_inst_ring* r) {
  const uint32_t tail = atomic_load_explicit(&r->tail, memory_order_relaxed);
  const uint32_t head = atomic_load_explicit(&r->head, memory_order_acquire);
  return r->mask - (tail - head);
}

static int ring_push(le_inst_ring* r, const le_inst_event* ev) {
  const uint32_t tail = atomic_load_explicit(&r->tail, memory_order_relaxed);
  const uint32_t head = atomic_load_explicit(&r->head, memory_order_acquire);
  if (tail - head >= r->mask) return 0; /* full (one slot kept empty) */
  r->slots[tail & r->mask] = *ev;
  atomic_store_explicit(&r->tail, tail + 1u, memory_order_release);
  return 1;
}

/* The oldest event, or NULL when empty (consumer side). */
static const le_inst_event* ring_peek(le_inst_ring* r) {
  const uint32_t head = atomic_load_explicit(&r->head, memory_order_relaxed);
  const uint32_t tail = atomic_load_explicit(&r->tail, memory_order_acquire);
  if (head == tail) return NULL;
  return &r->slots[head & r->mask];
}

static void ring_pop(le_inst_ring* r) {
  const uint32_t head = atomic_load_explicit(&r->head, memory_order_relaxed);
  atomic_store_explicit(&r->head, head + 1u, memory_order_release);
}

/* Slot k's instance of device entry i. */
static void* dev_at(le_engine* e, int i, int32_t k) {
  return (char*)e->dev[i] + (size_t)k * le_inst_devices[i].size;
}

void* le_instruments_device(le_engine* e, int32_t device, int32_t slot) {
  const le_inst_device* dv = le_inst_device_find(device);
  if (dv == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return NULL;
  return dev_at(e, (int)(dv - le_inst_devices), slot);
}

/* ---- lifecycle (no callback running) ---- */

int le_instruments_create(le_engine* e) {
  /* Both are written by the callback every block once a patch plays, so they
   * are fork-shielded and prefaulted here, on the control thread (rt_alloc.h). */
  e->synth = (struct le_synth*)le_rt_alloc_prefaulted(sizeof(le_synth));
  e->inst_bus = (float*)le_rt_alloc_prefaulted(
      (size_t)LE_MAX_INSTRUMENTS * LE_INST_BUS_CHANNELS *
      (size_t)LE_INST_BUS_FRAMES * sizeof(float));
  e->inst_budget = (le_budget*)le_rt_alloc_prefaulted(sizeof(le_budget));
  int ok = e->synth != NULL && e->inst_bus != NULL && e->inst_budget != NULL;
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    e->dev[i] = le_rt_alloc((size_t)LE_MAX_INSTRUMENTS * le_inst_devices[i].size);
    ok = ok && e->dev[i] != NULL;
    for (int k = 0; e->dev[i] != NULL && k < LE_MAX_INSTRUMENTS; ++k) {
      le_rt_prefault(dev_at(e, i, k), le_inst_device_prefault(&le_inst_devices[i]));
    }
  }
  if (!ok) {
    le_instruments_destroy(e);
    return 0;
  }
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
      le_inst_devices[i].init(dev_at(e, i, k), 48000); /* configure re-initialises them */
      le_inst_devices[i].set_voice_limit(dev_at(e, i, k), LE_INST_VOICES);
      le_inst_devices[i].share_clock(dev_at(e, i, k), &e->inst_clock);
    }
  }
  le_budget_init(e);
  memset(e->inst_dev_used, 0, sizeof(e->inst_dev_used));
  e->inst_dev_rate = 48000;
  ring_init(&e->inst_ring, e->inst_ring_storage, LE_INST_EVENT_CAPACITY);
  ring_init(&e->inst_release_ring, e->inst_release_storage,
            LE_INST_RELEASE_CAPACITY);
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    e->inst_patch_requested[k] = -1;
    store_i32(&e->a_inst_patch[k], -1);
    store_i32(&e->a_inst_param_patch[k], -1);
  }
  return 1;
}

void le_instruments_destroy(le_engine* e) {
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) le_fx_slot_clear(&e->inst_fx[k]);
  le_rt_free(e->synth);
  le_rt_free(e->inst_bus);
  le_rt_free(e->inst_budget);
  e->inst_budget = NULL;
  e->synth = NULL;
  e->inst_bus = NULL;
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    /* samples live apart from the instances that play them */
    for (int k = 0; e->dev[i] != NULL && le_inst_devices[i].id == LE_INST_DEVICE_SAMPLER &&
                    k < LE_MAX_INSTRUMENTS; ++k) {
      le_sampler_free_samples((le_sampler*)dev_at(e, i, k));
    }
    for (int k = 0; e->dev[i] != NULL && k < LE_MAX_INSTRUMENTS; ++k) {
      le_pad_samples_free(le_inst_device_pads(le_inst_devices[i].id, dev_at(e, i, k)));
    }
    for (int k = 0; e->dev[i] != NULL && le_inst_devices[i].id == LE_INST_DEVICE_RACK &&
                    k < LE_MAX_INSTRUMENTS; ++k) {
      le_rack_free_sets((le_rack*)dev_at(e, i, k));
    }
    le_rt_free(e->dev[i]);
    e->dev[i] = NULL;
  }
}

void le_instruments_reset(le_engine* e, int32_t sample_rate) {
  if (e->synth == NULL) return;
  le_synth* s = (le_synth*)e->synth;
  le_synth_init(s, sample_rate, LE_SYNTH_MAX_VOICES, LE_INST_SYNTH_SEED);
  le_synth_set_voice_limit(s, LE_INST_VOICES);
  le_budget_init(e);
  e->inst_clock = 0;
  le_synth_share_clock(s, &e->inst_clock);
  ring_init(&e->inst_ring, e->inst_ring_storage, LE_INST_EVENT_CAPACITY);
  ring_init(&e->inst_release_ring, e->inst_release_storage,
            LE_INST_RELEASE_CAPACITY);
  e->inst_seq = 0;
  atomic_store_explicit(&e->a_inst_seq_pub, 0u, memory_order_relaxed);
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    le_fx_slot_clear(&e->inst_fx[k]);
    e->inst_patch_requested[k] = -1;
    e->inst_param_seen[k] = 0;
    atomic_store_explicit(&e->a_inst_param_rev[k], 0u, memory_order_relaxed);
    for (int p = 0; p < 3; ++p) store_f32(&e->a_inst_param_bits[k][p], 0.0f);
    store_i32(&e->a_inst_param_patch[k], -1);
    store_i32(&e->a_inst_patch[k], -1);
    store_i32(&e->a_inst_voices[k], 0);
    store_f32(&e->a_inst_peak_bits[k], 0.0f);
    /* A device instance no slot was given since its last init at this rate
     * is still what that init left: only a slot playing it reaches its
     * state (notes, parameters, render, the notes' budget), and a cut on it
     * writes what is already there. */
    for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      if (e->inst_dev_used[k][i] || sample_rate != e->inst_dev_rate) {
        le_inst_devices[i].init(dev_at(e, i, k), sample_rate);
        le_inst_devices[i].set_voice_limit(dev_at(e, i, k), LE_INST_VOICES);
        le_inst_devices[i].share_clock(dev_at(e, i, k), &e->inst_clock);
        e->inst_dev_used[k][i] = 0;
      }
    }
    e->inst_device[k] = LE_INST_DEVICE_NONE;
    e->inst_device_slots &= ~(1u << k);
    e->inst_device_requested[k] = LE_INST_DEVICE_NONE;
    e->inst_device_request[k] = 0;
    e->dev_param_seen[k] = 0;
    e->dev_request[k] = 0;
    e->dev_values_wait[k] = 0;
    atomic_store_explicit(&e->a_dev_param_rev[k], 0u, memory_order_relaxed);
    atomic_store_explicit(&e->a_dev_param_request[k], 0u, memory_order_relaxed);
    store_i32(&e->a_inst_device[k], LE_INST_DEVICE_NONE);
  }
  e->inst_dev_rate = sample_rate;
  atomic_store_explicit(&e->a_voices_stolen, 0u, memory_order_relaxed);
  atomic_store_explicit(&e->a_voices_stolen_hard, 0u, memory_order_relaxed);
  atomic_store_explicit(&e->a_inst_events_refused, 0u, memory_order_relaxed);
  atomic_store_explicit(&e->a_inst_fallback_blocks, 0u, memory_order_relaxed);
  atomic_store_explicit(&e->a_inst_sustain_refused, 0u, memory_order_relaxed);
  atomic_store_explicit(&e->a_inst_sustain_mask, 0u, memory_order_relaxed);
  memset(e->inst_routes, 0, sizeof(e->inst_routes));
  memset(e->inst_remap_index, 0, sizeof(e->inst_remap_index));
  memset(e->inst_remap_insts, 0, sizeof(e->inst_remap_insts));
  memset(e->inst_remap_first, 0, sizeof(e->inst_remap_first));
  memset(e->inst_listen, 0, sizeof(e->inst_listen));
  store_i32(&e->a_inst_routes_live, 0);
  store_i32(&e->a_inst_routes_seen, 0);
  e->inst_routes_active = &e->inst_routes[0];
  e->inst_remap_active = e->inst_remap_index[0];
  e->inst_remap_insts_active = e->inst_remap_insts[0];
  e->inst_remap_first_active = e->inst_remap_first[0];
  e->inst_listen_active = e->inst_listen[0];
  memset(e->inst_expr_port, -1, sizeof(e->inst_expr_port));
  atomic_fetch_add_explicit(&e->a_synth_epoch, 1u, memory_order_release);
}

/* ---- control thread ---- */

static int configured(le_engine* e) {
  return atomic_load_explicit(&e->a_configured, memory_order_acquire) != 0;
}

/* Stores a slot's three parameters stamped with `patch`, then bumps its
 * revision (release); see the header comment for the consistency it gives. */
static void publish_params(le_engine* e, int32_t slot, int32_t patch,
                           const float* v) {
  for (int p = 0; p < 3; ++p) store_f32(&e->a_inst_param_bits[slot][p], v[p]);
  store_i32(&e->a_inst_param_patch[slot], patch);
  atomic_fetch_add_explicit(&e->a_inst_param_rev[slot], 1u, memory_order_release);
}

static float clamp100(float v) { return v < 0.0f ? 0.0f : v > 100.0f ? 100.0f : v; }

static int push_event(le_engine* e, le_inst_ring* r, uint32_t origin,
                      uint8_t kind, uint8_t slot, uint8_t note,
                      uint8_t velocity) {
  const le_inst_event ev = {e->inst_seq + 1u, origin, kind, slot, note, velocity};
  if (!ring_push(r, &ev)) return 0;
  e->inst_seq++;
  atomic_store_explicit(&e->a_inst_seq_pub, e->inst_seq, memory_order_release);
  return 1;
}

LE_EXPORT int32_t le_engine_set_instrument(le_engine* engine, int32_t slot,
                                           int32_t patch, const float* params) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS || patch < -1) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  float v[3] = {0.0f, 0.0f, 0.0f};
  if (patch >= 0) {
    const le_synth_patch* p = le_synth_patch_at(patch);
    if (p == NULL) return LE_ERR_UNKNOWN_PATCH;
    for (int i = 0; i < 3; ++i) {
      if (params != NULL && params[i] != params[i]) return LE_ERR_INVALID;
      v[i] = params != NULL ? clamp100(params[i]) : p->defaults[i];
    }
  }
  /* The values first, stamped for the new patch (the callback ignores them
   * until it plays that patch), then the ordered patch event. */
  float old[3];
  for (int i = 0; i < 3; ++i) old[i] = load_f32(&engine->a_inst_param_bits[slot][i]);
  const int32_t old_patch = load_i32(&engine->a_inst_param_patch[slot]);
  publish_params(engine, slot, patch, v);
  if (!push_event(engine, &engine->inst_ring, 0u, LE_INST_SET_PATCH,
                  (uint8_t)slot,
                  patch < 0 ? (uint8_t)LE_INST_NO_PATCH : (uint8_t)patch, 0)) {
    publish_params(engine, slot, old_patch, old);
    return LE_ERR_CAPACITY;
  }
  engine->inst_patch_requested[slot] = patch;
  engine->inst_device_requested[slot] = LE_INST_DEVICE_NONE;
  return LE_OK;
}

/* Each device's parameter count, default and range (a known device). */
static int32_t device_params(int32_t device) { return le_inst_device_find(device)->params; }

static float device_clamp(int32_t device, int32_t p, float v) {
  return le_inst_device_find(device)->clamp(p, v);
}

static float device_default(int32_t device, int32_t p) {
  return le_inst_device_find(device)->def(p);
}

static int known_device(int32_t device) { return le_inst_device_find(device) != NULL; }

/* Stores the first `n` of a slot's device parameters stamped with
 * `request`, then bumps its
 * revision (release), as publish_params does for a patch. Operator's
 * user waves are built here first, on this thread, and handed over: the
 * callback takes them with the values and builds nothing. `device` may be
 * LE_INST_DEVICE_NONE: a refused change puts back a slot that had none. */
static void publish_device_params(le_engine* e, int32_t slot, int32_t device, uint32_t request,
                                  const float* v, int32_t n) {
  const le_inst_device* dv = le_inst_device_find(device);
  if (dv != NULL && dv->prepare_values != NULL) {
    dv->prepare_values(dev_at(e, (int)(dv - le_inst_devices), slot), v);
  }
  for (int p = 0; p < n; ++p) {
    store_f32(&e->a_dev_param_bits[slot][p], v[p]);
  }
  atomic_store_explicit(&e->a_dev_param_request[slot], request,
                        memory_order_relaxed);
  atomic_fetch_add_explicit(&e->a_dev_param_rev[slot], 1u, memory_order_release);
}

LE_EXPORT int32_t le_engine_set_instrument_device(le_engine* engine,
                                                  int32_t slot, int32_t device,
                                                  const float* values) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS ||
      !known_device(device)) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const int32_t n = device_params(device);
  float v[LE_INST_DEVICE_MAX_PARAMS];
  for (int p = 0; p < n; ++p) {
    if (values != NULL && values[p] != values[p]) return LE_ERR_INVALID;
    v[p] = values != NULL ? device_clamp(device, p, values[p]) : device_default(device, p);
  }
  float old[LE_INST_DEVICE_MAX_PARAMS];
  for (int p = 0; p < LE_INST_DEVICE_MAX_PARAMS; ++p) {
    old[p] = load_f32(&engine->a_dev_param_bits[slot][p]);
  }
  /* The values are stamped with this request, the sequence number its
   * event takes: the callback applies them only once the slot plays that
   * request, so the voices it cuts fade in their own values, and values
   * a refused push leaves behind belong to nothing the slot plays. */
  const uint32_t request = engine->inst_seq + 1u;
  const uint32_t old_request = atomic_load_explicit(
      &engine->a_dev_param_request[slot], memory_order_relaxed);
  publish_device_params(engine, slot, device, request, v, n);
  if (!push_event(engine, &engine->inst_ring, 0u, LE_INST_SET_DEVICE,
                  (uint8_t)slot, (uint8_t)device, 0)) {
    /* every stored value back, stamped with the request that had them */
    publish_device_params(engine, slot, engine->inst_device_requested[slot], old_request, old,
                          LE_INST_DEVICE_MAX_PARAMS);
    return LE_ERR_CAPACITY;
  }
  engine->inst_patch_requested[slot] = -1;
  engine->inst_device_requested[slot] = device;
  engine->inst_device_request[slot] = request;
  return LE_OK;
}

LE_EXPORT int32_t le_engine_set_instrument_device_param(le_engine* engine,
                                                        int32_t slot,
                                                        int32_t param,
                                                        float value) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS || param < 0 ||
      value != value) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const int32_t device = engine->inst_device_requested[slot];
  if (device == LE_INST_DEVICE_NONE) return LE_ERR_NO_INSTRUMENT;
  if (param >= device_params(device)) return LE_ERR_INVALID;
  float v[LE_INST_DEVICE_MAX_PARAMS];
  for (int p = 0; p < device_params(device); ++p) {
    v[p] = load_f32(&engine->a_dev_param_bits[slot][p]);
  }
  v[param] = device_clamp(device, param, value);
  publish_device_params(engine, slot, device, engine->inst_device_request[slot], v,
                        device_params(device));
  return LE_OK;
}

LE_EXPORT int32_t le_engine_set_instrument_device_params(le_engine* engine,
                                                         int32_t slot,
                                                         const float* values) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS || values == NULL) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const int32_t device = engine->inst_device_requested[slot];
  if (device == LE_INST_DEVICE_NONE) return LE_ERR_NO_INSTRUMENT;
  const int32_t n = device_params(device);
  float v[LE_INST_DEVICE_MAX_PARAMS];
  for (int p = 0; p < n; ++p) {
    if (values[p] != values[p]) return LE_ERR_INVALID;
    v[p] = device_clamp(device, p, values[p]);
  }
  publish_device_params(engine, slot, device, engine->inst_device_request[slot], v, n);
  return LE_OK;
}

/* Whether the memory has room for `bytes` of a sound. The effects and racks that
 * were replaced go for it, then old Undo steps, as they are after the overdub
 * that has just ended. */
static int sound_fits(le_engine* e, int64_t bytes) {
  le_engine_drain_events(e);
  le_instruments_collect(e);
  return le_mem_ask_sound(e, bytes, le_take_step_bytes(e));
}

/* Whether it has room for a strip of these effects. None at all always fit, and
 * bad ones are left to the strip to refuse. */
static int effects_fit(le_engine* e, const int32_t* effects, int32_t count, const float* values,
                       const le_inst_fx_sound* sounds) {
  if (count == 0) return 1;
  const int64_t bytes = le_fx_strip_bytes(e->inst_dev_rate, effects, count, values, sounds);
  return bytes == 0 || sound_fits(e, bytes);
}

LE_EXPORT int32_t le_engine_instrument_sound_fits(le_engine* engine, int64_t bytes) {
  if (engine == NULL || !configured(engine)) return 0;
  le_engine_drain_events(engine);
  le_instruments_collect(engine);
  return le_mem_sound_fits(engine, bytes, le_take_step_bytes(engine));
}

LE_EXPORT int64_t le_engine_instrument_effects_bytes(le_engine* engine, const int32_t* effects,
                                                     int32_t count, const float* values,
                                                     const le_inst_fx_sound* sounds) {
  if (engine == NULL || count == 0) return 0;
  return le_fx_strip_bytes(engine->inst_dev_rate, effects, count, values, sounds);
}

LE_EXPORT int64_t le_engine_instrument_device_bytes(int32_t device) {
  const le_inst_device* dv = le_inst_device_find(device);
  return dv != NULL ? (int64_t)le_inst_device_prefault(dv) : 0;
}

LE_EXPORT int32_t le_engine_set_instrument_effects(le_engine* engine, int32_t slot,
                                                   const int32_t* effects, int32_t count,
                                                   const float* values,
                                                   const le_inst_fx_sound* sounds) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  le_fx_slot* s = &engine->inst_fx[slot];
  int32_t result = LE_ERR_CAPACITY;
  if (effects_fit(engine, effects, count, values, sounds)) {
    result = le_fx_slot_set(s, engine->inst_dev_rate, effects, count, values, sounds);
  }
  /* the slot plays on without any, not through those of the sound before */
  if (result == LE_ERR_CAPACITY) {
    (void)le_fx_slot_set(s, engine->inst_dev_rate, NULL, 0, NULL, NULL);
  }
  return result;
}

LE_EXPORT int32_t le_engine_set_instrument_effect_params(le_engine* engine, int32_t slot,
                                                         int32_t index, int32_t effect,
                                                         const float* values) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  return le_fx_slot_set_params(&engine->inst_fx[slot], index, effect, values);
}

static le_rack* rack_at(le_engine* e, int32_t slot) {
  return (le_rack*)le_instruments_device(e, LE_INST_DEVICE_RACK, slot);
}

void le_instruments_collect(le_engine* e) {
  if (rack_at(e, 0) == NULL) return;
  for (int32_t k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    le_rack_collect(rack_at(e, k));
    le_fx_slot_collect(&e->inst_fx[k]);
    for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      le_inst_device_collect_samples(le_inst_devices[i].id, dev_at(e, i, k));
    }
  }
}

/* The instance of `device` that slot `slot` plays, or with `chain` 0 or more
 * that chain of the rack begun on it; NULL when there is none. */
static void* instance_at(le_engine* e, int32_t device, int32_t slot, int32_t chain) {
  if (e == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS || chain < -1) return NULL;
  if (chain >= 0) return le_rack_chain_device(rack_at(e, slot), chain, device);
  return le_instruments_device(e, device, slot);
}

/* What tells the samples of a chain from others: where they play, and `is`. */
static void chain_plays(le_engine* e, int32_t slot, int32_t chain, const void* zone, size_t bytes,
                        const double is[4], const le_sampler_warp* warp) {
  le_rack* r = chain >= 0 ? rack_at(e, slot) : NULL;
  le_rack_plays(r, chain, zone, bytes);
  le_rack_plays(r, chain, is, 4 * sizeof(*is));
  le_rack_plays(r, chain, warp, offsetof(le_sampler_warp, frames));
}

LE_EXPORT int32_t le_engine_set_instrument_wavetable(le_engine* engine, int32_t slot,
                                                     int32_t chain, int32_t osc,
                                                     const float* samples,
                                                     int32_t frames) {
  le_wavetable* w = (le_wavetable*)instance_at(engine, LE_INST_DEVICE_WAVETABLE, slot, chain);
  if (w == NULL || osc < 0 || osc > 1 || frames < 0 || frames > LE_WT_FRAMES_MAX || (frames > 0 && samples == NULL)) {
    return LE_ERR_INVALID;
  }
  chain_plays(engine, slot, chain, &osc, sizeof(osc), (double[4]){frames}, NULL);
  return le_wavetable_prepare_table(w, osc, samples, frames) == 0 ? LE_OK : LE_ERR_INVALID;
}


/* Whether the memory has room for one sample, old Undo steps given up for it. A
 * bad size is left to the device to refuse. */
static int sample_fits(le_engine* e, int32_t frames, int32_t channels, int is16) {
  if (frames < 1 || channels < 1 || channels > 2) return 1;
  return sound_fits(e, (int64_t)frames * channels *
                           (int64_t)(is16 ? sizeof(int16_t) : sizeof(float)));
}

static int32_t sampler_result(int32_t r) {
  return r == 0 ? LE_OK : r == -2 ? LE_ERR_CAPACITY : LE_ERR_INVALID;
}

LE_EXPORT int32_t le_engine_begin_instrument_samples(le_engine* engine, int32_t slot,
                                                     int32_t chain) {
  le_sampler* d = (le_sampler*)instance_at(engine, LE_INST_DEVICE_SAMPLER, slot, chain);
  return d == NULL ? LE_ERR_INVALID : sampler_result(le_sampler_begin_samples(d));
}

LE_EXPORT int32_t le_engine_add_instrument_sample(le_engine* engine, int32_t slot,
                                                  int32_t chain, const float* zone, const int16_t* int16,
                                                  const float* float32, int32_t frames,
                                                  int32_t channels, double sample_rate,
                                                  const int32_t* markers,
                                                  int32_t marker_count,
                                                  const le_sampler_warp* warp) {
  le_sampler* d = (le_sampler*)instance_at(engine, LE_INST_DEVICE_SAMPLER, slot, chain);
  if (d == NULL) return LE_ERR_INVALID;
  if (!sample_fits(engine, frames, channels, int16 != NULL)) return LE_ERR_CAPACITY;
  chain_plays(engine, slot, chain, zone, LE_SAMPLER_ZONE_SETTINGS * sizeof(*zone),
              (double[4]){sample_rate, frames, channels, marker_count}, warp);
  return sampler_result(le_sampler_add_sample(d, zone, int16, float32, frames, channels,
                                              sample_rate, markers, marker_count, warp));
}

LE_EXPORT int32_t le_engine_share_instrument_sample(le_engine* engine, int32_t slot,
                                                    int32_t chain, const float* zone, int32_t of,
                                                    const int32_t* markers,
                                                    int32_t marker_count,
                                                    const le_sampler_warp* warp) {
  le_sampler* d = (le_sampler*)instance_at(engine, LE_INST_DEVICE_SAMPLER, slot, chain);
  chain_plays(engine, slot, chain, zone, LE_SAMPLER_ZONE_SETTINGS * sizeof(*zone),
              (double[4]){of, marker_count}, warp);
  return sampler_result(le_sampler_share_sample(d, zone, of, markers, marker_count, warp));
}

LE_EXPORT int32_t le_engine_commit_instrument_samples(le_engine* engine, int32_t slot,
                                                      int32_t chain) {
  le_sampler* d = (le_sampler*)instance_at(engine, LE_INST_DEVICE_SAMPLER, slot, chain);
  return d == NULL ? LE_ERR_INVALID : sampler_result(le_sampler_commit_samples(d));
}


/* The pad samples of the instance of `device`, or NULL. */
static le_pad_samples* pads_at(le_engine* e, int32_t device, int32_t slot, int32_t chain) {
  return le_inst_device_pads(device, instance_at(e, device, slot, chain));
}

LE_EXPORT int32_t le_engine_begin_pad_samples(le_engine* engine, int32_t device, int32_t slot,
                                              int32_t chain) {
  return sampler_result(le_pad_samples_begin(pads_at(engine, device, slot, chain)));
}

LE_EXPORT int32_t le_engine_add_pad_sample(le_engine* engine, int32_t device, int32_t slot,
                                           int32_t chain, const double* zone,
                                           const int16_t* int16, const float* float32,
                                           int32_t frames, int32_t channels,
                                           int32_t sample_rate, const int32_t* markers,
                                           int32_t marker_count) {
  le_pad_samples* d = pads_at(engine, device, slot, chain);
  if (d == NULL) return LE_ERR_INVALID;
  if (!sample_fits(engine, frames, channels, int16 != NULL)) return LE_ERR_CAPACITY;
  chain_plays(engine, slot, chain, zone, LE_PAD_SAMPLE_SETTINGS * sizeof(*zone),
              (double[4]){sample_rate, frames, channels, marker_count}, NULL);
  return sampler_result(le_pad_samples_add(d, zone, int16, float32, frames, channels,
                                           sample_rate, markers, marker_count));
}

LE_EXPORT int32_t le_engine_share_pad_sample(le_engine* engine, int32_t device, int32_t slot,
                                             int32_t chain, const double* zone, int32_t of,
                                             const int32_t* markers, int32_t marker_count) {
  chain_plays(engine, slot, chain, zone, LE_PAD_SAMPLE_SETTINGS * sizeof(*zone),
              (double[4]){of, marker_count}, NULL);
  return sampler_result(le_pad_samples_share(pads_at(engine, device, slot, chain), zone, of,
                                             markers, marker_count));
}

LE_EXPORT int32_t le_engine_commit_pad_samples(le_engine* engine, int32_t device, int32_t slot,
                                               int32_t chain) {
  return sampler_result(le_pad_samples_commit(pads_at(engine, device, slot, chain)));
}

LE_EXPORT int32_t le_engine_begin_instrument_rack(le_engine* engine, int32_t slot) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  return le_rack_begin(rack_at(engine, slot));
}

LE_EXPORT int32_t le_engine_add_rack_chain(le_engine* engine, int32_t slot,
                                           const le_inst_chain* chain, const float* values) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const le_inst_device* dv = chain != NULL ? le_inst_device_find(chain->device) : NULL;
  if (dv != NULL && !sound_fits(engine, (int64_t)dv->size)) return LE_ERR_CAPACITY;
  return le_rack_add_chain(rack_at(engine, slot), chain, values);
}

LE_EXPORT int32_t le_engine_set_rack_chain_effects(le_engine* engine, int32_t slot,
                                                   int32_t chain, const int32_t* effects,
                                                   int32_t count, const float* values,
                                                   const le_inst_fx_sound* sounds) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  if (!effects_fit(engine, effects, count, values, sounds)) return LE_ERR_CAPACITY;
  return le_rack_set_effects(rack_at(engine, slot), chain, effects, count, values, sounds);
}

LE_EXPORT int32_t le_engine_set_rack_chain_note_effects(le_engine* engine, int32_t slot,
                                                        int32_t chain, const int32_t* effects,
                                                        int32_t count, const float* values) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  return le_rack_set_note_effects(rack_at(engine, slot), chain, effects, count, values);
}

LE_EXPORT int32_t le_engine_commit_instrument_rack(le_engine* engine, int32_t slot) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  return le_rack_commit(rack_at(engine, slot));
}

LE_EXPORT int32_t le_engine_set_instrument_param(le_engine* engine, int32_t slot,
                                                 int32_t param, float value) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS || param < 0 ||
      param > 2 || value != value) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const int32_t patch = engine->inst_patch_requested[slot];
  if (patch < 0) return LE_ERR_NO_INSTRUMENT;
  float v[3];
  for (int p = 0; p < 3; ++p) v[p] = load_f32(&engine->a_inst_param_bits[slot][p]);
  v[param] = clamp100(value);
  publish_params(engine, slot, patch, v);
  return LE_OK;
}

LE_EXPORT int32_t le_engine_set_notes_room(le_engine* engine, int32_t ns_per_frame) {
  if (engine == NULL || ns_per_frame < 0) return LE_ERR_INVALID;
  return le_push(engine, LE_CMD_SET_NOTES_ROOM, ns_per_frame, 0.0f);
}

LE_EXPORT int32_t le_engine_reset_instrument(le_engine* engine, int32_t slot) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) {
    return LE_ERR_INVALID;
  }
  return le_push(engine, LE_CMD_INSTRUMENT_RESET, slot, 0.0f);
}

LE_EXPORT int32_t le_engine_instrument_note_on(le_engine* engine, int32_t slot,
                                               uint32_t origin, int32_t note,
                                               int32_t velocity) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS || note < 0 ||
      note > 127 || velocity < 1 || velocity > 127) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  if (!le_instrument_requested(engine, slot)) return LE_ERR_NO_INSTRUMENT;
  /* keep room for one patch change per slot */
  if (ring_free(&engine->inst_ring) <= LE_MAX_INSTRUMENTS ||
      !push_event(engine, &engine->inst_ring, origin | LE_INST_CONTROL_ORIGIN,
                  LE_INST_NOTE_ON, (uint8_t)slot, (uint8_t)note,
                  (uint8_t)velocity)) {
    atomic_fetch_add_explicit(&engine->a_inst_events_refused, 1u,
                              memory_order_relaxed);
    return LE_ERR_CAPACITY;
  }
  return LE_OK;
}

LE_EXPORT int32_t le_engine_instrument_chord_on(le_engine* engine,
                                                int32_t slot, uint32_t origin,
                                                const int32_t* notes,
                                                int32_t count,
                                                int32_t velocity) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS ||
      notes == NULL || count < 1 || count > LE_INST_CHORD_NOTES ||
      velocity < 1 || velocity > 127) {
    return LE_ERR_INVALID;
  }
  for (int32_t n = 0; n < count; ++n) {
    if (notes[n] < 0 || notes[n] > 127) return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  if (!le_instrument_requested(engine, slot)) return LE_ERR_NO_INSTRUMENT;
  /* all or nothing, keeping room for one patch change per slot */
  if (ring_free(&engine->inst_ring) <= (uint32_t)(LE_MAX_INSTRUMENTS + count - 1)) {
    atomic_fetch_add_explicit(&engine->a_inst_events_refused, 1u,
                              memory_order_relaxed);
    return LE_ERR_CAPACITY;
  }
  for (int32_t n = 0; n < count; ++n) {
    /* the first note is an ordinary strike (it replaces the origin's held
     * voice), the others join it */
    push_event(engine, &engine->inst_ring, origin | LE_INST_CONTROL_ORIGIN,
               n == 0 ? LE_INST_NOTE_ON : LE_INST_CHORD_NOTE_ON, (uint8_t)slot,
               (uint8_t)notes[n], (uint8_t)velocity);
  }
  return LE_OK;
}

LE_EXPORT int32_t le_engine_instrument_note_off(le_engine* engine,
                                                uint32_t origin) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  if (!push_event(engine, &engine->inst_release_ring,
                  origin | LE_INST_CONTROL_ORIGIN, LE_INST_NOTE_OFF, 0, 0, 0)) {
    return LE_ERR_CAPACITY;
  }
  return LE_OK;
}

LE_EXPORT int32_t le_engine_instrument_sustain(le_engine* engine, int32_t slot,
                                               uint32_t origin, int32_t on) {
  if (engine == NULL || slot < 0 || slot >= LE_MAX_INSTRUMENTS) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const uint32_t o = origin | LE_INST_CONTROL_ORIGIN;
  if (!on) {
    return push_event(engine, &engine->inst_release_ring, o,
                      LE_INST_SUSTAIN_OFF, (uint8_t)slot, 0, 0)
               ? LE_OK
               : LE_ERR_CAPACITY;
  }
  if (!le_instrument_requested(engine, slot)) return LE_ERR_NO_INSTRUMENT;
  if (ring_free(&engine->inst_ring) <= LE_MAX_INSTRUMENTS ||
      !push_event(engine, &engine->inst_ring, o, LE_INST_SUSTAIN_ON,
                  (uint8_t)slot, 0, 0)) {
    return LE_ERR_CAPACITY;
  }
  return LE_OK;
}

static int routes_valid(const le_inst_routes* r) {
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    const le_inst_route* q = &r->inst[k];
    if ((q->midi_enabled != 0 && q->midi_enabled != 1) ||
        (q->resting != 0 && q->resting != 1) || q->port < 0 ||
        q->port >= LE_MAX_MIDI_PORTS || q->channel < 0 || q->channel > 16 ||
        q->low < 0 || q->high > 127 || q->low > q->high ||
        q->remap_count < 0 || q->remap_count > LE_INST_MAX_REMAPS) {
      return 0;
    }
    for (int m = 0; m < q->remap_count; ++m) {
      const le_inst_remap* x = &q->remaps[m];
      if (x->port < 0 || x->port >= LE_MAX_MIDI_PORTS || x->channel < 0 ||
          x->channel > 16 ||
          (x->kind != LE_INST_REMAP_NOTE && x->kind != LE_INST_REMAP_CC) ||
          x->number < 0 || x->number > 127 || x->count < 1 ||
          x->count > LE_INST_REMAP_NOTES) {
        return 0;
      }
      for (int n = 0; n < x->count; ++n) {
        if (x->notes[n] < 0 || x->notes[n] > 127) return 0;
      }
    }
  }
  return 1;
}

LE_EXPORT int32_t le_engine_set_instrument_routes(le_engine* engine,
                                                  const le_inst_routes* routes) {
  if (engine == NULL || routes == NULL || !routes_valid(routes)) {
    return LE_ERR_INVALID;
  }
  if (!configured(engine)) return LE_ERR_NOT_RUNNING;
  const int running = load_i32(&engine->a_running) != 0;
  const int32_t live = load_i32(&engine->a_inst_routes_live);
  /* The callback may still read the other table until it has acknowledged
   * the current one. The acquire pairs with the callback's release of the
   * acknowledgement, so its last reads of the other table happen before the
   * copy below overwrites it. Stopped, no callback reads either table, so
   * the check is skipped, but only the callback acknowledges: a table
   * published while stopped stays unacknowledged until the first block
   * after the start (#1814), which still reads the table it held as `prev`
   * to retire moved routes. */
  if (running && atomic_load_explicit(&engine->a_inst_routes_seen,
                                      memory_order_acquire) != live) {
    return LE_ERR_NOT_READY;
  }
  const int32_t next = 1 - live;
  engine->inst_routes[next] = *routes;
  uint16_t(*index)[2][128] = engine->inst_remap_index[next];
  uint8_t(*insts)[2][128] = engine->inst_remap_insts[next];
  uint8_t(*first)[LE_MAX_MIDI_PORTS][2][128] = engine->inst_remap_first[next];
  uint8_t(*listen)[16] = engine->inst_listen[next];
  memset(index, 0, sizeof(engine->inst_remap_index[next]));
  memset(insts, 0, sizeof(engine->inst_remap_insts[next]));
  memset(listen, 0, sizeof(engine->inst_listen[next]));
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    const le_inst_route* q = &routes->inst[k];
    /* the callback never visits an instrument whose MIDI is off or resting:
     * its remaps admit nothing and it listens nowhere */
    if (!q->midi_enabled || q->resting) continue;
    for (int c = 0; c < 16; ++c) {
      if (q->channel == 0 || q->channel == c + 1) {
        listen[q->port][c] |= (uint8_t)(1u << k);
      }
    }
    for (int m = routes->inst[k].remap_count - 1; m >= 0; --m) {
      const le_inst_remap* x = &routes->inst[k].remaps[m];
      index[x->port][x->kind][x->number] |=
          x->channel == 0 ? 0xFFFFu : (uint16_t)(1u << (x->channel - 1));
      insts[x->port][x->kind][x->number] |= (uint8_t)(1u << k);
      first[k][x->port][x->kind][x->number] = (uint8_t)m; /* lowest wins */
    }
  }
  /* Release: the callback that loads `next` sees the whole table. */
  atomic_store_explicit(&engine->a_inst_routes_live, next,
                        memory_order_release);
  return LE_OK;
}

/* ---- audio thread ---- */

/* The device slot k plays (its entry and instance in `inst`), or NULL when
 * it plays a patch or nothing. */
static const le_inst_device* slot_device(le_engine* e, int32_t k, void** inst) {
  const le_inst_device* dv = le_inst_device_find(e->inst_device[k]);
  if (dv != NULL) *inst = dev_at(e, (int)(dv - le_inst_devices), k);
  return dv;
}

/* The fading voices of the device instance slot k plays. */
static int32_t slot_device_fading(le_engine* e, int32_t k) {
  void* d = NULL;
  const le_inst_device* dv = slot_device(e, k, &d);
  return dv != NULL ? dv->fading(d) : 0;
}

/* Whether slot k plays anything (a patch or a device). */
static int slot_plays(le_engine* e, const le_synth* s, int32_t k) {
  return s->inst[k].patch >= 0 || e->inst_device[k] != LE_INST_DEVICE_NONE;
}

static void apply_device_params(le_engine* e, int k);

void le_inst_note_on(le_engine* e, int32_t k, uint32_t origin, int32_t note,
                     int32_t velocity, int chord) {
  le_synth* s = (le_synth*)e->synth;
  if (e->dev_values_wait[k]) apply_device_params(e, k);
  void* d = NULL;
  const le_inst_device* dv = slot_device(e, k, &d);
  if (dv != NULL) {
    dv->note_on(d, origin, note, velocity, chord);
  } else if (chord) {
    le_synth_note_on_chord(s, k, origin, note, velocity);
  } else {
    le_synth_note_on(s, k, origin, note, velocity);
  }
}

/* A note to slot k: at once, or through the line. */
static void slot_note_on(le_engine* e, int32_t k, uint32_t origin, int32_t note,
                         int32_t velocity, int chord) {
  if (!e->inst_notes_timed ||
      !le_budget_press(e, chord ? LE_BUDGET_CHORD_NOTE : LE_BUDGET_NOTE, k, origin,
                       note, velocity)) {
    le_inst_note_on(e, k, origin, note, velocity, chord);
  }
}

/* A note-off reaches every instrument, whatever it plays. */
void le_inst_note_off(le_engine* e, uint32_t origin) {
  le_synth_note_off((le_synth*)e->synth, origin);
  for (int k = 0; (e->inst_device_slots >> k) != 0u; ++k) {
    void* d = NULL;
    const le_inst_device* dv = slot_device(e, k, &d);
    if (dv != NULL) dv->note_off(d, origin);
  }
}

static void all_note_off(le_engine* e, uint32_t origin) {
  if (!e->inst_notes_timed || !le_budget_release(e, LE_BUDGET_NOTE_OFF, -1, origin)) {
    le_inst_note_off(e, origin);
  }
}

/* A pedal on slot k; let go, k -1 is every slot. */
void le_inst_pedal(le_engine* e, int32_t k, uint32_t origin, int on) {
  le_synth* s = (le_synth*)e->synth;
  void* d = NULL;
  if (k < 0) {
    le_synth_sustain_off(s, origin); /* passes over slots no pedal holds */
    for (int j = 0; (e->inst_device_slots >> j) != 0u; ++j) {
      const le_inst_device* dv = slot_device(e, j, &d);
      if (dv != NULL) dv->sustain(d, origin, 0);
    }
    return;
  }
  const le_inst_device* dv = slot_device(e, k, &d);
  if (dv == NULL) {
    if (le_synth_sustain(s, k, origin, on) == 0) return;
  } else {
    if (dv->sustain(d, origin, on) == 0) return;
    s->sustain_refused++; /* one count for every instrument */
  }
  atomic_store_explicit(&e->a_inst_sustain_refused, s->sustain_refused,
                        memory_order_relaxed);
}

static void slot_sustain(le_engine* e, int32_t k, uint32_t origin, int on) {
  const int waits = e->inst_notes_timed &&
                    (on ? le_budget_press(e, LE_BUDGET_PEDAL, k, origin, 0, 0)
                        : le_budget_release(e, LE_BUDGET_PEDAL_OFF, k, origin));
  if (!waits) le_inst_pedal(e, k, origin, on);
}

static void slot_expression(le_engine* e, le_synth* s, int32_t k, int32_t kind,
                            float value) {
  void* d = NULL;
  const le_inst_device* dv = slot_device(e, k, &d);
  if (dv != NULL) {
    dv->expression(d, kind, value);
  } else {
    le_synth_expression(s, k, kind, value);
  }
}

/* le_synth_release_matching on slot k (-1: every slot), devices included. */
static void slot_release_matching(le_engine* e, le_synth* s, int32_t k,
                                  uint32_t mask, uint32_t value) {
  le_budget_forget(e, k, mask, value);
  le_synth_release_matching(s, k, mask, value);
  for (int j = 0; j < LE_MAX_INSTRUMENTS; ++j) {
    if (k >= 0 && j != k) continue;
    void* d = NULL;
    const le_inst_device* dv = slot_device(e, j, &d);
    if (dv != NULL) dv->release_matching(d, mask, value);
  }
}

/* Whether a held voice of `origin` sounds on slot k (-1: on any slot). */
int le_inst_held(le_engine* e, int32_t k, uint32_t origin) {
  if (le_synth_held((le_synth*)e->synth, k, origin)) return 1;
  for (int j = 0; j < LE_MAX_INSTRUMENTS; ++j) {
    if (k >= 0 && j != k) continue;
    void* d = NULL;
    const le_inst_device* dv = slot_device(e, j, &d);
    if (dv != NULL && dv->held(d, origin)) return 1;
  }
  return 0;
}

/* The same, or waits to sound. */
static int slot_held(le_engine* e, int32_t k, uint32_t origin) {
  return (e->inst_notes_timed && le_budget_held(e, k, origin)) || le_inst_held(e, k, origin);
}

/* Every device instance of slot k stops (its voices fade). */
static void cut_devices(le_engine* e, int32_t k) {
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) le_inst_devices[i].cut(dev_at(e, i, k));
}

/* The voices every device of slot k holds. Only an instance the slot was
 * given since its last init (inst_dev_used) can hold, fade or steal a
 * voice, so this and the other per-block scans never touch an unused one. */
static int32_t devices_active(le_engine* e, int32_t k) {
  int32_t n = 0;
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    if (e->inst_dev_used[k][i]) n += le_inst_devices[i].active(dev_at(e, i, k));
  }
  return n;
}

void le_instruments_apply_command(le_engine* e, const le_command* cmd) {
  le_synth* s = (le_synth*)e->synth;
  if (s == NULL) return;
  switch (cmd->code) {
    case LE_CMD_SET_NOTES_ROOM:
      le_budget_set_room(e, cmd->arg_i);
      break;
    case LE_CMD_INSTRUMENT_RESET:
      if (cmd->arg_i >= 0 && cmd->arg_i < LE_MAX_INSTRUMENTS) {
        le_budget_forget(e, cmd->arg_i, 0u, 0u);
        le_synth_cut(s, cmd->arg_i);
        cut_devices(e, cmd->arg_i);
        le_fx_slot_cut(&e->inst_fx[cmd->arg_i]);
      }
      break;
    default:
      break;
  }
}

/* ---- MIDI routing (audio thread, from le_midi_ports_drain) ---- */

/* Returns the expression MIDI set on instrument `k` to neutral. */
static void clear_expression(le_engine* e, le_synth* s, int32_t k) {
  for (int x = 0; x < 3; ++x) {
    if (e->inst_expr_port[k][x] < 0) continue;
    slot_expression(e, s, k, x, 0.0f);
    e->inst_expr_port[k][x] = -1;
  }
}

/* An instrument whose MIDI `next` turns off or moves to another port or
 * channel: the old port's notes and sustain on it end as at a Note Off, and
 * the expression MIDI set on it returns to neutral, as the reference's
 * silenceController does. Range and remap edits, and resting, leave held
 * notes to their own release; one that stops resting starts from neutral
 * expression, as its wheels may have moved meanwhile. `prev` is intact here:
 * the control thread cannot overwrite it before this block acknowledges
 * `next`. */
static void retire_moved_routes(le_engine* e, const le_inst_routes* prev,
                                const le_inst_routes* next) {
  le_synth* s = (le_synth*)e->synth;
  if (s == NULL) return;
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    const le_inst_route* was = &prev->inst[k];
    const le_inst_route* now = &next->inst[k];
    if (!was->midi_enabled ||
        (now->midi_enabled && now->port == was->port &&
         now->channel == was->channel)) {
      if (was->midi_enabled && was->resting && !now->resting) {
        clear_expression(e, s, k);
      }
      continue;
    }
    slot_release_matching(e, s, k, LE_INST_PORT_MASK, (uint32_t)was->port << 24);
    clear_expression(e, s, k);
  }
}

void le_instruments_midi_begin(le_engine* e) {
  const int32_t live =
      atomic_load_explicit(&e->a_inst_routes_live, memory_order_acquire);
  const le_inst_routes* prev = e->inst_routes_active;
  if (prev != NULL && prev != &e->inst_routes[live]) {
    retire_moved_routes(e, prev, &e->inst_routes[live]);
  }
  e->inst_routes_active = &e->inst_routes[live];
  e->inst_remap_active = e->inst_remap_index[live];
  e->inst_remap_insts_active = e->inst_remap_insts[live];
  e->inst_remap_first_active = e->inst_remap_first[live];
  e->inst_listen_active = e->inst_listen[live];
  /* Release: every read of the previous table (earlier blocks) happens
   * before the control thread may overwrite it. */
  atomic_store_explicit(&e->a_inst_routes_seen, live, memory_order_release);
}

void le_instruments_midi_gone(le_engine* e, int32_t port) {
  le_synth* s = (le_synth*)e->synth;
  if (s == NULL) return;
  slot_release_matching(e, s, -1, LE_INST_PORT_MASK, (uint32_t)port << 24);
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    for (int x = 0; x < 3; ++x) {
      if (e->inst_expr_port[k][x] == port) {
        slot_expression(e, s, k, x, 0.0f);
        e->inst_expr_port[k][x] = -1;
      }
    }
  }
}

static int channel_matches(int32_t want, int32_t ch) {
  return want == 0 || want == ch + 1;
}

static const le_inst_remap* find_remap(const le_inst_route* q, int first,
                                       int32_t port, int32_t ch, int32_t kind,
                                       int32_t number) {
  for (int m = first; m < q->remap_count; ++m) {
    const le_inst_remap* x = &q->remaps[m];
    if (x->port == port && channel_matches(x->channel, ch) && x->kind == kind &&
        x->number == number) {
      return x;
    }
  }
  return NULL;
}

static void play_remap(le_engine* e, int32_t inst,
                       const le_inst_remap* x, uint32_t origin,
                       int32_t velocity) {
  for (int n = 0; n < x->count; ++n) {
    slot_note_on(e, inst, origin, x->notes[n], velocity, n > 0);
  }
}

static void set_expression(le_engine* e, le_synth* s, int32_t inst,
                           int32_t port, int32_t kind, float value) {
  slot_expression(e, s, inst, kind, value);
  e->inst_expr_port[inst][kind] = (int8_t)port;
}

/* A wheel or the pressure let go: every resting instrument this port set it
 * on returns to neutral, so a bend held through a change of instrument does
 * not stay on the notes that go on. */
static void release_resting_expression(le_engine* e, le_synth* s,
                                       int32_t port, int32_t ch,
                                       int32_t kind) {
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    const le_inst_route* q = &e->inst_routes_active->inst[k];
    if (!q->resting || e->inst_expr_port[k][kind] != port ||
        !channel_matches(q->channel, ch)) {
      continue;
    }
    slot_expression(e, s, k, kind, 0.0f);
    e->inst_expr_port[k][kind] = -1;
  }
}

void le_instruments_midi_event(le_engine* e, int32_t port,
                               const le_midi_port_event* ev) {
  le_synth* s = (le_synth*)e->synth;
  if (s == NULL || e->inst_routes_active == NULL) return;
  const int32_t type = ev->status & 0xF0;
  const int32_t ch = ev->status & 0x0F;
  const int32_t d1 = ev->data1 & 0x7F, d2 = ev->data2 & 0x7F;
  const int note_on = type == 0x90 && d2 > 0;
  const int note_off = type == 0x80 || (type == 0x90 && d2 == 0);
  const int cc = type == 0xB0;
  const int32_t kind = cc ? LE_INST_REMAP_CC : LE_INST_REMAP_NOTE;
  const uint32_t origin = midi_origin(port, ch, kind, d1);
  /* Releases first, by origin, on every instrument, whatever the routes say
   * now: a route edit can never strand a held note (review M1). */
  if (note_off) {
    all_note_off(e, origin);
    return;
  }
  if (cc && d2 < 64) {
    /* a remapped switch let go, and a CC64 let go. One question for both: a
     * burst of these is the most a block carries. */
    if (e->inst_notes_timed) {
      all_note_off(e, origin);
      slot_sustain(e, -1, origin, 0);
    } else {
      le_inst_note_off(e, origin);
      le_inst_pedal(e, -1, origin, 0);
    }
  }
  if (!note_on && !cc && type != 0xE0 && type != 0xD0) return;
  if (type == 0xE0 && (d1 | (d2 << 7)) == 8192) {
    release_resting_expression(e, s, port, ch, LE_SYNTH_BEND);
  } else if (type == 0xD0 && d1 == 0) {
    release_resting_expression(e, s, port, ch, LE_SYNTH_PRESSURE);
  } else if (cc && d1 == 1 && d2 == 0) {
    release_resting_expression(e, s, port, ch, LE_SYNTH_MOD);
  }
  /* which instruments' remaps can match this message (none: no scan) */
  const uint32_t remapped =
      (note_on || cc) && (e->inst_remap_active[port][kind][d1] >> ch) & 1u
          ? e->inst_remap_insts_active[port][kind][d1]
          : 0u;
  /* A controller below 64 strikes no remap (a remap found only stops the
   * ordinary handling), and the ordinary handling acts on CC 1 at any value
   * and on CC 64 at 64 and up only: with neither, no instrument can do
   * anything with it, so none is visited. */
  if (cc && d1 != 1 && (d2 < 64 || (remapped == 0u && d1 != 64))) return;
  /* which instruments listen to this port and channel; with `remapped`, the
   * only instruments the message can reach (both hold MIDI-on ones only), so
   * the rest are never visited. Ascending k, as a scan of every instrument. */
  const uint32_t listening = e->inst_listen_active[port][ch];
  /* No held voice of this origin anywhere: no remapped switch can repeat.
   * Exact for the whole loop: a remap played on instrument k holds voices on
   * k only, and the per-instrument check below runs whenever this is set. */
  const int maybe_repeat = cc && remapped != 0u && slot_held(e, -1, origin);
  const uint32_t visit = remapped | listening;
  for (int k = 0; (visit >> k) != 0u; ++k) {
    if (!((visit >> k) & 1u) || !slot_plays(e, s, k)) continue;
    const le_inst_route* q = &e->inst_routes_active->inst[k];
    if ((remapped >> k) & 1u) {
      const le_inst_remap* x = find_remap(
          q, e->inst_remap_first_active[k][port][kind][d1], port, ch, kind, d1);
      if (x != NULL) {
        /* a switch-like controller already held on this instrument does not
         * strike again (review L1: only here, never for the others) */
        const int repeat = maybe_repeat && slot_held(e, k, origin);
        if ((note_on || d2 >= 64) && !repeat) {
          play_remap(e, k, x, origin, note_on ? d2 : 100);
        }
        continue; /* a remap replaces the ordinary handling (no CC64 sustain) */
      }
    }
    if (!((listening >> k) & 1u)) continue;
    if (note_on) {
      if (d1 >= q->low && d1 <= q->high) slot_note_on(e, k, origin, d1, d2, 0);
    } else if (cc) {
      if (d1 == 64 && d2 >= 64) {
        slot_sustain(e, k, origin, 1);
      } else if (d1 == 1) {
        set_expression(e, s, k, port, LE_SYNTH_MOD, (float)d2 / 127.0f);
      }
    } else if (type == 0xE0) {
      const int32_t v = d1 | (d2 << 7);
      set_expression(e, s, k, port, LE_SYNTH_BEND, (float)(v - 8192) / 8192.0f);
    } else {
      set_expression(e, s, k, port, LE_SYNTH_PRESSURE, (float)d1 / 127.0f);
    }
  }
}

void le_instruments_cut(le_engine* e) {
  if (e->inst_budget != NULL) le_budget_forget(e, -1, 0u, 0u);
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) le_fx_slot_cut(&e->inst_fx[k]);
  if (e->synth != NULL) le_synth_cut((le_synth*)e->synth, -1);
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    if (e->dev[i] == NULL) return;
  }
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) cut_devices(e, k);
}

/* Applies slot k's stamped values when they belong to the patch it plays. */
static void apply_slot_params(le_engine* e, le_synth* s, int k) {
  e->inst_param_seen[k] =
      atomic_load_explicit(&e->a_inst_param_rev[k], memory_order_acquire);
  if (s->inst[k].patch < 0 || load_i32(&e->a_inst_param_patch[k]) != s->inst[k].patch) {
    return;
  }
  for (int p = 0; p < 3; ++p) {
    le_synth_set_param(s, k, p, load_f32(&e->a_inst_param_bits[k][p]));
  }
}

/* Applies slot k's stamped device values when they belong to the device
 * request it plays. */
static void apply_device_params(le_engine* e, int k) {
  e->dev_param_seen[k] =
      atomic_load_explicit(&e->a_dev_param_rev[k], memory_order_acquire);
  e->dev_values_wait[k] = 0;
  const int32_t device = e->inst_device[k];
  if (device == LE_INST_DEVICE_NONE ||
      atomic_load_explicit(&e->a_dev_param_request[k], memory_order_relaxed) !=
          e->dev_request[k]) {
    return;
  }
  float v[LE_INST_DEVICE_MAX_PARAMS];
  for (int p = 0; p < device_params(device); ++p) {
    v[p] = load_f32(&e->a_dev_param_bits[k][p]);
  }
  void* d = NULL;
  slot_device(e, k, &d)->set_values(d, v);
}

static void apply_params(le_engine* e, le_synth* s) {
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    if (atomic_load_explicit(&e->a_inst_param_rev[k], memory_order_acquire) !=
        e->inst_param_seen[k]) {
      apply_slot_params(e, s, k);
    }
    if (e->dev_values_wait[k]) {
      if (slot_device_fading(e, k) == 0) apply_device_params(e, k);
    } else if (atomic_load_explicit(&e->a_dev_param_rev[k], memory_order_acquire) !=
               e->dev_param_seen[k]) {
      apply_device_params(e, k);
    }
  }
}

/* Slot k stops playing its device (its voices fade). */
static void end_device(le_engine* e, int32_t k) {
  if (e->inst_device[k] == LE_INST_DEVICE_NONE) return;
  cut_devices(e, k);
  e->inst_device[k] = LE_INST_DEVICE_NONE;
  e->inst_device_slots &= ~(1u << k);
  e->dev_request[k] = 0;
  e->dev_values_wait[k] = 0;
  store_i32(&e->a_inst_device[k], LE_INST_DEVICE_NONE);
}

/* Every rack that renders takes the chains it was given. */
static void take_racks(le_engine* e) {
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    if (e->inst_dev_used[k][LE_INST_DEVICE_RACK - LE_INST_DEVICE_DRIFT]) le_rack_take(rack_at(e, k));
  }
}

static void apply_event(le_engine* e, le_synth* s, const le_inst_event* ev) {
  switch (ev->kind) {
    case LE_INST_NOTE_ON:
      if (ev->slot < LE_MAX_INSTRUMENTS) {
        slot_note_on(e, ev->slot, ev->origin, ev->note, ev->velocity, 0);
      }
      break;
    case LE_INST_CHORD_NOTE_ON:
      if (ev->slot < LE_MAX_INSTRUMENTS) {
        slot_note_on(e, ev->slot, ev->origin, ev->note, ev->velocity, 1);
      }
      break;
    case LE_INST_NOTE_OFF:
      all_note_off(e, ev->origin);
      break;
    case LE_INST_SUSTAIN_ON:
      if (ev->slot < LE_MAX_INSTRUMENTS) slot_sustain(e, ev->slot, ev->origin, 1);
      break;
    case LE_INST_SUSTAIN_OFF:
      if (ev->slot < LE_MAX_INSTRUMENTS) slot_sustain(e, ev->slot, ev->origin, 0);
      break;
    case LE_INST_SET_PATCH: {
      if (ev->slot >= LE_MAX_INSTRUMENTS) break;
      const int32_t patch = ev->note == LE_INST_NO_PATCH ? -1 : (int32_t)ev->note;
      const int same = s->inst[ev->slot].patch == patch && e->inst_device[ev->slot] == LE_INST_DEVICE_NONE;
      if (le_synth_set_instrument(s, ev->slot, patch) != 0) break;
      if (!same) le_budget_new_sound(e, ev->slot);
      end_device(e, ev->slot);
      store_i32(&e->a_inst_patch[ev->slot], patch);
      apply_slot_params(e, s, ev->slot);
      break;
    }
    case LE_INST_SET_DEVICE: {
      if (ev->slot >= LE_MAX_INSTRUMENTS ||
          !known_device(ev->note)) {
        break;
      }
      le_budget_new_sound(e, ev->slot);
      /* the slot's patch voices fade, as at a patch change */
      le_synth_set_instrument(s, ev->slot, -1);
      store_i32(&e->a_inst_patch[ev->slot], -1);
      /* a device given again starts over, and another device's voices fade */
      cut_devices(e, ev->slot);
      /* the next configure re-initialises it */
      e->inst_dev_used[ev->slot][ev->note - LE_INST_DEVICE_DRIFT] = 1;
      take_racks(e);
      e->inst_device[ev->slot] = ev->note;
      e->inst_device_slots |= 1u << ev->slot;
      e->dev_request[ev->slot] = ev->seq;
      store_i32(&e->a_inst_device[ev->slot], ev->note);
      e->dev_values_wait[ev->slot] = slot_device_fading(e, ev->slot) > 0;
      if (!e->dev_values_wait[ev->slot]) apply_device_params(e, ev->slot);
      break;
    }
    default:
      break;
  }
}

/* Both rings in posting order up to the published high-water mark, at most
 * LE_INST_EVENTS_PER_BLOCK events. An event above the mark (pushed after
 * the mark was read) waits for the next block, so the other ring's earlier
 * events can never be overtaken by it. */
static void drain_events(le_engine* e, le_synth* s) {
  const uint32_t mark =
      atomic_load_explicit(&e->a_inst_seq_pub, memory_order_acquire);
  for (int n = 0; n < LE_INST_EVENTS_PER_BLOCK; ++n) {
    const le_inst_event* on = ring_peek(&e->inst_ring);
    const le_inst_event* off = ring_peek(&e->inst_release_ring);
    if (on != NULL && (int32_t)(on->seq - mark) > 0) on = NULL;
    if (off != NULL && (int32_t)(off->seq - mark) > 0) off = NULL;
    if (on == NULL && off == NULL) return;
    if (off == NULL || (on != NULL && (int32_t)(on->seq - off->seq) < 0)) {
      apply_event(e, s, on);
      ring_pop(&e->inst_ring);
    } else {
      apply_event(e, s, off);
      ring_pop(&e->inst_release_ring);
    }
  }
}

void le_instruments_block(le_engine* e, uint32_t frames) {
  le_instruments_apply(e);
  le_instruments_render(e, frames);
}

/* Which slots a sustain contributor holds, for the snapshot: the slot's
 * device's own table, else the synth's (a kit never takes one). */
static void publish_sustain(le_engine* e, const le_synth* s) {
  uint32_t mask = 0u;
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    void* d = NULL;
    const le_inst_device* dv = slot_device(e, k, &d);
    const int held = dv != NULL ? dv->sustained(d) : s->inst[k].sustain_n > 0;
    if (held) mask |= 1u << k;
  }
  atomic_store_explicit(&e->a_inst_sustain_mask, mask, memory_order_relaxed);
}

void le_instruments_apply(le_engine* e) {
  le_synth* s = (le_synth*)e->synth;
  if (s == NULL) return;
  take_racks(e);
  apply_params(e, s);
  drain_events(e, s);
}

/* Where the song is at the first frame of the block: in its loop, in the
 * count-in or the take before it, or on the click. Without any of them
 * nothing says where a beat is. */
static le_inst_beat song_beat(le_engine* e) {
  const double sr = e->sample_rate > 0 ? e->sample_rate : 48000;
  const float set = load_f32(&e->a_tempo_bpm_bits);
  if (set > 0.0f) e->inst_tempo = set;
  const float bpm = e->inst_tempo > 0.0f ? e->inst_tempo : 120.0f;
  int32_t num = load_i32(&e->a_ts_num), den = load_i32(&e->a_ts_den);
  if (num <= 0) num = 4;
  if (den <= 0) den = 4;
  const double unit = 4.0 / den;
  le_inst_beat b = {
      .bpm = bpm * (float)unit, .frame = (double)bpm / 60.0 / sr * unit, .bar = num * unit};
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (e->count_in_total > 0) {
    b.at = (double)(e->count_in_elapsed - e->count_in_total) * b.frame;
    b.running = !e->clock_wait;
    return b;
  }
  if (e->clock.length > 0) {
    /* not the transport_held latch, which clears only after the first frame */
    if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG || le_transport_held(e)) return b;
    if (e->grid_total_beats > 0) b.frame = e->grid_total_beats * unit / e->clock.length;
    b.at = e->clock.position * b.frame;
    b.lap = e->clock.length * b.frame;
    b.running = 1;
    return b;
  }
  for (int32_t t = 0; t < e->track_count && !b.running; ++t) {
    if (load_i32(&e->tracks[t].a_state) != LE_TRACK_RECORDING) continue;
    b.at = (double)e->tracks[t].record_pos * b.frame;
    b.running = 1;
  }
  if (!b.running && e->click_free_running && e->click_free_fpb > 0) {
    b.at = (e->click_free_beat + (double)e->click_free_frame / e->click_free_fpb) * unit;
    b.lap = b.bar;
    b.running = 1;
  }
  return b;
}

#ifdef LE_NATIVE_TESTS
le_rack_run le_test_rack_run;
#endif

/* Plays the chains of a rack on the callback and the workers (le_rack_run). */
static void rack_round(void* e, void (*job)(void*, uint32_t), void* arg, uint32_t jobs) {
#ifdef LE_NATIVE_TESTS
  if (le_test_rack_run != NULL) {
    le_test_rack_run(e, job, arg, jobs);
    return;
  }
#endif
  LE_PROF_MARK(LE_PROF_CMD); /* what the instruments did before */
  le_jobs_run((le_engine*)e, job, arg, jobs, &((le_engine*)e)->inst_round_tm);
}

void le_instruments_render(le_engine* e, uint32_t frames) {
  le_synth* s = (le_synth*)e->synth;
  /* The buses hold this block's audio (silence included) unless the block
   * is larger than the scratch; instrument sources read silence then. */
  e->inst_bus_live = s != NULL && frames <= LE_INST_BUS_FRAMES;
  if (s == NULL) return;
  /* after the rings and the MIDI drain, so a MIDI note counts this block */
  if (e->inst_notes_timed) le_budget_begin(e, frames);
  publish_sustain(e, s);
  if (frames == 0) return;
  /* A device that its slot no longer plays gets an empty set of samples, and
   * must let go of the ones it had (SEG-333). */
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      const int32_t id = le_inst_devices[i].id;
      if (e->inst_device[k] != id) le_inst_device_take_samples(id, dev_at(e, i, k));
    }
  }
  /* A slot with a device loaded renders every block, silent or not, so the
   * device's own time (its free-running LFOs, its parameter grid) runs on
   * between notes. */
  int any = le_synth_fading(s) > 0;
  for (int k = 0; k < LE_MAX_INSTRUMENTS && !any; ++k) {
    any = (s->inst[k].patch >= 0 && le_synth_active(s, k) > 0) ||
          e->inst_device[k] != LE_INST_DEVICE_NONE || le_fx_slot_live(&e->inst_fx[k]);
    for (int i = 0; i < LE_INST_DEVICE_COUNT && !any; ++i) {
      if (!e->inst_dev_used[k][i]) continue;
      const void* d = dev_at(e, i, k);
      any = le_inst_devices[i].active(d) > 0 || le_inst_devices[i].fading(d) > 0;
    }
  }
  if (!any) {
    /* Nothing sounds: no render and no cost; a bus that last carried audio
     * is cleared once. */
    for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
      store_i32(&e->a_inst_voices[k], 0);
      if (load_f32(&e->a_inst_peak_bits[k]) != 0.0f) {
        memset(e->inst_bus + (int64_t)k * LE_INST_BUS_CHANNELS *
                                 LE_INST_BUS_FRAMES,
               0,
               sizeof(float) * LE_INST_BUS_CHANNELS *
                   (size_t)LE_INST_BUS_FRAMES);
        store_f32(&e->a_inst_peak_bits[k], 0.0f);
      }
    }
    return;
  }
  if (frames > LE_INST_BUS_FRAMES) {
    /* Larger than the bus scratch (only synthetic test blocks): counted, no
     * instrument audio and silent buses, never an allocation on this
     * thread. */
    atomic_fetch_add_explicit(&e->a_inst_fallback_blocks, 1u,
                              memory_order_relaxed);
    memset(e->inst_bus, 0,
           sizeof(float) * (size_t)LE_MAX_INSTRUMENTS * LE_INST_BUS_CHANNELS *
               LE_INST_BUS_FRAMES);
    for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
      store_f32(&e->a_inst_peak_bits[k], 0.0f);
    }
    return;
  }
  /* The patch voice is mono: it renders into each bus's left plane, and the
   * right plane carries the same samples. */
  float* bus[LE_MAX_INSTRUMENTS];
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    bus[k] = e->inst_bus + (int64_t)k * LE_INST_BUS_CHANNELS * LE_INST_BUS_FRAMES;
  }
  const le_voice_timer* patches = le_budget_open(e, LE_BUDGET_PATCHES);
  le_synth_render(s, bus, LE_MAX_INSTRUMENTS, (int32_t)frames);
  if (patches != NULL) le_budget_close(e, LE_BUDGET_PATCHES, s, frames);
  const le_inst_beat beat = song_beat(e);
  const int32_t workers = load_i32(&e->fx_par.a_workers);
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    float* right = bus[k] + LE_INST_BUS_FRAMES;
    le_voice_timer* timer = le_budget_open(e, k);
    memcpy(right, bus[k], sizeof(float) * (size_t)frames);
    /* A device renders in stereo on top of whatever patch voices of the
     * slot are still fading out; a device that was ended fades out the
     * same way. The slot's own device renders every block. */
    for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      if (!e->inst_dev_used[k][i]) continue;
      const le_inst_device* dv = &le_inst_devices[i];
      void* d = dev_at(e, i, k);
      if (e->inst_device[k] != dv->id && dv->active(d) == 0 && dv->fading(d) == 0) continue;
      dv->set_tempo(d, beat.bpm);
      if (dv->id == LE_INST_DEVICE_RACK) {
        le_rack_set_beat((le_rack*)d, &beat);
        le_rack_set_timer((le_rack*)d, timer);
        le_rack_set_jobs((le_rack*)d, workers > 0 ? rack_round : NULL, e, workers + 1);
      }
      float dl[256], dr[256];
      for (uint32_t f0 = 0; f0 < frames; f0 += 256) {
        const uint32_t n = frames - f0 < 256 ? frames - f0 : 256;
        /* a rack times each of its instruments itself */
        le_device_render(dv, d, dl, dr, (int32_t)n,
                         dv->id == LE_INST_DEVICE_RACK ? NULL : timer);
        for (uint32_t j = 0; j < n; ++j) {
          bus[k][f0 + j] += dl[j];
          right[f0 + j] += dr[j];
        }
      }
    }
    if (le_fx_slot_live(&e->inst_fx[k])) {
      le_fx_slot_process(&e->inst_fx[k], bus[k], right, (int32_t)frames, &beat);
    }
    if (timer != NULL) le_budget_close(e, k, &e->inst_fx[k], frames);
    float peak = 0.0f;
    for (uint32_t f = 0; f < frames; ++f) {
      const float a = fabsf(bus[k][f]);
      const float b = fabsf(right[f]);
      if (a > peak) peak = a;
      if (b > peak) peak = b;
    }
    store_f32(&e->a_inst_peak_bits[k], peak);
    store_i32(&e->a_inst_voices[k],
              le_synth_active(s, k) + devices_active(e, k));
  }
  uint32_t stolen = s->stolen;
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
      if (e->inst_dev_used[k][i]) stolen += le_inst_devices[i].stolen(dev_at(e, i, k));
    }
  }
  atomic_store_explicit(&e->a_voices_stolen, stolen, memory_order_relaxed);
  atomic_store_explicit(&e->a_voices_stolen_hard, s->stolen_hard,
                        memory_order_relaxed);
}
