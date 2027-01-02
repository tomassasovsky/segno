/*
 * synth_voice.c — the instrument voice pool (#1197 Part 1). See synth_voice.h.
 *
 * Voice models follow the accepted prototype's synthVoice
 * (segno-design docs/design/instrument-runtime.js):
 *   - melodic: the patch wave at the note, a second partial at `ratio` (sine
 *     for sine patches, else triangle) whose level follows the character,
 *     a third partial at 4x for organs, a 5.4x partial for bells; a low-pass
 *     at 180 * 70^(brightness/100) Hz; a linear attack (8 ms, or the attack
 *     parameter for Synths and Strings) to 0.5 * velocity, then an
 *     exponential fall to `level` of that (transient patches, over the decay)
 *     or to 0.8 of it (over 0.4 s); a 5 Hz LFO (5.8 for organs) driving
 *     vibrato (Strings) and tremolo (organ rotary, Percussion tremolo);
 *   - drums: GM 35/36 kick (sine 135 -> 47 Hz, or 180 -> 38 Hz electronic,
 *     over half the hit), 38/40 snare and 42/44 closed hat (noise plus a
 *     triangle, high-passed), 39 clap (band-passed noise struck four times in
 *     a row, as a few people clap); an exponential fall to 1e-4 over the hit,
 *     then the voice ends. Drums ignore note-off for their sound: a released
 *     hit rings on, and only a strike while the pad is still down replaces
 *     it. Their level is the prototype's times LE_SYNTH_DRUM_HEADROOM, so one
 *     hit stays under full scale.
 * The release falls exponentially with a time constant of release / 5 toward
 * a point just below zero, so it reaches exactly zero at the release time and
 * the voice ends there: no tail to cut, no click.
 */
#include "synth_voice.h"

#include <math.h>
#include <string.h>

#define LE_SYNTH_PI 3.14159265358979f
/* The prototype's drum level puts a single electronic snare at 1.15 of full
 * scale; this keeps every single hit below it (0.98 at most) with the same
 * balance between the pieces. */
#define LE_SYNTH_DRUM_HEADROOM 0.85f
/* A clap: short strikes this far apart, each falling to LE_SYNTH_CLAP_DIP of
 * its start, then the last one, which rings for the rest of the hit. */
#define LE_SYNTH_CLAP_STRIKES 3
#define LE_SYNTH_CLAP_GAP 0.011f /* three fit in the shortest hit, 0.104 s */
#define LE_SYNTH_CLAP_DIP 0.08f
#define LE_SYNTH_CLAP_Q 1.3f
#define LE_SYNTH_CLAP_GAIN 2.2f

enum {
  LE_SYNTH_VOICE_FREE = 0,
  LE_SYNTH_VOICE_HELD = 1,
  LE_SYNTH_VOICE_RELEASED = 2,
  LE_SYNTH_VOICE_FADING = 3,
  LE_SYNTH_VOICE_SUSTAINED = 4, /* released, held on by sustain */
};

enum {
  STAGE_ATTACK = 0,
  STAGE_DECAY = 1,
  STAGE_SUSTAIN = 2,
  STAGE_RELEASE = 3,
};

enum {
  LE_SYNTH_DRUM_KICK = 1,
  LE_SYNTH_DRUM_SNARE = 2,
  LE_SYNTH_DRUM_HAT = 3,
  LE_SYNTH_DRUM_CLAP = 4,
};

/* What each family parameter does in the voice. -1: the family has none and
 * the prototype's fallback applies. */
enum {
  R_BRIGHT,
  R_CHARACTER,
  R_PUNCH,
  R_VIBRATO,
  R_TREMOLO,
  R_DECAY,
  R_RELEASE,
  R_ATTACK,
  R_BODY,
  R_COUNT
};

static const int8_t k_roles[LE_SYNTH_FAMILIES][R_COUNT] = {
    /*            bright char punch vib trem decay rel att body */
    /* Keys */ {0, 2, -1, -1, -1, 1, -1, -1, -1},
    /* Organs */ {-1, 0, -1, -1, 1, -1, 2, -1, -1},
    /* Synths */ {0, -1, -1, -1, -1, -1, 2, 1, -1},
    /* Bass */ {0, -1, 1, -1, -1, -1, 2, -1, -1},
    /* Strings */ {0, -1, -1, 2, -1, -1, -1, 1, -1},
    /* Drums */ {0, -1, -1, -1, -1, 1, -1, -1, 2},
    /* Percussion */ {0, 0, -1, -1, 2, 1, -1, -1, -1},
};

static float role(const float* params, int32_t family, int32_t r,
                  float fallback) {
  const int32_t i = k_roles[family][r];
  return i < 0 ? fallback : params[i];
}

/* The prototype's decay/release and attack mappings (synth_patch.c). */
static float seconds_of(float v) { return 0.08f + v / 100.0f * 2.4f; }
static float attack_of(float v) { return 0.008f + v / 100.0f * 0.9f; }

static int32_t frames_of(float seconds, int32_t sr) {
  const int32_t n = (int32_t)(seconds * (float)sr + 0.5f);
  return n < 1 ? 1 : n;
}

static float sine_at(const le_synth* s, float phase) {
  const float x = phase * (float)LE_SYNTH_SINE_SIZE;
  int32_t i = (int32_t)x;
  if (i >= LE_SYNTH_SINE_SIZE) i = LE_SYNTH_SINE_SIZE - 1;
  const float f = x - (float)i;
  return s->sine[i] + f * (s->sine[i + 1] - s->sine[i]);
}

static float blep(float t, float dt) {
  if (t < dt) {
    t /= dt;
    return t + t - t * t - 1.0f;
  }
  if (t > 1.0f - dt) {
    t = (t - 1.0f) / dt;
    return t * t + t + t + 1.0f;
  }
  return 0.0f;
}

static float osc(const le_synth* s, le_synth_voice* v, int32_t p) {
  const float t = v->phase[p];
  const float dt = v->inc[p];
  switch (v->wave[p]) {
    case LE_SYNTH_WAVE_SINE:
      return sine_at(s, t);
    case LE_SYNTH_WAVE_TRIANGLE:
      return 1.0f - 4.0f * fabsf(t - 0.5f);
    case LE_SYNTH_WAVE_SAW:
      return 2.0f * t - 1.0f - blep(t, dt);
    case LE_SYNTH_WAVE_SQUARE: {
      float t2 = t + 0.5f;
      if (t2 >= 1.0f) t2 -= 1.0f;
      return (t < 0.5f ? 1.0f : -1.0f) + blep(t, dt) - blep(t2, dt);
    }
    default: {
      uint32_t x = v->noise;
      x ^= x << 13;
      x ^= x >> 17;
      x ^= x << 5;
      v->noise = x;
      return (float)(x >> 8) / 8388608.0f - 1.0f;
    }
  }
}

static const float* inst_params(const le_synth* s, const le_synth_voice* v) {
  return s->inst[v->inst].params;
}

/* Control-rate update: pitch modulation, partial levels, filter, tremolo.
 * `start` places the amplitude at its target instead of ramping to it. */
static void voice_ctrl(const le_synth* s, le_synth_voice* v, int start) {
  const le_synth_patch* p = le_synth_patch_at(v->patch);
  const int32_t fam = p->family;
  const float* prm = inst_params(s, v);
  const float sr = (float)s->sample_rate;

  const float lfo = sine_at(s, v->lfo_phase);
  v->lfo_phase += (fam == LE_SYNTH_ORGANS ? 5.8f : 5.0f) *
                  (float)LE_SYNTH_CTRL_FRAMES / sr;
  if (v->lfo_phase >= 1.0f) v->lfo_phase -= 1.0f;

  const le_synth_instrument* in = &s->inst[v->inst];
  if (!v->drum) {
    /* bend: two semitones; modulation: 45 cents of LFO vibrato on top of the
     * family's own (instrument-runtime.js update()) */
    const float cents = in->bend * 200.0f +
                        lfo * (in->mod * 45.0f +
                               role(prm, fam, R_VIBRATO, 0.0f) * 0.35f);
    const float pm = exp2f(cents / 1200.0f);
    const float character = role(prm, fam, R_CHARACTER, 35.0f) / 100.0f;
    v->gain[0] = 0.62f;
    v->gain[1] = 0.03f + character * 0.34f;
    if (fam == LE_SYNTH_ORGANS) v->gain[2] = character * 0.22f;
    if (p->extra_partial) v->gain[v->partials - 1] = 0.12f;
    for (int32_t i = 0; i < v->partials; ++i) {
      v->inc[i] = v->hz * v->mult[i] * pm / sr;
      if (v->inc[i] >= 0.45f) { /* at or above Nyquist: silent */
        v->inc[i] = 0.0f;
        v->gain[i] = 0.0f;
      }
    }
  }

  const float bright = role(prm, fam, R_BRIGHT, 65.0f);
  float fc;
  if (v->drum == LE_SYNTH_DRUM_CLAP) {
    fc = 700.0f + bright * 8.0f;
  } else if (v->drum && v->drum != LE_SYNTH_DRUM_KICK) {
    fc = 300.0f + bright * (v->drum == LE_SYNTH_DRUM_HAT ? 85.0f : 22.0f);
  } else {
    fc = 180.0f * powf(70.0f, bright / 100.0f);
  }
  if (fc > 19000.0f) fc = 19000.0f;
  if (fc > 0.45f * sr) fc = 0.45f * sr;
  const float q = fam == LE_SYNTH_BASS
                      ? 0.7f + role(prm, fam, R_PUNCH, 0.0f) / 24.0f
                  : v->drum == LE_SYNTH_DRUM_CLAP ? LE_SYNTH_CLAP_Q
                                                  : p->resonance;
  const float g = tanf(LE_SYNTH_PI * fc / sr);
  v->k = 1.0f / q;
  v->a1 = 1.0f / (1.0f + g * (g + v->k));
  v->a2 = g * v->a1;
  v->a3 = g * v->a2;

  const float target = 1.0f + in->pressure * 0.25f +
                       lfo * role(prm, fam, R_TREMOLO, 0.0f) / 100.0f * 0.25f;
  if (start) {
    v->amp = target;
    v->amp_step = 0.0f;
  } else {
    v->amp_step = (target - v->amp) / (float)LE_SYNTH_CTRL_FRAMES;
  }
}

/* Renders n frames of one voice into out (NULL: advance only). Returns 0 when
 * the voice ended. */
static int voice_run(const le_synth* s, le_synth_voice* v, float* out,
                     int32_t n) {
  const float inv_sr = 1.0f / (float)s->sample_rate;
  for (int32_t f = 0; f < n; ++f) {
    if (v->sweep_left > 0) {
      v->hz *= v->sweep_mul;
      v->sweep_left--;
      v->inc[0] = v->hz * inv_sr;
    }
    float x = 0.0f;
    for (int32_t p = 0; p < v->partials; ++p) {
      x += v->gain[p] * osc(s, v, p);
      v->phase[p] += v->inc[p];
      if (v->phase[p] >= 1.0f) v->phase[p] -= 1.0f;
    }
    const float v3 = x - v->ic2;
    const float v1 = v->a1 * v->ic1 + v->a2 * v3;
    const float v2 = v->ic2 + v->a2 * v->ic1 + v->a3 * v3;
    v->ic1 = 2.0f * v1 - v->ic1;
    v->ic2 = 2.0f * v2 - v->ic2;
    const float y = v->highpass   ? x - v->k * v1 - v2
                    : v->bandpass ? v->k * v1
                                  : v2;

    int ended = 0;
    switch (v->stage) {
      case STAGE_ATTACK:
        v->env += v->att_step;
        if (--v->att_left <= 0) {
          v->env = v->peak;
          v->stage = STAGE_DECAY;
        }
        break;
      case STAGE_DECAY:
        v->env *= v->dec_mul;
        if (--v->dec_left <= 0 && v->bursts_left > 0) {
          /* one that fades out falls on: a strike would bring it back */
          if (v->state != LE_SYNTH_VOICE_FADING) v->env = v->peak;
          if (--v->bursts_left > 0) {
            v->dec_left = v->burst_frames;
          } else {
            v->dec_left = v->tail_left;
            v->dec_mul = v->tail_mul;
          }
        } else if (v->dec_left <= 0) {
          v->env = v->dec_target;
          v->stage = STAGE_SUSTAIN;
          if (v->drum) ended = 1;
        }
        break;
      case STAGE_RELEASE:
        v->env = -v->rel_floor + (v->env + v->rel_floor) * v->rel_k;
        if (v->env <= 0.0f) {
          v->env = 0.0f;
          ended = 1;
        }
        break;
      default:
        break;
    }
    float o = y * v->env * v->amp;
    v->amp += v->amp_step;
    if (v->state == LE_SYNTH_VOICE_FADING) {
      o *= v->fade;
      v->fade -= v->fade_step;
      /* half a step of slack: rounding must not leave a 1e-7 tail sample */
      if (v->fade <= 0.5f * v->fade_step) ended = 1;
    }
    if (out != NULL) out[f] += o;
    if (ended) {
      v->state = LE_SYNTH_VOICE_FREE;
      return 0;
    }
  }
  return 1;
}

static float fade_step(const le_synth* s) {
  return 1000.0f / ((float)LE_SYNTH_FADE_MS * (float)s->sample_rate);
}

static uint32_t held_bucket(uint32_t origin) {
  return (origin * 2654435761u) >> 24; /* 0..255 */
}

/* Recounts every bucket exactly from the voices. */
static void recount_held(le_synth* s) {
  memset(s->held_hint, 0, sizeof(s->held_hint));
  for (int32_t i = 0; i < s->voice_count; ++i) {
    const le_synth_voice* v = &s->voices[i];
    if (v->state == LE_SYNTH_VOICE_HELD) s->held_hint[held_bucket(v->origin)]++;
  }
}

static int sounding(const le_synth_voice* v) {
  return v->state == LE_SYNTH_VOICE_HELD ||
         v->state == LE_SYNTH_VOICE_RELEASED ||
         v->state == LE_SYNTH_VOICE_SUSTAINED;
}

/* The released class for stealing: released or held on only by sustain. */
static int released_class(const le_synth_voice* v) {
  return v->state == LE_SYNTH_VOICE_RELEASED ||
         v->state == LE_SYNTH_VOICE_SUSTAINED;
}

/* Fades main voice `v` out where it is (Cut, patch change, voice limit). */
static void fade_in_place(const le_synth* s, le_synth_voice* v) {
  v->state = LE_SYNTH_VOICE_FADING;
  v->fade = 1.0f;
  v->fade_step = fade_step(s);
  v->amp_step = 0.0f;
}

/* Moves main voice `v` into a fade slot (or overwrites the most finished
 * fade when all are busy) and frees its main slot. */
static void fade_out(le_synth* s, le_synth_voice* v) {
  le_synth_voice* slot = NULL;
  for (int32_t i = 0; i < LE_SYNTH_FADE_SLOTS; ++i) {
    if (s->fades[i].state == LE_SYNTH_VOICE_FREE) {
      slot = &s->fades[i];
      break;
    }
  }
  if (slot == NULL) {
    slot = &s->fades[0];
    for (int32_t i = 1; i < LE_SYNTH_FADE_SLOTS; ++i) {
      if (s->fades[i].fade < slot->fade) slot = &s->fades[i];
    }
    s->stolen_hard++;
  }
  *slot = *v;
  slot->state = LE_SYNTH_VOICE_FADING;
  slot->fade = 1.0f;
  slot->fade_step = fade_step(s);
  slot->amp_step = 0.0f;
  v->state = LE_SYNTH_VOICE_FREE;
}

static le_synth_voice* oldest(le_synth* s, int32_t state, int32_t inst) {
  le_synth_voice* best = NULL;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    le_synth_voice* v = &s->voices[i];
    const int match = state == LE_SYNTH_VOICE_RELEASED ? released_class(v)
                                                        : v->state == state;
    if (!match || (inst >= 0 && v->inst != inst)) continue;
    if (best == NULL || v->serial < best->serial) best = v;
  }
  return best;
}

/* The stealing order: the oldest released (or sustained) voice of `inst`,
 * then of any instrument, then the oldest held voice of `inst`, then of
 * any. */
static le_synth_voice* victim(le_synth* s, int32_t inst) {
  le_synth_voice* v = oldest(s, LE_SYNTH_VOICE_RELEASED, inst);
  if (v == NULL) v = oldest(s, LE_SYNTH_VOICE_RELEASED, -1);
  if (v == NULL) v = oldest(s, LE_SYNTH_VOICE_HELD, inst);
  if (v == NULL) v = oldest(s, LE_SYNTH_VOICE_HELD, -1);
  return v;
}

/* A main slot for a new note on `inst`. Under the voice limit: a free slot,
 * else the most finished in-place fade (cut short, counted). At the limit:
 * the stealing victim, moved to a fade slot. */
static le_synth_voice* take_slot(le_synth* s, int32_t inst) {
  if (le_synth_active(s, -1) < s->voice_limit) {
    le_synth_voice* fading = NULL;
    for (int32_t i = 0; i < s->voice_count; ++i) {
      le_synth_voice* v = &s->voices[i];
      if (v->state == LE_SYNTH_VOICE_FREE) return v;
      if (v->state == LE_SYNTH_VOICE_FADING &&
          (fading == NULL || v->fade < fading->fade)) {
        fading = v;
      }
    }
    if (fading != NULL) {
      fading->state = LE_SYNTH_VOICE_FREE;
      s->stolen_hard++;
      return fading;
    }
  }
  le_synth_voice* v = victim(s, inst);
  fade_out(s, v);
  s->stolen++;
  return v;
}

static int32_t drum_kind(int32_t note) {
  switch (note) {
    case 35:
    case 36:
      return LE_SYNTH_DRUM_KICK;
    case 38:
    case 40:
      return LE_SYNTH_DRUM_SNARE;
    case 39:
      return LE_SYNTH_DRUM_CLAP;
    case 42:
    case 44:
      return LE_SYNTH_DRUM_HAT;
    default:
      return 0;
  }
}

int32_t le_synth_init(le_synth* s, int32_t sample_rate, int32_t voices,
                      uint32_t seed) {
  if (s == NULL || sample_rate <= 0 || voices < 1 ||
      voices > LE_SYNTH_MAX_VOICES) {
    return -1;
  }
  memset(s, 0, sizeof(*s));
  s->sample_rate = sample_rate;
  s->voice_count = voices;
  s->voice_limit = voices;
  s->seed = seed;
  for (int32_t i = 0; i <= LE_SYNTH_SINE_SIZE; ++i) {
    s->sine[i] = (float)sin(2.0 * 3.14159265358979323846 * (double)i /
                            (double)LE_SYNTH_SINE_SIZE);
  }
  for (int32_t n = 0; n < 128; ++n) {
    s->note_hz[n] = (float)(440.0 * pow(2.0, ((double)n - 69.0) / 12.0));
  }
  for (int32_t i = 0; i < LE_SYNTH_MAX_INSTRUMENTS; ++i) s->inst[i].patch = -1;
  return 0;
}

int32_t le_synth_set_instrument(le_synth* s, int32_t inst, int32_t patch) {
  if (s == NULL || inst < 0 || inst >= LE_SYNTH_MAX_INSTRUMENTS) return -1;
  const le_synth_patch* p = NULL;
  if (patch >= 0) {
    p = le_synth_patch_at(patch);
    if (p == NULL) return -1;
  } else {
    patch = -1;
  }
  if (s->inst[inst].patch != patch) {
    for (int32_t i = 0; i < s->voice_count; ++i) {
      le_synth_voice* v = &s->voices[i];
      if (sounding(v) && v->inst == inst) fade_in_place(s, v);
    }
    /* a new sound starts with no sustain and neutral expression */
    s->inst[inst].sustain_n = 0;
    s->inst[inst].bend = s->inst[inst].mod = s->inst[inst].pressure = 0.0f;
  }
  s->inst[inst].patch = patch;
  for (int32_t i = 0; i < LE_SYNTH_FAMILY_PARAMS; ++i) {
    s->inst[inst].params[i] = p != NULL ? p->defaults[i] : 0.0f;
  }
  return 0;
}

int32_t le_synth_set_param(le_synth* s, int32_t inst, int32_t index, float v) {
  if (s == NULL || inst < 0 || inst >= LE_SYNTH_MAX_INSTRUMENTS || index < 0 ||
      index >= LE_SYNTH_FAMILY_PARAMS || s->inst[inst].patch < 0 || v != v) {
    return -1;
  }
  if (v < 0.0f) v = 0.0f;
  if (v > 100.0f) v = 100.0f;
  s->inst[inst].params[index] = v;
  return 0;
}

static int32_t note_on(le_synth* s, int32_t inst, uint32_t origin,
                       int32_t note, int32_t velocity, int restrike);

int32_t le_synth_note_on(le_synth* s, int32_t inst, uint32_t origin,
                         int32_t note, int32_t velocity) {
  return note_on(s, inst, origin, note, velocity, 1);
}

int32_t le_synth_note_on_chord(le_synth* s, int32_t inst, uint32_t origin,
                               int32_t note, int32_t velocity) {
  return note_on(s, inst, origin, note, velocity, 0);
}

/* Whether `note` sounds on patch `p`: a drum kit has no sound on some keys.
 * `drum`: which, 0 for no kit. */
static int patch_plays(const le_synth_patch* p, int32_t note, int32_t* drum) {
  *drum = p != NULL && p->family == LE_SYNTH_DRUMS ? drum_kind(note) : 0;
  return p != NULL && (p->family != LE_SYNTH_DRUMS || *drum != 0);
}

int32_t le_synth_voices_added(const le_synth* s, int32_t inst, int32_t note) {
  int32_t drum;
  return patch_plays(le_synth_patch_at(s->inst[inst].patch), note, &drum);
}

static int32_t note_on(le_synth* s, int32_t inst, uint32_t origin,
                       int32_t note, int32_t velocity, int restrike) {
  if (s == NULL || inst < 0 || inst >= LE_SYNTH_MAX_INSTRUMENTS || note < 0 ||
      note > 127 || velocity < 1 || velocity > 127) {
    return -1;
  }
  const int32_t patch = s->inst[inst].patch;
  const le_synth_patch* p = le_synth_patch_at(patch);
  int32_t drum;
  if (!patch_plays(p, note, &drum)) return -1;

  /* A repeated strike from the same origin replaces its held voice (a
   * sustained one rings on: repeated strikes under sustain stay distinct). */
  for (int32_t i = 0; restrike && i < s->voice_count; ++i) {
    le_synth_voice* v = &s->voices[i];
    if (v->state == LE_SYNTH_VOICE_HELD && v->inst == inst &&
        v->origin == origin) {
      fade_out(s, v);
    }
  }

  le_synth_voice* v = take_slot(s, inst);
  memset(v, 0, sizeof(*v));
  v->state = LE_SYNTH_VOICE_HELD;
  /* saturating: without a render to recount (frames 0), a bucket must
   * never wrap back to zero */
  uint8_t* hint = &s->held_hint[held_bucket(origin)];
  if (*hint < UINT8_MAX) (*hint)++;
  v->inst = inst;
  v->patch = patch;
  v->note = note;
  v->origin = origin;
  v->serial = s->start_clock != NULL ? ++*s->start_clock : ++s->serial;
  v->velocity = (float)velocity / 127.0f;
  v->noise = s->seed ^ (uint32_t)(v->serial * 2654435761u);
  if (v->noise == 0) v->noise = 0x9e3779b9u;

  const float* prm = s->inst[inst].params;
  const int32_t fam = p->family;
  const int32_t sr = s->sample_rate;
  if (drum) {
    const float d = seconds_of(role(prm, fam, R_DECAY, 45.0f));
    const float body = role(prm, fam, R_BODY, 0.0f);
    float duration;
    v->drum = drum;
    if (drum == LE_SYNTH_DRUM_KICK) {
      duration = 0.15f + d * 0.55f;
      const float f0 = p->electronic ? 180.0f : 135.0f;
      const float f1 = p->electronic ? 38.0f : 47.0f;
      v->partials = 1;
      v->wave[0] = LE_SYNTH_WAVE_SINE;
      v->gain[0] = 0.8f;
      v->hz = f0;
      v->inc[0] = f0 / (float)sr;
      v->sweep_left = frames_of(duration * 0.5f, sr);
      v->sweep_mul = powf(f1 / f0, 1.0f / (float)v->sweep_left);
    } else if (drum == LE_SYNTH_DRUM_CLAP) {
      duration = 0.08f + d * 0.3f;
      v->partials = 1;
      v->wave[0] = LE_SYNTH_WAVE_NOISE;
      v->gain[0] = LE_SYNTH_CLAP_GAIN;
      v->bandpass = 1;
    } else {
      duration = drum == LE_SYNTH_DRUM_HAT ? 0.04f + d * 0.13f
                                           : 0.08f + d * 0.3f;
      v->partials = 2;
      v->wave[0] = LE_SYNTH_WAVE_NOISE;
      v->gain[0] = 1.0f;
      v->wave[1] = LE_SYNTH_WAVE_TRIANGLE;
      v->gain[1] = 0.1f + body / 250.0f;
      v->inc[1] = (drum == LE_SYNTH_DRUM_SNARE ? 180.0f : 320.0f) / (float)sr;
      v->highpass = 1;
    }
    const float g0 =
        (0.35f + body / 160.0f) * v->velocity * LE_SYNTH_DRUM_HEADROOM;
    v->stage = STAGE_DECAY;
    v->env = g0;
    v->dec_left = frames_of(duration, sr);
    v->dec_target = 0.0001f;
    v->dec_mul = powf(0.0001f / g0, 1.0f / (float)v->dec_left);
    if (drum == LE_SYNTH_DRUM_CLAP) {
      v->peak = g0;
      v->bursts_left = LE_SYNTH_CLAP_STRIKES;
      v->burst_frames = frames_of(LE_SYNTH_CLAP_GAP, sr);
      v->tail_left = v->dec_left - v->bursts_left * v->burst_frames;
      v->tail_mul = powf(0.0001f / g0, 1.0f / (float)v->tail_left);
      v->dec_left = v->burst_frames;
      v->dec_mul = powf(LE_SYNTH_CLAP_DIP, 1.0f / (float)v->burst_frames);
    }
  } else {
    v->hz = s->note_hz[note];
    v->partials = 2;
    v->wave[0] = p->wave;
    v->mult[0] = 1.0f;
    v->wave[1] = p->wave == LE_SYNTH_WAVE_SINE ? LE_SYNTH_WAVE_SINE
                                               : LE_SYNTH_WAVE_TRIANGLE;
    v->mult[1] = p->ratio;
    if (fam == LE_SYNTH_ORGANS) {
      v->wave[v->partials] = LE_SYNTH_WAVE_SINE;
      v->mult[v->partials++] = 4.0f;
    }
    if (p->extra_partial) {
      v->wave[v->partials] = LE_SYNTH_WAVE_SINE;
      v->mult[v->partials++] = 5.4f;
    }
    const float attack =
        (fam == LE_SYNTH_STRINGS || fam == LE_SYNTH_SYNTHS)
            ? attack_of(role(prm, fam, R_ATTACK, 0.0f))
            : 0.008f;
    v->peak = 0.5f * v->velocity;
    v->env = 0.0001f;
    v->stage = STAGE_ATTACK;
    v->att_left = frames_of(attack, sr);
    v->att_step = (v->peak - v->env) / (float)v->att_left;
    v->dec_target = v->peak * (p->transient ? p->level : 0.8f);
    v->dec_left = frames_of(
        p->transient ? seconds_of(role(prm, fam, R_DECAY, 45.0f)) : 0.4f, sr);
    v->dec_mul = powf(v->dec_target / v->peak, 1.0f / (float)v->dec_left);
  }
  voice_ctrl(s, v, 1);
  return 0;
}

/* Starts the release of held or sustained voice `v`. A drum hit rings to
 * its end whatever the pad does, but leaves the held set, so a released
 * pad's next strike overlaps it (instrument-runtime.js:200-207). */
static void start_release(le_synth* s, le_synth_voice* v) {
  if (v->drum) {
    v->state = LE_SYNTH_VOICE_RELEASED;
    return;
  }
  const le_synth_patch* p = le_synth_patch_at(v->patch);
  const float* prm = s->inst[v->inst].params;
  const float release = seconds_of(role(
      prm, p->family, R_RELEASE, role(prm, p->family, R_DECAY, 35.0f)));
  if (v->env <= 0.0f) {
    v->state = LE_SYNTH_VOICE_FREE;
    return;
  }
  /* Toward -floor with tau = release / 5: zero exactly at the release time
   * (floor / (env + floor) = e^-5). */
  const float tau = release / 5.0f;
  v->rel_k = expf(-1.0f / (tau * (float)s->sample_rate));
  v->rel_floor = v->env * 0.006783654f; /* e^-5 / (1 - e^-5) */
  v->stage = STAGE_RELEASE;
  v->state = LE_SYNTH_VOICE_RELEASED;
}

/* Releases the sustained voices of `inst` once nothing sustains it. */
static void release_sustained(le_synth* s, int32_t inst) {
  if (s->inst[inst].sustain_n > 0) return;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    le_synth_voice* v = &s->voices[i];
    if (v->state == LE_SYNTH_VOICE_SUSTAINED && v->inst == inst) {
      start_release(s, v);
    }
  }
}

void le_synth_note_off(le_synth* s, uint32_t origin) {
  if (s == NULL || s->held_hint[held_bucket(origin)] == 0) return;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    le_synth_voice* v = &s->voices[i];
    if (v->state != LE_SYNTH_VOICE_HELD || v->origin != origin) continue;
    if (!v->drum && s->inst[v->inst].sustain_n > 0) {
      v->state = LE_SYNTH_VOICE_SUSTAINED; /* rings on, envelope unchanged */
    } else {
      start_release(s, v);
    }
  }
}

static int sustain_index(const le_synth_instrument* in, uint32_t origin) {
  for (int32_t i = 0; i < in->sustain_n; ++i) {
    if (in->sustain[i] == origin) return i;
  }
  return -1;
}

static void sustain_remove(le_synth* s, int32_t inst, uint32_t origin) {
  le_synth_instrument* in = &s->inst[inst];
  const int i = sustain_index(in, origin);
  if (i < 0) return;
  in->sustain[i] = in->sustain[--in->sustain_n];
  release_sustained(s, inst);
}

int32_t le_synth_sustain(le_synth* s, int32_t inst, uint32_t origin, int on) {
  if (s == NULL || inst < 0 || inst >= LE_SYNTH_MAX_INSTRUMENTS) return -1;
  le_synth_instrument* in = &s->inst[inst];
  const le_synth_patch* p = le_synth_patch_at(in->patch);
  if (p == NULL || p->family == LE_SYNTH_DRUMS) return 0; /* drums ignore it */
  if (!on) {
    sustain_remove(s, inst, origin);
    return 0;
  }
  if (sustain_index(in, origin) >= 0) return 0;
  if (in->sustain_n >= LE_SYNTH_SUSTAIN_MAX) {
    s->sustain_refused++;
    return -1;
  }
  in->sustain[in->sustain_n++] = origin;
  s->sustain_hint = 1;
  return 0;
}

void le_synth_sustain_off(le_synth* s, uint32_t origin) {
  if (s == NULL || !s->sustain_hint) return;
  s->sustain_hint = 0;
  for (int32_t k = 0; k < LE_SYNTH_MAX_INSTRUMENTS; ++k) {
    if (s->inst[k].sustain_n > 0) sustain_remove(s, k, origin);
    if (s->inst[k].sustain_n > 0) s->sustain_hint = 1;
  }
}

void le_synth_expression(le_synth* s, int32_t inst, int32_t kind, float value) {
  if (s == NULL || inst < 0 || inst >= LE_SYNTH_MAX_INSTRUMENTS || value != value) {
    return;
  }
  le_synth_instrument* in = &s->inst[inst];
  const float lo = kind == LE_SYNTH_BEND ? -1.0f : 0.0f;
  if (value < lo) value = lo;
  if (value > 1.0f) value = 1.0f;
  if (kind == LE_SYNTH_BEND) in->bend = value;
  else if (kind == LE_SYNTH_MOD) in->mod = value;
  else if (kind == LE_SYNTH_PRESSURE) in->pressure = value;
}

void le_synth_release_matching(le_synth* s, int32_t inst, uint32_t mask,
                               uint32_t value) {
  if (s == NULL) return;
  for (int32_t k = 0; k < LE_SYNTH_MAX_INSTRUMENTS; ++k) {
    if (inst >= 0 && k != inst) continue;
    le_synth_instrument* in = &s->inst[k];
    for (int32_t i = in->sustain_n - 1; i >= 0; --i) {
      if ((in->sustain[i] & mask) == value) in->sustain[i] = in->sustain[--in->sustain_n];
    }
  }
  for (int32_t i = 0; i < s->voice_count; ++i) {
    le_synth_voice* v = &s->voices[i];
    if (inst >= 0 && v->inst != inst) continue;
    const int held_on = !v->drum && s->inst[v->inst].sustain_n > 0;
    if (v->state == LE_SYNTH_VOICE_HELD && (v->origin & mask) == value) {
      /* its key is let go: sustain still holds it, as for a Note Off */
      if (held_on) {
        v->state = LE_SYNTH_VOICE_SUSTAINED;
      } else {
        start_release(s, v);
      }
    } else if (v->state == LE_SYNTH_VOICE_SUSTAINED && !held_on) {
      start_release(s, v); /* the matching sustain was all that held it */
    }
  }
}

int32_t le_synth_held(const le_synth* s, int32_t inst, uint32_t origin) {
  if (s == NULL || s->held_hint[held_bucket(origin)] == 0) return 0;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    const le_synth_voice* v = &s->voices[i];
    if (v->state == LE_SYNTH_VOICE_HELD && v->origin == origin &&
        (inst < 0 || v->inst == inst)) {
      return 1;
    }
  }
  return 0;
}

void le_synth_cut(le_synth* s, int32_t inst) {
  if (s == NULL) return;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    le_synth_voice* v = &s->voices[i];
    if (sounding(v) && (inst < 0 || v->inst == inst)) fade_in_place(s, v);
  }
  /* Cut all sound also lets go of every sustain and expression */
  for (int32_t k = 0; k < LE_SYNTH_MAX_INSTRUMENTS; ++k) {
    if (inst >= 0 && k != inst) continue;
    s->inst[k].sustain_n = 0;
    s->inst[k].bend = s->inst[k].mod = s->inst[k].pressure = 0.0f;
  }
}

int32_t le_synth_set_voice_limit(le_synth* s, int32_t limit) {
  if (s == NULL || limit < 1 || limit > s->voice_count) return -1;
  s->voice_limit = limit;
  while (le_synth_active(s, -1) > limit) fade_in_place(s, victim(s, -1));
  return 0;
}

void le_synth_share_clock(le_synth* s, uint64_t* clock) {
  if (s != NULL) s->start_clock = clock;
}

/* The index of the oldest sounding voice by start (only of the released
 * class when `released`), or -1. */
static int32_t oldest_sounding(const le_synth* s, int released) {
  int32_t best = -1;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    const le_synth_voice* v = &s->voices[i];
    if (!(released ? released_class(v) : sounding(v))) continue;
    if (best < 0 || v->serial < s->voices[best].serial) best = i;
  }
  return best;
}

uint64_t le_synth_oldest(const le_synth* s, int released) {
  if (s == NULL) return UINT64_MAX;
  const int32_t i = oldest_sounding(s, released);
  return i >= 0 ? s->voices[i].serial : UINT64_MAX;
}

int32_t le_synth_fade_oldest(le_synth* s, int released) {
  if (s == NULL) return 0;
  const int32_t i = oldest_sounding(s, released);
  if (i < 0) return 0;
  fade_in_place(s, &s->voices[i]);
  s->stolen++;
  return 1;
}

void le_synth_render(le_synth* s, float* const* bus, int32_t n_bus,
                     int32_t frames) {
  if (s == NULL) return;
  recount_held(s); /* every way out of HELD is settled here, once a block */
  if (frames <= 0) return;
  for (int32_t b = 0; b < n_bus; ++b) {
    if (bus != NULL && bus[b] != NULL) {
      memset(bus[b], 0, sizeof(float) * (size_t)frames);
    }
  }
  int32_t pos = 0;
  while (pos < frames) {
    if (s->ctrl_left <= 0) {
      for (int32_t i = 0; i < s->voice_count; ++i) {
        le_synth_voice* v = &s->voices[i];
        if (sounding(v)) {
          voice_ctrl(s, v, 0);
        }
      }
      s->ctrl_left = LE_SYNTH_CTRL_FRAMES;
    }
    int32_t n = frames - pos;
    if (n > s->ctrl_left) n = s->ctrl_left;
    for (int32_t i = 0; i < s->voice_count; ++i) {
      le_synth_voice* v = &s->voices[i];
      if (v->state == LE_SYNTH_VOICE_FREE) continue;
      float* out = (bus != NULL && v->inst < n_bus && bus[v->inst] != NULL)
                       ? bus[v->inst] + pos
                       : NULL;
      voice_run(s, v, out, n);
    }
    for (int32_t i = 0; i < LE_SYNTH_FADE_SLOTS; ++i) {
      le_synth_voice* v = &s->fades[i];
      if (v->state == LE_SYNTH_VOICE_FREE) continue;
      float* out = (bus != NULL && v->inst < n_bus && bus[v->inst] != NULL)
                       ? bus[v->inst] + pos
                       : NULL;
      voice_run(s, v, out, n);
    }
    s->ctrl_left -= n;
    pos += n;
  }
}

int32_t le_synth_active(const le_synth* s, int32_t inst) {
  if (s == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    const le_synth_voice* v = &s->voices[i];
    if (sounding(v) && (inst < 0 || v->inst == inst)) n++;
  }
  return n;
}

int32_t le_synth_fading(const le_synth* s) {
  if (s == NULL) return 0;
  int32_t n = 0;
  for (int32_t i = 0; i < LE_SYNTH_FADE_SLOTS; ++i) {
    if (s->fades[i].state != LE_SYNTH_VOICE_FREE) n++;
  }
  for (int32_t i = 0; i < s->voice_count; ++i) {
    if (s->voices[i].state == LE_SYNTH_VOICE_FADING) n++;
  }
  return n;
}

int32_t le_synth_has_origin(const le_synth* s, uint32_t origin) {
  if (s == NULL) return 0;
  for (int32_t i = 0; i < s->voice_count; ++i) {
    const le_synth_voice* v = &s->voices[i];
    if (sounding(v) && v->origin == origin) return 1;
  }
  return 0;
}
