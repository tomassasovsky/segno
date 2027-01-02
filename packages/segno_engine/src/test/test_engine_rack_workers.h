/* SEG-341: the chains of a rack play at the same time, on the callback and the
 * effects workers, and sound as they do one after another. Included from
 * test_engine_core.c after test_engine_rack.h. */

#include <pthread.h>

#include "../core/engine_workers.h"
#include "../core/instrument_budget.h"
#include "rack_every.h"

enum { RKW_N = 32768, RKW_STEP = 512 };

typedef enum rkw_scene { RKW_KIT, RKW_NESTED, RKW_ARP, RKW_EVERY, RKW_SCENES } rkw_scene;
static const char* const kRkwName[RKW_SCENES] = {"kit", "nested racks", "arpeggiator", "every"};

typedef struct rkw_out {
  float l[RKW_N], r[RKW_N]; /* the instrument's */
  uint64_t rounds;
  uint64_t elsewhere; /* jobs the workers ran */
} rkw_out;

static int32_t rkw_chain(le_engine* e, int32_t rack, int32_t pad, int32_t device, int32_t choke,
                         float send0, float send1, int32_t fx) {
  le_inst_chain c = rke_chain(rack, device);
  c.pad_note = pad;
  c.choke = choke;
  c.is_return = device == LE_INST_DEVICE_NONE;
  c.send[0] = send0;
  c.send[1] = send1;
  const int32_t at = rke_add(e, 0, &c);
  if (fx != 0) CHECK(le_engine_set_rack_chain_effects(e, 0, at, &fx, 1, NULL, NULL) == LE_OK);
  return at;
}

/* Eight pads, two of them in a choke group, over two returns. */
static void rkw_kit(le_engine* e) {
  rkw_chain(e, -1, 36, LE_INST_DEVICE_DRUM_SAMPLER, 0, 0.3f, 0.0f, LE_INST_FX_COMPRESSOR);
  rkw_chain(e, -1, 37, LE_INST_DEVICE_IMPULSE, 1, 0.5f, 0.2f, LE_INST_FX_EQ_EIGHT);
  rkw_chain(e, -1, 38, LE_INST_DEVICE_OPERATOR, 1, 0.0f, 0.7f, LE_INST_FX_SATURATOR);
  rkw_chain(e, -1, 39, LE_INST_DEVICE_DRIFT, 0, 0.2f, 0.2f, LE_INST_FX_ECHO);
  rkw_chain(e, -1, 40, LE_INST_DEVICE_COLLISION, 0, 0.0f, 0.0f, LE_INST_FX_CORPUS);
  rkw_chain(e, -1, 41, LE_INST_DEVICE_SAMPLER, 0, 1.0f, 0.0f, 0);
  rkw_chain(e, -1, 42, LE_INST_DEVICE_ANALOG, 0, 0.1f, 0.4f, LE_INST_FX_PHASER);
  rkw_chain(e, -1, 43, LE_INST_DEVICE_TENSION, 0, 0.3f, 0.1f, LE_INST_FX_DRUM_BUSS);
  rkw_chain(e, -1, -1, LE_INST_DEVICE_NONE, 0, 0.0f, 0.5f, LE_INST_FX_REVERB);
  rkw_chain(e, -1, -1, LE_INST_DEVICE_NONE, 0, 0.0f, 0.0f, LE_INST_FX_DELAY);
}

/* Pads that hold racks with returns and chokes of their own, one of them two
 * deep, beside a plain one. */
static void rkw_nested(le_engine* e) {
  for (int32_t p = 0; p < 3; ++p) {
    const int32_t in = rkw_chain(e, -1, 36 + p, LE_INST_DEVICE_RACK, 0, 0.3f, 0.0f,
                                 p == 1 ? LE_INST_FX_GLUE : 0);
    rkw_chain(e, in, -1, LE_INST_DEVICE_TENSION, 0, 0.4f, 0.0f, LE_INST_FX_CHORUS);
    const int32_t deep = rkw_chain(e, in, -1, LE_INST_DEVICE_RACK, 0, 0.2f, 0.0f, 0);
    rkw_chain(e, deep, -1, LE_INST_DEVICE_ANALOG, 0, 0.0f, 0.0f, LE_INST_FX_TUBE);
    rkw_chain(e, deep, -1, LE_INST_DEVICE_MELD, 0, 0.0f, 0.0f, 0);
    rkw_chain(e, in, -1, LE_INST_DEVICE_NONE, 0, 0.0f, 0.0f, LE_INST_FX_DELAY);
  }
  rkw_chain(e, -1, 39, LE_INST_DEVICE_ELECTRIC, 0, 0.5f, 0.0f, LE_INST_FX_AUTO_PAN);
  rkw_chain(e, -1, -1, LE_INST_DEVICE_NONE, 0, 0.0f, 0.0f, LE_INST_FX_REVERB);
}

/* An arpeggio, one inside a rack, and layers beside them on every key, of
 * instruments that number their notes only as they render. */
static void rkw_arps(le_engine* e) {
  rkw_chain(e, -1, -1, LE_INST_DEVICE_TENSION, 0, 0.3f, 0.0f, LE_INST_FX_CHORUS);
  rke_arp(e, 0, rkw_chain(e, -1, -1, LE_INST_DEVICE_ANALOG, 0, 0.3f, 0.0f, LE_INST_FX_ECHO), 50);
  const int32_t in = rkw_chain(e, -1, -1, LE_INST_DEVICE_RACK, 0, 0.2f, 0.0f, LE_INST_FX_PHASER);
  rke_arp(e, 0, rkw_chain(e, in, -1, LE_INST_DEVICE_DRIFT, 0, 0.0f, 0.0f, 0), 50);
  rkw_chain(e, in, -1, LE_INST_DEVICE_MELD, 0, 0.0f, 0.0f, 0);
  rkw_chain(e, -1, -1, LE_INST_DEVICE_ANALOG, 0, 0.0f, 0.0f, LE_INST_FX_AUTO_FILTER);
  /* slow enough to be silent between its keys */
  rke_arp(e, 0, rkw_chain(e, -1, -1, LE_INST_DEVICE_COLLISION, 0, 0.0f, 0.0f, 0), 400);
  rkw_chain(e, -1, -1, LE_INST_DEVICE_NONE, 0, 0.0f, 0.0f, LE_INST_FX_REVERB);
}

static void rkw_rack(le_engine* e, rkw_scene scene) {
  CHECK(le_engine_begin_instrument_rack(e, 0) == LE_OK);
  if (scene == RKW_KIT) rkw_kit(e);
  if (scene == RKW_NESTED) rkw_nested(e);
  if (scene == RKW_ARP) rkw_arps(e);
  for (int32_t i = 0; scene == RKW_EVERY && i < RKE_CHAINS; ++i) rke_every(e, 0, i);
  CHECK(le_engine_commit_instrument_rack(e, 0) == LE_OK);
}

static le_rack* rkw_of(le_engine* e) { return le_instruments_device(e, LE_INST_DEVICE_RACK, 0); }

static void rkw_on(le_engine* e, uint32_t origin, int32_t note, int32_t velocity) {
  CHECK(le_engine_instrument_note_on(e, 0, origin, note, velocity) == LE_OK);
}

/* What the player does before step `t`. */
static void rkw_play(le_engine* e, rkw_scene scene, int32_t t) {
  if (scene == RKW_KIT || scene == RKW_NESTED) {
    const int32_t pads = scene == RKW_KIT ? 8 : 4;
    if (t % 3 == 0) rkw_on(e, 1 + (uint32_t)(t % 8), 36 + t / 3 % pads, 60 + t);
    if (t % 8 == 0) { /* a few at once, 37 and 38 of one choke group */
      for (int32_t p = 0; p < 4; ++p) rkw_on(e, 20 + (uint32_t)p, 36 + p, 100);
    }
  } else {
    if (t == 0) { /* a chord: each layer starts several notes */
      for (int32_t k = 0; k < 3; ++k) rkw_on(e, 1 + (uint32_t)k, 60 + 4 * k, 100);
    }
    if (t == 12) rkw_on(e, 9, 60, 70);
    if (t == 30) CHECK(le_engine_instrument_note_off(e, 2) == LE_OK);
  }
  if (t % 5 == 2) { /* a wheel and a pressure, turned all the time */
    le_rack_expression(rkw_of(e), LE_SYNTH_MOD, (float)(t % 11) / 11.0f);
    le_rack_expression(rkw_of(e), LE_SYNTH_PRESSURE, (float)(t % 7) / 7.0f);
  }
  /* the limiter takes the oldest notes, one a step */
  if (t >= 16 && t < 28) le_rack_fade_oldest(rkw_of(e), 0);
  if (t == 40) rkw_rack(e, scene); /* a knob of the sound: the rack is handed over anew */
  if (t == 44) rkw_on(e, 30, scene == RKW_KIT || scene == RKW_NESTED ? 36 : 60, 110);
}

static void rkw_run(rkw_scene scene, int32_t workers, int32_t frames, rkw_out* out) {
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_fx_workers(e, workers, NULL) == LE_OK);
  rkw_rack(e, scene);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  for (int32_t t = 0; t < RKW_N / RKW_STEP; ++t) {
    rkw_play(e, scene, t);
    drift_run(e, RKW_STEP, frames, 0, out->l + t * RKW_STEP, out->r + t * RKW_STEP);
  }
  le_fx_workers_telemetry tm;
  le_engine_get_fx_workers_telemetry(e, &tm);
  CHECK(tm.running == workers);
  out->rounds = atomic_load(&e->inst_round_tm.a_rounds);
  out->elsewhere = 0;
  for (int32_t w = 0; w < workers; ++w) out->elsewhere += tm.worker[w].jobs;
  le_engine_destroy(e);
}

/* Bit for bit what it is without workers, at every block size. */
static void test_rack_workers_sound_the_same(void) {
  printf("test_rack_workers_sound_the_same\n");
  static rkw_out ref, got;
  for (int32_t scene = 0; scene < RKW_SCENES; ++scene) {
    uint64_t elsewhere = 0;
    for (int32_t frames = 32; frames <= 512; frames *= 2) {
      rkw_run((rkw_scene)scene, 0, frames, &ref);
      CHECK(ref.rounds == 0);
      float peak = 0.0f;
      for (int32_t i = 0; i < RKW_N; ++i) peak = fmaxf(peak, fabsf(ref.l[i]));
      CHECK(peak > 0.05f);
      for (int32_t w = 1; w <= LE_FX_WORKERS_MAX; ++w) {
        rkw_run((rkw_scene)scene, w, frames, &got);
        int32_t at = 0;
        while (at < RKW_N && memcmp(&ref.l[at], &got.l[at], sizeof(float)) == 0 &&
               memcmp(&ref.r[at], &got.r[at], sizeof(float)) == 0) {
          ++at;
        }
        if (at < RKW_N) {
          printf("  %s, %d workers, %d frames: differs from frame %d\n", kRkwName[scene], (int)w,
                 (int)frames, (int)at);
        }
        CHECK(at == RKW_N);
        CHECK(got.rounds > 0);
        elsewhere += got.elsewhere;
      }
    }
#if LE_CALLBACK_TELEMETRY /* counts the workers' jobs */
    CHECK(elsewhere > 0);
#endif
  }
}

/* One chain awake is no round: it would only wait for a worker. */
static void test_rack_workers_one_chain_is_no_round(void) {
  printf("test_rack_workers_one_chain_is_no_round\n");
  le_engine* e = ins_engine(INS_SR);
  CHECK(le_engine_set_fx_workers(e, 2, NULL) == LE_OK);
  rkw_rack(e, RKW_KIT);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  rkw_on(e, 1, 36, 100);
  ins_pump(e, 4800, 64, NULL);
  CHECK(atomic_load(&e->inst_round_tm.a_rounds) == 0);
  rkw_on(e, 2, 39, 100);
  ins_pump(e, 64, 64, NULL);
  CHECK(atomic_load(&e->inst_round_tm.a_rounds) == 1);
  le_engine_destroy(e);
}

/* ---- jobs on a thread of the test's ---- */

typedef struct rkw_jobs {
  void (*job)(void*, uint32_t);
  void* arg;
  uint32_t jobs;
  uint32_t here;  /* how many of them the calling thread plays */
  size_t deepest; /* the most of the other's stack that was used */
} rkw_jobs;

/* A clock of each thread's own: a tick a reading, and the wait for the jobs. */
static _Thread_local uint64_t t_rkw_ticks;
static uint64_t rkw_now(void* ctx) {
  (void)ctx;
  return ++t_rkw_ticks;
}

/* Plays the jobs that are left. */
static void* rkw_thread(void* arg) {
  const rkw_jobs* w = (const rkw_jobs*)arg;
  for (uint32_t k = w->here; k < w->jobs; ++k) w->job(w->arg, k);
  return NULL;
}

/* Plays `here` jobs on this thread, the others on a thread with a worker's
 * stack, and then waits long. The stack is the test's own memory, painted from
 * end to end before the thread has it: whatever lost its paint was used, by the
 * system's record of the thread at its top too. */
static void rkw_elsewhere(void* ctx, void (*job)(void*, uint32_t), void* arg, uint32_t jobs) {
  static _Alignas(65536) unsigned char stack[LE_FX_WORKER_STACK_BYTES];
  rkw_jobs* w = (rkw_jobs*)ctx;
  w->job = job;
  w->arg = arg;
  w->jobs = jobs;
  memset(stack, 0xA5, sizeof(stack));
  pthread_attr_t attr;
  pthread_t t;
  pthread_attr_init(&attr);
  CHECK(pthread_attr_setstack(&attr, stack, sizeof(stack)) == 0);
  CHECK(pthread_create(&t, &attr, rkw_thread, w) == 0);
  for (uint32_t k = 0; k < w->here; ++k) job(arg, k);
  pthread_join(t, NULL);
  pthread_attr_destroy(&attr);
  size_t unused = 0;
  while (unused < sizeof(stack) && stack[unused] == 0xA5) ++unused;
  if (sizeof(stack) - unused > w->deepest) w->deepest = sizeof(stack) - unused;
  t_rkw_ticks += 1000000;
}

/* Every device and effect takes less than half of a worker's stack. */
static void test_rack_workers_stack_is_enough(void) {
  printf("test_rack_workers_stack_is_enough\n");
  le_engine* e = ins_engine(INS_SR);
  rkw_rack(e, RKW_EVERY);
  CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
  rkw_on(e, 1, 60, 100);
  ins_pump(e, 32, 32, NULL);
  static float l[256], r[256];
  rkw_jobs w = {0};
  le_rack_set_jobs(rkw_of(e), rkw_elsewhere, &w);
  for (int32_t i = 0; i < 400; ++i) le_rack_render(rkw_of(e), l, r, 256);
  printf("  %zu KB of %zu used\n", w.deepest >> 10, LE_FX_WORKER_STACK_BYTES >> 10);
  CHECK(w.deepest > 8192 && w.deepest < LE_FX_WORKER_STACK_BYTES / 2);
  le_engine_destroy(e);
}

/* The limiter hears what the chains take on every thread together and a
 * hand-over for each round, and not what this one waits. */
static void test_rack_workers_limiter_counts_the_sum(void) {
  printf("test_rack_workers_limiter_counts_the_sum\n");
  static float l[256], r[256];
  int64_t voices[2], all[2];
  for (int32_t apart = 0; apart < 2; ++apart) {
    le_engine* e = ins_engine(INS_SR);
    rkw_rack(e, RKW_ARP);
    CHECK(le_engine_set_instrument_device(e, 0, LE_INST_DEVICE_RACK, NULL) == LE_OK);
    rkw_on(e, 1, 60, 100);
    ins_pump(e, 32, 32, NULL);
    rkw_jobs w = {.here = 2};
    le_voice_timer t = {.now = rkw_now};
    le_rack* rack = rkw_of(e);
    le_rack_set_timer(rack, &t);
    le_rack_set_jobs(rack, apart ? rkw_elsewhere : NULL, &w);
    const uint64_t from = rkw_now(NULL);
    for (int32_t i = 0; i < 20; ++i) le_rack_render(rack, l, r, 32);
    all[apart] = (int64_t)(rkw_now(NULL) - from) + t.apart;
    voices[apart] = (int64_t)t.ns;
    le_rack_set_timer(rack, NULL);
    le_engine_destroy(e);
  }
  CHECK(voices[0] > 0 && voices[1] == voices[0]);
  /* beside it a reading for each of five jobs, and one for the round */
  printf("  %lld ticks, apart %lld\n", (long long)all[0], (long long)all[1]);
  const int64_t more = all[1] - all[0] - 20 * LE_RACK_HANDOFF_NS;
  CHECK(more >= 0 && more <= 20 * (5 + 1));
}

static void run_rack_workers_tests(void) {
  test_rack_workers_sound_the_same();
  test_rack_workers_one_chain_is_no_round();
  test_rack_workers_stack_is_enough();
  test_rack_workers_limiter_counts_the_sum();
}
