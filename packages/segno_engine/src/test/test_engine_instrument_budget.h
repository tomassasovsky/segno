/* SEG-341: the notes of the instruments fit the time they are given. Included
 * from test_engine_core.c after test_engine_note_voices.h.
 *
 * The clock is the engine's test clock: its time is the work done, each voice
 * of an instrument at a cost the test sets, so the machine's speed does not
 * matter. */
#include "../core/instrument_budget.h"

typedef struct bud_voices {
  const le_inst_device* dv;
  const void* d;
  float ns; /* one voice, a frame */
} bud_voices;

typedef struct bud {
  le_engine* e;
  uint64_t t;
  uint64_t read;  /* what a reading costs */
  float times;    /* an odd block: this many times the work */
  float patch;    /* a patch voice, ns a frame */
  float block;    /* the notes' work in this block, ns */
  bud_voices of[16];
  int32_t n;
  int32_t frames; /* the block bud_run plays */
} bud;

static uint64_t bud_now(void* ctx) {
  bud* b = (bud*)ctx;
  const le_voice_timer* t = &b->e->inst_budget->timer;
  b->t += b->read;
  if (t->timed == NULL) return b->t;
  float ns = 0.0f;
  if (t->timed == b->e->synth) {
    const le_synth* s = b->e->synth;
    ns = b->patch * (float)(le_synth_active(s, -1) + le_synth_fading(s));
  }
  for (int32_t i = 0; i < b->n; ++i) {
    const bud_voices* v = &b->of[i];
    if (v->d == t->timed) ns += v->ns * (float)(v->dv->voices_kept(v->d) + v->dv->fading(v->d));
  }
  b->block += ns * (float)t->frames;
  b->t += (uint64_t)(ns * b->times * (float)t->frames);
  return b->t;
}

static void bud_begin(bud* b, int32_t frames) {
  memset(b, 0, sizeof(*b));
  b->e = ins_engine(INS_SR);
  b->times = 1.0f;
  b->frames = frames;
  le_engine_set_now_fn_for_test(b->e, bud_now, b);
}

/* The dearest block of the next `blocks`, in ns a frame. */
static float bud_run(bud* b, int32_t blocks) {
  float most = 0.0f;
  for (int32_t i = 0; i < blocks; ++i) {
    b->block = 0.0f;
    ins_pump(b->e, b->frames, b->frames, NULL);
    most = fmaxf(most, b->block / (float)b->frames);
  }
  return most;
}

/* `slot` plays `device`, one voice of it at `ns` a frame. */
static void bud_device(bud* b, int32_t slot, int32_t device, float ns) {
  ins_device_samples(b->e, slot, device);
  CHECK(le_engine_set_instrument_device(b->e, slot, device, NULL) == LE_OK);
  b->of[b->n++] = (bud_voices){le_inst_device_find(device), le_instruments_device(b->e, device, slot), ns};
}

/* `slot` plays a rack of `n` Drifts, the first at `ns` a voice, each next one
 * at twice that. `drum`: a drum rack, a pad each from key 40 up. `arp`: the first
 * plays an arpeggio. */
static void bud_rack(bud* b, int32_t slot, int32_t n, int drum, int arp, float ns) {
  CHECK(le_engine_begin_instrument_rack(b->e, slot) == LE_OK);
  for (int32_t i = 0; i < n; ++i) {
    le_inst_chain c = ins_chain(-1, LE_INST_DEVICE_DRIFT);
    if (drum) {
      c.pad_note = 40 + i;
      c.play_note = 60;
    }
    const int32_t at = le_engine_add_rack_chain(b->e, slot, &c, NULL);
    CHECK(at >= 0);
    if (arp && i == 0) {
      const float v[LE_NFX_ARP_PARAMS] = {[LE_NFX_ARP_TIME] = 50, [LE_NFX_ARP_GATE] = 50,
                                          [LE_NFX_ARP_DISTANCE] = 12, [LE_NFX_ARP_DECAY] = 1000};
      const int32_t kind = LE_NOTE_FX_ARPEGGIATOR;
      CHECK(le_engine_set_rack_chain_note_effects(b->e, slot, at, &kind, 1, v) == LE_OK);
    }
    le_rack* r = le_instruments_device(b->e, LE_INST_DEVICE_RACK, slot);
    b->of[b->n++] = (bud_voices){le_inst_device_find(LE_INST_DEVICE_DRIFT),
                                 le_rack_chain_device(r, at, LE_INST_DEVICE_DRIFT), ns * (float)(1 << i)};
  }
  CHECK(le_engine_commit_instrument_rack(b->e, slot) == LE_OK);
  CHECK(le_engine_set_instrument_device(b->e, slot, LE_INST_DEVICE_RACK, NULL) == LE_OK);
}

/* Nothing waits, and nothing is counted as waiting. */
static int bud_line_empty(const bud* b) {
  static const uint16_t none[LE_BUDGET_KEYS];
  const le_budget* l = b->e->inst_budget;
  return l->count == 0 && l->pedals == 0 && memcmp(l->waiting, none, sizeof(none)) == 0;
}

static void bud_room(bud* b, int32_t room) {
  CHECK(le_engine_set_notes_room(b->e, room) == LE_OK);
  bud_run(b, 4);
}

static void bud_on(bud* b, int32_t slot, uint32_t origin, int32_t note) {
  CHECK(le_engine_instrument_note_on(b->e, slot, origin, note, 100) == LE_OK);
}
static int bud_held(const bud* b, int32_t i, uint32_t origin) {
  return b->of[i].dv->held(b->of[i].d, ins_origin(origin));
}
static int32_t bud_kept(const bud* b, int32_t i) { return b->of[i].dv->voices_kept(b->of[i].d); }

/* Whatever plays, one note at a time and chords of 8, the notes never take
 * more than the room, and use most of it. */
static void test_budget_notes_fit_the_room(void) {
  printf("test_budget_notes_fit_the_room\n");
  for (int32_t frames = 32; frames <= 256; frames *= 8) {
    for (int32_t kind = 0; kind < 4; ++kind) {
      bud b;
      bud_begin(&b, frames);
      if (kind == 0) bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 600.0f);
      if (kind == 1) {
        bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 300.0f);
        bud_device(&b, 1, LE_INST_DEVICE_TENSION, 600.0f);
      }
      if (kind == 2) bud_rack(&b, 0, 2, 0, 0, 200.0f);
      if (kind == 3) bud_rack(&b, 0, 4, 1, 0, 150.0f);
      bud_room(&b, 5000);
      float most = 0.0f;
      for (uint32_t i = 0; i < 16; ++i) {
        bud_on(&b, kind == 1 ? (int32_t)(i % 2) : 0, i + 1, 40 + (int32_t)(kind == 3 ? i % 4 : i));
        most = fmaxf(most, bud_run(&b, 40));
      }
      for (uint32_t i = 0; i < 8; ++i) {
        bud_on(&b, kind == 1 ? (int32_t)(i % 2) : 0, 100 + i, 60 - (int32_t)(kind == 3 ? 20 - i % 4 : i));
      }
      most = fmaxf(most, bud_run(&b, 60));
      if (most > 5000.0f || most < 3000.0f) printf("  kind %d, %d frames: %.0f\n", kind, frames, most);
      CHECK(most <= 5000.0f && most >= 3000.0f);
      le_engine_destroy(b.e);
    }
  }
}

/* The oldest goes first, whatever plays it: one let go, then one held. */
static void test_budget_fades_the_oldest(void) {
  printf("test_budget_fades_the_oldest\n");
  bud b;
  bud_begin(&b, 32);
  bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 1000.0f);
  bud_device(&b, 1, LE_INST_DEVICE_DRIFT, 1000.0f);
  CHECK(le_engine_set_instrument(b.e, 2, le_synth_patch_find("pad"), NULL) == LE_OK);
  b.patch = 1000.0f;
  bud_room(&b, 4500);
  const le_synth* s = b.e->synth;
  for (uint32_t i = 0; i < 4; ++i) {
    bud_on(&b, (int32_t)(i + 2) % 3, i + 1, 50 + (int32_t)i); /* the patch, 0, 1, the patch */
    bud_run(&b, 30);
  }
  CHECK(le_synth_active(s, 2) == 2 && bud_held(&b, 0, 2) && bud_held(&b, 1, 3));
  bud_on(&b, 0, 5, 60); /* the oldest is the patch's first */
  bud_run(&b, 60);
  CHECK(le_synth_active(s, 2) == 1 && bud_held(&b, 0, 2) && bud_held(&b, 1, 3));
  /* let go, 5 gives way before 2, which is older and held */
  CHECK(le_engine_instrument_sustain(b.e, 0, 77, 1) == LE_OK);
  bud_run(&b, 1);
  CHECK(le_engine_instrument_note_off(b.e, 5) == LE_OK);
  bud_run(&b, 1);
  bud_on(&b, 1, 6, 62);
  bud_run(&b, 60);
  CHECK(bud_held(&b, 0, 2) && bud_held(&b, 1, 3) && bud_held(&b, 1, 6) && bud_kept(&b, 0) == 1);
  /* a smaller room keeps the newest; 0 frames change nothing */
  CHECK(le_engine_set_notes_room(b.e, 1500) == LE_OK);
  ins_pump(b.e, 32, 32, NULL);
  static float none[2];
  le_engine_process(b.e, none, none, 0);
  bud_run(&b, 60);
  CHECK(le_synth_active(s, 2) == 0 && bud_kept(&b, 0) == 0 && bud_held(&b, 1, 6) && bud_kept(&b, 1) == 1);
  le_engine_destroy(b.e);
}

/* A note that does not fit even alone plays, one at a time, and what the
 * others play stays. */
static void test_budget_dear_note_spares_the_others(void) {
  printf("test_budget_dear_note_spares_the_others\n");
  bud b;
  bud_begin(&b, 32);
  bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 500.0f);
  bud_device(&b, 1, LE_INST_DEVICE_WAVETABLE, 6000.0f);
  bud_room(&b, 4000);
  for (uint32_t i = 1; i <= 4; ++i) bud_on(&b, 0, i, 40 + (int32_t)i);
  bud_run(&b, 60);
  for (uint32_t i = 5; i <= 7; ++i) {
    bud_on(&b, 1, i, 60 + (int32_t)i);
    bud_run(&b, 60);
    CHECK(bud_kept(&b, 0) == 4 && bud_kept(&b, 1) == 1 && bud_held(&b, 1, i));
  }
  le_engine_destroy(b.e);
}

/* Two odd blocks fade nothing; a third makes the sound dear. */
static void test_budget_two_odd_blocks_fade_nothing(void) {
  printf("test_budget_two_odd_blocks_fade_nothing\n");
  bud b;
  bud_begin(&b, 32);
  bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 500.0f);
  bud_room(&b, 4000);
  for (uint32_t i = 1; i <= 6; ++i) bud_on(&b, 0, i, 40 + (int32_t)i);
  bud_run(&b, 60);
  CHECK(bud_kept(&b, 0) == 6);
  b.times = 100.0f;
  bud_run(&b, 2);
  b.times = 1.0f;
  bud_run(&b, 40);
  CHECK(bud_kept(&b, 0) == 6);
  b.times = 100.0f;
  bud_run(&b, 4);
  CHECK(bud_kept(&b, 0) == 1);
  le_engine_destroy(b.e);
}

/* A chord of 8 on a sound nothing is known of, light or heavy, beside a pad:
 * where all fits, all of it plays and the pad stays, also when the first
 * measurements are 100 times too high. No note waits longer than 10 ms and
 * its turn. */
static void test_budget_first_chord_is_complete(void) {
  printf("test_budget_first_chord_is_complete\n");
  static const int32_t last[5] = {320, 448, 512, 256, 512}; /* the last note, frames late */
  for (int32_t c = 0; c < 5 * 3 * 3; ++c) {
    const int32_t frames = 32 << (c % 5), odd = c / 15;
    const float ns = (float[]){200.0f, 600.0f, 1500.0f}[c / 5 % 3];
    bud b;
    bud_begin(&b, frames);
    bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 500.0f);
    bud_device(&b, 1, LE_INST_DEVICE_DRIFT, ns);
    bud_room(&b, (int32_t)(8.5f * ns) + 2000);
    for (uint32_t i = 1; i <= 4; ++i) bud_on(&b, 0, i, 40 + (int32_t)i);
    bud_run(&b, 1280 / frames + 20);
    for (uint32_t i = 11; i <= 18; ++i) bud_on(&b, 1, i, 50 + (int32_t)i);
    int32_t late = -1;
    float most = 0.0f;
    for (int32_t i = 0; i < 1024 / frames + 20; ++i) {
      b.times = i >= 1 && i <= odd ? 100.0f : 1.0f; /* i 0 holds the start */
      most = fmaxf(most, bud_run(&b, 1));
      if (late < 0 && bud_held(&b, 1, 18)) late = i * frames;
    }
    int32_t held = 0;
    for (uint32_t i = 11; i <= 18; ++i) held += bud_held(&b, 1, i);
    const int ok = held == 8 && bud_kept(&b, 0) == 4 && late == last[c % 5] && most <= 8.5f * ns + 2000.0f;
    if (!ok) printf("  %d frames, %.0f ns, %d odd: %d of 8, pad %d, late %d, %.0f\n", frames, ns, odd, held, bud_kept(&b, 0), late, most);
    CHECK(ok);
    le_engine_destroy(b.e);
  }
}

/* 32 notes at once: the newest that fit play, one started for each 32 frames,
 * and the readings of the clock leave less for them. */
static void test_budget_many_notes_at_once(void) {
  printf("test_budget_many_notes_at_once\n");
  int32_t kept[2];
  for (int32_t dear_clock = 0; dear_clock < 2; ++dear_clock) {
    bud b;
    bud_begin(&b, 32);
    bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 1000.0f);
    bud_room(&b, 4500);
    b.read = dear_clock ? 20000u : 0u;
    for (uint32_t i = 1; i <= 32; ++i) bud_on(&b, 0, i, 40 + (int32_t)i);
    int32_t before = 0;
    for (int32_t i = 0; i < 80; ++i) {
      bud_run(&b, 1);
      int32_t held = 0;
      for (uint32_t k = 1; k <= 32; ++k) held += bud_held(&b, 0, k);
      CHECK(held <= before + 1);
      before = held;
    }
    kept[dear_clock] = bud_kept(&b, 0);
    for (uint32_t k = 1; k <= 32; ++k) CHECK(bud_held(&b, 0, k) == ((int32_t)k > 32 - kept[dear_clock]));
    CHECK(bud_line_empty(&b));
    le_engine_destroy(b.e);
  }
  CHECK(kept[0] == 4 && kept[1] > 0 && kept[1] < 4);
}

/* The line takes any number of presses and releases, and no note sticks. A
 * release whose note does not wait never enters it. */
static void test_budget_full_line_sticks_nothing(void) {
  printf("test_budget_full_line_sticks_nothing\n");
  for (int32_t releases_last = 0; releases_last < 2; ++releases_last) {
    bud b;
    bud_begin(&b, 32);
    bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 500.0f);
    bud_room(&b, 4000);
    const uint32_t n = releases_last ? LE_BUDGET_LINE : 300;
    for (uint32_t i = 0; i < n; ++i) {
      CHECK(le_budget_press(b.e, LE_BUDGET_NOTE, 0, ins_origin(i), 30 + (int32_t)i % 80, 100) == 1);
      if (!releases_last) CHECK(le_budget_release(b.e, LE_BUDGET_NOTE_OFF, -1, ins_origin(i)) == 1);
    }
    CHECK(b.e->inst_budget->count >= LE_BUDGET_LINE - 1);
    for (uint32_t i = 0; releases_last && i < n; ++i) {
      if (!le_budget_release(b.e, LE_BUDGET_NOTE_OFF, -1, ins_origin(i))) le_inst_note_off(b.e, ins_origin(i));
    }
    const int32_t waiting = b.e->inst_budget->count;
    for (int32_t i = 0; i < 128; ++i) { /* a knob on its way down */
      CHECK(le_budget_release(b.e, LE_BUDGET_NOTE_OFF, -1, 77777u) == 0);
      CHECK(le_budget_release(b.e, LE_BUDGET_PEDAL_OFF, -1, 77777u) == 0);
    }
    CHECK(b.e->inst_budget->count == waiting && waiting > 0);
    bud_run(&b, LE_BUDGET_LINE); /* each in its turn */
    for (uint32_t i = 0; i < n; ++i) CHECK(!bud_held(&b, 0, i));
    CHECK(bud_line_empty(&b));
    le_engine_destroy(b.e);
  }
}

/* A note let go while it waits starts, then ends, also while a string nothing
 * can fade rings on. A pedal pressed after that does not hold it. */
static void test_budget_release_waits_for_its_note(void) {
  printf("test_budget_release_waits_for_its_note\n");
  for (int32_t strings = 0; strings < 2; ++strings) {
    bud b;
    bud_begin(&b, 32);
    bud_device(&b, 0, strings ? LE_INST_DEVICE_TENSION : LE_INST_DEVICE_DRIFT, 1500.0f);
    CHECK(le_engine_set_notes_room(b.e, -1) == LE_ERR_INVALID);
    bud_room(&b, 4000);
    const uint64_t before = b.e->inst_clock;
    for (uint32_t i = 1; i <= 3; ++i) bud_on(&b, 0, i, 40 + (int32_t)i);
    CHECK(le_engine_instrument_note_off(b.e, 3) == LE_OK);
    CHECK(le_engine_instrument_sustain(b.e, 0, 77, 1) == LE_OK);
    bud_run(&b, 1);
    CHECK(b.e->inst_clock == before + 1 && b.e->inst_budget->count == 4);
    bud_run(&b, 3000);
    CHECK(b.e->inst_clock == before + 3 && bud_line_empty(&b));
    CHECK(!bud_held(&b, 0, 3) && bud_held(&b, 0, 2));
    if (!strings) CHECK(bud_kept(&b, 0) == (bud_held(&b, 0, 1) != 0) + 1);
    le_engine_destroy(b.e);
  }
}

/* A mono sound takes the voice it plays: legato and glide in a small room are
 * the same to the bit as with none. An arpeggio in a rack keeps its timing. */
static void test_budget_leaves_mono_and_arps_alone(void) {
  printf("test_budget_leaves_mono_and_arps_alone\n");
  enum { N = 24000 };
  static float out[2][N];
  for (int32_t arp = 0; arp < 2; ++arp) {
    for (int32_t small = 0; small < 2; ++small) {
      bud b;
      bud_begin(&b, 32);
      if (arp) {
        bud_rack(&b, 0, 1, 0, 1, 1000.0f);
      } else {
        float v[LE_INST_DEVICE_MAX_PARAMS];
        const le_inst_device* dv = le_inst_device_find(LE_INST_DEVICE_WAVETABLE);
        for (int32_t p = 0; p < dv->params; ++p) v[p] = dv->def(p);
        v[LE_WT_MONO_POLY] = 0.0f;
        CHECK(le_engine_set_instrument_device(b.e, 0, dv->id, v) == LE_OK);
        b.of[b.n++] = (bud_voices){dv, le_instruments_device(b.e, dv->id, 0), 1000.0f};
      }
      bud_room(&b, small ? 4200 : 0);
      if (small && !arp) bud_room(&b, 1200);
      for (uint32_t i = 0; i < 3; ++i) {
        bud_on(&b, 0, i + 1, 50 + 5 * (int32_t)i);
        for (int32_t f = 0; f < N / 3; f += 32) {
          ins_pump(b.e, 32, 32, NULL);
          memcpy(out[small] + (int32_t)i * N / 3 + f, le_instrument_bus(b.e, 0, 0), 32 * sizeof(float));
        }
      }
      le_engine_destroy(b.e);
    }
    CHECK(drift_peak(out[0], N) > 1e-3f);
    CHECK(memcmp(out[0], out[1], sizeof(out[0])) == 0);
  }
}

static void run_instrument_budget_tests(void) {
  test_budget_notes_fit_the_room();
  test_budget_fades_the_oldest();
  test_budget_dear_note_spares_the_others();
  test_budget_two_odd_blocks_fade_nothing();
  test_budget_first_chord_is_complete();
  test_budget_many_notes_at_once();
  test_budget_full_line_sticks_nothing();
  test_budget_release_waits_for_its_note();
  test_budget_leaves_mono_and_arps_alone();
}
