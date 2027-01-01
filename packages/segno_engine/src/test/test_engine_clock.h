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

static void cl_retempo(cl_master* m, double quarter_bpm);

/* An audio file that sets the loop under the master's clock (SEG-225): cut at
 * the tempo in force, or 0.04 BPM beside it, it keeps its place on the
 * master's beats for 80 s, its own length and Overdub. At another tempo, or
 * with no clock or a lost one, it is refused. Free has no loop to follow it. */
static void test_clock_import_sets_the_loop(void) {
  printf("test_clock_import_sets_the_loop\n");
  for (int k = 0; k < 2; ++k) {
    mi_fake_capture c;
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 2, 2, 1000000) == LE_OK);
    le_engine_set_now_fn_for_test(e, ec_now, NULL);
    memset(&c, 0, sizeof(c));
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
    CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
    drain(e);
    CHECK(it_import(e, 0, 480000, 0, 4) == LE_ERR_EXTERNAL_CLOCK);
    cl_master m = cl_master_at(e, 97.3, 0.0, 0.0);
    cl_run(e, &c, &m, 8 * 48000, 256, NULL);
    const double bpm = load_f32(&e->a_tempo_bpm_bits);
    CHECK(fabs(bpm - 97.3) < 0.05);
    const int32_t len =
        (int32_t)llround(16 * 60.0 * 48000.0 / (bpm + 0.04 * k));
    CHECK(it_import(e, 0, len - 400, 0, 4) == LE_ERR_EXTERNAL_CLOCK);
    CHECK(it_import(e, 0, len, 0, 5) == LE_ERR_EXTERNAL_CLOCK);
    CHECK(it_import(e, 0, len, 0, 4) == LE_OK);
    le_snapshot rig = it_rig(e);
    CHECK(rig.tempo_source == LE_TEMPO_SOURCE_EXTERNAL);
    CHECK(rig.loop_beats == 16);
    CHECK(rig.master_length_frames == len);
    CHECK(le_engine_play(e, 0) == LE_OK);
    cl_run(e, &c, &m, 4 * 48000, 256, NULL);
    CHECK(e->lock_on);
    double ref = 0.0, worst = 0.0;
    for (int b = 0; b < 80 * 48000 / 256; ++b) {
      cl_run(e, &c, &m, 256, 256, NULL);
      const double at =
          cl_phase(e, &m) - 384.0 * e->clock.position / e->clock.length;
      if (b == 0) ref = at;
      const double off = fabs(remainder(at - ref, 384.0));
      if (off > worst) worst = off;
    }
    CHECK(worst < 0.2); /* of a pulse: 5 ms, a lap's drift at 0.04 BPM */
    CHECK(e->clock.length == len);
    CHECK(mi_snapshot(e).clock_detaches == 0u);
    CHECK(le_overdub_refused(e, 0) == LE_OK);
    CHECK(le_engine_clear(e, 0) == LE_OK);
    drain(e);
    CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
    drain(e);
    const float set = load_f32(&e->a_tempo_bpm_bits);
    const int32_t own = (int32_t)llround(16 * 60.0 * 48000.0 / set);
    CHECK(it_import(e, 1, own, 0, 4) == LE_OK);
    CHECK(load_f32(&e->a_tempo_bpm_bits) == set);
    CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_EXTERNAL);
    ec_silence(e, 3000);
    CHECK(e->clock_follow.state == LE_CLOCK_FOLLOW_LOST);
    CHECK(it_import(e, 2, own, 0, 4) == LE_ERR_EXTERNAL_CLOCK);
    le_engine_destroy(e);
  }
}

/* An import that set the loop under the master's clock, undone: the clock moves
 * to another tempo, and the Redo's loop follows it there (SEG-225). */
static void test_clock_import_redone_at_another_tempo(void) {
  printf("test_clock_import_redone_at_another_tempo\n");
  mi_fake_capture c;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 2, 2, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  memset(&c, 0, sizeof(c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  drain(e);
  cl_master m = cl_master_at(e, 100.0, 0.0, 0.0);
  cl_run(e, &c, &m, 8 * 48000, 256, NULL);
  const double bpm = load_f32(&e->a_tempo_bpm_bits);
  const int32_t len = (int32_t)llround(16 * 60.0 * 48000.0 / bpm);
  CHECK(it_import(e, 0, len, 0, 4) == LE_OK);
  CHECK(bb_recover(e, 0, 0, NULL, 0, NULL) == LE_OK);
  CHECK(it_rig(e).master_length_frames == 0);
  cl_retempo(&m, 110.0);
  cl_run(e, &c, &m, 8 * 48000, 256, NULL);
  CHECK(fabs(load_f32(&e->a_tempo_bpm_bits) - 110.0) < 0.05);
  CHECK(bb_recover(e, 0, 1, NULL, 0, NULL) == LE_OK);
  CHECK(it_rig(e).master_length_frames == len);
  CHECK(it_rig(e).loop_beats == 16);
  CHECK(it_rig(e).tempo_source == LE_TEMPO_SOURCE_EXTERNAL);
  CHECK(le_engine_play(e, 0) == LE_OK);
  cl_run(e, &c, &m, 8 * 48000, 256, NULL);
  const int32_t at110 = (int32_t)llround(16 * 60.0 * 48000.0 / 110.0);
  CHECK(abs(it_rig(e).master_length_frames - at110) < 250); /* 0.05 BPM */
  CHECK(it_rig(e).loop_beats == 16);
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
 * it, half a bar as well as whole ones; a loop with no beat grid cannot follow
 * and says so. */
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
  CHECK(fabsf(s.tempo_bpm - 100.0f) < 0.02f);
  CHECK(abs(s.master_length_frames - 57600) <= 24);
  CHECK(s.clock_tempo_held == 0 && s.loop_beats == 2);
  le_engine_destroy(e);

  e = cl_rig(&c, 48000, 120.0f, 0); /* no grid */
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

/* ---- Follow Play/Stop and Song Position (#1228 Part 4) ---- */

/* What the input carries at the engine's frame `n`: never 0, and different
 * for a whole second. */
static float ct_in(uint64_t n) { return 0.1f + (float)(n % 48000) / 100000.0f; }

/* cl_run in 128-frame blocks, with that input. `out` may be NULL. */
static void ct_run(le_engine* e, mi_fake_capture* c, cl_master* m, int frames,
                   float* out) {
  float in[128], scratch[128];
  for (int at = 0; at < frames;) {
    const int n = frames - at < 128 ? frames - at : 128;
    const double now = cl_time(e, m);
    ec_now_ns = (uint64_t)llround(now);
    for (; m->period > 0.0; m->next++) {
      const double t = m->t0 + (double)m->next * m->period;
      if (t > now) break;
      CHECK(le_midi_sink_push(&c->sink, 0xF8, 0, 0, (uint64_t)llround(t)) ==
            1);
    }
    for (int i = 0; i < n; ++i) in[i] = ct_in(e->frame_clock + (uint64_t)i);
    le_engine_process(e, out != NULL ? out + at : scratch, in, (uint32_t)n);
    at += n;
  }
}

/* A message from the master now, before the next block. */
static void ct_send(le_engine* e, mi_fake_capture* c, const cl_master* m,
                    uint8_t status, int value) {
  CHECK(le_midi_sink_push(&c->sink, status, (uint8_t)(value & 0x7F),
                          (uint8_t)(value >> 7),
                          (uint64_t)llround(cl_time(e, m))) == 1);
}

/* The takes the rig imports: a period no pulse or block divides. */
static float ct_pcm(int i) { return (float)(i % 997) / 4000.0f; }

enum { CT_LEN = 768000, CT_LOUT = 256 };

/* `tracks` takes of `len` frames at `bpm`, all playing in `mode`, under an
 * external source with Follow Play/Stop on. */
static le_engine* ct_rig(mi_fake_capture* c, int32_t mode, int tracks, int len,
                         float bpm, int beats) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  e->output_latency_frames = CT_LOUT;
  static float pcm[CT_LEN];
  for (int i = 0; i < len; ++i) pcm[i] = ct_pcm(i);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  drain(e);
  CHECK(le_engine_restore_tempo(e, bpm, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  for (int t = 0; t < tracks; ++t) {
    CHECK(le_engine_import_track(e, t, pcm, len) == LE_OK);
  }
  if (tracks > 0) {
    const int own = mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_FREE;
    CHECK(le_engine_commit_session(e, own ? 0 : len, own ? 0 : beats) ==
          LE_OK);
    CHECK(le_engine_play(e, 0) == LE_OK);
  }
  drain(e);
  memset(c, 0, sizeof(*c));
  CHECK(le_engine_attach_midi_input(e, mi_capture(c), 0) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 0, 1, 0) == LE_OK);
  drain(e);
  return e;
}

static float ct_peak(const float* x, int n) {
  float peak = 0.0f;
  for (int i = 0; i < n; ++i) peak = fmaxf(peak, fabsf(x[i]));
  return peak;
}

static int32_t ct_state(le_engine* e, int t) {
  return load_i32(&e->tracks[t].a_state);
}

/* The frames since the master's pulse `k`, plus the output's latency: where a
 * loop that started on that pulse is now. */
static double ct_since(const le_engine* e, const cl_master* m, double k) {
  return (cl_phase(e, m) - k) * m->period * 48000.0 / 1e9 + CT_LOUT;
}

/* The frames from now to the master's next pulse: what a Stop sent now leaves
 * for a Continue to add. Less the latency ct_since adds. */
static double ct_left(const le_engine* e, const cl_master* m) {
  return ((double)m->next - cl_phase(e, m)) * m->period * 48000.0 / 1e9 -
         CT_LOUT;
}

/* A Start or Continue, run to 1 block past its downbeat (which it returns). */
static double ct_start(le_engine* e, mi_fake_capture* c, cl_master* m,
                       uint8_t status) {
  ct_send(e, c, m, status, 0);
  const uint64_t bar = m->next;
  while (m->next == bar) ct_run(e, c, m, 128, NULL);
  return (double)bar;
}

static void test_clock_transport_stop_continue(void) {
  printf("test_clock_transport_stop_continue\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 3, CT_LEN, 120.0f, 16);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 1000, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  ct_run(e, &c, &m, 300000 - e->clock.position, NULL);
  CHECK(e->clock.position == 300000);
  CHECK(mi_snapshot(e).clock_resume_mask == 0u);
  double held = 300000 + ct_left(e, &m);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 128, NULL);
  for (int t = 0; t < 3; ++t) CHECK(ct_state(e, t) == LE_TRACK_STOPPED);
  CHECK(mi_snapshot(e).clock_resume_mask == 5u);
  CHECK(e->clock.position == 300000);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(e->clock.position == 300000);
  ct_send(e, &c, &m, 0xFC, 0); /* a second Stop keeps the set */
  ct_run(e, &c, &m, 5000, NULL);
  CHECK(mi_snapshot(e).clock_resume_mask == 5u);
  CHECK(e->clock.position == 300000);

  double bar = ct_start(e, &c, &m, 0xFB);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(ct_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(mi_snapshot(e).clock_resume_mask == 0u);
  CHECK(fabs(e->clock.position - held - ct_since(e, &m, bar)) <= 2.0);
  CHECK(cl_index(e, 0) == (double)e->clock.position);
  /* It stays with that downbeat. */
  ct_run(e, &c, &m, 2 * CT_LEN, NULL);
  CHECK(fabs(fmod(held + ct_since(e, &m, bar), CT_LEN) -
             e->clock.position) <= 3.0);

  /* A Continue while the loops run changes nothing. */
  const int32_t at = e->clock.position;
  ct_send(e, &c, &m, 0xFB, 0);
  ct_run(e, &c, &m, 3000, NULL);
  CHECK(e->clock.position == (at + 3000) % CT_LEN);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);

  /* A local Play forgets the set and starts from the top. */
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(e->clock.position != 0 && mi_snapshot(e).clock_resume_mask == 5u);
  e->tracks[2].start_iter = 1u; /* as if recorded a lap later */
  CHECK(le_engine_play(e, 1) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(mi_snapshot(e).clock_resume_mask == 0u);
  CHECK(e->tracks[2].start_iter == 0u); /* parked, as after a local Stop */
  CHECK(e->clock.position == 128 && e->loop_iteration == 0);
  for (int t = 0; t < 3; ++t) CHECK(ct_state(e, t) == LE_TRACK_PLAYING);

  /* A Record pressed before a Continue's pulse begins on it, and the others
   * still go on from their place. */
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  held = e->clock.position + ct_left(e, &m);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 2560, NULL);
  while (m.t0 + (double)m.next * m.period - cl_time(e, &m) < 5e6) {
    ct_run(e, &c, &m, 32, NULL);
  }
  ct_send(e, &c, &m, 0xFB, 0);
  bar = (double)m.next;
  ct_run(e, &c, &m, 32, NULL);
  CHECK(le_push(e, LE_CMD_RECORD, 1, 0.0f) == LE_OK);
  while (m.next == (uint64_t)bar) {
    CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
    ct_run(e, &c, &m, 32, NULL);
  }
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(ct_state(e, 1) == LE_TRACK_OVERDUBBING);
  CHECK(fabs(e->clock.position - held - ct_since(e, &m, bar)) <= 2.0);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_push(e, LE_CMD_RECORD, 1, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);

  /* A track cleared while held is not resumed. */
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(mi_snapshot(e).clock_resume_mask == 7u);
  CHECK(le_engine_clear(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(mi_snapshot(e).clock_resume_mask == 5u);
  CHECK(e->clock.position != 0);
  CHECK(le_engine_play(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);

  /* Follow turned off while held: a stopped rig as any other. */
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->clock.position != 0);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(e->clock.position == 0 && mi_snapshot(e).clock_resume_mask == 0u);
  /* And off, the bytes do nothing. */
  ct_send(e, &c, &m, 0xFA, 0);
  ct_run(e, &c, &m, 3000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_STOPPED && e->clock.position == 0);
  CHECK(le_engine_play(e, 0) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_send(e, &c, &m, 0xF2, 16);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING && e->clock.position == 256);
  CHECK(mi_snapshot(e).clock_spp_refused == 0u);
  le_engine_destroy(e);
}

static void test_clock_transport_song_position(void) {
  printf("test_clock_transport_song_position\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 2, CT_LEN, 120.0f, 16);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 100000, NULL);
  const int32_t before = e->clock.position;
  ct_send(e, &c, &m, 0xF2, 16);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->clock.position == before + 1280);
  CHECK(mi_snapshot(e).clock_spp_refused == 1u);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_send(e, &c, &m, 0xF2, 16);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->clock.position == 96000 && e->loop_iteration == 0u);
  CHECK(mi_snapshot(e).clock_resume_mask == 3u);
  /* Past the end it folds into the loop: 1000 bars and a beat. */
  ct_send(e, &c, &m, 0xF2, 16 * 1000 + 4);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(e->clock.position == 24000 && e->loop_iteration == 125u);
  ct_send(e, &c, &m, 0xF2, 16);
  const double bar = ct_start(e, &c, &m, 0xFB);
  CHECK(fabs(e->clock.position - 96000 - ct_since(e, &m, bar)) <= 2.0);
  CHECK(cl_index(e, 1) == (double)e->clock.position);
  CHECK(mi_snapshot(e).clock_spp_refused == 1u);
  le_engine_destroy(e);

  /* 6/8 at 240 eighths a minute: a bar is 12 sixteenths, 72000 frames. */
  e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 240.0f, 0);
  CHECK(le_engine_set_time_signature(e, 6, 8) == LE_OK);
  drain(e);
  static float pcm[288000];
  CHECK(le_engine_import_track(e, 0, pcm, 288000) == LE_OK);
  CHECK(le_engine_commit_session(e, 288000, 24) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  cl_master m8 = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m8, 100000, NULL);
  ct_send(e, &c, &m8, 0xFC, 0);
  ct_send(e, &c, &m8, 0xF2, 12);
  ct_run(e, &c, &m8, 128, NULL);
  CHECK(e->clock.position == 72000);
  le_engine_destroy(e);
}

static void test_clock_transport_start(void) {
  printf("test_clock_transport_start\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 3, CT_LEN, 120.0f, 16);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 1000, NULL);
  CHECK(le_engine_stop_track(e, 1) == LE_OK);
  /* Track 2 overdubs, track 3 waits to record. */
  ct_run(e, &c, &m, 100000, NULL);
  CHECK(le_push(e, LE_CMD_ARM, 3, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(e->tracks[3].pending_record);
  CHECK(le_push(e, LE_CMD_RECORD, 2, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 20000, NULL);
  CHECK(ct_state(e, 2) == LE_TRACK_OVERDUBBING);
  const int32_t dub_at = e->clock.position;
  const float* pcm = e->tracks[2].lanes[0].pool[
      load_i32(&e->tracks[2].lanes[0].a_live)];
  CHECK(fabsf(pcm[dub_at - 1000] - ct_pcm(dub_at - 1000)) >
        0.05f);
  float head[1000];
  memcpy(head, pcm, sizeof(head));
  /* The byte a moment before its pulse, both in one block. */
  while (m.t0 + (double)m.next * m.period - cl_time(e, &m) > 2e6) {
    ct_run(e, &c, &m, 32, NULL);
  }
  double bar = ct_start(e, &c, &m, 0xFA);
  /* The punch-out fades first; then all of them are on the downbeat. */
  ct_run(e, &c, &m, 1280, NULL);
  for (int t = 0; t < 3; ++t) {
    CHECK(ct_state(e, t) == LE_TRACK_PLAYING);
    CHECK(cl_index(e, t) == (double)e->clock.position);
  }
  CHECK(e->loop_iteration == 0u);
  CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
  CHECK(ct_state(e, 3) == LE_TRACK_RECORDING);
  CHECK(e->tracks[3].record_pos == e->clock.position);
  CHECK(memcmp(head, pcm, sizeof(head)) == 0); /* no dub at the new place */
  CHECK(mi_snapshot(e).clock_resume_mask == 0u);

  /* An overdub pressed between the byte and its pulse begins on it. */
  CHECK(le_push(e, LE_CMD_RECORD, 3, 0.0f) == LE_OK); /* closes the take */
  ct_run(e, &c, &m, 1280, NULL);
  ct_send(e, &c, &m, 0xFA, 0);
  ct_run(e, &c, &m, 32, NULL);
  CHECK(e->clock_action == 0xFA);
  CHECK(le_push(e, LE_CMD_RECORD, 2, 0.0f) == LE_OK);
  bar = (double)m.next;
  while (m.next == (uint64_t)bar) {
    CHECK(ct_state(e, 2) == LE_TRACK_PLAYING);
    ct_run(e, &c, &m, 32, NULL);
  }
  CHECK(ct_state(e, 2) == LE_TRACK_OVERDUBBING);
  CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
  ct_run(e, &c, &m, 4000, NULL);
  CHECK(ct_state(e, 2) == LE_TRACK_OVERDUBBING);
  CHECK(le_push(e, LE_CMD_RECORD, 2, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  /* With no pulse the clock is lost, and what waited for one is cancelled.
   * Without a clock to lose it begins after a while. */
  {
    const double period = m.period;
    m.period = 0.0;
    for (int lost = 0; lost < 2; ++lost) {
      ct_send(e, &c, &m, 0xFA, 0);
      ct_run(e, &c, &m, 32, NULL);
      CHECK(le_push(e, LE_CMD_RECORD, 2, 0.0f) == LE_OK);
      ct_run(e, &c, &m, 4800, NULL);
      CHECK(ct_state(e, 2) == LE_TRACK_PLAYING);
      ct_run(e, &c, &m, 9600, NULL);
      CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_LOST);
      CHECK(ct_state(e, 2) ==
            (lost ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
      CHECK(e->count_in_total == 0);
    }
    CHECK(le_push(e, LE_CMD_RECORD, 2, 0.0f) == LE_OK);
    m.period = period;
    m.t0 = cl_time(e, &m) - (double)m.next * period + 1e6;
    ct_run(e, &c, &m, 96000, NULL);
  }
  CHECK(le_engine_clear(e, 3) == LE_OK);
  CHECK(le_push(e, LE_CMD_RECORD, 3, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(ct_state(e, 3) == LE_TRACK_RECORDING);

  /* Stop while track 3 records: the whole take is kept, in its place. */
  const int32_t from = e->tracks[3].record_start;
  ct_run(e, &c, &m, 30000, NULL);
  const int32_t to = e->clock.position;
  const uint64_t base = e->frame_clock - (uint64_t)to;
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 2560, NULL);
  CHECK(ct_state(e, 3) == LE_TRACK_STOPPED);
  CHECK(load_i32(&e->tracks[3].lanes[0].a_len) == CT_LEN);
  const float* take = e->tracks[3].lanes[0].pool[
      load_i32(&e->tracks[3].lanes[0].a_live)];
  int bad = 0;
  for (int32_t i = from + 480; i < to - 480; ++i) {
    bad += take[i] != ct_in(base + (uint64_t)i);
  }
  CHECK(bad == 0 && take[from - 1] == 0.0f && take[to] == 0.0f);
  CHECK(mi_snapshot(e).clock_resume_mask == 7u);

  /* From stopped, Start plays every take, and clears the set. */
  ct_run(e, &c, &m, 48000, NULL); /* the tails end */
  for (int t = 0; t < 4; ++t) {
    CHECK(le_engine_set_track_volume(e, t, 0.0f) == LE_OK);
  }
  CHECK(le_engine_set_click_mode(e, LE_CLICK_PLAY_REC) == LE_OK);
  CHECK(le_engine_set_click_output(e, 1) == LE_OK);
  bar = ct_start(e, &c, &m, 0xFA);
  for (int t = 0; t < 4; ++t) CHECK(ct_state(e, t) == LE_TRACK_PLAYING);
  float click[1280];
  ct_run(e, &c, &m, 1280, click);
  CHECK(ct_peak(click, 1280) > 0.05f); /* the downbeat's */
  CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
  CHECK(mi_snapshot(e).clock_resume_mask == 0u);
  /* A Stop before the downbeat: the loops never left. */
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 128, NULL);
  const int32_t held = e->clock.position;
  ct_send(e, &c, &m, 0xFA, 0);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 5000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_STOPPED && e->clock.position == held);
  CHECK(mi_snapshot(e).clock_resume_mask == 15u);
  le_engine_destroy(e);
}

/* A first take, armed or counting in, begins on Start's
 * downbeat with its loop's top there. Stop lets it run to its bar line, whole,
 * and leaves it stopped. */
static void test_clock_transport_first_take(void) {
  printf("test_clock_transport_first_take\n");
  for (int counted = 0; counted < 2; ++counted) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    /* What an earlier take left in the buffer must not sound. */
    float* pcm = e->tracks[0].lanes[0].pool[
        load_i32(&e->tracks[0].lanes[0].a_live)];
    if (pcm != NULL) for (int i = 0; i < 4000; ++i) pcm[i] = 0.7f;
    CHECK(le_engine_set_click_mode(e, LE_CLICK_REC) == LE_OK);
    CHECK(le_engine_set_click_output(e, 1) == LE_OK);
    if (counted) {
      CHECK(record_start_count(e, 2) == LE_OK);
      CHECK(le_engine_record(e, 0) == LE_OK);
    } else {
      CHECK(le_push(e, LE_CMD_ARM, 0, 0.0f) == LE_OK);
    }
    ct_run(e, &c, &m, 5000, NULL);
    CHECK((e->count_in_total > 0) == counted);
    CHECK(ct_state(e, 0) == LE_TRACK_EMPTY);
    const double bar = ct_start(e, &c, &m, 0xFA);
    CHECK(e->count_in_total == 0 && !e->tracks[0].pending_record);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    CHECK(fabs(e->tracks[0].record_pos - ct_since(e, &m, bar)) <= 2.0);
    const int32_t from = e->tracks[0].record_start;
    const uint64_t base =
        e->frame_clock - (uint64_t)e->tracks[0].record_pos;
    /* The click's beats are the take's. */
    static float click[100000];
    const int32_t at = e->tracks[0].record_pos;
    ct_run(e, &c, &m, 100000, click);
    int beat = 12000;
    while (beat < 100000 && fabsf(click[beat]) < 1e-5f) ++beat;
    CHECK(abs(at + beat - 24000) <= 2);
    /* The downbeat sounds, and the beats after the first stay on it. */
    CHECK(ct_peak(click, 1280) > 0.05f);
    beat += 12000;
    while (beat < 100000 && fabsf(click[beat]) < 1e-5f) ++beat;
    CHECK(abs(at + beat - 48000) <= 2);
    ct_send(e, &c, &m, 0xFC, 0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    ct_send(e, &c, &m, 0xFC, 0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_STOPPED);
    CHECK(e->clock.length == 2 * 96000);
    const float* take = e->tracks[0].lanes[0].pool[
        load_i32(&e->tracks[0].lanes[0].a_live)];
    int bad = 0;
    for (int i = from + 480; i < 2 * 96000; ++i) {
      bad += take[i] != ct_in(base + (uint64_t)i);
    }
    CHECK(from > 0 && bad == 0);
    /* The loop's top is the seam into silence, then the take fades in. */
    float step = fabsf(take[0] - take[2 * 96000 - 1]);
    for (int i = 1; i < from + 960; ++i) {
      step = fmaxf(step, fabsf(take[i] - take[i - 1]));
    }
    CHECK(step < 0.002f);
    le_engine_destroy(e);
  }

  /* A Start, then a Stop before the bar line or in the crossfade after it:
   * the take is whole, and stopped. */
  for (int late = 0; late < 2; ++late) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 150000, NULL);
    (void)ct_start(e, &c, &m, 0xFA);
    for (int i = 0; late && i < 2000 && !e->tracks[0].xfade_capture; ++i) {
      ct_run(e, &c, &m, 32, NULL);
    }
    CHECK((e->tracks[0].xfade_capture != 0) == late);
    ct_send(e, &c, &m, 0xFC, 0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(e->clock.length == 192000);
    CHECK(ct_state(e, 0) == LE_TRACK_STOPPED);
    le_engine_destroy(e);
  }

  /* A Start during a first take waits for its bar line, then every loop is
   * where it would be had it started on the downbeat. */
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 150000, NULL);
  const double bar = ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(e->clock.length == 192000);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
  le_engine_destroy(e);
}

/* A master that sends no clock while stopped, at another tempo than the
 * session's: the loops start on its downbeat before anything is known of its
 * tempo, and are back on that downbeat once they have followed it. */
static void test_clock_transport_start_unsynced(void) {
  printf("test_clock_transport_start_unsynced\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 384000, 120.0f, 16);
  cl_follow(e, -1, 1);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  cl_master silent = cl_master_at(e, 120.0, 0.0, 0.0);
  silent.period = 0.0;
  ct_run(e, &c, &silent, 48000, NULL);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
  cl_master m = cl_master_at(e, 123.0, 0.0, 0.0);
  m.t0 = cl_time(e, &m) + 1e6;
  const double bar = ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
  ct_run(e, &c, &m, 480000, NULL);
  CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - 123.0f) < 0.03f);
  /* Beats since the downbeat against the loop's: within 2 ms, the latency
   * allowed for. */
  double off = (cl_phase(e, &m) - bar) / 24.0 -
               16.0 * ((double)e->clock.position - CT_LOUT) /
                   (double)e->clock.length;
  off -= 16.0 * floor(off / 16.0 + 0.5);
  CHECK(fabs(off) * 60000.0 / 123.0 < 2.0);
  le_engine_destroy(e);
}

/* A master whose Start comes with half the tempo: the follower first takes
 * its slow pulses for missed ones, then takes them back, and the loops stay
 * on the downbeat. */
static void test_clock_transport_start_at_half_tempo(void) {
  printf("test_clock_transport_start_at_half_tempo\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 384000, 120.0f, 16);
  cl_follow(e, -1, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 96000, NULL);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 48000, NULL);
  cl_retempo(&m, 60.0);
  const double bar = ct_start(e, &c, &m, 0xFA);
  ct_run(e, &c, &m, 960000, NULL);
  CHECK(fabsf(load_f32(&e->a_tempo_bpm_bits) - 60.0f) < 0.03f);
  double off = (cl_phase(e, &m) - bar) / 24.0 -
               16.0 * ((double)e->clock.position - CT_LOUT) /
                   (double)e->clock.length;
  off -= 16.0 * floor(off / 16.0 + 0.5);
  CHECK(fabs(off) * 1000.0 < 2.0);
  le_engine_destroy(e);
}

/* A pulse lost just before the downbeat, on it or soon after: the loops stay
 * with the master's beat. */
static void test_clock_transport_lost_pulse(void) {
  printf("test_clock_transport_lost_pulse\n");
  for (int lost = -1; lost <= 9; lost += 2) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 96000, NULL);
    if (lost < 0) m.next++;
    const double bar = ct_start(e, &c, &m, 0xFA);
    while (lost > 0 && (double)m.next < bar + lost) {
      ct_run(e, &c, &m, 32, NULL);
    }
    if (lost > 0) m.next++;
    ct_run(e, &c, &m, 6 * 192000, NULL);
    double off = fmod(ct_since(e, &m, bar), 192000.0) - e->clock.position;
    if (off > 96000.0) off -= 192000.0;
    if (off < -96000.0) off += 192000.0;
    CHECK(fabs(off) <= 48.0);
    le_engine_destroy(e);
  }
}

/* A count-in about to end as Start comes waits for the downbeat, and its take
 * records on from it. */
static void test_clock_transport_count_in_ends_at_start(void) {
  printf("test_clock_transport_count_in_ends_at_start\n");
  for (int shared = 0; shared < 2; ++shared) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, shared, 192000, 120.0f, 8);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 48000, NULL);
    if (shared) CHECK(le_engine_stop_track(e, 0) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(record_start_count(e, 1) == LE_OK);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(e->count_in_total == 96000);
    while (e->count_in_total - e->count_in_elapsed > 200 ||
           m.t0 + (double)m.next * m.period - cl_time(e, &m) < 10e6) {
      if (e->count_in_total - e->count_in_elapsed <= 32) break;
      ct_run(e, &c, &m, 16, NULL);
    }
    ct_send(e, &c, &m, 0xFA, 0);
    const double bar = (double)m.next;
    int early = 0;
    while (m.next == (uint64_t)bar) {
      early += ct_state(e, 1) != LE_TRACK_EMPTY;
      ct_run(e, &c, &m, 32, NULL);
    }
    CHECK(early == 0);
    ct_run(e, &c, &m, 20000, NULL);
    CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
    CHECK(fabs(e->tracks[1].record_pos - ct_since(e, &m, bar)) <= 2.0);
    le_engine_destroy(e);
  }
}

/* The master falls silent after its Stop, then starts again, while a first
 * take runs to its bar line: it still ends there. */
static void test_clock_transport_first_take_without_clock(void) {
  printf("test_clock_transport_first_take_without_clock\n");
  for (int status = 0xFA; status <= 0xFC; status += 2) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 110000, NULL);
    ct_send(e, &c, &m, 0xFC, 0);
    m.period = 0.0;
    ct_run(e, &c, &m, 40000, NULL);
    CHECK(mi_snapshot(e).clock_state != LE_CLOCK_STATE_SYNCED);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    ct_send(e, &c, &m, (uint8_t)status, 0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(e->clock.length == 192000);
    CHECK(ct_state(e, 0) == (status == 0xFA ? LE_TRACK_PLAYING
                                            : LE_TRACK_STOPPED));
    le_engine_destroy(e);
  }
}

/* A primary recorded again from mid-loop past the loop's end stays one loop:
 * what lies past the end is folded into the start. */
static void test_clock_transport_primary_keeps_the_take(void) {
  printf("test_clock_transport_primary_keeps_the_take\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_BAND, 2, 192000, 120.0f, 8);
  CHECK(le_engine_crown_primary(e, 0) == LE_OK);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(load_i32(&e->a_primary_track) == 0);
  if (ct_state(e, 1) != LE_TRACK_PLAYING) {
    CHECK(le_engine_play(e, 1) == LE_OK);
  }
  ct_run(e, &c, &m, 96000 - e->clock.position, NULL);
  CHECK(le_push(e, LE_CMD_RECORD, 0, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 134400, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
  const int32_t from = e->tracks[0].record_start;
  const int32_t to = e->tracks[0].record_pos;
  CHECK(to > 192000);
  const uint64_t base = e->frame_clock - (uint64_t)to;
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 25600, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_STOPPED);
  CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == 192000);
  CHECK(load_i32(&e->tracks[0].a_multiple) == 1);
  const float* take = e->tracks[0].lanes[0].pool[
      load_i32(&e->tracks[0].lanes[0].a_live)];
  int bad = 0;
  for (int32_t i = from + 480; i < to - 480; ++i) {
    bad += take[i % 192000] != ct_in(base + (uint64_t)i);
  }
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* A first take a Start began lines up as later takes do: what comes in is
 * written the round trip earlier, and once closed the loop plays where it
 * would had it run since the Start. */
static void test_clock_transport_take_latency(void) {
  printf("test_clock_transport_take_latency\n");
  enum { OFFSET = 700 };
  for (int kind = 0; kind < 4; ++kind) {
    const int own = kind & 1;
    const int waited = kind >= 2; /* for the clock, and its Continue */
    mi_fake_capture c;
    le_engine* e = ct_rig(
        &c, own ? LE_LOOPER_MODE_FREE : LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    CHECK(le_engine_set_record_offset(e, OFFSET) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    if (waited) {
      CHECK(le_engine_record(e, 0) == LE_OK);
      ct_run(e, &c, &m, 60000, NULL);
    } else {
      ct_run(e, &c, &m, 60000, NULL);
      CHECK(le_push(e, LE_CMD_ARM, 0, 0.0f) == LE_OK);
    }
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_EMPTY);
    const double bar = ct_start(e, &c, &m, waited ? 0xFB : 0xFA);
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    CHECK(fabs(e->tracks[0].record_pos - ct_since(e, &m, bar) + OFFSET) <=
          2.0);
    const int32_t from = e->tracks[0].record_start;
    const uint64_t base = e->frame_clock - (uint64_t)e->tracks[0].record_pos;
    CHECK(from >= 0 && from <= 256);
    ct_run(e, &c, &m, 185000, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 20000, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    const int32_t len = load_i32(&e->tracks[0].lanes[0].a_len);
    const le_loop_clock* clock = own ? &e->tracks[0].free_clock : &e->clock;
    CHECK(clock->length == len && len > 180000);
    CHECK(fabs(fmod(ct_since(e, &m, bar), len) - clock->position) <= 3.0);
    CHECK(own || cl_index(e, 0) == (double)clock->position);
    CHECK(e->tracks[0].head.origin == 0.0);
    const float* take = e->tracks[0].lanes[0].pool[
        load_i32(&e->tracks[0].lanes[0].a_live)];
    int bad = 0;
    for (int i = from + 480; i < 180000; ++i) {
      bad += take[i] != ct_in(base + (uint64_t)i);
    }
    CHECK(bad == 0);
    le_engine_destroy(e);
  }
}

/* A press right after the downbeat takes back the take it began, as at the
 * end of a count-in. */
static void test_clock_transport_cancel_grace(void) {
  printf("test_clock_transport_cancel_grace\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(record_start_count(e, 2) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->count_in_total > 0);
  (void)ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
  CHECK(le_push(e, LE_CMD_CANCEL_COUNT_IN, 0, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* Band changes section on a Start while an overdub waits for its downbeat:
 * the section that stops does not take the overdub with it. */
static void test_clock_transport_section_keeps_held_take(void) {
  printf("test_clock_transport_section_keeps_held_take\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_BAND, 3, 192000, 120.0f, 8);
  CHECK(le_engine_crown_primary(e, 0) == LE_OK);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 1280, NULL);
  for (int t = 1; t < 3; ++t) {
    if (ct_state(e, t) == LE_TRACK_PLAYING) {
      CHECK(le_engine_stop_track(e, t) == LE_OK);
    }
  }
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_engine_play(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(le_engine_play(e, 2) == LE_OK); /* queued for the loop's end */
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(ct_state(e, 2) == LE_TRACK_STOPPED);
  while (m.t0 + (double)m.next * m.period - cl_time(e, &m) < 5e6) {
    ct_run(e, &c, &m, 32, NULL);
  }
  ct_send(e, &c, &m, 0xFA, 0);
  const uint64_t bar = m.next;
  ct_run(e, &c, &m, 32, NULL);
  CHECK(le_push(e, LE_CMD_RECORD, 0, 0.0f) == LE_OK);
  while (m.next == bar) ct_run(e, &c, &m, 32, NULL);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(ct_state(e, 2) == LE_TRACK_PLAYING);
  CHECK(ct_state(e, 0) == LE_TRACK_OVERDUBBING);
  le_engine_destroy(e);
}

/* A Start read in the first block after the audio stood still holds a Record
 * for its downbeat too. */
static void test_clock_transport_start_after_gap(void) {
  printf("test_clock_transport_start_after_gap\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  m.period = 0.0;
  ct_run(e, &c, &m, 1280, NULL);
  m.base_ns += 2000000000;
  ct_send(e, &c, &m, 0xFA, 0);
  ct_run(e, &c, &m, 32, NULL);
  CHECK(le_push(e, LE_CMD_RECORD, 0, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  ct_run(e, &c, &m, 12000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_OVERDUBBING);
  le_engine_destroy(e);
}

/* A first take a Start began stays where it is when another track is already
 * recorded, or begins to record, as it closes: that track is in time with
 * it. Alone it moves. */
static void test_clock_transport_first_take_beside_another(void) {
  printf("test_clock_transport_first_take_beside_another\n");
  for (int other = 0; other < 3; ++other) { /* none, recorded, recording */
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    CHECK(le_engine_set_record_offset(e, 700) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_push(e, LE_CMD_ARM, 0, 0.0f) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    (void)ct_start(e, &c, &m, 0xFA);
    ct_run(e, &c, &m, 48000, NULL);
    CHECK(e->clock_takes == 1u && ct_state(e, 0) == LE_TRACK_RECORDING);
    if (other == 1) {
      /* Set by hand: no command records one beside a defining take. */
      store_i32(&e->tracks[1].a_state, LE_TRACK_STOPPED);
    }
    CHECK(le_engine_record(e, 0) == LE_OK);
    for (int i = 0; i < 2000 && ct_state(e, 0) != LE_TRACK_PLAYING; ++i) {
      ct_run(e, &c, &m, 128, NULL);
    }
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING && e->clock_takes == 1u);
    const int32_t at = e->clock.position;
    if (other == 2) CHECK(le_push(e, LE_CMD_RECORD, 1, 0.0f) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(e->clock_takes == 0u);
    if (other == 2) CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
    CHECK((e->clock.position == at + 128) == (other != 0));
    CHECK((e->tracks[0].turn_left > 0) == (other == 0));
    if (other == 0) CHECK(e->clock.position > at + 128 + 700);
    le_engine_destroy(e);
  }
}

/* The stem of a first take a Start began equals the live output through the
 * move at its end. */
static void test_clock_transport_first_take_render(void) {
  printf("test_clock_transport_first_take_render\n");
  enum { ALL = 200000 };
  for (int own = 0; own < 2; ++own) {
    mi_fake_capture c;
    le_engine* e = ct_rig(
        &c, own ? LE_LOOPER_MODE_FREE : LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    CHECK(le_engine_set_record_offset(e, 700) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    const char* dir = render_test_dir(own ? "clock-take-own" : "clock-take");
    CHECK(perf_arm_dir_long(e, dir) == LE_OK);
    drain(e);
    static float live[ALL], stem[ALL];
    CHECK(le_push(e, LE_CMD_ARM, 0, 0.0f) == LE_OK);
    ct_run(e, &c, &m, 1280, live);
    ct_send(e, &c, &m, 0xFA, 0);
    ct_run(e, &c, &m, 48720, live + 1280);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, ALL - 50000, live + 50000);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", dir);
    static unsigned char log[65536];
    const size_t bytes = read_binary_file_for_test(path, log, sizeof(log));
    int32_t take = -1, moves = 0;
    for (size_t i = 0; i < log_entry_count(bytes); ++i) {
      le_perf_log_entry entry;
      decode_log_entry_at(log, i, &entry);
      if (entry.cmd.code == LE_PLOG_RECORD_END) take = entry.cmd.take.take_id;
      moves += take > 0 && entry.cmd.code == LE_PLOG_CLOCK_TRANSPORT;
    }
    CHECK(take > 0 && moves == 1);
    const le_lane* ln = &e->tracks[0].lanes[0];
    snprintf(path, sizeof(path), "%s/take.wav", dir);
    test_write_wav_mono(path, ln->pool[load_i32((_Atomic int32_t*)&ln->a_live)],
                        load_i32((_Atomic int32_t*)&ln->a_len), 48000);
    char tracks[300];
    snprintf(tracks, sizeof(tracks),
             "{\"tracks\":[{\"channel\":0,\"volume\":1,\"lanes\":[{\"lane\":0,"
             "\"deferred\":false,\"takeId\":%d,\"pcmRef\":\"take.wav\"}]}]}",
             take);
    fade_finalize_manifest_both(dir,
      "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[]}", tracks);
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 5000);
    CHECK(test_read_wet_stem(dir, 0, stem, ALL) == ALL);
    /* A stem's first take starts a frame early, and in Free stays so up to
     * the move, with or without a Start: a step of its fade there. */
    int start = 50000;
    while (start < ALL - 1 && live[start] == 0.0f) ++start;
    int bad = 0;
    for (int i = 0; i < ALL; ++i) {
      if (i == start - 1) continue;
      const float limit = i >= start && i < start + 600 ? 6e-4f : 1e-4f;
      bad += fabsf(stem[i] - live[i]) >= limit;
    }
    CHECK(bad == 0);
    CHECK(ct_peak(stem, ALL) > 0.1f);
    le_engine_destroy(e);
  }
}

/* A first take too short for a seam ends in the block its Start comes in and
 * is heard from that frame. The log says so with one Record, as after a press:
 * without it the stem would leave that frame silent (SEG-259). A longer
 * one waits for its seam and logs none. */
static void test_clock_transport_short_take_log(void) {
  printf("test_clock_transport_short_take_log\n");
  enum { ALL = 60000 };
  for (int longer = 0; longer < 2; ++longer) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_FREE, 0, 0, 120.0f, 0);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    const char* dir = render_test_dir(longer ? "clock-seam" : "clock-short");
    CHECK(perf_arm_dir_long(e, dir) == LE_OK);
    drain(e);
    static float live[ALL], stem[ALL], bare[ALL];
    CHECK(le_engine_record(e, 0) == LE_OK);
    const int len = longer ? 6400 : 640;
    ct_run(e, &c, &m, len, live);
    CHECK(e->tracks[0].record_pos == len);
    ct_send(e, &c, &m, 0xFA, 0);
    ct_run(e, &c, &m, 128, live + len);
    CHECK(ct_state(e, 0) ==
          (longer ? LE_TRACK_RECORDING : LE_TRACK_PLAYING));
    ct_run(e, &c, &m, ALL - len - 128, live + len + 128);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", dir);
    static unsigned char log[65536];
    const size_t bytes = read_binary_file_for_test(path, log, sizeof(log));
    int32_t take = -1;
    int records = 0, before = 0, ends = 0;
    size_t extra = 0;
    uint64_t at = 0;
    for (size_t i = 0; i < log_entry_count(bytes); ++i) {
      le_perf_log_entry entry;
      decode_log_entry_at(log, i, &entry);
      if (entry.cmd.code == LE_CMD_RECORD) {
        records++;
        extra = i;
        at = entry.frame;
        CHECK(entry.cmd.arg_i == 0);
      } else if (entry.cmd.code == LE_PLOG_RECORD_END) {
        ends++;
        before = records;
        take = entry.cmd.take.take_id;
        if (!longer) CHECK(entry.frame == at && at == (uint64_t)len);
      }
    }
    CHECK(ends == 1 && take > 0);
    CHECK(records == (longer ? 1 : 2) && before == records);
    if (!longer) {
      const le_lane* ln = &e->tracks[0].lanes[0];
      snprintf(path, sizeof(path), "%s/take.wav", dir);
      test_write_wav_mono(
          path, ln->pool[load_i32((_Atomic int32_t*)&ln->a_live)],
          load_i32((_Atomic int32_t*)&ln->a_len), 48000);
      char tracks[300];
      snprintf(tracks, sizeof(tracks),
               "{\"tracks\":[{\"channel\":0,\"volume\":1,\"lanes\":[{\"lane\":0,"
               "\"deferred\":false,\"takeId\":%d,\"pcmRef\":\"take.wav\"}]}]}",
               take);
      fade_finalize_manifest_both(dir,
        "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[]}", tracks);
      CHECK(le_perf_render_begin(e, dir) == LE_OK);
      test_wait_for_render(e, 5000);
      CHECK(test_read_wet_stem(dir, 0, stem, ALL) == ALL);
      /* From the frame it ended on, up to the Start's own move. */
      int bad = 0;
      for (int i = 0; i < len + 2560; ++i) {
        bad += fabsf(stem[i] - live[i]) >= 1e-4f;
      }
      CHECK(bad == 0);
      CHECK(fabsf(stem[len]) + fabsf(stem[len + 1]) > 0.0f);
      const size_t entry_bytes = (bytes - 12) / log_entry_count(bytes);
      const size_t cut = 12 + extra * entry_bytes;
      memmove(log + cut, log + cut + entry_bytes, bytes - cut - entry_bytes);
      snprintf(path, sizeof(path), "%s/events.log", dir);
      FILE* f = fopen(path, "wb");
      CHECK(f != NULL);
      if (f != NULL) {
        CHECK(fwrite(log, 1, bytes - entry_bytes, f) == bytes - entry_bytes);
        fclose(f);
      }
      CHECK(le_perf_render_begin(e, dir) == LE_OK);
      test_wait_for_render(e, 5000);
      CHECK(test_read_wet_stem(dir, 0, bare, ALL) == ALL);
      CHECK(stem[len] != 0.0f && bare[len] == 0.0f);
      bare[len] = stem[len];
      CHECK(memcmp(stem, bare, sizeof(stem)) == 0);
    }
    le_engine_destroy(e);
  }
}

/* In Free the click has no loop to follow: after a Start its beats are the
 * master's, as the loops' are, whether it was running or not. */
static void test_clock_transport_free_click(void) {
  printf("test_clock_transport_free_click\n");
  for (int running = 0; running < 2; ++running) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_FREE, 1, 192000, 120.0f, 0);
    CHECK(le_engine_set_track_volume(e, 0, 0.0f) == LE_OK);
    CHECK(le_engine_set_click_mode(e, LE_CLICK_PLAY_REC) == LE_OK);
    CHECK(le_engine_set_click_output(e, 1) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 31000, NULL);
    if (!running) CHECK(le_engine_stop_track(e, 0) == LE_OK);
    ct_run(e, &c, &m, 10000, NULL);
    (void)ct_start(e, &c, &m, 0xFA);
    static float click[40000];
    const int32_t at = e->tracks[0].free_clock.position;
    ct_run(e, &c, &m, 40000, click);
    CHECK(ct_peak(click, 1280) > 0.05f);
    int beat = 5000;
    while (beat < 40000 && fabsf(click[beat]) < 1e-5f) ++beat;
    CHECK(abs(at + beat - 24000) <= 2);
    /* A Start that sounds no click leaves nothing to a later one. */
    CHECK(le_engine_set_click_mode(e, LE_CLICK_REC) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    (void)ct_start(e, &c, &m, 0xFA);
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(e->click_free_lead == 0);
    le_engine_destroy(e);
  }
}

/* A track that kept its own speed through a tempo change plays from the
 * place the Stop kept with the others after a Continue. */
static void test_clock_transport_continue_attaches(void) {
  printf("test_clock_transport_continue_attaches\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 2, 96000, 120.0f, 4);
  cl_follow(e, -1, 0);
  cl_follow(e, 0, 1);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 240000, NULL);
  cl_retempo(&m, 124.0);
  ct_run(e, &c, &m, 480000, NULL);
  CHECK(e->tracks[1].head.origin != 0.0); /* off the song's clock */
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 1280, NULL);
  (void)ct_start(e, &c, &m, 0xFB);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(e->tracks[1].head.origin == 0.0); /* and on it again */
  le_engine_destroy(e);
}

/* In Sync a take the player ends keeps the length nearest what was played;
 * one the clock ends keeps all of it. */
static void test_clock_transport_sync_keeps_the_take(void) {
  printf("test_clock_transport_sync_keeps_the_take\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_SYNC, 2, 192000, 120.0f, 8);
  CHECK(le_engine_crown_primary(e, 0) == LE_OK);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 48000, NULL);
  CHECK(load_i32(&e->a_primary_track) == 0);
  CHECK(le_engine_record(e, 2) == LE_OK);
  /* It waits for the loop's top, then records 1.4 loops. */
  ct_run(e, &c, &m, 268800 + 192000 - e->clock.position, NULL);
  CHECK(ct_state(e, 2) == LE_TRACK_RECORDING);
  const int32_t from = e->tracks[2].record_start;
  const int32_t to = e->tracks[2].record_pos;
  const uint64_t base = e->frame_clock - (uint64_t)to;
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 25600, NULL);
  CHECK(ct_state(e, 2) == LE_TRACK_STOPPED);
  const int32_t len = load_i32(&e->tracks[2].lanes[0].a_len);
  CHECK(to - from > 192000 && len == 384000);
  const float* take = e->tracks[2].lanes[0].pool[
      load_i32(&e->tracks[2].lanes[0].a_live)];
  int bad = 0;
  for (int32_t i = from + 480; i < to - 480; ++i) {
    bad += take[i] != ct_in(base + (uint64_t)i);
  }
  CHECK(bad == 0);
  CHECK(mi_snapshot(e).clock_resume_mask == 3u);
  le_engine_destroy(e);
}

/* Song plays one section, Band its rhythm track and one; Free keeps each track's
 * own place. */
static void test_clock_transport_modes(void) {
  printf("test_clock_transport_modes\n");
  const int32_t modes[3] = {LE_LOOPER_MODE_SONG, LE_LOOPER_MODE_BAND,
                            LE_LOOPER_MODE_FREE};
  for (int i = 0; i < 3; ++i) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, modes[i], 3, 192000, 120.0f, 8);
    if (modes[i] == LE_LOOPER_MODE_BAND) {
      CHECK(le_engine_crown_primary(e, 0) == LE_OK);
    }
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 1280, NULL);
    const int shared = e->clock.length > 0;
    for (int t = 0; t < 3; ++t) {
      const int want = modes[i] == LE_LOOPER_MODE_BAND ? t != 1 : t == 2;
      if (ct_state(e, t) == LE_TRACK_PLAYING && !want) {
        CHECK(le_engine_stop_track(e, t) == LE_OK);
      }
    }
    ct_run(e, &c, &m, 1280, NULL);
    if (ct_state(e, 2) != LE_TRACK_PLAYING) {
      CHECK(le_engine_play(e, 2) == LE_OK);
      ct_run(e, &c, &m, 1280, NULL);
    }
    CHECK(ct_state(e, 2) == LE_TRACK_PLAYING);
    CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
    ct_run(e, &c, &m, 20000, NULL);
    const uint32_t set = modes[i] == LE_LOOPER_MODE_BAND ? 5u : 4u;
    const le_loop_clock* clock =
        shared ? &e->clock : &e->tracks[2].free_clock;
    const int32_t held = clock->position;
    const double left = ct_left(e, &m);
    ct_send(e, &c, &m, 0xFC, 0);
    ct_run(e, &c, &m, 5000, NULL);
    CHECK(mi_snapshot(e).clock_resume_mask == set);
    CHECK(clock->position == held);
    double bar = ct_start(e, &c, &m, 0xFB);
    for (int t = 0; t < 3; ++t) {
      CHECK((ct_state(e, t) == LE_TRACK_PLAYING) == ((set >> t) & 1u));
    }
    CHECK(fabs(clock->position - held - left - ct_since(e, &m, bar)) <= 2.0);
    ct_run(e, &c, &m, 5000, NULL);
    bar = ct_start(e, &c, &m, 0xFA);
    for (int t = 0; t < 3; ++t) {
      CHECK((ct_state(e, t) == LE_TRACK_PLAYING) ==
            (modes[i] == LE_LOOPER_MODE_FREE || ((set >> t) & 1u)));
    }
    CHECK(fabs(clock->position - ct_since(e, &m, bar)) <= 2.0);
    ct_send(e, &c, &m, 0xFC, 0);
    ct_send(e, &c, &m, 0xF2, 8);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(clock->position == 48000);
    le_engine_destroy(e);
  }
}

/* Band's rhythm tracks all play on a Start and a Continue, beside one
 * section; the track that times the rig may be a section (SEG-203). */
static void test_clock_transport_rhythm_tracks(void) {
  printf("test_clock_transport_rhythm_tracks\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_BAND, 4, 192000, 120.0f, 8);
  CHECK(le_engine_set_rhythm_tracks(e, 0x6u) == LE_OK); /* tracks 2 and 3 */
  CHECK(load_i32(&e->a_primary_track) == 0);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  for (int t = 0; t < 3; ++t) CHECK(le_engine_stop_track(e, t) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  if (ct_state(e, 3) != LE_TRACK_PLAYING) {
    CHECK(le_engine_play(e, 3) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
  }
  const uint8_t starts[2] = {0xFA, 0xFB};
  for (int i = 0; i < 2; ++i) {
    (void)ct_start(e, &c, &m, starts[i]);
    CHECK(ct_state(e, 0) == LE_TRACK_STOPPED);
    for (int t = 1; t < 4; ++t) CHECK(ct_state(e, t) == LE_TRACK_PLAYING);
    ct_run(e, &c, &m, 5000, NULL);
    ct_send(e, &c, &m, 0xFC, 0);
    ct_run(e, &c, &m, 5000, NULL);
    CHECK(mi_snapshot(e).clock_resume_mask == 0xEu);
  }
  le_engine_destroy(e);
}

/* A Once take restarted by Start plays one lap and stops. */
static void test_clock_transport_once(void) {
  printf("test_clock_transport_once\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 2, 192000, 120.0f, 8);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 50000, NULL);
  CHECK(le_engine_set_one_shot(e, 1, 1) == LE_OK);
  ct_run(e, &c, &m, 192000, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
  (void)ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(cl_index(e, 1) == (double)e->clock.position);
  ct_run(e, &c, &m, 50000, NULL); /* a Stop and a Continue in its lap */
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 1280, NULL);
  (void)ct_start(e, &c, &m, 0xFB);
  ct_run(e, &c, &m, 192000 - e->clock.position - 128, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  ct_run(e, &c, &m, 256, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  le_engine_destroy(e);
}

/* The stems of a performance with a Stop, a Continue mid-loop, a Start while
 * playing, a Start from stopped and a take recorded after it equal the live
 * output. */
static void test_clock_transport_render_matches_live(void) {
  printf("test_clock_transport_render_matches_live\n");
  enum { LEN = 48000, PART = 40000, PARTS = 6, ALL = PART * (PARTS + 1) };
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, LEN, 120.0f, 2);
  static float pcm[LEN];
  for (int i = 0; i < LEN; ++i) pcm[i] = ct_pcm(i);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 70000, NULL);
  const char* dir = render_test_dir("clock-transport");
  CHECK(perf_arm_dir_long(e, dir) == LE_OK);
  drain(e);
  static float live[ALL], first[ALL], second[ALL];
  const uint8_t bytes[PARTS] = {0, 0xFC, 0xFB, 0xFA, 0xFC, 0xFA};
  float jump = 0.0f;
  for (int i = 0; i < PARTS; ++i) {
    float* out = live + i * PART;
    if (bytes[i]) ct_send(e, &c, &m, bytes[i], 0);
    if (i == 2) {
      /* A player moves to another place: Stop, Song Position and Continue
       * together, its next pulse in the same block. */
      ct_run(e, &c, &m, 20000, out);
      int at = 20000;
      while (m.t0 + (double)m.next * m.period - cl_time(e, &m) > 6e5) {
        ct_run(e, &c, &m, 16, out + at);
        at += 16;
      }
      ct_run(e, &c, &m, 0, NULL);
      ct_send(e, &c, &m, 0xFC, 0);
      ct_send(e, &c, &m, 0xF2, 5);
      ct_send(e, &c, &m, 0xFB, 0);
      const int32_t before = e->clock.position;
      const int from = at;
      ct_run(e, &c, &m, PART - at, out + at);
      CHECK(abs(e->clock.position - before - (PART - at)) > 1000);
      for (int k = from - 1; k < from + 1500; ++k) {
        const float d = fabsf(out[k] - out[k - 1]);
        /* The imported ramp steps by 0.249 where it wraps. */
        if (d < 0.2f) jump = fmaxf(jump, d);
      }
      continue;
    }
    if (i < PARTS - 1) {
      ct_run(e, &c, &m, PART, out);
      continue;
    }
    ct_run(e, &c, &m, 10000, out);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 12000, out + 10000);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 2 * PART - 22000, out + 22000);
    CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  }
  CHECK(le_perf_disarm(e) == LE_OK);

  char path[700];
  snprintf(path, sizeof(path), "%s/events.log", dir);
  static unsigned char log[65536];
  const size_t bytes_read = read_binary_file_for_test(path, log, sizeof(log));
  int seen[3] = {0, 0, 0}, held = 0;
  int32_t take = -1;
  for (size_t i = 0; i < log_entry_count(bytes_read); ++i) {
    le_perf_log_entry entry;
    decode_log_entry_at(log, i, &entry);
    if (entry.cmd.code == LE_PLOG_CLOCK_TRANSPORT) {
      CHECK(entry.cmd.clock_transport_log.tracks == 1u);
      CHECK(entry.cmd.clock_transport_log.length == LEN);
      seen[entry.cmd.clock_transport_log.status - 0xFA]++;
    }
    held += entry.cmd.code == LE_PLOG_TRANSPORT_HELD;
    if (entry.cmd.code == LE_PLOG_RECORD_END && entry.cmd.take.channel == 1) {
      take = entry.cmd.take.take_id;
    }
  }
  CHECK(seen[0] == 2 && seen[1] == 2 && seen[2] == 3);
  CHECK(jump < 0.01f);
  CHECK(held == 0 && take > 0);

  snprintf(path, sizeof(path), "%s/track.wav", dir);
  test_write_wav_mono(path, pcm, LEN, 48000);
  const le_lane* ln = &e->tracks[1].lanes[0];
  CHECK(load_i32((_Atomic int32_t*)&ln->a_len) == LEN);
  snprintf(path, sizeof(path), "%s/take.wav", dir);
  test_write_wav_mono(path, ln->pool[load_i32((_Atomic int32_t*)&ln->a_live)],
                      LEN, 48000);
  char tracks[300];
  snprintf(tracks, sizeof(tracks),
           "{\"tracks\":[{\"channel\":1,\"volume\":1,\"lanes\":[{\"lane\":0,"
           "\"deferred\":false,\"takeId\":%d,\"pcmRef\":\"take.wav\"}]}]}",
           take);
  fade_finalize_manifest_both(dir,
    "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
    "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}",
    tracks);
  CHECK(le_perf_render_begin(e, dir) == LE_OK);
  test_wait_for_render(e, 5000);
  CHECK(test_read_wet_stem(dir, 0, first, ALL) == ALL);
  CHECK(test_read_wet_stem(dir, 1, second, ALL) == ALL);
  int bad = 0;
  for (int i = 0; i < ALL; ++i) {
    bad += fabsf(first[i] + second[i] - live[i]) >= 1e-4f;
  }
  CHECK(bad == 0);
  CHECK(ct_peak(second, ALL) > 0.1f);
  le_engine_destroy(e);
}

/* A Start moves a track that plays. While an overdub on it has not retired yet
 * (its undo copy drains), no log entry says where the overdub ends, so the log
 * says that the stem is lost (SEG-50). */
static void test_clock_transport_start_into_a_pass(void) {
  printf("test_clock_transport_start_into_a_pass\n");
  for (int early = 0; early < 2; ++early) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, CT_LEN, 120.0f, 32);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 70000, NULL);
    const char* dir = render_test_dir(early ? "clock-pass-early" : "clock-pass");
    CHECK(perf_arm_dir_long(e, dir) == LE_OK);
    drain(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 5000, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    if (!early) ct_run(e, &c, &m, 10000, NULL);
    const int32_t before = e->clock.position;
    ct_send(e, &c, &m, 0xFA, 0);
    for (int i = 0; i < 100 && e->clock.position >= before; ++i) {
      ct_run(e, &c, &m, 32, NULL);
    }
    CHECK(e->clock.position < before);
    CHECK(load_i32(&e->tracks[0].a_layer_in_flight) == early);
    ct_run(e, &c, &m, 10000, NULL);
    CHECK(!load_i32(&e->tracks[0].a_layer_in_flight));
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", dir);
    static unsigned char log[65536];
    const size_t n =
        log_entry_count(read_binary_file_for_test(path, log, sizeof(log)));
    int lost = 0;
    for (size_t i = 0; i < n; ++i) {
      le_perf_log_entry entry;
      decode_log_entry_at(log, i, &entry);
      lost += entry.cmd.code == LE_PLOG_SOURCE_TRANSPORT &&
              entry.cmd.restore_log.channel == 0 &&
              entry.cmd.restore_log.state == LE_TRACK_EMPTY;
    }
    CHECK((lost > 0) == early);
    le_engine_destroy(e);
  }
}

/* ---- Clock loss, and takes that wait for the clock (#1228 Part 5) ---- */

/* Runs with the master silent until the follower gives it up. Returns the
 * engine frame of the block that did. */
static uint64_t cx_lose(le_engine* e, mi_fake_capture* c, cl_master* m) {
  const uint32_t losses = mi_snapshot(e).clock_losses;
  m->period = 0.0;
  uint64_t at = e->frame_clock;
  for (int i = 0; i < 1000 && mi_snapshot(e).clock_losses == losses; ++i) {
    at = e->frame_clock;
    ct_run(e, c, m, 128, NULL);
  }
  CHECK(mi_snapshot(e).clock_losses == losses + 1u);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_LOST);
  return at;
}

/* The master sends again, from its next pulse 5 ms on. */
static void cx_return(le_engine* e, cl_master* m) {
  m->period = 60e9 / 120.0 / 24.0;
  m->t0 = cl_time(e, m) + 5e6 - (double)m->next * m->period;
}

static const float* cx_take(le_engine* e, int t) {
  return e->tracks[t].lanes[0].pool[load_i32(&e->tracks[t].lanes[0].a_live)];
}

/* A later take ends stopped with everything up to the loss, the rest of its
 * lap silent. What waited is cancelled. The loops play on or stop, and the
 * clock coming back starts nothing. */
static void test_clock_loss_multi(void) {
  printf("test_clock_loss_multi\n");
  for (int stop = 0; stop < 2; ++stop) {
    for (int follow = 0; follow < 2; ++follow) {
      mi_fake_capture c;
      le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 384000, 120.0f, 16);
      CHECK(le_engine_set_clock_sync(e, 0, follow, stop) == LE_OK);
      cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
      ct_run(e, &c, &m, 96000, NULL);
      CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
      CHECK(le_engine_record(e, 1) == LE_OK);
      ct_run(e, &c, &m, 48000, NULL);
      CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
      CHECK(le_push(e, LE_CMD_ARM, 2, 0.0f) == LE_OK);
      const int32_t from = e->tracks[1].record_start;
      const uint64_t base = e->frame_clock - (uint64_t)e->tracks[1].record_pos;
      const uint64_t lost = cx_lose(e, &c, &m);
      ct_run(e, &c, &m, 1280, NULL);
      CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
      CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 384000);
      const int32_t to = (int32_t)(lost - base);
      const float* take = cx_take(e, 1);
      int bad = 0;
      for (int32_t i = from + 480; i < to - 480; ++i) {
        bad += take[i] != ct_in(base + (uint64_t)i);
      }
      for (int32_t i = to; i < 384000; ++i) bad += take[i] != 0.0f;
      CHECK(bad == 0 && to > from + 55000);
      CHECK(!e->tracks[2].pending_record);
      CHECK(ct_state(e, 0) == (stop ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      le_snapshot s = mi_snapshot(e);
      CHECK(s.clock_resume_mask == (stop && follow ? 1u : 0u));
      CHECK(fabsf(s.tempo_bpm - 120.0f) < 0.05f);
      if (stop) CHECK((e->clock.position != 0) == follow);
      const int32_t held = e->clock.position;
      cx_return(e, &m);
      ct_run(e, &c, &m, 192000, NULL);
      CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
      CHECK(ct_state(e, 0) == (stop ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
      CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
      CHECK(ct_state(e, 2) == LE_TRACK_EMPTY);
      if (stop && follow) {
        const double bar = ct_start(e, &c, &m, 0xFB);
        CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
        CHECK(fabs(e->clock.position - held - ct_since(e, &m, bar) +
                   CT_LOUT) <= 2.0);
      }
      le_engine_destroy(e);
    }
  }
}

/* An overdub ends as a Stop ends it, its pass kept and undoable; a take its
 * player has already ended plays, as asked. */
static void test_clock_loss_overdub(void) {
  printf("test_clock_loss_overdub\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 2, 192000, 120.0f, 8);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(le_engine_record(e, 1) == LE_OK);
  ct_run(e, &c, &m, 24000, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_OVERDUBBING);
  const int32_t at = e->clock.position;
  (void)cx_lose(e, &c, &m);
  ct_run(e, &c, &m, 9600, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_STOPPED);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  const float dub = cx_take(e, 1)[at];
  CHECK(dub > ct_pcm(at) + 0.09f);
  CHECK(cx_take(e, 1)[at + 4000] > ct_pcm(at + 4000) + 0.09f);
  drain(e);
  CHECK(le_engine_undo(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(cx_take(e, 1)[at] == ct_pcm(at));
  CHECK(le_engine_redo(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(cx_take(e, 1)[at] == dub);
  le_engine_destroy(e);
}

/* A first take runs on to its bar line, as at a Stop, and is stopped there,
 * unless its player had ended it before the loss: then it plays. */
static void test_clock_loss_first_take(void) {
  printf("test_clock_loss_first_take\n");
  for (int ended = 0; ended < 3; ++ended) { /* 2: into an overdub */
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 105600, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    const uint64_t base = e->frame_clock - (uint64_t)e->tracks[0].record_pos;
    if (ended == 2) CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
    if (ended) CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    if (ended == 2) {
      CHECK(e->tracks[0].bar_end_state == LE_TRACK_OVERDUBBING + 1);
    }
    (void)cx_lose(e, &c, &m);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    ct_run(e, &c, &m, 96000, NULL);
    CHECK(ct_state(e, 0) ==
          (ended == 1 ? LE_TRACK_PLAYING : LE_TRACK_STOPPED));
    CHECK(e->clock.length == 192000);
    int bad = 0;
    for (int32_t i = 480; i < 192000; ++i) {
      bad += cx_take(e, 0)[i] != ct_in(base + (uint64_t)i);
    }
    CHECK(bad == 0);
    le_engine_destroy(e);
  }
  /* The same while a press's seam is still being recorded. */
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_FREE, 0, 0, 120.0f, 0);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 48000, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 128, NULL);
  CHECK(e->tracks[0].xfade_capture > 0);
  CHECK(le_midi_sink_mark_lost(&c.sink) == 1);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_LOST);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  le_engine_destroy(e);
}

/* A take that Auto loop detection (SEG-226) runs on to its beat line, ended
 * into playback: with Keep playing it plays from the line, else it ends
 * stopped there. No frame is lost either way. Detection does not begin under
 * an external source, so the take only gets here when the source was picked
 * after the press; the test sets the line itself. */
static void test_clock_loss_snapped_take(void) {
  printf("test_clock_loss_snapped_take\n");
  for (int kind = 0; kind < 3; ++kind) { /* 1: Stop loops, 2: into overdub */
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    CHECK(le_engine_set_clock_sync(e, 0, 1, kind == 1) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 88000, NULL);
    le_track* t = &e->tracks[0];
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    const uint64_t base = e->frame_clock - (uint64_t)t->record_pos;
    t->snap_press = t->record_pos;
    t->snap_cut = t->snap_end = 96000;
    t->snap_end_state = kind == 2 ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING;
    CHECK(le_midi_sink_mark_lost(&c.sink) == 1);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_LOST);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    m.period = 0.0;
    ct_run(e, &c, &m, 24000, NULL);
    CHECK(ct_state(e, 0) ==
          (kind == 0 ? LE_TRACK_PLAYING : LE_TRACK_STOPPED));
    CHECK(e->clock.length == 96000);
    int bad = 0;
    for (int32_t i = 480; i < 96000; ++i) {
      bad += cx_take(e, 0)[i] != ct_in(base + (uint64_t)i);
    }
    CHECK(bad == 0);
    le_engine_destroy(e);
  }
}

/* With Keep playing, an end the player queued on the loop's top comes there,
 * and the take plays, in rec/dub too: a later take in Multi plays after its
 * press (SEG-317). With Stop loops it ends at the loss. */
static void test_clock_loss_queued_end(void) {
  printf("test_clock_loss_queued_end\n");
  for (int kind = 0; kind < 5; ++kind) {
    const int into_dub = kind == 4;
    const int stop = kind & 1, dub = kind >> 1 == 1;
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1 + dub, 96000, 120.0f, 4);
    CHECK(le_engine_set_clock_sync(e, 0, 0, kind & 1) == LE_OK);
    CHECK(timing_gate(e, 1) == LE_OK);
    CHECK(le_engine_set_rec_dub(e, into_dub) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_engine_record(e, 1) == LE_OK);
    while (ct_state(e, 1) != LE_TRACK_RECORDING &&
           ct_state(e, 1) != LE_TRACK_OVERDUBBING) {
      ct_run(e, &c, &m, 128, NULL);
    }
    ct_run(e, &c, &m, 24000, NULL);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(e->tracks[1].pending_record);
    (void)cx_lose(e, &c, &m);
    CHECK((ct_state(e, 1) == LE_TRACK_STOPPED) == stop);
    ct_run(e, &c, &m, 96000, NULL);
    CHECK(ct_state(e, 1) == (stop ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
    CHECK(!e->tracks[1].pending_record);
    CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 96000);
    le_engine_destroy(e);
  }
}

/* A Start behind a loss in one block is the returned clock's: it stands. */
static void test_clock_loss_then_start(void) {
  printf("test_clock_loss_then_start\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_engine_detach_midi_input(e, 0) == LE_OK);
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
  const double bar = ct_start(e, &c, &m, 0xFA);
  CHECK(mi_snapshot(e).clock_losses == 1u);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
  le_engine_destroy(e);
}

/* A master that sends no clock while stopped starts again just before the
 * silence would be a loss: the Start stands. */
static void test_clock_loss_not_after_start(void) {
  printf("test_clock_loss_not_after_start\n");
  for (int stop = 0; stop < 2; ++stop) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    if (stop) ct_send(e, &c, &m, 0xFC, 0);
    if (!stop) CHECK(le_engine_stop_track(e, 0) == LE_OK);
    const double last = m.t0 + (double)(m.next - 1) * m.period;
    m.period = 0.0;
    while (cl_time(e, &m) < last + 244e6) ct_run(e, &c, &m, 64, NULL);
    CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
    ct_send(e, &c, &m, 0xFA, 0);
    m.period = 60e9 / 120.0 / 24.0;
    m.t0 = cl_time(e, &m) + 15e6 - (double)m.next * m.period;
    const double bar = (double)m.next;
    ct_run(e, &c, &m, 4800, NULL);
    CHECK(mi_snapshot(e).clock_losses == 0u);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(fabs(e->clock.position - ct_since(e, &m, bar)) <= 2.0);
    le_engine_destroy(e);
  }
}

/* Where four loops do not fit, a Sync take ends by itself at two and goes on
 * as an overdub, so no ending finds more than the loop can hold. Before that a
 * take the clock ends keeps all of it, however it ends. */
static void test_clock_endings_keep_the_take(void) {
  printf("test_clock_endings_keep_the_take\n");
  enum { STOP, START, CONTINUE, LOSS, PRESS, ENDINGS, LEN = 384000 };
  for (int end = 0; end < ENDINGS; ++end) {
    for (int full = end == PRESS; full < 2; ++full) {
      mi_fake_capture c;
      le_engine* e = ct_rig(&c, LE_LOOPER_MODE_SYNC, 1, LEN, 120.0f, 16);
      CHECK(le_engine_crown_primary(e, 0) == LE_OK);
      cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
      ct_run(e, &c, &m, 48000, NULL);
      CHECK(le_engine_record(e, 2) == LE_OK);
      ct_run(e, &c, &m, LEN - e->clock.position, NULL);
      ct_run(e, &c, &m, 537600, NULL); /* 1.4 loops */
      CHECK(ct_state(e, 2) == LE_TRACK_RECORDING);
      CHECK(e->tracks[2].record_start == 0);
      const uint64_t base = e->frame_clock - (uint64_t)e->tracks[2].record_pos;
      if (full) {
        ct_run(e, &c, &m, 322400, NULL);
        CHECK(ct_state(e, 2) == LE_TRACK_OVERDUBBING);
      }
      /* The source stays while the track captures. */
      CHECK(le_engine_set_clock_sync(e, -1, 1, 0) != LE_OK ||
            (ct_run(e, &c, &m, 128, NULL),
             mi_snapshot(e).clock_result == LE_ERR_SYNC_LOCKED));
      uint64_t to = e->frame_clock;
      if (end == STOP) ct_send(e, &c, &m, 0xFC, 0);
      if (end == START) (void)ct_start(e, &c, &m, 0xFA);
      if (end == CONTINUE) (void)ct_start(e, &c, &m, 0xFB);
      if (end == LOSS) to = cx_lose(e, &c, &m);
      if (end == PRESS) CHECK(le_engine_record(e, 2) == LE_OK);
      ct_run(e, &c, &m, 25600, NULL);
      CHECK(ct_state(e, 2) == (end == STOP || end == LOSS ? LE_TRACK_STOPPED
                                                          : LE_TRACK_PLAYING));
      CHECK(load_i32(&e->tracks[2].lanes[0].a_len) == 2 * LEN);
      const float* take = cx_take(e, 2);
      const int32_t played = (int32_t)(to - base);
      int bad = 0;
      if (full) {
        const int32_t over = played - 2 * LEN;
        CHECK(over > 80000);
        for (int32_t i = 480; i < over - 480; ++i) {
          bad += fabsf(take[i] - ct_in(base + (uint64_t)i) -
                       ct_in(base + (uint64_t)(2 * LEN + i))) > 1e-5f;
        }
        for (int32_t i = over + 30000; i < 2 * LEN - 480; ++i) {
          bad += take[i] != ct_in(base + (uint64_t)i);
        }
      } else {
        for (int32_t i = 480; i < played - 480; ++i) {
          bad += take[i] != ct_in(base + (uint64_t)i);
        }
      }
      printf("  ending %d full %d: %d wrong of %d\n", end, full, bad, played);
      CHECK(bad == 0);
      le_engine_destroy(e);
    }
  }
}

/* A count-in stops with the clock, and its take never comes. */
static void test_clock_loss_count_in(void) {
  printf("test_clock_loss_count_in\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(record_start_count(e, 2) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->count_in_total > 0);
  (void)cx_lose(e, &c, &m);
  CHECK(e->count_in_total == 0 && mi_snapshot(e).counting_in == 0);
  cx_return(e, &m);
  ct_run(e, &c, &m, 300000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_EMPTY);
  le_engine_destroy(e);
}

/* The loss is a fact of the performance, and its stems match what played. */
static void test_clock_loss_render_matches_live(void) {
  printf("test_clock_loss_render_matches_live\n");
  enum { LEN = 48000, ALL = 140000 };
  for (int stop = 0; stop < 2; ++stop) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, LEN, 120.0f, 2);
    CHECK(le_engine_set_clock_sync(e, 0, 1, stop) == LE_OK);
    static float pcm[LEN], live[ALL], stem[ALL];
    for (int i = 0; i < LEN; ++i) pcm[i] = ct_pcm(i);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 70000, NULL);
    const char* dir = render_test_dir(stop ? "clock-loss-stop" : "clock-loss");
    CHECK(perf_arm_dir_long(e, dir) == LE_OK);
    drain(e);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 30000, live);
    CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
    m.period = 0.0;
    ct_run(e, &c, &m, ALL - 30000, live + 30000);
    CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_LOST);
    CHECK(le_perf_disarm(e) == LE_OK);
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", dir);
    static unsigned char log[65536];
    const size_t bytes = read_binary_file_for_test(path, log, sizeof(log));
    int seen = 0;
    for (size_t i = 0; i < log_entry_count(bytes); ++i) {
      le_perf_log_entry entry;
      decode_log_entry_at(log, i, &entry);
      if (entry.cmd.code != LE_PLOG_CLOCK_LOST) continue;
      seen++;
      CHECK(entry.cmd.clock_lost_log.policy == stop);
      CHECK(entry.cmd.clock_lost_log.takes == 2u);
      CHECK(entry.cmd.clock_lost_log.stopped == (stop ? 1u : 0u));
      CHECK(entry.cmd.clock_lost_log.cut_frames == 0u);
      CHECK(entry.frame >= 41000 && entry.frame <= 43000);
    }
    CHECK(seen == 1);
    snprintf(path, sizeof(path), "%s/track.wav", dir);
    test_write_wav_mono(path, pcm, LEN, 48000);
    fade_finalize_manifest(dir,
      "{\"followOutput\":false,\"captureMask\":1,\"tracks\":[{\"channel\":0,\"volume\":1,"
      "\"lanes\":[{\"lane\":0,\"deferred\":false,\"pcmRef\":\"track.wav\"}]}]}");
    CHECK(le_perf_render_begin(e, dir) == LE_OK);
    test_wait_for_render(e, 5000);
    CHECK(test_read_wet_stem(dir, 0, stem, ALL) == ALL);
    int bad = 0;
    for (int i = 0; i < ALL; ++i) bad += fabsf(stem[i] - live[i]) >= 1e-4f;
    CHECK(bad == 0);
    CHECK((ct_peak(live + 100000, 40000) > 0.1f) == !stop);
    le_engine_destroy(e);
  }
}

/* Record on an empty track with no clock waits for it, whatever the input
 * plays and whatever starts takes otherwise. A second press takes it back,
 * and a press on another track takes its place. */
static void test_clock_arm_waits(void) {
  printf("test_clock_arm_waits\n");
  for (int start = -1; start < 2; ++start) { /* Sound, at once, count-in */
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
    CHECK((start < 0 ? record_start_sound(e, 1)
                     : record_start_count(e, start)) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    m.period = 0.0;
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 24000, NULL); /* a loud input all along */
    le_snapshot s = mi_snapshot(e);
    CHECK(ct_state(e, 0) == LE_TRACK_EMPTY && s.counting_in == 0);
    CHECK(s.tracks[0].pending && s.tracks[0].pending_trigger == LE_ARM_CLOCK);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(!mi_snapshot(e).tracks[0].pending);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    CHECK(le_engine_record(e, 2) == LE_OK);
    ct_run(e, &c, &m, 128, NULL);
    s = mi_snapshot(e);
    CHECK(!s.tracks[0].pending && s.tracks[2].pending);
    cx_return(e, &m);
    int blocks = 0;
    while (mi_snapshot(e).clock_state != LE_CLOCK_STATE_SYNCED &&
           ++blocks < 1000) {
      CHECK(ct_state(e, 2) == LE_TRACK_EMPTY);
      ct_run(e, &c, &m, 128, NULL);
    }
    CHECK(ct_state(e, 2) == LE_TRACK_RECORDING);
    CHECK(e->tracks[2].record_pos == 128);
    CHECK(ct_state(e, 0) == LE_TRACK_EMPTY);
    ct_run(e, &c, &m, 90000, NULL);
    CHECK(le_engine_record(e, 2) == LE_OK);
    ct_run(e, &c, &m, 20000, NULL);
    CHECK(ct_state(e, 2) == LE_TRACK_PLAYING && e->clock.length == 96000);
    le_engine_destroy(e);
  }
}

/* With Follow Play/Stop on it waits for the Start or Continue, not for the
 * clock, and begins on its downbeat. A Stop takes it back. */
static void test_clock_arm_follows_start(void) {
  printf("test_clock_arm_follows_start\n");
  for (int status = 0xFA; status <= 0xFC; ++status) {
    for (int loops = 0; loops < 2; ++loops) {
      mi_fake_capture c;
      le_engine* e =
          ct_rig(&c, LE_LOOPER_MODE_MULTI, loops, 192000, 120.0f, 8);
      cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
      if (loops) {
        ct_run(e, &c, &m, 50000, NULL);
        ct_send(e, &c, &m, 0xFC, 0);
      }
      m.period = 0.0;
      ct_run(e, &c, &m, 24000, NULL);
      CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
      int32_t held = e->clock.position;
      CHECK(le_engine_record(e, 1) == LE_OK);
      ct_run(e, &c, &m, 1280, NULL);
      CHECK(mi_snapshot(e).tracks[1].pending);
      /* The loops' place is kept beside it. */
      CHECK(mi_snapshot(e).clock_resume_mask == (loops ? 1u : 0u));
      CHECK(e->clock.position == held);
      cx_return(e, &m);
      ct_run(e, &c, &m, 60000, NULL);
      CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
      CHECK(ct_state(e, 1) == LE_TRACK_EMPTY);
      if (status == 0xFC) {
        ct_send(e, &c, &m, 0xFC, 0);
        ct_run(e, &c, &m, 1280, NULL);
        CHECK(!mi_snapshot(e).tracks[1].pending);
        CHECK(!e->armed[1]); /* nothing waits for it any more */
        CHECK(le_engine_set_clock_sync(e, -1, 1, 0) == LE_OK);
        CHECK(le_engine_set_clock_sync(e, 0, 1, 0) == LE_OK);
        ct_run(e, &c, &m, 60000, NULL);
        (void)ct_start(e, &c, &m, 0xFA);
        CHECK(ct_state(e, 1) == LE_TRACK_EMPTY);
        le_engine_destroy(e);
        continue;
      }
      if (loops) { /* a Song Position still places them */
        ct_send(e, &c, &m, 0xF2, 4);
        ct_run(e, &c, &m, 128, NULL);
        CHECK(e->clock.position == 24000);
        CHECK(mi_snapshot(e).clock_spp_refused == 0u);
        held = 24000;
      }
      const int32_t song = loops && status == 0xFB ? held : 0;
      const double bar = ct_start(e, &c, &m, (uint8_t)status);
      CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
      if (loops) CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
      if (loops && status == 0xFB) {
        CHECK(e->clock.position >= song && e->clock.position < song + 3000);
      } else {
        CHECK(fabs((loops ? e->clock.position : e->tracks[1].record_pos) -
                   ct_since(e, &m, bar)) <= 2.0);
      }
      CHECK(e->tracks[1].record_pos - e->tracks[1].record_start <= 128);
      le_engine_destroy(e);
    }
  }
}

/* A Start while the follower still measures the clock begins it, and one
 * pressed then does not wait for another. */
static void test_clock_arm_before_synced(void) {
  printf("test_clock_arm_before_synced\n");
  for (int late = 0; late < 2; ++late) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    m.period = 0.0;
    ct_run(e, &c, &m, 1280, NULL);
    if (!late) CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    cx_return(e, &m);
    (void)ct_start(e, &c, &m, 0xFA);
    CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
    if (late) {
      CHECK(le_engine_record(e, 1) == LE_OK);
      ct_run(e, &c, &m, 128, NULL);
      CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
    }
    CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    le_engine_destroy(e);
  }
}

/* Loops play on after a loss. A take armed then begins as the clock is
 * Synced: at once, on the loop's top with Quantize or in Sync, and in Song
 * after the sounding section. Until then it does not hold the loops off a
 * new tempo. */
static void test_clock_arm_beside_loops(void) {
  printf("test_clock_arm_beside_loops\n");
  for (int run = 0; run < 7; ++run) { /* at once, Quantize, Sync, Song */
    const int again = run > 3, kind = again ? run - 3 : run;
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, kind == 2   ? LE_LOOPER_MODE_SYNC
                              : kind == 3 ? LE_LOOPER_MODE_SONG
                                          : LE_LOOPER_MODE_MULTI,
                          1, 192000, 120.0f, 8);
    CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
    if (kind == 1) CHECK(timing_gate(e, 1) == LE_OK);
    if (kind == 2) CHECK(le_engine_crown_primary(e, 0) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 48000, NULL);
    (void)cx_lose(e, &c, &m);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 192000, NULL); /* a loop's top goes by */
    CHECK(mi_snapshot(e).tracks[1].pending_trigger == LE_ARM_CLOCK);
    const le_loop_clock* clock =
        kind == 3 ? &e->tracks[0].free_clock : &e->clock;
    while (clock->position < 40000 || clock->position > 60000) {
      ct_run(e, &c, &m, 128, NULL);
    }
    cx_return(e, &m);
    while (mi_snapshot(e).clock_state != LE_CLOCK_STATE_SYNCED) {
      ct_run(e, &c, &m, 128, NULL);
    }
    CHECK((ct_state(e, 1) == LE_TRACK_RECORDING) == (kind == 0));
    if (kind != 0) {
      CHECK(mi_snapshot(e).tracks[1].pending_trigger == (kind == 3 ? 3 : 0));
      if (again) { /* a second press still takes it back */
        CHECK(le_engine_record(e, 1) == LE_OK);
        ct_run(e, &c, &m, 192000, NULL);
        CHECK(ct_state(e, 1) == LE_TRACK_EMPTY);
        CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
        le_engine_destroy(e);
        continue;
      }
      ct_run(e, &c, &m, 192000 - clock->position + 128, NULL);
      CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
      if (kind != 3) CHECK(e->tracks[1].record_start == 0);
      CHECK((ct_state(e, 0) == LE_TRACK_PLAYING) == (kind != 3));
    }
    le_engine_destroy(e);
  }
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  m.period = 0.0;
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_engine_record(e, 1) == LE_OK);
  m = cl_master_at(e, 126.0, 0.0, 0.0);
  ct_run(e, &c, &m, 192000, NULL);
  CHECK(mi_snapshot(e).tracks[1].pending);
  CHECK(fabsf(mi_snapshot(e).tempo_bpm - 126.0f) < 0.05f);
  (void)ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
  le_engine_destroy(e);
}

/* A press on an arm of another kind takes that one back, also once the clock
 * is away; and one that lands as the clock is back lets the held place go, as
 * any Record does. */
static void test_clock_arm_other_presses(void) {
  printf("test_clock_arm_other_presses\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  CHECK(record_start_sound(e, 1) == LE_OK);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  ct_send(e, &c, &m, 0xFC, 0);
  for (int i = 0; i < 200; ++i) { /* the master has stopped its clock too */
    if (i == 40) CHECK(le_engine_record(e, 0) == LE_OK); /* waits for sound */
    static const float quiet[128];
    float out[128];
    ec_now_ns = (uint64_t)llround(cl_time(e, &m));
    le_engine_process(e, out, quiet, 128);
  }
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_WAITING);
  CHECK(mi_snapshot(e).tracks[0].pending_trigger == 1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  m.period = 0.0;
  ct_run(e, &c, &m, 9600, NULL);
  CHECK(!mi_snapshot(e).tracks[0].pending);
  CHECK(ct_state(e, 0) == LE_TRACK_EMPTY);
  le_engine_destroy(e);

  e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
  m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  ct_send(e, &c, &m, 0xFC, 0);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->clock.position > 50000);
  CHECK(mi_snapshot(e).clock_state == LE_CLOCK_STATE_SYNCED);
  CHECK(le_push(e, LE_CMD_ARM, 1, (float)LE_ARM_CLOCK) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_RECORDING);
  CHECK(e->clock.position == 1280 && e->tracks[1].record_start == 0);
  CHECK(mi_snapshot(e).clock_resume_mask == 0u);
  le_engine_destroy(e);
}

/* A press that starts an overdub takes the place of the take that waits for
 * the clock, at once, on the loop's grid or behind a count-in: the Start then
 * finds the overdub alone and no take after it. A press that ends a take or
 * an overdub, or one that is refused, leaves the wait. */
static void test_clock_arm_overdub_press(void) {
  printf("test_clock_arm_overdub_press\n");
  for (int kind = 0; kind < 3; ++kind) { /* 1: quantized, 2: count-in */
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    m.period = 0.0;
    if (kind == 1) CHECK(timing_gate(e, 1) == LE_OK);
    if (kind == 2) {
      CHECK(record_start_count(e, 1) == LE_OK);
      CHECK(le_engine_stop_track(e, 0) == LE_OK);
    }
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(le_engine_record(e, 1) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(mi_snapshot(e).tracks[1].pending_trigger == LE_ARM_CLOCK);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(!mi_snapshot(e).tracks[1].pending);
    CHECK((ct_state(e, 0) == LE_TRACK_OVERDUBBING) == (kind == 0));
    if (kind == 1) CHECK(e->tracks[0].pending_record);
    if (kind == 2) CHECK(e->count_in_total > 0);
    cx_return(e, &m);
    (void)ct_start(e, &c, &m, 0xFA);
    ct_run(e, &c, &m, 9600, NULL);
    CHECK(ct_state(e, 1) == LE_TRACK_EMPTY);
    /* The track is free again on the control side. */
    (void)mi_snapshot(e);
    CHECK(!e->armed[1]);
    le_engine_destroy(e);
  }
  /* The last press wins: a take that waits since after an overdub's press is
   * still there once that overdub begins, on the loop's top. */
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  m.period = 0.0;
  CHECK(timing_gate(e, 1) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->tracks[0].pending_record);
  CHECK(le_push(e, LE_CMD_ARM, 1, (float)LE_ARM_CLOCK) == LE_OK);
  ct_run(e, &c, &m, 192000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(mi_snapshot(e).tracks[1].pending_trigger == LE_ARM_CLOCK);
  le_engine_destroy(e);
  /* Ends: an overdub under way when the take is armed, then ended. */
  e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 2, 192000, 120.0f, 8);
  m = cl_master_at(e, 120.0, 0.0, 0.0);
  m.period = 0.0;
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(le_engine_record(e, 2) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(mi_snapshot(e).tracks[2].pending_trigger == LE_ARM_CLOCK);
  CHECK(ct_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(mi_snapshot(e).tracks[2].pending_trigger == LE_ARM_CLOCK);
  /* An end that waits for the grid. */
  CHECK(le_push(e, LE_CMD_RECORD, 0, 0.0f) == LE_OK);
  CHECK(le_push(e, LE_CMD_ARM, 2, (float)LE_ARM_CLOCK) == LE_OK);
  CHECK(le_push(e, LE_CMD_ARM, 0, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_OVERDUBBING);
  CHECK(e->tracks[0].pending_record);
  CHECK(mi_snapshot(e).tracks[2].pending_trigger == LE_ARM_CLOCK);
  ct_run(e, &c, &m, 192000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  CHECK(mi_snapshot(e).tracks[2].pending_trigger == LE_ARM_CLOCK);
  /* Refused by the callback: the track plays in reverse. */
  e->tracks[1].head.reversed = 1;
  CHECK(le_push(e, LE_CMD_RECORD, 1, 0.0f) == LE_OK);
  CHECK(le_push(e, LE_CMD_ARM, 1, 0.0f) == LE_OK);
  CHECK(le_push(e, LE_CMD_DISARM, 1, 0.0f) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(ct_state(e, 1) == LE_TRACK_PLAYING);
  CHECK(mi_snapshot(e).tracks[2].pending_trigger == LE_ARM_CLOCK);
  le_engine_destroy(e);
}

/* A first take that began before the master's tempo was known gets its bars
 * from that tempo, whichever way it began. */
static void test_clock_arm_takes_tempo(void) {
  printf("test_clock_arm_takes_tempo\n");
  for (int kind = 0; kind < 3; ++kind) {
    const int follow = kind == 1, bars = kind == 2; /* a fixed bar */
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 100.0f, 0);
    CHECK(le_engine_set_clock_sync(e, 0, follow, 0) == LE_OK);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    m.period = 0.0;
    if (bars) {
      CHECK(le_engine_set_click_mode(e, LE_CLICK_REC) == LE_OK);
      CHECK(le_engine_set_track_length_preset(e, 0, 1) == LE_OK);
    }
    ct_run(e, &c, &m, 1280, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    cx_return(e, &m);
    if (follow) (void)ct_start(e, &c, &m, 0xFA);
    while (ct_state(e, 0) == LE_TRACK_EMPTY) ct_run(e, &c, &m, 128, NULL);
    CHECK(fabsf(mi_snapshot(e).tempo_bpm - 100.0f) < 0.01f);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
    CHECK(fabsf(mi_snapshot(e).tempo_bpm - 120.0f) < 0.05f);
    if (!bars) CHECK(le_engine_record(e, 0) == LE_OK);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(ct_state(e, 0) ==
          (bars ? LE_TRACK_OVERDUBBING : LE_TRACK_PLAYING));
    CHECK(abs(e->clock.length - 96000) <= 40);
    le_engine_destroy(e);
  }
}

/* Only the first tempo reaches a take that is recording: its length is
 * counted in the bars it began with, whatever the master does then. */
static void test_clock_arm_keeps_first_tempo(void) {
  printf("test_clock_arm_keeps_first_tempo\n");
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 100.0f, 0);
  CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  m.period = 0.0;
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  cx_return(e, &m);
  while (ct_state(e, 0) == LE_TRACK_EMPTY) ct_run(e, &c, &m, 128, NULL);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(fabsf(mi_snapshot(e).tempo_bpm - 120.0f) < 0.05f);
  cl_retempo(&m, 126.0);
  ct_run(e, &c, &m, 240000, NULL);
  CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
  CHECK(fabsf(mi_snapshot(e).clock_bpm - 126.0f) < 0.1f);
  CHECK(fabsf(mi_snapshot(e).tempo_bpm - 120.0f) < 0.05f);
  le_engine_destroy(e);
}

/* Several armed tracks at a Start: one can record, the last armed. None
 * leaves a loop of a frame behind. */
static void test_clock_arm_one_records(void) {
  printf("test_clock_arm_one_records\n");
  for (int last = 0; last < 2; ++last) {
    mi_fake_capture c;
    le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
    cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
    ct_run(e, &c, &m, 60000, NULL);
    CHECK(le_push(e, LE_CMD_ARM, 1 - last, 0.0f) == LE_OK);
    CHECK(le_push(e, LE_CMD_ARM, last, 0.0f) == LE_OK);
    ct_run(e, &c, &m, 1280, NULL);
    (void)ct_start(e, &c, &m, 0xFA);
    CHECK(ct_state(e, last) == LE_TRACK_RECORDING);
    CHECK(ct_state(e, 1 - last) == LE_TRACK_EMPTY);
    CHECK(!e->tracks[1 - last].pending_record);
    CHECK(e->clock.length == 0);
    le_engine_destroy(e);
  }
  /* A count-in the Start ends has the take. */
  mi_fake_capture c;
  le_engine* e = ct_rig(&c, LE_LOOPER_MODE_MULTI, 0, 0, 120.0f, 0);
  cl_master m = cl_master_at(e, 120.0, 0.0, 0.0);
  ct_run(e, &c, &m, 60000, NULL);
  CHECK(record_start_count(e, 2) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ct_run(e, &c, &m, 1280, NULL);
  CHECK(e->count_in_total > 0);
  CHECK(le_push(e, LE_CMD_ARM, 1, 0.0f) == LE_OK);
  (void)ct_start(e, &c, &m, 0xFA);
  CHECK(ct_state(e, 0) == LE_TRACK_RECORDING);
  CHECK(ct_state(e, 1) == LE_TRACK_EMPTY && !e->tracks[1].pending_record);
  CHECK(e->clock.length == 0);
  le_engine_destroy(e);
}
