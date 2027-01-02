/* SEG-311: Undo pressed right after a Clear. The callback has not applied the
 * Clear yet, and the overdub before it may still be on its way to its Undo
 * step. However short the gap, the loop comes back as the Clear found it, and
 * a press behind that Undo cannot lose it. Included by test_engine_core.c. */

enum { CU_LEN = 4800, CU_BLOCK = 64 };

/* What stands before the Clear. */
enum { CU_TAKE, CU_OVERDUB, CU_SAVING, CU_CASES };
static const char* const cu_names[CU_CASES] = {
    "a take", "an overdub", "an overdub still being saved"};

typedef struct cu_rig {
  le_engine* e;
  float before[CU_LEN]; /* the loop when Clear was pressed */
} cu_rig;

/* `frames` of a constant input, with no poll, so nothing held is applied. */
static void cu_run(le_engine* e, int frames, float level) {
  float in[CU_BLOCK], out[2 * CU_BLOCK];
  for (int i = 0; i < CU_BLOCK; ++i) in[i] = level;
  while (frames > 0) {
    const int n = frames < CU_BLOCK ? frames : CU_BLOCK;
    le_engine_process(e, out, in, (uint32_t)n);
    frames -= n;
  }
}

/* The control thread comes round, as on the app's poll. */
static void cu_poll(le_engine* e) {
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
}

static le_track_snapshot cu_track(const cu_rig* r) {
  le_track_snapshot t;
  le_engine_get_track(r->e, 0, &t);
  return t;
}

/* Blocks and polls until nothing is on its way. */
static void cu_settle(le_engine* e) {
  for (int i = 0; i < 40; ++i) {
    cu_run(e, CU_BLOCK, 0.0f);
    cu_poll(e);
  }
}

static cu_rig cu_make(int state) {
  cu_rig r = {.e = le_engine_create()};
  CHECK(le_engine_configure(r.e, 48000, 1, 2, 4 * CU_LEN) == LE_OK);
  le_engine_set_rec_dub(r.e, 0);
  CHECK(le_engine_record(r.e, 0) == LE_OK);
  cu_run(r.e, CU_LEN, 0.25f);
  CHECK(le_engine_record(r.e, 0) == LE_OK);
  cu_run(r.e, 2 * CU_LEN, 0.0f);
  if (state != CU_TAKE) {
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    cu_run(r.e, 512, 0.25f);
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    cu_run(r.e, CU_BLOCK, 0.0f);
  }
  if (state != CU_SAVING) cu_settle(r.e);
  CHECK(load_i32(&r.e->tracks[0].a_layer_in_flight) == (state == CU_SAVING));
  CHECK(le_engine_export_track(r.e, 0, r.before, CU_LEN) == CU_LEN);
  return r;
}

/* The loop plays as the Clear found it, sample for sample. */
static int cu_is_back(const cu_rig* r) {
  float now[CU_LEN];
  const le_track_snapshot t = cu_track(r);
  return t.state == LE_TRACK_PLAYING && t.length_frames == CU_LEN &&
         le_engine_export_track(r->e, 0, now, CU_LEN) == CU_LEN &&
         memcmp(now, r->before, sizeof(now)) == 0;
}

static int cu_is_cleared(const cu_rig* r) {
  const le_track_snapshot t = cu_track(r);
  return t.state == LE_TRACK_EMPTY && t.length_frames == 0 &&
         t.clear_restore == 1;
}

/* A failed CHECK says which row it was. */
#define CU_ROW(before, ...)                  \
  do {                                       \
    if (g_failures != (before)) {            \
      printf("    ");                        \
      printf(__VA_ARGS__);                   \
      printf("\n");                          \
    }                                        \
  } while (0)

/* Any gap: none, a few frames, a block, several. With and without a poll
 * before the callback comes round, which finds the Clear still on its way. */
static void test_undo_at_any_gap_after_a_clear(void) {
  printf("test_undo_at_any_gap_after_a_clear\n");
  static const int gaps[] = {0,  1,   5,   37,   CU_BLOCK - 1, CU_BLOCK,
                             65, 200, 640, 1024, 2 * CU_LEN + 11};
  for (int state = 0; state < CU_CASES; ++state) {
    for (size_t g = 0; g < sizeof(gaps) / sizeof(gaps[0]); ++g) {
      for (int poll = 0; poll < 2; ++poll) {
        const int failures = g_failures;
        cu_rig r = cu_make(state);
        CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
        cu_run(r.e, gaps[g], 0.0f);
        CHECK(le_engine_undo(r.e, 0) == LE_OK);
        if (poll) cu_poll(r.e);
        cu_settle(r.e);
        CHECK(cu_is_back(&r));
        CHECK(cu_track(&r).redo_depth == 1);
        /* And it is an ordinary Undo: Redo clears again, Undo restores. */
        CHECK(le_engine_redo(r.e, 0) == LE_OK);
        cu_settle(r.e);
        CHECK(cu_is_cleared(&r));
        CHECK(le_engine_undo(r.e, 0) == LE_OK);
        cu_settle(r.e);
        CHECK(cu_is_back(&r));
        le_engine_destroy(r.e);
        CU_ROW(failures, "%s, %d frames, poll %d", cu_names[state], gaps[g],
               poll);
      }
    }
  }
}

/* A second press in the same block as the Clear and its Undo. Undo works on
 * the take that comes back; what would lose that take is refused, and works
 * once it is back. */
static void test_presses_behind_a_held_clear_undo(void) {
  printf("test_presses_behind_a_held_clear_undo\n");
  for (int state = 0; state < CU_CASES; ++state) {
    for (int press = 0; press < 6; ++press) {
      const int failures = g_failures;
      cu_rig r = cu_make(state);
      const int32_t layers = cu_track(&r).undo_depth;
      CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
      CHECK(le_engine_undo_restores_clear(r.e, 0) == 1);
      CHECK(le_engine_undo(r.e, 0) == LE_OK);
      CHECK(le_engine_undo_restores_clear(r.e, 0) == 0);
      switch (press) {
        case 0: { /* Undo: the overdub's step, or the take itself */
          CHECK(le_engine_undo(r.e, 0) == LE_OK);
          cu_settle(r.e);
          const le_track_snapshot t = cu_track(&r);
          CHECK(t.state == (layers ? LE_TRACK_PLAYING : LE_TRACK_EMPTY));
          CHECK(t.undo_depth == 0 && t.redo_depth == 2);
          CHECK(!cu_is_back(&r));
          CHECK(le_engine_redo(r.e, 0) == LE_OK);
          break;
        }
        case 1:
          CHECK(le_engine_record(r.e, 0) == LE_ERR_NOT_READY);
          break;
        case 2: /* a first take on another track sets a new loop length */
          CHECK(le_engine_record(r.e, 1) == LE_ERR_NOT_READY);
          break;
        case 3:
          CHECK(le_engine_clear_undoable(r.e, 0) == LE_ERR_NOT_READY);
          break;
        case 4:
          CHECK(le_engine_redo(r.e, 0) == LE_ERR_NOT_READY);
          break;
        default:
          CHECK(le_engine_looper_mode_gate(r.e, LE_LOOPER_MODE_FREE) !=
                LE_MODE_GATE_OPEN);
          CHECK(le_engine_set_looper_mode(r.e, LE_LOOPER_MODE_FREE) != LE_OK);
          break;
      }
      cu_settle(r.e);
      CHECK(cu_is_back(&r));
      /* Nothing is left waiting. */
      CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
      cu_settle(r.e);
      CHECK(cu_is_cleared(&r));
      le_engine_destroy(r.e);
      CU_ROW(failures, "%s, press %d", cu_names[state], press);
    }
  }
}

/* Record pressed before the callback has the take back, held Undo or not, is
 * refused: the overdub would have no Undo step, and the next Undo would take
 * the whole loop off. The same press a block later has one. */
static void test_record_while_a_cleared_take_returns(void) {
  printf("test_record_while_a_cleared_take_returns\n");
  for (int held = 0; held < 2; ++held) {
    const int failures = g_failures;
    cu_rig r = cu_make(CU_TAKE);
    CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
    if (!held) cu_run(r.e, CU_BLOCK, 0.0f);
    CHECK(le_engine_undo(r.e, 0) == LE_OK);
    if (held) cu_run(r.e, CU_BLOCK, 0.0f);
    CHECK(le_engine_record(r.e, 0) == LE_ERR_NOT_READY);
    cu_run(r.e, CU_BLOCK, 0.0f);
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    cu_run(r.e, 512, 0.25f);
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    cu_settle(r.e);
    CHECK(!cu_is_back(&r));
    CHECK(cu_track(&r).undo_depth == 1 && cu_track(&r).redo_depth == 0);
    CHECK(le_engine_undo(r.e, 0) == LE_OK);
    cu_settle(r.e);
    CHECK(cu_is_back(&r));
    le_engine_destroy(r.e);
    CU_ROW(failures, "held %d", held);
  }
}

/* A first take waiting on another track is about to set the loop's length, and
 * refuses the Undo as it refuses any. Held by then, it is spent: it does not
 * bring the loop back into that take later. The loop stays one Undo away. */
static void test_held_clear_undo_refused_by_a_first_take(void) {
  printf("test_held_clear_undo_refused_by_a_first_take\n");
  cu_rig r = cu_make(CU_TAKE);
  CHECK(le_engine_set_record_start(r.e, 0, 1, LE_RECORD_START_SOUND) == LE_OK);
  cu_settle(r.e);
  CHECK(le_engine_record(r.e, 1) == LE_OK);
  cu_settle(r.e);
  CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
  CHECK(le_engine_undo(r.e, 0) == LE_OK);
  cu_settle(r.e);
  CHECK(cu_is_cleared(&r));
  CHECK(le_engine_undo(r.e, 0) == LE_ERR_NOT_READY);
  CHECK(le_engine_cancel_arm(r.e, 1) == LE_OK);
  cu_settle(r.e);
  CHECK(cu_is_cleared(&r));
  CHECK(le_engine_undo(r.e, 0) == LE_OK);
  cu_settle(r.e);
  CHECK(cu_is_back(&r));
  le_engine_destroy(r.e);
}

/* Stop, Play and Mute in the block of a held Undo would reach the callback
 * before the take does and be lost: they are refused. Once the callback has
 * applied the Clear they are taken, polled in between or not. */
static void test_transport_behind_a_held_clear_undo(void) {
  printf("test_transport_behind_a_held_clear_undo\n");
  enum { STOP, PLAY, PLAY_ALIGNED, MUTE, LANE_MUTE, PARK, STOP_WHEN };
  for (int press = 0; press < STOP_WHEN + 6; ++press) {
    for (int applied = 0; applied < 2; ++applied) {
      const int failures = g_failures;
      const int plays = press == PLAY || press == PLAY_ALIGNED;
      const int mutes = press == MUTE || press == LANE_MUTE;
      cu_rig r = cu_make(CU_TAKE);
      if (plays) {
        CHECK(le_engine_stop_track(r.e, 0) == LE_OK);
        cu_settle(r.e);
      }
      CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
      CHECK(le_engine_undo(r.e, 0) == LE_OK);
      if (applied) cu_run(r.e, CU_BLOCK, 0.0f);
      int32_t rc = LE_OK;
      switch (press) {
        case STOP: rc = le_engine_stop_track(r.e, 0); break;
        case PLAY: rc = le_engine_play(r.e, 0); break;
        case PLAY_ALIGNED: rc = le_engine_play_aligned(r.e, 0); break;
        case MUTE: rc = le_engine_set_track_mute(r.e, 0, 1); break;
        case LANE_MUTE: rc = le_engine_set_lane_mute(r.e, 0, 0, 1); break;
        case PARK: rc = le_engine_stop_record_park(r.e, 0, 0); break;
        default: /* now, at the end and faded out; alone and with the rig */
          rc = le_engine_stop_track_when(r.e, 0, (press - STOP_WHEN) % 3,
                                         0.02f, (press - STOP_WHEN) / 3);
          break;
      }
      CHECK(rc == (applied ? LE_OK : LE_ERR_NOT_READY));
      cu_settle(r.e);
      cu_run(r.e, CU_LEN, 0.0f); /* the end of the pass */
      const int stopped = plays ? !applied : mutes ? 0 : applied;
      CHECK(cu_track(&r).state ==
            (stopped ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      CHECK(load_i32(&r.e->tracks[0].lanes[0].a_muted) == (mutes && applied));
      CHECK(cu_track(&r).length_frames == CU_LEN);
      le_engine_destroy(r.e);
      CU_ROW(failures, "press %d, applied %d", press, applied);
    }
  }
}

/* A stop of the whole rig, asked on another track, would miss the take an Undo
 * is bringing back. In Sync the primary's own stop is one. */
static void test_rig_stop_behind_a_held_clear_undo(void) {
  printf("test_rig_stop_behind_a_held_clear_undo\n");
  for (int sync = 0; sync < 2; ++sync) {
    for (int applied = 0; applied < 2; ++applied) {
      const int failures = g_failures;
      cu_rig r = cu_make(CU_TAKE);
      CHECK(le_engine_record(r.e, 1) == LE_OK);
      cu_run(r.e, CU_LEN, 0.25f);
      CHECK(le_engine_record(r.e, 1) == LE_OK);
      for (int i = 0; i < 5; ++i) cu_settle(r.e);
      if (sync) {
        CHECK(le_engine_set_looper_mode(r.e, LE_LOOPER_MODE_SYNC) == LE_OK);
        cu_settle(r.e);
        for (int c = 0; c < 2; ++c) CHECK(le_engine_play(r.e, c) == LE_OK);
        cu_settle(r.e);
      }
      CHECK(load_i32(&r.e->a_primary_track) == 0);
      CHECK(le_engine_clear_undoable(r.e, 1) == LE_OK);
      CHECK(le_engine_undo(r.e, 1) == LE_OK);
      if (applied) cu_run(r.e, CU_BLOCK, 0.0f);
      CHECK(le_engine_stop_track_when(r.e, 0, LE_STOP_NOW, 0, !sync) ==
            (applied ? LE_OK : LE_ERR_NOT_READY));
      cu_settle(r.e);
      for (int c = 0; c < 2; ++c) {
        le_track_snapshot t;
        le_engine_get_track(r.e, c, &t);
        CHECK(t.state == (applied ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      }
      le_engine_destroy(r.e);
      CU_ROW(failures, "sync %d, applied %d", sync, applied);
    }
  }
}

/* A press elsewhere is judged by the whole rig, the take an Undo is bringing
 * back included: it is refused until that take is there, and then does what it
 * does with both. A press that ends a capture passes. */
static void test_presses_elsewhere_behind_a_held_clear_undo(void) {
  printf("test_presses_elsewhere_behind_a_held_clear_undo\n");
  enum { PLAY, PLAY_ALIGNED, RECORD, RECORD_ON_GRID, FINISH, TEMPO, TAP, CROWN,
         PRESSES };
  for (int press = 0; press < PRESSES; ++press) {
    for (int applied = 0; applied < 2; ++applied) {
      const int failures = g_failures;
      cu_rig r = cu_make(CU_TAKE);
      CHECK(le_engine_record(r.e, 1) == LE_OK);
      cu_run(r.e, CU_LEN, 0.25f);
      CHECK(le_engine_record(r.e, 1) == LE_OK);
      for (int i = 0; i < 5; ++i) cu_settle(r.e);
      if (press == CROWN) {
        CHECK(le_engine_set_looper_mode(r.e, LE_LOOPER_MODE_SYNC) == LE_OK);
      }
      if (press == RECORD_ON_GRID) {
        le_record_timing_settings timing = timing_vector(r.e);
        timing.default_timing = 1;
        CHECK(le_engine_set_record_timing_settings(r.e, &timing) == LE_OK);
      }
      cu_settle(r.e);
      /* On the grid the returning take is the only one running; to finish, the
       * other is capturing; else the whole rig is stopped. */
      const int other = press == CROWN ? 0 : 1;
      const int cleared = 1 - other;
      if (press == FINISH) {
        CHECK(le_engine_record(r.e, other) == LE_OK);
      } else {
        CHECK(le_engine_stop_track(r.e, other) == LE_OK);
        if (press != RECORD_ON_GRID) {
          CHECK(le_engine_stop_track(r.e, cleared) == LE_OK);
        }
      }
      cu_settle(r.e);
      const float bpm = load_f32(&r.e->a_tempo_bpm_bits);
      CHECK(le_engine_clear_undoable(r.e, cleared) == LE_OK);
      CHECK(le_engine_undo(r.e, cleared) == LE_OK);
      if (applied) cu_run(r.e, CU_BLOCK, 0.0f);
      int32_t rc = LE_OK;
      int32_t refused = LE_ERR_NOT_READY;
      switch (press) {
        case PLAY: rc = le_engine_play(r.e, other); break;
        case PLAY_ALIGNED: rc = le_engine_play_aligned(r.e, other); break;
        case TEMPO: rc = le_engine_set_tempo(r.e, bpm / 2); break;
        case TAP: rc = le_engine_tap_tempo(r.e); break;
        case CROWN: /* the returning track itself */
          rc = le_engine_crown_primary(r.e, cleared);
          refused = LE_ERR_INVALID;
          break;
        case FINISH: refused = LE_OK; /* fall through */
        default: rc = le_engine_record(r.e, other); break;
      }
      CHECK(rc == (applied ? LE_OK : refused));
      cu_run(r.e, CU_BLOCK, 0.0f);
      cu_poll(r.e);
      cu_run(r.e, CU_BLOCK, 0.0f);
      le_track_snapshot back, o;
      le_engine_get_track(r.e, cleared, &back);
      le_engine_get_track(r.e, other, &o);
      CHECK(back.length_frames == CU_LEN);
      const int starts = press <= RECORD && applied;
      const int runs = press == RECORD_ON_GRID || press == FINISH;
      CHECK(back.state == (runs || starts ? LE_TRACK_PLAYING
                                          : LE_TRACK_STOPPED));
      CHECK(o.state == (press == RECORD && applied ? LE_TRACK_OVERDUBBING
                        : starts || press == FINISH ? LE_TRACK_PLAYING
                                                    : LE_TRACK_STOPPED));
      CHECK(load_f32(&r.e->a_tempo_bpm_bits) == bpm);
      if (press == CROWN) {
        CHECK(load_i32(&r.e->a_primary_track) == (applied ? cleared : other));
      }
      le_engine_destroy(r.e);
      CU_ROW(failures, "press %d, applied %d", press, applied);
    }
  }
}

/* A press on the beat grid reads the returning take's: it is refused until that
 * take is there, and then does what it does to any loop. The loop is two bars
 * at 120, a tempo taken from it: the grid's own length, not CU_LEN. */
static void test_grid_presses_behind_a_held_clear_undo(void) {
  printf("test_grid_presses_behind_a_held_clear_undo\n");
  enum { SIGNATURE, SYNC_OFF, BARS_UP, BARS_DOWN, PRESSES };
  static const int bars[PRESSES] = {2, 2, 4, 1}; /* once the take is back */
  for (int press = 0; press < PRESSES; ++press) {
    for (int applied = 0; applied < 2; ++applied) {
      const int failures = g_failures;
      le_engine* e = le_engine_create();
      CHECK(le_engine_configure(e, 48000, 1, 2, 5 * 48000) == LE_OK);
      le_engine_set_rec_dub(e, 0);
      CHECK(le_engine_record(e, 0) == LE_OK);
      cu_run(e, 4 * 48000, 0.25f);
      CHECK(le_engine_record(e, 0) == LE_OK);
      cu_settle(e);
      CHECK(load_i32(&e->a_loop_beats) == 8 && load_i32(&e->a_loop_bars) == 2);
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      if (applied) cu_run(e, CU_BLOCK, 0.0f);
      int32_t rc = LE_OK;
      switch (press) {
        case SIGNATURE: rc = le_engine_set_time_signature(e, 3, 4); break;
        case SYNC_OFF: rc = le_engine_set_sync_tempo(e, 0); break;
        case BARS_UP: rc = le_engine_scale_loop_bars(e, 1); break;
        default: rc = le_engine_scale_loop_bars(e, -1); break;
      }
      CHECK(rc == (applied ? LE_OK : LE_ERR_NOT_READY));
      cu_settle(e);
      const int want = applied ? bars[press] : 2;
      le_track_snapshot t;
      le_engine_get_track(e, 0, &t);
      CHECK(t.state == LE_TRACK_PLAYING && t.length_frames == 4 * 48000);
      CHECK(load_i32(&e->a_loop_bars) == want);
      CHECK(load_i32(&e->a_loop_beats) == 4 * want);
      CHECK(load_i32(&e->a_ts_num) == 4);
      le_engine_destroy(e);
      CU_ROW(failures, "press %d, applied %d", press, applied);
    }
  }
}

/* A save waits until its commands are settled and then reads the tracks: an
 * Undo that was accepted counts, held or posted. */
static void test_settled_waits_for_a_held_clear_undo(void) {
  printf("test_settled_waits_for_a_held_clear_undo\n");
  for (int state = 0; state < CU_CASES; ++state) {
    for (int gap = 0; gap <= CU_BLOCK; gap += CU_BLOCK) {
      const int failures = g_failures;
      cu_rig r = cu_make(state);
      CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
      cu_run(r.e, gap, 0.0f);
      CHECK(le_engine_undo(r.e, 0) == LE_OK);
      int blocks = 0;
      while (!le_engine_commands_settled(r.e) && blocks < 40) {
        cu_poll(r.e);
        cu_run(r.e, CU_BLOCK, 0.0f);
        ++blocks;
      }
      CHECK(blocks < 40);
      CHECK(cu_is_back(&r));
      le_engine_destroy(r.e);
      CU_ROW(failures, "%s, %d frames", cu_names[state], gap);
    }
  }
  /* Ending a performance capture needs only its own command applied. */
  le_engine* e = history_fixture();
  CHECK(perf_arm_dir(e, render_test_dir("held-clear-undo-disarm")) == LE_OK);
  drain(e);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_engine_destroy(e);
}

/* Cut all sound is never refused, and leaves nothing playing: a take an Undo
 * is bringing back returns stopped, as it does when the cut finds it there. */
static void test_cut_sound_behind_a_held_clear_undo(void) {
  printf("test_cut_sound_behind_a_held_clear_undo\n");
  for (int state = 0; state < CU_CASES; ++state) {
    for (int applied = 0; applied < 2; ++applied) {
      const int failures = g_failures;
      cu_rig r = cu_make(state);
      CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
      CHECK(le_engine_undo(r.e, 0) == LE_OK);
      if (applied) cu_run(r.e, CU_BLOCK, 0.0f);
      CHECK(le_engine_cut_sound(r.e) == LE_OK);
      cu_settle(r.e);
      CHECK(cu_track(&r).state == LE_TRACK_STOPPED);
      CHECK(le_engine_play(r.e, 0) == LE_OK);
      cu_settle(r.e);
      CHECK(cu_is_back(&r));
      le_engine_destroy(r.e);
      CU_ROW(failures, "%s, applied %d", cu_names[state], applied);
    }
  }
}

/* A length edit that would re-clock the loop waits for the take an Undo is
 * bringing back, which the new loop could refuse. */
static void test_length_edit_behind_a_held_clear_undo(void) {
  printf("test_length_edit_behind_a_held_clear_undo\n");
  for (int edit = LE_LENGTH_DOUBLE; edit <= LE_LENGTH_LAST_HALF; ++edit) {
    cu_rig r = cu_make(CU_TAKE);
    CHECK(le_engine_record(r.e, 1) == LE_OK);
    cu_run(r.e, CU_LEN, 0.25f);
    CHECK(le_engine_record(r.e, 1) == LE_OK);
    for (int i = 0; i < 5; ++i) cu_settle(r.e);
    uint64_t request = 0;
    CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
    CHECK(le_engine_undo(r.e, 0) == LE_OK);
    CHECK(le_engine_edit_length(r.e, 1, edit, &request) == LE_ERR_NOT_READY);
    cu_settle(r.e);
    CHECK(cu_is_back(&r));
    CHECK(load_i32(&r.e->a_master_len) == CU_LEN);
    le_engine_destroy(r.e);
  }
}

static int cu_blocks_left;
static void cu_block_before_restore(le_engine* e, int stage) {
  if (stage != 6 || cu_blocks_left == 0) return;
  --cu_blocks_left;
  cu_run(e, CU_BLOCK, 0.0f);
}

/* A take cancelled on another track holds the restore back until its report
 * is filed. The callback may publish that report after the drain has read the
 * ring; the Undo still brings the loop back. */
static void test_held_clear_undo_beside_a_cancelled_take(void) {
  printf("test_held_clear_undo_beside_a_cancelled_take\n");
  for (int race = 0; race < 2; ++race) {
    cu_rig r = cu_make(CU_TAKE);
    CHECK(le_engine_record(r.e, 1) == LE_OK);
    cu_run(r.e, 512, 0.25f);
    CHECK(cu_track(&r).state == LE_TRACK_PLAYING);
    CHECK(le_engine_clear_undoable(r.e, 0) == LE_OK);
    CHECK(le_engine_undo(r.e, 0) == LE_OK);
    CHECK(le_engine_undo(r.e, 1) == LE_OK);
    cu_blocks_left = race;
    le_test_fade_hook = cu_block_before_restore;
    if (!race) cu_run(r.e, CU_BLOCK, 0.0f);
    cu_poll(r.e);
    le_test_fade_hook = NULL;
    CHECK(cu_blocks_left == 0);
    cu_settle(r.e);
    CHECK(cu_is_back(&r));
    le_engine_destroy(r.e);
  }
}

/* A performance capture replays both Undos held behind one Clear: the second
 * names the image it brings back though the take has no length yet. */
static void test_held_clear_undos_replay(void) {
  printf("test_held_clear_undos_replay\n");
  le_engine* e = history_fixture();
  float a[HR_LEN], b[HR_LEN], c[HR_LEN];
  history_layer_patterns(a, b, c);
  const char* dir = render_test_dir("held-clear-undos");
  const char* arm = history_arm_image(e, dir);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  static float live[1024];
  int at = history_process(e, live, 0, 37, 1);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  at = history_process(e, live, at, 5, 1);
  le_engine_drain_events(e);
  const int back = at;
  at = history_process(e, live, at, 2 * HR_LEN, 1);
  CHECK(le_perf_disarm(e) == LE_OK);
  for (int i = back; i < at; ++i) {
    CHECK(fabsf(live[i] - (a[i % HR_LEN] + b[i % HR_LEN])) < 1e-6f);
  }
  le_perf_log_entry facts[16];
  const int n = history_source_facts(dir, 0, facts, 16);
  int named = 0;
  for (int i = 0; i < n; ++i) {
    if (facts[i].frame < (uint64_t)back) continue;
    CHECK(facts[i].cmd.restore_log.image_id != 0);
    ++named;
  }
  CHECK(named > 0);
  history_render_parity(e, dir, arm, live, at);
  le_engine_destroy(e);
}

/* A new take whose Record press also ends the first loop (SEG-307): what it
 * does not fill is silent, not the take erased from the track before, clean or
 * heard. */
static void test_take_that_ends_the_first_loop_drops_the_erased_one(void) {
  printf("test_take_that_ends_the_first_loop_drops_the_erased_one\n");
  enum { CAP = 9600, ERASED = 4800, FIRST = 3200, TAKE = 640 };
  /* Not a section of Song or Band, which waits for the first one to end
   * (test_waiting_section_drops_the_erased_take). */
  static const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC,
                                  LE_LOOPER_MODE_BAND, LE_LOOPER_MODE_FREE};
  static float pcm[CAP];
  for (size_t m = 0; m < sizeof(modes) / sizeof(modes[0]); ++m) {
    for (int undoable = 0; undoable < 2; ++undoable) {
      for (int heard = 0; heard < 2; ++heard) {
        le_engine* e = le_engine_create();
        CHECK(le_engine_configure(e, 48000, 1, 1, CAP) == LE_OK);
        CHECK(le_engine_set_looper_mode(e, modes[m]) == LE_OK);
        drain(e);
        const le_record_image image = {.revision = 1, .lane_mask = 1,
                                       .gain = {1.0f},
                                       .heard_mask = (uint32_t)heard};
        CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
        pump_frames(e, .5f, ERASED);
        CHECK(le_engine_record(e, 0) == LE_OK);
        pump_frames(e, 0.0f, 1024);
        CHECK((undoable ? le_engine_clear_undoable(e, 0)
                        : le_engine_clear(e, 0)) == LE_OK);
        pump_frames(e, 0.0f, 1024);
        le_engine_drain_events(e);

        CHECK(le_engine_record_with_image(e, 1, &image) == LE_OK);
        pump_frames(e, .1f, FIRST);
        CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_RECORDING);
        CHECK(load_i32(&e->a_master_len) == 0);
        CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
        pump_frames(e, .2f, TAKE);
        CHECK(load_i32(&e->tracks[1].a_state) != LE_TRACK_RECORDING);
        CHECK(le_engine_record(e, 0) == LE_OK);
        pump_frames(e, 0.0f, 2 * FIRST);

        const int32_t len = load_i32(&e->tracks[0].lanes[0].a_len);
        CHECK(len >= TAKE);
        CHECK(le_engine_export_track(e, 0, pcm, CAP) == len);
        int erased = 0, taken = 0;
        for (int32_t i = 0; i < len; ++i) {
          erased += pcm[i] > .3f;
          taken += pcm[i] > .15f && pcm[i] < .25f;
        }
        CHECK(erased == 0);
        CHECK(taken > 0);
        const int live = load_i32(&e->tracks[0].lanes[0].a_live);
        for (int p = 0; heard && p < LE_HEARD_PLANES; ++p) {
          const float* plane = le_heard_plane(&e->heard[0][0], p, live);
          CHECK(plane != NULL);
          int left = 0;
          for (int32_t i = 0; plane != NULL && i < len; ++i) {
            left += plane[i] > .3f;
          }
          CHECK(left == 0);
        }
        le_engine_destroy(e);
      }
    }
  }
}

/* A Band section that waits for the first one to end does not play the take
 * erased from it either. */
static void test_waiting_section_drops_the_erased_take(void) {
  printf("test_waiting_section_drops_the_erased_take\n");
  enum { CAP = 9600, ERASED = 9000, HALF = 1600, TAKE = 640 };
  static float pcm[CAP];
  for (int heard = 0; heard < 2; ++heard) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 1, CAP) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_BAND) == LE_OK);
    drain(e);
    const le_record_image image = {.revision = 1, .lane_mask = 1,
                                   .gain = {1.0f},
                                   .heard_mask = (uint32_t)heard};
    CHECK(le_engine_record_with_image(e, 2, &image) == LE_OK);
    pump_frames(e, .5f, ERASED);
    CHECK(le_engine_record(e, 2) == LE_OK);
    pump_frames(e, 0.0f, 1024);
    CHECK(le_engine_clear(e, 2) == LE_OK);
    pump_frames(e, 0.0f, 1024);
    le_engine_drain_events(e);

    CHECK(le_engine_record_with_image(e, 1, &image) == LE_OK);
    pump_frames(e, .1f, HALF);
    CHECK(load_i32(&e->a_master_len) == 0);
    CHECK(le_engine_record_with_image(e, 2, &image) == LE_OK);
    pump_frames(e, .1f, HALF);
    CHECK(load_i32(&e->tracks[2].a_state) != LE_TRACK_RECORDING);
    CHECK(le_engine_record(e, 1) == LE_OK);
    for (int i = 0; i < CAP / 64 &&
                    load_i32(&e->tracks[2].a_state) != LE_TRACK_RECORDING; ++i) {
      pump_frames(e, 0.0f, 64);
    }
    CHECK(load_i32(&e->tracks[2].a_state) == LE_TRACK_RECORDING);
    pump_frames(e, .2f, TAKE);
    CHECK(le_engine_record(e, 2) == LE_OK);
    pump_frames(e, 0.0f, CAP);

    const int32_t len = load_i32(&e->tracks[2].lanes[0].a_len);
    CHECK(len > TAKE);
    CHECK(le_engine_export_track(e, 2, pcm, CAP) == len);
    const float* plane = le_heard_plane(
        &e->heard[2][0], 0, load_i32(&e->tracks[2].lanes[0].a_live));
    CHECK(!heard || plane != NULL);
    int erased = 0, taken = 0;
    for (int32_t i = 0; i < len; ++i) {
      erased += pcm[i] > .3f || (heard && plane != NULL && plane[i] > .3f);
      taken += pcm[i] > .15f && pcm[i] < .25f;
    }
    CHECK(erased == 0);
    CHECK(taken > 0);
    le_engine_destroy(e);
  }
}

/* While the first loop records, a Record right behind a Clear of another track
 * is told to ask again: the callback still plays the buffer the new take needs
 * empty. */
static void test_record_behind_a_clear_waits_during_the_first_loop(void) {
  printf("test_record_behind_a_clear_waits_during_the_first_loop\n");
  for (int heard = 0; heard < 2; ++heard) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 1, 9600) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    drain(e);
    const le_record_image image = {.revision = 1, .lane_mask = 1,
                                   .gain = {1.0f},
                                   .heard_mask = (uint32_t)heard};
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    pump_frames(e, .5f, 4800);
    CHECK(le_engine_record(e, 0) == LE_OK);
    pump_frames(e, 0.0f, 1024);
    le_engine_drain_events(e);
    CHECK(le_engine_record_with_image(e, 1, &image) == LE_OK);
    pump_frames(e, .1f, 1024);
    CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_RECORDING);

    CHECK(le_engine_clear(e, 0) == LE_OK);
    const le_lane* lane = &e->tracks[0].lanes[0];
    const float* plays = lane->pool[load_i32(&e->tracks[0].lanes[0].a_live)];
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_ERR_NOT_READY);
    CHECK(lane->pool[load_i32(&e->tracks[0].lanes[0].a_live)] == plays);
    pump_frames(e, .1f, 1024);
    le_engine_drain_events(e);
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    le_engine_destroy(e);
  }
}

/* A host holds a Record back while the track is about to be emptied, whatever
 * empties it; the snapshot still shows the take then. */
static void test_empty_pending_until_the_callback_empties(void) {
  printf("test_empty_pending_until_the_callback_empties\n");
  CHECK(le_engine_empty_pending(NULL, 0) == 0);
  for (int by = 0; by < 3; ++by) { /* Clear, Undo of a take, Undo of a loop */
    le_engine* e = le_engine_create();
    CHECK(le_engine_empty_pending(e, 0) == 0);
    CHECK(le_engine_configure(e, 48000, 1, 1, 9600) == LE_OK);
    CHECK(le_engine_record(e, 0) == LE_OK);
    pump_frames(e, .5f, 1024);
    if (by != 1) {
      CHECK(le_engine_record(e, 0) == LE_OK);
      pump_frames(e, 0.0f, 1024);
    }
    CHECK(le_engine_empty_pending(e, 0) == 0);
    CHECK((by == 0 ? le_engine_clear_undoable(e, 0) : le_engine_undo(e, 0)) ==
          LE_OK);
    CHECK(load_i32(&e->tracks[0].a_state) != LE_TRACK_EMPTY);
    CHECK(le_engine_empty_pending(e, 0) == 1);
    CHECK(le_engine_empty_pending(e, 1) == 0);
    CHECK(le_engine_empty_pending(e, -1) == 0);
    CHECK(le_engine_empty_pending(e, e->track_count) == 0);
    pump_frames(e, 0.0f, 64);
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_EMPTY);
    CHECK(le_engine_empty_pending(e, 0) == 0);
    /* A command that puts the take back is not one that empties. */
    le_engine_drain_events(e);
    CHECK((by == 0 ? le_engine_undo(e, 0) : le_engine_redo(e, 0)) == LE_OK);
    CHECK(le_engine_empty_pending(e, 0) == 0);
    if (by == 0) { /* nor is a Clear whose Undo is held for it */
      pump_frames(e, 0.0f, 64);
      CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      CHECK(le_engine_empty_pending(e, 0) == 0);
    }
    le_engine_destroy(e);
  }
}

static void run_clear_undo_tests(void) {
  test_empty_pending_until_the_callback_empties();
  test_undo_at_any_gap_after_a_clear();
  test_presses_behind_a_held_clear_undo();
  test_record_while_a_cleared_take_returns();
  test_held_clear_undo_refused_by_a_first_take();
  test_transport_behind_a_held_clear_undo();
  test_rig_stop_behind_a_held_clear_undo();
  test_presses_elsewhere_behind_a_held_clear_undo();
  test_grid_presses_behind_a_held_clear_undo();
  test_settled_waits_for_a_held_clear_undo();
  test_cut_sound_behind_a_held_clear_undo();
  test_length_edit_behind_a_held_clear_undo();
  test_held_clear_undo_beside_a_cancelled_take();
  test_take_that_ends_the_first_loop_drops_the_erased_one();
  test_waiting_section_drops_the_erased_take();
  test_record_behind_a_clear_waits_during_the_first_loop();
  test_held_clear_undos_replay();
}
