/* With a tempo set, a take that makes a loop ends on the nearest beat
 * (SEG-321): in every looper mode, however it is closed.
 *
 * The main check needs no model of the engine. A take closed early or late
 * must from then on sound, click included, sample for sample as the same
 * take closed exactly on the beat.
 *
 * Included by test_engine_core.c. */

#define BCL_SR 4000
#define BCL_BEAT 2000 /* 120 BPM */
#define BCL_SEAM (BCL_SR / 100)

typedef struct {
  le_engine* e;
  int64_t at;  /* the frames played so far */
  float* out;  /* what they sounded, when kept */
} bcl_rig;

/* What is played in: never the same twice, and it goes on past every press. */
static float bcl_in(int64_t frame) {
  uint32_t x = (uint32_t)frame * 2654435761u;
  x ^= x >> 15;
  return ((float)(x % 2000u) - 1000.0f) * 2e-4f;
}

static void bcl_run(bcl_rig* r, int64_t frames) {
  float in[64], out[64];
  while (frames > 0) {
    const int n = frames < 64 ? (int)frames : 64;
    for (int i = 0; i < n; ++i) in[i] = bcl_in(r->at + i);
    le_engine_process(r->e, out, in, (uint32_t)n);
    if (r->out != NULL) memcpy(r->out + r->at, out, (size_t)n * sizeof(float));
    r->at += n;
    frames -= n;
    le_engine_drain_events(r->e);
  }
}

static bcl_rig bcl_begin(int32_t mode, int tapped) {
  bcl_rig r = {.e = tg_make_engine_cap(BCL_SR, BCL_SR * 20)};
  CHECK(le_engine_set_looper_mode(r.e, mode) == LE_OK);
  if (tapped) {
    for (int i = 0; i < 4; ++i) {
      CHECK(le_engine_tap_tempo(r.e) == LE_OK);
      bcl_run(&r, BCL_BEAT);
    }
    r.at = 0;
  } else {
    CHECK(le_engine_set_tempo(r.e, 120.0f) == LE_OK);
  }
  CHECK(le_engine_set_click_mode(r.e, LE_CLICK_PLAY_REC) == LE_OK);
  CHECK(le_engine_set_click_output(r.e, 1) == LE_OK);
  le_engine_process(r.e, NULL, NULL, 0);
  return r;
}

static int32_t bcl_len(const bcl_rig* r, int32_t ch) {
  return load_i32(&r->e->tracks[ch].lanes[0].a_len);
}

static const float* bcl_audio(const bcl_rig* r, int32_t ch) {
  const le_lane* ln = &r->e->tracks[ch].lanes[0];
  return ln->pool[load_i32(&ln->a_live)];
}

/* Where the loop on [ch] plays next. */
static int32_t bcl_pos(const bcl_rig* r, int32_t ch) {
  const int32_t mode = load_i32(&r->e->a_looper_mode);
  return mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG
             ? r->e->tracks[ch].free_clock.position
             : r->e->clock.position;
}

/* Waits until control has filed the closed take's Undo entry, or not. */
static void bcl_filed(bcl_rig* r) {
  le_engine* e = r->e;
  for (int i = 0; i < 5000; ++i) {
    le_engine_drain_events(e);
    if (!e->snap_rec_ready &&
        e->snap_rec_seen ==
            atomic_load_explicit(&e->a_snap_rec_seq, memory_order_acquire)) {
      return;
    }
    bcl_run(r, 16);
    ana_sleep_us(1000);
  }
  CHECK(0 && "the close was never handled");
}

/* A take of [press] frames, then [after] more. */
static bcl_rig bcl_take(int32_t mode, int32_t press, int64_t after,
                        float* out) {
  bcl_rig r = bcl_begin(mode, 0);
  r.out = out;
  CHECK(le_engine_record(r.e, 0) == LE_OK);
  bcl_run(&r, press);
  CHECK(le_engine_record(r.e, 0) == LE_OK);
  bcl_run(&r, after);
  return r;
}

static void bcl_sounds_as_on_the_beat(int32_t mode) {
  static const int32_t beats[] = {1, 2, 4, 7, 12};
  static const int32_t offs[] = {-240, -100, -20, 20, 100, 240, 249, -249};
  for (int b = 0; b < CKL_COUNT(beats); ++b) {
    const int32_t line = beats[b] * BCL_BEAT;
    const int64_t total = 2 * (int64_t)line + 3 * BCL_BEAT;
    float* want = (float*)calloc((size_t)total, sizeof(float));
    float* got = (float*)calloc((size_t)total, sizeof(float));
    bcl_rig on = bcl_take(mode, line, total - line, want);
    CHECK(bcl_len(&on, 0) == line);
    CHECK(on.e->tracks[0].undo_count == 0); /* nothing was cut */
    le_engine_destroy(on.e);
    for (int o = 0; o < CKL_COUNT(offs); ++o) {
      const int32_t press = line + offs[o] * BCL_SR / 1000;
      bcl_rig r = bcl_take(mode, press, total - press, got);
      CHECK(bcl_len(&r, 0) == line);
      CHECK(ckl_state(r.e, 0) == LE_TRACK_PLAYING);
      CHECK(r.e->tracks[0].a_take_snaps == 0u); /* no notice */
      /* From the close on, with 20 ms for the gate it opens. */
      const int64_t from = (press > line ? press : line) + 3 * BCL_SEAM;
      int64_t bad = 0, first = -1;
      float loud = 0.0f;
      for (int64_t f = from; f < total; ++f) {
        if (fabsf(want[f]) > loud) loud = fabsf(want[f]);
        if (fabsf(got[f] - want[f]) < 1e-6f) continue;
        if (bad++ == 0) first = f - from;
      }
      if (bad > 0) {
        printf("  mode %d, %d beats, %+d ms: %lld samples differ, from %lld\n",
               mode, beats[b], offs[o], (long long)bad, (long long)first);
      }
      CHECK(loud > 0.1f);
      CHECK(bad == 0);
      le_engine_destroy(r.e);
    }
    free(want);
    free(got);
  }
}

static void test_beat_close_multi(void) {
  printf("test_beat_close_multi\n");
  bcl_sounds_as_on_the_beat(LE_LOOPER_MODE_MULTI);
}
static void test_beat_close_sync(void) {
  printf("test_beat_close_sync\n");
  bcl_sounds_as_on_the_beat(LE_LOOPER_MODE_SYNC);
}
static void test_beat_close_song(void) {
  printf("test_beat_close_song\n");
  bcl_sounds_as_on_the_beat(LE_LOOPER_MODE_SONG);
}
static void test_beat_close_band(void) {
  printf("test_beat_close_band\n");
  bcl_sounds_as_on_the_beat(LE_LOOPER_MODE_BAND);
}
static void test_beat_close_free(void) {
  printf("test_beat_close_free\n");
  bcl_sounds_as_on_the_beat(LE_LOOPER_MODE_FREE);
}

/* The nearest beat, the later one from half way, and never less than one. */
static void test_beat_close_which_beat(void) {
  printf("test_beat_close_which_beat\n");
  const int32_t cases[][2] = {{3 * BCL_BEAT + BCL_BEAT / 2 - 1, 3},
                              {3 * BCL_BEAT + BCL_BEAT / 2, 4},
                              {BCL_BEAT / 2 - 1, 1},
                              {40, 1},
                              {BCL_BEAT + BCL_BEAT / 2 - 1, 1}};
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    for (int c = 0; c < CKL_COUNT(cases); ++c) {
      bcl_rig r = bcl_take(mode, cases[c][0], 2 * BCL_BEAT, NULL);
      CHECK(bcl_len(&r, 0) == cases[c][1] * BCL_BEAT);
      CHECK(ckl_state(r.e, 0) == LE_TRACK_PLAYING);
      le_engine_destroy(r.e);
    }
  }
}

/* While an early press waits for its beat, the take records on, and another
 * Record does nothing new. A Stop, first or later, ends the loop stopped. */
static void test_beat_close_wait(void) {
  printf("test_beat_close_wait\n");
  const int32_t line = 4 * BCL_BEAT;
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    for (int stop = 0; stop <= 1; ++stop) {
      for (int again = 0; again <= 2; ++again) {
        bcl_rig r = bcl_begin(mode, 0);
        CHECK(le_engine_record(r.e, 0) == LE_OK);
        bcl_run(&r, line - 400);
        CHECK((stop ? le_engine_stop_track(r.e, 0)
                    : le_engine_record(r.e, 0)) == LE_OK);
        bcl_run(&r, 100);
        CHECK(ckl_state(r.e, 0) == LE_TRACK_RECORDING);
        if (again == 1) CHECK(le_engine_record(r.e, 0) == LE_OK);
        if (again == 2) CHECK(le_engine_stop_track(r.e, 0) == LE_OK);
        bcl_run(&r, 299);
        CHECK(ckl_state(r.e, 0) == LE_TRACK_RECORDING);
        bcl_run(&r, BCL_SEAM + 200);
        CHECK(ckl_state(r.e, 0) ==
              (stop || again == 2 ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
        CHECK(bcl_len(&r, 0) == line);
        /* All of it is what was played, up to the line. */
        const float* audio = bcl_audio(&r, 0);
        int bad = 0;
        for (int32_t f = BCL_SEAM; f < line; ++f) {
          bad += fabsf(audio[f] - bcl_in(f)) > 1e-6f;
        }
        CHECK(bad == 0);
        le_engine_destroy(r.e);
      }
    }
  }
}

/* The first Undo gives back the take as it was closed, the image an engine
 * whose loops are not on the tempo makes of the same press; the next empties
 * the track; Redo returns both. The tempo stays as it was set. */
static void test_beat_close_undo(void) {
  printf("test_beat_close_undo\n");
  static const int32_t presses[] = {4 * BCL_BEAT + 700, 4 * BCL_BEAT - 700,
                                    BCL_BEAT + 990};
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    for (int c = 0; c < CKL_COUNT(presses); ++c) {
      const int tapped = c == 1;
      const int32_t press = presses[c];
      const int32_t line = cks_whole_beats(press / 4, 120.0f) * BCL_BEAT;
      bcl_rig plain = bcl_begin(mode, tapped);
      CHECK(le_engine_set_sync_tempo(plain.e, 0) == LE_OK);
      bcl_rig r = bcl_begin(mode, tapped);
      const float bpm = load_f32(&r.e->a_tempo_bpm_bits);
      CHECK(fabsf(bpm - 120.0f) < 0.01f);
      const int32_t source = load_i32(&r.e->a_tempo_source);
      CHECK(source ==
            (tapped ? LE_TEMPO_SOURCE_TAPPED : LE_TEMPO_SOURCE_MANUAL));
      bcl_rig* both[] = {&plain, &r};
      for (int i = 0; i < 2; ++i) {
        CHECK(le_engine_record(both[i]->e, 0) == LE_OK);
        bcl_run(both[i], press);
        CHECK(le_engine_record(both[i]->e, 0) == LE_OK);
        bcl_run(both[i], BCL_BEAT);
      }
      CHECK(bcl_len(&plain, 0) == press);
      CHECK(bcl_len(&r, 0) == line);
      bcl_filed(&r);
      const le_track* t = &r.e->tracks[0];
      CHECK(t->undo_count == 1);

      const int32_t lens[] = {press, 0, press, line};
      for (int step = 0; step < 4; ++step) {
        CHECK((step < 2 ? le_engine_undo(r.e, 0) : le_engine_redo(r.e, 0)) ==
              LE_OK);
        bcl_run(&r, 64);
        CHECK(ckl_state(r.e, 0) ==
              (step == 1 ? LE_TRACK_EMPTY : LE_TRACK_PLAYING));
        if (step != 1) CHECK(bcl_len(&r, 0) == lens[step]);
        CHECK(load_f32(&r.e->a_tempo_bpm_bits) == bpm);
        CHECK(load_i32(&r.e->a_tempo_source) == source);
        if (step == 0) {
          int bad = 0;
          for (int32_t f = 0; f < press; ++f) {
            bad += fabsf(bcl_audio(&r, 0)[f] - bcl_audio(&plain, 0)[f]) > 1e-6f;
          }
          CHECK(bad == 0);
        }
      }
      le_engine_destroy(plain.e);
      le_engine_destroy(r.e);
    }
  }
}

/* A Session keeps the loop on the beat and not the length that was pressed:
 * loaded, that Undo would be refused and stand before the ones beneath it. An
 * overdub on it is kept, and so is the length a Session saved after the Undo
 * finds live. */
static void test_beat_close_session(void) {
  printf("test_beat_close_session\n");
  const int32_t line = 4 * BCL_BEAT, press = line + 300;
  int32_t kinds[8], skipped[8], starts[8], undo = -1;
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    bcl_rig r = bcl_take(mode, press, BCL_BEAT, NULL);
    bcl_filed(&r);
    CHECK(r.e->tracks[0].undo_count == 1);
    CHECK(le_engine_export_history(r.e, 0, kinds, skipped, starts, 8, &undo) ==
          0);
    CHECK(undo == 0);
    CHECK(le_engine_undo(r.e, 0) == LE_OK);
    bcl_run(&r, 64);
    CHECK(bcl_len(&r, 0) == press);
    CHECK(le_engine_export_history(r.e, 0, kinds, skipped, starts, 8, &undo) ==
          0);
    CHECK(undo == 0);
    CHECK(le_engine_redo(r.e, 0) == LE_OK);
    bcl_run(&r, 64);
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    bcl_run(&r, line);
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    bcl_run(&r, 2 * line);
    const int32_t layers = r.e->tracks[0].undo_count - 1;
    CHECK(layers > 0);
    CHECK(le_engine_export_history(r.e, 0, kinds, skipped, starts, 8, &undo) ==
          layers);
    CHECK(undo == layers && kinds[0] == LE_HIST_LAYER);
    le_engine_destroy(r.e);
  }
}

/* In Free and Song each track's length is its own, so its Undo stays when
 * another track has a take. The others' loops share one length. */
static void test_beat_close_undo_two_tracks(void) {
  printf("test_beat_close_undo_two_tracks\n");
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    const int own = mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG;
    bcl_rig r = bcl_take(mode, 4 * BCL_BEAT + 300, BCL_BEAT, NULL);
    bcl_filed(&r);
    CHECK(r.e->tracks[0].undo_count == 1);
    CHECK(le_engine_record(r.e, 1) == LE_OK);
    int64_t waited = 0;
    while (ckl_state(r.e, 1) != LE_TRACK_RECORDING && waited < 6 * BCL_BEAT) {
      bcl_run(&r, 1);
      ++waited;
    }
    bcl_run(&r, 3 * BCL_BEAT - 300);
    const int32_t press = r.e->tracks[1].record_pos;
    CHECK(le_engine_record(r.e, 1) == LE_OK);
    bcl_run(&r, BCL_BEAT);
    CHECK(r.e->tracks[0].undo_count == own);
    if (own) {
      CHECK(bcl_len(&r, 1) == 3 * BCL_BEAT);
      bcl_filed(&r);
      CHECK(r.e->tracks[1].undo_count == 1);
      CHECK(le_engine_undo(r.e, 1) == LE_OK);
      bcl_run(&r, 64);
      CHECK(bcl_len(&r, 1) == press);
      CHECK(bcl_len(&r, 0) == 4 * BCL_BEAT);
      CHECK(le_engine_undo(r.e, 0) == LE_OK);
      bcl_run(&r, 64);
      CHECK(bcl_len(&r, 0) == 4 * BCL_BEAT + 300);
    }
    le_engine_destroy(r.e);
  }
}

/* A press on another track closes the first take there and then. Past the
 * line, it is cut at it. Short of it, the rest is silence, and the loop plays
 * on from where the take ended, so the next take is in time. [offset] is the
 * latency later takes are moved back by; the first is not. */
static void bcl_next_track(int32_t mode, int32_t off, int32_t offset) {
  const int32_t line = 4 * BCL_BEAT;
  const int32_t press = line + off;
  bcl_rig r = bcl_begin(mode, 0);
  /* What an earlier take left past this one's end must not be heard. */
  CHECK(le_engine_record(r.e, 0) == LE_OK);
  bcl_run(&r, 2 * line);
  CHECK(le_engine_clear(r.e, 0) == LE_OK);
  bcl_run(&r, 64);
  le_engine_set_record_offset(r.e, offset);
  bcl_run(&r, 64);
  const int64_t from = r.at;
  CHECK(le_engine_record(r.e, 0) == LE_OK);
  bcl_run(&r, press);
  CHECK(le_engine_record(r.e, 1) == LE_OK);
  bcl_run(&r, 1);
  if (ckl_state(r.e, 0) == LE_TRACK_RECORDING) {
    /* In Song the next section waits until this one is closed. */
    CHECK(mode == LE_LOOPER_MODE_SONG);
    CHECK(le_engine_record(r.e, 0) == LE_OK);
    bcl_run(&r, BCL_BEAT);
    CHECK(bcl_len(&r, 0) == line);
    le_engine_destroy(r.e);
    return;
  }
  CHECK(bcl_len(&r, 0) == line);
  CHECK(bcl_pos(&r, 0) == (press + 1) % line);
  const float* audio = bcl_audio(&r, 0);
  int wrong = 0, loud = 0;
  for (int32_t f = BCL_SEAM; f < line; ++f) {
    if (f >= press) {
      loud += audio[f] != 0.0f;
    } else if (off >= 0 || f < press - BCL_SEAM) {
      wrong += fabsf(audio[f] - bcl_in(from + f)) > 1e-6f;
    }
  }
  CHECK(wrong == 0);
  CHECK(loud == 0);
  le_engine_destroy(r.e);
}

static void test_beat_close_by_next_track(void) {
  printf("test_beat_close_by_next_track\n");
  static const int32_t offs[] = {-900, -200, 0, 200, 900};
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    for (int o = 0; o < CKL_COUNT(offs); ++o) {
      bcl_next_track(mode, offs[o], 0);
      bcl_next_track(mode, offs[o], 120);
    }
  }
}

/* A take cancelled by Undo comes back with Redo on whole beats, and so does
 * one a Clear froze. */
static void test_beat_close_cancelled(void) {
  printf("test_beat_close_cancelled\n");
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    for (int clear = 0; clear <= 1; ++clear) {
      for (int32_t off = -600; off <= 600; off += 600) {
        bcl_rig r = bcl_begin(mode, 0);
        CHECK(le_engine_record(r.e, 0) == LE_OK);
        bcl_run(&r, 4 * BCL_BEAT + off);
        CHECK((clear ? le_engine_clear_undoable(r.e, 0)
                     : le_engine_undo(r.e, 0)) == LE_OK);
        bcl_run(&r, 640);
        CHECK(ckl_state(r.e, 0) == LE_TRACK_EMPTY);
        CHECK((clear ? le_engine_undo(r.e, 0) : le_engine_redo(r.e, 0)) ==
              LE_OK);
        bcl_run(&r, 640);
        CHECK(bcl_len(&r, 0) == 4 * BCL_BEAT);
        le_engine_destroy(r.e);
      }
    }
  }
}

/* What keeps the length that was pressed. */
static void test_beat_close_exceptions(void) {
  printf("test_beat_close_exceptions\n");
  enum { NO_TEMPO, NOT_ON_TEMPO, SET_LENGTH, EXTERNAL, NO_ROOM, CASES };
  for (int32_t mode = 0; mode <= LE_LOOPER_MODE_FREE; ++mode) {
    for (int c = 0; c < CASES; ++c) {
      /* An external clock ends the takes of the others on its bars. */
      if (c == EXTERNAL && mode != LE_LOOPER_MODE_FREE &&
          mode != LE_LOOPER_MODE_SONG) {
        continue;
      }
      bcl_rig r = bcl_begin(mode, 0);
      int32_t press = 4 * BCL_BEAT - 300;
      if (c == NO_TEMPO) CHECK(le_engine_clear_tempo(r.e) == LE_OK);
      if (c == NOT_ON_TEMPO) CHECK(le_engine_set_sync_tempo(r.e, 0) == LE_OK);
      if (c == SET_LENGTH) {
        CHECK(le_engine_set_track_length_preset(r.e, 0, 2) == LE_OK);
      }
      if (c == EXTERNAL) r.e->clock_source = 0;
      if (c == NO_ROOM) press = r.e->max_loop_frames - 300;
      bcl_run(&r, 64);
      CHECK(le_engine_record(r.e, 0) == LE_OK);
      bcl_run(&r, press);
      CHECK(le_engine_record(r.e, 0) == LE_OK);
      bcl_run(&r, BCL_BEAT);
      if (bcl_len(&r, 0) != press) {
        printf("  mode %d, case %d: %d, not %d\n", mode, c, bcl_len(&r, 0),
               press);
      }
      CHECK(bcl_len(&r, 0) == press);
      if (c == EXTERNAL) r.e->clock_source = -1;
      le_engine_destroy(r.e);
    }
  }
}
