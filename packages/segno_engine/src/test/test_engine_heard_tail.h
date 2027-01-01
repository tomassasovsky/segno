/* #1713 part 3: the heard image's rendered tails. Included by
 * test_engine_core.c after test_engine_heard_perf.h (shares the heard
 * fixtures). */

/* Silence in 64-frame blocks with control's poll and a breath for the cache
 * worker between them, until track [t]'s tail is rendered, added and let go
 * of, or [max] frames pass. Returns the frames run. Those that pass while the
 * worker has the tail do not count: how long it renders depends on the machine
 * (it runs at low priority), not on the engine's clock. A worker that takes a
 * minute is stuck. */
static int32_t tail_settle(le_engine* e, int t, int32_t max) {
  int32_t ran = 0;
  int32_t rendering = 0;
  int seen = 0;
  while (ran < max) {
    heard_silence(e, 64, 64, NULL);
    le_engine_drain_events(e);
    if (e->heard_tail_ctl[t] != NULL) seen = 1;
    if (seen && e->heard_tail_ctl[t] == NULL) break;
    if (e->heard_tail_ctl[t] != NULL && e->heard_tail[t] == NULL) {
      if (++rendering > 60000) return max;
    } else {
      ran += 64;
    }
    test_sleep_ms(1);
  }
  return ran;
}

/* Copies lane 0's live image of track [t] (both sides) into [l] and [r]. */
static void tail_image(le_engine* e, int t, int32_t n, float* l, float* r) {
  float* pl;
  float* pr;
  CHECK(le_heard_planes(e, t, 0, load_i32(&e->tracks[t].lanes[0].a_live), &pl,
                        &pr));
  if (pl == NULL) return;
  memcpy(l, pl, (size_t)n * sizeof(float));
  memcpy(r, pr, (size_t)n * sizeof(float));
}

/* A take through the reverb closes into play: once its tail is rendered the
 * image holds the reverb's ring-out after the take's last written position
 * (the seam continuation's end), decaying, on both sides; the clean take is
 * untouched. */
static void test_heard_tail_after_a_take(void) {
  printf("test_heard_tail_after_a_take\n");
  enum { N = 48000, F = 480 };
  le_engine* e = heard_engine(48000 * 4);
  heard_monitor_reverb(e);
  le_record_image image = heard_image(40, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e); /* the input's ring, as the app's poll maps it */
  heard_feed(e, 0, N, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 2 * F, 64, NULL); /* the seam overlap closes the pass */
  static float clean[N];
  static float before_l[N];
  static float before_r[N];
  le_lane* ln = &e->tracks[0].lanes[0];
  memcpy(clean, ln->pool[load_i32(&ln->a_live)], sizeof(clean));
  tail_image(e, 0, N, before_l, before_r);
  const int32_t ran = tail_settle(e, 0, 4 * N);
  CHECK(ran < 4 * N);
  static float after_l[N];
  static float after_r[N];
  tail_image(e, 0, N, after_l, after_r);
  /* The tail starts after the last write and decays. */
  double early = 0.0;
  double late = 0.0;
  for (int32_t k = 0; k < 4800; ++k) {
    const int32_t q = (F + k) % N;
    early += fabs((double)after_l[q] - before_l[q]) +
             fabs((double)after_r[q] - before_r[q]);
    const int32_t q2 = (F + 24000 + k) % N;
    late += fabs((double)after_l[q2] - before_l[q2]) +
            fabs((double)after_r[q2] - before_r[q2]);
  }
  CHECK(early > 1e-2);
  CHECK(late < early);
  /* Nothing lands before the tail's start. */
  double ahead = 0.0;
  for (int32_t q = 0; q < F; ++q) {
    ahead += fabs((double)after_l[q] - before_l[q]);
  }
  CHECK(ahead == 0.0);
  CHECK(memcmp(clean, ln->pool[load_i32(&ln->a_live)], sizeof(clean)) == 0);
  le_engine_destroy(e);
}

/* A delay's repeats are seconds apart, with silence between them: the tail
 * is not cut at the first gap. A burst at the take's start repeats every
 * 500 ms; the take ends 100 ms into the second repeat, so 400 ms of silence
 * comes before the third, which must land in the image. */
static void test_heard_tail_keeps_a_delay_past_its_gap(void) {
  printf("test_heard_tail_keeps_a_delay_past_its_gap\n");
  enum { N = 48000 + 4800, F = 480, BURST = 4800 };
  le_engine* e = heard_engine(48000 * 4);
  CHECK(le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 0, 0.5f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 1, 0.5f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 0, 0, 2, 0.5f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_count(e, 0, 1) == LE_OK);
  drain(e);
  le_record_image image = heard_image(45, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e);
  float in[64];
  float o[128];
  for (int32_t done = 0; done < N; done += 64) {
    for (int32_t i = 0; i < 64; ++i) {
      in[i] = done + i < BURST ? heard_signal(done + i) : 0.0f;
    }
    le_engine_process(e, o, in, 64);
  }
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 2 * F, 64, NULL);
  static float before_l[N];
  static float before_r[N];
  tail_image(e, 0, N, before_l, before_r);
  CHECK(tail_settle(e, 0, 8 * N) < 8 * N);
  static float after_l[N];
  static float after_r[N];
  tail_image(e, 0, N, after_l, after_r);
  /* The third repeat: 400 ms of silence after the tail's start, 100 ms
   * long. */
  double third = 0.0;
  for (int32_t k = 19200; k < 24000; ++k) {
    const int32_t q = (F + k) % N;
    third += fabs((double)after_l[q] - before_l[q]) +
             fabs((double)after_r[q] - before_r[q]);
  }
  CHECK(third > 1e-2);
  le_engine_destroy(e);
}

/* A take that runs straight into overdub keeps capturing: no pass ends at
 * the take's length, so no tail is rendered there. */
static void test_heard_tail_not_while_capturing(void) {
  printf("test_heard_tail_not_while_capturing\n");
  enum { N = 4800 };
  le_engine* e = heard_engine(48000 * 4);
  heard_monitor_reverb(e);
  CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
  le_record_image image = heard_image(41, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e);
  heard_feed(e, 0, N, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK); /* rec -> dub */
  for (int k = 0; k < 40; ++k) {
    heard_feed(e, N + 64 * k, 64, 64, NULL);
    le_engine_drain_events(e);
  }
  CHECK(e->heard_tail_ctl[0] == NULL);
  CHECK(e->heard_pass[0].gen == 0);
  le_engine_destroy(e);
}

/* An overdub through the reverb punched out: its tail lands after the
 * punch-out, and Undo of the pass takes the tail with it. A new capture
 * before a tail is added drops what is not added. */
static void test_heard_tail_after_a_punch_out(void) {
  printf("test_heard_tail_after_a_punch_out\n");
  enum { N = 48000 };
  le_engine* e = heard_take_fixture(N, 42); /* monitor muted, playing */
  le_engine_drain_events(e);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK); /* overdub */
  heard_feed(e, 0, 9600, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK); /* punch out */
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 960, 64, NULL);
  const uint32_t gen = e->heard_pass[0].gen;
  CHECK(gen >= 1);
  static float before_l[N];
  static float before_r[N];
  tail_image(e, 0, N, before_l, before_r);
  /* A session saved now names the take and its overdub. */
  uint32_t saved[4] = {0};
  uint32_t held[4] = {0};
  le_engine_drain_events(e); /* files the overdub */
  CHECK(le_engine_export_image_keys(e, 0, saved, 4) == 2);
  const uint32_t untailed = atomic_load(&e->tracks[0].a_src_key);
  CHECK(tail_settle(e, 0, 4 * N) < 4 * N);
  static float after_l[N];
  static float after_r[N];
  tail_image(e, 0, N, after_l, after_r);
  /* The tail is content, so renders go stale, but the overdub it ends is the
   * one that was saved. */
  CHECK(atomic_load(&e->tracks[0].a_src_key) != untailed);
  CHECK(le_engine_export_image_keys(e, 0, held, 4) == 2);
  CHECK(held[0] == saved[0] && held[1] == saved[1]);
  double added = 0.0;
  for (int32_t q = 0; q < N; ++q) added += fabs((double)after_l[q] - before_l[q]);
  CHECK(added > 1e-2);
  /* Undo of the pass: the pre-pass image, without the tail. */
  settle_layers(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  len_settle(e);
  static float undone_l[N];
  static float undone_r[N];
  tail_image(e, 0, N, undone_l, undone_r);
  double back = 0.0;
  for (int32_t q = 0; q < N; ++q) back += fabs((double)undone_l[q] - after_l[q]);
  CHECK(back > 1e-2);
  /* So it is on the Redo side too. */
  CHECK(le_engine_export_image_keys(e, 0, held, 4) == 2);
  CHECK(held[0] == saved[0] && held[1] == saved[1]);
  le_engine_destroy(e);
}

/* SEG-299: a tail that is rendered while the pass's undo layer is still being
 * filled waits for it, so Undo gives back the image without a frame of the
 * tail. The callback runs one frame at a time here, so filling the layer takes
 * a few hundred of them, and the pass ends just before a chunk that the layer
 * gets late. */
static void test_heard_tail_waits_for_the_layer(void) {
  printf("test_heard_tail_waits_for_the_layer\n");
  enum { N = 144000, DUB = 4800, NEXT = 500 }; /* the chunk after the pass */
  static float before_l[N], before_r[N], after_l[N], after_r[N];
  le_engine* e = heard_take_fixture(N, 45);
  le_track* t = &e->tracks[0];
  le_engine_drain_events(e);
  tail_image(e, 0, N, before_l, before_r);
  heard_silence(e, NEXT * LE_DUB_CHUNK - 40 - 480 - DUB - e->clock.position, 64,
                NULL);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_feed(e, 0, DUB, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK); /* punch out */
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  const uint32_t gen = e->heard_pass[0].gen;
  for (int k = 0; k < 960 && e->heard_pass[0].gen == gen; ++k) {
    heard_silence(e, 1, 1, NULL);
  }
  /* The worker renders the tail while the callback stands still. */
  for (int k = 0; k < 60000 && e->heard_tail[0] == NULL; ++k) {
    le_engine_drain_events(e);
    test_sleep_ms(1);
  }
  CHECK(e->heard_tail[0] != NULL);
  CHECK(layer_filling(t));
  heard_silence(e, 100, 1, NULL); /* the tail is due in that chunk */
  CHECK(layer_filling(t) && !le_dub_map_has(t->dub_retire_map, NEXT));
  for (int k = 0; k < N && load_i32(&t->a_layer_in_flight); ++k) {
    heard_silence(e, 1, 1, NULL);
  }
  CHECK(tail_settle(e, 0, 4 * N) < 4 * N);
  tail_image(e, 0, N, after_l, after_r);
  double added = 0.0;
  for (int32_t q = NEXT * LE_DUB_CHUNK; q < N; ++q) {
    added += fabs((double)after_l[q] - before_l[q]);
  }
  CHECK(added > 1e-2); /* it came all the same */
  CHECK(le_engine_undo(e, 0) == LE_OK);
  drain(e);
  tail_image(e, 0, N, after_l, after_r);
  CHECK(memcmp(before_l, after_l, sizeof(before_l)) == 0);
  CHECK(memcmp(before_r, after_r, sizeof(before_r)) == 0);
  le_engine_destroy(e);
}

/* A loop shorter than its tail: the tail wraps, adding onto the image lap
 * after lap until it is spent, and the clean take is untouched. */
static void test_heard_tail_wraps_a_short_loop(void) {
  printf("test_heard_tail_wraps_a_short_loop\n");
  enum { N = 4800 };
  le_engine* e = heard_engine(48000 * 4);
  heard_monitor_reverb(e);
  le_record_image image = heard_image(43, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e);
  heard_feed(e, 0, N, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 960, 64, NULL);
  static float clean[N];
  static float before_l[N];
  static float before_r[N];
  le_lane* ln = &e->tracks[0].lanes[0];
  memcpy(clean, ln->pool[load_i32(&ln->a_live)], sizeof(clean));
  tail_image(e, 0, N, before_l, before_r);
  CHECK(tail_settle(e, 0, 40 * N) < 40 * N);
  static float after_l[N];
  static float after_r[N];
  tail_image(e, 0, N, after_l, after_r);
  int32_t changed = 0;
  for (int32_t q = 0; q < N; ++q) changed += after_l[q] != before_l[q];
  CHECK(changed > N / 2); /* a reverb tail longer than the loop covers it */
  CHECK(memcmp(clean, ln->pool[load_i32(&ln->a_live)], sizeof(clean)) == 0);
  le_engine_destroy(e);
}

/* Stop before the tail lands: what is not added yet is dropped (a Stop cuts
 * printed effects), and the image keeps what it had. */
static void test_heard_tail_stop_drops_it(void) {
  printf("test_heard_tail_stop_drops_it\n");
  enum { N = 48000 };
  le_engine* e = heard_take_fixture(N, 44);
  le_engine_drain_events(e);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_feed(e, 0, 9600, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK); /* punch out */
  heard_silence(e, 960, 64, NULL);       /* the pass ends */
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  heard_silence(e, 64, 64, NULL);
  static float before_l[N];
  static float before_r[N];
  tail_image(e, 0, N, before_l, before_r);
  tail_settle(e, 0, 4 * N);
  static float after_l[N];
  static float after_r[N];
  tail_image(e, 0, N, after_l, after_r);
  CHECK(memcmp(before_l, after_l, sizeof(before_l)) == 0);
  CHECK(memcmp(before_r, after_r, sizeof(before_r)) == 0);
  le_engine_destroy(e);
}

/* A Clear drops the tail too, one still rendering with it (SEG-288): the next
 * loop there can have the same slot and length, as the one an Undo of the Clear
 * brings back does, or a session that is opened. */
static void test_heard_tail_clear_drops_it(void) {
  printf("test_heard_tail_clear_drops_it\n");
  enum { N = 48000 };
  static float before_l[N], before_r[N], after_l[N], after_r[N];
  le_engine* e = heard_take_fixture(N, 46);
  le_engine_drain_events(e);
  CHECK(le_engine_set_monitor_input_mute(e, 0, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  heard_feed(e, 0, 9600, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK); /* punch out */
  CHECK(le_engine_set_monitor_input_mute(e, 0, 1) == LE_OK);
  heard_silence(e, 960, 64, NULL); /* the pass ends */
  settle_layers(e);
  const int32_t slot = load_i32(&e->tracks[0].lanes[0].a_live);
  CHECK(e->heard_tail_ctl[0] != NULL && e->heard_tail[0] == NULL);
  tail_image(e, 0, N, before_l, before_r);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  heard_silence(e, 4800, 64, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_EMPTY);
  le_engine_drain_events(e);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  heard_silence(e, 4800, 64, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[0].lanes[0].a_live) == slot);
  tail_settle(e, 0, 4 * N);
  CHECK(e->heard_tail_ctl[0] == NULL);
  tail_image(e, 0, N, after_l, after_r);
  CHECK(memcmp(before_l, after_l, sizeof(before_l)) == 0);
  CHECK(memcmp(before_r, after_r, sizeof(before_r)) == 0);
  le_engine_destroy(e);
}

/* SEG-109 P1: a take of instrument source 32 through a delay, its bus
 * holding [fl] and [fr] (test_engine_instruments.h's stereo feed); the tail
 * the worker added into the image, per side, into [dl] and [dr] (N each).
 * Returns the tail's energy. */
static double tail_instrument_take(ins_sig_fn fl, ins_sig_fn fr, int32_t n,
                                   float* dl, float* dr) {
  enum { F = 480 };
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_instrument(e, 0, syn_patch("pad"), NULL) == LE_OK);
  CHECK(le_engine_set_lane_input(e, 0, 0, 32) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 32, 1) == LE_OK);
  CHECK(le_engine_set_monitor_input_output(e, 32, 0x3) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx(e, 32, 0, LE_FX_DELAY) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 32, 0, 0, 0.5f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 32, 0, 1, 0.5f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_param(e, 32, 0, 2, 0.5f) == LE_OK);
  CHECK(le_engine_set_monitor_input_fx_count(e, 32, 1) == LE_OK);
  drain(e);
  le_record_image image = heard_image(50, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e); /* the source's rings, as the app's poll maps them */
  CHECK(e->heard_ring[32].buf_r != NULL);
  ins_stereo_feed(e, 0, fl, fr, 0, n, 64, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  /* From here the bus is silent: nothing renders, so clear what the feed
   * left in it. */
  memset(e->inst_bus, 0,
         sizeof(float) * LE_INST_BUS_CHANNELS * (size_t)LE_INST_BUS_FRAMES);
  CHECK(le_engine_set_monitor_input_mute(e, 32, 1) == LE_OK);
  heard_silence(e, 2 * F, 64, NULL); /* the seam overlap closes the pass */
  float* before_l = (float*)calloc((size_t)n, sizeof(float));
  float* before_r = (float*)calloc((size_t)n, sizeof(float));
  tail_image(e, 0, n, before_l, before_r);
  CHECK(tail_settle(e, 0, 8 * n) < 8 * n);
  tail_image(e, 0, n, dl, dr);
  double energy = 0.0;
  for (int32_t q = 0; q < n; ++q) {
    dl[q] -= before_l[q];
    dr[q] -= before_r[q];
    energy += fabs((double)dl[q]) + fabs((double)dr[q]);
  }
  free(before_l);
  free(before_r);
  le_engine_destroy(e);
  return energy;
}

/* An instrument's tail is rendered from both of its channels: the same left
 * channel with a different right one gives a different tail. */
static void test_heard_tail_keeps_an_instruments_right_channel(void) {
  printf("test_heard_tail_keeps_an_instruments_right_channel\n");
  enum { N = 48000 };
  static float al[N], ar[N], bl[N], br[N];
  CHECK(tail_instrument_take(ins_sig_l, ins_sig_r, N, al, ar) > 1e-2);
  CHECK(tail_instrument_take(ins_sig_l, ins_sig_l, N, bl, br) > 1e-2);
  double apart = 0.0;
  for (int32_t q = 0; q < N; ++q) apart += fabs((double)ar[q] - br[q]);
  CHECK(apart > 1e-3);
}

/* An input that is excluded records silence, so the tail of a take does not
 * hear it either: what the effects are fed from then on is silence. */
static void test_heard_tail_of_an_excluded_input(void) {
  printf("test_heard_tail_of_an_excluded_input\n");
  enum { HALF = 4800 };
  le_engine* e = heard_engine(48000);
  heard_monitor_reverb(e);
  le_record_image image = heard_image(41, 1);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  le_engine_drain_events(e);
  heard_feed(e, 0, HALF, 64, NULL);
  le_engine_set_excluded_input_mask_for_test(e, 1u);
  heard_feed(e, 0, HALF, 64, NULL);
  const le_heard_ring* r = &e->heard_ring[0];
  const float* fed = atomic_load(&r->buf);
  CHECK(fed != NULL && r->cap >= 2 * HALF);
  const uint32_t end = atomic_load(&r->a_end);
  double before = 0.0, after = 0.0;
  for (uint32_t i = 1; fed != NULL && i <= HALF; ++i) {
    after += fabs((double)fed[(end - i) & ((uint32_t)r->cap - 1u)]);
    before += fabs((double)fed[(end - HALF - i) & ((uint32_t)r->cap - 1u)]);
  }
  CHECK(before > 1.0 && after == 0.0);
  le_engine_destroy(e);
}

static void run_heard_tail_tests(void) {
  test_heard_tail_of_an_excluded_input();
  test_heard_tail_keeps_an_instruments_right_channel();
  test_heard_tail_after_a_take();
  test_heard_tail_keeps_a_delay_past_its_gap();
  test_heard_tail_not_while_capturing();
  test_heard_tail_after_a_punch_out();
  test_heard_tail_waits_for_the_layer();
  test_heard_tail_wraps_a_short_loop();
  test_heard_tail_stop_drops_it();
  test_heard_tail_clear_drops_it();
}
