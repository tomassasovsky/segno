/* SEG-276, SEG-267: what a Sync or Band take was played past the length it
 * keeps is an overdub over its start, and a take a Clear or an Undo stopped
 * comes back with all of it. Included by test_engine_core.c after
 * test_engine_clock.h; the loops run at 1000 Hz, so a seam fade is 10 frames.
 *
 * Every frame of the input differs from its neighbours, so a frame in the
 * wrong place, or missing, is seen. */

enum { TX_BASE = 4000, TX_CAP = 40000, TX_FADE = 10 };

static float tx_in(int64_t n) {
  return 0.4f + 0.2f * sinf((float)n * 0.013f) + 0.1f * sinf((float)n * 0.0071f);
}

/* `frames` of the signal, from its frame *at on. */
static void tx_feed(le_engine* e, int64_t* at, int frames) {
  float in[64], out[64];
  while (frames > 0) {
    const int n = frames > 64 ? 64 : frames;
    for (int i = 0; i < n; ++i) in[i] = tx_in(*at + i);
    le_engine_process(e, out, in, (uint32_t)n);
    le_engine_drain_events(e);
    *at += n;
    frames -= n;
  }
}

typedef struct tx_take {
  int32_t base, cap, start, offset, played;
  int band, rec_dub;
  int32_t lanes; /* 0: one */
  int bars;      /* quantized to bars of six beats at 30 BPM: 12000 frames */
} tx_take;

/* A primary of c->base silent frames on track 0 and a take on track 1 that
 * began at c->start and has captured c->played frames of the signal. */
static le_engine* tx_record(const tx_take* c) {
  le_engine* e = tg_make_engine_cap(1000, c->cap);
  CHECK(le_engine_set_tempo(e, c->bars ? 30.0f : 120.0f) == LE_OK);
  if (c->bars) CHECK(le_engine_set_time_signature(e, 6, 4) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, c->band ? LE_LOOPER_MODE_BAND
                                             : LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  CHECK(le_engine_crown_primary(e, 0) == LE_OK);
  drain(e);
  tg_advance(e, 1);
  tg_record_defining_loop(e, c->base);
  if (c->lanes > 0) CHECK(le_engine_set_lane_count(e, 1, c->lanes) == LE_OK);
  CHECK(le_engine_set_record_offset(e, c->offset) == LE_OK);
  CHECK(le_engine_set_rec_dub(e, c->rec_dub) == LE_OK);
  if (c->bars) {
    CHECK(timing_remember(e, LE_GRID_DIV_BAR) == LE_OK);
    timing_gate(e, 1);
    drain(e);
  }
  if (c->start > 0) CHECK(record_start_sound(e, 1) == LE_OK);
  qa_advance_to(e, 0.0f, c->start > 0 ? c->start : c->base - 100);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  if (c->start == 0) qa_advance_to(e, 0.0f, 0);
  int64_t at = 0;
  tx_feed(e, &at, c->played);
  CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_RECORDING);
  CHECK(e->tracks[1].record_start == c->start);
  CHECK(e->tracks[1].record_pos == c->start + c->played);
  return e;
}

/* What position q of the kept take holds ([len] frames), alone or, with
 * [over], under what was played past it; [faded]: the overdub ends there. */
static float tx_want(const tx_take* c, int32_t len, int32_t q, int over,
                     int faded) {
  const int32_t s = c->start - c->offset;
  const int32_t extra = c->played > len ? c->played - len : 0;
  const int32_t from = s < 0 ? -s : 0;
  const int32_t j = (((q - s) % len) + len) % len;
  if (s + j < 0) return tx_in(len + j); /* the latency: the take goes on */
  float take = j < c->played ? tx_in(j) : 0.0f;
  if (extra <= from || j >= extra) return take;
  const float more = tx_in(len + j);
  if (from == 0 && j < TX_FADE) {
    const float x = (float)j / TX_FADE;
    take = more * (1.0f - x) + take * x;
  }
  if (!over || j < from) return take;
  float g = j - from < TX_FADE ? (float)(j - from) / TX_FADE : 1.0f;
  if (faded && extra - 1 - j < TX_FADE) g *= (float)(extra - 1 - j) / TX_FADE;
  return take + more * g;
}

/* How many positions of image [ordinal] of track 1 differ from tx_want. */
static int tx_wrong(le_engine* e, const tx_take* c, int32_t len, int ordinal,
                    int over, int faded) {
  float* got = malloc((size_t)len * sizeof(float));
  CHECK(got != NULL);
  CHECK(le_engine_export_layer(e, 1, 0, ordinal, got, len) == len);
  int bad = 0;
  for (int32_t q = 0; q < len; ++q) {
    if (fabsf(got[q] - tx_want(c, len, q, over, faded)) > 1e-5f) {
      if (bad++ == 0) {
        printf("  FAIL: len %d start %d offset %d image %d at %d: %g, want %g\n",
               len, c->start, c->offset, ordinal, q, got[q],
               tx_want(c, len, q, over, faded));
      }
    }
  }
  free(got);
  return bad;
}

static le_track_snapshot tx_track(le_engine* e) {
  le_track_snapshot s;
  le_engine_get_track(e, 1, &s);
  return s;
}

/* Undo removes the overdub and then the take, and Redo brings each back,
 * above whatever Redo already offered. */
static void tx_check_history(le_engine* e, const tx_take* c, int32_t len) {
  le_engine_drain_events(e);
  CHECK(tx_track(e).undo_depth == 1);
  CHECK(tx_wrong(e, c, len, 0, 0, 0) == 0);
  CHECK(tx_wrong(e, c, len, 1, 1, 1) == 0);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  drain(e);
  CHECK(tx_track(e).undo_depth == 0);
  CHECK(tx_track(e).length_frames == len);
  CHECK(tx_wrong(e, c, len, 0, 0, 0) == 0);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  drain(e);
  CHECK(tx_track(e).state == LE_TRACK_EMPTY);
  CHECK(le_engine_redo(e, 1) == LE_OK);
  drain(e);
  CHECK(tx_track(e).length_frames == len);
  CHECK(tx_wrong(e, c, len, 0, 0, 0) == 0);
  CHECK(le_engine_redo(e, 1) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  CHECK(tx_track(e).undo_depth == 1);
  CHECK(tx_wrong(e, c, len, 1, 1, 1) == 0);
}

static const struct { int32_t played, len; } tx_lengths[] = {
    {3400, 2000}, {6900, 4000}, {13900, 8000}, {2060, 2000}, {4030, 4000}};

/* Each length a press can leave a take short of, in Sync and Band, from the
 * loop top and from the middle of the loop, with and without a latency
 * offset, ended by Record or by Stop. */
static void test_take_extra_is_an_overdub(void) {
  printf("test_take_extra_is_an_overdub\n");
  for (int n = 0; n < 5; ++n) {
    for (int v = 0; v < 8; ++v) {
      const int late = tx_lengths[n].played - tx_lengths[n].len < 40;
      tx_take c = {TX_BASE, TX_CAP, (v & 1) ? 2600 : 0, (v & 2) ? 17 : 0,
                   tx_lengths[n].played, (v & 4) != 0, 0};
      const int32_t len = tx_lengths[n].len;
      le_engine* e = tx_record(&c);
      if (v & 1) {
        CHECK(le_engine_stop_track(e, 1) == LE_OK);
      } else {
        CHECK(le_engine_record(e, 1) == LE_OK);
      }
      drain(e);
      settle_layers(e);
      CHECK(tx_track(e).state ==
            ((v & 1) ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      CHECK(tx_track(e).length_frames == len);
      if (!late) {
        tx_check_history(e, &c, len);
      } else {
        /* A press 30 ms late makes no layer, and its loop still wraps on what
         * was played there. */
        CHECK(tx_track(e).undo_depth == 0);
        CHECK(tx_wrong(e, &c, len, 0, 0, 0) == 0);
      }
      CHECK(load_i32((_Atomic int32_t*)&e->a_take_extra_dropped) == 0);
      le_engine_destroy(e);
    }
  }
}

/* A part shorter than 40 ms is dropped, one of 40 ms is an overdub; when a dub
 * goes on from the take, even the shorter one belongs to it. */
static void test_take_extra_shortest(void) {
  printf("test_take_extra_shortest\n");
  for (int n = 39; n <= 40; ++n) {
    for (int offset = 0; offset <= 17; offset += 17) {
      const tx_take c = {TX_BASE, TX_CAP, 0, offset, TX_BASE + offset + n, 0, 0};
      le_engine* e = tx_record(&c);
      CHECK(le_engine_record(e, 1) == LE_OK);
      drain(e);
      settle_layers(e);
      CHECK(tx_track(e).undo_depth == (n == 40 ? 1 : 0));
      CHECK(load_i32((_Atomic int32_t*)&e->a_take_extra_dropped) == 0);
      le_engine_destroy(e);
    }
  }
  const tx_take c = {TX_BASE, TX_CAP, 0, 0, TX_BASE + 30, 0, 1};
  le_engine* e = tx_record(&c);
  CHECK(le_engine_record(e, 1) == LE_OK);
  int64_t at = c.played;
  tx_feed(e, &at, 300);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tx_feed(e, &at, 64);
  settle_layers(e);
  CHECK(tx_track(e).undo_depth == 1);
  const float* got = cx_take(e, 1);
  int bad = 0;
  for (int32_t i = 20; i < 300; ++i) {
    bad += fabsf(got[i] - tx_in(i) - tx_in(TX_BASE + i)) > 1e-5f;
  }
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* A take at 7/8 of the longer length rounds up and leaves nothing over. */
static void test_take_extra_only_when_rounded_down(void) {
  printf("test_take_extra_only_when_rounded_down\n");
  const int32_t played[] = {1500, 2000, 3500, 4000, 7000, 8000, 14000};
  for (int n = 0; n < 7; ++n) {
    const tx_take c = {TX_BASE, TX_CAP, 0, 0, played[n], 0, 0};
    le_engine* e = tx_record(&c);
    CHECK(le_engine_record(e, 1) == LE_OK);
    drain(e);
    tg_advance(e, 200);
    CHECK(tx_track(e).undo_depth == 0);
    CHECK(tx_track(e).length_frames >= played[n]);
    CHECK(load_i32((_Atomic int32_t*)&e->a_take_extra_dropped) == 0);
    le_engine_destroy(e);
  }
}

/* No memory for the layer: the take as it was before SEG-276, and counted. */
static void test_take_extra_without_a_layer(void) {
  printf("test_take_extra_without_a_layer\n");
  const tx_take c = {TX_BASE, TX_CAP, 0, 0, 6000, 0, 0};
  le_engine* e = tx_record(&c);
  e->tracks[1].dub_slot = -1;
  e->tracks[1].dub_spare = -1;
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  settle_layers(e);
  CHECK(tx_track(e).undo_depth == 0);
  CHECK(tx_track(e).length_frames == TX_BASE);
  const float* got = cx_take(e, 1);
  int bad = 0;
  for (int i = 0; i < TX_BASE; ++i) {
    bad += fabsf(got[i] - tx_want(&c, TX_BASE, i, 0, 0)) > 1e-5f;
  }
  CHECK(bad == 0);
  CHECK(load_i32((_Atomic int32_t*)&e->a_take_extra_dropped) == 1);
  le_engine_destroy(e);
}

/* With record/dub on, the dub goes on from the overdub's end as one pass. */
static void test_take_extra_goes_on_as_a_dub(void) {
  printf("test_take_extra_goes_on_as_a_dub\n");
  for (int n = 0; n < 3; ++n) {
    tx_take c = {TX_BASE, TX_CAP, 0, 0, tx_lengths[n].played, 0, 1};
    const int32_t len = tx_lengths[n].len;
    le_engine* e = tx_record(&c);
    CHECK(le_engine_record(e, 1) == LE_OK);
    int64_t at = c.played;
    tx_feed(e, &at, 300);
    CHECK(tx_track(e).state == LE_TRACK_OVERDUBBING);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tx_feed(e, &at, 64);
    settle_layers(e);
    CHECK(tx_track(e).undo_depth == 1);
    CHECK(tx_wrong(e, &c, len, 0, 0, 0) == 0);
    const float* got = cx_take(e, 1);
    int bad = 0;
    for (int32_t i = 20; i < c.played - len + 300; ++i) {
      bad += fabsf(got[i] - tx_in(i) - tx_in(len + i)) > 1e-5f;
    }
    CHECK(bad == 0);
    /* A second pass is a layer of its own. */
    CHECK(le_engine_record(e, 1) == LE_OK);
    tx_feed(e, &at, 200);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tx_feed(e, &at, 64);
    settle_layers(e);
    CHECK(tx_track(e).undo_depth == 2);
    le_engine_destroy(e);
  }
}

/* SEG-268: a take that ended itself at the longest length goes on as an
 * overdub that Undo removes alone. */
static void test_take_full_overdub_is_its_own_layer(void) {
  printf("test_take_full_overdub_is_its_own_layer\n");
  const tx_take c = {TX_BASE, TX_CAP, 0, 0, 4 * TX_BASE - 1, 0, 0};
  le_engine* e = tx_record(&c);
  int64_t at = c.played;
  tx_feed(e, &at, 500);
  CHECK(tx_track(e).state == LE_TRACK_OVERDUBBING);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tx_feed(e, &at, 64);
  settle_layers(e);
  CHECK(tx_track(e).undo_depth == 1);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  drain(e);
  const float* got = cx_take(e, 1);
  int bad = 0;
  for (int32_t i = TX_FADE; i < 4 * TX_BASE; ++i) bad += got[i] != tx_in(i);
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* An overdub on a half loop, stopped part way: its undo layer is the loop
 * before it, over the half's own length. */
static void test_half_loop_overdub_layer(void) {
  printf("test_half_loop_overdub_layer\n");
  const tx_take c = {TX_BASE, TX_CAP, 0, 0, 2000, 0, 0};
  le_engine* e = tx_record(&c);
  CHECK(le_engine_record(e, 1) == LE_OK);
  int64_t at = c.played;
  tx_feed(e, &at, 900);
  settle_layers(e);
  float before[2000], after[2000];
  CHECK(tx_track(e).length_frames == 2000);
  CHECK(le_engine_export_track(e, 1, before, 2000) == 2000);
  for (int slot = 0; slot < LE_POOL_SLOTS; ++slot) {
    float* b = e->tracks[1].lanes[0].pool[slot];
    if (b == NULL || slot == load_i32(&e->tracks[1].lanes[0].a_live)) continue;
    for (int32_t i = 0; i < 4000; ++i) b[i] = 9.0f;
  }
  CHECK(le_engine_record(e, 1) == LE_OK);
  tx_feed(e, &at, 300);
  const int32_t shadow = e->tracks[1].dub_slot;
  CHECK(shadow >= 0);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tx_feed(e, &at, 64);
  settle_layers(e);
  CHECK(tx_track(e).undo_depth == 1);
  for (int32_t i = 2000; i < 4000; ++i) {
    if (e->tracks[1].lanes[0].pool[shadow][i] == 9.0f) continue;
    CHECK(0 && "the drain wrote past the half's layer");
    break;
  }
  CHECK(le_engine_undo(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_export_track(e, 1, after, 2000) == 2000);
  CHECK(memcmp(before, after, sizeof(before)) == 0);
  le_engine_destroy(e);
}

/* SEG-267: a Clear while the take records, and one while the fold still runs,
 * then its Undo: the whole take, stopped, with the overdub on its own layer.
 * The loops are longer than one block's share of the fold. */
static void test_take_clear_undo_keeps_all(void) {
  printf("test_take_clear_undo_keeps_all\n");
  const struct { int32_t start, played, len; } takes[] = {
      {75000, 97500, 100000},  /* past the loop's end, no longer than it */
      {0, 150000, 100000},      /* longer than the length it keeps */
      {75000, 162500, 100000},  /* both */
      {62500, 47500, 50000},  /* a half, wholly past it */
      {62500, 77500, 50000}};
  for (int n = 0; n < 5; ++n) {
    for (int during_fold = 0; during_fold < 2; ++during_fold) {
      const tx_take c = {100000, 500000, takes[n].start, 0, takes[n].played, 0,
                         0};
      const int32_t len = takes[n].len;
      const int over = c.played > len;
      le_engine* e = tx_record(&c);
      if (during_fold) {
        CHECK(le_engine_record(e, 1) == LE_OK);
        float z = 0.0f;
        le_engine_process(e, &z, &z, 0);
        if (n < 3) CHECK(e->tracks[1].fold.left > 0);
      }
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      drain(e);
      CHECK(tx_track(e).state == LE_TRACK_EMPTY);
      CHECK(tx_track(e).undo_depth == 0);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      drain(e);
      le_engine_drain_events(e);
      CHECK(tx_track(e).length_frames == len);
      CHECK(tx_track(e).undo_depth == (over ? 1 : 0));
      if (over) {
        tx_check_history(e, &c, len);
      } else {
        /* The take's own ends fade into the silence around it. */
        const float* got = cx_take(e, 1);
        int bad = 0;
        for (int32_t j = TX_FADE; j < c.played - TX_FADE; ++j) {
          bad += got[(c.start + j) % len] != tx_in(j);
        }
        CHECK(bad == 0);
      }
      le_engine_destroy(e);
    }
  }
}

/* The take under the overdub used the tempo it was recorded with, however its
 * layer was filed (SEG-278): undoing to it does not free the tempo. */
static void test_take_extra_layer_keeps_the_tempo(void) {
  printf("test_take_extra_layer_keeps_the_tempo\n");
  enum { AS_PLAYED, CLEARED, CLEARED_IN_THE_FOLD, REOPENED, WAYS };
  for (int way = 0; way < WAYS; ++way) {
    const tx_take c = {100000, 500000, 0, 0, 150000, 0, 0};
    le_engine* e = tx_record(&c);
    CHECK(le_engine_record(e, 1) == LE_OK);
    float z = 0.0f;
    le_engine_process(e, &z, &z, 0);
    CHECK(e->tracks[1].fold.left > 0);
    if (way == AS_PLAYED || way == CLEARED) {
      int64_t at = c.played;
      tx_feed(e, &at, 1000);
    }
    if (way == CLEARED || way == CLEARED_IN_THE_FOLD) {
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      drain(e);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      drain(e);
    }
    if (way == REOPENED) {
      int32_t outcome = -99, mask = -99;
      CHECK(le_engine_reopen_configured(e, 1000, 1, 1, 500000, &outcome,
                                        &mask) == LE_OK);
    }
    le_engine_drain_events(e);
    CHECK(tx_track(e).undo_depth == 1);
    CHECK(le_track_timed(&e->tracks[1]));
    CHECK(le_engine_undo(e, 1) == LE_OK);
    drain(e);
    CHECK(tx_track(e).length_frames == 100000);
    CHECK(le_track_timed(&e->tracks[1]));
    le_engine_destroy(e);
  }
}

/* The content keys of track 1's images, oldest first. A Clear that was undone
 * lists the image it took off a second time, for its Redo. */
static int32_t tx_keys(le_engine* e, uint32_t* keys) {
  le_engine_drain_events(e);
  return le_engine_export_image_keys(e, 1, keys, 4);
}

/* A save tells by the content keys which recordings it still holds (SEG-138):
 * the take alone and the take with its overdub have a key each, which Undo,
 * Redo and a Clear leave with them, and what is dubbed later has another. */
static void test_take_extra_images_keep_their_keys(void) {
  printf("test_take_extra_images_keep_their_keys\n");
  enum { AS_PLAYED, CLEARED_IN_THE_FOLD, REOPENED, REOPENED_IN_A_DUB, WAYS };
  for (int way = 0; way < WAYS; ++way) {
    const tx_take c = {100000, 500000, 0, 0, 150000, 0,
                       way == REOPENED_IN_A_DUB};
    le_engine* e = tx_record(&c);
    CHECK(le_engine_record(e, 1) == LE_OK);
    float z = 0.0f;
    le_engine_process(e, &z, &z, 0);
    CHECK(e->tracks[1].fold.left > 0);
    if (way == AS_PLAYED) {
      int64_t at = c.played;
      tx_feed(e, &at, 1000);
    }
    if (way == CLEARED_IN_THE_FOLD) {
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      drain(e);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      drain(e);
    }
    if (way == REOPENED || way == REOPENED_IN_A_DUB) {
      int64_t at = c.played;
      if (way == REOPENED_IN_A_DUB) tx_feed(e, &at, 500);
      int32_t outcome = -99, mask = -99;
      CHECK(le_engine_reopen_configured(e, 1000, 1, 1, 500000, &outcome,
                                        &mask) == LE_OK);
      CHECK(mask == 0);
      CHECK(le_engine_play(e, 1) == LE_OK);
      drain(e);
    }
    uint32_t was[4] = {0}, now[4] = {0};
    CHECK(tx_keys(e, was) >= 2);
    CHECK(was[2] == 0u || was[2] == was[1]);
    CHECK(was[0] != 0u && was[1] != 0u && was[0] != was[1]);
    CHECK(tx_wrong(e, &c, 100000, 0, 0, 0) == 0);
    CHECK(tx_wrong(e, &c, 100000, 1, 1, 1) == 0);
    for (int k = 0; k < 3; ++k) {
      CHECK((k == 0   ? le_engine_undo(e, 1)
             : k == 1 ? le_engine_redo(e, 1)
                      : le_engine_clear_undoable(e, 1)) == LE_OK);
      drain(e);
      le_engine_drain_events(e);
      if (k == 2) {
        CHECK(le_engine_undo(e, 1) == LE_OK);
        drain(e);
      }
      CHECK(tx_keys(e, now) >= 2);
      CHECK(now[0] == was[0] && now[1] == was[1]);
    }
    CHECK(tx_wrong(e, &c, 100000, 0, 0, 0) == 0);
    CHECK(tx_wrong(e, &c, 100000, 1, 1, 1) == 0);
    CHECK(le_engine_record(e, 1) == LE_OK);
    int64_t at = 0;
    tx_feed(e, &at, 2000);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tx_feed(e, &at, 5000);
    CHECK(tx_keys(e, now) == 3);
    CHECK(now[0] == was[0] && now[1] == was[1]);
    CHECK(now[2] != 0u && now[2] != was[0] && now[2] != was[1]);
    le_engine_destroy(e);
  }
}

/* A quantized finish that rounds back to the grid with record/dub on: the dub
 * goes on from the press, not from the take's end, and the overdub's layer
 * still holds the take alone. With eight lanes the first chunk of the fold is
 * shorter than the frames rounded back. */
static void test_take_extra_quantized_round_back(void) {
  printf("test_take_extra_quantized_round_back\n");
  enum { L = 96000, BACK = 5000 };
  for (int v = 0; v < 4; ++v) {
    const int laps = v & 1;
    const tx_take c = {L, 400000, 0, 0, L * 3 / 2, 0, 1,
                       (v & 2) ? 8 : 0, 1};
    le_engine* e = tx_record(&c);
    int64_t at = c.played;
    tx_feed(e, &at, BACK);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tx_feed(e, &at, laps ? L + 1000 : 1000);
    CHECK(tx_track(e).state == LE_TRACK_OVERDUBBING);
    CHECK(le_engine_stop_track(e, 1) == LE_OK); /* at once, off the grid */
    tx_feed(e, &at, 64);
    tg_advance(e, L); /* the fold, then the last pass's drain */
    settle_layers(e);
    le_engine_drain_events(e);
    CHECK(tx_track(e).length_frames == L);
    CHECK(tx_track(e).undo_depth == 1 + laps);
    CHECK(tx_wrong(e, &c, L, 0, 0, 0) == 0);
    /* The first pass: the overdub, faded out at its end, a gap, the dub. */
    float* got = malloc(L * sizeof(float));
    CHECK(le_engine_export_layer(e, 1, 0, 1, got, L) == L);
    int bad = 0;
    for (int32_t q = 0; q < L; ++q) {
      const int32_t punch = L / 2 + BACK;
      if (q >= punch && (q < punch + 2 * TX_FADE || q >= punch + 900)) continue;
      const float want = tx_want(&c, L, q, 1, 1) +
                         (q >= punch ? tx_in((int64_t)L + q) : 0.0f);
      if (fabsf(got[q] - want) > 1e-5f && bad++ == 0) {
        printf("  FAIL: case %d at %d: %g, want %g\n", v, q, got[q], want);
      }
    }
    CHECK(bad == 0);
    free(got);
    le_engine_destroy(e);
  }
}

/* The dub that goes on from a take reaches the loop's end before the fold has
 * been round it, with many lanes and long blocks: the layer waits for it. */
static void test_take_extra_boundary_waits_for_the_fold(void) {
  printf("test_take_extra_boundary_waits_for_the_fold\n");
  enum { L = 96000, PLAYED = L * 17 / 10, BLOCK = 4096 };
  const tx_take c = {L, 400000, 0, 0, PLAYED, 0, 1, 8};
  le_engine* e = tx_record(&c);
  CHECK(le_engine_record(e, 1) == LE_OK);
  static float in[BLOCK], out[BLOCK];
  int early = 0;
  for (int64_t at = PLAYED; at < PLAYED + 2 * L; at += BLOCK) {
    for (int i = 0; i < BLOCK; ++i) in[i] = tx_in(at + i);
    le_engine_process(e, out, in, BLOCK);
    early += e->tracks[1].fold.left > 0 &&
             e->tracks[1].dub_slot != e->tracks[1].fold.shadow;
    le_engine_drain_events(e);
  }
  CHECK(early == 0);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  tg_advance(e, L);
  settle_layers(e);
  CHECK(tx_track(e).undo_depth >= 1);
  CHECK(tx_wrong(e, &c, L, 0, 0, 0) == 0);
  le_engine_destroy(e);
}

/* SEG-299: both tracks stop while the fold is still laying the overdub down, so
 * Record starts the next one at the loop's top, ahead of the fold. Undo gives
 * back the take alone, and until then the loop is what it is when Record comes
 * later. */
static void test_take_extra_record_ahead_of_the_fold(void) {
  printf("test_take_extra_record_ahead_of_the_fold\n");
  enum { L = 2 * TX_BASE };
  static float live[2][L];
  const tx_take c = {TX_BASE, TX_CAP, 3000, 0, L + 5900, 0, 0, 8};
  for (int later = 0; later < 2; ++later) {
    le_engine* e = tx_record(&c);
    int64_t at = c.played;
    CHECK(le_engine_record(e, 1) == LE_OK);
    for (int i = 0; i < (later ? 640 : 2 * TX_FADE); ++i) tx_feed(e, &at, 1);
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    CHECK(le_engine_stop_track(e, 1) == LE_OK);
    tx_feed(e, &at, 1);
    CHECK((e->tracks[1].fold.left > 0) == !later);
    CHECK(le_engine_record(e, 1) == LE_OK);
    at = 2 * L;
    for (int i = 0; i < 300; ++i) tx_feed(e, &at, 1);
    CHECK(le_engine_record(e, 1) == LE_OK);
    tx_feed(e, &at, 64);
    settle_layers(e);
    /* While the fold runs, both overdubs are one step. */
    CHECK(tx_track(e).undo_depth == 1 + later);
    CHECK(tx_wrong(e, &c, L, 0, 0, 0) == 0);
    CHECK(le_engine_export_track(e, 1, live[later], L) == L);
    le_engine_destroy(e);
  }
  CHECK(memcmp(live[0], live[1], sizeof(live[0])) == 0);
}

/* The control thread zeroes a cleared track's length before its CLEAR can
 * reach the callback: a block in between leaves the fold as it is. */
static void test_take_fold_waits_for_a_clear(void) {
  printf("test_take_fold_waits_for_a_clear\n");
  const tx_take c = {100000, 500000, 0, 0, 150000, 0, 0};
  le_engine* e = tx_record(&c);
  CHECK(le_engine_record(e, 1) == LE_OK);
  drain(e);
  CHECK(e->tracks[1].fold.left > 0);
  store_i32(&e->tracks[1].lanes[0].a_len, 0);
  drain(e);
  store_i32(&e->tracks[1].lanes[0].a_len, 100000);
  CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
  drain(e);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  drain(e);
  tx_check_history(e, &c, 100000);
  le_engine_destroy(e);
}

/* Undo while the take records, then Redo: all of it plays again. */
static void test_take_cancel_redo_keeps_all(void) {
  printf("test_take_cancel_redo_keeps_all\n");
  const struct { int32_t start, played, len; } takes[] = {
      {75000, 97500, 100000}, {0, 150000, 100000}, {62500, 77500, 50000}};
  for (int n = 0; n < 3; ++n) {
    const tx_take c = {100000, 500000, takes[n].start, 0, takes[n].played, 0, 0};
    const int32_t len = takes[n].len;
    le_engine* e = tx_record(&c);
    CHECK(le_engine_undo(e, 1) == LE_OK);
    drain(e);
    CHECK(tx_track(e).state == LE_TRACK_EMPTY);
    CHECK(le_engine_redo(e, 1) == LE_OK);
    drain(e);
    CHECK(tx_track(e).state == LE_TRACK_PLAYING);
    CHECK(tx_track(e).length_frames == len);
    CHECK(tx_track(e).undo_depth == 0);
    if (c.played > len) {
      CHECK(tx_wrong(e, &c, len, 0, 1, 1) == 0);
    } else {
      const float* got = cx_take(e, 1);
      int bad = 0;
      for (int32_t j = TX_FADE; j < c.played - TX_FADE; ++j) {
        bad += got[(c.start + j) % len] != tx_in(j);
      }
      CHECK(bad == 0);
    }
    le_engine_destroy(e);
  }
}

/* The primary recorded again from the middle of the loop, then cleared: its
 * end is past the loop's end too. */
static void test_primary_again_clear_undo_keeps_all(void) {
  printf("test_primary_again_clear_undo_keeps_all\n");
  le_engine* e = fold_make_engine(4000, 40000);
  fold_arm_at(e, 1000);
  tg_feed(e, 0.8f, 2500);
  CHECK(le_engine_record(e, 1) == LE_OK);
  tg_advance(e, 200);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  drain(e);
  qa_advance_to(e, 0.0f, 3000);
  CHECK(le_engine_record(e, 0) == LE_OK);
  int64_t at = 0;
  tx_feed(e, &at, 1);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_RECORDING);
  tx_feed(e, &at, 2999);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == 4000);
  const float* got = cx_take(e, 0);
  int bad = 0;
  for (int32_t j = TX_FADE; j < 3000 - TX_FADE; ++j) {
    bad += got[(3000 + j) % 4000] != tx_in(j);
  }
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* A reversed or transposed track records and keeps the overdub the same way:
 * the take's buffer runs forward whatever plays it. */
static void test_take_extra_reversed_and_transposed(void) {
  printf("test_take_extra_reversed_and_transposed\n");
  for (int v = 0; v < 2; ++v) {
    const tx_take c = {TX_BASE, TX_CAP, 0, 0, 6000, 0, 0};
    const int32_t len = TX_BASE;
    le_engine* e = tx_record(&c);
    CHECK(le_engine_record(e, 1) == LE_OK);
    drain(e);
    if (v == 0) {
      uint64_t request = 0;
      CHECK(le_engine_toggle_reverse(e, 1, &request) == LE_OK);
    } else {
      uint64_t request = 0;
      (void)le_engine_transpose_step(e, 1, 3, &request);
    }
    drain(e);
    tg_advance(e, 3000);
    settle_layers(e);
    CHECK(tx_track(e).undo_depth == 1);
    CHECK(tx_wrong(e, &c, len, 0, 0, 0) == 0);
    CHECK(tx_wrong(e, &c, len, 1, 1, 1) == 0);
    CHECK(le_engine_undo(e, 1) == LE_OK);
    drain(e);
    CHECK(tx_wrong(e, &c, len, 0, 0, 0) == 0);
    le_engine_destroy(e);
  }
}

/* The heard image of the take gets the same overdub and the same layer. */
static void test_take_extra_heard_image(void) {
  printf("test_take_extra_heard_image\n");
  const int force = le_test_heard_force;
  void (*const check)(le_engine*) = le_test_heard_check;
  for (int v = 0; v < 6; ++v) {
    const tx_take c = {40000, 200000, (v & 1) ? 30000 : 0, 0, 60000, 0,
                       v >= 4};
    le_test_heard_force = 1;
    le_test_heard_check = heard_lockstep_check;
    g_heard_checks = 0;
    g_heard_check_failed = 0;
    le_engine* e = tx_record(&c);
    if (v & 2) {
      CHECK(le_engine_clear_undoable(e, 1) == LE_OK);
      drain(e);
    } else {
      CHECK(le_engine_record(e, 1) == LE_OK);
      drain(e);
      if (c.rec_dub) CHECK(le_engine_record(e, 1) == LE_OK);
      tg_advance(e, 64);
      settle_layers(e);
    }
    CHECK(le_engine_undo(e, 1) == LE_OK);
    drain(e);
    CHECK(le_heard_has(e, 1, 0, load_i32(&e->tracks[1].lanes[0].a_live)));
    for (int k = 0; k < 16; ++k) heard_lockstep_check(e);
    CHECK(!g_heard_check_failed);
    le_engine_destroy(e);
  }
  le_test_heard_force = force;
  le_test_heard_check = check;
}

/* The device goes while the overdub is being laid down, and while a dub goes
 * on from it: the overdub stays, faded out where the unfinished dub, which
 * does not, went on from it. */
static void test_take_extra_reopen(void) {
  printf("test_take_extra_reopen\n");
  const int force = le_test_heard_force;
  for (int dub = 0; dub < 2; ++dub) {
    const tx_take c = {100000, 500000, 0, 0, 150000, 0, dub};
    le_test_heard_force = 1;
    le_engine* e = tx_record(&c);
    le_test_heard_force = force;
    CHECK(le_engine_record(e, 1) == LE_OK);
    int64_t at = c.played;
    if (dub) {
      tx_feed(e, &at, 500);
      CHECK(tx_track(e).state == LE_TRACK_OVERDUBBING);
    } else {
      drain(e);
      CHECK(e->tracks[1].fold.left > 0);
    }
    int32_t outcome = -99, mask = -99;
    CHECK(le_engine_reopen_configured(e, 1000, 1, 1, 500000, &outcome,
                                      &mask) == LE_OK);
    CHECK(mask == 0);
    CHECK(tx_track(e).state == LE_TRACK_STOPPED);
    CHECK(tx_track(e).undo_depth == 1);
    CHECK(tx_wrong(e, &c, 100000, 0, 0, 0) == 0);
    CHECK(tx_wrong(e, &c, 100000, 1, 1, 1) == 0);
    CHECK(le_heard_has(e, 1, 0, load_i32(&e->tracks[1].lanes[0].a_live)));
    g_heard_check_failed = 0;
    for (int k = 0; k < 16; ++k) heard_lockstep_check(e);
    CHECK(!g_heard_check_failed);
    le_engine_destroy(e);
  }
}

/* Arms a capture in [dir] with nothing pending. */
static void tx_arm(le_engine* e, const char* dir) {
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
}

/* A performance's stem plays the take, then the overdub from its first lap,
 * and follows its Undo and Redo, sample for sample what was played. From case
 * 12 the capture is armed while the take records, before its length runs out
 * or after. */
static void test_take_extra_render_matches_live(void) {
  printf("test_take_extra_render_matches_live\n");
  for (int c = 0; c < 36; ++c) {
    const int v = c % 12;
    const int32_t offset = (v & 1) ? 200 : 0;
    const int rec_dub = (v & 2) != 0;
    const int32_t played = v < 4   ? ODR_LEN * 7 / 5
                           : v < 8 ? ODR_LEN * 7 / 10
                                   : ODR_LEN * 3;
    const int32_t len = v < 4 ? ODR_LEN : v < 8 ? ODR_LEN / 2 : 2 * ODR_LEN;
    char name[32];
    snprintf(name, sizeof(name), "take-extra-%d", c);
    const char* dir = render_test_dir(name);
    le_engine* e = le_engine_create();
    /* A rate at which the shortest extra part here is over 40 ms. */
    CHECK(le_engine_configure(e, 12000, 1, 1, 48000) == LE_OK);
    CHECK(le_perf_set_follow_output(e, 0) == LE_OK);
    CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
    CHECK(le_engine_set_record_offset(e, offset) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
    drain(e);
    CHECK(le_engine_crown_primary(e, 0) == LE_OK);
    drain(e);
    if (c < 12) tx_arm(e, dir);
    odr_signal quiet = {0.0, 0.0f, 0.0};
    odr_signal sig = {3.3 / ODR_LEN, 0.30f, 0.2};
    CHECK(le_engine_record(e, 0) == LE_OK);
    odr_pump(e, &quiet, ODR_LEN);
    CHECK(le_engine_record(e, 0) == LE_OK);
    odr_pump(e, &quiet, 480);
    CHECK(le_engine_set_rec_dub(e, rec_dub) == LE_OK);
    CHECK(le_engine_record(e, 1) == LE_OK);
    odr_pump(e, &quiet, ODR_LEN - e->clock.position);
    const int32_t before = c < 12 ? 0 : c < 24 ? played / 3 : len + 300;
    odr_pump(e, &sig, before);
    if (c >= 12) tx_arm(e, dir);
    odr_pump(e, &sig, played - before);
    CHECK(tx_track(e).state == LE_TRACK_RECORDING);
    CHECK(le_engine_record(e, 1) == LE_OK);
    if (rec_dub) {
      odr_pump(e, &sig, 700);
      CHECK(le_engine_record(e, 1) == LE_OK);
    }
    odr_pump(e, &sig, 480);
    odr_pump(e, &quiet, 3 * ODR_LEN);
    CHECK(tx_track(e).undo_depth == 1);
    CHECK(tx_track(e).length_frames == len);
    CHECK(le_engine_undo(e, 1) == LE_OK);
    odr_pump(e, &quiet, 2 * ODR_LEN + 100);
    CHECK(le_engine_redo(e, 1) == LE_OK);
    odr_pump(e, &quiet, 2 * ODR_LEN + 100);
    le_snapshot snap;
    le_engine_get_snapshot(e, &snap);
    const int32_t frames = (int32_t)snap.perf_frames;
    float* buf = malloc(2 * ODR_LEN * sizeof(float));
    float* live = calloc((size_t)frames, sizeof(float));
    float* stem = calloc((size_t)frames, sizeof(float));
    CHECK(buf != NULL && live != NULL && stem != NULL);
    char path[700];
    for (int32_t ch = 0; ch < 2; ++ch) {
      const int32_t n = ch == 0 ? ODR_LEN : len;
      CHECK(le_engine_export_track_lane(e, ch, 0, buf, n) == n);
      snprintf(path, sizeof(path), "%s/track%d-lane0.wav", dir, ch);
      test_write_wav_mono(path, buf, n, 12000);
    }
    CHECK(le_perf_disarm(e) == LE_OK);
    char names[ODR_MAX_IMAGES][64];
    CHECK(odr_finalize_manifest(dir, 1, offset, snap.tracks[1].settled_take_id,
                                snap.tracks[0].settled_take_id, 0, names,
                                ODR_MAX_IMAGES) == 1);
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 20000);
    snprintf(path, sizeof(path), "%s/master-001.wav", dir);
    FILE* mf = perf_fopen_payload(path);
    CHECK(mf != NULL);
    if (mf != NULL) {
      CHECK(fread(live, sizeof(float), (size_t)frames, mf) == (size_t)frames);
      fclose(mf);
    }
    CHECK(test_read_stem(dir, 1, stem, frames) == frames);
    int bad = 0, first = -1;
    float peak = 0.0f;
    for (int32_t f = 0; f < frames; ++f) {
      if (fabsf(live[f]) > peak) peak = fabsf(live[f]);
      if (fabsf(live[f] - stem[f]) > 1e-5f && bad++ == 0) first = f;
    }
    if (bad) {
      printf("  FAIL: case %d: %d frames differ from %d on (%g, stem %g)\n", c,
             bad, first, live[first], stem[first]);
    }
    CHECK(bad == 0 && peak > 0.25f);
    free(buf);
    free(live);
    free(stem);
    le_engine_destroy(e);
  }
}

/* A capture armed just before a finish that rounds back to a grid line from
 * before it: the finish is logged at the capture's first frame, where the take
 * has already played on by the frames between. */
static void test_take_end_before_the_capture(void) {
  printf("test_take_end_before_the_capture\n");
  enum { L = 96000, BACK = 5000, ARMED = 1000 };
  const tx_take c = {L, 400000, 0, 0, L * 3 / 2, 0, 0, 0, 1};
  for (int v = 0; v < 2; ++v) {
    const char* dir = render_test_dir(v ? "take-end-before" : "take-end-after");
    le_engine* e = tx_record(&c);
    int64_t at = c.played;
    tx_feed(e, &at, BACK - ARMED);
    if (v == 0) tx_feed(e, &at, ARMED - BACK % 64);
    CHECK(perf_arm_dir_long(e, dir) == LE_OK);
    drain(e);
    tx_feed(e, &at, v ? ARMED : BACK % 64);
    CHECK(at == c.played + BACK);
    CHECK(le_engine_record(e, 1) == LE_OK);
    drain(e);
    tg_advance(e, 500);
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", dir);
    static unsigned char logbuf[1 << 18];
    const size_t n = log_entry_count(
        read_binary_file_for_test(path, logbuf, sizeof(logbuf)));
    int ends = 0;
    for (size_t i = 0; i < n; ++i) {
      le_perf_log_entry entry;
      decode_log_entry_at(logbuf, i, &entry);
      if (entry.cmd.code != LE_PLOG_RECORD_END) continue;
      ++ends;
      /* The take's position at the entry's frame. */
      CHECK(entry.frame == 0);
      CHECK(entry.cmd.take.start == 0);
      CHECK(entry.cmd.take.lead ==
            c.played + BACK - (v ? ARMED : BACK % 64));
    }
    CHECK(ends == 1);
    le_engine_destroy(e);
  }
}

static void run_take_extra_tests(void) {
  test_take_extra_is_an_overdub();
  test_take_extra_shortest();
  test_take_extra_only_when_rounded_down();
  test_take_extra_without_a_layer();
  test_take_extra_goes_on_as_a_dub();
  test_take_full_overdub_is_its_own_layer();
  test_half_loop_overdub_layer();
  test_take_clear_undo_keeps_all();
  test_take_extra_layer_keeps_the_tempo();
  test_take_extra_images_keep_their_keys();
  test_take_extra_quantized_round_back();
  test_take_extra_boundary_waits_for_the_fold();
  test_take_extra_record_ahead_of_the_fold();
  test_take_fold_waits_for_a_clear();
  test_take_cancel_redo_keeps_all();
  test_primary_again_clear_undo_keeps_all();
  test_take_extra_reversed_and_transposed();
  test_take_extra_heard_image();
  test_take_extra_reopen();
  test_take_extra_render_matches_live();
  test_take_end_before_the_capture();
}
