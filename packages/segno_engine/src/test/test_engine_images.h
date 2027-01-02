/* A performance's loop images are written from the engine's memory, by a thread
 * of their own (SEG-327): whatever the player does while one is being written,
 * and however far the writer is behind, the files hold what they would have. */

#include "engine_own_ahead.h"

#define IMG_LEN 10000 /* five blocks of the writer, on two lanes */

static uint32_t g_img_rand;

/* [frames] of noise on both inputs, with the control side's poll after every
 * block. It runs ahead of the clock, so it lets the drain follow. */
static void img_run(le_engine* e, int frames) {
  float in[2 * 256], out[2 * 256];
  for (; frames > 0; frames -= 256) {
    const int n = frames < 256 ? frames : 256;
    for (int i = 0; i < 2 * n; ++i) {
      g_img_rand = g_img_rand * 1664525u + 1013904223u;
      in[i] = (float)(g_img_rand >> 16) / 655360.0f;
    }
    /* The inputs' too: the drain empties them after the master's. */
    const le_audio_ring* rings[] = {
        &e->perf.master_ring, &e->perf.monitor_ring[0], &e->perf.monitor_ring[1],
        &e->perf_raw_ring[0], &e->perf_raw_ring[1]};
    for (int r = 0; r < 5; ++r) {
      const le_audio_ring* ring = rings[r];
      while (e->perf.drain != NULL &&
             ((atomic_load(&ring->tail) - atomic_load(&ring->head)) &
              ring->mask) > ring->capacity / 2) {
        test_sleep_ms(1);
      }
    }
    le_engine_process(e, out, in, (uint32_t)n);
    le_engine_drain_events(e);
  }
}

static void img_press(le_engine* e, int32_t ch, int frames) {
  int32_t rc = LE_ERR_NOT_READY;
  for (int i = 0; i < 100 && rc == LE_ERR_NOT_READY; ++i) {
    rc = le_engine_record(e, ch); /* or what came before is not settled yet */
    if (rc == LE_ERR_NOT_READY) img_run(e, 256);
  }
  CHECK(rc == LE_OK);
  img_run(e, frames);
}

static void* img_release(void* arg) {
  test_sleep_ms(60);
  atomic_store(&((image_gate*)arg)->release, 1);
  return NULL;
}

/* A track of two lanes that plays IMG_LEN frames: recorded here, recorded with
 * a heard image, or recorded at a rate of its own. */
enum { IMG_PLAIN, IMG_HEARD, IMG_OWN, IMG_TAKES };

static le_engine* img_rig(int take) {
  g_img_rand = 327u;
  le_test_heard_force = take == IMG_HEARD ? 2 : 0;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 2, 2, 4 * IMG_LEN) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  CHECK(le_engine_set_lane_count(e, 0, 2) == LE_OK);
  drain(e);
  if (take == IMG_OWN) {
    enum { RECORDED = IMG_LEN / 2 };
    static float pcm[2][RECORDED];
    for (int l = 0; l < 2; ++l) {
      for (int i = 0; i < RECORDED; ++i) {
        pcm[l][i] = own_audio(0, l, 0, i, RECORDED);
      }
    }
    le_own_source src = own_source(pcm[0], RECORDED, 24000, IMG_LEN);
    src.lanes = 2;
    src.pcm[1] = pcm[1];
    CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
    CHECK(finalize_layer_history(e, 0, 0, 0, IMG_LEN) == LE_OK);
    CHECK(le_engine_commit_session(e, 0, 0) == LE_OK);
    drain(e);
    CHECK(le_engine_play(e, 0) == LE_OK);
    img_run(e, 512);
  } else {
    img_press(e, 0, IMG_LEN);
    img_press(e, 0, 512);
  }
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  return e;
}

static void img_disarm(le_engine* e, image_gate* gate) {
  pthread_t release;
  const int held = gate != NULL && !atomic_load(&gate->release);
  if (held) CHECK(pthread_create(&release, NULL, img_release, gate) == 0);
  CHECK(le_perf_disarm(e) == LE_OK); /* waits for every file */
  CHECK(e->perf.images == NULL);
  for (int s = 0; s < LE_POOL_SLOTS; ++s) CHECK(e->tracks[0].held[s] == 0);
  if (held) CHECK(pthread_join(release, NULL) == 0);
  le_perf_drain_set_image_hook_for_test(NULL, NULL);
}

/* Everything that replaces a loop or a step, one after another, as fast as the
 * callback follows. With [gate] the writer stands still somewhere in it. */
static void img_play(int take, const char* dir, image_gate* gate) {
  le_engine* e = img_rig(take);
  if (gate != NULL) le_perf_drain_set_image_hook_for_test(image_hold, gate);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3 * IMG_LEN + 700); /* three laps, and a part of one */
  img_press(e, 0, IMG_LEN);
  if (gate != NULL) CHECK(image_wait_held(gate));
  CHECK(le_engine_undo(e, 0) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, IMG_LEN / 2); /* over the loop that is being written */
  img_press(e, 0, IMG_LEN);
  for (int i = 0; i < 3; ++i) {
    CHECK((i < 2 ? le_engine_undo(e, 0) : le_engine_redo(e, 0)) == LE_OK);
    img_run(e, 256);
  }
  uint64_t id = 0;
  CHECK(le_engine_edit_length(e, 0, 0, &id) == LE_OK);
  img_run(e, 512);
  img_press(e, 0, IMG_LEN / 2);
  img_press(e, 0, 2 * IMG_LEN);
  for (int i = 0; i < 2; ++i) { /* the overdub, then the edit */
    CHECK(le_engine_undo(e, 0) == LE_OK);
    img_run(e, 256);
  }
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  img_run(e, 256);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, IMG_LEN / 3);
  img_press(e, 0, IMG_LEN);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  img_press(e, 0, IMG_LEN); /* a new take at once */
  img_press(e, 0, 512);
  img_press(e, 0, 2 * IMG_LEN);
  img_press(e, 0, IMG_LEN);
  img_press(e, 1, IMG_LEN); /* a second track, and a bounce over it */
  img_press(e, 1, 512);
  const le_mix_settings two = bb_lanes(1, 2);
  CHECK(bb_bounce(e, bb_render(e, 1u), 1, &two) == LE_OK);
  img_run(e, IMG_LEN);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  img_press(e, 0, IMG_LEN);
  img_press(e, 0, 256);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  img_disarm(e, gate);
  le_engine_destroy(e);
  le_test_heard_force = 0;
}

/* The images that the sidecar in [dir] lists and the master, one after another
 * in [got]. Returns how many bytes they have. */
static size_t img_files(const char* dir, unsigned char* got, size_t cap,
                        int* files) {
  static char json[1 << 20];
  char path[900];
  size_t at = 0;
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
  CHECK(strstr(json, "\"stopped_early\"") == NULL);
  CHECK(strstr(json, "\"layers_dropped\"") == NULL);
  *files = count_layer_entries_for_test(json);
  char name[64];
  for (int i = 0; i <= *files; ++i) {
    if (i == *files) {
      snprintf(name, sizeof(name), "master-001.wav");
    } else {
      CHECK(nth_layer_filename_for_test(json, i, name, sizeof(name)));
    }
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    const int n = read_binary_file_for_test(path, got + at, cap - at);
    CHECK(n > 0);
    if (n > 0) at += (size_t)n;
  }
  CHECK(at < cap);
  return at;
}

static void test_images_are_the_same_however_slow_the_writer(void) {
  printf("test_images_are_the_same_however_slow_the_writer\n");
  enum { CAP = 32 << 20 };
  unsigned char* want = malloc(CAP);
  unsigned char* got = malloc(CAP);
  for (int take = 0; take < IMG_TAKES; ++take) {
    char dir[700];
    snprintf(dir, sizeof(dir), "%s", render_test_dir("images-free"));
    img_play(take, dir, NULL);
    int files = 0;
    const size_t bytes = img_files(dir, want, CAP, &files);
    printf("  take %d: %d images, %zu bytes\n", take, files, bytes);
    CHECK(files > 15);
    static const int passes[] = {0, 2, 7, 13, 22};
    for (int k = 0; k < 5; ++k) {
      image_gate gate = {.pass = passes[k]};
      snprintf(dir, sizeof(dir), "%s", render_test_dir("images-held"));
      img_play(take, dir, &gate);
      int held_files = 0;
      CHECK(img_files(dir, got, CAP, &held_files) == bytes);
      CHECK(held_files == files);
      CHECK(memcmp(want, got, bytes) == 0);
    }
  }
  free(want);
  free(got);
}

/* What plays a loop at a rate of its own ahead of its play head and from copies
 * of it is not what its files are written from: they are the same with either,
 * and with both as they run in the app. */
static void test_images_beside_converted_copies(void) {
  printf("test_images_beside_converted_copies\n");
  enum { CAP = 32 << 20 };
  static const int how[][2] = {{0, 0}, {1, 0}, {0, 1}, {1, 1}, {2, 2}};
  unsigned char* want = malloc(CAP);
  unsigned char* got = malloc(CAP);
  size_t bytes = 0;
  int files = 0;
  for (int k = 0; k < 5; ++k) {
    for (int held = 0; held < (k == 0 ? 1 : 3); ++held) {
      image_gate gate = {.pass = held == 1 ? 3 : 13};
      char dir[700];
      snprintf(dir, sizeof(dir), "%s", render_test_dir("images-converted"));
      le_test_own_ahead = how[k][0];
      le_test_own_copies = how[k][1];
      img_play(IMG_OWN, dir, held ? &gate : NULL);
      le_test_own_ahead = le_test_own_copies = 0;
      int n = 0;
      const size_t size = img_files(dir, k == 0 ? want : got, CAP, &n);
      if (k == 0) {
        bytes = size;
        files = n;
        continue;
      }
      CHECK(size == bytes && n == files);
      CHECK(memcmp(want, got, bytes) == 0);
    }
  }
  free(want);
  free(got);
}

/* Track 0's loop as its file has it: the clean take, then the heard image. */
static int32_t img_loop_file(le_engine* e, int heard, float* out) {
  const int32_t slot = omem_live(e);
  CHECK(le_slot_read(e, 0, 0, slot, -1, 0, OMEM_LEN, out, 1));
  for (int p = 0; heard && p < LE_HEARD_PLANES; ++p) {
    CHECK(le_slot_read(e, 0, 0, slot, p, 0, OMEM_LEN, out + OMEM_LEN + p,
                       LE_HEARD_PLANES));
  }
  return OMEM_LEN * (heard ? 1 + LE_HEARD_PLANES : 1);
}

/* The copy of a loop at a rate of its own goes back for memory, or is completed
 * so that the track lets go of the image, while the writer stands still in the
 * loop; then a press. The file is as long as the loop is here, and holds it. */
static void test_image_outlives_the_converted_copy(void) {
  printf("test_image_outlives_the_converted_copy\n");
  enum { GIVEN_BACK, COMPLETED, WAYS };
  enum { NOTHING, UNDO, RECORD, CLEAR, PRESSES };
  static float want[3 * OMEM_LEN], got[3 * OMEM_LEN + 1];
  for (int at = 0; at < WAYS * PRESSES * 2; ++at) {
    const int way = at % WAYS, press = at / WAYS % PRESSES;
    const int heard = at / WAYS / PRESSES;
    const int how = heard ? OMEM_HEARD : OMEM_IMAGE;
    le_engine* e = omem_rig(LE_LOOPER_MODE_FREE, 2, heard);
    g_mem_budget = COPY_ROOM;
    le_test_own_ahead = 1;
    if (way == COMPLETED) { /* Undo brings a loop that is partly converted */
      omem_pass(e, how, 8192);
      omem_pass(e, how, 8192);
    }
    const char* dir = render_test_dir("images-copy");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    image_gate gate = {.pass = 2};
    le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    CHECK(image_wait_held(&gate));
    const le_staged_layer* y = e->perf.images;
    CHECK(y != NULL && y->kind == 1 && y->frame_count == OMEM_LEN);
    const uint32_t id = y->restore_id;
    const int32_t samples = img_loop_file(e, heard, want);

    le_test_own_copies = 1;
    mem_rig_run(e, 0.0f, 2 * OMEM_LEN, NULL);
    if (way == GIVEN_BACK) {
      CHECK(copy_plays(e));
      g_mem_budget = mem_held(e) + LE_OWN_COPY_GIVE_BYTES - 1;
      mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
      CHECK(le_own_copy_lent(e) == 0 && !copy_own(e)->resident);
      g_mem_budget = COPY_ROOM;
    } else {
      CHECK(copy_own(e) == NULL);
    }
    if (press == UNDO) CHECK(le_engine_undo(e, 0) == LE_OK);
    if (press == RECORD) omem_pass(e, how, 8192);
    if (press == CLEAR) {
      CHECK(le_engine_clear(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(omem_press(e, how) == LE_OK);
      mem_rig_run(e, .1f, 8192, NULL);
      CHECK(omem_press(e, how) == LE_OK);
    }
    mem_rig_run(e, 0.0f, OMEM_LEN, NULL);
    CHECK(!atomic_load(&gate.release));
    img_disarm(e, &gate);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    char path[800];
    snprintf(path, sizeof(path), "%s/restore-0-%u.pcm", dir, id);
    const int n =
        read_binary_file_for_test(path, (unsigned char*)got, sizeof(got));
    CHECK(n == samples * (int)sizeof(float));
    const int same = memcmp(want, got, (size_t)samples * sizeof(float)) == 0;
    if (!same) printf("  way %d, press %d, heard %d\n", way, press, heard);
    CHECK(same);
    le_test_own_ahead = 0;
    copy_rig_close(e);
  }
}

/* The take goes on for longer than the rings hold while an image stands still:
 * nothing of it is lost, and Stop waits for the image. */
static void test_images_do_not_hold_the_take_back(void) {
  printf("test_images_do_not_hold_the_take_back\n");
  le_engine* e = img_rig(IMG_PLAIN);
  image_gate gate = {.pass = 1};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  const char* dir = render_test_dir("images-behind");
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 512);
  img_press(e, 0, IMG_LEN);
  CHECK(image_wait_held(&gate));
  const int ring = 48000 * atomic_load(&e->a_perf_ring_seconds);
  for (int i = 0; i < 6; ++i) { /* half of a ring at a time */
    img_run(e, ring / 2);
    CHECK(perf_wait_flushed(
        dir, (unsigned long long)atomic_load(&e->a_perf_frames)));
  }
  CHECK(!atomic_load(&gate.release));
  img_disarm(e, &gate);
  CHECK(atomic_load(&e->a_perf_zero_filled_frames) == 0);
  static unsigned char got[8 << 20];
  int files = 0;
  (void)img_files(dir, got, sizeof(got), &files);
  CHECK(files >= 1);
  le_engine_destroy(e);
}

/* More images wait than a track has slots. Each slot is given out again with
 * other buffers, so Undo keeps its steps and nothing is copied or lost. */
static void test_images_outnumber_the_slots(void) {
  printf("test_images_outnumber_the_slots\n");
  enum { PASSES = LE_POOL_SLOTS + 60 };
  le_engine* e = make_configured_engine();
  float out[64];
  const char* dir = render_test_dir("images-many");
  image_gate gate = {.pass = 0};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  record_base_loop(e, 1.0f);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int pass = 0; pass < PASSES; ++pass) {
    process_const(e, 0.5f, LOOP_N, out);
    le_engine_drain_events(e);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  settle_dub(e);
  le_engine_drain_events(e);
  CHECK(image_wait_held(&gate));
  CHECK(e->tracks[0].undo_count > LE_POOL_SLOTS / 2);
  check_content(e, 1.0f + 0.5f * PASSES);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  img_disarm(e, &gate);
  static char json[1 << 20];
  char path[800], name[64];
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
  CHECK(count_layer_entries_for_test(json) >= PASSES);
  for (int i = 0; i < PASSES; ++i) {
    float pcm[LOOP_N];
    CHECK(nth_layer_filename_for_test(json, i, name, sizeof(name)));
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    CHECK(read_binary_file_for_test(path, (unsigned char*)pcm, sizeof(pcm)) ==
          sizeof(pcm));
    for (int k = 0; k < LOOP_N; ++k) CHECK(pcm[k] == 1.0f + 0.5f * (float)i);
  }
  le_engine_destroy(e);
}

/* Record over the loop that is being written takes a copy of what is not
 * written yet, and only then. Without the memory for it the image is lost and
 * counted, its file goes, and the player gets the overdub all the same. */
static void test_image_is_copied_before_the_callback_writes(void) {
  printf("test_image_is_copied_before_the_callback_writes\n");
  static float want[ASK_LEN], got[ASK_LEN];
  for (int room = 0; room < 2; ++room) {
    le_engine* e = ask_rig(0);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .01f, ASK_DUB, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, ASK_LEN, NULL);
    image_gate gate = {.pass = 2};
    le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    const char* dir = render_test_dir("images-copy");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    mem_rig_run(e, 0.0f, 1024, NULL);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 4096, NULL);
    CHECK(image_wait_held(&gate));
    CHECK(le_engine_export_track(e, 0, want, ASK_LEN) == ASK_LEN);
    ask_full(e);
    g_mem_budget += room * 2 * ASK_LEN * (int64_t)sizeof(float);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .05f, ASK_DUB, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, ASK_LEN, NULL);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == (room ? 0u : 1u));
    CHECK(le_engine_export_track(e, 0, got, ASK_LEN) == ASK_LEN);
    CHECK(memcmp(want, got, sizeof(got)) != 0);
    img_disarm(e, &gate);
    static char json[65536];
    char path[800], name[64] = "";
    snprintf(path, sizeof(path), "%s/performance.json", dir);
    CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
    /* The overdub's step, the loop at Stop, and what the Undo brought back. */
    CHECK(count_layer_entries_for_test(json) == 2 + room);
    CHECK((strstr(json, "\"layer_overruns\": 1") != NULL) == !room);
    const char* at = strstr(json, "\"filename\": \"restore-0-");
    CHECK((at != NULL) == room);
    if (at != NULL) {
      CHECK(sscanf(at + strlen("\"filename\": \""), "%63[^\"]", name) == 1);
      snprintf(path, sizeof(path), "%s/%s", dir, name);
      CHECK(read_binary_file_for_test(path, (unsigned char*)got,
                                      sizeof(got)) == sizeof(got));
      CHECK(memcmp(want, got, sizeof(got)) == 0);
    }
    mem_rig_close(e);
  }
}

static int64_t img_no_copy(void) {
  return g_mem_rig->mem_copying ? 0 : INT64_MAX;
}

/* Clear, then a new take, while the loop with its heard image is written: the
 * image gets the buffers it reads, and the take others. Nothing is copied, so
 * nothing is lost where there is no memory for a copy. */
static void test_record_after_clear_copies_no_image(void) {
  printf("test_record_after_clear_copies_no_image\n");
  le_engine* e = img_rig(IMG_HEARD);
  CHECK(perf_arm_dir(e, render_test_dir("images-clear")) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, IMG_LEN);
  image_gate gate = {.pass = 4};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(image_wait_held(&gate));
  const le_staged_layer* y = e->perf.images;
  CHECK(y != NULL && y->kind == 1 && y->heard_mask == 3u);
  const le_staged_layer was = *y;
  img_run(e, 256);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  img_run(e, 512);
  g_mem_rig = e;
  le_test_mem_available_hook = img_no_copy;
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  CHECK(memcmp(was.buf, y->buf, sizeof(was.buf)) == 0);
  for (int l = 0; l < 2; ++l) {
    const int32_t live = load_i32(&e->tracks[0].lanes[l].a_live);
    float* now[LE_IMAGE_BUFFERS];
    CHECK(le_lane_slot_buffers(e, 0, l, live, now) == LE_IMAGE_BUFFERS);
    for (int b = 0; b < LE_IMAGE_BUFFERS; ++b) CHECK(now[b] != was.buf[l][b]);
  }
  le_test_mem_available_hook = test_mem_unknown;
  g_mem_rig = NULL;
  img_run(e, IMG_LEN);
  img_disarm(e, &gate);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  le_engine_destroy(e);
  le_test_heard_force = 0;
}

static int64_t img_no_memory(void) { return 0; }

/* A loop of a session goes into the slot of a loop that is being written: the
 * file keeps the buffers, and nothing is copied, for which there is no memory.
 * They go with the file, although nobody presses anything after it. */
static void test_image_keeps_its_slot_from_an_import(void) {
  printf("test_image_keeps_its_slot_from_an_import\n");
  static float want[2 * IMG_LEN], got[2 * IMG_LEN + 1], other[IMG_LEN];
  for (int i = 0; i < IMG_LEN; ++i) other[i] = 9.0f;
  le_engine* e = img_rig(IMG_PLAIN);
  le_track* t = &e->tracks[0];
  const char* dir = render_test_dir("images-import");
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, IMG_LEN);
  image_gate gate = {.pass = 2};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(image_wait_held(&gate));
  const le_staged_layer* y = e->perf.images;
  while (y != NULL && y->kind != 1) y = y->next;
  CHECK(y != NULL);
  const uint32_t id = y->restore_id;
  img_run(e, 256);
  const int32_t live = load_i32(&t->lanes[0].a_live);
  for (int l = 0; l < 2; ++l) {
    for (int i = 0; i < IMG_LEN; ++i) want[2 * i + l] = t->lanes[l].pool[live][i];
  }
  CHECK(le_engine_clear(e, 0) == LE_OK);
  img_run(e, 512);
  le_test_mem_available_hook = img_no_memory;
  for (int l = 0; l < 2; ++l) {
    CHECK(le_engine_import_layer(e, 0, l, live, other, IMG_LEN) == LE_OK);
  }
  le_test_mem_available_hook = test_mem_unknown;
  for (int l = 0; l < 2; ++l) CHECK(t->lanes[l].pool[live][IMG_LEN - 1] == 9.0f);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  img_disarm(e, &gate);
  CHECK(e->retired_count > 0);
  img_run(e, 512);
  CHECK(e->retired_count == 0);
  char path[800];
  snprintf(path, sizeof(path), "%s/restore-0-%u.pcm", dir, id);
  CHECK(read_binary_file_for_test(path, (unsigned char*)got, sizeof(got)) ==
        sizeof(want));
  CHECK(memcmp(want, got, sizeof(want)) == 0);
  le_engine_destroy(e);
}

static le_engine* g_over_copy;

/* The callback takes the Record as the copy begins. */
static int64_t img_record_as_copied(void) {
  le_engine* const e = g_over_copy;
  if (e != NULL && e->mem_copying) {
    float in[2 * 256], out[2 * 256];
    for (int i = 0; i < 2 * 256; ++i) in[i] = .25f;
    g_over_copy = NULL;
    for (int i = 0; i < 4; ++i) le_engine_process(e, out, in, 256);
  }
  return INT64_MAX;
}

/* Undo empties the track with a Record still to be taken: what the track played
 * goes to a file. Where the overdub begins before that is copied, there is none,
 * and not one with some of the overdub in it. */
static void test_played_image_has_no_overdub_in_it(void) {
  printf("test_played_image_has_no_overdub_in_it\n");
  for (int over = 0; over < 2; ++over) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 2, 2, 4 * IMG_LEN) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    drain(e);
    CHECK(perf_arm_dir(e, render_test_dir("images-played")) == LE_OK);
    img_run(e, 256);
    img_press(e, 0, IMG_LEN);
    img_press(e, 0, 512);
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
    image_gate gate = {.pass = 0};
    le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    CHECK(le_engine_record(e, 0) == LE_OK);
    if (over) g_over_copy = e;
    le_test_mem_available_hook = img_record_as_copied;
    CHECK(le_engine_undo(e, 0) == LE_OK);
    le_test_mem_available_hook = test_mem_unknown;
    CHECK(g_over_copy == NULL); /* it came to that */
    int played = 0;
    for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
      played += y->kind == 2;
    }
    CHECK(played == !over);
    img_run(e, 512);
    img_disarm(e, &gate);
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* A Peel while the callback has still to take a Record press: the overdub goes
 * over the image that the Peel brought back, which is written to its file as it
 * came back. */
static void test_image_under_a_record_on_its_way(void) {
  printf("test_image_under_a_record_on_its_way\n");
  static float want[ASK_LEN], got[ASK_LEN];
  le_engine* e = ask_rig(0);
  CHECK(le_engine_export_track(e, 0, want, ASK_LEN) == ASK_LEN);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .01f, ASK_DUB, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  image_gate gate = {.pass = 0};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  const char* dir = render_test_dir("images-ahead");
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_peel(e, 0) == LE_OK);
  mem_rig_run(e, .05f, ASK_DUB, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  CHECK(le_engine_export_track(e, 0, got, ASK_LEN) == ASK_LEN);
  CHECK(memcmp(want, got, sizeof(got)) != 0);
  img_disarm(e, &gate);
  char path[800];
  snprintf(path, sizeof(path), "%s/restore-0-1.pcm", dir);
  CHECK(read_binary_file_for_test(path, (unsigned char*)got, sizeof(got)) ==
        sizeof(got));
  CHECK(memcmp(want, got, sizeof(got)) == 0);
  mem_rig_close(e);
}

/* What goes wrong on the drive while an image is written ends the take as
 * WRITE_FAILED, and Stop comes back: a full drive, and one that was pulled.
 * The loop plays on, and a new take starts at once. */
static void test_image_write_failure_ends_the_take(void) {
  printf("test_image_write_failure_ends_the_take\n");
  for (int pulled = 0; pulled < 2; ++pulled) {
    le_engine* e = img_rig(IMG_PLAIN);
    image_gate gate = {.pass = pulled ? 0 : 1};
    le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    char dir[700], away[720];
    snprintf(dir, sizeof(dir), "%s", render_test_dir("images-failed"));
    snprintf(away, sizeof(away), "%s-away", dir);
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    img_run(e, 256);
    img_press(e, 0, 512);
    if (pulled) { /* before the drain opens the image's file */
      CHECK(rename(dir, away) == 0);
    }
    img_press(e, 0, IMG_LEN);
    if (!pulled) {
      CHECK(image_wait_held(&gate));
      le_perf_drain_set_write_budget_for_test(0);
    }
    atomic_store(&gate.release, 1);
    CHECK(poll_drain_self_stopped_for_test(e->perf.drain, 10000));
    le_snapshot s;
    le_engine_get_snapshot(e, &s);
    CHECK(s.perf_stop_reason == LE_PERF_STOP_WRITE_FAILED);
    CHECK(le_engine_undo(e, 0) == LE_OK); /* nothing is staged any more */
    img_run(e, 256);
    for (int i = 0; i < 2000 && e->perf.images != NULL; ++i) {
      test_sleep_ms(1); /* until the drain's thread is over */
      le_engine_drain_events(e);
    }
    CHECK(e->perf.images == NULL);
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
    img_disarm(e, NULL);
    le_perf_drain_set_write_budget_for_test(-1);
    if (pulled) CHECK(rename(away, dir) == 0);
    CHECK(perf_arm_dir(e, render_test_dir("images-after")) == LE_OK);
    img_run(e, 256);
    img_press(e, 0, 512);
    img_press(e, 0, IMG_LEN);
    img_disarm(e, NULL);
    static unsigned char got[1 << 20];
    int files = 0;
    (void)img_files(render_test_dir("images-after"), got, sizeof(got), &files);
    CHECK(files >= 1);
    le_engine_destroy(e);
  }
}

/* The drive does not take the sync in the middle of a long image: no checkpoint
 * and no sidecar names the file, and the take ends there. */
static void test_image_failed_sync_ends_the_take(void) {
  printf("test_image_failed_sync_ends_the_take\n");
  enum { FRAMES = 5 << 20 }; /* 20 MB */
  for (int fails = 0; fails < 2; ++fails) {
    le_engine* e = make_configured_engine();
    image_gate gate = {.pass = 1};
    le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    char dir[700], path[800], away[820];
    snprintf(dir, sizeof(dir), "%s", render_test_dir(fails ? "images-sync-fails" : "images-sync"));
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    drain(e);
    CHECK(cp_stage(e, 0, 0, 1, FRAMES, 0) == 1);
    CHECK(image_wait_held(&gate));
    snprintf(path, sizeof(path), "%s/layer-0-4800-1.pcm", dir);
    snprintf(away, sizeof(away), "%s-away", path);
    /* Its writes go on, and the sync does not find it. */
    if (fails) CHECK(rename(path, away) == 0);
    atomic_store(&gate.release, 1);
    if (fails) {
      CHECK(poll_drain_self_stopped_for_test(e->perf.drain, 20000));
      le_snapshot s;
      le_engine_get_snapshot(e, &s);
      CHECK(s.perf_stop_reason == LE_PERF_STOP_WRITE_FAILED);
    }
    CHECK(le_perf_disarm(e) == LE_OK);
    le_perf_drain_set_image_hook_for_test(NULL, NULL);
    static char json[65536];
    snprintf(path, sizeof(path), "%s/performance.json", dir);
    CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
    CHECK((strstr(json, "layer-0-4800-1.pcm") == NULL) == fails);
    CHECK(strstr(cp_newest_text(dir), "layer-0-4800-1.pcm") == NULL || !fails);
    le_engine_destroy(e);
  }
}

/* The engine is reconfigured, or destroyed, while an image is being written:
 * both wait for the file, which is whole. */
static void test_image_survives_the_engine(void) {
  printf("test_image_survives_the_engine\n");
  static unsigned char want[1 << 20], got[1 << 20];
  size_t bytes = 0;
  for (int how = 0; how < 3; ++how) { /* Stop, a device change, closing */
    le_engine* e = img_rig(IMG_HEARD);
    image_gate gate = {.pass = 2};
    if (how > 0) le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    const char* dir = render_test_dir("images-quit");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    img_run(e, 256);
    img_press(e, 0, 512);
    img_press(e, 0, IMG_LEN);
    CHECK(le_engine_clear(e, 0) == LE_OK); /* frees what is being written */
    img_run(e, 256);
    pthread_t release;
    if (how > 0) {
      CHECK(image_wait_held(&gate));
      CHECK(pthread_create(&release, NULL, img_release, &gate) == 0);
    }
    /* Another device starts with no memory of the images' copies either. */
    if (how == 1) le_image_before_write(e, 0, -1);
    if (how == 0) img_disarm(e, NULL);
    if (how == 1) CHECK(le_engine_configure(e, 44100, 2, 2, IMG_LEN) == LE_OK);
    if (how < 2) CHECK(e->perf.images == NULL);
    if (how == 1) CHECK(e->retired_count == 0);
    le_engine_destroy(e);
    if (how > 0) CHECK(pthread_join(release, NULL) == 0);
    le_perf_drain_set_image_hook_for_test(NULL, NULL);
    le_test_heard_force = 0;
    static char json[65536];
    char path[800], name[64] = "";
    snprintf(path, sizeof(path), "%s/performance.json", dir);
    CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
    CHECK(count_layer_entries_for_test(json) >= 1);
    CHECK(nth_layer_filename_for_test(json, 0, name, sizeof(name)));
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    const size_t n =
        read_binary_file_for_test(path, how ? got : want, sizeof(want));
    if (how == 0) bytes = n;
    CHECK(n == bytes && n == (size_t)IMG_LEN * 6 * sizeof(float));
    CHECK(how == 0 || memcmp(want, got, n) == 0);
  }
}

static void img_written(le_engine* e) {
  for (int i = 0; i < 10000 && e->perf.images != NULL; ++i) {
    test_sleep_ms(1);
    le_engine_drain_events(e);
  }
  CHECK(e->perf.images == NULL);
}

/* A step is gone, but for the file that is written of it: a sound that has room
 * with the memory of that file is not refused meanwhile. */
static void test_sound_waits_for_an_image(void) {
  printf("test_sound_waits_for_an_image\n");
  const int64_t step = (int64_t)ASK_LEN * 4;
  le_engine* e = ask_rig(0);
  CHECK(perf_arm_dir(e, render_test_dir("images-sound")) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(le_engine_record(e, 1) == LE_OK);
  mem_rig_run(e, .01f, ASK_DUB, NULL);
  CHECK(le_engine_record(e, 1) == LE_OK);
  mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  img_written(e);
  image_gate gate = {.pass = 0};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(image_wait_held(&gate));
  const int32_t gone = e->tracks[1].redo_stack[0].slot;
  uint64_t id = 0;
  CHECK(le_engine_edit_length(e, 1, 0, &id) == LE_OK); /* no Redo any more */
  mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  CHECK(e->tracks[1].undo_count == 1 && e->tracks[1].redo_count == 0);
  CHECK(le_image_keeps(e, 1, gone) == ASK_LEN);
  ask_full(e);
  g_mem_budget += 1000;
  /* The next overdub may take the one step, and needs the image's memory too. */
  CHECK(le_mem_ask(e, -1, 1000, 2 * step, 0, LE_MEM_LAP) == LE_ERR_NOT_READY);
  CHECK(le_mem_ask_sound(e, 1000, 2 * step));
  CHECK(!le_mem_ask_sound(e, 1000, 20 * step));
  atomic_store(&gate.release, 1);
  img_written(e);
  mem_rig_run(e, 0.0f, 1024, NULL);
  CHECK(le_mem_ask(e, -1, 1000, 2 * step, 0, LE_MEM_LAP) == LE_OK);
  CHECK(e->steps_dropped == 0);
  img_disarm(e, NULL);
  mem_rig_close(e);
}
