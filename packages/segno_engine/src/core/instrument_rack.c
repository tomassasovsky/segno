/*
 * instrument_rack.c — a rack of instruments side by side (instrument_rack.h).
 *
 * A set is a flat list of chains in which each names the chain it is inside,
 * so everything that goes to every instrument (a pedal, the voice budget)
 * loops over the list, and only a note and the sound follow the nesting.
 *
 * The chains of the rack itself can play at the same time, each on any thread
 * (play_apart). A chain that plays touches only what is its own: what it holds
 * and its effects, and the rest of the rack only to read it. The thread that
 * renders does the rest before and after: notes, returns, and the sum.
 */
#include "instrument_rack.h"

#include <math.h>
#include <string.h>

#include "instrument_fx.h"
#include "instrument_note_fx.h"
#include "rt_alloc.h"
#include "sampler_voice.h"
#include "synth_voice.h" /* LE_SYNTH_SLIDE */
#include "wavetable_voice.h"

/* The most frames a chain renders at once. */
#define RACK_CHUNK LE_FX_STRIP_FRAMES
/* A chain sleeps, costing nothing until its next note, once what it plays
 * has stayed under this... */
#define RACK_QUIET 1e-6f
/* ...for this long, seconds, or for as long as its effects keep sound. Its
 * effects themselves stop then too, unless they need longer: its instrument
 * goes on, whose waves may run between notes. */
#define RACK_QUIET_PLAIN 0.1f
/* A return's input holds this many frames, in a ring: the chunk it plays, and
 * after that what a return that runs later plays into it, heard RACK_CHUNK
 * frames late whatever the chunks' lengths. */
#define RACK_BUS (2 * RACK_CHUNK)
/* This one and every worker there can be. */
#define RACK_THREADS (1 + LE_FX_WORKERS_MAX)
/* More notes than a chain can start in a chunk. */
#define RACK_STARTS 65536
/* The most chains that play as jobs at once: those of a rack and, for the 5 ms
 * after a knob, of the sets that leave. What is above stays on the thread that
 * renders. */
#define RACK_JOBS (2 * LE_INST_CHAINS_MAX)
/* How fast what the workers came late is forgotten: to a third in this many
 * seconds. */
#define RACK_LATE_FOR 0.5f

/* The chains of one rack. */
typedef struct rack_row {
  int32_t first;    /* its first chain, or -1 */
  int32_t playing;  /* the first return to run: those that play into another
                     * go before it */
  int32_t returns;
  int32_t ret[LE_INST_SENDS_MAX]; /* its returns as they were added */
} rack_row;

typedef struct rack_chain {
  le_inst_chain is;
  const le_inst_device* dv; /* NULL for a rack or a return */
  void* d;
  le_note_fx* notes; /* its note effects; NULL: none */
  float rest[LE_SYNTH_SLIDE + 1]; /* what each expression rests at, by kind */
  le_fx_strip* strip; /* its effects, then its volume and pan; NULL: none */
  int32_t next;       /* the next chain or return of the same rack, or -1 */
  rack_row row;       /* what a rack holds */
  float* bus;         /* a return's input: RACK_BUS frames, left then right */
  /* The frames its effects play behind, those it is late by where it comes
   * out, and those it waits so that all that meets there meets in time:
   * where the rack's chains add up, and at each return. */
  int32_t latency;
  int32_t wait, send_wait[LE_INST_SENDS_MAX];
  float* line; /* what it played last, `line_frames` left then right; NULL:
                * it waits nowhere */
  int32_t line_frames;
  /* audio thread */
  int32_t line_at;   /* where it writes next */
  int32_t bus_at;    /* a return: where in `bus` the chunk starts */
  int32_t ran;       /* a return: whether its turn in the chunk is over */
  int32_t struck;    /* a pad: whether it has played a note, `origin` */
  uint32_t origin;
  int32_t awake;
  int32_t quiet;     /* frames it has been quiet for */
  int32_t quiet_max; /* frames of quiet it sleeps after */
  int32_t rest_from; /* and those its effects may stop after */
  int32_t rested;    /* frames they have stopped for */
  /* What it plays: its instrument, effects and note effects with their values
   * and sounds, and in a rack those of its chains. Chains with the same take the
   * same time. */
  uint64_t key;
  /* A chain that can play apart from the others, one of the rack itself: */
  float* out;        /* what it played, RACK_CHUNK frames left then right */
  int32_t starts;    /* whether it, or what it holds, plays notes of itself as
                      * it renders: then the thread that renders plays them */
  int32_t played;    /* whether `out` holds this chunk */
  int32_t busy;      /* what render_held returned for it */
  uint64_t clock;    /* counts the notes it starts while it plays apart */
  uint64_t first;    /* where that count began */
  le_voice_timer timer;
  uint64_t ns;       /* what it took last, when timed */
  int32_t fresh;     /* whether a note started on it since then */
  le_cost voice;     /* one voice of it, and its effects while they run, ns a */
  le_cost effects;   /* frame: measured only where it plays apart */
  int32_t voices[LE_RACK_VOICES]; /* by the bit of LE_RACK_KEPT.. */
} rack_chain;

static const rack_row kNoRow = {.first = -1, .playing = -1};

struct le_rack_set {
  le_rack_set* next; /* on the lists of those leaving and to free */
  int32_t fade;      /* frames a set that leaves fades out over */
  int32_t left;      /* of them, those left */
  int32_t count;
  rack_row row; /* of the rack itself */
  rack_chain c[LE_INST_CHAINS_MAX];
};

/* ---- the setting thread ---- */

static void free_set(le_rack_set* s) {
  if (s == NULL) return;
  for (int32_t i = 0; i < s->count; ++i) {
    rack_chain* c = &s->c[i];
    if (c->d != NULL && c->dv->id == LE_INST_DEVICE_SAMPLER) {
      le_sampler_free_samples((le_sampler*)c->d);
    }
    if (c->d != NULL) le_pad_samples_free(le_inst_device_pads(c->dv->id, c->d));
    le_rt_free(c->d);
    le_rt_free(c->bus);
    le_rt_free(c->line);
    le_rt_free(c->out);
    le_fx_strip_free(c->strip);
    le_note_fx_free(c->notes);
  }
  le_rt_free(s);
}

/* The set that plays, then those that leave. */
static le_rack_set* first_set(const le_rack* r) { return r->live != NULL ? r->live : r->leaving; }
static le_rack_set* next_set(const le_rack* r, const le_rack_set* s) {
  return s == r->live ? r->leaving : s->next;
}

static void free_sets(le_rack_set* s) {
  while (s != NULL) {
    le_rack_set* next = s->next;
    free_set(s);
    s = next;
  }
}

void le_rack_collect(le_rack* r) {
  if (r == NULL) return;
  free_sets(atomic_exchange_explicit(&r->retired, NULL, memory_order_acquire));
}

int32_t le_rack_begin(le_rack* r) {
  if (r == NULL || r->sample_rate <= 0) return LE_ERR_INVALID;
  le_rack_collect(r);
  free_set(r->building);
  r->building = (le_rack_set*)le_rt_alloc_prefaulted(sizeof(le_rack_set));
  if (r->building == NULL) return LE_ERR_CAPACITY;
  r->building->fade = (int32_t)(0.005f * (float)r->sample_rate);
  r->building->row = kNoRow;
  return LE_OK;
}

static int range_ok(const le_inst_range* z) {
  return z->lo >= 0 && z->hi <= 127 && z->lo <= z->fade_lo && z->fade_lo <= z->fade_hi &&
         z->fade_hi <= z->hi;
}

static int chain_ok(const le_rack_set* s, const le_inst_chain* c) {
  if (c->rack < -1 || c->rack >= s->count) return 0;
  if (c->rack >= 0 && s->c[c->rack].is.device != LE_INST_DEVICE_RACK) return 0;
  const rack_row* row = c->rack >= 0 ? &s->c[c->rack].row : &s->row;
  if (c->out < -1 || c->out >= LE_INST_SENDS_MAX) return 0;
  for (int32_t i = 0; i < LE_INST_SENDS_MAX; ++i) {
    if (!(c->send[i] >= 0.0f && c->send[i] <= 4.0f)) return 0;
  }
  if (c->is_return) {
    const int32_t self = row->returns;
    return c->device == LE_INST_DEVICE_NONE && self < LE_INST_SENDS_MAX && c->out != self &&
           c->send[self] == 0.0f;
  }
  if (c->device != LE_INST_DEVICE_RACK && le_inst_device_find(c->device) == NULL) return 0;
  if (!range_ok(&c->key) || !range_ok(&c->velocity)) return 0;
  if (c->pad_note < -1 || c->pad_note > 127 || c->play_note < 0 || c->play_note > 127) return 0;
  return c->choke >= 0 && c->choke <= LE_INST_CHOKE_GROUPS;
}

/* What an expression of chain `c` rests at. */
static float rest_of(const le_rack_set* s, const le_inst_chain* c, int32_t kind, float own) {
  if (own >= 0.0f) return fminf(own, 1.0f);
  return c->rack >= 0 ? s->c[c->rack].rest[kind] : 0.0f;
}

/* Puts chain `at` last on the list `head` starts. */
static void append(le_rack_set* s, int32_t* head, int32_t at) {
  while (*head >= 0) head = &s->c[*head].next;
  *head = at;
}

/* FNV-1a. */
static uint64_t mix(uint64_t key, const void* data, size_t bytes) {
  for (size_t i = 0; i < bytes; ++i) key = (key ^ ((const uint8_t*)data)[i]) * 0x100000001b3ull;
  return key;
}

int32_t le_rack_add_chain(le_rack* r, const le_inst_chain* chain, const float* values) {
  if (r == NULL || r->building == NULL || chain == NULL) return LE_ERR_INVALID;
  le_rack_set* s = r->building;
  if (s->count >= LE_INST_CHAINS_MAX || !chain_ok(s, chain)) return LE_ERR_INVALID;
  rack_chain c = {.is = *chain, .next = -1, .row = kNoRow};
  le_inst_chain is = *chain;
  is.rack = is.out = 0; /* places, which others move */
  c.key = mix(0xcbf29ce484222325ull, &is, sizeof(is));
  c.quiet_max = c.rest_from = (int32_t)(RACK_QUIET_PLAIN * (float)r->sample_rate);
  c.rest[LE_SYNTH_MOD] = rest_of(s, chain, LE_SYNTH_MOD, chain->modulation);
  c.rest[LE_SYNTH_PRESSURE] = rest_of(s, chain, LE_SYNTH_PRESSURE, chain->pressure);
  c.rest[LE_SYNTH_SLIDE] = rest_of(s, chain, LE_SYNTH_SLIDE, chain->slide);
  if (chain->is_return) {
    c.bus = (float*)le_rt_alloc_prefaulted(2 * RACK_BUS * sizeof(float));
    if (c.bus == NULL) return LE_ERR_CAPACITY;
  } else if (chain->device != LE_INST_DEVICE_RACK) {
    c.dv = le_inst_device_find(chain->device);
    float v[LE_INST_DEVICE_MAX_PARAMS];
    for (int32_t p = 0; p < c.dv->params; ++p) {
      if (values != NULL && values[p] != values[p]) return LE_ERR_INVALID;
      v[p] = values != NULL ? c.dv->clamp(p, values[p]) : c.dv->def(p);
    }
    c.d = le_rt_alloc(c.dv->size);
    if (c.d == NULL) return LE_ERR_CAPACITY;
    le_rt_prefault(c.d, le_inst_device_prefault(c.dv));
    c.dv->init(c.d, r->sample_rate);
    if (r->clock != NULL) c.dv->share_clock(c.d, r->clock);
    if (c.dv->prepare_values != NULL) c.dv->prepare_values(c.d, v);
    c.dv->set_values(c.d, v);
    c.key = mix(c.key, v, sizeof(v[0]) * (size_t)c.dv->params);
  }
  const int32_t at = s->count++;
  s->c[at] = c;
  rack_row* row = chain->rack >= 0 ? &s->c[chain->rack].row : &s->row;
  if (chain->is_return) row->ret[row->returns++] = at;
  else append(s, &row->first, at);
  return at;
}

static rack_chain* building_chain(le_rack* r, int32_t chain) {
  if (r == NULL || r->building == NULL || chain < 0 || chain >= r->building->count) return NULL;
  return &r->building->c[chain];
}

void le_rack_plays(le_rack* r, int32_t chain, const void* data, size_t bytes) {
  rack_chain* c = building_chain(r, chain);
  if (c != NULL && data != NULL) c->key = mix(c->key, data, bytes);
}

int32_t le_rack_set_effects(le_rack* r, int32_t chain, const int32_t* effects, int32_t count,
                            const float* values, const le_inst_fx_sound* sounds) {
  rack_chain* c = building_chain(r, chain);
  if (c == NULL) return LE_ERR_INVALID;
  le_fx_strip* strip = NULL;
  const int32_t result = le_fx_strip_new(r->sample_rate, effects, count, values, sounds, &strip);
  if (result != LE_OK) return result;
  le_fx_strip_free(c->strip);
  c->strip = strip;
  size_t params = 0;
  for (int32_t i = 0; i < count; ++i) {
    params += (size_t)le_inst_fx_find(effects[i])->params;
    if (sounds != NULL) le_rack_plays(r, chain, &sounds[i].frames, 3 * sizeof(int32_t));
  }
  le_rack_plays(r, chain, effects, sizeof(*effects) * (size_t)count);
  le_rack_plays(r, chain, values, sizeof(*values) * params);
  c->latency = le_fx_strip_latency(strip);
  const int32_t keeps = le_fx_strip_keeps(strip);
  c->quiet_max = keeps > c->rest_from ? keeps : c->rest_from;
  return LE_OK;
}

int32_t le_rack_set_note_effects(le_rack* r, int32_t chain, const int32_t* effects,
                                 int32_t count, const float* values) {
  rack_chain* c = building_chain(r, chain);
  if (c == NULL || c->is.is_return) return LE_ERR_INVALID;
  le_note_fx* notes = NULL;
  const int32_t result = le_note_fx_new(effects, count, values, &notes);
  if (result != LE_OK) return result;
  le_note_fx_free(c->notes);
  c->notes = notes;
  size_t params = 0;
  for (int32_t i = 0; i < count; ++i) params += (size_t)le_note_fx_params(effects[i]);
  le_rack_plays(r, chain, effects, sizeof(*effects) * (size_t)count);
  le_rack_plays(r, chain, values, sizeof(*values) * params);
  return LE_OK;
}

void* le_rack_chain_device(le_rack* r, int32_t chain, int32_t device) {
  rack_chain* c = building_chain(r, chain);
  return c != NULL && c->dv != NULL && c->dv->id == device ? c->d : NULL;
}

/* Whether return `from` of a row plays into its return `k`. */
static int feeds(const le_rack_set* s, const rack_row* row, int32_t from, int32_t k) {
  const le_inst_chain* c = &s->c[row->ret[from]].is;
  return from != k && (c->out == k || c->send[k] > 0.0f);
}

/* Puts a row's returns in the order they run in. Of two that play into each
 * other one goes first, and hears the other RACK_CHUNK frames late. */
static void order_returns(le_rack_set* s, rack_row* row) {
  int32_t done[LE_INST_SENDS_MAX] = {0};
  for (int32_t n = 0; n < row->returns; ++n) {
    int32_t pick = -1;
    for (int32_t k = 0; k < row->returns && pick < 0; ++k) {
      int waits = done[k];
      for (int32_t j = 0; j < row->returns; ++j) waits |= !done[j] && feeds(s, row, j, k);
      if (!waits) pick = k;
    }
    for (int32_t k = 0; k < row->returns && pick < 0; ++k) {
      if (!done[k]) pick = k;
    }
    done[pick] = 1;
    append(s, &row->playing, row->ret[pick]);
  }
}

/* Whether `c` plays into return `k`, or with -1 where the rack adds up. */
static int plays_into(const rack_chain* c, int32_t k) {
  return k < 0 ? c->is.out < 0 : c->is.out == k || c->is.send[k] > 0.0f;
}

/* Counts `c` among what meets at `k`. Returns whether it is. */
static int meet(const rack_chain* c, int32_t k, int32_t* latest) {
  if (!plays_into(c, k)) return 0;
  if (c->latency > *latest) *latest = c->latency;
  return 1;
}

/* Works out what the chains of a row wait for each other, and returns how
 * late the row comes out. */
static int32_t line_up(le_rack_set* s, const rack_row* row) {
  for (int32_t i = row->first; i >= 0; i = s->c[i].next) {
    s->c[i].latency += line_up(s, &s->c[i].row);
  }
  int32_t in[LE_INST_SENDS_MAX] = {0};
  /* the returns that something plays into: nothing waits for a silent one */
  int32_t fed[LE_INST_SENDS_MAX] = {0};
  for (int32_t at = row->playing; at >= 0; at = s->c[at].next) {
    int32_t k = 0;
    while (row->ret[k] != at) ++k;
    for (int32_t i = row->first; i >= 0; i = s->c[i].next) fed[k] |= meet(&s->c[i], k, &in[k]);
    /* one that runs after it is heard late as it is */
    for (int32_t j = 0; j < row->returns; ++j) {
      if (fed[j]) fed[k] |= meet(&s->c[row->ret[j]], k, &in[k]);
    }
    s->c[at].latency += in[k];
  }
  int32_t out = 0;
  for (int32_t i = row->first; i >= 0; i = s->c[i].next) (void)meet(&s->c[i], -1, &out);
  for (int32_t k = 0; k < row->returns; ++k) {
    if (fed[k]) (void)meet(&s->c[row->ret[k]], -1, &out);
  }
  for (int32_t n = 0; n < 2; ++n) {
    for (int32_t i = n == 0 ? row->first : row->playing; i >= 0; i = s->c[i].next) {
      rack_chain* c = &s->c[i];
      c->wait = c->is.out < 0 && out > c->latency ? out - c->latency : 0;
      for (int32_t k = 0; k < row->returns; ++k) {
        const int32_t w = in[k] - c->latency;
        c->send_wait[k] = plays_into(c, k) && w > 0 ? w : 0;
      }
    }
  }
  return out;
}

/* Gives each chain that waits the line it waits in. */
static int32_t make_lines(le_rack_set* s) {
  for (int32_t i = 0; i < s->count; ++i) {
    rack_chain* c = &s->c[i];
    int32_t longest = c->wait;
    for (int32_t k = 0; k < LE_INST_SENDS_MAX; ++k) {
      if (c->send_wait[k] > longest) longest = c->send_wait[k];
    }
    if (longest == 0) continue;
    c->line_frames = longest + RACK_CHUNK;
    c->line = (float*)le_rt_alloc_prefaulted(2 * (size_t)c->line_frames * sizeof(float));
    if (c->line == NULL) return LE_ERR_CAPACITY;
    /* it sleeps once what waits has been heard too */
    if (c->quiet_max < c->line_frames) c->quiet_max = c->line_frames;
  }
  return LE_OK;
}

/* The chain of the rack itself that `at` is in, or is. */
static int32_t top_of(const le_rack_set* s, int32_t at) {
  while (s->c[at].is.rack >= 0) at = s->c[at].is.rack;
  return at;
}

/* Readies the rack's own chains to play apart. */
static int32_t make_outs(le_rack_set* s) {
  for (int32_t i = s->count - 1; i >= 0; --i) { /* what a rack holds comes after it */
    rack_chain* c = &s->c[i];
    if (c->notes != NULL && le_note_fx_keeps_time(c->notes)) s->c[top_of(s, i)].starts = 1;
    if (c->is.rack >= 0) s->c[c->is.rack].key = mix(s->c[c->is.rack].key, &c->key, sizeof(c->key));
  }
  for (int32_t i = s->row.first; i >= 0; i = s->c[i].next) {
    s->c[i].out = (float*)le_rt_alloc_prefaulted(2 * RACK_CHUNK * sizeof(float));
    if (s->c[i].out == NULL) return LE_ERR_CAPACITY;
  }
  return LE_OK;
}

int32_t le_rack_commit(le_rack* r) {
  if (r == NULL || r->building == NULL) return LE_ERR_INVALID;
  le_rack_set* s = r->building;
  order_returns(s, &s->row);
  for (int32_t i = 0; i < s->count; ++i) order_returns(s, &s->c[i].row);
  (void)line_up(s, &s->row);
  int32_t made = make_lines(s);
  if (made == LE_OK) made = make_outs(s);
  if (made != LE_OK) {
    free_set(s);
    r->building = NULL;
    return made;
  }
  r->building = NULL;
  /* a set committed before and not taken was never read: freed here */
  free_set(atomic_exchange_explicit(&r->pending, s, memory_order_acq_rel));
  return LE_OK;
}

void le_rack_free_sets(le_rack* r) {
  if (r == NULL) return;
  free_set(r->building);
  free_set(atomic_load_explicit(&r->pending, memory_order_relaxed));
  free_sets(atomic_load_explicit(&r->retired, memory_order_relaxed));
  free_set(r->live);
  free_sets(r->leaving);
  r->building = r->live = r->leaving = NULL;
  atomic_store_explicit(&r->pending, NULL, memory_order_relaxed);
  atomic_store_explicit(&r->retired, NULL, memory_order_relaxed);
}

/* ---- the audio thread ---- */

/* A rack's own values are its chains': it has none to set. */
float le_rack_default(int32_t p) {
  (void)p;
  return 0.0f;
}

float le_rack_clamp(int32_t p, float v) {
  (void)p;
  return v;
}

int32_t le_rack_init(le_rack* r, int32_t sample_rate) {
  if (r == NULL || sample_rate <= 0) return -1;
  le_rack_free_sets(r);
  memset(r, 0, sizeof(*r));
  r->sample_rate = sample_rate;
  r->voice_limit = 32;
  /* until it is told: 120 to the minute, in 4/4 */
  r->time = (le_note_time){.frame = 2.0 / sample_rate, .second = 2.0, .bar = 4.0};
  return 0;
}

/* Runs BODY for each chain `c` of set `s` that is an instrument. */
#define EACH_INSTRUMENT(s, BODY)                                        \
  for (int32_t i_ = 0; (s) != NULL && i_ < (s)->count; ++i_) {          \
    rack_chain* c = &(s)->c[i_];                                        \
    if (c->d == NULL) continue;                                         \
    BODY                                                                \
  }

/* What chain `c` hears of an expression: the player's, once it is above where
 * the chain's rests. */
static float expression_of(const le_rack* r, const rack_chain* c, int32_t kind) {
  const float played = kind < LE_SYNTH_SLIDE ? r->expression[kind] : 0.0f;
  return kind == LE_SYNTH_BEND ? played : fmaxf(played, c->rest[kind]);
}

/* Gives an instrument what every one of the rack's has: a new one, or one
 * whose cut let go of it. */
static void share_state(le_rack* r, rack_chain* c) {
  c->dv->set_voice_limit(c->d, r->voice_limit);
  if (r->tempo > 0.0f) c->dv->set_tempo(c->d, r->tempo);
  for (int32_t k = 0; k <= LE_SYNTH_SLIDE; ++k) {
    const float value = expression_of(r, c, k);
    if (value != 0.0f) c->dv->expression(c->d, k, value);
  }
  for (int32_t k = 0; k < r->sustain_n; ++k) c->dv->sustain(c->d, r->sustain[k], 1);
}

void le_rack_take(le_rack* r) {
  if (r == NULL || atomic_load_explicit(&r->pending, memory_order_relaxed) == NULL) return;
  le_rack_set* s = atomic_exchange_explicit(&r->pending, NULL, memory_order_acq_rel);
  le_rack_set* before = r->live;
  if (before != NULL) {
    EACH_INSTRUMENT(before, r->stolen += c->dv->stolen(c->d);)
    before->left = before->fade;
    before->next = r->leaving;
    r->leaving = before;
  }
  r->live = s;
  EACH_INSTRUMENT(s, share_state(r, c);)
  /* a chain that plays what one before it did takes what that one took */
  for (int32_t i = s->row.first; i >= 0 && before != NULL; i = s->c[i].next) {
    for (int32_t k = before->row.first; k >= 0; k = before->c[k].next) {
      if (before->c[k].key != s->c[i].key) continue;
      s->c[i].voice = before->c[k].voice;
      s->c[i].effects = before->c[k].effects;
      break;
    }
  }
}

void le_rack_set_values(le_rack* r, const float* values) {
  (void)r;
  (void)values;
}

/* How much of a note at `at` a range lets through: all of it between its
 * fades, none outside it. What a Velocity leaves between two whole numbers
 * is still in the lower one's range, on its way out. */
static float range_gain(const le_inst_range* z, float at) {
  if (at < (float)z->lo || at >= (float)z->hi + 1.0f) return 0.0f;
  if (at < (float)z->fade_lo) return (at - (float)z->lo + 1.0f) / (float)(z->fade_lo - z->lo + 1);
  if (at > (float)z->fade_hi) return ((float)z->hi - at + 1.0f) / (float)(z->hi - z->fade_hi + 1);
  return 1.0f;
}

/* The velocity chain `c` plays a note at, 0 when it does not play it. */
static float chain_velocity(const le_inst_chain* c, int32_t note, float velocity) {
  if (c->pad_note >= 0) return note == c->pad_note ? velocity : 0.0f;
  const float g = range_gain(&c->key, (float)note) * range_gain(&c->velocity, velocity);
  return g <= 0.0f ? 0.0f : fmaxf(velocity * g, 1.0f);
}

static void let_go(le_rack* r, le_rack_set* s, int32_t at, uint32_t origin);

/* Ends the notes `origin` plays on what chain `at` holds. */
static void end_notes(le_rack* r, le_rack_set* s, int32_t at, uint32_t origin) {
  rack_chain* c = &s->c[at];
  if (c->d != NULL) c->dv->note_off(c->d, origin);
  for (int32_t i = c->row.first; i >= 0; i = s->c[i].next) let_go(r, s, i, origin);
}

/* What comes out of a chain's note effects, on its way to what the chain
 * holds: there a key is its own origin. */
typedef struct rack_keys {
  le_rack* r;
  le_rack_set* s;
  int32_t at;
} rack_keys;

static void play_key(void* to, int32_t key, float velocity);

/* Ends `origin`'s notes on every instrument of chain `at`. */
static void let_go(le_rack* r, le_rack_set* s, int32_t at, uint32_t origin) {
  rack_keys to = {r, s, at};
  const le_note_out out = {&r->time, play_key, &to};
  if (s->c[at].notes != NULL) le_note_fx_off(s->c[at].notes, origin, &out);
  else end_notes(r, s, at, origin);
}

/* Silences every instrument of chain `at`; the pedals stay as they are. */
static void silence(le_rack* r, int32_t at) {
  rack_chain* c = &r->live->c[at];
  if (c->notes != NULL) le_note_fx_cut(c->notes);
  if (c->d != NULL) {
    c->dv->cut(c->d);
    share_state(r, c);
  }
  for (int32_t i = c->row.first; i >= 0; i = r->live->c[i].next) silence(r, i);
}

static void chains_note_on(le_rack* r, int32_t first, uint32_t origin, int32_t note,
                           float velocity, int chord);

/* A note to what chain `c` holds. */
static void strike(le_rack* r, rack_chain* c, uint32_t origin, int32_t note, float velocity,
                   int chord) {
  if (c->d != NULL) c->dv->note_on(c->d, origin, note, velocity, chord);
  else chains_note_on(r, c->row.first, origin, note, velocity, chord);
}

/* Chain `at` plays, and so do the racks it is in. */
static void wake(le_rack_set* s, int32_t at) {
  for (; at >= 0; at = s->c[at].is.rack) {
    s->c[at].awake = s->c[at].fresh = 1;
    s->c[at].quiet = 0;
  }
}

static void play_key(void* to, int32_t key, float velocity) {
  const rack_keys* k = (const rack_keys*)to;
  if (velocity > 0.0f) {
    wake(k->s, k->at);
    strike(k->r, &k->s->c[k->at], (uint32_t)key, key, velocity, 0);
  } else {
    end_notes(k->r, k->s, k->at, (uint32_t)key);
  }
}

/* A note to the chains of one rack, `first` on. */
static void chains_note_on(le_rack* r, int32_t first, uint32_t origin, int32_t note,
                           float velocity, int chord) {
  le_rack_set* s = r->live;
  for (int32_t i = first; i >= 0; i = s->c[i].next) {
    rack_chain* c = &s->c[i];
    const float v = chain_velocity(&c->is, note, velocity);
    if (v == 0.0f) {
      /* a strike takes the place of its origin's note in every chain */
      if (!chord) let_go(r, s, i, origin);
      continue;
    }
    for (int32_t j = first; j >= 0 && c->is.choke != 0; j = s->c[j].next) {
      if (j != i && s->c[j].is.choke == c->is.choke) silence(r, j);
    }
    int32_t n = note;
    if (c->is.pad_note >= 0) {
      /* a pad holds one note, whoever strikes it */
      if (c->struck && c->origin != origin) let_go(r, s, i, c->origin);
      c->struck = 1;
      c->origin = origin;
      n = c->is.play_note;
    }
    /* one that only waits for its first note is awake too */
    wake(s, i);
    if (c->notes == NULL) {
      strike(r, c, origin, n, v, chord);
      continue;
    }
    rack_keys to = {r, s, i};
    const le_note_out out = {&r->time, play_key, &to};
    le_note_fx_note(c->notes, origin, n, v, chord, &out);
  }
}

int32_t le_rack_note_on(le_rack* r, uint32_t origin, int32_t note, float velocity, int chord) {
  if (r == NULL || r->live == NULL) return -1;
  chains_note_on(r, r->live->row.first, origin, note, velocity, chord);
  return 0;
}

void le_rack_note_off(le_rack* r, uint32_t origin) {
  if (r == NULL || r->live == NULL) return;
  for (int32_t i = r->live->row.first; i >= 0; i = r->live->c[i].next) {
    let_go(r, r->live, i, origin);
  }
}

int32_t le_rack_sustain(le_rack* r, uint32_t origin, int on) {
  if (r == NULL) return -1;
  int32_t at = 0;
  while (at < r->sustain_n && r->sustain[at] != origin) ++at;
  if (on && at == r->sustain_n) {
    if (at == LE_RACK_SUSTAIN_MAX) return -1;
    r->sustain[r->sustain_n++] = origin;
  } else if (!on && at < r->sustain_n) {
    r->sustain[at] = r->sustain[--r->sustain_n];
  }
  EACH_INSTRUMENT(r->live, c->dv->sustain(c->d, origin, on);)
  return 0;
}

void le_rack_expression(le_rack* r, int32_t kind, float value) {
  if (r == NULL || kind < 0 || kind > 2 || value != value) return;
  r->expression[kind] = value;
  EACH_INSTRUMENT(r->live, c->dv->expression(c->d, kind, expression_of(r, c, kind));)
}

/* Ends the notes of the origins whose `mask` bits are `value`, from chain
 * `first` of a rack on. */
static void release_chains(le_rack* r, int32_t first, uint32_t mask, uint32_t value) {
  le_rack_set* s = r->live;
  for (int32_t i = first; i >= 0; i = s->c[i].next) {
    rack_chain* c = &s->c[i];
    rack_keys to = {r, s, i};
    const le_note_out out = {&r->time, play_key, &to};
    if (c->notes != NULL) le_note_fx_off_matching(c->notes, mask, value, &out);
    else if (c->d != NULL) c->dv->release_matching(c->d, mask, value);
    else release_chains(r, c->row.first, mask, value);
  }
}

void le_rack_release_matching(le_rack* r, uint32_t mask, uint32_t value) {
  if (r == NULL || r->live == NULL) return;
  release_chains(r, r->live->row.first, mask, value);
  for (int32_t i = r->sustain_n - 1; i >= 0; --i) {
    if ((r->sustain[i] & mask) == value) le_rack_sustain(r, r->sustain[i], 0);
  }
}

static int chains_hold(const le_rack_set* s, int32_t first, uint32_t origin) {
  for (int32_t i = first; i >= 0; i = s->c[i].next) {
    const rack_chain* c = &s->c[i];
    if (c->notes != NULL ? le_note_fx_held(c->notes, origin)
        : c->d != NULL   ? c->dv->held(c->d, origin)
                         : chains_hold(s, c->row.first, origin)) {
      return 1;
    }
  }
  return 0;
}

int32_t le_rack_held(const le_rack* r, uint32_t origin) {
  return r != NULL && r->live != NULL && chains_hold(r->live, r->live->row.first, origin);
}

void le_rack_cut(le_rack* r) {
  if (r == NULL) return;
  for (int32_t k = 0; k < 3; ++k) r->expression[k] = 0.0f;
  r->sustain_n = 0;
  EACH_INSTRUMENT(r->live, {
    c->dv->cut(c->d);
    share_state(r, c);
  })
  for (int32_t i = 0; r->live != NULL && i < r->live->count; ++i) {
    rack_chain* c = &r->live->c[i];
    if (c->notes != NULL) le_note_fx_cut(c->notes);
    /* what waits in its line plays out: the voices' short fade follows it */
    if (c->strip == NULL || !c->awake) continue;
    le_fx_strip_cut(c->strip);
    c->quiet = 0;
  }
}

void le_rack_set_voice_limit(le_rack* r, int32_t limit) {
  if (r == NULL || limit < 1) return;
  r->voice_limit = limit;
  EACH_INSTRUMENT(r->live, c->dv->set_voice_limit(c->d, limit);)
}

void le_rack_share_clock(le_rack* r, uint64_t* clock) {
  if (r == NULL) return;
  r->clock = clock;
  EACH_INSTRUMENT(r->live, c->dv->share_clock(c->d, clock);)
}

void le_rack_set_tempo(le_rack* r, float bpm) {
  if (r == NULL || !(bpm > 0.0f) || bpm == r->tempo) return;
  r->tempo = bpm;
  EACH_INSTRUMENT(r->live, c->dv->set_tempo(c->d, bpm);)
}

void le_rack_set_timer(le_rack* r, le_voice_timer* timer) { r->timer = timer; }

void le_rack_set_jobs(le_rack* r, le_rack_run run, void* ctx, int32_t threads) {
  r->run = run;
  r->run_ctx = ctx;
  r->threads = threads;
}

void le_rack_set_beat(le_rack* r, const le_inst_beat* beat) {
  if (r == NULL || beat == NULL || !(beat->frame > 0.0)) return;
  le_note_time* t = &r->time;
  t->frame = beat->frame;
  t->second = beat->frame * (double)r->sample_rate;
  t->bar = beat->bar;
  if (beat->running) {
    const double top = t->now - beat->at;
    /* a loop starts over, the song goes on: its top stays where it was */
    t->top = t->grid && beat->lap > 0.0 ? top + beat->lap * round((t->top - top) / beat->lap) : top;
  }
  t->grid = beat->running;
}

/* Whether an instrument holds a voice the budget can fade; one that does not
 * only fades or rings out, as the engine tells its own devices apart. */
static int holds_voice(const rack_chain* c) { return c->dv->oldest(c->d, 0) != UINT64_MAX; }

int32_t le_rack_active(const le_rack* r) {
  int32_t n = 0;
  if (r == NULL) return 0;
  EACH_INSTRUMENT(r->live, if (holds_voice(c)) n += c->dv->active(c->d);)
  return n;
}

int32_t le_rack_fading(const le_rack* r) {
  if (r == NULL) return 0;
  int32_t n = r->leaving != NULL; /* whatever the slot plays, so that it is freed */
  EACH_INSTRUMENT(r->live, {
    n += c->dv->fading(c->d);
    if (!holds_voice(c)) n += c->dv->active(c->d);
  })
  return n;
}

static int32_t chains_added(const le_rack_set* s, int32_t first, int32_t note, float velocity);

/* The voices a note adds to chain `c`. */
static int32_t chain_added(const le_rack_set* s, const rack_chain* c, int32_t note, float velocity) {
  const float v = chain_velocity(&c->is, note, velocity);
  if (v == 0.0f) return 0;
  const int32_t key = c->is.pad_note >= 0 ? c->is.play_note : note;
  return c->d != NULL ? c->dv->voices_added(c->d, 0, key, v) : chains_added(s, c->row.first, key, v);
}

/* The voices a note adds to the chains of one rack, `first` on. */
static int32_t chains_added(const le_rack_set* s, int32_t first, int32_t note, float velocity) {
  int32_t n = 0;
  for (int32_t i = first; i >= 0; i = s->c[i].next) n += chain_added(s, &s->c[i], note, velocity);
  return n;
}

/* What its note effects make of the note (a chord, an arpeggio) is not in it,
 * nor `more`: which chains those voices play on is not known. */
int32_t le_rack_voices_added(const le_rack* r, int32_t more, int32_t note, float velocity) {
  (void)more;
  return r == NULL || r->live == NULL ? 0 : chains_added(r->live, r->live->row.first, note, velocity);
}

/* What le_rack_fading does not count. */
int32_t le_rack_voices_kept(const le_rack* r) {
  int32_t n = 0;
  if (r == NULL) return 0;
  EACH_INSTRUMENT(r->live, n += c->dv->voices_kept(c->d);)
  return n;
}

uint32_t le_rack_stolen(const le_rack* r) {
  if (r == NULL) return 0;
  uint32_t n = r->stolen;
  EACH_INSTRUMENT(r->live, n += c->dv->stolen(c->d);)
  return n;
}

/* ---- what the chains that play apart take ---- */

static int32_t own_first(const le_rack* r) { return r->live != NULL ? r->live->row.first : -1; }

float le_rack_count(le_rack* r, float guess) {
  float sum = 0.0f;
  int32_t measured = 0, unknown = 0;
  r->known = 0.0f;
  for (le_rack_set* s = first_set(r); s != NULL; s = next_set(r, s)) {
    for (int32_t i = s->row.first; i >= 0; i = s->c[i].next) s->c[i].voices[0] = s->c[i].voices[1] = 0;
    EACH_INSTRUMENT(s, {
      int32_t* voices = s->c[top_of(s, i_)].voices;
      voices[s == r->live ? 0 : 1] += c->dv->voices_kept(c->d);
      voices[1] += c->dv->fading(c->d) + (holds_voice(c) ? 0 : c->dv->active(c->d));
    })
    for (int32_t i = s->row.first; i >= 0; i = s->c[i].next) {
      const rack_chain* c = &s->c[i];
      unknown |= c->voice.ns <= 0.0f && c->voices[0] + c->voices[1] > 0;
      r->known += (float)(c->voices[0] + c->voices[1]) * c->voice.ns;
      if (s != r->live || c->voice.ns <= 0.0f) continue;
      sum += c->voice.ns;
      measured++;
    }
  }
  if (unknown) r->known = 0.0f;
  r->guess = measured > 0 ? sum / (float)measured : guess;
  return measured > 0 ? r->guess : 0.0f;
}

static int32_t counted(const rack_chain* c, int which) {
  int32_t n = 0;
  for (int32_t k = 0; which >> k != 0; ++k) n += which >> k & 1 ? c->voices[k] : 0;
  return n;
}

void le_rack_put(le_rack* r, int to, int from) {
  int32_t k = 0;
  while (to >> (k + 1) != 0) ++k;
  for (int32_t i = own_first(r); i >= 0; i = r->live->c[i].next) {
    r->live->c[i].voices[k] = counted(&r->live->c[i], from);
  }
}

void le_rack_count_note(le_rack* r, int32_t note, float velocity) {
  for (int32_t i = own_first(r); i >= 0; i = r->live->c[i].next) {
    r->live->c[i].voices[2] = chain_added(r->live, &r->live->c[i], note, velocity);
  }
}

#ifdef LE_NATIVE_TESTS
int le_test_rack_chain(const le_rack* r, int32_t set, int32_t i, le_test_chain* out) {
  const le_rack_set* s = first_set(r);
  for (; s != NULL && set > 0; --set) s = next_set(r, s);
  if (s == NULL || i >= s->count) return 0;
  const rack_chain* c = &s->c[i];
  *out = (le_test_chain){c->voice.ns, c->effects.ns, c->voices[0], c->voices[1], c->awake, c->key};
  return 1;
}
#endif

/* A chain that plays apart. */
typedef struct rack_job {
  le_rack_set* s;
  int32_t at;
  int32_t thread; /* the one that plays it */
  float ns;       /* what it takes, a frame */
} rack_job;

/* Puts the chains that play with the voices `which` names into `job`, and what
 * each takes. Returns how many, and in `here` what the thread that renders plays
 * itself, ns a frame. */
static int32_t line_up_jobs(const le_rack* r, int which, rack_job* job, float* here) {
  int32_t jobs = 0, chains = 0;
  *here = 0.0f;
  for (le_rack_set* s = first_set(r); s != NULL; s = next_set(r, s)) {
    if (s != r->live && !(which & LE_RACK_FADING)) break;
    chains += s->count;
    for (int32_t i = s->row.first; i >= 0; i = s->c[i].next) {
      const rack_chain* c = &s->c[i];
      const int32_t n = s == r->live ? counted(c, which) : c->voices[1];
      if (!c->awake && (n == 0 || which < LE_RACK_NOTE)) continue; /* a note wakes it */
      const float voices = (float)n * (c->voice.ns > 0.0f ? c->voice.ns : r->guess);
      /* effects that rest take nothing until a note */
      const float effects = n == 0 && c->rested > 0 ? 0.0f : c->effects.ns;
      if (c->starts || chains > RACK_JOBS) *here += voices;
      if (chains > RACK_JOBS) *here += effects;
      else job[jobs++] = (rack_job){.s = s, .at = i, .ns = effects + (c->starts ? 0.0f : voices)};
    }
  }
  return jobs;
}

/* When the last of `threads` ends that take `jobs` in their order; `ends`: when
 * each does. */
static float last_ends(rack_job* job, int32_t jobs, int32_t threads, float* ends) {
  float last = 0.0f;
  for (int32_t t = 0; t < threads; ++t) ends[t] = 0.0f;
  for (int32_t k = 0; k < jobs; ++k) {
    int32_t next = 0;
    for (int32_t t = 1; t < threads; ++t) next = ends[t] < ends[next] ? t : next;
    job[k].thread = next;
    ends[next] += job[k].ns;
    last = fmaxf(last, ends[next]);
  }
  return last;
}

/* Orders the jobs, the dearest first, and returns how long a block of `frames`
 * keeps this thread for them, ns. `waits` names the threads it is kept for:
 * those that end last where the jobs are a round, which they are only where
 * that takes less than one after another here; else 0. */
static float plan(const le_rack* r, rack_job* job, int32_t jobs, int32_t frames, uint32_t* waits) {
  float sum = 0.0f, ends[RACK_THREADS];
  for (int32_t k = 0; k < jobs; ++k) {
    const rack_job one = job[k];
    int32_t at = k;
    for (; at > 0 && job[at - 1].ns < one.ns; --at) job[at] = job[at - 1];
    job[at] = one;
    sum += one.ns;
  }
  const float rounds = (float)((frames + RACK_CHUNK - 1) / RACK_CHUNK);
  const float last = last_ends(job, jobs, r->threads, ends);
  const float round = last * (float)frames + rounds * (LE_RACK_HANDOFF_NS + r->late);
  *waits = 0;
  if (round >= sum * (float)frames) return sum * (float)frames;
  for (int32_t t = 0; t < r->threads; ++t) *waits |= (uint32_t)(ends[t] >= last) << t;
  return round;
}

float le_rack_round_ns(const le_rack* r, int which, int32_t frames) {
  rack_job job[RACK_JOBS];
  float here;
  uint32_t waits;
  const int32_t jobs = line_up_jobs(r, which, job, &here);
  return plan(r, job, jobs, frames, &waits) + here * (float)frames;
}

/* The instrument with the oldest voice, `start`; with `which` only of the chains
 * that a block with those voices waits for. */
static int32_t oldest_at(const le_rack* r, int released, int which, int32_t frames, uint64_t* start) {
  uint8_t passed[LE_INST_CHAINS_MAX] = {0};
  rack_job job[RACK_JOBS];
  float here;
  uint32_t waits;
  const int32_t jobs = which != 0 ? line_up_jobs(r, which, job, &here) : 0;
  if (jobs > 0) (void)plan(r, job, jobs, frames, &waits);
  for (int32_t k = 0; k < jobs; ++k) {
    if (job[k].s != r->live || r->live->c[job[k].at].starts) continue;
    passed[job[k].at] = waits != 0 && !(waits >> job[k].thread & 1);
  }
  int32_t at = -1;
  *start = UINT64_MAX;
  EACH_INSTRUMENT(r->live, {
    const uint64_t own = c->dv->oldest(c->d, released);
    if (own >= *start || passed[top_of(r->live, i_)]) continue;
    *start = own;
    at = i_;
  })
  return at;
}

uint64_t le_rack_oldest_waited(const le_rack* r, int released, int which, int32_t frames) {
  uint64_t oldest = UINT64_MAX;
  if (r != NULL) (void)oldest_at(r, released, which, frames, &oldest);
  return oldest;
}

int32_t le_rack_fade_waited(le_rack* r, int released, int which, int32_t frames) {
  uint64_t oldest;
  const int32_t at = r != NULL ? oldest_at(r, released, which, frames, &oldest) : -1;
  return at >= 0 ? r->live->c[at].dv->fade_oldest(r->live->c[at].d, released) : 0;
}

uint64_t le_rack_oldest(const le_rack* r, int released) { return le_rack_oldest_waited(r, released, 0, 0); }

int32_t le_rack_fade_oldest(le_rack* r, int released) { return le_rack_fade_waited(r, released, 0, 0); }

static void add(float* to, const float* from, int32_t n, float gain) {
  for (int32_t i = 0; i < n; ++i) to[i] += from[i] * gain;
}

static int silent(const float* l, const float* r, int32_t n) {
  int32_t i = 0;
  while (i < n && l[i] == 0.0f && r[i] == 0.0f) ++i;
  return i == n;
}

/* Runs chain `c`'s effects over what it plays, but over silence only as long
 * as they need, and lets it sleep once it has been quiet for long enough,
 * unless an effect of its counts on. */
static void finish(rack_chain* c, float* l, float* r, int32_t n, const le_inst_beat* beat,
                   int busy) {
  if (c->strip != NULL && !busy && c->quiet >= c->rest_from && silent(l, r, n) &&
      (c->rested > 0 || le_fx_strip_rests(c->strip))) {
    c->rested += n;
  } else if (c->strip != NULL) {
    if (c->rested > 0) le_fx_strip_rest(c->strip, c->rested);
    c->rested = 0;
    le_fx_strip_run(c->strip, l, r, n, beat);
  }
  float peak = 0.0f;
  for (int32_t i = 0; i < n; ++i) peak = fmaxf(peak, fmaxf(fabsf(l[i]), fabsf(r[i])));
  if (busy || peak > RACK_QUIET) c->quiet = 0;
  else if (c->quiet < c->quiet_max) c->quiet += n;
  if (c->quiet >= c->quiet_max && !le_fx_strip_counts(c->strip)) c->awake = 0;
}

/* Adds what `c` played `wait` frames ago to `l` and `r`; the newest of it is
 * at the end of its line. */
static void add_late(const rack_chain* c, int32_t wait, float* l, float* r, int32_t n,
                     float gain) {
  int32_t at = c->line_at - n - wait;
  if (at < 0) at += c->line_frames;
  const int32_t first = c->line_frames - at < n ? c->line_frames - at : n;
  const float* right = c->line + c->line_frames;
  add(l, c->line + at, first, gain);
  add(r, right + at, first, gain);
  add(l + first, c->line, n - first, gain);
  add(r + first, right, n - first, gain);
}

static void keep(rack_chain* c, const float* cl, const float* cr, int32_t n) {
  const int32_t at = c->line_at;
  const int32_t first = c->line_frames - at < n ? c->line_frames - at : n;
  float* right = c->line + c->line_frames;
  memcpy(c->line + at, cl, sizeof(float) * (size_t)first);
  memcpy(right + at, cr, sizeof(float) * (size_t)first);
  memcpy(c->line, cl + first, sizeof(float) * (size_t)(n - first));
  memcpy(right, cr + first, sizeof(float) * (size_t)(n - first));
  c->line_at = at + n < c->line_frames ? at + n : at + n - c->line_frames;
}

/* Adds `n` frames to return `to`'s input: to the chunk it is about to play,
 * or once its turn is over, late. */
static void feed(rack_chain* to, const float* l, const float* r, int32_t n, float gain) {
  const int32_t at = (to->bus_at + (to->ran ? RACK_CHUNK : 0)) % RACK_BUS;
  const int32_t first = RACK_BUS - at < n ? RACK_BUS - at : n;
  float* right = to->bus + RACK_BUS;
  add(to->bus + at, l, first, gain);
  add(right + at, r, first, gain);
  add(to->bus, l + first, n - first, gain);
  add(right, r + first, n - first, gain);
}

/* Takes the chunk return `c` plays out of its input. */
static void take_fed(rack_chain* c, float* l, float* r, int32_t n) {
  const int32_t first = RACK_BUS - c->bus_at < n ? RACK_BUS - c->bus_at : n;
  float* right = c->bus + RACK_BUS;
  memcpy(l, c->bus + c->bus_at, sizeof(float) * (size_t)first);
  memcpy(r, right + c->bus_at, sizeof(float) * (size_t)first);
  memcpy(l + first, c->bus, sizeof(float) * (size_t)(n - first));
  memcpy(r + first, right, sizeof(float) * (size_t)(n - first));
  memset(c->bus + c->bus_at, 0, sizeof(float) * (size_t)first);
  memset(right + c->bus_at, 0, sizeof(float) * (size_t)first);
  memset(c->bus, 0, sizeof(float) * (size_t)(n - first));
  memset(right, 0, sizeof(float) * (size_t)(n - first));
}

/* What a chain or return plays, to where it plays and what it sends. */
static void hand_on(le_rack_set* s, const rack_row* row, rack_chain* c, const float* cl,
                    const float* cr, float* l, float* r, int32_t n) {
  if (c->line != NULL) keep(c, cl, cr, n);
  if (c->is.out < 0 && c->wait > 0) {
    add_late(c, c->wait, l, r, n, 1.0f);
  } else if (c->is.out < 0) {
    add(l, cl, n, 1.0f);
    add(r, cr, n, 1.0f);
  }
  /* one that has been quiet for long wakes no return */
  for (int32_t k = 0; k < row->returns && c->quiet < c->quiet_max; ++k) {
    const float g = c->is.send[k] + (c->is.out == k ? 1.0f : 0.0f);
    if (g == 0.0f) continue;
    rack_chain* to = &s->c[row->ret[k]];
    to->awake = 1;
    /* what it is fed now may be heard from its effects much later */
    if (c->quiet == 0) to->quiet = 0;
    if (c->send_wait[k] > 0) {
      float wl[RACK_CHUNK] = {0}, wr[RACK_CHUNK] = {0};
      add_late(c, c->send_wait[k], wl, wr, n, 1.0f);
      feed(to, wl, wr, n, g);
      continue;
    }
    feed(to, cl, cr, n, g);
  }
}

static int render_row(le_rack* r, le_rack_set* s, const rack_row* row, float* l, float* rr,
                      int32_t n, le_voice_timer* timer);

/* Renders what chain `at` holds, playing the notes that come due on the way.
 * Returns whether it is busy. */
static int render_held(le_rack* r, le_rack_set* s, int32_t at, float* cl, float* cr, int32_t n,
                       le_voice_timer* timer) {
  rack_chain* c = &s->c[at];
  const double start = r->time.now;
  /* a set that leaves only fades */
  const int timed = c->notes != NULL && s == r->live && le_note_fx_keeps_time(c->notes);
  int busy = 0;
  for (int32_t done = 0; done < n;) {
    int32_t m = n - done;
    if (timed) {
      r->time.now = start + (double)done * r->time.frame;
      rack_keys to = {r, s, at};
      const le_note_out out = {&r->time, play_key, &to};
      m = le_note_fx_run(c->notes, m, &out);
    }
    if (c->d != NULL) {
      le_device_render(c->dv, c->d, cl + done, cr + done, m, timer);
      busy = c->dv->active(c->d) > 0 || c->dv->fading(c->d) > 0;
    } else {
      busy = render_row(r, s, &c->row, cl + done, cr + done, m, timer);
    }
    done += m;
  }
  if (timed) r->time.now = start; /* else other chains may be reading it */
  return busy || (timed && le_note_fx_waits(c->notes));
}

/* Where the song is now. The rack counts on where it has no beats, for a chain
 * that slept too. */
static le_inst_beat beat_of(const le_rack* r) {
  const le_note_time* t = &r->time;
  return (le_inst_beat){
      .bpm = r->tempo, .frame = t->frame, .bar = t->bar, .at = t->now - t->top, .running = 1};
}

/* ---- the rack's own chains, each on any thread ---- */

typedef struct rack_round {
  le_rack* r;
  const rack_job* job;
  int32_t n;
  le_inst_beat beat;
} rack_round;

/* Plays chain `k` of the round into its `out`. */
static void play_job(void* arg, uint32_t k) {
  const rack_round* w = (const rack_round*)arg;
  const int32_t at = w->job[k].at;
  rack_chain* c = &w->job[k].s->c[at];
  le_voice_timer* t = w->r->timer != NULL ? &c->timer : NULL;
  /* the voices of a chain that starts notes itself have played before */
  const uint64_t from = t != NULL ? le_timer_read(t, NULL, 0) : 0, before = c->timer.ns;
  if (!c->starts) c->busy = render_held(w->r, w->job[k].s, at, c->out, c->out + RACK_CHUNK, w->n, t);
  finish(c, c->out, c->out + RACK_CHUNK, w->n, &w->beat, c->busy);
  if (t == NULL) return;
  c->ns = le_timer_read(t, NULL, 0) - from;
  const int32_t voices = counted(c, LE_RACK_KEPT | LE_RACK_FADING);
  if (voices > 0 && t->ns > 0 && !c->fresh) {
    le_cost_put(&c->voice, (float)t->ns / (float)voices / (float)w->n);
  }
  if (c->rested == 0) le_cost_put(&c->effects, (float)(c->ns - (t->ns - before)) / (float)w->n);
  c->fresh = 0;
}

/* Gives every instrument of the chains that play apart its chain's count of
 * note starts, or with `back` the engine's again. */
static void share_clocks(const le_rack* r, int back) {
  for (le_rack_set* s = first_set(r); s != NULL && r->clock != NULL; s = next_set(r, s)) {
    EACH_INSTRUMENT(s, rack_chain* top = &s->c[top_of(s, i_)];
                    if (top->played) c->dv->share_clock(c->d, back ? r->clock : &top->clock);)
  }
}

/* Plays the jobs, as a round where that is shorter, and adds up their voices'
 * time. Returns how much longer a round kept this thread than what the jobs
 * took says: the others came late, or had other work. */
static float play_timed(le_rack* r, rack_round* w, rack_job* job, int32_t jobs) {
  uint32_t waits;
  float ends[RACK_THREADS];
  (void)plan(r, job, jobs, w->n, &waits);
  const uint64_t from = le_timer_read(r->timer, NULL, 0);
  if (waits != 0) r->run(r->run_ctx, play_job, w, (uint32_t)jobs);
  for (int32_t k = 0; k < jobs && waits == 0; ++k) play_job(w, (uint32_t)k);
  const int64_t here = (int64_t)(le_timer_read(r->timer, NULL, 0) - from);
  for (int32_t k = 0; k < jobs; ++k) {
    const rack_chain* c = &job[k].s->c[job[k].at];
    job[k].ns = (float)c->ns;
    r->timer->ns += c->timer.ns;
    if (!c->starts) r->timer->apart += (int64_t)c->timer.ns;
  }
  r->timer->apart -= here;
  return waits != 0 ? (float)here - LE_RACK_HANDOFF_NS - last_ends(job, jobs, r->threads, ends) : 0.0f;
}

/* Plays the rack's own chains that are awake, and those of the sets that leave,
 * each as a job. Some instruments number a note only as they render it, so each
 * chain has numbers of its own meanwhile, in the chains' order: whose note is
 * older stays what it is when they play one after another. */
static void play_apart(le_rack* r, int32_t n) {
  if (r->run == NULL) return;
  rack_job job[RACK_JOBS];
  float late = 0.0f, here;
  const int32_t jobs = line_up_jobs(r, LE_RACK_KEPT | LE_RACK_FADING, job, &here);
  for (int32_t k = 0; k < jobs; ++k) {
    rack_chain* c = &job[k].s->c[job[k].at];
    c->played = 1;
    if (r->clock != NULL) c->clock = c->first = *r->clock + (uint64_t)k * RACK_STARTS;
    if (r->timer != NULL) c->timer = (le_voice_timer){.now = r->timer->now, .ctx = r->timer->ctx};
  }
  share_clocks(r, 0);
  for (int32_t k = 0; k < jobs; ++k) {
    rack_chain* c = &job[k].s->c[job[k].at];
    /* the notes a chain plays of itself go through the rack */
    if (c->starts) c->busy = render_held(r, job[k].s, job[k].at, c->out, c->out + RACK_CHUNK, n,
                                         r->timer != NULL ? &c->timer : NULL);
  }
  rack_round w = {r, job, n, beat_of(r)};
  if (r->timer != NULL && jobs > 0) late = play_timed(r, &w, job, jobs);
  else if (jobs > 0) r->run(r->run_ctx, play_job, &w, (uint32_t)jobs);
  for (int32_t k = 0; k < jobs && r->clock != NULL; ++k) {
    const rack_chain* c = &job[k].s->c[job[k].at];
    /* the newest note has the engine's count */
    if (c->clock > c->first && c->clock > *r->clock) *r->clock = c->clock;
  }
  share_clocks(r, 1);
  /* A block without a round has waited for nobody. So what was late once is
   * forgotten, also when the notes it costs leave no round to measure. */
  if (r->timer == NULL) return;
  le_cost_put(&r->waits, late);
  r->late = fmaxf(r->waits.ns, r->late * (1.0f - (float)n / (RACK_LATE_FOR * (float)r->sample_rate)));
}

/* Renders one rack, its chains and returns added up, into `l` and `rr`.
 * Returns whether any of them is awake. */
static int render_row(le_rack* r, le_rack_set* s, const rack_row* row, float* l, float* rr,
                      int32_t n, le_voice_timer* timer) {
  const le_inst_beat beat = beat_of(r);
  int awake = 0;
  float cl[RACK_CHUNK], cr[RACK_CHUNK];
  memset(l, 0, sizeof(float) * (size_t)n);
  memset(rr, 0, sizeof(float) * (size_t)n);
  for (int32_t i = row->first; i >= 0; i = s->c[i].next) {
    rack_chain* c = &s->c[i];
    if (c->played) { /* apart, and already through its effects */
      c->played = 0;
      hand_on(s, row, c, c->out, c->out + RACK_CHUNK, l, rr, n);
    } else if (c->awake) {
      const int busy = render_held(r, s, i, cl, cr, n, timer);
      finish(c, cl, cr, n, &beat, busy);
      hand_on(s, row, c, cl, cr, l, rr, n);
    }
    awake |= c->awake;
  }
  for (int32_t i = row->playing; i >= 0; i = s->c[i].next) {
    rack_chain* c = &s->c[i];
    c->ran = 1;
    if (!c->awake) continue;
    take_fed(c, cl, cr, n);
    finish(c, cl, cr, n, &beat, 0);
    awake |= c->awake;
    hand_on(s, row, c, cl, cr, l, rr, n);
  }
  for (int32_t i = row->playing; i >= 0; i = s->c[i].next) {
    rack_chain* c = &s->c[i];
    c->bus_at = (c->bus_at + n) % RACK_BUS;
    c->ran = 0;
    awake |= c->awake; /* one woken after its turn */
  }
  return awake;
}

/* Hands a set back, for the setting thread to free. */
static void retire(le_rack* r, le_rack_set* s) {
  s->next = atomic_load_explicit(&r->retired, memory_order_relaxed);
  while (!atomic_compare_exchange_weak_explicit(&r->retired, &s->next, s, memory_order_release,
                                                memory_order_relaxed)) {
  }
}

void le_rack_render(le_rack* r, float* left, float* right, int32_t frames) {
  if (r == NULL || left == NULL || right == NULL || frames <= 0) return;
  for (int32_t f0 = 0; f0 < frames; f0 += RACK_CHUNK) {
    const int32_t n = frames - f0 < RACK_CHUNK ? frames - f0 : RACK_CHUNK;
    float* l = left + f0;
    float* rr = right + f0;
    play_apart(r, n);
    if (r->live != NULL) {
      render_row(r, r->live, &r->live->row, l, rr, n, r->timer);
    } else {
      memset(l, 0, sizeof(float) * (size_t)n);
      memset(rr, 0, sizeof(float) * (size_t)n);
    }
    for (le_rack_set** at = &r->leaving; *at != NULL;) {
      le_rack_set* s = *at;
      float sl[RACK_CHUNK], sr[RACK_CHUNK];
      render_row(r, s, &s->row, sl, sr, n, r->timer);
      for (int32_t i = 0; i < n && s->left > 0; ++i) {
        const float g = (float)--s->left / (float)s->fade;
        l[i] += sl[i] * g;
        rr[i] += sr[i] * g;
      }
      if (s->left > 0) {
        at = &s->next;
        continue;
      }
      *at = s->next;
      retire(r, s);
    }
    r->time.now += (double)n * r->time.frame;
  }
}
