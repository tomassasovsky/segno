#include "perf_checkpoint.h" /* le_perf_layer_json */

/* The layers a checkpoint describes (SEG-327): each with the entry
 * performance.json has for it, and only once its file is closed and synced. */

/* Stages an image of `frames` frames on one lane. */
static int cp_stage(le_engine* e, int32_t channel, int32_t kind, int32_t slot,
                    int32_t frames, uint32_t heard_mask) {
  const le_staged_layer entry = {.channel = channel, .kind = kind, .slot = slot,
                                 .restore_id = kind == 1 ? 7u : 0u,
                                 .generation = 3, .frame = 4800,
                                 .frame_count = frames,
                                 .heard_mask = heard_mask};
  return perf_stage_image(e, entry, 0.0f);
}

/* Holds the thread that writes loop images before its next block, once it has
 * read `pass` of them. */
typedef struct {
  _Atomic int pass;
  _Atomic int held;
  _Atomic int release;
} image_gate;

static void image_hold(void* arg) {
  image_gate* g = arg;
  if (atomic_fetch_sub(&g->pass, 1) > 0) return;
  atomic_store(&g->held, 1);
  while (!atomic_load(&g->release)) test_sleep_ms(1);
}

static int image_wait_held(image_gate* g) {
  for (int i = 0; i < 60000 && !atomic_load(&g->held); ++i) test_sleep_ms(1);
  return atomic_load(&g->held);
}

static void cp_path(const char* dir, const char* name, char out[800]) {
  snprintf(out, 800, "%s/%s", dir, name);
}

/* The newest valid slot's text, or "". */
static const char* cp_newest_text(const char* dir) {
  static char text[1 << 20];
  text[0] = '\0';
  const perf_slot a = perf_read_slot(dir, 'a');
  const perf_slot b = perf_read_slot(dir, 'b');
  if (!a.valid && !b.valid) return text;
  const int use_b = b.valid && (!a.valid || b.sequence > a.sequence);
  char path[800];
  cp_path(dir, use_b ? "checkpoint-b.json" : "checkpoint-a.json", path);
  if (read_file_for_test(path, text, sizeof(text)) == 0) text[0] = '\0';
  return text;
}

/* Waits until performance.json lists `count` layers, and returns its text. */
static const char* cp_wait_sidecar_layers(const char* dir, int count) {
  static char text[1 << 20];
  char path[800];
  cp_path(dir, "performance.json", path);
  for (int i = 0; i < 2000; ++i) {
    if (read_file_for_test(path, text, sizeof(text)) > 0 &&
        count_layer_entries_for_test(text) == count) {
      return text;
    }
    test_sleep_ms(10);
  }
  CHECK(!"the sidecar lists the layers");
  return text;
}

static void test_checkpoint_describes_each_layer(void) {
  printf("test_checkpoint_describes_each_layer\n");
  le_engine* e = le_engine_create();
  le_engine_configure(e, 48000, 1, 2, 1000);
  const char* dir = perf_test_dir();
  perf_remove_slots(dir);
  CHECK(perf_arm_checkpointed(e, dir, NULL, NULL, 0) == LE_OK);
  drain(e);
  perf_pump_stereo(e, 100);
  CHECK(perf_wait_flushed(dir, 100));

  CHECK(le_perf_checkpoint_now_for_test(e) == 1);
  const char* text = cp_newest_text(dir);
  CHECK(strstr(text, "\"version\": 2,") != NULL);
  CHECK(strstr(text, "\"log_overruns\": 0,") != NULL);
  CHECK(strstr(text, "\"layers\": [],") != NULL);

  /* Every kind, one of them with a heard image, and both log rings short. */
  atomic_store(&e->a_perf_log_overruns, 2u);
  atomic_store(&e->a_perf_log_ctrl_overruns, 3u);
  CHECK(cp_stage(e, 0, 0, 4, 10, 0) == 1);
  CHECK(cp_stage(e, 1, 1, 5, 20, 1) == 1);
  CHECK(cp_stage(e, 2, 2, 6, 30, 0) == 1);
  const char* sidecar = cp_wait_sidecar_layers(dir, 3);
  CHECK(le_perf_checkpoint_now_for_test(e) == 1);
  text = cp_newest_text(dir);
  CHECK(strstr(text, "\"log_overruns\": 5,") != NULL);
  static const char* const entries[3] = {
      "{\"channel\": 0, \"slot\": 4, \"generation\": 3, \"frame\": 4800, "
      "\"frame_count\": 10, \"lane_count\": 1, \"kind\": 0, \"restore_id\": 0, "
      "\"filename\": \"layer-0-4800-4.pcm\"}",
      "{\"channel\": 1, \"slot\": 5, \"generation\": 3, \"frame\": 4800, "
      "\"frame_count\": 20, \"lane_count\": 1, \"kind\": 1, \"restore_id\": 7, "
      "\"filename\": \"restore-1-7.pcm\", \"heard_mask\": 1}",
      "{\"channel\": 2, \"slot\": 6, \"generation\": 3, \"frame\": 4800, "
      "\"frame_count\": 30, \"lane_count\": 1, \"kind\": 2, \"restore_id\": 0, "
      "\"filename\": \"played-2-4800-6.pcm\"}"};
  const char* after = text;
  for (int i = 0; i < 3; ++i) {
    CHECK(strstr(sidecar, entries[i]) != NULL);
    const char* at = strstr(after, entries[i]);
    CHECK(at != NULL); /* and in the order they were written */
    if (at != NULL) after = at;
  }
  CHECK(count_layer_entries_for_test(text) == 3);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_engine_destroy(e);
}

/* A layer is named only when its file is whole and on the device: not while
 * its file is being written, and not when its sync fails, which
 * leaves the slot that stands. */
static void test_checkpoint_names_no_layer_before_it_is_safe(void) {
  printf("test_checkpoint_names_no_layer_before_it_is_safe\n");
  le_engine* e = le_engine_create();
  le_engine_configure(e, 48000, 1, 2, 1000);
  const char* dir = perf_test_dir();
  perf_remove_slots(dir);
  CHECK(perf_arm_checkpointed(e, dir, NULL, NULL, 0) == LE_OK);
  drain(e);
  perf_pump_stereo(e, 100);
  CHECK(perf_wait_flushed(dir, 100));

  /* The writer is held after the file's first block. */
  image_gate gate = {.pass = 1};
  char path[800];
  cp_path(dir, "layer-0-4800-1.pcm", path);
  remove(path);
  le_perf_drain_set_image_hook_for_test(image_hold, &gate);
  CHECK(cp_stage(e, 0, 0, 1, 3 * LE_IMAGE_CHUNK_SAMPLES, 0) == 1);
  CHECK(image_wait_held(&gate));
  CHECK(file_size_for_test(path) >= 0);
  /* Cycles end meanwhile, and none of them lists it. */
  perf_pump_stereo(e, 100);
  CHECK(perf_wait_flushed(dir, 200));
  CHECK(le_perf_checkpoint_now_for_test(e) == 1);
  CHECK(strstr(cp_newest_text(dir), "\"layers\": [],") != NULL);
  atomic_store(&gate.release, 1);
  cp_wait_sidecar_layers(dir, 1);
  CHECK(le_perf_checkpoint_now_for_test(e) == 1);
  CHECK(count_layer_entries_for_test(cp_newest_text(dir)) == 1);

  le_perf_drain_set_image_hook_for_test(NULL, NULL);
  CHECK(cp_stage(e, 0, 0, 2, 10, 0) == 1);
  cp_wait_sidecar_layers(dir, 2);
  const unsigned long long standing = perf_newest_slot(dir).sequence;
  cp_path(dir, "layer-0-4800-2.pcm", path);
  CHECK(remove(path) == 0);
  CHECK(le_perf_checkpoint_now_for_test(e) == 0);
  CHECK(perf_newest_slot(dir).sequence == standing);
  CHECK(count_layer_entries_for_test(cp_newest_text(dir)) == 1);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_engine_destroy(e);
}

/* The most layers a take lists, each with the longest entry the engine could
 * write, still make a slot; the one after them is in neither list. */
static void test_checkpoint_holds_the_most_layers(void) {
  printf("test_checkpoint_holds_the_most_layers\n");
  le_perf_layer widest = {INT32_MIN,  INT32_MIN, UINT32_MAX, INT32_MIN,
                          UINT32_MAX, UINT64_MAX, INT32_MIN, INT32_MIN,
                          UINT32_MAX, ""};
  memset(widest.filename, 'x', sizeof(widest.filename) - 1);
  char entry[LE_PERF_LAYER_JSON_MAX];
  CHECK(le_perf_layer_json(&widest, entry, sizeof(entry)) <
        LE_PERF_LAYER_JSON_MAX);

  char dir[700];
  snprintf(dir, sizeof(dir), "%s/many-layers", perf_test_dir());
  le_engine* e = le_engine_create();
  le_engine_configure(e, 48000, 1, 2, 1000);
  CHECK(perf_arm_checkpointed(e, dir, NULL, NULL, 0) == LE_OK);
  drain(e);
  perf_pump_stereo(e, 100);
  const int most = (int)LE_LAYER_STAGING_RING_CAPACITY;
  int pushed = 0;
  while (pushed < most + 1) {
    const le_staged_layer layer = {.channel = 7, .slot = pushed,
                                   .generation = UINT32_MAX,
                                   .frame = UINT64_MAX, .frame_count = 1,
                                   .heard_mask = 1};
    if (perf_stage_image(e, layer, 0.0f)) {
      ++pushed;
    } else { /* full: the drain takes them at its next cycle */
      test_sleep_ms(10);
    }
  }
  cp_wait_sidecar_layers(dir, most);
  CHECK(le_perf_disarm(e) == LE_OK);
  const char* text = cp_newest_text(dir);
  CHECK(count_layer_entries_for_test(text) == most);
  printf("  %d layers: a slot of %zu bytes\n", most, strlen(text));
  le_engine_destroy(e);
}
