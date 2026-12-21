/* Smart Tune, the Whammy (SEG-132) and the Studio Pitch Shift (SEG-135),
 * sample for sample the Looper X's. Each is checked against reference
 * renders generated at 48 kHz (test_engine_pitch_ref.inc,
 * test_engine_studio_pitch_ref.inc). The stimulus calls no libm
 * function, so every platform renders the same bits and the match is
 * exact. Included by test_engine_core.c after the Mod tests; reuses the
 * dynamics tests' helpers (dyn_state, dyn_run, dyn_free). */

#include "engine_fx_lx_octaver.h"
#include "engine_fx_lx_pitch.h"
#include "engine_fx_lx_vocal_pitch.h"
#include "engine_fx_lx_tune.h"
#include "engine_fx_lx_whammy.h"
#include "test_engine_pitch_ref.inc"
#include "test_engine_pitch_sides_ref.inc"
#include "test_engine_studio_pitch_ref.inc"

#define PITCH_SR 48000

/* A uniform sample in [-1, 1) (xorshift32). */
static float pitch_noise(uint32_t* s) {
  *s ^= *s << 13;
  *s ^= *s >> 17;
  *s ^= *s << 5;
  return (float)(int32_t)*s * (1.0f / 2147483648.0f);
}

/* The reference renders' stimulus at [sr] (the renders used the same at
 * 48 kHz): 0.1 s of silence, then a saw at 207 Hz (311 Hz from 0.8 s) with
 * a 5 Hz triangle vibrato of +-2 %, at 0.3, and noise at 0.01. No
 * multiply and add is fused into one rounding, as in the reference build;
 * the pragma covers only this function. */
#if defined(__GNUC__) && !defined(__clang__)
__attribute__((optimize("fp-contract=off")))
#endif
static void pitch_ref_input(float* x, int n, int sr) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
  uint32_t s = 7u;
  float ph = 0.0f, lp = 0.0f;
  for (int i = 0; i < n; ++i) {
    lp += 5.0f / (float)sr;
    if (lp >= 1.0f) lp -= 1.0f;
    const float tri = lp < 0.5f ? 4.0f * lp - 1.0f : 3.0f - 4.0f * lp;
    const float f = (i < 4 * sr / 5 ? 207.0f : 311.0f) * (1.0f + 0.02f * tri);
    ph += f / (float)sr;
    if (ph >= 1.0f) ph -= 1.0f;
    const float v = 0.3f * (2.0f * ph - 1.0f) + 0.01f * pitch_noise(&s);
    x[i] = i < sr / 10 ? 0.0f : v;
  }
}

static void pitch_tune_params(float* p, const float* v) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  for (int k = 0; k < 4; ++k) p[k] = v[k];
  p[4] = 0.25f; /* Tracking: Default */
  p[5] = 0.5f;  /* Audio Type: Mid */
}

static void pitch_whammy_params(float* p, const float* v) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  p[0] = v[0];
  p[1] = v[1];
}

static void pitch_studio_params(float* p, const float* v) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  p[0] = v[0];
  p[1] = v[1];
}

static void pitch_dual_params(float* p, const float* v) {
  memset(p, 0, sizeof(float) * LE_FX_PARAMS);
  for (int k = 0; k < 4; ++k) p[k] = v[k];
}

/* The first reference setting of [type] (the Dual Octaver's: Octave 1 down,
 * all wet; with both voices, how they add depends on the splices). */
static void pitch_first_params(int32_t type, float* p) {
  if (type == LE_FX_SMART_TUNE) {
    pitch_tune_params(p, PITCH_REF_TUNE[0]);
  } else if (type == LE_FX_WHAMMY) {
    pitch_whammy_params(p, PITCH_REF_WHAMMY[0]);
  } else if (type == LE_FX_DUAL_OCTAVER) {
    pitch_dual_params(p, (const float[4]){0.0f, 1.0f, 1.0f, 0.0f});
  } else {
    pitch_studio_params(p, STUDIO_REF[0]);
  }
}

static const char* pitch_kind_name(int32_t type) {
  return type == LE_FX_SMART_TUNE     ? "smart tune"
         : type == LE_FX_WHAMMY       ? "whammy"
         : type == LE_FX_DUAL_OCTAVER ? "dual octaver"
         : type == LE_FX_VOCAL_PITCH  ? "vocal pitch"
                                      : "studio pitch";
}

#define PITCH_NKINDS 5
static const int32_t PITCH_KINDS[PITCH_NKINDS] = {
    LE_FX_SMART_TUNE, LE_FX_WHAMMY, LE_FX_STUDIO_PITCH, LE_FX_DUAL_OCTAVER,
    LE_FX_VOCAL_PITCH};

/* [n] frames of [in], on both sides, through a fresh slot of [type] at
 * [p] and [sr]: the left output to [l], the right to [r]. */
static void pitch_run(int32_t type, const float* p, int sr, const float* in,
                      float* l, float* r, int n) {
  le_fx_state* fx = dyn_state(type, sr);
  uint32_t clock = 0;
  dyn_run(fx, type, p, sr, in, l, r, n, &clock);
  dyn_free(fx);
}

/* The stored frames of [y] against reference row [ref]: how many differ,
 * and the error's level, dB under the reference's. */
static int pitch_ref_misses(const float* y, const float* ref, double* db) {
  double e = 0.0, a = 0.0;
  int miss = 0;
  for (int k = 0; k < PITCH_REF_N; ++k) {
    const float v = y[PITCH_REF_FROM + k * PITCH_REF_STEP];
    const double d = (double)v - (double)ref[k];
    miss += v != ref[k];
    e += d * d;
    a += (double)ref[k] * ref[k];
  }
  *db = 10.0 * log10(e / a + 1e-30);
  return miss;
}

/* ---- Against the reference ---- */

/* Each setting renders what the reference renders, to the bit, on both
 * sides. The first setting is Smart Tune's defaults: Speed at 32 ms, the
 * Looper X's, C Major, 440 Hz. The last two are away from the default
 * Tracking and Audio Type. */
static void test_smart_tune_matches_the_reference(void) {
  printf("test_smart_tune_matches_the_reference\n");
  float d[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_SMART_TUNE, d);
  for (int k = 0; k < 4; ++k) CHECK(d[k] == PITCH_REF_TUNE[0][k]);
  CHECK(d[4] == 0.25f);
  CHECK(d[5] == 0.5f);
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int m = 0; m < 5; ++m) {
    float p[LE_FX_PARAMS];
    if (m < 3) {
      pitch_tune_params(p, PITCH_REF_TUNE[m]);
    } else {
      memset(p, 0, sizeof(p));
      for (int k = 0; k < 6; ++k) p[k] = PITCH_REF_TUNE_MODES[m - 3][k];
    }
    pitch_run(LE_FX_SMART_TUNE, p, PITCH_SR, x, l, r, n);
    double db;
    const int miss = pitch_ref_misses(
        l, m < 3 ? PITCH_REF_TUNE_OUT[m] : PITCH_REF_TUNE_MODES_OUT[m - 3],
        &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
    CHECK(memcmp(l, r, sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  free(l);
  free(r);
}

/* Each setting renders what the reference renders, to the bit, on both
 * sides. The last is below the pedal's 20 %, where the pitch
 * stays. */
static void test_whammy_matches_the_reference(void) {
  printf("test_whammy_matches_the_reference\n");
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int m = 0; m < 4; ++m) {
    float p[LE_FX_PARAMS];
    pitch_whammy_params(p, PITCH_REF_WHAMMY[m]);
    pitch_run(LE_FX_WHAMMY, p, PITCH_SR, x, l, r, n);
    double db;
    const int miss = pitch_ref_misses(l, PITCH_REF_WHAMMY_OUT[m], &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
    CHECK(memcmp(l, r, sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  free(l);
  free(r);
}

/* Each setting renders what the reference renders, to the bit, on both
 * sides: an octave up, +7 semitones at half mix, -4.9 (a step between
 * semitones), an octave down, and unison, where the voice only delays. */
static void test_studio_pitch_matches_the_reference(void) {
  printf("test_studio_pitch_matches_the_reference\n");
  float d[LE_FX_PARAMS];
  le_fx_defaults(LE_FX_STUDIO_PITCH, d);
  CHECK(d[0] == 0.5f && d[1] == 1.0f); /* unison, all wet */
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* l = (float*)malloc(sizeof(float) * (size_t)n);
  float* r = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int m = 0; m < 5; ++m) {
    float p[LE_FX_PARAMS];
    pitch_studio_params(p, STUDIO_REF[m]);
    pitch_run(LE_FX_STUDIO_PITCH, p, PITCH_SR, x, l, r, n);
    double db;
    const int miss = pitch_ref_misses(l, STUDIO_REF_OUT[m], &db);
    printf("  setting %d: %d of %d frames differ (%.1f dB)\n", m, miss,
           PITCH_REF_N, db);
    CHECK(miss == 0);
    CHECK(memcmp(l, r, sizeof(float) * (size_t)n) == 0);
  }
  free(x);
  free(l);
  free(r);
}

/* [x], and for the right side the same 2400 frames later at half the
 * level, so the sides' voices would splice at different places. */
static void pitch_sides_input(float* x, float* right, int n) {
  pitch_ref_input(x, n, PITCH_SR);
  for (int i = 0; i < n; ++i) right[i] = i < 2400 ? 0.0f : 0.5f * x[i - 2400];
}

/* With the sides different, the right reads where the left does, as the
 * reference's does, to the bit; the left is what it is with the sides
 * the same. */
static void pitch_check_sides(int32_t type, const float* p, const float* ref) {
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* right = (float*)malloc(sizeof(float) * (size_t)n);
  float* alone = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_sides_input(x, right, n);
  pitch_run(type, p, PITCH_SR, x, alone, NULL, n);
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  memcpy(params[0], p, sizeof(float) * LE_FX_PARAMS);
  const int32_t types[1] = {type};
  le_fx_state* fx = dyn_state(type, PITCH_SR);
  fx->clocked = 1;
  int left_miss = 0;
  for (int i = 0; i < n; ++i) {
    fx->clock = (uint32_t)i;
    float l = x[i];
    fx_apply_chain(fx, PITCH_SR, PITCH_SR, &l, &right[i], 1, types, params,
                   NULL);
    left_miss += l != alone[i];
  }
  dyn_free(fx);
  double db;
  const int miss = pitch_ref_misses(right, ref, &db);
  printf("  kind %d: %d of %d right frames differ (%.1f dB)\n", (int)type, miss,
         PITCH_REF_N, db);
  CHECK(miss == 0);
  CHECK(left_miss == 0);
  free(x);
  free(right);
  free(alone);
}

static void test_octave_voices_right_follows_the_left(void) {
  printf("test_octave_voices_right_follows_the_left\n");
  float p[LE_FX_PARAMS];
  pitch_whammy_params(p, PITCH_REF_WHAMMY[0]);
  pitch_check_sides(LE_FX_WHAMMY, p, PITCH_SIDES_OUT[0]);
  pitch_studio_params(p, STUDIO_REF[1]);
  pitch_check_sides(LE_FX_STUDIO_PITCH, p, PITCH_SIDES_OUT[1]);
}

/* Moved while it plays, the shift glides and the mix lands at once, as the
 * reference's do, to the bit: one move interrupts the glide before it. */
static void test_studio_pitch_glides_as_the_reference(void) {
  printf("test_studio_pitch_glides_as_the_reference\n");
  const int n = PITCH_REF_LEN;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  static le_lx_pitch k;
  le_lx_pitch_prepare(&k, (float)PITCH_SR,
                      le_lx_pitch_target(STUDIO_REF_MOVES[0].shift),
                      STUDIO_REF_MOVES[0].mix);
  int m = 1;
  for (int i = 0; i < n; ++i) {
    if (m < 4 && i == STUDIO_REF_MOVES[m].at) {
      le_lx_pitch_set(&k, le_lx_pitch_target(STUDIO_REF_MOVES[m].shift),
                      STUDIO_REF_MOVES[m].mix);
      ++m;
    }
    float l = x[i], r = x[i];
    le_lx_pitch_process(&k, &l, &r);
    y[i] = l;
  }
  double db;
  const int miss = pitch_ref_misses(y, STUDIO_REF_OUT[5], &db);
  printf("  %d of %d frames differ (%.1f dB)\n", miss, PITCH_REF_N, db);
  CHECK(miss == 0);
  CHECK(!k.shift.moving);
  free(x);
  free(y);
}

/* The shift moves in the Looper X's steps of 0.1 semitone, whatever the
 * float a setting arrives as: 0.2 is -12 semitones, 0.6 unison, 1 +12. */
static void test_studio_pitch_lands_on_the_steps(void) {
  printf("test_studio_pitch_lands_on_the_steps\n");
  CHECK(le_lx_pitch_target(0.0f) == 0.2f);
  CHECK(le_lx_pitch_target(0.5f) == 0.6f);
  CHECK(le_lx_pitch_target(1.0f) == 1.0f);
  for (int t = -120; t <= 120; ++t) {
    const float v = (float)((t + 120) / 240.0);
    const float want = (float)(0.6 + t / 300.0);
    CHECK(le_lx_pitch_target(v) == want);
    CHECK(le_lx_pitch_target(v + 0.001f) == want);
  }
}

/* At 44.1, 96 and 192 kHz each kind is finite and as loud as at 48 kHz
 * (within 1.5 dB): each works its buffers and filters out from the
 * rate. */
static void test_pitch_kinds_run_at_every_rate(void) {
  printf("test_pitch_kinds_run_at_every_rate\n");
  const int rates[4] = {48000, 44100, 96000, 192000};
  for (int t = 0; t < PITCH_NKINDS; ++t) {
    const int32_t type = PITCH_KINDS[t];
    double at48 = 0.0;
    for (int k = 0; k < 4; ++k) {
      const int sr = rates[k], n = sr + sr / 2;
      float* x = (float*)malloc(sizeof(float) * (size_t)n);
      float* y = (float*)malloc(sizeof(float) * (size_t)n);
      pitch_ref_input(x, n, sr);
      float p[LE_FX_PARAMS];
      pitch_first_params(type, p);
      pitch_run(type, p, sr, x, y, NULL, n);
      double a = 0.0;
      int finite = 1;
      for (int i = sr / 2; i < n; ++i) {
        finite &= isfinite(y[i]) != 0;
        a += (double)y[i] * y[i];
      }
      CHECK(finite);
      const double db = 10.0 * log10(a / (double)(n - sr / 2) + 1e-30);
      printf("  %s at %d: %.2f dB\n", pitch_kind_name(type), sr, db);
      if (k == 0) at48 = db;
      CHECK(db > -30.0);
      CHECK(fabs(db - at48) < 1.5);
      free(x);
      free(y);
    }
  }
}

/* ---- Off and on ---- */

/* [n] frames of [in] through slot 0 of [fx] as [type] at [p] and [sr],
 * switched off for frames [off, on): the left output to [y]. */
static void pitch_run_off_on(le_fx_state* fx, int32_t type, const float* p,
                             int sr, const float* in, float* y, int n,
                             int off, int on) {
  static float params[LE_FX_MAX][LE_FX_PARAMS];
  memcpy(params[0], p, sizeof(float) * LE_FX_PARAMS);
  const int32_t types[1] = {type};
  fx->clocked = 1;
  for (int i = 0; i < n; ++i) {
    fx->clock = (uint32_t)i;
    const int32_t enabled[1] = {i < off || i >= on};
    float l = in[i];
    float r = in[i];
    fx_apply_chain(fx, sr, sr, &l, &r, 1, types, params, enabled);
    y[i] = l;
  }
}

/* How many frames a slot switched off keeps running its kind: the
 * crossfade out, LE_FX_ENABLE_RAMP_MS, step by step as the chain takes
 * it. */
static int pitch_fade_frames(int sr) {
  const float step = 1000.0f / ((float)LE_FX_ENABLE_RAMP_MS * (float)sr);
  float mix = 1.0f;
  int k = 0;
  while (mix > 0.0f) {
    mix -= step;
    if (mix < 0.0f) mix = 0.0f;
    ++k;
  }
  return k;
}

/* How long a slot of [type] switched on passes the dry input: its latency,
 * twice over for the octave voices, which shifting down reach the input
 * late. */
static int pitch_warmup(int32_t type, int sr, const float* p) {
  return le_fx_added_latency(NULL, 0, type, sr, p) *
         (type == LE_FX_SMART_TUNE || type == LE_FX_VOCAL_PITCH ? 1 : 2);
}

/* The first frame a slot of [type] switched on at frame [on] plays its
 * kernel alone: the warm-up, then the crossfade in. */
static int pitch_faded_in(int32_t type, int on, const float* p) {
  return on + pitch_warmup(type, PITCH_SR, p) + pitch_fade_frames(PITCH_SR);
}

/* Switched off and on, Smart Tune goes on from what the Looper X keeps
 * (le_lx_tune_reset): once faded in, the output is the kernel's run with
 * that reset at the switch, to the bit. */
static void test_smart_tune_keeps_its_state_through_off_and_on(void) {
  printf("test_smart_tune_keeps_its_state_through_off_and_on\n");
  const int n = PITCH_REF_LEN, off = 36000, on = 40800;
  const int ran = off + pitch_fade_frames(PITCH_SR);
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float* z = (float*)malloc(sizeof(float) * (size_t)n);
  float* w = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  float p[LE_FX_PARAMS];
  pitch_tune_params(p, PITCH_REF_TUNE[0]);
  le_fx_state* fx = dyn_state(LE_FX_SMART_TUNE, PITCH_SR);
  pitch_run_off_on(fx, LE_FX_SMART_TUNE, p, PITCH_SR, x, y, n, off, on);
  dyn_free(fx);
  /* The kernel alone: run to the end of the fade out, reset, then on from
   * the switch. */
  static le_lx_tune kept;
  const float v[LE_LX_TUNE_PARAMS] = {p[0], 0.25f, 0.5f, p[1], p[2], p[3]};
  memcpy(z, x, sizeof(float) * (size_t)n);
  memcpy(w, x, sizeof(float) * (size_t)n);
  le_lx_tune_prepare(&kept, (float)PITCH_SR, v);
  for (int i = 0; i < ran; ++i) le_lx_tune_process(&kept, &z[i], &w[i], 1);
  le_lx_tune_reset(&kept);
  memcpy(w, x, sizeof(float) * (size_t)n);
  for (int i = on; i < n; ++i) le_lx_tune_process(&kept, &z[i], &w[i], 1);
  int miss = 0;
  for (int i = pitch_faded_in(LE_FX_SMART_TUNE, on, p); i < n; ++i) {
    miss += y[i] != z[i];
  }
  printf("  after the switch: %d frames off the kept run\n", miss);
  CHECK(miss == 0);
  free(x);
  free(y);
  free(z);
  free(w);
}

/* Switched off and on, every pitch kind but Smart Tune starts afresh:
 * once faded in, the output is a fresh kernel's from the switch. */
static void test_pitch_kinds_start_afresh_after_off_and_on(void) {
  printf("test_pitch_kinds_start_afresh_after_off_and_on\n");
  const int n = PITCH_REF_LEN, off = 36000, on = 40800;
  float* x = (float*)malloc(sizeof(float) * (size_t)n);
  float* y = (float*)malloc(sizeof(float) * (size_t)n);
  float* z = (float*)malloc(sizeof(float) * (size_t)n);
  float* w = (float*)malloc(sizeof(float) * (size_t)n);
  pitch_ref_input(x, n, PITCH_SR);
  for (int k = 1; k < PITCH_NKINDS; ++k) {
    const int32_t type = PITCH_KINDS[k];
    float p[LE_FX_PARAMS];
    pitch_first_params(type, p);
    le_fx_state* fx = dyn_state(type, PITCH_SR);
    pitch_run_off_on(fx, type, p, PITCH_SR, x, y, n, off, on);
    dyn_free(fx);
    memcpy(z, x, sizeof(float) * (size_t)n);
    memcpy(w, x, sizeof(float) * (size_t)n);
    if (type == LE_FX_WHAMMY) {
      static le_lx_whammy fresh;
      le_lx_whammy_prepare(&fresh, (float)PITCH_SR, 12.0f, p[0]);
      for (int i = on; i < n; ++i) {
        le_lx_whammy_process(&fresh, &z[i], &w[i], 1);
      }
    } else if (type == LE_FX_DUAL_OCTAVER) {
      static le_lx_octaver fresh;
      le_lx_octaver_prepare(&fresh, (float)PITCH_SR, 0, p[1], p[3], p[2]);
      for (int i = on; i < n; ++i) {
        le_lx_octaver_process(&fresh, &z[i], &w[i]);
      }
    } else if (type == LE_FX_VOCAL_PITCH) {
      static le_lx_vocal_pitch fresh;
      le_lx_vocal_pitch_prepare(&fresh, (float)PITCH_SR, p[0], p[1]);
      for (int i = on; i < n; ++i) {
        le_lx_vocal_pitch_process(&fresh, &z[i], &w[i]);
      }
    } else {
      static le_lx_pitch fresh;
      le_lx_pitch_prepare(&fresh, (float)PITCH_SR, le_lx_pitch_target(p[0]),
                          p[1]);
      for (int i = on; i < n; ++i) le_lx_pitch_process(&fresh, &z[i], &w[i]);
    }
    int miss = 0;
    for (int i = pitch_faded_in(type, on, p); i < n; ++i) miss += y[i] != z[i];
    CHECK(miss == 0);
  }
  free(x);
  free(y);
  free(z);
  free(w);
}

/* ---- Prints and sleep ---- */

/* Each keeps running from lap to lap and through silence, as the Looper X's
 * voices do between passes: a lane holding one is never printed (even the
 * Whammy at unison) and its chain never sleeps. */
static void test_pitch_kinds_keep_running(void) {
  printf("test_pitch_kinds_keep_running\n");
  const int32_t* const kinds = PITCH_KINDS;
  for (int k = 0; k < PITCH_NKINDS; ++k) {
    float p[LE_FX_PARAMS];
    le_fx_defaults(kinds[k], p);
    CHECK(le_fx_entry_free_running(kinds[k], p, PITCH_SR));
    p[0] = 0.0f; /* the pedal down, Smart Tune's fastest Speed */
    CHECK(le_fx_entry_free_running(kinds[k], p, PITCH_SR));
    le_fx_state* fx = dyn_state(kinds[k], PITCH_SR);
    const int32_t chain[2] = {LE_FX_DRIVE, kinds[k]};
    CHECK(le_fx_chain_quiet_frames(fx, 2, chain, NULL, PITCH_SR, PITCH_SR) ==
          -1);
    /* Switched off, it no longer keeps the chain awake. */
    const int32_t on[2] = {1, 0};
    CHECK(le_fx_chain_quiet_frames(fx, 2, chain, on, PITCH_SR, PITCH_SR) > 0);
    dyn_free(fx);
  }
}

/* ---- Switching on ----
 *
 * Each delays its input (the octave voices by about 8 ms at 48 kHz,
 * Smart Tune's grains by about 19 ms, the Vocal Pitch Shift by 32 ms) and starts silent after its reset.
 * Switched on, the slot passes the dry input while the kernel fills, then
 * crossfades, so the output never falls silent: no stretch of the switch
 * stays under -60 dBFS for a quarter of a millisecond, at any rate the
 * kernels run at. */
static void test_pitch_kinds_switch_on_without_a_gap(void) {
  printf("test_pitch_kinds_switch_on_without_a_gap\n");
  static const struct {
    int32_t type;
    float p[6];
  } cases[] = {
      {LE_FX_SMART_TUNE, {0.501716673f, 0.0f, 0.0f, 0.5f, 0.25f, 0.5f}},
      /* Audio Type Very Low, the longest latency, and Very High, the
       * shortest. */
      {LE_FX_SMART_TUNE, {0.501716673f, 0.0f, 0.0f, 0.5f, 0.25f, 0.0f}},
      {LE_FX_SMART_TUNE, {0.501716673f, 0.0f, 0.0f, 0.5f, 0.25f, 1.0f}},
      {LE_FX_WHAMMY, {1.0f, 1.0f}},                   /* an octave up */
      {LE_FX_WHAMMY, {1.0f, 0.0f}},                   /* and down */
      {LE_FX_STUDIO_PITCH, {1.0f, 1.0f}},             /* up */
      {LE_FX_STUDIO_PITCH, {0.0f, 1.0f}},             /* down */
      {LE_FX_DUAL_OCTAVER, {0.0f, 1.0f, 1.0f, 0.0f}}, /* an octave down */
      {LE_FX_DUAL_OCTAVER, {0.0f, 0.0f, 1.0f, 1.0f}}, /* two down */
      {LE_FX_DUAL_OCTAVER, {1.0f, 0.0f, 1.0f, 1.0f}}, /* two up */
      {LE_FX_VOCAL_PITCH, {1.0f, 1.0f}},              /* up */
      {LE_FX_VOCAL_PITCH, {0.5f, 1.0f}},              /* unison */
      {LE_FX_VOCAL_PITCH, {0.0f, 1.0f}},              /* down */
  };
  const int rates[3] = {44100, 48000, 96000};
  for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
    const int32_t type = cases[c].type;
    for (int ri = 0; ri < 3; ++ri) {
      const int sr = rates[ri];
      const int lat = le_fx_added_latency(NULL, 0, type, sr, cases[c].p);
      CHECK(lat > sr / 200 && lat < sr / 27);
      const int n = sr, off = sr / 2, on = off + sr / 10;
      float* x = (float*)malloc(sizeof(float) * (size_t)n);
      float* y = (float*)malloc(sizeof(float) * (size_t)n);
      pitch_ref_input(x, n, sr);
      float p[LE_FX_PARAMS] = {0.0f};
      memcpy(p, cases[c].p, sizeof(cases[c].p));
      le_fx_state* fx = dyn_state(type, sr);
      pitch_run_off_on(fx, type, p, sr, x, y, n, off, on);
      dyn_free(fx);
      int run = 0, longest = 0;
      const int end = on + pitch_warmup(type, sr, p) + 4 * pitch_fade_frames(sr);
      for (int i = on; i < end; ++i) {
        run = fabsf(y[i]) < 1e-3f ? run + 1 : 0;
        if (run > longest) longest = run;
      }
      printf("  %s (case %d) at %d Hz: latency %d, longest quiet stretch %d "
             "frames\n",
             pitch_kind_name(type), (int)c, sr, lat, longest);
      CHECK(longest < sr / 4000);
      free(x);
      free(y);
    }
  }
}

static void run_pitch_tests(void) {
  test_smart_tune_matches_the_reference();
  test_whammy_matches_the_reference();
  test_studio_pitch_matches_the_reference();
  test_octave_voices_right_follows_the_left();
  test_studio_pitch_glides_as_the_reference();
  test_studio_pitch_lands_on_the_steps();
  test_pitch_kinds_run_at_every_rate();
  test_smart_tune_keeps_its_state_through_off_and_on();
  test_pitch_kinds_start_afresh_after_off_and_on();
  test_pitch_kinds_keep_running();
  test_pitch_kinds_switch_on_without_a_gap();
}
