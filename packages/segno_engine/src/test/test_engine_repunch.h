/* SEG-299: Record pressed again around a Stop that ended an overdub. However
 * long after the Stop, each Undo gives the loop back as it stood at some moment
 * before, and the last one as it was before the first overdub, sample for
 * sample. Included by test_engine_core.c after test_engine_punch_out.h. */

/* Loops are whole numbers of 64-frame calls, so a pass that starts with a call
 * also ends with one, and what the loop held between them is on record. */
enum {
  RU_LEN = 5120,
  RU_START = 1024,
  RU_FIRST = 704,
  RU_BLOCK = 512, /* the longest call */
  RU_MOMENTS = 8192,
  RU_KEYS = 2048
};

typedef struct ru_rig {
  const char* name;
  int32_t mode, lanes, offset;
  int32_t len;  /* the loop overdubbed */
  int32_t base; /* a loop beside it that plays on, 0 for none */
  int recorded; /* the loop is a take with an image of its effects, not an
                 * import */
  int once;     /* it plays Once, so Record starts it from its top */
} ru_rig;

static const ru_rig ru_rigs[] = {
    {"one input", LE_LOOPER_MODE_MULTI, 1, 0, RU_LEN, 0, 0, 0},
    {"three inputs", LE_LOOPER_MODE_MULTI, 3, 0, RU_LEN, 0, 0, 0},
    {"a record offset", LE_LOOPER_MODE_MULTI, 1, 333, RU_LEN, 0, 0, 0},
    {"beside another loop", LE_LOOPER_MODE_MULTI, 2, 333, RU_LEN, RU_LEN, 0, 0},
    {"two loops long", LE_LOOPER_MODE_SYNC, 1, 333, 2 * RU_LEN, RU_LEN, 0, 0},
    {"half a loop", LE_LOOPER_MODE_SYNC, 1, 333, RU_LEN / 2, RU_LEN, 0, 0},
    {"Free", LE_LOOPER_MODE_FREE, 1, 333, RU_LEN, 0, 0, 0},
    {"Free beside another loop", LE_LOOPER_MODE_FREE, 1, 0, RU_LEN, 3008, 0, 0},
    {"Song", LE_LOOPER_MODE_SONG, 2, 333, RU_LEN, 0, 0, 0},
    {"Once", LE_LOOPER_MODE_MULTI, 1, 0, RU_LEN, 0, 0, 1},
    {"effects", LE_LOOPER_MODE_MULTI, 2, 333, RU_LEN, 0, 1, 0},
    {"effects beside another loop", LE_LOOPER_MODE_MULTI, 1, 0, RU_LEN, RU_LEN,
     1, 0},
    {"effects in Free", LE_LOOPER_MODE_FREE, 1, 0, RU_LEN, 0, 1, 0},
};
#define RU_RIGS ((int)(sizeof(ru_rigs) / sizeof(ru_rigs[0])))

typedef struct ru_run {
  le_engine* e;
  int32_t ch, lanes;
  unsigned seed;
  int block; /* frames per call */
  int late;  /* the control thread does not come round */
  /* The loop at the end of every call, oldest first. */
  uint64_t seen[RU_MOMENTS];
  int moments;
  /* Every key the settled loop has had, and what it held. */
  uint32_t key[RU_KEYS];
  uint64_t named[RU_KEYS];
  int keys, misnamed;
} ru_run;

/* What the loop holds now, on every lane. */
static uint64_t ru_content(const ru_run* r) {
  le_track* t = &r->e->tracks[r->ch];
  const int32_t len = load_i32(&t->lanes[0].a_len);
  uint64_t h = 1469598103934665603u;
  for (int32_t l = 0; l < r->lanes; ++l) {
    const float* b = t->lanes[l].pool[load_i32(&t->lanes[l].a_live)];
    for (int32_t i = 0; i < len; i += 2) {
      uint64_t bits;
      memcpy(&bits, &b[i], sizeof(bits));
      h = (h ^ bits ^ (h >> 29)) * 1099511628211u;
    }
  }
  return h;
}

/* A key names one loop for good (a_src_key): a session save goes by it. */
static void ru_check_key(ru_run* r, uint64_t content) {
  const uint32_t key = le_track_settled_key(&r->e->tracks[r->ch]);
  if (key == 0u) return;
  int i = r->keys - 1;
  while (i >= 0 && r->key[i] != key) --i;
  if (i >= 0) {
    r->misnamed |= r->named[i] != content;
    return;
  }
  CHECK(r->keys < RU_KEYS);
  if (r->keys == RU_KEYS) return;
  r->key[r->keys] = key;
  r->named[r->keys++] = content;
}

static void ru_note(ru_run* r) {
  const uint64_t now = ru_content(r);
  ru_check_key(r, now);
  CHECK(r->moments < RU_MOMENTS);
  if (r->moments < RU_MOMENTS) r->seen[r->moments++] = now;
}

/* `frames` of noise on every input, keeping what the loop held after each
 * call. */
static void ru_play(ru_run* r, int32_t frames) {
  float in[RU_BLOCK * LE_MAX_LANES], out[RU_BLOCK];
  while (frames > 0) {
    const int n = frames > r->block ? r->block : frames;
    for (int i = 0; i < n * r->lanes; ++i) {
      r->seed = r->seed * 1664525u + 1013904223u;
      in[i] = (float)((int)(r->seed >> 8) % 20001 - 10000) * 2e-5f;
    }
    le_engine_process(r->e, out, in, (uint32_t)n);
    if (!r->late) le_engine_drain_events(r->e);
    ru_note(r);
    frames -= n;
  }
}

static le_track_snapshot ru_track(ru_run* r) {
  le_track_snapshot s;
  le_engine_get_track(r->e, r->ch, &s);
  return s;
}

static void ru_import(le_engine* e, int32_t ch, int32_t lanes, int32_t len) {
  float* pcm = malloc((size_t)len * sizeof(float));
  CHECK(pcm != NULL);
  for (int32_t l = 0; l < lanes; ++l) {
    for (int32_t i = 0; i < len; ++i) {
      pcm[i] = 0.25f + (float)l + (float)i / 65536.0f;
    }
    CHECK(le_engine_import_track_lane(e, ch, l, pcm, len) == LE_OK);
  }
  free(pcm);
}

/* The rig's loop, playing, with nothing to undo. */
static void ru_open(ru_run* r, const ru_rig* c) {
  *r = (ru_run){.ch = c->base > 0, .lanes = c->lanes, .seed = 1, .block = 64};
  le_engine* e = r->e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, c->lanes, 1, 4 * c->len + 48000) ==
        LE_OK);
  CHECK(le_engine_set_looper_mode(e, c->mode) == LE_OK);
  CHECK(le_engine_set_record_offset(e, c->offset) == LE_OK);
  drain(e);
  if (c->recorded) {
    CHECK(set_lane_count_and_publish(e, r->ch, c->lanes) == LE_OK);
    for (int32_t ch = 0; ch <= r->ch; ++ch) {
      CHECK(le_engine_record(e, ch) == LE_OK);
      ru_play(r, c->len);
      CHECK(le_engine_record(e, ch) == LE_OK);
      ru_play(r, 1024);
    }
  } else {
    if (c->base > 0) ru_import(e, 0, 1, c->base);
    ru_import(e, r->ch, c->lanes, c->len);
    const int own = c->mode == LE_LOOPER_MODE_FREE ||
                    c->mode == LE_LOOPER_MODE_SONG;
    CHECK(le_engine_commit_session(
              e, own ? 0 : c->base > 0 ? c->base : c->len, 0) == LE_OK);
    drain(e);
    if (c->once) CHECK(le_engine_set_one_shot(e, r->ch, 1) == LE_OK);
    if (c->base > 0) CHECK(le_engine_play(e, 0) == LE_OK);
    CHECK(le_engine_play(e, r->ch) == LE_OK);
    drain(e);
  }
  CHECK(ru_track(r).state == LE_TRACK_PLAYING);
  CHECK(ru_track(r).undo_depth == 0);
}

/* Lets every layer land, then undoes and redoes them all. Returns how many
 * steps there were, or -1 when one gave back something that never was. [rig]
 * and [n], the gap or the number of the run, name it in the log. */
static int ru_undo_all(ru_run* r, const char* rig, int n) {
  for (int k = 0; k < 4096 && load_i32(&r->e->tracks[r->ch].a_layer_in_flight);
       ++k) {
    ru_play(r, r->block);
  }
  CHECK(!load_i32(&r->e->tracks[r->ch].a_layer_in_flight));
  le_engine_drain_events(r->e);
  const uint64_t top = ru_content(r);
  const int steps = ru_track(r).undo_depth;
  int wrong = 0, at = r->moments;
  uint64_t before = top;
  for (int k = 0; k < steps; ++k) {
    CHECK(le_engine_undo(r->e, r->ch) == LE_OK);
    drain(r->e);
    const uint64_t now = ru_content(r);
    ru_check_key(r, now);
    int i = at - 1;
    while (i >= 0 && r->seen[i] != now) --i;
    if (i < 0 || now == before) {
      printf("  FAIL: %s, %d: Undo %d of %d gives back %s\n", rig, n, k + 1,
             steps, i < 0 ? "a loop that never was" : "the same loop");
      wrong = 1;
      break;
    }
    at = i;
    before = now;
  }
  if (!wrong && before != r->seen[0]) {
    printf("  FAIL: %s, %d: the loop is not back after %d steps\n", rig, n,
           steps);
    wrong = 1;
  }
  for (int k = 0; k < steps && !wrong; ++k) {
    CHECK(le_engine_redo(r->e, r->ch) == LE_OK);
    drain(r->e);
    ru_check_key(r, ru_content(r));
  }
  if (!wrong && ru_content(r) != top) {
    printf("  FAIL: %s, %d: Redo does not bring the overdubs back\n", rig, n);
    wrong = 1;
  }
  if (r->misnamed) {
    printf("  FAIL: %s, %d: one key names two loops\n", rig, n);
    wrong = 1;
  }
  for (int k = 0; k < LE_POOL_SLOTS && ru_track(r).undo_depth > 0; ++k) {
    CHECK(le_engine_undo(r->e, r->ch) == LE_OK);
    drain(r->e);
  }
  return wrong ? -1 : steps;
}

/* Plays on to RU_START in the loop, and starts keeping what it holds. From
 * there on the loop's top, where a quantized Record starts, falls between two
 * calls. */
static void ru_to_start(ru_run* r) {
  const int32_t* const last = &r->e->trk_play_pos[r->ch]; /* frame played */
  for (int k = 0; k < 4096; ++k) {
    r->moments = 0;
    if (ru_track(r).state == LE_TRACK_STOPPED) {
      CHECK(le_engine_play(r->e, r->ch) == LE_OK);
    }
    ru_play(r, 64 - (*last + 1) % 64);
    if (*last + 1 == RU_START) return;
  }
  CHECK(0 && "the loop does not play");
}

/* An overdub, Stop, `gap` frames, and an overdub of `second` frames. */
static void ru_stop_and_record(ru_run* r, int32_t gap, int32_t second) {
  ru_to_start(r);
  CHECK(le_engine_record(r->e, r->ch) == LE_OK);
  ru_play(r, RU_FIRST);
  CHECK(le_engine_stop_track(r->e, r->ch) == LE_OK);
  ru_play(r, gap);
  CHECK(le_engine_record(r->e, r->ch) == LE_OK);
  ru_play(r, second);
  /* A loop that plays Once has ended the longer overdub by itself. */
  if (ru_track(r).state == LE_TRACK_OVERDUBBING) {
    CHECK(le_engine_record(r->e, r->ch) == LE_OK);
  }
}

/* Presses, each followed by the frames it is given: R Record, S Stop, P Play,
 * U Undo, Q Quantize on. In small letters the control thread stays away for
 * those frames: no layer is filed and no slot handed out. Nothing writes into
 * the loop between a Stop and the next Record. Returns 0 when something did. */
static int ru_press(ru_run* r, const char* presses) {
  le_engine* e = r->e;
  uint64_t still = 0; /* what the loop holds since the Stop, 0 for unknown */
  for (const char* p = presses; *p != '\0';) {
    const char key = *p;
    char* rest;
    int32_t frames = (int32_t)strtol(p + 1, &rest, 10);
    p = rest;
    while (*p == ' ') ++p;
    r->late = key >= 'a';
    switch (key) {
      case 'R': case 'r': CHECK(le_engine_record(e, r->ch) == LE_OK); break;
      case 'S': case 's': CHECK(le_engine_stop_track(e, r->ch) == LE_OK); break;
      case 'P': case 'p': CHECK(le_engine_play(e, r->ch) == LE_OK); break;
      case 'U': CHECK(le_engine_undo(e, r->ch) == LE_OK); break;
      case 'Q': CHECK(timing_gate(e, 1) == LE_OK); break;
      default: CHECK(0 && "no such press");
    }
    if ((key == 'S' || key == 's') && still == 0 && frames > 0) {
      ru_play(r, r->block);
      frames -= r->block;
      still = ru_content(r);
    } else if (key != 'S' && key != 's' && key != 'P' && key != 'p') {
      still = 0;
    }
    ru_play(r, frames);
    if (still != 0 && ru_content(r) != still) return 0;
  }
  r->late = 0;
  timing_gate(e, 0);
  le_engine_cancel_arm(e, r->ch);
  drain(e);
  if (ru_track(r).state == LE_TRACK_OVERDUBBING) {
    CHECK(le_engine_record(e, r->ch) == LE_OK);
  }
  return 1;
}

/* Turns the image of the effects on for a rig that has one. */
static void ru_heard(const ru_rig* c) {
  if (!c->recorded) return;
  le_test_heard_force = 1;
  le_test_heard_check = heard_lockstep_check;
  g_heard_check_failed = 0;
}

static void test_repunch_rows_of_presses(void) {
  printf("test_repunch_rows_of_presses\n");
  static const char* const rows[] = {
      /* Play inside the fade, and Record right after it. */
      "R704 S64 P2048",
      "R704 S64 P64 R2048 R64",
      /* Again and again, with and without a control thread. */
      "R704 S128 R128 S64 R64 S64 R2048 R64",
      "r704 s128 r128 s64 r64 s64 r2048 r64",
      "r1408 s640 r6528 s128 r704 s0",
      /* Record goes on in the fade of its own punch-out, then a Stop. */
      "R704 R128 R704 S128 R2048 R64",
      /* Several in one call. */
      "R704 S0 R0 S0 R704 S0 P0 R64",
      /* Longer than the loop. */
      "R6400 S128 R6400 S128 R6400",
      /* An Undo between them. */
      "R704 S704 U128 R704 S128 R2048",
      /* On the grid. */
      "Q0 R6400 S128 R6400 R6400 S128 R6400",
  };
  static ru_run r;
  const int force = le_test_heard_force;
  void (*const check)(le_engine*) = le_test_heard_check;
  for (int k = 0; k < RU_RIGS; ++k) {
    for (int i = 0; i < (int)(sizeof(rows) / sizeof(rows[0])); ++i) {
      ru_heard(&ru_rigs[k]);
      ru_open(&r, &ru_rigs[k]);
      ru_to_start(&r);
      const int still = ru_press(&r, rows[i]);
      const int steps = still ? ru_undo_all(&r, ru_rigs[k].name, i) : -1;
      if (!still) printf("  the loop changed after its Stop\n");
      if (steps < 1) printf("  FAIL: %s: %s\n", ru_rigs[k].name, rows[i]);
      CHECK(steps >= 1);
      if (ru_rigs[k].recorded) CHECK(!g_heard_check_failed);
      le_engine_destroy(r.e);
      le_test_heard_force = force;
      le_test_heard_check = check;
    }
  }
}

/* Record while the layer of the overdub before is still being filled, after a
 * Stop and after a punch-out's fade. A call of one frame fills 512 samples, so
 * that takes a few of them. */
static void test_repunch_while_the_layer_is_filled(void) {
  printf("test_repunch_while_the_layer_is_filled\n");
  static ru_run r;
  const int force = le_test_heard_force;
  void (*const check)(le_engine*) = le_test_heard_check;
  for (int k = 0; k < RU_RIGS; ++k) {
    const ru_rig* c = &ru_rigs[k];
    ru_heard(c);
    ru_open(&r, c);
    const le_track* t = &r.e->tracks[r.ch];
    int met = 0;
    for (int i = 0; i < 8; ++i) {
      ru_to_start(&r);
      CHECK(le_engine_record(r.e, r.ch) == LE_OK);
      ru_play(&r, RU_FIRST);
      CHECK((i & 1 ? le_engine_stop_track(r.e, r.ch)
                   : le_engine_record(r.e, r.ch)) == LE_OK);
      r.block = 1;
      r.late = i & 2;
      for (int n = 0; n < 600 && !layer_filling(t); ++n) ru_play(&r, 1);
      ru_play(&r, i & 4);
      met += layer_filling(t);
      CHECK(le_engine_record(r.e, r.ch) == LE_OK);
      ru_play(&r, 64);
      r.block = 64;
      ru_play(&r, 1024);
      r.late = 0;
      if (ru_track(&r).state == LE_TRACK_OVERDUBBING) {
        CHECK(le_engine_record(r.e, r.ch) == LE_OK);
      }
      CHECK(ru_undo_all(&r, c->name, i) == 2);
    }
    CHECK(met >= 4);
    if (c->recorded) CHECK(!g_heard_check_failed);
    le_engine_destroy(r.e);
    le_test_heard_force = force;
    le_test_heard_check = check;
  }
}

/* From the same instant to well past the punch fade (480 frames), in steps
 * shorter than a block. */
static void test_repunch_after_stop_at_every_gap(void) {
  printf("test_repunch_after_stop_at_every_gap\n");
  static ru_run r;
  const int force = le_test_heard_force;
  void (*const check)(le_engine*) = le_test_heard_check;
  for (int k = 0; k < RU_RIGS; ++k) {
    const ru_rig* c = &ru_rigs[k];
    ru_heard(c);
    ru_open(&r, c);
    int wrong = 0;
    for (int32_t gap = 0; gap <= 1200; gap += 37) {
      /* A second overdub shorter than the loop, and one that goes round. */
      const int round = gap % 2 == 0;
      ru_stop_and_record(&r, gap, round ? c->len + 1408 : 2048);
      const int steps = ru_undo_all(&r, c->name, gap);
      /* The first overdub ended at the Stop, so it has a step of its own. */
      const int want = round && !c->once ? 3 : 2;
      if (steps != want && steps >= 0) {
        printf("  FAIL: %s, %d: %d Undo steps, not %d\n", c->name, gap, steps,
               want);
        ++wrong;
      }
      if (steps < 0) ++wrong;
    }
    CHECK(wrong == 0);
    if (c->recorded) {
      le_lane* ln = &r.e->tracks[r.ch].lanes[0];
      CHECK(le_heard_has(r.e, r.ch, 0, load_i32(&ln->a_live)));
      CHECK(!g_heard_check_failed);
    }
    le_engine_destroy(r.e);
    le_test_heard_force = force;
    le_test_heard_check = check;
  }
}
