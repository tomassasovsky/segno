/*
 * instrument_fx_beat_repeat.c — Beat Repeat after an instrument (SEG-109,
 * LE_INST_FX_BEAT_REPEAT in instrument_fx.h): every so many beats of the song
 * it records a slice of what it hears and plays it over and over. What it
 * does, it does at an event: the interval at a beat, the others a number of
 * frames ahead, a millisecond early to leave room for the fades. Without a
 * song to follow it counts on at the tempo by itself.
 */
#include "instrument_fx_dsp.h"

enum { BRP_IDLE = 0, BRP_REPEATS, BRP_HELD }; /* HELD: by LE_IFX_BRP_REPEAT */
enum { BRP_MIXED = 0, BRP_INSTEAD, BRP_ALONE };
enum { BRP_EACH_REPEAT = 4 }; /* of LE_IFX_BRP_VARIES */

enum {
  BRP_START = 0, /* a repetition, unless the dice say no */
  BRP_NEXT,      /* a repeat of the slice */
  BRP_STOP,
  BRP_FULL,      /* the slice */
  BRP_VARY,      /* the grid */
  BRP_FADED,     /* the slice's fade is over */
  BRP_MIXED_IN,  /* and the one between the sound and its repeats */
  BRP_TIMERS
};

/* Beats are told apart to this many a quarter note, and where the song is to
 * 4096. */
#define BRP_BEAT_PARTS 3843840.0
#define BRP_PLACES 4096.0
#define BRP_LONGEST 0.06666667014360428 /* minutes; a longer slice is halved */

typedef struct brp_timer {
  int on;
  int64_t at;
  uint32_t turn; /* of two at one frame, the one set first goes first */
} brp_timer;

typedef struct brp_voice {
  int on;
  uint64_t at, step; /* frames of the slice, times 2^32 */
  float level, gain, slope;
} brp_voice;

typedef struct beat_repeat {
  fx_glide v;
  float rate, fade; /* a millisecond's frames */
  double frame, per_beat;
  int fresh; /* nothing has run since it was made or cleared */
  /* where it is */
  int64_t now;
  double beat;
  int at_interval; /* the interval's own event runs: the beat is just that */
  double interval;
  int interval_on;
  brp_timer timer[BRP_TIMERS];
  uint32_t turn;
  /* what it does */
  int mode;
  int early;   /* the last START was set a fade early */
  int started; /* the next interval's repetition has begun already */
  int owed;    /* a repeat, which the next VARY plays */
  int32_t repeats, falls;
  int32_t next_grid;
  double slice, played; /* beats */
  uint32_t dice;
  float level, pace;
  /* the sound: the last seconds, then the slice */
  int32_t frames, write, late, heard;
  int32_t recorded, kept; /* so far, and at the most since it was cleared */
  int recording;
  brp_voice voice, leaving;
  int sounds, stopping;
  int wet, fading;
  float dry_gain, dry_slope, wet_gain, wet_slope;
  fx_biquad low, high;
  float low_z[2][4], high_z[2][4];
  float sound[]; /* the last seconds' two sides, then the slice's */
} beat_repeat;

static int32_t brp_frames(int32_t rate) { return (int32_t)((double)rate * 4.01 + 0.5); }

static size_t brp_size(int32_t rate) {
  return sizeof(beat_repeat) + sizeof(float) * 4 * (size_t)brp_frames(rate);
}

static float brp_default(int32_t p) {
  switch (p) {
    case LE_IFX_BRP_ON:
    case LE_IFX_BRP_CHANCE:
    case LE_IFX_BRP_VOLUME:
      return 1.0f;
    case LE_IFX_BRP_INTERVAL:
      return 5.0f;
    case LE_IFX_BRP_GATE:
      return 6.0f;
    case LE_IFX_BRP_GRID:
      return 7.0f;
    case LE_IFX_BRP_FILTER_FREQUENCY:
      return 1000.0f;
    case LE_IFX_BRP_FILTER_WIDTH:
      return 4.0f;
    default:
      return 0.0f;
  }
}

static float brp_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_BRP_CHANCE:
    case LE_IFX_BRP_DECAY:
    case LE_IFX_BRP_PITCH_DECAY:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_BRP_INTERVAL:
      return fx_choice(v, 7.0f);
    case LE_IFX_BRP_OFFSET:
    case LE_IFX_BRP_GRID:
      return fx_choice(v, 15.0f);
    case LE_IFX_BRP_GATE:
      return fx_choice(v, 18.0f);
    case LE_IFX_BRP_VARIATION:
      return fx_choice(v, 10.0f);
    case LE_IFX_BRP_VARIES:
      return fx_choice(v, 4.0f);
    case LE_IFX_BRP_PITCH:
      return fx_clamp(v, 0.0f, 12.0f);
    case LE_IFX_BRP_MIX:
      return fx_choice(v, 2.0f);
    case LE_IFX_BRP_VOLUME:
      return fx_clamp(v, 0.00031622799f, 1.99526238f);
    case LE_IFX_BRP_FILTER_FREQUENCY:
      return fx_clamp(v, 50.0f, 18000.0f);
    case LE_IFX_BRP_FILTER_WIDTH:
      return fx_clamp(v, 0.5f, 9.0f);
    default:
      return fx_switch(v);
  }
}

static int brp_jumps(int32_t p) {
  return p != LE_IFX_BRP_VOLUME && p != LE_IFX_BRP_FILTER_FREQUENCY && p != LE_IFX_BRP_FILTER_WIDTH;
}

/* ---- beats ---- */

static double brp_round(double x) {
  const double sign = x < 0.0 ? -1.0 : 1.0;
  const double parts = fabs(fma(sign * 2.6015651015651016e-07, 0.5, x)) * BRP_BEAT_PARTS;
  return sign * (floor(parts) / BRP_BEAT_PARTS);
}

/* The line of a grid at or after `at`, or at or before it. */
static double brp_after(double at, double grid) { return brp_round(ceil(at / grid) * grid); }
static double brp_before(double at, double grid) { return brp_round(floor(at / grid) * grid); }

static double brp_place(const beat_repeat* d) {
  const double at = brp_round(d->at_interval ? d->interval : d->beat);
  return brp_round(round(at * BRP_PLACES) / BRP_PLACES);
}

static double brp_interval(const beat_repeat* d) {
  return (double)(1 << (int)d->v.now[LE_IFX_BRP_INTERVAL]) * 0.125;
}

static double brp_offset(const beat_repeat* d) {
  return fmod((double)d->v.now[LE_IFX_BRP_OFFSET] * 0.25, brp_interval(d));
}

static double brp_gate(float index) {
  return index < 16.0f ? (double)(index + 1.0f) * 0.25 : (double)(index - 14.0f) * 4.0;
}

/* The slices of the grid, in beats; without triplets the next one up. */
static double brp_grid(const beat_repeat* d, int32_t i) {
  static const double kGrid[16] = {1.0 / 64, 1.0 / 32, 1.0 / 24, 1.0 / 16, 1.0 / 12, 1.0 / 8,
                                   1.0 / 6,  1.0 / 4,  1.0 / 3,  1.0 / 2,  3.0 / 4,  1.0,
                                   3.0 / 2,  2.0,      3.0,      4.0};
  const int triplet = i > 3 && i % 2 == 0;
  return kGrid[triplet && d->v.now[LE_IFX_BRP_NO_TRIPLETS] != 0.0f ? i + 1 : i];
}

/* The part of a slice that fits in what it can record. */
static double brp_fit(const beat_repeat* d, double slice) {
  const double minutes = d->frame * (double)d->rate * 60.0; /* beats in one */
  while (slice / minutes > BRP_LONGEST) slice *= 0.5;
  return slice;
}

/* ---- events ---- */

static void brp_set(beat_repeat* d, int t, int64_t frames) {
  d->timer[t] = (brp_timer){1, d->now + (frames > 0 ? frames : 0), d->turn++};
}

/* In so many beats: a fade early, where there is time. Whether there was. */
static int brp_in(beat_repeat* d, int t, double beats) {
  double frames = beats * d->per_beat;
  const int early = frames > (double)(d->fade + d->fade);
  if (early) frames -= (double)d->fade;
  brp_set(d, t, (int64_t)frames);
  return early;
}

/* Whether an event comes before a slice could fade in and out. */
static int brp_near(const beat_repeat* d, int t) {
  return d->timer[t].on && (float)(d->timer[t].at - d->now) < d->fade + d->fade;
}

static void brp_wait(beat_repeat* d, double more) {
  d->interval = brp_round(brp_after(brp_place(d), brp_interval(d)) + more);
  d->interval_on = 1;
}

/* ---- the slice ---- */

static void brp_sound(beat_repeat* d, int on) {
  if (d->sounds == on) return;
  d->sounds = on;
  memset(d->low_z, 0, sizeof(d->low_z));
  memset(d->high_z, 0, sizeof(d->high_z));
}

/* From the sound itself to its repeats, or back. */
static void brp_mix(beat_repeat* d, int wet) {
  if (d->wet == wet) return;
  const int mix = (int)d->v.now[LE_IFX_BRP_MIX];
  d->wet = wet;
  d->fading = 1;
  d->wet_gain = 1.0f;
  d->wet_slope = wet ? 0.0f : -1.0f / d->fade;
  d->dry_gain = mix == BRP_MIXED || (wet && mix == BRP_INSTEAD) ? 1.0f : 0.0f;
  d->dry_slope = mix != BRP_INSTEAD ? 0.0f : wet ? -1.0f / d->fade : 1.0f / d->fade;
  brp_set(d, BRP_MIXED_IN, (int64_t)d->fade);
}

static void brp_play(beat_repeat* d) {
  const double pace = (double)d->pace;
  const int32_t frames = (int32_t)((double)(int32_t)d->fade / pace);
  d->leaving = d->voice;
  d->leaving.gain = d->leaving.level;
  d->leaving.slope = -d->leaving.level / (float)frames;
  d->voice = (brp_voice){.on = 1,
                         .step = (uint64_t)(pace * 4294967296.0),
                         .level = d->level,
                         .slope = d->level / (float)frames};
  d->stopping = 0;
  brp_set(d, BRP_FADED, frames);
  brp_sound(d, 1);
}

static void brp_stop(beat_repeat* d) {
  if (d->mode == BRP_IDLE) return;
  d->mode = BRP_IDLE;
  if (d->voice.on && !d->stopping) {
    const int32_t frames = (int32_t)d->fade;
    d->leaving.on = 0;
    d->voice.gain = d->voice.level;
    d->voice.slope = -d->voice.level / (float)frames;
    d->stopping = 1;
    brp_set(d, BRP_FADED, frames);
  }
  brp_mix(d, 0);
  d->recording = 0;
  for (int t = BRP_NEXT; t <= BRP_VARY; ++t) d->timer[t].on = 0;
}

static void brp_level(beat_repeat* d) {
  const float decay = d->v.now[LE_IFX_BRP_DECAY];
  const float e = decay * decay * -10.0f * (float)d->played;
  d->level = e <= -27.631f ? 0.0f : le_expf(e);
}

static void brp_pace(beat_repeat* d) {
  const float fall = le_powf(d->v.now[LE_IFX_BRP_PITCH_DECAY] * -0.1f + 1.0f, (float)d->falls);
  d->pace = le_exp2f(d->v.now[LE_IFX_BRP_PITCH] / -12.0f) * fmaxf(fall, 0.001f);
}

static int32_t brp_draw_grid(beat_repeat* d) {
  const int32_t range = (int32_t)d->v.now[LE_IFX_BRP_VARIATION];
  const float at = fmaf((fx_white(&d->dice) + 1.0f) * 0.5f, (float)range, 0.5f);
  const int32_t i = (int32_t)d->v.now[LE_IFX_BRP_GRID] - range / 2 + (int32_t)at;
  return i < 0 ? 0 : i > 15 ? 15 : i;
}

/* The beats from a line of the slices' grid to the next. */
static double brp_until_next(const beat_repeat* d, double at) {
  const double slice = brp_fit(d, d->slice);
  return brp_after(at, slice) - at + slice;
}

/* The grid it moves to, and when: `from` is the first repeat that may have it,
 * where it moves with them. */
static void brp_plan(beat_repeat* d, double from) {
  const double at = brp_place(d);
  const int varies = (int)d->v.now[LE_IFX_BRP_VARIES];
  d->next_grid = brp_draw_grid(d);
  if (varies != BRP_EACH_REPEAT) {
    const double every = 1.0 / (double)(1 << (varies - 1));
    (void)brp_in(d, BRP_VARY, brp_after(at, every) - at + every);
    return;
  }
  (void)brp_in(d, BRP_VARY, brp_after(from, brp_fit(d, brp_grid(d, d->next_grid))) - at);
}

static int brp_plans(const beat_repeat* d) {
  return d->v.now[LE_IFX_BRP_VARIATION] != 0.0f && d->v.now[LE_IFX_BRP_VARIES] != 0.0f &&
         !brp_near(d, BRP_STOP);
}

static void brp_begin(beat_repeat* d, int mode) {
  brp_stop(d);
  d->mode = mode;
  d->owed = 0;
  d->repeats = d->falls = 0;
  d->played = 0.0;
  brp_level(d);
  brp_pace(d);
  d->slice = brp_grid(d, brp_draw_grid(d));
  const double at = brp_place(d), slice = brp_fit(d, d->slice);
  const double until = brp_after(at, slice) - at + (mode == BRP_REPEATS ? slice : 0.0);
  (void)brp_in(d, BRP_NEXT, until);
  if (mode == BRP_REPEATS) {
    (void)brp_in(d, BRP_STOP, until + brp_gate(d->v.now[LE_IFX_BRP_GATE]) - slice);
  }
  if (brp_plans(d)) brp_plan(d, at + until + until);
  /* what is recorded starts a fade before the beat, or with its slice */
  d->late = mode == BRP_HELD ? (int32_t)((at - brp_before(at, slice)) * d->per_beat)
            : d->early       ? 0
                             : (int32_t)d->fade;
  if (d->late > d->frames - 1) d->late = d->frames - 1;
  d->recording = 1;
  d->recorded = 0;
  brp_set(d, BRP_FULL, d->frames);
}

static int brp_lucky(beat_repeat* d) {
  return fabsf(fx_white(&d->dice)) < d->v.now[LE_IFX_BRP_CHANCE];
}

static void brp_next(beat_repeat* d) {
  const int due = d->interval_on && brp_offset(d) == 0.0 &&
                  (d->interval - brp_place(d)) * d->per_beat <= 2.0 * (double)d->fade;
  if (due || brp_near(d, BRP_START)) {
    d->timer[BRP_START].on = 0;
    d->started = 1;
    if (d->mode != BRP_HELD && brp_lucky(d)) {
      brp_begin(d, BRP_REPEATS);
      return;
    }
  }
  if (brp_near(d, BRP_STOP)) return;
  if (brp_near(d, BRP_VARY)) {
    d->owed = 1;
    return;
  }
  const int first = d->repeats++ == 0;
  ++d->falls;
  d->played += brp_fit(d, d->slice);
  if (d->v.now[LE_IFX_BRP_DECAY] != 0.0f) brp_level(d);
  if (d->v.now[LE_IFX_BRP_PITCH_DECAY] != 0.0f) brp_pace(d);
  brp_play(d);
  if (first) brp_mix(d, 1);
  (void)brp_in(d, BRP_NEXT, brp_until_next(d, brp_place(d)));
}

static void brp_vary(beat_repeat* d) {
  if (brp_near(d, BRP_STOP)) return;
  const double before = d->slice, at = brp_place(d);
  d->slice = brp_grid(d, d->next_grid);
  brp_plan(d, at + brp_until_next(d, at));
  if (!d->owed && d->slice == before) return;
  d->owed = 0;
  d->timer[BRP_NEXT].on = 0;
  brp_next(d);
}

static void brp_fire(beat_repeat* d, int t) {
  d->timer[t].on = 0;
  switch (t) {
    case BRP_START:
      if (d->mode != BRP_HELD && brp_lucky(d)) brp_begin(d, BRP_REPEATS);
      break;
    case BRP_NEXT:
      brp_next(d);
      break;
    case BRP_STOP:
      brp_stop(d);
      break;
    case BRP_FULL:
      d->recording = 0;
      break;
    case BRP_VARY:
      brp_vary(d);
      break;
    case BRP_FADED:
      d->leaving.on = 0;
      d->voice.on = !d->stopping;
      d->voice.gain = d->voice.level;
      d->voice.slope = 0.0f;
      if (d->stopping) brp_sound(d, 0);
      d->stopping = 0;
      break;
    default: /* BRP_MIXED_IN */
      d->fading = 0;
      break;
  }
}

static void brp_fire_interval(beat_repeat* d) {
  d->at_interval = 1;
  const double offset = brp_offset(d), every = brp_interval(d);
  const double next = brp_round(brp_after(brp_place(d), every) + every);
  if (d->started && offset == 0.0) {
    d->started = 0;
    d->early = 1;
  } else {
    d->early = brp_in(d, BRP_START, offset);
  }
  d->at_interval = 0;
  d->interval = next;
}

/* Plays the events due and returns the frames to the next, at the most
 * `frames`. */
static int32_t brp_events(beat_repeat* d, int32_t frames) {
  for (;;) {
    /* what is left of a frame says nothing: the beat is a sum */
    const double wait = d->interval_on ? floor((d->interval - d->beat) / d->frame + 1e-4) : 1e18;
    if (wait <= 0.0) {
      brp_fire_interval(d);
      continue;
    }
    const brp_timer* first = NULL;
    for (int t = 0; t < BRP_TIMERS; ++t) {
      const brp_timer* e = &d->timer[t];
      if (e->on && (first == NULL || e->at < first->at ||
                    (e->at == first->at && (int32_t)(e->turn - first->turn) < 0))) {
        first = e;
      }
    }
    if (first == NULL || first->at > d->now) {
      if (first != NULL && first->at - d->now < frames) frames = (int32_t)(first->at - d->now);
      return wait < (double)frames ? (int32_t)wait : frames;
    }
    brp_fire(d, (int)(first - d->timer));
  }
}

/* ---- the sound ---- */

/* A side of the slice at a voice's place, on a line between two frames. */
static float brp_read(const beat_repeat* d, const brp_voice* v, const float* slice) {
  const uint64_t i = v->at >> 32;
  if (i + 1 >= (uint64_t)d->kept) return i < (uint64_t)d->kept ? v->gain * slice[i] : 0.0f;
  const float t = (float)((double)(uint32_t)v->at * (1.0 / 4294967296.0));
  return v->gain * fmaf(slice[i], 1.0f - t, slice[i + 1] * t);
}

static void brp_step(brp_voice* v) {
  v->at += v->step;
  v->gain += v->slope;
}

static void brp_run(beat_repeat* d, float* left, float* right, int32_t frames) {
  const float* v = d->v.now;
  const int mix = (int)v[LE_IFX_BRP_MIX], filters = v[LE_IFX_BRP_FILTER_ON] != 0.0f;
  const float volume = v[LE_IFX_BRP_VOLUME] <= 0.000317f ? 0.0f : v[LE_IFX_BRP_VOLUME];
  float* side[2] = {left, right};
  for (int32_t i = 0; i < frames; ++i) {
    const int32_t read = d->write - d->late + (d->write < d->late ? d->frames : 0);
    if (d->heard < d->frames) ++d->heard;
    float dry = mix == BRP_MIXED || !d->sounds ? 1.0f : 0.0f, wet = volume;
    if (mix == BRP_ALONE) dry = 0.0f;
    if (d->fading) {
      dry = d->dry_gain += d->dry_slope;
      wet = (d->wet_gain += d->wet_slope) * volume;
    }
    for (int c = 0; c < 2; ++c) {
      float* last = d->sound + (size_t)c * (size_t)d->frames;
      last[d->write] = side[c][i];
      if (d->recording) {
        d->sound[(size_t)(2 + c) * (size_t)d->frames + (size_t)d->recorded] =
            d->late < d->heard ? last[read] : 0.0f;
      }
    }
    if (d->recording && ++d->recorded > d->kept) d->kept = d->recorded;
    if (++d->write == d->frames) d->write = 0;
    if (d->sounds) {
      for (int c = 0; c < 2; ++c) {
        const float* slice = d->sound + (size_t)(2 + c) * (size_t)d->frames;
        float y = d->voice.on ? brp_read(d, &d->voice, slice) : 0.0f;
        if (d->leaving.on) y += brp_read(d, &d->leaving, slice);
        if (filters) {
          y = fx_biquad_fused(&d->high, d->high_z[c], y);
          y = fx_biquad_fused(&d->low, d->low_z[c], y);
        }
        side[c][i] = fmaf(dry, side[c][i], wet * y);
      }
      brp_step(&d->voice);
      brp_step(&d->leaving);
    } else {
      left[i] *= dry;
      right[i] *= dry;
    }
  }
}

/* ---- the effect ---- */

static void brp_coefficients(beat_repeat* d) {
  const float half = fx_exp2_line(d->v.now[LE_IFX_BRP_FILTER_WIDTH] * 0.5f);
  const float hz = d->v.now[LE_IFX_BRP_FILTER_FREQUENCY];
  d->low = fx_biquad_design(fminf(half * hz, 18000.0f), d->rate, 0);
  d->high = fx_biquad_design(fmaxf(1.0f / half * hz, 50.0f), d->rate, 1);
}

static int brp_reset(void* p) {
  beat_repeat* d = (beat_repeat*)p;
  memset(d->timer, 0, sizeof(d->timer));
  d->interval_on = d->started = d->owed = 0;
  d->fresh = d->early = 1;
  d->mode = BRP_IDLE;
  d->voice.on = d->leaving.on = 0;
  d->stopping = d->wet = d->fading = d->recording = 0;
  d->recorded = d->kept = d->heard = 0;
  brp_sound(d, 0);
  return 1;
}

static void brp_init(void* p, int32_t sample_rate, const float* v) {
  beat_repeat* d = (beat_repeat*)p;
  d->rate = (float)sample_rate;
  d->fade = d->rate * 0.001f;
  d->frames = brp_frames(sample_rate);
  d->per_beat = (double)sample_rate * 0.5;
  d->frame = 1.0 / d->per_beat;
  d->dice = 1;
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_BRP_PARAMS);
  brp_coefficients(d);
  (void)brp_reset(d);
}

static void brp_set_values(void* p, const float* v) {
  beat_repeat* d = (beat_repeat*)p;
  float was[LE_IFX_BRP_PARAMS];
  memcpy(was, d->v.now, sizeof(was));
  fx_glide_to(&d->v, v, brp_jumps);
  if (d->fresh) return;
#define CHANGED(P) (was[LE_IFX_BRP_##P] != v[LE_IFX_BRP_##P])
  if (CHANGED(INTERVAL)) brp_wait(d, 0.0);
  const double at = brp_place(d);
  if (CHANGED(OFFSET) && d->timer[BRP_START].on) {
    const double wait = brp_before(at, brp_interval(d)) + brp_offset(d) - at;
    if (wait > 0.0) d->early = brp_in(d, BRP_START, wait);
  }
  if (CHANGED(GATE) && d->timer[BRP_STOP].on) {
    const double more = brp_gate(v[LE_IFX_BRP_GATE]) - brp_gate(was[LE_IFX_BRP_GATE]);
    brp_set(d, BRP_STOP, d->timer[BRP_STOP].at - d->now + (int64_t)(more * d->per_beat));
  }
  if (d->mode != BRP_IDLE && (CHANGED(GRID) || CHANGED(NO_TRIPLETS))) {
    const double before = d->slice;
    d->slice = brp_grid(d, (int32_t)v[LE_IFX_BRP_GRID]);
    if (d->slice != before && d->timer[BRP_NEXT].on) {
      (void)brp_in(d, BRP_NEXT, brp_after(at, brp_fit(d, d->slice)) - at);
    }
  }
  if (d->mode != BRP_IDLE && (CHANGED(VARIES) || CHANGED(VARIATION))) {
    d->timer[BRP_VARY].on = 0;
    if (brp_plans(d)) brp_plan(d, at + brp_until_next(d, at));
  }
  if (v[LE_IFX_BRP_DECAY] == 0.0f) d->played = 0.0;
  if (v[LE_IFX_BRP_PITCH_DECAY] == 0.0f) d->falls = 0;
  brp_level(d);
  brp_pace(d);
  if (CHANGED(REPEAT) && v[LE_IFX_BRP_REPEAT] != 0.0f) brp_begin(d, BRP_HELD);
  if (CHANGED(REPEAT) && v[LE_IFX_BRP_REPEAT] == 0.0f && d->mode != BRP_IDLE) {
    (void)brp_in(d, BRP_STOP, 0.0);
  }
#undef CHANGED
}

static void brp_set_beat(void* p, const le_inst_beat* beat) {
  beat_repeat* d = (beat_repeat*)p;
  if (beat->frame != d->frame) {
    d->frame = beat->frame;
    d->per_beat = 1.0 / beat->frame;
  }
  if (!beat->running) return;
  /* a loop starts over and the song goes on; anywhere else, the intervals
   * count from there */
  const double laps = beat->lap > 0.0 ? round((d->beat - beat->at) / beat->lap) : 0.0;
  const double at = beat->at + laps * beat->lap;
  const int jumped = fabs(at - d->beat) > 2.0 * d->frame;
  d->beat = jumped ? beat->at : at;
  if (jumped && !d->fresh) brp_wait(d, 0.0);
}

static void brp_process(void* p, float* left, float* right, int32_t frames) {
  beat_repeat* d = (beat_repeat*)p;
  if (d->fresh) {
    d->fresh = 0;
    brp_wait(d, 0.0);
    if (d->v.now[LE_IFX_BRP_REPEAT] != 0.0f) brp_begin(d, BRP_HELD);
  }
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t end = at + fx_glide_run(&d->v, frames - at, &moved);
    if (moved) brp_coefficients(d);
    while (at < end) {
      const int32_t n = brp_events(d, end - at);
      brp_run(d, left + at, right + at, n);
      at += n;
      d->now += n;
      d->beat += (double)n * d->frame;
    }
  }
}

const le_inst_fx le_ifx_beat_repeat = {
    .id = LE_INST_FX_BEAT_REPEAT,
    .params = LE_IFX_BRP_PARAMS,
    .size = brp_size,
    .def = brp_default,
    .clamp = brp_clamp,
    .init = brp_init,
    .set_values = brp_set_values,
    .set_beat = brp_set_beat,
    .counts = 1,
    .reset = brp_reset,
    .process = brp_process,
};
