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

/* A smaller sound: less than a step. */
static int32_t snd_small(le_engine* e, int32_t slot) {
  const int32_t phaser = LE_INST_FX_PHASER;
  return le_engine_set_instrument_effects(e, slot, &phaser, 1, NULL, NULL);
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

/* The app asks for a whole sound before it copies any of it (SEG-345): the
 * answer is the one the sound gets then, and the question takes no step. */
static void test_sounds_are_asked_for_whole(void) {
  printf("test_sounds_are_asked_for_whole\n");
  CHECK(le_engine_instrument_sound_fits(NULL, 1) == 0);
  CHECK(le_engine_instrument_effects_bytes(NULL, &kSndGrain, 1, NULL, NULL) == 0);
  for (int k = 0; k < 2; ++k) {
    le_engine* e = ask_rig(k ? SND_STEPS : 0);
    ask_full(e);
    const int64_t bytes = le_engine_instrument_effects_bytes(e, &kSndHybrid, 1, NULL, &kSndResponse);
    CHECK(bytes == snd_bytes(SND_RESPONSE));
    CHECK(le_engine_instrument_effects_bytes(e, NULL, 0, NULL, NULL) == 0);
    CHECK(le_engine_instrument_sound_fits(e, MEM_PLENTY) == 0);
    CHECK(le_engine_instrument_sound_fits(e, bytes) == k);
    CHECK(e->steps_dropped == 0);
    CHECK(snd_do(e, SND_RESPONSE) == (k ? LE_OK : LE_ERR_CAPACITY));
    CHECK((e->steps_dropped > 0) == k);
    mem_rig_close(e);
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

/* A session that opens has the memory of the sound that an instrument has let
 * go (SEG-300). */
static void test_session_room_without_replaced_sounds(void) {
  printf("test_session_room_without_replaced_sounds\n");
  le_engine* e = snd_take_rig(0);
  float in[256] = {0}, out[512];
  /* A slot without effects holds a few bytes of its own. */
  CHECK(le_engine_set_instrument_effects(e, 0, NULL, 0, NULL, NULL) == LE_OK);
  for (int i = 0; i < 64; ++i) le_engine_process(e, out, in, 256);
  const int64_t room = le_engine_session_room(e, 0);
  CHECK(snd_effects(e, 0) == LE_OK);
  for (int i = 0; i < 64; ++i) le_engine_process(e, out, in, 256);
  CHECK(le_engine_session_room(e, 0) <= room - snd_strip_bytes(TAKE_RATE) / 2);
  CHECK(le_engine_set_instrument_effects(e, 0, NULL, 0, NULL, NULL) == LE_OK);
  for (int i = 0; i < 64; ++i) le_engine_process(e, out, in, 256);
  CHECK(le_engine_session_room(e, 0) == room);
  snd_close(e);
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
  CHECK(le_engine_set_track_volume(e, 0, .5f) == LE_OK);
  CHECK(!le_mem_ask_sound(e, 2000, 1000)); /* nor while a command waits */
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(le_mem_ask(e, -1, 1000, step, step, LE_MEM_OVERDUB) == LE_ERR_CAPACITY);
  CHECK(e->tracks[1].undo_count == 1);
  CHECK(le_mem_ask(e, -1, 1000, 0, step, LE_MEM_OVERDUB) == LE_OK);
  CHECK(e->tracks[1].undo_count == 0 && le_mem_free(e) == step + 1000);
  mem_rig_close(e);
}

/* So a take ends before the sounds' room although a longer one was cleared last,
 * and Undo still brings that one back. An edit that has too little without it
 * takes it, rather than leave it in the sounds' room. */
static void test_sounds_and_a_cleared_take(void) {
  printf("test_sounds_and_a_cleared_take\n");
  le_engine* e = snd_take_rig(7.5);
  const int64_t strip = snd_strip_bytes(TAKE_RATE);
  for (int c = 0; c < 2; ++c) { /* a short loop that plays on, and that take */
    CHECK(le_engine_record(e, c) == LE_OK);
    take_run(e, 0, c ? (int)(7.9 * (double)strip / 4) : TAKE_RATE, -1);
    CHECK(le_engine_record(e, c) == LE_OK);
    take_run(e, -1, 2 * TAKE_RATE, -1);
  }
  CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
  take_run(e, -1, 2 * TAKE_RATE, -1);
  mem_fill(e);
  g_mem_budget += le_test_mem_sounds + 26 * strip / 5 - le_mem_free(e);
  const int32_t len = snd_take(e, 2);
  /* what is kept ready for an overdub, 64 MB at most, is not left out */
  g_mem_budget += (int64_t)e->spares[2][0].standby_cap * 4;
  CHECK(snd_fit(e) == 7);
  CHECK(e->tracks[1].undo_count == 1);

  uint64_t request;
  g_mem_budget += (int64_t)len * 4 + 1000 - le_mem_free(e);
  CHECK(le_engine_edit_length(e, 2, LE_LENGTH_FIRST_HALF, &request) == LE_OK);
  CHECK(e->tracks[1].undo_count == 0);
  snd_close(e);
}

/* [n] overdubs of [frames] on [ch] that are undone, and one that stays. It ends
 * their Redo, so nothing uses the buffers they were given any more. Each starts
 * early in the loop, and ends in it when it is short. */
static void snd_overdub(le_engine* e, int32_t ch, int n, int frames) {
  for (int k = 0; k <= n; ++k) {
    for (int u = 0; k == n && u < n; ++u) {
      CHECK(le_engine_undo(e, ch) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
    }
    while (load_i32(&e->tracks[ch].a_play_pos) > MEM_LOOP / 2) {
      mem_rig_run(e, 0.0f, 256, NULL);
    }
    CHECK(le_engine_record(e, ch) == LE_OK);
    mem_rig_run(e, .01f, frames, NULL);
    CHECK(le_engine_record(e, ch) == LE_OK);
    mem_rig_run(e, 0.0f, frames, NULL);
  }
  CHECK(e->tracks[ch].undo_count == 1 && e->tracks[ch].redo_count == 0);
}

/* As ask_rig(1) with nothing free, and buffers that no step uses any more. */
static le_engine* snd_left_over(void) {
  le_engine* e = ask_rig(0);
  snd_overdub(e, 1, 6, ASK_DUB);
  le_test_mem_available_hook = snd_avail;
  mem_fill(e);
  g_mem_budget -= le_mem_free(e); /* nothing is free */
  return e;
}

/* A loop that gets longer gives up what it needs itself. The room for sounds
 * may stay full of old steps until a sound needs it, and buffers that no step
 * uses are room before any step is. */
static void test_sounds_room_may_hold_old_steps(void) {
  printf("test_sounds_room_may_hold_old_steps\n");
  for (int left_over = 0; left_over < 2; ++left_over) {
    le_engine* e = left_over ? snd_left_over() : ask_rig(6);
    if (!left_over) ask_full(e);
    le_test_mem_sounds = 3 * (int64_t)ASK_LEN * 4;
    CHECK(ask_do(e, ASK_DOUBLE, 0) == LE_OK);
    CHECK(e->steps_dropped == (left_over ? 0 : 2));
    snd_close(e);
  }
}

/* An overdub with the memory full of loops alone takes its laps from the room
 * for the sounds, and a sound that comes gets that back. A buffer that overdubs
 * before it left over goes to the sound as well. */
static void test_sounds_and_the_spares_of_overdubs(void) {
  printf("test_sounds_and_the_spares_of_overdubs\n");
  enum { LOOPS = 4, LEN = MEM_LOOP };
  static float before[LEN], after[LEN];
  for (int undone = 0; undone <= 2; undone += 2) {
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
      snd_overdub(e, c, undone, undone ? ASK_DUB : LEN);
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
  /* While a session opens no step can go, so then it may too. */
  const float pcm[256] = {.1f};
  CHECK(le_engine_import_layer(e, 2, 0, 0, pcm, 256) == LE_OK);
  g_mem_budget += le_test_mem_sounds - le_mem_free(e);
  CHECK(ask_decode(e, 1) == LE_OK);
  g_mem_budget -= le_mem_free(e);
  CHECK(ask_decode(e, 1) == LE_ERR_CAPACITY);
  snd_close(e);
}

typedef enum { SND_CLEARING, SND_OPENING, SND_BUSY_CASES } snd_busy;

/* What cannot go right now, while a Clear or an Open is under way, does not
 * refuse a sound: that comes out of the reserve, half of which stays. The next
 * one makes up for it. */
static void test_sounds_while_no_step_can_go(void) {
  printf("test_sounds_while_no_step_can_go\n");
  for (int busy = 0; busy < SND_BUSY_CASES; ++busy) {
    for (int out = 0; out < 2; ++out) {
      const int more = busy == SND_CLEARING && !out;
      le_engine* e = ask_rig(busy == SND_CLEARING ? SND_STEPS : 1);
      le_test_mem_available_hook = snd_avail;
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
        CHECK(snd_small(e, 1) == LE_OK);
        CHECK(e->steps_dropped > 0 && le_mem_free(e) >= 0);
      }
      snd_close(e);
    }
  }
}

/* An overdub can last for minutes, so the reserve lends a sound nothing for it.
 * Older steps go as at any other time, and the newest stays. Once the overdub has
 * ended it is the newest itself, also when control has not heard of it yet. */
static void test_sounds_during_an_overdub(void) {
  printf("test_sounds_during_an_overdub\n");
  for (int k = 0; k < 6; ++k) {
    const int steps = k / 2, ended = k % 2;
    const int fits = ended || steps == 2; /* it leaves a spare lap */
    le_engine* e = ask_rig(steps);
    le_test_mem_available_hook = snd_avail;
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .01f, ASK_LEN / 2, NULL);
    ask_full(e);
    if (ended) {
      const float in[256] = {0};
      float played[512];
      CHECK(le_engine_record(e, 0) == LE_OK);
      while (load_i32(&e->tracks[0].a_layer_in_flight)) {
        le_engine_process(e, played, in, 256);
      }
    }
    CHECK(!load_i32(&e->tracks[0].a_layer_in_flight) == ended);
    const int32_t rc = snd_small(e, 0);
    if (rc != (fits ? LE_OK : LE_ERR_CAPACITY)) {
      printf("  %d steps, ended %d: %d\n", steps, ended, rc);
    }
    CHECK(rc == (fits ? LE_OK : LE_ERR_CAPACITY));
    CHECK(ended || e->steps_dropped == (uint64_t)fits);
    CHECK(ended || le_mem_free(e) >= -MEM_MB / 16); /* an empty strip */
    if (fits) { /* a step the callback had just let go of goes for the next */
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(snd_small(e, 1) == LE_OK);
      /* The spare lap of an overdub that is over goes before any step. */
      CHECK(e->steps_dropped == (uint64_t)!ended && le_mem_free(e) >= 0);
    }
    snd_close(e);
  }
}

/* A command on its way holds up what else could go: buffers that no step uses,
 * and the step of a cleared loop. The reserve lends a sound that much. But most
 * commands move a fader, and with nothing to give back a sound is refused as it
 * is without one. */
static void test_sounds_and_commands_on_their_way(void) {
  printf("test_sounds_and_commands_on_their_way\n");
  for (int cleared = 0; cleared < 2; ++cleared) {
    le_engine* e = cleared ? ask_rig(0) : snd_left_over();
    if (cleared) {
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
      snd_overdub(e, 1, 0, ASK_DUB); /* the newest step, which stays */
      ask_full(e);
      le_test_mem_available_hook = snd_avail;
    }
    CHECK(le_engine_set_track_volume(e, 1, .5f) == LE_OK);
    CHECK(snd_small(e, 0) == LE_OK);
    CHECK(le_mem_free(e) < 0 && e->steps_dropped == 0);
    mem_rig_run(e, 0.0f, 1024, NULL);
    CHECK(snd_small(e, 1) == LE_OK);
    CHECK(le_mem_free(e) >= 0 && e->steps_dropped == (uint64_t)cleared);

    CHECK(!le_mem_make_room(e, -1, 2 * MEM_PLENTY, LE_MEM_LAP));
    g_mem_budget -= le_mem_free(e); /* and now the loops alone */
    CHECK(le_engine_set_track_volume(e, 1, .6f) == LE_OK);
    CHECK(snd_small(e, 2) == LE_ERR_CAPACITY);
    snd_close(e);
  }
}

/* The effects a slot is through with are given back before others are asked for,
 * and with the next poll in any case, also two at once. While they play, others
 * may not fit beside them: then the slot plays without any, and they do the next
 * time. Taking effects off always works. */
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
  g_mem_budget += snd_strip_bytes(MEM_RATE);
  le_fx_strip* old[2] = {e->inst_fx[0].current, NULL};
  CHECK(snd_effects(e, 0) == LE_OK);
  old[1] = e->inst_fx[0].current;
  mem_rig_run(e, 0.0f, 32, NULL); /* the first is fading out */
  CHECK(snd_effects(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 8192, NULL);
  CHECK(atomic_load(&e->inst_fx[0].retired) == old[1]);
  le_snapshot snap;
  le_engine_get_snapshot(e, &snap);
  CHECK(atomic_load(&e->inst_fx[0].retired) == NULL);
#if !LE_RT_ALLOC_USES_HEAP
  for (int k = 0; k < 2; ++k) {
    size_t pages;
    CHECK(meld_resident(old[k], 1, &pages) != pages);
  }
#endif

  /* room for one, and for the empty strip in between */
  g_mem_budget -= 2 * snd_strip_bytes(MEM_RATE) - 1000;
  CHECK(snd_effects(e, 0) == LE_ERR_CAPACITY);
  mem_rig_run(e, 0.0f, 8192, NULL);
  CHECK(!le_fx_slot_live(&e->inst_fx[0]));
  CHECK(snd_effects(e, 0) == LE_OK);

  const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  g_mem_budget += MEM_PLENTY;
  CHECK(le_engine_begin_instrument_rack(e, 2) == LE_OK);
  CHECK(le_engine_add_rack_chain(e, 2, &c, NULL) == 0);
  g_mem_budget -= MEM_PLENTY + LE_MEM_RESERVE_BYTES;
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

/* The spare laps of overdubs that are over go for a sound before any Undo step
 * does (SEG-343). */
static void test_spare_laps_go_before_steps(void) {
  printf("test_spare_laps_go_before_steps\n");
  enum { LOOPS = 6, LEN = MEM_LOOP };
  le_test_mem_sounds = 0;
  le_engine* e = mem_rig(MEM_PLENTY, 4 * LEN, 0);
  le_test_mem_available_hook = snd_avail;
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  for (int c = 0; c < LOOPS; ++c) {
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, .1f, LEN, NULL);
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, 0.0f, 4096, NULL);
    snd_overdub(e, c, 0, LEN);
  }
  for (int c = 0; c < LOOPS; ++c) {
    CHECK(e->tracks[c].outstanding_count == 0);
    CHECK(e->tracks[c].dub_slot < 0 && e->tracks[c].dub_spare < 0);
  }
  mem_fill(e);
  g_mem_budget -= le_mem_free(e); /* nothing is free */
  const int64_t spares = LOOPS * (int64_t)LEN * 4;
  CHECK(le_mem_ask(e, -1, spares, 0, 0, LE_MEM_LAP) == LE_OK);
  CHECK(e->steps_dropped == 0 && le_mem_free(e) >= spares);
  g_mem_budget -= le_mem_free(e);
  CHECK(!le_mem_make_room(e, -1, 1024 * MEM_MB, LE_MEM_LAP));
  CHECK(e->steps_dropped == 0); /* all that no step uses is gone */
  g_mem_budget -= le_mem_free(e);
  CHECK(le_mem_ask(e, -1, 4, 0, 0, LE_MEM_LAP) == LE_OK);
  CHECK(e->steps_dropped == 1);
  snd_close(e);
}

/* [blocks] of the callback alone, which must allocate nothing. */
static void snd_callback(le_engine* e, float level, int blocks) {
  float in[256], out[512];
  for (int i = 0; i < 256; ++i) in[i] = level;
  for (; blocks > 0; --blocks) {
#if defined(LE_TEST_HAS_ALLOC_INTERPOSER)
    atomic_store(&g_test_alloc_count, 0);
    tl_count_allocations = 1;
#endif
    le_engine_process(e, out, in, 256);
#if defined(LE_TEST_HAS_ALLOC_INTERPOSER)
    tl_count_allocations = 0;
    CHECK(atomic_load(&g_test_alloc_count) == 0);
#endif
  }
}

/* When two laps end between two polls, both new laps reach the callback in the
 * middle of a pass. It keeps both, so as many laps are steps of their own the
 * next time, and control counts none that is not there. */
static void test_two_laps_between_two_polls(void) {
  printf("test_two_laps_between_two_polls\n");
  const int laps = 2; /* LE_DUB_SHADOWS */
  le_engine* e = ask_rig(0);
  le_track* t = &e->tracks[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 4; ++i) {
    snd_callback(e, .01f, 1);
    le_engine_drain_events(e);
  }
  CHECK(t->outstanding_count == laps);
  for (int time = 0; time < 3; ++time) {
    const int steps = t->undo_count;
    for (int i = 0; i < 2 * ASK_LEN + ASK_LEN / 2; i += 256) {
      snd_callback(e, .01f, 1);
    }
    le_engine_drain_events(e);
    CHECK(t->undo_count == steps + 2);
    snd_callback(e, .01f, 1);
    CHECK(t->outstanding_count == laps);
    CHECK((t->dub_slot >= 0) + (t->dub_spare >= 0) +
              (t->dub_second_spare >= 0) ==
          laps);
    /* The pass that ran without one ends, and the next takes the first. */
    for (int i = 0; i < ASK_LEN / 2; i += 256) snd_callback(e, .01f, 1);
    le_engine_drain_events(e);
    CHECK(t->dub_slot >= 0 && t->dub_second_spare < 0);
  }
  mem_rig_close(e);
}

/* An overdub of track 0 that is over, before control has polled: the callback
 * has parked its spare lap. */
static le_engine* snd_lap_parked(void) {
  le_engine* e = ask_rig(0);
  le_track* t = &e->tracks[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .01f, ASK_LEN + 4096, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 1000 && atomic_load(&t->a_dub_idle) == 0; ++i) {
    snd_callback(e, 0.0f, 1);
  }
  CHECK(atomic_load(&t->a_dub_idle) != 0 && t->outstanding_count > 0);
  CHECK(t->dub_slot < 0 && t->dub_spare < 0);
  return e;
}

/* A Record has a lap of its own whether control took the spare one back or not,
 * and Undo takes that lap away again (SEG-343). */
static void test_record_beside_a_parked_lap(void) {
  printf("test_record_beside_a_parked_lap\n");
  static float before[ASK_LEN], after[ASK_LEN];
  for (int taken = 0; taken < 2; ++taken) {
    le_engine* e = snd_lap_parked();
    le_track* t = &e->tracks[0];
    if (taken) {
      le_engine_drain_events(e);
      if (t->outstanding_count > 0) le_engine_drain_events(e);
      CHECK(t->outstanding_count == 0 && atomic_load(&t->a_dub_idle) == 0);
    }
    CHECK(le_engine_export_track(e, 0, before, ASK_LEN) == ASK_LEN);
    CHECK(le_engine_record(e, 0) == LE_OK);
    const int steps = t->undo_count;
    snd_callback(e, .02f, 2);
    CHECK(t->dub_slot >= 0 && t->outstanding_count > 0);
    CHECK(t->dub_slot != t->dub_spare && atomic_load(&t->a_dub_idle) == 0);
    mem_rig_run(e, .02f, 4096, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
    CHECK(t->undo_count == steps + 1);
    CHECK(le_engine_export_track(e, 0, after, ASK_LEN) == ASK_LEN);
    CHECK(memcmp(before, after, sizeof(after)) != 0);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    CHECK(le_engine_export_track(e, 0, after, ASK_LEN) == ASK_LEN);
    CHECK(memcmp(before, after, sizeof(after)) == 0);
    mem_rig_close(e);
  }
}

/* While an overdub waits to start by itself the callback has the laps in its
 * hands. So control, which may read the track just before it starts, cannot take
 * them from the overdub (SEG-343). */
static void test_laps_stay_for_a_waiting_overdub(void) {
  printf("test_laps_stay_for_a_waiting_overdub\n");
  le_engine* e = snd_lap_parked();
  le_track* t = &e->tracks[0];
  t->pending_record = 1; /* for a sound that does not come */
  t->pending_trigger = 1;
  store_i32(&t->a_pending, 1);
  snd_callback(e, 0.0f, 1);
  CHECK(atomic_load(&t->a_dub_idle) == 0);
  CHECK(t->dub_slot >= 0 || t->dub_spare >= 0);
  le_engine_drain_events(e); /* files the lap that was overdubbed */
  const int posted = t->outstanding_count;
  t->pending_record = 0;
  store_i32(&t->a_pending, 0); /* it ends, and control reads the rest as it was */
  for (int i = 0; i < 3; ++i) le_engine_drain_events(e);
  CHECK(posted > 0 && t->outstanding_count == posted);
  snd_callback(e, 0.0f, 1);
  CHECK(atomic_load(&t->a_dub_idle) != 0);
  for (int i = 0; i < 3; ++i) le_engine_drain_events(e);
  CHECK(t->outstanding_count == 0);
  mem_rig_close(e);
}

/* Undo taps that empty the track, and a Clear, leave no lap behind (SEG-343). */
static void test_an_emptied_track_keeps_no_lap(void) {
  printf("test_an_emptied_track_keeps_no_lap\n");
  for (int how = 0; how < 3; ++how) {
    le_engine* e = how ? snd_lap_parked() : ask_rig(0);
    le_track* t = &e->tracks[0];
    if (how == 0) { /* taps while the overdub is still on its way out */
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, .01f, 4096, NULL);
      CHECK(le_engine_record(e, 0) == LE_OK);
      snd_callback(e, 0.0f, 1);
      CHECK(load_i32(&t->a_layer_in_flight));
    }
    if (how == 2) {
      CHECK(le_engine_clear(e, 0) == LE_OK);
    } else {
      for (int i = 0; i < 4; ++i) (void)le_engine_undo(e, 0);
    }
    mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
    CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
    CHECK(t->outstanding_count == 0 && atomic_load(&t->a_dub_idle) == 0);
    CHECK(t->dub_slot < 0 && t->dub_spare < 0);
    mem_rig_close(e);
  }
}

/* With the memory full, a sound that comes right after an overdub waits for its
 * spare lap: it is not refused, and costs no step (SEG-343). */
static void test_a_sound_right_after_an_overdub(void) {
  printf("test_a_sound_right_after_an_overdub\n");
  for (int over = 0; over < 2; ++over) {
    le_engine* e = ask_rig(2);
    le_test_mem_available_hook = snd_avail;
    le_track* t = &e->tracks[0];
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .01f, ASK_LEN / 2, NULL);
    ask_full(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    snd_callback(e, 0.0f, 1);
    while (over && load_i32(&t->a_layer_in_flight)) snd_callback(e, 0.0f, 1);
    CHECK(load_i32(&t->a_layer_in_flight) == !over);
    CHECK(snd_small(e, 0) == LE_OK);
    CHECK(!over || e->steps_dropped == 0);
    snd_close(e);
  }
}

/* While another track records, the poll that finds the memory short takes the
 * spare lap first, and no step (SEG-343). */
static void test_a_look_takes_the_spare_lap_first(void) {
  printf("test_a_look_takes_the_spare_lap_first\n");
  le_engine* e = ask_rig(2);
  le_track* t = &e->tracks[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .01f, 4096, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 256, NULL);
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .1f, 256, NULL);
  ask_full(e); /* no other buffer is left over */
  while (atomic_load(&t->a_dub_idle) == 0) {
    CHECK(load_i32(&t->a_layer_in_flight));
    snd_callback(e, .1f, 1);
  }
  CHECK(load_i32(&e->tracks[2].a_state) == LE_TRACK_RECORDING);
  CHECK(t->outstanding_count > 0);
  e->mem_looked_at = atomic_load(&e->a_frames) - (uint64_t)MEM_RATE;
  g_mem_budget = 0;
  g_mem_budget = -le_mem_free(e) - 64; /* a little short */
  le_engine_drain_events(e);
  CHECK(t->outstanding_count == 0);
  CHECK(e->steps_dropped == 0 && le_mem_free(e) >= 0);
  mem_rig_close(e);
}

/* The spare lap of a short loop's overdub comes back too where it lies in a
 * buffer that a longer loop before it left over (SEG-343). */
static void test_lap_in_a_longer_buffer_comes_back(void) {
  printf("test_lap_in_a_longer_buffer_comes_back\n");
  for (int longer = 0; longer < 2; ++longer) {
    le_engine* e = ask_rig(0);
    le_track* t = &e->tracks[2];
    for (int laps = longer ? 3 : 1; laps > 0; laps -= 2) {
      CHECK(le_engine_record(e, 2) == LE_OK);
      mem_rig_run(e, .1f, laps * ASK_LEN, NULL);
      CHECK(le_engine_record(e, 2) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
      CHECK(le_engine_record(e, 2) == LE_OK);
      mem_rig_run(e, .01f, 4096, NULL);
      CHECK(le_engine_record(e, 2) == LE_OK);
      mem_rig_run(e, 0.0f, 2 * laps * ASK_LEN, NULL);
      CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING && t->undo_count == 1);
      if (laps == 1) break;
      CHECK(le_engine_clear(e, 2) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
    }
    CHECK(t->outstanding_count == 0);
    CHECK(t->dub_slot < 0 && t->dub_spare < 0);
    mem_rig_close(e);
  }
}

/* One overdub of [ch], and the time its laps need to go back. */
static void snd_short_overdub(le_engine* e, int32_t ch) {
  CHECK(le_engine_record(e, ch) == LE_OK);
  mem_rig_run(e, .01f, 4096, NULL);
  CHECK(le_engine_record(e, ch) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
}

/* The lap that a take was given ahead is a spare like any other once an overdub
 * has used it and its number is handed out again (SEG-343). */
static void test_lap_given_ahead_is_used_again(void) {
  printf("test_lap_given_ahead_is_used_again\n");
  le_engine* e = ask_rig(0);
  le_track* t = &e->tracks[2];
  CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .1f, ASK_LEN, NULL);
  CHECK(t->outstanding_count == 1);
  const int32_t ahead = t->outstanding_slots[0];
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .01f, 4096, NULL);
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
  CHECK(t->undo_count == 1 && t->undo_stack[0].slot == ahead);
  CHECK(t->outstanding_count == 0);
  /* Without any step it is free, and so is the one number before it. */
  CHECK(le_engine_undo(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  snd_short_overdub(e, 2);
  snd_short_overdub(e, 2);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(t->redo_count == 1 && t->redo_stack[0].slot == ahead);
  ask_full(e);
  for (int i = 0; i < 2; ++i) {
    g_mem_budget -= le_mem_free(e);
    CHECK(le_mem_make_room(e, 2, 4, LE_MEM_OVERDUB));
  }
  CHECK(t->undo_count == 0 && t->redo_count == 0);
  g_mem_budget = MEM_PLENTY;
  /* So the next overdub has it as its spare. */
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .01f, 4096, NULL);
  CHECK(t->dub_slot >= 0 && t->dub_spare == ahead);
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
  CHECK(t->undo_count == 1 && t->outstanding_count == 0);
  CHECK(t->dub_slot < 0 && t->dub_spare < 0);
  mem_rig_close(e);
}

/* How many laps the callback has in its hands, none of them one that control
 * does not count as posted, or -1. */
static int snd_laps_held(const le_track* t) {
  const int32_t held[3] = {t->dub_slot, t->dub_spare, t->dub_second_spare};
  int n = 0;
  for (int i = 0; i < 3; ++i) {
    if (held[i] < 0) continue;
    int posted = 0;
    for (int k = 0; k < t->outstanding_count; ++k) {
      posted |= t->outstanding_slots[k] == held[i];
    }
    for (int k = 0; k < i; ++k) posted &= held[k] != held[i];
    if (!posted) return -1;
    ++n;
  }
  return n;
}

/* A poll between a Record and the block that starts it takes no lap that the
 * Record counts on. Here the press itself could not take it back, since a
 * command was on its way (SEG-343). */
static void test_a_poll_before_an_overdub_starts(void) {
  printf("test_a_poll_before_an_overdub_starts\n");
  le_engine* e = snd_lap_parked();
  le_track* t = &e->tracks[0];
  CHECK(le_push(e, 0, 0, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  const int posted = t->outstanding_count;
  CHECK(posted > 0 && atomic_load(&t->a_dub_idle) != 0);
  for (int i = 0; i < 3; ++i) le_engine_drain_events(e);
  CHECK(t->outstanding_count == posted);
  snd_callback(e, .02f, 1);
  CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
  CHECK(t->dub_slot >= 0 && snd_laps_held(t) == posted);
  mem_rig_close(e);
}

/* A lap that comes while another lies parked joins it (SEG-343). */
static void test_a_lap_joins_a_parked_one(void) {
  printf("test_a_lap_joins_a_parked_one\n");
  le_engine* e = ask_rig(0);
  le_track* t = &e->tracks[2];
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .1f, 16384, NULL); /* short: a press posts two laps */
  for (int i = 0; i < 2; ++i) {
    CHECK(le_engine_record(e, 2) == LE_OK);
    mem_rig_run(e, .01f, 4096, NULL);
  }
  CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
  CHECK(t->outstanding_count == 2);
  CHECK(le_engine_record(e, 2) == LE_OK);
  for (int i = 0; i < 1000 && atomic_load(&t->a_dub_idle) == 0; ++i) {
    snd_callback(e, 0.0f, 1);
  }
  CHECK(le_push(e, 0, 0, 0) == LE_OK); /* the press cannot take it back */
  CHECK(le_engine_record(e, 2) == LE_OK);
  CHECK(t->outstanding_count == 2 && atomic_load(&t->a_dub_idle) != 0);
  snd_callback(e, .02f, 1);
  CHECK(t->dub_slot >= 0 && snd_laps_held(t) == 2);
  mem_rig_close(e);
}

/* Both spare laps of an overdub that ends before it uses one lie parked: control
 * takes both back, and a Record before that has both (SEG-343). */
static void test_two_parked_laps(void) {
  printf("test_two_parked_laps\n");
  for (int again = 0; again < 2; ++again) {
    le_engine* e = ask_rig(0);
    le_track* t = &e->tracks[0];
    CHECK(le_engine_record(e, 0) == LE_OK);
    for (int i = 0; i < 4; ++i) {
      snd_callback(e, .01f, 1);
      le_engine_drain_events(e);
    }
    for (int i = 0; i < 2 * ASK_LEN + ASK_LEN / 2; i += 256) {
      snd_callback(e, .01f, 1);
    }
    le_engine_drain_events(e);
    snd_callback(e, .01f, 1);
    CHECK(t->dub_slot < 0 && t->dub_spare >= 0 && t->dub_second_spare >= 0);
    CHECK(le_engine_record(e, 0) == LE_OK);
    for (int i = 0; i < 1000 && atomic_load(&t->a_dub_idle) == 0; ++i) {
      snd_callback(e, 0.0f, 1);
    }
    CHECK(t->outstanding_count == 2 && snd_laps_held(t) == 0);
    if (again) {
      CHECK(le_push(e, 0, 0, 0) == LE_OK); /* the press cannot take them back */
      CHECK(le_engine_record(e, 0) == LE_OK);
      snd_callback(e, .01f, 1);
      CHECK(t->outstanding_count == 2 && snd_laps_held(t) == 2);
    } else {
      le_engine_drain_events(e);
      CHECK(t->outstanding_count == 0);
    }
    mem_rig_close(e);
  }
}

/* A device reopen, and a new configuration with a session opened in it, take a
 * parked lap back: the next overdub has only its own (SEG-343). */
static void test_reopen_with_a_parked_lap(void) {
  printf("test_reopen_with_a_parked_lap\n");
  static float pcm[ASK_LEN];
  for (int fresh = 0; fresh < 2; ++fresh) {
    le_engine* e = snd_lap_parked();
    le_track* t = &e->tracks[0];
    if (fresh) {
      CHECK(le_engine_export_track(e, 0, pcm, ASK_LEN) == ASK_LEN);
      CHECK(le_engine_configure(e, MEM_RATE, 1, 2, 4 * ASK_LEN) == LE_OK);
      CHECK(le_engine_import_track(e, 0, pcm, ASK_LEN) == LE_OK);
      CHECK(le_engine_commit_session(e, 0, 0) == LE_OK);
      CHECK(le_engine_play(e, 0) == LE_OK);
      snd_callback(e, 0.0f, 1);
    } else {
      int32_t outcome = -1, dropped = -1;
      CHECK(le_engine_reopen_configured(e, MEM_RATE, 1, 2, 4 * ASK_LEN,
                                        &outcome, &dropped) == LE_OK);
      CHECK(outcome == LE_REOPEN_RETAINED && dropped == 0);
    }
    CHECK(t->outstanding_count == 0);
    CHECK(le_engine_record(e, 0) == LE_OK);
    snd_callback(e, .02f, 1);
    CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
    CHECK(t->dub_slot >= 0 && snd_laps_held(t) == t->outstanding_count);
    mem_rig_close(e);
  }
}

/* Track 2 with a Rec/Dub take that a Stop ended: it has not used the lap it was
 * given ahead. */
static void snd_take_with_a_lap_ahead(le_engine* e) {
  le_track* t = &e->tracks[2];
  CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .1f, ASK_LEN, NULL);
  CHECK(le_engine_stop_track(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(load_i32(&t->a_state) == LE_TRACK_STOPPED);
  CHECK(t->outstanding_count == 1 && atomic_load(&t->a_dub_idle) != 0);
}

/* Once Undo has taken that take away, nothing needs its lap (SEG-343). */
static void test_undone_take_gives_its_lap_ahead_back(void) {
  printf("test_undone_take_gives_its_lap_ahead_back\n");
  le_engine* e = ask_rig(0);
  le_track* t = &e->tracks[2];
  snd_take_with_a_lap_ahead(e);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
  CHECK(t->outstanding_count == 0);
  mem_rig_close(e);
}

/* From here on nothing is free, and no step can go. */
static void snd_nothing_free(le_engine* e) {
  le_test_mem_available_hook = snd_avail;
  le_test_mem_sounds = 0;
  ask_full(e);
  g_mem_budget -= le_mem_free(e);
}

/* A sound with the memory full and no step that could go waits for two laps of
 * an overdub that is ending, one of which is its step. With one it is refused,
 * and the lap that a take was given ahead is no second one (SEG-343). */
static void test_a_sound_and_the_laps_alone(void) {
  printf("test_a_sound_and_the_laps_alone\n");
  for (int ahead = 0; ahead < 2; ++ahead) {
    le_engine* e = ask_rig(0);
    le_track* t = &e->tracks[0];
    if (ahead) snd_take_with_a_lap_ahead(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    snd_callback(e, .01f, 4);
    if (!ahead) mem_rig_run(e, .01f, 4096, NULL); /* the spare one too */
    CHECK(t->outstanding_count == (ahead ? 1 : 2));
    le_test_mem_available_hook = snd_avail;
    le_test_mem_sounds = 0;
    ask_full(e);
    g_mem_budget -= le_mem_free(e); /* nothing is free */
    CHECK(le_push(e, LE_CMD_RECORD, 0, 0) == LE_OK); /* without a drain */
    snd_callback(e, 0.0f, 1);
    CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
    CHECK(load_i32(&t->a_layer_in_flight));
    CHECK(t->outstanding_count == (ahead ? 1 : 2));
    CHECK(snd_small(e, 0) == (ahead ? LE_ERR_CAPACITY : LE_OK));
    mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
    if (!ahead) CHECK(le_mem_make_room(e, -1, 0, LE_MEM_LAP));
    CHECK(le_mem_free(e) >= -MEM_MB / 16 && e->steps_dropped == 0);
    snd_close(e);
  }
}

/* Undo of a take that still records leaves its lap ahead with nobody: the track is
 * EMPTY, so the lap comes back (SEG-343). */
static void test_cancelled_take_gives_its_lap_back(void) {
  printf("test_cancelled_take_gives_its_lap_back\n");
  le_engine* e = ask_rig(0);
  le_track* t = &e->tracks[2];
  CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 2) == LE_OK);
  mem_rig_run(e, .1f, ASK_LEN, NULL);
  CHECK(t->outstanding_count == 1);
  CHECK(le_engine_undo(e, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 8192, NULL);
  CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
  CHECK(t->outstanding_count == 0);
  mem_rig_close(e);
}

/* The laps of an overdub that waits for the loop's top are no room for a sound:
 * the overdub keeps them (SEG-343). */
static void test_a_sound_beside_a_waiting_overdub(void) {
  printf("test_a_sound_beside_a_waiting_overdub\n");
  le_engine* e = mem_rig(MEM_PLENTY, 4 * ASK_LEN, 0);
  le_track* t = &e->tracks[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, 16384, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(timing_gate(e, 1) == LE_OK);
  mem_rig_run(e, 0.0f, 256, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 256, NULL);
  CHECK(load_i32(&t->a_pending) && t->outstanding_count == 2);
  le_test_mem_available_hook = snd_avail;
  le_test_mem_sounds = 0;
  ask_full(e);
  g_mem_budget -= le_mem_free(e); /* nothing is free */
  CHECK(snd_small(e, 0) == LE_ERR_CAPACITY);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(load_i32(&t->a_pending));
  CHECK(le_mem_free(e) >= -MEM_MB / 16);
  snd_close(e);
}

/* With the memory full of loops alone, each lap of an overdub is an Undo step:
 * the laps lie in the room for the sounds (SEG-343). */
static void test_laps_in_the_room_for_sounds(void) {
  printf("test_laps_in_the_room_for_sounds\n");
  enum { LAPS = 3 };
  le_engine* e = ask_rig(0);
  le_test_mem_available_hook = snd_avail;
  le_test_mem_sounds = (LAPS + 1) * (int64_t)ASK_LEN * 4;
  snd_full_of_loops(e);
  while (load_i32(&e->tracks[0].a_play_pos) > 1024) {
    mem_rig_run(e, 0.0f, 256, NULL);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .01f, LAPS * ASK_LEN - 4096, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * ASK_LEN, NULL);
  CHECK(e->tracks[0].undo_count == LAPS);
  /* A sound takes the room back. */
  CHECK(le_mem_ask_sound(e, le_test_mem_sounds, 0));
  snd_close(e);
}

static void run_memory_sound_tests(void) {
  test_sounds_ask_for_what_they_take();
  test_sounds_give_up_the_oldest_steps();
  test_sounds_are_asked_for_whole();
  test_session_room_without_replaced_sounds();
  test_sounds_have_their_room();
  test_sounds_and_the_newest_step();
  test_sounds_and_a_cleared_take();
  test_sounds_room_may_hold_old_steps();
  test_sounds_and_the_spares_of_overdubs();
  test_sounds_room_and_other_requests();
  test_sounds_and_files();
  test_sounds_while_no_step_can_go();
  test_sounds_during_an_overdub();
  test_sounds_and_commands_on_their_way();
  test_sounds_replaced_effects_go();
  test_sounds_callback_allocates_nothing();
  test_spare_laps_go_before_steps();
  test_two_laps_between_two_polls();
  test_record_beside_a_parked_lap();
  test_laps_stay_for_a_waiting_overdub();
  test_an_emptied_track_keeps_no_lap();
  test_a_sound_right_after_an_overdub();
  test_a_look_takes_the_spare_lap_first();
  test_lap_in_a_longer_buffer_comes_back();
  test_lap_given_ahead_is_used_again();
  test_a_poll_before_an_overdub_starts();
  test_a_lap_joins_a_parked_one();
  test_two_parked_laps();
  test_reopen_with_a_parked_lap();
  test_undone_take_gives_its_lap_ahead_back();
  test_a_sound_and_the_laps_alone();
  test_cancelled_take_gives_its_lap_back();
  test_a_sound_beside_a_waiting_overdub();
  test_laps_in_the_room_for_sounds();
}
