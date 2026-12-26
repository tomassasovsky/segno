/* SEG-109: the note effects that keep time (instrument_note_timed.c), driven
 * directly, then in a rack and in a slot of the engine. Included from
 * test_engine_core.c after test_engine_rack.h. */

/* A hundred frames a quarter note, so a frame is 5 ms. */
static struct {
  le_note_fx* fx;
  le_note_time time;
  int32_t frame;
  int32_t n, key[512], at[512]; /* what came out, struck or let go, and when */
  float velocity[512];
} g_tmd;

static void tmd_play(void* to, int32_t key, float velocity) {
  CHECK(to == &g_tmd && g_tmd.n < 512);
  g_tmd.key[g_tmd.n] = key;
  g_tmd.at[g_tmd.n] = g_tmd.frame;
  g_tmd.velocity[g_tmd.n++] = velocity;
}

static const le_note_out g_tmd_out = {&g_tmd.time, tmd_play, &g_tmd};

static void tmd_begin(const int32_t* effects, int32_t count, const float* v) {
  le_note_fx_free(g_tmd.fx);
  memset(&g_tmd, 0, sizeof(g_tmd));
  g_tmd.time = (le_note_time){.frame = 0.01, .second = 2.0, .bar = 4.0, .grid = 1};
  CHECK(le_note_fx_new(effects, count, v, &g_tmd.fx) == LE_OK);
}

/* An Arpeggiator of quarter-note steps, half as long as they are. */
static float g_arp[LE_NFX_ARP_PARAMS];
static void arp_begin(int32_t param, float value, int32_t param2, float value2) {
  const float v[LE_NFX_ARP_PARAMS] = {
      [LE_NFX_ARP_SYNC] = 1, [LE_NFX_ARP_RATE] = 10,     [LE_NFX_ARP_TIME] = 100,
      [LE_NFX_ARP_GATE] = 50, [LE_NFX_ARP_DISTANCE] = 12, [LE_NFX_ARP_DECAY] = 1000};
  memcpy(g_arp, v, sizeof(v));
  g_arp[param] = value;
  g_arp[param2] = value2;
  const int32_t arp = LE_NOTE_FX_ARPEGGIATOR;
  tmd_begin(&arp, 1, g_arp);
}

static void length_begin(int32_t param, float value, int32_t param2, float value2) {
  float v[LE_NFX_LENGTH_PARAMS] = {[LE_NFX_LENGTH_BEATS] = 7, [LE_NFX_LENGTH_TIME] = 100,
                                   [LE_NFX_LENGTH_GATE] = 100, [LE_NFX_LENGTH_DECAY] = 60000};
  v[param] = value;
  v[param2] = value2;
  const int32_t length = LE_NOTE_FX_LENGTH;
  tmd_begin(&length, 1, v);
}

static void tmd_on(int32_t key, float velocity) {
  le_note_fx_note(g_tmd.fx, (uint32_t)key, key, velocity, 0, &g_tmd_out);
}

static void tmd_off(int32_t key) { le_note_fx_off(g_tmd.fx, (uint32_t)key, &g_tmd_out); }

static void tmd_run(int32_t frames) {
  while (frames > 0) {
    const int32_t n = le_note_fx_run(g_tmd.fx, frames, &g_tmd_out);
    CHECK(n > 0 && n <= frames);
    g_tmd.frame += n;
    g_tmd.time.now += n * g_tmd.time.frame;
    frames -= n;
  }
}

/* The keys struck since the last look are those of `keys`, and no more. */
static int tmd_struck(const char* keys) {
  char seen[2048] = "";
  size_t len = 0;
  for (int32_t i = 0; i < g_tmd.n; ++i) {
    if (g_tmd.velocity[i] == 0.0f) continue;
    len += (size_t)snprintf(seen + len, sizeof(seen) - len, len ? " %d" : "%d", g_tmd.key[i]);
  }
  g_tmd.n = 0;
  if (strcmp(seen, keys) == 0) return 1;
  printf("struck %s, not %s\n", seen, keys);
  return 0;
}

static void tmd_chord(void) {
  tmd_on(67, 60);
  tmd_on(60, 100);
  tmd_on(71, 90);
  tmd_on(64, 80);
}

/* The order of each mode that has one. */
static void test_arp_orders(void) {
  printf("test_arp_orders\n");
  static const char* kOrders[15] = {
      "60 64 67 71 60 64 67 71 60", "71 67 64 60 71 67 64 60 71", "60 64 67 71 67 64 60 64 67",
      "71 67 64 60 64 67 71 67 64", "60 64 67 71 71 67 64 60 60", "71 67 64 60 60 64 67 71 71",
      "60 71 64 67 60 71 64 67 60", "67 64 71 60 67 64 71 60 67", "60 71 64 67 64 71 60 71 64",
      "60 71 64 71 67 71 60 71 64", "60 71 64 71 67 71 64 71 60", "60 64 60 67 60 71 60 64 60",
      "60 64 60 67 60 71 60 67 60", NULL, NULL};
  for (int32_t mode = 0; mode < 13; ++mode) {
    arp_begin(LE_NFX_ARP_MODE, (float)mode, 0, (float)mode);
    tmd_chord();
    tmd_run(850);
    CHECK(tmd_struck(kOrders[mode]));
  }
  /* as struck: each a little after the one before */
  arp_begin(LE_NFX_ARP_MODE, 13, LE_NFX_ARP_OFFSET, 1);
  tmd_on(67, 60);
  tmd_run(1);
  tmd_on(60, 60);
  tmd_run(1);
  tmd_on(64, 60);
  tmd_run(400);
  CHECK(tmd_struck("67 64 67 60 64"));
  /* all at one instant too */
  arp_begin(LE_NFX_ARP_MODE, 13, 0, 13);
  tmd_chord();
  tmd_run(310);
  CHECK(tmd_struck("67 60 71 64"));
  arp_begin(LE_NFX_ARP_MODE, 14, LE_NFX_ARP_OCTAVES, 1);
  tmd_on(60, 60);
  tmd_on(64, 60);
  tmd_run(250);
  CHECK(tmd_struck("60 64 72 76 60 64"));
  /* one key, whatever the order */
  for (int32_t mode = 0; mode < 18; ++mode) {
    arp_begin(LE_NFX_ARP_MODE, (float)mode, 0, (float)mode);
    tmd_on(60, 60);
    tmd_run(250);
    CHECK(tmd_struck("60 60 60"));
  }
}

static void test_arp_chance(void) {
  printf("test_arp_chance\n");
  arp_begin(LE_NFX_ARP_MODE, 15, LE_NFX_ARP_OCTAVES, 1);
  tmd_chord();
  tmd_run(20000);
  int32_t low = 0, high = 0, n = 0;
  for (int32_t i = 0; i < g_tmd.n; ++i) {
    if (g_tmd.velocity[i] == 0.0f) continue;
    ++n;
    low += g_tmd.key[i] == 60;
    high += g_tmd.key[i] > 71;
  }
  CHECK(n == 200 && low > 5 && low < 50 && high > 60 && high < 140);
  /* every key once in four steps, and none twice in a row */
  arp_begin(LE_NFX_ARP_MODE, 16, 0, 16);
  tmd_chord();
  tmd_run(20000);
  int32_t keys[200], count = 0;
  for (int32_t i = 0; i < g_tmd.n; ++i) {
    if (g_tmd.velocity[i] > 0.0f) keys[count++] = g_tmd.key[i];
  }
  CHECK(count == 200);
  int32_t changed = 0;
  for (int32_t i = 0; i < count; ++i) {
    if (i > 0) CHECK(keys[i] != keys[i - 1]);
    if (i % 4 == 0) CHECK(keys[i] + keys[i + 1] + keys[i + 2] + keys[i + 3] == 60 + 64 + 67 + 71);
    if (i >= 4) changed |= keys[i] != keys[i - 4];
  }
  CHECK(changed);
  /* one order, over and over */
  arp_begin(LE_NFX_ARP_MODE, 17, 0, 17);
  tmd_chord();
  tmd_run(20000);
  count = 0;
  for (int32_t i = 0; i < g_tmd.n; ++i) {
    if (g_tmd.velocity[i] > 0.0f) keys[count++] = g_tmd.key[i];
  }
  for (int32_t i = 4; i < count; ++i) CHECK(keys[i] == keys[i - 4]);
}

/* Steps on the song's beats, wherever they move to, and off them at once. */
static void test_arp_time(void) {
  printf("test_arp_time\n");
  arp_begin(LE_NFX_ARP_RATE, 6, LE_NFX_ARP_GATE, 100);
  tmd_run(130);
  tmd_on(60, 100);
  tmd_run(65);
  /* at 1.5 and 1.75, each ending just before the next */
  CHECK(g_tmd.n == 3 && g_tmd.at[0] == 150 && g_tmd.at[1] == 175 && g_tmd.at[2] == 175);
  CHECK(g_tmd.velocity[0] == 100.0f && g_tmd.velocity[1] == 0.0f);
  /* the song's beats move by a tenth of one: the next step goes with them */
  g_tmd.time.top = 0.1;
  tmd_run(41);
  CHECK(g_tmd.n == 7 && g_tmd.at[4] == 210 && g_tmd.at[6] == 235);
  g_tmd.time.top = -0.6; /* back to 2.4 and on: 2.4 is past, so 2.65 */
  tmd_run(34);
  CHECK(g_tmd.n == 9 && g_tmd.at[8] == 265);
  /* no beats: the first key starts them, and a loop then takes over */
  arp_begin(LE_NFX_ARP_RATE, 6, LE_NFX_ARP_GATE, 1);
  g_tmd.time.grid = 0;
  tmd_run(13);
  tmd_on(60, 100);
  tmd_run(30);
  CHECK(g_tmd.n == 4 && g_tmd.at[0] == 13 && g_tmd.at[1] == 14 && g_tmd.at[2] == 38);
  tmd_off(60);
  tmd_run(100);
  CHECK(g_tmd.n == 4 && !le_note_fx_waits(g_tmd.fx));
  /* in milliseconds: at once, and 100 of them are 20 frames */
  arp_begin(LE_NFX_ARP_SYNC, 0, LE_NFX_ARP_GATE, 200);
  tmd_run(7);
  tmd_on(60, 100);
  tmd_run(41);
  CHECK(g_tmd.n == 5 && g_tmd.at[0] == 7 && g_tmd.at[2] == 27 && g_tmd.at[4] == 47);
}

static void test_arp_keys(void) {
  printf("test_arp_keys\n");
  /* a key let go before its step is not heard, and the ones left go on */
  arp_begin(0, 0, 0, 0);
  tmd_chord();
  tmd_run(110);
  CHECK(tmd_struck("60 64"));
  tmd_off(64);
  tmd_off(71);
  tmd_run(200);
  CHECK(tmd_struck("67 60"));
  CHECK(le_note_fx_held(g_tmd.fx, 60) && !le_note_fx_held(g_tmd.fx, 64));
  tmd_off(60);
  tmd_off(67);
  tmd_run(300);
  CHECK(tmd_struck(""));
  /* with an Offset the place it is at stays, whichever key sounds there */
  arp_begin(LE_NFX_ARP_OFFSET, 1, LE_NFX_ARP_OCTAVES, 1);
  tmd_on(60, 100);
  tmd_on(64, 100);
  tmd_on(67, 100);
  tmd_run(10);
  tmd_off(64);
  tmd_run(100);
  CHECK(tmd_struck("64 60"));
  /* struck and let go at one instant: heard if a step is due then */
  arp_begin(LE_NFX_ARP_GATE, 10, 0, 0);
  tmd_on(60, 100);
  tmd_off(60);
  tmd_run(50);
  CHECK(g_tmd.n == 2 && g_tmd.at[0] == 0 && g_tmd.at[1] == 10);
  tmd_on(60, 100);
  tmd_off(60);
  tmd_run(200);
  CHECK(g_tmd.n == 2 && !le_note_fx_waits(g_tmd.fx));
  /* Hold: it goes on until a key is struck with none held */
  arp_begin(LE_NFX_ARP_HOLD, 1, 0, 0);
  tmd_on(60, 100);
  tmd_on(64, 100);
  tmd_run(10);
  tmd_off(64);
  tmd_run(200);
  CHECK(tmd_struck("60 64 60"));
  tmd_on(64, 100); /* struck again: out of it, held or not */
  tmd_run(200);
  tmd_off(64);
  tmd_run(100);
  CHECK(tmd_struck("60 60 60"));
  tmd_off(60);
  tmd_run(100);
  tmd_on(72, 100);
  tmd_off(72);
  tmd_run(200);
  CHECK(tmd_struck("60 72 72"));
  le_note_fx_cut(g_tmd.fx);
  tmd_run(200);
  CHECK(tmd_struck("") && !le_note_fx_waits(g_tmd.fx));
}

static void test_arp_pattern(void) {
  printf("test_arp_pattern\n");
  /* two times, and not again before a new first key */
  arp_begin(LE_NFX_ARP_REPEATS, 2, 0, 0);
  tmd_on(60, 100);
  tmd_on(64, 100);
  tmd_run(1000);
  CHECK(tmd_struck("60 64 60 64"));
  /* or before it starts again, at each new key */
  arp_begin(LE_NFX_ARP_REPEATS, 1, LE_NFX_ARP_RESTART, 1);
  tmd_on(60, 100);
  tmd_run(310);
  tmd_on(72, 100);
  tmd_run(300);
  CHECK(tmd_struck("60 60 72"));
  /* or every two quarter notes of the song */
  arp_begin(LE_NFX_ARP_RESTART, 2, LE_NFX_ARP_RESTART_BEATS, 5);
  tmd_run(100);
  tmd_chord();
  tmd_run(410);
  CHECK(tmd_struck("60 60 64 60 64"));
  /* or every bar, in 3/4 */
  arp_begin(LE_NFX_ARP_RESTART, 2, LE_NFX_ARP_RESTART_BEATS, 8);
  g_tmd.time.bar = 3.0;
  tmd_chord();
  tmd_run(410);
  CHECK(tmd_struck("60 64 67 60 64"));
  /* up two octaves; down and back into the keys there are; in a scale */
  arp_begin(LE_NFX_ARP_OCTAVES, 2, 0, 0);
  tmd_on(60, 100);
  tmd_run(410);
  CHECK(tmd_struck("60 72 84 60 72"));
  arp_begin(LE_NFX_ARP_OCTAVES, 2, LE_NFX_ARP_DISTANCE, -7);
  tmd_on(6, 100);
  tmd_run(210);
  CHECK(tmd_struck("6 11 4"));
  arp_begin(LE_NFX_ARP_OCTAVES, 8, LE_NFX_ARP_DISTANCE, 1);
  g_arp[LE_NFX_ARP_SCALE] = 1;
  tmd_begin((const int32_t[]){LE_NOTE_FX_ARPEGGIATOR}, 1, g_arp);
  tmd_on(60, 100);
  tmd_run(710);
  CHECK(tmd_struck("60 62 64 65 67 69 71 72"));
  g_arp[LE_NFX_ARP_SCALE] = 2;
  g_arp[LE_NFX_ARP_KEY] = 9;
  g_arp[LE_NFX_ARP_DISTANCE] = -1;
  tmd_begin((const int32_t[]){LE_NOTE_FX_ARPEGGIATOR}, 1, g_arp);
  tmd_on(69, 100);
  tmd_run(710);
  CHECK(tmd_struck("69 67 65 64 62 60 59 57"));
}

static void test_arp_velocity(void) {
  printf("test_arp_velocity\n");
  /* to 20 over a second, which is two steps */
  arp_begin(LE_NFX_ARP_VELOCITY, 1, LE_NFX_ARP_TARGET, 20);
  tmd_on(60, 100);
  tmd_run(410);
  CHECK(g_tmd.n >= 8 && g_tmd.velocity[0] == 100.0f && g_tmd.velocity[4] == 20.0f);
  CHECK(fabsf(g_tmd.velocity[2] - 60.0f) < 1e-3f && g_tmd.velocity[6] == 20.0f);
  /* none below 1 */
  arp_begin(LE_NFX_ARP_VELOCITY, 1, LE_NFX_ARP_TARGET, 0);
  tmd_on(60, 100);
  tmd_run(1000);
  CHECK(tmd_struck("60 60"));
  /* and again with the pattern */
  arp_begin(LE_NFX_ARP_VELOCITY, 1, LE_NFX_ARP_VELOCITY_RESTART, 1);
  g_arp[LE_NFX_ARP_RESTART] = 2;
  g_arp[LE_NFX_ARP_RESTART_BEATS] = 5;
  tmd_begin((const int32_t[]){LE_NOTE_FX_ARPEGGIATOR}, 1, g_arp);
  tmd_on(60, 100);
  tmd_run(410);
  CHECK(g_tmd.velocity[4] == 100.0f && fabsf(g_tmd.velocity[6] - 50.0f) < 1e-3f);
}

static void test_note_length(void) {
  printf("test_note_length\n");
  /* 100 ms from when it is struck, whenever it is let go */
  length_begin(0, 0, 0, 0);
  tmd_run(5);
  tmd_on(60, 100);
  tmd_run(8);
  tmd_off(60);
  CHECK(g_tmd.n == 1 && !le_note_fx_held(g_tmd.fx, 60));
  tmd_run(50);
  CHECK(g_tmd.n == 2 && g_tmd.at[1] == 25 && !le_note_fx_waits(g_tmd.fx));
  /* struck again before that: a new one */
  tmd_on(60, 100);
  tmd_run(10);
  tmd_off(60);
  tmd_on(60, 90);
  tmd_run(50);
  CHECK(g_tmd.n == 6 && g_tmd.at[3] == 73 && g_tmd.velocity[4] == 90.0f && g_tmd.at[5] == 93);
  /* half of half a quarter note; and of nothing, nothing */
  length_begin(LE_NFX_LENGTH_SYNC, 1, LE_NFX_LENGTH_GATE, 50);
  tmd_on(60, 100);
  tmd_run(50);
  CHECK(g_tmd.n == 2 && g_tmd.at[1] == 25);
  length_begin(LE_NFX_LENGTH_SYNC, 1, LE_NFX_LENGTH_BEATS, 0);
  tmd_on(60, 100);
  tmd_run(50);
  CHECK(g_tmd.n == 0);
  /* Latch: until the first key struck with none held */
  length_begin(LE_NFX_LENGTH_LATCH, 1, 0, 0);
  tmd_on(60, 100);
  tmd_off(60);
  tmd_run(500);
  CHECK(g_tmd.n == 1 && !le_note_fx_waits(g_tmd.fx));
  tmd_on(64, 100);
  tmd_on(67, 100);
  CHECK(g_tmd.n == 4 && g_tmd.key[1] == 60 && g_tmd.velocity[1] == 0.0f);
  /* let go: it plays then, softer for the second it was held */
  length_begin(LE_NFX_LENGTH_TRIGGER, 1, LE_NFX_LENGTH_DECAY, 9670.9f);
  tmd_on(64, 100);
  tmd_run(200);
  CHECK(g_tmd.n == 0);
  tmd_off(64);
  tmd_off(64);
  tmd_run(100);
  CHECK(g_tmd.n == 2 && g_tmd.at[0] == 200 && g_tmd.at[1] == 220);
  CHECK(fabsf(g_tmd.velocity[0] - 100.0f * expf(-1.0f)) < 1e-2f);
  length_begin(LE_NFX_LENGTH_TRIGGER, 1, LE_NFX_LENGTH_BALANCE, 50);
  tmd_on(64, 100);
  tmd_off(64);
  CHECK(g_tmd.n == 1 && g_tmd.velocity[0] == 82.0f);
  /* and latched, until the first one let go after all were */
  length_begin(LE_NFX_LENGTH_TRIGGER, 1, LE_NFX_LENGTH_LATCH, 1);
  tmd_on(60, 100);
  tmd_on(64, 100);
  tmd_off(60);
  tmd_off(64);
  CHECK(tmd_struck("60 64"));
  tmd_on(67, 100);
  CHECK(g_tmd.n == 0);
  tmd_off(67);
  CHECK(g_tmd.n == 3 && g_tmd.velocity[0] == 0.0f && g_tmd.velocity[1] == 0.0f);
  CHECK(tmd_struck("67"));
}

/* Effects before and after one that keeps time, and two that do. */
static void test_note_fx_stages(void) {
  printf("test_note_fx_stages\n");
  const int32_t ids[] = {LE_NOTE_FX_CHORD, LE_NOTE_FX_ARPEGGIATOR, LE_NOTE_FX_PITCH,
                         LE_NOTE_FX_LENGTH, LE_NOTE_FX_CHORD};
  const float v[] = {/* chord */ 4, 7, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                     /* arp */ 0, 0, 0, 1, 10, 100, 50, 0, 0, 0, 0, 0, 0, 12, 0, 0, 1000, 0, 0,
                     /* pitch */ 12, 0, 127, 0,
                     /* length */ 0, 0, 1, 6, 100, 30, 0, 60000, 0,
                     /* chord */ 12, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
  tmd_begin(ids, 5, v);
  CHECK(le_note_fx_keeps_time(g_tmd.fx));
  tmd_on(48, 100);
  CHECK(le_note_fx_held(g_tmd.fx, 48) && g_tmd.n == 0);
  tmd_run(210);
  /* a third of a quarter note, and a tenth of one, after each step */
  CHECK(g_tmd.n == 10 && g_tmd.at[2] == 10 && g_tmd.at[3] == 10 && g_tmd.at[4] == 100);
  CHECK(tmd_struck("60 72 64 76 67 79"));
  tmd_off(48);
  tmd_run(300);
  CHECK(tmd_struck("") && !le_note_fx_waits(g_tmd.fx));
  /* an arpeggio of an arpeggio is on time: what comes on a beat is played on
   * it */
  float twice[2 * LE_NFX_ARP_PARAMS];
  arp_begin(LE_NFX_ARP_GATE, 100, 0, 0);
  memcpy(twice, g_arp, sizeof(g_arp));
  memcpy(twice + LE_NFX_ARP_PARAMS, g_arp, sizeof(g_arp));
  twice[LE_NFX_ARP_PARAMS + LE_NFX_ARP_RATE] = 8;
  tmd_begin((const int32_t[]){LE_NOTE_FX_ARPEGGIATOR, LE_NOTE_FX_ARPEGGIATOR}, 2, twice);
  tmd_on(60, 100);
  tmd_on(64, 100);
  tmd_run(190);
  CHECK(tmd_struck("60 60 64 64"));
  le_note_fx_free(g_tmd.fx);
  g_tmd.fx = NULL;
}

/* What the time of a loop that starts over is. */
static void test_rack_beat(void) {
  printf("test_rack_beat\n");
  static le_rack r;
  CHECK(le_rack_init(&r, 48000) == 0);
  le_inst_beat b = {.frame = 1.0 / 24000, .bar = 3.0, .at = 1.5, .lap = 4.0, .running = 1};
  le_rack_set_beat(&r, &b);
  CHECK(r.time.grid && r.time.top == -1.5 && r.time.second == 2.0 && r.time.bar == 3.0);
  r.time.now = 6.5; /* two laps on, and a beat into the third */
  b.at = 0.0;
  le_rack_set_beat(&r, &b);
  CHECK(fabs(r.time.top + 1.5) < 1e-9);
  b.at = 1.0; /* a jump */
  le_rack_set_beat(&r, &b);
  CHECK(fabs(r.time.top + 2.5) < 1e-9);
  b.running = 0;
  le_rack_set_beat(&r, &b);
  CHECK(!r.time.grid);
  le_rack_set_beat(&r, NULL);
  le_rack_set_beat(NULL, &b);
}

/* The frames where the left of g_rck starts to sound, up to `max`. */
static int32_t rck_starts(int32_t* at, int32_t max) {
  int32_t n = 0, quiet = 1000;
  for (int32_t i = 0; i < RCK_N; ++i) {
    if (fabsf(g_rck_l[i]) < 1e-5f) {
      ++quiet;
      continue;
    }
    if (quiet > 200 && n < max) at[n++] = i;
    quiet = 0;
  }
  return n;
}

/* A chain's steps fall on their own frames whatever the block, while its
 * sound sleeps in between, in a rack inside a rack too. */
static void test_rack_arpeggio(void) {
  printf("test_rack_arpeggio\n");
  const int32_t arp = LE_NOTE_FX_ARPEGGIATOR;
  float v[LE_NFX_ARP_PARAMS] = {[LE_NFX_ARP_TIME] = 40, [LE_NFX_ARP_GATE] = 10,
                                [LE_NFX_ARP_DECAY] = 1000};
  for (int32_t inside = 0; inside < 2; ++inside) {
    rck_begin();
    const le_inst_chain rack = ins_chain(-1, LE_INST_DEVICE_RACK);
    CHECK(le_rack_add_chain(&g_rck, &rack, NULL) == 0);
    const le_inst_chain c = ins_chain(0, LE_INST_DEVICE_DRIFT);
    float d[LE_DRIFT_PARAMS];
    CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, d, LE_DRIFT_PARAMS) == LE_OK);
    d[LE_DRIFT_ENV1_RELEASE] = 0.001f;
    CHECK(le_rack_add_chain(&g_rck, &c, d) == 1);
    CHECK(le_rack_set_note_effects(&g_rck, inside, &arp, 1, v) == LE_OK);
    rck_play();
    le_rack_note_on(&g_rck, 9, 60, 100, 0);
    for (int32_t at = 0; at < RCK_N; at += 100) {
      le_rack_render(&g_rck, g_rck_l + at, g_rck_r + at, 100);
    }
    int32_t on[4] = {0};
    CHECK(rck_starts(on, 4) == 3);
    CHECK(abs(on[1] - on[0] - 1920) < 4 && abs(on[2] - on[1] - 1920) < 4);
    /* let go: no step more, and it sleeps */
    le_rack_note_off(&g_rck, 9);
    float l, r;
    rck_peaks(&l, &r);
    rck_peaks(&l, &r);
    CHECK(l == 0.0f && le_rack_active(&g_rck) == 0);
    rck_end();
  }
}

/* A key let go wakes a chain, and the rack it is in, that slept while it was
 * held. */
static void test_rack_plays_on_release(void) {
  printf("test_rack_plays_on_release\n");
  const int32_t length = LE_NOTE_FX_LENGTH;
  const float v[LE_NFX_LENGTH_PARAMS] = {1, 0, 0, 0, 50, 100, 0, 60000, 0};
  rck_begin();
  const le_inst_chain rack = ins_chain(-1, LE_INST_DEVICE_RACK);
  CHECK(le_rack_add_chain(&g_rck, &rack, NULL) == 0);
  const le_inst_chain c = ins_chain(0, LE_INST_DEVICE_DRIFT);
  rck_add(&c);
  CHECK(le_rack_set_note_effects(&g_rck, 1, &length, 1, v) == LE_OK);
  rck_play();
  float l, r;
  le_rack_note_on(&g_rck, 9, 60, 100, 0);
  for (int32_t i = 0; i < 5; ++i) {
    rck_peaks(&l, &r);
    CHECK(l == 0.0f);
  }
  le_rack_note_off(&g_rck, 9);
  rck_peaks(&l, &r);
  CHECK(l > 1e-3f);
  rck_end();
}

/* An engine with a stopped loop of 4 beats, 24000 frames each, and a slot that
 * plays quarter-note steps of a hundredth of their length. */
static le_engine* tmd_engine(es_out* o) {
  le_engine* e = es_rig(o, LE_LOOPER_MODE_MULTI, 96000, 120.0f, 4);
  const le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
  float d[LE_DRIFT_PARAMS];
  CHECK(le_inst_device_defaults(LE_INST_DEVICE_DRIFT, d, LE_DRIFT_PARAMS) == LE_OK);
  d[LE_DRIFT_ENV1_RELEASE] = 0.001f;
  const int32_t arp = LE_NOTE_FX_ARPEGGIATOR;
  const float v[LE_NFX_ARP_PARAMS] = {[LE_NFX_ARP_SYNC] = 1, [LE_NFX_ARP_RATE] = 10,
                                      [LE_NFX_ARP_GATE] = 1};
  CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
  CHECK(le_engine_add_rack_chain(e, 0, &c, d) == 0);
  CHECK(le_engine_set_rack_chain_note_effects(e, 0, 0, &arp, 1, v) == LE_OK);
  CHECK(le_engine_commit_instrument_rack(e, 0) == LE_OK);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  return e;
}

/* Runs up to `max` frames; how many until the slot sounds, or -1. */
static int32_t tmd_heard(le_engine* e, int32_t max) {
  for (int32_t at = 0; at < max; at += 128) {
    es_run(e, 128, 0);
    const float* bus = le_instrument_bus(e, 0, 0);
    for (int32_t f = 0; f < 128; ++f) {
      if (fabsf(bus[f]) > 1e-5f) return at + f;
    }
  }
  return -1;
}

/* A slot's arpeggio follows the loop: a key struck between two beats waits
 * for the next. */
static void test_engine_arpeggio_on_the_loop(void) {
  printf("test_engine_arpeggio_on_the_loop\n");
  static es_out o;
  le_engine* e = tmd_engine(&o);
  CHECK(le_engine_play(e, 0) == LE_OK);
  es_run(e, 128, 0);
  while (e->clock.position < 90112) es_run(e, 128, 0); /* 3.75 beats in */
  CHECK(le_engine_instrument_note_on(e, 0, 1, 60, 100) == LE_OK);
  const int32_t wait = 96000 - e->clock.position, heard = tmd_heard(e, 25600);
  CHECK(heard >= wait && heard < wait + 200); /* at the loop's top */
  le_engine_destroy(e);
}

/* One that goes on while the loops are stopped plays on their first beat. */
static void test_engine_arpeggio_as_loops_start(void) {
  printf("test_engine_arpeggio_as_loops_start\n");
  static es_out o;
  le_engine* e = tmd_engine(&o);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 60, 100) == LE_OK);
  CHECK(tmd_heard(e, 256) >= 0);
  es_run(e, 128 * 80, 0);
  CHECK(tmd_heard(e, 128) == -1);
  CHECK(le_engine_play(e, 0) == LE_OK);
  const int32_t heard = tmd_heard(e, 25600);
  CHECK(heard >= 0 && heard < 200);
  le_engine_destroy(e);
}

/* And a count-in over stopped loops has beats. */
static void test_engine_arpeggio_on_the_count(void) {
  printf("test_engine_arpeggio_on_the_count\n");
  static es_out o;
  le_engine* e = tmd_engine(&o);
  CHECK(le_engine_set_record_start(e, 1, 0, LE_RECORD_START_COUNT_IN) == LE_OK);
  es_run(e, 128, 0);
  CHECK(le_engine_record(e, 1) == LE_OK);
  es_run(e, 128 * 100, 0); /* half a beat */
  CHECK(e->count_in_total == 96000 && e->count_in_elapsed > 0);
  CHECK(le_engine_instrument_note_on(e, 0, 1, 60, 100) == LE_OK);
  const int32_t wait = 24000 - e->count_in_elapsed, heard = tmd_heard(e, 25600);
  CHECK(heard >= wait && heard < wait + 200);
  le_engine_destroy(e);
}

static void run_note_timed_tests(void) {
  test_arp_orders();
  test_arp_chance();
  test_arp_time();
  test_arp_keys();
  test_arp_pattern();
  test_arp_velocity();
  test_note_length();
  test_note_fx_stages();
  test_rack_beat();
  test_rack_arpeggio();
  test_rack_plays_on_release();
  test_engine_arpeggio_on_the_loop();
  test_engine_arpeggio_as_loops_start();
  test_engine_arpeggio_on_the_count();
}
