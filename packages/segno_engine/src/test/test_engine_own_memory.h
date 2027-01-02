/* Loops recorded at another rate under the memory rule (SEG-288, SEG-300): a
 * pass over one is refused without the memory for what it writes, an image
 * counts once however many steps have it, and a save reads one whatever becomes
 * of its slot. Included by test_engine_core.c after test_engine_own_rate.h (uses
 * the rig of test_engine_memory.h and ask_full of test_engine_memory_ask.h). */

/* Over a second at MEM_RATE, so an overdub asks for one layer at a time, and
 * recorded at half of that, so an image takes less than the buffers do. */
enum { OMEM_LEN = 47000, OMEM_FRAMES = 23500, OMEM_RATE = 22050 };

/* What one buffer of a layer, or of the loop, takes. */
#define OMEM_BUFFER ((int64_t)LE_LAYER_QUANTUM * (int64_t)sizeof(float))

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
  le_engine* e = mem_rig(MEM_PLENTY, 4 * MEM_LOOP, 0);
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
      ask_full(e);
      g_mem_budget += room ? need : need - 1;
      omem_export(e, was);
      CHECK(le_own_unwritable(e, 0, omem_live(e)));
      const int32_t rc = omem_press(e, how);
      CHECK(rc == (room ? LE_OK : LE_ERR_CAPACITY));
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
      if (room) take_opens_again(e); /* now as long as the device has it */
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

/* The same after an Undo: the loop is the image the Undo brought back. The
 * layer of the Redo step gives room for one of the two it asks for. */
static void test_own_memory_of_a_pass_after_an_undo(void) {
  printf("test_own_memory_of_a_pass_after_an_undo\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  for (int how = OMEM_IMAGE; how < OMEM_PRESSES; ++how) {
    for (int room = 0; room < 2; ++room) {
      le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
      le_track* t = &e->tracks[0];
      omem_export(e, was);
      omem_pass(e, how, 8192);
      CHECK(t->outstanding_count == 0); /* its spare went back (SEG-343) */
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(le_own_needs(le_own_at(e, 0, omem_live(e))) != NULL);
      CHECK(le_own_unwritable(e, 0, omem_live(e)));
      /* The Redo step goes for it: a pass ends that one anyway. */
      ask_full(e);
      if (how == OMEM_IMAGE) g_mem_budget += OMEM_BUFFER;
      g_mem_budget -= !room;
      const int32_t rc = omem_press(e, how);
      CHECK(rc == (room ? LE_OK : LE_ERR_CAPACITY));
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
        if (s != undone && s != omem_live(e)) t->held[s]++;
      }
      CHECK(le_own_unwritable(e, 0, undone) && !le_own_alone(e, 0, undone));
      const int64_t img =
          le_own_bytes(le_own_image_of(le_own_at(e, 0, undone)));
      ask_full(e);
      g_mem_budget += 2 * OMEM_BUFFER - img - !room;
      const int64_t before = mem_held(e);
      const int32_t rc = omem_press(e, how);
      /* A pedal's press goes ahead without a step (SEG-300). */
      CHECK(rc == (room || how == OMEM_PLAIN ? LE_OK : LE_ERR_CAPACITY));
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
    CHECK(omem_press(e, OMEM_PLAIN) == (room ? LE_OK : LE_ERR_CAPACITY));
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
    ask_full(e);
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
      g_mem_budget = MEM_PLENTY;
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
  ask_full(e);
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
  ask_full(e);
  held = mem_held(e);
  CHECK(!le_mem_make_room(e, 1, 3 * one + 1, LE_MEM_LAP));
  CHECK(e->steps_dropped == 0 && mem_held(e) == held);
  CHECK(le_mem_make_room(e, 1, 3 * one, LE_MEM_LAP));
  CHECK(e->steps_dropped == 3 && mem_held(e) == held - 3 * one);
  mem_rig_close(e);
}

/* A performance that records gets a copy of what an Undo brings back. An image
 * needs none, whatever is free; the pieces an overdub made do. Without the
 * memory for them the loss is counted, and once more as the next Undo replaces
 * that image, which the performance still has nothing of. */
static void test_own_memory_of_a_performance_copy(void) {
  printf("test_own_memory_of_a_performance_copy\n");
  static float was[OMEM_LEN], now[OMEM_LEN];
  for (int room = 0; room < 2; ++room) {
    le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
    le_track* t = &e->tracks[0];
    omem_export(e, was);
    for (int i = 0; i < 2; ++i) omem_pass(e, OMEM_IMAGE, 8192);
    CHECK(perf_arm_dir(e, render_test_dir("own-memory-copy")) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    ask_full(e);
    g_mem_budget += OMEM_LEN * (int64_t)sizeof(float) - !room;
    for (int i = 0; i < 2; ++i) { /* the step with pieces, then the image */
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
      CHECK(atomic_load_explicit(&e->a_perf_layer_overruns,
                                 memory_order_relaxed) ==
            (uint32_t)(room ? 0 : 1 + i));
      CHECK((atomic_load(&e->perf.slot_image[0][omem_live(e)]) != 0) ==
            (room || i == 1));
    }
    CHECK(t->undo_count == 0 && t->redo_count == 2);
    omem_export(e, now);
    CHECK(memcmp(was, now, sizeof(was)) == 0);
    CHECK(le_perf_disarm(e) == LE_OK);
    mem_rig_close(e);
  }
}

/* What a save reads of image [id], which it began to read as [clean]. Not ready
 * while a pass starts or ends over it, never another. */
static int omem_reads_clean(le_engine* e, int32_t id, const float* clean,
                            int32_t at) {
  static float buf[HOLD_BLOCK];
  uint32_t stamp = 0;
  const int32_t n = OMEM_LEN - at < HOLD_BLOCK ? OMEM_LEN - at : HOLD_BLOCK;
  const int32_t got =
      le_engine_hold_read(e, id, 0, 0, at, HOLD_BLOCK, buf, &stamp);
  if (got == LE_ERR_NOT_READY) return 0;
  CHECK(got == n);
  CHECK(memcmp(buf, clean + at, (size_t)n * sizeof(float)) == 0);
  return 1;
}

/* The same, and what was heard of it: [heard]. */
static int omem_reads(le_engine* e, int32_t id, const float* clean,
                      const float* heard, int32_t at) {
  static float buf[2 * HOLD_BLOCK];
  uint32_t stamp = 0;
  if (!omem_reads_clean(e, id, clean, at)) return 0;
  const int32_t n = OMEM_LEN - at < HOLD_BLOCK ? OMEM_LEN - at : HOLD_BLOCK;
  const int32_t got =
      le_engine_hold_read(e, id, 0, 1, at, HOLD_BLOCK, buf, &stamp);
  if (got == LE_ERR_NOT_READY) return 0;
  CHECK(got == n);
  CHECK(memcmp(buf, heard + 2 * at, (size_t)n * 2 * sizeof(float)) == 0);
  return 1;
}

/* What a save gets of image [o] as it was recorded, held as [id]: sample for
 * sample. 0 while a pass starts or ends over it. */
static int omem_reads_recorded(le_engine* e, int32_t id, int32_t o) {
  static float buf[2 * HOLD_BLOCK];
  int32_t rate = 0;
  const int32_t frames = le_engine_hold_recorded(e, id, &rate);
  if (frames == LE_ERR_NOT_READY) return 0;
  CHECK(frames == OMEM_FRAMES && rate == OMEM_RATE);
  for (int heard = 0; heard < 2; ++heard) {
    const int count = heard ? 2 : 1;
    int32_t wrong = 0;
    for (int32_t at = 0; at < OMEM_FRAMES; at += HOLD_BLOCK) {
      const int32_t n =
          OMEM_FRAMES - at < HOLD_BLOCK ? OMEM_FRAMES - at : HOLD_BLOCK;
      uint32_t stamp = 0;
      const int32_t got = le_engine_hold_read_recorded(e, id, 0, heard, at,
                                                       HOLD_BLOCK, buf, &stamp);
      if (got == LE_ERR_NOT_READY) return 0;
      CHECK(got == n && stamp != 0);
      for (int32_t f = 0; f < n; ++f) {
        const float x = omem_audio(o, at + f);
        wrong += heard ? buf[2 * f] != .5f * x || buf[2 * f + 1] != -x
                       : buf[count * f] != x;
      }
    }
    CHECK(wrong == 0);
  }
  return 1;
}

/* A save gets a recording back as the session brought it, whatever the player
 * does over it meanwhile; what a pass was made over is no recording of that
 * session any more. */
/* An overdub begins right after a save found the recording in the loop, and
 * writes into it. */
static void omem_pass_begins(le_engine* e) {
  le_test_hold_found_hook = NULL;
  CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
  mem_rig_run(e, .1f, 2048, NULL);
}

static void test_own_memory_held_recording_pass_begins(void) {
  printf("test_own_memory_held_recording_pass_begins\n");
  static float buf[2 * HOLD_BLOCK];
  for (int read = 0; read < 2; ++read) {
    le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 1);
    atomic_store(&e->a_running, 1);
    const int32_t id = le_engine_hold_image(e, 0, 0);
    CHECK(id > 0);
    int32_t rate = 0;
    uint32_t stamp = 0;
    le_test_hold_found_hook = omem_pass_begins;
    /* Never that it is no recording: the save would take it as it plays. */
    CHECK((read ? le_engine_hold_read_recorded(e, id, 0, 0, 0, 1, buf, &stamp)
                : le_engine_hold_recorded(e, id, &rate)) == LE_ERR_NOT_READY);
    CHECK(le_test_hold_found_hook == NULL);
    CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    CHECK(omem_reads_recorded(e, id, 0));
    CHECK(le_engine_hold_release(e, id) == LE_OK);
    mem_rig_close(e);
  }
}

/* A take recorded without a heard image is given one: as long in the recording
 * as the take, which it is on both sides. */
static void test_own_memory_held_recording_attached(void) {
  printf("test_own_memory_held_recording_attached\n");
  static float clean[OMEM_FRAMES], heard[2 * OMEM_FRAMES];
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
  atomic_store(&e->a_running, 1);
  CHECK(le_engine_heard_attach(e, 0, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  le_engine_drain_events(e);
  const int32_t id = le_engine_hold_image(e, 0, 0);
  CHECK(id > 0);
  int32_t rate = 0;
  uint32_t stamp = 0;
  CHECK(le_engine_hold_recorded(e, id, &rate) == OMEM_FRAMES);
  CHECK(le_engine_hold_read(e, id, 0, 1, 0, 0, NULL, &stamp) == OMEM_LEN);
  CHECK(le_engine_hold_read_recorded(e, id, 0, 1, 0, 0, NULL, &stamp) ==
        OMEM_FRAMES);
  CHECK(le_engine_hold_read_recorded(e, id, 0, 0, 0, OMEM_FRAMES, clean,
                                     &stamp) == OMEM_FRAMES);
  CHECK(le_engine_hold_read_recorded(e, id, 0, 1, 0, OMEM_FRAMES, heard,
                                     &stamp) == OMEM_FRAMES);
  int wrong = 0;
  for (int32_t f = 0; f < OMEM_FRAMES; ++f) {
    wrong += heard[2 * f] != clean[f] || heard[2 * f + 1] != clean[f];
  }
  CHECK(wrong == 0);
  CHECK(le_engine_hold_release(e, id) == LE_OK);
  mem_rig_close(e);
}

static void test_own_memory_held_recordings(void) {
  printf("test_own_memory_held_recordings\n");
  static float buf[2 * HOLD_BLOCK];
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 1, 1);
  le_track* t = &e->tracks[0];
  atomic_store(&e->a_running, 1);
  int32_t ids[2];
  for (int i = 0; i < 2; ++i) CHECK((ids[i] = le_engine_hold_image(e, 0, i)) > 0);
  int32_t rate = 0;
  uint32_t stamp = 0;
  CHECK(le_engine_hold_recorded(e, ids[0], NULL) == LE_ERR_INVALID);
  CHECK(le_engine_hold_recorded(e, 99, &rate) == LE_ERR_INVALID);
  CHECK(le_engine_hold_read_recorded(e, 99, 0, 0, 0, 1, buf, &stamp) ==
        LE_ERR_INVALID);
  CHECK(le_engine_hold_read_recorded(e, ids[1], 0, 0, OMEM_FRAMES, 1, buf,
                                     &stamp) == 0);
  CHECK(le_engine_hold_read_recorded(e, ids[1], 0, 1, 0, 0, NULL, &stamp) ==
        OMEM_FRAMES);
  CHECK(le_engine_hold_read_recorded(e, ids[1], 1, 1, 0, 1, buf, &stamp) == 0);
  CHECK(omem_reads_recorded(e, ids[0], 0));
  CHECK(omem_reads_recorded(e, ids[1], 1));
  int reads = 0;
  CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
  for (int k = 0; k < 24; ++k) {
    mem_rig_run(e, .1f, 256, NULL);
    for (int i = 0; i < 2; ++i) reads += omem_reads_recorded(e, ids[i], i);
  }
  CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
  for (int k = 0; k < 24; ++k) {
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN / 24, NULL);
    for (int i = 0; i < 2; ++i) reads += omem_reads_recorded(e, ids[i], i);
  }
  CHECK(reads > 48);
  CHECK(t->undo_count == 2);
  /* The loop now is the pass: at the device's rate, and only there. */
  const int32_t now = le_engine_hold_image(e, 0, 2);
  CHECK(now > 0);
  CHECK(le_engine_hold_recorded(e, now, &rate) == 0);
  CHECK(le_engine_hold_read_recorded(e, now, 0, 0, 0, 1, buf, &stamp) ==
        LE_ERR_NOT_FOUND);
  CHECK(le_engine_hold_read(e, now, 0, 0, 0, 0, NULL, &stamp) == OMEM_LEN);
  /* An Undo brings the recording back as the loop. */
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  const int32_t back = le_engine_hold_image(e, 0, 1);
  CHECK(back == ids[1]);
  CHECK(omem_reads_recorded(e, back, 1));
  /* The loop is cleared while it is read. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  for (int i = 0; i < 2; ++i) CHECK(omem_reads_recorded(e, ids[i], i));
  CHECK(le_engine_hold_recorded(e, now, &rate) == 0);
  /* Memory runs out: the step gives way, the loop does not. */
  g_mem_budget = 0;
  (void)le_mem_make_room(e, -1, 0, LE_MEM_LOOK);
  CHECK(le_engine_hold_recorded(e, ids[0], &rate) == LE_ERR_NOT_FOUND);
  CHECK(le_engine_hold_read_recorded(e, ids[0], 0, 0, 0, 1, buf, &stamp) ==
        LE_ERR_NOT_FOUND);
  CHECK(omem_reads_recorded(e, ids[1], 1));
  g_mem_budget = MEM_PLENTY;
  CHECK(le_engine_hold_release(e, now) == LE_OK);
  CHECK(le_engine_hold_release(e, back) == LE_OK);
  for (int i = 0; i < 2; ++i) CHECK(le_engine_hold_release(e, ids[i]) == LE_OK);
  CHECK(e->hold_live == 0);
  mem_rig_close(e);
}

/* A save reads the loop, and one of its steps, while the player overdubs it,
 * undoes, erases it and records another: each image to its end as it was. */
static void test_own_memory_held_images(void) {
  printf("test_own_memory_held_images\n");
  enum { HELD = 3 };
  static float clean[HELD][OMEM_LEN], heard[HELD][2 * OMEM_LEN];
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 1, 1);
  le_track* t = &e->tracks[0];
  /* As with a device: what is on its way will arrive. */
  atomic_store(&e->a_running, 1);
  int32_t ids[HELD];
  /* The step and the loop as recorded, and the loop after a pass over a part. */
  for (int i = 0; i < HELD; ++i) {
    if (i == 2) omem_pass(e, OMEM_HEARD, 8192);
    CHECK(le_engine_export_layer(e, 0, 0, i, clean[i], OMEM_LEN) == OMEM_LEN);
    CHECK(le_engine_export_layer_heard(e, 0, 0, i, heard[i], OMEM_LEN) ==
          OMEM_LEN);
    ids[i] = le_engine_hold_image(e, 0, i);
    CHECK(ids[i] > 0);
  }
  CHECK(memcmp(clean[1], clean[2], sizeof(clean[1])) != 0);
  const struct le_own_slot* own = le_own_at(e, 0, omem_live(e));
  CHECK(le_own_needs(own) != NULL && load_i32(&((struct le_own_slot*)own)->a_made) > 0);
  int reads = 0, at = 0;
#define OMEM_READ_ALL()                                          \
  for (int i = 0; i < HELD; ++i) {                               \
    reads += omem_reads(e, ids[i], clean[i], heard[i], at);      \
    at = (at + 7919) % OMEM_LEN;                                 \
  }
  /* Two passes over all of it, one of them cut short, and back again. */
  for (int pass = 0; pass < 2; ++pass) {
    CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
    for (int k = 0; k < (pass ? 40 : 200); ++k) {
      mem_rig_run(e, .1f, 256, NULL);
      OMEM_READ_ALL();
    }
    CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
    for (int k = 0; k < 200; ++k) {
      mem_rig_run(e, 0.0f, 256, NULL);
      OMEM_READ_ALL();
    }
  }
  while (t->undo_count > 2) {
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 256, NULL);
    OMEM_READ_ALL();
  }
  /* The loop goes, and another takes its slot. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  OMEM_READ_ALL();
  CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
  for (int k = 0; k < 100; ++k) {
    mem_rig_run(e, .3f, 256, NULL);
    OMEM_READ_ALL();
  }
  CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
  for (int k = 0; k < 100; ++k) {
    mem_rig_run(e, 0.0f, 256, NULL);
    OMEM_READ_ALL();
  }
  CHECK(reads > 1000);
  /* Memory runs out: what the save still reads as a loop stays. */
  g_mem_budget = 0;
  (void)le_mem_make_room(e, -1, 0, LE_MEM_LOOK);
  for (int k = 1; k < HELD; ++k) {
    CHECK(omem_reads(e, ids[k], clean[k], heard[k], 12345));
  }
  uint32_t stamp = 0;
  CHECK(le_engine_hold_read(e, ids[0], 0, 0, 0, 0, NULL, &stamp) ==
        LE_ERR_NOT_FOUND); /* the step gave way */
  g_mem_budget = MEM_PLENTY;
#undef OMEM_READ_ALL
  for (int i = 0; i < HELD; ++i) {
    CHECK(le_engine_hold_release(e, ids[i]) == LE_OK);
  }
  CHECK(e->hold_live == 0);
  /* What only the save still had goes once the callback is past it, and what
   * nothing uses with the next question for memory. */
  CHECK(e->own_retired != NULL);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(!le_mem_make_room(e, -1, 2 * MEM_PLENTY, LE_MEM_LAP));
  CHECK(e->own_retired == NULL && mem_own_held(e) == 0);
  CHECK(own_wrong(e) == NULL);
  atomic_store(&e->a_running, 0);
  mem_rig_close(e);

  /* A step the save still reads after its track was erased and its lanes were
   * changed is the hold's alone, and gives way for memory all the same. */
  e = omem_rig(LE_LOOPER_MODE_FREE, 1, 0);
  CHECK((ids[0] = le_engine_hold_image(e, 0, 0)) > 0);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  CHECK(le_engine_set_lane_count(e, 0, 2) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(mem_own_held(e) == 0 && e->holds[0].marks != NULL);
  CHECK(omem_reads_clean(e, ids[0], clean[0], 4321));
  g_mem_budget = 0;
  (void)le_mem_make_room(e, -1, 0, LE_MEM_LOOK);
  CHECK(le_engine_hold_read(e, ids[0], 0, 0, 0, 0, NULL, &stamp) ==
        LE_ERR_NOT_FOUND);
  CHECK(e->holds[0].marks == NULL);
  CHECK(le_engine_hold_release(e, ids[0]) == LE_OK);
  mem_rig_close(e);

  /* The device is opened at another rate while a save reads: all of it goes. */
  e = omem_rig(LE_LOOPER_MODE_FREE, 1, 1);
  for (int i = 0; i < 2; ++i) CHECK((ids[i] = le_engine_hold_image(e, 0, i)) > 0);
  CHECK(le_engine_configure(e, 48000, 1, 2, MEM_LOOP) == LE_OK);
  CHECK(e->own_retired == NULL && mem_own_held(e) == 0);
  for (int i = 0; i < 2; ++i) {
    CHECK(le_engine_hold_read(e, ids[i], 0, 0, 0, 0, NULL, &stamp) ==
          LE_ERR_NOT_FOUND);
    CHECK(le_engine_hold_release(e, ids[i]) == LE_OK);
  }
  mem_rig_close(e);
}

/* A save that is still busy with other images reads this one last. By then the
 * loop has been in a layer without buffers, was brought back by an Undo, which
 * gave it new ones, and has made room for another take. */
static void test_own_memory_held_until_read(void) {
  printf("test_own_memory_held_until_read\n");
  static float clean[OMEM_LEN], heard[2 * OMEM_LEN];
  for (int back = 0; back < 2; ++back) { /* a take over it as well, or not */
    le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 1);
    atomic_store(&e->a_running, 1);
    omem_export(e, clean);
    CHECK(le_engine_export_layer_heard(e, 0, 0, 0, heard, OMEM_LEN) ==
          OMEM_LEN);
    const int32_t id = le_engine_hold_image(e, 0, 0);
    CHECK(id > 0);
    omem_pass(e, OMEM_HEARD, 8192);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    if (back) omem_pass(e, OMEM_HEARD, 8192);
    CHECK(le_engine_clear(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2048, NULL);
    CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
    mem_rig_run(e, .3f, 2 * OMEM_LEN, NULL);
    CHECK(omem_press(e, OMEM_HEARD) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    int32_t read = 0;
    for (int32_t at = 0; at < OMEM_LEN; at += HOLD_BLOCK) {
      read += omem_reads(e, id, clean, heard, at);
    }
    CHECK(read == (OMEM_LEN + HOLD_BLOCK - 1) / HOLD_BLOCK);
    CHECK(le_engine_hold_release(e, id) == LE_OK);
    atomic_store(&e->a_running, 0);
    mem_rig_close(e);
  }
}

/* One step of the largest loop is kept free for the next take, with the memory a
 * pass over it needs for the loop. A cleared loop keeps nothing, whatever rate
 * it was recorded at: a new take takes its place. */
static void test_own_memory_kept_for_a_cleared_loop(void) {
  printf("test_own_memory_kept_for_a_cleared_loop\n");
  le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 0, 0);
  CHECK(le_take_step_bytes(e) == 2 * OMEM_BUFFER);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_EMPTY);
  CHECK(le_own_unwritable(e, 0, omem_live(e)));
  CHECK(le_take_step_bytes(e) == 0);
  /* Undo brings the loop back, and what a pass over it needs. */
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  CHECK(le_take_step_bytes(e) == 2 * OMEM_BUFFER);
  mem_rig_close(e);
}

static void run_own_memory_tests(void) {
  test_own_memory_kept_for_a_cleared_loop();
  test_own_memory_of_a_pass();
  test_own_memory_of_a_pass_after_an_undo();
  test_own_memory_of_a_layer_in_an_opened_slot();
  test_own_memory_of_a_joined_lane();
  test_own_memory_undo_under_a_waiting_press();
  test_own_memory_counts_an_image_once();
  test_own_memory_of_a_performance_copy();
  test_own_memory_held_recordings();
  test_own_memory_held_recording_pass_begins();
  test_own_memory_held_recording_attached();
  test_own_memory_held_images();
  test_own_memory_held_until_read();
}
