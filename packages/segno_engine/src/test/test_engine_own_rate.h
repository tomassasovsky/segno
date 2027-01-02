/* SEG-288: loops kept at the rate they were recorded at (engine_own_rate.h).
 *
 * Nearly every test here runs two engines in step. `own` holds each image as
 * it was recorded, at another rate than the device's; `twin` holds the same
 * images converted beforehand by the same filter, as ordinary loops. Whatever
 * the two play, export, edit, print, render or capture has to be the same
 * samples, and the twin's paths are the ones every other test covers.
 * Included by test_engine_core.c (shares its harness: CHECK, drain, the
 * render, Bounce and pitch helpers). */
#include "engine_own_copy.h"
#include "engine_own_rate.h"

/* The two run the same arithmetic in different functions, where a compiler
 * that fuses multiplies and adds may round a last bit differently. */
#define OWN_TOLERANCE 4e-6f
/* The longest loop, and the cap of a take. */
#define OWN_CAP 32000

/* ---- what the filter gives ---- */

/* The recorded rates against the device's: a little apart, twice, and over
 * four times, each way. */
static const int32_t own_rates[][2] = {
    {44100, 48000}, {48000, 44100}, {44100, 96000}, {96000, 48000},
    {88200, 48000}, {192000, 44100}, {22050, 48000},
};
#define OWN_RATES ((int)(sizeof(own_rates) / sizeof(own_rates[0])))

static le_engine* own_engine(int32_t sr, int32_t ch_out) {
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, sr, 1, ch_out, OWN_CAP) == LE_OK);
  return e;
}

/* One image of one lane. */
static le_own_source own_source(const float* pcm, int32_t frames, int32_t rate,
                                int32_t len) {
  le_own_source s;
  memset(&s, 0, sizeof(s));
  s.lanes = 1;
  s.frames = frames;
  s.rate = rate;
  s.len = len;
  s.pcm[0] = pcm;
  return s;
}

/* Tones that fit the loop come out as the same tones at the device's rate,
 * over the loop point too, and one above half the device's rate does not
 * come out at all. */
static void test_own_rate_reads_the_audio(void) {
  printf("test_own_rate_reads_the_audio\n");
  static float in[OWN_CAP], out[OWN_CAP];
  for (int k = 0; k < OWN_RATES; ++k) {
    const int32_t rate = own_rates[k][0], sr = own_rates[k][1];
    const int32_t frames = rate / 10, len = sr / 10;
    const int32_t low = rate < sr ? rate : sr;
    /* Cycles in a tenth of a second: 100 Hz, 3 kHz, and 0.8 of the lower
     * half rate, which the filter passes whole. */
    const int32_t cycles[3] = {10, 300, low / 25};
    for (int32_t i = 0; i < frames; ++i) {
      double s = 0.0;
      for (int c = 0; c < 3; ++c) {
        s += 0.3 * sin(2.0 * M_PI * cycles[c] * i / frames + c);
      }
      in[i] = (float)s;
    }
    le_engine* e = own_engine(sr, 1);
    const le_own_source src = own_source(in, frames, rate, len);
    CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
    CHECK(le_slot_frames(e, 0, 0, 0) == len);
    CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 0, len, out, 1) == 1);
    double worst = 0.0;
    for (int32_t p = 0; p < len; ++p) {
      double s = 0.0;
      for (int c = 0; c < 3; ++c) {
        s += 0.3 * sin(2.0 * M_PI * cycles[c] * p / len + c);
      }
      worst = fmax(worst, fabs(s - out[p]));
    }
    if (!(worst < 2e-5)) {
      printf("  FAIL: %d to %d is off by %g\n", rate, sr, worst);
      g_failures++;
    }
    if (rate > 3 * sr / 2) {
      /* 0.62 of the device's rate folds to 0.38 of it when nothing stops
       * it. */
      const int32_t high = (int32_t)(0.062 * sr);
      for (int32_t i = 0; i < frames; ++i) {
        in[i] = 0.5f * (float)sin(2.0 * M_PI * high * i / frames);
      }
      CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
      CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 0, len, out, 1) == 1);
      worst = 0.0;
      for (int32_t p = 0; p < len; ++p) worst = fmax(worst, fabs(out[p]));
      CHECK(worst < 2e-5);
    }
    le_engine_destroy(e);
  }
}

/* What is kept for one frame of an image is no other image's. */
static void test_own_rate_kept_coefficients(void) {
  printf("test_own_rate_kept_coefficients\n");
  static float in[1000];
  for (int32_t i = 0; i < 1000; ++i) in[i] = 0.4f * (float)sin(0.37 * i);
  le_engine* e = own_engine(48000, 1);
  struct le_own_row kept, fresh;
  kept.image = 0;
  kept.ahead = fresh.ahead = NULL;
  for (int32_t len = 1088; len < 1092; ++len) {
    const le_own_source src = own_source(in, 1000, 44100, len);
    struct le_own_image* img = le_own_make(e, &src);
    CHECK(img != NULL);
    if (img == NULL) break;
    fresh.image = 0;
    const le_own_view view = {img, img->pcm[0], NULL, NULL};
    const float x = le_own_sample(&fresh, &view, 700);
    CHECK(le_own_sample(&kept, &view, 700) == x);
    CHECK(le_own_sample(&kept, &view, 700) == x);
    le_own_release(img);
  }
  le_engine_destroy(e);
}

/* A loop shorter than the filter, down to one frame, reads as the same loop
 * written out several times over. */
static void test_own_rate_short_loops(void) {
  printf("test_own_rate_short_loops\n");
  static float in[OWN_CAP], one[OWN_CAP], many[OWN_CAP];
  for (int k = 0; k < OWN_RATES; ++k) {
    const int32_t rate = own_rates[k][0], sr = own_rates[k][1];
    for (int32_t frames = 1; frames <= 71; frames += frames < 5 ? 1 : 11) {
      int32_t len = (int32_t)((double)frames * sr / rate + 0.5);
      if (len < 1) len = 1;
      const int32_t times = 2 + LE_OWN_MAX_TAPS / frames;
      CHECK(frames * times <= OWN_CAP && len * times <= OWN_CAP);
      for (int32_t i = 0; i < frames * times; ++i) {
        in[i] = 0.4f * (float)sin(1.7 * (i % frames)) + 0.1f;
      }
      le_engine* e = own_engine(sr, 1);
      le_own_source src = own_source(in, frames, rate, len);
      CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
      CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 0, len, one, 1) == 1);
      src.frames = frames * times;
      src.len = len * times;
      CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
      CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 0, len * times, many,
                         1) == 1);
      int bad = 0;
      for (int32_t p = 0; p < len * times; ++p) bad += many[p] != one[p % len];
      if (bad) {
        printf("  FAIL: %d frames at %d on %d: %d differ\n", frames, rate, sr,
               bad);
        g_failures++;
      }
      le_engine_destroy(e);
    }
  }
}

/* An image at a rate of its own takes the place of one whose audio never came,
 * and none of another ordinal. */
static void test_own_rate_import_ends_blocks(void) {
  printf("test_own_rate_import_ends_blocks\n");
  static float pcm[200];
  le_engine* e = heard_engine(48000);
  const le_own_source src = own_source(pcm, 100, 24000, 200);
  CHECK(le_engine_import_begin(e, 0, 0, 0, 0, 200) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 60) == LE_OK);
  CHECK(le_engine_import_own(e, 0, 1, &src) == LE_ERR_INVALID);
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
  CHECK(le_engine_import_write(e, 0, 0, 0, 0, pcm, 60) == LE_ERR_INVALID);
  CHECK(finalize_layer_history(e, 0, 0, 0, 200) == LE_OK);
  /* The next waits for the audio of every input, not only the first. */
  CHECK(le_engine_import_begin(e, 0, 1, 0, 0, 200) == LE_OK);
  CHECK(le_engine_import_own(e, 0, 1, &src) == LE_ERR_INVALID);
  CHECK(le_engine_import_write(e, 0, 1, 0, 0, pcm, 200) == LE_OK);
  CHECK(le_engine_import_own(e, 0, 1, &src) == LE_OK);
  le_engine_destroy(e);
}

/* What the import refuses, and what a slot without such audio answers. */
static void test_own_rate_import_checks(void) {
  printf("test_own_rate_import_checks\n");
  static float in[400], out[400];
  for (int i = 0; i < 400; ++i) in[i] = 0.25f;
  le_engine* e = le_engine_create();
  le_own_source src = own_source(in, 100, 24000, 200);
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_ERR_NOT_RUNNING);
  CHECK(le_engine_configure(e, 48000, 1, 1, 1000) == LE_OK);
  CHECK(le_engine_import_own(NULL, 0, 0, &src) == LE_ERR_INVALID);
  CHECK(le_engine_import_own(e, 0, 0, NULL) == LE_ERR_INVALID);
  CHECK(le_engine_import_own(e, -1, 0, &src) == LE_ERR_INVALID);
  CHECK(le_engine_import_own(e, 0, LE_POOL_SLOTS, &src) == LE_ERR_INVALID);
  le_own_source bad = src;
  bad.len = 1001; /* over the cap of a take */
  CHECK(le_engine_import_own(e, 0, 0, &bad) == LE_ERR_INVALID);
  bad = src;
  bad.lanes = LE_MAX_LANES + 1;
  CHECK(le_engine_import_own(e, 0, 0, &bad) == LE_ERR_INVALID);
  bad = src;
  bad.rate = 48000; /* the device's own: an ordinary loop */
  bad.len = 100;
  CHECK(le_engine_import_own(e, 0, 0, &bad) == LE_ERR_INVALID);
  bad = src;
  bad.pcm[0] = NULL; /* a heard image of silence */
  bad.heard[0] = in;
  CHECK(le_engine_import_own(e, 0, 0, &bad) == LE_ERR_INVALID);
  CHECK(e->own_count[0] == 0 && e->own_rows == NULL); /* nothing made */

  src.lanes = 2; /* and a silent second lane */
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
  CHECK(e->own_count[0] == 1 && le_own_at(e, 0, 0) != NULL);
  CHECK(e->tracks[0].lanes[0].pool[0] == NULL);
  CHECK(le_slot_frames(e, 0, 0, 0) == 200);
  CHECK(le_slot_frames(e, 0, 1, 0) == 200);
  CHECK(!le_slot_heard(e, 0, 0, 0));
  out[0] = out[1] = 9.0f;
  CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_HEARD_L, 0, 2, out, 1) == 0);
  CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 199, 2, out, 1) == 0);
  CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, -1, 2, out, 1) == 0);
  CHECK(le_slot_read(e, 0, 0, 1, LE_SLOT_CLEAN, 0, 2, out, 1) == 0);
  CHECK(out[0] == 9.0f && out[1] == 9.0f); /* nothing written */
  CHECK(le_slot_read(e, 0, 1, 0, LE_SLOT_CLEAN, 0, 2, out, 2) == 1);
  CHECK(out[0] == 0.0f && out[1] == 9.0f && out[2] == 0.0f);

  /* The published history holds the image at exactly its length. */
  int32_t lens[1] = {199};
  CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, lens, 1) ==
        LE_ERR_INVALID);
  lens[0] = 200;
  /* A layer imported over it takes its place, on every lane. */
  CHECK(le_engine_import_own(e, 0, 3, &src) == LE_OK);
  CHECK(e->own_count[0] == 2);
  CHECK(le_engine_import_layer(e, 0, 0, 3, in, 200) == LE_OK);
  CHECK(e->own_count[0] == 1 && le_own_at(e, 0, 3) == NULL);
  CHECK(le_slot_read(e, 0, 0, 3, LE_SLOT_CLEAN, 0, 200, out, 1) == 1);
  CHECK(memcmp(in, out, 200 * sizeof(float)) == 0);
  CHECK(le_engine_import_own(e, 0, 3, &src) == LE_OK); /* past the history */
  CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, lens, 1) ==
        LE_OK);
  CHECK(e->own_count[0] == 1 && le_own_at(e, 0, 3) == NULL);
  CHECK(le_engine_commit_session(e, 200, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_ERR_INVALID); /* not EMPTY */
  le_track_snapshot t;
  le_engine_get_track(e, 0, &t);
  CHECK(t.length_frames == 200 && t.state == LE_TRACK_STOPPED);
  le_lane_snapshot l;
  le_engine_get_lane(e, 0, 0, &l);
  CHECK(l.recoverable == 1);
  le_engine_get_lane(e, 0, 1, &l);
  CHECK(l.recoverable == 0);

  /* Another device rate drops it, as it drops every loop. */
  CHECK(le_engine_configure(e, 44100, 1, 1, 1000) == LE_OK);
  CHECK(e->own_count[0] == 0 && le_own_at(e, 0, 0) == NULL);
  CHECK(e->own_retired == NULL);
  le_engine_destroy(e);
}

/* ---- the two engines ---- */

typedef struct own_pair {
  le_engine* own;
  le_engine* twin;
  int32_t block;
  uint32_t seed; /* of the input */
} own_pair;

/* The images of one track, each `frames` recorded frames at `rate` for `len`
 * of the device. */
typedef struct own_take {
  int32_t rate, frames, len;
  int32_t lanes;
  int32_t undo, redo; /* layers either side of the live image */
  uint32_t heard;     /* the lanes with a heard image */
  uint32_t silent;    /* the lanes without audio */
} own_take;

static own_pair own_pair_make(int32_t sr, int32_t mode) {
  own_pair p = {own_engine(sr, 2), own_engine(sr, 2), 64, 1u};
  le_engine* both[2] = {p.own, p.twin};
  for (int k = 0; k < 2; ++k) {
    CHECK(le_engine_set_looper_mode(both[k], mode) == LE_OK);
    CHECK(le_engine_set_sync_tempo(both[k], 0) == LE_OK);
    drain(both[k]);
  }
  return p;
}

static void own_pair_free(own_pair* p) {
  le_engine_destroy(p->own);
  le_engine_destroy(p->twin);
}

static uint32_t own_hash(uint32_t x) {
  x ^= x >> 16;
  x *= 0x7feb352du;
  x ^= x >> 15;
  x *= 0x846ca68bu;
  return x ^ (x >> 16);
}

/* Frame [i] of image [o] of lane [l], or of side 1 or 2 of what was heard:
 * tones that fit the loop, and noise that does not. */
static float own_audio(int32_t o, int32_t l, int32_t side, int32_t i,
                       int32_t frames) {
  const int32_t k = 1 + o + 5 * l + 11 * side;
  const double x = 2.0 * M_PI * i / frames;
  const uint32_t h = own_hash((uint32_t)i * 64u + (uint32_t)k);
  return (float)(0.2 * sin(x * (7 + k)) + 0.1 * sin(x * (frames / 6 + k))) +
         0.05f * ((float)(h & 0xffff) / 32768.0f - 1.0f);
}

/* Track [ch] of both, from the same recorded images; with [finish], their
 * history too. */
static void own_load_images(own_pair* p, int32_t ch, const own_take* k,
                            int finish) {
  static float pcm[LE_MAX_LANES][OWN_CAP];
  static float heard[LE_MAX_LANES][2 * OWN_CAP];
  static float out[2 * OWN_CAP];
  CHECK(k->frames <= OWN_CAP && k->len <= OWN_CAP);
  const int32_t images = k->undo + 1 + k->redo;
  int32_t kinds[LE_POOL_SLOTS], zeros[LE_POOL_SLOTS], lens[LE_POOL_SLOTS];
  for (int32_t o = 0; o < images; ++o) {
    le_own_source s;
    memset(&s, 0, sizeof(s));
    s.lanes = k->lanes;
    s.frames = k->frames;
    s.rate = k->rate;
    s.len = k->len;
    for (int32_t l = 0; l < k->lanes; ++l) {
      if ((k->silent >> l) & 1u) continue;
      for (int32_t i = 0; i < k->frames; ++i) {
        pcm[l][i] = own_audio(o, l, 0, i, k->frames);
        heard[l][2 * i] = own_audio(o, l, 1, i, k->frames);
        heard[l][2 * i + 1] = own_audio(o, l, 2, i, k->frames);
      }
      s.pcm[l] = pcm[l];
      if ((k->heard >> l) & 1u) s.heard[l] = heard[l];
    }
    CHECK(le_engine_import_own(p->own, ch, o, &s) == LE_OK);
    for (int32_t l = 0; l < k->lanes; ++l) {
      CHECK(le_slot_read(p->own, ch, l, o, LE_SLOT_CLEAN, 0, k->len, out, 1));
      CHECK(le_engine_import_layer(p->twin, ch, l, o, out, k->len) == LE_OK);
      if (s.heard[l] == NULL) continue;
      CHECK(le_slot_read(p->own, ch, l, o, LE_SLOT_HEARD_L, 0, k->len, out,
                         2));
      CHECK(le_slot_read(p->own, ch, l, o, LE_SLOT_HEARD_R, 0, k->len,
                         out + 1, 2));
      CHECK(le_engine_import_layer_heard(p->twin, ch, l, o, out, k->len) ==
            LE_OK);
    }
    kinds[o] = LE_HIST_LAYER;
    zeros[o] = 0;
    lens[o] = k->len;
  }
  if (!finish) return;
  CHECK(le_engine_finalize_history(p->own, ch, kinds, zeros, zeros, images - 1,
                                   k->undo, lens, images) == LE_OK);
  CHECK(le_engine_finalize_history(p->twin, ch, kinds, zeros, zeros,
                                   images - 1, k->undo, lens, images) ==
        LE_OK);
}
static void own_load(own_pair* p, int32_t ch, const own_take* k) {
  own_load_images(p, ch, k, 1);
}

static void own_commit(own_pair* p, int32_t base) {
  CHECK(le_engine_commit_session(p->own, base, 0) == LE_OK);
  CHECK(le_engine_commit_session(p->twin, base, 0) == LE_OK);
  drain(p->own);
  drain(p->twin);
}

/* What holds only while a loop is played through the filter. */
#define OWN_FILTERED(cond) CHECK(le_test_own_copies != 0 || (cond))

/* With copies (le_test_own_copies) the loops of the first engine play from them
 * as the rounds go on, and now and then give them up, which nothing else is to
 * show. How often each happened: */
static long own_copied, own_given;

/* A test is over in less time than a busy computer can leave the threads
 * waiting that fault a copy's buffers in and convert it. So until one is made,
 * the first is done here, and the second is given time. */
static void own_copies_go(own_pair* p) {
  if (le_test_own_copies == 0) return;
  if (own_copied == 0) {
    mem_fill(p->own);
    if (le_test_own_copies == 2) test_sleep_ms(1);
  }
  for (int32_t ch = 0; ch < p->own->track_count; ++ch) {
    struct le_own_slot* own = le_own_at(
        p->own, ch, load_i32(&p->own->tracks[ch].lanes[0].a_live));
    own_copied += own != NULL && own->map != NULL && le_own_needs(own) == NULL &&
                  le_own_untouched(own);
  }
  if (own_hash(p->seed ^ 0x5eed) % 97 == 0) {
    own_given += le_own_copy_give(p->own, INT64_MAX) > 0;
  }
}

/* Both over [frames] frames of the same input at [level]. With [check], what
 * they play has to be the same; returns the loudest sample of the twin. */
static float own_run_at(own_pair* p, int32_t frames, float level, int check,
                        int line) {
  float in[256], a[512], b[512];
  float worst = 0.0f, peak = 0.0f;
  int32_t where = -1;
  for (int32_t at = 0; at < frames; at += p->block) {
    const int32_t n = frames - at < p->block ? frames - at : p->block;
    for (int32_t i = 0; i < n; ++i) {
      in[i] = level * ((float)(own_hash(p->seed++) & 0xffff) / 32768.0f - 1.0f);
    }
    le_engine_process(p->own, a, in, (uint32_t)n);
    le_engine_process(p->twin, b, in, (uint32_t)n);
    own_copies_go(p);
    le_snapshot s;
    le_engine_get_snapshot(p->own, &s);
    le_engine_get_snapshot(p->twin, &s);
    for (int32_t i = 0; i < 2 * n; ++i) {
      const float d = fabsf(a[i] - b[i]);
      if (!(d <= worst)) {
        worst = d;
        where = at + i / 2;
      }
      peak = fmaxf(peak, fabsf(b[i]));
    }
  }
  if (check && !(worst <= OWN_TOLERANCE)) {
    printf("  FAIL: played %g apart, frame %d of %d (line %d)\n", worst, where,
           frames, line);
    g_failures++;
  }
  return peak;
}
#define own_run(p, frames) own_run_at(p, frames, 0.0f, 1, __LINE__)
#define own_run_in(p, frames) (void)own_run_at(p, frames, 0.2f, 1, __LINE__)
#define own_run_loud(p, frames) CHECK(own_run(p, frames) > 0.05f)

/* Lets both get to where they are going without comparing the way. */
static void own_settle(own_pair* p, int32_t frames) {
  (void)own_run_at(p, frames, 0.0f, 0, 0);
}

/* What of the images [e] holds is not as it is counted or kept, or NULL. */
static const char* own_wrong(le_engine* e) {
  int32_t images = 0, heard_lanes = 0;
  for (int32_t ch = 0; ch < e->track_count; ++ch) {
    const le_track* t = &e->tracks[ch];
    int32_t heard[LE_MAX_LANES] = {0};
    int32_t held = 0;
    for (int32_t s = 0; s < LE_POOL_SLOTS; ++s) {
      const struct le_own_slot* own = le_own_at(e, ch, s);
      int32_t buffers = 0, made = 0;
      for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
        heard[l] += le_slot_heard(e, ch, l, s);
        buffers += t->lanes[l].pool[s] != NULL;
      }
      if (own == NULL) continue;
      if ((own->map == NULL) != (buffers == 0)) return "a slot's buffers";
      if (own->map == NULL && !own->listed) return "an image nobody counts";
      held += own->listed;
      for (int32_t c = 0; own->map != NULL && c < own->chunks; ++c) {
        for (uint32_t m = own->map[c]; m != 0u; m &= m - 1u) ++made;
      }
      if (made != load_i32(&((struct le_own_slot*)own)->a_made)) {
        return "the pieces made";
      }
    }
    if (e->own_count[ch] != held) return "a track's images";
    images += held;
    /* A pass over an image has somewhere to mark what it finds, or it would
     * make whole chunks at once (le_own_before_copy). */
    const int32_t live = load_i32(&e->tracks[ch].lanes[0].a_live);
    const int32_t layers[2] = {t->dub_slot, t->dub_spare};
    for (int k = 0; k < 2; ++k) {
      if (le_own_needs(le_own_at(e, ch, live)) != NULL && layers[k] >= 0 &&
          le_own_at(e, ch, layers[k]) == NULL) {
        return "a layer without room for marks";
      }
    }
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
      if (load_i32(&e->heard[ch][l].a_slots) != heard[l]) return "heard slots";
      heard_lanes += heard[l] > 0;
    }
  }
  if (load_i32(&e->a_own_images) != images) return "the engine's images";
  if (load_i32(&e->a_heard_lanes) != heard_lanes) return "heard lanes";
  return NULL;
}

/* The two report the same tracks. */
static void own_same_state_at(own_pair* p, int line) {
  const char* wrong = own_wrong(p->own);
  if (wrong != NULL) {
    printf("  FAIL: %s (line %d)\n", wrong, line);
    g_failures++;
  }
  le_snapshot a, b;
  le_engine_get_snapshot(p->own, &a);
  le_engine_get_snapshot(p->twin, &b);
  int same = a.master_length_frames == b.master_length_frames &&
             a.master_position_frames == b.master_position_frames;
  for (int32_t ch = 0; ch < p->own->track_count; ++ch) {
    const le_track_snapshot* s = &a.tracks[ch];
    const le_track_snapshot* t = &b.tracks[ch];
    same = same && s->state == t->state &&
           s->length_frames == t->length_frames &&
           s->multiple == t->multiple && s->undo_depth == t->undo_depth &&
           s->redo_depth == t->redo_depth && s->peel_depth == t->peel_depth &&
           s->clear_restore == t->clear_restore &&
           s->position_frames == t->position_frames &&
           s->lane_count == t->lane_count &&
           s->layer_in_flight == t->layer_in_flight &&
           s->reversed == t->reversed &&
           s->head_rate_milli == t->head_rate_milli &&
           fabsf(s->peak - t->peak) <= OWN_TOLERANCE;
    for (int32_t l = 0; l < s->lane_count && l < t->lane_count; ++l) {
      le_lane_snapshot x, y;
      le_engine_get_lane(p->own, ch, l, &x);
      le_engine_get_lane(p->twin, ch, l, &y);
      same = same && x.source == y.source &&
             (x.heard == y.heard || s->state == LE_TRACK_EMPTY) &&
             fabsf(x.rms - y.rms) <= OWN_TOLERANCE;
    }
  }
  if (!same) {
    printf("  FAIL: the two report different tracks (line %d)\n", line);
    g_failures++;
  }
}
#define own_same_state(p) own_same_state_at(p, __LINE__)

/* Every image of track [ch] exports as the same samples from both; returns
 * how many there were. */
static int own_same_images_at(own_pair* p, int32_t ch, int line) {
  static float a[2 * OWN_CAP], b[2 * OWN_CAP];
  le_track_snapshot t;
  le_engine_get_track(p->twin, ch, &t);
  int bad = 0, seen = 0;
  for (int32_t l = 0; l < t.lane_count; ++l) {
    for (int32_t o = 0; o < LE_POOL_SLOTS; ++o) {
      const int32_t n = le_engine_export_layer(p->twin, ch, l, o, NULL, 0);
      bad += le_engine_export_layer(p->own, ch, l, o, NULL, 0) != n;
      if (n <= 0) break;
      ++seen;
      CHECK(n <= OWN_CAP);
      bad += le_engine_export_layer(p->twin, ch, l, o, b, n) != n;
      bad += le_engine_export_layer(p->own, ch, l, o, a, n) != n;
      for (int32_t i = 0; i < n; ++i) bad += a[i] != b[i];
      const int32_t h =
          le_engine_export_layer_heard(p->twin, ch, l, o, b, n);
      bad += le_engine_export_layer_heard(p->own, ch, l, o, a, n) != h;
      for (int32_t i = 0; i < 2 * h; ++i) bad += a[i] != b[i];
    }
    if (t.length_frames > 0) {
      const int32_t n = t.length_frames;
      if (l == 0) {
        bad += le_engine_export_track(p->twin, ch, b, n) != n;
        bad += le_engine_export_track(p->own, ch, a, n) != n;
        for (int32_t i = 0; i < n; ++i) bad += a[i] != b[i];
      }
      bad += le_engine_export_track_lane(p->twin, ch, l, b, n) != n;
      bad += le_engine_export_track_lane(p->own, ch, l, a, n) != n;
      for (int32_t i = 0; i < n; ++i) bad += a[i] != b[i];
      const int32_t h = le_engine_export_track_lane_heard(p->twin, ch, l, b, n);
      bad += le_engine_export_track_lane_heard(p->own, ch, l, a, n) != h;
      for (int32_t i = 0; i < 2 * h; ++i) bad += a[i] != b[i];
    }
  }
  if (bad) {
    printf("  FAIL: %d differences in %d images (line %d)\n", bad, seen, line);
    g_failures++;
  }
  return seen;
}
#define own_same_images(p, ch) CHECK(own_same_images_at(p, ch, __LINE__) > 0)

/* One call on both, which must answer the same. */
#define OWN_BOTH(p, call)            \
  do {                               \
    le_engine* e = (p)->own;         \
    const int32_t own_rc_ = (call);  \
    e = (p)->twin;                   \
    const int32_t twin_rc_ = (call); \
    CHECK(own_rc_ == twin_rc_);      \
  } while (0)
#define OWN_OK(p, call)                                       \
  do {                                                        \
    le_engine* e = (p)->own;                                  \
    CHECK((call) == LE_OK);                                   \
    e = (p)->twin;                                            \
    CHECK((call) == LE_OK);                                   \
  } while (0)

/* A Record press: le_engine_record, or with a [revision] the app's own, whose
 * take has a heard image on the lanes in its low bits. */
static int32_t own_record(le_engine* e, int32_t ch, uint32_t revision) {
  if (revision == 0) return le_engine_record(e, ch);
  const le_record_image image = heard_image(revision, revision & 3u);
  return le_engine_record_with_image(e, ch, &image);
}

/* A loop of about [ms] milliseconds at rate pair [k], prime to nothing. */
static own_take own_take_ms(int k, int32_t ms, int32_t lanes,
                            uint32_t heard) {
  own_take t;
  memset(&t, 0, sizeof(t));
  t.rate = own_rates[k][0];
  t.frames = (int32_t)((int64_t)t.rate * ms / 1000) + 7;
  t.len = (int32_t)((double)t.frames * own_rates[k][1] / t.rate + 0.5);
  t.len += t.len & 1; /* it can be halved */
  t.lanes = lanes;
  t.heard = heard;
  return t;
}
static own_take own_take_of(int k, int32_t lanes, uint32_t heard) {
  return own_take_ms(k, 100, lanes, heard);
}

/* ---- playing, moving, editing ---- */

/* Everything a player does to a loop but overdub it. With [jobs] it has
 * effects, which run as jobs (#1729), as on the console. */
static void own_play_and_edit(int k, uint32_t heard, int jobs) {
  uint64_t id;
  const int force = le_test_trk_jobs_force;
  if (jobs) le_test_trk_jobs_force = 1;
  own_pair p = own_pair_make(own_rates[k][1], LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(k, 3, heard);
  t.undo = 2;
  t.redo = 1;
  t.silent = 4;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  own_same_images(&p, 0);
  const int32_t len = t.len;
  if (jobs) {
    OWN_OK(&p, le_engine_set_fx_cache_cap(e, 0)); /* no prints */
    OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 1, 1));
    OWN_OK(&p, le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DELAY));
    OWN_OK(&p, le_engine_set_track_fx_count(e, 0, 1, 1));
    OWN_OK(&p, le_engine_set_track_fx(e, 0, 0, LE_FX_DRIVE));
  }
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, 2 * len + 100);
  CHECK((p.own->fx_par.jobs > 0) == jobs);
  own_same_state(&p);

  /* A Stop fades out from the image, and Play comes back in. */
  OWN_OK(&p, le_engine_stop_track(e, 0));
  own_run_loud(&p, len);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, len / 3);

  /* Backwards, at every speed, and a Stop there. */
  for (int back = 0; back < 2; ++back) {
    static const int32_t speeds[][2] = {{1, 2}, {2, 1}, {4, 1}, {8, 1}, {1, 1}};
    for (int s = 0; s < 5; ++s) {
      OWN_OK(&p, le_engine_set_speed(e, speeds[s][0], speeds[s][1], &id));
      own_run_loud(&p, len / 2 + 13 * s);
      own_same_state(&p);
      if (s != 1) continue;
      OWN_OK(&p, le_engine_stop_track(e, 0));
      own_run_loud(&p, len / 2);
      OWN_OK(&p, le_engine_play(e, 0));
    }
    OWN_OK(&p, le_engine_toggle_reverse(e, 0, &id));
    own_run_loud(&p, len / 5);
  }

  /* The mixer's settings, with a lane's source changed both ways. */
  OWN_OK(&p, le_engine_set_lane_volume(e, 0, 1, 0.4f));
  OWN_OK(&p, le_engine_set_lane_pan(e, 0, 0, -0.7f));
  own_run_loud(&p, 700);
  OWN_OK(&p, le_engine_set_lane_source(e, 0, 0, LE_LANE_SOURCE_CLEAN));
  own_run_loud(&p, 900);
  OWN_OK(&p, le_engine_set_lane_mute(e, 0, 1, 1));
  own_run_loud(&p, 900);
  OWN_OK(&p, le_engine_set_lane_source(e, 0, 0, LE_LANE_SOURCE_HEARD));
  OWN_OK(&p, le_engine_set_lane_mute(e, 0, 1, 0));
  own_run_loud(&p, 900);

  /* The history: every image has a turn. */
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len);
  own_same_state(&p);
  OWN_OK(&p, le_engine_redo(e, 0));
  own_run_loud(&p, len / 2);
  OWN_OK(&p, le_engine_redo(e, 0));
  OWN_OK(&p, le_engine_redo(e, 0));
  own_run_loud(&p, len / 2);
  own_same_images(&p, 0);
  OWN_OK(&p, le_engine_peel(e, 0));
  own_run_loud(&p, len / 2);
  own_same_state(&p);
  own_same_images(&p, 0);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len / 2);

  /* A Clear taken back, applied again and taken back. */
  OWN_OK(&p, le_engine_clear_undoable(e, 0));
  own_run(&p, len);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len);
  own_same_state(&p);
  OWN_OK(&p, le_engine_redo(e, 0));
  own_run(&p, len);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len);
  own_same_images(&p, 0);

  /* Each length edit writes its result at the device's rate, beside the
   * image it came from. */
  for (int32_t edit = LE_LENGTH_DOUBLE; edit <= LE_LENGTH_LAST_HALF; ++edit) {
    OWN_OK(&p, le_engine_edit_length(e, 0, edit, &id));
    own_run_loud(&p, 2 * len + 50);
    const int32_t live = load_i32(&p.own->tracks[0].lanes[0].a_live);
    CHECK(le_own_at(p.own, 0, live) == NULL);
    CHECK(p.own->tracks[0].lanes[0].pool[live] != NULL);
    own_same_state(&p);
    own_same_images(&p, 0);
    OWN_OK(&p, le_engine_undo(e, 0));
    own_run_loud(&p, len);
  }
  CHECK(p.own->own_count[0] > 0);
  own_same_images(&p, 0);
  own_pair_free(&p);
  le_test_trk_jobs_force = force;
}

static void test_own_rate_plays_and_edits(void) {
  printf("test_own_rate_plays_and_edits\n");
  for (int k = 0; k < OWN_RATES; k += 2) own_play_and_edit(k, 0, 0);
}

static void test_own_rate_plays_and_edits_heard(void) {
  printf("test_own_rate_plays_and_edits_heard\n");
  for (int k = 1; k < OWN_RATES; k += 2) own_play_and_edit(k, 1 + k % 3, 0);
}

static void test_own_rate_plays_and_edits_as_jobs(void) {
  printf("test_own_rate_plays_and_edits_as_jobs\n");
  own_play_and_edit(3, 0, 1);
  own_play_and_edit(0, 3, 1);
}

/* A take over a track's images takes the place of the one it played, and an
 * overdub on it is as ever: by the engine's plain press and by the app's, with
 * and without an overdub that follows the take by itself. */
static void own_capture(uint32_t press, int rec_dub) {
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_MULTI);
  own_take t = own_take_of(0, 2, 1);
  t.undo = 1;
  own_load(&p, 0, &t);
  own_commit(&p, t.len);
  OWN_OK(&p, le_engine_set_rec_dub(e, rec_dub));
  const int32_t len = t.len;
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, len);

  /* Another track records over it as ever. */
  OWN_OK(&p, own_record(e, 1, press));
  CHECK(own_run_at(&p, 2 * len, 0.2f, 1, __LINE__) > 0.05f);
  OWN_OK(&p, own_record(e, 1, press));
  own_run_loud(&p, len);
  OWN_OK(&p, le_engine_clear(e, 1));
  own_run_loud(&p, len);

  /* Undone to nothing, then recorded again: the take is the new one, at the
   * device's rate, and every lane's buffer starts from silence. */
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run(&p, len);
  own_same_state(&p);
  OWN_OK(&p, own_record(e, 0, press));
  (void)own_run_at(&p, 1500, 0.3f, 1, __LINE__);
  OWN_OK(&p, own_record(e, 0, press));
  (void)own_run_at(&p, 5000, 0.1f, 1, __LINE__);
  own_same_state(&p);
  if (rec_dub) { /* it overdubs by now: out of it */
    OWN_OK(&p, own_record(e, 0, press));
    own_run_loud(&p, 4000);
  }
  own_same_images(&p, 0);
  CHECK(le_own_at(p.own, 0, load_i32(&p.own->tracks[0].lanes[0].a_live)) ==
        NULL);
  OWN_OK(&p, own_record(e, 0, press)); /* an overdub, over two passes */
  (void)own_run_at(&p, 3100, 0.1f, 1, __LINE__);
  OWN_OK(&p, own_record(e, 0, press));
  own_run_loud(&p, 4000);
  own_same_state(&p);
  own_same_images(&p, 0);
  own_pair_free(&p);
}

static void test_own_rate_capture(void) {
  printf("test_own_rate_capture\n");
  for (int rec_dub = 0; rec_dub < 2; ++rec_dub) {
    own_capture(0, rec_dub);
    own_capture(5, rec_dub);
  }
}

/* An overdub on a loop whose Undo and Redo hold images at their own rate:
 * the layers it needs take the slots of the ones a Redo could have brought
 * back. */
static void test_own_rate_overdub_takes_a_slot(void) {
  printf("test_own_rate_overdub_takes_a_slot\n");
  uint64_t id;
  for (uint32_t press = 0; press < 6; press += 5) {
    own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
    own_take t = own_take_of(2, 2, 2);
    t.undo = 1;
    t.redo = 3;
    own_load(&p, 0, &t);
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_play(e, 0));
    OWN_OK(&p, le_engine_edit_length(e, 0, LE_LENGTH_LAST_HALF, &id));
    own_run_loud(&p, 2 * t.len);
    /* The edit let the Redo go; its images wait in their slots. */
    CHECK(p.own->own_count[0] == 5);
    OWN_OK(&p, own_record(e, 0, press));
    (void)own_run_at(&p, 2 * t.len, 0.1f, 1, __LINE__);
    OWN_OK(&p, own_record(e, 0, press));
    own_run_loud(&p, 2 * t.len);
    CHECK(p.own->own_count[0] < 5 && p.own->own_count[0] >= 2);
    own_same_state(&p);
    own_same_images(&p, 0);
    for (int k = 0; k < 4; ++k) {
      OWN_OK(&p, le_engine_undo(e, 0));
      own_run_loud(&p, t.len);
      own_same_state(&p);
      own_same_images(&p, 0);
    }
    own_pair_free(&p);
  }
}

/* What the buffers of an image of track 0 hold: layer [n] under the live one,
 * the oldest first, or that for -1. OWN_NOTHING for an image alone, OWN_ALL for
 * a slot like any other. */
enum { OWN_NOTHING = -1, OWN_ALL = INT32_MAX };
static int32_t own_made(const own_pair* p, int32_t n) {
  le_track* t = &p->own->tracks[0];
  CHECK(n < t->undo_count);
  const struct le_own_slot* own =
      le_own_at(p->own, 0, n < 0 ? load_i32(&t->lanes[0].a_live)
                                 : t->undo_stack[n].slot);
  if (own == NULL) return OWN_ALL;
  return own->map == NULL ? OWN_NOTHING
                          : load_i32(&((struct le_own_slot*)own)->a_made);
}

/* Plays on to frame [at] of track 0's loop. */
static void own_run_to(own_pair* p, int32_t at, int line) {
  le_track_snapshot t;
  le_engine_get_track(p->own, 0, &t);
  const int32_t to_go = at - t.position_frames;
  (void)own_run_at(p, to_go < 0 ? to_go + t.length_frames : to_go, 0.0f, 1,
                   line);
}

/* A pass of [frames] over track 0, until its layer is filed. */
static void own_dub(own_pair* p, uint32_t press, int32_t frames, int32_t len,
                    int line) {
  OWN_OK(p, own_record(e, 0, press));
  (void)own_run_at(p, frames, 0.2f, 1, line);
  OWN_OK(p, own_record(e, 0, press));
  CHECK(own_run_at(p, 2 * len, 0.0f, 1, line) > 0.05f);
  own_same_state_at(p, line);
  CHECK(own_same_images_at(p, 0, line) > 0);
}

/* Overdubs on a loop at its own rate, short ones and whole laps, each taken
 * back and put on again. Its buffers come to hold what was played over, and the
 * layers hold no more than the pass before them had. */
static void own_overdub(int k, uint32_t heard, uint32_t press, int jobs) {
  const int force = le_test_trk_jobs_force;
  if (jobs) le_test_trk_jobs_force = 1;
  own_pair p = own_pair_make(own_rates[k][1], LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(k, 3, heard);
  t.undo = 1;
  t.silent = 4;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  if (jobs) {
    OWN_OK(&p, le_engine_set_fx_cache_cap(e, 0)); /* no prints */
    OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 1, 1));
    OWN_OK(&p, le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DELAY));
  }
  if (heard) { /* what is played is heard through a drive */
    OWN_OK(&p, le_engine_set_monitor_input(e, 0, 1));
    OWN_OK(&p, le_engine_set_monitor_input_output(e, 0, 0x3));
    OWN_OK(&p, le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_DRIVE));
    OWN_OK(&p, le_engine_set_monitor_input_fx_count(e, 0, 1));
  }
  const int32_t len = t.len, all = le_own_pieces(len);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, len / 3);
  OWN_FILTERED(own_made(&p, -1) == 0 && own_made(&p, 0) == OWN_NOTHING);

  /* A short one. Its layer is the loop as it was: the image alone. */
  own_dub(&p, press, len / 8, len, __LINE__);
  const int32_t first = own_made(&p, -1);
  OWN_FILTERED(first >= all / 8 && first < all / 2);
  CHECK(own_made(&p, 1) == OWN_NOTHING);
  /* Another, over the loop's end: its layer has what the first one wrote. */
  own_run_to(&p, len - 100, __LINE__);
  own_dub(&p, press, len / 8, len, __LINE__);
  const int32_t second = own_made(&p, -1);
  OWN_FILTERED(second > first && second < all);
  OWN_FILTERED(own_made(&p, 2) == first);
  /* Two laps: a layer each, and the loop needs its image no more. */
  own_dub(&p, press, 2 * len - len / 8, len, __LINE__);
  CHECK(own_made(&p, -1) == OWN_ALL);
  OWN_FILTERED(own_made(&p, 3) == second && own_made(&p, 4) == OWN_ALL);
  OWN_FILTERED(p.own->own_count[0] == 4);

  /* All of it back, one by one, and on again. */
  static const int32_t steps[] = {-1, -1, -1, -1, -1, 1, 1, 1, 1, 1};
  for (int s = 0; s < 10; ++s) {
    if (steps[s] < 0) OWN_OK(&p, le_engine_undo(e, 0));
    if (steps[s] > 0) OWN_OK(&p, le_engine_redo(e, 0));
    own_run_loud(&p, len + 13 * s);
    own_same_state(&p);
    own_same_images(&p, 0);
  }
  CHECK(own_made(&p, -1) == OWN_ALL);
  /* One over a layer that was taken back to, and what that leaves for Redo is
   * let go of. */
  OWN_OK(&p, le_engine_undo(e, 0));
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len / 2);
  OWN_FILTERED(own_made(&p, -1) == second);
  own_dub(&p, press, len / 9, len, __LINE__);
  OWN_FILTERED(own_made(&p, -1) > second && own_made(&p, 3) == second);
  OWN_OK(&p, le_engine_peel(e, 0));
  own_run_loud(&p, len);
  own_same_state(&p);
  own_same_images(&p, 0);

  /* A Clear in the middle of a pass, taken back: the loop is stopped. */
  OWN_OK(&p, own_record(e, 0, press));
  own_run_in(&p, len / 5);
  OWN_OK(&p, le_engine_clear_undoable(e, 0));
  own_run(&p, len);
  own_same_state(&p);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run(&p, len);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, len);
  own_same_state(&p);
  own_same_images(&p, 0);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, len);
  own_same_images(&p, 0);
  own_pair_free(&p);
  le_test_trk_jobs_force = force;
}

static void test_own_rate_overdubs(void) {
  printf("test_own_rate_overdubs\n");
  for (int k = 0; k < OWN_RATES; k += 2) own_overdub(k, 0, k & 2 ? 5 : 0, 0);
}
static void test_own_rate_overdubs_heard(void) {
  printf("test_own_rate_overdubs_heard\n");
  for (int k = 1; k < OWN_RATES; k += 2) {
    own_overdub(k, 1 + k % 3, k & 2 ? 5 : 0, 0);
  }
}
static void test_own_rate_overdubs_as_jobs(void) {
  printf("test_own_rate_overdubs_as_jobs\n");
  own_overdub(0, 0, 0, 1);
  own_overdub(5, 1, 5, 1);
}

/* A loop of two seconds, whose second layer is posted while the first is
 * played: by the end of a pass that reaches it, all of it is there. */
static void test_own_rate_overdub_long_loop(void) {
  printf("test_own_rate_overdub_long_loop\n");
  for (uint32_t press = 0; press < 6; press += 5) {
    own_pair p = own_pair_make(8000, LE_LOOPER_MODE_FREE);
    own_take t = {.rate = 11025, .frames = 22057, .len = 16006, .lanes = 2};
    t.heard = press ? 1 : 0;
    own_load(&p, 0, &t);
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_play(e, 0));
    own_run_loud(&p, 5000);
    own_dub(&p, press, 1000, t.len, __LINE__);
    const int32_t first = own_made(&p, -1);
    own_dub(&p, press, 2 * t.len - 2000, t.len, __LINE__);
    CHECK(own_made(&p, -1) == OWN_ALL && own_made(&p, 0) == OWN_NOTHING);
    OWN_FILTERED(own_made(&p, 1) == first && own_made(&p, 2) == OWN_ALL);
    for (int u = 0; u < 3; ++u) {
      OWN_OK(&p, le_engine_undo(e, 0));
      own_run_loud(&p, t.len);
      own_same_state(&p);
      own_same_images(&p, 0);
    }
    OWN_FILTERED(own_made(&p, -1) == 0);
    own_pair_free(&p);
  }
}

/* A pass over the whole loop leaves the live slot with all of its audio and the
 * layer with none. The engine counts that layer's image before the live slot
 * lets go of its own, for as long as the layer waits to be filed. */
static void test_own_rate_layer_counts_first(void) {
  printf("test_own_rate_layer_counts_first\n");
  static float in[64], out[128];
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  const own_take t = own_take_of(0, 1, 0);
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, 700);
  le_engine* e = p.own;
  CHECK(le_engine_record(e, 0) == LE_OK);
  /* No poll in here: the layer's report stays in the ring. */
  for (int32_t at = 0; at < t.len + 64; at += 64) {
    le_engine_process(e, out, in, 64);
  }
  CHECK(own_made(&p, -1) == le_own_pieces(t.len));
  CHECK(e->tracks[0].undo_count == 0);
  le_own_settle(e, 0);
  CHECK(load_i32(&e->a_own_images) == 1);
  CHECK(own_made(&p, -1) == le_own_pieces(t.len));
  le_engine_drain_events(e);
  CHECK(e->tracks[0].undo_count == 1 && own_made(&p, 0) == OWN_NOTHING);
  CHECK(own_made(&p, -1) == OWN_ALL && load_i32(&e->a_own_images) == 1);
  own_pair_free(&p);
}

/* A layer without room for the marks of what is missing in it gets all of the
 * loop, made as it is copied. */
static void test_own_rate_overdub_without_marks(void) {
  printf("test_own_rate_overdub_without_marks\n");
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  const own_take t = own_take_of(0, 2, 1);
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, 700);
  OWN_OK(&p, le_engine_record(e, 0));
  const le_track* tr = &p.own->tracks[0];
  CHECK(tr->outstanding_count == 2);
  for (int k = 0; k < 2; ++k) {
    CHECK(le_own_at(p.own, 0, tr->outstanding_slots[k]) != NULL);
    le_own_drop(p.own, 0, tr->outstanding_slots[k]);
  }
  own_run_in(&p, 900);
  OWN_OK(&p, le_engine_record(e, 0));
  own_run_loud(&p, 2 * t.len);
  CHECK(own_made(&p, 0) == OWN_ALL && own_made(&p, -1) == OWN_ALL);
  own_same_images(&p, 0);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, t.len);
  own_same_state(&p);
  own_same_images(&p, 0);
  own_pair_free(&p);
}

/* What the input's reverb rings on with after a pass is added to its heard
 * image, piece by piece as it falls due, over the loop's end and over what the
 * pass did not reach. An attach on another lane meanwhile copies the take as far
 * as it is made, and the callback what is made after that: [attach] frames of it
 * before it installs the planes. */
static void own_overdub_tail(int32_t ms, int32_t attach) {
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  own_take t = own_take_ms(0, ms, 2, 1);
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  le_engine* both[2] = {p.own, p.twin};
  for (int k = 0; k < 2; ++k) {
    CHECK(le_engine_set_monitor_input(both[k], 0, 1) == LE_OK);
    CHECK(le_engine_set_monitor_input_output(both[k], 0, 0x3) == LE_OK);
    heard_monitor_reverb(both[k]);
  }
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len / 2);
  OWN_OK(&p, own_record(e, 0, 5));
  own_run_in(&p, 1000);
  OWN_OK(&p, own_record(e, 0, 5));
  own_run_loud(&p, 500);
  OWN_OK(&p, le_engine_set_monitor_input_mute(e, 0, 1));
  /* The two render it on threads of their own. */
  int before = 0;
  for (int k = 0; k < 2; ++k) {
    for (int wait = 0; wait < 60000 && both[k]->heard_tail[0] == NULL; ++wait) {
      heard_silence(both[k], 64, 64, NULL);
      le_engine_drain_events(both[k]);
      test_sleep_ms(1);
    }
    CHECK(both[k]->heard_tail[0] != NULL);
  }
  before = own_made(&p, -1);
  if (attach) {
    OWN_OK(&p, le_engine_heard_attach(e, 0, 1));
    /* The callback's block that does not see it yet, and a poll. */
    const int32_t live = load_i32(&p.own->tracks[0].lanes[0].a_live);
    OWN_FILTERED(le_own_fill(p.own, 0, live, 2, 0, attach) > 10);
    le_engine_drain_events(p.own);
    before = own_made(&p, -1);
    OWN_FILTERED(before == le_own_pieces(t.len) || attach < t.len);
  }
  for (int k = 0; k < 2; ++k) CHECK(tail_settle(both[k], 0, 96000) < 96000);
  /* Each ran until its own thread was done, so one may be behind. */
  for (int k = 0; k < 2; ++k) {
    while ((int32_t)(both[1 - k]->fx_clock_base - both[k]->fx_clock_base) > 0) {
      heard_silence(both[k], 64, 64, NULL);
    }
  }
  OWN_FILTERED(own_made(&p, -1) > before);
  own_same_images(&p, 0);
  own_same_state(&p);
  /* Undone, it goes with its pass. */
  OWN_OK(&p, le_engine_undo(e, 0));
  own_settle(&p, t.len);
  own_same_images(&p, 0);
  OWN_FILTERED(own_made(&p, -1) == 0);
  OWN_OK(&p, le_engine_redo(e, 0));
  own_settle(&p, t.len);
  own_same_images(&p, 0);
  own_pair_free(&p);
}

static void test_own_rate_overdub_effects_tail(void) {
  printf("test_own_rate_overdub_effects_tail\n");
  own_overdub_tail(600, 0);
  own_overdub_tail(600, 500);
  own_overdub_tail(600, 48000); /* all that is left */
  own_overdub_tail(50, 0); /* the tail is longer than the loop */
}

#if LE_RT_FAULT_TESTS
/* [frames] of overdubbing sound on the audio thread, with the app's poll and the
 * background prefaulter let in once a second, as the clock lets them in on a
 * device. */
static void own_rt_run(rt_audio_thread* a, int forks, int32_t frames) {
  const int32_t second = a->e->sample_rate;
  for (int32_t at = 0; at < frames; at += second) {
    le_snapshot s;
    le_engine_get_snapshot(a->e, &s);
    le_prefault_tick(a->e);
    rt_step(a, forks, (frames - at < second ? frames - at : second) / RT_BLOCK,
            0.2f);
  }
}

/* The faults the audio thread takes while such a loop is overdubbed, with
 * [forks] after a fork before every step. Each Undo below makes an image live
 * whose buffers nothing has touched. */
static long own_overdub_faults(int forks) {
  own_pair p = own_pair_make(8000, LE_LOOPER_MODE_MULTI);
  own_take t = {.rate = 11025, .frames = 27562, .len = 20000, .lanes = 2};
  t.undo = 6;
  t.heard = 2;
  own_load(&p, 0, &t);
  own_commit(&p, t.len);
  OWN_OK(&p, le_engine_set_rec_dub(e, 0));
  OWN_OK(&p, le_engine_set_monitor_input(e, 0, 1));
  OWN_OK(&p, le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_DELAY));
  OWN_OK(&p, le_engine_set_monitor_input_fx_count(e, 0, 1));
  OWN_OK(&p, le_engine_play(e, 0));
  le_engine* e = p.own;
  le_track* tr = &e->tracks[0];
  rt_audio_thread a;
  CHECK(rt_audio_start(&a, e));
  own_rt_run(&a, forks, 5000);
  for (int32_t layers = t.undo; layers > 0; --layers) {
    CHECK(tr->undo_count == layers && own_made(&p, -1) == 0);
    if (layers == 4) { /* pressed while it is stopped */
      CHECK(le_engine_stop_track(e, 0) == LE_OK);
      own_rt_run(&a, forks, 3000);
    }
    const int waits = layers == 3;
    if (waits) CHECK(timing_gate(e, 1) == LE_OK);
    CHECK(own_record(e, 0, layers & 1 ? 5 : 0) == LE_OK);
    if (waits) { /* an Undo before the loop's start puts it over another image */
      CHECK(le_engine_undo(e, 0) == LE_OK);
      --layers;
    }
    own_rt_run(&a, forks, waits ? 2 * t.len : t.len + 3000);
    CHECK(own_record(e, 0, layers & 1 ? 5 : 0) == LE_OK);
    own_rt_run(&a, forks, waits ? t.len + 6000 : 6000);
    if (waits) CHECK(timing_gate(e, 0) == LE_OK);
    CHECK(own_made(&p, -1) > 0 && tr->undo_count > layers);
    if (layers == 5) {
      CHECK(le_engine_heard_attach(e, 0, 0) == LE_OK);
      own_rt_run(&a, forks, 6000);
    }
    for (int u = 0; u < 8 && tr->undo_count >= layers; ++u) {
      CHECK(le_engine_undo(e, 0) == LE_OK);
      if (layers & 1) own_rt_run(&a, forks, 500);
    }
  }
  rt_audio_stop(&a);
  printf("  %ld blocks%s: %ld faults on the audio thread (worst block %ld)\n",
         a.blocks_run, forks ? ", a fork before each step" : "", a.faults,
         a.worst_block);
  own_pair_free(&p);
  return a.faults;
}

/* The marks of a loop too long for them to fit in the first page of their
 * mapping, which its header has touched: those of the slot a pass goes over,
 * and of the layer it fills. */
static void own_marks_in_memory(void) {
  static float in[100];
  const int32_t len = 30 * 48000;
  le_engine* e = le_engine_create();
  CHECK(le_engine_configure(e, 48000, 1, 1, len) == LE_OK);
  const le_own_source src = own_source(in, 100, 24000, len);
  CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
  CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, &len, 1) ==
        LE_OK);
  CHECK(le_engine_commit_session(e, len, 0) == LE_OK);
  drain(e);
  CHECK(le_engine_record(e, 0) == LE_OK);
  const le_track* t = &e->tracks[0];
  CHECK(t->outstanding_count > 0);
  for (int k = -1; k < t->outstanding_count; ++k) {
    const struct le_own_slot* own =
        le_own_at(e, 0, k < 0 ? 0 : t->outstanding_slots[k]);
    CHECK(own != NULL && own->map != NULL);
    if (own == NULL || own->map == NULL) continue;
    const size_t bytes = (size_t)own->chunks;
    CHECK(rt_pages((const void*)own->map, bytes) > 1);
    CHECK(rt_resident_pages((const void*)own->map, bytes) ==
          rt_pages((const void*)own->map, bytes));
  }
  le_engine_destroy(e);
}
#endif

/* The callback faults in nothing it writes of such a loop (rt_alloc.h): the
 * buffers a slot is given as it becomes the live one are untouched until a press
 * faults them in, and the marks and counts behind them are not the heap's. */
static void test_own_rate_overdub_page_faults(void) {
  printf("test_own_rate_overdub_page_faults\n");
#if LE_RT_FAULT_TESTS
  own_marks_in_memory();
  CHECK(own_overdub_faults(0) == 0);
  CHECK(own_overdub_faults(1) == 0);
#else
  printf("  SKIP: they are counted on Linux\n");
#endif
}

/* A lane no input goes to, heard as its silence in a loop that is then
 * overdubbed. The layer, which is the image alone, was heard so on that lane
 * too, until the lane leaves and comes back, also where the layer has its
 * buffers again after an Undo and a Redo. */
static void own_lane_back_in_a_layer(void) {
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  const own_take t = own_take_of(0, 2, 0);
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_set_lane_count(e, 0, 3));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_heard_attach(e, 0, 2));
  own_run_loud(&p, t.len);
  for (int back = 0; back < 3; ++back) {
    if (back == 2) {
      OWN_OK(&p, le_engine_heard_attach(e, 0, 2));
      own_run_loud(&p, t.len);
    }
    own_dub(&p, 0, t.len / 8, t.len, __LINE__);
    CHECK(own_made(&p, 0) == OWN_NOTHING);
    CHECK(le_slot_heard(p.own, 0, 2, p.own->tracks[0].undo_stack[0].slot));
    if (back == 2) {
      OWN_OK(&p, le_engine_undo(e, 0));
      own_run_loud(&p, t.len);
      OWN_OK(&p, le_engine_redo(e, 0));
      own_run_loud(&p, t.len);
    }
    if (back) {
      OWN_OK(&p, le_engine_set_lane_count(e, 0, 2));
      own_run(&p, 256);
      own_run(&p, 256);
      OWN_OK(&p, le_engine_set_lane_count(e, 0, 3));
      own_run(&p, 256);
      own_same_state(&p);
    }
    OWN_OK(&p, le_engine_undo(e, 0));
    own_run_loud(&p, t.len);
    own_same_state(&p);
    own_same_images(&p, 0);
    le_lane_snapshot s;
    le_engine_get_lane(p.own, 0, 2, &s);
    CHECK(s.heard == !back);
  }
  own_pair_free(&p);
}

/* A lane that joins in the block of an Undo records like the others over the
 * image that brings back. */
static void own_lane_with_an_undo(void) {
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(0, 2, 0);
  t.undo = 1;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_set_lane_count(e, 0, 3));
  OWN_OK(&p, le_engine_set_lane_input(e, 0, 2, 0));
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, t.len);
  own_same_state(&p);
  own_dub(&p, 0, t.len / 8, t.len, __LINE__);
  le_lane_snapshot s;
  le_engine_get_lane(p.own, 0, 2, &s);
  CHECK(s.recoverable == 1);
  own_pair_free(&p);
}

/* Lanes that come and go: a new one is silent in every image, one with audio
 * stays, and an empty track's images go with the lanes, whose next take has
 * its buffers all the same. An import into a cleared track replaces what it
 * held. */
static void test_own_rate_lanes(void) {
  printf("test_own_rate_lanes\n");
  own_pair p = own_pair_make(44100, LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(1, 2, 1);
  t.undo = 1;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len);
  OWN_BOTH(&p, le_engine_set_lane_count(e, 0, 1)); /* it holds a take */
  own_run_loud(&p, 500);
  OWN_OK(&p, le_engine_set_lane_count(e, 0, 4));
  own_run_loud(&p, t.len);
  own_same_state(&p);
  own_same_images(&p, 0);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, t.len);
  own_same_images(&p, 0);
  OWN_OK(&p, le_engine_set_lane_count(e, 0, 3));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_heard_attach(e, 0, 2)); /* silence, heard */
  own_run_loud(&p, t.len);
  own_same_state(&p);
  own_same_images(&p, 0);
  for (int undone = 0; undone < 2; ++undone) {
    /* A lane that goes and comes back has no heard image, in the live image
     * and in one of the history. */
    if (undone) {
      OWN_OK(&p, le_engine_heard_attach(e, 0, 2));
      own_run(&p, 256);
      OWN_OK(&p, le_engine_redo(e, 0));
      own_run(&p, 256);
    }
    OWN_OK(&p, le_engine_set_lane_count(e, 0, 2));
    own_run(&p, 256);
    own_run(&p, 256);
    OWN_OK(&p, le_engine_set_lane_count(e, 0, 3));
    own_run(&p, 256);
    own_same_state(&p);
    own_same_images(&p, 0);
    if (undone) OWN_OK(&p, le_engine_undo(e, 0));
    own_run_loud(&p, t.len);
    own_same_state(&p);
  }
  /* One that joins in the block of a length edit is on the edited image. */
  uint64_t id;
  OWN_OK(&p, le_engine_edit_length(e, 0, LE_LENGTH_DOUBLE, &id));
  OWN_OK(&p, le_engine_set_lane_count(e, 0, 4));
  own_run(&p, 256);
  own_same_state(&p);
  own_same_images(&p, 0);

  OWN_OK(&p, le_engine_clear(e, 0));
  own_run(&p, t.len);
  CHECK(p.own->own_count[0] == 2); /* held until something needs the slot */
  OWN_OK(&p, le_engine_set_lane_count(e, 0, 1));
  own_run(&p, 256);
  own_run(&p, 256);
  CHECK(p.own->own_count[0] == 0);
  own_same_state(&p);
  for (uint32_t press = 0; press < 6; press += 5) {
    /* A block may still read what is dropped, until a later command lands. */
    CHECK(p.own->own_retired != NULL);
    OWN_OK(&p, le_engine_set_lane_count(e, 0, 2));
    CHECK(p.own->own_retired != NULL);
    own_run(&p, 256);
    OWN_OK(&p, own_record(e, 0, press));
    CHECK(p.own->own_retired == NULL);
    (void)own_run_at(&p, 3000, 0.3f, 1, __LINE__);
    OWN_OK(&p, own_record(e, 0, press));
    own_run_loud(&p, 7000);
    own_same_state(&p);
    own_same_images(&p, 0);
    OWN_OK(&p, le_engine_clear(e, 0));
    own_run(&p, t.len);
    own_load(&p, 0, &t);
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_clear(e, 0));
    own_run(&p, t.len);
    OWN_OK(&p, le_engine_set_lane_count(e, 0, 1));
    own_run(&p, 256);
    own_run(&p, 256);
    CHECK(p.own->own_count[0] == 0);
  }

  for (int newer = 0; newer < 2; ++newer) {
    /* A lane's buffers go once it is removed and nothing brings them back. Its
     * part of an image stays: in the one the track plays, or in one that a
     * newer take left behind. */
    own_take one = own_take_of(1, 1 + newer, newer ? 3 : 0);
    one.undo = newer;
    own_load(&p, 0, &one);
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_play(e, 0));
    if (newer) {
      OWN_OK(&p, le_engine_clear(e, 0));
      own_run(&p, one.len);
      OWN_OK(&p, own_record(e, 0, 0));
      (void)own_run_at(&p, 3000, 0.3f, 1, __LINE__);
      OWN_OK(&p, own_record(e, 0, 0));
    } else {
      OWN_OK(&p, le_engine_set_lane_count(e, 0, 2));
      own_run(&p, 256);
      OWN_OK(&p, le_engine_heard_attach(e, 0, 1));
    }
    own_settle(&p, 512);
    own_run_loud(&p, one.len);
    OWN_OK(&p, le_engine_set_lane_count(e, 0, 1));
    own_run(&p, 256);
    own_run(&p, 256);
    CHECK(p.own->lanes_released_at == p.own->lane_growth_command);
    CHECK(p.own->own_count[0] == 1);
    own_same_state(&p);
    OWN_OK(&p, le_engine_set_lane_count(e, 0, 2));
    own_run(&p, 256);
    own_same_state(&p);
    OWN_OK(&p, le_engine_clear(e, 0));
    own_run(&p, one.len);
  }

  static float pcm[3000];
  for (int i = 0; i < 3000; ++i) pcm[i] = own_audio(9, 0, 0, i, 3000);
  for (uint32_t press = 0; press < 6; press += 5) {
    /* An import that stops after the first lane leaves the second without a
     * buffer. A take recorded over it has both. */
    const int32_t live = load_i32(&p.own->tracks[0].lanes[0].a_live);
    own_take first = t;
    first.undo = live;
    own_load_images(&p, 0, &first, 0);
    OWN_OK(&p, le_engine_set_lane_input(e, 0, 1, 0));
    OWN_OK(&p, le_engine_import_layer(e, 0, 0, live, pcm, 3000));
    CHECK(p.own->tracks[0].lanes[1].pool[live] == NULL);
    OWN_OK(&p, own_record(e, 0, press));
    (void)own_run_at(&p, 3000, 0.3f, 1, __LINE__);
    OWN_OK(&p, own_record(e, 0, press));
    own_run_loud(&p, 7000);
    own_same_state(&p);
    own_same_images(&p, 0);
    OWN_OK(&p, le_engine_clear(e, 0));
    own_run(&p, t.len);
  }

  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  /* A lane's first heard image fades in (10 ms), and the twin's never left. */
  own_settle(&p, 512);
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_clear(e, 0));
  own_run(&p, t.len);
  OWN_OK(&p, le_engine_import_track(e, 0, pcm, 3000));
  OWN_OK(&p, le_engine_import_track_lane(e, 0, 1, pcm, 3000));
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, 7000);
  own_same_state(&p);
  own_same_images(&p, 0);
  own_pair_free(&p);
  own_lane_back_in_a_layer();
  own_lane_with_an_undo();
}

/* A lane count that lands on any track while a session is being opened leaves
 * the images already imported alone, whether it was posted before them, between
 * them and their history, or after that, until the commit starts the track. */
static void test_own_rate_lanes_during_an_import(void) {
  printf("test_own_rate_lanes_during_an_import\n");
  static float pcm[4410], want[4800], got[4800];
  for (int i = 0; i < 4410; ++i) pcm[i] = own_audio(0, 0, 0, i, 4410);
  const le_own_source src = own_source(pcm, 4410, 44100, 4800);
  const int32_t lens[1] = {4800};
  enum { BEFORE, BETWEEN, AFTER };
  for (int32_t other = 0; other < 2; ++other) {
    for (int when = BEFORE; when <= AFTER; ++when) {
      le_engine* e = le_engine_create();
      CHECK(le_engine_configure(e, 48000, 1, 2, OWN_CAP) == LE_OK);
      CHECK(le_engine_set_looper_mode(e, LE_LOOPER_MODE_FREE) == LE_OK);
      drain(e);
      if (when == BEFORE) {
        CHECK(le_engine_set_lane_count(e, other, 2) == LE_OK);
        le_engine_process(e, got, pcm, 64); /* published, not drained */
      }
      CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
      CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 0, 4800, want, 1));
      if (when == AFTER) {
        CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, lens,
                                         1) == LE_OK);
      }
      if (when != BEFORE) {
        CHECK(le_engine_set_lane_count(e, other, 2) == LE_OK);
        le_engine_process(e, got, pcm, 64);
      }
      le_engine_drain_events(e);
      CHECK(e->lanes_released_at == e->lane_growth_command);
      CHECK(e->own_count[0] == 1 && own_wrong(e) == NULL);
      if (when != AFTER) {
        CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, lens,
                                         1) == LE_OK);
      }
      CHECK(le_engine_commit_session(e, 0, 0) == LE_OK);
      drain(e);
      le_track_snapshot t;
      le_engine_get_track(e, other, &t);
      CHECK(t.lane_count == 2 && own_wrong(e) == NULL);
      CHECK(le_engine_export_track_lane(e, 0, 0, got, 4800) == 4800);
      CHECK(memcmp(want, got, sizeof(got)) == 0);
      le_engine_destroy(e);
    }
  }
}

/* An image alone as the live one, as when the memory for its buffers could not
 * be had, takes no overdub: control refuses the press, and the callback drops one
 * let through before (an Undo overtook it). The image stays as it was. */
static void test_own_rate_overtaken_press(void) {
  printf("test_own_rate_overtaken_press\n");
  static float before[OWN_CAP], after[OWN_CAP];
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(0, 1, 0);
  t.undo = 1;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  CHECK(le_engine_play(p.own, 0) == LE_OK);
  drain(p.own);
  le_track* tr = &p.own->tracks[0];
  const int32_t live = load_i32(&tr->lanes[0].a_live);
  const int32_t under = tr->undo_stack[0].slot;
  CHECK(!le_own_alone(p.own, 0, live) && le_own_alone(p.own, 0, under));
  CHECK(le_slot_read(p.own, 0, 0, under, LE_SLOT_CLEAN, 0, t.len, before, 1));
  /* The live image has its buffers, so the press goes through... */
  CHECK(le_engine_record(p.own, 0) == LE_OK);
  /* ...and the other is live before the callback runs. */
  store_i32(&tr->lanes[0].a_live, under);
  float in[64], out[128];
  for (int i = 0; i < 64; ++i) in[i] = 0.5f;
  le_engine_process(p.own, out, in, 64);
  CHECK(load_i32(&tr->a_state) == LE_TRACK_PLAYING);
  CHECK(le_engine_record(p.own, 0) == LE_ERR_CAPACITY);
  CHECK(own_record(p.own, 0, 1) == LE_ERR_CAPACITY);
  le_engine_process(p.own, out, in, 64);
  CHECK(load_i32(&tr->a_state) == LE_TRACK_PLAYING);
  CHECK(le_own_alone(p.own, 0, under));
  CHECK(le_slot_read(p.own, 0, 0, under, LE_SLOT_CLEAN, 0, t.len, after, 1));
  CHECK(memcmp(before, after, (size_t)t.len * sizeof(float)) == 0);
  store_i32(&tr->lanes[0].a_live, live);
  CHECK(le_engine_record(p.own, 0) == LE_OK);
  le_engine_process(p.own, out, in, 64);
  CHECK(load_i32(&tr->a_state) == LE_TRACK_OVERDUBBING);
  own_pair_free(&p);

  /* It plays, what was heard of it too. */
  p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  t = own_take_of(0, 2, 1);
  t.undo = 1;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len);
  le_engine* both[2] = {p.own, p.twin};
  for (int k = 0; k < 2; ++k) {
    tr = &both[k]->tracks[0];
    for (int l = 0; l < 2; ++l) {
      store_i32(&tr->lanes[l].a_live, tr->undo_stack[0].slot);
    }
  }
  CHECK(own_made(&p, -1) == OWN_NOTHING);
  own_run_loud(&p, 2 * t.len);
  own_same_state(&p);
  CHECK(own_made(&p, -1) == OWN_NOTHING);
  own_pair_free(&p);
}

/* An attach gives a dry take a heard image that is the take itself. */
static void test_own_rate_heard_attach(void) {
  printf("test_own_rate_heard_attach\n");
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(1, 2, 0);
  t.rate = 44100;
  t.undo = 1;
  t.silent = 2;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len);
  for (int32_t l = 0; l < 2; ++l) {
    OWN_OK(&p, le_engine_heard_attach(e, 0, l));
    own_same_state(&p); /* in flight: reported at once */
    own_run_loud(&p, t.len);
    own_same_state(&p);
    OWN_OK(&p, le_engine_heard_attach(e, 0, l)); /* it has one */
  }
  le_lane_snapshot s;
  le_engine_get_lane(p.own, 0, 0, &s);
  CHECK(s.heard == 1);
  own_same_images(&p, 0);
  /* The layer beneath has none, and the live one keeps its own. */
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, t.len);
  own_same_state(&p);
  OWN_OK(&p, le_engine_redo(e, 0));
  own_run_loud(&p, t.len);
  own_same_state(&p);
  own_pair_free(&p);
}

/* ---- what is made of the images off the audio thread ---- */

/* Plays both until each answers [ready], then past the windows of the switch:
 * the two get there at their own times. With [hold] the audio waits while a
 * worker renders, but not while control copies the loop for it. */
static void own_until_at(own_pair* p, int (*ready)(le_engine*), int32_t past,
                         int hold, int line) {
  int waited = 0;
  for (int k = 0; k < 4000; ++k) {
    if (ready(p->own) && ready(p->twin)) {
      own_settle(p, past);
      return;
    }
    do {
      test_sleep_ms(1);
    } while (hold && ++waited < 60000 && /* a minute: only in a failure */
             (le_engine_cache_worker_busy_for_test(p->own) ||
              le_engine_cache_worker_busy_for_test(p->twin)));
    own_settle(p, 256);
  }
  printf("  FAIL: never ready (line %d)\n", line);
  g_failures++;
}
#define own_until(p, ready, past) own_until_at(p, ready, past, 0, __LINE__)
/* For a print, which may start at one loop top only (#939): on a busy machine
 * the worker is too late for it. */
#define own_until_printed(p, ready, past) \
  own_until_at(p, ready, past, 1, __LINE__)

static int own_lane_printed(le_engine* e) {
  le_lane_cache_info i;
  le_engine_get_lane_cache(e, 0, 0, &i);
  return i.state == LE_CACHE_CACHED && i.engaged;
}
static int own_track_printed(le_engine* e) {
  le_lane_cache_info i;
  le_engine_get_track_cache(e, 0, &i);
  return i.state == LE_CACHE_CACHED && i.engaged;
}
static int own_transposed(le_engine* e) { return tp_effective(e, 0) == 5; }

/* A lane's print, a whole track's, and a Transpose are rendered from the same
 * samples, dry and heard, whatever the images' rate and also where part of the
 * loop was overdubbed. A print plays only on a loop longer than the cache's
 * settle window (#939). */
static void test_own_rate_prints(void) {
  printf("test_own_rate_prints\n");
  for (int k = 0; k < OWN_RATES; k += 3) {
    const uint32_t heard = k == 3;
    uint64_t id;
    own_pair p = own_pair_make(own_rates[k][1], LE_LOOPER_MODE_FREE);
    own_take t = own_take_ms(k, LE_CACHE_SETTLE_MS + 50, 2, heard);
    own_load(&p, 0, &t);
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_play(e, 0));
    if (k > 0) own_dub(&p, 5, t.len / 8, t.len, __LINE__);
    CHECK((own_made(&p, -1) > 0) == (k > 0));
    if (!heard) { /* a heard lane has nothing to print of its own */
      OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 1, 1));
      OWN_OK(&p, le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DRIVE));
      own_until_printed(&p, own_lane_printed, 2 * t.len);
      own_run_loud(&p, 2 * t.len);
    }
    /* The track's is made of the lanes' prints, takes and heard images. */
    OWN_OK(&p, le_engine_set_track_fx_count(e, 0, 1, 1));
    OWN_OK(&p, le_engine_set_track_fx(e, 0, 0, LE_FX_DRIVE));
    own_until_printed(&p, own_track_printed, 2 * t.len);
    own_run_loud(&p, 2 * t.len);
    OWN_OK(&p, le_engine_set_track_fx_count(e, 0, 0, 0));
    OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 0, 0));
    OWN_OK(&p, le_engine_install_transpose(e, 0, 5, &id));
    own_until(&p, own_transposed, 2 * t.len);
    CHECK(p.own->tracks[0].src_ent[0] != NULL);
    own_run_loud(&p, 2 * t.len);
    /* The render plays under every head, and a Stop fades out of it. */
    OWN_OK(&p, le_engine_set_speed(e, 1, 2, &id));
    own_run_loud(&p, t.len);
    OWN_OK(&p, le_engine_toggle_reverse(e, 0, &id));
    own_run_loud(&p, t.len);
    OWN_OK(&p, le_engine_stop_track(e, 0));
    own_run_loud(&p, t.len / 2);
    own_pair_free(&p);
  }
}

static int own_both_transposed(le_engine* e) {
  return tp_effective(e, 0) == 5 && tp_effective(e, 1) == 5;
}
static int own_second_refused(le_engine* e) {
  le_lane_cache_info i;
  le_engine_get_transpose_cache(e, 1, &i);
  return i.state == LE_CACHE_GAVE_UP && i.reason == LE_CACHE_REASON_BUDGET;
}

static int own_notes_known(le_engine* e) {
  return le_engine_read_loop_notes(e, 0, NULL, 0) >= 0;
}

/* The cache holds as many seconds whatever the device's rate. Two loops
 * recorded at 44.1 kHz whose Transpose just fits there have it at 48 and 96 kHz
 * too, and have it back at once after a bypass, and a print fits as well. With a
 * tenth less room the second loop's is refused at every rate. */
static void test_own_rate_renders_fit_at_any_rate(void) {
  printf("test_own_rate_renders_fit_at_any_rate\n");
  static const int32_t devices[] = {44100, 48000, 96000};
  enum { FRAMES = 14700 };
  /* The first loop's render, and the second's copy and render. */
  const int64_t cap = 3 * (FRAMES + 8) * (int64_t)sizeof(float);
  for (int k = 0; k < 6; ++k) {
    const int32_t sr = devices[k / 2];
    const int tight = k & 1;
    uint64_t id;
    le_test_cache_cap = tight ? cap * 9 / 10 : cap;
    own_pair p = own_pair_make(sr, LE_LOOPER_MODE_FREE);
    own_take t = {.rate = 44100, .frames = FRAMES, .lanes = 1};
    t.len = (int32_t)((int64_t)FRAMES * sr / 44100);
    le_engine* both[2] = {p.own, p.twin};
    if (sr == 44100) { /* there it is a loop like any other */
      static float pcm[FRAMES];
      for (int32_t i = 0; i < FRAMES; ++i) pcm[i] = own_audio(0, 0, 0, i, FRAMES);
      for (int n = 0; n < 4; ++n) {
        CHECK(le_engine_import_track(both[n / 2], n & 1, pcm, FRAMES) == LE_OK);
      }
    } else {
      own_load(&p, 0, &t);
      own_load(&p, 1, &t);
    }
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_play(e, 0));
    OWN_OK(&p, le_engine_play(e, 1));
    OWN_OK(&p, le_engine_install_transpose(e, 0, 5, &id));
    own_until(&p, own_transposed, 0);
    OWN_OK(&p, le_engine_install_transpose(e, 1, 5, &id));
    own_until(&p, tight ? own_second_refused : own_both_transposed, 0);
    for (int n = 0; n < 2; ++n) CHECK(tp_effective(both[n], 0) == 5);
    if (!tight) {
      /* Beside the two renders there is room to look for the notes of one. */
      own_until(&p, own_notes_known, 0);
      OWN_OK(&p, le_engine_set_transpose_bypass(e, 1, &id));
      own_settle(&p, sr / 10);
      for (int n = 0; n < 2; ++n) CHECK(tp_effective(both[n], 0) == 0);
      OWN_OK(&p, le_engine_set_transpose_bypass(e, 0, &id));
      own_settle(&p, 256);
      for (int n = 0; n < 2; ++n) {
        le_lane_cache_info i;
        le_engine_get_transpose_cache(both[n], 1, &i);
        CHECK(i.renders == 1);
        CHECK(own_both_transposed(both[n]));
      }
      /* A print takes more than what is left, so the renders that are no longer
       * wanted make room. */
      OWN_OK(&p, le_engine_install_transpose(e, 0, 0, &id));
      OWN_OK(&p, le_engine_install_transpose(e, 1, 0, &id));
      OWN_OK(&p, le_engine_set_fx_cache_cap(
                     e, atomic_load(&e->a_fx_cache_cap) * 3 / 2));
      OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 1, 1));
      OWN_OK(&p, le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DRIVE));
      own_until_printed(&p, own_lane_printed, 0);
    }
    own_pair_free(&p);
  }
  le_test_cache_cap = LE_CACHE_DEFAULT_CAP_BYTES;
}

static int own_track_printing(le_engine* e) {
  le_lane_cache_info i;
  le_engine_get_track_cache(e, 0, &i);
  return i.state == LE_CACHE_RENDERING;
}

/* A pitch step sounds while the print of another track is still being copied,
 * which takes many polls with 8 lanes kept at their own rate. The print is the
 * one that starts when a lane has lost its last effect (SEG-310). */
static void test_own_rate_pitch_step_during_a_print(void) {
  printf("test_own_rate_pitch_step_during_a_print\n");
  uint64_t id;
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  const own_take printed = own_take_ms(0, 600, LE_MAX_LANES, 0);
  const own_take stepped = own_take_of(0, 1, 0);
  own_load(&p, 0, &printed);
  own_load(&p, 1, &stepped);
  own_commit(&p, 0);
  for (int t = 0; t < 2; ++t) OWN_OK(&p, le_engine_play(e, t));
  OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 1, 1));
  OWN_OK(&p, le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DRIVE));
  OWN_OK(&p, le_engine_set_track_fx_count(e, 0, 1, 1));
  OWN_OK(&p, le_engine_set_track_fx(e, 0, 0, LE_FX_DRIVE));
  own_until_printed(&p, own_track_printed, 0);

  p.block = 256; /* one poll per block, and each copies more of the print */
  OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 0, 0));
  own_settle(&p, CACHE_SETTLE + 2 * p.block);
  CHECK(own_track_printing(p.own));
  OWN_OK(&p, le_engine_install_transpose(e, 1, 5, &id));
  own_settle(&p, 48 * LE_CACHE_SOURCE_SETTLE_MS + 2 * p.block);
  for (int k = 0; k < 200; ++k) {
    own_settle(&p, p.block);
    if (tp_effective(p.own, 1) == 5 || !own_track_printing(p.own)) break;
    test_sleep_ms(100); /* for the worker to render the pitch */
  }
  CHECK(tp_effective(p.own, 1) == 5);
  CHECK(own_track_printing(p.own));
  own_pair_free(&p);
}

/* The whole track's print, put together from the finished prints of 8 lanes
 * kept at their own rate, is copied in a poll or two: a print needs no
 * conversion, so its frames are not charged for one (SEG-312). Charged, this
 * copy took more than 50 polls, and an edit late in the lap missed the one loop
 * top where the print may start. */
static void test_own_rate_print_of_finished_prints(void) {
  printf("test_own_rate_print_of_finished_prints\n");
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  const own_take t = own_take_ms(0, 600, LE_MAX_LANES, 0);
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  OWN_OK(&p, le_engine_play(e, 0));
  for (int l = 0; l < LE_MAX_LANES; ++l) {
    OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, l, 1, 1));
    OWN_OK(&p, le_engine_set_lane_fx(e, 0, l, 0, LE_FX_DRIVE));
  }
  OWN_OK(&p, le_engine_set_track_fx_count(e, 0, 1, 1));
  OWN_OK(&p, le_engine_set_track_fx(e, 0, 0, LE_FX_DRIVE));
  own_until_printed(&p, own_track_printed, 0);
  OWN_OK(&p, le_engine_set_track_fx_param(e, 0, 0, 0, 0.3f));
  own_settle(&p, p.block);
  CHECK(!own_track_printing(p.own)); /* the new key, settling */
  own_settle(&p, CACHE_SETTLE);
  le_lane_cache_info i;
  for (int polls = 0; polls < 8; ++polls) {
    le_engine_get_track_cache(p.own, 0, &i);
    if (i.state == LE_CACHE_CACHED) break;
    test_sleep_ms(100); /* for the worker to render it */
  }
  CHECK(i.state == LE_CACHE_CACHED);
  own_pair_free(&p);
}

static int own_stretched(le_engine* e) {
  return pk_sounding(e, 0) == PK_LEN90;
}

/* Two seconds of 220 Hz recorded at 11025 Hz, playing on an 8 kHz device at
 * 120 BPM. With [heard] what was heard is a tone of its own on the right. */
static own_pair own_tones(int heard) {
  enum { FRAMES = 22050 };
  static float in[FRAMES], pairs[2 * FRAMES], conv[2 * PK_LEN];
  for (int i = 0; i < FRAMES; ++i) {
    in[i] = 0.5f * (float)sin(2.0 * M_PI * 220.0 * i / 11025.0);
    pairs[2 * i] = in[i]; /* each side a tone of its own */
    pairs[2 * i + 1] = 0.4f * (float)sin(2.0 * M_PI * 330.0 * i / 11025.0);
  }
  own_pair p = {le_engine_create(), le_engine_create(), 64, 1u};
  le_engine* both[2] = {p.own, p.twin};
  le_own_source src = own_source(in, FRAMES, 11025, PK_LEN);
  if (heard) src.heard[0] = pairs;
  const int32_t lens[1] = {PK_LEN};
  for (int k = 0; k < 2; ++k) {
    le_engine* e = both[k];
    CHECK(le_engine_configure(e, PK_SR, 1, 2, 4 * PK_LEN) == LE_OK);
    if (k == 0) CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
    if (k == 1) {
      CHECK(le_slot_read(p.own, 0, 0, 0, LE_SLOT_CLEAN, 0, PK_LEN, conv, 1));
      CHECK(le_engine_import_layer(e, 0, 0, 0, conv, PK_LEN) == LE_OK);
    }
    if (k == 1 && heard) {
      for (int side = 0; side < 2; ++side) {
        CHECK(le_slot_read(p.own, 0, 0, 0, side, 0, PK_LEN, conv + side, 2));
      }
      CHECK(le_engine_import_layer_heard(e, 0, 0, 0, conv, PK_LEN) == LE_OK);
    }
    CHECK(le_engine_finalize_history(e, 0, NULL, NULL, NULL, 0, 0, lens, 1) ==
          LE_OK);
    CHECK(le_engine_commit_session(e, PK_LEN, 4) == LE_OK);
    CHECK(le_engine_restore_tempo(e, 120.0f, LE_TEMPO_SOURCE_MANUAL) == LE_OK);
    drain(e);
    (void)tf_follow(e, -1, 1);
    CHECK(le_engine_play(e, 0) == LE_OK);
    drain(e);
  }
  return p;
}

/* What both play for [frames] frames with a tone of [hz] going in, or silence
 * for 0. No poll in here, so no render lands and a bridge goes on. */
enum { OWN_BRIDGED = 4096 };
static void own_bridged(own_pair* p, int32_t frames, double hz,
                        float out[2][2 * OWN_BRIDGED]) {
  le_engine* both[2] = {p->own, p->twin};
  for (int k = 0; k < 2; ++k) {
    for (int32_t at = 0; at < frames; at += 64) {
      const int32_t n = frames - at < 64 ? frames - at : 64;
      float in[64];
      for (int32_t i = 0; i < n; ++i) {
        in[i] = 0.5f * (float)sin(2.0 * M_PI * hz * (at + i) / PK_SR);
      }
      le_engine_process(both[k], out[k] + 2 * at, in, (uint32_t)n);
    }
  }
}

/* Whether the two played the same for [frames], and something. */
static int own_alike(float out[2][2 * OWN_BRIDGED], int32_t frames) {
  float peak = 0.0f;
  for (int32_t i = 0; i < 2 * frames; ++i) {
    if (!(fabsf(out[0][i] - out[1][i]) <= OWN_TOLERANCE)) return 0;
    peak = fmaxf(peak, fabsf(out[1][i]));
  }
  return peak > 0.1f;
}

/* Side [side] of OWN_BRIDGED frames of [out] is a tone of [hz] at level [amp]
 * from past the change of tempo on, and of no other pitch. */
static int own_is_tone(const float* out, int side, double hz, double amp) {
  static float one[OWN_BRIDGED];
  double sum = 0.0;
  for (int i = 0; i < OWN_BRIDGED; ++i) {
    one[i] = out[2 * i + side];
    if (i >= 128) sum += (double)one[i] * one[i];
  }
  const double rms = sqrt(2.0 * sum / (OWN_BRIDGED - 128));
  return rms > amp * 0.85 && rms < amp * 1.15 &&
         pk_windows_at(one, 128, OWN_BRIDGED, 512, hz, hz * 0.75, 30.0);
}

/* The left side, whose grains are joined by what it plays, keeps its level at
 * every joint. Past the first hop of [hop], whose two were laid on the head. */
static int own_is_steady(const float* out, int32_t hop, double amp) {
  for (int i = hop; i + 128 <= OWN_BRIDGED; i += 128) {
    double sum = 0.0;
    for (int j = 0; j < 128; ++j) {
      const double x = out[2 * (i + j)];
      sum += x * x;
    }
    const double level = sqrt(2.0 * sum / 128);
    if (!(level > amp * 0.9 && level < amp * 1.1)) return 0;
  }
  return 1;
}

/* The frames until track 0's first lane starts its next grain. */
static int32_t own_next_grain(le_engine* e) {
  const uint32_t hop = (uint32_t)e->bridge_hop;
  const uint32_t clock = (uint32_t)atomic_load_explicit(&e->a_frames,
                                                        memory_order_relaxed);
  return (int32_t)(hop - (clock & (hop - 1u)));
}

/* A tempo change with Pitch Unchanged (#1675): from its first frame the image
 * plays through the bridge at its own pitch and level, and the stretch render
 * that takes over is made of the same samples as the twin's. The first grains
 * are laid on the head, so until the next one the two play the same. That is
 * searched for in the recorded frames, so from there they join their grains at
 * lags of their own. */
static void own_tempo(int heard) {
  static float out[2][2 * OWN_BRIDGED];
  own_pair p = own_tones(heard);
  le_engine* both[2] = {p.own, p.twin};
  own_run_loud(&p, PK_LEN + 700);
  if (heard) { /* a pass of silence, so part of the loop is read elsewhere */
    OWN_OK(&p, le_engine_record(e, 0));
    own_run_loud(&p, PK_LEN / 4);
    OWN_OK(&p, le_engine_record(e, 0));
    own_run_loud(&p, PK_LEN + 700);
    OWN_FILTERED(own_made(&p, -1) > 0 && own_made(&p, -1) != OWN_ALL);
  }
  own_run_loud(&p, own_next_grain(p.own));
  OWN_OK(&p, le_engine_set_tempo(e, 90.0f));
  own_bridged(&p, OWN_BRIDGED, 0.0, out);
  const int32_t hop = p.own->bridge_hop;
  CHECK(own_alike(out, hop));
  for (int k = 0; k < 2; ++k) {
    CHECK(both[k]->bridges[0].on);
    CHECK(own_is_tone(out[k], 0, 220.0, 0.5));
    CHECK(own_is_steady(out[k], hop, 0.5));
    CHECK(own_is_tone(out[k], 1, heard ? 330.0 : 220.0, heard ? 0.4 : 0.5));
  }
  /* A Stop fades the grains out. */
  OWN_OK(&p, le_engine_stop_track(e, 0));
  own_bridged(&p, 256, 0.0, out);
  for (int k = 0; k < 2; ++k) {
    float peak = 0.0f;
    for (int i = 0; i < 2 * 256; ++i) peak = fmaxf(peak, fabsf(out[k][i]));
    CHECK(peak > 0.1f && peak < 0.55f);
    CHECK(fabsf(out[k][2 * 255]) < 1e-6f); /* 10 ms on: silent */
  }
  /* Play lays new ones on the head, which a Stop half a hop later fades out as
   * they would have gone on. */
  own_bridged(&p, own_next_grain(p.own), 0.0, out);
  OWN_OK(&p, le_engine_play(e, 0));
  own_bridged(&p, hop / 2, 0.0, out);
  CHECK(own_alike(out, hop / 2));
  OWN_OK(&p, le_engine_stop_track(e, 0));
  own_bridged(&p, hop / 2, 0.0, out);
  CHECK(own_alike(out, hop / 2));
  OWN_OK(&p, le_engine_play(e, 0));
  own_until(&p, own_stretched, PK_LEN);
  own_run_loud(&p, PK_LEN90);
  /* Pitch Follows speed: the image itself, under a head between frames, of
   * one frame and of several. */
  uint64_t id;
  OWN_OK(&p, le_engine_set_pitch_mode(e, -1, 1, &id));
  own_settle(&p, PK_LEN);
  CHECK(p.own->tracks[0].src_ent[0] == NULL);
  own_run_loud(&p, PK_LEN90);
  OWN_OK(&p, le_engine_set_tempo(e, 100.0f));
  OWN_OK(&p, le_engine_set_speed(e, 4, 1, &id));
  own_run_loud(&p, PK_LEN);
  OWN_OK(&p, le_engine_toggle_reverse(e, 0, &id));
  own_run_loud(&p, PK_LEN);
  own_same_state(&p);
  own_pair_free(&p);
}

/* Where a pass took the place of the recorded tone, the bridge joins its grains
 * by what the pass left there. */
static void own_tempo_over_a_pass(void) {
  static float out[2][2 * OWN_BRIDGED];
  own_pair p = own_tones(0);
  own_run_loud(&p, 700);
  OWN_OK(&p, le_engine_set_overdub_feedback(e, 0.0f));
  OWN_OK(&p, le_engine_record(e, 0));
  own_bridged(&p, OWN_BRIDGED, 300.0, out);
  OWN_OK(&p, le_engine_record(e, 0));
  own_run_loud(&p, PK_LEN - OWN_BRIDGED + 200);
  CHECK(own_made(&p, -1) >= OWN_BRIDGED / LE_OWN_PIECE);
  OWN_FILTERED(own_made(&p, -1) < le_own_pieces(PK_LEN));
  OWN_OK(&p, le_engine_set_tempo(e, 90.0f));
  own_bridged(&p, OWN_BRIDGED, 0.0, out);
  CHECK(p.own->bridges[0].on && p.twin->bridges[0].on);
  for (int k = 0; k < 2; ++k) {
    CHECK(own_is_tone(out[k], 0, 300.0, 0.5));
    CHECK(own_is_steady(out[k], p.own->bridge_hop, 0.5));
  }
  own_pair_free(&p);
}

static void test_own_rate_tempo(void) {
  printf("test_own_rate_tempo\n");
  own_tempo(0);
  own_tempo(1);
  own_tempo_over_a_pass();
}

/* An offline render (an export, a Bounce's audio) of the two is the same
 * file, and the Bounce it goes into is the same loop: on an empty track, and
 * over a take of images at their own rate, whose lane count it changes. Of
 * loops as they were opened, and of overdubbed ones. */
static void test_own_rate_render_and_bounce(void) {
  printf("test_own_rate_render_and_bounce\n");
  static float a[2 * 2 * OWN_CAP], b[2 * 2 * OWN_CAP];
  for (uint32_t heard = 0; heard < 4; heard += 3) {
    own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
    own_take t = own_take_of(0, 2, heard);
    t.undo = 1;
    own_load(&p, 0, &t);
    t.lanes = 1;
    t.heard = 0;
    t.undo = 0;
    own_load(&p, 1, &t); /* the destination of the second Bounce */
    own_commit(&p, 0);
    OWN_OK(&p, le_engine_set_lane_pan(e, 0, 0, -0.5f));
    OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 1, 1, 0));
    OWN_OK(&p, le_engine_set_lane_fx(e, 0, 1, 0, LE_FX_DELAY));
    drain(p.own);
    drain(p.twin);
    if (heard) { /* both hold an overdub */
      for (int32_t ch = 0; ch < 2; ++ch) {
        OWN_OK(&p, le_engine_play(e, ch));
        own_run_loud(&p, 500);
        OWN_OK(&p, own_record(e, ch, 5));
        own_run_in(&p, 700);
        OWN_OK(&p, own_record(e, ch, 5));
        own_run_loud(&p, 2 * t.len);
        OWN_OK(&p, le_engine_stop_track(e, ch));
        own_run(&p, t.len);
        OWN_FILTERED(le_own_needs(le_own_at(
                  p.own, ch,
                  load_i32(&p.own->tracks[ch].lanes[0].a_live))) != NULL);
      }
    }
    le_render_request q = rr_request(0x1, LE_RENDER_WRAP);
    CHECK(rr_render(p.twin, &q, b, 2 * OWN_CAP) == t.len);
    CHECK(rr_render(p.own, &q, a, 2 * OWN_CAP) == t.len);
    int bad = 0;
    float peak = 0.0f;
    for (int32_t i = 0; i < 2 * t.len; ++i) {
      bad += !(fabsf(a[i] - b[i]) <= OWN_TOLERANCE);
      peak = fmaxf(peak, fabsf(b[i]));
    }
    CHECK(bad == 0 && peak > 0.05f);

    for (int32_t dest = 2; dest >= 1; --dest) {
      const le_mix_settings two = bb_lanes(dest, 2);
      le_engine* both[2] = {p.own, p.twin};
      for (int k = 0; k < 2; ++k) {
        const uint32_t job = bb_render(both[k], 0x1);
        CHECK(bb_bounce(both[k], job, dest, &two) == LE_OK);
      }
      OWN_OK(&p, le_engine_play(e, dest));
      own_run_loud(&p, t.len);
      own_same_state(&p);
      own_same_images(&p, dest);
      OWN_OK(&p, le_engine_stop_track(e, dest));
      own_run(&p, t.len);
      /* Taken back: the image is live again, its new lane silent. */
      for (int k = 0; k < 2; ++k) {
        CHECK(bb_recover(both[k], dest, 0, NULL, 0, NULL) == LE_OK);
      }
      own_same_state(&p);
    }
    OWN_FILTERED(le_own_at(p.own, 1, load_i32(&p.own->tracks[1].lanes[0].a_live)) !=
          NULL);
    own_same_images(&p, 1);
    OWN_OK(&p, le_engine_play(e, 1));
    own_run_loud(&p, t.len);
    own_pair_free(&p);
  }
}

/* What a performance capture keeps of the images it needs is the same from
 * both, and its log says the same: the layer an Undo brings back, the take
 * that played before it, one after an edit, and with [dub] the layers that
 * overdubs leave. */
static void own_capture_dir(char* out, size_t n, const char* name) {
  snprintf(out, n, "%s/own-rate-%s", rr_tmp(), name);
  test_render_mkdir(out);
}
/* events.log: a header, then its entries. Two streams share it, and which of
 * them a cycle of the drain wrote first is a matter of when it ran. */
enum { OWN_LOG_HEADER = 12, OWN_LOG_ENTRY = 28 };
static int own_log_order(const void* a, const void* b) {
  return memcmp(a, b, OWN_LOG_ENTRY);
}
static void own_performance(int dub) {
  uint64_t id;
  own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
  own_take t = own_take_of(4, 3, 3);
  t.undo = 2;
  t.silent = 4;
  own_load(&p, 0, &t);
  own_commit(&p, 0);
  char dirs[2][700];
  own_capture_dir(dirs[0], sizeof(dirs[0]), "own");
  own_capture_dir(dirs[1], sizeof(dirs[1]), "twin");
  CHECK(perf_arm_dir_long(p.own, dirs[0]) == LE_OK);
  CHECK(perf_arm_dir_long(p.twin, dirs[1]) == LE_OK);
  drain(p.own);
  drain(p.twin);
  OWN_OK(&p, le_engine_play(e, 0));
  own_run_loud(&p, t.len + 100);
  if (dub) { /* one over the image, one over the first, and two whole laps */
    own_dub(&p, 5, t.len / 8, t.len, __LINE__);
    own_run_loud(&p, t.len / 2);
    own_dub(&p, 0, t.len / 8, t.len, __LINE__);
    own_dub(&p, 5, 2 * t.len - t.len / 8, t.len, __LINE__);
    OWN_OK(&p, le_engine_undo(e, 0));
    own_run_loud(&p, t.len);
    OWN_OK(&p, le_engine_undo(e, 0));
    own_run_loud(&p, t.len);
    OWN_FILTERED(own_made(&p, -1) > 0 && own_made(&p, -1) != OWN_ALL);
  }
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, 500);
  OWN_OK(&p, le_engine_redo(e, 0));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_edit_length(e, 0, LE_LENGTH_FIRST_HALF, &id));
  own_run_loud(&p, t.len);
  OWN_OK(&p, le_engine_undo(e, 0));
  own_run_loud(&p, t.len);
  CHECK(le_perf_disarm(p.own) == LE_OK);
  CHECK(le_perf_disarm(p.twin) == LE_OK);

  static unsigned char file[2][1 << 20];
  char path[760];
  size_t n[2];
  for (int k = 0; k < 2; ++k) {
    snprintf(path, sizeof(path), "%s/events.log", dirs[k]);
    n[k] = read_binary_file_for_test(path, file[k], sizeof(file[k]));
    CHECK(n[k] > OWN_LOG_HEADER &&
          (n[k] - OWN_LOG_HEADER) % OWN_LOG_ENTRY == 0);
    qsort(file[k] + OWN_LOG_HEADER, (n[k] - OWN_LOG_HEADER) / OWN_LOG_ENTRY,
          OWN_LOG_ENTRY, own_log_order);
  }
  CHECK(n[0] == n[1] && memcmp(file[0], file[1], n[0]) == 0);
  static char json[65536];
  snprintf(path, sizeof(path), "%s/performance.json", dirs[1]);
  const size_t jn =
      read_binary_file_for_test(path, (unsigned char*)json, sizeof(json) - 1);
  json[jn] = '\0';
  int layers = 0, heard = 0;
  for (const char* at = json;
       (at = strstr(at, "\"filename\": \"")) != NULL;) {
    char name[64];
    at += strlen("\"filename\": \"");
    CHECK(sscanf(at, "%63[^\"]", name) == 1);
    for (int k = 0; k < 2; ++k) {
      snprintf(path, sizeof(path), "%s/%s", dirs[k], name);
      n[k] = read_binary_file_for_test(path, file[k], sizeof(file[k]));
    }
    CHECK(n[0] > 0 && n[0] == n[1] && memcmp(file[0], file[1], n[0]) == 0);
    heard += n[0] == (size_t)t.len * (3 + 2 * 2) * sizeof(float);
    ++layers;
  }
  /* Three images and the played one, and four layers. */
  CHECK(layers >= 4 + 4 * dub && heard >= 4 + 4 * dub);
  own_pair_free(&p);
}
static void test_own_rate_performance_capture(void) {
  printf("test_own_rate_performance_capture\n");
  own_performance(0);
  own_performance(1);
}

/* A layer too long to convert in one cycle of the drain is written over
 * several, and what of it is still to come is not given away: a take with
 * room for the layer and 700 frames more ends after those (#1198). */
static void test_own_rate_long_layer(void) {
  printf("test_own_rate_long_layer\n");
  enum { RECORDED = 200000, LEN = 1200000 }; /* 8 kHz on 48 kHz */
  static float in[RECORDED], want[LEN], got[LEN], out[1000];
  for (int i = 0; i < RECORDED; ++i) in[i] = own_audio(0, 0, 0, i, RECORDED);
  const le_own_source src = own_source(in, RECORDED, 8000, LEN);
  const uint64_t reserve = 1000000, layer = LEN * sizeof(float);
  long events = 0;
  for (int limited = 0; limited < 2; ++limited) {
    perf_clear_test_dir();
    /* The mono master and input 0's raw recording: 8 bytes a frame, two
     * headers. */
    le_perf_drain_set_volume_free_for_test(
        limited ? (int64_t)(reserve + LE_PERF_ALLOWANCE_BYTES +
                            (uint64_t)events + layer + 84 + 84 + 8 * 700)
                : -1);
    le_engine* e = le_engine_create();
    CHECK(le_engine_configure(e, 48000, 1, 1, LEN) == LE_OK);
    CHECK(le_engine_import_own(e, 0, 0, &src) == LE_OK);
    CHECK(le_engine_import_own(e, 0, 1, &src) == LE_OK);
    const int32_t lens[2] = {LEN, LEN};
    const int32_t zeros[1] = {0}; /* LE_HIST_LAYER, nothing skipped */
    CHECK(le_engine_finalize_history(e, 0, zeros, zeros, zeros, 1, 1, lens,
                                     2) == LE_OK);
    CHECK(le_engine_commit_session(e, LEN, 0) == LE_OK);
    drain(e);
    if (!limited) {
      CHECK(le_slot_read(e, 0, 0, 0, LE_SLOT_CLEAN, 0, LEN, want, 1));
    }
    /* What it plays is in the arm snapshot, so an Undo stages one layer. */
    CHECK(le_perf_note_loop(e, 0, le_engine_track_audio_rev(e, 0)) == LE_OK);
    CHECK(perf_arm_reserve_for_test(e, 0, limited ? reserve : UINT64_MAX, 0) ==
          LE_OK);
    drain(e);
    CHECK(le_engine_undo(e, 0) == LE_OK);
    for (int base = 0; base < 1000; base += 50) {
      const float silence[50] = {0};
      le_engine_process(e, out + base, silence, 50);
    }
    /* The first cycles write what they may of it, and no more. */
    uint64_t seen = 0;
    for (int k = 0; k < 10000 && seen < layer / 2; ++k) {
      test_sleep_ms(1);
      seen = atomic_load_explicit(&e->a_perf_bytes_written,
                                  memory_order_relaxed);
    }
    CHECK(seen >= layer / 2);
    if (!limited) CHECK(seen < layer);
    CHECK(le_perf_disarm(e) == LE_OK);
    events = perf_test_file_size("events.log");
    CHECK(perf_sidecar_contains(limited ? "\"capture_frames\": 700,"
                                        : "\"capture_frames\": 1000,"));
    CHECK(!limited ||
          perf_sidecar_contains("\"stopped_early\": \"reserve_reached\""));
    CHECK(!perf_sidecar_contains("layers_dropped"));
    char path[760], name[64] = "";
    static char json[65536];
    snprintf(path, sizeof(path), "%s/performance.json", perf_test_dir());
    CHECK(read_file_for_test(path, json, sizeof(json)) > 0);
    const char* at = strstr(json, "\"filename\": \"restore-");
    CHECK(at != NULL &&
          sscanf(at + strlen("\"filename\": \""), "%63[^\"]", name) == 1);
    snprintf(path, sizeof(path), "%s/%s", perf_test_dir(), name);
    CHECK(read_binary_file_for_test(path, (unsigned char*)got, sizeof(got)) ==
          layer);
    CHECK(memcmp(got, want, sizeof(got)) == 0);
    remove(path);
    le_engine_destroy(e);
  }
  le_perf_drain_set_volume_free_for_test(-1);
}

/* An engine that goes, or takes another device, while a capture still
 * converts a layer of it. */
static void test_own_rate_closed_during_capture(void) {
  printf("test_own_rate_closed_during_capture\n");
  for (int close = 0; close < 2; ++close) {
    own_pair p = own_pair_make(48000, LE_LOOPER_MODE_FREE);
    own_take t = own_take_of(5, 2, 1);
    t.rate = 192000;
    t.frames = 16000;
    t.len = 4000;
    t.undo = 2;
    own_load(&p, 0, &t);
    own_commit(&p, 0);
    char dir[700];
    own_capture_dir(dir, sizeof(dir), "closed");
    CHECK(perf_arm_dir(p.own, dir) == LE_OK);
    drain(p.own);
    CHECK(le_engine_undo(p.own, 0) == LE_OK);
    CHECK(le_engine_play(p.own, 0) == LE_OK);
    drain(p.own);
    CHECK(le_engine_undo(p.own, 0) == LE_OK);
    if (close) {
      CHECK(le_engine_configure(p.own, 44100, 1, 1, 1000) == LE_OK);
      CHECK(p.own->own_count[0] == 0);
    }
    own_pair_free(&p);
  }
}

/* ---- random presses ---- */

/* How many runs of them; a longer search defines more. */
#ifndef OWN_RATE_RUNS
#define OWN_RATE_RUNS 12
#endif

/* A Record press. A take on an EMPTY track finds silence in what it is written
 * to: closed before it has reached it all, one can play what was there, which is
 * a fault of every loop's, and an image alone had nothing there. */
static int32_t own_press(le_engine* e, int32_t ch, uint32_t revision) {
  le_track* t = &e->tracks[ch];
  const int empty = le_effective_state(t) == LE_TRACK_EMPTY;
  const int32_t rc = own_record(e, ch, revision);
  if (!empty || rc != LE_OK) return rc;
  const int32_t live = load_i32(&t->lanes[0].a_live);
  for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
    float* buf[1 + LE_HEARD_PLANES];
    const int n = le_lane_slot_buffers(e, ch, l, live, buf);
    for (int b = 0; b < n; ++b) {
      memset(buf[b], 0, (size_t)t->lanes[l].pool_cap[live] * sizeof(float));
    }
  }
  return rc;
}

/* What a player may press, in any order and at any distance, on two tracks of
 * images at their own rates. */
static void own_presses(uint32_t seed) {
  uint64_t id;
  const int force = le_test_trk_jobs_force;
  if (seed % 4 == 3) le_test_trk_jobs_force = 1; /* its effect as a job */
  const int k = (int)(seed % OWN_RATES);
  static const int32_t modes[] = {LE_LOOPER_MODE_FREE,  LE_LOOPER_MODE_FREE,
                                  LE_LOOPER_MODE_MULTI, LE_LOOPER_MODE_SYNC,
                                  LE_LOOPER_MODE_SONG,  LE_LOOPER_MODE_BAND};
  const uint32_t pick = own_hash(seed ^ 0x5eedu); /* the settings */
  const int32_t mode = modes[pick % 6];
  const int one_clock = mode == LE_LOOPER_MODE_MULTI ||
                        mode == LE_LOOPER_MODE_SYNC || mode == LE_LOOPER_MODE_BAND;
  own_pair p = own_pair_make(own_rates[k][1], mode);
  p.block = seed % 3 == 0 ? 256 : seed % 3 == 1 ? 64 : 37;
  own_take t = own_take_of(k, 2, seed % 4);
  t.frames = 30 + (int32_t)(own_hash(seed) % (uint32_t)t.frames);
  t.len = 2 * (int32_t)((double)t.frames * own_rates[k][1] / t.rate / 2 + 0.5);
  t.undo = (int32_t)(seed % 5);
  t.redo = (int32_t)(seed % 3);
  own_load(&p, 0, &t);
  t.rate = own_rates[(k + 1) % OWN_RATES][0]; /* one of another rate */
  t.lanes = 1;
  own_load(&p, 1, &t);
  own_commit(&p, one_clock ? t.len : 0);
  OWN_OK(&p, le_engine_set_fx_cache_cap(e, 0)); /* prints land when they do */
  OWN_OK(&p, le_engine_set_rec_dub(e, (seed >> 1) & 1));
  const int32_t late = (int32_t)(pick >> 8) % 1200 - 600;
  OWN_OK(&p, le_engine_set_record_offset(e, late > 0 ? late : 0));
  if ((pick >> 20) % 5 == 0) OWN_OK(&p, timing_gate(e, 1)); /* presses wait */
  if ((pick >> 23) % 3 == 0) { /* what is overdubbed is heard with an effect */
    OWN_OK(&p, le_engine_set_monitor_input(e, 0, 1));
    OWN_OK(&p, le_engine_set_monitor_input_output(e, 0, 0x3));
    OWN_OK(&p, le_engine_set_monitor_input_fx(e, 0, 0, LE_FX_DRIVE));
    OWN_OK(&p, le_engine_set_monitor_input_fx_count(e, 0, 1));
  }
  if (seed & 1) {
    OWN_OK(&p, le_engine_set_lane_fx_count(e, 0, 0, 1, 1));
    OWN_OK(&p, le_engine_set_lane_fx(e, 0, 0, 0, LE_FX_DELAY));
  }
  OWN_OK(&p, le_engine_play(e, 0));
  uint32_t revision = 0;
  /* Every run draws from a stretch of the generator's cycle of its own. */
  uint32_t r = own_hash(seed * 2654435761u);
#define OWN_RANDOM(n) \
  ((int32_t)(own_hash(r = r * 1664525u + 1013904223u) % (uint32_t)(n)))
  for (int press = 0; press < 60; ++press) {
    const int32_t ch = OWN_RANDOM(5) == 0;
    switch (OWN_RANDOM(22)) {
      case 0:
        OWN_BOTH(&p, le_engine_play(e, ch));
        break;
      case 1:
        OWN_BOTH(&p, le_engine_stop_track(e, ch));
        break;
      case 2:
      case 3:
        OWN_BOTH(&p, le_engine_undo(e, ch));
        break;
      case 4:
      case 5:
        OWN_BOTH(&p, le_engine_redo(e, ch));
        break;
      case 6:
        OWN_BOTH(&p, le_engine_peel(e, ch));
        break;
      case 7:
        OWN_BOTH(&p, le_engine_clear_undoable(e, ch));
        break;
      case 8:
        OWN_BOTH(&p, le_engine_toggle_reverse(e, ch, &id));
        break;
      case 9: {
        const int32_t f = OWN_RANDOM(5);
        OWN_BOTH(&p, le_engine_set_speed(e, f == 4 ? 1 : 1 << f,
                                         f == 4 ? 2 : 1, &id));
        break;
      }
      case 10: {
        const int32_t edit = OWN_RANDOM(3);
        if (load_i32(&p.own->tracks[ch].lanes[0].a_len) > OWN_CAP / 4) break;
        OWN_BOTH(&p, le_engine_edit_length(e, ch, edit, &id));
        break;
      }
      case 11: {
        const int32_t l = OWN_RANDOM(2);
        if (le_effective_state(&p.own->tracks[ch]) == LE_TRACK_EMPTY) break;
        OWN_BOTH(&p, le_engine_heard_attach(e, ch, l));
        break;
      }
      case 12: {
        const int32_t lanes = 1 + OWN_RANDOM(4);
        OWN_BOTH(&p, le_engine_set_lane_count(e, ch, lanes));
        break;
      }
      case 13: {
        const float keep = 0.25f * (float)(1 + OWN_RANDOM(4));
        OWN_BOTH(&p, le_engine_set_overdub_feedback(e, keep));
        break;
      }
      case 14: {
        /* The device goes, and its loops are kept as they are. */
        if (OWN_RANDOM(3)) break;
        int32_t kept[2] = {-1, -1}, gone[2] = {-1, -1};
        OWN_BOTH(&p, le_engine_reopen_configured(e, own_rates[k][1], 1, 2, OWN_CAP,
                                                 &kept[e == p.own],
                                                 &gone[e == p.own]));
        CHECK(kept[0] == kept[1] && gone[0] == gone[1]);
        break;
      }
      case 15:
        OWN_BOTH(&p, le_engine_play_aligned(e, ch));
        break;
      case 16: {
        const int32_t when = OWN_RANDOM(3); /* now, at the end, faded out */
        const int32_t all = OWN_RANDOM(4) == 0;
        OWN_BOTH(&p, le_engine_stop_track_when(e, ch, when, 0.05f, all));
        break;
      }
      default: {
        const uint32_t with = OWN_RANDOM(3) ? ++revision : 0;
        /* A take replaces the image once the block that emptied the track is
         * done (#1146), where the twin's buffer stays in use. */
        if (le_effective_state(&p.own->tracks[ch]) == LE_TRACK_EMPTY) {
          own_run(&p, 1);
        }
        OWN_BOTH(&p, own_press(e, ch, with));
        break;
      }
    }
    const int32_t gap = OWN_RANDOM(3);
    const int32_t n = gap == 0   ? OWN_RANDOM(3) * p.block
                      : gap == 1 ? OWN_RANDOM(600)
                                 : OWN_RANDOM(3 * t.len);
    const int before = g_failures;
    (void)own_run_at(&p, n, 0.2f, 1, __LINE__);
    own_same_state(&p);
    if (OWN_RANDOM(4) == 0) (void)own_same_images_at(&p, ch, __LINE__);
    if (g_failures != before) {
      printf("  seed %u, press %d\n", seed, press);
      break;
    }
  }
#undef OWN_RANDOM
  own_pair_free(&p);
  le_test_trk_jobs_force = force;
}

static void test_own_rate_random_presses(void) {
  printf("test_own_rate_random_presses\n");
  for (uint32_t seed = 1; seed <= OWN_RATE_RUNS; ++seed) own_presses(seed);
}
