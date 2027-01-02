/* SEG-109: several instruments side by side (instrument_rack.c): a rack
 * driven directly, then a slot of the engine playing one. Included from
 * test_engine_core.c after test_engine_instrument_fx.h. */

#include "instrument_note_fx.h"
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
  le_rack_take(&g_rck);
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

/* Effects of a chain, and what one hit does to another `gap` blocks of RCK_N
 * frames later. */
typedef struct rck_rest {
  int32_t fx[2], count;
  float v[2 * LE_INST_FX_MAX_PARAMS];
  int32_t gap;
  int32_t turn; /* the value a parameter turned while it is silent has in v */
  float to;     /* and its new one; -1: none */
  int32_t cut;  /* the block a cut comes before; 0: none */
} rck_rest;

static void rck_rest_fx(rck_rest* t, int32_t count, int32_t a, int32_t b) {
  *t = (rck_rest){.fx = {a, b}, .count = count, .gap = 12, .turn = -1};
  const int32_t n = le_inst_fx_find(a)->params;
  CHECK(le_inst_fx_defaults(a, t->v, n) == LE_OK);
  if (count == 2) CHECK(le_inst_fx_defaults(b, t->v + n, le_inst_fx_find(b)->params) == LE_OK);
}

static void rck_rest_set(const rck_rest* t, int effects) {
  rck_begin();
  le_inst_chain pad = rck_chain(-1);
  pad.pad_note = 36;
  pad.play_note = 60;
  pad.choke = 1;
  const int32_t at = rck_add(&pad);
  /* one that is not heard, to end its note */
  pad.pad_note = 37;
  rck_mixer(rck_add(&pad), 0.0f, 0.0f);
  if (effects) CHECK(le_rack_set_effects(&g_rck, at, t->fx, t->count, t->v, NULL) == LE_OK);
}

enum { RCK_REST = 40 * RCK_N };
static float g_rck_rest[2][2][RCK_REST];

/* The two hits, with the chain's effects or without, into `out`. */
static void rck_rest_play(rck_rest t, int effects, float out[2][RCK_REST]) {
  rck_rest_set(&t, effects);
  rck_play();
  for (int32_t b = 0; b < t.gap + 8; ++b) {
    if (b == 0 || b == t.gap) le_rack_note_on(&g_rck, 1, 36, 127, 0);
    if (b == 1 || b == t.gap + 1) le_rack_note_on(&g_rck, 2, 37, 127, 0);
    if (t.cut > 0 && b == t.cut) le_rack_cut(&g_rck);
    if (b == t.gap / 2 && t.turn >= 0) {
      t.v[t.turn] = t.to;
      rck_rest_set(&t, effects);
      rck_play();
    }
    le_rack_render(&g_rck, out[0] + b * RCK_N, out[1] + b * RCK_N, RCK_N);
  }
  rck_end();
}

static le_fx_strip* rck_strip(const rck_rest* t) {
  le_fx_strip* s = NULL;
  CHECK(le_fx_strip_new(RCK_SR, t->fx, t->count, t->v, NULL, &s) == LE_OK);
  return s;
}

/* How far apart, in decibels under the loudest sample, the chain is from
 * effects that run all the time. */
static double rck_rest_apart(rck_rest t) {
  rck_rest_play(t, 1, g_rck_rest[0]);
  rck_rest_play(t, 0, g_rck_rest[1]);
  le_fx_strip* s = rck_strip(&t);
  const le_inst_beat beat = {.frame = 2.0 / RCK_SR, .bar = 4.0};
  float peak = 0.0f, apart = 0.0f;
  for (int32_t b = 0; b < t.gap + 8; ++b) {
    if (t.cut > 0 && b == t.cut) le_fx_strip_cut(s);
    if (b == t.gap / 2 && t.turn >= 0) {
      le_fx_strip_free(s);
      t.v[t.turn] = t.to;
      s = rck_strip(&t);
    }
    float *l = g_rck_rest[1][0] + b * RCK_N, *r = g_rck_rest[1][1] + b * RCK_N;
    for (int32_t i = 0; i < RCK_N; i += 96) le_fx_strip_run(s, l + i, r + i, 96, &beat);
    for (int32_t i = 0; i < RCK_N; ++i) {
      peak = fmaxf(peak, fabsf(l[i]));
      apart = fmaxf(apart, fabsf(l[i] - g_rck_rest[0][0][b * RCK_N + i]));
      apart = fmaxf(apart, fabsf(r[i] - g_rck_rest[0][1][b * RCK_N + i]));
    }
  }
  le_fx_strip_free(s);
  CHECK(peak > 1e-3f);
  return 20.0 * log10((double)(apart / peak) + 1e-15);
}

/* A Glue Compressor that turns the hit well down and lets go by `release`. */
static void rck_rest_glue(rck_rest* t, float ratio, float release) {
  rck_rest_fx(t, 1, LE_INST_FX_GLUE, 0);
  t->v[LE_IFX_GLU_THRESHOLD] = -40.0f;
  t->v[LE_IFX_GLU_RATIO] = ratio;
  t->v[LE_IFX_GLU_RELEASE] = release;
  t->v[LE_IFX_GLU_MAKEUP] = 6.0f;
}

/* A chain's effects stop a tenth of a second after they have gone quiet, not
 * ten seconds after: a filter that would ring on, under what can be heard,
 * plays nothing at all. */
static void test_rack_silent_effects_stop(void) {
  printf("test_rack_silent_effects_stop\n");
  rck_rest t;
  rck_rest_fx(&t, 1, LE_INST_FX_EQ_EIGHT, 0);
  t.v[LE_IFX_EQ8_ADAPTIVE] = 0.0f;
  t.v[LE_IFX_EQ8_BANDS + LE_IFX_EQ8_BAND_TYPE] = 3.0f;
  t.v[LE_IFX_EQ8_BANDS + LE_IFX_EQ8_BAND_GAIN] = 15.0f;
  t.v[LE_IFX_EQ8_BANDS + LE_IFX_EQ8_BAND_FREQ] = 100.0f;
  t.v[LE_IFX_EQ8_BANDS + LE_IFX_EQ8_BAND_Q] = 18.0f;
  t.gap = 30;
  rck_rest_play(t, 1, g_rck_rest[0]);
  const float* l = g_rck_rest[0][0];
  int32_t last = -1;
  for (int32_t i = 0; i < t.gap * RCK_N; ++i) {
    if (fabsf(l[i]) > 1e-6f) last = i;
  }
  CHECK(last > 0 && last < 25 * RCK_N);
  CHECK(drift_peak(l + last + 1, 2400) > 0.0f);
  CHECK(drift_peak(l + last + 1 + RCK_N + LE_FX_STRIP_FRAMES, 2 * RCK_N) == 0.0f);
}

/* And what comes after the silence sounds as if they had gone on. */
static void test_rack_rested_effects_sound_the_same(void) {
  printf("test_rack_rested_effects_sound_the_same\n");
  static const int32_t plain[6] = {LE_INST_FX_EQ_EIGHT,   LE_INST_FX_CHANNEL_EQ,
                                   LE_INST_FX_EQ_THREE,   LE_INST_FX_UTILITY,
                                   LE_INST_FX_SATURATOR, LE_INST_FX_OVERDRIVE};
  rck_rest t;
  for (int i = 0; i < 6; ++i) {
    rck_rest_fx(&t, 1, plain[i], 0);
    CHECK(rck_rest_apart(t) < -90.0);
  }
  /* each release, and the gain is still on its way when the next hit comes */
  for (int32_t release = 0; release < 7; ++release) {
    for (int32_t ratio = 0; ratio < 3; ++ratio) {
      rck_rest_glue(&t, (float)ratio, (float)release);
      /* 2:1 is over its release first */
      t.gap = ratio == 0 ? 20 : 6 + 3 * release;
      CHECK(rck_rest_apart(t) < -90.0);
    }
  }
  rck_rest_glue(&t, 1.0f, 6.0f);
  t.v[LE_IFX_GLU_OVERSAMPLE] = 1.0f;
  CHECK(rck_rest_apart(t) < -90.0);
  /* a cut while they do nothing empties them as ever */
  rck_rest_glue(&t, 1.0f, 6.0f);
  t.cut = 8;
  CHECK(rck_rest_apart(t) < -90.0);
  rck_rest_glue(&t, 1.0f, 3.0f);
  t.v[LE_IFX_GLU_EQ_ON] = 1.0f;
  CHECK(rck_rest_apart(t) < -90.0);
  /* its detector's filter rings on: it stops once that is over */
  t.v[LE_IFX_GLU_EQ_MODE] = 4.0f;
  t.v[LE_IFX_GLU_EQ_FREQ] = 30.0f;
  t.v[LE_IFX_GLU_EQ_Q] = 12.0f;
  CHECK(rck_rest_apart(t) < -90.0);
}

/* A sound on an offset leaves the detector of a Glue Compressor full of it,
 * which pulls the gain down again in the silence after it: the effect goes on
 * for that long, and the next sound meets the same gain. */
static void test_rack_glue_lets_an_offset_go(void) {
  printf("test_rack_glue_lets_an_offset_go\n");
  enum { BLOCK = 96, SOUND = RCK_SR / 2 };
  static const int32_t silence[3] = {RCK_SR * 2 / 5, RCK_SR * 2, RCK_SR * 6};
  const le_inst_beat beat = {.frame = 2.0 / RCK_SR, .bar = 4.0};
  /* struck again while the offset still pulls, and when it is long gone; then
   * at 2:1 without a range, which lets go of everything as the others do */
  for (int k = 0; k < 3; ++k) {
    rck_rest t;
    rck_rest_glue(&t, k == 2 ? 0.0f : 1.0f, k == 2 ? 4.0f : 0.0f);
    if (k == 2) t.v[LE_IFX_GLU_RANGE] = t.v[LE_IFX_GLU_ATTACK] = 0.0f;
    le_fx_strip *on = rck_strip(&t), *rests = rck_strip(&t);
    const int32_t again = SOUND + silence[k];
    int32_t rested = 0, stopped = 0;
    float peak = 0.0f, apart = 0.0f;
    for (int32_t at = 0; at < again + SOUND; at += BLOCK) {
      const int sounds = at < SOUND || at >= again;
      float l[2][BLOCK], r[2][BLOCK];
      for (int32_t i = 0; i < BLOCK; ++i) {
        const float wave = sinf(6.2831853f * 110.0f * (float)(at + i) / RCK_SR);
        const float x = (k == 2 ? 0.5f : 0.8f) + 0.5f * wave;
        l[0][i] = l[1][i] = r[0][i] = r[1][i] = sounds ? x : 0.0f;
      }
      le_fx_strip_run(on, l[0], r[0], BLOCK, &beat);
      if (!sounds && at >= SOUND + RCK_N && le_fx_strip_rests(rests)) {
        rested += BLOCK;
        stopped += BLOCK;
        continue;
      }
      if (rested > 0 && sounds) {
        le_fx_strip_rest(rests, rested);
        rested = 0;
      }
      le_fx_strip_run(rests, l[1], r[1], BLOCK, &beat);
      for (int32_t i = 0; i < BLOCK; ++i) {
        peak = fmaxf(peak, fabsf(l[0][i]));
        apart = fmaxf(apart, fabsf(l[0][i] - l[1][i]));
      }
    }
    CHECK(peak > 0.1f && apart < 3e-5f * peak);
    if (k > 0) CHECK(stopped > silence[k] / 4);
    le_fx_strip_free(on);
    le_fx_strip_free(rests);
  }
}

/* A value turned while the chain is silent is what the next hit meets. */
static void test_rack_turned_while_silent(void) {
  printf("test_rack_turned_while_silent\n");
  rck_rest t;
  rck_rest_glue(&t, 1.0f, 6.0f);
  t.turn = LE_IFX_GLU_MAKEUP;
  t.to = 15.0f;
  CHECK(rck_rest_apart(t) < -90.0);
  rck_rest_fx(&t, 1, LE_INST_FX_SATURATOR, 0);
  t.turn = LE_IFX_SAT_PRE_DRIVE;
  t.to = 12.0f;
  CHECK(rck_rest_apart(t) < -90.0);
}

/* What sounds long after the hit keeps every effect of its chain running: a
 * repeat after a silence, a reverb to its end, a wave that turns on. */
static void test_rack_late_effects_go_on(void) {
  printf("test_rack_late_effects_go_on\n");
  rck_rest t;
  rck_rest_fx(&t, 2, LE_INST_FX_DELAY, LE_INST_FX_EQ_EIGHT);
  t.v[LE_IFX_DELAY_SYNC_L] = t.v[LE_IFX_DELAY_SYNC_R] = 0.0f;
  t.v[LE_IFX_DELAY_TIME_L] = t.v[LE_IFX_DELAY_TIME_R] = 2.0f;
  t.v[LE_IFX_DELAY_DRY_WET] = 1.0f;
  t.gap = 30;
  CHECK(rck_rest_apart(t) < -90.0);
  /* nothing after the hit, then its repeat two seconds later */
  CHECK(drift_peak(g_rck_rest[0][0] + 15 * RCK_N, 4 * RCK_N) < 1e-6f);
  CHECK(drift_peak(g_rck_rest[0][0] + 20 * RCK_N, 3 * RCK_N) > 1e-3f);
  rck_rest_fx(&t, 2, LE_INST_FX_REVERB, LE_INST_FX_EQ_EIGHT);
  t.gap = 30;
  CHECK(rck_rest_apart(t) < -90.0);
  CHECK(drift_peak(g_rck_rest[0][0] + 10 * RCK_N, RCK_N) > 1e-5f);
  rck_rest_fx(&t, 2, LE_INST_FX_AUTO_PAN, LE_INST_FX_EQ_EIGHT);
  t.v[LE_IFX_APN_AMOUNT] = 1.0f;
  t.v[LE_IFX_APN_RATE] = 0.13f;
  t.gap = 30;
  CHECK(rck_rest_apart(t) < -90.0);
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
  /* a velocity between two ranges is in the lower one */
  rck_begin();
  low = high = rck_chain(-1);
  low.velocity = (le_inst_range){0, 63, 0, 63};
  high.velocity = (le_inst_range){64, 127, 64, 127};
  rck_mixer(rck_add(&low), 1.0f, -1.0f);
  rck_mixer(rck_add(&high), 1.0f, 1.0f);
  rck_play();
  le_rack_note_on(&g_rck, 1, 60, 63.75f, 0);
  rck_peaks(&l, &r);
  CHECK(l > 1e-3f && r < 1e-6f);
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

/* A chain whose effect repeats a hit after 16 seconds of nothing stays awake
 * for it. */
static void test_rack_waits_for_a_late_repeat(void) {
  printf("test_rack_waits_for_a_late_repeat\n");
  float l, r, first = 0.0f, between = 0.0f, late = 0.0f;
  rck_begin();
  const le_inst_chain c = rck_chain(-1);
  const int32_t at = rck_add(&c), fx = LE_INST_FX_SPECTRAL_TIME;
  float v[LE_IFX_SPT_PARAMS];
  CHECK(le_inst_fx_defaults(fx, v, LE_IFX_SPT_PARAMS) == LE_OK);
  v[LE_IFX_SPT_TIME_UNIT] = 1.0f;
  v[LE_IFX_SPT_TIME_NOTE] = 21.0f; /* 8 bars */
  v[LE_IFX_SPT_RESOLUTION] = 3.0f;
  CHECK(le_rack_set_effects(&g_rck, at, &fx, 1, v, NULL) == LE_OK);
  rck_play();
  le_rack_set_tempo(&g_rck, 120.0f);
  le_rack_note_on(&g_rck, 1, 60, 100, 0);
  for (int32_t i = 0; i < 180; ++i) {
    rck_peaks(&l, &r);
    if (i < 100) first = fmaxf(first, l);
    else if (i < 155) between = fmaxf(between, l);
    else late = fmaxf(late, l);
  }
  CHECK(first > 1e-3f);
  CHECK(between < 1e-6f);
  CHECK(late > 0.1f * first);
  rck_end();
}

/* A chain's effect knows where the song is: what sounds at the bar is
 * repeated a sixteenth later, and the note itself is not heard. */
static void test_rack_effects_follow_the_song(void) {
  printf("test_rack_effects_follow_the_song\n");
  rck_begin();
  const le_inst_chain c = rck_chain(-1);
  const int32_t at = rck_add(&c), fx = LE_INST_FX_BEAT_REPEAT;
  float v[LE_IFX_BRP_PARAMS];
  CHECK(le_inst_fx_defaults(fx, v, LE_IFX_BRP_PARAMS) == LE_OK);
  v[LE_IFX_BRP_MIX] = 2.0f;
  CHECK(le_rack_set_effects(&g_rck, at, &fx, 1, v, NULL) == LE_OK);
  rck_play();
  le_rack_set_tempo(&g_rck, 120.0f);
  const le_inst_beat beat = {
      .bpm = 120.0f, .frame = 1.0 / 24000, .bar = 4.0, .at = 3.9, .running = 1};
  le_rack_set_beat(&g_rck, &beat);
  float before = 0.0f;
  int32_t first = -1;
  for (int32_t i = 0; i < 12000; i += 480) {
    if (i == 2400) le_rack_note_on(&g_rck, 1, 60, 100, 0);
    le_rack_render(&g_rck, g_rck_l, g_rck_r, 480);
    for (int32_t j = 0; j < 480 && first < 0; ++j) {
      if (fabsf(g_rck_l[j]) > 1e-5f) first = i + j;
    }
    if (i < 7920) before = fmaxf(before, drift_peak(g_rck_l, 480));
  }
  CHECK(before == 0.0f);
  CHECK(first >= 8400 - 48 && first < 8400 + 240);
  rck_end();
}

/* Without a song a chain that slept has its place with the others still. */
static void test_rack_effects_count_together(void) {
  printf("test_rack_effects_count_together\n");
  float left[2];
  const int32_t fx = LE_INST_FX_AUTO_PAN;
  float v[LE_IFX_APN_PARAMS];
  CHECK(le_inst_fx_defaults(fx, v, LE_IFX_APN_PARAMS) == LE_OK);
  v[LE_IFX_APN_SYNC] = v[LE_IFX_APN_AMOUNT] = 1.0f;
  v[LE_IFX_APN_BEATS] = 15.0f; /* a bar */
  for (int k = 0; k < 2; ++k) {
    rck_begin();
    const le_inst_chain c = rck_chain(-1);
    const int32_t at = rck_add(&c);
    CHECK(le_rack_set_effects(&g_rck, at, &fx, 1, v, NULL) == LE_OK);
    rck_play();
    le_rack_set_tempo(&g_rck, 120.0f);
    const le_inst_beat beat = {.bpm = 120.0f, .frame = 1.0 / 24000, .bar = 4.0};
    /* the second time a knock keeps it awake for a part of the way */
    if (k == 1) le_rack_note_on(&g_rck, 1, 60, 100, 0);
    for (int32_t i = 0; i < 20 * 96000 + 36000; i += 480) {
      le_rack_set_beat(&g_rck, &beat);
      le_rack_render(&g_rck, g_rck_l, g_rck_r, 480);
      if (i == 48000 && k == 1) le_rack_note_off(&g_rck, 1);
    }
    le_rack_note_on(&g_rck, 2, 60, 100, 0);
    float l, r;
    rck_peaks(&l, &r);
    CHECK(l > 0.01f || r > 0.01f);
    left[k] = l / (l + r); /* one knock is not quite the next */
    rck_end();
  }
  if (!(fabsf(left[1] - left[0]) < 0.02f)) printf("  %g and %g\n", left[0], left[1]);
  CHECK(fabsf(left[1] - left[0]) < 0.02f);
}

/* However long a chain has been silent, it repeats at the song's beats. */
static void test_rack_effects_count_through_silence(void) {
  printf("test_rack_effects_count_through_silence\n");
  enum { BEAT = 24000 };
  for (int32_t from = 0; from < 4; ++from) {
    rck_begin();
    const le_inst_chain c = rck_chain(-1);
    const int32_t at = rck_add(&c), fx = LE_INST_FX_BEAT_REPEAT;
    float v[LE_IFX_BRP_PARAMS];
    CHECK(le_inst_fx_defaults(fx, v, LE_IFX_BRP_PARAMS) == LE_OK);
    v[LE_IFX_BRP_MIX] = 2.0f;
    v[LE_IFX_BRP_OFFSET] = 12.0f; /* three beats into the bar */
    CHECK(le_rack_set_effects(&g_rck, at, &fx, 1, v, NULL) == LE_OK);
    rck_play();
    le_rack_set_tempo(&g_rck, 120.0f);
    /* a note, twenty seconds of nothing, and one a beat into a bar */
    const int32_t again = (41 - from) * BEAT;
    int32_t first = -1;
    for (int32_t i = 0; i < again + 4 * BEAT; i += 480) {
      const le_inst_beat beat = {.bpm = 120.0f,
                                 .frame = 1.0 / BEAT,
                                 .bar = 4.0,
                                 .at = from + (double)i / BEAT,
                                 .running = 1};
      le_rack_set_beat(&g_rck, &beat);
      if (i == 0 || i == again) le_rack_note_on(&g_rck, i == 0 ? 1 : 2, 60, 100, 0);
      if (i == 480) le_rack_note_off(&g_rck, 1);
      le_rack_render(&g_rck, g_rck_l, g_rck_r, 480);
      for (int32_t j = 0; j < 480 && i >= again && first < 0; ++j) {
        if (fabsf(g_rck_l[j]) > 1e-5f) first = i + j - again;
      }
    }
    const int32_t want = 2 * BEAT + BEAT / 4;
    if (abs(first - want) > 240) printf("  from beat %d: %d, not %d\n", from, first, want);
    CHECK(abs(first - want) <= 240);
    rck_end();
  }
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
  le_rack_take(&g_rck);
  CHECK(le_rack_fading(&g_rck) > 0); /* the engine renders it, to let it go */
  le_rack_render(&g_rck, g_rck_l, g_rck_r, RCK_N);
  CHECK(fabsf(g_rck_l[0] - before) < 0.1f);
  CHECK(g_rck_l[240] == 0.0f && g_rck.leaving == NULL);
  CHECK(le_rack_fading(&g_rck) == 0 && le_rack_active(&g_rck) == 0);
  CHECK(atomic_load(&g_rck.retired) != NULL);
  CHECK(le_rack_begin(&g_rck) == LE_OK && atomic_load(&g_rck.retired) == NULL);
  rck_end();
}

/* What comes out of note effects: each key and its velocity, 0 let go. */
static struct {
  int32_t n, key[32];
  float velocity[32];
} g_nfx;

static void nfx_play(void* to, int32_t key, float velocity) {
  CHECK(to == &g_nfx && g_nfx.n < 32);
  g_nfx.key[g_nfx.n] = key;
  g_nfx.velocity[g_nfx.n++] = velocity;
}

static le_note_time g_nfx_time = {.frame = 1.0, .second = 2.0, .bar = 4.0};
static const le_note_out g_nfx_out = {&g_nfx_time, nfx_play, &g_nfx};

static void nfx_note(le_note_fx* fx, uint32_t origin, int32_t note, float velocity) {
  g_nfx.n = 0;
  le_note_fx_note(fx, origin, note, velocity, 0, &g_nfx_out);
}

static le_note_fx* nfx_one(int32_t effect, const float* v) {
  le_note_fx* fx = NULL;
  CHECK(le_note_fx_new(&effect, 1, v, &fx) == LE_OK && fx != NULL);
  return fx;
}

/* The one note that comes out for `note`, or -1 for none. */
static int32_t nfx_key(le_note_fx* fx, int32_t note) {
  nfx_note(fx, (uint32_t)note, note, 100.0f);
  const int32_t key = g_nfx.n > 0 && g_nfx.velocity[g_nfx.n - 1] > 0.0f ? g_nfx.key[g_nfx.n - 1] : -1;
  le_note_fx_off(fx, (uint32_t)note, &g_nfx_out);
  CHECK(!le_note_fx_held(fx, (uint32_t)note));
  return key;
}

static float nfx_velocity(const float* v, float velocity) {
  le_note_fx* fx = nfx_one(LE_NOTE_FX_VELOCITY, v);
  nfx_note(fx, 1, 60, velocity);
  const float out = g_nfx.n == 1 ? g_nfx.velocity[0] : 0.0f;
  le_note_fx_free(fx);
  return out;
}

static void test_note_fx_velocity(void) {
  printf("test_note_fx_velocity\n");
  /* drive, compand, random, mode, most, least, range, lowest */
  const float plain[] = {0, 0, 0, 0, 127, 0, 127, 0};
  CHECK(fabsf(nfx_velocity(plain, 64.0f) - 64.0f) < 1e-3f);
  CHECK(fabsf(nfx_velocity(plain, 127.0f) - 127.0f) < 1e-3f);
  const float driven[] = {1, 0, 0, 0, 127, 0, 127, 0};
  CHECK(fabsf(nfx_velocity(driven, 8.0f) - 64.0f) < 1e-3f); /* 128 (8 / 128)^(1 / 4) */
  const float inverted[] = {0, 0, 0, 0, 20, 110, 127, 0};
  CHECK(nfx_velocity(inverted, 10.0f) > 100.0f && nfx_velocity(inverted, 120.0f) < 30.0f);
  const float gated[] = {0, 0, 0, 1, 127, 0, 60, 30};
  CHECK(nfx_velocity(gated, 20.0f) == 0.0f && nfx_velocity(gated, 100.0f) == 0.0f);
  CHECK(nfx_velocity(gated, 60.0f) > 1.0f);
  const float fixed[] = {0, 0, 0, 2, 88, 0, 127, 0};
  CHECK(nfx_velocity(fixed, 3.0f) == 88.0f && nfx_velocity(fixed, 127.0f) == 88.0f);
  /* a range of nothing splits at its one velocity */
  const float narrow[] = {0, 0, 0, 0, 127, 0, 0, 64};
  CHECK(nfx_velocity(narrow, 63.0f) == 1.0f && nfx_velocity(narrow, 65.0f) == 127.0f);
  const float random[] = {0, 0, 40, 0, 127, 0, 127, 0};
  le_note_fx* fx = nfx_one(LE_NOTE_FX_VELOCITY, random);
  float lo = 127.0f, hi = 0.0f;
  for (int32_t i = 0; i < 200; ++i) {
    nfx_note(fx, 1, 60, 64.0f);
    lo = fminf(lo, g_nfx.velocity[g_nfx.n - 1]);
    hi = fmaxf(hi, g_nfx.velocity[g_nfx.n - 1]);
  }
  CHECK(lo >= 24.0f && lo < 34.0f && hi <= 104.0f && hi > 94.0f);
  le_note_fx_free(fx);
}

static void test_note_fx_keys(void) {
  printf("test_note_fx_keys\n");
  le_note_fx* fx = nfx_one(LE_NOTE_FX_PITCH, (const float[]){5, 48, 24, 0});
  CHECK(nfx_key(fx, 47) == -1 && nfx_key(fx, 48) == 53 && nfx_key(fx, 72) == 77);
  CHECK(nfx_key(fx, 73) == -1);
  le_note_fx_free(fx);
  fx = nfx_one(LE_NOTE_FX_PITCH, (const float[]){5, 48, 24, 1});
  CHECK(nfx_key(fx, 60) == 65 && nfx_key(fx, 70) == 50 && nfx_key(fx, 40) == 70);
  le_note_fx_free(fx);
  fx = nfx_one(LE_NOTE_FX_PITCH, (const float[]){5, 48, 24, 2});
  CHECK(nfx_key(fx, 60) == 65 && nfx_key(fx, 70) == 72 && nfx_key(fx, 20) == 48);
  le_note_fx_free(fx);
  fx = nfx_one(LE_NOTE_FX_PITCH, (const float[]){60, 0, 127, 0});
  CHECK(nfx_key(fx, 100) == 127); /* past the last key: the last */
  le_note_fx_free(fx);
  /* base, transpose, fold, lowest, range, then what each key of the octave
   * turns into, -1 for none */
  fx = nfx_one(LE_NOTE_FX_SCALE,
               (const float[]){0, 0, 0, 0, 60, 0, -1, 2, 2, 4, 5, 5, 7, 7, 9, 9, 11});
  CHECK(nfx_key(fx, 48) == 48 && nfx_key(fx, 49) == -1 && nfx_key(fx, 51) == 50);
  CHECK(nfx_key(fx, 61) == 61); /* above the range: as it was */
  le_note_fx_free(fx);
  fx = nfx_one(LE_NOTE_FX_SCALE,
               (const float[]){7, 0, 1, 0, 127, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9});
  CHECK(nfx_key(fx, 55) == 52 && nfx_key(fx, 66) == 64);
  le_note_fx_free(fx);
  /* chance, choices, scale, sign, alternate */
  fx = nfx_one(LE_NOTE_FX_RANDOM, (const float[]){1, 3, 2, 2, 1});
  const int32_t turns[] = {60, 62, 64, 60, 58, 56, 60};
  for (int32_t i = 0; i < 7; ++i) CHECK(nfx_key(fx, 60) == turns[i]);
  CHECK(nfx_key(fx, 72) == 72); /* another key starts over */
  le_note_fx_free(fx);
  fx = nfx_one(LE_NOTE_FX_RANDOM, (const float[]){1, 3, 2, 0, 0});
  int32_t seen[7] = {0};
  for (int32_t i = 0; i < 100; ++i) {
    const int32_t by = nfx_key(fx, 60) - 60;
    CHECK(by == 2 || by == 4 || by == 6);
    if (by >= 0 && by < 7) seen[by]++;
  }
  CHECK(seen[2] > 0 && seen[4] > 0 && seen[6] > 0);
  le_note_fx_free(fx);
  fx = nfx_one(LE_NOTE_FX_RANDOM, (const float[]){0, 3, 2, 0, 0});
  CHECK(nfx_key(fx, 60) == 60);
  le_note_fx_free(fx);
}

/* Which keys are held, by whom, and what several effects make of a note. */
static void test_note_fx_hold(void) {
  printf("test_note_fx_hold\n");
  const int32_t two[] = {LE_NOTE_FX_CHORD, LE_NOTE_FX_PITCH};
  const float v[] = {4, 7, 7, 0, 0, 0, 0.5f, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 12, 0, 127, 0};
  le_note_fx* fx = NULL;
  CHECK(le_note_fx_new(two, 2, v, &fx) == LE_OK);
  nfx_note(fx, 1, 60, 100.0f);
  CHECK(g_nfx.n == 3 && g_nfx.key[0] == 72 && g_nfx.key[1] == 76 && g_nfx.key[2] == 79);
  CHECK(g_nfx.velocity[0] == 100.0f && g_nfx.velocity[1] == 50.0f);
  /* another chord with a key of the first: both hold it, and the first to let
   * go ends it */
  nfx_note(fx, 2, 67, 80.0f);
  CHECK(g_nfx.n == 3 && g_nfx.key[0] == 79 && g_nfx.velocity[0] == 80.0f);
  g_nfx.n = 0;
  le_note_fx_off(fx, 1, &g_nfx_out);
  CHECK(g_nfx.n == 3 && g_nfx.key[2] == 79 && g_nfx.velocity[2] == 0.0f);
  CHECK(!le_note_fx_held(fx, 1) && le_note_fx_held(fx, 2));
  /* a strike takes the place of what its origin holds; one that joins a chord
   * does not */
  nfx_note(fx, 2, 40, 80.0f);
  CHECK(g_nfx.n == 6 && g_nfx.velocity[2] == 0.0f && g_nfx.key[3] == 52);
  g_nfx.n = 0;
  le_note_fx_note(fx, 2, 41, 80.0f, 1, &g_nfx_out);
  CHECK(g_nfx.n == 3 && g_nfx.velocity[0] == 80.0f);
  g_nfx.n = 0;
  le_note_fx_off_matching(fx, 0xf0, 0x10, &g_nfx_out);
  CHECK(g_nfx.n == 0);
  le_note_fx_off_matching(fx, 0xf0, 0, &g_nfx_out);
  CHECK(g_nfx.n == 6 && !le_note_fx_held(fx, 2));
  nfx_note(fx, 3, 60, 80.0f);
  le_note_fx_cut(fx);
  CHECK(!le_note_fx_held(fx, 3));
  /* no more keys than it holds, and none that nobody could let go of */
  int32_t struck = 0;
  for (uint32_t i = 0; i < 60; ++i) {
    nfx_note(fx, 100 + i, 30 + (int32_t)i, 80.0f);
    struck += g_nfx.n;
  }
  CHECK(struck == 128);
  le_note_fx_free(fx);
  /* a Scale's keys have one holder, the last */
  float to_one[LE_NFX_SCALE_PARAMS] = {0, 0, 0, 0, 127};
  fx = nfx_one(LE_NOTE_FX_SCALE, to_one);
  nfx_note(fx, 1, 60, 100.0f);
  nfx_note(fx, 2, 61, 90.0f);
  CHECK(g_nfx.n == 2 && g_nfx.key[0] == 60 && g_nfx.velocity[0] == 0.0f);
  CHECK(g_nfx.key[1] == 60 && g_nfx.velocity[1] == 90.0f);
  CHECK(!le_note_fx_held(fx, 1) && le_note_fx_held(fx, 2));
  le_note_fx_free(fx);
}

static void nfx_count(void* to, int32_t key, float velocity) {
  (void)key;
  (void)velocity;
  ++*(int32_t*)to;
}

/* Chords in series multiply, whatever comes out of the last one; and no two
 * chains roll alike. */
static void test_note_fx_bounds(void) {
  printf("test_note_fx_bounds\n");
  int32_t ids[LE_NOTE_FX_MAX];
  float v[LE_NOTE_FX_MAX * LE_NFX_CHORD_PARAMS];
  for (int32_t i = 0; i < LE_NOTE_FX_MAX - 1; ++i) {
    const float six[LE_NFX_CHORD_PARAMS] = {1, 2, 3, 4, 5, 6, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
    ids[i] = LE_NOTE_FX_CHORD;
    memcpy(v + i * LE_NFX_CHORD_PARAMS, six, sizeof(six));
  }
  /* a Scale has one holder a key, so its keys never fill what is held */
  ids[LE_NOTE_FX_MAX - 1] = LE_NOTE_FX_SCALE;
  memcpy(v + (LE_NOTE_FX_MAX - 1) * LE_NFX_CHORD_PARAMS,
         (const float[LE_NFX_SCALE_PARAMS]){0, 0, 0, 0, 127},
         LE_NFX_SCALE_PARAMS * sizeof(float));
  le_note_fx* fx = NULL;
  CHECK(le_note_fx_new(ids, LE_NOTE_FX_MAX, v, &fx) == LE_OK);
  int32_t played = 0;
  const le_note_out count = {&g_nfx_time, nfx_count, &played};
  le_note_fx_note(fx, 1, 60, 100.0f, 0, &count);
  CHECK(played > 100 && played <= 2048);
  le_note_fx_free(fx);
  const float any[LE_NFX_RANDOM_PARAMS] = {1, 12, 1, 0, 0};
  le_note_fx* a = nfx_one(LE_NOTE_FX_RANDOM, any);
  le_note_fx* b = nfx_one(LE_NOTE_FX_RANDOM, any);
  int32_t same = 0;
  for (int32_t i = 0; i < 100; ++i) same += nfx_key(a, 60) == nfx_key(b, 60);
  CHECK(same < 30);
  le_note_fx_free(a);
  le_note_fx_free(b);
}

static void test_note_fx_refuses(void) {
  printf("test_note_fx_refuses\n");
  le_note_fx* fx = (le_note_fx*)&g_nfx;
  CHECK(le_note_fx_new(NULL, 0, NULL, &fx) == LE_OK && fx == NULL);
  float v[LE_NOTE_FX_MAX_PARAMS * (LE_NOTE_FX_MAX + 1)] = {0};
  int32_t ids[LE_NOTE_FX_MAX + 1];
  for (int32_t i = 0; i <= LE_NOTE_FX_MAX; ++i) ids[i] = LE_NOTE_FX_PITCH;
  CHECK(le_note_fx_new(ids, LE_NOTE_FX_MAX + 1, v, &fx) == LE_ERR_INVALID);
  CHECK(le_note_fx_new(ids, -1, v, &fx) == LE_ERR_INVALID);
  CHECK(le_note_fx_new(ids, 1, NULL, &fx) == LE_ERR_INVALID);
  CHECK(le_note_fx_new(NULL, 1, v, &fx) == LE_ERR_INVALID);
  ids[1] = 99;
  CHECK(le_note_fx_new(ids, 2, v, &fx) == LE_ERR_INVALID && fx == NULL);
  v[1] = NAN;
  CHECK(le_note_fx_new(ids, 1, v, &fx) == LE_ERR_INVALID && fx == NULL);
}

/* A chain that plays its notes through effects: who holds them is the
 * player's, not the keys that come out. */
static void test_rack_note_effects(void) {
  printf("test_rack_note_effects\n");
  float l, r;
  rck_begin();
  const le_inst_chain rack = ins_chain(-1, LE_INST_DEVICE_RACK);
  CHECK(le_rack_add_chain(&g_rck, &rack, NULL) == 0);
  const le_inst_chain c = ins_chain(0, LE_INST_DEVICE_DRIFT);
  rck_add(&c);
  const int32_t chord = LE_NOTE_FX_CHORD, pitch = LE_NOTE_FX_PITCH;
  const float triad[LE_NFX_CHORD_PARAMS] = {4, 7, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
  CHECK(le_rack_set_note_effects(&g_rck, 0, &chord, 1, triad) == LE_OK);
  CHECK(le_rack_set_note_effects(&g_rck, 1, &pitch, 1, (const float[]){0, 60, 12, 0}) == LE_OK);
  CHECK(le_rack_set_note_effects(&g_rck, 2, &chord, 1, triad) == LE_ERR_INVALID);
  rck_play();
  const uint32_t me = 0x3005u;
  le_rack_note_on(&g_rck, me, 60, 100, 0);
  le_rack_render(&g_rck, g_rck_l, g_rck_r, 64);
  CHECK(le_rack_active(&g_rck) == 3);
  CHECK(le_rack_held(&g_rck, me) && !le_rack_held(&g_rck, 60) && !le_rack_held(&g_rck, 64));
  /* a pedal keeps what is let go, until its own origin is released */
  le_rack_sustain(&g_rck, 0x3040u, 1);
  le_rack_note_off(&g_rck, 60); /* a key of the chord is nobody's origin */
  CHECK(le_rack_held(&g_rck, me));
  le_rack_release_matching(&g_rck, 0xff00u, 0x2000u);
  CHECK(le_rack_held(&g_rck, me) && g_rck.sustain_n == 1);
  le_rack_note_off(&g_rck, me);
  CHECK(!le_rack_held(&g_rck, me));
  rck_peaks(&l, &r);
  CHECK(le_rack_active(&g_rck) == 3 && le_rack_oldest(&g_rck, 1) != UINT64_MAX);
  le_rack_release_matching(&g_rck, 0xff00u, 0x3000u);
  CHECK(g_rck.sustain_n == 0);
  le_rack_note_on(&g_rck, me, 60, 100, 0);
  le_rack_release_matching(&g_rck, 0xff00u, 0x3000u);
  CHECK(!le_rack_held(&g_rck, me));
  /* a note its effects drop ends the one its origin holds */
  le_rack_note_on(&g_rck, me, 60, 100, 0);
  le_rack_note_on(&g_rck, me, 20, 100, 0);
  CHECK(le_rack_oldest(&g_rck, 1) != UINT64_MAX);
  for (int32_t i = 0; i < 100 && le_rack_active(&g_rck) > 0; ++i) rck_peaks(&l, &r);
  CHECK(le_rack_active(&g_rck) == 0);
  le_rack_note_on(&g_rck, me, 60, 100, 0);
  le_rack_cut(&g_rck);
  CHECK(!le_rack_held(&g_rck, me));
  rck_end();
}

/* Where a chain's expression rests, from the rack it is in where it does not
 * say, and the player's above it. */
static void test_rack_rests(void) {
  printf("test_rack_rests\n");
  rck_begin();
  le_inst_chain rack = ins_chain(-1, LE_INST_DEVICE_RACK);
  rack.modulation = 0.25f;
  rack.slide = 0.5f;
  CHECK(le_rack_add_chain(&g_rck, &rack, NULL) == 0);
  le_inst_chain c = ins_chain(0, LE_INST_DEVICE_DRIFT);
  c.modulation = c.slide = -1.0f;
  c.pressure = 0.75f;
  rck_add(&c);
  const le_drift* d = (const le_drift*)le_rack_chain_device(&g_rck, 1, LE_INST_DEVICE_DRIFT);
  rck_play();
  CHECK(d->mod == 0.25f && d->pressure == 0.75f && d->slide == 0.5f);
  le_rack_expression(&g_rck, LE_SYNTH_MOD, 0.1f);
  le_rack_expression(&g_rck, LE_SYNTH_PRESSURE, 0.9f);
  CHECK(d->mod == 0.25f && d->pressure == 0.9f);
  le_rack_expression(&g_rck, LE_SYNTH_MOD, 0.6f);
  CHECK(d->mod == 0.6f);
  le_rack_cut(&g_rck);
  CHECK(d->mod == 0.25f && d->pressure == 0.75f && d->slide == 0.5f);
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
  const int32_t up = LE_NOTE_FX_PITCH;
  const float octave[LE_NFX_PITCH_PARAMS] = {12, 0, 127, 0};
  CHECK(le_engine_set_rack_chain_note_effects(e, 0, 2, &up, 1, octave) == LE_ERR_INVALID);
  CHECK(le_engine_set_rack_chain_note_effects(e, LE_MAX_INSTRUMENTS, 0, &up, 1, octave) ==
        LE_ERR_INVALID);
  CHECK(le_engine_set_rack_chain_note_effects(e, 0, 0, &up, 1, octave) == LE_OK);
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
  test_rack_waits_for_a_late_repeat();
  test_rack_silent_effects_stop();
  test_rack_rested_effects_sound_the_same();
  test_rack_glue_lets_an_offset_go();
  test_rack_turned_while_silent();
  test_rack_late_effects_go_on();
  test_rack_effects_follow_the_song();
  test_rack_effects_count_together();
  test_rack_effects_count_through_silence();
  test_rack_chains_line_up();
  test_rack_shares_and_changes();
  test_note_fx_velocity();
  test_note_fx_keys();
  test_note_fx_hold();
  test_note_fx_bounds();
  test_note_fx_refuses();
  test_rack_note_effects();
  test_rack_rests();
  test_engine_rack();
}
