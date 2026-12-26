/*
 * instrument_fx_vinyl.c — Vinyl Distortion after an instrument (SEG-109,
 * LE_INST_FX_VINYL in instrument_fx.h): what a needle adds to a record. The
 * tracing error moves the middle's delay by a band of what it plays; the
 * pinch adds a rectified band of the middle to the sides; and there is
 * crackle, which goes on without a sound. The sound plays 3 ms late.
 */
#include "instrument_fx_dsp.h"

#define VNL_BASE_MS 3.0f
#define VNL_LINE_MS 7.0f

enum { VNL_SLOW = 100 }; /* frames the crackle's height keeps */

typedef struct vinyl {
  fx_glide v;
  float rate;
  float ms;            /* frames */
  fx_biquad pinch_band, trace_band, trace_high;
  float pinch, trace;  /* how much of each */
  fx_biquad tick_notch, pop_band;
  float ticks, pops;   /* what a random number passes for one */
  float back;          /* frames the middle is late */
  float pinch_z[4], trace_z[4], high_z[4];
  float tick_z[2][4], pop_z[2][4];
  float height, phase; /* the ticks', and of its slow sine */
  int32_t slow;        /* frames until it moves again */
  int32_t random;
  int32_t size, at;    /* of each line, and the newest frame */
  float* line[2];      /* the middle's and the sides' */
} vinyl;

static int32_t vnl_frames(int32_t rate) { return (int32_t)((float)rate * 0.001f * VNL_LINE_MS) + 2; }

static size_t vnl_size(int32_t rate) {
  return sizeof(vinyl) + 2 * (size_t)vnl_frames(rate) * sizeof(float);
}

static float vnl_default(int32_t p) {
  switch (p) {
    case LE_IFX_VNL_PINCH_FREQUENCY:
      return 7500.0f;
    case LE_IFX_VNL_PINCH_WIDTH:
      return 3.0f;
    case LE_IFX_VNL_TRACE_FREQUENCY:
      return 684.0f;
    case LE_IFX_VNL_TRACE_WIDTH:
      return 0.32f;
    case LE_IFX_VNL_DENSITY:
      return 10.0f;
    case LE_IFX_VNL_ON:
    case LE_IFX_VNL_PINCH_ON:
    case LE_IFX_VNL_TRACE_ON:
    case LE_IFX_VNL_DRIVE:
      return 1.0f;
    default:
      return 0.0f;
  }
}

static float vnl_clamp(int32_t p, float v) {
  switch (p) {
    case LE_IFX_VNL_PINCH_FREQUENCY:
    case LE_IFX_VNL_TRACE_FREQUENCY:
      return fx_clamp(v, 50.0f, 18000.0f);
    case LE_IFX_VNL_PINCH_WIDTH:
    case LE_IFX_VNL_TRACE_WIDTH:
      return fx_clamp(v, 0.1f, 3.0f);
    case LE_IFX_VNL_PINCH:
    case LE_IFX_VNL_TRACE:
    case LE_IFX_VNL_DRIVE:
    case LE_IFX_VNL_CRACKLE:
      return fx_clamp(v, 0.0f, 1.0f);
    case LE_IFX_VNL_DENSITY:
      return fx_clamp(v, 0.0f, 50.0f);
    default:
      return fx_switch(v);
  }
}

static int vnl_jumps(int32_t p) {
  switch (p) {
    case LE_IFX_VNL_ON:
    case LE_IFX_VNL_PINCH_ON:
    case LE_IFX_VNL_HARD:
    case LE_IFX_VNL_MONO:
    case LE_IFX_VNL_TRACE_ON:
      return 1;
    default:
      return 0;
  }
}

static int vnl_is(const vinyl* d, int32_t p) { return d->v.now[p] >= 0.5f; }

/* ---- the settings ---- */

/* `v`'s place on the logarithmic range lo..hi, as one on low..high. */
static float vnl_wider(float v, double lo, double hi, double low, double high) {
  const float place = (float)(le_log10((double)v / lo) / le_log10(hi / lo));
  return fx_clamp((float)(low * le_exp10((double)place * le_log10(high / low))), (float)low,
                  (float)high);
}

/* A band is placed and is as wide as on a wider range than it reads. */
static fx_biquad vnl_band(const vinyl* d, int32_t frequency, int32_t width) {
  return fx_band_design(vnl_wider(d->v.now[frequency], 50.0, 18000.0, 20.0, 18000.0),
                        vnl_wider(d->v.now[width], 0.1, 3.0, 0.1, 12.0), d->rate);
}

static fx_biquad vnl_notch(float hz, float rate) {
  const float w = fminf(hz * 6.2831855f * (1.0f / rate), 3.1101768f), s = le_sinf(w);
  const float h = le_sinhf(w * 0.14902665f / s) * s; /* 0.43 octaves */
  const float n = 1.0f / (h + 1.0f), turn = le_cosf(w) * -2.0f * n;
  return (fx_biquad){.b0 = n, .b1 = turn, .b2 = n, .a1 = turn, .a2 = (1.0f - h) * n};
}

static void vnl_coefficients(vinyl* d) {
  const float* v = d->v.now;
  d->pinch_band = vnl_band(d, LE_IFX_VNL_PINCH_FREQUENCY, LE_IFX_VNL_PINCH_WIDTH);
  d->trace_band = vnl_band(d, LE_IFX_VNL_TRACE_FREQUENCY, LE_IFX_VNL_TRACE_WIDTH);
  d->pinch = v[LE_IFX_VNL_PINCH] * 4.0f * v[LE_IFX_VNL_DRIVE];
  d->trace = v[LE_IFX_VNL_TRACE] * v[LE_IFX_VNL_DRIVE];
  const float density = v[LE_IFX_VNL_DENSITY];
  d->tick_notch = vnl_notch(2000.0f * le_powf(8.5f, density / 50.0f), d->rate);
  d->ticks = 1.0f - density / 1000.0f;
  d->pops = 1.0f - density / 100000.0f;
}

static int vnl_reset(void* p) {
  vinyl* d = (vinyl*)p;
  memset(d->pinch_z, 0, sizeof(d->pinch_z));
  memset(d->trace_z, 0, sizeof(d->trace_z));
  memset(d->high_z, 0, sizeof(d->high_z));
  memset(d->tick_z, 0, sizeof(d->tick_z));
  memset(d->pop_z, 0, sizeof(d->pop_z));
  memset(d->line[0], 0, 2 * (size_t)d->size * sizeof(float));
  d->back = d->ms * VNL_BASE_MS;
  return 1;
}

static void vnl_init(void* p, int32_t sample_rate, const float* v) {
  vinyl* d = (vinyl*)p;
  d->rate = (float)sample_rate;
  d->ms = d->rate * 0.001f;
  d->random = 1;
  d->size = vnl_frames(sample_rate);
  d->line[0] = (float*)(d + 1);
  d->line[1] = d->line[0] + d->size;
  d->trace_high = fx_biquad_design(50.0f, d->rate, 1);
  d->pop_band = fx_band_design(650.0f, 0.5f, d->rate);
  fx_glide_init(&d->v, sample_rate, v, LE_IFX_VNL_PARAMS);
  vnl_coefficients(d);
  (void)vnl_reset(d);
}

static void vnl_set_values(void* p, const float* v) {
  vinyl* d = (vinyl*)p;
  fx_glide_to(&d->v, v, vnl_jumps);
  vnl_coefficients(d);
}

/* ---- the needle ---- */

static float vnl_read(const vinyl* d, const float* line, float back) {
  const int32_t i = (int32_t)back;
  const int32_t at = d->at >= i ? d->at - i : d->at - i + d->size;
  const float now = line[at], then = line[at > 0 ? at - 1 : d->size - 1];
  return fmaf(then - now, back - (float)i, now);
}

/* How late the middle is in the next frame, from what it plays in this. */
static float vnl_traced(vinyl* d, float middle, int hard) {
  if (!vnl_is(d, LE_IFX_VNL_TRACE_ON)) return hard ? 3.0f : d->ms * VNL_BASE_MS;
  const float u = fx_biquad_fused(&d->trace_high, d->high_z, middle);
  const float ms = fx_biquad_fused(&d->trace_band, d->trace_z, u) * d->trace + VNL_BASE_MS;
  if (hard) return d->ms * (ms >= 7.0f ? 6.9f : fmaxf(ms, 0.01f));
  return d->ms * fx_clamp(ms, 0.01f, 6.0f);
}

static void vnl_play(vinyl* d, float* left, float* right) {
  const int pinches = vnl_is(d, LE_IFX_VNL_PINCH_ON);
  /* neither passes the sound on as it is, and at once */
  if (!pinches && !vnl_is(d, LE_IFX_VNL_TRACE_ON)) return;
  const int hard = pinches && vnl_is(d, LE_IFX_VNL_HARD);
  d->at = d->at + 1 < d->size ? d->at + 1 : 0;
  d->line[0][d->at] = *left + *right;
  d->line[1][d->at] = *left - *right;
  float side = vnl_read(d, d->line[1], d->ms * VNL_BASE_MS);
  float middle = vnl_read(d, d->line[0], d->back);
  d->back = vnl_traced(d, middle, hard);
  if (pinches) {
    const float even = vnl_read(d, d->line[0], d->ms * VNL_BASE_MS);
    const float y = fx_biquad_fused(&d->pinch_band, d->pinch_z, even) * d->pinch;
    const float bent = hard ? y * y : fabsf(y);
    if (vnl_is(d, LE_IFX_VNL_MONO)) middle += bent;
    else side += bent;
  }
  *left = (middle + side) * 0.5f;
  *right = (middle - side) * 0.5f;
}

/* ---- the crackle ---- */

/* The ticks get a little higher and lower ten seconds long. */
static float vnl_height(vinyl* d) {
  if (d->slow == 0) {
    d->slow = VNL_SLOW;
    const float p = d->phase + 51.2f / (float)((int32_t)d->rate / VNL_SLOW);
    d->phase = p >= 512.0f ? p - 512.0f : p;
    d->height = fmaf(fx_sine(d->phase), 0.01f, 0.04f);
  }
  --d->slow;
  return d->height;
}

static void vnl_crackle(vinyl* d, float volume, float* left, float* right) {
  const float height = vnl_height(d);
  const float l = fx_random(&d->random) > d->ticks ? height : 0.0f;
  *left += volume * fx_biquad_fused(&d->tick_notch, d->tick_z[0], l);
  const float r = fx_random(&d->random) > d->ticks ? height : 0.0f;
  *right += volume * fx_biquad_fused(&d->tick_notch, d->tick_z[1], r);
  /* A pop on the left rings on both sides, twice as fast as its filter would;
   * one on the right is a single click. That is the device's sound. */
  const float pop = fx_random(&d->random) > d->pops ? 1.0f : 0.0f;
  *left += 5.0f * volume * fx_biquad_fused(&d->pop_band, d->pop_z[0], pop);
  const int click = fx_random(&d->random) > d->pops;
  *right += 5.0f * volume *
            fx_biquad_fused(&d->pop_band, d->pop_z[click], click ? 1.0f : 0.0f);
}

static void vnl_process(void* p, float* left, float* right, int32_t frames) {
  vinyl* d = (vinyl*)p;
  for (int32_t at = 0; at < frames;) {
    int moved;
    const int32_t n = fx_glide_run(&d->v, frames - at, &moved);
    if (moved) vnl_coefficients(d);
    const float volume = d->v.now[LE_IFX_VNL_CRACKLE];
    for (int32_t i = at; i < at + n; ++i) {
      vnl_play(d, &left[i], &right[i]);
      if (volume > 0.0f) vnl_crackle(d, volume, &left[i], &right[i]);
    }
    at += n;
  }
}

static int32_t vnl_latency(int32_t sample_rate, const float* v) {
  (void)v;
  return (int32_t)((float)sample_rate * 0.001f * VNL_BASE_MS);
}

const le_inst_fx le_ifx_vinyl = {
    .id = LE_INST_FX_VINYL,
    .params = LE_IFX_VNL_PARAMS,
    .size = vnl_size,
    .def = vnl_default,
    .clamp = vnl_clamp,
    .init = vnl_init,
    .set_values = vnl_set_values,
    .reset = vnl_reset,
    .process = vnl_process,
    .latency = vnl_latency,
};
