/* SEG-109: several instruments side by side (instrument_rack.c): a rack
 * driven directly, then a slot of the engine playing one. Included from
 * test_engine_core.c after test_engine_instrument_fx.h. */

#include "instrument_rack.h"

enum { RCK_SR = 48000, RCK_N = 4800 };
static le_rack g_rck;
static uint64_t g_rck_clock;
static float g_rck_l[RCK_N], g_rck_r[RCK_N];

static void rck_begin(void) {
  if (g_rck.sample_rate == 0) {
    CHECK(le_rack_init(&g_rck, RCK_SR) == 0);
    le_rack_share_clock(&g_rck, &g_rck_clock);
  }
  CHECK(le_rack_begin(&g_rck) == LE_OK);
}

/* A chain of Collision, whose note is a short knock. */
static le_inst_chain rck_chain(int32_t rack) { return ins_chain(rack, LE_INST_DEVICE_COLLISION); }

static int32_t rck_add(const le_inst_chain* c) {
  const int32_t at = le_rack_add_chain(&g_rck, c, NULL);
  CHECK(at >= 0);
  return at;
}

/* A chain's volume, hard left or right with `pan`. */
static void rck_mixer(int32_t chain, float volume, float pan) {
  const int32_t fx = LE_INST_FX_MIXER;
  const float v[LE_IFX_MIXER_PARAMS] = {1.0f, volume, pan};
  CHECK(le_rack_set_effects(&g_rck, chain, &fx, 1, v, NULL) == LE_OK);
}

/* The instrument of chain `i` of the set committed last. */
static void* g_rck_device[4];
static void* rck_device(int32_t i) { return g_rck_device[i]; }

/* Commits and takes the set. */
static void rck_play(void) {
  for (int32_t i = 0; i < 4; ++i) {
    g_rck_device[i] = le_rack_chain_device(&g_rck, i, LE_INST_DEVICE_COLLISION);
  }
  CHECK(le_rack_commit(&g_rck) == LE_OK);
  le_rack_set_values(&g_rck, NULL);
  le_rack_render(&g_rck, g_rck_l, g_rck_r, 480); /* the one before has left */
}

/* The peak of the next RCK_N frames on the left and the right. */
static void rck_peaks(float* l, float* r) {
  le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
  *l = drift_peak(g_rck_l, RCK_N);
  *r = drift_peak(g_rck_r, RCK_N);
}

static void rck_end(void) {
  le_rack_free_sets(&g_rck);
  memset(&g_rck, 0, sizeof(g_rck));
}

/* Two chains side by side: each plays only the notes in its keys and
 * velocities, through its own effects, and a note's end reaches both. */
static void test_rack_chains_play_their_zones(void) {
  printf("test_rack_chains_play_their_zones\n");
  float l, r;
  rck_begin();
  le_inst_chain low = rck_chain(-1), high = rck_chain(-1);
  low.key = (le_inst_range){0, 59, 0, 59};
  high.key = (le_inst_range){48, 127, 48, 127};
  high.velocity = (le_inst_range){64, 127, 64, 127};
  rck_mixer(rck_add(&low), 1.0f, -1.0f);
  rck_mixer(rck_add(&high), 1.0f, 1.0f);
  rck_play();
  CHECK(le_rack_active(&g_rck) == 0);
  CHECK(le_rack_note_on(&g_rck, 1, 40, 100, 0) == 0);
  le_rack_render(&g_rck, g_rck_l, g_rck_r, 64); /* a voice counts from its first block */
  CHECK(le_rack_active(&g_rck) == 1);
  rck_peaks(&l, &r);
  CHECK(l > 1e-3f && r < 1e-6f);
  CHECK(le_rack_held(&g_rck, 1) && !le_rack_held(&g_rck, 2));
  /* a strike of the same origin on another chain's key ends the first */
  CHECK(le_rack_note_on(&g_rck, 1, 72, 100, 0) == 0);
  rck_peaks(&l, &r);
  CHECK(r > 1e-3f);
  le_rack_cut(&g_rck);
  rck_peaks(&l, &r);
  rck_peaks(&l, &r);
  CHECK(l == 0.0f && r == 0.0f);
  /* both play a key in both, only the first a soft one */
  CHECK(le_rack_note_on(&g_rck, 2, 50, 100, 0) == 0);
  le_rack_render(&g_rck, g_rck_l, g_rck_r, 64);
  CHECK(le_rack_active(&g_rck) == 2);
  le_rack_note_off(&g_rck, 2);
  CHECK(!le_rack_held(&g_rck, 2));
  le_rack_cut(&g_rck);
  rck_peaks(&l, &r);
  CHECK(le_rack_note_on(&g_rck, 3, 50, 63, 0) == 0);
  le_rack_render(&g_rck, g_rck_l, g_rck_r, 64);
  CHECK(le_rack_active(&g_rck) == 1);
  rck_end();
}

/* The pads of a drum rack: each answers one key and plays its own note, and
 * silences the others of its group. */
static void test_rack_pads_and_choke(void) {
  printf("test_rack_pads_and_choke\n");
  float l, r;
  rck_begin();
  const int32_t group = le_rack_add_chain(
      &g_rck, &(le_inst_chain){.rack = -1, .device = LE_INST_DEVICE_RACK, .pad_note = -1,
                               .key = {0, 127, 0, 127}, .velocity = {0, 127, 0, 127},
                               .out = -1}, NULL);
  CHECK(group == 0);
  for (int32_t i = 0; i < 3; ++i) {
    le_inst_chain pad = rck_chain(group);
    pad.pad_note = 36 + i;
    pad.play_note = 60;
    pad.choke = i < 2 ? 1 : 0;
    rck_mixer(rck_add(&pad), 1.0f, i == 0 ? -1.0f : 1.0f);
  }
  rck_play();
  le_rack_note_on(&g_rck, 1, 35, 100, 0);
  CHECK(le_rack_active(&g_rck) == 0);
  le_rack_note_on(&g_rck, 1, 36, 100, 0);
  le_rack_note_on(&g_rck, 2, 38, 100, 0);
  rck_peaks(&l, &r);
  CHECK(l > 1e-3f && r > 1e-3f);
  CHECK(le_rack_active(&g_rck) == 2);
  /* the second pad ends the first, not the third */
  le_rack_note_on(&g_rck, 3, 37, 100, 0);
  rck_peaks(&l, &r);
  rck_peaks(&l, &r);
  CHECK(l < 1e-6f && r > 1e-4f);
  CHECK(!le_rack_held(&g_rck, 1) && le_rack_held(&g_rck, 2) && le_rack_held(&g_rck, 3));
  /* a pad holds one note, whoever strikes it, and one silenced keeps the
   * pedals */
  le_rack_sustain(&g_rck, 9, 1);
  le_rack_note_on(&g_rck, 4, 36, 100, 0);
  le_rack_note_on(&g_rck, 5, 37, 100, 0);
  le_rack_note_on(&g_rck, 6, 37, 100, 0);
  CHECK(!le_rack_held(&g_rck, 5) && le_rack_held(&g_rck, 6));
  for (int32_t i = 1; i < 4; ++i) CHECK(((le_collision*)rck_device(i))->sustain_n == 1);
  rck_end();
}

/* The left peak of a note on one chain, hard left, that sends its three
 * returns `sends` and plays into `out`; the returns' volumes are 1, 0.5 and
 * 1, and the last plays into the first and sends the second half. */
static float rck_with_returns(const float* sends, int32_t out) {
  float l, r;
  rck_begin();
  le_inst_chain c = rck_chain(-1);
  memcpy(c.send, sends, 3 * sizeof(float));
  c.out = out;
  rck_mixer(rck_add(&c), 1.0f, -1.0f);
  le_inst_chain ret = {.rack = -1, .is_return = 1, .out = -1};
  rck_add(&ret);
  rck_mixer(rck_add(&ret), 0.5f, 0.0f);
  ret.out = 0;
  ret.send[1] = 0.5f;
  rck_add(&ret);
  rck_play();
  le_rack_note_on(&g_rck, 1, 60, 100, 0);
  rck_peaks(&l, &r);
  CHECK(r < 1e-6f);
  rck_end();
  return l;
}

/* A chain is heard through its rack's returns, by what it sends each and by
 * playing into one, and so is a return through another. */
static void test_rack_returns(void) {
  printf("test_rack_returns\n");
  const float none[3] = {0}, first[3] = {0.5f, 0.0f, 0.0f}, second[3] = {0.0f, 0.5f, 0.0f},
              last[3] = {0.0f, 0.0f, 1.0f};
  const float dry = rck_with_returns(none, -1);
  CHECK(dry > 1e-3f);
  CHECK(fabsf(rck_with_returns(first, -1) - 1.5f * dry) < 1e-3f * dry);
  CHECK(fabsf(rck_with_returns(second, -1) - 1.25f * dry) < 1e-3f * dry);
  CHECK(fabsf(rck_with_returns(none, 1) - 0.5f * dry) < 1e-3f * dry);
  CHECK(fabsf(rck_with_returns(last, -1) - 2.25f * dry) < 1e-3f * dry);
}

/* A chain playing into the first of two returns that play into each other:
 * the left of a note, played in blocks of `block`, in `out`. */
static void rck_loop(int32_t block, float* out) {
  rck_begin();
  le_inst_chain c = rck_chain(-1);
  c.out = 0;
  rck_add(&c);
  le_inst_chain ret = {.rack = -1, .is_return = 1, .out = -1};
  ret.send[1] = 0.5f;
  rck_add(&ret);
  ret.send[1] = 0.0f;
  ret.send[0] = 0.5f;
  rck_add(&ret);
  rck_play();
  le_rack_note_on(&g_rck, 1, 60, 100, 0);
  for (int32_t at = 0; at < RCK_N; at += block) {
    const int32_t n = RCK_N - at < block ? RCK_N - at : block;
    le_rack_render(&g_rck, g_rck_l + at, g_rck_r + at, n);
  }
  memcpy(out, g_rck_l, sizeof(g_rck_l));
  rck_end();
}

/* Returns in a loop play the same whatever the blocks: none drops a part of
 * what the other played into it. */
static void test_rack_returns_in_a_loop(void) {
  printf("test_rack_returns_in_a_loop\n");
  static float whole[RCK_N], other[RCK_N];
  rck_loop(256, whole);
  CHECK(drift_peak(whole, RCK_N) > 1e-3f);
  const int32_t blocks[4] = {480, 300, 64, 41};
  for (int32_t b = 0; b < 4; ++b) {
    rck_loop(blocks[b], other);
    float off = 0.0f;
    for (int32_t i = 0; i < RCK_N; ++i) off = fmaxf(off, fabsf(other[i] - whole[i]));
    CHECK(off < 1e-6f);
  }
}

/* A return's delay repeats a short hit long after the pad that sent it went
 * to sleep, the second time as the first. */
static void test_rack_return_wakes_for_its_echo(void) {
  printf("test_rack_return_wakes_for_its_echo\n");
  float l, r, echo[2] = {0};
  rck_begin();
  le_inst_chain pad = rck_chain(-1);
  pad.pad_note = 36;
  pad.play_note = 60;
  pad.choke = 1;
  pad.out = 0;
  rck_add(&pad);
  /* one that is not heard, to end the first */
  pad.pad_note = 37;
  pad.out = -1;
  rck_mixer(rck_add(&pad), 0.0f, 0.0f);
  const le_inst_chain ret = {.rack = -1, .is_return = 1, .out = -1};
  const int32_t back = rck_add(&ret), fx = LE_INST_FX_DELAY;
  float v[LE_IFX_DELAY_PARAMS];
  CHECK(le_inst_fx_defaults(fx, v, LE_IFX_DELAY_PARAMS) == LE_OK);
  v[LE_IFX_DELAY_SYNC_L] = v[LE_IFX_DELAY_SYNC_R] = 0.0f;
  v[LE_IFX_DELAY_TIME_L] = v[LE_IFX_DELAY_TIME_R] = 0.5f;
  v[LE_IFX_DELAY_FEEDBACK] = 0.0f;
  v[LE_IFX_DELAY_DRY_WET] = 1.0f;
  CHECK(le_rack_set_effects(&g_rck, back, &fx, 1, v, NULL) == LE_OK);
  rck_play();
  for (int32_t hit = 0; hit < 2; ++hit) {
    le_rack_note_on(&g_rck, 1, 36, 100, 0);
    le_rack_render(&g_rck, g_rck_l, g_rck_r, 960);
    le_rack_note_on(&g_rck, 2, 37, 100, 0);
    for (int32_t i = 0; i < 4; ++i) {
      rck_peaks(&l, &r);
      CHECK(l < 1e-6f);
    }
    /* then past the ten seconds it stays awake for */
    for (int32_t i = 0; i < 120; ++i) {
      rck_peaks(&l, &r);
      echo[hit] = fmaxf(echo[hit], l);
    }
  }
  CHECK(echo[0] > 1e-3f);
  CHECK(fabsf(echo[1] - echo[0]) < 0.05f * echo[0]);
  rck_end();
}

/* A limiter that a quiet note leaves as it is, its look-ahead late. */
static void rck_limiter(int32_t chain) {
  const int32_t fx = LE_INST_FX_LIMITER;
  CHECK(le_rack_set_effects(&g_rck, chain, &fx, 1, NULL, NULL) == LE_OK);
}

/* Where rck_lined_up puts the limiter. */
enum { RCK_NOWHERE, RCK_ON_CHAIN, RCK_IN_A_RACK, RCK_ON_FED, RCK_ON_UNFED };

/* A chain hard left beside one hard right, the limiter at `where`: the left
 * of a note, played in blocks of `block`, in `out`. */
static void rck_lined_up(int32_t where, int32_t block, float* out) {
  rck_begin();
  le_inst_chain c = rck_chain(-1);
  rck_mixer(rck_add(&c), 0.1f, -1.0f);
  if (where == RCK_IN_A_RACK) {
    const le_inst_chain in = {.rack = -1, .device = LE_INST_DEVICE_RACK, .pad_note = -1,
                              .key = {0, 127, 0, 127}, .velocity = {0, 127, 0, 127}, .out = -1};
    c.rack = rck_add(&in);
  }
  if (where == RCK_ON_FED) c.send[0] = 0.1f;
  const int32_t right = rck_add(&c);
  if (where == RCK_ON_CHAIN || where == RCK_IN_A_RACK) {
    const int32_t fx[2] = {LE_INST_FX_MIXER, LE_INST_FX_LIMITER};
    float v[LE_IFX_MIXER_PARAMS + LE_IFX_LIM_PARAMS] = {1.0f, 0.1f, 1.0f};
    CHECK(le_inst_fx_defaults(LE_INST_FX_LIMITER, v + LE_IFX_MIXER_PARAMS, LE_IFX_LIM_PARAMS) ==
          LE_OK);
    CHECK(le_rack_set_effects(&g_rck, right, fx, 2, v, NULL) == LE_OK);
  } else {
    rck_mixer(right, 0.1f, 1.0f);
  }
  if (where == RCK_ON_FED || where == RCK_ON_UNFED) {
    const le_inst_chain ret = {.rack = -1, .is_return = 1, .out = -1};
    rck_limiter(rck_add(&ret));
  }
  rck_play();
  le_rack_note_on(&g_rck, 1, 60, 100, 0);
  for (int32_t at = 0; at < RCK_N; at += block) {
    const int32_t n = RCK_N - at < block ? RCK_N - at : block;
    le_rack_render(&g_rck, g_rck_l + at, g_rck_r + at, n);
  }
  memcpy(out, g_rck_l, sizeof(g_rck_l));
}

/* What meets where chains add up meets in time: a chain waits for one whose
 * effects play late, for one inside a rack, and for a return, unless nothing
 * plays into that. */
static void test_rack_chains_line_up(void) {
  printf("test_rack_chains_line_up\n");
  static float dry[RCK_N], wet[RCK_N];
  enum { LATE = 64 };
  rck_lined_up(RCK_NOWHERE, 256, dry);
  rck_end();
  CHECK(drift_peak(dry, RCK_N) > 1e-4f);
  for (int32_t where = RCK_ON_CHAIN; where <= RCK_ON_UNFED; ++where) {
    for (int32_t block = 256; block > 30; block -= 215) {
      rck_lined_up(where, block, wet);
      const int32_t late = where == RCK_ON_UNFED ? 0 : LATE;
      CHECK(drift_peak(wet, late) < 1e-7f);
      float off = 0.0f;
      for (int32_t i = late; i < RCK_N; ++i) off = fmaxf(off, fabsf(wet[i] - dry[i - late]));
      CHECK(off < 1e-7f);
      if (where == RCK_ON_CHAIN) {
        /* both sides at once */
        off = 0.0f;
        for (int32_t i = late; i < RCK_N; ++i) off = fmaxf(off, fabsf(g_rck_r[i] - wet[i]));
        CHECK(off < 0.02f * drift_peak(wet, RCK_N));
      }
      /* cut short, what waited plays out without a jump */
      le_rack_note_on(&g_rck, 2, 60, 100, 0);
      le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
      const float before = g_rck_l[RCK_N - 1];
      le_rack_cut(&g_rck);
      le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
      CHECK(fabsf(g_rck_l[0] - before) < 0.1f * drift_peak(dry, RCK_N));
      le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
      CHECK(drift_peak(g_rck_l, RCK_N) == 0.0f);
      rck_end();
    }
  }
}

/* A rack's chains share the pedals and the voice budget; a set handed over
 * while one plays takes its place without a jump, and an idle chain sleeps. */
static void test_rack_shares_and_changes(void) {
  printf("test_rack_shares_and_changes\n");
  float l, r;
  rck_begin();
  const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  rck_add(&c);
  rck_add(&c);
  rck_play();
  CHECK(le_rack_sustain(&g_rck, 9, 1) == 0 && (g_rck.sustain_n > 0));
  le_rack_note_on(&g_rck, 1, 60, 100, 0);
  le_rack_note_off(&g_rck, 1);
  CHECK(le_rack_active(&g_rck) == 2 && !le_rack_held(&g_rck, 1));
  CHECK(le_rack_oldest(&g_rck, 1) != UINT64_MAX);
  CHECK(le_rack_fade_oldest(&g_rck, 1) == 1);
  CHECK(le_rack_fading(&g_rck) == 1);
  le_rack_sustain(&g_rck, 9, 0);
  CHECK(!(g_rck.sustain_n > 0));
  /* what only fades is none of the voices the budget counts */
  le_rack_cut(&g_rck);
  CHECK(le_rack_oldest(&g_rck, 0) == UINT64_MAX);
  CHECK(le_rack_active(&g_rck) == 0 && le_rack_fading(&g_rck) > 0);
  le_rack_note_on(&g_rck, 2, 60, 100, 0);
  rck_peaks(&l, &r);
  const float before = g_rck_l[RCK_N - 1];
  /* one with no chains */
  CHECK(le_rack_begin(&g_rck) == LE_OK && le_rack_commit(&g_rck) == LE_OK);
  CHECK(le_rack_fading(&g_rck) > 0); /* the engine renders it, to let it go */
  le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
  CHECK(fabsf(g_rck_l[0] - before) < 0.1f);
  CHECK(g_rck_l[240] == 0.0f && g_rck.leaving == NULL);
  CHECK(le_rack_fading(&g_rck) == 0 && le_rack_active(&g_rck) == 0);
  CHECK(atomic_load(&g_rck.retired) != NULL);
  CHECK(le_rack_begin(&g_rck) == LE_OK && atomic_load(&g_rck.retired) == NULL);
  rck_end();
}

/* What a rack refuses, and what the engine hands it. */
static void test_engine_rack(void) {
  printf("test_engine_rack\n");
  static float l[RCK_N], r[RCK_N];
  le_engine* e = ins_engine(INS_SR);
  le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  CHECK(le_engine_begin_instrument_rack(e, LE_MAX_INSTRUMENTS) == LE_ERR_INVALID);
  CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == LE_ERR_INVALID); /* none begun */
  CHECK(le_engine_commit_instrument_rack(e, 0) == LE_ERR_INVALID);
  CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
  CHECK(le_engine_add_rack_chain(e, 0, NULL, NULL) == LE_ERR_INVALID);
  c.rack = 0;
  CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == LE_ERR_INVALID); /* inside none */
  c = ins_chain(-1, LE_INST_DEVICE_NONE);
  CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == LE_ERR_INVALID);
  c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  c.key.fade_lo = 100;
  c.key.fade_hi = 90;
  CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == LE_ERR_INVALID);
  c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  float v[LE_DRIFT_PARAMS];
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, v, LE_DRIFT_PARAMS) == LE_OK);
  v[3] = NAN;
  CHECK(le_engine_add_rack_chain(e, 0, &c, v) == LE_ERR_INVALID);
  CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == 0);
  /* samples go to the chain that plays them, and to no other */
  c = ins_chain(-1, LE_INST_DEVICE_SAMPLER);
  CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == 1);
  CHECK(le_engine_begin_instrument_samples(e, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_begin_instrument_samples(e, 0, 2) == LE_ERR_INVALID);
  CHECK(le_engine_begin_instrument_samples(e, 0, 1) == LE_OK);
  CHECK(le_engine_commit_instrument_samples(e, 0, 1) == LE_OK);
  CHECK(le_engine_set_rack_chain_effects(e, 0, 2, NULL, 0, NULL, NULL) == LE_ERR_INVALID);
  const int32_t fx = LE_INST_FX_MIXER;
  CHECK(le_engine_set_rack_chain_effects(e, 0, 0, &fx, 1, NULL, NULL) == LE_OK);
  CHECK(le_engine_commit_instrument_rack(e, 0) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 60, 100) == LE_OK);
  drift_run(e, RCK_N, 64, 0, l, r);
  CHECK(drift_peak(l, RCK_N) > 1e-3f);
  /* another device: the rack's note fades, and a rack handed over then lets
   * the first go all the same */
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_DRIFT, NULL) == LE_OK);
  drift_run(e, RCK_N, 64, 0, l, r);
  CHECK(drift_peak(l + RCK_N / 2, RCK_N / 2) == 0.0f);
  CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
  CHECK(le_engine_commit_instrument_rack(e, 0) == LE_OK);
  drift_run(e, RCK_N, 64, 0, l, r);
  const le_rack* rack = (const le_rack*)le_instruments_device(e, LE_INST_DEVICE_RACK, 0);
  CHECK(rack->leaving == NULL && atomic_load(&rack->retired) != NULL);
  /* the next look at the engine frees what it let go */
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(atomic_load(&rack->retired) == NULL);
  le_engine_destroy(e);
}

static void run_instrument_rack_tests(void) {
  test_rack_chains_play_their_zones();
  test_rack_pads_and_choke();
  test_rack_returns();
  test_rack_returns_in_a_loop();
  test_rack_return_wakes_for_its_echo();
  test_rack_chains_line_up();
  test_rack_shares_and_changes();
  test_engine_rack();
}
