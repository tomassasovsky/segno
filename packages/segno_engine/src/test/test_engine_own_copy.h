/* The converted copies loops recorded at another rate play from (SEG-288,
 * engine_own_copy.h): that they are made and given up, and that nothing else
 * shows it. The tests of test_engine_own_rate.h run once more with them, where
 * the copies come and go beside an engine that has none. Included by
 * test_engine_core.c after test_engine_own_memory.h (uses its rig). */

/* Room for any copy. */
#define COPY_ROOM (3 * MEM_PLENTY / 2)

static struct le_own_slot* copy_own(le_engine* e) {
  return le_own_at(e, 0, omem_live(e));
}

/* Whether track 0 plays its original from a copy of it. */
static int copy_plays(le_engine* e) {
  struct le_own_slot* own = copy_own(e);
  return own != NULL && own->map != NULL && le_own_needs(own) == NULL &&
         le_own_untouched(own) && own->lent != 0u && !own->giving;
}

/* A loop at another rate with [steps] below it, and its copy. */
static le_engine* copy_rig(int32_t steps, int heard) {
  le_test_own_copies = 1;
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, steps, heard);
  g_mem_budget = COPY_ROOM;
  mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
  CHECK(copy_plays(e));
  return e;
}

static void copy_rig_close(le_engine* e) {
  mem_rig_close(e);
  le_test_own_copies = 0;
}

/* What the memory of a loop's own buffers comes to. */
static int64_t copy_bytes(int heard) { return OMEM_BUFFER * (heard ? 3 : 1); }

/* The loop plays from its copy with the very samples it had, and is still the
 * original: a pass over part of it leaves the original alone as its layer, and
 * an Undo brings that back. What an Undo, a Redo or a Clear takes off the track
 * holds no copy. */
static void test_own_copy_is_the_original(void) {
  printf("test_own_copy_is_the_original\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  for (int heard = 0; heard < 2; ++heard) {
    le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 1, heard);
    omem_export(e, was);
    const int64_t alone = mem_held(e);
    CHECK(le_own_copy_lent(e) == 0);
    le_test_own_copies = 1;
    g_mem_budget = COPY_ROOM;
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(copy_plays(e));
    CHECK(le_own_copy_lent(e) == copy_bytes(heard));
    CHECK(mem_held(e) == alone + copy_bytes(heard));
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) == 0);

    le_track* t = &e->tracks[0];
    const struct le_own_image* img = le_own_image_of(copy_own(e));
    omem_pass(e, heard ? OMEM_HEARD : OMEM_IMAGE, 8192);
    CHECK(le_own_copy_lent(e) == 0);
    const int32_t under = t->undo_stack[1].slot;
    CHECK(le_own_alone(e, 0, under));
    CHECK(le_own_image_of(le_own_at(e, 0, under)) == img);
    /* All of it is converted and part of it written over: a loop like any. */
    CHECK(copy_own(e) == NULL);
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) != 0);

    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(copy_plays(e) && le_own_image_of(copy_own(e)) == img);
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) == 0);

    /* The step below has a copy now, and the loop above it has none. */
    const int32_t above = omem_live(e);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(copy_plays(e) && le_own_alone(e, 0, above));
    CHECK(le_own_copy_lent(e) == copy_bytes(heard));
    CHECK(le_engine_redo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(copy_plays(e) && omem_live(e) == above);
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) == 0);

    /* Cleared, it is silent; brought back, it plays from a copy again. */
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
    CHECK(le_own_copy_lent(e) == 0);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(copy_plays(e));
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) == 0);
    copy_rig_close(e);
  }
}

/* A copy counts as free memory, and its loop's next pass asks for it: a press
 * is taken and refused exactly where it is without one. */
static void test_own_copy_leaves_presses_as_they_are(void) {
  printf("test_own_copy_leaves_presses_as_they_are\n");
  for (int copies = 0; copies < 2; ++copies) {
    for (int how = 0; how < OMEM_PRESSES; ++how) {
      const int heard = how == OMEM_HEARD;
      const int64_t need = copy_bytes(heard) * (how == OMEM_PLAIN ? 1 : 2);
      for (int room = 0; room < 2; ++room) {
        le_engine* e = copies ? copy_rig(0, heard)
                              : omem_rig(LE_LOOPER_MODE_FREE, 0, heard);
        ask_full(e);
        CHECK((le_own_copy_lent(e) != 0) == copies);
        CHECK(le_take_step_bytes(e) == 2 * copy_bytes(heard));
        g_mem_budget += room ? need : need - 1;
        CHECK(omem_press(e, how) == (room ? LE_OK : LE_ERR_CAPACITY));
        int64_t peak = 0;
        mem_rig_run(e, .1f, 8192, &peak);
        CHECK(load_i32(&e->tracks[0].a_state) ==
              (room ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
        if (room) CHECK(peak <= g_mem_budget);
        CHECK(le_own_copy_lent(e) == 0);
        copy_rig_close(e);
      }
    }
  }
}

/* None is made before there is room for it and LE_OWN_COPY_MAKE_BYTES more, and
 * it goes when less than LE_OWN_COPY_GIVE_BYTES are left, before any Undo step.
 * The loop plays the same samples throughout. */
static void test_own_copy_gives_way(void) {
  printf("test_own_copy_gives_way\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 2, 1);
  omem_export(e, was);
  const int64_t alone = mem_held(e), copy = copy_bytes(1);
  le_test_own_copies = 1;
  for (int round = 0; round < 3; ++round) {
    g_mem_budget = alone + copy + LE_OWN_COPY_MAKE_BYTES - 1;
    mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
    CHECK(le_own_copy_lent(e) == 0 && mem_held(e) == alone);
    ++g_mem_budget;
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(copy_plays(e) && mem_held(e) == alone + copy);
    g_mem_budget = alone + copy + LE_OWN_COPY_GIVE_BYTES;
    mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
    CHECK(copy_plays(e));
    --g_mem_budget;
    mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
    CHECK(le_own_copy_lent(e) == 0 && mem_held(e) == alone);
    CHECK(le_own_unwritable(e, 0, omem_live(e)));
    CHECK(load_i32(&copy_own(e)->a_made) == 0);
    CHECK(!copy_own(e)->resident); /* so the next press faults them in */
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) == 0);
  }
  CHECK(e->steps_dropped == 0 && e->tracks[0].undo_count == 2);
  /* A pass still finds what it needs, and is undone. */
  omem_pass(e, OMEM_HEARD, 8192);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  omem_export(e, now);
  CHECK(memcmp(was, now, sizeof(was)) == 0);
  copy_rig_close(e);
}

/* The copies leave the room for the sounds of the instruments (SEG-330). A
 * sound is written at once, and a copy takes a few blocks to go: so it has what
 * is there without the copies, and half of the reserve. */
static void test_own_copy_leaves_room_for_sounds(void) {
  printf("test_own_copy_leaves_room_for_sounds\n");
  le_engine* e = copy_rig(0, 1);
  const int64_t there = mem_held(e), room = 3 * MEM_MB;
  le_test_mem_sounds = room;
  g_mem_budget = there + room + 256 * MEM_MB;
  mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
  CHECK(copy_plays(e));
  --g_mem_budget;
  mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
  CHECK(le_own_copy_lent(e) == 0);
  g_mem_budget = there + room + 512 * MEM_MB - 1;
  mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
  CHECK(le_own_copy_lent(e) == 0);
  ++g_mem_budget;
  mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
  CHECK(copy_plays(e));

  g_mem_budget = COPY_ROOM; /* and a session that is opened */
  const float pcm[256] = {.1f};
  CHECK(le_engine_import_layer(e, 1, 0, 0, pcm, 256) == LE_OK);
  CHECK(copy_plays(e));
  g_mem_budget += snd_strip_bytes(MEM_RATE) - LE_MEM_RESERVE_BYTES / 2 - 1 -
                  (le_mem_free(e) - le_own_copy_lent(e));
  CHECK(snd_effects(e, 0) == LE_ERR_CAPACITY);
  ++g_mem_budget;
  CHECK(snd_effects(e, 0) == LE_OK);
  CHECK(le_own_copy_lent(e) == copy_bytes(1));
  le_test_mem_sounds = 0;
  copy_rig_close(e);
}

/* A sound that is refused because the copies hold more than half of the reserve
 * costs no Undo step. */
static void test_own_copy_refused_sound_keeps_steps(void) {
  printf("test_own_copy_refused_sound_keeps_steps\n");
  le_engine* e = copy_rig(2, 1);
  le_track* t = &e->tracks[0];
  /* What nothing uses goes first, so that only steps are left. */
  CHECK(!le_mem_make_room(e, -1, 4 * COPY_ROOM, LE_MEM_LAP));
  struct le_own_image* img = (struct le_own_image*)le_own_image_of(copy_own(e));
  int32_t* cap = &t->lanes[0].pool_cap[omem_live(e)];
  const int32_t was_len = img->len, was_cap = *cap, was_max = e->max_loop_frames;
  /* As if the loop were 48 million frames long, 576 MB with what was heard.
   * Only the sums read this. */
  e->max_loop_frames = 1 << 26;
  img->len = *cap = 48 << 20;
  CHECK(le_own_copy_lent(e) == 576 * MEM_MB);
  for (int64_t room = 999; room <= 1000; ++room) {
    g_mem_budget += room - le_mem_free(e);
    CHECK(!le_mem_ask_sound(e, 1000, 0));
    CHECK(e->steps_dropped == 0 && t->undo_count == 2);
  }
  img->len = was_len;
  *cap = was_cap;
  e->max_loop_frames = was_max;
  /* With a small one a step goes, and the sound fits. */
  g_mem_budget += 999 - le_mem_free(e);
  CHECK(le_mem_ask_sound(e, 1000, 0));
  CHECK(e->steps_dropped == 1 && t->undo_count == 1);
  copy_rig_close(e);
}

/* A Record press, an Undo and a Clear at every step of a copy that is made, and
 * of one that is given up: the press writes the loop, and the others leave
 * nothing behind. */
static void test_own_copy_interrupted(void) {
  printf("test_own_copy_interrupted\n");
  static float was[OMEM_LEN], now[OMEM_LEN], under[OMEM_LEN];
  for (int giving = 0; giving < 2; ++giving) {
    for (int step = 0; step < 6; ++step) {
      for (int what = 0; what < 4; ++what) {
        le_test_own_copies = 0;
        le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 1, step & 1);
        omem_export(e, was);
        CHECK(le_engine_export_layer(e, 0, 0, 0, under, OMEM_LEN) == OMEM_LEN);
        const int64_t alone = mem_held(e);
        le_test_own_copies = 1;
        g_mem_budget = COPY_ROOM;
        if (giving) {
          mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
          CHECK(copy_plays(e));
          CHECK(le_own_copy_give(e, INT64_MAX) == copy_bytes(step & 1));
          CHECK(copy_own(e)->giving && le_own_unwritable(e, 0, omem_live(e)));
        }
        mem_rig_run(e, 0.0f, 256 * step, NULL);
        if (what == 0) {
          const int how = step & 1 ? OMEM_HEARD : OMEM_IMAGE;
          CHECK(omem_press(e, how) == LE_OK);
          mem_rig_run(e, .1f, 8192, NULL);
          CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
          CHECK(omem_press(e, how) == LE_OK);
          mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
          CHECK(e->tracks[0].undo_count == 2);
          omem_export(e, now);
          int32_t added = 0, wrong = 0;
          for (int32_t f = 0; f < OMEM_LEN; ++f) {
            const float d = now[f] - was[f];
            added += fabsf(d - .1f) < 1e-5f;
            wrong += d < -1e-5f || d > .1f + 1e-5f;
          }
          CHECK(wrong == 0 && added > 7000);
          CHECK(le_engine_undo(e, 0) == LE_OK);
        } else if (what == 1) {
          CHECK(le_engine_undo(e, 0) == LE_OK);
          mem_rig_run(e, 0.0f, 256 * step, NULL);
          omem_export(e, now);
          CHECK(memcmp(under, now, sizeof(now)) == 0);
          CHECK(le_engine_redo(e, 0) == LE_OK);
        } else if (what == 2) {
          CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
          mem_rig_run(e, 0.0f, 256 * step, NULL);
          CHECK(le_engine_undo(e, 0) == LE_OK);
        } else { /* the engine starts over, or ends, in the middle of it */
          if (step & 1) {
            CHECK(le_engine_configure(e, MEM_RATE, 1, 2, 4 * MEM_LOOP) ==
                  LE_OK);
            drain(e);
            CHECK(le_own_copy_lent(e) == 0 && load_i32(&e->a_own_images) == 0);
          }
          copy_rig_close(e);
          continue;
        }
        mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
        omem_export(e, now);
        CHECK(memcmp(was, now, sizeof(now)) == 0);
        CHECK(copy_plays(e));
        g_mem_budget = 0; /* all of it goes, the steps stay */
        g_mem_budget = -le_mem_free(e);
        mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
        CHECK(le_own_copy_lent(e) == 0 && e->steps_dropped == 0);
        if (what == 1) CHECK(mem_held(e) == alone);
        copy_rig_close(e);
      }
    }
  }
}

/* A lane that joins while the buffers are faulted in has one of its own by the
 * time the copy is made. */
static void test_own_copy_lane_joins(void) {
  printf("test_own_copy_lane_joins\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
  omem_export(e, was);
  le_test_own_copies = 1;
  g_mem_budget = COPY_ROOM;
  le_engine_drain_events(e);
  CHECK(copy_own(e)->lent != 0u);
  CHECK(le_engine_set_lane_count(e, 0, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 3 * OMEM_LEN, NULL);
  CHECK(copy_plays(e));
  CHECK(le_own_copy_lent(e) == 2 * OMEM_BUFFER);
  omem_export(e, now);
  CHECK(memcmp(was, now, sizeof(was)) == 0);
  CHECK(le_engine_export_track_lane(e, 0, 1, now, OMEM_LEN) == OMEM_LEN);
  for (int32_t f = 0; f < OMEM_LEN; ++f) was[f] = 0.0f;
  CHECK(memcmp(was, now, sizeof(was)) == 0);
  copy_rig_close(e);
}

/* A loop whose copy went with an Undo gets new buffers with the Redo. Nothing is
 * in memory there, so a Record press before the next copy faults them in. */
static void test_own_copy_redone_without(void) {
  printf("test_own_copy_redone_without\n");
  le_engine* e = copy_rig(1, 1);
  CHECK(copy_own(e)->resident);
  const int32_t above = omem_live(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
  CHECK(le_own_alone(e, 0, above));
  g_mem_budget = mem_held(e) + LE_OWN_COPY_GIVE_BYTES; /* no other is made */
  mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
  CHECK(le_engine_redo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(omem_live(e) == above && le_own_unwritable(e, 0, above));
  CHECK(!copy_own(e)->resident);
  copy_rig_close(e);
}

/* The device is opened again, with the loops kept, while the buffers are being
 * faulted in: the prefaulter forgets them, and the copy begins again. */
static void test_own_copy_device_reopens(void) {
  printf("test_own_copy_device_reopens\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 1);
  omem_export(e, was);
  le_test_own_copies = 1;
  g_mem_budget = COPY_ROOM;
  le_engine_drain_events(e);
  CHECK(copy_own(e)->lent != 0u);
  int32_t outcome = -1, dropped = -1;
  CHECK(le_engine_reopen_configured(e, MEM_RATE, 1, 2, 4 * MEM_LOOP, &outcome,
                                    &dropped) == LE_OK);
  CHECK(outcome == LE_REOPEN_RETAINED && dropped == 0);
  CHECK(le_own_copy_lent(e) == 0);
  CHECK(le_engine_play(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 3 * OMEM_LEN, NULL);
  CHECK(copy_plays(e));
  omem_export(e, now);
  CHECK(memcmp(was, now, sizeof(was)) == 0);
  copy_rig_close(e);
}

/* The memory of a discarded buffer is gone, on the kernel that gives it back,
 * and the buffer is there to be written again. */
static void test_own_copy_discard(void) {
  printf("test_own_copy_discard\n");
  enum { N = 300000 };
  float* p = (float*)le_rt_alloc(N * sizeof(float));
  CHECK(p != NULL);
  if (p == NULL) return;
  for (int i = 0; i < N; ++i) p[i] = 1.0f;
  le_rt_discard(p, N * sizeof(float));
  int kept = 0;
  for (int i = 0; i < N; ++i) kept += p[i] != 0.0f;
  CHECK(kept == N || kept <= 2 * 65536 / (int)sizeof(float));
  for (int i = 0; i < N; ++i) p[i] = 2.0f;
  int bad = 0;
  for (int i = 0; i < N; ++i) bad += p[i] != 2.0f;
  CHECK(bad == 0);
  le_rt_free(p);
}

static void run_own_copy_tests(void) {
  test_own_copy_is_the_original();
  test_own_copy_leaves_presses_as_they_are();
  test_own_copy_gives_way();
  test_own_copy_leaves_room_for_sounds();
  test_own_copy_refused_sound_keeps_steps();
  test_own_copy_interrupted();
  test_own_copy_lane_joins();
  test_own_copy_redone_without();
  test_own_copy_device_reopens();
  test_own_copy_discard();
}

/* [test] with copies: 1 made as control drains, 2 by the thread. */
static void own_with_copies(void (*test)(void), int copies) {
  le_test_own_copies = copies;
  own_copied = own_given = 0;
  test();
  CHECK(own_copied > 0);
  le_test_own_copies = 0;
}

static void test_own_copies_play_and_edit(void) {
  own_with_copies(test_own_rate_plays_and_edits, 1);
  own_with_copies(test_own_rate_plays_and_edits_heard, 1);
}
static void test_own_copies_play_and_edit_as_jobs(void) {
  own_with_copies(test_own_rate_plays_and_edits_as_jobs, 2);
}
static void test_own_copies_overdub(void) {
  own_with_copies(test_own_rate_overdubs, 1);
  own_with_copies(test_own_rate_overdub_long_loop, 1);
}
static void test_own_copies_overdub_heard(void) {
  own_with_copies(test_own_rate_overdubs_heard, 1);
  own_with_copies(test_own_rate_overdub_effects_tail, 1);
}
static void test_own_copies_overdub_as_jobs(void) {
  own_with_copies(test_own_rate_overdubs_as_jobs, 2);
}
static void test_own_copies_lanes(void) {
  own_with_copies(test_own_rate_lanes, 1);
  own_with_copies(test_own_rate_heard_attach, 1);
}
static void test_own_copies_prints(void) {
  own_with_copies(test_own_rate_prints, 1);
  own_with_copies(test_own_rate_tempo, 1);
}
static void test_own_copies_bounce_and_capture(void) {
  own_with_copies(test_own_rate_render_and_bounce, 1);
  own_with_copies(test_own_rate_performance_capture, 1);
}
static void test_own_copies_random_presses(void) {
  own_with_copies(test_own_rate_random_presses, 1);
}
static void test_own_copies_random_presses_threaded(void) {
  own_with_copies(test_own_rate_random_presses, 2);
}
