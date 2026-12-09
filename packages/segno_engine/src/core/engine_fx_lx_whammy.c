/* The Looper X Whammy: see engine_fx_lx_whammy.h. Every multiply and add
 * rounds on its own: fusing them into FMAs moves the output off the
 * Looper X's, so this file never contracts a multiply-add. */
#include "engine_fx_lx_whammy.h"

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

/* The lowest pitch the splice search is built for, Hz. */
#define WHAMMY_FMIN 60.0f
/* Below this pedal position the pitch does not move. */
#define WHAMMY_THRESHOLD 0.2f

/* Part of the detection filter runs on the vector unit, whose lanes flush
 * subnormal inputs and results to zero. */
static float lane(float x) {
  return fabsf(x) < 1.17549435e-38f ? 0.0f * x : x;
}

/* [buf] (a ring of [n] written at [head]) read [pos] samples back,
 * interpolated. */
static float read_lerp(float pos, const float* buf, int n, int head) {
  const float whole = truncf(pos);
  const float frac = pos - whole;
  const uint32_t u = 0.0f < whole ? (uint32_t)whole : 0u;
  int i1 = head - (int)u;
  if (u > (uint32_t)head) i1 += n;
  int i2 = head - (int)(u + 1);
  if (u + 1 > (uint32_t)head) i2 += n;
  const float y = (1.0f - frac) * buf[i1];
  return y + frac * buf[i2];
}

/* The same, the nearest sample at or after [pos] back. */
static float read_near(float pos, const float* buf, int n, int head) {
  const uint32_t u = 0.0f < pos ? (uint32_t)pos : 0u;
  int i = head - (int)u;
  if (u > (uint32_t)head) i += n;
  return buf[i];
}

/* An RBJ low-pass at [f] Hz, quality [q]: {a1, a2, b0, b1, b2}. */
static void lowpass(float f, float fs, float q, float* c) {
  float s, co;
  le_lx_sincosf((f * 6.28318548f) / fs, &s, &co);
  const float alpha = (s * 0.5f) / q;
  const float inv = 1.0f / (alpha + 1.0f);
  const float k = (1.0f - co) * inv;
  c[0] = (co * -2.0f) * inv;
  c[1] = (1.0f - alpha) * inv;
  c[2] = 0.5f * k;
  c[3] = k;
  c[4] = 0.5f * k;
}

float le_lx_whammy_ratio(float semitones, float pedal) {
  if (!(pedal > WHAMMY_THRESHOLD)) return 1.0f;
  const float s = ((pedal - WHAMMY_THRESHOLD) / (1.0f - WHAMMY_THRESHOLD)) *
                  semitones;
  return le_lx_expf(s * 0.0577623099f);
}

void le_lx_whammy_voice_prepare(le_lx_whammy_voice* v, float fs,
                                float ratio) {
  const int line_len = (int)lroundf((8.0f / WHAMMY_FMIN) * fs) + 1;
  v->line_len = line_len;
  memset(v->line, 0, (size_t)line_len * sizeof v->line[0]);
  memset(v->det, 0, (size_t)line_len * sizeof v->det[0]);
  v->head = 0;
  float c[5];
  lowpass(10000.0f, fs, 0.707106769f, c);
  v->a1 = c[0];
  v->a2 = c[1];
  v->b0 = c[2];
  v->b1 = c[3];
  v->b2 = c[4];
  v->x1 = v->x2 = v->y1 = v->y2 = 0.0f;

  /* The crossfade's gain: a Hann window over half a 60 Hz period, read
   * from its end: 1, then window[n - 2] down to window[0] = 0, then 0. */
  const int period = (int)lroundf(fs / WHAMMY_FMIN);
  const float half = (float)period * 0.5f;
  const uint32_t n = 0.0f < half ? (uint32_t)half : 0u;
  float* const fade = v->fade;
  fade[0] = 1.0f;
  if (n > 1) {
    const float w = 6.28318548f / (float)(uint32_t)(n * 2 - 1);
    for (uint32_t k = 1; k < n; k++) {
      const uint32_t i = n - 1 - k;
      fade[k] = i == 0 ? 0.0f : (1.0f - le_lx_cosf(w * (float)(int)i)) * 0.5f;
    }
  }
  fade[n] = 0.0f;
  v->fade_len = (int)n;

  /* The detection filter: a 41-tap sinc at 1 kHz. */
  memset(v->fir, 0, sizeof v->fir);
  v->fir_pos = 0;
  const float wc = 6283.18555f / fs;
  for (int i = 0; i < LE_LX_WHAMMY_FIR_HALF; i++) {
    const float x = (float)i - 20.0f;
    if (fabsf(x) < 1.1920929e-07f) {
      v->h[i] = wc * 0.318309873f;
    } else {
      v->h[i] = (le_lx_sinf(wc * x) * 0.318309873f) / x;
    }
  }
  v->env = 0.0f;
  v->attack = le_lx_expf(-230.258499f / fs);
  v->release = le_lx_expf(-0.51168561f / fs);

  const float span = fs / WHAMMY_FMIN;
  v->win = (int)(span * 0.375f);
  v->lag = (int)(span * 0.625f);
  if (fs <= 8000.0f) {
    v->stride = 1;
  } else {
    const float t = fs / 4000.0f;
    v->stride = 0.0f < t ? (int)(uint32_t)t : 0;
  }
  const int d_min = (int)((float)n + 1.0f);
  v->d_min = d_min;
  v->d_max = d_min + v->lag;
  v->d_up = (float)d_min + fs / WHAMMY_FMIN;
  v->d = v->d_old = (float)(d_min + 1);
  v->fade_pos = v->fade_step = v->jump = 0.0f;
  v->rate = ratio - 1.0f;
}

int le_lx_whammy_latency(float fs) {
  const int period = (int)lroundf(fs / WHAMMY_FMIN);
  const float half = (float)period * 0.5f;
  const uint32_t n = 0.0f < half ? (uint32_t)half : 0u;
  return (int)n + 2 + (int)lroundf(fs * 4.5e-5f);
}

void le_lx_whammy_voice_set_ratio(le_lx_whammy_voice* v, float ratio) {
  v->rate = ratio - 1.0f;
}

/* The far tap of pair [k] (40 - k samples back from the newest at [w]),
 * wrapped. */
static int far_tap(int w, int k) {
  const int last = LE_LX_WHAMMY_FIR - 1;
  return w >= last - k ? w + k - last : w + LE_LX_WHAMMY_FIR + k - last;
}

/* [groups] runs of four pairs from pair [k] (the near tap at [near] - k),
 * on the vector unit: four lanes of (a + b) * h, then
 * (l0 + l2) + (l1 + l3). */
static float pair_lanes(const float* fir, const float* h, int w, int near,
                        int k, int groups) {
  float acc[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  for (int g = 0; g < groups; g++, k += 4) {
    for (int i = 0; i < 4; i++) {
      const float a = fir[near - (k + i)];
      const float b = fir[far_tap(w, k + i)];
      const float s = lane(lane(b) + lane(a));
      acc[i] = lane(lane(acc[i]) + lane(s * lane(h[k + i])));
    }
  }
  return lane(lane(lane(acc[0]) + lane(acc[2])) +
              lane(lane(acc[1]) + lane(acc[3])));
}

/* The detection filter's output for the newest sample [y]. Taps pair up
 * around the centre (k back and 40 - k back); the pairs run four at a
 * time where the ring does not wrap in between. */
static float detect(le_lx_whammy_voice* v, float y) {
  const int len = LE_LX_WHAMMY_FIR, half = LE_LX_WHAMMY_FIR_HALF,
            last = len - 1;
  const int w = v->fir_pos;
  float* const fir = v->fir;
  const float* const h = v->h;
  fir[w] = y;
  const int oldest = w >= last ? w - last : w + 1;
  float acc = (y + fir[oldest]) * h[0];
  /* The pairs before the near tap wraps, then the rest. */
  int k = 1;
  if (w != 0) {
    const int top = half - 1 >= w ? w : half - 1;
    if (top >= 4) {
      const int groups = top >> 2;
      acc = acc + pair_lanes(fir, h, w, w, k, groups);
      k += 4 * groups;
    }
    for (; k <= top; k++) acc = acc + (fir[w - k] + fir[far_tap(w, k)]) * h[k];
  }
  if (k < half) {
    const int near = w + len;
    const int rem = half - k;
    if (rem >= 4) {
      const int groups = rem >> 2;
      acc = acc + pair_lanes(fir, h, w, near, k, groups);
      k += 4 * groups;
    }
    for (; k < half; k++) {
      acc = acc + (fir[near - k] + fir[far_tap(w, k)]) * h[k];
    }
  }
  /* Normalised by its envelope (fast attack, slow release). */
  const float m = fabsf(acc);
  const float co = m > v->env ? v->attack : v->release;
  const float env = m + (v->env - m) * co;
  v->env = env;
  v->fir_pos = w + 1 == len ? 0 : w + 1;
  return env > 0.0f ? acc / env : 0.0f;
}

float le_lx_whammy_voice_tick(le_lx_whammy_voice* v, float x) {
  /* Two cascaded biquads. */
  float s15 = v->x1 * v->b1;
  float s14 = v->x1 * v->a1;
  float s8 = v->y2 * v->b2;
  s15 = s15 + v->x2 * v->b2;
  s14 = s14 + v->x2 * v->a2;
  s8 = s8 + v->y1 * v->b1;
  const float x1 = v->x1, y1 = v->y1, y2 = v->y2;
  v->x2 = x1;
  s15 = s15 - y1 * v->a1;
  const float w0 = x - s14;
  v->x1 = w0;
  s15 = s15 - y2 * v->a2;
  s15 = s15 + w0 * v->b0;
  s8 = s8 + s15 * v->b0;
  v->y1 = s15;
  v->y2 = y1;
  const float y = s8;
  v->line[v->head] = y;
  v->det[v->head] = detect(v, y);

  /* The read, crossfading from the old delay after a splice. */
  float out;
  const float n = (float)(uint32_t)v->fade_len;
  if (!(v->fade_pos < 0.0f) && v->fade_pos < n) {
    const float r = v->rate;
    float step = 1.0f;
    if (r > 0.1f || r < -0.05f) {
      /* The fade lasts as long as the jump takes to play out. */
      float t = v->jump / fabsf(r);
      if (!(t <= n)) t = n;
      if (t < 0.0f) t = 0.0f;
      step = n / t;
    }
    v->fade_step = step;
    const float g = read_lerp(v->fade_pos, v->fade, v->fade_len + 1,
                              v->fade_len);
    out = read_lerp(v->d, v->line, v->line_len, v->head) * g;
    const float old = read_lerp(v->d_old, v->line, v->line_len, v->head);
    float d_old = v->d_old - v->rate;
    const float pos = v->fade_pos + v->fade_step;
    out = out + (1.0f - g) * old;
    v->fade_pos = pos;
    if (d_old <= 0.0f) d_old = 0.0f;
    v->d_old = d_old;
  } else {
    out = read_lerp(v->d, v->line, v->line_len, v->head);
  }

  float d = v->d - v->rate;
  if (d < 0.0f) d = 0.0f;
  v->d = d;
  v->head = v->head + 1 == v->line_len ? 0 : v->head + 1;
  const float* const det = v->det;
  const int len = v->line_len, head = v->head, stride = v->stride;

  if (d <= (float)v->d_min && v->rate > 0.0f) {
    /* Too close: jump back up to where the detection signal best matches
     * the current read point, nearest d_up on a tie. */
    float to = v->d_up;
    v->fade_pos = 0.0f;
    float best = INFINITY;
    for (int j = v->lag; j >= 0; j -= stride) {
      float diff = 0.0f;
      const float fj = (float)j;
      for (int i = v->win; i >= 0; i -= stride) {
        const float fi = (float)i;
        const float a = read_near(d - fi, det, len, head);
        const float b = read_near((v->d_up - fj) - fi, det, len, head);
        diff = diff + fabsf(a - b);
      }
      if (best > diff) {
        to = v->d_up - (float)j;
        best = diff;
      }
    }
    v->jump = to - d;
    v->d_old = d;
    v->d = to;
    d = to;
  }
  if ((float)v->d_max < d && v->rate < 0.0f) {
    /* Too far: jump forward the same way, first best on a tie. */
    v->fade_pos = 0.0f;
    const uint32_t lag = (uint32_t)v->lag, win = (uint32_t)v->win;
    const uint32_t reach = lag + win;
    float to = (float)(int)reach;
    if (lag != 0) {
      float best = INFINITY;
      for (uint32_t j = 0; j < lag; j += (uint32_t)stride) {
        float diff = 0.0f;
        for (uint32_t i = 0; i < win; i += (uint32_t)stride) {
          const float a = read_near(d - (float)i, det, len, head);
          const uint32_t back = reach + 1 - j - i;
          const int at = back > (uint32_t)head
                             ? (int)((j + i) + ((uint32_t)head + (uint32_t)len -
                                                (reach + 1)))
                             : (int)((j + i) + ((uint32_t)head - (reach + 1)));
          diff = diff + fabsf(a - det[at]);
        }
        if (diff < best) {
          best = diff;
          to = (float)(uint32_t)(1 - j + reach);
        }
      }
    }
    v->jump = d - to;
    v->d = to;
    v->d_old = d;
  }
  return out;
}

void le_lx_whammy_prepare(le_lx_whammy* w, float fs, float semitones,
                          float pedal) {
  w->semitones = semitones;
  w->pedal = pedal;
  const float ratio = le_lx_whammy_ratio(semitones, pedal);
  for (int c = 0; c < 2; c++) le_lx_whammy_voice_prepare(&w->v[c], fs, ratio);
}

void le_lx_whammy_set(le_lx_whammy* w, float semitones, float pedal) {
  w->semitones = semitones;
  w->pedal = pedal;
  const float ratio = le_lx_whammy_ratio(semitones, pedal);
  for (int c = 0; c < 2; c++) le_lx_whammy_voice_set_ratio(&w->v[c], ratio);
}

void le_lx_whammy_process(le_lx_whammy* w, float* l, float* r, int n) {
  for (int i = 0; i < n; i++) {
    l[i] = le_lx_whammy_voice_tick(&w->v[0], l[i]);
    r[i] = le_lx_whammy_voice_tick(&w->v[1], r[i]);
  }
}
