/* The Looper X Vocal Rack's Pitch Shift: see engine_fx_lx_vocal_pitch.h.
 * Every multiply and add rounds on its own: fusing them into FMAs moves the
 * output off the Looper X's, so this file never contracts a multiply-add.
 * The order of the operations is the Looper X's for the same reason. */
#include "engine_fx_lx_vocal_pitch.h"

#include <float.h>
#include <math.h>
#include <string.h>

#include "engine_fx_lx_math.h"

/* GCC ignores the STDC pragma and contracts by default (-ffp-contract=fast
 * outside ISO mode), so each compiler is told in its own words. */
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

#define BLOCK 64

/* A denormal result is zero, as on the Looper X. In silence the tracker's
 * values decay that low, and whether a crossing there counts sets the period
 * the next splice uses, so this cannot be left to the FPU's mode. */
static float flushed(float x) { return fabsf(x) < FLT_MIN ? 0.0f : x; }

/* The line [pos] frames back from [at], averaged over [width] frames (half
 * the rate + 1) and doubled: 0.5 at unison is an interpolated read. */
static float read_line(const float* line, int last, int at, float pos,
                       float width) {
  const int whole = (int)pos;
  int j = whole + at;
  /* A shift that comes back through unison before its turn is over moves the
   * heads off either end of the line, for the turn's other 25 ms. */
  while (j > last) j -= last + 1;
  while (j < 0) j += last + 1;
  const float a = line[j], b = line[j + 1];
  const float frac = pos - (float)whole;
  float end = frac + width;
  if (end <= 1.0f) {
    const float y = a + (frac + width * 0.5f) * (b - a);
    return y + y;
  }
  end = end - 1.0f;
  const float first = (1.0f - pos) + (float)whole;
  float y = (2.0f - width) * b;
  y = y + end * line[j + 2];
  y = y + first * a;
  return y;
}

/* The period of the sum of the sides, frames. */
static void track(le_lx_vocal_pitch* p, float l, float r) {
  const float k = p->low_pass;
  const float was = p->band;
  const float x = flushed(1e-8f + flushed(flushed(l + r) * 0.5f));
  const float under = flushed(p->low + p->slow);
  const float over = flushed(x - under);
  const float left = flushed(over - was);
  p->low = flushed(p->low + flushed(k * over));
  p->slow = flushed(p->slow + flushed(k * p->low));
  p->band = flushed(was + flushed(left * k));
  if (was < 0.0f && flushed(was * p->band) < 0.0f && p->shortest < p->since) {
    float slope = under + was;
    slope = slope - x;
    slope = slope * k;
    const float part = was / slope; /* of a frame, to the crossing */
    p->period = part + p->since;
    p->since = -part;
  }
  p->since = p->since + 1.0f;
}

/* The block's glides and the direction the heads run in. */
static void start_block(le_lx_vocal_pitch* p) {
  p->wet_step = (p->wet_to - p->wet) * p->mix_glide;
  if (fabsf(p->wet_step) < 1e-6f) {
    p->wet = p->wet_to;
    p->wet_step = 0.0f;
  }
  p->dry_step = (p->dry_to - p->dry) * p->mix_glide;
  if (fabsf(p->dry_step) < 1e-6f) {
    p->dry = p->dry_to;
    p->dry_step = 0.0f;
  }
  /* From a glide at rest on unison, the rate jumps. */
  if (p->glide != 0.0f) {
    const float step = (float)BLOCK / (float)(p->last - 1);
    p->glide = p->glide + step * (p->target - p->glide);
  } else {
    p->glide = p->target;
  }
  p->rising = p->glide >= 0.0f;
  if (p->turning) return;
  if (p->direction == p->rising) {
    p->up = p->rising;
    p->rate = p->glide;
  } else {
    /* The heads keep their way and rate until only the dry is heard. */
    p->up = !p->rising;
    p->turning = 1;
    p->turn = 0.0f;
    p->turn_step = p->turn_rate;
  }
}

/* Moving up, the head nears the write. */
static void splice_up(le_lx_vocal_pitch* p) {
  float window = p->window;
  if (!((p->rate + 0.01f) * window > p->head)) return;
  float to = p->period + p->rate;
  to = to + p->head;
  if (window * p->rate > p->head) window = (p->head / p->rate) * 0.9f;
  const float need = (p->rate + p->rate) * window;
  while (need > to) to = to + p->period;
  const float farthest = (float)(p->last - 1);
  p->next = farthest < to ? farthest : to;
  p->blend_step = 1.0f / window;
  p->blend = p->blend_step;
}

/* Moving down, the head nears the end of the line. It was at [from] before
 * this frame. */
static void splice_down(le_lx_vocal_pitch* p, float from) {
  const float length = (float)p->last, farthest = (float)(p->last - 1);
  if (!(p->head >= farthest - p->window)) return;
  float window = length * 0.4f;
  if (window > p->window) window = p->window;
  if (p->rate < 0.0f && farthest + p->rate * p->window < p->head) {
    window = ((p->head - farthest) / p->rate) * 0.9f;
  }
  float to = from;
  while (to > p->period) to = to - p->period;
  const float room = window * 2.1f;
  if (length - to < room) to = length - room;
  p->next = to > 0.0f ? to : p->shortest;
  /* From the line's end on there is no window left: see read_heads. */
  p->blend_step = window != 0.0f ? 1.0f / window : -1.0f;
  p->blend = p->blend_step;
}

/* The heads' frame: the shifted sound in [wet]. */
static void read_heads(le_lx_vocal_pitch* p, float wet[2]) {
  float from = p->head;
  p->head = from - p->rate;
  p->blend = p->blend_step + p->blend;
  const float farthest = (float)(p->last - 1);
  const int out_of_line = p->up ? p->head < 0.0f : p->head > farthest;
  if (p->blend_step != 0.0f && (!(p->blend < 1.0f) || out_of_line)) {
    from = p->next;
    p->head = from - p->rate;
    p->blend = 1.0f;
    p->blend_step = 0.0f;
    p->glide = p->target;
  }
  if (p->blend_step == 0.0f) {
    if (!p->up) {
      splice_down(p, from);
    } else if (p->rate > 0.0f) {
      splice_up(p);
    }
  }
  const float width = 0.5f + p->rate * 0.5f;
  for (int c = 0; c < 2; c++) {
    wet[c] = read_line(p->line[c], p->last, p->at, p->head, width);
  }
  /* Out of line as it splices, the window is negative: moving up, the head
   * then reads alone for the frame. */
  if (!(p->blend < 1.0f) || (p->up && !(p->blend_step > 0.0f))) return;
  p->next = p->next - p->rate;
  /* Moving down too, where the Looper X crosses over all the same: its gain
   * can reach hundreds for the frame, so this departs from it. */
  if (p->blend_step < 0.0f) return;
  const float left = 1.0f - p->blend;
  const float gain = (3.0f - (left + left)) * (left * left);
  for (int c = 0; c < 2; c++) {
    const float to = read_line(p->line[c], p->last, p->at, p->next, width);
    wet[c] = to + (wet[c] - to) * gain;
  }
}

/* A change of direction: to the dry, where the heads start again the other
 * way, and back. */
static void turn(le_lx_vocal_pitch* p, float l, float r, float wet[2]) {
  p->turn = p->turn_step + p->turn;
  wet[0] = wet[0] + (l - wet[0]) * p->turn;
  wet[1] = wet[1] + (r - wet[1]) * p->turn;
  if (p->turn_step > 0.0f && p->turn >= 1.0f) {
    const float length = (float)p->last;
    p->turn = 1.0f;
    p->turn_step = -p->turn_step;
    p->up = !p->up;
    p->direction = p->rising;
    p->rate = p->glide;
    p->period = p->since = length * 0.5f;
    p->head = p->next = length * 0.8f;
    p->blend_step = 0.0f;
  } else if (p->turn_step < 0.0f && p->turn <= 0.0f) {
    p->turning = 0;
  }
}

static int line_last(float fs) { return (int)(0.04f * fs); }

int le_lx_vocal_pitch_latency(float fs) {
  return (int)((float)line_last(fs) * 0.8f);
}

static void set_shift(le_lx_vocal_pitch* p, float shift) {
  p->shift = shift;
  const float semitones = -12.0f + 24.0f * shift;
  p->target = le_lx_expf(semitones * 0.0577622652f) - 1.0f;
}

static void set_mix(le_lx_vocal_pitch* p, float mix) {
  p->mix = mix;
  const float square = mix * mix;
  p->wet_to = mix - square * 0.5f;
  p->dry_to = 1.0f - square;
}

void le_lx_vocal_pitch_prepare(le_lx_vocal_pitch* p, float fs, float shift,
                               float mix) {
  memset(p, 0, sizeof *p);
  const float frame = 1.0f / fs;
  p->last = line_last(fs);
  p->window = (0.001f + 0.75f * 0.019f) * fs;
  p->shortest = fs * 0.002f;
  p->low_pass = (175.0f + 0.4f * 1225.0f) * frame;
  p->mix_glide = frame * 32.0f;
  p->fade_step = 100.0f / fs;
  p->turn_rate = p->fade_step * 0.4f;
  set_shift(p, shift);
  set_mix(p, mix);
  p->glide = p->target;
  p->wet = p->wet_to;
  p->dry = p->dry_to;
  p->direction = 1;
  p->head = p->next = (float)p->last * 0.8f;
  p->blend = 1.0f;
  p->period = p->since = 500.0f;
}

void le_lx_vocal_pitch_set(le_lx_vocal_pitch* p, float shift, float mix) {
  if (shift != p->shift) set_shift(p, shift);
  if (mix != p->mix) set_mix(p, mix);
}

void le_lx_vocal_pitch_process(le_lx_vocal_pitch* p, float* l, float* r) {
  const float x[2] = {*l, *r};
  if (p->frame == 0) start_block(p);
  p->frame = (p->frame + 1) % BLOCK;
  p->fade = p->fade + p->fade_step;
  if (p->fade >= 1.0f) {
    p->fade = 1.0f;
    p->fade_step = 0.0f;
  }
  track(p, x[0], x[1]);
  if (--p->at < 0) {
    /* The line's first frames again past its end, for the reads there. */
    p->at = p->last;
    for (int c = 0; c < 2; c++) {
      p->line[c][p->last + 1] = p->line[c][0];
      p->line[c][p->last + 2] = p->line[c][1];
    }
  }
  for (int c = 0; c < 2; c++) p->line[c][p->at] = p->fade * x[c];
  float wet[2];
  read_heads(p, wet);
  if (p->turning) turn(p, x[0], x[1], wet);
  *l = (p->wet * wet[0] + p->dry * x[0]) * p->fade;
  *r = (p->wet * wet[1] + p->dry * x[1]) * p->fade;
  p->wet = p->wet + p->wet_step;
  p->dry = p->dry + p->dry_step;
}
