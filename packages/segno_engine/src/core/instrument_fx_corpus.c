/*
 * instrument_fx_corpus.c — Corpus after an instrument (SEG-109,
 * LE_INST_FX_CORPUS in instrument_fx.h): Collision's resonator, one for each
 * side, struck by the sound itself. Five types are a bank of modes, the pipe
 * and the tube two delay lines. The modes are set anew every 200 frames at
 * most, the lines every 10. No note reaches it.
 */
#include "collision_math.h"
#include "collision_voice.h"
#include "instrument_fx_dsp.h"

enum { CRP_BEAM = 0, CRP_MARIMBA, CRP_STRING, CRP_MEMBRANE, CRP_PLATE, CRP_PIPE, CRP_TUBE };
enum { CRP_MODES = LE_COLLISION_MODES, CRP_LINE = LE_COLLISION_LINE };
enum { CRP_MODES_EVERY = 200, CRP_LINES_EVERY = 10, CRP_MIX_EVERY = 100 };
enum { CRP_LISTEN_EVERY = 20, CRP_LISTEN_STEPS = 200 }; /* a new listening position */

#define CRP_MOVED 0.00083f /* octaves a pitch may move unheard */
#define CRP_HIT_Y 0.44375f

/* A side's modes, and the bleed at the highest. */
typedef struct crp_bank {
  int32_t used;
  int32_t bleeds;
  float in[CRP_MODES], out[CRP_MODES], out_goal[CRP_MODES];
  float gain[CRP_MODES], a1[CRP_MODES], a2[CRP_MODES];
  float s1[CRP_MODES], s2[CRP_MODES], turn[CRP_MODES];
  float b1, b2, bleed, bleed_a1, bleed_a2;
} crp_bank;

/* A side's two lines, there and back. */
typedef struct crp_pipe {
  float there[CRP_LINE], back[CRP_LINE];
  uint32_t write, read;
  float there_taps[5], back_taps[5], weights[5];
  float loss, gain;
  float end_x, end_y, rumble;
} crp_pipe;

typedef struct corpus {
  fx_glide v;
  float rate, bpm;
  int32_t type;
  le_collision_modes modes;
  crp_bank bank[2];
  crp_pipe pipe[2];
  float tuned[2];
  int32_t left; /* frames to the next time it may be set anew */
  int dirty, choose, listen;
  int32_t listen_left;
  /* the knobs, as the resonators take them */
  float decay, off_decay, material, brightness, bend, bleed, hit, listen_at[2];
  float end_b0, end_b1, end_a1, rumble_b, rumble_a;
  float pitch, spread, amount, drive, width;
  float phase[2], step[2], drawn[2], drawn_before[2];
  int32_t seed;
  float filter[2][6], filter_z[2][2][4];
  float filtered, filtered_step; /* how much of the filter is heard */
  float wet, dry, wet_step, dry_step, wet_goal, dry_goal;
  int32_t mix_left;
  le_collision_limiter limiter;
} corpus;

static size_t crp_size(int32_t rate) {
  (void)rate;
  return sizeof(corpus);
}

static float crp_default(int32_t p) {
  switch (p) {
    case LE_IFX_CRP_ON:
    case LE_IFX_CRP_OPENING:
    case LE_IFX_CRP_WIDTH:
      return 1.0f;
    case LE_IFX_CRP_QUALITY:
      return 2.0f;
    case LE_IFX_CRP_LISTEN_L:
      return 0.1f;
    case LE_IFX_CRP_LISTEN_R:
      return 0.9f;
    case LE_IFX_CRP_LFO_NOTE:
    case LE_IFX_CRP_FILTER_WIDTH:
      return 4.0f;
    case LE_IFX_CRP_LFO_PHASE:
      return 180.0f;
    case LE_IFX_CRP_FILTER_FREQUENCY:
      return 1000.0f;
    case LE_IFX_CRP_DECAY:
    case LE_IFX_CRP_RATIO:
    case LE_IFX_CRP_RADIUS:
    case LE_IFX_CRP_TUNE:
    case LE_IFX_CRP_HIT:
    case LE_IFX_CRP_LFO_RATE:
    case LE_IFX_CRP_DRIVE:
    case LE_IFX_CRP_DRY_WET:
      return 0.5f;
    default:
      return 0.0f;
  }
}

static float crp_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_CRP_ON:
    case LE_IFX_CRP_NOTES:
    case LE_IFX_CRP_GATE:
    case LE_IFX_CRP_LFO_ON:
    case LE_IFX_CRP_LFO_SYNC:
    case LE_IFX_CRP_LFO_SPIN_ON:
    case LE_IFX_CRP_FILTER_ON:
      return fx_switch(v);
    case LE_IFX_CRP_TYPE:
    case LE_IFX_CRP_LFO_WAVE:
      return fx_choice(v, 6.0f);
    case LE_IFX_CRP_QUALITY:
      return fx_choice(v, 3.0f);
    case LE_IFX_CRP_LFO_NOTE:
      return fx_choice(v, 21.0f);
    case LE_IFX_CRP_TRANSPOSE:
      return (float)(int32_t)fx_clamp(v, -48.0f, 48.0f);
    case LE_IFX_CRP_FINE:
      return fx_clamp(v, -50.0f, 50.0f);
    case LE_IFX_CRP_MATERIAL:
    case LE_IFX_CRP_BRIGHTNESS:
    case LE_IFX_CRP_INHARMONICS:
    case LE_IFX_CRP_SPREAD:
    case LE_IFX_CRP_HIT:
    case LE_IFX_CRP_LISTEN_L:
    case LE_IFX_CRP_LISTEN_R:
      return fx_clamp(v, -1.0f, 1.0f);
    case LE_IFX_CRP_LFO_PHASE:
    case LE_IFX_CRP_LFO_OFFSET:
      return fx_clamp(v, 0.0f, 360.0f);
    case LE_IFX_CRP_LFO_SPIN:
      return fx_clamp(v, 0.0f, 0.5f);
    case LE_IFX_CRP_FILTER_FREQUENCY:
      return fx_clamp(v, 50.0f, 18000.0f);
    case LE_IFX_CRP_FILTER_WIDTH:
      return fx_clamp(v, 0.5f, 9.0f);
    default:
      return fx_clamp(v, 0.0f, 1.0f);
  }
}

static int crp_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_CRP_ON:
    case LE_IFX_CRP_TYPE:
    case LE_IFX_CRP_QUALITY:
    case LE_IFX_CRP_NOTES:
    case LE_IFX_CRP_TRANSPOSE:
    case LE_IFX_CRP_GATE:
    case LE_IFX_CRP_LFO_ON:
    case LE_IFX_CRP_LFO_WAVE:
    case LE_IFX_CRP_LFO_SYNC:
    case LE_IFX_CRP_LFO_NOTE:
    case LE_IFX_CRP_LFO_SPIN_ON:
    case LE_IFX_CRP_LFO_PHASE:
    case LE_IFX_CRP_LFO_OFFSET:
    case LE_IFX_CRP_FILTER_ON:
      return 1;
    default:
      return 0;
  }
}

static int crp_is_bank(const corpus* d) { return d->type < CRP_PIPE; }

/* ---- the modes ---- */

/* Collision counts its types from 1, the string third, and the tube before
 * the pipe. */
static void crp_choose(corpus* d) {
  const float* v = d->v.now;
  const float aspect = cl_exp_i(1.0f, 20.0f, (int32_t)cl_m01(v[LE_IFX_CRP_RATIO]));
  const int32_t kind = d->type == CRP_PIPE ? 7 : d->type == CRP_TUBE ? 6 : d->type + 1;
  le_collision_choose(&d->modes, kind, (int32_t)v[LE_IFX_CRP_QUALITY], aspect);
}

static float crp_shape_2d(int32_t times, int32_t at, int32_t points) {
  return (float)le_sin((double)at * CL_PI_D * (double)times * (1.0 / (double)(points - 1)));
}

/* Every mode's shape at `x`, halved, on a line between the points around it. */
static void crp_weights(const le_collision_modes* m, float x, float* out) {
  float whole, up_whole;
  const float f = modff(x, &whole);
  const int32_t i = (int32_t)whole;
  if (!m->two_d) {
    for (int32_t k = 0; k < m->n; ++k) {
      const float a = cl_shape_1d(m->n, k, i);
      out[k] = fmaf(f, cl_shape_1d(m->n, k, i + 1) - a, a) * 0.5f;
    }
    return;
  }
  const float g = modff(CRP_HIT_Y * ((float)m->points - 1.0f), &up_whole);
  const int32_t j = (int32_t)up_whole;
  for (int32_t k = 0; k < m->n; ++k) {
    const float a = crp_shape_2d(m->across[k], i, m->points);
    const float b = crp_shape_2d(m->across[k], i + 1, m->points);
    const float over = fmaf(b, f, a * (1.0f - f));
    const float low = crp_shape_2d(m->up[k], j, m->points) * over;
    const float high = crp_shape_2d(m->up[k], j + 1, m->points) * over;
    out[k] = fmaf(fmaf(high, 0.5f, -(low * 0.5f)), g, low * 0.5f);
  }
}

static void crp_strike(corpus* d) {
  const float points = (float)d->modes.points;
  const float at = d->modes.two_d ? d->hit * (points - 1.0f) : fmaf(points, d->hit, -d->hit);
  crp_weights(&d->modes, at, d->bank[0].in);
  memcpy(d->bank[1].in, d->bank[0].in, sizeof(d->bank[0].in));
}

/* Where each side listens; `glides` takes it there over 4000 frames. */
static void crp_listen(corpus* d, int glides) {
  for (int c = 0; c < 2; ++c) {
    crp_bank* b = &d->bank[c];
    crp_weights(&d->modes, d->listen_at[c] * ((float)d->modes.points - 1.0f), b->out_goal);
    if (!glides) memcpy(b->out, b->out_goal, sizeof(b->out));
  }
  d->listen_left = glides ? CRP_LISTEN_STEPS * CRP_LISTEN_EVERY : 0;
}

static void crp_listen_on(corpus* d) {
  if (d->listen_left == 0 || --d->listen_left % CRP_LISTEN_EVERY != 0) return;
  const float part = 1.0f / (float)(d->listen_left / CRP_LISTEN_EVERY + 1);
  for (int c = 0; c < 2; ++c) {
    crp_bank* b = &d->bank[c];
    for (int32_t k = 0; k < d->modes.n; ++k) b->out[k] += (b->out_goal[k] - b->out[k]) * part;
  }
}

/* How fast a mode `octaves` over the lowest fades. */
static float crp_fade(const corpus* d, float octaves, int held) {
  const float m = d->material;
  const float e = m >= 0.0f ? (5.0f - octaves) * m : -m * octaves;
  const float t = held ? d->decay : fmaf(d->off_decay, d->decay - 0.05f, 0.05f);
  return cl_exp2(e) * 8.0f * (1.0f / t);
}

static void crp_bank_tune(corpus* d, int c, float pitch, int held) {
  crp_bank* b = &d->bank[c];
  const le_collision_modes* m = &d->modes;
  const float frame = 1.0f / d->rate, base = cl_exp2(pitch);
  float moved = 1.0f, octaves = 0.0f;
  int32_t k = 0;
  for (; k < m->n; ++k) {
    octaves = (float)((double)le_logf(m->ratio[k]) * CL_INV_LN2);
    const float turn = base * (1643.807f * m->ratio[k]) * cl_exp2(d->bend * octaves);
    if (turn >= d->rate * 2.6179938f) break;
    if (k < b->used) {
      /* what rings follows the new pitch */
      moved = b->turn[k] / turn;
      const float s = b->s1[k] * moved;
      b->s2[k] = (b->s2[k] - b->s1[k]) + s;
      b->s1[k] = s;
    } else {
      b->s1[k] = b->s2[k] = 0.0f;
    }
    b->turn[k] = turn;
    const float fade = crp_fade(d, octaves, held), w = turn * frame;
    const float warp = (float)(CL_PI_D / (CL_PI_D - (double)w));
    const float g = (warp * (le_sinf(w) * fade)) / turn, n = g + 1.0f;
    const float loud = cl_exp2((octaves - 2.0f) * d->brightness);
    b->gain[k] = ((g * CL_AMP) * loud) / ((fade + fade) * n);
    b->a1[k] = (le_cosf(w) * -2.0f) / n;
    b->a2[k] = (1.0f - g) / n;
  }
  b->used = k;
  if (k < m->n || k == 0) {
    b->bleeds = 0;
    return;
  }
  /* the bleed rings, hardly, at the highest mode */
  const float s1 = moved * b->b1;
  b->b2 = b->bleeds ? (b->b2 - b->b1) + s1 : 0.0f;
  b->b1 = b->bleeds ? s1 : 0.0f;
  b->bleeds = 1;
  const float turn = b->turn[k - 1], w = turn * frame;
  const float warp = (float)(CL_PI_D / (CL_PI_D - (double)w));
  float s, cosine;
  le_sincosf(w, &s, &cosine);
  const float g = (((s * 32.0f) * warp) * crp_fade(d, octaves, held)) / turn, n = g + 1.0f;
  const float loud = cl_exp2((octaves - 2.0f) * d->brightness);
  b->bleed = ((fmaf(cosine, 0.5f, 0.5f) * CL_AMP) * loud) / (n * turn);
  b->bleed_a1 = (cosine * -2.0f) / n;
  b->bleed_a2 = (1.0f - g) / n;
}

static float crp_bank_run(corpus* d, int c, float x) {
  crp_bank* b = &d->bank[c];
  float sum[2] = {0.0f, 0.0f};
  const int32_t pairs = b->used & ~1;
  for (int32_t k = 0; k < pairs; k += 2) {
    for (int j = 0; j < 2; ++j) {
      const int32_t q = k + j;
      const float t = fmaf(b->s2[q], b->a2[q], b->s1[q] * b->a1[q]);
      const float y = fmaf(x, b->in[q], CL_TINY) - t;
      sum[j] = fmaf(y - b->s2[q], b->gain[q] * b->out[q], sum[j]);
      b->s2[q] = b->s1[q];
      b->s1[q] = y;
    }
  }
  float all = sum[0] + sum[1];
  if (pairs < b->used) {
    const float t = fmaf(b->s2[pairs], b->a2[pairs], b->s1[pairs] * b->a1[pairs]);
    const float y = fmaf(x, b->in[pairs], CL_TINY) - t;
    all = fmaf(y - b->s2[pairs], b->gain[pairs] * b->out[pairs], all);
    b->s2[pairs] = b->s1[pairs];
    b->s1[pairs] = y;
  }
  if (b->bleeds) {
    const float s1 = b->b1;
    const float y = (x + CL_TINY) - fmaf(s1, b->bleed_a1, b->b2 * b->bleed_a2);
    all += (b->bleed * d->bleed) * ((b->b2 - (s1 + s1)) + y);
    b->b2 = s1;
    b->b1 = y;
  }
  return all * 3000.0f;
}

/* ---- the lines ---- */

static void crp_pipe_tune(corpus* d, int c, float pitch, float held_to, int held) {
  crp_pipe* p = &d->pipe[c];
  const float length = held ? d->decay * 261.62f
                            : fmaf(d->off_decay * (d->decay - 0.05f), 261.62f, 13.081f);
  p->loss = le_expf(-4.0f / (length * cl_exp2(held_to)));
  p->gain = cl_exp2(-pitch) * CL_AMP;
  const float lowest = d->type == CRP_PIPE ? 523.24f : 1046.48f;
  const float frames = d->rate / (cl_exp2(held_to) * lowest) - 0.75f;
  int32_t whole = (int32_t)floorf(frames);
  float f = 0.0f;
  if (whole < 2) {
    whole = 2;
  } else if (whole > CRP_LINE - 2) {
    whole = CRP_LINE - 2;
  } else {
    f = frames - (float)whole;
  }
  /* a curve through the five frames around */
  const float e = f + 1.5f, a = f + 0.5f, h = f - 0.5f, b = f - 1.5f, g = f - 2.5f;
  const float cc = h * g, sixth = cc * 0.16666667f, ea = e * a;
  p->weights[0] = (cc * (0.041666668f * b)) * a;
  p->weights[1] = sixth * (b * -e);
  p->weights[2] = ((g * b) * 0.25f) * ea;
  p->weights[3] = sixth * (-e * a);
  p->weights[4] = ((b * h) * 0.041666668f) * ea;
  p->read = (p->write - (uint32_t)whole) & (CRP_LINE - 1);
  for (uint32_t j = 0; j < 4; ++j) {
    p->there_taps[j] = p->there[(p->read - j) & (CRP_LINE - 1)];
    p->back_taps[j] = p->back[(p->read - j) & (CRP_LINE - 1)];
  }
}

static float crp_tap(const float* weights, float* taps, float next) {
  for (int j = 4; j > 0; --j) taps[j] = taps[j - 1];
  taps[0] = next;
  float y = fmaf(weights[1], taps[1], weights[0] * taps[0]);
  for (int j = 2; j < 5; ++j) y = fmaf(weights[j], taps[j], y);
  return y;
}

static float crp_pipe_run(corpus* d, int c, float x) {
  crp_pipe* p = &d->pipe[c];
  p->write = (p->write + 1) & (CRP_LINE - 1);
  p->read = (p->read + 1) & (CRP_LINE - 1);
  const float back = crp_tap(p->weights, p->back_taps, p->back[p->read]);
  const float h = fmaf(-p->rumble, d->rumble_a, x);
  p->there[p->write] = fmaf(h - p->rumble, d->rumble_b, back * -0.999f);
  p->rumble = h;
  const float there = crp_tap(p->weights, p->there_taps, p->there[p->read]);
  const float y = fmaf(there, d->end_b0, fmaf(d->end_b1, p->end_x, -(d->end_a1 * p->end_y)));
  p->end_x = there;
  p->end_y = y;
  const float out = d->type == CRP_PIPE ? y : -y;
  p->back[p->write] = out * p->loss;
  return out * p->gain;
}

/* ---- the rest ---- */

/* A quarter of a sine, nearly, for x from 0 to a quarter. */
static float crp_quarter(float x) {
  return fmaf(fmaf(x, 20.785267f, -31.177902f), x, 10.392633f) * x;
}

static float crp_turn(float degrees) {
  return cl_lin_f(0.0f, 1.0f, degrees < 180.0f ? degrees * 0.35277778f : fmaf(degrees, 0.35f, 1.0f));
}

static float crp_wrap(float phase) {
  while (phase >= 1.0f) phase -= 1.0f;
  return phase;
}

static void crp_lfo_start(corpus* d) {
  const float* v = d->v.now;
  const float at = crp_turn(v[LE_IFX_CRP_LFO_OFFSET]);
  const int spins = v[LE_IFX_CRP_LFO_SPIN_ON] != 0.0f && v[LE_IFX_CRP_LFO_SYNC] == 0.0f;
  d->phase[0] = crp_wrap(at);
  d->phase[1] = spins ? 0.0f : crp_wrap(crp_turn(v[LE_IFX_CRP_LFO_PHASE]) + at);
}

static void crp_lfo_steps(corpus* d) {
  const float* v = d->v.now;
  if (v[LE_IFX_CRP_LFO_SYNC] != 0.0f) {
    const float notes = cl_lfo_length((int32_t)v[LE_IFX_CRP_LFO_NOTE]);
    d->step[0] = d->step[1] = d->bpm / (notes * (240.0f * d->rate));
    return;
  }
  d->step[0] = cl_exp_f(0.01f, 10.0f, cl_m01(v[LE_IFX_CRP_LFO_RATE])) / d->rate;
  d->step[1] = d->step[0];
  if (v[LE_IFX_CRP_LFO_SPIN_ON] != 0.0f) {
    const float spin = cl_lin_f(0.0f, 1.0f, v[LE_IFX_CRP_LFO_SPIN] * 127.0f);
    d->step[1] = fmaf(d->step[0], spin, d->step[0]);
  }
}

static float crp_draw(corpus* d) { return fx_random(&d->seed) * 2.0f - 1.0f; }

static void crp_lfo_run(corpus* d, float* out) {
  const float* v = d->v.now;
  const int wave = (int)v[LE_IFX_CRP_LFO_WAVE];
  const float twice = wave == 5 ? 2.0f : 1.0f;
  const int spins = v[LE_IFX_CRP_LFO_SPIN_ON] != 0.0f && v[LE_IFX_CRP_LFO_SYNC] == 0.0f;
  for (int c = 0; c < 2; ++c) {
    out[c] = d->amount * cl_lfo_shape(wave, d->phase[c], d->drawn[c], d->drawn_before[c]);
    d->phase[c] = fmaf(twice, d->step[c], d->phase[c]);
    if (d->phase[c] < 1.0f) continue;
    d->phase[c] = crp_wrap(d->phase[c]);
    d->drawn_before[c] = d->drawn[c];
    d->drawn[c] = c == 0 || spins ? crp_draw(d) : d->drawn[0];
  }
}

static void crp_coefficients(corpus* d) {
  const float* v = d->v.now;
  d->decay = cl_exp_i(0.05f, 35.0f, (int32_t)cl_m01(v[LE_IFX_CRP_DECAY]));
  d->off_decay = cl_cube_i(0.0f, 1.0f, (int32_t)cl_m01(v[LE_IFX_CRP_OFF_DECAY]));
  d->material = cl_lin_i(-1.0f, 1.0f, (int32_t)cl_mbi(v[LE_IFX_CRP_MATERIAL]));
  d->brightness = cl_lin_i(-1.0f, 1.0f, (int32_t)cl_mbi(v[LE_IFX_CRP_BRIGHTNESS]));
  const float bend = cl_lin_i(-1.0f, 1.0f, (int32_t)cl_mbi(v[LE_IFX_CRP_INHARMONICS]));
  d->bend = bend * bend * bend;
  d->bleed = cl_exp_i(0.01f, 1.0f, (int32_t)cl_m01(v[LE_IFX_CRP_BLEED]));
  const float hit = cl_lin_i(0.05f, 0.95f, (int32_t)fmaf(v[LE_IFX_CRP_HIT], 31.5f, 64.0f));
  d->hit = fx_clamp(hit, 0.02f, 0.98f);
  d->listen_at[0] = cl_lin_i(0.01f, 0.99f, (int32_t)fmaf(v[LE_IFX_CRP_LISTEN_L], 31.5f, 64.0f));
  d->listen_at[1] = cl_lin_i(0.01f, 0.99f, (int32_t)fmaf(v[LE_IFX_CRP_LISTEN_R], 31.5f, 64.0f));
  /* the far end: the wider it is, the more of the high sound leaves */
  const float narrow = 1.0f - v[LE_IFX_CRP_RADIUS];
  const float radius = cl_exp_i(
      0.005f, 0.4f, (int32_t)(narrow <= 0.5f ? narrow * 127.0f : fmaf(v[LE_IFX_CRP_RADIUS], -126.0f, 127.0f)));
  const float opening = cl_lin_i(0.005f, 1.0f, (int32_t)cl_m01(v[LE_IFX_CRP_OPENING]));
  const float o = d->type == CRP_PIPE ? fmaxf(opening, 0.1f) : 1.0f;
  const float k = fminf(344.0f / (d->rate * radius), 2.8274333f);
  const float plus = (k + o) * o, minus = (k - o) * o, n = 1.0f / (plus + 1.0f);
  d->end_a1 = fmaf(minus, n, -n);
  d->end_b0 = fmaf(-plus, n, n);
  d->end_b1 = -fmaf(minus, n, n);
  /* with NOTES on and none come, key 0 */
  const float fine = cl_lin_f(-0.5f, 0.5f, fmaf(v[LE_IFX_CRP_FINE], 1.27f, 63.5f));
  d->pitch = v[LE_IFX_CRP_NOTES] != 0.0f
                 ? fmaf(fine + v[LE_IFX_CRP_TRANSPOSE], 0.083333336f, -5.0f)
                 : cl_lin_f(-4.0f, 4.0f, cl_m01(v[LE_IFX_CRP_TUNE]));
  d->spread = cl_lin_f(-0.083333336f, 0.083333336f, cl_mbi(v[LE_IFX_CRP_SPREAD]));
  d->amount = cl_lin_f(0.0f, 1.0f, cl_m01(v[LE_IFX_CRP_LFO_AMOUNT]));
  d->drive = cl_exp_f(0.177828f, 5.62341f, cl_m01(v[LE_IFX_CRP_DRIVE]));
  d->width = cl_lin_f(0.0f, 1.0f, cl_m01(v[LE_IFX_CRP_WIDTH]));
  const float knob = le_logf(v[LE_IFX_CRP_FILTER_FREQUENCY] / 50.0f) / le_logf(360.0f);
  const float hz = cl_exp_f(50.0f, 18000.0f, cl_m01(knob));
  const float half = cl_exp2(
      cl_lin_f(0.5f, 9.0f, fmaf(v[LE_IFX_CRP_FILTER_WIDTH], 14.941176f, -7.470588f)) * 0.5f);
  const float low = fx_clamp(hz / half, 50.0f, 18000.0f), high = fx_clamp(hz * half, 50.0f, 18000.0f);
  cl_biquad(d->filter[0], 0, (high * 6.2831855f) / d->rate, 0.707f);
  cl_biquad(d->filter[1], 1, (low * 6.2831855f) / d->rate, 0.707f);
  crp_lfo_steps(d);
  d->dirty = 1;
}

/* Nothing rings, and it starts as it was made. */
static void crp_quiet(corpus* d) {
  memset(d->bank, 0, sizeof(d->bank));
  memset(d->pipe, 0, sizeof(d->pipe));
  d->left = crp_is_bank(d) ? CRP_MODES_EVERY : CRP_LINES_EVERY;
  d->choose = d->listen = 1;
  d->listen_left = 0;
  /* the modes are there at once, though nothing strikes them yet */
  if (d->v.now[LE_IFX_CRP_GATE] == 0.0f) d->dirty = 2;
}

static int crp_reset(void* p) {
  corpus* d = (corpus*)p;
  memset(d->filter_z, 0, sizeof(d->filter_z));
  d->tuned[0] = d->tuned[1] = 0.0f;
  d->wet = d->dry = d->wet_step = d->dry_step = d->wet_goal = d->dry_goal = 0.0f;
  d->mix_left = CRP_MIX_EVERY;
  le_collision_limiter_reset(&d->limiter, (int32_t)d->rate);
  crp_coefficients(d);
  crp_quiet(d);
  crp_choose(d);
  return 1;
}

static void crp_init(void* p, int32_t sample_rate, const float* v) {
  corpus* d = (corpus*)p;
  d->rate = (float)sample_rate;
  d->bpm = 120.0f;
  d->seed = 1;
  d->type = (int32_t)v[LE_IFX_CRP_TYPE];
  d->filtered = v[LE_IFX_CRP_FILTER_ON];
  d->filtered_step = 1.0f / (d->rate * 0.01f);
  const float t = le_tanf(94.24778f / d->rate);
  d->rumble_b = 1.0f / (t + 1.0f);
  d->rumble_a = (t - 1.0f) / (t + 1.0f);
  for (int c = 0; c < 2; ++c) {
    d->drawn_before[c] = crp_draw(d);
    d->drawn[c] = crp_draw(d);
  }
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_CRP_PARAMS);
  crp_lfo_start(d);
  (void)crp_reset(d);
}

static void crp_set_values(void* p, const float* v) {
  corpus* d = (corpus*)p;
  const float* now = d->v.now;
  const int modes = v[LE_IFX_CRP_TYPE] != now[LE_IFX_CRP_TYPE] ||
                    v[LE_IFX_CRP_QUALITY] != now[LE_IFX_CRP_QUALITY];
  const int gate = v[LE_IFX_CRP_GATE] != now[LE_IFX_CRP_GATE];
  int lfo = 0;
  static const int32_t of[] = {LE_IFX_CRP_LFO_OFFSET, LE_IFX_CRP_LFO_PHASE, LE_IFX_CRP_LFO_SPIN_ON,
                               LE_IFX_CRP_LFO_SYNC};
  for (size_t i = 0; i < sizeof(of) / sizeof(of[0]); ++i) lfo |= v[of[i]] != now[of[i]];
  if (v[LE_IFX_CRP_LISTEN_L] != d->v.goal[LE_IFX_CRP_LISTEN_L] ||
      v[LE_IFX_CRP_LISTEN_R] != d->v.goal[LE_IFX_CRP_LISTEN_R]) {
    d->listen = 1;
  }
  if (v[LE_IFX_CRP_RATIO] != d->v.goal[LE_IFX_CRP_RATIO]) d->choose = 1;
  fx_glide_to(&d->v, v, crp_jumps);
  if (lfo) crp_lfo_start(d);
  d->type = (int32_t)v[LE_IFX_CRP_TYPE];
  crp_coefficients(d);
  if (modes) {
    crp_quiet(d);
    d->left = 0;
  }
  if (gate) d->left = 0;
}

static void crp_set_tempo(void* p, float bpm) {
  corpus* d = (corpus*)p;
  bpm = bpm > 0.0f ? bpm : 120.0f;
  if (bpm == d->bpm) return;
  d->bpm = bpm;
  crp_lfo_steps(d);
}

/* Sets the resonators anew where it is time and anything changed. */
static void crp_tune(corpus* d, const float* pitch) {
  const int now = d->left < 1, held = d->v.now[LE_IFX_CRP_GATE] == 0.0f;
  const int first = d->dirty == 2, bank = crp_is_bank(d);
  d->left = now ? (bank ? CRP_MODES_EVERY : CRP_LINES_EVERY) - 1 : d->left - 1;
  if (!now && !first) return;
  const int fresh = d->dirty != 0;
  if (now) {
    d->dirty = 0;
    if (bank && fresh) {
      const int chosen = d->choose;
      if (chosen) crp_choose(d);
      crp_strike(d);
      if (chosen || d->listen) crp_listen(d, !chosen);
      /* the ratio may still be on its way */
      d->choose = d->v.left > 0 && d->choose;
      d->listen = d->v.left > 0 && d->listen;
    }
  } else {
    d->dirty = 1;
    if (!bank) return;
    crp_listen(d, 0);
  }
  for (int c = 0; c < 2; ++c) {
    const float at = fx_clamp(pitch[c], -5.0f, 5.583333f);
    if (!fresh && fabsf(at - d->tuned[c]) <= CRP_MOVED) continue;
    if (bank) {
      crp_bank_tune(d, c, at, held);
    } else {
      crp_pipe_tune(d, c, pitch[c], at, held);
    }
    d->tuned[c] = at;
  }
}

static void crp_mix(corpus* d) {
  if (d->mix_left == 0) {
    const float x = cl_m01(d->v.now[LE_IFX_CRP_DRY_WET]) * CL_K127 * 0.25f;
    d->wet_goal = crp_quarter(x);
    d->dry_goal = crp_quarter(0.25f - x);
    d->wet_step = (d->wet_goal - d->wet) / (float)CRP_MIX_EVERY;
    d->dry_step = (d->dry_goal - d->dry) / (float)CRP_MIX_EVERY;
    d->mix_left = CRP_MIX_EVERY;
  }
  if (--d->mix_left == 0) {
    d->wet = d->wet_goal;
    d->dry = d->dry_goal;
  } else {
    d->wet += d->wet_step;
    d->dry += d->dry_step;
  }
}

static float crp_filter(corpus* d, int c, float x) {
  float y = x;
  for (int s = 0; s < 2; ++s) y = cl_biquad_tick(d->filter[s], d->filter_z[s][c], y, y + CL_TINY);
  return d->filtered >= 1.0f ? y : x + (y - x) * d->filtered;
}

static void crp_run(corpus* d, float* left, float* right, int32_t frames) {
  const float* v = d->v.now;
  const int moves = v[LE_IFX_CRP_LFO_ON] != 0.0f, bank = crp_is_bank(d);
  const float own = d->width * 0.5f + 0.5f, other = 0.5f - d->width * 0.5f;
  const float filtered = v[LE_IFX_CRP_FILTER_ON];
  for (int32_t i = 0; i < frames; ++i) {
    const float x[2] = {left[i], right[i]};
    float lfo[2] = {0.0f, 0.0f}, y[2];
    if (moves) crp_lfo_run(d, lfo);
    const float pitch[2] = {(d->spread + lfo[0]) + d->pitch, (lfo[1] - d->spread) + d->pitch};
    crp_tune(d, pitch);
    crp_listen_on(d);
    crp_mix(d);
    if (d->filtered != filtered) {
      d->filtered = d->filtered < filtered ? fminf(d->filtered + d->filtered_step, filtered)
                                           : fmaxf(d->filtered - d->filtered_step, filtered);
    }
    for (int c = 0; c < 2; ++c) {
      float in = d->drive * (d->wet * x[c]);
      if (d->filtered > 0.0f) in = crp_filter(d, c, in);
      y[c] = bank ? crp_bank_run(d, c, in) : crp_pipe_run(d, c, in);
    }
    left[i] = (fmaf(y[1], other, own * y[0]) + CL_TINY) + d->dry * x[0];
    right[i] = (fmaf(y[0], other, y[1] * own) + CL_TINY) + d->dry * x[1];
    le_collision_limiter_tick(&d->limiter, &left[i], &right[i]);
  }
}

static void crp_process(void* p, float* left, float* right, int32_t frames) {
  corpus* d = (corpus*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) crp_coefficients(d);
    crp_run(d, left + at, right + at, n);
    at += n;
  }
}

static int32_t crp_latency(int32_t sample_rate, const float* v) {
  (void)v;
  return sample_rate > 160000 ? 256 : sample_rate > 80000 ? 128 : 64;
}

const le_inst_fx le_ifx_corpus = {
    .id = LE_INST_FX_CORPUS,
    .params = LE_IFX_CRP_PARAMS,
    .size = crp_size,
    .def = crp_default,
    .clamp = crp_clamp,
    .init = crp_init,
    .set_values = crp_set_values,
    .set_tempo = crp_set_tempo,
    .reset = crp_reset,
    .process = crp_process,
    .latency = crp_latency,
};
