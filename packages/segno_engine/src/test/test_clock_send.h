/*
 * test_clock_send.h - when an output gets its clock (#1228 Part 6;
 * le_clock_send.h), on a clock of the test's own: each step sends what is
 * due and goes to the time it was told to come back at.
 */
#include <math.h>

#include "le_clock_send.h"

typedef struct cs_log {
  int n;
  uint8_t b[4096];
  uint64_t t[4096];
} cs_log;

/* Runs the output from `from` to `to` ns against one anchor. */
static void cs_run(le_clock_out* o, const le_clock_out_config* c,
                   const le_clock_anchor* a, uint64_t from, uint64_t to,
                   cs_log* log) {
  uint64_t now = from;
  while (now <= to) {
    uint64_t wake = 0;
    const uint8_t b = le_clock_send_due(o, c, a, now, &wake);
    if (b == 0) {
      CHECK(wake > now);
      if (wake > to) return;
      now = wake;
    } else if (log->n < 4096) {
      log->b[log->n] = b;
      log->t[log->n++] = now;
    }
  }
}

/* The k-th tick's time in the log, or 0. */
static uint64_t cs_tick(const cs_log* log, int k) {
  for (int i = 0; i < log->n; ++i) {
    if (log->b[i] == LE_MIDI_CLOCK_TICK && k-- == 0) return log->t[i];
  }
  return 0;
}

static int cs_count(const cs_log* log, uint8_t b) {
  int n = 0;
  for (int i = 0; i < log->n; ++i) n += log->b[i] == b;
  return n;
}

/* 120 BPM in 4/4 at 48 kHz: 1000 frames a tick. The music starts at 1 s and
 * is heard 128 frames later. */
static le_clock_anchor cs_anchor(void) {
  const le_clock_anchor a = {1,
                             1,
                             0,
                             0.0,
                             1e9 + 128.0 / 48000.0 * 1e9,
                             1e9 * 1000.0 / 48000.0,
                             96};
  return a;
}

static void test_send_due_times(void) {
  printf("test_send_due_times\n");
  const struct {
    int32_t offset;
    uint64_t start, tick0, tick1, tick3;
  } want[] = {
      {0, 1001666667, 1002666667, 1023500000, 1065166667},
      {10, 1011666667, 1012666667, 1033500000, 1075166667},
      /* Past due when the start is known: at once, 1 ms apart. */
      {-7, 1000000000, 1001000000, 1016500000, 1058166667},
  };
  for (int i = 0; i < 3; ++i) {
    le_clock_out o = {0};
    const le_clock_out_config c = {1, 1, want[i].offset};
    const le_clock_anchor a = cs_anchor();
    static cs_log log;
    log.n = 0;
    cs_run(&o, &c, &a, 1000000000, 1200000000, &log);
    CHECK(log.b[0] == LE_MIDI_CLOCK_START && log.t[0] == want[i].start);
    CHECK(log.b[1] == LE_MIDI_CLOCK_TICK && log.t[1] == want[i].tick0);
    CHECK(cs_tick(&log, 1) == want[i].tick1);
    CHECK(cs_tick(&log, 3) == want[i].tick3);
    CHECK(cs_count(&log, LE_MIDI_CLOCK_START) == 1);
    CHECK(o.late == 0);
  }
}

/* The ticks before the stop's moment go out, then Stop at that moment. */
static void test_send_stop(void) {
  printf("test_send_stop\n");
  le_clock_out o = {0};
  const le_clock_out_config c = {1, 1, 10};
  le_clock_anchor a = cs_anchor();
  static cs_log log;
  log.n = 0;
  cs_run(&o, &c, &a, 1000000000, 1100000000, &log);
  a.active = 0; /* tick 6.5 is the last of the music */
  a.t_ns += 6.5 * a.ns_per_tick;
  a.ticks = 6.5;
  const uint64_t stop = (uint64_t)llround(a.t_ns + 10e6);
  cs_run(&o, &c, &a, 1138000000, 2000000000, &log);
  CHECK(cs_count(&log, LE_MIDI_CLOCK_TICK) == 7);
  CHECK(cs_count(&log, LE_MIDI_CLOCK_STOP) == 1);
  CHECK(log.b[log.n - 1] == LE_MIDI_CLOCK_STOP && log.t[log.n - 1] == stop);
  /* The next start is a new count. */
  a = cs_anchor();
  a.epoch = 2;
  a.t_ns += 2e9;
  log.n = 0;
  cs_run(&o, &c, &a, 3000000000, 3050000000, &log);
  CHECK(log.n == 3 && log.b[0] == LE_MIDI_CLOCK_START);
  CHECK(log.t[1] == 3012666667);
}

/* A start straight after a stop: the Stop still comes first. */
static void test_send_restart(void) {
  printf("test_send_restart\n");
  le_clock_out o = {0};
  const le_clock_out_config c = {1, 1, 0};
  le_clock_anchor a = cs_anchor();
  static cs_log log;
  log.n = 0;
  cs_run(&o, &c, &a, 1000000000, 1100000000, &log);
  a.epoch = 2;
  a.t_ns = 1.11e9;
  log.n = 0;
  cs_run(&o, &c, &a, 1101000000, 1111000000, &log);
  CHECK(log.n == 3);
  CHECK(log.b[0] == LE_MIDI_CLOCK_STOP && log.t[0] == 1101000000);
  CHECK(log.b[1] == LE_MIDI_CLOCK_START && log.t[1] == 1109000000);
  CHECK(log.b[2] == LE_MIDI_CLOCK_TICK && log.t[2] == 1110000000);
}

static void test_send_switches(void) {
  printf("test_send_switches\n");
  const le_clock_anchor a = cs_anchor();
  static cs_log log;
  /* Clock off, whatever Play/Stop says. */
  le_clock_out o = {0};
  le_clock_out_config c = {0, 1, 0};
  log.n = 0;
  cs_run(&o, &c, &a, 1000000000, 1200000000, &log);
  CHECK(log.n == 0);
  /* Clock on its own. */
  c = (le_clock_out_config){1, 0, 0};
  cs_run(&o, &c, &a, 1000000000, 1100000000, &log);
  CHECK(log.n == 5 && cs_count(&log, LE_MIDI_CLOCK_TICK) == 5);
  /* Play/Stop on while it runs: Start before the next bar's first tick. */
  c.play_stop = 1;
  log.n = 0;
  cs_run(&o, &c, &a, 1100000001, 1240000000, &log);
  CHECK(cs_count(&log, LE_MIDI_CLOCK_START) == 0);
  le_clock_anchor b = a; /* tick 90, as a later block says it */
  b.ticks = 90.0;
  b.t_ns += 90.0 * b.ns_per_tick;
  cs_run(&o, &c, &b, 1240000001, 3010000000, &log);
  CHECK(cs_count(&log, LE_MIDI_CLOCK_START) == 1);
  for (int i = 1; i + 1 < log.n; ++i) {
    if (log.b[i] != LE_MIDI_CLOCK_START) continue;
    CHECK(log.t[i + 1] == 3002666667 && log.t[i] == 3001666667);
  }
  /* Clock off again: Stop at once, and nothing more. */
  c.clock = 0;
  log.n = 0;
  cs_run(&o, &c, &b, 3010000001, 3200000000, &log);
  CHECK(log.n == 1 && log.b[0] == LE_MIDI_CLOCK_STOP);
  CHECK(log.t[0] == 3010000001);
  /* The same when Play/Stop goes off with it. */
  o = (le_clock_out){0};
  c = (le_clock_out_config){1, 1, 0};
  log.n = 0;
  cs_run(&o, &c, &a, 1000000000, 1100000000, &log);
  c = (le_clock_out_config){0, 0, 0};
  log.n = 0;
  cs_run(&o, &c, &a, 1100000001, 1200000000, &log);
  CHECK(log.n == 1 && log.b[0] == LE_MIDI_CLOCK_STOP);
}

/* A tempo change moves the ticks that have not gone out, none twice. */
static void test_send_tempo_change(void) {
  printf("test_send_tempo_change\n");
  le_clock_out o = {0};
  const le_clock_out_config c = {1, 1, 0};
  le_clock_anchor a = cs_anchor();
  static cs_log log;
  log.n = 0;
  const double end = a.t_ns + 480.0 * a.ns_per_tick; /* tick 480, 10 s on */
  for (int k = 0; k < 480 + 90; k += 5) { /* an anchor every 5 ticks */
    if (k == 480) a.ns_per_tick = 60e9 / 121.0 / 24.0;
    cs_run(&o, &c, &a, (uint64_t)(a.t_ns - 2.7e6),
           (uint64_t)(a.t_ns + 5.0 * a.ns_per_tick - 2.8e6), &log);
    a.t_ns += 5.0 * a.ns_per_tick;
    a.ticks += 5.0;
  }
  for (int k = 0; k < 480 + 90; ++k) {
    const double due = k < 480 ? end - (480 - k) * (1e9 / 48.0)
                               : end + (k - 480) * a.ns_per_tick;
    CHECK(fabs((double)cs_tick(&log, k) - due) <= 1.0);
  }
}

/* A new offset is reached at 1 ms a beat. */
static void test_send_offset_slew(void) {
  printf("test_send_offset_slew\n");
  le_clock_out o = {0};
  le_clock_out_config c = {1, 1, 0};
  le_clock_anchor a = cs_anchor();
  static cs_log log;
  log.n = 0;
  uint64_t now = 1000000000;
  const double first = a.t_ns;
  for (int k = 0; k < 480; ++k) {
    if (k == 48) c.offset_ms = 5;
    if (k == 240) c.offset_ms = -10;
    const uint64_t to = now + 20833333;
    cs_run(&o, &c, &a, now, to, &log);
    now = to + 1;
    a.ticks += 1.0;
    a.t_ns += a.ns_per_tick;
  }
  double before = 0.0;
  for (int k = 0; k < 470; ++k) {
    const double off = (double)cs_tick(&log, k) - first - k * a.ns_per_tick;
    CHECK(fabs(off - before) <= 1e6 / 24.0 + 2.0);
    before = off;
    if (k == 47) CHECK(fabs(off) <= 1.0);
    if (k == 200) CHECK(fabs(off - 5e6) <= 1.0);
  }
  CHECK(before < -4e6);
}

/* The audio stopped without a word: no ticks into the silence. When it is
 * back, the output joins at the next tick and starts at the next bar. */
static void test_send_stale(void) {
  printf("test_send_stale\n");
  le_clock_out o = {0};
  const le_clock_out_config c = {1, 1, 0};
  le_clock_anchor a = cs_anchor();
  static cs_log log;
  log.n = 0;
  cs_run(&o, &c, &a, 1000000000, 3000000000, &log);
  CHECK(cs_count(&log, LE_MIDI_CLOCK_STOP) == 1);
  CHECK(log.b[log.n - 1] == LE_MIDI_CLOCK_STOP);
  CHECK(log.t[log.n - 1] <= 1280000000);
  a.ticks = 90.5;
  a.t_ns = 5e9;
  log.n = 0;
  cs_run(&o, &c, &a, 5000000000, 5130000000, &log);
  CHECK(log.b[0] == LE_MIDI_CLOCK_TICK);
  CHECK(log.t[0] == 5010416667);
  CHECK(log.b[5] == LE_MIDI_CLOCK_START && log.b[6] == LE_MIDI_CLOCK_TICK);
  CHECK(log.t[6] - log.t[5] == 1000000);
}

/* A scheduler that did not run: late ticks are counted and still sent; one a
 * beat behind joins afresh instead. */
static void test_send_late(void) {
  printf("test_send_late\n");
  le_clock_out o = {0};
  const le_clock_out_config c = {1, 1, 0};
  le_clock_anchor a = cs_anchor();
  static cs_log log;
  log.n = 0;
  cs_run(&o, &c, &a, 1000000000, 1005000000, &log);
  cs_run(&o, &c, &a, 1070000000, 1120000000, &log);
  CHECK(o.late == 3);
  CHECK(cs_tick(&log, 1) == 1070000000);
  CHECK(cs_tick(&log, 2) == 1071000000);
  CHECK(cs_tick(&log, 4) == 1086000000);
  a.ticks = 40.0;
  a.t_ns += 40.0 * a.ns_per_tick;
  log.n = 0;
  cs_run(&o, &c, &a, 1838000000, 1858000000, &log);
  CHECK(log.n == 2 && log.b[0] == LE_MIDI_CLOCK_STOP);
  CHECK(log.b[1] == LE_MIDI_CLOCK_TICK);
}

/* An output handle that is not open names no device, and closing one takes
 * it off the engine first. */
static int g_cs_detached;
static void cs_detach(le_midi_out_port* p) {
  g_cs_detached++;
  p->detach = NULL;
}
static void test_midi_out_close_detaches(void) {
  printf("test_midi_out_close_detaches\n");
  le_midi_out* m = le_midi_out_create();
  le_midi_out_port* p = (le_midi_out_port*)(void*)m;
  const uint8_t b = LE_MIDI_CLOCK_TICK;
  CHECK(p->device[0] == '\0');
  CHECK(p->send(p, &b, 1) == LE_ERR_DEVICE);
  CHECK(le_midi_out_open(m, "no-such-output-xyz") == LE_ERR_DEVICE);
  CHECK(p->device[0] == '\0');
  p->detach = cs_detach;
  le_midi_out_close(m);
  CHECK(g_cs_detached == 1);
  p->detach = cs_detach;
  le_midi_out_destroy(m);
  CHECK(g_cs_detached == 2);
}

static void run_clock_send_tests(void) {
  test_send_due_times();
  test_send_stop();
  test_send_restart();
  test_send_switches();
  test_send_tempo_change();
  test_send_offset_slew();
  test_send_stale();
  test_send_late();
  test_midi_out_close_detaches();
}
