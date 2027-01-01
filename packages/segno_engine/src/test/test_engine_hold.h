/* Images a save reads while the player plays on (engine_hold.h, SEG-300).
 * Included by test_engine_core.c after test_engine_memory.h, whose engines it
 * uses. */
#include "engine_hold.h"

#define HOLD_MAX 24
#define HOLD_BLOCK 512

typedef struct hold_ref {
  int32_t id;
  int32_t ch;
  int32_t len;
  int loop;
  int cut; /* a Clear cut off an overdub since: only then may the loop go */
  uint32_t stamp;
  uint32_t rev; /* the track's, when it was copied */
  float* pcm[3]; /* the clean image, and the heard one's sides */
} hold_ref;

/* Whether the track can be captured by a save now. */
static int hold_settled(mem_pair* p, int32_t ch) {
  le_engine* e = p->b;
  le_engine_drain_events(p->a);
  le_engine_drain_events(e);
  return le_track_settled_key(&e->tracks[ch]) != 0u &&
         load_i32(&e->tracks[ch].lanes[0].a_len) > 0 &&
         e->commands_posted <= atomic_load_explicit(&e->a_commands_published,
                                                    memory_order_acquire);
}

/* Whether an overdub of the track is under way, or its layer on its way. */
static int hold_moves(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  return load_i32(&t->a_state) == LE_TRACK_OVERDUBBING ||
         load_i32(&t->a_layer_in_flight) || load_i32(&t->a_pending);
}

/* The image as the engine has it now, whole. */
static int hold_copy(le_engine* e, hold_ref* r) {
  static float clean[MEM_CAP], heard[2 * MEM_CAP];
  uint32_t a = 0, b = 0;
  const int32_t n = le_engine_hold_read(e, r->id, 0, 0, 0, MEM_CAP, clean, &a);
  const int32_t h = le_engine_hold_read(e, r->id, 0, 1, 0, MEM_CAP, heard, &b);
  if (n <= 0 || h < 0) return 0;
  r->len = n;
  r->stamp = a;
  r->rev = le_engine_track_audio_rev(e, r->ch);
  for (int p = 0; p < 3; ++p) {
    free(r->pcm[p]);
    r->pcm[p] = NULL;
    if (p > 0 && h == 0) continue;
    r->pcm[p] = (float*)malloc((size_t)n * sizeof(float));
    for (int32_t f = 0; f < n; ++f) {
      r->pcm[p][f] = p == 0 ? clean[f] : heard[2 * f + p - 1];
    }
  }
  return 1;
}

static void hold_release(le_engine* e, hold_ref* r) {
  CHECK(le_engine_hold_release(e, r->id) == LE_OK);
  for (int p = 0; p < 3; ++p) free(r->pcm[p]);
  *r = (hold_ref){0};
}

/* Reads a block anywhere in [r] and compares it with what was held. */
static int32_t hold_check(mem_pair* p, hold_ref* r) {
  float buf[2 * HOLD_BLOCK];
  uint32_t stamp = 0;
  const int heard = r->pcm[1] != NULL && mem_rand(p) % 2u;
  const int32_t at = (int32_t)(mem_rand(p) % (uint32_t)r->len);
  const int32_t n = le_engine_hold_read(p->b, r->id, 0, heard, at, HOLD_BLOCK,
                                        buf, &stamp);
  if (n < 0) {
    if (n == LE_ERR_NOT_FOUND && r->loop && !r->cut) {
      mem_fail(p, "a held loop is gone", r->ch, __LINE__);
    } else if (n != LE_ERR_NOT_FOUND && n != LE_ERR_NOT_READY) {
      mem_fail(p, "a held image cannot be read", r->ch, __LINE__);
    }
    return n;
  }
  /* While the effects' tail is being added, or once an ending was, what was
   * read before is read again. */
  if (stamp != r->stamp ||
      (heard && (atomic_load(&p->b->heard_tail[r->ch]) != NULL ||
                 le_engine_track_audio_rev(p->b, r->ch) != r->rev))) {
    (void)hold_copy(p->b, r);
    return n;
  }
  for (int32_t f = 0; f < n; ++f) {
    const int same = heard ? buf[2 * f] == r->pcm[1][at + f] &&
                                 buf[2 * f + 1] == r->pcm[2][at + f]
                           : buf[f] == r->pcm[0][at + f];
    if (!same) {
      mem_fail(p, "a held image changed", r->ch, __LINE__);
      break;
    }
  }
  return n;
}

/* Any presses at all, in two engines: one's images are held and read all the
 * while, and it plays and steps back exactly as the other. */
static void hold_random_presses(uint32_t seed, int64_t* reads, int64_t* lost) {
  static const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC,
                                  LE_LOOPER_MODE_FREE, LE_LOOPER_MODE_SONG,
                                  LE_LOOPER_MODE_BAND};
  const int heard = (seed & 1u) != 0;
  mem_pair p = mem_open(modes[seed % 5u], heard, seed);
  if (seed / 10u % 2u) mem_open_session(&p, modes[seed % 5u]); /* SEG-288 */
  /* As with a device: what is on its way will arrive. */
  atomic_store(&p.a->a_running, 1);
  atomic_store(&p.b->a_running, 1);
  hold_ref refs[HOLD_MAX] = {{0}};
  /* A save reads one image after another: some are left alone for long. */
  const uint32_t seldom = seed % 3u == 0 ? 12u : 1u;
  for (int i = 0; i < 120 && !p.failed; ++i) {
    int moves[LE_MAX_TRACKS];
    for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) moves[c] = hold_moves(p.b, c);
    mem_random_op(&p, heard);
    for (int k = 0; k < HOLD_MAX; ++k) {
      if (moves[refs[k].ch] && le_effective_state(&p.b->tracks[refs[k].ch]) ==
                                   LE_TRACK_EMPTY) {
        refs[k].cut = 1;
      }
    }
    mem_end_way_back(&p);
    mem_run(&p, 1 + (int)(mem_rand(&p) % 900u), 64);
    const int32_t ch = (int32_t)(mem_rand(&p) % 3u);
    if (mem_rand(&p) % 4u == 0 && hold_settled(&p, ch)) {
      const int32_t live = p.b->tracks[ch].undo_count;
      for (int k = 0; k < HOLD_MAX; ++k) {
        if (refs[k].id != 0) continue;
        const int32_t o = mem_rand(&p) % 2u ? live
                              : (int32_t)(mem_rand(&p) % (uint32_t)(live + 1));
        const int32_t id = le_engine_hold_image(p.b, ch, o);
        if (id <= 0) break;
        refs[k] = (hold_ref){.id = id, .ch = ch};
        /* An ordinal is the live one only without a Bounce beneath it. */
        for (int32_t j = 0; j < p.b->hold_cap; ++j) {
          if (p.b->holds[j].id == id) refs[k].loop = p.b->holds[j].loop;
        }
        if (!hold_copy(p.b, &refs[k])) hold_release(p.b, &refs[k]);
        break;
      }
    }
    for (int k = 0; k < HOLD_MAX; ++k) {
      if (refs[k].id == 0 || mem_rand(&p) % seldom != 0) continue;
      const int32_t n = hold_check(&p, &refs[k]);
      *reads += n > 0;
      *lost += n == LE_ERR_NOT_FOUND;
      if (n == LE_ERR_NOT_FOUND || mem_rand(&p) % 24u == 0) {
        hold_release(p.b, &refs[k]);
      }
    }
    mem_check(&p);
  }
  if (p.failed) printf("  seed %u\n", seed);
  for (int k = 0; k < HOLD_MAX; ++k) {
    if (refs[k].id != 0) hold_release(p.b, &refs[k]);
  }
  CHECK(p.b->hold_live == 0);
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      CHECK(p.b->tracks[c].held[s] == 0);
    }
  }
  atomic_store(&p.a->a_running, 0);
  atomic_store(&p.b->a_running, 0);
  mem_close(&p);
}

static void test_hold_random_presses(void) {
  printf("test_hold_random_presses\n");
  int64_t reads = 0, lost = 0;
  for (uint32_t seed = 1; seed <= 20; ++seed) {
    hold_random_presses(seed, &reads, &lost);
  }
  CHECK(reads > 1000);
  CHECK(lost > 0); /* steps that gave way */
}

/* A loop that is being saved is undone or cleared, and then Clear is pressed on
 * the track, which is empty by then: its audio is still there, and is read. */
static void test_hold_survives_a_clear_of_an_empty_track(void) {
  printf("test_hold_survives_a_clear_of_an_empty_track\n");
  int32_t (*const presses[])(le_engine*, int32_t) = {
      le_engine_undo, le_engine_clear, le_engine_clear_undoable};
  for (int first = 0; first < 3; ++first) {
    for (int then = 1; then < 3; ++then) {
      le_engine* e = mem_rig(1 << 30, 4 * MEM_LOOP, 0);
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, .25f, MEM_LOOP, NULL);
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 2 * MEM_LOOP, NULL);
      const int32_t id = le_engine_hold_image(e, 0, 0);
      CHECK(id > 0);
      CHECK(presses[first](e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 2048, NULL);
      CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_EMPTY);
      CHECK(presses[then](e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 2048, NULL);
      float buf[HOLD_BLOCK];
      uint32_t stamp = 0;
      CHECK(le_engine_hold_read(e, id, 0, 0, 8192, HOLD_BLOCK, buf, &stamp) ==
            HOLD_BLOCK);
      CHECK(fabsf(buf[0] - .25f) < 1e-5f);
      CHECK(le_engine_hold_release(e, id) == LE_OK);
      mem_rig_close(e);
    }
  }
}

/* A Clear and a new take while the loop is being saved: the old one is read to
 * its end, also in Multi, where the first take keeps the track's buffer. */
static void test_hold_survives_clear_and_a_new_take(void) {
  printf("test_hold_survives_clear_and_a_new_take\n");
  le_engine* e = mem_rig(1 << 30, 4 * MEM_LOOP, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .25f, MEM_LOOP, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * MEM_LOOP, NULL);
  const int32_t id = le_engine_hold_image(e, 0, 0);
  CHECK(id > 0);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .5f, MEM_LOOP, NULL);
  float buf[HOLD_BLOCK];
  uint32_t stamp = 0;
  for (int32_t at = 4096; at < MEM_LOOP - 4096; at += HOLD_BLOCK) {
    CHECK(le_engine_hold_read(e, id, 0, 0, at, HOLD_BLOCK, buf, &stamp) ==
          HOLD_BLOCK);
    CHECK(fabsf(buf[0] - .25f) < 1e-5f);
  }
  /* Memory runs out: the held loop stays. */
  g_mem_budget = 0;
  (void)le_mem_make_room(e, -1, 0, LE_MEM_LOOK);
  CHECK(le_engine_hold_read(e, id, 0, 0, 8192, HOLD_BLOCK, buf, &stamp) ==
        HOLD_BLOCK);
  CHECK(le_engine_hold_release(e, id) == LE_OK);
  CHECK(le_engine_hold_read(e, id, 0, 0, 0, 1, buf, &stamp) == LE_ERR_INVALID);
  CHECK(le_engine_hold_release(e, id) == LE_ERR_INVALID);
  mem_rig_close(e);
}

/* An overdub starts while a block of the loop is copied. The callback raises
 * the track's revision and then changes its key; the read begins between the
 * two, so only the key says afterwards that the block may be mixed. */
static void hold_key_changes(le_engine* e) {
  atomic_fetch_add(&e->tracks[0].a_src_key, 1u);
}

static void test_hold_refuses_a_block_an_overdub_wrote_into(void) {
  printf("test_hold_refuses_a_block_an_overdub_wrote_into\n");
  le_engine* e = mem_rig(1 << 30, 4 * MEM_LOOP, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .25f, MEM_LOOP, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * MEM_LOOP, NULL);
  const int32_t id = le_engine_hold_image(e, 0, 0);
  CHECK(id > 0);
  float buf[HOLD_BLOCK];
  uint32_t stamp = 0;
  CHECK(le_engine_hold_read(e, id, 0, 0, 0, HOLD_BLOCK, buf, &stamp) ==
        HOLD_BLOCK);
  const uint32_t key = atomic_load(&e->tracks[0].a_src_key);
  atomic_fetch_add(&e->tracks[0].a_audio_rev, 1u);
  le_test_hold_copied_hook = hold_key_changes;
  CHECK(le_engine_hold_read(e, id, 0, 0, 0, HOLD_BLOCK, buf, &stamp) ==
        LE_ERR_NOT_READY);
  le_test_hold_copied_hook = NULL;
  atomic_store(&e->tracks[0].a_src_key, key);
  /* No recording of another rate, and none once its track is empty. */
  int32_t rate = 0;
  CHECK(le_engine_hold_recorded(e, id, &rate) == 0);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(le_engine_hold_recorded(e, id, &rate) == 0);
  CHECK(le_engine_hold_release(e, id) == LE_OK);
  mem_rig_close(e);
}

/* Every slot of the track is in use and a save reads them all: an overdub starts
 * as it does without a save. The oldest step goes, for the save too, and no
 * other; the loop is read to its end. */
static void test_hold_full_track_overdubs(int with_image) {
  printf("test_hold_full_track_overdubs %d\n", with_image);
  enum { LEN = 8192 }; /* over a second at this rate, as MEM_LOOP is at its own */
  le_engine* e = mem_rig(INT64_C(1) << 40, 2 * LEN, 0);
  CHECK(le_engine_configure(e, 8000, 1, 2, 2 * LEN) == LE_OK);
  le_track* t = &e->tracks[0];
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .25f, LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .001f, (LE_POOL_SLOTS + 4) * LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * LEN, NULL);
  const int32_t steps = t->undo_count;
  CHECK(steps > LE_POOL_SLOTS - 6);
  uint32_t keys[LE_POOL_SLOTS];
  CHECK(le_engine_export_image_keys(e, 0, keys, LE_POOL_SLOTS) == steps + 1);
  int32_t ids[LE_POOL_SLOTS];
  for (int32_t i = 0; i <= steps; ++i) {
    ids[i] = le_engine_hold_image(e, 0, i);
    CHECK(ids[i] > 0);
  }
  for (int lap = 0; lap < 6; ++lap) {
    if (with_image) {
      const le_record_image image = {
          .revision = 1, .lane_mask = 1, .gain = {1.0f}};
      CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    } else {
      CHECK(le_engine_record(e, 0) == LE_OK);
    }
    mem_rig_run(e, .001f, LEN / 2, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * LEN, NULL);
  }
  uint32_t now[LE_POOL_SLOTS];
  const int32_t left = le_engine_export_image_keys(e, 0, now, LE_POOL_SLOTS);
  /* Six new steps on top of the ones there were, without the oldest. */
  int32_t gone = steps + 1 + 6 - left;
  CHECK(gone > 0);
  for (int32_t i = 0; i + 6 < left; ++i) CHECK(now[i] == keys[i + gone]);
  float buf[HOLD_BLOCK];
  uint32_t stamp = 0;
  int32_t lost = 0;
  for (int32_t i = 0; i <= steps; ++i) {
    const int32_t n =
        le_engine_hold_read(e, ids[i], 0, 0, 0, HOLD_BLOCK, buf, &stamp);
    if (n == LE_ERR_NOT_FOUND) {
      CHECK(i == lost); /* from the oldest on */
      ++lost;
    } else {
      CHECK(n == HOLD_BLOCK);
    }
    CHECK(le_engine_hold_release(e, ids[i]) == LE_OK);
  }
  CHECK(lost > 0 && lost <= gone + 1);
  mem_rig_close(e);
}

/* A session kept at the rate it was recorded at (SEG-288): its images read as
 * the exports give them, whatever happens to their slots meanwhile. A step
 * gives way for memory, with its reference; the loop does not. */
static void test_hold_images_at_their_own_rate(void) {
  printf("test_hold_images_at_their_own_rate\n");
  enum { FRAMES = 4410, LEN = 4800, IMAGES = 4 };
  static float in[FRAMES], pairs[2 * FRAMES];
  static float was[IMAGES][LEN], heard[IMAGES][2 * LEN], now[2 * LEN];
  g_mem_avail = -1;
  le_test_mem_available_hook = mem_avail_fixed;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 2, MEM_CAP) == LE_OK);
  for (int i = 0; i < IMAGES; ++i) {
    for (int f = 0; f < FRAMES; ++f) {
      in[f] = .1f * (float)(i + 1) + 1e-5f * (float)f;
      pairs[2 * f] = -in[f];
      pairs[2 * f + 1] = .5f * in[f];
    }
    le_own_source src = {.lanes = 1, .frames = FRAMES, .rate = 44100, .len = LEN};
    src.pcm[0] = in;
    src.heard[0] = pairs;
    CHECK(le_engine_import_own(e, 0, i, &src) == LE_OK);
  }
  CHECK(finalize_layer_history(e, 0, IMAGES - 1, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  float out[128], none[64] = {0};
  for (int i = 0; i < 8; ++i) {
    le_engine_process(e, out, none, 64);
    le_engine_drain_events(e);
  }
  int32_t ids[IMAGES];
  uint32_t stamp = 0;
  for (int i = 0; i < IMAGES; ++i) {
    CHECK(le_engine_export_layer(e, 0, 0, i, was[i], LEN) == LEN);
    CHECK(le_engine_export_layer_heard(e, 0, 0, i, heard[i], LEN) == LEN);
    ids[i] = le_engine_hold_image(e, 0, i);
    CHECK(ids[i] > 0);
  }
  /* The oldest step goes for memory, and its memory is there at once. */
  const int64_t before = mem_held(e);
  CHECK(mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) == 1);
  CHECK(mem_held(e) < before && e->own_retired == NULL);
  CHECK(le_engine_hold_read(e, ids[0], 0, 0, 0, LEN, now, &stamp) ==
        LE_ERR_NOT_FOUND);
  /* The track is cleared and takes a new loop. */
  CHECK(le_engine_clear(e, 0) == LE_OK);
  for (int i = 0; i < 400; ++i) {
    le_engine_process(e, out, none, 64);
    le_engine_drain_events(e);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 64; ++i) none[i] = .9f;
  for (int i = 0; i < 40; ++i) {
    le_engine_process(e, out, none, 64);
    le_engine_drain_events(e);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 8; ++i) {
    le_engine_process(e, out, none, 64);
    le_engine_drain_events(e);
  }
  for (int i = 1; i < IMAGES; ++i) {
    int32_t n = le_engine_hold_read(e, ids[i], 0, 0, 0, LEN, now, &stamp);
    if (i < IMAGES - 1 && n == LE_ERR_NOT_FOUND) continue;
    CHECK(n == LEN && memcmp(now, was[i], sizeof(was[i])) == 0);
    CHECK(le_engine_hold_read(e, ids[i], 0, 0, 0, 0, NULL, &stamp) == LEN);
    CHECK(le_engine_hold_read(e, ids[i], 0, 1, 0, 0, NULL, &stamp) == LEN);
    n = le_engine_hold_read(e, ids[i], 0, 1, 7, LEN, now, &stamp);
    CHECK(n == LEN - 7);
    CHECK(memcmp(now, heard[i] + 14, (size_t)n * 2 * sizeof(float)) == 0);
  }
  for (int i = 0; i < IMAGES; ++i) {
    CHECK(le_engine_hold_release(e, ids[i]) == LE_OK);
  }
  CHECK(e->hold_live == 0);
  le_engine_destroy(e);
  le_test_mem_available_hook = NULL;
}

static void run_hold_tests(void) {
  test_hold_images_at_their_own_rate();
  test_hold_full_track_overdubs(0);
  test_hold_full_track_overdubs(1);
  test_hold_refuses_a_block_an_overdub_wrote_into();
  test_hold_survives_clear_and_a_new_take();
  test_hold_survives_a_clear_of_an_empty_track();
  test_hold_random_presses();
  le_test_mem_available_hook = test_mem_unknown;
}
