/* SEG-300: everything that needs memory as large as a loop gives up the oldest
 * Undo steps for it, and is refused only when none are left (engine_memory.h).
 * Included by test_engine_core.c after test_engine_take.h (uses the rig of
 * test_engine_memory.h and the helpers of test_engine_bounce.h and
 * test_engine_backing.h). */

enum {
  ASK_LEN = 2 * MEM_LOOP,
  ASK_DUB = 4096, /* an overdub: its step is as long as the loop all the same */
  ASK_STEPS = 6   /* enough for each request, with the newest step to spare */
};

typedef enum {
  ASK_DOUBLE,
  ASK_HALVE,
  ASK_LANE,
  ASK_EFFECTS,
  ASK_BOUNCE,
  ASK_RENDER,
  ASK_SAMPLE,
  ASK_DRUM,
  ASK_FILE,
  ASK_CASES
} ask_case;

/* Track 0 has a loop, track 1 a loop and [steps] Undo steps. */
static le_engine* ask_rig(int steps) {
  le_engine* e = mem_rig(MEM_PLENTY, 4 * ASK_LEN, 0);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  for (int c = 0; c < 2; ++c) {
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, c ? .2f : .1f, ASK_LEN, NULL);
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, 0.0f, ASK_DUB, NULL);
    CHECK(load_i32(&e->tracks[c].a_state) == LE_TRACK_PLAYING);
  }
  for (int i = 0; i < steps; ++i) {
    CHECK(le_engine_record(e, 1) == LE_OK);
    mem_rig_run(e, .01f, ASK_DUB, NULL);
    CHECK(le_engine_record(e, 1) == LE_OK);
    mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  }
  CHECK(e->tracks[1].undo_count == steps);
  return e;
}

/* From here on nothing is free: what no step uses is given back first. */
static void ask_full(le_engine* e) {
  mem_fill(e);
  CHECK(!le_mem_make_room(e, -1, 2 * MEM_PLENTY, LE_MEM_LAP));
  CHECK(e->steps_dropped == 0);
  g_mem_budget = 0;
  g_mem_budget = -le_mem_free(e);
  CHECK(le_mem_free(e) == 0);
}

typedef struct ask_file {
  int32_t rc;
  le_backing_buffer* buffer;
  atomic_int done;
} ask_file;

static void* ask_file_main(void* arg) {
  ask_file* f = (ask_file*)arg;
  f->rc = le_backing_decode_file(bk_path("ask.wav"), 48000, 0, 0, &f->buffer,
                                 NULL);
  atomic_store(&f->done, 1);
  return NULL;
}

/* An audio file is read on a thread of its own, while control polls. */
static int32_t ask_decode(le_engine* e, int poll) {
  enum { N = 40000 };
  static float pcm[2 * N];
  for (int i = 0; i < 2 * N; ++i) pcm[i] = .25f;
  bk_write_wav(bk_path("ask.wav"), 3, 32, 2, 48000, pcm, N, 0);
  ask_file f = {0};
  pthread_t th;
  CHECK(pthread_create(&th, NULL, ask_file_main, &f) == 0);
  while (!atomic_load(&f.done)) {
    if (poll) le_engine_drain_events(e);
    test_sleep_ms(1);
  }
  pthread_join(th, NULL);
  if (f.rc == LE_OK) {
    CHECK(le_backing_buffer_frames(f.buffer) == N);
    le_backing_buffer_free(f.buffer);
  } else {
    CHECK(f.buffer == NULL);
  }
  return f.rc;
}

static int32_t ask_do(le_engine* e, ask_case what, uint32_t job) {
  static float wave[100000];
  switch (what) {
    case ASK_DOUBLE:
    case ASK_HALVE: {
      uint64_t request;
      const int32_t rc = le_engine_edit_length(
          e, 0, what == ASK_DOUBLE ? LE_LENGTH_DOUBLE : LE_LENGTH_FIRST_HALF,
          &request);
      mem_rig_run(e, 0.0f, 1024, NULL);
      const int32_t len = load_i32(&e->tracks[0].lanes[0].a_len);
      CHECK(len == (rc != LE_OK          ? ASK_LEN
                    : what == ASK_DOUBLE ? 2 * ASK_LEN
                                         : ASK_LEN / 2));
      return rc;
    }
    case ASK_LANE: {
      le_mix_settings mix = bb_lanes(0, 2);
      mix.revision = 7;
      const int32_t rc = le_engine_set_mix(e, &mix);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(le_lanes_active(&e->tracks[0]) == (rc == LE_OK ? 2 : 1));
      return rc;
    }
    case ASK_EFFECTS: {
      const int32_t rc = le_engine_heard_attach(e, 0, 0);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(le_heard_any(e, 0, 0) == (rc == LE_OK));
      return rc;
    }
    case ASK_BOUNCE: {
      const le_mix_settings two = bb_lanes(2, 2);
      const int32_t rc = bb_bounce(e, job, 2, &two);
      CHECK(load_i32(&e->tracks[2].lanes[0].a_len) ==
            (rc == LE_OK ? ASK_LEN : 0));
      return rc;
    }
    case ASK_RENDER: {
      le_render_request q = rr_request(1, LE_RENDER_CUT);
      uint32_t id = 0;
      const int32_t rc = le_engine_render_begin(e, &q, &id);
      if (rc != LE_OK) return rc;
      drain(e);
      int32_t result;
      CHECK(rr_wait(e, id, &result) == LE_RENDER_DONE);
      return rc;
    }
    case ASK_SAMPLE: {
      float zone[LE_SAMPLER_ZONE_SETTINGS] = {0};
      CHECK(le_engine_begin_instrument_samples(e, 0, -1) == LE_OK);
      return le_engine_add_instrument_sample(e, 0, -1, zone, NULL, wave, 100000,
                                             1, 48000, NULL, 0, NULL);
    }
    case ASK_DRUM: {
      double zone[LE_PAD_SAMPLE_SETTINGS] = {0};
      CHECK(le_engine_begin_pad_samples(e, LE_INST_DEVICE_IMPULSE, 0, -1) ==
            LE_OK);
      return le_engine_add_pad_sample(e, LE_INST_DEVICE_IMPULSE, 0, -1, zone,
                                      NULL, wave, 100000, 1, 48000, NULL, 0);
    }
    case ASK_FILE:
      return ask_decode(e, 1);
    default:
      return LE_ERR_INVALID;
  }
}

static void test_ask_gives_up_the_oldest_steps(void) {
  printf("test_ask_gives_up_the_oldest_steps\n");
  static float before[ASK_LEN], after[ASK_LEN];
  for (int what = 0; what < ASK_CASES; ++what) {
    for (int k = 0; k < 2; ++k) {
      const int steps = k ? ASK_STEPS : 0;
      le_engine* e = ask_rig(steps);
      const uint32_t job = what == ASK_BOUNCE ? bb_render(e, 1) : 0;
      ask_full(e);
      le_track* t = &e->tracks[1];
      const int32_t newest = steps ? t->undo_stack[steps - 1].seq : 0;
      CHECK(le_engine_export_track(e, 1, before, ASK_LEN) == ASK_LEN);
      const int32_t rc = ask_do(e, (ask_case)what, job);
      if (rc != (k ? LE_OK : LE_ERR_CAPACITY)) {
        printf("  case %d with %d steps: %d\n", what, steps, rc);
      }
      CHECK(rc == (k ? LE_OK : LE_ERR_CAPACITY));
      CHECK((e->steps_dropped > 0) == (k != 0));
      CHECK(t->undo_count + (int)e->steps_dropped == steps);
      CHECK(!k || (t->undo_count > 0 &&
                   t->undo_stack[t->undo_count - 1].seq == newest));
      /* The other loop has all that was played on it. */
      CHECK(le_engine_export_track(e, 1, after, ASK_LEN) == ASK_LEN);
      CHECK(memcmp(before, after, sizeof(before)) == 0);
      mem_rig_close(e);
    }
  }
}

/* Without a control thread that polls, a file that does not fit is refused, and
 * the next one is answered as ever. */
static void test_ask_does_not_wait_for_ever(void) {
  printf("test_ask_does_not_wait_for_ever\n");
  le_engine* e = ask_rig(ASK_STEPS);
  ask_full(e);
  CHECK(ask_decode(e, 0) == LE_ERR_CAPACITY);
  le_engine_drain_events(e);
  CHECK(e->steps_dropped == 0); /* the request was withdrawn */
  CHECK(ask_decode(e, 1) == LE_OK);
  CHECK(e->steps_dropped > 0);
  mem_rig_close(e);
}

/* What an Undo brings back is copied for the performance that records. The
 * copy may take old steps, but not the one that comes back, and nothing of its
 * own track. */
static void test_ask_of_a_performance_copy(void) {
  printf("test_ask_of_a_performance_copy\n");
  static float want[ASK_LEN], got[ASK_LEN];
  for (int k = 0; k < 2; ++k) {
    const int own = 2; /* track 0's steps */
    le_engine* e = ask_rig(k ? ASK_STEPS : 0);
    CHECK(le_engine_export_track(e, 0, want, ASK_LEN) == ASK_LEN);
    for (int i = 0; i < own; ++i) {
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, .01f, ASK_DUB, NULL);
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, ASK_LEN, NULL);
    }
    CHECK(perf_arm_dir(e, render_test_dir("memory-copy")) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    ask_full(e);
    for (int i = 0; i < own; ++i) {
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
    }
    const uint32_t lost =
        atomic_load_explicit(&e->a_perf_layer_overruns, memory_order_relaxed);
    CHECK(k ? lost == 0 : lost > 0);
    CHECK((e->steps_dropped > 0) == (k != 0));
    CHECK(e->tracks[0].undo_count == 0 && e->tracks[0].redo_count == own);
    CHECK(le_engine_export_track(e, 0, got, ASK_LEN) == ASK_LEN);
    CHECK(memcmp(want, got, sizeof(got)) == 0);
    CHECK(le_perf_disarm(e) == LE_OK);
    mem_rig_close(e);
  }
}

/* An overdub without the memory for its first step says so. On a track that
 * takes no overdub the reason is another, and no step goes for its effects. */
static void test_ask_of_an_overdub(void) {
  printf("test_ask_of_an_overdub\n");
  le_engine* e = ask_rig(0);
  /* As right after an overdub: the buffer kept ready for the next is gone. */
  le_lane_spares* sp = &e->spares[0][0];
  mem_fill(e);
  le_free_audio_buffer(e, sp->standby);
  sp->standby = NULL;
  ask_full(e);
  CHECK(mem_record_heard(e, 0) == LE_ERR_CAPACITY);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  CHECK(le_engine_heard_attach(e, 0, 0) == LE_ERR_CAPACITY);
  mem_rig_close(e);

  e = ask_rig(ASK_STEPS);
  uint64_t id = 0;
  CHECK(le_engine_toggle_reverse(e, 0, &id) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  ask_full(e);
  CHECK(le_engine_heard_attach(e, 0, 0) == LE_ERR_REVERSED);
  CHECK(mem_record_heard(e, 0) == LE_ERR_REVERSED);
  CHECK(e->steps_dropped == 0 && e->tracks[1].undo_count == ASK_STEPS);
  mem_rig_close(e);
}

/* A first take that closed on its beat has the take as pressed for its first
 * Undo step. Without the memory for that the loop stands without it. */
static void test_ask_of_a_snapped_take(void) {
  printf("test_ask_of_a_snapped_take\n");
  int32_t press = 0;
  le_engine* e = snap_close(150 * 48, 0, 0, 1, 48000 / 100 + 64, &press);
  le_track* t = &e->tracks[0];
  const int32_t len = load_i32(&t->lanes[0].a_len);
  CHECK(t->undo_count == 1 && len == 4 * 48000);
  le_test_mem_available_hook = mem_avail_fixed;
  for (int room = 0; room < 2; ++room) {
    t->undo_count = 0;
    e->snap_rec_seen -= 1; /* the close is reported once more */
    g_mem_avail = LE_MEM_RESERVE_BYTES + (room ? MEM_PLENTY : 0);
    le_engine_drain_events(e);
    CHECK(e->snap_rec_seen == atomic_load(&e->a_snap_rec_seq));
    CHECK(t->undo_count == room);
    CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
    CHECK(load_i32(&t->lanes[0].a_len) == len);
  }
  le_test_mem_available_hook = test_mem_unknown;
  le_engine_destroy(e);
}

/* What the cache holds past the part the reserve covers. A Transpose takes old
 * steps for it, and is refused without any. A print takes none, and is made once
 * there is room. */
static void test_ask_of_the_cache(void) {
  printf("test_ask_of_the_cache\n");
  for (int k = 0; k < 3; ++k) {
    const int steps = k ? ASK_STEPS : 0, print = k == 2;
    uint64_t id;
    le_lane_cache_info i;
    le_engine* e = ask_rig(steps);
    le_test_cache_cap = 0; /* the reserve covers none of it */
    CHECK(le_engine_set_fx_cache_cap(e, MEM_PLENTY) == LE_OK);
    ask_full(e);
    if (print) {
      CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 1) == LE_OK);
      CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DRIVE) == LE_OK);
    } else {
      CHECK(le_engine_install_transpose(e, 0, 5, &id) == LE_OK);
    }
    for (int n = 0; n < 200; ++n) {
      mem_rig_run(e, 0.0f, 256, NULL);
      test_sleep_ms(1);
    }
    if (print) {
      le_engine_get_lane_cache(e, 0, 0, &i);
      CHECK(i.state == LE_CACHE_LIVE && e->steps_dropped == 0);
      g_mem_budget += MEM_PLENTY;
      for (int n = 0; n < 4000 && i.state != LE_CACHE_CACHED; ++n) {
        mem_rig_run(e, 0.0f, 256, NULL);
        test_sleep_ms(1);
        le_engine_get_lane_cache(e, 0, 0, &i);
      }
      CHECK(i.state == LE_CACHE_CACHED && e->steps_dropped == 0);
    } else {
      for (int n = 0; k && n < 4000 && tp_effective(e, 0) != 5; ++n) {
        mem_rig_run(e, 0.0f, 256, NULL);
        test_sleep_ms(1);
      }
      le_engine_get_transpose_cache(e, 0, &i);
      CHECK(tp_effective(e, 0) == (k ? 5 : 0));
      CHECK(k || (i.state == LE_CACHE_GAVE_UP &&
                  i.reason == LE_CACHE_REASON_BUDGET));
      CHECK((e->steps_dropped > 0) == (k != 0));
      CHECK(e->tracks[1].undo_count >= (k ? 1 : 0));
    }
    le_test_cache_cap = LE_CACHE_DEFAULT_CAP_BYTES;
    mem_rig_close(e);
  }
}

static void run_memory_ask_tests(void) {
  test_ask_of_the_cache();
  test_ask_of_an_overdub();
  test_ask_of_a_snapped_take();
  test_ask_gives_up_the_oldest_steps();
  test_ask_does_not_wait_for_ever();
  test_ask_of_a_performance_copy();
}
