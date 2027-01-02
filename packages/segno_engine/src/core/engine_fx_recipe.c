#include "../host/plugin_slot.h"
#include "engine_private.h"
#include "engine_fx.h"
/* Atomic structural recipes. The control owner retains each immutable bundle
 * through the callback's final buffer access. A deferred arm retains it until
 * its image publishes or the callback reports that the arm was cancelled. */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "engine_core.h"
#include "engine_internal.h"
#include "rt_alloc.h" /* recipes are callback-written (applied): le_rt_* */

typedef struct le_recipe_target {
  le_fx_state* fx;
  _Atomic int32_t *count, *pre, *enabled, *type, *slot_enabled, *in, *out;
  _Atomic uint32_t (*param)[LE_FX_PARAMS];
  _Atomic uint32_t *pan, *gl, *gr, *level;
  _Atomic int32_t* rack;
  int32_t *pushed_count, *pushed_type;
  _Atomic uint32_t* revision;
  le_fx_slot_meta* meta;
} le_recipe_target;

struct le_prepared_fx {
  struct le_prepared_fx* next;
  uint64_t ticket;
  uint32_t image_revision, revision;
  int owner, channel, lane, count;
  uint32_t lane_mask;
  le_plugin_slot* removed[LE_MAX_LANES * LE_FX_MAX];
  le_plugin_slot* added[LE_MAX_LANES * LE_FX_MAX];
  int removed_count, added_count;
  _Atomic int applied;
  /* One recipe per lane from the lowest lane the edit names to the highest
   * (recipes[lane - base_lane], le_prepared_recipe): a recipe is about 13 KB
   * at 32 parameter cells, so a one-chain edit carries one. */
  int base_lane;
  le_fx_recipe recipes[];
};

/* A zeroed edit with room for lanes [first, last], or NULL. */
static struct le_prepared_fx* le_prepared_alloc(int first, int last) {
  struct le_prepared_fx* p = le_rt_alloc_prefaulted(
      sizeof(*p) + (size_t)(last - first + 1) * sizeof(le_fx_recipe));
  if (p) p->base_lane = first;
  return p;
}

/* Lane [lane]'s recipe; the lane must be one the edit names. */
static le_fx_recipe* le_prepared_recipe(struct le_prepared_fx* p, int lane) {
  return &p->recipes[lane - p->base_lane];
}

#define LE_RECIPE_TARGET(v) (le_recipe_target){ &(v)->fx, &(v)->a_fx_count, \
  NULL, &(v)->a_fx_chain_enabled, (v)->a_fx_type, (v)->a_fx_enabled, \
  (v)->a_fx_chan_in, (v)->a_fx_chan_out, (v)->a_fx_param, \
  (v)->a_fx_chan_pan_bits, (v)->a_fx_chan_gl_bits, (v)->a_fx_chan_gr_bits, \
  (v)->a_fx_chan_level_bits, (v)->a_fx_chan_rack, &(v)->fx_count_pushed, (v)->fx_type_pushed, &(v)->a_fx_recipe_revision, \
  (v)->fx_meta }

static int recipe_target(le_engine* e, int owner, int ch, int lane,
                          le_recipe_target* target) {
  if (!e) return 0;
  if (owner == LE_FX_OWNER_LANE) {
    if (ch < 0 || ch >= e->track_count || lane < 0 || lane >= LE_MAX_LANES) return 0;
    le_lane* v = &e->tracks[ch].lanes[lane];
    *target = LE_RECIPE_TARGET(v); target->pre = &v->a_fx_pre_count;
  } else if (owner == LE_FX_OWNER_MONITOR) {
    if (ch < 0 || ch >= LE_MAX_MONITORED_INPUTS) return 0;
    *target = LE_RECIPE_TARGET(&e->monitors[ch]);
    /* The Pre run a take records (#1741); the monitor plays the whole. */
    target->pre = &e->heard_mon_pre[ch];
  } else {
    if (owner != LE_FX_OWNER_TRACK && owner != LE_FX_OWNER_ALL_TRACKS && owner != LE_FX_OWNER_OUTPUT) return 0;
    if (owner == LE_FX_OWNER_OUTPUT && (ch < 0 || ch >= LE_MAX_OUTPUT_BUSES)) return 0;
    if (owner == LE_FX_OWNER_TRACK && (ch < 0 || ch >= e->track_count)) return 0;
    le_fx_bus* v = owner == LE_FX_OWNER_TRACK ? &e->tracks[ch].bus :
        owner == LE_FX_OWNER_OUTPUT ? &e->outputs[ch].fx : &e->all_tracks;
    *target = LE_RECIPE_TARGET(v); target->pre = &v->a_fx_pre_count;
  }
  return 1;
}
#undef LE_RECIPE_TARGET

static int prepared_index(le_engine* e, le_plugin_slot* slot) {
  if (!slot) return -1;
  for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES * LE_FX_MAX; ++i)
    if (e->prepared_plugins[i] == slot) return i;
  return -1;
}

int32_t le_engine_prepare_plugin(le_engine* e, const char* id,
                                  le_plugin_slot** out) {
  if (!e || !id || !out || !load_i32(&e->a_configured)) return LE_ERR_INVALID;
  *out = NULL;
  int free_index = -1;
  for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES * LE_FX_MAX; ++i)
    if (!e->prepared_plugins[i]) { free_index = i; break; }
  if (free_index < 0) return LE_ERR_INVALID;
  int32_t reason = LE_ERR_DEVICE;
  le_plugin_slot* slot = le_plugin_slot_create(id, e->sample_rate, &reason);
  if (!slot) return reason;
  e->prepared_plugins[free_index] = slot;
  *out = slot;
  return LE_OK;
}

int32_t le_engine_discard_prepared_plugin(le_engine* e, le_plugin_slot* slot) {
  if (!e) return LE_ERR_INVALID;
  const int i = prepared_index(e, slot);
  if (i < 0) return LE_ERR_INVALID;
  e->prepared_plugins[i] = NULL;
  le_plugin_slot_destroy(slot);
  return LE_OK;
}

int32_t le_engine_prepare_plugin_param(le_engine* e, le_plugin_slot* slot,
                                        uint32_t id, double value) {
  if (!e || prepared_index(e, slot) < 0 || !isfinite(value)) return LE_ERR_INVALID;
  return le_plugin_slot_prepare_param(slot, id, value);
}

int le_fx_edit_pending(le_engine* e, int owner, int ch, int lane) {
  if (!e || lane < 0 || lane >= LE_MAX_LANES) return 0;
  le_fx_recipe_collect(e, 0);
  for (struct le_prepared_fx* p = e->pending_fx_edits; p; p = p->next) {
    if (p->owner != owner || p->channel != ch) continue;
    if (owner != LE_FX_OWNER_LANE || (p->lane_mask & (1u << lane))) return 1;
  }
  return 0;
}

static int pointer_in_recipe(const le_fx_recipe* recipe, le_plugin_slot* p) {
  for (int s = 0; s < recipe->count; ++s) if (recipe->plugin[s] == p) return 1;
  return 0;
}

static int prepare_recipe(le_engine* e, struct le_prepared_fx* edit,
                            int lane, const le_fx_recipe* r) {
  le_recipe_target t;
  if (!recipe_target(e, edit->owner, edit->channel, lane, &t) || !r ||
      r->count < 0 || r->count > LE_FX_MAX || r->pre_count < 0 ||
      r->pre_count > r->count || (r->enabled != 0 && r->enabled != 1) ||
      ((edit->owner == LE_FX_OWNER_ALL_TRACKS || edit->owner == LE_FX_OWNER_OUTPUT)
       && r->pre_count)) return 0;
  if (le_fx_edit_pending(e, edit->owner, edit->channel, lane)) return 0;
  for (int s = 0; s < r->count; ++s) {
    if (r->type[s] < LE_FX_NONE || r->type[s] >= LE_FX_WIDTHS ||
        (r->slot_enabled[s] != 0 && r->slot_enabled[s] != 1) ||
        r->input_mode[s] < 0 || r->input_mode[s] > 3 ||
        r->output_mode[s] < 0 || r->output_mode[s] > 1 ||
        !isfinite(r->placement[s]) || r->placement[s] < -1 || r->placement[s] > 1 ||
        !isfinite(r->level[s]) || r->level[s] < 0 || r->level[s] > LE_FX_LEVEL_MAX ||
        (r->rack[s] & ~(LE_FX_RACK_FIRST | LE_FX_RACK_LAST | LE_FX_RACK_DUB_PATH |
                        LE_FX_RACK_AMB_PATH)) != 0 ||
        (r->rack[s] & (LE_FX_RACK_DUB_PATH | LE_FX_RACK_AMB_PATH)) ==
            (LE_FX_RACK_DUB_PATH | LE_FX_RACK_AMB_PATH)) return 0;
    /* The cells the type reads; the rest are never stored. */
    for (int k = 0; k < le_fx_param_width(r->type[s]); ++k)
      if (!isfinite(r->params[s][k]) || r->params[s][k] < 0 || r->params[s][k] > 1) return 0;
    le_plugin_slot* slot = r->plugin[s];
    if ((r->type[s] == LE_FX_PLUGIN) != (slot != NULL)) return 0;
    if (slot) {
      if (edit->owner != LE_FX_OWNER_LANE && edit->owner != LE_FX_OWNER_MONITOR) return 0;
      for (int prev = 0; prev < s; ++prev) if (r->plugin[prev] == slot) return 0;
      int retained = 0;
      for (int k = 0; k < LE_FX_MAX; ++k)
        if (atomic_load_explicit(&t.fx->plugin[k], memory_order_acquire) == slot) retained = 1;
      if (!retained) {
        if (prepared_index(e, slot) < 0) return 0;
        for (int k = 0; k < edit->added_count; ++k) if (edit->added[k] == slot) return 0;
        edit->added[edit->added_count++] = slot;
      }
    }
  }
  /* Allocation only fills absent buffers for types not yet dispatched. It
   * never resets, reallocates or frees a buffer the old chain can read. */
  const int instances = edit->owner == LE_FX_OWNER_ALL_TRACKS
      ? (e->out_channels + 1) / 2 : 1;
  for (int bus = 0; bus < instances; ++bus) {
    le_fx_state* fx = edit->owner == LE_FX_OWNER_ALL_TRACKS ? &e->all_tracks_fx[bus] : t.fx;
    for (int s = 0; s < r->count; ++s)
      if (le_fx_prepare(fx, s, r->type[s], e->fx_delay_frames) != LE_OK) return 0;
  }
  for (int s = 0; s < LE_FX_MAX; ++s) {
    le_plugin_slot* old = atomic_load_explicit(&t.fx->plugin[s], memory_order_acquire);
    if (old && !pointer_in_recipe(r, old)) edit->removed[edit->removed_count++] = old;
  }
  *le_prepared_recipe(edit, lane) = *r;
  return 1;
}

struct le_prepared_fx* le_fx_prepare_capture(le_engine* e, int ch,
                                            const le_record_image* image) {
  if (!image->fx_lane_mask) return NULL;
  if (!image->lane_fx || (image->fx_lane_mask >> LE_MAX_LANES)) return NULL;
  int first = 0, last = 0;
  while (!(image->fx_lane_mask & (1u << first))) ++first;
  while (image->fx_lane_mask >> (last + 1)) ++last;
  struct le_prepared_fx* p = le_prepared_alloc(first, last);
  if (!p) return NULL;
  p->owner = LE_FX_OWNER_LANE; p->channel = ch; p->lane_mask = image->fx_lane_mask;
  for (int lane = 0; lane < LE_MAX_LANES; ++lane)
    if ((p->lane_mask & (1u << lane)) && !prepare_recipe(e, p, lane, &image->lane_fx[lane])) {
      le_rt_free(p); return NULL;
    }
  for (int i = 0; i < p->added_count; ++i) le_plugin_slot_set_ready(p->added[i], 1);
  return p;
}

struct le_prepared_fx* le_fx_prepare_chains(le_engine* e, int owner,
                                            int channel, int count,
                                            const le_fx_recipe* recipes,
                                            int recipe_count) {
  if (owner != LE_FX_OWNER_LANE && owner != LE_FX_OWNER_TRACK) return NULL;
  if (owner == LE_FX_OWNER_TRACK) count = 1;
  if (count < 1 || count > LE_MAX_LANES) return NULL;
  struct le_prepared_fx* p = le_prepared_alloc(0, count - 1);
  if (!p) return NULL;
  p->owner = owner; p->channel = channel;
  static const le_fx_recipe empty = {.enabled = 1};
  for (int lane = 0; lane < count; ++lane) {
    const le_fx_recipe* r =
        recipes != NULL && lane < recipe_count ? &recipes[lane] : &empty;
    p->lane_mask |= 1u << lane;
    if (!prepare_recipe(e, p, lane, r)) {
      le_rt_free(p);
      return NULL;
    }
  }
  for (int i = 0; i < p->added_count; ++i) le_plugin_slot_set_ready(p->added[i], 1);
  return p;
}

void le_fx_recipe_abandon(struct le_prepared_fx* p) {
  if (!p) return;
  for (int i = 0; i < p->added_count; ++i) le_plugin_slot_set_ready(p->added[i], 0);
  le_rt_free(p);
}

void le_fx_recipe_admitted(le_engine* e, struct le_prepared_fx* p, uint32_t image) {
  if (!p) return;
  p->ticket = e->commands_posted; p->image_revision = image;
  for (int i = 0; i < p->added_count; ++i) {
    const int index = prepared_index(e, p->added[i]);
    if (index >= 0) e->prepared_plugins[index] = NULL;
    le_plugin_slot_set_ready(p->added[i], 1);
  }
  p->next = e->pending_fx_edits; e->pending_fx_edits = p;
}

int32_t le_engine_set_fx_recipe(le_engine* e, int owner, int ch, int lane,
                                 uint32_t revision, const le_fx_recipe* r) {
  if (!e || !load_i32(&e->a_configured)) return LE_ERR_NOT_RUNNING;
  if (!revision || lane < 0 || lane >= LE_MAX_LANES ||
      (owner != LE_FX_OWNER_LANE && lane != 0) ||
      (owner == LE_FX_OWNER_ALL_TRACKS && ch != 0)) return LE_ERR_INVALID;
  struct le_prepared_fx* p = le_prepared_alloc(lane, lane);
  if (!p) return LE_ERR_INVALID;
  p->owner = owner; p->channel = ch; p->lane = lane; p->lane_mask = 1u << lane;
  p->revision = revision;
  if (!prepare_recipe(e, p, lane, r)) { le_rt_free(p); return LE_ERR_INVALID; }
  /* Ready is atomic; no callback can see a detached pointer before the ring
   * release. Ownership transfers only if that release succeeds. */
  for (int i = 0; i < p->added_count; ++i) le_plugin_slot_set_ready(p->added[i], 1);
  const int rc = le_push_cmd(e, (le_command){.code = LE_CMD_SET_FX_RECIPE, .recipe = p});
  if (rc != LE_OK) {
    for (int i = 0; i < p->added_count; ++i) le_plugin_slot_set_ready(p->added[i], 0);
    le_rt_free(p); return rc;
  }
  le_fx_recipe_admitted(e, p, 0);
  return LE_OK;
}

/* Logs lane [lane]'s new chain [r] (LE_PLOG_LANE_TRACK: the track's own, its
 * Track stage; LE_PLOG_LANE_INPUT: input [ch]'s), which [t] now holds, for
 * perf_render:
 * the chain's switch and length, then what each slot holds and the settings
 * that moved. [renewed] and [moved] say which slots took another entry and
 * which of a slot's settings changed; [was_count] is the length before. The
 * snapshot's view takes the values too, so it logs only later granular edits
 * (snapshot_lane_fx). The chain's first recipe after the arm logs every
 * setting, whatever the arm snapshot held. */
static void lane_recipe_log(le_engine* e, int ch, int lane,
                            const le_recipe_target* t, const le_fx_recipe* r,
                            int32_t was_count, uint64_t renewed,
                            const uint32_t* moved, uint64_t frame) {
  _Static_assert(LE_FX_PARAMS <= 32, "moved is one bit per setting");
  _Static_assert(LE_FX_WIDTHS <= 256, "fx_entry_log.type is a byte");
  int32_t* view_type;
  float(*view)[LE_FX_PARAMS];
  int first;
  if (lane == LE_PLOG_LANE_INPUT) {
    view_type = e->fx_snap.mon_type[ch];
    view = e->fx_snap.mon_params[ch];
    first = !((e->perf.input_fx_logged >> ch) & 1u);
    e->perf.input_fx_logged |= UINT64_C(1) << ch;
  } else if (lane == LE_PLOG_LANE_TRACK) {
    view_type = e->fx_snap.trk_type[ch];
    view = e->fx_snap.trk_params[ch];
    first = !((e->perf.track_fx_logged >> ch) & 1u);
    e->perf.track_fx_logged |= 1u << ch;
  } else {
    view_type = e->fx_snap.lane_type[ch][lane];
    view = e->fx_snap.lane_params[ch][lane];
    first = !((e->perf.lane_fx_logged[ch] >> lane) & 1);
    e->perf.lane_fx_logged[ch] |= (uint8_t)(1u << lane);
  }
  const uint32_t drops =
      atomic_load_explicit(&e->a_perf_log_overruns, memory_order_relaxed);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_SET_LANE_FX_CHAIN_ENABLED,
      .lanef = {ch, lane, (float)r->enabled}});
  le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_LANE_FX_COUNT,
      .fxcount = {ch, lane, r->count, r->pre_count}});
  for (int s = 0; s < r->count || s < was_count; ++s) {
    const int32_t ty = load_i32(&t->type[s]);
    const int renew = (renewed >> s) & 1;
    int flags = load_i32(&t->slot_enabled[s]) ? LE_PLOG_FX_ENTRY_ENABLED : 0;
    if (r->enabled) flags |= LE_PLOG_FX_ENTRY_CHAIN_ON;
    if (renew) flags |= LE_PLOG_FX_ENTRY_RENEWED;
    if (le_fx_enable_settled_bypassed(t->fx, s)) {
      flags |= LE_PLOG_FX_ENTRY_FROM_BYPASS;
    }
    le_plog_push(e, frame, (le_command){.code = LE_PLOG_LANE_FX_ENTRY,
        .fx_entry_log = {(uint8_t)ch, (uint8_t)lane, (uint8_t)s,
                         (uint8_t)flags, (uint8_t)load_i32(&t->in[s]),
                         (uint8_t)load_i32(&t->out[s]), (uint8_t)ty,
                         (uint8_t)load_i32(&t->rack[s]), load_f32(&t->pan[s]),
                         load_f32(&t->level[s])}});
    float base[LE_FX_PARAMS];
    if (renew) le_fx_defaults(ty, base);
    const int32_t w = s < r->count ? le_fx_param_width(ty) : 0;
    for (int k = 0; k < w; ++k) {
      const float v = r->params[s][k];
      /* A kept entry's setting is logged when it differs from the slot's or
       * from the last view: a granular edit since that view is not logged
       * yet. */
      if (first || (renew ? v != base[k]
                          : ((moved[s] >> k) & 1u) || view[s][k] != v)) {
        le_plog_push(e, frame, (le_command){.code = LE_PLOG_SET_LANE_FX_PARAM,
            .fx = {ch, lane, LE_PLOG_FX_PARAM_PACK(s, k),
                   (int32_t)f32_to_bits(v)}});
      }
      view[s][k] = v;
    }
    view_type[s] = ty;
  }
  /* A fact the full ring dropped: the next recipe logs the lane whole. */
  if (atomic_load_explicit(&e->a_perf_log_overruns, memory_order_relaxed) !=
      drops) {
    if (lane == LE_PLOG_LANE_INPUT) {
      e->perf.input_fx_logged &= ~(UINT64_C(1) << ch);
    } else if (lane == LE_PLOG_LANE_TRACK) {
      e->perf.track_fx_logged &= ~(1u << ch);
    } else {
      e->perf.lane_fx_logged[ch] &= (uint8_t)~(1u << lane);
    }
  }
}

void le_fx_recipe_apply(le_engine* e, struct le_prepared_fx* p, uint64_t frame) {
  if (!p) return;
  for (int lane = 0; lane < LE_MAX_LANES; ++lane) {
    if (!(p->lane_mask & (1u << lane))) continue;
    le_recipe_target t;
    if (!recipe_target(e, p->owner, p->channel, lane, &t)) return;
    const le_fx_recipe* r = le_prepared_recipe(p, lane);
    /* Which slots now hold a different entry than before: those reset
     * (and, but for the All tracks chain, are logged for perf_render
     * to reset too).
     * An entry kept where it was, with its type, keeps its DSP state, so a
     * publish that only moves settings leaves every tail sounding. State
     * never moves between slots: an entry that lands in another slot (an
     * insert before it) starts clean there, and the instance id says only
     * which entry a slot holds (#1421). */
    _Static_assert(LE_FX_MAX <= 64, "renewed is one bit per slot");
    uint64_t renewed = 0;
    uint32_t moved[LE_FX_MAX]; /* one bit per setting that changed */
    /* The count the chain was running: a renewed slot inside it replaces an
     * entry that was sounding (le_fx_entry_renew). */
    const int32_t was_count = load_i32(t.count);
    for (int s = 0; s < LE_FX_MAX; ++s) {
      const int active = s < r->count;
      const int ty = active ? r->type[s] : LE_FX_NONE;
      const uint64_t id = active ? r->instance[s] : 0u;
      le_plugin_slot* host = active ? r->plugin[s] : NULL;
      /* Another hosted plugin under the same entry is another instance. */
      const int rehosted =
          atomic_load_explicit(&t.fx->plugin[s], memory_order_relaxed) != host;
      atomic_store_explicit(&t.fx->plugin[s], host, memory_order_release);
      const int retyped = load_i32(&t.type[s]) != ty;
      const int renew =
          retyped || rehosted || id == 0u ||
          atomic_load_explicit(&t.meta[s].instance, memory_order_relaxed) != id;
      atomic_store_explicit(&t.meta[s].instance, id, memory_order_relaxed);
      if (active) {
        /* Only what the type reads: this runs in the callback. A retyped row
         * also clears its tail once, so no cell past the width ever holds
         * another type's setting. Row and type land in the same callback,
         * so no kernel runs on another type's settings. */
        const int32_t width = le_fx_param_width(ty);
        moved[s] = 0;
        for (int k = 0; k < width; ++k) {
          const float v = r->params[s][k];
          if (load_f32(&t.param[s][k]) != v) moved[s] |= 1u << k;
          store_f32(&t.param[s][k], v);
        }
        if (retyped) {
          for (int k = width; k < LE_FX_PARAMS; ++k) store_f32(&t.param[s][k], 0.0f);
        }
      }
      store_i32(&t.type[s], ty);
      if (!active) {
        /* A slot leaving the chain drops its enabled bit, so the per-buffer
         * sweep parks its ramp at bypass and a later entry there starts
         * from silence (#1452). */
        store_i32(&t.slot_enabled[s], 0);
        continue;
      }
      if (renew) renewed |= 1ull << s;
      store_i32(&t.slot_enabled[s], r->slot_enabled[s]);
      store_i32(&t.in[s], r->input_mode[s]); store_i32(&t.out[s], r->output_mode[s]);
      store_f32(&t.pan[s], r->placement[s]); store_f32(&t.level[s], r->level[s]);
      float gl, gr; le_pan_gains(r->placement[s], &gl, &gr);
      store_f32(&t.gl[s], gl); store_f32(&t.gr[s], gr);
      const int rack_moved = load_i32(&t.rack[s]) != r->rack[s];
      store_i32(&t.rack[s], r->rack[s]);
      if (!renew && !rack_moved) continue;
      const int instances = p->owner == LE_FX_OWNER_ALL_TRACKS ? (e->out_channels + 1) / 2 : 1;
      for (int bus = 0; bus < instances; ++bus) {
        le_fx_state* fx = p->owner == LE_FX_OWNER_ALL_TRACKS ? &e->all_tracks_fx[bus] : t.fx;
        if (renew) le_fx_entry_renew(fx, s, ty, s < was_count);
        /* A new structure: a rack edge landing here settles at its rack's
         * state on first use instead of ramping from whatever stood here. */
        le_fx_rack_reset(fx, s);
      }
    }
    if (p->owner == LE_FX_OWNER_OUTPUT) {
      /* Every slot's type, marked kept (lane 1) where the entry stayed,
       * so perf_render renews exactly the slots live renewed, then every
       * described parameter, so perf_render holds this recipe's values
       * whatever it held before. The snapshot's view takes them too, so it
       * logs only later granular edits (snapshot_bus_fx). */
      le_obus_snap* view = &e->fx_snap.obus[p->channel];
      for (int s = 0; s < r->count; ++s) {
        const int kept = !(renewed & (1ull << s));
        le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_OUTPUT_FX,
            .fx = {p->channel, kept, s, r->type[s]}});
        const int32_t w = le_fx_param_width(r->type[s]);
        for (int k = 0; k < w; ++k) {
          le_plog_push(e, frame, (le_command){.code = LE_PLOG_SET_OUTPUT_FX_PARAM,
              .fx = {p->channel, 0, LE_PLOG_FX_PARAM_PACK(s, k),
                     (int32_t)f32_to_bits(r->params[s][k])}});
          view->fx_params[s][k] = r->params[s][k];
        }
        view->fx_type[s] = r->type[s];
      }
      le_plog_push(e, frame, (le_command){.code = LE_CMD_SET_OUTPUT_FX_COUNT,
          .fxcount = {p->channel, 0, r->count, 0}});
      for (int s = 0; s < r->count; ++s)
        le_plog_push(e, frame, (le_command){.code = LE_PLOG_SET_OUTPUT_FX_ENABLED,
            .fx = {p->channel, 0, s, r->slot_enabled[s]}});
      le_plog_push(e, frame, (le_command){.code = LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED,
          .arg_i = p->channel, .arg_f = (float)r->enabled});
    }
    if (p->owner == LE_FX_OWNER_LANE || p->owner == LE_FX_OWNER_TRACK ||
        p->owner == LE_FX_OWNER_MONITOR) {
      lane_recipe_log(e, p->channel,
                      p->owner == LE_FX_OWNER_TRACK     ? LE_PLOG_LANE_TRACK
                      : p->owner == LE_FX_OWNER_MONITOR ? LE_PLOG_LANE_INPUT
                                                        : lane,
                      &t, r, was_count, renewed, moved, frame);
    }
    store_i32(t.count, r->count); if (t.pre) store_i32(t.pre, r->pre_count);
    store_i32(t.enabled, r->enabled);
    atomic_store_explicit(t.revision, p->revision, memory_order_release);
    if (p->owner == LE_FX_OWNER_LANE) le_lane_fx_gen_bump(&e->tracks[p->channel].lanes[lane]);
  }
  atomic_store_explicit(&p->applied, 1, memory_order_release);
}

/* Whether a Bounce the callback has yet to install will apply [p]. Such an
 * edit outlives its ticket: the Bounce may wait for a tail long after its
 * command published (SEG-213). */
static int recipe_bounce_pending(le_engine* e, const struct le_prepared_fx* p) {
  if (p->owner != LE_FX_OWNER_LANE && p->owner != LE_FX_OWNER_TRACK) return 0;
  le_bounce_bundle* b = e->tracks[p->channel].bounce_inflight;
  return le_bounce_pending(b) && (b->lane_fx == p || b->track_fx == p);
}

void le_fx_recipe_collect(le_engine* e, int quiescent) {
  if (!e) return;
  const uint64_t published = atomic_load_explicit(&e->a_commands_published, memory_order_acquire);
  struct le_prepared_fx** link = &e->pending_fx_edits;
  while (*link) {
    struct le_prepared_fx* p = *link;
    if (!quiescent && (p->ticket > published || recipe_bounce_pending(e, p))) {
      link = &p->next; continue;
    }
    if (!quiescent && p->image_revision && atomic_load_explicit(
          &e->tracks[p->channel].a_pending_image_revision, memory_order_acquire) == p->image_revision) {
      link = &p->next; continue;
    }
    const int applied = atomic_load_explicit(&p->applied, memory_order_acquire);
    le_plugin_slot** garbage = applied ? p->removed : p->added;
    const int n = applied ? p->removed_count : p->added_count;
    for (int i = 0; i < n; ++i) le_plugin_slot_destroy(garbage[i]);
    if (applied) for (int lane = 0; lane < LE_MAX_LANES; ++lane) {
      if (!(p->lane_mask & (1u << lane))) continue;
      le_recipe_target t;
      if (recipe_target(e, p->owner, p->channel, lane, &t)) {
        const le_fx_recipe* r = le_prepared_recipe(p, lane);
        *t.pushed_count = r->count;
        memcpy(t.pushed_type, r->type, sizeof(r->type));
      }
    }
    *link = p->next; le_rt_free(p);
  }
  if (quiescent) for (int i = 0; i < LE_MAX_TRACKS * LE_MAX_LANES * LE_FX_MAX; ++i) {
    le_plugin_slot_destroy(e->prepared_plugins[i]); e->prepared_plugins[i] = NULL;
  }
}

uint32_t le_engine_fx_recipe_revision(le_engine* e, int owner, int ch, int lane) {
  le_recipe_target t;
  if (!recipe_target(e, owner, ch, lane, &t)) return 0;
  return atomic_load_explicit(t.revision, memory_order_acquire);
}
