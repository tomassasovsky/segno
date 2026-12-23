#include "fx_slot.h"

#include <stdatomic.h>

#include <stdlib.h>
#include <string.h>

#include "engine_fx.h"

struct segno_fx_slot {
  le_fx_state* fx;
  int32_t at; /* the chain slot the kind runs on; those before it are empty */
  le_fx_tempo tempo;
  int32_t sr;
  int32_t types[LE_FX_MAX];
  float params[LE_FX_MAX][LE_FX_PARAMS];
  int32_t enabled[LE_FX_MAX];
};

void segno_fx_slot_set_channels(segno_fx_slot* s, int32_t input, int32_t output,
                                float placement, float level) {
  le_fx_chan* c = &s->fx->chan[s->at];
  c->in_mode = input >= LE_FX_CHAN_IN_STEREO && input <= LE_FX_CHAN_IN_MONO
                   ? input
                   : LE_FX_CHAN_IN_STEREO;
  c->out_mode =
      output == LE_FX_CHAN_OUT_MONO ? LE_FX_CHAN_OUT_MONO : LE_FX_CHAN_OUT_STEREO;
  /* NaN reads as centre, the engine's setters' rule (le_pr_seed_channels). */
  if (!(placement >= -1.0f)) placement = placement < -1.0f ? -1.0f : 0.0f;
  if (placement > 1.0f) placement = 1.0f;
  le_pan_gains(placement, &c->gl, &c->gr);
  if (!(level >= 0.0f)) level = 0.0f;
  if (level > LE_FX_LEVEL_MAX) level = LE_FX_LEVEL_MAX;
  c->level = level;
  c->rack = 0;
  s->fx->chan_any = c->in_mode != LE_FX_CHAN_IN_STEREO ||
                    c->out_mode != LE_FX_CHAN_OUT_STEREO || c->gl != 1.0f ||
                    c->gr != 1.0f || c->level != 1.0f;
}

/* le_pr_arm_slot: the slot's buffers, its reset, and a Pumper or an
 * octaver settled at its settings. */
static int arm_slot(segno_fx_slot* s) {
  const int at = s->at;
  const int32_t type = s->types[at];
  if (le_fx_prepare(s->fx, at, type, s->sr) != LE_OK) return 0;
  le_fx_entry_reset(s->fx, at, type);
  if (type == LE_FX_PUMPER) {
    le_fx_pumper_seed_settled(s->fx, at, s->params[at], s->sr);
  }
  if (le_fx_type_hops(type)) {
    le_fx_octaver_seed_settled(s->fx, at, s->params[at]);
  }
  /* engaged at arm: its steady state, as le_pr_wet_open gives it (an Amp's
   * bias where its glide from power-on stalls). The plugin runs on the
   * host's audio thread (steady_rt), so that value is the one
   * segno_fx_slot_new worked out on the control thread; arm_slot only marks
   * the slot, and a re-arm at play start copies it. */
  if (s->enabled[at]) s->fx->steady |= (uint64_t)1 << at;
  return 1;
}

segno_fx_slot* segno_fx_slot_new(const segno_fx_slot_config* c) {
  if (segno_fx_width(c->type) <= 0 || c->slot < 0 || c->slot >= LE_FX_MAX) {
    return NULL;
  }
  segno_fx_slot* s = (segno_fx_slot*)calloc(1, sizeof(segno_fx_slot));
  if (s == NULL) return NULL;
  s->fx = (le_fx_state*)calloc(1, sizeof(le_fx_state));
  if (s->fx == NULL) {
    free(s);
    return NULL;
  }
  s->sr = c->sr > 0 ? c->sr : 48000;
  s->at = c->slot;
  /* le_pr_wet_open's order: the owner's seed and number, the clock and the tempo, the
   * enable ramps, the channel handling, then the slot. */
  s->fx->hop_seed = c->hop_seed;
  s->fx->owner_id = c->owner_id;
  s->fx->clock = c->clock;
  s->fx->clocked = 1;
  segno_fx_slot_set_tempo(s, c->clock, c->beat, c->qpf, c->num, c->den);
  s->fx->tempo = &s->tempo;
  for (int i = 0; i < LE_FX_MAX; ++i) {
    s->types[i] = LE_FX_NONE;
    s->enabled[i] = 1;
  }
  s->types[s->at] = c->type;
  s->enabled[s->at] = c->enabled != 0;
  le_fx_defaults(c->type, s->params[s->at]);
  const int32_t width = segno_fx_width(c->type);
  for (int32_t p = 0; p < c->count && p < width; ++p) {
    s->params[s->at][p] = c->params[p];
  }
  for (int i = 0; i < LE_FX_MAX; ++i) le_fx_enable_seed_at(s->fx, i, s->enabled[i]);
  segno_fx_slot_set_channels(s, c->input, c->output, c->placement, c->level);
  /* Here, on the host's control thread (setActive), the steady start the
   * slot's first block copies: never worked out on the audio thread. Should
   * the settings move before a re-arm, the effect starts from power-on. */
  s->fx->steady_rt = 1;
  le_fx_steady_prepare(s->fx, s->at, s->types[s->at], s->params[s->at], s->sr);
  if (!arm_slot(s)) {
    segno_fx_slot_free(s);
    return NULL;
  }
  return s;
}

void segno_fx_slot_free(segno_fx_slot* s) {
  if (s == NULL) return;
  le_fx_state_free_buffers(s->fx);
  free(s->fx);
  free(s);
}

void segno_fx_slot_frame(segno_fx_slot* s, uint32_t clock, float* l, float* r) {
  s->fx->clock = clock;
  fx_apply_chain(s->fx, s->sr, s->sr, l, r, s->at + 1, s->types,
                 (const float(*)[LE_FX_PARAMS])s->params, s->enabled);
}

void segno_fx_slot_set_param(segno_fx_slot* s, int32_t param, float value) {
  if (param >= 0 && param < segno_fx_width(s->types[s->at])) {
    s->params[s->at][param] = value;
  }
}

void segno_fx_slot_set_enabled(segno_fx_slot* s, int32_t enabled) {
  s->enabled[s->at] = enabled != 0;
}

void segno_fx_slot_set_tempo(segno_fx_slot* s, uint32_t clock, double beat,
                             float qpf, int32_t num, int32_t den) {
  s->tempo.anchor_clock = clock;
  s->tempo.anchor_beat = beat;
  s->tempo.qpf = qpf;
  s->tempo.num = num > 0 ? num : 4;
  s->tempo.den = den > 0 ? den : 4;
}

double segno_fx_slot_beat_at(const segno_fx_slot* s, uint32_t clock) {
  return s->tempo.anchor_beat +
         (double)(uint32_t)(clock - s->tempo.anchor_clock) * (double)s->tempo.qpf;
}

void segno_fx_slot_reseed(segno_fx_slot* s, int32_t hop_seed, int32_t owner_id) {
  s->fx->hop_seed = hop_seed;
  s->fx->owner_id = owner_id;
  le_fx_entry_clear_rings(s->fx, s->at, s->sr, s->types[s->at]);
  arm_slot(s);
}

void segno_fx_slot_rearm(segno_fx_slot* s, uint32_t clock) {
  s->fx->clock = clock;
  le_fx_entry_clear_rings(s->fx, s->at, s->sr, s->types[s->at]);
  arm_slot(s);
  le_fx_enable_seed_at(s->fx, s->at, s->enabled[s->at]);
  s->fx->enable_clear_cooldown = 0;
}

int32_t segno_fx_slot_latency(const segno_fx_slot* s) {
  return le_fx_added_latency(s->fx, s->at, s->types[s->at], s->sr,
                             s->params[s->at]);
}

int32_t segno_fx_width(int32_t type) {
  return le_fx_settable_type(type) ? le_fx_param_width(type) : 0;
}

void segno_fx_defaults(int32_t type, float* out) { le_fx_defaults(type, out); }

int32_t segno_fx_drains(int32_t type) {
  return le_fx_type_drains(type) || type == LE_FX_MODE_DELAY;
}

int32_t segno_fx_lane_hop_seed(int32_t track, int32_t lane) {
  return le_fx_lane_hop_seed(track, lane);
}

int32_t segno_fx_lane_owner_id(int32_t track, int32_t lane) {
  return le_fx_lane_owner_id(track, lane);
}

int32_t segno_fx_latency(int32_t type, int32_t sr) {
  const segno_fx_slot_config c = {.type = type, .sr = sr, .level = 1.0f, .enabled = 1};
  segno_fx_slot* s = segno_fx_slot_new(&c);
  if (s == NULL) return 0;
  int32_t latency = segno_fx_slot_latency(s);
  if (type == LE_FX_SMART_TUNE) {
    /* Its Audio Type (row 5, five positions) sets the delay. */
    for (int k = 0; k < 5; ++k) {
      s->params[s->at][5] = (float)k / 4.0f;
      const int32_t l = segno_fx_slot_latency(s);
      if (l > latency) latency = l;
    }
  }
  segno_fx_slot_free(s);
  return latency;
}

int32_t segno_fx_largest_latency(int32_t type) {
  /* -1 until worked out; a race works it out twice to the same value. */
  static _Atomic int32_t known[LE_FX_WIDTHS];
  static _Atomic int ready;
  if (!atomic_load(&ready)) {
    for (int t = 0; t < LE_FX_WIDTHS; ++t) atomic_store(&known[t], -1);
    atomic_store(&ready, 1);
  }
  if (type <= LE_FX_NONE || type >= LE_FX_WIDTHS) return 0;
  int32_t latency = atomic_load(&known[type]);
  if (latency < 0) {
    latency = 0;
    static const int32_t rates[] = {44100, 48000, 88200, 96000};
    for (size_t i = 0; i < sizeof(rates) / sizeof(rates[0]); ++i) {
      const int32_t l = segno_fx_latency(type, rates[i]);
      if (l > latency) latency = l;
    }
    atomic_store(&known[type], latency);
  }
  return latency;
}

uint64_t segno_fx_flush_denormals(void) {
  uint64_t mode = 0;
#if defined(__x86_64__) || defined(_M_X64) || defined(__i386__) || \
    defined(_M_IX86)
  mode = _mm_getcsr();
#elif defined(__aarch64__)
  __asm__ __volatile__("mrs %0, fpcr" : "=r"(mode));
#endif
  le_flush_denormals();
  return mode;
}

void segno_fx_restore_fp_mode(uint64_t mode) {
#if defined(__x86_64__) || defined(_M_X64) || defined(__i386__) || \
    defined(_M_IX86)
  _mm_setcsr((unsigned int)mode);
#elif defined(__aarch64__)
  __asm__ __volatile__("msr fpcr, %0" : : "r"(mode));
#else
  (void)mode;
#endif
}
