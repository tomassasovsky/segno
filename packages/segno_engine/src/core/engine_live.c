/*
 * engine_live.c — the live input through a track's chain (SEG-125).
 *
 * See engine_live.h for the path and le_live (engine_private.h) for the
 * state. What is decided here, per frame:
 *
 * - The live track, one at a time. A capturing track comes first, and its
 *   setting decides: on Off, no track is live. Otherwise the armed track
 *   (le_engine_set_armed_track) on When armed, otherwise the lowest track
 *   waiting to record on When armed.
 * - Each lane's live gain, a fade of ~10 ms toward 1 while its track is the
 *   live one and the lane can be heard, toward 0 otherwise. The input's
 *   ordinary path takes what is left of it (le_live.ord), so an input moves
 *   between the two, or between two tracks, without a step and is never
 *   heard twice at full level.
 * - The gate of an input on While recording that a track with the setting on
 *   records (le_live.gate): open while a track that records the input waits
 *   for its first frame or captures.
 *
 * A lane that cannot be heard (muted, soloed away, faded out, routed to no
 * enabled output, its track without a running effect) leaves the input on its
 * ordinary path. One mute does not count: the one the Rec-mode Stop sends
 * (LE_LANE_MUTE_STOP), which silences the loop and not the playing.
 */
#include "engine_live.h"

#include <string.h>

#include "engine_core.h" /* le_lanes_active */
#include "engine_fade.h" /* le_gate_step */
#include "engine_fx.h"   /* le_fx_chain_quiet_frames, LE_FX_DRAIN_QUIET_MS */
#include "engine_internal.h" /* le_plog_push */

_Static_assert(LE_MAX_MONITORED_INPUTS <= 64, "le_live holds a bit an input");
_Static_assert(LE_MAX_LANES <= 8, "le_trk_job.live_on holds a bit a lane");

void le_live_reset(le_engine* e) {
  le_live* v = &e->live;
  for (int t = 0; t < LE_MAX_TRACKS; ++t) store_i32(&v->a_mode[t], 0);
  store_i32(&v->a_armed, 0);
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) store_i32(&v->a_auto[c], 0);
  v->on = 0;
  v->tracks = v->sounding = v->want = v->clear = v->hold = 0u;
  v->inputs = v->governed = v->may_open = v->open = 0u;
  v->letting_go = v->let_open = 0u;
  memset(v->src, 0, sizeof(v->src));
  memset(v->gain, 0, sizeof(v->gain));
  memset(v->gate_now, 0, sizeof(v->gate_now));
  le_live_perf_armed(e);
}

void le_live_perf_armed(le_engine* e) {
  e->live.logged_track = -1;
  e->live.logged_inputs = 0u;
}

/* Logs a change of what the player hears through a track, for a capture. */
static void le_live_log(le_engine* e, uint64_t frame, int32_t track,
                        uint64_t inputs) {
  le_live* v = &e->live;
  if (inputs == 0u) track = -1;
  if (!e->perf.armed ||
      (track == v->logged_track && inputs == v->logged_inputs)) {
    return;
  }
  /* A full log ring drops the entry (and counts it): kept unlogged, so the
   * next frame tries again. */
  const uint32_t drops =
      atomic_load_explicit(&e->a_perf_log_overruns, memory_order_relaxed);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_LIVE_TRACK,
      .live_log = {track, 0u, (uint32_t)inputs, (uint32_t)(inputs >> 32)}});
  if (atomic_load_explicit(&e->a_perf_log_overruns, memory_order_relaxed) !=
      drops) {
    return;
  }
  v->logged_track = track;
  v->logged_inputs = inputs;
}

static inline int le_live_capturing(const le_track* tr) {
  const int32_t st = load_i32(&((le_track*)tr)->a_state);
  return st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING;
}

/* Whether the count-in holds a Record or an Overdub of the track. */
static inline int le_live_counting(const le_track* tr) {
  const int32_t a = load_i32(&((le_track*)tr)->a_pending_launch);
  return a == 1 || a == 3;
}

static inline uint64_t le_live_input_bit(int32_t c) {
  return c >= 0 && c < LE_MAX_MONITORED_INPUTS ? UINT64_C(1) << c : 0u;
}

/* The inputs [tr]'s lanes record. */
static inline uint64_t le_live_track_inputs(le_track* tr, int32_t lanes) {
  uint64_t m = 0u;
  for (int l = 0; l < lanes; ++l) {
    m |= le_live_input_bit(load_i32(&tr->lanes[l].a_input_channel));
  }
  return m;
}

/* Keeps track [t] on its live chain: no print, and the run a print is
 * matched against starts again (le_run_matches_print). */
static inline void le_live_drop_print(le_engine* e, int t,
                                      const le_wet_entry* track_ent[]) {
  le_track* tr = &e->tracks[t];
  track_ent[t] = NULL;
  if (load_i32(&tr->a_track_cache_active)) {
    store_i32(&tr->a_track_cache_active, 0);
  }
  tr->bus_run.restart = 1;
}

/* Whether the track chain's Pre run, the part a print replaces, holds a slot
 * whose tail outlasts its input. */
static int le_live_pre_rings(le_engine* e, int t) {
  const le_fx_snapshot* sn = &e->fx_snap;
  const int sr = load_i32(&e->a_sample_rate);
  const int32_t none =
      le_fx_chain_quiet_frames(&e->tracks[t].bus.fx, 0, sn->trk_type[t], NULL,
                               sr, e->fx_delay_frames);
  return le_fx_chain_quiet_frames(&e->tracks[t].bus.fx, sn->trk_pre_count[t],
                                  sn->trk_type[t], sn->trk_enabled[t], sr,
                                  e->fx_delay_frames) != none;
}

void le_live_begin(le_engine* e, int tc, const int32_t* lane_n,
                   const le_wet_entry* track_ent[], uint64_t frame) {
  le_live* v = &e->live;
  uint32_t modes = 0u;
  for (int t = 0; t < tc; ++t) {
    v->mode[t] = load_i32(&v->a_mode[t]);
    if (v->mode[t] != LE_MONITOR_THROUGH_OFF) modes |= 1u << t;
  }
  const uint64_t governed = v->governed; /* last callback's */
  v->on = 0;
  v->tracks = 0u;
  v->governed = 0u;
  v->may_open = 0u;
  v->letting_go = 0u;
  v->let_open = 0u;
  if (modes == 0u && v->sounding == 0u && v->hold == 0u && governed == 0u) {
    v->inputs = 0u;
    le_live_log(e, frame, -1, 0u);
    return;
  }
  v->armed = load_i32(&v->a_armed) - 1;
  const le_fx_snapshot* sn = &e->fx_snap;
  uint64_t fed = 0u;     /* what a track with the setting on records */
  uint64_t started = 0u; /* what a track waiting or capturing records */
  for (int t = 0; t < tc; ++t) {
    const uint32_t bit = 1u << t;
    le_track* tr = &e->tracks[t];
    v->chain_on[t] = 0;
    for (int s = 0; s < sn->trk_count[t] && sn->trk_has[t]; ++s) {
      if (sn->trk_type[t][s] != LE_FX_NONE && sn->trk_enabled[t][s]) {
        v->chain_on[t] = 1;
        break;
      }
    }
    const uint64_t in = le_live_track_inputs(tr, lane_n[t]);
    const int busy = le_live_capturing(tr) || tr->pending_record;
    if (busy || le_live_counting(tr)) started |= in;
    if (modes & bit) fed |= in;
    /* A track can turn live inside the callback only from here: every
     * capture that starts in it was waiting, or counted in, at its start. */
    const int may = (modes & bit) && v->chain_on[t] &&
                    (busy || le_live_counting(tr) || v->armed == t);
    if (sn->trk_has[t] && (may || (v->sounding & bit))) v->tracks |= bit;
    if (!sn->trk_has[t]) { /* the chain is gone: nothing to fade through */
      memset(v->gain[t], 0, sizeof(v->gain[t]));
      v->sounding &= ~bit;
      v->clear &= ~bit;
    }
  }
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    const uint64_t bit = UINT64_C(1) << c;
    const int own = load_i32(&e->monitors[c].a_enabled) != 0;
    const int known = (v->inputs & bit) != 0u;
    if ((fed & bit) && load_i32(&v->a_auto[c])) {
      v->governed |= bit;
      /* One that comes under the engine open fades out from there. */
      if ((started & bit) || (known ? v->gate_now[c] > 0.0f : own)) {
        v->may_open |= bit;
      }
    } else if ((governed & bit) && v->gate_now[c] != (own ? 1.0f : 0.0f)) {
      v->governed |= bit;
      v->letting_go |= bit;
      v->may_open |= bit;
      if (own) v->let_open |= bit;
    }
  }
  v->on = v->tracks != 0u || v->governed != 0u;
  if (!v->on) le_live_log(e, frame, -1, 0u);
  /* The live signal has left these, and what it left in their Pre run still
   * rings: a print would cut it off. */
  for (int t = 0; t < tc; ++t) {
    const uint32_t bit = 1u << t;
    if (!(v->hold & bit) || (v->sounding & bit)) continue;
    if (!le_live_pre_rings(e, t)) v->hold &= ~bit;
    le_live_drop_print(e, t, track_ent);
  }
}

void le_live_inputs(le_engine* e, int tc, const int32_t* lane_n,
                    const int* mon_on, const int* mon_mut, int has_in,
                    int ch_in, const float* in_trim,
                    const le_wet_entry* track_ent[]) {
  le_live* v = &e->live;
  if (!v->on) {
    v->inputs = 0u;
    return;
  }
  uint64_t inputs = v->governed;
  for (int t = 0; t < tc; ++t) {
    if (!(v->tracks & (1u << t))) continue;
    inputs |= le_live_track_inputs(&e->tracks[t], lane_n[t]);
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      if (v->gain[t][l] > 0.0f) inputs |= le_live_input_bit(v->src[t][l]);
    }
  }
  v->open = 0u;
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    const uint64_t bit = UINT64_C(1) << c;
    if (!(inputs & bit)) continue;
    const int device = c < LE_INSTRUMENT_SOURCE_BASE;
    const int here = (!device || (has_in && c < ch_in)) && !mon_mut[c];
    if (here && mon_on[c]) v->open |= bit;
    /* A chain that starts because the engine opens its input holds whatever
     * it last ran on, which a take would record: it comes in through its
     * re-enable ramp, as one that starts for a take does
     * (le_heard_add_jobs). */
    if ((v->governed & v->open & bit) && !(e->heard_jobs & bit)) {
      le_monitor_input* m = &e->monitors[c];
      int32_t n = load_i32(&m->a_fx_count);
      if (n > LE_FX_MAX) n = LE_FX_MAX;
      for (int32_t s = 0; s < n; ++s) {
        le_fx_enable_force_bypass(&m->fx, s);
        le_fx_rack_reset(&m->fx, s);
      }
    }
    v->trim[c] = device && c < ch_in ? in_trim[c] : 1.0f;
    /* An input that was on its ordinary path until now: what the player
     * heard there is where its gate starts. */
    if (!(v->inputs & bit)) {
      const int was = (v->governed & bit)
                          ? here && load_i32(&e->monitors[c].a_enabled)
                          : here && mon_on[c];
      v->gate_now[c] = was ? 1.0f : 0.0f;
    }
  }
  v->inputs = inputs;
  /* A live signal cannot pass a bypassed effect, so the track is on its live
   * chain before one joins. With every input closed none does. */
  for (int t = 0; t < tc; ++t) {
    const uint32_t bit = 1u << t;
    if (!(v->tracks & bit)) continue;
    if (!(v->sounding & bit) &&
        !(le_live_track_inputs(&e->tracks[t], lane_n[t]) & v->open)) {
      v->tracks &= ~bit;
      continue;
    }
    le_live_drop_print(e, t, track_ent);
  }
}

/* The live track at this frame, or -1 (the order in this file's header). */
static int le_live_track(const le_engine* e, int tc) {
  const le_live* v = &e->live;
  for (int t = 0; t < tc; ++t) {
    if (le_live_capturing(&e->tracks[t])) {
      return v->mode[t] != LE_MONITOR_THROUGH_OFF ? t : -1;
    }
  }
  if (v->armed >= 0 && v->armed < tc &&
      v->mode[v->armed] == LE_MONITOR_THROUGH_ARMED) {
    return v->armed;
  }
  for (int t = 0; t < tc; ++t) {
    if (v->mode[t] == LE_MONITOR_THROUGH_ARMED &&
        (e->tracks[t].pending_record || le_live_counting(&e->tracks[t]))) {
      return t;
    }
  }
  return -1;
}

/* Moves the gates of the inputs on While recording a step, and returns the
 * inputs that are closing. Leaves every input's gate before the step in
 * [was]. */
static uint64_t le_live_gates(le_engine* e, uint32_t i, int tc,
                              const int32_t* lane_n, float step, float* was) {
  le_live* v = &e->live;
  uint64_t started = 0u;
  if (v->governed != 0u) {
    for (int t = 0; t < tc; ++t) {
      le_track* tr = &e->tracks[t];
      if (tr->pending_record || le_live_capturing(tr)) {
        started |= le_live_track_inputs(tr, lane_n[t]);
      }
    }
  }
  uint64_t closing = 0u;
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    const uint64_t bit = UINT64_C(1) << c;
    if (!(v->inputs & bit)) continue;
    float g = v->gate_now[c];
    was[c] = g;
    if (!(v->open & bit)) {
      g = 0.0f;
    } else if (!(v->governed & bit)) {
      g = 1.0f;
    } else {
      const int start = (v->letting_go & bit) ? (v->let_open & bit) != 0u
                                              : (started & bit) != 0u;
      g = le_gate_step(g, start ? 1.0f : 0.0f, step);
      if (!start) closing |= bit;
    }
    v->gate_now[c] = g;
    v->gate[c][i] = g;
  }
  return closing;
}

void le_live_frame(le_engine* e, uint32_t i, int tc, const int32_t* lane_n,
                   const int* solo, int any_solo, uint32_t out_enabled,
                   float step, uint64_t frame) {
  le_live* v = &e->live;
  float was[LE_MAX_MONITORED_INPUTS];
  const uint64_t closing = le_live_gates(e, i, tc, lane_n, step, was);
  /* What the tracks take from each input's ordinary path. */
  float taken[LE_MAX_MONITORED_INPUTS] = {0};
  int live = le_live_track(e, tc);
  if (live >= 0 &&
      (!(v->tracks & (1u << live)) || !v->chain_on[live] ||
       (any_solo && !solo[live]) || e->tracks[live].fade_sample <= 0.0f)) {
    live = -1;
  }
  v->want = 0u;
  v->sounding = 0u;
  uint64_t heard = 0u; /* the inputs that go through the live track */
  for (int t = 0; t < tc; ++t) {
    if (!(v->tracks & (1u << t))) continue;
    le_track* tr = &e->tracks[t];
    le_trk_job* j = &e->trk_job[t];
    float mine[LE_MAX_MONITORED_INPUTS] = {0};
    uint64_t used = 0u;
    uint8_t on = 0u;
    uint32_t mask = 0u;
    float loudest = 0.0f;
    for (int l = 0; l < LE_MAX_LANES; ++l) {
      le_lane* ln = &tr->lanes[l];
      const int32_t in = l < lane_n[t] ? load_i32(&ln->a_input_channel) : -1;
      const uint32_t outs =
          atomic_load_explicit(&ln->a_output_mask, memory_order_relaxed) &
          out_enabled;
      const uint64_t in_bit = le_live_input_bit(in) & v->inputs & v->open;
      const int want =
          t == live && in_bit != 0u && !(closing & in_bit) && outs != 0u &&
          (!load_i32(&ln->a_muted) || ((tr->stop_muted >> l) & 1u));
      if (want) {
        v->want |= 1u << t;
        heard |= in_bit;
      }
      const float vol = load_f32(&ln->a_vol_bits);
      const float to_l = vol * load_f32(&ln->a_pan_gl_bits);
      const float to_r = vol * load_f32(&ln->a_pan_gr_bits);
      float g = v->gain[t][l];
      if (g == 0.0f) {
        if (!want) continue;
        v->src[t][l] = in;
        v->side_l[t][l] = to_l;
        v->side_r[t][l] = to_r;
      } else {
        v->side_l[t][l] = le_gate_step(v->side_l[t][l], to_l, step);
        v->side_r[t][l] = le_gate_step(v->side_r[t][l], to_r, step);
      }
      /* A lane whose input changed fades the old one out first. */
      const int32_t c = v->src[t][l];
      const uint64_t bit = UINT64_C(1) << c;
      const float to = want && c == in ? 1.0f : 0.0f;
      if (v->gate_now[c] == 0.0f) {
        g = 0.0f; /* closed: nothing is heard on either path */
      } else if (was[c] == 0.0f) {
        g = to; /* just opened, so there is nothing to fade from */
      } else if (!(closing & bit)) {
        g = le_gate_step(g, to, step);
      } /* closing: it stays where it is until it is silent */
      v->gain[t][l] = g;
      if (g == 0.0f) continue;
      const float k = g * v->gate_now[c] * v->trim[c];
      le_trk_job_lane* jl = &j->lane[l];
      jl->live_l[i] = k * v->side_l[t][l];
      jl->live_r[i] = k * v->side_r[t][l];
      jl->live_src[i] = (uint8_t)c;
      on |= (uint8_t)(1u << l);
      mask |= outs;
      used |= bit;
      if (g > loudest) loudest = g;
      if (g > mine[c]) mine[c] = g;
    }
    j->live_on[i] = on;
    j->live_mg[i] = loudest;
    j->live_mask[i] = mask;
    j->live_in |= used;
    if (on == 0u) continue;
    v->sounding |= 1u << t;
    v->hold |= 1u << t;
    for (int c = 0; used != 0u; ++c, used >>= 1) {
      if (used & 1u) taken[c] += mine[c];
    }
  }
  le_live_log(e, frame, live, heard);
  for (int c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    if (!(v->inputs & (UINT64_C(1) << c))) continue;
    v->ord[c][i] = taken[c] < 1.0f ? 1.0f - taken[c] : 0.0f;
  }
}
