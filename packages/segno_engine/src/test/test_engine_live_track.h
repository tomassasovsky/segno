/* SEG-125: the live input through a track's own chain
 * (le_engine_set_track_monitor_through, engine_live.h).
 *
 * The level tests feed a constant, so every path has a level of its own: the
 * input's ordinary path LT_ORD, and a track's, whose chain passes a constant
 * unchanged, half of it (its volume is 0.5). A jump between frames larger
 * than a fade's step is a click. */

#define LT_SR 48000
#define LT_LOOP 9600
#define LT_FADE (LT_SR / 100)
#define LT_ORD 0.2f
#define LT_THROUGH 0.1f
#define LT_MAX (LT_SR * 4)

typedef struct lt {
  le_engine* e;
  int32_t block;
  int32_t n;     /* frames in out */
  float in[2];   /* the constant each input holds */
  float* signal; /* input 0 instead, by frame, when not NULL */
  float out[2 * LT_MAX];
} lt;

static void lt_run(lt* x, int32_t frames) {
  static float in[2 * 1024];
  while (frames > 0) {
    const int32_t n = frames < x->block ? frames : x->block;
    CHECK(x->n + n <= LT_MAX);
    if (x->n + n > LT_MAX) return;
    for (int32_t i = 0; i < n; ++i) {
      in[2 * i] = x->signal != NULL ? x->signal[x->n + i] : x->in[0];
      in[2 * i + 1] = x->in[1];
    }
    le_engine_process(x->e, x->out + 2 * x->n, in, (uint32_t)n);
    x->n += n;
    frames -= n;
  }
}

/* A tremolo at depth 0, so it passes every sample as it is. */
static const int32_t lt_flat[] = {LE_FX_TREMOLO};

/* The track chain: [kinds] at their defaults, [pre] of them Pre. */
static void lt_chain(lt* x, int32_t ch, const int32_t* kinds, int32_t n,
                     int32_t pre, int on) {
  static uint32_t rev = 1;
  le_fx_recipe r;
  tj_recipe(&r, kinds, n, 9000u + 10u * (uint64_t)ch);
  r.pre_count = pre;
  r.enabled = on;
  if (kinds == lt_flat) r.params[0][1] = 0.0f; /* depth 0: unity */
  CHECK(le_engine_set_fx_recipe(x->e, LE_FX_OWNER_TRACK, ch, 0, ++rev, &r) ==
        LE_OK);
  drain(x->e);
}

/* A delay a quarter of a loop long that repeats at [feedback]. */
static void lt_delay(lt* x, int32_t ch, int32_t pre, float feedback) {
  static const int32_t kinds[] = {LE_FX_DELAY};
  lt_chain(x, ch, kinds, 1, pre, 1);
  CHECK(le_engine_set_track_fx_param(x->e, ch, 0, 0, 0.05f) == LE_OK);
  CHECK(le_engine_set_track_fx_param(x->e, ch, 0, 1, feedback) == LE_OK);
  CHECK(le_engine_set_track_fx_param(x->e, ch, 0, 2, 0.5f) == LE_OK);
}

/* Two inputs monitored, tracks 0 and 1 recording input 0 through a chain
 * that passes a constant, at half volume. */
static lt* lt_new(int32_t block, int32_t workers) {
  static lt x;
  memset(&x, 0, sizeof(x));
  x.block = block;
  x.in[0] = LT_ORD;
  x.e = le_engine_create();
  CHECK(le_engine_configure(x.e, LT_SR, 2, 2, LT_SR) == LE_OK);
  CHECK(le_engine_set_fx_workers(x.e, workers, NULL) == LE_OK);
  for (int32_t c = 0; c < 2; ++c) {
    CHECK(le_engine_set_monitor_input(x.e, c, 1) == LE_OK);
    CHECK(le_engine_set_monitor_input_output(x.e, c, 0x3) == LE_OK);
    CHECK(le_engine_set_lane_input(x.e, c, 0, 0) == LE_OK);
    CHECK(le_engine_set_lane_output(x.e, c, 0, 0x3) == LE_OK);
    lt_chain(&x, c, lt_flat, 1, 0, 1);
    CHECK(le_engine_set_track_volume(x.e, c, 0.5f) == LE_OK);
  }
  drain(x.e);
  return &x;
}

static void lt_free(lt* x) { le_engine_destroy(x->e); }

static void lt_mode(lt* x, int32_t ch, int32_t mode) {
  CHECK(le_engine_set_track_monitor_through(x->e, ch, mode) == LE_OK);
}

static void lt_arm(lt* x, int32_t ch) {
  CHECK(le_engine_set_armed_track(x->e, ch) == LE_OK);
}

static float lt_at(const lt* x, int32_t n) { return x->out[2 * n]; }

/* The level now, after long enough to settle. */
static float lt_level(lt* x) {
  lt_run(x, 2 * LT_FADE + 64);
  return lt_at(x, x->n - 1);
}

#define LT_NEAR(got, want)                                                 \
  do {                                                                     \
    const float lt_got = (got);                                            \
    const float lt_want = (want);                                          \
    if (!(fabsf(lt_got - lt_want) < 1e-3f)) {                              \
      printf("  line %d: %g, wanted %g\n", __LINE__, lt_got, lt_want);     \
    }                                                                      \
    CHECK(fabsf(lt_got - lt_want) < 1e-3f);                                \
  } while (0)

/* No step from frame [from] on: a fade moves at most its share a frame. */
static void lt_smooth(const lt* x, int32_t from, int line) {
  float worst = 0.0f;
  int32_t at = 0;
  for (int32_t n = from > 0 ? from : 1; n < x->n; ++n) {
    const float d = fabsf(lt_at(x, n) - lt_at(x, n - 1));
    if (d > worst) {
      worst = d;
      at = n;
    }
  }
  if (!(worst < 4.0f * LT_ORD / LT_FADE)) {
    printf("  line %d: a step of %g at frame %d of %d\n", line, worst, at, x->n);
  }
  CHECK(worst < 4.0f * LT_ORD / LT_FADE);
}

/* A take of [frames] on [ch], playing at the end. */
static void lt_take(lt* x, int32_t ch, int32_t frames) {
  CHECK(le_engine_record(x->e, ch) == LE_OK);
  lt_run(x, frames);
  CHECK(le_engine_record(x->e, ch) == LE_OK);
}

static int32_t lt_state(lt* x, int32_t ch) {
  return load_i32(&x->e->tracks[ch].a_state);
}

/* When armed: heard from the selection on, and nothing about the live signal
 * changes at a take's start or end, or an overdub's. The loop adds itself. */
static void test_live_when_armed(void) {
  printf("test_live_when_armed\n");
  lt* x = lt_new(64, 0);
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  LT_NEAR(lt_level(x), LT_ORD); /* set, not armed */
  lt_arm(x, 0);
  const int32_t armed = x->n;
  LT_NEAR(lt_level(x), LT_THROUGH);
  LT_NEAR(lt_at(x, armed + LT_FADE + 1), LT_THROUGH); /* in 10 ms */
  lt_smooth(x, 1000, __LINE__);
  const int32_t from = x->n;
  lt_take(x, 0, LT_LOOP);
  const int32_t end = x->n;
  for (int32_t n = from; n < end; ++n) {
    if (fabsf(lt_at(x, n) - LT_THROUGH) > 1e-3f) {
      LT_NEAR(lt_at(x, n), LT_THROUGH);
      break;
    }
  }
  LT_NEAR(lt_level(x), 2.0f * LT_THROUGH); /* the live input and the loop */
  /* The loop alone, as it plays without the input. */
  x->in[0] = 0.0f;
  LT_NEAR(lt_level(x), LT_THROUGH);
  x->in[0] = LT_ORD;
  /* An overdub over the silent stretch: the live signal does not move. */
  LT_NEAR(lt_level(x), 2.0f * LT_THROUGH);
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  lt_run(x, 2000);
  CHECK(lt_state(x, 0) == LE_TRACK_OVERDUBBING);
  LT_NEAR(lt_at(x, x->n - 1), 2.0f * LT_THROUGH);
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), 2.0f * LT_THROUGH);
  /* The same selection again changes nothing. */
  lt_arm(x, 0);
  const int32_t again = x->n;
  lt_run(x, 300);
  for (int32_t n = again; n < x->n; ++n) {
    CHECK(lt_at(x, n) == lt_at(x, n - 1));
  }
  lt_arm(x, -1);
  LT_NEAR(lt_level(x), LT_THROUGH + LT_ORD);
  lt_free(x);
}

/* When recording: from the first recorded frame to the last. */
static void test_live_when_recording(void) {
  printf("test_live_when_recording\n");
  lt* x = lt_new(64, 0);
  lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
  lt_arm(x, 0);
  LT_NEAR(lt_level(x), LT_ORD);
  const int32_t start = x->n;
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  lt_run(x, LT_LOOP);
  CHECK(lt_at(x, start) < LT_ORD); /* its first frame is a step of the fade */
  LT_NEAR(lt_at(x, start + LT_FADE), LT_THROUGH);
  LT_NEAR(lt_at(x, x->n - 1), LT_THROUGH);
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH + LT_ORD); /* the loop, the input beside it */
  /* Record into overdub: it stays. */
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), 2.0f * LT_THROUGH);
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH + LT_ORD);
  /* Changing the choice during a take applies at once. */
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), 2.0f * LT_THROUGH);
  const int32_t off = x->n;
  lt_mode(x, 0, LE_MONITOR_THROUGH_OFF);
  LT_NEAR(lt_level(x), LT_THROUGH + LT_ORD);
  lt_smooth(x, off, __LINE__);
  lt_free(x);
}

/* The order: a capturing track by its own setting, the armed one, the lowest
 * waiting one. Track 1's volume tells it from track 0. */
static void test_live_track_order(void) {
  printf("test_live_track_order\n");
  lt* x = lt_new(64, 0);
  const float v1 = LT_ORD * 0.25f;
  CHECK(le_engine_set_track_volume(x->e, 1, 0.25f) == LE_OK);
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  lt_mode(x, 1, LE_MONITOR_THROUGH_ARMED);
  lt_arm(x, 0);
  LT_NEAR(lt_level(x), LT_THROUGH);
  const int32_t from = x->n;
  lt_arm(x, 1); /* a selection moves it, in one fade */
  LT_NEAR(lt_level(x), v1);
  LT_NEAR(lt_at(x, from + LT_FADE), v1);
  lt_smooth(x, from, __LINE__);
  /* A take on 0 has it, whatever is armed, until it ends. */
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  lt_arm(x, -1);
  LT_NEAR(lt_level(x), LT_THROUGH);
  lt_arm(x, 1);
  LT_NEAR(lt_level(x), LT_THROUGH);
  x->in[0] = 0.0f; /* the loop's end is silent, then its top is not */
  lt_run(x, 512);
  CHECK(le_engine_clear(x->e, 0) == LE_OK);
  x->in[0] = LT_ORD;
  LT_NEAR(lt_level(x), v1);
  /* A track on Off records: the ordinary path, not the armed track. */
  lt_mode(x, 0, LE_MONITOR_THROUGH_OFF);
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD);
  CHECK(le_engine_clear(x->e, 0) == LE_OK);
  LT_NEAR(lt_level(x), v1);
  /* An armed track on When recording is not the live one; no track waits. */
  lt_mode(x, 1, LE_MONITOR_THROUGH_RECORDING);
  LT_NEAR(lt_level(x), LT_ORD);
  lt_free(x);
}

/* A track waiting for the bar: with When armed it is heard while it waits,
 * unless the armed one is; a cancelled wait gives the input back. */
static void test_live_waiting(void) {
  printf("test_live_waiting\n");
  for (int mode = LE_MONITOR_THROUGH_ARMED;
       mode <= LE_MONITOR_THROUGH_RECORDING; ++mode) {
    lt* x = lt_new(64, 0);
    x->in[0] = 0.0f; /* a silent loop */
    lt_take(x, 0, LT_LOOP);
    lt_run(x, 1000);
    x->in[0] = LT_ORD; /* the next frame's step is the input's own */
    CHECK(timing_gate(x->e, 1) == LE_OK);
    LT_NEAR(lt_level(x), LT_ORD);
    lt_mode(x, 1, mode);
    CHECK(le_engine_record(x->e, 1) == LE_OK);
    const float waiting =
        mode == LE_MONITOR_THROUGH_ARMED ? LT_THROUGH : LT_ORD;
    LT_NEAR(lt_level(x), waiting);
    CHECK(x->e->tracks[1].pending_record == 1);
    CHECK(le_engine_cancel_arm(x->e, 1) == LE_OK);
    LT_NEAR(lt_level(x), LT_ORD);
    CHECK(le_engine_record(x->e, 1) == LE_OK);
    LT_NEAR(lt_level(x), waiting);
    lt_run(x, LT_LOOP); /* past the top: it records */
    CHECK(lt_state(x, 1) == LE_TRACK_RECORDING);
    LT_NEAR(lt_at(x, x->n - 1), LT_THROUGH);
    lt_smooth(x, LT_LOOP + 1000 + 1, __LINE__);
    lt_free(x);
  }
}

/* An input on While recording: the engine opens it from the wait on, and
 * closes it with the take, and no ordinary sound slips out at either end. */
static void test_live_while_recording_input(void) {
  printf("test_live_while_recording_input\n");
  for (int mode = LE_MONITOR_THROUGH_ARMED;
       mode <= LE_MONITOR_THROUGH_RECORDING; ++mode) {
    lt* x = lt_new(64, 0);
    CHECK(le_engine_set_monitor_input(x->e, 0, 0) == LE_OK);
    CHECK(le_engine_set_monitor_while_recording(x->e, 0, 1) == LE_OK);
    lt_mode(x, 0, mode);
    lt_arm(x, 0);
    LT_NEAR(lt_level(x), 0.0f); /* only selected */
    const int32_t start = x->n;
    CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_run(x, LT_LOOP);
    for (int32_t n = start; n < x->n; ++n) {
      CHECK(lt_at(x, n) < LT_THROUGH + 1e-3f);
      if (lt_at(x, n) >= LT_THROUGH + 1e-3f) break;
    }
    CHECK(lt_at(x, start + 1) > 0.0f);
    LT_NEAR(lt_at(x, start + LT_FADE), LT_THROUGH);
    /* A stopped take: the input closes, and nothing else is heard. */
    CHECK(le_engine_stop_track(x->e, 0) == LE_OK);
    const int32_t end = x->n;
    LT_NEAR(lt_level(x), 0.0f);
    LT_NEAR(lt_at(x, end + 2 * LT_FADE), 0.0f);
    lt_smooth(x, start, __LINE__);
    /* The app's own gate follows only a track that is Off. */
    lt_mode(x, 0, LE_MONITOR_THROUGH_OFF);
    CHECK(le_engine_set_monitor_input(x->e, 0, 1) == LE_OK);
    LT_NEAR(lt_level(x), LT_ORD);
    lt_free(x);
  }
}

/* A count-in: When armed counts it as waiting, When recording does not, and
 * it does not open an input on While recording. */
static void test_live_count_in(void) {
  printf("test_live_count_in\n");
  for (int k = 0; k < 3; ++k) {
    lt* x = lt_new(64, 0);
    CHECK(le_engine_set_tempo(x->e, 240.0f) == LE_OK);
    CHECK(record_start_count(x->e, 1) == LE_OK);
    lt_mode(x, 0, k == 1 ? LE_MONITOR_THROUGH_RECORDING
                         : LE_MONITOR_THROUGH_ARMED);
    if (k == 2) {
      CHECK(le_engine_set_monitor_while_recording(x->e, 0, 1) == LE_OK);
      lt_arm(x, 0);
    }
    CHECK(le_engine_record(x->e, 0) == LE_OK);
    LT_NEAR(lt_level(x), k == 0 ? LT_THROUGH : k == 1 ? LT_ORD : 0.0f);
    CHECK(load_i32(&x->e->tracks[0].a_pending_launch) == 1);
    lt_run(x, LT_SR + 2000); /* four beats at 240 */
    CHECK(lt_state(x, 0) == LE_TRACK_RECORDING);
    LT_NEAR(lt_at(x, x->n - 1), LT_THROUGH);
    lt_free(x);
  }
}

/* A track that cannot be heard gives the input back, and takes it again,
 * without a step. */
static void test_live_track_not_heard(void) {
  printf("test_live_track_not_heard\n");
  lt* x = lt_new(64, 0);
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  lt_arm(x, 0);
  LT_NEAR(lt_level(x), LT_THROUGH);
  const int32_t from = x->n;
  CHECK(le_engine_set_lane_mute(x->e, 0, 0, 1) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD);
  CHECK(le_engine_set_lane_mute(x->e, 0, 0, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  CHECK(le_engine_set_track_solo(x->e, 1, 1) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD);
  CHECK(le_engine_set_track_solo(x->e, 1, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  CHECK(le_engine_set_lane_output(x->e, 0, 0, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD);
  CHECK(le_engine_set_lane_output(x->e, 0, 0, 0x3) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  CHECK(le_engine_set_track_fx_chain_enabled(x->e, 0, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD);
  CHECK(le_engine_set_track_fx_chain_enabled(x->e, 0, 1) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  /* Turned down is not faded out: the input follows the level. */
  CHECK(le_engine_set_track_volume(x->e, 0, 0.0f) == LE_OK);
  LT_NEAR(lt_level(x), 0.0f);
  CHECK(le_engine_set_track_volume(x->e, 0, 0.5f) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  CHECK(from < x->n);
  /* The input's own mute and the tuner's silence it, through a track too. */
  CHECK(le_engine_set_monitor_input_mute(x->e, 0, 1) == LE_OK);
  LT_NEAR(lt_level(x), 0.0f);
  CHECK(le_engine_set_monitor_input_mute(x->e, 0, 0) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  CHECK(le_engine_set_tuner_input(x->e, 0) == LE_OK);
  CHECK(le_engine_set_tuner_mute(x->e, 1u) == LE_OK);
  LT_NEAR(lt_level(x), 0.0f);
  CHECK(le_engine_set_tuner_input(x->e, -1) == LE_OK);
  LT_NEAR(lt_level(x), LT_THROUGH);
  /* No effects: the switch does nothing. */
  lt_chain(x, 0, lt_flat, 0, 0, 1);
  LT_NEAR(lt_level(x), LT_ORD);
  lt_free(x);

  /* The mute, the solo, the chain switch and the fade, each alone, without a
   * step in the output. */
  for (int k = 0; k < 4; ++k) {
    x = lt_new(64, 0);
    lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    lt_take(x, 0, LT_LOOP);
    lt_run(x, 1000);
    const int32_t at = x->n;
    for (int on = 1; on >= 0; --on) {
      if (k == 0) CHECK(le_engine_set_lane_mute(x->e, 0, 0, on) == LE_OK);
      if (k == 1) CHECK(le_engine_set_track_solo(x->e, 1, on) == LE_OK);
      if (k == 2) {
        CHECK(le_engine_set_track_fx_chain_enabled(x->e, 0, !on) == LE_OK);
      }
      if (k == 3) {
        uint64_t request = 0;
        CHECK(le_engine_toggle_fade(x->e, 0, 0.5f, &request) == LE_OK);
        lt_run(x, LT_SR * 6 / 10);
      }
      LT_NEAR(lt_level(x), !on ? 2.0f * LT_THROUGH
                           : k == 2 ? LT_ORD + LT_THROUGH : LT_ORD);
    }
    lt_smooth(x, at, __LINE__);
    lt_free(x);
  }
}

/* Stop in Record mode on the live track: the loop goes silent, the playing
 * does not move, whether the track stops or runs on, and Rec/Play brings the
 * loop back. An ordinary mute gives the input back. */
static void test_live_stop_mark(void) {
  printf("test_live_stop_mark\n");
  for (int runs_on = 0; runs_on < 2; ++runs_on) {
    lt* x = lt_new(64, 0);
    lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    lt_take(x, 0, LT_LOOP);
    LT_NEAR(lt_level(x), 2.0f * LT_THROUGH);
    const int32_t from = x->n;
    if (!runs_on) CHECK(le_engine_stop_track(x->e, 0) == LE_OK);
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, LE_LANE_MUTE_STOP) == LE_OK);
    LT_NEAR(lt_level(x), LT_THROUGH);
    CHECK(load_i32(&x->e->tracks[0].lanes[0].a_muted) == 1);
    /* Again: nothing moves. */
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, LE_LANE_MUTE_STOP) == LE_OK);
    LT_NEAR(lt_level(x), LT_THROUGH);
    /* Deselected, it closes as a muted track does; selected, it opens. */
    lt_arm(x, -1);
    LT_NEAR(lt_level(x), LT_ORD);
    lt_arm(x, 0);
    LT_NEAR(lt_level(x), LT_THROUGH);
    /* The loop comes back beside it. */
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, 0) == LE_OK);
    if (!runs_on) CHECK(le_engine_play(x->e, 0) == LE_OK);
    LT_NEAR(lt_level(x), 2.0f * LT_THROUGH);
    CHECK(x->e->tracks[0].stop_muted == 0u);
    /* The player's own mute over the Stop's is an ordinary one, and a Stop
     * does not take over a mute that was there. */
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, LE_LANE_MUTE_STOP) == LE_OK);
    LT_NEAR(lt_level(x), LT_THROUGH);
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, 1) == LE_OK);
    LT_NEAR(lt_level(x), LT_ORD);
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, LE_LANE_MUTE_STOP) == LE_OK);
    LT_NEAR(lt_level(x), LT_ORD);
    lt_smooth(x, from, __LINE__);
    lt_free(x);
  }
  /* Stopped mid-take: the mute lands with the take's end, marked. The loop
   * joins there and the mute fades it, as it does with the switch off. */
  static float off[2 * LT_MAX];
  for (int on = 0; on < 2; ++on) {
    lt* x = lt_new(64, 0);
    if (on) lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    lt_run(x, 1024);
    const int32_t start = x->n;
    CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_run(x, LT_LOOP);
    CHECK(le_engine_set_lane_mute(x->e, 0, 0, LE_LANE_MUTE_STOP) == LE_OK);
    LT_NEAR(lt_level(x), on ? LT_THROUGH : LT_ORD);
    CHECK(load_i32(&x->e->tracks[0].lanes[0].a_muted) == 1);
    CHECK(x->e->tracks[0].stop_muted == 1u);
    /* Clear unmutes, and the effects stay on the empty track. */
    CHECK(le_engine_clear(x->e, 0) == LE_OK);
    LT_NEAR(lt_level(x), on ? LT_THROUGH : LT_ORD);
    CHECK(x->e->tracks[0].stop_muted == 0u);
    if (!on) memcpy(off, x->out, sizeof(off));
    /* The loop joins at the take's end (after its seam) and its mute fades it.
     * Outside that fade the two runs differ by the live signal's level, and
     * inside it nothing steps. */
    const int32_t join = start + LT_LOOP + LT_FADE;
    float worst = 0.0f;
    for (int32_t n = start + LT_FADE; on && n < x->n; ++n) {
      if (n >= join && n <= join + LT_FADE) continue;
      worst = fmaxf(worst, fabsf(lt_at(x, n) - off[2 * n] -
                                 (LT_THROUGH - LT_ORD)));
    }
    CHECK(worst < 1e-5f);
    lt_smooth(x, join + 1, __LINE__);
    CHECK(lt_at(x, join) - lt_at(x, join - 1) < LT_THROUGH);
    lt_free(x);
  }
}

/* An input on While recording that stops being one, or whose track is
 * switched Off, in a take or only selected: it moves to where the player's
 * own setting has it, without a step. */
static void test_live_input_let_go(void) {
  printf("test_live_input_let_go\n");
  for (int k = 0; k < 12; ++k) {
    const int taking = k & 1, own = (k >> 1) & 1, how = k >> 2;
    lt* x = lt_new(64, 0);
    CHECK(le_engine_set_monitor_input(x->e, 0, 0) == LE_OK);
    CHECK(le_engine_set_monitor_while_recording(x->e, 0, 1) == LE_OK);
    lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
    lt_arm(x, 0);
    if (taking) CHECK(le_engine_record(x->e, 0) == LE_OK);
    LT_NEAR(lt_level(x), taking ? LT_THROUGH : 0.0f);
    CHECK(le_engine_set_monitor_input(x->e, 0, own) == LE_OK);
    LT_NEAR(lt_level(x), taking ? LT_THROUGH : 0.0f);
    const int32_t from = x->n;
    if (how == 0) lt_mode(x, 0, LE_MONITOR_THROUGH_OFF);
    if (how == 1) {
      CHECK(le_engine_set_monitor_while_recording(x->e, 0, 0) == LE_OK);
    }
    if (how == 2) CHECK(le_engine_set_lane_input(x->e, 0, 0, 1) == LE_OK);
    LT_NEAR(lt_level(x), !own                ? 0.0f
                         : how == 1 && taking ? LT_THROUGH
                                              : LT_ORD);
    lt_smooth(x, from, __LINE__);
    /* And back: an open input comes under the engine's gate by a fade. */
    const int32_t back = x->n;
    lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
    CHECK(le_engine_set_monitor_while_recording(x->e, 0, 1) == LE_OK);
    CHECK(le_engine_set_lane_input(x->e, 0, 0, 0) == LE_OK);
    LT_NEAR(lt_level(x), taking ? LT_THROUGH : 0.0f);
    lt_smooth(x, back, __LINE__);
    lt_free(x);
  }
}

/* A second take through an input on While recording, whose delay still holds
 * the first one: its image is the one it gets with the setting Off, with
 * nothing of the first take in it. */
static void test_live_second_take_starts_clean(void) {
  printf("test_live_second_take_starts_clean\n");
  static float left[2][LT_LOOP];
  static const int32_t delay[] = {LE_FX_DELAY};
  for (int on = 0; on < 2; ++on) {
    lt* x = lt_new(64, 0);
    uint32_t rev = 100;
    le_fx_recipe r;
    tj_recipe(&r, delay, 1, 9500u);
    fxw_post(x->e, LE_FX_OWNER_MONITOR, 0, &rev, &r);
    CHECK(le_engine_set_monitor_input(x->e, 0, 0) == LE_OK);
    CHECK(le_engine_set_monitor_while_recording(x->e, 0, 1) == LE_OK);
    if (on) lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
    lt_run(x, 1000);
    le_record_image image = heard_image(77, 1);
    CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
    lt_run(x, LT_LOOP);
    CHECK(le_engine_clear(x->e, 0) == LE_OK);
    x->in[0] = 0.0f;
    lt_run(x, 1000);
    image.revision = 78;
    CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
    lt_run(x, LT_LOOP);
    CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_run(x, 2000);
    float *pl, *pr;
    CHECK(le_heard_planes(x->e, 0, 0,
                          load_i32(&x->e->tracks[0].lanes[0].a_live), &pl,
                          &pr));
    if (pl != NULL) memcpy(left[on], pl, sizeof(left[0]));
    CHECK(pts_peak(left[on], LT_LOOP / 2) < 1e-6f);
    lt_free(x);
  }
  CHECK(memcmp(left[0], left[1], sizeof(left[0])) == 0);
}

/* A mute of the player's own waiting for the take's end stays an ordinary one
 * when a Stop's mute follows it, and the other way round. */
static void test_live_stop_over_a_waiting_mute(void) {
  printf("test_live_stop_over_a_waiting_mute\n");
  for (int stop_first = 0; stop_first < 2; ++stop_first) {
    lt* x = lt_new(64, 0);
    lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_run(x, LT_LOOP);
    CHECK(le_engine_set_lane_mute(x->e, 0, 0,
                                  stop_first ? LE_LANE_MUTE_STOP : 1) == LE_OK);
    lt_run(x, 64);
    CHECK(x->e->tracks[0].lanes[0].pending_mute != 0);
    CHECK(le_engine_set_lane_mute(x->e, 0, 0,
                                  stop_first ? 1 : LE_LANE_MUTE_STOP) == LE_OK);
    LT_NEAR(lt_level(x), LT_ORD);
    CHECK(x->e->tracks[0].stop_muted == 0u);
    lt_free(x);
  }
}

/* The take's source balance and pan reach the lane with its first frame, and
 * the live signal moves to them over a fade. An empty lane that has them
 * already (the mix command's image) moves nothing. */
static void test_live_take_image_moves_without_a_step(void) {
  printf("test_live_take_image_moves_without_a_step\n");
  lt* x = lt_new(64, 0);
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  lt_arm(x, 0);
  LT_NEAR(lt_level(x), LT_THROUGH);
  const int32_t from = x->n;
  le_record_image image = heard_image(77, 1);
  image.gain[0] = 0.5f;
  image.pan[0] = 1.0f;
  CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
  LT_NEAR(lt_level(x), 0.0f);
  CHECK(x->out[2 * x->n - 1] > 0.02f);
  lt_smooth(x, from, __LINE__);
  CHECK(le_engine_clear(x->e, 0) == LE_OK);
  lt_run(x, 1000);
  /* The same image again: every frame is the one before it. */
  const int32_t again = x->n;
  image.revision = 78;
  CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
  lt_run(x, 1000);
  for (int32_t n = again; n < x->n; ++n) {
    CHECK(x->out[2 * n + 1] == x->out[2 * n - 1]);
  }
  lt_free(x);
}

/* A moving signal for the sessions that compare whole outputs. */
static float* lt_signal(void) {
  static float s[LT_MAX];
  if (s[1] == 0.0f) {
    for (int32_t i = 0; i < LT_MAX; ++i) {
      s[i] = 0.3f * fxw_input(0, i);
    }
  }
  return s;
}

/* One long session that visits everything the live path moves: selections
 * every few blocks, takes, an overdub, a Stop with its mark, a mute, a solo,
 * a count of inputs, and chains on the inputs, the lanes and the tracks.
 * Every change lands on a multiple of 512 frames, so any block size plays the
 * same session. */
static void lt_session(int32_t block, int32_t workers, int on, float* out) {
  static const int32_t input_fx[] = {LE_FX_DRIVE, LE_FX_CHORUS};
  static const int32_t lane_fx[] = {LE_FX_ECHO};
  static const int32_t track_fx[] = {LE_FX_COMPRESSOR, LE_FX_DELAY,
                                     LE_FX_TREMOLO, LE_FX_REVERB};
  lt* x = lt_new(block, workers);
  le_engine* e = x->e;
  x->signal = lt_signal();
  x->in[1] = 0.07f;
  CHECK(le_engine_set_fx_cache_cap(e, 0) == LE_OK);
  uint32_t rev = 100;
  le_fx_recipe r;
  tj_recipe(&r, input_fx, 2, 9500u);
  fxw_post(e, LE_FX_OWNER_MONITOR, 0, &rev, &r);
  tj_recipe(&r, lane_fx, 1, 9600u);
  fxw_post(e, LE_FX_OWNER_LANE, 0, &rev, &r);
  lt_chain(x, 0, track_fx, 4, 2, 1);
  lt_chain(x, 1, track_fx, 4, 1, 1);
  /* Track 0 records both inputs, and input 0 twice, panned. */
  CHECK(le_engine_set_lane_count(e, 0, 3) == LE_OK);
  for (int32_t l = 0; l < 3; ++l) {
    CHECK(le_engine_set_lane_input(e, 0, l, l == 1 ? 1 : 0) == LE_OK);
    CHECK(le_engine_set_lane_output(e, 0, l, 0x3) == LE_OK);
    CHECK(le_engine_set_lane_pan(e, 0, l, 0.5f * (float)(l - 1)) == LE_OK);
  }
  CHECK(le_engine_set_input_trim(e, 0, 0.8f) == LE_OK);
  CHECK(le_engine_set_monitor_while_recording(e, 1, on) == LE_OK);
  drain(e);
  if (on) {
    lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_mode(x, 1, LE_MONITOR_THROUGH_RECORDING);
  }
  for (int step = 0; step < 150; ++step) {
    if (step % 7 == 2 || step % 11 == 4) lt_arm(x, step % 3 - 1);
    if (step == 10 || step == 30) CHECK(le_engine_record(e, 0) == LE_OK);
    if (step == 41 || step == 47) CHECK(le_engine_record(e, 0) == LE_OK);
    if (step == 52 || step == 71) CHECK(le_engine_record(e, 1) == LE_OK);
    if (step == 80) CHECK(le_engine_set_lane_pan(e, 0, 0, 0.9f) == LE_OK);
    if (step == 85) CHECK(le_engine_set_lane_input(e, 0, 2, 1) == LE_OK);
    if (step == 90) {
      CHECK(le_engine_set_lane_mute(e, 0, 0, LE_LANE_MUTE_STOP) == LE_OK);
    }
    if (step == 100) CHECK(le_engine_stop_track(e, 0) == LE_OK);
    if (step == 108) CHECK(le_engine_set_track_solo(e, 1, 1) == LE_OK);
    if (step == 113) CHECK(le_engine_set_track_solo(e, 1, 0) == LE_OK);
    if (step == 118) CHECK(le_engine_play(e, 0) == LE_OK);
    if (step == 124) CHECK(le_engine_set_lane_mute(e, 0, 0, 0) == LE_OK);
    if (step == 130) CHECK(le_engine_clear(e, 1) == LE_OK);
    lt_run(x, 512);
  }
  memcpy(out, x->out, (size_t)x->n * 2 * sizeof(float));
  CHECK(x->n == 150 * 512);
  CHECK(workers > 0 || le_test_trk_jobs_force || on ||
        e->trk_job_blocks == 0);
  lt_free(x);
}

static float g_lt_ref[2 * 150 * 512];
static float g_lt_out[2 * 150 * 512];

/* The same output whoever runs the chains and however the device cuts the
 * blocks. */
static void test_live_is_the_same_on_any_split(void) {
  printf("test_live_is_the_same_on_any_split\n");
  static const int32_t runs[][2] = {{64, 1},  {64, 2}, {64, 3}, {32, 0},
                                    {128, 0}, {256, 3}, {512, 1}};
  lt_session(64, 0, 1, g_lt_ref);
  for (int k = 0; k < (int)(sizeof(runs) / sizeof(runs[0])); ++k) {
    lt_session(runs[k][0], runs[k][1], 1, g_lt_out);
    int32_t d = -1;
    for (int32_t i = 0; i < 2 * 150 * 512 && d < 0; ++i) {
      if (memcmp(&g_lt_ref[i], &g_lt_out[i], sizeof(float)) != 0) d = i;
    }
    if (d >= 0) {
      printf("  blocks of %d, %d workers: first difference at frame %d "
             "(step %d): %g vs %g\n",
             runs[k][0], runs[k][1], d / 2, d / 1024, g_lt_ref[d],
             g_lt_out[d]);
    }
    CHECK(d < 0);
  }
  /* And it is not the output with every switch off. */
  lt_session(64, 0, 0, g_lt_out);
  CHECK(memcmp(g_lt_ref, g_lt_out, sizeof(g_lt_ref)) != 0);
}

/* The clean take and its image hold the same samples with the switch on. */
static void test_live_recordings_do_not_change(void) {
  printf("test_live_recordings_do_not_change\n");
  static float clean[2][LT_LOOP], left[2][LT_LOOP], right[2][LT_LOOP];
  static const int32_t input_fx[] = {LE_FX_DRIVE, LE_FX_REVERB};
  static const int32_t track_fx[] = {LE_FX_DRIVE, LE_FX_DELAY};
  for (int on = 0; on < 2; ++on) {
    lt* x = lt_new(64, on ? 2 : 0);
    x->signal = lt_signal();
    uint32_t rev = 100;
    le_fx_recipe r;
    tj_recipe(&r, input_fx, 2, 9500u);
    fxw_post(x->e, LE_FX_OWNER_MONITOR, 0, &rev, &r);
    lt_chain(x, 0, track_fx, 2, 1, 1);
    if (on) lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    lt_run(x, 4000);
    le_record_image image = heard_image(77, 1);
    CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
    lt_run(x, LT_LOOP);
    CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_run(x, 4000);
    const int32_t live = load_i32(&x->e->tracks[0].lanes[0].a_live);
    float *pl, *pr;
    CHECK(le_heard_planes(x->e, 0, 0, live, &pl, &pr));
    CHECK(load_i32(&x->e->tracks[0].lanes[0].a_len) == LT_LOOP);
    if (pl != NULL) {
      memcpy(clean[on], x->e->tracks[0].lanes[0].pool[live], sizeof(clean[0]));
      memcpy(left[on], pl, sizeof(left[0]));
      memcpy(right[on], pr, sizeof(right[0]));
    }
    lt_free(x);
  }
  CHECK(pts_peak(left[0], LT_LOOP / 2) > 0.01f);
  CHECK(memcmp(clean[0], clean[1], sizeof(clean[0])) == 0);
  CHECK(memcmp(left[0], left[1], sizeof(left[0])) == 0);
  CHECK(memcmp(right[0], right[1], sizeof(right[0])) == 0);
}

/* The take heard through the track is what plays back: a steady effect and a
 * constant input give the last frames of the take and the loop's the same
 * level, with the input's own effect in both. */
static void test_live_matches_playback(void) {
  printf("test_live_matches_playback\n");
  static const int32_t drive[] = {LE_FX_DRIVE};
  lt* x = lt_new(64, 0);
  uint32_t rev = 100;
  le_fx_recipe r;
  tj_recipe(&r, drive, 1, 9500u);
  fxw_post(x->e, LE_FX_OWNER_MONITOR, 0, &rev, &r);
  lt_chain(x, 0, drive, 1, 1, 1);
  CHECK(le_engine_set_lane_volume(x->e, 0, 0, 0.7f) == LE_OK);
  CHECK(le_engine_set_lane_pan(x->e, 0, 0, 0.4f) == LE_OK);
  /* The input's own level and place do not count in the track. */
  CHECK(le_engine_set_monitor_input_volume(x->e, 0, 0.3f) == LE_OK);
  lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
  lt_run(x, LT_LOOP);
  le_record_image image = heard_image(77, 1);
  image.gain[0] = 0.7f;
  image.pan[0] = 0.4f;
  CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
  lt_run(x, LT_LOOP);
  const float take_l = x->out[2 * x->n - 2];
  const float take_r = x->out[2 * x->n - 1];
  CHECK(le_engine_record(x->e, 0) == LE_OK);
  lt_run(x, 16);
  x->in[0] = 0.0f;
  lt_run(x, LT_LOOP + 5000);
  CHECK(fabsf(take_l) > 0.01f);
  CHECK(fabsf(take_l - take_r) > 0.001f);
  LT_NEAR(x->out[2 * x->n - 2], take_l);
  LT_NEAR(x->out[2 * x->n - 1], take_r);
  lt_free(x);
}

/* An input's Post effect, which the take keeps running on its lane, and the
 * capture trim. Playback trims ahead of it and the live path after it, so a
 * compressor there matches the loop at unity trim and not at another; a
 * linear effect matches at both. */
static void test_live_trim_and_a_post_effect(void) {
  printf("test_live_trim_and_a_post_effect\n");
  static const int32_t comp[] = {LE_FX_COMPRESSOR};
  for (int k = 0; k < 4; ++k) {
    const int linear = k & 1;
    const float trim = k & 2 ? 2.0f : 1.0f;
    float level[2]; /* the input's chain on 0.2 and on 0.4 */
    float live = 0.0f, loop = 0.0f;
    for (int run = 0; run < 3; ++run) {
      lt* x = lt_new(64, 0);
      uint32_t rev = 100;
      le_fx_recipe r;
      tj_recipe(&r, linear ? lt_flat : comp, 1, 9500u);
      if (linear) r.params[0][1] = 0.0f;
      r.pre_count = 0;
      fxw_post(x->e, LE_FX_OWNER_MONITOR, 0, &rev, &r);
      if (run < 2) {
        x->in[0] = LT_ORD * (float)(1 + run);
        lt_run(x, LT_SR);
        level[run] = lt_at(x, x->n - 1);
        lt_free(x);
        continue;
      }
      CHECK(le_engine_set_input_trim(x->e, 0, trim) == LE_OK);
      lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
      lt_run(x, LT_SR);
      const int32_t from = x->n;
      le_record_image image = heard_image(77, 1);
      image.fx_lane_mask = 1u;
      image.lane_fx = &r;
      CHECK(le_engine_record_with_image(x->e, 0, &image) == LE_OK);
      lt_run(x, 2 * LT_LOOP);
      live = lt_at(x, x->n - 1);
      lt_smooth(x, from, __LINE__);
      CHECK(le_engine_record(x->e, 0) == LE_OK);
      lt_run(x, 1024);
      CHECK(load_i32(&x->e->tracks[0].lanes[0].a_fx_count) == 1);
      CHECK(lt_state(x, 0) == LE_TRACK_PLAYING);
      CHECK(le_engine_set_monitor_input_mute(x->e, 0, 1) == LE_OK);
      lt_run(x, LT_SR);
      loop = lt_at(x, x->n - 1);
      lt_free(x);
    }
    LT_NEAR(live, 0.5f * trim * level[0]);
    LT_NEAR(loop, 0.5f * (trim == 1.0f ? level[0] : level[1]));
    CHECK((fabsf(live - loop) < 1e-3f) == (linear || trim == 1.0f));
  }
}

/* Solo in the middle of a take. Another track's sends the input to its
 * ordinary path and back without a step, the live track's own changes
 * nothing, and the take holds every frame either way. */
static void test_live_solo_in_a_take(void) {
  printf("test_live_solo_in_a_take\n");
  static float take[2][LT_LOOP];
  for (int soloed = 0; soloed < 2; ++soloed) {
    for (int mode = LE_MONITOR_THROUGH_ARMED;
         mode <= LE_MONITOR_THROUGH_RECORDING; ++mode) {
      lt* x = lt_new(64, 0);
      lt_mode(x, 0, mode);
      lt_arm(x, 0);
      CHECK(le_engine_record(x->e, 0) == LE_OK);
      LT_NEAR(lt_level(x), LT_THROUGH);
      const int32_t from = x->n;
      if (soloed) CHECK(le_engine_set_track_solo(x->e, 1, 1) == LE_OK);
      LT_NEAR(lt_level(x), soloed ? LT_ORD : LT_THROUGH);
      if (soloed) CHECK(le_engine_set_track_solo(x->e, 0, 1) == LE_OK);
      LT_NEAR(lt_level(x), LT_THROUGH);
      if (soloed) {
        CHECK(le_engine_set_track_solo(x->e, 1, 0) == LE_OK);
        CHECK(le_engine_set_track_solo(x->e, 0, 0) == LE_OK);
      }
      LT_NEAR(lt_level(x), LT_THROUGH);
      lt_smooth(x, from, __LINE__);
      lt_run(x, LT_LOOP - x->n);
      CHECK(le_engine_record(x->e, 0) == LE_OK);
      lt_run(x, 1024);
      const le_lane* ln = &x->e->tracks[0].lanes[0];
      CHECK(load_i32(&((le_lane*)ln)->a_len) == LT_LOOP);
      memcpy(take[soloed], ln->pool[load_i32(&((le_lane*)ln)->a_live)],
             sizeof(take[0]));
      lt_free(x);
    }
  }
  CHECK(memcmp(take[0], take[1], sizeof(take[0])) == 0);
}

/* Loudest sample of [n] frames ending [back] frames ago. */
static float lt_peak(const lt* x, int32_t back, int32_t n) {
  return pts_peak(x->out + 2 * (x->n - back - n), n);
}

/* Echoes: what the playing left in the track's delay repeats on into the
 * loop, and in the old track after a selection. */
static void test_live_echoes_ring_on(void) {
  printf("test_live_echoes_ring_on\n");
  for (int k = 0; k < 2; ++k) {
    lt* x = lt_new(64, 0);
    lt_delay(x, 0, 0, 0.6f);
    lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    lt_run(x, 4800);
    if (k == 0) CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_run(x, 2400);
    x->in[0] = 0.0f;
    if (k == 0) CHECK(le_engine_record(x->e, 0) == LE_OK);
    lt_arm(x, -1);
    lt_run(x, 600);
    CHECK(lt_peak(x, 0, 100) > 0.005f);
    lt_run(x, 2000);
    CHECK(lt_peak(x, 0, 2000) > 0.005f);
    lt_free(x);
  }
}

/* A Stop on a first take with a Pre delay: the live signal leaves before the
 * tail is cut, so nothing clicks, and nothing repeats afterwards. If it stays
 * (When armed), its echoes ring out. */
static void test_live_stop_with_a_pre_delay(void) {
  printf("test_live_stop_with_a_pre_delay\n");
  for (int mode = LE_MONITOR_THROUGH_ARMED;
       mode <= LE_MONITOR_THROUGH_RECORDING; ++mode) {
    for (int32_t block = 32; block <= 256; block *= 8) {
      lt* x = lt_new(block, 0);
      lt_delay(x, 0, 1, 0.0f);
      lt_mode(x, 0, mode);
      lt_arm(x, 0);
      lt_run(x, 4096);
      const int32_t from = x->n;
      CHECK(le_engine_record(x->e, 0) == LE_OK);
      lt_run(x, LT_LOOP);
      const float held = lt_at(x, x->n - 1);
      CHECK(le_engine_stop_track(x->e, 0) == LE_OK);
      const int32_t stop = x->n;
      if (mode == LE_MONITOR_THROUGH_ARMED) {
        lt_run(x, 5000);
        for (int32_t n = stop; n < x->n; n += 100) LT_NEAR(lt_at(x, n), held);
      } else {
        x->in[0] = 0.0f; /* what still sounds is the track's */
        lt_run(x, 5000);
        CHECK(lt_at(x, stop + 10) > 0.0f);
        CHECK(lt_peak(x, 0, 5000 - 2 * LT_FADE - 8) < 1e-6f);
      }
      if (mode == LE_MONITOR_THROUGH_ARMED) lt_smooth(x, from + 3000, __LINE__);
      lt_free(x);
    }
  }
}

/* A track playing its print leaves it before the live signal joins, and does
 * not take it up again while its Pre delay may still hold what the signal
 * left. With the input closed nothing joins, and the print stays. */
static void test_live_and_prints(void) {
  printf("test_live_and_prints\n");
  static const int32_t delay[] = {LE_FX_DELAY};
  static const int32_t flat[] = {LE_FX_FILTER};
  for (int k = 0; k < 3; ++k) {
    le_engine* e = wt_engine_two_parts(0.25f, LE_CACHE_DEFAULT_CAP_BYTES);
    le_fx_recipe r;
    tj_recipe(&r, k == 1 ? flat : delay, 1, 9700u);
    r.pre_count = 1;
    CHECK(le_engine_set_fx_recipe(e, LE_FX_OWNER_TRACK, 0, 0, 10, &r) ==
          LE_OK);
    CHECK(le_engine_set_monitor_input(e, 0, k != 2) == LE_OK);
    CHECK(le_engine_set_monitor_input_output(e, 0, 0x3) == LE_OK);
    static float out[2 * 64];
    CHECK(wt_wait_engaged(e, out));
    CHECK(le_engine_set_track_monitor_through(e, 0, LE_MONITOR_THROUGH_ARMED) ==
          LE_OK);
    CHECK(le_engine_set_armed_track(e, 0) == LE_OK);
    wt_pump(e, 1024, out);
    CHECK(load_i32(&e->tracks[0].a_track_cache_active) == (k == 2));
    if (k == 2) {
      le_engine_destroy(e);
      continue;
    }
    CHECK(!wt_wait_engaged(e, out)); /* live: never */
    CHECK(le_engine_set_armed_track(e, -1) == LE_OK);
    wt_pump(e, 1024, out);
    CHECK(wt_wait_engaged(e, out) == (k == 1));
    if (k == 0) { /* a Stop cuts what the Pre run holds: it may print again */
      CHECK(le_engine_stop_track(e, 0) == LE_OK);
      wt_pump(e, 1024, out);
      CHECK(le_engine_play(e, 0) == LE_OK);
      CHECK(wt_wait_engaged(e, out));
    }
    le_engine_destroy(e);
  }
}

/* An instrument joins as a stereo pair at unity trim, and a lane that changes
 * its input fades from one to the other. */
static void test_live_sources(void) {
  printf("test_live_sources\n");
  lt* x = lt_new(64, 0);
  x->in[1] = 0.05f;
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  lt_arm(x, 0);
  LT_NEAR(lt_level(x), LT_THROUGH + 0.05f);
  const int32_t from = x->n;
  CHECK(le_engine_set_lane_input(x->e, 0, 0, 1) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD + 0.025f);
  lt_smooth(x, from, __LINE__);
  /* The capture trim is the take's, so it is the live signal's too. */
  CHECK(le_engine_set_input_trim(x->e, 1, 2.0f) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD + 0.05f);
  /* A second lane on the same input is heard as well, the input once. */
  CHECK(le_engine_set_lane_count(x->e, 0, 2) == LE_OK);
  CHECK(le_engine_set_lane_input(x->e, 0, 1, 1) == LE_OK);
  CHECK(le_engine_set_lane_output(x->e, 0, 1, 0x3) == LE_OK);
  LT_NEAR(lt_level(x), LT_ORD + 0.1f);
  lt_free(x);

  /* An instrument: the same notes with the switch off and on. Its frames are
   * a stereo pair already, taken at unity, so through the track they are half
   * of what they are on the ordinary path. */
  static float ordinary[2 * 4 * LT_LOOP];
  const int32_t inst = LE_INSTRUMENT_SOURCE_BASE;
  for (int on = 0; on < 2; ++on) {
    x = lt_new(64, 0);
    x->in[0] = 0.0f;
    CHECK(le_engine_set_instrument(x->e, 0, syn_patch("pad"), NULL) == LE_OK);
    CHECK(le_engine_set_monitor_input(x->e, inst, 1) == LE_OK);
    CHECK(le_engine_set_monitor_input_output(x->e, inst, 0x3) == LE_OK);
    CHECK(le_engine_set_lane_input(x->e, 0, 0, inst) == LE_OK);
    if (on) lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    lt_arm(x, 0);
    lt_run(x, LT_LOOP);
    CHECK(le_engine_instrument_note_on(x->e, 0, 1, 60, 100) == LE_OK);
    lt_run(x, 3 * LT_LOOP);
    if (!on) memcpy(ordinary, x->out, sizeof(ordinary));
    float off = 0.0f;
    for (int32_t i = 0; on && i < 2 * x->n; ++i) {
      off = fmaxf(off, fabsf(x->out[i] - 0.5f * ordinary[i]));
    }
    CHECK(off < 1e-6f);
    CHECK(lt_peak(x, 0, LT_LOOP) > 0.01f);
    lt_free(x);
  }
}

/* The latency the app warns from counts the input's chain and the track's
 * one after the other, for a track that is not Off. */
static void test_live_latency_counts_both_chains(void) {
  printf("test_live_latency_counts_both_chains\n");
  static const int32_t octaver[] = {LE_FX_OCTAVER};
  lt* x = lt_new(64, 0);
  uint32_t rev = 100;
  le_fx_recipe r;
  tj_recipe(&r, octaver, 1, 9500u);
  fxw_post(x->e, LE_FX_OWNER_MONITOR, 0, &rev, &r);
  lt_chain(x, 0, octaver, 1, 0, 1);
  lt_run(x, 64);
  le_snapshot s;
  le_engine_get_snapshot(x->e, &s);
  const int32_t one = s.fx_added_latency_frames;
  CHECK(one > 0);
  lt_mode(x, 0, LE_MONITOR_THROUGH_RECORDING);
  le_engine_get_snapshot(x->e, &s);
  CHECK(s.fx_added_latency_frames == 2 * one);
  lt_free(x);
}

/* A capture part's frames, [ch] channels each; the count read. */
static int32_t lt_part(const char* name, int32_t ch, float* out, int32_t cap) {
  char path[700];
  snprintf(path, sizeof(path), "%s/%s", perf_test_dir(), name);
  FILE* f = perf_fopen_payload(path);
  CHECK(f != NULL);
  if (f == NULL) return 0;
  const size_t n = fread(out, sizeof(float) * (size_t)ch, (size_t)cap, f);
  fclose(f);
  return (int32_t)n;
}

/* A capture (events.log 28): the live track and its inputs at the arm, and at
 * every change at its exact frame, a selection with no take among them. The
 * master is what came out, and the input's own two files are the same with
 * the setting on and off. */
static void test_live_is_logged(void) {
  printf("test_live_is_logged\n");
  enum { TAKE = 2400, N = 7 * TAKE };
  static float heard[2][2 * N], raw[2][N], master[2 * N];
  for (int on = 0; on < 2; ++on) {
    lt* x = lt_new(64, 0);
    x->signal = lt_signal();
    if (on) lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
    if (on) lt_mode(x, 1, LE_MONITOR_THROUGH_RECORDING);
    lt_arm(x, 0);
    lt_run(x, TAKE);
    CHECK(perf_arm_dir(x->e, perf_test_dir()) == LE_OK);
    const int32_t from = x->n; /* frame 0: the block that applies the arm */
    lt_run(x, TAKE);
    lt_arm(x, -1); /* no track selected, no take */
    lt_run(x, TAKE);
    lt_arm(x, 0);
    lt_run(x, TAKE);
    lt_take(x, 1, TAKE); /* a take on the other track, by its own setting */
    lt_run(x, TAKE);
    CHECK(le_engine_set_lane_input(x->e, 0, 0, 1) == LE_OK);
    lt_run(x, TAKE);
    lt_mode(x, 0, LE_MONITOR_THROUGH_OFF); /* nothing is on from here */
    lt_mode(x, 1, LE_MONITOR_THROUGH_OFF);
    lt_run(x, TAKE);
    CHECK(x->n - from == N);
    CHECK(le_perf_disarm(x->e) == LE_OK);

    static unsigned char buf[1 << 16];
    char path[700];
    snprintf(path, sizeof(path), "%s/events.log", perf_test_dir());
    const size_t entries =
        log_entry_count(read_binary_file_for_test(path, buf, sizeof(buf)));
    /* The take records its seam's 10 ms past the press that ends it. */
    static const struct { int32_t frame, track; uint32_t inputs; } want[] = {
        {0, 0, 1u},        {TAKE, -1, 0u},    {2 * TAKE, 0, 1u},
        {3 * TAKE, 1, 1u}, {4 * TAKE + LT_FADE, 0, 1u},
        {5 * TAKE, 0, 2u}, {6 * TAKE, -1, 0u}};
    const int wanted = on ? (int)(sizeof(want) / sizeof(want[0])) : 0;
    int seen = 0;
    le_perf_log_entry entry;
    for (int at = find_log_entry(buf, entries, 0, LE_PLOG_LIVE_TRACK, &entry);
         at >= 0; at = find_log_entry(buf, entries, at + 1, LE_PLOG_LIVE_TRACK,
                                      &entry)) {
      if (seen < wanted) {
        CHECK(entry.frame == (uint64_t)want[seen].frame);
        CHECK(entry.cmd.live_log.track == want[seen].track);
        CHECK(entry.cmd.live_log.inputs_lo == want[seen].inputs);
        CHECK(entry.cmd.live_log.inputs_hi == 0u);
      }
      ++seen;
    }
    CHECK(seen == wanted);

    CHECK(lt_part("master-001.wav", 2, master, N) == N);
    CHECK(memcmp(master, x->out + 2 * from, sizeof(master)) == 0);
    CHECK(lt_part("input-0-001.wav", 2, heard[on], N) == N);
    CHECK(lt_part("input-raw-0-001.wav", 1, raw[on], N) == N);
    lt_free(x);
  }
  CHECK(memcmp(heard[0], heard[1], sizeof(heard[0])) == 0);
  CHECK(memcmp(raw[0], raw[1], sizeof(raw[0])) == 0);
}

/* A full log ring drops the change; it is logged once the ring has room. */
static void test_live_log_waits_for_room(void) {
  printf("test_live_log_waits_for_room\n");
  lt* x = lt_new(64, 0);
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  lt_arm(x, 0);
  CHECK(perf_arm_dir(x->e, perf_test_dir()) == LE_OK);
  lt_run(x, 64);
  CHECK(x->e->live.logged_track == 0);
  lt_arm(x, -1);
  /* The drain may empty it before the block below: then nothing is dropped,
   * and the change is logged all the same. */
  const le_perf_log_entry other = {.cmd = {.code = LE_CMD_SET_VOLUME}};
  while (le_perf_log_ring_push(&x->e->perf.log_ring, other)) {
  }
  lt_run(x, 64);
  printf("  %u dropped\n", atomic_load(&x->e->a_perf_log_overruns));
  for (int i = 0; i < 1000 && x->e->live.logged_track != -1; ++i) {
    test_sleep_ms(5);
    lt_run(x, 64);
  }
  CHECK(x->e->live.logged_track == -1);
  CHECK(le_perf_disarm(x->e) == LE_OK);

  static unsigned char buf[2 << 20];
  char path[700];
  snprintf(path, sizeof(path), "%s/events.log", perf_test_dir());
  const size_t entries =
      log_entry_count(read_binary_file_for_test(path, buf, sizeof(buf)));
  le_perf_log_entry entry;
  int at = find_log_entry(buf, entries, 0, LE_PLOG_LIVE_TRACK, &entry);
  CHECK(at >= 0 && entry.cmd.live_log.track == 0);
  at = find_log_entry(buf, entries, at + 1, LE_PLOG_LIVE_TRACK, &entry);
  CHECK(at >= 0 && entry.cmd.live_log.track == -1);
  lt_free(x);
}

static void test_live_api_guards(void) {
  printf("test_live_api_guards\n");
  lt* x = lt_new(64, 0);
  CHECK(le_engine_set_track_monitor_through(NULL, 0, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_track_monitor_through(x->e, -1, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_track_monitor_through(x->e, LE_MAX_TRACKS, 0) ==
        LE_ERR_INVALID);
  CHECK(le_engine_set_track_monitor_through(x->e, 0, 3) == LE_ERR_INVALID);
  CHECK(le_engine_set_armed_track(x->e, -2) == LE_ERR_INVALID);
  CHECK(le_engine_set_armed_track(x->e, LE_MAX_TRACKS) == LE_ERR_INVALID);
  CHECK(le_engine_set_monitor_while_recording(x->e, LE_MAX_MONITORED_INPUTS,
                                              1) == LE_ERR_INVALID);
  /* A reconfigure starts from the defaults. */
  lt_mode(x, 0, LE_MONITOR_THROUGH_ARMED);
  lt_arm(x, 0);
  lt_run(x, 1000);
  CHECK(le_engine_configure(x->e, LT_SR, 2, 2, LT_SR) == LE_OK);
  CHECK(load_i32(&x->e->live.a_mode[0]) == LE_MONITOR_THROUGH_OFF);
  CHECK(load_i32(&x->e->live.a_armed) == 0);
  CHECK(x->e->live.sounding == 0u);
  lt_free(x);
}

static void run_live_track_tests(void) {
  test_live_when_armed();
  test_live_when_recording();
  test_live_track_order();
  test_live_waiting();
  test_live_while_recording_input();
  test_live_count_in();
  test_live_track_not_heard();
  test_live_stop_mark();
  test_live_stop_over_a_waiting_mute();
  test_live_input_let_go();
  test_live_second_take_starts_clean();
  test_live_take_image_moves_without_a_step();
  test_live_is_the_same_on_any_split();
  test_live_recordings_do_not_change();
  test_live_matches_playback();
  test_live_trim_and_a_post_effect();
  test_live_solo_in_a_take();
  test_live_echoes_ring_on();
  test_live_stop_with_a_pre_delay();
  test_live_and_prints();
  test_live_sources();
  test_live_latency_counts_both_chains();
  test_live_is_logged();
  test_live_log_waits_for_room();
  test_live_api_guards();
}
