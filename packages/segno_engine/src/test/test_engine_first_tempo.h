/* The first tempo over loops recorded without one (SEG-278): it stays
 * editable until a take, an overdub or an armed Record uses it, and the loops
 * play on as they were through every change. Included by test_engine_core.c
 * after the tempo follow, clock and bounce tests, whose helpers it uses. */

#define FT_SR 4000
#define FT_LEN 4000

static float ft_take[FT_LEN];

static void ft_run(le_engine* e, int frames) { tf_process(e, NULL, frames, 0.0f); }

/* A ramp recorded on track [ch] as a defining take with no tempo set and no
 * tempo wanted (sync off), playing. */
static le_engine* ft_fixture(void) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, FT_SR, 1, 1, 8 * FT_LEN) == LE_OK);
  CHECK(le_engine_set_sync_tempo(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < FT_LEN; ++i) {
    const float in = 0.1f + 0.5f * (float)i / FT_LEN;
    float out;
    le_engine_process(e, &out, &in, 1);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  ft_run(e, 1000);
  const le_snapshot s = tf_snap(e);
  CHECK(s.master_length_frames == FT_LEN && s.loop_beats == 0);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_NONE);
  CHECK(s.tracks[0].state == LE_TRACK_PLAYING);
  CHECK(s.tempo_follow == LE_TEMPO_FOLLOW_FREE);
  CHECK(le_engine_export_track(e, 0, ft_take, FT_LEN) == FT_LEN);
  return e;
}

static int ft_tempo_is(le_engine* e, float bpm) {
  return fabsf(tf_snap(e).tempo_bpm - bpm) < 0.01f;
}

/* The tempo takes [bpm] and the snapshot says it is free. */
static void ft_editable(le_engine* e, float bpm) {
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_FREE);
  CHECK(le_engine_set_tempo(e, bpm) == LE_OK);
  ft_run(e, 64);
  CHECK(ft_tempo_is(e, bpm));
}

/* Today's lock: tempo, signature, taps and Clear tempo change nothing. */
static void ft_locked(le_engine* e, int32_t why) {
  le_snapshot s = tf_snap(e);
  const float bpm = s.tempo_bpm;
  const int32_t num = s.ts_num;
  if (s.tempo_follow != why) printf("  follow %d\n", s.tempo_follow);
  CHECK(s.tempo_follow == why);
  CHECK(le_engine_set_tempo(e, bpm > 200.0f ? 61.0f : bpm + 61.0f) == LE_OK);
  CHECK(le_engine_set_time_signature(e, num == 4 ? 3 : 4, 4) == LE_OK);
  CHECK(le_engine_clear_tempo(e) == LE_ERR_NOT_READY);
  CHECK(le_push(e, LE_CMD_CLEAR_TEMPO, 0, 0.0f) == LE_OK);
  ft_run(e, 1);
  CHECK(ft_tempo_is(e, bpm) && tf_snap(e).ts_num == num);
}

/* Set, tapped, cleared and set again, with the signature, while the loop
 * plays: every frame of it is the take's next, and the take is untouched. */
static void test_first_tempo_stays_editable(void) {
  printf("test_first_tempo_stays_editable\n");
  le_engine* e = ft_fixture();
  static float out[2 * FT_LEN];
  int at = tf_snap(e).master_position_frames;
  int bad = 0;
  for (int k = 0; k < 9; ++k) {
    const float bpm = 90.0f + 7.0f * (float)k;
    switch (k % 3) {
      case 0:
        CHECK(le_engine_set_tempo(e, bpm) == LE_OK);
        CHECK(le_engine_set_time_signature(e, 3 + k / 3, 4) == LE_OK);
        break;
      case 1:
        CHECK(le_engine_tap_tempo(e) == LE_OK);
        break;
      default: /* the second tap: 1500 frames on, 160 BPM */
        CHECK(le_engine_tap_tempo(e) == LE_OK);
        break;
    }
    tf_process(e, out, 1500, 0.0f);
    for (int i = 0; i < 1500; ++i) {
      bad += fabsf(out[i] - ft_take[(at + i) % FT_LEN]) > 1e-6f;
    }
    at = (at + 1500) % FT_LEN;
    const le_snapshot s = tf_snap(e);
    CHECK(s.tempo_follow == LE_TEMPO_FOLLOW_FREE);
    CHECK(s.master_position_frames == at && s.master_length_frames == FT_LEN);
    CHECK(s.loop_beats == 0 && s.ts_num == 3 + k / 3);
    if (k % 3 == 0) CHECK(ft_tempo_is(e, bpm));
    if (k % 3 == 2) {
      CHECK(ft_tempo_is(e, 160.0f));
      CHECK(s.tempo_source == LE_TEMPO_SOURCE_TAPPED);
      CHECK(le_engine_clear_tempo(e) == LE_OK);
      tf_process(e, out, 64, 0.0f);
      for (int i = 0; i < 64; ++i) {
        bad += fabsf(out[i] - ft_take[(at + i) % FT_LEN]) > 1e-6f;
      }
      at = (at + 64) % FT_LEN;
      CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_NONE);
      CHECK(tf_snap(e).tempo_bpm == 0.0f);
    }
  }
  CHECK(bad == 0);
  static float after[FT_LEN];
  CHECK(le_engine_export_track(e, 0, after, FT_LEN) == FT_LEN);
  CHECK(memcmp(after, ft_take, sizeof(after)) == 0);
  le_engine_destroy(e);
}

/* A second take, free, waiting for the loop top, or left to end after one
 * loop, holds the tempo from its press (or from its arm) on. Clearing or
 * undoing it frees the tempo; bringing it back holds it again. */
static void test_first_tempo_held_by_a_second_take(void) {
  printf("test_first_tempo_held_by_a_second_take\n");
  for (int how = 0; how < 3; ++how) {
    le_engine* e = ft_fixture();
    ft_editable(e, 100.0f);
    ft_editable(e, 90.0f);
    if (how == 1) timing_gate(e, 1);
    ft_run(e, 64);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ft_run(e, 64);
    if (how == 1) {
      CHECK(tf_snap(e).tracks[1].pending == 1);
      ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
      CHECK(le_engine_record(e, 1) == LE_OK); /* disarmed: nothing used it */
      ft_run(e, 64);
      CHECK(tf_snap(e).tracks[1].pending == 0);
      ft_editable(e, 95.0f);
      ft_editable(e, 90.0f);
      CHECK(le_engine_record(e, 1) == LE_OK);
      ft_run(e, FT_LEN);
    }
    CHECK(tf_snap(e).tracks[1].state == LE_TRACK_RECORDING);
    ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
    tf_process(e, NULL, 1000, 0.3f);
    if (how == 2) tf_process(e, NULL, FT_LEN, 0.3f); /* ends by itself */
    const int32_t st = tf_snap(e).tracks[1].state;
    CHECK((st == LE_TRACK_RECORDING) == (how != 2));
    if (st != LE_TRACK_PLAYING) CHECK(le_engine_record(e, 1) == LE_OK);
    ft_run(e, FT_LEN + 200);
    settle_layers(e);
    CHECK(tf_snap(e).tracks[1].state == LE_TRACK_PLAYING);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    CHECK(le_engine_stop_track(e, 1) == LE_OK);
    ft_run(e, 64);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID); /* a stopped take holds it too */

    tf_clear(e, 1);
    ft_editable(e, 110.0f);
    tf_undo(e, 1); /* the cleared take is back */
    CHECK(tf_snap(e).tracks[1].state != LE_TRACK_EMPTY);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    for (int k = 0; k < 4 && tf_snap(e).tracks[1].state != LE_TRACK_EMPTY; ++k) {
      tf_undo(e, 1);
    }
    CHECK(tf_snap(e).tracks[1].state == LE_TRACK_EMPTY);
    ft_editable(e, 120.0f);
    tf_redo(e, 1);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    CHECK(tf_snap(e).tracks[0].length_frames == FT_LEN);
    le_engine_destroy(e);
  }
}

/* A count-in over stopped loops commits to the tempo; cancelled, it frees it
 * again, and the take it starts holds it. */
static void test_first_tempo_held_by_a_count_in(void) {
  printf("test_first_tempo_held_by_a_count_in\n");
  le_engine* e = ft_fixture();
  CHECK(record_start_count(e, 1) == LE_OK);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  ft_run(e, 200);
  ft_editable(e, 100.0f);
  ft_editable(e, 240.0f); /* 1000 frames a beat */
  CHECK(le_engine_record(e, 1) == LE_OK);
  ft_run(e, 64);
  CHECK(tf_snap(e).counting_in == 1);
  ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ft_run(e, 64);
  CHECK(tf_snap(e).counting_in == 0);
  ft_editable(e, 200.0f);
  ft_editable(e, 240.0f);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ft_run(e, 4 * 1000 + 64);
  CHECK(tf_snap(e).tracks[1].state == LE_TRACK_RECORDING);
  ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
  ft_run(e, 1000);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ft_run(e, FT_LEN);
  ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
  le_engine_destroy(e);
}

/* In Free every take runs its own clock. A length preset cuts the second
 * take at the tempo set over the first: two bars at 240 BPM. */
static void test_first_tempo_held_by_a_length_preset(void) {
  printf("test_first_tempo_held_by_a_length_preset\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, FT_SR, 1, 1, 32 * FT_LEN) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  ft_run(e, 64);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ft_run(e, 3000);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ft_run(e, 1000);
  CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_NONE);
  CHECK(le_engine_set_track_length_preset(e, 1, 2) == LE_OK);
  CHECK(le_engine_set_click_mode(e, LE_CLICK_REC) == LE_OK);
  ft_editable(e, 100.0f);
  ft_editable(e, 240.0f);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ft_run(e, 1000);
  ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
  ft_run(e, 7200);
  CHECK(tf_snap(e).tracks[1].length_frames == 8000);
  CHECK(tf_snap(e).tracks[1].state == LE_TRACK_OVERDUBBING);
  ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ft_run(e, 9000);
  settle_layers(e);
  ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
  CHECK(le_engine_clear(e, 1) == LE_OK);
  ft_run(e, 64);
  ft_editable(e, 100.0f);
  CHECK(tf_snap(e).tracks[0].length_frames == 3000);
  le_engine_destroy(e);
}

static void ft_overdub(le_engine* e, int frames) {
  CHECK(le_engine_record(e, 0) == LE_OK);
  tf_process(e, NULL, frames, 0.05f);
}

static void ft_overdub_end(le_engine* e) {
  CHECK(le_engine_record(e, 0) == LE_OK);
  ft_run(e, 200);
  settle_layers(e);
  CHECK(tf_snap(e).tracks[0].state == LE_TRACK_PLAYING);
}

/* An overdub over an old loop holds the tempo it was played with, whether it
 * was set before the punch or during it. Undo to what was there before the
 * tempo frees it, one layer at a time, and Redo holds it again. */
static void test_first_tempo_held_by_an_overdub(void) {
  printf("test_first_tempo_held_by_an_overdub\n");
  for (int during = 0; during < 2; ++during) {
    le_engine* e = ft_fixture();
    ft_overdub(e, 500); /* a layer from before any tempo */
    ft_overdub_end(e);
    CHECK(tf_snap(e).tracks[0].undo_depth == 1);
    if (!during) {
      ft_editable(e, 100.0f);
      ft_editable(e, 90.0f);
    }
    ft_overdub(e, 500);
    if (during) {
      /* A take in progress takes a first tempo, and holds it at once. */
      CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_BUSY);
      CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
      ft_run(e, 64);
      CHECK(ft_tempo_is(e, 90.0f));
    }
    ft_locked(e, LE_TEMPO_FOLLOW_BUSY);
    tf_process(e, NULL, FT_LEN + 700, 0.05f); /* into a second pass */
    ft_overdub_end(e);
    CHECK(tf_snap(e).tracks[0].undo_depth == 3);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    tf_undo(e, 0); /* the second pass: the first still used it */
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    tf_undo(e, 0);
    ft_editable(e, 100.0f);
    tf_redo(e, 0);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    tf_undo(e, 0);
    tf_undo(e, 0); /* and the layer from before the tempo */
    ft_editable(e, 110.0f);
    tf_redo(e, 0);
    ft_editable(e, 120.0f);
    /* A cleared tempo is held by nothing, whatever a Redo brings back. */
    CHECK(le_engine_clear_tempo(e) == LE_OK);
    ft_run(e, 64);
    tf_redo(e, 0);
    ft_editable(e, 130.0f);
    ft_editable(e, 140.0f);
    /* A new pass answers for the new tempo. */
    ft_overdub(e, 100);
    ft_overdub_end(e);
    ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    le_engine_destroy(e);
  }
}

/* Double and half change the length of an old loop, not what it used; and a
 * switch to a mode with a shared grid counts the loop in beats, which holds
 * the tempo as any grid does, until the mode without one is back. */
static void test_first_tempo_through_length_and_mode(void) {
  printf("test_first_tempo_through_length_and_mode\n");
  le_engine* e = ft_fixture();
  ft_editable(e, 100.0f);
  uint64_t id = 0;
  CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
  ft_run(e, 64);
  fade_result(e, id, LE_OK);
  le_engine_drain_events(e);
  CHECK(tf_snap(e).tracks[0].length_frames == 2 * FT_LEN);
  ft_editable(e, 90.0f);
  tf_undo(e, 0);
  le_engine_drain_events(e);
  CHECK(tf_snap(e).tracks[0].length_frames == FT_LEN);
  ft_editable(e, 120.0f);

  CHECK(le_engine_set_sync_tempo(e, 1) == LE_OK);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  ft_run(e, 200);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  ft_run(e, 64);
  ft_editable(e, 60.0f);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_MULTI) == LE_OK);
  ft_run(e, 64);
  CHECK(tf_snap(e).loop_beats == 1);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_NO_FOLLOWER);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  ft_run(e, 64);
  CHECK(ft_tempo_is(e, 60.0f));
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  ft_run(e, 64);
  ft_editable(e, 90.0f);
  le_engine_destroy(e);
}

/* A loaded session does not say which takes used its tempo, so they hold it,
 * in either order of the restore and the commit. One saved with no tempo has
 * loops that used none. */
static void test_first_tempo_after_a_session_load(void) {
  printf("test_first_tempo_after_a_session_load\n");
  for (int how = 0; how < 6; ++how) {
    const int tempo = how < 4, after = how & 1, free_mode = how & 2;
    le_engine* e = ft_fixture();
    ft_editable(e, 77.0f);
    CHECK(le_engine_clear(e, 0) == LE_OK);
    ft_run(e, 200);
    le_engine_drain_events(e);
    if (free_mode) {
      CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
      ft_run(e, 64);
    }
    const float bpm = tempo ? 90.0f : 0.0f;
    const int32_t source = tempo ? LE_TEMPO_SOURCE_MANUAL : LE_TEMPO_SOURCE_NONE;
    if (!after) CHECK(le_engine_restore_tempo(e, bpm, source) == LE_OK);
    CHECK(le_engine_import_track(e, 0, ft_take, FT_LEN) == LE_OK);
    CHECK(le_engine_commit_session(e, free_mode ? 0 : FT_LEN, 0) == LE_OK);
    drain(e);
    if (after) CHECK(le_engine_restore_tempo(e, bpm, source) == LE_OK);
    CHECK(le_engine_play(e, 0) == LE_OK);
    ft_run(e, 200);
    CHECK(tf_snap(e).tracks[0].state == LE_TRACK_PLAYING);
    if (tempo) {
      ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
    } else {
      ft_editable(e, 90.0f);
      ft_editable(e, 100.0f);
    }
    le_engine_destroy(e);
  }
}

/* A device reopen keeps the loops and puts the same tempo back: still
 * editable over old loops, still held by a take that used it. */
static void test_first_tempo_after_a_reopen(void) {
  printf("test_first_tempo_after_a_reopen\n");
  for (int used = 0; used < 2; ++used) {
    le_engine* e = ft_fixture();
    ft_editable(e, 90.0f);
    if (used) {
      ft_overdub(e, 500);
      ft_overdub_end(e);
    }
    int32_t outcome = 0, mask = 0;
    CHECK(le_engine_reopen_configured(e, FT_SR, 1, 1, 8 * FT_LEN, &outcome,
                                      &mask) == LE_OK);
    CHECK(outcome == LE_REOPEN_RETAINED && mask == 0);
    CHECK(le_engine_restore_tempo(e, 90.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    ft_run(e, 64);
    CHECK(tf_snap(e).tracks[0].length_frames == FT_LEN);
    if (used) {
      ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
      tf_undo(e, 0);
    }
    ft_editable(e, 100.0f);
    ft_editable(e, 90.0f);
    le_engine_destroy(e);
  }
}

/* A device lost inside an overdub's first pass takes the pass back, and the
 * tempo it would have held with it. One lost with complete passes still
 * waiting to be filed files each with its own answer. */
static void test_first_tempo_after_a_loss_mid_overdub(void) {
  printf("test_first_tempo_after_a_loss_mid_overdub\n");
  for (int frozen = 0; frozen < 2; ++frozen) {
    le_engine* e = ft_fixture();
    if (!frozen) ft_editable(e, 90.0f);
    if (frozen) {
      /* The event ring is full: pass 1 parks, and pass 2, with the tempo set
       * inside it, stays complete in its shadow. */
      CHECK(le_engine_record(e, 0) == LE_OK);
      drain(e);
      le_command junk = {0};
      junk.code = 9999;
      while (le_ring_push(&e->evt_ring, junk)) {
      }
      tf_process(e, NULL, FT_LEN, 0.05f);
      CHECK(e->tracks[0].dub_retire_slot >= 0 && e->tracks[0].dub_slot >= 0);
      /* What a slot held before must not answer for the layer filed in it. */
      store_i32(&e->tracks[0].a_slot_timed[e->tracks[0].dub_slot], 1);
      CHECK(le_push(e, LE_CMD_SET_TEMPO, 0, 90.0f) == LE_OK);
      tf_process(e, NULL, FT_LEN, 0.05f);
      CHECK(layer_waiting(&e->tracks[0]));
    } else {
      ft_overdub(e, 500);
    }
    int32_t outcome = 0, mask = 0;
    CHECK(le_engine_reopen_configured(e, FT_SR, 1, 1, 8 * FT_LEN, &outcome,
                                      &mask) == LE_OK);
    CHECK(outcome == LE_REOPEN_RETAINED && mask == 0);
    ft_run(e, 64);
    CHECK(tf_snap(e).tracks[0].undo_depth == 2 * frozen);
    if (frozen) {
      ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
      tf_undo(e, 0); /* pass 1, from before the tempo */
      ft_editable(e, 110.0f);
      tf_undo(e, 0);
    }
    ft_editable(e, 100.0f);
    static float after[FT_LEN];
    CHECK(le_engine_export_track(e, 0, after, FT_LEN) == FT_LEN);
    CHECK(memcmp(after, ft_take, sizeof(after)) == 0);
    le_engine_destroy(e);
  }
}

/* The click over an old loop counts from the loop top at the tempo in force:
 * a change moves it to the next beat of the new tempo and never sounds a beat
 * of its own. */
static void test_first_tempo_moves_the_click(void) {
  printf("test_first_tempo_moves_the_click\n");
  le_engine* e = ck_make_engine(1);
  CHECK(le_engine_set_sync_tempo(e, 0) == LE_OK);
  CHECK(le_engine_set_click_output(e, 0x1) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ck_run(e, 5 * CK_FPB, 1, NULL, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ck_run(e, CK_SR / 100 + 64, 1, NULL, NULL);
  CHECK(le_engine_set_click_mode(e, LE_CLICK_PLAY_REC) == LE_OK);
  const int32_t to = CK_FPB + CK_FPB / 2;
  ck_run(e, to - tf_snap(e).master_position_frames, 1, NULL, NULL);
  CHECK(tf_snap(e).master_position_frames == to);
  /* 300 BPM from the middle of beat 1: silent up to beat 2. */
  double energy[1] = {0};
  CHECK(le_engine_set_tempo(e, 300.0f) == LE_OK);
  ck_run(e, CK_FPB / 2, 1, energy, NULL);
  CHECK(energy[0] == 0.0);
  const int beat = ck_crossings(e, CK_CLICK_FRAMES, 1, 0);
  CHECK(beat > 45 && beat < 75);
  /* 150 BPM there, inside its beat 1 (which began at frame 19200): silent up
   * to beat 2 at 38400. */
  ck_run(e, 2000 - CK_CLICK_FRAMES, 1, NULL, NULL);
  CHECK(le_engine_set_tempo(e, 150.0f) == LE_OK);
  energy[0] = 0;
  ck_run(e, 2 * CK_FPB - 2000, 1, energy, NULL);
  CHECK(energy[0] == 0.0);
  CHECK(ck_crossings(e, CK_CLICK_FRAMES, 1, 0) > 45);
  /* The loop top is the downbeat at any tempo. */
  ck_run(e, CK_FPB - CK_CLICK_FRAMES, 1, NULL, NULL);
  const int down = ck_crossings(e, CK_CLICK_FRAMES, 1, 0);
  CHECK(down > 75 && down < 105);
  le_engine_destroy(e);
}

/* A change of a hair, as a followed clock's estimate makes every beat, keeps
 * the count: just after a click a slower tempo does not sound it again, and
 * just before one a faster tempo does not lose it. */
static void test_first_tempo_small_change_keeps_the_beat(void) {
  printf("test_first_tempo_small_change_keeps_the_beat\n");
  static float out[3][CK_CLICK_FRAMES];
  for (int k = 0; k < 3; ++k) {
    le_engine* e = ck_make_engine(1);
    CHECK(le_engine_set_sync_tempo(e, 0) == LE_OK);
    CHECK(le_engine_set_click_output(e, 0x1) == LE_OK);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ck_run(e, 5 * CK_FPB, 1, NULL, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ck_run(e, CK_SR / 100 + 64, 1, NULL, NULL);
    CHECK(le_engine_set_click_mode(e, LE_CLICK_PLAY_REC) == LE_OK);
    CHECK(le_engine_set_tempo(e, 240.0f) == LE_OK);
    /* 240 BPM: 12000 frames a beat. 5 past beat 3, or 5 before it. */
    const int32_t to = 3 * 12000 + (k == 2 ? -5 : 5);
    ck_run(e, to - tf_snap(e).master_position_frames, 1, NULL, NULL);
    if (k > 0) {
      CHECK(le_engine_set_tempo(e, k == 1 ? 239.9f : 240.1f) == LE_OK);
    }
    float in[64] = {0};
    for (int at = 0; at < CK_CLICK_FRAMES; at += 32) {
      le_engine_process(e, out[k] + at, in, 32);
    }
    le_engine_destroy(e);
  }
  CHECK(memcmp(out[0], out[1], sizeof(out[0])) == 0);
  /* The due beat sounds at the change, and once: the same burst. */
  CHECK(memcmp(out[0], out[2] + 5, sizeof(float) * (CK_CLICK_FRAMES - 5)) ==
        0);
  CHECK(out[0][20] != 0.0f);
}

/* A derived tempo that went with the last loop holds nothing when the loop
 * comes back without it. */
static void test_first_tempo_after_a_forgotten_derived_one(void) {
  printf("test_first_tempo_after_a_forgotten_derived_one\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, FT_SR, 1, 1, 8 * FT_LEN) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tf_process(e, NULL, FT_LEN, 0.3f);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ft_run(e, 1000);
  CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_DERIVED);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_NO_FOLLOWER);
  tf_clear(e, 0);
  tf_undo(e, 0); /* back with its tempo, which it holds */
  CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_DERIVED);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_NO_FOLLOWER);
  tf_clear(e, 0);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  ft_run(e, 64);
  tf_undo(e, 0);
  CHECK(tf_snap(e).tracks[0].length_frames == FT_LEN);
  CHECK(tf_snap(e).tempo_source == LE_TEMPO_SOURCE_NONE);
  ft_editable(e, 100.0f);
  ft_editable(e, 90.0f);
  le_engine_destroy(e);
}

/* Passes that run with no shadow on hand merge into the next backup: if one
 * of them used the tempo, the layer an Undo brings back holds it. */
static void test_first_tempo_in_an_unbacked_pass(void) {
  printf("test_first_tempo_in_an_unbacked_pass\n");
  le_engine* e = ft_fixture();
  CHECK(le_engine_record(e, 0) == LE_OK);
  drain(e);
  /* No control call is made, so no spare comes past the first ones. */
  for (int k = 0; k < 8 && e->tracks[0].dub_slot >= 0; ++k) ft_run(e, FT_LEN);
  CHECK(e->tracks[0].dub_slot < 0 && e->tracks[0].dub_spare < 0);
  /* The tempo lands inside such a pass; the next one is backed up again. */
  ft_run(e, 500);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  (void)tf_snap(e);
  ft_run(e, 500);
  CHECK(e->tracks[0].dub_slot < 0 && e->tracks[0].dub_spare >= 0);
  ft_run(e, FT_LEN);
  CHECK(e->tracks[0].dub_slot >= 0);
  ft_overdub_end(e);
  tf_undo(e, 0); /* back to the merged passes, which used the tempo */
  ft_locked(e, LE_TEMPO_FOLLOW_NO_GRID);
  le_engine_destroy(e);
}

/* The external clock sets the tempo over old loops for as long as nothing
 * used it, without moving them to its beats; a take then holds it. */
static void test_first_tempo_follows_the_clock(void) {
  printf("test_first_tempo_follows_the_clock\n");
  mi_fake_capture c;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 200000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  ec_now_ns = 10000000000ull;
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 3) == LE_OK);
  CHECK(le_engine_set_sync_tempo(e, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tg_advance(e, 7000);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tg_advance(e, 2000);
  CHECK(tf_snap(e).master_length_frames == 7000);
  CHECK(le_engine_set_clock_sync(e, 3, 0, 0) == LE_OK);
  const uint64_t frame0 = e->frame_clock;
  const int32_t pos0 = tf_snap(e).master_position_frames;
  /* The transport runs with the pulses: real time, whole blocks. */
  static const double kBpm[3] = {120.0, 126.0, 100.0};
  double owed = 0.0;
  for (int k = 0; k < 3; ++k) {
    for (int i = 0; i < 24 * 8; ++i) {
      const double p = 60.0 / (kBpm[k] * 24.0);
      ec_now_ns += (uint64_t)llround(p * 1e9);
      CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
      owed += p * 48000.0;
      const int n = (int)owed;
      owed -= n;
      tg_advance(e, n);
    }
    const le_snapshot s = tf_snap(e);
    CHECK(s.tempo_source == LE_TEMPO_SOURCE_EXTERNAL);
    if (fabsf(s.tempo_bpm - (float)kBpm[k]) >= 0.1f) {
      printf("  %.1f read %.3f\n", kBpm[k], s.tempo_bpm);
    }
    CHECK(fabsf(s.tempo_bpm - (float)kBpm[k]) < 0.1f);
    CHECK(s.clock_tempo_held == 0);
  }
  CHECK(e->clock_slips == 0);
  CHECK(tf_snap(e).master_position_frames ==
        (int32_t)((pos0 + (e->frame_clock - frame0)) % 7000));
  CHECK(tf_snap(e).master_length_frames == 7000);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tg_advance(e, 64);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_BUSY);
  le_engine_destroy(e);
}

/* A take that waits for the clock (#1228 Part 5) has recorded nothing yet: the
 * clock goes on setting the tempo over the old loop until the take begins,
 * which then holds it. */
static void test_first_tempo_while_a_take_waits_for_the_clock(void) {
  printf("test_first_tempo_while_a_take_waits_for_the_clock\n");
  mi_fake_capture c;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  ec_now_ns = 10000000000ull;
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
  CHECK(le_engine_set_sync_tempo(e, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tg_advance(e, 7000);
  CHECK(le_engine_record(e, 0) == LE_OK);
  tg_advance(e, 2000);
  CHECK(le_engine_set_clock_sync(e, 0, 1, 0) == LE_OK);
  drain(e);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 96000, NULL);
  CHECK(fabsf(tf_snap(e).tempo_bpm - 120.0f) < 0.1f);
  (void)cx_lose(e, &c, &m);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(tf_snap(e).tracks[1].pending_trigger == LE_ARM_CLOCK);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_FREE);
  m = cl_master_at(e, 126.0, 0.0, 0.0);
  ct_run(e, &c, &m, 192000, NULL);
  le_snapshot s = tf_snap(e);
  CHECK(s.tracks[1].pending_trigger == LE_ARM_CLOCK);
  CHECK(fabsf(s.tempo_bpm - 126.0f) < 0.1f);
  CHECK(s.master_length_frames == 7000);
  (void)ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
  CHECK(tf_snap(e).tempo_follow == LE_TEMPO_FOLLOW_BUSY);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ct_run(e, &c, &m, 14000, NULL);
  CHECK(ct_state(e, 1) != LE_TRACK_RECORDING);
  CHECK(tf_snap(e).tempo_follow != LE_TEMPO_FOLLOW_FREE);
  le_engine_destroy(e);
}

/* Tempo-synced effects and the performance capture: every change over an old
 * loop is one logged anchor, and the stem rendered from the log is the mix
 * that was heard. */
static void ft_stems_run(int own) {
  le_engine* e = ft_fixture();
  if (own) {
    CHECK(le_engine_set_track_fx(e, 0, 0, LE_FX_PUMPER) == LE_OK);
    CHECK(le_engine_set_track_fx_param(e, 0, 0, 0, rh_rate(5)) == LE_OK);
    CHECK(le_engine_set_track_fx_param(e, 0, 0, 1, 1.0f) == LE_OK);
    CHECK(le_engine_set_track_fx_count(e, 0, 1, 0) == LE_OK);
  } else {
    CHECK(le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_PUMPER) == LE_OK);
    le_engine_set_lane_fx_param(e, 0, 0, 0, 0, rh_rate(5));
    le_engine_set_lane_fx_param(e, 0, 0, 0, 1, 1.0f);
    CHECK(le_engine_set_lane_fx_count(e, 0, 0, 1, 0) == LE_OK);
  }
  /* No beat of it falls on a whole frame, where rounding picks the side. */
  ft_editable(e, 103.0f);
  ft_run(e, 2 * FT_LEN);
  const char* dir = render_test_dir(own ? "first-tempo-track" : "first-tempo-render");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  static float live[4 * FT_LEN], replay[4 * FT_LEN];
  int at = 0;
  static const float kBpm[5] = {140.0f, 90.0f, 0.0f, 175.0f, 111.0f};
  tf_process(e, live, 1024, 0.0f);
  at += 1024;
  for (int k = 0; k < 5; ++k) {
    if (kBpm[k] > 0.0f) {
      CHECK(le_engine_set_tempo(e, kBpm[k]) == LE_OK);
    } else {
      CHECK(le_engine_clear_tempo(e) == LE_OK);
    }
    tf_process(e, live + at, 1984, 0.0f);
    at += 1984;
    CHECK(ft_tempo_is(e, kBpm[k]));
  }
  CHECK(le_perf_disarm(e) == LE_OK);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, ft_take, FT_LEN, FT_SR);
  char chain[128];
  snprintf(chain, sizeof(chain),
           "{\"type\":%d,\"params\":[%f,1.0,0.0,0.0]}", LE_FX_PUMPER,
           (double)rh_rate(5));
  char arm[768];
  snprintf(arm, sizeof(arm),
           "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,"
           "\"volume\":1,\"lanes\":[{\"lane\":0,\"deferred\":false,"
           "\"pcmRef\":\"track.wav\",\"effects\":[%s]}]}],"
           "\"trackChains\":[{\"channel\":0,\"effects\":[%s]}]}",
           own ? "" : chain, own ? chain : "");
  fade_finalize_manifest(dir, arm);
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  int frames;
  if (own) {
    static float both[8 * FT_LEN];
    snprintf(path, sizeof(path), "%s/stems/heard/track0.wav", dir);
    frames = test_read_wav_fixed(path, both, 8 * FT_LEN) / 2;
    for (int i = 0; i < frames; ++i) replay[i] = both[2 * i];
  } else {
    frames = test_read_wet_stem(dir, 0, replay, 4 * FT_LEN);
  }
  CHECK(frames == at);
  double worst = 0.0;
  int ducked = 0;
  for (int i = 0; i < frames; ++i) {
    const double d = fabs((double)replay[i] - (double)live[i]);
    if (d > worst) worst = d;
    ducked += live[i] < 0.05f;
  }
  printf("  worst %.2e, %d ducked frames\n", worst, ducked);
  CHECK(ducked > 100);
  CHECK(worst < 2e-3);

  snprintf(path, sizeof(path), "%s/events.log", dir);
  static unsigned char buf[65536];
  const size_t n = read_binary_file_for_test(path, buf, sizeof(buf));
  const size_t count = log_entry_count(n);
  le_perf_log_entry entry;
  int from = 0, anchors = 0;
  while ((from = find_log_entry(buf, count, from, LE_PLOG_FX_TEMPO,
                                &entry)) >= 0) {
    ++anchors;
    ++from;
  }
  /* The arm, the five changes, and the anchors the loop top renews. */
  printf("  %d anchors\n", anchors);
  CHECK(anchors >= 6);
  le_engine_destroy(e);
}

static void test_first_tempo_stems_match_live(void) {
  printf("test_first_tempo_stems_match_live\n");
  ft_stems_run(0);
  ft_stems_run(1);
}

static void run_first_tempo_tests(void) {
  test_first_tempo_stays_editable();
  test_first_tempo_held_by_a_second_take();
  test_first_tempo_held_by_a_count_in();
  test_first_tempo_held_by_a_length_preset();
  test_first_tempo_held_by_an_overdub();
  test_first_tempo_through_length_and_mode();
  test_first_tempo_after_a_session_load();
  test_first_tempo_after_a_reopen();
  test_first_tempo_after_a_loss_mid_overdub();
  test_first_tempo_moves_the_click();
  test_first_tempo_small_change_keeps_the_beat();
  test_first_tempo_after_a_forgotten_derived_one();
  test_first_tempo_in_an_unbacked_pass();
  test_first_tempo_follows_the_clock();
  test_first_tempo_while_a_take_waits_for_the_clock();
  test_first_tempo_stems_match_live();
}
