/* SEG-109: the Analog device. Its own module first (analog_voice.c, driven
 * directly), then a slot of the engine playing it. Included from
 * test_engine_core.c after test_engine_meld.h (opr_* helpers, drift_run,
 * the ins_* helpers); SEGNO_INSTRUMENT_TESTS_ONLY=1 runs these with the
 * instrument tests. */

#include "analog_voice.h"

/* Slot k's Analog instance in engine e. */
static le_analog* eng_analog(le_engine* e, int32_t k) {
  return (le_analog*)le_instruments_device(e, LE_INST_DEVICE_ANALOG, k);
}

static le_analog g_analog;

/* Sets one parameter, the others as they are. */
static void analog_set(le_analog* d, int32_t p, float v) {
  static float vals[LE_ANALOG_PARAMS];
  memcpy(vals, d->values, sizeof(vals));
  vals[p] = v;
  le_analog_set_values(d, vals);
}

static void analog_chain(le_analog* d, int32_t c, int32_t field, float v) {
  analog_set(d, LE_ANALOG_CHAIN(c, field), v);
}

/* Loads a patch: the defaults with `n` changes (parameter, value), all at
 * once as a preset loads. */
static void analog_load(le_analog* d, const int32_t* p, const float* v, int32_t n) {
  static float vals[LE_ANALOG_PARAMS];
  for (int32_t i = 0; i < LE_ANALOG_PARAMS; ++i) vals[i] = le_analog_default(i);
  for (int32_t i = 0; i < n; ++i) vals[p[i]] = v[i];
  CHECK(le_analog_init(d, OPR_SR) == 0);
  le_analog_set_values(d, vals);
}

/* A reference patch: chain 1's sine at full oscillator level, no filter,
 * the amp envelopes at once, held at full and released in 5 ms. Its peak
 * per channel is 0.7 (the sine) x 3 (the oscillator level) x 0.144 (the
 * amp level at its centre) x 0.718 (the centre pan: the engine's quintic
 * sine at an eighth of a turn, where sin gives 0.707) x 1 (the volume at
 * its default); hard left, 0.7 x 3 x 0.144. */
static const float kAnalogSinePeak = 0.2180f;
static const float kAnalogSideSinePeak = 0.3033f;

static void analog_reference(le_analog* d) {
  static const int32_t p[] = {LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_SHAPE), LE_ANALOG_CHAIN(0, LE_ANALOG_FILTER_ON),
                              LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_LEVEL),
                              LE_ANALOG_CHAIN(0, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_ATTACK),
                              LE_ANALOG_CHAIN(0, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_SUSTAIN),
                              LE_ANALOG_CHAIN(0, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_SUSTAIN_TIME),
                              LE_ANALOG_CHAIN(0, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_RELEASE),
                              LE_ANALOG_CHAIN(1, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_RELEASE)};
  static const float v[] = {0.0f, 0.0f, 1.0f, 0.0f, 1.0f, 1.0f, 0.0f, 0.0f};
  analog_load(d, p, v, 8);
}

static int32_t analog_first_sound(const float* x, int32_t n) {
  for (int32_t i = 0; i < n; ++i) {
    if (x[i] != 0.0f) return i;
  }
  return -1;
}

/* The sine's level and pitch, the pan law and the balance between the
 * two filters. */
static void test_analog_levels(void) {
  printf("test_analog_levels\n");
  enum { N = 9600 };
  static float l[N], r[N];
  analog_reference(&g_analog);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - kAnalogSinePeak) < 0.002f);
  CHECK(fabsf(opr_peak(r + N / 2, N / 2) - kAnalogSinePeak) < 0.002f);
  /* C4 a little sharp: every period goes through the engine's cubic 2^x */
  CHECK(fabs(opr_component(l + N / 2, N / 2, opr_note_hz(60)) - kAnalogSinePeak) < 0.005);
  /* pan at 0: all of it on the left, at the full gain */
  analog_reference(&g_analog);
  analog_chain(&g_analog, 0, LE_ANALOG_AMP_PAN, 0.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, N);
  CHECK(fabsf(opr_peak(l + N / 2, N / 2) - kAnalogSideSinePeak) < 0.002f);
  CHECK(opr_peak(r + N / 2, N / 2) < 1e-6f);
  /* the balance at 0 sends oscillator 1 to filter 2, whose amp is off by
   * default: silence once its 40-tick ramp has gone (101 samples a tick) */
  analog_reference(&g_analog);
  analog_chain(&g_analog, 0, LE_ANALOG_OSC_BALANCE, 0.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, N);
  CHECK(opr_peak(l, 1000) > 0.0f);
  CHECK(opr_peak(l + N / 2, N / 2) == 0.0f);
}

/* The oscillator's C4 period: the engine's cubic 2^x of log2(rate) less
 * 8.03136, 183.57135 samples at 48 kHz (a true 261.6256 Hz is 183.468). */
static void test_analog_c4_period(void) {
  printf("test_analog_c4_period\n");
  float l[480], r[480];
  analog_reference(&g_analog);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 480);
  CHECK(g_analog.voices[0].osc[0].per.cur == 0x1.6f2488p+7f);
  CHECK(g_analog.voices[0].osc[0].p0.cur == 0x1.6f2488p+7f);
}

/* Every waveform and filter type sounds, finite. */
static void test_analog_every_shape_and_filter(void) {
  printf("test_analog_every_shape_and_filter\n");
  enum { N = 4800 };
  static float l[N], r[N];
  for (int32_t shape = 0; shape < 4; ++shape) {
    for (int32_t type = 0; type < 10; ++type) {
      analog_reference(&g_analog);
      analog_chain(&g_analog, 0, LE_ANALOG_OSC_SHAPE, (float)shape);
      analog_chain(&g_analog, 0, LE_ANALOG_FILTER_ON, 1.0f);
      analog_chain(&g_analog, 0, LE_ANALOG_FILTER_TYPE, (float)type);
      analog_chain(&g_analog, 0, LE_ANALOG_FILTER_CUTOFF, 0.6f);
      CHECK(le_analog_note_on(&g_analog, 1, 48, 100, 0) == 0);
      le_analog_render(&g_analog, l, r, N);
      int finite = 1;
      for (int32_t i = 0; i < N; ++i) finite &= isfinite(l[i]) && isfinite(r[i]);
      CHECK(finite);
      CHECK(opr_peak(l, N) > 1e-5f);
      CHECK(opr_peak(l, N) < 4.0f);
    }
  }
}

/* The engine runs in blocks of 1 ms: a note given between render calls
 * starts at the next block's first sample, whatever the call sizes. */
static void test_analog_block_timing(void) {
  printf("test_analog_block_timing\n");
  enum { N = 2400 };
  static float a[N], b[N], ar[N], br[N];
  analog_reference(&g_analog);
  CHECK(g_analog.block == 48);
  le_analog_render(&g_analog, a, ar, 10); /* 38 samples rendered ahead */
  CHECK(le_analog_buffered(&g_analog) == 38);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, a + 10, ar + 10, N - 10);
  /* the envelope's first sample is 0: sound from the block's second one */
  CHECK(analog_first_sound(a, N) == 49);
  /* the same in single samples */
  analog_reference(&g_analog);
  for (int32_t i = 0; i < 10; ++i) le_analog_render(&g_analog, b + i, br + i, 1);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  for (int32_t i = 10; i < N; ++i) le_analog_render(&g_analog, b + i, br + i, 1);
  CHECK(memcmp(a, b, sizeof(a)) == 0);
  CHECK(memcmp(ar, br, sizeof(ar)) == 0);
}

/* The envelope's segments: a linear attack of N = (int)(rate t) steps,
 * the target itself on the step after. */
static void test_analog_envelopes(void) {
  printf("test_analog_envelopes\n");
  float l[480], r[480];
  analog_reference(&g_analog);
  analog_chain(&g_analog, 0, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_EXP, 0.0f);
  analog_chain(&g_analog, 0, LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_ATTACK, 0.0f); /* 5 ms: 240 steps */
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 48);
  const le_analog_env* e = &g_analog.voices[0].aenv[0];
  CHECK(e->cur == 0 && e->linear == 1);
  CHECK(e->count == 240 - 48);
  CHECK(fabsf(e->y - 48.0f / 240.0f) < 1e-6f);
  le_analog_render(&g_analog, l, r, 240);
  CHECK(e->cur == 1 || e->cur == 2);
  /* the gate's end: the release, then idle */
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 48);
  CHECK(e->cur == 3);
  le_analog_render(&g_analog, l, r, 480);
  CHECK(e->cur == -1);
}

/* Unison: copy j of a note plays voice i + j 32 / copies, detuned by
 * 0, +1, -1, +2 steps. */
static void test_analog_unison(void) {
  printf("test_analog_unison\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_UNISON_ON, 1.0f);
  analog_set(&g_analog, LE_ANALOG_UNISON, 1.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_active(&g_analog) == 4);
  static const float kFactor[4] = {0.0f, 1.0f, -1.0f, 2.0f};
  for (int32_t j = 0; j < 4; ++j) {
    CHECK(g_analog.voices[8 * j].active == 1);
    CHECK(g_analog.voices[8 * j].note == 60);
    CHECK(g_analog.voices[8 * j].det_factor == kFactor[j]);
  }
}

/* Smart allocation: a new key takes the free voice released longest ago,
 * a key struck again its old voice. */
static void test_analog_voices(void) {
  printf("test_analog_voices\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 2, 64, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].note == 60 && g_analog.voices[1].note == 64);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_note_on(&g_analog, 3, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].note == 60 && g_analog.voices[0].held == 1);
  CHECK(le_analog_active(&g_analog) == 2);
  CHECK(le_analog_held(&g_analog, 3) && !le_analog_held(&g_analog, 1));
}

/* Mono, priority Low: a higher key waits; the lower one's release hands
 * the voice to it. */
static void test_analog_mono(void) {
  printf("test_analog_mono\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
  analog_set(&g_analog, LE_ANALOG_PRIORITY, 1.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_note_on(&g_analog, 2, 64, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].note == 60);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].note == 64 && g_analog.voices[0].held == 1);
  CHECK(le_analog_active(&g_analog) == 1);
}

/* A Priority change releases the mono note held, from Last to High and
 * from High to Last, and the key's release later sends nothing more. */
static void test_analog_priority_change(void) {
  printf("test_analog_priority_change\n");
  float l[96], r[96];
  for (int32_t from = 0; from < 3; ++from) {
    for (int32_t to = 0; to < 3; ++to) {
      if (from == to) continue;
      analog_reference(&g_analog);
      analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
      analog_set(&g_analog, LE_ANALOG_PRIORITY, (float)from);
      CHECK(le_analog_note_on(&g_analog, 1, 62, 127, 0) == 0);
      CHECK(le_analog_note_on(&g_analog, 2, 60, 127, 0) == 0);
      CHECK(le_analog_note_on(&g_analog, 3, 64, 127, 0) == 0);
      le_analog_render(&g_analog, l, r, 96);
      CHECK(g_analog.voices[0].held == 1);
      analog_set(&g_analog, LE_ANALOG_PRIORITY, (float)to);
      le_analog_render(&g_analog, l, r, 96);
      CHECK(g_analog.voices[0].held == 0);
    }
  }
  /* High with a lower key let go: the stack's current entry is stale, the
   * note sounding still gets its off */
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
  analog_set(&g_analog, LE_ANALOG_PRIORITY, 0.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 2, 64, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].note == 64 && g_analog.voices[0].held == 1);
  analog_set(&g_analog, LE_ANALOG_PRIORITY, 2.0f);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].held == 0);
}

/* A voice stops 0.1 s after its amp envelopes end (an idle count that
 * adds up across its notes), and the device can stop with it. */
static void test_analog_voice_end(void) {
  printf("test_analog_voice_end\n");
  enum { N = 9600 };
  static float l[N], r[N];
  analog_reference(&g_analog);
  le_analog_render(&g_analog, l, r, 4096);
  CHECK(le_analog_can_stop(&g_analog));
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 480);
  CHECK(!le_analog_can_stop(&g_analog));
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 960); /* the release, 5 ms */
  CHECK(le_analog_active(&g_analog) == 1);
  le_analog_render(&g_analog, l, r, 4800);
  CHECK(le_analog_active(&g_analog) == 0);
  CHECK(le_analog_can_stop(&g_analog));
}

/* At load the engine sends every parameter twice (its rebuild for the
 * host's rate replays them), so a rectangle starts at the level the
 * preset's pulse width centres. */
static void test_analog_load(void) {
  printf("test_analog_load\n");
  static const int32_t p[] = {LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_SHAPE), LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_PW)};
  static const float v[] = {2.0f, 0.0f};
  analog_load(&g_analog, p, v, 2);
  /* w = 0.0365 at PW 0, the sub at its minimum 0.01 */
  CHECK(fabsf(g_analog.voices[0].osc[0].integ - (0.005f + 0x1.2afa64p-5f)) < 1e-7f);
  /* a later change of the pulse width does not move it */
  analog_chain(&g_analog, 0, LE_ANALOG_OSC_PW, 1.0f);
  CHECK(fabsf(g_analog.voices[0].osc[0].integ - (0.005f + 0x1.2afa64p-5f)) < 1e-7f);
}

/* A load keeps a knob on a whole position at its saved text: the LFO's
 * pitch amount at 0.25 (position 32) is 0.253953, not 4 (32/127)^2; a
 * later change takes the curve's own value. A knob at the position of the
 * engine's own patch value keeps that value. */
static void test_analog_saved_state(void) {
  printf("test_analog_saved_state\n");
  static const int32_t p[] = {LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_LFO_PITCH), LE_ANALOG_CHAIN(0, LE_ANALOG_AMP_PAN)};
  static const float v[] = {0.25f, 0.3f};
  analog_load(&g_analog, p, v, 2);
  CHECK(g_analog.ctl.lfo_amt[0][0] == 0.253953f);
  /* the pan's position 38.4 is not whole: the curve's value */
  CHECK(g_analog.voices[0].amp[0].pan == fmaf(38.4f, 1.0f / 127.0f, 0.0f));
  analog_chain(&g_analog, 0, LE_ANALOG_OSC_LFO_PITCH, 0.5f);
  analog_chain(&g_analog, 0, LE_ANALOG_OSC_LFO_PITCH, 0.25f);
  const float t = 32.0f * (1.0f / 127.0f);
  CHECK(g_analog.ctl.lfo_amt[0][0] == 4.0f * (t * t));
  /* the vibrato delay's own value, 0.2 s, sits at position 38: a preset
   * at that position (0.296875) keeps it, not the curve's 0.19833 */
  static const int32_t q[] = {LE_ANALOG_VIBRATO_DELAY};
  static const float w[] = {0.296875f};
  analog_load(&g_analog, q, w, 1);
  CHECK(g_analog.ctl.vib_delay == 0.2f);
}

/* The parameters' curves on the engine's 0..127 scale: 0.5 is exactly 64,
 * an amount's magnitude through its curve and its sign apart. */
static void test_analog_curves(void) {
  printf("test_analog_curves\n");
  analog_reference(&g_analog);
  analog_chain(&g_analog, 0, LE_ANALOG_FILTER_CUTOFF, 0.5f);
  analog_chain(&g_analog, 0, LE_ANALOG_FILTER_ENV_CUTOFF, -0.5f);
  const le_analog_filter* f = &g_analog.voices[0].filt[0];
  /* Exp(30, 22000) at 64 / 127, and 16 u^4 with u = 64 / 127 exactly 1 / 16 */
  CHECK(fabsf(f->cutoff.tgt - 30.0f * powf(22000.0f / 30.0f, 64.0f / 127.0f)) < 0.05f);
  CHECK(f->env_cut.tgt == -1.0f);
  /* the oscillator's detune: +-1/4 octave as a square, (127 / 64 - 1)^2 / 4
   * at the top */
  analog_chain(&g_analog, 0, LE_ANALOG_OSC_DETUNE, 1.0f);
  CHECK(g_analog.voices[0].osc[0].det == 0.984375f * 0.984375f * 0.25f);
}

/* Glide: a one-pole on the pitch, the time exp(m 0.08) ms. */
static void test_analog_glide(void) {
  printf("test_analog_glide\n");
  float l[480], r[480];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
  analog_set(&g_analog, LE_ANALOG_GLIDE_ON, 1.0f);
  analog_set(&g_analog, LE_ANALOG_GLIDE_TIME, 0.5f);
  CHECK(fabsf(g_analog.ctl.glide_t - (float)(exp(64.0 * 0.08) * 0.001)) < 1e-6f);
  CHECK(le_analog_note_on(&g_analog, 1, 48, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 480);
  /* from C4 (the voice's pitch at 0) down toward C3 */
  CHECK(g_analog.voices[0].pg_y < 0.0f && g_analog.voices[0].pg_y > -1.0f);
}

/* ---- the engine: a slot playing Analog ---- */

static void test_engine_analog_slot_matches_offline(void) {
  printf("test_engine_analog_slot_matches_offline\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float values[LE_ANALOG_PARAMS];
  for (int p = 0; p < LE_ANALOG_PARAMS; ++p) values[p] = le_analog_default(p);
  values[LE_ANALOG_UNISON_ON] = 1.0f;
  values[LE_ANALOG_CHAIN(0, LE_ANALOG_LFO_ON)] = 1.0f;
  values[LE_ANALOG_CHAIN(0, LE_ANALOG_FILTER_LFO_CUTOFF)] = 0.4f;
  CHECK(le_analog_init(&g_analog, OPR_SR) == 0);
  le_analog_set_values(&g_analog, values);
  le_analog_set_voice_limit(&g_analog, 32); /* the engine's default limit */
  CHECK(le_analog_note_on(&g_analog, ins_origin(1), 57, 100, 0) == 0);
  le_analog_render(&g_analog, ref_l, ref_r, N);
  static const int32_t blocks[] = {64, 1, 127, 512};
  for (int b = 0; b < 4; ++b) {
    le_engine* e = ins_engine(INS_SR);
    drift_run(e, 640, 64, 0, NULL, NULL);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ANALOG, values) == LE_OK);
    CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
    drift_run(e, N, blocks[b], 0, l, r);
    CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
    CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    CHECK(snap.instrument_device[0] == LE_INST_DEVICE_ANALOG);
    CHECK(snap.instrument_voices[0] == 2);
    CHECK(snap.instrument_peaks[0] > 0.0f);
    le_engine_destroy(e);
  }
}

static void test_engine_analog_params_and_switching(void) {
  printf("test_engine_analog_params_and_switching\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 1, 1, 60, 100) == LE_OK);
  drift_run(e, 256, 64, 1, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 1)) == 1);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ANALOG_CHAIN(0, LE_ANALOG_FILTER_TYPE), 99.0f) ==
        LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(eng_analog(e, 1)->values[LE_ANALOG_CHAIN(0, LE_ANALOG_FILTER_TYPE)] == 9.0f);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ANALOG_PARAMS, 0.0f) == LE_ERR_INVALID);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ANALOG_VOLUME, NAN) == LE_ERR_INVALID);
  /* Meld ends Analog */
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_MELD, NULL) == LE_OK);
  drift_run(e, 960, 64, 1, NULL, NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(snap.instrument_device[1] == LE_INST_DEVICE_MELD);
  CHECK(le_analog_active(eng_analog(e, 1)) == 0 && le_analog_fading(eng_analog(e, 1)) == 0);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ANALOG_PARAMS - 1, 0.0f) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_DRUM_SAMPLER + 1, NULL) == LE_ERR_INVALID);
  le_engine_destroy(e);
}

static void test_engine_analog_midi(void) {
  printf("test_engine_analog_midi\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 2, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 2, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 2, NULL, NULL);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 2)) == 1);
  ins_send(&cap, 0xB0, 64, 127);
  ins_send(&cap, 0x80, 60, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 2)) == 1);
  CHECK(eng_analog(e, 2)->voices[0].held == 1); /* the pedal holds it */
  ins_send(&cap, 0xB0, 64, 0);
  drift_run(e, 64, 64, 2, NULL, NULL);
  CHECK(eng_analog(e, 2)->voices[0].held == 0);
  CHECK(le_engine_cut_sound(e) == LE_OK);
  drift_run(e, 4800, 64, 2, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 2)) == 0 && le_analog_fading(eng_analog(e, 2)) == 0);
  le_engine_destroy(e);
}

/* An idle slot that hears the mod wheel, pitch bend and pressure takes
 * them block by block: more of them than its queue holds leave room for
 * the next note. */
static void test_engine_analog_idle_expression(void) {
  printf("test_engine_analog_idle_expression\n");
  le_engine* e = ins_engine(INS_SR);
  ins_capture cap;
  ins_attach(e, &cap, 0);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  le_inst_routes routes;
  memset(&routes, 0, sizeof(routes));
  ins_route(&routes, 0, 0, 0);
  CHECK(le_engine_set_instrument_routes(e, &routes) == LE_OK);
  drift_run(e, 64, 64, 0, NULL, NULL);
  for (int32_t round = 0; round < 8; ++round) {
    for (int32_t k = 0; k < 16; ++k) {
      ins_send(&cap, 0xB0, 1, (uint8_t)(k * 8));
      ins_send(&cap, 0xE0, 0, (uint8_t)(k * 8));
      ins_send(&cap, 0xD0, (uint8_t)(k * 8), 0);
    }
    drift_run(e, 64, 64, 0, NULL, NULL);
  }
  CHECK(eng_analog(e, 0)->input_n == 0);
  ins_send(&cap, 0x90, 60, 100);
  drift_run(e, 128, 64, 0, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 0)) == 1);
  le_engine_destroy(e);
}

/* The voice budget fades the oldest note with its unison copies, over 3
 * blocks, and the newer notes keep sounding. */
static void test_analog_fade_oldest(void) {
  printf("test_analog_fade_oldest\n");
  float l[480], r[480];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_UNISON_ON, 1.0f);
  analog_set(&g_analog, LE_ANALOG_UNISON, 0.0f); /* 2 copies */
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_note_on(&g_analog, 2, 64, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 3, 67, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_active(&g_analog) == 6);
  const uint64_t first = le_analog_oldest(&g_analog, 0);
  CHECK(le_analog_fade_oldest(&g_analog, 0) == 2);
  CHECK(le_analog_active(&g_analog) == 4 && le_analog_fading(&g_analog) == 2);
  CHECK(le_analog_oldest(&g_analog, 0) > first);
  le_analog_render(&g_analog, l, r, 3 * 48);
  CHECK(le_analog_active(&g_analog) == 4 && le_analog_fading(&g_analog) == 0);
  CHECK(g_analog.voices[0].active == 0 && g_analog.voices[16].active == 0);
  CHECK(le_analog_held(&g_analog, 2) && le_analog_held(&g_analog, 3));
  CHECK(g_analog.voices[1].held == 1 && g_analog.voices[2].held == 1);
  /* the key's release later sends nothing, a new note takes the slot */
  le_analog_note_off(&g_analog, 1);
  CHECK(le_analog_note_on(&g_analog, 4, 72, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_active(&g_analog) == 6);
  /* with `released`, only a note let go counts: none while every key is
   * down, then key 3's, with its copies */
  CHECK(le_analog_oldest(&g_analog, 1) == UINT64_MAX);
  CHECK(le_analog_fade_oldest(&g_analog, 1) == 0);
  le_analog_note_off(&g_analog, 3);
  CHECK(le_analog_oldest(&g_analog, 1) != UINT64_MAX);
  CHECK(le_analog_fade_oldest(&g_analog, 1) == 2);
  CHECK(le_analog_oldest(&g_analog, 1) == UINT64_MAX);
  CHECK(le_analog_held(&g_analog, 2) && le_analog_held(&g_analog, 4));
}

/* A voice limit caps the notes the allocator plays: a third note takes
 * the oldest of two voices. */
static void test_analog_voice_limit(void) {
  printf("test_analog_voice_limit\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  le_analog_set_voice_limit(&g_analog, 2);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 2, 64, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 3, 67, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_active(&g_analog) == 2);
  CHECK(g_analog.voices[0].note == 67 && g_analog.voices[1].note == 64);
  /* lowered under the voices playing: the oldest fades */
  le_analog_set_voice_limit(&g_analog, 1);
  CHECK(le_analog_active(&g_analog) == 1 && le_analog_fading(&g_analog) == 1);
  CHECK(g_analog.voices[0].held == 1 && g_analog.voices[0].note == 67);
}

/* The review's case: a pad and Analog (Unison 2) over the limit, the
 * oldest Analog note fades and the newer one keeps sounding. */
static void test_engine_analog_budget(void) {
  printf("test_engine_analog_budget\n");
  le_engine* e = ins_engine(INS_SR);
  le_synth* s = (le_synth*)e->synth;
  CHECK(le_engine_set_voice_limit(e, 6) == LE_OK);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 1, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  CHECK(le_engine_set_instrument_device_param(e, 1, LE_ANALOG_UNISON_ON, 1.0f) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 1, 10, 48, 100) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_engine_instrument_note_on(e, 1, 11, 55, 100) == LE_OK);
  drift_run(e, 64, 64, 1, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 1)) == 4);
  for (int32_t k = 0; k < 3; ++k) {
    CHECK(le_engine_instrument_note_on(e, 0, 20 + (uint32_t)k, 60 + k, 100) == LE_OK);
  }
  drift_run(e, 960, 64, 1, NULL, NULL);
  CHECK(le_synth_active(s, 0) == 3);
  CHECK(le_analog_active(eng_analog(e, 1)) == 2 && le_analog_fading(eng_analog(e, 1)) == 0);
  CHECK(le_analog_held(eng_analog(e, 1), ins_origin(11)));
  le_engine_destroy(e);
}

/* A cut fades: what was rendered ahead and 3 more blocks play ramped down
 * to 0 after it, sample for sample the device's sound times the ramp, and
 * nothing of it plays again at the next note. */
static void test_analog_cut_fades(void) {
  printf("test_analog_cut_fades\n");
  enum { N = 400, WARM = 4810 };
  static le_analog twin;
  static float al[WARM], ar[WARM], bl[WARM], br[WARM];
  analog_reference(&g_analog);
  analog_reference(&twin);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  CHECK(le_analog_note_on(&twin, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, al, ar, WARM);
  le_analog_render(&twin, bl, br, WARM);
  const int32_t ahead = le_analog_buffered(&g_analog);
  CHECK(ahead == 38);
  le_analog_cut(&g_analog);
  CHECK(le_analog_active(&g_analog) == 0 && le_analog_fading(&g_analog) == 1);
  CHECK(le_analog_buffered(&g_analog) == 0);
  le_analog_render(&g_analog, al, ar, N);
  le_analog_render(&twin, bl, br, N);
  const int32_t len = ahead + 3 * 48;
  int exact = 1;
  for (int32_t j = 0; j < N; ++j) {
    const float g = j < len ? (float)(len - 1 - j) / (float)len : 0.0f;
    exact &= al[j] == bl[j] * g && ar[j] == br[j] * g;
  }
  CHECK(exact);
  CHECK(opr_peak(al, 20) > 0.05f);
  CHECK(le_analog_fading(&g_analog) == 0);
  /* the next note sounds from its block's second sample, with nothing
   * before it */
  const int32_t wait = le_analog_buffered(&g_analog);
  CHECK(le_analog_note_on(&g_analog, 2, 60, 127, 0) == 0);
  le_analog_render(&g_analog, al, ar, 96);
  CHECK(analog_first_sound(al, 96) == wait + 1);
}

/* A slot switched from Analog to another device fades Analog out, and the
 * engine renders it until the fade ends. */
static void test_engine_analog_switch_fades(void) {
  printf("test_engine_analog_switch_fades\n");
  enum { N = 640 };
  static float l[N], r[N];
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ANALOG, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 60, 127) == LE_OK);
  drift_run(e, 4800, 64, 0, NULL, NULL);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  CHECK(opr_peak(l, 32) > 1e-3f);
  CHECK(opr_peak(l + 256, N - 256) == 0.0f);
  CHECK(le_analog_fading(eng_analog(e, 0)) == 0);
  le_engine_destroy(e);
}

/* A second preset loaded into a slot sounds as the same preset loaded
 * first, sample for sample: the device given again starts a new
 * instance. */
static void test_engine_analog_second_load(void) {
  printf("test_engine_analog_second_load\n");
  enum { N = 9600 };
  static float ref_l[N], ref_r[N], l[N], r[N];
  static float a[LE_ANALOG_PARAMS], b[LE_ANALOG_PARAMS];
  for (int p = 0; p < LE_ANALOG_PARAMS; ++p) a[p] = b[p] = le_analog_default(p);
  a[LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_SHAPE)] = b[LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_SHAPE)] = 2.0f;
  a[LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_PW)] = 1.0f;
  b[LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_PW)] = 0.0f;
  a[LE_ANALOG_CHAIN(0, LE_ANALOG_OSC_LEVEL)] = 0.2f;
  b[LE_ANALOG_CHAIN(0, LE_ANALOG_LFO_ON)] = 1.0f;
  b[LE_ANALOG_CHAIN(0, LE_ANALOG_FILTER_LFO_CUTOFF)] = 0.4f;
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ANALOG, b) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
  drift_run(e, N, 64, 0, ref_l, ref_r);
  le_engine_destroy(e);
  e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ANALOG, a) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 62, 100) == LE_OK);
  drift_run(e, 4800, 64, 0, NULL, NULL);
  CHECK(le_engine_instrument_note_off(e, 1) == LE_OK);
  drift_run(e, 48000, 64, 0, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 0)) == 0);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_ANALOG, b) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 57, 100) == LE_OK);
  drift_run(e, N, 64, 0, l, r);
  CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
  CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
  /* a knob turned after a reset and a note plays on: no new instance */
  CHECK(le_engine_reset_instrument(e, 0) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 2, 60, 100) == LE_OK);
  drift_run(e, 640, 64, 0, NULL, NULL);
  CHECK(le_engine_set_instrument_device_param(e, 0, LE_ANALOG_VOLUME, 0.4f) == LE_OK);
  drift_run(e, 640, 64, 0, NULL, NULL);
  CHECK(le_analog_active(eng_analog(e, 0)) == 1 && eng_analog(e, 0)->loaded == 1);
  le_engine_destroy(e);
  /* a bend and the pedal between the cut and the values: the load still
   * starts a new instance, and keeps them */
  static le_analog twin;
  analog_load(&g_analog, NULL, NULL, 0);
  le_analog_set_values(&g_analog, a);
  CHECK(le_analog_note_on(&g_analog, 1, 62, 100, 0) == 0);
  le_analog_render(&g_analog, l, r, 4800);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, N);
  le_analog_cut(&g_analog);
  le_analog_expression(&g_analog, LE_SYNTH_BEND, 0.3f);
  CHECK(le_analog_sustain(&g_analog, 9, 1) == 0);
  le_analog_set_values(&g_analog, b);
  CHECK(le_analog_note_on(&g_analog, 1, 57, 100, 0) == 0);
  le_analog_render(&g_analog, l, r, N);
  CHECK(le_analog_init(&twin, OPR_SR) == 0);
  le_analog_set_values(&twin, b);
  le_analog_expression(&twin, LE_SYNTH_BEND, 0.3f);
  CHECK(le_analog_sustain(&twin, 9, 1) == 0);
  CHECK(le_analog_note_on(&twin, 1, 57, 100, 0) == 0);
  le_analog_render(&twin, ref_l, ref_r, N);
  CHECK(memcmp(ref_l, l, sizeof(l)) == 0);
  CHECK(memcmp(ref_r, r, sizeof(r)) == 0);
}

/* Unison 4 at the longest delay with the bend moving: every copy's queue
 * keeps the release, and the bend's latest value; so do the keys' queue
 * and the allocator's under a flood of bends in one block. */
static void test_analog_queues_keep_keys(void) {
  printf("test_analog_queues_keep_keys\n");
  float l[480], r[480];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_UNISON_ON, 1.0f);
  analog_set(&g_analog, LE_ANALOG_UNISON, 1.0f);
  analog_set(&g_analog, LE_ANALOG_UNISON_DELAY, 1.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 480);
  for (int32_t k = 0; k < 200; ++k) {
    le_analog_expression(&g_analog, LE_SYNTH_BEND, (float)(k % 50) / 50.0f);
    le_analog_render(&g_analog, l, r, 120);
  }
  le_analog_expression(&g_analog, LE_SYNTH_BEND, 0.5f);
  le_analog_note_off(&g_analog, 1);
  for (int32_t k = 0; k < 40; ++k) le_analog_render(&g_analog, l, r, 480);
  for (int32_t j = 0; j < 4; ++j) {
    CHECK(g_analog.voices[8 * j].held == 0);
    CHECK(g_analog.voices[8 * j].bend == g_analog.voices[0].bend);
  }
  CHECK(g_analog.voices[0].bend > 0.4f);
  /* 300 bends and a release between two blocks */
  analog_reference(&g_analog);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  for (int32_t k = 0; k < 300; ++k) le_analog_expression(&g_analog, LE_SYNTH_BEND, (float)k / 300.0f);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].held == 0);
  CHECK(g_analog.voices[0].bend > 0.9f);
}

/* A chord: one origin's notes all sound, and its note-off releases every
 * one of them. A later ordinary note of the origin replaces the whole
 * chord. */
static void test_analog_chord(void) {
  printf("test_analog_chord\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 1, 64, 127, 1) == 0);
  CHECK(le_analog_note_on(&g_analog, 1, 67, 127, 1) == 0);
  CHECK(le_analog_note_on(&g_analog, 2, 72, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.keys_n == 4);
  CHECK(le_analog_active(&g_analog) == 4);
  int held = 0;
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) held += g_analog.voices[v].held;
  CHECK(held == 4);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.keys_n == 1 && !le_analog_held(&g_analog, 1) && le_analog_held(&g_analog, 2));
  held = 0;
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) held += g_analog.voices[v].held;
  CHECK(held == 1);
  /* an ordinary note replaces every note of the origin's chord */
  CHECK(le_analog_note_on(&g_analog, 3, 48, 127, 0) == 0);
  CHECK(le_analog_note_on(&g_analog, 3, 52, 127, 1) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_note_on(&g_analog, 3, 55, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.keys_n == 2);
  held = 0;
  for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) held += g_analog.voices[v].held;
  CHECK(held == 2);
  /* Mono, each priority: the chord's release lets the sounding note go
   * without striking another of its notes on the way */
  static const int32_t kSounding[3] = {67, 60, 67};
  for (int32_t pri = 0; pri < 3; ++pri) {
    analog_reference(&g_analog);
    analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
    analog_set(&g_analog, LE_ANALOG_PRIORITY, (float)pri);
    CHECK(le_analog_note_on(&g_analog, 1, 64, 127, 0) == 0);
    CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 1) == 0);
    CHECK(le_analog_note_on(&g_analog, 1, 67, 127, 1) == 0);
    le_analog_render(&g_analog, l, r, 96);
    CHECK(g_analog.voices[0].note == kSounding[pri] && g_analog.voices[0].held == 1);
    const uint64_t start = g_analog.v_start[0];
    le_analog_note_off(&g_analog, 1);
    le_analog_render(&g_analog, l, r, 96);
    CHECK(g_analog.voices[0].held == 0 && g_analog.voices[0].note == kSounding[pri]);
    CHECK(g_analog.v_start[0] == start);
  }
}

/* The 129th key held at once is refused: tracked, its note-off could
 * never come. */
static void test_analog_keys_full(void) {
  printf("test_analog_keys_full\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  for (int32_t k = 0; k < LE_ANALOG_HELD_MAX; ++k) {
    CHECK(le_analog_note_on(&g_analog, 100 + (uint32_t)k, k, 100, 0) == 0);
    if (k % 32 == 31) le_analog_render(&g_analog, l, r, 96);
  }
  CHECK(g_analog.keys_n == LE_ANALOG_HELD_MAX);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 100, 0) == -1);
  CHECK(le_analog_note_on(&g_analog, 100, 61, 100, 1) == -1);
  CHECK(g_analog.input_n == 0 && g_analog.keys_n == LE_ANALOG_HELD_MAX);
  /* a key of an origin already held still replaces it */
  CHECK(le_analog_note_on(&g_analog, 100, 1, 100, 0) == 0);
  CHECK(g_analog.keys_n == LE_ANALOG_HELD_MAX);
}

/* A cut ends the bend, pressure and mod wheel: the next note plays in
 * tune, whether the cut found the device sounding or idle. */
static void test_analog_cut_clears_expression(void) {
  printf("test_analog_cut_clears_expression\n");
  float l[96], r[96];
  for (int32_t sounding = 0; sounding < 2; ++sounding) {
    analog_reference(&g_analog);
    if (sounding) CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
    le_analog_expression(&g_analog, LE_SYNTH_BEND, 1.0f);
    le_analog_expression(&g_analog, LE_SYNTH_PRESSURE, 1.0f);
    le_analog_expression(&g_analog, LE_SYNTH_MOD, 1.0f);
    le_analog_render(&g_analog, l, r, 96);
    CHECK(g_analog.voices[0].bend > 0.99f && g_analog.voices[0].pressure == 1.0f);
    CHECK(g_analog.cc1 == 127.0f);
    CHECK(le_analog_active(&g_analog) == sounding);
    le_analog_cut(&g_analog);
    CHECK(le_analog_note_on(&g_analog, 2, 60, 127, 0) == 0);
    le_analog_render(&g_analog, l, r, 96);
    CHECK(g_analog.cc1 == 0.0f);
    int clear = 1;
    for (int32_t v = 0; v < LE_ANALOG_VOICES; ++v) {
      clear &= g_analog.voices[v].bend == 0.0f && g_analog.voices[v].pressure == 0.0f;
    }
    CHECK(clear);
  }
}

/* The budget's `released` in Mono: a key held keeps the note; a note the
 * pedal holds, or one a Priority change let go while its key is still
 * down, is let go. */
static void test_analog_mono_released(void) {
  printf("test_analog_mono_released\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(le_analog_oldest(&g_analog, 1) == UINT64_MAX);
  CHECK(le_analog_sustain(&g_analog, 9, 1) == 0);
  le_analog_note_off(&g_analog, 1);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].held == 1);
  CHECK(le_analog_oldest(&g_analog, 1) != UINT64_MAX);
  /* a Priority change with the key down */
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_POLYPHONY, 0.0f);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  analog_set(&g_analog, LE_ANALOG_PRIORITY, 0.0f);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.voices[0].held == 0 && le_analog_active(&g_analog) == 1);
  CHECK(le_analog_held(&g_analog, 1));
  CHECK(le_analog_oldest(&g_analog, 1) != UINT64_MAX);
  CHECK(le_analog_fade_oldest(&g_analog, 1) == 1);
}

/* A voice limit under the unison count leaves a count of copies that
 * divides the voices: 3 under Unison 4 gives 2. */
static void test_analog_limit_copies(void) {
  printf("test_analog_limit_copies\n");
  float l[96], r[96];
  analog_reference(&g_analog);
  analog_set(&g_analog, LE_ANALOG_UNISON_ON, 1.0f);
  analog_set(&g_analog, LE_ANALOG_UNISON, 1.0f);
  le_analog_set_voice_limit(&g_analog, 3);
  CHECK(le_analog_note_on(&g_analog, 1, 60, 127, 0) == 0);
  le_analog_render(&g_analog, l, r, 96);
  CHECK(g_analog.copies == 2);
  CHECK(le_analog_active(&g_analog) == 2);
  CHECK(g_analog.voices[0].active && g_analog.voices[16].active);
  CHECK(le_analog_fade_oldest(&g_analog, 0) == 2);
  CHECK(le_analog_active(&g_analog) == 0);
}

static int32_t gap_analog_on(void* d, uint32_t o, int32_t n, int32_t v, int c) {
  return le_analog_note_on(d, o, n, v, c);
}
static void gap_analog_off(void* d, uint32_t o) { le_analog_note_off(d, o); }
static void gap_analog_render(void* d, float* l, float* r, int32_t n) {
  le_analog_render(d, l, r, n);
}
static void* gap_analog_inst(le_engine* e) { return eng_analog(e, 1); }
static int32_t gap_analog_silent(const void* d) {
  return le_analog_active(d) == 0 && le_analog_fading(d) == 0;
}

/* Analog with its LFO free-running (no gate reset) on chain 1's cutoff. */
static void test_engine_analog_idle_slot_keeps_time(void) {
  printf("test_engine_analog_idle_slot_keeps_time\n");
  static float values[LE_ANALOG_PARAMS];
  for (int p = 0; p < LE_ANALOG_PARAMS; ++p) values[p] = le_analog_default(p);
  values[LE_ANALOG_CHAIN(0, LE_ANALOG_LFO_ON)] = 1.0f;
  values[LE_ANALOG_CHAIN(0, LE_ANALOG_LFO_GATE_RESET)] = 0.0f;
  values[LE_ANALOG_CHAIN(0, LE_ANALOG_LFO_SPEED)] = 0.3f;
  values[LE_ANALOG_CHAIN(0, LE_ANALOG_FILTER_LFO_CUTOFF)] = 0.6f;
  CHECK(le_analog_init(&g_analog, INS_SR) == 0);
  le_analog_set_values(&g_analog, values);
  le_analog_set_voice_limit(&g_analog, 32);
  const gap_device ref = {&g_analog, gap_analog_on, gap_analog_off, gap_analog_render};
  gap_check(LE_INST_DEVICE_ANALOG, values, ref, gap_analog_inst, gap_analog_silent);
}

static void run_analog_tests(void) {
  test_analog_levels();
  test_analog_c4_period();
  test_analog_every_shape_and_filter();
  test_analog_block_timing();
  test_analog_envelopes();
  test_analog_unison();
  test_analog_voices();
  test_analog_mono();
  test_analog_priority_change();
  test_analog_voice_end();
  test_analog_load();
  test_analog_saved_state();
  test_analog_curves();
  test_analog_glide();
  test_analog_fade_oldest();
  test_analog_voice_limit();
  test_analog_cut_fades();
  test_analog_queues_keep_keys();
  test_analog_chord();
  test_analog_keys_full();
  test_analog_cut_clears_expression();
  test_analog_mono_released();
  test_analog_limit_copies();
  test_engine_analog_slot_matches_offline();
  test_engine_analog_idle_slot_keeps_time();
  test_engine_analog_params_and_switching();
  test_engine_analog_midi();
  test_engine_analog_idle_expression();
  test_engine_analog_budget();
  test_engine_analog_switch_fades();
  test_engine_analog_second_load();
}
