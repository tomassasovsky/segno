/*
 * instrument_devices.c — the instrument device table (instrument_devices.h).
 */
#include "instrument_devices.h"

#include <stddef.h> /* offsetof */

#include "analog_voice.h"
#include "collision_voice.h"
#include "drift_voice.h"
#include "drum_sampler_voice.h"
#include "electric_voice.h"
#include "meld_voice.h"
#include "operator_voice.h"
#include "impulse_voice.h"
#include "instrument_rack.h"
#include "sampler_voice.h"
#include "tension_voice.h"
#include "wavetable_voice.h"
#include "segno_engine_api.h"

#ifdef LE_NATIVE_TESTS
_Thread_local const le_voice_timer* le_test_timer;
#endif

/* The table's functions for device type T with prefix P: each casts the
 * instance and calls P's own. */
#define LE_DEVICE_FUNCTIONS(T, P)                                                    \
  static void P##_set_values_v(void* d, const float* v) { P##_set_values((T*)d, v); } \
  LE_DEVICE_FUNCTIONS_BASE(T, P)                                                      \
  LE_DEVICE_COUNTS(T, P)

/* The same without set_values, for a device that splits it in two. */
#define LE_DEVICE_FUNCTIONS_BASE(T, P)                                               \
  static int32_t P##_init_v(void* d, int32_t sr) { return P##_init((T*)d, sr); }     \
  static int32_t P##_note_on_v(void* d, uint32_t o, int32_t n, float v, int c) {   \
    return P##_note_on((T*)d, o, n, v, c);                                           \
  }                                                                                  \
  static void P##_note_off_v(void* d, uint32_t o) { P##_note_off((T*)d, o); }        \
  static int32_t P##_sustain_v(void* d, uint32_t o, int on) {                        \
    return P##_sustain((T*)d, o, on);                                                \
  }                                                                                  \
  static void P##_expression_v(void* d, int32_t k, float v) {                        \
    P##_expression((T*)d, k, v);                                                     \
  }                                                                                  \
  static void P##_release_matching_v(void* d, uint32_t m, uint32_t v) {              \
    P##_release_matching((T*)d, m, v);                                               \
  }                                                                                  \
  static int32_t P##_held_v(const void* d, uint32_t o) {                             \
    return P##_held((const T*)d, o);                                                 \
  }                                                                                  \
  static void P##_cut_v(void* d) { P##_cut((T*)d); }                                 \
  static void P##_set_voice_limit_v(void* d, int32_t l) {                            \
    P##_set_voice_limit((T*)d, l);                                                   \
  }                                                                                  \
  static void P##_share_clock_v(void* d, uint64_t* c) { P##_share_clock((T*)d, c); } \
  static uint64_t P##_oldest_v(const void* d, int r) {                               \
    return P##_oldest((const T*)d, r);                                               \
  }                                                                                  \
  static int32_t P##_fade_oldest_v(void* d, int r) { return P##_fade_oldest((T*)d, r); } \
  static void P##_set_tempo_v(void* d, float b) { P##_set_tempo((T*)d, b); }         \
  static void P##_render_v(void* d, float* l, float* r, int32_t n) {                 \
    P##_render((T*)d, l, r, n);                                                      \
  }                                                                                  \
  static int32_t P##_active_v(const void* d) { return P##_active((const T*)d); }     \
  static int32_t P##_fading_v(const void* d) { return P##_fading((const T*)d); }     \
  static int32_t P##_voices_added_v(const void* d, int32_t m, int32_t n, float v) {  \
    return P##_voices_added((const T*)d, m, n, v);                                   \
  }                                                                                  \
  static int32_t P##_voices_kept_v(const void* d) { return P##_voices_kept((const T*)d); }

/* The counts a device keeps in fields of its own. */
#define LE_DEVICE_COUNTS(T, P)                                                      \
  static uint32_t P##_stolen_v(const void* d) { return ((const T*)d)->stolen; }    \
  static int32_t P##_sustained_v(const void* d) {                                    \
    return ((const T*)d)->sustain_n > 0;                                             \
  }

#define LE_DEVICE_ENTRY(ID, T, P, N) LE_DEVICE_ENTRY_SPLIT(ID, T, P, N, P##_set_values_v, NULL)

/* An entry whose values are set in two steps: PREP on the thread that sets
 * them, SET on the audio thread. */
#define LE_DEVICE_ENTRY_SPLIT(ID, T, P, N, SET, PREP)                                      \
  {ID,                    N,                          sizeof(T),       P##_default,         \
   P##_clamp,             P##_init_v,                 SET,             P##_note_on_v,       \
   P##_note_off_v,        P##_sustain_v,              P##_expression_v, P##_release_matching_v, \
   P##_held_v,            P##_cut_v,                  P##_set_voice_limit_v, P##_share_clock_v, \
   P##_oldest_v,          P##_fade_oldest_v,                                                \
   P##_set_tempo_v,       P##_render_v,               P##_active_v,    P##_fading_v,        \
   P##_stolen_v,          PREP,                       P##_sustained_v, P##_voices_added_v,     \
   P##_voices_kept_v}

LE_DEVICE_FUNCTIONS(le_drift, le_drift)
LE_DEVICE_FUNCTIONS_BASE(le_operator, le_operator)
LE_DEVICE_COUNTS(le_operator, le_operator)
/* Operator builds its user waves where the values are set, off the audio
 * thread, and the audio thread only takes them up. */
static void le_operator_prepare_values_v(void* d, const float* v) {
  le_operator_prepare_values((le_operator*)d, v);
}
static void le_operator_apply_values_v(void* d, const float* v) {
  le_operator_apply_values((le_operator*)d, v);
}
LE_DEVICE_FUNCTIONS(le_meld, le_meld)
LE_DEVICE_FUNCTIONS(le_analog, le_analog)
LE_DEVICE_FUNCTIONS(le_electric, le_electric)
LE_DEVICE_FUNCTIONS(le_tension, le_tension)
LE_DEVICE_FUNCTIONS(le_collision, le_collision)
LE_DEVICE_FUNCTIONS(le_wavetable, le_wavetable)
LE_DEVICE_FUNCTIONS(le_sampler, le_sampler)
LE_DEVICE_FUNCTIONS(le_impulse, le_impulse)
LE_DEVICE_FUNCTIONS(le_drum_sampler, le_drum_sampler)
/* A rack counts what its chains' instruments have. */
LE_DEVICE_FUNCTIONS_BASE(le_rack, le_rack)
static void le_rack_set_values_v(void* d, const float* v) { le_rack_set_values((le_rack*)d, v); }
static uint32_t le_rack_stolen_v(const void* d) { return le_rack_stolen((const le_rack*)d); }
static int32_t le_rack_sustained_v(const void* d) { return ((const le_rack*)d)->sustain_n > 0; }

const le_inst_device le_inst_devices[LE_INST_DEVICE_COUNT] = {
    LE_DEVICE_ENTRY(LE_INST_DEVICE_DRIFT, le_drift, le_drift, LE_DRIFT_PARAMS),
    LE_DEVICE_ENTRY_SPLIT(LE_INST_DEVICE_OPERATOR, le_operator, le_operator, LE_OPERATOR_PARAMS,
                          le_operator_apply_values_v, le_operator_prepare_values_v),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_MELD, le_meld, le_meld, LE_MELD_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_ANALOG, le_analog, le_analog, LE_ANALOG_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_ELECTRIC, le_electric, le_electric, LE_ELECTRIC_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_TENSION, le_tension, le_tension, LE_TENSION_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_COLLISION, le_collision, le_collision, LE_COLLISION_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_WAVETABLE, le_wavetable, le_wavetable, LE_WT_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_SAMPLER, le_sampler, le_sampler, LE_SAMPLER_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_IMPULSE, le_impulse, le_impulse, LE_IMPULSE_PARAMS),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_RACK, le_rack, le_rack, 0),
    LE_DEVICE_ENTRY(LE_INST_DEVICE_DRUM_SAMPLER, le_drum_sampler, le_drum_sampler,
                    LE_DRUM_SAMPLER_PARAMS),
};

_Static_assert((int)LE_DRIFT_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_OPERATOR_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_MELD_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_ANALOG_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_ELECTRIC_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_TENSION_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_COLLISION_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_WT_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_SAMPLER_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_IMPULSE_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS &&
                   (int)LE_DRUM_SAMPLER_PARAMS <= (int)LE_INST_DEVICE_MAX_PARAMS,
               "LE_INST_DEVICE_MAX_PARAMS holds every device's parameters");
_Static_assert(LE_INST_DEVICE_DRUM_SAMPLER - LE_INST_DEVICE_DRIFT + 1 == LE_INST_DEVICE_COUNT,
               "one table entry per device");

const le_inst_device* le_inst_device_find(int32_t id) {
  const int32_t i = id - LE_INST_DEVICE_DRIFT;
  return i >= 0 && i < LE_INST_DEVICE_COUNT ? &le_inst_devices[i] : NULL;
}

le_pad_samples* le_inst_device_pads(int32_t id, void* d) {
  if (d == NULL) return NULL;
  if (id == LE_INST_DEVICE_IMPULSE) return &((le_impulse*)d)->samples;
  if (id == LE_INST_DEVICE_DRUM_SAMPLER) return &((le_drum_sampler*)d)->samples;
  return NULL;
}

void le_inst_device_take_samples(int32_t id, void* d) {
  if (id == LE_INST_DEVICE_SAMPLER) le_sampler_take_samples((le_sampler*)d);
  if (id == LE_INST_DEVICE_IMPULSE) le_impulse_take_samples((le_impulse*)d);
  if (id == LE_INST_DEVICE_DRUM_SAMPLER) le_drum_sampler_take_samples((le_drum_sampler*)d);
}

void le_inst_device_collect_samples(int32_t id, void* d) {
  if (id == LE_INST_DEVICE_SAMPLER) le_sampler_collect((le_sampler*)d);
  le_pad_samples_collect(le_inst_device_pads(id, d));
}

LE_EXPORT int32_t le_inst_device_defaults(int32_t device, float* out,
                                          int32_t count) {
  const le_inst_device* dv = le_inst_device_find(device);
  if (dv == NULL || out == NULL || count != dv->params) return LE_ERR_INVALID;
  for (int32_t p = 0; p < count; ++p) out[p] = dv->def(p);
  return LE_OK;
}

size_t le_inst_device_prefault(const le_inst_device* dv) {
  /* Meld's Noise Loop buffers (`loops`, most of each le_meld) are left out:
   * a slot's are filled, and so faulted in, only when one of its
   * oscillators first plays Noise Loop. */
  if (dv->id == LE_INST_DEVICE_MELD) return offsetof(le_meld, loops);
  /* Wavetable's tables are written only when the app hands one over
   * (le_engine_set_instrument_wavetable). */
  if (dv->id == LE_INST_DEVICE_WAVETABLE) return offsetof(le_wavetable, tables);
  return dv->size;
}
