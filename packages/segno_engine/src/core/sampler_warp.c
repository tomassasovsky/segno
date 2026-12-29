/*
 * sampler_warp.c: see sampler_warp.h.
 */
#include "sampler_warp.h"

#include <math.h>
#include <string.h>

#include "le_math.h"
#include "segno_engine_api.h" /* le_sampler_warp_mode */

#define FRAC_ONE 4294967296.0

static int64_t fixed(double frames) { return (int64_t)(frames * FRAC_ONE); }

static double clamp_d(double x, double lo, double hi) { return x < lo ? lo : x > hi ? hi : x; }

/* ---- the warp map ---- */

/* `x` through the points (at, to), going on past both ends. */
static double through(const double* at, const double* to, int32_t n, double x) {
  int32_t lo = 0, hi = n - 2;
  while (lo < hi) {
    const int32_t mid = (lo + hi + 1) >> 1;
    if (at[mid] <= x) lo = mid;
    else hi = mid - 1;
  }
  return to[lo] + (x - at[lo]) * ((to[lo + 1] - to[lo]) / (at[lo + 1] - at[lo]));
}

double le_smp_warp_beat(const le_smp_warp* w, double x) {
  return through(w->frame, w->beat, w->n, x);
}

double le_smp_warp_frame(const le_smp_warp* w, double b) {
  return through(w->beat, w->frame, w->n, b);
}

/* A beat to the nearest of a fine grid every simple fraction lies on. */
static double beat_settle(double b) {
  const double unit = 3843840.0;
  return b < 0.0 ? -floor(-b * unit + 0.5) / unit : floor(b * unit + 0.5) / unit;
}

/* ---- the segments ---- */

/* The first transient past frame x, or their count. */
static int32_t onset_after(const le_smp_warp* w, double x) {
  int32_t lo = 0, hi = w->onset_n;
  while (lo < hi) {
    const int32_t mid = (lo + hi) >> 1;
    if ((double)w->onsets[mid] <= x) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

static int by_onsets(const le_smp_warp* w) { return w->grid <= 0.0 && w->onset_n > 0; }

static void segment_from_onset(le_smp_stretch* s, const le_smp_warp* w, int32_t next) {
  const double last = (double)(w->frames - 1);
  if (next < w->onset_n) {
    s->to_frame = (double)w->onsets[next];
  } else if (s->from_frame < last) {
    s->to_frame = last;
  } else {
    /* past the sample: quarter beats */
    s->to_beat = floor((s->from_beat + 0.26) * 4.0) * 0.25;
    s->to_frame = le_smp_warp_frame(w, s->to_beat);
    return;
  }
  s->to_beat = le_smp_warp_beat(w, s->to_frame);
}

static double grid_of(const le_smp_warp* w) { return w->grid > 0.0 ? w->grid : 0.25; }

/* The segment beat b lies in. */
static void segment_at(le_smp_stretch* s, const le_smp_warp* w, double b) {
  b = beat_settle(b);
  if (by_onsets(w)) {
    const double x = le_smp_warp_frame(w, b);
    /* a beat worked out from a frame may fall just short of it */
    const int32_t next = onset_after(w, x + 1e-3);
    const double last = (double)(w->frames - 1);
    if (x < last) {
      s->from_frame = next > 0 ? (double)w->onsets[next - 1] : fmin(x, 0.0);
      s->from_beat = le_smp_warp_beat(w, s->from_frame);
    } else {
      s->from_beat = floor(b * 4.0) * 0.25;
      s->from_frame = fmax(le_smp_warp_frame(w, s->from_beat), last);
    }
    segment_from_onset(s, w, next);
    return;
  }
  const double grid = grid_of(w);
  s->from_beat = grid * floor(b / grid);
  s->to_beat = s->from_beat + grid;
  s->from_frame = le_smp_warp_frame(w, s->from_beat);
  s->to_frame = le_smp_warp_frame(w, s->to_beat);
}

static void segment_next(le_smp_stretch* s, const le_smp_warp* w) {
  s->from_frame = s->to_frame;
  s->from_beat = s->to_beat;
  if (by_onsets(w)) {
    segment_from_onset(s, w, onset_after(w, s->from_frame + 1e-3));
    return;
  }
  s->to_beat = s->from_beat + grid_of(w);
  s->to_frame = le_smp_warp_frame(w, s->to_beat);
}

/* The sample's marker at or before frame x, among all but the last. */
static int32_t mark_before(const le_smp_warp* w, double x) {
  int32_t lo = 0, hi = w->mark_n - 2;
  while (lo < hi) {
    const int32_t mid = (lo + hi + 1) >> 1;
    if ((double)w->marks[mid] <= x) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

/* ---- the player ---- */

static double ms_frames(const le_smp_warp* w, double ms) { return ms * 0.001 * w->rate; }

/* How long before a segment's end its player hands over: 12 ms of the
 * sample, or 10 ms of sound when segments do not repeat. */
static double lead(const le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c) {
  return w->repeat == LE_SAMPLER_WARP_REPEAT_OFF ? 0.010 * c->output * s->ratio
                                                 : ms_frames(w, 12.0);
}

/* What a repeat leaves of the segment's end, and the length of its fades. */
static double margin(const le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c) {
  return w->repeat == LE_SAMPLER_WARP_REPEAT_OFF ? 0.010 * c->output * s->ratio
                                                 : ms_frames(w, 15.0);
}

/* The frames the player moves on in `beats`, at the note's pitch. */
static double frames_in(const le_smp_stretch* s, const le_smp_warp_clock* c, double beats) {
  return beats / c->beats * s->ratio;
}

static double reader_at(const le_smp_stretch* s) { return (double)s->rd.pos / FRAC_ONE; }

/* A fade of `most` frames, shortened when the reader playing has less of
 * its segment left than that. */
static double fade_within(const le_smp_stretch* s, const le_smp_warp* w, double most) {
  if (s->last_to < 0.0) return most;
  const double left = s->last_to - reader_at(s);
  if (left <= 0.0 || left >= most) return most;
  return by_onsets(w) ? left : fmax(most * 0.5, left);
}

/* A new reader from `from` to `to`, taking over across `fade` frames. */
static void play(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c, double from,
                 double to, double fade) {
  const int back = to < from;
  const double most = (double)w->frames;
  from = clamp_d(from, -4.0, most);
  to = clamp_d(to, -4.0, most);
  s->opening = 0;
  s->tail = s->rd;
  if (s->fade_left > 0) s->tail.gain *= s->fade;
  s->rd.pos = fixed(from);
  s->rd.inc = (int64_t)((back ? -s->ratio : s->ratio) * FRAC_ONE);
  s->rd.gain = s->repeating && w->repeat == LE_SAMPLER_WARP_REPEAT_OFF ? 0.0f : 1.0f;
  s->end = fixed(to);
  s->backward = back;
  s->last_to = s->to_frame;
  s->fade_left = (int32_t)(fade / s->ratio);
  if (s->fade_left > 0) {
    s->fade = 0.0f;
    s->fade_step = 1.0f / (float)s->fade_left;
  } else {
    s->fade_left = 0;
    s->fade = 1.0f;
  }
}

/* The envelope is told of the segment: it is back up as the segment
 * starts, on a line of at most 64 samples. */
static void envelope_begin(le_smp_stretch* s, const le_smp_warp_clock* c) {
  const double in = (s->from_beat - s->now) / c->beats;
  s->repeating = 0;
  s->line_from = s->from_beat;
  s->line_to = s->to_beat;
  s->hold = (s->to_frame - s->from_frame) / s->ratio;
  s->line_left = in > 64.0 ? (in < 1e9 ? (int32_t)in : 1000000000) - 64 : 0;
}

/* The part of the segment a repeat plays, given it starts no earlier than
 * `given`: from its middle to just before its end, at the sample's markers
 * when it has them. */
static void loop_of(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                    double given) {
  int32_t lo = (int32_t)lround(s->from_frame), hi = (int32_t)lround(s->to_frame);
  if (by_onsets(w) && given > (double)lo) {
    lo = (int32_t)given;
    if (hi < lo + 1) hi = lo + 1;
  }
  const int32_t pad = (int32_t)lround(margin(s, w, c));
  const double g = round(lead(s, w, c));
  if (w->repeat == LE_SAMPLER_WARP_REPEAT_OFF || s->to_frame <= g ||
      s->from_frame >= (double)(w->frames - 1) - g) {
    s->loop_from = lo;
    s->loop_to = hi - pad > lo + 1 ? hi - pad : lo + 1;
    return;
  }
  if (w->mark_n >= 2) {
    const int32_t i = mark_before(w, (double)((lo + hi) / 2));
    const int32_t at = hi - pad > 1 ? hi - pad : 1;
    const int32_t j = mark_before(w, (double)(at - 1));
    s->loop_from = w->marks[i];
    s->loop_to = i < j ? w->marks[j] : w->marks[i + 1] - 1;
  } else {
    s->loop_from = lo + (hi - lo) / 2;
    s->loop_to = hi - pad - 1;
  }
  if (s->loop_to - s->loop_from < pad) {
    s->loop_from = lo + (hi - lo) / 3;
    s->loop_to = lo + 3 * (hi - lo) / 4;
  }
  if (s->loop_to <= s->loop_from) s->loop_to = s->loop_from + 1;
}

/* Where the segment's first pass runs, and the fade into it, for a player
 * that begins now and no earlier than frame `given`. */
static void first_pass(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                       double given, double* from, double* to, double* fade) {
  loop_of(s, w, c, given);
  const double g = lead(s, w, c);
  const double ahead = frames_in(s, c, s->from_beat - s->now);
  const double rem = frames_in(s, c, s->to_beat - s->now);
  double start = fmax(s->from_frame - ahead, given);
  if (start > (double)s->loop_to) {
    const double len = (double)(s->loop_to - s->loop_from);
    start = (double)s->loop_from + fmod(start - (double)s->loop_from, len);
    if (start < (double)s->loop_from) start += len;
  }
  const double x = fmin(fmin(0.66 * (rem - ahead), g), rem - 1.0);
  double end = fmin(start + rem - x, (double)s->loop_to);
  if (start + 1.0 > end) end = start + 1.0;
  end = fmax(fmin(end, start + ceil(frames_in(s, c, s->stop - s->now))), start + 1.0);
  *from = start;
  *to = end;
  *fade = fade_within(s, w, fmax(ms_frames(w, 2.0), fmin(ahead, g)));
}

/* Whether the segment, `rem` frames from its end, has to repeat: enough of
 * it is left, and playing on would not land on its end by itself. */
static int must_repeat(const le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                       double rem, int playing) {
  const double room = round(lead(s, w, c)) + round(margin(s, w, c));
  const double due = s->to_frame - rem;
  if (room >= rem) return 0;
  if (due > (double)s->loop_from && w->repeat != LE_SAMPLER_WARP_REPEAT_OFF && !by_onsets(w)) return 0;
  return !playing || fabs(due - reader_at(s)) > 1.0;
}

static void repeat(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c, double rem) {
  s->repeating = 1;
  const double g = round(lead(s, w, c));
  const double a = (double)s->loop_from, b = (double)s->loop_to;
  double from = a, to = fmin(a + rem - g, b);
  if (w->repeat == LE_SAMPLER_WARP_REPEAT_BACK_AND_FORTH && !s->backward) {
    from = b;
    to = fmax(a, b - rem + g);
  }
  play(s, w, c, from, to, fade_within(s, w, round(margin(s, w, c))));
}

static void next_segment(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                         double* from, double* to, double* fade) {
  s->ratio = c->ratio;
  segment_next(s, w);
  first_pass(s, w, c, -INFINITY, from, to, fade);
}

/* The next segment's first pass. A note's first reader is not left within
 * 2 ms: it plays on, for as long as the pass lasts. */
static void take_over(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                      double from, double to, double fade) {
  if (!s->opening || reader_at(s) - s->opened >= ms_frames(w, 2.0)) {
    play(s, w, c, from, to, fade);
    return;
  }
  s->end = fixed(fmin(reader_at(s) + (to - from), (double)w->frames));
  s->last_to = s->to_frame;
  s->opening = 0;
}

/* The reader playing is done: what plays now. */
static void reader_done(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c) {
  double from, to, fade;
  if (round(frames_in(s, c, s->stop - s->now)) <= floor(ms_frames(w, 2.0))) {
    s->ended = 1;
    return;
  }
  if (s->now <= s->from_beat || s->now > s->to_beat) {
    const double was = s->from_beat;
    s->ratio = c->ratio;
    segment_at(s, w, s->now);
    first_pass(s, w, c, -INFINITY, &from, &to, &fade);
    if (s->from_beat != was) envelope_begin(s, c);
    if (s->now < (s->from_beat + s->to_beat) * 0.5) {
      take_over(s, w, c, from, to, fade);
      return;
    }
  }
  const double rem = round(frames_in(s, c, s->to_beat - s->now));
  if (must_repeat(s, w, c, rem, 1)) {
    repeat(s, w, c, rem);
    return;
  }
  next_segment(s, w, c, &from, &to, &fade);
  envelope_begin(s, c);
  take_over(s, w, c, from, to, fade);
}

/* ---- the segments' envelope ---- */

enum { ENV_LINE = 0, ENV_HOLD, ENV_DECAY, ENV_STILL };

static int32_t samples_to(const le_smp_stretch* s, const le_smp_warp_clock* c, double beat) {
  const double n = (beat - s->now) / c->beats;
  return n < 1.0 ? 0 : n > 1e9 ? 1000000000 : (int32_t)n;
}

/* The decay's step: from 150 ms to 6 s to fall 84 dB. */
static float decay_step(float envelope, float level, double output) {
  const float c = 6.3095735e-05f + 1e-12f; /* -84 dB */
  const float ms = le_powf(40.0f, envelope) * 150.0f;
  const float n = floorf(ms * 0.001f * (float)output);
  const float top = level > c * 2.0f ? level : c * 2.0f;
  return (1e-12f - le_log2f(c / top) * 0.6931472f) / (n < 10.0f ? 10.0f : n);
}

static void envelope_state(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                           int32_t state) {
  s->env_state = state;
  s->env_step = 0.0f;
  switch (state) {
    case ENV_LINE:
      s->env_left = samples_to(s, c, s->line_from);
      if (s->env_left > 0) {
        s->env_step = (1.0f - s->env) / (float)s->env_left;
        return;
      }
      /* fall through */
    case ENV_HOLD:
      s->env = 1.0f;
      if (w->repeat != LE_SAMPLER_WARP_REPEAT_OFF) {
        s->env_state = ENV_HOLD;
        s->env_left = s->hold < 1.0 ? 0 : s->hold > 1e9 ? 1000000000 : (int32_t)s->hold;
        if (s->env_left > 0) return;
      }
      /* fall through */
    case ENV_DECAY:
      s->env_state = ENV_DECAY;
      s->env_left = samples_to(s, c, s->line_to);
      if (w->envelope < 1.0f) s->env_step = decay_step(w->envelope, s->env, c->output);
      if (s->env_left > 0) return;
      /* fall through */
    default:
      s->env_state = ENV_STILL;
      s->env_left = 0;
      s->env_step = 0.0f;
  }
}

static void envelope_step(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c) {
  if (s->line_left == 0) {
    s->line_left = -1;
    envelope_state(s, w, c, ENV_LINE);
    return;
  }
  if (s->line_left > 0) s->line_left--;
  if (s->env_state == ENV_LINE) s->env += s->env_step;
  else if (s->env_state == ENV_DECAY) s->env -= s->env * s->env_step;
  if (s->env_left > 0 && --s->env_left == 0) envelope_state(s, w, c, s->env_state + 1);
}

/* ---- the sampler's side ---- */

/* Re-Pitch: the reader stands where the song does. */
static void repitch_place(le_smp_stretch* s, const le_smp_warp* w) {
  s->rd.pos = fixed(clamp_d(le_smp_warp_frame(w, s->now), -4.0, (double)w->frames));
}

void le_smp_stretch_start(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c,
                          double from, double stop) {
  memset(s, 0, sizeof(*s));
  s->now = le_smp_warp_beat(w, from);
  s->stop = stop;
  s->last_to = -1.0;
  s->rd.gain = 1.0f;
  s->fade = 1.0f;
  s->env = 1.0f;
  s->line_left = -1;
  s->ratio = c->ratio;
  if (w->mode == LE_SAMPLER_WARP_REPITCH) {
    repitch_place(s, w);
    return;
  }
  double start, to, fade;
  segment_at(s, w, s->now);
  first_pass(s, w, c, from, &start, &to, &fade);
  if (s->now >= (s->from_beat + s->to_beat) * 0.5 &&
      !must_repeat(s, w, c, round(frames_in(s, c, s->to_beat - s->now)), 0)) {
    next_segment(s, w, c, &start, &to, &fade);
  }
  envelope_begin(s, c);
  play(s, w, c, start, to, 0.0);
  s->opening = 1;
  s->opened = reader_at(s);
  if (s->line_left == 0) envelope_step(s, w, c);
}

void le_smp_stretch_step(le_smp_stretch* s, const le_smp_warp* w, const le_smp_warp_clock* c) {
  s->now += c->beats;
  if (w->mode == LE_SAMPLER_WARP_REPITCH) {
    repitch_place(s, w);
    return;
  }
  s->rd.pos += s->rd.inc;
  if (s->fade_left > 0) {
    s->tail.pos += s->tail.inc;
    s->fade += s->fade_step;
    if (--s->fade_left == 0) s->fade = 1.0f;
  }
  /* the next one starts as this one would reach its end */
  const int64_t next = s->rd.pos + s->rd.inc;
  if (!s->ended && (s->backward ? next <= s->end : next >= s->end)) reader_done(s, w, c);
  envelope_step(s, w, c);
}
