#include "perf_checkpoint.h" /* le_perf_layer_json */

/* The layers a checkpoint describes (SEG-327): each with the entry
 * performance.json has for it, and only once its file is closed and synced. */

/* A staged layer of `frames` frames on one lane, as the control thread hands
 * it over. */
static le_staged_layer cp_layer(int32_t channel, int16_t kind, int32_t slot,
                                int32_t frames, uint32_t heard_mask) {
  le_staged_layer entry = {.channel = channel, .kind = kind, .slot = slot,
                           .restore_id = kind == 1 ? 7u : 0u,
                           .generation = 3, .frame = 4800,
                           .frame_count = frames, .lane_count = 1,
                           .heard_mask = heard_mask};
  entry.lane_pcm[0] =
      calloc((size_t)frames * (heard_mask != 0u ? 3u : 1u), sizeof(float));
  CHECK(entry.lane_pcm[0] != NULL);
  return entry;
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
  le_layer_staging_ring* ring = &e->perf.layer_staging_ring;
  CHECK(le_layer_staging_ring_push(ring, cp_layer(0, 0, 4, 10, 0)) == 1);
  CHECK(le_layer_staging_ring_push(ring, cp_layer(1, 1, 5, 20, 1)) == 1);
  CHECK(le_layer_staging_ring_push(ring, cp_layer(2, 2, 6, 30, 0)) == 1);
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
 * the cycle that wrote it is unfinished, and not when its sync fails, which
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

  /* Two stalls: the layer is staged while the first holds the drain, so the
   * second holds the very cycle that wrote its file. */
  perf_stall_ctx ctx[2];
  for (int i = 0; i < 2; ++i) {
    atomic_init(&ctx[i].entered, 0);
    atomic_init(&ctx[i].released, 0);
  }
  char path[800];
  cp_path(dir, "layer-0-4800-1.pcm", path);
  remove(path);
  for (int i = 0; i < 2; ++i) {
    le_perf_drain_set_mid_cycle_hook_for_test(perf_mid_cycle_stall, &ctx[i]);
    if (i == 1) atomic_store(&ctx[0].released, 1);
    for (int k = 0; k < 2000 && !atomic_load(&ctx[i].entered); ++k) {
      test_sleep_ms(1);
    }
    CHECK(atomic_load(&ctx[i].entered));
    if (i == 0) {
      CHECK(le_layer_staging_ring_push(&e->perf.layer_staging_ring,
                                       cp_layer(0, 0, 1, 10, 0)) == 1);
    }
  }
  CHECK(file_size_for_test(path) == 40);
  CHECK(le_perf_checkpoint_now_for_test(e) == 1);
  CHECK(strstr(cp_newest_text(dir), "\"layers\": [],") != NULL);
  atomic_store(&ctx[1].released, 1);
  le_perf_drain_set_mid_cycle_hook_for_test(NULL, NULL);
  cp_wait_sidecar_layers(dir, 1);
  CHECK(le_perf_checkpoint_now_for_test(e) == 1);
  CHECK(count_layer_entries_for_test(cp_newest_text(dir)) == 1);

  CHECK(le_layer_staging_ring_push(&e->perf.layer_staging_ring,
                                   cp_layer(0, 0, 2, 10, 0)) == 1);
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
    le_staged_layer layer = cp_layer(7, 0, pushed, 1, 1);
    layer.generation = UINT32_MAX;
    layer.frame = UINT64_MAX;
    if (le_layer_staging_ring_push(&e->perf.layer_staging_ring, layer) == 1) {
      ++pushed;
    } else { /* full: the drain takes them at its next cycle */
      le_staged_layer_free(&layer);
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
