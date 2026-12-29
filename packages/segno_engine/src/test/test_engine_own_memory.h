/* Loops recorded at another rate under the memory rule (SEG-288, SEG-300): a
 * pass over one is refused without the memory for what it writes, and an image
 * counts once however many steps have it. Included by test_engine_core.c after
 * test_engine_own_rate.h (uses the rig of test_engine_memory.h). */

/* Over a second at MEM_RATE, so an overdub asks for one layer at a time, and
 * recorded at half of that, so an image takes less than the buffers do. */
enum { OMEM_LEN = 47000, OMEM_FRAMES = 23500, OMEM_RATE = 22050 };

/* A budget nothing here reaches. */
#define OMEM_PLENTY (1024 * MEM_MB)
/* What one buffer of a layer, or of the loop, takes. */
#define OMEM_BUFFER ((int64_t)LE_LAYER_QUANTUM * (int64_t)sizeof(float))

/* From here on nothing is free: what no step uses is given back first. */
static void omem_full(le_engine* e) {
  mem_fill(e);
  CHECK(!le_mem_make_room(e, -1, 2 * OMEM_PLENTY, LE_MEM_LAP));
  CHECK(e->steps_dropped == 0);
  g_mem_budget = 0;
  g_mem_budget = -le_mem_free(e);
  CHECK(le_mem_free(e) == 0);
}

/* Frame [f] of image [i]. */
static float omem_audio(int32_t i, int32_t f) {
  return .05f * (float)(i + 1) +
         .02f * ((float)(own_hash((uint32_t)(f * 8 + i)) & 0xffffu) / 65535.0f);
}

/* Track 0 has a loop recorded at OMEM_RATE over [steps] Undo steps, and plays.
 * With [heard] each image has what was heard beside the clean take. */
static le_engine* omem_rig(int32_t mode, int32_t steps, int heard) {
  static float pcm[OMEM_FRAMES], both[2 * OMEM_FRAMES];
  /* No effect on the input: what rings on after a pass would be written over
   * the loop by a worker, whenever it gets to it. */
  le_engine* e = mem_rig(OMEM_PLENTY, 4 * MEM_LOOP, 0);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  drain(e);
  for (int32_t i = 0; i <= steps; ++i) {
    for (int32_t f = 0; f < OMEM_FRAMES; ++f) {
      pcm[f] = omem_audio(i, f);
      both[2 * f] = .5f * pcm[f];
      both[2 * f + 1] = -pcm[f];
    }
    le_own_source src = {.lanes = 1, .frames = OMEM_FRAMES, .rate = OMEM_RATE,
                         .len = OMEM_LEN};
    src.pcm[0] = pcm;
    if (heard) src.heard[0] = both;
    CHECK(le_engine_import_own(e, 0, i, &src) == LE_OK);
  }
  CHECK(finalize_layer_history(e, 0, steps, 0, OMEM_LEN) == LE_OK);
  CHECK(le_engine_commit_session(
            e, mode == LE_LOOPER_MODE_FREE ? 0 : OMEM_LEN, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_play(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  return e;
}

static int32_t omem_live(le_engine* e) {
  return load_i32(&e->tracks[0].lanes[0].a_live);
}

/* A Record press: with the image of the input's effects, with a plain image, or
 * as a pedal without one sends it. */
enum { OMEM_HEARD, OMEM_IMAGE, OMEM_PLAIN, OMEM_PRESSES };
static int32_t omem_press(le_engine* e, int how) {
  const le_record_image image = {
      .revision = 1, .lane_mask = 1, .gain = {1.0f}};
  return how == OMEM_HEARD   ? mem_record_heard(e, 0)
         : how == OMEM_IMAGE ? le_engine_record_with_image(e, 0, &image)
                             : le_engine_record(e, 0);
}

/* A pass over [frames] of the loop, and the time its layer needs to be filed. */
static void omem_pass(le_engine* e, int how, int32_t frames) {
  const int32_t steps = e->tracks[0].undo_count;
  CHECK(omem_press(e, how) == LE_OK);
  mem_rig_run(e, .1f, frames, NULL);
  CHECK(omem_press(e, how) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  CHECK(e->tracks[0].undo_count == steps + 1);
}

/* The loop as it is written to a file. */
static void omem_export(le_engine* e, float* out) {
  CHECK(le_engine_export_track(e, 0, out, OMEM_LEN) == OMEM_LEN);
}

/* A pass writes the loop as well as its layer, and a loop played from its image
 * has no memory of its own yet: Record asks for both. Without them it is refused
 * and the loop plays on; with them the pass holds no more than it asked for. */
static void test_own_memory_of_a_pass(void) {
  printf("test_own_memory_of_a_pass\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  for (int how = 0; how < OMEM_PRESSES; ++how) {
    /* A pedal's press goes ahead without a step (SEG-300). */
    const int layer = how != OMEM_PLAIN;
    const int64_t need = OMEM_BUFFER * (how == OMEM_HEARD ? 3 : 1) * (1 + layer);
    for (int room = 0; room < 2; ++room) {
      le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, how == OMEM_HEARD);
      le_track* t = &e->tracks[0];
      omem_full(e);
      g_mem_budget += room ? need : need - 1;
      omem_export(e, was);
      CHECK(le_own_unwritable(e, 0, omem_live(e)));
      const int32_t rc = omem_press(e, how);
      CHECK(rc == (room ? LE_OK : LE_ERR_INVALID));
      CHECK(le_own_unwritable(e, 0, omem_live(e)) == !room);
      int64_t peak = 0;
      mem_rig_run(e, .1f, 8192, &peak);
      CHECK(load_i32(&t->a_state) ==
            (room ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
      if (room) CHECK(omem_press(e, how) == LE_OK);
      mem_rig_run(e, 0.0f, 2 * OMEM_LEN, &peak);
      CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
      CHECK(peak <= g_mem_budget);
      CHECK(t->undo_count == (room && layer));
      omem_export(e, now);
      int32_t added = 0, wrong = 0;
      for (int32_t f = 0; f < OMEM_LEN; ++f) {
        const float d = now[f] - was[f];
        added += fabsf(d - .1f) < 1e-5f;
        wrong += room ? d < -1e-5f || d > .1f + 1e-5f : d != 0.0f;
      }
      CHECK(wrong == 0 && (room ? added > 7000 : added == 0));
      if (room && layer) {
        CHECK(le_engine_undo(e, 0) == LE_OK);
        mem_rig_run(e, 0.0f, 1024, NULL);
        omem_export(e, now);
        CHECK(memcmp(was, now, sizeof(was)) == 0);
      }
      mem_rig_close(e);
    }
  }
}

/* The same after an Undo, when the layer for the pass is there already: what is
 * asked for is the loop's alone, and that is the image the Undo brought back. */
static void test_own_memory_of_a_pass_after_an_undo(void) {
  printf("test_own_memory_of_a_pass_after_an_undo\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  for (int how = OMEM_IMAGE; how < OMEM_PRESSES; ++how) {
    for (int room = 0; room < 2; ++room) {
      le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
      le_track* t = &e->tracks[0];
      omem_export(e, was);
      omem_pass(e, how, 8192);
      CHECK(t->outstanding_count == 1);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(le_own_needs(le_own_at(e, 0, omem_live(e))) != NULL);
      CHECK(le_own_unwritable(e, 0, omem_live(e)));
      /* The Redo step goes for it: a pass ends that one anyway. */
      omem_full(e);
      g_mem_budget -= !room;
      const int32_t rc = omem_press(e, how);
      CHECK(rc == (room ? LE_OK : LE_ERR_INVALID));
      mem_rig_run(e, .1f, 4096, NULL);
      CHECK(load_i32(&t->a_state) ==
            (room ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
      if (!room) {
        omem_export(e, now);
        CHECK(memcmp(was, now, sizeof(was)) == 0);
        CHECK(t->redo_count == 1);
      }
      mem_rig_close(e);
    }
  }
}

/* A session's loop was undone, so the slot the new layer takes has buffers that
 * nobody ever filled. They are asked for as new ones are, and only the image in
 * it is given back. */
static void test_own_memory_of_a_layer_in_an_opened_slot(void) {
  printf("test_own_memory_of_a_layer_in_an_opened_slot\n");
  for (int how = OMEM_IMAGE; how < OMEM_PRESSES; ++how) {
    for (int room = 0; room < 2; ++room) {
      le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 1, 0);
      le_track* t = &e->tracks[0];
      const int32_t undone = omem_live(e);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 1024, NULL);
      /* Every slot but these two is in use, so the pass takes that one. */
      for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
        if (s != undone && s != omem_live(e)) e->slot_ticket[0][s] = UINT64_MAX;
      }
      CHECK(le_own_unwritable(e, 0, undone) && !le_own_alone(e, 0, undone));
      const int64_t img =
          le_own_bytes(le_own_image_of(le_own_at(e, 0, undone)));
      omem_full(e);
      g_mem_budget += 2 * OMEM_BUFFER - img - !room;
      const int64_t before = mem_held(e);
      const int32_t rc = omem_press(e, how);
      /* A pedal's press goes ahead without a step (SEG-300). */
      CHECK(rc == (room || how == OMEM_PLAIN ? LE_OK : LE_ERR_INVALID));
      CHECK(t->outstanding_count == room);
      if (room) {
        CHECK(t->outstanding_slots[0] == undone);
        CHECK(!le_own_unwritable(e, 0, undone));
        CHECK(mem_held(e) == before + 2 * OMEM_BUFFER - img);
      }
      int64_t peak = 0;
      mem_rig_run(e, .1f, OMEM_LEN, &peak);
      CHECK(load_i32(&t->a_state) ==
            (rc == LE_OK ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
      CHECK(peak <= g_mem_budget);
      mem_rig_close(e);
    }
  }
}

/* A lane that joins the track gets a buffer in every step it was silent in, which
 * nobody fills until the step is played and recorded over: the pass asks for it,
 * though the step's other buffers are there. */
static void test_own_memory_of_a_joined_lane(void) {
  printf("test_own_memory_of_a_joined_lane\n");
  for (int room = 0; room < 2; ++room) {
    le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
    le_track* t = &e->tracks[0];
    for (int i = 0; i < 2; ++i) omem_pass(e, OMEM_PLAIN, 8192);
    const int32_t step = t->undo_stack[1].slot;
    CHECK(!le_own_unwritable(e, 0, step));
    CHECK(le_engine_set_lane_count(e, 0, 2) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    CHECK(le_own_unfilled_bytes(e, 0, step) == OMEM_BUFFER);
    CHECK(!le_own_unwritable(e, 0, omem_live(e))); /* the mixer reads that one */
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    CHECK(omem_live(e) == step && le_own_unwritable(e, 0, step));
    if (!room) g_mem_budget = 0;
    CHECK(omem_press(e, OMEM_PLAIN) == (room ? LE_OK : LE_ERR_INVALID));
    CHECK(le_own_unwritable(e, 0, step) == !room);
    mem_rig_run(e, .1f, 4096, NULL);
    CHECK(load_i32(&t->a_state) ==
          (room ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
    mem_rig_close(e);
  }
}

/* A press waits for the start of the loop, and an Undo puts another image in its
 * way. Without the memory for that one the press does nothing. */
static void test_own_memory_undo_under_a_waiting_press(void) {
  printf("test_own_memory_undo_under_a_waiting_press\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  for (int room = 0; room < 2; ++room) {
    le_engine* e = omem_rig(LE_LOOPER_MODE_MULTI, 1, 0);
    le_track* t = &e->tracks[0];
    CHECK(le_engine_export_layer(e, 0, 0, 0, was, OMEM_LEN) == OMEM_LEN);
    CHECK(timing_gate(e, 1) == LE_OK);
    CHECK(omem_press(e, OMEM_IMAGE) == LE_OK);
    mem_rig_run(e, 0.0f, 512, NULL);
    CHECK(e->armed[0] && load_i32(&t->a_state) == LE_TRACK_PLAYING);
    omem_full(e);
    g_mem_budget += room ? OMEM_BUFFER : OMEM_BUFFER - 1;
    CHECK(le_engine_undo(e, 0) == LE_OK);
    CHECK(le_own_unwritable(e, 0, omem_live(e)) == !room);
    mem_rig_run(e, .1f, OMEM_LEN + 4096, NULL);
    CHECK(load_i32(&t->a_state) ==
          (room ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
    if (!room) {
      omem_export(e, now);
      CHECK(memcmp(was, now, sizeof(was)) == 0);
      /* Pressed again with the memory there, it records. */
      g_mem_budget = OMEM_PLENTY;
      CHECK(timing_gate(e, 0) == LE_OK);
      CHECK(omem_press(e, OMEM_IMAGE) == LE_OK);
      mem_rig_run(e, .1f, 4096, NULL);
      CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
    }
    mem_rig_close(e);
  }
}

/* What giving steps up is said to bring is what comes back: an image goes with
 * the last step that has it, and buffers nobody filled bring nothing. */
static void test_own_memory_counts_an_image_once(void) {
  printf("test_own_memory_counts_an_image_once\n");
  /* The loop and its three steps are one image, the oldest step that alone. */
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
  le_track* t = &e->tracks[0];
  for (int i = 0; i < 3; ++i) omem_pass(e, OMEM_IMAGE, 8192);
  const struct le_own_image* img =
      le_own_needs(le_own_at(e, 0, omem_live(e)));
  CHECK(img != NULL);
  for (int i = 0; i < 3; ++i) {
    const int32_t s = t->undo_stack[i].slot;
    CHECK(le_own_needs(le_own_at(e, 0, s)) == img);
    CHECK(le_own_alone(e, 0, s) == (i == 0));
  }
  omem_full(e);
  int64_t held = mem_held(e);
  /* The newest step stays, so one step's buffer is all there is to give. */
  CHECK(!le_mem_make_room(e, 1, OMEM_BUFFER + 1, LE_MEM_LAP));
  CHECK(e->steps_dropped == 0 && mem_held(e) == held);
  CHECK(le_mem_make_room(e, 1, OMEM_BUFFER, LE_MEM_LAP));
  CHECK(e->steps_dropped == 2 && mem_held(e) == held - OMEM_BUFFER);
  CHECK(t->undo_count == 1);
  mem_rig_close(e);

  /* Four steps of a session, two of which were played since. */
  e = omem_rig(LE_LOOPER_MODE_FREE, 4, 0);
  t = &e->tracks[0];
  for (int i = 0; i < 3; ++i) {
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
  }
  for (int i = 0; i < 3; ++i) {
    CHECK(le_engine_redo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
  }
  CHECK(t->undo_count == 4);
  CHECK(le_own_alone(e, 0, t->undo_stack[0].slot));
  CHECK(!le_own_alone(e, 0, t->undo_stack[1].slot));
  CHECK(le_own_unwritable(e, 0, t->undo_stack[1].slot));
  const int64_t one =
      le_own_bytes(le_own_image_of(le_own_at(e, 0, t->undo_stack[0].slot)));
  omem_full(e);
  held = mem_held(e);
  CHECK(!le_mem_make_room(e, 1, 3 * one + 1, LE_MEM_LAP));
  CHECK(e->steps_dropped == 0 && mem_held(e) == held);
  CHECK(le_mem_make_room(e, 1, 3 * one, LE_MEM_LAP));
  CHECK(e->steps_dropped == 3 && mem_held(e) == held - 3 * one);
  mem_rig_close(e);
}

static void run_own_memory_tests(void) {
  test_own_memory_of_a_pass();
  test_own_memory_of_a_pass_after_an_undo();
  test_own_memory_of_a_layer_in_an_opened_slot();
  test_own_memory_of_a_joined_lane();
  test_own_memory_undo_under_a_waiting_press();
  test_own_memory_counts_an_image_once();
}
