/* SEG-341: the notes of a rack whose chains play on several threads fit the
 * time the audio thread has. Included from test_engine_core.c after
 * test_engine_instrument_budget.h.
 *
 * The chains play on threads that only the test's clock knows: it stands at
 * each one's own time while that one plays, and at the last one's end, or later,
 * once the round is over. */

enum { RKB_THREADS = 3 };

typedef struct rkb {
  bud b;
  uint64_t behind[RKB_THREADS]; /* how late each thread comes; UINT64_MAX: not at all */
  uint64_t taken;               /* what other work takes of the last one to end */
  int32_t rounds;
} rkb;

static rkb* g_rkb;

static void rkb_run(void* ctx, void (*job)(void*, uint32_t), void* arg, uint32_t jobs) {
  (void)ctx;
  rkb* w = g_rkb;
  const uint64_t from = w->b.t;
  uint64_t at[RKB_THREADS], last = from;
  for (int32_t t = 0; t < RKB_THREADS; ++t) {
    at[t] = w->behind[t] == UINT64_MAX || (jobs < 2 && t > 0) ? UINT64_MAX : from + w->behind[t];
  }
  for (uint32_t k = 0; k < jobs; ++k) {
    int32_t next = 0;
    for (int32_t t = 1; t < RKB_THREADS; ++t) next = at[t] < at[next] ? t : next;
    w->b.t = at[next];
    job(arg, k);
    at[next] = w->b.t;
    if (at[next] > last) last = at[next];
  }
  w->b.t = last + (jobs > 1 ? w->taken : 0);
  w->rounds += jobs > 1;
}

/* An engine whose racks' chains play on `threads` threads of the clock. */
static void rkb_begin(rkb* w, int32_t threads, int32_t frames) {
  memset(w, 0, sizeof(*w));
  bud_begin(&w->b, frames);
  w->b.read = 300;
  if (threads > 1) CHECK(le_engine_set_fx_workers(w->b.e, threads - 1, NULL) == LE_OK);
  g_rkb = w;
  le_test_rack_run = rkb_run;
}

static void rkb_end(rkb* w) {
  le_test_rack_run = NULL;
  le_engine_destroy(w->b.e);
}

static int32_t rkb_kept(const rkb* w) {
  int32_t n = 0;
  for (int32_t i = 0; i < w->b.n; ++i) n += bud_kept(&w->b, i);
  return n;
}

/* The next `blocks`: how many kept the audio thread longer than `room` ns a
 * frame, and the longest. */
static int32_t rkb_play(rkb* w, int32_t blocks, int32_t room, float* most) {
  int32_t over = 0;
  for (int32_t i = 0; i < blocks; ++i) {
    const uint64_t from = w->b.t;
    ins_pump(w->b.e, w->b.frames, w->b.frames, NULL);
    const float took = (float)(w->b.t - from) / (float)w->b.frames;
    over += took > (float)room;
    if (most != NULL) *most = fmaxf(*most, took);
  }
  return over;
}

/* A kit of six pads, one voice each. */
static void rkb_kit(rkb* w, float ns) {
  bud_rack(&w->b, 0, 6, 1, 0, ns);
  for (int32_t i = 0; i < 6; ++i) w->b.of[i].ns = ns;
}

/* Each pad once, so that all are known. */
static void rkb_know(rkb* w, int32_t pads) {
  bud_room(&w->b, 1000000);
  for (int32_t i = 0; i < pads; ++i) {
    bud_on(&w->b, 0, 200 + (uint32_t)i, 40 + i);
    bud_run(&w->b, 40);
    CHECK(le_engine_instrument_note_off(w->b.e, 200 + (uint32_t)i) == LE_OK);
  }
  bud_run(&w->b, 4000);
}

/* On three threads more pads play than on one, and no block is longer than the
 * room, whichever pads come and however long the blocks. On one it stays as it
 * was: the sum fits. */
static void test_rack_budget_threads_play_more(void) {
  printf("test_rack_budget_threads_play_more\n");
  for (int32_t frames = 32; frames <= 512; frames *= 4) {
    int32_t kept[2];
    for (int32_t k = 0; k < 2; ++k) {
      rkb w;
      rkb_begin(&w, k == 0 ? 1 : RKB_THREADS, frames);
      rkb_kit(&w, 1000.0f);
      rkb_know(&w, 6);
      bud_room(&w.b, 2700);
      float most = 0.0f;
      int32_t over = 0;
      for (uint32_t i = 0; i < 24; ++i) {
        bud_on(&w.b, 0, 1 + i, 40 + (int32_t)(i * 5 % 6));
        if (i % 4 == 3) over += rkb_play(&w, 40, 2700, &most);
      }
      kept[k] = rkb_kept(&w);
      printf("  %d frames, %d threads: %d pads, longest %.0f\n", frames, k == 0 ? 1 : RKB_THREADS,
             kept[k], (double)most);
      CHECK(over == 0);
      CHECK((w.rounds > 0) == (k == 1));
      if (k == 1) { /* the workers stop: one thread again */
        CHECK(le_engine_set_fx_workers(w.b.e, 0, NULL) == LE_OK);
        bud_run(&w.b, 400);
        for (uint32_t i = 0; i < 12; ++i) {
          bud_on(&w.b, 0, 50 + i, 40 + (int32_t)(i * 5 % 6));
          CHECK(rkb_play(&w, 40, 2700, NULL) == 0);
        }
        CHECK(rkb_kept(&w) == 2);
      }
      rkb_end(&w);
    }
    CHECK(kept[0] == 2 && kept[1] == 6);
  }
}

/* Voices of one chain take turns on one thread: three threads play no more of
 * them. */
static void test_rack_budget_one_chain_gains_nothing(void) {
  printf("test_rack_budget_one_chain_gains_nothing\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  bud_rack(&w.b, 0, 2, 0, 0, 1000.0f); /* each key: a voice at 1000, one at 2000 */
  bud_room(&w.b, 1000000);
  bud_on(&w.b, 0, 90, 60);
  bud_run(&w.b, 40);
  CHECK(le_engine_instrument_note_off(w.b.e, 90) == LE_OK);
  bud_run(&w.b, 4000);
  bud_room(&w.b, 6700);
  int32_t over = 0;
  for (uint32_t i = 0; i < 8; ++i) {
    bud_on(&w.b, 0, 1 + i, 48 + (int32_t)i);
    over += rkb_play(&w, 40, 6700, NULL);
  }
  /* three notes: 6000 on the dearer chain. The sum allows two. */
  CHECK(over == 0 && bud_kept(&w.b, 1) == 3);
  rkb_end(&w);
}

/* The blocks until all six pads of a kit play again, struck every 20 blocks. */
static int32_t rkb_until_six(rkb* w, uint32_t origin) {
  int32_t blocks = 0;
  for (; rkb_kept(w) < 6 && blocks < 4000; blocks += 20) {
    for (int32_t i = 0; i < 6; ++i) bud_on(&w->b, 0, origin + (uint32_t)i, 40 + i);
    bud_run(&w->b, 20);
  }
  return blocks;
}

/* A worker that no longer comes, and one that other work holds up: the notes
 * give way once that has been measured, never to fewer than without workers,
 * and come back within 1.5 s once it is over. */
static void test_rack_budget_late_worker_is_learned(void) {
  printf("test_rack_budget_late_worker_is_learned\n");
  for (int32_t how = 0; how < 3; ++how) {
    rkb w;
    rkb_begin(&w, RKB_THREADS, 32);
    rkb_kit(&w, 1000.0f);
    rkb_know(&w, 6);
    bud_room(&w.b, 3300);
    for (int32_t i = 0; i < 6; ++i) bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
    CHECK(rkb_play(&w, 60, 3300, NULL) == 0 && rkb_kept(&w) == 6);
    if (how == 0) w.behind[1] = w.behind[2] = UINT64_MAX;
    if (how == 1) w.behind[1] = w.behind[2] = 60000;
    if (how == 2) w.taken = 60000;
    /* three blocks tell, and the notes fade over 10 ms at the most */
    const int32_t over = rkb_play(&w, 3 + INS_SR / 100 / 32, 3300, NULL);
    printf("  how %d: %d blocks over\n", how, over);
    CHECK(over > 0);
    for (uint32_t i = 0; i < 12; ++i) {
      bud_on(&w.b, 0, 20 + i, 40 + (int32_t)i % 6);
      CHECK(rkb_play(&w, 20, 3300, NULL) == 0);
      CHECK(rkb_kept(&w) == 3); /* as on one thread */
    }
    w.behind[1] = w.behind[2] = w.taken = 0;
    const int32_t blocks = rkb_until_six(&w, 40);
    printf("  all back after %d blocks\n", blocks);
    CHECK(blocks * 32 < INS_SR * 3 / 2 && rkb_play(&w, 60, 3300, NULL) == 0);
    rkb_end(&w);
  }
}

/* The limiter is not held by what it did itself: with room for one pad on one
 * thread, a few late rounds leave one, which makes no round, and nothing would
 * be measured again. */
static void test_rack_budget_late_is_forgotten_without_rounds(void) {
  printf("test_rack_budget_late_is_forgotten_without_rounds\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  rkb_kit(&w, 2000.0f);
  rkb_know(&w, 6);
  bud_room(&w.b, 2500);
  for (int32_t i = 0; i < 3; ++i) bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
  bud_run(&w.b, 60);
  CHECK(rkb_kept(&w) == 3);
  w.taken = 100000;
  bud_run(&w.b, 20);
  w.taken = 0;
  CHECK(rkb_kept(&w) == 1);
  const int32_t rounds = w.rounds;
  bud_run(&w.b, INS_SR * 3 / 2 / 32);
  CHECK(w.rounds == rounds);
  for (int32_t i = 0; i < 3; ++i) bud_on(&w.b, 0, 10 + (uint32_t)i, 40 + i);
  CHECK(rkb_play(&w, 60, 2500, NULL) == 0 && rkb_kept(&w) == 3);
  rkb_end(&w);
}

/* What the others are late by costs a heavy chord the same as a light one. */
static void test_rack_budget_late_is_no_share(void) {
  printf("test_rack_budget_late_is_no_share\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  rkb_kit(&w, 1000.0f);
  rkb_know(&w, 6);
  bud_room(&w.b, 3000);
  w.taken = 20000; /* of 32000 that two pads save */
  for (int32_t i = 0; i < 2; ++i) bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
  bud_run(&w.b, 60);
  for (int32_t i = 0; i < 6; ++i) bud_on(&w.b, 0, 10 + (uint32_t)i, 40 + i);
  /* 2000 on each, 162 to hand over, 625 late */
  CHECK(rkb_play(&w, 60, 3000, NULL) == 0 && rkb_kept(&w) == 6);
  rkb_end(&w);
}

/* A pad is not lost for a note beside which it has a thread to itself: the one
 * that goes is the one that note would wait for. */
static void test_rack_budget_fades_what_helps(void) {
  printf("test_rack_budget_fades_what_helps\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  bud_rack(&w.b, 0, 3, 1, 0, 400.0f); /* pads at 400, 800 and 1600 */
  rkb_know(&w, 3);
  bud_room(&w.b, 3000);
  for (int32_t i = 0; i < 3; ++i) {
    bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
    bud_run(&w.b, 40);
  }
  CHECK(rkb_kept(&w) == 3);
  bud_on(&w.b, 0, 9, 42); /* the dearest again, from another key */
  CHECK(rkb_play(&w, 60, 3000, NULL) == 0);
  CHECK(bud_held(&w.b, 0, 1) && bud_held(&w.b, 1, 2));
  CHECK(bud_held(&w.b, 2, 9) && bud_kept(&w.b, 2) == 1);
  rkb_end(&w);
}

/* Two pads on each of the three threads, and a room for one: as many go as must,
 * though no single one of them makes the block shorter. */
static void test_rack_budget_fades_where_threads_tie(void) {
  printf("test_rack_budget_fades_where_threads_tie\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  rkb_kit(&w, 1000.0f);
  rkb_know(&w, 6);
  bud_room(&w.b, 2700);
  for (int32_t i = 0; i < 6; ++i) bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
  bud_run(&w.b, 60);
  CHECK(rkb_kept(&w) == 6);
  bud_room(&w.b, 1500);
  bud_run(&w.b, 20);
  CHECK(rkb_play(&w, 20, 1500, NULL) == 0 && rkb_kept(&w) == 3);
  for (uint32_t i = 4; i <= 6; ++i) CHECK(bud_held(&w.b, (int32_t)i - 1, i));
  rkb_end(&w);
}

/* The newest note, 1050 with its effects, has a thread with the effects of a pad
 * that rings out, 500. On the other two are four pads at 600, 500 without their
 * note: only once three of those have ended do the effects move over. No single
 * one of them helps, and still they go, until the block fits. */
static void test_rack_budget_fades_where_none_helps_alone(void) {
  printf("test_rack_budget_fades_where_none_helps_alone\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  w.b.effects = 16000; /* 500 ns a frame */
  rkb_kit(&w, 100.0f);
  w.b.of[0].ns = 550.0f;
  rkb_know(&w, 6);
  const le_rack* r = le_instruments_device(w.b.e, LE_INST_DEVICE_RACK, 0);
  bud_on(&w.b, 0, 1, 45);
  for (uint32_t i = 2; i <= 5; ++i) bud_on(&w.b, 0, i, 39 + (int32_t)i);
  bud_run(&w.b, 20);
  CHECK(le_engine_instrument_note_off(w.b.e, 1) == LE_OK);
  while (le_rack_active(r) + le_rack_fading(r) > 4) bud_run(&w.b, 1);
  bud_on(&w.b, 0, 6, 40);
  bud_run(&w.b, 4);
  CHECK(rkb_kept(&w) == 5);
  const int32_t room = 1580 + LE_RACK_HANDOFF_NS / 32;
  bud_room(&w.b, room);
  bud_run(&w.b, 1);
  CHECK(rkb_kept(&w) == 2 && bud_held(&w.b, 0, 6) && bud_held(&w.b, 4, 5));
  bud_run(&w.b, INS_SR / 100 / 32 + 1);
  CHECK(rkb_play(&w, 20, room, NULL) == 0);
  rkb_end(&w);
}

/* Chains whose notes the audio thread plays itself (an arpeggio), and effects
 * that share it: both count in full beside the longest thread. */
static void test_rack_budget_counts_what_stays_here(void) {
  printf("test_rack_budget_counts_what_stays_here\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  bud_rack(&w.b, 0, 3, 0, 1, 1000.0f); /* 1000, an arpeggio; 2000; 4000 */
  w.b.of[1].ns = w.b.of[2].ns = 1000.0f;
  bud_room(&w.b, 4700);
  int32_t over = 0;
  for (uint32_t i = 0; i < 10; ++i) {
    bud_on(&w.b, 0, 1 + i, 48 + (int32_t)i);
    over += rkb_play(&w, 60, 4700, NULL);
  }
  CHECK(over == 0 && bud_kept(&w.b, 1) >= 2);
  rkb_end(&w);
}

/* What a pad takes as it starts is not what its voice takes, and its effects
 * take nothing once they rest. */
static void test_rack_budget_starts_and_rests(void) {
  printf("test_rack_budget_starts_and_rests\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  CHECK(le_engine_begin_instrument_rack(w.b.e, 0) == LE_OK);
  const int32_t fx = LE_INST_FX_GLUE;
  for (int32_t i = 0; i < 2; ++i) {
    le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
    c.pad_note = 40 + i;
    c.play_note = 60;
    CHECK(le_engine_add_rack_chain(w.b.e, 0, &c, NULL) == i);
    CHECK(le_engine_set_rack_chain_effects(w.b.e, 0, i, &fx, 1, NULL, NULL) == LE_OK);
    le_rack* r = le_instruments_device(w.b.e, LE_INST_DEVICE_RACK, 0);
    w.b.of[w.b.n++] = (bud_voices){le_inst_device_find(LE_INST_DEVICE_DRIFT),
                                   le_rack_chain_device(r, i, LE_INST_DEVICE_DRIFT), 1000.0f};
  }
  CHECK(le_engine_commit_instrument_rack(w.b.e, 0) == LE_OK);
  CHECK(le_engine_set_instrument_device(w.b.e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  bud_room(&w.b, 1000000);
  const le_rack* r = le_instruments_device(w.b.e, LE_INST_DEVICE_RACK, 0);
  for (uint32_t i = 0; i < 8; ++i) {
    bud_on(&w.b, 0, 1, 40);
    w.b.times = 5.0f;
    bud_run(&w.b, 1);
    w.b.times = 1.0f;
    bud_run(&w.b, 3);
  }
  const float one = le_rack_round_ns(r, LE_RACK_LAST, 32);
  CHECK(one > 32e3f && one < 40e3f);
  CHECK(le_rack_round_ns(r, 0, 32) > 0.0f);
  CHECK(le_engine_instrument_note_off(w.b.e, 1) == LE_OK);
  while (le_rack_active(r) + le_rack_fading(r) > 0) bud_run(&w.b, 1);
  bud_run(&w.b, INS_SR * 3 / 20 / 32);
  CHECK(le_rack_round_ns(r, 0, 32) == 0.0f);
  rkb_end(&w);
}

/* Effects that go on are counted once, each on the thread of its chain. */
static void test_rack_budget_counts_effects_once(void) {
  printf("test_rack_budget_counts_effects_once\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  w.b.effects = 16000; /* 500 ns a frame */
  rkb_kit(&w, 1000.0f);
  rkb_know(&w, 6);
  bud_room(&w.b, 3400);
  float most = 0.0f;
  int32_t over = 0;
  for (uint32_t i = 0; i < 12; ++i) {
    bud_on(&w.b, 0, 1 + i, 40 + (int32_t)(i % 6));
    over += rkb_play(&w, 20, 3400, &most);
  }
  printf("  %d pads, longest %.0f\n", rkb_kept(&w), (double)most);
  CHECK(over == 0 && rkb_kept(&w) == 6);
  rkb_end(&w);
}

/* Whether pad 40, the first, was measured. */
static int rkb_known(const rkb* w) {
  le_test_chain c;
  const le_rack* r = le_instruments_device(w->b.e, LE_INST_DEVICE_RACK, 0);
  return le_test_rack_chain(r, 0, 0, &c) && c.voice > 0.0f;
}

/* A new set of the rack, of `pads` pads at `ns`, which play what those of
 * rkb_kit at the same do; the first with an arpeggio if `arp`. What played before
 * is still in `of`, before them. */
static void rkb_set(rkb* w, int32_t pads, int arp, float ns) {
  float v[LE_DRIFT_PARAMS];
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, v, LE_DRIFT_PARAMS) == LE_OK);
  if (ns != 1000.0f) v[LE_DRIFT_VOLUME] = ns / 10000.0f;
  CHECK(le_engine_begin_instrument_rack(w->b.e, 0) == LE_OK);
  for (int32_t i = 0; i < pads; ++i) {
    le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
    c.pad_note = 40 + i;
    c.play_note = 60;
    CHECK(le_engine_add_rack_chain(w->b.e, 0, &c, v) == i);
    if (arp && i == 0) rke_arp(w->b.e, 0, i, 50);
    le_rack* r = le_instruments_device(w->b.e, LE_INST_DEVICE_RACK, 0);
    w->b.of[w->b.n++] = (bud_voices){.dv = le_inst_device_find(LE_INST_DEVICE_DRIFT),
                                     .d = le_rack_chain_device(r, i, LE_INST_DEVICE_DRIFT), .ns = ns};
  }
  CHECK(le_engine_commit_instrument_rack(w->b.e, 0) == LE_OK);
}

/* A kit of which pad 40 plays and is known. */
static void rkb_known_kit(rkb* w) {
  rkb_begin(w, RKB_THREADS, 32);
  rkb_kit(w, 1000.0f);
  rkb_know(w, 6);
  bud_on(&w->b, 0, 1, 40);
  bud_run(&w->b, 1);
  CHECK(rkb_known(w));
}

/* A new set of the same pads, or of some of them, knows what was known of them. */
static void test_rack_budget_same_pads_stay_known(void) {
  printf("test_rack_budget_same_pads_stay_known\n");
  for (int32_t pads = 6; pads > 0; pads -= 5) {
    rkb w;
    rkb_known_kit(&w);
    rkb_set(&w, pads, 0, 1000.0f);
    bud_run(&w.b, 1);
    CHECK(rkb_known(&w));
    rkb_end(&w);
  }
}

/* A pad that plays something else is not known until it was measured, whether it
 * is a knob of it, another kit in its place, or its notes, which the audio thread
 * then plays. The app names the device before it hands over a kit, or not. */
static void test_rack_budget_other_pads_are_measured(void) {
  printf("test_rack_budget_other_pads_are_measured\n");
  for (int32_t how = 0; how < 3; ++how) {
    rkb w;
    rkb_known_kit(&w);
    if (how == 2) rkb_set(&w, 6, 0, 1000.0f); /* not taken yet */
    if (how > 0) CHECK(le_engine_set_instrument_device(w.b.e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
    if (how > 0) bud_run(&w.b, 1);
    rkb_set(&w, 6, how == 0, how == 0 ? 1000.0f : 500.0f);
    bud_run(&w.b, 1);
    CHECK(!rkb_known(&w));
    bud_on(&w.b, 0, 2, 40);
    bud_run(&w.b, 40);
    CHECK(rkb_known(&w));
    rkb_end(&w);
  }
}

/* What a chain plays, `how` of the 17 ways it can differ: its key. */
enum { RKB_WAYS = 17 };
static uint64_t rkb_key(le_engine* e, int32_t how) {
  static float wave[4800];
  const int32_t samples = how >= 8 && how < 13, pads = how >= 13 && how < 15;
  float v[LE_DRIFT_PARAMS], z[LE_SAMPLER_ZONE_SETTINGS] = {0};
  const double pad[LE_PAD_SAMPLE_SETTINGS] = {0.0, 0.0, how == 14 ? 2000.0 : 4000.0};
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, v, LE_DRIFT_PARAMS) == LE_OK);
  if (how == 1) v[LE_DRIFT_VOLUME] = 0.3f;
  z[LE_SMP_ZONE_KEY_MAX] = z[LE_SMP_ZONE_KEY_FADE_MAX] = how == 9 ? 60.0f : 127.0f;
  z[LE_SMP_ZONE_VEL_MIN] = z[LE_SMP_ZONE_VEL_FADE_MIN] = 1.0f;
  z[LE_SMP_ZONE_VEL_MAX] = z[LE_SMP_ZONE_VEL_FADE_MAX] = 127.0f;
  z[LE_SMP_ZONE_TUNE_SCALE] = 100.0f;
  z[LE_SMP_ZONE_VOLUME] = 1.0f;
  z[LE_SMP_ZONE_END] = 2000.0f;
  CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
  const le_inst_chain rack = ins_chain(-1, LE_INST_DEVICE_RACK);
  if (how == 2 || how == 3) CHECK(le_engine_add_rack_chain(e, 0, &rack, NULL) == 0);
  le_inst_chain c = ins_chain(how == 2 || how == 3 ? 0 : -1, samples ? LE_INST_DEVICE_SAMPLER
                              : pads      ? LE_INST_DEVICE_DRUM_SAMPLER
                              : how >= 15 ? LE_INST_DEVICE_WAVETABLE
                                          : LE_INST_DEVICE_DRIFT);
  if (how == 3) v[LE_DRIFT_VOLUME] = 0.3f;
  const int32_t at = le_engine_add_rack_chain(e, 0, &c, c.device == LE_INST_DEVICE_DRIFT ? v : NULL);
  CHECK(at >= 0);
  const int32_t fx = LE_INST_FX_MIXER;
  const float mixer[LE_IFX_MIXER_PARAMS] = {1.0f, how == 5 ? 0.5f : 1.0f, 0.0f};
  if (how == 4 || how == 5) {
    CHECK(le_engine_set_rack_chain_effects(e, 0, at, &fx, 1, mixer, NULL) == LE_OK);
  }
  if (how == 6 || how == 7) rke_arp(e, 0, at, how == 6 ? 50.0f : 60.0f);
  if (samples) {
    const le_sampler_warp warp = {.mode = LE_SAMPLER_WARP_REPITCH, .grid = 1.0,
                                  .point_count = 2, .frames = (double[]){0.0, 4000.0},
                                  .beats = (double[]){0.0, 1.0}};
    const int32_t frames = how == 10 ? 4000 : how == 12 ? 2400 : 4800;
    CHECK(le_engine_begin_instrument_samples(e, 0, at) == LE_OK);
    CHECK(le_engine_add_instrument_sample(e, 0, at, z, NULL, wave, frames, how == 12 ? 2 : 1, INS_SR,
                                          NULL, 0, how == 11 ? &warp : NULL) == LE_OK);
    CHECK(le_engine_commit_instrument_samples(e, 0, at) == LE_OK);
  }
  if (pads) {
    CHECK(le_engine_begin_pad_samples(e, c.device, 0, at) == LE_OK);
    CHECK(le_engine_add_pad_sample(e, c.device, 0, at, pad, NULL, wave, 4800, 1, INS_SR, NULL, 0) == LE_OK);
    CHECK(le_engine_commit_pad_samples(e, c.device, 0, at) == LE_OK);
  }
  if (how == 16) CHECK(le_engine_set_instrument_wavetable(e, 0, at, 0, wave, 1) == LE_OK);
  CHECK(le_engine_commit_instrument_rack(e, 0) == LE_OK);
  ins_pump(e, 32, 32, NULL);
  le_test_chain is;
  CHECK(le_test_rack_chain(le_instruments_device(e, LE_INST_DEVICE_RACK, 0), 0, 0, &is));
  return is.key;
}

/* Everything that a chain plays tells it from the others, and nothing else. */
static void test_rack_budget_key_is_what_it_plays(void) {
  printf("test_rack_budget_key_is_what_it_plays\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  uint64_t key[RKB_WAYS];
  for (int32_t how = 0; how < RKB_WAYS; ++how) {
    key[how] = rkb_key(e, how);
    for (int32_t k = 0; k < how; ++k) {
      if (key[k] == key[how]) printf("  %d is %d\n", how, k);
      CHECK(key[k] != key[how]);
    }
  }
  for (int32_t how = 0; how < RKB_WAYS; ++how) CHECK(rkb_key(e, how) == key[how]);
  le_engine_destroy(e);
}

/* A pad nothing is known of yet may be a long one: it plays beside the others
 * from its first block. */
static void test_rack_budget_first_notes_are_shared(void) {
  printf("test_rack_budget_first_notes_are_shared\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  rkb_kit(&w, 1000.0f);
  bud_room(&w.b, 1000000);
  bud_on(&w.b, 0, 1, 40);
  bud_run(&w.b, 40);
  bud_on(&w.b, 0, 2, 41);
  bud_run(&w.b, 1);
  CHECK(rkb_kept(&w) == 2 && w.rounds == 1);
  bud_run(&w.b, 40); /* and is planned with the hand-over */
  const le_rack* r = le_instruments_device(w.b.e, LE_INST_DEVICE_RACK, 0);
  CHECK(le_rack_round_ns(r, LE_RACK_KEPT, 32) >= 32e3f + LE_RACK_HANDOFF_NS);
  rkb_end(&w);
}

/* What leaves as a knob is turned plays on the other threads too, and counts as
 * what it is: no block is longer than the room, and pads struck meanwhile wait
 * no longer than for a fade. */
static void test_rack_budget_knob_fits_the_room(void) {
  printf("test_rack_budget_knob_fits_the_room\n");
  for (int32_t how = 0; how < 4; ++how) { /* 32 and 128 frames; pads struck or not */
    const int32_t frames = how % 2 == 0 ? 32 : 128;
    rkb w;
    rkb_begin(&w, RKB_THREADS, frames);
    rkb_kit(&w, 1000.0f);
    rkb_know(&w, 6);
    bud_room(&w.b, 2700);
    for (int32_t i = 0; i < 6; ++i) bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
    CHECK(rkb_play(&w, 60, 2700, NULL) == 0 && rkb_kept(&w) == 6);
    rkb_set(&w, 6, 0, 1000.0f);
    for (int32_t i = 0; i < 6 && how < 2; ++i) bud_on(&w.b, 0, 11 + (uint32_t)i, 40 + i);
    const int32_t rounds = w.rounds;
    float most = 0.0f;
    CHECK(rkb_play(&w, 2, 2700, &most) == 0);
    CHECK(w.rounds - rounds == 2);
    CHECK(rkb_play(&w, INS_SR * 15 / 1000 / frames, 2700, &most) == 0);
    printf("  %d frames: longest %.0f\n", frames, (double)most);
    for (uint32_t i = 11; i <= 16 && how < 2; ++i) CHECK(bud_held(&w.b, (int32_t)i - 5, i));
    rkb_end(&w);
  }
  /* one that leaves has a thread to itself, and holds up no pad */
  rkb w;
  rkb_known_kit(&w);
  bud_room(&w.b, 1700);
  rkb_set(&w, 6, 0, 1000.0f);
  bud_run(&w.b, 1);
  bud_on(&w.b, 0, 2, 41);
  CHECK(rkb_play(&w, 1, 1700, NULL) == 0 && bud_held(&w.b, 7, 2));
  rkb_end(&w);
}

static void run_rack_budget_tests(void) {
  test_rack_budget_threads_play_more();
  test_rack_budget_one_chain_gains_nothing();
  test_rack_budget_late_worker_is_learned();
  test_rack_budget_late_is_forgotten_without_rounds();
  test_rack_budget_late_is_no_share();
  test_rack_budget_fades_what_helps();
  test_rack_budget_fades_where_threads_tie();
  test_rack_budget_fades_where_none_helps_alone();
  test_rack_budget_counts_what_stays_here();
  test_rack_budget_starts_and_rests();
  test_rack_budget_counts_effects_once();
  test_rack_budget_same_pads_stay_known();
  test_rack_budget_other_pads_are_measured();
  test_rack_budget_key_is_what_it_plays();
  test_rack_budget_first_notes_are_shared();
  test_rack_budget_knob_fits_the_room();
}
