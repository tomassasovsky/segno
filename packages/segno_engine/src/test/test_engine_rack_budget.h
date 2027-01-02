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
    w->b.inside = 1;
    job(arg, k);
    w->b.inside = 0;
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

/* A worker that no longer comes, and one that other work holds up: the notes
 * give way once that has been measured, and come back once it is over. */
static void test_rack_budget_late_worker_is_learned(void) {
  printf("test_rack_budget_late_worker_is_learned\n");
  for (int32_t how = 0; how < 3; ++how) {
    rkb w;
    rkb_begin(&w, RKB_THREADS, 32);
    rkb_kit(&w, 1000.0f);
    rkb_know(&w, 6);
    bud_room(&w.b, 2700);
    for (int32_t i = 0; i < 6; ++i) bud_on(&w.b, 0, 1 + (uint32_t)i, 40 + i);
    CHECK(rkb_play(&w, 60, 2700, NULL) == 0 && rkb_kept(&w) == 6);
    if (how == 0) w.behind[1] = w.behind[2] = UINT64_MAX;
    if (how == 1) w.behind[2] = 20000;
    if (how == 2) w.taken = 20000;
    /* three blocks tell, and the notes fade over 10 ms at the most */
    const int32_t learns = 3 + INS_SR / 100 / 32;
    const int32_t over = rkb_play(&w, learns, 2700, NULL);
    printf("  how %d: %d blocks over\n", how, over);
    CHECK(how == 1 || over > 0);
    CHECK(rkb_kept(&w) >= 1 && (how == 1 || rkb_kept(&w) < 6));
    if (how == 0) { /* one pad alone says nothing of the others' threads */
      for (uint32_t i = 1; i <= 6; ++i) CHECK(le_engine_instrument_note_off(w.b.e, i) == LE_OK);
      bud_on(&w.b, 0, 19, 40);
      bud_run(&w.b, 60);
    }
    for (uint32_t i = 0; i < 12; ++i) {
      bud_on(&w.b, 0, 20 + i, 40 + (int32_t)i % 6);
      /* five pads hide how late the third thread is, six do not: each strike
       * tells it anew */
      CHECK(rkb_play(&w, 20, 2700, NULL) <= (how == 1 ? 4 : 0));
    }
    w.behind[1] = w.behind[2] = w.taken = 0;
    bud_run(&w.b, 40);
    for (int32_t i = 0; i < 6; ++i) bud_on(&w.b, 0, 40 + (uint32_t)i, 40 + i);
    CHECK(rkb_play(&w, 60, 2700, NULL) == 0 && rkb_kept(&w) == 6);
    rkb_end(&w);
  }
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
  const float one = le_rack_round_ns(r, LE_RACK_LAST, 1, 1e6f, 32);
  CHECK(one > 32e3f && one < 40e3f);
  CHECK(le_rack_round_ns(r, 0, 0, 0.0f, 32) > 0.0f);
  CHECK(le_engine_instrument_note_off(w.b.e, 1) == LE_OK);
  while (le_rack_active(r) + le_rack_fading(r) > 0) bud_run(&w.b, 1);
  bud_run(&w.b, INS_SR * 3 / 20 / 32);
  CHECK(le_rack_round_ns(r, 0, 0, 0.0f, 32) == 0.0f);
  rkb_end(&w);
}

/* Effects that go on are counted once, each on the thread of its chain. */
static void test_rack_budget_counts_effects_once(void) {
  printf("test_rack_budget_counts_effects_once\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  w.b.effects = 8000; /* 500 ns a frame beside a voice, else 250 */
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

/* Whether pad 40's voice is known: else it counts as what it is asked with. */
static int rkb_known(const rkb* w) {
  const le_rack* r = le_instruments_device(w->b.e, LE_INST_DEVICE_RACK, 0);
  return le_rack_round_ns(r, LE_RACK_LAST, 1, 1e6f, 32) < 32e6f;
}

/* A knob of the rack makes a new set of it, and what is known stays: no note
 * that plays fades for it. Another sound is measured anew. */
static void test_rack_budget_knob_keeps_what_is_known(void) {
  printf("test_rack_budget_knob_keeps_what_is_known\n");
  rkb w;
  rkb_begin(&w, RKB_THREADS, 32);
  rkb_kit(&w, 1000.0f);
  rkb_know(&w, 6);
  bud_on(&w.b, 0, 1, 40);
  bud_run(&w.b, 1);
  CHECK(rkb_known(&w));
  CHECK(le_engine_begin_instrument_rack(w.b.e, 0) == LE_OK);
  for (int32_t i = 0; i < 6; ++i) {
    le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
    c.pad_note = 40 + i;
    c.play_note = 60;
    CHECK(le_engine_add_rack_chain(w.b.e, 0, &c, NULL) == i);
  }
  CHECK(le_engine_commit_instrument_rack(w.b.e, 0) == LE_OK);
  w.b.n = 0;
  bud_run(&w.b, 1);
  CHECK(rkb_known(&w));
  CHECK(le_engine_set_instrument_device(w.b.e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  bud_run(&w.b, 1);
  CHECK(!rkb_known(&w));
  rkb_end(&w);
}

static void run_rack_budget_tests(void) {
  test_rack_budget_threads_play_more();
  test_rack_budget_one_chain_gains_nothing();
  test_rack_budget_late_worker_is_learned();
  test_rack_budget_counts_what_stays_here();
  test_rack_budget_starts_and_rests();
  test_rack_budget_counts_effects_once();
  test_rack_budget_knob_keeps_what_is_known();
}
