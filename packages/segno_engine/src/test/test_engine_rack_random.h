/* SEG-341: kits whose pads cost different amounts, played at random on three
 * threads (test_engine_rack_budget.h). Included from test_engine_core.c after it.
 *
 * Nothing here expects a certain note to play. After every block it checks what
 * must hold whatever was played:
 *  - the planned block fits the room, unless one note is left;
 *  - so does the real one, on the test's clock, but for RKR_LEARN frames and
 *    three blocks after something the limiter cannot know yet, and while a fade
 *    runs beside a note that has waited LE_BUDGET_WAIT_MS;
 *  - no held note fades while all that is held and struck fits;
 *  - what is known of a pad is what that pad costs, and it stays known wherever
 *    the pad moves and whatever happens to the others. */

enum {
  /* What the pads play does not matter, as the test's clock says what it costs.
   * This one is the cheapest to render: a Drift takes ten times as long where
   * the C library works out fmaf without the processor's own (SEG-341). */
  RKR_DEVICE = LE_INST_DEVICE_WAVETABLE,
  RKR_SCENES = 40,
  RKR_STEPS = 120,
  RKR_PADS = 8,
  RKR_KEYS = 40, /* the keys that pads answer, from this one */
  /* the fades of the notes that give way, 10 ms at the most, and the 5 ms of a
   * set that leaves */
  RKR_LEARN = INS_SR * 15 / 1000,
};

/* A pad: what it costs follows from what it plays. */
typedef struct rkr_pad {
  int32_t kind, key;
  const void* d;
} rkr_pad;

typedef struct rkr {
  rkb w;
  uint32_t seed, dice;
  float cost[64]; /* of each kind, ns a frame */
  int known[64];  /* whether it was after the last block */
  float start;    /* of a voice as it starts, ns */
  rkr_pad pad[RKR_PADS];
  int32_t pads, kinds;
  uint32_t held[RKR_PADS]; /* the origin that holds each pad; 0: none */
  int32_t began[RKR_PADS]; /* whether its note has started */
  int32_t struck[RKR_PADS]; /* the block before which it was struck */
  int32_t kept[RKR_PADS];  /* the voices it had after the last block */
  int32_t waits[RKR_PADS]; /* the strikes that may not have started */
  uint32_t origin;
  int32_t unmeasured; /* whether the last block had a pad that was not known, or a start */
  float late; /* what the limiter took the workers to be late by in this block, ns */
  int32_t room, block, grace; /* frames in which a block may be over */
  int32_t checked; /* the blocks held to the room */
  int32_t over, planned, lost, wrong, forgot;
} rkr;

static uint32_t rkr_roll(rkr* s, uint32_t n) {
  s->dice ^= s->dice << 13;
  s->dice ^= s->dice >> 17;
  s->dice ^= s->dice << 5;
  return (s->dice >> 8) % n;
}

static le_rack* rkr_rack(const rkr* s) {
  return le_instruments_device(s->w.b.e, LE_INST_DEVICE_RACK, 0);
}

static void rkr_new_pad(rkr* s, rkr_pad* p) {
  static const float costs[] = {150.0f, 400.0f, 1000.0f, 2500.0f};
  p->kind = s->kinds++ % 64;
  s->known[p->kind] = 0;
  s->cost[p->kind] = costs[rkr_roll(s, 4)] * (0.8f + 0.1f * (float)rkr_roll(s, 5));
  for (int taken = 1; taken;) {
    p->key = RKR_KEYS + (int32_t)rkr_roll(s, 2 * RKR_PADS);
    taken = 0;
    for (int32_t i = 0; i < s->pads; ++i) taken |= &s->pad[i] != p && s->pad[i].key == p->key;
  }
}

/* Hands the engine the pads as they are now. */
static void rkr_commit(rkr* s) {
  bud* b = &s->w.b;
  float v[LE_WT_PARAMS];
  CHECK(le_inst_device_defaults(RKR_DEVICE, v, LE_WT_PARAMS) == LE_OK);
  CHECK(le_engine_begin_instrument_rack(b->e, 0) == LE_OK);
  for (int32_t i = 0; i < s->pads; ++i) {
    rkr_pad* p = &s->pad[i];
    le_inst_chain c = ins_chain(-1, RKR_DEVICE);
    c.pad_note = p->key;
    c.play_note = 60;
    v[LE_WT_VOLUME] = 0.2f + 0.01f * (float)p->kind;
    CHECK(le_engine_add_rack_chain(b->e, 0, &c, v) == i);
    p->d = le_rack_chain_device(rkr_rack(s), i, RKR_DEVICE);
    /* the clock forgets what had its memory before, and the oldest */
    for (int32_t k = 0; k < b->n;) {
      if (b->of[k].d == p->d || b->n == 64) {
        memmove(&b->of[k], &b->of[k + 1], sizeof(b->of[0]) * (size_t)(--b->n - k));
      } else {
        ++k;
      }
    }
    b->of[b->n++] = (bud_voices){.dv = le_inst_device_find(RKR_DEVICE),
                                 .d = p->d, .ns = s->cost[p->kind], .start = s->start};
    s->held[i] = s->kept[i] = s->waits[i] = 0;
  }
  CHECK(le_engine_commit_instrument_rack(b->e, 0) == LE_OK);
}

static void rkr_strike(rkr* s, int32_t i) {
  s->held[i] = ++s->origin;
  s->began[i] = 0;
  s->struck[i] = s->block;
  s->waits[i]++;
  bud_on(&s->w.b, 0, s->origin, s->pad[i].key);
}

/* Whether the note that holds pad `i` sounds: its key is down for the device also
 * once its voice has faded. */
static int rkr_plays(const rkr* s, int32_t i) {
  const le_inst_device* dv = le_inst_device_find(RKR_DEVICE);
  return dv->held(s->pad[i].d, ins_origin(s->held[i])) && dv->voices_kept(s->pad[i].d) > 0;
}

/* How long a block keeps the audio thread for `jobs`, ns a frame each. */
static float rkr_plan(const rkr* s, float* job, int32_t jobs) {
  float ends[RKB_THREADS] = {0.0f}, sum = 0.0f, last = 0.0f;
  const float frames = (float)s->w.b.frames;
  for (int32_t k = 0; k < jobs; ++k) {
    int32_t most = k, next = 0;
    for (int32_t j = k; j < jobs; ++j) most = job[j] > job[most] ? j : most;
    const float ns = job[most];
    job[most] = job[k];
    for (int32_t t = 1; t < RKB_THREADS; ++t) next = ends[t] < ends[next] ? t : next;
    ends[next] += ns;
    last = fmaxf(last, ends[next]);
    sum += ns;
  }
  const float rounds = ceilf(frames / 256.0f);
  return fminf(sum, last + rounds * (LE_RACK_HANDOFF_NS + s->late) / frames);
}

/* One block, and what must hold after it. */
static void rkr_block(rkr* s) {
  bud* b = &s->w.b;
  float known[RKR_PADS], job[3 * RKR_PADS];
  le_test_chain c;
  const le_rack* r = rkr_rack(s);
  s->late = r->late;
  const uint64_t from = b->t;
  ins_pump(b->e, b->frames, b->frames, NULL);
  s->block++;
  const float took = (float)(b->t - from) / (float)b->frames;

  /* what the limiter plans with, and whether it knows all of it */
  const int late_now = s->w.taken > 0 || s->w.behind[1] > 0 || s->w.behind[2] > 0;
  const float reads = 10.0f * (float)b->read * ceilf((float)b->frames / 256.0f) / (float)b->frames;
  const le_budget_load* l = &b->e->inst_budget->load[0];
  int32_t jobs = 0, kept = 0, voices = 0, unknown = 0, leaves = 0, dear = 0;
  for (int32_t set = 0; le_test_rack_chain(r, set, 0, &c); ++set) {
    leaves |= set > 0;
    for (int32_t i = 0; le_test_rack_chain(r, set, i, &c); ++i) {
      unknown |= c.voice == 0.0f && c.kept + c.fading > 0;
      voices += c.kept + c.fading;
      if (set > 0) continue;
      known[i] = c.voice;
      kept += c.kept;
      if (c.awake || c.kept > 0) job[jobs++] = c.voice * (float)c.kept + c.effects;
    }
  }
  const float start = l->start.ns / (float)b->frames;
  le_test_chain one;
  for (int32_t set = 0; le_test_rack_chain(r, set, 0, &one); ++set) {
    for (int32_t i = 0; le_test_rack_chain(r, set, i, &one); ++i) {
      float alone[RKR_PADS + 1] = {one.effects + one.voice};
      int32_t n = 1;
      if (one.kept + one.fading == 0) continue;
      for (int32_t k = 0; le_test_rack_chain(r, 0, k, &c); ++k) {
        if (c.awake && (set > 0 || k != i)) alone[n++] = c.effects;
      }
      dear |= rkr_plan(s, alone, n) + start + reads > (float)s->room;
    }
  }
  /* three measurements, or a start that is not 0 and is taken for it */
  const int starts = l->start.n < 3 || (s->start > 0.0f && l->start.ns <= 0.0f);
  const int cold = unknown || (l->started > 0 && starts) || s->unmeasured;
  s->unmeasured = unknown || starts;
  /* a note that does not fit even alone may play over the room, beside others */
  const int checked = voices > 1 && !dear;
  s->grace = cold ? RKR_LEARN + 3 * b->frames : s->grace - b->frames;
  if (dear && s->grace < RKR_LEARN) s->grace = RKR_LEARN; /* what it lets fade */
  for (int32_t i = 0; i < s->pads; ++i) {
    if (s->held[i] == 0 || s->began[i] || !rkr_plays(s, i)) continue;
    const int32_t waited = (s->block - s->struck[i]) * b->frames;
    if (waited >= INS_SR * LE_BUDGET_WAIT_MS / 1000 && s->grace < RKR_LEARN) s->grace = RKR_LEARN;
  }
  if (checked && s->grace <= 0 && rkr_plan(s, job, jobs) > (float)s->room * 1.001f) {
    s->planned++;
  }
  s->checked += checked && s->grace <= 0 && !late_now;
  /* workers that are late all the time are tried again now and then */
  if (checked && s->grace <= 0 && !late_now && took > (float)s->room + reads) {
    if (s->over++ == 0) printf("  scene %u, block %d: %.0f of %d\n", s->seed, s->block,
                               (double)took, s->room);
  }

  /* what is known of a pad is what it costs, and stays known */
  for (int32_t i = 0; i < s->pads; ++i) {
    const float costs = s->cost[s->pad[i].kind];
    s->forgot += s->known[s->pad[i].kind] && known[i] <= 0.0f;
    s->known[s->pad[i].kind] = known[i] > 0.0f;
    s->wrong += known[i] > 0.0f && (known[i] > costs * 1.2f + 60.0f || known[i] < costs * 0.6f);
  }

  /* whether all that plays and was struck would fit */
  jobs = 0;
  int lost = 0;
  int32_t struck = 0;
  for (int32_t i = 0; i < s->pads; ++i) {
    const int32_t voices = s->kept[i] + s->waits[i];
    const int there = le_test_rack_chain(r, 0, i, &c);
    if (voices > 0 || (there && c.awake)) {
      unknown |= known[i] == 0.0f && voices > 0;
      job[jobs++] = (float)voices * (s->cost[s->pad[i].kind] + reads) +
                    (float)b->effects / (float)b->frames;
      struck += s->waits[i];
    }
    s->kept[i] = there ? c.kept : 0;
    if (b->e->inst_budget->count == 0) s->waits[i] = 0;
    if (s->held[i] == 0) continue;
    const int plays = rkr_plays(s, i);
    lost |= s->began[i] && !plays;
    if (s->began[i] && !plays) s->held[i] = 0;
    s->began[i] |= plays;
  }
  const float all = rkr_plan(s, job, jobs) + reads +
                    (float)(2 + struck) * s->start / (float)b->frames;
  if (lost && !unknown && !cold && !leaves && !dear && all < (float)s->room) s->lost++;
}

static void rkr_blocks(rkr* s, int32_t n) {
  while (n-- > 0) rkr_block(s);
}

static void rkr_kit(rkr* s) {
  s->pads = 3 + (int32_t)rkr_roll(s, RKR_PADS - 2);
  for (int32_t i = 0; i < s->pads; ++i) rkr_new_pad(s, &s->pad[i]);
}

/* A knob of the kit, of one pad or of none, without a note in the same block. */
static void rkr_knob(rkr* s) {
  if (rkr_roll(s, 2) == 0) {
    rkr_pad* p = &s->pad[rkr_roll(s, (uint32_t)s->pads)];
    const int32_t key = p->key;
    rkr_new_pad(s, p);
    p->key = key;
  }
  rkr_commit(s);
}

/* A pad added, taken away, or moved to another place. */
static void rkr_change(rkr* s) {
  const int32_t at = (int32_t)rkr_roll(s, (uint32_t)s->pads);
  const rkr_pad was = s->pad[at];
  const uint32_t how = rkr_roll(s, 3);
  if (how == 0 && s->pads < RKR_PADS) {
    memmove(&s->pad[at + 1], &s->pad[at], sizeof(was) * (size_t)(s->pads++ - at));
    rkr_new_pad(s, &s->pad[at]);
  } else if (how == 1 && s->pads > 2) {
    memmove(&s->pad[at], &s->pad[at + 1], sizeof(was) * (size_t)(--s->pads - at));
  } else {
    const int32_t to = (int32_t)rkr_roll(s, (uint32_t)s->pads);
    s->pad[at] = s->pad[to];
    s->pad[to] = was;
  }
  rkr_commit(s);
}

/* Another kit, its files read for a while as the one before plays on; the
 * device named first, as for a slot that played something else, or not. */
static void rkr_other_kit(rkr* s) {
  const int named = (int)rkr_roll(s, 2);
  /* a knob of the one before that the audio thread has not taken yet */
  if (rkr_roll(s, 2) == 0) rkr_commit(s);
  if (named) {
    CHECK(le_engine_set_instrument_device(s->w.b.e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
    memset(s->held, 0, sizeof(s->held));
  }
  for (uint32_t n = rkr_roll(s, 4); n > 0; --n) {
    rkr_strike(s, (int32_t)rkr_roll(s, (uint32_t)s->pads));
    rkr_blocks(s, 1 + (int32_t)rkr_roll(s, 20));
  }
  rkr_kit(s);
  rkr_commit(s);
}

static void rkr_late(rkr* s) {
  const uint32_t how = rkr_roll(s, 4);
  rkb* w = &s->w;
  w->behind[1] = w->behind[2] = w->taken = 0;
  if (how == 1) w->behind[1] = w->behind[2] = UINT64_MAX;
  if (how == 2) w->behind[1 + rkr_roll(s, 2)] = 20000 + rkr_roll(s, 40000);
  if (how == 3) w->taken = 20000 + rkr_roll(s, 40000);
  s->grace = RKR_LEARN + 3 * w->b.frames;
}

static void rkr_scene(rkr* s, uint32_t seed) {
  static const int32_t sizes[] = {32, 64, 128, 256};
  memset(s, 0, sizeof(*s));
  s->seed = seed;
  s->dice = seed * 2654435761u + 1u;
  rkb_begin(&s->w, RKB_THREADS, sizes[seed % 4]);
  s->w.b.read = 100;
  s->w.b.ends = 1;
  s->start = (float)(rkr_roll(s, 3) * 10000);
  s->w.b.effects = rkr_roll(s, 3) == 0 ? 4000 : 0;
  s->room = 1500 + 500 * (int32_t)rkr_roll(s, 8);
  rkr_kit(s);
  CHECK(le_engine_set_instrument_device(s->w.b.e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  rkr_commit(s);
  s->grace = RKR_LEARN;
  bud_room(&s->w.b, s->room);
  const int late = rkr_roll(s, 3) == 0;
  for (int32_t step = 0; step < RKR_STEPS; ++step) {
    const uint32_t what = rkr_roll(s, 40);
    const int32_t i = (int32_t)rkr_roll(s, (uint32_t)s->pads);
    if (what < 22) {
      for (uint32_t n = 1 + rkr_roll(s, 3) * rkr_roll(s, 2); n > 0; --n) {
        rkr_strike(s, (i + (int32_t)n) % s->pads);
      }
    } else if (what < 30 && s->held[i] != 0) {
      CHECK(le_engine_instrument_note_off(s->w.b.e, s->held[i]) == LE_OK);
      s->held[i] = 0;
    } else if (what == 30 || what == 31) {
      rkr_knob(s);
    } else if (what == 32) {
      rkr_change(s);
    } else if (what == 33) {
      rkr_other_kit(s);
    } else if (what == 34 && late) {
      rkr_late(s);
    }
    rkr_blocks(s, 1 + (int32_t)rkr_roll(s, rkr_roll(s, 4) == 0 ? 60 : 12));
  }
  rkb_end(&s->w);
}

static void test_rack_random(void) {
  printf("test_rack_random\n");
  static rkr s;
  int32_t checked = 0, sum[5] = {0}, shown[5] = {0};
  static const char* const what[5] = {"over the room", "planned over the room", "faded for nothing",
                                      "known wrongly", "forgotten"};
  for (uint32_t seed = 1; seed <= RKR_SCENES; ++seed) {
    rkr_scene(&s, seed);
    checked += s.checked;
    const int32_t n[5] = {s.over, s.planned, s.lost, s.wrong, s.forgot};
    for (int32_t k = 0; k < 5; ++k) {
      sum[k] += n[k];
      if (n[k] > 0 && shown[k]++ < 3) printf("  scene %u: %s, %d times\n", seed, what[k], n[k]);
    }
  }
  printf("  %d blocks held to the room\n", checked);
  CHECK(checked > 100 * RKR_SCENES);
  for (int32_t k = 0; k < 5; ++k) {
    if (sum[k] > 0) printf("  %s: %d times in %d scenes\n", what[k], sum[k], shown[k]);
    CHECK(sum[k] == 0);
  }
}
