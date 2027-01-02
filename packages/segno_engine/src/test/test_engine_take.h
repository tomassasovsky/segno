/* SEG-300: how long a take can get when the memory is nearly full
 * (engine_take.h). Included by test_engine_core.c after test_engine_clock.h
 * (reuses its helpers and those of test_engine_memory.h).
 *
 * A take that nobody ends meets the end of the memory. It has to end as a loop
 * its mode allows, with everything that was played in the place where it was
 * played, while the other loop plays on in time and unchanged. */

#include "engine_take.h"

#define TAKE_RATE 4000
#define TAKE_MOST (100 * TAKE_RATE)

/* What is played at frame [i]: never silent, and no two seconds alike. */
static float take_sound(int64_t i) {
  uint32_t x = (uint32_t)i * 2654435761u;
  x ^= x >> 15;
  x *= 2246822519u;
  x ^= x >> 13;
  return .1f + .2f * (float)(x >> 16) / 65536.0f;
}

/* [frames] of the sound from [from] on, or of silence when it is negative, with
 * the control side's poll after every block. With [until] it stops once that
 * track no longer waits or records, and returns how many frames it ran. */
static int take_run(le_engine* e, int64_t from, int frames, int32_t until) {
  float in[256], out[512];
  int seen = 0;
  for (int at = 0; at < frames;) {
    const int n = frames - at < 256 ? frames - at : 256;
    for (int i = 0; i < n; ++i) in[i] = from < 0 ? 0.0f : take_sound(from + at + i);
    le_engine_process(e, out, in, (uint32_t)n);
    le_engine_drain_events(e);
    at += n;
    if (until < 0) continue;
    const int32_t st = load_i32(&e->tracks[until].a_state);
    seen |= st == LE_TRACK_RECORDING;
    if (seen && st != LE_TRACK_RECORDING) return at;
  }
  return frames;
}

/* mem_avail_rig, with what the prefaulter fills for a take before anything is
 * written there: the seconds ahead of it, and all of its first Undo step. */
static int64_t take_avail(void) {
  le_engine* e = g_mem_rig;
  int64_t frames = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const le_take_claim* k = &e->takes[c];
    const int32_t len = load_i32(&t->lanes[0].a_len);
    const int32_t master = load_i32(&e->a_master_len);
    int64_t to = (len > master ? len : master) +
                 (int64_t)LE_PREFAULT_AHEAD_SECONDS * e->sample_rate;
    if (to > e->max_loop_frames) to = e->max_loop_frames;
    if (load_i32(&t->a_state) == LE_TRACK_RECORDING) {
      frames += (k->wraps ? (len < master ? master - len : 0) : to - len) *
                k->buffers;
    }
    for (int i = 0; i < t->outstanding_count; ++i) {
      const int32_t s = t->outstanding_slots[i];
      if (t->lanes[0].pool_cap[s] != e->max_loop_frames) continue;
      const int32_t in = mem_filled(t->lanes[0].pool[s], e->max_loop_frames);
      if (to > in) frames += (to - in) * k->buffers;
    }
  }
  return mem_avail_rig() - frames * (int64_t)sizeof(float);
}

typedef struct take_case {
  int32_t mode;
  int32_t base;  /* the length of the other loop, 0 for none */
  int32_t at;    /* where in it Record is pressed */
  int sound;     /* the take waits for the input, so it begins right there */
  int rec_dub;
  int heard;
  int32_t steps; /* overdubs of the other loop: Undo steps that can go */
  int crown;     /* the first track was cleared, and a third holds the loop: 1:
                  * the take is on the second, 2: on the first again */
} take_case;

/* What the loops of [e] take when a session brings them back. */
static int64_t take_loops_opened(le_engine* e) {
  int64_t bytes = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t len = load_i32(&t->lanes[0].a_len);
    const int32_t live = load_i32(&t->lanes[0].a_live);
    for (int32_t l = 0; len > 0 && l < le_lanes_active(t); ++l) {
      bytes += le_engine_import_bytes(e, len, 0, len, 0);
      if (le_slot_heard(e, c, l, live)) {
        bytes += le_engine_import_bytes(e, len, 0, len, 1);
      }
    }
  }
  return bytes;
}

/* What a device could record it can open, also when something else has taken half
 * of the reserve since (SEG-288). The sounds count as gone: they give way. */
static void take_opens_again(le_engine* e) {
  const int64_t budget = g_mem_budget;
  g_mem_budget -= LE_MEM_RESERVE_BYTES / 2;
  CHECK(take_loops_opened(e) > 0);
  CHECK(take_loops_opened(e) <= le_engine_session_room(e, 1));
  g_mem_budget = budget;
}

/* Runs [c] with room for [seconds] of one buffer. Returns how many frames the
 * take kept, 0 when it did not start. */
static int32_t take_meets_the_end(const take_case* c, double seconds) {
  static float before[TAKE_MOST], after[TAKE_MOST], pcm[TAKE_MOST];
  const int32_t ch = c->crown == 2 ? 0 : 1;
  const int32_t other = c->crown ? 2 : 0;
  const int32_t base = c->base;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  drain(e);
  if (c->heard) heard_monitor_reverb(e);
  CHECK(le_engine_set_looper_mode(e, c->mode) == LE_OK);
  drain(e);
  g_mem_rig = e;
  g_mem_budget = MEM_PLENTY;
  le_test_mem_available_hook = take_avail;
  int64_t clock = 0; /* frames since the other loop's top */
  if (base > 0) {
    CHECK(le_engine_record(e, 0) == LE_OK);
    take_run(e, 1 << 24, base, -1);
    CHECK(le_engine_record(e, 0) == LE_OK);
    take_run(e, -1, TAKE_RATE, -1);
    CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == base);
    if (c->crown) {
      CHECK(le_engine_record(e, 2) == LE_OK);
      while (load_i32(&e->tracks[2].a_state) != LE_TRACK_RECORDING) {
        take_run(e, 1 << 23, 256, -1); /* it waits for the top */
      }
      take_run(e, 1 << 23, base - 1024, -1);
      CHECK(le_engine_record(e, 2) == LE_OK);
      take_run(e, -1, base, -1);
      CHECK(load_i32(&e->tracks[2].lanes[0].a_len) == base);
      CHECK(le_engine_clear(e, 0) == LE_OK);
      take_run(e, -1, 512, -1);
    }
    for (int32_t k = 0; k < c->steps; ++k) {
      CHECK(le_engine_record(e, other) == LE_OK);
      take_run(e, 1 << 25, TAKE_RATE, -1);
      CHECK(le_engine_record(e, other) == LE_OK);
      take_run(e, -1, base, -1); /* its step is filed at the end of the lap */
    }
    const int32_t pos = e->clock.position;
    take_run(e, -1, (c->at - pos + base) % base, -1);
    CHECK(e->clock.position == c->at);
    clock = c->at;
    CHECK(le_engine_export_track(e, other, before, base) == base);
  }
  const int undo = e->tracks[other].undo_count;
  CHECK(undo >= c->steps);
  CHECK(le_engine_set_rec_dub(e, c->rec_dub) == LE_OK);
  if (c->sound) {
    CHECK(le_engine_set_record_start(e, 0, 1, LE_RECORD_START_SOUND) == LE_OK);
  }
  drain(e);
  mem_fill(e);
  g_mem_budget = 0;
  g_mem_budget = (int64_t)(seconds * TAKE_RATE) * 4 - le_mem_free(e);

  le_track* t = &e->tracks[ch];
  const int32_t rc =
      c->heard ? mem_record_heard(e, ch) : le_engine_record(e, ch);
  int32_t kept = 0;
  if (rc != LE_OK) {
    CHECK(rc == LE_ERR_CAPACITY);
    CHECK(e->steps_dropped == 0);
    take_run(e, 0, TAKE_RATE, -1);
    clock += TAKE_RATE;
    CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
    CHECK(e->tracks[other].undo_count == undo);
  } else {
    const int ran = take_run(e, 0, TAKE_MOST + 2 * base + 512, ch);
    clock += ran;
    const int32_t cap = le_take_cap(e, ch);
    CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING ||
          load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
    CHECK(mem_held(e) <= g_mem_budget);
    const int32_t start = load_i32(&e->a_take_start[ch]);
    int32_t skip = base > 0 ? (start - c->at + base) % base : 0;
    if (base > 0 && ran - skip >= cap + base) skip += base;
    if (load_i32(&t->a_state) == LE_TRACK_OVERDUBBING) {
      CHECK(le_engine_record(e, ch) == LE_OK);
    }
    const int rest = load_i32(&t->lanes[0].a_len) + TAKE_RATE;
    take_run(e, -1, rest, -1);
    clock += rest;
    for (int i = 0; t->undo_count > 0 && i < 8; ++i) {
      CHECK(le_engine_undo(e, ch) == LE_OK);
      take_run(e, -1, TAKE_RATE, -1);
      clock += TAKE_RATE;
    }
    CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
    const int32_t len = load_i32(&t->lanes[0].a_len);
    CHECK(len > 0 && len <= TAKE_MOST);
    int32_t played = cap;
    if (base > 0) {
      CHECK((len * 2 == base && base % 2 == 0) || len == base ||
            len == 2 * base || len == 4 * base);
      /* It may have been its mode's end, not the memory's. */
      if (played > 4 * base) played = 4 * base;
      if (played > TAKE_MOST - start) played = TAKE_MOST - start;
      if (played > ran - skip) played = ran - skip;
      CHECK(played <= len);
    } else {
      CHECK(len == cap);
    }
    CHECK(le_engine_export_track(e, ch, pcm, len) == len);
    int32_t wrong = 0;
    for (int32_t i = 0; i < played; ++i) {
      const float want = take_sound(skip + i);
      wrong += fabsf(pcm[((int64_t)start + i) % len] - want) > 1e-4f;
    }
    if (wrong > TAKE_RATE / 20) {
      printf("  mode %d base %d at %d sound %d dub %d heard %d crown %d, %.1f s: "
             "%d of %d wrong, length %d, start %d, skip %d, limit %d, ran %d\n",
             c->mode, base, c->at, c->sound, c->rec_dub, c->heard, c->crown,
             seconds, wrong, played, len, start, skip, cap, ran);
    }
    CHECK(wrong <= TAKE_RATE / 20); /* the fades at its ends */

    /* The next overdub starts, whatever is left, and can be undone. */
    CHECK((c->heard ? mem_record_heard(e, ch) : le_engine_record(e, ch)) ==
          LE_OK);
    take_run(e, 1 << 26, TAKE_RATE, -1);
    CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
    CHECK(le_engine_record(e, ch) == LE_OK);
    take_run(e, -1, len, -1);
    clock += TAKE_RATE + len;
    /* The take's own buffer and that of the first step after it are rounded up
     * to LE_LAYER_QUANTUM, which at this rate is more than the seconds the
     * prefaulter had filled for them. */
    CHECK(mem_held(e) <=
          g_mem_budget + 2 * LE_LAYER_QUANTUM * (c->heard ? 12 : 4));
    CHECK(t->undo_count > 0);
    while (t->undo_count > 0) {
      CHECK(le_engine_undo(e, ch) == LE_OK);
      take_run(e, -1, 512, -1);
      clock += 512;
    }
    CHECK(le_engine_export_track(e, ch, after, len) == len);
    CHECK(memcmp(pcm, after, sizeof(float) * (size_t)len) == 0);
    kept = len;
    take_opens_again(e);
  }
  if (base > 0) {
    CHECK(e->clock.position == clock % base);
    CHECK(le_engine_export_track(e, other, after, base) == base);
    CHECK(memcmp(before, after, sizeof(float) * (size_t)base) == 0);
  }
  mem_rig_close(e);
  return kept;
}

static void test_take_first_one_meets_the_end(void) {
  printf("test_take_first_one_meets_the_end\n");
  int32_t some[2];
  for (int dub = 0; dub < 2; ++dub) {
    take_case c = {.mode = LE_LOOPER_MODE_MULTI, .rec_dub = dub};
    CHECK(take_meets_the_end(&c, 4.0) == 0);
    some[dub] = take_meets_the_end(&c, 60.0);
    const int32_t more = take_meets_the_end(&c, 100.0);
    CHECK(some[dub] >= 20 * TAKE_RATE && more > some[dub] && more < TAKE_MOST);
    CHECK(take_meets_the_end(&c, 400.0) == TAKE_MOST);
    c.heard = 1;
    CHECK(take_meets_the_end(&c, 180.0) == some[dub]); /* three buffers */
  }
  /* Without another loop every mode is the same. */
  static const int32_t modes[] = {LE_LOOPER_MODE_SYNC, LE_LOOPER_MODE_BAND,
                                  LE_LOOPER_MODE_SONG, LE_LOOPER_MODE_FREE};
  for (int m = 0; m < 4; ++m) {
    take_case c = {.mode = modes[m], .rec_dub = m & 1};
    CHECK(take_meets_the_end(&c, 60.0) == some[c.rec_dub]);
  }
}

static void test_take_over_a_loop_meets_the_end(void) {
  printf("test_take_over_a_loop_meets_the_end\n");
  static const int32_t modes[] = {LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC,
                                  LE_LOOPER_MODE_BAND};
  static const int32_t bases[] = {7 * TAKE_RATE, 12 * TAKE_RATE + 1};
  static const double rooms[] = {6, 45, 70, 100, 400};
  /* How many loops long the take is in each room: one at most in Multi. */
  static const int32_t loops[2][2][5] = {{{0, 1, 1, 1, 1}, {0, 0, 1, 1, 1}},
                                         {{0, 0, 2, 4, 4}, {0, 0, 0, 2, 4}}};
  /* Each mode from the top, from later on, and from there at once because the
   * input sounds; between them with both loops and with and without Rec/Dub. */
  for (int m = 0; m < 3; ++m) {
    for (int from = 0; from < 3; ++from) {
      const int longer = (m + from) & 1;
      take_case c = {.mode = modes[m], .base = bases[longer],
                     .sound = from == 2, .rec_dub = (m + from) >> 1 & 1};
      c.at = from > 0 ? c.base * 2 / 3 : 0;
      for (int r = 0; r < 5; ++r) {
        CHECK(take_meets_the_end(&c, rooms[r]) ==
              loops[m > 0][longer][r] * c.base);
      }
    }
  }
  /* With room for half a loop it starts, and once it is known where in the loop
   * it began the whole one fits. */
  take_case half = {.mode = LE_LOOPER_MODE_SYNC, .base = 16 * TAKE_RATE};
  CHECK(take_meets_the_end(&half, 88) == half.base);
}

/* Without the first track's loop Sync and Band let a take begin anywhere and
 * keep its place; on the first track itself it is one loop long. */
static void test_take_without_the_first_track(void) {
  printf("test_take_without_the_first_track\n");
  static const double rooms[] = {6, 60, 90, 400};
  static const int32_t loops[2][4] = {{0, 2, 4, 4}, {0, 1, 1, 1}};
  for (int k = 0; k < 4; ++k) {
    const int first = k >> 1;
    take_case c = {.mode = k & 1 ? LE_LOOPER_MODE_BAND : LE_LOOPER_MODE_SYNC,
                   .base = 7 * TAKE_RATE + ((k ^ first) & 1),
                   .crown = 1 + first};
    c.at = c.base * 2 / 3;
    for (int r = 0; r < 4; ++r) {
      CHECK(take_meets_the_end(&c, rooms[r]) == loops[first][r] * c.base);
    }
  }
}

/* With too little free for a take the oldest steps go for it, at the press and
 * as it goes on; the loop they belong to plays on as it was. */
static void test_take_gives_up_old_steps(void) {
  printf("test_take_gives_up_old_steps\n");
  for (int mode = 0; mode < 2; ++mode) {
    take_case c = {.mode = mode ? LE_LOOPER_MODE_SYNC : LE_LOOPER_MODE_MULTI,
                   .base = 12 * TAKE_RATE};
    const double room = mode ? 60 : 20;
    CHECK(take_meets_the_end(&c, room) == 0);
    c.steps = 8; /* 12 s each */
    CHECK(take_meets_the_end(&c, room) >= c.base);
  }
}

/* With memory to spare the limit of a take over a long loop goes from one
 * length to the next ahead of it, up to four loops. */
static void test_take_over_a_long_loop(void) {
  printf("test_take_over_a_long_loop\n");
  const int32_t base = 40 * TAKE_RATE;
  for (int mode = 0; mode < 2; ++mode) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, 5 * base) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, mode ? LE_LOOPER_MODE_BAND
                                            : LE_LOOPER_MODE_SYNC) == LE_OK);
    drain(e);
    le_test_mem_available_hook = mem_avail_fixed;
    g_mem_avail = (int64_t)8 << 30;
    CHECK(le_engine_record(e, 0) == LE_OK);
    take_run(e, 0, base, -1);
    CHECK(le_engine_record(e, 0) == LE_OK);
    take_run(e, -1, base, -1);
    CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == base);
    CHECK(le_engine_record(e, 1) == LE_OK);
    CHECK(le_take_cap(e, 1) == 2 * base);
    take_run(e, 0, 6 * base, 1);
    CHECK(le_take_cap(e, 1) == 4 * base);
    CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 4 * base);
    le_test_mem_available_hook = test_mem_unknown;
    le_engine_destroy(e);
  }
}

/* A take that waits for the loop's top keeps its claim while a take on another
 * track runs: when it starts it gets its full length all the same. */
static void test_take_waits_behind_another(void) {
  printf("test_take_waits_behind_another\n");
  const int32_t base = 40 * TAKE_RATE;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, 5 * base) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  le_test_mem_available_hook = mem_avail_fixed;
  g_mem_avail = (int64_t)8 << 30;
  /* The third track holds the loop, the first is empty: takes begin at once. */
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, 0, base, -1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, -1, 256, -1);
  CHECK(le_engine_record(e, 2) == LE_OK); /* it waits for the top */
  take_run(e, 0, 2 * base - 1024, -1);
  CHECK(le_engine_record(e, 2) == LE_OK);
  take_run(e, -1, base, -1);
  CHECK(load_i32(&e->tracks[2].lanes[0].a_len) == base);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  take_run(e, -1, base / 2, -1);

  le_record_timing_settings v = timing_vector(e);
  v.default_timing = 0;
  v.track_timing[1] = 1; /* the loop's start */
  CHECK(timing_apply(e, &v) == LE_OK);
  CHECK(le_engine_record(e, 1) == LE_OK);
  take_run(e, 0, 512, -1);
  CHECK(load_i32(&e->tracks[1].a_pending));
  const int64_t claimed = le_take_claimed(e);
  CHECK(claimed > 0);
  CHECK(le_engine_record(e, 3) == LE_OK);
  take_run(e, 0, 512, -1);
  CHECK(load_i32(&e->tracks[3].a_state) == LE_TRACK_RECORDING);
  CHECK(load_i32(&e->tracks[1].a_pending));
  CHECK(le_take_claimed(e) >= claimed);
  take_run(e, 0, 6 * base, 1);
  CHECK(load_i32(&e->tracks[3].a_state) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_len) == 4 * base);
  le_test_mem_available_hook = test_mem_unknown;
  le_engine_destroy(e);
}

/* What a take may still write is not handed to a file or a stem that is read on
 * another thread. */
static void test_take_keeps_its_memory_from_other_threads(void) {
  printf("test_take_keeps_its_memory_from_other_threads\n");
  const int32_t base = 40 * TAKE_RATE;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, 5 * base) == LE_OK);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  drain(e);
  le_test_mem_available_hook = mem_avail_fixed;
  g_mem_avail = (int64_t)8 << 30;
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, 0, base, -1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, -1, base, -1);
  const int64_t over = g_mem_avail - LE_MEM_RESERVE_BYTES;
  CHECK(le_engine_record(e, 1) == LE_OK);
  take_run(e, 0, 1024, -1);
  const int64_t claimed = le_take_claimed(e);
  CHECK(claimed >= (int64_t)20 * TAKE_RATE * 4);
  CHECK(!le_mem_wait(over - claimed / 2, 0));
  CHECK(le_mem_wait(over / 2, 0));
  le_engine_destroy(e);
  CHECK(le_mem_wait(over, 0)); /* nothing is promised any more */
  le_test_mem_available_hook = test_mem_unknown;
}

/* A length in bars has to fit whole when Record is pressed. */
static void test_take_of_a_fixed_length(void) {
  printf("test_take_of_a_fixed_length\n");
  const int32_t bars = 8, len = bars * 2 * TAKE_RATE; /* 120 BPM */
  for (int fits = 0; fits < 2; ++fits) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
    drain(e);
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    CHECK(le_engine_set_click_mode(e, LE_CLICK_REC) == LE_OK);
    CHECK(le_engine_set_track_length_preset(e, 0, bars) == LE_OK);
    drain(e);
    g_mem_rig = e;
    g_mem_budget = 0;
    le_test_mem_available_hook = take_avail;
    /* The take, what is filled ahead of it, and its first step. */
    g_mem_budget = ((fits ? 60 : 30) * TAKE_RATE) * 4 - le_mem_free(e);
    CHECK(le_engine_record(e, 0) == (fits ? LE_OK : LE_ERR_CAPACITY));
    if (fits) {
      const int ran = take_run(e, 0, TAKE_MOST, 0);
      CHECK(ran >= len && ran < len + 512);
      CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == len);
    }
    mem_rig_close(e);
  }
}

/* With the tempo from another device a take that meets the end of the memory is
 * whole bars, also when that device went a little faster or slower since. */
static void test_take_is_whole_bars_of_another_clock(void) {
  printf("test_take_is_whole_bars_of_another_clock\n");
  enum { RATE = 16000, BLOCK = 128 };
  for (int k = 0; k < 6; ++k) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, RATE, 1, 1, 90 * RATE) == LE_OK);
    le_engine_set_now_fn_for_test(e, ec_now, NULL);
    mi_fake_capture c;
    memset(&c, 0, sizeof(c));
    CHECK(le_engine_attach_midi_input(e, mi_capture(&c), 0) == LE_OK);
    CHECK(le_engine_set_clock_sync(e, 0, 0, 0) == LE_OK);
    drain(e);
    cl_master m = cl_master_at(e, k & 1 ? 130.0 : 120.0, 0.0, 0.0);
    cl_run(e, &c, &m, 2 * RATE, BLOCK, NULL);
    CHECK(load_i32(&e->a_tempo_source) == LE_TEMPO_SOURCE_EXTERNAL);
    g_mem_rig = e;
    g_mem_budget = 0;
    le_test_mem_available_hook = take_avail;
    g_mem_budget = (int64_t)(42 + k) * RATE * 4 - le_mem_free(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    le_track* t = &e->tracks[0];
    int ran = 0;
    do {
      cl_run(e, &c, &m, BLOCK, BLOCK, NULL);
      le_engine_drain_events(e);
      ran += BLOCK;
      if (ran == 2 * RATE && k >= 2) {
        cl_retempo(&m, (k & 1 ? 130.0 : 120.0) * (k >= 4 ? 1.002 : .998));
      }
    } while (load_i32(&t->a_state) == LE_TRACK_RECORDING && ran < 90 * RATE);
    const int32_t cap = le_take_cap(e, 0);
    CHECK(cap < 60 * RATE); /* the memory ended it */
    CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
    const double bar =
        4.0 * 60.0 * RATE / (double)load_f32(&e->a_tempo_bpm_bits);
    const int32_t len = load_i32(&t->lanes[0].a_len);
    const double bars = (double)len / bar;
    CHECK(len > 30 * RATE && fabs(bars - round(bars)) * bar <= 2.0);
    mem_rig_close(e);
  }
}

/* Record on a second track ends the first one's take. What that one had left
 * goes to the new one. */
static void test_take_handed_over(void) {
  printf("test_take_handed_over\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
  drain(e);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  g_mem_rig = e;
  g_mem_budget = 0;
  le_test_mem_available_hook = take_avail;
  g_mem_budget = (int64_t)90 * TAKE_RATE * 4 - le_mem_free(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, 0, 8 * TAKE_RATE, -1);
  CHECK(le_engine_record(e, 1) == LE_OK);
  take_run(e, 0, TAKE_MOST, 1);
  const int32_t first = load_i32(&e->tracks[0].lanes[0].a_len);
  const int32_t second = load_i32(&e->tracks[1].lanes[0].a_len);
  CHECK(first >= 8 * TAKE_RATE && first < 8 * TAKE_RATE + 256);
  CHECK(second > 20 * TAKE_RATE && second == le_take_cap(e, 1));
  CHECK(mem_held(e) <= g_mem_budget);
  mem_rig_close(e);
}

/* A second track without room for a take of its own refuses Record, and the take
 * that runs keeps its claim: its limit goes up again once there is memory. */
static void test_take_not_handed_over(void) {
  printf("test_take_not_handed_over\n");
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
  drain(e);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
  drain(e);
  g_mem_rig = e;
  g_mem_budget = 0;
  le_test_mem_available_hook = take_avail;
  g_mem_budget = (int64_t)60 * TAKE_RATE * 4 - le_mem_free(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  int at = 0;
  while (le_take_cap(e, 0) - at > TAKE_RATE) at += take_run(e, at, 256, -1);
  const int32_t cap = le_take_cap(e, 0);
  CHECK(le_engine_record(e, 1) == LE_ERR_CAPACITY);
  g_mem_budget += (int64_t)60 * TAKE_RATE * 4;
  take_run(e, at, 2 * TAKE_RATE, -1);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_RECORDING);
  CHECK(le_take_cap(e, 0) > cap);
  mem_rig_close(e);
}

/* The only loop is cleared while a take over it waits for the input: that take
 * is then a first one, and as long as the memory lets it be. */
static void test_take_waits_while_the_loop_is_cleared(void) {
  printf("test_take_waits_while_the_loop_is_cleared\n");
  const int32_t base = 7 * TAKE_RATE;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, 0, base, -1);
  CHECK(le_engine_record(e, 0) == LE_OK);
  take_run(e, -1, base / 2, -1);
  CHECK(le_engine_set_record_start(e, 0, 1, LE_RECORD_START_SOUND) == LE_OK);
  drain(e);
  g_mem_rig = e;
  g_mem_budget = 0;
  le_test_mem_available_hook = take_avail;
  g_mem_budget = (int64_t)80 * TAKE_RATE * 4 - le_mem_free(e);
  CHECK(le_engine_record(e, 1) == LE_OK);
  take_run(e, -1, 512, -1);
  CHECK(load_i32(&e->tracks[1].a_pending));
  CHECK(le_take_cap(e, 1) == base);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  take_run(e, -1, 512, -1);
  CHECK(load_i32(&e->a_master_len) == 0);
  take_run(e, 0, TAKE_MOST, 1);
  CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_PLAYING);
  CHECK(load_i32(&e->tracks[1].lanes[0].a_len) >= 20 * TAKE_RATE);
  mem_rig_close(e);
}

/* With a tempo set a loop is whole beats (SEG-321), also where the memory ends:
 * a press before the limit still gets to its beat, at the slowest tempo up to a
 * second later, and a Stop stops there. A take that nobody ends closes on the
 * beat nearest to its limit. */
static void test_take_ends_on_the_beat_at_its_limit(void) {
  printf("test_take_ends_on_the_beat_at_its_limit\n");
  enum { RECORD, STOP, NOBODY_BEFORE, NOBODY_AFTER, CASES };
  enum { BEAT = 2 * TAKE_RATE, LINE = 3 * BEAT, OFF = 3000 };
  static float pcm[LINE];
  for (int k = 0; k < CASES; ++k) {
    const int32_t cap = k == NOBODY_AFTER ? LINE + OFF : LINE - OFF;
    const int32_t at = cap - 500;
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, TAKE_RATE, 1, 2, TAKE_MOST) == LE_OK);
    CHECK(le_engine_set_rec_dub(e, 0) == LE_OK);
    CHECK(le_engine_set_tempo(e, 30.0f) == LE_OK);
    drain(e);
    CHECK(le_engine_record(e, 0) == LE_OK);
    take_run(e, 0, at, -1);
    g_mem_avail = LE_MEM_RESERVE_BYTES; /* nothing is free from here on */
    le_test_mem_available_hook = mem_avail_fixed;
    store_i32(&e->a_take_cap[0], cap);
    if (k == RECORD) CHECK(le_engine_record(e, 0) == LE_OK);
    if (k == STOP) CHECK(le_engine_stop_track(e, 0) == LE_OK);
    take_run(e, at, BEAT, 0);
    CHECK(le_take_cap(e, 0) == cap);
    CHECK(load_i32(&e->tracks[0].a_state) ==
          (k == STOP ? LE_TRACK_STOPPED : LE_TRACK_PLAYING));
    CHECK(load_i32(&e->tracks[0].lanes[0].a_len) == LINE);
    CHECK(le_engine_export_track(e, 0, pcm, LINE) == LINE);
    int wrong = 0;
    for (int i = TAKE_RATE / 100; i < LINE - TAKE_RATE / 100; ++i) {
      wrong += fabsf(pcm[i] - take_sound(i)) > 1e-6f;
    }
    CHECK(wrong == 0);
    le_test_mem_available_hook = test_mem_unknown;
    g_mem_avail = -1;
    le_engine_destroy(e);
  }
}

/* SEG-226: a take closed long before its pattern ends records on to there. When
 * another track takes the input over first, or a Clear freezes it, it is the
 * take as pressed and nothing says it was trimmed. With no memory to get there
 * it closes as pressed at once. */
static void test_take_waiting_for_its_pattern(void) {
  printf("test_take_waiting_for_its_pattern\n");
  enum { REACHED, HANDED_OVER, CLEARED, NO_MEMORY, CASES };
  const int sr = 48000;
  const int32_t line = (int32_t)llround(32 * 30.0 * sr / 84.0);
  const int32_t press = line - 3 * sr / 2;
  const int32_t since = sr / 2;
  for (int k = 0; k < CASES; ++k) {
    le_engine* e = tg_make_engine_cap(sr, sr * 30);
    le_engine_set_take_snap(e, 1);
    int len = 0;
    float* x = ana_syncopated(sr, 84.0, 6, &len);
    CHECK(le_engine_record(e, 0) == LE_OK);
    ana_feed(e, x, press);
    ana_sleep_us(50000); /* the worker's last look */
    if (k == NO_MEMORY) {
      g_mem_avail = LE_MEM_RESERVE_BYTES; /* nothing is free from here on */
      le_test_mem_available_hook = mem_avail_fixed;
      store_i32(&e->a_take_cap[0], press + 100);
    }
    CHECK(le_engine_record(e, 0) == LE_OK);
    ana_feed(e, x + press, since);
    le_snapshot s;
    le_engine_get_snapshot(e, &s);
    CHECK(s.tracks[0].state ==
          (k == NO_MEMORY ? LE_TRACK_PLAYING : LE_TRACK_RECORDING));
    if (k == HANDED_OVER) CHECK(le_engine_record(e, 1) == LE_OK);
    if (k == CLEARED) CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
    ana_feed(e, x + press + since, 512);
    le_engine_drain_events(e);
    if (k == HANDED_OVER) {
      /* In time with the press: the command lands at the block's start. */
      CHECK(e->clock.position == since + 512);
    }
    if (k == CLEARED) {
      CHECK(le_engine_undo(e, 0) == LE_OK);
      ana_feed(e, x + press + since, 512);
    }
    if (k == REACHED) ana_feed(e, x + press + since, 3 * sr / 2);
    snap_settle(e);
    le_engine_get_snapshot(e, &s);
    printf("  case %d: length %d (press %d, line %d)\n", k,
           s.tracks[0].length_frames, press, line);
    if (k == REACHED) {
      CHECK(abs(s.tracks[0].length_frames - line) <= sr / 50);
    } else {
      CHECK(s.tracks[0].length_frames == press);
    }
    CHECK(s.tracks[0].take_snaps == (k == REACHED ? 1u : 0u));
    le_test_mem_available_hook = test_mem_unknown;
    g_mem_avail = -1;
    free(x);
    le_engine_destroy(e);
  }
}

/* SEG-226: a steady beat has a grid of its own beside its pattern. Stopped, and
 * pressed long after, it still ends where the playing did, not on the beat
 * nearest the press. */
static void test_take_steady_beat_then_silence(void) {
  printf("test_take_steady_beat_then_silence\n");
  const int sr = 48000;
  const int offs_ms[] = {700, 1500, 3000};
  for (size_t o = 0; o < sizeof(offs_ms) / sizeof(offs_ms[0]); ++o) {
    le_engine* e = tg_make_engine_cap(sr, sr * 20);
    le_engine_set_take_snap(e, 1);
    int len = 0;
    float* x = ana_clicks(sr, 120.0, 8, &len);
    const int32_t line = 4 * sr; /* eight beats */
    memset(x + line - sr / 100, 0,
           (size_t)(len - line + sr / 100) * sizeof(float));
    CHECK(le_engine_record(e, 0) == LE_OK);
    ana_feed(e, x, line + offs_ms[o] * sr / 1000);
    ana_sleep_us(50000); /* the worker's last look */
    CHECK(le_engine_record(e, 0) == LE_OK);
    ana_feed(e, x + len - sr, sr);
    snap_settle(e);
    le_snapshot s;
    le_engine_get_snapshot(e, &s);
    printf("  %+d ms: length %d (line %d)\n", offs_ms[o],
           s.tracks[0].length_frames, line);
    CHECK(abs(s.tracks[0].length_frames - line) <= sr / 50);
    CHECK(s.tracks[0].take_snaps == 1);
    free(x);
    le_engine_destroy(e);
  }
}

/* SEG-226: with no memory for the trimmed take's Undo copy, the trim stands and
 * counts, but as one that Undo does not give back. */
static void test_take_trim_without_memory_for_undo(void) {
  printf("test_take_trim_without_memory_for_undo\n");
  const int sr = 48000;
  le_engine* e = tg_make_engine_cap(sr, sr * 20);
  le_engine_set_take_snap(e, 1);
  int len = 0;
  float* x = ana_clicks(sr, 120.0, 4, &len);
  const int32_t line = 4 * sr;
  const int32_t press = line + 150 * sr / 1000;
  CHECK(le_engine_record(e, 0) == LE_OK);
  ana_feed(e, x, press);
  CHECK(le_engine_record(e, 0) == LE_OK);
  ana_feed(e, x + press, sr / 100 + 64);
  g_mem_avail = LE_MEM_RESERVE_BYTES; /* nothing is free from here on */
  le_test_mem_available_hook = mem_avail_fixed;
  CHECK(ana_wait_settled(e, 5000));
  snap_settle(e);
  le_snapshot s;
  le_engine_get_snapshot(e, &s);
  CHECK(s.tracks[0].length_frames == line);
  CHECK(s.tracks[0].take_snaps == 1);
  CHECK(s.tracks[0].take_snap_undos == 0);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  ana_feed(e, x, 512);
  le_engine_get_snapshot(e, &s);
  CHECK(s.tracks[0].state == LE_TRACK_EMPTY);
  le_test_mem_available_hook = test_mem_unknown;
  g_mem_avail = -1;
  free(x);
  le_engine_destroy(e);
}

/* The two long ones, test_take_first_one_meets_the_end and
 * test_take_over_a_loop_meets_the_end, are entries of their own in main. */
static void run_take_tests(void) {
  test_take_waiting_for_its_pattern();
  test_take_steady_beat_then_silence();
  test_take_trim_without_memory_for_undo();
  test_take_without_the_first_track();
  test_take_gives_up_old_steps();
  test_take_over_a_long_loop();
  test_take_waits_behind_another();
  test_take_keeps_its_memory_from_other_threads();
  test_take_of_a_fixed_length();
  test_take_is_whole_bars_of_another_clock();
  test_take_handed_over();
  test_take_not_handed_over();
  test_take_waits_while_the_loop_is_cleared();
  test_take_ends_on_the_beat_at_its_limit();
  le_test_mem_available_hook = test_mem_unknown;
}
