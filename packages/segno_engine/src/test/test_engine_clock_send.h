/* Clock send through the engine (#1228 Part 6): what each output gets, and
 * when, against where the loop is. The audio and the scheduler run on one
 * fake clock: after each block the scheduler's pass runs at the times it asks
 * for until the next block is due.
 *
 * Included by test_engine_core.c after test_engine_clock.h. */

#include "engine_clock_send.h"

typedef struct es_out {
  le_midi_out_port port; /* first, as in le_midi_out */
  int n;
  uint8_t b[16384];
  uint64_t t[16384];
  double at[16384];       /* the loop's tick then, by the last block */
  mi_fake_capture* cable; /* the capture it is plugged into */
} es_out;

/* Runs once, inside the next send. */
static void (*es_on_send)(void);

static double es_line_ticks, es_line_ns, es_line_period;

static int32_t es_send(le_midi_out_port* p, const uint8_t* data, int32_t len) {
  es_out* o = (es_out*)(void*)p;
  if (es_on_send != NULL) {
    void (*const hook)(void) = es_on_send;
    es_on_send = NULL;
    hook();
  }
  if (o->cable != NULL) {
    (void)le_midi_sink_push(&o->cable->sink, data[0], len > 1 ? data[1] : 0,
                            len > 2 ? data[2] : 0, ec_now_ns);
  }
  for (int32_t i = 0; i < len && o->n < 16384; ++i) {
    o->b[o->n] = data[i];
    o->at[o->n] = es_line_period > 0.0
                      ? es_line_ticks +
                            ((double)ec_now_ns - es_line_ns) / es_line_period
                      : 0.0;
    o->t[o->n++] = ec_now_ns;
  }
  return LE_OK;
}

static le_midi_out* es_open(es_out* o, const char* device) {
  memset(o, 0, sizeof(*o));
  o->port.send = es_send;
  strcpy(o->port.device, device);
  return (le_midi_out*)(void*)o;
}

static int es_count(const es_out* o, uint8_t b) {
  int n = 0;
  for (int i = 0; i < o->n; ++i) n += o->b[i] == b;
  return n;
}

#define ES_T0 10000000000.0
static double es_time(const le_engine* e) {
  return ES_T0 + (double)e->frame_clock * 1e9 / 48000.0;
}

/* Where the loop is heard, for es_out.at; `per` frames a tick. */
static void es_line(le_engine* e, double per) {
  es_line_period = per * 1e9 / 48000.0;
  es_line_ticks = (double)e->clock.position / per;
  es_line_ns = es_time(e) + CT_LOUT * 1e9 / 48000.0;
}

static void es_scheduler(le_engine* e, double until) {
  for (int i = 0; i < 1000; ++i) {
    const uint64_t wake = le_clock_send_pass(e);
    if ((double)wake > until) return;
    CHECK(wake > ec_now_ns);
    ec_now_ns = wake;
  }
  CHECK(!"the scheduler does not come to rest");
}

/* `ticks`: ticks in a lap of the loop, 0 for no line. */
static void es_run(le_engine* e, int frames, int ticks) {
  float in[128], out[128];
  for (int at = 0; at < frames;) {
    const int n = frames - at < 128 ? frames - at : 128;
    ec_now_ns = (uint64_t)llround(es_time(e));
    for (int i = 0; i < n; ++i) in[i] = ct_in(e->frame_clock + (uint64_t)i);
    le_engine_process(e, out, in, (uint32_t)n);
    if (ticks > 0) es_line(e, (double)e->clock.length / ticks);
    es_scheduler(e, es_time(e));
    at += n;
  }
}

/* `len` frames of loop at `bpm` over `beats` in `mode`, stopped, and an
 * output on slot 0 with Clock and Play/Stop. `len` 0 for no loop. */
static le_engine* es_rig(es_out* o, int32_t mode, int len, float bpm,
                         int beats) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000000) == LE_OK);
  le_engine_set_now_fn_for_test(e, ec_now, NULL);
  e->output_latency_frames = CT_LOUT;
  static float pcm[CT_LEN];
  for (int i = 0; i < len; ++i) pcm[i] = ct_pcm(i);
  CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
  drain(e);
  if (bpm > 0.0f) {
    CHECK(le_engine_restore_tempo(e, bpm, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  }
  if (len > 0) {
    const int own = mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_FREE;
    CHECK(le_engine_import_track(e, 0, pcm, len) == LE_OK);
    CHECK(le_engine_commit_session(e, own ? 0 : len, own ? 0 : beats) ==
          LE_OK);
  }
  drain(e);
  if (o != NULL) {
    CHECK(le_engine_attach_midi_out(e, 0, es_open(o, "out")) == LE_OK);
    CHECK(le_engine_set_clock_output(e, 0, 1, 1, 0) == LE_OK);
  }
  es_line_period = 0.0;
  return e;
}

/* Ticks at whole ticks of the loop, one by one, from `from`. */
static void es_check_ticks(const es_out* o, int from, int lap) {
  int bad = 0, next = from;
  for (int i = 0; i < o->n; ++i) {
    if (o->b[i] != LE_MIDI_CLOCK_TICK) continue;
    double off = o->at[i] - next++;
    off -= lap * round(off / lap);
    bad += fabs(off) > 1e-4;
  }
  CHECK(bad == 0);
}

static void test_clock_send_arguments(void) {
  printf("test_clock_send_arguments\n");
  static es_out o, p;
  le_engine* e = es_rig(NULL, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
  le_midi_out* out = es_open(&o, "out");
  CHECK(le_engine_attach_midi_out(NULL, 0, out) == LE_ERR_INVALID);
  CHECK(le_engine_attach_midi_out(e, 0, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_attach_midi_out(e, -1, out) == LE_ERR_INVALID);
  CHECK(le_engine_attach_midi_out(e, LE_MAX_MIDI_OUTS, out) == LE_ERR_INVALID);
  CHECK(le_engine_attach_midi_out(e, 0, es_open(&p, "")) == LE_ERR_DEVICE);
  CHECK(le_engine_detach_midi_out(NULL, 0) == LE_ERR_INVALID);
  CHECK(le_engine_detach_midi_out(e, LE_MAX_MIDI_OUTS) == LE_ERR_INVALID);
  CHECK(le_engine_detach_midi_out(e, 3) == LE_OK);
  CHECK(le_engine_set_clock_output(NULL, 0, 1, 1, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_output(e, -1, 1, 1, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_output(e, LE_MAX_MIDI_OUTS, 1, 1, 0) ==
        LE_ERR_INVALID);
  CHECK(le_engine_set_clock_output(e, 0, 2, 1, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_output(e, 0, 1, -1, 0) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_output(e, 0, 1, 1, 11) == LE_ERR_INVALID);
  CHECK(le_engine_set_clock_output(e, 0, 1, 1, -11) == LE_ERR_INVALID);
  /* Attached and never set: silent, and the audio thread does nothing. */
  CHECK(le_engine_attach_midi_out(e, 0, out) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 48000, 0);
  CHECK(o.n == 0 && !e->clock_send.armed && e->clock_send.a_seq == 0u);
  /* Set with nothing attached: the same. */
  CHECK(le_engine_set_clock_output(e, 5, 1, 1, 0) == LE_OK);
  es_run(e, 1280, 0);
  CHECK(!e->clock_send.armed);
  /* The setting waits for an output, and outlives it and a configure. */
  CHECK(le_engine_attach_midi_out(e, 5, out) == LE_OK);
  CHECK(e->clock_send.slots[0].out == NULL); /* it moved */
  es_run(e, 96000, 0);
  CHECK(es_count(&o, LE_MIDI_CLOCK_TICK) > 90);
  CHECK(es_count(&o, LE_MIDI_CLOCK_STOP) == 0);
  CHECK(le_engine_configure(e, 48000, 1, 1, 100000) == LE_OK);
  es_scheduler(e, (double)ec_now_ns + 1e7);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  CHECK(o.b[o.n - 1] == LE_MIDI_CLOCK_STOP);
  CHECK(e->clock_send.slots[5].config.clock == 1);
  /* Another output takes the slot. */
  CHECK(le_engine_attach_midi_out(e, 5, es_open(&p, "p")) == LE_OK);
  CHECK(o.port.detach == NULL && o.port.engine == NULL);
  le_engine_destroy(e);
  CHECK(p.port.detach == NULL);
}

static void test_clock_send_modes(void) {
  printf("test_clock_send_modes\n");
  const struct {
    int32_t mode;
    int sends;
  } modes[] = {{LE_LOOPER_MODE_MULTI, 1}, {LE_LOOPER_MODE_SYNC, 1},
               {LE_LOOPER_MODE_BAND, 1},  {LE_LOOPER_MODE_SONG, 0},
               {LE_LOOPER_MODE_FREE, 0}};
  for (int i = 0; i < 5; ++i) {
    static es_out o;
    le_engine* e = es_rig(&o, modes[i].mode, 96000, 120.0f, 4);
    es_run(e, 12800, 0);
    CHECK(o.n == 0); /* stopped */
    CHECK(le_engine_play(e, 0) == LE_OK);
    es_run(e, 240000, 96);
    CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
    CHECK(le_engine_stop_track(e, 0) == LE_OK);
    const double stop = es_time(e) + CT_LOUT * 1e9 / 48000.0;
    es_run(e, 24000, 0);
    if (!modes[i].sends) {
      CHECK(o.n == 0);
      le_engine_destroy(e);
      continue;
    }
    /* Start, 1 ms, the downbeat, and on; Stop as the stop is heard. */
    CHECK(o.b[0] == LE_MIDI_CLOCK_START && o.b[1] == LE_MIDI_CLOCK_TICK);
    CHECK(o.t[1] - o.t[0] == 1000000);
    CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
    CHECK(es_count(&o, LE_MIDI_CLOCK_STOP) == 1);
    CHECK(o.b[o.n - 1] == LE_MIDI_CLOCK_STOP);
    CHECK(fabs((double)o.t[o.n - 1] - stop) <= 1000.0);
    CHECK(es_count(&o, LE_MIDI_CLOCK_TICK) == 240);
    es_check_ticks(&o, 0, 96);
    CHECK(mi_snapshot(e).clock_send_late_ticks == 0u);
    le_engine_destroy(e);
  }
}

/* Two outputs of one engine: an offset of its own each, and no Start or Stop
 * where Play/Stop is off. */
static void test_clock_send_per_output(void) {
  printf("test_clock_send_per_output\n");
  static es_out o, p, q;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
  CHECK(le_engine_set_clock_output(e, 1, 1, 0, 10) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 1, es_open(&p, "p")) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 2, es_open(&q, "q")) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 96000, 96);
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  es_run(e, 24000, 0);
  CHECK(q.n == 0);
  CHECK(p.n == 96 && es_count(&p, LE_MIDI_CLOCK_TICK) == 96);
  CHECK(o.n == 98);
  int bad = 0;
  for (int i = 0; i < 96; ++i) {
    bad += llabs((long long)(p.t[i] - o.t[i + 1]) - 10000000) > 2;
  }
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* The clock stays on the loop's beats through a tempo change and a jump of
 * the loop's position, with no tick lost or added; one that puts it more than
 * a sixteenth out starts it again. */
static void test_clock_send_retime_and_slip(void) {
  printf("test_clock_send_retime_and_slip\n");
  static es_out o;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 192000, 120.0f, 8);
  cl_follow(e, -1, 1);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 480000, 192);
  CHECK(le_engine_set_tempo(e, 121.0f) == LE_OK);
  es_run(e, 480000, 192);
  CHECK(abs(e->clock.length - 190413) <= 1);
  e->clock.position += 96; /* 2 ms, as a slip moves it */
  es_run(e, 48000, 192);
  e->clock.position -= 96;
  es_run(e, 48000, 192);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  CHECK(es_count(&o, LE_MIDI_CLOCK_STOP) == 0);
  /* A move the scheduler hears of after the tick went out shows as an error
   * of that one tick, no more than the move. */
  int off = 0;
  for (int i = 1; i < o.n; ++i) {
    double d = o.at[i] - (i - 1);
    d -= 192.0 * round(d / 192.0);
    off += fabs(d) > 1e-4;
    CHECK(fabs(d) < 0.11);
  }
  CHECK(off <= 2);
  CHECK(mi_snapshot(e).clock_send_late_ticks == 0u);
  /* A jump of a beat: a new count from where the loop is now. */
  const int n = o.n;
  e->clock.position = 47000;
  es_run(e, 190000, 192);
  CHECK(o.b[n] == LE_MIDI_CLOCK_STOP);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 2);
  for (int i = n; i < o.n - 1; ++i) {
    if (o.b[i] != LE_MIDI_CLOCK_START) continue;
    double d = o.at[i + 1] / 96.0;
    CHECK(fabs(d - round(d)) < 1e-4); /* on a bar line */
  }
  le_engine_destroy(e);
}

/* A first take: nothing in the count-in, Start at its first frame, and one
 * clock through its end into the loop. */
static void test_clock_send_first_take(void) {
  printf("test_clock_send_first_take\n");
  static es_out o;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 0, 120.0f, 0);
  CHECK(record_start_count(e, 1) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  es_run(e, 95000, 0);
  CHECK(e->count_in_total > 0 && o.n == 0);
  while (ct_state(e, 0) != LE_TRACK_RECORDING) es_run(e, 128, 0);
  const double begin =
      es_time(e) + (CT_LOUT - e->tracks[0].record_pos) * 1e9 / 48000.0;
  /* Pressed 50 ms late: the loop is a little longer than its bar. */
  es_run(e, 98400 - e->tracks[0].record_pos, 0);
  CHECK(o.b[0] == LE_MIDI_CLOCK_START);
  CHECK(fabs((double)o.t[1] - begin) <= 1000.0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  es_run(e, 1280, 0);
  CHECK(ct_state(e, 0) == LE_TRACK_PLAYING);
  const int n = es_count(&o, LE_MIDI_CLOCK_TICK), at = o.n;
  es_run(e, 192000, 96);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  CHECK(es_count(&o, LE_MIDI_CLOCK_STOP) == 0);
  /* The count is the loop's: the ticks go on, on its beats. */
  int bad = 0;
  for (int i = at; i < o.n; ++i) {
    double d = o.at[i] - (n + i - at);
    d -= 96.0 * round(d / 96.0);
    bad += fabs(d) > 1e-4;
  }
  CHECK(bad == 0);
  le_engine_destroy(e);
}

/* A first take that sets the tempo itself has none to send while it runs, nor
 * while the beat analysis may still correct it. Then the ticks begin at once,
 * and Start comes at the bar line. */
static void test_clock_send_first_take_without_tempo(void) {
  printf("test_clock_send_first_take_without_tempo\n");
  static es_out o;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 0, 0.0f, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  es_run(e, 96000, 0);
  CHECK(o.n == 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  while (e->clock.length == 0) es_run(e, 128, 0);
  /* The analysis works on a thread of its own: hold its answer back. */
  e->clock_send.active = 0;
  e->ana_wait = 1;
  le_clock_send_begin(e, (uint64_t)llround(es_time(e)));
  le_clock_send_end(e, 128, 1);
  CHECK(!e->clock_send.active);
  while (e->ana_wait) es_run(e, 128, 0);
  const int lap = e->grid_total_beats * 24;
  CHECK(lap > 0);
  es_run(e, 240000, lap);
  CHECK(o.b[0] == LE_MIDI_CLOCK_TICK);
  int first = 0;
  while (o.at[first] <= 0.0) first++; /* sent before es_run had the lap */
  int bad = 0;
  for (int i = first; i < o.n; ++i) {
    if (o.b[i] == LE_MIDI_CLOCK_TICK) {
      bad += fabs(o.at[i] - round(o.at[i])) > 1e-4;
    } else {
      CHECK(o.b[i] == LE_MIDI_CLOCK_START);
      CHECK(fabs(o.at[i + 1] - 96.0 * round(o.at[i + 1] / 96.0)) < 1e-4);
    }
  }
  CHECK(bad == 0);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  le_engine_destroy(e);
}

/* 7/8: 12 ticks to the beat, which is an eighth, and 84 to the bar. An output
 * that joins gets the clock at once and Start at the bar line. */
static void test_clock_send_joins(void) {
  printf("test_clock_send_joins\n");
  static es_out o;
  le_engine* e = es_rig(NULL, LE_LOOPER_MODE_MULTI, 0, 0.0f, 0);
  static float pcm[CT_LEN];
  CHECK(le_engine_set_time_signature(e, 7, 8) == LE_OK);
  drain(e);
  /* 240 eighths a minute: a bar is 84000 frames, a tick 1000. */
  CHECK(le_engine_restore_tempo(e, 240.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
  CHECK(le_engine_import_track(e, 0, pcm, 168000) == LE_OK);
  CHECK(le_engine_commit_session(e, 168000, 14) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 20480, 0);
  CHECK(le_engine_set_clock_output(e, 0, 1, 1, 0) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 0, es_open(&o, "out")) == LE_OK);
  es_run(e, 150000, 168);
  const int first = (int)llround(o.at[0]);
  CHECK(o.b[0] == LE_MIDI_CLOCK_TICK && first >= 20 && first <= 22);
  es_check_ticks(&o, first, 168);
  CHECK(o.b[84 - first] == LE_MIDI_CLOCK_START);
  CHECK(fabs(o.at[85 - first] - 84.0) < 1e-4);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  /* Detached: its Stop, and nothing after. */
  CHECK(le_engine_detach_midi_out(e, 0) == LE_OK);
  CHECK(o.b[o.n - 1] == LE_MIDI_CLOCK_STOP);
  const int n = o.n;
  es_run(e, 24000, 0);
  CHECK(o.n == n);
  CHECK(!e->clock_send.armed && !e->clock_send.active);
  le_engine_destroy(e);
}

/* The source's messages go to the other outputs as they come, in every mode;
 * never to the device they come from, and never to one whose device is not
 * known to be another. */
static void test_clock_send_relay(void) {
  printf("test_clock_send_relay\n");
  for (int mode = 0; mode < 2; ++mode) {
    static es_out back, all, ticks, off;
    mi_fake_capture c;
    le_engine* e =
        es_rig(NULL, mode ? LE_LOOPER_MODE_FREE : LE_LOOPER_MODE_MULTI, 96000,
               120.0f, 4);
    memset(&c, 0, sizeof(c));
    strcpy(c.sink.device, "synth");
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 2) == LE_OK);
    CHECK(le_engine_attach_midi_out(e, 0, es_open(&back, "synth")) == LE_OK);
    CHECK(le_engine_attach_midi_out(e, 1, es_open(&all, "a")) == LE_OK);
    CHECK(le_engine_attach_midi_out(e, 2, es_open(&ticks, "b")) == LE_OK);
    CHECK(le_engine_attach_midi_out(e, 3, es_open(&off, "c")) == LE_OK);
    CHECK(le_engine_set_clock_output(e, 0, 1, 1, 0) == LE_OK);
    CHECK(le_engine_set_clock_output(e, 1, 1, 1, 10) == LE_OK);
    CHECK(le_engine_set_clock_output(e, 2, 1, 0, 0) == LE_OK);
    /* Not the source yet: nothing passes. */
    CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
    es_run(e, 1280, 0);
    CHECK(all.n == 0 && ticks.n == 0);
    CHECK(le_engine_set_clock_sync(e, 2, 0, 0) == LE_OK);
    CHECK(le_engine_play(e, 0) == LE_OK);
    es_run(e, 1280, 0);
    CHECK(all.n == 0); /* Segno's own clock is not sent */
    const uint8_t in[][3] = {{0xF2, 5, 1},    {0xFB, 0, 0}, {0xF8, 0, 0},
                             {0x90, 60, 100}, {0xF8, 0, 0}, {0xFC, 0, 0},
                             {0xFA, 0, 0},    {0xF8, 0, 0}};
    for (int i = 0; i < 8; ++i) {
      ec_now_ns += 1000000;
      CHECK(le_midi_sink_push(&c.sink, in[i][0], in[i][1], in[i][2],
                              ec_now_ns) == 1);
      (void)le_clock_send_pass(e); /* one wake, no block */
      CHECK(ticks.n == (i >= 2) + (i >= 4) + (i >= 7));
    }
    const uint8_t want[] = {0xF2, 5, 1, 0xFB, 0xF8, 0xF8, 0xFC, 0xFA, 0xF8};
    CHECK(all.n == 9 && memcmp(all.b, want, 9) == 0);
    CHECK(es_count(&ticks, 0xF8) == 3);
    CHECK(back.n == 0 && off.n == 0);
    /* Another source: a Stop for what this one started. */
    CHECK(le_engine_set_clock_sync(e, 4, 0, 0) == LE_OK);
    es_run(e, 1280, 0);
    CHECK(all.n == 10 && all.b[9] == 0xFC);
    CHECK(le_engine_set_clock_sync(e, 2, 0, 0) == LE_OK);
    es_run(e, 1280, 0);
    CHECK(le_midi_sink_push(&c.sink, 0xFB, 0, 0, ec_now_ns) == 1);
    es_run(e, 1280, 0);
    CHECK(all.n == 11 && all.b[10] == 0xFB);
    /* Internal again: a Stop for what the source started, then, in Multi,
     * Segno's own clock, for the source's device too. */
    CHECK(le_engine_set_clock_sync(e, -1, 0, 0) == LE_OK);
    es_run(e, 108800, 0); /* past a bar line, where Start goes out */
    CHECK(all.b[11] == 0xFC);
    CHECK((all.n > 12) == (mode == 0) && (back.n > 0) == (mode == 0));
    /* Back to the source while Segno's clock runs: Stop, and the source's
     * device hears no more. The Stop goes before what the source sends. */
    CHECK(le_engine_set_clock_sync(e, 2, 0, 0) == LE_OK);
    es_run(e, 128, 0);
    CHECK(le_midi_sink_push(&c.sink, 0xFA, 0, 0, ec_now_ns) == 1);
    es_run(e, 12800, 0);
    CHECK(all.b[all.n - 2] == 0xFC);
    CHECK(all.b[all.n - 1] == 0xFA);
    const int n = back.n;
    CHECK(es_count(&all, 0xFC) == (mode ? 3 : 4));
    CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
    es_run(e, 1280, 0);
    CHECK(back.n == n);
    /* What the device sent before another took its port is not passed on:
     * the port's name is the new one's. */
    mi_fake_capture other;
    memset(&other, 0, sizeof(other));
    strcpy(other.sink.device, "keys");
    CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
    CHECK(le_engine_attach_midi_input(e, mi_capture(&other), 2) == LE_OK);
    const int last = all.n;
    (void)le_clock_send_pass(e);
    CHECK(back.n == n && all.n == last);
    /* What came as the last output went is not for the next one. */
    CHECK(le_midi_sink_push(&other.sink, 0xFA, 0, 0, ec_now_ns) == 1);
    for (int i = 0; i < 4; ++i) CHECK(le_engine_detach_midi_out(e, i) == LE_OK);
    CHECK(le_engine_attach_midi_out(e, 1, es_open(&all, "a")) == LE_OK);
    (void)le_clock_send_pass(e);
    CHECK(all.n == 0);
    /* A source that says nothing of its device. */
    c.sink.device[0] = '\0';
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 2) == LE_OK);
    const int a = all.n;
    CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
    es_run(e, 1280, 0);
    CHECK(all.n == a);
    le_engine_destroy(e);
  }
}

/* Thru (Part 7): the serial port's output repeats its input and gets no
 * clock, Segno's own or a source's; the others get theirs. */
static void test_clock_send_thru(void) {
  printf("test_clock_send_thru\n");
  static es_out din, usb;
  mi_fake_capture c, other;
  memset(&c, 0, sizeof(c));
  memset(&other, 0, sizeof(other));
  strcpy(c.sink.device, "din:/dev/x");
  strcpy(other.sink.device, "box");
  le_engine* e = es_rig(NULL, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
  _Atomic uint32_t* on = &e->midi_ports[1].a_thru;
  CHECK(le_engine_set_midi_thru(NULL, 0, 1) == LE_ERR_INVALID);
  CHECK(le_engine_set_midi_thru(e, -1, 1) == LE_ERR_INVALID);
  CHECK(le_engine_set_midi_thru(e, LE_MAX_MIDI_OUTS, 1) == LE_ERR_INVALID);
  CHECK(le_engine_set_midi_thru(e, 0, 2) == LE_ERR_INVALID);
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 1) == LE_OK);
  CHECK(le_engine_attach_midi_input(e, mi_capture(&other), 2) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 0, es_open(&din, "din:/dev/x")) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 1, es_open(&usb, "box")) == LE_OK);
  CHECK(le_engine_set_clock_output(e, 0, 1, 1, 0) == LE_OK);
  CHECK(le_engine_set_clock_output(e, 1, 1, 1, 0) == LE_OK);
  CHECK(atomic_load(on) == 0u);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 24000, 0);
  CHECK(din.b[0] == LE_MIDI_CLOCK_START && din.n == usb.n);
  /* On: the Stop it is owed, then what comes in, as it comes. */
  const uint8_t in[] = {0x90, 60, 100, 62, 0xF8, 100, 0xF0, 1, 0xF7};
  CHECK(le_engine_set_midi_thru(e, 0, 1) == LE_OK);
  const uint32_t first = atomic_load(on);
  CHECK(first != 0u && atomic_load(&e->midi_ports[2].a_thru) == 0u);
  int n = din.n;
  CHECK(le_midi_sink_thru(&c.sink, first, in, sizeof(in)));
  (void)le_clock_send_pass(e);
  CHECK(din.n == n + 10 && din.b[n] == LE_MIDI_CLOCK_STOP);
  CHECK(memcmp(din.b + n + 1, in, sizeof(in)) == 0);
  n = din.n;
  const int ticks = es_count(&usb, LE_MIDI_CLOCK_TICK);
  es_run(e, 96000, 0);
  CHECK(din.n == n);
  CHECK(es_count(&usb, LE_MIDI_CLOCK_TICK) == ticks + 96);
  CHECK(es_count(&usb, 0x90) == 0 && es_count(&usb, LE_MIDI_CLOCK_STOP) == 0);
  /* A source's clock is not passed on to it either. */
  CHECK(le_engine_detach_midi_out(e, 1) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 2, es_open(&usb, "usb")) == LE_OK);
  CHECK(le_engine_set_clock_output(e, 2, 1, 1, 0) == LE_OK);
  CHECK(le_engine_set_clock_sync(e, 2, 0, 0) == LE_OK);
  es_run(e, 1280, 0);
  const int before = usb.n;
  CHECK(le_midi_sink_push(&other.sink, 0xFA, 0, 0, ec_now_ns) == 1);
  CHECK(le_midi_sink_push(&other.sink, 0xF8, 0, 0, ec_now_ns) == 1);
  (void)le_clock_send_pass(e);
  CHECK(usb.n == before + 2 && din.n == n);
  /* The serial port as the source: its clock comes back by Thru, once. */
  CHECK(le_engine_set_clock_sync(e, 1, 0, 0) == LE_OK);
  es_run(e, 1280, 0);
  CHECK(le_midi_sink_push(&c.sink, 0xF8, 0, 0, ec_now_ns) == 1);
  CHECK(le_midi_sink_thru(&c.sink, first, (const uint8_t[]){0xF8}, 1));
  (void)le_clock_send_pass(e);
  CHECK(din.n == n + 1 && din.b[n] == 0xF8);
  CHECK(le_engine_set_clock_sync(e, -1, 0, 0) == LE_OK);
  /* Without its input it does not go back to the clock. */
  CHECK(le_engine_detach_midi_input(e, 1) == LE_OK);
  n = din.n + 6; /* the notes it had */
  es_run(e, 96000, 0);
  CHECK(din.n == n);
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 1) == LE_OK);
  CHECK(le_midi_sink_thru(&c.sink, atomic_load(on), in, sizeof(in)));
  (void)le_clock_send_pass(e);
  /* Alone with Thru, the audio thread has no clock to keep. */
  CHECK(le_engine_detach_midi_out(e, 2) == LE_OK);
  CHECK(!atomic_load(&e->clock_send.a_on));
  /* Off: what had come in is not sent, and the clock comes back. */
  const uint32_t again = atomic_load(on);
  CHECK(again != first);
  CHECK(le_midi_sink_thru(&c.sink, again, in, sizeof(in)));
  CHECK(le_engine_set_midi_thru(e, 0, 0) == LE_OK);
  CHECK(atomic_load(on) == 0u);
  CHECK(!le_midi_sink_thru(&c.sink, again, in, sizeof(in)));
  n = din.n;
  CHECK(din.b[n - 2] == 123); /* the notes it had */
  (void)le_clock_send_pass(e);
  CHECK(din.n == n);
  es_run(e, 192000, 0);
  CHECK(es_count(&din, LE_MIDI_CLOCK_START) == 2);
  /* On again is another stretch, and what is left of the last is refused. */
  CHECK(le_engine_set_midi_thru(e, 0, 1) == LE_OK);
  const uint32_t second = atomic_load(on);
  CHECK(second != 0u && second != again);
  CHECK(!le_midi_sink_thru(&c.sink, again, in, sizeof(in)));
  /* The input on another port, then gone to another device. */
  (void)le_clock_send_pass(e);
  CHECK(le_midi_sink_thru(&c.sink, second, in, sizeof(in)));
  CHECK(le_engine_attach_midi_input(e, mi_capture(&other), 1) == LE_OK);
  CHECK(atomic_load(on) == 0u);
  n = din.n;
  (void)le_clock_send_pass(e);
  CHECK(din.n == n);
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 5) == LE_OK);
  CHECK(atomic_load(&e->midi_ports[5].a_thru) != 0u);
  /* The setting outlives the output; what comes in between is not kept. */
  CHECK(le_midi_sink_thru(&c.sink, atomic_load(&e->midi_ports[5].a_thru), in,
                          sizeof(in)));
  CHECK(le_engine_detach_midi_out(e, 0) == LE_OK);
  CHECK(atomic_load(&e->midi_ports[5].a_thru) == 0u);
  CHECK(le_engine_attach_midi_out(e, 0, es_open(&din, "din:/dev/x")) == LE_OK);
  CHECK(atomic_load(&e->midi_ports[5].a_thru) != 0u);
  (void)le_clock_send_pass(e);
  CHECK(din.n == 0);
  /* Thru is the serial port's alone: elsewhere it changes nothing. */
  CHECK(le_engine_set_midi_thru(e, 1, 1) == LE_OK);
  CHECK(le_engine_attach_midi_out(e, 1, es_open(&usb, "box")) == LE_OK);
  CHECK(atomic_load(&e->midi_ports[1].a_thru) == 0u);
  es_run(e, 192000, 0);
  CHECK(es_count(&usb, LE_MIDI_CLOCK_TICK) > 90 && din.n == 0);
  le_engine_destroy(e);
}

/* Thru that ends with a key down: pedal up and All Notes Off, on the channels
 * with notes or controls, however it ends. */
static void test_clock_send_thru_notes(void) {
  printf("test_clock_send_thru_notes\n");
  static es_out din;
  const uint8_t in[] = {0x93, 60, 100, 0xB0, 64, 127, 0xE1, 0, 64};
  const uint8_t off[] = {0xB0, 64, 0, 0xB0, 123, 0,
                         0xB3, 64, 0, 0xB3, 123, 0};
  for (int how = 0; how < 6; ++how) {
    mi_fake_capture c;
    memset(&c, 0, sizeof(c));
    strcpy(c.sink.device, "din:/dev/x");
    le_engine* e = es_rig(NULL, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 1) == LE_OK);
    CHECK(le_engine_set_midi_thru(e, 0, 1) == LE_OK);
    CHECK(le_engine_attach_midi_out(e, 0, es_open(&din, "din:/dev/x")) ==
          LE_OK);
    uint32_t on = atomic_load(&e->midi_ports[1].a_thru);
    CHECK(le_midi_sink_thru(&c.sink, on, in, sizeof(in)));
    (void)le_clock_send_pass(e);
    CHECK(din.n == 9);
    const uint32_t woke = atomic_load(&e->clock_send.a_wake);
    int p = 1;
    switch (how) {
      case 0: CHECK(le_engine_set_midi_thru(e, 0, 0) == LE_OK); break;
      case 1: CHECK(le_engine_detach_midi_out(e, 0) == LE_OK); break;
      case 2: CHECK(le_engine_detach_midi_input(e, 1) == LE_OK); break;
      case 3: le_midi_sink_unbind(&c.sink, 0); break; /* as closing it does */
      case 4: p = 4; /* fall through */
      default:
        CHECK(le_engine_attach_midi_input(e, mi_capture(&c), p) == LE_OK);
    }
    CHECK(how == 1 || atomic_load(&e->clock_send.a_wake) != woke);
    (void)le_clock_send_pass(e);
    CHECK(din.n == 21 && memcmp(din.b + 9, off, sizeof(off)) == 0);
    /* Once; and the input goes on as another stretch where it is back. */
    (void)le_clock_send_pass(e);
    CHECK(din.n == 21);
    if (how >= 4) {
      CHECK(!le_midi_sink_thru(&c.sink, on, in, sizeof(in)));
      on = atomic_load(&e->midi_ports[p].a_thru);
      CHECK(le_midi_sink_thru(&c.sink, on, in, sizeof(in)));
      (void)le_clock_send_pass(e);
      CHECK(din.n == 30);
    }
    le_engine_destroy(e);
  }
}

/* One Segno follows another over a cable: its loop is on the same frame. */
static void test_clock_send_to_segno(void) {
  printf("test_clock_send_to_segno\n");
  static es_out o;
  mi_fake_capture c;
  le_engine* b = ct_rig(&c, LE_LOOPER_MODE_MULTI, 1, 192000, 120.0f, 8);
  CHECK(le_engine_stop_track(b, 0) == LE_OK);
  drain(b);
  le_engine* a = es_rig(&o, LE_LOOPER_MODE_MULTI, 192000, 120.0f, 8);
  o.cable = &c;
  b->frame_clock = a->frame_clock;
  es_run(a, 1280, 0);
  b->frame_clock = a->frame_clock;
  CHECK(le_engine_play(a, 0) == LE_OK);
  float in[128] = {0}, out[128];
  int worst = 0;
  for (int k = 0; k < 480000 / 128; ++k) {
    ec_now_ns = (uint64_t)llround(es_time(a));
    le_engine_process(b, out, in, 128);
    es_run(a, 128, 0);
    if (k < 20) continue;
    int d = abs(a->clock.position - b->clock.position);
    if (d > 96000) d = 192000 - d;
    if (d > worst) worst = d;
  }
  CHECK(ct_state(b, 0) == LE_TRACK_PLAYING);
  printf("  %d frames apart at most\n", worst);
  CHECK(worst <= 1);
  CHECK(le_engine_stop_track(a, 0) == LE_OK);
  for (int k = 0; k < 20; ++k) {
    ec_now_ns = (uint64_t)llround(es_time(a));
    le_engine_process(b, out, in, 128);
    es_run(a, 128, 0);
  }
  CHECK(ct_state(b, 0) == LE_TRACK_STOPPED);
  le_engine_destroy(a);
  le_engine_destroy(b);
}

/* A loop doubled while it plays keeps its clock, wherever its count is. */
static void test_clock_send_length_edit(void) {
  printf("test_clock_send_length_edit\n");
  for (int laps = 1; laps < 3; ++laps) {
    static es_out o;
    le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
    CHECK(le_engine_play(e, 0) == LE_OK);
    es_run(e, laps * 96000 + 12800, 96);
    uint64_t id = 0;
    CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK && id);
    es_run(e, 1280, 0);
    CHECK(e->clock.length == 192000);
    es_run(e, 400000, 192);
    CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
    CHECK(es_count(&o, LE_MIDI_CLOCK_STOP) == 0);
    CHECK(o.b[o.n - 1] == LE_MIDI_CLOCK_TICK);
    es_line_period = 0.0;
    int bad = 0;
    for (int i = 2; i < o.n; ++i) { /* one tick after the other */
      bad += llabs((long long)(o.t[i] - o.t[i - 1]) - 20833333) > 2000;
    }
    CHECK(bad == 0);
    le_engine_destroy(e);
  }
}

/* A loop with no bar grid runs at the session's tempo from its start; music
 * that begins again within one block starts the clock again. */
static void test_clock_send_no_grid(void) {
  printf("test_clock_send_no_grid\n");
  static es_out o;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 100000, 120.0f, 0);
  CHECK(e->grid_total_beats == 0);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 230400, 0); /* two laps and a bit */
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  CHECK(es_count(&o, LE_MIDI_CLOCK_STOP) == 0);
  CHECK(es_count(&o, LE_MIDI_CLOCK_TICK) >= 230);
  const int n = o.n;
  e->clock.position = 0; /* a Stop and a Play in one block */
  es_run(e, 12800, 0);
  CHECK(o.b[n] == LE_MIDI_CLOCK_STOP && o.b[n + 1] == LE_MIDI_CLOCK_START);
  le_engine_destroy(e);
}

/* The source changes, and its Start comes, while the scheduler is sending:
 * the Start is passed on all the same. */
static le_engine* es_switch_engine;
static mi_fake_capture* es_switch_capture;
static void es_switch(void) {
  es_switch_engine->clock_source = 2;
  store_i32(&es_switch_engine->a_clock_source, 2);
  le_clock_send_source(es_switch_engine);
  CHECK(le_midi_sink_push(&es_switch_capture->sink, 0xFA, 0, 0, ec_now_ns) ==
        1);
}

static void test_clock_send_source_in_a_pass(void) {
  printf("test_clock_send_source_in_a_pass\n");
  static es_out o;
  mi_fake_capture c;
  memset(&c, 0, sizeof(c));
  strcpy(c.sink.device, "synth");
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
  CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 2) == LE_OK);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 12800, 0);
  es_switch_engine = e;
  es_switch_capture = &c;
  es_on_send = es_switch;
  uint64_t wake = 0;
  for (int i = 0; i < 100 && es_on_send != NULL; ++i) {
    wake = le_clock_send_pass(e);
    if (es_on_send != NULL) ec_now_ns = wake;
  }
  CHECK(wake == 0);
  (void)le_clock_send_pass(e);
  CHECK(o.b[o.n - 2] == LE_MIDI_CLOCK_STOP);
  CHECK(o.b[o.n - 1] == LE_MIDI_CLOCK_START);
  le_engine_destroy(e);
}

/* The audio thread wakes the scheduler when the clock starts, stops or changes
 * its tempo, and never in between. */
static void test_clock_send_wakes(void) {
  printf("test_clock_send_wakes\n");
  static es_out o;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
  cl_follow(e, -1, 1);
  es_run(e, 1280, 0);
  uint32_t wakes = e->clock_send.a_wake;
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 128, 0);
  CHECK(e->clock_send.a_wake == wakes + 1u);
  es_run(e, 192000, 0);
  CHECK(e->clock_send.a_wake == wakes + 1u);
  CHECK(le_engine_set_tempo(e, 121.0f) == LE_OK);
  es_run(e, 96000, 0);
  CHECK(e->clock_send.a_wake == wakes + 2u);
  /* No callback for 300 ms: the outputs get a Stop and the scheduler sleeps
   * until the audio is back. */
  const int n = o.n;
  es_scheduler(e, es_time(e) + 3e8);
  CHECK(o.n > n && o.b[o.n - 1] == LE_MIDI_CLOCK_STOP);
  CHECK(le_clock_send_pass(e) == UINT64_MAX);
  float in[128] = {0}, out[128];
  ec_now_ns = (uint64_t)llround(es_time(e) + 3e8);
  le_engine_process(e, out, in, 128);
  CHECK(e->clock_send.a_wake == wakes + 3u);
  CHECK(le_clock_send_pass(e) != UINT64_MAX);
  es_run(e, 128, 0);
  wakes = e->clock_send.a_wake;
  CHECK(le_engine_stop_track(e, 0) == LE_OK);
  es_run(e, 96000, 0);
  CHECK(e->clock_send.a_wake == wakes + 1u);
  le_engine_destroy(e);
}

/* 10 000 ticks at 300 BPM: each on its beat, one Start, none late. */
static void test_clock_send_long(void) {
  printf("test_clock_send_long\n");
  static es_out o;
  le_engine* e = es_rig(&o, LE_LOOPER_MODE_MULTI, 38400, 300.0f, 4);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 4000128, 96);
  CHECK(es_count(&o, LE_MIDI_CLOCK_TICK) >= 10000);
  CHECK(es_count(&o, LE_MIDI_CLOCK_START) == 1);
  es_check_ticks(&o, 0, 96);
  CHECK(mi_snapshot(e).clock_send_late_ticks == 0u);
  le_engine_destroy(e);
}

static void run_engine_clock_send_tests(void) {
  test_clock_send_arguments();
  test_clock_send_modes();
  test_clock_send_per_output();
  test_clock_send_retime_and_slip();
  test_clock_send_first_take();
  test_clock_send_first_take_without_tempo();
  test_clock_send_joins();
  test_clock_send_relay();
  test_clock_send_thru();
  test_clock_send_thru_notes();
  test_clock_send_to_segno();
  test_clock_send_length_edit();
  test_clock_send_no_grid();
  test_clock_send_source_in_a_pass();
  test_clock_send_wakes();
  test_clock_send_long();
}
