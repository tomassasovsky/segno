/* bench_instruments.c — the #1197 Part 1 CPU spike (instrument voices).
 *
 * Standalone harness built by bench_instruments.sh against the real engine
 * sources and the instrument voice TUs (synth_voice.c, synth_patch.c). NOT
 * part of the test gate; the native-tests CI job smoke-runs it and
 * native-bench-arm64 asserts the proxy thresholds. Numbers and verdicts live
 * in docs/plan/2026-10-06-instruments-spike-findings.md.
 *
 * Every timed figure is one le_synth_render call of --period frames (the
 * callback's share of the work), per period, at --rate:
 *   patches   each of the 19 patches at 8 voices, over --patch-seconds; the
 *             costliest (highest mean) is the patch the pool scenarios use.
 *             Drum hits end by themselves, so their voices are re-struck
 *             every period to keep 8 sounding (a continuous roll).
 *   voices    the costliest patch, then a mixed set (eight instruments, one
 *             per family plus a pad, voices spread across them), at 8, 16,
 *             32 and 64 voices of a 64-voice pool, over --seconds.
 *   burst     32 note-ons plus the render of the block they land in, timed
 *             together, repeated: on an idle pool, and on a full 32-voice
 *             pool (32 steals, 32 fades).
 *   engine    le_engine_process with 8 tracks x 8 lanes PLAYING (the
 *             pitch/time baseline), alone and with 32 held voices of the
 *             costliest melodic patch in instrument slot 0, rendered inside
 *             the callback (informational).
 *   joint     the whole worst case in one period, judged on its tail: the
 *             8 x 8 baseline with eight live inputs monitored through one
 *             reverb each, the pitch/time read head at 8x over the 64 lanes
 *             (the Speed work its plan adds to the mixer), and 32 held
 *             voices of the costliest melodic patch inside the callback,
 *             plus dense MIDI (#1197 Part 2c): before every period, 4
 *             messages on each of the 8 ports and 8 control note-offs,
 *             about 6000 messages a second per port, six times what a DIN
 *             port can carry. Run three ways: without instruments or MIDI
 *             (the base), as described, and with a ring-full burst in
 *             every period (255 messages on every port and 256 control
 *             note-offs). The last two again with a Harmonizer that sings on
 *             MIDI's chord (SEG-85), where the burst's notes keep changing
 *             the chord. Reported with p99.9 and the count of periods over
 *             the budget ("late").
 *   routing   8 instruments, one per port, each with 32 remaps: 24 note
 *             remaps on channel 16 that nothing matches and 8 CC 20 remaps,
 *             one per port, at the end of the list. The messages are Note
 *             Ons above every range, Note Offs, CC 7 and CC 20 at 0: CC 20
 *             is admitted by the remap index on every port and scans every
 *             instrument's remaps to the end (the heavy path), and none of
 *             them changes the voice load.
 *
 * Scheduling: SCHED_FIFO (BENCH_RT_PRIO, below the app's audio thread) around
 * the timed loops only. Thresholds (--assert): the Pi 5 set, refused on
 * anything but a Cortex-A76 unless --proxy, which asserts the arm64 CI proxy
 * set (p50 at half the Pi percentages). --smoke: short runs, no assertions.
 *
 * The proxy gates what this plan adds to the joint period (plan D2, "the
 * proxy gate"): the instruments' share (with dense MIDI, minus the base)
 * and the burst's increment, with and without a Harmonizer on MIDI (each
 * against its own dense run), not the total, which is mostly the looper, the
 * monitors and the read head and moves with every change on master on a runner
 * that is not the appliance. The total is printed for reference; the Pi set
 * gates it.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <sys/sysctl.h>
#endif
#if defined(__linux__)
#include <sys/syscall.h>
#endif

#include "engine_private.h"
#include "engine_read_head.h"
#include "le_midi_port.h"
#include "segno_engine_api.h"
#include "drift_voice.h"
#include "instrument_devices.h"
#include "operator_voice.h"
#include "synth_voice.h"

#include "bench_common.h"

static void usage(void) {
  fprintf(stderr,
          "bench_instruments [--smoke] [--seconds N] [--patch-seconds N] "
          "[--loop-seconds N] [--rate HZ] [--period FRAMES] [--budget-us N] "
          "[--assert] [--proxy]\n");
}

static le_synth g_synth;
static float g_bus_store[LE_SYNTH_MAX_INSTRUMENTS][8192];
static float* g_bus[LE_SYNTH_MAX_INSTRUMENTS];

static const int32_t k_drum_notes[] = {35, 36, 38, 39, 40, 42, 44};

/* Keeps `target` voices sounding on `inst`, striking new notes as needed. */
static void keep_voices(le_synth* s, int32_t inst, int32_t target,
                        uint32_t* origin) {
  const int drums =
      le_synth_patch_at(s->inst[inst].patch)->family == LE_SYNTH_DRUMS;
  int guard = 0;
  while (le_synth_active(s, inst) < target && guard++ < 2 * target) {
    const uint32_t o = ++*origin;
    const int32_t note = drums ? k_drum_notes[o % 7] : 48 + (int32_t)(o * 5 % 37);
    le_synth_note_on(s, inst, o, note, 100);
  }
}

typedef struct {
  int32_t patches[LE_SYNTH_MAX_INSTRUMENTS];
  int32_t n_inst;
} voice_set;

/* Times one le_synth_render per period with `voices` spread over the set. */
static stats run_voices(const bench_opts* o, const voice_set* set,
                        int32_t voices, int32_t pool, double seconds) {
  le_synth_init(&g_synth, o->rate, pool, 1);
  for (int32_t i = 0; i < set->n_inst; ++i) {
    le_synth_set_instrument(&g_synth, i, set->patches[i]);
  }
  uint32_t origin = 0;
  int32_t per[LE_SYNTH_MAX_INSTRUMENTS] = {0};
  for (int32_t v = 0; v < voices; ++v) per[v % set->n_inst]++;
  for (int32_t i = 0; i < set->n_inst; ++i) keep_voices(&g_synth, i, per[i], &origin);
  for (int k = 0; k < 50; ++k) {
    le_synth_render(&g_synth, g_bus, LE_SYNTH_MAX_INSTRUMENTS, o->period);
  }
  const size_t periods = (size_t)(seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * (periods ? periods : 1));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    for (int32_t i = 0; i < set->n_inst; ++i) keep_voices(&g_synth, i, per[i], &origin);
    le_synth_render(&g_synth, g_bus, LE_SYNTH_MAX_INSTRUMENTS, o->period);
    t[k] = now_us() - a;
  }
  rt_leave();
  const stats s = stats_of(t, periods);
  free(t);
  return s;
}

/* SEG-109: one Drift slot holding `voices` voices in `mode` (Poly 0, Unison
 * 3), timed one le_drift_render per period. Informational: the console's
 * numbers set the device's default voice limit. */
static le_drift g_drift;
static float g_drift_l[8192], g_drift_r[8192];

static stats run_drift(const bench_opts* o, int32_t mode, int32_t voices,
                       double seconds) {
  le_drift_init(&g_drift, o->rate);
  float v[LE_DRIFT_PARAMS];
  for (int p = 0; p < LE_DRIFT_PARAMS; ++p) v[p] = le_drift_default(p);
  v[LE_DRIFT_VOICE_MODE] = (float)mode;
  v[LE_DRIFT_VOICE_COUNT] = 4.0f; /* 32 */
  v[LE_DRIFT_ENV1_SUSTAIN] = 1.0f;
  v[LE_DRIFT_NOISE_ON] = 1.0f; /* every block of the voice runs */
  v[LE_DRIFT_FILTER_TYPE] = 1.0f; /* filter II, the heavier of the two */
  v[LE_DRIFT_NOISE_GAIN] = 0.2f;
  v[LE_DRIFT_LFO_AMOUNT] = 1.0f;
  v[LE_DRIFT_FILTER_MOD_AMOUNT2] = 0.2f;
  le_drift_set_values(&g_drift, v);
  const int32_t per_note = mode == 3 ? 4 : 1;
  for (int32_t n = 0; n < voices / per_note; ++n) {
    le_drift_note_on(&g_drift, (uint32_t)n + 1u, 40 + n * 2, 100, 0);
  }
  for (int k = 0; k < 50; ++k) le_drift_render(&g_drift, g_drift_l, g_drift_r, o->period);
  const size_t periods = (size_t)(seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * (periods ? periods : 1));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    le_drift_render(&g_drift, g_drift_l, g_drift_r, o->period);
    t[k] = now_us() - a;
  }
  rt_leave();
  const stats s = stats_of(t, periods);
  free(t);
  return s;
}

/* SEG-109: an idle loaded device slot, as the engine renders it every
 * block between notes: table entry `i` at its defaults, one render call per
 * period with no voice sounding. `played`: a note was played and released
 * first, and the device rendered until it reported no voice active or
 * fading (and 5 s more, for the devices that ring on), so its idle path
 * runs from the state a note leaves. Informational. */
static stats run_idle_device(const bench_opts* o, int i, int played, double seconds) {
  const le_inst_device* dv = &le_inst_devices[i];
  /* zeroed, as the engine's own slots are: a device may keep state across
   * inits (Wavetable keeps its tables) */
  void* d = calloc(1, dv->size);
  float* v = (float*)malloc(sizeof(float) * (size_t)dv->params);
  dv->init(d, o->rate);
  for (int32_t p = 0; p < dv->params; ++p) v[p] = dv->def(p);
  dv->set_values(d, v);
  dv->set_voice_limit(d, 32);
  if (played) {
    dv->note_on(d, 1u, 57, 100, 0);
    for (int k = 0; k < o->rate / o->period / 10; ++k) dv->render(d, g_drift_l, g_drift_r, o->period);
    dv->note_off(d, 1u);
    for (int k = 0; k < 5 * o->rate / o->period; ++k) dv->render(d, g_drift_l, g_drift_r, o->period);
  }
  for (int k = 0; k < 50; ++k) dv->render(d, g_drift_l, g_drift_r, o->period);
  const size_t periods = (size_t)(seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * (periods ? periods : 1));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    dv->render(d, g_drift_l, g_drift_r, o->period);
    t[k] = now_us() - a;
  }
  rt_leave();
  const stats s = stats_of(t, periods);
  free(t);
  free(v);
  free(d);
  return s;
}

/* SEG-109: one Operator slot holding `voices` notes of four operators in
 * algorithm 1 (a stack and a pair: every operator runs) with the Clean
 * filter and the LFO on, Antialias `aa`, timed one le_operator_render per
 * period. Informational, like Drift's. */
static le_operator g_op;

static stats run_operator(const bench_opts* o, int32_t aa, int32_t voices, double seconds) {
  le_operator_init(&g_op, o->rate);
  static float v[LE_OPERATOR_PARAMS];
  for (int p = 0; p < LE_OPERATOR_PARAMS; ++p) v[p] = le_operator_default(p);
  v[LE_OPERATOR_ALGORITHM] = 1.0f;
  v[LE_OPERATOR_VOICES] = 15.0f; /* 48 */
  v[LE_OPERATOR_ANTIALIAS] = (float)aa;
  v[LE_OPERATOR_FILTER_ON] = 1.0f;
  v[LE_OPERATOR_FILTER_FREQ] = 2000.0f;
  v[LE_OPERATOR_FILTER_RES] = 0.4f;
  v[LE_OPERATOR_LFO_ON] = 1.0f;
  for (int op = 0; op < 4; ++op) {
    v[LE_OPERATOR_OP(op, LE_OPERATOR_OP_ON)] = 1.0f;
    v[LE_OPERATOR_OP(op, LE_OPERATOR_OP_COARSE)] = (float)(op + 1);
    v[LE_OPERATOR_OP(op, LE_OPERATOR_OP_VOLUME)] = 0.5f;
    v[LE_OPERATOR_OP(op, LE_OPERATOR_OP_LFO_ON)] = 1.0f;
  }
  le_operator_set_values(&g_op, v);
  le_operator_set_voice_limit(&g_op, LE_OPERATOR_VOICE_SLOTS);
  for (int k = 0; k < 8; ++k) le_operator_render(&g_op, g_drift_l, g_drift_r, o->period);
  for (int32_t n = 0; n < voices; ++n) {
    le_operator_note_on(&g_op, (uint32_t)n + 1u, 40 + n * 2, 100, 0);
  }
  for (int k = 0; k < 50; ++k) le_operator_render(&g_op, g_drift_l, g_drift_r, o->period);
  const size_t periods = (size_t)(seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * (periods ? periods : 1));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    le_operator_render(&g_op, g_drift_l, g_drift_r, o->period);
    t[k] = now_us() - a;
  }
  rt_leave();
  const stats s = stats_of(t, periods);
  free(t);
  return s;
}

/* `notes` note-ons plus their block; `prefill` voices already held. */
static stats run_burst(const bench_opts* o, int32_t patch, int32_t notes,
                       int32_t prefill, size_t iterations) {
  double* t = (double*)malloc(sizeof(double) * iterations);
  const int drums = le_synth_patch_at(patch)->family == LE_SYNTH_DRUMS;
  rt_enter();
  for (size_t k = 0; k < iterations; ++k) {
    le_synth_init(&g_synth, o->rate, LE_SYNTH_DEFAULT_VOICES, (uint32_t)k);
    le_synth_set_instrument(&g_synth, 0, patch);
    for (int32_t n = 0; n < prefill; ++n) {
      le_synth_note_on(&g_synth, 0, 1000u + (uint32_t)n,
                       drums ? k_drum_notes[n % 7] : 37 + n * 2, 90);
    }
    if (prefill > 0) {
      le_synth_render(&g_synth, g_bus, LE_SYNTH_MAX_INSTRUMENTS, o->period);
    }
    const double a = now_us();
    for (int32_t n = 0; n < notes; ++n) {
      le_synth_note_on(&g_synth, 0, (uint32_t)n + 1,
                       drums ? k_drum_notes[n % 7] : 36 + n * 2, 110);
    }
    le_synth_render(&g_synth, g_bus, LE_SYNTH_MAX_INSTRUMENTS, o->period);
    t[k] = now_us() - a;
  }
  rt_leave();
  const stats s = stats_of(t, iterations);
  free(t);
  return s;
}

/* `voices` held notes of melodic `patch` in instrument slot 0 of the rig's
 * engine: the voices render inside le_engine_process (#1197 Part 2a). */
static void hold_engine_voices(le_engine* e, const bench_opts* o, rig* r,
                               int32_t patch, int32_t voices) {
  if (le_engine_set_instrument(e, 0, patch, NULL) != LE_OK) {
    fprintf(stderr, "instrument slot failed\n");
    exit(3);
  }
  for (int32_t v = 0; v < voices; ++v) {
    le_engine_instrument_note_on(e, 0, (uint32_t)v + 1, 36 + v * 2, 100);
  }
  for (int k = 0; k < 50; ++k) le_engine_process(e, r->out, r->in, (uint32_t)o->period);
  le_snapshot* snap = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  le_engine_get_snapshot(e, snap);
  if (snap->instrument_voices[0] != voices) {
    fprintf(stderr, "expected %d voices, the engine holds %d\n", voices,
            snap->instrument_voices[0]);
    exit(3);
  }
  free(snap);
}

/* The baseline rig with `voices` of `patch` sounding inside the callback. */
static stats run_engine(const bench_opts* o, int32_t patch, int32_t voices,
                        const float* src, int32_t frames) {
  rig r;
  if (!rig_create(&r, o, 8, src, frames)) {
    fprintf(stderr, "engine rig failed\n");
    exit(3);
  }
  if (voices > 0) hold_engine_voices(r.e, o, &r, patch, voices);
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * (periods ? periods : 1));
  le_snapshot* snap = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    const double a = now_us();
    le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
    t[k] = now_us() - a;
    if ((k & 63) == 0) le_engine_get_snapshot(r.e, snap);
  }
  rt_leave();
  free(snap);
  const stats s = stats_of(t, periods);
  free(t);
  rig_destroy(&r);
  return s;
}

/* A capture stand-in for the routing load: the engine reaches a capture
 * through the le_midi_sink at its start (le_midi_port.h). */
typedef struct bench_capture {
  le_midi_sink sink;
} bench_capture;

enum { kRoutePorts = 8 };

/* Instruments 1-7 get `patch` too (instrument 0 already holds the voices),
 * each listens on its own port over notes 0-23 and carries 32 remaps: 24
 * note remaps on channel 16 that nothing matches, then one CC 20 remap per
 * port (see the header). */
static void route_load_setup(le_engine* e, bench_capture* caps, int32_t patch) {
  le_inst_routes* r = (le_inst_routes*)calloc(1, sizeof(le_inst_routes));
  for (int32_t k = 0; k < LE_MAX_INSTRUMENTS; ++k) {
    if (k > 0 && le_engine_set_instrument(e, k, patch, NULL) != LE_OK) {
      fprintf(stderr, "routing instrument %d failed\n", k);
      exit(3);
    }
    le_inst_route* q = &r->inst[k];
    q->midi_enabled = 1;
    q->port = k % kRoutePorts;
    q->high = 23;
    q->remap_count = LE_INST_MAX_REMAPS;
    for (int32_t m = 0; m < LE_INST_MAX_REMAPS; ++m) {
      le_inst_remap* x = &q->remaps[m];
      const int cc = m >= LE_INST_MAX_REMAPS - kRoutePorts;
      x->port = cc ? m - (LE_INST_MAX_REMAPS - kRoutePorts) : q->port;
      x->channel = cc ? 0 : 16;
      x->kind = cc ? LE_INST_REMAP_CC : LE_INST_REMAP_NOTE;
      x->number = cc ? 20 : 60 + m;
      x->count = LE_INST_REMAP_NOTES;
      for (int32_t n = 0; n < LE_INST_REMAP_NOTES; ++n) x->notes[n] = 48 + n;
    }
  }
  if (le_engine_set_instrument_routes(e, r) != LE_OK) {
    fprintf(stderr, "routes failed\n");
    exit(3);
  }
  free(r);
  for (int32_t p = 0; p < kRoutePorts; ++p) {
    memset(&caps[p], 0, sizeof(caps[p]));
    if (le_engine_attach_midi_input(e, (le_midi*)(void*)&caps[p], p) != LE_OK) {
      fprintf(stderr, "attach %d failed\n", p);
      exit(3);
    }
  }
}

/* The MIDI a joint period carries. */
typedef enum { kMidiNone, kMidiDense, kMidiBurst } midi_load;

/* A burst's note messages on one port, below 0 for a Note Off: seven keys go
 * down, then a loop of 24 presses and releases runs, in which every message
 * changes the chord and leaves five or six different notes with some doubled
 * (the most work a note can make), and at the end all keys go up, so the next
 * port's do the same. Of a period's 1024, 928 change the chord and 936 leave
 * such notes. */
enum { kChordNotes = 128 };
static void bench_chord_notes(int8_t notes[kChordNotes]) {
  static const int8_t keys[7] = {48, 67, 63, 60, 76, 62, 52};
  static const int8_t loop[24] = {58, 64,  -76, -63, 51,  -58, 70,  76,
                                  -52, -51, 75, 52,  51,  -70, 58,  -51,
                                  -52, -58, 70, 52,  -64, -75, 63,  -70};
  int8_t down[128] = {0};
  int n = 0, held = 0;
  for (int at = 0; n < kChordNotes; ++at) {
    int8_t note = at < 7 ? keys[at] : loop[(at - 7) % 24];
    if (n + held + 2 > kChordNotes) { /* a key up for each message left */
      for (note = 0; !down[note];) ++note;
      note = (int8_t)-note;
    }
    down[note > 0 ? note : -note] = note > 0;
    held += note > 0 ? 1 : -1;
    notes[n++] = note;
  }
}

/* One period's MIDI, queued before the callback (untimed: the MIDI threads
 * and the control thread carry the posting): `per_port` messages on every
 * port, cycling Note On, Note Off, CC 7 and CC 20 at 0, and `control`
 * control note-offs. With [chords] the notes are those (bench_chord_notes)
 * instead. */
static void route_load_post(le_engine* e, bench_capture* caps, size_t k,
                            int32_t per_port, uint32_t control,
                            const int8_t* chords) {
  for (int32_t p = 0; p < kRoutePorts; ++p) {
    for (int32_t i = 0; i < per_port; ++i) {
      const uint8_t note = (uint8_t)(60 + (i % 40));
      if (chords != NULL && i % 4 < 2) {
        const int8_t key = chords[i / 4 * 2 + i % 4];
        le_midi_sink_push(&caps[p].sink, key > 0 ? 0x90 : 0x80,
                          (uint8_t)(key > 0 ? key : -key), 100, k);
        continue;
      }
      switch (i % 4) {
        case 0: le_midi_sink_push(&caps[p].sink, 0x90, note, 100, k); break;
        case 1: le_midi_sink_push(&caps[p].sink, 0x80, note, 0, k); break;
        case 2: le_midi_sink_push(&caps[p].sink, 0xB0, 7, 100, k); break;
        default: le_midi_sink_push(&caps[p].sink, 0xB0, 20, 0, k); break;
      }
    }
  }
  for (uint32_t i = 0; i < control; ++i) {
    le_engine_instrument_note_off(e, 100000u + (uint32_t)(k & 0xFFFFu) * 256u + i);
  }
}

/* The joint worst case: everything the period may have to carry at once. With
 * [chords], input 1 also runs a Harmonizer that sings on MIDI's chord, and a
 * burst's notes keep changing it. With [room] the notes have a time to fit
 * (SEG-341), so long that all do: their line stays full under a burst. */
static stats run_joint(const bench_opts* o, int32_t patch, int32_t voices,
                       midi_load midi, int chords, int32_t room,
                       const float* src, int32_t frames) {
  enum { kInputs = 8, kLanesPerTrack = 8 };
  rig r;
  if (!rig_create_io(&r, o, kLanesPerTrack, src, frames, kInputs)) {
    fprintf(stderr, "joint rig failed\n");
    exit(3);
  }
  for (int32_t c = 0; c < kInputs; ++c) {
    if (le_engine_set_monitor_input_fx(r.e, c, 0, LE_FX_REVERB) != LE_OK ||
        le_engine_set_monitor_input_fx_count(r.e, c, 1) != LE_OK ||
        le_engine_set_monitor_input(r.e, c, 1) != LE_OK) {
      fprintf(stderr, "joint monitor %d failed\n", c);
      exit(3);
    }
  }
  if (chords) {
    le_engine_set_monitor_input_fx(r.e, 0, 1, LE_FX_HARMONIZER);
    le_engine_set_monitor_input_fx_param(r.e, 0, 1, 0, 0.0f);  /* Auto */
    le_engine_set_monitor_input_fx_param(r.e, 0, 1, 26, 1.0f); /* MIDI */
    le_engine_set_monitor_input_fx_count(r.e, 0, 2);
  }
  for (int k = 0; k < 50; ++k) le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
  /* the read head reads one copy per track (8 x frames floats), each lane of
   * a track the same copy: the arithmetic is the plan's, the cache footprint
   * an eighth of eight distinct lanes */
  float* copies[LE_MAX_TRACKS];
  float* lanes[LE_MAX_TRACKS * kLanesPerTrack];
  le_read_head heads[LE_MAX_TRACKS];
  for (int t = 0; t < LE_MAX_TRACKS; ++t) {
    copies[t] = (float*)malloc(sizeof(float) * (size_t)frames);
    memcpy(copies[t], src, sizeof(float) * (size_t)frames);
    for (int l = 0; l < kLanesPerTrack; ++l) lanes[t * kLanesPerTrack + l] = copies[t];
    heads[t].reversed = 0;
    heads[t].origin = (double)(t * 977 % frames);
    heads[t].rate = 8.0;
  }
  float* acc = (float*)calloc((size_t)o->period, sizeof(float));
  if (voices > 0) hold_engine_voices(r.e, o, &r, patch, voices);
  if (room > 0) le_engine_set_notes_room(r.e, room);
  bench_capture caps[kRoutePorts];
  if (midi != kMidiNone) route_load_setup(r.e, caps, patch);
  const int32_t per_port = midi == kMidiBurst ? (int32_t)LE_MIDI_PORT_RING_CAP - 1
                         : midi == kMidiDense ? 4
                                              : 0;
  const uint32_t control = midi == kMidiBurst ? 256u : midi == kMidiDense ? 8u : 0u;
  int8_t chord_notes[kChordNotes];
  bench_chord_notes(chord_notes);
  const size_t periods = (size_t)(o->seconds * o->rate / o->period);
  double* t = (double*)malloc(sizeof(double) * (periods ? periods : 1));
  le_snapshot* snap = (le_snapshot*)calloc(1, sizeof(le_snapshot));
  int64_t base = 0;
  rt_enter();
  for (size_t k = 0; k < periods; ++k) {
    route_load_post(r.e, caps, k, per_port, control,
                    chords && midi == kMidiBurst ? chord_notes : NULL);
    const double a = now_us();
    le_engine_process(r.e, r.out, r.in, (uint32_t)o->period);
    head_period(heads, lanes, kLanesPerTrack, frames, base, o->period, 8.0, acc);
    t[k] = now_us() - a;
    base += o->period;
    g_sink = acc[(k * 7) % (size_t)o->period];
    if ((k & 63) == 0) le_engine_get_snapshot(r.e, snap);
  }
  rt_leave();
  le_engine_get_snapshot(r.e, snap);
  if (snap->instrument_voices[0] != voices || snap->midi_in_overflows != 0u) {
    fprintf(stderr, "routing load disturbed the voices (%d) or overflowed (%u)\n",
            snap->instrument_voices[0], snap->midi_in_overflows);
    exit(3);
  }
  if (chords != (atomic_load(&r.e->a_chords_asked) != 0u)) {
    fprintf(stderr, "the Harmonizer does not sing on MIDI\n");
    exit(3);
  }
  free(snap);
  free(acc);
  for (int i = 0; i < LE_MAX_TRACKS; ++i) free(copies[i]);
  if (midi != kMidiNone) {
    for (int32_t p = 0; p < kRoutePorts; ++p) le_engine_detach_midi_input(r.e, p);
  }
  const stats s = stats_of(t, periods);
  free(t);
  rig_destroy(&r);
  return s;
}

int main(int argc, char** argv) {
  bench_opts o = {60.0, 30.0, 96000, 64, 0.0, 0, 0, 0};
  double patch_seconds = 5.0;
  for (int i = 1; i < argc; ++i) {
    if (!strcmp(argv[i], "--smoke")) o.smoke = 1;
    else if (!strcmp(argv[i], "--assert")) o.do_assert = 1;
    else if (!strcmp(argv[i], "--proxy")) o.proxy = 1;
    else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) o.seconds = atof(argv[++i]);
    else if (!strcmp(argv[i], "--patch-seconds") && i + 1 < argc) patch_seconds = atof(argv[++i]);
    else if (!strcmp(argv[i], "--loop-seconds") && i + 1 < argc) o.loop_seconds = atof(argv[++i]);
    else if (!strcmp(argv[i], "--rate") && i + 1 < argc) o.rate = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--period") && i + 1 < argc) o.period = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--budget-us") && i + 1 < argc) o.budget_us = atof(argv[++i]);
    else { usage(); return 2; }
  }
  if (o.smoke) {
    o.seconds = 1.0;
    o.loop_seconds = 2.0;
    patch_seconds = 0.25;
    o.do_assert = 0;
  }
  if (o.period < 1 || o.period > 8192 || o.rate < 8000) {
    usage();
    return 2;
  }
  if (o.budget_us <= 0) o.budget_us = 1e6 * o.period / o.rate;
  g_budget_us = o.budget_us;
  for (int i = 0; i < LE_SYNTH_MAX_INSTRUMENTS; ++i) g_bus[i] = g_bus_store[i];
  detect_cpu();
  if (o.do_assert && !o.proxy && g_cpu_part != 0xd0b) {
    fprintf(stderr,
            "--assert carries the Pi 5 (Cortex-A76) thresholds; this is %s. "
            "Use --assert --proxy for the arm64 CI proxy set.\n",
            g_cpu_name);
    return 2;
  }
  rt_enter();
  rt_leave();

  printf("# bench_instruments\n\n");
  printf("- CPU: %s\n- timed loops: %s, held only for the loop\n", g_cpu_name,
         g_timed_sched);
  printf("- rate %d Hz, period %d frames, budget %.1f us, %.0f s per pool "
         "scenario, %.2f s per patch%s\n",
         o.rate, o.period, o.budget_us, o.seconds, patch_seconds,
         o.smoke ? " (smoke)" : "");
  printf("- le_synth state: %zu bytes; default pool %d voices, %d fade slots\n\n",
         sizeof(le_synth), LE_SYNTH_DEFAULT_VOICES, LE_SYNTH_FADE_SLOTS);

  /* patches */
  printf("## patches (8 voices each, one le_synth_render per period)\n\n");
  print_header();
  int32_t costliest = 0, costliest_melodic = 0;
  double costliest_mean = -1.0, melodic_mean = -1.0;
  for (int32_t p = 0; p < LE_SYNTH_PATCHES; ++p) {
    const voice_set one = {{p}, 1};
    const stats s = run_voices(&o, &one, 8, LE_SYNTH_MAX_VOICES, patch_seconds);
    print_row(le_synth_patch_at(p)->id, s);
    if (s.mean > costliest_mean) {
      costliest_mean = s.mean;
      costliest = p;
    }
    if (le_synth_patch_at(p)->family != LE_SYNTH_DRUMS && s.mean > melodic_mean) {
      melodic_mean = s.mean;
      costliest_melodic = p;
    }
  }
  printf("\ncostliest patch: %s; costliest melodic patch (held in the engine "
         "scenarios): %s\n\n",
         le_synth_patch_at(costliest)->id, le_synth_patch_at(costliest_melodic)->id);

  /* voices */
  printf("## voices (64-voice pool)\n\n");
  print_tail_header();
  static const int32_t counts[] = {8, 16, 32, 64};
  stats worst[4], mixed[4];
  const voice_set cost = {{costliest}, 1};
  voice_set mix = {{0}, 8};
  static const char* mix_ids[8] = {"piano", "organ", "lead", "synth-bass",
                                   "strings", "drums", "vibes", "pad"};
  for (int i = 0; i < 8; ++i) mix.patches[i] = le_synth_patch_find(mix_ids[i]);
  for (int c = 0; c < 4; ++c) {
    char label[64];
    worst[c] = run_voices(&o, &cost, counts[c], LE_SYNTH_MAX_VOICES, o.seconds);
    snprintf(label, sizeof(label), "%s x %d", le_synth_patch_at(costliest)->id,
             counts[c]);
    print_tail_row(label, worst[c]);
  }
  for (int c = 0; c < 4; ++c) {
    char label[64];
    mixed[c] = run_voices(&o, &mix, counts[c], LE_SYNTH_MAX_VOICES, o.seconds);
    snprintf(label, sizeof(label), "mixed set x %d", counts[c]);
    print_tail_row(label, mixed[c]);
  }
  printf("\n");

  /* burst */
  printf("## burst (32 note-ons + the block they land in)\n\n");
  print_tail_header();
  size_t iterations = (size_t)(o.seconds * o.rate / o.period / 8);
  if (iterations < 200) iterations = 200;
  if (iterations > 20000) iterations = 20000;
  const stats burst_idle = run_burst(&o, costliest, 32, 0, iterations);
  print_tail_row("32-note burst, idle pool", burst_idle);
  const stats burst_full = run_burst(&o, costliest, 32, 32, iterations);
  print_tail_row("32-note burst, full pool", burst_full);
  const stats burst = burst_full.p999 > burst_idle.p999 ? burst_full : burst_idle;
  printf("\n");

  /* Drift (SEG-109) */
  printf("## Drift (one slot, le_drift_render per period; informational)\n\n");
  print_tail_header();
  static const int32_t drift_counts[] = {1, 8, 16, 32};
  for (int m = 0; m < 2; ++m) {
    const int32_t mode = m == 0 ? 0 : 3;
    for (int c = 0; c < 4; ++c) {
      if (mode == 3 && drift_counts[c] < 4) continue;
      char label[64];
      const stats s = run_drift(&o, mode, drift_counts[c], o.seconds);
      snprintf(label, sizeof(label), "Drift %s x %d voices",
               mode == 0 ? "Poly" : "Unison", drift_counts[c]);
      print_tail_row(label, s);
      if (c == 3) {
        printf("  (%s: %.2f us per voice per period at p50)\n",
               mode == 0 ? "Poly" : "Unison", s.p50 / drift_counts[c]);
      }
    }
  }
  printf("\n");

  /* Operator (SEG-109) */
  printf("## Operator (one slot, le_operator_render per period; informational)\n\n");
  print_tail_header();
  static const int32_t op_counts[] = {1, 8, 16, 32};
  for (int aa = 0; aa < 2; ++aa) {
    for (int c = 0; c < 4; ++c) {
      char label[64];
      const stats s = run_operator(&o, aa, op_counts[c], o.seconds);
      snprintf(label, sizeof(label), "Operator%s x %d voices", aa ? " Antialias" : "", op_counts[c]);
      print_tail_row(label, s);
      if (c == 3) {
        printf("  (%s: %.2f us per voice per period at p50)\n", aa ? "Antialias" : "plain",
               s.p50 / op_counts[c]);
      }
    }
  }
  printf("\n");

  /* idle devices (SEG-109) */
  printf("## idle device slots (one render per period, no voice sounding; informational)\n\n");
  print_tail_header();
  static const char* dev_names[LE_INST_DEVICE_COUNT] = {"Drift", "Operator", "Meld", "Analog",
                                                        "Electric", "Tension", "Collision", "Wavetable",
                                                        "Sampler"};
  for (int i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
    for (int played = 0; played < 2; ++played) {
      char label[64];
      const stats s = run_idle_device(&o, i, played, o.seconds);
      snprintf(label, sizeof(label), "%s idle%s", dev_names[i], played ? ", after a note" : "");
      print_tail_row(label, s);
    }
  }
  printf("\n");

  /* engine */
  printf("## engine (le_engine_process, 8 tracks x 8 lanes PLAYING; informational)\n\n");
  print_header();
  const int32_t frames = (int32_t)(o.loop_seconds * o.rate);
  float* src = make_source(frames, o.rate);
  const stats base = scenario_baseline(&o, 8, src, frames);
  print_row("8 x 8 lanes", base);
  const stats with = run_engine(&o, costliest_melodic, 32, src, frames);
  print_row("8 x 8 lanes + 32 voices", with);
  printf("\n## joint (8 x 8 lanes + 8 monitored inputs with reverb + read head 8x\n"
         "## + 32 voices + dense MIDI; the burst adds a full ring on every port)\n\n");
  print_tail_header();
  const stats joint_base = run_joint(&o, costliest_melodic, 0, kMidiNone, 0, 0, src, frames);
  print_tail_row("joint without instruments", joint_base);
  const stats joint = run_joint(&o, costliest_melodic, 32, kMidiDense, 0, 0, src, frames);
  print_tail_row("joint worst case", joint);
  const stats joint_burst = run_joint(&o, costliest_melodic, 32, kMidiBurst, 0, 0, src, frames);
  print_tail_row("joint + ring-full MIDI burst", joint_burst);
  const stats sung = run_joint(&o, costliest_melodic, 32, kMidiDense, 1, 0, src, frames);
  print_tail_row("joint + Harmonizer on MIDI", sung);
  const stats sung_burst = run_joint(&o, costliest_melodic, 32, kMidiBurst, 1, 0, src, frames);
  print_tail_row("the same + ring-full burst", sung_burst);
  enum { kRoom = 1000000 };
  const stats timed = run_joint(&o, costliest_melodic, 32, kMidiDense, 0, kRoom, src, frames);
  print_tail_row("joint, the notes timed", timed);
  const stats timed_burst = run_joint(&o, costliest_melodic, 32, kMidiBurst, 0, kRoom, src, frames);
  print_tail_row("the same + ring-full burst", timed_burst);
  const double share_p50 = joint.p50 - joint_base.p50;
  const double burst_p50 = joint_burst.p50 - joint.p50;
  const double burst_p999 = joint_burst.p999 - joint.p999;
  const double sung_p50 = sung_burst.p50 - sung.p50;
  const double sung_p999 = sung_burst.p999 - sung.p999;
  const double timed_p50 = timed_burst.p50 - timed.p50;
  const double timed_p999 = timed_burst.p999 - timed.p999;
  printf("\n- instruments' share of the joint period, p50: %.1f us (%.1f%%)\n"
         "- the MIDI burst's increment, p50: %.1f us (%.1f%%), p99.9: %.1f us\n"
         "- the same with a Harmonizer on MIDI, p50: %.1f us (%.1f%%), p99.9: %.1f us\n"
         "- the same with the notes timed, p50: %.1f us (%.1f%%), p99.9: %.1f us\n",
         share_p50, 100.0 * share_p50 / g_budget_us, burst_p50,
         100.0 * burst_p50 / g_budget_us, burst_p999, sung_p50,
         100.0 * sung_p50 / g_budget_us, sung_p999, timed_p50,
         100.0 * timed_p50 / g_budget_us, timed_p999);
  free(src);
  printf("\n- peak RSS: %.0f MiB\n\n", peak_rss_bytes() / 1048576.0);

  /* the higher of the costliest-patch and mixed-set figures at each count */
  const double p999_32 = worst[2].p999 > mixed[2].p999 ? worst[2].p999 : mixed[2].p999;
  const double p999_64 = worst[3].p999 > mixed[3].p999 ? worst[3].p999 : mixed[3].p999;
  const double p50_32 = worst[2].p50 > mixed[2].p50 ? worst[2].p50 : mixed[2].p50;
  const double p50_64 = worst[3].p50 > mixed[3].p50 ? worst[3].p50 : mixed[3].p50;
  if (o.do_assert) {
    if (o.proxy) {
      judge("32 voices p50 <= 7.5% of period", 100.0 * p50_32 / g_budget_us, 7.5, 1);
      judge("64 voices p50 <= 15% of period", 100.0 * p50_64 / g_budget_us, 15.0, 1);
      judge("32-note burst p50 <= 10% of period", 100.0 * burst.p50 / g_budget_us, 10.0, 1);
      judge("joint instruments' share p50 <= 7.5% of period",
            100.0 * share_p50 / g_budget_us, 7.5, 1);
      judge("MIDI burst increment p50 <= 10% of period",
            100.0 * burst_p50 / g_budget_us, 10.0, 1);
      judge("MIDI burst increment with a Harmonizer on MIDI p50 <= 10% of period",
            100.0 * sung_p50 / g_budget_us, 10.0, 1);
      judge("MIDI burst increment with the notes timed p50 <= 10% of period",
            100.0 * timed_p50 / g_budget_us, 10.0, 1);
    } else {
      judge("32 voices p99.9 <= 15% of period", 100.0 * p999_32 / g_budget_us, 15.0, 1);
      judge("64 voices p99.9 <= 30% of period", 100.0 * p999_64 / g_budget_us, 30.0, 1);
      judge("32-note burst p99.9 <= 20% of period", 100.0 * burst.p999 / g_budget_us, 20.0, 1);
      judge("joint worst case p99.9 <= 75% of period", 100.0 * joint.p999 / g_budget_us, 75.0, 1);
      judge("joint worst case: no period over the budget", (double)joint.over, 0.0, 1);
      judge("MIDI burst increment p99.9 <= 20% of period",
            100.0 * burst_p999 / g_budget_us, 20.0, 1);
      judge("MIDI burst increment with a Harmonizer on MIDI p99.9 <= 20% of period",
            100.0 * sung_p999 / g_budget_us, 20.0, 1);
      judge("MIDI burst increment with the notes timed p99.9 <= 20% of period",
            100.0 * timed_p999 / g_budget_us, 20.0, 1);
    }
    printf("## verdict (%s thresholds)\n\n", o.proxy ? "arm64 proxy" : "Pi 5");
    int failed = 0;
    for (int i = 0; i < g_nverdicts; ++i) {
      printf("- %s: %s (%.2f vs %.2f)\n", g_verdicts[i].pass ? "PASS" : "FAIL",
             g_verdicts[i].what, g_verdicts[i].value, g_verdicts[i].limit);
      if (!g_verdicts[i].pass) failed++;
    }
    if (!o.proxy) {
      /* the pool size the plan's D2 takes from this run */
      printf("\nvoice pool: %d (64 when the 64-voice threshold passes)\n",
             g_verdicts[1].pass ? 64 : LE_SYNTH_DEFAULT_VOICES);
    }
    if (o.proxy) {
      /* not gated on the runner (see the header); the Pi set gates it */
      printf("- info: joint worst case p50 %.2f%% of period (old proxy reference "
             "37.50, not gated)\n", 100.0 * joint.p50 / g_budget_us);
    }
    printf("\n%s\n", failed ? "THRESHOLDS FAILED" : "ALL THRESHOLDS MET");
    return failed ? 1 : 0;
  }
  printf("(no assertions requested)\n");
  return 0;
}
