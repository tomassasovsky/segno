/*
 * engine_render.c — the shared render recipe for Bounce and Save selected
 * audio (#1202; plan docs/plan/2026-10-06-feat-render-recipe-bounce-plan.md).
 *
 * WHAT IS RENDERED (plan 4.2-4.6). The selected recorded tracks, regardless
 * of transport, Mute and Solo, as the live mixer would play them with no
 * gates: per lane the take's material (its Pre print, made by the wet cache's
 * own print function, or dry x level), the lane's Post entries, the lane pan;
 * per track its gain x the frozen Fade amount and its track chain (or the
 * whole-track print where the live rig prints one); optionally the All tracks
 * chain (Mix FX). A take that follows the tempo renders over the span it
 * plays over now, with its pitch mode (plan 4.6, SEG-212): its material is
 * laid out over that span before anything else runs on it. Never live
 * inputs, monitors, click, output buses, output FX or the master. Hosted
 * plugins render dry and are reported in the plan.
 *
 * LIFECYCLE. One job per engine.
 *  - begin (control): measure, freeze the chains and levels, reserve the
 *    job's bytes against the wet cache's cap, post LE_CMD_RENDER_FREEZE.
 *  - freeze (audio thread, engine_process.c): records each source's read law
 *    (clock position at the top of the current iteration, direction, origin,
 *    live slot, length, state, Fade amount, audio revision) into the
 *    engine-owned record, at the next drain — no wait for a loop top.
 *  - staging (control, the cache tick): copies each source lane's frozen slot
 *    in bounded chunks under the cache's copy-at-enqueue gate; a revision
 *    that moves fails the job with LE_ERR_TRACKS_CHANGED.
 *  - rendering (the cache worker): one unit per call — a lane laid out over
 *    its span, a lane print, a track
 *    print, the state setup, or one slice of the window — interleaved with
 *    the cache's own prints by the worker's priority rule.
 *  - collection (control): DONE / FAILED reach poll; the job lives until
 *    cancel (or the next begin after a terminal state).
 *
 * OWNERSHIP. The job is control-allocated. The worker reaches it only through
 * a_render_runnable while a_render_worker_busy is set (both seq_cst), so a
 * job retired from the control side is freed only once the worker is
 * provably out of it. No audio-thread allocation; the callback only writes
 * the engine-owned freeze record.
 */
#include "engine_render.h"

#include <math.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "engine_cache.h"    /* le_fx_frozen_*, le_fx_print */
#include "engine_core.h"     /* le_lanes_active, le_effective_state, le_push_cmd */
#include "engine_read_head.h" /* le_head_index, the live read law */
#include "engine_fx.h"       /* fx_apply_chain(_with_gain), state teardown */
#include "engine_heard.h"    /* the heard image (#1713) */
#include "engine_own_rate.h" /* le_slot_read */
#include "engine_take.h"     /* le_take_room (SEG-300) */
#include "engine_wav.h"      /* the one native WAV writer */
#include "../stretch/le_stretch.h" /* Pitch Unchanged over another span */
#include "segno_engine_api.h"

/* Worker-side progress, published to control. */
enum {
  LE_RW_WAITING = 0,  /* not yet staged */
  LE_RW_RUNNABLE = 1, /* staged; the worker renders it */
  LE_RW_DONE = 2,
  LE_RW_FAILED = 3,
};

typedef struct le_render_lane {
  float* dry;  /* staged frames [0, take), then laid out over [0, len) */
  float* pre;  /* the Pre print (2 x len), or NULL; a heard lane's image,
                * staged and laid out like `dry` */
  float vol, gl, gr;
  /* The lane plays its heard image (#1713): staged into `pre` at level, with
   * no chain (the image is what the chain made). */
  int heard;
  le_fx_frozen_chain chain;
  le_fx_state* fx; /* the Post stage, NULL without Post entries */
  int32_t post_bits[LE_FX_MAX];
  int has_pre, has_post;
} le_render_lane;

typedef struct le_render_src {
  int32_t channel, lanes, once;
  int32_t take; /* the recorded length: what is staged */
  int32_t len;  /* the song frames it plays over: what is rendered */
  int32_t out;  /* le_track_want_out: len when the take is stretched to it at
                 * its own pitch, take when it is read faster or slower */
  float gain, fade;
  le_fx_frozen_chain track;
  le_fx_state* tfx;
  int32_t track_bits[LE_FX_MAX];
  int track_has;     /* a real entry on the track chain */
  int track_printed; /* the live rig plays the whole-track print */
  float* tpre;       /* that print (2 x len) */
  int64_t base0;
  int32_t reversed, offset, slot;
  int64_t once_start;
  uint32_t audio_rev;
  int plugin;
  le_render_lane lane[LE_MAX_LANES];
} le_render_src;

struct le_render_job {
  uint32_t id;
  le_render_request req;
  char* path;
  char* part_path;
  le_render_plan plan;
  int32_t frames, sample_rate, cap, passes;
  uint64_t i_ref; /* the iteration the freeze landed in */
  int32_t nsrc;
  le_render_src src[LE_MAX_TRACKS];
  le_fx_frozen_chain mix;
  le_fx_state* mixfx;
  /* The chains' musical time (le_fx_tempo): the song tempo when the job was
   * posted (the loop's grid rate when it has one), beat 0 at the render's
   * frame 0, the loop top it starts from, and again at every loop top
   * ([loop_len] frames apart; 0 with no shared loop), as live. */
  le_fx_tempo tempo;
  int32_t loop_len;
  int32_t mix_bits[LE_FX_MAX];
  int mix_on;
  int64_t bytes;  /* what the job holds, against LE_RENDER_BUDGET_BYTES */
  le_engine* engine;
  /* control */
  int32_t state; /* le_render_state */
  int32_t result;
  int32_t stage_src, stage_lane, stage_pos;
  int64_t stage_total; /* lane frames to stage, for progress */
  int64_t staged;      /* lane frames staged so far */
  /* worker */
  _Atomic int32_t a_work;
  _Atomic int32_t a_result;
  _Atomic int32_t a_permille;
  _Atomic int32_t a_cancel;
  int32_t unit;   /* setup units done */
  int32_t units;  /* setup units in all */
  int32_t pass;
  int32_t pos;
  float* out;     /* memory: 2 x frames; file: 2 x slice */
  le_wav_writer wav;
  int wav_open;
};

/* ---- small helpers ---- */

static uint64_t le_render_gcd(uint64_t a, uint64_t b) {
  while (b != 0) {
    const uint64_t t = a % b;
    a = b;
    b = t;
  }
  return a;
}

static int64_t le_render_mod(int64_t v, int64_t m) {
  v %= m;
  return v < 0 ? v + m : v;
}

static float le_render_tempo(le_engine* e) {
  return bits_to_f32(
      atomic_load_explicit(&e->a_tempo_bpm_bits, memory_order_acquire));
}

/* Seeds [fx]'s Pumpers settled at its tempo and clock, as a running chain
 * is (le_fx_pumper_seed_settled). */
static void le_render_seed_pumpers(le_fx_state* fx, const le_fx_frozen_chain* c,
                                   int32_t sr) {
  for (int32_t s = 0; s < c->count && s < LE_FX_MAX; ++s) {
    if (c->type[s] == LE_FX_PUMPER) {
      le_fx_pumper_seed_settled(fx, s, c->params[s], sr);
    }
  }
}

static int le_render_engine_ok(le_engine* e) {
  return e != NULL &&
         atomic_load_explicit(&e->a_configured, memory_order_acquire);
}

/* ---- measure ---- */

/* The verdict and plan. *lens receives the song frames each selected source
 * plays over (le_track_play_span). */
static int32_t le_render_measure_impl(le_engine* e, const le_render_request* q,
                                      le_render_plan* plan,
                                      int32_t lens[LE_MAX_TRACKS]) {
  memset(plan, 0, sizeof(*plan));
  if (q == NULL) return LE_ERR_INVALID;
  const uint32_t all =
      e->track_count >= 32 ? 0xffffffffu : ((1u << e->track_count) - 1u);
  if (q->source_mask == 0 || (q->source_mask & ~all)) return LE_ERR_INVALID;
  if (q->tails != LE_RENDER_WRAP && q->tails != LE_RENDER_CUT) {
    return LE_ERR_INVALID;
  }
  if (q->target != LE_RENDER_TARGET_MEMORY &&
      q->target != LE_RENDER_TARGET_FILE) {
    return LE_ERR_INVALID;
  }
  if (q->target == LE_RENDER_TARGET_FILE &&
      (q->path == NULL || q->path[0] == '\0')) {
    return LE_ERR_INVALID;
  }
  if (q->length_bars < 0 || q->max_frames < 0) return LE_ERR_INVALID;
  const int32_t sr = e->sample_rate;
  const float bpm = le_render_tempo(e);
  const int tempo_set = bpm > 0.0f;
  plan->tempo_set = tempo_set;
  /* The cap: 1024 beats at the tempo, or 512 seconds without one. */
  const uint64_t cap = tempo_set
      ? (uint64_t)floor(1024.0 * 60.0 * (double)sr / (double)bpm)
      : (uint64_t)512 * (uint64_t)sr;
  uint64_t cycle = 1;
  int lcm_ok = 1;
  for (int32_t t = 0; t < e->track_count; ++t) {
    if (!(q->source_mask & (1u << t))) continue;
    le_track* tr = &e->tracks[t];
    const int32_t st = le_effective_state(tr);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        atomic_load_explicit(&tr->a_layer_in_flight, memory_order_acquire)) {
      return LE_ERR_NOT_READY;
    }
    const int32_t len = le_track_play_span(e, tr);
    if (st == LE_TRACK_EMPTY || len <= 0) return LE_ERR_INVALID;
    lens[t] = len;
    if (lcm_ok) {
      cycle = cycle / le_render_gcd(cycle, (uint64_t)len) * (uint64_t)len;
      if (cycle > cap) lcm_ok = 0; /* also guards the next multiply */
    }
    /* Plugins render dry; name the tracks that hold one. */
    le_fx_frozen_chain chain;
    int plugin = 0;
    for (int32_t l = 0; l < le_lanes_active(tr) && !plugin; ++l) {
      LE_FX_FROZEN_CAPTURE(&chain, &tr->lanes[l]);
      plugin = le_fx_frozen_has(&chain, 0, chain.count, LE_FX_PLUGIN);
    }
    if (!plugin) {
      LE_FX_FROZEN_CAPTURE(&chain, &tr->bus);
      plugin = le_fx_frozen_has(&chain, 0, chain.count, LE_FX_PLUGIN);
    }
    if (plugin) plan->plugin_mask |= 1u << t;
    if (bits_to_f32(atomic_load_explicit(&tr->a_fade_amount,
                                         memory_order_seq_cst)) < 1.0f) {
      plan->faded_mask |= 1u << t;
    }
  }
  int64_t frames;
  if (q->length_bars > 0) {
    if (!tempo_set) return LE_ERR_INVALID; /* no bars without a tempo */
    int32_t num = load_i32(&e->a_ts_num);
    if (num < 1) num = 4;
    int32_t bars = q->length_bars;
    if (bars > 1024 / num) bars = 1024 / num; /* the policy's clamp */
    if (bars < 1) bars = 1;
    frames = (int64_t)llround((double)bars * num * 60.0 * sr / bpm);
    plan->method = LE_RENDER_CHOSEN_LENGTH;
  } else {
    if (!lcm_ok) return LE_ERR_NO_COMMON_CYCLE;
    frames = (int64_t)cycle;
    plan->method = LE_RENDER_COMMON_CYCLE;
  }
  if (frames <= 0 || frames > INT32_MAX / 2) return LE_ERR_CAPACITY;
  plan->frames = (int32_t)frames;
  /* A Once source longer than a chosen window cannot play its whole pass:
   * only the part inside the window sounds, and none of it when the pass
   * starts after the window ends. Where the pass starts is the live phase at
   * the freeze, so the readout names every such source (review L-D1). */
  for (int32_t t = 0; t < e->track_count; ++t) {
    if ((q->source_mask & (1u << t)) && lens[t] > frames &&
        load_i32(&e->tracks[t].a_one_shot) != 0) {
      plan->once_cut_mask |= 1u << t;
    }
  }
  if (tempo_set) {
    plan->beats_milli =
        (int32_t)llround((double)frames * bpm * 1000.0 / (60.0 * sr));
  }
  if (q->max_frames > 0 && frames > q->max_frames) return LE_ERR_CAPACITY;
  return LE_OK;
}

int32_t le_engine_render_measure(le_engine* engine,
                                 const le_render_request* request,
                                 le_render_plan* plan) {
  if (engine == NULL || plan == NULL) return LE_ERR_INVALID;
  if (!le_render_engine_ok(engine)) return LE_ERR_NOT_RUNNING;
  int32_t lens[LE_MAX_TRACKS];
  return le_render_measure_impl(engine, request, plan, lens);
}

/* ---- job lifetime ---- */

static void le_render_free_buffers(le_render_job* j) {
  for (int32_t i = 0; i < j->nsrc; ++i) {
    le_render_src* s = &j->src[i];
    for (int32_t l = 0; l < s->lanes; ++l) {
      le_render_lane* ln = &s->lane[l];
      free(ln->dry);
      free(ln->pre);
      ln->dry = ln->pre = NULL;
      if (ln->fx != NULL) {
        le_fx_state_free_buffers(ln->fx);
        free(ln->fx);
        ln->fx = NULL;
      }
    }
    free(s->tpre);
    s->tpre = NULL;
    if (s->tfx != NULL) {
      le_fx_state_free_buffers(s->tfx);
      free(s->tfx);
      s->tfx = NULL;
    }
  }
  if (j->mixfx != NULL) {
    le_fx_state_free_buffers(j->mixfx);
    free(j->mixfx);
    j->mixfx = NULL;
  }
  free(j->out);
  j->out = NULL;
  if (j->wav_open) {
    le_wav_abandon(&j->wav);
    j->wav_open = 0;
    if (j->part_path != NULL) remove(j->part_path);
  }
}

static void le_render_free_job(le_render_job* j) {
  if (j == NULL) return;
  le_render_free_buffers(j);
  free(j->path);
  free(j->part_path);
  free(j);
}

/* Frees a retired job once the worker is provably out of it. */
static void le_render_sweep_retired(le_engine* e) {
  if (e->render_retired == NULL) return;
  if (atomic_load_explicit(&e->a_render_worker_busy, memory_order_seq_cst)) {
    return;
  }
  le_render_free_job(e->render_retired);
  e->render_retired = NULL;
}

/* Detaches the current job from the worker and retires it. */
static void le_render_retire(le_engine* e) {
  le_render_job* j = e->render_job;
  if (j == NULL) return;
  atomic_store_explicit(&j->a_cancel, 1, memory_order_seq_cst);
  atomic_store_explicit(&e->a_render_runnable, NULL, memory_order_seq_cst);
  e->render_job = NULL;
  if (e->render_retired != NULL) {
    /* At most one retired job at a time: the previous one waits for the
     * worker exactly like this one. */
    while (atomic_load_explicit(&e->a_render_worker_busy,
                                memory_order_seq_cst)) {
    }
    le_render_free_job(e->render_retired);
  }
  e->render_retired = j;
  le_render_sweep_retired(e);
}

static void le_render_fail(le_render_job* j, int32_t result) {
  j->state = LE_RENDER_FAILED;
  j->result = result;
}

/* ---- begin ---- */

/* [c]'s entries in units of one stereo 1 s ring (fx_delay_frames x 2), the
 * Mode delay's line included. */
static int64_t le_render_ring_entries(const le_fx_frozen_chain* c) {
  return c->count <= 0 ? 0 : c->count < LE_FX_MAX ? c->count : LE_FX_MAX;
}

/* The octaver-kind entries of chain [c], each holding a kernel's buffers
 * (le_fx_octaver_bytes) on top of what an entry is charged. */
static int64_t le_render_pitch_entries(const le_fx_frozen_chain* c) {
  int64_t n = 0;
  for (int32_t s = 0; s < c->count && s < LE_FX_MAX; ++s) {
    n += le_fx_type_hops(c->type[s]) != 0;
  }
  return n;
}

/* The blocks of chain [c]'s heap-state kinds (le_fx_kind_bytes), on top
 * of what an entry is charged. */
static int64_t le_render_kind_bytes(const le_fx_frozen_chain* c) {
  int64_t n = 0;
  for (int32_t s = 0; s < c->count && s < LE_FX_MAX; ++s) {
    n += (int64_t)le_fx_kind_bytes(c->type[s]);
  }
  return n;
}

static int64_t le_render_job_bytes(const le_render_job* j) {
  int64_t bytes = 0;
  int64_t layout = 0; /* the most one lane's layout adds while it runs */
  for (int32_t i = 0; i < j->nsrc; ++i) {
    const le_render_src* s = &j->src[i];
    const int64_t len = s->len;
    const int64_t held = s->take > s->len ? s->take : s->len;
    for (int32_t l = 0; l < s->lanes; ++l) {
      const int heard = s->lane[l].heard;
      bytes += held * 4; /* the dry take, staged or laid out */
      if (heard) bytes += 2 * held * 4; /* its image */
      if (s->lane[l].has_pre) bytes += 2 * len * 4;
      const int64_t both = (heard ? 4 : 1) * ((int64_t)s->take + len) * 4;
      if (s->take != s->len && both > layout) layout = both;
    }
    if (s->track_printed) bytes += 4 * len * 4; /* assembly + track print */
  }
  bytes += layout;
  bytes += j->req.target == LE_RENDER_TARGET_MEMORY
               ? 2ll * j->frames * 4
               : 2ll * LE_RENDER_SLICE_FRAMES * 4;
  /* The heap effect states the job prepares: one per lane, track and Mix
   * FX chain (and one transient per print), each entry's rings at most a
   * stereo delay line of fx_delay_frames, or a Mode delay's 4 s mono line
   * (two stereo rings' worth). */
  int64_t entries = le_render_ring_entries(&j->mix);
  int64_t pitch = le_render_pitch_entries(&j->mix);
  int64_t kinds = le_render_kind_bytes(&j->mix);
  int64_t states = 1;
  for (int32_t i = 0; i < j->nsrc; ++i) {
    const le_render_src* s = &j->src[i];
    entries += le_render_ring_entries(&s->track);
    pitch += le_render_pitch_entries(&s->track);
    kinds += le_render_kind_bytes(&s->track);
    states += 2;
    for (int32_t l = 0; l < s->lanes; ++l) {
      /* A heard lane runs its Post entries alone (#1741): the image stands
       * for its Pre run. */
      const le_fx_frozen_chain* c = &s->lane[l].chain;
      le_fx_frozen_chain post;
      if (s->lane[l].heard && c->pre > 0) {
        post.count = c->count > c->pre ? c->count - c->pre : 0;
        for (int32_t k = 0; k < post.count && c->pre + k < LE_FX_MAX; ++k) {
          post.type[k] = c->type[c->pre + k];
        }
        c = &post;
      }
      entries += le_render_ring_entries(c);
      pitch += le_render_pitch_entries(c);
      kinds += le_render_kind_bytes(c);
      states += 2;
    }
  }
  /* An entry of a heap-state kind (le_fx_kinds) adds its kind's block, and
   * its state's table, counted for every state. */
  bytes += states * (int64_t)(sizeof(le_fx_state) + sizeof(le_fx_kinds)) +
           entries * (2ll * j->cap * (int64_t)sizeof(float) + 16384) +
           pitch * (int64_t)le_fx_octaver_bytes(j->cap) + kinds;
  return bytes;
}

int32_t le_engine_render_begin(le_engine* engine,
                               const le_render_request* request,
                               uint32_t* job) {
  if (engine == NULL || request == NULL || job == NULL) return LE_ERR_INVALID;
  if (!le_render_engine_ok(engine)) return LE_ERR_NOT_RUNNING;
  le_render_sweep_retired(engine);
  if (engine->render_job != NULL) {
    if (engine->render_job->state != LE_RENDER_DONE &&
        engine->render_job->state != LE_RENDER_FAILED) {
      return LE_ERR_ALREADY_RUNNING;
    }
    le_render_retire(engine); /* a finished job gives way to a new one */
  }
  if (engine->cache == NULL) return LE_ERR_UNSUPPORTED;
  le_engine_drain_events(engine);
  int32_t lens[LE_MAX_TRACKS];
  le_render_plan plan;
  const int32_t verdict = le_render_measure_impl(engine, request, &plan, lens);
  if (verdict != LE_OK) return verdict;

  le_render_job* j = (le_render_job*)calloc(1, sizeof(le_render_job));
  if (j == NULL) return LE_ERR_CAPACITY;
  j->req = *request;
  j->plan = plan;
  j->frames = plan.frames;
  j->sample_rate = engine->sample_rate;
  {
    float bpm = le_render_tempo(engine);
    if (!(bpm > 0.0f)) bpm = 120.0f;
    int32_t num = atomic_load_explicit(&engine->a_ts_num, memory_order_acquire);
    int32_t den = atomic_load_explicit(&engine->a_ts_den, memory_order_acquire);
    if (num <= 0 || num > 255) num = 4;
    if (den <= 0 || den > 255) den = 4;
    const int32_t sr = engine->sample_rate > 0 ? engine->sample_rate : 48000;
    const int32_t mode =
        atomic_load_explicit(&engine->a_looper_mode, memory_order_acquire);
    const int32_t len =
        atomic_load_explicit(&engine->a_master_len, memory_order_acquire);
    const int32_t beats =
        atomic_load_explicit(&engine->a_loop_beats, memory_order_acquire);
    j->loop_len = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG
                      ? 0
                      : (len > 0 ? len : 0);
    j->tempo.qpf =
        j->loop_len > 0 && beats > 0
            ? (float)((double)beats * 4.0 / (double)den / (double)j->loop_len)
            : (float)((double)bpm / 60.0 / (double)sr * 4.0 / (double)den);
    j->tempo.num = num;
    j->tempo.den = den;
    /* An Auto Harmonizer sings on the chord it is on now. */
    j->tempo.chords =
        atomic_load_explicit(&engine->a_fx_chords, memory_order_relaxed);
  }
  j->cap = engine->fx_delay_frames;
  j->passes = request->tails == LE_RENDER_WRAP ? 2 : 1;
  if (request->target == LE_RENDER_TARGET_FILE) {
    const size_t n = strlen(request->path);
    j->path = (char*)malloc(n + 1);
    j->part_path = (char*)malloc(n + 6);
    if (j->path == NULL || j->part_path == NULL) {
      le_render_free_job(j);
      return LE_ERR_CAPACITY;
    }
    memcpy(j->path, request->path, n + 1);
    snprintf(j->part_path, n + 6, "%s.part", request->path);
    j->req.path = j->path;
  }
  /* Freeze what the control thread owns: chains, levels, pans, gains. The
   * callback freezes the read law; staging freezes the PCM. */
  for (int32_t t = 0; t < engine->track_count; ++t) {
    if (!(request->source_mask & (1u << t))) continue;
    le_track* tr = &engine->tracks[t];
    le_render_src* s = &j->src[j->nsrc++];
    s->channel = t;
    s->take = load_i32(&tr->lanes[0].a_len);
    s->len = lens[t];
    s->out = le_track_want_out(engine, tr);
    s->lanes = le_lanes_active(tr);
    s->once = load_i32(&tr->a_one_shot) != 0;
    s->gain = load_f32(&tr->a_gain_bits);
    int lanes_post = 0;
    for (int32_t l = 0; l < s->lanes; ++l) {
      le_lane* src = &tr->lanes[l];
      le_render_lane* ln = &s->lane[l];
      LE_FX_FROZEN_CAPTURE(&ln->chain, src);
      /* A lane playing its heard image plays it for its Pre run, so that
       * is not printed; its Post entries run over it (#1741). */
      ln->heard = le_heard_lane_plays(engine, t, l);
      ln->vol = load_f32(&src->a_vol_bits);
      ln->gl = load_f32(&src->a_pan_gl_bits);
      ln->gr = load_f32(&src->a_pan_gr_bits);
      ln->has_pre = !ln->heard &&
                    le_fx_frozen_has(&ln->chain, 0, ln->chain.pre, LE_FX_NONE);
      ln->has_post = le_fx_frozen_has(&ln->chain, ln->chain.pre,
                                      ln->chain.count, LE_FX_NONE);
      le_fx_frozen_bits(&ln->chain, ln->chain.pre, ln->chain.count,
                        ln->post_bits);
      lanes_post |= ln->has_post;
      if (le_fx_frozen_has(&ln->chain, 0, ln->chain.count, LE_FX_PLUGIN)) {
        s->plugin = 1;
      }
    }
    LE_FX_FROZEN_CAPTURE(&s->track, &tr->bus);
    s->track_has = le_fx_frozen_has(&s->track, 0, s->track.count, LE_FX_NONE);
    /* The live rig plays the whole-track print only while every part is
     * wholly Pre (slice 3e); otherwise the track chain runs live. */
    s->track_printed =
        !lanes_post &&
        le_fx_frozen_has(&s->track, 0, s->track.pre, LE_FX_NONE);
    le_fx_frozen_bits(&s->track, s->track_printed ? s->track.pre : 0,
                      s->track.count, s->track_bits);
  }
  if (request->mix_fx) {
    LE_FX_FROZEN_CAPTURE(&j->mix, &engine->all_tracks);
    j->mix.pre = 0;
    j->mix_on = le_fx_frozen_has(&j->mix, 0, j->mix.count, LE_FX_NONE);
    le_fx_frozen_bits(&j->mix, 0, j->mix.count, j->mix_bits);
  }
  /* Setup units: one to lay reversed sources out in read order, one per
   * lane laid out over another span, one per lane print, one per track print,
   * one for the states. */
  j->units = 1;
  for (int32_t i = 0; i < j->nsrc; ++i) {
    if (j->src[i].take != j->src[i].len) j->units += j->src[i].lanes;
    for (int32_t l = 0; l < j->src[i].lanes; ++l) {
      j->units += j->src[i].lane[l].has_pre;
    }
    j->units += j->src[i].track_printed;
  }
  j->units += 1;

  /* The recipe has its own budget (plan 4.7, D-M2): it never evicts the
   * wet cache's prints, so starting a render cannot change what plays. */
  const int64_t bytes = le_render_job_bytes(j);
  if (bytes > LE_RENDER_BUDGET_BYTES) {
    le_render_free_job(j);
    return LE_ERR_CAPACITY;
  }
  const int32_t room = le_take_room(engine, bytes);
  if (room != LE_OK) {
    le_render_free_job(j);
    return room;
  }
  j->bytes = bytes;
  j->engine = engine;

  uint32_t id = ++engine->render_next_id;
  if (id == 0) id = ++engine->render_next_id;
  j->id = id;
  atomic_store_explicit(&engine->render_freeze.a_id, id, memory_order_release);
  const int32_t rc = le_push_cmd(
      engine, (le_command){.code = LE_CMD_RENDER_FREEZE,
                           .render_freeze = {&engine->render_freeze, id,
                                             request->source_mask}});
  if (rc != LE_OK) {
    atomic_store_explicit(&engine->render_freeze.a_id, 0, memory_order_release);
    le_render_free_job(j);
    return rc;
  }
  j->state = LE_RENDER_FREEZING;
  engine->render_job = j;
  *job = id;
  return LE_OK;
}

/* ---- control heartbeat: freeze, staging, collection ---- */

static void le_render_after_freeze(le_engine* e, le_render_job* j) {
  const le_render_freeze* fz = &e->render_freeze;
  j->i_ref = fz->i_ref;
  for (int32_t i = 0; i < j->nsrc; ++i) {
    le_render_src* s = &j->src[i];
    const le_render_freeze_src* f = &fz->src[s->channel];
    if (f->state == LE_TRACK_RECORDING || f->state == LE_TRACK_OVERDUBBING ||
        f->state == LE_TRACK_EMPTY || f->len != s->take || f->span != s->len ||
        le_track_want_out(e, &e->tracks[s->channel]) != s->out) {
      le_render_fail(j, LE_ERR_TRACKS_CHANGED);
      return;
    }
    s->base0 = f->base0;
    s->reversed = f->reversed;
    s->offset = f->offset;
    s->slot = f->slot;
    s->fade = f->fade;
    s->audio_rev = f->audio_rev;
    /* A Once source's single pass starts at the first window frame its law
     * reads the lap start; the pass wraps around the window end. */
    s->once_start =
        s->reversed ? le_render_mod((int64_t)s->offset - s->base0, s->len)
                    : le_render_mod(-(s->base0 + s->offset), s->len);
    for (int32_t l = 0; l < s->lanes; ++l) {
      s->lane[l].dry = (float*)calloc((size_t)s->take, sizeof(float));
      if (s->lane[l].dry == NULL) {
        le_render_fail(j, LE_ERR_CAPACITY);
        return;
      }
      /* The lane must play what it played at begin, its image or its
       * clean take (a source switch or an attach since begin re-renders),
       * and the frozen slot hold that image. */
      if (le_heard_lane_plays(e, s->channel, l) != s->lane[l].heard ||
          (s->lane[l].heard && !le_slot_heard(e, s->channel, l, s->slot))) {
        le_render_fail(j, LE_ERR_TRACKS_CHANGED);
        return;
      }
      if (!s->lane[l].heard) continue;
      s->lane[l].pre = (float*)calloc((size_t)s->take * 2, sizeof(float));
      if (s->lane[l].pre == NULL) {
        le_render_fail(j, LE_ERR_CAPACITY);
        return;
      }
    }
  }
  j->stage_total = 0;
  for (int32_t i = 0; i < j->nsrc; ++i) {
    j->stage_total += (int64_t)j->src[i].take * j->src[i].lanes;
  }
  j->state = LE_RENDER_STAGING;
}

uint64_t le_render_stage_budget_ns = 2000000;

/* Progress, all phases on one scale: staging counts its chunks, the worker
 * its setup units and window slices (review M1 of Part 2: a long staging
 * must not read 0%). */
static int32_t le_render_permille(const le_render_job* j, double done_work) {
  const double staging = (double)j->stage_total / LE_RENDER_COPY_CHUNK_FRAMES;
  const double total = staging + (double)j->units +
                       (double)j->passes * (double)j->frames /
                           LE_RENDER_SLICE_FRAMES;
  int32_t pm = total > 0 ? (int32_t)(done_work * 1000.0 / total) : 0;
  if (pm > 999) pm = 999;
  if (pm < 0) pm = 0;
  return pm;
}

static void le_render_stage(le_engine* e, le_render_job* j) {
  /* Several chunks per heartbeat within a small time budget, so staging
   * speed does not hang on the poll interval; always at least one. */
  const uint64_t until = le_now_ns() + le_render_stage_budget_ns;
  while (j->stage_src < j->nsrc) {
    le_render_src* s = &j->src[j->stage_src];
    le_track* tr = &e->tracks[s->channel];
    /* A moved revision fails at once; it must not wait on a readable gate
     * that a cleared or recording track never opens again. */
    if (atomic_load_explicit(&tr->a_audio_rev, memory_order_acquire) !=
            s->audio_rev ||
        load_i32(&tr->lanes[0].a_live) != s->slot) {
      le_render_fail(j, LE_ERR_TRACKS_CHANGED);
      return;
    }
    const int32_t st = le_effective_state(tr);
    if (st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) {
      le_render_fail(j, LE_ERR_TRACKS_CHANGED);
      return;
    }
    if (!le_cache_source_ready(e, s->channel)) return; /* next tick */
    if (j->stage_lane >= s->lanes) {
      j->stage_src++;
      j->stage_lane = 0;
      j->stage_pos = 0;
      continue;
    }
    const int32_t l = j->stage_lane;
    const int32_t at = j->stage_pos;
    const int32_t held = le_slot_frames(e, s->channel, l, s->slot);
    /* An image at a rate of its own is converted as it is staged (SEG-288):
     * smaller chunks, so one keeps to the time budget. */
    int32_t n = LE_RENDER_COPY_CHUNK_FRAMES;
    if (le_own_at(e, s->channel, s->slot) != NULL) n /= LE_OWN_READ_COST;
    if (n > s->take - at) n = s->take - at;
    if (held > 0) {
      if (held < s->take) {
        le_render_fail(j, LE_ERR_TRACKS_CHANGED);
        return;
      }
      le_render_lane* rl = &s->lane[l];
      le_slot_read(e, s->channel, l, s->slot, LE_SLOT_CLEAN, at, n,
                   rl->dry + at, 1);
      if (le_heard_lane_plays(e, s->channel, l) != rl->heard) {
        le_render_fail(j, LE_ERR_TRACKS_CHANGED); /* its source switched */
        return;
      }
      if (rl->heard) {
        /* The heard image (#1713), at level like a print. */
        float* pairs = rl->pre + 2 * (size_t)at;
        le_slot_read(e, s->channel, l, s->slot, LE_SLOT_HEARD_L, at, n, pairs,
                     2);
        le_slot_read(e, s->channel, l, s->slot, LE_SLOT_HEARD_R, at, n,
                     pairs + 1, 2);
        for (int32_t f = 0; f < 2 * n; ++f) pairs[f] *= rl->vol;
      }
    } /* a lane with no buffer plays silence: the calloc'd zeros */
    j->stage_pos += n;
    j->staged += n;
    if (j->stage_pos >= s->take) {
      j->stage_lane++;
      j->stage_pos = 0;
    }
    atomic_store_explicit(
        &j->a_permille,
        le_render_permille(j, (double)j->staged / LE_RENDER_COPY_CHUNK_FRAMES),
        memory_order_relaxed);
    if (le_now_ns() >= until) return; /* the rest at the next heartbeat */
  }
  /* Completion: the content key must still be what was frozen. */
  atomic_thread_fence(memory_order_acquire);
  for (int32_t i = 0; i < j->nsrc; ++i) {
    if (atomic_load_explicit(&e->tracks[j->src[i].channel].a_audio_rev,
                             memory_order_acquire) != j->src[i].audio_rev) {
      le_render_fail(j, LE_ERR_TRACKS_CHANGED);
      return;
    }
  }
  j->state = LE_RENDER_RENDERING;
  atomic_store_explicit(&j->a_work, LE_RW_RUNNABLE, memory_order_release);
  atomic_store_explicit(&e->a_render_runnable, j, memory_order_seq_cst);
}

int64_t le_render_held_bytes(le_engine* engine) {
  return engine != NULL && engine->render_job != NULL
             ? engine->render_job->bytes
             : 0;
}

void le_render_tick(le_engine* engine) {
  if (engine == NULL) return;
  le_render_sweep_retired(engine);
  le_render_job* j = engine->render_job;
  if (j == NULL) return;
  if (j->state == LE_RENDER_FREEZING &&
      atomic_load_explicit(&engine->render_freeze.a_done,
                           memory_order_acquire) == j->id) {
    le_render_after_freeze(engine, j);
  }
  if (j->state == LE_RENDER_STAGING) le_render_stage(engine, j);
  if (j->state == LE_RENDER_RENDERING) {
    const int32_t w = atomic_load_explicit(&j->a_work, memory_order_acquire);
    if (w == LE_RW_DONE || w == LE_RW_FAILED) {
      atomic_store_explicit(&engine->a_render_runnable, NULL,
                            memory_order_seq_cst);
      if (w == LE_RW_DONE) {
        j->state = LE_RENDER_DONE;
      } else {
        le_render_fail(j, atomic_load_explicit(&j->a_result,
                                               memory_order_acquire));
      }
    }
  }
  if ((j->state == LE_RENDER_FAILED || j->state == LE_RENDER_DONE) &&
      j->bytes > 0 &&
      !atomic_load_explicit(&engine->a_render_worker_busy,
                            memory_order_seq_cst) &&
      atomic_load_explicit(&engine->a_render_runnable,
                           memory_order_seq_cst) == NULL) {
    /* A finished job keeps only what its result needs (review M1): a memory
     * job its output, a file job (already published) and a failed job
     * nothing. Freed once the worker is provably out of the job. Only a
     * kept output is detached from the sweep: a file job's slice buffer and
     * a failed job's output are freed with the rest. */
    float* keep = j->state == LE_RENDER_DONE &&
                          j->req.target == LE_RENDER_TARGET_MEMORY
                      ? j->out
                      : NULL;
    if (keep != NULL) j->out = NULL;
    le_render_free_buffers(j);
    j->out = keep;
    j->bytes = keep != NULL ? 2ll * j->frames * (int64_t)sizeof(float) : 0;
  }
}

int32_t le_engine_render_poll(le_engine* engine, uint32_t job, int32_t* state,
                              int32_t* permille, int32_t* result) {
  if (engine == NULL) return LE_ERR_INVALID;
  if (le_render_engine_ok(engine)) le_engine_drain_events(engine);
  le_render_job* j = engine->render_job;
  if (j == NULL || j->id != job) return LE_ERR_INVALID;
  if (engine->cache == NULL) le_render_tick(engine); /* no worker heartbeat */
  if (state != NULL) *state = j->state;
  if (permille != NULL) {
    *permille = j->state == LE_RENDER_DONE
                    ? 1000
                    : atomic_load_explicit(&j->a_permille,
                                           memory_order_relaxed);
  }
  if (result != NULL) *result = j->state == LE_RENDER_FAILED ? j->result : LE_OK;
  return LE_OK;
}

int32_t le_engine_render_copy(le_engine* engine, uint32_t job, float* out,
                              int32_t max_frames) {
  if (engine == NULL || out == NULL || max_frames < 0) return LE_ERR_INVALID;
  le_render_job* j = engine->render_job;
  if (j == NULL || j->id != job ||
      j->req.target != LE_RENDER_TARGET_MEMORY) {
    return LE_ERR_INVALID;
  }
  if (j->state != LE_RENDER_DONE || j->out == NULL) return LE_ERR_NOT_READY;
  const int32_t n = max_frames < j->frames ? max_frames : j->frames;
  memcpy(out, j->out, (size_t)n * 2 * sizeof(float));
  return n;
}

int32_t le_engine_render_cancel(le_engine* engine, uint32_t job) {
  if (engine == NULL) return LE_ERR_INVALID;
  le_render_job* j = engine->render_job;
  if (j == NULL || j->id != job) return LE_ERR_INVALID;
  le_render_retire(engine);
  return LE_OK;
}

void le_render_on_cache_shutdown(le_engine* engine) {
  le_render_job* j = engine->render_job;
  /* The worker is joined: nothing holds a job. */
  atomic_store_explicit(&engine->a_render_runnable, NULL, memory_order_seq_cst);
  le_render_free_job(engine->render_retired);
  engine->render_retired = NULL;
  if (j == NULL) return;
  if (j->state != LE_RENDER_DONE && j->state != LE_RENDER_FAILED) {
    le_render_fail(j, LE_ERR_DEVICE);
  }
  if (j->state == LE_RENDER_FAILED) le_render_free_buffers(j);
}

int32_t le_render_take(le_engine* engine, uint32_t job, const float** stereo,
                       int32_t* frames, uint64_t* i_ref, le_render_ref* ref) {
  le_render_job* j = engine->render_job;
  if (j == NULL || j->id != job || j->req.target != LE_RENDER_TARGET_MEMORY ||
      j->state != LE_RENDER_DONE || j->out == NULL) {
    return LE_ERR_NOT_READY;
  }
  for (int32_t i = 0; i < j->nsrc; ++i) {
    if (atomic_load_explicit(&engine->tracks[j->src[i].channel].a_audio_rev,
                             memory_order_acquire) != j->src[i].audio_rev) {
      return LE_ERR_TRACKS_CHANGED;
    }
  }
  *ref = (le_render_ref){0};
  for (int32_t i = 0; i < j->nsrc && ref->span == 0; ++i) {
    const le_render_src* s = &j->src[i];
    if (le_track_follows_published(engine, &engine->tracks[s->channel])) {
      *ref = (le_render_ref){s->channel, s->len, s->audio_rev};
    }
  }
  *stereo = j->out;
  *frames = j->frames;
  *i_ref = j->i_ref;
  return LE_OK;
}

void le_render_asked(const le_engine* engine, uint32_t* source_mask,
                     int32_t* tails) {
  const le_render_job* j = engine->render_job;
  *source_mask = j->req.source_mask;
  *tails = j->req.tails;
}

void le_render_destroy(le_engine* engine) {
  if (engine == NULL) return;
  le_render_free_job(engine->render_job);
  le_render_free_job(engine->render_retired);
  engine->render_job = NULL;
  engine->render_retired = NULL;
}

/* ---- the worker ---- */

/* A print stops at its next abort check when the job is cancelled or the
 * worker is being joined (review M2), so a configure or stop never waits
 * for a whole print. */
static int le_render_cancelled(void* arg) {
  const le_render_job* j = (const le_render_job*)arg;
  return atomic_load_explicit(&j->a_cancel, memory_order_acquire) ||
         le_cache_shutting_down(j->engine);
}

/* Reverses `n` frames of `ch` interleaved channels in place. */
static void le_render_reverse(float* x, int32_t n, int32_t ch) {
  for (int32_t a = 0, b = n - 1; a < b; ++a, --b) {
    for (int32_t c = 0; c < ch; ++c) {
      const float t = x[ch * a + c];
      x[ch * a + c] = x[ch * b + c];
      x[ch * b + c] = t;
    }
  }
}

static void le_render_worker_fail(le_render_job* j, int32_t result) {
  atomic_store_explicit(&j->a_result, result, memory_order_relaxed);
  atomic_store_explicit(&j->a_work, LE_RW_FAILED, memory_order_release);
}

/* Lays `ch` planar channels of [s]'s take out over the span it plays over, in
 * the order it is heard, as the live rig plays it: the cache worker's own
 * stretch render with Pitch Unchanged (le_cache_render_source), else the
 * head's read at the span's rate. Returns 0 on failure. */
static int le_render_lay_out(const le_render_job* j, const le_render_src* s,
                             const float* const* in, int32_t ch,
                             float* const* out) {
  if (s->out != s->take) {
    if (le_stretch_render_loop_planar(
            in, ch, s->take, s->len, j->sample_rate, 0.0f,
            8000.0f / (float)j->sample_rate, 1, LE_CACHE_SOURCE_SEED,
            j->sample_rate * LE_CACHE_SOURCE_FOLD_MS / 1000,
            out) != LE_STRETCH_OK) {
      return 0;
    }
    for (int32_t c = 0; s->reversed && c < ch; ++c) {
      le_render_reverse(out[c], s->len, 1);
    }
    return 1;
  }
  const le_read_head head = {s->reversed, 0.0,
                             le_head_rate(1, 1, s->take, s->len)};
  for (int32_t c = 0; c < ch; ++c) {
    for (int32_t f = 0; f < s->len; ++f) {
      out[c][f] = le_head_read(in[c], s->take, &head,
                               le_head_index(&head, f, s->take));
    }
  }
  return 1;
}

/* Lays one staged lane out over its source's span: a heard lane's image, or
 * the dry take. */
static int32_t le_render_lay_out_lane(const le_render_job* j,
                                      const le_render_src* s,
                                      le_render_lane* ln) {
  const size_t take = (size_t)s->take, len = (size_t)s->len;
  if (!ln->heard) {
    float* laid = (float*)malloc(len * sizeof(float));
    if (laid == NULL) return LE_ERR_INVALID;
    const float* const in[1] = {ln->dry};
    float* const out[1] = {laid};
    const int ok = le_render_lay_out(j, s, in, 1, out);
    free(ln->dry);
    ln->dry = laid;
    return ok ? LE_OK : LE_ERR_INVALID;
  }
  float* planes = (float*)malloc(2 * (take + len) * sizeof(float));
  float* laid = (float*)malloc(2 * len * sizeof(float));
  int ok = planes != NULL && laid != NULL;
  if (ok) {
    const float* const in[2] = {planes, planes + take};
    float* const out[2] = {planes + 2 * take, planes + 2 * take + len};
    for (size_t f = 0; f < take; ++f) {
      planes[f] = ln->pre[2 * f];
      planes[take + f] = ln->pre[2 * f + 1];
    }
    ok = le_render_lay_out(j, s, in, 2, out);
    for (size_t f = 0; ok && f < len; ++f) {
      laid[2 * f] = out[0][f];
      laid[2 * f + 1] = out[1][f];
    }
  }
  free(planes);
  free(ln->pre);
  ln->pre = laid;
  return ok ? LE_OK : LE_ERR_INVALID;
}

/* One setup unit: the next lane laid out, the next lane print, the next track
 * print, or the states. */
static void le_render_setup_unit(le_render_job* j) {
  if (j->unit == 0) {
    /* A reversed source's material laid out in the order it is heard (lap
     * phase 0 = its lap start): the live rig never prints a reversed track
     * and runs its chains forward over the backward read (review H1), so its
     * Pre steady state is a print over exactly this sequence. A source over
     * another span is laid out in that order by its own units below. */
    for (int32_t i = 0; i < j->nsrc; ++i) {
      le_render_src* s = &j->src[i];
      if (!s->reversed || s->take != s->len) continue;
      for (int32_t l = 0; l < s->lanes; ++l) {
        le_render_reverse(s->lane[l].dry, s->len, 1);
        /* A heard image is a recording too: read backward, as live. */
        if (s->lane[l].heard) le_render_reverse(s->lane[l].pre, s->len, 2);
      }
    }
    return;
  }
  int32_t k = 1;
  for (int32_t i = 0; i < j->nsrc; ++i) {
    le_render_src* s = &j->src[i];
    for (int32_t l = 0; s->take != s->len && l < s->lanes; ++l) {
      if (k++ != j->unit) continue;
      const int32_t rc = le_render_lay_out_lane(j, s, &s->lane[l]);
      if (rc != LE_OK) le_render_worker_fail(j, rc);
      return;
    }
    for (int32_t l = 0; l < s->lanes; ++l) {
      le_render_lane* ln = &s->lane[l];
      if (!ln->has_pre) continue;
      if (k++ != j->unit) continue;
      /* The lane's take: the cache's own print of its Pre entries over
       * dry x level, wrapped at the lane's length (plan 4.3). */
      ln->pre = (float*)malloc((size_t)s->len * 2 * sizeof(float));
      const int32_t rc =
          ln->pre == NULL
              ? LE_ERR_INVALID
              : le_fx_print(&ln->chain, ln->chain.pre, ln->dry, 0, ln->vol,
                            s->len, j->sample_rate, j->cap, ln->pre,
                            le_render_cancelled, j);
      if (rc != LE_OK) le_render_worker_fail(j, rc);
      return;
    }
    if (!s->track_printed) continue;
    if (k++ != j->unit) continue;
    /* The whole-track print over the parts' printed material at their
     * levels and pans (the cache's track job, without the live gates). */
    float* src = (float*)calloc((size_t)s->len * 2, sizeof(float));
    s->tpre = (float*)malloc((size_t)s->len * 2 * sizeof(float));
    int32_t rc = LE_ERR_INVALID;
    if (src != NULL && s->tpre != NULL) {
      for (int32_t l = 0; l < s->lanes; ++l) {
        const le_render_lane* ln = &s->lane[l];
        for (int32_t f = 0; f < s->len; ++f) {
          const float a = ln->pre ? ln->pre[2 * f] : ln->dry[f] * ln->vol;
          const float b = ln->pre ? ln->pre[2 * f + 1] : ln->dry[f] * ln->vol;
          src[2 * f] += a * ln->gl;
          src[2 * f + 1] += b * ln->gr;
        }
      }
      rc = le_fx_print(&s->track, s->track.pre, src, 1, 1.0f, s->len,
                       j->sample_rate, j->cap, s->tpre, le_render_cancelled,
                       j);
    }
    free(src);
    if (rc != LE_OK) le_render_worker_fail(j, rc);
    return;
  }
  /* The last unit: the window stages' states and the output. */
  for (int32_t i = 0; i < j->nsrc; ++i) {
    le_render_src* s = &j->src[i];
    for (int32_t l = 0; l < s->lanes && !s->track_printed; ++l) {
      le_render_lane* ln = &s->lane[l];
      if (!ln->has_post) continue;
      ln->fx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
      if (ln->fx == NULL ||
          le_fx_frozen_state_init(ln->fx, &ln->chain, ln->chain.pre,
                                  ln->chain.count, j->cap) != LE_OK) {
        le_render_worker_fail(j, LE_ERR_INVALID);
        return;
      }
      ln->fx->tempo = &j->tempo;
      le_render_seed_pumpers(ln->fx, &ln->chain, j->sample_rate);
    }
    if (s->track_has) {
      s->tfx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
      if (s->tfx == NULL ||
          le_fx_frozen_state_init(s->tfx, &s->track,
                                  s->track_printed ? s->track.pre : 0,
                                  s->track.count, j->cap) != LE_OK) {
        le_render_worker_fail(j, LE_ERR_INVALID);
        return;
      }
      s->tfx->tempo = &j->tempo;
      le_render_seed_pumpers(s->tfx, &s->track, j->sample_rate);
    }
  }
  if (j->mix_on) {
    j->mixfx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
    if (j->mixfx == NULL ||
        le_fx_frozen_state_init(j->mixfx, &j->mix, 0, j->mix.count, j->cap) !=
            LE_OK) {
      le_render_worker_fail(j, LE_ERR_INVALID);
      return;
    }
    j->mixfx->tempo = &j->tempo;
    le_render_seed_pumpers(j->mixfx, &j->mix, j->sample_rate);
  }
  const size_t out_frames = j->req.target == LE_RENDER_TARGET_MEMORY
                                ? (size_t)j->frames
                                : (size_t)LE_RENDER_SLICE_FRAMES;
  j->out = (float*)calloc(out_frames * 2, sizeof(float));
  if (j->out == NULL) {
    le_render_worker_fail(j, LE_ERR_CAPACITY);
    return;
  }
  if (j->req.target == LE_RENDER_TARGET_FILE) {
    j->wav_open = 1;
    if (!le_wav_open(&j->wav, j->part_path, j->sample_rate, 2, NULL, NULL, 0)) {
      le_render_worker_fail(j, LE_ERR_DEVICE);
    }
  }
}

/* Renders window frames [from, from + n) into out (interleaved stereo). */
static void le_render_window(le_render_job* j, int32_t from, int32_t n,
                             float* out) {
  const int32_t sr = j->sample_rate;
  const int32_t cap = j->cap;
  for (int32_t k = 0; k < n; ++k) {
    const int64_t f = (int64_t)from + k;
    /* The octavers' clock (#941): it runs on across a WRAP render's second
     * pass, so the kept pass continues the warm-up pass's hop instead of
     * finding the clock moved back and restarting. */
    const uint32_t clock = (uint32_t)((int64_t)j->pass * j->frames + f);
    if (j->loop_len > 0 && clock % (uint32_t)j->loop_len == 0) {
      j->tempo.anchor_clock = clock; /* a loop top: beat 0 again */
      j->tempo.anchor_beat = 0.0;
    }
    float ml = 0.0f;
    float mr = 0.0f;
    for (int32_t i = 0; i < j->nsrc; ++i) {
      le_render_src* s = &j->src[i];
      const le_read_head head = {s->reversed, (double)s->offset, 1.0};
      int32_t idx = (int32_t)le_head_index(&head, s->base0 + f, s->len);
      int sounding = 1;
      if (s->once) {
        /* One pass from its start, then silence (AB §3.11). A pass that
         * crosses the window end continues at the window start, from its
         * own lap phase; a window shorter than the span holds one pass from
         * its start, cut at the window end (review M3). */
        const int64_t p = s->len <= j->frames
                              ? le_render_mod(f - s->once_start, j->frames)
                              : f - s->once_start;
        sounding = p >= 0 && p < s->len;
        idx = sounding ? (s->reversed ? s->len - 1 - (int32_t)p : (int32_t)p)
                       : 0;
      }
      /* The material's own order: reversed sources were laid out in read
       * order by the setup units. */
      if (s->reversed) idx = s->len - 1 - idx;
      const float g = s->gain * s->fade;
      float tl = 0.0f;
      float tr = 0.0f;
      if (s->track_printed) {
        if (sounding) {
          tl = s->tpre[2 * idx];
          tr = s->tpre[2 * idx + 1];
        }
      } else {
        for (int32_t l = 0; l < s->lanes; ++l) {
          le_render_lane* ln = &s->lane[l];
          float a = 0.0f;
          float b = 0.0f;
          if (sounding) {
            if (ln->pre != NULL) {
              a = ln->pre[2 * idx];
              b = ln->pre[2 * idx + 1];
            } else {
              a = ln->dry[idx] * ln->vol;
              b = a;
            }
          }
          if (ln->fx != NULL) {
            ln->fx->clock = clock;
            fx_apply_chain(ln->fx, sr, cap, &a, &b, ln->chain.count,
                           ln->chain.type, ln->chain.params, ln->post_bits);
          }
          a *= ln->gl;
          b *= ln->gr;
          if (!s->track_has) {
            /* The live order: lane pan, then gain x Fade, per lane. */
            a *= g;
            b *= g;
          }
          tl += a;
          tr += b;
        }
      }
      if (s->track_has) {
        s->tfx->clock = clock;
        fx_apply_chain_with_gain(s->tfx, sr, cap, &tl, &tr, s->track.count,
                                 s->track.type, s->track.params, s->track_bits,
                                 s->track.pre, g);
      } else if (s->track_printed) {
        tl *= g;
        tr *= g;
      }
      ml += tl;
      mr += tr;
    }
    if (j->mixfx != NULL) {
      j->mixfx->clock = clock;
      fx_apply_chain(j->mixfx, sr, cap, &ml, &mr, j->mix.count, j->mix.type,
                     j->mix.params, j->mix_bits);
    }
    out[2 * k] = ml;
    out[2 * k + 1] = mr;
  }
}

static void le_render_progress(le_render_job* j) {
  const double done =
      (double)j->stage_total / LE_RENDER_COPY_CHUNK_FRAMES + (double)j->unit +
      ((double)j->pass * j->frames + j->pos) / LE_RENDER_SLICE_FRAMES;
  atomic_store_explicit(&j->a_permille, le_render_permille(j, done),
                        memory_order_relaxed);
}

static void le_render_unit(le_render_job* j) {
  if (atomic_load_explicit(&j->a_cancel, memory_order_acquire)) {
    le_render_worker_fail(j, LE_ERR_INVALID);
    return;
  }
  if (j->unit < j->units) {
    le_render_setup_unit(j);
    if (atomic_load_explicit(&j->a_work, memory_order_relaxed) ==
        LE_RW_RUNNABLE) {
      j->unit++;
      le_render_progress(j);
    }
    return;
  }
  int32_t n = j->frames - j->pos;
  if (n > LE_RENDER_SLICE_FRAMES) n = LE_RENDER_SLICE_FRAMES;
  const int last = j->pass == j->passes - 1;
  float* dst = j->req.target == LE_RENDER_TARGET_MEMORY
                   ? j->out + 2 * (size_t)j->pos
                   : j->out;
  le_render_window(j, j->pos, n, dst);
  if (last && j->req.target == LE_RENDER_TARGET_FILE &&
      !le_wav_append(&j->wav, j->out, (uint64_t)n)) {
    le_render_worker_fail(j, LE_ERR_DEVICE);
    return;
  }
  j->pos += n;
  if (j->pos >= j->frames) {
    j->pos = 0;
    j->pass++;
  }
  le_render_progress(j);
  if (j->pass < j->passes) return;
  if (j->req.target == LE_RENDER_TARGET_FILE) {
    j->wav_open = 0;
    const int sealed = le_wav_seal(&j->wav, 1);
    /* The seal and the publish each wait for the disk, so a cancel can land
     * during either: it leaves no file, as one mid-render does. */
    const int kept =
        sealed && !atomic_load_explicit(&j->a_cancel, memory_order_acquire);
    if (!kept || !le_wav_publish(j->part_path, j->path)) {
      remove(j->part_path);
      le_render_worker_fail(j, LE_ERR_DEVICE);
      return;
    }
    if (atomic_load_explicit(&j->a_cancel, memory_order_acquire)) {
      remove(j->path);
      le_render_worker_fail(j, LE_ERR_INVALID);
      return;
    }
  }
  atomic_store_explicit(&j->a_work, LE_RW_DONE, memory_order_release);
}

int le_render_worker_choice(int audible_print, int recipe, int* yields) {
  if (!recipe) return 0;
  if (!audible_print || *yields >= LE_RENDER_MAX_YIELDS) {
    *yields = 0;
    return 1;
  }
  ++*yields;
  return 0;
}

int le_render_worker_ready(le_engine* engine) {
  atomic_store_explicit(&engine->a_render_worker_busy, 1, memory_order_seq_cst);
  le_render_job* j =
      atomic_load_explicit(&engine->a_render_runnable, memory_order_seq_cst);
  const int ready =
      j != NULL &&
      atomic_load_explicit(&j->a_work, memory_order_acquire) == LE_RW_RUNNABLE;
  atomic_store_explicit(&engine->a_render_worker_busy, 0, memory_order_seq_cst);
  return ready;
}

void le_render_worker_step(le_engine* engine) {
  atomic_store_explicit(&engine->a_render_worker_busy, 1, memory_order_seq_cst);
  le_render_job* j =
      atomic_load_explicit(&engine->a_render_runnable, memory_order_seq_cst);
  if (j != NULL &&
      atomic_load_explicit(&j->a_work, memory_order_acquire) == LE_RW_RUNNABLE) {
    le_render_unit(j);
  }
  atomic_store_explicit(&engine->a_render_worker_busy, 0, memory_order_seq_cst);
}
