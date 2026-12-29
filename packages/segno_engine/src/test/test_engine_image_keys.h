/* A track's image keys (le_engine_export_image_keys, SEG-138): a session save
 * tells by them whether the images it saved before are still held, so a key
 * must follow its image through every history motion, and must never be found
 * on other audio. */

#define IK_MAX 16

static int32_t ik_read(le_engine* e, int32_t ch, uint32_t* keys) {
  memset(keys, 0, IK_MAX * sizeof(uint32_t));
  const int32_t n = le_engine_export_image_keys(e, ch, keys, IK_MAX);
  CHECK(n >= 0 && n <= IK_MAX);
  for (int32_t i = 0; i < n; ++i) CHECK(keys[i] != 0u);
  return n;
}

static int ik_has(le_engine* e, int32_t ch, uint32_t key) {
  uint32_t keys[IK_MAX];
  const int32_t n = ik_read(e, ch, keys);
  for (int32_t i = 0; i < n; ++i) {
    if (keys[i] == key) return 1;
  }
  return 0;
}

/* Overdubs `passes` whole passes from the loop top. */
static void ik_dub(le_engine* e, int passes) {
  float out[64];
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < passes; ++i) {
    process_const(e, 0.5f, LOOP_N, out);
    le_engine_drain_events(e); /* files the pass and posts the next shadow */
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  settle_dub(e);
}

static void test_image_keys_follow_their_images(void) {
  printf("test_image_keys_follow_their_images\n");
  le_engine* e = make_configured_engine();
  float out[64];
  uint32_t k[IK_MAX];
  record_base_loop(e, 1.0f);
  CHECK(ik_read(e, 0, k) == 1);
  const uint32_t base = k[0];

  /* An overdub on top keeps the take, one image down. */
  ik_dub(e, 1);
  CHECK(ik_read(e, 0, k) == 2);
  CHECK(k[0] == base);
  const uint32_t dub = k[1];
  /* Reading them again names nothing anew. */
  CHECK(ik_read(e, 0, k) == 2 && k[0] == base && k[1] == dub);

  /* Undo and Redo keep both; Undo to empty and Clear bring the take back
   * under its own. */
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(ik_read(e, 0, k) == 2 && k[0] == base && k[1] == dub);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_redo(e, 0) == LE_OK);
  drain(e);
  CHECK(ik_read(e, 0, k) == 2 && k[0] == base && k[1] == dub);
  CHECK(le_engine_redo(e, 0) == LE_OK);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  CHECK(ik_has(e, 0, base) && ik_has(e, 0, dub));

  /* A long overdub's middle images are named, each on its own, and keep the
   * names they were given. */
  ik_dub(e, 3);
  const int32_t n = ik_read(e, 0, k);
  CHECK(n >= 5);
  for (int32_t i = 0; i < n; ++i) {
    for (int32_t j = 0; j < i; ++j) CHECK(k[i] != k[j]);
  }
  uint32_t before[IK_MAX];
  memcpy(before, k, sizeof(before));
  ik_dub(e, 1);
  CHECK(ik_read(e, 0, k) == n + 1);
  for (int32_t i = 0; i < n; ++i) CHECK(k[i] == before[i]);

  /* A Peel, and its Undo, only move them. */
  CHECK(le_engine_peel(e, 0) == LE_OK);
  for (int32_t i = 0; i < n; ++i) CHECK(ik_has(e, 0, before[i]));
  CHECK(ik_has(e, 0, k[n]));
  CHECK(le_engine_undo(e, 0) == LE_OK);
  for (int32_t i = 0; i < n; ++i) CHECK(ik_has(e, 0, before[i]));
  CHECK(ik_has(e, 0, k[n]));

  /* A new overdub after an Undo retires what the Undo put aside. */
  CHECK(le_engine_undo(e, 0) == LE_OK);
  const uint32_t undone = k[n];
  CHECK(ik_has(e, 0, undone));
  ik_dub(e, 1);
  CHECK(!ik_has(e, 0, undone));

  /* A take recorded in place of a cleared one shares nothing with it. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  process_const(e, 0.0f, LOOP_N, out);
  record_base_loop(e, 0.25f);
  CHECK(ik_read(e, 0, k) == 1);
  CHECK(k[0] != base && k[0] != dub);
  for (int32_t i = 0; i < n; ++i) CHECK(k[0] != before[i]);
  /* Nor one recorded into the slot an Undo to empty left live. */
  const uint32_t undone_take = k[0];
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  record_base_loop(e, 0.75f);
  CHECK(ik_read(e, 0, k) == 1 && k[0] != undone_take);

  CHECK(le_engine_export_image_keys(NULL, 0, k, 1) == LE_ERR_INVALID);
  CHECK(le_engine_export_image_keys(e, LE_MAX_TRACKS, k, 1) == LE_ERR_INVALID);
  CHECK(le_engine_export_image_keys(e, 0, NULL, 1) == LE_ERR_INVALID);
  CHECK(le_engine_export_image_keys(e, 0, NULL, 0) == 1); /* the count */
  le_engine_destroy(e);
}

/* An image carries the take's key only when it is the take, or the take would
 * read as held while no image holds it. */
static void test_image_keys_never_name_a_written_over_take(void) {
  printf("test_image_keys_never_name_a_written_over_take\n");
  float out[64];
  uint32_t k[IK_MAX];
  {
    /* A re-punch before the first pass's layer is filled
     * (test_repunch_before_the_layer_is_filled): that layer is the take, and
     * the second one is not. */
    le_engine* e = make_configured_engine();
    record_base_loop(e, 1.0f);
    CHECK(ik_read(e, 0, k) == 1);
    const uint32_t base = k[0];
    CHECK(le_engine_record(e, 0) == LE_OK);
    process_const(e, 0.5f, 2, out);
    CHECK(le_engine_record(e, 0) == LE_OK);
    drain(e);
    process_const(e, 0.0f, 1, out);
    ik_dub(e, 1);
    CHECK(ik_read(e, 0, k) == 3);
    CHECK(k[0] == base && k[1] != base && k[2] != base);
    le_engine_destroy(e);
  }
  {
    /* A first pass that had no shadow, and a spare for the second. */
    le_engine* e = make_configured_engine();
    record_base_loop(e, 1.0f);
    CHECK(ik_read(e, 0, k) == 1);
    const uint32_t base = k[0];
    CHECK(le_engine_record(e, 0) == LE_OK);
    drain(e);
    le_track* t = &e->tracks[0];
    const int32_t slot = t->dub_slot;
    CHECK(slot >= 0);
    t->dub_slot = -1;
    t->dub_spare = -1;
    process_const(e, 0.5f, 2, out);
    t->dub_spare = slot;
    process_const(e, 0.5f, 2 * LOOP_N - 2, out);
    CHECK(le_engine_record(e, 0) == LE_OK);
    drain(e);
    settle_dub(e);
    CHECK(ik_read(e, 0, k) >= 2);
    CHECK(!ik_has(e, 0, base));
    le_engine_destroy(e);
  }
}

/* A device that goes away partway through an overdub's first pass puts the
 * take back sample for sample, so it comes back under its key; one that goes
 * away in the second pass puts back the first, which no key named. */
static void test_image_keys_survive_a_reopen(void) {
  printf("test_image_keys_survive_a_reopen\n");
  float out[64];
  uint32_t k[IK_MAX];
  le_engine* e = make_configured_engine();
  record_base_loop(e, 1.0f);
  CHECK(ik_read(e, 0, k) == 1);
  const uint32_t base = k[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  process_const(e, 0.5f, 2, out);
  CHECK(reopen_same(e) == LE_REOPEN_RETAINED);
  CHECK(ik_read(e, 0, k) == 1 && k[0] == base);

  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  process_const(e, 0.5f, LOOP_N, out);
  le_engine_drain_events(e);
  process_const(e, 0.5f, 2, out);
  CHECK(reopen_same(e) == LE_REOPEN_RETAINED);
  CHECK(ik_read(e, 0, k) == 2 && k[0] == base && k[1] != base);
  le_engine_destroy(e);
}

/* A punch-in that writes nothing, ended by a second press in the same block or
 * by the device, leaves the take under its key. */
static void test_image_keys_survive_an_unwritten_punch_in(void) {
  printf("test_image_keys_survive_an_unwritten_punch_in\n");
  uint32_t k[IK_MAX];
  le_engine* e = make_configured_engine();
  record_base_loop(e, 1.0f);
  CHECK(ik_read(e, 0, k) == 1);
  const uint32_t base = k[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  settle_dub(e);
  CHECK(ik_read(e, 0, k) == 1 && k[0] == base);
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  CHECK(reopen_same(e) == LE_REOPEN_RETAINED);
  CHECK(ik_read(e, 0, k) == 1 && k[0] == base);
  le_engine_destroy(e);
}

/* A slot that held an undone overdub and is handed out for a new one never
 * comes back under the undone one's key, even when the device goes away with
 * the new pass complete but not handed off. */
static void test_image_keys_of_a_frozen_pass(void) {
  printf("test_image_keys_of_a_frozen_pass\n");
  float out[64];
  uint32_t k[IK_MAX];
  le_engine* e = make_configured_engine();
  record_base_loop(e, 1.0f);
  ik_dub(e, 1);
  CHECK(ik_read(e, 0, k) == 2);
  const uint32_t base = k[0];
  const uint32_t undone = k[1];
  /* A Clear takes the standing shadows back, so the punch-in picks slots. */
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e); /* the block that may still play it is over */
  CHECK(ik_has(e, 0, undone));
  const int32_t freed = e->tracks[0].redo_stack[e->tracks[0].redo_count - 1].slot;
  const le_record_image image = {
      .revision = 1, .lane_mask = 1, .gain = {1.0f}};
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_track* t = &e->tracks[0];
  int handed_out = 0;
  for (int32_t i = 0; i < t->outstanding_count; ++i) {
    handed_out |= t->outstanding_slots[i] == freed;
  }
  CHECK(handed_out);
  CHECK(atomic_load(&t->a_slot_key[freed]) == 0u);
  /* A full event ring: the first pass parks, the second stays in its slot
   * (test_reopen_files_two_complete_passes). */
  le_command junk = {0};
  junk.code = 9999;
  while (le_ring_push(&e->evt_ring, junk)) {
  }
  process_const(e, 0.5f, 2 * LOOP_N, out);
  CHECK(layer_waiting(t));
  CHECK(reopen_same(e) == LE_REOPEN_RETAINED);
  CHECK(ik_read(e, 0, k) == 3 && k[0] == base);
  CHECK(!ik_has(e, 0, undone));
  le_engine_destroy(e);
}

/* A Record press the engine refuses takes no key from the cleared take it
 * would have recorded over. */
static void test_image_keys_survive_a_refused_record(void) {
  printf("test_image_keys_survive_a_refused_record\n");
  uint32_t before[IK_MAX];
  uint32_t k[IK_MAX];
  le_engine* e = make_configured_engine();
  float out[64];
  record_base_loop(e, 1.0f);
  ik_dub(e, 2);
  /* Another track keeps the grid, so the new take would zero its slot. */
  CHECK(le_engine_record(e, 1) == LE_OK);
  process_const(e, 1.0f, LOOP_N, out);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  const int32_t n = ik_read(e, 0, before);
  CHECK(n == 3);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  /* The callback has not applied the Clear yet, so the press is refused,
   * having looked at a slot the cleared take's layers hold. */
  CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
  const le_record_image image = {
      .revision = 1, .lane_mask = 1, .gain = {1.0f}};
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_ERR_NOT_READY);
  drain(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  /* The Clear itself is on the Redo side, over the same take. */
  CHECK(ik_read(e, 0, k) >= n);
  for (int32_t i = 0; i < n; ++i) CHECK(k[i] == before[i]);
  le_engine_destroy(e);
}

/* A length edit and a Bounce keep the image they put aside, and give it back
 * under its own key. */
static void test_image_keys_survive_length_and_bounce(void) {
  printf("test_image_keys_survive_length_and_bounce\n");
  uint32_t k[IK_MAX];
  le_engine* e = bb_fit_fixture();
  CHECK(ik_read(e, 1, k) == 1);
  const uint32_t whole = k[0];
  CHECK(len_edit(e, 1, LE_LENGTH_FIRST_HALF) == LE_OK);
  CHECK(ik_read(e, 1, k) == 2);
  CHECK(k[0] == whole);
  const uint32_t half = k[1];
  CHECK(le_engine_undo(e, 1) == LE_OK);
  len_settle(e);
  CHECK(ik_read(e, 1, k) == 2 && k[0] == whole && k[1] == half);
  CHECK(le_engine_redo(e, 1) == LE_OK);
  len_settle(e);
  CHECK(ik_read(e, 1, k) == 2 && k[0] == whole && k[1] == half);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  len_settle(e);

  const uint32_t job = bb_render(e, 0x3);
  const le_mix_settings two = bb_lanes(1, 2);
  CHECK(bb_bounce(e, job, 1, &two) == LE_OK);
  /* A save carries nothing under a Bounce, so the take is not listed. */
  CHECK(!ik_has(e, 1, whole));
  CHECK(bb_recover(e, 1, 0, NULL, 0, NULL) == LE_OK);
  CHECK(ik_has(e, 1, whole));
  le_engine_destroy(e);
}

/* A Bounce with Clear sources puts its sources aside, and its Undo brings each
 * back under its own key. */
static void test_image_keys_survive_a_bounce_with_clear_sources(void) {
  printf("test_image_keys_survive_a_bounce_with_clear_sources\n");
  uint32_t k[IK_MAX];
  le_engine* e = bg_fixture();
  CHECK(ik_read(e, 0, k) == 1);
  const uint32_t a = k[0];
  CHECK(ik_read(e, 1, k) == 1);
  const uint32_t c = k[0];
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  drain(e);
  const uint32_t job = bg_render(e, 0x3, LE_RENDER_CUT);
  CHECK(bg_bounce(e, job, 2) == LE_OK);
  CHECK(ik_read(e, 2, k) >= 1);
  const uint32_t result = k[0];
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  bg_takes_intact(e);
  CHECK(ik_has(e, 0, a));
  CHECK(ik_has(e, 1, c));
  CHECK(bb_recover(e, 2, 1, NULL, 0, NULL) == LE_OK);
  CHECK(ik_has(e, 2, result));
  CHECK(bb_recover(e, 2, 0, NULL, 0, NULL) == LE_OK);
  CHECK(ik_has(e, 0, a));
  CHECK(ik_has(e, 1, c));
  le_engine_destroy(e);
}

/* Imported layers are named too, and no key of the take that stood in their
 * slots before is left on them. */
static void test_image_keys_of_an_import_are_new(void) {
  printf("test_image_keys_of_an_import_are_new\n");
  uint32_t before[IK_MAX];
  uint32_t k[IK_MAX];
  le_engine* e = make_configured_engine();
  record_base_loop(e, 1.0f);
  ik_dub(e, 2);
  const int32_t n = ik_read(e, 0, before);
  CHECK(n == 3);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  float pcm[LOOP_N];
  const int32_t kinds[3] = {LE_HIST_LAYER, LE_HIST_LAYER, LE_HIST_LAYER};
  const int32_t none[3] = {0, 0, 0};
  const int32_t lens[4] = {LOOP_N, LOOP_N, LOOP_N, LOOP_N};
  for (int32_t o = 0; o < 4; ++o) {
    for (int i = 0; i < LOOP_N; ++i) pcm[i] = 0.1f * (float)(o + 1);
    CHECK(le_engine_import_layer(e, 0, 0, o, pcm, LOOP_N) == LE_OK);
  }
  CHECK(le_engine_finalize_history(e, 0, kinds, none, none, 3, 2, lens, 4) ==
        LE_OK);
  CHECK(le_engine_commit_session(e, LOOP_N, 0) == LE_OK);
  drain(e);
  CHECK(ik_read(e, 0, k) == 4);
  for (int32_t i = 0; i < 4; ++i) {
    for (int32_t j = 0; j < n; ++j) CHECK(k[i] != before[j]);
  }
  /* They hold through an Undo and a Redo as recorded ones do. */
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(le_engine_redo(e, 0) == LE_OK);
  uint32_t again[IK_MAX];
  CHECK(ik_read(e, 0, again) == 4);
  CHECK(memcmp(k, again, sizeof(k)) == 0);
  le_engine_destroy(e);
}
