/* instrument_fx.c — see instrument_fx.h. */
#include "instrument_fx.h"

#include <string.h>

#include "instrument_fx_dsp.h"
#include "le_math.h"
#include "rt_alloc.h"

/* The most frames an effect is given at once. */
#define FX_CHUNK LE_FX_STRIP_FRAMES

/* ---- the chain's mixer: its volume and pan ---- */

typedef struct fx_mixer {
  float left, right;               /* the gains now */
  float target_left, target_right; /* and where they are going */
  float step;                      /* the share of the way one frame covers */
} fx_mixer;

static size_t mixer_size(int32_t sample_rate) {
  (void)sample_rate;
  return sizeof(fx_mixer);
}

static float mixer_default(int32_t p) {
  return p == LE_IFX_MIXER_PAN ? 0.0f : 1.0f;
}

static float mixer_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_MIXER_VOLUME:
      return fx_clamp(v, 0.0f, 2.0f); /* +6 dB */
    case LE_IFX_MIXER_PAN:
      return fx_clamp(v, -1.0f, 1.0f);
    default:
      return fx_switch(v);
  }
}

/* Constant power, with the centre at the volume itself. */
static void mixer_set_values(void* d, const float* v) {
  fx_mixer* m = (fx_mixer*)d;
  const float angle = (v[LE_IFX_MIXER_PAN] + 1.0f) * 0.78539816f;
  const float gain = v[LE_IFX_MIXER_VOLUME] * 1.41421356f;
  const int centre = v[LE_IFX_MIXER_PAN] == 0.0f;
  m->target_left = centre ? v[LE_IFX_MIXER_VOLUME] : gain * le_cosf(angle);
  m->target_right = centre ? v[LE_IFX_MIXER_VOLUME] : gain * le_sinf(angle);
}

static void mixer_init(void* d, int32_t sample_rate, const float* v) {
  fx_mixer* m = (fx_mixer*)d;
  m->step = 1.0f - le_expf(-1.0f / (0.005f * (float)sample_rate));
  mixer_set_values(d, v);
  m->left = m->target_left;
  m->right = m->target_right;
}

static float mixer_toward(float now, float target, float step) {
  const float next = now + (target - now) * step;
  return next == now ? target : next;
}

static void mixer_process(void* d, float* left, float* right, int32_t frames) {
  fx_mixer* m = (fx_mixer*)d;
  for (int32_t i = 0; i < frames; ++i) {
    m->left = mixer_toward(m->left, m->target_left, m->step);
    m->right = mixer_toward(m->right, m->target_right, m->step);
    left[i] *= m->left;
    right[i] *= m->right;
  }
}

/* ---- the effects ---- */

static const le_inst_fx kMixer = {
    .id = LE_INST_FX_MIXER,
    .params = LE_IFX_MIXER_PARAMS,
    .size = mixer_size,
    .def = mixer_default,
    .clamp = mixer_clamp,
    .init = mixer_init,
    .set_values = mixer_set_values,
    .process = mixer_process,
};

static const le_inst_fx* const kEffects[] = {
    &kMixer,
    &le_ifx_saturator,
    &le_ifx_delay,
    &le_ifx_reverb,
    &le_ifx_channel_eq,
    &le_ifx_chorus,
    &le_ifx_phaser,
    &le_ifx_limiter,
    &le_ifx_eq_eight,
    &le_ifx_utility,
    &le_ifx_compressor,
    &le_ifx_drum_buss,
    &le_ifx_echo,
    &le_ifx_redux,
    &le_ifx_glue,
    &le_ifx_eq_three,
    &le_ifx_hybrid,
    &le_ifx_overdrive,
    &le_ifx_pedal,
    &le_ifx_old_chorus,
    &le_ifx_auto_pan,
    &le_ifx_shifter,
    &le_ifx_auto_filter,
    &le_ifx_old_auto_filter,
    &le_ifx_multiband,
    &le_ifx_grain_delay,
    &le_ifx_erosion,
    &le_ifx_tube,
    &le_ifx_vinyl,
    &le_ifx_gate,
    &le_ifx_old_flanger,
    &le_ifx_old_phaser,
    &le_ifx_old_redux,
    &le_ifx_filter_delay,
    &le_ifx_roar,
    &le_ifx_spectral_time,
    &le_ifx_vocoder,
    &le_ifx_resonators,
    &le_ifx_corpus,
    &le_ifx_beat_repeat,
    &le_ifx_spectral_resonator,
};

const le_inst_fx* le_inst_fx_find(int32_t id) {
  for (size_t i = 0; i < sizeof(kEffects) / sizeof(kEffects[0]); ++i) {
    if (kEffects[i]->id == id) return kEffects[i];
  }
  return NULL;
}

LE_EXPORT int32_t le_inst_fx_defaults(int32_t effect, float* out, int32_t count) {
  const le_inst_fx* fx = le_inst_fx_find(effect);
  if (fx == NULL || out == NULL || count != fx->params) return LE_ERR_INVALID;
  for (int32_t p = 0; p < count; ++p) out[p] = fx->def(p);
  return LE_OK;
}

/* ---- the strip ---- */

/* Longer than any effect without a `holds` plays nothing before a repeat. */
#define KEEPS_SECONDS 10

typedef struct fx_entry {
  const le_inst_fx* fx;
  void* d;
  void* loaded; /* what it made of its sound, or NULL */
  /* the parameters, set by the control thread and taken by the audio
   * thread when the revision moved */
  _Atomic float bits[LE_INST_FX_MAX_PARAMS];
  _Atomic uint32_t rev;
  /* audio thread */
  uint32_t seen;
  float on;     /* how much of the effect is heard, 0..1 */
  float target; /* where `on` is going: 0 or 1 */
  int32_t clearing; /* off, and still forgetting its sound */
  int32_t hold;     /* the frames a cut keeps it out */
} fx_entry;

struct le_fx_strip {
  le_fx_strip* next; /* on the retired list */
  int32_t count;
  int32_t fade; /* the frames a change fades over (5 ms) */
  int32_t latency; /* of its effects that were on when it was built */
  int32_t keeps;   /* le_fx_strip_keeps */
  int32_t rests;   /* le_fx_strip_rests */
  int counts;      /* le_fx_strip_counts */
  double song;     /* audio thread: the beats at the next frame, as it counts them */
  fx_entry e[]; /* `count`, then the instances */
};

static size_t aligned(size_t n) { return (n + 63u) & ~(size_t)63u; }

void le_fx_strip_free(le_fx_strip* s) {
  if (s == NULL) return;
  for (int32_t i = 0; i < s->count; ++i) le_rt_free(s->e[i].loaded);
  le_rt_free(s);
}

int32_t le_fx_strip_keeps(const le_fx_strip* s) { return s != NULL ? s->keeps : 0; }

int32_t le_fx_strip_rests(const le_fx_strip* s) { return s->rests; }

int le_fx_strip_counts(const le_fx_strip* s) { return s != NULL && s->counts; }

int32_t le_fx_strip_latency(const le_fx_strip* s) { return s != NULL ? s->latency : 0; }

static void free_list(le_fx_strip* s) {
  while (s != NULL) {
    le_fx_strip* next = s->next;
    le_fx_strip_free(s);
    s = next;
  }
}

/* Clamps `values` (NULL: the defaults) into `out`; 0 when one is NaN. */
static int take_values(const le_inst_fx* fx, const float* values, float* out) {
  for (int32_t p = 0; p < fx->params; ++p) {
    if (values != NULL && values[p] != values[p]) return 0;
    out[p] = values != NULL ? fx->clamp(p, values[p]) : fx->def(p);
  }
  return 1;
}

/* Whether `fx` can be handed `s`, which holds nothing or a whole sound. */
static int sound_ok(const le_inst_fx_sound* s, const le_inst_fx* fx) {
  return s->frames == 0 ||
         (s->frames > 0 && s->samples != NULL && s->sample_rate > 0 && fx->load != NULL &&
          (s->channels == 1 || s->channels == 2 || s->channels == 4));
}

/* The strip and its entries; the instances follow. */
static size_t head_bytes(int32_t count) {
  return aligned(sizeof(le_fx_strip) + (size_t)count * sizeof(fx_entry));
}

/* Checks what le_fx_strip_new is handed. What it takes: the strip in `own`, and
 * in `loads` what its sounds need beside it. */
static int32_t size_up(int32_t sample_rate, const int32_t* effects, int32_t count,
                       const float* values, const le_inst_fx_sound* sounds, size_t* own,
                       size_t* loads) {
  if (count < 0 || count > LE_INST_FX_MAX || (count > 0 && effects == NULL)) {
    return LE_ERR_INVALID;
  }
  float v[LE_INST_FX_MAX_PARAMS];
  *own = head_bytes(count);
  *loads = 0;
  for (int32_t i = 0; i < count; ++i) {
    const le_inst_fx* fx = le_inst_fx_find(effects[i]);
    if (fx == NULL || !take_values(fx, values, v)) return LE_ERR_INVALID;
    if (sounds != NULL && !sound_ok(&sounds[i], fx)) return LE_ERR_INVALID;
    if (values != NULL) values += fx->params;
    *own += aligned(fx->size(sample_rate));
    if (sounds != NULL && sounds[i].frames > 0) {
      *loads += fx->load_bytes(sample_rate, v, &sounds[i]);
    }
  }
  return LE_OK;
}

int64_t le_fx_strip_bytes(int32_t sample_rate, const int32_t* effects, int32_t count,
                          const float* values, const le_inst_fx_sound* sounds) {
  size_t own, loads;
  const int32_t result = size_up(sample_rate, effects, count, values, sounds, &own, &loads);
  return result == LE_OK ? (int64_t)(own + loads) : 0;
}

int32_t le_fx_strip_new(int32_t sample_rate, const int32_t* effects, int32_t count,
                        const float* values, const le_inst_fx_sound* sounds, le_fx_strip** out) {
  size_t own, loads;
  const int32_t result = size_up(sample_rate, effects, count, values, sounds, &own, &loads);
  if (result != LE_OK) return result;
  le_fx_strip* strip = (le_fx_strip*)le_rt_alloc_prefaulted(own);
  if (strip == NULL) return LE_ERR_CAPACITY;
  strip->count = count;
  strip->fade = sample_rate / 200 > 0 ? sample_rate / 200 : 1;
  char* at = (char*)strip + head_bytes(count);
  float v[LE_INST_FX_MAX_PARAMS];
  const float* from = values;
  for (int32_t i = 0; i < count; ++i) {
    fx_entry* e = &strip->e[i];
    e->fx = le_inst_fx_find(effects[i]);
    e->d = at;
    take_values(e->fx, from, v);
    for (int32_t p = 0; p < e->fx->params; ++p) {
      atomic_store_explicit(&e->bits[p], v[p], memory_order_relaxed);
    }
    e->on = e->target = v[0];
    if (v[0] != 0.0f && e->fx->latency != NULL) strip->latency += e->fx->latency(sample_rate, v);
    /* those of ten seconds at the most share them */
    if (e->fx->reset != NULL && strip->keeps == 0) strip->keeps = KEEPS_SECONDS * sample_rate;
    if (e->fx->holds != NULL) strip->keeps += e->fx->holds(sample_rate, v);
    const int32_t rests = e->fx->rests != NULL   ? e->fx->rests(sample_rate, v)
                          : e->fx->reset != NULL ? INT32_MAX
                                                 : 0;
    if (rests > strip->rests) strip->rests = rests;
    strip->counts |= e->fx->counts;
    e->fx->init(e->d, sample_rate, v);
    if (sounds != NULL && sounds[i].frames > 0) {
      e->loaded = e->fx->load(sample_rate, v, &sounds[i]);
      if (e->loaded == NULL) {
        le_fx_strip_free(strip);
        return LE_ERR_CAPACITY;
      }
      e->fx->give(e->d, e->loaded);
    }
    if (from != NULL) from += e->fx->params;
    at += aligned(e->fx->size(sample_rate));
  }
  *out = strip;
  return LE_OK;
}

int32_t le_fx_slot_set(le_fx_slot* s, int32_t sample_rate, const int32_t* effects, int32_t count,
                       const float* values, const le_inst_fx_sound* sounds) {
  le_fx_strip* strip = NULL;
  const int32_t result = le_fx_strip_new(sample_rate, effects, count, values, sounds, &strip);
  if (result != LE_OK) return result;
  s->current = strip;
  /* one the audio thread never took is free at once */
  le_fx_strip_free(atomic_exchange_explicit(&s->pending, strip, memory_order_acq_rel));
  le_fx_slot_collect(s);
  return LE_OK;
}

void le_fx_slot_collect(le_fx_slot* s) {
  free_list(atomic_exchange_explicit(&s->retired, NULL, memory_order_acquire));
}

int32_t le_fx_slot_set_params(le_fx_slot* s, int32_t index, int32_t effect, const float* values) {
  le_fx_strip* strip = s->current;
  if (strip == NULL || index < 0 || index >= strip->count || values == NULL) {
    return LE_ERR_INVALID;
  }
  fx_entry* e = &strip->e[index];
  if (e->fx->id != effect) return LE_ERR_INVALID;
  float v[LE_INST_FX_MAX_PARAMS];
  if (!take_values(e->fx, values, v)) return LE_ERR_INVALID;
  for (int32_t p = 0; p < e->fx->params; ++p) {
    atomic_store_explicit(&e->bits[p], v[p], memory_order_relaxed);
  }
  atomic_fetch_add_explicit(&e->rev, 1u, memory_order_release);
  return LE_OK;
}

/* ---- audio thread ---- */

int le_fx_slot_live(const le_fx_slot* s) {
  return s->fading || (s->playing != NULL && s->playing->count > 0) ||
         atomic_load_explicit(&s->pending, memory_order_relaxed) != NULL;
}

/* Hands a strip back, for the control thread to free. */
static void retire(le_fx_slot* s, le_fx_strip* strip) {
  strip->next = atomic_load_explicit(&s->retired, memory_order_relaxed);
  while (!atomic_compare_exchange_weak_explicit(&s->retired, &strip->next, strip,
                                                memory_order_release, memory_order_relaxed)) {
  }
}

/* Takes the values the control thread set since the last block. A block
 * that meets a second change half-way takes the rest at the next one: the
 * revision moves after the last value. */
static void take_params(fx_entry* e) {
  const uint32_t rev = atomic_load_explicit(&e->rev, memory_order_acquire);
  if (rev == e->seen) return;
  e->seen = rev;
  float v[LE_INST_FX_MAX_PARAMS];
  for (int32_t p = 0; p < e->fx->params; ++p) {
    v[p] = atomic_load_explicit(&e->bits[p], memory_order_relaxed);
  }
  e->target = v[0];
  e->fx->set_values(e->d, v);
}

/* At most FX_CHUNK frames through one effect, which fades in and out as it
 * is switched. Once out it forgets its sound, so that switched on again it
 * starts from silence. */
static void run_entry(fx_entry* e, float* l, float* r, int32_t n, float step) {
  if (e->clearing) e->clearing = !e->fx->reset(e->d);
  if (e->hold > 0) {
    e->hold -= n;
    return;
  }
  if (e->clearing || (e->on == 0.0f && e->target == 0.0f)) return;
  if (e->on == 1.0f && e->target == 1.0f) {
    e->fx->process(e->d, l, r, n);
    return;
  }
  float dl[FX_CHUNK], dr[FX_CHUNK];
  memcpy(dl, l, sizeof(float) * (size_t)n);
  memcpy(dr, r, sizeof(float) * (size_t)n);
  e->fx->process(e->d, l, r, n);
  for (int32_t i = 0; i < n; ++i) {
    e->on = fx_clamp(e->target > e->on ? e->on + step : e->on - step, 0.0f, 1.0f);
    if (e->target == 1.0f && e->on > 1.0f - step * 0.5f) e->on = 1.0f;
    l[i] = dl[i] + (l[i] - dl[i]) * e->on;
    r[i] = dr[i] + (r[i] - dr[i]) * e->on;
  }
  e->clearing = e->on == 0.0f && e->target == 0.0f && e->fx->reset != NULL;
}

/* Where the song is for the strip's effects in the `n` frames to come. */
static le_inst_beat follow_song(le_fx_strip* s, const le_inst_beat* beat, int32_t n) {
  le_inst_beat now = *beat;
  now.at = s->song;
  if (beat->running) {
    const double laps = beat->lap > 0.0 ? round((s->song - beat->at) / beat->lap) : 0.0;
    now.at = beat->at + laps * beat->lap;
    now.jumped = fabs(now.at - s->song) > 2.0 * beat->frame;
    if (now.jumped) now.at = beat->at;
  }
  s->song = now.at + (double)n * beat->frame;
  return now;
}

void le_fx_strip_run(le_fx_strip* s, float* l, float* r, int32_t n, const le_inst_beat* beat) {
  const float step = 1.0f / (float)s->fade;
  const le_inst_beat now = follow_song(s, beat, n);
  for (int32_t i = 0; i < s->count; ++i) {
    fx_entry* e = &s->e[i];
    take_params(e);
    if (beat->bpm > 0.0f && e->fx->set_tempo != NULL) e->fx->set_tempo(e->d, beat->bpm);
    if (beat->frame > 0.0 && e->fx->set_beat != NULL) e->fx->set_beat(e->d, &now);
    run_entry(e, l, r, n, step);
  }
}

void le_fx_strip_rest(le_fx_strip* s, int32_t frames) {
  for (int32_t i = 0; i < s->count; ++i) {
    const fx_entry* e = &s->e[i];
    if (e->fx->rest != NULL && e->on != 0.0f) e->fx->rest(e->d, frames);
  }
}

void le_fx_slot_process(le_fx_slot* s, float* left, float* right, int32_t frames,
                        const le_inst_beat* beat) {
  /* A new strip waits for the fade of the one before it, so at most two
   * play at once. */
  if (!s->fading && atomic_load_explicit(&s->pending, memory_order_relaxed) != NULL) {
    s->leaving = s->playing;
    s->fading = 1;
    s->leave_pos = 0;
    s->playing = atomic_exchange_explicit(&s->pending, NULL, memory_order_acq_rel);
    if (s->playing != NULL && s->leaving != NULL) s->playing->song = s->leaving->song;
  }
  if (s->playing == NULL) return;
  for (int32_t f0 = 0; f0 < frames; f0 += FX_CHUNK) {
    const int32_t n = frames - f0 < FX_CHUNK ? frames - f0 : FX_CHUNK;
    float* l = left + f0;
    float* r = right + f0;
    le_inst_beat now = *beat;
    now.at += (double)f0 * beat->frame;
    if (!s->fading) {
      le_fx_strip_run(s->playing, l, r, n, &now);
      continue;
    }
    /* both play, the one before fading into the new one */
    float tl[FX_CHUNK], tr[FX_CHUNK];
    memcpy(tl, l, sizeof(float) * (size_t)n);
    memcpy(tr, r, sizeof(float) * (size_t)n);
    le_fx_strip_run(s->playing, l, r, n, &now);
    if (s->leaving != NULL) le_fx_strip_run(s->leaving, tl, tr, n, &now);
    const int32_t fade = s->playing->fade;
    for (int32_t i = 0; i < n && s->leave_pos < fade; ++i, ++s->leave_pos) {
      const float g = 1.0f - (float)(s->leave_pos + 1) / (float)fade;
      l[i] += (tl[i] - l[i]) * g;
      r[i] += (tr[i] - r[i]) * g;
    }
    if (s->leave_pos >= fade) {
      s->fading = 0;
      if (s->leaving != NULL) retire(s, s->leaving);
      s->leaving = NULL;
    }
  }
}

void le_fx_strip_cut(le_fx_strip* s) {
  for (int32_t i = 0; s != NULL && i < s->count; ++i) {
    fx_entry* e = &s->e[i];
    if (e->fx->reset == NULL || (e->on == 0.0f && e->target == 0.0f)) continue;
    e->on = 0.0f;
    e->clearing = 1;
    /* past the short fade of the voices cut with it, which it would repeat */
    e->hold = s->fade;
  }
}

void le_fx_slot_cut(le_fx_slot* s) {
  le_fx_strip_cut(s->playing);
  le_fx_strip_cut(s->leaving);
}

void le_fx_slot_clear(le_fx_slot* s) {
  le_fx_strip_free(s->playing);
  le_fx_strip_free(s->leaving);
  le_fx_strip_free(atomic_load_explicit(&s->pending, memory_order_relaxed));
  free_list(atomic_load_explicit(&s->retired, memory_order_relaxed));
  s->current = s->playing = s->leaving = NULL;
  atomic_store_explicit(&s->pending, NULL, memory_order_relaxed);
  atomic_store_explicit(&s->retired, NULL, memory_order_relaxed);
  s->fading = 0;
  s->leave_pos = 0;
}
