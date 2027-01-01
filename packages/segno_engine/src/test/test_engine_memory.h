/* SEG-300: the loops and their Undo steps never take the last 1 GB
 * (engine_memory.h). Included by test_engine_core.c after
 * test_engine_bounce_group.h (reuses its helpers and those of
 * test_engine_heard.h and test_engine_render.h).
 *
 * Most of it runs two engines side by side. Both get the same presses and the
 * same sound; [b] gives steps up and [a] never does. What they play has to be
 * the same, bit for bit, and the steps [b] has left have to be [a]'s newest
 * ones. A press that needs a step [b] gave up is left out: that is as far back
 * as Undo goes.
 *
 * SEGNO_MEMORY_SEEDS=N runs the random presses over N seeds instead of
 * MEM_SEEDS, and SEGNO_MEMORY_SEED=K runs seed K alone and prints each press
 * with the histories before it. */

#include "engine_own_rate.h"
#include "engine_memory.h"
#include "engine_prefault.h"

/* Each mode with and without effects, and all of that once more in a session
 * recorded at another rate (SEG-288). */
#define MEM_SEEDS 20
#define MEM_CAP 50000 /* the longest take of the pairs: a layer is shorter */
#define MEM_MB ((int64_t)1 << 20)
/* The loop of the long overdubs, as long as its layers. At MEM_RATE that is
 * over a second, so an overdub asks for one layer at a time. */
#define MEM_LOOP LE_LAYER_QUANTUM
#define MEM_RATE 44100

/* ---- the free memory the tests report ---- */

static int64_t g_mem_avail = -1; /* bytes; -1: the kernel does not say */
static int64_t mem_avail_fixed(void) { return g_mem_avail; }

/* How far a buffer of [cap] samples is filled, to the page. */
static int32_t mem_filled(const float* buf, int32_t cap) {
  while (cap > 0 && buf[(cap - 1) & ~1023] == 0.0f && buf[cap - 1] == 0.0f) {
    cap = (cap - 1) & ~1023;
  }
  return cap;
}

/* What the images at a rate of their own hold (SEG-288), each once however many
 * steps have it, less the buffers a loop was given that nobody filled: those
 * count with the lanes' buffers. A copy in the making, or on its way back, still
 * has its own (engine_own_copy.h). */
static int64_t mem_own_held(le_engine* e) {
  int64_t bytes = 0;
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    const struct le_own_image* seen[LE_POOL_SLOTS];
    int32_t n = 0;
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      const struct le_own_slot* own = le_own_at(e, c, s);
      if (own == NULL) continue;
      const uint32_t none = le_own_unfilled(own) & ~own->lent;
      for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
        const int32_t n = (int32_t)(none >> l & 1u) +
                          (none >> (LE_MAX_LANES + l) & 1u ? 2 : 0);
        bytes -= (int64_t)n * e->tracks[c].lanes[l].pool_cap[s] *
                 (int64_t)sizeof(float);
      }
      const struct le_own_image* img = le_own_image_of(own);
      int32_t k = 0;
      while (k < n && seen[k] != img) ++k;
      if (img == NULL || k < n) continue;
      seen[n++] = img;
      bytes += le_own_bytes(img);
    }
  }
  return bytes;
}

/* The bytes [e]'s loops and steps have in memory: every buffer of a layer in
 * whole, and of a take, which has room for the longest one, what it filled. */
static int64_t mem_held(le_engine* e) {
  int64_t frames = 0;
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
      le_lane* ln = &e->tracks[c].lanes[l];
      frames += e->spares[c][l].standby != NULL ? e->spares[c][l].standby_cap : 0;
      for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
        if (ln->pool[s] == NULL) continue;
        float *pl, *pr;
        const int planes = le_heard_planes(e, c, l, s, &pl, &pr) ? 3 : 1;
        int32_t n = ln->pool_cap[s];
        if (n == e->max_loop_frames) n = mem_filled(ln->pool[s], n);
        frames += (int64_t)n * planes;
      }
    }
  }
  return frames * (int64_t)sizeof(float) + mem_own_held(e);
}

/* What the kernel would say if [g_mem_rig]'s loops had [g_mem_budget] bytes to
 * fill. What is handed out and not filled yet it does not know of. */
static le_engine* g_mem_rig;
static int64_t g_mem_budget;
static int64_t mem_avail_rig(void) {
  const int64_t unfilled = le_prefault_unfilled_bytes(g_mem_rig);
  return LE_MEM_RESERVE_BYTES + g_mem_budget - mem_held(g_mem_rig) + unfilled;
}

/* Everything handed out is filled, so what a test asks for is exact. */
static void mem_fill(le_engine* e) {
  while (le_prefault_unfilled_bytes(e) > 0) le_prefault_tick(e);
}

/* ---- two engines in step ---- */

typedef struct mem_pair {
  le_engine* a;
  le_engine* b;
  uint32_t rng;
  int heard;
  int64_t frames;
  int peels[LE_MAX_TRACKS]; /* the Peels b gave up */
  int failed; /* stop at the first difference: the rest follows from it */
} mem_pair;

static uint32_t mem_rand(mem_pair* p) {
  p->rng ^= p->rng << 13;
  p->rng ^= p->rng >> 17;
  p->rng ^= p->rng << 5;
  return p->rng;
}

/* Each track's history as kind:slot, bottom first, Redo after the bar. */
static void mem_print(le_engine* e, const char* name) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) == LE_TRACK_EMPTY &&
        t->undo_count + t->redo_count == 0) {
      continue;
    }
    printf("    %s track %d state %d length %d live %d:", name, c,
           load_i32(&t->a_state), load_i32(&t->lanes[0].a_len),
           load_i32(&t->lanes[0].a_live));
    for (int i = 0; i < t->undo_count; ++i) {
      printf(" %d:%d", t->undo_stack[i].kind, t->undo_stack[i].slot);
    }
    printf(" |");
    for (int i = t->redo_count - 1; i >= 0; --i) {
      printf(" %d:%d", t->redo_stack[i].kind, t->redo_stack[i].slot);
    }
    printf("\n");
  }
}

static void mem_fail(mem_pair* p, const char* what, int32_t ch, int line) {
  if (!p->failed) {
    printf("  FAIL: %s (track %d, frame %lld, line %d)\n", what, ch,
           (long long)p->frames, line);
    mem_print(p->a, "a");
    mem_print(p->b, "b");
    g_failures++;
  }
  p->failed = 1;
}

/* Both engines alike: one input, stereo out. With [heard] a reverb on the
 * input, so every take keeps its sound with effects beside the clean one. At a
 * low rate then: after each take the engine renders its last twelve seconds
 * once more for what rings on (mem_ring_out). */
static mem_pair mem_open(int32_t mode, int heard, uint32_t seed) {
  mem_pair p = {.rng = seed * 2654435761u | 1u, .heard = heard};
  le_test_mem_available_hook = mem_avail_fixed;
  g_mem_avail = -1;
  for (int i = 0; i < 2; ++i) {
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, heard ? 4000 : 48000, 1, 2, MEM_CAP) ==
          LE_OK);
    CHECK(le_engine_set_looper_mode(e, mode) == LE_OK);
    CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
    drain(e);
    if (heard) heard_monitor_reverb(e);
    *(i == 0 ? &p.a : &p.b) = e;
  }
  return p;
}

/* Both open a session recorded at another rate: two tracks with steps either
 * side of their loops, every image kept as it was recorded (SEG-288). */
static void mem_open_session(mem_pair* p, int32_t mode) {
  enum { FRAMES = 3000 };
  static float pcm[LE_MAX_LANES][FRAMES], heard[LE_MAX_LANES][2 * FRAMES];
  static const int32_t rates[] = {44100, 96000, 32000, 48000};
  const int32_t len = 700 + (int32_t)(mem_rand(p) % 1800u);
  for (int32_t ch = 0; ch < 2; ++ch) {
    const int32_t undo = (int32_t)(mem_rand(p) % 5u);
    const int32_t redo = (int32_t)(mem_rand(p) % 3u);
    le_own_source src = {
        .lanes = 1 + (int32_t)(mem_rand(p) % 2u),
        .frames = 700 + (int32_t)(mem_rand(p) % (FRAMES - 700)),
        .rate = rates[mem_rand(p) % 4u],
        .len = len};
    if (src.rate == p->a->sample_rate) src.rate = 44100;
    for (int32_t i = 0; i <= undo + redo; ++i) {
      for (int32_t l = 0; l < src.lanes; ++l) {
        for (int32_t f = 0; f < src.frames; ++f) {
          pcm[l][f] = ((float)(mem_rand(p) & 0xffffu) / 65535.0f - .5f) * .2f;
          heard[l][2 * f] = .5f * pcm[l][f];
          heard[l][2 * f + 1] = -pcm[l][f];
        }
        src.pcm[l] = pcm[l];
        src.heard[l] = p->heard ? heard[l] : NULL;
      }
      CHECK(le_engine_import_own(p->a, ch, i, &src) == LE_OK);
      CHECK(le_engine_import_own(p->b, ch, i, &src) == LE_OK);
    }
    CHECK(finalize_layer_history(p->a, ch, undo, redo, len) == LE_OK);
    CHECK(finalize_layer_history(p->b, ch, undo, redo, len) == LE_OK);
  }
  const int one_clock = mode == LE_LOOPER_MODE_MULTI ||
                        mode == LE_LOOPER_MODE_SYNC || mode == LE_LOOPER_MODE_BAND;
  for (int i = 0; i < 2; ++i) {
    le_engine* e = i == 0 ? p->a : p->b;
    CHECK(le_engine_commit_session(e, one_clock ? len : 0, 0) == LE_OK);
    drain(e);
    CHECK(le_engine_play(e, 0) == LE_OK);
    drain(e);
  }
}

static void mem_close(mem_pair* p) {
  le_engine_destroy(p->a);
  le_engine_destroy(p->b);
  le_test_mem_available_hook = test_mem_unknown;
}

/* Has what rings on after a take with effects rendered now. The cache worker
 * would have it done at a moment that depends on the machine, and the loop
 * plays without it until then. */
static void mem_ring_out(le_engine* e) {
  for (;;) {
    le_engine_drain_events(e);
    int32_t c = 0;
    while (c < LE_MAX_TRACKS &&
           (e->heard_tail_ctl[c] == NULL || e->heard_tail[c] != NULL)) {
      ++c;
    }
    if (c == LE_MAX_TRACKS) return;
    if (le_heard_tail_worker_ready(e)) {
      le_heard_tail_worker_step(e);
    } else {
      test_sleep_ms(1); /* the worker was first */
    }
  }
}

/* [frames] of the same noise through both, in blocks of [block]. */
static void mem_run(mem_pair* p, int frames, int block) {
  float in[256], out_a[512], out_b[512];
  while (frames > 0 && !p->failed) {
    const int n = frames < block ? frames : block;
    for (int i = 0; i < n; ++i) {
      in[i] = ((float)(mem_rand(p) & 0xffffu) / 65535.0f - .5f) * .25f;
    }
    if (p->heard) {
      mem_ring_out(p->a);
      mem_ring_out(p->b);
    }
    le_engine_process(p->a, out_a, in, (uint32_t)n);
    le_engine_process(p->b, out_b, in, (uint32_t)n);
    if (memcmp(out_a, out_b, sizeof(float) * 2 * (size_t)n) != 0) {
      mem_fail(p, "the outputs differ", -1, __LINE__);
    }
    p->frames += n;
    frames -= n;
  }
}

/* One press on both. They have to take it alike. */
static int32_t mem_press(mem_pair* p, int32_t (*press)(le_engine*, int32_t),
                         int32_t ch) {
  const int32_t ra = press(p->a, ch);
  const int32_t rb = press(p->b, ch);
  if (ra != rb) {
    printf("  a said %d, b %d\n", ra, rb);
    mem_fail(p, "a press was taken differently", ch, __LINE__);
  }
  return ra;
}

static int32_t mem_record_heard(le_engine* e, int32_t ch) {
  const le_record_image image = heard_image(1, 1);
  return le_engine_record_with_image(e, ch, &image);
}

/* ---- the steps b has left are a's newest ---- */

static const le_hist_entry* mem_side(const le_track* t, int redo, int* count) {
  *count = redo ? t->redo_count : t->undo_count;
  return redo ? t->redo_stack : t->undo_stack;
}

/* The same where one of them is read from an image at a rate of its own
 * (SEG-288). */
static int mem_same_own(mem_pair* p, int32_t ch, int32_t sa, int32_t sb,
                        int32_t n) {
  static float x[MEM_CAP], y[MEM_CAP];
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    for (int plane = LE_SLOT_CLEAN; plane <= LE_SLOT_HEARD_R; ++plane) {
      const int a = le_slot_read(p->a, ch, l, sa, plane, 0, n, x, 1);
      const int b = le_slot_read(p->b, ch, l, sb, plane, 0, n, y, 1);
      if (a != b) return 0;
      if (a && memcmp(x, y, sizeof(float) * (size_t)n) != 0) return 0;
    }
  }
  return 1;
}

/* Whether [n] frames of the two slots hold the same, on every lane of [ch]. */
static int mem_same_image(mem_pair* p, int32_t ch, int32_t sa, int32_t sb,
                          int32_t n) {
  if (le_own_at(p->a, ch, sa) != NULL || le_own_at(p->b, ch, sb) != NULL) {
    return mem_same_own(p, ch, sa, sb, n);
  }
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    const le_lane* la = &p->a->tracks[ch].lanes[l];
    const le_lane* lb = &p->b->tracks[ch].lanes[l];
    if (la->pool[sa] == NULL && lb->pool[sb] == NULL) continue;
    if (la->pool[sa] == NULL || lb->pool[sb] == NULL) return 0;
    if (la->pool_cap[sa] < n || lb->pool_cap[sb] < n) return 0;
    const size_t bytes = sizeof(float) * (size_t)n;
    if (memcmp(la->pool[sa], lb->pool[sb], bytes) != 0) return 0;
    float *al, *ar, *bl, *br;
    const int ha = le_heard_planes(p->a, ch, l, sa, &al, &ar);
    const int hb = le_heard_planes(p->b, ch, l, sb, &bl, &br);
    if (ha != hb) return 0;
    if (ha && (memcmp(al, bl, bytes) != 0 || memcmp(ar, br, bytes) != 0)) {
      return 0;
    }
  }
  return 1;
}

static int mem_same_step(mem_pair* p, int32_t ch, const le_hist_entry* x,
                         const le_hist_entry* y, int32_t len) {
  if (x->kind != y->kind || x->len != y->len || x->start != y->start ||
      x->state != y->state || (x->slot < 0) != (y->slot < 0)) {
    return 0;
  }
  if (x->kind == LE_HIST_BOUNCE && x->state == LE_TRACK_EMPTY) return 1;
  if (x->len > 0) len = x->len;
  return x->slot < 0 || mem_same_image(p, ch, x->slot, y->slot, len);
}

/* The length of the loop the top step of a side was filed under. */
static int32_t mem_length_now(le_track* t) {
  const int32_t len = load_i32(&t->lanes[0].a_len);
  return len > 0 ? len : t->empty_len;
}

/* Every step b has is one of a's, in the same order, and a has no newer one,
 * but for Peels b gave up: undoing a later Peel puts the overdub it took off
 * back in its old place, which is below them. */
static void mem_check_side(mem_pair* p, int32_t ch, int redo) {
  /* An edit of the length counts before its step is filed, and the steps that
   * are there have the length from before it. */
  if (p->a->tracks[ch].length_pending) return;
  int na, nb;
  const le_hist_entry* sa = mem_side(&p->a->tracks[ch], redo, &na);
  const le_hist_entry* sb = mem_side(&p->b->tracks[ch], redo, &nb);
  int32_t len = mem_length_now(&p->a->tracks[ch]);
  int i = na - 1;
  int peels = p->peels[ch];
  for (int k = nb - 1; k >= 0; --k, --i) {
    while (i >= 0 && peels > 0 && sa[i].kind == LE_HIST_PEEL &&
           !mem_same_step(p, ch, &sa[i], &sb[k], len)) {
      --i;
      --peels;
    }
    if (i < 0 || !mem_same_step(p, ch, &sa[i], &sb[k], len)) {
      mem_fail(p, redo ? "a Redo step is not the other engine's"
                       : "an Undo step is not the other engine's",
               ch, __LINE__);
      return;
    }
    if (sa[i].len > 0) len = sa[i].len;
  }
}

/* What has to hold in [e] whatever was given up: a step's buffer is there, and
 * no two share one, except that a Clear names the loop it erased. */
static void mem_check_slots(mem_pair* p, le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  unsigned char seen[LE_POOL_SLOTS] = {0};
  /* The take of an EMPTY track is a Redo step's, or nobody's; an edit of the
   * length moves live before its step is filed. */
  if (le_effective_state(t) != LE_TRACK_EMPTY && !t->length_pending) {
    seen[load_i32(&t->lanes[0].a_live)] = 1;
  }
  for (int side = 0; side < 2; ++side) {
    int n;
    const le_hist_entry* s = mem_side(t, side, &n);
    for (int i = 0; i < n; ++i) {
      if (s[i].slot < 0) continue;
      if (le_slot_frames(e, ch, 0, s[i].slot) == 0) {
        mem_fail(p, "a step has no buffer", ch, __LINE__);
      }
      if (s[i].kind == LE_HIST_CLEAR) continue;
      if (seen[s[i].slot]) {
        mem_fail(p, "two steps share a buffer", ch, __LINE__);
      }
      seen[s[i].slot] = 1;
    }
  }
  if (le_slot_frames(e, ch, 0, load_i32(&t->lanes[0].a_live)) == 0) {
    mem_fail(p, "the loop has no buffer", ch, __LINE__);
  }
}

/* The loop itself is the same in both, whether it sounds or not. */
static void mem_check_loop(mem_pair* p, int32_t ch) {
  le_track* a = &p->a->tracks[ch];
  le_track* b = &p->b->tracks[ch];
  if (load_i32(&a->a_state) == LE_TRACK_EMPTY || p->failed) return;
  if (!mem_same_image(p, ch, load_i32(&a->lanes[0].a_live),
                      load_i32(&b->lanes[0].a_live),
                      load_i32(&a->lanes[0].a_len))) {
    mem_fail(p, "the loops differ", ch, __LINE__);
  }
}

static void mem_check(mem_pair* p) {
  for (int32_t c = 0; c < p->a->track_count && !p->failed; ++c) {
    mem_check_loop(p, c);
    mem_check_side(p, c, 0);
    mem_check_side(p, c, 1);
    mem_check_slots(p, p->b, c);
    le_snapshot sa, sb;
    le_engine_get_snapshot(p->a, &sa);
    le_engine_get_snapshot(p->b, &sb);
    if (sa.tracks[c].state != sb.tracks[c].state ||
        sa.tracks[c].length_frames != sb.tracks[c].length_frames ||
        sa.master_length_frames != sb.master_length_frames) {
      mem_fail(p, "the tracks differ", c, __LINE__);
    }
  }
}

/* Whether the next step on a side of [ch] is the same in both: b still has the
 * one a would take, and a Bounce that is still whole in a is so in b. */
static int mem_can_step(mem_pair* p, int32_t ch, int redo) {
  int na, nb;
  const le_hist_entry* sa = mem_side(&p->a->tracks[ch], redo, &na);
  const le_hist_entry* sb = mem_side(&p->b->tracks[ch], redo, &nb);
  if (na == 0 || nb == 0) return na == nb;
  le_bounce_group ga, gb;
  const int32_t ra = le_engine_bounce_group(p->a, ch, redo, &ga);
  const int32_t rb = le_engine_bounce_group(p->b, ch, redo, &gb);
  if (ra != rb || (ra == LE_OK && ga.destination != gb.destination) ||
      sa[na - 1].members != sb[nb - 1].members) {
    return 0;
  }
  return mem_same_step(p, ch, &sa[na - 1], &sb[nb - 1],
                       mem_length_now(&p->a->tracks[ch]));
}

/* Whether an Undo pressed while an overdub still runs or is being filed only
 * takes steps b has too. */
static int mem_can_queue_undo(mem_pair* p, int32_t ch) {
  const le_track* a = &p->a->tracks[ch];
  const le_track* b = &p->b->tracks[ch];
  return a->undo_count == b->undo_count || b->queued_undo < b->undo_count;
}

/* An Undo or a Redo on both, unless it needs a step b gave up. */
static int32_t mem_step(mem_pair* p, int32_t ch, int redo) {
  le_engine_drain_events(p->a);
  le_engine_drain_events(p->b);
  le_track* t = &p->a->tracks[ch];
  const int32_t st = le_effective_state(t);
  const int running = st == LE_TRACK_OVERDUBBING || load_i32(&t->a_layer_in_flight);
  if (!redo && running ? !mem_can_queue_undo(p, ch)
                       : st != LE_TRACK_RECORDING && !mem_can_step(p, ch, redo)) {
    return LE_ERR_INVALID;
  }
  int n;
  const le_hist_entry* s = mem_side(t, redo, &n);
  if (!running && n > 0 && s[n - 1].group_id != 0) { /* a Bounce, whole */
    le_bounce_group g;
    if (le_engine_bounce_group(p->a, ch, redo, &g) != LE_OK) {
      return LE_ERR_INVALID;
    }
    const le_mix_settings two = bb_lanes(g.destination, redo ? 2 : 1);
    const int32_t ra = bb_recover(p->a, g.destination, redo, NULL, 0, &two);
    const int32_t rb = bb_recover(p->b, g.destination, redo, NULL, 0, &two);
    if (ra != rb) mem_fail(p, "a Bounce moved differently", ch, __LINE__);
    return ra;
  }
  return mem_press(p, redo ? le_engine_redo : le_engine_undo, ch);
}

/* The bytes of one step of the pairs, whose loops are all shorter. */
#define MEM_STEP ((int64_t)LE_LAYER_QUANTUM * (int64_t)sizeof(float))

/* Has [e] make room for [bytes] when nothing is free. Returns how many steps
 * went for it. */
static int mem_give_up(le_engine* e, int32_t ch, int64_t bytes, le_mem_who who,
                       int* fits) {
  mem_fill(e);
  const uint64_t before = e->steps_dropped;
  g_mem_avail = LE_MEM_RESERVE_BYTES; /* nothing but the reserve */
  const int ok = le_mem_make_room(e, ch, bytes, who);
  g_mem_avail = -1;
  if (fits != NULL) *fits = ok;
  return (int)(e->steps_dropped - before);
}

/* Frees what no step uses: the spare laps of overdubs, which the callback has
 * given back with the next block (SEG-343). */
static void mem_free_spares(le_engine* e) {
  float out[128];
  const float in[64] = {0};
  for (int i = 0; i < 3; ++i) {
    le_engine_drain_events(e);
    le_engine_process(e, out, in, 64);
  }
  le_engine_drain_events(e);
  CHECK(mem_give_up(e, -1, 1024 * MEM_MB, LE_MEM_LAP, NULL) == 0);
}

/* The buffers of [t] that no step uses: what a loop of one lane has beside the
 * live one and its steps. */
static int mem_spare_laps(le_track* t) {
  int n = -1 - t->undo_count - t->redo_count;
  for (int s = 0; s < LE_POOL_SLOTS; ++s) n += t->lanes[0].pool[s] != NULL;
  return n;
}

static int mem_count_peels(const le_track* t) {
  int n = 0;
  for (int i = 0; i < t->undo_count; ++i) n += t->undo_stack[i].kind == LE_HIST_PEEL;
  for (int i = 0; i < t->redo_count; ++i) n += t->redo_stack[i].kind == LE_HIST_PEEL;
  return n;
}

/* The same for b of a pair, which notes the Peels that went. */
static int mem_drop(mem_pair* p, int32_t ch, int64_t bytes, le_mem_who who,
                    int* fits) {
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    p->peels[c] += mem_count_peels(&p->b->tracks[c]);
  }
  const int went = mem_give_up(p->b, ch, bytes, who, fits);
  for (int32_t c = 0; c < LE_MAX_TRACKS; ++c) {
    p->peels[c] -= mem_count_peels(&p->b->tracks[c]);
  }
  return went;
}

/* Frees what nothing uses, so what is asked for next costs a step. */
static void mem_sweep(mem_pair* p) {
  CHECK(mem_drop(p, 0, 1024 * MEM_MB, LE_MEM_LAP, NULL) == 0);
}

/* ---- one step at a time ---- */

/* What the app's polls do between two presses: each files what the callback has
 * finished, and a block runs between them. */
static void mem_poll(mem_pair* p) {
  for (int i = 0; i < 3; ++i) {
    le_engine_drain_events(p->a);
    le_engine_drain_events(p->b);
    mem_run(p, 64, 64);
  }
}

/* A take of [frames] on [ch] of both, or an overdub of them. */
static void mem_take(mem_pair* p, int32_t ch, int frames) {
  CHECK(mem_press(p, le_engine_record, ch) == LE_OK);
  mem_run(p, frames, 64);
  CHECK(mem_press(p, le_engine_record, ch) == LE_OK);
  mem_run(p, 2048, 64);
  mem_check(p);
}

/* One Undo step on a loop of 1024: with its fades the overdub stays within a
 * lap. */
static void mem_dub(mem_pair* p, int32_t ch) { mem_take(p, ch, 400); }

/* Undo back to the last step b has, then Redo to where it was: the same loops
 * all the way. Returns how many steps back that was. */
static int mem_walk(mem_pair* p, int32_t ch) {
  int back = 0;
  int n;
  while (!p->failed &&
         (mem_side(&p->b->tracks[ch], 0, &n), n > 0) &&
         mem_step(p, ch, 0) == LE_OK) {
    mem_run(p, 700, 64);
    mem_check(p);
    ++back;
  }
  for (int i = 0; i < back && !p->failed; ++i) {
    CHECK(mem_step(p, ch, 1) == LE_OK);
    mem_run(p, 700, 64);
    mem_check(p);
  }
  return back;
}

/* The oldest step goes first, whichever track it is on, and the newest of all
 * stays. Everything that is left can still be undone and redone. */
static void test_memory_oldest_step_first(void) {
  printf("test_memory_oldest_step_first\n");
  mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 1);
  for (int32_t c = 0; c < 3; ++c) mem_take(&p, c, 1024);
  /* edits on tracks 0 1 2 1 0 2 2 1 */
  const int32_t order[] = {0, 1, 2, 1, 0, 2, 2, 1};
  for (int i = 0; i < 8; ++i) mem_dub(&p, order[i]);
  const int64_t one = MEM_STEP;
  int left[3] = {2, 3, 3};
  mem_poll(&p);
  mem_sweep(&p); /* the spare laps go first (SEG-343) */
  for (int i = 0; i < 8; ++i) {
    for (int32_t c = 0; c < 3; ++c) CHECK(p.b->tracks[c].undo_count == left[c]);
    int fits = 0;
    /* A step's own size at a time, and one that is not there to give. */
    const int went = mem_drop(&p, -1, one, LE_MEM_LAP, &fits);
    CHECK(went == (i < 7 ? 1 : 0));
    CHECK(fits == (i < 7));
    if (i < 7) --left[order[i]];
    mem_check(&p);
    mem_run(&p, 300, 64);
  }
  CHECK(p.b->tracks[1].undo_count == 1); /* the newest of all */
  for (int32_t c = 0; c < 3; ++c) CHECK(mem_walk(&p, c) == left[c]);
  /* A new overdub may cost that one too. */
  int fits = 0;
  CHECK(mem_drop(&p, 0, one, LE_MEM_OVERDUB, &fits) == 1);
  CHECK(fits && p.b->tracks[1].undo_count == 0);
  mem_run(&p, 3000, 64);
  mem_check(&p);
  mem_close(&p);
}

/* What cannot be met costs nothing: the steps stay unless all of it fits. A
 * look gives up what it can. */
static void test_memory_all_or_nothing(void) {
  printf("test_memory_all_or_nothing\n");
  mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 2);
  mem_take(&p, 0, 1024);
  for (int i = 0; i < 4; ++i) mem_dub(&p, 0);
  const int64_t one = MEM_STEP;
  mem_poll(&p);
  mem_sweep(&p); /* the spare laps go first (SEG-343) */
  int fits = 1;
  CHECK(mem_drop(&p, 0, 4 * one, LE_MEM_LAP, &fits) == 0 && !fits);
  CHECK(mem_drop(&p, 0, 5 * one, LE_MEM_OVERDUB, &fits) == 0 && !fits);
  CHECK(p.b->tracks[0].undo_count == 4);
  CHECK(mem_drop(&p, 0, 2 * one - 100, LE_MEM_LAP, &fits) == 2 && fits);
  CHECK(mem_drop(&p, -1, 9 * one, LE_MEM_LOOK, &fits) == 1 && !fits);
  CHECK(p.b->tracks[0].undo_count == 1);
  mem_check(&p);
  mem_run(&p, 3000, 64);
  mem_close(&p);
}

/* Redo steps go after the Undo steps of all tracks, the farthest first, but
 * those of a track that starts an overdub go first: it ends them anyway. */
static void test_memory_redo_steps(void) {
  printf("test_memory_redo_steps\n");
  for (int own = 0; own < 2; ++own) {
    mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 3);
    for (int32_t c = 0; c < 2; ++c) mem_take(&p, c, 1024);
    for (int i = 0; i < 4; ++i) mem_dub(&p, 0);
    for (int i = 0; i < 2; ++i) mem_dub(&p, 1);
    for (int i = 0; i < 3; ++i) {
      CHECK(mem_step(&p, 0, 0) == LE_OK);
      mem_run(&p, 256, 64);
    }
    const le_track* t0 = &p.b->tracks[0];
    const le_track* t1 = &p.b->tracks[1];
    CHECK(t0->undo_count == 1 && t0->redo_count == 3 && t1->undo_count == 2);
    const int64_t one = MEM_STEP;
    mem_sweep(&p);
    /* The farthest one is the take's own buffer: long, and hardly filled. */
    if (own) {
      CHECK(mem_drop(&p, 0, one + 1, LE_MEM_OVERDUB, NULL) == 2);
      CHECK(t0->undo_count == 1 && t0->redo_count == 1 && t1->undo_count == 2);
    } else {
      CHECK(mem_drop(&p, -1, 2 * one, LE_MEM_LOOK, NULL) == 2);
      CHECK(t0->undo_count == 0 && t0->redo_count == 3 && t1->undo_count == 1);
      CHECK(mem_drop(&p, -1, one + 1, LE_MEM_LOOK, NULL) == 2);
      CHECK(t0->undo_count == 0 && t0->redo_count == 1 && t1->undo_count == 1);
    }
    mem_check(&p);
    CHECK(mem_step(&p, 0, 1) == LE_OK); /* the nearest Redo is still there */
    mem_run(&p, 2000, 64);
    mem_check(&p);
    CHECK(t0->redo_count == 0);
    mem_close(&p);
  }
}

/* What a history can hold at its bottom, dropped step by step: overdubs, a
 * Peel, a length edit, a Clear with the take before it, a Bounce with its
 * other tracks. */
static void mem_bottom_overdubs(mem_pair* p) {
  for (int i = 0; i < 3; ++i) mem_dub(p, 0);
}
/* Three Peels: with the first one gone, the overdubs the other two took must
 * still come back in the order they were played in. */
static void mem_bottom_peel(mem_pair* p) {
  mem_bottom_overdubs(p);
  mem_dub(p, 0);
  for (int i = 0; i < 3; ++i) {
    CHECK(mem_press(p, le_engine_peel, 0) == LE_OK);
    mem_run(p, 200, 64);
  }
  mem_dub(p, 0);
}
static void mem_length_edit(mem_pair* p, int32_t ch, int32_t edit) {
  const int32_t ra = len_edit(p->a, ch, edit);
  const int32_t rb = len_edit(p->b, ch, edit);
  if (ra != rb) mem_fail(p, "a length edit was taken differently", ch, __LINE__);
}
static void mem_bottom_length(mem_pair* p) {
  mem_length_edit(p, 0, LE_LENGTH_DOUBLE);
  CHECK(load_i32(&p->a->tracks[0].lanes[0].a_len) == 2048);
  mem_dub(p, 0);
  mem_length_edit(p, 0, LE_LENGTH_LAST_HALF);
  CHECK(load_i32(&p->a->tracks[0].lanes[0].a_len) == 1024);
  mem_dub(p, 0);
}
static void mem_bottom_clear(mem_pair* p) {
  mem_dub(p, 0);
  CHECK(mem_press(p, le_engine_clear_undoable, 0) == LE_OK);
  mem_run(p, 2048, 64);
  mem_take(p, 0, 1024); /* a new take on it, */
  mem_dub(p, 0);        /* and an overdub */
}
static void mem_bottom_clear_twice(mem_pair* p) {
  mem_bottom_clear(p);
  CHECK(mem_press(p, le_engine_clear_undoable, 0) == LE_OK);
  mem_run(p, 2048, 64);
}
/* Tracks [mask] into [dest], and the sources cleared. */
static void mem_bounce(mem_pair* p, uint32_t mask, int32_t dest) {
  const int32_t ra = bg_bounce(p->a, bg_render(p->a, mask, 0), dest);
  const int32_t rb = bg_bounce(p->b, bg_render(p->b, mask, 0), dest);
  if (ra != rb) mem_fail(p, "a Bounce was taken differently", dest, __LINE__);
  CHECK(ra == LE_OK);
  mem_run(p, 2048, 64);
}
static void mem_bottom_bounce(mem_pair* p) {
  mem_take(p, 1, 1024);
  mem_dub(p, 1);
  mem_bounce(p, 0x3, 2);
  mem_dub(p, 2);
}

static void test_memory_every_kind_at_the_bottom(void) {
  printf("test_memory_every_kind_at_the_bottom\n");
  static void (*const histories[])(mem_pair*) = {
      mem_bottom_overdubs, mem_bottom_peel, mem_bottom_length,
      mem_bottom_clear, mem_bottom_clear_twice, mem_bottom_bounce};
  for (int k = 0; k < 6; ++k) {
    /* Down to [down] steps fewer, so every kind is once the oldest one left
     * and once the one that has just gone. */
    for (int down = 0;; ++down) {
      mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, k % 2, 10 + (uint32_t)k);
      mem_take(&p, 0, 1024);
      histories[k](&p);
      int steps = 0;
      for (int32_t c = 0; c < 3; ++c) steps += p.b->tracks[c].undo_count;
      int went = 0;
      for (int i = 0; i < down; ++i) {
        went += mem_drop(&p, -1, 1, LE_MEM_LOOK, NULL);
        mem_check(&p);
        mem_run(&p, 100, 64);
      }
      for (int32_t c = 0; c < 3 && !p.failed; ++c) {
        mem_walk(&p, c);
        mem_run(&p, 500, 64);
      }
      if (p.failed) printf("  history %d, %d steps fewer\n", k, down);
      const int failed = p.failed;
      mem_close(&p);
      if (failed || went < down) break; /* only the newest is left */
      CHECK(down <= steps);
    }
  }
}

/* ---- a buffer goes only when nothing uses it ---- */

/* Record, Clear, Undo: the Clear on Redo names the loop that plays. */
static void test_memory_clear_on_redo_names_the_loop(void) {
  printf("test_memory_clear_on_redo_names_the_loop\n");
  mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 4);
  mem_take(&p, 0, 1024);
  CHECK(mem_press(&p, le_engine_clear_undoable, 0) == LE_OK);
  mem_run(&p, 1500, 64);
  CHECK(mem_step(&p, 0, 0) == LE_OK);
  mem_run(&p, 1500, 64);
  le_track* t = &p.b->tracks[0];
  CHECK(t->undo_count == 0 && t->redo_count == 1);
  CHECK(t->redo_stack[0].slot == load_i32(&t->lanes[0].a_live));
  CHECK(mem_drop(&p, -1, MEM_MB, LE_MEM_LOOK, NULL) == 1);
  CHECK(t->redo_count == 0);
  mem_run(&p, 3000, 64);
  mem_check(&p);
  mem_dub(&p, 0); /* and it can be overdubbed as before */
  mem_run(&p, 3000, 64);
  mem_close(&p);
}

/* Record, overdub, Peel, Undo: the Peel on Redo has no buffer of its
 * own, and it goes with the overdub it would take off again. */
static void test_memory_peel_on_redo_goes_with_its_overdub(void) {
  printf("test_memory_peel_on_redo_goes_with_its_overdub\n");
  mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 5);
  mem_take(&p, 1, 1024);
  mem_take(&p, 0, 1024);
  mem_dub(&p, 0);
  CHECK(mem_press(&p, le_engine_peel, 0) == LE_OK);
  mem_run(&p, 500, 64);
  CHECK(mem_step(&p, 0, 0) == LE_OK);
  mem_run(&p, 500, 64);
  mem_dub(&p, 1); /* so track 0's step is not the newest of all */
  le_track* t = &p.b->tracks[0];
  CHECK(t->undo_count == 1 && t->redo_count == 1);
  CHECK(t->redo_stack[0].kind == LE_HIST_PEEL && t->redo_stack[0].slot == -1);
  mem_poll(&p);
  mem_sweep(&p); /* the spare laps go first (SEG-343) */
  CHECK(mem_drop(&p, -1, 1, LE_MEM_LAP, NULL) == 2);
  CHECK(t->undo_count == 0 && t->redo_count == 0);
  le_snapshot s;
  le_engine_get_snapshot(p.b, &s);
  CHECK(s.tracks[0].undo_depth == 0 && s.tracks[0].redo_depth == 0);
  CHECK(s.tracks[0].peel_depth == 0);
  CHECK(le_engine_redo(p.b, 0) == LE_ERR_INVALID);
  mem_run(&p, 3000, 64);
  mem_close(&p);
}

/* A track whose history is changing keeps it: while an overdub is cleared,
 * while a Clear, an Undo or a length edit is on its way, and while a layer is
 * being filed for an Undo that waits. */
static void test_memory_keeps_a_busy_track(void) {
  printf("test_memory_keeps_a_busy_track\n");
  for (int what = 0; what < 6; ++what) {
    /* In Free a track's length is its own, so an edit of it is allowed. */
    mem_pair p = mem_open(what == 3 || what == 4 ? LE_LOOPER_MODE_FREE
                                                 : LE_LOOPER_MODE_MULTI,
                          0, 20 + (uint32_t)what);
    mem_take(&p, 1, 1024);
    mem_take(&p, 0, 1024);
    for (int i = 0; i < 3; ++i) mem_dub(&p, 0);
    mem_dub(&p, 1);
    le_track* t = &p.b->tracks[0];
    uint64_t id;
    if (what == 0 || what == 1) { /* a Clear (1: in the middle of a lap) */
      if (what == 1) {
        CHECK(mem_press(&p, le_engine_record, 0) == LE_OK);
        mem_run(&p, 300, 64);
      }
      CHECK(mem_press(&p, le_engine_clear_undoable, 0) == LE_OK);
    } else if (what == 2) { /* an Undo of the take itself */
      for (int i = 0; i < 4; ++i) CHECK(mem_step(&p, 0, 0) == LE_OK);
    } else if (what == 3) { /* a length edit, */
      CHECK(le_engine_edit_length(p.a, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
      CHECK(le_engine_edit_length(p.b, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
    } else if (what == 4) { /* and the Undo of one */
      mem_length_edit(&p, 0, LE_LENGTH_DOUBLE);
      mem_run(&p, 500, 64);
      CHECK(mem_step(&p, 0, 0) == LE_OK);
      CHECK(t->length_pending);
    } else { /* an Undo in the middle of a lap */
      CHECK(mem_press(&p, le_engine_record, 0) == LE_OK);
      mem_run(&p, 300, 64);
      CHECK(mem_step(&p, 0, 0) == LE_OK);
    }
    const int undo = t->undo_count;
    const int redo = t->redo_count;
    /* Nothing of track 0 goes until the callback has run and control has
     * filed what came of it, however much is asked for. */
    for (int i = 0; i < 3; ++i) mem_drop(&p, -1, MEM_MB, LE_MEM_LOOK, NULL);
    CHECK(t->undo_count == undo && t->redo_count == redo);
    mem_check_slots(&p, p.b, 0);
    mem_run(&p, 3000, 64);
    mem_poll(&p);
    mem_check(&p);
    /* From then on it does. */
    mem_drop(&p, -1, MEM_MB, LE_MEM_LOOK, NULL);
    CHECK(t->undo_count + t->redo_count <= 1);
    mem_check(&p);
    mem_run(&p, 3000, 64);
    if (p.failed) printf("  case %d\n", what);
    mem_close(&p);
  }
}

/* A buffer the running block may still read stays until that block is over. */
static void test_memory_waits_for_the_block(void) {
  printf("test_memory_waits_for_the_block\n");
  mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 6);
  mem_take(&p, 0, 1024);
  mem_dub(&p, 0);
  CHECK(mem_step(&p, 0, 0) == LE_OK);
  le_track* t = &p.b->tracks[0];
  const int32_t was = t->redo_stack[0].slot; /* it played until just now */
  CHECK(!le_block_over(p.b, p.b->slot_ticket[0][was]));
  CHECK(mem_drop(&p, -1, MEM_MB, LE_MEM_LOOK, NULL) == 0);
  CHECK(t->redo_count == 1 && t->lanes[0].pool[was] != NULL);
  mem_run(&p, 64, 64);
  CHECK(le_block_over(p.b, p.b->slot_ticket[0][was]));
  CHECK(mem_drop(&p, -1, MEM_MB, LE_MEM_LOOK, NULL) == 1);
  CHECK(t->redo_count == 0 && t->lanes[0].pool[was] == NULL);
  mem_run(&p, 3000, 64);
  mem_check(&p);
  mem_close(&p);
}

/* What no step uses goes before any step does: the take of a Clear that a new
 * session or a dropped step left behind, and layers a new overdub ended. */
static void test_memory_unused_buffers_first(void) {
  printf("test_memory_unused_buffers_first\n");
  mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 1, 7);
  mem_take(&p, 0, 1024);
  for (int i = 0; i < 4; ++i) mem_dub(&p, 0);
  for (int i = 0; i < 3; ++i) {
    CHECK(mem_step(&p, 0, 0) == LE_OK);
    mem_run(&p, 256, 64);
  }
  mem_dub(&p, 0); /* ends three Redo steps, whose buffers stay */
  le_track* t = &p.b->tracks[0];
  const int undo = t->undo_count;
  int held = 0;
  for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) held += t->lanes[0].pool[s] != NULL;
  CHECK(undo == 2 && held > undo + 1);
  int fits = 0;
  CHECK(mem_drop(&p, 0, MEM_STEP, LE_MEM_LAP, &fits) == 0);
  CHECK(fits && t->undo_count == undo);
  int now = 0;
  for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) now += t->lanes[0].pool[s] != NULL;
  CHECK(now < held);
  mem_check(&p);
  mem_run(&p, 3000, 64);
  mem_close(&p);
}

/* A cleared take whose Clear is given up comes back never, so its memory does.
 * The track records as if nothing had been there. */
static void test_memory_gives_back_an_erased_take(void) {
  printf("test_memory_gives_back_an_erased_take\n");
  for (int plain = 0; plain < 2; ++plain) {
    mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 1, 8);
    mem_take(&p, 0, 1024);
    mem_take(&p, 1, 1024);
    CHECK(mem_press(&p, le_engine_clear_undoable, 1) == LE_OK);
    mem_run(&p, 1000, 64);
    if (!plain) mem_dub(&p, 0); /* a newer step on another track */
    le_track* t = &p.b->tracks[1];
    const int32_t live = load_i32(&t->lanes[0].a_live);
    const float* old = t->lanes[0].pool[live];
    CHECK(old[100] != 0.0f);
    mem_poll(&p);
    mem_sweep(&p);
    if (plain) { /* the Clear is the newest step: only an overdub may take it */
      CHECK(mem_drop(&p, 0, 64, LE_MEM_LAP, NULL) == 0);
      CHECK(t->lanes[0].pool[live] == old);
    }
    CHECK(mem_drop(&p, 0, 64, plain ? LE_MEM_OVERDUB : LE_MEM_LAP, NULL) ==
          1);
    CHECK(t->undo_count == 0 && load_i32(&t->a_state) == LE_TRACK_EMPTY);
    const float* now = t->lanes[0].pool[load_i32(&t->lanes[0].a_live)];
    CHECK(now != NULL && now != old && now[100] == 0.0f);
    float *pl, *pr;
    CHECK(!le_heard_planes(p.b, 1, 0, live, &pl, &pr));
    mem_run(&p, 500, 64);
    mem_take(&p, 1, 1024);
    mem_dub(&p, 1);
    mem_walk(&p, 1);
    mem_run(&p, 2000, 64);
    mem_close(&p);
  }
}

/* A track that waits for a count-in, or for a sound, keeps the buffer its take
 * will be written to. The callback ends the wait and starts the take in two
 * stores, so control can read that nothing waits and still find the track
 * EMPTY. That is set up by hand here: the take may have begun by then. */
static void test_memory_keeps_the_buffer_of_a_waiting_take(void) {
  printf("test_memory_keeps_the_buffer_of_a_waiting_take\n");
  for (int sound = 0; sound < 2; ++sound) {
    mem_pair p = mem_open(LE_LOOPER_MODE_MULTI, 0, 9);
    le_engine* e = p.b;
    le_track* t = &e->tracks[1];
    CHECK(le_engine_set_tempo(e, 120.0f) == LE_OK);
    CHECK((sound ? record_start_sound(e, 1) : record_start_count(e, 1)) ==
          LE_OK);
    drain(e);
    CHECK(le_engine_record(e, 1) == LE_OK);
    float in[64] = {0}, out[128];
    for (int i = 0; i < 4; ++i) {
      le_engine_process(e, out, in, 64);
      le_engine_drain_events(e);
    }
    _Atomic int32_t* waits = sound ? &t->a_pending : &t->a_pending_launch;
    CHECK(load_i32(waits) != 0 && load_i32(&t->a_state) == LE_TRACK_EMPTY);
    const int32_t live = load_i32(&t->lanes[0].a_live);
    const float* buf = t->lanes[0].pool[live];
    CHECK(buf != NULL);
    CHECK(mem_give_up(e, -1, MEM_MB, LE_MEM_LOOK, NULL) == 0);
    CHECK(t->lanes[0].pool[live] == buf);

    const int32_t was = load_i32(waits), armed = e->armed[1];
    store_i32(waits, 0);
    e->armed[1] = 0;
    CHECK(mem_give_up(e, -1, MEM_MB, LE_MEM_LOOK, NULL) == 0);
    CHECK(t->lanes[0].pool[live] == buf);
    store_i32(waits, was);
    e->armed[1] = armed;

    for (int i = 0; i < 64; ++i) in[i] = .5f;
    for (int i = 0; i < 3000 && load_i32(&t->a_state) == LE_TRACK_EMPTY; ++i) {
      le_engine_process(e, out, in, 64);
      le_engine_drain_events(e);
    }
    CHECK(load_i32(&t->a_state) == LE_TRACK_RECORDING);
    CHECK(t->lanes[0].pool[live] == buf);
    mem_close(&p);
  }
}

/* ---- a session that is opened ---- */

static void mem_import(le_engine* e, int32_t ch, float level, int undo) {
  float pcm[256];
  for (int i = 0; i < 256; ++i) pcm[i] = level + (float)i / 4096.0f;
  for (int k = 0; k < undo; ++k) {
    float layer[256];
    for (int i = 0; i < 256; ++i) layer[i] = level / (float)(k + 2);
    CHECK(le_engine_import_layer(e, ch, 0, k, layer, 256) == LE_OK);
  }
  CHECK(le_engine_import_layer(e, ch, 0, undo, pcm, 256) == LE_OK);
  CHECK(finalize_layer_history(e, ch, undo, 0, 256) == LE_OK);
}

/* While a session is half way in, nothing goes. Of the steps it brought, the
 * track that has the most gives first; they go before any newer one. */
static void test_memory_opened_session(void) {
  printf("test_memory_opened_session\n");
  le_test_mem_available_hook = mem_avail_fixed;
  g_mem_avail = -1;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 2, MEM_CAP) == LE_OK);
  mem_import(e, 0, .1f, 2);
  mem_import(e, 1, .2f, 5);
  CHECK(mem_give_up(e, -1, MEM_MB, LE_MEM_LOOK, NULL) == 0);
  mem_import(e, 2, .3f, 3);
  CHECK(mem_give_up(e, -1, MEM_MB, LE_MEM_LOOK, NULL) == 0);
  CHECK(le_engine_commit_session(e, 256, 0) == LE_OK);
  drain(e);
  le_engine_drain_events(e);
  drain(e);
  const le_track* t = e->tracks;
  CHECK(t[0].undo_count == 2 && t[1].undo_count == 5 && t[2].undo_count == 3);
  /* A new overdub on track 0, newer than all of them. */
  float out[128], in[64];
  for (int i = 0; i < 64; ++i) in[i] = .05f;
  CHECK(le_engine_play(e, 0) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 4; ++i) le_engine_process(e, out, in, 64);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 40; ++i) {
    le_engine_process(e, out, in, 64);
    le_engine_drain_events(e);
  }
  const int32_t undo0 = t[0].undo_count;
  CHECK(undo0 >= 3);
  mem_free_spares(e);
  const int want[][3] = {{undo0, 4, 3}, {undo0, 3, 3}, {undo0, 2, 3}, {undo0, 2, 2}};
  for (int i = 0; i < 4; ++i) {
    CHECK(mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) == 1);
    CHECK(t[1].undo_count == want[i][1] || t[2].undo_count == want[i][2]);
    int most = 0;
    for (int c = 0; c < 3; ++c) if (t[c].undo_count > most) most = t[c].undo_count;
    CHECK(most <= 5 - i || most == undo0);
  }
  /* The session's all go before the overdub does. */
  while (mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) > 0) {
  }
  CHECK(t[1].undo_count == 0 && t[2].undo_count == 0);
  CHECK(t[0].undo_count == 1);
  le_engine_destroy(e);
  le_test_mem_available_hook = test_mem_unknown;
}

/* ---- a performance is being recorded ---- */

/* The recording keeps its own copy of every image that Undo and Redo bring in.
 * So steps can go in the middle of it, and what was played still comes out. */
static void test_memory_while_a_performance_records(void) {
  printf("test_memory_while_a_performance_records\n");
  le_engine* e = history_fixture(); /* A, A+B and the loop, A+B+C */
  float a[HR_LEN], b[HR_LEN], c[HR_LEN];
  history_layer_patterns(a, b, c);
  history_overdub_pass(e, b);
  history_overdub_pass(e, b);
  le_test_mem_available_hook = mem_avail_fixed;
  const le_track* t = &e->tracks[0];
  CHECK(t->undo_count == 4);
  const char* dir = render_test_dir("memory-history");
  const char* arm = history_arm_image(e, dir);
  CHECK(perf_arm_dir(e, dir) == LE_OK);
  drain(e);
  static float live[1024];
  int at = history_process(e, live, 0, 37, 1);
  CHECK(le_engine_undo(e, 0) == LE_OK); /* A+2B+C */
  for (int i = 0; i < 3; ++i) {
    le_engine_drain_events(e);
    at = history_process(e, live, at, 50, 16);
  }
  le_engine_drain_events(e);
  /* The spare laps first (SEG-343). */
  CHECK(mem_give_up(e, -1, 1024 * MEM_MB, LE_MEM_LAP, NULL) == 0);
  CHECK(mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) == 1); /* A */
  CHECK(mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) == 1); /* A+B */
  CHECK(t->undo_count == 1 && t->redo_count == 1);
  at = history_process(e, live, at, 50, 16);
  CHECK(le_engine_undo(e, 0) == LE_OK); /* A+B+C */
  const int undone = at;
  at = history_process(e, live, at, 50, 16);
  CHECK(fabsf(live[undone] - (a[undone % HR_LEN] + b[undone % HR_LEN] +
                              c[undone % HR_LEN])) < 1e-6f);
  CHECK(le_engine_redo(e, 0) == LE_OK); /* A+2B+C */
  at = history_process(e, live, at, 50, 16);
  le_engine_drain_events(e);
  CHECK(mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) == 1); /* the farther Redo */
  CHECK(t->undo_count == 1 && t->redo_count == 0);
  CHECK(le_engine_redo(e, 0) == LE_ERR_INVALID);
  at = history_process(e, live, at, 200, 16);
  CHECK(le_perf_disarm(e) == LE_OK);
  le_perf_log_entry facts[8];
  CHECK(history_source_facts(dir, 0, facts, 8) == 3);
  history_render_parity(e, dir, arm, live, at);
  le_engine_destroy(e);
  le_test_mem_available_hook = test_mem_unknown;
}

/* ---- the memory is really used up ---- */

/* More than a test's loops can fill. A take asks for seconds of room, which is
 * more than some tests leave: they record their loop first and set
 * g_mem_budget after it. */
#define MEM_PLENTY ((int64_t)1 << 30)

/* One engine whose loops may fill [budget] bytes. */
static le_engine* mem_rig(int64_t budget, int32_t max_frames, int heard) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, MEM_RATE, 1, 2, max_frames) == LE_OK);
  CHECK(le_engine_set_monitor_input(e, 0, 1) == LE_OK);
  drain(e);
  if (heard) heard_monitor_reverb(e);
  g_mem_rig = e;
  g_mem_budget = budget;
  le_test_mem_available_hook = mem_avail_rig;
  return e;
}

static void mem_rig_close(le_engine* e) {
  le_test_mem_available_hook = test_mem_unknown;
  g_mem_rig = NULL;
  le_engine_destroy(e);
}

/* [frames] of a constant, with the control side's poll after every block, as
 * the app has it. The most the loops held goes to [peak]. */
static void mem_rig_run(le_engine* e, float level, int frames, int64_t* peak) {
  float in[256], out[512];
  for (int i = 0; i < 256; ++i) in[i] = level;
  for (; frames > 0; frames -= 256) {
    le_engine_process(e, out, in, (uint32_t)(frames < 256 ? frames : 256));
    le_engine_drain_events(e);
    if (peak == NULL) continue;
    const int64_t held = mem_held(e) - le_prefault_unfilled_bytes(e);
    if (held > *peak) *peak = held;
  }
}

/* An overdub that goes on and on: it holds what it may and no more, the loop
 * has every lap, and Undo goes back over the laps that are left. */
static void test_memory_long_overdub(void) {
  printf("test_memory_long_overdub\n");
  enum { LEN = MEM_LOOP, LAPS = 16 };
  for (int heard = 0; heard < 2; ++heard) {
    const int64_t step = (int64_t)LEN * 4 * (heard ? 3 : 1);
    const int64_t budget = 8 * step + step / 2;
    le_engine* e = mem_rig(budget, 4 * LEN, heard);
    int64_t peak = 0;
    CHECK((heard ? mem_record_heard(e, 0) : le_engine_record(e, 0)) == LE_OK);
    mem_rig_run(e, .01f, LEN, &peak);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, LEN, &peak);
    le_track* t = &e->tracks[0];
    CHECK(load_i32(&t->lanes[0].a_len) == LEN);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .01f, LAPS * LEN - 4096, &peak); /* no lap more */
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * LEN, &peak);
    CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
    CHECK(peak <= budget);
    CHECK(e->steps_dropped > 0);
    /* The loop, a step a lap, the one being filled and the one after it. */
    CHECK(t->undo_count >= 5 && t->undo_count <= 7);
    static float pcm[LEN];
    CHECK(le_engine_export_track(e, 0, pcm, LEN) == LEN);
    CHECK(fabsf(pcm[LEN / 2] - .01f * (1 + LAPS)) < 1e-5f);
    const int undo = t->undo_count;
    for (int i = 1; i <= undo; ++i) {
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(le_engine_export_track(e, 0, pcm, LEN) == LEN);
      CHECK(fabsf(pcm[LEN / 2] - .01f * (float)(1 + LAPS - i)) < 1e-5f);
    }
    CHECK(t->undo_count == 0);
    mem_rig_close(e);
  }
}

/* With room for one step, a long overdub is one step, and Undo takes all of it
 * back. The next overdub gives that step up for its own. With no room at all
 * none starts, and the loop plays on. */
static void test_memory_last_overdub_can_be_undone(void) {
  printf("test_memory_last_overdub_can_be_undone\n");
  enum { LEN = MEM_LOOP };
  const int64_t step = (int64_t)LEN * 4;
  le_engine* e = mem_rig(MEM_PLENTY, 4 * LEN, 0);
  static float pcm[LEN];
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  g_mem_budget = 2 * step + step / 2;
  mem_rig_run(e, 0.0f, LEN, NULL);
  le_track* t = &e->tracks[0];
  const le_record_image image = {
      .revision = 1, .lane_mask = 1, .gain = {1.0f}};
  for (int round = 0; round < 3; ++round) {
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, .1f, 4 * LEN, NULL);
    CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * LEN, NULL);
    CHECK(t->undo_count == 1);
    CHECK(le_engine_export_track(e, 0, pcm, LEN) == LEN);
    CHECK(fabsf(pcm[LEN / 2] - .1f * (float)(5 + 4 * round)) < 1e-5f);
  }
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, LEN, NULL);
  CHECK(le_engine_export_track(e, 0, pcm, LEN) == LEN);
  CHECK(fabsf(pcm[LEN / 2] - .9f) < 1e-5f);
  CHECK(le_engine_redo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, LEN, NULL);
  CHECK(t->undo_count == 1);

  g_mem_budget = step; /* the rest of the app took the memory */
  CHECK(le_engine_record_with_image(e, 0, &image) != LE_OK);
  mem_rig_run(e, .1f, LEN, NULL);
  CHECK(load_i32(&t->a_state) == LE_TRACK_PLAYING);
  CHECK(le_engine_export_track(e, 0, pcm, LEN) == LEN);
  CHECK(fabsf(pcm[LEN / 2] - 1.3f) < 1e-5f);
  mem_rig_close(e);
}

/* An overdub pressed while the layer of the one before is still on its way
 * out. That layer is not its own: it needs one more, and the oldest step goes
 * for it. With no room even then it does not start. */
static void test_memory_overdub_right_after_another(void) {
  printf("test_memory_overdub_right_after_another\n");
  enum { LEN = MEM_LOOP };
  const int64_t step = (int64_t)LEN * 4;
  const le_record_image image = {
      .revision = 1, .lane_mask = 1, .gain = {1.0f}};
  static float before[LEN], after[LEN], pcm[LEN];
  for (int none = 0; none < 2; ++none) {
    le_engine* e = mem_rig(MEM_PLENTY, 4 * LEN, 0);
    le_track* t = &e->tracks[0];
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .1f, LEN, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    g_mem_budget = 3 * step + step / 2;
    mem_rig_run(e, 0.0f, LEN, NULL);
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, .1f, LEN / 4, NULL);
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * LEN, NULL);
    CHECK(t->undo_count == 1 && t->outstanding_count == 0);
    CHECK(le_engine_export_track(e, 0, before, LEN) == LEN);

    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, .1f, LEN / 4, NULL);
    CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, 0.0f, 768, NULL); /* past the fade-out, 5 ms long */
    CHECK(load_i32(&t->a_layer_in_flight) == 1);
    CHECK(t->outstanding_count == 1 && t->undo_count == 1);
    const uint64_t dropped = e->steps_dropped;
    if (none) g_mem_budget = step; /* the rest of the app took the memory */
    const int32_t rc = le_engine_record_with_image(e, 0, &image);
    CHECK((rc == LE_OK) == !none);
    CHECK(e->steps_dropped == dropped + (none ? 0u : 1u));
    CHECK(t->outstanding_count == (none ? 1 : 2));
    mem_rig_run(e, .1f, LEN / 4, NULL);
    CHECK(load_i32(&t->a_state) ==
          (none ? LE_TRACK_PLAYING : LE_TRACK_OVERDUBBING));
    if (!none) CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
    mem_rig_run(e, 0.0f, 2 * LEN, NULL);
    CHECK(t->undo_count == 2);
    for (int undo = none; undo < 2; ++undo) {
      CHECK(le_engine_export_track(e, 0, after, LEN) == LEN);
      CHECK(le_engine_undo(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 1024, NULL);
      CHECK(le_engine_export_track(e, 0, pcm, LEN) == LEN);
      int own = 0; /* what one overdub played, and nothing else */
      for (int i = 0; i < LEN; ++i) own += after[i] - pcm[i] > .099f;
      CHECK(own > LEN / 5 && own < LEN / 3);
    }
    CHECK(memcmp(pcm, before, sizeof(pcm)) == 0);
    mem_rig_close(e);
  }
}

/* On a short loop an overdub starts with a spare layer beside its own. With
 * room for one it starts without the spare. */
static void test_memory_short_loop_needs_no_spare(void) {
  printf("test_memory_short_loop_needs_no_spare\n");
  const int64_t step = (int64_t)LE_LAYER_QUANTUM * 4;
  le_engine* e = mem_rig(MEM_PLENTY, 2 * LE_LAYER_QUANTUM, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, 4096, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  mem_fill(e);
  g_mem_budget = mem_held(e) + step + step / 2;
  if (e->spares[0][0].standby != NULL) g_mem_budget -= step;
  const le_record_image image = {
      .revision = 1, .lane_mask = 1, .gain = {1.0f}};
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  CHECK(e->tracks[0].outstanding_count == 1);
  mem_rig_run(e, .1f, 3 * 4096, NULL);
  CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(e->tracks[0].undo_count == 1);
  static float pcm[4096];
  CHECK(le_engine_export_track(e, 0, pcm, 4096) == 4096);
  CHECK(fabsf(pcm[2048] - .4f) < 1e-5f);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(le_engine_export_track(e, 0, pcm, 4096) == 4096);
  CHECK(fabsf(pcm[2048] - .1f) < 1e-5f);
  mem_rig_close(e);
}

/* The layer made ready for a take that then needed none is as long as the
 * longest take. When the take is cleared, nothing uses it, and it gives back
 * what it holds though its track has no length any more: no step goes. */
static void test_memory_counts_a_cleared_takes_spare_layer(void) {
  printf("test_memory_counts_a_cleared_takes_spare_layer\n");
  enum { LEN = MEM_LOOP };
  const int64_t step = (int64_t)LEN * 4;
  le_engine* e = mem_rig(64 * step, 4 * LEN, 0);
  CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_SYNC) == LE_OK);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 512, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, 3 * LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * LEN, NULL);
  CHECK(le_engine_record(e, 1) == LE_OK);
  mem_rig_run(e, .1f, LEN, NULL);
  le_track* t = &e->tracks[1];
  CHECK(t->outstanding_count == 1);
  const int32_t spare = t->outstanding_slots[0];
  CHECK(t->lanes[0].pool_cap[spare] == e->max_loop_frames);
  /* mem_held sees what is not zero: as far as it is faulted in. */
  for (int i = 0; i < 2 * LEN; ++i) t->lanes[0].pool[spare][i] = 1.0f;
  CHECK(le_engine_clear(e, 1) == LE_OK);
  mem_rig_run(e, 0.0f, 2048, NULL);
  CHECK(load_i32(&t->a_state) == LE_TRACK_EMPTY);
  CHECK(t->lanes[0].pool[spare] != NULL);
  mem_fill(e);
  /* The erased take goes first and is counted; then there is a step short. */
  const int undo = e->tracks[0].undo_count;
  CHECK(undo >= 3);
  g_mem_budget = 0;
  g_mem_budget = -le_mem_free(e); /* nothing is free */
  const uint64_t before = e->steps_dropped;
  const int spares = mem_spare_laps(&e->tracks[0]); /* these go too */
  CHECK(le_mem_make_room(e, 0, (2 + spares) * step, LE_MEM_LAP));
  CHECK(t->lanes[0].pool[spare] == NULL);
  CHECK(e->steps_dropped == before && e->tracks[0].undo_count == undo);
  mem_rig_close(e);
}

/* Blocks until track 1's overdub has filled a layer: its report is in the ring,
 * and there is no room for the layer after it. */
static void mem_layer_ends_before_restore(le_engine* e, int stage) {
  const le_track* t = &e->tracks[0];
  if (stage != 6 || !t->undo_stack[t->undo_count - 1].fade_ready) return;
  le_test_fade_hook = NULL;
  float in[64] = {0}, out[128];
  const uint32_t had = atomic_load(&e->evt_ring.tail);
  for (int i = 0; i < 2 * MEM_LOOP / 64; ++i) {
    le_engine_process(e, out, in, 64);
    if (atomic_load(&e->evt_ring.tail) != had) break;
  }
  CHECK(atomic_load(&e->evt_ring.tail) != had);
  mem_fill(e);
  g_mem_budget = mem_held(e);
}

/* An Undo right behind a Clear waits for the callback (SEG-311). What another
 * track asks for just before the loop comes back does not take that loop. */
static void test_memory_keeps_the_loop_an_undo_brings_back(void) {
  printf("test_memory_keeps_the_loop_an_undo_brings_back\n");
  enum { LEN = MEM_LOOP };
  static float before[LEN], after[LEN];
  le_engine* e = mem_rig(1024 * MEM_MB, 4 * LEN, 0);
  for (int32_t c = 0; c < 2; ++c) {
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, .25f, LEN, NULL);
    CHECK(le_engine_record(e, c) == LE_OK);
    mem_rig_run(e, 0.0f, LEN, NULL);
    CHECK(load_i32(&e->tracks[c].a_state) == LE_TRACK_PLAYING);
  }
  CHECK(le_engine_export_track(e, 0, before, LEN) == LEN);
  CHECK(le_engine_record(e, 1) == LE_OK);
  mem_rig_run(e, .01f, 1024, NULL);
  CHECK(load_i32(&e->tracks[1].a_state) == LE_TRACK_OVERDUBBING);
  CHECK(e->tracks[1].undo_count == 0);
  CHECK(le_engine_clear_undoable(e, 0) == LE_OK);
  CHECK(le_engine_undo(e, 0) == LE_OK);
  CHECK(e->tracks[0].queued_undo == 1);
  le_test_fade_hook = mem_layer_ends_before_restore;
  mem_rig_run(e, 0.0f, 4096, NULL);
  CHECK(le_test_fade_hook == NULL); /* it ran */
  le_test_fade_hook = NULL;
  CHECK(e->tracks[1].undo_count > 0);
  CHECK(load_i32(&e->tracks[0].a_state) == LE_TRACK_PLAYING);
  CHECK(le_engine_export_track(e, 0, after, LEN) == LEN);
  CHECK(memcmp(before, after, sizeof(before)) == 0);
  mem_rig_close(e);
}

/* The app takes memory while something records: within a quarter of a second as
 * many of the oldest steps are gone. While nothing records nothing goes. */
static void test_memory_look(void) {
  printf("test_memory_look\n");
  enum { LEN = MEM_LOOP };
  const int64_t step = (int64_t)LEN * 4;
  le_engine* e = mem_rig(64 * step, 4 * LEN, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 512, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, 6 * LEN, NULL);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, 2 * LEN, NULL);
  le_track* t = &e->tracks[0];
  CHECK(t->undo_count == 6);
  mem_fill(e);
  g_mem_budget = mem_held(e) - 2 * step - step / 2;
  mem_rig_run(e, 0.0f, LEN, NULL);
  CHECK(t->undo_count == 6);
  /* A take on another track, with room for all of it. */
  g_mem_budget = 64 * step;
  CHECK(le_engine_record(e, 1) == LE_OK);
  mem_rig_run(e, .1f, 2048, NULL);
  CHECK(load_i32(&e->a_take_cap[1]) == LEN);
  CHECK(t->undo_count == 6);
  g_mem_budget = 0;
  g_mem_budget = -le_mem_free(e) - (1 + mem_spare_laps(t)) * step - step / 2;
  mem_rig_run(e, .1f, MEM_RATE / 4 + 512, NULL);
  CHECK(mem_spare_laps(t) == 0);
  CHECK(t->undo_count == 4);
  CHECK(le_mem_free(e) >= 0);
  mem_rig_close(e);
}

/* No standby is kept when it would use the reserve, and no step goes for one. */
static void test_memory_standbys_take_what_is_free(void) {
  printf("test_memory_standbys_take_what_is_free\n");
  enum { LEN = MEM_LOOP };
  const int64_t step = (int64_t)LEN * 4;
  le_engine* e = mem_rig(64 * step, 4 * LEN, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, .1f, LEN, NULL);
  g_mem_budget = mem_held(e) + step / 2;
  CHECK(le_engine_record(e, 0) == LE_OK);
  mem_rig_run(e, 0.0f, LEN, NULL);
  CHECK(e->spares[0][0].standby == NULL);
  g_mem_budget = 64 * step;
  mem_rig_run(e, 0.0f, 512, NULL);
  CHECK(e->spares[0][0].standby != NULL);
  /* Once it is there it stays, also when the rest is used up. */
  const float* kept = e->spares[0][0].standby;
  g_mem_budget = 0;
  mem_rig_run(e, 0.0f, LEN, NULL);
  CHECK(e->spares[0][0].standby == kept);
  mem_rig_close(e);
}

/* ---- the callback ---- */

/* Steps go and laps come while the callback allocates nothing. */
static void test_memory_callback_allocates_nothing(void) {
  printf("test_memory_callback_allocates_nothing\n");
#if defined(LE_TEST_HAS_ALLOC_INTERPOSER)
  enum { LEN = MEM_LOOP };
  const int64_t step = (int64_t)LEN * 4;
  le_engine* e = mem_rig(MEM_PLENTY, 4 * LEN, 0);
  float in[256], out[512];
  for (int i = 0; i < 256; ++i) in[i] = .01f;
  atomic_store(&g_test_alloc_count, 0);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int k = 0; k < 13 * LEN / 256; ++k) {
    if (k == LEN / 256) CHECK(le_engine_record(e, 0) == LE_OK);
    if (k == LEN / 256 + 2) g_mem_budget = 5 * step;
    if (k == LEN / 256 + 4) CHECK(le_engine_record(e, 0) == LE_OK);
    tl_count_allocations = 1;
    le_engine_process(e, out, in, 256);
    tl_count_allocations = 0;
    le_engine_drain_events(e);
  }
  CHECK(e->steps_dropped > 4);
  CHECK(atomic_load(&g_test_alloc_count) == 0);
  mem_rig_close(e);
#endif
}

/* ---- random presses ---- */

static int g_mem_trace;

/* Whether a render of the [mask] tracks ends without the callback: it waits for
 * a lap or a fade that is still running, and nothing plays while the test waits
 * for the render. */
static int mem_can_render(le_engine* e, uint32_t mask) {
  drain(e);
  for (int32_t c = 0; c < e->track_count; ++c) {
    if ((mask >> c & 1u) && !le_cache_source_ready(e, c)) return 0;
  }
  return 1;
}

/* An EMPTY track whose last step b gave up has no way back, and a new take is
 * then free to set the length anew. A Clear brings [a] to the same point. */
static void mem_end_way_back(mem_pair* p) {
  for (int32_t c = 0; c < p->a->track_count; ++c) {
    le_track* a = &p->a->tracks[c];
    const le_track* b = &p->b->tracks[c];
    if (le_effective_state(a) == LE_TRACK_EMPTY &&
        a->undo_count + a->redo_count > 0 &&
        b->undo_count + b->redo_count == 0) {
      mem_press(p, le_engine_clear, c);
    }
  }
}

/* Whether the take that will set the loop length still records, on a track
 * other than [ch]. */
static int mem_first_loop_records(mem_pair* p, int32_t ch) {
  if (p->a->clock.length > 0) return 0;
  for (int32_t c = 0; c < p->a->track_count; ++c) {
    le_track* t = &p->a->tracks[c];
    if (c != ch && (le_effective_state(t) == LE_TRACK_RECORDING ||
                    load_i32(&t->a_state) == LE_TRACK_RECORDING)) {
      return 1;
    }
  }
  return 0;
}

/* A press that needs no step b gave up, or a step or three given up. */
static void mem_random_op(mem_pair* p, int heard) {
  const int32_t ch = (int32_t)(mem_rand(p) % 3u);
  const uint32_t op = mem_rand(p) % 24u;
  if (g_mem_trace) {
    static const char* const names[24] = {
        [0 ... 6] = "record", [7 ... 10] = "undo", [11 ... 12] = "redo",
        "clear", "peel", "peel", "stop", "play", "length", "length", "bounce",
        [21 ... 23] = "give up"};
    printf("  frame %lld: %s %d\n", (long long)p->frames, names[op], ch);
    mem_print(p->a, "a");
    mem_print(p->b, "b");
  }
  switch (op) {
    case 0: case 1: case 2: case 3: case 4: case 5: case 6: {
      le_track* t = &p->a->tracks[ch];
      const int starts = le_effective_state(t) == LE_TRACK_EMPTY;
      /* A press that also ends the first loop is left out: what its take does
       * not fill plays on from the take erased before it (SEG-307), and b may
       * have given that one's buffer back. */
      if (starts && mem_first_loop_records(p, ch)) break;
      /* While a press that can have emptied the track is still on its way, a
       * new take is taken or not by which buffer happens to be free: the app
       * asks again when it is not. */
      if (starts && (load_i32(&t->a_state) != LE_TRACK_EMPTY ||
                     t->empty_command >
                         atomic_load_explicit(&p->a->a_commands_published,
                                              memory_order_acquire))) {
        mem_run(p, 1, 1);
      }
      mem_press(p, heard && mem_rand(p) % 2u ? mem_record_heard
                                             : le_engine_record, ch);
      /* A take that the next press ends in the same block has one frame that
       * nobody recorded: what the buffer held before. */
      if (starts) mem_run(p, 1, 1);
      break;
    }
    case 7: case 8: case 9: case 10:
      mem_step(p, ch, 0);
      break;
    case 11: case 12:
      mem_step(p, ch, 1);
      break;
    case 13:
      mem_press(p, mem_rand(p) % 4u ? le_engine_clear_undoable
                                    : le_engine_clear, ch);
      break;
    case 14: case 15: {
      le_engine_drain_events(p->a);
      le_engine_drain_events(p->b);
      if ((load_i32(&p->a->tracks[ch].a_peel_depth) > 0) ==
          (load_i32(&p->b->tracks[ch].a_peel_depth) > 0)) {
        mem_press(p, le_engine_peel, ch);
      }
      break;
    }
    case 16:
      mem_press(p, le_engine_stop_track, ch);
      break;
    case 17:
      mem_press(p, le_engine_play, ch);
      break;
    case 18: case 19: {
      const int32_t edit = (int32_t)(mem_rand(p) % 3u);
      uint64_t ia = 0, ib = 0;
      const int32_t ra = le_engine_edit_length(p->a, ch, edit, &ia);
      const int32_t rb = le_engine_edit_length(p->b, ch, edit, &ib);
      if (ra != rb) mem_fail(p, "a length edit was taken differently", ch, __LINE__);
      if (ra != LE_OK || rb != LE_OK) break;
      if (mem_rand(p) % 2u) mem_drop(p, -1, MEM_MB, LE_MEM_LOOK, NULL);
      mem_run(p, 64, 64);
      le_engine_drain_events(p->a);
      le_engine_drain_events(p->b);
      int32_t va = 1, vb = 1;
      CHECK(le_engine_read_request_result(p->a, ia, &va) == LE_OK);
      CHECK(le_engine_read_request_result(p->b, ib, &vb) == LE_OK);
      if (va != vb) mem_fail(p, "a length edit ended differently", ch, __LINE__);
      break;
    }
    case 20: {
      const uint32_t mask = 1u + mem_rand(p) % 7u;
      if (p->heard) { /* what rings on is in the mix of both, or of none */
        mem_ring_out(p->a);
        mem_ring_out(p->b);
      }
      const int can = mem_can_render(p->a, mask);
      if (mem_can_render(p->b, mask) != can) {
        mem_fail(p, "a track can be read in one engine only", ch, __LINE__);
      }
      if (!can) break;
      const le_render_request q = rr_request(mask, 0);
      uint32_t ja = 0, jb = 0;
      const int32_t ra = le_engine_render_begin(p->a, &q, &ja);
      const int32_t rb = le_engine_render_begin(p->b, &q, &jb);
      if (ra != rb) mem_fail(p, "a render was taken differently", ch, __LINE__);
      if (ra != LE_OK || rb != LE_OK) break;
      drain(p->a);
      drain(p->b);
      int32_t va, vb;
      const int32_t sa = rr_wait(p->a, ja, &va);
      const int32_t sb = rr_wait(p->b, jb, &vb);
      if (sa != sb || va != vb) mem_fail(p, "a render ended differently", ch, __LINE__);
      if (sa != LE_RENDER_DONE || p->failed) break;
      if (mem_rand(p) % 2u) mem_drop(p, -1, MEM_MB, LE_MEM_LOOK, NULL);
      if (bg_bounce(p->a, ja, ch) != bg_bounce(p->b, jb, ch)) {
        mem_fail(p, "a Bounce was taken differently", ch, __LINE__);
      }
      break;
    }
    default: {
      static const le_mem_who who[] = {LE_MEM_LAP, LE_MEM_OVERDUB, LE_MEM_LOOK};
      const le_mem_who w = who[mem_rand(p) % 3u];
      const int64_t bytes = 1 + (int64_t)(mem_rand(p) % 3u) * MEM_STEP;
      int fits = 0;
      const int64_t before = mem_held(p->b);
      const int went = mem_drop(p, w == LE_MEM_LOOK ? -1 : ch, bytes, w, &fits);
      if (!fits && went > 0 && w != LE_MEM_LOOK) {
        mem_fail(p, "steps went for nothing", ch, __LINE__);
      }
      if (went > 0 && mem_held(p->b) > before) {
        mem_fail(p, "giving steps up took memory", ch, __LINE__);
      }
      break;
    }
  }
}

static uint64_t mem_random_presses(uint32_t seed) {
  static const int32_t modes[] = {
      LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC, LE_LOOPER_MODE_FREE,
      LE_LOOPER_MODE_SONG, LE_LOOPER_MODE_BAND};
  const int heard = seed / 5u % 2u;
  mem_pair p = mem_open(modes[seed % 5u], heard, seed + 100u);
  if (seed / 10u % 2u) {
    mem_open_session(&p, modes[seed % 5u]);
  } else {
    mem_take(&p, 0, 1024);
  }
  for (int i = 0; i < 260 && !p.failed; ++i) {
    mem_random_op(&p, heard);
    mem_end_way_back(&p);
    /* Often none at all, so a press meets the one before still on its way. */
    static const int lengths[] = {0, 0, 1, 64, 300, 1024, 1500, 3000};
    static const int blocks[] = {64, 1, 256, 37};
    const int frames = lengths[mem_rand(&p) % 8u];
    const int block = blocks[mem_rand(&p) % 4u];
    mem_run(&p, frames, block == 1 && frames > 64 ? 19 : block);
    if (mem_rand(&p) % 2u) mem_poll(&p);
    mem_check(&p);
  }
  if (p.failed) printf("  seed %u\n", seed);
  const uint64_t went = p.b->steps_dropped;
  CHECK(p.a->steps_dropped == 0);
  mem_close(&p);
  return went;
}

static void test_memory_random_presses(void) {
  printf("test_memory_random_presses\n");
  const char* one = getenv("SEGNO_MEMORY_SEED");
  if (one != NULL) {
    g_mem_trace = 1;
    (void)mem_random_presses((uint32_t)atoi(one));
    return;
  }
  const char* want = getenv("SEGNO_MEMORY_SEEDS");
  const int seeds = want != NULL ? atoi(want) : MEM_SEEDS;
  uint64_t went = 0;
  for (int s = 0; s < seeds; ++s) went += mem_random_presses((uint32_t)s);
  CHECK(went > (uint64_t)seeds * 8u); /* steps did go */
}

/* ---- pool slots the callback still has ---- */

/* The slot a block plays is not used for anything new until that block is over,
 * however many presses meet in it. An Undo takes the loop's slot from the
 * callback at once, the overdub after it ends the Redo that held the slot, and a
 * length edit wants one: it would write that slot, or free what it held, while
 * the block plays it. */
static void test_memory_leaves_the_slot_a_block_plays(void) {
  printf("test_memory_leaves_the_slot_a_block_plays\n");
  for (int heard = 0; heard < 2; ++heard) {
    /* Each edit moves the loop one slot up, and a new take frees those below:
     * so many are chosen before the one that played. */
    for (int below = 1; below <= 4; ++below) {
      le_engine* e = mem_rig(100 * MEM_MB, MEM_CAP, heard);
      le_track* t = &e->tracks[0];
      const le_record_image image = {.revision = 1, .lane_mask = 1,
                                     .gain = {1.0f},
                                     .heard_mask = (uint32_t)heard};
      for (int take = 0; take < 2; ++take) {
        CHECK(le_engine_record_with_image(e, 0, &image) == LE_OK);
        mem_rig_run(e, .1f, 2048, NULL);
        CHECK(le_engine_record(e, 0) == LE_OK);
        mem_rig_run(e, 0.0f, 4096, NULL);
        for (int i = 0; take == 0 && i < below; ++i) {
          uint64_t id;
          CHECK(le_engine_edit_length(e, 0, i % 2 ? LE_LENGTH_FIRST_HALF
                                                  : LE_LENGTH_DOUBLE,
                                      &id) == LE_OK);
          mem_rig_run(e, 0.0f, 1024, NULL);
        }
        if (take == 0) CHECK(le_engine_clear(e, 0) == LE_OK);
        mem_rig_run(e, 0.0f, 1024, NULL);
      }
      const int32_t was = load_i32(&t->lanes[0].a_live);
      CHECK(was == below);
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, .1f, 1024, NULL);
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
      CHECK(t->undo_count == 1);

      float* bufs[1 + LE_HEARD_PLANES];
      const int n = le_lane_slot_buffers(e, 0, 0, was, bufs);
      CHECK(n == (heard ? 3 : 1));
      static float before[1 + LE_HEARD_PLANES][MEM_CAP];
      for (int k = 0; k < n; ++k) {
        memcpy(before[k], bufs[k], 2048 * sizeof(float));
      }
      CHECK(before[0][100] != 0.0f);
      uint64_t id;
      CHECK(le_engine_undo(e, 0) == LE_OK);
      CHECK(load_i32(&t->lanes[0].a_live) != was);
      CHECK(le_engine_record(e, 0) == LE_OK);
      CHECK(t->redo_count == 0);
      CHECK(le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id) == LE_OK);
      for (int k = 0; k < t->outstanding_count; ++k) {
        CHECK(t->outstanding_slots[k] != was);
      }
      float* now[1 + LE_HEARD_PLANES];
      CHECK(le_lane_slot_buffers(e, 0, 0, was, now) == n);
      for (int k = 0; k < n; ++k) {
        CHECK(now[k] == bufs[k]);
        CHECK(now[k] != bufs[k] ||
              memcmp(now[k], before[k], 2048 * sizeof(float)) == 0);
      }
      /* The block is over: the slot is one of the free ones again. */
      mem_rig_run(e, .1f, 256, NULL);
      CHECK(load_i32(&t->a_state) == LE_TRACK_OVERDUBBING);
      CHECK(le_block_over(e, e->slot_ticket[0][was]));
      mem_rig_run(e, .1f, 8192, NULL); /* four laps, so three more layers */
      CHECK(le_engine_record(e, 0) == LE_OK);
      mem_rig_run(e, 0.0f, 4096, NULL);
      int used = 0;
      for (int k = 0; k < t->undo_count; ++k) {
        used |= t->undo_stack[k].slot == was;
      }
      CHECK(used);
      mem_rig_close(e);
    }
  }
}

/* Whether control still counts each layer slot the callback holds on [ch], and
 * it has its buffer: a slot nobody counts is given out again, or freed as left
 * over. Asked when nothing is on its way. The old slots of an EMPTY track do
 * not matter, since its next take drops them; one that waits for a start does. */
static int mem_slots_counted(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  const int used = load_i32(&t->a_state) != LE_TRACK_EMPTY;
  const int32_t held[4] = {
      used ? t->dub_slot : -1, used ? t->dub_spare : -1,
      used ? t->dub_retire_slot : -1,
      t->pending_image.revision != 0 ? t->pending_capture_shadow - 1 : -1};
  for (int i = 0; i < 4; ++i) {
    if (held[i] < 0) continue;
    int counted = 0;
    for (int k = 0; k < t->outstanding_count; ++k) {
      counted |= t->outstanding_slots[k] == held[i];
    }
    if (!counted || t->lanes[0].pool[held[i]] == NULL) return 0;
  }
  return 1;
}

/* Presses that meet in one block do not make control lose count. */
static void test_memory_counts_the_posted_slots(void) {
  printf("test_memory_counts_the_posted_slots\n");
  const le_record_image image = {.revision = 1, .lane_mask = 1, .gain = {1.0f}};
  for (int with = 0; with < 2; ++with) {
    /* A Clear ends an overdub, which reads as running until the block is over:
     * a poll between two Records posts no slot for it. */
    le_engine* e = mem_rig(100 * MEM_MB, MEM_CAP, 0);
    le_track* t = &e->tracks[0];
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .1f, 4096, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, 0.0f, 4096, NULL);
    CHECK(le_engine_record(e, 0) == LE_OK);
    mem_rig_run(e, .1f, 1024, NULL);
    CHECK(load_i32(&t->a_layer_in_flight) && t->outstanding_count > 0);
    CHECK(le_engine_clear(e, 0) == LE_OK);
    CHECK((with ? le_engine_record_with_image(e, 0, &image)
                : le_engine_record(e, 0)) == LE_OK);
    le_engine_drain_events(e);
    CHECK(t->outstanding_count == 0);
    (void)(with ? le_engine_record_with_image(e, 0, &image)
                : le_engine_record(e, 0));
    drain(e);
    CHECK(mem_slots_counted(e, 0));
    mem_rig_close(e);

    /* With Rec/Dub a take comes with the slot of its first overdub. A second
     * press in the block that starts it waits, so the slot is not forgotten. */
    e = mem_rig(100 * MEM_MB, MEM_CAP, 0);
    t = &e->tracks[0];
    CHECK(le_engine_set_rec_dub(e, 1) == LE_OK);
    drain(e);
    CHECK((with ? le_engine_record_with_image(e, 0, &image)
                : le_engine_record(e, 0)) == LE_OK);
    const int posted = t->outstanding_count;
    CHECK(posted > 0);
    CHECK((with ? le_engine_record_with_image(e, 0, &image)
                : le_engine_record(e, 0)) == LE_ERR_NOT_READY);
    CHECK(t->outstanding_count == posted);
    drain(e);
    CHECK(load_i32(&t->a_state) == LE_TRACK_RECORDING);
    CHECK(mem_slots_counted(e, 0));
    mem_rig_close(e);
  }
}

/* The same with random presses in every mode, often several in one block, while
 * room is made for more. */
static void test_memory_counts_the_posted_slots_random(void) {
  printf("test_memory_counts_the_posted_slots_random\n");
  static const int32_t modes[] = {
      LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC, LE_LOOPER_MODE_FREE,
      LE_LOOPER_MODE_SONG, LE_LOOPER_MODE_BAND};
  le_test_mem_available_hook = mem_avail_fixed;
  g_mem_avail = -1;
  uint64_t went = 0;
  for (uint32_t seed = 0; seed < 10; ++seed) { /* each mode, Rec/Dub or not */
    mem_pair p = {.rng = (seed + 1u) * 2654435761u | 1u};
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 8000, 1, 2, 4096) == LE_OK);
    CHECK(le_engine_set_looper_mode(e, modes[seed % 5u]) == LE_OK);
    CHECK(le_engine_set_rec_dub(e, (int32_t)(seed / 5u % 2u)) == LE_OK);
    drain(e);
    int ok = 1;
    for (int i = 0; i < 1500 && ok; ++i) {
      const int32_t ch = (int32_t)(mem_rand(&p) % 3u);
      le_track* t = &e->tracks[ch];
      const le_record_image image = {.revision = 1, .lane_mask = 1,
                                     .gain = {1.0f},
                                     .heard_mask = mem_rand(&p) % 2u};
      switch (mem_rand(&p) % 20u) {
        case 0: case 1: case 2: case 3: case 4: case 5:
          (void)le_engine_record_with_image(e, ch, &image);
          break;
        case 6: case 7: (void)le_engine_record(e, ch); break;
        case 8: case 9:
          /* Not in the block of a Clear, which loses the loop (SEG-311). */
          if (le_effective_state(t) == LE_TRACK_EMPTY) drain(e);
          (void)le_engine_undo(e, ch);
          break;
        case 10: (void)le_engine_redo(e, ch); break;
        case 11: (void)le_engine_clear_undoable(e, ch); break;
        case 12: (void)le_engine_clear(e, ch); break;
        case 13: (void)le_engine_peel(e, ch); break;
        case 14: (void)le_engine_stop_track(e, ch); break;
        case 15: (void)le_engine_play(e, ch); break;
        case 16: (void)le_engine_stop_record_control(e, ch); break;
        case 17: (void)le_engine_cancel_arm(e, ch); break;
        case 18:
          (void)le_engine_set_record_start(e, 0, (int32_t)(mem_rand(&p) % 2u),
                                           LE_RECORD_START_SOUND);
          break;
        default: { /* up to four of the longest steps */
          const int64_t bytes = 1 + (int64_t)(mem_rand(&p) % 65536u);
          (void)mem_give_up(e, ch, bytes, LE_MEM_LAP, NULL);
          break;
        }
      }
      if (mem_rand(&p) % 2u) le_engine_drain_events(e);
      if (mem_rand(&p) % 3u) continue; /* the next press in the same block */
      static const int frames[] = {1, 17, 64, 300, 900, 2500};
      float in[64], out[128];
      for (int k = 0; k < 64; ++k) in[k] = .3f;
      for (int n = frames[mem_rand(&p) % 6u]; n > 0; n -= 64) {
        le_engine_process(e, out, in, (uint32_t)(n < 64 ? n : 64));
      }
      le_engine_drain_events(e);
      drain(e); /* what the poll posted has run too */
      for (int32_t c = 0; c < 3; ++c) ok &= mem_slots_counted(e, c);
      if (!ok) printf("  FAIL: seed %u, press %d\n", seed, i);
    }
    CHECK(ok);
    went += e->steps_dropped;
    le_engine_destroy(e);
  }
  CHECK(went > 30); /* steps did go */
  le_test_mem_available_hook = test_mem_unknown;
}

/* A session kept at the rate it was recorded at (SEG-288): its steps count for
 * what they hold and give it back at once, and the loop stays whole. So does a
 * take of it that was cleared for good. */
static void test_memory_steps_at_their_own_rate(void) {
  printf("test_memory_steps_at_their_own_rate\n");
  enum { FRAMES = 4410, LEN = 4800, IMAGES = 4 };
  static float in[FRAMES], was[LEN], now[LEN];
  g_mem_avail = -1;
  le_test_mem_available_hook = mem_avail_fixed;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 2, MEM_CAP) == LE_OK);
  for (int i = 0; i < IMAGES; ++i) {
    for (int f = 0; f < FRAMES; ++f) in[f] = .1f * (float)(i + 1);
    le_own_source src = {.lanes = 1, .frames = FRAMES, .rate = 44100, .len = LEN};
    src.pcm[0] = in;
    CHECK(le_engine_import_own(e, 0, i, &src) == LE_OK);
  }
  CHECK(finalize_layer_history(e, 0, IMAGES - 1, 0, LEN) == LE_OK);
  CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
  float out[128], none[64] = {0};
  for (int i = 0; i < 8; ++i) {
    le_engine_process(e, out, none, 64);
    le_engine_drain_events(e);
  }
  const le_track* t = &e->tracks[0];
  CHECK(t->undo_count == IMAGES - 1);
  CHECK(le_engine_export_track(e, 0, was, LEN) == LEN);
  const int64_t one =
      le_own_bytes(le_own_image_of(le_own_at(e, 0, t->undo_stack[0].slot)));
  CHECK(one > FRAMES * (int64_t)sizeof(float));
  for (int i = IMAGES - 2; i > 0; --i) { /* the newest step stays */
    const int64_t before = mem_held(e);
    CHECK(mem_give_up(e, -1, 1, LE_MEM_LOOK, NULL) == 1);
    CHECK(t->undo_count == i && mem_held(e) == before - one);
    CHECK(e->own_retired == NULL);
  }
  CHECK(le_engine_export_track(e, 0, now, LEN) == LEN);
  CHECK(memcmp(was, now, sizeof(was)) == 0);
  CHECK(le_engine_clear(e, 0) == LE_OK);
  for (int i = 0; i < 400; ++i) {
    le_engine_process(e, out, none, 64);
    le_engine_drain_events(e);
  }
  while (mem_give_up(e, -1, 1, LE_MEM_OVERDUB, NULL) > 0) {
  }
  CHECK(t->undo_count == 0 && e->own_count[0] == 0);
  /* The next take finds its buffer. */
  g_mem_avail = -1;
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 64; ++i) none[i] = .3f;
  for (int i = 0; i < 40; ++i) le_engine_process(e, out, none, 64);
  CHECK(le_engine_record(e, 0) == LE_OK);
  for (int i = 0; i < 8; ++i) le_engine_process(e, out, none, 64);
  CHECK(le_engine_export_track(e, 0, now, LEN) > 1000);
  CHECK(fabsf(now[1000] - .3f) < 1e-3f);
  le_engine_destroy(e);
  le_test_mem_available_hook = NULL;
}

static void run_memory_tests(void) {
  test_memory_steps_at_their_own_rate();
  test_memory_oldest_step_first();
  test_memory_all_or_nothing();
  test_memory_redo_steps();
  test_memory_every_kind_at_the_bottom();
  test_memory_clear_on_redo_names_the_loop();
  test_memory_peel_on_redo_goes_with_its_overdub();
  test_memory_keeps_a_busy_track();
  test_memory_waits_for_the_block();
  test_memory_leaves_the_slot_a_block_plays();
  test_memory_counts_the_posted_slots();
  test_memory_counts_the_posted_slots_random();
  test_memory_unused_buffers_first();
  test_memory_gives_back_an_erased_take();
  test_memory_keeps_the_buffer_of_a_waiting_take();
  test_memory_opened_session();
  test_memory_while_a_performance_records();
  test_memory_long_overdub();
  test_memory_last_overdub_can_be_undone();
  test_memory_overdub_right_after_another();
  test_memory_short_loop_needs_no_spare();
  test_memory_counts_a_cleared_takes_spare_layer();
  test_memory_keeps_the_loop_an_undo_brings_back();
  test_memory_look();
  test_memory_standbys_take_what_is_free();
  test_memory_callback_allocates_nothing();
}
