/* SEG-51: an overdub stopped part way copies the rest of its undo layer along
 * the positions its writes would have visited, and a reopen walks the same
 * positions back. Every loop length is checked against a model that writes
 * the overdub frame by frame. Included by test_engine_core.c after
 * test_engine_take_extra.h (tx_in, tx_track); at 1000 Hz a punch fade is 10
 * frames. */

enum { PO_BASE = 4000 };

typedef struct po_loop {
  int32_t len; /* track 1's, beside a primary of `base` frames */
  int32_t base;
  int32_t multiple, divisor;
  int free_mode;
} po_loop;

static const po_loop po_loops[] = {
    {PO_BASE / 2, PO_BASE, 1, 2, 0}, {PO_BASE, PO_BASE, 1, 0, 0},
    {2 * PO_BASE, PO_BASE, 2, 0, 0}, {4 * PO_BASE, PO_BASE, 4, 0, 0},
    {2700, PO_BASE, 1, 0, 1},
};

/* Track 0 silent, track 1 a loop whose every frame differs, both playing. With
 * `beats` the loop has that many at 120 BPM and follows the tempo. */
static le_engine* po_engine(const po_loop* c, int32_t cap, int32_t beats) {
  le_engine* e = tg_make_engine_cap(1000, cap);
  CHECK(le_engine_set_looper_mode(e, c->free_mode ? LE_LOOPER_MODE_FREE
                                                  : LE_LOOPER_MODE_SYNC) ==
        LE_OK);
  drain(e);
  const int32_t n = c->len > c->base ? c->len : c->base;
  float* pcm = calloc((size_t)n, sizeof(float));
  CHECK(pcm != NULL);
  CHECK(le_engine_import_track(e, 0, pcm, c->base) == LE_OK);
  for (int32_t i = 0; i < c->len; ++i) pcm[i] = 1.0f + (float)i / 262144.0f;
  CHECK(le_engine_import_track(e, 1, pcm, c->len) == LE_OK);
  free(pcm);
  CHECK(le_engine_commit_session(e, c->free_mode ? 0 : c->base, beats) ==
        LE_OK);
  if (beats > 0) {
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    tf_follow(e, -1, 1);
  }
  drain(e);
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_play(e, 1) == LE_OK);
  drain(e);
  const le_track_snapshot s = tx_track(e);
  CHECK(s.length_frames == c->len);
  CHECK(s.multiple == c->multiple);
  CHECK(s.sync_divisor == c->divisor);
  return e;
}

/* Where the next frame of track 1 plays, in the loop's own frames. */
static int32_t po_position(le_engine* e, const po_loop* c) {
  if (c->free_mode) return e->tracks[1].free_clock.position;
  const int64_t laps =
      (int64_t)e->loop_iteration - (int64_t)e->tracks[1].start_iter;
  return (int32_t)((laps * c->base + e->clock.position) % c->len);
}

/* The model: the loop, the layer under the running pass, and the writes. */
typedef struct po_model {
  float *live, *layer;
  int32_t pos, writes;
  float gain;
} po_model;

/* Plays `frames` of the signal into the engine and the model. */
static void po_dub(le_engine* e, const po_loop* c, po_model* m, int64_t* at,
                   int frames, int32_t offset, float target) {
  /* The latency moves a write back inside its own base loop. */
  const int32_t seg = c->len / c->multiple;
  for (int i = 0; i < frames; ++i) {
    if (target > m->gain) {
      m->gain += 1.0f / 10.0f;
      if (m->gain > target) m->gain = target;
    } else if (target < m->gain) {
      m->gain -= 1.0f / 10.0f;
      if (m->gain < target) m->gain = target;
    }
    if (m->gain > 0.0f) {
      if (m->writes % c->len == 0) {
        memcpy(m->layer, m->live, (size_t)c->len * sizeof(float));
      }
      const int32_t in_seg = m->pos % seg;
      const int32_t w =
          m->pos - in_seg + (((in_seg - offset) % seg) + seg) % seg;
      m->live[w] += tx_in(*at + i) * m->gain;
      m->writes++;
    }
    m->pos = (m->pos + 1) % c->len;
  }
  tx_feed(e, at, frames);
}

static int po_differs(const float* got, const float* want, int32_t len) {
  int bad = 0;
  for (int32_t i = 0; i < len; ++i) {
    if (fabsf(got[i] - want[i]) <= 1e-5f) continue;
    if (bad++ == 0) printf("  FAIL: at %d: %g, want %g\n", i, got[i], want[i]);
  }
  return bad;
}

static int po_wrong(le_engine* e, const float* want, int32_t len) {
  float* got = malloc((size_t)len * sizeof(float));
  CHECK(got != NULL);
  CHECK(le_engine_export_track(e, 1, got, len) == len);
  const int bad = po_differs(got, want, len);
  free(got);
  return bad;
}

static po_model po_start(le_engine* e, const po_loop* c, int32_t at) {
  po_model m = {.live = malloc((size_t)c->len * sizeof(float)),
                .layer = malloc((size_t)c->len * sizeof(float))};
  CHECK(m.live != NULL && m.layer != NULL);
  tg_advance(e, (at - po_position(e, c) + c->len) % c->len);
  m.pos = po_position(e, c);
  CHECK(m.pos == at);
  CHECK(le_engine_export_track(e, 1, m.live, c->len) == c->len);
  return m;
}

static void po_end(le_engine* e, po_model* m) {
  free(m->live);
  free(m->layer);
  le_engine_destroy(e);
}

/* The loop, its undo and its redo after a punch-out, at every loop length:
 * overdubs inside the loop, across its end, across the primary's, and longer
 * than the loop, with a latency shorter and longer than the half loop. */
static void test_punch_out_layer_at_every_length(void) {
  printf("test_punch_out_layer_at_every_length\n");
  static const int32_t starts[] = {0, 500, 1900};
  static const int32_t runs[] = {40, 300, 1700, 2500};
  static const int32_t offsets[] = {0, 37, 2300};
  for (size_t l = 0; l < sizeof(po_loops) / sizeof(po_loops[0]); ++l) {
    const po_loop* c = &po_loops[l];
    for (int v = 0; v < 4 * 4 * 3; ++v) {
      const int32_t at = v % 4 < 3 ? starts[v % 4] : c->len - 20;
      const int32_t run = runs[v / 4 % 4], offset = offsets[v / 16];
      le_engine* e = po_engine(c, 20000, 0);
      CHECK(le_engine_set_record_offset(e, offset) == LE_OK);
      po_model m = po_start(e, c, at);
      int64_t in = 0;
      CHECK(le_engine_record(e, 1) == LE_OK);
      po_dub(e, c, &m, &in, run, offset, 1.0f);
      CHECK(le_engine_record(e, 1) == LE_OK);
      po_dub(e, c, &m, &in, 20, offset, 0.0f);
      settle_layers(e);
      int bad = po_wrong(e, m.live, c->len);
      CHECK(tx_track(e).undo_depth == (m.writes + c->len - 1) / c->len);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      drain(e);
      bad += po_wrong(e, m.layer, c->len);
      CHECK(le_engine_redo(e, 1) == LE_OK);
      drain(e);
      bad += po_wrong(e, m.live, c->len);
      if (bad != 0) {
        printf("  FAIL: length %d from %d for %d, offset %d\n", c->len, at,
               run, offset);
      }
      CHECK(bad == 0);
      po_end(e, &m);
    }
  }
}

/* The device goes during the overdub: the unfinished pass is taken back, and
 * nothing else, at every loop length. */
static void test_punch_out_reopen_at_every_length(void) {
  printf("test_punch_out_reopen_at_every_length\n");
  for (size_t l = 0; l < sizeof(po_loops) / sizeof(po_loops[0]); ++l) {
    const po_loop* c = &po_loops[l];
    for (int v = 0; v < 4; ++v) {
      const int32_t at = v & 1 ? c->len - 20 : 500;
      const int32_t offset = v & 2 ? 2300 : 0;
      le_engine* e = po_engine(c, 20000, 0);
      CHECK(le_engine_set_record_offset(e, offset) == LE_OK);
      po_model m = po_start(e, c, at);
      int64_t in = 0;
      CHECK(le_engine_record(e, 1) == LE_OK);
      po_dub(e, c, &m, &in, 1500, offset, 1.0f);
      CHECK(po_wrong(e, m.live, c->len) == 0);
      int32_t outcome = -99;
      CHECK(le_engine_reopen_configured(e, 1000, 1, 1, 20000, &outcome,
                                        NULL) == LE_OK);
      CHECK(outcome == LE_REOPEN_RETAINED);
      CHECK(po_wrong(e, m.layer, c->len) == 0);
      CHECK(tx_track(e).undo_depth == 0);
      po_end(e, &m);
    }
  }
}

/* A half loop whose copy takes several blocks, reopened in the middle of it
 * or left to finish, writes nothing past the half. */
static void test_punch_out_half_drains_over_blocks(void) {
  printf("test_punch_out_half_drains_over_blocks\n");
  const int32_t len = 2 * LE_DRAIN_CHUNK_MAX + 8000;
  const po_loop c = {len, 2 * len, 1, 2, 0};
  for (int reopen = 0; reopen < 2; ++reopen) {
    le_engine* e = po_engine(&c, 4 * len, 0);
    po_model m = po_start(e, &c, len - 200);
    int64_t in = 0;
    CHECK(le_engine_record(e, 1) == LE_OK);
    po_dub(e, &c, &m, &in, 1000, 0, 1.0f);
    CHECK(le_engine_record(e, 1) == LE_OK);
    po_dub(e, &c, &m, &in, 64, 0, 0.0f);
    tg_advance(e, 64);
    const le_track* t = &e->tracks[1];
    CHECK(t->dub_draining && t->dub_count < len);
    if (reopen) {
      int32_t outcome = -99;
      CHECK(le_engine_reopen_configured(e, 1000, 1, 1, 4 * len, &outcome,
                                        NULL) == LE_OK);
      CHECK(outcome == LE_REOPEN_RETAINED);
    } else {
      settle_layers(e);
      CHECK(po_wrong(e, m.live, len) == 0);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      drain(e);
    }
    CHECK(po_wrong(e, m.layer, len) == 0);
    po_end(e, &m);
  }
}

/* A tempo change while the copy still runs gives the shared loop another
 * length. The layer is the loop as it was, over its own length, whether the
 * new loop is longer or shorter and whether the copy ends or the device goes
 * first. */
static void test_punch_out_drain_across_a_retime(void) {
  printf("test_punch_out_drain_across_a_retime\n");
  const int32_t base = 2 * LE_DRAIN_CHUNK_MAX + 14464; /* 80000 frames */
  static const float tempos[] = {90.0f, 150.0f};
  for (int v = 0; v < 12; ++v) {
    const int kind = v / 4; /* a half loop, one loop, two loops */
    const po_loop c = {kind == 0 ? base / 2 : kind * base, base,
                       kind == 2 ? 2 : 1, kind == 0 ? 2 : 0, 0};
    const int32_t cap = 4 * base;
    le_engine* e = po_engine(&c, cap, 160); /* 40 bars of 2000 frames */
    po_model m = po_start(e, &c, c.len - 20000);
    int64_t in = 0;
    CHECK(le_engine_record(e, 1) == LE_OK);
    po_dub(e, &c, &m, &in, 1000, 0, 1.0f);
    CHECK(le_engine_record(e, 1) == LE_OK);
    po_dub(e, &c, &m, &in, 10, 0, 0.0f);
    tg_advance(e, 2);
    const int32_t shadow = e->tracks[1].dub_slot;
    CHECK(shadow >= 0);
    CHECK(e->tracks[1].dub_count > 0 && e->tracks[1].dub_count < c.len);
    CHECK(le_engine_set_tempo(e, tempos[v & 1]) == LE_OK);
    tg_advance(e, 1);
    le_snapshot s;
    le_engine_get_snapshot(e, &s);
    CHECK(s.master_length_frames == (v & 1 ? 64000 : 106667 + (kind == 0)));
    CHECK(e->tracks[1].dub_slot == shadow); /* the copy still runs */
    if (v & 2) {
      /* A half has little left; the others go on past the shorter loop. */
      if (kind != 0) tg_advance(e, 128);
      CHECK(e->tracks[1].dub_draining && e->tracks[1].dub_count < c.len);
      int32_t outcome = -99;
      CHECK(le_engine_reopen_configured(e, 1000, 1, 1, cap, &outcome, NULL) ==
            LE_OK);
      CHECK(outcome == LE_REOPEN_RETAINED);
    } else {
      settle_layers(e);
      CHECK(po_wrong(e, m.live, c.len) == 0);
      CHECK(le_engine_undo(e, 1) == LE_OK);
      drain(e);
    }
    CHECK(po_wrong(e, m.layer, c.len) == 0);
    po_end(e, &m);
  }
}

static void run_punch_out_tests(void) {
  test_punch_out_layer_at_every_length();
  test_punch_out_reopen_at_every_length();
  test_punch_out_half_drains_over_blocks();
  test_punch_out_drain_across_a_retime();
}
