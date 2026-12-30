/* SEG-330: the sounds of the instruments (samples, effects, what a rack is made
 * of) ask for their memory by the rule of the loops (engine_memory.h), and what
 * stays in memory leaves room for them. Included by test_engine_core.c after
 * test_engine_rack.h (uses the rigs of test_engine_memory.h,
 * test_engine_memory_ask.h and test_engine_take.h). */

#define SND_STEPS 9 /* enough for the largest sound, the newest to spare */

static const int32_t kSndGrain = LE_INST_FX_GRAIN_DELAY; /* 2.2 MB at MEM_RATE */
static const int32_t kSndHybrid = LE_INST_FX_HYBRID;

/* As take_avail, with the strips of the slots in memory beside the loops. */
static int64_t snd_avail(void) {
  size_t held = 0;
  for (int k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    le_fx_slot* s = &g_mem_rig->inst_fx[k];
    held += le_rt_size(s->playing) + le_rt_size(s->leaving) +
            le_rt_size(atomic_load(&s->pending)) +
            le_rt_size(atomic_load(&s->retired));
  }
  return take_avail() - (int64_t)held;
}

static int64_t snd_strip_bytes(int32_t rate) {
  return le_fx_strip_bytes(rate, &kSndGrain, 1, NULL, NULL);
}

static int32_t snd_effects(le_engine* e, int32_t slot) {
  return le_engine_set_instrument_effects(e, slot, &kSndGrain, 1, NULL, NULL);
}

/* How many slots get their effects before one is refused. */
static int snd_fit(le_engine* e) {
  int n = 0;
  while (n < LE_MAX_INSTRUMENTS && snd_effects(e, n) == LE_OK) ++n;
  return n;
}

/* As if the loops had taken all they may: what is free is the sounds' room and
 * a step of the largest loop. */
static void snd_full_of_loops(le_engine* e) {
  mem_fill(e);
  g_mem_budget += le_take_step_bytes(e) + le_test_mem_sounds - le_mem_free(e);
}

typedef enum {
  SND_EFFECTS,       /* of a slot */
  SND_RESPONSE,      /* with an impulse response */
  SND_CHAIN,         /* the instrument of a rack's chain */
  SND_CHAIN_EFFECTS, /* and its effects */
  SND_SAMPLES,
  SND_CASES
} snd_case;

#define SND_WAVE 600000
static const float kSndWave[SND_WAVE];
static const le_inst_fx_sound kSndResponse = {kSndWave, 4000, 2, MEM_RATE};

static int64_t snd_bytes(snd_case what) {
  switch (what) {
    case SND_RESPONSE:
      return le_fx_strip_bytes(MEM_RATE, &kSndHybrid, 1, NULL, &kSndResponse);
    case SND_CHAIN:
      return (int64_t)le_inst_device_find(LE_INST_DEVICE_OPERATOR)->size;
    case SND_SAMPLES:
      return SND_WAVE * (int64_t)sizeof(float);
    default:
      return snd_strip_bytes(MEM_RATE);
  }
}

static int32_t snd_do(le_engine* e, snd_case what) {
  switch (what) {
    case SND_EFFECTS:
      return snd_effects(e, 0);
    case SND_RESPONSE:
      return le_engine_set_instrument_effects(e, 0, &kSndHybrid, 1, NULL,
                                              &kSndResponse);
    case SND_CHAIN: {
      const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_OPERATOR);
      CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
      const int32_t at = le_engine_add_rack_chain(e, 0, &c, NULL);
      return at >= 0 ? LE_OK : at;
    }
    case SND_CHAIN_EFFECTS: {
      const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
      const int64_t was = g_mem_budget;
      g_mem_budget = MEM_PLENTY; /* its instrument is another case */
      CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
      CHECK(le_engine_add_rack_chain(e, 0, &c, NULL) == 0);
      g_mem_budget = was;
      return le_engine_set_rack_chain_effects(e, 0, 0, &kSndGrain, 1, NULL,
                                              NULL);
    }
    default: {
      float zone[LE_SAMPLER_ZONE_SETTINGS] = {0};
      CHECK(le_engine_begin_instrument_samples(e, 0, -1) == LE_OK);
      return le_engine_add_instrument_sample(e, 0, -1, zone, NULL, kSndWave,
                                             SND_WAVE, 1, 48000, NULL, 0, NULL);
    }
  }
}

/* The oldest Undo steps go for a sound, no more of them than it takes. The
 * newest one stays, and the loops play on whole. */
static void test_sounds_give_up_the_oldest_steps(void) {
  printf("test_sounds_give_up_the_oldest_steps\n");
  static float before[2][ASK_LEN], after[ASK_LEN];
  const int64_t step = (int64_t)ASK_LEN * 4;
  for (int what = 0; what < SND_CASES; ++what) {
    for (int k = 0; k < 2; ++k) {
      const int steps = k ? SND_STEPS : 0;
      le_engine* e = ask_rig(steps);
      ask_full(e);
      le_track* t = &e->tracks[1];
      const int32_t newest = steps ? t->undo_stack[steps - 1].seq : 0;
      for (int c = 0; c < 2; ++c) {
        CHECK(le_engine_export_track(e, c, before[c], ASK_LEN) == ASK_LEN);
      }
      const int32_t rc = snd_do(e, (snd_case)what);
      const int64_t went = (int64_t)e->steps_dropped;
      const int64_t bytes = snd_bytes((snd_case)what);
      if (rc != (k ? LE_OK : LE_ERR_CAPACITY)) {
        printf("  case %d with %d steps: %d\n", what, steps, rc);
      }
      CHECK(rc == (k ? LE_OK : LE_ERR_CAPACITY));
      CHECK(k ? went * step >= bytes && (went - 1) * step < bytes : went == 0);
      CHECK(t->undo_count + went == steps);
      CHECK(!k || (t->undo_count > 0 &&
                   t->undo_stack[t->undo_count - 1].seq == newest));
      mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
      for (int c = 0; c < 2; ++c) {
        CHECK(load_i32(&e->tracks[c].a_state) == LE_TRACK_PLAYING);
        CHECK(le_engine_export_track(e, c, after, ASK_LEN) == ASK_LEN);
        CHECK(memcmp(before[c], after, sizeof(after)) == 0);
      }
      mem_rig_close(e);
    }
  }
}

static le_engine* snd_take_rig(double sounds) {
  le_test_mem_sounds = (int64_t)(sounds * (double)snd_strip_bytes(TAKE_RATE));
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  g_mem_rig = e;
  g_mem_budget = MEM_PLENTY;
  le_test_mem_available_hook = snd_avail;
  return e;
}

static void snd_close(le_engine* e) {
  le_test_mem_sounds = 0;
  mem_rig_close(e);
}

/* A take on [ch] that goes on until the memory ends it; returns its length. */
static int32_t snd_take(le_engine* e, int32_t ch) {
  CHECK(le_engine_record(e, ch) == LE_OK);
  take_run(e, 0, TAKE_MOST + TAKE_RATE, ch);
  CHECK(load_i32(&e->tracks[ch].a_state) == LE_TRACK_PLAYING);
  take_run(e, -1, 2 * TAKE_RATE, -1);
  mem_fill(e);
  return load_i32(&e->tracks[ch].lanes[0].a_len);
}

/* A take ends before the room for the sounds. With the memory full of loops
 * alone no other take starts, and the sounds still fit. */
static void test_sounds_have_their_room(void) {
  printf("test_sounds_have_their_room\n");
  int32_t len[2];
  for (int room = 0; room < 2; ++room) {
    le_engine* e = snd_take_rig(room ? 3.5 : 0.0);
    g_mem_budget = (int64_t)60 * TAKE_RATE * 4 + le_test_mem_sounds;
    len[room] = snd_take(e, 0);
    CHECK(le_mem_free(e) >= le_test_mem_sounds);
    snd_full_of_loops(e);
    CHECK(le_engine_record(e, 1) == LE_ERR_CAPACITY);
    CHECK(snd_fit(e) == (room ? 3 : 0));
    CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == len[room]);
    snd_close(e);
  }
  CHECK(len[0] > 10 * TAKE_RATE && len[1] == len[0]);
}

/* The newest step never goes for a sound, so it is no room for one either. It
 * counts as the next overdub's step, and what may take it does so for the
 * sounds' room too. */
static void test_sounds_and_the_newest_step(void) {
  printf("test_sounds_and_the_newest_step\n");
  const int64_t step = (int64_t)ASK_LEN * 4;
  le_engine* e = ask_rig(1);
  ask_full(e);
  g_mem_budget += 1000;
  CHECK(le_mem_ask(e, -1, 1000, step, 0, LE_MEM_LAP) == LE_OK);
  CHECK(le_mem_ask(e, -1, 1000, 0, step, LE_MEM_LAP) == LE_ERR_CAPACITY);
  CHECK(le_mem_ask(e, -1, 1000, step, step, LE_MEM_OVERDUB) == LE_ERR_CAPACITY);
  CHECK(e->tracks[1].undo_count == 1);
  CHECK(le_mem_ask(e, -1, 1000, 0, step, LE_MEM_OVERDUB) == LE_OK);
  CHECK(e->tracks[1].undo_count == 0 && le_mem_free(e) == step + 1000);
  mem_rig_close(e);
}

/* A track keeps the spare lap of its last overdub, and nothing takes that back.
 * So with the memory full of loops an overdub goes without one, and the room for
 * the sounds is still there after it. Undo takes the last overdub away all the
 * same. */
static void test_sounds_and_the_spares_of_overdubs(void) {
  printf("test_sounds_and_the_spares_of_overdubs\n");
  enum { LOOPS = 4, LEN = MEM_LOOP };
  static float before[LEN], after[LEN];
  le_test_mem_sounds = snd_strip_bytes(MEM_RATE) + LEN * 4;
  le_engine* e = mem_rig(MEM_PLENTY, 4 * LEN, 0);
  le_test_mem_available_hook = snd_avail;
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  for (int c = 0; c < LOOPS; ++c) {
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, .1f, LEN, NULL);
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, 0.0f, 4096, NULL);
  }
  CHECK(le_engine_export_track(e, LOOPS - 1, before, LEN) == LEN);
  snd_full_of_loops(e);
  for (int c = 0; c < LOOPS; ++c) {
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, .01f, LEN, NULL);
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, 0.0f, LEN, NULL);
    CHECK(e->tracks[c].undo_count == 1);
  }
  CHECK(snd_fit(e) == 1);
  CHECK(le_engine_export_track(e, LOOPS - 1, after, LEN) == LEN);
  CHECK(memcmp(before, after, sizeof(after)) != 0);
  CHECK(le_engine_undo(e, LOOPS - 1) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(le_engine_export_track(e, LOOPS - 1, after, LEN) == LEN);
  CHECK(memcmp(before, after, sizeof(after)) == 0);
  snd_close(e);
}

/* With the memory full of loops alone, what makes a loop larger is refused as a
 * new one is. A render is soon gone again, and a sound is what the room is for. */
static void test_sounds_room_and_other_requests(void) {
  printf("test_sounds_room_and_other_requests\n");
  for (int what = 0; what < ASK_CASES; ++what) {
    const int fits = what == ASK_HALVE || what == ASK_RENDER ||
                     what == ASK_SAMPLE || what == ASK_DRUM;
    le_engine* e = ask_rig(0);
    const uint32_t job = what == ASK_BOUNCE ? bb_render(e, 1) : 0;
    le_test_mem_sounds = 16 * MEM_MB;
    snd_full_of_loops(e);
    const int32_t rc = ask_do(e, (ask_case)what, job);
    if (rc != (fits ? LE_OK : LE_ERR_CAPACITY)) {
      printf("  case %d: %d\n", what, rc);
    }
    CHECK(rc == (fits ? LE_OK : LE_ERR_CAPACITY));
    snd_close(e);
  }
}

/* A preview of a file and what the stems of a performance are made from are soon
 * gone, so they may use the room. The whole file may not. */
static void test_sounds_and_files(void) {
  printf("test_sounds_and_files\n");
  le_engine* e = ask_rig(0);
  le_test_mem_sounds = 64 * MEM_MB;
  snd_full_of_loops(e);
  le_engine_drain_events(e);
  CHECK(ask_decode(e, 1) == LE_ERR_CAPACITY);
  le_backing_buffer* part = NULL;
  CHECK(le_backing_decode_file(bk_path("ask.wav"), 48000, 0, 30000, &part,
                               NULL) == LE_OK);
  le_backing_buffer_free(part);
  CHECK(le_mem_wait(32 * MEM_MB, 0));
  g_mem_budget += 4 * MEM_MB;
  CHECK(ask_decode(e, 1) == LE_OK);
  snd_close(e);
}

typedef enum { SND_CLEARING, SND_OPENING, SND_DUBBING, SND_BUSY_CASES } snd_busy;

/* What cannot go right now, while a Clear, an Open or an overdub is under way,
 * does not refuse a sound: that comes out of the reserve, half of which stays.
 * The next one makes up for it. */
static void test_sounds_while_no_step_can_go(void) {
  printf("test_sounds_while_no_step_can_go\n");
  for (int busy = 0; busy < SND_BUSY_CASES; ++busy) {
    for (int out = 0; out < 2; ++out) {
      const int more = busy == SND_CLEARING && !out;
      le_engine* e = ask_rig(busy == SND_DUBBING ? 0 : more ? SND_STEPS : 1);
      le_test_mem_available_hook = snd_avail;
      if (busy == SND_DUBBING) {
        CHECK(le_engine_record(e, 1) == LE_OK);
        mem_rig_run(e, .01f, 3 * ASK_LEN / 2, NULL);
        CHECK(!le_mem_make_room(e, -1, 2 * MEM_PLENTY, LE_MEM_LAP));
        mem_rig_run(e, .01f, 1024, NULL);
        CHECK(load_i32(&e->tracks[1].a_layer_in_flight));
      }
      ask_full(e);
      if (busy == SND_CLEARING) {
        CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      } else if (busy == SND_OPENING) {
        const float pcm[256] = {.1f};
        CHECK(le_engine_import_layer(e, 2, 0, 0, pcm, 256) == LE_OK);
      }
      const int64_t strip = snd_strip_bytes(MEM_RATE);
      if (out) g_mem_budget -= LE_MEM_RESERVE_BYTES / 2 - strip / 2;
      const int32_t rc = snd_effects(e, 0);
      if (rc != (out ? LE_ERR_CAPACITY : LE_OK)) {
        printf("  busy %d, out %d: %d\n", busy, out, rc);
      }
      CHECK(rc == (out ? LE_ERR_CAPACITY : LE_OK));
      CHECK(e->steps_dropped == 0);
      if (more) {
        CHECK(le_mem_free(e) < 0);
        mem_rig_run(e, 0.0f, 2048, NULL);
        const int32_t phaser = LE_INST_FX_PHASER;
        CHECK(le_engine_set_instrument_effects(e, 1, &phaser, 1, NULL, NULL) ==
              LE_OK);
        CHECK(e->steps_dropped > 0 && le_mem_free(e) >= 0);
      }
      snd_close(e);
    }
  }
}

/* The effects a slot is through with are given back before others are asked for,
 * and with the next poll in any case. Taking effects off always works. */
static void test_sounds_replaced_effects_go(void) {
  printf("test_sounds_replaced_effects_go\n");
  le_engine* e = ask_rig(0);
  le_test_mem_available_hook = snd_avail;
  ask_full(e);
  g_mem_budget += 2 * snd_strip_bytes(MEM_RATE) + le_take_step_bytes(e);
  for (int k = 0; k < 4; ++k) {
    CHECK(snd_effects(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 8192, NULL); /* the ones before fade out */
  }
  CHECK(atomic_load(&e->inst_fx[0].retired) != NULL);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(atomic_load(&e->inst_fx[0].retired) == NULL);

  const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  CHECK(le_engine_begin_instrument_rack(e, 2) == LE_OK);
  CHECK(le_engine_add_rack_chain(e, 2, &c, NULL) == 0);
  g_mem_budget -= LE_MEM_RESERVE_BYTES;
  CHECK(snd_effects(e, 0) == LE_ERR_CAPACITY);
  CHECK(le_engine_set_instrument_effects(e, 0, NULL, 0, NULL, NULL) == LE_OK);
  CHECK(le_engine_set_rack_chain_effects(e, 2, 0, NULL, 0, NULL, NULL) == LE_OK);
  mem_rig_close(e);
}

/* What is asked for is what is taken: the strip, and for an impulse response
 * the convolver and the shaped sound it is made from. */
static void test_sounds_ask_for_what_they_take(void) {
  printf("test_sounds_ask_for_what_they_take\n");
  static const int32_t rates[] = {44100, 48000, 96000};
  int effects = 0;
  for (int32_t id = 0; id < 256; ++id) {
    for (int r = 0; r < 3 && le_inst_fx_find(id) != NULL; ++r) {
      effects += r == 0;
      le_fx_strip* s = NULL;
      CHECK(le_fx_strip_new(rates[r], &id, 1, NULL, NULL, &s) == LE_OK);
      CHECK((int64_t)le_rt_size(s) ==
            le_fx_strip_bytes(rates[r], &id, 1, NULL, NULL));
      le_fx_strip_free(s);
    }
  }
  CHECK(effects > 30);
  const int32_t none = 255;
  CHECK(le_fx_strip_bytes(48000, &none, 1, NULL, NULL) == 0);
  CHECK(le_fx_strip_bytes(48000, NULL, 1, NULL, NULL) == 0);
#if defined(LE_TEST_HAS_ALLOC_INTERPOSER)
  static const int32_t frames[] = {1, 500, 100000};
  static const float shapes[][4] = {{0, 0, 20, 1}, {1, .1f, .5f, 5}, {1, 0, 20, .2f}};
  float v[LE_IFX_HYBRID_PARAMS];
  for (int32_t p = 0; p < LE_IFX_HYBRID_PARAMS; ++p) {
    v[p] = le_inst_fx_find(kSndHybrid)->def(p);
  }
  for (int k = 0; k < 3 * 3 * 3 * 3; ++k) {
    const int32_t rate = rates[k % 3], ch = 1 << k / 3 % 3;
    const le_inst_fx_sound ir = {kSndWave, frames[k / 9 % 3], ch, 48000};
    memcpy(&v[LE_IFX_HYBRID_IR_SHAPED], shapes[k / 27], sizeof(shapes[0]));
    le_fx_strip* s = NULL;
    atomic_store(&g_test_alloc_count, 0);
    atomic_store(&g_test_alloc_largest, 0);
    tl_count_allocations = 1;
    CHECK(le_fx_strip_new(rate, &kSndHybrid, 1, v, &ir, &s) == LE_OK);
    tl_count_allocations = 0;
    CHECK(atomic_load(&g_test_alloc_count) == 1);
    const size_t shaped = atomic_load(&g_test_alloc_largest);
    le_fx_convolver* c =
        le_fx_convolver_new(kSndWave, (int32_t)(shaped / sizeof(float)) / ch, ch);
    CHECK((int64_t)(le_rt_size(s) + le_rt_size(c) + shaped) ==
          le_fx_strip_bytes(rate, &kSndHybrid, 1, v, &ir));
    le_rt_free(c);
    le_fx_strip_free(s);
  }
#endif
}

/* Sounds come and steps go while the callback allocates nothing. */
static void test_sounds_callback_allocates_nothing(void) {
  printf("test_sounds_callback_allocates_nothing\n");
#if defined(LE_TEST_HAS_ALLOC_INTERPOSER)
  le_engine* e = ask_rig(14); /* for the effects playing and the next */
  le_test_mem_available_hook = snd_avail;
  ask_full(e);
  float in[256] = {0}, out[512];
  int asked = 0, loaded = 0;
  atomic_store(&g_test_alloc_count, 0);
  for (int k = 0; k < 4 * ASK_LEN / 256; ++k) {
    if (k % 100 == 0) {
      ++asked;
      loaded += snd_effects(e, 0) == LE_OK;
    }
    tl_count_allocations = 1;
    le_engine_process(e, out, in, 256);
    tl_count_allocations = 0;
    le_engine_drain_events(e);
  }
  CHECK(loaded == asked && e->steps_dropped > 0);
  CHECK(atomic_load(&g_test_alloc_count) == 0);
  mem_rig_close(e);
#endif
}

static void run_memory_sound_tests(void) {
  test_sounds_ask_for_what_they_take();
  test_sounds_give_up_the_oldest_steps();
  test_sounds_have_their_room();
  test_sounds_and_the_newest_step();
  test_sounds_and_the_spares_of_overdubs();
  test_sounds_room_and_other_requests();
  test_sounds_and_files();
  test_sounds_while_no_step_can_go();
  test_sounds_replaced_effects_go();
  test_sounds_callback_allocates_nothing();
}
