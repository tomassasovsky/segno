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

static le_engine* img_rig_for(int take, int32_t mode, int32_t longest) {
  g_img_rand = 327u;
  le_test_heard_force = take == IMG_HEARD ? 2 : 0;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 2, 2, longest) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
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
    CHECK(le_engine_commit_session(
              e, mode == LE_LOOPER_MODE_FREE ? 0 : IMG_LEN, 0) == LE_OK);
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

static le_engine* img_rig_in(int take, int32_t mode) {
  return img_rig_for(take, mode, 4 * IMG_LEN);
}

static le_engine* img_rig(int take) {
  return img_rig_in(take, LE_LOOPER_MODE_FREE);
}

static void img_written(le_engine* e) {
  for (int i = 0; i < 10000 && e->perf.images != NULL; ++i) {
    test_sleep_ms(1);
    le_engine_drain_events(e);
  }
  CHECK(e->perf.images == NULL);
}

static void img_disarm(le_engine* e, image_gate* gate) {
  pthread_t release;
  const int held = gate != NULL && !atomic_load(&gate->release);
  if (held) CHECK(pthread_create(&release, NULL, img_release, gate) == 0);
  CHECK(perf_disarm(e) == LE_OK); /* waits for every file */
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

/* The [n]th layer that the sidecar in [dir] lists, or with -1 the first played
 * image, in [got]. Returns its bytes, and which result it is of in [n]. */
static size_t img_listed(const char* dir, int* n, unsigned char* got,
                         size_t cap) {
  static char json[1 << 20];
  char path[900], name[64], found[64] = "";
  snprintf(path, sizeof(path), "%s/performance.json", dir);
  CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
  const int want = *n;
  int layers = 0;
  for (int i = 0; nth_layer_filename_for_test(json, i, name, sizeof(name));
       ++i) {
    const int layer = strncmp(name, "layer-", 6) == 0;
    if (found[0] == '\0' && (want < 0 ? strncmp(name, "played-", 7) == 0
                                      : layer && layers == want)) {
      snprintf(found, sizeof(found), "%s", name);
    }
    layers += layer;
  }
  CHECK(found[0] != '\0');
  if (found[0] == '\0') return 0;
  if (want < 0) { /* every layer in the capture is one result */
    const char* at = strstr(json, found);
    while (at > json && *at != '{') --at;
    const char* field = strstr(at, "\"generation\":");
    CHECK(field != NULL);
    if (field != NULL) *n = atoi(field + 13);
  }
  snprintf(path, sizeof(path), "%s/%s", dir, found);
  return (size_t)read_binary_file_for_test(path, got, cap);
}

/* What is written of an overdub that a Clear or the performance's Stop cuts
 * short (SEG-389) is the layer that the lap would have left, had it gone on: of
 * two lanes, with heard images, and at a rate of their own. The second
 * lap of one; the first of a second overdub, whose Record kept the loop already;
 * and the first of one that waited for the loop top as the layer before it came
 * back, which kept nothing and begins over a loop that is not all there. */
static void test_cut_image_is_the_layer_it_would_be(void) {
  printf("test_cut_image_is_the_layer_it_would_be\n");
  static const char* hows[] = {"", ", again", ", after a wait"};
  static unsigned char want[1 << 20], got[1 << 20];
  for (int k = 0; k < IMG_TAKES * 3 * 3 * 2; ++k) {
    const int take = k % IMG_TAKES;
    const int stop = k / IMG_TAKES % 3; /* 2: after one that timed out */
    const int how = k / (IMG_TAKES * 3) % 3;
    const int slow = k / (IMG_TAKES * 9);
    size_t bytes[2];
    int result = -1;
    for (int cut = 1; cut >= 0; --cut) {
      char dir[700];
      snprintf(dir, sizeof(dir), "%s", render_test_dir("images-cut"));
      le_engine* e = how == 2 ? img_rig_in(take, LE_LOOPER_MODE_MULTI)
                              : img_rig(take);
      image_gate gate = {.pass = 0};
      if (cut && slow) le_perf_drain_set_image_hook_for_test(image_hold, &gate);
      CHECK(perf_arm_dir(e, dir) == LE_OK);
      img_run(e, 256);
      if (how == 2) {
        img_press(e, 0, IMG_LEN / 4);
        img_press(e, 0, 64);
        timing_gate(e, 1);
        img_press(e, 0, 64);
        CHECK(load_i32(&e->tracks[0].a_pending));
        while (load_i32(&e->tracks[0].a_pending)) img_run(e, 64);
        timing_gate(e, 0);
        CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
        img_run(e, IMG_LEN / 3);
      } else if (how == 1) {
        img_press(e, 0, IMG_LEN / 4);
        img_press(e, 0, IMG_LEN);
        img_press(e, 0, IMG_LEN / 3);
      } else {
        img_press(e, 0, IMG_LEN + IMG_LEN / 3);
      }
      if (cut) {
        if (stop == 2) {
          store_i32(&e->a_running, 1);
          CHECK(le_perf_disarm(e) == LE_ERR_DEVICE);
          store_i32(&e->a_running, 0);
        }
        if (stop) CHECK(le_perf_disarm(e) == LE_OK);
        if (stop) img_run(e, 2 * IMG_LEN);
        CHECK(le_engine_clear(e, 0) == LE_OK);
        img_press(e, 0, IMG_LEN);
        img_press(e, 0, 512);
      } else {
        img_run(e, IMG_LEN);
        img_press(e, 0, IMG_LEN);
      }
      CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
      atomic_store(&gate.release, 1);
      if (e->perf.saving) {
        le_perf_finish(e);
      }
      img_disarm(e, NULL);
      bytes[cut] = img_listed(dir, &result, cut ? got : want, sizeof(want));
      le_engine_destroy(e);
      le_test_heard_force = 0;
    }
    CHECK(bytes[0] > 0 && bytes[0] == bytes[1] &&
          memcmp(want, got, bytes[0]) == 0);
    printf("  take %d%s%s%s: result %d, %zu bytes\n", take,
           stop == 2 ? ", late Stop" : stop ? ", Stop" : ", Clear", hows[how],
           slow ? ", slow" : "", result, bytes[0]);
  }
}

/* The layer that a lap saves into got no memory for its heard images: what the
 * loop had of them where the lap wrote is gone. The file has the clean takes as
 * they were and no heard image, rather than one with the lap mixed in, and the
 * loss is counted. A Clear before the lap has written anything loses nothing,
 * also in the fifth lap, whose layer has the record of an earlier one. */
static void test_cut_image_without_memory_for_heard(void) {
  printf("test_cut_image_without_memory_for_heard\n");
  static unsigned char want[1 << 20], got[1 << 20];
  for (int k = 0; k < 6; ++k) {
    const int stop = k % 2;
    const int early = (int[]){0, 1, 4}[k / 2]; /* laps, and no more */
    const int lost = stop || !early;
    size_t bytes[2];
    int result = -1;
    for (int cut = 1; cut >= 0; --cut) {
      char dir[700];
      snprintf(dir, sizeof(dir), "%s", render_test_dir("images-cut"));
      le_engine* e = img_rig(IMG_HEARD);
      CHECK(perf_arm_dir(e, dir) == LE_OK);
      img_run(e, 256);
      le_test_heard_no_memory = cut;
      img_press(e, 0, early ? early * IMG_LEN : IMG_LEN + IMG_LEN / 3);
      if (cut) {
        if (stop) {
          CHECK(le_perf_disarm(e) == LE_OK);
          img_run(e, 2 * IMG_LEN);
        } else {
          CHECK(le_engine_clear(e, 0) == LE_OK);
          img_run(e, 512);
        }
        CHECK(atomic_load(&e->a_perf_layer_overruns) ==
              (lost ? 2u : 0u)); /* a lane each */
      } else {
        img_run(e, IMG_LEN);
        img_press(e, 0, IMG_LEN);
      }
      if (e->perf.saving) le_perf_finish(e);
      img_disarm(e, NULL);
      le_test_heard_no_memory = 0;
      bytes[cut] = img_listed(dir, &result, cut ? got : want, sizeof(want));
      le_engine_destroy(e);
      le_test_heard_force = 0;
    }
    /* The clean takes of both lanes come first. */
    printf("  %s%s: %zu bytes of %zu\n", stop ? "Stop" : "Clear",
           early ? ", at a lap's start" : "", bytes[1], bytes[0]);
    const size_t clean = 2 * IMG_LEN * sizeof(float);
    CHECK(bytes[0] == 3 * clean && bytes[1] == (lost ? clean : bytes[0]));
    CHECK(memcmp(want, got, bytes[1]) == 0);
  }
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
 * nothing of it is lost. */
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

/* An overdub goes over the loop that is being written, while the writer stands
 * still in the middle of a chunk of it, and then [after]. */
enum {
  OVER_LAPS,    /* goes on for laps */
  OVER_RUNNING, /* still runs when the writer goes on, and is done */
  OVER_AGAIN,   /* another overdub at once, and both are undone */
  OVER_UNDO,    /* is undone as it runs, and another one follows */
  OVER_CLEAR,   /* is cleared as it runs, brought back, and overdubbed again */
  OVER_CLEARS,  /* the same, over and over */
  OVER_NEW,     /* is cleared as it runs, for another take with an overdub */
  OVER_CANCEL,  /* an overdub that waits, and is called off, comes before */
  OVER_BLOCK,   /* the writer is done within a block of it, between its clean
                 * takes and its heard images */
  OVER_WAYS
};

extern void (*le_test_heard_post_hook)(le_engine*);
static image_gate* g_over_gate;

/* Once a layer has a chunk of the clean takes and not yet of the heard images:
 * the writer, which is in those, reads to their end. */
static void over_block_release(le_engine* e) {
  const le_dub_saved* f = atomic_load(&e->tracks[0].a_first_saved);
  int between = 0;
  for (int32_t c = 8; f != NULL && c < le_dub_chunks(IMG_LEN); ++c) {
    between |= le_dub_map_has(f->map[0], c) && !le_dub_map_has(f->map[1], c);
  }
  if (!between) return;
  le_test_heard_post_hook = NULL;
  atomic_store(&g_over_gate->release, 1);
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    for (int i = 0; i < 10000 && !atomic_load(&y->done); ++i) test_sleep_ms(1);
    CHECK(atomic_load(&y->done));
  }
}

static void img_over(int take, int after, const char* dir, image_gate* gate) {
  /* A Record waits in Multi only. */
  le_engine* e = img_rig_in(take, after == OVER_CANCEL ? LE_LOOPER_MODE_MULTI
                                                       : LE_LOOPER_MODE_FREE);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, IMG_LEN);
  if (gate != NULL) {
    while (e->perf.images != NULL) { /* the layer's file */
      test_sleep_ms(1);
      le_engine_drain_events(e);
    }
    le_test_image_ctx = gate;
    le_test_image_hook = image_hold;
  }
  CHECK(le_engine_undo(e, 0) == LE_OK);
  if (gate != NULL) CHECK(image_wait_held(gate));
  img_run(e, 256);
  if (after == OVER_CANCEL) {
    CHECK(timing_gate(e, 1) == LE_OK);
    img_press(e, 0, 256);
    CHECK(load_i32(&e->tracks[0].a_pending));
    img_press(e, 0, 256);
    CHECK(!load_i32(&e->tracks[0].a_pending));
    CHECK(timing_gate(e, 0) == LE_OK);
  }
  const int first = after == OVER_LAPS      ? 3 * IMG_LEN + 700
                    : after == OVER_RUNNING || after == OVER_BLOCK
                        ? IMG_LEN - 700
                        : 4000;
  if (after == OVER_BLOCK && gate != NULL) {
    g_over_gate = gate;
    le_test_heard_post_hook = over_block_release;
  }
  img_press(e, 0, first);
  CHECK(le_test_heard_post_hook == NULL); /* it came to that */
  if (after == OVER_RUNNING && gate != NULL) {
    atomic_store(&gate->release, 1);
    for (int i = 0; i < 10000 && e->perf.images != NULL; ++i) {
      test_sleep_ms(1);
      le_engine_drain_events(e);
    }
    CHECK(e->perf.images == NULL);
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
  }
  if (after == OVER_AGAIN) {
    img_press(e, 0, 256);
    img_press(e, 0, 2 * IMG_LEN + 300);
  }
  if (after == OVER_UNDO) {
    CHECK(le_engine_undo(e, 0) == LE_OK);
    img_run(e, IMG_LEN);
    img_press(e, 0, IMG_LEN + 512);
  }
  for (int i = 0; i < (after == OVER_CLEARS ? 6 : after == OVER_CLEAR); ++i) {
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    img_run(e, 512);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    img_run(e, 1024 + 512 * i);
    img_press(e, 0, 2000);
  }
  if (after == OVER_NEW) {
    CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    img_run(e, 256); /* the same block takes a Record only if the loop is
                      * written already */
    img_press(e, 0, IMG_LEN);
    img_press(e, 0, 512);
    img_press(e, 0, IMG_LEN);
  }
  img_press(e, 0, 2 * IMG_LEN);
  if (after == OVER_CLEARS && gate != NULL) {
    /* Each of them left a part, and the loop was copied for none. */
    int parts = 0;
    for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
      const le_image_source* src = y->source;
      if (src->parts > parts) parts = src->parts;
    }
    CHECK(parts > 5);
  }
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  for (int i = 0; after == OVER_AGAIN && i < 2; ++i) {
    CHECK(le_engine_undo(e, 0) == LE_OK);
    img_run(e, 512);
  }
  img_disarm(e, gate);
  le_test_image_hook = NULL;
  le_engine_destroy(e);
  le_test_heard_force = 0;
}

static void test_image_is_read_through_an_overdub(void) {
  printf("test_image_is_read_through_an_overdub\n");
  enum { CAP = 4 << 20 };
  static unsigned char want[CAP], got[CAP];
  for (int take = 0; take < IMG_TAKES; ++take) {
    for (int after = 0; after < OVER_WAYS; ++after) {
      if (take == IMG_OWN && after == OVER_CANCEL) continue; /* a Free one */
      if (take != IMG_HEARD && after == OVER_BLOCK) continue;
      char dir[700];
      snprintf(dir, sizeof(dir), "%s", render_test_dir("images-over"));
      img_over(take, after, dir, NULL);
      int files = 0;
      const size_t bytes = img_files(dir, want, CAP, &files);
      CHECK(files > 2);
      /* In the loop that Undo left, then in the one it brought back: at the
       * start, where the overdub writes first, and behind that; with a heard
       * image, in that too. */
      const int image = le_dub_chunks(IMG_LEN) * (take == IMG_HEARD ? 2 : 1);
      const int passes[] = {image + 1, image + 4, image + 30, 3, image + 43};
      const int places = take == IMG_HEARD ? 5 : 4;
      const int all = after == OVER_RUNNING && take != IMG_OWN;
      const int block = after == OVER_BLOCK;
      /* A loop at its own rate once more with its converted copies. */
      const int runs = all                          ? places
                       : take != IMG_PLAIN && !block ? 2
                                                     : 1;
      for (int k = 0; k < runs; ++k) {
        /* What an undone overdub left missing is read from the loop's own rate. */
        const int at = take == IMG_OWN ? 3
                       : block         ? 4
                       : all           ? k
                                       : (after + 4 * k) % places;
        image_gate gate = {.pass = passes[at]};
        snprintf(dir, sizeof(dir), "%s", render_test_dir("images-over-held"));
        le_test_own_ahead = le_test_own_copies = take == IMG_OWN && k == 1;
        img_over(take, after, dir, &gate);
        le_test_own_ahead = le_test_own_copies = 0;
        int held_files = 0;
        const size_t held = img_files(dir, got, CAP, &held_files);
        CHECK(held == bytes);
        CHECK(held_files == files);
        const int same = memcmp(want, got, bytes) == 0;
        if (!same) {
          printf("  take %d, way %d, held at %d: %zu bytes of %d, not %zu of %d\n",
                 take, after, at, held, held_files, bytes, files);
        }
        CHECK(same);
      }
    }
  }
}

/* A Record over a long loop that is being written asks for no memory and takes
 * none: there is none to have here, and an image that had to be copied would be
 * lost. Nor does it wait: the writer stands still in the middle of a read. */
static void test_record_copies_no_image(void) {
  printf("test_record_copies_no_image\n");
  static float want[ASK_LEN], got[ASK_LEN];
  le_engine* e = ask_rig(0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .01f, ASK_DUB, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  const char* dir = render_test_dir("images-record");
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  mem_rig_run(e, 0.0f, 1024, NULL);
  image_gate gate = {.pass = 4};
  le_test_image_ctx = &gate;
  le_test_image_hook = image_hold;
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(image_wait_held(&gate));
  CHECK(le_engine_export_track(e, 0, want, ASK_LEN) == ASK_LEN);
  ask_full(e);
  for (int press = 0; press < 3; ++press) {
    CHECK(le_engine_record(e, 0) == LE_OK);
    for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
      const le_image_source* s = y->source;
      CHECK(s->parts == 1 && s->part[0].in_slot && s->part[0].ours[0] == 0);
    }
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    mem_rig_run(e, .05f, ASK_DUB, NULL);
  }
  CHECK(!atomic_load(&gate.release));
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, ASK_LEN, NULL);
  CHECK(le_engine_export_track(e, 0, got, ASK_LEN) == ASK_LEN);
  CHECK(memcmp(want, got, sizeof(got)) != 0);
  img_disarm(e, &gate);
  le_test_image_hook = NULL;
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  char path[800];
  snprintf(path, sizeof(path), "%s/restore-0-1.pcm", dir);
  CHECK(read_binary_file_for_test(path, (unsigned char*)got, sizeof(got)) ==
        sizeof(got));
  CHECK(memcmp(want, got, sizeof(got)) == 0);
  mem_rig_close(e);
}

static int64_t img_no_memory(void) { return 0; }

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
  const le_image_bufs was = y->source->part[0];
  img_run(e, 256);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  img_run(e, 512);
  g_mem_rig = e;
  le_test_mem_available_hook = img_no_copy;
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  CHECK(y->source->parts == 1);
  CHECK(memcmp(was.buf, y->source->part[0].buf, sizeof(was.buf)) == 0);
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

/* A Clear comes as a layer is on its way out, in a slot as long as the longest
 * take, while an image still reads what the layer saved: the step that is filed
 * holds no more than the loop needs. */
static void test_layer_an_image_reads_is_shrunk(void) {
  printf("test_layer_an_image_reads_is_shrunk\n");
  enum { LONGEST = 40 * 48000 };
  le_engine* e = img_rig_for(IMG_PLAIN, LE_LOOPER_MODE_FREE, LONGEST);
  le_track* t = &e->tracks[0];
  CHECK(perf_arm_dir(e, render_test_dir("images-shrunk")) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, IMG_LEN);
  image_gate gate = {.pass = 3};
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(image_wait_held(&gate));
  img_run(e, 256);
  for (int s = 2; s < 5; ++s) { /* spares of a take that had no length yet */
    for (int l = 0; l < 2; ++l) {
      CHECK(le_lane_ensure_slot(e, &t->lanes[l], s, LONGEST) != LE_SLOT_FAILED);
    }
  }
  img_press(e, 0, 2000);
  const int32_t slot = t->outstanding_slots[0];
  CHECK(t->lanes[0].pool_cap[slot] == LONGEST);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  CHECK(le_image_pinned(t, slot) && t->clear_restore_pending);
  /* The callback sent it while the press was being worked out. */
  const le_command late = {
      .code = LE_EVT_LAYER_RETIRED,
      .evt = {.channel = 0,
              .slot = slot,
              .generation = t->clear_restore_generation - 1u,
              .frames = IMG_LEN,
              .frame = LE_RETIRE_UNLOGGED}};
  CHECK(le_ring_push(&e->evt_ring, late));
  le_engine_drain_events(e);
  CHECK(t->undo_count > 0 && t->undo_stack[t->undo_count - 1].slot == slot);
  CHECK(t->lanes[0].pool_cap[slot] >= IMG_LEN);
  CHECK(t->lanes[0].pool_cap[slot] < LONGEST);
  img_run(e, 512);
  img_disarm(e, &gate);
  le_engine_destroy(e);
}

static int img_retired(const le_engine* e, const float* buf) {
  for (float* b = e->retired; b != NULL; b = le_rt_note_of(b)->next) {
    if (b == buf) return 1;
  }
  return 0;
}

/* A buffer is let go of while the block that runs may still play it, and the
 * writer is in the middle of a chunk: nothing is written into it, and it is
 * freed once both are past it. */
static void test_retired_buffer_keeps_its_sound(void) {
  printf("test_retired_buffer_keeps_its_sound\n");
  enum { N = 4096 };
  le_engine* e = img_rig(IMG_PLAIN);
  CHECK(perf_arm_dir(e, render_test_dir("images-retired")) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, IMG_LEN);
  while (e->perf.images != NULL) {
    test_sleep_ms(1);
    le_engine_drain_events(e);
  }
  image_gate gate = {.pass = 0};
  le_test_image_ctx = &gate;
  le_test_image_hook = image_hold;
  CHECK(le_engine_undo(e, 0) == LE_OK);
  img_run(e, 256);
  CHECK(image_wait_held(&gate));
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (atomic_load(&y->reading) != NULL) { /* not its source any more */
      le_image_before_write(e, 0, y->source->part[0].slot);
      CHECK(atomic_load(&y->reading) != atomic_load(&y->source));
    }
  }
  img_run(e, 256);
  float* const buf = (float*)le_rt_alloc(N * sizeof(float));
  for (int i = 0; i < N; ++i) buf[i] = (float)i;
  le_retire_buffer(e, buf);
  int same = 1;
  for (int i = 0; i < N; ++i) same &= buf[i] == (float)i;
  CHECK(same);
  CHECK(img_retired(e, buf));
  img_run(e, 512); /* a block later */
  CHECK(img_retired(e, buf)); /* the writer is not past it */
  /* Nor is any lost that comes now, however many there are. */
  const int32_t before = e->retired_count;
  float* const freed = (float*)le_rt_alloc(N * sizeof(float));
  le_free_audio_buffer(e, freed);
  for (int i = 1; i < 2 * LE_RETIRED_MANY; ++i) {
    le_retire_buffer(e, (float*)le_rt_alloc(sizeof(float)));
  }
  CHECK(e->retired_count == before + 2 * LE_RETIRED_MANY);
  CHECK(img_retired(e, buf) && img_retired(e, freed));
  img_disarm(e, &gate);
  le_test_image_hook = NULL;
  /* The writer is. No block had the one, and the others need no command. */
  le_engine_drain_events(e);
  CHECK(!img_retired(e, freed));
  img_run(e, 512);
  CHECK(e->retired_count == 0);
  le_engine_destroy(e);
}

/* A Clear cuts an overdub off while the loop is being written, so what the
 * overdub saved of it is read from a slot that nothing else uses. Then that slot
 * gets a loop of a session, or its buffers go: the file holds the loop. */
static void test_image_survives_what_takes_its_slot(void) {
  printf("test_image_survives_what_takes_its_slot\n");
  enum { IMPORT, IMPORT_OWN, FEWER_LANES, WAYS };
  static float want[2 * IMG_LEN], got[2 * IMG_LEN + 1], other[IMG_LEN];
  for (int i = 0; i < IMG_LEN; ++i) other[i] = 9.0f;
  for (int at = 0; at < 2 * WAYS; ++at) {
    const int way = at / 2, settled = at % 2;
    le_engine* e = img_rig(IMG_PLAIN);
    le_track* t = &e->tracks[0];
    const char* dir = render_test_dir("images-slot");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    img_run(e, 256);
    img_press(e, 0, 3000);
    img_press(e, 0, IMG_LEN);
    img_written(e);
    image_gate gate = {.pass = le_dub_chunks(IMG_LEN) + 3};
    le_test_image_ctx = &gate;
    le_test_image_hook = image_hold;
    CHECK(le_engine_undo(e, 0) == LE_OK);
    CHECK(image_wait_held(&gate));
    const le_staged_layer* y = e->perf.images;
    while (y != NULL && y->kind != 1) y = y->next;
    CHECK(y != NULL && !atomic_load(&y->done));
    const uint32_t id = y->restore_id;
    img_run(e, 256);
    for (int l = 0; l < 2; ++l) {
      const float* loop = t->lanes[l].pool[load_i32(&t->lanes[l].a_live)];
      for (int i = 0; i < IMG_LEN; ++i) want[2 * i + l] = loop[i];
    }
    img_press(e, 0, 6000);
    const le_dub_saved* f = atomic_load(&t->a_first_saved);
    CHECK(f != NULL);
    const int32_t slot = atomic_load(&f->slot);
    CHECK(slot != load_i32(&t->lanes[0].a_live));
    CHECK(le_engine_clear(e, 0) == LE_OK);
    img_run(e, 512);
    CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
    CHECK(le_image_pinned(t, slot) && atomic_load(&y->covered));
    if (settled) {
      le_image_settle(e, 0);
      CHECK(y->source->parts == 2 && y->source->part[0].slot == slot);
    }
    if (way == IMPORT) {
      for (int l = 0; l < 2; ++l) {
        CHECK(le_engine_import_layer(e, 0, l, 0, other, IMG_LEN) == LE_OK);
        CHECK(le_engine_import_layer(e, 0, l, slot, other, IMG_LEN) == LE_OK);
      }
    } else if (way == IMPORT_OWN) {
      const le_own_source src = own_source(other, IMG_LEN / 2, 24000, IMG_LEN);
      CHECK(le_engine_import_own(e, 0, slot, &src) == LE_OK);
    } else {
      CHECK(le_engine_set_lane_count(e, 0, 1) == LE_OK);
      img_run(e, 512);
      CHECK(t->lanes[1].pool[slot] == NULL);
    }
    CHECK(!atomic_load(&gate.release));
    img_disarm(e, &gate);
    le_test_image_hook = NULL;
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    char path[800];
    snprintf(path, sizeof(path), "%s/restore-0-%u.pcm", dir, id);
    CHECK(read_binary_file_for_test(path, (unsigned char*)got, sizeof(got)) ==
          sizeof(want));
    const int same = memcmp(want, got, sizeof(want)) == 0;
    if (!same) printf("  way %d, settled %d\n", way, settled);
    CHECK(same);
    le_engine_destroy(e);
  }
}

/* The tail of the effects is added to a loop that is being written, with no
 * layer that keeps what was there: what is not written yet is copied before.
 * Without the memory for that the image is lost and counted, and its file goes;
 * the loop gets its tail all the same. */
static void test_image_is_copied_before_a_tail(void) {
  printf("test_image_is_copied_before_a_tail\n");
  enum { N = 48000 };
  static float l[N], r[N], after_l[N], after_r[N], got[3 * N];
  for (int room = 0; room < 2; ++room) {
    le_engine* e = heard_take_fixture(N, 42);
    le_engine_drain_events(e);
    const char* dir = render_test_dir("images-tail");
    CHECK(perf_arm_dir(e, dir) == LE_OK);
    heard_silence(e, 256, 64, NULL);
    CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
    CHECK(le_engine_record(e, 0) == LE_OK);
    heard_feed(e, 0, 9600, 64, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
    /* The layer leaves while control does not poll, so its tail is still to be
     * made when the overdub is undone and comes back. */
    for (int i = 0; i < N && load_i32(&e->tracks[0].a_layer_in_flight); i += 64) {
      heard_silence(e, 64, 64, NULL);
    }
    image_gate gate = {.pass = 3};
    le_perf_drain_set_image_hook_for_test(image_hold, &gate);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    CHECK(le_engine_redo(e, 0) == LE_OK);
    tail_image(e, 0, N, l, r);
    CHECK(image_wait_held(&gate));
    if (!room) le_test_mem_available_hook = img_no_memory;
    CHECK(tail_settle(e, 0, 4 * N) < 4 * N);
    le_test_mem_available_hook = test_mem_unknown;
    tail_image(e, 0, N, after_l, after_r);
    CHECK(memcmp(l, after_l, sizeof(l)) != 0);
    CHECK((atomic_load(&e->a_perf_layer_overruns) == 0) == room);
    img_disarm(e, &gate);
    /* What Redo brought back, as it came. */
    char path[800];
    snprintf(path, sizeof(path), "%s/restore-0-2.pcm", dir);
    const int n =
        read_binary_file_for_test(path, (unsigned char*)got, sizeof(got));
    CHECK(room ? n == (int)sizeof(got) : n <= 0);
    int same = 1;
    for (int i = 0; room && i < N; ++i) {
      same &= got[N + 2 * i] == l[i] && got[N + 2 * i + 1] == r[i];
    }
    CHECK(same);
    le_engine_destroy(e);
  }
}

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

/* A loop that Undo brings back, with the writer inside it. */
static le_staged_layer* img_held_loop(le_engine* e, const char* dir,
                                      image_gate* gate) {
  CHECK(perf_arm_dir(e, render_test_dir(dir)) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, IMG_LEN);
  img_written(e);
  le_test_image_ctx = gate;
  le_test_image_hook = image_hold;
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(image_wait_held(gate));
  img_run(e, 256);
  le_staged_layer* y = e->perf.images;
  while (y != NULL && y->kind != 1) y = y->next;
  CHECK(y != NULL && !atomic_load(&y->done));
  return y;
}

/* A buffer that no block has, freed while the writer is inside a chunk, goes as
 * soon as the writer is past it: no press and no block has to follow. */
static void test_freed_buffer_waits_for_the_writer_only(void) {
  printf("test_freed_buffer_waits_for_the_writer_only\n");
  le_engine* e = img_rig(IMG_PLAIN);
  image_gate gate = {.pass = 0};
  (void)img_held_loop(e, "images-freed", &gate);
  for (le_staged_layer* y = e->perf.images; y != NULL; y = y->next) {
    if (atomic_load(&y->reading) != NULL) {
      le_image_before_write(e, 0, y->source->part[0].slot);
    }
  }
  CHECK(le_image_reading(e));
  float* const freed = (float*)le_rt_alloc(sizeof(float));
  le_free_audio_buffer(e, freed);
  le_engine_drain_events(e);
  CHECK(img_retired(e, freed));
  atomic_store(&gate.release, 1);
  for (int i = 0; i < 10000 && le_image_reading(e); ++i) test_sleep_ms(1);
  le_engine_drain_events(e);
  CHECK(!img_retired(e, freed));
  img_disarm(e, &gate);
  le_test_image_hook = NULL;
  le_engine_destroy(e);
}

/* An image that is read to its end and not put away yet: what writes its loop
 * then needs no memory for a copy, and the file is whole. */
static void test_read_image_needs_no_memory(void) {
  printf("test_read_image_needs_no_memory\n");
  for (int take = IMG_PLAIN; take <= IMG_HEARD; ++take) {
    le_engine* e = img_rig(take);
    const int32_t live = load_i32(&e->tracks[0].lanes[0].a_live);
    le_staged_layer* y = le_image_new(e, 0, live, IMG_LEN);
    CHECK(y != NULL && (y->heard_mask != 0u) == (take == IMG_HEARD));
    float chunk[LE_IMAGE_CHUNK_SAMPLES];
    int32_t width, n;
    while ((n = le_image_read(y, chunk, &width)) > 0) {
    }
    CHECK(n == 0);
    le_test_mem_available_hook = img_no_memory;
    le_image_before_write(e, 0, live);
    le_test_mem_available_hook = test_mem_unknown;
    CHECK(!atomic_load(&y->lost));
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    CHECK(e->tracks[0].held[live] == 0);
    le_image_drop(e, y);
    le_engine_destroy(e);
    le_test_heard_force = 0;
  }
}

/* A loop without a heard image is overdubbed with one: the image does not take
 * the shadow's heard buffers, which it has nothing in and would copy. */
static void test_image_takes_no_heard_buffers_it_has_not(void) {
  printf("test_image_takes_no_heard_buffers_it_has_not\n");
  le_engine* e = img_rig(IMG_PLAIN);
  le_track* t = &e->tracks[0];
  image_gate gate = {.pass = le_dub_chunks(IMG_LEN) + 3};
  le_staged_layer* y = img_held_loop(e, "images-not-heard", &gate);
  CHECK(y->heard_mask == 0u);
  img_press(e, 0, 3000);
  le_dub_saved* f = atomic_load(&t->a_first_saved);
  CHECK(f != NULL && atomic_load(&y->covered));
  static float heard[IMG_LEN];
  for (int b = 1; b < LE_IMAGE_BUFFERS; ++b) atomic_store(&f->buf[0][b], heard);
  img_press(e, 0, 512);
  le_image_settle(e, 0);
  CHECK(y->source->parts == 2);
  for (int b = 1; b < LE_IMAGE_BUFFERS; ++b) {
    CHECK(y->source->part[0].buf[0][b] == NULL);
    atomic_store(&f->buf[0][b], NULL);
  }
  CHECK(y->source->part[0].buf[0][0] != NULL);
  img_disarm(e, &gate);
  le_test_image_hook = NULL;
  le_engine_destroy(e);
}

/* Clear in the middle of an overdub of a loop that is being written, then a
 * short take and an overdub of that: its layers need no room for the long loop,
 * which nothing writes any more, and none of it is copied in the press. */
static void test_short_take_copies_no_long_image(void) {
  printf("test_short_take_copies_no_long_image\n");
  enum { LONG = 5 * 48000 };
  le_engine* e = le_engine_create();
  le_test_heard_force = 0;
  CHECK(le_engine_configure(e, 48000, 2, 2, 20 * 48000) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  img_press(e, 0, LONG);
  img_press(e, 0, 512);
  image_gate gate = {.pass = le_dub_chunks(LONG) + 3};
  CHECK(perf_arm_dir(e, render_test_dir("images-short")) == LE_OK);
  img_run(e, 256);
  img_press(e, 0, 3000);
  img_press(e, 0, LONG);
  img_written(e);
  le_test_image_ctx = &gate;
  le_test_image_hook = image_hold;
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(image_wait_held(&gate));
  img_run(e, 256);
  le_staged_layer* y = e->perf.images;
  while (y != NULL && y->kind != 1) y = y->next;
  CHECK(y != NULL);
  img_press(e, 0, 3000);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  img_run(e, 512);
  CHECK(atomic_load(&y->covered));
  /* Record, and from there straight into an overdub. */
  CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
  g_mem_rig = e;
  le_test_mem_available_hook = img_no_copy;
  img_press(e, 0, 2000);
  img_press(e, 0, 6000);
  le_track* t = &e->tracks[0];
  CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
  CHECK(t->outstanding_count > 0);
  CHECK(t->lanes[0].pool_cap[t->outstanding_slots[t->outstanding_count - 1]] <
        LONG);
  CHECK(!atomic_load(&gate.release));
  CHECK(atomic_load(&y->covered) && !atomic_load(&y->lost));
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  le_test_mem_available_hook = test_mem_unknown;
  g_mem_rig = NULL;
  img_disarm(e, &gate);
  le_test_image_hook = NULL;
  CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
  le_engine_destroy(e);
}

typedef struct img_turn {
  le_dub_saved* shadow;
  const float* loop[2];
  float (*saved)[LE_DUB_CHUNK];
  int calls;
} img_turn;

/* The shadow goes to a pass over `loop` as the writer looks into it, and that
 * saves the chunk once the writer has read. */
static void img_turn_shadow(void* ctx) {
  img_turn* const turn = (img_turn*)ctx;
  ++turn->calls;
  if (turn->calls == 2) {
    le_dub_map_fill(turn->shadow->map[0], LE_DUB_CHUNK, 0u);
    atomic_store(&turn->shadow->from, turn->loop[0]);
  } else if (turn->calls == 3) {
    for (int l = 0; l < 2; ++l) {
      memcpy(turn->saved[l], turn->loop[l], sizeof(turn->saved[l]));
    }
    le_dub_map_saved(turn->shadow->map[0], 0, 1);
  }
}

/* The writer is between two reads as a shadow that held another loop is given to
 * a pass over the one it writes: it takes no chunk from there that the pass has
 * not saved. */
static void test_image_reads_no_shadow_of_another_loop(void) {
  printf("test_image_reads_no_shadow_of_another_loop\n");
  static float saved[2][LE_DUB_CHUNK], other[1];
  le_engine* e = img_rig(IMG_PLAIN);
  le_track* t = &e->tracks[0];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  le_staged_layer* y = le_image_new(e, 0, live, LE_DUB_CHUNK);
  CHECK(y != NULL);
  for (int i = 0; i < LE_DUB_CHUNK; ++i) saved[0][i] = saved[1][i] = 9.0f;
  le_dub_saved* const f = &t->dub_saves[0];
  atomic_store(&f->from, other);
  for (int l = 0; l < 2; ++l) atomic_store(&f->buf[l][0], saved[l]);
  le_dub_map_add(f->map[0], 0);
  atomic_store(&t->a_first_saved, f);
  atomic_store(&y->covered, 1);
  img_turn turn = {.shadow = f,
                   .loop = {t->lanes[0].pool[live], t->lanes[1].pool[live]},
                   .saved = saved};
  le_test_image_ctx = &turn;
  le_test_image_find_hook = img_turn_shadow;
  float chunk[LE_IMAGE_CHUNK_SAMPLES];
  int32_t width;
  CHECK(le_image_read(y, chunk, &width) == LE_DUB_CHUNK && width == 2);
  le_test_image_find_hook = NULL;
  CHECK(turn.calls > 3);
  int same = 1;
  for (int i = 0; i < 2 * LE_DUB_CHUNK; ++i) {
    same &= chunk[i] == turn.loop[i % 2][i / 2];
  }
  CHECK(same);
  atomic_store(&t->a_first_saved, NULL);
  for (int l = 0; l < 2; ++l) atomic_store(&f->buf[l][0], NULL);
  le_image_drop(e, y);
  le_engine_destroy(e);
}

static le_engine* g_again_rig;

/* Passes over the same loop, until one has the shadow that is being read as its
 * first. */
static void img_pass_again(void* ctx) {
  (void)ctx;
  le_engine* const e = g_again_rig;
  if (e == NULL) return;
  g_again_rig = NULL;
  le_track* t = &e->tracks[0];
  const le_dub_saved* const first = atomic_load(&t->a_first_saved);
  CHECK(first != NULL);
  const float* const from = atomic_load(&first->from);
  int same = 0;
  for (int i = 0; i < 10 && !same; ++i) {
    img_press(e, 0, IMG_LEN); /* ends the pass */
    img_press(e, 0, IMG_LEN + 3000);
    same = atomic_load(&t->a_first_saved) == first;
  }
  CHECK(same && atomic_load(&first->from) == from);
}

/* The writer has found a chunk in a shadow, and that is given to a later pass
 * over the same loop before it reads: the samples of that pass are not taken. */
static void test_image_reads_no_later_pass_over_its_loop(void) {
  printf("test_image_reads_no_later_pass_over_its_loop\n");
  static float want[2][IMG_LEN];
  le_engine* e = img_rig(IMG_PLAIN);
  le_track* t = &e->tracks[0];
  const int32_t live = load_i32(&t->lanes[0].a_live);
  for (int l = 0; l < 2; ++l) {
    memcpy(want[l], t->lanes[l].pool[live], sizeof(want[l]));
  }
  le_staged_layer* y = le_image_new(e, 0, live, IMG_LEN);
  CHECK(y != NULL);
  img_press(e, 0, 3000);
  CHECK(atomic_load(&y->covered));
  g_again_rig = e;
  le_test_image_hook = img_pass_again;
  static float chunk[LE_IMAGE_CHUNK_SAMPLES];
  int at = 0, same = 1;
  while (at < IMG_LEN) {
    int32_t width;
    const int32_t n = le_image_read(y, chunk, &width);
    CHECK(n > 0 && width == 2);
    if (n <= 0) break;
    for (int i = 0; i < 2 * n; ++i) same &= chunk[i] == want[i % 2][at + i / 2];
    at += n;
  }
  le_test_image_hook = NULL;
  CHECK(g_again_rig == NULL);
  CHECK(same);
  le_image_drop(e, y);
  le_engine_destroy(e);
}

/* While the first shadow of an overdub can be read, no later one gets its map,
 * however many laps the overdub goes on for. */
static void test_first_shadow_is_not_given_out(void) {
  printf("test_first_shadow_is_not_given_out\n");
  le_engine* e = img_rig(IMG_PLAIN);
  le_track* t = &e->tracks[0];
  img_press(e, 0, 3000);
  const le_dub_saved* const f = atomic_load(&t->a_first_saved);
  CHECK(f != NULL);
  const int32_t slot = atomic_load(&f->slot);
  for (int lap = 0; lap < LE_DUB_SAVES + 2; ++lap) {
    img_run(e, IMG_LEN);
    CHECK(atomic_load(&t->a_first_saved) == f);
    CHECK(atomic_load(&f->slot) == slot);
    for (int k = 0; k < t->outstanding_count; ++k) {
      for (int n = 0; n < k; ++n) {
        CHECK(le_dub_saved_of(t, t->outstanding_slots[k]) !=
              le_dub_saved_of(t, t->outstanding_slots[n]));
      }
    }
  }
  le_engine_destroy(e);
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
    CHECK(perf_disarm(e) == LE_OK);
    le_perf_drain_set_image_hook_for_test(NULL, NULL);
    static char json[65536];
    snprintf(path, sizeof(path), "%s/performance.json", dir);
    CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
    CHECK((strstr(json, "layer-0-4800-1.pcm") == NULL) == fails);
    CHECK(strstr(cp_newest_text(dir), "layer-0-4800-1.pcm") == NULL || !fails);
    le_engine_destroy(e);
  }
}

/* Stop comes back while the writer stands still: the audio is complete, and the
 * player goes on. Each image is named once it is written, so that a cut in
 * between keeps it, and the take ends by itself with every file it would have
 * had. Another one starts after that and not before. */
static void test_stop_does_not_wait_for_the_images(void) {
  printf("test_stop_does_not_wait_for_the_images\n");
  static unsigned char want[4 << 20], got[4 << 20];
  char dir[700], path[800];
  size_t bytes = 0;
  int files = 0;
  for (int held = 0; held < 2; ++held) {
    le_engine* e = img_rig(IMG_PLAIN);
    /* A block into the first image, and then into the second. */
    image_gate first = {.pass = 1}, gate = {.pass = 5};
    if (held) le_perf_drain_set_image_hook_for_test(image_hold, &first);
    snprintf(dir, sizeof(dir), "%s", render_test_dir("images-stop"));
    perf_remove_slots(dir);
    CHECK(perf_arm_checkpointed(e, dir, NULL, NULL, 100) == LE_OK);
    img_run(e, 256);
    img_press(e, 0, 2 * IMG_LEN);
    img_press(e, 0, IMG_LEN);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    img_run(e, 256);
    le_snapshot s;
    if (held) {
      CHECK(image_wait_held(&first));
      CHECK(le_perf_disarm(e) == LE_OK);
      le_engine_get_snapshot(e, &s);
      CHECK(s.perf_armed == 0 && s.perf_saving == 1 && s.perf_stopped == 0);
      CHECK(le_perf_disarm(e) == LE_OK);
      CHECK(perf_arm_dir(e, render_test_dir("images-next")) ==
            LE_ERR_NOT_READY);
      snprintf(path, sizeof(path), "%s/performance.json", dir);
      static char json[65536];
      CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
      CHECK(strstr(json, "\"sha256\"") != NULL); /* its parts are sealed */
      CHECK(count_layer_entries_for_test(json) == 0);
      le_perf_drain_set_image_hook_for_test(image_hold, &gate);
      atomic_store(&first.release, 1);
      CHECK(image_wait_held(&gate));
      for (int i = 0; i < 500 && count_layer_entries_for_test(
                                     cp_newest_text(dir)) != 1; ++i) {
        test_sleep_ms(10);
      }
      CHECK(count_layer_entries_for_test(cp_newest_text(dir)) == 1);
      /* Over the loop that is being written. */
      img_press(e, 0, 2 * IMG_LEN);
      img_press(e, 0, IMG_LEN);
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      img_run(e, 512);
      img_press(e, 0, IMG_LEN);
      img_press(e, 0, 512);
      le_engine_get_snapshot(e, &s);
      CHECK(s.perf_saving == 1);
      atomic_store(&gate.release, 1);
      for (int i = 0; i < 10000 && s.perf_saving; ++i) {
        test_sleep_ms(1);
        le_engine_get_snapshot(e, &s);
      }
      CHECK(s.perf_saving == 0 && e->perf.drain == NULL);
      CHECK(s.perf_stop_reason == LE_PERF_STOP_DISARM);
      CHECK(perf_arm_dir(e, render_test_dir("images-next")) == LE_OK);
      img_run(e, 256);
    }
    img_disarm(e, NULL);
    int n = 0;
    const size_t size = img_files(dir, held ? got : want, sizeof(want), &n);
    if (!held) {
      bytes = size;
      files = n;
    }
    CHECK(files > 1 && n == files);
    CHECK(size == bytes && (!held || memcmp(want, got, bytes) == 0));
    CHECK(atomic_load(&e->a_perf_layer_overruns) == 0);
    le_engine_destroy(e);
  }
}

/* The engine is reconfigured, or destroyed, while an image is being written,
 * before a Stop or after it: both wait for the file, which is whole. */
static void test_image_survives_the_engine(void) {
  printf("test_image_survives_the_engine\n");
  static unsigned char want[1 << 20], got[1 << 20];
  size_t bytes = 0;
  for (int how = 0; how < 5; ++how) {
    /* Stop; a device change, closing; the same after a Stop */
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
    if (how == 1 || how == 3) le_image_before_write(e, 0, -1);
    if (how == 0) img_disarm(e, NULL);
    if (how > 2) CHECK(le_perf_disarm(e) == LE_OK);
    if (how == 1 || how == 3) CHECK(le_engine_configure(e, 44100, 2, 2, IMG_LEN) == LE_OK);
    if (how % 2 == 1 || how == 0) CHECK(e->perf.images == NULL);
    if (how == 1 || how == 3) CHECK(e->retired_count == 0);
    le_engine_destroy(e);
    if (how > 0) CHECK(pthread_join(release, NULL) == 0);
    le_perf_drain_set_image_hook_for_test(NULL, NULL);
    le_test_heard_force = 0;
    static char json[65536];
    char path[800], name[64] = "";
    snprintf(path, sizeof(path), "%s/performance.json", dir);
    CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
    CHECK(count_layer_entries_for_test(json) >= 1);
    CHECK((strstr(json, "device_changed") != NULL) == (how == 1));
    CHECK(nth_layer_filename_for_test(json, 0, name, sizeof(name)));
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    const size_t n =
        read_binary_file_for_test(path, how ? got : want, sizeof(want));
    if (how == 0) bytes = n;
    CHECK(n == bytes && n == (size_t)IMG_LEN * 6 * sizeof(float));
    CHECK(how == 0 || memcmp(want, got, n) == 0);
  }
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
