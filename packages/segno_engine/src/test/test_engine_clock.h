/* test_engine_clock.h - MIDI clock receive in the engine (#1228 Part 2): the
 * source command and its receipt, the follower fed from the shared sink, tempo
 * ownership, loss, and the send gate. Included by test_engine_core.c after
 * test_engine_midi_in.h, whose fake capture it reuses.
 *
 * Time is a fake clock (le_engine_set_now_fn_for_test): each pulse is pushed
 * with the fake time as its timestamp, then a block runs at that time. */

static uint64_t ec_now_ns;
static uint64_t ec_now(void* ctx) {
  (void)ctx;
  return ec_now_ns;
}

static le_engine* ec_engine(mi_fake_capture* c, int32_t port) {
  le_engine* e = make_configured_engine();
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  ec_now_ns = 10000000000ull;
  memset(c, 0, sizeof(*c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(c), port) == LE_OK);
  return e;
}

/* `n` pulses of a quarter-note clock at `quarter_bpm`, one block after each. */
static void ec_pulses(le_engine* e, mi_fake_capture* c, double quarter_bpm,
                      int n) {
  const double p = 60e9 / (quarter_bpm * 24.0);
  const uint64_t t0 = ec_now_ns;
  for (int i = 1; i <= n; ++i) {
    ec_now_ns = t0 + (uint64_t)llround(i * p);
    CHECK(le_midi_sink_push(&c->sink, 0xF8, 0, 0, ec_now_ns) == 1);
    mi_block(e);
  }
}

/* Silence: the fake clock moves `ms` on, one block per millisecond. */
static void ec_silence(le_engine* e, int ms) {
  for (int i = 0; i < ms; ++i) {
    ec_now_ns += 1000000ull;
    mi_block(e);
  }
}

static void test_clock_sync_follows_external_tempo(void) {
  printf("test_clock_sync_follows_external_tempo\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 3);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_INTERNAL);
  CHECK(s.clock_source_port == -1 && s.clock_receipt == 0u);

  CHECK(le_engine_set_clock_sync(e, 8, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_sync(e, 3, 2, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_sync(e, 3, 0, 2) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_sync(NULL, 3, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  mi_block(e);
  CHECK(le_engine_set_clock_sync(e, 3, 1, LE_CLOCK_LOSS_STOP_LOOPS) == LE_OK);
  /* The tempo setters refuse at once, before the callback applied it. */
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_ERR_EXTERNAL_CLOCK);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_WAITING);
  CHECK(s.clock_source_port == 3 && s.clock_follow_transport == 1);
  CHECK(s.clock_loss_policy == LE_CLOCK_LOSS_STOP_LOOPS);
  CHECK(s.clock_receipt == 1u && s.clock_result == LE_OK);
  CHECK(s.clock_bpm == 0.0f);

  /* A beat of intervals (25 pulses) to Synced. */
  ec_pulses(e, &c, 120.0, 24);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
  ec_pulses(e, &c, 120.0, 1);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(s.clock_bpm == 120.0f && s.clock_pulses == 25u);
  /* The seed is not written: the session tempo changes a beat later (PR
   * #1259 review M1). */
  CHECK(fabsf(s.tempo_bpm - 90.0f) < 0.01f);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_MANUAL);
  ec_pulses(e, &c, 120.0, 23);
  CHECK(fabsf(mi_snapshot(e).tempo_bpm - 90.0f) < 0.01f);
  ec_pulses(e, &c, 120.0, 1);
  s = mi_snapshot(e);
  CHECK(fabsf(s.tempo_bpm - 120.0f) < 0.01f);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_EXTERNAL);

  /* Local tempo and Tap are refused; a raw post is ignored by the callback. */
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_ERR_EXTERNAL_CLOCK);
  CHECK(le_engine_tap_tempo(e) == LE_ERR_EXTERNAL_CLOCK);
  CHECK(le_engine_restore_tempo(e, 90.0f, LE_TEMPO_SOURCE_MANUAL) ==
        LE_ERR_EXTERNAL_CLOCK);
  CHECK(le_engine_clear_tempo(e) == LE_ERR_EXTERNAL_CLOCK);
  CHECK(le_push(e, LE_CMD_SET_TEMPO, 0, 90.0f) == LE_OK);
  CHECK(le_push(e, LE_CMD_RESTORE_TEMPO, LE_TEMPO_SOURCE_MANUAL, 90.0f) ==
        LE_OK);
  CHECK(le_push(e, LE_CMD_CLEAR_TEMPO, 0, 0.0f) == LE_OK);
  mi_block(e);
  CHECK(fabsf(mi_snapshot(e).tempo_bpm - 120.0f) < 0.01f);
  /* Two raw taps half a second apart (the fake MIDI clock stands still, so
   * the follower stays Synced) would tap 120 -> 60 without the guard. */
  CHECK(le_push(e, LE_CMD_TAP_TEMPO, 0, 0.0f) == LE_OK);
  mi_block(e);
  tg_advance(e, (int)(e->sample_rate / 2) - 32);
  CHECK(le_push(e, LE_CMD_TAP_TEMPO, 0, 0.0f) == LE_OK);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(fabsf(s.tempo_bpm - 120.0f) < 0.01f);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_EXTERNAL);
  CHECK(s.clock_state == LE_CLOCK_STATE_SYNCED);

  /* The master speeds up; the session tempo follows within a few beats. */
  ec_pulses(e, &c, 126.0, 24 * 6);
  s = mi_snapshot(e);
  CHECK(fabsf(s.tempo_bpm - 126.0f) < 0.05f);
  CHECK(s.clock_bpm == 126.0f);

  /* Use internal tempo: the last tempo stays, as MANUAL, and is editable. */
  CHECK(le_engine_set_clock_sync(e, -1, 1, LE_CLOCK_LOSS_STOP_LOOPS) == LE_OK);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_INTERNAL && s.clock_receipt == 2u);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_MANUAL);
  CHECK(fabsf(s.tempo_bpm - 126.0f) < 0.05f);
  CHECK(s.clock_bpm == 0.0f && s.clock_pulses == 0u);
  CHECK(le_engine_set_tempo(e, 90.0f) == LE_OK);
  mi_block(e);
  CHECK(fabsf(mi_snapshot(e).tempo_bpm - 90.0f) < 0.01f);
  le_engine_destroy(e);
}

/* With Internal selected, a clock on an attached port changes nothing. */
static void test_clock_sync_internal_ignores_clock(void) {
  printf("test_clock_sync_internal_ignores_clock\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 2);
  CHECK(le_engine_set_tempo(e, 84.0f) == LE_OK);
  mi_block(e);
  ec_pulses(e, &c, 100.0, 48);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_INTERNAL);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_MANUAL);
  CHECK(fabsf(s.tempo_bpm - 84.0f) < 0.01f);
  CHECK(s.midi_in_events == 48u); /* drained all the same */
  le_engine_destroy(e);
}

/* Silence while Synced is Lost after 250 ms at 120 BPM, keeping the last
 * tempo; silence after a Stop is Waiting; a device going away is Lost at
 * once. */
static void test_clock_sync_loss_and_stop(void) {
  printf("test_clock_sync_loss_and_stop\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 0);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  mi_block(e);
  ec_pulses(e, &c, 120.0, 49); /* Synced at 25, the tempo written at 49 */
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  ec_silence(e, 249);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  ec_silence(e, 1);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_LOST && s.clock_losses == 1u);
  CHECK(s.clock_bpm == 120.0f);
  CHECK(fabsf(s.tempo_bpm - 120.0f) < 0.01f);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_EXTERNAL);

  ec_pulses(e, &c, 120.0, 25);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(le_midi_sink_push(&c.sink, 0xFC, 0, 0, ec_now_ns) == 1);
  ec_silence(e, 300);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_WAITING && s.clock_losses == 1u);

  CHECK(le_midi_sink_push(&c.sink, 0xFA, 0, 0, ec_now_ns) == 1);
  ec_pulses(e, &c, 120.0, 25);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(le_midi_sink_mark_lost(&c.sink) == 1);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_LOST && s.clock_losses == 2u);
  le_engine_destroy(e);
}

/* MIDI clock counts quarter notes; Segno's tempo counts the signature's
 * denominator: a 120 quarter-note clock in 6/8 is 240. */
static void test_clock_sync_denominator_unit(void) {
  printf("test_clock_sync_denominator_unit\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 1);
  CHECK(le_engine_set_time_signature(e, 6, 8) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 1, 0, 0) == LE_OK);
  mi_block(e);
  ec_pulses(e, &c, 120.0, 49);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(fabsf(s.tempo_bpm - 240.0f) < 0.02f && s.clock_bpm == 240.0f);
  /* A 160 quarter-note clock in 6/8 (320) is out of range. */
  ec_silence(e, 300);
  ec_pulses(e, &c, 160.0, 40);
  s = mi_snapshot(e);
  CHECK(s.clock_state != LE_CLOCK_STATE_SYNCED && s.clock_out_of_range == 1);
  le_engine_destroy(e);
}

/* The source cannot change under a take; the callback rechecks a command
 * that got past the control thread. */
static void test_clock_sync_locked_while_recording(void) {
  printf("test_clock_sync_locked_while_recording\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 4);
  le_engine_record(e, 0);
  mi_block(e);
  CHECK(mi_snapshot(e).tracks[0].state == LE_TRACK_RECORDING);
  CHECK(le_engine_set_clock_sync(e, 4, 0, 0) == LE_ERR_SYNC_LOCKED);
  /* The same source with another loss policy is not a source change. */
  CHECK(le_engine_set_clock_sync(e, -1, 0, LE_CLOCK_LOSS_STOP_LOOPS) == LE_OK);
  mi_block(e);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_receipt == 1u && s.clock_result == LE_OK);
  CHECK(s.clock_loss_policy == LE_CLOCK_LOSS_STOP_LOOPS);
  /* A raw command past the control check is refused by the callback. */
  le_command raw = {.code = LE_CMD_SET_CLOCK_SYNC};
  raw.clock_sync.port = 4;
  raw.clock_sync.sequence = 7u;
  CHECK(le_push_cmd(e, raw) == LE_OK);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_receipt == 7u && s.clock_result == LE_ERR_SYNC_LOCKED);
  CHECK(s.clock_state == LE_CLOCK_STATE_INTERNAL && s.clock_source_port == -1);
  le_engine_destroy(e);

  /* A quantized arm (armed on the control side) or a start the callback has
   * queued (a_pending) is a take about to begin: also locked (review L3). */
  e = ec_engine(&c, 4);
  e->armed[1] = 1;
  CHECK(le_engine_set_clock_sync(e, 4, 0, 0) == LE_ERR_SYNC_LOCKED);
  e->armed[1] = 0;
  store_i32(&e->tracks[2].a_pending, 1);
  CHECK(le_engine_set_clock_sync(e, 4, 0, 0) == LE_ERR_SYNC_LOCKED);
  store_i32(&e->tracks[2].a_pending, 0);
  CHECK(le_engine_set_clock_sync(e, 4, 0, 0) == LE_OK);
  le_engine_destroy(e);
}

/* A rig with content locks the tempo against the player, not against the
 * master (Part 3b): the song follows, and a take whose track does not follow
 * the tempo keeps its length and speed. */
static void test_clock_sync_retimes_content(void) {
  printf("test_clock_sync_retimes_content\n");
  le_engine* e = tg_make_engine_cap(1000, 100000);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  ec_now_ns = 10000000000ull;
  CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
  tg_advance(e, 1);
  tg_record_defining_loop(e, 4000);
  tg_advance(e, 64);
  CHECK(mi_snapshot(e).tracks[0].state == LE_TRACK_PLAYING);
  mi_fake_capture c;
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 2) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 2, 0, 0) == LE_OK);
  mi_block(e);
  ec_pulses(e, &c, 126.0, 24 * 6);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_SYNCED && s.clock_bpm == 126.0f);
  CHECK(fabsf(s.tempo_bpm - 126.0f) < 0.05f);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_EXTERNAL);
  CHECK(s.clock_detaches == 1u && s.clock_tempo_held == 0);
  CHECK(s.tracks[0].length_frames == 4000);
  CHECK(s.tracks[0].head_rate_milli == 1000);
  le_engine_destroy(e);
}

/* Messages lost to a full ring are counted as pulses, not skipped. The end
 * of the source port's binding while Synced is a loss: counted, LOST, the
 * tempo and readout kept; a Lost source stays Lost (PR #1259 review M2). */
static void test_clock_sync_rebind_and_gap(void) {
  printf("test_clock_sync_rebind_and_gap\n");
  mi_fake_capture c, other;
  le_engine* e = ec_engine(&c, 5);
  CHECK(le_engine_set_clock_sync(e, 5, 0, 0) == LE_OK);
  mi_block(e);
  ec_pulses(e, &c, 120.0, 49);
  CHECK(mi_snapshot(e).clock_pulses == 49u);
  /* A burst of 254 controller messages fills the ring; one pulse still fits
   * and the next three are lost (a gap). */
  const double p = 60e9 / (120.0 * 24.0);
  const uint64_t t0 = ec_now_ns;
  for (int i = 0; i < 254; ++i) le_midi_sink_push(&c.sink, 0xB0, 7, 100, t0);
  CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, t0 + (uint64_t)llround(p)) == 1);
  for (int i = 2; i <= 4; ++i) {
    CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, t0 + (uint64_t)llround(i * p)) == 0);
  }
  ec_now_ns = t0 + (uint64_t)llround(4 * p);
  mi_block(e);
  /* The next pulse arrives 6 ms late: alone, 4.3 periods would not read as
   * missed pulses; the gap mark says pulses were lost, so it counts 4. */
  ec_now_ns = t0 + (uint64_t)llround(5.3 * p);
  CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
  mi_block(e);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.midi_in_overflows == 1u);
  CHECK(s.clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(s.clock_pulses == 49u + 5u);

  memset(&other, 0, sizeof(other));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&other), 5) == LE_OK);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_LOST && s.clock_losses == 1u);
  CHECK(s.clock_bpm == 120.0f && s.clock_pulses == 54u);
  CHECK(fabsf(s.tempo_bpm - 120.0f) < 0.01f);

  /* The device leaves, then its capture is closed (unbound with the lost
   * mark) before the next block: one loss, and the state stays LOST. */
  for (int i = 1; i <= 49; ++i) {
    ec_now_ns += (uint64_t)llround(p);
    le_midi_sink_push(&other.sink, 0xF8, 0, 0, ec_now_ns);
    mi_block(e);
  }
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(le_midi_sink_mark_lost(&other.sink) == 1);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_LOST && s.clock_losses == 2u);
  le_midi_sink_unbind(&other.sink, 1);
  mi_block(e);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_LOST && s.clock_losses == 2u);
  CHECK(s.clock_bpm == 120.0f);
  le_engine_destroy(e);
}

/* Send is closed while an external source owns the clock: received clock is
 * relayed (#1228 Part 6), never regenerated from Segno's transport. */
/* Pulses queued while nothing drained the ring (the device was stopped) are
 * older than the loss deadline and are not fed to the follower. */
static void test_clock_sync_drops_backlog(void) {
  printf("test_clock_sync_drops_backlog\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 6);
  CHECK(le_engine_set_clock_sync(e, 6, 0, 0) == LE_OK);
  mi_block(e);
  const double p = 60e9 / (120.0 * 24.0);
  const uint64_t t0 = ec_now_ns;
  for (int i = 1; i <= 20; ++i) {
    le_midi_sink_push(&c.sink, 0xF8, 0, 0, t0 + (uint64_t)llround(i * p));
  }
  ec_now_ns = t0 + 2000000000ull; /* the first block runs 2 s later */
  mi_block(e);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_WAITING && s.clock_pulses == 0u);
  CHECK(s.midi_in_events >= 20u);

  /* An old Stop in the backlog does not set the transport state now: a
   * later silence is a loss, not Waiting (review L4). */
  le_midi_sink_push(&c.sink, 0xFC, 0, 0, ec_now_ns - 1000000000ull);
  mi_block(e);
  ec_pulses(e, &c, 120.0, 30);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  ec_silence(e, 300);
  s = mi_snapshot(e);
  CHECK(s.clock_state == LE_CLOCK_STATE_LOST && s.clock_losses == 1u);
  le_engine_destroy(e);
}

/* No tempo write while the period is being re-fitted after a step (the
 * follower's tempo-ready check, not just Synced): on a block-edge source
 * the re-fit runs past a beat, and its slope a beat in can be 1.1 BPM off
 * (this start phase, measured). Every session tempo written after a
 * 100 -> 120 step is the old 100 or within 0.3 BPM of 120. */
static void test_clock_sync_no_tempo_write_during_refit(void) {
  printf("test_clock_sync_no_tempo_write_during_refit\n");
  mi_fake_capture c;
  le_engine* e = ec_engine(&c, 7);
  CHECK(le_engine_set_clock_sync(e, 7, 0, 0) == LE_OK);
  mi_block(e);
  const double blk = 512.0 / 44100.0;
  const uint64_t t0 = ec_now_ns;
  double tt = 43 * 0.00037;
  int written_wrong = 0;
  int steps_seen = 0;
  for (int k = 1; k <= 24 * 40; ++k) {
    tt += 60.0 / ((k <= 24 * 20 ? 100.0 : 120.0) * 24.0);
    ec_now_ns = t0 + (uint64_t)llround(ceil(tt / blk) * blk * 1e9);
    CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
    mi_block(e);
    const le_snapshot s = mi_snapshot(e);
    if (k > 24 * 20) {
      if (fabsf(s.tempo_bpm - 100.0f) > 0.1f &&
          fabsf(s.tempo_bpm - 120.0f) > 0.3f) {
        written_wrong++;
      }
      if (fabsf(s.tempo_bpm - 120.0f) <= 0.3f) steps_seen++;
    }
  }
  CHECK(written_wrong == 0);
  CHECK(steps_seen > 0); /* the new tempo was written */
  le_engine_destroy(e);
}

static void test_clock_send_closed_under_external_source(void) {
  printf("test_clock_send_closed_under_external_source\n");
  le_engine* e = tg_make_engine_cap(1000, 100000);
  CHECK(le_engine_set_clock_send(e, 1) == LE_OK);
  le_engine_set_tempo(e, 120.0f);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  tg_advance(e, 1);
  tg_record_defining_loop(e, 4000);
  tg_advance(e, 4000);
  uint8_t bytes[256];
  CHECK(clock_drain(e, bytes, 256) == 0);
  le_engine_destroy(e);
}

/* ---- Phase lock (#1228 Part 3a) ----
 *
 * The fake clock is the audio clock: each block starts at its frame's time.
 * The master's pulses come `ppm` faster than its nominal tempo against it,
 * each pushed with its own time before the block it falls in. */
typedef struct cl_master {
  uint64_t base_ns; /* the time of engine frame 0 */
  double t0;        /* the master's pulse 0, ns */
  double period;    /* its pulse period, ns */
  uint64_t next;    /* the next pulse to push */
  double grid_ns;   /* 0, or pulses are stamped on this grid (audio blocks) */
} cl_master;

static cl_master cl_master_at(le_engine* e, double quarter_bpm, double ppm,
                              double offset_ns) {
  cl_master m;
  m.base_ns = 10000000000ull -
              (uint64_t)llround((double)e->frame_clock * 1e9 / e->sample_rate);
  m.t0 = 10000000000.0 + offset_ns;
  m.period = 60e9 / (quarter_bpm * 24.0) / (1.0 + ppm * 1e-6);
  m.next = 0;
  m.grid_ns = 0.0;
  return m;
}

static double cl_time(const le_engine* e, const cl_master* m) {
  return (double)m->base_ns + (double)e->frame_clock * 1e9 / e->sample_rate;
}

/* The master's own pulse phase at the current block start. */
static double cl_phase(const le_engine* e, const cl_master* m) {
  return (cl_time(e, m) - m->t0) / m->period;
}

/* Runs `frames` frames in blocks of `block`, the output into `out` when it
 * is not NULL. */
static void cl_run(le_engine* e, mi_fake_capture* c, cl_master* m, int frames,
                   int block, float* out) {
  static float scratch[1024], in[1024];
  for (int at = 0; at < frames;) {
    int n = frames - at;
    if (n > block) n = block;
    const double now = cl_time(e, m);
    ec_now_ns = (uint64_t)llround(now);
    for (;;) {
      double t = m->t0 + (double)m->next * m->period;
      if (m->grid_ns > 0.0) t = ceil(t / m->grid_ns) * m->grid_ns;
      if (t > now) break;
      CHECK(le_midi_sink_push(&c->sink, 0xF8, 0, 0, (uint64_t)llround(t)) ==
            1);
      m->next++;
    }
    le_engine_process(e, out != NULL ? out + at : scratch, in, (uint32_t)n);
    at += n;
  }
}

/* A playing loop of `len` frames (a ramp) at `bpm` in 4/4, `beats` long,
 * and an external source on port 0 that the follower has locked to. */
static le_engine* cl_rig(mi_fake_capture* c, int len, float bpm, int beats) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  static float pcm[400000];
  for (int i = 0; i < len; ++i) pcm[i] = (float)(i % 1000) / 1000.0f;
  CHECK(le_engine_restore_tempo(e, bpm, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  CHECK(le_engine_import_track(e, 0, pcm, len) == LE_OK);
  CHECK(le_engine_commit_session(e, len, beats) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  drain(e);
  memset(c, 0, sizeof(*c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(c), 0) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  drain(e);
  return e;
}

/* The loop's offset from the master in frames at the session tempo, against
 * the shared clock's song frames: drift moves it, slips move it back. */
static double cl_offset(le_engine* e, const cl_master* m, double fpp) {
  const double song = (double)e->loop_iteration * (double)e->clock.length +
                      (double)e->clock.position;
  return cl_phase(e, m) * fpp - song;
}

/* Multi, 4 bars at 120 BPM (384000 frames, 8 s), a master 50 ppm fast (19.2
 * frames a lap): after the first lap every loop top slips 19 or 20 frames,
 * the offset the loop had to the master when it locked (a loop that never
 * met the bar line, 36000 frames off it) never moves by more than a lap's
 * drift and is back within 2 frames after each slip, and over 600 s the
 * slips total 1440 +- 75 frames. The take keeps its length. */
static void test_clock_lock_slips_drift(void) {
  printf("test_clock_lock_slips_drift\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 384000, 120.0f, 16);
  cl_master m = cl_master_at(e, 120.0, 50.0, 36000.0 / 48000.0 * 1e9);
  const double fpp = 48000.0 * 60.0 / (120.0 * 24.0); /* 1000 */
  cl_run(e, &c, &m, 96000, 512, NULL);
  CHECK(e->clock_follow.state == LE_CLOCK_FOLLOW_SYNCED && e->lock_on);
  CHECK(e->clock_slips == 0u);
  uint32_t slips = 0;
  int64_t total = 0;
  double ref = 0.0, worst = 0.0;
  int bad_slip = 0, bad_after = 0;
  for (int b = 0; b < 600 * 48000 / 512; ++b) {
    cl_run(e, &c, &m, 512, 512, NULL);
    if (e->clock_slips == 0u) continue;
    const double off = cl_offset(e, &m, fpp);
    if (e->clock_slips != slips) {
      const int64_t s = e->clock_slip_total - total;
      if (slips == 0u) {
        ref = off;
      } else {
        if (s != 19 && s != 20) bad_slip++;
        if (fabs(off - ref) > 2.0) bad_after++;
      }
      slips = e->clock_slips;
      total = e->clock_slip_total;
    }
    if (fabs(off - ref) > worst) worst = fabs(off - ref);
  }
  CHECK(bad_slip == 0 && bad_after == 0);
  CHECK(worst <= 21.0);
  CHECK(slips >= 70u);
  CHECK(llabs(total - 1440) <= 75);
  CHECK(fabs(ref) > 30000.0); /* never pulled toward the bar line */
  CHECK(e->clock.length == 384000);
  CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == 384000);
  CHECK(e->tracks[0].head.rate == 1.0);
  le_engine_destroy(e);
}

/* An overdub defers the slips: none while it runs, and the first loop top
 * after it slips the drift of every lap since the last one (clamped to 2 ms
 * a lap). */
static void test_clock_lock_defers_during_overdub(void) {
  printf("test_clock_lock_defers_during_overdub\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 384000, 120.0f, 16);
  cl_master m = cl_master_at(e, 120.0, 50.0, 0.0);
  cl_run(e, &c, &m, 48000, 512, NULL);
  for (int b = 0; b < 4000 && e->clock_slips < 2u; ++b) {
    cl_run(e, &c, &m, 512, 512, NULL);
  }
  CHECK(e->clock_slips >= 2u);
  const uint64_t lap = e->loop_iteration;
  const uint32_t before = e->clock_slips;
  const int64_t total = e->clock_slip_total;
  CHECK(le_engine_record(e, 0) == LE_OK);
  cl_run(e, &c, &m, 512, 512, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
  cl_run(e, &c, &m, 3 * 384000, 512, NULL);
  CHECK(e->clock_slips == before);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int b = 0; b < 4000 && e->clock_slips == before; ++b) {
    cl_run(e, &c, &m, 512, 512, NULL);
  }
  CHECK(e->clock_slips == before + 1u);
  const uint64_t laps = e->loop_iteration - lap;
  CHECK(laps >= 3u && laps <= 5u);
  double want = 19.2 * (double)laps;
  if (want > 96.0) want = 96.0;
  CHECK(fabs((double)(e->clock_slip_total - total) - want) <= 1.0);
  le_engine_destroy(e);
}

/* Under an external clock an Auto defining take ends on whole bars from its
 * own start (120 BPM, a bar is 96000 frames): a press at 380000 records on
 * to 384000, one at 390000 to 480000. A fixed length stays local. */
/* `bars` is the take the press should end on, at the master's `bpm`. */
static void cl_auto_take(double bpm, int press, int bars) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  mi_fake_capture c;
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  drain(e);
  cl_master m = cl_master_at(e, bpm, 0.0, 0.0);
  cl_run(e, &c, &m, 96000, 512, NULL);
  CHECK(load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_EXTERNAL);
  CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - (float)bpm) < 1e-2f);
  const double fpbar =
      4.0 * 60.0 * 48000.0 / (double)load_f32(&e->a_tempo_bpm_bits);
  const int want = (int)llround(bars * fpbar);
  CHECK(le_engine_record(e, 0) == LE_OK);
  cl_run(e, &c, &m, 1, 1, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_RECORDING);
  cl_run(e, &c, &m, press - 1, 512, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  cl_run(e, &c, &m, want - press - 100, 512, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_RECORDING);
  CHECK(e->clock.length == 0);
  cl_run(e, &c, &m, 48000, 512, NULL);
  CHECK(e->clock.length == want);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  le_engine_destroy(e);
}

static void test_clock_lock_auto_take_whole_bars(void) {
  printf("test_clock_lock_auto_take_whole_bars\n");
  cl_auto_take(120.0, 380000, 4);
  cl_auto_take(120.0, 390000, 5);
  /* A bar that is not a whole number of frames (88615.4 at 130 BPM): the
   * take ends on the rounded bar line, not one bar later. */
  cl_auto_take(130.0, 170000, 2);
  cl_auto_take(130.0, 180000, 3);
}

/* The stem rendered from a performance with slips equals the live output:
 * one bar at 300 BPM (38400 frames), a master 120 ppm fast (4.6 frames a
 * lap), the ramp take turned at every slip. */
static void test_clock_lock_render_matches_live(void) {
  printf("test_clock_lock_render_matches_live\n");
  enum { LEN = 38400, LAPS = 5 };
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, LEN, 300.0f, 4);
  static float pcm[LEN];
  for (int i = 0; i < LEN; ++i) pcm[i] = (float)(i % 1000) / 1000.0f;
  cl_master m = cl_master_at(e, 300.0, 120.0, 0.0);
  cl_run(e, &c, &m, 2 * LEN, 512, NULL);
  CHECK(e->lock_on && e->clock_slips >= 1u);
  const char* dir = render_test_dir("clock-slip");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  const uint32_t before = e->clock_slips;
  static float live[LAPS * LEN], replay[LAPS * LEN];
  cl_run(e, &c, &m, LAPS * LEN, 512, live);
  CHECK(e->clock_slips - before >= (uint32_t)(LAPS - 1));
  CHECK(le_perf_disarm(e) == LE_OK);
  char path[700];
  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, LEN, 48000);
  fade_finalize_manifest(dir,
    "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
    "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  const int frames = test_read_wet_stem(dir, 0, replay, LAPS * LEN);
  CHECK(frames == LAPS * LEN);
  int bad = 0;
  for (int i = 0; i < frames; ++i) bad += fabsf(replay[i] - live[i]) >= 1e-4f;
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* ---- Real tempo changes (#1228 Part 3b) ---- */

/* The master goes on at `quarter_bpm` from its latest pulse. */
static void cl_retempo(cl_master* m, double quarter_bpm) {
  const double period = 60e9 / (quarter_bpm * 24.0);
  const double last = (double)m->next - 1.0;
  m->t0 += last * (m->period - period);
  m->period = period;
}

/* How many quarter notes the master is ahead of a loop of `beats` of them,
 * by whole laps the nearest. */
static double cl_ahead(const le_engine* e, const cl_master* m, int beats) {
  double by = cl_phase(e, m) / (24.0 * beats) -
              (double)e->clock.position / (double)e->clock.length;
  by -= floor(by + 0.5);
  return by * beats;
}

/* How far that has moved from `ref`, an earlier reading, in ms at the
 * master's tempo. */
static double cl_moved_ms(const le_engine* e, const cl_master* m, int beats,
                          double ref) {
  double d = (cl_ahead(e, m, beats) - ref) / beats;
  d -= floor(d + 0.5);
  return d * beats * 24.0 * m->period / 1e6;
}

/* The take's sample a playing track reads at the current frame. */
static double cl_index(le_engine* e, int channel) {
  le_track* t = &e->tracks[channel];
  const int64_t pos = (int64_t)((e->loop_iteration - t->start_iter) *
                                (uint64_t)e->clock.length) +
                      e->clock.position;
  return le_head_index(&t->head, pos, load_i32(&t->lanes[0].a_len));
}

static void cl_follow(le_engine* e, int channel, int value) {
  uint64_t id = 0;
  CHECK(le_engine_set_follow_tempo(e, channel, value, &id) == LE_OK && id);
  CHECK(le_engine_set_pitch_mode(e, -1, 1, &id) == LE_OK && id);
  drain(e);
}

/* Runs until the tempo leaves `bpm` or `frames` have passed; returns the
 * frames run. */
static int cl_run_to_change(le_engine* e, mi_fake_capture* c, cl_master* m,
                            float bpm, int frames) {
  int at = 0;
  while (at < frames && load_f32(&e->a_tempo_bpm_bits) == bpm) {
    cl_run(e, c, m, 64, 64, NULL);
    at += 64;
  }
  return at;
}

/* Four bars at 120; the master steps to 124. The loops are retimed once,
 * within three beats, and stand where the master is as if they had changed
 * with it; then the slips go on at the new tempo. A change of 0.01 BPM is
 * left to the slips. */
static void test_clock_retime_step(void) {
  printf("test_clock_retime_step\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 384000, 120.0f, 16);
  cl_follow(e, -1, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.3e9);
  cl_run(e, &c, &m, 5 * 48000, 64, NULL);
  CHECK(e->lock_on);
  const double ref = cl_ahead(e, &m, 16);
  cl_retempo(&m, 120.01);
  CHECK(cl_run_to_change(e, &c, &m, 120.0f, 12 * 48000) == 12 * 48000);
  CHECK(fabs(cl_moved_ms(e, &m, 16, ref)) < 1.0);
  cl_retempo(&m, 124.0);
  const int ran = cl_run_to_change(e, &c, &m, 120.0f, 4 * 48000);
  CHECK(ran < 3 * 48000 * 60 / 124);
  le_snapshot s = mi_snapshot(e);
  CHECK(fabsf(s.tempo_bpm - 124.0f) < 0.02f);
  CHECK(s.tempo_source == LE_TEMPO_SOURCE_EXTERNAL && s.loop_bars == 4);
  CHECK(abs(s.master_length_frames - 371613) <= 40);
  CHECK(s.recorded_tempo_bpm == 120.0f);
  CHECK(fabs(cl_moved_ms(e, &m, 16, ref)) < 0.1);
  CHECK(e->lock_on && s.clock_tempo_held == 0 && s.clock_detaches == 0u);
  CHECK(e->tracks[0].head.rate > 1.032 && e->tracks[0].head.rate < 1.035);
  CHECK(e->tracks[0].head.origin == 0.0); /* still locked to the clock */
  CHECK(s.tracks[0].length_frames == 384000);
  /* 30 ppm of drift from here on is slipped, not retimed. */
  const float at = s.tempo_bpm;
  const uint32_t slips = e->clock_slips;
  cl_retempo(&m, 124.0 * 1.00003);
  CHECK(cl_run_to_change(e, &c, &m, at, 60 * 48000) == 60 * 48000);
  CHECK(e->clock_slips > slips);
  CHECK(fabs(cl_moved_ms(e, &m, 16, ref)) < 1.0);
  /* Back at 120: the recorded length and the identity head again. */
  cl_retempo(&m, 120.0);
  cl_run(e, &c, &m, 10 * 48000, 64, NULL);
  s = mi_snapshot(e);
  CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == 384000);
  CHECK(e->tracks[0].head.rate == 1.0 && e->tracks[0].head.origin == 0.0);
  CHECK(fabs(cl_moved_ms(e, &m, 16, ref)) < 1.0);
  le_engine_destroy(e);
}

/* While a track overdubs the change waits, however long, and lands when the
 * overdub has ended, the loop where the master is. A master back at the old
 * tempo by then moves the loop and leaves the tempo and the take alone. */
static void test_clock_retime_waits_for_overdub(void) {
  printf("test_clock_retime_waits_for_overdub\n");
  for (int back = 0; back < 2; ++back) {
    mi_fake_capture c;
    le_engine* e = cl_rig(&c, 96000, 120.0f, 4);
    cl_follow(e, -1, 1);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    cl_run(e, &c, &m, 5 * 48000, 64, NULL);
    const double ref = cl_ahead(e, &m, 4);
    CHECK(le_engine_record(e, 0) == LE_OK);
    cl_run(e, &c, &m, 64, 64, NULL);
    CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_OVERDUBBING);
    cl_retempo(&m, 124.0);
    cl_run(e, &c, &m, 5 * 48000, 64, NULL);
    le_snapshot s = mi_snapshot(e);
    CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == 96000);
    CHECK(s.clock_tempo_held == 1);
    CHECK(s.tracks[0].state == LE_TRACK_OVERDUBBING);
    if (back) {
      cl_retempo(&m, 120.0);
      cl_run(e, &c, &m, 6 * 48000, 64, NULL);
      CHECK(mi_snapshot(e).clock_tempo_held == 0);
      CHECK(fabs(cl_moved_ms(e, &m, 4, ref)) > 50.0);
    }
    CHECK(le_engine_record(e, 0) == LE_OK);
    cl_run(e, &c, &m, 2 * 48000, 64, NULL);
    s = mi_snapshot(e);
    CHECK(s.tracks[0].state == LE_TRACK_PLAYING);
    CHECK(s.tracks[0].length_frames == 96000 && s.clock_tempo_held == 0);
    CHECK(fabsf(s.tempo_bpm - (back ? 120.0f : 124.0f)) < 0.05f);
    CHECK(!back || (s.tempo_bpm == 120.0f && s.master_length_frames == 96000));
    CHECK(fabs(cl_moved_ms(e, &m, 4, ref)) < 1.0);
    le_engine_destroy(e);
  }
}

/* The owner's rule (D4): the song follows the master, and a track with
 * Follow tempo Off keeps its recorded speed on its own lap, whether it says
 * so itself or by the default. Neither the retime nor a slip moves it; it
 * counts once, however many times the tempo changes; a stopped rig's next
 * Play puts it back on the song's clock. */
static void test_clock_retime_detaches_follow_off(void) {
  printf("test_clock_retime_detaches_follow_off\n");
  for (int follow = 0; follow < 2; ++follow) {
    mi_fake_capture c;
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
    le_engine_set_now_fn_for_test(e, ec_now, NULL);
    static float pcm[96000];
    for (int i = 0; i < 96000; ++i) pcm[i] = (float)(i % 1000) / 1000.0f;
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    CHECK(le_engine_import_track(e, 0, pcm, 96000) == LE_OK);
    CHECK(le_engine_import_track(e, 1, pcm, 96000) == LE_OK);
    CHECK(le_engine_commit_session(e, 96000, 4) == LE_OK);
    CHECK(le_engine_play(e, 0) == LE_OK);
    CHECK(le_engine_play(e, 1) == LE_OK);
    drain(e);
    memset(&c, 0, sizeof(c));
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
    CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
    cl_follow(e, -1, 0);
    if (follow) cl_follow(e, 0, 1); /* track 0 follows, track 1 does not */
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    cl_run(e, &c, &m, 5 * 48000, 64, NULL);
    cl_retempo(&m, 124.0);
    double want = cl_index(e, 1);
    int bad = 0;
    for (int b = 0; b < 40 * 48000 / 64; ++b) {
      if (b == 10 * 48000 / 64) cl_retempo(&m, 128.0);
      if (b == 20 * 48000 / 64) cl_retempo(&m, 128.0 * 1.0001);
      cl_run(e, &c, &m, 64, 64, NULL);
      want = le_head_wrap(want + 64.0, 96000);
      double off = fabs(cl_index(e, 1) - want);
      if (off > 48000.0) off = 96000.0 - off;
      bad += off > 1e-3;
    }
    CHECK(bad == 0);
    CHECK(e->clock_slips > 0u);
    le_snapshot s = mi_snapshot(e);
    CHECK(fabsf(s.tempo_bpm - 128.0f) < 0.05f);
    CHECK(s.clock_detaches == (follow ? 1u : 2u));
    CHECK(s.tracks[1].head_rate_milli == 1000);
    CHECK(s.tracks[0].head_rate_milli == (follow ? 1066 : 1000));
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    CHECK(le_engine_stop_track(e, 1) == LE_OK);
    cl_run(e, &c, &m, 4800, 64, NULL);
    CHECK(le_engine_play(e, 1) == LE_OK);
    cl_run(e, &c, &m, 64, 64, NULL);
    CHECK(e->tracks[1].head.origin == 0.0); /* on the song's clock */
    le_engine_destroy(e);
  }
}

/* A DAW accelerando, 120 to 130 over 8 s, from a clean source: at most one
 * retime a bar all through it, never a stretch without one longer than two
 * bars, and the bar line within 2 ms once it has settled. */
static void test_clock_retime_ramp(void) {
  printf("test_clock_retime_ramp\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 96000, 120.0f, 4);
  cl_follow(e, -1, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  cl_run(e, &c, &m, 10 * 48000, 64, NULL);
  const double ref = cl_ahead(e, &m, 4);
  float bpm = load_f32(&e->a_tempo_bpm_bits);
  int retimes = 0, last = 0, close = 0, far = 0;
  double worst = 0.0;
  const int blocks = 14 * 48000 / 64;
  for (int b = 0; b < blocks; ++b) {
    const double t = (double)b * 64.0 / 48000.0;
    cl_retempo(&m, t < 8.0 ? 120.0 + 1.25 * t : 130.0);
    cl_run(e, &c, &m, 64, 64, NULL);
    const double off = fabs(cl_moved_ms(e, &m, 4, ref));
    if (off > worst) worst = off;
    const float now = load_f32(&e->a_tempo_bpm_bits);
    if (now == bpm) continue;
    bpm = now;
    if (retimes > 0 && b - last < (int)(1.84 * 48000 / 64)) close++;
    if (b - last > 4 * 48000 / 64 && t < 9.0) far++;
    last = b;
    retimes++;
  }
  CHECK(retimes >= 5 && retimes <= 8);
  CHECK(close == 0 && far == 0);
  CHECK(worst < 60.0);
  CHECK(fabsf(bpm - 130.0f) < 0.05f);
  CHECK(fabs(cl_moved_ms(e, &m, 4, ref)) < 2.0);
  le_engine_destroy(e);
}

/* Pulses stamped on audio-block edges (a DAW's, 512 or 1024 frames at 44.1 kHz)
 * seed a tempo a tenth or more off. A loop already at the master's tempo is not retimed
 * to that error, wherever the blocks fall. */
static void test_clock_retime_not_on_a_young_estimate(void) {
  printf("test_clock_retime_not_on_a_young_estimate\n");
  for (int phase = 0; phase < 24; ++phase) {
    const double block = phase % 2 ? 1024e9 : 512e9;
    mi_fake_capture c;
    le_engine* e = cl_rig(&c, 96000, 120.0f, 4);
    cl_follow(e, -1, 1);
    cl_master m = cl_master_at(e, 120.0, 0.0, phase * 1e6);
    m.grid_ns = block / 44100.0;
    CHECK(cl_run_to_change(e, &c, &m, 120.0f, 12 * 48000) == 12 * 48000);
    CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
    le_engine_destroy(e);
  }
}

/* The tempo a loop was retimed to from coarse pulses is a few hundredths off;
 * on a loop this long that drifts more in a lap than a slip takes back, and
 * the drift of a lap puts the tempo right. */
static void test_clock_retime_settles_on_a_long_loop(void) {
  printf("test_clock_retime_settles_on_a_long_loop\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 384000, 120.0f, 16);
  cl_follow(e, -1, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  m.grid_ns = 512e9 / 44100.0;
  cl_run(e, &c, &m, 10 * 48000, 64, NULL);
  const double ref = cl_ahead(e, &m, 16);
  cl_retempo(&m, 124.0);
  cl_run(e, &c, &m, 40 * 48000, 64, NULL);
  double worst = 0.0;
  for (int b = 0; b < 120 * 48000 / 512; ++b) {
    cl_run(e, &c, &m, 512, 512, NULL);
    const double off = fabs(cl_moved_ms(e, &m, 16, ref));
    if (off > worst) worst = off;
  }
  CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - 124.0f) < 0.015f);
  CHECK(worst < 2.0);
  le_engine_destroy(e);
}

/* A stopped rig takes the master's tempo while it waits, so Play starts at
 * it; a loop with no bar grid cannot follow and says so. */
static void test_clock_retime_stopped_and_no_grid(void) {
  printf("test_clock_retime_stopped_and_no_grid\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 96000, 120.0f, 4);
  cl_follow(e, -1, 1);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  cl_master m = cl_master_at(e, 100.0, 0.0, 0.0);
  cl_run(e, &c, &m, 5 * 48000, 64, NULL);
  le_snapshot s = mi_snapshot(e);
  CHECK(s.tracks[0].state == LE_TRACK_STOPPED);
  CHECK(fabsf(s.tempo_bpm - 100.0f) < 0.02f);
  CHECK(abs(s.master_length_frames - 115200) <= 24);
  CHECK(s.clock_tempo_held == 0 && s.master_position_frames == 0);
  le_engine_destroy(e);

  e = cl_rig(&c, 48000, 120.0f, 2); /* half a bar */
  cl_follow(e, -1, 1);
  m = cl_master_at(e, 100.0, 0.0, 0.0);
  cl_run(e, &c, &m, 5 * 48000, 64, NULL);
  s = mi_snapshot(e);
  CHECK(s.tempo_bpm == 120.0f && s.master_length_frames == 48000);
  CHECK(s.clock_tempo_held == 1);
  /* A clock that leaves the valid range has no tempo to wait for. */
  cl_retempo(&m, 20.0);
  cl_run(e, &c, &m, 10 * 48000, 64, NULL);
  s = mi_snapshot(e);
  CHECK(s.clock_state != LE_CLOCK_STATE_SYNCED && s.clock_tempo_held == 0);
  le_engine_destroy(e);
}

/* A Once take is not moved to the master's place, which could step over its
 * end: it reads on from where it is, at the new rate, and stops there: the
 * frames it read at the old rate count as read. */
static void test_clock_retime_once_reads_on(void) {
  printf("test_clock_retime_once_reads_on\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 384000, 120.0f, 16);
  cl_follow(e, -1, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  cl_run(e, &c, &m, 2 * 48000, 64, NULL);
  store_i32(&e->tracks[0].a_one_shot, 1);
  cl_retempo(&m, 110.0);
  double prev = cl_index(e, 0), jump = 0.0;
  for (int b = 0; b < 4 * 48000 / 64; ++b) {
    cl_run(e, &c, &m, 64, 64, NULL);
    const double at = cl_index(e, 0);
    if (fabs(at - prev - 64.0) > jump) jump = fabs(at - prev - 64.0);
    prev = at;
  }
  CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - 110.0f) < 0.02f);
  CHECK(e->tracks[0].head.rate < 0.92);
  CHECK(jump < 6.0); /* 64 frames at the new rate are 58.7 */
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  cl_run(e, &c, &m, (int)((384000.0 - prev) / e->tracks[0].head.rate) + 640,
         64, NULL);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_STOPPED);
  le_engine_destroy(e);
}

/* Once turned on while a take loops and off again before its lap ends: a
 * retime in between moves the other tracks and lets the take read on; it goes
 * back beside them when Once is turned off, through a turn window. A take that
 * was relaunched at a place of its own keeps that place. */
static void test_clock_retime_once_off_rejoins(void) {
  printf("test_clock_retime_once_off_rejoins\n");
  for (int retimes = 0; retimes < 3; ++retimes) {
    mi_fake_capture c;
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
    le_engine_set_now_fn_for_test(e, ec_now, NULL);
    static float pcm[384000];
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    CHECK(le_engine_import_track(e, 0, pcm, 384000) == LE_OK);
    CHECK(le_engine_import_track(e, 1, pcm, 384000) == LE_OK);
    CHECK(le_engine_commit_session(e, 384000, 16) == LE_OK);
    CHECK(le_engine_play(e, 0) == LE_OK);
    CHECK(le_engine_play(e, 1) == LE_OK);
    drain(e);
    memset(&c, 0, sizeof(c));
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
    CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
    cl_follow(e, -1, 1);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    cl_run(e, &c, &m, 9 * 48000, 64, NULL); /* a second into a lap */
    double apart = 0.0;
    if (retimes == 0) {
      /* Relaunched after its end, a second later: at its own place. */
      CHECK(le_engine_set_one_shot(e, 1, 1) == LE_OK);
      cl_run(e, &c, &m, 8 * 48000, 64, NULL);
      CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_STOPPED);
      CHECK(le_engine_play(e, 1) == LE_OK);
      cl_run(e, &c, &m, 48000, 64, NULL);
      apart = cl_index(e, 0) - cl_index(e, 1);
      CHECK(fabs(apart) > 24000.0);
    } else {
      CHECK(le_engine_set_one_shot(e, 1, 1) == LE_OK);
      cl_run(e, &c, &m, 64, 64, NULL);
      cl_retempo(&m, 124.0);
      cl_run(e, &c, &m, 3 * 48000, 64, NULL);
      if (retimes == 2) {
        cl_retempo(&m, 110.0);
        cl_run(e, &c, &m, 2 * 48000, 64, NULL);
      }
      CHECK(load_f32(&e->a_tempo_bpm_bits) != 120.0f);
      CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_PLAYING);
      CHECK(fabs(cl_index(e, 0) - cl_index(e, 1)) > 480.0);
    }
    CHECK(le_engine_set_one_shot(e, 1, 0) == LE_OK);
    cl_run(e, &c, &m, 64, 64, NULL);
    CHECK((e->tracks[1].turn_left > 0) == (retimes > 0));
    cl_run(e, &c, &m, 960, 64, NULL);
    CHECK(fabs(cl_index(e, 0) - cl_index(e, 1) - apart) < 1.0);
    CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
}

/* An overdub, and the master back at the old tempo when it ends: every track
 * on the clock moves to the master's place together, those with Follow tempo
 * Off too, and through a window of its own, not one already mixing. */
static void test_clock_replace_keeps_tracks_together(void) {
  printf("test_clock_replace_keeps_tracks_together\n");
  mi_fake_capture c;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  static float pcm[96000];
  CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  for (int t = 0; t < 3; ++t) {
    CHECK(le_engine_import_track(e, t, pcm, 96000) == LE_OK);
  }
  CHECK(le_engine_commit_session(e, 96000, 4) == LE_OK);
  for (int t = 0; t < 3; ++t) CHECK(le_engine_play(e, t) == LE_OK);
  drain(e);
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  cl_follow(e, -1, 0);
  cl_follow(e, 0, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  cl_run(e, &c, &m, 5 * 48000, 64, NULL);
  const double ref = cl_ahead(e, &m, 4);
  CHECK(le_engine_record(e, 2) == LE_OK);
  cl_run(e, &c, &m, 64, 64, NULL);
  cl_retempo(&m, 124.0);
  cl_run(e, &c, &m, 5 * 48000, 64, NULL);
  cl_retempo(&m, 120.0);
  cl_run(e, &c, &m, 6 * 48000, 64, NULL);
  CHECK(fabs(cl_moved_ms(e, &m, 4, ref)) > 50.0);
  CHECK(le_engine_record(e, 2) == LE_OK);
  int under = 0;
  for (int b = 0; b < 2 * 48000 / 64; ++b) {
    const int left = e->tracks[0].turn_left;
    const double was = cl_index(e, 0);
    cl_run(e, &c, &m, 64, 64, NULL);
    double d = fabs(cl_index(e, 0) - was - 64.0);
    if (d > 48000.0) d = 96000.0 - d;
    under += left > 0 && d > 96.0;
  }
  CHECK(under == 0);
  CHECK(fabs(cl_moved_ms(e, &m, 4, ref)) < 1.0);
  CHECK(cl_index(e, 1) == cl_index(e, 0) && cl_index(e, 2) == cl_index(e, 0));
  CHECK(mi_snapshot(e).clock_detaches == 0u);
  le_engine_destroy(e);
}

/* A master 0.045 BPM off a recorded tempo is inside what counts as that
 * tempo: the loops keep it, Overdub stays, and a slip a lap takes back more
 * than 2 ms, on every track alike. */
static void test_clock_slip_past_the_cap_within_the_snap(void) {
  printf("test_clock_slip_past_the_cap_within_the_snap\n");
  mi_fake_capture c;
  le_engine* e = cl_rig(&c, 384000, 120.0f, 16);
  cl_follow(e, -1, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  cl_run(e, &c, &m, 5 * 48000, 64, NULL);
  const double ref = cl_ahead(e, &m, 16);
  cl_retempo(&m, 120.045); /* 3 ms a lap */
  double worst = 0.0;
  for (int b = 0; b < 120 * 48000 / 512; ++b) {
    cl_run(e, &c, &m, 512, 512, NULL);
    const double off = fabs(cl_moved_ms(e, &m, 16, ref));
    if (off > worst) worst = off;
  }
  CHECK(worst < 4.5);
  CHECK(mi_snapshot(e).tempo_bpm == 120.0f && e->clock.length == 384000);
  CHECK(e->tracks[0].head.rate == 1.0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  le_engine_destroy(e);
}

/* The stem of a performance the master retimed twice, the shared clock
 * placed anew each time, equals the live output. */
static void test_clock_retime_render_matches_live(void) {
  printf("test_clock_retime_render_matches_live\n");
  enum { LEN = 38400, FRAMES = 6 * 48000 };
  for (int follow = 0; follow < 2; ++follow) {
    mi_fake_capture c;
    le_engine* e = cl_rig(&c, LEN, 300.0f, 4);
    cl_follow(e, -1, follow);
    static float pcm[LEN];
    for (int i = 0; i < LEN; ++i) pcm[i] = (float)(i % 1000) / 1000.0f;
    cl_master m = cl_master_at(e, 300.0, 0.0, 0.0);
    cl_run(e, &c, &m, 2 * LEN, 512, NULL);
    const char* dir = render_test_dir(follow ? "clock-retime" : "clock-detach");
    CHECK(perf_arm_dir_long(e, dir) == LE_OK);
    drain(e);
    static float live[FRAMES], replay[FRAMES];
    cl_retempo(&m, 280.0);
    cl_run(e, &c, &m, FRAMES / 2, 512, live);
    CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - 280.0f) < 0.05f);
    cl_retempo(&m, 290.0);
    cl_run(e, &c, &m, FRAMES / 2, 512, live + FRAMES / 2);
    CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - 290.0f) < 0.05f);
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/track.wav", dir);
    test_write_wav_mono(path, pcm, LEN, 48000);
    fade_finalize_manifest(dir,
      "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
      "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 5000);
    const int frames = test_read_wet_stem(dir, 0, replay, FRAMES);
    CHECK(frames == FRAMES);
    int bad = 0;
    for (int i = 0; i < frames; ++i) bad += fabsf(replay[i] - live[i]) >= 1e-4f;
    CHECK(bad == 0);
    le_engine_destroy(e);
  }
}

static void run_engine_clock_tests(void) {
  test_clock_sync_follows_external_tempo();
  test_clock_sync_internal_ignores_clock();
  test_clock_sync_loss_and_stop();
  test_clock_sync_denominator_unit();
  test_clock_sync_locked_while_recording();
  test_clock_sync_retimes_content();
  test_clock_sync_rebind_and_gap();
  test_clock_sync_drops_backlog();
  test_clock_sync_no_tempo_write_during_refit();
  test_clock_send_closed_under_external_source();
  test_clock_lock_slips_drift();
  test_clock_lock_defers_during_overdub();
  test_clock_lock_auto_take_whole_bars();
  test_clock_lock_render_matches_live();
  test_clock_retime_step();
  test_clock_retime_waits_for_overdub();
  test_clock_retime_detaches_follow_off();
  test_clock_retime_ramp();
  test_clock_retime_not_on_a_young_estimate();
  test_clock_retime_settles_on_a_long_loop();
  test_clock_retime_stopped_and_no_grid();
  test_clock_retime_once_reads_on();
  test_clock_retime_once_off_rejoins();
  test_clock_replace_keeps_tracks_together();
  test_clock_slip_past_the_cap_within_the_snap();
  test_clock_retime_render_matches_live();
}
